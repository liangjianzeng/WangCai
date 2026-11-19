/// 资产库索引（creation-workshop-plan §3.6/§4.2）。
///
/// 数据源是**文件系统本身**：扫描 `documents/{imagegen,musicgen,videogen}/
/// YYYYMMDD/`（三 service 的落盘约定即真源），sidecar `*.json`（service 写）
/// 提供参数回放数据；无 sidecar 的旧资产照常展示（仅回放置灰）。
/// 用户标记（收藏/最近打开）写 `documents/wc_assets_marks.json` 单文件
/// （不污染生成侧 sidecar；文件量级数千，索引全内存懒扫 + mtime 增量）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// 资产模态。
enum AssetMode { music, image, video }

AssetMode? assetModeOf(String mode) {
  switch (mode) {
    case 'music':
      return AssetMode.music;
    case 'image':
      return AssetMode.image;
    case 'video':
      return AssetMode.video;
    default:
      return null;
  }
}

/// 单条资产（画廊渲染与参数回放的数据单元）。
class AssetEntry {
  final AssetMode mode;
  final String path;
  final DateTime createdAt;
  final int bytes;

  /// sidecar 内容（无 sidecar 为 null——展示照常，回放置灰）。
  final Map<String, dynamic>? sidecar;

  /// 用户标记。
  final bool favorite;
  final DateTime? lastOpened;

  AssetEntry({
    required this.mode,
    required this.path,
    required this.createdAt,
    required this.bytes,
    this.sidecar,
    this.favorite = false,
    this.lastOpened,
  });

  String get name => p.basename(path);

  /// 可参数回放 = 有 sidecar.params。
  bool get replayable => sidecar?['params'] is Map;

  Map<String, dynamic> get params =>
      sidecar?['params'] is Map ? Map<String, dynamic>.from(sidecar!['params'] as Map) : const {};
  String get prompt => sidecar?['prompt']?.toString() ?? '';
  String get model => sidecar?['model']?.toString() ?? '';
  String get source => sidecar?['source']?.toString() ?? 'chat';

  /// 清理建议判据（§8 风险表：阈值天数未开且未收藏；天数设置面 galleryCleanupDays）。
  bool staleForCleanup(DateTime now, {int days = 90}) {
    if (favorite) return false;
    final ref = lastOpened ?? createdAt;
    return now.difference(ref).inDays > days;
  }

  // ---- lineage 徽标位（方案 v2.1 §5.2；画廊卡片 🎵/🖼/🎬 徽标数据源）----

  bool get hasBgm => params['bgm']?.toString().isNotEmpty ?? false;
  bool get hasFirstFrame => params['image']?.toString().isNotEmpty ?? false;
  bool get isMv => params['kind']?.toString() == 'mv';
  List<dynamic> get parentList =>
      params['parents'] is List ? params['parents'] as List : const [];
}

class AssetStore {
  AssetStore();

  /// 测试注入口：文档目录（单测不走 path_provider；三 service 同款惯例）。
  static Future<Directory> Function()? docsDirOverride;

  /// 模态 → 落盘子目录名（与三 service _dayDir 同源约定）。
  static const Map<AssetMode, String> _modeDirName = {
    AssetMode.music: 'musicgen',
    AssetMode.image: 'imagegen',
    AssetMode.video: 'videogen',
  };

  /// 模态可生成扩展名（扫描过滤；sidecar 是 `<file>.json` 不单独成条）。
  static const Map<AssetMode, Set<String>> _modeExts = {
    AssetMode.music: {'mp3', 'wav', 'flac'},
    AssetMode.image: {'png', 'jpg', 'jpeg', 'webp'},
    AssetMode.video: {'mp4', 'mov', 'webm'},
  };

  Future<Directory> _docsDir() async {
    final override = docsDirOverride;
    return override != null ? await override() : await getApplicationDocumentsDirectory();
  }

  Future<Directory> modeRoot(AssetMode mode) async {
    final docs = await _docsDir();
    return Directory(p.join(docs.path, _modeDirName[mode]!));
  }

  Future<File> _marksFile() async {
    final docs = await _docsDir();
    return File(p.join(docs.path, 'wc_assets_marks.json'));
  }

  // ---- 标记（收藏/最近打开）：单 json，读写失败静默降级（画廊照常）----
  // 键统一 canonicalize：Windows 上 listSync 回反斜杠、chat 气泡/深链手工
  // 拼接常带正斜杠——不归一就是「收藏点了没生效」的根因（2026-11-16 单测
  // 实锤，正反斜杠两串键永不相见）。
  static String _markKey(String path) => p.canonicalize(path);

  Map<String, dynamic> _marksCache = {};
  DateTime? _marksLoadedAt;

  Future<void> _ensureMarks() async {
    if (_marksLoadedAt != null &&
        DateTime.now().difference(_marksLoadedAt!).inSeconds < 5) {
      return;
    }
    try {
      final f = await _marksFile();
      if (await f.exists()) {
        final j = jsonDecode(await f.readAsString());
        if (j is Map) _marksCache = Map<String, dynamic>.from(j);
      }
    } catch (_) {
      _marksCache = {};
    }
    _marksLoadedAt = DateTime.now();
  }

  Future<void> _writeMarks() async {
    try {
      final f = await _marksFile();
      if (!await f.parent.exists()) await f.parent.create(recursive: true);
      await f.writeAsString(jsonEncode(_marksCache), flush: true);
    } catch (_) {}
  }

