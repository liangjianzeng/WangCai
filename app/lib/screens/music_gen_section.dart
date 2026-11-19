// 设置 → API 接入 → 音乐生成（ACE-Step，tools/musicgen-server :8900）。
// image_gen_section 同款惯例：WangCai 新增件独立成文件，vendored
// settings_screen 只插一行调用。职责：启用开关 / 服务地址 / DiT 模型 /
// 默认时长 / API key（安全存储）/ 测试连接（/health 免鉴权测可达 +
// /v1/models 测 key）。生曲链路本体见 services/music_gen_service.dart。
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/settings_provider.dart';
import '../services/api_key_store.dart' show apiKeyStore;
import '../services/music_gen_service.dart';
import '../services/settings_service.dart' show InferenceSettings;

class MusicGenSection extends ConsumerStatefulWidget {
  const MusicGenSection({super.key});

  @override
  ConsumerState<MusicGenSection> createState() => _MusicGenSectionState();
}

class _MusicGenSectionState extends ConsumerState<MusicGenSection> {
  final _urlCtl = TextEditingController();
  final _modelCtl = TextEditingController();
  final _keyCtl = TextEditingController();
  bool _loadedKey = false;
  bool _testing = false;
  MusicGenHealth? _health;
  Timer? _debounce;

  /// 「测试连接」拉到的服务端 DiT 模型 id（模型名下拉数据源）。
  List<String> _models = const [];

  InferenceSettings get _settings => ref.read(settingsProvider);
  SettingsNotifier get _notifier => ref.read(settingsProvider.notifier);

  @override
  void dispose() {
    _urlCtl.dispose();
    _modelCtl.dispose();
    _keyCtl.dispose();
    _debounce?.cancel();
    super.dispose();
  }

  Future<void> _loadKeyIfNeeded() async {
    if (_loadedKey) return;
    _loadedKey = true;
    try {
      final k = await apiKeyStore.read(kMusicGenApiKeyId);
      if (mounted && k != null && k.isNotEmpty) {
        setState(() => _keyCtl.text = k);
      }
    } catch (_) {
      // 安全存储不可用（fail-open 口径）：留空，用户重填即可。
    }
  }

