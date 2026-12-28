// Memory bandwidth probe for LECOO MINI PRO-ILL (Core Ultra 5 228V, Lunar Lake, LPDDR5X-8533)
// Walks a working set in 64B-line strides; each timing iteration offsets the start
// pointer so the compiler cannot fold the loop into an invariant sum.
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <vector>
#include <string>
#include <mutex>
#include <algorithm>
#include <process.h>

static const size_t KB = 1024ull;
static const size_t MB = 1024ull * KB;
static const size_t LINE = 64;

struct Result { std::string name; double gbs; };
static std::vector<Result> g_results;
static std::mutex g_mtx;

static void record(const char* name, double bytes, double secs) {
    double g = bytes / secs / 1e9;
    std::lock_guard<std::mutex> lk(g_mtx);
    g_results.push_back({std::string(name), g});
}

static void* alloc_touch(size_t bytes, unsigned char fill) {
    void* p = VirtualAlloc(nullptr, bytes, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE);
    if (!p) { fprintf(stderr, "alloc %zu MB failed\n", bytes / MB); exit(2); }
    std::memset(p, fill, bytes);
    return p;
}

// Each call reads/writes a full 64B-stride sweep of [base, base+nbytes).
// `phase` rotates the start so iterations are not identical.
// Phase offsets are multiples of 8 so every unsigned long long access stays aligned.
static inline size_t phase_off(size_t phase) { return (phase % (LINE / 8)) * (LINE / 8); }

static void sweep_read(const unsigned char* base, size_t nbytes, size_t phase) {
    const unsigned long long* p = (const unsigned long long*)(base + phase_off(phase));
    unsigned long long acc = 0;
    size_t n = nbytes / LINE;
    for (size_t i = 0; i < n; ++i) acc += p[i * (LINE / 8)];
    if (acc == 0xdeadbeefdeadbeefULL) puts("");
}

static void sweep_write(unsigned char* base, size_t nbytes, size_t phase) {
    unsigned long long* p = (unsigned long long*)(base + phase_off(phase));
    size_t n = nbytes / LINE;
    for (size_t i = 0; i < n; ++i) p[i * (LINE / 8)] = 0x0123456789abcdefULL;
}

static void sweep_copy(const unsigned char* src, unsigned char* dst, size_t nbytes, size_t phase) {
    const unsigned long long* s = (const unsigned long long*)(src + phase_off(phase));
    unsigned long long* d = (unsigned long long*)(dst + phase_off(phase));
    size_t n = nbytes / LINE;
    for (size_t i = 0; i < n; ++i) d[i * (LINE / 8)] = s[i * (LINE / 8)];
}

static void sweep_triad(const unsigned char* src, unsigned char* dst, size_t nbytes, size_t phase) {
    const unsigned long long* s = (const unsigned long long*)(src + phase_off(phase));
    unsigned long long* d = (unsigned long long*)(dst + phase_off(phase));
    size_t n = nbytes / LINE;
    for (size_t i = 0; i < n; ++i) d[i * (LINE / 8)] = s[i * (LINE / 8)] + 7ull;
}

// Persistent worker pool: threads are created once and re-armed per sweep, so
// thread-creation cost does not pollute the timing of small working sets.
struct Worker {
    HANDLE thread;
    HANDLE start_evt;
    HANDLE done_evt;
    unsigned char* src;
    unsigned char* dst;
    size_t nbytes;
    int threads;
    int id;
    std::atomic<int> mode;
    std::atomic<size_t> phase;
    std::atomic<bool> quit;
};
static Worker g_w[64];
static int g_nw = 0;

static void run_slice(Worker* w, size_t phase, int mode) {
    size_t chunk = w->nbytes / (size_t)w->threads;
    size_t lo = chunk * (size_t)w->id;
    size_t hi = (w->id == w->threads - 1) ? w->nbytes : chunk * (size_t)(w->id + 1);
    size_t len = hi - lo;
    unsigned char* base = w->src + lo;
    unsigned char* dst = w->dst ? w->dst + lo : nullptr;
    if (mode == 0) sweep_read(base, len, phase);
    else if (mode == 1) sweep_write(base, len, phase);
    else if (mode == 2) sweep_copy(base, dst, len, phase);
    else sweep_triad(base, dst, len, phase);
}

static DWORD WINAPI worker_proc(LPVOID arg) {
    Worker* w = (Worker*)arg;
    for (;;) {
        WaitForSingleObject(w->start_evt, INFINITE);
        if (w->quit.load()) break;
        run_slice(w, w->phase.load(), w->mode.load());
        SetEvent(w->done_evt);
    }
    return 0;
}

