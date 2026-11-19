/// 通道模板 + 机器校验（方案 v2.1 §4/§8）：每模态每通道的扩写模板与
/// `preserveIfProvided` 纪律；输出校验层**机器强制**——LLM 说了算不算，
/// 校验不过判废降级链（歌词逐字保真 diff=0 / 主体词 verbatim 包含 /
/// JSON schema 判废 / 代写歌词密度 / 长度护栏）。
library;

import 'dart:convert';

import 'rewrite_types.dart';

/// 单通道校验结果（null = 通过）。
typedef ChannelValidator = String? Function(
    RewriteChannelRequest req, Map<String, String> out, Map<String, dynamic> meta);

class ChannelTemplate {
  /// 需要 LLM 产出的通道名。
  final List<String> channels;

  /// 系统提示词（要求严格 JSON 输出）。
  final String Function(RewriteChannelRequest req) systemPrompt;

  /// 机器校验：不过 = 判废（返回原因串）。
  final ChannelValidator validate;

  /// 「逐字保留」通道（如音乐 lyrics）：用户给过 → 产出一律以用户稿覆盖
  /// （模型篡改无效）。**扩写通道（caption/description/scene）绝不进此集**
  /// ——它们靠 validate 的 contains/preserved 机检把关，产出必须是 LLM
  /// 扩写稿（2026-11-17 实锤：无差别回盖用户原稿 = 扩写白做）。
  final Set<String> preserveChannels;

  const ChannelTemplate({
    required this.channels,
    required this.systemPrompt,
    required this.validate,
    this.preserveChannels = const {},
  });
}

String _fence(String raw) {
  var t = raw.trim();
  if (t.startsWith('```')) {
    final nl = t.indexOf('\n');
    if (nl > 0) t = t.substring(nl + 1);
    final end = t.lastIndexOf('```');
    if (end >= 0) t = t.substring(0, end);
  }
  return t.trim();
}

/// 从 LLM 回复提取 JSON 对象（剥围栏 + 截取首个 {..}）。失败返回 null。
Map<String, dynamic>? extractJsonObject(String raw) {
  var t = _fence(raw);
  final s = t.indexOf('{');
  final e = t.lastIndexOf('}');
  if (s < 0 || e <= s) return null;
  t = t.substring(s, e + 1);
  try {
    final j = jsonDecode(t);
    return j is Map<String, dynamic> ? j : null;
  } catch (_) {
    return null;
  }
}

/// preserve 机检：用户给过的通道，产出必须逐字保留（首尾空白豁免）。
String? _preserved(String name, RewriteChannelRequest req, Map<String, String> out) {
  final user = req.channel(name);
  if (user.isEmpty) return null;
  if (out[name]?.trim() != user) return '$name 未逐字保留用户输入';
  return null;
}

/// preserve 包含式机检：产出必须**包含**用户原文（扩写只加不改）。
String? _contains(String name, RewriteChannelRequest req, Map<String, String> out) {
  final user = req.channel(name);
  if (user.isEmpty) return null;
  if (!(out[name] ?? '').contains(user)) return '$name 丢失/改写了用户原文';
  return null;
}

const int _kChannelMaxLen = 4000;
const int _kDescMaxLen = 1600;

String? _lenGuard(Map<String, String> out, int maxLen) {
  for (final e in out.entries) {
    if (e.value.length > maxLen) return '${e.key} 超长（>${maxLen}）';
  }
  return null;
}

/// 歌词密度：非空行数 ×5s ≥ duration ×0.6（代写歌词的最低信息密度，
/// 行数太稀 = 大概率复读塌缩；2026-11-16 「歌词糊化」治理沉淀）。
bool lyricsDensityOk(String lyrics, int? durationSec) {
  if ((durationSec ?? 0) <= 0) return true;
  final lines = lyrics
      .split(RegExp(r'\n'))
      .where((l) => l.trim().isNotEmpty && !l.trim().startsWith('['))
      .toList();
  if (lines.isEmpty) return lyrics.trim().isNotEmpty;
  return lines.length * 5 >= durationSec! * 0.6;
}

ChannelTemplate? channelTemplateFor(String modality) {
  switch (modality) {
    case 'music':
      return _musicTemplate;
    case 'image':
      return _imageTemplate;
    case 'video':
      return _videoTemplate;
    default:
      return null;
  }
}

// ---- 音乐：caption 可扩写；歌词「缺失才代写、有词逐字保留」；元数据必产 ----

