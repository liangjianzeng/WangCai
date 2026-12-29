<p align="center">
  <img src="assets/wangchai.png" width="180" alt="WangChai: the golden Shiba mascot in the classic doge style">
</p>

# WangCai 汪柴

> **A pure-NPU on-device inference engine for Intel® Core™ Ultra — and an NPU+GPU fusion inference line.**
> Giving *Intel® AI Boost* — the accelerator the industry forgot — a second life.
>
> **Core direction 1 · Intel NPU pure inference** — v0.0.1 (2026-10-31): LFM3 end-to-end on the NPU,
> the main accuracy defect root-caused and fixed (3-question acceptance 3/3); 2026-11-04 performance
> round: pp512 **779 t/s**, past the native CPU reference (570), decode 22.6 t/s context-independent.
> See [core direction 1](#npu).
> **Core direction 2 · NPU+GPU fusion** — v0.2.0 (2026-12-26 → campaign in progress, WangCai 2.0):
> dual-context split-verify on a 228V target machine — iGPU base full model + NPU trunk-only verify;
> the H5C failure-signature campaign (npu12→59) has pushed the front line from a hard crash in the
> compile phase to **prefill really running on the NPU and decode graphs compiling clean across all
> chunks**, with the main blocker narrowed to blob loading. See [core direction 2](#fusion).
> **Auxiliary product line** — the on-device assistant shell (agent), image/music generation, the
> Linux remote shell: productization built on top of the engine; status quick view in
> [auxiliary product directions](#wangcai-assistant) (item-by-item detail lives in the CHANGELOG).
>
> Full history in [CHANGELOG.md](CHANGELOG.md). **Just want to use it? → [Download](#download-windows--linux)**
> Which models work and which don't → [NPU model support](#npu-model-support) (the honest version).

[简体中文](README.md) · **English**

*This is the secondary language; [README.md](README.md) (Chinese) is the primary document.*

---

WangCai runs quantized LLMs **entirely on the Intel NPU** (`Intel(R) AI Boost`), with no CPU fallback
for the transformer body and no discrete GPU in the picture. The token stream goes in, the whole
forward pass — prefill *and* decode — is compiled once into static OpenVINO graphs and executed on
the NPU.

**The project has two core research directions:**

1. **Intel NPU pure inference** — run the whole LLM path on the NPU. The current target line is
   **[LFM3](https://www.liquid.ai)** from Liquid AI: a hybrid short-convolution / sliding-window /
   global-attention family that ships as an omni-modal stack. The first milestone is the **text
   (LLM) path**; at the engine level, audio and vision inputs also run end-to-end.
2. **NPU+GPU fusion inference** — WangCai 2.0 "dual-context split-verify" (v0.2.0, campaign in
   progress): the iGPU runs the base full model (drafts + final sampling) while the NPU runs a
   trunk-only approximation that verifies draft tokens in parallel, hiding NPU compute inside the
   GPU decode window. See [core direction 2](#fusion).

The assistant shell / agent / image & music generation are **auxiliary product directions** (see
[auxiliary product directions](#wangcai-assistant)); they take no main-line resources.

```
prompt ──► llama.cpp (tokenize, build ggml cgraph)
                    │
                    ▼
        ggml-openvino  ── translates the cgraph into an OpenVINO op graph
                    │       (op_table + per-op lowering, static-shape mode)
                    ▼
        OpenVINO NPU plugin (NPUW)  ── compiles to a LEIF graph, runs on AI Boost
                    │
                    ▼
        logits ──► llama.cpp sampler ──► tokens
```

The engine's source lives in the repository: [`src/ggml-openvino/`](src/ggml-openvino/)
(provenance and the change list in [`src/ggml-openvino/WANGCAI.md`](src/ggml-openvino/WANGCAI.md)).

---

## Why

Every Intel Core Ultra laptop ships an NPU rated in the tens of TOPS, and for the last several
generations it has been, charitably, under-utilized by the open-source LLM ecosystem. The usual
"AI PC" story ends with the NPU running a webcam effect while the LLM runs on the CPU.

The accelerator is genuinely attractive for this workload: decode is memory-bandwidth-bound, the NPU
has its own high-bandwidth path and fixed-function array, it sips power, and it leaves the CPU cores
free for the rest of the system. Getting there is not a switch to flip — the device wants **static
shapes, a single sequence, and no dynamic control flow**, which is the opposite of how LLM runtimes
are usually written.

WangCai's bet: the gap is an *engineering* gap, not a hardware one.

> Stated honestly: **this machine exposes no NPU counters, has no battery, and is on the "high
> performance" power plan**, so there is no performance-per-watt number yet. What the roadmap commits
> to is reproducible proxy evidence (CPU occupancy, temperature, throttle events); watts need an
> external meter or a battery-backed machine.

<a id="npu"></a>

## Core direction 1: the Intel NPU pure-inference engine

### Status

Honest, measured, tracked in [docs/status.md](docs/status.md).

| Milestone | Status |
|---|---|
| Build the OpenVINO backend without the GPU/OpenCL SDK | ✅ done |
| LFM3-1.7B compiles and runs **end-to-end on the NPU** | ✅ done |
| Hybrid (short-conv + SWA + full) attention addressing its KV rings correctly | ✅ done |
| Continuation task byte-identical to the CPU reference | ✅ done (Q4_0 weights) |
| Numerical parity on an **instruction-following** task | ✅ **done (v0.0.1 closing fix)** — root cause: decode-graph RoPE cos/sin head-axis broadcast; 3-question acceptance 3/3 |
| Prefill competitive with CPU | ✅ **ahead of the references (2026-11-04 performance round)**: with `NPUW_FOLD=NO` as the NPU default (P12) plus per-graph sharing of duplicated small chains (P14a/b), pp512 406→**779 t/s** (+92%) and pp2048 284→**433 t/s** (+52%, both vs the P11 baseline, warm blob, `-r 3`) — past the native CPU reference (570 t/s) and OV-CPU dynamic (610 t/s) |
| Decode competitive with CPU | 🟡 **P11 falsified the "bandwidth floor" verdict and reopened the decode push (2026-11-04)**: Q8_0's +67% weight bytes leave step time unchanged, and the per-node profile puts MatMul at only 18–23% of a step — the rest is eltwise/state op soup. With FOLD=NO + P14a/b, 1.7B tg is **22.6 t/s** (+61% vs baseline 14.07; all three axes ≥+50%, target met), inside the lower edge of the OV-CPU reference band (21.7–29.2). The earlier "decode push closed" conclusion has been superseded |
| LFM3 omni modalities (audio in / vision in) | 🟡 **both audio and vision run end-to-end on the NPU (2026-11-01)**: audio byte-identical to the native Q8_0 reference; vision fixed via two root causes (cacheless `input_len=-1` plane overread + the NPUW `FOLD×FUNCALL_FOR_ALL` config interaction corrupting the clip graph) — the NPU description now matches native, text 3-question gate 3/3; vision throughput (2026-11-02): warm encode 12.6 s → **sub-second (542 ms steady / 896 ms FS-cold)** (vs native 435 ms) — root cause: the NPU branch now also sets `ov::cache_dir` (plugin blob cache), since the clip graph's baked `ov::Constants` weights never hit the NPUW cache and were fully recompiled every process |
| **Secondary target: cross-model validation (Spark-X2.6-4B + Qwen3-4B)** | 🟡 **two external model families ran end-to-end on 2026-11-01 (3-question gate 3/3) → measured down by 2026-11-07/08: the 4B NPU envelope wall is pinned at ctx≤512** (Spark@4096 nondeterministic collapse 0.42 t/s; Qwen3-4B >512 first-run UNINITIALIZED), Qwen3.5/MiniCPM5 banned; the old "1.3 t/s history" verdict was overturned (bench 8.15) — details and way out in [NPU model support](#npu-model-support) |
| **NPU decode performance (4B)** | 🟡 **production envelope ctx≤512: Spark 8.89 / Qwen3-4B 8.15 t/s (KV_HOST_WRITE=0)**; the P14e chain-detach lever (KVH=1) A/B-proven at +33–38% (Spark 12.26 / Qwen3-4B 10.82, cross-model transfer confirmed 2026-11-08) **but banned from production until the text gate passes** (repetition defect, defect-npu-p14e-kvhostwrite — the root-cause fix is the biggest performance lever right now). >512 is an envelope wall, not a performance issue (first-run UNINITIALIZED). The 1.7B line is unaffected (tg 22.6 at all ctx) |

The hunt for the main accuracy defect is one of the most valuable assets in this repo: starting from
"flattened logits, K-cache row 0 off by eight orders of magnitude", through a chain of disproven
hypotheses (scatter, conv op, DQ, RMS pooling, broadcast tiling), it landed on the **implicit
head-axis broadcast of RoPE cos/sin in the static decode graph being mis-tiled by NPUW's 1-token
lowering** — fixed by one explicit Concat tile in `rope.cpp`. Evidence chain, exclusions and the
methodology lessons: [docs/defect1-rootcause.md](docs/defect1-rootcause.md). The only remaining
accuracy item: the strict ≥64-token per-token criterion awaits a re-run (the 48-token 3-question
acceptance already passes 3/3).

Two measurement rules earned the hard way, both in
[docs/npu-internals.md](docs/npu-internals.md): `prefill_0/1` and `decode_2` are llama.cpp **warmup**
passes (byte-identical across different prompts), so statistics over them measure nothing; and **a
continuation task is not a coherence test** — it agrees byte-for-byte even when the device is wrong,
which only an instruction-following prompt reveals.

### NPU model support

The honest version: the App's built-in NPU preset area holds 8 models, and **only the two LFM3
flagship lines are healthy today**. Every row below is measured on this machine (Ultra 9 275HX ·
NPU 3720 · driver 32.0.100.4512 · OpenVINO 2026.4.1 · llama.cpp b12034 stack), sourced from the
defect tickets and [docs/HANDOFF.md](docs/HANDOFF.md) — no adjectives:

| Model | NPU status | Measured envelope | Way out |
|---|---|---|---|
| **LFM3-1.7B** Q4_K_M | ✅ **flagship, healthy at all ctx** | tg 22.6 t/s (context-independent), pp512 779 t/s; ctx≤8192 measured, 16K graph-level pass | the default recommended start |
| **LFM3-Omni-2B** Q4_0 | ✅ text at all ctx + **image-carrying usable** (2026-11-07 engine fix) | text 21.9 t/s; image-carrying 10.15 t/s; leftovers: large-image first compile ≈7 min, no compile cache on the vision tail, 4096+mmproj compile pipeline awaiting re-verification | the vision-line workhorse; audio input also end-to-end on the NPU |
| Spark-X2.6-4B | 🟡 **ctx≤512 only** | @512 warm ≈4.7–6 t/s; **@4096 nondeterministic collapse 0.42 t/s** ([defect-npu-spark-b12034](docs/defect-npu-spark-b12034.md)) | the App auto-falls back to 512; use CUDA for long context (99.2 t/s measured) |
| Qwen3-4B | 🟡 **ctx≤512 only** | tg 8.15 t/s (10.82 with KV_HOST_WRITE=1, +33%, but banned from production until the text gate passes); **>512 first-run UNINITIALIZED** — 2026-11-08 bench: ctx2176 compile 39 s passes, execution does not fit | same as above |
| NeoHorse-1 4B | ⬜ **reserved, unmeasured** | no measured numbers, no preset conclusions; the generic 4B admission takes over | annotate after measurement |
| Qwen3.5-4B / 2B | ❌ **banned** | the GatedDeltaNet fused op serializes with a custom opset and dies at driver-VCL deserialization (compile time); the 5540-driver decode DEVICE_LOST is a final driver/hardware-level verdict ([defect-npu-qwen35-b12034](docs/defect-npu-qwen35-b12034.md)) | CUDA/Vulkan (the qwen3.5-4b-gpu preset passed first real-hardware verification) |
| MiniCPM5-2B | ❌ **banned** | only 1 of 6 matrix recipe points functionally complete (ctx512 @ 2.0 t/s = 1/10 of the healthy line; a thinking model burns 96 s+ per CoT round; the DDL fallback arm is void too; [defect-npu-minicpm5-b12034](docs/defect-npu-minicpm5-b12034.md)) | CUDA/Vulkan |

**The 4B line's "usable first" fallback (2026-11-09)**: global ctx defaults to 4096 and can be
dragged to 16K, but the 4B measured envelope on the NPU is 512. The App **no longer refuses to
load** — the gateway automatically converges the requested ctx to the measured safe tier and keeps
loading (a machine that never measured converges to 512; a machine that measured a higher tier
converges to that tier), ℹ️ logged; the model is usable first. For longer context, install a
CUDA/Vulkan engine (Settings → engine management; 4B measured 88–99 t/s). Models without a measured
safe tier (Qwen3.5 / MiniCPM5) keep the hard reject + reroute suggestion — no pretending.

**Generation criteria**: every number above comes from **one single machine**, NPU 3720 (Ultra
gen 1); Ultra gen 2 (3820) / gen 3 (4000 series) have **no machine and are unmeasured** — the App
self-adapts with "conservative start + measured climb on that machine"
([docs/npu-adaptation.md](docs/npu-adaptation.md)); do not extrapolate this table to other machines
before a gen-2/3 machine is in hand. Since 2026-12-26 a second target machine, the **228V**
(Ultra 5 228V / Arc 130V), carries the WangCai 2.0 dual-context campaign (the v0.2.0 line, a
different model family) — cross-era: its numbers and this table's never extrapolate onto each other
(discipline: cross-era comparisons look at magnitude only).

### Measured numbers

Intel Core Ultra 9 275HX · Intel AI Boost (NPU 3720) · 32 GB · OpenVINO 2026.4.1
LFM3-1.7B `Q4_K_M` (1049 MB) · 24 layers (13 gated short-conv, 5 sliding-window@256, 6 global) ·
`-fa 1 -np 1`

| Execution path | Prefill (`llama-bench pp512`) | Decode | Notes |
|---|---:|---:|---|
| `ggml` CPU reference (`-dev none`) | 570 t/s | 54.1 t/s | coherence reference (measured in the early `-r 1` era, not re-run under the new protocol) |
| OpenVINO · CPU device, dynamic graphs | 610 t/s | 21.7–29.2 t/s | coherent (same) |
| **OpenVINO · NPU device, static graphs** | **779 t/s** | **22.6 t/s (context-independent)** | 2026-11-04 performance round (`NPUW_FOLD=NO` default + P14a/b shared chains): pp512 +92%, pp2048 433 t/s (+52%), tg +61% vs the P11 baseline; warm blob, `-r 3` — see [docs/benchmarks.md](docs/benchmarks.md) |
| OpenVINO · NPU, first graph compile (cold) | — | — | under `FOLD=NO` cold compile is ~10× the old config (the blob cache absorbs it); the compile cache costs **~19 GB of disk per model/ctx shape on 4B** — reserve ≥20 GB; heavy compiles need ≥25 GB free physical RAM |

Two things worth stating plainly:

- **NPU prefill went from chasing to ahead**: pp512 779 t/s now passes both references (native 570 /
  OV-CPU 610 — those are early single-run measurements; a same-protocol re-run is pending), and decode
  at 22.6 t/s lands inside the lower edge of the OV-CPU band (21.7–29.2). The P11 per-node profile
  (MatMul is only 18–23% of a step) pins the bottleneck as op soup, not weight bandwidth — the P3
  "bandwidth floor, decode closed" verdict is falsified; the push continues along the profile
  (P14 series, HANDOFF 2026-11-04).
- **Short-prompt prompt-throughput on the NPU is meaningless as reported.** The static prefill graph
  is always 256 columns wide, so 4 useful tokens pay for 256 while llama.cpp reports useful tokens per
  second: the same 0.66 s chunk reads as ~6 t/s. Measure `pp512` or larger, or tune
  `GGML_OPENVINO_PREFILL_CHUNK_SIZE` to your prompt length. Arithmetic in
  [docs/benchmarks.md](docs/benchmarks.md).

Reproduce with [`tools/`](tools/README.md).

### Quick start

```powershell
# 1. toolchain: VS 2022 Build Tools (MSVC), CMake + Ninja, OpenVINO runtime (the PyPI wheel works)
pip download openvino==2026.4.1 --no-deps -d .\ovdl
Expand-Archive .\ovdl\openvino-2026.4.1-*.whl -DestinationPath .\ov     # → .\ov\openvino\cmake

# 2. get the engine: clone llama.cpp at the pinned commit and overlay src/ggml-openvino onto it
git clone https://github.com/liangjianzeng/WangCai
cd WangCai
tools\bootstrap.ps1

# 3. configure + build (Release, OpenVINO backend only)
tools\configure.ps1 -OpenVinoDir ..\ov\openvino\cmake
tools\build.ps1

# 4. get model weights (not shipped with git — use the official GGUF, see docs/getting-started.md)
hf download LiquidAI/LFM3-1.7B-GGUF --local-dir models   # or modelscope download

# 5. run on the NPU (one-shot, for verification)
$env:GGML_OPENVINO_DEVICE = 'NPU'
$env:GGML_OPENVINO_CACHE_DIR = 'D:\npu_cache'
src\llama\build\bin\llama-cli.exe -m models\LFM3-1.7B-Q4_K_M.gguf -c 1024 -fa 1 -dev OPENVINO3 -st -p 'Introduce the Great Wall in one sentence.'

# 6. interactive terminal chat (the 0.0.1-style text UI, this is what you use day to day)
tools\chat-npu.ps1 -Model models\LFM3-1.7B-Q4_K_M.gguf
#   > prompt loop; /exit quits, /clear resets, /regen repeats, /read feeds a file into context
```

Before starting, confirm the NPU is present: `Get-PnpDevice -Class ComputeAccelerator` should list
`Intel(R) AI Boost ... PCI\VEN_8086&DEV_AD1D` (hardware/driver requirements below).

#### Which run-line knobs are hard constraints

| Knob / env var | Why it is mandatory |
|---|---|
| `-dev OPENVINO3` | the OpenVINO backend's device number in llama.cpp (`--list-devices` to confirm) |
| `-fa 1` | `-fa 0` produces a V write-back shape the OpenVINO scatter lowering rejects |
| `-np 1` | the static path is single-sequence; `-np 2` errors out |
| `-st` (chat template) | raw continuation degrades any instruct model into repetition — on any backend |
| `GGML_OPENVINO_DEVICE=NPU` | selects the NPU over OpenVINO-CPU |
| `GGML_OPENVINO_CACHE_DIR` | persistent graph-compile cache (cold compile is ~10× the old config under `FOLD=NO`, absorbed by the blob cache); **separate per configuration** — a stale compiled graph silently wins otherwise; 4B costs ~19 GB per ctx shape, reserve ≥20 GB |
| `-c` (1.7B line) ≤ 8192 measured, 16K graph-level pass | decode speed is context-independent since the multi-extent decode graphs (c=8192 measured 14.1 t/s); **the 4B line has its own wall: ctx≤512 is the envelope** (>512 first-run UNINITIALIZED, chunk-independent) — see [NPU model support](#npu-model-support) |
| 4B models (NPU): `GGML_OPENVINO_PREFILL_CHUNK_SIZE=64` (short prompts) / `128` (long) | the 4B budget rule (BUDGET-TRACE verdict, HANDOFF 2026-11-02 late night): **the prefill graph (chunk) plus the LARGEST decode-level graph (level = KV row extent) must reside together**. chunk256 only fits decode level ≤512 (**ctx≤512 measured usable, pp +55–59%**); at ctx≥1024 the decode needs level ≥1024 → over budget (first-execute ZE append failure) — chat/server use 64/128. llama-bench's offline-stream decode mask never exceeds 256, so chunk256 is free there; 1.7B can use chunk256 at any ctx. Short-prompt first-token latency: chunk64 beats 128 by ~17%; below 32 the fixed overhead bites back. **P18 auto-upshift (2026-11-05)**: pinned at 128, prefill of 129–512 tokens auto-routes to a chunk256 graph (bench pp200 184.8 t/s vs the chunk128 model value ~127 = **+46%**); >512 stays at 128, unset keeps the 256 default — no more hand-tuning. **App side (2026-11-09) auto-fallback by envelope wall**: a 4B request with ctx>512 is auto-converged to the measured safe tier 512 (ℹ️ logged), no more refusing to load |

`llama-server.exe` builds too and serves an OpenAI-compatible HTTP API with the same env vars; the
`-c`/-fa/-np constraints are the same. **`--no-warmup` is a hard requirement on the server (P16,
2026-11-04)**: the startup warmup eval poisons the following NPUW compiles (`Model0_1` cascade; both
models are green on the server only with `--no-warmup`), and it does not warm the decode graphs
anyway (A/B: 2.7 s faster to first answer; HANDOFF 2026-11-03 P1 / 2026-11-04 P16). Bench/acceptance
llama-cli runs pass `--no-warmup` too, to keep measurements uncontaminated; interactive llama-cli
runs need not (the warmup hides in typing time). **The gateway/app side adds one warm-up request**:
right after the service is ready, fire a `max_tokens=1` chat completion (any short sentence from the
built-in context) to heat the first execution + decode graph compile + template path (~5 s,
one-off) — the user's first real question then lands on the ~4 s hot path (otherwise the first
question costs ~13 s, of which ~6 s are inherent llama/driver costs, HANDOFF 2026-11-03 P9).
Full details, expected first-run logs and the three classic pitfalls:
[docs/getting-started.md](docs/getting-started.md); every env var:
[docs/env-vars.md](docs/env-vars.md).

Models are **not distributed with this repository** (GGUF files run 1–2 GB, far beyond what git or LFS
should carry): just download the official GGUF (Hugging Face / ModelScope
`LiquidAI/LFM3-1.7B-GGUF`) — no conversion needed. Generating GGUF yourself is only worth it for a
quant the official release does not ship. Download commands, quant selection (Q8_0 is currently
blocked by the NPU host-memory budget) and verification: [docs/getting-started.md](docs/getting-started.md);
build details in [docs/build.md](docs/build.md).

<a id="fusion"></a>

## Core direction 2: NPU+GPU fusion inference (WangCai 2.0 · v0.2.0 · campaign in progress)

> In one line: **the iGPU runs the base full model; the NPU runs a trunk-only approximation that
> verifies drafts in parallel — hiding NPU compute inside the GPU decode window.**

### Campaign design: dual-context split-verify

On the 228V target machine (Ultra 5 228V / Arc 130V / 31.65 GiB), the same model — the repo's
`qwen4exp` line: GatedDeltaNet + HC + QSA indexer + PLE hybrid, MoE — runs in two contexts:

| Context | Device | Responsibility | Envelope |
|---|---|---|---|
| **base** | iGPU (Arc 130V) | full-model forward: draft generation + **final sampling** | shard1 measured 15.54 GB (mmap file-backed pages, evictable) |
| **verify** | NPU (AI Boost) | trunk-only approximation view: verifies the relative order of the GPU's draft tokens | HC=a view, 301 tensors / 1.772 GiB; NPU footprint 1814 MiB (pre-registered) |

Three semantic disciplines ([B-design doc §3.5](docs/证据_B设计文档_HC矛盾与handoff边界_2026-12-28.md),
Chinese):

- **trunk logits never enter the final token sampling** — verify only answers "is this draft line
  acceptable" (accept/reject and correction direction), never "what is the next word";
- the correct criterion is the **T1' decision-flip rate f** (false-reject + false-accept / total
  decisions), not top-1 agreement — trunk-only carries structural approximation error (MoE
  shared-only, K,V=0 degeneration, GDN beta=1 over-estimating state updates), so logits-level
  fidelity gates would misjudge a usable verify as unusable; the threshold first observes the
  distribution, then is back-derived from the benefit model, then set by a human gate;
- benefit model: per-step speculative net gain ≈ `E[accept] × T_decode − T_verify`; the NPU verify
  (~50–60 ms) must hide inside the GPU decode window (~56 ms) — **the winning margin is thin, but
  the direction is pinned by measurement** (2026-12-29 00:03 recalibration: the bandwidth hypothesis
  was falsified by the P11 profile; the variables became op/launch counts).

Why it must be self-built: official OpenVINO 2026.5 already ships NPU MoE/MTP, but qwen4exp's
GDN/HC/QSA/PLE are not on the list — the fusion line can only be walked through with this repo's
own ggml-openvino translation layer.

### Current position (2026-12-29 10:30 snapshot · H5C campaign npu12→59)

**Achieved (firsts in this repo)**: the trunk view (301 tensors, HC=a) on the 228V NPU — graph
translation fully clean (26,707 lines, 0 failed) → NPU compile prefill done → **prefill 23 tokens
really running** (npu50, split into 3 chunks) → **decode graphs translate+compile clean across all
4 chunks** (npu51–53). The front line moved from the 2026-12-28 noon stop-loss line ("hard crash
in the compile phase, 0 tokens") to the eve of execution.

**Main blocker (blob_load family)**: the decode NPUW blob load fails deterministically on chunk 3
(`Graph is unavailable`, compiled_model.cpp:67).

- nine config levers falsified in a row: fresh cache ×2 / FOLD / ubatch / DQ / FUNCALL_ASYNC /
  WEIGHTS_BANK_ALLOC / FUNCALL_FOR_ALL / cache-less cold compile (npu59); FOLD=YES bypasses the
  load but decode compilation then trips the unordered_map (collides with the old npu15 signature;
  the conflict is unresolved);
- the failure reproduces deterministically per chunk and is config-independent → the root cause
  looks increasingly like an **IR/graph-side structural problem** (same-family candidate as npu42's
  "pure-constant Result sink": a chunk-3 tail 4-token decode-IR-specific issue).

**Unresolved residuals**:

- "vector too long @create_infer_request" (the npu44–49 family) closed as **not-reproduced** — the
  graph change made it disappear; it was not fixed, and the root-cause footnote is missing
  (registered as a conditional residual risk, review R4);
- the il=36 warmup nondeterministic heap corruption is not yet burned (`--no-warmup` detour in
  place); trunk numerical correctness is unverified;
- **decode has never produced a token** — the numerical parity checks (T1'/T2/T3 three tiers) have
  not run, the benefit gate (T1 same-round timing / PROFILING=2 baseline) has not opened; optimistic
  estimates should be discounted (review R6).

### Next steps (review P0–P2)

1. **Static audit of the chunk-3 decode IR (top priority)** — after nine falsified config levers,
   the failure's determinism rises as config-independence grows; reuse the approach of
   [`tools/audit_ov_ir_zero_input.py`](tools/audit_ov_ir_zero_input.py) for a dedicated audit;
2. **compile-only prefill isolation** (a structural new lever) — confirm 3-chunk prefill
   end-to-end stability and narrow the failure surface to the decode blob-load path; it yields no
   tokens — diagnosis, not clearance;
3. **once decode emits tokens, parity before performance** — T1'/T2/T3 numerical parity → T1
   same-round timing + PROFILING=2 baseline → v(M) curve → pre-registered benefit gate (T0's
   kv-scatter dividend and the P14 chain-detach card are in hand);
4. engineering items: cache cleanup policy (ov_cache_npuw 81 GiB / h5a+h5b 26.4 GiB), archiving
   key run logs, status snapshot v4.

### Evidence and discipline

- **failure-signature ledger CSV**
  ([`docs/台账_H5C_NPU败相分类_2026-12-28.csv`](docs/台账_H5C_NPU败相分类_2026-12-28.csv), npu12–58):
  one lever per round + explicit FALSIFIED records, a traceable progression column — the discipline
  behind 47+ rounds that were not burned for nothing;
- **review report**
  ([`docs/复盘审查_npu加GPU_wangcai2.0_2026-12-29.md`](docs/复盘审查_npu加GPU_wangcai2.0_2026-12-29.md),
  Chinese): eight findings R1–R8 (R1 the solidification gap, closed by commit `2487678`), P0–P2
  next-step priorities, the npu59 closure increment;
- **cross-era discipline**: 228V target-machine numbers and 275HX main-line numbers compare by
  magnitude only — they never extrapolate onto each other;
- **solidification**: the overnight fix chain — 13 files +445/−87 plus 4 new ops
  (cont/cpy/gated_delta_net/reshape) — is in the repo, manifest re-hashed: "an entire night's work
  no longer dangles in the working tree."

<a id="wangcai-assistant"></a>

## Auxiliary product directions: the on-device assistant "WangCai"

> **Positioning**: the two core directions (Intel NPU pure inference / NPU+GPU fusion) are the
> project's research main line; the assistant shell, agent, image/music generation and the Linux
> remote shell are **productization auxiliary lines** built on top of the engine — the NPU engine is
> the assistant's low-power heart. This section keeps only a status quick view; item-by-item detail
> and evidence live in [CHANGELOG.md](CHANGELOG.md).

**The assistant shell in one line (v0.0.2 M1–M4 · v0.0.6)**: `app/` Flutter Windows desktop shell
(TongYi-Lite Dart vendored at the same paths, fork ledger `app/UPSTREAM.md`) + llama-server
subprocess gateway; NPU / CUDA / Vulkan / remote four-engine routing (speed-first / NPU-first /
auto·unplugged-NPU-weighted), tray residency + power awareness + HKCU autostart, agent `--jinja`
tool-calling regression (tools 200, agent c4096), portable zip + Inno Setup installer. Full design
— including the three-layer structure and the Android → Windows porting judgement (~90% of the Dart
side reusable; the 3887-line JNI C++ core extracted into a platform-neutral C ABI):
[docs/assistant-v0.0.2-design.md](docs/assistant-v0.0.2-design.md).

**Multimodal productization (image / music generation, both measured and closed)**:

- **Image generation (integrated 2026-11-10 · main-line upgrade 11-12/13)**: a deterministic 🎨
  chip / `/image <prompt>` command in the chat area + the agent `generate_image` tool; the primary
  path is the `tools/imagegen-server` 8899 shell, "one instance, three roles" (image generation /
  prompt expansion / light chat share one resident Qwen3-VL), with an expansion confirmation card
  (editable / use original / re-expand; auto-direct-send on failure — never blocking). Primary
  recipe `QI_TE_INT4=1` (TE nf4 6.3G + DiT 5.4G + VAE, peak 13.9G): **1024² back-to-back 37–39 s
  per image** (5060Ti measured). Vision DoD achieved (SmolVLM2 + CUDA engine, 20 s; after the NPU
  vision engine fix, image-carrying runs pass E2E on all three lines).
- **Music generation (2026-11-16, ACE-Step 1.5)**: the `tools/musicgen-server` :8900 launch shell
  talks straight to ACE-Step 1.5 (MIT, lyrics-music-vocal in one model, zero endpoint
  reimplementation) — "/song <description>" expansion confirmation card (style+lyrics editable) →
  song → in-bubble player. **A 120 s Chinese-lyric full song in ~100 s**, GPU 5.9G resident
  (5060Ti measured); mutually exclusive with the image-gen stack on a shared 16GB card — stagger.

**App model list**: the NPU preset area holds 8 presets + catalog download addresses — the two LFM3
flagship lines are healthy, the 4B line auto-falls back to ctx≤512, Qwen3.5/MiniCPM5 are
hard-rejected with a reroute suggestion; see [NPU model support](#npu-model-support).

### Download (Windows / Linux)

Current **0.0.6** (repackaged 2026-11-11; six artifacts for Windows/Linux), from
[GitHub Releases](https://github.com/liangjianzeng/WangCai/releases/latest): **Setup.exe**
(68 MB, per-user install without admin; shell + WangCai NPU engine + OpenVINO runtime bundled) /
**portable.zip** (109 MB, unpack and run) / **linux-amd64 & arm64 deb + tar.gz** (Debian 10 glibc
2.28 chroot baseline — runs on UOS/Deepin and other older distros behind a readelf version gate;
DGX Spark ARM64 native build). Artifact list, sha256 and self-build (one WSL script / DGX Spark
native): [packaging/README.md](packaging/README.md).

First thing after install (Windows): Settings → models → download **LFM3-1.7B** to start (the NPU
flagship line, healthy at all ctx); 4B agent models also work — on the NPU they carry only the
ctx≤512 measured envelope and the App auto-converges. Image/music servers start with
`tools\imagegen-server\start.ps1 -DitGguf <local DiT GGUF>` / `tools\musicgen-server\start.ps1`,
then fill the matching base URL under Settings → API (see
[tools/imagegen-server/README](tools/imagegen-server/README.md),
[tools/musicgen-server/README](tools/musicgen-server/README.md); ⚠️ image/music generation are
mutually exclusive on a shared 16GB card — stagger). Hardware floor:
[hardware requirements](#hardware-requirements).

> CUDA / Vulkan engines are not distributed with the installer — download them in-app from the
> engine store; the NPU engine and OpenVINO runtime always ship with the package.

### Linux desktop: form and limits

The Linux side and the Windows side share **one Dart codebase**; every difference comes from
platform guards (2026-11-10 first-round verification on Ubuntu 22.04/WSLg). **In one line: on
Linux WangCai is a desktop agent shell that plugs into the AI compute on your LAN** —

- ❌ **Local NPU inference is unavailable**: `llama-server` (the ggml-openvino/NPU backend) is a
  Windows build and the Intel AI Boost plugin is Windows-only; local CUDA / Vulkan engines are
  Windows binaries too. **The main plan = remote engines**: point the settings page at a
  LAN/remote llama.cpp / vLLM / OpenAI-compatible HTTP address (SSH-tunnel forms included); image
  generation points at the LAN Windows-side service.
- ✅ **Same behavior as Windows**: agent tools/sessions/todos/plans, web search (pure Dart), Edge
  TTS; the image clipboard needs xclip/wl-clipboard (declared as deb dependencies).
- ⚠️ **Degraded / not provided**: tray and close-window residency (Windows-only — closing the
  window exits on Linux), registry-style autostart (the deb ships a `.desktop` entry); local ASR
  unverified; API keys go through libsecret, falling back to a plaintext file when no secret
  service exists (fail-open by design — mind public machines).

## Roadmap

### Core direction (engine research line)

- **Phase 0** pure-NPU engine (LFM3 text path): ✅ done (closed in v0.0.1; audio/vision engine-level
  end-to-end — see [core direction 1](#npu)).
- **Phase 1** move the engine into the service layer: 🟡 landed in v0.0.2 as a **llama-server
  subprocess gateway** (single point of platform branching); the direct C ABI link stays a parallel
  line — once mature it replaces the transport and the shell does not notice.
- **v0.2.0 fusion line** NPU+GPU dual-context split-verify: 🟡 **campaign in progress** — prefill
  really running / decode compiling clean / main blocker blob loading; next = chunk-3 decode IR
  static audit → numerical parity → pre-registered benefit gate (see
  [core direction 2](#fusion)).
- **Phase 4** measured low power + power-aware scheduling policy: ⬜ not started (needs a
  battery-backed machine or an external power meter).

### Auxiliary line (assistant product)

- **Phase 2** the app runs on Windows: ✅ v0.0.2 M1–M4 complete (NPU/CUDA/Vulkan/remote DoD four
  lines, tray residency, three routing tiers, agent regression, portable zip + Inno Setup
  installer; ⬜ clean-machine verification pending, manual).
- **Phase 3** modalities end to end: 🟡 vision DoD achieved; after the NPU vision engine fix,
  image-carrying runs pass E2E on all three lines (leftover: large-image first compile ≈7 min, see
  defect-npu-mtmd); speech pipelines vendored, reworked in v0.0.6 (M0–M3) and merged.

Build and install: `packaging/build-installer.ps1` (portable zip without Inno; with Inno Setup 6
the `Setup.exe` is produced too) — package contents and the clean-machine checklist in
[packaging/README.md](packaging/README.md).

## Repository layout

```
src/ggml-openvino/    the engine itself: the ggml OpenVINO backend (upstream + WangCai changes)
app/                  the assistant's Flutter Windows shell (auxiliary product line; fork ledger app/UPSTREAM.md)
packaging/            packaging: build-installer.ps1 (portable zip + Inno Setup script) + package notes
patches/              the same change as a reviewable patch, with per-hunk notes
tools/                bootstrap / configure / build / run-npu / npu-sweep / compare-tensors / top-token;
                      fusion line: ov_ir_probe / audit_ov_ir_zero_input / manual compile-link recipes
docs/                 getting started, build, architecture, NPU internals, env vars, benchmarks,
                      status, troubleshooting, roadmap, assistant design, fusion-line evidence chain
                      (budget/decision tables, B-design) with the review report and failure ledger
prompts/              sample prompts (UTF-8)
src/llama/            vendored llama.cpp (git-ignored, produced by bootstrap)
```

## Documentation

| Document | What it answers |
|---|---|
| [Getting started](docs/getting-started.md) | hardware, model files, first NPU run |
| [Build from source](docs/build.md) | toolchain, OpenVINO dev files, the CL-header problem |
| [Architecture](docs/architecture.md) | how a ggml cgraph becomes a static NPU graph |
| [NPU internals](docs/npu-internals.md) | the hard parts: static shapes, KV rings, conv state, NPUW |
| [Environment variables](docs/env-vars.md) | upstream knobs + the ones WangCai adds |
| [Benchmarks](docs/benchmarks.md) | numbers, how they were taken, what they do *not* prove |
| [Status](docs/status.md) | what works today, with the command that proves it |
| [Troubleshooting](docs/troubleshooting.md) | every error we hit and how it was resolved |
| [Roadmap](docs/roadmap.md) | accuracy first, then throughput, then omni modalities |
| [Assistant v0.0.2 design](docs/assistant-v0.0.2-design.md) | shell architecture, engine registry, routing, M1–M4 DoD (auxiliary line) |
| [Image-gen integration plan](docs/image-gen-integration-plan.md) | Unsloth Studio client side: dual entry points, remote addressing, acceptance (auxiliary line) |
| [Fusion-line B-design](docs/证据_B设计文档_HC矛盾与handoff边界_2026-12-28.md) | trunk-only verify semantics, the T1' decision-flip criterion, the three-tier parity plan (core direction 2; Chinese) |
| [WangCai 2.0 review report](docs/复盘审查_npu加GPU_wangcai2.0_2026-12-29.md) | fusion campaign timeline, technical position, findings R1–R8, next steps (v0.2.0 in progress; Chinese) |

## Hardware requirements

| | |
|---|---|
| SoC | Intel Core Ultra (Series 1/2) with `Intel(R) AI Boost` — `PCI\VEN_8086&DEV_AD1D` class device |
| Driver | Intel NPU driver matching the installed OpenVINO release |
| OS | Windows 10/11 — the constraints in this table are for the **local NPU line**; the Linux desktop shell is a remote client form (Ubuntu 22.04-family x64/ARM64, WSLg-verified — see the Linux section above) |
| RAM | ≥ 8 GB free per 2 GB of model; 16 GB comfortable for 1–4 B models; **heavy NPU cold compiles need ≥25 GB free physical** (insufficient free memory shows up as a silent compile hang — P14 lesson) |
| Disk | compile cache is per model × ctx shape — ~19 GB per set measured on 4B: **reserve ≥20 GB per model per ctx** when packaging/deploying |
| Fusion line (v0.2.0, in progress) | also needs an Intel iGPU (Arc 130V on the target machine): the GPU base full model (shard1 measured 15.54 GB) and the NPU trunk view (1.77 GiB) resident together |

## Version history

Item-by-item detail and evidence links in [CHANGELOG.md](CHANGELOG.md) (Keep a Changelog format;
dates in the Unreleased section are "the date the change was verified on hardware").

| Version | Date | Highlights |
|---|---|---|
| **0.2.0 (campaign in progress)** | 2026-12-26 → 12-29 | **WangCai 2.0 · NPU+GPU fusion (core direction 2)**: 13-item plan-review rectification closed → canary pure-NPU first green → H5-B trunk-only graph first walk-through (HC=a 301-tensor view, 1.772 GiB) → **H5C failure-signature campaign npu12→59** (47+ rounds, one-lever discipline): prefill really runs on the NPU for the first time, decode compiles clean on all chunks, the CONT/rms_norm/GDN_REF/fill token-axis families pinned one by one, the npu42 pure-constant Result-sink root cause settled; main blocker narrowed to the decode blob load on chunk 3 (nine config levers falsified, turning to IR static audit). The overnight fix chain — 13 files +445/−87 plus 4 new ops (cont/cpy/gated_delta_net/reshape) — solidified into the repo; the review report (R1–R8) and failure ledger CSV archived; the B-design doc gained §3.5 (verify criterion → T1' decision-flip rate); 4 tools (IR static audit / IR probe / manual compile-link recipes). ⚠️ not closed: decode has not emitted a token, the benefit gate has not opened, "vector too long" awaits its root-cause footnote |
| Unreleased | 2026-11-09 → 11-12 | **Image generation** (🎨 chip / `/image` + the agent `generate_image`, Unsloth Studio direct, Win/Linux dual-end), **the Linux packaging chain** (deb + tar.gz, x64/ARM64, CJK/emoji fonts and window-icon gap fills), **4B fallback admission** (problem models auto-converge to the measured safe tier — usable first), SearXNG config folding, **the three-layer fresh-install boot-spinner fix + Linux data-home XDG-ification**, **the Debian 10/UOS-compatible build channel** (buster chroot + readelf version gate); **2026-11-11 six-artifact repackage** — all of the above folded into the 0.0.6 artifacts (2 Windows + 4 Linux); **2026-11-12 image-gen main-line upgrade** — the 8899 shell "one instance, three roles" (`/v1/chat/completions` shares one resident Qwen3-VL with image generation) + **the prompt-expansion confirmation flow** (editable card / use original / re-expand; auto-direct-send on failure — never blocking). Item by item in the [CHANGELOG.md](CHANGELOG.md) Unreleased section |
| [0.0.6](CHANGELOG.md) | 2026-11-07 → 11-08 | **Installed-build engine root-cause fixes** (engines.json "cache must not seize power" + PATH-prepend rebuild fixing "NPU engine unavailable", exit c000041d/WER stall fix, the `app.log` black-box log); **the 4B re-evaluation round** (Qwen3-4B's "1.3 t/s" overturned to the bench-envelope 8.15/10.82, the ctx>512 envelope wall measured and pinned, the P14e lever cross-model transfer +33%); folding in the 2026-11-05→07 batch: **NPU generation self-adaptation** (gen 1/2/3 detection + clamp chain + measured climb), **speech ASR&TTS rework M0–M3**, **the two-tier routing system**, **the NPU vision engine fix**, **the 4B admission tightening family** (Spark deep-context block / Qwen3.5 compile ban / MiniCPM5 ban), **the model-list expansion** (neohorse-1-4b / qwen3.5-2b + 6-preset download contracts) |
| [0.0.5](CHANGELOG.md) | 2026-11-05 (tagged 11-06) | engine-line merge closing: P15–P20 enrolled (`KV_HOST_WRITE` flip fix, chunk auto-upshift), the 16K deep-context preset, on-demand engine install switched to **zip streaming unpack** (fixing the CUDA 800MB+ download-complete-then-crash); sidebar always-visible narrowed |
| 0.0.4 | 2026-11-05 | **data-home unification** — four families into one at `%APPDATA%\WangCai` (6 migration-semantics cases); routing settled on **NPU-primary**; JSONL truth-source powered up (write-through + fast path); window geometry memory / single instance / hotkeys and other desktop basics; interaction de-phone-ified |
| 0.0.3 | 2026-11-04 | **desktop independence Phase 0–4**: independent evolution away from upstream TongYi-Lite (full WangCai rebrand), project × workspace hierarchy + SQLite v7, engine-management rewrite (local registration + parameter priority chain + on-demand cuda/vulkan download), the `local_exec` desktop execution layer |
| 0.0.2 | 2026-11-03 | **the assistant shell M1–M4** (auxiliary line): Flutter shell + llama-server subprocess gateway, three engines (NPU/CUDA/Vulkan + remote) + binding-table measured t/s + three routing tiers, tray residency + HKCU autostart, vision DoD (SmolVLM2); **secondary target** Spark-X2.6-4B + Qwen3-4B end-to-end 3/3 (plus two cross-cutting defect fixes: u4 weights and f16 zero points) |
| 0.0.1 | 2026-10-31 | first version: **the NPU accuracy main defect root-caused and closed** — the static decode graph's RoPE cos/sin head-axis broadcast mis-tiled by NPUW's 1-token lowering; fixed with one explicit Concat tile in `rope.cpp`; instruction-following 3-question acceptance 3/3 (the full hunt in [docs/defect1-rootcause.md](docs/defect1-rootcause.md)) |

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). A repro report with a `GGML_OPENVINO_DUMP_BIN` capture and
a `tools/compare-tensors.ps1` output is worth more than a thousand "it doesn't work" issues.

Disproven hypotheses are welcome too — they go in [CHANGELOG.md](CHANGELOG.md), and they often save
the next person more time than a fix does.

## License

Apache-2.0 — see [LICENSE](LICENSE). Upstream llama.cpp (MIT) and OpenVINO (Apache-2.0) terms continue
to apply to their respective code.

## Acknowledgements

The ggml-org llama.cpp maintainers, and the OpenVINO NPU team — the OpenVINO backend inside llama.cpp
is the reason this project is a patch set rather than a rewrite.