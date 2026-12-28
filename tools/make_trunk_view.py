"""Build the NPU trunk converted view GGUF (§6.2 / §8 P1).

Reads the Qwen4 main shard + the per-tensor backend coverage table, selects the
L2 NPU whitelist (542 tensors), and converts weights to the OpenVINO/NPU-friendly
storage types:

    tier K8 -> Q8_0   (8.5 bpw)
    tier IQ -> Q4_K   (4.5 bpw, ③ converter)
    tier fp -> as-is  (F32 / BF16)

Dequantization and quantization are performed by the exact ggml routines exported
from ggml-base.dll (ggml_get_type_traits / ggml_to_float / ggml_quantize_chunk),
so the result is bit-for-bit what the engine's own converter would produce.

The output GGUF preserves the source KV metadata verbatim and contains ONLY the
whitelisted tensors; it is the NPU verify-context material for the dual-view
architecture (Vulkan base keeps raw IQ weights, NPU verify holds this view).
It is intentionally NOT a complete model loadable by stock llama-cli.

Usage:
  python tools/make_trunk_view.py <src.gguf> <coverage.csv> <out.gguf> \
      [--manifest out.csv] [--ggml-dll path] [--limit N] [--check-roundtrip]
"""
import argparse
import ctypes
import csv
import hashlib
import io
import os
import struct
import sys

GGUF_MAGIC = b"GGUF"
ALIGN_DEFAULT = 32

GGML_TYPE_F32 = 0
GGML_TYPE_Q8_0 = 8
GGML_TYPE_Q4_K = 12
TYPE_NAMES = {
    0: "F32", 1: "F16", 2: "Q4_0", 3: "Q4_1", 6: "Q5_0", 7: "Q5_1",
    8: "Q8_0", 9: "Q8_1", 10: "Q2_K", 11: "Q3_K", 12: "Q4_K", 13: "Q5_K",
    14: "Q6_K", 15: "Q8_K", 16: "IQ2_XXS", 17: "IQ2_XS", 18: "IQ3_XXS",
    19: "IQ1_S", 20: "IQ4_NL", 21: "IQ3_S", 22: "IQ2_S", 23: "IQ4_XS",
    24: "I8", 25: "I16", 26: "I32", 27: "I64", 28: "F64", 29: "IQ1_M",
    30: "BF16", 34: "TQ1_0", 35: "TQ2_0", 39: "MXFP4", 40: "NVFP4",
}


class GGML:
    """Thin ctypes binding to ggml-base.dll for exact quant/dequant."""

    def __init__(self, dll_path):
        base = os.path.dirname(os.path.abspath(dll_path))
        ov = os.path.join(os.path.dirname(os.path.dirname(base)), "ov", "openvino")
        for p in (base, os.path.join(ov, "libs"), os.path.join(ov, "3rdparty", "tbb", "bin")):
            if os.path.isdir(p):
                os.add_dll_directory(p)
        self.dll = ctypes.CDLL(dll_path)

        class TypeTraits(ctypes.Structure):
            _fields_ = [
                ("type_name", ctypes.c_char_p),
                ("blck_size", ctypes.c_int64),
                ("blck_size_interleave", ctypes.c_int64),
                ("type_size", ctypes.c_size_t),
                ("is_quantized", ctypes.c_bool),
                ("to_float", ctypes.c_void_p),
                ("from_float_ref", ctypes.c_void_p),
            ]

        self.dll.ggml_get_type_traits.argtypes = [ctypes.c_int]
        self.dll.ggml_get_type_traits.restype = ctypes.POINTER(TypeTraits)
        self.dll.ggml_quantize_chunk.argtypes = [
            ctypes.c_int, ctypes.c_void_p, ctypes.c_void_p,
            ctypes.c_int64, ctypes.c_int64, ctypes.c_int64, ctypes.c_void_p,
        ]
        self.dll.ggml_quantize_chunk.restype = ctypes.c_size_t
        self.dll.ggml_quantize_init.argtypes = [ctypes.c_int]
        self.dll.ggml_quantize_free.argtypes = []
        self._traits = {}
        for t in TYPE_NAMES:
            p = self.dll.ggml_get_type_traits(t)
            if p:
                raw_tf = p.contents.to_float
                tf = raw_tf if isinstance(raw_tf, int) else (raw_tf.value if raw_tf else None)
                self._traits[t] = (
                    p.contents.blck_size, p.contents.type_size,
                    ctypes.CFUNCTYPE(None, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_int64)(tf) if tf else None,
                )
        self.dll.ggml_quantize_init(GGML_TYPE_Q8_0)
        self.dll.ggml_quantize_init(GGML_TYPE_Q4_K)

    def info(self, t):
        return self._traits[t][0], self._traits[t][1]

    def to_float(self, t, src, dst, k):
        fn = self._traits[t][2]
        fn(src, dst, k)

    def quantize(self, t, src_float, dst_bytes, nrows, n_per_row):
        return self.dll.ggml_quantize_chunk(t, src_float, dst_bytes, 0, nrows, n_per_row, None)

    def close(self):
        self.dll.ggml_quantize_free()


