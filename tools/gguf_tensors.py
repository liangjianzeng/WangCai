"""Parse the GGUF v3 tensor-info array and dump it as CSV.

Usage:
  python tools/gguf_tensors.py <local.gguf> [out.csv]
  python tools/gguf_tensors.py <https://url> [out.csv] [header_bytes]

For URLs an HTTP Range fetch of only the first `header_bytes`
(default 16MB) is made — the 911-entry tensor array lives in the
header, no full download needed.

Output columns: name, n_dims, dims (x-joined), type_id, type_name, offset.
GGML type names are read live from ggml.h in the pinned tree, so the
mapping can never drift from the engine we build against.
Byte sizes per tensor come from offset deltas (see view_sizes.py).
"""
import sys, re, struct, io, csv, urllib.request

HERE = __file__.replace("\\", "/").rsplit("/", 1)[0]
GGML_H = HERE + "/../src/llama/ggml/include/ggml.h"

def type_names():
    names = {}
    with open(GGML_H, encoding="utf-8") as f:
        for line in f:
            m = re.match(r"\s*GGML_TYPE_(\w+)\s*=\s*(\d+),", line)
            if m:
                names[int(m.group(2))] = m.group(1)
    return names

def rd_str(f):
    (ln,) = struct.unpack("<Q", f.read(8))
    return f.read(ln).decode("utf-8", "replace")

def skip_val(f, t, depth=0):
    if t in (0, 1, 7):  f.read(1)
    elif t in (2, 3):   f.read(2)
    elif t in (4, 5, 6): f.read(4)
    elif t in (10, 11, 12): f.read(8)
    elif t == 8:        rd_str(f)
    elif t == 9:
        (el, n) = struct.unpack("<IQ", f.read(12))
        if depth > 3: raise ValueError("array nesting too deep")
        for _ in range(n):
            skip_val(f, el, depth + 1)
    else: raise ValueError(f"unknown kv type {t}")

def main():
    src = sys.argv[1]
    out = sys.argv[2] if len(sys.argv) > 2 else None
    hdr = int(sys.argv[3]) if len(sys.argv) > 3 else 16 * 1024 * 1024
    if src.startswith("http"):
        req = urllib.request.Request(src, headers={"Range": f"bytes=0-{hdr-1}"})
        with urllib.request.urlopen(req, timeout=120) as r:
            data = r.read()
    else:
        with open(src, "rb") as f:
            data = f.read(hdr)
    f = io.BytesIO(data)
    assert f.read(4) == b"GGUF", "bad magic"
    (version,) = struct.unpack("<I", f.read(4))
    (n_tensors,) = struct.unpack("<Q", f.read(8))
    (n_kv,) = struct.unpack("<Q", f.read(8))
    print(f"version={version} n_tensors={n_tensors} n_kv={n_kv} fetched={len(data)}")
    for _ in range(n_kv):
        key = rd_str(f)
        (t,) = struct.unpack("<I", f.read(4))
        skip_val(f, t)
    tnames = type_names()
    rows = []
    for _ in range(n_tensors):
        name = rd_str(f)
        (nd,) = struct.unpack("<I", f.read(4))
        dims = [struct.unpack("<Q", f.read(8))[0] for _ in range(nd)]
        (tid,) = struct.unpack("<I", f.read(4))
        (off,) = struct.unpack("<Q", f.read(8))
        rows.append((name, nd, "x".join(map(str, dims)), tid,
                     tnames.get(tid, f"UNKNOWN_{tid}"), off))
    print(f"parsed_tensors={len(rows)} tail_consumed={f.tell()}")
    if out:
        with open(out, "w", newline="", encoding="utf-8") as g:
            w = csv.writer(g)
            w.writerow(["name", "n_dims", "dims", "type_id", "type_name", "offset"])
            w.writerows(rows)
        print(f"wrote {out}")
    else:
        for r in rows[:20]:
            print(r)

if __name__ == "__main__":
    main()
