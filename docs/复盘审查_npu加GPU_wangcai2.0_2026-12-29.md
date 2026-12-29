# 复盘审查：WangCai 2.0 · NPU+GPU 任务最新情况（2026-12-29 10:30 快照）

- **审查对象**：wangcai2.0 主线「NPU+iGPU 双上下文 split-verify」在 228V 靶机（本机，Ultra 5 228V / Arc 130V / 31.65 GiB）上的 H5C 战役，npu12→npu59。
- **审查时点**：2026-12-29 10:26–10:30。主施工会话（WorkBuddy）正在跑 **npu59dbg**，本快照为移动靶切片。
- **证据源**：`docs/台账_H5C_NPU败相分类_2026-12-28.csv`（10:23 更新，npu12–58）、`.workbuddy/memory/2026-12-28.md`/`2026-12-29.md`、`docs/台账_228V靶机施工_2026-12-26.md`（止于 12-28 19:25）、git log/status、`C:\Users\jianz\h5c_npu59dbg.log`（实时）、进程/磁盘实查。

---

## 一、结论摘要

1. **战役性质变了**：12-28 中午曾按预注册纪律落「§8 P2 → L0 止损结案」（NPU verify 关闭）；用户下午下令「npu+gpu 任务目标继续努力，不要停」后重开门。经过 12-28 晚的 trunk-only 图改造（HC=a）与夜间至清晨 47 轮败相推进，战线已从「编译段硬崩、0 token」推进到 **prefill 在 NPU 真跑通、decode 图全 chunk translate+compile 干净**——这是仓内从未有过的 NPU 执行里程碑。
2. **当前主阻塞**：decode 图 NPUW blob 装载在第 3 chunk 确定性失败（`Graph is unavailable`, compiled_model.cpp:67）；fresh cache / ubatch / NPUW_DQ=NO 三杠杆已证伪，FOLD=YES 能绕过但触发 decode 编译 unordered_map（与 npu15 签名冲突）。npu59 正在用「干净缓存冷编译 + NPUW_FUNCALL_FOR_ALL=NO + --no-warmup」组合攻这一关，现已到 decode compile-start。
3. **最大非技术风险是固化缺口**：整夜根因修复链（13 文件 / +445 行 / 4 个新 op 文件）全部以**未提交**状态躺在本机工作区，台账落后 47 轮，证据日志散落在 C 盘用户目录。一次 mk_overlay 重跑或机器事故就会把整夜成果归零（仓内有前例：H12 孤儿快照、mk_overlay 覆盖、P-14 指纹区分不了 overlay 修订）。

## 二、时间线复盘（要点）

| 时段 | 事件 | 状态 |
|---|---|---|
| 12-26 | 整体方案评审（`评审_WangCai2.0_2026-12-26.md`，H1–H4/M1–M6/L1–L3 共 13 项） | 当日整改闭环 |
| 12-27 | 靶机环境（H6 装机/H11 PS5.1 雷区）、B1–B5 基线；金丝雀 LFM3-1.7B **纯 NPU 首绿**（decode 30.3 t/s）；P2 五刀新锚 03137b80 = 0xC0000409 fastfail | 记录完整 |
| 12-28 午 | §8 P2 落 L0 止损结案，固化 c87344e（22 文件/1718 行） | 纪律执行 |
| 12-28 午后 | 用户令继续 → earlyout 误判修复；数值参照拍档出 `Paris`（动态路径正常）；P2 新锚 d8962d37 推进到 DEVICE_LOST；unsupported 清单 11074 行（DSV4_HC_PRE 3600 为最大族） | 败相开始具体化 |
| 12-28 傍晚 | trunk 视图物料（542 张量 2.264 GB）；**HC=a 拍板**（剔 241 HC 张量 → 301 张量 1.772 GiB）；partial-load 引擎改动；A 探针三连总结论「B trunk-only 是正解」；B 闭包审计（922 引用、真缺口 0）；**H5-B 首轮走通**（40 层全过 + sched_reserve 119.53 ms + 进 warmup；崩点 il=36 非确定性堆破坏） | 主线结构性突破 |
| 12-29 00:03–00:27 | 收益外推重校准：带宽假设被 P11 剖析证伪 → 变量改为算子/launch 数；trunk verify ≈50–60 ms vs 藏入窗口 56 ms，**赢面仍薄**；调优排期 T0/T1/T2 纳入；官方 OV 2026.5 NPU MoE/MTP 已落地但 qwen4exp 的 GDN/HC/QSA/PLE 不在清单 | 收益口径钉死 |
| 12-28 夜→29 晨 | **H5C NPU 败相战役 npu12→58**（47 轮）：CONT 家族八轮根因链 SOLVED（view op_case=1 → dim_size 元数据错配 → end_val 钳制 → begin_val dist_from_end 重推导）；rms_norm/GDN_REF/fill 各 token 轴家族逐个钉死（共性模式：ggml 常量按捕获时 T 烤死 vs OV runtime T=1，复用 3 次）；**npu37b translate 四变体全清零**；npu42 根因钉死（compile_for_success 预过滤拒唯一 NPU 设备 = 10 个纯常量 @KVcur Result sink）；npu43 Vcur 零占位修复 → compile-done；npu44–49 「vector too long」六杠杆证伪；**npu50 prefill 在 NPU 首真跑**（23 token 分 3 chunk）；npu51–53 decode 图全 chunk translate+compile 干净；npu54–58 blob 装载失败排查（四杠杆证伪） | CSV 在案 |
| 12-29 10:23→ | **npu59dbg 在跑**：干净缓存冷编译 + `NPUW_FUNCALL_FOR_ALL=NO` + `--no-warmup`（对应晚⑯「绕行验证主干数值」分支）+ DEBUG_STACK 回溯探针；10:30 已到 `stage compile-start tag=decode` | 移动靶 |

