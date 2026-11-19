# 汪柴生视频服务一键起服（Windows 宿主，2026-11-16 创作工坊 P1）。
#
# 形态：FastAPI 自研壳（server.py，ACE-Step 同款异步三步协议）+ diffusers
# LTX/Wan 管线。venv 探测次序：本目录 .venv → ../imagegen-server/.venv
# （同款 torch cu128 + diffusers 主干栈，白嫖零安装）→ MC_PYTHON 新建。
#
# 用法（本目录）：
#   .\start.ps1                          # 8901 免鉴权，默认 ltx-video-2b
#   .\start.ps1 -ApiKey sk-wc-xxx        # 局域网共享必开鉴权
#   .\start.ps1 -Model wan-t2v-14b       # DGX Spark 质量档（本机跑不动，仅口径）
#   .\start.ps1 -Fake                    # 假出片（无 torch 验契约/冒烟）
#   .\start.ps1 -Download                # 起服前顺带拉模型（modelscope）
# 依赖前提：venv 有 fastapi/uvicorn/diffusers/torch（install_deps.ps1 一次装齐）。

param(
  [string]$ApiKey = $env:VIDEOGEN_API_KEY,
  [int]$Port = 8901,
  [ValidateSet("ltx-video-2b", "wan-t2v-1.3b", "wan-i2v-1.3b", "wan-t2v-14b")]
  [string]$Model = "ltx-video-2b",
  [ValidateSet("cuda", "cpu")] [string]$Device = "cuda",
  [switch]$Fake,
  [switch]$Download
)
$ErrorActionPreference = "Stop"
Set-Location (Split-Path -Parent $MyInvocation.MyCommand.Path)

# ---- python 探测：本地 .venv → imagegen .venv → MC_PYTHON/py 新建 ----
function Test-Py($p) {
  if (-not (Test-Path $p)) { return $null }
  $v = & $p -c "import sys;print('%d.%d' % sys.version_info[:2])" 2>$null
  if ($v -match '^3\.1[12]$') { return $v }
  return $null
}
$py = $null
foreach ($cand in @(
    (Join-Path (Get-Location) ".venv\Scripts\python.exe"),
    (Join-Path (Get-Location) "..\imagegen-server\.venv\Scripts\python.exe"))) {
  $v = Test-Py $cand
  if ($v) {
    Write-Host "[start] 用既有 venv：$cand（$v）"
    $py = $cand
    break
  }
}
if (-not $py) {
  foreach ($cand in @($env:MC_PYTHON,
                      (Get-Command python -ErrorAction SilentlyContinue).Source)) {
    if ($cand) {
      $v = Test-Py $cand
      if ($v) {
        Write-Host "[start] 新建 .venv（宿主 python $v）"
        & $cand -m venv .venv
        $py = Join-Path (Get-Location) ".venv\Scripts\python.exe"
        & $py -m pip install --upgrade pip | Out-Null
        break
      }
    }
  }
}
if (-not $py) {
  Write-Host "[start] 找不到 3.11~3.12 python——MC_PYTHON 指到便携版 python.exe，或先跑 install_deps.ps1" -ForegroundColor Red
  exit 1
}

# ---- 依赖闸：fastapi+uvicorn+diffusers 导得进来就跳过安装 ----
& $py -c "import fastapi, uvicorn, diffusers" 2>$null
if ($LASTEXITCODE -ne 0) {
  Write-Host "[start] 依赖缺失——执行 install_deps.ps1 等价安装"
  & $py -m pip install -r requirements.txt -i https://mirrors.aliyun.com/pypi/simple/
  if ($LASTEXITCODE -ne 0) { Write-Host "[start] 依赖安装失败" -ForegroundColor Red; exit 1 }
}

if ($Download) {
  & $py download_models.py $Model
  if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}

$env:VIDEOGEN_PORT = "$Port"
$env:VIDEOGEN_DEVICE = $Device
if ($ApiKey) { $env:VIDEOGEN_API_KEY = $ApiKey }
if ($Fake) { $env:VIDEOGEN_FAKE = "1" }
# 模型根目录固定在脚本目录（与 download_models.py 同源约定）。
$env:VIDEOGEN_MODELS_DIR = Join-Path (Get-Location) "models"

Write-Host "[start] 起服 :$Port model=$Model fake=$($Fake.IsPresent) device=$Device"
& $py server.py
