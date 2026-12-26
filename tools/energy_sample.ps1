<#
    energy_sample.ps1 - energy/occupancy sampler wrapper for ladder runs (S16.3-9).
    Starts the workload, samples PDH counters at fixed interval until it exits, writes
    one CSV + a summary line. Windows has no portable package-power counter on this
    SKU: record the measured package power from Intel XTU in the manual column while
    sampling (manual_ppt_w); energy-per-token is computed from it when provided.
    Honesty rule: counters are UTILIZATION, not power - never present them as watts.
#>
param(
    [Parameter(Mandatory = $true)][string]$Exe,
    [string[]]$ExeArg = @(),
    [string]$Tag = 'run',
    [int]$IntervalMs = 1000,
    [double]$Tokens = 0,
    [string]$OutDir = ''
)
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
if (-not $OutDir) { $OutDir = Join-Path $repo 'tmp\energy' }
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$csv = Join-Path $OutDir ("{0}_{1}.csv" -f $Tag, (Get-Date -Format 'yyyyMMdd_HHmmss'))
'elapsed_s,cpu_util_pct,igpu_util_pct,dgpu_util_pct,workload_rss_mib,manual_ppt_w,note' |
    Set-Content $csv -Encoding UTF8

$psi = New-Object Diagnostics.ProcessStartInfo
$psi.FileName = $Exe
$psi.Arguments = ($ExeArg -join ' ')
$psi.UseShellExecute = $false
$psi.WorkingDirectory = Split-Path $Exe
$p = [Diagnostics.Process]::Start($psi)

function Get-GpuUtil([string]$pidFilter) {
    # GPU Engine instances carry pid; aggregate utilization over all instances of that pid
    try {
        $q = Get-Counter '\GPU Engine(*_pid' + $pidFilter + '*)\Utilization Percentage' -ErrorAction Stop
        return [math]::Round((($q.CounterSamples | Measure-Object -Property CookedValue -Sum).Sum), 1)
    } catch { return '' }
}
$t0 = Get-Date
$samples = 0; $cpuSum = 0.0; $igpuSum = 0.0; $dgpuSum = 0.0
while (-not $p.HasExited) {
    $el = [math]::Round(((Get-Date) - $t0).TotalSeconds, 1)
    $cpu = try { [math]::Round((Get-Counter '\Processor(_Total)\% Processor Time' -ErrorAction Stop).CounterSamples[0].CookedValue, 1) } catch { '' }
    $ig = Get-GpuUtil $p.Id
    $dg = ''
    $rss = [math]::Round($p.WorkingSet64 / 1MB)
    Add-Content $csv ("{0},{1},{2},{3},{4},," -f $el, $cpu, $ig, $dg, $rss)
    if ($cpu -ne '') { $cpuSum += $cpu }
    if ($ig -ne '') { $igpuSum += $ig }
    $samples++
    Start-Sleep -Milliseconds $IntervalMs
}
$el = [math]::Round(((Get-Date) - $t0).TotalSeconds, 1)
Add-Content $csv ("{0},,,,{0},,exit={1}" -f $el, $p.ExitCode)
$avgCpu = if ($samples) { [math]::Round($cpuSum / $samples, 1) } else { 0 }
$avgIg  = if ($samples) { [math]::Round($igpuSum / $samples, 1) } else { 0 }
Write-Host ("tag={0} secs={1} samples={2} avg_cpu={3}% avg_igpu={4}% exit={5} csv={6}" -f
    $Tag, $el, $samples, $avgCpu, $avgIg, $p.ExitCode, $csv)
Write-Host 'fill manual_ppt_w (Intel XTU package power) then: J/token = avg_ppt_w * secs / tokens'
