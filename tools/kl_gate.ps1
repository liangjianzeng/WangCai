<#
    kl_gate.ps1 - ③ quantization fidelity gate toolchain (S6.2/S16.3, pre-registered gates).
    Chain: base logits from A -> (optionally quantize A to B via -ot overrides) ->
    KL divergence of B against A on the frozen corpus. Rows appended to evidence csv.
    Toolchain smoke proven 2026-12-26 on LFM3 (Q4_K_M -> Q8_0, Mean KLD 0.0244).
    Gate thresholds are pre-registered on target runs, NOT here - this emits numbers.
#>
param(
    [Parameter(Mandatory = $true)][string]$ModelA,          # reference (e.g. original IQ3_XXS)
    [string]$ModelB = '',                                    # compared model; empty = quantize copy
    [string]$QuantTo = '',                                   # e.g. Q4_K (requires -OtOverride)
    [string]$OtOverride = '',                                # llama-quantize -ot pattern:type
    [string]$Corpus = '',
    [string]$OutDir = '',
    [int]$Ctx = 4096
)
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
if (-not $Corpus) { $Corpus = Join-Path (Join-Path $repo 'eval\corpus') 'ref_corpus.txt' }
if (-not $OutDir) { $OutDir = Join-Path $repo 'tmp\kl_gate' }
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$bin = Join-Path (Join-Path (Join-Path $repo 'src') 'llama') 'build\bin'
$env:PATH = "$bin;$(Join-Path (Join-Path $repo 'ov') 'openvino')\libs;" + $env:PATH
$tag = [IO.Path]::GetFileNameWithoutExtension($ModelA) -replace '[^A-Za-z0-9_.-]', '_'
$logits = Join-Path $OutDir ("{0}.logits.bin" -f $tag)
# native arm: same discipline as run-ppl native - unset OV env, force -dev none,
# otherwise the OV backend silently takes the graph and dies on dynamic-dim KV.
foreach ($v in 'GGML_OPENVINO_DEVICE','GGML_OPENVINO_ENABLE_FALLBACK','GGML_OPENVINO_FORCE_STATIC','GGML_OPENVINO_ALLOW_VIRTUAL') { Remove-Item "env:$v" -EA SilentlyContinue }

Write-Host '[1/3] base logits'
$eap0 = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
& (Join-Path $bin 'llama-perplexity.exe') -m $ModelA -f $Corpus -c $Ctx -dev none --save-all-logits $logits 2>&1 |
    Select-String 'ppl:|saving all logits' | ForEach-Object { Write-Host ('  ' + $_.Line.Trim()) }
$ErrorActionPreference = $eap0

if (-not $ModelB) {
    if (-not $QuantTo) { throw 'either -ModelB or -QuantTo (+-OtOverride) is required' }
    $ModelB = Join-Path $OutDir ("{0}_{1}.gguf" -f $tag, $QuantTo)
    Write-Host ('[2/3] quantize copy -> ' + $QuantTo)
    $qa = @('--allow-requantize')
    if ($OtOverride) { $qa += @('-ot', $OtOverride) }
    $qa += @($ModelA, $ModelB, $QuantTo)
    $eap0 = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    & (Join-Path $bin 'llama-quantize.exe') @qa 2>&1 | Select-String 'quantizing|Requantizing|error' |
        ForEach-Object { Write-Host ('  ' + $_.Line.Trim()) }
    $ErrorActionPreference = $eap0
} else {
    Write-Host '[2/3] using provided ModelB'
}

Write-Host '[3/3] KL divergence'
$kl = Join-Path $OutDir ("{0}_vs_{1}.kl.txt" -f $tag, ([IO.Path]::GetFileNameWithoutExtension($ModelB) -replace '[^A-Za-z0-9_.-]', '_'))
$eap0 = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
& (Join-Path $bin 'llama-perplexity.exe') -m $ModelB -f $Corpus -c $Ctx -dev none --kl-divergence --kl-divergence-base $logits *>&1 |
    Tee-Object -FilePath $kl | Select-String 'KLD:|ppl:' | ForEach-Object { Write-Host ('  ' + $_.Line.Trim()) }
$ErrorActionPreference = $eap0
$mean = (Select-String -Path $kl -Pattern 'Mean\s+KLD:\s*([0-9.]+)' | Select-Object -Last 1)
$max  = (Select-String -Path $kl -Pattern 'Max(imum)?\s+KLD:\s*([0-9.]+)' | Select-Object -Last 1)
'host,arm_note,modelA,modelB,corpus,ctx,mean_kld,max_kld,kl_file,timestamp' | Set-Content (Join-Path $OutDir 'kl_evidence.csv') -Encoding UTF8
$row = 'dev-3720,pre228V-toolchain,{0},{1},{2},{3},{4},{5},{6},{7}' -f (Split-Path $ModelA -Leaf),
    (Split-Path $ModelB -Leaf), (Split-Path $Corpus -Leaf), $Ctx,
    $(if ($mean) { $mean.Matches[0].Groups[1].Value } else { '?' }),
    $(if ($max)  { $max.Matches[0].Groups[1].Value } else { '?' }),
    (Split-Path $kl -Leaf), (Get-Date -Format 'o')
Add-Content (Join-Path $OutDir 'kl_evidence.csv') $row -Encoding UTF8
Write-Host ('kl_evidence: ' + (Join-Path $OutDir 'kl_evidence.csv'))
