import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../agent/adb/adb_targets.dart';
import '../agent/dev/ssh/ssh_credentials.dart' show SshConfig;
import '../agent/mcp/mcp_client.dart' show McpServerConfig;
import '../models/agent_persona.dart';
import '../models/api_model.dart';
import '../models/local_model.dart';
import '../models/model_registry.dart';
import 'image_gen_service.dart' show kImageGenDefaultModel;
import 'music_gen_service.dart' show kMusicGenDefaultModel;
import 'video_gen_service.dart' show kVideoGenDefaultModel;

/// 推理引擎相关的用户设置（GPU 加速开??+ 卸载层数 + 后端选择 + 上下文大小）??
///
/// 默认关闭 GPU 加速（用户可在设置页开启；开启后 auto 优先??OpenCL??
/// ??Vulkan ??Adreno 825 上实测等效、均无数值崩坏），卸载层数默??100
/// （全量卸载；llama.cpp 会自??clamp 到模型实际层数）??
/// 上下文大小默??4096，最??65536??
/// 端侧直连搜索引擎 id（与 lib/websearch 引擎实现一一对应）。
const List<String> kDirectEngineIds = [
  'bing_cn',
  'so360',
  'chinaso',
  'sogou',
  'baidu',
  'quark',
];

/// 高风险引擎（风控激进，默认小预算细水长流）。
const List<String> kHighRiskEngineIds = ['sogou', 'baidu', 'quark'];

/// 直连引擎开关默认值 = 全启用。
const List<String> kDefaultDirectEngines = kDirectEngineIds;

class InferenceSettings {
  /// 全局上下文档（2026-11-06 用户拍板）：「全部模型默认 CTX 4096，这是
  /// 最基本的，否则狗毛都干不了；设置里自己拖到 16K，每刻度 512」。这是
  /// 所有本地模型 ctx 的唯一 UI 真源（模型级 > 引擎默认 > 此值经 nCtx
  /// 入场；网关兜底档同值 = LocalServerInference.kGlobalCtxDefault）。
  static const int kContextSizeDefault = 4096;
  static const int kContextSizeMin = 4096;
  static const int kContextSizeMax = 16384;
  static const int kContextSizeStep = 512;

  /// 就近对齐 512 刻度并夹进合法域：滑杆天然踩格；setter/fromJson 用它
  /// 防脏值（老 settings 里 65536/1024 之类的历史档一律吸回合法网格）。
  static int snapContextSize(int v) =>
      ((v / kContextSizeStep).round() * kContextSizeStep)
          .clamp(kContextSizeMin, kContextSizeMax);

  final int gpuLayers;
  final int contextSize;

  /// 是否允许 Qwen3 思考模式（<think> 链）。默认关??= 直接作答，响应更快??
  final bool enableThinking;

  /// 视觉投影器（mmproj）按模型开关（2026-10-15，方案 P4）。
  /// 有条目 = 用户显式配置（开→加载视觉塔，关→纯文本省 ~0.9GB）；
  /// 无条目回退全局 autoLoadMmproj，保持既有用户行为不变。
  final Map<String, bool> visionEnabledByModel;
  /// 启动后自动加载的「默认模型」id。null = 未设置??
  /// 用户在模型管理页对某个已缓存模型勾选「设为默认」后持久化；
  /// 启动进入首页时若该模型已缓存则自动加载，保证开箱即用??
  final String? defaultModelId;

  /// 已配置的 OpenAI 兼容远程模型列表（可配多个，密钥明文存本地）??
  final List<ApiModelConfig> apiModels;

  /// 已登记的本地 GGUF 模型（桌面独立版 v0.0.3 / Phase 2）：
  /// 磁盘上已存在的 .gguf + 加载配置（引擎绑定/视觉塔/草稿/参数覆盖）。
  /// `defaultModelId` 可直接引用其中条目的 id 作为开机自动加载的默认模型。
  final List<LocalModelConfig> localModels;

  /// 引擎安装目录（Phase 3c 按需下载）：null = 默认数据区
  /// （%APPDATA%\WangCai\engines）；用户自选目录时存绝对路径。
  final String? enginesDir;

  /// 引擎下载镜像前缀（Phase 3c）：GitHub 不稳时配 ghproxy 类前缀；
  /// null = 仅官方直连。下载时官方永远排第一位试。
  final String? engineMirror;

  /// 当前激活的 API 模型 id。null = 停用 API 接入（仅用本地模型）??
  /// 路由策略：本地模型优先，仅当本地模型未加??加载失败时才走激活的 API??
  final String? activeApiModelId;

  // ---------------------------------------------------------------
  // 智能体（Agent）配??
  // ---------------------------------------------------------------

  /// 智能体模式总开关。默认开启：无工具时一轮直答（与普通聊天一致）??
  /// 有工具调用时进入工具循环。关??= 完全走普通聊天路径??
  final bool agentEnabled;

  /// 是否启用「新智能体模式」（Phase 0 起重写的事件??ReactLoopAgent）??
  /// - 开启（默认）：走新事件日志 + 主循环（G12 派生请求、失败瀑布、取消竞跑）??
  /// - 关闭：回退到旧 `runAgent` 逻辑（保留可回退）??
  final bool useNewAgentMode;

  /// 智能体驱动模型来源：'local'（本地端侧模型）/ 'api'（API 接入模型）??
  /// null = 跟随默认路由（本地优先，API 兜底）??
  final String? agentModelSource;

  /// 智能体驱动模??id（对应本地模型目??id ??API 模型配置 id）??
  /// ??[agentModelSource] 成对使用；source ??null 时忽略??
  final String? agentModelId;

  /// 智能体模式的上下文长度（n_ctx）。独立于普通聊天的 [contextSize]??
  /// 工具循环需要额外空间容纳「工具调??+ 结果回填」历史??
  final int agentNctx;

  /// 工具循环轮次上限??~20）。默??5：端侧速度有限，轮次过多体验差??
  final int agentMaxRounds;

  /// web_search 每回合调用上限（1~10，默认 5）。对齐 DSH 服务端工具 max_uses
  /// ???壺?ﵽ???޺? web_search ?ܾ???????????????ָ??ž???????????
  final int agentMaxSearchesPerTurn;

  /// goal 无人值守续跑轮数上限（1~20，默认 8）：目标未完成时驱动器自动
  /// 续跑的最大回合数（P1-A goal-round-driver）。
  final int agentGoalMaxRounds;

  /// 远程 MCP server 列表（P2-B）：enabled 的在 API 档回合注册为
  /// `mcp_<server>_<tool>` 工具；失败 server 静默跳过不阻断回合。
  final List<McpServerConfig> mcpServers;

  /// 置顶会话 id 列表（P2 抽屉重构；存 settings 免 DB 迁移）。
  final List<String> pinnedConversationIds;

  /// 端侧 ASR 增强档（true = beam search + blankPenalty，识别更准、首字略慢）。
  final bool asrEnhancedMode;

  /// 启用的热词分类 id（空 = 全部启用）。
  final List<String> asrHotwordCategories;

  /// 自定义热词（每行一个，词表外同音后校正）。
  final String asrHotwordCustom;

  /// 热词分类差量覆盖：用户在分类默认词表上新增的词（catId → 词表）。
  final Map<String, List<String>> asrHotwordAdded;

  /// 热词分类差量覆盖：用户从分类默认词表删除的词（catId → 词表）。
  final Map<String, List<String>> asrHotwordRemoved;

  /// 并发会话槽位（1~4，默认 1）：同时允许执行回合的会话数量。
  /// 智能体/API 会话可真正并行；本地模型路线受引擎单实例约束，
  /// 同一时刻仍只允许一个本地回合（见 chat_provider 门控）。
  final int agentMaxConcurrentTurns;

  /// API 档主动压缩预算（token 估算，默认 32768）：投影历史估算超过该值
  /// 即触发确定性压缩。local 档预算仍由 agentNctx×3/4 派生，不受此项影响。
  /// 配置了端点 contextWindow 时取两者较小值（×7/8 留余量，见 chat_provider）。
  final int agentApiContextBudget;

  /// 每轮生成??token 预算。默??512：足够输出一次工具调??JSON 或一段回答??
  final int agentTokensPerRound;

  /// 单工具执行超时（毫秒）。默??15s：防止工具卡死拖住整个循环??
  final int agentToolTimeoutMs;

  /// 是否允许并行工具调用（默认关闭；开启后??[agentMaxParallel] 分批并发）??
  final bool agentAllowParallelTools;

  /// 并行工具并发上限（默??4；实际再受驱动模型能力夹紧）??
  final int agentMaxParallel;

  /// 生成温度??~2，默??0.7）。工具决策建议偏低，直答场景可偏高??
  final double agentTemperature;

  // ---- API 档智能体参数（独立于 local 档平铺键；双场景档分流）----
  // local 档沿用上面 agentMaxRounds 等平铺键；API 档是云端大模型场景
  // （大生成预算/并行工具/长超时），出厂默认对齐 AgentConfig.forRoute(api)。

  /// API 档：工具循环轮次上限（1~24，默认 16）。
  final int agentApiMaxRounds;

  /// API 档：每步生成 token 预算（默认 8192，云端模型吃满思考与长回答）。
  final int agentApiTokensPerRound;

  /// API 档：生成温度（0~2，默认 0.7）。
  final double agentApiTemperature;

  /// API 档：单工具执行超时毫秒（默认 30000，联网类工具更宽裕）。
  final int agentApiToolTimeoutMs;

  /// API 档：是否允许并行工具调用（默认开）。
  final bool agentApiAllowParallelTools;

  /// API 档：并行执行上限（默认 4）。
  final int agentApiMaxParallel;

  /// 思考失控守卫阈值：按**累计**思考字数计（跨块合计，口径见
  /// [AgentStreamProcessor.thinkingRunaway]）；超限且本步还没有产出即主动停流
  /// 止损（thinkingOverflow → 抢救已产出内容 + 关思考重试一次）。默认 6000；
  /// 确实需要长推理的模型按机型调大（上限 65536）。
  final int agentThinkingMaxChars;

  /// 智能体「工具决策步」是否允许思考（默认 false = 思考失控治理）。
  ///
  /// 端侧小模型思考失控（独白不收口、动辄几万字把预算与上下文吃光）几乎
  /// 都发生在工具决策步——那一步只需产出一个工具调用，长思考纯属烧 token。
  /// 默认只在组织最终答案时允许思考；打开 = 每步都允许（行为同旧版）。
  final bool agentThinkingOnToolSteps;

  /// 对话区文字整体缩放（0.7~1.3，默认 1.0 = 当前字号）。
  /// 以 TextScaler 作用于消息列表（气泡/思考/工具卡/时间戳整体缩放）。
  final double chatTextScale;

  /// 全局 UI 缩放（2026-10-24 harness 改造）：devicePixelRatio 乘数，
  /// 0.85–1.30。1.0 = 跟随系统；整体等比放大/缩小全部 UI（图标/文字/间距）。
  final double uiScale;

  /// composer 快捷图标白名单（2026-10-25）：KV 环右侧的快捷功能图标，
  /// 默认空 = 全部关闭；在「更多 → 快捷设置」里逐个开启。
  /// 合法 id：agent/model/persona/plan/skills/plugins。
  final List<String> composerQuickActions;

  /// 自动压缩阈值（占用比例，0.5–0.95，默认 0.8）：上下文占用越过该刻度
  /// 自动触发存储级压缩（占用详情面板刻度条上可拖动调节）。
  final double autoCompactThreshold;

  /// 应用外观（2026-10-25）：`system`（跟随系统，默认）/ `light` / `dark`。
  final String themeMode;

  /// 关闭窗口时最小化到托盘（默认开）：true = 关窗隐藏到托盘（进程驻留，
  /// 托盘单击还原）；false = 关窗直接退出（卸载引擎 + destroy）。
  /// 消息 APP 形态（2026-11-06 用户定案）。
  final bool closeToTray;

  /// 紧凑窄长窗模式（默认关）：开启后主窗口切到窄高预设（~400 宽 × 屏幕高
  /// 85%），左栏自动收起，纯单列聊天——类似消息通信 APP 的沉浸窄窗。
  final bool compactWindow;

  /// 子代理工具（subagent，spawn/fork）注册开关。默认开??
  /// 不变量固定（深度 ??2 / 子代理审批恒 never / 每层独立预算）??
  final bool agentSubagentEnabled;

  /// 子代理专用 API 模型（P3-2 按步路由最小形态）：非空且存在于 apiModels
  /// 时，子代理用这个（通常更便宜/更快）的 API 配置驱动，父回合仍用主模型。
  /// 空串 = 跟随父模型（默认，行为与旧版一致）。仅 API 档生效。
  final String agentSubagentApiModelId;

