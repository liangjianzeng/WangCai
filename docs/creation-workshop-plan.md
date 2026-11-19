# 汪柴创作工坊（Creation Workshop）整合方案

> 版本：v1.0 草案（2026-11-16）
> 目标评审人：产品 + 客户端 + 服务端
> 一句话：把图像 / 音乐 / 视频三种多模态生成从聊天流中拆出，收成
> **rail 单入口「🎨 创作」全屏工坊 + 三模态页签**；聊天流降级为
> **遥控器**（智能体工具与气泡保留 + 深链互通）；服务层三件套**原样复用**，
> 新增视频壳（16GB 快档 + **DGX Spark 质量主力** + API 兜底）。
> 姊妹文档：[music-gen-integration-plan.md](music-gen-integration-plan.md)（生曲）·
> [image-gen-integration-plan.md](image-gen-integration-plan.md)（形态母版）。

---

## 0. 与聊天流现状的差异速览（评审先看这张）

| 维度 | 聊天流（现状） | 创作工坊（本方案） | 裁决理由 |
|---|---|---|---|
| 入口 | `/图` `/曲` 斜杠 + 🎨 chip，混在消息流里 | rail 🎨「创作」→ **全屏工坊**（`Navigator.push`，`SettingsScreen` 同款先例 `home_screen.dart:1063-1069`） | 多模质量靠生成过程迭代，聊天宿主给不了工作台纵深；行业无一例外用独立 studio（§1.2） |
| 模态组织 | 每模态一套聊天挂接（rail 无入口） | **一壳三页签**（音乐/图像/视频），不做三个 rail 入口 | 引擎状态/画廊/提示词回路/参数回放全是跨模态共享基建，三入口=三份漂移 |
| 聊天流去留 | 唯一宿主 | **保留为遥控器**：智能体工具原样（`generate_image`/`generate_music`，不过确认流纪律）、气泡保留、「在工坊打开」深链、工坊「发送到聊天」 | 已拍板。随手一发生在聊天，质量迭代在工坊 |
| 提示词回路 | 扩写在确认卡里一闪而过（`image_gen_confirm_card.dart` / `music_gen_confirm_card.dart`） | **提示词工作台**：草稿区 + 扩写按钮 + 原文/扩写对照 + 历史版本 | 质量依托生成过程的提示词补全——这是本方案的出发点 |
| 参数 | 藏死在 service 常量（`music_gen_service.dart:414-420` thinking/steps 固定） | **参数面板外露**：thinking/steps/时长/seed 锁/批量数 | 我们自己的 XL A/B 调参实战证明：参数不外露，调优只能手搓脚本 |
| 结果迭代 | 一次一首，对比靠导出文件手搓 HTML（`docs/ab-player.html`） | **批量对比 + 参数回放**（「用此参数再来一首」一键回填草稿） | ab-player 那套玩法产品化 |
| 资产 | **零画廊**：翻旧结果=翻聊天记录；`documents/{imagegen,musicgen}/YYYYMMDD/` 只写不读 | **资产库**：目录扫描 + sidecar meta 索引，收藏/重生成/再发聊天 | 调研实锤：全仓无任何 Gallery，目录稳定可扫描，从零但便宜 |
| 引擎状态 | 靠 README 互斥矩阵 + 启动横幅口头约定 | **引擎状态条常驻**：三引擎在线/装载中/就绪/显存占用，互斥预警 | 16GB 单卡互斥是硬约束，状态必须可见；`/health` 字段已够用（§3.2） |
| 视频 | **完全空白**（无代码/无字段/无方案，调研实锤） | 视频页签**直接落工坊**，不走聊天流弯路 | 白纸正好按终态架构落 |
| 服务层 | 纯 Dart service（零 BuildContext） | **原样复用**，仅加 sidecar 落盘补丁 | 边界本来就干净（`music_gen_service.dart:12-15` 纪律条款） |

**工作量**：P0+P1+P2 ≈ **6-7 天**（§7 分期）；新增代码 ~2600 行 + 测试 ~1200 行；
聊天链**零行为改动**（回归 1533 passed 是 P0 验收线）。

---

## 1. 背景与问题定义

### 1.1 出发点：一次真实的调参实战

生曲上线后用户反馈「口齿不清 / 音乐重复」，整个质量迭代过程是：

1. 手搓 `ab_test.py` 五组参数矩阵 → 导出 mp3 → 手搓 `docs/ab-player.html` 试听页；
2. 用户盲听裁决 → 换 XL 再来一轮（X1/X2）→ 再裁决 → 参数收口进 `start.ps1` 缺省。

这套「参数矩阵 → 盲听 → 裁决 → 回放收口」的循环**在聊天流里一步都长不出来**：
参数没有常驻面板、结果没有并排对比、历史没有资产库、seed 无法回放。用户判断：
**多模态与 LLM 的差异太大——质量依托生成过程的提示词与场景交互补全，基于 LLM
对话实现业务流不是好宿主**。本方案是对这句话的工程回应。

### 1.2 行业形态核对（非设想，是收敛共识）

