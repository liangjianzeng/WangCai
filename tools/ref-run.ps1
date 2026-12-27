<#
    ref-run.ps1 - frozen reference harness for the pre-228V CPU/HF reference side (§16.3-3, §9).

    Runs one or more arms over golden/needle prompt files with temp=0 and a fixed seed,
    interleaved rep-major (A,B,A,B per §9 - never A..A then B..B), and appends one evidence
    row per run to <OutDir>/evidence.csv. Response text files are SHA256-pinned so arms
    can be diffed mechanically, and human read-out columns stay empty until filled.

    Arms mirror run-npu.ps1 semantics (same env discipline: everything GGML_OPENVINO_* is
    cleared; compile cache is per arm+tag and wiped per invocation).
#>
param(
    [Parameter(Mandatory = $true)][string]$Model,
    [ValidateSet('native', 'ovcpu', 'static')][string[]]$Arms = @('native'),
    [string[]]$PromptFiles = @(),           # empty = all golden/ + needle/ files
    [int]$Reps = 3,
    [int]$N = 96,
    [int]$Ctx = 33024,
    [int]$Seed = 42,
    [string]$OutDir = '',
    [string]$HostTag = 'dev-3720'
)

$ErrorActionPreference = 'Stop'
if (Test-Path 'Variable:PSNativeCommandUseErrorActionPreference') {
    $PSNativeCommandUseErrorActionPreference = $false
}
$repo = Split-Path -Parent $PSScriptRoot
$bin  = Join-Path (Join-Path (Join-Path $repo 'src') 'llama') 'build' | Join-Path -ChildPath 'bin'
$cli  = Join-Path $bin 'llama-cli.exe'
if (-not (Test-Path $cli)) { throw "not built - run tools\build.ps1" }
if (-not (Test-Path $Model)) { throw "no such model: $Model" }

if (-not $OutDir) { $OutDir = Join-Path $repo ("tmp\refrun_" + (Get-Date -Format 'yyyyMMdd_HHmmss')) }
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$evidence = Join-Path $OutDir 'evidence.csv'
if (-not (Test-Path $evidence)) {
    'timestamp,host,arm,model,prompt_id,rep,seed,temp,ctx,n,exit,pp_tok,tg_tok,pp_tps,tg_tps,rss_peak_mib,resp_sha256,resp_file,log_file,human_ok,notes' |
        Set-Content -Path $evidence -Encoding UTF8
}

if (-not $PromptFiles.Count) {
    $PromptFiles = (Get-ChildItem (Join-Path $repo 'prompts\golden') -Filter *.md -File) +
                   (Get-ChildItem (Join-Path $repo 'prompts\needle') -Filter *.md -File) |
                   Select-Object -ExpandProperty FullName
}

$ovlibs = Join-Path (Join-Path $repo 'ov') 'openvino' | Join-Path -ChildPath 'libs'
$env:PATH = "$bin;$ovlibs;" + $env:PATH
$combo = 'OV2026.5.1xabb76abxdrv4297xWin26300'   # golden combo 指纹（§16.4）；枚举面见证据_P0枚举记录模板（228V 档 drv4297，H8 批于 2026-12-27）

function Invoke-Arm($arm) {
    Get-ChildItem 'Env:GGML_OPENVINO_*' | ForEach-Object { Remove-Item "Env:$($_.Name)" }
    switch ($arm) {
        'native' { $dev = 'none' }
        'ovcpu'  { $env:GGML_OPENVINO_DEVICE = 'CPU'; $dev = 'OPENVINO0' }
        'static' { $env:GGML_OPENVINO_DEVICE = 'CPU'; $env:GGML_OPENVINO_FORCE_STATIC = '1'; $dev = 'OPENVINO0' }
    }
    $tag  = ($HostTag + $arm) -replace '[^A-Za-z0-9]', ''
    $cach = Join-Path $repo "tmp\refcache_$tag"
    Remove-Item $cach -Recurse -Force -ErrorAction SilentlyContinue
    if ($arm -ne 'native') { $env:GGML_OPENVINO_CACHE_DIR = $cach }
    return $dev
}

$tok = Join-Path $bin 'llama-tokenize.exe'
function Get-TokCount([string]$file) {
    $psi = New-Object Diagnostics.ProcessStartInfo
    $psi.FileName = $tok
    $psi.Arguments = "-m `"$Model`" -f `"$file`" --show-count"
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.WorkingDirectory = $bin
    $psi.EnvironmentVariables['PATH'] = "$bin;$ovlibs;" + $env:PATH
    $p = [Diagnostics.Process]::Start($psi)
    $o = $p.StandardOutput.ReadToEnd()
    [void]$p.StandardError.ReadToEnd()   # drain without polluting the return stream
    $p.WaitForExit()
    if ($o -match 'Total number of tokens:\s*(\d+)') { return $Matches[1] }
    return ''
}
$ppTokCache = @{}

