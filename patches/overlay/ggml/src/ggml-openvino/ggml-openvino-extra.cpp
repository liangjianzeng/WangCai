#include "ggml-openvino-extra.h"

#include "ggml-impl.h"
#include "ggml.h"
#include "model-cache.h"

#include <algorithm>
#include <cstdlib>
#include <cstring>
#include "ov_opencl_shim.hpp"  // NPU-only build: GPU/CL remote-context path stubbed out
#include <openvino/runtime/intel_npu/level_zero/level_zero.hpp>
#include <openvino/runtime/properties.hpp>
#include <mutex>
#include <optional>

ov::Core & ov_singleton_core() {
    static ov::Core core;
    return core;
}

static bool has_prefix(const std::string & s, const std::string & prefix) {
    return s.size() >= prefix.size() && std::equal(prefix.begin(), prefix.end(), s.begin());
}

static bool is_virtual_routing_device(const std::string & device_name) {
    return has_prefix(device_name, "AUTO") || has_prefix(device_name, "MULTI") || has_prefix(device_name, "HETERO");
}

// WangCai probe arm (S13.5): opt-in pass-through for HETERO:<sub>,<sub> so OV can compile
// a single mixed graph. Off unless GGML_OPENVINO_ALLOW_VIRTUAL=1 - default behavior unchanged.
static bool allow_virtual_routing() {
    const char * v = getenv("GGML_OPENVINO_ALLOW_VIRTUAL");
    return v && v[0] == '1';
}

// validate "HETERO:A,B[,C...]" against the enumerated physical devices; true when accepted
static bool virtual_device_acceptable(const std::string & device_name,
                                      const std::vector<std::string> & available_devices) {
    if (!allow_virtual_routing() || !is_virtual_routing_device(device_name)) {
        return false;
    }
    const auto colon = device_name.find(':');
    if (colon == std::string::npos) {
        return false;  // bare HETERO/AUTO/MULTI without sub-device list: refuse
    }
    std::string subs = device_name.substr(colon + 1);
    if (subs.empty()) {
        return false;
    }
    size_t pos = 0;
    while (pos <= subs.size()) {
        const auto comma = subs.find(',', pos);
        const auto sub   = subs.substr(pos, comma == std::string::npos ? comma : comma - pos);
        if (sub.empty() || std::find(available_devices.begin(), available_devices.end(), sub) ==
                               available_devices.end()) {
            return false;  // every member must be a real enumerated device
        }
        if (comma == std::string::npos) {
            break;
        }
        pos = comma + 1;
    }
    return true;
}

static std::vector<std::string> ov_enumerate_devices() {
    std::vector<std::string> result;

    for (const auto & device : ov_singleton_core().get_available_devices()) {
        if (!is_virtual_routing_device(device)) {
            result.push_back(device);
        }
    }

    if (result.empty()) {
        result.push_back("CPU");
    }

    std::sort(result.begin(), result.end());
    result.erase(std::unique(result.begin(), result.end()), result.end());
    return result;
}

std::string ggml_openvino_get_device_description(const std::string & device_name) {
    std::string description = device_name;
    try {
        description = ov_singleton_core().get_property(device_name, ov::device::full_name);
    } catch (...) {
        return device_name;
    }

    if (has_prefix(device_name, "NPU")) {
        try {
            const std::string arch = ov_singleton_core().get_property(device_name, "DEVICE_ARCHITECTURE").as<std::string>();
            if (!arch.empty()) {
                description += " (NPU " + arch + ")";
            }
        } catch (...) {
        }
    }

    return description;
}

// requested: GGML_OPENVINO_DEVICE, nullptr if unset. available_devices is never empty (see ov_enumerate_devices)
static std::string resolve_openvino_device_name(const std::vector<std::string> & available_devices,
                                                const char * requested) {
    auto available = [&](const std::string & name) {
        return std::find(available_devices.begin(), available_devices.end(), name) != available_devices.end();
    };
    if (requested == nullptr) {
        return available("CPU") ? "CPU" : available_devices.front();
    }
    if (!available(requested)) {
        if (virtual_device_acceptable(requested, available_devices)) {
            return requested;
        }
        // No fallback to CPU (easy to miss) and no GPU -> GPU.0 alias (with iGPU + dGPU, GPU.0 is often the
        // wrong one). List the devices here: --list-devices initializes this backend and would abort too.
        std::string list;
        for (const std::string & name : available_devices) {
            list += "\n  " + name + ": " + ggml_openvino_get_device_description(name);
        }
        GGML_ABORT("GGML OpenVINO Backend: GGML_OPENVINO_DEVICE=%s is not available. "
                   "Set it to one of the available OpenVINO devices:%s",
                   requested, list.c_str());
    }
    return requested;
}

// =====================================================
// Device Configuration Implementations
// =====================================================