| 产品 | 形态 | 启示 |
|---|---|---|
| Suno / Mureka | 独立 Create 面板（描述+歌词编辑器+风格标签+批量 2-4 首）+ My Songs 库，无聊天 | 歌词编辑器/确认卡天然属于面板 |
| Midjourney Web | Create 面板（prompt 栏+参数 chips+预设库）+ 个人 feed 画廊 | 参数外露 + 历史即资产 |
| Krea / Freepik AI Suite | **一个侧边栏多工具**（图/视频/增强/音乐各成 studio），共享资产库与队列 | 「工坊+页签」而非每模态一个顶层入口 |
| Runway / Pika / 可灵 | 独立 studio + 资产库；首帧/参考图/运镜参数极重 | 视频参数密度最高，聊天最兜不住 |
| ChatGPT / Gemini | 聊天内生成图（casual 够用），pro 流向专用工具；Gemini canvas 中间态 | 聊天内生成定位「顺手玩玩」——正是我们遥控器的定位 |

**结论**：轻量消费放聊天，质量创作必须专属工作台；多工具聚合用单入口页签制。

### 1.3 仓库事实底座（调研实锤，file:line 为证）

- **导航**：单 HomeScreen + 自研 rail（`home_screen.dart:1236-1348` `_buildRail`、
  `:1355-1386` `_railPages`）；全屏页先例 = `Navigator.push(SettingsScreen)`
  （`:1063-1069`）。新入口两处注册，成本极低。
- **服务层边界干净**：`music_gen_service.dart`（756 行）/ `image_gen_service.dart`
  纯 Dart 零 BuildContext；单飞队列（music `:268`/`:361-366`）、取消
  （`:276-278`）、按日落盘（`:743-755`）全在 service 内——**可脱离聊天直接复用**。
- **seed 已支持**：`generate(seed:)` → `use_random_seed:false + seed`
  （`music_gen_service.dart:286/:421-423`）——参数回放的基建现成。
- **耦合集中**：chat_provider 编排各 ~250 行（生图 `:554-779`、生曲 `:789-1010`），
  每步绑 `saveMessage`；确认卡契约 = genMeta `pendingImageGen/pendingMusicGen`
  （`agent_workflow.dart:44-79/:162-184`）。工坊**不复制这套编排**，自建 controller。
- **jobs 键**：`imageGenJobsProvider`/`musicGenJobsProvider` 按 conversationId 键
  （43 行小文件），工坊用合成键 `'workshop'` 即可复用。
- **画廊从零**：无任何 Gallery/资产 Screen；两个落盘目录无任何读取方。
- **视频零起点**：全仓 `video|视频|wan|ltx|hunyuan` 命中全无关（热词/无关引擎）；
  `tools/` 无视频壳；无方案文档。
- **健康契约两副面孔**（引擎条探测要分派）：
  - musicgen `GET /health` → `data.status=="ok"` + `data.models_initialized` +
    `data.loaded_model`（本会话实测字段；**装载态看 models_initialized，勿单信 health**）；
  - imagegen `GET /api/health`（**路径不同**，`server.py:450`）→ 冷启动回
    `status=loading`（`server.py:36-37` 注释自述），仍 200。

---

## 2. 总体架构

### 2.1 分层图

```
┌─ rail 🎨创作 (home_screen 两处注册) ────────────────────────────┐
│  WorkshopScreen (全屏 push，新增)                                │
│  ├─ EngineBar 引擎状态条 (:8899/:8900/:8901 三芯片)      [新增]  │
│  ├─ TabBar 音乐 | 图像 | 视频                             [新增]  │
│  ├─ MusicTab    ImageTab    VideoTab        [新增×3，壳形制一致] │
│  │   └─ 每 Tab = Workbench(左) + Results+Gallery(右)             │
│  └─ AssetGallery 共享资产库 (模态过滤)                    [新增]  │
│            ▲                                                     │
│  WorkshopController (Riverpod StateNotifier，编排/草稿/批量) [新增]│
└────────────┬─────────────────────────────────────────────────────┘
             │ 配置快照(settingsProvider+SecureApiKeyStore)——同 chat 侧 loader 提取共享
   ┌─────────┴──────────┬───────────────────┬─────────────────────┐
   │ ImageGenService    │ MusicGenService   │ VideoGenService [新增]│ ← 纯 Dart 复用/镜像
   └─────────┬──────────┴─────────┬─────────┴──────────┬──────────┘
             │                    │                    │
   imagegen :8899        musicgen :8900       videogen :8901 [新增壳]
   (现状零改动)           (现状零改动)          16GB: LTX-2B/Wan1.3B
                                               Spark: Wan14B/Hunyuan
                                               API 兜底: 网关翻译层
   聊天流(不动): agent 工具→service→气泡; 桥: 「在工坊打开」⇄「发送到聊天」
```

### 2.2 复用矩阵（照 Explore 调研小结落账）

