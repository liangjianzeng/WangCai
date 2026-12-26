# 当前状态

按时间点记录、来自实测、可被证伪。每一条论断都附上能证实或推翻它的命令。

**基线：** llama.cpp `abb76ab380c7f3f731e365a859fb4cc64e939bb8` + [patches/](../patches/README.md)
**运行时：** OpenVINO 2026.5.1（2026-12-25/26 自 2026.4.1 升级；12-26 四目标构建+设备枚举验证通过，NPU 复测待做；下述数字均为 2026.4.1 所测）·
**机器：** Intel Core Ultra 9 275HX、Intel AI Boost (NPU 3720)、32 GB
**在研模型：** LFM3-1.7B `Q4_K_M`，1049 MB，24 层
（13 门控短卷积 + 5 滑动窗口@256 + 6 全局注意力）

## 里程碑

| # | 里程碑 | 状态 | 证据 |
|---|---|---|---|
| 0.1 | 不装 GPU/OpenCL SDK 也能构建 OpenVINO 后端 | ✅ | 在 Build Tools + OpenVINO wheel 安装环境上跑 `tools\build.ps1` |
| 0.2 | NPU 设备被枚举且可选中 | ✅ | `llama-cli --list-devices` → `OPENVINO3: ... Intel(R) AI Boost (NPU 3720)` |
| 0.3 | 两张静态图都能在 NPU 上编译 | ✅ | 运行进入生成阶段；冷编译 36.4 s 被记进加载耗时 |
| 0.4 | 混合 KV 环寻址正确 | ✅ | `ov-mask:` 显示 `is_swa=1 -> mask_kv=768`、`is_swa=0 -> mask_kv=1024` |
| 0.5 | 短卷积状态能跨解码步接续 | ✅ | 单 token prompt 在 NPU 上连续 40 个解码步仍连贯 |
| 0.6 | 静态路径在设备外被证明数值可信 | ✅ | `-Backend static`（CPU）输出连贯，早期 pass 与动态图逐位一致 |
| **1.1** | **NPU 输出与 CPU 参照数值对齐** | ✅（2026-10-31） | 根因定案并修复：静态 decode 图 RoPE 的 cos/sin 头轴隐式广播在 NPUW 降级下错误 tile（[defect1-rootcause.md](defect1-rootcause.md) 终章）。修复后缓存 row0 四头 cos 0.997+、范数逐位一致 |
| 1.2 | 贪心解码与参照逐 token 一致 ≥ 64 token | ✅（2026-10-31） | 修复后复测：p220 续写 CPU-static 与 NPU **64 token 逐字节一致**（修复前同等判据即通过、修复中断、现已恢复）；三问验收 3/3；zh 指令生成的 NPU 文本 72 token 连贯无坍塌。注意：自由生成的 top-1 与 f32 参照在第 5 步起分歧（f16 噪声复利，cos 维持 0.5–0.9，无修复前的 0.25 平台期）——判据按"逐 token 一致"以续写路径为准 |
| 1.3 | CI 里有验收测试 | ✅（2026-10-31） | `tools/accept-smoke.ps1`：三问贪心验收跑在 CPU 静态路径（覆盖 rope tile/rank align/set_rows 等设备无关翻译，requant 对齐 NPU 默认）；CI build job（windows）下载 Q4_K_M 并执行，缓存 1 GB 模型。NPU 专属闸门仍是本地 accept.ps1 |
| 2.1 | NPU 解码快过 OpenVINO-CPU | 🟡 | **2026-11-05 P14e 轮更新：1.7B tg 22.6 t/s（+61%）维持；4B tg 8.89 → 12.26 t/s（P14e 摘链，严格同 cache A/B 实锤 +38% 纯增益；vs P11 基线 6.89 = +78%）**——KV 行写出图外（full 层摘链，转默认 ON）。4B prefill 未达 +50%：pp512ck256 191.6（+41.6%）、pp2048ck128 52.5（+22.7%）——缺口归因为 DPU MatMul 计算域（54%）+ residual Add launch 界（27%，数学不可消）+ chunk 固定成本，translator 级杠杆已榨干（P15 MoE 无对象/P16 NegMul 被吸收，均 no-op）。早前（2026-11-01）的"decode 攻坚收官/带宽界"定案**已被 P11 证伪**，攻坚沿剖析继续。【历史】多跨度 decode 图组曾达 14-15 t/s；stateful 化证伪（7× 慢）、lm_head u4 化证伪（5× 慢）仍然成立。根因定案与测量见缺陷 2 节 |
| 2.1b | NPU 预填充具备竞争力 | ✅ | **反超参照（2026-11-04 性能轮）**：pp512 406→**779 t/s**（+92%）、pp2048 284→**433 t/s**（+52%；`FOLD=NO` 默认 + P14a/b，暖 blob `-r 3`），已高于原生 CPU 参照 570 与 OV-CPU 610（参照为早期 `-r 1` 轮次所测，同协议复测待补）。【历史】pp512 415 t/s = 原生参照的 73%；pp1024 NPU 368 对 OV-CPU 626 / 原生 605；8K prompt 122.6 t/s |
| 2.2 | 热启动 < 5 s | 🟡 | **热启动 23 s → 8.9 s（2026-11-01）**：requant 全量物化路径行分块并行（发现 ov::parallel_for 在本机构建是串行回退，改用 std::thread 池）+ 修 make_dirs 盘符 bug（Windows 下 CM 缓存曾静默失效）+ 多级图接入 COMPILED_MODEL_CACHE_DIR。剩 <5 s 需解决 NPUW blob 无权重 import（WEIGHTS_PATH/MODEL_PTR）与首次图下载 1.1 s，见 HANDOFF 2026-11-01 2.2 节 |
| 3.x | 模型线宽度（0.3 B–8 B、长上下文） | 🟡 | **长上下文打通：-c 8192（7K prompt 端到端）与 -c 16384（图级）在 NPU 通过**。**Q8_0 可用（2026-11-02 深夜结案）**：原"1.85 GB 必失败"系常驻进程挤占主机内存的污染测量，干净进程下 1.7B/Omni-2B Q8_0 在 c512/c2048 × chunk128/256 全通过（见缺陷 7 结案段） |
| 4.x | LFM3 全模态（音频输入、视觉输入） | 🟡 | **音频 + 视觉 NPU 均端到端（2026-11-01）**。音频：编码器 requant 修复（"a."-豁免，嵌入 cos 0.963→0.9997）、与 native Q8_0 参照逐字一致、level 图撞设备预算自动降级（零 env）；配置见 mtmd-audio-c512.ps1。视觉：两个根因连定案——①cacheless 图 `input_len=-1` size_t 回绕使多平面位置表读越界（改从 `ne[0]/n_planes` 取平面长度，CPU 静态逐位一致）；②NPUW 三元组 `NPU_USE_NPUW+NPUW_FOLD+FUNCALL_FOR_ALL` 损坏 clip 图（视觉图编译时擦除 FUNCALL_FOR_ALL + extra_cfg 4u），NPU 描述与 native 一致、文本三问 3/3。吞吐（2026-11-02）：warm encode 12.6 s → **亚秒级（542 ms 稳态 / 896 ms FS 冷）**（vs native 435 ms）——NPU 分支补 `ov::cache_dir` 插件 blob 缓存，权重烤成 Constants 的 clip 图此前 NPUW 缓存永不命中、每进程全量重编译 12.2 s。剩：音频 top-1 级 f16 分歧——**2026-11-02 定性为文本自由生成同族（非缺陷）**：同音频 n=128 自由描述，CPU-static 与 NPU 共享前缀 19 词（均正确识别 1000 Hz 正弦音），第 20 词起风格分岔、双方语义均对、无坍缩无平台期（`ctrl/mtmd-audio-freegen.ps1`）；验收判据按转写路径（逐字一致）为准 |

