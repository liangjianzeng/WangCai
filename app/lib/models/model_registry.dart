/// 生成模型候选注册表（方案 docs/prompt-expansion-plan.md v2.1 §3.2）。
///
/// 纪律：**模型不写死**。app 不再持有生成模型名分支——三模态模型以各壳
/// `GET /v1/models` 实列为准；本注册表只是「出厂预置模板 + 用户自选候选」
/// 的展示层数据（settings JSON 持久化，密钥不进这里）。每「模态 × 来源」
/// = 1 默认 + 2 备选，rank 0/1/2；候选只影响下拉默认序，不限制输入。
library;

enum GenModality { music, image, video }

GenModality? genModalityOf(String s) {
  switch (s) {
    case 'music':
      return GenModality.music;
    case 'image':
      return GenModality.image;
    case 'video':
      return GenModality.video;
    default:
      return null;
  }
}

String genModalityKey(GenModality m) => m.name;

/// 生成模型候选条目（settings JSON 持久化，key 不在此——只进 SecureApiKeyStore）。
class GenerationModelEntry {
  /// music | image | video
  final String modality;

  /// localShell（本地壳直连）| api（API 网关直驱）
  final String source;

  /// 壳 /v1/models 注册名 或 网关模型名（api 档建议 `api:` 前缀，与视频
  /// 既有 isApiMode 口径兼容）。
  final String modelId;

  /// 展示名（下拉文案）。
  final String label;

  /// 能力标注：{durationMax, i2v, bgm, t2v, size, apiOnly…}——UI 徽标 +
  /// RouteDecider 档位级路由（apiOnly=本地做不了的档位恒走 API，§11.1）。
  final Map<String, dynamic> caps;

  /// 0=默认 / 1=备选1 / 2=备选2。
  final int rank;

  /// 文案级计费提示（仅 api 档有意义，如「≈¥0.2/图」「按秒计费」）。
  final String costHint;

  const GenerationModelEntry({
    required this.modality,
    required this.source,
    required this.modelId,
    required this.label,
    this.caps = const {},
    this.rank = 0,
    this.costHint = '',
  });

  bool get isApi => source == 'api' || modelId.trim().startsWith('api:');
  bool get apiOnly => caps['apiOnly'] == true;

  GenerationModelEntry copyWith({
    String? modality,
    String? source,
    String? modelId,
    String? label,
    Map<String, dynamic>? caps,
    int? rank,
    String? costHint,
  }) {
    return GenerationModelEntry(
      modality: modality ?? this.modality,
      source: source ?? this.source,
      modelId: modelId ?? this.modelId,
      label: label ?? this.label,
      caps: caps ?? this.caps,
      rank: rank ?? this.rank,
      costHint: costHint ?? this.costHint,
    );
  }

  Map<String, dynamic> toJson() => {
        'modality': modality,
        'source': source,
        'modelId': modelId,
        'label': label,
        'caps': caps,
        'rank': rank,
        if (costHint.isNotEmpty) 'costHint': costHint,
      };

  static GenerationModelEntry? fromJson(dynamic j) {
    if (j is! Map) return null;
    final modality = j['modality']?.toString() ?? '';
    final modelId = j['modelId']?.toString() ?? '';
    if (genModalityOf(modality) == null || modelId.isEmpty) return null;
    return GenerationModelEntry(
      modality: modality,
      source: j['source']?.toString() == 'api' ? 'api' : 'localShell',
      modelId: modelId,
      label: j['label']?.toString().isNotEmpty == true
          ? j['label'].toString()
          : modelId,
      caps: j['caps'] is Map
          ? Map<String, dynamic>.from(j['caps'] as Map)
          : const {},
      rank: (j['rank'] as num?)?.toInt() ?? 0,
      costHint: j['costHint']?.toString() ?? '',
    );
  }
}

