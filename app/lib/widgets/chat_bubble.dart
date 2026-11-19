import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/chat_message.dart';
import '../providers/settings_provider.dart' show settingsProvider;
import '../services/share_service.dart';
import '../tts/edge_tts_service.dart' show EdgeTtsService;
import 'image_actions.dart';
import 'image_preview.dart';
import 'music_bubble.dart';
import 'video_bubble.dart';
import 'todo_card.dart';
import 'context_menu_region.dart';

/// 消息的 TTS 播放按钮是否正控当前这场播报（决定图标显示停止态、点按即停）。
///
/// 播报有两路 key：本按钮/手动试听用 `content.hashCode`，自动播报用会话级
/// `auto-$conversationId`——两者不同。任一命中 = 本按钮正控这场：图标改停止、
/// 点按调用 stop()；否则起播本条。漏判这层就是「自动播报时按钮不变停止态、
/// 点了反而重播」的根因（2026-10 修复）。纯函数，单测钉死。
bool isThisMessagePlaying(String? playing, String messageKey, String? conversationId) {
  if (playing == null) return false;
  if (playing == messageKey) return true;
  return conversationId != null && playing == 'auto-$conversationId';
}

class ChatBubble extends StatelessWidget {
  final String role; // 'user' or 'assistant' or 'system'
  final String content;
  final DateTime timestamp;
  final bool isStreaming;

  /// 页脚（时间/stats/复制/分享/TTS）是否随本气泡渲染。智能体回合把
  /// 页脚集中到回合尾动作区（一条信息一个家，DSH TurnTail 形态），
  /// 传 false 抑制；普通聊天/用户消息保持默认 true。
  final bool showFooter;
  final String? imagePath;
  final List<String>? imagePaths;
  final List<String>? attachments;
  final String? audioPath;

  /// 工坊视频资产路径（仅工坊投递写入，无历史语义冲突；非空即渲染
  /// [VideoBubbleCard]，genMeta 提供参数摘要与深链数据）。
  final String? videoPath;
  final InferenceStats? inferenceStats;

  /// 消息 genMeta 原文（音乐气泡分流判据：kind=='music' → [MusicBubblePlayer]；
  /// null/脏 JSON → audioPath 走既有语音标记渲染，向后兼容老消息）。
  final String? genMeta;

  /// 本气泡所属会话 id（普通聊天/用户消息带，智能体回合气泡通常 null）。
  ///
  /// 用于识别「本会话自动播报」：自动播报用 key `auto-$conversationId`，
  /// 与按钮自用的 `content.hashCode` 不同；不带会话 id 时按钮无法判断当前
  /// 出声是不是在播自己，图标就不改停止态、点按也会重新播（二次播放 bug）。
  final String? conversationId;

  /// 从此气泡分叉（v0.0.4.1 DSH MessageIconActions Branch 同位）：
  /// null = 不提供（工具/思考/流式中等场景）。
  final VoidCallback? onBranch;

  const ChatBubble({
    super.key,
    required this.role,
    required this.content,
    required this.timestamp,
    this.isStreaming = false,
    this.showFooter = true,
    this.imagePath,
    this.imagePaths,
    this.attachments,
    this.audioPath,
    this.videoPath,
    this.inferenceStats,
    this.genMeta,
    this.conversationId,
    this.onBranch,
  });

  bool get _isUser => role == 'user';

  /// 工具活动消息（🔧 前缀，智能体模式工具轮）。
  bool get _isToolActivity => !_isUser && content.startsWith('🔧');

  /// 音乐消息（genMeta.kind=='music'；audioPath 与语音回复共用字段，
  /// 分流必须在 genMeta——脏 JSON 一律按非音乐处理）。
  bool get _isMusicMessage {
    final g = genMeta;
    if (g == null || g.isEmpty) return false;
    try {
      final j = jsonDecode(g);
      return j is Map && j['kind'] == 'music';
    } catch (_) {
      return false;
    }
  }

