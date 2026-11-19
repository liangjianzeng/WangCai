# 并发压测（2026-11-16 vendor 补丁验证）：release_task 生曲进行中，多线程
# 同时打带歌词 format_input——旧实现（_load_model_context 无锁 + 首参 guard）
# 在这条时序下必炸 "tensors on the same device cuda:0 and cpu"；补丁后
# offload 锁把上下卡/forward 串行化，全部应回 200。
import json
import threading
import time
import urllib.request

BASE = "http://127.0.0.1:8900"
HDRS = {"Content-Type": "application/json", "Authorization": "Bearer qi-local"}
PROMPT = "一首温暖的中文流行歌，轻快明亮"
LYRICS = "清晨的阳光洒在窗台\n旺财伸了个懒腰醒来\n窗外的小鸟唱起歌\n新的一天现在开始"


def post(path, body, timeout=600):
    req = urllib.request.Request(
        BASE + path,
        data=json.dumps(body, ensure_ascii=False).encode("utf-8"),
        headers=HDRS, method="POST")
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return json.loads(r.read().decode("utf-8"))


def fmt(i):
    try:
        r = post("/format_input", {
            "prompt": PROMPT, "lyrics": LYRICS,
            "param_obj": json.dumps({"duration": 60, "language": "zh"}, ensure_ascii=False),
        }, timeout=600)
        print("fmt#%s code=%s err=%s" % (i, r.get("code"), str(r.get("error"))[:120]), flush=True)
    except Exception as e:
        print("fmt#%s EXC %s: %s" % (i, type(e).__name__, str(e)[:150]), flush=True)


# 生曲一发（thinking on，走 LM+DiT 全链，制造上下卡窗口）
r = post("/release_task", {
    "prompt": PROMPT, "lyrics": LYRICS, "thinking": True,
    "audio_format": "mp3", "audio_duration": 60, "use_format": True,
    "batch_size": 1, "inference_steps": 8,
}, timeout=120)
tid = (r.get("data") or {}).get("task_id")
print("gen task_id=%s" % tid, flush=True)

# 生曲进行中，4 路 format 并发轰击
threads = [threading.Thread(target=fmt, args=(i,)) for i in range(4)]
t0 = time.time()
for t in threads:
    t.start()
for t in threads:
    t.join()
print("4x format concurrent done in %.0fs" % (time.time() - t0), flush=True)

# 生曲轮询到终态
t0 = time.time()
empties = 0
while time.time() - t0 < 1800:
    time.sleep(3)
    q = post("/query_result", {"task_ids": [tid]}, timeout=60)
    rows = q.get("data") or []
    if not rows:
        empties += 1
        if empties >= 8:
            print("gen vanished from queue (done)", flush=True)
            break
        continue
    row = rows[0]
    if row.get("status") in (1, 2):
        print("gen done status=%s err=%s" % (row.get("status"), str(row.get("error"))[:150]), flush=True)
        break

# 收尾再来一发（确认上下文没被并发打坏）
fmt("final")