void ggml_openvino_device_config::init() {
    static std::mutex mutex;
    std::lock_guard<std::mutex> lock(mutex);
    if (initialized) {
        return;
    }
    // Set up front: a failed OpenCL setup below is not retried on every call
    initialized = true;

    // All recognized GGML_OPENVINO_* env vars. Their values are cached here
    // once at backend init time and read back via ggml_openvino_getenv_str()
    // (raw string) or ggml_openvino_getenv_int() (integer / boolean toggle).
    static constexpr const char * env_var_names[] = {
        // String values (use ggml_openvino_getenv_str)
        "GGML_OPENVINO_DEVICE",
        "GGML_OPENVINO_CACHE_DIR",
        "GGML_OPENVINO_SPILL_DIR",
        "GGML_OPENVINO_DEBUG_NODE",
        "GGML_OPENVINO_COMPILED_MODEL_CACHE_DIR",
        "GGML_OPENVINO_COMPILED_MODEL_CACHE_ONLY",
        "GGML_OPENVINO_NPU_COMPILE_CONFIG",
        // Comma-separated KEY=VALUE pairs merged into the NPU compile config.
        "GGML_OPENVINO_NPU_COMPILE_OVERRIDES",
        // Directory for GGML_OPENVINO_DUMP_BIN: raw per-output tensor dumps of the static path.
        "GGML_OPENVINO_DUMP_BIN",
        // Integer values (use ggml_openvino_getenv_int)
        "GGML_OPENVINO_PREFILL_CHUNK_SIZE",
        // [H5B] 1 = compile prefill at the REAL chunk token count instead of the default
        // chunk size (see ov_graph_compute_static in utils.cpp). The trunk-only verify
        // graph's new op chains break dynamic-dim tracking for a subset of nodes, making
        // the chunk-padding replacement inconsistent; compiling at the real size keeps
        // tracked and untracked token dims in agreement. Decode passes are untouched.
        "GGML_OPENVINO_CHUNK_REAL",
        // 1 = build the attention mask from token positions instead of using llama.cpp's padded
        // mask (see get_ov_input_tensor_static_prefill).
        "GGML_OPENVINO_MASK_MODE",
        // Boolean toggles (treated as int flags via ggml_openvino_getenv_int)
        // One line per InferRequest creation + budget failure: live IR count, graph output
        // bytes, process working set (see ov_budget_trace in utils.cpp).
        "GGML_OPENVINO_BUDGET_TRACE",
        // 1 = background-compile the smallest decode-level graph right after the load-time
        // prefill compile. DEFAULT OFF: measured net win ~0.5 s (concurrent compile degrades
        // 1.5 s -> 8 s under the foreground; ready +1.3 s). See utils.cpp spawn-site comment.
        "GGML_OPENVINO_PREBUILD_DECODE",
        // 1 = keep the embedding/lm_head table in Q8_0_C instead of F16 on the NPU (tied
        // embeddings read it in full every decode step; re-test of a 2026-10-31 execute fail).
        "GGML_OPENVINO_EMBD_Q8_0",
        "GGML_OPENVINO_STATEFUL_EXECUTION",
        "GGML_OPENVINO_PROFILING",
        "GGML_OPENVINO_DUMP_CGRAPH",
        "GGML_OPENVINO_DUMP_IR",
        "GGML_OPENVINO_DEBUG_INPUT",
        "GGML_OPENVINO_DEBUG_OUTPUT",
        // Force the static (NPU-shape) compute path on any device, e.g. GGML_OPENVINO_DEVICE=CPU,
        // to test the static-shape translation without NPUW/real NPU hardware in the loop.
        "GGML_OPENVINO_FORCE_STATIC",
        "GGML_OPENVINO_PRINT_CGRAPH_TENSOR_ADDRESS",
        "GGML_OPENVINO_ENABLE_CACHE",
        "GGML_OPENVINO_DISABLE_CACHE",
        "GGML_OPENVINO_DISABLE_KV_SLICE",
        // 1 = compile one decode graph baked to the whole context (the pre-multi-level
        // behavior) instead of the discrete per-level graphs; see decode_attention_level in
        // utils.cpp.
        "GGML_OPENVINO_DISABLE_DECODE_LEVELS",
        "GGML_OPENVINO_ENABLE_FALLBACK",
        "GGML_OPENVINO_MANUAL_GQA_ATTN",
        // 1 = compute rope in f16 for f16 data/out (tables enter f16 once per graph) instead of
        // the f32 round-trip that pins the mul-mul-add chain to Shave (P14d, rope.cpp). Env-gated
        // pending the accuracy gates.
        "GGML_OPENVINO_ROPE_F16",
        // 1 = write the step's K/V rows outside the decode graph (executor memcpy after
        // infer) instead of through ScatterNDUpdate; attention Concat's the row back in
        // (P14e, set_rows.cpp / flash_attn_ext.cpp). Static NPU decode graphs of non-SWA
        // models only; the decoder gate enforces the rest.
        "GGML_OPENVINO_KV_HOST_WRITE",
        // 1 = register the MoE fusion passes on the NPU too (P15, translate_session.cpp);
        // default OFF keeps the unfused GatherMatmul path (see ggml_openvino_moe_npu_enabled).
        "GGML_OPENVINO_MOE_NPU",
        "GGML_OPENVINO_DISABLE_ELTWISE_RANK_ALIGN",
        "GGML_OPENVINO_MOE_OP",
        "GGML_OPENVINO_MEMORY_OPTIMIZE",
        "GGML_OPENVINO_RELEASE_WEIGHTS",
        "GGML_OPENVINO_REDUCE_COMPILE_MEM",
        "GGML_OPENVINO_LOG_UNSUPPORTED_OPS",
        "GGML_OPENVINO_LOG_SWA_LAYERS",
        "GGML_OPENVINO_NATIVE_SOFTPLUS",
        // [H5B] 1 = translate GGML_OP_GATED_DELTA_NET with the reference elementary-op
        // decomposition instead of the fused ov::op::internal::GatedDeltaNet extension op,
        // whose compiled blob fails driver graph-init on drv 4.297 (see gated_delta_net.cpp).
        "GGML_OPENVINO_GDN_REF",
        // [H5C-R8] N>0: for static GDN token count T <= N, emit the reference delta-rule
        // recurrence as straight-line ops instead of an ov::Loop (drops the per-layer loop
        // function-call boundary on the NPU). 0/absent keeps the Loop.
        "GGML_OPENVINO_GDN_REF_UNROLL",
        "GGML_OPENVINO_DISABLE_REMOTE_OUTPUTS",
        "GGML_OPENVINO_REQUANT_KQUANT",
        // 1 = requantize token_embd/output (the tied lm_head) to grouped u4 on the NPU too,
        // instead of the default F16 constant (see ggml_openvino_get_requant_type): halves the
        // per-step lm_head read (~524 MB f16 -> ~131 MB u4), at a top-1 accuracy cost to measure.
        "GGML_OPENVINO_REQUANT_EMBD_Q4",
        // [H5C-R5] 1 = requantize output.weight (lm_head, 540 MB Q8_0_C by default) to grouped u4
        // (Q4_0_128, 286 MB) on the NPU. Cuts ~254 MB of the per-pass weight stream (~6 ms at the
        // measured ~41 GB/s effective NPU bandwidth); accuracy/acceptance cost must be gated.
        "GGML_OPENVINO_REQUANT_OUTPUT_Q4",
        "GGML_OPENVINO_DISABLE_KV_STATE_RELAYOUT",
        // Build the precise (but O(n_nodes)) graph cache key. Needed by op tests.
        "GGML_OPENVINO_FULL_GRAPH_KEY",
    };

    for (const char * const & env_var : env_var_names) {
        auto * env = getenv(env_var);
        if (env) {
            environment_variables[env_var] = env;
        }
    }

    available_devices = ov_enumerate_devices();
    device_name = resolve_openvino_device_name(available_devices, ggml_openvino_getenv_str("GGML_OPENVINO_DEVICE"));
    is_npu = has_prefix(device_name, "NPU");

    ggml_openvino_model_cache_init();

    const char * cache_dir = ggml_openvino_getenv_str("GGML_OPENVINO_CACHE_DIR");
    if (has_prefix(device_name, "NPU")) {
        compile_config = {
            {"NPU_COMPILER_DYNAMIC_QUANTIZATION", "YES"   },
            {"NPU_USE_NPUW",                      "YES"   },
            {"NPUW_DEVICES",                      "NPU"   },
            // FOLD=NO since 2026-11-04 (P12): NPUW weight folding materializes dequant
            // "cluster" patterns that serialize the step into eltwise/concat soup -- with
            // folding off, llama-bench 1.7B jumps pp512 406->778 / tg 14.1->22.5 t/s and 4B
            // pp2048(chunk256) 42.8->86 / tg 6.9->8.9 t/s, with 3-question acceptance green
            // on both models. Compile is ~10x slower cold (blob cache absorbs it). Override
            // with GGML_OPENVINO_NPU_COMPILE_OVERRIDES=NPUW_FOLD=YES to restore.
            {"NPUW_FOLD",                         "NO"    },
            {"NPUW_WEIGHTS_BANK",                 "shared"},
            {"NPUW_FUNCALL_FOR_ALL",              "YES"   },
            {"NPUW_FUNCALL_ASYNC",                "YES"   },
            {"NPUW_DQ",                           "YES"   },
            {"NPUW_DQ_FULL",                      "NO"    },
        };
        if (cache_dir && strlen(cache_dir) > 0) {
            compile_config["NPUW_CACHE_DIR"] = cache_dir;
            compile_config.insert(ov::cache_mode(ov::CacheMode::OPTIMIZE_SIZE));
            // The plugin blob cache (CACHE_DIR) as well as the NPUW IR cache (NPUW_CACHE_DIR):
            // NPUW's cache only covers its own subgraph/funccall decomposition -- graphs whose
            // weights are baked ov::Constants (the mtmd vision encoder) miss NPUW_CACHE_DIR on
            // every process start (measured: full NPUW recompile ~12 s per run, while the plugin
            // blob cache hits at ~0.4 s for the identical IR). without_npuw strips CACHE_MODE for
            // the non-NPUW route (which rejects it) but keeps CACHE_DIR, which that route accepts.
            compile_config.insert(ov::cache_dir(cache_dir));
        }
        // GGML_OPENVINO_NPU_COMPILE_OVERRIDES=KEY=VALUE,KEY=VALUE... replaces or adds top-level
        // NPU compile-config entries. The defaults above trade accuracy for NPU throughput
        // (dynamic activation quantization plus NPUW weight compression and on-device dequant),
        // which a model that was never calibrated for INT8 can react to badly. Being able to flip
        // each one at run time is what separates "the NPU is inaccurate" from "this one flag is
        // responsible", without recompiling for every combination.
        const char * overrides = ggml_openvino_getenv_str("GGML_OPENVINO_NPU_COMPILE_OVERRIDES");
        if (overrides && strlen(overrides) > 0) {
            std::string list(overrides);
            size_t pos = 0;
            while (pos < list.size()) {
                size_t comma = list.find(',', pos);
                if (comma == std::string::npos) {
                    comma = list.size();
                }
                std::string item = list.substr(pos, comma - pos);
                size_t eq = item.find('=');
                if (eq != std::string::npos) {
                    compile_config[item.substr(0, eq)] = item.substr(eq + 1);
                    GGML_LOG_INFO("ggml-openvino: NPU compile config override %s = %s\n", item.substr(0, eq).c_str(),
                                  item.substr(eq + 1).c_str());
                }
                pos = comma + 1;
            }
        }
        const char * compilation_mode_params =
            ggml_openvino_getenv_str("GGML_OPENVINO_NPU_COMPILE_CONFIG");
        if (compilation_mode_params && strlen(compilation_mode_params) > 0) {
            compile_config["NPU_COMPILATION_MODE_PARAMS"] = compilation_mode_params;
        }
    } else if (cache_dir && strlen(cache_dir) > 0) {
        compile_config.insert(ov::cache_dir(cache_dir));
        compile_config.insert(ov::cache_mode(ov::CacheMode::OPTIMIZE_SIZE));
    }

    if (ggml_openvino_getenv_int("GGML_OPENVINO_PROFILING") >= 2) {
        compile_config.insert(ov::enable_profiling(true));
    }

    // Initialize remote context with queue sharing for GPU
    if (has_prefix(device_name, "GPU")) {
        // Use the OpenCL context OpenVINO created for this device, so GPU.N gets its own device
        cl_context cl_ctx;
        try {
            auto ov_ctx = ov_singleton_core().get_default_context(device_name).as<ov::intel_gpu::ocl::ClContext>();
            cl_ctx = ov_ctx.get();
        } catch (const std::exception & e) {
            // The consumers of the remote context have no host fallback, and OpenVINO
            // already reported the device as present.
            GGML_ABORT("ggml-openvino: failed to get the OpenCL context for %s: %s", device_name.c_str(), e.what());
        }

        cl_int err;
        cl_device_id cl_device;
        err = clGetContextInfo(cl_ctx, CL_CONTEXT_DEVICES, sizeof(cl_device), &cl_device, nullptr);
        if (err != CL_SUCCESS) {
            GGML_ABORT("ggml-openvino: failed to get the OpenCL device for %s: %d", device_name.c_str(), err);
        }

        cl_platform_id cl_platform;
        err = clGetDeviceInfo(cl_device, CL_DEVICE_PLATFORM, sizeof(cl_platform), &cl_platform, nullptr);
        if (err != CL_SUCCESS) {
            GGML_ABORT("ggml-openvino: failed to get the OpenCL platform for %s: %d", device_name.c_str(), err);
        }

        cl_mem_fill_fn =
            (clEnqueueMemFillINTEL_fn) clGetExtensionFunctionAddressForPlatform(cl_platform, "clEnqueueMemFillINTEL");
        cl_mem_cpy_fn =
            (clEnqueueMemcpyINTEL_fn) clGetExtensionFunctionAddressForPlatform(cl_platform, "clEnqueueMemcpyINTEL");

        cl_ulong device_max_alloc = 0;
        err = clGetDeviceInfo(cl_device, CL_DEVICE_MAX_MEM_ALLOC_SIZE, sizeof(device_max_alloc), &device_max_alloc,
                              nullptr);
        if (err == CL_SUCCESS) {
            max_alloc_size = device_max_alloc;
        } else {
            // not fatal, ggml then allocates one buffer
            GGML_LOG_WARN("Failed to get OpenCL max allocation size: %d\n", err);
        }

        const cl_queue_properties profiling_properties[] = {
            CL_QUEUE_PROPERTIES,
            CL_QUEUE_PROFILING_ENABLE,
            0,
        };
        const cl_queue_properties * queue_properties =
            ggml_openvino_getenv_int("GGML_OPENVINO_PROFILING") >= 2 ? profiling_properties : nullptr;
        cl_queue = clCreateCommandQueueWithProperties(cl_ctx, cl_device, queue_properties, &err);
        if (err != CL_SUCCESS) {
            GGML_ABORT("ggml-openvino: failed to create the OpenCL queue for %s: %d", device_name.c_str(), err);
        }

        // Create OpenVINO remote context with queue sharing
        remote_context = ov::intel_gpu::ocl::ClContext(ov_singleton_core(), cl_queue);
    } else if (has_prefix(device_name, "NPU")) {
        // remote tensor is not used for NPU yet
        // remote_context = ov_singleton_core().get_default_context(device_name);
    }
}

