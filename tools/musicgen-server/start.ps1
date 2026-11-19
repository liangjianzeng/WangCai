# 汪柴生曲服务一键起服（Windows 宿主，2026-11-16 全量实施）。
#
# 形态：**启动壳**而非协议壳——ACE-Step 1.5 自带生产级 API 服务器
# （异步队列/鉴权/健康/统计），本脚本只负责 幂等装环境 + 拉模型 + 起服，
# 端点零重实现（方案 §3 协议形态裁决）。
#
# 幂等四步：找 python（3.11~3.12，acestep requires-python 收紧）→ 建 .venv →
# 依赖闸（acestep.api_server 导得进来就跳过安装）→ vendor 仓没克隆就 git
# clone（depth 1，模型走服务端自带下载器，modelscope 优先）→ 起服。
#
# 用法（本目录）：
#   .\start.ps1                                   # 全默认：8900 免鉴权，modelscope 拉模型
#   .\start.ps1 -ApiKey sk-wc-xxx                 # 局域网共享必开鉴权
#   .\start.ps1 -LmModel acestep-5Hz-lm-0.6B      # LM 小档（扩写更快更省显存）
#   .\start.ps1 -NoInitLlm                        # LM 不装载（纯 DiT 直发，无扩写）
#   .\start.ps1 -LmBackend pt                     # LM 推理后端（默认 pt——Windows 上
#                                                 #  vllm 系不健全，官方回退档）
# 依赖前提：python 3.11~3.12 与 git 在 PATH；没有就用 $env:MC_PYTHON 指到
# 便携版 python.exe（本机 E:\dev-tools\python312\tools\python.exe 实案）。

param(
  [string]$ApiKey = $env:MC_API_KEY,
  [int]$Port = 8900,
  [ValidateSet("acestep-v15-turbo", "acestep-v15-sft", "acestep-v15-base",
               "acestep-v15-xl-turbo", "acestep-v15-xl-sft", "acestep-v15-xl-base")]
  # 缺省 XL turbo（4B）：2026-11-16 A/B 实听用户判定 X2(XL+thinking 开)胜出后
  # 收口为默认；要 turbo 2B 速度档显式 -DitModel acestep-v15-turbo。
  [string]$DitModel = "acestep-v15-xl-turbo",
  [string]$LmModel = "acestep-5Hz-lm-1.7B",
  [ValidateSet("pt", "vllm")] [string]$LmBackend = "pt",
  [ValidateSet("modelscope", "huggingface", "auto")] [string]$DownloadSource = "modelscope",
  # 量化（XL 档 16GB 卡救命稻草：int8_weight_only 权重减半，官方 GPU 分档口径）
  [ValidateSet("none", "int8_weight_only", "fp8_weight_only", "w8a8_dynamic")]
  [string]$Quantization = "",
  [switch]$NoInitLlm,        # LM 不装载（纯 DiT 档；format_input 扩写将不可用）
  [switch]$OffloadToCpu,     # 空闲卸载（显存紧；与生图栈互斥的补充手段）
  [switch]$LmOffloadCpu      # LM 常驻 CPU（XL 档 16GB 卡显存贴边时的推荐档）
)
$ErrorActionPreference = "Stop"
Set-Location (Split-Path -Parent $MyInvocation.MyCommand.Path)

