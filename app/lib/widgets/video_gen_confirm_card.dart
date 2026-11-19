/// 出片确认卡（prompt-expansion-plan v2.1 P1：三模态统一草稿确认）。
///
/// 渲染条件见 [VideoGenConfirmUnit]：assistant 消息 genMeta 带未确认
/// `pendingVideoGen:{original,channels:{scene,motion,camera},source,…}`。
/// 卡面 = 折叠「原话」+ scene/motion/camera 三编辑框（预填扩写稿）+
/// 「🎬 生成视频」（三框现值拼接走 [confirmVideoGen]）「用原话」「重扩」
/// 三键。确认后 genMeta.confirmed=true → 卡不再渲染，出片进度由出片占位
/// 卡（videoGenJobsProvider）接管。music_gen_confirm_card 同款交互骨架。
library;

import 'dart:convert';

import 'package:flutter/material.dart';

import '../models/chat_message.dart';

class VideoGenConfirmCard extends StatefulWidget {
  const VideoGenConfirmCard({
    super.key,
    required this.message,
    required this.busy,
    required this.onConfirm,
    required this.onUseOriginal,
    required this.onRegenerate,
  });

  final ChatMessage message;

  /// 本会话有出片 job 在跑 → 三键禁用（防并发双发；分钟级任务更禁不起双发）。
  final bool busy;

  /// 「🎬 生成视频」：三通道编辑框现值。
  final Future<void> Function(Map<String, String> channels) onConfirm;

  /// 「用原话」：原始描述直发（不出扩写稿）。
  final Future<void> Function() onUseOriginal;

  /// 「重扩」：对 original 再走四源链刷新卡面（失败卡面不动）。
  final Future<void> Function() onRegenerate;

  @override
  State<VideoGenConfirmCard> createState() => _VideoGenConfirmCardState();
}

class _VideoGenConfirmCardState extends State<VideoGenConfirmCard> {
  static const _keys = ['scene', 'motion', 'camera'];
  static const _labels = {'scene': '场景', 'motion': '运动', 'camera': '运镜'};

  late final Map<String, TextEditingController> _ctls = {
    for (final k in _keys) k: TextEditingController(text: _channelsOf(widget.message)[k] ?? ''),
  };
  bool _originalExpanded = false;
  bool _regen = false;
  bool _submitting = false;

  Map<String, String> _channelsOf(ChatMessage m) {
    try {
      final j = jsonDecode(m.genMeta ?? '');
      if (j is Map && j['channels'] is Map) {
        return Map<String, String>.from(j['channels'] as Map);
      }
    } catch (_) {}
    return const {};
  }

  String get _original =>
      _meta['original']?.toString() ?? widget.message.content;

  Map<String, dynamic> get _meta {
    try {
      final j = jsonDecode(widget.message.genMeta ?? '');
      if (j is Map<String, dynamic>) return j;
    } catch (_) {}
    return const {};
  }

  @override
  void dispose() {
    for (final c in _ctls.values) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant VideoGenConfirmCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 重扩落库后同 id 刷新：该框没在手改 → 跟上最新稿。
    if (widget.message.genMeta != oldWidget.message.genMeta) {
      final oldCh = _channelsOf(oldWidget.message);
      final newCh = _channelsOf(widget.message);
      for (final k in _keys) {
        if (_ctls[k]!.text == (oldCh[k] ?? '')) {
          _ctls[k]!.text = newCh[k] ?? '';
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final disabled = widget.busy || _submitting;
    final source = _meta['source']?.toString() ?? '';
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
                  Icon(Icons.movie_creation_outlined,
                      size: 16, color: theme.colorScheme.primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text('出片确认 · 场景/运动/运镜可编辑',
                        style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: theme.colorScheme.onSurfaceVariant)),
                  ),
                  if (source.isNotEmpty)
                    Text('用源：$source',
                        style: theme.textTheme.labelSmall
                            ?.copyWith(color: theme.hintColor)),
                ],
              ),
              const SizedBox(height: 4),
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
              if (_originalExpanded)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 2, 0, 4),
                  child: Text(_original,
                      style: TextStyle(
                          fontSize: 12,
                          color: theme.colorScheme.onSurfaceVariant)),
                ),
              for (final k in _keys)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: 44,
                        child: Padding(
                          padding: const EdgeInsets.only(top: 12),
                          child: Text(_labels[k]!,
                              style: theme.textTheme.labelSmall),
                        ),
                      ),
                      Expanded(
                        child: TextField(
                          controller: _ctls[k],
                          enabled: !disabled,
                          minLines: 1,
                          maxLines: 3,
                          style: const TextStyle(fontSize: 12.5),
                          decoration: const InputDecoration(
                            isDense: true,
                            border: OutlineInputBorder(),
                          ),
                        ),
                      ),
                    ],
                  ),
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
                    onPressed: disabled ? null : () => _confirm(),
                    icon: const Icon(Icons.movie_creation_outlined, size: 16),
                    label: const Text('🎬 生成视频'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _confirm() async {
    setState(() => _submitting = true);
    try {
      await widget.onConfirm({
        for (final k in _keys) k: _ctls[k]!.text.trim(),
      });
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }
}
