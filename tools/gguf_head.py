"""Fetch the head of a GGUF over HTTP range and print its metadata KV pairs.

Usage: python tools/gguf_head.py <url> [max_bytes]
Prints general.* and any *expert* keys. Read-only; no full download.
"""
import sys, struct, urllib.request

def read_kv(f, depth=0):
    # GGUF string: u64 len + utf8
    def s():
        (ln,) = struct.unpack("<Q", f.read(8))
        return f.read(ln).decode("utf-8", "replace")
    def val(t):
        # Type IDs per this tree's ggml/include/ggml/gguf.h:54
        # 0 UINT8, 1 INT8, 2 UINT16, 3 INT16, 4 UINT32, 5 INT32, 6 FLOAT32,
        # 7 BOOL, 8 STRING, 9 ARRAY, 10 UINT64, 11 INT64, 12 FLOAT64
        if t == 0:  return struct.unpack("<B", f.read(1))[0]
        if t == 1:  return struct.unpack("<b", f.read(1))[0]
        if t == 2:  return struct.unpack("<H", f.read(2))[0]
        if t == 3:  return struct.unpack("<h", f.read(2))[0]
        if t == 4:  return struct.unpack("<I", f.read(4))[0]
        if t == 5:  return struct.unpack("<i", f.read(4))[0]
        if t == 6:
            (fl,) = struct.unpack("<f", f.read(4)); return fl
        if t == 7:  return struct.unpack("<?", f.read(1))[0]
        if t == 8:  return s()
        if t == 9:
            (el, n) = struct.unpack("<IQ", f.read(12))
            return [val(el) for _ in range(min(n, 64))]
        if t == 10: return struct.unpack("<Q", f.read(8))[0]
        if t == 11: return struct.unpack("<q", f.read(8))[0]
        if t == 12:
            (d,) = struct.unpack("<d", f.read(8)); return d
        raise ValueError(f"unknown type {t}")
    out = {}
    for _ in range(500):
        try:
            key = s()
            if not key:
                break
            (t,) = struct.unpack("<I", f.read(4))
            v = val(t)
        except Exception:
            break  # truncated tail of the range fetch
        out[key] = v
    return out

def main():
    url = sys.argv[1]
    max_bytes = int(sys.argv[2]) if len(sys.argv) > 2 else 4 * 1024 * 1024
    req = urllib.request.Request(url, headers={"Range": f"bytes=0-{max_bytes-1}"})
    with urllib.request.urlopen(req, timeout=60) as r:
        data = r.read()
    import io
    f = io.BytesIO(data)
    magic = f.read(4)
    assert magic == b"GGUF", f"bad magic {magic!r}"
    (version, ) = struct.unpack("<I", f.read(4))
    (tensor_count,) = struct.unpack("<Q", f.read(8))
    (kv_count,) = struct.unpack("<Q", f.read(8))
    print(f"version={version} tensor_count={tensor_count} kv_count={kv_count} fetched={len(data)}")
    kvs = read_kv(f)
    for k in sorted(kvs):
        v = kvs[k]
        if isinstance(v, list) and len(v) > 8:
            v = f"[{len(v)} items] {v[:8]}..."
        print(f"{k} = {v}")

if __name__ == "__main__":
    main()