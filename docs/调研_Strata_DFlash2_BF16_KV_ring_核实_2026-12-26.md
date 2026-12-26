# 调研核实：Strata DFlash2 BF16 KV ring（PR #9075）与 WangCai 2.0 方案的关系

- **调研日期**：2026-12-26（Asia/Shanghai）
- **调研对象**：用户提出的六条论断（Strata 项目属性、PR #9075、实测数据、平台支持、`lnl` 构建、Arc 130V 适配性）
- **调研方法**：GitHub API（仓库元数据 / PR 正文与评论 / release 资产清单）+ 上游仓库 main 分支文档原文（README、INTEL_ARC.md、INTEL.md、HOW_IT_WORKS.md）+ 本仓方案文档/CHANGELOG 对位。**全部论断均可溯源到上游一手文本**；未做本机复现（本机为 275HX/ultra1，非靶机）。
- **对位文档**：[LunarLake_IntelUltra_Qwen4_NPU_GPU_整体调研评估方案.md](<LunarLake_IntelUltra_Qwen4_NPU_GPU_整体调研评估方案.md>)（下称"方案"）、CHANGELOG.md「升级」条目（§13.1 已登记 DFlash 2 preview 为 P3 候选参照）。

---

## §1 结论速览

| # | 原论断 | 判定 | 一句话依据 |
|---|---|---|---|
| 1 | Strata（MIT）自研 ggml 分支 + SYCL 后端 | ⚠️ **部分成立，表述需修正** | MIT ✅、SYCL 后端 ✅；但 Strata 是**独立自研引擎**，llama.cpp/ggml 只是 vendored 部件（`engine/third_party/ggml`），**不是 ggml 的分支/fork** |
| 2 | PR #9075 实现 DFlash2 BF16 KV ring（40.4→20.2 MiB） | ✅ **成立，且已随正式版发布** | 不止是 PR：维护者已集成进 **v0.2.37（strata-q4-lite 0.1.89，2026-12-21）**并"closing as shipped"，release notes 致谢在案 |
| 3 | Win11 + 258V/Arc 140V + Qwen4-35B-A3B UD-IQ2_XXS + DFlash2 实测 +2.9%–4.0% decode | ✅ **成立（逐任务数字可复核）** | 同二进制 A/B：T2 +3.0%、T3a +3.3%、T3b +2.9%、T4 +4.0%；**T1 为 0%（40.9 vs 40.9）**；16/16 评测通过；`STRATA_DF2_KV_BF16=0` 可回退 |
| 4 | Intel Arc 正式支持仅 Linux | ❌ **不成立（过时）** | Intel Arc 自 **0.1.40.2 起为官方平台**，README 硬件表明写 **Windows & Linux**；`strata-inkling` 原生 Windows 构建有文档，q4-lite 有 `windows-x86_64-sycl` 官方包（0.1.89 起） |
| 5 | Windows Lunar Lake iGPU 属 PR 级构建（`-DSTRATA_SYCL_AOT=lnl`），非官方正式支持 | ⚠️ **部分成立** | `lnl` 是真实构建目标且被官方集成构建/QA 使用；但官方文档 AOT 目标清单只列 `bmg-g31`/`bmg-g21`，官方 feed 的 windows-sycl 包是否含 `lnl` **文档未载 → 待真机/feed 核实**。Windows LNL iGPU 的实测证据确实全部来自**已合并的社区 PR**（#9075、#9429、#4712） |
| 6 | `lnl` 构建"最接近你的 Arc 130V" | ✅ **合理推断** | Arc 130V（7×Xe2）与 140V（8×Xe2）同属 Lunar Lake Xe2-LPG 架构族，`lnl` AOT 目标覆盖该架构族；140V 实测是 130V 可得的最接近官方邻近证据（核数差异只影响吞吐，不影响内核路径） |

**总评**：原方案对 PR #9075 的技术描述**基本准确**，但有两处需要更新认知——
1. **BF16 KV ring 已经不是"PR 级"，而是 v0.2.37 起的正式特性**（默认开启，`STRATA_DF2_KV_BF16=0` 回退 FP32）；
2. **"Intel Arc 仅 Linux"已过时**——Windows 原生 SYCL 双平台都有官方支持；真正"仅社区证据"的是 **Windows + Lunar Lake 核显（iGPU）**这一组合，且其证据（#9075）已被官方合入并发布。