  /// 压缩摘要专用 API 模型 id（P1-B 按步模型路由的压缩分支）：非空时上下文
  /// 压缩的旧区摘要交给该（更便宜的）模型；空 = 回退子代理模型，再回退主模型。
  final String agentCompressionApiModelId;

  /// 上下文超限自动压缩（默认开；关闭后超限直接报错终止）??
  /// 智能体提示词档位（2026-10-27 K90 真机定案）：'auto' = API 恒完整档、本地按
  /// 模型 id/文件大小自动判精简档；'compact' = 强制精简；'full' = 强制完整。
  /// 精简档只给本地小模型瘦身系统提示（实测 Ling-3.0-tiny 在 4580 token 系统提示
  /// 下整回合不调工具、编造「已查询到天气」）；API 档恒完整，不受此项影响。
  final String agentPromptTierMode;

  final bool agentCompactEnabled;

  /// 超长工具输出溢写落盘（默认开；模型侧只留摘要与文件定位）??
  final bool agentSpillEnabled;

  // ---- 语音播报（Edge 在线 TTS）----

  /// Edge TTS 总开关（默认关）：开 = 回答气泡出现 🔊 按钮、允许自动播报。
  final bool edgeTtsEnabled;

  /// 回复完成后自动播报（默认关；需 edgeTtsEnabled 同时开启）。
  final bool edgeTtsAutoSpeak;

  /// 音色 ShortName（默认 zh-CN-XiaoxiaoNeural 晓晓，公认最优中文女声）。
  final String edgeTtsVoice;

  /// 语速（-50 ~ +100 → SSML "+N%"）。
  final int edgeTtsRate;

  /// 音调（-50 ~ +50 Hz → SSML "+NHz"）。
  final int edgeTtsPitch;

  /// 音量（-50 ~ +50 → SSML "+N%"）。
  final int edgeTtsVolume;

  // ---- 语音交互总控（ASR&TTS 重构专项，docs/asr-tts-refactor-plan.md §6）----

  /// 语音交互总开关（默认**关**）：关 = 不占麦、不加载模型，零 footprint。
  /// 按住说话 / 唤醒对话 / 插件听写 / 自动朗读四方统一受此门控（VoiceService）。
  final bool voiceEnabled;

  /// 唤醒对话开关（默认关；依赖 KWS 模型就位，规格见唤醒篇）。
  final bool voiceWakeEnabled;

  /// 唤醒对话「定稿后自动发送」（D2 拍板：用户可设置，**默认自动**）。
  /// 开 = 定稿上屏可编辑 3s 缓冲后自动发、期间可随时打断取消；关 = 手动确认发。
  final bool voiceWakeAutoSend;

  /// 唤醒后无输入结束会话秒数（3–30，默认 10）。
  final int voiceWakeNoInputSec;

  /// 唤醒对话单次输入最长秒数（5–600，默认 60）。
  final int voiceWakeMaxInputSec;

  /// VAD 段尾静音定稿毫秒（600–1200，默认 800）。
  final int voiceVadTailSilenceMs;

  /// TTS 引擎（'offline' = matcha 离线默认 / 'edge' = 在线高品质音色可选）。
  /// edge 需 [edgeTtsEnabled] 单独勾选；'edge' 仅表示**优先**在线，失败仍回落离线。
  final String voiceTtsEngine;

  /// 自动朗读总开关（默认关；生效条件 = voiceEnabled && voiceAutoSpeak，
  /// 语义自旧 edgeTtsAutoSpeak 并入）。
  final bool voiceAutoSpeak;

  /// 快速响应模式（默认开）：SenseVoice/TTS 常驻内存预热（+~400MB 换首唤不卡）。
  final bool voiceQuickResponse;

  /// 语音常驻唤醒（KWS「汪柴」，默认**关**）：开 = 待命麦常驻（KWS worker
  /// CPU ≤5% 单核实测），说「汪柴」自动起唤醒对话；依赖 KWS 模型（设置引导下载）。
  final bool voiceWakeKws;

  /// 唤醒灵敏度（0.3–0.9，默认 0.75）：UI 口径；
  /// 底层阈值 = clamp(1 − v, 0.1, 0.45)（≥0.3 实测合成音必漏，上限封死）。
  final double voiceWakeSensitivity;

  /// 回合轨迹自动落盘（P0 轨迹导出，默认关）：每回合结束把 SessionLog
  /// 整份事件流写 `ApplicationSupport/traces/*.jsonl`（回放/评估/排障用）。
  final bool agentTraceExportEnabled;

  /// 联网搜索工具总开关（默认开启：web_search 默认注册，可手动关闭）??
  final bool webSearchEnabled;

  /// 联网搜索 SearXNG 实例地址（用户在「设????API 接入 ??联网搜索」填写）??
  ///
  /// 默认留空 = 未配置。不要预置任何个人实例地址；空地址??provider 会返??
  /// "请先在设置里填写地址"的诊断，而不是拿 127.0.0.1 去连手机自己??
  final String webSearchSearXngBaseUrl;

  /// SearXNG 实例??API key（私有实例才需要；??= 无需密钥）??
  final String? webSearchSearXngApiKey;

  /// 单次 SearXNG 搜索最多返回来源条数（对齐 DSH 默认 8）??
  final int webSearchSearXngMaxResults;

  /// 单次 SearXNG 搜索超时毫秒??
  ///
  /// 默认 30s：SearXNG 聚合多引擎本身就慢（一台自建实例走全引擎实??21s，多??
  /// 时间耗在其访问不到的引擎上），旧??15s 默认值会让这类实??*每次都必然超??*??
  /// ??[webSearchSearXngEngines] 只留可达引擎后可降到秒级??
  final int webSearchSearXngTimeoutMs;

  /// SearXNG 搜索语言（如 "zh-CN"）；??= 不指定??
  final String? webSearchSearXngLanguage;

  /// SearXNG 搜索分类（如 "general","news"）；??= 不指定??
  final String? webSearchSearXngCategories;

  /// SearXNG 引擎白名单（逗号分隔，如 `bing,sogou`）??
  ///
  /// Ĭ????? = ??ʵ??????????Щ???档??ʵ???ϴ??ڷ??ʲ?????????ʱ???????Ӱ?????
  /// 里去掉可把搜索从二十秒级降到秒级。若白名单里有该实例不认识的引擎，SearXNG ??
  /// ??400，provider 会自动去掉该参数重试一次（??SearXNGSearchProvider.search）??
  final String? webSearchSearXngEngines;

  /// 端侧直连搜索引擎开关（SearXNG 地址为空时生效）。
  ///
  /// 保存启用的引擎 id（bing_cn/so360/chinaso/sogou/baidu/quark）。
  /// 空列表 = 直连搜索整体不可用（available() 会给出诊断）。
  final List<String> webSearchDirectEngines;

  /// 端侧直连引擎总开关（默认开）。打开时**优先级最高**：即使配置了
  /// SearXNG 地址也优先用端侧直连；关闭后回到 SearXNG 模式
  /// （未配置地址则 web_search 报"未配置"诊断）。
  final bool webSearchDirectEnabled;

  /// 低风险引擎（bing_cn/so360/chinaso）每 10 分钟窗口内的请求预算。
  /// 「细水长流」管控：预算耗尽该引擎跳过本轮（status=budget），窗口到期自动恢复。
  final int webSearchDirectLowRiskPerWindow;

  /// 高风险引擎（sogou/baidu/quark，风控激进）每 10 分钟窗口内的请求预算。
  /// 默认 2：偶尔贡献高质量结果，又不至于因连续请求被判定机器行为。
  final int webSearchDirectHighRiskPerWindow;

  /// shell 执行工具开关（默认开启：端侧能力向强扩展，不自我设限??
  /// 用户可在设置中关闭）??
  final bool agentShellEnabled;

  /// python_exec 工具开关（默认开启：嵌入??CPython，脚本能力向强扩展；
  /// 未集??Chaquopy 时工具优雅降级为明确错误）??
  final bool agentPythonEnabled;

  /// 沙箱完整文件系统授权（对??DSH danger-full-access）：开启后允许
  /// 智能体经用户逐次审批访问公共目录/完整文件系统（依??
  /// MANAGE_EXTERNAL_STORAGE / All-Files-Access）。
  final bool agentFullFileAccess;

  /// 长期记忆开关（memory_set/memory_get）。默??*关闭**：跨会话持久??
  /// 的记忆可能积累偶发错误（不同模型/情况误写），开启后由用户显式配置??
  final bool agentMemoryEnabled;

  /// 推理引擎：是否默认加载视觉投影器（mmproj）。默??true（针对有投影器的
  /// 模型）；关闭后视觉模型仅文本推理，不加载投影器??
  final bool autoLoadMmproj;

  /// 推理引擎：GPU/CPU 占用率监控呈现（模型状态栏底部双色线）。默认开启??
  final bool showResourceMonitor;

  /// 占用率采样周期（秒）??~30。默??0：仅推理时事件驱动采样（空闲不采样，
  /// 省电）；>0：每??N 秒周期性采样（空闲也更新线条）??
  final int resourceSampleIntervalSec;

  /// OOM 内存守卫总开关（设置→推理引擎→内存守卫）。默认开启：加载前预检
  /// 「模型体??+ 预检余量」是否超出可用内存，超出则拒绝加载，防止 UMA 手机
  /// 整机硬死机。关??= 完全跳过守卫拒绝（高级用户排障用，有死机风险）??

  /// OOM 预检余量（MB，默??768）。加载前 MemAvailable 扣除该余量后再与
  /// 模型体积比较；调小更容易放过接近极限的大模型，调大更保守??

  /// OOM 加载后余量（MB，默??1536）。加载完成后 KV cache / 图计算缓冲的
  /// 内存预算 = MemAvailable - 该余量；调小可给 KV 更大空间，调大更保守??

  /// KV 缓存精度（设置→推理引擎→KV 精度）：'q4_0'（默认）或 'q8_0'。
  /// 端侧内存必须量化：默认 Q4。仅量化 K；V 恒为 F16——V 量化要求开启
  /// flash attention，本 app 保持关闭（上游会硬报错）。改后重新加载模型生效。

  /// [dspark 2026-10-14] flash attention（设置→推理引擎）。默认关（历史原因：
  /// 统一 KV + FA + 每轮 seq_rm 曾在真机 turn 2 出乱码）。开启后 V 跟随 K 的
  /// 量化格式；hybrid（recurrent 层）架构原生层会强制关闭。改后重新加载生效。

  /// GPU 推理时限制刷新率（防闪纹，2026-10-07 小米13 定案）：模型加载/
  /// prefill 的瞬时显存带宽会挤占显示供帧（Adreno UMA），期间临时锁 60Hz、
  /// 回合结束恢复。默认开；CPU 后端无此现象（chat_provider 侧跳过）。

  /// prefill 宽度 n_ubatch：0 = 自动（统一 512，默认行为）；32~512 = 拆小单次
  /// dispatch 计算 burst，缓解 Adreno 持续满血计算触发的 GPU 挂死（代价：
  /// prefill 变慢）。2026-10-16 起对任意后端生效（CPU 恒 16 已证伪废除）。

  /// Vulkan 禁用 subgroup 扩展（GGML_VK_NO_SUBGROUP）：turnip 在部分芯片
  /// （Adreno 740 等）的 GPU 挂死嫌疑源之一。默认关；切换后需重启 app
  /// 生效（vulkan 设备初始化每进程仅一次）。

  /// 智能 MoE 加载（超大 MoE 统一架构，2026-10-14）：内存预算路由。
  /// 开启（默认）= 拆分 MoE 模型走专家 slot 动态加载（dense 常驻 + 专家按需
  /// preadv 流式读入）；关闭 = 走整包全加载（-les 剥离版主文件缺专家，会失败
  /// 并提示开启本开关）。

  /// 按模型启用的工具清单：`{modelId: [toolName]}`。空 = 使用该模??
  /// 目录声明的默认工具集（agentDefaults.enabledTools）??
  final Map<String, List<String>> agentToolsByModel;

  /// 按模型的 agent 配置覆盖：`{modelId: {maxRounds, tokensPerRound, nctx}}`??
  /// 覆盖全局默认值（模型目录 agentDefaults 合并到用户设置）??
  final Map<String, Map<String, dynamic>> agentByModel;

  /// 用户自定义智能体人格列表（标准人格恒存在、不落盘，见
  /// [kStandardPersonaId]）。每个人格 = 名字 + 人设提示词，注入系统提示词。
  final List<AgentPersona> agentPersonas;

