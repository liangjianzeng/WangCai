#!/usr/bin/env bash
# 汪柴生曲服务一键起服（Linux/WSL 宿主，2026-11-16；start.ps1 的 Linux 镜像件）。
# 用法： MC_API_KEY=sk-wc-xxx ./start.sh   # 8900 免鉴权默认
# 常用开关： LM_MODEL=acestep-5Hz-lm-0.6B · LM_BACKEND=vllm（Linux 官方档）
#           DOWNLOAD_SOURCE=auto · NO_INIT_LLM=1（纯 DiT）· OFFLOAD=1
set -e
cd "$(dirname "$0")"

LM_MODEL="${LM_MODEL:-acestep-5Hz-lm-1.7B}"
LM_BACKEND="${LM_BACKEND:-pt}"           # Linux 宿主建议 vllm（轮子健全）
DOWNLOAD_SOURCE="${DOWNLOAD_SOURCE:-modelscope}"
PORT="${PORT:-8900}"

# python 探测：MC_PYTHON 显式指定 → 系统 python3（3.11~3.12 闸）。
sysPy=""
for cand in "$MC_PYTHON" "$(command -v python3 || true)"; do
  [ -n "$cand" ] || continue
  ver="$("$cand" -c "import sys;print('%d.%d' % sys.version_info[:2])" 2>/dev/null || true)"
  case "$ver" in
    3.11|3.12) sysPy="$cand"; break ;;
    *) echo "[start] 候选 $cand 版本 $ver 不合（需 3.11~3.12），跳过" ;;
  esac
done
[ -n "$sysPy" ] || { echo "找不到 python 3.11~3.12（用 MC_PYTHON 指）"; exit 1; }
echo "[start] 宿主 python：$sysPy"

# vendor 仓（端点零重实现的前提——官方包即本仓）。
if [ ! -d vendor/ACE-Step-1.5 ]; then
  echo "[start] 克隆 ACE-Step-1.5（depth 1）..."
  mkdir -p vendor
  git clone --depth 1 https://github.com/ace-step/ACE-Step-1.5.git vendor/ACE-Step-1.5
fi

py="$(pwd)/.venv/bin/python"
if [ ! -x "$py" ]; then
  echo "[start] 建 venv ..."
  "$sysPy" -m venv .venv
fi

# 依赖闸：acestep.api_server 导得进来就跳过安装。
if ! "$py" -c "import acestep; from acestep.api_server import app" >/dev/null 2>&1; then
  echo "[start] 首次装依赖（torch 官方 cu128 源；arm64/DGX Spark 用 NVIDIA 官方轮）..."
  "$py" -m pip install -U pip
  "$py" -m pip install torch torchvision torchaudio --index-url https://download.pytorch.org/whl/cu128
  "$py" -m pip install -r vendor/ACE-Step-1.5/requirements.txt
  "$py" -m pip install -e vendor/ACE-Step-1.5/acestep/third_parts/nano-vllm
  "$py" -m pip install -e vendor/ACE-Step-1.5 --no-deps
fi

export ACESTEP_CHECKPOINTS_DIR="$(pwd)/models/checkpoints"
export ACESTEP_DOWNLOAD_SOURCE="$DOWNLOAD_SOURCE"
export ACESTEP_LM_BACKEND="$LM_BACKEND"
mkdir -p "$ACESTEP_CHECKPOINTS_DIR"
[ -n "${OFFLOAD:-}" ] && export ACESTEP_OFFLOAD_TO_CPU=true ACESTEP_LM_OFFLOAD_TO_CPU=true
export PYTORCH_CUDA_ALLOC_CONF="expandable_segments:True"
if [ -z "${ACESTEP_INIT_LLM:-}" ]; then export ACESTEP_INIT_LLM=true; fi
[ -n "${NO_INIT_LLM:-}" ] && export ACESTEP_INIT_LLM=false

keyArgs=()
[ -n "${MC_API_KEY:-}" ] && keyArgs=(--api-key "$MC_API_KEY")
echo "[start] 起服：lm=$LM_MODEL($LM_BACKEND) port=$PORT source=$DOWNLOAD_SOURCE"
echo "[start] ⚠️ 与生图服务（:8899）共用显存，同宿主同卡时错峰使用"
echo "[start] 模型落盘：$ACESTEP_CHECKPOINTS_DIR（首启自动下载）"

cd vendor/ACE-Step-1.5
"$py" -m acestep.api_server --host 0.0.0.0 --port "$PORT" --download-source "$DOWNLOAD_SOURCE" --lm-model-path "$LM_MODEL" "${keyArgs[@]+"${keyArgs[@]}"}"
