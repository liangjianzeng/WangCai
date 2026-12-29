# [H5-B] OV IR probe: compile the dumped trunk-only prefill IR straight on the NPU,
# skipping the llama.cpp translate stage (~40 min) for fast compile/init iteration.
# Usage:
#   python ov_ir_probe.py <model.xml>                     # default PLUGIN compiler type
#   python ov_ir_probe.py <model.xml> NPU_COMPILER_TYPE=DRIVER
#   python ov_ir_probe.py <model.xml> NPUW_COMPILATION_MODE=PassThrough
import sys
import time

import openvino as ov


def main():
    if len(sys.argv) < 2:
        print("usage: ov_ir_probe.py <model.xml> [KEY=VALUE ...]")
        return 2
    xml = sys.argv[1]
    overrides = [a for a in sys.argv[2:] if "=" in a]

    print(f"[probe] reading IR {xml} ...", flush=True)
    t0 = time.time()
    model = ov.Core().read_model(xml)
    print(f"[probe] IR read ok in {time.time()-t0:.1f}s "
          f"(params={len(model.parameters)}, results={len(model.results)})", flush=True)

    core = ov.Core()
    print("[probe] devices:", core.get_available_devices(), flush=True)

    config = {}
    for item in overrides:
        key, value = item.split("=", 1)
        config[key] = value
        print(f"[probe] override {key} = {value}", flush=True)

    t0 = time.time()
    print(f"[probe] compile_model(NPU) start, overrides={overrides}", flush=True)
    try:
        compiled = core.compile_model(model, "NPU", config)
    except Exception as e:  # noqa: BLE001 - probe wants the raw message verbatim
        print(f"[probe] COMPILE/INIT FAILED after {time.time()-t0:.1f}s: {e}", flush=True)
        return 1
    print(f"[probe] compile+init OK in {time.time()-t0:.1f}s", flush=True)

    t0 = time.time()
    try:
        compiled.create_infer_request()
    except Exception as e:  # noqa: BLE001
        print(f"[probe] create_infer_request FAILED after {time.time()-t0:.1f}s: {e}", flush=True)
        return 1
    print(f"[probe] create_infer_request OK in {time.time()-t0:.1f}s -- full load path verified", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
