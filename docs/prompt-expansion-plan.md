# 提示词扩写统一方案 v2 —— 模型来源可选 + 提问确认框架 + 素材输入链条 + API 直驱（prompt-expansion-plan）

> 状态：**提案 v2.1（开放问题已全部收口，待开工放行）**，2026-11-17。
> v2.1：§11 四项开放问题按推荐裁决（详见 §11 决策记录）。
> v1 命题：扩写模型三模态可选（已加载 LLM 复用 / 本地 NPU / API），
> 多轮提问确认框架，业界成熟方案调研。
> **v2 增补（用户同日）**：①提问默认 auto；②localNpu 页签内一键加载、
> 「是否默认加载」可设置、无 NPU 能力整个档位忽略；③视频 auto 链落 :8899；
> ④工坊多模态配置**收敛到「多模态设置」集中管理**；⑤**素材输入链条**——
> 音乐/图像资产复用到视频（一首歌出 MV、当 BGM、图生视频用刚生成的图）；
> ⑥**模型全链去写死**：每个方案默认 + 两个主流高效备选；⑦**API 模式
> 直接驱动三场景**（不只扩写，生成本身也能走 API 网关）。

---

## §0 一页纸决策

1. **扩写来源四源**：`serverNative`（音乐 5Hz LM）→ `loadedLlm`（:8899 TE
   chat / 本地引擎已加载模型）→ `localNpu`（本地引擎；未加载页签内一键加载；
   无 NPU 能力整档隐藏）→ `api`。**优先级 = 默认链，页签内可钉**；视频 auto
   落 `loadedLlm(:8899)`。
2. **按通道扩写**：音乐 caption/歌词/元数据、图像 画面+负面、视频 场景/运动/
   运镜——每通道 `preserve` 纪律（用户给过的逐字保留），机器校验强制。
3. **提问框架 ClarifyLoop**：缺口检测→≤2 问→草稿→统一确认卡→采用；
   **默认 auto**（缺口才问），off/always 可配，任何环节可「直接出」，
   永不阻塞。
4. **模型去写死**：新增 `GenerationModelRegistry`（settings 数据，非代码常量）；
   每个「模态 × 来源方案」= 默认模型 + **两个主流高效备选**；本地模型清单
   服务端 `GET /v1/models` 拉取，app 不再持有任何模型名分支。
5. **API 直驱三场景**：图像/音乐/视频统一「本地壳 ↔ API 网关」双通道；
   adapter 三族（openai 同步 / 异步 task / 壳私有）；生图/生曲占卡错峰期，
   API 档是合法出口（互斥预警的泄压阀）。
6. **多模态设置 tab**：工坊内集中管理三服务地址/开关/模型/扩写/提问/
   素材链策略；设置页原三 section 收敛为「前往工坊设置」深链卡。
7. **素材输入链条**：画廊（文件系统真源）为枢纽——图像资产 → i2v 首帧、
   音乐资产 → BGM（视频壳 ffmpeg mux）/ MV（分镜×片段 concat+mux）、
   片段/封面回链母资产（lineage 写 sidecar，画廊可溯源）。

---

## §1 现状盘点（2026-11-17 实查）

### 1.1 扩写现状

| 模态 | 现状 | 模型来源 | 确认流 |
|---|---|---|---|
| 图像 | `ImagePromptRewriter` → `OpenAiService.chatCompletionOnce`（30s 非流，异常折叠原文直通） | :8899 壳 TE chat；`imageGenRewriteModelId` 可选 apiModels 档（半可配） | ✅ 确认卡 + 对原文重扩 |
| 音乐 | `MusicGenService.format()` → :8900 `/format_input`（5Hz LM：caption+歌词+元数据） | **只有服务端 5Hz LM** | ✅ 确认卡 + `_ExpansionCard` + 密度预警 |
| 视频 | **无扩写**（原话直进 release） | —— | ❌ |

### 1.2 模型写死点位清单（v2 要消灭的）

| 点位 | 现状 | 收敛方向 |
|---|---|---|
| `music_gen_service.dart` `kMusicGenDefaultModel='acestep-v15-xl-turbo'` + `'model'` 字段 | app 常量 + 空串走服务端缺省 | Registry 默认+备选；壳 `/v1/models` 拉取校验 |
| `video_gen_service.dart` `kVideoGenDefaultModel='ltx-video-2b'`、`kVideoGenModels=['ltx-video-2b','wan-i2v-1.3b']` | **app 写死清单**（壳 MODEL_CHOICES 演进即脱节） | 壳拉取 + Registry 候选（含 `api:` 前缀档） |
| `image_gen_service.dart` 生图模型名（=服务端扫描目录注册名） | 手填字符串 | Registry + `/v1/models` 下拉 |
| 扩写模型：音乐无选择、图像半可配、视频无 | 三模态三套逻辑 | §3 统一四源 × Registry |