---

## §2 逐项核实

### 2.1 项目实体与许可（论断 1，MIT 部分）

- 仓库：[Niko1221/Strata](https://github.com/Niko1221/Strata)，C++，**MIT License**（API `license.spdx_id: MIT` 确认），创建于 2026-09-24，截至调研日 **69,430 stars / 7,824 forks**，最近推送 2026-12-25（日更节奏）。定位："Big AI models on any consumer hardware: one-click install for Windows / Linux / Mac."
- README 硬件支持表（main 分支原文）：

  > **Intel Arc Pro B70 / B-Series** · Maxsun · **Windows & Linux** → Intel setup (docs/INTEL_ARC.md)

### 2.2 "自研 ggml 分支"的准确表述（论断 1，需修正部分）

上游文档三处原文：

1. [HOW_IT_WORKS.md](https://github.com/Niko1221/Strata/blob/main/docs/HOW_IT_WORKS.md) Credits/License 节：
   > "Built with parts of [llama.cpp / ggml](https://github.com/ggml-org/llama.cpp) (MIT)."
   > "A few parts carry their own licenses: `engine/third_party/ggml` (MIT, llama.cpp / ggml)…"
   > CPU 侧 i-quant 内核："AVX-512 / AVX2 kernels, **ggml's for the i-quants**."
2. [INTEL.md](https://github.com/Niko1221/Strata/blob/main/docs/INTEL.md)：
   > "Strata's engine is CUDA. On an Intel Arc it runs as **Strata's own engine ported to SYCL** (`sycl/`)… **Everything Intel-specific lives in `sycl/`; no shared upstream file is changed.**"
   > "**llama.cpp's SYCL backend runs the same GGUF at about a third of the speed.**"（0.1.31 时代 B70 对照，量级参考）
3. 社区 PR 惯例（如 #11060 正文）：贡献者需跑 `check_no_ggml.py --sources` 证明新增代码**不带 ggml/llama.cpp/MMQ 出处措辞**（cleanroom 纪律）。

**结论**：Strata = 独立自研引擎（CUDA 优先），ggml/llama.cpp 以 `engine/third_party/ggml` vendored 部件形式存在（CPU i-quant 等），SYCL 后端为自研移植。**"自研 ggml 分支"应改述为"自研引擎 + vendored ggml 部件 + 自研 SYCL 后端"**。对本方案的意义：Strata 的 DFlash2 内核代码与你们钉住的 llama.cpp 分支（`abb76ab` + ggml-openvino overlay）**不同源、不可直接 merge**，只能作为设计参照或移植对象（§4.1）。

### 2.3 SYCL 后端（论断 1，成立部分）

- [INTEL_ARC.md](https://github.com/Niko1221/Strata/blob/main/docs/INTEL_ARC.md) 原文：端口由 maxfridbe 在 **#423** 完成，代码在 `sycl/` 与 `engine/src/inkling2/sycl/`；**"Intel Arc is an official platform since 0.1.40.2"**；维护者实测卡为 Arc Pro B70（32 GB）、2× Arc Pro B65、Arc A750（8 GB），其余卡为社区报告。
- 构建要求：oneAPI DPC++（icx/icpx **2026.1+**，2025.3 不行）、oneMKL（约 5 GB，可 `-DSTRATA_SYCL_NO_ONEMKL=ON` 免装）、cmake 3.24+、ninja。
- Linux 发布路径：signed feed 下载 `linux-x86_64-sycl` 引擎包，首启从 SPIR-V JIT（A 系无 FP64）；`setup.sh --backend sycl` 一键。

### 2.4 PR #9075 本体与"已发布"状态（论断 2、3）

**PR 元数据**（[Niko1221/Strata#9075](https://github.com/Niko1221/Strata/pull/9075)）：

| 项 | 值 |
|---|---|
| 标题 | **[Engine] SYCL: implement DFlash2 BF16 KV ring** |
| 作者 | @persano（fork：persano/Dangerous-Strata，"RTX 3090 sm_86 CUDA + Intel Arc 140V SYCL"） |
| 创建 / 关闭 | 2026-12-09 / **2026-12-21（closed，`merged_at: null`）** |
| 规模 | 1 commit，**+86/−15，3 文件** |
| 关闭方式 | 维护者 Niko1221 评论（[#issuecomment-7922457062](https://github.com/Niko1221/Strata/pull/9075#issuecomment-7922457062)）："Your PR #9075 has been integrated into **Strata v0.2.37** (strata-q4-lite 0.1.89) and verified across our multi-hardware QA gates. You are credited in the v0.2.37 release notes — **closing as shipped!**" |

**机制**（PR 正文摘要）：SYCL 后端 `df2_bf16_ring_supported()` 原返回 `false`，DFlash2 KV ring 停留 FP32（Qwen4-35B-A3B `q4_lite` 几何 / 5 层 drafter，**40.4 MiB**），相对 CUDA 路径 KV ring 显存与带宽翻倍。PR 实现 `df2_kv_ring_bf16()` / `df2_attention_bf16()`：`engine/sycl/src/kernels/cuda/dflash2.dp.cpp` 将 `df2_attention_impl<RingT>` 模板化（float / uint16_t，经 `bf16_bits.hpp` 解包 `ushort4`），`engine/sycl/{include,src}/core/dflash2.{hpp,cpp}` 在 `ring_bf16_` 激活时按 2 字节/元素分配 `kring_`/`vring_`。**ring 40.4 → 20.2 MiB（−50%）**；`STRATA_DF2_KV_BF16=0` 精确恢复 FP32 旧布局（向后兼容）。

**PR 作者实测**（Windows 11 x64，Core Ultra 7 258V / Arc 140V，驱动 32.0.101.9175；构建 `-DSTRATA_GEOMETRY=q4_lite -DSTRATA_SYCL_NO_ONEMKL=ON -DSTRATA_SYCL_AOT=lnl`；模型 Qwen4-35B-A3B **UD-IQ2_XXS**；`--max-context 65536 --kv k8v4 --spec 4 --suffix-draft 4 --draft dflash2 --draft-tap block-input`；同二进制 A/B）：

| 任务 | BF16 ring | FP32 ring（`=0`） | 变化 |
|---|---|---|---|
| Ring 显存 | **20.2 MiB** | 40.4 MiB | **−50%** |
| T1（Python，短） | 40.9 tok/s | 40.9 tok/s | **0%** |
| T2（4.5K 上下文） | 38.0 | 36.9 | **+3.0%** |
| T3a（工具调用） | 31.1 | 30.1 | **+3.3%** |
| T3b（工具第二轮） | 39.4 | 38.3 | **+2.9%** |
| T4（SQL） | 42.1 | 40.5 | **+4.0%** |

6 任务 harness 两臂均 6/6 通过、输出长度一致（T1=388、T2=875、T4=566、T5='Red'）；16 任务 greedy 工具+推理评测 **16/16**（8/8 工具、8/8 推理、0 JSON 错误、0 泄漏 XML）。

**PR 自报的边界**（对方案很重要）：
- 作者未跑：Linux SYCL 构建、离散 Arc（A770/B60/B70）——后者由社区补上（下段）；该 Windows 构建 `-DSTRATA_SYCL_PARITY=OFF`，**SYCL parity 测试二进制未跑**。
- 实现限制：**标量/向量 `ushort4`→`float4` 解包，无 XMX/DPAS 路径**（与 FP32 同算法）——收益上限受此约束。

**第三方复验（Linux + 离散 Arc Pro B70）**（@seekingtw，[评论](https://github.com/Niko1221/Strata/pull/9075#issuecomment-7674955775)）：在 #9199+#8930 之上干净 cherry-pick，icpx 2026.1.1 构建通过；Qwen4-35B-A3B UD-Q4_K_M + RadixArk/Qwen4-35B-A3B-Dflash2（q4_0 pack，`--draft-conf 0.4`，128K，`strata bench --suite standard-v1`）：

| 指标 | 基线 | +PR #9075 | 变化 |
|---|---|---|---|
| short decode | 134.3 tok/s | 135.3 | +0.7% |
| 4K decode | 116.9 | 116.5 | −0.3% |
| 16K decode | 104.4 | 104.9 | +0.5% |
| 工具调用 T1–T4 | 142.2 / 88.8 / 84.6 / 99.2 | 144.1 / 100.2 / 95.8 / 105.1 | **+1.3% / +12.8% / +13.2% / +6.0%** |
| 总时长 / sanity | 1m22s / 11/12 | 1m20s / 11/12 | — |

→ **结论**：BF16 ring 在离散 Xe2（B70，Linux）同样可构建、可运行，工具类负载收益显著、纯 decode 收益温和；"+2.9%–4.0%"是 **Lunar Lake iGPU 上工具/SQL 类任务**的区间，不应外推为所有负载的普适增益（T1 为 0%、B70 4K 为 −0.3% 即为反例）。

**正式发货证据**：[v0.2.37 release](https://github.com/Niko1221/Strata/releases/tag/v0.2.37)（2026-12-21）下载表含 **`strata-q4-lite-0.1.89-windows-x86_64-sycl.tar.gz`（58,768,076 B）**；release notes 致谢节明列 "@persano — 14 PRs across CUDA, SYCL, and Serve including … **SYCL DFlash 2 BF16 KV ring (#9075)**, SYCL Windows UMA expert cache (#9429) …"。同版 Intel Arc 节还记录："Windows Arc B580 (bmg-g21) enabled (#9135)"、"1,754/1,754 bit-exact lossless DFlash 2 parity across all 5 models"、C1–C64 240/240 PASS。

### 2.5 "Intel Arc 正式支持仅 Linux"——不成立（论断 4）

上游一手文本：

1. INTEL_ARC.md 标题即 **"Intel Arc on Linux and Windows"**；"Intel Arc is an official platform since 0.1.40.2"。
2. README 硬件表：Intel Arc Pro B70 / B-Series · **Windows & Linux**（Maxsun 为硬件合作方）。
3. INTEL_ARC.md Windows 节：`strata-inkling`（`engine/src/inkling2`）**原生 Windows 11** 构建（VS2022 Build Tools + oneAPI icx 2026.1+，`-DSTRATA_SYCL_NO_ONEMKL=ON`，`-DSTRATA_SYCL_TARGETS=spir64,intel_gpu_bmg_g21,intel_gpu_bmg_g31`），DFlash 2 经 `STRATA_INK_DRAFTER=dflash2` + `--draft dflash2`；并有 B70 Windows 全档实测表（SQ-20/GSQ-RCO/UD-Q4_K_XL，4K–128K，lossless 与 `--turbo` 两档）。
4. 同节 Note："`windows-x86_64-sycl` packages **both `strata-engine.exe**（tools/packaging/build_sycl_windows.py）**and `strata-inkling.exe` natively on Windows 11 without Docker or WSL2**."
5. v0.2.37 起 q4-lite 有官方 `windows-x86_64-sycl` 包（见 §2.4）。

**原论断的合理内核**（需保留的 nuance）：
- 维护者官方 QA 矩阵以 **Battlemage 离散卡**为中心（B70/B65/A750；Linux 为主）；**Windows B580（bmg-g21）为社区贡献启用（#9135），文档明言"not yet measured on a G21 card on Windows"**。
- **Windows + Lunar Lake 核显（iGPU）组合**的实测证据来自社区 PR：#9075（BF16 ring，persano，140V Windows）、#9429（SYCL Windows UMA expert cache，persano）、#4712（Windows UMA 规划）——**三者均已合入正式发布**，但都不是维护者自己的硬件。
- INTEL_ARC.md "Tested cards" 节的 "Not tested by anyone" 行仍列着 "engine/sycl (strata Qwen engine) natively on Windows … integrated Intel GPUs other than the Arc B390"——**该行与 #9075 的 Windows LNL 实测相矛盾，疑为陈旧文本**；按本方案"真机实测优先于文档"的纪律，应以靶机/ feed 实测为准，不得直接引用该行下结论。

### 2.6 `lnl` AOT 目标与 Lunar Lake 核显路径（论断 5、6）

- `-DSTRATA_SYCL_AOT=lnl` 为 PR #9075 验证构建实参，且被维护者集成 QA 采用 → **`lnl` 是真实存在的构建目标**。
- 但官方文档的 AOT 目标清单只有 **`bmg-g31`**（Pro B70/B65）与 **`bmg-g21`**（B580/B570/B50/B60）；INTEL_ARC.md "Qwen4-35B-A3B (strata-q4-lite) on Windows" 节明言：Windows SYCL 包**预编译、无 SPIR-V 回退，"only starts on a card it was built for"**；0.1.78 包覆盖 bmg-g31，0.1.79 起加 bmg-g21（社区、Windows 未实测），"A-series cards stay on the 0.1.74 package; **a card the package does not name is never offered it**"。**文档未载 feed 包是否已含 `lnl`** → 列为待核实项（§4.4 步骤 1）。
- **核显（UMA）路径**：INTEL_ARC.md "Integrated Arc GPUs: Lunar Lake (Xe2) and Panther Lake (Xe3)" 节——LNL 的 Arc 140V/130V 与 PTL 的 Arc B390 无独立显存，引擎在 **Linux（#6448）与 Windows（#4712）均按"系统与 GPU 单一内存池"规划**（`STRATA_UMA`、`STRATA_UMA_HEADROOM_GIB`：Linux 默认 6 GiB、Windows 8 GiB 地板；Windows 另有 `STRATA_UMA_PREFILL_BORROW=1` 覆盖精确 owned prefill 缓冲）。注意："**`./setup.sh --backend sycl` still stops at built-in graphics, so such a GPU runs from a run config written by hand**"——核显即使 Linux 也要手写 run config。
- **130V vs 140V**：同属 Lunar Lake Xe2-LPG 架构族（130V = 7×Xe2，随 228V/236V/238V 档；140V = 8×Xe2，随 258V/268V/288V 档）。`lnl` 目标覆盖架构族；140V Windows 实测（#9075）是 130V 可得的**最接近证据**，核数差异只按比例影响吞吐、不改变内核路径——此条为**合理推断**，靶机终值仍须按方案 P0 纪律实测。

### 2.7 版本时间线（供方案引用时锚定版本）

| 时间 | 版本/事件 | 与本题相关 |
|---|---|---|
| 0.1.31 时代 | INTEL.md 历史测量 | Strata SYCL ≈ llama.cpp SYCL 同 GGUF **约 3× 速度**（B70 对照） |
| **0.1.40.2** | — | **Intel Arc 成为官方平台** |
| 0.1.78 / 0.1.79 | q4-lite Windows SYCL 包 | AOT 覆盖 bmg-g31 / 加 bmg-g21（社区） |
| **v0.2.37（2026-12-21）** | **strata-q4-lite 0.1.89** | **#9075 BF16 KV ring 发货**；#9429 Windows UMA expert cache；#10459 DFlash2 selector 默认升级（见 §4.2）；B580 Windows 启用（#9135） |
| v0.2.43 / **v0.2.44（2026-12-25，最新）** | engine 0.1.96 | release 资产**仅 NemoChonk 引擎包**（cuda/hip/sycl/metal 全平台）；notes 明言 "All other model families — … **Qwen4** … — remain untouched" |
| 待核实 | — | v0.2.38–42 是否发布过更新 q4-lite 包、cumulative `strata-feed.json`（87.8 KB，v0.2.44 附件）中 q4-lite 当前版本与 windows-sycl 目标清单——**本机网络抓取受限，未核**；以靶机 `strata update --check` / feed 为准 |

---

## §3 与 WangCai 2.0 方案的对位

### 3.1 两套栈的关系：参照，不是合并

- 方案栈：钉住 llama.cpp `abb76ab`（2026-10-29）+ ggml-openvino NPU overlay（96 文件）+ OV 2026.5.1；基线已含 `qwen4exp`/`qwen3next`/**dflash** 架构枚举与 **DFlash 2 投机解码 preview（CPU/GPU）**（CHANGELOG「升级」条目；方案 §13.1 已登记"DFlash 2 是 P3 候选参照"）。
- Strata 栈：独立引擎（§2.2）。其 DFlash2 BF16 KV ring 是 **Strata 自己的 SYCL 内核实现**（5 层 drafter 的 `kring_`/`vring_` + attention 模板化），与 llama.cpp 的 DFlash 路径不同源。
- **可借鉴的是设计与纪律，不是代码**：
  1. draft ring K/V 降 BF16（−50% 占用）+ attention 侧 BF16 解包的同构改法；
  2. **同二进制 A/B + 环境变量回退开关**（`STRATA_DF2_KV_BF16=0/1`）的验证形态——与方案 §6.2/§16.3 的 KL 门、交错纪律同构，可直接套用到你们 DFlash2 preview 臂的验收；
  3. "输出长度逐任务对齐 + greedy 评测 16/16" 的 parity 报告格式；
  4. 收益分任务报告（T1 0% vs T4 +4.0%）——避免把区间当普适值写进方案。
- 方案 §5.2 已有论断"Strata 的 CUDA/HIP parity 不可直接迁移到 Intel Arc"——本次核实**加强**该论断：连 Strata 自己的 SYCL parity 测试在 #9075 的 Windows 构建上都未跑（`STRATA_SYCL_PARITY=OFF`），跨后端 parity 一律真机重测。

### 3.2 对 32 GB UMA 靶机（228V/288V，Arc 130V/140V）的具体含义

1. **ring 显存减半的价值在 UMA 上缩水**：32 GB UMA 下"显存"即系统 RAM，40.4→20.2 MiB 的容量意义有限；**真正的收益是每 draft round 的内存带宽减半**（PR 正文口径：doubling … memory bandwidth on every draft round）。方案 §2.1.2 的带宽敏感项（NPU/iGPU 融合 verify）与此同向。
2. **#10459（v0.2.37）与 UMA 直接相关**：DFlash2 selector 在 **≥16 GB 离散卡与 UMA** 默认全精度 **BF16 selector**（接受率 +4.2 pp、decode +7%），仅 ≤12 GB 紧卡用 Q4_0 selector——你们的 32 GB UMA 靶机落在 BF16 selector 默认档。若走 Strata 对照臂，这一项与 BF16 KV ring 是**两个独立开关**，A/B 时须分开记录。
3. **draft 源对位**：PR 实测用 `--draft dflash2 --draft-tap block-input --suffix-draft 4`；方案靶机终裁的 n-gram（Q8_0 档硬链 `-00002-of-00002`）与 blk.40 MTP 是另外两个 draft 源。若引入 DFlash2 臂，三者对照应同 harness、同 KL 门。
4. **KV 口径**：PR 用 `--kv k8v4 --max-context 65536`；INTEL.md 提示 `--kv k8v4` **不支持 KV streaming**（KV 全留 VRAM，挤压专家镜像）——UMA 上这与方案 §6 的 KV 流式/驻留决策直接冲突，引入前须按靶机 RAM 预算重算。

### 3.3 Arc 130V 的安装路径（若真机走 Strata 对照臂）

- **Windows**：官方 feed 的 q4-lite windows-sycl 包为 AOT、按卡编译；`lnl` 是否在册**待核**（§2.6）。若不在册，复现 PR 路径即源码构建：VS2022 + oneAPI icx/icpx 2026.1+，`-DSTRATA_GEOMETRY=q4_lite -DSTRATA_SYCL_NO_ONEMKL=ON -DSTRATA_SYCL_AOT=lnl`（PR 实参，已被官方 QA 采用）。
- **Linux**：核显走 SPIR-V JIT（无需 AOT）+ UMA 单池规划（#6448）；但 `setup.sh --backend sycl` 对 built-in graphics 直接 stop，**须手写 run config**（INTEL_ARC.md 原文）。
- 核显监控口径：Level Zero integrated flag 下无独立 VRAM，总量=`MemTotal`、占用=fdinfo `gtt`/`system`（INTEL.md Monitor 节）——靶机遥测脚本须按此口径，勿沿用离散卡假设。

### 3.4 建议的核实步骤（对齐方案 P0"真机枚举"纪律）

1. **feed/版本核实**（靶机或本机任一台）：`strata update --check` 或直接取 v0.2.44 附件 `strata-feed.json`（sha256 `ebf6cd0a…`），查 q4-lite 当前版本号与 `windows-x86_64-sycl` 包的 AOT 目标清单是否含 `lnl`/LNL device id（8086:64xx）。
2. **设备枚举**：`strata doctor --live` + Level Zero `sycl-ls`，确认 Arc 130V 以 integrated/UMA 形态被识别（记录 `STRATA_UMA` 自动判定结果）。
3. **A/B 复现**：同二进制 `STRATA_DF2_KV_BF16=1` vs `0`，跑方案既有 6 任务 harness + greedy 评测；记录 ring 显存、逐任务 tok/s、输出长度一致性（照 §2.4 表格式入册）。
4. **parity 补测**：PR 作者未跑的 `-DSTRATA_SYCL_PARITY` 内核测试在靶机开启重跑（140V 证据缺这一环，130V 更须补）。
5. **selector 分臂**：#10459 的 BF16/Q4_0 selector 与 BF16 KV ring 分开 A/B，避免归因混淆。

### 3.5 风险与未决项

| 项 | 状态 | 处置 |
|---|---|---|
| feed 中 q4-lite 当前版本与 lnl 覆盖 | **未核**（本机抓取受限；v0.2.38–42 资产清单未取全） | §3.4 步骤 1 |
| INTEL_ARC.md "Not tested by anyone" 行与 #9075 矛盾 | 疑陈旧 | 以真机实测为准，文档行不作结论依据 |
| #9075 parity 测试未跑（Windows 构建 PARITY=OFF） | 已登记 | 靶机补跑（§3.4 步骤 4） |
| BF16 ring 为标量解包、无 XMX/DPAS | 实现上限 | 关注上游后续 PR（如 persano #9876 BF16 TC HC read 一类矩阵路径化）是否跟进 ring 的 XMX 化 |
| 本仓引用的 `E:\DTXY\TongYi-Lite\third_party\strata`（方案 §5.1/§5.2 引用其 `docs/QWEN4_35B.md`） | **不在本机**（D 盘工作区无此路径） | 本地 Strata checkout 在另一台机/旧盘；如需本地核 `lnl` 目标与 ring 代码，clone `Niko1221/Strata` ≥ v0.2.37 或回到原机 |
| Strata 上游 `docs/QWEN4_35B.md` §13（DFlash2 through the server / tap 配置） | 未逐行核（本次仅经 INTEL.md 引用定位到该节） | 方案引用该节时按上游 main 现文复核 |

---

## §4 来源清单

1. 仓库元数据：`api.github.com/repos/Niko1221/Strata`（MIT、stars/forks、创建时间、推送时间）
2. PR #9075 正文/元数据：github.com/Niko1221/Strata/pull/9075（标题、+86/−15、closed 未 merge、验证环境与逐任务数据、Limits）
3. PR #9075 评论：#issuecomment-7674955775（seekingtw，B70 Linux 复验）、#issuecomment-7684206181（persano 致谢）、#issuecomment-7860131905（ping）、#issuecomment-7922457062（Niko1221 "closing as shipped" → v0.2.37）
4. v0.2.37 release：github.com/Niko1221/Strata/releases/tag/v0.2.37（strata-q4-lite-0.1.89 资产表、@persano 致谢、Intel Arc 节、#10459、#9135）
5. v0.2.44 release：github.com/Niko1221/Strata/releases/tag/v0.2.44（engine 0.1.96、仅 NemoChonk 包、"Qwen4 … remain untouched"、strata-feed.json 87,840 B）
6. README（main）：github.com/Niko1221/Strata（硬件表 Windows & Linux、Qwen4 包表、MIT）
7. docs/INTEL_ARC.md（main）：官方平台 0.1.40.2、#423 端口、Windows 节、Integrated Arc GPUs 节、"Not tested by anyone" 行、Qwen4 Windows AOT 包说明
8. docs/INTEL.md（main）：自研引擎 + sycl/ 隔离、llama.cpp SYCL ≈ 1/3 速度、AOT 目标表、UMA 开关表、Monitor 核显口径
9. docs/HOW_IT_WORKS.md（main）："Built with parts of llama.cpp / ggml (MIT)"、`engine/third_party/ggml`、"ggml's for the i-quants"
10. releases?per_page=15 API 资产抽取：v0.2.43/v0.2.44 仅 nemochonk/control 引擎包（本机 Select-String 提取）
11. 本仓：docs/LunarLake_IntelUltra_Qwen4_NPU_GPU_整体调研评估方案.md §5.1/§5.2/§13.1/§13.2；CHANGELOG.md「升级 —— OpenVINO 2026.4.1 → 2026.5.1」条目（DFlash 2 preview、基线 abb76ab 含 dflash 枚举）

*调研人：lead（root agent）；全部外部论断以 GitHub 一手 JSON/文档原文为准，未采用二手转述。*
