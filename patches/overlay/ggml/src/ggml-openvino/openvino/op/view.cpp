#include "../op_table.h"
#include "../utils.h"

#include <cstdlib>
#include <cstdio>
#include <sstream>

#include <openvino/op/concat.hpp>
#include <openvino/op/constant.hpp>
#include <openvino/op/gather.hpp>
#include <openvino/op/reshape.hpp>
#include <openvino/op/shape_of.hpp>
#include <openvino/op/slice.hpp>

namespace ov {
namespace frontend {
namespace ggml {
namespace op {

OutputVector translate_view(const NodeContext & context) {
    num_inputs_check(context, 1, 1);
    const bool view_dbg = std::getenv("GGML_OPENVINO_DEBUG_VIEW") != nullptr;
    if (view_dbg) {
        std::ostringstream o;
        o << "translate_view node=" << context.get_name() << " op_case=" << context.get_op_case()
          << " in=" << context.get_input(0).get_partial_shape() << " dst=" << context.get_output_shape()
          << " off=" << context.get_output_op_offset();
        fprintf(stderr, "ggml-openvino: %s\n", o.str().c_str());
    }

    if (context.get_op_case() == 1 && !context.is_static()) {
        // Non-static identity pass-through for VIEWs over a GATED_DELTA_NET combined output;
        // the consuming op (CPY/RMS_NORM) does its own runtime-correct slicing on the full
        // tensor (see ggml-decoder.cpp compute_op_case, GGML_OP_VIEW).
        // [H5B-FIX] Guarded with !is_static(): on the static path, op_case=1 is only set for
        // GDN-source VIEWs whose consumers (translate_session.cpp op_case==2 branch) read the
        // full tensor. CONCAT-source VIEWs now fall through to op_case=0 so that
        // process_view_input_new can materialize the correct single-dim slice for CONT/CPY.
        return {context.get_input(0)};
    }

    if (!context.is_static()) {
        // On the stateless/non-static path VIEW is normally a no-op (consumers re-slice).
        // EXCEPTION: the MoE expert aggregation slices each expert plane out of
        // ffn_moe_weighted [n_embd, n_expert_used, n_tokens] with ggml_view_2d and then
        // sums the planes with a chain of ADDs (llama-graph.cpp). Those ADDs read this
        // VIEW node directly from the tensor map and do NOT re-slice, so a no-op here
        // makes every plane the full tensor and the expert sum collapses. Materialize the
        // single-expert slice here. Gated by name (ffn_moe_weighted...view) so it can't
        // affect any other view.
        const std::string & vname = context.get_name();
        if (vname.find("ffn_moe_weighted") != std::string::npos) {
            auto src_ps = context.get_input_shape(0);
            auto dst_ps = context.get_output_shape();
            if (src_ps.rank().is_static() && dst_ps.rank().is_static() && src_ps.rank() == dst_ps.rank() &&
                src_ps.is_static() && dst_ps.is_static()) {
                auto sst = context.get_input_stride(0);
                auto dst = context.get_output_stride();
                size_t voff = context.get_output_op_offset();
                auto ss = src_ps.to_shape();
                auto dd = dst_ps.to_shape();
                const size_t nd = ss.size();
                // Stateful models drop the leading size-1 batch dim, so the real OV tensor can
                // be one rank lower than the ggml shape metadata above. Axis indices derived
                // from that metadata must be shifted down by the difference before they are
                // used as OV axes. Bail out if the dims we would drop are not all 1.
                const auto in_rank = context.get_input(0).get_partial_shape().rank();
                const int axis_shift =
                    in_rank.is_static() ? (int) nd - (int) in_rank.get_length() : 0;
                bool shift_ok = axis_shift >= 0 && (size_t) axis_shift < nd;
                for (int a = 0; a < axis_shift && shift_ok; ++a) {
                    shift_ok = (ss[a] == 1 && dd[a] == 1);
                }
                if (shift_ok && sst.size() == nd && dst.size() == nd) {
                    // Map each dst axis of size>1 to a src axis with equal (size,stride);
                    // the unmatched src axis of size>1 is the indexed expert axis.
                    // dst_to_src[d] records which src axis each dst axis came from, so we can
                    // later pull the dynamic (token) dim from the right source axis at runtime.
                    std::vector<bool> used(nd, false);
                    std::vector<int> dst_to_src(nd, -1);
                    bool ok = true;
                    for (size_t d = 0; d < nd; ++d) {
                        if (dd[d] == 1) {
                            continue;
                        }
                        int found = -1;
                        for (size_t s = 0; s < nd; ++s) {
                            if (!used[s] && ss[s] == dd[d] && sst[s] == dst[d]) {
                                found = (int) s;
                                break;
                            }
                        }
                        if (found < 0) {
                            ok = false;
                            break;
                        }
                        used[found] = true;
                        dst_to_src[d] = found;
                    }
                    int dropped = -1;
                    if (ok) {
                        for (size_t s = 0; s < nd; ++s) {
                            if (!used[s] && ss[s] > 1) {
                                if (dropped >= 0) {
                                    ok = false;
                                    break;
                                }
                                dropped = (int) s;
                            }
                        }
                    }
                    if (ok && dropped >= 0) {
                        const size_t dstr = sst[dropped];
                        const int64_t dsz = (int64_t) ss[dropped];
                        if (dstr > 0 && voff % dstr == 0) {
                            const int64_t sel = (int64_t) (voff / dstr);
                            if (sel >= 0 && sel < dsz) {
                                ov::Output<ov::Node> sl = std::make_shared<ov::op::v8::Slice>(
                                    context.get_input(0),
                                    ov::op::v0::Constant::create(ov::element::i64, {1}, {sel}),
                                    ov::op::v0::Constant::create(ov::element::i64, {1}, {sel + 1}),
                                    ov::op::v0::Constant::create(ov::element::i64, {1}, {1}),
                                    ov::op::v0::Constant::create(ov::element::i64, {1},
                                                                 {dropped - axis_shift}));
                                // Build the reshape target from the (concrete) dst shape, but
                                // keep the dynamic token axis dynamic instead of freezing it
                                // to the captured n_tokens. Without this the constant dst
                                // shape bakes in the prefill token count and the static value
                                // flows downstream, turning every later decoder layer static
                                // (the GPU in-place-concat KV-cache bug). The token axis is
                                // PERMUTED between the sliced input and the dst (e.g. input
                                // [1,tok,expert,emb] -> dst [1,1,tok,emb]), so special_zero
                                // (which copies the same-position dim) is not enough: pull the
                                // dynamic dim from the correct SOURCE axis via ShapeOf+Gather
                                // and place it at the dst token position.
                                const int32_t dyn = context.get_op_dynamic_dim();  // output ggml axis, -1 if none
                                // still in ggml metadata axis space; get_shape() reverses ggml order
                                int dst_ov_axis = (dyn != -1) ? ((int) nd - 1 - (int) dyn) : -1;
                                int src_ov_axis = (dst_ov_axis >= axis_shift && dst_ov_axis < (int) nd)
                                                      ? dst_to_src[dst_ov_axis]
                                                      : -1;
                                if (dst_ov_axis >= 0 && src_ov_axis >= axis_shift) {
                                    // target = concat of per-axis scalars; the token axis is a
                                    // runtime Gather of the slice's shape, the rest are constants.
                                    auto sl_shape = std::make_shared<ov::op::v3::ShapeOf>(sl, ov::element::i64);
                                    auto tok_dim = std::make_shared<ov::op::v8::Gather>(
                                        sl_shape,
                                        ov::op::v0::Constant::create(ov::element::i64, {1},
                                                                     {src_ov_axis - axis_shift}),
                                        ov::op::v0::Constant::create(ov::element::i64, {}, {0}));
                                    ov::OutputVector parts;
                                    for (int a = axis_shift; a < (int) nd; ++a) {
                                        if (a == dst_ov_axis) {
                                            parts.push_back(tok_dim);
                                        } else {
                                            parts.push_back(ov::op::v0::Constant::create(
                                                ov::element::i64, {1}, {(int64_t) dd[a]}));
                                        }
                                    }
                                    auto dc = std::make_shared<ov::op::v0::Concat>(parts, 0);
                                    auto rs = std::make_shared<ov::op::v1::Reshape>(sl, dc, false);
                                    return rename_outputs_with_suffix({rs}, context.get_name());
                                }
                                std::vector<int64_t> dd_ov(dd.begin() + axis_shift, dd.end());
                                auto dc = ov::op::v0::Constant::create(ov::element::i64, {dd_ov.size()}, dd_ov);
                                auto rs = std::make_shared<ov::op::v1::Reshape>(sl, dc, false);
                                return rename_outputs_with_suffix({rs}, context.get_name());
                            }
                        }
                    }
                }
            }
        }
        return {context.get_input(0)};
    }

    auto input = context.get_input(0);
    auto src_shape = context.get_input_shape(0);
    auto dst_shape = context.get_output_shape();

    if (src_shape.rank().is_dynamic() || dst_shape.rank().is_dynamic()) {
        return {input};
    }

    int64_t src_elems = 1;
    int64_t dst_elems = 1;
    for (int64_t i = 0; i < src_shape.rank().get_length(); ++i) {
        if (src_shape[i].is_dynamic()) {
            return {input};
        }
        src_elems *= src_shape[i].get_length();
    }
    for (int64_t i = 0; i < dst_shape.rank().get_length(); ++i) {
        if (dst_shape[i].is_dynamic()) {
            return {input};
        }
        dst_elems *= dst_shape[i].get_length();
    }

    if (dst_elems >= src_elems) {
        return {input};
    }

    auto src_stride = context.get_input_stride(0);
    auto dst_stride = context.get_output_stride();
    size_t view_offset = context.get_output_op_offset();

    bool same_stride = (src_stride.size() == dst_stride.size());
    if (same_stride) {
        for (size_t i = 0; i < src_stride.size(); ++i) {
            if (src_stride[i] != dst_stride[i]) {
                same_stride = false;
                break;
            }
        }
    }

    if (!same_stride) {
        return {input};
    }

    auto src_ov_shape = src_shape.to_shape();
    auto dst_ov_shape = dst_shape.to_shape();
    size_t ndims = src_ov_shape.size();
    if (dst_ov_shape.size() != ndims) {
        return {input};
    }

    std::vector<int> diff_dims;
    for (size_t i = 0; i < ndims; ++i) {
        if (src_ov_shape[i] != dst_ov_shape[i]) {
            diff_dims.push_back(static_cast<int>(i));
        }
    }

    if (diff_dims.size() != 1) {
        return {input};
    }

    int slice_dim = diff_dims[0];
    int64_t dim_size = static_cast<int64_t>(src_ov_shape[slice_dim]);

    // The ggml metadata shapes above are rank-4 (leading 1s included), but the translated input
    // tensor may carry fewer axes: constants for rank-4 ggml weights with trailing 1 dims are
    // stored squeezed (e.g. ple_conv1d.weight becomes [channels, kernel] instead of
    // [1,1,channels,kernel]). Slicing with the metadata axis then walks off the real rank
    // (ov: "Axis 3 out of the tensor rank range"). Drop the leading 1 axes of the metadata space
    // and remap the slice axis/stride arithmetic onto the tensor's real shape.
    int axis_shift = 0;
    std::vector<int64_t> ov_dim_shape(src_ov_shape.begin(), src_ov_shape.end());
    {
        const auto in_ps = input.get_partial_shape();
        if (in_ps.rank().is_static() && (size_t) in_ps.rank().get_length() <= ndims) {
            axis_shift = (int) ndims - (int) in_ps.rank().get_length();
            if (axis_shift > 0) {
                bool lead_one = true;
                for (int a = 0; a < axis_shift; ++a) {
                    lead_one = lead_one && src_ov_shape[a] == 1 && dst_ov_shape[a] == 1;
                }
                if (!lead_one) {
                    return {input};
                }
                if (slice_dim < axis_shift) {
                    // slicing a squeezed size-1 axis: the view does not change the tensor
                    return {input};
                }
            }
            ov_dim_shape.clear();
            for (size_t i = 0; i < in_ps.size(); ++i) {
                if (in_ps[i].is_dynamic()) {
                    return {input};
                }
                ov_dim_shape.push_back(in_ps[i].get_length());
            }
            slice_dim -= axis_shift;
            dim_size = ov_dim_shape[slice_dim];
            ndims = ov_dim_shape.size();
        }
    }

    size_t ov_stride_for_dim = 1;
    for (size_t i = slice_dim + 1; i < ndims; ++i) {
        ov_stride_for_dim *= ov_dim_shape[i];
    }
    size_t elem_size = src_stride.back();
    if (elem_size == 0) {
        elem_size = 1;
    }

    int64_t begin_val = 0;
    if (ov_stride_for_dim > 0 && elem_size > 0) {
        begin_val = static_cast<int64_t>((view_offset / elem_size) / ov_stride_for_dim);
    }
    // [H5B-FIX] Re-derive begin_val against the ACTUAL OV extent when the ggml metadata width
    // disagrees with the compiled OV graph. view_offs is a byte offset baked into the captured
    // cgraph (qwen4exp build_conv_state_at: s_idx = ne[0] - state_cols - slot, offset = s_idx *
    // elem_size). The static OV graph carries a different runtime width on this axis (decode:
    // state_cols=3 + n_tokens=1 = 4, not the captured 5), so the metadata-derived begin_val
    // (2) walks past the real extent and the slice [2,5) clamps to [2,4) = 2 elements instead
    // of the 3 the dst expects. The view keeps a FIXED distance from the source END (the last
    // state_cols columns), so preserve that distance: begin = dim_size - (meta_width - begin_old).
    // prefill: 5 - (5 - 2) = 2 (unchanged); decode: 4 - (5 - 2) = 1 (corrects the misalignment).
    const int64_t meta_width = static_cast<int64_t>(src_ov_shape[slice_dim]);
    if (dim_size != meta_width && begin_val >= 0 && begin_val <= meta_width) {
        const int64_t dist_from_end = meta_width - begin_val;
        if (dist_from_end >= 0 && dist_from_end <= dim_size) {
            begin_val = dim_size - dist_from_end;
        }
    }
    int64_t end_val = begin_val + static_cast<int64_t>(dst_ov_shape[slice_dim + axis_shift]);
    if (end_val > dim_size) {
        end_val = dim_size;
    }

    if (view_dbg && dim_size != meta_width) {
        std::ostringstream o;
        o << "translate_view dim_size-corrected node=" << context.get_name() << " dim=" << slice_dim
          << " meta=" << meta_width << " ov=" << dim_size << " begin=" << begin_val
          << " end=" << end_val;
        fprintf(stderr, "ggml-openvino: %s\n", o.str().c_str());
    }

    if (begin_val < 0 || end_val > dim_size) {
        return {input};
    }

    auto sliced =
        std::make_shared<ov::op::v8::Slice>(input, ov::op::v0::Constant::create(ov::element::i64, {1}, {begin_val}),
                                            ov::op::v0::Constant::create(ov::element::i64, {1}, {end_val}),
                                            ov::op::v0::Constant::create(ov::element::i64, {1}, {1}),
                                            ov::op::v0::Constant::create(ov::element::i64, {1}, {slice_dim}));
    if (view_dbg) {
        fprintf(stderr, "ggml-openvino: translate_view slice node=%s dim=%d begin=%lld end=%lld dim_size=%lld\n",
                context.get_name().c_str(), slice_dim, (long long) begin_val, (long long) end_val,
                (long long) dim_size);
    }

    sliced->set_friendly_name(context.get_output_name());
    return {sliced->output(0)};
}

}  // namespace op
}  // namespace ggml
}  // namespace frontend
}  // namespace ov
