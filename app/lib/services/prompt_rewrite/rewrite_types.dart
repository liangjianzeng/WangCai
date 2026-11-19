/// 统一扩写框架的类型层（方案 docs/prompt-expansion-plan.md v2.1 §3.1/§4）。
///
/// 四源：serverNative（:8900 /format_input 5Hz LM）→ loadedLlm（:8899 TE
/// chat / 本地引擎已加载模型）→ localNpu（本地引擎 NPU 档，未加载页签内
/// 一键加载；无能力整档隐藏）→ api（OpenAI 兼容网关）。**优先级 = 默认链，
/// 页签内可钉**；钉选不可用只提示不自动降级，auto 实际用源如实标注。
///
/// 纪律：任何环节失败折叠为「原文直通」（failed=true + 原因，永不抛、
/// 永不阻塞——compaction/ImagePromptRewriter 同源纪律）。
library;

import '../music_gen_service.dart';
import '../../models/api_model.dart';

enum RewriteSourceKind {
  /// 服务端原生扩写（音乐 :8900 /format_input，5Hz LM 原生口径）。
  serverNative,

  /// 已加载 LLM 复用（:8899 壳 TE chat；或本地引擎当前已加载模型）。
  loadedLlm,

  /// 本地 NPU 引擎（InferenceBackend；未加载 → 页签内一键加载）。
  localNpu,

  /// API 模型（OpenAiService.chatCompletionOnce 非流单发）。
  api,

  /// 自动链（默认）：按模态默认序逐源尝试，首个成功即返回。
  auto,
}

RewriteSourceKind rewriteSourceKindOf(String s) {
  switch (s) {
    case 'serverNative':
      return RewriteSourceKind.serverNative;
    case 'loadedLlm':
      return RewriteSourceKind.loadedLlm;
    case 'localNpu':
      return RewriteSourceKind.localNpu;
    case 'api':
      return RewriteSourceKind.api;
    default:
      return RewriteSourceKind.auto;
  }
}

String rewriteSourceLabel(RewriteSourceKind k) {
  switch (k) {
    case RewriteSourceKind.serverNative:
      return '服务端原生';
    case RewriteSourceKind.loadedLlm:
      return '已加载 LLM';
    case RewriteSourceKind.localNpu:
      return '本地 NPU';
    case RewriteSourceKind.api:
      return 'API 模型';
    case RewriteSourceKind.auto:
      return '自动';
  }
}

/// 一次扩写的输入：通道化（音乐 caption/lyrics、图像 description/negative、
/// 视频 scene/motion/camera）+ 参数（duration/language/i2v…）。
/// [channels] 里非空的通道 = 用户给过的，**逐字保留**（preserve 纪律）。
class RewriteChannelRequest {
  /// music | image | video（GenModality.name）
  final String modality;
  final Map<String, String> channels;
  final Map<String, dynamic> params;

  const RewriteChannelRequest({
    required this.modality,
    required this.channels,
    this.params = const {},
  });

  String channel(String name) => channels[name]?.trim() ?? '';

  /// 用户是否给过该通道（preserve 判定基准）。
  bool provided(String name) => channel(name).isNotEmpty;
}

/// 扩写产出：通道稿 + 元数据（音乐 bpm/key/拍号/时长/语言）+ 用源留痕。
class RewriteOutcome {
  final Map<String, String> channels;
  final Map<String, dynamic> meta;

  /// 实际用源（serverNative/loadedLlm/localNpu/api；直通 = ''）。
  final String source;
  final bool failed;
  final String failReason;

  /// 服务端原生产出的歌词密度等是否可信（serverNative 成功 = true；
  /// app 侧 LLM 代写歌词走机器密度校验）。
  final bool native;

  const RewriteOutcome({
    required this.channels,
    this.meta = const {},
    this.source = '',
    this.failed = false,
    this.failReason = '',
    this.native = false,
  });

  String channel(String name) => channels[name]?.trim() ?? '';

  /// 原文直通稿（失败/未扩写时的兜底产出——调用方可照常执行）。
  factory RewriteOutcome.passthrough(RewriteChannelRequest req,
      {String failReason = ''}) {
    return RewriteOutcome(
      channels: Map<String, String>.from(req.channels),
      failed: failReason.isNotEmpty,
      failReason: failReason,
    );
  }
}

/// 扩写策略快照（由 provider 层从 InferenceSettings + 密钥组装——本框架
/// 不直接依赖 settings，保持可测）。
class RewritePolicy {
  /// 钉选源（auto = 默认链）。
  final RewriteSourceKind pinned;

  /// 钉选/链上 api 源用的 apiModels 档 id（空 = activeApiModelId）。
  final String apiModelId;

  /// api 源可用档（provider 解析好传入；null = api 源不可用）。
  final ApiModelConfig? apiModel;

  /// loadedLlm：:8899 TE chat 可用档（provider 组装 baseUrl+网关 key；
  /// null = TE chat 不可用，loadedLlm 退本地引擎已加载模型）。
  final ApiModelConfig? teChatModel;

  /// serverNative（音乐）可用：health llm_initialized。
  final bool serverNativeReady;

  /// 本地引擎已加载模型（loadedLlm 兜底 / localNpu 判据）。
  final bool localEngineReady;

  /// 本机具备 NPU 扩展能力（无能力 → localNpu 整档隐藏）。
  final bool localNpuCapable;

  /// 音乐 serverNative 调用需要的配置快照。
  final MusicGenConfig? musicConfig;

  const RewritePolicy({
    this.pinned = RewriteSourceKind.auto,
    this.apiModelId = '',
    this.apiModel,
    this.teChatModel,
    this.serverNativeReady = false,
    this.localEngineReady = false,
    this.localNpuCapable = false,
    this.musicConfig,
  });
}

/// 源调用依赖注入（测试以 fake 替换；生产由 provider 组装真实现）。
class RewriteDeps {
  /// 音乐 serverNative：:8900 /format_input（失败返回 null，不抛）。
  final Future<MusicGenFormat?> Function(
      MusicGenConfig config, String prompt, String? lyrics, int? durationSec)?
      musicFormat;

  /// OpenAI 兼容非流单发（loadedLlm :8899 / api；失败抛/返回空由实现归一）。
  final Future<String?> Function(
      ApiModelConfig config, List<Map<String, dynamic>> messages)? openAiChat;

  /// 本地引擎单发补全（loadedLlm 兜底 / localNpu；未加载返回 null）。
  final Future<String?> Function(String prompt)? localComplete;

  const RewriteDeps({
    this.musicFormat,
    this.openAiChat,
    this.localComplete,
  });
}
