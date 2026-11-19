// 设置 → API 接入 → 视频生成（creation-workshop-plan §5.1/§6，2026-11-16）。
// music_gen_section 同款惯例：独立文件，vendored settings_screen 只插一行。
// 职责：启用开关 / 本地壳地址（:8901）/ 模型档（本地 kVideoGenModels +
// `api:` 网关兜底档）/ 网关地址 / 默认时长尺寸 / 双 key（本地壳与网关
// 各一把，存安全存储）/ 测试连接。生成链路本体见 services/video_gen_service.dart。
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/settings_provider.dart';
import '../services/api_key_store.dart' show apiKeyStore;
import '../services/video_gen_service.dart';
import '../services/settings_service.dart' show InferenceSettings;

class VideoGenSection extends ConsumerStatefulWidget {
  const VideoGenSection({super.key});

  @override
  ConsumerState<VideoGenSection> createState() => _VideoGenSectionState();
}

class _VideoGenSectionState extends ConsumerState<VideoGenSection> {
  final _urlCtl = TextEditingController();
  final _apiUrlCtl = TextEditingController();
  final _keyCtl = TextEditingController();
  final _gatewayKeyCtl = TextEditingController();
  bool _loadedKey = false;
  bool _testing = false;
  VideoGenHealth? _health;
  Timer? _debounce;

  InferenceSettings get _settings => ref.read(settingsProvider);
  SettingsNotifier get _notifier => ref.read(settingsProvider.notifier);

  bool get _apiMode => _settings.workshopVideoModel.trim().startsWith('api:');

  @override
  void dispose() {
    _urlCtl.dispose();
    _apiUrlCtl.dispose();
    _keyCtl.dispose();
    _gatewayKeyCtl.dispose();
    _debounce?.cancel();
    super.dispose();
  }

  Future<void> _loadKeyIfNeeded() async {
    if (_loadedKey) return;
    _loadedKey = true;
    try {
      final k = await apiKeyStore.read(kVideoGenApiKeyId);
      final gk = await apiKeyStore.read(kVideoGenGatewayApiKeyId);
      if (mounted) {
        if (k != null && k.isNotEmpty) _keyCtl.text = k;
        if (gk != null && gk.isNotEmpty) _gatewayKeyCtl.text = gk;
      }
    } catch (_) {
      // 安全存储不可用（fail-open 口径）：留空，用户重填即可。
    }
  }

