
#include "../node_context.h"
#include "../op_table.h"
#include "../utils.h"

#include <cstdint>
#include <sstream>
#include <memory>
#include <openvino/op/reshape.hpp>
#include <openvino/op/slice.hpp>

namespace ov {
namespace frontend {
namespace ggml {
namespace op {

OutputVector translate_cont(const NodeContext & context) {
    num_inputs_check(context, 1, 1);

    auto src_shape = context.get_input_shape(0).to_shape();
    auto dst_shape = context.get_output_shape().to_shape();

    // [H5B-FIX] Only the dynamic graph uses -1 as a runtime-inferred RESHAPE dimension.
    // On a static graph the target must stay concrete; injecting -1 here broke the
    // element-count guard (it was excluded from dst_elems and then flexed the wrong axis).
    if (!context.is_static() && context.get_op_dynamic_dim() != -1) {
        dst_shape[3 - context.get_op_dynamic_dim()] = -1;
    }

    auto input = process_view_input_new(context, 0);

    // [H5B-FIX] element-count consistency: CONT is layout-only (output elements == input
    // elements), but process_view_input_new can hand back a materialized input whose dims
    // differ from the logical dst. Two trunk-only shapes hit this:
    //   - qwen4exp conv-state tail view (node_idx=26): view record src_shape=[1,1,8192,5]
    //     (conv_input = concat(state[8192,3], transpose(x)[8192,nt])) sliced to [8192,3]
    //     while the materialized Slice only kept [8192,2] -- the view's dim-3 stride (4)
    //     equals its dim-2 stride (20) family, so dynamic-dim tracking lost the axis and
    //     the Reshape target [1,1,8192,3] (24576) no longer divides the sliced input;
    //   - hc_identity view/cont (node_idx=4, decode): expected=[1,1,2,2048] but the
    //     resolved view is [1,1,1,2048] -- the chunk-replacement in get_view_input_ov_shape
    //     baked the wrong token count.
    // The guard reads the element count from the materialized input's partial shape (NOT
    // from get_input_shape, which already carries the chunk-substituted expectation), keeps
    // every static dim, and spreads the mismatch over the token axis. Static shapes are
    // left untouched so the normal path is bit-identical.
    {
        const auto in_ps = input.get_partial_shape();
        int64_t in_elems = 1;
        bool in_all_static = in_ps.rank().is_static();
        if (in_all_static) {
            for (size_t i = 0; i < in_ps.rank().get_length(); ++i) {
                in_elems *= in_ps[i].get_length();
            }
        }
        int64_t dst_elems = 1;
        for (size_t i = 0; i < dst_shape.size(); ++i) {
            if (dst_shape[i] != -1) { dst_elems *= dst_shape[i]; }
        }
        if (in_all_static && in_elems > 0 && dst_elems > 0 && in_elems != dst_elems) {
            // [H5B-FIX] On static graphs, when the materialized input differs from the
            // metadata dst on exactly one axis (the captured cgraph's token count vs the
            // static decode n_tokens), adopt the actual input size on that axis directly.
            // E.g. hc_identity-0 (view) (cont): dst=[1,1,2,2048], actual=[1,1,1,2048].
            if (context.is_static() && in_ps.rank().get_length() == static_cast<int64_t>(dst_shape.size())) {
                size_t diff_dim = dst_shape.size();
                int diff_count = 0;
                for (size_t i = 0; i < dst_shape.size(); ++i) {
                    if (dst_shape[i] != static_cast<int64_t>(in_ps[i].get_length())) {
                        diff_dim = i;
                        ++diff_count;
                    }
                }
                if (diff_count == 1) {
                    dst_shape[diff_dim] = static_cast<int64_t>(in_ps[diff_dim].get_length());
                    std::ostringstream d;
                    d << "[H5B-DIAG] cont-fallback node=" << context.get_name()
                      << " actual_in=" << in_ps << " in_elems=" << in_elems
                      << " dst_elems=" << dst_elems
                      << " align_dim=" << diff_dim << " new_dim=" << dst_shape[diff_dim];
                    std::cerr << d.str() << std::endl;
                } else {
                    // find the dim to flex: prefer the dynamic-dim index if tracked, else dim 2.
                    // ov::Shape elements are int64_t (not Dimension): check -1 for dynamic.
                    size_t flex = 2;
                    const int dyn = context.get_op_dynamic_dim();
                    if (!context.is_static() && dyn != -1 && (size_t) (3 - dyn) < dst_shape.size() &&
                        dst_shape[3 - dyn] == -1) {
                        flex = (size_t) (3 - dyn);
                    }
                    // recompute: keep all static dims except flex, solve flex = in_elems / rest
                    int64_t rest = 1;
                    for (size_t i = 0; i < dst_shape.size(); ++i) {
                        if (i == flex) { continue; }
                        if (dst_shape[i] != -1) { rest *= dst_shape[i]; }
                    }
                    if (rest > 0 && in_elems % rest == 0) {
                        dst_shape[flex] = (int64_t) (in_elems / rest);
                        std::ostringstream d;
                        d << "[H5B-DIAG] cont-fallback node=" << context.get_name()
                          << " actual_in=" << in_ps << " in_elems=" << in_elems
                          << " dst_elems=" << dst_elems
                          << " flex_dim=" << flex << " new_dim=" << (in_elems / rest);
                        std::cerr << d.str() << std::endl;
                    }
                }
            }
        }
    }

    ov::Output<Node> res;
    res = std::make_shared<ov::op::v1::Reshape>(
        input, ov::op::v0::Constant::create(ov::element::i64, {dst_shape.size()}, dst_shape), false);

    return rename_outputs_with_suffix({res}, context.get_name());
}

}  // namespace op
}  // namespace ggml
}  // namespace frontend
}  // namespace ov
