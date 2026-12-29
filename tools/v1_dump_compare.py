#!/usr/bin/env python3
"""v1_dump_compare.py -- element-wise comparison of two GGML_OPENVINO_DUMP_BIN dirs.

Compares NPU-arm vs CPU-arm graph output dumps (.bin raw bytes + .txt sidecar
with shape/type) produced by GGML_OPENVINO_DUMP_BIN=<dir> (utils.cpp
dump_ov_outputs_raw). Files pair by <tag>_<seq>_<name> prefix; the seq
counter is per-name and per-run, so pairing assumes both arms executed the
same call sequence (same recipe => same structure).

Usage:
    python v1_dump_compare.py <dir_a> <dir_b> [--tol ATOL] [--rtol RTOL]

Reports per pair: shape/type match, max abs diff, max rel diff, mismatched
element count. Exit code 0 = all pairs within tolerance, 1 = any mismatch or
structural difference, 2 = usage/error.
"""
import os
import re
import sys

try:
    import numpy as np
except ImportError:
    print("numpy required (pip install numpy)", file=sys.stderr)
    sys.exit(2)

# sidecar type name (OV element_type.get_type_name(), short form) -> numpy dtype
TYPE_MAP = {
    "f32": np.float32,
    "f16": np.float16,
    "f64": np.float64,
    "bf16": None,  # handled manually below
    "i64": np.int64,
    "i32": np.int32,
    "i16": np.int16,
    "i8": np.int8,
    "u64": np.uint64,
    "u32": np.uint32,
    "u16": np.uint16,
    "u8": np.uint8,
    "boolean": np.bool_,
}

PAIR_RE = re.compile(r"^(?P<tag>.+)_(?P<seq>\d+)_(?P<name>.+)\.txt$")


def load_sidecar(path):
    with open(path, "r", encoding="utf-8", errors="replace") as f:
        meta = f.read()
    m = re.search(r"shape=\[([^\]]*)\]", meta)
    shape = tuple(int(x) for x in m.group(1).split(",")) if m and m.group(1).strip() else ()
    t = re.search(r"type=(\S+)", meta)
    return shape, (t.group(1) if t else "?")


def load_bin(bin_path, shape, type_name):
    raw = np.fromfile(bin_path, dtype=np.uint8)
    if type_name == "bf16":
        # bf16: reinterpret as uint16 then widen to float32 (top 16 bits)
        if raw.size % 2 != 0:
            return None
        u16 = raw.view(np.uint16)
        return (u16.astype(np.uint32) << 16).view(np.float32)
    dt = TYPE_MAP.get(type_name)
    if dt is None:
        return None
    itemsize = np.dtype(dt).itemsize
    if raw.size % itemsize != 0:
        return None
    arr = raw.view(dt)
    if shape:
        n = int(np.prod(shape)) if shape else arr.size
        if arr.size >= n:
            arr = arr[:n]
    return arr.reshape(shape) if shape else arr


