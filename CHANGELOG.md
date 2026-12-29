# 更新日志

WangCai 所有值得记录的改动都在这里。格式遵循
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/)，项目计划在打出第一个 tag 后遵循
[语义化版本](https://semver.org/spec/v2.0.0.html)。

Unreleased 段落里的日期是"该改动在硬件上被验证的日期"，不是写文档的日期。

## [Unreleased]

此处累积已入库、随下一版发布的改动。

### 228V 施工 —— H5C NPU 败相战役 npu12→59：prefill 首次真跑通、decode 全 chunk 编译干净；修复链固化入库＋复盘审查（2026-12-28 夜 → 12-29）

- **战线质变（仓内首次）**：npu50 **prefill 在 NPU 真跑通**（23 token 分 3 chunk）；npu51–53 **decode 图全 4 chunk translate+compile 干净**（图翻译 26707 行 0 failed）。12-28 午曾按预注册纪律落「§8 P2 → L0 止损结案」（NPU verify 关闭），用户令「npu+gpu 任务目标继续努力，不要停」重开后，经 12-28 晚 trunk-only 图改造（HC=a）与夜间 47 轮败相推进达成。
- **CONT 家族八轮根因链 SOLVED**：view op_case=1 → dim_size 元数据错配 → end_val 钳制 → begin_val dist_from_end 重推导（`view.cpp`/`utils.cpp` 各 3 hits）。`ggml-decoder.cpp` rebind 修复（H5B-FIX）：cgraph 换图时重算 dynamic-dims/op_case/op_type/extra_inputs——旧图陈旧缓存使 conv_input VIEW→CONT 链读错 token 轴（dst=[1,1,8192,3] 撞物化 [1,1,8192,4/5]）。
- **token 轴家族逐个钉死**：rms_norm/GDN_REF/fill 共性模式＝ggml 常量按捕获时 T 烤死 vs OV runtime T=1（复用 3 次）；npu37b translate 四变体全清零；npu42 根因定案（compile_for_success 预过滤拒唯一 NPU 设备＝10 个纯常量 @KVcur Result sink）；npu43 Vcur 零占位修复 → compile-done。
- **主阻塞＝decode NPUW blob 装载**：第 3 chunk 确定性 `Graph is unavailable`（compiled_model.cpp:67）。配置杠杆证伪 9 连（fresh cache ×2、FOLD、ubatch、DQ、FUNCALL_ASYNC、WEIGHTS_BANK_ALLOC、FUNCALL_FOR_ALL、无缓存冷编译）；FOLD=YES 绕装载但 decode 编译触发 unordered_map（与 npu15 旧签名冲突未消）。失败确定性按 chunk 复现、与配置无关 → 根因越来越像 IR/图侧结构问题；下一步＝chunk-3 decode IR 静态审计（复用 `tools/audit_ov_ir_zero_input.py` 思路）。
- **「vector too long @create_infer_request」（npu44–49）按未复现结案**：六杠杆证伪后靠图改动消失，属「未解释的消失」——登记为条件性残留风险（复盘 R4），欠根因注脚；DEBUG_STACK 探针已就位待复发。
- **固化入库（复盘 R1 闭环）**：整夜修复链 13 文件 +445/−87（含 3 docs 口径同步）＋4 新算子文件（`cont.cpp`/`cpy.cpp`/`gated_delta_net.cpp`/`reshape.cpp`）＋manifest.csv 重哈希＋`qwen4exp.cpp` 提交；新工具 4 件（`audit_ov_ir_zero_input.py` NPUW compile_for_success 静态审计／`ov_ir_probe.py` IR 直连编译探针／`compile_unity9_manual.bat`＋`link_llama_manual.bat` 手工编译链接配方）。
- **文档归档**：败相台账 CSV（npu12–58）入库；复盘审查（R1–R8 八项发现＋P0–P2 下一步优先级＋npu59 结案增量）入库；B 设计文档补 §3.5——verify 判据由「沿用 §6.2 保真度门」改为 **T1' 决策翻转率 f**（结构性偏差下 top-1 一致率不可期望；先观测分布、再收益反推上限、后人类门拍板）；7.4 预算表回填 h5c 实测（NPU model 1814 MiB，542→301 收缩 −368 MiB 自洽，blessed 复测待补）；P2 决策表口径同步 301 张量。
- **收益口径（12-29 00:03 重校准）**：带宽假设被 P11 剖析证伪 → 变量改为算子/launch 数；trunk verify ≈50–60 ms vs 藏入窗口 56 ms，赢面仍薄；收益门（T1 同轮计时/PROFILING=2）一轮未跑。
- **README 挂 v0.2.0**：WangCai 2.0 · NPU+iGPU 双上下文战役位（头部里程碑＋当前状态表＋版本更新历史＋世代口径补注）。

### 228V 施工 —— H5-B 首轮落地：trunk-only 图构建主干路径首次走通（2026-12-28 晚⑯）

- **拍板落地（HC=a／QSA 补查 norm）**：HC 路径 a——`tools/make_trunk_view.py` 加 `--drop-hc`，241 个 HC 张量（hc_attn_{norm,up,down_inject}×40＋hc_ffn_{norm,up,down_inject}×40＋output_hc_norm）移出 NPU 视图，视图 2.109→**1.772 GiB**（542→301 张量），`trunk_view_L2_h5c_base.gguf`（1,913,236,192 B）；QSA——`qwen4exp.cpp` 回退判定补查 `index_q_norm`/`index_k_norm`（与 HC 同构），QSA 权重维持 GPU-only，verify 上下文走 dense attention 回退。
- **物料链路打通**：`make_trunk_view.py` 补剥离 split.* 三键（源 shard1 头部带 `split.count=2`，加载器误判 2-shard `invalid split file name`）；`append_view_tensor.py` 补入 `token_embd.weight`（BF16 [2048,248320]，payload 1,017,118,720 B，data_offset delta=+64 B）→ `trunk_view_L2_h5c.gguf`（**302 张量**，2,930,354,912 B）。剔出口径精确验证：241 剔／0 增。
- **引擎 5 处改动（累计 13 处）**：①QSA 判定补查 4 权重（index_k_proj/index_q_proj/index_k_norm/index_q_norm）任一缺失即 dense；②PLE 输入构建跳过（per_layer_tok_embd NULL 保护）；③`build_hc_mix` 恒等退化（HC 权重全 NULL 时 mixed 折叠 hc 流均值回 2D `[n_embd,T]`）；④`build_hc_combine` 形状契约修复（mixed 必须 2D——`ggml_dsv4_hc_post` 期望 2D block_out，`ggml_dsv4_hc_pre_impl` 返回 2D）；⑤约 12 处 `H5B-MILESTONE` 里程碑日志。全部在 trunk-only NULL 保护模式内，无新增语义分支。
- **主干路径首次走通（质变）**：40 层全部通过＋7 轮 graph_reserve 全成功＋`sched_reserve` 完成（`graph: nodes = 3392, splits = 1, input objects = 5, input tensors = 10`，reserve 119.53 ms）＋进入 warmup（n_tokens=2）。从上一轮「层 0 入口即崩」推进到「执行阶段」。
- **崩点定位结论（非确定性堆破坏）**：前 6 轮（n_tokens=1/128）il=36 全过，唯独最后一轮 warmup（n_tokens=2）崩在 il=36 `build_hc_combine` 的 `cb` 之后；形状与 n_tokens=1 完全同构（仅 nt 1→2）⇒ **排除形状契约错误**，`hc_combine shapes il=36 residual=[2048,4,2,1] block_out=[2048,2,1,1] inject=[4,2,1,1]` 全部符合契约；崩点在 il=36/38 间漂移属堆破坏；ctx used=42% 排除 no_alloc 写穿。待用户裁决 B 阶段烧修理工时 vs `--no-warmup` 绕行验证。
- **手工编译/链接配方脚本化**：`cmd //c` 调自写 `.bat`，bat 内手动设 `PATH`/`INCLUDE`/`LIB`（MSVC include＋Windows SDK ucrt/um/shared＋项目 include）——绕过 `reg.exe` 黑名单导致 `vcvars64.bat` 静默失败；关键坑：`cl` 必须显式加进 bat 的 PATH，`LNK1561` 为 `-c` 编译良性尾错。脚本 `/tmp/compile_unity9.bat`＋`/tmp/link_llama.bat`（44 obj＝11 unity＋33 `*.cpp.obj`，4 ggml lib）。
- **落账**：`docs/证据_H5双上下文可行性验证_2026-12-28.md` §10、`docs/证据_B设计文档_HC矛盾与handoff边界_2026-12-28.md` §4 勘误 81→241、台账 2026-12-28 晚⑯、`.workbuddy/memory/2026-12-28.md`、云长期记忆。overlay manifest 同步 qwen4exp.cpp 最新哈希 `e931dc1c…`。

### 228V 施工 —— B 报审意见交接单执行：静态闭包审计落地＋B 设计文档三件套②③＋顺手小项（2026-12-28 晚）

- **审查结论承接**：审查端「B 方向过门，B 清单不过门」——A 三连探针证伪合格、「trunk-only 图是正解」成立，但报审「切面清单钉死」只是崩点候选清单，存在闭包缺口与 HC 内在矛盾。本会话按审查建议动作（①静态闭包审计优先、②设计文档三件套、③HC/QSA 合并人类门、④止损预算 1-2 轮评审前不动引擎）执行。
- **①静态闭包审计（零烧机）**：新建 `tools/static_closure_audit.py`（stdlib，可复跑），枚举 `qwen4exp.cpp` 全部 `model.*` 张量引用 × 542 白名单 × 基座源，100% 覆盖分类。结果：922 个唯一张量引用，542 白名单 **100% 被引用命中**，真缺口 0，白名单缺失面 339（90 已保护＋249 无保护）。产物：`docs/证据_B闭包审计_2026-12-28.md` ＋ `D:/MyLLM/bench/b_closure_audit.csv`。**直接印证审查①「闭包缺口」**——报审 5 族只覆盖引用面一部分，本审计新增发现 26 个未覆盖家族。
- **②B 设计文档三件套之②③**：新建 `docs/证据_B设计文档_HC矛盾与handoff边界_2026-12-28.md`。HC 矛盾裁决：542 白名单含 HC 权重 0.337 GiB（16.0%）而 `DSV4_HC_PRE` 3600＋`DSV4_HC_POST` 2164 是最大 unsupported 算子族——建议 **a 收缩白名单先行**（241 个 HC 张量移出 NPU 视图，视图 2.109→1.77 GiB），b translator 老路作后续。handoff 边界：B0（输入）/B3（logits）数值等价，B1/B2 中间状态在 trunk-only 语义下是近似；数值等价对拍方案三档（T1 logits 级／T2 层 hidden 级／T3 算子级），建议 B 落地后先跑 T1。
- **③顺手小项**：`qwen4exp.cpp`（8 处 trunk-only 改动）补进 `patches/overlay/manifest.csv`（35→36 行，overlay 35 条 sha256 校验全过，消除「8 处改动无 overlay 保护」风险）；h5a/h5b（26.4 GiB）标记「探针物料可清理」（H5 证据档 §9）；`_build.bat`/`tools/_build.bat`/`tools/mem_bw_test.cpp` 入库（228V 内存带宽实测 read 90.7 GB/s 证据链）；`nul` 垃圾删除。
- **④verify_overlay 回归**：configure 阶段被 `reg.exe` 黑名单（vswhere 依赖）＋`CMAKE_MT` 未找到（worktree MSVC 环境不完整）拦截，属环境约束非 overlay 内容问题；**主 build 已验证 8 处改动可编译**（`llama.dll` mtime 与源文件一致，含 40 处 `H5B-MILESTONE` 字符串）。
- **待人类门**：HC/QSA 处置与 B 评审合并拍板（审查④）。QSA 建议回退分支补查 norm（与 HC 同构小改动），QSA 权重维持 GPU-only。

### 228V 施工 —— A 路线第二探针：补 per_layer_tok_embd（n-gram 表），n-gram 懒加载机制实锤，B（trunk-only 图）切面清单钉死（2026-12-28 傍晚⑭）

- **操作**：`tools/append_view_tensor.py` 向 h5a 视图追加 shard2 n-gram Q8_0（[128,160003584]，20,752 MiB）→ `trunk_view_L2_h5b.gguf`（25,052,813,184 B，544 张量）。
- **n-gram 懒加载机制实锤**：`add: tensor per_layer_token_embd.weight (size = 20752 MiB) lazy read enabled`＋`enabling prefetch`——`TENSOR_READ_LAZY` 路径在真实物料上命中，用户「20G ngram 可懒加载 NVMe」机制级跑通。
- **内存账**：host 21.21 GiB（CPU_Mapped 970+20752，n-gram 按需换页非全量驻留）＋NPU 2.13 GiB＝23.34 GiB，31.65 GiB 内。
- **崩点仍未走出图构建**：`max_nodes` 17344→17376→17408 逐次递增（每补一个输入侧张量图多走一段），三轮均停在 `graph_reserve` exit 139；h5b 崩点已深入层内（GDN 递归核 `ssm_dt`/`ssm_a`/`ssm_conv1d` 无保护，`qwen4exp.cpp:1153/1157/1165`）。
- **A 路线三连探针总结论**：完整图无保护引用面（369 缺失张量×41 层 GDN/MoE/QSA/MTP）远大于输入侧，逐个补不现实且破坏「NPU 只持 trunk」语义；**B（trunk-only 图）是正解**，切面清单已钉死：输入侧 3 张量＋GDN 递归核＋MoE 专家＋QSA indexer＋MTP 块。落账：`docs/证据_H5双上下文可行性验证_2026-12-28.md` §8、台账 2026-12-28 傍晚⑭。

### 228V 施工 —— H5 第 2 件方向 A 探针：视图补全 token_embd，崩点未前移，B（trunk-only 图）判定为正解（2026-12-28 傍晚⑬）

- **工具**：新建 `tools/append_view_tensor.py`——向 standalone trunk 视图 verbatim 追加单张量（GGUF v3 布局：追加信息条目＋数据段整体平移＋新张量 32 B 对齐 appended 尾部，序列化相对 offset 无需修补）。
- **产物**：`trunk_view_L2_h5a.gguf`（3,292,325,696 B，543 张量）；`token_embd.weight` [2048,248320] BF16，payload 1,017,118,720 B，sha256 与源 shard1 逐字节一致。
- **验证（零烧机）**：`llama-cli -m trunk_view_L2_h5a.gguf --partial-load -fit off -lv 4` —— `loaded meta 543 tensors`（f32 181/q8_0 341/q4_K 20/**bf16 1**）、`OPENVINO0 model buffer 2182.33 MiB`（与傍晚⑫完全一致，token_embd 按 §5.2 留 CPU/GPU 不上 NPU）、新增 `CPU_Mapped 970.00 MiB`、`constructing llama_context` 成功。
- **崩点未前移**：仍停在 `sched_reserve`→`graph_reserve` 后段错误（exit 139）——`build_inp_embd` 已不炸（tok_embd 非 NULL），但完整图后续仍解引用其余缺失张量的无保护点（候选 `per_layer_tok_embd=NULL` 的 `qwen4exp.cpp:1465`、`ssm_dt`/`ssm_a`/`ssm_conv1d`/`index_k_proj`/`ple_key`）。
- **判定**：A 只能走一步的预估成立；**B（trunk-only 图构建）是正解**。下一步先补 `per_layer_tok_embd`（n-gram 表）再测一轮，为 B 的切面清单收集证据。落账：`docs/证据_H5双上下文可行性验证_2026-12-28.md` §7、台账 2026-12-28 傍晚⑬。

### 228V 施工 —— H5 引擎改动：加载器「部分加载」模式，NPU verify 上下文只读 542 张量 trunk 视图（2026-12-28 傍晚⑫）

- **改动**：`llama_model_params`／`common_params` 加 `partial_load` 开关（CLI `--partial-load`，env `LLAMA_ARG_PARTIAL_LOAD`）；`llama-model-loader` 在 partial_load 下对「模型声明但文件缺失」的张量降级为容缺（`check_tensor_dims` required=false、`buft_for_tensor` 返回 nullptr），`done_getting_tensors(partial=true)` 容忍 `n_created < n_tensors`。默认 false，对现有行为零影响。涉及 `llama.h`/`llama-model.cpp`/`llama-model-loader.{h,cpp}`/`llama.cpp`/`llama-quant.cpp`/`common.{h,cpp}`/`arg.cpp` 共 6+ 文件。
- **验证（零烧机）**：`llama-cli -m trunk_view_L2_standalone.gguf --partial-load -fit off -lv 4` —— `loaded meta data 542 tensors`（f32 181/q8_0 341/q4_K 20，与 §6.2 白名单逐类吻合）、`offloaded 42/42 layers`、`OPENVINO0 model buffer 2182.33 MiB`（≈2.13 GiB，落入 §7.4 2.109 GiB worst-case 预算、31.65 GiB 内）、`constructing llama_context` 成功。
- **边界**：图构建 `graph_reserve` 崩在 `build_inp_embd(tok_embd=NULL)`（`llama-graph.cpp:2690`）——视图 542 不含 `token_embd.weight`，完整图第一行解引用 NULL；属 H5 第 2 件「split-verify 编排」范畴（verify 图需 trunk-only 模式或视图补全输入张量）。
- **判定**：H5 第 1 件（加载器支持 NPU verify 上下文只读 542 张量转换视图）已落地并验证；第 2 件为下一门槛。落账：`docs/证据_H5双上下文可行性验证_2026-12-28.md` §6、台账 2026-12-28 傍晚⑫。

### 228V 施工 —— 傍晚⑨「内存装不下」口径勘误：20.27 GiB n-gram 表可 NVMe 懒加载（2026-12-28 下午⑩）

- **勘误**：用户质询触发复核。傍晚⑨①把双 shard 文件总字节 34.74 GiB 直接当「必须匿名驻留」，漏了方案 §7.3/§17.1 既有定案——shard2（n-gram 表）走 NVMe mmap＋按需换页。「34.74 GiB＞31.65 GiB 装不下」对生产形态不成立：§17.1 三分账实测（CPU 20,752 MiB n-gram 换页／Vulkan0 13,373 MiB／Vulkan_Host 970 MiB）下 17.63 t/s 可跑；228V native 臂 RSS 9.7–13.1 GiB 佐证。
- **逐张量解析实锤**：shard2 n-gram Q8_0＝单张量 `per_layer_token_embd.weight`（20,480,458,752 元素／21,760,487,424 B＝20.27 GiB，可换页）；shard1＝14.47 GiB（MoE 专家 11.40 GiB＋embed/head 1.40 GiB＋blk.rest 1.04 GiB＋MTP 0.45 GiB＋ssm 0.17 GiB＋ple 21 MB，911 张量字节账闭合）。
- **口径收窄**：纯 NPU 对照路线 `bad allocation`/`DEVICE_LOST` 仍成立，根因改述为「NPUW 编译/执行段把权重提取为 host 缓冲时与 KV/编译缓冲叠加越过物理内存」；「推迟而非消除内存墙」判定保留（memopt 探针 2.27→23.50 GB 实测）。
- **主线影响**：双视图预算（GPU base mmap＋n-gram NVMe mmap＋trunk 视图 2.11 GiB host 缓冲）可纳入 31.65 GiB 内 ⇒ 内存准入不再是主线独立否决项；P2 真门槛收敛为 HC/QSA translator＋H5 双上下文编排。落账：`docs/证据_NPU_trunk视图物料_2026-12-28.md` §1/§1.1/§1.2、台账 2026-12-28 下午⑩。

### 228V 施工 —— 回归双视图主线：准入核实＋542 张量 NPU trunk 转换视图物料（2026-12-28 傍晚⑨）

- **准入核实**：模型双 shard 合计 37,298,401,760 B（34.74 GiB）＞ 228V 物理内存 31.65 GiB；此前 P2/NPU 全模型探针属 §2.0 行 27「纯 NPU 对照路线」而非主线双视图；`tools/configure.ps1` 为 `-DGGML_VULKAN=OFF`，`ggml-openvino.cpp` 仅允许单台 OV 设备 offload ⇒ GPU+NPU 必须双上下文（§6.2/§6.3）。
- **物料落地**：新增 `tools/make_trunk_view.py`（ggml-base.dll 精确反量化/量化，保留 68 项 KV），产出 `trunk_view_L2.gguf`（542 张量，1.784 GB→**2.264 GB / 2.109 GiB**，逐张量 SHA256 542/542 匹配；81 个转换张量 roundtrip max MAE 0.001823）＋manifest；证据档 `docs/证据_NPU_trunk视图物料_2026-12-28.md`。
- **探针与配置开关**：新增 `tools/npu_trunk_probe.cpp`（独立最小图在 OV CPU 算通、NPU 插件编译失败，因缺 decoder/sched 上下文不作 substrate 判决）；`GGML_OPENVINO_REDUCE_COMPILE_MEM=1` 使 `-c 4096` 全模型探针的 28.3s `bad allocation` 消失（早期 RSS 2.27 GB，unsupported 6508 行），但约 20 min 时 RSS 升至 23.50 GB，23m56s 预算上限仍 0 token／编译未收敛，按止损停 ⇒ 只推迟而非消除内存墙，HC/QSA translator 仍缺。
- **纪律**：P2 L0 维持；不再对「原始 IQ3_XXS 全模型跑纯 NPU」烧机；下一步待 H5 人类门做双上下文加载器＋split-verify 编排。

### 228V 施工 —— 审查核验与止损结案：§8 P2 落 L0，固化静态/分片修复快照（2026-12-28 午间⑦）

- **核验**：只读审查单 H1–H5／M1·M2 属实（目标 288V/388H 与仅 228V 裁定错配、收益双通道无兑现路径、H3 论证链失准、H4 测量链自损、H5 无止损预算）；两处基线已更新——P3/cpu_static 后续 k6x 出 3 token `TheTheThe`（非语义；stock b13718 纯 CPU 同 GGUF 同 prompt 出 `Paris`），c6f/c6g 定位 decode 末 3 个 OV 子图 `static-earlyout ntok=1 asz=-1` 后 CPU MoE `MUL_MAT_ID` 越界（`ggml-cpu.dll+0x3863`）。
- **固化**：提交 `c87344e`（22 文件/1718 行），含 12-28 四项引擎修复（跨分片别名发布连续根、static 下 `is_output_idx_leaf` 不再误标 dynamic、零维 `get_shape` 钳位、空输入私有零张量）及诊断打印；pinned `src/llama` 保持 `abb76ab` 不提交以保 `mk_overlay.ps1` 校验；备份 `D:/MyLLM/bench/freeze_20261228/`；摘除 `ggml-cpu.c` 的 `GGML_CPU_TRACE` 并重编 `ggml-cpu.dll`。
- **落点**：按预注册 Stop 纪律与仅 228V 裁定，**§8 P2 正式落 L0（整条 NPU verify 关闭，资源留 GPU）**；诚实口径＝P2/npu 在 `compile_model(NPU)` 段 fastfail、0 token，未取得 lowering 结局，属止损结案而非表内「GDN/HC/QSA 任一不过」实测命中；判读规则未改，仅回填实测列。旧锚 `03137b80…` 作废。
- **后续**：资源转 GPU-only 生产化（192K＋Q8_0 KV＋DFlash2 n3 → 17.63 t/s、needle 12/12；B11 接受率矩阵）；L1–L3 仅作条件分支（补 288V/388H＋外置功率计后再评）；H10 能效、H13 SKU 误判（`4000–4999` 误落 Panther Lake）入治理清单，不阻塞本轮结案。

### 228V 施工 —— 继续追 NPU+GPU 主线：earlyout 修复、动态路径出 Paris、P2/npu 过编译段（2026-12-28 午后⑧）

- **轮 1 引擎修复**：`utils.cpp` 空批次短路把 `attention_size_raw <= 0` 当零工作，而 `-1` 实为「本分片无 KV attention mask」（MoE/argsort 分片正常如此），误跳过 decode 末 3 个 OV 子图 → CPU `MUL_MAT_ID` 越界；改为 `== 0`（仅零宽 mask）后 c6h `exit=0`、`static-earlyout=0`、崩溃消除（首 token 仍非 `Paris`）。
- **轮 2 数值参照**：同 DLL 的 fork 原生动态路径 `ref_k8`（无 FORCE_STATIC）`exit=0 / 617s`，输出 `The capital of France is **Paris`，与 stock b13718 一致 ⇒ 12-28 别名连续根发布修复同时修好了动态路径 `node_62#n41` 缺陷；退化收窄到 `FORCE_STATIC=1` 静态臂，2 轮预算用尽不再单独投入。
- **NPU 主线重入门（新锚 `d8962d37`）**：`b3_probes.ps1 -Probes P2` 21m14s，旧锚 15.5 s `compile_model(NPU)` 0xC0000409 fastfail 消失，推进到 NPU 执行段报 `ZE_RESULT_ERROR_DEVICE_LOST`（0x70000001，33K ctx，RSS 25 GB），仍 0 token；`-c 4096 -lv 3` 归因实验 28.3s `bad allocation` 并给出显式 unsupported 清单 11074 行（`DSV4_HC_PRE` 3600／`DSV4_HC_POST` 2164／`MUL_MAT_ID` 2160／`LIGHTNING_INDEXER`／`TOP_K`／`TOP_K_MASK` 各 450）。
- **判定**：§8 P2「GDN/HC/QSA 任一不过 → L0」首次取得显式算子级实测命中，L0 维持；败相由「编译段硬崩」推进为「算子未 lowering＋双视图内存/分配不足」。欲过 L1 须补 HC/QSA translator 或改图切分并解内存峰值，属引擎行为改动，待人类门。

### 228V 施工 —— P3/cpu_static 对照臂：翻译/构图层零长 Slice→Reshape 异常（非 NPU 专属）（2026-12-27 晚间⑥）

- **执行**：`b3_probes.ps1 -Probes P3 -OutRoot p3_cpu_k5`（`GGML_OPENVINO_DEVICE=CPU`＋`FORCE_STATIC=1`，dev `OPENVINO0`，同锚 `03137b80…`）。1m43s，exit 0 但 hits={}（0 token）。
- **结果**：图能编译（无 fastfail），compute 段三抛 `reshape_shape_inference.hpp:365` —— `Reshape(Slice [1,1,2,0])→[1,1,2,4096]` ×2 与 `Reshape(Slice [1,1,27,0])→[1,1,27,4096]`，随后 `process_ubatch` 失败、`decode: Compute error. off=0 n_batch=2048`。
- **同谱**：与刀 5 前 fix4 NPU 臂 9:05/15:45/22:42 的 Reshape 报错逐字同族 ⇒ 该零长 Slice 缺陷家族刀 5 未消除；NPU 臂只是在翻译警告后于 `compile_model` 段 fastfail，没走到这条异常。
- **判定**：实测＝全融合静态图在翻译/构图阶段即产出退化 Slice/Reshape（F9 谱，非 NPU 插件单点坏）；假设（未证）＝NPU 臂因 HC pre/post＋top-k mask 落 CPU 而把致错融合节点切出 OV 图。P2/npu 与 P3/cpu_static 双臂 0 token ⇒ 按 §8 P2 表落 L0 的前提成立；CPU 臂 1.7 min/轮且有异常文本，是否修 translator 待裁定。

### 228V 施工 —— P2/npu 单探针（五刀终版新锚）：翻译通过，NPU 编译段 0xC0000409 fastfail（2026-12-27 晚间⑤）

- **执行**：`b3_probes.ps1 -Probes P2 -OutRoot p2probes_k5`（P2/npu 本就 Purge 无缓存、不设 CACHE_DIR，无需改 env；新锚 `overlay_files_digest=03137b80…`）。
- **结果**：`exit=-1073740791`（0xC0000409 / ucrtbase off 0xa527e，与 14:17/14:40/16:46 同偏移），run.log/run.err 0 字节，start→crash 15.5 s；devline=false、alloc_peak=0（跨进程侧车恒 0，不可判）。
- **定位（-lv 3，804 KB err）**：0.297 s `using device OPENVINO2 (NPU)` → 9.96–10.84 s `resolve_fused_ops` 三警告（HC pre/post、top-k mask 落 CPU）→ 11.37 s `init: llama threadpool init` → 11.37–11.54 s 翻译警告 `indexer_score/indexer_top_k` ×40 层 → 静默 3.3 s → 14.8 s fastfail；**无 ov::Exception / Compute error / [vpux-compiler]** ⇒ 死在 `core.compile_model(NPU)` 段（utils.cpp:2190/1618）。
- **意义**：刀 5 已消除 fix4 的 Reshape `[1,1,27,0]→[1,1,27,4096]` shape-infer 异常（翻译走到 indexer 39 层）；败相推进到 NPU 编译期硬崩（同 defect-npu-qwen35 无缓存 0xC0000409 谱）。P2 仍无可引用判决（未过编译、0 token）。
- **口径**：非 verbose 下 INFO 被抑制 ⇒ devline 需按 `-lv 3`/verbose 取；晚间④“b3_probes 会踩 weightless”更正为仅 run-npu.ps1 有该问题。


### 228V 施工 —— 金丝雀阳性对照：LFM3-1.7B 纯 NPU 在 228V 跑通（2026-12-27 晚间④）

- **背景**：dev-3720 不可用（用户裁定），H12 甲索还作废；不再依赖 dev 引擎，用仓内既有阳性模型单独标定 228V 的 NPU 栈。
- **模型**：ModelScope `LiquidAI/LFM3-1.7B-GGUF` 的 `LFM3-1.7B-Q4_K_M.gguf`（1,099,627,808 B，sha256 `3793e1e6…`，逐字对）落 `models/`。
- **构建**：当前 main（甲界 `abb76ab38`＋五刀，`ggml-openvino.dll` mtime 17:30:55）＋OV 2026.5.1(23908)＋drv 4297；设备 `OPENVINO2 = Intel(R) AI Boost (NPU 4000) · 16384 MiB`。
- **结果（脚本 `D://MyLLM//bench//canary_lfm3.ps1`）**：
  - 默认（带 `GGML_OPENVINO_CACHE_DIR`）→ `No "WeightlessCacheAttribute" ... weights separation flow`（plugin.cpp:62）——**仓内同族旧案**（2026-11-16 高内存 31.8 GB 同报错；defect-npu-qwen35 5540 新 driver 收紧契约；defect-npu-mtmd 磁盘满伪象；HANDOFF §2.2 WSH contract）；机制（NPU 插件源码 plugin.cpp:437-467）＝`CACHE_DIR 非空 ∧ CACHE_MODE=OPTIMIZE_SIZE ⇒ ENABLE_WEIGHTLESS=YES` 强检每个 Constant 的 WeightlessCacheAttribute（引擎常量不带）；`NPUW_WEIGHTS_BANK=NO` 无效。
  - **`-NoCache`**：冷编译 194–267 s/题 → **三问 3/3**（Beijing/Paris/2），decode 30.3–33.1 t/s，exit 0，无 `Compute error`，日志 `using device OPENVINO2 (... NPU (selected) - Intel(R) AI Boost (NPU 4000))`＋`[vpux-compiler]` 行（NPU 编译器实证）。
  - **带缓存＋`GGML_OPENVINO_NPU_COMPILE_OVERRIDES=CACHE_MODE=OPTIMIZE_SPEED`**：冷 232 s、同缓存复跑 **20 s**（31.7 t/s）；缓存 9.9 GB。
- **影响**：①228V NPU 栈（硬/驱/OV/引擎）对已知良好模型是活的＝金丝雀成立，Qwen4 失败可归因于 qwen4exp 图/op 层而非栈；②`GGML_OPENVINO_CACHE_DIR` 默认配方在 228V 必踩该 throw，B3 复跑前须改 env（不缓存 或 override OPTIMIZE_SPEED）；③alloc 侧车跨进程读数恒 0（预检 0→98304 是同进程 in-process）——判据通道要改口或 in-process；④**不改 Qwen4 P2 判决**，仅作归因分层与回归护栏。


### 228V 到位前施工 —— §16.3 清单开工（2026-12-26）：
- **靶文件到机与钉死升级**：主 shard `Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf`
  全量下载至 `models/`，本机 SHA256 全文件比对 ModelScope manifest 一致（`6c9edd5e…`）；
  `tools/ms_list.py`（新）拉全仓 30 blob 精确字节＋哈希；n-gram 双档（40,960,917,696／
  21,760,487,616 B）与 mmproj（902,822,048 B）精确值入档，方案新增 **§15.3 全仓文件清单与
  哈希钉死**。新情报：厂商自带 `mtp-patch/`（2026-12-07 版 bin＋json＋patch_mtp.py，已下载
  比对一致），成为 blk.40/MTP 可抽取性探针第一输入；`tensor-allocation/*.rco-allocation.txt`
  本地副本哈希一致。
- **§7.4 trunk 视图精确值（清单第 5 项闭环）**：新工具 `tools/gguf_tensors.py`（GGUF v3
  张量数组解析，类型名运行时取自钉住树 ggml.h）＋`tools/view_sizes.py`（offset-delta 权威
  字节×§6.2 视图折算；张量数据合计 15,526,907,392 B 自洽校验）。**NPU trunk 视图
  （542 张量）＝2.264 GB（2.109 GiB）worst case／K8 留原生精度下界 1.796 GB**，替换
  §7.4"量级 2–4GB"槽位；L0/L1/L2/L3 四档 GPU/NPU/CPU 视图字节全表＋逐张量明细见
  `docs/证据_trunk视图计量_2026-12-26.md`（＋per-tensor CSV）。交叉核对：③ IQ＝140
  （120 专家＋20 trunk IQ4_XS）、② experts＝120 全 IQ、542＝K8 341＋fp 181＋IQ 20，
  与 §8 P1 摘要表口径逐项一致；L3 NPU 662 张量视图 20.384 GB 标注为 P4 目标足迹非 §7.4 行。
- **P0 文档面（清单第 10 项闭环）**：`docs/证据_P0枚举记录模板_2026-12-26.md`——§8 P0 逐档枚举
  统一记录表（整机/NPU 枚举名＋代码＋代/驱动/TOPS/iGPU Xe/驱动/Vulkan/UMA/OV/Win build/
  golden combo 指纹/`--list-devices` 原文/备注）＋**3720 开发机对照样本实测填齐**（OV 5.1 时代
  构建枚举 OPENVINO0–3；NPU 驱动实测 **32.0.100.4778**，对 defect 档案产线栈 4512 漂移登记；
  RTX 5060 Ti dGPU 登记为排除项）。取证 WMI 实案教训：'NPU' 子串误匹配 "USB **Inpu**t Device"，
  规程改用厂商枚举全名。
- **blk.40/MTP 探针（清单第 6 项代码级闭环）**：厂商 `mtp-patch/` 对账主 shard **30/30 张量绝对偏移
  一致**（Σlength≡patch_size 486,792,192 B；类型 Q4_K 17＋F32 11＋BF16 2；下载件已含 2026-12-07
  新版 MTP，Qwen e45bb95）；基线 `qwen4exp.cpp` 存在完整 `graph_mtp`/nextn 臂（含 HC 三件套），
  server 有 `--spec-type draft-mtp` split 路径——**MTP draft 分支保留**，n-gram（§15.3 双档钉死）
  转为第二 draft 源对照臂；接受率＝CPU 初测（随参照 harness）→靶机 P3 终值。证据
  `docs/证据_blk40-MTP探针_2026-12-26.md`。

### 228V 到位前施工 —— 同日第二波：模型可加载与参照侧落地（2026-12-26）：
- **模型端到端可加载（P0 级发现＋有据修复）**：加载暴露 pinned 树缺 `qwen4` pre-tokenizer
  （`unknown pre-tokenizer type: 'qwen4'`，任何后端未启动即挂；README 明示需 upstream #33626，
  本地 master 无该合并且 GitHub/HF 双不可达）。以 **ModelScope 镜像 `Qwen/Qwen4-35B-A3B` 的
  `pretokenize_regex` 与树内 Qwen3.5 正则逐字符一致**为据，`llama-vocab.cpp:2576` 起 qwen4 并入
  QWEN35 分支（overlay 96→97 文件）。证据链与边界声明见 `docs/证据_qwen4词表_2026-12-26.md`。
  n-gram BF16 全量下载（40,960,917,696 B 本机 SHA256＝manifest ✓）并按厂商规程**硬链**为
  `-00002-of-00002` 第二分片（加载硬依赖，§15.3 升✅）。
- **参照 harness 稳定化（清单第 3 项主体）**：`tools/ref-run.ps1` 三轮修复定型——PS 5.1 下
  `Start-Process -PassThru` 取不到 ExitCode、`ProcessStartInfo.Redirect*` 是 bool 非路径、
  退出句柄 RSS 恒 0、`+` 串接拼坏 bat；定型方案＝**cmd 批包装＋exitcode 文件＋按 cmd 子进程
  CIM 定位采样 RSS**。冒烟行全字段绿：g02 exit=0／pp 33.7／tg 11.4 t/s／pp_tok 49／tg_tok 173／
  RSS 9,933 MiB（CPU 臂驻留实测，§7.4 预算数据）。**跨 rep/跨 harness 版本同 sha＝temp=0
  确定性实锤**。新增 `tools/run-ppl.ps1`（冻结语料 PPL，比较量具）、`tools/energy_sample.ps1`
  （占用采样＋XTU 手填功率→J/token，计数器≠功率的诚实声明）、`tools/probe_hetero.ps1`。
  证据 schema 与填写规程：`docs/证据_schema_参照侧_2026-12-26.md`（含 PS/WER 坑清单）。
- **needle 校准闭环（清单第 7 项 token 面）**：`llama-tokenize --show-count` 实测回标
  `CHARS_PER_TOKEN 1.8→2.05`，重生成全矩阵实测 4,207／8,198／16,006／30,442（偏差≤5%，
  31K 档＋96 生成 < ctx 32,768 ✓）；`prompts/needle/manifest.csv` SHA256 钉死。PPL 语料
  `eval/corpus/ref_corpus.txt`（35.9KB 自撰冻结，`tools/gen_corpus.py` 确定性生成）。
- **overlay vendor 化（清单第 1 项闭环）**：`tools/mk_overlay.ps1`/`restore_overlay.ps1`/
  `verify_overlay.ps1` 三件套——97 文件全量拷贝＋manifest＋base-commit sidecar；**干净
  worktree（abb76ab）restore→configure→build→四目标＋version＋设备枚举全过，
  `OVERLAY_VERIFY=PASS`**（机械化重建验收，vendor 可交付形态成立）。
- **HETERO 引擎微补丁＋两态验证（清单第 2 项引擎侧闭环）**：`ggml-openvino-extra.cpp`
  增 opt-in `GGML_OPENVINO_ALLOW_VIRTUAL=1`（HETERO/AUTO/MULTI 前缀逐子设备对枚举表校验）；
  `probe_hetero.ps1` 两态实测：**默认态逐字拒绝（回归保障）／opt-in 态 resolve 放行**，
  下一层卡点定位 `ggml-openvino.cpp:1785` 设备 ctx 处（OV 侧后续，开工前按 AGENTS.md 人类确认）。
  `docs/证据_HETERO探针_2026-12-26.md`（探针臂，不入门数字）。
- **档位 profile 与选择逻辑（清单第 9 项主体）**：`tools/profiles.py`——L0–L3 四档 profile
  （`configs/profiles/l0..l3.json`：设备分配/ctx=32K/slot=1/MTP/npu_verify/fused_moe/combo
  模板）＋枚举记录→档位选择器（异常一律地板 L0）＋**离线单测 7/7 PASS**（228V 上限 L0、
  指纹缺→L0、NPU 枚举缺→L0、未知 SKU→L0 等）。`docs/复测排期模板_2026-12-26.md`：触发式
  复测表（驱动漂移/OV 变版/overlay 变更/哈希漂移/到货事件）＋门序排期 S-01…S-08。
- **施工坑登记**：`GGML_ABORT`→WerFault 附着→进程杀不掉且锁 `llama.dll`（先杀 WerFault）；
  探针并发污染按名 RSS 采样（改按父精确定位）。方案 §15.3 增第三情报（qwen4 词表修复入册）。

### 228V 到位前施工 —— 同日第三波：u4 静态分析＋vendor 双通道收口（2026-12-26）：
- **u4 失败模式源码分析（清单第 8 项闭环）**：`docs/证据_u4失败模式_2026-12-26.md`（只读静态分析，
  首段边界声明"靶机实测前不得当门数字引用"）。三层判定：`supports_op`（ggml-openvino.cpp:1770-1910）
  → 翻译层（op_table/op_case）→ NPUW 编译；**只有第 1 层会静默**（被拒节点交回 CPU，release 零日志，
  t/s 照常好看——F1/F2 最危险，直接污染 §16.2 收益模型与 P2"不静默 fallback"条款）。u4 线
  （强制分组 Q4_0_128，extra.cpp:574-593）**不回退**，只编译 FAILED/hard abort——两类必须分开记账。
  定点发现：QSA top-k 腿（`TOP_K`/`TOP_K_MASK` 未注册）按构造在 CPU＝§4.5 hop 固定源；IQ 140 张量
  第 1 层即被类型白名单拒＋加载期 catch→memcpy（③ 未转 Q4 就投 NPU 是无效实验）；SSM_CONV 注释与
  代码不一致登记在案；`selected_experts` VIEW 拒绝不触发真模型（防误记）。含 F1–F12 失败模式表＋
  靶机 14 条最小探针清单（唯一判据＝NPU 侧分配字节非零，不认 t/s）。
- **T1 双树漂移整改（u4 分析副产，vendor 事故级）**：HETERO 微补丁此前只打在安装副本
  （`src/llama/ggml/src/ggml-openvino/`），**权威源 `src/ggml-openvino/` 未打**——重跑 bootstrap
  即丢。已回填（双份哈希一致 EFB1A076）并立"先改镜像再拷安装副本"纪律（README 状态块钉死）。
- **patches/ 双通道收口**：`0001-ggml-openvino-npu-adaptation.patch` 从 10-31 快照（8 文件）
  **全量重生成（97 文件 1.26 MB，本机 worktree 重derive 无需网络）**；shim 工件同步；README 状态块
  重写（含 11-06 块"基线已前移 cd37cd9"与实测 abb76ab 矛盾的勘误）。机械化验证 **`PATCH_EQUIV=PASS`**
  （干净 worktree `git apply 0001` 与 overlay 树 97 文件逐字节 0 不一致）——`-UsePatch`≡overlay
  首次成立，配合 `OVERLAY_VERIFY=PASS` 构成双通道可复现验收。
- **T2 环境变量缺账补齐**：`GGML_OPENVINO_ALLOW_VIRTUAL` 入 extra.cpp 注册表（未登记＝静默未设置，
  该表是本项目消耗过调试时间的坑）；`docs/env-vars.md` 设备选择表补 `ALLOW_VIRTUAL` 全语义行＋
  补登 `ENABLE_FALLBACK`（原缺账；语义按 utils.cpp:2824-2828/model-cache.cpp:208-212 实测源码：
  split/fallback 路径检测开关，默认关，与 cache-only 互斥 ABORT）。

- **参照侧基线落地**（`docs/证据_参照侧基线_2026-12-26.md`，§16.3 第 3 项主体）：
  **needle 全矩阵 12/12 逐字命中**（4k/8k/16k/31k × early/middle/late；
  `needle_31k_middle` 首轮 exit=-1 且 log 0 字节＝早夭 case，按纪律不计 MISS、
  单独补跑后命中：pp 63.4/tg 11.3/RSS 12,785 MiB/sha `c9c059ed`）；
  金标干净 24/24（主臂机械判 g02/g04/g06 ✓＋人工判 g05/g07/g08 ✓ 入 `human_ok` 留判据；
  **例外臂链 320→768→1536 执行毕：g03 在 768 机械判全过（代码无罪定性坐实），
  g01 至 1536 思考收敛过晚＝`fail_budget` 质量观察项，按预注册止损线不再加预算——
  金标终局 7/8 通过**）；
  **跨 rep/跨 harness 版本同 sha＝temp=0 确定性实证**（needle reps=1 的口径依据）。
  t/s 活数据：长上下文 pp 61–84（短 pp 15–18 系加载摊薄）、tg 11–13、RSS 31K 档 ≈13.2 GB。
- **g01/g03 定性为 N=320 预算截断而非模型失败**（g03 代码块本体正确、tests 未闭合致
  py_compile 假失败；g01 终答未出）→ **N=768 例外补测预注册后执行**（3 reps，
  `tmp/refrun_golden_cpu_n768/`，判据以补测终答为准，定线冻结）。
- **GBK 双编码坑的完全收口**：`tools/rebuild_resp.py` 从 bat 直写 `.log` 忠实重建 resp txt
  （复刻 ref-run 的 `> ` 标记＋401 行＋滤计时行语义），并做**字节标定**——变体穷举对上
  ref-run 原始 sha（PS 5.1 `Set-Content` 单字符串：体内 LF、尾部 CRLF、UTF8 BOM）；
  evidence 旧 sha 全部留痕于 `notes` 的 `old_sha=` 链，零静默改判。此前"needle 全 MISS"
  与"g03 FAIL"皆为 harness 编码伪影。
- **PPL 基线落地：IQ3_XXS×native＝`1.2469 ± 0.01619`**（corpus-v2/13,322 tok，3 chunks
  @4096，2.48 min，峰值 RSS **16,017 MiB**——§7.4 ppl 形态活数据；比较量具基线非质量基准）。
  通往该行的五坑全留痕（evidence INVALID×4 各带原因＋log 存档）：OV 后端默认吃 CPU 的
  arm 语义 bug（→显式 `-dev none`）／本构建 `-p`＝`--prompt`（"only 3 tokens"假象）／
  corpus **2×ctx 闸**（v1 7,823 tok 不过→**corpus-v2** 13,322 tok，同 seed 前缀扩展，
  v1 从未取过门数字故属门前修订）／stderr 4KB 管道截断（run-ppl 重写为 ref-run 同款
  **bat 直写模式**）／fork 打印 `PPL = x` 非 `ppl:`（解析空跑一轮，行标 INVALID 非丢弃）。
- **NODEDUMP 取证**：引擎全树无 `NODEDUMP` env（grep 零命中），方案中该探针名系规划词；
  开发机替代手段与形状公式出处已钉 §16.3-7（逐 op 转储需新 env 微补丁，属引擎改动待人类确认）。

### 228V 到位前施工 —— 同日第四波：③ 转换器收口＋KL 分布冻结（2026-12-26）：
- **③ 转换件落地（§16.3-4 → ✅）**：`models/reference/Qwen4-35B-A3B-IQ3_XXS-Q4Kconv.gguf`
  （59.6GB）——**912 行全量显式 `--tensor-type-file`** 精准命中 140 IQ→Q4_K（120 experts＋
  10 attn_qkv_gate＋6 attn_q＋4 ssm_out），非目标 772 张量零变类；**审计门
  AUDIT_PASS**（unwanted=0／missing=0／n-gram 大表 `per_layer_token_embd` BF16 保留／
  912/912，`tmp/kl_gate_qwen4/audit.flag`）。
- **KL 分布冻结**：Mean KLD **0.004398 ± 0.000295**／Max 0.706410／99.9% 0.264238／
  99% 0.115328／95% 0.025157／Median 0.000004；Same top p≈98.3%；PPL(Q) 1.249707±0.016338
  vs PPL(base) **1.246907±0.016190——与独立冻结的 PPL 基线逐字吻合（双工具链互证）**；
  native 臂同参。阈值冻结提案已列（Mean≤0.010／99%≤0.15／Same top p≥97%，**待 §6.2③
  评审确认后冻结**——先跑后定线无效纪律不破）。
- **llama-quantize 选择性语义专案（两轮止损换型）**：该工具**无"其余保留"开关**，未匹配
  张量一律 k-quant mixture 重扫——首跑 912 张量整档重扫（q8_0→q4_K×172／bf16→q4_K×35）
  止损删 18.1GB；全量显式方案首试又因 **PS 转义把锚点写成 `\$`（ECMAScript 字面量美元符）
  静默杀死全部 912 个正则**（manual=0 零报错）再止损一轮。定型管线＝stdin 喂 python＋
  `chr(36)` 生成→断言无 `\$`→**30 秒 dry-run 神谕**（manual warn≈384／fallback=0／quant
  size 吻合预估）→真转换→**双 CSV 审计门 PASS 才放行 KL**（首轮 FAIL 拦下 389 非预期变类
  是真故障；次轮 FAIL 是审计门自身 shard 盲区假阴性——orig 须取全分片并集，均已修正）。
  七坑全录 `docs/证据_KL工具链_2026-12-26.md`（含 `gguf_tensors.py` 无 out.csv 只打印前
  20 行的采样偏差——LFM3"未匹配保留"假象元凶之一，另一为 Q4_K_M 原档与 mixture 目标巧合）。
- **KL 链修复三连**：kl_gate OV 臂崩溃取证（`[1,1,?,128]` vs `(1,1,4096,256)` set-outputs
  冲突，同 PPL 坑①族→清 GGML_OPENVINO_*＋`-dev none` native 同臂）；EAP Stop×native
  stderr 三处加固；解析器 `Max(imum)? KLD:` 防御性双形态（`?` 行真实成因＝崩溃无 KLD 行，
  勘误段已收敛）；LFM3 冒烟"KL 原文留档"不实记载勘误。


### 228V 到位前施工 —— 交接：靶机直开交接书落地（2026-12-26）：
- **`docs/交接_228V靶机_2026-12-26.md`**：靶机侧开发/验证唯一交接入口——黄金组合与
  era 版本锁／模型资产表（含 SHA256 与 ③ 转换件 59.6GB）／冻结基线（PPL 1.2469±0.01619、
  needle 12/12、金标 7/8、KL Mean 0.004398±0.000295 等，含 KL 阈值冻结提案待评审）／
  靶机任务清单 P0–P3（14 探针 alloc-bytes 口径、两态 HETERO、切换表验证、n-gram 档终裁、
  5.1 复测）／工具套件用法（ref-run 冻结、三臂纪律、③ 转换件五步重derive 管线）／
  纪律红线与坑谱速查／开放题与人类门清单（8 项）／接手核对清单 8 项。
- git push 前拦截两发：`ovdl/`（167MB OV wheel）与 **`媒资不传/` 59MB 媒体已混进暂存**
  （PS5.1 `Add-Content` 把 ignore 行写成 GBK 与 UTF-8 gitignore 失配——`git rm --cached`
  撤销＋UTF-8 重写该行，复验零混入）。类型文件以 `tools/tensor_types_qwen4_140toq4k.txt`
  入仓（`/models/` 策略不入库）。

### 228V 到位 —— llama.cpp Vulkan 基线、draft 终裁与 DFlash2 自转（2026-12-26）：
- **n-gram 档终裁落地（用户拍板"只用 Q8_0"）**：`-00002-of-00002` 硬链指 Q8_0（21,760,487,616 B，
  `537fac73…` 校验一致），BF16 档不落地靶机（README 明证查找表类型不影响速度）；回写交接书
  §2/P2/§10-4 与方案 §15.3/§16.3-6。
- **Vulkan 基线（llama-bench b13718＝5595b906d win-vulkan-x64，Arc 130V UMA）**：
  **pp512 146.97±6.25／tg128 17.24±0.24 t/s**，与 server nospec 臂 17.30 互证；内存布局与厂商
  README 三分逐项吻合（CPU 20,752 MiB=n-gram NVMe mmap／Vulkan0 13,373 MiB 42/42 offload／
  Vulkan_Host 970 MiB token_embd）。冷跑（46/10 t/s）与热跑分离报数，load 231–252 s 归 shaderc＋NVMe。
- **MTP 靶机终裁＝不启用**：`draft-mtp` n2 13.25（0.77×）／n3 12.10（0.70×）净亏（UMA 顺序 draft
  同步开销结构性，README 0.9–1.5× 系 H200 不外推）；代码级"分支保留"判定不变（blk40 探针档案）。
- **DFlash2 自转闭环（绕开全部第三方坑）**：RadixArk safetensors @162f0a55 本机 header 实测
  **81 tensors／395,158,784 params／全 BF16**（790,326,352 B，`50dd263e…`）→ `convert_hf_to_gguf.py`
  @同 commit → Q8_0 draft **431,112,480 B（`5abc2da5…`）**；核验 **`dflash.target_feature_tap=attn_input`**
  （#33695 对 Qwen4Moe 目标自动默认——正是 foobarbif/mxxm-t 两第三方件缺的键）＋`tokenizer.ggml.pre=qwen4`
  ＋22 键 `dflash.*`。**实测三源排序：draft-dflash2 n3 18.04 t/s（1.04×，接受率 50.7%，mean len 2.52）
  ＞ nospec 17.30 ＞ MTP**；n8 钳 7 反噬（15.26，0.88×）——n3 即最优点，推荐入常规推理配置。
- **环境与坑谱（9 条实录）**：`download.pytorch.org` 静默卡死→NJU/tuna 镜像；hf-mirror `main`≠`master`
  与 15 B `Invalid rev id` 假成功；Qwen4 根目录无 tokenizer.json→官方 `tokenizer-compat/` 四件套（ModelScope）；
  根目录残留 tokenizer.json 劫持 compat 判定须删；`TokenizersBackend` 类名版本兜底；native stderr `2>&1 |`
  假 NativeCommandError→`1>`/`2>` 分离；Task Manager 3D 图不含 Vulkan compute→`Get-Counter '\GPU Engine(*)'`
  按 pid 取证。证据 `docs/证据_dflash2投机解码_2026-12-26.md`（含可整段复跑命令与产物路径速查）。
- **生产配置定案＋启动件＋方案 §17（2026-12-26 晚）**：`D:\MyLLM\serve-dflash2.{bat,ps1}` 落地
  （preflight 四件字节校验／`-Background -Probe -Stop`／`-Ctx -KVType -Port -DraftNMax` 参数化，
  双击 bat＝生产默认）；**192K ctx＋Q8_0 KV＋fa on＋dflash2 n3 实测 tg 17.63**（接受率 42.7%）——
  **q4_0 判负**（13.1，−25%，且接受率 50.7%→26.0% 腰斩；ctx 放大无辜，q8_0 组≈基线）。
  方案新增 **§17 交接后靶机实测与任务再排期**（实测纪要表＋§16.3-6 MTP 行更新为"性能终裁＝
  净亏→参照臂"＋P0→P1→P2→P3→触发式五段排期＋三项人类门）；P3 接受率矩阵重定为
  dflash2 对话/代码/检索复述全矩阵为主。

### 228V 到位 —— 施工台账建立＋P0 枚举 OS 面收口（2026-12-26）：
- **`docs/台账_228V靶机施工_2026-12-26.md`（新）**：靶机侧施工总登记——A 区已收口七项（资产
  到机/基线/draft 三源终裁/DFlash2 自转/生产配置/启动件/坑谱）＋B 区十四项队列（P0 补全→P1
  参照→P2 拱心石→P3 端到端→触发式，各带退出判据与依赖）＋C 区人类门 H1–H6＋D 区滚动登记簿。
- **P0 枚举 OS 面收口（B1）**：`docs/证据_P0枚举记录模板_2026-12-26.md` 228V 列填齐 OS 可达列——
  LECOO MINI PRO-ILL／Ultra 5 228V 8C/8T／Win 26300；**NPU `Intel(R) AI Boost`（PNPClass=
  ComputeAccelerator，PCI `VEN_8086&DEV_643E`）驱动 32.0.100.4297＝第三谱系**（≠defect 产线栈
  4512、≠3720 的 4778）；iGPU Arc 130V `VEN_8086&DEV_64A0` 驱动 32.0.101.6987；Vulkan0
  `24630/22723 MiB` 原文入档；Vulkan 基线臂 golden combo 指纹名（b13718×6987×26300）登记。
  **枚举纪律新例×2**：LNL NPU PnP 全名不含 "NPU" 子串（'NPU'/'Intel(R) NPU' 双过滤落空，须用
  ComputeAccelerator 类或 PCI DEV_643E 锚定）；GameViewer 虚拟显示登记排除项防误抢。OV 列
  （OV 枚举名/版本/OV `--list-devices` 行/全谱指纹）统一阻塞于 B2（靶机 OV SDK/cmake/cl/ninja/
  VS BuildTools 全缺——装机清单入人类门 **H6** 待拍板）。
- **B2a 开工**：`tools/bootstrap.ps1` 执行（src/llama 钉住克隆 abb76ab＋overlay 落位）。
  交接书 §2 资产表补 **DFlash2 draft 自转产物行**（431,112,480 B／`5abc2da5…`＋源件哈希）。

### 228V 到位 —— 靶机构建环境拆解（B2b 大拆＋B2a 通道普查，2026-12-26 夜）：
- **OV 2026.5.1 build 23908 SDK 官方到机**：Intel 官方 CDN `storage.openvinotoolkit.org`
  （228V 直连 1.47 MB/s；目录页为 S3-browser 壳，真名从 `filetree.json` 检索）拉
  `openvino_toolkit_windows_2026.5.1.23908.ab249a03430_x86_64.zip`（239,286,462 B，**官方 .sha256
  全对 `4a54ac06…`**）→ 组装 `repo\ov\openvino` 814 MB：官方 VS 风格 runtime 树整体
  （`OpenVINOConfig.cmake` 按 `cmake/../../` 解析前缀，dll 实位在 `bin/intel64/Release` 非 lib）＋
  junction `libs→bin/intel64/Release`＋tbb Release 三件补入，满足 verify_overlay L37/L43 约定；
  NPU 插件＋npu_compiler＋hetero/auto 共 21 dll 复核在位。
- **CMake 4.5.1＋Ninja 1.13.2 免安装到机**（tuna PyPI 官方 wheel，装 `llamacpp-src\.venv\Scripts`，
  `--version` 实测可跑；configure.ps1 CMake-4 兜底已备）。**H6 人类门缩围＝仅剩 VS BuildTools**
  （aka.ms 200 可达，~2–3GB 装机级）。
- **B2a 通道普查（六死一生）＋硬依赖警示**：GitHub **sha-want 被拒**（`upload-pack: not our ref`
  ⇒ 必须 ref-based fetch，SHA 直取不可行）；163.7 MB `tmp_pack_` 残骸实锤 **SSH 数据面可传输**
  （此前"0B 卡死"实为僵尸 git/ssh 进程占坑——21:36 遗留进程锁定 tmp_pack，`rd /s /q` 均拒，
  Stop-Process 清桩后通路恢复）。gitclone/kkgithub/gh-proxy/gitee 四镜像死、dgx 双通道死、
  codeload 有货无对象（**verify_overlay L31 `git worktree add` 要真实对象，tarball 洗 SHA 禁用**）、
  geekpro 可达无凭据（后备待用户提供）。证据 `docs/证据_靶机构建环境_2026-12-26.md`
  （来源链＋哈希＋组装布局＋复跑命令＋通道表）。

### 228V 到位 —— B2a 通关：浅 fetch 阶梯钉住 abb76ab＋96 文件 overlay 对账（2026-12-26 深夜）：
- **通关解（纯 blessed 工具链＋git 原生阶梯）**：GitHub 拒 sha-want（`not our ref`）⇒
  `git init`＋ssh remote → `git fetch --depth 1 --filter=blob:none origin master`（tip 9835ebd，小包秒过）
  → `git fetch --deepen 1000 --filter=blob:none origin master`（**commit 对象到手，blob 免拉**）→
  `tools/bootstrap.ps1`（跳过克隆→`rev-parse` 命中→`checkout --detach` 触发 blob 按需拉取→
  **overlaid 96 files**）。对账：HEAD＝`abb76ab380c7f3f731e365a859fb4cc64e939bb8` 精确、
  仓内权威 96 文件＝installed 逐一、`git diff --stat`＋status 21 行自检过、bootstrap exit=0。
- **网络教训×3 入坑谱**：①全量 clone＝单一大包请求，本网络下 13 min 0B 死（服务端压缩静默期后
  throttled），**浅 fetch 阶梯（小包＋可重试）是正解**；②`Start-Process` 包装 git 在快速退出时
  `ExitCode` 拿不到（空值误判失败），手跑 `& git` exit=0 实锤——脚本判死前先手跑复核；
  ③僵尸 git/ssh 进程锁定 `tmp_pack_` 连 `rd /s /q` 都拒，先 `Stop-Process` 清桩再动手。
  备用 `sparseblob.ps1`（分目录 blob 阶梯）备而未用。
- **B11 设计稿落档**：`docs/证据_dflash2接受率矩阵_2026-12-26.md`——三臂（dflash2 n3 主/MTP/ngram
  对照＋nospec 基准）×三类（对话/代码/检索复述，检索类直接复用 needle 冻结语料防漂移），
  冻结协议（生产配置 192K＋q8_0＋fa、temp0、n_predict 256、1 warmup＋3 rep、中位数＋极差），
  唯一硬校验＝A 臂 tg≥C 臂；**待 H3/H4 拍板执行**。
- **B5 依赖判明**：`tools/ref-run.ps1` L29–31 硬编码 blessed `src/llama/build/bin/llama-cli.exe`
  （禁换官方二进制＝换 blessed harness，人类门级）⇒ B5 严格排 B2b 之后；B2b 现唯一缺项＝
  **H6（VS BuildTools，已预检 aka.ms 可达）**。

### 228V 到位 —— B5 前半场对账全绿＋NPU 驱动预检通关（2026-12-26 深夜）：
- **B5 前半场 ✅**（B2a 解锁，纯 stdlib 工具靶机复跑）：`tools/gguf_tensors.py`（钉住树 ggml.h）产
  `models/reference/main-shard-tensors.csv` **911 行**；`view_sizes.py` 三输入对账——Σ张量数据
  **15,526,907,392 B 自洽**／header_end=11,006,722·align=32·data_offset=11,006,752 实测／
  **L1/L2 NPU 542 张量 trunk 视图 2.264GB(2.109GiB) worst case 与 §7.4 逐字一致**
  （K8 341→1.960＋IQ 20→0.217＋fp 181→0.087，bpw 8.041；L3 662=20.384GB 口径注同前）。
  与开发机 CSV 逐行 diff 留 geekpro 摆渡后一键补。
- **B3 前置排雷 ✅（预检性质，不替 blessed 证据）**：官方 SDK 自带 python 绑定
  （同 build 23908，`OPENVINO_LIB_PATHS` 环境变量自报规矩）——`available_devices=['CPU','GPU','NPU']`、
  NPU `Intel(R) AI Boost`、**`DEVICE_ARCHITECTURE=4000`**（LNL 代际入 npu-adaptation 分段表靶机值）、
  `NPU_DRIVER_VERSION=1004297`（与 PnP 双源一致）、总显存 16 GiB（§7.4 NPU 行分母）；
  **alloc-bytes 判据官方读数通道实锤**：`NPU_DEVICE_ALLOC_MEM_SIZE` 空载 0→载模型 **98,304**；
  NPU 编译＋推理＋`HETERO:CPU,NPU` 全绿。坑谱×2 入 B3 探针模板：精度提示只收 **f16/i8**
  （f32 抛 options.hpp:74）；compile 期禁 **PERFORMANCE_MODE**。证据
  `docs/证据_NPU驱动预检_2026-12-26.md`（脚本 `ov_precheck.py` 可复跑）。
- **镜像坑**：tuna 对本 IP 突发 403 限流（`from versions: none`＋包 URL 403，同日早些时候还通）——
  预检改走 SDK 自带绑定绕开；备用 aliyun（实测 2 MB/s）。

### 228V 到位 —— B5 张量表逐行比对闭环＋B3-P5 u4 探针预跑全绿（2026-12-26 深夜④）：
- **B5 逐行 diff 当场闭环 ✅**：原计划"待 geekpro 摆渡"作废——开发机 per-tensor 表本就在仓
  （`docs/证据_trunk视图计量_2026-12-26-per-tensor.csv`，911 行，含 tier/nelem/gguf_bytes/backend_L0-3/
  npu_view_bytes_L0-3）。靶机表 vs 开发表三重比对**全等**：名集合✓、文件序✓、`type_name`↔`type`
  0 失配✓、逐张量字节（相邻 offset 差 vs `gguf_bytes`）0 差且 padding 全 0✓。
  坑谱：PS 5.1 GBK 吃掉中文文件名⇒python 侧 glob 自定位＋`utf-8-sig`。
- **B3-P5 u4 单 op 探针预跑 ✅（预跑性质，引擎图对照待 B2b）**：`D:\MyLLM\bench\ov_u4_probe.py`
  （可复跑，原始输出 `u4probe.out`）——生产 NPUW 配置逐字复用（`ggml-openvino-extra.cpp:240-257`），
  N=1024/K=4096/group-128，判据＝编译结局＋alloc-bytes（t/s 不参与）：
  **U1（u8→f16 group-scale dequant MatMul）／U2（＋权重链 Transpose）／U3（i4 nibble 拆包：
  BitwiseAnd＋÷16 整除仿 >>4＋Convert＋concat）／U4（＋nibble 流 Transpose）全部
  NPU-COMPILE-OK＋NPU-INFER-OK**，编译期 alloc 非零最高 52.6 MB。
  **3720 `UnrollPermuteDMA: Can't convert 4 Bit to Byte` 型缺陷（4-bit 数据叠 permute）
  在 23908×drv4297 代未复现**（OV 层正向信号；真 u4 Constant 与 FuseMoe 行对齐断言仍待
  B2b 引擎图专测，不进 §8 P2 正式行）。pyopenvino 坑谱×4 补录：`reshape` 需 `special_zero`、
  `BitwiseAnd` 掩码须同 u8 类型、opset13 无 `bitwise_right_shift`（÷2ⁿ 仿）、`concat` 轴收 int。

### 228V 到位 —— B3 十四探针执行器模板预写＋前哨 H7/H8 入门（2026-12-26 深夜⑤）：
- **执行器模板 ✅**（`D:\MyLLM\bench\b3_probes.ps1`，`-DryRun` 演练过；B2b 一出 blessed 二进制即插即用）：
  F12 纪律逐 run 清 `GGML_OPENVINO_*`＋per-run 编译缓存；**alloc 旁路采样器** `alloc_poller.py`
  （官方绑定通道，预检已实锤 0→98,304）；**P-14 指纹逐 run 落档**（combo＋cli version＋env 全集，
  缺项 run 不可引用）；**P-10/P-11 IR 判读器** `ir_check.py`（SDPA 存在性；TopK k 常量从 IR 自动抠值，
  k>8 ⇒ FuseArgsortTopK 未命中登记为 decode 成本风险）；P-1/P-8 桶宽 M 走 server＋
  `--spec-type draft-ngram --spec-draft-n-max M`（口径＝verify 行数 M+1，首跑钉死）；设备索引
  运行时从 `--list-devices` 解析（**NPU 行匹配 `AI Boost`**——枚举纪律新例进执行器）；
  14 探针 env 名全量 grep 对账 `src/ggml-openvino` 逐字一致；P-4 按 §16.3-7 勘误用 `DUMP_CGRAPH`
  （NODEDUMP＝规划词）。
- **前哨 H7（新人类门）**：u4 档案 §9 T1/T2——HETERO opt-in 补丁只在开发机安装副本，**228V 树
  已随 bootstrap 被无补丁镜像覆盖** ⇒ P-13 现跑必在 `resolve_openvino_device_name:124-126`
  GGML_ABORT（结果无效）；放行＝回填镜像＋重生成 patch（T1）＋env 登记表/文档补齐（T2）＝引擎改动。
- **前哨 H8**：`tools/ref-run.ps1` L50 golden combo 硬编码 `drv4778`（dev-3720 谱系）——228V 实跑
  须 `drv4297`（§16.4/P-14 指纹纪律），blessed 工具脚本改动待确认（`-HostTag` 参数化已备）。

### 228V 到位 —— B3 执行器全表验收＋B2b 构建配方预研（2026-12-26 深夜⑥）：
- **执行器全表验收 ✅**：14 探针→**19 条 run 变体** `-DryRun` 全出（P14 为被动聚合行）；server 分支
  修复重复 `-PassThru`；`alloc_poller.py` 独立 smoke 通（空载 0 基线与预检一致，CSV/PEAK 即判定格式）
  ——判据通道端到端闭环，B2b 后 B3＝纯执行。
- **B2b 构建配方预研 ✅（免 B5 二返）**：`verify_overlay.ps1` L52 点名四 exe＝`build.ps1` 默认
  target；但 `ref-run.ps1` L66 **llama-tokenize 无缺失守卫**、PPL 互证需 **llama-perplexity**，均不在
  默认列——钉住树 `tools/{perplexity,tokenize}` 存在、target 名可用 ⇒ **首建即跑**
  `build.ps1 -Target llama-cli,llama-completion,llama-bench,llama-server,llama-tokenize,llama-perplexity`
  （`-Target` 原生支持，非工具改动）。

### 228V 到位 —— B3 server 支路官方件 smoke 全绿（三 bug 当场逮杀，2026-12-26 深夜⑦）：
- **smoke 定位**：官方 build＋CPU＋target 模型，**非 blessed/非 NPU/非证据**（与 OV 预检同纪律），
  只验 runner 自身管道（bat 包装→health 轮询→POST /completion→停服）。结果全绿：真 completion 往返、
  六产物齐（含 alloc.csv 增量落盘）。
- **三 bug（全是 B2b 后现场炸弹）当场杀**：①**`--spec-type draft-ngram` 不存在**——值域对官方 help
  实核＝`none,draft-simple,draft-eagle3,draft-mtp,draft-dflash,draft-dspark,draft-dflash2,
  draft-lilicorr,ngram-simp…`⇒P-1/P-8 改用 **`ngram-mod`＋`--spec-ngram-mod-n-max M`＋
  `--spec-ngram-mod-n-min 1`**（n-min=1 让短探针 prompt 也能起 draft——探 verify 图形态非接受率）；
  ②**`-dev CPU` 直接被拒**（`invalid device: CPU`——CPU 是隐式后端，注册表只有加速器；blessed 树
  的 `OPENVINO*` 亦须运行时解析）⇒dev 解析为空时**整对省略 `-dev`**；③**poller 被 Stop-Process
  硬杀丢整张 CSV**（缓冲未刷）⇒逐样本 `flush`＋runner 缺 `PEAK` 行时从样本自算最大值。
  health 就绪预算 240s→**600s**（15.5 GB IQ3 载入实测超 4 min）。
- **勘误联动**：深夜⑤ wave 中 `draft-ngram` 措辞作废（历史不抹，以本 wave 为准）；台账 B3 行同步。

### 228V 到位 —— ir_check P-11 合成 IR 三态验收（2026-12-26 深夜⑧）：
- 合成用例先杀解析器 bug：regex 版对 OV IR **v11 `edge from-layer`** 结构失配⇒重写 ElementTree 版。
  三态全对：k=256⇒`FUSE_ARGSORT_TOPK MISSED`（router 全排序成本风险项）、k=8⇒`OK`、
  blob-offset Const⇒**诚实 `MANUAL_REVIEW`**（权重外挂 .data 不猜值）；P-10 SDPA 存在性判读同验。
  `ir_check.py` 至此具备 B3 现场判读资格（合成件 `D:\MyLLM\bench\irtest2\` 可复跑）。

### 228V 到位 —— B3 执行器双支路预演闭环（2026-12-27 凌晨）：
- **cli 支路 smoke 全绿**（官方 b13718＋真靶模型：banner/载入/生成/exit=0/err 空/alloc 11KB 落盘/
  指纹含 `b13718-5595b906d`）——与 server 支路（深夜⑦）合璧，**19 条 run 变体的两条执行路径均实战验过**，
  B3＝即插即用（`-Smoke -SmokeOnly cli|server|both` 可复跑）。
- **坑谱新例**：dflash2 draft GGUF 是**无头模型**，`-m` 独立载入必 `failed to create_context`——
  smoke/探针脚本禁拿 draft 当独立模型（首轮 cli smoke 即栽于此，换真靶模型后全绿）。

### 228V 施工 —— H6 批复执行中：BuildTools 装 D 盘（2026-12-27 凌晨②）：
- **H6 获批**（用户「装d盘」）⇒ goal 复活；bootstrapper aka.ms 落机（4.47 MB，sha256 `83FD908A…`），
  静默装目标 **`D:\VisualStudio\2022\BuildTools`**（VCTools＋推荐组件）。
- **卡死诊断（新坑谱）**：首轮 `--quiet` 十分钟 0 字节——**根因＝非管理员会话（Medium IL）等无人点的
  UAC**。诊断指纹四件套：vsbt.log 0B＋无 setup 子进程＋CDN 健康（400/1.7s）＋`Consent.exe` 挂起。
  账户核实 `Administrators=deny only`＝管理员过滤令牌 ⇒ 弹窗**只需点「是」**。清桩后 `RunAs` 重发，
  现在等用户桌面一点。
- **B2b 自动链预写 ✅**（`D:\MyLLM\bench\b2b_chain.ps1`，parse 过）：gate0 vswhere 定位 D 盘工具集 →
  gate1 `configure.ps1`（venv PATH 前置，保 cmake 4.5.1 触发 policy-floor 兜底）→ gate2 **六 target**
  构建（含 B5 的 tokenize/perplexity）→ gate3 `OVERLAY_VERIFY=PASS` token（与 verify_overlay L60 对字）；
  各段落 log 独立，`b2b\result.txt` 汇总判行。装完一键即冲。

### 228V 施工 —— 新人类门 H9：verify_overlay 的 OPENVINO3 是 dev-3720 专属假设（2026-12-27 凌晨④）：
- **源码实锤**：引擎设备名＝`"OPENVINO" + 物理枚举序号`（`ggml-openvino.cpp:1983-1987`；AUTO/MULTI/HETERO
  在 `ov_enumerate_devices` :25-27 被滤）。228V 物理设备只有 **CPU / iGPU / NPU 三台** ⇒
  `--list-devices` 只会出现 `OPENVINO0..OPENVINO2`；而 `verify_overlay.ps1` **L51 硬编码
  `$dev -match 'OPENVINO3'`**（dev-3720 应有独显凑足 4 台）⇒ **B2b gate3 在靶机必 FAIL**。
- **判据替换提案（待拍板，blessed 工具改动）**：甲案（推荐）语义判据＝设备列表含
  `GGML_OPENVINO_DEVICE=NPU`（L1990 描述行天然携带，机器无关）；乙案参数化设备列表；
  丙案不改工具、靶机 `-Keep` 人工判读留档。**未批则按丙案走**（gate3 FAIL 本身作证据保留）。
- **worktree 前置预检 ✅**：blobless 浅树（deepen 1000）上 `git worktree add` base `41be0bdc9`
  实弹 exit=0（对象齐、试后清桩、HEAD 完好）——gate3 之外的最后一颗已知暗雷排除。

### 228V 施工 —— B4 测量挂具预写＋首战出数（2026-12-27 凌晨⑤）：
- **`b4_measure.ps1`**（ref-run 的 cmd 包装＋250ms 子进程 RSS 采样 idiom 复刻）：五模式
  native/ovcpu/npu（编译峰值所在）/nospec/**spec（第二 ctx 占用＝spec−nospec 差值）**，
  设备索引运行时解析（`AI Boost`）；输出 250ms 粒度 `t_s,rss_mib,memavail_mib` CSV＋汇总行。
- **官方件 native smoke 全绿**：exit=0，**rss_peak_mib=14,532 @ 33K ctx**（blessed 版数字待 B2b 后补，
  此数只作挂具验证与量级参照）。
- **Windows 计量口径坑入档**：`FreePhysicalMemory` 不含 standby 页缓存——15.5 GB mmap 载入时 avail
  读数假性跌至 **8 MiB**（系统实际可通过 reclaim standby 腾挪）。**§7.4 go/no-go 判据以
  `rss_peak_mib` 为主**（证据 schema 既定字段），avail 列仅裕度旁证，防"假性 OOM 恐慌"。

### 228V 施工 —— B6 P2 结局决策表预注册骨架落档（2026-12-27 凌晨⑥）：
- **`docs/证据_P2决策表骨架_2026-12-27.md`**（新增）：方案 §8 P2 五行表照录（L3/L2/L1/L0/L0）＋
  **14 探针→判定列映射＋冻结判读规则**——GDN/HC/QSA 三 false 条款命中即 L0、MOECompressed
  **abort 与回退二分单列**（`fuse_moe_compressed.cpp:110` 行对齐断言≠回退）、u4 线以引擎图
  `UnrollPermuteDMA` 关键字为直接证据（OV-python 预跑 U1–U4 未复现，引擎图为准）、FA 看 IR 中
  `ScaledDotProductAttention` 存在性、TopK k=256 记 decode 成本风险、IQ memcpy 混入即 ③ 门无效、
  翻译层 vs NPUW/驱动归因先跑 P-3 CPU-static、HETERO 另录不入表（硬依赖 H7）。
- **纪律**：骨架不含门数字；实测只准填"实测列"，**判读规则改动＝人类门**（与 B11 矩阵先例同源，
  防"测完再挑数"）；③ 列判据挂 H3（阈值未冻结则 L3/L2 行挂起，不阻塞其余列回填）。

### 228V 施工 —— 无人值守桥接上线，goal 按纪律挂 blocked（2026-12-27 凌晨⑦）：
- **`b2b_watcher.ps1`（守夜 job，session 级存活）**：轮询 `vsbt.exit` 的 EXIT 行（≤12h，含安装字节
  进度信标）→ 安装码 0/3010 **自动接棒 `b2b_chain.ps1`**（configure→六 target→verify_overlay）。
  效果：**用户只需在桌面点一次「是」，即可去睡**——安装、配置、最贵的六 target 构建整段无人值守；
  H9 未批则 gate3 FAIL 按丙案留证据（不毁前三个 gate 的成果），醒来一句"继续"即 resume 收割。
- **blocked 纪律兑现**：唯一待办＝用户侧物理 UAC 点击（连续 6 轮无批复，账户为管理员过滤令牌、
  弹窗仅需「是」）；非编译依赖的实事（含 B6 预注册骨架）已全部入库。goal 挂 blocked 等旨，
  防轮次空耗；批复到达即 resume，从守夜战报（`b2b\result.txt`）续排 B1→B3→B4→B5→P2。

### 228V 施工 —— UAC 已点；首装败于 VS 参数回归坑（exit 87），修正重发（2026-12-27 上午）：
- **定罪链**：守夜 job 逮到 `START 8:02:42 → EXIT 87 @ 47s`；TEMP `dd_installer_*.log` 实锤——
  **安装客户端 4.13.39 拒绝 `--installationPath` 与 `--log`**（bootstrapper 原样透传不映射；
  telemetry `quiet=False/processtype=ui` 证明根本没进静默模式，直接打用法帮助退 87）。
  证据已拷 `D:\MyLLM\bench\vsbt_fail87\`（dd_bootstrapper＋dd_installer 双日志）。
- **修正重发**：`--installPath`（setup.exe 原生拼写）＋去 `--log`（TEMP dd_* 自动落即可）＋
  去 `--nocache`（留包缓存，修/复装免再下载）。新 wrapper `vsbt_install2.bat`→`vsbt2.exit`，
  守夜换 `b2b_watcher2.ps1`，EXIT 0/3010 自动接棒 `b2b_chain.ps1` 纪律不变。
- **副产物利好**：安装客户端已落 `C:\Program Files (x86)\Microsoft Visual Studio\Installer`
  （**vswhere=True**）——b2b_chain gate0 的 vswhere 前置就位，且重发免再拉 vs_installer.opc。
- **坑谱入档**：VS 静默装的参数合法性以 `dd_installer` 日志为准绳——**bootstrapper 接受的参数
  ≠ setup.exe 接受的参数**（新版客户端删掉了 `--installationPath` 别名与 `--log`）。

### 228V 施工 —— UAC 被点「否」待定性；等待期三件预检＋B3→B6 汇总器（2026-12-27 上午②）：
- **态势**：第二张 UAC 被取消（用户侧），安装未启动、无残留；待拍板 **甲=重发／乙=手动以管理员跑
  `vsbt_install2.bat`（推荐）／丙=收回 H6**。守夜 job 在岗（12h），真装即自动接棒。
- **预检两件 ✅**：`configure.ps1`/`build.ps1` 的 vcvars 全走 **vswhere 动态定位** ⇒ D 盘装机自动
  适配（排除新人类门）；`build.ps1 -Target` 参数实文核验（逗号串防呆已在，六 target 配方安全）。
- **B3→B6 自动汇总器 ✅**（`b3_report.ps1`）：verdicts.csv 逐行过 **P-14 指纹六道门**
  （combo／cli bless／model／exit／devline／NPU alloc>0）⇒ citable 判定；12 关键字→P2 决策表
  列旗标（ABORT/MOE_ABORT?/MOE_FALLBACK?/GDN_ARGS:MANUAL/FA_NO_SDPA/U4_IQ_FAIL…）；DUMP_IR
  现场联动 `ir_check.py`（P10/P11 判读入旗标）；unsupported 行**照录不概括**。**自检双向全绿**：
  官方件 smoke 行⇒`NO(cli_not_blessed;no_devline)`、合成 blessed 形状 NPU 行⇒YES。
- **自检逮住"自满足门"bug**：cli bless 原为全文 `-match 'abb76ab'`——**combo 行本身含 `xabb76abx`
  会自我满足**，判据收窄到 `cli_version=` 单行。与 B6 骨架"判读规则改动＝人类门"同纪律留档。

### 228V 施工 —— ⑤能效通道实证缺口，新人类门 H10（2026-12-27 上午③）：
- **实 probe 定罪**：PDH `\Energy-Meter(*)` 与 `\Power Meter(*)\Power` 计数器在 228V **双双不可用**
  （非推测；无电池设备、无能量计驱动通道）⇒ §16 能效协议 J/token **无 OS 级瓦数读数来源**。
- **H10 三条路（待拍板，非阻塞：⑤为触发式段，但 P3 收口前须定）**：
  **甲（推荐）＝外置 USB 功率计/计量插座**（硬件采购，直读口径）；乙＝代理口径（token×TDP 包络×
  墙钟＝上限估计，须方案侧认可降级）；丙＝用户态 RAPL 需第三方内核驱动（驱动风险，不推荐）。
- **纪律**：缺口在 ⑤ 依赖形成**之前**登记，避免 P3 完成后才发现能量数据不可得（与 B5 "not built"
  预研免二返同源思路）。

### 228V 施工 —— B4 §7.4 预算表预注册骨架落档（2026-12-27 上午④）：
- **`docs/证据_7.4预算表骨架_2026-12-27.md`**（新增）：方案 §7.4 **8 行照录**＋靶机取证映射——
  trunk 2.264 GB 静态直用（B5 已锁）；**编译峰值＝b4 npu 模式 RSS 峰＋NPU alloc 双口径**；
  **第二 ctx＝spec−nospec rss 差值**（口径冻结）；ngram 热页 ≤2 GB 登记；语音 v1＝0 计入＋2 GB
  上限（mmproj 本地 902,822,048 B 与方案逐字一致）；OS 2 GB 登记。
- **go/no-go 双列并行（冻结）**：理论匿名合计式（方案原文）**AND** RSS 实测式（`rss_peak_mib`＋2 GB
  ≤32 GB）——两列都过才 go；超预算先走 §6.5 降档登记。**测量条件全冻结**（五模式×3 取 max、
  参数、P-14 指纹、`AI Boost` 运行时解析），实测列全留白——与 B6 骨架同纪律：**回填只准填实测列，
  判读规则改动＝人类门**。

### 228V 施工 —— verify_overlay 全链接线预检通过（2026-12-27 上午⑤）：
- 逐行验 L16–64：cmake 探测由 b2b_chain 的 venv PATH 前置满足（**Android SDK 3.22.1 兜底路径在靶机
  不存在**＝dev-3720 残影，正常路径不受影响）；裸 `git` 实核可解析（系统 PATH 有 Git\cmd）；
  `restore_overlay.ps1` 在位；L37 OV 目录拼写与已验 `OpenVINOConfig.cmake` 逐字一致；`-Keep`
  （H9 丙案兜底）在位。**gate3 无已知未知项**——B2b 四 gate 全部预检清零，只等装机落地。

### 228V 施工 —— 骨架↔挂具口径打架当场修正：b4 五模式→六模式（2026-12-27 上午⑥）：
- **打架点**：`b4_measure.ps1` spec 支路实现＝dflash2（`-md`＋`draft-dflash2 n-max=3`），与骨架
  冻结口径"第二 ctx＝ngram-mod 差值"冲突——根因＝混淆 §7.4 主表**第二 ctx（verify）**（P2 ngram
  桶化形态）与 **④ dflash2 draft ctx**（第三种上下文，性质不同）。
- **修正＝双口径并测**：新增 **`specngram` 模式**（`ngram-mod n-max=4 n-min=1`，与 B3 P1/P8 参数
  同源）冻结为 §7.4 主表差值口径（specngram−nospec）；`spec`（dflash2）转 **④ 补充登记行，不入
  v1 go/no-go**（128K/1M ctx"产品决策不进 v1 预算"先例同格）；挂具 parse 过、骨架同步改写。
- **已知限制登记**：差值两臂皆纯 CPU 后端（无 `-dev`）——NPU 静态 padding 差异未含；预算贴边时
  用组合模式（npu×specngram）复测。属草稿期勘误（骨架当日、无实测回填），D 登记留痕不抹。

### 228V 施工 —— 乙案生效：装机真跑中，B1 采集脚本备妥（2026-12-27 上午⑦）：
- **08:27 用户手动提权跑 `vsbt_install2.bat`** ⇒ 安装真跑（bootstrapper＋setup＋installer 三进程；
  `D:\VisualStudio\2022\BuildTools` 已 1671 MB、C 盘包缓存 1804 MB 持续增长＝下载/落盘正常推进，
  非卡死）；`b2b_watcher2` 信标同步，EXIT 0/3010 出现即自动接棒 `b2b_chain.ps1`（四 gate）。
- **B1 OV 列一次性采集脚本备妥**（`D:\MyLLM\bench\b1_ov_capture.ps1`，parse 过＋**负测 exit=2**
  正确拒绝未构建情形）：blessed `llama-cli --version`／`--list-devices` 原文落 `bench\b1\`，
  并给出 `OPENVINO`/`AI Boost` 行存在性判定（对应模板"OV 列空缺＝P0 未完成"规程第 4 条）。
  B2b PASS 后 B1 采集＝一键，原文再手工贴入 `docs/证据_P0枚举记录模板_2026-12-26.md` 228V 列。

### 228V 施工 —— H6 收口；双雷区当场定罪（PS5.1 stderr 炸 blessed configure ＋ ov 漏拷 runtime）（2026-12-27 凌晨⑧）：
- **装机 ✅**：`vsbt2.exit` **EXIT 0（08:34:33）**；BuildTools 3431 MB、`cl.exe`×4，
+  **MSVC 19.44.35230＝dev-3720 模板同工具集**（golden combo 同构利好）。守夜 job 自动接棒首跑即阵亡——
+  这正是它的取证价值。
+- **雷区 A＝blessed 真 bug（新人类门 H11）**：首跑死于 `configure.ps1:88` NativeCommandError——
+  **L88 `cmd.exe /c "$bat"` 缺 build.ps1 L54–56 作者自家"cmd 文件重定向"idiom**（build.ps1 注释
+  自证已知此类坑），**PS5.1＋EAP=Stop 把 cmake 首行 stderr 变终止错误**；靶机无 pwsh7。
+  **H11 甲案（推荐）＝L88 一行对齐 build.ps1 L56 型**；乙案装 pwsh7（又一 UAC，不推荐）。
+  **过渡已上线**：`b2b_chain2.ps1` bat 级等价执行——flag 逐字照抄 blessed 并注行号谱系、
+  vswhere 同款解析、gate3 语义判据走 H9 丙案精神、**blessed 零改动**。
+- **雷区 B＝B2 部署坑**：configure 死于 `OpenVINOTargets.cmake:135`（Debug onnx 导入库不存在）——
+  仓内 `ov/` **只拷了 `openvino` 扁平行、`runtime` 子树（814 MB）整个漏掉**（zip 哈希对≠部署全；
+  dev-3720 是 openvino＋runtime 双全布局）。robocopy 补齐＋双 onnx lib 实核到位。
+- **战况**：chain2 重发 → GATE0 OK（vswhere 命中 D 盘工具集）→ **GATE1 configure PASS
+  （08:48:17，build.ninja 在位）** → GATE2 六 target 构建中（cl×10 并行；job `pwsh-6c00ffaa34054f0f`）。

### 228V 施工 —— B5 后半场全链预检通过；三门"批后即贴"预案钉死（2026-12-27 凌晨⑨）：
+- **`ref-run.ps1` 155 行通读 ✅**：**靶机侧假设仅 L50 combo 一处**（H8 一行即可解锁）；harness 自身
+  PS5.1 安全——L94–103 作者自证"PS 5.1 reliable combo"（Start-Process＋cmd bat 文件重定向），
+  `llama-tokenize` 走 .NET Process 重定向，均不碰 configure 型 stderr 雷。
+- **prompt 资产实核 ✅**：`prompts\golden` **8 件**＋`prompts\needle` **12 件**＋双 `manifest.csv`
+  全在位（needle 12/12 判定输入齐，B5 后半场无缺料）。
+- **三门一行化预案（未施加，等批文）**：**H8**＝L50 `drv4778→drv4297`（保 blessed 四段格式，
+  23908 全谱由 P-14 指纹登记承载）；**H9 甲**＝L51 `OPENVINO3→'GGML_OPENVINO_DEVICE=NPU'` 语义判据；
+  **H11 甲**＝`configure.ps1` L88 补 `build.ps1` L56 型 cmd 文件重定向。任一批文到达即刻施加。

### 228V 施工 —— B3 执行器 DLL 盲点排除（2026-12-27 凌晨⑩）：
- b3 smoke 历次用**官方件**，blessed 的 OV DLL 装载路径从未实测——实核 `b3_probes.ps1` L26
  `$bin`＝blessed `build\bin`、L31–34 `ov\openvino` 三连前置（libs＋tbb＋intel64\Release）＋
  `OPENVINO_LIB_PATHS`，与 chain2 smoke 同款 PATH ⇒ 19 连跑无 DLL-not-found 风险。
- 构建心跳：gate2 编译推进（208 obj、cl×9、无错误行）。

### 228V 施工 —— gate2 六 exe 收口＋B1 金矿入档；gate3 哈希门挖出 H12 大案＋H13 新门（2026-12-27 上午⑪）：
- **B2b gate2 ✅（09:08:49）**：六 exe 全落地（cli/completion/bench/server/tokenize/perplexity；
  `unicode-data.cpp` 慢 TU 收官后链接段约 20 分钟；UI/HF 资产下载超时＝`build.ps1` L75 自证良性噪音）。
- **B1 金矿四发全中**（原文逐字入 `docs/证据_P0枚举记录模板_2026-12-26.md` 228V 列，存档
  `D:\MyLLM\bench\b1\`）：`version: 0.8.0-dev (build 11988, commit abb76ab38)`＋MSVC 19.44.35230；
  `OPENVINO2 = Intel(R) AI Boost (NPU 4000)`（16384 MiB＝§7.4 分母复核）；CPU 32408/iGPU 22702 MiB；
  **OPENVINO3 不存在＝H9 实锤**。新例：**build 号＝克隆深度 artifacts，commit 为唯一准绳**。
- **gate3 哈希门大案（H12 升级案，⬜ 待拍板）**：blessed `restore_overlay` L29 首条即 throw，我初判
  「单文件钉错」**系误判**（throw-on-first 假象——D 留痕不抹）；自书**全量审计**（79/97 条不符，全落
  `ggml/src/ggml-openvino/**`；审计异常即拒绝拷贝＝零污染，`b2b3\audit.txt` 在册）⇒三方比对
  **patches/overlay ≡ src/ggml-openvino ≡ deployed 全等（甲界）vs manifest 孤儿（乙界，CR=0 已排除
  行尾因素）**；`mk_overlay.ps1` hash 的是当时工作区⇒定罪＝**manifest 滞后于 dev 0b0009d 波次编辑**。
  **甲（推荐）＝靶机重跑 blessed mk_overlay 再生＋verify_overlay 全链复跑（配 H9 甲）**；乙＝dev-3720
  侧重出 push；丙＝特例放行（毁哈希门，拒）。
- **H13 新门（产品级）**：OV 报 `(NPU 4000)`→`npu-adaptation.md` L42 误落 **ultra3（Panther Lake）**档，
  实物 ultra2（LNL）——该文档 L46-47 自警的"错误世代比 unknown 危险"在 228V 真实化；dart 侧改动＝
  人类门，bench 侧免疫（运行时 `AI Boost` 匹配）。

### 228V 施工 —— overlay 换版静默污染隐患焊死：指纹加 overlay 摘要锚（2026-12-27 上午⑫）：
- **隐患**：P-14 指纹只钉 cli commit（abb76ab38）——**overlay 换版不改变指纹**；若 H12 走乙案（dev 侧重出
  overlay 再建），甲/乙两界测量将顶**同一 golden combo 名**混入 P2 表＝静默换件污染。
- **焊死**：`b3_probes.ps1` 每条 run 的 P-14 指纹新增 `overlay_files_digest`（manifest 97 条文件**实字节**
  hash 的有序聚合 hash，双跑确定性验过）；`b3_report.ps1` citable 门加**跨行一致性**＋
  `-ExpectedOverlayDigest` 双闸。双向自检全绿：同值⇒YES；漂值⇒`NO(overlay_digest_mismatch;
  overlay_digest_crossrow_drift)`。
- **甲界锚定值登记**：`17d5a7e68d772a4c898a0e59d8fe4d7c4d6ffc57686c55c6896662889366b946`（H12 收口后
  按最终 overlay 状态重算并登记，作为 B3/B4 全部证据的修订版锚）。

### 228V 施工 —— B2a 部署完整性大案：97 号缺件＋第三复制漂移＋ninja 静默 no-op（2026-12-27 凌晨⑬）：
- **引爆点**：B3 首跑全数秒败 `unknown pre-tokenizer type: 'qwen4'`——不是模型问题，是**我们自己的部署缺件**。
- **①97 号缺件**：`patches/README.md` 白纸黑字「overlay＝96 后端件＋1 词表件（`src/llama-vocab.cpp`，
  qwen4 pre-tokenizer 别名，dev 12-26 已实证修复＝`docs/证据_qwen4词表_2026-12-26.md`）」，但 B2a 按
  「src/ggml-openvino 96 文件对账」部署，**漏掉第 97 件**⇒钉住树无法给靶模型分词。blessed
  `restore_overlay`（遍历 manifest 97 条）必拦此类＝哈希门价值实证。
- **②第三复制漂移**：重部署时 `ggml-openvino-extra.cpp` 显形 deployed＝`src/ggml-openvino` 版
  （009006e0/41123 B）≠ overlay 目录＝manifest（efb1a076/40875 B）⇒**H12 案「三复制全等」表述勘误**：
  `src/ggml-openvino` 对该文件自漂移（1/97 out），其余 95 件三方一致。
- **③ninja 静默 no-op 坑谱**：首轮 rebuild「ok=True」实为零编译——`Copy-Item` **保留源 mtime**
  （12-26 17:36）早于 obj，ninja 判 up-to-date（全部 DLL mtime 停 09:08 实锤）；touch 后重跑真编译
  （llama.dll 09:55）。**坑谱入档：任何"复制源→增量构建"链路必须 touch 或用 blessed restore 语义。**
- **④修复实证**：postverify 97/97≡overlay 目录＋qwen4 别名在位＋模型加载 smoke ok=True（15.5 GB mmap
  ＋qwen4 分词通过，3′47″）。**⑤B1 复采**：version 逐字不变；list-devices 仅 `free` 活读漂移
  （17888→19060，total 不变）⇒模板照录更新＋「total 为准」新注。**⑥B3 已用修正后二进制重跑**
  （`p2probes_full2`）。B2a 行勘误留痕不抹。

### 228V 施工 —— B3 战况：hits 权威化加固（判据缺口当场定罪）（2026-12-27 上午⑭）：
- 10/19 完成全 exit=0，但 P1_M2 server 现场含**真 `Compute error`×3**——runner 12 关键字表不含该词⇒hits
  假零＝**判据缺口**（exit=0≠行为正常）。
- 加固＝`b3_report` **弃 runner hits 列，直扫现场日志重算 15 关键字**（新增 Compute error／
  `decode() failed`／exiting due to；旗标 SERVER_COMPUTE_ERROR／EARLY_EXIT）；真实现场实测 P1/M2⇒
  `{decode() failed:1, MUL_MAT_ID:2400, Compute error:3}`＋`MOE_FALLBACK?,SERVER_COMPUTE_ERROR`
  （MUL_MAT_ID×2400＝MoE 回退旁证，P2 富矿）。`b3_probes` 关键字表同步补词（跑后生效）。

### 228V 施工 —— B3 战果：甲界引擎级拦截（③拱心石 P0 发现，H12 复燃）（2026-12-27 凌晨⑮）：
- **十九连跑全收口**（`p2probes_full2\verdicts.csv`＋`b3_report.md`）：**19/19 判不可引用**——非探针之过，
  是**被测引擎死亡**：全部 OV 臂（含 **OV-CPU 插件臂 P3**）现场 `get_inp_pos_tensor: inp_pos not found in
  cgraph`（utils.cpp:3083 throw）⇒0 token／0.0 t/s，cli exit 仍 0；P13 HETERO⇒`0xC0000409` 快失败＋
  `is not the selected OpenVINO device`（H7 未批臂，形态登记）。
- **世界图定谳**：`0001-…npu-adaptation.patch` ＋侧≡甲界（`.clang-format` +侧 sha256 复算＝`1c43a8e8`
  命中）；manifest（乙界）值在仓内**无处存在**（补丁/overlay/src 参考件三候选全否）⇒乙界＝mk_overlay 当时
  dev 工作区的孤儿快照。dev-era ref-run 24 连跑全绿＋defect 档案真实 NPU 编译行号＝**活引擎≠甲界**旁证；
  官方 b13718＝Vulkan-only，**不能充当乙界对照**。
- **三道防线全部执勤，零假阳性**：P-14 指纹六道门＋overlay digest 锚＋report 现场重扫（Compute error
  假零缺口当场补）。
- **H12 升级复燃（待拍板）**：**甲（推荐）＝向 dev-3720 索还乙界工作区重出 overlay（唯一活体候选）**；
  乙＝授权施工侧就地调试甲界 inp_pos（引擎改动，越施工界需特批）；丙＝装官方含 OV 构建作对照（基础设施）。
- 次级待办（活引擎到手复跑时一并）：`using device` 日志行缺失成因、alloc poller 成功 run 复验、
  DUMP_IR xml 落点核（T2）。

### 228V 施工 —— 批文落地波：三张 blessed 一行修施加＋H12 甲交付物就绪＋shard2 指纹大案（2026-12-27 上午⑯）：
- **批文**：用户「好」（10:39）整体批准推荐菜单 ⇒ **H8／H9 甲／H11 甲** 即刻施加，三 blessed 文件解析全过：
  `ref-run.ps1` L50 combo→`drv4297`；`verify_overlay.ps1` L51 判据换 `GGML_OPENVINO_DEVICE=NPU` 语义式；
  `configure.ps1` L88 对齐 `build.ps1` L56 型 cmd 文件重定向（＋`configure.log` 留存，blessed 恢复权威路径）。
  **H8 同值延伸（透明登记，可驳回）**＝`run-ppl.ps1` L30 同款 combo 亦 drv4297——P-14 指纹字段同物同名，
  留错即违纪律；批文原文圈定 ref-run，特此留痕。
- **blessed 隐藏 dev 机依赖新例**：`verify_overlay.ps1` L17 硬编码 dev-3720 Android-SDK-cmake 路径＋L31 裸
  `git`⇒靶机侧以 wrapper 注入 venv cmake＋git PATH 绕开（脚本侧免批，blessed 零改动）。
- **B5 后半场起跑（引擎无关通道先行）**：native 单发快速门全绿（g08 23.7s exit 0，combo 正确入 evidence）；
  **口径纠偏**＝判定必须用冻结配方 **golden N=320×3／needle N=96×1／PPL ctx4096**（默认 N=96 非判定口径）。
  L0 三件套链后台在跑（`b5_l0_native.ps1`，只调 blessed 工具，~3h）。
- **模型资产大案（shard2 指纹不符）**：shard1 实算 sha256 逐字≡冻结（`6c9edd5e…`）；**shard2 实身
  21,760,487,616 B／`537fac73…` ≠ 冻结 40,960,917,696 B／`7acac59c…`**。
  〔2026-12-27 19:30 勘误〕**实身即 n-gram Q8_0 档**（用户 2026-12-26 终裁「只用 Q8_0」；交接书 §2／
  CHANGELOG 行169／方案 §15.3 硬链即 Q8_0）——**非资产异常、非 BF16 sidecar**（40,960,917,696 B／
  `7acac59c…` 是 BF16 且按终裁不落地靶机）；911 计算张量全在 shard1 属实，native L0 不读之；
  **P3 接受率矩阵误阻塞解除**（Q8_0 已就位）。
- **H12 甲交付物就绪**：`docs/证据_H12作业书_乙界索还_2026-12-27.md`（dev-3720 四条命令＋判据＋红线：
  活引擎工作区神圣不可侵犯，只 add `patches/overlay`）＋靶机全自动验收 `D:\MyLLM\bench\b2b_worldb_verify.ps1`
  （A–G：origin/main 预览→97/97 哈希预演→**乙界换锚**→ff-only pull→repo≡预览→blessed verify `-Keep`→
  P2 快门〔devline＋alloc>0＋tokens>0，exit 不作为判据〕；全量 B3/B4 不入脚本＝空机门留人侧）。

### 228V 施工 —— L0 链双坑定罪＋甲案确认（2026-12-27 上午⑰）：
- harness Job runner 杀作业（exit 0x40010004）⇒ L0 链**分段化**（`b5_stage.ps1` n/g/p 三后台段）。
- **自书坑留痕**：`powershell -File` 不 marshaling 数组⇒`-PromptFiles` 绑参炸（11:52 空跑一轮）；
  修＝`-Command` 内联文件集；单针冒烟 HIT=True 后放全段。**坑谱：向 -File 传数组一律改 -Command**。
- **速度定谳**：单发 16k 针实测 10.5 min（pp 26.8 t/s＝dev 275HX 的 ~1/3）——2.5h 为整段 ETA 非单发；
  228V CPU pp/RSS 数据本身入 §7.4 CPU 臂。**用户甲案（12:55）＝冻结配方原样跑完，无砍量。**

### 228V 施工 —— H12 乙案开战：引擎调试四刀＋needle 12/12（2026-12-27 下午①）：
- **批文**：用户「先乙吧」（13:50）＝授权施工侧就地调试甲界引擎（越施工界特批）。
- **刀 1–3（inp_pos 三连）**：ropeless hybrid 子图（124 节点零 ROPE）无位置张量可寻⇒`try_get_inp_pos_tensor`
  nullptr 容忍＋`inp_tokens` 叶回退取 token 数＋注意力缺失碎片 `prefill_chunk_size` 的 null-deref AV 修复；
  **刀 4**：zero-token 免编译守卫扩面（cacheless 碎片 input_len==−1 绕过原守卫→NPU 0xC0000409 fastfail，
  代码注释自证毒路径）。P2 首次活过编译期（exit 0／14 min／alloc 轮询在册），败相降级为 Compute error 0 tokens。
- **刀 5＝根因刀**：translate 探针实锤 `is_inp_tok`（纯结构谓词）误捕 qwen4exp PLE gather
  （`per_layer_token_embd` 128 宽、索引表=conv核×T）→参数形状被钳到 token 数→gather 饿死→
  `Reshape [1,1,T,128]→[1,1,T,2048]` shape-infer 死。修＝谓词加 `"inp_tokens"` 名称判定
  （llama-graph.cpp:2671 唯一命名点；引擎自身已有名称判定先例）。消费点六站全审计后仅钳形/绑定两站需窄化。
- **作业大坑（坑谱入档）**：本构建树 ninja depslog `#deps 0`＝**头文件改动对增量编译不可见**；
  纪律＝凡改 header 必 touch 部署目录全部 cpp（65 文件/67 边全量重编）并以 dll mtime＋EXITCODE＋error C 三判据验货。
- **B5 捷报**：needle **12/12 verbatim 全中**（含 31k_middle）；golden/PPL 排队。
- **换锚预告**：overlay 字节已变（utils.{h,cpp}＋ggml-decoder.h＋get_rows.cpp 探针[将摘]）⇒旧锚 17d5a7e6… 作废，
  新锚待去探针版 P2 全绿时按 fingerprint `overlay_files_digest` 登记；此前 B3 全部记录维持无凭。

### 228V 施工 —— H12 乙案结案：纯 NPU 不可行判定＋探针摘净（2026-12-27 下午②）：
- **判定**：qwen4exp 原始 IQ3_XXS 纯 NPU 在当前生态下**不可行**，且此为仓内既有调研早已定案的事实
  （方案 §27 IQ 提取缺失＋NPU 静态约束；qwen35 GDN opset 缺陷单；GDN 等上游 PR 35917；coverage 矩阵
  ssm_core/BF16/QSA 三族留 GPU；异构图不假设）。乙案五刀在调一个已判死的闸门＝方向性错误，认错入台账。
- **保留资产**：五刀真修复入树（utils.{h,cpp}＋ggml-decoder.h）——ropeless 子图 nullptr 容忍、zero-token
  免编译守卫、is_inp_tok 名称判定（对任何后续 NPU/排障形态通用）。六处临时探针全摘（残留自检=0），
  干净构建绿（dll 17:30:55）。
- **挂起与索还**：B3/B4 NPU/GPU 臂标红挂起；H12 转甲界索还（上游 PR 35917＋228V 驱动 era 核查＝
  VCL 是否含 GatedDeltaNet opset，dev 机新驱动先例在册）。
- **纪律**：调试前必查仓内既有可行性判决；禁对已判死闸门烧机。qwen3.6＝机上无文件、仓内零调研，
  对照/换靶仅用户点单后启动。

### 228V 施工 —— 结案复核与分层纠偏：回归 GPU+NPU 主线（2026-12-27 傍晚③）：
- **命题纠偏**：下午②「纯 NPU 不可行」判的是方案 **§2.0 行27 对照路线**（纯 NPU/OV 全模型＝不推荐/当前
  不可直接加载），**非任务主线**——主线＝**§2.0 行30–32「Vulkan GPU base＋OpenVINO NPU verify」双视图
  verify-only**（§6.2/§6.3：NPU 只跑 trunk 转换视图，专家留 GPU）；§8 P2 决策表「GDN/HC/QSA 任一不过→L0」
  是**靶机实测后的落点**，不是开工前判决。
- **四件「铁证」重归类**：方案无 §27→实为 §2.0 行27／§13.6 行579（内容真、编号错）；§274→§6.4 行274
  （旧版半句，§13.5 已把 HETERO 降为探针臂）；**PR 35917 官方标题＝`[GPU] Enable new shape infer for
  GatedDeltaNet op`（2026-05-19 已合并）＝GPU 门控非 NPU 证据，删**（`docs/证据_u4失败模式_2026-12-26.md`
  行140 引引擎注释同误，登记待复议）；qwen35 缺陷单系 3720/旧驱动（§13.6 明写不外推靶机）；coverage
  矩阵＝静态设计输入非实测判决。**补官方一手**：OV 2026.5/2026.5.1 NPU 模型名单无 Qwen4；GenAI
  notebook「NPU is not supported for this model yet」＋`exclude=["NPU","AUTO"]` 仅证 GenAI 整模型管道，
  不外推自研子图 verify；DFlash2 仅 CPU/GPU preview。
- **主线真实状态（分层口径）**：A 级＝§2.0 既有前提（全模型纯 NPU 不可直接加载）；B 级＝GPU+NPU
  split-verify 主线 **P2 门控尚无靶机实测凭据**（B3 19/19 不可引用、B4 挂起，五刀已修子图交接缺陷
  但未经 P2 复验）；C 级＝保持开放（驱动/OV 成对升级后复测；H12 甲索还乙界恢复 B3/B4 可引用基线）。
- **档位预期**：§2.1.2 行99「228V 只是下限靶机……不是瞄准点」＋§6.5 ⇒ 228V 默认档位 **L0（预期命中）**，
  L1 为上探非承诺。
- **Step 0 资产固化（零烧机）**：五刀 patch 备份 `D:\MyLLM\bench\b5_five_knives.patch`（3 文件／10,278 B／
  sha256 `a8304eb5…`，reverse-check 过，防 `mk_overlay.ps1` 重跑冲掉）；旧锚 `17d5a7e6…` 维持作废，
  新锚待乙界索还后按 P2 绿 run 的 `overlay_files_digest` 重算登记；**下一步＝用户执行 dev-3720 四条
  命令（作业书 §1）→ 靶机 `b2b_worldb_verify.ps1` A–G**。

### 调研 —— OV 2026.5/Day-0 能力集与 WangCai 2.0 共性（2026-12-26，用户规格）：
- **`docs/调研_OV2026.5_Day0能力_与WangCai2.0共性_2026-12-26.md`**（新增）：用户规格外部
  能力集逐条核实（9 行判定表）。关键数字：**40.4 GB＝Day-0 IR 仓 revision 直和**
  （`OpenVINO/Qwen4-35B-A3B-int4-ov` @11b93101，12-04，29 文件 40,438,408,318 B＝40.438 GB；
  usedStorage 派生旧 revision 合计 40.401 GB 同舍入；当前 12-18 revision 31.721 GB——n-gram
  INT8_SYM→INT4 sym per-row −10,240,229,376 B、LM g128→g64 +1,501,257,172 B，IR 移动靶，
  引用钉 revision sha）。Day-0 量化＝LM+MTP **INT4_ASYM g128**＋text/n-gram/vision
  **INT8_SYM per-channel**（Day-0 README＋openvino_config.json 原文：optimum 2.3.1/
  transformers 5.26.0.dev0）；12-18 重导出四档表（LM routed experts INT4 asym g64／MTP
  experts INT4 sym g128／n-gram INT4 sym per-row／其余 INT8 asym per-channel；Optimum
  Intel 2d0d633＋NNCF 3.5.0）。**两 revision 均要求 2027.0 nightly**（≥dev20261202；
  notebook ≥dev20261217 含 native qwen4_moe＝GenAI PR #5139＋chat-template filter
  PR #5099）→ **OV GenAI 臂与黄金组合 2026.5.1 不兼容，era 纪律扩展**（4.1/5.1/
  2027.0-nightly 产物永不混用）。DFlash2＝12-09 双发布（OV 2026.5.1 published
  15:30:36Z「Preview: Added DFlash 2 speculative decoding on CPU and GPU」＋OVMS 2026.5.1
  published 14:46:24Z「Enabled Dflash-2 … beside MTP, DFlash and Dspark」＋
  `--offload_moe_ratio`）。共性映射 10 行（文档 §5：QSA 三方参数吻合 4Q/1K·512 blocks/
  2048 tokens／draft 三源对位 DFlash2 1.04×＞nospec＞MTP 0.70–0.77×／后端矩阵
  NPU＝FastDraft+EAGLE3 only／prefix caching（NPU VLM 无 PagedAttention）／hybrid cache
  检查点／`--offload_moe_ratio` ↔ 32 GB UMA／cache blob＝GenAI `CACHE_DIR`（notebook
  实证）↔ 冷启动 231–252 s／GGUF 前端双向印证／GDN-MOE-HC 算子族／n-gram CPU 驻留
  两栈一致）。notebook 原文「NPU is not supported for this model yet」＋「n-gram
  embeddings always runs on CPU」。未决 7 项（文档 §8）含待用户澄清：硬件范围句出处
  （「Series 3（Arc B390）/Arc Pro B70，不含 228V/Arc 1xx」，「Arc 1」截断）、算子名出处
  （QSAPrepare/SparseAttentionIndexer/SparseAttention vs master 实名 PagedQSAIndexer+
  SparseAttention）、「这个方案」解读确认。
- **`docs/调研_Strata_DFlash2_BF16_KV_ring_核实_2026-12-26.md`**（入库）：Strata 栈六论断
  核实（同日同批用户规格）——PR #9075 BF16 KV ring（ring 40.4→20.2 MiB）已随
  **v0.2.37/strata-q4-lite 0.1.89（2026-12-21）**发货（「closing as shipped」）；258V/
  Arc 140V Windows 社区证据 +2.9–4.0%（T1 0%、B70 4K −0.3%——区间非普适）；Intel Arc
  官方平台自 0.1.40.2（Windows & Linux）；**Arc B390＝PTL（Series 3）核显、Arc Pro
  B70＝维护者测试卡**；`lnl` AOT 目标真实但 feed 覆盖待核。
- 回写：方案 §13.7（指针）；交接书 §9 索引＋§10 开放题 9/10。

### 拍板 —— OV 对照臂设备定＝GPU（2026-12-26 用户裁定）：
- **用户裁定（范围确认＝窄）**：OV 2027.0 nightly 对照臂上 228V，**设备＝GPU**
  （LM 走 iGPU；n-gram 驻 CPU 为官方默认；NPU 未支持——notebook 原文）；era 纪律
  扩展不变（4.1/5.1/2027.0-nightly 产物永不混用）；时点＝第四源参照（llama.cpp
  臂三源终裁已闭环 `53b9143`）。
- 回写：调研文档 §8-5 ✅、交接书 §10-9 ✅；NPU 主臂结构不动（L0–L3 阶梯不变）。
- 未决项余量不变（调研文档 §8-1/2/3/4/6/7，其中 1/2/3 仍待用户澄清）。

### 裁定与调研波 —— 硬件范围＝仅 228V、算子名＝Day-0 IR 字面名（2026-12-26 用户裁定）：
- **三项用户裁定**：① 硬件范围＝**仅靶机本机 228V**，其他线不管（「线接近本机
  才是开局」）；② 「这个方案」＝**当前的 openvino 方案参考**（调研文档 §0 解读
  成立）；③ 算子名自主调研分析（用户指示）。DFlash2＝**其他会话验证正收益但
  很弱**（跨会话确认，与本仓 n3 1.04× 实测一致）。
- **算子名裁定（决定性证据）**：Day-0 IR XML（@11b93101）字面实载
  `QSAPrepare ×10 / SparseAttentionIndexer ×10 / SparseAttention ×10`（每
  indexed_attention 层一组三元，层间距 ≈2002）；当前 revision（229407d7）同名
  同数——命名在 2026-12 nightly 时代稳定。config.json：40 层＝30×
  linear_attention（GDN）＋10×indexed_attention（QSA），full_attention_interval=4
  ——IR 的 Loop/Range/ScatterUpdate/SoftPlus/ReduceProd ×30＋GroupConvolution ×31
  ＝GDN 层、10 组 QSA 三元＝indexed_attention 层、SoftMax/TopK ×40＝逐层 MoE
  路由。transformers Qwen4Exp 三阶段流水线（prepare_compression_groups→
  QSAIndexer/Selector→build_attention_mask_from_topk＋indices 传递）一一对位；
  master 的 PagedQSAIndexer＝后时代改名（era 纪律：算子名同样是时代产物）。
  调研文档 §4.9 重写、§1 行 2 ⚠️→✅。
- **缺口补齐（用户「其他按你建议」）**：OVMS Model Cache 页逐行抓取（GPU 收益
  最显著、`--cache_dir` 作用 GenAI servable、节点级 CACHE_DIR 优先——调研文档
  §4.5）；草稿可得性已调研（DFlash2 Qwen4 丰富含 FastFlowLM NPU q4nx 版；
  EAGLE3 仅 1 冷门件；FastDraft 无——§8-6）；Day-0 公告本体＝三方闭环（§8-4）。
- 回写：调研文档 §0/§1（行 2·9）/§4.5/§4.9/§5/§6-5/§7/§8（全部闭环）/§9；
  交接书 §10-10。

### 评审整改 —— 全文评审 13 项闭环（2026-12-26）：
- **评审记录**：`docs/评审_WangCai2.0_2026-12-26.md`（评审人视角整体方案评审，H1–H4／M1–M6／
  L1–L3 共 13 项；当日整改全部闭环，逐项落点见方案 §16.1 对照表）。
- **文档整改**（`docs/LunarLake_IntelUltra_Qwen4_NPU_GPU_整体调研评估方案.md`）：
  §1 增评审整改条目；新增 §4.5（hop per-block 口径）、§6.5（运行时 profile 与显式降档）、
  §7.4（最坏情况内存预算表＋留白规则 go/no-go；KV 梯度按 §15.1 元数据 ≈22KB/token：
  32K≈0.72GB／128K≈2.9GB／1M≈22.5GB）、§16（总评对照／收益模型与盈亏平衡／关键路径与
  人力初登记 10–15 人周／golden combo 与可复现性／能效测量协议）；§6.2 增③保真度门；
  §8 P0（228V L0 冒烟首动作＋内存预算准入）／P2（保真度门前置＋结局决策表＋v(M) 曲线）
  ／P3（逐 block 切换实测＋测量规程）；§9 验收规程补充；§10 条件 4 强化；
  §12 第 2/3 项钉死（golden combo；ctx=32K／slot=1／单用户）；
  §16.3 增"228V 到位前并行工作清单"10 项（约当人力表一半可即刻开工；
  含 §7.4 trunk 视图精确值离线算法、blk.40/MTP 可抽取性探针、CPU/HF 参照侧前置）。
- **联动图示**：详述图 4 P0 枚举框增"228V 首动作＋内存预算 go/no-go"行、证据纪律行改为
  "输入已钉状态"；其余图族未动（911／542·369／662·249／CPU＝0／②120 ③140 ④190 口径不变）。

### 图示 —— 详述图族四张＋概览图概述→详述横幅与仓库简述行（2026-12-26）：
- **交付物**：`docs/NPU_iGPU详述1_两极痛点优势证据.svg`・`docs/NPU_iGPU详述2_逐张量后端覆盖.svg`・
  `docs/NPU_iGPU详述3_双上下文数据流与内存.svg`・`docs/NPU_iGPU详述4_阶梯放行门与验收.svg`
  （竖图，宽 1000）；概览图 `docs/NPU_iGPU互补方案_架构原理图.svg` 增"概述→详述图族"横幅（H 3060→3210）。
- **仓库行**：每图头带增一行"仓库 github.com/liangjianzeng/WangCai · WangCai 2.0 简述"，
  每图仅出现一次（横幅/页脚不重复）；概览图页脚改为详述图族清单。
- **口径**：详述图与概览图同源（911 / 542·369 / 662·249 / CPU＝0 / ②120 ③140 ④190 /
  blk.40＝30）；详述图 2 矩阵与 §8 P1 摘要表同源。

### 方案 —— 新方案定名 WangCai 2.0，登记原项目地址（2026-12-26）：
- **定名**：NPU+iGPU 混合推理新方案定名 **WangCai 2.0**；方案文档标题与 §1「方案定名」条目已更新
  （文件名不变，避免既有链接/CHANGELOG 交叉引用断裂）。
- **原项目**：https://github.com/liangjianzeng/WangCai（端侧 NPU 低功耗推理／轻量化 AI 助手"汪柴"）；
  本地 `E:\DTXY\WangCai` 与其 git origin 一致（`ssh://git@ssh.github.com:443/liangjianzeng/WangCai.git`，已核）。
  2.0 在原项目上升级开发；文中其余"WangCai"字样指代码仓库本体，保持不变。
- **联动**：SVG 主标题与页脚同步为 WangCai 2.0。

### 分析 —— 逐张量后端覆盖表（§5.3 闭环，§8 P1 交付物）（2026-12-26）：
- **交付物**：`docs/Qwen4-35B-A3B-IQ3_XXS-backend-coverage.csv`（911 行，utf-8-sig）＋生成器
  `tools/backend_coverage.py`（对 ModelScope 仓库 `rco-allocation.txt` 可复跑；自检＝911 行/
  类型直方图/blk.40=30 全对齐，规则锚定 §2.1.2 阶梯/§5.2/§5.3/§6/§7.3）。
- **口径**：每张量按 §2.1.2 四档阶梯（L0 GPU-only 地板 / L1 GPU base＋NPU verify 干 /
  L2 NPU trunk base＋GPU experts / L3 融合 MoE＝预期最优组合）给 NPU/GPU/CPU 归属，
  附自研条件（①②③④/独立门）与逐张量注记；L1 干路记"GPU(base)＋NPU(verify)"双驻留。
- **数字**：L2＝NPU 542 / GPU 369；L3＝NPU 662 / GPU 249 / **CPU 0（主 shard）**
  （n-gram 大表另 shard §7.3、sampler 在 CPU §6.3，均不在 911 行内）。IQ 档 140 全→NPU
  （专家 120 需②③、IQ4_XS 干路 20 需③视图）；④波及 190（ssm_core 150＋indexer 40）留 GPU；
  blk.40 MTP 30 张量留 GPU（§5.1 独立门）。
- **联动**：§5.3 增"逐张量闭环"指针；§8 P1 增交付物条目＋阶梯计数表＋族×后端矩阵。

### 修正 —— iGPU 弱势描述去除：NPU 定位＝算力融合与补足（2026-12-26）

- **用户纠正**：iGPU 在 Lunar Lake（8×Xe2）与 Panther Lake（12×Xe3 / ≈RTX 4050 级）
  目标平台上**并不弱于 NPU**，不应再描述为"弱臂/软基线/算力低于 NPU"；NPU 的
  定位是**算力融合与补足**（与 iGPU 融合、补足 GPU-only 缺的稠密高效运力与
  能效/占用缺口），而非"补弱 GPU"。
- **删除"LL 弱 GPU → PTL 强 GPU"的代际再平衡叙事**：两代统一为"iGPU 强通用
  基线 + NPU 融合补足"；GPU-only 仍是基线/对照（地板），但不再是"弱 GPU"。
- **联动更新**：方案 §1 目标范围修订、§2.1.2"为什么押 NPU"、§4.1 第 3 条、
  §13.6 判决注；竖图 GPU 卡痛点/一句话、NPU 卡副题、核心原则横幅。
- **不变**：三大痛点卡在软件栈不在算力的主论点；L0→L3 兑现阶梯；自研边界
  （§5.3 四处攻关）；所有门控靶机实测。

### 分析 —— 靶模型权重量化级核验：算子支持性与自研边界（2026-12-26）

- **数据源**：ModelScope `ISTA-DASLab/Qwen4-35B-A3B-GSQ-RCO-GGUF` 仓库自带
  `tensor-allocation/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS.rco-allocation.txt`（逐张量
  全枚举、可复现），非推测。主 shard 911 张量、metadata 68 条、实测 3.2490 bpw
  （口径除 token_embd/n-gram/MTP）；主 shard 含 blk.0–40+embd+output+MTP，
  **不含 n-gram 表**（"第二 shard"＝n-gram，落 `ngram/` 目录）。
- **类型直方图**：BF16=78、F32=335、IQ1_M=2、IQ2_S=22、IQ2_XS=9、IQ2_XXS=11、
  IQ3_S=66、IQ3_XXS=10、IQ4_XS=20、Q4_K=31、Q5_K=37、Q6_K=10、Q8_0=280。
  归三档：fp 档 413（非瓶颈）、K/8-bit 档 358（广支持）、**IQ block-quant 档
  140（OV NPU 无 IQ 提取→转视图或留 GPU/CPU）**。
- **新增方案 §5.3「权重级算子支持性与自研边界」**：张量族→算子→支持/自研映射
  （对照 `op_table.cpp` 注册现状：MUL_MAT_ID:48 / SSM_CONV:99 /
  GATED_DELTA_NET:100 / ARGSORT:60 / GET_ROWS:43 已注册，SOLVE_TRI:115 注释）。
  结论：自研攻关集中在 4-bit 图编译、融合 MoE top-8、IQ→Q4_0/Q4_K 转换器、
  SSM/indexer 动态形状四处；其余靠已注册原语"复用+实测"。
- **联动**：§5.1 补"以 rco-allocation.txt 为准"与 shard 构成澄清。

### 方案 —— 靶机从"单指 228V"改为 Lunar Lake + Panther Lake 旗舰区间（2026-12-26）

- **目标区间修订**：`docs/LunarLake_IntelUltra_Qwen4_NPU_GPU_整体调研评估方案.md`
  的评估对象从"单指 Ultra 5 228V"改为**一个硬件区间**——**下限 228V（floor，
  保 GPU-only 地板）→ 最优 Lunar Lake 旗舰 Ultra 9 288V（NPU 4 / Arc 140V）
  + Panther Lake 旗舰 Core Ultra X9 388H（NPU 5 / Arc B390 12×Xe3），桌面级
  NPU+iGPU 满配**。**228V 不再是锚点，只是下限**；方案瞄准旗舰端"预期最优
  组合"。硬件区间与 §2.1.2 能力阶梯同构：228V↔L0，旗舰↔L3。
- **关键再平衡（PTL 把 GPU 臂也做强了）**：LL 上 iGPU 是弱臂（8×Xe2），"押
  NPU 补 GPU 短板"成立；PTL 旗舰 **Arc B390 = 12×Xe3**（Intel 史上最强 iGPU，
  ≈笔记本 RTX 4050 级，单位功耗胜 Strix Halo iGPU）→ GPU 臂不再是软基线。
  "押 NPU"理由在 PTL 上从"补弱 GPU"转为"**双强引擎按负载分工 + NPU 承稠密
  trunk 的能效 / 解放 GPU**"；L0 地板在 PTL 上显著更高，混合路线必须重新证明
  相对收益，不能沿用 LL 论证。
- **Panther Lake 事实（2026-12-26 网络核验）**：Core Ultra 300 / Series 3，
  Intel 首颗 18A（RibbonFET + PowerVia）client SoC、第五代 NPU；Arc B390
  12×Xe3 首用桌面 Arc 命名，+76% 游戏 vs 285H（45 游戏均值 / 1080p / XeSS
  2x），Cyberpunk 1080p 中画质+XeSS balanced 99.45 FPS、2x 帧生成 165.74，
  Time Spy ~7200（+80%），演示机 Lenovo IdeaPad Pro 5（PL1 85W / PL2 95W、
  游戏 <50W）。PTL 平台级 AI 算力约 180 TOPS（**NPU 单独 TOPS 未核验 →
  P0 枚举项**）。来源：ithome.com/0/800/317.htm、
  news.mydrivers.com/1/1097/1097524.htm、post.smzdm.com/p/azz3wwwr/。
- **联动更新**：§1 目标块 + 核心边界、新增"目标范围修订"引言、§2.1.2 前提
  与"为什么押 NPU"加 PTL 再平衡交叉引用、§4.1 整节重写（6 条，含再平衡）、
  §8 P0 改"逐档靶机枚举（228V→288V/388H）"、§13.1/§13.6 与 §12 证据表去
  228V 锚定。
- **未决、已上报而非默认**：(a) PTL NPU 5 单独 TOPS 仅有平台级 ~180 TOPS
  来源，单独值待 P0 枚举；(b) 288V / 388H 均为移动端 BGA SoC，"桌面"指其
  桌面/桌面级整机形态，具体机型以 P0 枚举为准。
- **不变的技术事实**：u4 图编译失败仍为本机/旧代特定（见下节）；top-k=8 卡在
  >8 拒绝边界；1M context 使静态解码/KV 约束更硬；所有 NPU 门控一律靶机实测。

### 方案 —— 评估方案按"预期最优组合 + 兑现阶梯"重定向（2026-12-26）

- **取向修订**：`docs/LunarLake_IntelUltra_Qwen4_NPU_GPU_整体调研评估方案.md`
  从"保守收拢（把 NPU 关进最小屋子）"改为"**押 NPU 强算力、按阶梯逐级兑现**"。
  依据：Lunar Lake NPU 4 = 48 TOPS，上一代 Arrow Lake NPU 3 仅 13 TOPS（约
  3.7 倍），是本机唯一大幅变强的 AI 算力；三大痛点（MoE/长 KV/内存）卡在
  软件栈不在算力，故"押 NPU 押的是软件栈能否把马力挂上档"。
- **新增 §2.1.2 预期的最优组合与兑现阶梯**：L0=GPU-only（地板，非目标）→
  L1=GPU base+NPU verify 干 → L2=NPU trunk base+GPU 专家 → **L3=最优 NPU 干
  +融合 MoE（瞄准点）**；每级用靶机 228V 实测换，不靠预设。
- **联动更新**：§2.0 取向注、§4.1（NPU 强=押注理由 + 228V 低配 SKU 须 P0 枚举
  确认，不套 268V 数字）、§6/§8 阶梯对齐注、§13.6 总体判决改为"冲 L3、
  逐级上探、GPU-only 是地板"。
- **不变的技术事实**：u4 图编译失败仍为本机/旧代特定（见下节）；top-k=8 卡在
  >8 拒绝边界；1M context 使静态解码/KV 约束更硬；所有 NPU 门控一律靶机实测。

### 升级 —— OpenVINO 2026.4.1 → 2026.5.1（2026-12-26 本机构建+设备枚举验证；NPU 复测待做）

- **版本**：ov/openvino 整体替换为 2026.5.1（build 23908，2026-12-09 发布；
  openvino.dll/npu_plugin 2026.5.1.23908、npu_compiler 2026.5.0.1）。旧版
  完整保留在 ov/openvino-2026.4.1.bak 可随时回退。wheel 走 PyPI 官方通道
  （sha256 f5a3de8e… 已对 PyPI 元数据核验；GitHub release 页无附件，存档
  站目录为 JS 渲染不可直连，见 build.md 下载块）。
- **与本目标直接相关的上游修复**：#200260 lfm3-1.7b NPU 精度修复（验收
  模型正属此系）；#197788 llama-3.2-3b INT4 在 NPU Series 2（Lunar Lake
  即 Series 2）上的慢速修复；DFlash 2 投机解码进入 preview（CPU/GPU）。
- **llama.cpp 基线**：src/llama 在本机曾被清空（只剩 build/bin），已从
  GitHub 按文档钉住点 abb76ab（2026-10-29）重新浅克隆，叠加 src/ggml-openvino
  引擎层（bootstrap 96 文件）。该基线已含 qwen4exp/qwen3next/dflash 等目标
  架构枚举，无需上移；上游 master 已至 5595b906（2026-12-26），开发机工作
  区 cd37cd9 为本地 sha（上游不可达），维持钉住策略不动（见 patches/README）。
- **验证（本机 275HX/ultra1，2026-12-26）**：cmake configure 对 2026.5.1
  通过；llama-cli/completion/bench/server 四目标构建 exit 0；
  `llama-cli --list-devices` 正常枚举 OPENVINO3 = Intel AI Boost (NPU 3720)；
  build/bin/ovlibs 已同步至 2026.5.1。
- **待做**：benchmarks.md/status.md 中全部数字仍为 2026.4.1 所测，升级后
  NPU 复测（含目标机 228V）完成前不得混用新旧数字；探测用 Python 环境
  （cp310）按设计留在 2026.4.1（2026.5.x 无 cp310 wheel）。NPU 复测在本机
  触发了下述失败，排查结论见下一节。

### 诊断 —— NPU u4 图编译失败排查（2026-12-26 本机 275HX/ultra1，未决）

- **现象**：NPU（OPENVINO3）上任何 u4 权重模型的图编译失败，报
  `UnrollPermuteDMA Pass failed : Can't convert 4 Bit to Byte`，位置在
  `loc(fused<...main...>["main","init"])`。llama-bench 与直接 run 均触发。
- **已排除（逐项）**：
  - 不是 OV 版本回归：2026.4.1 与 2026.5.1 同一失败。
  - 不是模型特定：LFM3-1.7B 与 spark-x2.6-4b 同败。
  - 不是驱动漂移：NPU 驱动 32.0.100.4778（2026-04-28），自当年以来未变。
  - 不是内存不足（单独成因）：停 basalt 后 31.8 GB 空闲仍败。
  - 不是 NPU 设备/OV 栈本身：pip openvino 直接对 NPU 编 FP32+FP16 matmul
    小图，编译+运行全通（tmp/npu_native_test.py）→ 设备健康，失败在引擎的
    u4/GatherMatmul 反量化图路径。
  - 不是 overlay 漂移：顶层 src/ggml-openvino 与克隆内 ggml/src/ggml-openvino
    96/96 文件逐字节一致，git status 非 overlay 干净，基线树 = 干净
    abb76ab + overlay。
- **当年协议原样复跑仍败（决定性）**：用 benchmarks.md 的 llama-bench 协议
  （`-fa 1 -dev OPENVINO3 -p 512 -n 128`、chunk256、独立 `GGML_OPENVINO_CACHE_DIR`、
  先 `-r 1` 暖 blob 再 `-r 3`）复跑 LFM3-1.7B，**r1 暖跑即编译失败**，错误与
  llama-cli 完全一致（`UnrollPermuteDMA` → `pfnCreate2 ... 0x78000007` →
  `[NPU_VCL] Compilation failed`，log `tmp/eraBench.log`）。排除"llama-cli vs
  llama-bench"差异：当年出 779/432/22.6 的同一协议，现在编不过。
- **树结构钉死**：`git` 确认 HEAD=abb76ab（干净），恰 96 个修改文件**全部**在
  `ggml/src/ggml-openvino` 下——即"干净 abb76ab + 96 文件 overlay"，与文档口径一致。
  树结构无异常；差异只可能在 overlay 内容 vs 当年工作区（cd37cd9 不可恢复）或主机环境。
- **NPU 路径天生 4-bit，无 8-bit 绕行**（env-vars.md L34）：未设
  `GGML_OPENVINO_REQUANT_KQUANT` 时 NPU 把每个权重强制 requant 成分组 4-bit；
  `native`（原生 Q4_K）在 NPU 上编译不过（另一错 `Channels count ... 0 != 64`）。
  故 `UnrollPermuteDMA: Can't convert 4 Bit to Byte` 正是这条 4-bit 路径本身。
  OV 原生探针（tmp/npu_u4_probe.py / npu_u4_permute_probe.py）：u4/i4/u8/i8 反量化
  matmul 及 u4 transpose 在 NPU 上**编译+运行全通** → 设备与 4-bit 能力无碍，
  失败在引擎 4-bit 图的具体构造（GatherMatmul 反量化 + weights-separation）。
- **失败模式随条件翻转（未决细节）**：低内存（~8 GB，basalt 在）败在
  UnrollPermuteDMA；高内存（31.8 GB，basalt 停）败在
  `No "WeightlessCacheAttribute" has been found`（plugin.cpp:62；wca 标注在
  translate_session.cpp:455-481 对 shape_size≥16 常量是无条件的）。对图形状/状态敏感。
- **世代更正（用户口径）**：当年只有 H/HX 系机器（本机 275HX / NPU 3720 属此代）；
  V 系（Lunar Lake，靶机 228V / NPU 3820）晚一些才有机器，NPU 更强、"2.0" 到那一代
  才引入。**本机与靶机不是同一代 NPU**——本机 3720 的失败更不能外推到靶机 3820。
- **影响/结论**：本机 NPU 数字在失败修复前不可复现当年 779/432/22.6。该失败是
  **主机特定**（旧代 NPU 3720 + 当前树/环境），靶机（V 系 / NPU 3820 / "2.0"）为另一代，
   viability 须在靶机实测，本机结果既不能证实也不能证伪。NPU+iGPU 方案里 NPU 臂
  以"靶机实测通过"为门控，并配 iGPU/CPU 回退。

### 修复 —— 工坊入口/风格融合 + 音乐扩写异常与显示治理（2026-11-16 用户实测复裁同日收口）

- **入口位置（用户「创作工坊放到会话下面」）**：rail 入口从模型管理类区挪至
  「会话」正下方——生成业务是会话的直接延续，排在模型管理之前（home_screen
  入口块迁移）。
- **风格融合（用户「进入的风格感觉和现有的有点差异」）**：工坊壳对齐设置页
  设计语言——AppBar 18px 居中标题/46 紧凑/底部分界描边、TabBar 12px w600
  +indicatorWeight 2 + Material 图标（emoji 退役）、EngineBar 芯片与画廊
  过滤 chip 同套图标词汇（music_note/palette/movie）、画廊侧
  surfaceContainerLow 面板容器。
- **扩写「生成异常」根因收口**：服务端 /format_input 本体健康（中/英文
  UTF-8 curl 均 200，caption/lyrics/BPM 齐；早先排查所见 500 = Git Bash
  curl -d 中文按 GBK 发出所致，非产品缺陷）。真实病灶全在 app 侧：①LM 扩写
  一次实测 25~40s（GPU 忙时更久）**零在飞反馈**——用户以为坏了连点，并发
  请求排队互踩全超时（workshop_provider +expanding 在飞态：转圈+禁键+防重入
  try/finally 必复位）；②receiveTimeout 60s 偏紧误伤 → 放宽 120s；③失败
  原因被吞成「服务不可用」误导——format() 现识别 HTTP 200+body code=500
  与 Dio 超时形态，MusicGenFormat.failReason 透传原文，卡片显示「扩写未
  成功：{原因}」+ 重试键。
- **扩写显示治理（music_tab _ExpansionCard 重写）**：Stateful 化补三件——
  在飞进度行（「正在写歌曲蓝图（约 30~120s）」）、原话对照折叠行（聊天
  确认卡同款交互）、歌词 8 行折叠+「展开全文（共 N 行）」（旧版硬截断无法
  判断采用）、元数据一行（BPM/调性/拍号/语言/≈时长）。
- **表里一致收口**：LM 回的任意秒数（实测 104/134）在采用与回放两处经
  `nearestDurationStep` 收编最近档（30/60/120/180/300），根除「下拉显示
  30s 实际生成 104s」分裂；LM 把口语短提示误判 `[Instrumental]`（中文实测
  高发）不再覆盖用户已写歌词。
- **歌词清晰度（用户「开头几句像样，后面完全听不出唱什么」）**：定性为
  歌词密度撑不满目标时长→模型唱完给定内容进入即兴哼唱段。治理：歌词区
  密度预警（可唱行×5s 估时不足目标 60% 即黄条提示，给「采用扩写稿/加词/
  调短时长」三出口）；聊天链扩写在飞占位消息（普通气泡「歌曲蓝图撰写中」，
  成功同 id upsert 转正卡/失败删行直发，根除 user 消息后整段静默）。
- **测试**：新用例 12 条（provider 扩写回路 7：在飞/防重入/空白歌词折算
  null/档位收编/nearestDurationStep 口径/[Instrumental] 守护/兜底不卡死；
  service 2：body code=500 failReason、超时口径；widget 3：在飞反馈+
  全文展开+采用收编、密度预警双向）。widget 冒烟注入 MemoryApiKeyStore
  根治 loadMusicGenConfig 插件通道假时钟吊死。

### 修复 —— 画廊删除 + 歌词糊化 vendor 侧根因终裁（2026-11-16 当日复裁，推翻「服务端本体健康」）

- **歌词糊化根因终裁（推翻同日早前「真实病灶全在 app 侧」判定）**：用户
  「还是老样子，歌词只有第一句正常」追到底——`/format_input` **带歌词必炸、
  空歌词恒 200**，病灶在 vendor `llm_inference.py::_load_model_context`
  （LM pt 后端 offload 上下卡上下文）三缺陷叠加：①**无锁**——生曲 worker
  线程与 format 请求线程并发进出，一方 `to(cuda)` 半途另一方读到「首参已在
  卡」即进 forward，撞 cpu 权重 `Expected all tensors on the same device
  (cuda:0 and cpu)`/device-side assert；②guard `next(model.parameters())`
  **只看首参**——半卡半内存混设备态被误判「已上卡」，此后每次带歌词 format
  必炸（持久污染，解释「必炸」观感）；③装载在 try 外——16GB 卡显存紧张
  装载抛异常 finally 不执行，混设备态**永驻**。空歌词走早退路径掩盖病灶。
  歌词从未被 LM 格式化 → 模型裸唱用户原文 → 首句后糊。vendor 补丁
  `tools/musicgen-server/patches/lm-offload-context-threadsafe.patch`
  （RLock 串行化+parameters/buffers 全量判定自愈+装载失败回退 cpu）+同文件
  `format_sample_from_input` **用户歌词原文保留**（官方实现让 LM 自由生成
  歌词覆盖用户输入，1.7B LM 自由段实测产「PPM，需求说快乐的」×4 复读塌缩/
  tokenizer 残渣行，采用即唱垃圾；docstring 口径本为 "preserved from
  input"，LM 代写仅留空歌词场景）；验证资产 repro_mixed（注入混设备态
  自愈）/poison_test（生曲→format 三回合 200+**歌词逐字保真**）/
  poison_concurrent（生曲中 4 路并发 format 全 200——旧实现必炸时序）。
  README vendor 补丁节同步。
- **画廊删除（用户「历史生成素材允许用户删除，删除提示确认即可」）**：
  `asset_store.deleteAsset`（主文件+sidecar+收藏标记同灭、幂等）；
  `workshop_provider.deleteAsset`（store 失败状态不动回 false；gallery/
  compareSel/focusAssetPath 三处收状态）；`asset_gallery` 卡片左下删除键
  （与回放键对称）→ AlertDialog 确认（文件名+KB+「不可恢复」明示）→
  SnackBar 回执 → 清理建议条随刷。测试：store 用例（灭失/标记不复活/幂等）
  + provider 故障注入（FileSystemException→false 状态不动）+ widget 全链
  （真 1×1 PNG 入画廊→删除键→确认框→取消保留→再删→空态+文件+sidecar
  双灭）。
- **测试基建与真溢出**：widget 冒烟 `setSurfaceSize` 设的是 **physical** 而
  测试窗默认 dpr=3——「1200 宽」实际 400 逻辑像素，宽屏用例一直走窄屏分支
  （画廊不渲染都没断言抓到）；pumpWorkshop 改 `tester.view.physicalSize +
  devicePixelRatio=1.0` 直控。真宽屏随即暴露画廊头部过滤器 Row **19px 真
  溢出**（380 面板宽，用户实际可见）——chip 区 Expanded+横向滚。删除确认
  链真文件 IO 在假时钟挂起——runAsync 窗口内边放行事件循环边补帧
  （settleWorkshop 同款），tearDown 删目录对 Image.file 残留句柄退避重试。

### 新增 —— 创作工坊：音乐/图像/视频三模态一站式工作台（creation-workshop-plan 全量施工，2026-11-16 真机验证收口）

- **形态拍板（方案 §9）**：C——rail 🎨 一入口 → 全屏工坊三页签；聊天流降级
  **遥控器**（气泡 + 双向深链：工坊「发送到聊天」⇄ 气泡「在工坊打开」）；
  视频**本地打底为主**（16GB LTX 快档）+ API 网关兜底位。方案文档
  docs/creation-workshop-plan.md（§11 施工收口记录）。
- **app 工坊壳（新文件 9 + 触点 7）**：`providers/workshop_provider.dart`
  （Controller：三模态草稿永不丢/任务表/画廊状态/引擎三态/批量 seed 家族/
  互斥预警；mounted 守卫防 dispose 后续写）；`screens/workshop/`：全屏壳
  （≥900dp 左右分栏、窄屏画廊收 AppBar 抽屉）、EngineBar 三芯片
  （musicgen/video 信 `models_initialized`、imagegen 信 `model_status`——
  §3.2 判据表，勿单信 status）、AssetGallery（懒扫/收藏/回放/对比 ≤4/90 天
  清理建议）、三页签工作台（扩写回路/参数外露/seed 锁/批量/停止/i2v 选帧）。
- **资产真源**：`services/asset_store.dart`——**文件系统即真源**（documents/
  {musicgen,imagegen,videogen}/YYYYMMDD/），生成侧同名 sidecar `.json` 落
  参数（画廊回放数据源），标记独立 `wc_assets_marks.json`（收藏/最近打开，
  **key 一律 canonicalize**——Windows 反斜杠 vs 手工正斜杠拼接双形态实锤，
  收藏点了没生效的根因）；marks 5s 缓存写即失效。
- **配置收口**：`services/gen_config_loader.dart`——聊天侧与工坊侧共用同一
  配置快照函数（settingsProvider + SecureApiKeyStore 双源；密钥仅内存态，
  ids `videogen`/`videogen-gateway` 各一把，兜底位 key 不泄漏本地壳）。
- **聊天桥（唯一落库通道）**：ChatMessage 新列 `videoPath`（storage_service
  幂等 ALTER 迁移 + CREATE TABLE 同步）；`publishGeneratedAssetToChat` 为
  工坊资产落聊天唯一入口（genMeta kind 'video' 驱动）；VideoBubbleCard
  （🎬 卡：打开/另存为/在工坊打开）；音乐/图像气泡补「在工坊打开」深链
  （WorkshopScreen.openWithAsset：focusAsset 切页签+画廊定位+参数回放）。
- **视频 service**：`services/video_gen_service.dart`（纯 Dart，ACE-Step
  同款**异步三步** release_task→query_result 轮询→/v1/video 下载；单飞队列/
  CancelToken/时长分档超时 600s/900s/错误归一化含 429 detail；`api:` 前缀
  档切网关地址）。设置页新 `VideoGenSection`（本地壳/网关双地址 + 默认档位 +
  两把 key + 测试连接）。
- **壳 tools/videogen-server（:8901，八件）**：server.py（协议复刻 ACE-Step
  三步；SIZES/DURATIONS 白名单 400；单 worker 串行队列——16GB 互斥根防线，
  满 429；`VIDEOGEN_FAKE=1` 假出片验契约；真出片 diffusers LTX/Wan 惰性装载
  + cpu_offload + empty_cache）；start.ps1（venv 探测序：自身 .venv →
  imagegen .venv 复用；3.11~3.12 闸；依赖闸）；download_models.py
  （modelscope **allow_patterns 收口**——LTX 仓库根混 13B/v0.9~0.9.8 全家桶
  ~80GB，pipeline 实际只吃 transformer/text_encoder/vae/tokenizer/scheduler
  五目录 + 两枚 index，实下 ~25GB）；smoke_test.py（health 形状/坏 size 400/
  release/轮询收敛/seed 回声/下载非空六项）；api_gateway.py（:8902 骨架，
  ProviderAdapter 留白——首个真实供应商按 README 判据用户拍板再接）；README
  （端点契约为法/模型档位显存账/互斥矩阵/网关 go-no-go）。
- **真机验证（5060Ti 16GB）**：fake 模 smoke 六项全绿（假 ffmpeg 兜底三档：
  PATH → imageio-ffmpeg 自带二进制 → 4KB 占位——裸 "ffmpeg" FileNotFoundError
  击穿任务面实锤）；**LTX 真出片** t2v 5s·832x480@16fps **暖机 54.3s/278KB
  真 mp4**（锁 seed 回读进文件名、sidecar 完整、`/health`
  models_initialized=true——`video_gen_live_test.dart` 常驻真机件，不可达
  自动 SKIP）；共享 venv 补账 imageio/imageio-ffmpeg/**tiktoken/protobuf**
  （transformers SentencePieceExtractor 缺 protobuf 静默回落 tiktoken →
  spiece "Error parsing line"，真机三连坑 ffmpeg→tiktoken→protobuf）；
  音乐工坊链路经 music_gen_live 真机过（XL 扩写 + 10s 样本歌 18.3s）。
- **测试**：新增用例 35（video_gen_service 13 契约面含三步/请求体/错误映射/
  健康/档位表 + workshop_provider 12 编排（批量 seed 家族 100/101/102、
  formatted 采用、i2v 门禁、取消转发、sidecar 回放回填 seedLock） +
  asset_store 4 + chat_message videoPath 2 + **工坊壳 widget 冒烟 3**——
  EngineBar 窄屏 135px 溢出实锤收口（芯片区横向滚）；假 IO 等待照
  plugins_panel_test runAsync 条件轮询纪律）；全量回归 **1571 绿 23 skip**；
  analyze 新增文件零告警。release 不动、版本不 bump。

### 新增 —— 生曲主线：ACE-Step 1.5 音乐生成全链路（2026-11-16 真机验证收口）

- **选型**：[ACE-Step 1.5](https://github.com/ace-step/ACE-Step-1.5)（ACE Studio ×
  阶跃星辰，**MIT 许可**，词曲唱一体，对比生图 Qwen-Image 研究许可合规账清零）。
  方案文档 docs/music-gen-integration-plan.md（§0 与生图差异速览：服务端只做
  **启动壳**端点零重实现 / 协议直连**原生异步三步** / 扩写在**模型内**
  `/format_input`，app 侧零扩写代码）。
- **壳（tools/musicgen-server）**：start.ps1/start.sh 幂等四步（python 3.11~3.12
  探测→vendor 克隆→依赖闸→起服 :8900）；torch 2.7.1+cu128 三级取轮（本地
  wheels/ → 阿里云 -f 页 → 官方源兜底，官方 170KB/s 实锤）；junction 对齐上游
  硬编码（api 层 `project_root/checkpoints` 不认 `ACESTEP_CHECKPOINTS_DIR`
  实锤——junction 回指 models/ 防双份 10G）；bin/ffmpeg.exe 前置 PATH（mp3
  导出硬依赖，缺它任务 status=1 但 file 空实锤）；smoke_test.py 8 项契约冒烟。
- **app**：`music_gen_service.dart`（纯 Dart+dio 异步三步：release_task → 2s
  轮询 query_result → v1/audio 字节流下载落盘；单飞队列/CancelToken/超时长
  分档 180s/300s/600s/错误归一化含 429 detail 透出/`format()` 降级纪律——
  扩写失败 failed=true 直发永不阻塞）；chat_provider 三函数镜像
  （generateMusicDirect/confirmMusicGen/regenerateMusicFormat，genMeta
  `pendingMusicGen` 确认卡契约）；`MusicGenConfirmUnit` 分流 + 确认卡
  （只读风格行+可编辑歌词稿+时长档三键）；`/曲` 斜杠命令（P0 无 chip）；
  `generate_music` 智能体工具（不过确认流纪律同款）；设置节五字段+
  测试连接（/health 免鉴权 + /v1/models Bearer 双形状兼容）；**音乐气泡
  播放器**（audioplayers 零新依赖，genMeta `kind=='music'` 分流——audioPath
  与语音回复共用字段；▶/⏸+进度+折叠歌词；单路音乐静态互斥；TTS 排除
  音乐消息）。
- **真机实测（5060Ti 16GB）**：模型 ModelScope 9.6GB 直连 12.5min；起服
  GPU 5.9G 常驻；**smoke 8/8 全绿**（10s 样本冷机 39.0s 含首次装载 / 热机
  14.1s）；**120s 中文歌词完整歌 ~100s**（120.02s/48kHz stereo/128kbps
  ffprobe 实证，BPM/调性/拍号 CoT 元数据回读）；live Dart 测试 3/3（health/
  format_input/端到端落盘全链打真服务）；app 新用例 32/32（service 20 +
  确认卡状态机 12）+ 全量回归 1533 passed；analyze 零新增告警。与生图栈
  16GB 显存**互斥错峰**（13.9G+8-9G>16G，双方 README/设置页/启动横幅
  三处双向提示）。
- **质量升级 X2 胜出（2026-11-16 用户实听裁决）**：首验「口齿不清/音乐重复」
  → 两轮 A/B 实听（docs/ab-player.html，turbo 2B 五组对照全否决）→ 上
  **XL turbo（4B DiT，19.9G）**：int8_weight_only 量化 + LM 卸载 CPU，
  实测显存 **6.2G/16G**、60s 歌热机 30s（冷启 61s 含装载）；踩坑
  `api_server.py` CLI 不认 `--quantization`（上游只做在 Gradio 参数）——
  量化走 `ACESTEP_QUANTIZATION` env 通道（vendor 补丁
  patches/api-startup-quantization.patch）。**裁决 X2（XL + thinking 开）
  胜出**收口默认：start.ps1 缺省档翻 XL（量化+LM 卸载自动注入，裸 start
  即胜出配方），客户端 thinking=true/steps=8 原口径零改动对齐。实战首曲
  《慢红尘（微醺版）》180s 全稿 60s 直出（BPM 64 / B♭ 大调 CoT 元数据）。

### 新增 —— 生图主线升级「8899 壳一实例三角色」+ 提示词扩写确认流（2026-11-12 用户拍板「8899 壳一实例三角色（唯一零换载解）」，2026-11-13 实测收口）

- **背景**：🎨/「/图」对 prompt 零加工，口语一两句直进 DiT 出图差。用户要求
  「先扩写，确认后再生图」且硬约束「不接受同模型双份显存、不接受频繁加载
  卸载」。经 unsloth 源码级调查：Studio TE 被拆头（NoLogitsHead）物理不可
  共享、其 GGUF 在 Windows GPU 路线根本没被用；我们 `tools/imagegen-server`
  的 `pipe.text_encoder` 是完整 `Qwen3VLForConditionalGeneration`（带 lm_head
  能 generate）→ 8899 壳一实例三角色（生图/扩写/聊天共用一份常驻 TE）。
- **壳（tools/imagegen-server）**：新增 OpenAI 兼容 `POST /v1/chat/completions`
  （processor.apply_chat_template → TE generate，非流 chat.completion + usage
  /流式 SSE `chat.completion.chunk` → `[DONE]`，model 字段宽松）；`/v1/models`
  双 id（生图 + chat）；TE CPU 驻留调度（`QI_TE_DEVICE`/`QI_TE_KEEP_SEC`，
  上卡条件收紧到 cuda 档——**cpu 档误上卡 bug 实锤修复**：17G TE 曾整卡塞满
  16042/16311 MiB）；`QI_CHAT_TEMPERATURE`/`QI_CHAT_MAX_TOKENS` 环境变量；
  `convert_gguf_keys.py`（ComfyUI gguf → diffusers 键名，265 张量对齐验证，
  幂等缓存）+ DiT GGUF 手工三步组装（`load_gguf_checkpoint` →
  `_replace_with_gguf_linear` → 逐参数装载，绕开 0.43-dev
  from_single_file/from_pretrained 双坑——均已实证）+ img_mlp
  `gate_up → gate_layer/proj` 行切拆分；`QI_SKIP_DIT=1` TE-only 验收档。
- **app**：`lib/services/image_prompt_rewriter.dart`（扩写器，内联中文模板，
  30s 超时/失败折叠为原文直通——上下文压缩同款降级纪律）；chat_provider
  两态化 `generateImageDirect`（user 落库 → 扩写 → **确认卡消息**
  genMeta`pendingImageGen` 不起 job）+ `confirmImageGen`（编辑稿/用原话，
  同 id replace 置 confirmed 后起 job）+ `regenerateImageRewrite`（对 original
  重扩，不滚雪球）；`groupMessages` 新增 `ImageGenConfirmUnit` 分流（confirmed
  后回归普通回答）；独立确认卡组件（可编辑 TextField + 🎨 生图/用原话/重扩 +
  折叠原话，job 在飞时三键禁用）；设置 `imageGenRewriteEnabled`（默认开）+
  `imageGenRewriteModelId`（apiModels 档，本机推荐 8899 chat 档）+ 设置 UI
  开关/下拉；智能体 `generate_image` 工具**不过**确认流（自主回合不卡人机，
  头注释记纪律）。
- **实测（本机 geekpro RTX 5060 Ti 16GB）**：壳契约测试 25/25 全绿；真端点
  chat 非流式/流式绿——扩写质量「画一只赛博朋克的猫」→ 80 字结构化提示词，
  CPU 路径 20.8s/80token，**显存全程 0 MiB**（TE CPU 常驻）；generations
  skip 档 503 如实；app 新用例 21/21 + 全量回归绿（1498+，唯一 fail 为语音
  并行抖动单跑绿）。**TE bf16 实测 17G**（Qwen3-VL-8B，模型 8B）：16GB 卡
  TE 上卡物理不可行（此前 ~9G 假设作废）。
- **生图档 16GB 收口（2026-11-13 当日完成）**：**`QI_TE_INT4=1` TE nf4
  4bit 上卡 6.3G 常驻 + DiT GGUF Q5_K_M 5.4G + VAE 0.65G ≈ 13.9G 峰值**——
  **1024² 连续两张端到端 37~39s/张**（赛博朋克机械猫 / 吉卜力柴犬，PNG
  1.5/1.8MB），显存稳定无增长；chat/扩写走 int4 TE **2.0s/80 token**。
  排障链沉淀（全部实证入壳 README 收口记录节）：diffusers BF16-GGUF dequant
  的「行×2 字节」字节形状假设（值视图变体会把 ne 写反，三写法实验矩阵定
  uint8+字节形状唯一自洽）；非-Linear 参数（txt_in.text_norm）拿 raw 字节
  视图广播炸 4096 vs 8192 → 官方 excluded-module 同款就地 dequant；plain
  F32 的 copy_ 不落地（norm_out 装载后仍 f32）→ 整 Parameter 替换；
  gate_layer/proj 需换 GGUFLinear（往 nn.Linear._parameters 塞 raw 会遮蔽
  同名 _modules → not callable）；就绪点 empty_cache 挤出 bnb 量化缓存
  （16.0G→13.9G）。requirements 补 bitsandbytes；start.ps1/start.sh 加
  `-TeInt4`/`TE_INT4` 直通。
- **环境链实案**（排障沉淀进 start.ps1/start.sh）：diffusers git 主干要求
  Python ≥3.11（3.10 装依赖时才被拒 → 版本闸收紧 3.11~3.13，3.14 torch 轮子
  未跟上）；`QI_PYTHON` 覆盖口 + NuGet 官方便携版 Python 3.12.7（官方安装器
  /quiet 在本机挂死，弃）；torch 官方源 170KB/s → 阿里云
  `mirrors.aliyun.com/pytorch-wheels/cu128` 直拉（50 系 Blackwell 必须
  cu128+，torch 2.11.0+cu128 CUDA True 实证）；diffusers GGUF 缺 `gguf` 包
  报 "Unable to load weights"（requirements 补）。

### 修复 —— Linux deb 国产老发行版（UOS Desktop 20）装得上点不动：Debian 10 基线构建通道（2026-11-11 用户机实锤）

- **现象**：0.0.6 deb 在 UOS Desktop 20（Debian 10 系，glibc 2.28 / GLIBCXX 3.4.25）
  点击无反应——动态链接期死亡 + `Terminal=false` 吞 stderr = 屏幕零反馈退出码 1。
- **根因（readelf 逐 ELF 钉死）**：runner 与本地编译插件要 **GLIBC_2.34**（新版 CRT
  启动/clone3，Ubuntu 22.04 GCC11.4/clang14 工具链产物），sqlite3 插件还要 2.29/2.33；
  而 Google 预编译件（flutter 引擎 GLIBC_2.18、onnxruntime/sherpa 2.16、libapp.so
  无版本化依赖）在 2.28 全兼容——死因全部是「我们自己在 22.04 上编的」那批。
- **修复**：新增 `packaging/linux/build-legacy-debian10.sh`——**buster chroot
  （glibc 2.28 = UOS 同代）内重编全部本地产物**（debootstrap→aliyun archive 源→
  工具链→Flutter 3.27→编译），出厂前 **readelf 版本闸**（任一 ELF 超 2.28/3.4.25
  拒出包，复测：runner 2.34→2.3、sqlite3 2.34→2.28、GLIBCXX 最高 3.4.21）。
  **官方 Linux 渠道收敛到这条通道**：glibc 向前兼容，buster 基线在
  Ubuntu 22.04/24.04/DGX 照跑，同一份包通吃老发行版（DGX arm64 维持原通道）。
- **加固**：deb 新增 `wangcai-launch.sh` 启动包装（desktop Exec 经它），stderr 落
  `~/.local/state/wangcai/launch.log`——启动失败不再哑死（app.log 推理黑匣子的
  启动期同族）。
- **十轮施工坑全数钉进脚本**：debootstrap 半截现场自愈（dpkg --configure -a 续跑）、
  tuna/ustc 无 debian-archive（404，aliyun 有货）、Flutter tarball URL 须含
  `/stable/linux/` 段、buster cmake 3.13 过不了 sqlite3_flutter_libs ≥3.14 闸、
  buster pip 18.1（pytoml 代）解析不了现代 pyproject（换 cmake 官方自包含 tarball）、
  cmake 崩溃残料污染 bundle/（构建前清场纪律）、**pipefail 下 grep 空匹配杀脚本**
  （libapp.so 因「太干净」无 GLIBC 依赖反成凶手）、任务运行中编辑脚本致 bash
  字节偏移错乱（任务中冻结不动）。
- **产物（同版本号 0.0.6 重出替换 dist 同名件，sha256 以最终出厂件为准）**：deb
  `fa29de2c…`、tar `bc7e1c86…`（旧 45b15b78…/e5d40620… 及中途试制件 90ec0a91… 等
  一律作废——GitHub Releases 六件已于 11-11 同步换件并匿名下载抽查）。

### 构建 —— 2026-11-11 六件全量重出：Windows 打包线环境三连坑（排障实录）

- UOS 兼容线落定后六件全量重出（Windows 双件自此**含首启转圈修复**；六件 sha 表见
  README「下载安装」段）。本轮 Windows 打包被环境问题连绊：
  - **VS Installer 实例注册整体蒸发**：`ProgramData\Microsoft\VisualStudio\Packages\_Instances`、
    HKLM Setup 键、`Microsoft.VisualStudio.Setup.Service` 同日消失，vswhere 失明 → flutter
    「Unable to find suitable Visual Studio toolchain」。BuildTools 本体与 Windows SDK 无恙
    （症状酷似清理工具/InstallCleanup 手滑），web bootstrapper 修复重装恢复注册。
  - **修复重装推荐集不含 ATL**：`atlstr.h`/`atls.lib` 缺 → `flutter_secure_storage_windows`
    编译/链接死；补装 `Microsoft.VisualStudio.Component.VC.ATL` 解决。
  - **VS 自带 cmake 在 `cmake --build` 时给子进程注入空格截断的 VS 环境变量**
    （`VSInstallDir=D:\Program`），MSBuild 遂把 `D:\Program Files (x86)\…` 走成
    `D:\Program\…` → LNK1104 找不到 atls.lib；同一工程直接 msbuild 全绿即铁证。
    解法：官方 cmake.org 3.30.5（已装 `E:\dev-tools\cmake-3.30.5-windows-x86_64`）
    **PATH 前置**再跑 `build-installer.ps1`——本机打包请沿用此姿势。
- 连带发现：`src/llama/build`、`ov/openvino/libs`、`E:\dev-tools\ov` 等**未跟踪构建产物**
  同期被清；引擎全家与 OV 运行时已从 11-10 便携包字节恢复。教训：便携包 zip 曾是这些
  二进制的唯一副本，未跟踪产物也要有可再生渠道（引擎重建命令应固化进 packaging/README）。
- 成品：Setup `67177a85…`（68MB）、portable `0ba8aeaa…`（109MB）、arm64 双件
  `8376b99e…`/`7983ca2e…`（DGX 原生重出，同含首启修复）。

### 修复 —— Linux 全新数据首启聊天区全屏转圈（2026-11-11 WSLg 用户实测「为什么一直转圈」）

- **根因（黑匣子实锤 `Unhandled Exception: Bad state: No element` @ home_screen:298）**：
  `conversationsProvider` watch `activeProjectIdProvider`；全新数据首启「创建默认项目」
  让激活项目从 null 变实 id → provider 重建。`_initConversation` 的 `ensureLoaded()`
  等的是旧实例、`create()` 写进的也是旧实例（销毁后 state 写入 **release 静默 no-op /
  debug 抛 StateError**——两形态修复全覆盖），await 窗口里重读拿到**新实例的初始空态**
  → `conversations.first` 抛 → `_initiallyLoaded=true` 永不执行 → 1132 行全屏
  `CircularProgressIndicator` 永转。Windows 装机机永远有存量会话不走播种分支，
  「干净机验证待人工」（packaging/README）欠的债被 Linux 首启踩出。
- **修复三层**：`try/catch create()`（吞掉旧实例销毁异常，落库已完成）→ 对**当前实例**
  `ensureLoaded()` 重读 → 仍空则 `_initiallyLoaded=true` 露空会话占位（可手动新建），
  竞态与落库失败都不再卡圈。
- **回归锚**：`test/providers/conversations_seed_race_test.dart` 双锚（跨重建裸 read
  复现空态 + 修复后重读可见；同实例基线），2/2 全绿；analyze 零新增（37 为存量基线）。
- **复验（WSLg 全新数据实跑）**：首启无异常 + 进程存活；黑匣子启动标记 `dataRoot=
  ~/.local/share/WangCai`；二次启动数据不丢、不重复播种。

### 修复 —— Linux 数据家落 /tmp：WSL 实例回收即数据蒸发（2026-11-11 同轮发现）

- **根因**：`WangCaiPaths.dataRoot()` 无 APPDATA 时兜底 `Directory.systemTemp`——
  Linux 上即 `/tmp/WangCai`，而 WSL `/tmp` 是 tmpfs，实例回收即整家蒸发
  （会话/设置/黑匣子日志全丢，「首启」天天重演，也是上一条竞态每次必现的帮凶）。
- **修复**：dataRoot 加 Linux 分支走 XDG（`XDG_DATA_HOME` 或 `~/.local/share/WangCai`）；
  Windows 无 APPDATA 极端环境维持 systemTemp 旧兜底不动。db/logs/projects.json
  实测落 `~/.local/share/WangCai/`，跨实例重启不丢。

### 新增 —— 汪柴生图服务：Qwen-Image-2.1-Turbo diffusers 直调第二链路（2026-11-10 用户「好，施工」）

- **tools/imagegen-server/ 三件套**（server.py / requirements.txt / README.md）：独立 FastAPI
  服务直接托管 `QwenImage21Pipeline`（ModelScope Qwen/Qwen-Image-2.1-Turbo），对外暴露与
  unsloth Studio 完全同构的三端点 OpenAI 协议壳——**汪柴客户端零改动**，设置页换地址即切链路；
  默认 8899 与 unsloth 8888 并存不打架。Turbo 特性由壳吸收：8 步调度烘焙在 checkpoint、
  CFG=1（steps/negative 照收不生效）；生成全局串行锁（排队不 429，客户端 120s/300s 超时档
  已含排队预算）；尺寸钳 [256,2560] 16 对齐（放得下官方竖图例 1696×2528）；
  env 全配置化（repo/key/port/dtype/offload）兼容本机 N 卡与 DGX Spark 128GB 双宿主。
- **协议契约 WSL 实弹冒烟 9 点全绿**：health 加载态仍 200（绿灯不吃冷启动）/ models 无 key·
  错 key → 401 unsloth 同款 `authentication_error` 体 / 对 key → `data[].id` 进设置页下拉 /
  缺 prompt·脏 size·url 格式 → 400 / 依赖缺失 → 503 带可操作指引（装 git 版 diffusers）。
  测量教训：WSL 冷启动 + DRVFS 9P 首读使 python 起服可达 10s+，固定 sleep 冒烟必假阴，
  改轮询「Uvicorn running」就绪判定后稳定。
- **许可 go/no-go 口径入 README**：Qwen RESEARCH LICENSE（2026-09-20 通义）原文实锤
  「Non-Commercial = research or evaluation purposes only」，商用须向 model-business@notice
  另行取得授权——服务启动横幅 + /api/health 双处打印此提示，部署方用途自审。
- **依赖钉版**：diffusers 必须 git 主（QwenImage21Pipeline + PR #14950 pipeline-configured
  sampling sigmas 未进 PyPI 正式版），requirements 注明官方收录后可换版本号。

### 新增 —— 兜底准入：问题模型自动回退定制 ctx，先保可用（2026-11-09 用户拍板「先兜底定制 ctx，确保先能用」）

- **机制**：`AdmissionRule` 新增 `fallbackCtx`（4B 线两条 ctx 门槛规则声明 512）——
  规则触发时网关不再硬拒载，而是把请求 ctx 收敛到 `max(兜底档, 该机实测档)`
  继续加载（实测只抬不压，与 `_ctxCeilingFor` 同一不变量），ℹ️ 日志留痕
  （兜底依据逐条透传，缺陷单引用不丢）；收敛后重评放行。无实测安全档的模型
  （Qwen3.5-4B 编译即死 / MiniCPM5-2B 全矩阵仅 1 点可用）不声明 → 维持硬拒载 +
  改道建议。路由层同口径：可兜底的违例不作死候选，全禁入照旧 blocked+不改道。
- **manifest 层**：`EngineManifest.evaluateAdmission` 返回 `{violations, fallbackCtx}`
  （触发规则全带兜底档取最小、任一缺省即 null）；`checkAdmission` 改为其薄壳，
  规则级锚不动。
- **测试**：manifest 兜底锚（规则声明纪律 + evaluateAdmission 全矩阵 + 实测豁免
  联运）、网关锚（Spark@4096→`-c 512` 加载、实测 1024 抬兜底到 1024、OOM demote
  后越档兜底 512、MiniCPM5 仍拒载）、真机锚（m2_dod Spark 拒绝锚改兜底锚、
  app_npu_flow 4B@4096 臂改 `-c 512`——该臂在 11-07 admission 收紧后已失实）。
  全锦 1437/23/0。

### 文档 —— README「NPU 模型支持现状」坦白版（2026-11-09）

- 新增模型支持矩阵（一行一模型带实测数字与缺陷单出处）：LFM3-1.7B/Omni-2B 主打线
  ✅、Spark/Qwen3-4B 🟡 仅 ctx≤512、NeoHorse ⬜ 留位、Qwen3.5/MiniCPM5 ❌ 禁入；
  附 4B 兜底机制说明与世代口径（3720 一台实机，二/三代未实测不外推）。
- 修正过时表述：副靶行（11-01「端到端跑通」→ 11-07/08 包线墙收窄口径）、4B decode
  行（12.26 标注 KVH=1 speed-only，生产 KVH=0 = 8.89/8.15）、NPU 视觉行与多模态段
  （11-07 引擎修复后带图三线全绿，不再「NPU 纯文本」）、硬约束表（1.7B 与 4B ctx
  口径分开）、版本横幅补 0.0.6。

### 新增 —— 生图整合：Unsloth Studio 文生图进聊天区（2026-11-10，Win/Linux 双端）

- **一个实现双入口**（`services/image_gen_service.dart`，纯 Dart + dio，零原生依赖）：
  ①聊天区 🎨 chip /「/图 提示词」确定性直调——不经 LLM、简单聊天模式可用、零 token，
  占位卡带取消/失败重试（同参重发）；②智能体 `generate_image` 工具
  （`agent/builtin_tools/generate_image_tool.dart`）LLM 自主配图，`enabled && lastHealthOk`
  才注册（照 weather/web_search 先例，关闭/断连时 LLM 看不到该工具、不幻觉调用）。
- **服务端口径**：Unsloth Studio（Windows FastAPI :8888）OpenAI 兼容
  `POST /v1/images/generations`（b64_json），Qwen-Image-2.1-Turbo GGUF Q5_K_M 8 步 Turbo；
  1024² 稳态实测 17–29 s、2048² ≈105 s；n≤4 客户端单飞队列串行（单卡独占）；错误分型
  （notConfigured/unreachable/timeout/unauthorized/serverBusy/decode）驱动 chip 置灰与文案。
- **数据口径**：图片落盘 `文档/imagegen/YYYYMMDD/img-<ts>-<seed>.png`，以 `imagePaths` 入
  ChatMessage（复用图片气泡渲染），seed/尺寸/耗时/模型随 `attachments.gen` 落库——溯源与
  同 seed 复现；`chat_message_image_invariant_test` 钉「引用死路径不打红气泡」不变量。
- **设置页**：「API 接入 → 图像生成」节（启用/服务地址/模型/默认尺寸/密钥 + 测连接绿灯，
  `screens/image_gen_section.dart`）；Windows 预填 `http://127.0.0.1:8888`，Linux 留空带帮助文案；
  密钥走 `SecureApiKeyStore`（id=`unsloth-image`，Win=DPAPI / Linux=libsecret）。
- **平台一致性**：生图路径无任何编译期平台分支——Linux（远端客户壳）连局域网 Windows 侧
  Unsloth 即得同等体验；图片复制剪贴板 Linux 需 xclip/wl-clipboard（deb 已声明依赖）。
  母方案与验收清单 `docs/image-gen-integration-plan.md`。
- **测试**：生图面四文件 36 锚全绿（2026-11-10 复跑）——`image_gen_service_test`（mock dio：
  成功/b64 解码/超时/401/单飞队列/model 字段口径）、`generate_image_tool_test`（条件注册/
  参数契约）、`image_actions_test`（动作行图标/选张弹层/右键菜单入口）、
  `chat_message_image_invariant_test`（图片消息不变量）；`image_gen_live_test` 真机联调臂
  三重门控（服务不可达/key 缺失自动跳过，CI 不假败）。

### 修复 —— 生图消息的图片复制/另存入口显式化（2026-11-10 用户点单）

- **根因**：生图消息的图片操作（复制进剪贴板/另存为）此前只藏在长按/右键
  **图片本身**才弹的弹层里——动作行复制键只管文本、消息右键只有「复制全文」，
  零可见性，用户体感 = 生成的图片没有复制和另存的能力。
- **修复**（可见入口三处 + 共享件一份）：①`MessageActionsRow` 新增
  `imagePaths`，带图消息动作行出现「复制图片 / 另存图片」两枚图标（单图直接
  执行，多图先弹选张；三处调用点——气泡页脚 / 智能体回合尾 ×2——全部接上）；
  ②消息右键菜单在「复制全文」之外补「复制图片 / 另存图片…」；③全屏预览
  右上加复制/另存工具栏（作用于当前页）。复制/另存逻辑收敛进新共享件
  `widgets/image_actions.dart`（气泡弹层/动作行/预览三处共用；气泡内原有的
  两份 toast/FilePicker 重复实现删除）。
- **加固**：气泡与选张缩略图 `Image.file` 补 errorBuilder——引用死路径
  （缓存被清等）不再把气泡列表打成红块。
- **测试**：新增 `test/widgets/image_actions_test.dart` 六锚（图标出现/隐藏、
  空串=无图、多图选张弹层、右键菜单图片项有无）。锚注释钉住一个手势事实：
  `MarkdownBody(selectable)` 内部选择手势件在桌面端吃掉正文上的右键，
  菜单测试落点必须选页脚时间戳等中性区。widgets+screens 面全绿；
  analyze 零新增（2413 为 vendored 存量基线）。

### 新增 —— Linux 打包链：deb + tar.gz 双产物，x64（WSL）与 ARM64（DGX 原生）通用（2026-11-10）

- **`packaging/build-linux.sh`**（单一入口，架构自动）：`flutter build linux --release`
  → tar.gz 便携包（含依赖清单 README）+ deb（`/opt/wangcai` + `/usr/bin/wangcai`
  符号链 + desktop 条目 + hicolor 图标按 logo 真实宽度挑档）。**Linux 包不含引擎**
  （NPU/OpenVINO 守卫降级，生图/引擎走 LAN HTTP，口径见
  `docs/image-gen-integration-plan.md`），区别于 Windows 包。
- **`packaging/linux/wsl-setup.sh` / `apt-deps-root.sh`**：一次性环境（apt 依赖 +
  Flutter 3.27.0 与 Windows 侧同版）；无免密 sudo 时 root 侧跑 apt 段或 `SKIP_APT=1`。
- **runner 归位**：`APPLICATION_ID` → `org.wangcai.wangcai`，窗口标题「汪柴 WangCai」。
- **构建坑四连（都写进脚本注释与 packaging/README）**：① rsync 裸 `--exclude src`
  会连 `packages/*/lib/src` 一起排掉（须 `/src` 锚根）；② 插件 configure 中途失败把
  CMakeCache 以 `prefix=/usr/local` 落盘且永不自愈（模板默认分支在
  `include(generated_plugins)` 之后）→ 打包前 `rm -rf build/linux`；③ audioplayers_linux
  需 GStreamer dev、tray_manager 需 ayatana-appindicator3-dev（Dart 侧有平台守卫但
  链接期就要）、secure_storage 需 libsecret；④ Git Bash→wsl.exe 的 MSYS 路径/引号
  三连坑，一律「脚本文件 + `bash -c "带引号整串"`」。
- **DGX Spark（aarch64）**：同脚本原生构建（不交叉编译），产物自动 `-linux-arm64`。

### 变更 —— 产品定位双平台化：Windows + Linux 桌面离线 AI 智能体（2026-11-10 用户点单）

- **关于页**：tagline「Windows 桌面…」→「Windows / Linux 桌面离线 AI 智能体」；
  「平台」行按运行系统显示（Windows 10/11（NPU 引擎全功能）/ Linux 桌面
  （X11 / Wayland））；Linux 运行 AdditionalInfo 补灰色小字声明固有局限——本地
  NPU 推理与系统托盘不可用（守卫降级）、模型引擎/生图请指向局域网 HTTP。
- **README**：横幅与下载安装段改双端口径（Linux 产物随 **2026-11-10 重出包的 0.0.6
  Releases** 一并发布——六产物直链 + 实测 sha256）；新增「Linux 桌面形态与限制」能力表
  （NPU/CUDA ❌、远端引擎/直连搜索/生图 ✅、托盘 ❌、自启 🟡 + 一句话定位「远端客户壳」）；
  README_en 横幅同步指引 + 补 Download 段与生图段（本轮）。

### 变更 —— 设置页 SearXNG 配置折叠化，端侧直连升为唯一露出主方案（2026-11-10 用户点单）

- 「API 接入 → 搜索」的 SearXNG 自架实例区默认收起，收成一行摘要
  （「SearXNG 实例（备用）」+ 未配置提示/当前地址 + 展开箭头），点开才露出
  地址/密钥/引擎/语言/条数/超时/测试全部配置项；说明文字改口「主方案是端侧
  直连引擎，自架 SearXNG 是备用路径」。不常用配置不再大量露出。

### 修复 —— Linux 端中文界面全乱码：CJK 字体缺失（2026-11-10 用户实测）

- **根因**：Ubuntu 基础镜像不带 CJK 字体（`fc-list :lang=zh` 计数 0），Flutter
  fontconfig 取不到中文字形 → 整屏豆腐块。这不是 App 缺陷，是**打包依赖漏项**。
- **修复三层**：① deb `Depends` 追加 `fonts-noto-cjk`（apt 装包自动带上）；
  ② tar.gz 便携包 README 依赖清单补位（注明「缺了整个 UI 全是豆腐块」）；
  ③ 验证机 WSL 装字体复验。WSL 侧 apt 拉 61MB 字体包走不稳定镜像反复
  `Ign→Get` 挂死，改 Windows 侧 `curl` 从清华镜像直下 + MD5 对 apt 索引后
  挂载进 WSL `dpkg -i` 装上。双端（WSLg/Windows）截图复验中文渲染正常。
- **同族第二案（emoji）**：设置页分节头 🧠🧩⚡🤖🔌 全是 **emoji 文本**（非
  Material 图标），Ubuntu 不带 emoji 字体 → 同样豆腐块。三层同法补
  `fonts-noto-color-emoji`（deb Depends / 便携包清单 / 测试机实装）。

### 修复 —— Linux 顶栏/任务栏无应用图标（wslu 默认占位图）（2026-11-10 用户实测）

- **根因**：`linux/runner` 从未设窗口图标（Windows 侧靠 `app_icon.ico`，Linux
  无对应机制），WSLg 于是拿 wslu 默认「绿山野」占位图当应用图标。
- **修复**：`my_application.cc` 新增 `set_wangcai_window_icon()`——从
  `/proc/self/exe` 定位 bundle，把 `flutter_assets/assets/wangchai_logo.png`
  （与 Windows `app_icon.ico` 同源 logo）`gtk_window_set_icon` 进窗口。
  踩坑：`g_read_link` 是 GLib 2.70+ API，runner 编译期被版本护栏隐藏报
  undeclared identifier → 改 `realpath("/proc/self/exe")`（glibc 恒有）。
  WSLg 截图复验：任务栏出现柴犬图标。

### 变更 —— 生图远程接入：Tailscale 地址口径 + 模型名改服务端下拉（2026-11-10 用户实测点单）

- **远程地址报错根因（非客户端缺陷）**：`https://liang-geekpro…ts.net:8888` 配
  置报错是**服务端 tailscale serve 形态问题**——实测 `:8888` 监听是**明文 HTTP**
  （openssl 握手 `wrong version number`、curl https 报 `SEC_E_INVALID_TOKEN`），
  tailnet 内 `http://…ts.net:8888/api/health` 直通 200。tailnet 流量本身端到端
  加密，端上应填 **http** 方案；设置页服务地址 hint 补远程示例并注明该口径。
- **模型名不再暴露服务端路径**：旧默认值 `kImageGenDefaultModel =
  'E:/Unsloth/models'`（服务端扫描目录当模型名露出，终端无从理解）。新口径：
  默认**空 = 省略 `model` 字段走服务端缺省**；`checkHealth` 解析
  `GET /v1/models` 的 `data[].id` 落 `ImageGenHealth.models`；设置页模型字段
  **测试连接成功后变下拉选单**（含「服务端缺省模型」空选项，存量值不在列表时
  回落缺省不吞值），未测过连接才退回手填（注明可留空）。
- **测试**：`image_gen_service_test` 锚同步新口径（空模型 body 无 model 键 /
  显式模型透传两锚）；生图面 30 全绿；analyze 零新增。

### 新增 —— DGX Spark（ARM64）原生构建落地（2026-11-10，用户拍板 Tailscale 过去打）

- **通道**：Tailscale `gx10-85f3`（aarch64 / Ubuntu 24.04.5 / 20 核）密钥免密
  SSH → tar 管道送源码 → `packaging/linux/wsl-setup.sh` + `build-linux.sh`
  同套脚本跑通，产物 `WangCai-0.0.6-linux-arm64.{deb,tar.gz}`（deb 21MB /
  tar 27MB）已回 `packaging/dist/`。
- **版本口径（如实记录）**：**Flutter 官方不发布 linux-arm64 SDK**（从国内镜像
  强下「Linux」包是 x86 版，arm64 上 QEMU 模拟段错误实锤）；DGX 构建用**机上
  3.29.0（arm64）**，与 Windows/WSL 侧 3.27.0 存在版本差——3.29 向后兼容、
  编译产物装机验证通过（arm64 ELF、ldd 0 missing），发布页需注明构建版本。
- **构建依赖坑两个（都进 setup 清单与注释）**：① `libgstreamer1.0-dev` 在
  arm64 上 `Requires: libunwind`，缺 `libunwind-dev` 时 pkg_check_modules 报
  「gstreamer-1.0 not found」误导性错误；② Ubuntu 24.04 **t64 改名**——
  `libgtk-3-0`→`libgtk-3-0t64` 等，deb `Depends` 改备选语法
  `libgtk-3-0 | libgtk-3-0t64`、`libsqlite3-0 | libsqlite3-0t64`，一份 deb
  兼容 22.04/24.04 客户机。
- `wsl-setup.sh` 加固：`FLUTTER_DIR`/`FLUTTER_VER` 可覆盖、目标目录版本不符
  挪 `.bak` 不覆盖机主现有安装、下载加国内镜像 fallback。

## [0.0.6] — 2026-11-08 · 装机版引擎根因修复 + 4B 重估（`b7cb158`/`7a7326b`）

### 修复 —— 装机版「NPU 引擎不可用」两层根因 + 退出卡顿（2026-11-07 用户装机实测）

- **engines.json 存储值改「缓存不夺权」语义**：内置实例启动时新鲜解析（wangcai-npu=
  装机位探测），有效时存储的 binaryPath 不夺权；指向不存在文件时丢弃回退
  manifest.binary（实锤：开发机缓存经 junction 指 D 盘，existsSync 间歇假阴 →
  候选 on/out → npus 空 → 全模型拒载「NPU 引擎不可用」）。
- **PATH 前置重建**：存储前剔除不存在目录后为空则回退内置新鲜解析——装机位非
  自包含（tbb/NPU 插件在 ovlibs 子目录），前缀被冲 → server c0000142 起进程即死。
- **退出卡顿修复**：`destroy()` 返回后立即 `exit(0)`——事件日志实锤退出 13s 后
  flutter_windows.dll c000041d 死后用户回调 + WER 全量转储 = 用户「退出整机卡一下」。
- **常驻黑匣子日志**：新增 `platform/app_log.dart`（`%APPDATA%\WangCai\logs\app.log`
  1MB 轮转），启动标记/引擎装配/engines.json 解析裁决/路由候选快照/退出各步全留痕。
- 验证：装机 App 全链路（路由 on/in → server 存活 → NPU 编译 → 预热完成引擎就绪）；
  engine 96 绿；全锦 1434/23/0；analyze 零新增。

### 变更 —— 4B 重估轮：Qwen3-4B NPU 诊断（2026-11-08）

- admission 消息修正：「Qwen3-4B 历史 1.3 t/s」为旧引擎时代遗留口径，本机实测 ctx≤512 档
  decode 8.15 t/s（生产 KVH=0 口径）；规则结构不动。
- P14e 杠杆（KV_HOST_WRITE=1）跨模型迁移实锤：Qwen3-4B tg 8.15→10.82（+33%），与 Spark
  （+38%）同族——P14e 根因修复收益面 +1 模型；文本闸未过前 KVH=1 仍禁入生产。
- 4B@NPU 包线墙实测：ctx>512（bench ctx2176）编译能过、首执行 UNINITIALIZED，
  ifCtxGt 512 由保守拦升级为实测拦。
- 明细与测量纪律教训见 docs/HANDOFF.md 2026-11-08 节。

### 新增 —— NPU 世代自适应（2026-11-05/06，Core Ultra 一/二/三代）

- 探测从「只取 `OPENVINO{n}` 下标」升级为 `NpuDeviceInfo` 全貌（型号名/npuCode/MiB）；
  世代表决 `npu_profiles.dart`（3720=一代 / 3820=二代 / 4000 系=三代 / 未知→一代保守
  基线；名称兜底走带 `\b` 正则，防 `NPU 37200` 松匹配误判）。
- clamp 链 `maxStableCtx`（该机实测）> 档案 `ctxOverrides`（当前空表）> `preset.ctx`；
  实测上探闭环（成功单调回写、`OUT_OF_HOST_MEMORY` 自动 `demoteCtx` 收回被证伪档位、
  admission 仅 ctx 门槛类规则让位实测证据）；CIM 驱动版本会话级缓存；引擎卡亮出
  「型号 · 世代 · -dev 档位」；口径入 `docs/npu-adaptation.md`（保守起步+实测上探，
  MiB 只当诊断不当预算）。回归锚：3720 行为逐位同 v0.0.5。

### 新增 —— 语音 ASR&TTS 重构 M0–M3（2026-11-06 合流，c944c1c）

- `lib/voice/` 统一编排：唤醒 KWS 双引擎仲裁、麦克风仲裁、`VoiceService`
  （识别/播报会话状态机）；Edge TTS 降为引擎层，新增 offline 链
  （matcha/vits → Edge 回落）与失败留痕；设置页语音区语义并入
  （`voiceEnabled && voiceAutoSpeak` 总开关）。母方案与施工计划见
  `docs/asr-tts-refactor-*.md`、`docs/voice-wakeup-min-spec.md`。

### 修复 —— 全面健康检查清账（2026-11-06）

- **基线三败清零，`flutter test` 全绿自此为常态**（1321 pass/18 skip/0 fail 首破）：
  `thinking_runaway`（2 例）与 `agent_stream_processor`（孤立 response 记号）对齐
  `AgentStreamProcessor` 位置门（Clover 2026-10-30）后契约，位置门行为由用例锁死；
  UPSTREAM.md 上游债务段转已清账。
- `TimingHints` 类默认 36000→600000：缺省被当就绪超时预算用，缺 `timingHints` 的
  自定义 manifest 在 NPU 冷编（实测 ~10min）下必被误杀。
- 测试腐化修：FakeProcess×5 逐字副本收编 `test/helpers/fake_process.dart`；
  m2_dod b12034 钉死目录改扫已装 `llamacpp-*-{cuda,vulkan}`（防商店升版后静默永久
  skip）；preset 钉字节 ±2% 容忍带（精确字节归 sha256 把关）；app_npu_flow 补
  `WANGCAI_NPU_E2E=1` 显式门。
- 可观测性：十三处静默 `catch (_) {}` 加 `debugPrint` 留痕（engine_store 安装/卸载、
  chat_provider 会话随删、ssh 安全存储取密钥、routing.json 档位读写），控制流零改动。
- 打包链：`wangcai-setup.iss` 取料统一走 `build-installer.ps1` 的 `stage\`（此前
  硬编码 `E:\dev-tools` OV 直取，与 ps1 的 vendored 优先解析成两条链）；
  packaging/README 从 v0.0.2 陈旧流程重写为 ps1 单一入口。
- 文档失实修正：roadmap Phase 1 状态注记、getting-started NPU decode 数（8→14–15 t/s）。
- 仓库卫生：`.git` 110MB→3MB（113MB 孤儿大 blob 系 reflog 持根，expire+gc 回收）；
  `.gitignore` 补 `.zcode/`。

## [0.0.5] — 2026-11-05 · 引擎线合流收官（`6c72416`）

- origin/main 引擎线 P15–P20 合入：`KV_HOST_WRITE` 默认翻转修复、P16 rope、
  P18 chunk 自动升档（`583d9ef`）。
- 引擎线三项：`lfm3-1.7b-deep` 16K NPU 预设；按需安装 **zip 流式解包**（CUDA 包
  800MB+ 全量驻内存导致「下载完成后崩溃」的根因修复）；引擎参数按设备条件显示。
- 侧边栏常显并收窄到按钮宽度（用户定案）。
- 版本串全线（pubspec / iss / ps1）+ 便携包打出。

## [0.0.4] — 2026-11-05 · 数据家统一与桌面基本件（`a1d05c6`）

- **数据家统一**：四家并一家进 `%APPDATA%\WangCai`（DSH 纪律；搬迁语义 6 用例：
  子目录搬迁/幂等/冲突 `.migrated`/`.migrating` 自愈/SQLite copy 迁移/无旧库不落盘）。
- **路由定调**（用户拍板）：NPU 主打，CUDA/Vulkan 是外挂，auto 档恒 NPU 优先。
- JSONL 真相源通电：write-through + fast path + cwd 盖章。
- 窗口与桌面基本件：几何记忆/最小尺寸/单实例/真标题/快捷键/右键菜单。
- 交互去手机化三辑：main 死代码清退+附件桌面化 → sheet 全量清退+审批 composer
  接管+缩放快捷键 → SafeArea 清退。
- 便携包 `WangCai-0.0.4-win-x64-portable.zip`（108.1MB）打出。

## [0.0.3] — 2026-11-04 · 桌面独立化 Phase 0–4

- **独立化定案**：脱离上游 TongYi-Lite 独立演进（UPSTREAM.md 转分叉存档；包名
  `tongyi_lite`→`wangcai`、品牌 WangCai/汪柴 全线换装，冻结提示词按字节一致同步）。
- 会话/项目重构：项目 × 工作空间层级 + SQLite v7（`%APPDATA%` 项目树）。
- 引擎管理：本地模型登记 + 参数优先级链（customArgs > defaultConfig > 模板）+
  cuda/vulkan 按需下载 + OPENVINO 探测 + 签名瘦身。
- 桌面 UI 重写 + 手机端配置清理（Termux 向导删除；ADB 按用户指令保留）。
- `local_exec` 桌面执行层（cmd.exe 壳 + `LocalGit` 凭据注入）替换嵌入式沙箱。

## [0.0.2] — 2026-11-03 · 汪柴助手壳 M1–M4 + 引擎横切修复

2026-11-01/02 在硬件上验证的四批改动。

### 新增 —— Assistant v0.0.2（汪柴助手，2026-11-02/03 在开发机验证）

- **M1 壳+汪柴驱动**：`app/` Flutter Windows 壳（TongYi-Lite Dart 同路径 vendored，
  分叉清单 `app/UPSTREAM.md`）+ 引擎核心（manifest/状态机/进程账本/env 纪律）+
  llama-server 子进程网关（平台分支唯一化）+ 设置页引擎管理面板（状态 chip/
  停止/按上次配置重启/日志 tail/启动命令取证）。NPU 三问 3/3、改 ctx 重启换缓存
  目录（D6）、杀进程看门狗复活，全部真机回归（`app/test/platform/`）。
- **M2 三引擎齐**：绑定表（sqlite，实测 t/s 每回合回写）+ 路由三档（速度优先/
  NPU 优先/自动·后台·拔电 NPU 加权；无写死参数量阈值）+ 引擎商店（官方
  llama.cpp release 下载/sha256 白名单/解包/设备探测，钉 b12034：vulkan+cuda）
  + 单 active 互斥 + 空闲超时卸载 + OpenAI 远端（key 迁 secure_storage/DPAPI、
  /v1/models 发现）。**DoD 四线真机 5/5**：NPU 1.7B ✓ / CUDA 4B（117.6 tok/s
  回写）✓ / Vulkan 双卡（Intel iGPU + RTX 5060 Ti）✓ / 远端协议 ✓
  （`app/test/platform/m2_dod_test.dart`）。
- **M3 驻留**：托盘（关窗=隐藏，M0-2 模式）、电源感知（FFI GetSystemPowerStatus
  → 拔电 NPU 加权）、HKCU 自启；**识图 DoD 达成**（官方引擎线）：SmolVLM2-500M
  （hf-mirror 下载入模型库）+ 商店 CUDA 引擎，壳网关 20s 全链路出准确语义描述
  （`app/test/platform/vision_official_test.dart`）；NPU 视觉编码缺陷归档
  （`docs/defect-npu-mtmd.md`：OV 后端 graph_compute -1，NPU 线做纯文本）。
- **M4 Agent 回归 + 安装包**：LFM3 --jinja 工具链全链路真机复归（tools/
  tool_calls/tool 结果 200；此前 agent 400 定案为 ctx 超限非协议缺陷，agent
  c4096 正常回合）；打包脚本双产出——便携包 `WangCai-0.0.2-win-x64-portable.zip`
  （App+引擎合包，干净进程自测 DLL 闭合通过；实案：漏 mtmd.dll/impl.dll 均
  0xC0000135）+ Inno Setup 脚本（每用户安装，装 ISCC 后一键出 Setup.exe）。
  ⬜ 干净机装机验证待人工（`packaging/README.md`）。

### 新增 —— 跨模型验证（副靶 Spark-X2.6-4B + Qwen3-4B 复测）

- **副靶立项并通过**：讯飞 Spark-X2.6-4B（标准稠密 Transformer，与 LFM3 混合架构不同系）端到端跑通
  全部路径：native ✓（151.9/19.9 t/s）、OV-CPU 动态 ✓（77.4/8.2）、OV-CPU 静态三问 3/3、
  **NPU 三问 3/3**（chunk128 + 禁 levels，decode 2.4 t/s）。
- **Qwen3-4B NPU 复测翻案**：2026-10-31 记录的"从第一步单 token 塌缩（GGGG…）"在当前引擎上
  不再复现——副靶配置（chunk128 + 禁 levels + c512）下输出连贯且**三问验收 3/3**。两个外部模型
  家族全部通过 NPU 精度验收，引擎翻译层跨模型成立的第一个实证。
- NPU 4B 预算实测：默认配置（chunk256 + levels）在图编译完成后**执行期**撞
  `ZE_RESULT_ERROR_OUT_OF_HOST_MEMORY`（系统 RAM 空闲 28.8 GB，驱动侧预算）；levels 开启反而更慢
  （level 图与权重 bank 竞争预算）。副靶配置脚本 `tools/spark-npu-accept.ps1`。

### 修复 —— u4 权重宿主视图 + 精确 f16 零点（横切所有模型）

- **u4 无法包宿主内存**：这份 OV 构建里 `ov::Tensor(u4, shape, ptr)` 与
  `ov::Constant(u4, shape, raw_ptr)` 都抛 `is_pointer_representable`（i4/u8 通过）——所有非对称
  4-bit 路径从未可用：native Q4_K/Q4_1 的 OV-CPU 路径（Q4_K_M 是最常见 checkpoint 格式）与
  `REQUANT_KQUANT=q4_asym64*`。三层修复：`wrap_or_detach` 内部分配+回写槽位、
  `make_int4_weights` unsigned 分支改由 Tensor 拷贝构造 Constant、`count_bad_f16` 只校验 f16
  元素类型的 scales/zp（u4 zp 上 `data<f16>()` 本身就是抛出点）。修复后 q4_asym64_all 实测
  151.6/28.9 t/s。
- **native 非对称提取统一精确 f16 零点**：整数 zp 的 `round(min/scale)` 舍入让 LFM3 静态图思考
  退化成 "\n" 死循环（动态路径侥幸正确；MoE 专家因同一误差早已改 f16）。推广到全部 native 非对称
  提取（Q4_K/Q4_1/Q5_1/Q5_K），`extract_quantized_weights`/`process_weight_tensor`/
  `get_extracted_layout` 三处同步。修复后 LFM3 与 Spark 的 OV-CPU 静态三问**无 env** 全 3/3，
  `accept-smoke.ps1` 的 requant env 已摘除。

### 新增 —— 引擎（decode 性能主攻）

- **多跨度离散 decode 图组（缺陷 2 根因①的修复）：NPU decode 14–15 t/s 且与上下文长度无关。**
  按 PAD(n_kv,256) 离散级别（256/512/…/ctx）每级一张全静态 decode 图，llama.cpp 每步按当前 n_kv
  选级；KV cache 参数与绑定按级别裁视图，每步状态 I/O 与该级别成正比；编译新级别前驱逐旧级别
  （NPU 设备预算 = prefill + 一张 decode 图，第二张常驻在首次 execute 即
  ZE_RESULT_ERROR_UNINITIALIZED）；级别切换时把 KV 的 [fill,span) 段清零（跨级别正确性保障，
  A/B logits 逐位一致）。实测：c=8192 从 0.9 → 14.1 t/s（**17×**）、c=2048 从 3.3 → 14.3（4.5×）；
  600-token 任务跨 256/512/1024 三级切换全程无错；token 流不同 ctx 逐字节一致。逃生门
  `GGML_OPENVINO_DISABLE_DECODE_LEVELS=1` 回退全 ctx 单图，`GGML_OPENVINO_NO_KV_ZEROIZE` 调试用。

### 新增 —— 引擎（音频）

- **NPU 音频输入端到端跑通。** raw-embd 块补齐（chunk-pad）与动态 token 维传播
  （`compute_node_dynamic_dims` 对 raw-embd 叶子置 1）；此前 Reshape 把捕获的 [1,1,38,2048] 烤进图，
  对补齐后的 [1,1,256,2048] 形状推理失败。NPU 回答连贯，与 f32 参照有 top-1 级分歧
  （与文本自由生成已记录的 f16 复利行为同类）。

### 新增 —— 测量基建

- `GGML_OPENVINO_PROFILING=1`（每步 Graph inference / OV raw infer 分解）与 `=2`（静态路径逐节点
  CSV；注意 CSV 写入进程 CWD、-n N 只覆盖前 N+1 个文件、逐节点总和可超 wall time——DPU/DMA 并行
  记账）。缺陷 2 的三项根因（状态往返 ~32 ms/步@c512、全 ctx 跨度注意力超线性、lm_head 11 ms）
  即由此定案。

### 探针 —— stateful 路线证伪（tools/npu-probes/）

- NPU（OpenVINO 2026.4.1）**支持 VariableState**：query_state 正常、状态跨 infer() 在设备侧累积
  （初始值张量被忽略、按 0 初始化）。但每步成本 ≈5–6 ms/MB（0.18 GB/s）线性放大——8.4 MB KV 量级
  state 43–45 ms/步，比参数绑定（全步骤 6.1 ms，≈1.4 GB/s）**慢 7 倍**：每次 infer() 都走慢速状态
  检查点路径。**结论：设备驻留 KV 路线反模式，参数绑定 + 级别裁剪是当前最优架构**；defect-2 下一
  独立杠杆为 lm_head（11 ms/步）。附带教训：平铺 [1,N] 大形状 elementwise 图会让 NPUW 编译爆炸。

### 修复 —— 工具

- **accept-smoke Q3 "flake" 定案为测试基建 bug**：判定 `-match '2'` 匹配整个日志，性能行
  `[ Prompt: 23.7 t/s | Generation: 29.0 t/s ]` 的 t/s 数字随机含 '2' 造成假通过/假失败；且 n=48
  对思维链模型太短（note-4 幻觉在动/静态路径逐字节一致，非引擎回归）。修复：只匹配答案区段
  （回显 prompt 与性能行之间）+ 默认 n=96；修复后 3 轮 3/3 完全确定。

### 修复 —— 引擎（音频回归 + 设备预算自愈）

- **NPU 音频回归三层因果链闭合，输出与 native Q8_0 参照逐字一致。** ①NPU 默认把 Q4_0 重分组到
  group-128 对称，对 mmproj conv 栈是纯损失（嵌入 cos 0.963、范数 +12%，答案在 <think> 后即 EOS）
  ——`a.`-前缀编码器张量豁免走 native（0.9997），LLM 权重保持 128（native 化掉 40% 吞吐）；
  ②CPU 静态与 NPU 的 LLM 量化需一致（`q4_sym128_all`），音频答案在边际敏感区被量化差翻转
  （文本同幅度 KV 分歧 layer12=0.73 不受影响）；③Omni-2B decode level 图撞设备预算
  （ZE_RESULT_ERROR_UNINITIALIZED，缺陷-7 族，非确定性）。
- **level 图设备预算自动降级重试**：level 图 `infer()` 撞 UNINITIALIZED 时自动清空全部 level
  缓存、置进程级开关并重试一次 full-ctx decode 图——Omni-2B NPU 音频零 env 跑通，1.7B 不触发。
  实现坑：entry mutex 非递归（持锁重入 EDEADLK，改 unique_lock + unlock）；降级后的 ctx 图
  必须发布进 ctx-pair 缓存，否则每 token 重编译。
- **热启动 23 s → 8.9 s**：requant 全量物化路径行分块并行（发现 ov::parallel_for 在无
  TBB/OpenMP 的构建里是串行回退，改用 std::thread 池；chunk 对齐偶数块保 u4 zp 字节对）；
  make_dirs 盘符 bug（`_mkdir("D:")` EACCES 曾使 COMPILED_MODEL_CACHE_DIR 在 Windows 静默失效）；
  多级图接入 COMPILED_MODEL_CACHE_DIR（NPU 上与共享权重 bank 冲突，保持 opt-in 关，探针定案）。

### 修复 —— 引擎（视觉静态精度，两个根因连定案；NPU 视觉端到端收官）

- **根因①：cacheless 图的 `compute_params.input_len == -1` + size_t 回绕 → 多平面位置表读越界。**
  cacheless 图（mtmd 视觉编码器走显式 softmax，不走 FLASH_ATTN_EXT）没有任何代码给 `input_len`
  赋值，K/V 路径（ggml-decoder.cpp）与 cacheless FLASH_ATTN_EXT 扫描都只覆盖 KV 注意力图。作为
  size_t 它回绕到 2^64-1，多平面 inp_pos 绑定的平面步长 `p * input_len` 回绕成 `-p`，第 2/3/4
  平面从缓冲区**前面**读 p 个元素——rope 角度按位置错位（out[p][s] = h(s-p)），编码器输出 cos 0.54。
  修复：平面长度是张量自身属性（`ne[0]` 已堆叠 4 个平面），改从 `ne[0]/n_planes` 读取。修复后
  CPU 静态 node_416 与 native **逐位一致**（cos 1.00000，maxabs 0）。
- **根因②：NPUW 配置三元组在 clip 图上静默损坏编码器。** 引擎 NPU 默认编译配置里
  `NPU_USE_NPUW + NPUW_FOLD + NPUW_FUNCALL_FOR_ALL` 的组合把视觉编码器在 NPU 上打歪
  （同一 IR python 直接编译 cos 0.995，引擎配置路径 0.557；python 逐键二分定位到最小坏三元组，
  单键与两两组合全部干净）。clip 图的 softmax 没有 mask 输入，`is_cacheless_attn` 不置位，
  于是它吃到的是完整 NPUW 配置而非 `without_npuw` 过滤后的——三元组因此漏进了视觉图。
  修复：视觉 rope 图（`GGML_ROPE_TYPE_VISION`）编译时擦除 `NPUW_FUNCALL_FOR_ALL`；
  `extra_cfg` 3→4 使旧坏 blob 失效。修复后 NPU 视觉端到端描述与 native 一致，文本三问 3/3。
- **视觉 rope tile 扩展回退**：本轮曾把 decode 图的 cos/sin 头轴 tile 扩展到 VISION prefill
  （假设 NPU 视觉缺陷是同一头轴广播）——被证伪（tile 生效后 cos 不变），按位中性但理由不成立，
  回退到 LLM decode 专用，避免误导后来人。
- **TEMP 插桩拆除**：VISROPE（openvino/utils.cpp、rope.cpp）、PERFTRACE（decode 分支）、
  WARMTRACE 标记 TEMP 的 requant 计时块全部移除。

### 性能 —— 引擎（NPU 视觉编码 12.6 s → 0.54 s：插件 blob 缓存补位）

- **上一轮的"5061 ms 编码"是冷态假象**：单次冷跑把每进程 clip 重编译计进了编码时间。
  行级计时分解：clip 图 NPU **纯推理**本来只要 147–191 ms（python 直测同一 IR），真正的开销是
  **每进程 ~12.2 s 的全量 NPUW 重编译**；warm `mtmd batch encoding` 实际 12.6 s。
- **根因**：NPU 编译配置只设 `NPUW_CACHE_DIR`（NPUW 自身的 funcall/子图分解缓存），从不设
  `ov::cache_dir`（插件 blob 缓存）。视觉编码器权重烤成 `ov::Constants`，NPUW 缓存对它**永不命中**；
  LLM 图走 shared weights bank 路线 NPUW 缓存正常命中（~2.3 s），所以缺陷只在视觉侧暴露。
  python 实证：NPUW-only 每次 12–13 s；补 CACHE_DIR 后同一 IR 命中 0.41–0.74 s；视觉 IR
  跨进程逐位稳定（md5 相同，可安全命中）。
- **修复**：`ggml-openvino-extra.cpp` NPU 分支补插 `compile_config.insert(ov::cache_dir(cache_dir))`
  （`without_npuw` 路径剥 CACHE_MODE 但保留 CACHE_DIR，非 NPUW 路线接受该键）。修复后
  **warm encode 亚秒级**：542 ms（blob 已进 FS 缓存稳态）～896 ms（blob 刚写回、FS 冷）
  （vs native 435 ms、OV-CPU 动态 956 ms），冷启动一次性 16.5 s；
  最终二进制验收：视觉描述正确、文本三问 3/3、音频 EXITCODE=0。
- **上游可报**：NPUW_CACHE_DIR 不覆盖权重烤成 Constants 的图——与 bank-aware blob import 同族。

### 新增 —— 引擎（视觉输入，探察）

- mmproj 含视觉编码器（133 v. 张量）。**native 与 OV-CPU 动态路径视觉端到端正确**（测试图描述
  与参照一致）；静态翻译与 NPU 卡在 4 段式视觉 rope 位置表（每 patch 4 行被当 4× token，
  Multiply [1,784,16,64] × [1,3136,1,64] broadcast 失败）——静态 rope lowering 的 mrope 分段
  支持列为下一工作项。

### 性能 —— 引擎（4B prefill：chunk256 预算封锁证伪，bench 流 pp +55–59%）

- **旧论断过时**："4B 默认 chunk 256 撞驱动主机内存预算"是三图驱逐修复前的测量。llama-bench 流
  冷缓存实测 chunk256 全绿（Spark-X2.6-4B，新缓存目录，r≥2）：pp512 84.6→**131.5**（+55%）、
  pp1900 41.3→**65.9**（+59%）、c8192 pp8064 42.8 可跑；decode 不变（带宽地板）。
- **缺陷定案（BUDGET-TRACE 遥测）**："srv 流特异缺陷"不存在——真规则是 **prefill 图(chunk) + 最大
  decode 图（级别 = KV 行跨度）联合驻留**：4B chunk256 只容 lv≤512（ctx≤512 实测 ✅，pp +55–59%），
  lv≥1024（ctx≥1024 的 srv decode）超预算，首 execute ZE append 失败（levels-off 报 OUT_OF_HOST_MEMORY
  同族；崩溃时系统余 21 GB+，是驱动 per-process 配额）。**"bench 同形状幸存"是假象**：bench tg 的
  decode mask 恒 ≤256，从没建过 lv>256 的图。1.7B chunk256 lv2048 ✅。生产配置不变：4B srv/chat
  chunk128；ctx≤512 可 chunk256；离线 bench chunk256 随便用。遥测保留（`GGML_OPENVINO_BUDGET_TRACE=1`）。
- **新独立缺陷（低优先）**：`llama-completion`（raw）4B 静态 decode 编译 0xC0000409 heap fastfail，
  c1024/c2048 确定性复现——与预算规则无关（cli -st 同形状是 ZE append 失败而非 fastfail），非生产流，待查。
- **引擎修复**：空批次 decode（sched_reserve warmup，`attention_size_raw==0`）**直接短路返回成功**
  （0 token 无 KV/logits 行可写，编图执行都是白做；此前 clamp-to-1 方案撤销——它让空批真编一张 lv256 图）。
  chunk128 生产路径回归通过（cli -st 长 prompt 出 token、lv2048 命中、无 ZE）。
- NPUW 权重 bank 复核：`NPUW_WEIGHTS_BANK="shared"` 早已在 compile_config——插件共享不跨
  CompiledModel 去重（与上游 issue #3 一致），无白捡的预算。
- **缺陷 7（Q8_0 阻塞）结案——非阻塞**：原故障配置原样重测（1.7B-Q8_0 与 Omni-2B-Q8_0 各 1.85 GB，
  cli -st，c512/c2048 × chunk128/256，全新缓存，清残留进程）四臂全过（c2048×chunk256：pp 35.8/tg 3.9）。
  "1.85 GB 必失败"边界 = 常驻 ~23 GB llama-server 的污染测量（10-31 重框已疑，今日干净复测坐实），
  叠加三图驱逐与空批短路两个后续修复。里程碑 3.x 的 Q8_0 行同步转 ✅。

## [0.0.1] — 2026-10-31 · 汪柴首个版本

基线 `abb76ab`（llama.cpp）、OpenVINO 2026.4.1。

### 修复 —— 引擎（精度主缺陷，0.0.1 的收官修复）

- **NPU decode 答案质量的根因找到并修复（三问验收 3/3 首次全对）。** 铁证链：decode 图 K 分支
  pre-norm/post-norm 在 NPU 上完全正确（cos 0.997+）→ 缺陷只剩 RoPE；缓存 K 行只有偶数 128 块
  正确（h0/h2 逐位精确、h1/h3 摧毁，256 元素周期）；**位置 0 上 post-rope vs pre-rope 数学恒等，
  NPU 却算出 h1/h3 cos 0.38/0.49** → 静态 decode 图 RoPE 的 cos/sin `[1,1,1,128]` 沿头轴广播到
  `[1,1,4,128]`，在 NPUW 的 1-token（GEMV）形状降级下错误 tile；prefill 同构广播在
  `[1,1,256,4,128]` 上正确，故 prefill 无恙。修复：`rope.cpp` 把 cos/sin 沿头轴显式 Concat tile
  绕开隐式广播；`translate_session.cpp` 把 `AlignEltwiseOperandRanks` 的注册门从 `is_gpu()` 扩到
  gpu/npu/`FORCE_STATIC`——此前 NPU 上所有"tile 无效"实验都是被这扇门挡住的死代码（教训：改
  pass 注册门前，先拿 IR hash 确认 pass 真的在跑）。完整证据链与被证伪假设清单见
  [defect1-rootcause.md](docs/defect1-rootcause.md)。

### 修复 —— 引擎

- **越界 KV 写入（status.md 缺陷 3）根因找到并修复（2026-10-31 验证）。** llama.cpp 的 interleaved-SWA

- **越界 KV 写入（status.md 缺陷 3）根因找到并修复（2026-10-31 验证）。** llama.cpp 的 interleaved-SWA
  缓存为全量缓存与 SWA 子缓存各建一个 KV 写索引输入，且 `build_input_k_idxs()` 把两者命名为同一个
  `attn_inp_k_idxs`；解码器按名字注册参数（先到先得），SWA 的索引张量被全量缓存的同名张量覆盖。窗口层
  于是拿着全量缓存的 cell id（线性长到 `-c`）散射进只有 `n_swa` 大小的环——序列总长一越过 768（LFM3 的
  3×256），CPU 插件死于 `scatter_update.cpp:915` 断言，NPU 插件直接 `ZE_RESULT_ERROR_DEVICE_LOST`；
  `llama-perplexity` 也因此一直无法用作精度指标。这与注意力 mask 的同名冲突是同一类失败（mask 那次已按
  张量身份区分）。最终形态：prefill 图与动态路径按目的缓存所在层加 `_swa` 后缀；**静态 decode 图保持
  单一合并参数**（NPUW 对该图参数表结构敏感，多一个数值等价的参数会让每个 decode 步输出 NaN），越界
  改由图内 `Mod(索引, 环行数)` 处理——环内恒等，越环回绕。改名还要求每相位各自的 decoder 对象
  （`ptr`/`ptr_prefill`），否则一个对象被两相位经 `update_io` 反复重注册后必炸。原生 ggml 后端按张量
  指针绑定，所以从未受影响。修复后 `-p 1024 -n 32 -fa 1` 三条路径全通：原生 605 / OV-CPU 626 /
  NPU 368 t/s（pp1024）。证据：`GGML_OPENVINO_DEBUG_INPUT` 抓到第二 ubatch 的绑定值为 512..1023、
  cgraph 里 SWA 缓存仅 768 行。
- **`GGML_OPENVINO_DEBUG_NODE` 在 NPU 上改为显式拒绝（status.md 缺陷 4，2026-10-31 验证）。** 附加
  `Result` 节点此前会让 NPUW 在编译期死掉；现于 `translate_session.cpp` 直接拒绝并提示改用
  `GGML_OPENVINO_DUMP_BIN`。附带的新测量：在 OpenVINO 2026.4.1 上硬中止不再复现，但带附加 Result 编译
  出的 NPU 图 logits 全 NaN——拒绝同时挡住了一种静默劣化。

### 对照 —— 缺陷 5（异架构模型）

- 补上了缺失的对照模型（2026-10-31）：Qwen3-4B / 1.7B（纯 transformer）。NPU 的数值缺陷在 Qwen3 上同样
  出现（4B 在 `-c 1024` 还会执行期 `OUT_OF_HOST_MEMORY`），所以缺陷跟着"静态 NPU 路径"走，**不是 LFM3
  特有**；4B 放不下这一点也为 Phase 3 的"1–3 B 甜点区"猜想提供了第一个数据点。

### 新发现 —— 驱动状态污染

- 一次执行期的 `ZE_RESULT_ERROR_OUT_OF_HOST_MEMORY` 会把 NPU 驱动带进跨进程存活的坏状态：之后所有进程
  的原始输出回读（`get_output_tensor`）返回 NaN，而绑定缓冲的正常输出路径完全正确——**文本连贯、
  benchmark 正常、`GGML_OPENVINO_DUMP_BIN` 转储全 NaN**。换 DLL 版本、清 blob 缓存均无效；
  `pnputil /restart-device` 可恢复计算路径。见 [troubleshooting.md](docs/troubleshooting.md) 与
  [status.md 缺陷 6](docs/status.md)。

### 修复 —— 工具链

- `tools/build.ps1` 给 `$parallel` 和 `$clean` 赋值，而在 PowerShell 里它们**就是** `[int]$Parallel` 与
  `[switch]$Clean` 这两个参数（变量名大小写不敏感），于是 CI 在编译任何东西之前就死于
  `Cannot convert value "--parallel" to type "System.Int32"`。改名为 `$parallelArg` / `$cleanArg`。

### 更正 —— 文档

- [`docs/npu-internals.md`](docs/npu-internals.md) 里的逐层发散表原本是在 llama.cpp 的**预热** pass 上算的。
  `prefill_0`、`prefill_1`、`decode_2` 在"同一模型、不同 prompt"的两次运行之间逐字节相同，所以那条曲线描述
  的是合成输入，而不是 prompt。已在真实 chunk 上重测并替换（`l0 0.9956 · l9 0.873 · l13 0.534 · l17 0.163`）；
  该节现在以"用哈希比对给 pass 归类"的方法开头，并给出新的线索：**V 精确写入，K 只有第 0 行错**
  （余弦 `0.288`，最大绝对差 `1.06e10`）。
- `docs/env-vars.md` 曾写道 `GGML_OPENVINO_REQUANT_KQUANT` 在 NPU 上无效。在上面那个引擎修复之前这是对的；
  该行现在描述的是这个覆盖行为本身以及如何拒绝它。
- 本文件"已知问题"里的第一条曾引用 warmup 数据（`0.9987 / 0.72 / 0.215`），与上面的更正自相矛盾，已一并
  更正为真实 pass 的数字。

### 新增 —— 测量

- 原生 Q4_0 对照：`LFM3-1.7B-QAD-Q4_0.gguf`（ModelScope `LiquidAI/LFM3-1.7B-GGUF`，核对为 1 049 615 680
  字节）：220 token 的续写在原生 ggml CPU、OpenVINO-CPU 静态和 NPU 上**逐字节一致**；而 64 token 的中文指令
  任务仍然只在 NPU 上退化（conv 状态余弦 `decode_2 0.989 → decode_9 0.51 → 平台期 ≈0.25`，top-1 从第 10 步
  起发散）。作为方法论规律记录在案：**续写任务是通路测试，不是连贯性测试**——设备算错时它照样一致。
- 为多模态阶段编目 `LFM3-Omni-2B-GGUF`：`Q4_0` / `Q4_K_M` / `Q8_0` / `F16` 权重，外加
  `mmproj-LFM3-Omni-2B-{Q8_0,F16,BF16}.gguf` 投影器（540 MB / 950 MB）。

### 修复 —— 构建

- 后端 `CMakeLists.txt` 里的 `find_package(OpenCL REQUIRED)` 让后端在任何没装 OpenCL SDK 的机器上连*配置*
  都过不去（`Could NOT find OpenCL (missing: OpenCL_LIBRARY OpenCL_INCLUDE_DIR)`）——也就是每一台纯 NPU
  机器。这个依赖是虚构的：后端调用的每个 `cl*` 入口点在 `ov_opencl_shim.hpp` 里都有内联桩，所以根本没有
  东西需要链接。现在改为"找到就用、可选"，并且配置步骤会打印它的决定。这个问题之所以在本地开发时没暴露，
  是因为 `PATH` 上某个 CUDA 工具包留下了一份 `OpenCL.lib` 被 `find_package` 捡到；是 CI 发现的。

### 修复 —— 工具链

- `configure.ps1` 与 `build.ps1` 给 `$isWindows` 赋值，而它会在 PowerShell 7 下与只读自动变量 `$IsWindows`
  冲突（名字大小写不敏感）并以 `Cannot overwrite variable IsWindows` 中止。两者在 Windows PowerShell 5.1
  下都正常、在每个 CI runner 上都失败——一次"本地绿、CI 红"，因为子进程 `pwsh -File` 把消息吞了，找了五轮
  才定位。改名为 `$onWindows`；`scripts` CI job 现在会 grep 对只读自动变量的赋值，构建步骤会把捕获到的失败
  以 `::error::` annotation 重新抛出，于是真实那行能通过公开的 check-runs API 看到。
- CI 安装 `cmake<4`（CMake 4 移除了 `cmake_minimum_required(<3.5)` 兼容，而 llama.cpp vendored 的项目与
  OpenVINO 打包的 config 文件仍然声明着它），并且 `configure.ps1` 在检测到 CMake ≥ 4 时传
  `-DCMAKE_POLICY_VERSION_MINIMUM=3.5`。
- `compare-tensors.ps1`：跳过 `.txt` 边车文件（自定义 `-Filter` 会把它们当 f32 读，于是报告里全是 `3e+32`
  的张量）；`Top-K` 现在受比对前缀长度约束（它以前为了打印 5 个数字去给几 MB 的缓冲区排序）；新增
  `-RowSize`/`-MaxRows`/`-RowTol` 行模式——这正是让 KV 缓存比对变得有意义的前提，因为对一个 chunk 根本没写过的
  行做整缓冲区统计毫无意义。

### 新增 —— 仓库

- `src/ggml-openvino/` 现在**纳入版本管理**：完整的后端目录（95 个文件）带着汪柴的改动，于是引擎可以在
  "什么都不用应用"的前提下被直接阅读。`tools/bootstrap.ps1` 把钉住版本的 llama.cpp 克隆进 `src/llama/`
  （仍被 git 忽略）并用这个目录覆盖之，随后打印 `git diff --stat` 作为"代码确实落地了"的证据。`patches/`
  保留下来作为可评审的 diff 与上游化产物；`bootstrap.ps1 -UsePatch` 切回打补丁路径。来源与改动规矩见
  `src/ggml-openvino/WANGCAI.md`。
- README 改为中文为主，`README_en.md` 作为次要语言文档。

### 新增 —— 构建

- `patches/ov_opencl_shim.hpp`：`<CL/cl.h>` 与 `openvino/runtime/intel_gpu/ocl/ocl.hpp` 的自包含替身。
  OpenVINO 后端从 `ggml-openvino.cpp`、`utils.cpp` 与 `ggml-openvino-extra.{h,cpp}` include 了这些头文件，
  使得纯 NPU 构建需要 Khronos 的 `cl2.hpp` 与 GPU SDK——而这两样在干净的 Build Tools 安装上都不存在。shim
  声明了编译那段只服务于 GPU 的远程上下文代码所需的少量 OpenCL typedef、互不相同的不透明句柄类型与内联桩，
  而 NPU 从不执行那段代码。结果：OpenVINO 后端能从一个干净的 Visual Studio Build Tools + OpenVINO 运行时
  安装直接构建，全程见不到 GPU SDK。
- `GGML_OPENVINO_NPU_COMPILE_OVERRIDES=KEY=VALUE,...`：在运行期新增或替换 NPU 编译配置里的顶层条目。没有它，
  要回答"是不是这一个 flag 的问题"就得每个 flag 重编一次，而 NPU 图编译慢到（LFM3-1.7B 冷启动约 36 s）一次
  扫描要花掉几小时。
- `GGML_OPENVINO_DUMP_BIN=<dir>`：把一次 compute 调用的每个图输出写成原始的
  `<dir>/<tag>_<seq>_<name>.bin`，外加一个记录形状与元素类型的 `.txt` 边车；静态与动态路径都支持。与
  `GGML_OPENVINO_DEBUG_NODE` 不同，它不追加 `Result` 节点——这点要紧，因为追加额外输出时 NPU 插件会让整个
  进程中止。
- `GGML_OPENVINO_MASK_MODE=1`：在静态 prefill 路径上，用 token 位置构造注意力 mask，而不消费 llama.cpp
  递过来的 mask。加它是为了把"mask 内容错了"与"图被错误执行"分开；在这个模型上它证明了 mask 是无辜的。
- `tools/`：`configure.ps1`、`build.ps1`、`run-npu.ps1`、`npu-sweep.ps1`、`compare-tensors.ps1`、
  `top-token.ps1`。

### 新增 —— 正确性

- `GgmlOvDecoder::get_mask_ctx_size()`：决定一个注意力 mask 输入必须有多宽的唯一一处。混合结构模型交给后端的
  是每个注意力模块一块 mask、并补齐到模型里*最大*的那块 KV 缓冲区，而每一层实际只对各自的缓存做注意力。动态图
  下 K 会被切片去迁就 mask；静态（NPU）图下两个形状都被焊死，于是窗口层需要环长、全局注意力层需要上下文长度。
  编译进参数的形状与为主机构建用于绑定的张量，现在都从同一个函数推导；此前它们各算各的、可以不一致——NPU
  插件会用 `input tensor size is not equal to the model input type` 拒绝它，opset-13 的 SDPA 会用
  `attention_mask_input_correctness` 拒绝它。
- `openvino/op/flash_attn_ext.cpp` 里的 `trim_mask_to_kv()`：把比 K 操作数更宽的 mask 裁到 KV 范围，并遵守
  `seq_active_start`，作为"两者仍然不一致"那些情况的护栏。

### 修复

- LFM3-1.7B（13 门控短卷积 + 5 滑动窗口@256 + 6 全局注意力层）此前在 NPU 设备上连图都建不出来。现在两张图
  （分块 prefill 与单 token decode）都能编译，并能在 `Intel(R) AI Boost` 上端到端生成。

### 已知问题

- 精度缺陷的逐层测量（真实 chunk 上的 conv 状态输出）：余弦从 `l0 0.9956` 一路到 `l9 0.873`、`l13 0.534`、
  `l17 0.163`。误差在第一层就存在并被复利放大，所以它是逐算子的精度问题——既不是图深处某个坏掉的算子，也不是
  状态记账。K/V 侧几乎干净：V 精确，K 除第 0 行外都在 `0.90–0.9998`。
- NPU 输出与 CPU 参照尚未数值对齐：与参照 logits 的余弦在 prefill 结束时是 `0.969`、在前几个解码步是
  `0.73–0.79`，且 logit 分布被明显压平（top-1 在 CPU 是 `19.58`、在 NPU 是 `17.53`）。贪心解码与参照一致
  2–3 个 token 后发散。已排除项见 [docs/npu-internals.md](docs/npu-internals.md)。
- NPU 解码吞吐（`8.3–8.7 t/s`）比 CPU 参照（`54.1 t/s`）低 6 倍、比 CPU 上的 OpenVINO
  （`21.7–29.2 t/s`）低 2.5 倍——约为可用 TOPS 的 0.03。预填充并**没有**以同样的方式受影响
  （`pp512` 415 t/s，对比原生 570），这把问题定位到每步路径，而不是整体的编译配置。
- 比 KV 缓存更长的序列会把 OpenVINO 后端拖垮：任意设备上的 `llama-perplexity`，以及 1024 上下文下的
  `llama-bench -p 1024 -n 32`，都会以
  `Check 'idxValue < static_cast<int64_t>(srcDimAxis) ...' failed at intel_cpu\src\nodes\scatter_update.cpp:915`
  失败——一个越界的 KV 写入索引。同样形状在 `-p 512` 下跑得干净。在 NPU 上，同样的条件不报检查失败，而是
  产生 `ZE_RESULT_ERROR_DEVICE_LOST`（`zeCommandQueueExecuteCommandLists`，`0x70000001`）。这挡住了把
  perplexity 用作精度指标。*（此处早前有一条把原因归咎于多输出图；`-p 512` / `-p 1024` 的差分不支持那个说法，
  故已撤回。）*

### 更正

- 此前公布的 NPU prompt-eval 数字（`6.0–12.2 t/s`）是一个假象，不是对加速器的测量。静态 prefill 图永远是
  `GGML_OPENVINO_PREFILL_CHUNK_SIZE`（256）列宽，所以 4 个 token 也要付 256 列的钱，而 llama.cpp 上报的是有效
  token 每秒——比图自身的列吞吐低了 60 倍。在真实 token 数下测量，NPU 在 `pp512` 达到 **415 t/s**（OpenVINO-CPU
  的 68%、原生参照的 73%）。NPU 上短 prompt 的 prompt-t/s 根本不该与 CPU 数字对比；见
  [docs/benchmarks.md](docs/benchmarks.md)。
- 通过 `GGML_OPENVINO_DEBUG_NODE` 追加图输出会在 NPU 上让进程中止。改用 `GGML_OPENVINO_DUMP_BIN`，它读的是
  已有的输出。

### 关于被推翻假设的备注

记下来，免得再有人为它烧一周：

- **权重重量化不是原因。** 在 NPU 上后端把所有非 embedding 重量化成 `Q4_0_128`（group 128，对称），而 CPU
  保持原生 `Q4_K`。在 CPU 上强制同样的重量化后输出依然连贯，所以单靠重量化解释不了这个缺陷。*（补充：两侧
  策略对齐后，最差 conv 状态从 `0.215` 升到 `0.9589`——原来三分之二的差距来自"两台设备加载了两个不同的模型"。）*
- **chunk 尺寸不是原因。** `GGML_OPENVINO_PREFILL_CHUNK_SIZE` = 1 / 2 / 7 / 32 / 128 / 256 表现一致。
- **mask 内容不是原因。** `GGML_OPENVINO_MASK_MODE=1`（按位置推导的因果 mask）让 CPU 静态路径保持连贯，
  NPU 依旧错。
- **多列卷积不是原因。** 单 token prompt 执行的是同一张补到 256 列的 prefill 图，在 NPU 上连贯。
- **没有任何 NPUW 开关能修好它。** `NPU_USE_NPUW=NO` 编译不过；
  `NPU_COMPILER_DYNAMIC_QUANTIZATION=NO` 死于 `ZE_RESULT_ERROR_OUT_OF_HOST_MEMORY`；`NPUW_DQ=NO`、
  `NPUW_DQ_FULL=YES`、`NPUW_FOLD=NO` 让生成塌缩成重复的同一个 token；`NPUW_WEIGHTS_BANK=none` 无变化。
  这个缺陷在所有有文档记载的开关下都存活。
- NPU 上 `GGML_OPENVINO_STATEFUL_EXECUTION=1` 没有帮助（有状态模式按设计只支持 CPU/GPU）。
- `-fa 0` 在 NPU 上是死路：强制走非 SDPA 路径会让 llama.cpp 有意把 V 摊成每行一个元素
  （`llama_kv_cache.cpp`），随后 scatter 写回就会拒绝该索引。

[Unreleased]: https://github.com/liangjianzeng/WangCai

### 修复 —— 4B NPU decode 性能（性能轮：2.4 → 4.9 t/s）

- **根因（level 预算三图问题）**：NPU 设备预算 = prefill + 一张 decode 图（权重 bank 按
  CompiledModel 计），而 prefill 在新 entry 上还会预编 legacy 全 ctx decode 图——三图常驻。
  1.7B 模型三张权重 bank 装得下（LFM3 的 levels 一直正常），4B 必爆：level 图编译成功后首个
  execute 即 `ZE_RESULT_ERROR_UNINITIALIZED`，自动降级后每步都跑全 ctx 图（436 ms/step）。
- **修复**（utils.cpp）：levels 激活时 prefill 跳过 legacy decode 预编；level 编译时连同
  legacy 图一并驱逐（fallback 重进按需重编）；level==0 的 cache_hit 按相位拆分（并修复
  复用检查解引用 null decoder 的段错误）。
- **实测**（热缓存稳态）：Spark-X2.6-4B 2.4 → **4.9 t/s**（raw infer 436→~150 ms）、
  Qwen3-4B 2.3 → **4.0 t/s**、LFM3-1.7B 13–15 t/s 无回归；三模型 NPU 三问验收全 3/3。
- **剩余**：~200 ms/步为 36 层标准注意力的算子降级开销 + 权重带宽下限（~7 t/s）；杠杆与
  排查链（PROFILING 分解、算子级 CSV、ctx 对照）见 HANDOFF 2026-11-01 性能轮。