ggml_openvino_device_config::~ggml_openvino_device_config() {
    if (cl_queue != nullptr) {
        clReleaseCommandQueue(cl_queue);
        cl_queue = nullptr;
    }
}

// Get the global device config singleton
ggml_openvino_device_config & ggml_openvino_get_device_config() {
    static ggml_openvino_device_config config;
    return config;
}

// Initialize device config (call during backend init)
void ggml_openvino_init_device_config() {
    ggml_openvino_get_device_config().init();
}

// Get the device name
const std::string & ggml_openvino_get_device_name() {
    return ggml_openvino_get_device_config().device_name;
}

std::vector<std::string> ggml_openvino_get_available_devices() {
    auto & config = ggml_openvino_get_device_config();
    config.init();
    return config.available_devices;
}

// Get the value of a GGML_OPENVINO_* env var as a string. Returns
// default_value when the var is unset or set to an empty string.
const char * ggml_openvino_getenv_str(const char * var, const char * default_value) {
    auto & env_map = ggml_openvino_get_device_config().environment_variables;
    auto it = env_map.find(var);
    return (it == env_map.end() || it->second.empty()) ? default_value : it->second.c_str();
}

// Get the value of a GGML_OPENVINO_* env var as an int (via std::atoi).
// Returns default_value (0) when the var is unset or empty. Used for both
// integer settings (e.g. GGML_OPENVINO_PREFILL_CHUNK_SIZE) and boolean
// toggles: "0" disables, any non-zero integer enables.
int ggml_openvino_getenv_int(const char * var, int default_value) {
    const char * v = ggml_openvino_getenv_str(var, nullptr);
    return v ? std::atoi(v) : default_value;
}

