/// 图像工作台页签（creation-workshop-plan §5.2，2026-11-16）。
///
/// 聊天确认流的工坊形态：提示词 →（app 侧扩写对照，采用/弃用）→ 参数
/// （尺寸/负面词/seed/数量）→ 批量生成（service n 参数一次 N 张）。
/// 扩写失败不阻塞（直发生成——聊天确认卡同源降级纪律）。
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../providers/settings_provider.dart';
import '../../../providers/workshop_provider.dart';
import '../../../services/asset_store.dart';
import '../../../services/image_gen_service.dart';
import '../../../services/prompt_rewrite/clarify_loop.dart';
import '../../../services/prompt_rewrite/rewrite_types.dart';
import '../../../widgets/rewrite_source_chips.dart';
import 'common.dart';

class ImageTab extends ConsumerStatefulWidget {
  const ImageTab({super.key});

  @override
  ConsumerState<ImageTab> createState() => _ImageTabState();
}

class _ImageTabState extends ConsumerState<ImageTab> {
  @override
  void initState() {
    super.initState();
    // 进页签探一次扩写源（缺键=未探测才打，避免每次 build 都发探测）。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (ref.read(workshopProvider).rewriteSources['image'] == null) {
        ref.read(workshopProvider.notifier).probeRewriteSources('image');
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(workshopProvider);
    final ctl = ref.read(workshopProvider.notifier);
    final d = state.image;
    final running = state.runningCount(AssetMode.image);
    final s = ref.watch(settingsProvider);
    final theme = Theme.of(context);
    final clarifyPlan = planClarification(
        'image',
        RewriteChannelRequest(
            modality: 'image', channels: {'description': d.prompt}),
        clarifyModeOf(s.promptClarifyImage),
        vocabAdditions: s.promptVocabAdditions);
    final showClarify = clarifyPlan.shouldAsk;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        RewriteSourceChips(modality: 'image'),
        const SizedBox(height: 8),
        labeledField(
          label: '提示词',
          child: DraftTextField(
            value: d.prompt,
            maxLines: 4,
            minLines: 2,
            hintText: '例：赛博朋克机械猫，霓虹雨夜，电影感光影',
            onChanged: (v) => ctl.imageEdited(prompt: v),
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
                                ctl.imageEdited(prompt: '${d.prompt}，$chip'),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        Row(
          children: [
            FilledButton.tonalIcon(
              onPressed: running == 0 ? () => ctl.rewriteImage() : null,
              icon: const Icon(Icons.auto_awesome, size: 16),
              label: const Text('扩写提示词'),
            ),
            const SizedBox(width: 8),
            OutlinedButton.icon(
              onPressed: running == 0 ? () => ctl.rewriteImageAlt() : null,
              icon: const Icon(Icons.compare_arrows, size: 16),
              label: const Text('出两版选 1'),
            ),
            if (d.rewrittenSource.isNotEmpty) ...[
              const SizedBox(width: 8),
              Text('用源：${d.rewrittenSource}',
                  style: theme.textTheme.labelSmall
                      ?.copyWith(color: theme.hintColor)),
            ],
            if (d.rewritten != null) ...[
              const SizedBox(width: 8),
              TextButton(
                  onPressed: () => ctl.updateImage((m) => m.copyWith(clearRewritten: true)),
                  child: const Text('清除扩写稿')),
            ],
          ],
        ),
        if (d.rewritten != null) _RewriteCard(draft: d, ctl: ctl),
        labeledField(
          label: '负面提示词（可空）',
          child: DraftTextField(
            value: d.negative,
            maxLines: 2,
            minLines: 1,
            hintText: '例：模糊、畸变、多余手指',
            onChanged: (v) => ctl.updateImage((m) => m.copyWith(negative: v)),
          ),
        ),
        sectionLabel('参数'),
        Wrap(
          spacing: 16,
          runSpacing: 4,
          children: [
            paramDropdown<String>(
              label: '尺寸',
              values: kImageGenSizes,
              value: d.size,
              onChanged: (v) => ctl.updateImage((m) => m.copyWith(size: v)),
            ),
            paramDropdown<int>(
              label: '数量',
              values: const [1, 2, 3, 4],
              value: d.batch,
              onChanged: (v) => ctl.updateImage((m) => m.copyWith(batch: v)),
            ),
          ],
        ),
        SeedLockRow(
          locked: d.seedLock,
          seed: d.seed,
          onLockChanged: (v) => ctl.updateImage((m) => m.copyWith(seedLock: v)),
          onSeedChanged: (v) => ctl.updateImage((m) => m.copyWith(seed: v)),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            FilledButton.icon(
              onPressed: d.prompt.trim().isNotEmpty && running == 0
                  ? () => ctl.generateImage()
                  : null,
              icon: const Icon(Icons.image, size: 18),
              label: Text(running > 0 ? '生成中…' : '生成 ${d.batch} 张'),
            ),
            if (running > 0) ...[
              const SizedBox(width: 8),
              OutlinedButton.icon(
                onPressed: () => ctl.cancel(AssetMode.image),
                icon: const Icon(Icons.stop_circle_outlined, size: 18),
                label: const Text('停止'),
              ),
            ],
          ],
        ),
        sectionLabel('本次任务'),
        for (final j in state.jobs.where((j) => j.mode == AssetMode.image).take(6))
          _ImageJobCard(job: j),
      ],
    );
  }
}