  /// 当前激活的人格 id。标准人格 = [kStandardPersonaId]（默认）；
  /// 指向的自定义人格不存在时回落标准人格。
  final String activePersonaId;

  // ---------------------------------------------------------------
  // 开发模式（Dev Agent）
  // ---------------------------------------------------------------

  /// 开发模式总开关（默认关闭 = 现有行为零回归）。
  /// 开启后：注册 Dev 工具组（git/plan/ssh/run_tests）、注入 DevContext、
  /// 文件/记忆工具跟随激活工作区。
  final bool devModeEnabled;

  /// 当前激活工作区 id（默认 'default' = app workspace 根目录）。
  /// 由 DevSessionController 持久化激活态；此处仅保存设置默认值。
  final String devWorkspaceId;

  /// SSH 开发环境配置列表（Termux / 远程电脑可各一条，按 [SshConfig.id] 区分）。
  /// 空列表 = 未配置。旧版单配置 [SshConfig] 自动迁移为列表首项。
  final List<SshConfig> sshConfigs;

  /// ADB 远程控制总开关（app 内置纯 Dart ADB 客户端，直连另一台手机）。
  ///
  /// 用户定案：**放行只看这一个开关，不做逐次审批** —— 关闭时 `adb` 工具在
  /// execute 体内直接拒绝；开启后也**只允许连 [adbTargets] 白名单里的机器**
  /// （模型无权指定任意 host，否则一次提示词注入就能把手机当跳板）。
  final bool adbEnabled;

  /// 可控制的手机白名单（ip:port）。空列表 = 一台都没配，工具会引导去设置添加。
  final List<AdbTarget> adbTargets;

  // ---- 图像生成（Unsloth Studio，docs/image-gen-integration-plan.md）----

  /// 图像生成总开关（默认关；开启后聊天 🎨/「/图」入口与 generate_image
  /// 工具才可用——与 webSearchEnabled 同一门控语义）。
  final bool imageGenEnabled;

  /// 生图服务地址（如 http://127.0.0.1:8888 或局域网 IP）。空串 = Windows
  /// 回落 [kImageGenDefaultBaseUrl]，其余平台视为未配置（提示手填 LAN 地址）。
  final String imageGenBaseUrl;

  /// 生图模型名（= 服务端模型扫描目录注册名，`GET /v1/models` 可列实际 id）。
  final String imageGenModel;

  /// 默认出图尺寸档位（kImageGenSizes 之一；脏值回落 1024x1024）。
  final String imageGenDefaultSize;

  /// 生图提示词扩写开关（2026-11-12 一实例三角色方案，默认开）：🎨/「/图」
  /// 发送后先经 [ImagePromptRewriter] 扩写并出确认卡，用户过目再生图；
  /// 关 = 旧直发行为。扩写模型不可用/失败自动直发，永不阻塞（compaction 纪律）。
  final bool imageGenRewriteEnabled;

  /// 扩写模型（apiModels 档 id；本机推荐 = tools/imagegen-server :8899 的
  /// chat 档，与生图共用同一份常驻 Qwen3-VL）。空 = 跟随当前 API 主模型，
  /// 主模型是本地引擎档时跳过扩写直发。
  final String imageGenRewriteModelId;

  // ---- 音乐生成（ACE-Step，docs/music-gen-integration-plan.md）----

  /// 音乐生成总开关（默认关；开启后「/曲」入口与 generate_music 工具才
  /// 可用——与 imageGenEnabled 同一门控语义）。
  final bool musicGenEnabled;

  /// 生曲服务地址（tools/musicgen-server，默认 8900）。空串 = Windows
  /// 回落 [kMusicGenDefaultBaseUrl]，其余平台视为未配置（提示手填 LAN 地址）。
  final String musicGenBaseUrl;

  /// 生曲 DiT 模型名（`GET /v1/models` 可列实际 id，如 acestep-v15-turbo）。
  final String musicGenModel;

  /// 默认生曲时长档（秒，kMusicGenDurations 之一；脏值回落 120）。
  final int musicGenDefaultDuration;

  /// 生曲扩写开关（默认开）：「/曲」发送后先经服务端 `/format_input`
  /// LM 增强并出确认卡，用户过目/改词再生曲；关 = 直发。扩写失败自动
  /// 直发，永不阻塞（与 imageGenRewriteEnabled 同款降级纪律）。
  final bool musicGenFormatEnabled;

  // ---- 创作工坊 · 视频模态（docs/creation-workshop-plan.md，2026-11-16）----
  // 图像/音乐连接配置**复用** imageGen*/musicGen* 字段（配置单一来源纪律），
  // 这里只新增视频模态与工坊行为字段。密钥一律只进 SecureApiKeyStore。

  /// 视频生成总开关（默认关；工坊视频页签与引擎状态条芯片依此门控）。
  final bool workshopVideoEnabled;

  /// 视频服务地址（tools/videogen-server，默认 8901）。空串 = Windows
  /// 回落本机默认（三模态同款地址语义）。
  final String workshopVideoBaseUrl;

  /// 视频模型档（ltx-video-2b/wan-t2v-1.3b/wan-i2v-1.3b/wan-t2v-14b；
  /// `api:` 前缀 = API 兜底网关，密钥走网关档 id）。
  final String workshopVideoModel;

  /// API 兜底网关地址（workshopVideoModel 为 `api:` 档时生效；空 = 回落
  /// workshopVideoBaseUrl——网关与本地壳可同机共部署）。
  final String workshopVideoApiBaseUrl;

  /// 视频默认时长档（秒，kVideoGenDurations 之一；脏值回落 5）。
  final int workshopVideoDefaultDuration;

  /// 视频默认分辨率档（WxH，kVideoGenSizes 之一；脏值回落 832x480）。
  final String workshopVideoDefaultSize;

  /// 工坊批量数记忆（1-4；生成按钮「×N」默认值）。
  final int workshopDefaultBatch;

  // ---- 统一扩写框架（docs/prompt-expansion-plan.md v2.1，2026-11-17）----
  // 四源（serverNative/loadedLlm/localNpu/api）× 三模态；每模态可钉源、
  // 可配提问模式与模型。字段存储留在 InferenceSettings（UI 归属挪工坊
  // 「多模态设置」页，见 §7），旧设置零迁移。

  /// 音乐扩写源：auto | serverNative | loadedLlm | localNpu | api。
  final String promptRewriteSourceMusic;

  /// 图像扩写源（同上取值）。
  final String promptRewriteSourceImage;

  /// 视频扩写源（同上取值；auto 链落 loadedLlm :8899）。
  final String promptRewriteSourceVideo;

  /// 音乐扩写模型（localNpu = 本地模型库 id；api = apiModels 档 id；
  /// loadedLlm 的 :8899 TE 档无需填）。
  final String promptRewriteModelMusic;

  /// 图像扩写模型（同上语义）。
  final String promptRewriteModelImage;

  /// 视频扩写模型（同上语义）。
  final String promptRewriteModelVideo;

  /// 音乐提问模式：auto（默认，缺口才问）| off | always。
  final String promptClarifyMusic;

  /// 图像提问模式（同上取值）。
  final String promptClarifyImage;

  /// 视频提问模式（同上取值）。
  final String promptClarifyVideo;

  /// 本地 NPU 扩写模型自动加载策略：ask（默认，页签内一键加载）|
  /// workshopOpen（进工坊即预载）| never。无 NPU 能力整机忽略。
  final String localNpuAutoLoad;

  // ---- API 直驱三场景（方案 §6/§11.1；密钥只进 SecureApiKeyStore，
  // id：kImageGenGatewayApiKeyId / kMusicGenGatewayApiKeyId / 视频既有）----

  /// 图像生成路由：auto | localShell | api。
  final String imageGenRoute;

  /// 音乐生成路由（同上取值）。
  final String musicGenRoute;

  /// 视频生成路由（同上取值；既有 `api:` 前缀档优先）。
  final String videoGenRoute;

  /// 图像 API 网关地址（openaiSync 族 /v1/images/generations；空 = 未配置）。
  final String imageGenApiBaseUrl;

  /// 音乐 API 网关地址（asyncTask 族 release_task/query_result 契约；
  /// 空 = 未配置）。
  final String musicGenApiBaseUrl;

  /// 当月 API 生成计数（错峰泄压/账务透明，仅本地计数——键 music|image|video）。
  final Map<String, int> apiGenCounts;

  /// 计数归属月份（YYYY-MM；跨月自动清零）。
  final String apiGenMonth;

  // ---- 画廊策略（§11.4 拍板收编进「多模态设置」）----

  /// 清理建议阈值（天；资产落盘超期且未收藏 = 建议清理）。
  final int galleryCleanupDays;

  /// 删除是否弹确认（默认开——「删除提示确认即可」纪律）。
  final bool galleryDeleteConfirm;

  /// 删除时是否提示「被 N 个成片引用」（lineage）。
  final bool galleryReferenceHint;

  /// BGM 合成时音乐淡出时长（秒，MV/BGM 壳端 ffmpeg 用）。
  final int videoBgmFadeSec;

  /// 提问 chip 用户自沉淀词库（id → 追加词；「多模态设置」可重置）。
  final Map<String, List<String>> promptVocabAdditions;

  /// 生成模型候选注册表（去写死——出厂模板 kDefaultModelRegistry 起步，
  /// 用户可增删改；本地候选以壳 /v1/models 实列为准校验）。
  final List<GenerationModelEntry> generationModelRegistry;

  /// 危险命令策略：'deny'（默认，黑名单直接拒绝）/ 'ask'（转用户审批）。
  final String dangerousCommandPolicy;

  /// Dev 工具逐组开关（P2-D1）：组名 git/ssh/plan/task/verify；
  /// 缺省键 = 开（与旧行为一致）。
  final Map<String, bool> devToolToggles;

  bool devToolGroupEnabled(String group) => devToolToggles[group] ?? true;

  // ---- 联网搜索默认值（保持中性：不预置任何个人实例）----
  // 地址默认留空 = 未配置。真机上没有可用实例时，provider 会给??请先??
  // 设置 ??联网搜索填写地址"的明确诊断，而不是拿 127.0.0.1 去连手机自己??
  static const String kDefaultSearXngBaseUrl = '';

  // 引擎白名单默认留??= 由实例决定。实例上有不可达引擎（如墙内实例挂着
  // google cse / duckduckgo）时，用户自行填写可达引擎可显著提??
  // （实测某实例：全引擎 21s ??指定 2 个可达引??2.5s）??
  static const String kDefaultSearXngEngines = '';

  // 超时 30s：实例聚合多引擎本身就要十几到二十几秒，15s 会稳定误杀??
  static const int kDefaultSearXngTimeoutMs = 30000;

