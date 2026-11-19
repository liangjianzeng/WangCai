# musicgen-server 环境安装（2026-11-16 全量实施）。
# 幂等:venv 已建则跳过;torch 已装则跳过;依赖闸以「acestep.api_server 导得进来」为准。
# 用法: powershell -NoProfile -ExecutionPolicy Bypass -File install_deps.ps1
$ErrorActionPreference = "Continue"
Set-Location (Split-Path -Parent $MyInvocation.MyCommand.Path)
$repo = Join-Path (Get-Location) "vendor\ACE-Step-1.5"
$py = Join-Path (Get-Location) ".venv\Scripts\python.exe"
$hostPy = "E:\dev-tools\python312\tools\python.exe"
$mirror = "https://mirrors.aliyun.com/pypi/simple/"

if (-not (Test-Path $hostPy)) { throw "host python missing: $hostPy" }
if (-not (Test-Path $repo)) { throw "repo missing: $repo (先 git clone)" }

if (-not (Test-Path $py)) {
  Write-Host "[install] 建 venv ..."
  & $hostPy -m venv .venv
  if ($LASTEXITCODE -ne 0) { throw "venv create failed" }
}
& $py -m pip install -U pip -i $mirror -q
Write-Host "[install] pip ready"

# ---- torch 2.7.1+cu128（pyproject 对 Windows 的锁死版本;5060Ti Blackwell 必须 cu128）----
# 三级取轮：本地 wheels/（curl 阿里云预下,4MB/s 实测）→ 阿里云 -f 页 →
# 官方 cu128 源（170KB/s 实锤,仅兜底）。
& $py -c "import torch; assert torch.version.cuda.startswith('12.8'), torch.version.cuda" 2>$null
if ($LASTEXITCODE -ne 0) {
  $localWheels = Get-ChildItem (Join-Path (Get-Location) "wheels") -Filter "torch-2.7.1+cu128-cp312-*.whl" -ErrorAction SilentlyContinue
  if ($localWheels) {
    Write-Host "[install] 从本地 wheels/ 装 torch（离线轮）..."
    & $py -m pip install (Get-ChildItem (Join-Path (Get-Location) "wheels") -Filter "*.whl").FullName -i $mirror
  } else {
    Write-Host "[install] 装 torch 2.7.1+cu128（阿里云镜像 ~3GB）..."
    & $py -m pip install torch==2.7.1+cu128 torchvision==0.22.1+cu128 torchaudio==2.7.1+cu128 -f https://mirrors.aliyun.com/pytorch-wheels/cu128/ -i $mirror
  }
  if ($LASTEXITCODE -ne 0) {
    Write-Host "[install] 阿里云失败,回落官方 cu128 源..."
    & $py -m pip install torch==2.7.1+cu128 torchvision==0.22.1+cu128 torchaudio==2.7.1+cu128 --index-url https://download.pytorch.org/whl/cu128
  }
  if ($LASTEXITCODE -ne 0) { throw "torch install failed" }
} else { Write-Host "[install] torch cu128 已就绪,跳过" }

# ---- 依赖闸:api_server 导得进来就跳过全量安装 ----
& $py -c "import acestep" 2>$null
if ($LASTEXITCODE -ne 0) {
  Write-Host "[install] 装 requirements（aliyun 镜像）..."
  & $py -m pip install -r (Join-Path $repo "requirements.txt") -i $mirror
  if ($LASTEXITCODE -ne 0) { Write-Host "[install] requirements 失败,试官方源..."; & $py -m pip install -r (Join-Path $repo "requirements.txt") }
  if ($LASTEXITCODE -ne 0) { throw "requirements install failed" }
  Write-Host "[install] nano-vllm（仓内 vendored）..."
  & $py -m pip install -e (Join-Path $repo "acestep\third_parts\nano-vllm") -i $mirror
  if ($LASTEXITCODE -ne 0) { throw "nano-vllm install failed" }
  Write-Host "[install] acestep 本体（python -m 从仓根跑,不 pip -e 以避开 uv.sources）..."
  & $py -m pip install -e $repo --no-deps -i $mirror
  if ($LASTEXITCODE -ne 0) { throw "acestep install failed" }
} else { Write-Host "[install] acestep 依赖已就绪,跳过" }

Write-Host "[install] 依赖闸复验 ..."
& $py -c "import acestep; from acestep.api_server import app; print('gate ok')" 2>&1
if ($LASTEXITCODE -ne 0) { throw "依赖闸不过:acestep.api_server 导入失败" }
Write-Host "[install] ALL DONE"
