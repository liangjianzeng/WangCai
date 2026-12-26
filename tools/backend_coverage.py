# -*- coding: utf-8 -*-
"""
backend_coverage.py — Qwen4-35B-A3B GSQ-RCO IQ3_XXS 主 shard 逐张量后端覆盖表生成器。

输入：仓库自带 tensor-allocation/*.rco-allocation.txt（逐张量全枚举，可复现）。
输出：docs/Qwen4-35B-A3B-IQ3_XXS-backend-coverage.csv（911 行）+ 汇总（stdout）。

分类规则锚定方案文档：
  §2.1.2 兑现阶梯  L0 GPU-only 地板 → L1 GPU base+NPU verify 干 →
                   L2 NPU trunk base+GPU experts → L3 NPU trunk+融合 MoE（预期最优组合）
  §5.2   逐张量准入表（BF16 留 GPU/CPU；IQ 档不支持则留 GPU/CPU，不静默降级）
  §5.3   三档归类（fp / K-quant+8-bit / IQ block-quant）与张量族→算子映射、自研四项
  §6     实现形态（6.2 NPU 干转换视图、专家留 GPU；6.3 split-verify、sampler=CPU）
  §7.3   n-gram/PLE 大表在 NVMe，主 shard 之外

L1 列语义：L2=NPU 的族在 L1 记为 "GPU+NPU(verify)"——base 在 GPU、NPU verify
上下文持 trunk 转换视图（§6.2）；最终以 P2 白名单为准。
L3 列语义：预期最优组合（§2.1.2 L3），成立前提记在 l3_condition 列（自研①②③④/独立门）。

用法：
  python tools/backend_coverage.py [--manifest <rco-allocation.txt>] [--csv <out.csv>]
"""
import argparse
import collections
import csv
import re
import sys

TIER = {"BF16": "fp", "F32": "fp",
        "Q4_K": "K8", "Q5_K": "K8", "Q6_K": "K8", "Q8_0": "K8",
        "IQ1_M": "IQ", "IQ2_S": "IQ", "IQ2_XS": "IQ", "IQ2_XXS": "IQ",
        "IQ3_S": "IQ", "IQ3_XXS": "IQ", "IQ4_XS": "IQ"}

# 自研四项（§5.3 结论）
GAP = {
    1: "① 4-bit 图编译（u4 UnrollPermuteDMA 失败；OV 原生 u4 dequant 过而引擎图不过）",
    2: "② 融合 MoE top-8 挂 NPU（MOECompressed/MOE_NPU；>8 平面和被拒边界 ggml-openvino.cpp:1436）",
    3: "③ IQ→Q4_0/Q4_K trunk 转换器（OV NPU 无 IQ 提取内核）",
    4: "④ SSM/indexer 动态形状在 NPU 的可用性（state_size=128 / conv / top-k 动态行）",
}

def family_of(name):
    """返回 (family_key, component)。顺序敏感：先块级 MTP 覆盖，再族匹配。"""
    if name == "token_embd.weight":
        return "token_embd", "词嵌入"
    if name == "output.weight":
        return "lm_head", "LM head（vocab 投影）"
    if name.startswith("output_hc"):
        return "output_hc", "输出头 hyper-connection"
    if re.match(r"blk\.40\.", name):
        if ".nextn." in name:
            return "mtp_head", "MTP head（nextn）"
        return "mtp_block", "MTP 块 blk.40"
    if ".indexer." in name:
        return "qsa_indexer", "QSA indexer"
    if ".ssm_out." in name:
        return "ssm_out", "SSM/GDN 输出投影"
    if ".ssm_" in name:
        return "ssm_core", "GDN/SSM 递归核（conv/state/gate）"
    if ".ple_" in name:
        return "ple", "PLE 投影（主 shard 部分）"
    if re.search(r"\.ffn_(gate|up|down)_exps\.", name):
        return "moe_experts", "routed experts（MUL_MAT_ID）"
    if ".ffn_gate_inp_shexp." in name:
        return "shexp_gate", "shared expert sigmoid 门"
    if ".ffn_gate_inp." in name:
        return "router_gate", "专家路由门（top-8 选择）"
    if re.search(r"\.ffn_(gate|up|down)_shexp\.", name):
        return "shared_expert", "shared expert"
    if ".hc_" in name:
        return "hyperconn", "hyper-connection（多流残差+低秩）"
    if ".attn_qkv_gate." in name:
        return "attn_qkv_gate", "GDN 融合 QKV+gate"
    if ".attn_output." in name:
        return "attn_output", "全注意力 O 投影"
    if ".attn_q_norm." in name or ".attn_k_norm." in name:
        return "attn_norm", "注意力 Q/K norm"
    if ".attn_q." in name:
        return "attn_q", "全注意力 Q 投影"
    if ".attn_k." in name:
        return "attn_k", "全注意力 K 投影"
    if ".attn_v." in name:
        return "attn_v", "全注意力 V 投影"
    return "other", "未归类"

