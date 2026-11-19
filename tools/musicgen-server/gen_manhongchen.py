# -*- coding: utf-8 -*-
"""《慢红尘（微醺版）》—— X2 胜出配方首次实战(XL turbo + thinking=T + vocal prompting)。

配方口径 = 2026-11-16 A/B 用户裁决:
  XL turbo(4B DiT, int8 量化) + steps=8(官方蒸馏口径) + thinking=True
  + 咬字清晰 vocal prompting。歌词用户原稿,只补段落标签。
"""
import json
import os
import time
import urllib.request

BASE = "http://127.0.0.1:8900"
OUT = r"E:\DTXY\WangCai\tools\musicgen-server\ab_results\manhongchen_weijiu.mp3"

TITLE = "慢红尘（微醺版）"
# 微醺感:慵懒舒缓女声 + 中国风配器;咬字 prompting 沿用胜出口径
PROMPT = "慵懒微醺的中文女声中国风民谣,咬字清晰的人声,古筝+竹笛+木吉他伴奏,节奏舒缓,温暖治愈,中慢板"

LYRICS = """[Verse]
暮色漫过旧城楼
炊烟袅绕巷口
万家灯光映着晚霞的温柔
日子没有惊天愁
平凡三餐就足够
忙完白昼 卸一身烦忧

[Chorus]
我观这 岁月万般意
留不住风来去
一半红尘 一半温柔藏心底
不求繁花满四季
只求安稳过朝夕
平平淡淡 也是最好的际遇

[Chorus]
我看人间的别离
像风来了又去
繁华终会退场 喧嚣归孤寂
烟火落进尘梦里
人间自有欢喜
最是人间细碎 暖朝夕

[Verse]
不慕世俗的洪流
不用跟谁争先后
世间万般来去皆自由
一杯清茶解苦愁
历经风雨才看透
这寻常烟火 最抚岁月愁

[Chorus]
我观这 岁月万般意
留不住风来去
一半红尘 一半温柔藏心底
不求繁花满四季
只求安稳过朝夕
平平淡淡 也是最好的际遇

[Chorus]
我看人间的别离
像风来了又去
繁华终会退场 喧嚣归孤寂
烟火落进尘梦里
人间自有欢喜
最是人间细碎 暖朝夕"""


def post(path, body, timeout=60):
    r = urllib.request.Request(BASE + path, data=json.dumps(body).encode(),
                               headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(r, timeout=timeout) as resp:
        return json.loads(resp.read())


def get_audio(file_url, out_path):
    absolute = file_url if file_url.startswith("http") else BASE + ("" if file_url.startswith("/") else "/") + file_url
    with urllib.request.urlopen(absolute, timeout=300) as resp:
        data = resp.read()
    with open(out_path, "wb") as f:
        f.write(data)
    return len(data)


t0 = time.time()
body = {
    "prompt": PROMPT,
    "lyrics": LYRICS,
    "vocal_language": "zh",
    "thinking": True,
    "audio_format": "mp3",
    "audio_duration": 180,
    "batch_size": 1,
    "inference_steps": 8,
}
d = post("/release_task", body)
task = d["data"]["task_id"]
print(f"[{TITLE}] task={task} (180s 歌,XL 4B 预计 90-120s) …", flush=True)
result = None
while time.time() - t0 < 1500:
    time.sleep(5)
    d = post("/query_result", {"task_id_list": [task]}, timeout=30)
    entries = d.get("data") or []
    if not entries:
        continue
    st = entries[0].get("status")
    if st in (1, 2):
        result = json.loads(entries[0].get("result") or "[]")[0] if st == 1 else None
        if st == 2:
            print(f"[{TITLE}] FAILED: {entries[0].get('result')}", flush=True)
        break
wall = time.time() - t0
if result and result.get("file"):
    size = get_audio(result["file"], OUT)
    print(f"[{TITLE}] OK {wall:.0f}s -> {OUT} ({size/1024:.0f}KB) metas={result.get('metas', {})}", flush=True)
else:
    print(f"[{TITLE}] FAILED/EMPTY ({wall:.0f}s)", flush=True)
