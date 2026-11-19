#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""musicgen-server 冒烟脚本（真机起服后一键过全端点；方案 §4.6）。

契约测试以真机冒烟形式做——ACE-Step 队列耦合模型，没法像 imagegen 那样
假 pipe；客户端解析逻辑由 Dart 单测覆盖（music_gen_service_test.dart）。

用法（服务起好后）：
    python smoke_test.py                     # http://127.0.0.1:8900 免鉴权
    python smoke_test.py http://host:8900 sk-wc-xxx   # 局域网/鉴权

8 项：health / models（鉴权三态）/ stats / format_input / release_task(10s
样本) / query_result 轮询至终态 / v1/audio 下载 mp3 头 / 并发 3 任务排队。
第 4-8 项需要 LM/DiT 已就绪（首启含模型下载与加载，等待属正常预算）。
"""
import base64
import json
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

BASE = sys.argv[1] if len(sys.argv) > 1 else "http://127.0.0.1:8900"
KEY = sys.argv[2] if len(sys.argv) > 2 else ""

_pass = 0
_fail = 0


def req(method, path, body=None, key=KEY, timeout=60):
    """发起请求；返回 (status, body_dict_or_bytes)。网络异常折算 0。"""
    url = BASE.rstrip("/") + path
    data = json.dumps(body).encode() if body is not None else None
    r = urllib.request.Request(url, data=data, method=method)
    if body is not None:
        r.add_header("Content-Type", "application/json")
    if key:
        r.add_header("Authorization", "Bearer " + key)
    try:
        with urllib.request.urlopen(r, timeout=timeout) as resp:
            raw = resp.read()
            status = resp.status
    except urllib.error.HTTPError as e:
        raw = e.read() or b"{}"
        status = e.code
    except Exception as e:  # 网络层（连接拒绝/超时）
        print(f"    [net] {type(e).__name__}: {e}")
        return 0, {}
    try:
        return status, json.loads(raw)
    except Exception:
        return status, raw


def check(name, ok, detail=""):
    global _pass, _fail
    mark = "✅" if ok else "❌"
    _pass += 1 if ok else 0
    _fail += 0 if ok else 1
    print(f"{mark} [{name}] {detail}")


def main():
    print(f"== musicgen-server smoke == {BASE} key={'***' if KEY else '(none)'}")

    # [1/8] health（免鉴权）
    code, body = req("GET", "/health", key=None)
    data = body.get("data") if isinstance(body, dict) else None
    ok = code == 200 and isinstance(data, dict) and data.get("status") == "ok"
    check("1/8 health", ok, f"code={code} status={data.get('status') if isinstance(data, dict) else '?'}")

    # [2/8] models 鉴权三态：无 key(免鉴权部署=200) → 错 key(401) → 对 key(200)。
    # 懒加载期模型表可能为空（首请求前未初始化）——列表空不判败，装载判定交给 5-8 项。
    code0, _ = req("GET", "/v1/models", key=None)
    codeBad, _ = req("GET", "/v1/models", key="sk-wrong-key")
    code, body = req("GET", "/v1/models")
    models = []
    if isinstance(body, dict):
        d = body.get("data") or {}
        models = [m.get("name") for m in (d.get("models") or []) if isinstance(m, dict)]
    ok = code0 in (200, 401) and (codeBad == 401 or (KEY == "" and codeBad == 200)) and code == 200
    check("2/8 models+鉴权三态", ok,
          f"nokey={code0} badkey={codeBad} good={code} models={models or '(懒加载待初始化)'}")

    # [3/8] stats（队列/任务计数）
    code, body = req("GET", "/v1/stats")
    d = body.get("data") if isinstance(body, dict) else {}
    ok = code == 200 and isinstance(d, dict) and "jobs" in d
    check("3/8 stats", ok, f"code={code} jobs={d.get('jobs')}")

    # [4/8] format_input（LM 扩写；LM 未装载的服务会 4xx/5xx——只警告不拦）
    code, body = req("POST", "/format_input", {
        "prompt": "欢快的儿童生日歌",
        "lyrics": "",
        "param_obj": json.dumps({"duration": 10, "language": "zh"}),
    }, timeout=120)
    d = body.get("data") if isinstance(body, dict) else {}
    ok = code == 200 and isinstance(d, dict) and d.get("caption")
    check("4/8 format_input", ok,
          f"code={code} caption={str(d.get('caption'))[:40] if isinstance(d, dict) else '?'}"
          + ("" if ok else "（LM 未装载时跳过此项，纯 DiT 档预期内）"))

    # [5/8] release_task（10 秒样本，短平快）
    code, body = req("POST", "/release_task", {
        "prompt": "轻快的口哨短旋律",
        "lyrics": "",
        "thinking": True,
        "audio_format": "mp3",
        "audio_duration": 10,
        "batch_size": 1,
        "inference_steps": 8,
    }, timeout=60)
    d = body.get("data") if isinstance(body, dict) else {}
    task_id = d.get("task_id") if isinstance(d, dict) else None
    check("5/8 release_task", code == 200 and bool(task_id), f"code={code} task={task_id}")
    if not task_id:
        summary()
        return

    # [6/8] query_result 轮询至终态（10s 样本含排队/加载预算 600s）
    t0 = time.time()
    status, result = 0, None
    while time.time() - t0 < 600:
        time.sleep(2)
        code, body = req("POST", "/query_result", {"task_id_list": [task_id]}, timeout=30)
        entries = body.get("data") if isinstance(body, dict) else None
        if not isinstance(entries, list) or not entries:
            continue
        entry = entries[0]
        status = entry.get("status")
        if status in (1, 2):
            try:
                result = json.loads(entry.get("result") or "[]")[0]
            except Exception:
                result = {}
            break
    elapsed = time.time() - t0
    ok = status == 1 and isinstance(result, dict) and result.get("file")
    seed = result.get("seed_value") if isinstance(result, dict) else ""
    check("6/8 query_result 终态", ok,
          f"status={status} {elapsed:.1f}s seed={seed} file={result.get('file') if isinstance(result, dict) else '?'}")
    if not ok:
        summary()
        return

    # [7/8] 下载音频（mp3 头 = 0xFF 0xFB/0xF3/0xF2 或 ID3）
    file_url = result["file"]
    path_q = file_url.split("?", 1)[1] if "?" in file_url else "path=" + urllib.parse.quote(result["file"])
    code, raw = req("GET", "/v1/audio?" + path_q, timeout=120)
    head = raw[:3] if isinstance(raw, bytes) else b""
    ok = code == 200 and isinstance(raw, bytes) and len(raw) > 1000 and (
        head[:3] == b"ID3" or (len(head) > 1 and head[0] == 0xFF))
    check("7/8 v1/audio 下载", ok, f"code={code} bytes={len(raw) if isinstance(raw, bytes) else 0} head={head!r}")

    # [8/8] 并发 3 任务：队列串行不崩（maxsize 200 远够）
    ids = []
    for i in range(3):
        code, body = req("POST", "/release_task", {
            "prompt": f"钢琴独奏 #{i}", "lyrics": "", "audio_duration": 10,
        }, timeout=30)
        d = body.get("data") if isinstance(body, dict) else {}
        if isinstance(d, dict) and d.get("task_id"):
            ids.append(d["task_id"])
    ok = len(ids) == 3
    check("8/8 并发 3 任务入队", ok, f"ids={ids}")
    # 收尾：轮到终态即可（不逐个下载，防冒烟拖长）。
    for tid in ids:
        for _ in range(300):
            code, body = req("POST", "/query_result", {"task_id_list": [tid]}, timeout=30)
            entries = body.get("data") if isinstance(body, dict) else None
            if isinstance(entries, list) and entries and entries[0].get("status") in (1, 2):
                break
            time.sleep(2)

    summary()


def summary():
    print(f"== 结果：{_pass} pass / {_fail} fail ==")
    sys.exit(1 if _fail else 0)


if __name__ == "__main__":
    main()
