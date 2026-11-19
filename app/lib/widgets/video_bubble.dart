/// 工坊视频气泡卡（creation-workshop-plan §2.3，2026-11-16）。
///
/// 渲染条件：assistant 消息 `videoPath != null`（字段仅工坊视频投递写入，
/// 无历史语义冲突，不需要像 audioPath 那样过 genMeta 分流）。
///
/// 形态：缩略占位（无 ffmpeg 抽帧不做真封面，🎬 底 + 时长角标即够认）+
/// 参数摘要 + 动作行「打开 / 另存为 / 在工坊打开」。「打开」走系统默认
/// 播放器（url_launcher externalApplication，桌面/移动通吃）；「在工坊
/// 打开」= 深链回创作工坊并定位画廊（§2.3 双向链的聊天侧一半）。
library;

import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';

import '../screens/workshop/workshop_screen.dart';
import '../services/asset_store.dart';

class VideoBubbleCard extends StatelessWidget {
  const VideoBubbleCard({
    super.key,
    required this.path,
    required this.meta,
  });

  /// 本地视频绝对路径（videogen/YYYYMMDD/vid-*.mp4）。
  final String path;

  /// genMeta Map（sidecar 契约：prompt/model/params{duration,size,fps,seed}）。
  final Map<String, dynamic> meta;

  Map<String, dynamic> get _params =>
      meta['params'] is Map<String, dynamic>
          ? meta['params'] as Map<String, dynamic>
          : const {};

  String get _summary {
    final pr = _params;
    final parts = <String>[];
    final dur = pr['duration'];
    if (dur is num) parts.add('${dur}s');
    final size = pr['size']?.toString();
    if (size != null && size.isNotEmpty) parts.add(size);
    final fps = pr['fps'];
    if (fps is num) parts.add('${fps}fps');
    final seed = pr['seed'];
    if (seed != null) parts.add('seed $seed');
    final model = meta['model']?.toString() ?? '';
    if (model.isNotEmpty) parts.add(model);
    return parts.join(' · ');
  }

  Future<void> _openExternal(BuildContext context) async {
    try {
      final ok = await launchUrl(Uri.file(path),
          mode: LaunchMode.externalApplication);
      if (!ok) throw Exception('no handler');
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('打开失败：没有可用的视频播放器',
                style: TextStyle(color: Colors.white))));
      }
    }
  }

  Future<void> _saveAs(BuildContext context) async {
    try {
      final defaultName = p.basename(path.replaceAll('\\', '/'));
      final dest = await FilePicker.platform.saveFile(
        dialogTitle: '视频另存为',
        fileName: defaultName,
        type: FileType.custom,
        allowedExtensions: const ['mp4', 'mov', 'webm'],
        lockParentWindow: true,
      );
      if (!context.mounted) return;
      if (dest == null || dest.isEmpty) return;
      final src = File(path);
      final dst = File(dest);
      if (src.path != dst.path) {
        await dst.writeAsBytes(await src.readAsBytes(), flush: true);
        if (!context.mounted) return;
      }
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('已保存：$dest',
              style: const TextStyle(color: Colors.white))));
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('另存失败：$e',
                style: const TextStyle(color: Colors.white))));
      }
    }
  }

  void _openInWorkshop(BuildContext context) {
    WorkshopScreen.openWithAsset(
      context,
      AssetEntry(
        mode: AssetMode.video,
        path: path,
        createdAt: DateTime.now(),
        bytes: 0,
        sidecar: meta,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final missing = !File(path).existsSync();
    return Container(
      margin: const EdgeInsets.only(top: 2, bottom: 6),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: missing ? null : () => _openExternal(context),
            child: Container(
              width: 260,
              height: 146,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHigh,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(
                missing ? Icons.broken_image_outlined : Icons.movie_outlined,
                size: 42,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            meta['prompt']?.toString() ?? '',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
                fontSize: 12.5, color: theme.colorScheme.onSurfaceVariant),
          ),
          if (_summary.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(_summary,
                  style: TextStyle(
                      fontSize: 11,
                      color: theme.colorScheme.onSurfaceVariant)),
            ),
          const SizedBox(height: 2),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextButton.icon(
                onPressed: missing ? null : () => _openExternal(context),
                icon: const Icon(Icons.play_arrow, size: 16),
                label: const Text('打开', style: TextStyle(fontSize: 12)),
              ),
              TextButton.icon(
                onPressed: missing ? null : () => _saveAs(context),
                icon: const Icon(Icons.download, size: 16),
                label: const Text('另存为', style: TextStyle(fontSize: 12)),
              ),
              TextButton.icon(
                onPressed: () => _openInWorkshop(context),
                icon: const Icon(Icons.tune, size: 16),
                label: const Text('在工坊打开', style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