| 资产 | 处置 | 说明 |
|---|---|---|
| `services/{image,music}_gen_service.dart` | **原样复用** | 传配置快照即可调 `generate()/format()/checkHealth()` |
| `services/image_prompt_rewriter.dart` | 原样复用 | 图像页签扩写回路 |
| `providers/{image,music}_gen_provider.dart` | 原样复用 | 合成键 `'workshop'` |
| `widgets/music_bubble.dart` | 原样复用 | 受控播放条，入参路径+genMeta |
| `widgets/image_preview.dart` / `image_actions.dart` | 原样复用 | 画廊点预览直接调 |
| `widgets/{image,music}_gen_confirm_card.dart` | **参考重写** | 卡体依赖 ChatMessage；工坊工作台是原生输入区，不造假消息 |
| chat_provider 编排 ×2 | **不复用** | 绑 saveMessage 的聊天专属层；工坊自建 WorkshopController |
| `services/asset_store.dart` | **新增** | 目录扫描 + sidecar 索引 |
| `providers/workshop_provider.dart` | **新增** | controller |
| `screens/workshop/*` | **新增** | 壳 + 三条 + 画廊 + 引擎条 |
| `tools/videogen-server/` | **新增** | 启动壳纪律照搬 musicgen |

### 2.3 与聊天流共存纪律（遥控器语义，已拍板）

1. **智能体工具零改动**：`generate_image`/`generate_music` 注册与门控在
   `builtin_tools.dart:226-236` + `chat_provider._buildAgentRegistry:3074-3117`，
   「不过确认流」纪律头注释原样保留（`generate_music_tool.dart:11-15`）。
   agent 生成的资产**也写 sidecar**（补丁在 service 落盘处，单一落盘函数收口）。
2. **斜杠命令 `/图` `/曲` 行为不变**（P0/P1）：仍是聊天直发。工坊内置
   「高级用户可把斜杠命令改为跳转工坊预填」设置项（默认关），P3 拍板。
3. **气泡 → 工坊**：音乐气泡与图片预览加「在工坊打开」动作 →
   `Navigator.push(WorkshopScreen(initialAssetId))`，工坊定位画廊该资产并回填草稿。
4. **工坊 → 聊天**：「发送到聊天」调 chat_provider 新增公开入口
   `publishGeneratedMediaToChat(...)`（~30 行，镜像 `_saveGeneratedImageMessage:580`
   /`_saveGeneratedMusicMessage:819` 的落库形状，genMeta 同契约）。
5. **配置单一来源**：工坊读取与聊天完全相同的 settings 字段（imageGen*/musicGen*）
   与 SecureApiKeyStore 键——**不新增第二套连接配置**。

---

## 3. UI 详细设计

### 3.1 工坊壳（WorkshopScreen）

- **全屏 push 而非 rail 滑入面板**：面板宽上限 620px（`rail_scaffold.dart:344-346`）
  装不下「工作台+结果区」双栏创作面；照 SettingsScreen 先例走
  `Navigator.push`（`home_screen.dart:1063-1069` 同款），Esc/返回键退出。
- **布局响应式**：≥900dp 双栏（左工作台 380dp + 右结果/画廊）；<900dp 单列
  堆叠 + 底部悬浮「生成」主按钮（Android 端可用是一等目标，汪柴双端同源纪律）。
- **Tab 状态保持**：三条各自草稿 state 存活于 WorkshopController（切页签不清草稿）；
  生成中的任务切页签不中断（jobs 挂 controller 不挂 widget）。

```
┌──────────────────────────────────────────────────────────────┐
│ ← 返回   创作工坊        [🎵 音乐] [🖼 图像] [🎬 视频]         │
│ ┌ EngineBar ────────────────────────────────────────────────┐│
│ │ 🖼图像引擎 ● 就绪 13.9G │ 🎵音乐引擎 ○ 离线 │ 🎬视频 ● 装载中 ││
│ └───────────────────────────────────────────────────────────┘│
│ ┌─ Workbench(左 380dp) ─┐ ┌─ Results / Gallery(右) ────────┐│
│ │ 描述/歌词/参数…        │ │ [本次会话] [资产库]  [对比(2)]   ││
│ │        [ ▶ 生成 ×2 ]  │ │  结果卡网格 / 画廊缩略图网格     ││
│ └───────────────────────┘ └─────────────────────────────────┘│
└──────────────────────────────────────────────────────────────┘
```

### 3.2 引擎状态条（EngineBar）——互斥矩阵的 UI 化

- **每引擎一芯片**，状态机：`离线 → 可达/装载中 → 就绪 → (被互斥方占用⚠)`。
- **探测分派**（形状不同是实锤，§1.3）：

| 引擎 | 端点 | 就绪判据 | 备注 |
|---|---|---|---|
| 图像 :8899 | `GET /api/health` | `status=="ok"`（`loading` 时显黄） | 鉴权形态按 server.py 现状 |
| 音乐 :8900 | `GET /health` | `data.status=="ok" && data.models_initialized==true`；`loaded_model` 直接显示（如 `acestep-v15-xl-turbo`） | **勿单信 status**（本会话教训入档） |
| 视频 :8901 | `GET /health` | 同 musicgen 形状（自有壳，契约自己定成 musicgen 同款） | 新壳，契约收敛 |

- 轮询：可见时 10s 一次，离屏暂停；失败 3 连击才判离线（防抖）。
- **芯片点击弹层**：显存读数、已载模型、冷启动预估耗时、**启动命令一键复制**
  （`cd tools\musicgen-server; .\start.ps1`，README 口径直接渲染）。
