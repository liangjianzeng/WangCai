# 最小复现（二）：同进程 DiT/VAE 驻留（XL int8 配方，复刻 startup_model_init
# 同款参数）+ LM pt offload CPU → format_sample 带歌词。服务器必炸
# "tensors on the same device cuda:0 and cpu"，此前无 DiT 的 repro_format
# 通过——本脚本隔离「DiT/VAE 驻留」这一个变量。（2026-11-16 排查）
import os
import sys
import logging
import traceback

logging.basicConfig(level=logging.WARNING)

VENDOR = r"E:\DTXY\WangCai\tools\musicgen-server\vendor\ACE-Step-1.5"
CKPT = os.path.join(VENDOR, "checkpoints")
os.environ["ACESTEP_CONFIG_PATH"] = "acestep-v15-xl-turbo"
os.environ["ACESTEP_QUANTIZATION"] = "int8_weight_only"
os.environ["ACESTEP_LM_OFFLOAD_TO_CPU"] = "true"
sys.path.insert(0, VENDOR)

import torch  # noqa: E402
from acestep.handler import AceStepHandler  # noqa: E402
from acestep.llm_inference import LLMHandler  # noqa: E402

handler = AceStepHandler()
st, ok = handler.initialize_service(
    project_root=VENDOR,
    config_path="acestep-v15-xl-turbo",
    device="auto",
    use_flash_attention=True,
    compile_model=False,
    offload_to_cpu=True,   # 15.9GB < 20GB 阈值 → 服务器同款 auto_offload=True
    offload_dit_to_cpu=False,
    quantization="int8_weight_only",
)
print("RPRO init DiT ok=%s status=%s" % (ok, str(st)[:150]), flush=True)
if not ok:
    sys.exit(1)

llm = LLMHandler()
st, ok = llm.initialize(
    checkpoint_dir=CKPT,
    lm_model_path="acestep-5Hz-lm-1.7B",
    backend="pt",
    device="auto",
    offload_to_cpu=True,
    dtype=None,
)
print("RPRO init LM ok=%s status=%s" % (ok, str(st)[:150]), flush=True)
if not ok:
    sys.exit(1)

PROMPT = "一首温暖的中文流行歌"
LYRICS = "清晨的阳光洒在窗台\n旺财伸了个懒腰醒来"

meta, status = llm.format_sample_from_input(
    caption=PROMPT,
    lyrics="",
    user_metadata={"duration": 60, "language": "zh"},
)
print("RPRO EMPTY ok=%s status=%s" % (bool(meta), str(status)[:200]), flush=True)

meta, status = llm.format_sample_from_input(
    caption=PROMPT,
    lyrics=LYRICS,
    user_metadata={"duration": 60, "language": "zh"},
)
print("RPRO LYRICS status=%s" % str(status)[:300], flush=True)
if meta:
    print("RPRO LYRICS ok keys=%s lyrics=%r" % (
        list(meta.keys()), str(meta.get("lyrics"))[:100]), flush=True)
else:
    traceback.print_stack()
    sys.exit(2)
