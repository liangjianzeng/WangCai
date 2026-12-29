#include "ggml-decoder.h"
#include "ggml-impl.h"
#include "ggml-openvino-extra.h"

#include <atomic>
#include <cstddef>
#include <cstdint>
#include <functional>
#include <memory>
#include <mutex>
#include <thread>
#include <openvino/runtime/core.hpp>
#include <openvino/runtime/infer_request.hpp>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <utility>
#include <vector>

// Cache key for a translated/compiled graph. Node count plus the two end node names identify a
// graph during inference, where the same few graphs repeat for the whole session. The list of
// external input names below tells those apart more precisely, but it walks every node and every
// src slot, so it is built only when GGML_OPENVINO_FULL_GRAPH_KEY is set. Op tests run many small
// graphs that can share a node count and end names, and need the full key.
struct graph_key {
    int n_nodes;
    int n_leaves;
    std::string first_node_name;
    std::string last_node_name;
    // Each entry: "<node_idx>:<src_idx>:<op_type>"
    std::vector<std::string> input_srcs;
    // [H5C-R4] Static-path prefill chunk the entry was built for. Every prefill chunk of the
    // trunk graph has the same node count and end names, so without this the cache key
    // collided across chunk sizes: the entry could only ever hold ONE chunk's decoder, and
    // alternating chunks (2/20/4 in one prompt) rebuilt the decoder (~158 ms host) and a new
    // NPU infer request on every pass. 0 = not chunk-scoped (dynamic path / legacy callers).
    int chunk = 0;

    graph_key(const ggml_cgraph * cgraph, bool include_inputs = false) : n_nodes(cgraph->n_nodes), n_leaves(cgraph->n_leafs) {
        if (n_nodes > 0) {
            first_node_name = cgraph->nodes[0]->name;
            last_node_name = cgraph->nodes[n_nodes - 1]->name;
        }

        static const bool full_key = ggml_openvino_getenv_int("GGML_OPENVINO_FULL_GRAPH_KEY") != 0;
        if (!full_key && !include_inputs) {
            return;
        }

        std::unordered_set<const ggml_tensor *> node_set;
        node_set.reserve(cgraph->n_nodes);
        for (int i = 0; i < cgraph->n_nodes; i++) {
            node_set.insert(cgraph->nodes[i]);
        }

        for (int node_idx = 0; node_idx < cgraph->n_nodes; node_idx++) {
            const ggml_tensor * node = cgraph->nodes[node_idx];
            for (int src_idx = 0; src_idx < GGML_MAX_SRC; src_idx++) {
                const ggml_tensor * src = node->src[src_idx];
                if (src == nullptr || src->buffer == nullptr || node_set.count(src) || src->buffer->usage == GGML_BACKEND_BUFFER_USAGE_WEIGHTS) {
                    continue;
                }

                input_srcs.push_back(std::to_string(node_idx) + ":" + std::to_string(src_idx) + ":" +
                    GgmlOvDecoder::compute_op_type(node));
            }
        }
    }

    bool operator==(const graph_key & other) const {
        return n_nodes == other.n_nodes && n_leaves == other.n_leaves &&
               first_node_name == other.first_node_name &&
               last_node_name == other.last_node_name && input_srcs == other.input_srcs &&
               chunk == other.chunk;
    }
};

struct graph_key_hash {
    size_t operator()(const graph_key & key) const {
        size_t hash = std::hash<int>{}(key.n_nodes);
        hash ^= std::hash<int>{}(key.n_leaves) + 0x9e3779b9 + (hash << 6) + (hash >> 2);
        if (key.n_nodes > 0) {
            hash ^= std::hash<std::string>{}(key.first_node_name) + 0x9e3779b9 + (hash << 6) + (hash >> 2);
            hash ^= std::hash<std::string>{}(key.last_node_name) + 0x9e3779b9 + (hash << 6) + (hash >> 2);
        }
        for (const auto & s : key.input_srcs) {
            hash ^= std::hash<std::string>{}(s) + 0x9e3779b9 + (hash << 6) + (hash >> 2);
        }
        hash ^= std::hash<int>{}(key.chunk) + 0x9e3779b9 + (hash << 6) + (hash >> 2);
        return hash;
    }
};

