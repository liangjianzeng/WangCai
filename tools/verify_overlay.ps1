<#
    verify_overlay.ps1 - prove the vendored overlay rebuilds the four targets from a
    clean pinned tree (S16.3-1 acceptance): worktree at abb76ab -> restore_overlay ->
    configure -> build -> smoke (--version, --list-devices). PASS/FAIL with logs.
#>
param(
    [switch]$Keep,
    [int]$BuildParallel = 0
)
$ErrorActionPreference = 'Stop'
if (Test-Path 'Variable:PSNativeCommandUseErrorActionPreference') {
    $PSNativeCommandUseErrorActionPreference = $false
}
# cmake/ninja are not on the bare PATH here; fall back to the SDK copy the original
# configure used (CMakeCache CMAKE_MAKE_PROGRAM points there).
if (-not (Get-Command cmake -ErrorAction SilentlyContinue)) {
    $sdkCmake = 'C:\Users\jianz\AppData\Local\Android\Sdk\cmake\3.22.1\bin'
    if (Test-Path (Join-Path $sdkCmake 'cmake.exe')) { $env:PATH = "$sdkCmake;" + $env:PATH }
    else { throw "cmake not found - install CMake or pass its bin dir via PATH" }
}
$repo = Split-Path -Parent $PSScriptRoot
$llama = Join-Path (Join-Path $repo 'src') 'llama'
$tree  = Join-Path (Join-Path $repo 'tmp') 'overlay-verify'
$base  = 'abb76ab380c7f3f731e365a859fb4cc64e939bb8'

if (Test-Path $tree) {
    Push-Location $llama; git worktree remove --force $tree 2>$null | Out-Null; Pop-Location
    if (Test-Path $tree) { Remove-Item $tree -Recurse -Force }
}
Push-Location $llama
git worktree add $tree $base | Out-Null
Pop-Location
if (-not (Test-Path $tree)) { throw "worktree add failed" }

& (Join-Path $PSScriptRoot 'restore_overlay.ps1') -TreeDir $tree

$ovdir = Join-Path (Join-Path $repo 'ov') 'openvino' | Join-Path -ChildPath 'cmake'
& (Join-Path $PSScriptRoot 'configure.ps1') -OpenVinoDir $ovdir -LlamaDir $tree
& (Join-Path $PSScriptRoot 'build.ps1') -LlamaDir $tree
if ($BuildParallel -gt 0) { & (Join-Path $PSScriptRoot 'build.ps1') -LlamaDir $tree -Parallel $BuildParallel }

$bin = Join-Path $tree 'build\bin'
$ovlibs = Join-Path (Join-Path (Join-Path $repo 'ov') 'openvino') 'libs'
$env:PATH = "$bin;$ovlibs;" + $env:PATH
$ver = ''
$dev = ''
$ErrorActionPreference = 'Continue'   # native stderr is data here (version banner lands on stderr)
$ver = & (Join-Path $bin 'llama-cli.exe') --version 2>&1 | Out-String
$dev = & (Join-Path $bin 'llama-cli.exe') --list-devices 2>&1 | Out-String
$ErrorActionPreference = 'Stop'
# Semantic NPU check, not index: engine registers "OPENVINO"+index over physical devices
# (ggml-openvino.cpp:1983-1987), so target SKUs with fewer devices never yield OPENVINO3 (H9, 2026-12-27).
$pass = ($ver -match 'abb76ab') -and ($dev -match 'OPENVINO0') -and ($dev -match 'GGML_OPENVINO_DEVICE=NPU')
foreach ($t in 'llama-cli.exe','llama-completion.exe','llama-bench.exe','llama-server.exe') {
    $ok = Test-Path (Join-Path $bin $t)
    Write-Host ("target {0}: {1}" -f $t, $(if ($ok) { 'OK' } else { 'MISSING' }))
    if (-not $ok) { $pass = $false }
}
if (-not $Keep) {
    Push-Location $llama; git worktree remove --force $tree 2>$null | Out-Null; Pop-Location
}
if ($pass) { Write-Host 'OVERLAY_VERIFY=PASS' } else {
    Write-Host 'OVERLAY_VERIFY=FAIL'
    Write-Host ($ver -split "`n" | Select-Object -First 6)
    Write-Host ($dev -split "`n" | Select-Object -First 12)
    exit 1
}
