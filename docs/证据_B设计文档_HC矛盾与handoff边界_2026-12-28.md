# B 设计文档：HC 矛盾裁决 ＋ handoff 边界（2026-12-28）

> **定位**：H5 路线 B（trunk-only 图构建）设计文档三件套之②③。
> ①闭包审计表已落地（`docs/证据_B闭包审计_2026-12-28.md` ＋ `D:/MyLLM/bench/b_closure_audit.csv`，
> 工具 `tools/static_closure_audit.py` 可复跑）。本档承接②HC 矛盾裁决与③handoff 边界＋数值等价对拍方案。
>
> **纪律**：评审前不动引擎（审查交接单④）。本档只给方案与代价，不改动 `qwen4exp.cpp`。

---

## 1. HC 内在矛盾裁决（审查②）

### 1.1 矛盾的精确表述

| 事实 | 来源 | 数字 |
|---|---|---|
| 542 白名单含 HC 权重 0.337 GiB | 闭包审计 §5 | 占视图 2.109 GiB 的 **16.0%** |
| `DSV4_HC_PRE` unsupported 3600 行 | P2 决策表 §2 第 1 行（新锚 `d8962d37`） | 最大 unsupported 算子族 |
| `DSV4_HC_POST` unsupported 2164 行 | 同上 | 次大 |
| HC 权重 = hc_attn_{norm,up,down_inject}×40 ＋ hc_ffn_{norm,up,down_inject}×40 ＋ output_hc_norm | 白名单 manifest | **241 个张量**（0.337 GiB，占 16.0%） |

**矛盾**：HC 权重驻留 NPU（0.337 GiB），但 HC 算子（`ggml_dsv4_hc_pre_gated`/`ggml_dsv4_hc_post`）在 NPU 无 translator，
P2 实测 5764 行 unsupported。即「权重在 NPU、算子在 CPU/GPU」——权重白占 NPU 显存，算子仍要回 CPU。

### 1.2 两条裁决路径的代价

| 路径 | 动作 | 代价 | 收益 |
|---|---|---|---|
| **a) 收缩白名单** | HC 权重（241 个，0.337 GiB）移出 NPU 视图，HC 算子留 CPU/GPU | 视图 2.109→1.77 GiB；需重跑 `make_trunk_view.py`＋重算 §7.4 预算；HC 算子回 CPU 的 hop 成本入切换模型 | 白名单与 NPU 可执行面**一致**，消除「权重在 NPU 而算子不在」的伪驻留 |
| **b) 回 translator 老路** | 给 `DSV4_HC_PRE`/`DSV4_HC_POST` 写 OpenVINO translator | 引擎改动（`ggml-openvino.cpp` 自定义算子注册＋NPUW lowering）；HC 是 4 层内最大算子族，translator 工作量高；P2 已证 HC 是 L0 主因 | HC 算子真在 NPU 跑，0.337 GiB 权重驻留有意义 |

### 1.3 裁决建议（待人类门拍板）

**建议 a（收缩白名单）先行，b 作为后续优化**。理由：

1. **a 与 B 路线自洽**：B 的语义是「NPU verify 只跑 542 视图对应的 op」。HC 算子若不能在 NPU 跑，
   则 HC 权重留在 NPU 视图里就是**伪驻留**——verify 上下文的图里 HC 算子要么跳过（trunk-only 语义）、
   要么回 CPU，两种情况都不需要 HC 权重在 NPU。
2. **a 的代价可量化且小**：视图缩 0.337 GiB，`make_trunk_view.py` 重跑一次（分钟级），§7.4 预算表重算（已有工具）。
3. **b 的收益依赖 OV 版本**：P2 决策表 §3 已把「GDN/HC/QSA 任一不过 → L0」钉死，HC translator 属引擎行为改动，
   按纪律待人类门；且 translator 写完仍需 P2 复跑验证，周期长。
4. **a 不阻塞 B 落地**：B 的 trunk-only 图构建在 HC 权重移出后，`build_hc_mix`/`build_hc_combine` 的 HC 权重引用
   变为「视图缺失」，恰好落入既有的 trunk-only NULL 分支模式（与 ssm/ple/moe 同构），改动面小。