- **互斥预警**：两个重引擎同时在线 → 黄条「16G 单卡同开必爆，建议关一个」
  （README 互斥矩阵文案复用）。
- P2 supervisor 上线后芯片追加「停止/切换」按钮（§5.3），P0/P1 只读+指引。

### 3.3 音乐页签（P0）

```
Workbench                                Results/Gallery
├ 描述 (TextField, 多行)                  [本次会话 | 资产库 | 对比(n)]
│   └ [✨扩写] → 原文/扩写 对照卡(可切换采用)  ┌────────┐ ┌────────┐
├ 歌词 (编辑器 + [Verse]/[Chorus] 工具条)    │ ▶ 播放条 │ │ ▶ 播放条 │
├ 参数: 时长▾ | thinking⇄ | steps▾ |        │ BPM 64   │ │ BPM 72   │
│        seed 锁🔒(关=随机) | 数量▾(1-4)     │ [♪][↻][↗]│ │ [♪][↻][↗]│
│                          [ ▶ 生成 ]       └────────┘ └────────┘
└ 引擎离线时: 生成按钮置灰 + 「复制启动命令」   ↻ 参数回放  ↗ 发送到聊天
```

- **扩写回路**：调 `MusicGenService.format()`（failed=true 降级直发纪律不变，
  `music_gen_service.dart` 头注释条款），对照卡展示原文/扩写两版可切换采用。
- **批量对比**：数量 N>1 时 controller 连发 N 个 `generate()`（单飞队列天然串行，
  队列纪律 service 内已保证），每首**不同 seed**；结果网格并排。
- **对比抽屉**：勾选 2-4 首 → 底部抽屉并排播放 + 参数 diff 高亮（ab-player 玩法
  产品化，纯客户端功能）。
- **参数回放**：结果卡 `↻` → 该资产参数（sidecar）回填工作台草稿，改一个值再发
  （A/B 实战「微调控」）。
- 播放复用 `MusicBubblePlayer`（单路互斥静态纪律免费获得）。

### 3.4 图像页签（P1）

同壳形制，差异点：

- 工作台 = prompt + `[✨扩写]`（`image_prompt_rewriter.dart`，走 :8899 chat 端点，
  扩写失败直发纪律同款）+ 参数（尺寸/数量/步数/negative）。
- 结果卡 = 缩略图 → `image_preview.dart` 全屏预览；`↻/↗` 同音乐。
- 确认卡流的「重扩/用原话」语义在工作台上退化为按钮组，逻辑同源
  （`chat_provider.regenerateImageRewrite:736` 的判定镜像进 controller，
  「描述未改」检测复用其思路）。

### 3.5 视频页签（P2）

- 双入口段控件：**文生视频 | 图生视频**。i2v 的首帧选择器直接嵌画廊
  （图像资产一键作首帧）——这就是「工坊一壳」相对三入口的直接红利：
  跨模态引用零跳转。
- 参数：时长(2-8s)/fps/分辨率档/seed 锁/运镜提示（模型支持时）。
- 生成是分钟级：结果卡带进度态（轮询 `query_result`，service 层，2s 间隔同音乐），
  可切页签可取消（掐轮询纪律同款）。
- 模型档位选择器（引擎侧支持多模时）：`快档 LTX-2B / 质量档 Wan1.3B / Spark 14B`。

### 3.6 资产画廊（跨模态共享）

- **数据源**：扫描 `documents/{imagegen,musicgen,videogen}/YYYYMMDD/`
  （目录约定稳定：`image_gen_service.dart:442-450`、`music_gen_service.dart:743-755`）
  + 同名 sidecar `*.json`（§4.2）。无 sidecar 的旧资产照常展示（缩略图/播放），
  仅「参数回放」置灰。
- 功能：模态过滤、按日分组、收藏置顶、**90 天未开且未收藏 → 清理建议卡片**
  （一键扫垃圾，目录只增不删的历史债在此收掉——原 P2 清理策略升级为 P1 内置）。
- 索引懒扫描 + 增量（目录 mtime 变化才重扫），万级文件不卡 UI。

---

## 4. 状态与数据设计

### 4.1 WorkshopController（`providers/workshop_provider.dart`，~250 行）

```dart
class WorkshopState {
  MusicDraft music; ImageDraft image; VideoDraft video;   // 三页签草稿，切页不丢
  List<GenJob> running;                                    // 跨页签共享任务列表
  GalleryIndex gallery;                                    // 资产索引
  EngineSnapshot engines;                                  // 引擎条状态
}
```

- `stateProvider = StateNotifierProvider<WorkshopController, WorkshopState>`；
  生成动作只调 service（单飞/取消都在 service），controller 只管草稿/任务视图/索引。
- **配置快照 loader**：把 `chat_provider._imageGenConfig(:554)/_musicGenConfig(:789)`
  提取为 `services/gen_config_loader.dart` 共享函数（~40 行搬移），
  chat 与工坊两侧同一实现——防两处漂移。

