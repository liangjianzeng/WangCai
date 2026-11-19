# 汪柴 × ACE-Step 音乐生成整合方案

> 版本：v1.0 草案（2026-11-15）
> 目标评审人：产品 + 客户端 + 服务端
> 一句话：把 **ACE-Step 1.5**（MIT 许可的开源音乐基础模型）接入旺财聊天区，
> **复刻生图链路的双入口 + 确认卡形态**，客户端纯 Dart 双端同一份代码；
> 服务端只做**启动壳**（直连 ACE-Step 原生异步 API，不重实现端点），
> 与生图栈 16GB 单卡**互斥错峰**。
> 姊妹文档：[image-gen-integration-plan.md](image-gen-integration-plan.md)（形态母版）。

---

## 0. 与生图方案的差异速览（评审先看这张）

| 维度 | 生图（已上线形态） | 生曲（本方案） | 裁决理由 |
|---|---|---|---|
| 服务端形态 | `imagegen-server` 自建协议壳（diffusers 直调 + OpenAI 协议） | **启动壳**（包官方 `acestep-api`，端点零重实现） | ACE-Step 自带生产级 API（队列/鉴权/健康/统计），无缺口可补；再套一层壳=双重排队+双倍运维 |
| 协议形态 | 同步单发 `/v1/images/generations`（b64 一次回） | **异步三步**：`release_task` → 轮询 `query_result` → `GET /v1/audio` 下载 | 原生 API 即异步队列模型；整首歌 20~40s，轮询 2s 间隔开销可忽略，客户端一个 service 内聚 |
| 提示词扩写 | app 侧 `ImagePromptRewriter` + 扩写模型下拉（确认卡流） | **服务端 `/format_input`**（ACE-Step 5Hz LM 原生增强） | 扩写在模型内做：app 侧省掉整个 rewriter 对应物 + apiModels 扩写档配置一整块；确认卡保留（确认前可改词） |
| 扩写降级纪律 | 扩写失败 → 直发原话，永不阻塞 | 同款：`format_input` 失败/LM 未装载 → 直发 `release_task` | compaction 同源纪律，一条不改 |
| 消息落库 | `imagePaths`（PNG） | **`audioPath`（已存在！语音回复同字段）** | `ChatMessage` 零模型改动；气泡渲染另做音乐形态 |
| 播放 | 不需要（看图） | `audioplayers`（**已在 pubspec**，voice_service 在用） | 零新依赖 |
| 许可 | Qwen 研究许可（商用须向通义申请，README 专节 go/no-go） | **MIT**，免费商用二改 | 合规负担清零 |
| 端口 | 8888（unsloth）/ 8899（imagegen 壳） | **8900** | 三服务互不抢端口 |
| 显存 | 生图档峰值 13.9G（TE int4 + DiT GGUF） | 生曲档 ~8-9G（2B DiT + 1.7B LM vllm/pt） | **同卡互斥错峰**（13.9+8 > 16G），口径写进 README 与 health |

---

## 1. 背景与选型

### 1.1 已验证事实（2026-11 调研，非设想）