final ChannelTemplate _musicTemplate = ChannelTemplate(
  channels: const ['caption', 'lyrics'],
  preserveChannels: const {'lyrics'},
  systemPrompt: (req) {
    final duration = req.params['duration'];
    final language = req.params['language']?.toString() ?? 'zh';
    // 中文歌主产线（2026-11-17 用户拍板）：caption 跟随 ACE-Step 官方产线
    // 用英文（其 5Hz LM format_sample 实证产出即英文富 caption，DiT 文本
    // 条件对口），但演唱语言必须在 caption 里显式钉死——8900 实测出现过
    // 「用户英文描述 → neo-soul 纯器乐」漂移，人声语言只靠 meta 兜不住。
    final vocalLang = language == 'zh' ? '中文（Mandarin Chinese）' : language;
    final hasLyrics = req.provided('lyrics');
    final sb = StringBuffer()
      ..writeln('你是 ACE-Step 音乐生成提示词扩写助手。输入曲风需求，输出严格 JSON（不要任何解释、不要围栏）：')
      ..writeln('{"caption": "...", "lyrics": "...", "meta": {"bpm": 整数, "key": "如 C major", "time_signature": "如 4/4", "duration": 整数秒, "language": $language}}')
      ..writeln('规则：');
    if (hasLyrics) {
      sb.writeln('- 用户已给歌词，"lyrics" 字段必须**逐字原样**返回用户歌词，一个字都不要改；');
    } else {
      sb.writeln('- "lyrics" 由你代写：$language 歌词（用户未明确指定其他语言时不得换语种），'
          '带 [Verse 1]/[Pre-Chorus]/[Chorus]/[Bridge]/[Outro] 分段标记，'
          '标记后可跟英文演奏提示（如 [Chorus - full band, layered vocals]）；'
          '同段内各行字数尽量均匀并保持押韵（至少偶数行押韵），'
          'Chorus 要有可重复的 hook（核心句至少出现两次）；'
          '每行 7~14 字，行数 ×5 秒 ≥ 目标时长 ×0.6（信息密度达标，禁止复读塌缩）；'
          '若用户要求纯音乐，lyrics 输出 [Instrumental]。');
    }
    sb
      ..writeln('- "caption" 面向生成模型而非用户文案：按官方产线写英文，单段 40~90 词，'
          '必须覆盖：① 具体子流派（禁止只写 pop/folk 这类泛标签，落到如 city pop、'
          'neo-soul、pop rock 的粒度）；② 人声显式描述——性别+音色词（如 breathy warm '
          'female alto），并写明演唱语言为 $vocalLang（即使用户描述是英文，歌仍按 $language 唱；'
          '纯音乐则写 instrumental）；③ 2~4 个乐器锚点；④ 制作质感（干湿、混响空间、'
          'lo-fi 或高保真、混音纵深）；⑤ 情绪弧线与各段动态（verse 克制 → chorus 爆发）；'
          '用户点名的所有要素（乐器、主题、艺人风格特征、语言）都要在 caption 里体现；'
          'BPM 与调性写进 caption 与 meta 相互呼应（caption 是语义条件主通道，'
          '结构参数不能只留在 meta）；')
      ..writeln('- "meta" 必须齐全（bpm/key/time_signature/duration/language）；');
    if (duration != null) sb.writeln('- 目标时长 ${duration}s，caption 与歌词体量按此时长组织；meta.duration=${duration}。');
    return sb.toString();
  },
  validate: (req, out, meta) {
    final l1 = _preserved('lyrics', req, out);
    if (l1 != null) return l1;
    final l2 = _lenGuard(out, _kChannelMaxLen);
    if (l2 != null) return l2;
    if (out['caption']?.trim().isEmpty ?? true) return 'caption 缺失';
    // 元数据齐备（缺失由调用方按 format 兜底校准——这里只判 caption/lyrics 主通道）
    // 密度否决只判 LLM 代写（复读塌缩防线）；serverNative（:8900 5Hz LM）产出
    // 是生产实证口径（12 行/104s 实测收编 120 档），不受 LLM 门槛否决。
    if (meta['_native'] != true &&
        !req.provided('lyrics') &&
        !lyricsDensityOk(out['lyrics'] ?? '',
            (meta['duration'] as num?)?.toInt() ?? req.params['duration'] as int?)) {
      return '代写歌词密度不足（行数×5s < 时长×0.6）';
    }
    return null;
  },
);