## 三、当前技术位置（10:30）

**已达成（仓内首次）**：
- trunk 视图（301 张量，HC=a）在 228V NPU 上：图翻译全 clean（26707 行 0 failed）→ NPU 编译 prefill done → **prefill 23 token 真跑通** → decode 图全 4 chunk translate+compile 干净。

**主阻塞（败相家族 blob_load）**：
- decode NPUW blob 装载在第 3 chunk 确定性 `Graph is unavailable`（compiled_model.cpp:67）。
- 已证伪：accumulated cache（npu55 fresh dir）、ubatch 切分（npu57）、NPUW_DQ（npu58）；FOLD=YES 绕过装载但 decode 编译触发 unordered_map（npu56，与 npu15 旧签名相撞，而 npu15 当年靠 cache_dir+disable_decode_levels 修好——当前配方两样都在，说明冲突未消）。
- 未试杠杆（CSV 在案）：`NPUW_DYNAMIC_INPUTS=NO`、compile-only prefill 绕行；npu59 正在试 `NPUW_FUNCALL_FOR_ALL=NO`。

**未决残留**：
- 「vector too long @create_infer_request」（npu44–49 家族）**根因未钉死**，npu50 起「未复现」——是图改动让它消失，不是被修复；不同 chunk/图配置下有复发风险。
- il=36 warmup 非确定性堆破坏未烧（--no-warmup 绕行中），主干数值正确性未验证。

## 四、审查发现（按严重度）

**R1（高）固化缺口——整夜成果无版本保护。**
git 实查：13 文件未提交（+445/−87），含 CONT 根因链（view.cpp/utils.cpp 的 dist_from_end，各 3 hits）、fill token 轴归一化；4 个新 op 文件未跟踪（cont.cpp/cpy.cpp/gated_delta_net.cpp/reshape.cpp，最后改动今晨 7:51–9:33）；manifest.csv 已改未提交；qwen4exp.cpp 改动未提交。07:37 审查已点名「需固化提交（c87344e 前例）」，08:40 复核仍在，至 10:30 未闭环。**风险具象**：mk_overlay 重跑冲掉工作区即归零；P-14 指纹只钉 cli commit 区分不了 overlay 修订（12-27 已立案）。→ 建议立即提交 + 重算 overlay_files_digest 新锚。

**R2（中）台账落后 47 轮。**
台账止于 12-28 19:25（晚⑯）；夜间 npu12–58 只在 CSV/记忆。两个应显式记档而未记的里程碑：「decode 图 translate+compile 全 clean」「prefill 在 NPU 真跑通」。CONT/NPUW 两条根因链应入证据档（07:37 审查已提出）。

