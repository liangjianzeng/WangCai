# videogen-server — 创作工坊视频壳

王财（WangCai）创作工坊视频页签的后端：FastAPI :8901，diffusers
LTX-Video / Wan2.1 管线，协议复刻 ACE-Step 异步三步（app 端
`lib/services/video_gen_service.dart` 按此写死）。设计全文见
`docs/creation-workshop-plan.md`（§5.1 档位、§9 决策：本地打底为主、
API 网关兜底）。

## 快速起服（Windows）

```powershell
cd tools/videogen-server
.\install_deps.ps1          # 一次装齐（torch cu128 走 pytorch 官方 index）
.\start.ps1 -Download       # 首次：拉 ltx-video-2b（~6GB，modelscope）后起服
python smoke_test.py        # 契约冒烟五连（health/校验面/任务/轮询/下载）
```

venv 探测次序：本目录 `.venv` → `../imagegen-server/.venv`（同款 torch
cu128 + diffusers 主干栈，直接复用零安装）→ `MC_PYTHON` 新建。

无 GPU / 无 torch 验协议：`.\start.ps1 -Fake`（ffmpeg 占位 mp4，
smoke_test 全链路照跑）。

## 端点契约（app 侧实现在案，改一边必须对另一边）

| 端点 | 鉴权 | 形状 |
| --- | --- | --- |
| `GET /health` | 免 | `{code:0,data:{status:'ok',models_initialized,loaded_model}}`——EngineBar 只信后两键 |
| `GET /v1/models` | Bearer | `{code:0,data:{models:[{id}]}}`（app 多模态设置「拉壳模型」复用 checkHealth 读此键） |
| `POST /release_task` | Bearer | 入参 `{model?,prompt,image_path?,duration,size,fps,batch_size,seed?,use_random_seed?,bgm_path?,fade_sec?}` → `{code:0,data:{task_id}}`；队列满 429；`bgm_path`（绝对路径或 OUT_DIR 裸名 `vid-/mv-*`）不存在 400；带 BGM 出片由壳端 ffmpeg 合乐（缺 ffmpeg/合乐失败降级**无 BGM 成片**，不炸任务） |
| `POST /assemble` | Bearer | MV 拼接（方案 v2.1 §5.1）：入参 `{clip_paths:[绝对路径|裸名],bgm_path?,fade_sec?}` → `{code:0,data:{task_id}}`；同任务表/query_result 流；concat `-c copy` 快路→libx264 重编码兜底→无 ffmpeg 复制首片段；坏/空 clip_paths 400；产物 `vid-<id>.mp4`，metas 带 `kind:'mv'` |
| `POST /query_result` | Bearer | `{task_id_list:[id]}` → `{code:0,data:[{status:0/1/2,result:"[{file,seed_value,metas,status}]"}]}` |
| `GET /v1/video/<name>` | Bearer | video/mp4 bytes（name 仅 `vid-*`，防穿越；含 `-bgm` 合乐产物） |

鉴权：`VIDEOGEN_API_KEY` 设置才校验；局域网共享必开（app 设置 → API
接入 → 视频生成 填同一把 key，存 SecureApiKeyStore `videogen`）。

## 模型档位表（唯一口径）

| model id | 权重（modelscope） | 显存 | 定位 |
| --- | --- | --- | --- |
| `ltx-video-2b` | Lightricks/LTX-Video | ~6GB（offload） | **默认**，16GB 快档，3~5s 片分钟级 |
| `wan-t2v-1.3b` | Wan-AI/Wan2.1-T2V-1.3B-diffusers | ~8GB | 16GB 备选（Wan 观感） |
| `wan-i2v-1.3b` | Wan-AI/Wan2.1-I2V-14B-480P-diffusers | ~12GB+ | 首帧档（官方 i2v 权重即 14B-480P，16GB 靠 offload 勉强档，出片慢——质量需求上 DGX） |
| `wan-t2v-14b` | Wan-AI/Wan2.1-T2V-14B-diffusers | ~40GB | **DGX Spark（GB10 128GB）质量主力档** |

许可：Wan2.1 Apache-2.0 可商用；LTX-Video 为 LTX-Video 自有社区许可
（模型卡复核，商用前过一眼）。HunyuanVideo-13B 因 License（混合许可 +
责任使用约束）**暂缓**——换档需用户拍板（方案 §9）。

## 显存互斥矩阵（16GB 单卡，5060Ti 实测口径）

| 同时在跑 | 结果 |
| --- | --- |
| imagegen(13.9G) + musicgen(6.2G) | 必爆（工坊 EngineBar ≥2 在线即黄条预警） |
| imagegen + videogen(6G+) | 必爆 |
| musicgen + videogen | 贴边（offload 全开勉强，不推荐） |

纪律：单卡同时只起一个生成引擎；DGX Spark 跑 `wan-t2v-14b` 时本机引擎
全停（视频在 DGX 出，本机只做 app + 壳转发）。

## 网关兜底位（api_gateway.py，骨架）

`settings.workshopVideoModel = "api:videogen"` + 网关地址 → 请求打
`api_gateway.py`（:8902，协议与本地壳同形状，app 端零分叉）。上游
供应商（Replicate/fal/DGX 公网出口）按 `ProviderAdapter` 补一个实现；
**接入前置决策**：按量成本 vs 16GB 排队时长，用户拍板后再填
`VIDEGEN_UPSTREAM_BASE/KEY`（未配置时 release_task 如实 501）。

## 故障速查

- `服务不可达`：壳没起 / 跨机防火墙没放行 8901（对照 musicgen 同款三步排查）。
- `生成超时（预算 600/900s）`：切 `ltx-video-2b`、缩尺寸或减时长；DGX 档排队看 worker 日志。
- `模型未下载`：`python download_models.py <model>`（断点续传自带）。
- i2v 报 `image_path 不存在`：首帧图路径是本机绝对路径——跨机部署时图片要先到壳所在机（工坊画廊选图 = 同机落盘，天然规避）。
- fake 模任务 status=2 + `FileNotFoundError: ffmpeg`：裸 PATH 无 ffmpeg 且未装
  imageio-ffmpeg（2026-11-16 实锤，已修：PATH → imageio-ffmpeg 二进制 → 4KB 占位三档兜底）。
- 真模 `Error parsing line b'\x0e' in spiece.model`：**不是模型坏**——transformers
  的 SentencePieceExtractor 缺 `protobuf` 时静默回落 tiktoken 解析器（日志里有
  "Falling back to TikToken extractor" 前摇）。补 `pip install protobuf sentencepiece
  tiktoken` 后**必须重启进程**（transformers 可用性检测在 import 期固化）。
- LTX 下载爆盘：仓库根混 13B/v0.9~0.9.8 单文件全家桶 ~80GB——务必走
  download_models.py（allow_patterns 收口，实下 27.1GB）。
