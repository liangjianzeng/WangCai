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