struct decoder_runtime_ctx {
    decoder_runtime_ctx(std::shared_ptr<std::mutex> mutex) : mutex(std::move(mutex)) {}

    std::shared_ptr<std::mutex> mutex;
    std::shared_ptr<GgmlOvDecoder> ptr;
    // The static path's prompt-phase decoder, kept next to ptr: once the interleaved-SWA
    // write-index rename applies to the prefill graph only, the two phases register different
    // parameter names, so one decoder object mutated through m_is_prefill can no longer serve
    // both. ptr serves decode (and the whole dynamic path); ptr_prefill serves prefill.
    std::shared_ptr<GgmlOvDecoder> ptr_prefill;
    // Static decode graphs compiled per discrete attention level (see decode_attention_level in
    // utils.cpp): NPU graphs reject dynamic shapes, so one fully-static graph per 256*2^k level
    // keeps decode work proportional to the filled cells instead of the whole context. Requests
    // live in ov_runtime_context::infer_request_cache_decode_levels (per backend context, like
    // infer_request_cache); decoders live here.
    std::map<int, std::shared_ptr<GgmlOvDecoder>> ptr_decode_levels;
};

struct ov_compiled_graph {
    ov::CompiledModel decode;
    ov::CompiledModel prefill;
    // Parameter/result names of the single model this entry holds on the dynamic path. The
    // static prefill/decode pair carries its own per-graph lists below: the two models no longer
    // share a parameter list once the interleaved-SWA write-index rename applies to prefill only
    // (see get_tensor_graph_input_ov_name), so binding one graph against the other's names fails.
    std::vector<std::string> input_names;
    std::vector<std::string> output_names;
    std::vector<std::string> input_names_prefill;
    std::vector<std::string> output_names_prefill;
    std::vector<std::string> input_names_decode;
    std::vector<std::string> output_names_decode;
};

// Only compilation and cache publication use this mutex. Requests, decoders and
// sequence state belong to individual backend contexts and never enter this cache.
struct ov_compiled_model_cache {
    std::mutex mutex;
    std::unordered_map<std::string, ov_compiled_graph> graphs;
    size_t backend_count = 0;
};

// Private to one backend instance. Only compiled_cache is shared with other
// instances; clearing these local caches cannot invalidate their requests.
struct ov_runtime_context {
    // Serializes calls on this backend only, not inference in other contexts.
    std::mutex execution_mutex;
    std::shared_ptr<ov_compiled_model_cache> compiled_cache;
    mutable std::mutex ctx_mutex;
    std::string device;
    bool stateful;
    std::unordered_map<graph_key, std::shared_ptr<decoder_runtime_ctx>, graph_key_hash> decoder_cache;
    std::unordered_map<graph_key, std::shared_ptr<ov::InferRequest>, graph_key_hash> infer_request_cache;
    std::unordered_map<graph_key, std::shared_ptr<ov::InferRequest>, graph_key_hash> infer_request_cache_prefill;
    // Static decode requests per discrete attention level (see decoder_runtime_ctx::ptr_decode_levels).
    std::unordered_map<graph_key, std::map<int, std::shared_ptr<ov::InferRequest>>, graph_key_hash>
            infer_request_cache_decode_levels;
    // The decode list also serves the dynamic path (a single graph, never prefill-split).
    std::unordered_map<graph_key, std::vector<std::string>, graph_key_hash> ov_input_names_cache;
    std::unordered_map<graph_key, std::vector<std::string>, graph_key_hash> ov_output_names_cache;
    std::unordered_map<graph_key, std::vector<std::string>, graph_key_hash> ov_input_names_cache_prefill;
    std::unordered_map<graph_key, std::vector<std::string>, graph_key_hash> ov_output_names_cache_prefill;
    size_t stateful_kv_size;
    std::map<std::string, std::string> kv_state_input_name_map;
    // compute-only copies of graphs that carry unselected ggml_build_forward_select() branches
    struct compute_graph {
        ggml_cgraph graph;
        std::vector<ggml_tensor *> nodes;
    };
    std::unordered_map<const ggml_cgraph *, compute_graph> compute_graphs;