bool ggml_openvino_reduce_compile_mem_enabled() {
    const char * reduce_compile_mem = ggml_openvino_getenv_str("GGML_OPENVINO_REDUCE_COMPILE_MEM");
    if (reduce_compile_mem != nullptr) {
        return ggml_openvino_getenv_int("GGML_OPENVINO_REDUCE_COMPILE_MEM") != 0;
    }
    return ggml_openvino_getenv_int("GGML_OPENVINO_MEMORY_OPTIMIZE") != 0;
}

bool ggml_openvino_release_weights_enabled() {
    const char * release_weights = ggml_openvino_getenv_str("GGML_OPENVINO_RELEASE_WEIGHTS");
    if (release_weights != nullptr) {
        return ggml_openvino_is_gpu() && ggml_openvino_getenv_int("GGML_OPENVINO_RELEASE_WEIGHTS") != 0;
    }
    return ggml_openvino_is_gpu() && ggml_openvino_getenv_int("GGML_OPENVINO_MEMORY_OPTIMIZE") != 0;
}

// Check if running on NPU
bool ggml_openvino_is_npu() {
    return ggml_openvino_get_device_config().is_npu;
}

// P14e: un-chained host-side K/V row writes (see TranslateSession::kv_unchained_writes).
// NPU-only: the payoff is the ScatterNDUpdate family and the level-sized cache output DMA
// that NPUW schedules per step; other devices keep the chained translation untouched.
// DEFAULT ON since the strict same-cache A/B (2026-11-05): tg128 8.89 (chained) -> 12.26
// (un-chained) = +38% pure decode gain, prefill untouched, 1.7B dual-mode regression green.
// The decoder's all-or-nothing build verdict keeps every non-eligible graph fully chained,
// so the default only ever changes graphs that can carry it. GGML_OPENVINO_KV_HOST_WRITE=0
// opts out explicitly (the extra_cfg blob key flips with the default -- one cold rebuild).
bool ggml_openvino_kv_host_write_enabled() {
    // Distinguish UNSET (default ON) from an explicit =0 (opt-out). getenv_int() maps an
    // unset var to its default_value 0, so an "== 0" test on it silently turned the
    // default-ON flip into default-OFF (shipped inert in 6077ff8; caught by the tg128
    // probe: unset env measured 8.87 t/s = the chained number, where the flip promised
    // ~12.26). ggml_openvino_getenv_str() returns nullptr only when the var is absent.
    const char * v = ggml_openvino_getenv_str("GGML_OPENVINO_KV_HOST_WRITE", nullptr);
    if (v != nullptr && std::atoi(v) == 0) {
        return false;  // explicit opt-out
    }
    return ggml_openvino_is_npu();
}

