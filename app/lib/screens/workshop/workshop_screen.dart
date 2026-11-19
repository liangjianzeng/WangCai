/// 创作工坊全屏壳（docs/creation-workshop-plan.md §5，2026-11-16）。
///
/// 形态：rail 入口/气泡深链 → 全屏 push（SettingsScreen 同款路线，不挤
/// rail 面板体系）；顶栏三页签（音乐/图像/视频）+ EngineBar + 左右分栏
///（≥900dp 工作台｜画廊；窄屏画廊走底部抽屉）。
///
/// 纪律：页签切换不丢草稿、任务不中断（状态全在 workshopProvider，
/// 本壳只做视图与轮询表）；零 BuildContext 生成逻辑全在 controller。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../providers/workshop_provider.dart';
import '../../services/asset_store.dart';
import '../../widgets/music_bubble.dart';
import 'asset_gallery.dart';
import 'engine_bar.dart';
import 'multimodal_settings_screen.dart';
import 'tabs/image_tab.dart';
import 'tabs/music_tab.dart';
import 'tabs/video_tab.dart';

class WorkshopScreen extends ConsumerStatefulWidget {
  const WorkshopScreen({super.key});

  /// 深链唯一入口（气泡「在工坊打开」/画廊定位共用）：先 focusAsset
  /// （切页签+画廊定位+参数回放），再 push 全屏。
  static void openWithAsset(BuildContext context, AssetEntry asset) {
    ProviderScope.containerOf(context)
        .read(workshopProvider.notifier)
        .focusAsset(asset);
    Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => const WorkshopScreen()));
  }

  @override
  ConsumerState<WorkshopScreen> createState() => _WorkshopScreenState();
}

class _WorkshopScreenState extends ConsumerState<WorkshopScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs;
  Timer? _probeTimer;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(
        length: WorkshopTab.values.length, vsync: this,
        initialIndex: ref.read(workshopProvider).tab.index);
    _tabs.addListener(() {
      if (!_tabs.indexIsChanging) {
        ref.read(workshopProvider.notifier).switchTab(WorkshopTab.values[_tabs.index]);
      }
    });
    Future.microtask(() {
      if (!mounted) return;
      final ctl = ref.read(workshopProvider.notifier);
      unawaited(ctl.probeEngines());
      unawaited(ctl.refreshGallery());
    });
    _probeTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      if (mounted) unawaited(ref.read(workshopProvider.notifier).probeEngines());
    });
  }

  @override
  void dispose() {
    _probeTimer?.cancel();
    _tabs.dispose();
    super.dispose();
  }

  Widget _workbench(WorkshopTab tab) => switch (tab) {
        WorkshopTab.music => const MusicTab(),
        WorkshopTab.image => const ImageTab(),
        WorkshopTab.video => const VideoTab(),
      };

  Future<void> _openGallerySheet() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => SizedBox(height: MediaQuery.sizeOf(context).height * 0.75,
          child: const AssetGallery()),
    );
  }

  void _openCompare() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => const _CompareSheet(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(workshopProvider);
    // 外部切页签（回放/深链）→ TabBar 跟随（程序同步期间不回调 switchTab）。
    if (_tabs.index != state.tab.index && !_tabs.indexIsChanging) {
      _tabs.animateTo(state.tab.index);
    }
    final wide = MediaQuery.sizeOf(context).width >= 900;
    final scheme = Theme.of(context).colorScheme;
    // 风格融合（2026-11-16 用户「和现有有点差异」复裁）：标题栏/页签条
    // 对齐设置页语言（18px 居中标题、46 紧凑、12px 小字页签、indicatorWeight
    // 2、Material 图标替代 emoji），底部分界线同主屏（标题栏/引擎条/正文
    // 同底色没线会融成一片）；画廊侧做成 surfaceContainerLow 面板容器。
    return Scaffold(
      appBar: AppBar(
        title: const Text('创作工坊', style: TextStyle(fontSize: 18)),
        centerTitle: true,
        toolbarHeight: 46,
        shape: Border(
            bottom: BorderSide(color: scheme.outlineVariant)),
        bottom: TabBar(
          controller: _tabs,
          indicatorWeight: 2,
          labelStyle:
              const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
          unselectedLabelStyle: const TextStyle(fontSize: 12),
          tabs: const [
            Tab(icon: Icon(Icons.music_note, size: 18), text: '音乐'),
            Tab(icon: Icon(Icons.palette_outlined, size: 18), text: '图像'),
            Tab(icon: Icon(Icons.movie_outlined, size: 18), text: '视频'),
          ],
        ),
        actions: [
          if (state.compareSel.isNotEmpty)
            TextButton.icon(
              onPressed: _openCompare,
              icon: const Icon(Icons.compare_arrows, size: 18),
              label: Text('对比 ${state.compareSel.length}'),
            ),
          if (!wide)
            IconButton(
              tooltip: '画廊',
              icon: const Icon(Icons.photo_library_outlined),
              onPressed: _openGallerySheet,
            ),
          // 多模态设置直达（v2.1 §11.4：三模态配置收敛一处集中管理）。
          IconButton(
            tooltip: '多模态设置',
            icon: const Icon(Icons.tune),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
                builder: (_) => const MultimodalSettingsScreen())),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: Column(
        children: [
          const EngineBar(),
          Expanded(
            child: wide
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.all(16),
                          child: _workbench(state.tab),
                        ),
                      ),
                      const VerticalDivider(width: 1),
                      // 画廊 = 右缘面板容器（与 rail/引擎条同一设计语汇：
                      // surfaceContainerLow 底 + 左缘描边）。
                      Container(
                        width: 380,
                        color: scheme.surfaceContainerLow,
                        child: const AssetGallery(),
                      ),
                    ],
                  )
                : SingleChildScrollView(
                    padding: const EdgeInsets.all(12),
                    child: _workbench(state.tab),
                  ),
          ),
        ],
      ),
    );
  }
}

