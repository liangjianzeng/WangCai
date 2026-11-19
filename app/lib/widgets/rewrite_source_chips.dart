/// 扩写来源 chip（方案 v2.1 §3.1 UI 触点）：四源 + auto，钉选写 settings；
/// 无 NPU 能力 → localNpu 整档**隐藏**（非置灰）；localNpu 未加载 → 行内
/// 「一键加载」（复用 modelProvider 加载链，互斥预警由加载链自带确认流承担）。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/local_model.dart';
import '../providers/model_provider.dart';
import '../providers/settings_provider.dart';
import '../providers/workshop_provider.dart';
import '../services/prompt_rewrite/rewrite_types.dart';
import '../services/settings_service.dart' show InferenceSettings;

class RewriteSourceChips extends ConsumerWidget {
  /// music | image | video
  final String modality;
  const RewriteSourceChips({super.key, required this.modality});

  String _sourceSetting(InferenceSettings s) {
    switch (modality) {
      case 'music':
        return s.promptRewriteSourceMusic;
      case 'image':
        return s.promptRewriteSourceImage;
      default:
        return s.promptRewriteSourceVideo;
    }
  }

  String _modelSetting(InferenceSettings s) {
    switch (modality) {
      case 'music':
        return s.promptRewriteModelMusic;
      case 'image':
        return s.promptRewriteModelImage;
      default:
        return s.promptRewriteModelVideo;
    }
  }

  /// [device] = 'NPU' | 'CPU'（2026-11-17 用户拍板：工坊本地加载只给
  /// CPU/NPU/API 三个口，GPU 通道物理封死——后端 _route 族过滤兜底）。
  Future<void> _loadLocalNpu(
      BuildContext context, WidgetRef ref, String device) async {
    final s = ref.read(settingsProvider);
    final id = _modelSetting(s);
    final ctl = ref.read(workshopProvider.notifier);
    if (id.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('先在「多模态设置」为该模态扩写选一个本地模型')),
      );
      return;
    }
    final notifier = ref.read(modelManagerProvider.notifier);
    LocalModelConfig? cfg;
    for (final m in s.localModels) {
      if (m.id == id) {
        cfg = m;
        break;
      }
    }
    final ok = cfg != null
        ? await notifier.loadModelByLocalConfig(cfg, device: device)
        : await notifier.loadModel(id);
    if (!context.mounted) return;
    if (!ok) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('本地模型（$device）加载失败（看引擎日志）')),
      );
    }
    await ctl.probeRewriteSources(modality);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.read(settingsProvider);
    final ws = ref.read(workshopProvider);
    final availability = ws.rewriteSources[modality] ?? const {};
    final pinned = _sourceSetting(s);
    final theme = Theme.of(context);

    final kinds = <RewriteSourceKind>[
      RewriteSourceKind.auto,
      if (modality == 'music') RewriteSourceKind.serverNative,
      RewriteSourceKind.loadedLlm,
      // 无 NPU 能力：整档隐藏（§3.1 拍板——非置灰）。
      if (ws.npuCapable) RewriteSourceKind.localNpu,
      RewriteSourceKind.api,
    ];

    return Wrap(
      spacing: 6,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text('扩写来源', style: theme.textTheme.labelSmall?.copyWith(color: theme.hintColor)),
        for (final k in kinds)
          () {
            final selected = pinned == k.name;
            final avail = k == RewriteSourceKind.auto ||
                (availability[k.name] ?? true);
            return ChoiceChip(
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              avatar: Icon(
                avail
                    ? (k == RewriteSourceKind.auto
                        ? Icons.auto_awesome
                        : Icons.bolt)
                    : Icons.error_outline,
                size: 14,
                color: avail ? (selected ? theme.colorScheme.primary : theme.hintColor) : Colors.orange,
              ),
              label: Text(rewriteSourceLabel(k),
                  style: theme.textTheme.labelSmall),
              selected: selected,
              onSelected: (_) {
                ref
                    .read(settingsProvider.notifier)
                    .setPromptRewriteSource(modality, k.name);
                ref.read(workshopProvider.notifier).probeRewriteSources(modality);
              },
            );
          }(),
        // localNpu 钉选但未加载 → 行内双加载键：NPU / CPU（2026-11-17 拍板
        // 「本地加载只给 CPU/NPU/API，不给 GPU」——GPU 系无任何入口，后端
        // _route 族过滤兜底；在飞时双键禁点）。
        if (ws.npuCapable &&
            !ws.localEngineLoaded &&
            pinned == 'localNpu') ...[
          for (final (label, icon, dev) in const [
            ('NPU 加载', Icons.memory, 'NPU'),
            ('CPU 加载', Icons.developer_board, 'CPU'),
          ])
            ActionChip(
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              avatar: Icon(ws.sourcesProbing ? Icons.hourglass_top : icon,
                  size: 14),
              label: Text(label, style: theme.textTheme.labelSmall),
              onPressed: ws.sourcesProbing
                  ? null
                  : () => _loadLocalNpu(context, ref, dev),
            ),
        ],
        if (pinned != 'auto' &&
            pinned.isNotEmpty &&
            pinned != 'serverNative' &&
            availability[pinned] == false)
          Tooltip(
            message: '钉选源当前不可用（不会自动降级；直发照常）',
            child: Icon(Icons.info_outline, size: 14, color: theme.hintColor),
          ),
      ],
    );
  }
}
