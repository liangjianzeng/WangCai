# -*- coding: utf-8 -*-
"""videogen-server：王财创作工坊视频壳（docs/creation-workshop-plan.md §5.1，2026-11-16）。

FastAPI 单进程，端口 8901。协议刻意复刻 ACE-Step 的**异步三步**
（app 侧 VideoGenService 即按此写死）：

    POST /release_task   {model?, prompt, image_path?, duration, size, fps,
                          batch_size, seed?, use_random_seed?, bgm_path?}
                      -> {code:0, data:{task_id}}
    POST /query_result {task_id_list:[id]}
                      -> {code:0, data:[{status:0|1|2, result:"[{file,
                          seed_value, metas, status}]"}]}
    POST /assemble     {clip_paths:[path|vid-*.mp4], bgm_path?, fade_sec?}
                      -> {code:0, data:{task_id}}   # MV 成片：ffmpeg concat
                         # (+bgm mux，缺 ffmpeg 降级首片段)；同 query_result
    GET  /v1/video/<name>  -> video/mp4 bytes
    GET  /health       -> {code:0, data:{status:'ok', models_initialized,
                          loaded_model}}            # 免鉴权（EngineBar 探测）
    GET  /v1/models    -> {code:0, data:[model_id]}  # 鉴权

纪律（与 musicgen/imagegen 壳同源）：
- 单 worker 串行队列——16GB 单卡显存互斥的根防线，队列满回 429；
- 鉴权：VIDEOGEN_API_KEY 设置才校验（Bearer），/health 永远免鉴权；
- /health 的 status 永远 'ok'（能答即活），装载真判据看 models_initialized；
- VIDEOGEN_FAKE=1 走假出片（写占位 mp4），供无 torch 环境验契约与 smoke。

模型档（README 模型表为唯一口径）：
- ltx-video-2b   LTX-Video 2B（默认，16GB 快档）
- wan-t2v-1.3b / wan-i2v-1.3b  Wan2.1 1.3B（16GB 备选/首帧）
- wan-t2v-14b    Wan2.1 14B（DGX Spark 128GB 质量档）
"""
from __future__ import annotations

import json
import os
import queue
import shutil
import subprocess
import threading
import time
import uuid
from pathlib import Path

from fastapi import Depends, FastAPI, Header, HTTPException
from fastapi.responses import FileResponse, JSONResponse

APP_DIR = Path(__file__).resolve().parent
PORT = int(os.environ.get("VIDEOGEN_PORT", "8901"))
API_KEY = os.environ.get("VIDEOGEN_API_KEY", "").strip()
MODELS_DIR = Path(
    os.environ.get("VIDEOGEN_MODELS_DIR", str(APP_DIR / "models"))
)
OUT_DIR = Path(os.environ.get("VIDEOGEN_OUT_DIR", str(APP_DIR / "out")))
FAKE = os.environ.get("VIDEOGEN_FAKE", "") == "1"
DEVICE = os.environ.get("VIDEOGEN_DEVICE", "cuda")
MAX_QUEUE = int(os.environ.get("VIDEOGEN_MAX_QUEUE", "8"))

# 档位白名单（app 侧 kVideoGenSizes/kVideoGenDurations 同口径；越界 400）。
SIZES = {"512x512", "480x832", "832x480", "768x768"}
DURATIONS = {3, 5, 8}

MODEL_CHOICES = {
    "ltx-video-2b": {"repo": "Lightricks/LTX-Video", "kind": "ltx-t2v"},
    "wan-t2v-1.3b": {"repo": "Wan-AI/Wan2.1-T2V-1.3B-diffusers", "kind": "wan-t2v"},
    "wan-i2v-1.3b": {"repo": "Wan-AI/Wan2.1-I2V-14B-480P-diffusers", "kind": "wan-i2v"},
    "wan-t2v-14b": {"repo": "Wan-AI/Wan2.1-T2V-14B-diffusers", "kind": "wan-t2v"},
}
DEFAULT_MODEL = "ltx-video-2b"

app = FastAPI(title="videogen-server", version="0.1.0")

# ---------------------------------------------------------------- 任务表
_tasks: dict[str, dict] = {}
_tasks_lock = threading.Lock()
_q: queue.Queue[str] = queue.Queue()
_worker: threading.Thread | None = None
_loaded: dict = {"model": "", "initialized": False}


def _require_key(authorization: str | None = Header(default=None)) -> None:
    if not API_KEY:
        return
    if authorization != f"Bearer {API_KEY}":
        raise HTTPException(status_code=401, detail="invalid api key")


