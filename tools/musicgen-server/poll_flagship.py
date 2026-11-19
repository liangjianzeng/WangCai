# -*- coding: utf-8 -*-
"""验收曲轮询(落盘脚本,免 shell 引号地狱)。"""
import json
import sys
import time
import urllib.request

TASK = "992bcef8-3fd2-4c99-91c3-e8bf0b21b640"
BASE = "http://127.0.0.1:8900"

deadline = time.time() + 600
last = None
while time.time() < deadline:
    r = urllib.request.Request(
        BASE + "/query_result",
        data=json.dumps({"task_id_list": [TASK]}).encode(),
        headers={"Content-Type": "application/json"},
    )
    try:
        with urllib.request.urlopen(r, timeout=20) as resp:
            d = json.loads(resp.read())
        entries = d.get("data") or []
        e = entries[0] if entries else {}
        st = e.get("status")
        if st != last:
            print(f"[{time.strftime('%H:%M:%S')}] status={st}", flush=True)
            last = st
        if st in (1, 2):
            result = json.loads(e.get("result") or "[]")[0]
            print("file:", result.get("file"))
            print("seed:", result.get("seed_value"))
            print("metas:", json.dumps(result.get("metas"), ensure_ascii=False))
            break
    except Exception as ex:
        print("poll err:", ex, flush=True)
    time.sleep(10)
else:
    print("TIMEOUT")