### 1.3 可复用通道（全部已存在，不造新 HTTP 栈）

- `OpenAiService.chatCompletionOnce`（OpenAI 兼容非流式单发）。
- `InferenceBackend`（Android JNI llama.cpp / Windows LocalServerInference）：
  `isModelLoaded()`、未加载即抛（快速失败）、`completionWithMessages`。
- :8899 `/v1/chat/completions`（TE 常驻 = 已加载 LLM，16GB 实测 2.0s/80tok）。
- :8900 `/format_input`（5Hz LM 原生口径）。
- **视频壳已支持 `image_path`**（`server.py:281` i2v 校验，同机本地路径直用——
  素材链条 i2v 复用**零壳改动**）；ffmpeg 定位三档已在壳内（PATH→
  imageio-ffmpeg→占位）——BGM/MV 的 mux 有现成执行体。
- 视频壳网关模式 `api_gateway.py` + `videogen-gateway` key（API 直驱的视频
  先例，抽象推广到图/音）。

---

## §2 业界成熟方案调研

| 产品/机制 | 做法 | 吸收 |
|---|---|---|
| Suno/Udio | 歌词与风格分离双栏；[Verse]/[Chorus] 结构标记 | 音乐三通道 + 歌词保守纪律 |
| Midjourney /describe & prompt suggest | 多候选并行供选 | 「出两版选 1」档位；重扩=对原文重生成 |
| Krea/Firefly Enhance + locks | 一键增强 + 锁定字段只扩其余 | 通道级 `preserve` 形式化 |
| 可灵/即梦 智能改写 + **音乐 MV 模式** | i2v 不改主体；**上传音乐 → 分镜生成 → 成片** | §5 MV 管线原型参照（分镜×片段×拼接） |
| Perplexity/Notion AI 追问；CLAM 系澄清研究 | 预算内少而准、可跳过、增益>成本才问 | ClarifyLoop 判据；**默认 auto** |
| Cursor plan-confirm | 草稿→编辑→确认→执行 | 三模态统一 `PromptDraftCard` |
| Suno Studio / 一帧秒创 / Kapwing auto-MV | 音乐驱动的整歌视频=分段生成+时间轴组装 | §5 MV 分期（先手动分镜后自动） |
| fal/302/硅基流动 类聚合网关 | 一个 key 多模型下拉、成本透明 | §6 API 直驱 + Registry 候选的成本标注 |

**共识**：草稿非终审／用户输入默认逐字保留／问少准可跳／来源与模型多样性是
刚需（增强模型、生成模型都给下拉+默认+备选，从不写死）。

---

## §3 模型来源与选择策略（去写死）

### 3.1 `RewriterSource` 四源（扩写用）

| kind | 通道 | available 判据 | 备注 |
|---|---|---|---|
| `serverNative` | :8900 /format_input | health `llm_initialized` | 音乐原生口径与元数据兜底 |
| `loadedLlm` | :8899 TE chat；或本地引擎已加载模型 | 引擎 health ready / `isModelLoaded()` | 零加载成本复用 |
| `localNpu` | `InferenceBackend.completionWithMessages` 非流封装 | 引擎注册表有 NPU 后端能力 **且** 已加载 | **无 NPU 能力：整档隐藏**（非置灰）；未加载：页签内「一键加载」（复用 model_provider load 链，带进度）；「是否默认加载」设置项（`localNpuAutoLoad: ask|workshopOpen|never`，默认 ask=页签手点） |
| `api` | `chatCompletionOnce(ApiModelConfig)` | apiModels 有已配置档 | 质量上限；耗配额 |

默认链（=用户拍板序）：音乐 `serverNative > loadedLlm > localNpu > api`；
图像/视频 `loadedLlm(:8899) > localNpu > api`。钉选不可用只提示不自动降级；
auto 实际用源在草稿卡如实标注。

### 3.2 `GenerationModelRegistry`（生成用，数据驱动）