def _num_frames(duration: int, fps: int, kind: str) -> int:
    """帧数对齐：LTX 8n+1、Wan 4n+1（模型硬约束，就近取整）。"""
    target = max(fps + 1, duration * fps + 1)
    step = 8 if kind == "ltx-t2v" else 4
    n = round((target - 1) / step) * step + 1
    return max(step + 1, n)


def _ffmpeg_exe() -> str | None:
    """ffmpeg 定位三档：PATH → imageio-ffmpeg 自带二进制 → None。

    2026-11-16 smoke 实锤：裸 "ffmpeg" 在无 PATH 环境 FileNotFoundError 直接
    击穿任务面——兜底必须把异常吞在生成层，BGM/装配同理绝不炸任务。
    """
    exe = shutil.which("ffmpeg")
    if exe is None:
        try:
            import imageio_ffmpeg

            exe = imageio_ffmpeg.get_ffmpeg_exe()
        except Exception:  # noqa: BLE001 - 没装就 None，调用侧降级
            exe = None
    return exe


def _ffprobe_exe(ffmpeg: str | None) -> str | None:
    """ffprobe 定位（imageio 自带二进制旁挂探测；拿不到返回 None）。"""
    ff = shutil.which("ffprobe")
    if ff is None and ffmpeg:
        cand = os.path.join(
            os.path.dirname(ffmpeg),
            "ffprobe.exe" if os.name == "nt" else "ffprobe",
        )
        ff = cand if os.path.exists(cand) else None
    return ff


def _probe_duration(exe: str | None, media: Path) -> float | None:
    if not exe:
        return None
    try:
        r = subprocess.run(
            [
                exe, "-v", "error", "-show_entries", "format=duration",
                "-of", "default=noprint_wrappers=1:nokey=1", str(media),
            ],
            capture_output=True, text=True, check=True, timeout=30,
        )
        return float(r.stdout.strip())
    except Exception:  # noqa: BLE001 - 探测失败按未知处理
        return None


def _mux_bgm(video: Path, bgm: str, fade_sec: int = 2) -> Path:
    """成片合乐（v2.1 §5.1：ffmpeg 全放壳端，app 零携带）。

    循环配乐对齐片长（-stream_loop -1 + -shortest），两端 afade 淡入淡出；
    ffprobe 不可得时退「无淡变直混」，ffmpeg 不可得/失败退**无 BGM 成片**
    （原片返回——app 侧按无配乐完成处理，不炸任务）。
    """
    exe = _ffmpeg_exe()
    if exe is None:
        return video
    out = video.with_name(video.stem + "-bgm.mp4")
    fade = max(0, min(10, int(fade_sec)))
    dur = _probe_duration(_ffprobe_exe(exe), video)
    if dur is not None and fade > 0 and dur > 2 * fade:
        chain = (
            f"[1:a]aresample=async=1,"
            f"afade=t=in:st=0:d={fade},"
            f"afade=t=out:st={dur - fade:.3f}:d={fade}[a]"
        )
    else:
        chain = "[1:a]aresample=async=1[a]"
    cmd = [
        exe, "-y", "-i", str(video),
        "-stream_loop", "-1", "-i", bgm,
        "-filter_complex", chain,
        "-map", "0:v", "-map", "[a]",
        "-c:v", "copy", "-c:a", "aac", "-b:a", "160k",
        "-shortest", str(out),
    ]
    try:
        subprocess.run(cmd, check=True, capture_output=True, timeout=300)
        if out.exists() and out.stat().st_size > 0:
            return out
    except Exception:  # noqa: BLE001 - 合乐失败降级无 BGM 成片
        pass
    return video


def _resolve_media(p: str) -> Path | None:
    """clip/bgm 路径解析：绝对路径直用；裸 `vid-*.mp4` 名按 OUT_DIR 解析
    （同机 smoke/自家产物回填便利路）。越界形状返回 None。"""
    if not p:
        return None
    pp = Path(p)
    if pp.is_absolute() or str(pp) != p.strip():
        return pp if pp.exists() else None
    if "/" in p or "\\" in p:
        return None
    if p.startswith(("vid-", "mv-")):
        cand = OUT_DIR / p
        return cand if cand.exists() else None
    return None


