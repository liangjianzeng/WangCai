/// 多模态设置（prompt-expansion-plan v2.1 §3.1/§6/§11.4）：创作工坊三模态
/// 的全部配置收敛一处——三壳服务（复用设置页既有 section 组件）、扩写来源/
/// 模型/提问模式、生成路由 + API 网关（地址/密钥/计数）、模型候选注册表
/// （去写死，支持从壳 /v1/models 拉取合并）、画廊策略、提问词库沉淀。
///
/// 设置页只留一张深链卡（vendored settings_screen 不再挂三节）；工坊
/// AppBar ⚙️ 直达本页。密钥纪律不变：只进 SecureApiKeyStore。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/model_registry.dart';
import '../../providers/settings_provider.dart';
import '../../services/api_key_store.dart' show apiKeyStore;
import '../../services/gen_config_loader.dart' show routeForModality;
import '../../services/image_gen_service.dart';
import '../../services/music_gen_service.dart';
import '../../services/prompt_rewrite/clarify_loop.dart'
    show kClarifyChipLibrary;
import '../../services/prompt_rewrite/rewrite_types.dart'
    show RewriteSourceKind, rewriteSourceLabel;
import '../../services/settings_service.dart' show InferenceSettings;
import '../../services/video_gen_service.dart';
import '../image_gen_section.dart';
import '../music_gen_section.dart';
import '../video_gen_section.dart';

const List<({String key, String label, IconData icon})> kModalityUi = [
  (key: 'music', label: '音乐', icon: Icons.music_note),
  (key: 'image', label: '图像', icon: Icons.palette_outlined),
  (key: 'video', label: '视频', icon: Icons.movie_outlined),
];

/// 设置页深链卡（vendored settings_screen 一行挂载）。
class MultimodalSettingsDeepLinkCard extends StatelessWidget {
  const MultimodalSettingsDeepLinkCard({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: ListTile(
        leading: const Icon(Icons.tune),
        title: const Text('创作工坊 · 多模态设置', style: TextStyle(fontSize: 14)),
        subtitle: const Text(
            '图像/音乐/视频三壳服务、扩写来源与提问、API 网关与路由、模型候选、'
            '画廊清理策略，统一收敛在创作工坊「多模态设置」页',
            style: TextStyle(fontSize: 12)),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) => const MultimodalSettingsScreen())),
      ),
    );
  }
}

class MultimodalSettingsScreen extends ConsumerStatefulWidget {
  const MultimodalSettingsScreen({super.key});

  @override
  ConsumerState<MultimodalSettingsScreen> createState() =>
      _MultimodalSettingsScreenState();
}

