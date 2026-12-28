"""Make the NPU trunk view GGUF loadable as a standalone (single-file) model.

The trunk view (tools/make_trunk_view.py output) preserves the source KV
verbatim, which includes split.no=0 / split.count=2 / split.tensors.count=912.
With split.count=2 the loader hard-requires all 912 tensors across two files
(llama-model-loader.cpp:667-675), but the view only holds the 542 whitelisted
tensors -- so stock llama-cli rejects it ("912 tensors expected but 543 found").

This tool drops the three split.* keys from the view KV and rewrites the header
in place (tensor data is moved verbatim to the new data offset), producing a
file that the loader treats as a complete single-file model. The remaining KV
still declares architecture qwen4exp and all hyperparameters, so the model
code can build its tensor list; tensors the view does not carry are simply
absent from the file (loader behaviour for missing tensors is a separate
question, answered by the load pre-check).

Usage:
  python tools/make_standalone_view.py <view.gguf> <out.gguf>
"""
import os
import struct
import sys

ALIGN_DEFAULT = 32
SPLIT_KEYS = {b"split.no", b"split.count", b"split.tensors.count"}


class Reader:
    def __init__(self, data):
        self.d = data
        self.p = 0

    def u8(self):
        v = self.d[self.p]; self.p += 1; return v

    def u32(self):
        v, = struct.unpack_from("<I", self.d, self.p); self.p += 4; return v

    def u64(self):
        v, = struct.unpack_from("<Q", self.d, self.p); self.p += 8; return v

    def string(self):
        n = self.u64()
        v = self.d[self.p:self.p + n]
        self.p += n
        return v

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

    def u16(self):
        v, = struct.unpack_from("<H", self.d, self.p); self.p += 2; return v


def main(src, dst):
    size = os.path.getsize(src)
    with open(src, "rb") as f:
        head = f.read(min(64 * 1024 * 1024, size))
    r = Reader(head)
    assert r.d[:4] == b"GGUF", "not a GGUF file"
    r.p = 4
    version = r.u32()
    assert version == 3, f"expected GGUF v3, got {version}"
    n_tensors = r.u64()
    n_kv = r.u64()

    # pass 1: walk KV, record each entry's byte span and key
    kv_start = r.p
    entries = []  # (start, end, key_bytes, vtype)
    for _ in range(n_kv):
        start = r.p
        key = r.string()
        vtype = r.u32()
        val_start = r.p
        r.skip_value(vtype)
        entries.append((start, r.p, key, vtype))
    kv_end = r.p

    dropped = [e for e in entries if e[2] in SPLIT_KEYS]
    assert len(dropped) == 3, f"expected 3 split keys, found {len(dropped)}: {[e[2] for e in dropped]}"
    print(f"dropping split keys: {[(e[2].decode(), e[3]) for e in dropped]}")

    # pass 2: read tensor infos (they follow the KV)
    tensors = []
    for _ in range(n_tensors):
        name = r.string()
        nd = r.u32()
        dims = [r.u64() for _ in range(nd)]
        ttype = r.u32()
        offset = r.u64()
        tensors.append((name, dims, ttype, offset))
    header_end = r.p
    align = ALIGN_DEFAULT
    old_data_off = ((header_end + align - 1) // align) * align

    # sanity: GGUF v3 stores tensor offsets relative to the data offset
    min_off = min(t[3] for t in tensors)
    assert min_off == 0, f"expected relative offsets starting at 0, got {min_off}"

    # build new header: magic + ver + n_tensors + n_kv' + kept KV + tensor infos
    kept = [e for e in entries if e[2] not in SPLIT_KEYS]
    out = bytearray()
    out += b"GGUF"
    out += struct.pack("<I", version)
    out += struct.pack("<Q", n_tensors)
    out += struct.pack("<Q", len(kept))
    for (start, end, key, vtype) in kept:
        out += head[start:end]
    for (name, dims, ttype, offset) in tensors:
        out += struct.pack("<Q", len(name))
        out += name
        out += struct.pack("<I", len(dims))
        for d in dims:
            out += struct.pack("<Q", d)
        out += struct.pack("<I", ttype)
        out += struct.pack("<Q", offset)  # placeholder, fixed below
    new_header_end = len(out)
    new_data_off = ((new_header_end + align - 1) // align) * align
    delta = new_data_off - old_data_off

    # tensor offsets are relative to the data offset in both files, so the
    # serialized offset fields need no patching -- only the data is moved.
    print(f"old data offset {old_data_off}, new {new_data_off}, delta {delta}")

    # write: new header + moved tensor data (verbatim)
    with open(dst, "wb") as fo:
        fo.write(out)
        # pad to new data offset
        pad = new_data_off - len(out)
        assert pad >= 0
        fo.write(b"\0" * pad)
        # stream tensor data from source, shifted
        with open(src, "rb") as fi:
            fi.seek(old_data_off)
            remaining = size - old_data_off
            while remaining > 0:
                chunk = fi.read(min(64 * 1024 * 1024, remaining))
                fo.write(chunk)
                remaining -= len(chunk)

    new_size = os.path.getsize(dst)
    assert new_size == size + delta, f"size mismatch: {new_size} != {size + delta}"
    print(f"written {dst}: {new_size} bytes (source {size} + delta {delta})")


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])