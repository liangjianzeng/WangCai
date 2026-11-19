/// 视频工作台页签（creation-workshop-plan §5.1/§5.2，2026-11-16）。
///
/// t2v/i2v 双模式：i2v 首帧从画廊图像资产选（不引入文件选择器——工坊
/// 语义下首帧多半就是刚生的图，画廊即真源）。模型/端点选择在设置页
/// （workshopVideoModel 含 `api:` 网关兜底档），本页只显当前档名。
/// 异步三步任务（release_task→query_result）耗时分钟级：任务卡常驻
/// 进度行，取消走 service cancelActive。
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../providers/settings_provider.dart';
import '../../../providers/workshop_provider.dart';
import '../../../services/asset_store.dart';
import '../../../services/prompt_rewrite/clarify_loop.dart';
import '../../../services/prompt_rewrite/rewrite_types.dart';
import '../../../services/video_gen_service.dart';
import '../../../widgets/asset_picker.dart';
import '../../../widgets/rewrite_source_chips.dart';
import '../mv_wizard_screen.dart';
import 'common.dart';

class VideoTab extends ConsumerStatefulWidget {
  const VideoTab({super.key});

  @override
  ConsumerState<VideoTab> createState() => _VideoTabState();
}

class _VideoTabState extends ConsumerState<VideoTab> {
  @override
  void initState() {
    super.initState();
    // 进页签探一次扩写源（缺键=未探测才打，避免每次 build 都发探测）。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (ref.read(workshopProvider).rewriteSources['video'] == null) {
        ref.read(workshopProvider.notifier).probeRewriteSources('video');
      }
    });
  }

  Future<void> _pickFirstFrame(WorkshopController ctl) async {
    final a = await showAssetPicker(context, ref,
        mode: AssetMode.image,
        title: '选首帧图像（i2v）',
        emptyHint: '画廊还没有图像——先去图像页签生成一张');
    if (a != null) {
      ctl.updateVideo((v) => v.copyWith(i2v: true, imagePath: a.path));
    }
  }

  Future<void> _pickBgm(WorkshopController ctl) async {
    final a = await showAssetPicker(context, ref,
        mode: AssetMode.music,
        title: '选配乐（成片壳端合成）',
        emptyHint: '画廊还没有音乐——先去音乐页签生成一首');
    if (a != null) {
      ctl.updateVideo((v) =>
          v.copyWith(bgmPath: a.path, bgmName: a.name));
    }
  }

  Future<void> _openMvWizard(WorkshopController ctl) async {
    // 从视频页签发起 MV：先选母乐（画廊音乐资产）。
    final a = await showAssetPicker(context, ref,
        mode: AssetMode.music,
        title: '选一首音乐做 MV',
        emptyHint: '画廊还没有音乐——先去音乐页签生成一首');
    if (a == null || !mounted) return;
    await Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => MvWizardScreen(musicAsset: a)));
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(workshopProvider);
    final ctl = ref.read(workshopProvider.notifier);
    final d = state.video;
    final running = state.runningCount(AssetMode.video);
    final s = ref.watch(settingsProvider);
    final theme = Theme.of(context);
    final clarifyPlan = planClarification(
        'video',
        RewriteChannelRequest(
            modality: 'video', channels: {'scene': d.prompt}),
        clarifyModeOf(s.promptClarifyVideo),
        vocabAdditions: s.promptVocabAdditions);
    final showClarify = clarifyPlan.shouldAsk && !d.expanding;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        RewriteSourceChips(modality: 'video'),
        const SizedBox(height: 8),
        SegmentedButton<bool>(
          segments: const [
            ButtonSegment(value: false, label: Text('文生视频')),
            ButtonSegment(value: true, label: Text('图生视频')),
          ],
          selected: {d.i2v},
          onSelectionChanged: (sel) =>
              ctl.updateVideo((v) => v.copyWith(i2v: sel.first)),
        ),
        const SizedBox(height: 10),
        labeledField(
          label: '提示词',
          child: DraftTextField(
            value: d.prompt,
            maxLines: 4,
            minLines: 2,
            hintText: '例：柴犬在樱花树下打盹，镜头缓慢推近，微风吹落花瓣',
            onChanged: (v) => ctl.videoEdited(prompt: v),
          ),
        ),
        // ClarifyLoop（默认 auto）：缺口 ≤2 问，chip 一键作答，可跳过。
        if (showClarify)
          Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 4),
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerHighest
                  .withValues(alpha: .5),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('先补两句（可直接生成跳过）',
                    style: theme.textTheme.labelMedium
                        ?.copyWith(color: theme.hintColor)),
                for (final q in clarifyPlan.questions)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(q.text, style: const TextStyle(fontSize: 12)),
                        for (final chip in q.chips)
                          ActionChip(
                            visualDensity: VisualDensity.compact,
                            materialTapTargetSize:
                                MaterialTapTargetSize.shrinkWrap,
                            label: Text(chip,
                                style: const TextStyle(fontSize: 11)),
                            onPressed: () =>
                                ctl.videoEdited(prompt: '${d.prompt}，$chip'),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        // 扩写回路（v2.1：scene/motion/camera 三通道，i2v 主体不改）。
        Row(
          children: [
            OutlinedButton.icon(
              onPressed: d.prompt.trim().isEmpty || d.expanding
                  ? null
                  : () => ctl.expandVideo(),
              icon: d.expanding
                  ? const SizedBox(
                      width: 14, height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.auto_awesome, size: 16),
              label: Text(d.expanding ? '扩写中…' : '扩写画面'),
            ),
            if (d.expandedSource.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(left: 8),
                child: Text('用源：${d.expandedSource}',
                    style: theme.textTheme.labelSmall
                        ?.copyWith(color: theme.hintColor)),
              ),
            if (d.expandedFailReason.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(left: 8),
                child: Text(d.expandedFailReason,
                    style: theme.textTheme.labelSmall
                        ?.copyWith(color: Colors.orange)),
              ),
          ],
        ),
        if (d.expanded != null) ..._expandedEditor(context, ctl, d, theme),
        if (d.i2v) ...[
          labeledField(
            label: '首帧图像（从画廊选）',
            child: Row(
              children: [
                SizedBox(
                  width: 96,
                  height: 72,
                  child: d.imagePath.isEmpty
                      ? Container(
                          decoration: BoxDecoration(
                            border: Border.all(color: Colors.grey.shade400),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: const Icon(Icons.add_a_photo_outlined, size: 22))
                      : ClipRRect(
                          borderRadius: BorderRadius.circular(6),
                          child: Image.file(File(d.imagePath),
                              fit: BoxFit.cover,
                              errorBuilder: (_, __, ___) =>
                                  const Center(child: Icon(Icons.broken_image_outlined))),
                        ),
                ),
                const SizedBox(width: 10),
                TextButton.icon(
                  onPressed: () => _pickFirstFrame(ctl),
                  icon: const Icon(Icons.photo_library_outlined, size: 16),
                  label: const Text('从画廊选'),
                ),
                if (d.imagePath.isNotEmpty)
                  TextButton(
                      onPressed: () =>
                          ctl.updateVideo((v) => v.copyWith(clearImage: true)),
                      child: const Text('移除')),
              ],
            ),
          ),
        ],
        // BGM 配乐位（音乐资产复用；壳端 ffmpeg mux——§5.1）。
        labeledField(
          label: '配乐 BGM（可选）',
          child: Row(
            children: [
              Icon(Icons.music_note,
                  size: 15,
                  color: d.bgmPath.isEmpty ? theme.hintColor : theme.colorScheme.primary),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  d.bgmPath.isEmpty ? '不成乐' : d.bgmName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12.5),
                ),
              ),
              TextButton.icon(
                onPressed: () => _pickBgm(ctl),
                icon: const Icon(Icons.photo_library_outlined, size: 16),
                label: const Text('从画廊选'),
              ),
              if (d.bgmPath.isNotEmpty)
                TextButton(
                    onPressed: () =>
                        ctl.updateVideo((v) => v.copyWith(clearBgm: true)),
                    child: const Text('移除')),
            ],
          ),
        ),
        sectionLabel('参数'),
        Wrap(
          spacing: 16,
          runSpacing: 4,
          children: [
            paramDropdown<int>(
              label: '时长',
              values: kVideoGenDurations,
              value: d.duration,
              labelOf: (v) => '${v}s',
              onChanged: (v) => ctl.updateVideo((m) => m.copyWith(duration: v)),
            ),
            paramDropdown<String>(
              label: '尺寸',
              values: kVideoGenSizes,
              value: d.size,
              onChanged: (v) => ctl.updateVideo((m) => m.copyWith(size: v)),
            ),
            paramDropdown<int>(
              label: '帧率',
              values: const [8, 16, 24],
              value: d.fps,
              labelOf: (v) => '${v}fps',
              onChanged: (v) => ctl.updateVideo((m) => m.copyWith(fps: v)),
            ),
          ],
        ),
        SeedLockRow(
          locked: d.seedLock,
          seed: d.seed,
          onLockChanged: (v) => ctl.updateVideo((m) => m.copyWith(seedLock: v)),
          onSeedChanged: (v) => ctl.updateVideo((m) => m.copyWith(seed: v)),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(
            '引擎档位：${s.workshopVideoModel.isEmpty ? '未配置' : s.workshopVideoModel}'
            '${s.workshopVideoModel.startsWith('api:') ? '（网关兜底）' : '（本地壳 :8901）'}'
            ' · 模型/端点在工坊「多模态设置」配置',
            style: TextStyle(fontSize: 11.5, color: theme.colorScheme.onSurfaceVariant),
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            FilledButton.icon(
              onPressed: d.prompt.trim().isNotEmpty && running == 0 &&
                      (!d.i2v || d.imagePath.isNotEmpty)
                  ? () => ctl.generateVideo()
                  : null,
              icon: const Icon(Icons.movie_creation_outlined, size: 18),
              label: Text(running > 0 ? '渲染中…' : '生成视频'),
            ),
            const SizedBox(width: 8),
            OutlinedButton.icon(
              onPressed: () => _openMvWizard(ctl),
              icon: const Icon(Icons.music_video_outlined, size: 18),
              label: const Text('生成 MV'),
            ),
            if (running > 0) ...[
              const SizedBox(width: 8),
              OutlinedButton.icon(
                onPressed: () => ctl.cancel(AssetMode.video),
                icon: const Icon(Icons.stop_circle_outlined, size: 18),
                label: const Text('停止'),
              ),
            ],
          ],
        ),
        sectionLabel('本次任务'),
        for (final j in state.jobs.where((j) => j.mode == AssetMode.video).take(6))
          _VideoJobCard(job: j),
      ],
    );
  }

  List<Widget> _expandedEditor(BuildContext context, WorkshopController ctl,
      VideoDraft d, ThemeData theme) {
    final e = (d.expanded as Map<String, String>);
    return [
      Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Text('扩写稿（scene / motion / camera）',
            style: theme.textTheme.labelMedium
                ?.copyWith(color: theme.colorScheme.primary)),
      ),
      for (final key in const ['scene', 'motion', 'camera'])
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                  width: 56,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(_channelCn(key),
                        style: theme.textTheme.labelSmall),
                  )),
              Expanded(
                child: TextField(
                  controller: _controllers.putIfAbsent(
                      key, () => TextEditingController(text: e[key] ?? '')),
                  minLines: 1,
                  maxLines: 3,
                  style: const TextStyle(fontSize: 12.5),
                  decoration: const InputDecoration(
                      isDense: true, border: OutlineInputBorder()),
                  onChanged: (v) {
                    final cur = Map<String, String>.from(
                        ref.read(workshopProvider).video.expanded ?? const {});
                    cur[key] = v;
                    ref.read(workshopProvider.notifier).updateVideo(
                        (x) => x.copyWith(expanded: cur));
                  },
                ),
              ),
            ],
          ),
        ),
      Row(
        children: [
          FilledButton.tonalIcon(
            onPressed: () => ctl.adoptVideoExpansion(),
            icon: const Icon(Icons.done_all, size: 16),
            label: const Text('采用（并入提示词）',
                style: TextStyle(fontSize: 12.5)),
          ),
          const SizedBox(width: 8),
          TextButton(
              onPressed: () =>
                  ctl.updateVideo((v) => v.copyWith(clearExpanded: true)),
              child: const Text('弃稿', style: TextStyle(fontSize: 12.5))),
          if (d.expandedAdopted)
            Text('已采用',
                style: theme.textTheme.labelSmall
                    ?.copyWith(color: theme.colorScheme.primary)),
        ],
      ),
    ];
  }

  static String _channelCn(String k) {
    switch (k) {
      case 'scene':
        return '场景';
      case 'motion':
        return '运动';
      case 'camera':
        return '运镜';
      default:
        return k;
    }
  }

  /// 通道编辑 controller 常驻（受控回写不打断光标——DraftTextField 同纪律）。
  final Map<String, TextEditingController> _controllers = {};

  @override
  void dispose() {
    for (final c in _controllers.values) {
      c.dispose();
    }
    super.dispose();
  }
}