### 4.2 资产 sidecar（`services/asset_store.dart`，~150 行）

- service 落盘处追加同名 `*.json`（补丁 ~15 行/侧，写入点
  `music_gen_service.dart:481` 附近与 image 对应处）：

```json
{ "mode": "music", "prompt": "…", "lyrics": "…", "params": {"thinking": true,
  "steps": 8, "duration": 180, "seed": 42}, "model": "acestep-v15-xl-turbo",
  "engine": "musicgen", "createdAt": "…", "source": "workshop|chat|agent" }
```

- 收藏/已看等用户标记写索引侧 `asset_marks.json`（不污染生成侧 sidecar）。
- 选 json 不选 sqlite：单目录数千文件量级、人肉可读、零新依赖（sqlite 是过度设计）。

### 4.3 参数回放闭环

资产 `↻` → sidecar.params 反序列化 → draft → 用户改一值 → `generate()`。
聊天流来源的资产：genMeta 里有参数（图片 `:588`、音乐 kind 契约）但没 sidecar 的，
controller 里做一次 genMeta→params 适配（一次性读取，不回写）。

### 4.4 新增设置字段（InferenceSettings，最小增量）

| 字段 | 缺省 | 用途 |
|---|---|---|
| `workshopVideoBaseUrl` | `http://127.0.0.1:8901` | 视频引擎地址（连接字段对齐 imageGen/musicGen 惯例） |
| `workshopVideoModel` | `ltx-video-2b` | 视频模型档（含 `api:` 前缀走网关兜底） |
| `workshopVideoApiBaseUrl` / key | 空 / SecureApiKeyStore | API 兜底网关（**密钥铁律：只进安全存储**） |
| `workshopDefaultBatch` | 1 | 批量数记忆 |

imageGen*/musicGen* 全部沿用，不新增第二套。

---

## 5. 服务端增量

### 5.1 videogen-server（新壳 `tools/videogen-server/`）

- **纪律全套照搬 musicgen**：幂等 start.ps1（venv 优先/绝对路径、依赖闸、
  torch 阿里云三级取轮、modelscope 下载源、junction、ffmpeg bin 前置）+
  README + smoke_test.py。
- **协议 = 异步三步**（`/release_task → /query_result → /v1/video`），
  契约形状**故意做成 musicgen 同款**：视频单条分钟级，同步 HTTP 挂不住
  （imagegen 同步形态是 13.9G 冷启动就够呛的反例）；客户端
  `video_gen_service.dart` 直接镜像 `music_gen_service.dart`（pollInterval
  静态注入、超时 >180s→600s 档、错误归一化，全部现成套路）。
- **实现基座**：diffusers `LTXPipeline`/`WanPipeline` 直调（自有代码，队列
  自建——单飞 Future 链照 imagegen-server/server.py 惯例）。

| 档位 | 模型 | 许可 | 显存/耗时（16GB 卡实测口径目标） |
|---|---|---|---|
| 快档（默认） | **LTX-Video 2B** | LTX-Community（<$10M 免费，同 ACE-Step 档位合规账可接受，README 注明） | ~6-8G；5s/480p 约 1-3 min |
| 质量档（16GB） | **Wan2.1-T2V-1.3B** | Apache 2.0 | ~8-10G（offload）；5s/480p 约 3-6 min |
| **Spark 主力** | **Wan2.1-14B**（I2V 同系） | Apache 2.0 | 128G 统一内存全常驻；720p 可跑；arm64 torch 用 NVIDIA 官方轮（imagegen 已沉淀） |
| Spark 备选 | HunyuanVideo-13B | Tencent 社区许可（**README 专节 go/no-go 提示**，对齐 Qwen-Image 先例） | 同上 |

- **DGX Spark 是质量主力已拍板**：16GB 卡跑快档做迭代验证，正式出片走 Spark
  14B 档——同壳同协议，`-Model` 参数与宿主区分，客户端零感知。
- i2v：Wan I2V 权重（1.3B/14B 同系）；首帧来自工坊画廊。

### 5.2 API 兜底（同协议网关翻译层）

- `tools/videogen-server/api_gateway.py`：实现同一套异步三步契约，内部转发
  可灵/即梦/Runway（各家 REST → release_task/query_result 翻译）。
- 客户端零分支：`workshopVideoModel = "api:kling"` 时 baseUrl 指网关，
  key 进 SecureApiKeyStore。兜底位的意义：Spark 被占/赶工出片时不堵死。

### 5.3 supervisor（P2 可选，不阻塞主线）

`tools/wc-engine-supervisor/`（小 python，:8902）：统一 spawn/stop/status 三个
server（acestep 就 `python -m acestep.api_server` + env，与 start.ps1 同款命令行），
EngineBar 从「只读+指引」升级为一键切换/自动互斥（开视频自动停图像并提示）。
**不做**：跨机调度、多卡——超本方案边界。

### 5.4 既有服务端零改动

imagegen/musicgen 代码不动（EngineBar 只探测；sidecar 写在客户端 service 层）。

---

## 6. 文件清单与触点（diff 面最小化纪律）

**新增（app，~2600 行）**