/// 对比抽屉（§5.4）：≤4 个选中资产并排（A/B 试听产品化——本次 XL A/B
/// 实战的复盘形态）。音乐=播放器，图像=并排缩略，视频=打开按钮。
class _CompareSheet extends ConsumerWidget {
  const _CompareSheet();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(workshopProvider);
    final ctl = ref.read(workshopProvider.notifier);
    final sel = [
      for (final a in state.gallery)
        if (state.compareSel.contains(a.path)) a,
    ];
    return SafeArea(
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.7,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 8, 0),
              child: Row(
                children: [
                  const Expanded(child: Text('对比', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600))),
                  TextButton(onPressed: () { ctl.clearCompare(); Navigator.pop(context); }, child: const Text('清空')),
                  IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(context)),
                ],
              ),
            ),
            Expanded(
              child: sel.isEmpty
                  ? const Center(child: Text('画廊中勾选资产（≤4）后并排对比'))
                  : SingleChildScrollView(
                      padding: const EdgeInsets.all(12),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          for (final a in sel)
                            Expanded(
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 4),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.stretch,
                                  children: [
                                    _CompareCell(asset: a),
                                    const SizedBox(height: 4),
                                    Text(a.prompt.isEmpty ? a.name : a.prompt,
                                        maxLines: 3,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(fontSize: 11.5)),
                                  ],
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CompareCell extends StatelessWidget {
  const _CompareCell({required this.asset});
  final AssetEntry asset;

  @override
  Widget build(BuildContext context) {
    switch (asset.mode) {
      case AssetMode.music:
        return MusicBubblePlayer(path: asset.path, meta: asset.sidecar ?? const {});
      case AssetMode.image:
        return Image.file(File(asset.path),
            fit: BoxFit.contain,
            height: 220,
            errorBuilder: (_, __, ___) => const Icon(Icons.broken_image_outlined));
      case AssetMode.video:
        return InkWell(
          onTap: () => launchUrl(Uri.file(asset.path),
              mode: LaunchMode.externalApplication),
          child: Container(
            height: 150,
            alignment: Alignment.center,
            color: Colors.black12,
            child: const Icon(Icons.play_circle_outline, size: 40),
          ),
        );
    }
  }
}