  const InferenceSettings({
    // 默认开??GPU：与 gpuLayers=100 全量卸载一致；??settingsProvider
    // 异步 _load() 完成前，UI/加载逻辑若读取默认值，仍应??GPU 路径??
    // 避免启动后首次加载模型意外落??CPU??
    this.gpuLayers = 100,
    this.contextSize = kContextSizeDefault,
    this.enableThinking = false,
    Map<String, bool>? visionEnabledByModel,
    this.defaultModelId,
    List<ApiModelConfig>? apiModels,
    List<LocalModelConfig>? localModels,
    this.enginesDir,
    this.engineMirror,
    this.activeApiModelId,
    // ---- 智能体（Agent??---
    this.agentEnabled = true,
    this.useNewAgentMode = true,
    this.agentModelSource,
    this.agentModelId,
    this.agentNctx = 8192,
    // 2026-09-28 调大：5 步/512 token 对真实任务太小（多步任务必撞上限、
    // 思考型模型 512 连工具调用都写不完被截断）。存量等于旧默认的值在
    // fromJson 一次性迁移到新默认。
    this.agentMaxRounds = 12,
    this.agentMaxSearchesPerTurn = 5,
    this.agentGoalMaxRounds = 8,
    this.mcpServers = const [],
    this.pinnedConversationIds = const [],
    this.asrEnhancedMode = false,
    this.asrHotwordCategories = const [],
    this.asrHotwordCustom = '',
    this.asrHotwordAdded = const {},
    this.asrHotwordRemoved = const {},
    this.agentMaxConcurrentTurns = 1,
    this.agentApiContextBudget = 32768,
    this.agentTokensPerRound = 1024,
    this.agentToolTimeoutMs = 15000,
    this.agentAllowParallelTools = false,
    this.agentMaxParallel = 4,
    this.agentTemperature = 0.7,
    this.agentApiMaxRounds = 16,
    this.agentApiTokensPerRound = 8192,
    this.agentApiTemperature = 0.7,
    this.agentApiToolTimeoutMs = 30000,
    this.agentApiAllowParallelTools = true,
    this.agentApiMaxParallel = 4,
    this.agentThinkingMaxChars = 6000,
    this.agentThinkingOnToolSteps = false,
    this.chatTextScale = 1.0,
    this.uiScale = 1.0,
    this.composerQuickActions = const [],
    this.autoCompactThreshold = 0.8,
    this.themeMode = 'system',
    this.closeToTray = true,
    this.compactWindow = false,
    this.agentSubagentEnabled = true,
    this.agentSubagentApiModelId = '',
    this.agentCompressionApiModelId = '',
    this.agentPromptTierMode = 'auto',
    this.agentCompactEnabled = true,
    this.agentSpillEnabled = true,
    this.edgeTtsEnabled = false,
    this.edgeTtsAutoSpeak = false,
    this.edgeTtsVoice = 'zh-CN-XiaoxiaoNeural',
    this.edgeTtsRate = 0,
    this.edgeTtsPitch = 0,
    this.edgeTtsVolume = 0,
    this.voiceEnabled = false,
    this.voiceWakeEnabled = false,
    this.voiceWakeAutoSend = true,
    this.voiceWakeNoInputSec = 10,
    this.voiceWakeMaxInputSec = 60,
    this.voiceVadTailSilenceMs = 800,
    this.voiceTtsEngine = 'offline',
    this.voiceAutoSpeak = false,
    this.voiceQuickResponse = true,
    this.voiceWakeKws = false,
    this.voiceWakeSensitivity = 0.75,
    this.agentTraceExportEnabled = false,
    this.webSearchEnabled = true,
    this.webSearchSearXngBaseUrl = kDefaultSearXngBaseUrl,
    this.webSearchSearXngApiKey,
    this.webSearchSearXngMaxResults = 8,
    this.webSearchSearXngTimeoutMs = kDefaultSearXngTimeoutMs,
    this.webSearchSearXngLanguage,
    this.webSearchSearXngCategories,
    this.webSearchSearXngEngines = kDefaultSearXngEngines,
    this.webSearchDirectEngines = kDefaultDirectEngines,
    this.webSearchDirectEnabled = true,
    this.webSearchDirectLowRiskPerWindow = 10,
    this.webSearchDirectHighRiskPerWindow = 4,
    this.agentShellEnabled = true,
    this.agentPythonEnabled = true,
    this.agentFullFileAccess = false,
    // 长期记忆默认开启（2026-10-01 P1：系统提示自动注入【用户记忆】段，
    // 跨会话偏好/事实是"智能感"的核心；设置里仍可关）。
    this.agentMemoryEnabled = true,
    // ---- 推理引擎 ----
    this.autoLoadMmproj = true,
    this.showResourceMonitor = true,
    this.resourceSampleIntervalSec = 1,
    // OOM 内存守卫默认开启，余量默认与原生层常量一致（768 / 1536 MB）??
    Map<String, List<String>>? agentToolsByModel,
    Map<String, Map<String, dynamic>>? agentByModel,
    List<AgentPersona>? agentPersonas,
    this.activePersonaId = kStandardPersonaId,
    // ---- 开发模式（Dev Agent）----
    this.devModeEnabled = false,
    this.adbEnabled = false,
    this.imageGenEnabled = false,
    this.imageGenBaseUrl = '',
    this.imageGenModel = kImageGenDefaultModel,
    this.imageGenDefaultSize = '1024x1024',
    this.imageGenRewriteEnabled = true,
    this.imageGenRewriteModelId = '',
    this.musicGenEnabled = false,
    this.musicGenBaseUrl = '',
    this.musicGenModel = kMusicGenDefaultModel,
    this.musicGenDefaultDuration = 120,
    this.musicGenFormatEnabled = true,
    this.workshopVideoEnabled = false,
    this.workshopVideoBaseUrl = '',
    this.workshopVideoModel = kVideoGenDefaultModel,
    this.workshopVideoApiBaseUrl = '',
    this.workshopVideoDefaultDuration = 5,
    this.workshopVideoDefaultSize = '832x480',
    this.workshopDefaultBatch = 1,
    this.promptRewriteSourceMusic = 'auto',
    this.promptRewriteSourceImage = 'auto',
    this.promptRewriteSourceVideo = 'auto',
    this.promptRewriteModelMusic = '',
    this.promptRewriteModelImage = '',
    this.promptRewriteModelVideo = '',
    this.promptClarifyMusic = 'auto',
    this.promptClarifyImage = 'auto',
    this.promptClarifyVideo = 'auto',
    this.localNpuAutoLoad = 'ask',
    this.imageGenRoute = 'auto',
    this.musicGenRoute = 'auto',
    this.videoGenRoute = 'auto',
    this.imageGenApiBaseUrl = '',
    this.musicGenApiBaseUrl = '',
    this.apiGenCounts = const {},
    this.apiGenMonth = '',
    this.galleryCleanupDays = 90,
    this.galleryDeleteConfirm = true,
    this.galleryReferenceHint = true,
    this.videoBgmFadeSec = 2,
    this.promptVocabAdditions = const {},
    List<GenerationModelEntry>? generationModelRegistry,
    this.devWorkspaceId = 'default',
    List<SshConfig>? sshConfigs,
    List<AdbTarget>? adbTargets,
    this.dangerousCommandPolicy = 'deny',
    this.devToolToggles = const {},
  })  : sshConfigs = sshConfigs ?? const [],
        adbTargets = adbTargets ?? const [],
        visionEnabledByModel = visionEnabledByModel ?? const {},
        apiModels = apiModels ?? const [],
        localModels = localModels ?? const [],
        agentToolsByModel = agentToolsByModel ?? const {},
        agentByModel = agentByModel ?? const {},
        agentPersonas = agentPersonas ?? const [],
        generationModelRegistry =
            generationModelRegistry ?? kDefaultModelRegistry;

  /// 便捷读取：按 id 取 SSH 配置（空 id / 找不到 → null）。
  SshConfig? sshConfigFor(String? id) {
    if (id == null || id.isEmpty) return null;
    for (final c in sshConfigs) {
      if (c.id == id) return c;
    }
    return null;
  }

  /// 便捷读取：视觉模型是否加载 mmproj 视觉塔。按模型显式配置优先，
  /// 未配置回退全局 autoLoadMmproj（既有默认行为不变）。
  bool visionEnabled(String modelId) =>
      visionEnabledByModel[modelId] ?? autoLoadMmproj;

  /// ??ݶ?ȡ??ĳ??ģ?????õĹ????嵥?????б? = ?????ģ??Ŀ¼??????
  /// agentDefaults.enabledTools（目录合并逻辑??agent 接入层）??
  List<String> agentToolsFor(String modelId) =>
      agentToolsByModel[modelId] ?? const [];

  /// 便捷读取：某个模型的 agent 配置覆盖（未配置返回 null）??
  Map<String, dynamic>? agentConfigFor(String modelId) => agentByModel[modelId];

  /// 便捷读取：当前激活的 API 模型配置；未激??不存在返??null??
  /// 便捷读取：当前激活的智能体人格。
  /// 标准人格返回 null（调用方按“无人格附加指令”处理）；
  /// 激活 id 指向的自定义人格不存在（已删除/损坏）时回落标准人格。
  AgentPersona? activePersona() {
    if (activePersonaId == kStandardPersonaId) return null;
    for (final persona in agentPersonas) {
      if (persona.id == activePersonaId) return persona;
    }
    return null;
  }

  ApiModelConfig? activeApiModel() {
    if (activeApiModelId == null) return null;
    for (final cfg in apiModels) {
      if (cfg.id == activeApiModelId) return cfg;
    }
    return null;
  }

  /// 双场景档生效参数视图：按驱动路线取 local 平铺键或 API 专键。
  AgentProfile agentProfileFor({required bool useApi}) => useApi
      ? AgentProfile(
          maxRounds: agentApiMaxRounds,
          tokensPerRound: agentApiTokensPerRound,
          temperature: agentApiTemperature,
          toolTimeoutMs: agentApiToolTimeoutMs,
          allowParallelTools: agentApiAllowParallelTools,
          maxParallel: agentApiMaxParallel,
        )
      : AgentProfile(
          maxRounds: agentMaxRounds,
          tokensPerRound: agentTokensPerRound,
          temperature: agentTemperature,
          toolTimeoutMs: agentToolTimeoutMs,
          allowParallelTools: agentAllowParallelTools,
          maxParallel: agentMaxParallel,
        );