// ---- 图像：画面描述扩写 + 负面词；用户原文 verbatim 保留（只加不改） ----

final ChannelTemplate _imageTemplate = ChannelTemplate(
  channels: const ['description', 'negative'],
  systemPrompt: (req) => '你是文生图提示词扩写助手。输入画面需求，输出严格 JSON（不要解释、不要围栏）：\n'
      '{"description": "...", "negative": "..."}\n'
      '规则：\n'
      '- "description" 必须**完整包含用户原文**（一字不动地保留），在其后补充主体细节/构图/光线/风格/画质词，中文 60~200 字；\n'
      '- "negative" 给 8~20 个负面词（低质/畸形/水印等，按主题定制）；\n'
      '- 不改变用户指定的主体、风格与要素。',
  validate: (req, out, meta) {
    final e1 = _contains('description', req, out);
    if (e1 != null) return e1;
    if (out['description']?.trim().isEmpty ?? true) return 'description 缺失';
    final l2 = _lenGuard(out, _kDescMaxLen);
    if (l2 != null) return l2;
    return null;
  },
);

// ---- 视频：场景/运动/运镜三通道；i2v 主体不改（用户原文 verbatim 包含） ----

final ChannelTemplate _videoTemplate = ChannelTemplate(
  channels: const ['scene', 'motion', 'camera'],
  systemPrompt: (req) {
    final i2v = req.params['i2v'] == true;
    final duration = req.params['duration'];
    final sb = StringBuffer()
      ..writeln('你是文生视频提示词扩写助手。输入画面需求，输出严格 JSON（不要解释、不要围栏）：')
      ..writeln('{"scene": "...", "motion": "...", "camera": "..."}');
    if (i2v) {
      sb.writeln('- i2v 模式：画面主体由首帧锁定，"scene" 必须**完整包含用户原文**（一字不动），'
          '只补环境/氛围/光线，不改主体本身；');
    } else {
      sb.writeln('- "scene" 必须**完整包含用户原文**（一字不动），补充环境/主体状态/氛围，40~120 字；');
    }
    sb
      ..writeln('- "motion" 描述主体动作与画面内运动（谁在动、怎么动），20~80 字；')
      ..writeln('- "camera" 描述运镜（推拉摇移跟固定），10~40 字；')
      ..writeln('- 不发明与用户原文冲突的新主体。');
    if (duration != null) sb.writeln('- 目标时长 ${duration}s，动作节奏按此时长组织。');
    return sb.toString();
  },
  validate: (req, out, meta) {
    final e1 = _contains('scene', req, out);
    if (e1 != null) return e1;
    if (out['scene']?.trim().isEmpty ?? true) return 'scene 缺失';
    if (out['motion']?.trim().isEmpty ?? true) return 'motion 缺失';
    if (out['camera']?.trim().isEmpty ?? true) return 'camera 缺失';
    final l2 = _lenGuard(out, _kChannelMaxLen);
    if (l2 != null) return l2;
    return null;
  },
);

/// 解析 LLM JSON → 通道稿 + 元数据。schema 不符返回 null（判废）。
({Map<String, String> channels, Map<String, dynamic> meta})?
    parseChannelsJson(String modality, String raw) {
  final tpl = channelTemplateFor(modality);
  if (tpl == null) return null;
  final j = extractJsonObject(raw);
  if (j == null) return null;
  final out = <String, String>{};
  for (final name in tpl.channels) {
    final v = j[name];
    if (v is! String) return null;
    out[name] = v;
  }
  var meta = <String, dynamic>{};
  if (modality == 'music' && j['meta'] is Map) {
    meta = Map<String, dynamic>.from(j['meta'] as Map);
  }
  return (channels: out, meta: meta);
}

/// 音乐通道稿 → MusicGenFormat（serverNative 外的 LLM 源产出统一回原生形状，
/// 确认卡/生曲链路零分叉）。
Map<String, dynamic> musicFormatFromChannels(
    Map<String, String> out, Map<String, dynamic> meta, String original) {
  return {
    'prompt': out['caption'] ?? original,
    'lyrics': out['lyrics'] ?? '',
    if (meta['duration'] != null) 'duration': (meta['duration'] as num).toInt(),
    if (meta['bpm'] != null) 'bpm': (meta['bpm'] as num).toInt(),
    'key_scale': meta['key']?.toString() ?? '',
    'time_signature': meta['time_signature']?.toString() ?? '',
    'vocal_language': meta['language']?.toString() ?? 'zh',
  };
}