| 文件 | 估行 | 阶段 |
|---|---|---|
| `screens/workshop/workshop_screen.dart`（壳+Tab+路由参数） | 380 | P0 |
| `screens/workshop/engine_bar.dart` | 160 | P0 |
| `screens/workshop/tabs/music_tab.dart` | 450 | P0 |
| `screens/workshop/tabs/image_tab.dart` | 340 | P1 |
| `screens/workshop/tabs/video_tab.dart` | 420 | P2 |
| `screens/workshop/asset_gallery.dart` | 300 | P0(基础)/P1(统一) |
| `screens/workshop/widgets/*`（对照卡/参数面板/结果卡） | 400 | P0-P2 |
| `providers/workshop_provider.dart` | 250 | P0 |
| `services/asset_store.dart` | 150 | P0 |
| `services/video_gen_service.dart` | 500 | P2 |
| `services/gen_config_loader.dart`（loader 提取共享） | 60 | P0 |

**新增（tools，~900 行）**：`videogen-server/{start.ps1,start.sh,server.py,
api_gateway.py,install_deps.ps1,smoke_test.py,README.md}`；supervisor P2。

**修改（存量，触点全列）**

| 文件 | 触点 | 行数量级 |
|---|---|---|
| `home_screen.dart` | `_buildRail(:1236-1348)` + 🎨 条目；push 处理（~:1063 同款） | +25 |
| `widgets/chat_bubble.dart` | 图片/音乐分支加「在工坊打开」 | +25 |
| `widgets/image_actions.dart` | 预览动作组加「在工坊打开」 | +10 |
| `providers/chat_provider.dart` | 公开 `publishGeneratedMediaToChat`（镜像 :580/:819） | +35 |
| `services/music_gen_service.dart` / `image_gen_service.dart` | 落盘处写 sidecar | +15×2 |
| `services/settings_service.dart` / `settings_provider.dart` | §4.4 五字段五处惯例 | +40 |
| `screens/music_gen_section.dart` | 「测试连接」扩到视频档（或新 section） | +30 |

**测试（~1200 行，纪律对齐生曲链）**

- `test/providers/workshop_provider_test.dart`：草稿保活/批量连发 seed 互异/
  取消/回放回填（mock service，镜像 `music_gen_service_test.dart` 手法）。
- `test/services/asset_store_test.dart`：临时目录扫描/sidecar 解析/无 sidecar
  降级/清理建议判定。
- `test/widgets/workshop_smoke_test.dart`：三条渲染/引擎芯片三态。
- `test/services/video_gen_service_test.dart`：异步三步 mock + live gated
  三重门（服务不在跳过不假败——music live 同款纪律）。
- **验收线**：聊天链回归 1533 passed 不红 + analyze 零新增告警。

---

## 7. 分期与验收标准

### P0 —— 工坊壳 + 引擎条 + 音乐页签（~2 天）

DoD：rail 🎨 入口→全屏工坊；三引擎芯片三态正确（musicgen 三态真机实测，
imagegen 用 `/api/health` loading 态，videogen 缺席显灰）；音乐页签全流程
（扩写对照/歌词编辑器/参数外露/批量 N 并排/seed 锁/参数回放）；曲库扫描
+ 收藏；「在工坊打开」⇄「发送到聊天」双向桥；回归 1533 绿 + analyze 干净。

### P1 —— 图像页签 + 画廊统一（~1.5 天）

DoD：图像页签（扩写回路/参数/结果网格）；画廊统一三模态（视频占位灰）；
90 天清理建议卡片；对比抽屉支持混选（图+音各选一做 MV 预演的雏形入口）。

### P2 —— 视频页签（~2-3 天，本地为主已拍板）

DoD：videogen-server 起服（16GB LTX 快档）；t2v 5s/480p 端到端出片；
i2v 从画廊选首帧；引擎芯片视频态；API 网关兜底一条链路通（可灵或即梦二选一）；
**Spark 档**：Wan2.1-14B 在 GB10 起服 + 720p 出片（arm64 轮用 NVIDIA 官方源，
imagegen 已沉淀的坑位直接复用）。

### P3 —— 跨模态与自动化（择期）

图→视频链（分镜批量）、音乐+视频 MV 粗剪（音轨对齐导出）、supervisor 一键
切换/自动互斥、LoRA/persona、斜杠命令跳工坊（拍板后开）。

---

## 8. 风险与对策

| 风险 | 等级 | 对策 |
|---|---|---|
| `home_screen.dart` 5657 行巨型文件怕改坏 | 中 | 触点仅两处注册 + push；确认卡/编排零改动；diff 审查面 <60 行 |
| 引擎条误报（health ok 但未装载） | 中 | 就绪判据用 `models_initialized`/`status:loading`（§3.2 表），本会话教训直接入档 |
| 双落库一致性（聊天 genMeta vs 工坊 sidecar） | 中 | 落库归属单一化：聊天侧只写 genMeta、工坊/agent 侧只写 sidecar；「发送到聊天」走 chat_provider 唯一公开入口 |
| 画廊大目录扫描卡 UI | 低 | 懒扫 + mtime 增量 + 分页缩略图 |
| 视频显存翻车（与音乐/图像同卡） | 中 | LTX 快档 ≤8G 起步；互斥预警条常驻；Spark 分流主力负载 |
| HunyuanVideo 许可（腾讯社区） | 低 | Spark 备选位非缺省；README go/no-go 专节（Qwen-Image 先例格式） |
| 双端（Android）体验 | 中 | P0 就做 <900dp 单列形态；Android 冒烟进 P0 DoD |
| 老设置页 TabBar 7 页签/6 body 疑似错位（调研顺带发现） | — | **另立 bug 单**，不混入本方案 |
| agent 工具与工坊并发（同引擎双打） | 低 | service 单飞队列天然串行；UI 忙态互通（jobs 合成键含 agent 任务） |