  void _saveUrlDebounced(String v) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 500), () {
      _notifier.setMusicGenBaseUrl(v);
    });
  }

  Future<void> _saveKey() async {
    final k = _keyCtl.text.trim();
    try {
      if (k.isEmpty) {
        await apiKeyStore.delete(kMusicGenApiKeyId);
      } else {
        await apiKeyStore.write(kMusicGenApiKeyId, k);
      }
    } catch (_) {
      // fail-open：安全存储不可用时不阻塞 UI（连接照旧可用口径）。
    }
  }

  Future<void> _testConnection() async {
    final cfg = _config();
    setState(() {
      _testing = true;
      _health = null;
    });
    final h = await MusicGenService.instance.checkHealth(cfg);
    if (mounted) {
      setState(() {
        _testing = false;
        _health = h;
        if (h.models.isNotEmpty) _models = h.models;
      });
    }
  }

  MusicGenConfig _config() {
    final s = _settings;
    return MusicGenConfig(
      enabled: s.musicGenEnabled,
      baseUrl: s.musicGenBaseUrl,
      model: s.musicGenModel,
      defaultDuration: s.musicGenDefaultDuration,
      apiKey: _keyCtl.text.trim(),
    );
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
            Text('🎵 音乐生成', style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(
              '接 ACE-Step 1.5（tools/musicgen-server，词曲唱一体，MIT 许可）。'
              '开启后聊天区可用「/曲 描述」写歌（先确认卡改词再生曲）；智能体'
              '模式获得 generate_music 工具。Windows 默认连本机 127.0.0.1:8900；'
              '其他设备手填局域网地址（防火墙放行 8900）。⚠️ 与图像生成共用'
              ' 16GB 显存，同开必爆——错峰使用。',
              style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: const Text('启用音乐生成', style: TextStyle(fontSize: 14)),
              subtitle: const Text('关闭后「/曲」入口提示未启用、工具不注册',
                  style: TextStyle(fontSize: 12)),
              value: settings.musicGenEnabled,
              onChanged: (v) => _notifier.setMusicGenEnabled(v),
            ),
            TextField(
              controller: _urlCtl
                ..text = settings.musicGenBaseUrl,
              decoration: const InputDecoration(
                labelText: '服务地址',
                hintText:
                    '本机 http://127.0.0.1:8900 · 局域网 http://192.168.x.x:8900 · '
                    '远程 http://<主机>.tailnet.ts.net:8900（tailnet 内走 http 即加密）',
                isDense: true,
                border: OutlineInputBorder(),
              ),
              style: const TextStyle(fontSize: 13),
              onChanged: _saveUrlDebounced,
            ),
            const SizedBox(height: 8),
            // 模型名：测试连接成功后是下拉选项（含「服务端缺省」空选）；
            // 没测过连接才退回手填（imagegen 同款口径）。
            if (_models.isNotEmpty)
              DropdownButtonFormField<String>(
                key: ValueKey('musmodel_${_models.join("|")}'),
                value: (_settings.musicGenModel.isEmpty ||
                        _models.contains(_settings.musicGenModel))
                    ? _settings.musicGenModel
                    : '',
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'DiT 模型',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
                items: [
                  const DropdownMenuItem(
                      value: '',
                      child: Text('（服务端缺省模型）',
                          style: TextStyle(fontSize: 13))),
                  for (final m in _models)
                    DropdownMenuItem(
                        value: m,
                        child: Text(m,
                            style: const TextStyle(fontSize: 13),
                            overflow: TextOverflow.ellipsis)),
                ],
                onChanged: (v) => _notifier.setMusicGenModel(v ?? ''),
              )
            else
              TextField(
                controller: _modelCtl..text = _settings.musicGenModel,
                decoration: const InputDecoration(
                  labelText: '模型名（可留空 = 服务端缺省；点「测试连接」可拉列表选）',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
                style: const TextStyle(fontSize: 13),
                onChanged: (v) => _notifier.setMusicGenModel(v),
              ),
            const SizedBox(height: 8),
            DropdownButtonFormField<int>(
              value: kMusicGenDurations.contains(settings.musicGenDefaultDuration)
                  ? settings.musicGenDefaultDuration
                  : 120,
              decoration: const InputDecoration(
                labelText: '默认时长',
                isDense: true,
                border: OutlineInputBorder(),
              ),
              items: [
                for (final d in kMusicGenDurations)
                  DropdownMenuItem(
                      value: d,
                      child: Text('$d 秒', style: const TextStyle(fontSize: 13))),
              ],
              onChanged: (v) {
                if (v != null) _notifier.setMusicGenDefaultDuration(v);
              },
            ),
            const SizedBox(height: 4),
            // ---- 服务端扩写（/format_input，确认卡流）----
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: const Text('歌曲蓝图扩写（先确认再生曲）',
                  style: TextStyle(fontSize: 14)),
              subtitle: const Text(
                '「/曲」发送后先由服务端 5Hz LM 把口语扩写成风格+歌词蓝图，'
                '确认卡上可改词、「用原话」或「重扩」；扩写失败自动直发，'
                '永不阻塞。需要服务端装载 LM（ACESTEP_INIT_LLM）。',
                style: TextStyle(fontSize: 12),
              ),
              value: settings.musicGenFormatEnabled,
              onChanged: (v) => _notifier.setMusicGenFormatEnabled(v),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _keyCtl,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: 'API key（存安全存储，不落设置文件）',
                hintText: 'sk-wc-…',
                isDense: true,
                border: OutlineInputBorder(),
              ),
              style: const TextStyle(fontSize: 13),
              onSubmitted: (_) => _saveKey(),
              onChanged: (_) => _saveKey(),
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
                    _statusText(health),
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
            if (settings.musicGenEnabled &&
                health != null &&
                health.reachable &&
                !health.authorized)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  '⚠️ 服务可达但密钥无效：生曲会报 401。请核对服务端 '
                  'ACESTEP_API_KEY（--api-key）。',
                  style: TextStyle(
                      fontSize: 12, color: theme.colorScheme.error),
                ),
              ),
          ],
        ),
      ),
    );
  }

  String _statusText(MusicGenHealth? h) {
    if (_testing) return '正在测试…';
    if (h == null) return '未测试';
    return h.message;
  }
}