// P15: try the MoE fusion passes (FuseMoeRouter/FuseMoeCompressed/...FusedGateUp) on the NPU.
// Default OFF: the passes were only ever exercised on GPU (MOECompressed has no CPU plugin
// implementation and the NPUW pipeline is unproven) -- if the NPU has no lowering the compile
// fails loudly, never silently wrong, and the env keeps the unfused GatherMatmul path.
bool ggml_openvino_moe_npu_enabled() {
    return ggml_openvino_is_npu() && ggml_openvino_getenv_int("GGML_OPENVINO_MOE_NPU") != 0;
}

bool ggml_openvino_is_gpu() {
    return has_prefix(ggml_openvino_get_device_name(), "GPU");
}

size_t ggml_openvino_max_alloc_size() {
    return ggml_openvino_get_device_config().max_alloc_size;
}

// Get the remote context for the current device (returns empty optional for CPU)
std::optional<ov::RemoteContext> ggml_openvino_get_remote_context() {
    return ggml_openvino_get_device_config().remote_context;
}

// Get the compile config for the current device
const ov::AnyMap & ggml_openvino_get_compile_config() {
    return ggml_openvino_get_device_config().compile_config;
}

// Get the OpenCL command queue for GPU operations
cl_command_queue ggml_openvino_get_cl_queue() {
    return ggml_openvino_get_device_config().cl_queue;
}

// Get the clEnqueueMemFillINTEL function pointer
clEnqueueMemFillINTEL_fn ggml_openvino_get_clEnqueueMemFillINTEL() {
    return ggml_openvino_get_device_config().cl_mem_fill_fn;
}

// Get the clEnqueueMemcpyINTEL function pointer
clEnqueueMemcpyINTEL_fn ggml_openvino_get_clEnqueueMemcpyINTEL() {
    return ggml_openvino_get_device_config().cl_mem_cpy_fn;
}