---

## 9. 评审拍板记录

- ✅ **壳形态**：C——一入口+三页签（2026-11-16 拍板）。
- ✅ **聊天流**：保留遥控器 + 双向深链（2026-11-16 拍板）。
- ✅ **视频路线**：本地打底且为主**必做**（16GB 快档 + DGX Spark 质量主力）
  + API 兜底（2026-11-16 拍板）。
- ◻ 待小拍：supervisor（§5.3）要不要（P2，不阻塞）；MV 粗剪优先级。

## 10. 附录

### 10.1 引擎健康契约速查

```
musicgen  GET :8900/health   → data.status=="ok", data.models_initialized(bool),
                               data.loaded_model(str), data.llm_initialized(bool)
imagegen  GET :8899/api/health → status("ok"|"loading"), server.py:450
videogen  GET :8901/health   → 同 musicgen 形状（新壳自定契约，收敛原则）
```

### 10.2 术语

- **工作台**（Workbench）：页签左栏的输入+参数+扩写回路区。
- **参数回放**（Replay）：资产 sidecar 参数回填草稿再出。
- **遥控器**：聊天流降级后的定位（agent 工具/气泡/深链）。
- **sidecar**：与生成文件同名的参数 json（`song-…mp3` 旁挂 `song-…json`）。

---

## 11. 施工收口记录（2026-11-16，一次性施工 P0+P1+P2 全量）

### 11.1 交付映射（§6 清单 → 实际落码）

- **app 新文件 10**：`providers/workshop_provider.dart`（Controller：草稿
  三态永不丢/任务表/画廊/引擎探测/互斥预警——全部生成逻辑零 BuildContext）、
  `screens/workshop/{workshop_screen,engine_bar,asset_gallery}.dart` +
  `tabs/{common,music_tab,image_tab,video_tab}.dart`、
  `services/{asset_store,gen_config_loader,video_gen_service}.dart`、
  `widgets/video_bubble.dart`、`screens/video_gen_section.dart`（设置段）、
  `widgets/music_bubble.dart` 补深链。触点仅 §6 钉过的 7 处（rail 注册/
  ChatMessage.videoPath/storage 迁移/chat 桥/气泡分流/设置挂载/agent_workflow
  透传）——巨型文件 home_screen 只加 rail 一枚 + import。
- **壳 tools/videogen-server 八件**：server.py(:8901 异步三步复刻 ACE-Step
  协议，单 worker 串行 + 429)/start.ps1(venv 三序探测 + 版本闸 + 依赖闸)/
  download_models.py(modelscope allow_patterns 收口)/install_deps.ps1/
  requirements.txt/smoke_test.py(六项)/api_gateway.py(:8902 ProviderAdapter
  骨架)/README.md(契约+档位+互斥矩阵+网关 go-no-go)。

### 11.2 验证台账

| 项 | 结果 |
|---|---|
| flutter analyze | 新增/改动文件零告警（基线 plugin_kernel 千条噪音除外） |
| 新用例（video service 13 / controller 12 / asset_store 4 / model 2 / 壳 UI 冒烟 3） | 34+1 全绿 |
| 全量回归 | **1571 绿 / 23 skip / 0 红** |
| videogen fake 模 smoke | 六项全绿（health 形状/坏 size 400/release/收敛/seed 回声/下载非空） |
| videogen 真出片（LTX t2v 5s·832x480@16fps，5060Ti） | **54.3s/278KB 真 mp4**，seed 回声+sidecar 全对（11.4） |
| 音乐链路真机 | music_gen_live 全绿（XL 扩写 + 10s 样本歌 18.3s/160KB） |

### 11.3 施工中钉死的坑（全部有实锤，已进代码注释/README）

1. **AssetStore marks 双形态 key**：Windows `listSync` 回反斜杠、chat 手工
   拼接正斜杠——收藏"点了没生效"根因；markKey 一律 `canonicalize`。
2. **`/v1/models` 形状契约**：`data.models` 必须是 `[{id}]` Map 列表，
   裸字符串列表 app 侧 checkHealth 不认（server/gateway/test 三处同步）。
3. **EngineBar 窄屏溢出**：三芯片+刷新在 420dp 下溢 135px（widget 冒烟
   抓到）——芯片区 Expanded+横向滚。
4. **fake 出片 ffmpeg 三档兜底**：裸 `"ffmpeg"` 在无 PATH 环境
   FileNotFoundError 直接击穿任务面（原 4KB 兜底是死代码）；现
   PATH → imageio-ffmpeg 二进制 → 4KB 占位。