def _assemble_video(task: dict) -> Path:
    """MV 装配（方案 §5.1/§11.2）：concat demuxer 串片段 → 可选合乐。

    -c copy 快路（同引擎同档产物天然兼容），失败退 libx264 重编码；ffmpeg
    全缺时退「复制首片段」（只验传输形状，fake/裸环境不炸契约面）。
    """
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    clips = [Path(c) for c in task["clips"]]
    exe = _ffmpeg_exe()
    out = OUT_DIR / f"vid-{task['id']}.mp4"
    if exe is None:
        out.write_bytes(clips[0].read_bytes())
    else:
        lst = OUT_DIR / f"list-{task['id']}.txt"
        lst.write_text(
            "".join(f"file '{c.as_posix()}'\n" for c in clips),
            encoding="utf-8",
        )
        copy_cmd = [
            exe, "-y", "-f", "concat", "-safe", "0", "-i", str(lst),
            "-c", "copy", str(out),
        ]
        r = subprocess.run(copy_cmd, capture_output=True, timeout=300)
        if r.returncode != 0 or not out.exists():
            re_cmd = [
                exe, "-y", "-f", "concat", "-safe", "0", "-i", str(lst),
                "-c:v", "libx264", "-preset", "veryfast", "-crf", "23",
                "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "128k",
                str(out),
            ]
            subprocess.run(re_cmd, check=True, capture_output=True,
                           timeout=600)
        lst.unlink(missing_ok=True)
    if task.get("bgm"):
        out = _mux_bgm(out, task["bgm"], task.get("fade", 2))
    return out


def _fake_video(task: dict) -> Path:
    """VIDEOGEN_FAKE=1：无 torch 契约自检用的最小 mp4（ffmpeg 生成一次缓存）。"""
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    cache = OUT_DIR / "_fake.mp4"
    if not cache.exists():
        exe = _ffmpeg_exe()
        if exe is not None:
            try:
                subprocess.run(
                    [
                        exe, "-y", "-f", "lavfi",
                        "-i", "testsrc=size=512x512:rate=16:duration=1",
                        "-pix_fmt", "yuv420p", str(cache),
                    ],
                    check=True,
                    capture_output=True,
                )
            except Exception:  # noqa: BLE001 - 生成失败退占位，不炸任务
                pass
        if not cache.exists():
            cache.write_bytes(b"\x00" * 4096)  # 无 ffmpeg 兜底（只验传输）
    out = OUT_DIR / f"vid-{task['id']}.mp4"
    out.write_bytes(cache.read_bytes())
    return out


def _real_video(task: dict) -> Path:
    """diffusers 真出片（首载惰性进 _loaded；串行 worker 内调用）。"""
    import torch
    from diffusers import (
        AutoencoderKLWan,
        FlowMatchEulerDiscreteScheduler,
        LTXPipeline,
        WanImageToVideoPipeline,
        WanPipeline,
    )
    from diffusers.utils import export_to_video
    from PIL import Image

    model = task["model"]
    spec = MODEL_CHOICES[model]
    repo_dir = MODELS_DIR / spec["repo"].replace("/", "--")
    if not repo_dir.exists():
        raise RuntimeError(
            f"模型未下载：{repo_dir}（先跑 download_models.py {model}）"
        )

    if _loaded.get("model") != model:
        _loaded.update({"model": "", "initialized": False})
        base = str(repo_dir)
        if spec["kind"] == "ltx-t2v":
            pipe = LTXPipeline.from_pretrained(base, torch_dtype=torch.bfloat16)
        elif spec["kind"] == "wan-i2v":
            pipe = WanImageToVideoPipeline.from_pretrained(
                base, torch_dtype=torch.bfloat16
            )
        else:
            pipe = WanPipeline.from_pretrained(base, torch_dtype=torch.bfloat16)
        pipe.enable_model_cpu_offload() if DEVICE == "cuda" else None
        if DEVICE != "cuda":
            pipe = pipe.to("cpu")
        _loaded["pipe"] = pipe
        _loaded["model"] = model
        _loaded["initialized"] = True

    pipe = _loaded["pipe"]
    w, h = (int(x) for x in task["size"].split("x"))
    frames = _num_frames(task["duration"], task["fps"], spec["kind"])
    seed = task["seed"]
    gen = torch.Generator(device="cpu").manual_seed(seed)
    common = dict(
        prompt=task["prompt"],
        num_frames=frames,
        height=h,
        width=w,
        guidance_scale=task.get("guidance", 4.0),
        num_inference_steps=task.get("steps", 30),
        generator=gen,
    )
    if spec["kind"] == "wan-i2v":
        image = Image.open(task["image_path"]).convert("RGB").resize((w, h))
        video = pipe(image=image, **common).frames[0]
    else:
        video = pipe(**common).frames[0]

    OUT_DIR.mkdir(parents=True, exist_ok=True)
    out = OUT_DIR / f"vid-{task['id']}.mp4"
    export_to_video(video, str(out), fps=task["fps"])
    del gen
    if torch.cuda.is_available():
        torch.cuda.empty_cache()
    return out