  InferenceSettings copyWith({
    int? gpuLayers,
    int? contextSize,
    bool? enableThinking,
    Map<String, bool>? visionEnabledByModel,
    String? defaultModelId,
    // defaultModelId 为可??String，无法用 `?? this` 区分「未传」与「清空」，
    // 故增加显式清空标记，供取消默认模型时使用??
    bool clearDefaultModel = false,
    List<ApiModelConfig>? apiModels,
    List<LocalModelConfig>? localModels,
    String? enginesDir,
    String? engineMirror,
    bool clearEnginesDir = false,
    bool clearEngineMirror = false,
    String? activeApiModelId,
    // activeApiModelId 同样可空，需显式标记以区分「未传」与「停用」??
    bool clearActiveApiModel = false,
    // ---- 智能体（Agent??---
    bool? agentEnabled,
    bool? useNewAgentMode,
    String? agentModelSource,
    String? agentModelId,
    // agentModelSource/agentModelId 均可空，需显式标记区分「未传」与「清空」??
    bool clearAgentModel = false,
    int? agentNctx,
    int? agentMaxRounds,
    int? agentMaxSearchesPerTurn,
    int? agentGoalMaxRounds,
    List<McpServerConfig>? mcpServers,
    List<String>? pinnedConversationIds,
    bool? asrEnhancedMode,
    List<String>? asrHotwordCategories,
    String? asrHotwordCustom,
    Map<String, List<String>>? asrHotwordAdded,
    Map<String, List<String>>? asrHotwordRemoved,
    int? agentMaxConcurrentTurns,
    int? agentApiContextBudget,
    int? agentTokensPerRound,
    int? agentToolTimeoutMs,
    bool? agentAllowParallelTools,
    int? agentMaxParallel,
    double? agentTemperature,
    int? agentApiMaxRounds,
    int? agentApiTokensPerRound,
    double? agentApiTemperature,
    int? agentApiToolTimeoutMs,
    bool? agentApiAllowParallelTools,
    int? agentApiMaxParallel,
    int? agentThinkingMaxChars,
    bool? agentThinkingOnToolSteps,
    double? chatTextScale,
    double? uiScale,
    List<String>? composerQuickActions,
    double? autoCompactThreshold,
    String? themeMode,
    bool? closeToTray,
    bool? compactWindow,
    bool? agentSubagentEnabled,
    String? agentSubagentApiModelId,
    String? agentCompressionApiModelId,
    String? agentPromptTierMode,
    bool? agentCompactEnabled,
    bool? agentSpillEnabled,
    bool? edgeTtsEnabled,
    bool? edgeTtsAutoSpeak,
    String? edgeTtsVoice,
    int? edgeTtsRate,
    int? edgeTtsPitch,
    int? edgeTtsVolume,
    bool? voiceEnabled,
    bool? voiceWakeEnabled,
    bool? voiceWakeAutoSend,
    int? voiceWakeNoInputSec,
    int? voiceWakeMaxInputSec,
    int? voiceVadTailSilenceMs,
    String? voiceTtsEngine,
    bool? voiceAutoSpeak,
    bool? voiceQuickResponse,
    bool? voiceWakeKws,
    double? voiceWakeSensitivity,
    bool? agentTraceExportEnabled,
    bool? webSearchEnabled,
    String? webSearchSearXngBaseUrl,
    String? webSearchSearXngApiKey,
    int? webSearchSearXngMaxResults,
    int? webSearchSearXngTimeoutMs,
    String? webSearchSearXngLanguage,
    String? webSearchSearXngCategories,
    String? webSearchSearXngEngines,
    List<String>? webSearchDirectEngines,
    bool? webSearchDirectEnabled,
    int? webSearchDirectLowRiskPerWindow,
    int? webSearchDirectHighRiskPerWindow,
    bool? agentShellEnabled,
    bool? agentPythonEnabled,
    bool? agentFullFileAccess,
    bool? agentMemoryEnabled,
    // ---- 推理引擎 ----
    bool? autoLoadMmproj,
    bool? showResourceMonitor,
    int? resourceSampleIntervalSec,
    Map<String, List<String>>? agentToolsByModel,
    Map<String, Map<String, dynamic>>? agentByModel,
    List<AgentPersona>? agentPersonas,
    String? activePersonaId,
    // ---- 开发模式（Dev Agent）----
    bool? devModeEnabled,
    bool? adbEnabled,
    bool? imageGenEnabled,
    String? imageGenBaseUrl,
    String? imageGenModel,
    String? imageGenDefaultSize,
    bool? imageGenRewriteEnabled,
    String? imageGenRewriteModelId,
    bool? musicGenEnabled,
    String? musicGenBaseUrl,
    String? musicGenModel,
    int? musicGenDefaultDuration,
    bool? musicGenFormatEnabled,
    bool? workshopVideoEnabled,
    String? workshopVideoBaseUrl,
    String? workshopVideoModel,
    String? workshopVideoApiBaseUrl,
    int? workshopVideoDefaultDuration,
    String? workshopVideoDefaultSize,
    int? workshopDefaultBatch,
    String? promptRewriteSourceMusic,
    String? promptRewriteSourceImage,
    String? promptRewriteSourceVideo,
    String? promptRewriteModelMusic,
    String? promptRewriteModelImage,
    String? promptRewriteModelVideo,
    String? promptClarifyMusic,
    String? promptClarifyImage,
    String? promptClarifyVideo,
    String? localNpuAutoLoad,
    String? imageGenRoute,
    String? musicGenRoute,
    String? videoGenRoute,
    String? imageGenApiBaseUrl,
    String? musicGenApiBaseUrl,
    Map<String, int>? apiGenCounts,
    String? apiGenMonth,
    int? galleryCleanupDays,
    bool? galleryDeleteConfirm,
    bool? galleryReferenceHint,
    int? videoBgmFadeSec,
    Map<String, List<String>>? promptVocabAdditions,
    List<GenerationModelEntry>? generationModelRegistry,
    String? devWorkspaceId,
    List<SshConfig>? sshConfigs,
    List<AdbTarget>? adbTargets,
    String? dangerousCommandPolicy,
    Map<String, bool>? devToolToggles,
    bool clearSshConfig = false,
  }) {
    return InferenceSettings(
      gpuLayers: gpuLayers ?? this.gpuLayers,
      contextSize: contextSize ?? this.contextSize,
      enableThinking: enableThinking ?? this.enableThinking,
      visionEnabledByModel: visionEnabledByModel ?? this.visionEnabledByModel,
      defaultModelId:
          clearDefaultModel ? null : defaultModelId ?? this.defaultModelId,
      apiModels: apiModels ?? this.apiModels,
      localModels: localModels ?? this.localModels,
      enginesDir: clearEnginesDir ? null : enginesDir ?? this.enginesDir,
      engineMirror:
          clearEngineMirror ? null : engineMirror ?? this.engineMirror,
      activeApiModelId: clearActiveApiModel
          ? null
          : activeApiModelId ?? this.activeApiModelId,
      agentEnabled: agentEnabled ?? this.agentEnabled,
      useNewAgentMode: useNewAgentMode ?? this.useNewAgentMode,
      agentModelSource:
          clearAgentModel ? null : agentModelSource ?? this.agentModelSource,
      agentModelId: clearAgentModel ? null : agentModelId ?? this.agentModelId,
      agentNctx: agentNctx ?? this.agentNctx,
      agentMaxRounds: agentMaxRounds ?? this.agentMaxRounds,
      agentMaxSearchesPerTurn:
          agentMaxSearchesPerTurn ?? this.agentMaxSearchesPerTurn,
      agentGoalMaxRounds: agentGoalMaxRounds ?? this.agentGoalMaxRounds,
      mcpServers: mcpServers ?? this.mcpServers,
      pinnedConversationIds:
          pinnedConversationIds ?? this.pinnedConversationIds,
      asrEnhancedMode: asrEnhancedMode ?? this.asrEnhancedMode,
      asrHotwordCategories: asrHotwordCategories ?? this.asrHotwordCategories,
      asrHotwordCustom: asrHotwordCustom ?? this.asrHotwordCustom,
      asrHotwordAdded: asrHotwordAdded ?? this.asrHotwordAdded,
      asrHotwordRemoved: asrHotwordRemoved ?? this.asrHotwordRemoved,
      agentMaxConcurrentTurns:
          agentMaxConcurrentTurns ?? this.agentMaxConcurrentTurns,
      agentApiContextBudget:
          agentApiContextBudget ?? this.agentApiContextBudget,
      agentTokensPerRound: agentTokensPerRound ?? this.agentTokensPerRound,
      agentToolTimeoutMs: agentToolTimeoutMs ?? this.agentToolTimeoutMs,
      agentAllowParallelTools:
          agentAllowParallelTools ?? this.agentAllowParallelTools,
      agentMaxParallel: agentMaxParallel ?? this.agentMaxParallel,
      agentTemperature: agentTemperature ?? this.agentTemperature,
      agentApiMaxRounds: agentApiMaxRounds ?? this.agentApiMaxRounds,
      agentApiTokensPerRound:
          agentApiTokensPerRound ?? this.agentApiTokensPerRound,
      agentApiTemperature: agentApiTemperature ?? this.agentApiTemperature,
      agentApiToolTimeoutMs:
          agentApiToolTimeoutMs ?? this.agentApiToolTimeoutMs,
      agentApiAllowParallelTools:
          agentApiAllowParallelTools ?? this.agentApiAllowParallelTools,
      agentApiMaxParallel: agentApiMaxParallel ?? this.agentApiMaxParallel,
      agentThinkingMaxChars:
          agentThinkingMaxChars ?? this.agentThinkingMaxChars,
      agentThinkingOnToolSteps:
          agentThinkingOnToolSteps ?? this.agentThinkingOnToolSteps,
      chatTextScale: chatTextScale ?? this.chatTextScale,
      uiScale: uiScale ?? this.uiScale,
      composerQuickActions: composerQuickActions ?? this.composerQuickActions,
      autoCompactThreshold: autoCompactThreshold ?? this.autoCompactThreshold,
      themeMode: themeMode ?? this.themeMode,
      closeToTray: closeToTray ?? this.closeToTray,
      compactWindow: compactWindow ?? this.compactWindow,
      agentSubagentEnabled: agentSubagentEnabled ?? this.agentSubagentEnabled,
      agentSubagentApiModelId:
          agentSubagentApiModelId ?? this.agentSubagentApiModelId,
      agentCompressionApiModelId:
          agentCompressionApiModelId ?? this.agentCompressionApiModelId,
      agentPromptTierMode: agentPromptTierMode ?? this.agentPromptTierMode,
      agentCompactEnabled: agentCompactEnabled ?? this.agentCompactEnabled,
      agentSpillEnabled: agentSpillEnabled ?? this.agentSpillEnabled,
      edgeTtsEnabled: edgeTtsEnabled ?? this.edgeTtsEnabled,
      edgeTtsAutoSpeak: edgeTtsAutoSpeak ?? this.edgeTtsAutoSpeak,
      edgeTtsVoice: edgeTtsVoice ?? this.edgeTtsVoice,
      edgeTtsRate: edgeTtsRate ?? this.edgeTtsRate,
      edgeTtsPitch: edgeTtsPitch ?? this.edgeTtsPitch,
      edgeTtsVolume: edgeTtsVolume ?? this.edgeTtsVolume,
      voiceEnabled: voiceEnabled ?? this.voiceEnabled,
      voiceWakeEnabled: voiceWakeEnabled ?? this.voiceWakeEnabled,
      voiceWakeAutoSend: voiceWakeAutoSend ?? this.voiceWakeAutoSend,
      voiceWakeNoInputSec: voiceWakeNoInputSec ?? this.voiceWakeNoInputSec,
      voiceWakeMaxInputSec: voiceWakeMaxInputSec ?? this.voiceWakeMaxInputSec,
      voiceVadTailSilenceMs:
          voiceVadTailSilenceMs ?? this.voiceVadTailSilenceMs,
      voiceTtsEngine: voiceTtsEngine ?? this.voiceTtsEngine,
      voiceAutoSpeak: voiceAutoSpeak ?? this.voiceAutoSpeak,
      voiceQuickResponse: voiceQuickResponse ?? this.voiceQuickResponse,
      voiceWakeKws: voiceWakeKws ?? this.voiceWakeKws,
      voiceWakeSensitivity: voiceWakeSensitivity ?? this.voiceWakeSensitivity,
      agentTraceExportEnabled:
          agentTraceExportEnabled ?? this.agentTraceExportEnabled,
      webSearchEnabled: webSearchEnabled ?? this.webSearchEnabled,
      webSearchSearXngBaseUrl:
          webSearchSearXngBaseUrl ?? this.webSearchSearXngBaseUrl,
      webSearchSearXngApiKey:
          webSearchSearXngApiKey ?? this.webSearchSearXngApiKey,
      webSearchSearXngMaxResults:
          webSearchSearXngMaxResults ?? this.webSearchSearXngMaxResults,
      webSearchSearXngTimeoutMs:
          webSearchSearXngTimeoutMs ?? this.webSearchSearXngTimeoutMs,
      webSearchSearXngLanguage:
          webSearchSearXngLanguage ?? this.webSearchSearXngLanguage,
      webSearchSearXngCategories:
          webSearchSearXngCategories ?? this.webSearchSearXngCategories,
      webSearchSearXngEngines:
          webSearchSearXngEngines ?? this.webSearchSearXngEngines,
      webSearchDirectEngines:
          webSearchDirectEngines ?? this.webSearchDirectEngines,
      webSearchDirectEnabled:
          webSearchDirectEnabled ?? this.webSearchDirectEnabled,
      webSearchDirectLowRiskPerWindow: webSearchDirectLowRiskPerWindow ??
          this.webSearchDirectLowRiskPerWindow,
      webSearchDirectHighRiskPerWindow: webSearchDirectHighRiskPerWindow ??
          this.webSearchDirectHighRiskPerWindow,
      agentShellEnabled: agentShellEnabled ?? this.agentShellEnabled,
      agentPythonEnabled: agentPythonEnabled ?? this.agentPythonEnabled,
      agentFullFileAccess: agentFullFileAccess ?? this.agentFullFileAccess,
      agentMemoryEnabled: agentMemoryEnabled ?? this.agentMemoryEnabled,
      autoLoadMmproj: autoLoadMmproj ?? this.autoLoadMmproj,
      showResourceMonitor: showResourceMonitor ?? this.showResourceMonitor,
      resourceSampleIntervalSec:
          resourceSampleIntervalSec ?? this.resourceSampleIntervalSec,
      agentToolsByModel: agentToolsByModel ?? this.agentToolsByModel,
      agentByModel: agentByModel ?? this.agentByModel,
      agentPersonas: agentPersonas ?? this.agentPersonas,
      activePersonaId: activePersonaId ?? this.activePersonaId,
      devModeEnabled: devModeEnabled ?? this.devModeEnabled,
      adbEnabled: adbEnabled ?? this.adbEnabled,
      imageGenEnabled: imageGenEnabled ?? this.imageGenEnabled,
      imageGenBaseUrl: imageGenBaseUrl ?? this.imageGenBaseUrl,
      imageGenModel: imageGenModel ?? this.imageGenModel,
      imageGenDefaultSize: imageGenDefaultSize ?? this.imageGenDefaultSize,
      imageGenRewriteEnabled:
          imageGenRewriteEnabled ?? this.imageGenRewriteEnabled,
      imageGenRewriteModelId:
          imageGenRewriteModelId ?? this.imageGenRewriteModelId,
      musicGenEnabled: musicGenEnabled ?? this.musicGenEnabled,
      musicGenBaseUrl: musicGenBaseUrl ?? this.musicGenBaseUrl,
      musicGenModel: musicGenModel ?? this.musicGenModel,
      musicGenDefaultDuration:
          musicGenDefaultDuration ?? this.musicGenDefaultDuration,
      musicGenFormatEnabled:
          musicGenFormatEnabled ?? this.musicGenFormatEnabled,
      workshopVideoEnabled:
          workshopVideoEnabled ?? this.workshopVideoEnabled,
      workshopVideoBaseUrl:
          workshopVideoBaseUrl ?? this.workshopVideoBaseUrl,
      workshopVideoModel: workshopVideoModel ?? this.workshopVideoModel,
      workshopVideoApiBaseUrl:
          workshopVideoApiBaseUrl ?? this.workshopVideoApiBaseUrl,
      workshopVideoDefaultDuration: workshopVideoDefaultDuration ??
          this.workshopVideoDefaultDuration,
      workshopVideoDefaultSize:
          workshopVideoDefaultSize ?? this.workshopVideoDefaultSize,
      workshopDefaultBatch:
          workshopDefaultBatch ?? this.workshopDefaultBatch,
      promptRewriteSourceMusic:
          promptRewriteSourceMusic ?? this.promptRewriteSourceMusic,
      promptRewriteSourceImage:
          promptRewriteSourceImage ?? this.promptRewriteSourceImage,
      promptRewriteSourceVideo:
          promptRewriteSourceVideo ?? this.promptRewriteSourceVideo,
      promptRewriteModelMusic:
          promptRewriteModelMusic ?? this.promptRewriteModelMusic,
      promptRewriteModelImage:
          promptRewriteModelImage ?? this.promptRewriteModelImage,
      promptRewriteModelVideo:
          promptRewriteModelVideo ?? this.promptRewriteModelVideo,
      promptClarifyMusic: promptClarifyMusic ?? this.promptClarifyMusic,
      promptClarifyImage: promptClarifyImage ?? this.promptClarifyImage,
      promptClarifyVideo: promptClarifyVideo ?? this.promptClarifyVideo,
      localNpuAutoLoad: localNpuAutoLoad ?? this.localNpuAutoLoad,
      imageGenRoute: imageGenRoute ?? this.imageGenRoute,
      musicGenRoute: musicGenRoute ?? this.musicGenRoute,
      videoGenRoute: videoGenRoute ?? this.videoGenRoute,
      imageGenApiBaseUrl: imageGenApiBaseUrl ?? this.imageGenApiBaseUrl,
      musicGenApiBaseUrl: musicGenApiBaseUrl ?? this.musicGenApiBaseUrl,
      apiGenCounts: apiGenCounts ?? this.apiGenCounts,
      apiGenMonth: apiGenMonth ?? this.apiGenMonth,
      galleryCleanupDays: galleryCleanupDays ?? this.galleryCleanupDays,
      galleryDeleteConfirm:
          galleryDeleteConfirm ?? this.galleryDeleteConfirm,
      galleryReferenceHint:
          galleryReferenceHint ?? this.galleryReferenceHint,
      videoBgmFadeSec: videoBgmFadeSec ?? this.videoBgmFadeSec,
      promptVocabAdditions:
          promptVocabAdditions ?? this.promptVocabAdditions,
      generationModelRegistry:
          generationModelRegistry ?? this.generationModelRegistry,
      adbTargets: adbTargets ?? this.adbTargets,
      devWorkspaceId: devWorkspaceId ?? this.devWorkspaceId,
      sshConfigs: clearSshConfig ? const [] : (sshConfigs ?? this.sshConfigs),
      dangerousCommandPolicy:
          dangerousCommandPolicy ?? this.dangerousCommandPolicy,
      devToolToggles: devToolToggles ?? this.devToolToggles,
    );
  }