  void _saveUrlDebounced(String v) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 500), () {
      _notifier.setWorkshopVideoBaseUrl(v);
    });
  }

  void _saveApiUrlDebounced(String v) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 500), () {
      _notifier.setWorkshopVideoApiBaseUrl(v);
    });
  }

  Future<void> _saveKey(String id, String value) async {
    try {
      if (value.trim().isEmpty) {
        await apiKeyStore.delete(id);
      } else {
        await apiKeyStore.write(id, value.trim());
      }
    } catch (_) {
      // fail-open：安全存储不可用时不阻塞 UI。
    }
  }

  Future<void> _testConnection() async {
    final s = _settings;
    setState(() {
      _testing = true;
      _health = null;
    });
    final cfg = VideoGenConfig(
      enabled: s.workshopVideoEnabled,
      baseUrl: _apiMode ? s.workshopVideoApiBaseUrl : s.workshopVideoBaseUrl,
      model: s.workshopVideoModel,
      apiKey: _apiMode ? _gatewayKeyCtl.text.trim() : _keyCtl.text.trim(),
    );
    final h = await VideoGenService.instance.checkHealth(cfg);
    if (mounted) {
      setState(() {
        _testing = false;
        _health = h;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    _loadKeyIfNeeded();
    final settings = ref.watch(settingsProvider);
    final theme = Theme.of(context);
    final health = _health;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('🎬 视频生成', style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(
              '创作工坊视频页签的后端。主路线 = 本地壳（tools/videogen-server '
              ':8901，Windows 16GB 走 LTX-2B/Wan1.3B 快档，DGX Spark 走 '
              'Wan2.1-14B 质量档）；模型名填 `api:<id>` 切网关兜底档（走下方'
              '网关地址+网关 key，免本机大模型）。⚠️ 与图像/音乐生成共用 16GB '
              '显存，同开必爆——错峰使用。',
              style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: const Text('启用视频生成', style: TextStyle(fontSize: 14)),
              subtitle: const Text('关闭后工坊视频页签提示未启用、引擎条不探测',
                  style: TextStyle(fontSize: 12)),
              value: settings.workshopVideoEnabled,
              onChanged: (v) => _notifier.setWorkshopVideoEnabled(v),
            ),
            DropdownButtonFormField<String>(
              key: ValueKey('vidmodel_${settings.workshopVideoModel}'),
              value: kVideoGenModels.contains(settings.workshopVideoModel)
                  ? settings.workshopVideoModel
                  : kVideoGenDefaultModel,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: '模型档（api: 前缀 = 网关兜底）',
                isDense: true,
                border: OutlineInputBorder(),
              ),
              items: [
                for (final m in kVideoGenModels)
                  DropdownMenuItem(
                      value: m,
                      child: Text(m, style: const TextStyle(fontSize: 13))),
                const DropdownMenuItem(
                    value: 'api:videogen',
                    child: Text('api:videogen（网关兜底）',
                        style: TextStyle(fontSize: 13))),
              ],
              onChanged: (v) =>
                  _notifier.setWorkshopVideoModel(v ?? kVideoGenDefaultModel),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _urlCtl..text = settings.workshopVideoBaseUrl,
              decoration: InputDecoration(
                labelText: '本地壳地址',
                hintText: _apiMode
                    ? '（当前 api: 档，本地址未用）'
                    : '本机 http://127.0.0.1:8901 · 局域网/DGX http://<主机>:8901',
                isDense: true,
                border: const OutlineInputBorder(),
              ),
              style: const TextStyle(fontSize: 13),
              onChanged: _saveUrlDebounced,
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _apiUrlCtl..text = settings.workshopVideoApiBaseUrl,
              decoration: const InputDecoration(
                labelText: '网关地址（api: 档用）',
                hintText: 'https://gateway.example.com（tools/videogen-server/api_gateway.py）',
                isDense: true,
                border: OutlineInputBorder(),
              ),
              style: const TextStyle(fontSize: 13),
              onChanged: _saveApiUrlDebounced,
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: DropdownButtonFormField<int>(
                    value: kVideoGenDurations
                            .contains(settings.workshopVideoDefaultDuration)
                        ? settings.workshopVideoDefaultDuration
                        : 5,
                    decoration: const InputDecoration(
                      labelText: '默认时长',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                    items: [
                      for (final d in kVideoGenDurations)
                        DropdownMenuItem(
                            value: d,
                            child: Text('$d 秒',
                                style: const TextStyle(fontSize: 13))),
                    ],
                    onChanged: (v) {
                      if (v != null) _notifier.setWorkshopVideoDefaultDuration(v);
                    },
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: DropdownButtonFormField<String>(
                    value: kVideoGenSizes.contains(settings.workshopVideoDefaultSize)
                        ? settings.workshopVideoDefaultSize
                        : '832x480',
                    decoration: const InputDecoration(
                      labelText: '默认尺寸',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                    items: [
                      for (final z in kVideoGenSizes)
                        DropdownMenuItem(
                            value: z,
                            child: Text(z, style: const TextStyle(fontSize: 13))),
                    ],
                    onChanged: (v) {
                      if (v != null) _notifier.setWorkshopVideoDefaultSize(v);
                    },
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _keyCtl,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: '本地壳 API key（存安全存储）',
                hintText: 'VIDEGEN_API_KEY 对应值，可空',
                isDense: true,
                border: OutlineInputBorder(),
              ),
              style: const TextStyle(fontSize: 13),
              onChanged: (v) => _saveKey(kVideoGenApiKeyId, v),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _gatewayKeyCtl,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: '网关 API key（api: 档，存安全存储）',
                isDense: true,
                border: OutlineInputBorder(),
              ),
              style: const TextStyle(fontSize: 13),
              onChanged: (v) => _saveKey(kVideoGenGatewayApiKeyId, v),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                FilledButton.tonalIcon(
                  onPressed: _testing ? null : _testConnection,
                  icon: _testing
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.network_check, size: 18),
                  label: const Text('测试连接'),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    _testing
                        ? '正在测试…'
                        : (health?.message ?? '未测试'),
                    style: TextStyle(
                      fontSize: 12.5,
                      color: health == null
                          ? Colors.grey.shade600
                          : (health.ok
                              ? Colors.green.shade700
                              : theme.colorScheme.error),
                    ),
                  ),
                ),
              ],
            ),
            if (settings.workshopVideoEnabled &&
                health != null &&
                health.reachable &&
                !health.authorized)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  '⚠️ 服务可达但密钥无效：生视频会报 401。核对壳端 '
                  'VIDEOGEN_API_KEY / 网关 key。',
                  style: TextStyle(fontSize: 12, color: theme.colorScheme.error),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
