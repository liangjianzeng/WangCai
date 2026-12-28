"""Append a single source tensor (verbatim, no conversion) to a standalone trunk view.

H5 route A (2026-12-28): the trunk-only graph build dereferences tok_embd (the
542-tensor view does not carry it), crashing in build_inp_embd -> ggml_get_rows.
Before committing to the full route B (NULL-guarding the qwen4exp graph build),
we measure how far the crash point moves when the graph's first-row input tensor
is supplied from the main shard.

This tool copies ONE tensor's raw bytes verbatim from a source GGUF into the
view GGUF. Layout rules (GGUF v3, tensors-first):
  - the appended tensor-info entry goes right after the last existing entry;
  - the data section then shifts to the new aligned header end, so ALL tensors'
    data moves by delta -- serialized relative offsets need no patching because
    they are relative to the data offset in both files (same trick as
    tools/make_standalone_view.py);
  - the new tensor's data is appended at the end, 32-byte aligned, so its
    relative offset field is that aligned position.

The result remains a standalone single-file model (no split.* keys) that the
loader accepts with --partial-load.

Usage:
  python tools/append_view_tensor.py <view.gguf> <src.gguf> <tensor.name> <out.gguf>
"""
import os
import struct
import sys

ALIGN_DEFAULT = 32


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

    def string(self):
        n = self.u64()
        v = self.d[self.p:self.p + n]
        self.p += n
        return v.decode("utf-8", "replace")

    def skip_value(self, vtype):
        if vtype in (0, 1, 7):
            self.u8()
        elif vtype in (2, 3):
            self.u16()
        elif vtype in (4, 5, 6):
            self.u32()
        elif vtype == 8:
            self.string()
        elif vtype == 9:
            et = self.u32(); n = self.u64()
            for _ in range(n):
                self.skip_value(et)
        elif vtype in (10, 11, 12):
            self.u64()
        else:
            raise ValueError(f"unsupported GGUF value type {vtype}")


