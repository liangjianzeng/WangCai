# 生曲污染 CUDA 上下文假说的三回合对照（2026-11-16）：
# A 干净态带歌词 format_input → B release_task 带歌词生曲 → C 再生一次 format_input。
# 若 A 成 B 成 C 炸 = 生曲内核潜伏 device-side assert 实锤（断言异步，到 C 的
# 同步点才揭盖）；A 即炸 = 常驻态问题。跑前服务器须已按 XL 配方起。
import json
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
        headers=HDRS,
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return json.loads(r.read().decode("utf-8"))


def get(path, timeout=30):
    req = urllib.request.Request(BASE + path, headers=HDRS)
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return json.loads(r.read().decode("utf-8"))


def fmt(tag):
    body = {
        "prompt": PROMPT,
        "lyrics": LYRICS,
        "param_obj": json.dumps({"duration": 60, "language": "zh"}, ensure_ascii=False),
    }
    try:
        r = post("/format_input", body, timeout=300)
        ok = r.get("code") == 200
        print(f"[{tag}] format code={r.get('code')} error={str(r.get('error'))[:200]}", flush=True)
        if ok:
            d = r.get("data") or {}
            print(f"[{tag}] lyrics_out={str(d.get('lyrics'))[:120]!r}", flush=True)
        return ok
    except Exception as e:
        print(f"[{tag}] format EXC {type(e).__name__}: {str(e)[:300]}", flush=True)
        return False


# 就绪：lazy load 只被任务请求触发（health 不算）——先发一发 release_task
# 触发 DiT+LM 装载（现场顺序=用户先生曲、后扩写炸）。
print("warming up (release_task triggers lazy load)...", flush=True)


def release_once():
    return post("/release_task", {
        "prompt": PROMPT,
        "lyrics": LYRICS,
        "thinking": True,
        "audio_format": "mp3",
        "audio_duration": 60,
        "use_format": True,
        "batch_size": 1,
        "inference_steps": 8,
    }, timeout=120)


def wait_ready_or_done(timeout_s=1500):
    t0 = time.time()
    while time.time() - t0 < timeout_s:
        try:
            h = get("/health")["data"]
            if h.get("llm_initialized") and h.get("models_initialized"):
                print("READY lm+models initialized (%.0fs)" % (time.time() - t0), flush=True)
                return True
        except Exception as e:
            print("health err", str(e)[:100], flush=True)
        time.sleep(5)
    return False


warm_task = None
try:
    r = release_once()
    warm_task = (r.get("data") or {}).get("task_id")
    print("warm task_id=%s" % warm_task, flush=True)
except Exception as e:
    print("warm release EXC %s: %s" % (type(e).__name__, str(e)[:200]), flush=True)
if not wait_ready_or_done():
    print("TIMEOUT waiting initialization", flush=True)
    raise SystemExit(1)


def wait_task(tid, budget):
    t0 = time.time()
    empties = 0
    while tid and time.time() - t0 < budget:
        time.sleep(3)
        try:
            q = post("/query_result", {"task_ids": [tid]}, timeout=60)
        except Exception:
            continue
        rows = q.get("data") or []
        if not rows:
            # 任务完成后会被队列回收——连续空视作已落定，别空转预算。
            empties += 1
            if empties >= 8:
                print("task %s vanished from queue (treat done)" % tid, flush=True)
                return True
            continue
        row = rows[0]
        if row.get("status") in (1, 2):
            inner = row
            try:
                inner = json.loads(row.get("result") or "{}")
            except Exception:
                pass
            print("task %s done status=%s file=%s err=%s elapsed=%.0fs" % (
                tid, row.get("status"), str(inner.get("file_url"))[:80],
                str(row.get("error"))[:200], time.time() - t0), flush=True)
            return row.get("status") == 1
    return False


if warm_task:
    wait_task(warm_task, 1500)

fmt("A-clean")

# B：第二发生曲（DiT/LM 已热，纯生曲路径）
try:
    r = post("/release_task", {
        "prompt": PROMPT,
        "lyrics": LYRICS,
        "thinking": True,
        "audio_format": "mp3",
        "audio_duration": 60,
        "use_format": True,
        "batch_size": 1,
        "inference_steps": 8,
    }, timeout=120)
    tid = (r.get("data") or {}).get("task_id")
    print("B task_id=%s" % tid, flush=True)
    wait_task(tid, 1800)
except Exception as e:
    print("B EXC %s: %s" % (type(e).__name__, str(e)[:300]), flush=True)

fmt("C-after-gen")