class Reader:
    def __init__(self, data):
        self.d = data
        self.p = 0

    def u8(self):
        v = self.d[self.p]; self.p += 1; return v

    def u16(self):
        v, = struct.unpack_from("<H", self.d, self.p); self.p += 2; return v

    def u32(self):
        v, = struct.unpack_from("<I", self.d, self.p); self.p += 4; return v

    def u64(self):
        v, = struct.unpack_from("<Q", self.d, self.p); self.p += 8; return v

    def i8(self):
        v, = struct.unpack_from("<b", self.d, self.p); self.p += 1; return v

    def i16(self):
        v, = struct.unpack_from("<h", self.d, self.p); self.p += 2; return v

    def i32(self):
        v, = struct.unpack_from("<i", self.d, self.p); self.p += 4; return v

    def i64(self):
        v, = struct.unpack_from("<q", self.d, self.p); self.p += 8; return v

    def f32(self):
        v, = struct.unpack_from("<f", self.d, self.p); self.p += 4; return v

    def f64(self):
        v, = struct.unpack_from("<d", self.d, self.p); self.p += 8; return v

    def string(self):
        n = self.u64()
        v = self.d[self.p:self.p + n]
        self.p += n
        return v.decode("utf-8", "replace")

    def skip_value(self, vtype):
        # GGUF value types per ggml/include/ggml/gguf.h:54
        if vtype in (0, 1, 7): self.u8()
        elif vtype in (2, 3): self.u16()
        elif vtype in (4, 5, 6): self.u32()
        elif vtype == 8: self.string()
        elif vtype == 9:
            et = self.u32(); n = self.u64()
            for _ in range(n): self.skip_value(et)
        elif vtype in (10, 11, 12): self.u64()
        else:
            raise ValueError(f"unsupported GGUF value type {vtype}")