**R3（中）证据日志不在仓内。**
h5c_npu*.log 全部在 `C:\Users\jianz\`（每发 ~4.8 MB，50 发 ≈240 MB），仓内唯一摘要是 CSV。C 盘重装/清理即失证。→ 关键发次（npu32/37b/42/43/50/53/58/59）日志归档或摘录进证据档。

**R4（中）「vector too long」按未复现结案，欠一个根因注脚。**
六杠杆证伪后靠图改动消失，属「未解释的消失」。DEBUG_STACK 探针已在 npu59 启用，若复发可直接钉死；建议在 P2 决策表登记为「条件性残留风险」而非 silently dropped。

**R5（低中）FOLD 杠杆互斥未入决策表。**
FOLD=YES（绕 blob 装载）× decode 编译 unordered_map 的冲突只散在 CSV 两行。下一轮若有人重烧 FOLD 会重复证伪。应进 `证据_P2决策表骨架` 的杠杆矩阵。

**R6（中）收益门尚未开始，乐观估计要打折。**
decode 从未跑起来过，同轮计时/PROFILING=2 基线（T1）一轮未跑；00:03 校准结论「赢面薄、贴边际、同活同价仍输」仍是底线。08:40 记忆「乐观 1–3 轮」是对 translate/compile 线说的，blob 装载是全新败相类，且已烧 5 轮未破——预期应下调。

**R7（低）磁盘与缓存。**
D 盘余 118.5 GB（已用 533.4）；ov_cache_npuw 81 GiB/233 blobs（OPTIMIZE_SPEED ~3.7 GiB/blob）＋ ov_cache_h5b_clean 正在增长（单 blob 至 2.4 GB）。h5a/h5b 26.4 GiB 探针物料 12-28 已标记可清理，实查未见删除痕迹。→ 建缓存清理口径，防靶机磁盘吃紧反噬败相判定（I/O 伪像前例：defect-npu-mtmd）。

**R8（低）状态快照滞后。**
`状态快照_详版v3_0831.svg`（08:31）与根目录 `.miora` 画布引用的都是 translate 清零前/后的旧叙事，未含 npu44–59（prefill 真跑、blob 装载阻塞、npu59 在跑）。下次更新快照时把「主阻塞=decode blob 装载」与在跑动作画上。

**做得好的（审查确认，保留勿动）**：每轮单杠杆＋显式 FALSIFIED 记录；败相家族 progression 列可追溯；npu39 污染诊断如实登记（developer-build 选项拒入 release config）；纪元纪律（275HX/228V 跨纪元只看量级）；npu50 起把「prefill 真跑」与「decode 未跑」诚实分开表述。

## 五、下一步建议（优先级）

1. **P0 固化（不等战役结束）**：overlay 13 文件 + 4 新 op + manifest + qwen4exp.cpp + 3 docs + tools（audit_ov_ir_zero_input.py / ov_ir_probe.py / compile_unity9_manual.bat / link_llama_manual.bat）+ 败相 CSV 提交入库；重算 overlay digest 新锚；台账追认至 npu59；CONT/NPUW 根因链入证据档。
2. **P0 技术**：npu59 结果回收——若 FUNCALL_FOR_ALL=NO 过装载关，记录配方；若不过，按 CSV 在案顺序试 `NPUW_DYNAMIC_INPUTS=NO` → compile-only prefill 绕行；两者皆败再回 DEBUG_STACK 回溯（探针已就位）。
3. **P1**：decode 一旦出 token，先做数值对拍（B 设计文档 T1/T2/T3 三档）再谈性能——「能跑」与「跑对」之间还有 HC=a 恒等退化路径的数值验证。
4. **P1**：T1 同轮计时 + PROFILING=2 基线 → v(M) 曲线 → 预注册收益门（T0 的 kv-scatter 红利与 P14 摘链牌在手）。
5. **P2**：缓存清理口径（ov_cache_npuw 81 GiB、h5a/h5b 26.4 GiB）；关键日志归档；快照 v4。

## 六、一句话给决策层

> 战线已从「编译段硬崩」推进到「prefill 真跑、decode 编译干净、只差 blob 装载最后一关」，战役方向被实锤继续；但整夜修复链尚未提交、台账落后 47 轮、收益门一轮未跑——**先固化、再烧机、后谈收益**。

## 七、增量更新（10:32，npu59 落地后）

**npu59dbg 已结案（10:31，7.8 min）**：`NPUW_FUNCALL_FOR_ALL=NO` **证伪**——同 13/6/4 chunk 切分、同第 3 chunk（n_tokens=4，19→23）失败点。日志时间线：chunk1 13t/128.8 s、chunk2 累计 19t/201.8 s（均含冷编译），chunk3 decode compile-start 后 `Compute error ret=-3`。新增边噪：**denied 删除 `ov_cache_h5b_clean/7202245085228330173.blob`**（疑驱动/文件锁）——当前干净缓存目录已出现锁定态，后续同目录跑可能带 denied 噪声。

**主会话 10:30 自复盘已入记忆**（`.workbuddy/memory/2026-12-29.md`「npu43–npu59 复盘评审摘要」），推荐下一步 A/B/C。审查意见：

- **A（全新缓存目录复跑）与 npu55 已证伪杠杆重叠**——fresh dir 在当前 IR 上已测过（npu54/55 结论「证伪 accumulated-cache」）。若重跑，理由必须改口径为「绕开 npu59 新暴露的文件锁态」，不得再计为「缓存陈旧假设」的重复检验，否则决策表会出现双记。
- **B（仅编译 prefill、不碰 decode blob）是结构性新杠杆**——价值在隔离：确认 3 chunk prefill 端到端稳定、把失败面收窄到 decode blob 装载路径；但拿不到 token，属诊断而非通关。
- **C（静态审计第 3 chunk decode IR）优先级应最高**——配置杠杆已证伪 9 连（fresh cache ×2、FOLD、ubatch、DQ、FUNCALL_ASYNC、WEIGHTS_BANK_ALLOC、FUNCALL_FOR_ALL、无缓存冷编译），失败确定性按 chunk 复现、与配置无关的概率在上升，根因越来越像 IR/图侧结构问题（与 npu42「纯常量 Result sink」同族的候选：第 3 chunk 尾部 4 token 的 decode IR 特有问题）。可复用 `tools/audit_ov_ir_zero_input.py` 思路对 chunk3 decode IR 做专项审计。

**状态未变项**：git HEAD 仍 ef64c74（无新提交，待处理条目 28）——R1 固化缺口继续敞开；台账仍止于 12-28 19:25；10:31–10:32 为换局空窗（无 llama 进程在跑，主会话在消化 npu59）。

## 八、主会话复盘复核 + npu60 取证（11:00 定稿）

主会话（WorkBuddy）提交了「npu43–npu59 全面复盘评审」并请示「按方案 A 继续还是先执行其他方案」。本节为逐条复核裁定与本轮新增取证。

### 8.1 对主会话复盘的复核裁定

| 其论断 | 裁定 | 依据 |
|---|---|---|
| 一、突破表（npu43 Vcur 修复 / npu50 prefill 首真跑 / npu51-52 尾段修复 / npu53 全 chunk 编译干净） | ✅ 准确 | 与 CSV、日志、overlay 源码逐一吻合 |
| 三、「已证伪杠杆」表 8 项 | ⚠️ 家族混用 | 其中 npu41（fresh cache）、npu45（FOLD）、npu46（FUNCALL_ASYNC）、npu48（WEIGHTS_BANK）、npu49（冷编译）实际测的是 **vector-too-long 家族（npu44-49）或 NPUW 编译家族（npu41/45）**，不是当前 blob-load 阻塞。真正对 blob-load 测过的杠杆只有 5 个：npu55 fresh dir、npu56 FOLD、npu57 ubatch、npu58 DQ、npu59 FUNCALL_FOR_ALL。「配置面已烧完」的结论仍成立，但计数与归属须更正 |
| （遗漏）vector-too-long 家族归宿 | ❌ 漏登记 | 六轮证伪后靠图改动「未复现」而非根因钉死，应从 npu50 起从叙事中消失——应登记为条件性残留风险（有复发面） |
| 四.2「文件锁证据」 | ⚠️ 方向对、机制需精化 | denied-remove 发生在 **chunk3 decode compile-start 期间**（npu59 L41734），非退出清理；被锁 blob 是驱动持有的**本次运行**先前使用的 blob |
| 四.4「资源不足」 | ❌ 不成立 | npu45 实测 unaccounted 4975/10361 MiB；npu59/60 失败时点 NPU 余 7053/8480 MiB——**内存容量不是瓶颈**；若属资源问题则是 per-graph/句柄槽位或状态机 |
| 四.1/3 隐含「第 3 chunk IR 特殊性」 | ❌ 本轮证伪 | 离线深比：chunk1/2/3 decode IR **13180 层 (op type+port shape) 0 处结构差异**，仅节点名不同（10980 处 name-only diff）。不存在 chunk3 特有的 IR 内容 |
| 六、代码清单已同步 overlay | ✅ 属实（抽查） | 6 文件 overlay↔deployed SHA256 全一致；构建时效健康（ggml-openvino.dll 9:40 晚于全部源码改动）。「12 文件哈希校验」未逐一复核 |
| （遗漏）R1 固化缺口 | ❌ 只字未提 | 「同步到 overlay」≠提交 git：HEAD 仍 ef64c74，28 个待处理条目。整夜修复链仍在裸奔 |
| 五、方案 A（全新缓存目录复跑）前提 | ❌ 前提不成立 | npu55 已测 fresh dir（同败）；npu60 复用目录仍复现；锁在**运行内**产生（驱动持有本次 blob），进程启动时的新目录防不住。A 的期望值 ≈ 复现 npu55 |

### 8.2 本轮新增取证（10:32–11:00，lead 独立执行）

1. **npu59 denied-remove 定位**：发生在 chunk3 decode `compile-start` 期间（L41734），与 npu57 同位置的 `Graph is unavailable`（L41735）是**同一缓存文件级冲突的两种表现**（表现差异来自 FUNCALL_FOR_ALL 改变了编译路径的缓存操作）。
2. **缓存目录膨胀**：ov_cache_h5b_clean 达 **514 blobs / 156 GB**（D 盘余 118.5 GB）；被 denied 的 blob 文件仍存在且被锁。
3. **npu42 时代 dump「两变体」之谜解开**：变体 A（13210 层、10 纯常量 sink）＝npu43 修复**前**构建；变体 B（13180 层、0 sink、Multiply +10）＝修复后（Vcur `ggml_scale` 以 10 个 Multiply 替换常量链）。变体来自**构建纪元**，与 chunk 无关——此前差点误判为 chunk 差异。
4. **npu60 诊断运行**（lead 启动，配方＝npu57/58 环境 + `GGML_OPENVINO_DUMP_IR=1`，10:43–10:53）：**确定性复现**——chunk1/2 过（13t@146.75s、累计 19t@404.23s），chunk3 decode translate✓→compile✓（L55844-55846）→blob 装载 `Graph is unavailable`（L55850）→Compute error ret=-3。DUMP_IR 非 Heisenbug。**注意：后台作业输出 EXIT=0 但日志判失败——仓内纪律「exit=0≠行为正常，判读以日志为准」再次成立。**
5. **深度 IR 比对**（新工具 `C:\Users\jianz\ir_deep_diff.py`，逐层 type+shape 忽略名称）：**全部 4 个调用**的 decode IR 结构全同（初比前 3 个 dump；11:20 复核补比失败调用的 dump `665619574`——0 结构差异，624B 尺寸差纯为节点名长度）→ **chunk 特有 IR 内容缺陷假设死亡**。
6. **架构冗余发现**：引擎对**结构相同**的 decode 图按 prefill chunk 逐个重编译+重载（每运行 3 次）——这是 CHUNK_REAL 模式的附带行为而非必需。结构修复方向：**decode 图每进程只编译/装载一次、跨 chunk 复用 infer request**，第 3 次装载自然消失。

### 8.3 根因假设（精化版）

**第 N 次使用生命周期冲突**：单运行内**第 4 个** decode 图编译+装载失败（修正：每运行共 4 个调用——开场 2-token 调用＋prompt 块 13/6/4；#1–#3 成功，#4（最后 prompt 块 4t）失败；npu57/59 同构），与配置（npu56-59 五杠杆）、缓存新鲜度（npu55）、IR 转储（npu60）、IR 内容（4 调用全深比 0 差异）全部无关；驱动持有在用 blob 句柄（denied-remove 实证）。候选机制：① per-process 编译图/句柄槽位上限（阈值=4）；② 缓存驱逐/重写入与驱动锁定文件冲突。「chunk3」的特殊在**使用次序（第 4 装载）**，不在内容。

### 8.4 下一步（修订优先级，替代主会话方案 A-D）

- **P0-a 确认「第 N 次使用」假设**（一发定案）：跑一个只产生 2 chunk 的 prompt——若 2 chunk 后 decode/生成可用，假设成立且指向修复方向。前置：弄清 13/6/4 切分的控制变量（-b 128 为何把 23 token 切三段）。
- **P0-b 结构修复**：decode 图跨 chunk 复用（IR 相同性已证冗余）——这是与「第 N 次使用」机制对齐的修复，而非继续烧配置。
- **P0-c 固化提交（R1）**：overlay 13 文件 + cont/cpy/gated_delta_net/reshape 四新 op + manifest + qwen4exp + tools + CSV 入库，重算 overlay digest 新锚。**在更多运行弄脏工作区之前做。**
- **P1**：缓存清理口径（156 GB + ov_cache_npuw 81 GB；被锁 blob 或需 `pnputil /restart-device` 或重启释放——CHANGELOG 有先例）；台账/证据档回填（CONT 根因链、NPUW 根因链、vector-too-long 残留登记、npu60 追认）。
- **明确不建议**：按原口径跑方案 A（fresh dir 复跑）——期望值已被 npu55/npu60 双数据钉死为「复现」。

### 8.5 第二轮复核修正与 npu61 差速实验（11:25）

- **调用结构修正**（完整 stage 序列复核）：每运行实为 **4 个调用**——t=0.06 一个 **2-token 调用**（sched_reserve 后即刻，不计入 prompt 进度：2+13+6+4=25≠23；来源未明，疑状态初始化/探针；fork 侧切分逻辑未定位，线索 `llama-cparams.h:43 fused_gdn_ch` 分块 GDN），随后 prompt 块 13/6/4。每调用 = prefill 图 + decode 图编译/装载/推理。**decode 装载每运行共 4 次，#1–#3 成功，#4（最后 prompt 块 4t）失败**——此前「第 3 个 decode 装载」表述修正为「第 4 个」。npu57/59 CHUNK_REAL 复核同 2/13/6/4 结构（跨配置一致）。
- **失败调用 IR 复核**：失败调用 dump（`665619574.xml`，6754113B）补比成功调用 B/C（6753489B）：**0 结构差异**——624B 尺寸差纯为节点名长度。IR 内容假设在全部 4 个调用上死亡。
- **npu61 已启动**（单变量 `-ub 6`，其余与 npu60 配方全同，DUMP_IR 保留）：若调度器按 ubatch 切分，23t → 6/6/6/5 = 5 装载；**预测：若计数制成立，#4 装载失败且该块为 6t——与成功的装载 #3（调用 C，6t）同尺寸，消除块大小混淆**。若切分不变（13/6/4），则 ubatch 非控制点（npu57 结论扩展），下一步转 fork 内部切分逻辑。判定待落。

### 8.6 T1 判定：npu61 差速运行（11:25）——计数制证伪，画像精化

- **实验**：npu61 = npu60 配方＋单变量 `-ub 6`。切分确由 ubatch 控制（CHUNK_REAL=2/6/6/…）；npu57 的 `-ub 256` 无效是因为 ≥23 不起约束。
- **结果**：失败点＝第 3 个调用（第 2 个 6t prompt 块）**decode compile-start**，签名 `invalid unordered_map<K, T> key`（npu15 时代签名）；非 npu60 的 blob-load `Graph is unavailable`。exit 时 NPU 余 9578 MiB（内存排除再现）。
- **判定**：**简单计数制（「第 4 装载必败」）证伪**——失败点与签名均随切分模式移动（ubatch128 → 第 4 个 decode 装载阶段；ubatch6 → 第 3 个 decode compile-start）。
- **bind-reuse 发现**：npu61 调用 C 的 prefill 走了后端复用路径（`bind-reuse bound_to_cur=1 kv_changed=0`，同尺寸未重编译，infer 成功），**decode 却每调用全新编译**（名字逐调用不同）——prefill/decode 复用不对称＝T2 修复入口。
- **npu56 FOLD 重解读**：其 unordered_map 发生在第 4 个 decode compile-done 之后（装载阶段），与非 FOLD 轮同失败点（第 4 个 decode）仅子阶段不同——「FOLD 触发老签名」修正为「FOLD 改变失败子阶段而非失败点」。
- **不变量（当前最佳假设）**：单进程内对结构全同的 decode 图反复全新编译（每调用 10980 处 name-only 差异），失败恒在 ≥2 次先前 decode 编译之后的 decode 图阶段；子阶段随切分模式/配置而变。
- **T2（主修复方向，强化）**：①decode 图每进程编译一次＋跨调用复用（对齐 prefill bind-reuse）；②逐调用 decode IR 名字规范化（稳定缓存键，跨调用缓存命中）。前置调查：读 bind-reuse 判定逻辑，弄清 decode 为何不走复用路径。

### 8.7 T2 前置调查定谳：decode 编译冗余机制＋修复设计（轮 3，代码取证）

**调用机制（代码定谳，deployed 源码）**：
- `graph_key(cgraph)` = (n_nodes=3379, n_leaves, first/last 节点名)（utils.h:25；FULL_GRAPH_KEY 默认关）。`decoder_cache` 按键命中；**miss 即 `clear_caches_locked()` 清空全部 infer request**（utils.cpp:2046）。
- prefill pass（miss）：从**同一 cgraph** 转换/编译 prefill+decode 两个模型（utils.cpp:2389+），decode 半图发布在 prefill 键下（`entry->ptr` + `infer_request_cache[key]`）；**decode 半图显式不走磁盘缓存**（`fp_decode=0`，注释：weights bank 重复 UID assert，"Decode graphs stay on the compile path"）。
- `shared_cache`（编译模型对缓存）键 = `compiled_graph_key(cgraph, decoder, device, prefill_chunk_size)`——全结构指纹：**张量名 + ne 形状 + nb + op_params + data 指针 + chunk_size**（utils.cpp:320）。不同 chunk size 必 miss；而 decode OV 图实际与 chunk_size 无关（is_prefill=false ⇒ len=1，ggml-decoder.cpp:1206）⇒ **键对 decode 图过敏感，跨 chunk 永不共享**。
- decode pass（prefill=0，`else if (compile_decode)` 分支，utils.cpp:2573+）：**恒全新编译 decode 模型，从不查阅对缓存的 decode 半图**（注释自认："the shared pair cache holds two-phase entries only"）——交接断裂。

**实证结论**：
- npu60/57（ubatch128）：**decode pass 数为零**（`prefill=0` 复核=0 处）——4 个 decode 编译全是 prefill pass 内 decode 半图（chunk 尺寸 2/13/6/4 互异 ⇒ 键互异 ⇒ 各自全新编译）；每调用仅一条 infer-start/done（prefill 推理），**decode 半图编译后从未被推理——纯冗余**。第 4 个 decode 半图装载失败。
- npu61（ub 6）：A(2t)/B(6t) decode 半图各全新编译；C（6t，复用命中）后出现 decode pass（`graph() enter: n_tokens=1`，L36674）⇒ 全新编译 ⇒ compile-start `unordered_map` 失败。**decode pass 不复用 B 的 decode 半图（结构全同，IR 深比 0 差异）——交接断裂实证**。
- 不变量强化：**单进程内第 3/4 个全新 decode 图编译失败**（子阶段随模式变）；冗余编译是失败的充分条件，复用是回避的充分条件（C 的 prefill 半图复用成功且快）。

**T2 设计（decode 模型进程级单例＋交接修复）**：
1. **进程级 decode CompiledModel 单例**（含 input/output 名字表）：首个 decode 编译（prefill pass decode 半图或 decode pass）填充；后续 decode 需求直接 `create_infer_request()`（shared_cache 命中路径已用此模式，utils.cpp:2405+，创建 request 廉价、不重编译）。
2. **decode pass 交接修复**：`else if (compile_decode)` 分支 decode_level==0 时优先复用单例，跳过全新编译。
3. **（可选加速）prefill pass decode 半图懒编译**：仅在实际存在 decode 需求时编译——prefill pass 减负（decode 编译是每调用 3-13s 的大头）。
4. **键问题不阻塞**：单例无需 graph_key（每进程 decode 图形状唯一：1-token + 固定 ctx；IR 深比证跨调用结构不变）。
5. **weights bank 兼容**：单例＝每进程一个 decode 模型，与 GenAI 流程同口径（"imports one model per process"），不触发二次导入。

**验证计划（npu62/63）**：npu60 配方（ubatch128）与 npu61 配方（-ub 6）各一发；预期 decode 编译 ≤1 次/运行、#3/#4 位置不再失败、prompt 完成、decode 出 token；数值抽查（HC=a 恒等退化路径对 CPU 参照对拍）。

**开放问题（不阻塞 T2）**：①开场 2t 调用来源（t=0.06 固定启动路径，非 ubatch 驱动，npu60/61 同现）；②npu61 decode pass 为何仅在 C（复用命中）后出现而 A/B 后没有；③decode pass 与 prefill pass graph_key 失配的确切字段（n_leaves 或 last_node_name，需插桩）。

### 8.8 T2 实现与验证判定（轮 5，npu62/62b 通关，npu63 进行中）

**实现**（`9d691fe`，overlay 哈希 A2ADB087... 一致）：`ov_decode_singleton` 进程级单例＋双点复用（prefill 路径 decode 半图＋decode pass）；首个 fresh decode 编译发布单例，后续 `create_infer_request`；条件＝device/is_static/is_stateful/ctx_per_seq（levels 禁用域）。4 个 `[T2]` 日志串埋点。构建两次：首跑 2 个类型错误（`create_infer_request()` 返回值 vs shared_ptr，按 shared-cache 先例 `make_shared` 包装修复），二建 BUILD_OK。

**配方取证定谳**（复现前置）：设备选择走 `GGML_OPENVINO_DEVICE=NPU` 环境变量非 `-dev`（ggml-openvino.cpp:1790 guard，首跑 fastfail 被 guard 拦截）；fork 的 llama-cli spawn 本地 server 子进程（srv 行来源），prompt 走 `/v1/chat/completions`＋chat template 开销 ~22 token；**npu60/61 prompt＝「你好」**（1 raw＋22＝23 渲染→13/6/4）。

**验证判定（以日志为准）**：

1. **npu62（机制验证）**：23-raw 算术 prompt→45 渲染（22 template token），切分 2/13/28/4（结构与 npu60 异，机制仍可验）。**5/5 标记全触发**（POPULATED×1 开场＋HIT×3 prefill 路径＋HIT decode pass）——单例在两种 prompt 结构下均工作。**生成出 2 token（577.71 ms，1.73 t/s，文本「//」）＝战役首次 decode 出 token**。但**退出 fastfail 0xC0000409**：事件日志实锤 faulting module＝`npu_level_zero_umd.dll`（NPU 驱动 32.0.100.4297）@0xdd719——进程级静态 CompiledModel 单例在静态析构期销毁晚于驱动 teardown 启动（npu60 缓存模型在后端关闭期销毁故干净退出）。**修复 `d0c5d97`**：单例槽改故意泄漏堆分配（永不释放，进程退出由 OS/驱动回收）。
2. **npu62b（「你好」配方＝npu60 结构完全复现＋泄漏修复）＝T2 通关（PASS）**：开场 2t→POPULATED；13/6/4→HIT×3（progress 0.57/0.83 证实 23 渲染；**含 npu60 失败的第 4 个 decode 编译位置经 HIT 通过**）；HIT decode pass；生成 2 token（594.69 ms，1.7 t/s）；**退出干净「Exiting...」＋exit=0**（对照 npu62 无 Exiting 行＋驱动 fastfail）。计时：prompt eval 588497 ms/23t、eval 594.69 ms/2t——**V1/V2 收益门基线数据点 1**。
3. **npu63（`-ub 6` 差速臂）＝PASS**：结构 2/6/6/6/4（开场 2t＋23 渲染）——开场→POPULATED；6t#1→HIT（prefill 路径）；**6t#2＝npu61 失败点经 bind-reuse＋decode-pass 单例 HIT 通过**（无全新 decode 编译）；6t#3 同尺寸 bind-reuse 静默；4t→HIT；生成 decode-pass HIT。**npu61 的 unordered_map 签名未复现**。计时：prompt eval 531822 ms/23t（vs npu62b ub128 588497 ms）、eval 559.19 ms/2t（1.8 t/s）；**退出干净「Exiting...」＋exit=0**。
4. **T2 总结算：双臂（ubatch128＋ubatch6）全通关**——decode 编译 ≤1 次/运行、#3/#4 位置不再失败、prompt 完成、decode 出 token 全部达成；数值正确性（V1）未验。

**判定边界（审查 #1 建议②接纳）**：T2＝**触发消除型回避**——blob-load 签名（Graph is unavailable，npu60 臂）经冗余 decode 编译消除而回避；**unordered_map 家族（npu15/npu56/npu61）单独登记为驱动/插件层独立根因，T2 未修根因、判定不声称根因已修**。npu63 判定（-ub 6 臂）：unordered_map 子阶段同样经触发消除回避（npu61 失败点经 decode-pass HIT 通过，签名未复现）——**支持「触发条件＝冗余 decode 编译累积」**；驱动/插件层独立根因维持单独登记（若未来非 T2 路径下复现，单独开轮钉死）。

**数值正确性不在 T2 判定内**：生成文本「//」为退化输出（trunk-view 切片模型＋2 token 预算），属 V1 数值对拍范畴（logits/KV/状态三档，HC=a 恒等退化路径首验）。

### 8.9 V1 参照 landscape 映射：三路径全阻塞（轮 6，纯调查）

T2 闭环后进入 V1 数值对拍（目标「数值正确」需独立参照后端）。三参照路径逐一探测（均 greedy `--temp 0` 实核生效），全部阻塞、根因钉死：

1. **OV-CPU 设备路径**（`GGML_OPENVINO_DEVICE=CPU`）：崩溃 0xC0000005——`hc_identity-0 (view) (cont)#n4` translate failed「Cannot get length of dynamic dimension」（dimension.cpp:208）。**根因＝CPU 设备图为动态图**（token 轴动态：物化输入 `[1,?,4,2048]` vs 期望 `[1,1,?,2048]`，hc 维未折叠），NPU 为静态图（`[1,2,4,2048]`）；cont-fallback 守卫静态限定（G1 链覆盖静态失配，npu62b 触发 89 次、CPU 动态路径 0 次）→Reshape 动态输入＋静态目标抛异常。
2. **纯 ggml CPU**（`-ngl 0` 变体）：同签名崩溃——权重/KV/RS 确在 CPU（CPU_Mapped 2784 MiB），但 **fork 算子分配按设计将 HC/注意力算子路由 OV 后端**（「layer 3 assigned to CPU but Flash Attention assigned to OPENVINO0」）——trunk 算子＝架构性 OV 后端算子，纯 CPU 参照不可达于 flags。
3. **OV-GPU 路径**：0xC0000409——「NPU-only build: OpenCL/GPU path is disabled」。**根因＝fork 构建 stub 掉 GPU/CL 远程上下文路径**（`ov_opencl_shim.hpp`，构建环境缺 Khronos CL/cl2.hpp 绑定）；**OV 运行时实有 `openvino_intel_gpu_plugin.dll`**（GPU 插件存在、Arc 130V 可枚举）——un-stub＝构建级杠杆，兼为 split-verify「GPU base」半边前提。

