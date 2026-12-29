#!/usr/bin/env python3
"""Static audit of an exported OpenVINO IR XML for NPUW compile_for_success avoid conditions.

NPUW's compile_for_success() (releases/2026/5.1, npuw/compiled_model.cpp) skips NPU for a
subgraph when:
  1. desc.model->inputs().empty()  -- a subgraph with no Parameter inputs (should be const-folded)
  2. dynamic attention model with any dynamic input PartialShape

This script parses ov::serialize() output and reports:
  - Parameters with dynamic dimensions / dynamic rank
  - Result sinks whose ancestor closure contains no Parameter (pure-constant output subgraphs)
  - Constant-only connected components (candidate zero-input NPUW subgraphs)
  - Layer type histogram for constant-only components

Usage: python tools/audit_ov_ir_zero_input.py model_decode_*.xml
"""

import sys
import collections
import xml.etree.ElementTree as ET


def parse_ir(path):
    root = ET.parse(path).getroot()
    layers = {}
    for layer in root.findall("./layers/layer"):
        lid = layer.attrib.get("id")
        layers[lid] = {
            "id": lid,
            "name": layer.attrib.get("name", ""),
            "type": layer.attrib.get("type", ""),
            "version": layer.attrib.get("version", ""),
            "data": layer.find("data"),
        }
    edges = []
    for edge in root.findall("./edges/edge"):
        edges.append((edge.attrib["from-layer"], edge.attrib["to-layer"]))
    return layers, edges


def dynamic_params(layers):
    out = []
    for lid, info in layers.items():
        if info["type"] != "Parameter":
            continue
        data = info["data"]
        dims = []
        if data is not None:
            for port in data.findall("./output/port"):
                for dim in port.findall("dim"):
                    dims.append(dim.text)
        if not dims and data is not None and data.attrib.get("shape"):
            dims = data.attrib["shape"].split(",")
        is_dyn = any(d is None or d in ("?", "-1", "...") or d.startswith("...") for d in dims)
        if is_dyn or not dims:
            out.append((lid, info["name"], dims))
    return out


def ancestors(sink, rev):
    seen = set()
    stack = [sink]
    while stack:
        cur = stack.pop()
        if cur in seen:
            continue
        seen.add(cur)
        for src in rev.get(cur, ()):
            if src not in seen:
                stack.append(src)
    return seen


def main(path):
    layers, edges = parse_ir(path)
    fwd = collections.defaultdict(set)
    rev = collections.defaultdict(set)
    for src, dst in edges:
        fwd[src].add(dst)
        rev[dst].add(src)

    dyn = dynamic_params(layers)
    print(f"IR: {path}")
    print(f"layers={len(layers)} edges={len(edges)}")
    print(f"dynamic Parameters: {len(dyn)}")
    for lid, name, dims in dyn[:20]:
        print(f"  param id={lid} name={name} dims={dims}")

    results = [lid for lid, info in layers.items() if info["type"] == "Result"]
    const_sinks = []
    for r in results:
        anc = ancestors(r, rev)
        params = [a for a in anc if layers.get(a, {}).get("type") == "Parameter"]
        if not params:
            const_sinks.append((r, anc))
    print(f"Result sinks: {len(results)} | pure-constant Result sinks (no Parameter ancestor): {len(const_sinks)}")
    for r, anc in const_sinks[:30]:
        types = collections.Counter(layers.get(a, {}).get("type", "?") for a in anc)
        print(f"  Result id={r} name={layers[r]['name']} ancestors={len(anc)} types={dict(types)}")

    # Undirected connected components restricted to non-Parameter reachability
    param_reachable = set()
    stack = [lid for lid, info in layers.items() if info["type"] == "Parameter"]
    while stack:
        cur = stack.pop()
        if cur in param_reachable:
            continue
        param_reachable.add(cur)
        for dst in fwd.get(cur, ()):
            if dst not in param_reachable:
                stack.append(dst)

    const_only = [lid for lid in layers if lid not in param_reachable]
    type_counts = collections.Counter(layers[lid]["type"] for lid in const_only)
    print(f"layers unreachable from any Parameter: {len(const_only)} / {len(layers)}")
    print(f"  type histogram: {dict(type_counts.most_common(20))}")
    return 0


if __name__ == "__main__":
    if len(sys.argv) < 2:
        print(__doc__)
        sys.exit(2)
    for arg in sys.argv[1:]:
        main(arg)