def parse_header(path):
    """Return (kv_raw_bytes, n_kv, align, tensor_infos, data_offset, file_size).

    Also strips the split.* KV keys: the source is a 2-shard model, so the header
    carries split.no=0 / split.count=2 / split.tensors.count=N, but the output is a
    single-file standalone view. Leaving split.count>1 in place makes the loader try
    to parse the output filename as "<name>-0000N-of-M.gguf" ("invalid split file name").
    """
    size = os.path.getsize(path)
    with open(path, "rb") as f:
        head = f.read(min(64 * 1024 * 1024, size))
    r = Reader(head)
    assert r.d[:4] == GGUF_MAGIC, "not a GGUF file"
    r.p = 4
    version = r.u32()
    assert version == 3, f"expected GGUF v3, got {version}"
    n_tensors = r.u64()
    n_kv = r.u64()
    kv_start = r.p
    align = ALIGN_DEFAULT
    kv_chunks = []  # list of (start, end) byte ranges to keep
    dropped_split_keys = []
    for _ in range(n_kv):
        ks = r.p
        key = r.string()
        vtype = r.u32()
        if key == "general.alignment" and vtype == 4:
            align = struct.unpack_from("<I", r.d, r.p)[0]
        r.skip_value(vtype)
        ke = r.p
        if key.startswith("split."):
            dropped_split_keys.append(key)
            continue  # drop the split.* keys entirely
        kv_chunks.append((ks, ke))
    kv_end = r.p
    kv_raw = b"".join(r.d[a:b] for a, b in kv_chunks)
    n_kv_out = len(kv_chunks)
    tensors = []
    for _ in range(n_tensors):
        name = r.string()
        nd = r.u32()
        dims = [r.u64() for _ in range(nd)]
        ttype = r.u32()
        offset = r.u64()
        tensors.append({"name": name, "dims": dims, "type": ttype, "offset": offset})
    header_end = r.p
    data_offset = ((header_end + align - 1) // align) * align
    return kv_raw, n_kv_out, align, tensors, data_offset, size, dropped_split_keys


def tensor_bytes(tensors, data_offset, file_size):
    ordered = sorted(tensors, key=lambda t: t["offset"])
    for i, t in enumerate(ordered):
        end = ordered[i + 1]["offset"] if i + 1 < len(ordered) else file_size - data_offset
        t["bytes"] = end - t["offset"]
        n = 1
        for d in t["dims"]:
            n *= d
        t["nelem"] = n
    assert sum(t["bytes"] for t in ordered) + data_offset == file_size, "byte accounting broken"
    return ordered


def target_type(tier, src_type):
    if tier == "K8":
        return GGML_TYPE_Q8_0
    if tier == "IQ":
        return GGML_TYPE_Q4_K
    if tier == "fp":
        return src_type
    raise ValueError(f"unknown tier {tier}")


def convert_tensor(ggml, raw, nelem, src_type, dst_type, chunk_elems=256 * 4096):
    """Convert raw quantized bytes to dst_type using ggml-base.dll."""
    if src_type == dst_type:
        return raw
    src_blck, src_tsize = ggml.info(src_type)
    dst_blck, dst_tsize = ggml.info(dst_type)
    assert nelem % src_blck == 0 and nelem % dst_blck == 0
    assert chunk_elems % src_blck == 0 and chunk_elems % dst_blck == 0
    out = bytearray((nelem // dst_blck) * dst_tsize)
    n_per_row = 256  # divisible by 32 (Q8_0) and 256 (Q4_K)
    assert chunk_elems % n_per_row == 0
    for off in range(0, nelem, chunk_elems):
        k = min(chunk_elems, nelem - off)
        assert k % n_per_row == 0, f"chunk {k} not multiple of row {n_per_row}"
        src_slice = raw[off * src_tsize // src_blck:(off + k) * src_tsize // src_blck]
        src_buf = ctypes.create_string_buffer(src_slice)
        flt = (ctypes.c_float * k)()
        ggml.to_float(src_type, src_buf, flt, k)
        dst_off = off * dst_tsize // dst_blck
        dst_buf = (ctypes.c_ubyte * (len(out) - dst_off)).from_buffer(out, dst_off)
        written = ggml.quantize(dst_type, flt, dst_buf, k // n_per_row, n_per_row)
        assert written == (k // dst_blck) * dst_tsize, f"quantize size mismatch {written}"
    return bytes(out)


def roundtrip_error(ggml, orig, conv, nelem, src_type, dst_type, max_elems=256 * 1024):
    """Mean/max absolute error of dequant(conv) vs dequant(orig) on first max_elems."""
    import numpy as np
    k = min(nelem, max_elems)
    k = (k // 256) * 256
    if k == 0:
        return 0.0, 0.0
    sb, st = ggml.info(src_type)
    db, dt = ggml.info(dst_type)
    a = (ctypes.c_float * k)()
    b = (ctypes.c_float * k)()
    ggml.to_float(src_type, ctypes.create_string_buffer(orig[:(k // sb) * st]), a, k)
    ggml.to_float(dst_type, ctypes.create_string_buffer(conv[:(k // db) * dt]), b, k)
    x = np.ctypeslib.as_array(a)
    y = np.ctypeslib.as_array(b)
    d = np.abs(x - y)
    return float(d.mean()), float(d.max())


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("src", help="source GGUF (main shard)")
    ap.add_argument("coverage", help="docs/Qwen4-35B-A3B-IQ3_XXS-backend-coverage.csv")
    ap.add_argument("out", help="output trunk-view GGUF")
    ap.add_argument("--manifest", default="", help="per-tensor manifest CSV")
    ap.add_argument("--ggml-dll", default=r"D:\MyWork\WangCai\src\llama\build\bin\ggml-base.dll")
    ap.add_argument("--limit", type=int, default=0, help="convert at most N tensors (smoke)")
    ap.add_argument("--check-roundtrip", action="store_true", help="compute dequant MAE/max on first 256K elements")
    ap.add_argument("--drop-hc", action="store_true",
                    help="route B / HC decision a (2026-12-28 human gate): drop the 241 hyper-connection "
                         "tensors (hc_attn_*/hc_ffn_*/output_hc_norm) from the view. HC ops have no NPU "
                         "translator (P2: DSV4_HC_PRE 3600 + HC_POST 2164 unsupported), so keeping the HC "
                         "weights on the NPU is a pseudo-residency; the GPU base carries the real HC. "
                         "View shrinks 2.109 -> 1.772 GiB (301 tensors).")
    args = ap.parse_args()

    kv_raw, n_kv, align, tensors, data_offset, file_size, dropped_split = parse_header(args.src)
    if dropped_split:
        print(f"KV: dropped split.* keys {dropped_split} (single-file output)", flush=True)
    tensors = tensor_bytes(tensors, data_offset, file_size)
    by_name = {t["name"]: t for t in tensors}

    cov = {}
    with open(args.coverage, newline="", encoding="utf-8") as f:
        for r in csv.DictReader(f):
            cov[r["tensor"]] = r
    missing = [t["name"] for t in tensors if t["name"] not in cov]
    assert not missing, f"coverage missing {len(missing)} tensors: {missing[:5]}"

    selected = [t for t in tensors if "NPU" in cov[t["name"]]["backend_L2"]]
    if args.drop_hc:
        selected = [t for t in selected
                    if not (t["name"].startswith("blk.") and ".hc_" in t["name"])
                    and t["name"] != "output_hc_norm.weight"]
    if args.limit:
        selected = selected[:args.limit]

    ggml = GGML(args.ggml_dll)
    os.makedirs(os.path.dirname(os.path.abspath(args.out)), exist_ok=True)
    manifest_rows = []
    total_in = total_out = 0
    errs = []
    max_mae = max_mx = 0.0

    # Build new tensor info + data stream in offset order.
    with open(args.src, "rb") as fin, open(args.out, "wb") as fout:
        fout.write(GGUF_MAGIC)
        fout.write(struct.pack("<I", 3))
        fout.write(struct.pack("<Q", len(selected)))
        fout.write(struct.pack("<Q", 0))  # placeholder kv count, patched below
        kv_off = fout.tell()
        fout.write(kv_raw)
        ti_off = fout.tell()
        ti_size = sum(8 + len(n.encode("utf-8")) + 4 + 8 * len(d) + 4 + 8 for t in selected
                      for n, d in [(t["name"], t["dims"])])
        header_end = ti_off + ti_size
        data_offset_out = ((header_end + align - 1) // align) * align
        fout.seek(data_offset_out)  # reserve tensor info array + header alignment; patched below

        cur = 0
        infos = []
        for idx, t in enumerate(selected):
            name = t["name"]
            tier = cov[name]["tier"]
            src_type = t["type"]
            dst_type = target_type(tier, src_type)
            fin.seek(data_offset + t["offset"])
            # offset-delta includes inter-tensor alignment padding; take exact ggml payload
            sb, st = ggml.info(src_type)
            exact_in = (t["nelem"] // sb) * st
            raw = fin.read(exact_in)
            assert len(raw) == exact_in
            conv = convert_tensor(ggml, raw, t["nelem"], src_type, dst_type)
            expected = (t["nelem"] // ggml.info(dst_type)[0]) * ggml.info(dst_type)[1]
            assert len(conv) == expected, f"{name}: {len(conv)} != {expected}"

            if args.check_roundtrip and src_type != dst_type:
                mae, mx = roundtrip_error(ggml, raw, conv, t["nelem"], src_type, dst_type)
                errs.append((name, mae, mx))
                max_mae = max(max_mae, mae)
                max_mx = max(max_mx, mx)

            pad = (-cur) % align
            if pad:
                fout.write(b"\0" * pad)
                cur += pad
            offset = cur
            fout.write(conv)
            cur += len(conv)
            infos.append((name, t["dims"], dst_type, offset))

            total_in += exact_in
            total_out += len(conv)
            if args.manifest:
                manifest_rows.append({
                    "tensor": name, "tier": tier,
                    "src_type": TYPE_NAMES.get(src_type, str(src_type)),
                    "dst_type": TYPE_NAMES.get(dst_type, str(dst_type)),
                    "nelem": t["nelem"], "gguf_bytes": exact_in, "view_bytes": len(conv),
                    "sha256": hashlib.sha256(conv).hexdigest(),
                })
            if (idx + 1) % 100 == 0 or idx + 1 == len(selected):
                print(f"[{idx+1}/{len(selected)}] {name}: {TYPE_NAMES.get(src_type)} -> {TYPE_NAMES.get(dst_type)} "
                      f"({t['bytes']/1e6:.1f}MB -> {len(conv)/1e6:.1f}MB)", flush=True)

        # Write tensor info array at reserved position, then patch header counts.
        fout.seek(ti_off)
        for name, dims, dst_type, offset in infos:
            nb = name.encode("utf-8")
            fout.write(struct.pack("<Q", len(nb)))
            fout.write(nb)
            fout.write(struct.pack("<I", len(dims)))
            fout.write(struct.pack("<%dQ" % len(dims), *dims))
            fout.write(struct.pack("<I", dst_type))
            fout.write(struct.pack("<Q", offset))
        ti_end = fout.tell()
        # KV count is stored at offset 16 (magic 4 + version 4 + tensor_count 8)
        fout.seek(16)
        fout.write(struct.pack("<Q", n_kv))
        fout.seek(ti_end)

    ggml.close()
    if args.manifest:
        with open(args.manifest, "w", newline="", encoding="utf-8") as f:
            w = csv.DictWriter(f, fieldnames=["tensor", "tier", "src_type", "dst_type",
                                             "nelem", "gguf_bytes", "view_bytes", "sha256"])
            w.writeheader()
            w.writerows(manifest_rows)

    print(f"OUT {args.out}: {len(selected)} tensors, {total_in/1e9:.3f}GB -> {total_out/1e9:.3f}GB "
          f"({total_out/(1<<30):.3f}GiB), file={os.path.getsize(args.out):,} B")
    if errs:
        print(f"ROUNDTRIP (first <=256K elems/tensor, {len(errs)} converted): max MAE={max_mae:.6f}, "
              f"max abs={max_mx:.6f}")
        worst = sorted(errs, key=lambda x: -x[1])[:5]
        for name, mae, mx in worst:
            print(f"  worst {name}: MAE={mae:.6f} max={mx:.6f}")


if __name__ == "__main__":
    main()