/// 出厂预置模板（方案 §3.2 表；仅模板——用户可在「多模态设置」任意增删改，
/// settings 里存的是用户实际列表，本常量只在**从未配置过**时作初值）。
const List<GenerationModelEntry> kDefaultModelRegistry = [
  // 音乐 · 本地壳（ACE-Step 1.5 :8900）
  GenerationModelEntry(
      modality: 'music',
      source: 'localShell',
      modelId: '',
      label: '服务端缺省（XL turbo）',
      rank: 0),
  GenerationModelEntry(
      modality: 'music',
      source: 'localShell',
      modelId: 'acestep-v15-xl-turbo',
      label: 'ACE-Step XL turbo（4B·int8，主推）',
      rank: 1,
      caps: {'durationMax': 300}),
  GenerationModelEntry(
      modality: 'music',
      source: 'localShell',
      modelId: 'acestep-v15-turbo',
      label: 'ACE-Step turbo（2B·速度档）',
      rank: 2,
      caps: {'durationMax': 300}),
  // 音乐 · API（异步 task 族代表，网关可换）
  GenerationModelEntry(
      modality: 'music',
      source: 'api',
      modelId: 'api:minimax-music',
      label: 'MiniMax Music 系',
      rank: 0,
      costHint: '按首计费'),
  GenerationModelEntry(
      modality: 'music',
      source: 'api',
      modelId: 'api:mureka',
      label: 'Mureka 系',
      rank: 1,
      costHint: '按首计费'),
  GenerationModelEntry(
      modality: 'music',
      source: 'api',
      modelId: 'api:hunyuan-music',
      label: '腾讯混音·HunyuanMusic 系',
      rank: 2,
      costHint: '按首计费'),
  // 图像 · 本地壳（:8899 壳一实例三角色）
  GenerationModelEntry(
      modality: 'image',
      source: 'localShell',
      modelId: '',
      label: '服务端缺省（Qwen-Image）',
      rank: 0),
  GenerationModelEntry(
      modality: 'image',
      source: 'localShell',
      modelId: 'Qwen-Image',
      label: 'Qwen-Image（主推）',
      rank: 1,
      caps: {'size': '2048x2048'}),
  GenerationModelEntry(
      modality: 'image',
      source: 'localShell',
      modelId: 'Qwen-Image-Lightning',
      label: 'Qwen-Image-Lightning（4 步蒸馏·错峰提速）',
      rank: 2),
  // 图像 · API（openaiSync 族：/v1/images/generations b64 兼容）
  GenerationModelEntry(
      modality: 'image',
      source: 'api',
      modelId: 'api:seedream',
      label: 'Seedream 系（中文语义·性价比）',
      rank: 0,
      costHint: '≈¥0.2/图'),
  GenerationModelEntry(
      modality: 'image',
      source: 'api',
      modelId: 'api:gpt-image',
      label: 'GPT-image 系（指令遵循）',
      rank: 1,
      costHint: '按图计费'),
  GenerationModelEntry(
      modality: 'image',
      source: 'api',
      modelId: 'api:flux-kontext',
      label: 'Flux-kontext 系（编辑链）',
      rank: 2,
      costHint: '按图计费'),
  // 视频 · 本地壳（:8901）
  GenerationModelEntry(
      modality: 'video',
      source: 'localShell',
      modelId: 'ltx-video-2b',
      label: 'LTX-Video 2B（主推）',
      rank: 0,
      caps: {'t2v': true, 'bgm': true, 'durationMax': 8}),
  GenerationModelEntry(
      modality: 'video',
      source: 'localShell',
      modelId: 'wan-i2v-1.3b',
      label: 'Wan I2V 1.3B（首帧轻量档）',
      rank: 1,
      caps: {'i2v': true, 'bgm': true}),
  GenerationModelEntry(
      modality: 'video',
      source: 'localShell',
      modelId: 'wan-t2v-1.3b',
      label: 'Wan T2V 1.3B',
      rank: 2,
      caps: {'t2v': true}),
  // 视频 · API（asyncTask 族）
  GenerationModelEntry(
      modality: 'video',
      source: 'api',
      modelId: 'api:kling',
      label: '可灵 Kling 系（i2v 强）',
      rank: 0,
      caps: {'i2v': true, 'apiOnly': false},
      costHint: '按秒计费'),
  GenerationModelEntry(
      modality: 'video',
      source: 'api',
      modelId: 'api:seedance',
      label: 'Seedance 系（性价比）',
      rank: 1,
      costHint: '按秒计费'),
  GenerationModelEntry(
      modality: 'video',
      source: 'api',
      modelId: 'api:veo-fast',
      label: 'Veo fast 系（1080p 能力补充档）',
      rank: 2,
      caps: {'apiOnly': true, 'size': '1080p'},
      costHint: '按秒计费'),
];

/// 取某「模态 × 来源」按 rank 排序的候选（rank 相同按入列序）。
List<GenerationModelEntry> registryCandidates(
    List<GenerationModelEntry> registry, String modality, String source) {
  final list = registry
      .where((e) => e.modality == modality && e.source == source)
      .toList();
  list.sort((a, b) => a.rank.compareTo(b.rank));
  return list;
}

/// 某模态的默认本地模型名（rank 0 且 source=localShell；无则 ''=服务端缺省）。
String registryDefaultModel(List<GenerationModelEntry> registry, String modality) {
  final c = registryCandidates(registry, modality, 'localShell');
  return c.isEmpty ? '' : c.first.modelId;
}