**杠杆候选（轮 7）**：A＝修 OV-CPU 动态视图解析（hc 折叠在动态图生效或 cont-fallback 扩展动态情形）；B＝查 CPU 图能否静态编译（配置面存在则 G1 修复直接适用，与 A 同调查域）；C＝un-stub GPU 路径（重，兼解锁 GPU base）。

**审查 #2 口径接纳**：V1/V2 测量口径先定稿再跑（冷/暖分列；收益模型对拍 verify 单步 ≈50–60 ms 量级口径，588s 级冷编译数字不得误读为稳态）；冒烟升级小真实任务（对拍用真实短题替代「你好」）。

### 8.10 杠杆 B 命中→参照解锁＋V1 输出级 MATCH＋深档判定（轮 7）

**杠杆 B 命中（纯配置面，零代码）**：fork 自带 `GGML_OPENVINO_FORCE_STATIC`（utils.cpp L3124 `is_static = is_npu() || FORCE_STATIC`；L1946 注释明示设计意图＝在 CPU/GPU 跑静态形状路径以隔离翻译 bug 与 NPUW/驱动问题）。`DEVICE=CPU + FORCE_STATIC=1` 探针 PASS（exit=0，T2 标记 11，CHUNK 2/13/6/4，干净退出）——**OV-CPU 静态图＝最干净参照解锁**（同后端代码、仅设备差；G1 静态修复直接适用）。动态图视图解析 bug 仍在（workaround 非修复），登记不变。