  Future<void> toggleFavorite(String path) async {
    await _ensureMarks();
    final key = _markKey(path);
    final cur = _marksCache[key];
    final m = cur is Map ? Map<String, dynamic>.from(cur) : <String, dynamic>{};
    m['fav'] = !(m['fav'] == true);
    _marksCache[key] = m;
    _marksLoadedAt = null; // 立即失效缓存，刷新即见。
    await _writeMarks();
  }

  Future<void> touchOpened(String path) async {
    await _ensureMarks();
    final key = _markKey(path);
    final cur = _marksCache[key];
    final m = cur is Map ? Map<String, dynamic>.from(cur) : <String, dynamic>{};
    m['opened'] = DateTime.now().toIso8601String();
    _marksCache[key] = m;
    _marksLoadedAt = null;
    await _writeMarks();
  }

  /// 删除资产：主文件 + sidecar `.json` + 标记（收藏/打开史）一并清除。
  /// 文件系统异常（占用等）原样上抛给调用方折算 UI 文案；主文件本不存在
  /// 视为成功（幂等——清理建议里并发已删的场景不报错）。返回主文件此前
  /// 是否存在（UI「已删除/已清理」措辞共用）。
  Future<bool> deleteAsset(AssetEntry a) async {
    await _ensureMarks();
    final f = File(a.path);
    final existed = await f.exists();
    if (existed) await f.delete();
    try {
      final side = File('${a.path}.json');
      if (await side.exists()) await side.delete();
    } catch (_) {}
    _marksCache.remove(_markKey(a.path));
    _marksLoadedAt = null; // 立即失效缓存，刷新即见。
    await _writeMarks();
    return existed;
  }

  // ---- 扫描 ----

  /// 扫描某模态全部资产（按 createdAt 倒序；目录不存在回空表）。
  /// 懒扫全量：数千文件量级一次 <100ms（DoD：画廊不卡 UI 靠分页渲染，不靠
  /// 索引截断）；mtime 增量留给真机反馈后再上（YAGNI 优先）。
  Future<List<AssetEntry>> scan(AssetMode mode) async {
    await _ensureMarks();
    final root = await modeRoot(mode);
    if (!await root.exists()) return const [];
    final exts = _modeExts[mode]!;
    final out = <AssetEntry>[];
    for (final day in root.listSync().whereType<Directory>()) {
      for (final f in day.listSync().whereType<File>()) {
        final base = p.basename(f.path);
        if (base.endsWith('.json')) continue; // sidecar
        final ext = p.extension(base).replaceFirst('.', '').toLowerCase();
        if (!exts.contains(ext)) continue;
        DateTime createdAt;
        try {
          createdAt = await f.lastModified();
        } catch (_) {
          createdAt = DateTime.fromMillisecondsSinceEpoch(0);
        }
        Map<String, dynamic>? sidecar;
        try {
          final side = File('${f.path}.json');
          if (await side.exists()) {
            final j = jsonDecode(await side.readAsString());
            if (j is Map) sidecar = Map<String, dynamic>.from(j);
          }
        } catch (_) {}
        final mark = _marksCache[_markKey(f.path)];
        DateTime? opened;
        if (mark is Map && mark['opened'] is String) {
          opened = DateTime.tryParse(mark['opened'] as String);
        }
        out.add(AssetEntry(
          mode: mode,
          path: f.path,
          createdAt: createdAt,
          bytes: await _safeLength(f),
          sidecar: sidecar,
          favorite: mark is Map && mark['fav'] == true,
          lastOpened: opened,
        ));
      }
    }
    out.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return out;
  }

  /// 一次扫全部三模态（画廊统一视图）。
  Future<List<AssetEntry>> scanAll() async {
    final all = <AssetEntry>[];
    for (final m in AssetMode.values) {
      all.addAll(await scan(m));
    }
    all.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return all;
  }

  Future<int> _safeLength(File f) async {
    try {
      return await f.length();
    } catch (_) {
      return 0;
    }
  }

  /// 清理建议（画廊卡片用：超阈值天数未开未收藏；天数由「多模态设置 →
  /// 画廊策略」galleryCleanupDays 传入，默认 90 保持旧行为）。
  Future<List<AssetEntry>> cleanupSuggestions({int days = 90}) async {
    final now = DateTime.now();
    final all = await scanAll();
    return all.where((a) => a.staleForCleanup(now, days: days)).toList();
  }

  /// lineage 引用计数（方案 v2.1 §5.2）：某资产被多少条成片引用——
  /// 命中面 = 视频 sidecar params 的 parents[].path / image（首帧）/ bgm。
  /// 删除确认「被 N 个成片引用（不影响已生成文件）」提示数据源。
  Future<int> countReferences(String path) async {
    if (path.trim().isEmpty) return 0;
    // 分隔符纪律同 _markKey：scan 侧 listSync 回反斜杠、sidecar 里的路径
    // 由写入方（chat/页签/壳）成形，正斜杠照登不误——比对一律 canonicalize，
    // 否则 Windows 上删除提示永远「0 个成片引用」（2026-11-17 实锤）。
    final want = p.canonicalize(path);
    bool same(String? other) =>
        other != null && other.trim().isNotEmpty && p.canonicalize(other) == want;
    final vids = await scan(AssetMode.video);
    var n = 0;
    for (final v in vids) {
      final params = v.params;
      var hit = false;
      final parents = params['parents'];
      if (parents is List) {
        for (final e in parents) {
          if (e is Map && same(e['path']?.toString())) {
            hit = true;
            break;
          }
        }
      }
      if (!hit && (same(params['image']?.toString()) || same(params['bgm']?.toString()))) {
        hit = true;
      }
      if (hit) n++;
    }
    return n;
  }
}