  /// 音乐消息的 genMeta Map（脏 JSON 回空表；仅 _isMusicMessage 真时消费）。
  Map<String, dynamic> get _musicMeta {
    try {
      final j = jsonDecode(genMeta ?? '');
      if (j is Map<String, dynamic>) return j;
    } catch (_) {}
    return const {};
  }

  /// 工坊视频气泡的 genMeta Map（脏 JSON 回空表）。
  Map<String, dynamic> get _videoMeta {
    try {
      final j = jsonDecode(genMeta ?? '');
      if (j is Map<String, dynamic>) return j;
    } catch (_) {}
    return const {};
  }

  /// 可播报：assistant 普通文本回答（排除工具活动/思考存档/待办卡/计划卡/
  /// 音乐消息——音乐有自己的播放器，TTS 读摘要没有意义）。
  bool get _canSpeak =>
      !_isUser &&
      !isStreaming &&
      content.length > 1 &&
      !_isMusicMessage &&
      !content.startsWith('🔧') &&
      !content.startsWith('💭') &&
      !content.startsWith('☑') &&
      !content.startsWith('📋') &&
      !content.startsWith('🔔');

  /// 思考中占位（内容为空 + 流式中 → 显示「思考中…」指示器）。
  bool get _isThinkingPlaceholder => !_isUser && isStreaming && content.isEmpty;

