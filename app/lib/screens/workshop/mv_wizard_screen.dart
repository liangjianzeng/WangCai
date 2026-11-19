/// MV 向导（方案 v2.1 §5.1/§11.2）：选一首画廊音乐 → 分镜清单（默认精选段
/// 30~45s，4~16 段可调）→ 逐段 t2v → 壳端 /assemble concat+mux 成片。
/// 「自动分镜」以母乐 caption 为风格基底走四源扩写链（P3）；每段可手改，
/// 空段跳过。耗时按 5s/段实测口径明示，用户知情后一键开跑。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/workshop_provider.dart';
import '../../services/asset_store.dart';
import '../../services/video_gen_service.dart';
import 'tabs/common.dart';

class MvWizardScreen extends ConsumerStatefulWidget {
  const MvWizardScreen({super.key, required this.musicAsset});
  final AssetEntry musicAsset;

  @override
  ConsumerState<MvWizardScreen> createState() => _MvWizardScreenState();
}

class _MvWizardScreenState extends ConsumerState<MvWizardScreen> {
  /// 精选段默认 8×5s = 40s（§11.2 拍板区间 30~45s 中值）。
  int _count = 8;
  int _duration = 5;
  String _size = '832x480';
  int _fps = 24;
  bool _autoBusy = false;
  bool _starting = false;

  /// 段提示词 controller 与段数同步增删（旧段文本保留——改段数不丢稿）。
  final List<TextEditingController> _segmentCtrls = [];

  @override
  void initState() {
    super.initState();
    for (var i = 0; i < _count; i++) {
      _segmentCtrls.add(TextEditingController());
    }
  }

  @override
  void dispose() {
    for (final c in _segmentCtrls) {
      c.dispose();
    }
    super.dispose();
  }

  void _setCount(int n) {
    final clamped = n.clamp(4, 16);
    setState(() {
      _count = clamped;
      while (_segmentCtrls.length < clamped) {
        _segmentCtrls.add(TextEditingController());
      }
      while (_segmentCtrls.length > clamped) {
        _segmentCtrls.removeLast().dispose();
      }
    });
  }

  Future<void> _autoShotList() async {
    setState(() => _autoBusy = true);
    try {
      final shots = await ref
          .read(workshopProvider.notifier)
          .autoShotList(widget.musicAsset, _count);
      if (!mounted) return;
      setState(() {
        for (var i = 0; i < shots.length && i < _segmentCtrls.length; i++) {
          _segmentCtrls[i].text = shots[i];
        }
      });
    } finally {
      if (mounted) setState(() => _autoBusy = false);
    }
  }

  Future<void> _start() async {
    final prompts =
        _segmentCtrls.map((c) => c.text.trim()).where((t) => t.isNotEmpty).toList();
    if (prompts.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('至少填一段分镜提示词（或用自动分镜）')));
      return;
    }
    setState(() => _starting = true);
    final ctl = ref.read(workshopProvider.notifier);
    unawaited(ctl.generateMv(
      musicAsset: widget.musicAsset,
      segmentPrompts: prompts,
      size: _size,
      fps: _fps,
      duration: _duration,
    ));
    if (!mounted) return;
    Navigator.of(context).pop();
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('MV 队列已启动：${prompts.length} 段 × ${_duration}s，'
            '完成后自动合乐成片（视频页签看进度）'),
        duration: const Duration(seconds: 3)));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final music = widget.musicAsset;
    // 5s/段本地 LTX 实测约 114s；其余档按秒数线性折算 + 装配预算。
    final perSeg = (114 * _duration / 5).round();
    final totalMin = (_count * perSeg / 60).ceil();

    return Scaffold(
      appBar: AppBar(
        title: Text('MV 向导 · ${music.name}',
            style: const TextStyle(fontSize: 15)),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
        children: [
          // 母乐信息条。
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerHighest
                  .withValues(alpha: .5),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              children: [
                Icon(Icons.music_note,
                    size: 18, color: theme.colorScheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(music.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 12.5)),
                      if (music.prompt.isNotEmpty)
                        Text(music.prompt,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall
                                ?.copyWith(color: theme.hintColor)),
                    ],
                  ),
                ),
              ],
            ),
          ),
          sectionLabel('分镜参数'),
          Wrap(
            spacing: 16,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('段数', style: theme.textTheme.labelMedium),
                  IconButton(
                      visualDensity: VisualDensity.compact,
                      onPressed: _count > 4 ? () => _setCount(_count - 1) : null,
                      icon: const Icon(Icons.remove_circle_outline, size: 18)),
                  Text('$_count', style: const TextStyle(fontSize: 13)),
                  IconButton(
                      visualDensity: VisualDensity.compact,
                      onPressed: _count < 16 ? () => _setCount(_count + 1) : null,
                      icon: const Icon(Icons.add_circle_outline, size: 18)),
                ],
              ),
              paramDropdown<int>(
                label: '段时长',
                values: kVideoGenDurations,
                value: _duration,
                labelOf: (v) => '${v}s',
                onChanged: (v) => setState(() => _duration = v),
              ),
              paramDropdown<String>(
                label: '尺寸',
                values: kVideoGenSizes,
                value: _size,
                onChanged: (v) => setState(() => _size = v),
              ),
              paramDropdown<int>(
                label: '帧率',
                values: const [8, 16, 24],
                value: _fps,
                labelOf: (v) => '${v}fps',
                onChanged: (v) => setState(() => _fps = v),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              '成片约 ${_count * _duration}s · 预估耗时 ${totalMin} 分钟'
              '（${_duration}s/段实测折算，逐段串行 + 壳端合乐）',
              style: theme.textTheme.labelSmall
                  ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ),
          sectionLabel('分镜清单'),
          Row(
            children: [
              OutlinedButton.icon(
                onPressed: _autoBusy ? null : _autoShotList,
                icon: _autoBusy
                    ? const SizedBox(
                        width: 14, height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.auto_awesome, size: 16),
                label: Text(_autoBusy ? '分镜中…' : '自动分镜'),
              ),
              const SizedBox(width: 8),
              Text('空段跳过；留全部空 = 只出提示词手填',
                  style: theme.textTheme.labelSmall
                      ?.copyWith(color: theme.hintColor)),
            ],
          ),
          for (var i = 0; i < _segmentCtrls.length; i++)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 34,
                    child: Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Text('${i + 1}',
                          style: theme.textTheme.labelMedium
                              ?.copyWith(color: theme.hintColor)),
                    ),
                  ),
                  Expanded(
                    child: TextField(
                      controller: _segmentCtrls[i],
                      minLines: 1,
                      maxLines: 3,
                      style: const TextStyle(fontSize: 12.5),
                      decoration: InputDecoration(
                        isDense: true,
                        border: const OutlineInputBorder(),
                        hintText: '第 ${i + 1} 段画面（自动分镜可覆盖，可手改）',
                        hintStyle: const TextStyle(fontSize: 12),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: _starting ? null : _start,
            icon: const Icon(Icons.music_video_outlined, size: 18),
            label: Text(_starting ? '已入队…' : '开始生成 MV'),
          ),
        ],
      ),
    );
  }
}