class _MultimodalSettingsScreenState
    extends ConsumerState<MultimodalSettingsScreen> {
  final _imageApiCtl = TextEditingController();
  final _musicApiCtl = TextEditingController();
  final _videoApiCtl = TextEditingController();
  final _cleanupDaysCtl = TextEditingController();
  final _bgmFadeCtl = TextEditingController(text: '2');
  final Map<String, TextEditingController> _gwKeyCtl = {
    'image': TextEditingController(),
    'music': TextEditingController(),
    'video': TextEditingController(),
  };
  bool _gwKeyLoaded = false;
  final Set<String> _pulling = {};

  SettingsNotifier get _notifier => ref.read(settingsProvider.notifier);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadGwKeys());
  }

  @override
  void dispose() {
    _imageApiCtl.dispose();
    _musicApiCtl.dispose();
    _videoApiCtl.dispose();
    _cleanupDaysCtl.dispose();
    _bgmFadeCtl.dispose();
    for (final c in _gwKeyCtl.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _loadGwKeys() async {
    if (_gwKeyLoaded) return;
    _gwKeyLoaded = true;
    final ids = {
      'image': kImageGenGatewayApiKeyId,
      'music': kMusicGenGatewayApiKeyId,
      'video': kVideoGenGatewayApiKeyId,
    };
    for (final e in ids.entries) {
      try {
        final k = await apiKeyStore.read(e.value);
        if (mounted && k != null && k.isNotEmpty) {
          setState(() => _gwKeyCtl[e.key]!.text = k);
        }
      } catch (_) {}
    }
  }

  Future<void> _saveGwKey(String modality, String value) async {
    final id = {
          'image': kImageGenGatewayApiKeyId,
          'music': kMusicGenGatewayApiKeyId,
          'video': kVideoGenGatewayApiKeyId,
        }[modality] ??
        '';
    if (id.isEmpty) return;
    try {
      if (value.trim().isEmpty) {
        await apiKeyStore.delete(id);
      } else {
        await apiKeyStore.write(id, value.trim());
      }
    } catch (_) {}
  }

  String _sourceOf(InferenceSettings s, String modality) {
    switch (modality) {
      case 'music':
        return s.promptRewriteSourceMusic;
      case 'image':
        return s.promptRewriteSourceImage;
      default:
        return s.promptRewriteSourceVideo;
    }
  }

  String _modelOf(InferenceSettings s, String modality) {
    switch (modality) {
      case 'music':
        return s.promptRewriteModelMusic;
      case 'image':
        return s.promptRewriteModelImage;
      default:
        return s.promptRewriteModelVideo;
    }
  }

  String _clarifyOf(InferenceSettings s, String modality) {
    switch (modality) {
      case 'music':
        return s.promptClarifyMusic;
      case 'image':
        return s.promptClarifyImage;
      default:
        return s.promptClarifyVideo;
    }
  }

  String _routeOf(InferenceSettings s, String modality) {
    switch (modality) {
      case 'music':
        return s.musicGenRoute;
      case 'image':
        return s.imageGenRoute;
      default:
        return s.videoGenRoute;
    }
  }

  /// 从壳 /v1/models 拉模型并合并进注册表 localShell 候选（去重）。
  Future<void> _pullShellModels(String modality) async {
    setState(() => _pulling.add(modality));
    List<String> models = const [];
    try {
      final s = ref.read(settingsProvider);
      if (modality == 'image') {
        var key = '';
        try {
          key = await apiKeyStore.read(kImageGenApiKeyId) ?? '';
        } catch (_) {}
        final h = await ImageGenService.instance.checkHealth(ImageGenConfig(
          enabled: true,
          baseUrl: s.imageGenBaseUrl,
          model: s.imageGenModel,
          apiKey: key,
        ));
        models = h.models;
      } else if (modality == 'music') {
        var key = '';
        try {
          key = await apiKeyStore.read(kMusicGenApiKeyId) ?? '';
        } catch (_) {}
        final h = await MusicGenService.instance.checkHealth(MusicGenConfig(
          enabled: true,
          baseUrl: s.musicGenBaseUrl,
          model: s.musicGenModel,
          defaultDuration: s.musicGenDefaultDuration,
          apiKey: key,
        ));
        models = h.models;
      } else {
        var key = '';
        try {
          key = await apiKeyStore.read(kVideoGenApiKeyId) ?? '';
        } catch (_) {}
        final h = await VideoGenService.instance.checkHealth(VideoGenConfig(
          enabled: true,
          baseUrl: s.workshopVideoBaseUrl,
          model: s.workshopVideoModel,
          apiKey: key,
        ));
        models = h.models;
      }
    } catch (_) {
      models = const [];
    }
    if (!mounted) return;
    setState(() => _pulling.remove(modality));
    final reg = ref.read(settingsProvider).generationModelRegistry;
    var added = 0;
    for (final id in models) {
      final exists = reg.any((e) =>
          e.modality == modality && e.source == 'localShell' && e.modelId == id);
      if (exists) continue;
      await _notifier.upsertRegistryEntry(GenerationModelEntry(
          modality: modality,
          source: 'localShell',
          modelId: id,
          label: id,
          rank: 1));
      added++;
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(models.isEmpty
            ? '壳未返回模型列表（检查服务是否启动）'
            : '壳返回 ${models.length} 档，新增 $added 条候选'),
        duration: const Duration(seconds: 2)));
  }

  Future<void> _addApiCandidate(String modality) async {
    String modelId = '';
    String label = '';
    String costHint = '';
    var apiOnly = false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: const Text('新增 API 候选', style: TextStyle(fontSize: 15)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                decoration: const InputDecoration(
                    labelText: '模型名（网关注册名）', isDense: true),
                onChanged: (v) => modelId = v,
              ),
              TextField(
                decoration: const InputDecoration(
                    labelText: '展示名（可空 = 同模型名）', isDense: true),
                onChanged: (v) => label = v,
              ),
              TextField(
                decoration: const InputDecoration(
                    labelText: '计费提示（可空，如 ≈¥0.2/图）', isDense: true),
                onChanged: (v) => costHint = v,
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: const Text('本地做不了的档位（apiOnly）',
                    style: TextStyle(fontSize: 13)),
                value: apiOnly,
                onChanged: (v) => setDlg(() => apiOnly = v),
              ),
            ],
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('取消')),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('添加')),
          ],
        ),
      ),
    );
    if (ok != true || modelId.trim().isEmpty || !mounted) return;
    await _notifier.upsertRegistryEntry(GenerationModelEntry(
      modality: modality,
      source: 'api',
      modelId: modelId.trim(),
      label: label.trim().isEmpty ? modelId.trim() : label.trim(),
      costHint: costHint.trim(),
      caps: apiOnly ? const {'apiOnly': true} : const {},
      rank: 1,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(settingsProvider);
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('多模态设置', style: TextStyle(fontSize: 16))),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          _sectionTitle(theme, '三壳服务', Icons.dns_outlined),
          const ImageGenSection(),
          const SizedBox(height: 12),
          const MusicGenSection(),
          const SizedBox(height: 12),
          const VideoGenSection(),
          const SizedBox(height: 16),
          _sectionTitle(theme, '扩写与提问', Icons.auto_awesome),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                children: [
                  for (final m in kModalityUi)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(m.icon, size: 16, color: theme.hintColor),
                              const SizedBox(width: 6),
                              SizedBox(
                                  width: 44,
                                  child: Text(m.label,
                                      style: const TextStyle(fontSize: 13))),
                              Expanded(
                                child: DropdownButtonFormField<String>(
                                  isExpanded: true,
                                  decoration: const InputDecoration(
                                      labelText: '扩写来源',
                                      isDense: true,
                                      border: OutlineInputBorder()),
                                  value: _sourceOf(s, m.key),
                                  items: [
                                    const DropdownMenuItem(
                                        value: 'auto',
                                        child: Text('自动（默认优先级链）',
                                            style:
                                                TextStyle(fontSize: 12.5))),
                                    for (final k in RewriteSourceKind.values)
                                      if (k != RewriteSourceKind.auto &&
                                          !(k ==
                                                  RewriteSourceKind
                                                      .serverNative &&
                                              m.key != 'music'))
                                        DropdownMenuItem(
                                            value: k.name,
                                            child:
                                                Text(rewriteSourceLabel(k),
                                                    style: const TextStyle(
                                                        fontSize: 12.5))),
                                  ],
                                  onChanged: (v) => _notifier
                                      .setPromptRewriteSource(m.key, v ?? 'auto'),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: DropdownButtonFormField<String>(
                                  isExpanded: true,
                                  decoration: const InputDecoration(
                                      labelText: '提问模式',
                                      isDense: true,
                                      border: OutlineInputBorder()),
                                  value: _clarifyOf(s, m.key),
                                  items: const [
                                    DropdownMenuItem(
                                        value: 'auto',
                                        child: Text('智能（缺口才问）',
                                            style:
                                                TextStyle(fontSize: 12.5))),
                                    DropdownMenuItem(
                                        value: 'off',
                                        child: Text('不问',
                                            style:
                                                TextStyle(fontSize: 12.5))),
                                    DropdownMenuItem(
                                        value: 'always',
                                        child: Text('基线两问',
                                            style:
                                                TextStyle(fontSize: 12.5))),
                                  ],
                                  onChanged: (v) => _notifier
                                      .setPromptClarify(m.key, v ?? 'auto'),
                                ),
                              ),
                            ],
                          ),
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: DropdownButtonFormField<String>(
                              isExpanded: true,
                              decoration: const InputDecoration(
                                  labelText: '该模态扩写模型（api 档/localNpu 钉选时生效）',
                                  isDense: true,
                                  border: OutlineInputBorder()),
                              value: (_modelOf(s, m.key).isEmpty ||
                                      s.apiModels.any(
                                          (e) => e.id == _modelOf(s, m.key)) ||
                                      s.localModels.any(
                                          (e) => e.id == _modelOf(s, m.key)))
                                  ? _modelOf(s, m.key)
                                  : '',
                              items: [
                                const DropdownMenuItem(
                                    value: '',
                                    child: Text('（自动：当前主模型）',
                                        style: TextStyle(fontSize: 12.5))),
                                for (final e in s.apiModels)
                                  DropdownMenuItem(
                                      value: e.id,
                                      child: Text('API · ${e.name}（${e.model}）',
                                          style: const TextStyle(fontSize: 12.5),
                                          overflow: TextOverflow.ellipsis)),
                                for (final e in s.localModels)
                                  DropdownMenuItem(
                                      value: e.id,
                                      child: Text('本地 · ${e.name}',
                                          style: const TextStyle(fontSize: 12.5),
                                          overflow: TextOverflow.ellipsis)),
                              ],
                              onChanged: (v) =>
                                  _notifier.setPromptRewriteModel(m.key, v ?? ''),
                            ),
                          ),
                        ],
                      ),
                    ),
                  const Divider(),
                  Row(
                    children: [
                      const SizedBox(
                          width: 66,
                          child: Text('NPU 自动加载', style: TextStyle(fontSize: 13))),
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          isExpanded: true,
                          decoration: const InputDecoration(
                              isDense: true, border: OutlineInputBorder()),
                          value: s.localNpuAutoLoad,
                          items: const [
                            DropdownMenuItem(
                                value: 'ask',
                                child: Text('询问后加载',
                                    style: TextStyle(fontSize: 12.5))),
                            DropdownMenuItem(
                                value: 'workshopOpen',
                                child: Text('进工坊即加载',
                                    style: TextStyle(fontSize: 12.5))),
                            DropdownMenuItem(
                                value: 'never',
                                child: Text('从不自动（页签内手动一键加载）',
                                    style: TextStyle(fontSize: 12.5))),
                          ],
                          onChanged: (v) =>
                              _notifier.setLocalNpuAutoLoad(v ?? 'ask'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          _sectionTitle(theme, '生成路由与 API 网关', Icons.alt_route),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                children: [
                  for (final m in kModalityUi)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(m.icon, size: 16, color: theme.hintColor),
                              const SizedBox(width: 6),
                              SizedBox(
                                  width: 44,
                                  child: Text(m.label,
                                      style: const TextStyle(fontSize: 13))),
                              Expanded(
                                child: DropdownButtonFormField<String>(
                                  isExpanded: true,
                                  decoration: const InputDecoration(
                                      labelText: '生成路由',
                                      isDense: true,
                                      border: OutlineInputBorder()),
                                  value: _routeOf(s, m.key),
                                  items: const [
                                    DropdownMenuItem(
                                        value: 'auto',
                                        child: Text('自动（本地优先，缺料走 API）',
                                            style:
                                                TextStyle(fontSize: 12.5))),
                                    DropdownMenuItem(
                                        value: 'localShell',
                                        child: Text('仅本地壳',
                                            style:
                                                TextStyle(fontSize: 12.5))),
                                    DropdownMenuItem(
                                        value: 'api',
                                        child: Text('仅 API 网关',
                                            style:
                                                TextStyle(fontSize: 12.5))),
                                  ],
                                  onChanged: (v) =>
                                      _notifier.setGenRoute(m.key, v ?? 'auto'),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  routeLabel(s, m.key),
                                  style: theme.textTheme.labelSmall
                                      ?.copyWith(color: theme.hintColor),
                                ),
                              ),
                            ],
                          ),
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: TextField(
                              controller: m.key == 'image'
                                  ? _imageApiCtl
                                  : m.key == 'music'
                                      ? _musicApiCtl
                                      : _videoApiCtl,
                              decoration: InputDecoration(
                                labelText: 'API 网关地址（route=api 生效）',
                                isDense: true,
                                border: const OutlineInputBorder(),
                                helperText: m.key == 'video'
                                    ? 'openai 异步任务契约（release_task/query_result）'
                                    : null,
                                helperStyle: const TextStyle(fontSize: 10.5),
                              ),
                              style: const TextStyle(fontSize: 13),
                              onChanged: (v) {
                                if (m.key == 'image') {
                                  _notifier.setImageGenApiBaseUrl(v);
                                } else if (m.key == 'music') {
                                  _notifier.setMusicGenApiBaseUrl(v);
                                } else {
                                  _notifier.setWorkshopVideoApiBaseUrl(v);
                                }
                              },
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: TextField(
                              controller: _gwKeyCtl[m.key],
                              obscureText: true,
                              decoration: const InputDecoration(
                                labelText: '网关 API key（存安全存储）',
                                isDense: true,
                                border: OutlineInputBorder(),
                              ),
                              style: const TextStyle(fontSize: 13),
                              onChanged: (v) => _saveGwKey(m.key, v),
                            ),
                          ),
                        ],
                      ),
                    ),
                  const Divider(),
                  Text(
                    '本月 API 生成（${s.apiGenMonth.isEmpty ? '—' : s.apiGenMonth}）：'
                    '图 ${s.apiGenCounts['image'] ?? 0} · '
                    '乐 ${s.apiGenCounts['music'] ?? 0} · '
                    '片 ${s.apiGenCounts['video'] ?? 0}',
                    style: theme.textTheme.labelMedium,
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          _sectionTitle(theme, '模型候选注册表', Icons.category_outlined),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('本地候选以壳 /v1/models 实列为准；默认档（★）参与路由排序。',
                      style: theme.textTheme.labelSmall
                          ?.copyWith(color: theme.hintColor)),
                  for (final m in kModalityUi)
                    _registryBlock(s, m.key, m.label, m.icon),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(
                      onPressed: () =>
                          _notifier.setModelRegistry(kDefaultModelRegistry),
                      child: const Text('恢复出厂候选', style: TextStyle(fontSize: 12)),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          _sectionTitle(theme, '画廊与清理', Icons.photo_library_outlined),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                children: [
                  Row(
                    children: [
                      const Expanded(
                          child: Text('未打开即建议清理（天）',
                              style: TextStyle(fontSize: 13))),
                      SizedBox(
                        width: 90,
                        child: TextField(
                          controller: _cleanupDaysCtl
                            ..text = '${s.galleryCleanupDays}',
                          keyboardType: TextInputType.number,
                          style: const TextStyle(fontSize: 13),
                          decoration:
                              const InputDecoration(isDense: true, border: OutlineInputBorder()),
                          onSubmitted: (v) => _notifier.setGalleryCleanupDays(
                              int.tryParse(v.trim()) ?? 90),
                        ),
                      ),
                    ],
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    title: const Text('删除素材需要确认', style: TextStyle(fontSize: 13)),
                    value: s.galleryDeleteConfirm,
                    onChanged: (v) => _notifier.setGalleryDeleteConfirm(v),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    title: const Text('删除前提示被成片引用', style: TextStyle(fontSize: 13)),
                    subtitle: const Text('首帧/配乐/片段被成片引用的素材给出引用数警告',
                        style: TextStyle(fontSize: 11.5)),
                    value: s.galleryReferenceHint,
                    onChanged: (v) => _notifier.setGalleryReferenceHint(v),
                  ),
                  Row(
                    children: [
                      const Expanded(
                          child: Text('MV 合乐淡入淡出（秒，0~10）',
                              style: TextStyle(fontSize: 13))),
                      SizedBox(
                        width: 90,
                        child: TextField(
                          controller: _bgmFadeCtl
                            ..text = '${s.videoBgmFadeSec}',
                          keyboardType: TextInputType.number,
                          style: const TextStyle(fontSize: 13),
                          decoration:
                              const InputDecoration(isDense: true, border: OutlineInputBorder()),
                          onSubmitted: (v) => _notifier.setVideoBgmFadeSec(
                              int.tryParse(v.trim()) ?? 2),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          _sectionTitle(theme, '提问词库（chip 自沉淀）', Icons.menu_book_outlined),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final id in kClarifyChipLibrary.keys)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(
                              width: 118,
                              child: Text(id,
                                  style: theme.textTheme.labelSmall
                                      ?.copyWith(color: theme.hintColor))),
                          Expanded(
                            child: Wrap(
                              spacing: 4,
                              runSpacing: 2,
                              children: [
                                for (final w
                                    in s.promptVocabAdditions[id] ?? const <String>[])
                                  Chip(
                                    label: Text(w,
                                        style: const TextStyle(fontSize: 10.5)),
                                    visualDensity: VisualDensity.compact,
                                    materialTapTargetSize:
                                        MaterialTapTargetSize.shrinkWrap,
                                    padding: EdgeInsets.zero,
                                  ),
                              ],
                            ),
                          ),
                          IconButton(
                            tooltip: '添加词',
                            visualDensity: VisualDensity.compact,
                            iconSize: 16,
                            icon: const Icon(Icons.add),
                            onPressed: () => _addVocabWord(id),
                          ),
                        ],
                      ),
                    ),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(
                      onPressed: _notifier.resetPromptVocab,
                      child: const Text('清空沉淀词', style: TextStyle(fontSize: 12)),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  String routeLabel(InferenceSettings s, String modality) {
    final r = routeForModality(s, modality);
    return r.isApi ? '当前判定：API（${r.reason}）' : '当前判定：本地壳（${r.reason}）';
  }

  Widget _registryBlock(
      InferenceSettings s, String modality, String label, IconData icon) {
    final theme = Theme.of(context);
    final entries = s.generationModelRegistry
        .where((e) => e.modality == modality)
        .toList()
      ..sort((a, b) {
        if (a.source != b.source) return a.source == 'localShell' ? -1 : 1;
        return a.rank.compareTo(b.rank);
      });
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 8, bottom: 2),
          child: Row(
            children: [
              Icon(icon, size: 15, color: theme.hintColor),
              const SizedBox(width: 6),
              Text('$label 候选',
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
              const Spacer(),
              TextButton.icon(
                onPressed: _pulling.contains(modality)
                    ? null
                    : () => _pullShellModels(modality),
                icon: _pulling.contains(modality)
                    ? const SizedBox(
                        width: 12, height: 12,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.cloud_download_outlined, size: 15),
                label: const Text('拉壳模型', style: TextStyle(fontSize: 12)),
              ),
              TextButton.icon(
                onPressed: () => _addApiCandidate(modality),
                icon: const Icon(Icons.add, size: 15),
                label: const Text('加 API 档', style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
        ),
        for (final e in entries)
          ListTile(
            dense: true,
            visualDensity: VisualDensity.compact,
            contentPadding: const EdgeInsets.only(left: 12),
            leading: IconButton(
              iconSize: 16,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
              tooltip: e.rank == 0 ? '默认档' : '设为默认',
              icon: Icon(e.rank == 0 ? Icons.star : Icons.star_border,
                  color: e.rank == 0 ? Colors.amber : theme.hintColor),
              onPressed: () =>
                  _notifier.setRegistryDefault(e.modality, e.source, e.modelId),
            ),
            title: Text(
              '${e.label}${e.modelId != e.label ? '（${e.modelId}）' : ''}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12.5),
            ),
            subtitle: Text(
              [
                e.source == 'api' ? 'API' : '本地壳',
                if (e.apiOnly) '仅 API',
                if (e.costHint.isNotEmpty) e.costHint,
                if (e.rank > 0) '备选${e.rank}',
              ].join(' · '),
              style: theme.textTheme.labelSmall
                  ?.copyWith(color: theme.hintColor),
            ),
            trailing: IconButton(
              iconSize: 16,
              tooltip: '移除',
              icon: const Icon(Icons.delete_outline),
              onPressed: () =>
                  _notifier.removeRegistryEntry(e.modality, e.source, e.modelId),
            ),
          ),
        if (entries.isEmpty)
          Padding(
            padding: const EdgeInsets.only(left: 12, bottom: 4),
            child: Text('（无候选——「拉壳模型」或「加 API 档」）',
                style: theme.textTheme.labelSmall
                    ?.copyWith(color: theme.hintColor)),
          ),
      ],
    );
  }

  Future<void> _addVocabWord(String id) async {
    var word = '';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('为「$id」加词', style: const TextStyle(fontSize: 15)),
        content: TextField(
          autofocus: true,
          decoration: const InputDecoration(
              labelText: '词（如曲风/镜头语言）', isDense: true),
          onChanged: (v) => word = v,
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true),
              child: const Text('添加')),
        ],
      ),
    );
    if (ok == true && word.trim().isNotEmpty && mounted) {
      await _notifier.addPromptVocab(id, word);
    }
  }

  Widget _sectionTitle(ThemeData theme, String text, IconData icon) => Padding(
        padding: const EdgeInsets.only(bottom: 6, top: 2),
        child: Row(
          children: [
            Icon(icon, size: 16, color: theme.colorScheme.primary),
            const SizedBox(width: 6),
            Text(text,
                style: theme.textTheme.titleSmall
                    ?.copyWith(fontWeight: FontWeight.w700)),
          ],
        ),
      );
}