**若拍板 a**，连带动作：
- `tools/make_trunk_view.py` 白名单剔除 241 个 HC 张量（hc_attn_*/hc_ffn_*/output_hc_norm）→ 重跑视图；
- `docs/证据_7.4预算表骨架_2026-12-27.md` 重算 worst-case（2.109→1.77 GiB）；
- `qwen4exp.cpp` 的 `build_hc_mix`/`build_hc_combine` 加 HC 权重 NULL 分支（与第 6-8 处改动同构）。

**若拍板 b**，则 B 的 HC 部分维持现状（HC 权重驻留 NPU），但需先完成 translator 才能过 P2。

---

## 2. handoff 边界定义＋数值等价对拍方案（审查③）

### 2.1 审查③指出的语义缺口

> 「跳过 op 与『吃 hidden state』数值不等价，handoff 边界是 B 设计文档核心，目前缺失。」

当前 trunk-only 语义（自定临时近似，非 §6.2 明文、非用户拍板）：
- GDN：beta=1/gate=1（跳过 sigmoid/softplus 子图）
- conv：直通（跳过 ssm_conv）
- K/V=0（full-attn 层）
- MoE：只走 shared expert
- PLE：恒等（residual 直通）

这些近似**都不是数值等价**，而是「让图能构建完成」的最小语义。审查③要求：
handoff 边界（GPU base ↔ NPU verify 的状态交接点）必须定义清楚，且给出数值等价对拍方案。

### 2.2 handoff 边界定义

双上下文的数据流（§6.2/§6.3）：

```
GPU base 上下文（原始 IQ3_XXS 全量 912 张量，Vulkan）
  ├─ 完整前向：tok_embd → PLE → [40 层：hc_mix → attn → hc_combine → ffn → hc_combine] → head_mix → output
  └─ 产出：每层的 hidden state（res_hc [n_embd, hc, T]）＋ 最终 logits

NPU verify 上下文（542 张量 trunk 视图，OV NPU）
  ├─ trunk-only 图：只构建 542 视图对应的 op
  └─ 产出：verify 用的中间状态（供 GPU base 校验/纠偏）
```

**handoff 边界＝GPU base 与 NPU verify 共享的状态张量**。候选边界点（按层）：

| 边界点 | 状态 | 交接方式 | 数值等价性 |
|---|---|---|---|
| **B0 输入** | `tok_embd`（embedding） | GPU base 算好 embedding，NPU verify 读同一份 | 等价（同一张量） |
| **B1 每层 residual** | `res_hc [n_embd, hc, T]` | GPU base 每层产出后写入共享缓冲，NPU verify 读 | **不等价**（trunk-only 的 res_hc 是近似） |
| **B2 每层 attn/ffn 输出** | `cur [n_embd, T]` | 同上 | **不等价** |
| **B3 最终 logits** | `logits [n_vocab]` | GPU base 产出，NPU verify 校验 | 等价（同一张量） |

**关键结论**：handoff 边界只有 **B0（输入）与 B3（logits）是数值等价**的；B1/B2 的中间状态在 trunk-only
语义下是近似，不能直接对拍。因此：

- **对拍方案必须锚定在 B0/B3**：GPU base 完整前向的 logits 与 NPU verify（若走完整图）的 logits 对拍；
- **B1/B2 的对拍需要「完整图 vs trunk-only 图」的同上下文对比**——即同一份 542 视图，分别用
  「trunk-only 图」与「完整图（补全缺失张量）」各跑一次，对比每层 hidden state 的差异。
  这正是 H5-A 三连探针（standalone/h5a/h5b）已经在做的事的延伸。

### 2.3 数值等价对拍方案（三档）

| 档 | 对拍对象 | 判据 | 成本 |
|---|---|---|---|
| **T1 logits 级** | GPU base 完整前向 logits vs NPU verify trunk-only 前向 logits | top-1 一致 ＋ KL ≤ 阈值 | 低（一次前向） |
| **T2 层 hidden 级** | 542 视图：trunk-only 图 vs 完整图（补全 369 张量）每层 res_hc | 每层 max abs diff ≤ 阈值 | 中（需补全视图，H5-A 已具备工具） |
| **T3 算子级** | 单算子（如 ggml_dsv4_hc_pre_gated）NPU vs CPU 输出 | max abs diff ≤ 阈值 | 高（需逐算子探针，P2 的 b3_probes 已具备框架） |

