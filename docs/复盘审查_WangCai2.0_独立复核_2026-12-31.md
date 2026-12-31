# WangCai 2.0 NPU+GPU 方案独立复盘审查（2026-12-31）

## 0. 审查说明与结论

- **审查对象**：WangCai 2.0 的 NPU+iGPU split-verify 方案，重点核验 trunk-only 语义、R4/R5/R13/R15 的测量口径、B 设计的 handoff 边界、缓存键和可复现性。
- **执行范围**：只读源码、文档和保留的原始产物；没有运行新的硬件 benchmark，没有修改引擎代码，没有提交或 push。
- **证据标记**：`源码证实` 指可直接读到的实现；`文档/原始产物支持` 指有文档或保留数据，但未必能独立复算；`未复现` 指当前可访问的原始产物不足以支持文档汇总；`需实验` 指尚无结论，不能当作已证明事实。
- **当前项目状态**：最新台账已在 2026-12-29 夜54 将目标转为“挂起”，并撤回 R15 的改权重收益项。本报告是复盘，不代表重新启动实验。

### 总结论

1. **当前证据不能建立有效的端到端 split-verify 加速，也不能证明 trunk-only 的任务级数值正确性。** 最直接的阻塞是三项相互独立的问题：语义退化、真实 cross-engine 调度未实现、verify/decode 成本与接受率模型口径不一致。
2. **这支持“当前 228V 同 token 串行 split-verify 不应继续作为主路线”的结论，但不支持“所有 NPU+GPU 异构方案在任何负载下都不可行”。** 独立请求、较小模型、异步后台任务和通道 B 能效卸载仍应单独评估。
3. **更优近期路线是：先建立 stock Vulkan 全量 GPU base 的真实连续批处理基线并优化 GPU 内核；NPU 用于独立请求或更适配的模型。** 只有先证明目标分布语义、真实 hidden/KV/state handoff、跨请求重叠和端到端收益，才值得重新考虑复杂 split-verify。
4. **通道 B 必须独立立项测量。** 原方案 §16.2 的“能效/占用卸载”不依赖 draft，但目前没有墙插功率、J/token、稳态热和 DVFS 实测，不能用 split-verify 的 S 来间接判定它。

---

## 1. 严重问题：语义与架构

### P0-1：trunk-only 不是完整模型，输出 MATCH 不等于任务级正确

**源码证实**：`make_trunk_view.py` 明确写明视图“intentionally NOT a complete model”。当前 overlay 的缺失权重分支会将多个模块退化为近似或空实现：