  Map<String, dynamic> toJson() => {
        'gpuLayers': gpuLayers,
        'contextSize': contextSize,
        'enableThinking': enableThinking,
        // V2（2026-10-16）：旧键里存的手动 bank 值基于已被证伪的
        // 「slot=54MB×bank」内存口径（当时被告知 64 是上限），全部失真——
        // 换新键一次性失效，让用户在新物理模型下重新覆写。
        'visionEnabledByModel': visionEnabledByModel,
        'defaultModelId': defaultModelId,
        'apiModels': apiModels.map((m) => m.toJson()).toList(),
        'localModels': localModels.map((m) => m.toJson()).toList(),
        'enginesDir': enginesDir,
        'engineMirror': engineMirror,
        'activeApiModelId': activeApiModelId,
        // ---- 智能体（Agent??---
        'agentEnabled': agentEnabled,
        'useNewAgentMode': useNewAgentMode,
        'agentModelSource': agentModelSource,
        'agentModelId': agentModelId,
        'agentNctx': agentNctx,
        'agentMaxRounds': agentMaxRounds,
        'agentMaxSearchesPerTurn': agentMaxSearchesPerTurn,
        'agentGoalMaxRounds': agentGoalMaxRounds,
        'mcpServers': mcpServers.map((s) => s.toJson()).toList(),
        'pinnedConversationIds': pinnedConversationIds,
        'asrEnhancedMode': asrEnhancedMode,
        'asrHotwordCategories': asrHotwordCategories,
        'asrHotwordCustom': asrHotwordCustom,
        'asrHotwordAdded': asrHotwordAdded,
        'asrHotwordRemoved': asrHotwordRemoved,
        'agentMaxConcurrentTurns': agentMaxConcurrentTurns,
        'agentApiContextBudget': agentApiContextBudget,
        'agentTokensPerRound': agentTokensPerRound,
        'agentToolTimeoutMs': agentToolTimeoutMs,
        'agentAllowParallelTools': agentAllowParallelTools,
        'agentMaxParallel': agentMaxParallel,
        'agentTemperature': agentTemperature,
        'agentApiMaxRounds': agentApiMaxRounds,
        'agentApiTokensPerRound': agentApiTokensPerRound,
        'agentApiTemperature': agentApiTemperature,
        'agentApiToolTimeoutMs': agentApiToolTimeoutMs,
        'agentApiAllowParallelTools': agentApiAllowParallelTools,
        'agentApiMaxParallel': agentApiMaxParallel,
        'agentThinkingMaxChars': agentThinkingMaxChars,
        'agentThinkingOnToolSteps': agentThinkingOnToolSteps,
        'chatTextScale': chatTextScale,
        'uiScale': uiScale,
        'composerQuickActions': composerQuickActions,
        'autoCompactThreshold': autoCompactThreshold,
        'themeMode': themeMode,
        'closeToTray': closeToTray,
        'compactWindow': compactWindow,
        'agentSubagentEnabled': agentSubagentEnabled,
        'agentSubagentApiModelId': agentSubagentApiModelId,
        'agentCompressionApiModelId': agentCompressionApiModelId,
        'agentPromptTierMode': agentPromptTierMode,
        'agentCompactEnabled': agentCompactEnabled,
        'agentSpillEnabled': agentSpillEnabled,
        'edgeTtsEnabled': edgeTtsEnabled,
        'edgeTtsAutoSpeak': edgeTtsAutoSpeak,
        'edgeTtsVoice': edgeTtsVoice,
        'edgeTtsRate': edgeTtsRate,
        'edgeTtsPitch': edgeTtsPitch,
        'edgeTtsVolume': edgeTtsVolume,
        'voiceEnabled': voiceEnabled,
        'voiceWakeEnabled': voiceWakeEnabled,
        'voiceWakeAutoSend': voiceWakeAutoSend,
        'voiceWakeNoInputSec': voiceWakeNoInputSec,
        'voiceWakeMaxInputSec': voiceWakeMaxInputSec,
        'voiceVadTailSilenceMs': voiceVadTailSilenceMs,
        'voiceTtsEngine': voiceTtsEngine,
        'voiceAutoSpeak': voiceAutoSpeak,
        'voiceQuickResponse': voiceQuickResponse,
      'voiceWakeKws': voiceWakeKws,
      'voiceWakeSensitivity': voiceWakeSensitivity,
        'agentTraceExportEnabled': agentTraceExportEnabled,
        'webSearchEnabled': webSearchEnabled,
        'webSearchSearXngBaseUrl': webSearchSearXngBaseUrl,
        'webSearchSearXngApiKey': webSearchSearXngApiKey,
        'webSearchSearXngMaxResults': webSearchSearXngMaxResults,
        'webSearchSearXngTimeoutMs': webSearchSearXngTimeoutMs,
        'webSearchSearXngLanguage': webSearchSearXngLanguage,
        'webSearchSearXngCategories': webSearchSearXngCategories,
        'webSearchSearXngEngines': webSearchSearXngEngines,
        'webSearchDirectEngines': webSearchDirectEngines,
        'webSearchDirectEnabled': webSearchDirectEnabled,
        'webSearchDirectLowRiskPerWindow': webSearchDirectLowRiskPerWindow,
        'webSearchDirectHighRiskPerWindow': webSearchDirectHighRiskPerWindow,
        'agentShellEnabled': agentShellEnabled,
        // 修复遗留：python_exec 与完整文件访问开关此前未写入 toJson??
        // 保存后读回会静默丢配置（默认值兜底）??
        'agentPythonEnabled': agentPythonEnabled,
        'agentFullFileAccess': agentFullFileAccess,
        'agentMemoryEnabled': agentMemoryEnabled,
        // ---- 推理引擎 ----
        'autoLoadMmproj': autoLoadMmproj,
        'showResourceMonitor': showResourceMonitor,
        'resourceSampleIntervalSec': resourceSampleIntervalSec,
        'agentToolsByModel': agentToolsByModel,
        'agentByModel': agentByModel,
        'agentPersonas': agentPersonas.map((p) => p.toJson()).toList(),
        'activePersonaId': activePersonaId,
        // ---- 开发模式（Dev Agent）----
        'devModeEnabled': devModeEnabled,
        'adbEnabled': adbEnabled,
        'imageGenEnabled': imageGenEnabled,
        'imageGenBaseUrl': imageGenBaseUrl,
        'imageGenModel': imageGenModel,
        'imageGenDefaultSize': imageGenDefaultSize,
        'imageGenRewriteEnabled': imageGenRewriteEnabled,
        'imageGenRewriteModelId': imageGenRewriteModelId,
        'musicGenEnabled': musicGenEnabled,
        'musicGenBaseUrl': musicGenBaseUrl,
        'musicGenModel': musicGenModel,
        'musicGenDefaultDuration': musicGenDefaultDuration,
        'musicGenFormatEnabled': musicGenFormatEnabled,
        'workshopVideoEnabled': workshopVideoEnabled,
        'workshopVideoBaseUrl': workshopVideoBaseUrl,
        'workshopVideoModel': workshopVideoModel,
        'workshopVideoApiBaseUrl': workshopVideoApiBaseUrl,
        'workshopVideoDefaultDuration': workshopVideoDefaultDuration,
        'workshopVideoDefaultSize': workshopVideoDefaultSize,
        'workshopDefaultBatch': workshopDefaultBatch,
        'promptRewriteSourceMusic': promptRewriteSourceMusic,
        'promptRewriteSourceImage': promptRewriteSourceImage,
        'promptRewriteSourceVideo': promptRewriteSourceVideo,
        'promptRewriteModelMusic': promptRewriteModelMusic,
        'promptRewriteModelImage': promptRewriteModelImage,
        'promptRewriteModelVideo': promptRewriteModelVideo,
        'promptClarifyMusic': promptClarifyMusic,
        'promptClarifyImage': promptClarifyImage,
        'promptClarifyVideo': promptClarifyVideo,
        'localNpuAutoLoad': localNpuAutoLoad,
        'imageGenRoute': imageGenRoute,
        'musicGenRoute': musicGenRoute,
        'videoGenRoute': videoGenRoute,
        'imageGenApiBaseUrl': imageGenApiBaseUrl,
        'musicGenApiBaseUrl': musicGenApiBaseUrl,
        'apiGenCounts': apiGenCounts,
        'apiGenMonth': apiGenMonth,
        'galleryCleanupDays': galleryCleanupDays,
        'galleryDeleteConfirm': galleryDeleteConfirm,
        'galleryReferenceHint': galleryReferenceHint,
        'videoBgmFadeSec': videoBgmFadeSec,
        'promptVocabAdditions': promptVocabAdditions,
        'generationModelRegistry': [
          for (final e in generationModelRegistry) e.toJson(),
        ],
        'adbTargets': [for (final t in adbTargets) t.toJson()],
        'devWorkspaceId': devWorkspaceId,
        'sshConfigs': [for (final c in sshConfigs) c.toJson()],
        'dangerousCommandPolicy': dangerousCommandPolicy,
        'devToolToggles': devToolToggles,
      };

