<#
    run-ppl.ps1 - frozen-corpus perplexity runner (S16.3-3 comparison instrument).
    Same arm semantics as ref-run.ps1: -dev per arm (none = ggml-CPU only), compile
    cache wiped per invocation, evidence row appended. NOT a quality benchmark.
    Launch pattern = cmd bat wrapper writing log/err/exitcode files (PS 5.1 reliable
    combo proven in ref-run.ps1); NEVER capture llama stderr via redirected pipes:
    the 4KB stderr pipe buffer truncates the run mid-write and the parser then sees
    no ppl line (this exact bug invalidated two early rows).
#>
param(
    [Parameter(Mandatory = $true)][string]$Model,
    [string[]]$Arms = @('native'),
    [string]$Corpus = '',
    [string]$OutDir = '',
    [int]$Ctx = 4096,
    [int]$TokCount = 0,
    [string]$HostTag = 'dev-3720'
)
$ErrorActionPreference = 'Stop'
if (Test-Path 'Variable:PSNativeCommandUseErrorActionPreference') {
    $PSNativeCommandUseErrorActionPreference = $false
}
$repo = Split-Path -Parent $PSScriptRoot
if (-not $Corpus) { $Corpus = Join-Path (Join-Path $repo 'eval\corpus') 'ref_corpus.txt' }
if (-not (Test-Path $Corpus)) { throw "corpus missing: $Corpus (run tools/gen_corpus.py)" }
if (-not $OutDir) { $OutDir = Join-Path $repo 'tmp\refrun_ppl' }
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$bin = Join-Path (Join-Path (Join-Path $repo 'src') 'llama') 'build\bin'
$ovlibs = Join-Path (Join-Path (Join-Path $repo 'ov') 'openvino') 'libs'
$combo = 'OV2026.5.1xabb76abxdrv4297xWin26300'   # 228V 档指纹（H8 批文同型延伸，2026-12-27；dev-3720 档为 drv4778）
$exe = Join-Path $bin 'llama-perplexity.exe'
$csv = Join-Path $OutDir 'evidence.csv'
if (-not (Test-Path $csv)) {
    'timestamp,host,arm,model,corpus,exit,pp_tok,tg_tok,ppl,tokens_sec,rss_peak_mib,log_file,notes' |
        Set-Content $csv -Encoding UTF8
}

