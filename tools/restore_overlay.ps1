<#
    restore_overlay.ps1 - apply the vendored overlay onto a clean llama.cpp tree.
    Pair to mk_overlay.ps1 (manifest.csv drives it). Refuses trees whose HEAD differs
    from the manifest's pinned base.
#>
param(
    [Parameter(Mandatory = $true)][string]$TreeDir,
    [string]$OverlayDir = ''
)
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
if (-not $OverlayDir) { $OverlayDir = Join-Path $repo 'patches\overlay' }
$TreeDir = (Resolve-Path $TreeDir).Path
Push-Location $TreeDir
$head = (git rev-parse HEAD).Trim()
Pop-Location
$manifest = Import-Csv (Join-Path $OverlayDir 'manifest.csv')
if (-not $manifest) { throw "empty manifest in $OverlayDir - run mk_overlay.ps1 first" }
# base commit recorded by mk_overlay in a sidecar; fall back to the project pin
$baseFile = Join-Path $OverlayDir 'base-commit.txt'
$base = if (Test-Path $baseFile) { (Get-Content $baseFile -Raw).Trim() } else { 'abb76ab380c7f3f731e365a859fb4cc64e939bb8' }
if ($head -ne $base) { throw "tree HEAD $head != overlay base $base" }
$n = 0
foreach ($m in $manifest) {
    $src = Join-Path $OverlayDir ($m.path -replace '/','\')
    $dst = Join-Path $TreeDir ($m.path -replace '/','\')
    if (-not (Test-Path $src)) { throw "overlay missing $($m.path)" }
    $h = (Get-FileHash $src -Algorithm SHA256).Hash.ToLower()
    if ($h -ne $m.sha256) { throw "overlay hash mismatch: $($m.path)" }
    New-Item -ItemType Directory -Force -Path (Split-Path $dst) | Out-Null
    Copy-Item $src $dst -Force
    $n++
}
"restored $n files onto $($TreeDir)"
