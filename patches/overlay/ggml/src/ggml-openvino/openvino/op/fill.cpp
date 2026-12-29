#include "../node_context.h"
#include "../op_table.h"
#include "../utils.h"
#include "ggml.h"

#include <cmath>
#include <cstdint>

#include <openvino/op/broadcast.hpp>
#include <openvino/op/constant.hpp>

namespace ov {
namespace frontend {
namespace ggml {
namespace op {

// GGML FILL sets all elements of a tensor to a constant value.
// The constant is stored as a float in op_params[0].
OutputVector translate_fill(const NodeContext & context) {
    num_inputs_check(context, 1, 1);

    float c;
    memcpy(&c, context.get_output_op_params(), sizeof(float));

    auto shape = context.get_input_shape(0).to_shape();

    // [H5B-FIX] FILL constants bake the captured cgraph's n_tokens into their shape. On the
    // static decode graph (n_tokens=1) normalize that axis so downstream elementwise ops do
    // not keep the stale token count (qwen4exp hc_identity inject0, trunk-only GDN beta/gate).
    if (context.is_static() && context.get_op_dynamic_dim() != -1) {
        const size_t ov_token_dim = 3 - static_cast<size_t>(context.get_op_dynamic_dim());
        if (ov_token_dim < shape.size()) {
            shape[ov_token_dim] = context.get_static_n_tokens();
        }
    }

    // Attention masks are filled with -inf (qwen4exp QSA sel: f16 -INFINITY). OpenVINO's
    // value-checked Constant constructors reject a non-finite value for f16 ("-inf assigned
    // value out of range for f16"), so write the IEEE bit pattern through the raw-data
    // constructor for f16/bf16/f32 non-finite fills.
    const auto out_type = context.get_output_type();
    std::shared_ptr<ov::Node> val;
    if (!std::isfinite(c)) {
        if (out_type == ov::element::f16) {
            const uint16_t bits = static_cast<uint16_t>(ggml_fp32_to_fp16(c));
            val = std::make_shared<ov::op::v0::Constant>(out_type, ov::Shape{}, &bits);
        } else if (out_type == ov::element::bf16) {
            const uint16_t bits = ggml_fp32_to_bf16(c).bits;
            val = std::make_shared<ov::op::v0::Constant>(out_type, ov::Shape{}, &bits);
        } else if (out_type == ov::element::f32) {
            val = std::make_shared<ov::op::v0::Constant>(out_type, ov::Shape{}, &c);
        }
    }
    if (!val) {
        val = ov::op::v0::Constant::create(out_type, {}, {c});
    }
    auto target_shape = ov::op::v0::Constant::create(ov::element::i64, {shape.size()},
        std::vector<int64_t>(shape.begin(), shape.end()));
    auto res = std::make_shared<ov::op::v3::Broadcast>(val, target_shape);

    return rename_outputs_with_suffix({res}, context.get_name());
}

}  // namespace op
}  // namespace ggml
}  // namespace frontend
}  // namespace ov