class _VideoJobCard extends ConsumerWidget {
  const _VideoJobCard({required this.job});
  final WorkshopJob job;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final ctl = ref.read(workshopProvider.notifier);
    final r = job.result;
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(job.prompt,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12.5)),
                ),
                if (!job.done && !job.failed && !job.cancelled) ...[
                  Text('${job.elapsedSecs(DateTime.now())}s（分钟级，可切页签）',
                      style: const TextStyle(fontSize: 11.5, color: Colors.grey)),
                  const SizedBox(
                      width: 14, height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2)),
                ],
              ],
            ),
            if (job.failed)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(job.error ?? '失败',
                    style: TextStyle(fontSize: 12, color: theme.colorScheme.error)),
              ),
            if (job.done && r is VideoGenResult) ...[
              const SizedBox(height: 4),
              InkWell(
                onTap: () => launchUrl(Uri.file(r.path),
                    mode: LaunchMode.externalApplication),
                child: Container(
                  height: 130,
                  alignment: Alignment.center,
                  color: Colors.black12,
                  child: const Icon(Icons.play_circle_outline, size: 40),
                ),
              ),
              Row(
                children: [
                  TextButton.icon(
                    onPressed: () async {
                      final id = await ctl.sendToChat(AssetEntry(
                        mode: AssetMode.video,
                        path: r.path,
                        createdAt: DateTime.now(),
                        bytes: 0,
                        sidecar: r.metaJson(),
                      ));
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                            content: Text(id.isEmpty ? '发送失败：无可用会话' : '已发送到聊天'),
                            duration: const Duration(seconds: 2)));
                      }
                    },
                    icon: const Icon(Icons.send, size: 15),
                    label: const Text('发送到聊天', style: TextStyle(fontSize: 12)),
                  ),
                  Text(
                    '${r.duration}s · ${r.size} · ${r.fps}fps · seed ${r.seed}',
                    style: TextStyle(
                        fontSize: 11, color: theme.colorScheme.onSurfaceVariant),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
