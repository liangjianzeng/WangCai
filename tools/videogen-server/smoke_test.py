# -*- coding: utf-8 -*-
"""契约冒烟（对运行中的 :8901 全链路走一遍；app 侧 VideoGenService 同形状）。

    python smoke_test.py                  # 默认 http://127.0.0.1:8901
    python smoke_test.py --base http://192.168.x.x:8901 --key sk-wc-xxx
    VIDEOGEN_FAKE=1 起服时本脚本无需 GPU 即可验协议五连。

检查面：health 形状（models_initialized 键存在）→ release_task 校验面
（坏 size 400 / 坏 bgm_path 400）→ 正常任务 → query_result 三态收敛 →
/v1/video 下载非空 → v2.1 §5.1 装配面：/assemble 校验（空片段/坏片段 400）
+ 裸名双片段装配闭环（+同机自造 mp3 走 BGM mux，缺 ffmpeg 自动降级仍收口）。
"""
from __future__ import annotations

import argparse
import json
import os
import sys
import time
import urllib.error
import urllib.request

BASE = "http://127.0.0.1:8901"
KEY = ""


def _req(method: str, path: str, body=None, timeout=30):
    req = urllib.request.Request(
        BASE + path,
        method=method,
        data=json.dumps(body).encode() if body is not None else None,
        headers={
            "Content-Type": "application/json",
            **({"Authorization": f"Bearer {KEY}"} if KEY else {}),
        },
    )
    with urllib.request.urlopen(req, timeout=timeout) as r:
        raw = r.read()
        if path.startswith("/v1/video"):
            return raw
        return json.loads(raw.decode("utf-8"))


def check(name: str, ok: bool, detail: str = "") -> bool:
    print(f"  [{'PASS' if ok else 'FAIL'}] {name}" + (f" — {detail}" if detail else ""))
    return ok


def _poll(task_id: str, timeout: int, interval: int = 3):
    """轮询到 status ∈ {1,2}；超时返回最后一条（可能 None/status=0）。"""
    deadline = time.time() + timeout
    entry = None
    while time.time() < deadline:
        time.sleep(interval)
        data = _req("POST", "/query_result", {"task_id_list": [task_id]})["data"]
        entry = data[0] if data else None
        if entry and entry.get("status") in (1, 2):
            break
    return entry


def _make_bgm():
    """同机自造 2s 正弦 mp3（绝对路径走 bgm 契约面）；非本机/缺 ffmpeg → None。"""
    if not any(h in BASE for h in ("127.0.0.1", "localhost", "::1")):
        return None
    import shutil
    import subprocess
    import tempfile

    exe = shutil.which("ffmpeg")
    if exe is None:
        try:
            import imageio_ffmpeg

            exe = imageio_ffmpeg.get_ffmpeg_exe()
        except Exception:
            return None
    out = os.path.join(tempfile.mkdtemp(prefix="wc-smoke-bgm-"), "bgm.mp3")
    try:
        subprocess.run(
            [exe, "-y", "-f", "lavfi",
             "-i", "sine=frequency=440:duration=2",
             "-c:a", "libmp3lame", out],
            check=True, capture_output=True, timeout=60,
        )
    except Exception:
        return None
    return out if os.path.exists(out) else None


def main() -> int:
    global BASE, KEY
    ap = argparse.ArgumentParser()
    ap.add_argument("--base", default=BASE)
    ap.add_argument("--key", default=KEY)
    ap.add_argument("--model", default="ltx-video-2b")
    ap.add_argument("--timeout", type=int, default=900)
    args = ap.parse_args()
    BASE = args.base.rstrip("/")
    KEY = args.key

    print(f"[smoke] {BASE} model={args.model}")
    ok = True

    h = _req("GET", "/health", timeout=10)["data"]
    ok &= check("health 形状", h.get("status") == "ok" and "models_initialized" in h,
                f"loaded={h.get('loaded_model','')} init={h.get('models_initialized')}")

    try:
        _req("POST", "/release_task", {"prompt": "x", "size": "999x999"})
        ok &= check("坏 size 拒绝", False, "竟然收下了")
    except urllib.error.HTTPError as e:
        ok &= check("坏 size 拒绝(400)", e.code == 400)

    try:
        _req("POST", "/release_task", {
            "prompt": "x", "duration": 3, "size": "512x512", "fps": 16,
            "bgm_path": "C:/definitely/not/here.mp3",
        })
        ok &= check("坏 bgm_path 拒绝", False, "竟然收下了")
    except urllib.error.HTTPError as e:
        ok &= check("坏 bgm_path 拒绝(400)", e.code == 400)

    r = _req("POST", "/release_task", {
        "model": args.model,
        "prompt": "一只柴犬在樱花树下打盹，镜头缓慢推近",
        "duration": 3, "size": "512x512", "fps": 16, "batch_size": 1,
        "use_random_seed": False, "seed": 1234,
    })
    task_id = r.get("data", {}).get("task_id", "")
    ok &= check("release_task 回 task_id", bool(task_id), task_id)

    entry = _poll(task_id, args.timeout)
    ok &= check("任务收敛 status=1", bool(entry) and entry.get("status") == 1,
                f"status={entry.get('status') if entry else None}")
    if not ok:
        return 1

    item = json.loads(entry["result"])[0]
    ok &= check("seed 回声", str(item.get("seed_value")) == "1234", str(item.get("seed_value")))
    raw = _req("GET", item["file"], timeout=120)
    ok &= check("视频下载非空", len(raw) > 1024, f"{len(raw)} bytes")

    # ---- v2.1 §5.1 /assemble 契约面 ----
    try:
        _req("POST", "/assemble", {"clip_paths": []})
        ok &= check("assemble 空片段拒绝", False, "竟然收下了")
    except urllib.error.HTTPError as e:
        ok &= check("assemble 空片段拒绝(400)", e.code == 400)

    try:
        _req("POST", "/assemble", {"clip_paths": ["vid-nonexistent.mp4"]})
        ok &= check("assemble 坏片段拒绝", False, "竟然收下了")
    except urllib.error.HTTPError as e:
        ok &= check("assemble 坏片段拒绝(400)", e.code == 400)

    # 闭环：刚才任务的裸名当两段 clip（_resolve_media 走 OUT_DIR 解析）。
    bare = item["file"].rsplit("/", 1)[-1]
    bgm_abs = _make_bgm()
    r = _req("POST", "/assemble", {
        "clip_paths": [bare, bare],
        "bgm_path": bgm_abs or "",
        "fade_sec": 1,
    })
    aid = r.get("data", {}).get("task_id", "")
    ok &= check("assemble 回 task_id", bool(aid), aid)
    if aid:
        aentry = _poll(aid, min(args.timeout, 300))
        done = bool(aentry) and aentry.get("status") == 1
        ok &= check("assemble 收敛 status=1", done,
                    f"status={aentry.get('status') if aentry else None}")
        if done:
            aitem = json.loads(aentry["result"])[0]
            araw = _req("GET", aitem["file"], timeout=120)
            ok &= check("MV 成片下载非空", len(araw) > 1024,
                        f"{len(araw)} bytes bgm={'y' if bgm_abs else 'n'}"
                        f" metas={aitem.get('metas', {}).get('kind')}")

    print("[smoke]", "全部通过" if ok else "存在失败项")
    return 0 if ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