## 今天能用的部分

- **CPU 上的参照质量输出。** `-Backend native` 与 `-Backend ovcpu` 都能通过 chat 模板产出连贯的中英文
  回答。所有关于 NPU 的论断都以它为基准真值。
- **NPU 端到端跑完整模型**，包括递归的短卷积层、滑动窗口注意力和全局注意力层，开启 flash attention
  （`-fa 1`）且单序列。
- **静态路径在设备外可信。** CPU 上的 `GGML_OPENVINO_FORCE_STATIC=1` 复现 NPU 的代码路径，于是大部分
  调试变成秒级循环。
- **诊断手段已经足够定位缺陷**——精度差距正是这样被缩小到插件而不是图上的：原始输出转储、逐 pass 的
  top-token 对齐、逐元素比对、以及运行期的 NPU 编译配置覆盖。

## 未解决的缺陷

### 1. NPU 的 logits 被压平 —— **已修复（2026-10-31 根因定案 + 验收）**

> **结论（commit `63179ef`）：** 缺陷是**静态 decode 图 RoPE 的 cos/sin 头轴隐式广播**——
> `[1,1,1,128]` 广播到 `[1,1,4,128]` 在 NPUW 的 1-token（GEMV）形状降级下错误 tile，K 缓存
> 每行只剩偶数 128 块正确；prefill 同构广播在 `[1,1,256,4,128]` 上正确，故 prefill 无恙。
> 修复 = `rope.cpp` 显式 Concat tile + `translate_session.cpp` 注册门扩到 NPU；三问验收
> **3/3 首次全对**。完整证据链、被证伪的假设清单与当日方法论教训见
> [defect1-rootcause.md 终章](defect1-rootcause.md#2026-10-31-定案根因--静态-decode-图-rope-的-cossin-头轴广播在-npuw-降级下坏掉已修复并验收)。
> 下文保留为历史记录。

NPU 上的贪心解码与 CPU 参照一致 2–3 个 token，随后开始胡言乱语。

| Pass | CPU 参照 | NPU |
|---|---|---|
| prefill（生成中） | id2083 · 19.58 | id2083 · 17.53（余弦 `0.969`） |
| decode 1 | id1094 · 20.27 | id1094 · 13.51（余弦 `0.786`） |
| decode 2 | id310 · 25.87 | id310 · 15.81（余弦 `0.804`） |
| decode 3 | id5141 · 22.29 | **id342** · 14.91（余弦 `0.870`） |
| decode 4 | id278 · 26.06 | **id711** · 11.32（余弦 `0.726`） |

范数相同、峰值更低 → 这是精度的特征，不是寻址的特征。对一个约 220 token prompt 的**真实** prefill
chunk 做的逐层测量（conv 状态输出）显示：栈底就有一个小误差，并向上复利放大——`l0 0.9956`、`l9 0.873`、
`l13 0.534`、**`l17 0.163`**——而且在第一个 chunk 就已经存在，早于任何解码步与状态复用。退化集中在 conv
路径；注意力写入基本无辜：V 精确写入（200 行全部，最大绝对差 `2.7e-6`），K 稳定在 `0.90–0.9998`
**唯独第 0 行**错了八个数量级（余弦 `0.288`、最大绝对差 `1.06e10`）。那一行是整个调查中目前最具体的
线索。已排除项与仍然成立的结论列在
[npu-internals.md § 4](npu-internals.md#4-the-accuracy-gap)，包括完整的 NPUW / 动态量化开关扫描
（没有任何开关能修好它；关掉这些路径只会更糟）。

**在读任何比对结果之前，先把 pass 分类。** `prefill_0`、`prefill_1`、`decode_2` 是 llama.cpp 的预热：
同一模型换 prompt 重跑，它们逐字节不变。上面这张表的早期版本就是在预热数据上量的，只能重做；区分两者的
哈希比对方法写在 [npu-internals.md § 4](npu-internals.md#4-the-accuracy-gap)。

**一份原生 Q4_0 权重把两个被混为一谈的误差分开了。** 换用 `LFM3-1.7B-QAD-Q4_0.gguf`（ModelScope，
QAD = 量化感知蒸馏）之后，重量化造成的不对称基本消失，剩下两种行为按任务干净地劈开：220 token 的**续写**
在原生 CPU、OV-CPU 静态、NPU 三条路径上**逐字节一致**；而 64 token 的中文**指令跟随**仍然只在 NPU 上退化
（conv 状态余弦 `decode_2 0.989` → `decode_9 0.51` → 平台期 `≈0.25`，top-1 从第 10 步起发散）。
**续写是通路测试，不是连贯性测试**——设备算错时它照样一致。

复现：

```powershell
tools\run-npu.ps1 -Model models\LFM3-1.7B-Q4_K_M.gguf -PromptFile prompts\zh.txt -Backend static -Label cpu -DumpBin tmp\dumps\cpu
tools\run-npu.ps1 -Model models\LFM3-1.7B-Q4_K_M.gguf -PromptFile prompts\zh.txt -Backend npu    -Label npu -DumpBin tmp\dumps\npu
tools\top-token.ps1 -Dir tmp\dumps\cpu ; tools\top-token.ps1 -Dir tmp\dumps\npu
tools\compare-tensors.ps1 -A tmp\dumps\cpu -B tmp\dumps\npu
```

### 2. NPU 解码比 CPU 参照慢 6 倍（对核心主张是阻塞性的）—— **根因①已修复：多跨度 decode 图组落地（2026-11-01 第二轮）**

**修复实测（LFM3-1.7B，NPU 3720）：decode 14-15 t/s 与 ctx 无关**——c=8192 从 0.9 → 14.1 t/s
（**17×**），c=2048 从 3.3 → 14.3 t/s（4.5×）；c=512 维持 ~15 t/s。600-token 任务跨 256/512/1024
三级切换全程无错；token 流在不同 ctx 下逐字节一致；level 图 vs 全 ctx 图 48 步 logits 逐位一致。
实现与验证细节见 HANDOFF 2026-11-01 第二轮节。逃生门 `GGML_OPENVINO_DISABLE_DECODE_LEVELS=1`
回退全 ctx 单图。

**剩余分量**：状态 host↔device 往返（根因②，~30 ms/步 @c512 随级别缩小后仍是主要残差）与
lm_head 11 ms（根因③）。~~第三轮（stateful 化）~~：**已证伪（2026-11-01 探针）**——NPU 支持
VariableState（状态跨 infer 设备侧累积），但每步成本 ≈5-6 ms/MB（0.18 GB/s），比参数绑定
（8.4 MB 全步骤 6 ms，≈1.4 GB/s）慢 7 倍，路线反模式；参数绑定 + 级别裁剪即当前最优架构。
lm_head 杠杆亦已探察并证伪（2026-11-01）：NPU 上 lm_head（与 token_embd 共享，Q6_K）为 F16 常量 524 MB（历史规避 Q8_0_C 编译失败），13.7 ms/步近带宽界；改走与其余层同款的 u4（GGML_OPENVINO_REQUANT_EMBD_Q4，默认关）实测 13.0 → 2.5 t/s 慢 5×，精度无损但反模式；4B 复测（2026-11-02，Spark c512 n128 热跑）同判——u4 on 1.7 vs off 5.1 t/s（~3× 慢），且 tied embedding 连 prefill 一起拖累（19.0→14.8），反模式与模型规模无关。decode 性能攻坚收官，转里程碑 2.2 热启动。探针存档 tools/npu-probes/，细节见 HANDOFF 2026-11-01 第三轮节。

**decode 天花板的数学定案（2026-11-03，P3）**：transformer 每生成一个 token 必须把全部权重读一遍
（逐层一次），所以 decode 步时的下限 = **权重字节 ÷ 可实现带宽**。实测恰好在下限上：
LFM3-1.7B 驻留权重 ≈1.0 GB，15.7 GB/s → **64 ms/步**，实测 67 ms/步（14.9 t/s）；Spark-4B requant
后 ≈2.3 GB → **145 ms/步**，实测 145 ms/步（6.9 t/s）。两模型独立吻合到 3% 以内——KV/attention/
状态 I/O 全部压在余量里（级别图组已把 KV 读取裁到填充跨度），decode 是**纯权重带宽受限**，软件侧
无空间：更小权重 = u4 证伪（算子变慢吞掉收益）；remote tensor/零拷贝不改变 LPDDR 物理带宽；
15.7–15.9 GB/s 就是该 NPU DMA 路径的实测上限。~~decode 线正式关死，除非换硬件~~。
> **本定案已被 P11 证伪（2026-11-04）**：Q8_0 权重字节 +67% 步时不变（14.96 vs 14.07 t/s）——权重读取
> 根本没到带宽界；逐节点剖析显示 MatMul 仅占步时 18–23%，其余是 Add/Multiply/Concat/Parameter 算子汤。
> 软件侧空间真实存在：`FOLD=NO` 默认（P12）+ 每图共享小链（P14a/b）把 1.7B tg 推到 22.6 t/s（+61%）、
> pp512 推到 779 t/s（+92%）。见 HANDOFF 2026-11-04 P11/P12/P14。

<details><summary>第一轮解剖（2026-11-01，存档）</summary>

同一模型同一台机器上：8.3–12.6 t/s，对比原生 54.1 t/s、OpenVINO-CPU 21.7–29.2 t/s。逐节点剖析
（`GGML_OPENVINO_PROFILING=2` 已接入静态路径，每步输出 CSV）把 70 ms/步（-c 512）拆成：

同一模型同一台机器上：8.3–12.6 t/s，对比原生 54.1 t/s、OpenVINO-CPU 21.7–29.2 t/s。逐节点剖析
（`GGML_OPENVINO_PROFILING=2` 已接入静态路径，每步输出 CSV）把 70 ms/步（-c 512）拆成：

| 分量 | 耗时 | 机制 |
|---|---:|---|
| KV 状态 host↔device 往返 | ~32 ms/步 | NPU 没有 remote tensor（GPU 的 USMTensor 零拷贝在 NPU 不可用），每步全量搬运 ~11.5 MB，实测 0.4 GB/s |
| 全 ctx 跨度注意力 | 随 ctx 超线性 | 静态 decode 图把 attention_size **烤死为全 ctx**（`compute_llm_params` 的 `is_static` 分支）：c=512→70.6 ms、1024→115.7、2048→293.7，哪怕只填了 40 个 cell |
| lm_head MatMul | 10.9 ms/步 | [2048]×[128000] 单发 GEMV |
| 其余 MatMul/逐元素 | ~20 ms/步 | 短卷积、FFN 等 |

bind 开销只有 0.3 ms——时间全在 `infer_request->infer()` 内部。NPUW 开关
（DQ/FOLD/FUNCALL_FOR_ALL）全部无效，瓶颈不在折叠/量化策略。

**已证伪的修复**：把 attention_size 参数化（bind 真实 n_kv，FA 的 flat-KV reshape 本来就吃这个
输入）→ NPU 插件编译期拒绝动态中间形状（"to_shape was called on a dynamic shape"）——**NPU
静态图不容忍任何动态形状**。代码保留为 `GGML_OPENVINO_TRIM_DECODE_ATTENTION`（默认关，
CPU/GPU 静态实验用），blob 缓存键已隔离。

**NPU 兼容路线（第一轮时未实施，①已于第二轮落地，见节首）**：① 离散多跨度 decode 图组——每个
PAD(n_kv,256) 级别一张全静态图，按填充级别切换；② 状态往返需 NPU remote tensor 或 stateful 化。
见 HANDOFF 2026-11-01 节。

</details>

另：accept-smoke Q3 的"flake"已定案为测试基建 bug（`-match '2'` 匹配到性能行 t/s 数字 +
n=48 对思维链模型太短），与 zeroing/多级图无关——动/静态路径输出逐字节一致，非引擎回归。
accept-smoke.ps1 已修复（答案区段匹配 + 默认 n=96），3 轮 3/3 确定通过。

### 3. 超出 KV 缓存的序列会把 OpenVINO 后端拖垮 —— **根因已找到并修复（2026-10-31）**

只要序列长度越过 SWA 环（`-p 1024 -n 32 -c 1024`），KV 写入索引就落到缓存之外：CPU 插件报
`Check 'idxValue < static_cast<int64_t>(srcDimAxis) ...' failed at intel_cpu\src\nodes\scatter_update.cpp:915`，
NPU 插件则报 `ZE_RESULT_ERROR_DEVICE_LOST`。在 `llama-perplexity`（任意设备）与 `llama-bench -p 1024` 上
复现；`-p 512` 干净通过。

**机制**（`GGML_OPENVINO_DEBUG_INPUT` + `GGML_OPENVINO_DUMP_CGRAPH` 钉死）：llama.cpp 的
interleaved-SWA 缓存为**全量缓存**与 **SWA 子缓存**各建一个写索引输入张量，而 `build_input_k_idxs()`
把两者都命名为 `attn_inp_k_idxs` / `attn_inp_v_idxs`。解码器的参数表按名字注册（先到先得），SWA 的
索引张量被全量缓存的同名张量**覆盖**——窗口层于是拿着全量缓存的 cell id（线性增长到 ctx）散射进
只有 `n_swa` 大小的环。原生 ggml 后端各自绑定各自的张量指针，所以 `-dev none` 一直没事。这与
注意力 mask 的同名冲突是同一类失败——mask 那次已经在
`get_tensor_graph_input_ov_name()` 里按张量身份区分过，索引张量当时被漏掉了。

**修复**（2026-10-31，两轮迭代后的最终形态）：同一个函数里按 `SET_ROWS` 目的缓存所在层的 SWA 归属给
索引参数追加 `_swa` 后缀——但**只对 prefill 图与动态路径**。静态 decode 图必须保持单一合并参数：
NPUW 对它的参数表结构敏感，多出一个（环长以内数值完全相同的）参数，编译出的设备图每个 decode 步都
输出 NaN——同样的改名在 prefill 图上则逐字节惰性。decode 图的越界改由图内的 `Mod(索引, 环行数)` 解决：
环内恒等（数值与修复前一致），越环回绕（有界、不崩，与 prefill 同一近似口径）。改名还要求
**每相位各自的 decoder 对象**：`ptr` 与 `ptr_prefill` 若在首 pass 是 prefill 时别名到同一对象，
下一个 decode pass 会经 `update_io` 把它重注册成 decode 命名，再下一个 prefill pass 就会绑到不存在的
名字上（`utils.h` 的 `ptr_prefill` 注释）。

修复后 `-p 1024 -n 32 -fa 1` 三条路径全部通过：

| 执行路径 | pp1024 | tg32 |
|---|---:|---:|
| 原生 ggml CPU（参照） | 605 t/s | 56.7 t/s |
| OpenVINO · CPU 动态 | 626 t/s | 30.5 t/s |
| OpenVINO · NPU 静态 | 368 t/s | 14.5 t/s |

`llama-perplexity` 因此解锁，可以重新用作精度指标。附带说明：在环长以内（如 670 token 的 p220），
两套索引张量的数值相同，修复不改变任何数值——修复前后 NPU prefill 的 K/V 转储中，**第 1 行起逐位
相同（余弦 1.0000），唯独第 0 行不同**——见 [npu-internals.md § 4](npu-internals.md#4-the-accuracy-gap)
的新发现：第 0 行根本没被真实 prompt 写过。

### 4. `GGML_OPENVINO_DEBUG_NODE` 在 NPU 上让进程中止 —— 已改为显式拒绝（2026-10-31）

往图里追加 `Result` 节点会让 NPUW 在编译期死掉。现在 `translate_session.cpp` 在 NPU 上直接拒绝该
请求并给出指向 `GGML_OPENVINO_DUMP_BIN` 的提示（拒绝警告走 `GGML_LOG_WARN`，在早期日志汇上不一定
可见；判据是带 `GGML_OPENVINO_DEBUG_NODE` 的运行不再产生 `__debug_*` 输出）。附带的新测量：在
OpenVINO 2026.4.1 上，硬中止不再复现，但**带附加 Result 编译出的 NPU 图 logits 全 NaN**——拒绝它
同时防止了一种静默劣化。

### 5. 缺少对照模型 —— 已补上（2026-10-31）

Qwen3（纯 transformer，与 LFM3 的混合结构完全不同）作为对照：

| 模型 | 原生 / OV-CPU | NPU |
|---|---|---|
| `Qwen3-4B-Q4_K_M`，`-c 1024` | 两者输出一致且连贯 | **`ZE_RESULT_ERROR_OUT_OF_HOST_MEMORY`**（`pfnAppendGraphExecute`，编译能过、执行放不下） |
| `Qwen3-4B-Q4_K_M`，`-c 512` | 连贯 | 跑通但**从第一步就是单 token 塌缩**（`GGGG…`） |
| `Qwen3-1.7B-Q4_K_M`，`-c 1024` | 连贯（16.3 t/s） | 跑通但输出退化（0.9 t/s，响应为空） |

结论：数值缺陷**不是 LFM3 特有的**——它跟着"NPU 静态路径"走，而不是跟着混合架构走。同时 4B 在
`-c 1024` 下连图都放不下，给 Phase 3 的"实用上限在 1–3 B"猜想提供了第一个数据点。

**健康栈复测（2026-10-31 下午）：** 在排除内存预算干扰的 `-c 512` 下重测，Qwen3-1.7B 依旧是
从第一步起的单 token 塌缩（`GGGG…`，3.5 t/s）——上表的 NPU 列在健康栈上**成立**，缺陷 1 与
混合架构无关这一点也有了自己当时的证据链。同轮 QAD-Q4_0 的三问验收（贪心解码）：**0/3**——
每条回答开头 10–15 个 token 连贯、随后漂移，与缺陷 1 的"逐步发散"特征一致。

### 6. 一次 OOM 会把 NPU 驱动带进坏状态（2026-10-31，**叙述已修正两次**）

Qwen3-4B 的执行期 `OUT_OF_HOST_MEMORY`（`pfnAppendGraphExecute`）之后，当晚所有 NPU 转储都是 NaN。
当时判定为"驱动回读被楔住、跨进程跨 DLL 存活"。**这个叙述与后续证据冲突**：重启后用 `7b796fc`
构建重测，全部转储恢复正常——而重启前的 NaN 与该构建给 decode 图引入的多余参数（缺陷 3 的第一轮
修复，已被 `7b796fc` 改正）在时间线上重合。因此"OOM 楔住回读"与"NPUW 对参数表敏感导致 NaN"两个
因素当时被混在一起，无法事后分离。保留的教训：**(a)** 执行期 OOM 之后不要在同一驱动状态下做精度
测量（`pnputil /restart-device` 或重启）；**(b)** "文本正常 + 转储 NaN"首先应当怀疑当次的图变更，
而不是驱动状态——本仓库同时改动两者的概率不低。

**第二次修正（同日晚间）：** 当天下午又出现一轮"崩溃后一切变慢 + `UNINITIALIZED`"，用了一整轮
设备电源循环、驱动重绑定仍无法恢复，几乎再次得出"驱动楔住"——最后证明真凶是**主机内存被另一
进程吃掉**（见缺陷 7 的重框），与驱动状态无关。教训升级：异常退出后的性能异常，**先做微型图
基准（1 个 matmul 的编译与 infer 计时）和内存占用排查**，两者都正常才能谈驱动状态；
不要在没跑基准的情况下重启机器或复位设备。

### 7. Q8_0 模型被 NPU 驱动的主机内存预算阻塞（新发现，2026-10-31；当晚重框；**2026-11-02 深夜结案——非阻塞**）

LFM3-1.7B 与 Omni-2B 的 Q8_0 checkpoint（源文件均 1.85 GB）在 NPU 上编译成功但在首次执行时死于
`L0 pfnAppendGraphExecute: ZE_RESULT_ERROR_UNINITIALIZED`（DQ 关闭时为显式
`OUT_OF_HOST_MEMORY`）。已排除：NaN scale（打包权重有校验，零命中）、驱动楔住（之后 Q4_K_M 立即
正常）、IR 结构差异（两模型直方图一致）、重量化配置（强制 Q4_0_128 与 `q4_sym128_all` 同样失败）、
内存开关（`REDUCE_COMPILE_MEM`/`RELEASE_WEIGHTS` 无效——后者被 `is_gpu()` 门住，且 NPU 零拷贝读
重打包权重，源缓冲无法像 GPU 那样丢弃）。**尺寸边界已钉准：源 ≤ 1.26 GB（Q4_K_M/QAD-Q4_0/Q5_K_M/
Omni-Q4_0）全部通过，1.85 GB 必失败。** 修复方向：NPU 路径在重量化完成后释放 ggml 源权重缓冲
（Windows 上需 VirtualFree(MEM_DECOMMIT) 等价物 + 失败快速路径），需要谨慎处理张量生命周期。

**当晚追加重框（2026-10-31 下午）：** 这个"边界"不是模型尺寸的固有属性，而是
**(模型 + ctx KV + 编译工作区) 对比当刻可用的主机内存**。本机 iGPU 上一个常驻 ~23 GB 的
llama-server 把可用内存吃掉后，**0.98 GB 的 Omni-Q4_0 在 `-c 4096` 下也复现了完全相同的
`UNINITIALIZED`**，且编译跌进病态慢路径（20 s → 30+ min）、解码 60 倍变慢；`-c 512` 则一切
恢复正常（13.8 t/s）。曾据此误判为"驱动楔住"——设备电源循环、驱动重绑定、微型图基准
（0.2 s 编译 / 1 ms infer，全程健康）三重证据把楔住论推翻。经验：**NPU 异常先查内存大户
（`Get-Process`），再怀疑驱动**；预算边界必须标注测量时的可用内存，否则不可复现。
另见 [troubleshooting](troubleshooting.md) 的"编译/执行一夜之间慢了几十倍"条目与本机复位工具。

**结案（2026-11-02 深夜，BUDGET-TRACE + 干净进程纪律）：Q8_0 并未被阻塞。** 用当时的故障配置原样重测
——LFM3-1.7B-Q8_0 与 Omni-2B-Q8_0（各 1.85 GB），cli -st，c512/c2048 × chunk128/256，全新缓存目录，
`Get-Process llama*` 清残留——**四臂全部通过**（c2048 chunk256：pp 35.8 / tg 3.9，首请求含编译摊薄；
c512 chunk128：pp 53.0 / tg 6.3）。原"1.85 GB 必失败"边界正是当晚重框指出的污染源（常驻 ~23 GB 的
llama-server 挤占主机内存）叠加上三图驱逐与空批 decode 短路（2026-11-02）尚未落地。剩余真相收敛为
与 chunk256 定案同一条规则：**prefill 图 + 最大 decode 图 + 权重驻留 vs 当刻可用主机内存**——预算类
异常先 `Get-Process` 清大户、开 `GGML_OPENVINO_BUDGET_TRACE=1` 再下结论。

## 约束与不可妥协项

| 约束 | 原因 |
|---|---|
| 只能用 `-fa 1` | `-fa 0` 时 llama.cpp 把 V 摊成每行一个元素，OpenVINO 的 scatter 写回随即拒绝该索引 |
| 只能用 `-np 1` | 静态路径是单序列的；`-np 2` 会撞上 `state is only supported with stateless` |
| 不支持 bf16 | 在 NPU 的调度阶段就被拒绝 |
| 每种配置用全新的 `GGML_OPENVINO_CACHE_DIR` | 否则一张过期的编译图会无声胜出 |
| 一次执行期 OOM 之后不要信 NPU 转储 | 驱动回读路径被楔住，文本正常但转储全 NaN；见缺陷 6 与 [troubleshooting](troubleshooting.md) |
| 必须用 chat 模板 | instruct 模型被裸续写驱动，在任何后端（含原生 CPU）都会退化成重复胡话 |
| 每张图冷编译约 36 s | 使用持久缓存目录；见路线图 2.2 |

## 我们凭什么说一条论断是真的

三条值得在每个 PR 上强制执行的习惯：

1. **比对张量，不要用形容词。** 要 `compare-tensors.ps1` 的输出，不要"看起来好多了"。
2. **先对齐 pass 再比对。** 两次运行产生的图调用次数并不相同；拿第 N 个 pass 对第 N 个 pass，正是产出
   "自信且错误"结论的方法。
3. **证明设备。** `--list-devices` 加上一次转储比对——两台设备不可能逐位相同，而一次吞吐长得像 CPU 的
   "NPU 运行"，其实是跑在 CPU 上。

### 6. 副靶跨模型验证——Spark-X2.6-4B + Qwen3-4B 复测（2026-11-01）

两个与 LFM3 无关的外部模型家族（讯飞 Spark-X2.6-4B 稠密 Transformer、Qwen3-4B 复测）：

| 模型 | native / OV-CPU 动态 | OV-CPU 静态（三问） | NPU |
|---|---|---|---|
| `Spark-X2.6-4B-Q4_K_M`，`-c 512` | 全 ✓（77.4/8.2 t/s，裸跑） | **3/3（无 env）** | **3/3**（chunk128+禁 levels，decode 2.4 t/s） |
| `Qwen3-4B-Q4_K_M`，`-c 512`（复测） | ✓ | — | **3/3**（同配置，decode 2.3 t/s；2026-10-31 的单 token 塌缩不再复现） |
| `LFM3-1.7B-Q4_K_M`（对照重验） | ✓ 96.3/23.1 t/s | **3/3（无 env）** | ✓ 14.7 t/s 无回归 |

本轮副靶带来两个横切修复（影响所有模型，不止副靶）：
1. **u4 宿主视图修复**：这份 OV 构建 `ov::Tensor(u4, shape, ptr)` 抛 `is_pointer_representable`，
   所有非对称 4-bit 路径（native Q4_K 的 OV-CPU、q4_asym64 requant）此前不可用；修复后
   Q4_K_M 裸跑开箱即用，accept-smoke.ps1 已摘 requant env。
2. **native 非对称提取统一精确 f16 零点**：整数 zp 舍入让 LFM3 静态图思考退化（MoE 专家同因
   早已改 f16），推广到全模型后静态与 native 参照对齐。

NPU 4B 预算：默认配置执行期 `OUT_OF_HOST_MEMORY`（驱动侧）；chunk128+禁 levels 可跑。
配置与数字明细见 HANDOFF 2026-11-01 副靶节；脚本 tools/spark-npu-accept.ps1。
（**2026-11-02 修正**："禁 levels"已不需要——三图驱逐修复后 chunk128+levels-on 即生产配置，见下。）

性能轮（同日）：4B NPU decode 2.4 → ~6 t/s 稳态（level 预算三图问题修复，设备已贴 2.3 GB
权重带宽下限 ~7 t/s 的 85%）。数字口径：热缓存 + n≥128（n=64 的 headline 被 level 编译停顿
摊薄）。排查链与剩余杠杆见 HANDOFF 2026-11-01 性能轮及补记。

4B prefill（2026-11-02 深夜定案）：**预算规则 = prefill 图(chunk) + 最大 decode 图（级别 = KV
行跨度）联合驻留**。chunk256 时 lv≤512 可容（ctx≤512 的 cli -st 实测出 token，pp512 84.6→**131.5**
+55%、pp1900→65.9 +59%）；lv≥1024（即 ctx≥1024 的 srv 流 decode）超预算，首 execute ZE append 失败
（levels-off 报 OUT_OF_HOST_MEMORY 是同族；崩溃时系统仍余 21 GB 物理——驱动内部 per-process 配额）。
**"bench 同形状幸存"是假象**：decode-pass trace 显示 llama-bench tg 的 mask 恒 ≤256，从没编译过
lv>256 的图（其 pp 增益仍真）。1.7B chunk256 lv2048 ✅。生产配置：4B srv/chat chunk128 全 ctx；
ctx≤512 短对话可 chunk256；离线 bench chunk256 随便用。BUDGET-TRACE 遥测保留
（`GGML_OPENVINO_BUDGET_TRACE=1`，HANDOFF 2026-11-02 深夜）。**"llama-completion fastfail" 已结案
（2026-11-03，P8）——与 NPU 无关**：raw 流崩溃是 llama.cpp 非 jinja 模板路径对 Spark 聊天模板抛
"this custom template is not supported"（两处：启动 example 渲染 + 真实 prompt 应用，均未捕获 →
terminate 0xC0000409）；`--jinja`/`-no-cnv` 均绕过，且 raw 流下 backend 全程健康（lv512 编译+执行
成功），此前"raw 流独立缺陷"证伪。fork 修复（#9）：example 渲染包 try/catch + 工具自动 fallback
到 --jinja。engine 修复：空批 decode（raw==0）直接短路返回成功（不再编图；此前的 clamp-to-1
方案撤销）。

热跑基线表（2026-11-03，P5；cli -st、暖 blob + level 图已编、第二遍取数，脚本 ctrl/ck_hotbase.ps1
与 ck_4b2048.ps1；Generation 列以 llama-bench 口径为准——cli -st 的 per-step 计时被 CoT 行打印摊薄）：

| 组合（生产口径） | prefill 热 | decode（bench 口径） |
|---|---:|---:|
| 4B c2048 × chunk128（长上下文） | **38.0 t/s** | 6.9 t/s |
| 4B c512 × chunk256（短上下文 auto） | **55.5 t/s**（+46%） | 6.9 t/s（span 512） |
| 1.7B c2048 × chunk256（auto） | **223.5 t/s** | 14.9 t/s |

chunk512 证伪（同轮）：4B 每 chunk 9.3 s vs chunk256 的 1.95 s（span 超线性）、1.7B 98 vs 116 t/s
——**chunk256 全局甜点**；`-b 128` 亦证伪（ready 40.3 s）。`--no-warmup` server 净赢 2.7 s
（P1，README 已写建议）。decode 天花板数学定案见上（P3：每步=权重全量读）。