def _worker_loop() -> None:
    global _worker
    while True:
        task_id = _q.get()
        with _tasks_lock:
            task = _tasks.get(task_id)
        if task is None:
            continue
        task["started_at"] = time.time()
        try:
            if task.get("kind") == "assemble":
                path = _assemble_video(task)
                dur_probe = _probe_duration(_ffprobe_exe(_ffmpeg_exe()), path)
                metas = {
                    "duration": int(dur_probe) if dur_probe else task.get("duration", 0),
                    "fps": task.get("fps", 24),
                    "size": task.get("size", ""),
                    "model": "assemble",
                    "kind": "mv",
                    "ms": int((time.time() - task["started_at"]) * 1000),
                }
            else:
                path = _fake_video(task) if FAKE else _real_video(task)
                # BGM 合乐（release_task 带 bgm_path 时；失败降级无 BGM 成片）。
                if task.get("bgm_path"):
                    path = _mux_bgm(
                        path, task["bgm_path"], task.get("fade_sec", 2)
                    )
                metas = {
                    "duration": task["duration"],
                    "fps": task["fps"],
                    "size": task["size"],
                    "model": task["model"],
                    "ms": int((time.time() - task["started_at"]) * 1000),
                }
            with _tasks_lock:
                task.update(
                    {
                        "status": 1,
                        "file": f"/v1/video/{path.name}",
                        "metas": metas,
                    }
                )
        except Exception as exc:  # noqa: BLE001 —— 任务面全折算成 status=2
            print(f"[videogen] task {task_id} failed: {exc!r}", flush=True)
            with _tasks_lock:
                task.update({"status": 2, "error": str(exc)})
        finally:
            _q.task_done()


def _ensure_worker() -> None:
    global _worker
    if _worker is None or not _worker.is_alive():
        _worker = threading.Thread(target=_worker_loop, daemon=True)
        _worker.start()


# ---------------------------------------------------------------- 路由
@app.get("/health")
def health():
    return {
        "code": 0,
        "data": {
            "status": "ok",
            "models_initialized": bool(_loaded.get("initialized")),
            "loaded_model": _loaded.get("model", ""),
        },
    }


@app.get("/v1/models", dependencies=[Depends(_require_key)])
def models():
    # 形状按 app 侧 checkHealth 解析口径：data.models = [{id}]（裸字符串列表
    # 它不认——2026-11-16 单测对齐实锤）。
    return {
        "code": 0,
        "data": {"models": [{"id": m} for m in sorted(MODEL_CHOICES)]},
    }


@app.post("/release_task", dependencies=[Depends(_require_key)])
def release_task(body: dict):
    prompt = (body.get("prompt") or "").strip()
    if not prompt:
        raise HTTPException(status_code=400, detail="prompt required")
    size = body.get("size") or "832x480"
    if size not in SIZES:
        raise HTTPException(status_code=400, detail=f"size 需为 {sorted(SIZES)}")
    duration = int(body.get("duration") or 5)
    if duration not in DURATIONS:
        raise HTTPException(status_code=400, detail=f"duration 需为 {sorted(DURATIONS)}")
    fps = int(body.get("fps") or 16)
    if not 8 <= fps <= 30:
        fps = 16
    model = (body.get("model") or DEFAULT_MODEL).strip()
    if model not in MODEL_CHOICES:
        raise HTTPException(
            status_code=400, detail=f"model 需为 {sorted(MODEL_CHOICES)}"
        )
    image_path = (body.get("image_path") or "").strip()
    if MODEL_CHOICES[model]["kind"] == "wan-i2v" and not image_path:
        raise HTTPException(status_code=400, detail="wan-i2v 需要 image_path")
    if image_path and not Path(image_path).exists():
        raise HTTPException(status_code=400, detail=f"image_path 不存在: {image_path}")

    use_random = bool(body.get("use_random_seed", True))
    if use_random:
        seed = int(body.get("seed") or uuid.uuid4().int % (2**31))
    else:
        seed = int(body.get("seed") or 0)

    # BGM 合乐（方案 v2.1 §5.1：ffmpeg 全在壳端，失败降级无 BGM 成片）。
    bgm_path = (body.get("bgm_path") or "").strip()
    if bgm_path:
        resolved_bgm = _resolve_media(bgm_path)
        if resolved_bgm is None:
            raise HTTPException(
                status_code=400, detail=f"bgm_path 不存在: {bgm_path}"
            )
        bgm_path = str(resolved_bgm)

    if _q.qsize() >= MAX_QUEUE:
        raise HTTPException(status_code=429, detail="queue full")

    task_id = uuid.uuid4().hex[:16]
    task = {
        "id": task_id,
        "prompt": prompt,
        "model": model,
        "size": size,
        "duration": duration,
        "fps": fps,
        "seed": seed,
        "image_path": image_path,
        "bgm_path": bgm_path,
        "fade_sec": max(0, min(10, int(body.get("fade_sec") or 2))),
        "status": 0,
        "created_at": time.time(),
    }
    with _tasks_lock:
        _tasks[task_id] = task
    _ensure_worker()
    _q.put(task_id)
    return {"code": 0, "data": {"task_id": task_id}}