  /// 消息携带的展示图片（生图/多图上传，过滤空串；null = 无图）。动作行
  /// 图标与右键菜单用它决定「复制图片/另存图片」是否出现。
  List<String>? get _visibleImages {
    final src = (imagePaths != null && imagePaths!.isNotEmpty)
        ? imagePaths
        : (imagePath != null && imagePath!.isNotEmpty ? [imagePath!] : null);
    if (src == null) return null;
    final filtered = src.where((p) => p.isNotEmpty).toList();
    return filtered.isEmpty ? null : filtered;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // 用户气泡定值（设计稿）：不随 M3 明暗档漂移——浅色饱和紫+白字，
    // 暗色亮紫+深字（primary 在暗色档是浅淡紫，和设计稿差一截）。
    final bool dark = theme.brightness == Brightness.dark;
    final Color userBubbleColor =
        dark ? const Color(0xFF9B8CFF) : const Color(0xFF6D4FE0);
    final Color userBubbleFg = dark ? Colors.black87 : Colors.white;
    // v0.0.4 Phase 3：右键复制全文（桌面件；纯文本卡片才有意义，工具活动/
    // 思考存档等特殊卡不加）。SelectionArea 内部文本选择菜单不受影响。
    final Widget body = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: Row(
        mainAxisAlignment:
            _isUser ? MainAxisAlignment.end : MainAxisAlignment.start,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Flexible(
            child: Column(
              crossAxisAlignment:
                  _isUser ? CrossAxisAlignment.end : CrossAxisAlignment.start,
              children: [
                // DSH 参考形态（2026-10-25）：助手消息**无气泡**——markdown
                // 直接铺在画布上（去头像同时去掉灰底框，阅读面不缩水）；
                // 用户消息右对齐圆角 22 气泡（DSH bubble r22）。工具活动
                // 消息保留浅色卡（在 TurnUnit 里已是紧凑行，此处是兜底）。
                Container(
                  constraints: _isUser
                      ? const BoxConstraints(maxWidth: 600)
                      : null,
                  padding: EdgeInsets.symmetric(
                    // 助手无气泡：正文与下方时间/动作行同左缘（都落在
                    // 外层 16px 消息列轴上）——内衬是去气泡时的遗留，
                    // 留着就出现「时间贴边、正文缩进 16」的错位。
                    horizontal: _isToolActivity || _isUser ? 16 : 0,
                    vertical: _isToolActivity
                        ? 8
                        : _isUser
                            ? 10
                            : 0,
                  ),
                  margin: const EdgeInsets.symmetric(vertical: 2),
                  decoration: _isUser
                      ? BoxDecoration(
                          // 用户气泡定值：浅色饱和紫+白字，暗色亮紫+深字
                          //（primary 在暗色档是浅淡紫，和设计稿差一截）。
                          color: userBubbleColor,
                          borderRadius: BorderRadius.circular(22),
                        )
                      : _isToolActivity
                          ? BoxDecoration(
                              color: theme.colorScheme.tertiaryContainer
                                  .withValues(alpha: 0.5),
                              borderRadius: BorderRadius.circular(14),
                            )
                          : null,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // 音乐消息 → 播放器气泡（genMeta.kind=='music' 分流；
                      // 否则按语音标记渲染，向后兼容）。
                      if (audioPath != null &&
                          audioPath!.isNotEmpty &&
                          _isMusicMessage) ...[
                        MusicBubblePlayer(
                            path: audioPath!, meta: _musicMeta),
                      ] else if (audioPath != null && audioPath!.isNotEmpty) ...[
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.mic,
                                size: 14,
                                color: _isUser
                                    ? userBubbleFg
                                    : theme.colorScheme.onSurfaceVariant),
                            const SizedBox(width: 4),
                            Text(
                              '语音',
                              style: TextStyle(
                                color: _isUser
                                    ? userBubbleFg
                                    : theme.colorScheme.onSurfaceVariant,
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                      ],
                      // 工坊视频 → 视频卡（videoPath 仅工坊投递写入，
                      // 非空即渲染；动作行含「在工坊打开」深链）。
                      if (videoPath != null && videoPath!.isNotEmpty) ...[
                        VideoBubbleCard(path: videoPath!, meta: _videoMeta),
                      ],
                      // Show image if present（用户上传与生图 assistant 消息
                      // 共用此渲染路径）；多图 ≤10 依次展示。
                      // 点任意缩略图 → 全屏预览（可缩放/翻页）；
                      // 长按 / 右键 → 预览 / 复制图片 / 另存为（用户 2026-11-10）。
                      if (imagePath != null && imagePath!.isNotEmpty) ...[
                        _BubbleImage(
                          path: imagePath!,
                          allPaths: imagePaths != null && imagePaths!.isNotEmpty
                              ? imagePaths!
                              : [imagePath!],
                          index: 0,
                          maxWidth: 300,
                          maxHeight: 300,
                        ),
                        const SizedBox(height: 8),
                      ],
                      if (imagePaths != null && imagePaths!.length > 1) ...[
                        SizedBox(
                          height: 110,
                          child: ListView(
                            scrollDirection: Axis.horizontal,
                            children: [
                              for (var i = 1; i < imagePaths!.length; i++)
                                Padding(
                                  padding: const EdgeInsets.only(right: 8),
                                  child: _BubbleImage(
                                    path: imagePaths![i],
                                    allPaths: imagePaths!,
                                    index: i,
                                    boxSize: 100,
                                  ),
                                ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 8),
                      ],
                      // 智能体附件（WP-A）：文件名 chips 展示。
                      if (attachments != null && attachments!.isNotEmpty) ...[
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          children: [
                            for (final name in attachments!)
                              Chip(
                                visualDensity: VisualDensity.compact,
                                avatar: const Icon(Icons.description, size: 16),
                                label: Text(
                                  name,
                                  style: const TextStyle(fontSize: 12),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 8),
                      ],
                      // 工具活动消息：紧凑文本 + 工具图标（不暴露原始 JSON）。
                      if (_isToolActivity) ...[
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            Icon(
                              Icons.construction,
                              size: 13,
                              color: theme.colorScheme.onTertiaryContainer,
                            ),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                content,
                                style: TextStyle(
                                  color: theme.colorScheme.onTertiaryContainer,
                                  fontSize: 13,
                                  height: 1.4,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ] else ...[
                        // 思考中占位：空内容 + 流式 → 显示「思考中…」。
                        if (_isThinkingPlaceholder) ...[
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const SizedBox(
                                width: 12,
                                height: 12,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                '思考中…',
                                style: TextStyle(
                                  color: theme.colorScheme.onSurfaceVariant,
                                  fontSize: 13,
                                  fontStyle: FontStyle.italic,
                                ),
                              ),
                            ],
                          ),
                        ] else if (content.isNotEmpty) ...[
                          if (_isUser)
                            Text(
                              content,
                              style: TextStyle(
                                color: userBubbleFg,
                                fontSize: 15,
                                height: 1.5,
                              ),
                            )
                          else if (content.startsWith('☑ 任务清单'))
                            // 任务清单活卡（todo_write upsert）：结构化清单
                            // 视图（状态图标/完成删除线/进行中高亮），不走 MD。
                            TodoChecklistCard(content: content)
                          else if (isStreaming)
                            // finalize swap（DSH 同构，2026-10-25 阶段 4）：
                            // 流式期间平文本渲染（每帧重排一张 Text），落档
                            // 后一次性换完整 markdown（标题/代码块/表格）。
                            // 长回复滚动性能的关键：流式中 MarkdownBody 每帧
                            // 全量重排是卡顿大头。
                            Text(
                              content,
                              style: TextStyle(
                                color: theme.colorScheme.onSurface,
                                fontSize: 15,
                                height: 1.5,
                              ),
                            )
                          else
                            // 智能体回答 markdown 美化渲染（WP-B）：标题/列表/
                            // 代码块/表格/加粗等结构化排版。流式期间部分 MD
                            // 也能渐进渲染；纯文本行不受影响。
                            MarkdownBody(
                              data: content,
                              selectable: true,
                              softLineBreak: true,
                              styleSheet: MarkdownStyleSheet.fromTheme(
                                theme,
                              ).copyWith(
                                // 无气泡形态（DSH 参考）：正文铺在画布上，
                                // 用 onSurface 主文字色（原 onSurfaceVariant
                                // 是给灰底气泡配的次级色，直接铺开偏灰淡）。
                                p: TextStyle(
                                  color: theme.colorScheme.onSurface,
                                  fontSize: 15,
                                  height: 1.5,
                                ),
                                // 引用块（> …）：flutter_markdown 默认底色写死
                                // Colors.blue.shade100，深色模式下浅色文字+浅蓝底
                                // 几乎不可读——改为跟随主题的中性底 + onSurface 文字。
                                blockquote: TextStyle(
                                  color: theme.colorScheme.onSurface,
                                  fontSize: 15,
                                  height: 1.5,
                                ),
                                blockquoteDecoration: BoxDecoration(
                                  color: theme.colorScheme.onSurfaceVariant
                                      .withValues(alpha: 0.12),
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border(
                                    left: BorderSide(
                                      width: 3,
                                      color: theme.colorScheme.primary,
                                    ),
                                  ),
                                ),
                                h1: theme.textTheme.titleLarge
                                    ?.copyWith(fontWeight: FontWeight.w700),
                                h2: theme.textTheme.titleMedium
                                    ?.copyWith(fontWeight: FontWeight.w700),
                                h3: theme.textTheme.titleSmall
                                    ?.copyWith(fontWeight: FontWeight.w700),
                                codeblockDecoration: BoxDecoration(
                                  color: theme
                                      .colorScheme.surfaceContainerHighest
                                      .withValues(alpha: 0.7),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                code: TextStyle(
                                  fontSize: 13,
                                  fontFamily: 'monospace',
                                  backgroundColor: theme
                                      .colorScheme.surfaceContainerHighest
                                      .withValues(alpha: 0.7),
                                ),
                                tableBorder: TableBorder.all(
                                  color: theme.dividerColor,
                                ),
                              ),
                            ),
                        ],
                        if (isStreaming && !_isThinkingPlaceholder) ...[
                          const SizedBox(height: 4),
                          SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: _isUser
                                  ? userBubbleFg
                                  : theme.colorScheme.primary,
                            ),
                          ),
                        ],
                      ],
                    ],
                  ),
                ),
                if (showFooter)
                  MessageActionsRow(
                    content: content,
                    timestamp: timestamp,
                    stats: inferenceStats,
                    isUser: _isUser,
                    canSpeak: _canSpeak,
                    conversationId: conversationId,
                    imagePaths: _visibleImages,
                  ),
              ],
            ),
          ),
        ],
      ),
    );
    if (_isToolActivity || _isThinkingPlaceholder) return body;
    return ContextMenuRegion(
      contextMenuBuilder: (ctx, offset) =>
          AdaptiveTextSelectionToolbar.buttonItems(
        anchors: TextSelectionToolbarAnchors(primaryAnchor: offset),
        buttonItems: [
          ContextMenuButtonItem(
            label: '复制全文',
            onPressed: () {
              Navigator.of(ctx).pop();
              Clipboard.setData(ClipboardData(text: content));
              ScaffoldMessenger.maybeOf(ctx)?.showSnackBar(
                const SnackBar(content: Text('已复制全文'), duration: Duration(seconds: 1)),
              );
            },
          ),
          // 带图消息（生图/上传）：图片也能直接复制/另存（用户 2026-11-10）。
          // 菜单 route 用 ctx 关，后续选张/保存用气泡自己的 context——
          // ctx 随弹层销毁，拿它弹 sheet 会炸。
          if (_visibleImages != null) ...[
            ContextMenuButtonItem(
              label: '复制图片',
              onPressed: () {
                Navigator.of(ctx).pop();
                runImageAction(context, _visibleImages!, ImageActionKind.copy);
              },
            ),
            ContextMenuButtonItem(
              label: '另存图片…',
              onPressed: () {
                Navigator.of(ctx).pop();
                runImageAction(context, _visibleImages!, ImageActionKind.save);
              },
            ),
          ],
          if (onBranch != null)
            ContextMenuButtonItem(
              label: '从此分叉',
              onPressed: () {
                Navigator.of(ctx).pop();
                onBranch!();
              },
            ),
        ],
      ),
      child: body,
    );
  }
}