# venv 优先：已建好的 .venv 版本合规（3.11~3.12）就直接用——本机 python 不在
# PATH 的实案下，venv 存在时无需再找宿主 python（imagegen 同款探测次序问题）。
# **绝对路径**：PowerShell `&` 对裸相对路径不解析（.venv\... 会被当模块名，
# CommandNotFoundException 实锤——2026-11-16 首启踩坑）。
$py = Join-Path (Join-Path (Get-Location) ".venv") "Scripts\python.exe"
$sysPy = $null
if (Test-Path $py) {
  $v = & $py -c "import sys;print('%d.%d' % sys.version_info[:2])" 2>$null
  if ($v -match '^3\.1[12]$') {
    Write-Host "[start] 用既有 venv：$py（$v）"
    $sysPy = "venv"
  } else {
    Write-Host "[start] 既有 .venv 版本不合（$v），需重建：MC_PYTHON 指到 3.11~3.12 python.exe"
  }
}
if (-not $sysPy) {
  # python 探测：MC_PYTHON 显式指定 → 系统 python → py 启动器（3.11~3.12 闸）。
  foreach ($cand in @($env:MC_PYTHON,
                      (Get-Command python -ErrorAction SilentlyContinue).Source,
                      (Get-Command py -ErrorAction SilentlyContinue).Source)) {
    if ($cand -and (Test-Path $cand)) {
      $ver = & $cand -c "import sys;print('%d.%d' % sys.version_info[:2])" 2>$null
      if ($ver -match '^3\.1[12]$') { $sysPy = $cand; break }
      Write-Host "[start] 候选 $cand 版本 $ver 不合（需 3.11~3.12），跳过"
    }
  }
  if (-not $sysPy) { throw "找不到 python 3.11~3.12：装一个，或用 MC_PYTHON 指到便携版 python.exe" }
  Write-Host "[start] 宿主 python：$sysPy"
}
# 原生命令的 stderr 是信息不是异常（依赖闸靠 $LASTEXITCODE 判定）。
$ErrorActionPreference = "Continue"

# vendor 仓：端点零重实现的前提——官方包即本仓（python -m 从仓根跑）。
$repo = Join-Path (Get-Location) "vendor\ACE-Step-1.5"
if (-not (Test-Path $repo)) {
  Write-Host "[start] 克隆 ACE-Step-1.5（depth 1）..."
  New-Item -ItemType Directory -Force -Path vendor | Out-Null
  & git clone --depth 1 https://github.com/ace-step/ACE-Step-1.5.git vendor/ACE-Step-1.5
  if ($LASTEXITCODE -ne 0) { throw "克隆失败：查网络，或手动 git clone 到 vendor\ACE-Step-1.5" }
}

if (-not (Test-Path $py)) {
  Write-Host "[start] 建 venv ..."
  & $sysPy -m venv .venv
}

# 依赖闸：acestep.api_server 导得进来就跳过全量安装（torch 阿里云镜像直拉——
# 官方源 170KB/s 实锤，imagegen 链同款沉淀；详见 install_deps.ps1）。
& $py -c "import acestep; from acestep.api_server import app" 2>$null | Out-Null
if ($LASTEXITCODE -ne 0) {
  Write-Host "[start] 首次装依赖（torch 走阿里云镜像，约 3GB + 依赖树）..."
  & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path (Get-Location) "install_deps.ps1")
  if ($LASTEXITCODE -ne 0) { throw "依赖安装失败：看 install.log" }
}