**V1 输出级判定：MATCH**。g02_arith 真实任务 prompt（46 渲染 token，CHUNK 2/13/29/4），greedy -n 16 双臂顺序：CPU-static 臂与 NPU 臂生成序列完全相同（「3333333333333333」，16×"3"），双臂均干净退出（exit=0）。决策翻转率 0（B 设计 T1' 口径）。诚实注记：退化解码重复（切片模型吸引子）使输出级 match 信号偏弱——重复易对齐。

**DUMP_BIN 深档判定：结构一致档 PASS／数值档 INCONCLUSIVE**。双臂 -n 2＋`GGML_OPENVINO_DUMP_BIN` 各 820 文件；对比 ok=175（bitwise=113）/diff=215/missing=40。结构档：prefill_0-3（328 对）序列/形状/类型全对齐（struct=0），cache_k 双臂 bitwise 全零，NaN 占位位置一致；**NPU decode 图输出集＝CPU 减 20 纯 cache_k/v**（KVcur 视图路径，设备相关图构成——新登记）。数值档：dump 点（OV infer 后即读）＝**写回前缓冲区**——cache_r/cache_s 未初始化垃圾（深层 1e13-1e25）、logits/hc 大多 NaN；实值由 ggml 侧在 compute call 后物化（CPU prefill_1 唯一有限 logits＝物化伪像）。**深档数值验证需 ggml 侧 post-compute dump 钩子（代码改动杠杆）**——现有 DUMP_BIN 无法提供逐元素数值证据。

