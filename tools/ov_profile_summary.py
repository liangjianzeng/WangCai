"""Summarize OpenVINO per-operator profiling CSVs (GGML_OPENVINO_PROFILING=2).

Each `openvino_profile_<index>.csv` is written by dump_ov_profiling_info()
(ggml-openvino utils.cpp): one row per OV node with
    status,real_time_us,cpu_time_us,start_time_us,node_type,node_name,exec_type

Usage:
  python tools/ov_profile_summary.py <csv_dir> [--top N] [--index I]

Prints:
  * per-file totals (executed nodes, device ms, CPU ms) and the biggest files
  * aggregated by node_type: count, device ms, share, mean us
  * top-N node_name rows by device time (for the largest file, or --index)
"""

import argparse
import csv
import os
import sys
from collections import defaultdict


def read_csv(path):
    rows = []
    with open(path, newline="", encoding="utf-8", errors="replace") as f:
        reader = csv.DictReader(f)
        for r in reader:
            try:
                rows.append(
                    {
                        "status": r.get("status", ""),
                        "real_us": int(r.get("real_time_us") or 0),
                        "cpu_us": int(r.get("cpu_time_us") or 0),
                        "start_us": int(r.get("start_time_us") or 0),
                        "node_type": r.get("node_type", ""),
                        "node_name": r.get("node_name", ""),
                        "exec_type": r.get("exec_type", ""),
                    }
                )
            except ValueError:
                continue
    return rows


def summarize_file(rows):
    ex = [r for r in rows if r["status"] == "EXECUTED"]
    return len(ex), sum(r["real_us"] for r in ex) / 1000.0, sum(r["cpu_us"] for r in ex) / 1000.0


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("csv_dir")
    ap.add_argument("--top", type=int, default=25)
    ap.add_argument("--index", type=int, default=None, help="profile index to detail (default: largest)")
    args = ap.parse_args()

    files = []
    for name in os.listdir(args.csv_dir):
        if name.startswith("openvino_profile_") and name.endswith(".csv"):
            idx = name[len("openvino_profile_"):-len(".csv")]
            if idx.isdigit():
                files.append((int(idx), os.path.join(args.csv_dir, name)))
    if not files:
        print("no openvino_profile_*.csv in", args.csv_dir)
        return 1
    files.sort()

    stats = []
    for idx, path in files:
        rows = read_csv(path)
        n, dev_ms, cpu_ms = summarize_file(rows)
        stats.append((idx, path, rows, n, dev_ms, cpu_ms))

    print("== per-file ==")
    print(f"{'idx':>4} {'exec':>6} {'dev_ms':>10} {'cpu_ms':>10}  file")
    for idx, path, rows, n, dev_ms, cpu_ms in stats:
        print(f"{idx:>4} {n:>6} {dev_ms:>10.3f} {cpu_ms:>10.3f}  {os.path.basename(path)}")

    if args.index is not None:
        target = next((s for s in stats if s[0] == args.index), None)
        if target is None:
            print("index not found:", args.index)
            return 1
    else:
        target = max(stats, key=lambda s: s[4])
    idx, path, rows, n, dev_ms, cpu_ms = target
    ex = [r for r in rows if r["status"] == "EXECUTED"]
    skipped = len(rows) - len(ex)
    print(f"\n== detail: index {idx} ({os.path.basename(path)}), executed {n}, not-executed {skipped}, "
          f"device {dev_ms:.3f} ms, CPU {cpu_ms:.3f} ms ==")

    by_type = defaultdict(lambda: [0, 0, 0])
    for r in ex:
        e = by_type[r["node_type"]]
        e[0] += 1
        e[1] += r["real_us"]
        e[2] += r["cpu_us"]
    print(f"\n-- by node_type (device time) --")
    print(f"{'count':>6} {'dev_ms':>10} {'share':>7} {'mean_us':>9}  node_type")
    total_us = max(sum(r["real_us"] for r in ex), 1)
    for t, (cnt, us, cus) in sorted(by_type.items(), key=lambda kv: -kv[1][1]):
        print(f"{cnt:>6} {us/1000.0:>10.3f} {100.0*us/total_us:>6.1f}% {us/cnt:>9.1f}  {t}")

    print(f"\n-- top {args.top} nodes by device time --")
    print(f"{'dev_us':>9} {'cpu_us':>9} {'share':>7}  node_type | node_name | exec_type")
    for r in sorted(ex, key=lambda r: -r["real_us"])[: args.top]:
        print(f"{r['real_us']:>9} {r['cpu_us']:>9} {100.0*r['real_us']/total_us:>6.2f}%  "
              f"{r['node_type']} | {r['node_name']} | {r['exec_type']}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
