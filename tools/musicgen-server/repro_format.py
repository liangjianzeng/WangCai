# 最小复现：/format_input 带歌词必炸 CUDA assert（2026-11-16 排查）。
# 复刻 XL 配方 env + 现场同一 backend 决议，直调 LLMHandler.format_sample_from_input：
# 先空歌词对照（现场恒 200），再带歌词（现场必炸），打印完整 traceback。
import os
import sys
import json
import logging
import traceback

logging.basicConfig(level=logging.INFO)

VENDOR = r"E:\DTXY\WangCai\tools\musicgen-server\vendor\ACE-Step-1.5"
CKPT = os.path.join(VENDOR, "checkpoints")
os.environ.setdefault("ACESTEP_CONFIG_PATH", "acestep-v15-xl-turbo")
os.environ.setdefault("ACESTEP_QUANTIZATION", "int8_weight_only")
os.environ.setdefault("ACESTEP_LM_OFFLOAD_TO_CPU", "true")
os.environ.setdefault("ACESTEP_INIT_LLM", "true")
sys.path.insert(0, VENDOR)

from acestep.llm_inference import LLMHandler  # noqa: E402
from acestep.gpu_config import get_global_gpu_config, resolve_lm_backend  # noqa: E402

gpu = get_global_gpu_config()
backend = resolve_lm_backend(os.getenv("ACESTEP_LM_BACKEND"), gpu)
print("REPRO backend=%s offload=%s" % (backend, os.getenv("ACESTEP_LM_OFFLOAD_TO_CPU")), flush=True)

h = LLMHandler()
st, ok = h.initialize(
    checkpoint_dir=CKPT,
    lm_model_path="acestep-5Hz-lm-1.7B",
    backend=backend,
    device=os.getenv("ACESTEP_LM_DEVICE", "auto"),
    offload_to_cpu=True,
    dtype=None,
)
print("REPRO init ok=%s status=%s" % (ok, str(st)[:200]), flush=True)
if not ok:
    sys.exit(1)

# 对照：空歌词（现场恒 200）——放前面，CUDA assert 会污染上下文。
meta, status = h.format_sample_from_input(
    caption="一首温暖的中文流行歌",
    lyrics="",
    user_metadata={"duration": 60, "language": "zh"},
)
print("REPRO EMPTY ok=%s status=%s keys=%s" % (
    bool(meta), str(status)[:160], list(meta.keys()) if meta else None), flush=True)

# 现场炸点：带歌词
try:
    meta, status = h.format_sample_from_input(
        caption="一首温暖的中文流行歌",
        lyrics="清晨的阳光洒在窗台\n旺财伸了个懒腰醒来",
        user_metadata={"duration": 60, "language": "zh"},
    )
    print("REPRO LYRICS status=%s" % str(status)[:300], flush=True)
    if meta:
        print("REPRO LYRICS meta=%s" % json.dumps(
            {k: (v[:80] if isinstance(v, str) else v) for k, v in meta.items()},
            ensure_ascii=False), flush=True)
except Exception:
    print("REPRO LYRICS EXC:", flush=True)
    traceback.print_exc()
    sys.exit(2)
