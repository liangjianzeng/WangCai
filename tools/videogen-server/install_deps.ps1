# videogen-server 依赖一次装（2026-11-16）。
# torch 走阿里云镜像直拉（imagegen 实案：官方源 170KB/s）；cu128 由
# requirements 里 torch 行指定 index（Blackwell 5060Ti 必须 cu128）。
# 已有 imagegen venv 时可 `..\imagegen-server\.venv\Scripts\python.exe`
# 直接跑本脚本的 pip 行（fastapi/uvicorn/diffusers 增量装）。
$ErrorActionPreference = "Stop"
Set-Location (Split-Path -Parent $MyInvocation.MyCommand.Path)

$py = Join-Path (Get-Location) ".venv\Scripts\python.exe"
if (-not (Test-Path $py)) {
  & (if ($env:MC_PYTHON) { $env:MC_PYTHON } else { "python" }) -m venv .venv
}
& $py -m pip install --upgrade pip
& $py -m pip install -r requirements.txt -i https://mirrors.aliyun.com/pypi/simple/
& $py -m pip install torch --index-url https://download.pytorch.org/whl/cu128
Write-Host "[install] 完成。起服：.\start.ps1（首次先 .\start.ps1 -Download）"
