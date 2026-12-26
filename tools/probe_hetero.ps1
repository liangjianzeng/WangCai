<#
    probe_hetero.ps1 - HETERO entry-gate two-state probe (S13.5, S16.3-2 acceptance).
    State A (default): GGML_OPENVINO_DEVICE=HETERO:... must be REJECTED by
    resolve_openvino_device_name (regression guard for the opt-in micropatch).
    State B (opt-in): GGML_OPENVINO_ALLOW_VIRTUAL=1 must pass resolve; whether OV then
    compiles/runs the graph is an OV-side fact logged separately (probe arm, never a
    gate number). Small model by default for fast entry verification.
    WER DontShowUI is set for the run (abort -> WerFault dialog would hang the probe)
    and restored afterwards.
#>
param(
    [string]$Model = 'E:\DTXY\WangCai\models\LFM3-1.7B-Q4_K_M.gguf',
    [string]$Device = 'HETERO:NPU,GPU.0',
    [string]$OutDir = '',
    [int]$TimeoutSec = 300
)
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
if (-not $OutDir) { $OutDir = Join-Path $repo 'tmp\probe_hetero' }
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$bin = Join-Path (Join-Path (Join-Path $repo 'src') 'llama') 'build\bin'
$ovlibs = Join-Path (Join-Path (Join-Path $repo 'ov') 'openvino') 'libs'
$cli = Join-Path $bin 'llama-cli.exe'
$werKey = 'HKCU:\Software\Microsoft\Windows\Windows Error Reporting'
$werHad = Test-Path $werKey
$werOld = if ($werHad) { (Get-ItemProperty $werKey -Name DontShowUI -ErrorAction SilentlyContinue).DontShowUI } else { $null }
New-Item -ItemType Directory -Force -Path $werKey | Out-Null
Set-ItemProperty $werKey -Name DontShowUI -Value 1 -Type DWord
try {
    function Invoke-Probe([string]$state, [hashtable]$extraEnv) {
        $bat = Join-Path $OutDir ("{0}.bat" -f $state)
        $log = Join-Path $OutDir ("{0}.log" -f $state)
        $errl = Join-Path $OutDir ("{0}.err" -f $state)
        $exitFile = Join-Path $OutDir ("{0}.exit" -f $state)
        $lines = New-Object System.Collections.Generic.List[string]
        $lines.Add('@echo off')
        foreach ($k in $extraEnv.Keys) {
            $lines.Add(('set "{0}={1}"' -f $k, $extraEnv[$k]))
        }
        $lines.Add(('set "GGML_OPENVINO_DEVICE={0}"' -f $Device))
        $lines.Add(('set "PATH={0};{1};%PATH%"' -f $bin, $ovlibs))
        $lines.Add(('"{0}" -m "{1}" -p "hi" -n 4 --temp 0 -st 1>"{2}" 2>"{3}"' -f $cli, $Model, $log, $errl))
        $lines.Add(('echo %ERRORLEVEL% > "{0}"' -f $exitFile))
        [IO.File]::WriteAllLines($bat, $lines)
        $p = Start-Process -FilePath $env:ComSpec -ArgumentList @('/c', "`"$bat`"") -NoNewWindow -PassThru
        if (-not $p.WaitForExit($TimeoutSec * 1000)) {
            Get-Process -Name 'llama-cli' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
            Write-Host ("[{0}] TIMEOUT after {1}s (killed llama-cli)" -f $state, $TimeoutSec)
        }
        $exit = if (Test-Path $exitFile) { (Get-Content $exitFile -Raw).Trim() } else { '?' }
        $errTxt = if (Test-Path $errl) { Get-Content $errl -Raw } else { '' }
        $rejected = $errTxt -match 'is not available'
        Write-Host ("[{0}] exit={1} rejected_by_resolve={2}" -f $state, $exit, $rejected)
        ($errTxt -split "`r?`n" | Select-String 'HETERO|not available|OpenVINO|compile|GGML_ABORT|error' |
            Select-Object -First 8) | ForEach-Object { Write-Host ('    ' + $_.Line.Trim()) }
        return [pscustomobject]@{ state = $state; exit = $exit; rejected = $rejected }
    }
    $a = Invoke-Probe 'A_default_reject' @{}
    $b = Invoke-Probe 'B_optin_pass' @{ GGML_OPENVINO_ALLOW_VIRTUAL = '1' }
    $pass = ($a.rejected) -and (-not $b.rejected)
    if ($pass) { Write-Host 'HETERO_GATE=PASS (A rejects, B passes resolve)' }
    else { Write-Host 'HETERO_GATE=FAIL (check logs in tmp\probe_hetero)'; exit 1 }
}
finally {
    if ($null -ne $werOld) { Set-ItemProperty $werKey -Name DontShowUI -Value $werOld }
    elseif ($werHad) { Remove-ItemProperty $werKey -Name DontShowUI -ErrorAction SilentlyContinue }
    else { New-ItemProperty $werKey -Name DontShowUI -Value 0 -PropertyType DWord -Force | Out-Null; Remove-ItemProperty $werKey -Name DontShowUI -ErrorAction SilentlyContinue }
}
