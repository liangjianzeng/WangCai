#include "../node_context.h"
#include "ggml-impl.h"
#include "../op_table.h"
#include "../translate_session.h"
#include "../utils.h"

#include <cassert>
#include <climits>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <memory>
#include <openvino/core/node.hpp>
#include <openvino/op/add.hpp>
#include <openvino/op/unsqueeze.hpp>
#include <openvino/op/scatter_nd_update.hpp>
#include <openvino/op/slice.hpp>
#include <openvino/core/node_output.hpp>
#include <openvino/core/type.hpp>
#include <openvino/frontend/exception.hpp>
#include <openvino/op/broadcast.hpp>
#include <openvino/op/concat.hpp>
#include <openvino/op/constant.hpp>
#include <openvino/op/convert.hpp>
#include <openvino/op/gather.hpp>
#include <openvino/op/mod.hpp>
#include <openvino/op/reshape.hpp>
#include <openvino/op/scatter_elements_update.hpp>
#include <openvino/op/scatter_update.hpp>
#include <openvino/op/shape_of.hpp>
#include <openvino/op/slice.hpp>
#include <openvino/op/squeeze.hpp>
#include <openvino/op/transpose.hpp>
#include <vector>

namespace ov {
namespace frontend {
namespace ggml {
namespace op {

OutputVector translate_set_rows(const NodeContext & context) {
    num_inputs_check(context, 3, 3);

    auto data = process_view_input_new(context, 0);
    auto indices = process_view_input_new(context, 1);
    auto dst = process_view_input_new(context, 2);

    data = std::make_shared<ov::op::v0::Convert>(data, context.get_output_type());

    const auto indices_shape = context.get_input_shape(1);
    const bool multidim_indices = indices_shape.rank().is_static() &&
                                  indices_shape.rank().get_length() == 4 &&
                                  ((indices_shape[1].is_static() && indices_shape[1].get_length() > 1) ||
                                   (indices_shape[2].is_static() && indices_shape[2].get_length() > 1));

    auto axes = ov::op::v0::Constant::create(ov::element::i64, ov::Shape{}, {2});

    // P14e (GGML_OPENVINO_KV_HOST_WRITE): the K/V row leaves the graph instead of being
    // ScatterNDUpdated into the cache. Publish {cache parameter, converted cur row} to the
    // session (keyed by the cache leaf's tensor-map name, which is how flash_attn_ext resolves
    // its k/v views) and return them as the two outputs the decoder named
    // {cache_name, cache_name+"@KVcur"}: the in-place alias rewrite then maps the cache name to
    // the plain parameter (attention reads rows [0, level-1) from it and Concat's the cur row),
    // and the executor copies the row into the host cache buffer after infer. The decoder
    // predicate already limits this to static NPU decode graphs and to the FULL-attention
    // caches (SWA rings stay chained); only the ScatterND-family shape prerequisites remain here.
    const auto & host_write_dst_shape = context.get_input_shape(2);
    if (context.is_unchained_set_rows() && !multidim_indices && context.is_static() && !context.is_prefill() &&
        host_write_dst_shape.rank().is_static() && host_write_dst_shape[2].is_static() &&
        host_write_dst_shape[3].is_static()) {
        const int64_t row_size_hw = host_write_dst_shape[3].get_length();
        auto upd = std::make_shared<ov::op::v1::Reshape>(
            data,
            ov::op::v0::Constant::create(ov::element::i64, {4}, {(int64_t) 1, (int64_t) 1, (int64_t) 1, row_size_hw}),
            false);
        auto session = context.get_translate_session();
        if (session) {
            auto & unchained = session->kv_unchained_writes();
            std::string cache_key = context.get_input_names().at(2);
            const size_t view_n = context.get_view_input_size(2);
            if (view_n > 0) {
                const std::string leaf = context.get_view_input_src_name(2, view_n - 1);
                if (!leaf.empty()) {
                    cache_key = leaf;
                }
            }
            unchained[cache_key] = {dst, upd};
            // llama hands the attention the SET_ROWS OUTPUT tensor (not a cache view) for the
            // freshly written K/V: register under the output name too so the flash_attn_ext
            // lookup finds this entry whichever handle the layer wired into its k/v inputs.
            for (const auto & out_name : context.get_output_names()) {
                if (out_name.size() > 6 && out_name.compare(out_name.size() - 6, 6, "@KVcur") == 0) {
                    continue;
                }
                unchained[out_name] = {dst, upd};
            }
        }
        // NEVER rename dst here: for the full-attention caches dst IS the cache Parameter
        // itself, and rename_outputs_with_suffix rewrites the node's friendly_name -- which is
        // exactly the key the executor binds graph inputs by (param->get_friendly_name() in
        // ov_graph_compute). The relabelled parameter then misses m_model_inputs/m_inputs and
        // every decode step dies with "no ggml tensor is bound for graph input
        // '<cache>_<cache> (view)#n<idx>'" (the double name was this rename). Result names come
        // from the decoder's output names (translate_session.cpp), not from producer friendly
        // names, so the rename on dst was purely cosmetic; only the fresh `upd` row keeps the
        // debug suffix.
        return { dst, rename_outputs_with_suffix({ upd }, context.get_name())[0] };
    }

    Output<Node> res;
    if (context.is_stateful()) {
        int concat_axis = 1;
        int64_t dim2 = dst.get_partial_shape()[2].get_length();
        int64_t dim3 = dst.get_partial_shape()[3].get_length();
        data = std::make_shared<ov::op::v1::Reshape>(
            data, ov::op::v0::Constant::create(ov::element::i64, {4}, {(int64_t) 1, (int64_t) -1, dim2, dim3}), false);
        res = std::make_shared<ov::op::v0::Concat>(OutputVector{dst, data}, concat_axis);
    } else if (multidim_indices) {
        auto updates_shape = std::make_shared<ov::op::v3::ShapeOf>(data, ov::element::i64);

        auto indices_rank3 = std::make_shared<ov::op::v0::Squeeze>(
            indices, ov::op::v0::Constant::create(ov::element::i64, {1}, {0}));
        auto one = ov::op::v0::Constant::create(ov::element::i64, {1}, {1});
        auto indices_rank4_shape = std::make_shared<ov::op::v0::Concat>(OutputVector{get_dimensions(updates_shape, {0, 1, 2}), one}, 0);
        auto indices_rank4 = std::make_shared<ov::op::v1::Reshape>(indices_rank3, indices_rank4_shape, false);
        auto broadcasted_indices = std::make_shared<ov::op::v3::Broadcast>(indices_rank4, updates_shape);

        res = std::make_shared<ov::op::v3::ScatterElementsUpdate>(dst, broadcasted_indices, data, axes);
    } else {
        auto row_size = context.get_input_shape(2)[3].get_length();
        std::shared_ptr<ov::Node> ind_squeezed = std::make_shared<ov::op::v0::Squeeze>(
            indices, ov::op::v0::Constant::create(ov::element::i64, {3}, {0, 1, 2}));
        // The static decode graph keeps the two interleaved-SWA write-index inputs merged into
        // one parameter: NPUW compiles that graph's numerics correctly only in the one-parameter
        // shape it was first validated with, and adding the second (value-equal below the ring)
        // parameter makes every decode-step output come back NaN on the device -- while the same
        // rename on the prefill graph, and on both graphs of the dynamic path, is harmless. See
        // the rename's comment in get_tensor_graph_input_ov_name() (ggml-decoder.cpp).
        //
        // The merged parameter carries the full-attention cache's cell ids, which outgrow the
        // SWA ring's row count once the sequence passes n_swa -- the exact out-of-bounds scatter
        // this file used to crash on. Wrap the index in a Mod against the destination's row
        // count: the identity for every id a decode step can hold (cells stay below -c), the
        // ring wrap for the SWA destinations past it.
        const auto & idx_name = context.get_input_names().at(1);
        const auto dst_shape = context.get_input_shape(2);
        auto data_reshaped = std::make_shared<ov::op::v1::Reshape>(
            data,
            ov::op::v0::Constant::create(ov::element::i64, {4},
                                         {(int64_t) 1, (int64_t) 1, (int64_t) -1, (int64_t) row_size}),
            false);
        if (context.is_static() && dst_shape[2].is_static()) {
            // The NPU device's lowering of ScatterUpdate (through the NPUW pipeline) fails to
            // commit the write for index 0: the static prefill's iota [0..n) loses exactly its
            // 0, leaving the context-init decode warmup's dummy K/V in cache row 0 (rows 1..n
            // land; decode indices are nonzero and land; the same translation is correct on
            // CPU). ScatterND takes a different lowering path, so route the prefill write
            // through it: indices become [N,3] rows (0,0,idx) selecting full [512] rows of the
            // [1,1,rows,D] cache, updates become [N,D].
            //
            // 2026-11-01: extended to the static decode graph. Graph-output dumps proved the
            // decode K value correct pre-write (dbg_k post-norm cos 0.997+ on NPU) while the
            // cached row keeps correct values only in the even 128-blocks (h0/h2) and stale,
            // build-independent garbage in the odd blocks (h1/h3) -- the decode ScatterUpdate
            // lowering commits only half of each 512-element K row, and the correct odd-head
            // blocks appear nowhere else in the cache. V is unaffected (same op, same shapes,
            // only the dst parameter differs); prefill writes via ScatterND were complete.
            // This write defect is the answer-quality root cause: attention reads the garbled
            // BOS row at every decode step.
            const int64_t dst_rows = dst_shape[2].get_length();
            const int64_t d = dst_shape[3].get_length();
            // The merged index parameter carries the full-attention cache's cell ids, which
            // outgrow the SWA ring's row count once the sequence passes n_swa -- the exact
            // out-of-bounds scatter this file used to crash on. Wrap the index in a Mod against
            // the destination's row count: the identity for every id a decode step can hold
            // (cells stay below -c), the ring wrap for the SWA destinations past it.
            //
            // P14 (2026-11-04): every K/V scatter in the graph rebuilt the identical index
            // chain below -- 2*n_layer copies of ~8 small nodes that NPUW schedules per
            // instance (4B decode: 72 scatters ~= 570 nodes, and the profiled Concat count
            // matched them one-for-one, so the compiler's own CSE never merged them across
            // subgraphs). The chain depends only on the indices output, the destination row
            // count and whether the SWA-wrap Mod applies, so one instance per
            // (indices node, dst_rows, mod) is shared per graph via the translate session.
            const bool mod_applied = context.is_static() && !context.is_prefill() &&
                                     (idx_name == "attn_inp_k_idxs" || idx_name == "attn_inp_v_idxs");
            Output<Node> nd_idx;
            auto session = context.get_translate_session();
            bool shared_hit = false;
            if (session) {
                TranslateSession::ScatterIdxKey memo_key{indices.get_node(), dst_rows, mod_applied};
                auto & memo = session->shared_scatter_idx_chain();
                auto memo_it = memo.find(memo_key);
                if (memo_it != memo.end()) {
                    nd_idx = memo_it->second;
                    shared_hit = true;
                }
            }
            if (!shared_hit) {
                auto squeezed = ind_squeezed;
                if (mod_applied) {
                    squeezed = std::make_shared<ov::op::v1::Mod>(
                        squeezed, ov::op::v0::Constant::create(ov::element::i64, ov::Shape{}, {dst_rows}));
                }
                auto idx_i64 = std::make_shared<ov::op::v0::Convert>(squeezed, ov::element::i64);
                auto n_rows = std::make_shared<ov::op::v3::ShapeOf>(idx_i64, ov::element::i64);
                auto two = ov::op::v0::Constant::create(ov::element::i64, ov::Shape{1}, {2});
                auto prefix = std::make_shared<ov::op::v3::Broadcast>(
                    ov::op::v0::Constant::create(ov::element::i64, ov::Shape{1, 2}, std::vector<int64_t>{0, 0}),
                    std::make_shared<ov::op::v0::Concat>(OutputVector{n_rows, two}, 0));
                auto idx_col = std::make_shared<ov::op::v0::Unsqueeze>(idx_i64, ov::op::v0::Constant::create(ov::element::i64, {1}, {1}));
                nd_idx = std::make_shared<ov::op::v0::Concat>(OutputVector{prefix, idx_col}, 1);
                if (session) {
                    TranslateSession::ScatterIdxKey memo_key{indices.get_node(), dst_rows, mod_applied};
                    session->shared_scatter_idx_chain().emplace(memo_key, nd_idx);
                }
            }
            auto upd_flat = std::make_shared<ov::op::v1::Reshape>(
                data_reshaped,
                ov::op::v0::Constant::create(ov::element::i64, ov::Shape{2}, std::vector<int64_t>{-1, d}), false);
            res = std::make_shared<ov::op::v3::ScatterNDUpdate>(dst, nd_idx, upd_flat);
        } else {
            // The merged-index SWA ring wrap (Mod) lives only in the ScatterND branch above:
            // it fired for static decode destinations, which this branch can no longer reach
            // (is_static + static dst_shape[2] always routes to ScatterND), and its old
            // dynamic-dst placement would have thrown in get_length() before ever wrapping.
            // Dynamic-path graphs (is_static() == false) never matched the old condition.
            res = std::make_shared<ov::op::v3::ScatterUpdate>(dst, ind_squeezed, data_reshaped, axes);
        }
    }

    // In-place SET_ROWS whose destination is a strict slice of a larger tensor (qwen4exp QSA
    // kpool scatter: dst view [1,1,4096,128] of the indexer key cache [1,1,4096,256]). The ggml
    // op is in-place on the base; every later VIEW of the cache and the graph output that writes
    // the cache back resolve through the base's tensor-map entry. Returning only the 128-wide
    // slice published a 128-wide tensor as the base (views then re-sliced at offset 128 ->
    // zero-length Slice) or, left unpublished, dropped the scatter from the cache output. Splice
    // the updated slice back into the untouched remainder of the base along the sliced dim so the
    // graph always publishes the full cache.
    if (!context.is_stateful()) {
        const size_t view_n = context.get_view_input_size(2);
        std::string base_name = view_n > 0 ? context.get_view_input_src_name(2, view_n - 1) : std::string();
        auto base = context.get_input(2);
        if (!base_name.empty()) {
            try {
                base = context.get_input(base_name);
            } catch (const std::exception &) {
                // keep the view-resolved input
            }
        }
        const auto base_ps = base.get_partial_shape();
        const auto dst_ps = dst.get_partial_shape();
        const auto res_ps = res.get_partial_shape();
        if (std::getenv("GGML_OPENVINO_DEBUG_VIEW") != nullptr) {
            fprintf(stderr,
                    "ggml-openvino: subview-dbg node=%s view_n=%zu base_name='%s' base=%s dst=%s res=%s offs=[%zu]\n",
                    context.get_name().c_str(), view_n, base_name.c_str(), base_ps.to_string().c_str(),
                    dst_ps.to_string().c_str(), res_ps.to_string().c_str(),
                    view_n > 0 ? context.get_view_input_offset(2, 0) : (size_t) 0);
            fflush(stderr);
        }
        if (view_n > 0 && base_ps.rank().is_static() && dst_ps.rank().is_static() && res_ps.rank().is_static() &&
            base_ps.rank().get_length() == 4 && dst_ps.rank().get_length() == 4 &&
            res_ps.rank().get_length() == 4) {
            int sliced_dim = -1;
            bool same_others = true;
            for (int d = 0; d < 4; ++d) {
                if (dst_ps[d] != base_ps[d]) {
                    if (sliced_dim != -1) {
                        same_others = false;
                        break;
                    }
                    sliced_dim = d;
                }
            }
            if (same_others && sliced_dim >= 0 && base_ps[sliced_dim].is_static() &&
                dst_ps[sliced_dim].is_static() && res_ps[sliced_dim].is_static() &&
                dst_ps[sliced_dim].get_length() < base_ps[sliced_dim].get_length() &&
                res_ps[sliced_dim] == dst_ps[sliced_dim]) {
                const int64_t B = base_ps[sliced_dim].get_length();
                const int64_t U = dst_ps[sliced_dim].get_length();
                const size_t elem_size = dst.get_element_type().size();
                int64_t dim_stride_elems = 1;
                for (int d = sliced_dim + 1; d < 4; ++d) {
                    if (!dst_ps[d].is_static()) {
                        dim_stride_elems = 0;
                        break;
                    }
                    dim_stride_elems *= dst_ps[d].get_length();
                }
                size_t off_bytes = 0;
                for (size_t vi = 0; vi < view_n; ++vi) {
                    off_bytes += context.get_view_input_offset(2, vi);
                }
                const size_t unit = elem_size > 0 && dim_stride_elems > 0
                                        ? elem_size * static_cast<size_t>(dim_stride_elems)
                                        : 0;
                if (unit > 0 && off_bytes % unit == 0) {
                    const int64_t begin = static_cast<int64_t>(off_bytes / unit);
                    if (begin >= 0 && begin + U <= B) {
                        auto axis = ov::op::v0::Constant::create(ov::element::i64, {1}, {(int64_t) sliced_dim});
                        auto zero = ov::op::v0::Constant::create(ov::element::i64, {1}, {0});
                        auto one = ov::op::v0::Constant::create(ov::element::i64, {1}, {1});
                        auto imax = ov::op::v0::Constant::create(ov::element::i64, {1}, {INT_MAX});
                        std::vector<Output<Node>> parts;
                        if (begin > 0) {
                            auto b = ov::op::v0::Constant::create(ov::element::i64, {1}, {begin});
                            parts.push_back(std::make_shared<ov::op::v8::Slice>(base, zero, b, one, axis));
                        }
                        parts.push_back(res);
                        if (begin + U < B) {
                            auto e = ov::op::v0::Constant::create(ov::element::i64, {1}, {begin + U});
                            parts.push_back(std::make_shared<ov::op::v8::Slice>(base, e, imax, one, axis));
                        }
                        if (std::getenv("GGML_OPENVINO_DEBUG_VIEW") != nullptr) {
                            fprintf(stderr,
                                    "ggml-openvino: subview-splice node=%s dim=%d begin=%lld U=%lld B=%lld parts=%zu\n",
                                    context.get_name().c_str(), sliced_dim, (long long) begin, (long long) U,
                                    (long long) B, parts.size());
                            fflush(stderr);
                        }
                        if (parts.size() > 1) {
                            res = std::make_shared<ov::op::v0::Concat>(parts, sliced_dim);
                        }
                    }
                }
            }
        }
    }

    auto dst_reshape = ov::as_type_ptr<ov::op::v1::Reshape>(dst.get_node_shared_ptr());
    if (!multidim_indices && dst_reshape) {
        // Fix the case of multiple sequences, reshape back to original shape [1, n_seq, ctx_per_seq, emb]
        // ctx_per_seq is not fixed due to llama-bench compatibility
        auto dst_shape_partial = dst_reshape->get_input_partial_shape(0);
        std::vector<int64_t> dst_shape = {dst_shape_partial[0].get_length(), dst_shape_partial[1].get_length(),
                                          dst_shape_partial[2].is_static() ? dst_shape_partial[2].get_length() : -1,
                                          dst_shape_partial[3].get_length()};
        res = std::make_shared<ov::op::v1::Reshape>(res, ov::op::v0::Constant::create(ov::element::i64, {4}, dst_shape),
                                                    false);
    }
    return rename_outputs_with_suffix({res}, context.get_name());
}

}  // namespace op
}  // namespace ggml
}  // namespace frontend
}  // namespace ov