foreach ($rep in 1..$Reps) {                    # rep 外层：臂间交错（§9）
    foreach ($arm in $Arms) {
        $dev = Invoke-Arm $arm
        foreach ($pf in $PromptFiles) {
            $id   = [IO.Path]::GetFileNameWithoutExtension($pf)
            $log  = Join-Path $OutDir "r${rep}_${arm}_${id}.log"
            $errl = Join-Path $OutDir "r${rep}_${arm}_${id}.err"
            $argl = "-m `"$Model`" -c $Ctx -n $N --temp 0 --seed $Seed -np 1 -fa 1 -dev $dev -st -f `"$pf`""
            $t0 = Get-Date
            # PS 5.1 reliable combo (verified by experiment): cmd wrapper batch -> files + exitcode
            # file; RSS sampled by process name while alive (handle reads 0 after exit).
            $bat  = Join-Path $OutDir "r${rep}_${arm}_${id}.bat"
            $exitFile = Join-Path $OutDir "r${rep}_${arm}_${id}.exit"
            @(
                '@echo off',
                ('"{0}" {1} 1>"{2}" 2>"{3}"' -f $cli, $argl, $log, $errl),
                ('echo %ERRORLEVEL% > "{0}"' -f $exitFile)
            ) | Set-Content -Path $bat -Encoding ASCII
            $wp = Start-Process -FilePath $env:ComSpec -ArgumentList @('/c', "`"$bat`"") -NoNewWindow -PassThru
            $rssPeak = 0; $tick = 0
            while (-not $wp.HasExited -and $tick -lt 4800) {   # 250ms x 4800 = 20min guard
                # sample OUR cli only: child of this cmd (name-based sampling would race
                # with concurrent llama-cli runs such as the HETERO probe)
                $kid = Get-CimInstance Win32_Process -Filter "ParentProcessId=$($wp.Id)" -ErrorAction SilentlyContinue |
                       Where-Object { $_.Name -eq 'llama-cli.exe' } | Select-Object -First 1
                if ($kid) {
                    $q = Get-Process -Id $kid.ProcessId -ErrorAction SilentlyContinue
                    if ($q -and $q.WorkingSet64 -gt $rssPeak) { $rssPeak = $q.WorkingSet64 }
                }
                $tick++
                Start-Sleep -Milliseconds 250
            }
            $wp.WaitForExit()
            $exit = if (Test-Path $exitFile) { (Get-Content $exitFile -Raw).Trim() } else { '?' }
            $rss  = if ($rssPeak) { [math]::Round($rssPeak / 1MB) } else { 0 }
            $secs = [math]::Round(((Get-Date) - $t0).TotalSeconds, 1)
            $t = @()
            # PS 5.1 Get-Content defaults to ANSI - the cli writes UTF-8, so pin it explicitly
            if (Test-Path $log) { $t += Get-Content $log -Encoding UTF8 }
            if (Test-Path $errl) { $t += Get-Content $errl -Encoding UTF8 }
            # this fork's console prints: [ Prompt: X t/s | Generation: Y t/s ]
            $pp = ($t | Select-String '\[\s*Prompt:\s*([\d.]+)\s*t/s'      | Select-Object -Last 1)
            $tg = ($t | Select-String '\|\s*Generation:\s*([\d.]+)\s*t/s'  | Select-Object -Last 1)
            # generation body after the '> ' marker, same marker discipline as run-npu.ps1
            $m = $t | Select-String -Pattern '^> ' | Select-Object -First 1
            $resp = ''
            if ($m) {
                $resp = ($t[($m.LineNumber)..([Math]::Min($t.Count - 1, $m.LineNumber + 400))] |
                        Where-Object { $_ -notmatch '^\s*\d+\.\d+\.\d+\.\d+\s' -and $_ -notmatch 'Prompt:|Exiting' }) -join "`n"
            }
            $respFile = Join-Path $OutDir "r${rep}_${arm}_${id}.txt"
            $resp | Set-Content -Path $respFile -Encoding UTF8
            $sha = (Get-FileHash $respFile -Algorithm SHA256).Hash.ToLower().Substring(0, 16)
            $pps = if ($pp) { $pp.Matches[0].Groups[1].Value } else { '?' }
            $tgs = if ($tg) { $tg.Matches[0].Groups[1].Value } else { '?' }
            # token counts via llama-tokenize (compact UI line has no counts); prompt cached
            if (-not $ppTokCache.ContainsKey($pf)) { $ppTokCache[$pf] = Get-TokCount $pf }
            $ppsTok = $ppTokCache[$pf]
            $tgsTok = Get-TokCount $respFile
            $row = @(
                (Get-Date -Format 'o'), ($HostTag + '|' + $combo), $arm, (Split-Path $Model -Leaf),
                $id, $rep, $Seed, 0, $Ctx, $N, $exit,
                $ppsTok, $tgsTok, $pps, $tgs,
                $rss, $sha, (Split-Path $respFile -Leaf), (Split-Path $log -Leaf), '', "secs=$secs"
            ) -join ','
            ($row -replace '"', '') | Add-Content -Path $evidence -Encoding UTF8
            Write-Host ("[{0}] {1} {2} exit={3} pp={4}t/s tg={5}t/s rss={6}MiB sha={7}" -f $rep, $arm, $id, $exit, $pps, $tgs, $rss, $sha)
        }
    }
}
Write-Host "evidence: $evidence"
