/// 引擎状态条（creation-workshop-plan §3.2/§5.3，2026-11-16）。
///
/// 三枚芯片（音乐 :8900 / 图像 :8899 / 视频 :8901）：灰=离线、黄=可达未
/// 就绪（imagegen model_status loading / musicgen models_initialized=false）、
/// 绿=就绪（tooltip 带 loadedModel/message 原文）。探测判据收口在
/// WorkshopController.probeEngines，本件只渲染。
///
/// 16GB 单卡互斥预警（≥2 引擎 reachable）→ 黄底提示行：显存账在
/// tools/*/README 互斥矩阵，UI 只提醒不拦停（错峰是用户的调度权）。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/workshop_provider.dart';
import '../../services/asset_store.dart';

class EngineBar extends ConsumerWidget {
  const EngineBar({super.key});

  // Material 图标词汇（2026-11-16 风格融合：与工坊页签/画廊过滤 chip
  // 同一套图标，emoji 退役）。
  static const Map<AssetMode, (IconData, String)> _labels = {
    AssetMode.music: (Icons.music_note, '音乐 :8900'),
    AssetMode.image: (Icons.palette_outlined, '图像 :8899'),
    AssetMode.video: (Icons.movie_outlined, '视频 :8901'),
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(workshopProvider);
    final ctl = ref.read(workshopProvider.notifier);
    final theme = Theme.of(context);
    final online = state.engines.values.where((e) => e.reachable).length;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          color: theme.colorScheme.surfaceContainerLow,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Row(
            children: [
              // 窄屏（手机 <400 逻辑像素）三芯片+刷新装不下——芯片区横向滚
              // （2026-11-16 widget 冒烟实锤 135px 溢出）。
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final m in AssetMode.values) ...[
                        _EngineChip(
                            mode: m, status: state.engines[m] ?? EngineStatus.offline),
                        const SizedBox(width: 10),
                      ],
                    ],
                  ),
                ),
              ),
              IconButton(
                tooltip: '重新探测',
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.refresh, size: 18),
                onPressed: () => ctl.probeEngines(),
              ),
            ],
          ),
        ),
        if (online >= 2)
          Container(
            width: double.infinity,
            color: Colors.amber.shade100,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            child: Text(
              '⚠️ $online 个引擎同时在卡——16GB 单卡显存互斥，生图/生曲/生视频建议错峰'
              '（各引擎显存账见 tools/*/README 互斥矩阵）',
              style: TextStyle(fontSize: 11.5, color: Colors.brown.shade800),
            ),
          ),
      ],
    );
  }
}

class _EngineChip extends StatelessWidget {
  const _EngineChip({required this.mode, required this.status});
  final AssetMode mode;
  final EngineStatus status;

  @override
  Widget build(BuildContext context) {
    final (modeIcon, label) = EngineBar._labels[mode]!;
    final Color dot = !status.reachable
        ? Colors.grey
        : (status.ready ? Colors.green : Colors.amber);
    final tip = '${status.reachable ? (status.ready ? '就绪' : '启动/装载中') : '离线'}'
        '${status.loadedModel.isNotEmpty ? '\n模型：${status.loadedModel}' : ''}'
        '${status.message.isNotEmpty ? '\n${status.message}' : ''}';
    return Tooltip(
      message: tip,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: dot.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: dot.withValues(alpha: 0.5)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.circle, size: 8, color: dot),
            const SizedBox(width: 5),
            Icon(modeIcon, size: 13),
            const SizedBox(width: 4),
            Text(label, style: const TextStyle(fontSize: 12)),
          ],
        ),
      ),
    );
  }
}