```
class GenerationModelEntry {          // settings JSON 持久化（key 不在此）
  final String modality;              // music | image | video
  final String source;                // localShell | api
  final String modelId;               // 壳 /v1/models 注册名 或 网关模型名
  final String label;                 // 展示名
  final Map<String, dynamic> caps;    // {durationMax, i2v, bgm, t2v, size…}
  final bool preferred;               // 默认 / 备选1 / 备选2
}
```

- **每模态每来源 = 1 默认 + 2 备选**（示例候选，均可在「多模态设置」更换，
  非代码常量——下列仅为出厂预置模板）：

| 模态 | 本地壳（默认/备选×2） | API 网关（默认/备选×2） |
|---|---|---|
| 音乐 | acestep-v15-xl-turbo（现）/ acestep-v15-turbo（2B 速度档，壳已支持）/ acestep-v15-xl-base（可控档） | MiniMax Music 系 / Mureka 系 / 腾讯混音·HunyuanMusic 系（异步 task 族代表，网关可换） |
| 图像 | Qwen-Image（现）/ Qwen-Image-Lightning（4 步蒸馏，错峰提速）/ FLUX.1-schnell 量化（风格差异档） | Seedream 系（中文语义/性价比）/ GPT-image 系（指令遵循）/ Flux-kontext 系（编辑链） |
| 视频 | ltx-video-2b（现）/ wan2.2-ti2v-5B 量化（16G 边缘档，壳加白才显）/ wan-i2v-1.3b（i2v 轻量） | 可灵 Kling 系（i2v 强）/ Seedance 系（性价比）/ Veo fast 系 |

- 本地模型**以壳 `/v1/models` 实列为准**：Registry 候选在壳内不存在 → 置灰
  标「壳未装载该模型」；壳新增模型 → 下拉「其他…」可选注册表外实列。
- API 候选走各模态 gateway 配置（§6），模型列表可从网关 `GET /v1/models`
  拉取或手填；**候选只影响下拉默认序，不限制输入**。
- 扩写 LLM 候选同理：`loadedLlm`(:8899 chat)/`localNpu`（本地库主流高效档，
  例 Qwen3-4B-Instruct / Phi-4-mini 级，实际随本地模型库动态列）/
  `api`（apiModels 现档 + 推荐 2 个便宜快档，如 DeepSeek chat / GLM-Air 级，
  用户可换）。

---

## §4 通道模板 + 提问框架（v1 §3.2/3.3 全保留，两处更新）

- 通道矩阵与 `preserve` 纪律、i2v 主体不扩、歌词「有则逐字保、空则按目标
  时长代写带结构标记」——同 v1。
- **提问模式默认 `auto`**（用户拍板）；off/always 可配，三模态独立。
- `PromptSession`/防滚雪球/工坊内嵌问答条 + 聊天追问气泡双轨——同 v1。
- 新增：提问 chip 候选词库按模态 × 通道本地沉淀（常用曲风/风格/运镜词），
  随「多模态设置」tab 提供「重置词库」。

---

## §5 素材输入链条（音乐/图像 → 视频，画廊为枢纽）

**原则**：文件系统真源（`asset_store` 三模态目录）+ sidecar 即资产总线——
跨模态复用 = 路径引用 + lineage 回写，不建库表。

### 5.1 三条链

| 链 | 交互 | 技术路径 | 壳改动 |
|---|---|---|---|
| **图像 → i2v 首帧** | 图像卡片「用作视频首帧」→ 预填视频页签 i2v（图预览+切页签）；视频页签 i2v 帧位加「从画廊选」按钮 → AssetPickerDialog（image 过滤，含缩略图/时间/参数摘要） | 已有 `image_path` 直用（同机路径，server.py:281 已校验） | **零** |
| **音乐 → BGM** | 音乐卡片「用作视频配乐」→ 视频草稿附 bgm 资产（曲目名+时长徽标）；或视频页签「配乐」位从画廊选 | 视频壳 `release_task` +`bgm_path`：生成完成后壳内 ffmpeg `-shortest` mux（视频轨+音频轨；时长以视频为准，音乐淡出）；成片 sidecar 记 `bgm` 路径 | 壳 patch（小）：参数+`_mux_bgm()`，ffmpeg 已有三档定位 |
| **音乐 → MV** | 音乐卡片「生成 MV」→ **MV 向导**：选视觉风格（可扩写）/分镜数（按时长自动建议：60s≈6~10 段）/每段可编辑分镜提示词（LLM 按歌词段落自动出 shot list，可换源重扩）→ 批量 i2v（首帧可选图像资产/由图像模态现生成）或 t2v → 壳端 concat+mux 原乐 → 成片 | 新壳端点 `/assemble` `{clip_paths[], bgm_path?, transition?}`：ffmpeg concat + mux；app 排队多 release_task（复用互斥/错峰账） | 壳 patch（中）：`/assemble` |

