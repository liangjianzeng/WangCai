# v_baseline_run.ps1 -- V1/V2/V3 收益门基线运行器（骨架，审查 #1 建议 3 预排）
#
# 用途：T2 通关后衔接 V 阶段（数值对拍 + 同轮计时 + v(M) 曲线）。
# 本脚本只负责「跑 + 采集」，不含对拍判读——对拍设计待 T2 判定后按
# decode 实际输出面（logits/KV/状态）定稿，避免预置错误判据。
#
# 用法示例：
#   pwsh -File tools\v_baseline_run.ps1 -Device npu -Ubatch 128 -LogName v1_npu_ub128
#   pwsh -File tools\v_baseline_run.ps1 -Device cpu -Ubatch 128 -LogName v1_cpu_ref
#
# 已实核的配方事实（2026-12-29 npu60/62 取证）：
# - 设备选择走 GGML_OPENVINO_DEVICE 环境变量，不是 -dev（ggml-openvino.cpp:1790 guard）。
# - prompt = 23 token（g02 算术行无句号），复现 13/6/4 切分。
# - fork 的 llama-cli 会 spawn 本地 server 子进程（日志含 srv 行属正常）。

param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('npu', 'cpu', 'gpu')]
    [string] $Device,          # GGML_OPENVINO_DEVICE 值：NPU/CPU/GPU

    [int] $Ubatch = 128,       # -ub（npu62=128 / npu63=6 双臂口径）

    [Parameter(Mandatory = $true)]
    [string] $LogName,         # 日志名（落 C:\Users\jianz\<LogName>.log）

    [int] $NTokens = 2,        # -n 生成 token 数（V2 计时臂可加大）

    [string] $ExtraEnv = ''    # 追加 env 键值对，空格分隔，如 "K1=V1 K2=V2"
)

$ErrorActionPreference = 'Stop'

# TODO(V1 对拍判读，待 T2 判定后定稿)：
# - NPU 臂：GGML_OPENVINO_DEBUG_VIEW=1 时 dump_ov_outputs_raw 可落 decode 输出面；
#   CPU/GPU 参照臂需要对应的输出采集路径（llama.cpp 侧 logits 导出或 fork 钩子）。
# - 对拍口径：logits/KV/状态三档（总计划 V 行），HC=a 恒等退化路径首验。

$env:GGML_OPENVINO_DEVICE = $Device.ToUpper()
$env:GGML_OPENVINO_DISABLE_DECODE_LEVELS = '1'
$env:GGML_OPENVINO_CHUNK_REAL = '1'
$env:GGML_OPENVINO_GDN_REF = '1'
$env:GGML_OPENVINO_DEBUG_VIEW = '1'
$env:GGML_OPENVINO_DEBUG_STACK = '1'

if ($ExtraEnv.Trim().Length -gt 0) {
    foreach ($pair in $ExtraEnv.Trim() -split '\s+') {
        $idx = $pair.IndexOf('=')
        if ($idx -gt 0) {
            Set-Item -Path ("env:" + $pair.Substring(0, $idx)) -Value $pair.Substring($idx + 1)
        }
    }
}

$logPath = 'C:\Users\jianz\' + $LogName + '.log'
$cli = 'D:\MyWork\WangCai\src\llama\build\bin\llama-cli.exe'
$prompt = '请计算 2742×13+44，只给出最终数字，先不要输出过程'

Write-Host ("run: device=" + $Device + " ub=" + $Ubatch + " n=" + $NTokens + " log=" + $logPath)

& $cli -m 'D:\MyLLM\bench\trunk_view_L2_h5c.gguf' -c 256 -b 128 -ub $Ubatch `
    -ngl 99 --no-warmup --partial-load -lv 4 -p $prompt -n $NTokens `
    2>&1 | Out-File $logPath -Encoding utf8

$exit = $LASTEXITCODE
Write-Host ("done exit=" + $exit + " log=" + $logPath)

# 采集面提示（判读时另行人工/脚本分析，本脚本不判读）：
# - 计时行：grep 'eval time|prompt processing|tokens per second' <log>
# - T2 标记：grep '\[T2\]' <log>
# - 生成文本：stdout 段（Out-File 同流，需从日志中辨认）
exit $exit