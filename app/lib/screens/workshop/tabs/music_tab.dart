/// 音乐工作台页签（creation-workshop-plan §5.2，2026-11-16）。
///
/// 三态化聊天链的工坊形态：描述 →（/format_input 扩写对照，采用/弃用）→
/// 参数面板（thinking/steps 联动是 XL turbo 实测配方 UI 化：thinking=on
/// + steps=8 用户盲听胜出）→ 批量生成（N 首排队，锁 seed 出同 seed 家族）。
/// 生成任务卡内嵌 MusicBubblePlayer（一条信息一个家）+ 发送到聊天。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../providers/settings_provider.dart';
import '../../../providers/workshop_provider.dart';
import '../../../services/asset_store.dart';
import '../../../services/music_gen_service.dart';
import '../../../services/prompt_rewrite/clarify_loop.dart';
import '../../../services/prompt_rewrite/rewrite_types.dart';
import '../../../widgets/music_bubble.dart';
import '../../../widgets/rewrite_source_chips.dart';
import 'common.dart';

class MusicTab extends ConsumerStatefulWidget {
  const MusicTab({super.key});

  @override
  ConsumerState<MusicTab> createState() => _MusicTabState();
}

class _MusicTabState extends ConsumerState<MusicTab> {
  @override
  void initState() {
    super.initState();
    // 进页签探一次扩写源（缺键=未探测才打，避免每次 build 都发探测）。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (ref.read(workshopProvider).rewriteSources['music'] == null) {
        ref.read(workshopProvider.notifier).probeRewriteSources('music');
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(workshopProvider);
    final ctl = ref.read(workshopProvider.notifier);
    final d = state.music;
    final running = state.runningCount(AssetMode.music);
    final densityHint = _lyricsDensityHint(d);
    final s = ref.watch(settingsProvider);
    final theme = Theme.of(context);
    final clarifyPlan = planClarification(
        'music',
        RewriteChannelRequest(
          modality: 'music',
          channels: {
            'caption': d.prompt,
            if (d.lyrics.trim().isNotEmpty) 'lyrics': d.lyrics,
          },
          params: {'duration': d.duration},
        ),
        clarifyModeOf(s.promptClarifyMusic),
        vocabAdditions: s.promptVocabAdditions);
    final showClarify = clarifyPlan.shouldAsk && !d.expanding;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        RewriteSourceChips(modality: 'music'),
        const SizedBox(height: 8),
        labeledField(
          label: '风格描述（口语即可，扩写会补全歌曲蓝图）',
          child: DraftTextField(
            value: d.prompt,
            maxLines: 3,
            minLines: 2,
            hintText: '例：微醺都市民谣，夜晚散步的松弛感',
            onChanged: (v) => ctl.musicEdited(prompt: v),
          ),
        ),
        // ClarifyLoop（默认 auto）：曲风/语言缺口 ≤2 问，chip 一键作答。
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
                                ctl.musicEdited(prompt: '${d.prompt}，$chip'),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        // 2026-11-17 用户拍板布局：扩写是对「风格+歌词」的整体加工，控件
        // 必须排在两个输入字段之后——先写完再动手，不倒着来。
        labeledField(
          label: '歌词（留空 = 纯器乐；扩写会带 [Verse]/[Chorus] 结构标记）',
          child: DraftTextField(
            value: d.lyrics,
            maxLines: 10,
            minLines: 4,
            onChanged: (v) => ctl.musicEdited(lyrics: v),
          ),
        ),
        if (densityHint != null) densityHint,
        Row(
          children: [
            FilledButton.tonalIcon(
              // 在飞禁键：LM 扩写一次 30~120s，连点＝并发压卡全超时
              //（2026-11-16 「扩写生成异常」主根因之一）。
              onPressed:
                  running == 0 && !d.expanding ? () => ctl.expandMusic() : null,
              icon: d.expanding
                  ? const SizedBox(
                      width: 14, height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.auto_awesome, size: 16),
              label: Text(d.expanding ? '扩写中…' : '扩写 / 格式化'),
            ),
            if (d.expandedSource.isNotEmpty && !d.expanding) ...[
              const SizedBox(width: 8),
              Text('用源：${d.expandedSource}',
                  style: theme.textTheme.labelSmall
                      ?.copyWith(color: theme.hintColor)),
            ],
            if (d.expanded != null && !d.expanding) ...[
              const SizedBox(width: 8),
              TextButton(
                  onPressed: () => ctl.updateMusic((m) => m.copyWith(clearExpanded: true)),
                  child: const Text('清除扩写稿')),
            ],
          ],
        ),
        if (d.expanding || d.expanded != null) _ExpansionCard(draft: d, ctl: ctl),
        sectionLabel('参数'),
        Wrap(
          spacing: 16,
          runSpacing: 4,
          children: [
            paramDropdown<int>(
              label: '时长',
              values: kMusicGenDurations,
              value: d.duration,
              labelOf: (v) => v < 60 ? '${v}s' : '${v ~/ 60}min',
              onChanged: (v) => ctl.updateMusic((m) => m.copyWith(duration: v)),
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(
                    width: 56,
                    child: Text('思考', style: TextStyle(fontSize: 12.5))),
                Switch(
                  value: d.thinking,
                  onChanged: (v) => ctl.updateMusic((m) => m.copyWith(thinking: v)),
                ),
              ],
            ),
            paramDropdown<int>(
              label: '步数',
              values: const [4, 8, 12, 16],
              value: d.steps,
              onChanged: (v) => ctl.updateMusic((m) => m.copyWith(steps: v)),
            ),
            // CFG（guidance_scale）：官方质感杠杆——低贴 prompt 但平、
            // 高有细节但易漂；7 = 官方默认（不随请求下发）。
            paramDropdown<double>(
              label: 'CFG',
              values: const [4.0, 5.0, 6.0, 7.0, 8.0, 9.0, 10.0],
              value: d.guidance,
              labelOf: (v) => v.toStringAsFixed(0),
              onChanged: (v) => ctl.updateMusic((m) => m.copyWith(guidance: v)),
            ),
            paramDropdown<int>(
              label: '数量',
              values: const [1, 2, 3, 4],
              value: d.batch,
              onChanged: (v) => ctl.updateMusic((m) => m.copyWith(batch: v)),
            ),
          ],
        ),
        SeedLockRow(
          locked: d.seedLock,
          seed: d.seed,
          onLockChanged: (v) => ctl.updateMusic((m) => m.copyWith(seedLock: v)),
          onSeedChanged: (v) => ctl.updateMusic((m) => m.copyWith(seed: v)),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            FilledButton.icon(
              onPressed: d.prompt.trim().isNotEmpty && running == 0
                  ? () => ctl.generateMusic()
                  : null,
              icon: const Icon(Icons.music_note, size: 18),
              label: Text(running > 0 ? '生成中 $running…' : '生成 ${d.batch} 首'),
            ),
            if (running > 0) ...[
              const SizedBox(width: 8),
              OutlinedButton.icon(
                onPressed: () => ctl.cancel(AssetMode.music),
                icon: const Icon(Icons.stop_circle_outlined, size: 18),
                label: const Text('停止'),
              ),
            ],
          ],
        ),
        sectionLabel('本次任务'),
        for (final j in state.jobs.where((j) => j.mode == AssetMode.music).take(8))
          _MusicJobCard(job: j),
      ],
    );
  }

  /// 歌词密度预警（2026-11-16 用户「开头几句像样，后面完全听不出唱什么」）：
  /// 歌词行数撑不满目标时长时，模型唱完给定内容就进入即兴哼唱段——人声
  /// 糊化几乎必然。估算口径：可唱行（去结构标记/空行）× 5s/行（中文流行
  /// 一行 7~11 字 + 副歌重复的保守均值），估时不足目标 60% 即提示。
  Widget? _lyricsDensityHint(MusicDraft d) {
    final lines = d.lyrics
        .split('\n')
        .where((l) => l.trim().isNotEmpty && !l.trim().startsWith('['))
        .length;
    if (lines == 0) return null; // 空歌词 = 器乐/LM 代写，不唠叨
    final est = (lines * 5.0).round();
    if (est >= d.duration * 0.6) return null;
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.amber.shade100,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          const Icon(Icons.warning_amber_rounded, size: 15, color: Colors.brown),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              '歌词偏少（约 $lines 行 ≈ $est 秒，目标 ${d.duration}s）——模型唱完给定'
              '内容会开始即兴哼唱，后半段人声容易含糊：建议「采用」扩写稿补全结构、'
              '继续加词，或调短时长',
              style: TextStyle(fontSize: 11.5, color: Colors.brown.shade800),
            ),
          ),
        ],
      ),
    );
  }
}