// Get requantization type for a tensor type (returns nullopt if no requant needed)
std::optional<ExtraQuantType> ggml_openvino_get_requant_type(const ggml_tensor * tensor, bool no_requant) {
    if (no_requant) {
        return std::nullopt;
    }
    if (strncmp(tensor->name, "token_embd.weight", 17) == 0) {
        // GGML_OPENVINO_REQUANT_EMBD_Q4=1 opts the tied lm_head into the same grouped u4 layout
        // every other weight uses on the NPU: the multi-level decode trim made the F16 constant
        // the largest single decode cost (13.7 ms/step, ~524 MB at ~38 GB/s), and u4 reads
        // ~131 MB instead. Accuracy trade is measured by the acceptance gate before enabling.
        if (ggml_openvino_getenv_int("GGML_OPENVINO_REQUANT_EMBD_Q4")) {
            return ExtraQuantType::Q4_0_128;
        }
        // F16 on the NPU regardless of the source type: a Q8_0 checkpoint arrives with its
        // embedding table already in Q8_0, and the Q8_0_C cluster layout there made the NPUW
        // graph fail at execute time (L0 pfnAppendGraphExecute, ZE_RESULT_ERROR_UNINITIALIZED)
        // even though the same layout works for output.weight (observed 2026-10-31, pre
        // multi-level/eviction engine). GGML_OPENVINO_EMBD_Q8_0=1 re-selects Q8_0_C: on the
        // 2026-11-03 engine the graph now RUNS but decode is strictly worse (4B bench chunk128:
        // tg128 6.95 -> 4.21 t/s, pp1900 flat at ~41) -- the cluster dequant op costs far more
        // than the halved lm_head traffic saves; same failure mode as the u4 embd
        // falsification. F16 stays: fastest embedding layout measured.
        if (ggml_openvino_getenv_int("GGML_OPENVINO_EMBD_Q8_0")) {
            return ExtraQuantType::Q8_0_C;
        }
        return ((ggml_openvino_is_npu() && (tensor->type == GGML_TYPE_Q6_K ||
                                            tensor->type == GGML_TYPE_Q8_0))
                    ? ExtraQuantType::F16
                    : ExtraQuantType::Q8_0_C);
    }
    if (strncmp(tensor->name, "output.weight", 13) == 0) {
        // [H5C-R5] output.weight (lm_head) is Q8_0_C (540 MB) by default and read in full on every
        // pass: ~17 ms of the 40.4 ms fixed cost per verify pass, the single largest streamed tensor.
        // Opting it into the same grouped u4 layout the rest of the NPU weights use (Q4_0_128,
        // 4.5 bpw -> 286 MB) saves ~254 MB/pass. Gated off by default; accuracy gate decides.
        if (ggml_openvino_is_npu() && ggml_openvino_getenv_int("GGML_OPENVINO_REQUANT_OUTPUT_Q4") &&
            tensor->ne[0] >= 128) {
            return ExtraQuantType::Q4_0_64;
        }
        return ExtraQuantType::Q8_0_C;
    }
    // By default Q6_K/Q5_K are requantized to Q8_0_C, which *inflates* 6- and 5-bit weights to 8
    // while the rest of the model stays at 4 bits, and Q4_K keeps its native group-32 layout
    // (an f16 scale plus an f16 zero point per 32 weights = 0.125 B/weight of metadata).
    // Decode of a large model is bandwidth-bound, so both cost throughput.
    //
    // GGML_OPENVINO_REQUANT_KQUANT selects a 4-bit target instead. Names are
    // q4_<sym|asym><group>[_all]: <sym|asym> says whether a per-group zero point is kept, <group>
    // is the group size, and the _all suffix sends Q4_K down the same path (without it only
    // Q6_K/Q5_K are touched):
    //   q4_sym128      Q6_K/Q5_K -> Q4_0_128 (u4, group 128, symmetric)
    //   q4_sym128_all  and Q4_K too -- drops Q4_K's per-32 zero point, which costs some accuracy
    //   q4_asym64      Q6_K/Q5_K -> Q4_1_64 (u4, group 64, asymmetric)
    //   q4_asym64_all  Q6_K/Q5_K and Q4_K -> Q4_1_64 (u4, group 64, asymmetric)
    //   native         no requantization at all (keep Q6_K/Q5_K as they are)
    //
    // q4_asym64 leaves Q4_K at its native group 32. Use q4_asym64_all to keep the group size uniform.
    const char * rq = ggml_openvino_getenv_str("GGML_OPENVINO_REQUANT_KQUANT");
    auto is_opt = [rq](const char * name) {
        return rq && strcmp(rq, name) == 0;
    };
    const bool sym128 = is_opt("q4_sym128");
    const bool sym128_all = is_opt("q4_sym128_all");
    const bool asym64_all = is_opt("q4_asym64_all");
    const bool asym64 = is_opt("q4_asym64");

    // Upstream sends *every* weight to grouped 4 bit on the NPU, with no comment about why and no way
    // to decline. That is not neutral: a Q4_K_M checkpoint arrives as per-32 weights with an f16 scale
    // and an f16 zero point, and this turns it into symmetric group 128 *without the zero point* - the
    // same accuracy trade the `_all` suffix above documents, applied unconditionally, on one device
    // only. So an NPU run and a CPU run of the "same" GGUF are not evaluating the same quantization,
    // which is why comparing them as-is measures two different models.
    //
    // The override applies only when the user asked for nothing: an explicit GGML_OPENVINO_REQUANT_KQUANT
    // (q4_sym128_all, q4_asym64_all, native, ...) falls through to the normal branches, so the NPU can
    // be measured against the CPU under an identical quantization. Gating this on `!is_opt("native")`
    // instead was a bug: it swallowed every option, so default / q4_sym128_all / q4_asym64_all produced
    // byte-identical NPU dumps and the comparison proved nothing.
    //
    // `native` is worth recording as *not* a workaround: keeping Q4_K on the NPU fails to compile,
    //   [vpux-compiler] MatMul_10801 ... as_convolution: Channels count of input tensor shape and
    //   filter shape must be the same: 0 != 64
    // i.e. the plugin cannot take the grouped-Q4_K-with-zero-point layout, which is presumably why
    // upstream forces grouped 4 bit here at all.
    if (ggml_openvino_is_npu() && !rq) {
        // The omni audio encoder ("a."-prefixed mmproj tensors) is requant-sensitive: its conv
        // stacks lose cos 0.963 -> 0.9997 (projected embeddings vs the CPU static reference)
        // under the group-128 regrouping, and the collapsed embeddings made the audio answer
        // die right after "<think>" (2026-11-01 audio-regression round). Q4_0 is already the
        // NPU-standard symmetric u4 layout, so native costs nothing. The LLM weights keep the
        // group-128 regrouping: GatherMatmulCompressed is tuned for it, and native Q4_0 there
        // cost the 1.7B decode ~40% (14.5 -> 8.5 t/s) plus a mid-generation failure.
        if (tensor->type == GGML_TYPE_Q4_0 && strncmp(tensor->name, "a.", 2) == 0) {
            return std::nullopt;
        }
        // A group size larger than the row cannot be expressed. LFM3 carries attn_gate.weight
        // [2048, 16] -- half of one Q8_0 block -- and forcing it into group-128 repacking yields
        // a weight node whose scales the L0 driver rejects at AppendGraphExecute
        // (ZE_RESULT_ERROR_UNINITIALIZED on a graph that compiled fine). Narrow weights go to
        // F16 instead; they are tiny (2048x16 = 64 KB), so the memory cost is nil.
        if (tensor->ne[0] < 128) {
            return ExtraQuantType::F16;
        }
        return ExtraQuantType::Q4_0_128;
    }

    if (tensor->type == GGML_TYPE_Q4_K) {
        if (sym128_all) {
            return ExtraQuantType::Q4_0_128;
        }
        if (asym64_all) {
            return ExtraQuantType::Q4_1_64;
        }
    }
    // MoE expert weights (3D, ne[2] = n_expert) stored as Q5_1/Q8_0 are the expert-side
    // equivalent of Q6_K/Q5_K: kept at 8 bits by default while the rest of the model is at 4
    // (gemma-4 26B-A4B keeps its down projection there). Send them to 4 bits under the same
    // option, at group 64 rather than 128: the down expert has k=704, which 64 divides
    // (704/64 = 11) and 128 does not.
    if (tensor->ne[2] > 1 && (tensor->type == GGML_TYPE_Q5_1 || tensor->type == GGML_TYPE_Q8_0)) {
        if (sym128 || sym128_all) {
            return ExtraQuantType::Q4_0_64;
        }
        if (asym64 || asym64_all) {
            return ExtraQuantType::Q4_1_64;
        }
        // TODO: temporary workaround for a known OpenVINO GPU-plugin bug -- remove once the
        // plugin computes grouped 8-bit GatherMatmulCompressed correctly. This costs accuracy
        // (5/8-bit -> 4-bit) on any model it applies to, so it must not outlive the bug.
        //
        // On GPU these would otherwise stay in their native *grouped 8-bit* layout, which the GPU
        // plugin's GatherMatmulCompressed computes incorrectly -- gemma-4 26B-A4B (whose down
        // projection is Q5_1) produces garbage, while the same graph is correct on CPU. It is
        // specific to grouped 8 bit: the gate/up experts are grouped u4 *with* a zero point and
        // are fine, and Qwen3.5 / granite are fine because their Q5_K/Q6_K down projections
        // already requantize to per-channel Q8_0_C (grouped=0). Sending these to grouped 4 bit
        // avoids the broken layout and restores correct output.
        // Opt out with GGML_OPENVINO_REQUANT_KQUANT=native.
        if (ggml_openvino_is_gpu() && !is_opt("native")) {
            return ExtraQuantType::Q4_0_64;
        }
    }
    switch (tensor->type) {
    case GGML_TYPE_Q6_K:
    case GGML_TYPE_Q5_K:
        if (sym128 || sym128_all) {
            return ExtraQuantType::Q4_0_128;
        }
        if (asym64 || asym64_all) {
            return ExtraQuantType::Q4_1_64;
        }
        if (is_opt("native")) {
            return std::nullopt;
        }
        return ExtraQuantType::Q8_0_C;
    default:
        return std::nullopt;
    }
}

