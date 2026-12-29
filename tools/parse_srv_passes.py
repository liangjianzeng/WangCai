#!/usr/bin/env python
"""Summarize per-pass static-path timings from an OpenVINO llama.cpp log.

Usage: python tools/parse_srv_passes.py <log>

Prints one row per static pass: chunk size, phase, cache reuse, decoder/conversion/
compile/OV-raw times. Lets a llama-server run (repeated /completion requests) show
cold vs warm prefill chunks and the steady-state v(M) of a verify bucket.
"""
import re
import sys

RE_CHUNK = re.compile(r"CHUNK_REAL: prefill_chunk_size=(\d+) is_prefill=(\d)")
RE_ENTER = re.compile(r"static-enter nodes=(\d+) .* prefill=(\d)")
RE_REUSE = re.compile(r"bind-reuse prefill=(\d) lv=(\d)")
RE_TIME = re.compile(r"- (Graph decoder time|Graph conversion time|Graph compile time|OV raw infer time): ([0-9.]+) ms")


def main(path):
    rows = []
    cur = None
    with open(path, "r", encoding="utf-8", errors="replace") as f:
        for ln, line in enumerate(f, 1):
            m = RE_CHUNK.search(line)
            if m:
                cur = {"line": ln, "chunk": int(m.group(1)), "prefill": int(m.group(2)),
                       "reuse": None, "decoder": None, "conv": None, "compile": None, "raw": None}
                rows.append(cur)
                continue
            if cur is None:
                continue
            if RE_REUSE.search(line) and cur["reuse"] is None:
                cur["reuse"] = int(RE_REUSE.search(line).group(1))
                continue
            t = RE_TIME.search(line)
            if t:
                key = {"Graph decoder time": "decoder", "Graph conversion time": "conv",
                       "Graph compile time": "compile", "OV raw infer time": "raw"}[t.group(1)]
                cur[key] = float(t.group(2))

    hdr = "line   chunk prefill reuse decoder_ms  conv_s   compile_s raw_ms"
    print(hdr)
    for r in rows:
        print("%-6d %-5d %-7d %-5s %-11s %-8s %-9s %s" % (
            r["line"], r["chunk"], r["prefill"],
            "-" if r["reuse"] is None else r["reuse"],
            "-" if r["decoder"] is None else "%.1f" % r["decoder"],
            "-" if r["conv"] is None else "%.1f" % (r["conv"] / 1000.0),
            "-" if r["compile"] is None else "%.1f" % (r["compile"] / 1000.0),
            "-" if r["raw"] is None else "%.1f" % r["raw"]))


if __name__ == "__main__":
    main(sys.argv[1])