/// 消息动作行（2026-10-25 阶段 3，DSH MessageIconActions 同位）：
/// `[时间] · [耗时 X · N tok/s] · [复制] [分享] [TTS]`。
/// 从 ChatBubble 页脚抽出——智能体回合把它放在**回合尾**渲染一次
/// （showFooter:false 抑制气泡内页脚），普通聊天/用户消息仍随气泡。
class MessageActionsRow extends StatelessWidget {
  final String content;
  final DateTime timestamp;
  final InferenceStats? stats;
  final bool isUser;

  /// TTS 播报按钮可见性（调用方按消息类型判定，工具/思考/卡片不给）。
  final bool canSpeak;

  /// 本消息所属会话 id（用于识别本会话自动播报，见 [MessageActionsRow] 的
  /// TTS 播放按钮）。普通聊天/用户消息带，智能体回合气泡通常 null。
  final String? conversationId;

  /// 消息携带的图片（生图/多图上传，≤10；null/空 = 无图）。非空时动作行
  /// 出现「复制图片 / 另存图片」两个可见图标——此前图片操作只藏在长按/
  /// 右键图片本身的弹层里，零可见性（用户 2026-11-10 点名：生图后复制键
  /// 只复制文本，图片没有复制/另存的入口）。
  final List<String>? imagePaths;

