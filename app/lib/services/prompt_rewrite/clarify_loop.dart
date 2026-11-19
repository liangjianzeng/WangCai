/// ClarifyLoop 提问框架（方案 v2.1 §4）：缺口检测 → ≤2 问 → 草稿 → 确认卡
/// → 采用。**默认 auto**（缺口才问），off/always 可配，任何环节可「直接出」，
/// 永不阻塞。问少而准、可跳过、增益>成本才问（Perplexity 追问/CLAM 系共识）。
library;

import 'rewrite_types.dart';

enum ClarifyMode { off, auto, always }

ClarifyMode clarifyModeOf(String s) {
  switch (s) {
    case 'off':
      return ClarifyMode.off;
    case 'always':
      return ClarifyMode.always;
    default:
      return ClarifyMode.auto;
  }
}

class ClarifyQuestion {
  /// 稳定 id（music.genre / music.duration / image.style / video.motion…）。
  final String id;
  final String text;

  /// 候选词 chip（一键作答；空 = 自由文本）。
  final List<String> chips;
  const ClarifyQuestion(
      {required this.id, required this.text, this.chips = const []});
}

class ClarifyPlan {
  final List<ClarifyQuestion> questions;
  const ClarifyPlan(this.questions);
  bool get shouldAsk => questions.isNotEmpty;
}

const int kMaxClarifyQuestions = 2;

/// 词库（出厂基线；用户自沉淀词经 settings.promptVocabAdditions 合并，
/// 「多模态设置」可重置）。
const Map<String, List<String>> kClarifyChipLibrary = {
  'music.genre': [
    '流行', '民谣', '电子', '嘻哈', '国风', '爵士', '摇滚', '轻音乐', 'R&B'
  ],
  'music.duration': ['30', '60', '120', '180'],
  'music.language': ['中文', '英文', '日文', '纯音乐'],
  'image.style': ['写实摄影', '插画', '动漫', '油画', '3D 渲染', '国风', '赛博朋克', '极简'],
  'image.subject': [],
  'video.motion': [],
  'video.camera': ['固定镜头', '推近', '拉远', '环绕', '跟拍', '航拍'],
};

bool _thin(String s, int minLen) => s.trim().length < minLen;

/// 缺口检测：auto = 只问真正缺的（上限 2 问）；always = 每模态问基线 2 问；
/// off = 不问（与今日行为零差异）。
ClarifyPlan planClarification(
    String modality, RewriteChannelRequest req, ClarifyMode mode,
    {Map<String, List<String>> vocabAdditions = const {}}) {
  if (mode == ClarifyMode.off) return const ClarifyPlan([]);
  final qs = <ClarifyQuestion>[];
  List<String> chips(String id) {
    final base = List<String>.from(kClarifyChipLibrary[id] ?? const []);
    final extra = vocabAdditions[id];
    if (extra != null) {
      for (final w in extra) {
        if (!base.contains(w)) base.add(w);
      }
    }
    return base;
  }

  switch (modality) {
    case 'music':
      final caption = req.channel('caption');
      if (req.params['duration'] == null &&
          (mode == ClarifyMode.always || _thin(caption, 4))) {
        qs.add(ClarifyQuestion(
            id: 'music.duration', text: '想要多长？', chips: chips('music.duration')));
      }
      if (mode == ClarifyMode.always || _thin(caption, 8)) {
        qs.add(ClarifyQuestion(
            id: 'music.genre',
            text: '什么曲风/情绪？',
            chips: chips('music.genre')));
      }
      if (qs.length < kMaxClarifyQuestions &&
          mode == ClarifyMode.always) {
        qs.add(ClarifyQuestion(
            id: 'music.language',
            text: '人声用什么语言？',
            chips: chips('music.language')));
      }
      break;
    case 'image':
      final desc = req.channel('description');
      if (mode == ClarifyMode.always || _thin(desc, 8)) {
        qs.add(ClarifyQuestion(
            id: 'image.style', text: '想要什么画面风格？', chips: chips('image.style')));
      }
      if (qs.length < kMaxClarifyQuestions &&
          (mode == ClarifyMode.always || _thin(desc, 4))) {
        qs.add(ClarifyQuestion(
            id: 'image.subject', text: '主体的细节再多说一点？（可跳过）',
            chips: chips('image.subject')));
      }
      break;
    case 'video':
      final scene = req.channel('scene');
      if (mode == ClarifyMode.always || _thin(scene, 8)) {
        qs.add(ClarifyQuestion(
            id: 'video.motion', text: '画面里谁在动、怎么动？（可跳过）',
            chips: chips('video.motion')));
      }
      if (qs.length < kMaxClarifyQuestions &&
          (mode == ClarifyMode.always || _thin(scene, 4))) {
        qs.add(ClarifyQuestion(
            id: 'video.camera', text: '喜欢什么运镜？', chips: chips('video.camera')));
      }
      break;
    default:
      break;
  }
  return ClarifyPlan(qs.take(kMaxClarifyQuestions).toList());
}

/// 把回答合入扩写请求：曲风/风格/运镜等词并入主通道；时长类进 params。
RewriteChannelRequest applyClarifyAnswers(
    RewriteChannelRequest req, Map<String, String> answers) {
  if (answers.isEmpty) return req;
  final channels = Map<String, String>.from(req.channels);
  final params = Map<String, dynamic>.from(req.params);
  void append(String channelName, String text) {
    if (text.trim().isEmpty) return;
    final cur = channels[channelName]?.trim() ?? '';
    channels[channelName] = cur.isEmpty ? text.trim() : '$cur，${text.trim()}';
  }

  for (final e in answers.entries) {
    final v = e.value.trim();
    if (v.isEmpty) continue;
    switch (e.key) {
      case 'music.duration':
        final n = int.tryParse(v);
        if (n != null && n > 0) params['duration'] = n;
        break;
      case 'music.genre':
        append('caption', v);
        break;
      case 'music.language':
        params['language'] = v == '纯音乐' ? 'instrumental' : v;
        if (v == '纯音乐') channels['lyrics'] = '[Instrumental]';
        break;
      case 'image.style':
        append('description', v);
        break;
      case 'image.subject':
        append('description', v);
        break;
      case 'video.motion':
        append('scene', v);
        break;
      case 'video.camera':
        append('camera', v);
        break;
      default:
        // 未知 id：并入该模态主通道（保守兜底，永不丢答案）
        final main = req.modality == 'music'
            ? 'caption'
            : (req.modality == 'image' ? 'description' : 'scene');
        append(main, v);
    }
  }
  return RewriteChannelRequest(
      modality: req.modality, channels: channels, params: params);
}
