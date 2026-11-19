# 汪柴生曲服务（ACE-Step 1.5 · 启动壳直连原生 API）

生曲主推链路的服务端：**启动壳**而非协议壳——[ACE-Step 1.5](https://github.com/ace-step/ACE-Step-1.5)
（ACE Studio × 阶跃星辰，**MIT 许可**）自带生产级 API 服务器（异步队列/
鉴权/健康/统计），本目录只做幂等装环境 + 拉模型 + 起服，**端点零重实现**，
汪柴客户端直连原生异步协议（方案 docs/music-gen-integration-plan.md §3）。

| | 生图壳（imagegen-server :8899） | 本服务（:8900） |
|---|---|---|
| 形态 | 自建协议壳（diffusers 直调） | **启动壳**（包官方 `acestep-api`） |
| 协议 | 同步单发 b64 | **异步三步**：`release_task` → 轮询 `query_result` → `GET /v1/audio` |
| 扩写 | `/v1/chat/completions`（app 侧 rewriter 消费） | **`/format_input`**（服务端 5Hz LM，app 侧零扩写代码） |
| 许可 | Qwen 研究许可（商用须申请） | **MIT**，零顾虑 |
| 显存 | 生图档峰值 13.9G | 生曲档 ~8-9G（2B DiT + 1.7B LM）——**两服务互斥错峰** |

## 快速开始（一键脚本）

```powershell
# Windows 宿主（N 卡）：
cd tools\musicgen-server
.\start.ps1                          # 全默认：8900 免鉴权，modelscope 拉模型
.\start.ps1 -ApiKey sk-wc-自己的随机串   # 局域网共享必开鉴权
# 常用开关：-LmModel acestep-5Hz-lm-0.6B（LM 小档）· -NoInitLlm（纯 DiT，无扩写）
#          -LmBackend pt（默认，Windows 档）· -OffloadToCpu（显存紧）
```

```bash
# Linux 宿主（WSL 自测 / DGX Spark 正式）：
cd tools/musicgen-server
MC_API_KEY=sk-wc-自己的随机串 ./start.sh   # LM_BACKEND=vllm（Linux 轮子健全）
```

脚本幂等：找 python（3.11~3.12）→ vendor 仓没克隆就 `git clone --depth 1`
→ 建 venv → 依赖闸（`acestep.api_server` 导得进来就跳过安装；torch 走
阿里云镜像——官方源 170KB/s 实锤）→ 起服（前台，Ctrl+C 停）。模型走
**服务端自带下载器**（`--download-source modelscope`，国内直连），首启自动
拉 **`acestep-v15-xl-turbo`（缺省档）** + `acestep-5Hz-lm-1.7B`（合计约 20G 级；
要 turbo 2B 速度档 `10G` 级则 `-DitModel acestep-v15-turbo`），落
`./models/checkpoints/`（`ACESTEP_CHECKPOINTS_DIR`）。

`curl http://127.0.0.1:8900/health` 看到 `data.status=="ok"` 即可用（加载
期 status 也是 ok——任务会在首请求时等模型就绪，勿用 health 判装载态，
看控制台 READY 日志）。

## 环境变量（服务端原生，start 脚本透传）

| 变量 | 默认 | 说明 |
|---|---|---|
| `ACESTEP_API_HOST` / `ACESTEP_API_PORT` | 127.0.0.1 / 8001 | 脚本固定 `0.0.0.0` / **8900**（8888 unsloth / 8899 生图不抢端口） |
| `ACESTEP_API_KEY` | 空（免鉴权） | 汪柴「API key」须填同值；局域网/公网部署**必须设** |
| `ACESTEP_CONFIG_PATH` | `acestep-v15-turbo` | DiT 档（turbo/sft/base/**xl-turbo/xl-sft/xl-base**）；`-DitModel` 参数透传 |
| `ACESTEP_QUANTIZATION` | 空（tier 自动） | **DiT 量化**：int8_weight_only / fp8_weight_only / w8a8_dynamic。16GB 卡 XL 档**必须**（bf16 ~10G + LM 必 OOM）——start.ps1 在 XL 档自动注入 int8_weight_only，经 `patches/api-startup-quantization.patch` 接进 api 启动链 |
| `ACESTEP_LM_MODEL_PATH` | `acestep-5Hz-lm-0.6B` | LM 档（0.6B/1.7B/4B；1.7B = 16GB 卡主配方） |
| `ACESTEP_LM_BACKEND` | `vllm` | **Windows 用 `pt`**（vllm 系 Windows 不健全，官方回退档）；Linux 建议 vllm |
| `ACESTEP_INIT_LLM` | auto（按 GPU 显存自判） | 脚本显式 `true`；`-NoInitLlm` → `false`（纯 DiT，扩写不可用→客户端自动直发） |
| `ACESTEP_CHECKPOINTS_DIR` | 仓内 checkpoints | 脚本指到 `./models/`（落汪柴目录，好清理） |
| `ACESTEP_DOWNLOAD_SOURCE` | auto（探 Google） | 脚本固定 `modelscope`（国内直连） |
| `ACESTEP_OFFLOAD_TO_CPU` / `ACESTEP_LM_OFFLOAD_TO_CPU` | false | 空闲卸载（`-OffloadToCpu`） |
| `ACESTEP_QUEUE_MAXSIZE` | 200 | 队列满 → 429（客户端已归一化「服务端正忙」） |

## 汪柴接入

设置 → API 接入 → 🎵 音乐生成：

- **服务地址**：本机 `http://127.0.0.1:8900`；局域网 `http://<宿主IP>:8900`；
  tailnet 远程 `http://<主机>.tailnet.ts.net:<映射端口>`（与生图接入口径一致）。
- **API key**：与服务端 `ACESTEP_API_KEY` 同值（存汪柴安全存储）。
- **DiT 模型**：点「测试连接」后从下拉选（`/v1/models`），可留空走缺省。
- 聊天区入口：**「/曲 给旺财写首生日歌」**→ 确认卡（服务端扩写的风格+歌词
  可编辑）→ 🎵 生曲 → 气泡内播放；智能体模式另有 `generate_music` 工具。

协议契约（客户端实现 `app/lib/services/music_gen_service.dart` 为准）：
`/health` 免鉴权秒回（包装格式 `data.status=="ok"`）；`/v1/models` Bearer
（形状 A `data.models[].name` / 形状 B `data.data[].id` 都接）；`/format_input`
LM 增强（caption/lyrics/元数据补全）；`/release_task` 异步下发（客户端固定
`batch_size=1`、`thinking=true`、turbo `inference_steps=8`）；`/query_result`
轮询（status 0=进行中 1=成功 2=失败，result 为 JSON 字符串含 file/
seed_value/metas）；`/v1/audio?path=…` 字节流下载。**取消**：无服务端
cancel 端点，客户端取消 = 掐断轮询（任务自然完成仅占一次队列，结果丢弃）。

## 冒烟测试（真机起服后）

```bash
python smoke_test.py                          # 本机免鉴权
python smoke_test.py http://host:8900 sk-wc-xxx
```

8 项全过 = 契约链路健康：health / models 鉴权三态 / stats / format_input /
release_task(10s 样本) / query_result 轮询终态 / v1/audio mp3 头 / 并发 3 任务。

## 硬件宿主与显存口径

- **16GB 消费卡（5060 Ti 实案）**：
  - **XL turbo 档（4B DiT，缺省）**：`.\start.ps1` 全默认即 XL——
    **int8_weight_only 量化**（XL 档自动注入 `ACESTEP_QUANTIZATION` env，
    补丁见下）+ `-LmOffloadCpu`（起服脚本已在 XL 配方中推荐）。实测
    **显存 6.2G/16G**、60s 歌冷启 61s / **热机 30s/首**。官方口径 8 步蒸馏
    推理（no CFG），步数不必上拉。**2026-11-16 A/B 实听裁决：XL+thinking 开
    （X2）胜出**，已收口为服务端缺省档（客户端不传 model 字段跟随服务端）。
    ⚠️ 量化只走 **env 通道**：`api_server.py` CLI 不认 `--quantization`
    （上游只做在 Gradio/CLI 管线参数里），start.ps1 不传该 CLI 参数。
  - **2B turbo 速度档（`-DitModel acestep-v15-turbo`）**：DiT（~4.7G）+
    1.7B LM（pt 后端）≈ **5.9G 常驻实测**；10s 歌热机 14.1s、120s 中文歌
    ~100s。质量不如 XL（用户实听 turbo 五组对照全数否决），留作快档。
  - **与生图栈（峰值 13.9G）互斥**——同卡同开必爆，错峰使用（双方启动横幅
    与汪柴设置页双向提示）。LM 走 `pt` 后端（Windows）。
- **DGX Spark（GB10 · 128GB 统一内存）**：XL sft（4B DiT）+ 4B LM 全常驻
  顶配档；arm64 装 torch 用 NVIDIA 官方轮/NGC 预装（imagegen 已沉淀）。
- **低配档（≤6GB）**：LM 不装载（`-NoInitLlm` 或脚本 auto），扩写自动降级
  直发——永不阻塞（客户端 compaction 同源纪律）。

### vendor 补丁（clone 后需重打）

1. `patches/api-startup-quantization.patch`：api 启动链原本**不接 quantization**
   （恒 None——上游 `--quantization` 只在 Gradio/CLI 管线参数里，api 层漏接），
   16GB 卡 XL 档必爆。补丁给 `startup_model_init.py` 接上 `ACESTEP_QUANTIZATION`
   env（缺省回落 gpu tier 的 quantization_default）。start.ps1 幂等判断 junction
   同理；patch 重打：

   ```bash
   cd vendor/ACE-Step-1.5 && git apply ../patches/api-startup-quantization.patch
   ```

2. `patches/lm-offload-context-threadsafe.patch`（2026-11-16）：**带歌词
   `/format_input` 必炸 `CUDA error: device-side assert triggered` /
   `Expected all tensors to be on the same device (cuda:0 and cpu)` 根因修复**
   （用户实测「歌词只有第一句正常，后面听不出唱什么」= 歌词从未被 LM 格式化、
   模型裸唱）。`llm_inference.py::_load_model_context`（LM pt 后端 offload
   上下卡上下文）三缺陷：①无锁——生曲 worker 线程与 format 请求线程并发进出，
   一方 `to(cuda)` 半途另一方读到「首参已在卡」就进 forward，撞 cpu 权重即炸；
   ②guard 用 `next(model.parameters())` 只看首参——半卡半内存的混设备态被
   误判「已上卡」，此后每次 format 必炸（持久污染）；③`model.to(device)` 在
   try 之外，16GB 卡显存紧张装载抛异常 → finally 不执行 → 混设备态永驻。
   补丁：`threading.RLock` 串行化上下卡+forward、guard 改 parameters+buffers
   全量判定（混设备态自愈，同设备 `.to` 是 no-op）、装载失败整体回退 cpu。
   同文件第二处（同枚 patch）：`format_sample_from_input` **用户给了歌词就
   原文保留**——官方实现让 LM 自由生成的歌词覆盖用户输入，而 1.7B LM 自由
   段实测产 tokenizer 残渣/复读塌缩行（「PPM，需求说快乐的」×4、「dsite
   情节」），采用即唱垃圾（「后面听不出唱什么」推手之一）；官方 docstring
   口径本就是 "preserved from input"，LM 代写版仅留给空歌词场景。
   验证资产（本目录）：`repro_mixed.py` 注入混设备态断言自愈；
   `poison_test.py` 生曲→format 三回合（带歌词全 200 + **歌词逐字保真**）；
   `poison_concurrent.py` 生曲进行中 4 路并发 format（旧实现必炸时序）。
   重打：

   ```bash
   cd vendor/ACE-Step-1.5 && git apply ../patches/lm-offload-context-threadsafe.patch
   ```

## 与其他服务的共存矩阵

| 同机负载 | 能否共存 | 说明 |
|---|---|---|
| imagegen-server :8899（生图） | **❌ 互斥** | 13.9G + 8-9G > 16G；错峰使用 |
| unsloth :8888 | 视配置 | 原则上同卡错峰 |
| 本地 24B/27B 聊天模型 | ❌ | RAM/显存双挤 |
| DGX Spark | ✅ 全家桶 | 128G 统一内存 |

## 许可

ACE-Step 1.5 挂 **MIT**（对比生图 Qwen-Image 研究许可的商用 go/no-go 负担，
合规账清零）。汪柴只是接入通道；生成内容的原创性/版权责任按 MIT 附带
免责声明由使用者自负（服务启动横幅与 README 同步提示）。

## 排障

- **汪柴报「服务不可达」**：服务没起 / 端口没放行（防火墙 8900 或
  `tailscale serve` 映射；映射的明文监听客户端用 `http://`）。
- **401**：两端 key 不一致（服务端 `--api-key` vs 汪柴安全存储）。
- **首请求极慢**：首启含模型下载（约 10G 级）+ DiT/LM 加载；看控制台
  下载进度条。模型已落盘则预热在 1-2 分钟内。
- **format_input 404/报错**：LM 未装载（纯 DiT 档）——汪柴客户端自动
  降级直发，功能不挂只是没了确认卡改词。
- **429**：队列满（maxsize 200）；正常单人使用到不了。
- **Windows 装 vllm 失败**：用默认 `pt` 后端（脚本默认即 pt，别切 vllm）。
- **diffusers/acestep 版本漂移**：requirements 锁死；重装走依赖闸判定。