static void pool_init(int threads) {
    g_nw = threads;
    for (int t = 0; t < threads; ++t) {
        Worker* w = &g_w[t];
        w->id = t;
        w->threads = threads;
        w->start_evt = CreateEvent(nullptr, FALSE, FALSE, nullptr);
        w->done_evt = CreateEvent(nullptr, FALSE, FALSE, nullptr);
        w->quit = false;
        w->thread = CreateThread(nullptr, 0, worker_proc, w, 0, nullptr);
        if (!w->thread) { fprintf(stderr, "CreateThread %d failed err=%lu\n", t, GetLastError()); exit(3); }
    }
}

static void pool_destroy() {
    for (int t = 0; t < g_nw; ++t) {
        g_w[t].quit = true;
        SetEvent(g_w[t].start_evt);
        WaitForSingleObject(g_w[t].thread, INFINITE);
        CloseHandle(g_w[t].thread);
        CloseHandle(g_w[t].start_evt);
        CloseHandle(g_w[t].done_evt);
    }
}

// mode 0=read 1=write 2=copy 3=triad
static void par_sweep(unsigned char* src, unsigned char* dst, size_t nbytes,
                      int threads, size_t phase, int mode) {
    for (int t = 0; t < g_nw; ++t) {
        g_w[t].src = src; g_w[t].dst = dst; g_w[t].nbytes = nbytes;
        g_w[t].threads = threads; g_w[t].mode = mode; g_w[t].phase = phase;
    }
    for (int t = 0; t < g_nw; ++t) SetEvent(g_w[t].start_evt);
    for (int t = 0; t < g_nw; ++t) WaitForSingleObject(g_w[t].done_evt, INFINITE);
}

int main(int argc, char** argv) {
    int threads = 8;
    if (argc > 1) threads = atoi(argv[1]);
    if (threads < 1) threads = 1;

    setvbuf(stdout, nullptr, _IONBF, 0);
    SYSTEM_INFO si; GetSystemInfo(&si);
    printf("== LECOO MINI PRO-ILL memory bandwidth probe ==\n");
    printf("pagesize=%u  threads=%d\n\n", si.dwPageSize, threads);
    pool_init(threads);

    struct Tier { const char* name; size_t bytes; int iters; };
    Tier tiers[] = {
        {"L1  ", 64 * KB, 2000},
        {"L2  ", 1 * MB,  1500},
        {"L3  ", 16 * MB, 400},
        {"DRAM", 128 * MB, 60},
    };

    LARGE_INTEGER freq, t0, t1;
    QueryPerformanceFrequency(&freq);

    for (auto& tier : tiers) {
        size_t nb = tier.bytes;
        unsigned char* a = (unsigned char*)alloc_touch(nb, 0x5A);
        unsigned char* b = (unsigned char*)alloc_touch(nb, 0xA5);

        const char* modes[4] = {"read", "write", "copy", "triad"};
        double traffic[4] = {1.0, 1.0, 2.0, 3.0};

        for (int m = 0; m < 4; ++m) {
            char name[128];
            snprintf(name, sizeof name, "%s %s (%dT)", tier.name, modes[m], threads);
            // warmup
            par_sweep(a, b, nb, threads, 0, m);
            par_sweep(a, b, nb, threads, 1, m);

            std::vector<double> ts;
            ts.reserve(tier.iters);
            for (int it = 0; it < tier.iters; ++it) {
                QueryPerformanceCounter(&t0);
                par_sweep(a, b, nb, threads, (size_t)it, m);
                QueryPerformanceCounter(&t1);
                ts.push_back((double)(t1.QuadPart - t0.QuadPart) / (double)freq.QuadPart);
            }
            std::sort(ts.begin(), ts.end());
            record(name, (double)nb * traffic[m], ts[ts.size() / 2]);
        }

        VirtualFree(a, 0, MEM_RELEASE);
        VirtualFree(b, 0, MEM_RELEASE);
    }

    printf("%-24s %10s\n", "test", "GB/s");
    printf("----------------------------------------------\n");
    for (auto& r : g_results) printf("%-24s %10.2f\n", r.name, r.gbs);

    pool_destroy();
    printf("\nLPDDR5X-8533 x 2ch x 8B = %.1f GB/s (theoretical)\n", 8533.0 * 8.0 * 2 / 1000.0);
    return 0;
}