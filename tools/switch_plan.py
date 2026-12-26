"""Per-block device-switch plan (P3 measured comparison baseline, S8 table row 3).

Derives, per transformer block, how tensors split across NPU/GPU/CPU for L1/L2/L3
from the pinned backend-coverage CSV, and counts execution-order device transitions
(= hop boundaries). These are PLANNING numbers: the measured per-block switch cost
is a P3 on-target measurement (S4.5/S8) - this table is what that measurement
compares against, it is not evidence of cost itself.

Usage: python tools/switch_plan.py <coverage.csv> <out.md>
"""
import sys, csv
from collections import OrderedDict

def main():
    cov, out = sys.argv[1], sys.argv[2]
    blocks = OrderedDict()
    with open(cov, encoding="utf-8-sig") as f:
        for r in csv.DictReader(f):
            blk = r["blk"]
            b = blocks.setdefault(blk, [])
            b.append(r)
    lines = ["# 逐 block 切换规划表（2026-12-26 施工，P3 实测对拍基线）", "",
             "口径：覆盖 CSV 的 backend_L1/L2/L3 列；transitions = 张量执行顺序（idx）上的设备相邻变化次数。",
             "数字是**规划值**，hop 成本实测在 P3（§4.5/§8 表三第三行），本表是其对拍基线，非成本证据。", "",
             "| blk | 张量数 | L1 NPU/GPU/CPU | L1 hops | L2 NPU/GPU/CPU | L2 hops | L3 NPU/GPU/CPU | L3 hops |",
             "|---|---|---|---|---|---|---|---|"]
    tot = {lv: {"t": 0, "h": 0} for lv in ("L1", "L2", "L3")}
    for blk, rows in blocks.items():
        cells = []
        for lv in ("L1", "L2", "L3"):
            seq = [r[f"backend_{lv}"].strip().upper() for r in sorted(rows, key=lambda x: int(x["idx"]))]
            n = {"NPU": 0, "GPU": 0, "CPU": 0}
            for s in seq:
                if "NPU" in s: n["NPU"] += 1
                elif "GPU" in s: n["GPU"] += 1
                else: n["CPU"] += 1
            hops = sum(1 for a, b in zip(seq, seq[1:]) if a != b)
            cells.append(f'{n["NPU"]}/{n["GPU"]}/{n["CPU"]} | {hops}')
            if blk != "40":  # MTP block excluded from trunk totals (observed separately)
                tot[lv]["t"] += len(rows); tot[lv]["h"] += hops
        lines.append(f"| {blk} | {len(rows)} | " + " | ".join(cells) + " |")
    lines.append("")
    lines.append(f"合计（不含 blk.40 MTP，共 30 张量单列观察）：L1 {tot['L1']['t']} 张量/{tot['L1']['h']} hops；"
                 f"L2 {tot['L2']['t']}/{tot['L2']['h']}；L3 {tot['L3']['t']}/{tot['L3']['h']}。")
    lines.append("")
    lines.append("判读规则（预注册）：P3 实测逐 block 切换成本 × 本表 hops ＝ hop 预算实耗；超 §4.5 预算即触发")
    lines.append("既有 Stop（整条 NPU verify 关闭），与表三第三行口径一致。blk.40（MTP）单列观察，不入主干 hop 合计。")
    with open(out, "w", encoding="utf-8", newline="\n") as f:
        f.write("\n".join(lines) + "\n")
    print(out)

if __name__ == "__main__":
    main()