// =====================================================
// Extracted Layout Calculation
// =====================================================

ggml_openvino_extracted_layout ggml_openvino_get_extracted_layout(const ggml_tensor * tensor, bool use_bias) {
    ggml_openvino_extracted_layout layout = {};
    layout.is_symmetric = false;

    if (!ggml_is_quantized(tensor->type)) {
        return layout;
    }

    // Most quantized weights use the existing 2D extraction path. 3D expert weights for
    // MUL_MAT_ID (MoE) are also supported, either as MXFP4 (packed, dedicated branch below) or via the
    // generic sizing math below, which is shape-agnostic (based on total element count). Only reject 4D.
    if (tensor->ne[3] != 1) {
        return layout;
    }

    // 3D MoE expert weights that are not requantized (see below) always use the exact f16
    // zero-point extraction (see extract_quantized_weights), which needs a wider zp slot than
    // the packed integer zero point -- must be kept in sync with that function so the buffer
    // sizing here matches what process_weight_tensor actually writes.
    const bool for_gather_matmul = tensor->ne[2] > 1;

    int64_t n_elements = ggml_nelements(tensor);
    const size_t alignment = 64;  // Good for SIMD

    if (tensor->type == GGML_TYPE_MXFP4 && (tensor->ne[2] > 1 || tensor->ne[3] > 1)) {
        layout.weights_per_block = 32;
        layout.is_symmetric = true;
        layout.weights_size = ggml_nbytes(tensor);
        layout.weights_offset = 0;
        layout.total_size = layout.weights_size;
        return layout;
    }

    // Check if requantization is needed (NPU-specific)
    auto requant_type = ggml_openvino_get_requant_type(tensor, use_bias);
    if (requant_type.has_value()) {
        layout.is_requant = true;
        layout.requant_type = requant_type;

        // Special case: requant to F16 - just store F16 weights, no scales/zp
        if (requant_type.value() == ExtraQuantType::F16) {
            layout.weights_size = n_elements * sizeof(uint16_t);  // F16 = 2 bytes
            layout.total_size = layout.weights_size;
            layout.weights_offset = 0;
            // No scales/zp for F16
            return layout;
        }

        // Requant to different quantized format (e.g., Q4_0_128)
        switch (requant_type.value()) {
        case ExtraQuantType::Q4_0_128:
            layout.is_u4 = true;
            layout.weights_per_block = 128;
            layout.is_symmetric = true;
            break;
        case ExtraQuantType::Q4_1_64:
            layout.is_u4 = true;
            layout.weights_per_block = 64;
            layout.is_symmetric = false;
            break;
        case ExtraQuantType::Q4_0_64:
            layout.is_u4 = true;
            layout.weights_per_block = 64;
            layout.is_symmetric = true;
            break;
        case ExtraQuantType::Q4_0_C:
            layout.is_u4 = true;
            layout.weights_per_block = tensor->ne[0];
            layout.is_symmetric = true;
            break;
        case ExtraQuantType::Q8_0_32:
            layout.is_u4 = false;
            layout.weights_per_block = 32;
            layout.is_symmetric = true;
            break;
        case ExtraQuantType::Q8_0_C:
            layout.is_u4 = false;
            layout.weights_per_block = tensor->ne[0];
            layout.is_symmetric = true;
            break;
        case ExtraQuantType::Q8_1_C:
            layout.is_u4 = false;
            layout.weights_per_block = tensor->ne[0];
            break;
        default:
            GGML_ABORT("Code of re-quantizing to channel-wise is not updated");
        }

        if (layout.is_requant) {
            // Calculate sizes for requantized format
            layout.weights_size = layout.is_u4 ? (n_elements / 2) : n_elements;
            int64_t n_blocks = n_elements / layout.weights_per_block;
            layout.scales_size = n_blocks * sizeof(uint16_t);
            // For symmetric quantization, no zp needed (weights stored as signed)
            if (layout.is_symmetric) {
                layout.zp_size = 0;
            } else {
                layout.zp_size = layout.is_u4 ? ((n_blocks + 1) / 2) : n_blocks;
            }

            layout.weights_offset = 0;
            layout.scales_offset = ((layout.weights_size + alignment - 1) / alignment) * alignment;
            layout.zp_offset = layout.scales_offset + ((layout.scales_size + alignment - 1) / alignment) * alignment;
            layout.total_size = layout.zp_offset + layout.zp_size;
            layout.total_size = std::max(layout.total_size, ggml_nbytes(tensor));
            return layout;
        }
    }

    // Normal extraction (no requant) - determine format based on tensor type
    layout.is_u4 = false;
    layout.weights_per_block = 32;
    layout.is_symmetric = false;

    switch (tensor->type) {
    case GGML_TYPE_MXFP4:
    case GGML_TYPE_Q4_0:
        layout.is_u4 = true;
        layout.is_symmetric = true;
        break;

    case GGML_TYPE_Q4_1:
    case GGML_TYPE_Q4_K:
        layout.is_u4 = true;
        break;

    case GGML_TYPE_Q8_0:
        layout.is_symmetric = true;
        break;

    case GGML_TYPE_Q5_1:
        // u8 weights (5-bit values), asymmetric (scale + zero point)
        break;

    case GGML_TYPE_Q6_K:
        layout.weights_per_block = 16;
        layout.is_symmetric = true;
        break;

    case GGML_TYPE_Q5_K:
        break;

    default:
        // Unsupported quantization type
        return layout;
    }

    // Calculate sizes
    // Weights: U4 = n_elements/2 bytes, U8 = n_elements bytes
    layout.weights_size = layout.is_u4 ? (n_elements / 2) : n_elements;

    // Scales: F16 per block, except MXFP4 which stores one E8M0 byte per block.
    int64_t n_blocks = n_elements / layout.weights_per_block;
    layout.scales_size = n_blocks * (tensor->type == GGML_TYPE_MXFP4 ? sizeof(uint8_t) : sizeof(uint16_t));
    // For symmetric quantization, no zp needed (weights stored as signed). Asymmetric
    // for_gather_matmul (3D MoE expert) weights use an exact f16 zero point (see
    // extract_quantized_weights/make_int8_weights/make_int4_weights), which needs one f16 per
    // block instead of a packed u4/u8 integer zero point.
    if (layout.is_symmetric) {
        layout.zp_size = 0;
    } else {
        // Exact f16 zero point for every non-requant asymmetric extraction: MoE experts always
        // did (round(min/scale) error), and since the u4 host-view fix unlocked native Q4_K on
        // the CPU device the same reasoning applies model-wide (integer-zp static graphs made
        // LFM3-1.7B degenerate). Must match zp_is_f16 in process_weight_tensor and the
        // use_bias decision in extract_quantized_weights.
        layout.zp_size = n_blocks * sizeof(uint16_t);
    }

    // Layout in buffer: [weights | scales | zp] with alignment
    layout.weights_offset = 0;
    layout.scales_offset = ((layout.weights_size + alignment - 1) / alignment) * alignment;
    layout.zp_offset = layout.scales_offset + ((layout.scales_size + alignment - 1) / alignment) * alignment;
    layout.total_size = layout.zp_offset + layout.zp_size;
    layout.total_size = std::max(layout.total_size, ggml_nbytes(tensor));

    return layout;
}