# 模型落盘：ACESTEP_CHECKPOINTS_DIR 指到 models/checkpoints/（服务端自带
# 下载器 layout——组件目录直接平铺其下：acestep-v15-turbo/ + vae/ +
# Qwen3-Embedding-0.6B/ + acestep-5Hz-lm-1.7B/；预下载/起服自动补拉同一路径）。
$modelsDir = Join-Path (Get-Location) "models\checkpoints"
New-Item -ItemType Directory -Force -Path $modelsDir | Out-Null
$env:ACESTEP_CHECKPOINTS_DIR = $modelsDir
# ⚠️ 上游不一致（2026-11-16 实锤）：model_downloader 尊重 ACESTEP_CHECKPOINTS_DIR，
# 但 api 层（runtime_helpers/llm_readiness/startup_model_init）**硬编码
# project_root/checkpoints**——junction 把 repo 内 checkpoints 指回 models/，
# 一份数据两处可见，防双份 10G 下载。
$repoCheckpoints = Join-Path $repo "checkpoints"
if (-not (Test-Path $repoCheckpoints)) {
  & cmd /c "mklink /J `"$repoCheckpoints`" `"$modelsDir`"" | Out-Null
  Write-Host "[start] junction: vendor\ACE-Step-1.5\checkpoints → models\checkpoints"
}
$env:ACESTEP_DOWNLOAD_SOURCE = $DownloadSource
$env:ACESTEP_LM_BACKEND = $LmBackend
if ($OffloadToCpu) {
  $env:ACESTEP_OFFLOAD_TO_CPU = "true"
  $env:ACESTEP_LM_OFFLOAD_TO_CPU = "true"
}
# 显存池分段扩展（imagegen 链同款：reserved 贴近 allocated，碎片面收敛）。
$env:PYTORCH_CUDA_ALLOC_CONF = "expandable_segments:True"
# mp3 导出依赖 ffmpeg（AudioSaver 实锤："ffmpeg executable not found" 则任务
# status=1 但 file 空）——本目录 bin/ffmpeg.exe（npmmirror 静态构建）前置 PATH。
$binDir = Join-Path (Get-Location) "bin"
if (Test-Path (Join-Path $binDir "ffmpeg.exe")) {
  $env:PATH = "$binDir;$env:PATH"
} else {
  Write-Host "[start] ⚠️ bin/ffmpeg.exe 缺失：mp3 导出会失败（任务成功但 file 空）。"
  Write-Host "[start]   可下载静态构建放 bin/，或客户端改用 audio_format=wav。"
}

# LM 初始化：-NoInitLlm → false（纯 DiT 档）；否则 true（16GB 卡 auto 会开，
# 显式 true 免探测竞态；format_input 扩写依赖 LM 装载）。
if ($NoInitLlm) { $env:ACESTEP_INIT_LLM = "false" } else { if (-not $env:ACESTEP_INIT_LLM) { $env:ACESTEP_INIT_LLM = "true" } }
if ($LmOffloadCpu) { $env:ACESTEP_LM_OFFLOAD_TO_CPU = "true" }
# XL 档 LM 卸载自动开（与量化自动注入同款先例——裸 start 即完整 XL 胜出配方）。
if ($DitModel -like "*xl*") { $env:ACESTEP_LM_OFFLOAD_TO_CPU = "true" }
# 量化：XL 档且未显式给值时默认 int8_weight_only（16GB 卡贴边装载的官方口径）。
# ⚠️ 只走 ACESTEP_QUANTIZATION env（vendor 补丁接进 api 启动链）——api_server.py
# CLI 不认 --quantization（上游只做在 Gradio/CLI 管线参数里，api 入口没有）。
if ($Quantization -eq "") {
  if ($DitModel -like "*xl*") { $Quantization = "int8_weight_only" } else { $Quantization = "none" }
}
if ($Quantization -ne "none") {
  $env:ACESTEP_QUANTIZATION = $Quantization
}
$authZh = if ($ApiKey) { '开' } else { '关' }
Write-Host "[start] 起服：dit=$DitModel quant=$Quantization lm=$LmModel($LmBackend) port=$Port source=$DownloadSource 鉴权=$authZh"
Write-Host "[start] 汪柴设置页 → 服务地址 http://127.0.0.1:$Port · API key 同 -ApiKey"
Write-Host "[start] ⚠️ 与生图服务（:8899）共用 16GB 显存，同开必爆——错峰使用"
Write-Host "[start] 模型落盘：$modelsDir（首启自动下载，turbo ~10G / XL ~20G，耐心）"

Set-Location $repo
$env:ACESTEP_CONFIG_PATH = $DitModel
$serverArgs = @('-m', 'acestep.api_server',
                '--host', '0.0.0.0',
                '--port', "$Port",
                '--download-source', $DownloadSource,
                '--lm-model-path', $LmModel)
if ($ApiKey) { $serverArgs += @('--api-key', $ApiKey) }
& $py @serverArgs