  const MessageActionsRow({
    super.key,
    required this.content,
    required this.timestamp,
    this.stats,
    required this.isUser,
    this.canSpeak = false,
    this.conversationId,
    this.imagePaths,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final images =
        (imagePaths ?? const <String>[]).where((s) => s.isNotEmpty).toList();
    return Padding(
      // 水平缩进由调用方负责：ChatBubble 页脚走外层 16px 消息列；
      // agent_workflow 的独立调用点自带 Padding(16)。此处只管行距。
      padding: const EdgeInsets.only(top: 2),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            _formatTime(timestamp),
            style: TextStyle(fontSize: 11, color: Colors.grey.shade500),
          ),
          if (!isUser && stats != null) ...[
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                _formatStats(stats!),
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  color: Colors.grey.shade500,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ],
          if (content.isNotEmpty) ...[
            const SizedBox(width: 6),
            InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () async {
                await Clipboard.setData(ClipboardData(text: content));
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(isUser ? '已复制消息内容' : '已复制回复内容'),
                      duration: const Duration(seconds: 1),
                    ),
                  );
                }
              },
              child: Padding(
                padding: const EdgeInsets.all(2),
                child: Icon(
                  Icons.content_copy,
                  size: 15,
                  color: Colors.grey.shade400,
                ),
              ),
            ),
          ],
          // 带图消息的图片动作（2026-11-10）：复制进剪贴板 / 另存为。
          // 单图直接执行，多图先弹选张（runImageAction 内部裁决）。
          if (images.isNotEmpty) ...[
            const SizedBox(width: 6),
            InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () => runImageAction(context, images, ImageActionKind.copy),
              child: Tooltip(
                message: '复制图片',
                child: Padding(
                  padding: const EdgeInsets.all(2),
                  child: Icon(
                    Icons.copy_all,
                    size: 15,
                    color: Colors.grey.shade400,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 6),
            InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () => runImageAction(context, images, ImageActionKind.save),
              child: Tooltip(
                message: '另存图片',
                child: Padding(
                  padding: const EdgeInsets.all(2),
                  child: Icon(
                    Icons.save_alt,
                    size: 15,
                    color: Colors.grey.shade400,
                  ),
                ),
              ),
            ),
          ],
          if (!isUser && content.isNotEmpty) ...[
            const SizedBox(width: 6),
            InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () async {
                final ok = await ShareService.instance
                    .shareText(content, title: '分享回复');
                if (context.mounted && !ok) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('未找到可用的分享入口'),
                      duration: Duration(seconds: 1),
                    ),
                  );
                }
              },
              child: Padding(
                padding: const EdgeInsets.all(2),
                child: Icon(
                  Icons.share,
                  size: 15,
                  color: Colors.grey.shade400,
                ),
              ),
            ),
            if (canSpeak) ...[
              const SizedBox(width: 6),
              _buildSpeakButton(context, theme),
            ],
          ],
        ],
      ),
    );
  }

  /// TTS 播报按钮：Consumer 自取设置与播放状态；播报中变停止键。
  Widget _buildSpeakButton(BuildContext context, ThemeData theme) {
    try {
      ProviderScope.containerOf(context);
    } catch (_) {
      return const SizedBox.shrink();
    }
    return Consumer(
      builder: (context, ref, _) {
        final settings = ref.watch(settingsProvider);
        final tts = EdgeTtsService.instance;
        return ValueListenableBuilder<String?>(
          valueListenable: tts.playingKey,
          builder: (context, playing, _) {
            final isThis = isThisMessagePlaying(
              playing,
              content.hashCode.toString(),
              conversationId,
            );
            return InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () async {
                // 正在播本条（手动或自动）= 点按停止；否则起播本条。
                if (isThis) {
                  await tts.stop();
                  return;
                }
                final ok = await tts.speak(
                  content,
                  key: content.hashCode.toString(),
                  voice: settings.edgeTtsVoice,
                  rate: settings.edgeTtsRate,
                  pitch: settings.edgeTtsPitch,
                  volume: settings.edgeTtsVolume,
                );
                if (ok || !context.mounted) return;
                final err = tts.lastError;
                if (err == null) return;
                ScaffoldMessenger.of(context)
                  ..hideCurrentSnackBar()
                  ..showSnackBar(SnackBar(
                    content: Text('🔊 没能播报：$err'),
                    duration: const Duration(seconds: 4),
                  ));
              },
              child: Padding(
                padding: const EdgeInsets.all(2),
                child: Icon(
                  isThis ? Icons.stop_circle : Icons.volume_up,
                  size: 15,
                  color:
                      isThis ? theme.colorScheme.primary : Colors.grey.shade400,
                ),
              ),
            );
          },
        );
      },
    );
  }

  String _formatTime(DateTime dt) {
    final now = DateTime.now();
    if (dt.year == now.year && dt.month == now.month && dt.day == now.day) {
      return '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
    }
    return '${dt.month}/${dt.day} ${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
  }

  String _formatStats(InferenceStats s) {
    final first = s.firstTokenMs > 0
        ? (s.firstTokenMs >= 1000
            ? '首Tok ${(s.firstTokenMs / 1000).toStringAsFixed(1)}s · '
            : '首Tok ${s.firstTokenMs}ms · ')
        : '';
    final total = s.totalMs >= 1000
        ? '${(s.totalMs / 1000).toStringAsFixed(1)}s'
        : '${s.totalMs}ms';
    final rate = s.tokPerSec.toStringAsFixed(1);
    final vision = s.visionMs > 0
        ? (s.visionMs >= 1000
            ? ' · 视觉 ${(s.visionMs / 1000).toStringAsFixed(1)}s'
            : ' · 视觉 ${s.visionMs}ms')
        : '';
    final audio = s.audioMs > 0
        ? (s.audioMs >= 1000
            ? ' · 听音 ${(s.audioMs / 1000).toStringAsFixed(1)}s'
            : ' · 听音 ${s.audioMs}ms')
        : '';
    return '$first$vision$audio · 耗时 $total · $rate tok/s';
  }
}