ggml_openvino_tensor_extra * ggml_openvino_create_tensor_extra(const ggml_tensor * tensor, bool is_remote) {
    ov::Shape shape;
    for (int i = GGML_MAX_DIMS - 1; i >= 0; --i) {
        shape.push_back(static_cast<size_t>(tensor->ne[i]));
    }

    ov::element::Type element_type;
    switch (tensor->type) {
    case GGML_TYPE_F32:
        element_type = ov::element::f32;
        break;
    case GGML_TYPE_F16:
        element_type = ov::element::f16;
        break;
    case GGML_TYPE_BF16:
        element_type = ov::element::bf16;
        break;
    case GGML_TYPE_I32:
        element_type = ov::element::i32;
        break;
    case GGML_TYPE_I64:
        element_type = ov::element::i64;
        break;
    default:
        // GGML_LOG_WARN("%s: unsupported tensor type for ov::Tensor: %s\n", __func__, ggml_type_name(tensor->type));
        return nullptr;
    }

    auto remote_context = ggml_openvino_get_remote_context();

    std::shared_ptr<ov::Tensor> ov_tensor;
    if (is_remote) {
        GGML_ASSERT(ggml_openvino_is_gpu());
        auto gpu_context = remote_context->as<ov::intel_gpu::ocl::ClContext>();
        auto usm_tensor = gpu_context.create_tensor(element_type, shape, tensor->data);
        ov_tensor = std::make_shared<ov::intel_gpu::ocl::USMTensor>(std::move(usm_tensor));
    } else {
        ov_tensor = std::make_shared<ov::Tensor>(element_type, shape, tensor->data);
    }

    return new ggml_openvino_tensor_extra(ov_tensor);
}
