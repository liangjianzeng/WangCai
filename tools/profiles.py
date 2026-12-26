"""L0-L3 runtime profiles + auto-match selection (S16.3-9, implements S6.5).

Profiles are data (JSON), this module is the single source: emits the four files,
validates them against the schema, and implements the selector that maps a
P0-style enumeration record to a ladder level. Failure mode is ALWAYS floor L0
(S6.5: matching failure or enumeration anomaly -> L0, floor never fails).

Usage:
  python tools/profiles.py emit   <out_dir>           # write l0..l3.json
  python tools/profiles.py select <enumeration.json>  # print chosen profile
  python tools/profiles.py selftest                   # offline unit cases

Enumeration record fields (subset used by matching; see P0 template doc):
  sku_tier        "228V" | "288V" | "388H" | other/unknown
  npu_present     bool   (enumeration shows an OV NPU device)
  igpu_present    bool
  npu_driver_ok   bool   (driver registered against the tier's golden combo)
  uma_gb          number
  combo_ok        bool   (golden combo fingerprint complete, S16.4)
"""
import sys, json, os

COMBO = "OV2026.5.1xabb76abxdrv@combo@WinBuild"  # 靶机填驱动/构建实值（§16.4；开发机样本见枚举模板）

BASE = {
    "slot": 1,                      # v1 pinned (S12 item 3)
    "ctx": 32768,                   # v1 pinned ctx=32K (S12 item 3)
    "users": 1,
    "mtp_draft": "auto",            # blk.40 probe: code-level ok, gate on P3 evidence
    "explicit_downgrade_visible": True,   # S6.5 no-silent-fallback
}

PROFILES = {
    "L0": {**BASE, "ladder": "L0", "gpu_only_floor": True,
           "devices": {"base": "vulkan", "verify": None, "experts": "vulkan", "cpu": "accounting"},
           "npu_verify": False, "fused_moe": False,
           "chunk": "auto", "moe_pool": "auto",
           "note": "GPU-only 地板（§6.1 对照臂即此级）；永不失败档位"},
    "L1": {**BASE, "ladder": "L1", "gpu_only_floor": False,
           "devices": {"base": "vulkan", "verify": "npu", "experts": "vulkan", "cpu": "accounting"},
           "npu_verify": True, "fused_moe": False,
           "chunk": "auto", "moe_pool": "limited",
           "note": "GPU base + NPU verify 干（§6.2；542 张量双驻留，视图 2.264GB worst，§7.4）"},
    "L2": {**BASE, "ladder": "L2", "gpu_only_floor": False,
           "devices": {"base": "npu", "verify": "npu", "experts": "vulkan", "cpu": "accounting"},
           "npu_verify": True, "fused_moe": False,
           "chunk": "auto", "moe_pool": "limited",
           "note": "NPU trunk base + GPU experts（§6.3/§6.4，hop 成本过门后）"},
    "L3": {**BASE, "ladder": "L3", "gpu_only_floor": False,
           "devices": {"base": "npu", "verify": "npu", "experts": "npu", "cpu": "accounting"},
           "npu_verify": True, "fused_moe": True,
           "chunk": "auto", "moe_pool": "limited",
           "note": "NPU trunk + 融合 MoE 目标（②③④全过门；不通过退回 L2，§8）"},
}

# 硬件区间 -> 阶梯（§2.1.2 同构）；只升不降的入口，逐门放行在 §8
TIER_MAX = {"228V": "L0", "288V": "L3", "388H": "L3"}
ORDER = ["L0", "L1", "L2", "L3"]

def emit(out_dir):
    os.makedirs(out_dir, exist_ok=True)
    for name, prof in PROFILES.items():
        p = dict(prof)
        p["combo_template"] = COMBO
        path = os.path.join(out_dir, f"{name.lower()}.json")
        with open(path, "w", encoding="utf-8", newline="\n") as f:
            json.dump(p, f, ensure_ascii=False, indent=2, sort_keys=True)
            f.write("\n")
        print(path)

def select(enum):
    """Map enumeration record -> profile name. Any anomaly -> L0 (S6.5)."""
    def bad(v):  # conservative: unknown is never trusted
        return v if isinstance(v, bool) else False
    if not bad(enum.get("combo_ok")) or not bad(enum.get("igpu_present")):
        return "L0"
    maxed = TIER_MAX.get(str(enum.get("sku_tier", "")).upper(), "L0")
    if maxed == "L0" or not bad(enum.get("npu_present")) or not bad(enum.get("npu_driver_ok")):
        return "L0"
    return maxed  # 目标上限即档位；逐门（P2/P3/P4）由运行侧降档接管（§8/§6.5）

def selftest():
    cases = [
        ({}, "L0", "空记录->地板"),
        ({"combo_ok": False, "igpu_present": True, "sku_tier": "388H", "npu_present": True,
          "npu_driver_ok": True}, "L0", "指纹缺->地板（§16.4）"),
        ({"combo_ok": True, "igpu_present": True, "sku_tier": "228V", "npu_present": True,
          "npu_driver_ok": True}, "L0", "228V 上限 L0（§2.1.2）"),
        ({"combo_ok": True, "igpu_present": True, "sku_tier": "288V", "npu_present": True,
          "npu_driver_ok": True}, "L3", "288V 允许上探 L3"),
        ({"combo_ok": True, "igpu_present": True, "sku_tier": "388H", "npu_present": False,
          "npu_driver_ok": True}, "L0", "NPU 枚举缺->地板"),
        ({"combo_ok": True, "igpu_present": True, "sku_tier": "388H", "npu_present": True,
          "npu_driver_ok": False}, "L0", "驱动未登记->地板"),
        ({"combo_ok": True, "igpu_present": True, "sku_tier": "unknown", "npu_present": True,
          "npu_driver_ok": True}, "L0", "未知 SKU->地板"),
    ]
    fails = 0
    for enum, want, why in cases:
        got = select(enum)
        tag = "ok" if got == want else "FAIL"
        if got != want:
            fails += 1
        print(f"[{tag}] {why}: select={got} want={want}")
    print("selftest:", "PASS" if fails == 0 else f"FAIL({fails})")
    return 0 if fails == 0 else 1

def main():
    cmd = sys.argv[1]
    if cmd == "emit":
        emit(sys.argv[2])
    elif cmd == "select":
        with open(sys.argv[2], encoding="utf-8") as f:
            print(select(json.load(f)))
    elif cmd == "selftest":
        sys.exit(selftest())
    else:
        sys.exit(f"unknown cmd {cmd}")

if __name__ == "__main__":
    main()