foreach ($arm in $Arms) {
    # arm env mirrors ref-run.ps1; -dev decides offload (none = ggml-CPU only).
    # NOTE: this build's -p is --prompt (a STRING), not chunk size - do not pass it.
    # perplexity gates corpus at tokens >= 2*ctx (see gen_corpus v2 docstring).
    $devArg = 'none'
    switch ($arm) {
        'native' { Remove-Item Env:GGML_OPENVINO_DEVICE -ErrorAction SilentlyContinue; $devArg = 'none' }
        'ovcpu'  { $env:GGML_OPENVINO_DEVICE = 'CPU'; $devArg = 'OPENVINO0' }
        'static' { $env:GGML_OPENVINO_DEVICE = 'CPU'; $env:GGML_OPENVINO_FORCE_STATIC = '1'; $devArg = 'OPENVINO0' }
        default  { $env:GGML_OPENVINO_DEVICE = $arm; $devArg = $arm }
    }
    $cache = Join-Path $env:LOCALAPPDATA 'ov_cache'
    $armCache = Join-Path $cache ("ppl_{0}_{1}" -f $arm, $combo)
    if (Test-Path $armCache) { Remove-Item $armCache -Recurse -Force }
    $env:OPENVINO_CACHE_DIR = $armCache

    $tag = [IO.Path]::GetFileNameWithoutExtension($Model) -replace '[^A-Za-z0-9_.-]', '_'
    $log  = Join-Path $OutDir ("ppl_{0}_{1}.log" -f $arm, $tag)
    $errl = Join-Path $OutDir ("ppl_{0}_{1}.err" -f $arm, $tag)
    $bat  = Join-Path $OutDir ("ppl_{0}_{1}.bat" -f $arm, $tag)
    $exitFile = Join-Path $OutDir ("ppl_{0}_{1}.exit" -f $arm, $tag)
    Remove-Item $log, $errl, $exitFile -Force -ErrorAction SilentlyContinue
    $argl = "-m `"$Model`" -f `"$Corpus`" -c $Ctx --seed 42 --temp 0 -dev $devArg"
    @(
        '@echo off',
        ('set "PATH={0};{1};%PATH%"' -f $bin, $ovlibs),
        ('"{0}" {1} 1>"{2}" 2>"{3}"' -f $exe, $argl, $log, $errl),
        ('echo %ERRORLEVEL% > "{0}"' -f $exitFile)
    ) | Set-Content -Path $bat -Encoding ASCII
    $wp = Start-Process -FilePath $env:ComSpec -ArgumentList @('/c', "`"$bat`"") -NoNewWindow -PassThru
    $rssPeak = 0; $tick = 0
    while (-not $wp.HasExited -and $tick -lt 7200) {   # 250ms x 7200 = 30min guard
        $kid = Get-CimInstance Win32_Process -Filter "ParentProcessId=$($wp.Id)" -ErrorAction SilentlyContinue |
               Where-Object { $_.Name -eq 'llama-perplexity.exe' } | Select-Object -First 1
        if ($kid) {
            $q = Get-Process -Id $kid.ProcessId -ErrorAction SilentlyContinue
            if ($q -and $q.WorkingSet64 -gt $rssPeak) { $rssPeak = $q.WorkingSet64 }
        }
        $tick++
        Start-Sleep -Milliseconds 250
    }
    if (-not $wp.HasExited) { try { $wp.Kill(); $wp.WaitForExit() } catch {} }

    $exit = if (Test-Path $exitFile) { (Get-Content $exitFile -Raw).Trim() } else { '?' }
    $rss  = if ($rssPeak) { [math]::Round($rssPeak / 1MB) } else { 0 }
    $t = @()
    # PS 5.1 Get-Content defaults to ANSI - perplexity writes UTF-8, pin it explicitly
    if (Test-Path $log)  { $t += Get-Content $log  -Encoding UTF8 }
    if (Test-Path $errl) { $t += Get-Content $errl -Encoding UTF8 }
    # this fork prints 'Final estimate: PPL = x.xxxx +/- y' (NOT 'ppl:' - that cost one empty row)
    $pplLine  = $t | Select-String 'PPL\s*=\s*([0-9.]+)|ppl:\s*([0-9.]+)' | Select-Object -Last 1
    $tokLine  = $t | Select-String 'total tokens\s*=\s*([\d,]+)|n\t=\s*([\d,]+)' | Select-Object -Last 1
    $tpsLine  = $t | Select-String '([0-9.]+)\s+tokens per second' | Select-Object -Last 1
    $minLine  = $t | Select-String '^\s*([0-9.]+)\s+minutes\s*$' | Select-Object -Last 1
    $ppl = ''
    if ($pplLine) {
        $g1 = $pplLine.Matches[0].Groups[1].Value
        $ppl = if ($g1) { $g1 } else { $pplLine.Matches[0].Groups[2].Value }
    }
    $toks = ''
    if ($tokLine) {
        $g1 = $tokLine.Matches[0].Groups[1].Value
        $toks = if ($g1) { $g1 -replace ',' } else { $tokLine.Matches[0].Groups[2].Value -replace ',' }
    }
    $tps = ''
    if ($tpsLine) { $tps = $tpsLine.Matches[0].Groups[1].Value }
    elseif ($minLine -and $toks) { $tps = [math]::Round($toks / ([double]$minLine.Matches[0].Groups[1].Value * 60), 1) }
    if (-not $toks -and $TokCount) { $toks = "$TokCount" }   # fork prints no total-tokens line
    $row = '{0},{1}\{2},{3},{4},{5},{6},,{7},{8},{9},{10},arm={3}' -f (Get-Date -Format 'o'),
        $HostTag, $combo, $arm, (Split-Path $Corpus -Leaf), $exit, $toks, $ppl, $tps, $rss,
        (Split-Path $log -Leaf)
    Add-Content $csv $row -Encoding UTF8
    Write-Host ("[{0}] ppl={1} tok={2} t/s={3} rss={4}MiB exit={5}" -f $arm, $ppl, $toks, $tps, $rss, $exit)
}
"evidence: $csv"
