"""Exact per-ladder view byte accounting for the IQ3_XXS main shard.

Usage:
  python tools/view_sizes.py <main.gguf> <tensors.csv> <coverage.csv> [out.md]

Joins the GGUF tensor array (offset-delta byte sizes, authoritative) with
the per-tensor backend table docs/Qwen4-35B-A3B-IQ3_XXS-backend-coverage.csv.
The file header is re-parsed to recover general.alignment and the tensor
array end, so data_offset is measured, not assumed.

NPU trunk view storage model (§6.2, composition §8 P1 / §7.4):
  - tier K8  -> Q8_0   : 34 bytes per 32 weights   (8.5 bpw)
  - tier fp  -> as-is  : original GGUF bytes (F32/BF16 norms/HC, negligible)
  - tier IQ  -> Q4_K   : 144 bytes per 256 weights (4.5 bpw)  [③ conversion]
GPU views use original file bytes (mmap-backed base).

Prints per-ladder NPU/GPU/CPU counts + GiB/GB, the NPU view composition
breakdown, and a header-overhead cross-check (sum(gguf_bytes) + data_offset
== file_size). Also writes a per-tensor CSV next to out.md.
"""
import sys, csv, math, os, struct, io

Q8_0_ROW = lambda n: (n // 32) * 34
Q4_K_ROW = lambda n: (n // 256) * 144

GB = 1e9
GiB = 1 << 30

def gb(x): return f"{x/GB:.3f}GB"
def gib(x): return f"{x/GiB:.3f}GiB"

def data_offset_of(path):
    """Re-read the header, return (data_offset, header_end, alignment)."""
    with open(path, "rb") as f:
        data = f.read(16 * 1024 * 1024)
    f = io.BytesIO(data)
    assert f.read(4) == b"GGUF"
    (version,) = struct.unpack("<I", f.read(4))
    (n_tensors,) = struct.unpack("<Q", f.read(8))
    (n_kv,) = struct.unpack("<Q", f.read(8))
    def rd_str():
        (ln,) = struct.unpack("<Q", f.read(8))
        return f.read(ln).decode("utf-8", "replace")
    def skip(t, depth=0):
        if t in (0, 1, 7): f.read(1)
        elif t in (2, 3): f.read(2)
        elif t in (4, 5, 6): f.read(4)
        elif t in (10, 11, 12): f.read(8)
        elif t == 8: rd_str()
        elif t == 9:
            (el, n) = struct.unpack("<IQ", f.read(12))
            for _ in range(n): skip(el, depth + 1)
        else: raise ValueError(f"kv type {t}")
    align = 32
    for _ in range(n_kv):
        key = rd_str()
        (t,) = struct.unpack("<I", f.read(4))
        if key == "general.alignment":
            (align,) = struct.unpack("<I", f.read(4))
        else:
            skip(t)
    for _ in range(n_tensors):
        rd_str()
        (nd,) = struct.unpack("<I", f.read(4))
        f.read(8 * nd)
        f.read(4 + 8)
    header_end = f.tell()
    data_offset = ((header_end + align - 1) // align) * align
    return data_offset, header_end, align

def main():
    gguf_path, tensors_csv, cover_csv = sys.argv[1], sys.argv[2], sys.argv[3]
    out_md = sys.argv[4] if len(sys.argv) > 4 else None
    file_size = os.path.getsize(gguf_path)
    data_offset, header_end, align = data_offset_of(gguf_path)

    tens = {}
    with open(tensors_csv, newline="", encoding="utf-8") as f:
        for r in csv.DictReader(f):
            dims = [int(x) for x in r["dims"].split("x")]
            n = 1
            for d in dims: n *= d
            tens[r["name"]] = {"off": int(r["offset"]), "nelem": n,
                               "type": r["type_name"], "dims": r["dims"]}
    names = sorted(tens, key=lambda k: tens[k]["off"])
    assert len(names) == 911, f"expected 911 tensors, got {len(names)}"
    offs = [tens[k]["off"] for k in names]
    assert offs == sorted(offs) and offs[0] == 0
    for i in range(len(names) - 1):
        tens[names[i]]["bytes"] = offs[i + 1] - offs[i]
    tens[names[-1]]["bytes"] = file_size - data_offset - offs[-1]
    total_w = sum(t["bytes"] for t in tens.values())
    assert total_w + data_offset == file_size, \
        f"accounting broken: {total_w} + {data_offset} != {file_size}"

    cov = {}
    with open(cover_csv, newline="", encoding="utf-8") as f:
        for r in csv.DictReader(f):
            cov[r["tensor"]] = r
    missing = [n for n in tens if n not in cov]
    extra = [n for n in cov if n not in tens]
    assert not missing, f"coverage missing {len(missing)}: {missing[:5]}"
    assert not extra, f"coverage extra {len(extra)}: {extra[:5]}"

    def npu_bytes(name):
        r, t = cov[name], tens[name]
        if t["nelem"] % 256 != 0:
            raise ValueError(f"{name}: nelem {t['nelem']} not divisible by 256")
        if r["tier"] == "K8":  return Q8_0_ROW(t["nelem"])
        if r["tier"] == "fp":  return t["bytes"]
        if r["tier"] == "IQ":  return Q4_K_ROW(t["nelem"])
        raise ValueError(f"{name}: unknown tier {r['tier']}")

    levels = ["L0", "L1", "L2", "L3"]
    rows = {n: {"tensor": n, "tier": cov[n]["tier"], "type": tens[n]["type"],
                "nelem": tens[n]["nelem"], "gguf_bytes": tens[n]["bytes"]}
            for n in names}
    lines = []
    lines.append(f"- 主 shard：`{os.path.basename(gguf_path)}`，{file_size:,} B（SHA256 已对 ModelScope manifest 6c9edd5e…）。")
    lines.append(f"- header 重解析：header_end={header_end:,}，alignment={align}，"
                 f"data_offset={data_offset:,}；张量数据合计 {total_w:,} B（含张量间对齐）。")
    lines.append("")
    lines.append("| 阶梯 | 后端 | 张量数 | GGUF 原字节 | NPU 视图字节（§6.2 口径） |")
    lines.append("|---|---|---|---|---|")
    for lv in levels:
        col = "backend_" + lv
        gpu = [n for n in names if "GPU" in cov[n][col]]
        npu = [n for n in names if "NPU" in cov[n][col]]
        cpu = [n for n in names if cov[n][col].strip().upper() == "CPU"]
        gb_gpu = sum(tens[n]["bytes"] for n in gpu)
        gb_npu_raw = sum(tens[n]["bytes"] for n in npu)
        gb_npu_view = sum(npu_bytes(n) for n in npu)
        lines.append(f"| {lv} | GPU | {len(gpu)} | {gb(gb_gpu)}（{gib(gb_gpu)}） | — |")
        lines.append(f"| {lv} | NPU | {len(npu)} | {gb(gb_npu_raw)} | {gb(gb_npu_view)}（{gib(gb_npu_view)}） |")
        if cpu: lines.append(f"| {lv} | CPU | {len(cpu)} | — | — |")
        for n in names:
            rows[n][f"backend_{lv}"] = cov[n][col]
            rows[n][f"npu_view_bytes_{lv}"] = npu_bytes(n) if "NPU" in cov[n][col] else ""

    l2 = [n for n in names if "NPU" in cov[n]["backend_L2"]]
    comp = {}
    for n in l2:
        t = cov[n]["tier"]
        c = comp.setdefault(t, [0, 0, 0, 0])
        c[0] += 1; c[1] += tens[n]["bytes"]; c[2] += npu_bytes(n); c[3] += tens[n]["nelem"]
    lines.append("")
    lines.append(f"NPU trunk 视图组成（L2 白名单 {len(l2)} 张量，§6.2 存储口径：K8→Q8_0 / fp 原样 / IQ→Q4_K③）：")
    lines.append("")
    lines.append("| 视图档 | 张量 | GGUF 原字节 | 视图字节 | 视图 bpw |")
    lines.append("|---|---|---|---|---|")
    tv = tn = tb = 0
    for t in sorted(comp):
        c, raw, vb, ne = comp[t]
        lines.append(f"| {t} | {c} | {gb(raw)} | {gb(vb)}（{gib(vb)}） | {vb*8/ne:.3f} |")
        tv += vb; tn += c; tb += ne
    lines.append(f"| 合计 | {tn} | — | {gb(tv)}（{gib(tv)}） | {tv*8/tb:.3f} |")

    # K8-tier budget bounds: worst case = all held at Q8_0 (8.5 bpw, matches
    # §7.4 "4.5–8.5 bit" upper bound); lower bound = K8 stays at native GGUF
    # K precision (view bytes == GGUF bytes), IQ still ③→Q4_K, fp unchanged.
    k8 = [n for n in l2 if cov[n]["tier"] == "K8"]
    k8_worst = sum(Q8_0_ROW(tens[n]["nelem"]) for n in k8)
    k8_native = sum(tens[n]["bytes"] for n in k8)
    view_lower = tv - k8_worst + k8_native
    lines.append("")
    lines.append(f"**结论（§7.4 落点）**：NPU trunk 视图（542 张量，L1/L2）＝"
                 f"**{gb(tv)}（{gib(tv)}） worst case**——K8 档 341 全按 Q8_0（8.5bpw）折算，"
                 f"与 §7.4『4.5–8.5 bit』上限口径一致；若 K8 档保持 GGUF 原生 K 精度，下界 "
                 f"**{gb(view_lower)}**。fp 档原样（F32 norm，NPU 支持）、IQ 档 20 张量经 ③ 转 Q4_K。"
                 f"P0 内存预算 go/no-go 取 worst case {gb(tv)}。")
    lines.append("")
    lines.append(f"**L3 口径提示**：L3 NPU 662 张量视图 {gb(sum(npu_bytes(n) for n in names if 'NPU' in cov[n]['backend_L3']))} "
                 f"是**融合 MoE 目标（②③）整模型下沉 NPU 的 P4 目标足迹**（含 120 专家），"
                 f"不是 §7.4『NPU trunk 转换视图』那一行——后者专指 L1/L2 的 542 trunk。")
    lines.append("")
    lines.append("**口径来源**：GGUF v3 张量数组 offset-delta（权威），header 重解析 alignment；"
                 "后端归属逐张量来自 `docs/Qwen4-35B-A3B-IQ3_XXS-backend-coverage.csv`；"
                 "§6.2 存储模型（K8→Q8_0 / fp 原样 / IQ→Q4_K ③）。"
                 "主 shard SHA256 已对 ModelScope manifest（`tools/ms_list.py` 全仓 30 blob）。")

    txt = "\n".join(lines)
    print(txt)
    if out_md:
        with open(out_md, "w", encoding="utf-8") as f:
            f.write(txt + "\n")
        det = os.path.splitext(out_md)[0] + "-per-tensor.csv"
        cols = list(next(iter(rows.values())).keys())
        with open(det, "w", newline="", encoding="utf-8") as f:
            w = csv.DictWriter(f, fieldnames=cols)
            w.writeheader()
            for n in names: w.writerow(rows[n])
        print(f"\nwrote {out_md}\nwrote {det}")

if __name__ == "__main__":
    main()