### 5.2 lineage（画廊可溯源）

- 视频 sidecar 新增 `parents: [{path, role: firstFrame|bgm|sourceMusic|clip}]`；
  图像 sidecar 可记 `usedIn: [视频路径]`（反向懒算，点开卡片现算即可）。
- 画廊视频卡片显示链条徽标（🎵配乐 / 🖼首帧 / 🎬源自《歌名》）→ 点击跳源资产；
  删除资产时提示「被 N 个成片引用（不影响已生成文件）」。
- 「在工坊打开」回放把 parents 一并回填（MV 复跑同配方）。

### 5.3 时长账（16GB 现实）

- LTX 2B 单片段实测 5s@832x480 ≈ 114s wall → MV 60s≈12 段 ≈ 23 分钟墙钟
  （错峰纪律 + 进度流式回显聊天占位消息，复用扩写在飞纪律）。
- 向导默认「精选段」（4~6 段 × 5~8s ≈ 30~45s MV，音乐淡入淡出）而非整歌；
  整歌 MV 明示耗时预估再确认（§11.2 已拍板为此默认）。

---

## §6 API 直驱三场景（生成本身走 API，不只扩写）

### 6.1 双通道对称

```
生成请求 → RouteDecider { localShell | api | auto }
  localShell：现链路（:8899 / :8900 / :8901），吃显存、免费、排队互斥
  api：网关直发，不吃显存、耗配额、错峰泄压阀
  auto（默认）：本地引擎 ready → localShell；不可用/占卡中且 API 已配置 → api（草稿卡如实标注）
```

- **adapter 三族**（按 provider 协议族注册，非按模型名）：
  `openaiSync`（`/v1/images/generations` b64 族，dall-e/gpt-image 兼容）、
  `asyncTask`（提交→轮询族：MiniMax Music/Mureka/Seedance/可灵类，
  形状与壳 release_task/query_result 同构，**app 轮询基建直接复用**）、
  `shellPrivate`（现壳契约）。
- 视频先例泛化：`api_gateway.py` + `videogen-gateway` 的模式复制到
  `imagegen-gateway`、`musicgen-gateway`（key 只进 SecureApiKeyStore，
  id 命名同款惯例）。
- 结果统一落画廊（同源目录约定 + sidecar 记 `source: api:<model>`）——
  本地/API 产物同画廊同回放同素材链（BGM 用 API 生的图/曲同样成立）。
- 计费透明：Registry 候选带 costHint（文案级，如「≈¥0.2/图」「按秒计费」），
  设置 tab 显示当月 API 生成计数（本地计数即可，不做账务对接）。
- **档位级 `apiOnly` 路由**（§11.1 已拍板）：本地做不了的档位（1080p、长视频、
  部分风格档）在 Registry `caps.apiOnly=true`，恒走网关且明码 costHint——
  auto 之下的例外通道，避免本地空跑一轮失败降级。

### 6.2 与扩写来源的关系

扩写来源（§3.1）与生成路由（§6.1）正交：允许「扩写走本地 TE（免费）+
成片走 API（错峰）」这类组合；两条链路的实际用源都在草稿卡/成片 sidecar
留痕。

---

## §7 多模态设置集中化（工坊「多模态设置」tab）

**动线拍板**：三服务的*生成侧*配置归创作工坊（工坊是消费现场）；聊天模型
与密钥体系留在设置页。

- 工坊壳新增第四入口：AppBar ⚙️ →「多模态设置」页（不做第四 Tab，避免
  与三创作页签抢位；进入=全屏页，返回回原页签）。
- 迁入（从 `settings_screen.dart` 三 section：MusicGenSection/ImageGen
  Section/VideoGenSection，5782-5786 挂载点）：三服务地址/开关/模型下拉
  （换 Registry 下拉）/**RouteDecider 三态**/扩写来源+模型（§3.1）/提问模式
  （§4）/localNpu 自动加载策略（§3.1）/BGM·MV 策略默认值（淡出时长等）/
  **画廊策略**（§11.4 已拍板收编：清理建议阈值、删除确认粒度、引用提示开关
  ——画廊页本体不再挂设置项，保持纯展示+操作）。
