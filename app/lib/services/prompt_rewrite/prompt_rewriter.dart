/// 统一扩写调度器（方案 v2.1 §3.1）：四源可用性判定 → 默认链/钉选 → 调用
/// → 通道模板机器校验 → 产出/直通。任何环节失败**折叠为原文直通**（永不抛、
/// 永不阻塞——compaction/ImagePromptRewriter 同源纪律）。
library;

import '../../platform/app_log.dart';
import '../music_gen_service.dart' show MusicGenFormat;
import 'channel_templates.dart';
import 'rewrite_types.dart';

class PromptRewriter {
  final RewriteDeps deps;

  const PromptRewriter({required this.deps});

  /// 默认链（= 用户拍板优先级序）：音乐 serverNative > loadedLlm > localNpu > api；
  /// 图像/视频 loadedLlm(:8899) > localNpu > api。钉选 = 单源（不可用只提示
  /// 不自动降级）。
  static List<RewriteSourceKind> chainFor(
      String modality, RewriteSourceKind pinned) {
    if (pinned != RewriteSourceKind.auto) return [pinned];
    if (modality == 'music') {
      return const [
        RewriteSourceKind.serverNative,
        RewriteSourceKind.loadedLlm,
        RewriteSourceKind.localNpu,
        RewriteSourceKind.api,
      ];
    }
    return const [
      RewriteSourceKind.loadedLlm,
      RewriteSourceKind.localNpu,
      RewriteSourceKind.api,
    ];
  }

  /// 某源当前是否可用（页签 chip 置灰/隐藏同口径）。
  static bool sourceAvailable(RewriteSourceKind src, RewritePolicy policy) {
    switch (src) {
      case RewriteSourceKind.serverNative:
        return policy.serverNativeReady && policy.musicConfig != null;
      case RewriteSourceKind.loadedLlm:
        return policy.teChatModel != null || policy.localEngineReady;
      case RewriteSourceKind.localNpu:
        return policy.localNpuCapable && policy.localEngineReady;
      case RewriteSourceKind.api:
        return policy.apiModel != null;
      case RewriteSourceKind.auto:
        return true;
    }
  }

  static String _userBrief(RewriteChannelRequest req) {
    final parts = <String>[];
    for (final e in req.channels.entries) {
      if (e.value.trim().isNotEmpty) parts.add('${e.key}: ${e.value.trim()}');
    }
    if (req.params['duration'] != null) {
      parts.add('目标时长: ${req.params['duration']}s');
    }
    if (req.params['language'] != null) {
      parts.add('语言: ${req.params['language']}');
    }
    if (req.params['i2v'] == true) parts.add('模式: 图生视频（主体由首帧锁定）');
    return parts.join('\n');
  }

  /// 主入口：扩写产出（失败 = passthrough，调用方可照常执行）。
  Future<RewriteOutcome> rewrite({
    required RewriteChannelRequest req,
    required RewritePolicy policy,
  }) async {
    final tpl = channelTemplateFor(req.modality);
    if (tpl == null) return RewriteOutcome.passthrough(req);
    final chain = chainFor(req.modality, policy.pinned);
    // 排障纪律（2026-11-17 「本地 NPU失败」黑盒复盘）：链上每个源的失败必须
    // 有名有姓——桥层 deps 只记 HTTP/调用异常，「产出非 JSON / 校验拒绝」
    // 这类源内失败此前无处留痕，装机现场无从定位。
    AppLog.write('[rewrite] ${req.modality} 扩写开始：链='
        '${chain.map((s) => rewriteSourceLabel(s)).join('>')}'
        '${policy.pinned != RewriteSourceKind.auto ? '（钉选）' : ''}');
    final reasons = <String>[];
    var attempted = 0;
    for (final src in chain) {
      if (!sourceAvailable(src, policy)) {
        if (policy.pinned != RewriteSourceKind.auto) {
          return RewriteOutcome.passthrough(req,
              failReason: '钉选源「${rewriteSourceLabel(src)}」当前不可用');
        }
        continue;
      }
      attempted++;
      final out = await _trySource(src, tpl, req, policy);
      if (out != null) return out;
      reasons.add('${rewriteSourceLabel(src)}失败');
    }
    if (attempted == 0) {
      return RewriteOutcome.passthrough(req, failReason: '无可用扩写源');
    }
    return RewriteOutcome.passthrough(req,
        failReason: reasons.isEmpty ? '扩写失败' : reasons.join('、'));
  }

  Future<RewriteOutcome?> _trySource(
    RewriteSourceKind src,
    ChannelTemplate tpl,
    RewriteChannelRequest req,
    RewritePolicy policy,
  ) async {
    switch (src) {
      case RewriteSourceKind.serverNative:
        return _viaServerNative(tpl, req, policy);
      case RewriteSourceKind.loadedLlm:
        final cfg = policy.teChatModel;
        if (cfg != null && deps.openAiChat != null) {
          final r = await _viaOpenAi(tpl, req, cfg, src.name);
          if (r != null) return r;
        }
        if (policy.localEngineReady && deps.localComplete != null) {
          return _viaLocal(tpl, req, src.name);
        }
        return null;
      case RewriteSourceKind.localNpu:
        return _viaLocal(tpl, req, src.name);
      case RewriteSourceKind.api:
        final cfg = policy.apiModel;
        if (cfg == null || deps.openAiChat == null) return null;
        return _viaOpenAi(tpl, req, cfg, src.name);
      case RewriteSourceKind.auto:
        return null;
    }
  }

