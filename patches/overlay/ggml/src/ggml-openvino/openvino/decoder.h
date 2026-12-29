#pragma once

#include <cstdint>
#include <map>
#include <openvino/core/node.hpp>
#include <openvino/core/partial_shape.hpp>
#include <openvino/core/shape.hpp>
#include <openvino/frontend/decoder.hpp>
#include <set>
#include <string>

namespace ov {
namespace frontend {
namespace ggml {

struct ModelInputInfo {
    element::Type type;
    PartialShape shape;
};

struct ModelExtraInputInfo {
    element::Type type;
    Shape shape;
    int64_t value;
    bool is_parameter;
};

class GgmlDecoder : public DecoderBase {
public:
    virtual ov::Any get_attribute(const std::string & name) const = 0;

    virtual PartialShape get_input_shape(int node_idx, const std::string & name) const = 0;

    virtual std::vector<size_t> get_input_stride(int node_idx, const std::string & name) const = 0;

    virtual size_t get_view_input_size(int node_idx, const std::string & name) const = 0;

    virtual size_t get_view_input_offset(int node_idx, const std::string & name, size_t view_index) const = 0;

    virtual size_t get_view_input_src_offset(int node_idx, const std::string & name, size_t view_index) const = 0;

    virtual std::vector<size_t> get_view_input_stride(int node_idx,
                                                      const std::string & name,
                                                      size_t view_index) const = 0;

    virtual std::vector<size_t> get_view_input_src_stride(int node_idx,
                                                          const std::string & name,
                                                          size_t view_index) const = 0;

    virtual Shape get_view_input_ggml_shape(int node_idx, const std::string & name, size_t view_index) const = 0;

    virtual Shape get_view_input_src_ggml_shape(int node_idx, const std::string & name, size_t view_index) const = 0;

    virtual PartialShape get_view_input_ov_shape(int node_idx, const std::string & name, size_t view_index) const = 0;

    virtual PartialShape get_view_input_src_ov_shape(int node_idx,
                                                     const std::string & name,
                                                     size_t view_index) const = 0;

    virtual std::string get_view_input_name(int node_idx, const std::string & name, size_t view_index) const = 0;

    virtual std::string get_view_input_src_name(int node_idx, const std::string & name, size_t view_index) const = 0;

    virtual element::Type get_input_type(int node_idx, const std::string & name) const = 0;

    virtual size_t get_input_size() const = 0;

    virtual size_t get_input_size(int node_idx) const = 0;

    virtual void get_input_node(size_t input_port_idx,
                                std::string & producer_name,
                                std::string & producer_output_port_name,
                                size_t & producer_output_port_index) const = 0;

    virtual std::vector<std::string> get_input_names(int node_idx) const = 0;

    virtual PartialShape get_output_shape(int node_idx) const = 0;

    virtual element::Type get_output_type(const int node_idx) const = 0;

    virtual std::vector<size_t> get_output_stride(int node_idx) const = 0;

    virtual int32_t * get_input_op_params(int node_idx, const std::string & name) const = 0;

    virtual int32_t * get_output_op_params(int node_idx) const = 0;

    virtual size_t get_output_op_offset(int node_idx) const = 0;

    virtual std::vector<std::string> get_output_names(int node_idx) const = 0;

    virtual std::string get_inplace_op_src(int node_idx) const = 0;

    // Name of the written VIEW tensor when an in-place op writes a strict sub-view
    // (shape/offset differs from view_src's base tensor); empty otherwise.

    virtual bool is_view_like_alias_of(int node_idx, const std::string & view_src_name) const = 0;

    virtual const std::string & get_op_type() const = 0;

    virtual const std::string & get_op_type(int node_idx) const = 0;

    virtual const std::string & get_op_name() const = 0;

    virtual const std::string & get_op_name(int node_idx) const = 0;

    virtual void visit_subgraph(std::function<void(std::shared_ptr<GgmlDecoder>, int node_idx)> node_visitor) const = 0;

    virtual int get_op_case(int node_idx) const = 0;

    virtual const std::map<std::string, ModelInputInfo> & get_model_inputs() const = 0;
    virtual const std::map<std::string, ModelExtraInputInfo> & get_model_extra_inputs() const = 0;
    virtual const std::map<std::string, std::shared_ptr<ov::Node>> & get_model_weights() const = 0;
    virtual std::set<std::string> get_model_output_names() const = 0;

    virtual int32_t * get_rope_params() const = 0;

    virtual bool has_mixed_rope_params() const = 0;

    virtual int get_ssm_state_size() const = 0;

    virtual std::map<std::string, std::string> get_kv_param_res_names() const = 0;

    virtual bool is_static() const = 0;

    virtual bool is_stateful() const = 0;

    // True for the prompt-processing (chunked) graph, false for the one-token decode graph.
    virtual bool is_prefill() const { return false; }

    // Static graph token count (prefill chunk size or 1 for decode).
    virtual int get_static_n_tokens() const { return 1; }

    virtual bool is_splited_model() const = 0;

    // P14e (GGML_OPENVINO_KV_HOST_WRITE): true when this decoder's graph wants (full-attention)
    // KV rows written outside the graph (static NPU decode, env on, all-or-nothing build verdict).
    // The set_rows translator answers by publishing {cache param, cur row} to
    // TranslateSession::kv_unchained_writes and returning them as its two outputs; see the
    // comment there. is_unchained_set_rows narrows it to the individual SET_ROWS node.
    virtual bool kv_host_write_allowed() const { return false; }

    virtual bool is_unchained_set_rows(int node_idx) const { return false; }

    virtual int is_swa_layer(int layer) const = 0;

    virtual int32_t get_op_dynamic_dim(int node_idx) const = 0;
};

}  // namespace ggml
}  // namespace frontend
}  // namespace ov