- HC 缺权重时走 identity/均值折叠： [qwen4exp.cpp L364-L387](<D:/MyWork/WangCai/patches/overlay/src/models/qwen4exp.cpp#L364-L387>)。
- QSA indexer 权重缺失时回退 dense attention，且 full-attention K/V 可能被零占位： [qwen4exp.cpp L1216-L1259](<D:/MyWork/WangCai/patches/overlay/src/models/qwen4exp.cpp#L1216-L1259>)。
- GDN 的 beta/alpha/gate 和 conv 路径在 trunk-only 语义下被近似或跳过： [qwen4exp.cpp L1360-L1467](<D:/MyWork/WangCai/patches/overlay/src/models/qwen4exp.cpp#L1360-L1467>)。
- MoE 缺少 routed experts 时只保留 shared expert： [qwen4exp.cpp L1543-L1598](<D:/MyWork/WangCai/patches/overlay/src/models/qwen4exp.cpp#L1543-L1598>)。
- PLE 缺权重时直接 identity： [qwen4exp.cpp L1794-L1802](<D:/MyWork/WangCai/patches/overlay/src/models/qwen4exp.cpp#L1794-L1802>)。
- `WANGCAI_TRUNK_NO_HEAD` 还显式跳过 output projection 并零填充 logits，只能用于计时，不能用于语义验证： [qwen4exp.cpp L603-L611](<D:/MyWork/WangCai/patches/overlay/src/models/qwen4exp.cpp#L603-L611>)。
- 视图生成工具的说明也直接排除“可像完整模型加载”： [make_trunk_view.py L15-L18](<D:/MyWork/WangCai/tools/make_trunk_view.py#L15-L18>)。

**文档已承认的边界**：B 设计文档自己写明只有 B0 输入和 B3 logits 被标为等价，B1/B2 中间状态不等价： [B 设计文档 L84-L99](<D:/MyWork/WangCai/docs/证据_B设计文档_HC矛盾与handoff边界_2026-12-28.md#L84-L99>)。后续 phase-2 复盘也明确写“任意 prompt 输出 3、三设备 MATCH 只证明设备间一致，不证明数值正确”： [phase-2 复盘 L36-L42](<D:/MyWork/WangCai/docs/复盘_2026-12-29_phase2结论复核与推进计划.md#L36-L42>)。

**影响**：

- 任意 prompt 输出同一个 `3`、三设备输出序列 MATCH，只能证明同一退化图在不同设备上的一致性，不能证明 full model 的输出、logits、KV/state 或任务质量正确。
- T1'“决策翻转率”仍是待测量指标，不是已经证明的等价性保证。
- 把近似 trunk logits 当作 speculative verifier 的目标分布 p，会失去标准 rejection sampling 的分布保证；仅保留“相对序”或“最终采样仍在 GPU”的启发式，不足以证明等价性。

**必须补的证据**：同 prompt、真实全量模型参照下的输出/logits/KL/PPL 对拍；覆盖对话、代码和检索复述等真实 workload；若使用近似 verifier，还需单独测量接受/拒绝决策的翻转率及置信区间。不得把退化图的设备一致性写入“数值正确性通过”。

### P0-2：G3 并未证明“三件同轮集成可用”，真实 split 调度不存在

**源码/文档证实**：

- R5 自己在协议预判中写明“真实 hidden 交换循环未实现”： [R5 L45-L48](<D:/MyWork/WangCai/docs/证据_R5端到端实测_2026-12-29.md#L45-L48>)。
- R5 的 G3 说明又写三臂是独立进程、串行测量，并发驻留未测、同驻不安全： [R5 L121-L126](<D:/MyWork/WangCai/docs/证据_R5端到端实测_2026-12-29.md#L121-L126>)。
- R13 读码结论是单流 draft -> verify -> draft 同步串行，且 stock Vulkan 构建与 OV 构建各自单后端，同进程混合后端需要额外构建；dflash2 还有至少 6 个缺失算子/翻译面： [R13 L37-L48](<D:/MyWork/WangCai/docs/证据_R13_反向split前置_2026-12-29.md#L37-L48>)。
- 当前仓库中看到的 `WANGCAI_TRUNK_NO_HEAD` 等是单图计时探针，不是 GPU base 与 NPU verify 的逐层 hidden/KV/state 交换调度器。

**影响**：R5 的 G3 应标为“未通过/未验证”，不能标为“三件同轮实测齐备”并用于架构完整性通过。`v = v_n + v_g + h` 所描述的 GPU 专家腿、NPU trunk 和 hop 并发关系，仍是分析假设，不是已运行的端到端 split-verify。

**必须补的证据**：先明确执行拓扑（逐层 split、整图 split、还是独立进程），再实现或证明不存在的调度与状态传送；同时测同驻内存、跨进程同步、跨请求重叠和故障回退。若不能实现，应直接保留“当前架构不可行”而不是用独立进程计时冒充端到端验证。

### P0-3：接受/拒绝语义没有分布等价证明

**源码证实**：

- 标准 rejection sampling 的注释和实现要求目标分布 p 与真实 draft 分布 q；接受概率 `min(1,p/q)`、拒绝后的 residual 才能保持目标分布： [sampling.cpp L733-L836](<D:/MyWork/WangCai/src/llama/common/sampling.cpp#L733-L836>)。
- server 在 temp=0 走 sample-and-match，temp>0 才可能使用 rejection： [server-context.cpp L565-L568](<D:/MyWork/WangCai/src/llama/tools/server/server-context.cpp#L565-L568>)。
- server 的统计口径是 `draft_ratio=accepted/generated`，`mean_acc_len=1+accepted/n_draft_verif_steps`，并保留 per-position acceptance： [server-context.cpp L780-L800](<D:/MyWork/WangCai/src/llama/tools/server/server-context.cpp#L780-L800>)。

**影响**：

- 若 verifier 的 p 来自 approximate trunk logits，标准理论不能保证其输出分布等同于全量 GPU base；temp=0 的 greedy match 也不能扩展为所有 prompt/temp 的等价保证。
- B 设计“trunk logits 只用于相对序、不进入最终采样”是未证实的启发式，不是分布等价证明；真实 split handoff 也未闭环。

**必须补的证据**：明确最终采样由哪个完整模型产生；若使用 rejection，必须提供真实 p/q 或证明近似误差在预注册阈值内；否则只能将 scheme 视为启发式，并做任务级输出分布/质量评估。

---

## 2. 严重问题：成本模型与测量口径

### P0-4：prefill/decode 口径错配，现有 v_n、T_base、v_g 和 h 不能直接作为 verify 周期真实成本

**源码/脚本证实**：

- R5 的 bucket 使用短 prompt、`cache_prompt=false`、`n_predict=1`，测量的是短 prompt prefill，不是 speculative verify 的 draft batch/state/KV 工作负载： [h5c_r5_ep_vk.py L53-L82](<C:/Users/jianz/h5c_r5_ep_vk.py#L53-L82>)。
- R4 的协议同样使用 `n_predict=1` 和 prefill chunk raw infer： [R4 L56-L65](<D:/MyWork/WangCai/docs/证据_R4预注册收益门_2026-12-29.md#L56-L65>)。
- R5 的 base JSON 中所有 `n_predict=1` 记录的 `predicted_ms` 都是 `0.001`，无法从该接口取得单步 decode 时间： [h5c_r5_ep_vk_base.json](<C:/Users/jianz/h5c_r5_ep_vk_base.json#L1-L50>)。
- `h5c_r5_hop.py` 只分别编译并计时 NPU/GPU/CPU 的 tiny multiply 模型，没有测量跨引擎 shared buffer、submit/sync/copy 或真实 hidden handoff： [h5c_r5_hop.py L13-L29](<C:/Users/jianz/h5c_r5_hop.py#L13-L29>)。

**影响**：

- R5 的 `v_n(M)` 和 `T_base(M)` 是 prefill/chunk 成本，不是 decode verify 批次成本；`v_g` 的上界 `T_base(M)` 也不是真实专家腿实测。
- `v_g` 下界是按 DRAM read 101.69 GB/s 做的分析地板，不是专家 leg 的实测；R5 自己在勘误中也称“真实 v_g 必高于纯读地板”： [R5 L154-L164](<D:/MyWork/WangCai/docs/证据_R5端到端实测_2026-12-29.md#L154-L164>)。
- `h≈0.40 ms` 不能支持“hop 不是问题”的结论；它没有覆盖真实跨引擎状态传输、同步和提交路径。
- `t_b` 先用预注册的 57.0 ms，又用同轮 tg128 的 50.3 ms cross-check，但 `n_predict=1` 没有有效 decode timing，两种口径没有统一。

**影响判定**：现有 S 只能称为“在指定假设下的模型计算”，不能称为“S 真值”或稳定的门判依据。不过，即使沿用文档中的 NPU verify 单 pass 计时，且真实集成未实现，也足以支持“当前方案尚未建立有效加速”，而不必依赖某个精确 S 数值。

### P0-5：接受率模型与 server 统计不一致，c 也不是独立实测参数

**数值核对**：

- 在同一 `k=3`、单一常数 a 的独立同分布几何假设下，R5 的 `a=0.34225` 与 `mean_len=2.02` 不能同时成立：几何公式 `E=(1-a^(k+1))/(1-a)` 得约 1.4995，而日志口径 mean_len 为 2.02。
- 同样地，R4 的 `a=0.507` 与 `mean_len=2.52` 在该假设下也不一致；`k=3` 时几何公式得约 1.8944，而日志口径为 2.52。
- 仅用于展示敏感性：R4 的 `v=70.8/57`、`c=0.272`、`k=3` 时，几何公式得 `S≈0.9204`；若直接用日志 mean_len 2.52代替期望产出长度，得 `S≈1.2244`。这**不证明方案过门**，但证明当前 S 对接受率模型极敏感，不能当作稳定真值。
- `c=0.272` 来自把一次 DFlash2 的端到端速度比在 `v=1` 假设下反解，而不是直接测量 draft cost；R13 另估 D_gpu 约 6–10 ms，但也没有形成统一的直接测量口径。

**必须补的证据**：按每次 verify 记录实际 draft 数量、accept count、输出 token 数和 per-position acceptance；按 workload 分档预注册 a/c，不再用单一常数 a 的独立同分布假设代替实测产出长度。

### P0-6：G1 的 `v_norm<1` 不能作为严格的止损必要条件

**源码/文档证实**：R4/R5 将 G1 定义为“存在候选 k 使 `v(k+1)/t_b<1`”，并规定任一门不过即止损： [R4 L47-L54](<D:/MyWork/WangCai/docs/证据_R4预注册收益门_2026-12-29.md#L47-L54>)、[R5 L38-L43](<D:/MyWork/WangCai/docs/证据_R5端到端实测_2026-12-29.md#L38-L43>)。

**代数反例**：若 `a=0.9`、`k=3`、`c=0.05`、`v=1.2`，则期望产出为 `(1-0.9^4)/(1-0.9)=3.439`，`S=3.439/(3*0.05+1.2)=2.5474`，此时 `G1=False` 而 `G2=True`。R5 自己的压力测试也出现 `v_norm=1.09649`、`S=1.10121` 的 G1 不过/G2 过情形： [R5 L180-L181](<D:/MyWork/WangCai/docs/证据_R5端到端实测_2026-12-29.md#L180-L181>)。

**影响**：`v_norm<1` 至多是保守筛检条件，不是速度加速的必要条件；不能只因 G1 不过就把方案作为严格证明止损。最终判定应联合使用端到端 S、语义正确性和集成可行性，并保留 G1 作为附加保守指标。

### P1-6：原始产物与文档统计存在可复现性缺口

**已核对**：

- [h5c_r5_ep_vk_base.json](<C:/Users/jianz/h5c_r5_ep_vk_base.json#L109-L251>) 中每 M 只有 3 条 bucket 记录，M=3 还有 8061.194 ms 的异常值；R5 文档却写“2 批合并，各 8/7/8 次”和 M=2/3/4 中位 79.3/81.8/103.0 ms。当前保留 JSON 不能复现这组统计。
- R5 文档列出的 `h5c_r5_ep_base_vk_srv.log`、`h5c_r5_ep_draft_vk_srv.log`、`h5c_r5_ep_npu_srv.log` 在当前 `C:\Users\jianz` 精确前缀清单中不存在；R13 的 srv 日志同样不存在。只有部分 JSON/脚本可访问。这不代表文件已删除，但必须标为“未在当前路径复现”，不能仅凭文档断言。
- JSON 中 `draft_n=187`、`draft_n_accepted=64` 可支持接受率 0.34225；但 mean_len、per-position acceptance 和 bind-reuse 统计主要依赖缺失的 server 日志，需补原始日志或归档路径。
- R15 的 `vk_perf_cli2.err`、`vk_util_cli.csv` 和四份 env 日志存在；env A/B 的 20.20/16.95/17.49/16.86 t/s 可直接对应原始文件。不过 R15 的 per-node 分项汇总没有在本次复算中完整重做，不能把每个占比都标为本次独立验证。

**处理建议**：把所有原始日志、JSON、脚本、运行 ID、源码/DLL 哈希和缓存目录打包归档；无法找到的指标明确标“未复现”，不再使用“S 真值”“全部实测齐备”等过强措辞。

---

## 3. 工程风险：缓存、构建与内存

### P1-7：graph_key 仍有潜在碰撞面

**源码证实**：默认 `graph_key` 主要包含节点数、叶子数、首尾节点名和 chunk；`input_srcs` 只有显式开启 full key 或 `include_inputs` 时才填充： [utils.h L25-L92](<D:/MyWork/WangCai/patches/overlay/ggml/src/ggml-openvino/utils.h#L25-L92>)。动态路径和静态路径都使用该短 key： [utils.cpp L1294](<D:/MyWork/WangCai/patches/overlay/ggml/src/ggml-openvino/utils.cpp#L1294>)、[utils.cpp L2062-L2070](<D:/MyWork/WangCai/patches/overlay/ggml/src/ggml-openvino/utils.cpp#L2062-L2070>)。

R4 的 chunk 字段修复了已知的 prefill chunk 碰撞，但不能证明其他“同短指纹不同内部图”不会碰撞。`compiled_graph_key` 较完整，但主要用于共享/磁盘缓存，不等于所有内存 decoder cache 都已加固： [utils.cpp L320-L394](<D:/MyWork/WangCai/patches/overlay/ggml/src/ggml-openvino/utils.cpp#L320-L394>)。

**判定**：潜在风险，不是本次可断言的当前测量失效原因。应做 targeted test：构造两个短指纹相同而内部 op/shape 不同的图，验证缓存不会误命中；正确性关键路径应使用完整结构指纹或显式禁用缓存。

### P1-8：二进制构建 provenance 未闭环

本次核对了 overlay 与部署树的关键源文件哈希，例如 `utils.cpp` 和 `qwen4exp.cpp` 两侧一致；DLL 的时间戳也晚于对应源文件。但这只能说明当前源文件和部署树一致、时间顺序相容，**不能证明当前 DLL 由这些源码完整重建**，也不能排除其他未记录的源码/配置差异。

**必须补的证据**：每次实验记录 base commit、overlay manifest、构建命令、配置参数、源文件集合哈希、DLL 哈希和独立缓存目录；必要时在干净工作区重建并与部署二进制比对。

### P1-9：并发驻留与混合构建可行性未测

R5 自己记录 NPU 驻留后物理内存余约 9.3 GB，Vulkan 全量 base 需约 13.4 GB，31.6 GB UMA 下同驻不安全，且没有做并发驻留测试： [R5 L121-L126](<D:/MyWork/WangCai/docs/证据_R5端到端实测_2026-12-29.md#L121-L126>)。R13 也明确两套二进制各自单后端，混合作需要混合构建： [R13 L42-L48](<D:/MyWork/WangCai/docs/证据_R13_反向split前置_2026-12-29.md#L42-L48>)。

**判定**：不直接断言“一定 OOM”或“一定不可行”，而是标为未验证的架构阻塞。需要同时加载两边、记录 RSS/MemAvailable、编译峰值、文件背页和 NPU 缓存占用，并测连续请求/并发 slot。

---

## 4. 性能证据的正确边界

### P1-10：R15 支持“不是简单 DRAM 墙”，但不支持直接把短 prefill 换算成连续批处理吞吐

- R15 的原始 profiling、GPU 利用率和 env 日志存在，且默认 Vulkan 配置优于三个 env 关联项；这支持“当前 GPU bottleneck 在内核/反量化/MoE/HC，而不是简单 DRAM 或 CPU 空档”的方向： [R15 L10-L20](<D:/MyWork/WangCai/docs/证据_R15_GPU带宽利用率归因_2026-12-29.md#L10-L20>)、[R15 L88-L97](<D:/MyWork/WangCai/docs/证据_R15_GPU带宽利用率归因_2026-12-29.md#L88-L97>)。
- R15 的 C“批量化 1.95x”来自短 prompt M=4 prefill 的 `T_base(4)=103 ms` 换算，不能直接等同于 server 连续批处理吞吐；A/B 量化收益是未执行估算，必须过 KL/PPL。
- 最新台账夜54 已明确“改权重＝换尺子”，R15 的 A/B 收益撤出，不计入本项目收益；C 多请求批处理和 D Vulkan IQ/MoE 内核仍只是未开工项： [台账夜54](<D:/MyWork/WangCai/docs/台账_228V靶机施工_2026-12-26.md#L149-L150>)。

**建议**：先测真实 server `-np 2/4` 的连续批处理、TTFT、每请求延迟、内存和功率；再做单 kernel 微基准，不要直接采用 R15 的估算收益。

### P1-11：R13 不支持“NPU draft 已验证可行”，也不支持把 stop 扩大到所有异构方案

R13 的 `-devd none` 臂是把 draft 放到 CPU 后端，不是 OV NPU。文档将其解读为“stock 构建的跨后端 draft 机制能运行”和 GPU/CPU draft 成本差异的估计，但相应 srv 日志未在当前路径保留，因此这只是文档结论；无论如何它不能证明 NPU draft。单流同步串行、缺失算子和缺混合构建是当前反向 split 不立项的读码/文档依据： [R13 L55-L75](<D:/MyWork/WangCai/docs/证据_R13_反向split前置_2026-12-29.md#L55-L75>)。

但原方案 §16.2 另有“通道 B：能效/占用卸载”，不依赖 draft： [整体方案 L701-L716](<D:/MyWork/WangCai/docs/LunarLake_IntelUltra_Qwen4_NPU_GPU_整体调研评估方案.md#L701-L716>)。因此不能把“same-token split-verify 止损”扩展成“所有 NPU+GPU 用法不可行”。

---

## 5. 文档与证据治理问题

### P1-12：README/CHANGELOG 与后续复盘叙述不一致

- README 仍保留“战役中、decode 未出 token、收益门未开”等旧叙述： [README L360-L368](<D:/MyWork/WangCai/README.md#L360-L368>)、[README L430-L432](<D:/MyWork/WangCai/README.md#L430-L432>)。
- 后续总计划和 phase-2 文档已经记录 decode 出 token、V1输出级 MATCH，但同时纠正了“数值正确”和 V3 门输入的问题： [总计划 L125-L127](<D:/MyWork/WangCai/docs/目标_NPU加GPU_总计划_2026-12-29.md#L125-L127>)、[phase-2 L7-L19](<D:/MyWork/WangCai/docs/复盘_2026-12-29_phase2结论复核与推进计划.md#L7-L19>)。
- CHANGELOG 顶部仍有较早的战役叙述，需与后续条目形成统一时间线，避免阅读者把“decode 已出 token”和“decode 从未出 token”同时当作当前事实。

**处理建议**：更新 README/CHANGELOG/status 的当前状态，逐条标注“工程里程碑/设备一致性/任务正确性/性能门”四类证据，不要混用。

---

## 6. 更优路线与优先级

### P0 先做：证据修复和真实基线

1. **冻结过强结论**：把 R5 的“S 真值”改为“模型计算/未复现汇总”；G3 改为未通过；删除或限定“数值正确”“hop 不是问题”“三件同轮集成齐备”等表述。
2. **归档原始证据**：R4/R5/R13 的 server 日志、JSON、脚本、运行 ID、构建指纹和缓存目录；缺失项明确标 `未复现`。
3. **建立完整模型参照**：stock Vulkan 全量 base 与独立 CPU/HF 参照，同 prompt、temp=0/>0、固定 seed，记录真实输出、logits/KL/PPL 和任务质量。
4. **若仍想评估 split-verify**：先定义语义 contract 和真实调度拓扑，再实现 hidden/KV/state handoff；不要在没有真实 handoff 的情况下继续用独立进程计时称“端到端”。

### P1 首选性能路线：GPU base + 连续批处理 + 内核优化

1. 用 stock Vulkan 全量 GPU base 建立生产配置的连续批处理基线：`-np 2/4`、真实 prompt 集、TTFT/每请求延迟/有效 t/s/内存/功率，交错 A/B 并报中位数与极差。
2. 针对 R15 已定位的 MoE `mul_mat_id`、IQ 反量化和 HC 短 K 内核做单 kernel 微基准；先验证优化点，再评估端到端收益。env 开关当前没有简单赢面。
3. NPU 用于独立请求、较小/更适配模型或异步后台任务；反向 draft on NPU 当前不立项。跨请求 overlap 若继续研究，应先用 CPU 第二引擎验证通用调度收益，不应默认归因给 NPU。
4. 通道 B 单独立项：墙插功率计为主口径，记录稳态 W、J/token、热/DVFS 曲线和 NPU 常驻对 iGPU 的影响；只有实测正收益才纳入方案。

### P2 重新考虑 split-verify 的必要条件

只有同时满足以下条件才值得恢复复杂 split-verify：

- 完整目标分布/输出语义通过独立参照，近似 verifier 的接受/拒绝误差在预注册阈值内；
- 真实 hidden/KV/state handoff、跨进程同步、同驻内存和跨请求重叠均已实现并测量；
- 端到端 verify 使用真实 draft batch，S 不仅在乐观模型中成立，而且在多次运行中稳定高于基线；
- 任务质量不低于优化后的 GPU base，且有明确的自动降档和故障回退。

---

## 7. 建议的近期判定

- **当前 split-verify 通道 A**：保持“未建立有效端到端加速/不建议继续作为主路线”的判定，但不要写成为所有 NPU+GPU 方案的通用不可能性证明。
- **GPU base**：优先作为当前最可靠的性能和正确性参照，优先做连续批处理和内核优化。
- **NPU**：保留独立请求/适配模型/能效卸载的探索价值，但需单独实测，不借 split-verify 的 S 间接证明。
- **本次审查**：未运行新硬件 benchmark，未修改代码，未提交或 push；报告仅用于决策和证据整理。
