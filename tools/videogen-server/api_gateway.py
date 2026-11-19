# -*- coding: utf-8 -*-
"""视频网关骨架（creation-workshop-plan §5.1 兜底位，2026-11-16）。

app 侧 `workshopVideoModel = "api:<id>"` 时把请求打到本服务的地址
（settings.workshopVideoApiBaseUrl + SecureApiKeyStore['videogen-gateway']），
本服务再翻译成上游供应商 API（Replicate/fal.ai/自建 DGX 出口…）。

**骨架定位**：协议翻译层 + 鉴权 + 任务表与本地壳同形状（app 端零分叉），
供应商调用以 provider 适配器接口留白——首个真实供应商接入时按
`ProviderAdapter` 协议补一个实现即可（README 网关节记录了这一步的判据：
按量成本 vs 16GB 排队时长，用户拍板后才接）。

    python api_gateway.py            # 8902（与本地壳错口，可同时跑）
"""
from __future__ import annotations

import os
import time
import uuid

from fastapi import Depends, FastAPI, Header, HTTPException

PORT = int(os.environ.get("VIDEGEN_GATEWAY_PORT", "8902"))
GATEWAY_KEY = os.environ.get("VIDEGEN_GATEWAY_KEY", "").strip()
UPSTREAM_BASE = os.environ.get("VIDEGEN_UPSTREAM_BASE", "").strip()
UPSTREAM_KEY = os.environ.get("VIDEGEN_UPSTREAM_KEY", "").strip()

app = FastAPI(title="videogen-api-gateway", version="0.1.0-skeleton")
_tasks: dict[str, dict] = {}


def _require_key(authorization: str | None = Header(default=None)) -> None:
    if not GATEWAY_KEY:
        return
    if authorization != f"Bearer {GATEWAY_KEY}":
        raise HTTPException(status_code=401, detail="invalid gateway key")


class ProviderAdapter:
    """供应商适配器协议：submit 返回 upstream_id；poll 回 (done, ok, url, err)。"""

    def submit(self, task: dict) -> str:  # pragma: no cover - 骨架
        raise NotImplementedError

    def poll(self, upstream_id: str):  # pragma: no cover - 骨架
        raise NotImplementedError


def _adapter() -> ProviderAdapter:  # pragma: no cover - 骨架
    raise HTTPException(
        status_code=501,
        detail="网关未配置供应商（VIDEGEN_UPSTREAM_BASE 为空——见 README 网关节）",
    )


@app.get("/health")
def health():
    return {
        "code": 0,
        "data": {
            "status": "ok",
            "models_initialized": bool(UPSTREAM_BASE),
            "loaded_model": "gateway",
        },
    }


@app.get("/v1/models", dependencies=[Depends(_require_key)])
def models():
    return {"code": 0, "data": {"models": [{"id": "api:videogen"}]}}


@app.post("/release_task", dependencies=[Depends(_require_key)])
def release_task(body: dict):
    prompt = (body.get("prompt") or "").strip()
    if not prompt:
        raise HTTPException(status_code=400, detail="prompt required")
    if not UPSTREAM_BASE:
        _adapter()  # 501 + 口径说明
    task_id = uuid.uuid4().hex[:16]
    task = {"id": task_id, **body, "created_at": time.time(), "status": 0}
    adapter = _adapter()
    try:
        task["upstream_id"] = adapter.submit(task)
    except HTTPException:
        raise
    except Exception as exc:  # noqa: BLE001
        task["status"] = 2
        task["error"] = str(exc)
    _tasks[task_id] = task
    return {"code": 0, "data": {"task_id": task_id}}


@app.post("/query_result", dependencies=[Depends(_require_key)])
def query_result(body: dict):
    out = []
    for tid in body.get("task_id_list") or []:
        task = _tasks.get(tid)
        if task is None:
            out.append({"status": 2, "result": ""})
            continue
        if task["status"] == 0:
            done, okk, url, err = _adapter().poll(task.get("upstream_id", ""))
            if done:
                if okk and url:
                    task.update({"status": 1, "url": url})
                else:
                    task.update({"status": 2, "error": err or "upstream failed"})
        if task["status"] != 1:
            out.append({"status": task["status"], "result": ""})
            continue
        import json

        inner = [{
            "file": task["url"],  # 上游直链（app 侧 http 前缀直通）
            "seed_value": str(task.get("seed", 0)),
            "metas": {"model": task.get("model", "api:videogen")},
            "status": 1,
        }]
        out.append({"status": 1, "result": json.dumps(inner)})
    return {"code": 0, "data": out}


if __name__ == "__main__":
    import uvicorn

    print(f"[videogen-gateway] port={PORT} upstream={'set' if UPSTREAM_BASE else 'UNSET'}",
          flush=True)
    uvicorn.run(app, host="0.0.0.0", port=PORT)
