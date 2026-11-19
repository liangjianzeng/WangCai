# -*- coding: utf-8 -*-
"""口齿不清/重复 A/B 矩阵(60s 中文歌词歌 × 5 配置,顺序跑完自动下载)。

每配置差异:
  E1 基线(steps=8, thinking=T)   —— 复现用户反馈配置(60s 短版)
  E2 steps=20, thinking=T        —— 步数拉满(turbo 上限)
  E3 steps=8,  thinking=F        —— 去 LM 规划(DiT text2music 直出)
  E4 steps=20, thinking=F        —— 双开
  E5 E4 + lm_repetition_penalty  —— LM/采样重复惩罚直接对「重复」
E2 起换更具体 vocal prompting(教程口径:caption 写清演唱者/咬字特征)。
"""
import json
import time
import urllib.parse
import urllib.request

BASE = "http://127.0.0.1:8900"
OUT_DIR = r"E:\DTXY\WangCai\tools\musicgen-server\ab_results"

LYRICS = "[Verse]\n旺财旺财 小小柴犬\n尾巴摇摇 迎接每一天\n\n[Chorus]\n旺财旺财 快乐无边\n陪你走过 四季变换"
PROMPT_BASE = "温暖的中文民谣,木吉他+口琴,治愈系"
PROMPT_VOCAL = "温暖的中文女声民谣,咬字清晰的人声,木吉他+口琴伴奏,治愈系,女声演唱"

CONFIGS = [
    ("E1_baseline_s8_T",    PROMPT_BASE,  8,  True,  {}),
    ("E2_vocal_s20_T",      PROMPT_VOCAL, 20, True,  {}),
    ("E3_vocal_s8_F",       PROMPT_VOCAL, 8,  False, {}),
    ("E4_vocal_s20_F",      PROMPT_VOCAL, 20, False, {}),
    ("E5_vocal_s20_F_rp",   PROMPT_VOCAL, 20, False, {"lm_repetition_penalty": 1.15}),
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


import os
os.makedirs(OUT_DIR, exist_ok=True)
summary = []
for name, prompt, steps, thinking, extra in CONFIGS:
    body = {
        "prompt": prompt,
        "lyrics": LYRICS,
        "vocal_language": "zh",
        "thinking": thinking,
        "audio_format": "mp3",
        "audio_duration": 60,
        "batch_size": 1,
        "inference_steps": steps,
        **extra,
    }
    t0 = time.time()
    d = post("/release_task", body)
    task = d["data"]["task_id"]
    print(f"[{name}] task={task} submitting…", flush=True)
    result = None
    while time.time() - t0 < 600:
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
        metas = result.get("metas", {})
        print(f"[{name}] OK {wall:.0f}s -> {out} ({size/1024:.0f}KB) metas={metas}", flush=True)
        summary.append((name, f"{wall:.0f}s", f"{size/1024:.0f}KB", json.dumps(metas, ensure_ascii=False)))
    else:
        print(f"[{name}] FAILED/EMPTY status != 1 ({wall:.0f}s)", flush=True)
        summary.append((name, f"{wall:.0f}s", "FAILED", ""))

print("\n==== A/B 汇总(试听 ab_results/) ====")
for row in summary:
    print(" | ".join(row))
