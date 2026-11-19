/// 工坊资产画廊（creation-workshop-plan §3.6/§5.4，2026-11-16）。
///
/// 数据源 = 文件系统扫描（AssetStore，无独立库表）：三 service 的落盘约定
/// 即真源，sidecar 供参数回放。卡片动作：收藏 / 打开 / 回放参数 / 加入对比。
/// 深链定位：workshopProvider.focusAssetPath 命中的卡片高亮并滚动可见。
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../providers/settings_provider.dart';
import '../../providers/workshop_provider.dart';
import '../../services/asset_store.dart';
import 'mv_wizard_screen.dart';

class AssetGallery extends ConsumerStatefulWidget {
  const AssetGallery({super.key});

  @override
  ConsumerState<AssetGallery> createState() => _AssetGalleryState();
}

class _AssetGalleryState extends ConsumerState<AssetGallery> {
  final Map<String, GlobalKey> _itemKeys = {};
  List<AssetEntry> _stale = const [];
  bool _staleDismissed = false;
  String? _focusedHandled;

  Future<void> _loadStale() async {
    try {
      final days = ref.read(settingsProvider).galleryCleanupDays;
      final list =
          await ref.read(assetStoreProvider).cleanupSuggestions(days: days);
      if (mounted) setState(() => _stale = list);
    } catch (_) {}
  }

  @override
  void initState() {
    super.initState();
    Future.microtask(_loadStale);
  }

  void _open(AssetEntry a) {
    ref.read(workshopProvider.notifier).touchOpened(a);
    launchUrl(Uri.file(a.path), mode: LaunchMode.externalApplication);
  }

  /// 删除（2026-11-16 用户「历史生成素材允许用户删除，删除提示确认即可」；
  /// v2.1 §11.4 收进多模态设置：确认粒度 = galleryDeleteConfirm，引用提示 =
  /// galleryReferenceHint——被成片引用的素材删除前明示引用数，防误拆 lineage）。
  Future<void> _confirmDelete(AssetEntry a) async {
    final s = ref.read(settingsProvider);
    int refs = 0;
    if (s.galleryReferenceHint) {
      // 尽力而为：sidecar 扫描是文件 IO，慢盘/异常绝不允许把确认框拖没
      // （2026-11-17 smoke 实锤：FakeAsync 下 IO 续体不驱动 → 弹窗永不出现）。
      try {
        refs = await ref
            .read(workshopProvider.notifier)
            .referenceCount(a.path)
            .timeout(const Duration(milliseconds: 1500), onTimeout: () => 0);
      } catch (_) {
        refs = 0;
      }
    }
    if (!s.galleryDeleteConfirm) {
      await _doDelete(a);
      return;
    }
    if (!mounted) return;
    final theme = Theme.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除作品', style: TextStyle(fontSize: 16)),
        content: Text(
          '「${a.prompt.isEmpty ? a.name : a.prompt}」\n${a.name}'
          '（${(a.bytes / 1024).toStringAsFixed(0)}KB）\n\n'
          '${refs > 0 ? '⚠ 该素材正被 $refs 个成片引用（首帧/配乐/片段），删除后成片回放将缺料。\n' : ''}'
          '将从磁盘删除该文件，无法恢复。确定删除？',
          style: const TextStyle(fontSize: 13, height: 1.5),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(
                backgroundColor: theme.colorScheme.error),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await _doDelete(a);
  }

  Future<void> _doDelete(AssetEntry a) async {
    final done = await ref.read(workshopProvider.notifier).deleteAsset(a);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(done ? '已删除' : '删除失败：文件被占用或无权限'),
        duration: const Duration(seconds: 2)));
    if (done) _loadStale();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(workshopProvider);
    final ctl = ref.read(workshopProvider.notifier);
    final theme = Theme.of(context);
    final focus = state.focusAssetPath;