  factory InferenceSettings.fromJson(Map<String, dynamic> json) {
    return InferenceSettings(
      // 缺省/旧文件未存该字段时默认开??GPU：auto 后端会在??GPU 时自??
      // 回落 CPU，V0.1.5 已验??Adreno 825 OpenCL/Vulkan 均正常??
      gpuLayers: (json['gpuLayers'] as num?)?.toInt() ?? 100,
      // 全局 ctx 单口子（2026-11-06）：老文件里的历史档（1024/65536…）
      // 一律吸回 4096..16384 的 512 网格。
      contextSize: snapContextSize(
          (json['contextSize'] as num?)?.toInt() ?? kContextSizeDefault),
      enableThinking: json['enableThinking'] as bool? ?? false,
      // （v0.0.3 Phase 4：MTP/dspark/MoE bank/oomGuard/GPU 后端等手机端引擎
      // 配置的 JSON key 在此**静默忽略**——老 settings 文件照读不炸，字段已删。）
      visionEnabledByModel: _parseBoolMap(json['visionEnabledByModel']),
      defaultModelId: json['defaultModelId'] as String?,
      // 旧配置缺这两个字段时默认空列??+ 停用，向后兼容??
      apiModels: _parseApiModels(json['apiModels']),
      localModels: _parseLocalModels(json['localModels']),
      enginesDir: json['enginesDir'] is String &&
              (json['enginesDir'] as String).trim().isNotEmpty
          ? (json['enginesDir'] as String).trim()
          : null,
      engineMirror: json['engineMirror'] is String &&
              (json['engineMirror'] as String).trim().isNotEmpty
          ? (json['engineMirror'] as String).trim()
          : null,
      activeApiModelId: json['activeApiModelId'] as String?,
      // 智能体（Agent）：旧配置缺字段时用默认值，向后兼容??
      agentEnabled: json['agentEnabled'] as bool? ?? true,
      // 旧配置无此字段时默认开启新智能体模式（向后兼容）??
      useNewAgentMode: json['useNewAgentMode'] as bool? ?? true,
      agentModelSource: json['agentModelSource'] as String?,
      agentModelId: json['agentModelId'] as String?,
      agentNctx: (json['agentNctx'] as num?)?.toInt() ?? 8192,
      agentMaxRounds: _migrateOldDefault(
          (json['agentMaxRounds'] as num?)?.toInt(),
          oldDefault: 5,
          newDefault: 12),
      agentMaxSearchesPerTurn:
          (json['agentMaxSearchesPerTurn'] as num?)?.toInt() ?? 5,
      agentGoalMaxRounds: (json['agentGoalMaxRounds'] as num?)?.toInt() ?? 8,
      mcpServers: (json['mcpServers'] as List<dynamic>?)
              ?.map((e) =>
                  McpServerConfig.fromJson((e as Map).cast<String, dynamic>()))
              .where((c) => c.id.isNotEmpty && c.url.isNotEmpty)
              .toList() ??
          const [],
      pinnedConversationIds: (json['pinnedConversationIds'] as List<dynamic>?)
              ?.map((e) => '$e')
              .toList() ??
          const [],
      asrEnhancedMode: json['asrEnhancedMode'] as bool? ?? false,
      asrHotwordCategories: (json['asrHotwordCategories'] as List<dynamic>?)
              ?.map((e) => '$e')
              .toList() ??
          const [],
      asrHotwordCustom: json['asrHotwordCustom'] as String? ?? '',
      asrHotwordAdded: _parseStringListMap(json['asrHotwordAdded']),
      asrHotwordRemoved: _parseStringListMap(json['asrHotwordRemoved']),
      agentMaxConcurrentTurns:
          ((json['agentMaxConcurrentTurns'] as num?)?.toInt() ?? 1).clamp(1, 4),
      agentApiContextBudget:
          ((json['agentApiContextBudget'] as num?)?.toInt() ?? 32768)
              .clamp(4096, 200000),
      agentTokensPerRound: _migrateOldDefault(
          (json['agentTokensPerRound'] as num?)?.toInt(),
          oldDefault: 512,
          newDefault: 1024),
      agentToolTimeoutMs:
          (json['agentToolTimeoutMs'] as num?)?.toInt() ?? 15000,
      agentAllowParallelTools:
          json['agentAllowParallelTools'] as bool? ?? false,
      agentMaxParallel: json['agentMaxParallel'] as int? ?? 4,
      agentTemperature: (json['agentTemperature'] as num?)?.toDouble() ?? 0.7,
      agentApiMaxRounds: (json['agentApiMaxRounds'] as num?)?.toInt() ?? 16,
      agentApiTokensPerRound:
          (json['agentApiTokensPerRound'] as num?)?.toInt() ?? 8192,
      agentApiTemperature:
          (json['agentApiTemperature'] as num?)?.toDouble() ?? 0.7,
      agentApiToolTimeoutMs:
          (json['agentApiToolTimeoutMs'] as num?)?.toInt() ?? 30000,
      agentApiAllowParallelTools:
          json['agentApiAllowParallelTools'] as bool? ?? true,
      agentApiMaxParallel: (json['agentApiMaxParallel'] as num?)?.toInt() ?? 4,
      agentThinkingMaxChars:
          (json['agentThinkingMaxChars'] as num?)?.toInt() ?? 6000,
      agentThinkingOnToolSteps:
          json['agentThinkingOnToolSteps'] as bool? ?? false,
      chatTextScale:
          ((json['chatTextScale'] as num?)?.toDouble() ?? 1.0).clamp(0.7, 1.3),
      uiScale: ((json['uiScale'] as num?)?.toDouble() ?? 1.0).clamp(0.85, 1.30),
      composerQuickActions: (() {
        const known = {
          'agent', 'model', 'persona', 'plan', 'skills', 'plugins',
        };
        final raw = json['composerQuickActions'];
        final list = raw is List ? raw.whereType<String>() : const <String>[];
        return list.where(known.contains).toSet().toList();
      })(),
      autoCompactThreshold:
          ((json['autoCompactThreshold'] as num?)?.toDouble() ?? 0.8)
              .clamp(0.5, 0.95),
      themeMode: () {
        const known = {'system', 'light', 'dark'};
        final raw = json['themeMode'];
        return raw is String && known.contains(raw) ? raw : 'system';
      }(),
      closeToTray: json['closeToTray'] as bool? ?? true,
      compactWindow: json['compactWindow'] as bool? ?? false,
      agentSubagentEnabled: json['agentSubagentEnabled'] as bool? ?? true,
      agentSubagentApiModelId: json['agentSubagentApiModelId'] as String? ?? '',
      agentCompressionApiModelId:
          json['agentCompressionApiModelId'] as String? ?? '',
      agentPromptTierMode: const ['auto', 'compact', 'full']
              .contains(json['agentPromptTierMode'])
          ? json['agentPromptTierMode'] as String
          : 'auto',
      agentCompactEnabled: json['agentCompactEnabled'] as bool? ?? true,
      agentSpillEnabled: json['agentSpillEnabled'] as bool? ?? true,
      edgeTtsEnabled: json['edgeTtsEnabled'] as bool? ?? false,
      edgeTtsAutoSpeak: json['edgeTtsAutoSpeak'] as bool? ?? false,
      edgeTtsVoice: json['edgeTtsVoice'] as String? ?? 'zh-CN-XiaoxiaoNeural',
      edgeTtsRate: ((json['edgeTtsRate'] as num?) ?? 0).clamp(-50, 100).toInt(),
      edgeTtsPitch:
          ((json['edgeTtsPitch'] as num?) ?? 0).clamp(-50, 50).toInt(),
      edgeTtsVolume:
          ((json['edgeTtsVolume'] as num?) ?? 0).clamp(-50, 50).toInt(),
      voiceEnabled: json['voiceEnabled'] as bool? ?? false,
      voiceWakeEnabled: json['voiceWakeEnabled'] as bool? ?? false,
      voiceWakeAutoSend: json['voiceWakeAutoSend'] as bool? ?? true,
      voiceWakeNoInputSec:
          ((json['voiceWakeNoInputSec'] as num?) ?? 10).clamp(3, 30).toInt(),
      voiceWakeMaxInputSec:
          ((json['voiceWakeMaxInputSec'] as num?) ?? 60).clamp(5, 600).toInt(),
      voiceVadTailSilenceMs: ((json['voiceVadTailSilenceMs'] as num?) ?? 800)
          .clamp(600, 1200)
          .toInt(),
      voiceTtsEngine:
          (json['voiceTtsEngine'] as String?) == 'edge' ? 'edge' : 'offline',
      // 旧「自动朗读」语义迁移（专项 §5.2）：新键缺失时承接旧 edgeTtsAutoSpeak。
      voiceAutoSpeak: json['voiceAutoSpeak'] as bool? ??
          (json['edgeTtsAutoSpeak'] as bool? ?? false),
      voiceQuickResponse: json['voiceQuickResponse'] as bool? ?? true,
      voiceWakeKws: json['voiceWakeKws'] as bool? ?? false,
      voiceWakeSensitivity:
          (json['voiceWakeSensitivity'] as num?)?.toDouble() ?? 0.75,
      agentTraceExportEnabled:
          json['agentTraceExportEnabled'] as bool? ?? false,
      webSearchEnabled: json['webSearchEnabled'] as bool? ?? true,
      // 联网搜索 SearXNG 配置：旧配置缺字段时用默认值（向后兼容）??
      // 空地址 = 未配置，此时联网搜索工具会给??请先在设置里填地址"的诊断??
      webSearchSearXngBaseUrl:
          json['webSearchSearXngBaseUrl'] as String? ?? kDefaultSearXngBaseUrl,
      webSearchSearXngApiKey: json['webSearchSearXngApiKey'] as String?,
      webSearchSearXngMaxResults:
          (json['webSearchSearXngMaxResults'] as num?)?.toInt() ?? 8,
      webSearchSearXngTimeoutMs:
          (json['webSearchSearXngTimeoutMs'] as num?)?.toInt() ??
              kDefaultSearXngTimeoutMs,
      webSearchSearXngLanguage: json['webSearchSearXngLanguage'] as String?,
      webSearchSearXngCategories: json['webSearchSearXngCategories'] as String?,
      webSearchSearXngEngines:
          json['webSearchSearXngEngines'] as String? ?? kDefaultSearXngEngines,
      webSearchDirectEngines:
          _parseDirectEngines(json['webSearchDirectEngines']),
      webSearchDirectEnabled: json['webSearchDirectEnabled'] as bool? ?? true,
      webSearchDirectLowRiskPerWindow:
          _clampInt(json['webSearchDirectLowRiskPerWindow'], 1, 20, 10),
      webSearchDirectHighRiskPerWindow:
          _clampInt(json['webSearchDirectHighRiskPerWindow'], 1, 6, 4),
      agentShellEnabled: json['agentShellEnabled'] as bool? ?? true,
      agentPythonEnabled: json['agentPythonEnabled'] as bool? ?? true,
      agentFullFileAccess: json['agentFullFileAccess'] as bool? ?? false,
      // 记忆默认开；曾显式存过 false 的用户保持 false（fromJson 只兜缺字段）。
      agentMemoryEnabled: json['agentMemoryEnabled'] as bool? ?? true,
      // 推理引擎扩展：旧配置缺字段时用默认值（投影器默认加载、监控默认开启）??
      autoLoadMmproj: json['autoLoadMmproj'] as bool? ?? true,
      showResourceMonitor: json['showResourceMonitor'] as bool? ?? true,
      resourceSampleIntervalSec:
          (json['resourceSampleIntervalSec'] as num?)?.toInt() ?? 1,
      agentToolsByModel: _parseAgentTools(json['agentToolsByModel']),
      agentByModel: _parseAgentByModel(json['agentByModel']),
      agentPersonas: _parsePersonas(json['agentPersonas']),
      activePersonaId: json['activePersonaId'] as String? ?? kStandardPersonaId,
      // ---- 开发模式（Dev Agent）：旧配置缺字段时默认关闭（向后兼容）----
      devModeEnabled: json['devModeEnabled'] as bool? ?? false,
      adbEnabled: json['adbEnabled'] as bool? ?? false,
      imageGenEnabled: json['imageGenEnabled'] as bool? ?? false,
      imageGenBaseUrl: json['imageGenBaseUrl'] as String? ?? '',
      imageGenModel: json['imageGenModel'] as String? ?? kImageGenDefaultModel,
      imageGenDefaultSize:
          json['imageGenDefaultSize'] as String? ?? '1024x1024',
      imageGenRewriteEnabled: json['imageGenRewriteEnabled'] as bool? ?? true,
      imageGenRewriteModelId: json['imageGenRewriteModelId'] as String? ?? '',
      musicGenEnabled: json['musicGenEnabled'] as bool? ?? false,
      musicGenBaseUrl: json['musicGenBaseUrl'] as String? ?? '',
      musicGenModel: json['musicGenModel'] as String? ?? kMusicGenDefaultModel,
      musicGenDefaultDuration:
          json['musicGenDefaultDuration'] as int? ?? 120,
      musicGenFormatEnabled: json['musicGenFormatEnabled'] as bool? ?? true,
      workshopVideoEnabled: json['workshopVideoEnabled'] as bool? ?? false,
      workshopVideoBaseUrl: json['workshopVideoBaseUrl'] as String? ?? '',
      workshopVideoModel:
          json['workshopVideoModel'] as String? ?? kVideoGenDefaultModel,
      workshopVideoApiBaseUrl:
          json['workshopVideoApiBaseUrl'] as String? ?? '',
      workshopVideoDefaultDuration:
          json['workshopVideoDefaultDuration'] as int? ?? 5,
      workshopVideoDefaultSize:
          json['workshopVideoDefaultSize'] as String? ?? '832x480',
      workshopDefaultBatch: json['workshopDefaultBatch'] as int? ?? 1,
      promptRewriteSourceMusic:
          json['promptRewriteSourceMusic'] as String? ?? 'auto',
      promptRewriteSourceImage:
          json['promptRewriteSourceImage'] as String? ?? 'auto',
      promptRewriteSourceVideo:
          json['promptRewriteSourceVideo'] as String? ?? 'auto',
      promptRewriteModelMusic:
          json['promptRewriteModelMusic'] as String? ?? '',
      promptRewriteModelImage:
          json['promptRewriteModelImage'] as String? ?? '',
      promptRewriteModelVideo:
          json['promptRewriteModelVideo'] as String? ?? '',
      promptClarifyMusic: json['promptClarifyMusic'] as String? ?? 'auto',
      promptClarifyImage: json['promptClarifyImage'] as String? ?? 'auto',
      promptClarifyVideo: json['promptClarifyVideo'] as String? ?? 'auto',
      localNpuAutoLoad: json['localNpuAutoLoad'] as String? ?? 'ask',
      imageGenRoute: json['imageGenRoute'] as String? ?? 'auto',
      musicGenRoute: json['musicGenRoute'] as String? ?? 'auto',
      videoGenRoute: json['videoGenRoute'] as String? ?? 'auto',
      imageGenApiBaseUrl: json['imageGenApiBaseUrl'] as String? ?? '',
      musicGenApiBaseUrl: json['musicGenApiBaseUrl'] as String? ?? '',
      apiGenCounts: (json['apiGenCounts'] as Map<String, dynamic>?)
              ?.map((k, v) => MapEntry(k, (v as num?)?.toInt() ?? 0)) ??
          const {},
      apiGenMonth: json['apiGenMonth'] as String? ?? '',
      galleryCleanupDays:
          _clampInt(json['galleryCleanupDays'], 7, 3650, 90),
      galleryDeleteConfirm: json['galleryDeleteConfirm'] as bool? ?? true,
      galleryReferenceHint: json['galleryReferenceHint'] as bool? ?? true,
      videoBgmFadeSec: _clampInt(json['videoBgmFadeSec'], 0, 10, 2),
      promptVocabAdditions:
          (json['promptVocabAdditions'] as Map<String, dynamic>?)
                  ?.map((k, v) => MapEntry(
                      k,
                      v is List
                          ? v.map((e) => e.toString()).toList()
                          : const <String>[])) ??
              const {},
      generationModelRegistry:
          _parseGenerationRegistry(json['generationModelRegistry']),
      adbTargets: parseAdbTargets(json['adbTargets']),
      devWorkspaceId: json['devWorkspaceId'] as String? ?? 'default',
      // 新版列表优先；旧版单配置自动迁移为列表首项。
      sshConfigs: _parseSshConfigs(json['sshConfigs'], json['sshConfig']),
      dangerousCommandPolicy:
          json['dangerousCommandPolicy'] as String? ?? 'deny',
      devToolToggles: (json['devToolToggles'] as Map<String, dynamic>?)
              ?.map((k, v) => MapEntry(k, v as bool? ?? true)) ??
          const {},
    );
  }