**建议**：B 落地后先跑 **T1**（logits 级，判 trunk-only 语义是否可用），再按需跑 T2/T3。
~~T1 的阈值建议沿用 §6.2 保真度门口径（Mean≤0.010／99%≤0.15／Same top p≥97%）。~~
**勘误（12-28 深夜⑰，§3.5）**：§6.2 口径与结构近似误差错配，T1 判据改为 **T1' 决策翻转率 f**
（阈值由收益模型反推＋人类门拍板），原 logits KL/top-1 一致降级为诊断量。

### 2.4 trunk-only 语义的「近似程度」量化（T2 的前置）

当前 5 项近似的数值影响（待 T2 实测，此处给理论边界）：

| 近似 | 理论影响 | 是否可消除 |
|---|---|---|
| GDN beta=1/gate=1 | beta 实际 ∈ (0,1)，gate=softplus(alpha+dt)*a；设 1 会高估 state 更新 | 可（补 ssm_beta_alpha/ssm_dt/ssm_a 到视图） |
| conv 直通 | 跳过 (ssm_d_conv-1) 历史卷积，首 token 影响最大 | 可（补 ssm_conv1d） |
| K/V=0 | full-attn 层 K/V 缺失，attention 输出退化 | 可（补 attn_k/attn_v） |
| MoE 只走 shared | 路由专家（n_expert_used 个）缺失，输出偏小 | 可（补 ffn_*_exps，但体积大） |
| PLE 恒等 | blk.1 的 n-gram embedding 缺失 | 可（补 ple_*，体积小） |

**关键**：这 5 项里，**MoE 专家（ffn_*_exps）体积最大**（40 层 × 3 个张量 × ~100 MB 级），补全后视图会显著增大，
与「NPU 只持 trunk」的语义冲突最大。其余 4 项补全代价小。

---

## 3. 与审查交接单的对齐

| 审查建议动作 | 本档落点 |
|---|---|
| ①静态闭包审计脚本（零烧机） | ✅ 已落地（`tools/static_closure_audit.py` ＋ 证据档） |
| ②HC 矛盾裁决（连带重审白名单与 2.11 GiB 预算） | ✅ 本档 §1（两条路径＋代价＋建议 a 先行） |
| ③handoff 边界定义＋数值等价对拍方案 | ✅ 本档 §2（B0-B3 边界＋T1/T2/T3 三档对拍） |
| ④HC/QSA 处置与 B 评审合并为一个人类门 | ⏳ 待用户拍板（§1.3 建议 a；QSA 处置见下） |
| ⑤修复止损预算 1-2 轮，评审前不动引擎 | ✅ 遵守（本档零引擎改动） |

### QSA 处置（与 HC 合并人类门）

QSA indexer（index_q/k_proj/norm，11 个 full-attn 层）在 542 视图缺失。当前 `build_layer_attn` 的
`qsa` 回退分支（`index_k_proj != nullptr && index_q_proj != nullptr` 才走 QSA，否则 dense）已提供保护。
但 `index_q_norm`/`index_k_norm` 未查（闭包审计 §6 指出）。

**建议**：QSA 回退分支补查 norm（与 HC 同构的小改动），QSA 权重维持 GPU-only（不补进视图）。
理由：QSA 是 sparse attention 的索引器，verify 上下文走 dense attention 即可（数值上 dense 是 QSA 的上界近似）。

---

## 3.5 verify 决策语义补节（12-28 深夜⑰，审查会话 19:29 发现②的闭环）