def compare_pair(a_bin, b_bin, shape_a, type_a, shape_b, type_b, atol, rtol):
    if shape_a != shape_b or type_a != type_b:
        return {"status": "STRUCT", "detail": f"shape {shape_a}/{type_a} vs {shape_b}/{type_b}"}
    # Bitwise pre-check: identical raw bytes are identical regardless of NaN
    # semantics (strictest tier; also makes all-NaN placeholders comparable).
    with open(a_bin, "rb") as fa, open(b_bin, "rb") as fb:
        if fa.read() == fb.read():
            return {"status": "OK", "bitwise": True, "n": os.path.getsize(a_bin)}
    arr_a = load_bin(a_bin, shape_a, type_a)
    arr_b = load_bin(b_bin, shape_b, type_b)
    if arr_a is None or arr_b is None:
        return {"status": "LOAD_FAIL", "detail": f"type {type_a}/{type_b}"}
    if arr_a.size != arr_b.size:
        return {"status": "SIZE", "detail": f"{arr_a.size} vs {arr_b.size}"}
    if arr_a.size == 0:
        return {"status": "EMPTY"}
    if arr_a.dtype.kind in "biu":
        diff = np.abs(arr_a.astype(np.int64) - arr_b.astype(np.int64))
        bad = int(np.count_nonzero(diff > 0))
        return {"status": "OK" if bad == 0 else "DIFF", "max_abs": int(diff.max()),
                "mismatch": bad, "n": int(arr_a.size)}
    fa = arr_a.astype(np.float64)
    fb = arr_b.astype(np.float64)
    nan_a = int(np.count_nonzero(np.isnan(fa)))
    nan_b = int(np.count_nonzero(np.isnan(fb)))
    abs_diff = np.abs(fa - fb)
    denom = np.maximum(np.abs(fb), 1e-12)
    rel_diff = abs_diff / denom
    # equal_nan: matching NaN positions count as close (dump-time placeholders);
    # NaN vs finite value remains a mismatch.
    ok = np.isclose(fa, fb, atol=atol, rtol=rtol, equal_nan=True)
    bad = int(np.count_nonzero(~ok))
    max_abs = float(abs_diff.max()) if abs_diff.size else 0.0
    max_rel = float(np.where(np.isfinite(rel_diff), rel_diff, 0.0).max()) if rel_diff.size else 0.0
    return {"status": "OK" if bad == 0 else "DIFF", "max_abs": max_abs, "max_rel": max_rel,
            "mismatch": bad, "n": int(arr_a.size), "nan": (nan_a, nan_b)}


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    atol = rtol = 1e-5
    for i, a in enumerate(sys.argv):
        if a == "--tol" and i + 1 < len(sys.argv):
            atol = float(sys.argv[i + 1])
        if a == "--rtol" and i + 1 < len(sys.argv):
            rtol = float(sys.argv[i + 1])
    if len(args) < 2:
        print(__doc__, file=sys.stderr)
        sys.exit(2)
    dir_a, dir_b = args[0], args[1]
    if not os.path.isdir(dir_a) or not os.path.isdir(dir_b):
        print(f"not a directory: {dir_a} / {dir_b}", file=sys.stderr)
        sys.exit(2)

    def index(d):
        out = {}
        for fn in os.listdir(d):
            m = PAIR_RE.match(fn)
            if m:
                key = (m.group("tag"), int(m.group("seq")), m.group("name"))
                out[key] = os.path.join(d, fn)
        return out

    idx_a, idx_b = index(dir_a), index(dir_b)
    keys = sorted(set(idx_a) | set(idx_b))
    n_ok = n_diff = n_struct = n_miss = n_bitwise = 0
    for key in keys:
        tag, seq, name = key
        if key not in idx_a or key not in idx_b:
            n_miss += 1
            print(f"[MISS] {tag}_{seq}_{name}: only in {'A' if key in idx_a else 'B'}")
            continue
        shape_a, type_a = load_sidecar(idx_a[key])
        shape_b, type_b = load_sidecar(idx_b[key])
        r = compare_pair(idx_a[key][:-4] + ".bin", idx_b[key][:-4] + ".bin",
                         shape_a, type_a, shape_b, type_b, atol, rtol)
        st = r["status"]
        if st == "OK":
            n_ok += 1
            if r.get("bitwise"):
                n_bitwise += 1
        elif st == "DIFF":
            n_diff += 1
        else:
            n_struct += 1
        extra = ""
        if "max_abs" in r:
            extra = f" max_abs={r['max_abs']:.6g} max_rel={r.get('max_rel', 0):.6g} mismatch={r['mismatch']}/{r['n']}"
            if "nan" in r and (r["nan"][0] or r["nan"][1]):
                extra += f" nan=({r['nan'][0]},{r['nan'][1]})"
        print(f"[{st:>4}] {tag}_{seq}_{name} shape={shape_a} type={type_a}{extra}"
              + (f" | {r['detail']}" if "detail" in r else ""))
    print(f"\nSUMMARY: ok={n_ok} (bitwise={n_bitwise}) diff={n_diff} struct/load={n_struct} missing={n_miss} "
          f"(atol={atol} rtol={rtol})")
    sys.exit(0 if (n_diff == 0 and n_struct == 0 and n_miss == 0) else 1)


if __name__ == "__main__":
    main()