| 项 | 值 |
|---|---|
| 模型 | [ACE-Step 1.5](https://github.com/ace-step/ACE-Step-1.5)（ACE Studio × 阶跃星辰，2026 主版本，4 月补 XL 4B 系列） |
| 许可 | **MIT**（商用/二改/再分发零限制） |
| 架构 | 5Hz LM 规划器（Qwen3 底座 0.6B/1.7B/4B）+ DiT（2B 常规 / 4B XL）+ 音频 VAE；LM 做 CoT 元数据/歌词/风格蓝图，DiT 出声 |
| 质量 | 官方口径 between Suno v4.5 and Suno v5；1000+ 风格/乐器；50+ 语言歌词（中文实测可唱） |
| 时长 | 10s ~ 600s（10 分钟） |
| 速度 | A100 <2s/首；RTX 3090 <10s/首（turbo 8 步）；5060Ti 预估 20~40s/首（待实测锚定） |
| 显存 | 2B DiT **<4GB**（基础档）；XL 4B ~9G 权重（≥12G 带 offload / ≥20G 免 offload）；LM 0.6B/1.7B/4B 三档 |
| 自带 API | **FastAPI 异步服务 `acestep-api`**（:8001）：Bearer 鉴权、任务队列（maxsize 200、满则 429）、`/health`、`/v1/models`、`/v1/stats`、`/format_input`（LM 扩写）、`/create_random_sample`、编辑任务族（cover/repaint/Vocal2BGM...）、`/v1/audio` 文件下载 |
| 编辑能力 | 翻唱 / 局部重绘 / 人声转伴奏 / 风格参考音频 / LoRA 训练（8 首歌 1 小时 @3090，Gradio 一键） |
| ComfyUI | 有社区节点；对本方案无关（旺柴走 API 不走 ComfyUI） |

### 1.2 候选模型横评

| 模型 | 人声演唱 | 中文 | 时长 | 显存 | API 服务形态 | 许可 | 裁决 |
|---|---|---|---|---|---|---|---|
| **ACE-Step 1.5** | ✅ 词曲唱一体 | ✅ 50+ 语言 | 10s~600s | <4G 起 | ✅ 自带异步 REST + LM 扩写端点 | MIT | **主选** |
| HeartMuLa（2026-01） | ✅ | ✅ 中/英/日/韩/西 | ≤6min | 8~12G | ✗（ComfyUI 整合包为主） | 开源 | 备选：部署最简但无 API 形态，接旺柴反要自建壳 |
| MiniMax Music 3 | ✅ | ✅ | ≤5min | 未知 | 官方平台为主 | 待核 | 观望：本地部署教程尚薄 |
| YuE 7B | ✅ | 一般 | 全歌 | 16G+ 紧张 | ✗ | 开源 | 落伍一代，只作对照 |
| Meta MusicGen | ✗ 纯器乐 | — | 短片段 | 低 | 无原生服务 | MIT | 不满足「唱歌」核心诉求 |
| Stable Audio Open 1.5 | ✗ 音效/短素材 | — | ≤47s | 低 | 有 | STABILITY AI 社区许可（商用受限） | 音效库场景备用，非本方案 |

### 1.3 选型裁决

**主选 ACE-Step 1.5，五条硬理由**：

1. **MIT**——对比 Qwen-Image 研究许可的商用 go/no-go 负担（见 imagegen README 许可节），合规账直接清零。
2. **自带生产级 API 服务器**——队列/鉴权/健康/统计/扩写全有，服务端工作从「写壳」降级为「写启动脚本」。
3. **扩写在模型内**（`/format_input` 端点 + LM CoT）——旺柴 app 侧不需要音乐版 `ImagePromptRewriter`。
4. **16GB 卡能跑**（2B turbo + 1.7B LM），且官方给了按显存的完整配档表。
5. **编辑能力族**（翻唱/Vocal2BGM/重绘/LoRA）是 P2/P3 玩法的现成地基，一次选型吃到后续三期。

HeartMuLa 列为备选：若 P0 实测质量不达预期再切（风险见 §9）。

---

## 2. 汪柴代码现状（本方案复用的地基）

| 地基 | 位置 | 事实 |
|---|---|---|
| **音频字段已存在** | [chat_message.dart:156](../app/lib/models/chat_message.dart) | `audioPath` + `audioMs`（语音回复在用），SQLite 序列化齐全——**音乐消息落库零模型改动** |
| genMeta 溯源列 | [chat_message.dart:175](../app/lib/models/chat_message.dart) | 独立一列（不塞 attachments，2026-11-09 评审定案），生图同款挂 `{seed,size,model,prompt}`——音乐挂 `{seed,duration,model,prompt,lyrics}` |
| 占位不落库纪律 | [image_gen_provider.dart](../app/lib/providers/image_gen_provider.dart) | `ImageGenJobsProvider`（convId→job，杀 App 不留脏消息，500ms 轮询上屏）——音乐版 `MusicGenJobsProvider` 照抄 |
| 确认卡渲染分流 | [agent_workflow.dart:44](../app/lib/widgets/agent_workflow.dart) | `ImageGenConfirmUnit` + `isPendingImageGenCard`（脏 JSON 一律按非卡）——加 `MusicGenConfirmUnit` 同款 |
| 确认卡状态机 | [chat_provider.dart:590-761](../app/lib/providers/chat_provider.dart) | `generateImageDirect`（user 落库→扩写→卡）/ `confirmImageGen`（同 id replace 置 confirmed→起 job）/ `regenerateImageRewrite`（对 original 重扩不滚雪球）——三函数一一对应 |
| 斜杠命令先例 | [image_gen_service.dart:37](../app/lib/services/image_gen_service.dart) + [home_screen.dart:828](../app/lib/screens/home_screen.dart) | `kImageGenSlashPrefix`（'/图 '）在发送入口消费、chip 模式双轨——加 `/曲 ` 同款 |
| 智能体工具先例 | [generate_image_tool.dart](../app/lib/agent/builtin_tools/generate_image_tool.dart) | `ToolDefinition{name,parameters,execute,timeout,isConcurrencySafe:false}` + 「设置关→不注册→模型看不见→不幻觉调用」+ **不过确认流纪律**（自主回合不卡人机） |
| HTTP 客户端范式 | [image_gen_service.dart](../app/lib/services/image_gen_service.dart) | 纯 Dart+dio 零原生依赖（不进 inference_gateway）、单飞 Future 链、CancelToken、超时分档、错误归一化枚举、`instanceOverrideForTest`/`docsDirOverride` 注入口 |
| 播放器已在库 | `app/pubspec.yaml:57` | `audioplayers: ^6.4.0`（voice_service/wake_cue/tts 在用）；`record: 6.2.1`（P2 清唱转伴奏直接可用） |
| 密钥安全存储 | [api_key_store.dart](../app/lib/services/api_key_store.dart) | `SecureApiKeyStore`（Win=DPAPI / Android=Keystore / Linux=libsecret），前缀 `wangcai.apikey.`，key 不进 settings JSON |
| 设置页分节先例 | [image_gen_section.dart](../app/lib/screens/image_gen_section.dart) | `ImageGenSection` 按配置渲染 + 测试连接绿灯/红灯——加 `MusicGenSection` 同款 |
| 落盘目录先例 | [image_gen_service.dart:444](../app/lib/services/image_gen_service.dart) | `{文档目录}/imagegen/YYYYMMDD/`——音乐 `{文档目录}/musicgen/YYYYMMDD/` |

**结论**：客户端是纯增量工作（新 service + 确认卡 + 设置节 + 工具），改动存量文件仅
`home_screen`（斜杠命令分支）、`chat_provider`（三函数）、`agent_workflow`（分流一分支）、
`settings_service`（六字段）、`builtin_tools` 聚合导出——全部有同款先例可照抄。

---

## 3. 总体架构

```
聊天区 (home_screen)
 ├── 入口①【主·P0】「/曲」命令（🎵 chip 是否加 → §10.4 评审拍板）
 │      确定性直调，不经过 LLM（简单聊天模式可用、离线可用、零 token）
 │      → generateMusicDirect：user 落库 → 服务端扩写 → 确认卡 → confirmMusicGen 起 job
 │
 └── 入口②【增益·P1】智能体模式 generate_music 工具
        LLM 判断"该写首歌了"自主调用（不过确认流，与生图同纪律）
                │
                ▼
   lib/services/music_gen_service.dart   ← 唯一实现（纯 Dart + dio）
        ├─ 配置: MusicGenConfig { enabled, baseUrl, model, defaultDuration, apiKey }
        ├─ 密钥: SecureApiKeyStore（id = "acestep-music"）
        ├─ 扩写: POST /format_input（服务端 LM；失败直发，永不阻塞）
        ├─ 提交: POST /release_task → task_id（客户端固定 batch_size=1）
        ├─ 轮询: POST /query_result（2s 间隔；0=进行中 1=成功 2=失败）
        ├─ 下载: GET /v1/audio?path=... → {文档目录}/musicgen/YYYYMMDD/song-<ts>-<seed>.mp3
        ├─ 健康: GET /health（免鉴权，设置页绿灯/chip 置灰依据）
        └─ 产出: audioPath + genMeta → assistant 消息入库上屏（气泡内播放）
                │
                ▼
   tools/musicgen-server（启动壳）→ 官方 acestep-api（Windows :8900）
        └─ ACE-Step 1.5：2B turbo DiT + 5Hz LM 1.7B（队列串行，满 200 则 429）
```

**模式之争的裁决**（与生图同款，评审重点）：
- ❌ 只做智能体：依赖 LLM 工具调用质量；端侧小模型/离线时功能消失；参数（时长/歌词）易被传歪。
- ❌ 只做斜杠命令：智能体讲故事/写诗时无法自主配乐，组合能力缺失。
- ✅ **一个服务双入口**：入口①保下限（永远可用），入口②提上限（LLM 自主）；共享 `MusicGenService`，单飞队列天然互斥排队。

**协议形态的裁决**（与生图不同的关键决策）：

> 生图自建壳是因为 unsloth 端点缺口（TE 拆头不能扩写/聊天）；ACE-Step **无缺口**，
> 再套一层协议壳 = 双重排队 + 双倍运维 + 镜像维护一整套端点契约。故：

- ✅ `tools/musicgen-server` 只做**启动壳**：幂等脚本（venv→依赖闸→模型下载→按配档起服）+ README 口径 + 冒烟脚本；**端点零重实现**，客户端直连原生异步 API。
- 客户端多写的 ~40 行轮询逻辑，换来：少一个 Python 进程、少一层协议镜像、原生队列/429/统计直接可用。

---

## 4. 服务端设计（tools/musicgen-server 启动壳）

### 4.1 目录结构（对齐 imagegen-server 的工程形态）

```
tools/musicgen-server/
├── start.ps1          # Windows 幂等启动（主推，N 卡宿主）
├── start.sh           # Linux/WSL/DGX Spark
├── README.md          # 口径文档：配档/显存/接入/互斥/排障（照 imagegen README 模子）
├── smoke_test.py      # 冒烟脚本（真机起服后全端点过一遍，见 §4.6）
└── models/            # 模型落盘（ACE-Step 权重 + LM checkpoint）
```

### 4.2 启动脚本语义（幂等，照 imagegen start.ps1 纪律）

```powershell
# Windows 宿主（N 卡）：
cd tools\musicgen-server
.\start.ps1 -ApiKey sk-wc-自己的随机串
# 常用开关：-Port 8900 · -LmModel acestep-5Hz-lm-1.7B · -LmBackend pt
#          -OffloadToCpu（显存紧）· -TorchIndex cu128（50 系 Blackwell 默认已是）
```

1. 建 venv（uv 或 python -m venv）→ 依赖闸（`acestep` 包 import 得进就跳过安装）
2. torch 安装走阿里云镜像直拉（官方源 170KB/s 的坑 imagegen 已踩，cu128 对 50 系 Blackwell 必须）
3. 模型没落盘自动下载（HuggingFace/ModelScope 双源，落 `./models/`；2B turbo + 1.7B LM 合计约 10G 级）
4. 组装 `ACESTEP_*` 环境变量 → 前台起服（Ctrl+C 停）；启动横幅打印 MIT 许可与「与生图 8899 互斥」提示

### 4.3 显存配档（官方 GPU 分档表 × 本机实况）

| 宿主 | DiT | LM | backend | 预估显存 | 说明 |
|---|---|---|---|---|---|
| **16GB 单卡（5060Ti 主配方）** | 2B turbo | 1.7B | vllm | ~8-9G | **与生图栈互斥错峰**（生图峰值 13.9G，同开必爆）；生图开着时生曲用 LM-CPU 档 |
| 16GB 生图共存档 | 2B turbo | 0.6B | pt | ~5-6G | 仍不与生图同开（纪律），但可与浏览器等日常负载并存 |
| ≥24G（4090/3090 双 24G） | 2B sft 或 XL turbo | 1.7B | vllm | 12-20G | XL 免 offload 需 ≥20G |
| **DGX Spark（128G 统一内存）** | XL sft | 4B | vllm | 随便 | 全常驻，质量顶配档；arm64 torch 用 NVIDIA 官方轮（imagegen 已沉淀） |
| CPU 兜底 | 2B turbo | — | — | 0 显存 | 能跑很慢，仅验收连通性 |

关键开关（原生环境变量，start 脚本透传）：

| 变量 | 默认 | 说明 |
|---|---|---|
| `ACESTEP_API_HOST` / `ACESTEP_API_PORT` | 127.0.0.1 / 8001 | 启动壳固定 `0.0.0.0` / **8900** |
| `ACESTEP_API_KEY` | 空（免鉴权） | 与旺柴「API key」同值；局域网/公网**必须设** |
| `ACESTEP_CONFIG_PATH` | acestep-v15-turbo | DiT 档（turbo/sft/xl-*） |
| `ACESTEP_LM_MODEL_PATH` | acestep-5Hz-lm-0.6B | LM 档（0.6B/1.7B/4B） |
| `ACESTEP_LM_BACKEND` | vllm | **Windows 用 pt**（vllm Windows 轮子不健全，见 §9 风险） |
| `ACESTEP_OFFLOAD_TO_CPU` / `ACESTEP_LM_OFFLOAD_TO_CPU` | false | 空闲卸载，显存紧开 |
| `ACESTEP_QUEUE_MAXSIZE` | 200 | 队列满 → 429（客户端已归一化处理） |

### 4.4 Windows 适配坑（提前钉死，均为 imagegen 已踩坑的同款）

1. **vllm 装不上 Windows** → `ACESTEP_LM_BACKEND=pt`（官方支持的回退；扩写/CoT 一次调用，速度损失可接受）。
2. **50 系 Blackwell** → torch 必须 cu128+ 阿里云镜像（`start.ps1` 默认值固化）。
3. **Python 版本闸** → 3.11~3.13（diffusers 生态同款纪律；脚本检测 + `QI_PYTHON` 同款 `MC_PYTHON` 覆盖口）。
4. 首请求含模型加载 → 启动即后台预热（照 imagegen「首个请求不会卡十分钟下载」纪律）。

### 4.5 与其他服务的共存矩阵（口径写死进 README）

| 同机负载 | 能否共存 | 说明 |
|---|---|---|
| imagegen-server :8899（生图） | **❌ 互斥** | 13.9G + 8-9G > 16G；README 与双方启动横幅双向提示，错峰使用 |
| unsloth :8888 | 视配置 | unsloth 自身占卡情况同现口径，原则上同样错峰 |
| 本地 24B/27B 聊天模型 | ❌ | RAM/显存双挤，既有互斥口径延伸 |
| DGX Spark | ✅ 全家桶 | 128G 统一内存，生图+生曲+聊天全常驻 |

### 4.6 冒烟脚本（smoke_test.py）

真机起服后一键过全端点（不起模型的契约层没法假 pipe——ACE-Step 队列耦合模型，
故契约测试以**真机冒烟**形式做，客户端解析逻辑由 Dart 单测覆盖，见 §8 P0）：

```text
[1/8] GET  /health                      → code==200, data.status=="ok"
[2/8] GET  /v1/models                   → 含 acestep-v15-turbo（鉴权三态：无 key 401 / 对 key 200 / 错 key 401）
[3/8] GET  /v1/stats                    → jobs/queue 字段齐
[4/8] POST /format_input                → caption/lyrics 增强回包（LM 档）
[5/8] POST /release_task (10s 样本)     → task_id 下发
[6/8] POST /query_result 轮询至终态     → status 1；seed_value/metas/file 齐
[7/8] GET  /v1/audio?path=...           → 音频字节 >0，mp3 头
[8/8] POST /release_task ×3 并发        → 队列串行不崩、无 429（maxsize 200 远够）
```

---

## 5. 客户端详细设计

### 5.1 MusicGenService（新增 `app/lib/services/music_gen_service.dart`，~250 行）

```dart
class MusicGenConfig {
  final bool enabled;
  final String baseUrl;      // 默认 Win: http://127.0.0.1:8900 / 其余平台空需手填
  final String model;        // 空 = 省略 model 字段走服务端缺省（imagegen 同款口径）
  final int defaultDuration; // 默认 120s（§10.4 拍板）
  final String apiKey;       // 内存态，SecureApiKeyStore id = 'acestep-music'
}

class MusicGenResult {
  final String path;         // 落盘 mp3 绝对路径
  final int seed;            // 从 query_result.seed_value 取实际值
  final int duration;        // 实际时长
  final Map<String, dynamic> metas; // bpm/keyscale/timesignature（气泡文案与 genMeta 用）
  final int ms;
  Map<String, dynamic> metaJson(String prompt, String lyrics, String model) => {...};
}

class MusicGenService {
  Future<MusicGenFormat> format({...});    // /format_input 包装（失败抛/返回 failed 标记，双态由调用方定）
  Future<MusicGenResult> generate({      // release_task → 轮询 → 下载 → 落盘
    required MusicGenConfig config,
    required String prompt,              // caption（风格描述）
    String? lyrics,                      // 歌词（空 = 纯器乐/LM 生成）
    int? durationSec, int? seed,
    String format = 'mp3',
  });
  Future<MusicGenHealth> checkHealth(...); // /health 免鉴权 + /v1/models Bearer（绿灯/下拉）
  void cancelActive();                   // 取消 = 停轮询（无服务端 cancel 端点，见 §9）
}
```

要点（全部照 `image_gen_service.dart` 先例）：

- **纯 Dart + dio 零原生依赖**，不进平台网关（平台分支纪律不适用于纯 HTTP 客户端）。
- **单飞队列**：Future 链排队（不用 package:synchronized，lint 纪律）；取消用 CancelToken。
- **异步三步内聚**：`release_task` 固定 `batch_size=1`（显存与时长账，要 N 首就排队 N 次）；
  轮询 `/query_result` 2s 间隔；整体 `Future.timeout` 按时长分档。
- **超时分档**：≤60s 歌 → 180s；≤180s → 300s；>180s → 600s（轮询预算含排队与首载）。
- **错误归一化**：`MusicGenErrorKind{ notConfigured, unreachable, timeout, unauthorized,
  serverBusy(429), server, decode, cancelled }`，文案区分「服务未启动/防火墙 8900/key 错/队列满」。
- **落盘**：`{文档目录}/musicgen/YYYYMMDD/song-<ts>-<seed>.mp3`（`docsDirOverride` 测试注入口同款）。
- **seed**：缺省 `use_random_seed=true` 服务端随机，结果从 `seed_value` 回读存 genMeta——
  「同 seed 重生成」与生图同款溯源。

### 5.2 确认卡流（改 `chat_provider.dart`，三函数镜像）

```text
用户「/曲 给旺财写首生日歌」
  ① generateMusicDirect(convId, text)
     ├─ 剥 '/曲 ' 前缀；同会话已有在飞 job → 写「🎵 已有生曲任务进行中」
     ├─ user 消息落库（剥前缀原文）
     ├─ 扩写：POST /format_input {prompt: 原话, lyrics:"", param_obj:{duration,language:"zh"}}
     │    ├─ 成功 → 卡面消息落库：
     │    │    genMeta = { pendingMusicGen:true, original:原话, confirmed:false,
     │    │               formatted:{prompt, lyrics, duration, bpm?, key_scale?} }
     │    │    content = formatted.prompt（卡面主文本）
     │    └─ 失败/LM 未装载/开关关 → 直发 ②（compaction 同源降级纪律，永不阻塞）
  ② confirmMusicGen(convId, pendingId, {edited: 歌词+风格编辑稿, useOriginal:bool})
     ├─ 同 id replace：genMeta 置 confirmed:true + finalPrompt
     ├─ musicGenJobsProvider 占位（不入库，杀 App 不留脏消息）
     ├─ POST /release_task {prompt, lyrics, thinking:true, audio_format:"mp3",
     │                      audio_duration, use_random_seed/seed}
     ├─ 轮询 → 下载 → assistant 消息落库：
     │    content = '🎵 生成 · 3:02 · seed 12345 · 21.3s · BPM 120'
     │    audioPath = 落盘 mp3；genMeta = MusicGenResult.metaJson(...)
     └─ 失败 → 错误文案 + 「重发即可重试」提示（imagegen 同款文案形态）
  ③ regenerateMusicFormat(convId, pendingId)
     └─ 对 original 再调 /format_input 刷新卡面（失败保持现卡不动）
```

**确认卡组件**（新增 `widgets/music_gen_confirm_card.dart` ← 照 `image_gen_confirm_card.dart`）：
可编辑多行歌词 TextField（预填 LM 生成稿）+ 风格行（只读展示 LM 增强 caption）+ 时长调节
（滑杆 10~300s 或档位下拉）+ 四键：**🎵 生曲 / 用原话 / 重扩 / 取消**；job 在飞禁键。
/job 在飞禁键与 500ms 轮询上屏语义同 imagegen。

**genMeta 契约（单真源）**：

```json
{
  "kind": "music",
  "seed": 12345, "duration": 182, "format": "mp3", "ms": 21300,
  "model": "acestep-v15-turbo",
  "prompt": "欢快的儿童生日歌，木吉他+口琴",
  "lyrics": "[Verse]\n旺财旺财...",
  "metas": {"bpm": 120, "keyscale": "C Major", "timesignature": "4"}
}
```

### 5.3 斜杠命令与入口（改 `home_screen.dart`）

- `kMusicGenSlashPrefix = '/曲 '`（`music_gen_service.dart` 导出，`/图` 同款消费点：
  发送入口前缀判定 → `generateMusicDirect`）。
- 🎵 chip 是否加：**建议 P0 先只上 `/曲`**（输入栏已有 🎨，chip 面积紧张；评审拍板 §10.4）。
- 服务不可用降级：health 失败 → 提示文案指向设置（chip 若加则置灰 + tooltip）。

### 5.4 气泡渲染与播放（改 `chat_bubble.dart` 或新 `widgets/music_bubble.dart`）

- 消息形态：`role=assistant, audioPath != null, genMeta.kind=="music"` → 渲染 **MusicBubble**：
  ▶/⏸ 播放按钮 + 进度条 + 时长 + 歌词折叠查看（genMeta.lyrics）+ 「同 seed 重生成」快捷入口（P1）。
- 播放用 `audioplayers`（已在 pubspec；voice_service 有播放先例）。注意与语音回复的互斥：
  同一时间只允许一路音频（全局 AudioPlayer 单例或按会话互斥，实现时对齐 voice 既有口径）。
- **LRC 滚动歌词（P1 候选，开放项）**：ACE-Step README 宣称 LRC 时间轴生成，但**原生 API
  `query_result` 回包未见 lrc 字段**——P0 不依赖；P1 实测（LM CoT 歌词自带 `[Verse]` 结构标记，
  或退路：客户端按行均分时长做伪滚动歌词）。玩法价值高，工程量小。
- **语音消息的 audioPath 与音乐共用一个字段**：渲染分流判据 = `genMeta.kind=="music"`
  （无 genMeta 或 kind 缺失 → 走既有语音气泡，向后兼容老消息）。

### 5.5 智能体工具（新增 `agent/builtin_tools/generate_music_tool.dart`）

```dart
ToolDefinition createGenerateMusicTool({
  required Future<MusicGenConfig> Function() configLoader,
  void Function(MusicGenResult result, String prompt, String model)? onGenerated,
  MusicGenService? service,   // 测试注入口
}) => ToolDefinition(
  name: 'generate_music',
  isConcurrencySafe: (_) => false,   // 服务端队列串行，独占执行（同 export_file/generate_image）
  timeout: const Duration(minutes: 10),  // 覆盖 300s 档预算 + 排队余量
  description: '调用本地 ACE-Step 音乐生成服务写歌。当用户要求「写首歌/唱歌/配乐/'
      '生日歌/BGM」，或你的回答需要一段音乐时调用。返回本地音频路径并自动出现在聊天区。'
      '支持歌词（会唱）或纯器乐；默认约 2 分钟。',
  parameters: { /* prompt(必填 风格描述), lyrics(可选 歌词, 支持 [Verse]/[Chorus] 结构标记),
                 duration(可选 秒, 10-300), seed(可选) */ },
  execute: ...,
);
```

- 注册：`builtin_tools.dart` 聚合导出；接入层按 `musicGenEnabled && lastHealthOk` 过滤
  （关了设置模型根本看不见，不幻觉调用——weather/web_search 先例）。
- **不过确认流**（纪律照抄 `generate_image_tool.dart` 头注释）：智能体回合里 prompt 本就是
  LLM 按工具描述写的完整稿，再套确认会把自主回合卡死在人机上。
- `onGenerated` 回调（chat_provider 传）：以 `audioPath + genMeta` assistant 消息落库，重进可回看。

### 5.6 设置节（新增 `screens/music_gen_section.dart` + `settings_service.dart` 六字段）

| 字段 | 默认 | 说明 |
|---|---|---|
| `musicGenEnabled` | false | 总开关（门控斜杠命令 + 工具注册，webSearchEnabled 同语义） |
| `musicGenBaseUrl` | '' | 空 = Windows 回落 `http://127.0.0.1:8900`，其余平台视为未配置 |
| `musicGenModel` | '' | 空 = 服务端缺省；测试连接后从 `/v1/models` 下拉选 |
| `musicGenDefaultDuration` | 120 | 默认时长档（60/120/180/300 下拉） |
| `musicGenFormatEnabled` | true | 确认卡扩写开关（关 = 直发；降级纪律兜底） |
| 密钥 | — | `SecureApiKeyStore` id=`acestep-music`，不进 settings JSON |

「测试连接」：`GET /health`（免鉴权）测可达 + `GET /v1/models`（Bearer）测密钥与下拉数据源，
绿灯「已连接（acestep-v15-turbo）」/红灯带归一化文案——`ImageGenHealth` 同款双步检查。

### 5.7 与生图链的互斥与联动

- 设置页文案双向提示：「与图像生成服务（8899）共用 16GB 显存，同开必爆——错峰使用」；
  生图设置节加对称提示。
- P1 联动玩法：生图确认卡旁边加「🎵 给这张图配首歌」——把已确认的生图 prompt 塞进
  `generateMusicDirect`（纯文本传递，零耦合；评审觉得好玩就排）。

---

## 6. 数据与消息流约定

- 一条生曲 assistant 消息 = `ChatMessage(role: assistant, content: 摘要文案,
  audioPath: <mp3 路径>, genMeta: <§5.2 契约 JSON>)`；**不入 `imagePaths`/`attachments`**。
- 文件落盘：`{文档目录}/musicgen/YYYYMMDD/song-<ts>-<seed>.mp3`；先只增不删（P2 定清理策略，
  与 imagegen 同口径；3 分钟 mp3 ≈ 3MB，量级无忧）。
- 占位（生成中）不入库：`MusicGenJobsProvider`（convId→job{prompt, duration, startedAt}），
  杀 App 不留「正在生成」脏消息——imageGenJobsProvider 评审定案的同款纪律。
- 确认卡消息（pendingMusicGen）**入库**（与 imagegen 一致——重进会话确认卡还在，可继续确认）。
- 失败消息文案带原 prompt/lyrics，重发即可重试（imagegen 文案形态）。

---

## 7. 平台差异矩阵

| 能力 | Windows（本机宿主） | Linux（局域网客户端） | DGX Spark |
|---|---|---|---|
| `/曲` 确认卡生曲 | ✅ 127.0.0.1:8900 | ✅ 手填 LAN 地址 | ✅ tailnet 远程 |
| 智能体工具 | ✅ | ✅（同一实现） | ✅ |
| 密钥存储 | DPAPI | libsecret（fail-open 兜底） | 同 Linux |
| 气泡播放 | audioplayers ✅ | ✅ | ✅ |
| 服务端宿主 | ✅（LM 用 pt 后端） | WSL 自测 / 正式宿主均可 | ✅ XL 顶配档 |
| 依赖前提 | musicgen-server 启动壳跑起 | 防火墙放行 8900 | NGC/arm64 torch 预装 |

无任何编译期平台分支——纯 Dart 客户端；服务端平台差异全部收敛在启动壳脚本里。

---

## 8. 分期与验收标准

### P0（主链路，约 2 天）
`music_gen_service.dart` + 启动壳 + 斜杠命令 + 确认卡流 + 气泡播放
- [ ] Win 端：`/曲 给旺财写首生日歌` → 确认卡（LM 扩写稿可编辑）→ 生曲 → 气泡内播放，3 分钟歌全程 ≤5 分钟
- [ ] 速度锚定：5060Ti 120s 歌实测耗时落档（超时分档据此校准）
- [ ] 扩写降级：LM 未装载（0.6B 档关）/ format_input 失败 → 直发生曲，流程不卡死
- [ ] 断连场景：服务停 → 提示文案 + 重试；队列满 429 → 「服务端正忙」归一化文案
- [ ] 取消：确认卡取消/占位卡取消 → 停轮询不落结果，后续请求不受影响
- [ ] 单测（Dart）：release_task/轮询状态机/终态解析/seed_value 回读/401/429/超时/decode/落盘/取消 ≥12 条；
     chat_provider 确认卡状态机（编辑/用原话/重扩/开关 off 直发/失败直发/在飞互斥）≥10 条——照 imagegen 21 条清单摸底
- [ ] 冒烟 smoke_test.py 8 项全绿

### P1（智能体工具 + 打磨，约 1.5 天）
- [ ] `generate_music_tool` 条件注册 + 工具卡渲染；设置关闭断言工具列表不含
- [ ] 智能体模式：「写首关于秋天的歌并朗诵一段」→ 自主调用，歌进聊天区
- [ ] MusicBubble 播放器打磨（进度/时长/歌词折叠）；同 seed 重生成按钮
- [ ] LRC/伪滚动歌词实测与落地（开放项收敛）
- [ ] 设置节完整版（模型下拉/时长档/测试连接）

### P2（玩法扩展，择期）
- 「🎵 随机来一首」（`/create_random_sample` 端点现成）
- 翻唱/Vocal2BGM：录音（record 已在库）或选音频上传 → 伴奏/翻唱（`task_type=cover`，multipart 上传）
- 历史 mp3 清理策略；音频导出/分享（share_service）；格式设置（wav/flac）
- 生图确认卡「给这张图配首歌」联动

### P3（进阶，择期）
- LoRA 炼声：8 首歌炼自己风格（服务端 Gradio 一键训练 / 或 Side-Step CLI），壳加 lora 管理与 `model` 参数透传
- 多 Track 叠加（Suno Studio 式 Add Layer，`task_type=lego/complete`）

### 工作量汇总

| 块 | 量 |
|---|---|
| 启动壳（脚本+README+冒烟） | 0.5 天 |
| MusicGenService + 单测 | 1 天 |
| 确认卡流 + 斜杠命令 + 气泡 | 1 天 |
| 设置节 + 工具 | 0.5 天 |
| 联调 + 速度锚定 + 文档同步 | 0.5 天 |
| **P0+P1 合计** | **≈3.5 天** |

---

## 9. 风险与对策

| 风险 | 影响 | 对策 |
|---|---|---|
| **生曲与生图同卡互斥**被用户无视双开 | OOM 双崩 | 双向设置页提示 + 双方启动横幅 + README 互斥矩阵；后续可做 health 探测互斥（发现 8899 在跑就黄灯警告） |
| vllm Windows 轮子不健全 | LM 起不来 | `ACESTEP_LM_BACKEND=pt` 回退（官方支持档）；启动脚本显式传参 |
| 50 系 Blackwell torch 兼容 | 装依赖卡死 | cu128 + 阿里云镜像固化进 start.ps1（imagegen 已实证） |
| 无服务端 cancel 端点（API 文档未提供） | 取消后服务端仍跑完该任务 | 客户端取消=停轮询不落结果；任务自然完成仅占一次队列；列开放项（上游 acestep 反馈或壳层加 cancel） |
| LRC 时间轴 API 回包未见字段 | P1 滚动歌词落空 | 退路：`[Verse]/[Chorus]` 结构标记 + 时长均分做伪滚动；P0 不依赖 |
| LM 质量不稳（扩写稿跑偏/歌词结构错） | 确认卡体验差 | 确认卡可改可「用原话」；`constrained_decoding`（默认开）保结构化输出；温度可调 |
| 5060Ti 实际速度远慢于预估 | 超时分档误杀 | P0 首日速度锚定实测校准；「首次约 X 分钟」占位文案 |
| mp3 大文件 b64/流式内存尖峰 | 低端机压力 | 走 `GET /v1/audio` 直接下载字节流落盘（不走 b64 JSON），dio ResponseType.bytes |
| 队列排队 + 客户端单飞双排队叠n | 等待感不透明 | 占位卡显示已等待秒数（elapsedSecs 同款）；query_result 含 queue_position 可展示 |
| HeartMuLa 备选切换成本 | 选型翻案 | 客户端 service 层隔离协议（MusicGenService 单点），翻案只换 service 实现与壳；app 其余零动 |

---

## 10. 附录

### 10.1 ACE-Step 原生 API 契约速查（官方 docs/zh/API.md 整理）

```http
# ① 提交任务
POST /release_task
Authorization: Bearer ***
{ "prompt": "欢快的流行歌曲",          # caption 别名
  "lyrics": "[Verse]\n...",            # 空 = 纯器乐/LM 代写
  "thinking": true,                   # LM 生成音频码（质量增强，推荐 true）
  "audio_format": "mp3",              # mp3/wav/flac
  "audio_duration": 180,              # 10-600s；缺省 LM CoT 补
  "bpm": 120, "key_scale": "C Major", "time_signature": "4",   # 可选
  "use_format": false,                # 已 format_input 过则 false（别二次增强）
  "use_random_seed": true, "seed": -1,
  "batch_size": 1,                    # 客户端固定 1
  "inference_steps": 8,               # turbo 推荐 8
  "task_type": "text2music" }         # cover/repaint/lego/extract/complete（P2）

200 → { "data": { "task_id": "...", "status": "queued", "queue_position": 1 } }

# ② 轮询（2s 间隔）
POST /query_result
{ "task_id_list": ["..."] }
# status: 0=进行中 1=成功 2=失败
# 成功 result(字符串数组) 解析: file="/v1/audio?path=..." / seed_value="12345"
#        metas={bpm,duration,genres,keyscale,timesignature} / lm_model / dit_model

# ③ 下载
GET /v1/audio?path=%2Ftmp%2Fapi_audio%2Fabc.mp3   → 音频字节流

# 扩写（确认卡用）
POST /format_input  { "prompt": "...", "lyrics": "...", "param_obj": "{\"duration\":120,\"language\":\"zh\"}" }
# → { caption, lyrics, bpm, key_scale, time_signature, duration, vocal_language }

# 其他
GET /health（免鉴权，返回包装格式 data.status="ok"）
GET /v1/models（DiT 档列表 + default_model）
GET /v1/stats（队列深度/平均耗时——占位卡排队展示用）
POST /create_random_sample（随机样例 → P2「随机来一首」）
```

- 错误格式：HTTP 层 `{"detail": "..."}`（400/401/404/415/429/500）；业务层包装
  `{"code":200,"error":null,"data":...}`——客户端归一化两种都要接。
- 参数 snake/camel 双命名均收（客户端统一 snake_case）。

### 10.2 联调脚本（起服后一键验证）

```bash
curl -s http://127.0.0.1:8900/health | head -c 200
curl -s -X POST http://127.0.0.1:8900/release_task \
  -H "Authorization: Bearer $MUS_KEY" -H "Content-Type: application/json" \
  -d '{"sample_query":"一首给柴犬的生日歌，欢快木吉他","audio_duration":30,"thinking":true}' \
  | jq -r '.data.task_id'
# 拿 task_id 轮询 query_result 至 status==1，再 curl "/v1/audio?path=..." 落盘播放
```

### 10.3 一次性配置备忘（已完成项打勾，2026-11-16）

- [x] `tools/musicgen-server` 启动壳入库（start.ps1/start.sh/install_deps.ps1/README/smoke_test.py）
- [x] 模型落盘：acestep-v15-turbo（2B）+ acestep-5Hz-lm-1.7B（9.6GB，ModelScope 直连 12.5min）
- [x] Windows：LM backend=pt 固化；torch 2.7.1+cu128 三级取轮（本地 wheels/ → 阿里云 -f → 官方兜底）
- [x] API key（`ACESTEP_API_KEY`）与旺柴安全存储对齐（默认免鉴权，局域网部署设 key）
- [ ] 防火墙 8900 入站规则（**需管理员**，局域网部署一次性：`netsh advfirewall firewall add rule name="ACE-Step API" dir=in action=allow protocol=TCP localport=8900`）
- [x] README（主仓）接入节 + CHANGELOG 条目

### 10.4 评审需拍板的 5 个问题

1. **入口①形态**：仅 `/曲` 命令，还是加 🎵 chip？（建议：P0 仅命令，P1 视输入栏空间再定）
2. **默认时长档**：120s（一首标准歌体量，生成 ~30s 级）还是 60s（更快出声）？（建议 120）
3. **扩写归属**：服务端 `/format_input`（本方案主推）vs 复用生图的 app 侧扩写模型档？（主推前者：少一整块配置，且 LM 懂音乐结构）
4. **音频生命周期**：只增不删到什么时候定清理策略？（与 imagegen 同 P2 一并定）
5. **与生图的显存互斥**要不要做成硬互斥（health 探测 8899 在跑则拒绝起服）还是软提示（现状建议软提示 + 设置页黄灯）？

---

## 11. 实施收口记录（2026-11-16 全量实施 + 真机验证全绿）

方案 §8 P0/P1 全部交付，真机（5060Ti 16GB）端到端验证通过。以下为实测数据
与实施偏差（评审口径以本节为准）。

### 11.1 真机实测锚定（超时分档据此校准）

| 项 | 实测值 |
|---|---|
| 模型下载 | ModelScope `ACE-Step/Ace-Step1.5` 9.6GB（29 文件）直连 **12.5 分钟**（~13MB/s） |
| torch 2.7.1+cu128 轮子（3.1GB） | 阿里云 pytorch-wheels 镜像 **4-5.7MB/s**（官方源 170KB/s 实锤，24 倍差） |
| 起服常驻显存 | **5.9G**（2B turbo DiT + VAE + LM 1.7B pt 后端，15.93GB 卡） |
| 10s 样本歌（含首次装载） | **39.0~39.5s** |
| 10s 样本歌（热机） | **14.1s**（live Dart 全链实测） |
| 120s 中文歌词完整歌 | **~100s**（热机；120.02s/48kHz stereo/128kbps ffprobe 实证） |
| 服务端任务统计 | 6 任务 6 成功 0 失败，avg_job_seconds 16.8s |
| 确认曲 | 「旺财旺财 小小柴犬…」民谣 120s（BPM 120 / D major / 4/4 CoT 元数据回读） |
| 客户端单测 | service 20/20 + 确认卡状态机 12/12；全量回归 **1533 passed** |
| analyze | 音乐全链零新增告警 |

### 11.2 实施中钉死的三坑（上游/环境实锤）

1. **api 层无视 `ACESTEP_CHECKPOINTS_DIR`**：model_downloader 尊重该 env，
   但 api 层（`runtime_helpers.py`/`llm_readiness.py`/`startup_model_init.py`）
   **硬编码 `project_root/checkpoints`**——起服后首请求把整个仓重新下载到
   `vendor/ACE-Step-1.5/checkpoints/`（双份 10G 险些发生）。解法：**junction**
   `vendor/ACE-Step-1.5/checkpoints → models/checkpoints`（start.ps1 幂等创建，
   零上游改动）。
2. **mp3 导出硬依赖 ffmpeg**：缺 ffmpeg 时任务 **status=1 但 `file` 为空串**
   （`[AudioSaver] MP3 export failed without fallback`）——静默半失败，客户端
   会拿到 decode 错误。解法：`bin/ffmpeg.exe`（npmmirror 静态构建 b6.1.1，
   82MB）前置 PATH（start.ps1 缺失时黄字提示）。
3. **PowerShell 相对路径调用**：`& $py`（`$py=.venv\Scripts\python.exe` 裸相对）
   报 CommandNotFoundException——必须 **绝对路径** Join-Path。

另有：GBK 控制台打印 ✅ 崩（smoke 用 `-X utf8` 跑）；`/query_result` 的
`result` JSON 实际无 `seed_value` 字段（API 文档有、本 build 无）——客户端
seed 回读失败自动落随机 seed（同 seed 复现能力等上游补齐，开放项）；
`/v1/models` 懒加载期返回空表（客户端已兼容）。

### 11.3 交付物清单（全部入库）

- 服务端：`tools/musicgen-server/{start.ps1,start.sh,install_deps.ps1,README.md,smoke_test.py,.gitignore}`
- 客户端：`music_gen_service.dart` / `music_gen_provider.dart` /
  `music_gen_confirm_card.dart` / `music_bubble.dart` / `music_gen_section.dart` /
  `generate_music_tool.dart` + 八个存量文件的镜像式接入（chat_provider /
  home_screen / agent_workflow / chat_bubble / settings_service /
  settings_provider / builtin_tools / settings_screen）
- 测试：`test/services/music_gen_service_test.dart`（20）+
  `test/providers/chat_music_gen_pending_test.dart`（12）+
  `test/services/music_gen_live_test.dart`（真机三重门，服务不在跳过不假败）

### 11.4 遗留开放项（P2 按 §8 顺延）

- `/曲` chip 是否加（§10.4-1 未拍板，P0 仅命令）；LRC 滚动歌词（§5.4 退路
  伪滚动，P1 遗留未做）；`seed_value` 字段上游缺失；服务端 cancel 端点；
  翻唱/Vocal2BGM/LoRA（P2/P3）；历史 mp3 清理策略（与 imagegen 同 P2）。

### 11.5 质量升级收口（2026-11-16 用户实听裁决）

首验后用户反馈「口齿不清 / 音乐重复」，两轮 A/B 实听定配方
（`ab_results/` + `docs/ab-player.html` 试听页，同一首 60s 中文歌词歌）：

- **第一轮 turbo 2B 五组对照（E1-E5）**：steps 8→20、thinking 开→关、
  咬字 prompting、repetition_penalty 各旋钮单变量对照——**用户全部否决**，
  2B 档天花板到此。
- **第二轮 XL turbo（4B DiT）**：模型 19.9G（ModelScope 12min），int8
  量化 + LM 卸载 CPU。踩坑：`api_server.py` CLI **不认 `--quantization`**
  （上游只做在 Gradio/CLI 管线参数），量化只走 `ACESTEP_QUANTIZATION`
  env 通道（vendor 补丁）。实测显存 **6.2G/16G**、60s 歌冷启 61s /
  **热机 30s/首**；官方口径 8 步蒸馏（no CFG）不必上拉步数。
- **裁决**：**X2（XL + thinking 开）胜出**，已收口默认——start.ps1
  缺省档翻 XL turbo（量化自动注入 + LM 卸载自动开，裸 start 即胜出
  配方）；客户端 `thinking=true` / `inference_steps=8` / 不传 model
  字段（跟服务端缺省），**零改动即对齐**。XL 上 thinking 反超关档，
  turbo 上的「重复感嫌疑」结论不外推。
- **实战首曲**：《慢红尘（微醺版）》180s 全稿直出（X2 配方，用户点词）。

---

*参考：[ACE-Step 1.5 GitHub](https://github.com/ace-step/ACE-Step-1.5) ·
[官方 API 文档](https://github.com/ace-step/ACE-Step-1.5/blob/main/docs/zh/API.md) ·
[IT-Jim 2026 开源音乐模型横评](https://www.it-jim.com/blog/best-open-source-ai-music-generator) ·
母版方案 [image-gen-integration-plan.md](image-gen-integration-plan.md)*