    // Background prebuild of the smallest decode-level graph (see ov_graph_compute_static's
    // spawn site): levels-active builds skip the legacy decode pair, so the first real request
    // would otherwise pay the full level-graph compile (8-20 s) inside the answer latency. The
    // thread is spawned once per backend context right after the load-time prefill compile and
    // overlaps the caller's warmup evaluation; free() MUST join it (join_prebuild) before the
    // caller may free the ggml_cgraph the worker reads.
    std::thread prebuild_thread;
    std::atomic<bool> prebuild_started{false};
    void join_prebuild() {
        if (prebuild_thread.joinable()) {
            prebuild_thread.join();
        }
    }

    ov_runtime_context() : device("CPU"), stateful(false), stateful_kv_size(0) {}

    void clear_caches_locked() {
        decoder_cache.clear();
        infer_request_cache.clear();
        infer_request_cache_prefill.clear();
        infer_request_cache_decode_levels.clear();
        ov_input_names_cache.clear();
        ov_output_names_cache.clear();
        kv_state_input_name_map.clear();
        stateful_kv_size = 0;
    }

    void clear_caches() {
        std::lock_guard<std::mutex> lock(ctx_mutex);
        clear_caches_locked();
    }
};

enum ggml_status ov_graph_compute(struct ggml_cgraph * cgraph, ggml_backend_t backend);

size_t checksum(const void * data, size_t size);

bool save_ggml_tensor_data_to_txt(const ggml_tensor * tensor, const std::string & file_path);

void print_input_tensor_info(const std::string & name, const ov::Tensor & tensor);

void print_output_tensor_info(const std::string & name, const ov::Tensor & tensor, const void * output_dst);

template <typename T>
std::vector<T> pad_input(const T * data,
                         size_t rows,
                         size_t cols,
                         size_t padded_rows,
                         size_t padded_cols,
                         T pad_value) {
    std::vector<T> padded(padded_rows * padded_cols, pad_value);

    for (size_t i = 0; i < std::min(rows, padded_rows); ++i) {
        for (size_t j = 0; j < std::min(cols, padded_cols); ++j) {
            padded[i * padded_cols + j] = data[i * cols + j];
        }
    }

    return padded;
}

template <typename T>
std::vector<T> pad_input(const ggml_tensor * tensor, size_t padded_rows, size_t padded_cols, T pad_value) {
    return pad_input<T>(reinterpret_cast<const T *>(tensor->data),
                        static_cast<size_t>(tensor->ne[1]),  // rows
                        static_cast<size_t>(tensor->ne[0]),  // cols
                        padded_rows, padded_cols, pad_value);
}

const ggml_tensor * get_inp_pos_tensor(struct ggml_cgraph * cgraph);

// Returns nullptr instead of throwing for ropeless graph fragments (2026-12-27 World-A fix for
// qwen4exp): the scheduler hands the OV backend a linear-attention/SSM subgraph that contains no
// ROPE node at all, so no position tensor exists and none is required by those nodes.
const ggml_tensor * try_get_inp_pos_tensor(struct ggml_cgraph * cgraph);

int64_t get_inp_pos_n_tokens(struct ggml_cgraph * cgraph, const ggml_tensor * inp_pos);

bool get_is_prefill(struct ggml_cgraph * cgraph, const ggml_tensor * inp_pos);

bool is_naive(struct ggml_cgraph * cgraph);

/**
 * @brief Heuristically checks whether the given computation graph is a split-model fragment.
 * @param cgraph Pointer to the GGML computation graph to analyze.
 * @return true if the graph is identified as split; otherwise false.
 */
bool is_model_splitted(struct ggml_cgraph * cgraph);