5. **假时钟下的真 IO**：widget 测试里 dart:io 永不完成，galleryLoading
   吊死让头部转圈永转、pumpAndSettle 超时——照 plugins_panel_test
   `runAsync` 条件轮询纪律（settleWorkshop）。
6. **video 门禁测试的 Windows 陷阱**：`baseUrl:''` 会回退
   kVideoGenDefaultBaseUrl，"无地址→notConfigured"分支在 Windows 不可测
   （生产语义如此，测试注明）。
7. **dispose 后异步续写**：unawaited refreshGallery/probeEngines 在测试
   dispose 后写 state 抛 Bad state——controller mounted 守卫收口。
8. **LTX 仓库下载面**：根目录混 13B/v0.9~0.9.8 单文件全家桶（~80GB），
   from_pretrained 只吃五目录+两 index；allow_patterns 收口后 ~25GB。

### 11.4 真出片实测（2026-11-16，5060Ti 16GB）

- LTX-Video 2B（modelscope 收口档 27.1GB：transformer 双分片 + T5-XXL 四分片
  + vae/tokenizer/scheduler）→ `LTXPipeline` bfloat16 + cpu_offload。
- **t2v 5s·832x480@16fps 暖机 54.3s / 278KB 真 mp4**，锁 seed 20261116 回读
  进结果与文件名（`vid-…-20261116.mp4`），sidecar params/model/source 完整
  ——`test/services/video_gen_live_test.dart` 常驻真机件（不可达自动 SKIP）。
- `/health` 就绪态 `models_initialized=true, loaded_model=ltx-video-2b`、
  `/v1/models` 四档 `[{id}]`——EngineBar 绿灯判据真机成立。
- **共享 venv 依赖补账**（imagegen .venv 复用时缺件，已进 requirements）：
  imageio + imageio-ffmpeg（export_to_video）、**tiktoken + protobuf**——
  transformers 的 SentencePieceExtractor 依赖 protobuf，缺它静默回落 tiktoken
  解析器 → `spiece.model` "Error parsing line"（真机三连坑：ffmpeg→tiktoken→
  protobuf，每层兜底都报在下一层脸上）。

### 11.5 开放项（不阻塞收口）

- **Wan2.1-14B @ DGX Spark（GB10 128GB）**：质量主力档，arm64 轮复用
  imagegen 沉淀通道；P2 DoD 的 Spark 子项顺延至 Spark 在场时。
- **API 网关首个真实供应商**：ProviderAdapter 留白（README go/no-go 判据：
  按量成本 vs 16GB 排队时长，用户拍板再接）。
- **P3 全家**：图→视频分镜链、MV 粗剪、supervisor 自动互斥、LoRA/persona。
- **老 bug 单**：设置页 TabBar 7 页签/6 body 疑似错位（§8 另立，未混入）。

### 11.6 当日复裁与音乐扩写治理（2026-11-16 交付后用户实测）

- **入口复裁**：rail 入口挪至「会话」正下方（生成业务=会话直接延续，
  先于模型管理类）；顺带修 AppRail 中部不可滚导致的窄高窗口裁剪风险
  （Expanded+SingleChildScrollView，`app_rail_scroll_test` 钉桩）。
- **风格融合**：工坊壳对齐设置页设计语言（AppBar 18 居中/46 紧凑/底部
  描边、TabBar 12px w600 indicatorWeight2、Material 图标全面替代 emoji、
  画廊 surfaceContainerLow 容器）——EngineBar 芯片区窄屏横向滚
  （widget 冒烟实锤 135px 溢出后补）。
- **音乐扩写「异常」定性**：服务端健康（/format_input 中英文 UTF-8 实测
  200；排查中 curl 的 500 是 Git Bash GBK 发送中文所致，非缺陷）。病灶=
  app 侧体验三连：在飞零反馈（LM 一次 25~120s）→ 连点并发压卡 → 60s 超时
  误伤；失败原因被吞成「服务不可用」。修复：expanding 在飞态（转圈/禁键/
  防重入/必复位）、超时 120s、failReason 透传+重试；`_ExpansionCard`
  重写（在飞行/原话对照/歌词全文展开/元数据行）。
- **「后半段听不出唱什么」定性**：歌词密度撑不满时长 → 模型即兴哼唱。
  治理：密度预警（行×5s 估时 < 目标 60% 黄条+三出口）；采用/回放两处
  `nearestDurationStep` 收编 LM 任意秒数（根除下拉表里分裂）；LM 误判
  `[Instrumental]` 不覆盖用户歌词；聊天链扩写在飞占位气泡（同 id upsert
  转正/失败删除）。新用例 12 条全绿（见 CHANGELOG 同日修复条目）。

---

*参考：[music-gen-integration-plan.md](music-gen-integration-plan.md) ·
[image-gen-integration-plan.md](image-gen-integration-plan.md) ·
行业形态核对基于 Suno/Midjourney/Krea/Freepik/Runway/可灵公开产品形态 ·
生曲 A/B 实战记录 `docs/ab-player.html`*