  Future<RewriteOutcome?> _viaServerNative(
      ChannelTemplate tpl, RewriteChannelRequest req, RewritePolicy policy) async {
    if (req.modality != 'music') return null;
    final fn = deps.musicFormat;
    final cfg = policy.musicConfig;
    if (fn == null || cfg == null) return null;
    MusicGenFormat? f;
    try {
      f = await fn(
        cfg,
        req.channel('caption'),
        req.provided('lyrics') ? req.channel('lyrics') : null,
        req.params['duration'] as int?,
      );
    } catch (e) {
      AppLog.write('[rewrite] serverNative 调用异常: $e');
      return null;
    }
    if (f == null || f.failed) {
      AppLog.write('[rewrite] serverNative 无产出（format_input 回空/failed）');
      return null;
    }
    final out = <String, String>{
      // caption = format_input 的扩写产出（serverNative 的存在意义就是扩写；
      // 2026-11-17 smoke 实锤：曾误回退用户原稿致扩写稿卡显示原文「白扩」）。
      // 仅 LM 回空时兜底原稿。
      'caption':
          f.prompt.trim().isEmpty ? req.channel('caption') : f.prompt.trim(),
      // preserve 机器强制：用户给过歌词 → 逐字用用户稿（vendor 补丁同口径兜底）
      'lyrics': req.provided('lyrics') ? req.channel('lyrics') : f.lyrics,
    };
    final meta = <String, dynamic>{'_native': true};
    if (f.duration != null) meta['duration'] = f.duration;
    if (f.bpm != null) meta['bpm'] = f.bpm;
    if (f.keyScale.isNotEmpty) meta['key'] = f.keyScale;
    if (f.timeSignature.isNotEmpty) meta['time_signature'] = f.timeSignature;
    if (f.vocalLanguage.isNotEmpty) meta['language'] = f.vocalLanguage;
    final err = tpl.validate(req, out, meta);
    meta.remove('_native'); // 校验标记不外泄（sidecar/genMeta 零污染）
    if (err != null) {
      AppLog.write('[rewrite] serverNative 校验拒绝: $err');
      return null;
    }
    return RewriteOutcome(
        channels: out, meta: meta, source: 'serverNative', native: true);
  }

  Future<RewriteOutcome?> _viaOpenAi(ChannelTemplate tpl,
      RewriteChannelRequest req, dynamic cfg, String sourceName) async {
    final fn = deps.openAiChat;
    if (fn == null) return null;
    String? raw;
    try {
      raw = await fn(cfg, [
        {'role': 'system', 'content': tpl.systemPrompt(req)},
        {'role': 'user', 'content': _userBrief(req)},
      ]);
    } catch (_) {
      return null;
    }
    return _finish(tpl, req, raw, sourceName, native: false);
  }

  Future<RewriteOutcome?> _viaLocal(
      ChannelTemplate tpl, RewriteChannelRequest req, String sourceName) async {
    final fn = deps.localComplete;
    if (fn == null) return null;
    String? raw;
    try {
      // 超时守卫（2026-11-17 实测：NPU 1.7B 生成 2.3 tok/s，一条音乐 JSON
      // 真实跑满 182s——无守卫时 UI 干等 3 分钟再报黑盒失败）。超时后引擎侧
      // 任务自然收尾，不占用 UI；慢源就该快失败、换源或直通。
      raw = await fn(
              '${tpl.systemPrompt(req)}\n\n---\n输入：\n${_userBrief(req)}\n\n只输出 JSON：')
          .timeout(const Duration(seconds: 90));
    } catch (e) {
      AppLog.write('[rewrite] $sourceName localComplete 调用异常/超时: $e');
      return null;
    }
    return _finish(tpl, req, raw, sourceName, native: false);
  }

  RewriteOutcome? _finish(ChannelTemplate tpl, RewriteChannelRequest req,
      String? raw, String sourceName,
      {required bool native}) {
    if (raw == null || raw.trim().isEmpty) {
      AppLog.write('[rewrite] $sourceName 空产出');
      return null;
    }
    final parsed = parseChannelsJson(req.modality, raw);
    if (parsed == null) {
      // 小模型常见病：不吐 JSON / 通道缺键 / 值不是字符串——head 进日志，
      // 现场一眼定位（2026-11-17 LFM3-1.7B 扩写失败复盘）。
      AppLog.write('[rewrite] $sourceName 产出非可解析 JSON'
          '（head: ${_head(raw)}）');
      return null;
    }
    // preserve 机器强制：仅限模板声明的逐字保留通道（音乐 lyrics 等）；
    // 扩写通道保留 LLM 产出（validate 的 contains 机检已保证含用户原文）。
    for (final name in tpl.preserveChannels) {
      if (req.provided(name)) parsed.channels[name] = req.channel(name);
    }
    final err = tpl.validate(req, parsed.channels, parsed.meta);
    if (err != null) {
      AppLog.write('[rewrite] $sourceName 校验拒绝: $err');
      return null;
    }
    AppLog.write('[rewrite] $sourceName 产出采纳'
        '（${parsed.channels.map((k, v) => MapEntry(k, v.length))}）');
    return RewriteOutcome(
        channels: parsed.channels,
        meta: parsed.meta,
        source: sourceName,
        native: native);
  }

  /// 日志摘要：压平空白、截 160 字——留证据不刷日志。
  static String _head(String s) {
    final t = s.replaceAll(RegExp(r'\s+'), ' ').trim();
    return t.length <= 160 ? t : '${t.substring(0, 160)}…';
  }
}