    // 深链到达：滚动定位一次（同一路径不重复滚）。
    if (focus != null && focus != _focusedHandled) {
      _focusedHandled = focus;
      final key = _itemKeys[focus];
      if (key?.currentContext != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            Scrollable.ensureVisible(key!.currentContext!,
                duration: const Duration(milliseconds: 300), alignment: 0.1);
          }
        });
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 4, 0),
          child: Row(
            children: [
              const Text('画廊',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
              const SizedBox(width: 8),
              // 标题+四枚 chip+刷新在 380 面板宽下放不下（19px 溢出实锤，
              // widget 冒烟在真宽屏分支抓到）——chip 区横向滚，EngineBar 同款。
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final (label, icon, mode) in const <
                          (String, IconData?, AssetMode?)>[
                        ('全部', null, null),
                        ('音乐', Icons.music_note, AssetMode.music),
                        ('图像', Icons.palette_outlined, AssetMode.image),
                        ('视频', Icons.movie_outlined, AssetMode.video),
                      ])
                        Padding(
                          padding: const EdgeInsets.only(right: 4),
                          child: ChoiceChip(
                            visualDensity: VisualDensity.compact,
                            labelStyle: const TextStyle(fontSize: 11.5),
                            avatar:
                                icon == null ? null : Icon(icon, size: 14),
                            label: Text(label),
                            selected: state.galleryFilter == mode,
                            onSelected: (_) => ctl.setGalleryFilter(mode),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              IconButton(
                tooltip: '刷新',
                visualDensity: VisualDensity.compact,
                iconSize: 18,
                icon: state.galleryLoading
                    ? const SizedBox(
                        width: 14, height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.refresh),
                onPressed: () {
                  ctl.refreshGallery();
                  _loadStale();
                },
              ),
            ],
          ),
        ),
        if (!_staleDismissed && _stale.isNotEmpty)
          Container(
            margin: const EdgeInsets.fromLTRB(12, 4, 12, 0),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: theme.colorScheme.secondaryContainer.withValues(alpha: 0.5),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text('💡 ${_stale.length} 个资产 '
                      '${ref.read(settingsProvider).galleryCleanupDays} 天未打开且未收藏，可清理释放磁盘',
                      style: const TextStyle(fontSize: 11.5)),
                ),
                TextButton(
                    onPressed: () => setState(() => _staleDismissed = true),
                    child: const Text('知道了', style: TextStyle(fontSize: 11.5))),
              ],
            ),
          ),
        Expanded(
          child: RefreshIndicator(
            onRefresh: () => ctl.refreshGallery(),
            child: state.gallery.isEmpty && !state.galleryLoading
                ? ListView(
                    children: const [
                      Padding(
                        padding: EdgeInsets.all(32),
                        child: Center(
                            child: Text('还没有作品——生成一张试试',
                                style: TextStyle(color: Colors.grey))),
                      ),
                    ],
                  )
                : GridView.builder(
                    padding: const EdgeInsets.all(8),
                    gridDelegate:
                        const SliverGridDelegateWithMaxCrossAxisExtent(
                      maxCrossAxisExtent: 180,
                      childAspectRatio: 0.82,
                      crossAxisSpacing: 8,
                      mainAxisSpacing: 8,
                    ),
                    itemCount: state.gallery.length,
                    itemBuilder: (context, i) {
                      final a = state.gallery[i];
                      return _AssetCard(
                        key: _itemKeys.putIfAbsent(a.path, () => GlobalKey()),
                        asset: a,
                        focused: a.path == focus,
                        compared: state.compareSel.contains(a.path),
                        onOpen: () => _open(a),
                        onDelete: () => _confirmDelete(a),
                      );
                    },
                  ),
          ),
        ),
      ],
    );
  }
}

class _AssetCard extends ConsumerWidget {
  const _AssetCard({
    super.key,
    required this.asset,
    required this.focused,
    required this.compared,
    required this.onOpen,
    required this.onDelete,
  });

  final AssetEntry asset;
  final bool focused;
  final bool compared;
  final VoidCallback onOpen;
  final VoidCallback onDelete;