/// 图片解码/读取失败的灰块占位（缓存被清、文件被删等；此前无 errorBuilder，
/// 一条引用死路径的图片能把整个气泡列表打成红块）。
Widget _brokenImagePlaceholder(BuildContext _, Object __, StackTrace? ___) =>
    Container(
      width: 80,
      height: 80,
      color: Colors.grey.shade300,
      alignment: Alignment.center,
      child: const Icon(Icons.broken_image_outlined,
          size: 28, color: Colors.grey),
    );

/// 气泡内单张图片（首图 / 多图缩略共用）：点按全屏预览；长按与桌面右键
/// 弹动作菜单（预览 / 复制图片 / 另存为…）。用户 2026-11-10：生图要能
/// 直接拿走——复制进剪贴板（图像内容，非文件引用）+ 另存到自选目录。
class _BubbleImage extends StatelessWidget {
  final String path;
  final List<String> allPaths;
  final int index;
  final double? maxWidth;
  final double? maxHeight;
  final double? boxSize;

  const _BubbleImage({
    required this.path,
    required this.allPaths,
    required this.index,
    this.maxWidth,
    this.maxHeight,
    this.boxSize,
  });

  void _openPreview(BuildContext context) {
    showImagePreview(context, imagePaths: allPaths, initialIndex: index);
  }