def parse_header(path):
    """Return (version, n_kv, align, kv_raw, tensors, header_end, data_offset, size).

    tensors: list of (name, dims, type, offset) with offsets relative to data_offset.
    """
    size = os.path.getsize(path)
    with open(path, "rb") as f:
        head = f.read(min(64 * 1024 * 1024, size))
    r = Reader(head)
    assert r.d[:4] == b"GGUF", "not a GGUF file"
    r.p = 4
    version = r.u32()
    assert version == 3, f"expected GGUF v3, got {version}"
    n_tensors = r.u64()
    n_kv = r.u64()
    kv_start = r.p
    align = ALIGN_DEFAULT
    for _ in range(n_kv):
        key = r.string()
        vtype = r.u32()
        if key == "general.alignment" and vtype == 4:
            align = struct.unpack_from("<I", r.d, r.p)[0]
        r.skip_value(vtype)
    kv_end = r.p
    kv_raw = r.d[kv_start:kv_end]
    tensors = []
    for _ in range(n_tensors):
        name = r.string()
        nd = r.u32()
        dims = [r.u64() for _ in range(nd)]
        ttype = r.u32()
        offset = r.u64()
        tensors.append((name, dims, ttype, offset))
    header_end = r.p
    data_offset = ((header_end + align - 1) // align) * align
    return version, n_kv, align, kv_raw, tensors, header_end, data_offset, size


def gguf_payload_bytes(nelem, ttype):
    """Exact ggml payload size for the types this tool supports."""
    if ttype == 30:  # BF16
        return nelem * 2
    if ttype == 0:  # F32
        return nelem * 4
    if ttype == 8:  # Q8_0: 32 elems -> 44 bytes
        assert nelem % 32 == 0
        return (nelem // 32) * 44
    if ttype == 12:  # Q4_K: 256 elems -> 144 bytes
        assert nelem % 256 == 0
        return (nelem // 256) * 144
    raise SystemExit(f"unsupported ggml type {ttype}")


def encode_tensor_info(name, dims, ttype, offset):
    nb = name.encode("utf-8")
    out = struct.pack("<Q", len(nb)) + nb
    out += struct.pack("<I", len(dims))
    out += struct.pack("<%dQ" % len(dims), *dims)
    out += struct.pack("<I", ttype)
    out += struct.pack("<Q", offset)
    return out


def main():
    view_path, src_path, want_name, out_path = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]

    # --- parse source, locate the tensor ---
    s_ver, s_nkv, s_align, s_kv, s_tensors, s_hdr_end, s_data_off, s_size = parse_header(src_path)
    hits = [t for t in s_tensors if t[0] == want_name]
    assert len(hits) == 1, f"source: expected exactly 1 '{want_name}', got {len(hits)}"
    s_name, s_dims, s_type, s_off = hits[0]
    nelem = 1
    for d in s_dims:
        nelem *= d
    payload = gguf_payload_bytes(nelem, s_type)

    # --- parse view, ensure the tensor is absent ---
    v_ver, v_nkv, v_align, v_kv, v_tensors, v_hdr_end, v_data_off, v_size = parse_header(view_path)
    assert all(t[0] != want_name for t in v_tensors), f"view already carries '{want_name}'"
    assert min(t[3] for t in v_tensors) == 0, "view offsets must start at 0 (relative layout)"

    # --- build new header: patch n_tensors, append the info entry ---
    # new data offset = align(header_end + appended info); all data shifts by delta.
    info = encode_tensor_info(want_name, s_dims, s_type, 0)  # offset patched below
    new_hdr_end = v_hdr_end + len(info)
    new_data_off = ((new_hdr_end + v_align - 1) // v_align) * v_align
    delta = new_data_off - v_data_off

    # the appended tensor sits at the end of the (shifted) data section
    new_rel_off = ((v_size - v_data_off) + v_align - 1) // v_align * v_align
    info = encode_tensor_info(want_name, s_dims, s_type, new_rel_off)

    print(f"src : {want_name} dims={s_dims} type={s_type} payload={payload:,} B "
          f"(src rel-offset {s_off})")
    print(f"view: {len(v_tensors)} tensors, data_offset={v_data_off}, size={v_size:,}")
    print(f"new : data_offset {v_data_off} -> {new_data_off} (delta {delta}), "
          f"appended tensor rel-offset {new_rel_off}")

    # --- write output: new header + shifted view data + appended tensor ---
    with open(view_path, "rb") as fv, open(src_path, "rb") as fs, open(out_path, "wb") as fo:
        # header: magic, version, n_tensors+1, n_kv, KV (verbatim), tensor infos, appended info
        fo.write(b"GGUF")
        fo.write(struct.pack("<I", v_ver))
        fo.write(struct.pack("<Q", len(v_tensors) + 1))
        fo.write(struct.pack("<Q", v_nkv))
        fo.write(v_kv)
        # re-encode all existing infos (bytes are identical to the source file's)
        for (name, dims, ttype, offset) in v_tensors:
            fo.write(encode_tensor_info(name, dims, ttype, offset))
        fo.write(info)
        # pad to the new data offset
        pad = new_data_off - fo.tell()
        assert pad >= 0
        fo.write(b"\0" * pad)
        # stream the view's tensor data verbatim (relative offsets unchanged)
        fv.seek(v_data_off)
        remaining = v_size - v_data_off
        while remaining > 0:
            chunk = fv.read(min(64 * 1024 * 1024, remaining))
            fo.write(chunk)
            remaining -= len(chunk)
        # pad to the appended tensor's aligned relative offset
        pad2 = new_rel_off - (v_size - v_data_off)
        assert pad2 >= 0
        fo.write(b"\0" * pad2)
        # stream the source tensor's raw payload
        fs.seek(s_data_off + s_off)
        remaining = payload
        while remaining > 0:
            chunk = fs.read(min(64 * 1024 * 1024, remaining))
            fo.write(chunk)
            remaining -= len(chunk)

    # --- verify ---
    new_size = os.path.getsize(out_path)
    expected = new_data_off + (v_size - v_data_off) + pad2 + payload
    assert new_size == expected, f"size mismatch: {new_size} != {expected}"
    v2, _, _, _, t2, hdr2, do2, sz2 = parse_header(out_path)
    assert len(t2) == len(v_tensors) + 1, "tensor count mismatch after rewrite"
    assert all(t[0] != want_name or (t[1] == s_dims and t[2] == s_type and t[3] == new_rel_off)
               for t in t2), "appended entry mismatch"
    print(f"written {out_path}: {new_size:,} B, {len(t2)} tensors, data_offset={do2}")


if __name__ == "__main__":
    main()