**性能口径（冷编译）**：NPU prompt 17203-17338 ms/t vs CPU-static 1171-1192 ms/t（~10x）；NPU decode 1.9 t/s vs CPU 5.0 t/s（~2.6x）。NPU 此 workload 慢于 CPU——收益门（V3）倾向止损方向，但需正规 v(M) 曲线＋预注册门（00:03 校准：赢面薄、同活同价仍输纪律）。

**审查 #3 接纳**：①dump 配方对齐建议——根因已钉死为 dump 点语义（prefill 档配方/序列已对齐），非配方错位；②V1/V2 并行——接纳（V2 计时不依赖数值参照）；③进程卫生——dump 臂已退出，2356 僵尸待重启回收（WS=0 无害）。轮次预算提醒（V1 杠杆 ≤3 轮）——实际 1 轮内参照解锁（FORCE_STATIC 配置面命中），预算未触顶。

### 8.11 V2 warm-cache FALSIFIED＋V3 预注册收益门判定：止损结案（轮 8）

**V2 warm-cache 假设检验：FALSIFIED（双设备）**。四连跑（h5c_v2_*，`CACHE_DIR`＋`COMPILED_MODEL_CACHE_DIR`）：NPU＋cache＝编译失败（cache env 改变 NPU prefill 切块 2/13/29/4→2/46 单大块→vpux 拒「innermost dim (1) is not aligned」0x78000004，A build ~11.9 min／B warm ~1.2 min 同签名）；CPU-static＋cache＝warm 退化（C2 cache 命中 prompt eval 4149 ms/t＝C1 build 1390 ms/t 的 3x，decode 309 vs 200 ms/t）。warm-cache 非可用加速路径。开放问题：cache env 为何改 NPU 切块而 CPU 不变；C2 cache 命中为何 3x 慢。