  void _showActions(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      builder: (sheetCtx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.fullscreen),
              title: const Text('全屏预览'),
              onTap: () {
                Navigator.pop(sheetCtx);
                _openPreview(context);
              },
            ),
            ListTile(
              leading: const Icon(Icons.copy),
              title: const Text('复制图片'),
              onTap: () {
                Navigator.pop(sheetCtx);
                copyImageToClipboard(context, path);
              },
            ),
            ListTile(
              leading: const Icon(Icons.save_alt),
              title: const Text('另存为…'),
              onTap: () {
                Navigator.pop(sheetCtx);
                saveImageAs(context, path);
              },
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    Widget image;
    if (boxSize != null) {
      image = Image.file(File(path),
          height: boxSize,
          width: boxSize,
          fit: BoxFit.cover,
          errorBuilder: _brokenImagePlaceholder);
    } else {
      image = ConstrainedBox(
        constraints: BoxConstraints(
            maxWidth: maxWidth ?? 300, maxHeight: maxHeight ?? 300),
        child: Image.file(File(path),
            fit: BoxFit.cover, errorBuilder: _brokenImagePlaceholder),
      );
    }
    return GestureDetector(
      onTap: () => _openPreview(context),
      onLongPress: () => _showActions(context),
      // 桌面右键同菜单（Windows 右键习惯）。
      onSecondaryTapUp: (_) => _showActions(context),
      child: ClipRRect(borderRadius: BorderRadius.circular(8), child: image),
    );
  }
}