/// 扩写对照卡（聊天确认卡的工坊形态：原话 vs 蓝图，采用写入草稿。
/// 2026-11-16 「显示也有问题」治理：补在飞态、原话对照、歌词全文展开、
/// 失败原因+重试——旧版只有蓝图一段且歌词 8 行截断，无法判断要不要采用）。
class _ExpansionCard extends StatefulWidget {
  const _ExpansionCard({required this.draft, required this.ctl});
  final MusicDraft draft;
  final WorkshopController ctl;

  @override
  State<_ExpansionCard> createState() => _ExpansionCardState();
}

class _ExpansionCardState extends State<_ExpansionCard> {
  bool _originalExpanded = false;
  bool _lyricsExpanded = false;

  @override
  Widget build(BuildContext context) {
    final draft = widget.draft;
    final ctl = widget.ctl;
    final theme = Theme.of(context);
    final e = draft.expanded;

    // ---- 在飞 ----
    if (draft.expanding) {
      return Container(
        margin: const EdgeInsets.symmetric(vertical: 6),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
          borderRadius: BorderRadius.circular(10),
        ),
        child: const Row(
          children: [
            SizedBox(
                width: 14, height: 14,
                child: CircularProgressIndicator(strokeWidth: 2)),
            SizedBox(width: 10),
            Expanded(
              child: Text(
                '服务端 LM 正在写歌曲蓝图（约 30~120 秒；显卡正忙时更久）…',
                style: TextStyle(fontSize: 12),
              ),
            ),
          ],
        ),
      );
    }