# 族规则：(L2 backend, L3 backend, l3_condition, base note, 是否依赖自研项)
# backend ∈ {GPU, NPU}；L0 恒 GPU；L1 由 L2 派生（NPU→"GPU+NPU(verify)"）。
RULES = {
    "token_embd": ("GPU", "GPU", "",
                   "BF16 默认不上 NPU（§5.2）；lookup 低成本留 GPU；n-gram 大表另 shard（§7.3）", ()),
    "lm_head": ("NPU", "NPU", "",
                "K-quant 档广泛支持；logits→sampler 在 CPU（§6.3）", ()),
    "output_hc": ("SPLIT", "SPLIT", "",
                  "BF16 分量留 GPU（§5.2）；F32 norm 分量可上 NPU——按 dtype 逐张量拆", ()),
    "mtp_block": ("GPU", "GPU", "§5.1 MTP 独立前置门；P4 接受率+成本通过才开启；开启后 NPU draft 候选",
                  "blk.40=MTP/nextn 块（§5.1 独立门）；draft 上下文默认随 GPU base", ()),
    "mtp_head": ("GPU", "GPU", "§5.1 MTP 独立前置门；P4 接受率+成本通过才开启；开启后 NPU draft 候选",
                 "nextn head（eh_proj/hc_head/norms）；draft 专属，独立门（§5.1）", ()),
    "qsa_indexer": ("GPU", "GPU", "④ 动态形状攻关候选；当前留 GPU",
                    "QSA indexer：top-k/动态行在 NPU 是痛点（§5.3）；q/k_proj 为 BF16；indexer 倾向留 GPU", (4,)),
    "ssm_out": ("NPU", "NPU", "",
                "SSM 输出投影（K-quant 档为主）；NPU 8-bit 无障碍（§5.3）", ()),
    "ssm_core": ("GPU", "GPU", "④ 动态形状攻关候选；当前留 GPU",
                 "GDN 递归核：recurrent state_size=128 / conv 动态形状是 NPU 痛点（§5.3）；SSM_CONV/GATED_DELTA_NET 已注册≠NPU 可用", (4,)),
    "ple": ("GPU", "GPU", "",
            "PLE 主成本＝NVMe n-gram 表查找（GET_ROWS，§7.3）；conv1d 动态形状；主 shard 投影小，GPU 足够", ()),
    "moe_experts": ("GPU", "NPU", "② 融合 MoE + ③ IQ→Q4 视图；不通过退回 L2（GPU batched GEMM）",
                    "MUL_MAT_ID 已注册但 >8 平面和被拒（ggml-openvino.cpp:1436）、MUL_MAT_ID 拒绝（:1607）；top-8 恰在边界；L2=GPU 专家腿 batched GEMM（§6.3），L3=NPU 融合 MoE（MOECompressed）", (2, 3)),
    "router_gate": ("NPU", "NPU", "",
                    "fp 档 router GEMV；top-8 选择经 ARGSORT 表达（无专用 TOP_K op）；索引派发 hop 成本 P2/P3 实测", ()),
    "shexp_gate": ("NPU", "NPU", "",
                   "fp 档 elementwise（sigmoid 门）", ()),
    "shared_expert": ("NPU", "NPU", "",
                      "shared expert 为稠密干路（§5.3 K-quant 档例）；NPU 8-bit 无障碍", ()),
    "hyperconn": ("NPU", "NPU", "",
                  "hc 多流残差图级已覆盖（§5.3）；>8 平面和 ADD 被拒边界（ggml-openvino.cpp:1436），4 流形状 P2 实测", ()),
    "attn_qkv_gate": ("NPU", "NPU", "",
                      "融合 QKV+gate 图级用现有原语表达（qwen4exp.cpp，§5.3）；NPU 融合形状 P2 实测", ()),
    "attn_output": ("NPU", "NPU", "",
                    "全注意力 O 投影，干路稠密", ()),
    "attn_norm": ("NPU", "NPU", "",
                  "fp 档 RMS_NORM 已注册；任何后端支持", ()),
    "attn_q": ("NPU", "NPU", "",
               "全注意力 Q 投影，干路稠密", ()),
    "attn_k": ("GPU", "GPU", "F32 转换上 NPU 候选（成本收益实测）；当前 BF16 留 GPU",
               "BF16 默认不上 NPU（§5.2）；K/V 保 BF16 是常见做法", ()),
    "attn_v": ("GPU", "GPU", "F32 转换上 NPU 候选（成本收益实测）；当前 BF16 留 GPU",
               "BF16 默认不上 NPU（§5.2）；K/V 保 BF16 是常见做法", ()),
    "other": ("GPU", "GPU", "", "未归类，保守留 GPU", ()),
}