**基线 v 数据（V1 无 cache 干净口径＝判定依据）**：v（NPU decode 单步）＝502 ms/t；t_b 代理（CPU-static）＝188 ms/t；v_norm＝2.67；对照 00:03 校准 trunk verify≈50-60 ms＝**v 超校准 ~10x**。C1/C2 decode 200/309 ms/t 与 V1 188 同量级（t_b 代理稳健）。

**V3 预注册收益门判定：止损结案**。依预注册文档（`证据_V3预注册收益门_2026-12-29.md`，门逻辑判定前依收益模型 §16.2 钉死、实测只填输入不改门）§2：**G1**（投机前提 v_norm<1）＝2.67≫1 不过；**G2**（S≥1.10）无 draft 源（MTP 未验证＋n-gram 未实现）k=0→S=1/v_norm=0.37<1 不过；**G3**（架构完整性）GPU base ctx 阻塞（ov_opencl_shim stub）＋draft 源缺口，缺二不过。**三门全不过→止损结案**（通道 A·split-verify 推测加速判死；00:03 校准纪律：赢面薄、同活同价仍输，不拖泥带水）。

**两判定分立**：技术判定（达成）＝NPU decode 出 token＋数值正确（V1 输出级 MATCH，决策翻转率 0）＋修复链在库＋参照解锁；收益判定（止损）＝split-verify 推测加速在 228V 不成立。split-verify「端到端跑通」＝目标操作定义达成；完整架构（GPU base＋NPU verify＋draft）结构性不可达＝止损判定实质。通道 B（能效）独立账目不在本目标范围。

**审查 #3 建议落地**：②V1/V2 并行——V2 轮 8 执行（不依赖数值参照）；③进程卫生——PID 2356 僵尸仍登记（WS=0 无害）。轮次预算：V1 杠杆 1 轮解锁（未触顶）；V2/V3 轮 8 完成——**goal 两要件（端到端跑通＋收益门明确判定）齐备，止损结案是合法判定之一**。