- 留在设置页：API 接入（聊天 apiModels）、密钥管理（SecureApiKeyStore 面）、
  「设置 → API 接入」原三 section 位置换成**一张深链卡**（状态摘要三行 +
  「去工坊设置」——首启引导/帮助文案同步）。
- **字段存储不动**（InferenceSettings 原地，fromJson 兼容），只动 UI 归属——
  零迁移风险；旧深链（设置→音乐生成）经路由重定向。
- EngineBar 保留（生成现场的健康指示），与设置页互为跳转。

---

## §8 输出校验层（同 v1 §4，全部机器强制）

歌词逐字保真 diff=0／元数据齐备否则 format 兜底校准／代写歌词密度
≥duration×0.6（一次补词重扩上限）／JSON schema 判废降级链／长度护栏。
新增：**BGM 时长差告警**（配乐 vs 片段 ±30% 黄条提示，可照常执行）。

---

## §9 实施分期（v2 全景）

| 期 | 内容 | 验收 |
|---|---|---|
| **P0 来源+去写死**（3~4d） | RewriterSource 四源+探测+页签来源 chip（含一键加载）；GenerationModelRegistry + 三壳 `/v1/models` 拉取；三模态模型下拉去常量；多模态设置页壳 + 设置页深链卡 | 每模态钉源出草稿；无 NPU 机型 localNpu 隐藏；候选默认+2 备选生效；壳未装载模型置灰有因 |
| **P1 提问+确认卡**（3d） | PromptSession+ClarifyLoop（默认 auto）+统一 PromptDraftCard | 「写首生日歌」→2 问→草稿→改词→采用出曲；off 档与今日零差异 |
| **P2 素材链+API 直驱**（4~5d，含壳 patch） | AssetPickerDialog+三链（i2v 零改/BGM 壳 patch/MV 向导+`/assemble`）；RouteDecider+adapter 三族+两新 gateway key；lineage 徽标 | 一首歌→MV 成片带乐；刚生成的图→i2v；占卡时 auto 落 API 且 sidecar 留痕 |
| **P3 增强**（2~3d） | 出两版选 1；风格词库沉淀；当月 API 计数；MV 自动分镜精修（LLM shot list 换源） | i2v 主体 diff=0 回归；回放还原扩写+链条现场 |

## §10 测试与风险

**测试**：source×可用性矩阵；Registry（壳缺模型置灰/增列可选）；preserve
机器校验（坏模型桩覆盖歌词/主体词）；ClarifyLoop 状态机；adapter 三族契约
（fake 网关）；RouteDecider auto 决策表；BGM/`/assemble` 壳 smoke（真机
ffmpeg）；lineage 断链容错。
**风险**：①占卡加载 NPU 模型互踩→一键加载走互斥预警确认流；②API 供应商
协议漂移→adapter 族+契约测试锁；③MV 长任务中途失败→分段幂等（已完成片段
留盘可续跑，seed 家族已有基建）；④ffmpeg 环境差异→壳内三档定位已有，
失败降级「无 BGM 成片+提示」；⑤设置页迁移困惑→深链卡+一次性引导条。

## §11 决策记录（2026-11-17「按你推荐搞」全部关闭）

1. **API 网关落地 = 错峰泄压为主、能力补充为辅**：`RouteDecider` 默认
   `auto`（本地 ready 走本地；占卡/不可用且已配网关 → 落 API，草稿卡与
   sidecar 如实标注）；同时开放档位级路由——本地做不了的档位（1080p、
   长视频、XL 之外的风格档）候选标 `apiOnly`，此类恒走 API 且明码 costHint。
   首批落地范围：asyncTask 族 adapter 优先（与壳轮询同构、复用面最大），
   openaiSync 族随图像网关首通。
2. **MV 默认「精选段」30~45s**（4~6 段，音乐淡入淡出）；整歌全量仅在
   向导明示耗时预估并经用户确认后执行。
3. **BGM/MV 的 ffmpeg 全部放壳端**（videogen-server 职责内，环境已治理）；
   **app 不携带 ffmpeg**（零包体代价）。mux/concat 失败降级「无 BGM 成片 +
   提示重试」，不阻塞交付。
4. **画廊策略收进「多模态设置」页**（清理建议阈值/删除确认粒度/引用提示
   开关），与三模态生成配置同页管理；画廊页本体保持纯展示+操作，
   不再挂设置项——与「多模态配置收敛到板块」同一动线原则。
