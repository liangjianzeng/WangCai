// Minimal ggml-backend NPU substrate probe for the §6.2 converted trunk view.
// Loads one converted weight tensor (Q8_0 / Q4_K) from trunk_view_L2.gguf and
// executes a single MUL_MAT on the OpenVINO NPU device, verifying that the
// converted trunk view is executable on NPU independently of the full 37.3 GB
// raw IQ model (which exceeds the 31.65 GiB system RAM on 228V).
//
// Build (MSVC):
//   cl /nologo /O2 /std:c++17 /I src\ggml\include tools\npu_trunk_probe.cpp ^
//      /link /OUT:D:\MyLLM\bench\npu_trunk_probe.exe src\llama\build\bin\ggml-base.lib
//
// Run:
//   set GGML_OPENVINO_DEVICE=NPU
//   npu_trunk_probe.exe <bin_dir> <gguf_path> <file_offset> <ne0> <ne1> <ggml_type>
//
// ASCII only.
#include "ggml.h"
#include "ggml-backend.h"
#include "ggml-alloc.h"

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

static void die(const char * msg) {
    fprintf(stderr, "FAIL: %s\n", msg);
    exit(2);
}

int main(int argc, char ** argv) {
    if (argc < 7) {
        fprintf(stderr, "usage: %s <bin_dir> <gguf> <data_offset> <ne0> <ne1> <ggml_type>\n", argv[0]);
        return 1;
    }
    const char * bin_dir = argv[1];
    const char * gguf_path = argv[2];
    const long long data_offset = atoll(argv[3]);
    const int64_t ne0 = atoll(argv[4]);
    const int64_t ne1 = atoll(argv[5]);
    const enum ggml_type wtype = (enum ggml_type) atoi(argv[6]);

    ggml_backend_load_all_from_path(bin_dir);

    size_t ndev = ggml_backend_dev_count();
    printf("devices=%zu\n", ndev);
    ggml_backend_dev_t dev = nullptr;
    for (size_t i = 0; i < ndev; ++i) {
        ggml_backend_dev_t d = ggml_backend_dev_get(i);
        struct ggml_backend_dev_props p;
        ggml_backend_dev_get_props(d, &p);
        printf("  [%zu] %s / %s / type=%d / free=%zu total=%zu\n",
               i, p.name, p.description ? p.description : "", (int) p.type, p.memory_free, p.memory_total);
        if (std::string(p.description ? p.description : "").find("AI Boost") != std::string::npos) {
            dev = d;
        }
    }
    if (!dev) die("no NPU device found");

    struct ggml_backend_dev_props props;
    ggml_backend_dev_get_props(dev, &props);
    printf("selected=%s (%s)\n", props.name, props.description);

    // Read converted weight bytes from the trunk-view GGUF.
    size_t wbytes = ggml_row_size(wtype, ne0) * (size_t) ne1;
    FILE * f = fopen(gguf_path, "rb");
    if (!f) die("cannot open gguf");
    if (_fseeki64(f, data_offset, SEEK_SET) != 0) die("fseek failed");
    std::vector<unsigned char> raw(wbytes);
    if (fread(raw.data(), 1, wbytes, f) != wbytes) die("short read");
    fclose(f);
    printf("weight: ne=[%lld,%lld] type=%s bytes=%zu\n",
           (long long) ne0, (long long) ne1, ggml_type_name(wtype), wbytes);

    struct ggml_init_params ip = { 64 * 1024 * 1024, nullptr, true };
    struct ggml_context * ctx = ggml_init(ip);
    if (!ctx) die("ggml_init failed");

    struct ggml_tensor * w = ggml_new_tensor_2d(ctx, wtype, ne0, ne1);
    struct ggml_tensor * x = ggml_new_tensor_2d(ctx, GGML_TYPE_F16, ne0, 1);
    ggml_set_name(w, "trunk_weight");
    ggml_set_name(x, "trunk_input");
    // ctx is no_alloc: payloads are uploaded via ggml_backend_tensor_set after allocation.

    struct ggml_tensor * mm = ggml_mul_mat(ctx, w, x);
    ggml_set_name(mm, "trunk_mm");
    struct ggml_tensor * bias = ggml_new_tensor_2d(ctx, GGML_TYPE_F16, ne1, 1);
    ggml_set_name(bias, "trunk_bias");
    struct ggml_tensor * out = ggml_add(ctx, mm, bias);
    ggml_set_name(out, "trunk_out");
    struct ggml_cgraph * gf = ggml_new_graph(ctx);
    ggml_build_forward_expand(gf, out);

    ggml_backend_t backend = ggml_backend_dev_init(dev, nullptr);
    if (!backend) die("backend init failed");
    ggml_backend_buffer_t buf = ggml_backend_alloc_ctx_tensors(ctx, backend);
    if (!buf) die("NPU buffer allocation failed");
    // Re-upload weight after backend buffer allocation (ctx was no_alloc).
    ggml_backend_tensor_set(w, raw.data(), 0, wbytes);
    {
        std::vector<ggml_fp16_t> xv((size_t) ne0, ggml_fp32_to_fp16(0.01f));
        ggml_backend_tensor_set(x, xv.data(), 0, xv.size() * sizeof(ggml_fp16_t));
        std::vector<ggml_fp16_t> bv((size_t) ne1, ggml_fp32_to_fp16(0.0f));
        ggml_backend_tensor_set(bias, bv.data(), 0, bv.size() * sizeof(ggml_fp16_t));
    }
    printf("buffer size=%zu\n", ggml_backend_buffer_get_size(buf));

    ggml_backend_t cpu = ggml_backend_dev_init(ggml_backend_dev_by_name("CPU"), nullptr);
    ggml_backend_t backends[2] = { backend, cpu };
    ggml_backend_sched_t sched = ggml_backend_sched_new(backends, nullptr, 2, 64, false, true);
    if (!sched) die("sched init failed");
    enum ggml_status st = ggml_backend_sched_graph_compute(sched, gf);
    printf("compute status=%d\n", (int) st);
    if (st != GGML_STATUS_SUCCESS) die("NPU graph compute failed");

    std::vector<ggml_fp16_t> oh((size_t) ne1);
    ggml_backend_tensor_get(out, oh.data(), 0, oh.size() * sizeof(ggml_fp16_t));
    double sum = 0.0;
    printf("out ne=[%lld,%lld] first=[%.6f, %.6f, %.6f]",
           (long long) out->ne[0], (long long) out->ne[1],
           ggml_fp16_to_fp32(oh[0]), ggml_fp16_to_fp32(oh[1]), ggml_fp16_to_fp32(oh[2]));
    for (ggml_fp16_t v : oh) sum += ggml_fp16_to_fp32(v);
    printf(" sum=%.6f\n", sum);

    ggml_backend_sched_free(sched);
    ggml_backend_free(cpu);
    ggml_backend_buffer_free(buf);
    ggml_backend_free(backend);
    ggml_free(ctx);
    printf("OK\n");
    return 0;
}