class _RewriteCard extends StatelessWidget {
  const _RewriteCard({required this.draft, required this.ctl});
  final ImageDraft draft;
  final WorkshopController ctl;

  static Widget _panel({
    required ThemeData theme,
    required String title,
    required String text,
    required VoidCallback onAdopt,
  }) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: theme.colorScheme.secondaryContainer.withValues(alpha: 0.35),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title,
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: theme.colorScheme.onSecondaryContainer)),
            const SizedBox(height: 4),
            Flexible(
              child: SingleChildScrollView(
                child: Text(text,
                    style: const TextStyle(fontSize: 12.5, height: 1.5)),
              ),
            ),
            const SizedBox(height: 6),
            FilledButton.tonal(
              style: FilledButton.styleFrom(visualDensity: VisualDensity.compact),
              onPressed: onAdopt,
              child: const Text('采用'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final r = draft.rewritten!;
    final theme = Theme.of(context);
    if (r.failed || r.rewritten.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Text('扩写模型不可用——直发生成即可',
            style: TextStyle(fontSize: 12, color: theme.colorScheme.error)),
      );
    }
    final alt = draft.rewrittenAlt;
    final showAlt = alt != null && !alt.failed && alt.rewritten.isNotEmpty;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _panel(
                theme: theme,
                title: '扩写稿 A',
                text: r.rewritten,
                onAdopt: () => ctl.adoptImageRewrite(),
              ),
              if (showAlt) ...[
                const SizedBox(width: 8),
                _panel(
                  theme: theme,
                  title: '扩写稿 B',
                  text: alt.rewritten,
                  onAdopt: () => ctl.adoptImageRewrite(useAlt: true),
                ),
              ],
            ],
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: () =>
                  ctl.updateImage((m) => m.copyWith(clearRewritten: true)),
              child: const Text('弃用'),
            ),
          ),
        ],
      ),
    );
  }
}

class _ImageJobCard extends ConsumerWidget {
  const _ImageJobCard({required this.job});
  final WorkshopJob job;

  Future<void> _send(WidgetRef ref, BuildContext context, ImageGenResult r) async {
    final ctl = ref.read(workshopProvider.notifier);
    for (final path in r.paths) {
      await ctl.sendToChat(AssetEntry(
        mode: AssetMode.image,
        path: path,
        createdAt: DateTime.now(),
        bytes: 0,
        sidecar: {
          'mode': 'image',
          'prompt': job.prompt,
          'params': {'size': r.size, 'seed': r.seed},
          'source': 'workshop',
        },
      ));
    }
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('已发送到聊天'), duration: Duration(seconds: 2)));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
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
                  Text('${job.elapsedSecs(DateTime.now())}s',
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
            if (job.done && r is ImageGenResult) ...[
              SizedBox(
                height: 180,
                child: Row(
                  children: [
                    for (final path in r.paths)
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.only(right: 4),
                          child: InkWell(
                            onTap: () => launchUrl(Uri.file(path),
                                mode: LaunchMode.externalApplication),
                            child: Image.file(File(path),
                                fit: BoxFit.cover,
                                errorBuilder: (_, __, ___) =>
                                    const Center(child: Icon(Icons.broken_image_outlined))),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              Row(
                children: [
                  TextButton.icon(
                    onPressed: () => _send(ref, context, r),
                    icon: const Icon(Icons.send, size: 15),
                    label: const Text('发送到聊天', style: TextStyle(fontSize: 12)),
                  ),
                  Text(
                    '${r.size} · seed ${r.seed} · ${(r.ms / 1000).toStringAsFixed(1)}s',
                    style: TextStyle(fontSize: 11, color: theme.colorScheme.onSurfaceVariant),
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