  /// 解析 SSH 配置列表；缺列表时回退旧版单配置（迁移为列表首项）。
  ///
  /// 旧配置（无 `id` 字段）迁移后 id 为空 → 编辑/删除会失效（空 id 删除被
  /// 忽略、upsert 变追加），此处一次性补稳定 id（补完即持久化，下次幂等）。
  static List<SshConfig> _parseSshConfigs(Object? raw, Object? legacy) {
    List<SshConfig>? parsed;
    if (raw is List) {
      parsed = <SshConfig>[];
      for (final e in raw) {
        if (e is Map<String, dynamic>) {
          final c = SshConfig.fromJson(e);
          if (c != null) parsed.add(c);
        } else if (e is Map) {
          final c = SshConfig.fromJson(Map<String, dynamic>.from(e));
          if (c != null) parsed.add(c);
        }
      }
    } else if (legacy is Map<String, dynamic>) {
      final c = SshConfig.fromJson(legacy);
      if (c != null) parsed = [c];
    } else if (legacy is Map) {
      final c = SshConfig.fromJson(Map<String, dynamic>.from(legacy));
      if (c != null) parsed = [c];
    } else {
      return const [];
    }
    // 空 id → 分配稳定 id（时间戳 + 序号），幂等：补完持久化后不再补。
    final list = parsed ?? const <SshConfig>[];
    for (var i = 0; i < list.length; i++) {
      final c = list[i];
      if (c.id.trim().isEmpty) {
        list[i] = c.copyWith(
          id: 'ssh_legacy_${DateTime.now().millisecondsSinceEpoch}_$i',
          name: c.name.trim().isEmpty ? '${c.host}:${c.port}' : c.name,
        );
      }
    }
    return list;
  }

  /// 解析自定义人格列表；格式非法时返回空列表（不崩，回落标准人格）。
  static List<AgentPersona> _parsePersonas(Object? raw) {
    if (raw is! List) return const [];
    final list = <AgentPersona>[];
    for (final e in raw) {
      if (e is Map<String, dynamic>) {
        final persona = AgentPersona.fromJson(e);
        if (persona.id.isNotEmpty && persona.name.isNotEmpty) {
          list.add(persona);
        }
      } else if (e is Map) {
        final persona = AgentPersona.fromJson(Map<String, dynamic>.from(e));
        if (persona.id.isNotEmpty && persona.name.isNotEmpty) {
          list.add(persona);
        }
      }
    }
    return list;
  }

  /// 解析按模型工具清单：`{modelId: [toolName]}`。格式非法时返回??map（不崩）??
  static Map<String, List<String>> _parseAgentTools(Object? raw) {
    if (raw is! Map) return const {};
    final result = <String, List<String>>{};
    raw.forEach((k, v) {
      if (v is List) {
        result[k.toString()] =
            v.map((e) => e.toString()).where((s) => s.isNotEmpty).toList();
      }
    });
    return result;
  }

  /// 解析按模??agent 配置：`{modelId: {maxRounds, tokensPerRound, nctx}}`??
  /// 格式非法时返回空 map（不崩）??
  static Map<String, Map<String, dynamic>> _parseAgentByModel(Object? raw) {
    if (raw is! Map) return const {};
    final result = <String, Map<String, dynamic>>{};
    raw.forEach((k, v) {
      if (v is Map) {
        result[k.toString()] = Map<String, dynamic>.from(v);
      }
    });
    return result;
  }

  /// 解析 API 模型列表；缺字段/格式非法时返回空列表（不崩）??
  /// 解析生成模型候选注册表（方案 v2.1 §3.2 去写死）；键缺失（老 settings）
  /// = 出厂模板，显式空列表 = 用户清空（尊重之）。坏条目静默丢弃。
  static List<GenerationModelEntry> _parseGenerationRegistry(Object? raw) {
    if (raw is! List) return kDefaultModelRegistry;
    final list = <GenerationModelEntry>[];
    for (final e in raw) {
      final entry = GenerationModelEntry.fromJson(e);
      if (entry != null) list.add(entry);
    }
    return list;
  }

  static List<ApiModelConfig> _parseApiModels(Object? raw) {
    if (raw is! List) return const [];
    final list = <ApiModelConfig>[];
    for (final e in raw) {
      if (e is Map<String, dynamic>) {
        list.add(ApiModelConfig.fromJson(e));
      } else if (e is Map) {
        list.add(ApiModelConfig.fromJson(Map<String, dynamic>.from(e)));
      }
    }
    return list;
  }

  /// 解析本地模型列表（v0.0.3）；坏条目（缺 id/modelPath/类型不对）静默
  /// 丢弃，老 settings JSON 缺 `localModels` 键时得到空列表。
  static List<LocalModelConfig> _parseLocalModels(Object? raw) {
    if (raw is! List) return const [];
    final list = <LocalModelConfig>[];
    for (final e in raw) {
      final map = e is Map<String, dynamic>
          ? e
          : (e is Map ? Map<String, dynamic>.from(e) : null);
      if (map == null) continue;
      final cfg = LocalModelConfig.fromJson(map);
      if (cfg != null) list.add(cfg);
    }
    return list;
  }

  /// 旧默认值一次性迁移：存量设置里等于旧默认的值抬到新默认（幂等）。
  ///
  /// 用户显式设置过的非默认值不动；旧默认值与"从未改过"不可区分，
  /// 一并抬升（2026-09-28 智能体预算调大：maxRounds 5→12、tokens 512→1024）。
  static int _migrateOldDefault(int? stored,
      {required int oldDefault, required int newDefault}) {
    if (stored == null) return newDefault;
    return stored == oldDefault ? newDefault : stored;
  }

  /// 解析按模型 bool map（如 visionEnabledByModel）；格式非法时返回空 map。
  static Map<String, bool> _parseBoolMap(Object? raw) {
    if (raw is! Map) return const {};
    return raw.map((k, v) => MapEntry(k.toString(), v as bool? ?? false));
  }

  /// Map<String, List<String>> 容错解析（热词差量覆盖等字段共用）。
  static Map<String, List<String>> _parseStringListMap(Object? raw) {
    if (raw is! Map) return const {};
    final out = <String, List<String>>{};
    raw.forEach((k, v) {
      out['$k'] = v is List<dynamic> ? v.map((e) => '$e').toList() : <String>[];
    });
    return out;
  }
}

/// 智能体双场景档生效参数视图（[InferenceSettings.agentProfileFor] 返回）。
///
/// 把 local 平铺键与 API 专键归一成同一口径，供 AgentConfig 构建消费。
class AgentProfile {
  final int maxRounds;
  final int tokensPerRound;
  final double temperature;
  final int toolTimeoutMs;
  final bool allowParallelTools;
  final int maxParallel;

  const AgentProfile({
    required this.maxRounds,
    required this.tokensPerRound,
    required this.temperature,
    required this.toolTimeoutMs,
    required this.allowParallelTools,
    required this.maxParallel,
  });
}

/// 基于本地 JSON 文件的轻量设置持久化（不引入额外依赖，复??path_provider）??
///
/// 文件位于应用文档目录下的 `inference_settings.json`??
class SettingsService {
  static const _fileName = 'inference_settings.json';

  Future<String> _resolvePath() async {
    final dir = await getApplicationDocumentsDirectory();
    return p.join(dir.path, _fileName);
  }

  /// 读取设置；文件不存在或损坏时返回默认值??
  Future<InferenceSettings> load() async {
    try {
      final path = await _resolvePath();
      final file = File(path);
      if (!await file.exists()) return const InferenceSettings();
      final content = await file.readAsString();
      if (content.trim().isEmpty) return const InferenceSettings();
      final json = jsonDecode(content) as Map<String, dynamic>;
      return InferenceSettings.fromJson(json);
    } catch (e) {
      // 任何解析错误都回落到默认值，避免影响主流程??
      return const InferenceSettings();
    }
  }

  /// 写入设置。失败时抛出异常由调用方处理??
  ///
  /// 原子写入：先??`.tmp` ??rename。此前直??writeAsString，崩??断电??
  /// 可能留下半截 JSON——load 全部回落默认值，用户配置静默丢失。rename ??
  /// 同目录上是原子操作，损坏面收敛为「完整旧文件或完整新文件」??
  Future<void> save(InferenceSettings settings) async {
    final path = await _resolvePath();
    final tmp = File('$path.tmp');
    await tmp.writeAsString(jsonEncode(settings.toJson()));
    await tmp.rename(path);
  }
}

/// 解析直连引擎开关列表：丢弃未知 id；缺失 = 默认全启用；空列表 = 用户全关。
List<String> _parseDirectEngines(dynamic raw) {
  if (raw == null) return List<String>.of(kDefaultDirectEngines);
  if (raw is! List) return List<String>.of(kDefaultDirectEngines);
  return raw.whereType<String>().where(kDirectEngineIds.contains).toList();
}

/// JSON 数值夹紧（缺省/越界回默认）。
int _clampInt(dynamic raw, int min, int max, int fallback) {
  final v = raw is int ? raw : int.tryParse('$raw');
  if (v == null) return fallback;
  return v < min ? min : (v > max ? max : v);
}