@app.post("/assemble", dependencies=[Depends(_require_key)])
def assemble(body: dict):
    """MV 拼接（方案 v2.1 §5.1）：片段顺序 concat（+可选配乐 mux）。

    与出片共用任务表/队列——显存与并发互斥由同一 worker 串行保证；
    产物 vid-<id>.mp4 走同样的 query_result + /v1/video/<name> 流。
    clip/bgm 允许绝对路径或 OUT_DIR 裸名（vid-/mv- 前缀，防穿越）。
    """
    clips = body.get("clip_paths") or []
    if not isinstance(clips, list) or not clips:
        raise HTTPException(
            status_code=400, detail="clip_paths required (非空数组)"
        )
    resolved = []
    for c in clips:
        r = _resolve_media(str(c))
        if r is None:
            raise HTTPException(status_code=400, detail=f"clip 不存在: {c}")
        resolved.append(str(r))
    bgm = (body.get("bgm_path") or "").strip()
    if bgm:
        rb = _resolve_media(bgm)
        if rb is None:
            raise HTTPException(status_code=400, detail=f"bgm_path 不存在: {bgm}")
        bgm = str(rb)

    if _q.qsize() >= MAX_QUEUE:
        raise HTTPException(status_code=429, detail="queue full")

    task_id = uuid.uuid4().hex[:16]
    task = {
        "id": task_id,
        "kind": "assemble",
        "clips": resolved,
        "bgm": bgm,
        "fade": max(0, min(10, int(body.get("fade_sec") or 2))),
        "prompt": (body.get("prompt") or "assemble").strip() or "assemble",
        "model": "assemble",
        "size": "",
        "duration": 0,
        "fps": 24,
        "seed": 0,
        "status": 0,
        "created_at": time.time(),
    }
    with _tasks_lock:
        _tasks[task_id] = task
    _ensure_worker()
    _q.put(task_id)
    return {"code": 0, "data": {"task_id": task_id}}


@app.post("/query_result", dependencies=[Depends(_require_key)])
def query_result(body: dict):
    ids = body.get("task_id_list") or []
    data = []
    with _tasks_lock:
        for tid in ids:
            task = _tasks.get(tid)
            if task is None:
                data.append({"status": 2, "result": ""})
                continue
            if task["status"] != 1:
                data.append({"status": task["status"], "result": ""})
                continue
            inner = [
                {
                    "file": task["file"],
                    "seed_value": str(task["seed"]),
                    "metas": task.get("metas", {}),
                    "status": 1,
                }
            ]
            data.append({"status": 1, "result": json.dumps(inner)})
    return {"code": 0, "data": data}


@app.get("/v1/video/{name}", dependencies=[Depends(_require_key)])
def get_video(name: str):
    # name 只允许自家产物形状（防穿越）。
    if "/" in name or "\\" in name or not name.startswith("vid-"):
        raise HTTPException(status_code=404, detail="not found")
    path = OUT_DIR / name
    if not path.exists():
        raise HTTPException(status_code=404, detail="not found")
    return FileResponse(str(path), media_type="video/mp4")


if __name__ == "__main__":
    import uvicorn

    print(
        f"[videogen] port={PORT} fake={FAKE} device={DEVICE} "
        f"models_dir={MODELS_DIR} auth={'on' if API_KEY else 'off'}",
        flush=True,
    )
    uvicorn.run(app, host="0.0.0.0", port=PORT)