> **问题**：§2.3 建议 T1 阈值「沿用 §6.2 保真度门口径（Mean≤0.010／99%≤0.15／Same top p≥97%）」——
> 这是**错配**。§6.2 门测的是**权重转换误差**（Q4Kconv：同图不同权重，无偏小扰动，97% top-p 合理）；
> T1 测的是**结构近似误差**（§2.4 的 5 项：同权重不同图，系统性偏差——MoE 只走 shared 使 logits
> 系统性偏小、K/V=0 使 full-attn 层输出退化、GDN beta=1 高估 state 更新）。结构性偏差下
> 「top-1 一致率 ≥97%」不可期望，照抄口径会把可用的 verify 误判为不可用。
> 本节钉死 verify 输出到底参与什么决策、用什么指标、容许多大翻转——**阈值数字本身仍待人类门**。

### 3.5.1 verify 输出参与的决策（语义钉死）

trunk-only verify 上下文的 logits **只用于相对比较，不用于绝对采样**：

| 决策 | 输入 | trunk 近似的影响路径 |
|---|---|---|
| **accept/reject**（draft token 校验） | GPU base draft 出的候选 token 概率 vs NPU verify 同 token 概率的**相对序** | 系统性 logits 偏移若对全词表近似均匀，相对序大体保持；专家缺失造成的局部分布形变是翻转主源 |
| **纠偏方向**（B3 边界） | GPU base logits 与 NPU verify logits 的差 | 同上，只取方向/幅度信号，不直接采样 verify logits |

**排除项**：trunk logits 永不进入最终 token 采样（最终采样只在 GPU base full 前向）；verify 输出
只回答「这个 draft 行不行」，不回答「下一个词是什么」。

### 3.5.2 正确指标＝决策翻转率（非 top-1 一致率）

- **T1'（替代 T1 判据）**：固定同一批 draft token，比较「GPU full 前向的 accept 判定」与
  「trunk verify 前向的 accept 判定」→ **翻转率 f**（误拒 + 误收 / 总判定数）。
- **T1 旧判据（logits KL / top-1 一致）降级为诊断量**：KL 大只说明偏差大，不直接决定可用性；
  真正进入收益的是 f。

### 3.5.3 翻转率容许上限＝从收益模型反推（H2 联动）

speculative 链每步净收益 ≈ `E[accept_tokens] × T_decode − T_verify`，其中翻转的代价：

- **误拒**：损失一次本可接受的 draft（收益损失 ≈ 1 token 的 decode 时间）；
- **误收**：放行一个 full 前向会拒绝的 token（GPU full verify 一轮纠正，损失 ≈ 一次 verify 轮）。

设翻转率 f（两型合计），verify 开销比 r＝T_verify/T_decode：**收益归零的临界翻转率
f_crit ≈ E[accept]/(E[accept]+1) − r·(回退轮占比修正)**——精确式在 H2 收益模型里展开，
本档只钉方法：**先实测 f 的分布（不设阈值先观测），再用收益模型反推容许上限，最后人类门拍板**。
预注册门槛照抄 §6.2 的做法就此废止。

### 3.5.4 实验序（与 3.5.3 衔接）

1. **近似度分档先行**：§2.4 的 5 项近似中 conv1d/beta/alpha/dt/PLE 补全代价小（先补），
   MoE 专家体积大（维持 shared-only）。**预期**：补全后 f 显著下降；若 shared-only 下 f 实测
   仍低于反推上限，则 MoE 不补成立。
2. **T1' 实测**：npu 通路打通后（当前 npu12 编译中），固定 prompt 集 × draft 采样，记录
   逐 token accept 判定双臂对照 → f 分布。
3. **人类门**：f 实测分布 + 收益反推上限 → 拍板容许值，回填 §2.3 表（替换「沿用 §6.2」行）。

**账目注记**：本节为语义框架补节，不产生新引擎改动；T1' 实测依赖作业 1（NPU verify 全链）达成。

---

## 4. 下一步（待人类门拍板后）

1. **若拍板 HC 路径 a**：重跑 `make_trunk_view.py`（剔除 241 HC 张量）→ 重算 §7.4 预算 → `build_hc_mix`/`build_hc_combine` 加 NULL 分支。
2. **B 引擎改动**：按闭包审计 §6 的 249 个无保护缺失，逐个加 trunk-only NULL 分支（与第 6-8 处改动同构）。
3. **T1 对拍**：B 落地后跑 logits 级对拍，判 trunk-only 语义可用性。
4. **落账**：证据档 §9、台账、CHANGELOG、记忆。