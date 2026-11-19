/// 生曲确认卡（docs/music-gen-integration-plan.md §5.2，2026-11-16）。
///
/// 渲染条件见 [MusicGenConfirmUnit]：assistant 消息 genMeta 带未确认
/// `pendingMusicGen:{original,formatted,…}`。卡面 = 只读风格行（服务端
/// LM 增强 caption）+ 可编辑歌词稿（预填 LM 格式化歌词，支持 [Verse]/
/// [Chorus] 结构标记）+ 时长档下拉 + 折叠「原话」+ 三键：
///   「🎵 生曲」编辑框现值走 [confirmMusicGen]；「用原话」原话直发
///   （服务端现场增强）；「重扩」对 original 再 format 一次刷新卡面
///   （失败保持现卡）。
/// 确认后 genMeta.confirmed=true → 本卡不再渲染，消息回归普通回答文本，
/// 生曲进度由生曲占位卡（musicGenJobsProvider）接管。image_gen_confirm_card
/// 同款交互骨架（2026-11-12 方案镜像件）。
library;

import 'dart:convert';

import 'package:flutter/material.dart';

import '../models/chat_message.dart';
import '../services/music_gen_service.dart' show kMusicGenDurations;

class MusicGenConfirmCard extends StatefulWidget {
  const MusicGenConfirmCard({
    super.key,
    required this.message,
    required this.busy,
    required this.onConfirm,
    required this.onUseOriginal,
    required this.onRegenerate,
  });

  /// genMeta 带 pendingMusicGen 的 assistant 消息（重扩后同 id 内容更新，
  /// didUpdateWidget 跟随刷新编辑框）。
  final ChatMessage message;

  /// 本会话有生曲 job 在跑 → 三键全部禁用（防并发双发）。
  final bool busy;

  /// 「🎵 生曲」：风格稿（用户没改就是扩写文）+ 歌词编辑框现值 + 时长档。
  final Future<void> Function(String editedPrompt, String editedLyrics,
      int? durationSec) onConfirm;

  /// 「用原话」：原始描述直发生曲（服务端现场增强）。
  final Future<void> Function() onUseOriginal;

  /// 「重扩」：对 original 再 format 一次。
  final Future<void> Function() onRegenerate;

  @override
  State<MusicGenConfirmCard> createState() => _MusicGenConfirmCardState();
}

class _MusicGenConfirmCardState extends State<MusicGenConfirmCard> {
  late final TextEditingController _lyricsCtl =
      TextEditingController(text: _formattedLyrics);
  bool _originalExpanded = false;
  bool _lyricsExpanded = false;
  bool _regen = false; // 重扩在途（转圈 + 防连点）
  bool _submitting = false; // 确认在途（job 起来前的一瞬也锁键）
  int? _duration; // 时长档（null = 跟随服务端扩写稿/设置默认）

  Map<String, dynamic> get _meta {
    try {
      final j = jsonDecode(widget.message.genMeta ?? '');
      if (j is Map<String, dynamic>) return j;
    } catch (_) {}
    return const {};
  }

  String get _original => _meta['original']?.toString() ?? widget.message.content;

  Map<String, dynamic> get _formatted {
    final f = _meta['formatted'];
    return f is Map<String, dynamic> ? f : const {};
  }

  String get _formattedPrompt =>
      _formatted['prompt']?.toString() ?? widget.message.content;
  String get _formattedLyrics => _formatted['lyrics']?.toString() ?? '';

  @override
  void dispose() {
    _lyricsCtl.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant MusicGenConfirmCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 重扩落库后同 id 消息刷新：歌词变了且用户没在手改 → 跟上最新稿。
    if (widget.message.genMeta != oldWidget.message.genMeta &&
        _lyricsCtl.text == _formattedLyricsOf(oldWidget)) {
      _lyricsCtl.text = _formattedLyrics;
    }
  }

