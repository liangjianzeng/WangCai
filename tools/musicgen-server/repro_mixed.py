# 混设备态自愈验证（2026-11-16 vendor 补丁回归）：LM pt+offload 初始化后，
# 手动把后半层留 cpu（模拟生曲装载半途被打断的残留态），format 带歌词。
# 旧实现：guard 看首参在卡→跳过装载→forward "tensors on the same device"。
# 补丁后：guard 全量判定→整体搬回→format 正常出 [Verse]/[Chorus]。
import os
import sys
import logging

logging.basicConfig(level=logging.WARNING)

VENDOR = r"E:\DTXY\WangCai\tools\musicgen-server\vendor\ACE-Step-1.5"
CKPT = os.path.join(VENDOR, "checkpoints")
sys.path.insert(0, VENDOR)

import torch  # noqa: E402
from acestep.llm_inference import LLMHandler  # noqa: E402

llm = LLMHandler()
st, ok = llm.initialize(
    checkpoint_dir=CKPT,
    lm_model_path="acestep-5Hz-lm-1.7B",
    backend="pt",
    device="auto",
    offload_to_cpu=True,
    dtype=None,
)
print("MIXED init ok=%s" % ok, flush=True)
assert ok

# 先正常 format 一发（进过上下文，模型上下卡一轮）。
meta, status = llm.format_sample_from_input(caption="一首温暖的中文流行歌", lyrics="")
print("MIXED pre-format ok=%s" % bool(meta), flush=True)

# 注入混设备态：手工把模型搬上卡后，把后一半 layer 打回 cpu——
# 与「to(cuda) 半途被打断」同形状（首参在卡、尾部在 cpu）。
llm.llm.to("cuda")
n_layers = len(llm.llm.model.layers)
for i in range(n_layers // 2, n_layers):
    llm.llm.model.layers[i].to("cpu")
first = next(llm.llm.parameters()).device.type
last = list(llm.llm.model.layers[-1].parameters())[0].device.type
print("MIXED injected first=%s last_layer=%s" % (first, last), flush=True)

meta, status = llm.format_sample_from_input(
    caption="一首温暖的中文流行歌",
    lyrics="清晨的阳光洒在窗台\n旺财伸了个懒腰醒来",
    user_metadata={"duration": 60, "language": "zh"},
)
print("MIXED after-format ok=%s status=%s" % (bool(meta), str(status)[:150]), flush=True)
if not meta:
    sys.exit(2)
lyr = str(meta.get("lyrics", ""))
ok_shape = lyr.startswith("[") and "\n" in lyr
print("MIXED lyrics=%r shape_ok=%s" % (lyr[:100], ok_shape), flush=True)
sys.exit(0 if ok_shape else 3)