    if (e == null) return const SizedBox.shrink();

    // ---- 失败：说清原因，给重试（旧版只说「服务不可用」误导——超时/LM
    // 内部失败都曾被折叠成这一句）----
    if (e.failed) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          children: [
            Expanded(
              child: Text(
                '扩写未成功${e.failReason.isNotEmpty ? '：${e.failReason}' : ''}——'
                '直发生成即可（服务端会现场增强）',
                style: TextStyle(fontSize: 12, color: theme.colorScheme.error),
              ),
            ),
            const SizedBox(width: 8),
            TextButton.icon(
              onPressed: () => ctl.expandMusic(),
              icon: const Icon(Icons.refresh, size: 15),
              label: const Text('重试', style: TextStyle(fontSize: 12)),
            ),
          ],
        ),
      );
    }

    // ---- 成功：原话对照 + 蓝图 + 歌词全文 ----
    final lyricLines = e.lyrics.split('\n').where((l) => l.trim().isNotEmpty).length;
    final lyricsTruncated = lyricLines > 8 && !_lyricsExpanded;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: theme.colorScheme.secondaryContainer.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 原话行（对照用，默认折叠一行——聊天确认卡同款交互）。
          if (e.original.isNotEmpty)
            InkWell(
              onTap: () => setState(() => _originalExpanded = !_originalExpanded),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                      _originalExpanded
                          ? Icons.expand_less
                          : Icons.expand_more,
                      size: 16,
                      color: theme.colorScheme.onSurfaceVariant),
                  const SizedBox(width: 2),
                  Expanded(
                    child: Text(
                      '原话：${e.original}',
                      maxLines: _originalExpanded ? null : 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 11.5,
                          fontStyle: FontStyle.italic,
                          color: theme.colorScheme.onSurfaceVariant),
                    ),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 2),
          Text('扩写蓝图',
              style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: theme.colorScheme.onSecondaryContainer)),
          const SizedBox(height: 4),
          Text(e.prompt, style: const TextStyle(fontSize: 12.5, height: 1.5)),
          if (e.lyrics.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(e.lyrics,
                maxLines: lyricsTruncated ? 8 : null,
                overflow: lyricsTruncated ? TextOverflow.ellipsis : null,
                style: TextStyle(
                    fontSize: 12,
                    height: 1.5,
                    fontFamily: 'monospace',
                    color: theme.colorScheme.onSurfaceVariant)),
            if (lyricLines > 8)
              TextButton(
                style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    minimumSize: const Size(0, 28)),
                onPressed: () => setState(() => _lyricsExpanded = !_lyricsExpanded),
                child: Text(_lyricsExpanded ? '收起歌词' : '展开全文（共 $lyricLines 行）',
                    style: const TextStyle(fontSize: 11.5)),
              ),
          ],
          // 元数据一行（LM 给的 BPM/调性/拍号/语言——采用与否的参考信息）。
          if (e.bpm != null || e.keyScale.isNotEmpty || e.vocalLanguage.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                [
                  if (e.bpm != null) '${e.bpm} BPM',
                  if (e.keyScale.isNotEmpty) e.keyScale,
                  if (e.timeSignature.isNotEmpty) '${e.timeSignature} 拍',
                  if (e.vocalLanguage.isNotEmpty && e.vocalLanguage != 'unknown')
                    e.vocalLanguage,
                  if (e.duration != null) '≈${e.duration}s',
                ].join(' · '),
                style: TextStyle(
                    fontSize: 11, color: theme.colorScheme.onSurfaceVariant),
              ),
            ),
          Row(
            children: [
              FilledButton.tonal(
                style: FilledButton.styleFrom(visualDensity: VisualDensity.compact),
                onPressed: () => ctl.adoptMusicExpansion(),
                child: const Text('采用'),
              ),
              const SizedBox(width: 8),
              TextButton(
                onPressed: () => ctl.updateMusic((m) => m.copyWith(clearExpanded: true)),
                child: const Text('弃用'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _MusicJobCard extends ConsumerWidget {
  const _MusicJobCard({required this.job});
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
                  child: Text(
                    '${job.batchIndex > 1 ? '#${job.batchIndex} ' : ''}${job.prompt}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12.5),
                  ),
                ),
                if (!job.done && !job.failed && !job.cancelled)
                  Text('${job.elapsedSecs(DateTime.now())}s',
                      style: const TextStyle(fontSize: 11.5, color: Colors.grey)),
                if (!job.done && !job.failed && !job.cancelled)
                  const SizedBox(
                      width: 14, height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2)),
              ],
            ),
            if (job.failed)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(job.error ?? '失败',
                    style: TextStyle(fontSize: 12, color: theme.colorScheme.error)),
              ),
            if (job.done && r is MusicGenResult) ...[
              MusicBubblePlayer(path: r.path, meta: r.metaJson()),
              Row(
                children: [
                  TextButton.icon(
                    onPressed: () async {
                      final id = await ctl.sendToChat(AssetEntry(
                        mode: AssetMode.music,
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
                  TextButton.icon(
                    onPressed: () => launchUrl(Uri.file(r.path),
                        mode: LaunchMode.externalApplication),
                    icon: const Icon(Icons.open_in_new, size: 15),
                    label: const Text('打开', style: TextStyle(fontSize: 12)),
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
