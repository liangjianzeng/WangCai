# WangCai 2.0 — Intel Ultra（32GB）NPU+iGPU 融合推理 + Qwen4-35B-A3B GSQ-RCO IQ3_XXS 整体调研评估方案

## 1. 文档定位

- **评估对象**：Intel Ultra **桌面级 NPU+iGPU 平台**，覆盖 **Lunar Lake（Series 2）与 Panther Lake（Series 3）两代**，32GB 统一内存口径。
- **方案定名（2026-12-26）**：新方案定名 **WangCai 2.0**。原项目＝[liangjianzeng/WangCai](https://github.com/liangjianzeng/WangCai)（端侧 NPU 低功耗推理／端侧轻量化 AI 助手"汪柴"）；本地 `E:\DTXY\WangCai` 即该仓库（git origin：`ssh://git@ssh.github.com:443/liangjianzeng/WangCai.git`，已核一致）。2.0 在原项目上升级开发，原项目仅作为实施基础。
- **图族（2026-12-26）**：概述图 `docs/NPU_iGPU互补方案_架构原理图.svg`＋详述图族 `docs/NPU_iGPU详述1_两极痛点优势证据.svg`、`docs/NPU_iGPU详述2_逐张量后端覆盖.svg`、`docs/NPU_iGPU详述3_双上下文数据流与内存.svg`、`docs/NPU_iGPU详述4_阶梯放行门与验收.svg`。概述图为概述、详述图为详述（互不冲突、数字同源）；概述图含"概述→详述图族"横幅；每图头带含一行仓库地址与简述（每图仅一次）。
- **评审整改（2026-12-26）**：全文评审人视角评审完成，记录在 [评审_WangCai2.0_2026-12-26.md](<E:\DTXY\WangCai\docs\评审_WangCai2.0_2026-12-26.md>)（H1–H4／M1–M6／L1–L3 共 13 项，**全部闭环**）。整改落点：§4.5（hop per-block 口径）、§6.2（③保真度门）、§6.5（profile 与显式降档）、§7.4（最坏情况内存预算 go/no-go）、§8 P0/P2/P3（门补全）、§9（验收规程）、§10（条件 4 强化）、§12（第 2/3 项钉死）、**§16（总评对照／收益模型／关键路径／golden combo／能效协议）**。
- **目标区间（下限 → 最优）**：
  - **下限靶机（floor）**：Ultra 5 228V、32GB LPDDR5X-8533、Arc 130V iGPU、1TB NVMe。228V **只是下限**——保证 GPU-only 地板能跑，**不是方案的瞄准点**。
  - **最优靶机（aim）**：Lunar Lake 旗舰 **Ultra 9 288V**（NPU 4 / Arc 140V）与 Panther Lake 旗舰 **Core Ultra X9 388H**（NPU 5 / Arc B390 12×Xe3），桌面/桌面级形态、NPU+iGPU 满配。方案瞄准这一端的"预期最优组合"（§2.1.2 L3）。
- **硬件区间 ↔ 能力阶梯同构**：228V 地板 ↔ L0 GPU-only；旗舰满配 ↔ L3 最优组合。**下限保底线，最优是目标**；两者都用靶机实测放行，不靠外推。
- **靶模型**：Qwen4-35B-A3B。
- **指定文件来源**：[ISTA-DASLab Qwen4-35B-A3B-GSQ-RCO-GGUF](https://www.modelscope.cn/models/ISTA-DASLab/Qwen4-35B-A3B-GSQ-RCO-GGUF/files)。
- **指定量化**：**GSQ-RCO IQ3_XXS**，即 `Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf` 及其配套 n-gram shard；以 ModelScope 文件列表为准。
- **文档性质**：调研评估与实施计划，不是已经完成的实现。
- **核心边界**：没有在靶机（228V 下限 / 288V·388H 旗舰）上产生性能数据；本方案只使用 Intel NPU/iGPU 的真机探针，不引用其他平台的硬件参数。

> **目标范围修订（2026-12-26）**：靶机从"单指 Ultra 5 228V"调整为**一个硬件区间**——**下限 228V（floor，保 GPU-only 地板）→ 最优 Lunar Lake 旗舰 288V / Panther Lake 旗舰 388H（aim，桌面级 NPU+iGPU 满配）**。228V 不再是锚点。**iGPU 在 LL（8×Xe2）与 PTL（12×Xe3 / ≈RTX 4050 级）上都不弱于 NPU，是强通用基线**；NPU 的定位是**算力融合与补足**——与 iGPU 融合、补足 GPU-only 缺的稠密高效运力与能效/占用缺口，而非"补弱 GPU"（§4.1）。硬件区间与 §2.1.2 能力阶梯同构：228V↔L0，旗舰↔L3。Lunar Lake / Panther Lake 旗舰均为移动端 BGA SoC，"桌面"指其桌面/桌面级整机形态，具体机型以 P0 枚举为准。

## 2. 一页结论

### 2.0 后端可行性判决（先回答“OpenVINO 还是 Vulkan”）

| 路线 | 判决 | 原因 |
|---|---|---|
| 纯 NPU / OpenVINO 全模型 | **不推荐、当前不可直接加载** | 目标 IQ3_XXS 文件含混合 IQ/Q/K 类型，当前 OpenVINO 不支持 IQ 提取；NPU 静态 KV/state 约束也多 |
| 单一 OpenVINO NPU+GPU 异构图 | **入口当前被拒；引擎微补丁可解锁，降为探针臂** | `ov_enumerate_devices` 过滤 HETERO 虚拟设备 + `resolve_openvino_device_name` 要求枚举表成员（§13.5）；hetero 插件 DLL 两版均在 |
| **Vulkan GPU-only** | **已有参考基线，不作为新增开发任务** | llama.cpp 已支持；仅作为混合 U 对照，不重复实现 |
| **Vulkan GPU base + OpenVINO NPU verify** | **有条件可行的创新路线** | NPU 只跑转换为 OpenVINO 支持精度的 trunk verify 子图；GPU 保留原 IQ 文件；任意门失败回退 GPU-only |

**不是“全模型 OpenVINO”，也不是“全模型 Vulkan + 一张异构图”**。推荐的实现是双视图、双上下文、verify-only：GPU 原文件视图 + NPU trunk 转换视图。

**取向修订（2026-12-26）**：Lunar Lake NPU 4 是 48 TOPS（上一代 NPU 3 仅 13 TOPS），是本机唯一大幅变强的 AI 算力——**NPU 强正是押这套混合路线的理由**。但三大痛点（MoE/长 KV/内存）卡在软件栈不在算力，故方案按"**预期的最优组合 + 兑现阶梯**"组织：瞄准 L3（NPU 承 trunk+融合 MoE），用靶机实测逐级向上爬（L1→L2→L3），GPU-only 是地板不是目标。**详见 §2.1.2。**

### 2.1 先纠正路线

**不复用早先的“三 U 混合架构”（NPU prefill + GPU decode + CPU 兜底）作为默认方案。** 本仓已有记录：该路线已于 2026-11-24 按预注册 gate 判死收线，见 [NPU新线方案_2026-12-21.md](<E:\DTXY\TongYi-Lite\docs\NPU新线方案_2026-12-21.md#L17-L42>)。

应借鉴的是本仓当前的 **GPU+NPU split-verify** 形态：

```text
GPU base context（Vulkan）
  原始 IQ3_XXS 文件 / base decode / zero NPU hop
       │
       └─ draft（仅在目标文件与本地引擎支持 MTP/draft 时）
            ↓
       verify batch
            ├─ NPU verify context（OpenVINO/NPUW）：转换后的 trunk 行桶化 GEMM
            └─ GPU verify context（Vulkan）：原始 IQ 专家 batched GEMM
            ↓
       CPU：sampler / accept 账务 / k=0 保底控制器
```

- **base decode 全路径回 GPU，零 hop**。
- **NPU 只承 verify trunk**，不默认承担 base decode。
- **GPU 承专家腿和 draft**。
- **CPU 只做编排、采样、accept 对账和回退**。
- 若 NPU↔GPU hop 成本不过，NPU verify 整条关闭，保留 GPU-only。

### 2.1.1 混合 U 的交付目标

本方案的主交付物不是 GPU-only，而是**混合 U 的 verify-only 协作调度器与性能优化**：

- **调度对象**：base、draft、verify、expert、KV/state。
- **开启条件**：实际 verify 行数 M≥2、NPU 全图覆盖、数值对拍、hop/KV 成本和内存门全部通过。
- **默认关闭条件**：M=1 的 NPU verify 不默认开启；接受率过低、S<1 或任意设备/数值失败时关闭。
- **优化方向**：实际 draft 行桶对齐、跨 token/批的异步重叠、共享 host KV/state、专家驻留、编译缓存复用。
- **性能判据**：有效 t/s、base t/s、S、接受率、NPU/GPU 利用率、hop 成本、KV/state 成本和内存峰值。**S 与接受率的门线由 §16.2 收益模型回填**（P2 产出 v(M) 成本曲线与实测接受率后预注册，不预设）。
- **目标口径**：在目标 Intel Ultra 主机上同机同模型预注册门线；不外推其他平台的性能数字或 hop 成本。

### 2.1.2 预期的最优组合与兑现阶梯（2026-12-26 按"强 NPU"取向修订）

**为什么押 NPU——定位是算力融合与补足，不是补弱 GPU**：Lunar Lake 的 NPU 4 是 **48 TOPS**、上一代 Arrow Lake NPU 3 仅 **13 TOPS**（≈3.7×），Panther Lake 进一步到 NPU 5；但 iGPU 在 LL/PTL 上**都不弱于 NPU**（8×Xe2 / 12×Xe3），是强通用基线。故押 NPU 的理由**不是 iGPU 弱**，而是 **NPU 能把稠密 trunk 的高效运力与 iGPU 融合、补足 GPU-only 的能效与占用缺口**：NPU 若弱到不值得融合，这套双上下文 + verify 的复杂度不值得一搞；**正因为 NPU 值得融合补足，才值得押**。方案取向据此从"把 NPU 关进最小屋子"修订为"**让 NPU 与 iGPU 融合分工、NPU 承可兑现的稠密干，软件栈兑现到哪一级，方案就上到那一级**"。

**但必须钉死一个区分**：三大痛点（MoE 不友好、长 KV 爆炸、内存墙）**没有一个是 48 TOPS 能直接解决的**——它们卡在软件栈/集成，不在算力：

- MoE 卡在**图构造**（`MUL_MAT_ID` 派发、>8 平面求和、NPUW 对 `MOECompressed` 的 lowering 覆盖，§13.4）；
- 长 KV 卡在**静态形状集成**（全 ctx 烤图、KV 无状态每步搬，§4.4）；
- 内存墙卡在 **32GB UMA 共享 + NPUW 编译缓存峰值**（§7）。

马力再大，档位挂不上、油箱加不进，车照样跑不动。**押 NPU 押的不是马力，是"ggml-openvino + OpenVINO NPUW 这套软件栈能否把马力挂上档"。** 这也是本方案全部 P2/P3 门真正在测的东西。

**预期的最优组合**（软件栈兑现到最好时的目标形态，也是本方案的瞄准点）：

- **NPU（48 TOPS）**：承稠密 trunk 的 **base + verify**（attention / GDN-SSM / shared expert / HC / QSA indexer）；并在 **Path B 可 lowering 时连融合 MoE 一起承**（§13.4 路径 B 成立）。
- **GPU（Vulkan iGPU）**：只承 NPU lower 不动的部分——长 KV/attention 管理、路由专家（Path B 不成时）、全模型兜底。
- **CPU**：编排、采样、accept 账务、k=0 保底。

**兑现阶梯**（每一级都用靶机实测换，不靠预设；向上爬到哪级由软件栈决定，GPU-only 是地板不是目标）：

| 级别 | 形态 | NPU 责任 | 升级条件（靶机实测门） |
|---|---|---|---|
| L0 | GPU-only（既有基线，不新开发） | 无 | 永远保底 |
| L1 | GPU base + NPU verify trunk | 仅 verify 稠密 trunk | NPU trunk 过 op/shape/数值/状态/KV 成本门 |
| L2 | NPU trunk base + GPU experts | base + verify 稠密 trunk | L1 通过 **且** NPU↔GPU hop 成本过预算 |
| **L3（最优）** | NPU trunk + 融合 MoE，GPU 兜底 | trunk + 融合 MoE | OV 2026.5.1 NPUW 能 lower `MOECompressed` **且** 数值对拍过 |

**前提（P0 第一项）——硬件区间与 SKU 满配**：**228V 只是下限靶机**（Series 2 低配 SKU），"系列 48 TOPS"不等于"这颗 228V 满血"；但 228V 也**不是瞄准点**。**方案瞄准 Lunar Lake 旗舰 288V 与 Panther Lake 旗舰 388H 的满配 NPU+iGPU**。每一档靶机实际 carry 的配置（NPU TOPS / 枚举名 / 驱动 / iGPU Xe 架构与核数）**必须真机枚举确认**，不得跨 SKU、跨代套数字（268V≠228V，388H≠288V，NPU 5≠NPU 4）。这是 P0 admission 的第一项，也是整条阶梯的地基。

### 2.2 量化与内存口径

- **IQ3_XXS 是质量底线**：不选 IQ2_XXS/IQ2_S 整文件作为备选。
- **IQ3_S 只能作为更高质量备选**，不是默认降级项。
- IQ3_XXS 是文件品牌，不代表每个张量都是统一 IQ3_XXS：该文件还含 IQ1_M/IQ2/IQ3/IQ4/Q4_K/Q5_K/Q6_K/Q8_0 等混合类型，必须做**逐张量后端覆盖检查**。
- **32GB Unified Memory 按用户实测口径视为足够**；不再把“32GB 放不下”作为硬判定。
- 内存工作重点是：避免完整权重重复、控制 NPUW 编译峰值、记录真实 RSS/MemAvailable，而不是预设容量不足。
- n-gram/PLE 按 NVMe mmap + 热页缓存放置，不把整份 n-gram 当成常驻 RAM。

## 3. 为什么是当前 GPU+NPU 路线

本仓当前文档的形态演变是：

| 阶段 | 形态 | 判决 |
|---|---|---|
| 早期三 U | NPU prefill + GPU decode + CPU 兜底 | 已判死收线，不复用 |
| 当前主案候选 | NPU trunk base+verify + GPU 专家腿 + CPU 编排 | 只在 hop 成本通过时评估，不是默认先决 |
| 当前存活形态 | **GPU base 全路径零 hop + NPU verify trunk 行桶化 + GPU 专家腿 + CPU 编排** | 当前 split-verify 路线 |

证据见 [GPU+NPU方案_理论与设计_20261224.md](<E:\DTXY\TongYi-Lite\docs\GPU+NPU方案_理论与设计_20261224.md#L80-L139>) 和 [M0-降档①集成设计_20261224.md](<E:\DTXY\TongYi-Lite\docs\M0-降档①集成设计_20261224.md#L22-L54>)。

**本方案只针对 Intel NPU/iGPU**，借鉴“座位分工 + 零 hop base + 行桶化 verify + 独立参照验收”的设计思想，不复制其他平台的硬件参数。

## 4. 平台与后端边界

### 4.1 靶机跨 Lunar Lake / Panther Lake 两代，不能共用一份硬件先验

- **目标是一个硬件区间，不是一颗 SKU**：下限 228V（Series 2 低配），最优 288V（LL 旗舰）/ 388H（PTL 旗舰）。每个 SKU 都要单独记录：NPU 枚举名称/代码、OpenVINO 版本、Intel NPU 驱动、Vulkan iGPU（Xe 架构 / 核数）、UMA 内存、整机形态（桌面 / mini-PC / AIO）。
- **NPU 强是押注理由，但"强"的程度逐代不同**：Lunar Lake NPU 4 = 48 TOPS（上代 Arrow Lake NPU 3 仅 13，≈3.7×）；Panther Lake 搭载 **NPU 5**（NPU 4 的下一代，18A 制程；平台级 AI 算力约 180 TOPS，**NPU 单独 TOPS 以 P0 枚举为准**）。**"系列 N TOPS"不等于"这颗 SKU 满血"**——228V / 288V / 388H 各自 carry 的配置必须真机枚举，不得跨 SKU、跨代套数字（§2.1.2）。
- **iGPU 两代都不弱于 NPU，是强通用基线；NPU 定位＝算力融合与补足。** LL 的 Arc 130V/140V（8×Xe2）与 PTL 旗舰 **Arc B390（12×Xe3**，Intel 史上最强 iGPU，≈笔记本 RTX 4050 级，单位功耗胜 Strix Halo iGPU**）** 都**不是弱臂**——故不存在"LL 弱 GPU、PTL 强 GPU"的代际再平衡，两代统一：**iGPU 是强通用基线，NPU 的价值在于把稠密 trunk 的高效运力与之融合、补足 GPU-only 的能效/占用缺口并解放 GPU**。GPU-only 地板（L0）在 PTL 上更高，混合路线的相对收益须逐代实测重证（§2.1.2），但"融合与补足"这一定位两代通用。
- **世代不同，不是同一代 NPU**：本机健康数字来自 Ultra 9 275HX / NPU 3720（H/HX 代）；靶机下限 228V / NPU 3820 属 Lunar Lake（Series 2，"2.0" 世代）；最优 388H 属 Panther Lake（Series 3，NPU 5，18A）。3720 / 3820 / NPU 5 的 tok/s、ctx、编译参数、乃至 u4 图能否编译，都**不能互相外推**。
- 本机（3720，H/HX 代）当前 u4 图编译失败（`UnrollPermuteDMA: Can't convert 4 Bit to Byte`，当年 llama-bench 协议原样复跑仍败，见 CHANGELOG 诊断节）——这是**主机/旧代特定**结果，既不能证实也不能证伪靶机（228V / 288V / 388H）的 viability；靶机 NPU 臂一律以实测为门控。
- **"保守起步 + 实测上探"的准确含义**（2026-12-26 修订）：不是"不信任 NPU 算力"，而是"**NPU 强、值得押，但押注前必须用靶机实测证明软件栈能把算力兑现出来**"。兑现到哪级由 §2.1.2 的阶梯（L1→L2→L3）决定；未实测世代不预填乐观数字，见 [npu-adaptation.md](<E:\DTXY\WangCai\docs\npu-adaptation.md#L29-L60>)。

### 4.2 Intel NPU 的静态路径约束

WangCai 的 Intel 架构文档记录：

- NPU 使用静态形状；prefill/decode 两张图。
- NPU 静态路径 `n_seq=1`，缓存无状态，每次调用作为输入和输出。
- BF16 在 NPU 调度阶段被拒绝。
- KV/conv 状态的 host↔device 往返会产生带宽代价。
- 未注册算子会在图构建期失败，不静默回退。

见 [architecture.md](<E:\DTXY\WangCai\docs\architecture.md#L32-L125>) 和 [status.md](<E:\DTXY\WangCai\docs\status.md#L110-L140>)。

因此，当前 split-verify 的 **m>1 行桶化**必须单独验证：不能把高通文档的“m+1 行 verify”直接当成 Intel NPU 已支持能力。先做最小图 M=2/M=4 的 op、形状、状态和 KV 共享探针。

### 4.3 当前后端不能默认一张异构图

- 当前 `ggml-openvino` 的混合设备列表只允许多个 GPU，`NPU,GPU` 会中止。
- IQ 系列不在当前 OpenVINO 量化提取支持表中。
- 所以 Intel 侧应使用**独立 GPU base ctx + 独立 NPU verify ctx + CPU router**，而不是 `GGML_OPENVINO_DEVICE=NPU,GPU`。
- 本仓 Windows CPU/GPU/NPU 移植文档仍是集成方案/提案，不能当成 Intel 多上下文已经完成。

### 4.4 WangCai MoE 与 128K 的 unsupported 边界

**MoE 不能靠开 `GGML_OPENVINO_MOE_NPU=1` 硬撑。** 当前代码默认关闭该 fusion，且在 dense 模型上只是 no-op；真 MoE 还有 >8 专家 plane sum、`MUL_MAT_ID` 权重类型和 NPUW pipeline 覆盖限制。见 [MoE switch](<E:\DTXY\WangCai\src\ggml-openvino\ggml-openvino-extra.cpp#L417-L423>) 和 [专家求和限制](<E:\DTXY\WangCai\src\ggml-openvino\ggml-openvino.cpp#L1436-L1439>)。

**128K 也不能只调大 `-c`。** WangCai 的静态 decode 会把 attention 跨度烤成全 ctx，KV/state 每步还可能 host↔device 搬运；多级 decode 图对小 dense 模型有效，但不能外推成 128K MoE 可用。stateful 路线在当前驱动上还被测为性能反模式。见 [HANDOFF.md](<E:\DTXY\WangCai\docs\HANDOFF.md#L875-L940>) 和 [benchmarks.md](<E:\DTXY\WangCai\docs\benchmarks.md#L45-L60>)。

因此本方案的处理是：

1. **MoE experts 和 128K KV/attention 留在 Vulkan**，不强行放纯 NPU。
2. **NPU 只接有界的 dense trunk verify chunk**，并单独验证转换精度、状态和跨设备传输成本。
3. 若 NPU 无法覆盖 MoE/Qwen4 recurrent ops 或 128K KV，明确判 unsupported，生产配置回退 Vulkan GPU-only。
4. 128K 验收必须包含 needle、独立 CPU/HF 参照、内存峰值和跨设备传输成本，不只看能否加载。

### 4.5 hop 账目：per-block 口径，不是 per-token（2026-12-26 评审整改）

"base decode 全路径回 GPU，零 hop"（§2.1）**只在 GPU base 路径成立**。NPU trunk 路径（L2/L3）上，家族矩阵（§8 P1）决定：

- ssm_core 150 张量在 L2 与 L3 都留 GPU（④）；qsa_indexer 40 留 GPU；
- 而模型逐 block 交替 GDN（30 块）与 full-attn（11 块，full_attention_interval=4，§15.1），blk.40 MTP（30 张量）在 GPU；
- 故 **NPU trunk 路径上每个 block 都结构性发生设备切换**：NPU trunk 块 → GPU ssm_core 块 → NPU trunk 块 → …

因此账目口径修订为：

1. **hop 预算按 block 切换计**：每 token hop 成本＝每 token 切换次数 × 单次切换成本（状态搬运＋图边界＋KV/state 同步）。per-token 口径会低估 NPU 路径的真实成本。
2. **P3 增实测项**：逐 block 设备切换成本实测（含 GDN conv/recurrent 状态、HC 状态搬运——静态路径外的新增状态类，§4.2/§5.2），作为 L2 放行门（§2.1.2）的前置输入。
3. **逐 block 切换成本超预算**：L2 形态本身被质疑——退回 L1（NPU 只做 verify 桶化，base 留 GPU 零 hop），与止损总则（§9）一致；L2 升级条件"hop 成本过预算"（§2.1.2）按本口径解释。

## 5. 靶模型文件与算子准入

### 5.1 文件结构

ISTA-DAS GSQ-RCO 文件是普通 GGUF，每个张量可有自己的类型：

- IQ3_XXS 主 shard：项目文档记录约 **15.54GB，3.25 bpw**。
- 第二 shard 是 n-gram 表；文档记录 BF16 约 **40.96GB** 或 Q8_0 约 **21.76GB**，按用户约束放 NVMe。
- `blk.40` 是文件内的 MTP 块：Q4_K 矩阵、F32 norms，约 **0.49GB**；是否能在本地引擎中打包成 draft，是独立前置门。
- **逐张量类型清单以仓库自带 `tensor-allocation/*.rco-allocation.txt` 为准**（2026-12-26 已核）：主 shard `…-IQ3_XXS-00001-of-00002.gguf` 含 blk.0–blk.40 + token_embd + output + MTP(nextn) 共 **911 张量**、metadata 68 条、实测 **3.2490 bpw**（口径＝除 token_embd / n-gram / MTP 外）；清单明确**不含 n-gram 表**（即命名上的"第二 shard"＝n-gram，落在 `ngram/` 目录，BF16 ≈40.96GB / Q8_0 ≈21.76GB）。量化直方图与算子/自研边界见 §5.3。

见 [QWEN4_35B.md](<E:\DTXY\TongYi-Lite\third_party\strata\docs\QWEN4_35B.md#L352-L381>)。

### 5.2 逐张量准入表

| 张量类别 | 检查内容 | 不通过处理 |
|---|---|---|
| token embedding | BF16 在 GPU/CPU 路径；NPU 不默认支持 BF16 | 留 GPU/CPU |
| attention / shared expert | IQ4_XS/Q4_K/Q5_K/Q6_K/Q8_0 的逐类型内核 | 不支持的留 GPU/CPU |
| routed gate/up | IQ1_M/IQ2_XXS/IQ2_XS/IQ2_S/IQ3_XXS/IQ3_S | 不支持的留 GPU/CPU，不静默降级 |
| routed down | 同样按张量类型检查 MUL_MAT_ID/MoE 派发 | 不支持的留 GPU/CPU |
| GDN/SSM/QSA/HC | NPU lowering、状态尺寸、跨 chunk 连续性 | 不通过则整条 NPU verify 关闭 |
| blk.40 MTP | 能否抽取、draft vocab、verify batch 形状 | 不可用则先关闭 spec，保留 base |

**Strata 的 CUDA/HIP parity 不可直接迁移到 Intel Arc**；本地 Vulkan 源码覆盖 IQ/Qwen4 算子只是静态证据，仍需真机 parity。

### 5.3 权重级算子支持性与自研边界（依仓库 rco-allocation.txt 量化，2026-12-26）

来源：ModelScope 仓库自带 `tensor-allocation/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS.rco-allocation.txt`，逐张量全枚举、可复现，**不是推测**。

**逐张量类型直方图（IQ3_XXS 主 shard，911 张量）**：BF16=78、F32=335、IQ1_M=2、IQ2_S=22、IQ2_XS=9、IQ2_XXS=11、IQ3_S=66、IQ3_XXS=10、IQ4_XS=20、Q4_K=31、Q5_K=37、Q6_K=10、Q8_0=280。

**三档归类（决定算子支持性）**：

- **fp 档（BF16+F32＝413）**：norms / router gate / embedding / nextn-norms。任何后端都支持，不是瓶颈。
- **K-quant / 8-bit 档（Q4_K+Q5_K+Q6_K+Q8_0＝358）**：shared expert、hc、ssm_out、attn_output 等。llama.cpp 与 OV 均广支持；NPU 上 8-bit 无障碍。
- **IQ block-quant 档（IQ1_M+IQ2_*+IQ3_*+IQ4_XS＝140）**：routed experts 主体 + 部分 trunk（IQ4_XS）。**OV NPU 无 IQ 提取内核** → 这一档是"转 Q4_0/Q4_K 视图"或"留 GPU/CPU"的对象，**不是 NPU 原生支持对象**（§5.2/§6.2）。

**张量族 → 算子 → 支持/自研 映射**（op_table.cpp 已注册＝图级可表达；"自研"＝需新内核/转换器）：

| 张量族 | 所需算子 | op_table 现状 | 支持性 / 自研边界 |
|---|---|---|---|
| routed `ffn_*_exps`（IQ 档为主） | MUL_MAT_ID / 融合 MoE | MUL_MAT_ID 已注册（:48），但 >8 平面和被拒（ggml-openvino.cpp:1436）、MUL_MAT_ID 拒绝（:1607） | top-8 恰在 >8 拒绝边界；**融合 MoE（MOECompressed/MOE_NPU）＝L3 自研项** |
| `attn_qkv_gate`（融合 QKV+gate） | VIEW/PERMUTE+MUL+MUL_MAT | 无专用 op，图级用现有原语表达（qwen4exp.cpp） | 图级已覆盖；NPU 融合形状须实测 |
| hyper-connection `hc_*` | ADD+MUL+MUL_MAT（多流残差+低秩） | 无专用 op，图级表达 | 图级已覆盖；NPU 多流形状须实测 |
| GDN/SSM `ssm_*`（conv+recurrent+gate） | SSM_CONV、GATED_DELTA_NET | 均已注册（:99/:100） | 注册≠NPU 可用；recurrent state_size=128 / conv 动态形状是 NPU 痛点，倾向留 GPU |
| QSA indexer `indexer.*` | MUL_MAT+top-k（ARGSORT/动态行） | ARGSORT 已注册（:60），无 TOP_K 专用 op | top-k/动态行在 NPU 是痛点；indexer 倾向留 GPU |
| PLE / n-gram | GET_ROWS（外部大表）+conv | GET_ROWS 已注册（:43） | n-gram 表在 NVMe（§2.2），NPU 放不下→留 GPU/CPU/NVMe |
| MTP/nextn `blk.40` | 图级（现有原语） | 图级表达 | Q4_K 可作 draft；独立前置门（§5.1） |
| SOLVE_TRI | — | **已注释（:115-116，GPU 精度问题）** | 若 Qwen4 图用到 solve_tri 须另处理 |

**结论（自研情况）**：算子"注册齐全"不等于"NPU 可用"。真正的自研/攻关集中在四处：① 4-bit 图编译（u4 `UnrollPermuteDMA` 失败——OV 原生 u4 dequant 过而引擎图不过）；② 融合 MoE 把 top-8 挂上 NPU（L3）；③ IQ→Q4_0/Q4_K 的 trunk 转换器（OV NPU 无 IQ 提取）；④ SSM/indexer 动态形状在 NPU 的可用性。其余（fp 档、K-quant 档、图级融合/hc/PLE/MTP）靠已注册原语即可表达，属"复用+实测"，不属自研。

**逐张量闭环（2026-12-26 已产出）**：上表族级映射已落到逐张量级——`docs/Qwen4-35B-A3B-IQ3_XXS-backend-coverage.csv`（911 行；生成器 `tools/backend_coverage.py`，对仓库 `rco-allocation.txt` 可复跑；自检＝911 行/类型直方图/blk.40=30 全对齐）。每行含 L0–L3 四档后端归属、自研条件（①②③④/独立门）与逐张量注记；汇总嵌入 §8 P1。

## 6. 推荐实现形态

> **与 §2.1.2 阶梯对齐**：本章的三阶段是**兑现阶梯的工程切面**，不是终点定义。
> 6.1=**L0/L1**（GPU-only 参照 + NPU verify 干）；6.2=**L1→L2**（NPU 干转精度视图、
> 专家留 GPU）；6.3=**L2/L3 端到端**（NPU trunk + 专家腿 + 可选融合 MoE）；
> 6.4 的"不默认启用"形态＝**L2（NPU trunk base + GPU experts）与 L3（融合 MoE）
> 的上探项**，由靶机实测放行而非预先否决。每上一级都要过 §8 对应门。

### 6.1 第一阶段：复用现有 Vulkan base 作为参照

- llama.cpp 的 Vulkan GPU-only 已支持，**不作为本方案的新增开发任务**。
- 仅复用现有 base 能力，作为混合 U 的对照臂；不重复实现 GPU-only。
- 使用独立 CPU/HF reference，同 prompt、temp=0、固定 seed。
- 记录 PP/TG、TTFT、KV 格式、真实输出内容和内存峰值，作为协作调度的参照数据。

### 6.2 第二阶段：NPU verify 白名单 + 精度拆分视图

- 新建独立 NPU verify context，不改动 GPU base context。
- GPU 使用原始 GSQ-RCO IQ3_XXS 文件；NPU 使用**仅 trunk 的转换视图**，权重转为 OpenVINO 支持的 Q4_0/Q4_K 等精度。
- NPU 只接通过白名单的 trunk ops；专家留 GPU，不复制整份 35B 模型。
- 验证 m 行桶化、`n_seq`、静态形状、GDN/SSM/QSA/HC 状态和 KV 映射成本。
- 转换后的 NPU 视图必须与独立 CPU/HF reference 和 GPU base 做数值对拍；不支持或数值不一致时，整条 NPU verify 关闭。
- **转换保真度门（2026-12-26 评审整改，P2 数值对拍的前置输入）**：③ 转换器（IQ→Q4_0/Q4_K，140 张量含 20 IQ4_XS 干路，§5.3）进数值对拍前须过保真度门——① 逐张量 dequant 误差预算（max-abs 与相对误差，阈值按张量族预注册）；② 端到端 KL/PPL 增量对 CPU 金标（阈值预注册）。**转换误差静默缩小 NPU 可承份额视为门失败**，与 §4 同口径"不静默回退"处理。

### 6.3 第三阶段：split-verify 端到端

- base：GPU full path，零 hop。
- draft：仅在 blk.40/MTP 可用时开启。
- verify：NPU trunk 行桶化 + GPU experts batched GEMM。
- CPU：sampler、accept 账务、k=0 保底控制器。
- KV/state：优先共享 host buffer/file-backed mmap；若必须复制，单独计量一次性映射还是每 token 成本。

### 6.4 不默认启用的形态

- NPU trunk base + GPU experts：只有 hop 成本通过后才评估。
- NPU prefill + GPU decode：不作为默认路线，保留为探针项。
- 单一 NPU+GPU 异构图：当前后端不支持，不假设。

### 6.5 运行时 profile 与显式降档（2026-12-26 评审整改）

阶梯不只是研究分期，也是运行时配置：硬件区间↔阶梯同构（§2.1.2：228V↔L0、旗舰↔L3）意味着 WangCai 必须在运行时选档。

- **profile 定义**：L0/L1/L2/L3 各一份 profile（设备列表、ctx、slot=1、chunk/pool、MTP 开关、NPU verify 开关）；profile 携带 golden combo 指纹（§16.4）与靶档枚举结果（§8 P0）。
- **选档**：P0 枚举结果（SKU/驱动/内存）→ 自动匹配 profile；用户可手动指定；匹配失败或枚举异常 → L0（地板，永不失败）。
- **显式降档**：任何止损触发（§9）→ 降档**用户可见**（提示＋日志），与"不静默回退"（§4）一致；降档目标＝下一级（L3→L2→L1→L0）；同会话连续两次降档 → 提示用户检查组合（可能为驱动/组合问题，§13.1 纪元纪律）。
- **v1 边界**：slot=1、单用户（§12 第 3 项已钉）；多 slot/多用户 profile 为后续阶梯项。

## 7. 内存与 NVMe 方案

### 7.1 内存判定

用户实测口径是 **32GB Unified Memory 在目标配置下足够**。因此：

- 不以“32GB 不够”反推量化或架构。
- 不预设热权重≤10GB、编译峰值≤5GB 等未经实测的硬上限。
- 真机记录：模型文件大小、RSS peak、MemAvailable、NPU 编译峰值、KV/state 和第二 ctx 的额外占用。

### 7.2 防重复规则

1. 一个 canonical GGUF，优先使用文件 backing 的 mmap 共享页面。
2. NPU verify 只加载需要的 trunk 视图，不复制整份 35B 模型。
3. 若后端无法共享权重，允许少量 trunk 副本，但必须单独计量并进入内存门。
4. 编译缓存放 NVMe，并按配置隔离；先单线程编译、限制 MoE pool/async。
5. Windows 上不依赖文档已说明的 spill 目录忽略行为；优先 mmap 和 weightless cache。

### 7.3 n-gram/PLE

- 主 shard + n-gram shard 分开管理。
- n-gram 使用 NVMe mmap + 热页缓存，不常驻整表。
- cold/warm NVMe 的 A/B 仍记录，但按用户约束不把它作为首版阻断项。

### 7.4 最坏情况内存预算（go/no-go，2026-12-26 评审整改）

§7.1/§7.2 给规则，本节给**最坏情况账目与留白规则**，作为 P0 准入项（§8 P0）：

| 项 | 最坏口径 | 数值 | 状态/来源 |
|---|---|---|---|
| GPU base 主 shard | mmap 文件背页（可逐出缓存，非匿名内存） | 15.54GB 文件 | §5.1/§15 |
| NPU trunk 转换视图（③） | 匿名内存；542 张量视图（K8 档 341＋fp 档 181＋IQ4_XS→Q4 20，§8 P1 口径） | **精确 2.264 GB（2.109 GiB）worst case（2026-12-26 离线算出）**：542 张量＝K8 341 全按 Q8_0 8.5bpw 上限＋fp 181 原样 F32＋IQ 20 经 ③ 转 Q4_K；K8 若留原生 K 精度下界 1.796GB。go/no-go 取 worst case。工具 `tools/view_sizes.py`（GGUF 张量数组 offset-delta×§6.2 视图折算，张量数据合计 15,526,907,392 B 自洽校验通过），逐张量明细 `docs/证据_trunk视图计量_2026-12-26-per-tensor.csv` | §6.2/③ |
| NPUW 编译峰值 | 单线程编译、限 MoE pool（§7.2 规则 4） | P0/P2 实测 | §7.1 |
| KV/state @ 目标 ctx | 按 §15.1 元数据推算（GQA 2 kv heads × head_dim 256 × BF16 × K+V × 11 全注意力层 ≈ 22KB/token）：**32K≈0.72GB / 128K≈2.9GB / 1M≈22.5GB**；GDN conv/recurrent 与 HC 状态 P1 另算（state_size=128/conv_kernel=4，§15.1） | 见左 | §4.4/§12/§15.1 |
| 第二 ctx（verify）图＋激活 | P2 实测 | P2 实测 | §6.2 |
| n-gram 表 | NVMe mmap＋热页缓存；热页上限登记（默认 2GB，可调） | ≤2GB（登记） | §7.3 |
| 语音管线（WangCai 语音优先） | ASR/TTS 模型＋音频缓冲＋mmproj（902,822,048 B，可选件，§15.1） | 1–2GB 登记 | §15.1 |
| OS＋显示＋WangCai 应用 | UMA 共享 | 2GB 登记 | — |

**留白规则（go/no-go）**：预测峰值＝上表匿名内存项合计＋编译峰值；**预测峰值＋2GB ≤ 32GB** 为 P0 go。超预算 → 先降 chunk/pool/ctx 并登记降档 profile（§6.5）；全部降档仍超预算，才允许下"32GB 不够"结论（§2.2/§7.1 口径不变：非默认结论）。文件声明 1M ctx（§15.1）不进 v1 预算——v1 目标 ctx=32K（§12 第 3 项）；上表 KV 行同时给出各档 ctx 的成本梯度，作为更长 ctx 产品决策的依据。

## 8. 分阶段验证计划

> **与 §2.1.2 阶梯对齐**：P0–P4 是**阶梯的放行门**，逐级放行 L1→L2→L3。
> P0/P1 立 L0/L1 基线与 admission；P2 验 NPU 干可移植（L1→L2 的前置）；
> P3 端到端 split-verify（L2）；P4 只有在 verify 桶化**与专家腿同时通过**、
> 且 hop/KV 成本过关时才继续上探 L3 融合 MoE。任一 P 级 Stop＝**退回上一级**
> （L3→L2→L1→L0），GPU-only 是最终地板而非唯一落点。

### P0 — 文件与硬件 admission

- 固定 ModelScope 精确文件列表和哈希/字节数。
- **逐档靶机枚举（下限 228V → 最优 288V / 388H）**：每一档输出 NPU 枚举名/代码与 TOPS、iGPU Xe 架构/核数、驱动、OpenVINO/Vulkan 版本、UMA 内存、整机形态（桌面 / mini-PC / AIO）。跨代不套数字（NPU 4≠NPU 5，Arc 140V≠Arc B390）。
- 输出张量类型、blk.40/MTP 和 n-gram shard 的结构。
- **首动作＝228V L0 地板冒烟（2026-12-26 评审整改）**：拿到第一档下限靶机，先按 P1 规程跑 L0 GPU-only 参照冒烟（temp=0、固定 seed、人工读回复），把基线对照钉死，再投 NPU 路径。现有证据全部来自 3720 开发机（H/HX 代），**靶机零实测**（§13.1 纪元纪律）。
- **内存预算 go/no-go**：按 §7.4 预算表填靶机实测（RSS 峰值/NPUW 编译峰值/KV/第二 ctx/语音管线）；预测峰值＋2GB 留白 ≤ 32GB 为准入项；超预算 → 先降 chunk/pool/ctx（§9），登记降档 profile（§6.5）。
- **Stop**：文件无法被 GPU base 读取，或任一档 NPU/iGPU 枚举异常。

### P1 — 复用 Vulkan base 参照复核

- 复用 llama.cpp 现有 Vulkan base，**不重复开发 GPU-only**。
- 独立 CPU/HF reference；temp=0；固定 seed。
- NODEDUMP 覆盖真实 prefill/decode 形状。
- 人工读回复内容，不只用 tok-md5 判卷。
- **交付物（2026-12-26 已产出）**：逐张量后端覆盖表＝§5.3 族级映射落到 911 行逐张量，`docs/Qwen4-35B-A3B-IQ3_XXS-backend-coverage.csv`（生成器 `tools/backend_coverage.py`，对 ModelScope 仓库 `rco-allocation.txt` 可复跑；自检＝911 行/类型直方图/blk.40=30 全对齐）。每行含 L0–L3 四档后端归属、自研条件（①②③④/独立门）与逐张量注记；作为 P2 NPU 白名单与 P3 专家腿拆分的输入。汇总见下表。
- **Stop**：参照基线本身乱码、NaN、设备 lost 或输出不连贯；此时先修参照，不把问题归因到混合 U。

**P1 交付物摘要（IQ3_XXS 主 shard，911 张量；逐张量明细见 CSV）**：

| 阶梯 | NPU | GPU | CPU | 说明 |
|---|---|---|---|---|
| L0 GPU-only 地板 | 0 | 911 | 0 | Vulkan base 对照臂（§6.1） |
| L1 GPU base＋NPU verify 干 | 542（verify 视图，转换副本） | 911（base 全量） | 0 | 干路 542 张量双驻留，副本成本单独计量（§7.2）；白名单以 P2 定稿（§6.2） |
| L2 NPU trunk base＋GPU experts | 542 | 369 | 0 | 专家腿留 GPU batched GEMM（§6.3） |
| L3 NPU trunk＋融合 MoE（目标） | 662 | 249 | 0 | 专家档 120→NPU 需②③通过；不通过退回 L2 |

| 张量族 | 张量数 | 档 | L2 后端 | L3 后端（目标） | 条件/门 |
|---|---|---|---|---|---|
| token_embd | 1 | fp | GPU | GPU | BF16 不上 NPU（§5.2）；lookup 低成本 |
| lm_head | 1 | K8 | NPU | NPU | logits→sampler 在 CPU（§6.3） |
| output_hc | 3 | fp | GPU×2＋NPU×1 | GPU×2＋NPU×1 | 按 dtype 拆：BF16 留 GPU / F32 norm 上 NPU |
| attn_qkv_gate | 30 | K8:20 / IQ:10 | NPU | NPU | IQ4_XS×10 需③视图；融合形状 P2 实测 |
| attn_q | 10 | K8:4 / IQ:6 | NPU | NPU | IQ4_XS×6 需③视图 |
| attn_k / attn_v | 10＋10 | fp | GPU | GPU | BF16 留 GPU；F32 转换上 NPU 候选 |
| attn_output | 10 | K8 | NPU | NPU | — |
| attn_norm | 20 | fp | NPU | NPU | RMS_NORM 已注册 |
| qsa_indexer | 40 | fp | GPU | GPU | ④候选；top-k/动态行痛点（§5.3） |
| ssm_core | 150 | fp | GPU | GPU | ④候选；state_size=128 / conv 动态形状 |
| ssm_out | 30 | K8:26 / IQ:4 | NPU | NPU | IQ4_XS×4 需③视图 |
| router_gate | 40 | fp | NPU | NPU | top-8 经 ARGSORT；hop 成本 P2/P3 实测 |
| shexp_gate | 40 | fp | NPU | NPU | — |
| shared_expert | 120 | K8 | NPU | NPU | 稠密干路（§5.3 K 档） |
| moe_experts | 120 | IQ | GPU | NPU | ②融合 MoE＋③IQ→Q4 视图；不通过退回 L2 |
| hyperconn | 240 | fp:80 / K8:160 | NPU | NPU | >8 平面和 ADD 边界；4 流形状 P2 实测 |
| ple | 6 | fp | GPU | GPU | 主成本＝NVMe n-gram 表查找（§7.3） |
| mtp_block（blk.40） | 24 | fp:10 / K8:14 | GPU | GPU | §5.1 MTP 独立门 |
| mtp_head（nextn） | 6 | fp:3 / K8:3 | GPU | GPU | §5.1 MTP 独立门 |

> 口径：L1 的"GPU＋NPU(verify)"＝base 在 GPU、NPU verify 上下文持 trunk 转换视图（§6.2），共 542 张量；
> **CPU＝0（主 shard）**——n-gram/PLE 大表在另 shard（§7.3 NVMe mmap）、sampler 在 CPU（§6.3），均不在 911 行内；
> 自研波及：②＝120（专家档）、③＝120 专家＋20 IQ4_XS 干路、④＝190（ssm_core 150＋indexer 40）、①仅回退风险；
> L3 NPU 662＝L2 的 542＋专家档 120，以②③通过为前提（§2.1.2）。

### P2 — NPU verify 可移植性

- 最小图 M=2/M=4，逐 op 覆盖。
- 验证静态形状、`n_seq`、KV/state 共享和跨设备成本。
- 记录 unsupported op 清单，不静默 fallback。
- **保真度门为前置输入（2026-12-26 评审整改）**：③ 转换器（IQ→Q4_0/Q4_K，140 张量含 20 IQ4_XS 干路）须先过 §6.2 保真度门（逐张量误差预算＋端到端 KL/PPL 阈值，均预注册）才进数值对拍；门不过 → 修转换器重跑或收缩白名单，**不进对拍、不带病上 P3**。
- **产出 v(M) 成本曲线**：verify 周期成本 v 随桶宽 M 与逐 block 切换次数（§4.5）变化，P2 实测供给 §16.2 收益模型；P3 门线由其实测回填，不预设。
- **结局决策表（2026-12-26 评审整改，预注册穷举组合）**——P2 输出 unsupported/成本清单后按下表落位，不现场重新讨论：

| NPUW lowering 结局 | ③ 保真度门（§6.2） | 切换成本（§4.5，P3 口径） | 落点 |
|---|---|---|---|
| GDN/HC/QSA 全过，MOECompressed 过 | 过 | 预算内 | **L3**（§2.1.2 目标形态） |
| GDN/HC/QSA 全过，MOECompressed 不过 | 过 | 预算内 | **L2**；L3 冻结至下一 OV 版本再探（§13.4 路径 B） |
| GDN/HC/QSA 全过，MOECompressed 不过 | 过 | 超预算 | **L1**（NPU 仅 verify 桶化；L2/L3 冻结） |
| GDN/HC/QSA 任一不过（§5.2/§15.2 触发器） | — | — | **L0**（整条 NPU verify 关闭；④ 190 张量按家族矩阵留 GPU） |
| 任一项 | 不过 | — | **L0**（③ 修复重跑，重新进入 P2） |

  注：P2 级 hop/KV 往返成本超预算仍是既有 Stop（整条 NPU verify 关闭）；上表第三行是 L2 放行门的逐 block 切换口径（P3 实测）。HETERO 探针臂（§13.5）结果另录，不入表。
- **Stop**：任何数值错、状态错、hop 成本超预算或 OOM。

### P3 — 端到端 split-verify

- 同机同模型同条件 A/B：GPU base vs GPU base+NPU verify。
- 预先注册门线；不沿用其他平台的性能数字或 hop 成本。
- 记录有效 t/s、base t/s、accept rate、hop 成本、KV 映射成本和内存。
- **逐 block 切换实测（§4.5，L2 前置）**：L2 形态下实测 NPU trunk 块 ↔ GPU ssm_core 块的逐 block 设备切换成本（含 GDN conv/recurrent 与 HC 状态搬运），单列计量；该项为 L2 放行门输入。
- **测量规程（§9 补充）**：每配置 ≥3 轮（首轮 warmup 剔除）报中位数与极差；A/B 交错同 prompt 集；能效项按 §16.5 协议同组实测。
- **Stop**：S<1、质量下降、接受率过低或内存压力导致页缓存抖动。

### P4 — 协作调度优化与发布

- 按实际 draft 行数选择 verify bucket；M=1 不默认开启 NPU verify。
- 只有 verify 行桶化和专家腿同时通过时才开启 NPU。
- 异步重叠只用于跨 token/批吞吐优化，不承诺改善单 token 残差链延迟。
- 记录 NPU/GPU 利用率、hop、KV/state 成本和有效 t/s。
- MTP 仅在接受率和成本都通过时开启。
- 混合路线劣于现有 GPU base 时，生产配置自动降为 GPU-only。

## 9. 验收三件套与止损

1. **真实形状 NODEDUMP**：覆盖真 prefill/decode/verify 形状，不只用 CPU 小形状。
2. **内容人工读**：同句输出的人工观感检查，不只看tok/s。
3. **独立参照**：CPU 金标/HF 全前向/host 三方参考，不能让被测侧与参照侧同错。

止损：

- NPU 编译/执行/数值任何一环失败 → 关闭 NPU verify。
- hop 或 KV/state 成本超预算 → 关闭 NPU verify。
- 端到端 S<1 或质量不达标 → 退回 GPU base。
- 复现 OOM 或明确峰值超过可用内存 → 降 chunk/pool/ctx，而不是默认“32GB 不够”。

验收规程补充（2026-12-26 评审整改）：

- 每配置 ≥3 轮有效运行（首轮 warmup 剔除），报中位数与极差；**门判只取中位数**。
- A/B 用**交错同 prompt 集**（temp=0、固定 seed），避免顺序运行间的热/驱动状态漂移。
- 能效项与性能项按 §16.5 协议同组实测，不单开。
- 所有门判入单一证据表（run id／配置／golden combo 指纹／原始日志路径），按 §13 纪律可复跑。

参照侧登记（2026-12-26 施工，本侧三件套的落地物；靶机侧待 P0/P1 后另起行）：

| 件套 | 落地物 | 证据 |
|---|---|---|
| 独立参照（CPU 金标） | needle 全矩阵 **12/12** 逐字命中＋金标 8 题（机械 3＋人工 5 判过；g01/g03 走 N=768/1536 例外臂，判据预注册） | `tmp/refrun_needle_cpu/`、`tmp/refrun_golden_cpu*/evidence.csv`＋`docs/证据_参照侧基线_2026-12-26.md` |
| 内容人工读 | `human_ok` 列逐题判据留痕（g05/g07/g08 判据入 notes；g01/g03 终答待补测臂回填） | 同上 evidence.csv |
| 可复跑性 | temp=0/seed=42 **跨 rep/跨 harness 版本同 sha** 实证；evidence 20 列 schema＋`old_sha=` 留痕链＋bat 直写原始日志（13.5GB RSS/31K 档活数据） | `docs/证据_schema_参照侧_2026-12-26.md`＋`tools/rebuild_resp.py` |

注：NODEDUMP 取证——引擎无该 env（§16.3-7），"真实形状"落地手段＝`FORCE_STATIC`＋
`DUMP_BIN/DEBUG_OUTPUT` 三件套，形状公式引用 `utils.cpp::get_graph_input_shape` 行号。

## 10. 发布判定

只有同时满足以下条件才称“可落地”：

1. 精确 IQ3_XXS GGUF 和运行环境已固定。
2. GPU base 先跑通并有独立参照。
3. NPU verify 通过 op/shape/数值/状态/KV 成本门。
4. 没有完整模型的第二份权重；内存峰值有实测记录，且过 §7.4 最坏情况预算 go/no-go（预测峰值＋2GB 留白 ≤ 32GB）。
5. 端到端性能和 accept 是同机实测，不是跨设备数字。
6. 任一门失败时有明确的 GPU-only 回退。

## 11. 证据索引

- [当前 GPU+NPU split-verify 形态](<E:\DTXY\TongYi-Lite\docs\GPU+NPU方案_理论与设计_20261224.md#L80-L139>)。
- [M0 集成挂载点与前置探针](<E:\DTXY\TongYi-Lite\docs\M0-降档①集成设计_20261224.md#L22-L66>)。
- [split-verify 门线与止损](<E:\DTXY\TongYi-Lite\docs\立项_降档①split-verify_20261224.md#L10-L62>)。
- [早期三 U 判死记录](<E:\DTXY\TongYi-Lite\docs\NPU新线方案_2026-12-21.md#L17-L42>)。
- [目标 GSQ-RCO IQ3_XXS 文件与 blk.40](<E:\DTXY\TongYi-Lite\third_party\strata\docs\QWEN4_35B.md#L352-L381>)。
- [Intel NPU 静态路径约束](<E:\DTXY\WangCai\docs\architecture.md#L32-L125>)。
- [NPU 世代自适应](<E:\DTXY\WangCai\docs\npu-adaptation.md#L29-L60>)。
- [OpenVINO 支持精度与混合设备限制](<E:\DTXY\TongYi-Lite\third_party\llama.cpp\docs\backend\OPENVINO.md#L81-L127>)、[ggml-openvino-extra.cpp](<E:\DTXY\TongYi-Lite\third_party\llama.cpp\ggml\src\ggml-openvino\ggml-openvino-extra.cpp#L353-L364>)。

## 12. 下一步输入

进入 P0 前还需固定（2026-12-26 评审整改：第 1/2/3 项已钉死或给出准入口径，第 4 项保留为独立门）：

1. ModelScope IQ3_XXS 的完整文件列表和精确 shard 名称。——**已钉死**：以 ModelScope 文件列表为准（§1/§5.1）；头部解析已确认主 shard 15,537,914,144 字节／911 张量／68 kv（§15）；P0 只复核哈希与 n-gram shard。
2. Windows/Linux 及 NPU/GPU/OpenVINO 驱动版本。——**钉死为 golden combo（§16.4）**：OV 2026.5.1（build 23908）× llama.cpp abb76ab＋叠加重建 × NPU 驱动（P0 逐档枚举）× Windows 构建（P0 记录）；P1 通过前完成 5.1 复测（§13.1），4.1/5.1 数字不混用。
3. 目标上下文长度和并发slot数。——**v1 钉死：ctx=32K、slot=1、单用户**。依据：NPU 静态图烤全 ctx 跨度（§4.4），1M 声明（§15.1）使该约束更硬；KV 成本梯度（GQA 2×256×BF16×K+V×11 全注意力层 ≈ 22KB/token：32K≈0.72GB／128K≈2.9GB／1M≈22.5GB，§7.4）与 n_seq=1（§4.2，多 slot 改写 hop 经济学）共同决定 v1 不做长 ctx、不做多 slot。更长 ctx（64K/128K/1M）为后续阶梯项，门＝needle＋独立参照＋内存峰值（§4.4）。
4. 本地引擎能否抽取 blk.40/MTP，以及是否需要独立 draft。——保留为独立前置门（§5.1/§5.2）；其结果直接进入 §16.2 收益模型的 draft 源分支（MTP 高接受 draft／n-gram 低成本 draft／无 draft＝verify-only 纯成本）。

## 13. 深度调研更新（2026-12-26，代码级核实 + OV 2026.5.1）

本节全部条目为当日在 `E:\DTXY\WangCai` 工作区逐文件核实的结果，行号以当前工作区为准。

### 13.1 OpenVINO 2026.5.1 升级已合并并通过本机构建验证

- `ov/openvino` 已整体替换为 2026.5.1（build 23908；openvino.dll/npu_plugin
  2026.5.1.23908、npu_compiler 2026.5.0.1），旧版保留在
  `ov/openvino-2026.4.1.bak`。详见 CHANGELOG.md「升级」条目。
- llama.cpp 基线 `abb76ab`（2026-10-29）+ 引擎层叠加重建：
  llama-cli/completion/bench/server 四目标 exit 0；
  `llama-cli --list-devices` 正常枚举 OPENVINO3 = Intel AI Boost (NPU 3720)。
- 与本方案直接相关的上游修复：**#200260 lfm3-1.7b NPU 精度修复**（验收
  模型正属此系，accept-smoke 的可信度上调）、**#197788 llama-3.2-3b INT4
  NPU Series 2 慢速修复**（Lunar Lake 即 Series 2）、**DFlash 2 投机解码
  preview（CPU/GPU）**——若 P3 需要 draft/verify 拆分，DFlash 2 是候选参照。
- 注意：benchmarks.md/status.md 全部数字仍为 2026.4.1 所测；2026.5.1 下
  NPU 复测（含各档靶机 228V / 288V / 388H）完成前不得混用新旧数字。

### 13.2 llama.cpp 基线无需上移（钉住策略成立）

- 靶模型架构 `qwen4exp` 在钉住基线已完整支持：`llama-arch.cpp:48`
  （LLM_ARCH_QWEN4EXP/"qwen4exp"）+ `src/models/qwen4exp.cpp` 完整模型
  实现（含 shared expert 独立 sigmoid 门控，qwen4exp.cpp:1265-1278）。
- 同基线还含 QWEN3NEXT/DFLASH（含 dsv4_hc_mult 超连接）/MTP
  （nextn_predict_layers、LLAMA_CONTEXT_TYPE_MTP）等 Qwen4 家族所需设施。
- 上游 master 已至 5595b906（2026-12-26）；开发机工作区 cd37cd9 为本地
  sha（上游 GitHub 422 不可达）。基线上移会牵动补丁集与引擎层对位
  （patches/README.md 的钉住理由），本方案范围内**不移**。

### 13.3 算子前端准入：Qwen4 架构算子已全部注册（真门在 NPUW lowering）

- `openvino/op_table.cpp` 已注册靶模型所需全部关键算子：
  GGML_OP_GATED_DELTA_NET（:100）、GGML_OP_SSM_CONV（:99）、
  GGML_OP_MUL_MAT_ID（:48）、GGML_OP_FLASH_ATTN_EXT（:96）、
  GGML_OP_ROPE（:55）、SET_ROWS/CPY（:94-95）、GET_ROWS（:43）。
  SOLVE_TRI 被注释（GPU 精度问题，:115-116）。
- 结论修正：**"算子前端缺失"不是 NPU 路线的风险项**；风险集中在
  NPUW 对 GDN/MoE 融合图/HC 状态的逐 op lowering——未覆盖时编译显式
  失败、不静默回退（这正是 P2 探针要产出的 unsupported 清单）。

### 13.4 MoE 在 NPU 上的两条路径（代码级）

- **路径 A（未融合 MUL_MAT_ID + 平面求和）**：>8 专家的 expert-plane
  sum ADD 判 unsupported（ggml-openvino.cpp:1436-1439，f32 求和序漂移
  超 1e-7 容差、间歇性）；MUL_MAT_ID 另有单专家/空 ne[2]≤1、非量化
  权重、未绑定专家张量三类拒绝（:1607-1624）与 1 GiB tmp 上限（:1331）。
  → 靶模型 256 路由专家（strata expert-profile 40×256）远超 8，路径 A
  只能覆盖 top-k 落桶后的部分结构，**不能独撑 MoE**。
- **路径 B（P15 融合）**：`GGML_OPENVINO_MOE_NPU=1` 在 NPU 上注册
  FuseMoeRouter + FuseMoeCompressed（+FusedGateUp，gemma-4 形状专用）
  （translate_session.cpp:500-516）。动机：4B prefill 剖面 289 个
  MatMul 中 72 个是 MoE 专家投影、另有 473 个匿名 dequant Multiply
  （约 59%+6% 步时）被排成离散 op。纯图重写，NPUW 无 MOECompressed
  lowering 时编译显式失败。默认 OFF。
- **P2 必答题**：OV 2026.5.1 的 NPUW 是否已能 lowering MOECompressed。
  能 → NPU 承 trunk+融合 MoE 有戏；不能 → 专家腿留 GPU，NPU 只承
  dense trunk（回到 §2.0 的 verify-only 形态）。

### 13.5 单一异构图（HETERO）：入口被拒是过滤器造成，微补丁可解锁

- `ov_enumerate_devices` 用 `is_virtual_routing_device` 过滤
  AUTO/MULTI/HETERO 前缀（ggml-openvino-extra.cpp:29-45），
  `resolve_openvino_device_name` 要求请求名在枚举表内否则 GGML_ABORT
  （:69-89）→ `GGML_OPENVINO_DEVICE=NPU,GPU` 或 `HETERO:NPU,GPU`
  在入口即中止（§4.3 的"拒绝混合设备列表"根因在此）。
- 但 `openvino_hetero_plugin.dll` 在 2026.4.1 与 2026.5.1 libs 中均存在，
  OV 运行时本身支持 HETERO。解锁只需引擎层放行 HETERO 前缀（微补丁），
  之后 HETERO:NPU,GPU 能否编译/跑通是 OV 侧问题（逐 op 分派、NPU 静态
  形状约束依旧适用）。
- **定位**：split 双上下文仍是默认形态（§6）；HETERO 单图降为 P2 低成本
  探针臂——值得试一次（若通，少一个上下文、少一套 KV 搬运），但方案
  不押注它。
- **落地状态（2026-12-26）**：微补丁已实现为 opt-in `GGML_OPENVINO_ALLOW_VIRTUAL=1`
  （逐子设备对枚举表校验；默认关＝逐字拒绝，回归实测保障），两态验证
  `tools/probe_hetero.ps1` → `docs/证据_HETERO探针_2026-12-26.md`；上述 :29-45/:69-89
  行号为打补丁**前**位置，补丁块插入后整体下移，现行锚点以证据文档为准。
  同步整改（u4 分析 T1/T2）：镜像 `src/ggml-openvino/` 回填（权威源与安装副本哈希一致）、
  新变量入 extra.cpp 注册表＋`docs/env-vars.md`（含补登记 `ENABLE_FALLBACK` 缺账）、
  `patches/0001` 全量重生成且 `PATCH_EQUIV=PASS`。HETERO 在 `is_npu()`（前缀判定）下
  拿不到 NPUW 配置/静态图/强制 u4——探针臂阳性结果也不入门数字（§8 表三注"另录"）。

### 13.6 可行性判决更新（替代 §2.0 中相应行）

| 项 | 判决 | 依据 |
|---|---|---|
| 基线架构支持（qwen4exp/MTP/HC） | **已支持，无需上移基线** | §13.2 |
| 算子前端注册 | **已全部注册** | §13.3 |
| NPUW 逐 op lowering（GDN/MoE 融合/HC 状态） | **待 P2 探针，显式失败不静默** | §13.3/§13.4 |
| MoE on NPU | **路径 A 独撑不了（>8 专家）；路径 B 待 P2** | §13.4 |
| HETERO 单图 | **微补丁可解锁，降为探针臂** | §13.5 |
| IQ 精度 on NPU | **仍不可行 → trunk 视图转 Q4_0/Q4_K（不变）** | §2.0/§6.2 |
| OV 版本风险 | **2026.5.1 已合并+本机构建验证；复测待做** | §13.1 |
| **本机（3720/H·HX 代）NPU u4 图编译** | **当前失败，主机/旧代特定——不外推靶机** | §4.1/CHANGELOG 诊断节 |

**本机 NPU u4 失败的定性**（2026-12-26）：当年 llama-bench 协议原样复跑仍败于
`UnrollPermuteDMA: Can't convert 4 Bit to Byte`；git 钉死树=干净 abb76ab+96 文件
overlay；OV 原生 u4/i4/u8/i8 反量化 matmul 与 u4 transpose 在 NPU 全通（设备与 4-bit
能力无碍）；NPU 权重强制分组 4-bit、无 8-bit 绕行。失败在引擎 4-bit 图构造，属
**主机/旧代 NPU 3720 特定**。**靶机 3820（V 系 / "2.0"）为另一代，viability 以靶机实测
为门控**，本机结果不作靶机结论。

**总体路线：按 §2.1.2 阶梯冲 L3 最优组合，而非停在"保守收拢"。**
路线改为**押 NPU+iGPU 双强算力（LL：NPU 4；PTL：NPU 5 + Arc B390），以实测阶梯 L1→L2→L3 逐级兑现**：
L0=GPU-only（仅作对照下限，不是目标）→ L1=GPU base + NPU 验干（trunk）→
L2=NPU trunk base + GPU 专家（hop 成本过关即上）→ **L3=最优 NPU 干 + 融合 MoE
（OV 2026.5.1 NPUW 降 MOECompressed + 数值对拍通过）**。每上一级都必须由
靶机实测放行（下限 228V / 最优 288V·388H），不靠外推。新增两个 P2 必答探针服务 L2/L3：MOECompressed
lowering、HETERO:NPU,GPU 微补丁试跑。**NPU 臂所有门控（u4 编译、NPUW lowering、
hop/KV 成本、数值对拍）一律在靶机实测（下限 228V / 最优 288V·388H）**；本机 3720 的 u4 失败只作旧代警示，
**不推翻 L3 目标，只把"何时能到 L3"的判定压到靶机**——GPU-only 是地板，不是落点。**融合与补足定位两代通用**：iGPU 在 LL/PTL 均不弱于 NPU（§4.1），NPU 之于 iGPU 是算力融合与补足；L3 的相对收益逐代实测重证。

### 13.7 外部 OV Day-0 能力集调研与 WangCai 2.0 对位（2026-12-26，用户规格）

- `docs/调研_OV2026.5_Day0能力_与WangCai2.0共性_2026-12-26.md`（新增）：用户规格外部能力集逐条核实（9 行判定表）。关键结论：**40.4 GB＝`OpenVINO/Qwen4-35B-A3B-int4-ov` Day-0 revision（12-04）直和 40,438,408,318 B（40.438 GB；usedStorage 派生旧 revision 合计 40.401 GB 同舍入）；当前（12-18）revision 已缩至 31.721 GB**（n-gram INT8_SYM→INT4 sym per-row −10.24 GB、LM g128→g64 +1.50 GB——IR 移动靶，引用钉 revision sha）。Day-0 量化＝LM+MTP **INT4_ASYM g128**＋text/n-gram/vision **INT8_SYM per-channel**；**两 revision 均要求 2027.0 nightly（≥dev20261202；notebook ≥dev20261217 含 native qwen4_moe＝GenAI PR #5139）→ OV GenAI 臂与黄金组合（2026.5.1）不兼容，era 纪律扩展**（4.1/5.1/2027.0-nightly 产物永不混用）。DFlash2＝12-09 双发布（OV 2026.5.1 preview CPU/GPU＋OVMS 2026.5.1 enabled「beside MTP, DFlash and Dspark」）。共性映射 10 行（文档 §5：QSA 三方参数吻合／draft 三源对位／后端矩阵 NPU＝FastDraft+EAGLE3 only／prefix caching／hybrid cache 检查点／`--offload_moe_ratio`／cache blob＝`CACHE_DIR`／GGUF 双向印证／GDN-MOE-HC 算子族／n-gram CPU 驻留两栈一致）。notebook 原文「NPU is not supported for this model yet」＋「n-gram embeddings always runs on CPU」。未决 7 项（文档 §8：硬件范围句出处、算子名出处、"Arc 1"截断、"这个方案"解读、nightly 臂、EAGLE3 草稿可得性、OVMS Model Cache 页缺口）待用户澄清。
- 关联：`docs/调研_Strata_DFlash2_BF16_KV_ring_核实_2026-12-26.md`（Strata 栈核实，同日同批用户规格；PR #9075 BF16 KV ring 已随 v0.2.37 发货；Arc B390＝PTL 核显、Arc Pro B70＝维护者测试卡）。

## 14. 证据索引增补（2026-12-26）

- [op_table.cpp 算子注册表](<E:\DTXY\WangCai\src\ggml-openvino\openvino\op_table.cpp#L32-L117>)。
- [MoE 平面求和 >8 专家限制](<E:\DTXY\WangCai\src\ggml-openvino\ggml-openvino.cpp#L1436-L1439>)、[MUL_MAT_ID 拒绝条件](<E:\DTXY\WangCai\src\ggml-openvino\ggml-openvino.cpp#L1607-L1624>)。
- [P15 MoE NPU 融合注册](<E:\DTXY\WangCai\src\ggml-openvino\openvino\translate_session.cpp#L500-L516>)、[MOE_NPU 门控](<E:\DTXY\WangCai\src\ggml-openvino\ggml-openvino-extra.cpp#L421-L423>)。
- [HETERO 过滤器](<E:\DTXY\WangCai\src\ggml-openvino\ggml-openvino-extra.cpp#L29-L45>)、[设备名解析](<E:\DTXY\WangCai\src\ggml-openvino\ggml-openvino-extra.cpp#L69-L89>)。
- [qwen4exp 模型实现（shared expert 门控）](<E:\DTXY\WangCai\src\llama\src\models\qwen4exp.cpp#L1255-L1278>)、[架构枚举](<E:\DTXY\WangCai\src\llama\src\llama-arch.cpp#L41-L48>)。
- [CHANGELOG 升级条目](<E:\DTXY\WangCai\CHANGELOG.md#L9-L38>)。
- [GGUF 头部解析工具](<E:\DTXY\WangCai\tools\gguf_head.py>)（HTTP Range 取头部，免全量下载）。
- **本机 NPU u4 失败证据（2026-12-26）**：[CHANGELOG 诊断节](<E:\DTXY\WangCai\CHANGELOG.md#L37-L74>)、
  当年协议复跑日志 `tmp/eraBench.log`（llama-bench r1 即败）、OV 原生探针
  `tmp/npu_u4_probe.py`（u4/i4/u8/i8 反量化 matmul 全通）与 `tmp/npu_u4_permute_probe.py`
  （u4 transpose 通）、`tmp/run_era256_npu.log`（chunk256 仍败）、[env-vars.md L34 强制 4-bit requant](<E:\DTXY\WangCai\docs\env-vars.md#L34-L34>)。

## 15. 靶文件元数据钉死（2026-12-26，HTTP Range 头部解析）

工具：`tools/gguf_head.py`（Range 取前 8MB 解析 GGUF v3 元数据；类型 ID 以本树
`ggml/include/ggml/gguf.h:54` 为准）。对象：ModelScope
`ISTA-DASLab/Qwen4-35B-A3B-GSQ-RCO-GGUF` 主分片
`Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf`（15,537,914,144 字节，
tensor_count=911，kv_count=68）。§12 第 1 项（文件清单）就此关闭。

### 15.1 关键元数据（逐条影响方案）

| 键 | 值 | 对方案的影响 |
|---|---|---|
| general.architecture | `qwen4exp` | 与钉住基线 LLM_ARCH_QWEN4EXP 对位确认（§13.2） |
| expert_count / **expert_used_count** | **256 / 8** | **top-k=8 恰在 >8 平面求和拒绝门（ggml-openvino.cpp:1437）的边界内**：路径 A 不被该门拒绝；但 MUL_MAT_ID 逐 token 派发是否落成 8 平面 ADD 取决于图形状，P2 实测定夺。top-k 若被运行侧调高即破界 |
| expert_feed_forward_length / shared | 512 / 512 | shared expert 存在（qwen4exp.cpp:1265-1278），trunk 视图须含 shared expert |
| attention.head_count / kv | 16 / 2，key_length=256 | GQA 16:2；KV/state 尺寸按此计 |
| **attention.indexer.***（QSA） | head_count=4，key_length=128，**top_k=2048** | 稀疏注意力索引器：每 token 动态选 2048 行——NPU 静态形状下是 gather/GET_ROWS 动态性风险，P2 必测 |
| full_attention_interval | 4 | 每 4 层一次全注意力，其余为线性/GDN 层——NPU 白名单须逐层型覆盖 |
| hyper_connection.count / low_rank | 4 / 256 | DSV4_HC 超连接（基线 dsv4_hc_mult 路径）；HC 状态是 NPU 静态路径外的新增状态类别 |
| ssm.*（GDN） | conv_kernel=4，group_count=16，inner_size=4096，state_size=128，time_step_rank=32 | GDN 状态尺寸；conv 状态走 SET_ROWS/CPY（已注册） |
| **context_length** | **1,048,576（1M）** | 文件声明 1M，非此前文档假设的 128K；目标 ctx 是产品决策（§12 第 3 项），KV 预算按靶机实测另算 |
| ple.*（n-gram/PLE） | layers=[1]，ngram_size=3，heads_per_ngram=8，16 个 head 分词表 | 第二分片（n-gram 表）的挂载机制；NVMe mmap 策略（§7.3）对位 |
| tokenizer | pre=`qwen4`，eos=248044 | 与 strata 记录一致（qwen4 预分词器） |
| general.tags / mmproj | image-text-to-text；mmproj BF16 902,822,048 字节 | 多模态可选件；WangCai 语音优先场景首版可挂 mmproj 之外 |

### 15.2 对 §4.4/§5 的修订

- §4.4「128K 也不能只调大 -c」的 128K 改为**文件声明 1M**；结论不变
  （静态 decode 烤全 ctx 跨度、KV/state 每步搬运），且 1M 使该约束更硬。
- §5.2 准入表补一行：**QSA indexer（top_k=2048 动态选行）**——NPU 不支持
  则整条 NPU verify 关闭的触发器之一（与 GDN/HC 并列）。
- §5.1 文件结构：主分片 15.54GB 确认；第二分片为 n-gram/PLE 表（在仓库
  `ngram/` 目录下，按 §7.3 NVMe mmap）。

### 15.3 全仓文件清单与哈希钉死（2026-12-26，P0 文档面施工）

工具 `tools/ms_list.py`（ModelScope repo/files API，全仓 30 blob）。主 shard 已全量下载至
`models/` 并**本机 SHA256 全文件比对一致**；allocation/mtp-patch 亦已下载比对。其余
blob 为 manifest 级钉死，下载时再本机复核（证据纪律 §9）：

| 文件（仓内路径） | 精确字节 | SHA256 前 16 | 用途／落点 |
|---|---|---|---|
| `Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf` | 15,537,914,144 | `6c9edd5ee7913f23` | 主 shard＝GPU base 原始权重（§5.1/§7.4）；✅ 本机全文件哈希一致 |
| `ngram/Qwen4-35B-A3B-ngram-BF16.gguf` | 40,960,917,696 | `7acac59cc1bc60d7` | n-gram draft BF16 档（§7.3 NVMe mmap）；✅ 开发机全文件哈希一致（2026-12-26），并按厂商 README 规程**硬链**为 `…-IQ3_XXS-00002-of-00002.gguf`（加载硬依赖，不重复占盘）；**靶机不用此档**（2026-12-26 终裁 Q8_0 only） |
| `ngram/Qwen4-35B-A3B-ngram-Q8_0.gguf` | 21,760,487,616 | `537fac733dd30320` | n-gram draft Q8_0 档（v1 NVMe 建议档，§16.3 第 6 项评估对象）；✅ **靶机终裁档（2026-12-26 用户拍板：只用 Q8_0）**，靶机 `-00002-of-00002` 硬链接指向本件 |
| `mmproj-Qwen4-35B-A3B-BF16.gguf` | 902,822,048 | `93d26db1c905ea7f` | 多模态可选件（§15.1；与旧记录字节一致） |
| `tensor-allocation/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS.rco-allocation.txt` | 30,231 | `2aa6449494848b7e` | 逐张量量化档清单（CSV 生成器输入，§8 P1）；✅ 本机哈希一致 |
| `mtp-patch/mtp-patch-20261207.bin` | 486,792,192 | `05cb20f2a2d2b785` | 厂商自带 MTP 补丁载荷；✅ 本机哈希一致 |
| `mtp-patch/mtp-patch-20261207.json` ＋ `mtp-patch/patch_mtp.py` | 18,053 ＋ 4,534 | `3a9fa8ab015ed93e`／`e978473bf8b3e164` | MTP 补丁元数据＋应用脚本；✅ 本机哈希一致 |

三个新情报（2026-12-26）：① n-gram 双档字节数与 §5.1 预估（40.96/21.76GB）吻合，精确值就此钉死；
② 厂商**自带 `mtp-patch/`**（2026-12-07 版）——blk.40/MTP 可抽取性探针（§16.3 第 6 项）以厂商
补丁为第一输入，先分析其 JSON 结构与 `patch_mtp.py` 行为，再决定自研探针的剩余面。③ pinned 树
缺 **`qwen4` pre-tokenizer**（文件级加载阻塞），以 ModelScope 镜像 `pretokenize_regex` 与树内
Qwen3.5 正则逐字符一致为据做了别名修复入 overlay（96→97 文件），证据链见
[证据_qwen4词表_2026-12-26.md](<E:\DTXY\WangCai\docs\证据_qwen4词表_2026-12-26.md>)。其余量化档
（IQ2_S…Q4_K_S）不在本方案钉死范围。

## 16. 评审与整改（2026-12-26）

2026-12-26 对全文（§1–§15）做了一次评审人视角评审：**13 项发现（H1–H4／M1–M6／L1–L3），当日整改全部闭环**。评审记录：[评审_WangCai2.0_2026-12-26.md](<E:\DTXY\WangCai\docs\评审_WangCai2.0_2026-12-26.md>)。

### 16.1 总评与整改对照

**总评**：工程纪律高于平均（阶梯门/逐级回滚/不静默回退/911 行可复现表/纪元数字纪律/代码级核实带行号）；主要缺口在**收益侧**（无期望值模型，只有止损阈值）、**资源侧**（无最坏情况预算、无关键路径与人力）与**结构性账目**（per-block hop、软件矩阵可复现性）。方向认可：NPU 承稠密干、iGPU 承专家与兜底、CPU 记账，与 §2.0/§2.1.2 判决一致；阶梯与止损骨架不推翻。

| 发现 | 严重度 | 整改 | 落点 |
|---|---|---|---|
| H1 收益侧未量化 | 高 | 收益模型＋盈亏平衡＋双收益通道（推测加速／能效占用） | §16.2 |
| H2 hop 账目 per-token，漏 per-block 切换 | 高 | hop per-block 口径＋P3 实测项 | §4.5／§8 P3 |
| H3 无最坏情况内存预算 | 高 | 预算表＋留白规则 go/no-go | §7.4／§8 P0 |
| H4 ①–④无关键路径/人力 | 高 | 关键路径＋人力初登记（10–15 人周＋靶机窗口） | §16.3 |
| M1 ③ 转换器风险集中、无保真度门 | 中 | 保真度门（逐张量误差预算＋KL/PPL 阈值） | §6.2／§8 P2 |
| M2 软件矩阵无界、钉住可复现有洞 | 中 | golden combo＋vendor 化＋复测排期＋回归套件 | §16.4／§12 |
| M3 能效主张无协议 | 中 | 能效测量协议（墙插/稳态/热浸/DVFS 实测） | §16.5／§9 |
| M4 §12 未决项留白 | 中 | ctx=32K／slot=1／golden combo 钉死 | §12 |
| M5 无 profile 管理设计 | 中 | 运行时 profile＋显式降档（用户可见） | §6.5 |
| M6 P2 结局组合未穷举 | 中 | P2 结局决策表（预注册） | §8 P2 |
| L1 靶机零实测 | 低 | 228V L0 地板冒烟＝首动作 | §8 P0 |
| L2 验收统计严谨性不足 | 低 | 验收规程补充（轮次/中位数/交错 A/B） | §9 |
| L3 语音管线未计入内存竞争 | 低 | 预算表列语音管线（1–2GB 登记） | §7.4 |

### 16.2 收益模型与盈亏平衡（H1 整改）

**为什么需要**：原文只有止损阈值（S<1 退，§9），没有期望收益模型。整个加速逻辑以 MTP/draft 接受率为条件——**无 draft 时 NPU verify 是纯增成本不增速度**。收益模型的作用：把门线从变量推出来，并给 P2/P3 的实测项一个"测它是为了什么"。

**两条收益通道**（对应 §2.1.2"算力融合与补足"定位）：

- **通道 A · 推测加速**（draft 条件性）：GPU base＋draft（MTP blk.40 或 n-gram lookup）→ NPU trunk 桶化 verify → accept 记账。净速度增益 S。
- **通道 B · 能效/占用卸载**（不依赖 draft）：NPU 承稠密 trunk、解放 iGPU——补足 GPU-only 的能效与占用缺口。**MTP 独立门失败（§5.1）时通道 A 停摆，方案收益预期回落通道 B**——这正是阶梯可退 L1/L2 而无 draft 也不失据的原因；通道 B 的兑现由 §16.5 能效协议实测。

**通道 A 模型**（变量全部靶机实测，不跨代外推，§13.1）：

- t_b：GPU-only base 单 token decode 时间（P1 实测，L0 基线）；
- k：draft 长度（MTP 链式 draft 或 n-gram lookup；k 为引擎能力，§5.1 独立门）；
- a：每 token 接受率（独立近似；MTP 链式 draft 接受率复合下降，模型为上界，实测为准）；
- c：draft 成本/目标成本比（MTP draft 为 GPU 小前向；n-gram draft 为 CPU lookup，c≈0 但 a 低——**两个 draft 源、两组参数**）；
- v：verify 周期成本＝NPU trunk 桶 v_n＋GPU 专家 batch v_g＋hop/KV 同步 h，按 t_b 归一。**v 是桶宽 M 与逐 block 切换次数（§4.5）的函数**——这是 P2 必须产出 unsupported 清单与 v(M) 曲线的原因。

加速比与盈亏平衡（几何级数和，含 base token）：

```text
S(a, k, c, v) = (1 − a^(k+1)) / ((1 − a) · (k·c + v))
```

- **S<1 → Stop（§9 既有口径）**；**建议初值放行线 S≥1.10**（净增益 ≥10% 才值得双上下文复杂度），P3 预注册时定稿。
- 示例盈亏平衡接受率 a*（示意值，非实测，只示敏感度）：

| k | c | v | S(a=0.5) | S(a=0.7) | 盈亏平衡 a* |
|---|---|---|---|---|---|
| 4 | 0.30 | 0.60 | 1.08 | 1.54 | ≈0.46 |
| 2 | 0.30 | 0.45 | 1.67 | 2.09 | ≈0.05 |
| 1 | 0.30 | 0.35 | 2.31 | 2.62 | 周期本身已便宜于目标步（无 a*） |

- **模型的结论不是"a 该是多少"，而是"v 是第一优先实测量"**：v 区间内盈亏平衡 a* 从 0.05 摆到 0.46；v 本身又依赖桶宽 M 与逐 block 切换成本（§4.5）。故收益模型的真实输入＝P2 的 unsupported/成本清单＋P3 的 v(M) 曲线＋实测接受率；**门线实测后回填，不预设**。
- **通道 B 账目**：E_cycle＝W_npu·t_npu＋W_gpu·t_gpu＋W_cpu·t_cpu 对基线 W_gpu·t_b；净能效增益须 §16.5 协议实测；**NPU 常驻可能改变 iGPU DVFS/功率态——测，不假设**。上界直觉：若干路占 GPU 工作量 φ、NPU 单 token 能耗 ε<1，理论能效增益≈φ·(1−ε) 减 hop 开销；φ 的张量数口径＝542/911≈60%（家族矩阵），字节/能耗口径 P1 算。

### 16.3 关键路径与人力（H4 整改）

> **交接指针（2026-12-26）**：十项施工收口、进入靶机直开阶段——靶机侧一切开发/验证以
> `docs/交接_228V靶机_2026-12-26.md` 为唯一交接入口（任务清单／冻结基线／套件用法／
> 纪律红线／人类门清单／核对清单皆在其中）。

**关键路径**（依赖链；各节点退出判据见 §8）：

```text
P0 枚举（逐档 SKU／golden combo 指纹／§7.4 预算表填实）
  → [228V 首动作] L0 地板冒烟（§8 P0）→ P1 L0 参照＋911 行表复核
  → P2 探针（③ 保真度门输入 §6.2 → lowering 结局决策表 §8 P2 → v(M)/hop 成本曲线）
  → P3 端到端 split-verify（S 对 §16.2 模型实测 → 逐 block 切换成本 §4.5）
  → P4 调度优化＋发布（profile §6.5）
```

**人力初登记**（人周量级；规划级、P0 评审时修订；实际人力为项目决策）：

| 自研/工作项 | 影响面 | 初登记 | 依赖 |
|---|---|---|---|
| ③ IQ→Q4 trunk 转换器＋保真度门工具 | 140 张量（含 20 IQ4_XS 干路） | 2–3 人周 | P0 文件列表 |
| ② 融合 MoE 挂载（MOECompressed 图重写＋top-8 桶化） | 120 专家 | 3–4 人周 | P2 MOECompressed 结论 |
| ④ SSM/indexer 动态形状可用性验证（验证＋回退，非新内核） | 190 张量 | 1–2 人周 | P2 |
| ① u4 4-bit 图编译（回退风险项，可能不触发） | 回退路径 | 1 人周预留 | P2 unsupported 清单 |
| 双上下文调度器＋accept 记账（既有形态工程化） | — | 3–4 人周 | P1 |
| 能效/热协议工具（§16.5）＋证据表（§9） | — | 1 人周 | P0 |

**关键路径合计 ≈ 10–15 人周＋靶机窗口**。评审意见：**P2 是真拱心石**——其结局组合决定后续哪些项被触发（§8 P2 决策表）；无靶机窗口则此表无法排期，故 P0"首动作＝228V 冒烟"（§8 P0）是硬前置。

**228V 到位前并行工作清单（2026-12-26；不依赖靶机即可开工，约当上表人力的一半）**：

| # | 工作 | 落点 § | 到位后仍剩 |
|---|---|---|---|
| 1 | ✅ 已完成（2026-12-26）：overlay vendor 化三件套 `mk/restore/verify_overlay.ps1`（97 文件全量拷贝＋manifest＋base-commit sidecar；含当日 qwen4 词表与 HETERO 两项引擎改动）；**干净 worktree（abb76ab）重建四目标＋version＋设备枚举全过＝`OVERLAY_VERIFY=PASS`**，即"干净机器仅凭 vendor 内容可重建四目标"已机械化验证 | §16.4 | 回归挂 golden combo 随组合变动跑 |
| 2 | 🔶 引擎侧闭环（2026-12-26）：opt-in `GGML_OPENVINO_ALLOW_VIRTUAL=1` 微补丁（逐子设备对枚举表校验）＋构建验证＋**两态实测 PASS**（默认态逐字拒绝=回归保障／opt-in 放行；卡点推进至 `ggml-openvino.cpp:1785` 设备 ctx 处，`docs/证据_HETERO探针_2026-12-26.md`） | §13.5 | 设备 ctx 合成（开工前人类确认）；OV 侧编译/跑通在靶机 |
| 3 | ✅ 已完成（2026-12-26）：harness 冻结（cmd-bat 直写日志/CIM RSS/UTF8 读/交错 rep-major/temp=0/seed=42）＋**needle 全矩阵 12/12 逐字命中**＋**金标 7/8 通过**（例外臂链 320→768→1536 预注册执行：g03 于 768 机械判过；g01 思考迟收敛＝fail_budget 观察项，止损线定格）＋**PPL 基线 1.2469±0.01619**（corpus-v2/13,322 tok，RSS 16.0GB）＋**跨 rep/跨 harness 版本同 sha＝确定性实证**（needle reps=1 依据）；登记 `docs/证据_参照侧基线_2026-12-26.md` | §9/§6.2 | 无（参照侧本就不需靶机；g01 观察项 P1 后低优先复核） |
| 4 | ✅ 闭环（2026-12-26）：③ 转换件 `models/reference/Qwen4-35B-A3B-IQ3_XXS-Q4Kconv.gguf`（912 行全量显式类型文件精准命中 140 IQ→Q4_K，**AUDIT_PASS** unwanted=0/missing=0/n-gram BF16 保留）＋KL 分布冻结（Mean KLD **0.004398±0.000295**／Max 0.706／99% 0.115／Same top p≈98.3%；PPL(Q) 1.2497 vs base 1.2469 逐字互证冻结基线）；阈值冻结提案已列（Mean≤0.010/99%≤0.15/Same top p≥97%，待 §6.2③ 评审确认）；坑登记×7＋审计门见 `docs/证据_KL工具链_2026-12-26.md` | §6.2/§16.3 | NPU 侧数值对拍（P2，靶机门控） |
| 5 | ✅ 离线部分已完成（2026-12-26）：§7.4 trunk 视图精确值＝**2.264 GB worst case / 1.796 GB 下界**，逐张量证据 `docs/证据_trunk视图计量_2026-12-26.md`。方法：`tools/view_sizes.py`（GGUF 张量数组 offset-delta×§6.2 视图折算，张量数据合计 15,526,907,392 B 自洽校验通过）＋`tools/gguf_tensors.py` 头部逐张量 dims×类型 → 542 张量视图精确 GB，替换"量级 2–4GB"槽位 | §7.4 | 编译峰值/第二 ctx/RSS 靶机实测填实 |
| 6 | 🔶 探针已闭环（2026-12-26）：blk.40 机械可抽取（厂商 mtp-patch 30/30 绝对偏移对账）＋基线 `qwen4exp.cpp::graph_mtp` 代码级支持＋`--spec-type draft-mtp` 入口在位→**MTP 分支保留，n-gram 降为第二 draft 源对照臂（对照臂钉 Q8_0 档：2026-12-26 用户终裁只用 Q8_0，靶机不下载 BF16）**（`docs/证据_blk40-MTP探针_2026-12-26.md`）。**靶机性能终裁完成（2026-12-26 晚，§17.1）：MTP n2/n3＝0.77×/0.70× 净亏→降为参照臂；主 draft＝DFlash2 自转 Q8_0（1.04×，接受率 50.7%）**（`docs/证据_dflash2投机解码_2026-12-26.md`）。原"接受率探针集 CPU 初测"被终裁吸收 | §5.1/§12 第 4 项/§16.2 | P3 接受率矩阵重定：dflash2 对话/代码/检索复述全矩阵为主，MTP/n-gram 为对照臂 |
| 7 | 🔶 部分完成（2026-12-26）：逐 block 切换规划表已产出 `docs/证据_切换规划表_2026-12-26.md`（`tools/switch_plan.py`，主干 881 张量 L1/L2 各 323 hops、L3 103 hops，blk.40 30 张量单列；P3 实测对拍基线＋预注册判读规则）。**取证：引擎无 `NODEDUMP` env（全树 grep 零命中）——"NODEDUMP 真形状抽取"是规划词**；开发机现有替代手段＝`GGML_OPENVINO_FORCE_STATIC=1`＋`GGML_OPENVINO_DUMP_BIN`/`DEBUG_OUTPUT` 三件套，形状公式出处 `utils.cpp::get_graph_input_shape` 族（表三对拍时引用行号即口径）；若要逐 op 形状转储需新增 env 微补丁（引擎改动，按 AGENTS.md 开工前人类确认） | §8 P2/§4.5/§16.2 | FuseMoe 本机插件预测试、NPUW lowering、v(M)、逐 block 切换实测、形状转储微补丁（待确认） |
| 8 | ✅ 静态分析闭环（2026-12-26）：`docs/证据_u4失败模式_2026-12-26.md`——三层判定（supports_op→翻译层→NPUW），**u4 线（强制分组 Q4_0_128，extra.cpp:574-593）不回退只 FAILED/abort，须与"静默回退 CPU"分开记账**；最危险项 F1/F2＝release 零日志静默落 CPU 污染 t/s；QSA top-k 腿（TOP_K/TOP_K_MASK 未注册）按构造在 CPU＝§4.5 hop 固定源；含 F1–F12 表＋靶机 14 条最小探针清单（唯一判据＝NPU 侧分配字节非零，不认 t/s） | §13/CHANGELOG 诊断节 | 靶机 u4 验证＋探针清单执行 |
| 9 | ✅ 主体完成（2026-12-26）：`tools/profiles.py`——L0–L3 四份 profile（`configs/profiles/`）＋枚举→档位选择器＋**离线单测 7/7 PASS**（异常一律地板 L0）；`tools/energy_sample.ps1`（占用采样＋XTU 手填功率→J/token，计数器≠功率诚实声明）；`docs/复测排期模板_2026-12-26.md`（触发式复测表＋门序排期 S-01…S-08） | §6.5/§16.5/§16.4 | profile 匹配登记、能效实测、复测执行 |
| 10 | ✅ 已完成（2026-12-26）：P0 文档面——n-gram shard 精确名/字节数已复核钉死（§15.3）；逐档枚举记录模板＋3720 对照样本已产出 `docs/证据_P0枚举记录模板_2026-12-26.md`（含驱动漂移实案：NPU 驱动 4512→4778） | §8 P0/§15 | 靶机逐档枚举＋哈希复核 |

**靶机门控、228V 到位前做不了的**：逐档枚举与 golden combo 指纹登记、228V L0 冒烟（首动作）、P2 NPU lowering 与 v(M) 实测、P3 A/B 与逐 block 切换实测、能效实测、5.1 复测。本清单的价值＝把不需机器的全部前置掉，机器到位时只剩门、不再铺地基。

### 16.4 golden combo 与可复现性（M2 整改）

- **golden combo**：OV 2026.5.1（build 23908；2026.4.1 仅备份）× llama.cpp abb76ab＋叠加重建 × NPU 驱动（P0 逐档枚举）× Windows 构建（P0 记录）。所有门数字须注明 golden combo 指纹；4.1/5.1 数字不混用（§13.1）。
- **复测排期**：P1 通过前完成 228V/288V/388H 各档 5.1 复测（benchmarks.md/status.md 全部为 4.1 数字，§13.1）；责任人与窗口在 P0 评审登记（§16.3 人力表）。
- **可复现性**：上游 GitHub 422 不可达、开发工作区为本地 sha（§13.2）——补丁集与构建脚本 vendor 进仓库（patches/＋tools/build.ps1 已在仓；补：abb76ab 干净树导出＋overlay diff 存档，或内网镜像）。验收标准＝**干净机器仅凭 vendor 内容可重建四目标**。
- **回归套件**：golden combo 钉死后，每次 OV/驱动/Windows 变动跑最小回归（P1 规程冒烟）；回归不过＝组合冻结至修复。

### 16.5 能效测量协议（M3 整改）

- **测点**：墙插功率计（整机）为主口径，封装功耗（如可得）为辅；两者都报，**门判用墙插口径**。
- **环境与时限**：环境温度登记；空闲至稳态（≥10 分钟或功率漂移 <5%/5 分钟）后开始计数。
- **热**：记录 NPU 常驻下 UMA 平台的功率/频率衰减曲线；**NPU 常驻对 iGPU DVFS 的影响实测，不假设**（§16.2 通道 B）。
- **分组**：L0 对每一放行级，同 prompt 集同时长；能效项与性能项同组实测（§9 规程），不单开。
- **报告**：J/token（整机）与 W 稳态值，附极差；门判只取中位数（§9）。

## 17. 交接后靶机实测与任务再排期（2026-12-26 晚，228V 到位后）

> 交接书 → 本节：靶机到位后的一切开发/验证在此登记（任务再排期见 §17.3）；过程细节、
> 复跑命令与坑谱全文见 `docs/证据_dflash2投机解码_2026-12-26.md`；原始输出在 `D:\MyLLM\bench\`。

### 17.1 实测纪要（llama.cpp b13718＝build 5595b906d win-vulkan-x64，Arc 130V UMA，32GB）

| 项 | 实测值 | 判定 |
|---|---|---|
| **Vulkan 基线**（llama-bench `-p 512 -n 128 -r 3` 默认参数） | **pp512 146.97±6.25／tg128 17.24±0.24 t/s** | §8 P0 首动作（L0 冒烟）部分完成；与 server nospec 臂 17.30（18.06/16.59/17.25）互证 |
| 内存布局三分 | CPU **20,752 MiB**（n-gram Q8_0，NVMe mmap 按需换页）／Vulkan0 **13,373 MiB**（42/42 offload）／Vulkan_Host **970 MiB**（token_embd BF16） | 与厂商 README 逐项吻合；**"nvme放ngram"达成**；graphs reused=15／reallocs=0 |
| 冷/热分离 | 冷跑 pp64 46.28／tg16 10.06（load 231–252 s＝34.7GB NVMe 读＋shaderc 5419 节点编译） | 报数一律 warmup＋多 rep |
| **MTP 靶机终裁** | n2 **13.25（0.77×）**／n3 **12.10（0.70×）**，高方差（8.98–15.78） | **净亏，靶机不启用**；UMA 顺序 draft 前向＋同步开销结构性（README 0.9–1.5× 系 H200 不外推）；代码级"分支保留"判定不变（§16.3-6） |
| **DFlash2 自转闭环** | 源 RadixArk @162f0a55：81 tensors／395,158,784 params／全 BF16（790,326,352 B，`50dd263e…`）→ Q8_0 draft **431,112,480 B（`5abc2da5…`）**；`dflash.target_feature_tap=attn_input`＋`tokenizer.ggml.pre=qwen4`＋22 个 `dflash.*` 键全核验 | 第三方坑全绕开：#33695 对 Qwen4Moe 目标**自动默认** attn_input（foobarbif/mxxm-t 两第三方件均缺此键→接受率崩） |
| **draft 三源排序** | **dflash2 n3 18.04（1.04×，接受率 50.7%，mean len 2.52）＞ nospec 17.30 ＞ MTP 0.70–0.77×**；n8 钳 7 → 15.26（0.88×，接受率 25.9%） | **n3 即最优（V 形明确）**；主 draft 定案 |
| **生产配置定案** | **192K ctx（196608）＋Q8_0 KV＋fa on＋dflash2 n3 → tg 17.63**（17.50/18.07/17.33，接受率 42.7%） | KV@192K ≈1 GB（f16 的 1/4），32GB UMA 无压力；ctx 放大本身无辜（q8_0 组≈基线） |
| q4_0 判负 | 192K＋q4_0：**13.1（−25%）＋接受率 50.7%→26.0% 腰斩** | Vulkan q4-KV 路径病态（tg 崩＋接受率崩同时发生）；根因列为可选低优先项（§17.3） |
| 启动件 | `D:\MyLLM\serve-dflash2.{bat,ps1}`：preflight 四件字节级校验／`-Background -Probe -Stop`／参数化 `-Ctx -KVType -Port -DraftNMax`；双击 bat＝生产配置 | 靶机默认推理入口候选（人类门①，§17.3） |
| 环境坑×10 | pytorch.org 静默卡死→NJU/tuna 镜像；hf-mirror `main`≠`master` 且 15B `Invalid rev id` 假成功；Qwen4 根目录无 tokenizer.json→官方 `tokenizer-compat/` 四件套（ModelScope 可取）；根目录残留 tokenizer.json 劫持 compat 判定须删；native stderr `2>&1 |` 假 NativeCommandError→`1>`/`2>` 分离；Task Manager 3D 图不含 Vulkan compute→`Get-Counter '\GPU Engine(*)'` 按 pid 取证；等 | 全录证据文档坑谱节 |

### 17.2 状态变更（§8/§16.3 对照）

| 项 | 原状态 | 新状态 |
|---|---|---|
| §8 P0 首动作（228V L0 冒烟） | 未启动 | 🔶 **部分完成**：Vulkan 加载＋基线＋内存布局核验完毕；**逐档枚举／golden combo 指纹／§7.4 三项填实（编译峰值/第二 ctx/RSS）未做** |
| §16.3-6 MTP 探针 | 余"接受率 CPU 初测" | ✅ 性能终裁完成（净亏→参照臂）；**P3 接受率矩阵重定：dflash2 全矩阵为主** |
| P3 新增 | — | **ngram-simple/ngram-mod 投机入口**：b13718 在位未测（n-gram 表已常驻 NVMe，边际成本低） |
| q4_0 病理 | — | 可选低优先：Vulkan q4-KV lowering 路径根因；q8_0 已定案不阻塞任何门 |

### 17.3 后续任务排期评估（依赖驱动）

1. **P0 补全（硬前置，阻塞全部后续）**：逐档 SKU 枚举＋golden combo 指纹登记（按
   `docs/证据_P0枚举记录模板_2026-12-26.md` 填表）＋§7.4 预算表三项靶机填实＋u4 14 条探针
   （判据＝NPU 侧 alloc-bytes 非零，不认 t/s）。
2. **P1 靶机参照复核**：911 行张量表复核＋ref-run harness 靶机复跑（needle/PPL 对冻结基线
   PPL 1.2469±0.01619 互证）。
3. **P2 拱心石**：NPUW lowering 结局决策表→v(M)/hop 成本曲线→③ 保真度门 NPU 侧数值对拍
   （Q4Kconv 转换件已入库，KL 阈值冻结提案待评审确认）。
4. **P3 端到端**：split-verify S 对 §16.2 模型实测＋逐 block 切换实测（§16.3-7 规划表对拍）＋
   **dflash2 接受率全矩阵**（对话/代码/检索复述三类，重定任务）＋ngram spec 入口实测。
5. **触发式**：5.1 复测（`docs/复测排期模板_2026-12-26.md` S-01…S-08 门序）＋能效实测
   （§16.5 协议，与性能项同组）。

**人类门（待拍板）**：① `serve-dflash2` 生产配置是否入交接书 §11 清单作靶机默认推理入口；
② q4_0 病理根因是否纳入 P2 探针清单；③ P3 接受率矩阵 prompt 集设计（三类覆盖口径）。