  String _formattedLyricsOf(MusicGenConfirmCard w) {
    try {
      final j = jsonDecode(w.message.genMeta ?? '');
      if (j is Map && j['formatted'] is Map) {
        return (j['formatted'] as Map)['lyrics']?.toString() ?? '';
      }
    } catch (_) {}
    return '';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final disabled = widget.busy || _submitting;
    final durationValue = _duration ?? _formattedDuration;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Icon(Icons.music_note,
                      size: 16, color: theme.colorScheme.primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text('写歌确认 · 歌词可编辑',
                        style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: theme.colorScheme.onSurfaceVariant)),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              // 风格行（服务端 LM 增强后的 caption，只读展示）。
              Text(
                '风格：$_formattedPrompt',
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: 12.5,
                    color: theme.colorScheme.onSurfaceVariant),
              ),
              const SizedBox(height: 6),
              // 折叠「原话」：默认收起省屏，点开对读。
              InkWell(
                onTap: () =>
                    setState(() => _originalExpanded = !_originalExpanded),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(
                    children: [
                      Icon(
                          _originalExpanded
                              ? Icons.expand_less
                              : Icons.expand_more,
                          size: 16,
                          color: theme.colorScheme.onSurfaceVariant),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          _originalExpanded ? '原话' : '原话：$_original',
                          maxLines: _originalExpanded ? 1 : 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 12,
                              color: theme.colorScheme.onSurfaceVariant),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (_originalExpanded)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 2, 0, 4),
                  child: Text(_original,
                      style: TextStyle(
                          fontSize: 12,
                          color: theme.colorScheme.onSurfaceVariant)),
                ),
              const SizedBox(height: 2),
              // 歌词稿（可编辑；空 = 纯器乐/LM 现场代写）。
              InkWell(
                onTap: () =>
                    setState(() => _lyricsExpanded = !_lyricsExpanded),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(
                    children: [
                      Icon(
                          _lyricsExpanded
                              ? Icons.expand_less
                              : Icons.expand_more,
                          size: 16,
                          color: theme.colorScheme.onSurfaceVariant),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          _lyricsExpanded
                              ? '歌词（空 = LM 现场代写）'
                              : _lyricsCtl.text.isEmpty
                                  ? '歌词：（空 = LM 现场代写）'
                                  : '歌词：${_lyricsCtl.text.replaceAll('\n', ' / ')}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 12,
                              color: theme.colorScheme.onSurfaceVariant),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (_lyricsExpanded)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: TextField(
                    controller: _lyricsCtl,
                    enabled: !disabled,
                    maxLines: 8,
                    minLines: 3,
                    style: const TextStyle(fontSize: 13),
                    decoration: const InputDecoration(
                      isDense: true,
                      border: OutlineInputBorder(),
                      hintText: '[Verse]\n歌词…\n\n[Chorus]\n歌词…',
                    ),
                  ),
                ),
              const SizedBox(height: 6),
              // 时长档（默认跟扩写稿/设置默认档）。
              DropdownButtonFormField<int>(
                value: kMusicGenDurations.contains(durationValue)
                    ? durationValue
                    : 120,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: '时长',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
                items: [
                  for (final d in kMusicGenDurations)
                    DropdownMenuItem(
                        value: d,
                        child: Text('$d 秒',
                            style: const TextStyle(fontSize: 13))),
                ],
                onChanged: disabled
                    ? null
                    : (v) => setState(() => _duration = v),
              ),
              const SizedBox(height: 6),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed:
                        disabled ? null : () => widget.onUseOriginal(),
                    child: const Text('用原话'),
                  ),
                  const SizedBox(width: 4),
                  TextButton.icon(
                    onPressed: (disabled || _regen)
                        ? null
                        : () async {
                            setState(() => _regen = true);
                            try {
                              await widget.onRegenerate();
                            } finally {
                              if (mounted) setState(() => _regen = false);
                            }
                          },
                    icon: _regen
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.refresh, size: 16),
                    label: const Text('重扩'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.icon(
                    onPressed:
                        disabled ? null : () => _confirm(),
                    icon: const Icon(Icons.music_note, size: 16),
                    label: const Text('🎵 生曲'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  int? get _formattedDuration {
    final d = _formatted['duration'];
    return d is num ? d.toInt() : null;
  }

  Future<void> _confirm() async {
    setState(() => _submitting = true);
    try {
      await widget.onConfirm(
        widget.message.content, // 风格稿 = 扩写文（卡面主文本）
        _lyricsCtl.text,
        _duration,
      );
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }
}
