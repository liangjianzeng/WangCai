# -*- coding: utf-8 -*-
"""XL turbo(4B DiT) 对照生成 —— 对 turbo E1-E5 的质量升级验证。

口径:
  X1 steps=8, thinking=F  —— XL turbo 官方配方(8 步蒸馏 no CFG),A/B 胜出旋钮
                             (关 thinking + vocal prompting)全带上
  X2 steps=8, thinking=T  —— XL + LM 规划(turbo 上 thinking 是重复感嫌疑,
                             XL 换架构后单独验证一次)
歌词/时长与 E 组完全一致,听感可横向对比。
"""
import json
import os
import time
import urllib.request

BASE = "http://127.0.0.1:8900"
OUT_DIR = r"E:\DTXY\WangCai\tools\musicgen-server\ab_results"

LYRICS = "[Verse]\n旺财旺财 小小柴犬\n尾巴摇摇 迎接每一天\n\n[Chorus]\n旺财旺财 快乐无边\n陪你走过 四季变换"
PROMPT_VOCAL = "温暖的中文女声民谣,咬字清晰的人声,木吉他+口琴伴奏,治愈系,女声演唱"

CONFIGS = [
    ("X1_xl_s8_F", 8, False),
    ("X2_xl_s8_T", 8, True),
]


def post(path, body, timeout=60):
    r = urllib.request.Request(BASE + path, data=json.dumps(body).encode(),
                               headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(r, timeout=timeout) as resp:
        return json.loads(resp.read())


def get_audio(file_url, out_path):
    absolute = file_url if file_url.startswith("http") else BASE + ("" if file_url.startswith("/") else "/") + file_url
    with urllib.request.urlopen(absolute, timeout=120) as resp:
        data = resp.read()
    with open(out_path, "wb") as f:
        f.write(data)
    return len(data)


def wait_health():
    print("[wait] /health …", flush=True)
    for _ in range(180):
        try:
            with urllib.request.urlopen(BASE + "/health", timeout=3) as resp:
                d = json.loads(resp.read())
            if d.get("data", {}).get("status") == "ok":
                return
        except Exception:
            pass
        time.sleep(5)
    raise SystemExit("health 3 分钟未就绪")


os.makedirs(OUT_DIR, exist_ok=True)
wait_health()
summary = []
for name, steps, thinking in CONFIGS:
    body = {
        "prompt": PROMPT_VOCAL,
        "lyrics": LYRICS,
        "vocal_language": "zh",
        "thinking": thinking,
        "audio_format": "mp3",
        "audio_duration": 60,
        "batch_size": 1,
        "inference_steps": steps,
    }
    t0 = time.time()
    d = post("/release_task", body)
    task = d["data"]["task_id"]
    print(f"[{name}] task={task} (首曲含 XL 权重装载,耐心) …", flush=True)
    result = None
    while time.time() - t0 < 1200:
        time.sleep(5)
        d = post("/query_result", {"task_id_list": [task]}, timeout=30)
        entries = d.get("data") or []
        if not entries:
            continue
        st = entries[0].get("status")
        if st in (1, 2):
            result = json.loads(entries[0].get("result") or "[]")[0] if st == 1 else None
            break
    wall = time.time() - t0
    if result and result.get("file"):
        out = os.path.join(OUT_DIR, f"{name}.mp3")
        size = get_audio(result["file"], out)
        print(f"[{name}] OK {wall:.0f}s -> {out} ({size/1024:.0f}KB)", flush=True)
        summary.append((name, f"{wall:.0f}s", f"{size/1024:.0f}KB"))
    else:
        print(f"[{name}] FAILED status={entries[0].get('status') if entries else '?'} ({wall:.0f}s)", flush=True)
        summary.append((name, f"{wall:.0f}s", "FAILED"))

print("\n==== XL 对照汇总(试听 ab_results/) ====")
for row in summary:
    print(" | ".join(row))