  static void _toast(BuildContext context, String msg) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(msg), duration: const Duration(seconds: 2)));
  }

  Widget _thumb(BuildContext context) {
    final theme = Theme.of(context);
    switch (asset.mode) {
      case AssetMode.image:
        return Image.file(File(asset.path),
            fit: BoxFit.cover,
            errorBuilder: (_, __, ___) =>
                const Center(child: Icon(Icons.broken_image_outlined)));
      case AssetMode.music:
        return Center(
            child: Icon(Icons.music_note,
                size: 34, color: theme.colorScheme.primary));
      case AssetMode.video:
        return Center(
            child: Icon(Icons.movie_outlined,
                size: 34, color: theme.colorScheme.primary));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final ctl = ref.read(workshopProvider.notifier);
    return Card(
      clipBehavior: Clip.antiAlias,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: focused
            ? BorderSide(color: theme.colorScheme.primary, width: 2)
            : BorderSide.none,
      ),
      child: InkWell(
        onTap: onOpen,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  _thumb(context),
                  Positioned(
                    top: 2,
                    left: 2,
                    child: IconButton(
                      visualDensity: VisualDensity.compact,
                      iconSize: 16,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
                      tooltip: asset.favorite ? '取消收藏' : '收藏',
                      icon: Icon(
                          asset.favorite ? Icons.star : Icons.star_border,
                          color: asset.favorite ? Colors.amber : Colors.white70),
                      onPressed: () => ctl.toggleFavorite(asset),
                    ),
                  ),
                  Positioned(
                    top: 2,
                    right: 2,
                    child: IconButton(
                      visualDensity: VisualDensity.compact,
                      iconSize: 16,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
                      tooltip: compared ? '移出对比' : '加入对比（≤4）',
                      icon: Icon(
                          compared ? Icons.check_box : Icons.check_box_outline_blank,
                          color: Colors.white70),
                      onPressed: () => ctl.toggleCompare(asset.path),
                    ),
                  ),
                  if (asset.replayable)
                    Positioned(
                      bottom: 2,
                      right: 2,
                      child: IconButton(
                        visualDensity: VisualDensity.compact,
                        iconSize: 16,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
                        tooltip: '回放参数到工作台',
                        icon: const Icon(Icons.tune, color: Colors.white70),
                        onPressed: () => ctl.replayAsset(asset),
                      ),
                    ),
                  // 血缘徽标（v2.1 §5.2）：成片带配乐/首帧/MV 标记——画廊
                  // 即资产总线的可视化，删除提示的数据源在 sidecar。
                  Positioned(
                    bottom: 4,
                    left: 32,
                    right: 32,
                    child: Wrap(
                      spacing: 2,
                      children: [
                        if (asset.isMv)
                          const Tooltip(
                              message: 'MV 成片（多段拼接+合乐）',
                              child: Icon(Icons.movie_filter,
                                  size: 13, color: Colors.white70)),
                        if (asset.hasBgm)
                          const Tooltip(
                              message: '配乐来自画廊音乐',
                              child: Icon(Icons.music_note,
                                  size: 13, color: Colors.white70)),
                        if (asset.hasFirstFrame)
                          const Tooltip(
                              message: '首帧来自画廊图像',
                              child: Icon(Icons.image_outlined,
                                  size: 13, color: Colors.white70)),
                      ],
                    ),
                  ),
                  // 复用入口（v2.1 §5 输入链条）：图像→i2v 首帧、音乐→BGM/MV。
                  if (asset.mode == AssetMode.image ||
                      asset.mode == AssetMode.music)
                    Positioned(
                      top: 2,
                      right: 28,
                      child: PopupMenuButton<String>(
                        tooltip: '用作…',
                        padding: EdgeInsets.zero,
                        constraints:
                            const BoxConstraints(minWidth: 26, minHeight: 26),
                        iconSize: 16,
                        icon: const Icon(Icons.add_to_photos_outlined,
                            color: Colors.white70, size: 16),
                        itemBuilder: (_) => asset.mode == AssetMode.image
                            ? const [
                                PopupMenuItem(
                                    value: 'firstFrame',
                                    child: Text('用作视频首帧',
                                        style: TextStyle(fontSize: 12.5))),
                              ]
                            : const [
                                PopupMenuItem(
                                    value: 'bgm',
                                    child: Text('用作视频配乐',
                                        style: TextStyle(fontSize: 12.5))),
                                PopupMenuItem(
                                    value: 'mv',
                                    child: Text('生成 MV…',
                                        style: TextStyle(fontSize: 12.5))),
                              ],
                        onSelected: (v) {
                          if (v == 'firstFrame') {
                            ctl.useAsFirstFrame(asset);
                            _toast(context, '已切到视频页签（首帧已挂）');
                          } else if (v == 'bgm') {
                            ctl.useAsBgm(asset);
                            _toast(context, '已切到视频页签（配乐已挂）');
                          } else if (v == 'mv') {
                            Navigator.of(context).push(MaterialPageRoute<void>(
                                builder: (_) =>
                                    MvWizardScreen(musicAsset: asset)));
                          }
                        },
                      ),
                    ),
                  // 删除（左下与回放对称；确认框在 _confirmDelete，不可逆
                  // 操作一步确认即可——2026-11-16 用户拍板）。
                  Positioned(
                    bottom: 2,
                    left: 2,
                    child: IconButton(
                      visualDensity: VisualDensity.compact,
                      iconSize: 16,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
                      tooltip: '删除',
                      icon: const Icon(Icons.delete_outline, color: Colors.white70),
                      onPressed: onDelete,
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 2, 6, 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    asset.prompt.isEmpty ? asset.name : asset.prompt,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 11),
                  ),
                  Text(
                    '${asset.createdAt.month}/${asset.createdAt.day} · '
                    '${(asset.bytes / 1024).toStringAsFixed(0)}KB',
                    style: TextStyle(
                        fontSize: 10, color: theme.colorScheme.onSurfaceVariant),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
