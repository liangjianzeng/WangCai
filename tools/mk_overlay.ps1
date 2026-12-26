<#
    mk_overlay.ps1 - vendor the 96-file overlay of the pinned llama.cpp tree (S16.3-1).

    Vendor form = full file copies (no fragile patch text): patches/overlay/<relative path>
    plus manifest.csv (path,state,sha256). Restore with restore_overlay.ps1 onto a clean
    checkout of the pinned commit; verify_overlay.ps1 automates the clean-tree rebuild check.
#>
param(
    [string]$LlamaDir = '',
    [string]$OutDir = ''
)
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
if (-not $LlamaDir) { $LlamaDir = Join-Path (Join-Path $repo 'src') 'llama' }
if (-not $OutDir)   { $OutDir = Join-Path $repo 'patches\overlay' }
Push-Location $LlamaDir
$base = (git rev-parse HEAD).Trim()
if ($base -ne 'abb76ab380c7f3f731e365a859fb4cc64e939bb8') {
    throw "src/llama HEAD is $base - expected the pinned abb76ab; vendor the overlay from the pinned tree only"
}
# porcelain lines: ' M path', '?? path', 'A  path', ...
$rows = git status --porcelain | Where-Object { $_ -notmatch '^$' }
$entries = foreach ($l in $rows) {
    $st = $l.Substring(0, 2).Trim()
    $p  = $l.Substring(3).Trim('"')
    if ($st -eq '??') {
        # untracked dir -> expand to files
        if (Test-Path (Join-Path $LlamaDir $p) -PathType Container) {
            Get-ChildItem (Join-Path $LlamaDir $p) -Recurse -File |
                ForEach-Object { [pscustomobject]@{ state='untracked'; rel=($_.FullName.Substring($LlamaDir.Length+1) -replace '\\','/') } }
            continue
        }
        [pscustomobject]@{ state='untracked'; rel=($p -replace '\\','/') }
    } else {
        [pscustomobject]@{ state='modified'; rel=($p -replace '\\','/') }
    }
}
if (Test-Path $OutDir) { Remove-Item $OutDir -Recurse -Force }
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$manifest = foreach ($e in $entries) {
    $src = Join-Path $LlamaDir ($e.rel -replace '/','\')
    $dst = Join-Path $OutDir ($e.rel -replace '/','\')
    New-Item -ItemType Directory -Force -Path (Split-Path $dst) | Out-Null
    Copy-Item $src $dst
    $sha = (Get-FileHash $dst -Algorithm SHA256).Hash.ToLower()
    [pscustomobject]@{ path=$e.rel; state=$e.state; sha256=$sha }
}
$manifest | Export-Csv (Join-Path $OutDir 'manifest.csv') -NoTypeInformation -Encoding UTF8
Set-Content -Path (Join-Path $OutDir 'base-commit.txt') -Value $base -Encoding ASCII -NoNewline
"base=$($base.Substring(0,7)) files=$(($manifest | Measure-Object).Count) out=$OutDir"
Pop-Location