def dtype_note(dtype, fam, name):
    extra = []
    if dtype == "IQ4_XS":
        extra.append("IQ4_XS：OV NPU 无 IQ 提取→③ Q4_0/Q4_K 视图（OV 原生 dequant 路径，避开①引擎 u4）")
    elif TIER.get(dtype) == "IQ":
        extra.append("IQ 档：L3 需③ IQ→Q4_0/Q4_K 视图")
    return "；".join(extra)

def classify(name, dtype):
    fam, comp = family_of(name)
    l2, l3, cond, note, gaps = RULES[fam]
    if l2 == "SPLIT":  # output_hc：按 dtype 拆
        if dtype == "F32":
            l2 = l3 = "NPU"; note = "F32 norm 分量可上 NPU（fp 档）"
        else:
            l2 = l3 = "GPU"; note = "BF16 分量留 GPU（§5.2：NPU 默认不支持 BF16）"
    backend_l0 = "GPU"
    backend_l1 = "GPU+NPU(verify)" if l2 == "NPU" else "GPU"
    dn = dtype_note(dtype, fam, name)
    notes = "；".join(x for x in (note, dn) if x)
    blk = re.match(r"blk\.(\d+)\.", name)
    return {
        "family": fam, "component": comp, "tier": TIER.get(dtype, "?"),
        "backend_L0": backend_l0, "backend_L1": backend_l1,
        "backend_L2": l2, "backend_L3": l3,
        "l3_condition": cond, "notes": notes, "gaps": gaps,
    }

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--manifest", default=r"E:\DTXY\WangCai\tmp\rco-IQ3_XXS.allocation.txt")
    ap.add_argument("--csv", default=r"E:\DTXY\WangCai\docs\Qwen4-35B-A3B-IQ3_XXS-backend-coverage.csv")
    args = ap.parse_args()

    rows = []
    with open(args.manifest, encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            name, dtype = line.split(": ", 1)
            r = classify(name, dtype)
            r.update(idx=len(rows) + 1, tensor=name, dtype=dtype,
                     blk=(re.match(r"blk\.(\d+)\.", name).group(1)
                          if re.match(r"blk\.(\d+)\.", name) else "-"))
            rows.append(r)

    # ---- 自检：与清单头部口径一致 ----
    assert len(rows) == 911, f"tensor count {len(rows)} != 911"
    hist = collections.Counter(r["dtype"] for r in rows)
    expect = {"BF16": 78, "F32": 335, "IQ1_M": 2, "IQ2_S": 22, "IQ2_XS": 9,
              "IQ2_XXS": 11, "IQ3_S": 66, "IQ3_XXS": 10, "IQ4_XS": 20,
              "Q4_K": 31, "Q5_K": 37, "Q6_K": 10, "Q8_0": 280}
    assert dict(hist) == expect, f"dtype histogram mismatch: {dict(hist)}"
    assert sum(1 for r in rows if r["blk"] == "40") == 30, "blk.40 != 30 tensors"

    # ---- 写 CSV（utf-8-sig，Excel 友好）----
    cols = ["idx", "tensor", "blk", "family", "component", "dtype", "tier",
            "backend_L0", "backend_L1", "backend_L2", "backend_L3",
            "l3_condition", "notes"]
    with open(args.csv, "w", newline="", encoding="utf-8-sig") as f:
        w = csv.DictWriter(f, fieldnames=cols, extrasaction="ignore")
        w.writeheader()
        for r in rows:
            w.writerow(r)
    print(f"[ok] wrote {args.csv} ({len(rows)} rows)")

    # ---- 汇总 ----
    def count(level):
        c = collections.Counter(r[level] for r in rows)
        return dict(c)

    print("\n=== 后端计数（按阶梯）===")
    for lv in ("backend_L0", "backend_L1", "backend_L2", "backend_L3"):
        print(lv, count(lv))

    print("\n=== 族 × 档 × L2/L3 ===")
    fam_stat = collections.defaultdict(lambda: collections.Counter())
    for r in rows:
        s = fam_stat[r["family"]]
        s["n"] += 1
        s["tier_" + r["tier"]] += 1
        s[r["backend_L2"]] += 1
        s["L3_" + r["backend_L3"]] += 1
    print(f"{'family':16s} {'n':>4s}  {'fp':>4s} {'K8':>4s} {'IQ':>4s}  "
          f"{'L2:NPU':>7s} {'L2:GPU':>7s}  {'L3:NPU':>7s} {'L3:GPU':>7s}")
    for fam in sorted(fam_stat, key=lambda k: -fam_stat[k]["n"]):
        s = fam_stat[fam]
        print(f"{fam:16s} {s['n']:4d}  {s['tier_fp']:4d} {s['tier_K8']:4d} "
              f"{s['tier_IQ']:4d}  {s['NPU']:7d} {s['GPU']:7d}  "
              f"{s['L3_NPU']:7d} {s['L3_GPU']:7d}")

    print("\n=== 档 × L3 ===")
    tier_l3 = collections.defaultdict(collections.Counter)
    for r in rows:
        tier_l3[r["tier"]][r["backend_L3"]] += 1
    for t in ("fp", "K8", "IQ"):
        print(t, dict(tier_l3[t]))

    print("\n=== 自研项波及张量数 ===")
    for i in (1, 2, 3, 4):
        n = sum(1 for r in rows if i in r["gaps"])
        if i == 3:
            n_iq4 = sum(1 for r in rows if r["dtype"] == "IQ4_XS")
            print(f"③ {GAP[3][:36]}... 直接波及(moe_experts gaps)={n}；另 IQ4_XS trunk={n_iq4} 需③视图")
        elif i == 1:
            print(f"① {GAP[1][:36]}... 直接波及={n}（③ 视图走 OV 原生 dequant 时①仅为回退风险）")
        else:
            print(f"{'①②③④'[i-1]} {GAP[i][:36]}... 波及={n}")
    iq4 = sum(1 for r in rows if r["dtype"] == "IQ4_XS")
    print(f"IQ4_XS（trunk 4-bit，需③视图）: {iq4}")
    iq_all = sum(1 for r in rows if r["tier"] == "IQ")
    print(f"IQ 档合计: {iq_all}")

    print("\n=== Markdown 摘要（族×后端，L2/L3）===")
    print("| 张量族 | 张量数 | 档 | L2 后端 | L3 后端（目标） | 条件/门 |")
    print("|---|---|---|---|---|---|")
    order = ["token_embd", "lm_head", "output_hc", "attn_qkv_gate", "attn_q",
             "attn_k", "attn_v", "attn_output", "attn_norm", "qsa_indexer",
             "ssm_core", "ssm_out", "router_gate", "shexp_gate", "shared_expert",
             "moe_experts", "hyperconn", "ple", "mtp_block", "mtp_head"]
    for fam in order:
        s = fam_stat.get(fam)
        if not s:
            continue
        tiers = "/".join(f"{t}:{s['tier_'+t]}" for t in ("fp", "K8", "IQ") if s["tier_" + t])
        l2s = "+".join(f"{k}×{v}" for k, v in sorted(s.items()) if k in ("NPU", "GPU"))
        l3s = "+".join(f"{k.replace('L3_','')}×{v}" for k, v in sorted(s.items()) if k.startswith("L3_"))
        cond = RULES[fam][2] or "—"
        print(f"| {fam} | {s['n']} | {tiers} | {l2s} | {l3s} | {cond} |")

if __name__ == "__main__":
    sys.exit(main())