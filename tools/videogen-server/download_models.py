# -*- coding: utf-8 -*-
"""模型下载器（modelscope 优先，2026-11-16）。

    python download_models.py ltx-video-2b      # 16GB 快档（~6GB）
    python download_models.py wan-t2v-1.3b      # 16GB 备选
    python download_models.py wan-i2v-1.3b      # 首帧档（注意：官方 i2v 是 14B
                                                #  480P 权重——16GB 上跑 i2v 用
                                                #  offload 勉强档，README 口径）
    python download_models.py wan-t2v-14b       # DGX Spark 质量档（~28GB）

落盘到 VIDEOGEN_MODELS_DIR/<org>--<name>（server.py 同约定）。modelscope
断点续传自带；网络策略照 imagegen 实案走国内镜像。
"""
from __future__ import annotations

import os
import sys
from pathlib import Path

APP_DIR = Path(__file__).resolve().parent
MODELS_DIR = Path(os.environ.get("VIDEOGEN_MODELS_DIR", str(APP_DIR / "models")))

REPOS = {
    "ltx-video-2b": "Lightricks/LTX-Video",
    "wan-t2v-1.3b": "Wan-AI/Wan2.1-T2V-1.3B-diffusers",
    "wan-i2v-1.3b": "Wan-AI/Wan2.1-I2V-14B-480P-diffusers",
    "wan-t2v-14b": "Wan-AI/Wan2.1-T2V-14B-diffusers",
}

# 下载面收口（2026-11-16 实测）：LTX-Video 仓库根目录混着十余份单文件权重
# （13B dev/distilled/fp8、v0.9~v0.9.8 全家桶，全量 ~80GB）——LTXPipeline.
# from_pretrained 只吃 diffusers 目录件（transformer 双分片 + T5 text_encoder
# 四分片 + vae/tokenizer/scheduler + 两枚 index json），其余整仓跳过。
PATTERNS: dict[str, list[str]] = {
    "ltx-video-2b": [
        "model_index.json",
        "configuration.json",
        "*.json",
        "transformer/**",
        "vae/**",
        "text_encoder/**",
        "tokenizer/**",
        "scheduler/**",
    ],
}

# 完整性判据（存在且非空才算下完——.incomplete 残档不算）。
_COMPLETE = {
    "ltx-video-2b": ["model_index.json", "transformer/config.json",
                     "text_encoder/model.safetensors.index.json"],
}


def _complete(target: "Path", name: str) -> bool:
    req = _COMPLETE.get(name)
    if req is None:
        return target.exists() and any(target.iterdir())
    return all((target / r).is_file() and (target / r).stat().st_size > 0
               for r in req)


def main() -> int:
    if len(sys.argv) < 2 or sys.argv[1] not in REPOS:
        print(f"用法: python download_models.py <{'|'.join(REPOS)}>")
        return 2
    name = sys.argv[1]
    repo = REPOS[name]
    target = MODELS_DIR / repo.replace("/", "--")
    if _complete(target, name):
        print(f"[download] 已存在，跳过：{target}")
        return 0
    try:
        from modelscope import snapshot_download
    except ImportError:
        print("[download] 缺 modelscope：pip install modelscope（或跑 install_deps.ps1）")
        return 1
    patterns = PATTERNS.get(name)
    print(f"[download] modelscope {repo} -> {target}"
          f"{f' allow={patterns}' if patterns else ' (全仓)'}")
    path = snapshot_download(repo, local_dir=str(target), allow_patterns=patterns)
    print(f"[download] 完成：{path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
