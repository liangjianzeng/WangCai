/// 视频生成服务（tools/videogen-server :8901，**异步三步**镜像音乐链）。
/// 方案见 docs/creation-workshop-plan.md §5.1（2026-11-16）。
///
/// 契约故意做成 musicgen 同款（收敛原则）：`POST /release_task` →
/// 轮询 `POST /query_result` → `GET /v1/video?path=…` 字节流下载。
/// 模型档位（同壳多模）：`ltx-video-2b`（16GB 快档）/ `wan-t2v-1.3b` /
/// `wan-i2v-1.3b`（图生视频）/ Spark 主力 `wan-t2v-14b`；`api:` 前缀走
/// tools/videogen-server/api_gateway.py 的 API 兜底翻译层（同协议）。
///
/// 纪律与音乐/图像链同源：纯 Dart + dio 零原生依赖、单飞队列（Future 链）、
/// CancelToken 真取消（掐轮询）、超时按档位分档、配置快照调用方传入、
/// 密钥不落 settings JSON（SecureApiKeyStore，id = [kVideoGenApiKeyId] /
/// 网关档 [kVideoGenGatewayApiKeyId]）。
library;

import 'dart:async' show TimeoutException;
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Windows 本机默认地址（tools/videogen-server 启动壳）。
const String kVideoGenDefaultBaseUrl = 'http://127.0.0.1:8901';

/// 时长档位（秒；消费级卡分钟级/条，档位收紧到短片体量）。
const List<int> kVideoGenDurations = [3, 5, 8];

/// 分辨率档位（WxH；16GB 卡 480p 系，Spark 上 720p 档由服务端能力表放开）。
const List<String> kVideoGenSizes = [
  '512x512',
  '480x832',
  '832x480',
  '768x768',
];

/// 模型档位（设置页下拉 / 工坊参数面板）。`api:` 前缀 = API 兜底网关。
const List<String> kVideoGenModels = [
  'ltx-video-2b',
  'wan-t2v-1.3b',
  'wan-i2v-1.3b',
  'wan-t2v-14b',
];

/// 默认模型（16GB 快档）。
const String kVideoGenDefaultModel = 'ltx-video-2b';

/// SecureApiKeyStore 密钥 id（直连壳鉴权 / API 兜底网关鉴权）。
const String kVideoGenApiKeyId = 'videogen';
const String kVideoGenGatewayApiKeyId = 'videogen-gateway';

/// 聊天直发前缀（入口①，「/影 提示词」；生图「/图 」生曲「/曲 」同款）。
const String kVideoGenSlashPrefix = '/影 ';

/// i2v 首帧图支持格式（服务端同源约束）。
bool videoGenSupportedImagePath(String path) {
  final lower = path.toLowerCase();
  return lower.endsWith('.png') ||
      lower.endsWith('.jpg') ||
      lower.endsWith('.jpeg') ||
      lower.endsWith('.webp');
}

/// 一次视频生成调用的配置快照（调用方组装，[apiKey] 仅内存态）。
class VideoGenConfig {
  final bool enabled;
  final String baseUrl;
  final String model;
  final int defaultDuration;
  final String defaultSize;
  final String apiKey;

  const VideoGenConfig({
    required this.enabled,
    required this.baseUrl,
    this.model = kVideoGenDefaultModel,
    this.defaultDuration = 5,
    this.defaultSize = '832x480',
    this.apiKey = '',
  });

  String get effectiveBaseUrl {
    final t = baseUrl.trim();
    if (t.isNotEmpty) {
      return t.endsWith('/') ? t.substring(0, t.length - 1) : t;
    }
    if (Platform.isWindows) return kVideoGenDefaultBaseUrl;
    return '';
  }

  bool get isConfigured => enabled && effectiveBaseUrl.isNotEmpty;
  bool get isApiMode => model.trim().startsWith('api:');

  int get effectiveDuration =>
      kVideoGenDurations.contains(defaultDuration) ? defaultDuration : 5;
  String get effectiveSize =>
      kVideoGenSizes.contains(defaultSize) ? defaultSize : '832x480';
}

/// 一次成功生成的结果（mp4 已落盘 + sidecar）。
class VideoGenResult {
  final String path;
  final int seed;
  final int duration;
  final int fps;
  final String size;
  final Map<String, dynamic> metas;
  final int ms;
  final String prompt;
  final String imagePath; // i2v 首帧（t2v 空）
  final String model;

  const VideoGenResult({
    required this.path,
    required this.seed,
    required this.duration,
    required this.fps,
    required this.size,
    required this.metas,
    required this.ms,
    required this.prompt,
    required this.imagePath,
    required this.model,
  });

  /// genMeta 契约（kind=='video' 驱动工坊/气泡渲染，音乐链同源形状）。
  Map<String, dynamic> metaJson() => {
        'kind': 'video',
        'seed': seed,
        'duration': duration,
        'fps': fps,
        'size': size,
        'format': 'mp4',
        'ms': ms,
        'model': model,
        'prompt': prompt,
        'image': imagePath,
        'metas': metas,
      };
}

class VideoGenErrorKind {
  final String name;
  const VideoGenErrorKind._(this.name);

  static const notConfigured = VideoGenErrorKind._('notConfigured');
  static const unreachable = VideoGenErrorKind._('unreachable');
  static const timeout = VideoGenErrorKind._('timeout');
  static const unauthorized = VideoGenErrorKind._('unauthorized');
  static const serverBusy = VideoGenErrorKind._('serverBusy');
  static const server = VideoGenErrorKind._('server');
  static const decode = VideoGenErrorKind._('decode');
  static const cancelled = VideoGenErrorKind._('cancelled');

  @override
  String toString() => name;
}

class VideoGenException implements Exception {
  final VideoGenErrorKind kind;
  final String message;
  VideoGenException(this.kind, this.message);

  @override
  String toString() => 'VideoGenException(${kind.name}: $message)';
}

/// 引擎健康（引擎状态条消费；形状对齐 musicgen 含装载态）。
class VideoGenHealth {
  final bool reachable;
  final bool authorized;
  final List<String> models;
  final String message;
  final bool? modelsInitialized;
  final String loadedModel;
  const VideoGenHealth({
    required this.reachable,
    required this.authorized,
    this.models = const [],
    required this.message,
    this.modelsInitialized,
    this.loadedModel = '',
  });

  bool get ok => reachable && authorized;
}

class _VideoTaskResult {
  final int status;
  final String fileUrl;
  final String seedValue;
  final Map<String, dynamic> metas;
  const _VideoTaskResult(
      {required this.status,
      this.fileUrl = '',
      this.seedValue = '',
      this.metas = const {}});
}

class VideoGenService {
  VideoGenService({Dio? dio})
      : _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 10),
              // 长请求：超时分档在请求级 Future.timeout 与轮询预算（音乐同款）。
            ));

  static final VideoGenService _default = VideoGenService();
  static VideoGenService? instanceOverrideForTest;
  static VideoGenService get instance => instanceOverrideForTest ?? _default;

  final Dio _dio;

  /// 测试注入口：文档目录（单测不走 path_provider）。
  static Future<Directory> Function()? docsDirOverride;

  /// 轮询间隔（测试注入口；生产 2s——视频比音乐更长，3s 更省）。
  static Duration pollInterval = const Duration(seconds: 3);

  Future<void> _queueTail = Future<void>.value();
  CancelToken? _activeToken;
  bool get hasActive => _activeToken != null;
  void cancelActive() => _activeToken?.cancel('用户取消');

  /// 队列化生成一条视频。[imagePath] 非空 = i2v 首帧；[bgmPath] 非空 =
  /// 成片壳端 ffmpeg mux 配乐（方案 v2.1 §5.1 音乐→BGM 链；ffmpeg 归壳，
  /// app 零携带——§11.3 拍板）。[parents] = lineage（首帧/BGM/母音乐资产
  /// 回链，写 sidecar.params.parents，画廊徽标/删除提示数据源）。
  Future<VideoGenResult> generate({
    required VideoGenConfig config,
    required String prompt,
    String? imagePath,
    int? durationSec,
    String? size,
    int? fps,
    int? seed,
    String source = 'workshop',
    String? bgmPath,
    List<Map<String, String>>? parents,
  }) {
    return _enqueue(() => _generate(config, prompt, imagePath, durationSec,
        size, fps, seed, source, bgmPath, parents));
  }

  /// 片段装配（MV 成片，方案 §5.1/§11.2）：壳端 `/assemble` ffmpeg concat
  /// + 可选 BGM mux。clipPaths 按分镜序；bgmPath 非空 = 配乐淡出合成。
  Future<VideoGenResult> assemble({
    required VideoGenConfig config,
    required List<String> clipPaths,
    String? bgmPath,
    int fadeSec = 2,
    String prompt = '',
    String source = 'mv',
  }) {
    return _enqueue(() => _assemble(
        config, clipPaths, bgmPath, fadeSec, prompt, source));
  }

  Future<T> _enqueue<T>(Future<T> Function() job) {
    final run = _queueTail.then((_) => job());
    _queueTail = run.then<void>((_) {}, onError: (_) {});
    return run;
  }

  Future<VideoGenResult> _generate(
    VideoGenConfig config,
    String prompt,
    String? imagePath,
    int? durationSec,
    String? size,
    int? fps,
    int? seed,
    String source,
    String? bgmPath,
    List<Map<String, String>>? parents,
  ) async {
    final promptTrimmed = prompt.trim();
    if (promptTrimmed.isEmpty) {
      throw VideoGenException(VideoGenErrorKind.notConfigured, '描述为空');
    }
    if (!config.isConfigured) {
      throw VideoGenException(
          VideoGenErrorKind.notConfigured,
          config.enabled
              ? '未配置服务地址（设置 → API 接入 → 视频生成）'
              : '视频生成未启用（设置 → API 接入 → 视频生成）');
    }
    final hasImage = imagePath != null && imagePath.trim().isNotEmpty;
    if (hasImage && !videoGenSupportedImagePath(imagePath)) {
      throw VideoGenException(
          VideoGenErrorKind.notConfigured, '首帧图仅支持 png/jpg/jpeg/webp');
    }
    final base = config.effectiveBaseUrl;
    final model = config.model.trim();
    final duration = durationSec ?? config.effectiveDuration;
    final effSize = kVideoGenSizes.contains(size) ? size! : config.effectiveSize;
    final effFps = (fps != null && fps >= 8 && fps <= 32) ? fps : 24;
    final token = CancelToken();
    _activeToken = token;
    final sw = Stopwatch()..start();
    try {
      // ---- ① 提交 ----
      final dynamic taskId;
      try {
        final resp = await _dio
            .post<dynamic>(
              '$base/release_task',
              options: Options(
                headers: {
                  if (config.apiKey.isNotEmpty)
                    'Authorization': 'Bearer ${config.apiKey}',
                },
                sendTimeout: const Duration(seconds: 30),
                receiveTimeout: const Duration(seconds: 30),
              ),
              cancelToken: token,
              data: {
                if (model.isNotEmpty) 'model': model,
                'prompt': promptTrimmed,
                if (hasImage) 'image_path': imagePath.trim(),
                if (bgmPath != null && bgmPath.trim().isNotEmpty)
                  'bgm_path': bgmPath.trim(),
                'duration': duration,
                'size': effSize,
                'fps': effFps,
                'batch_size': 1,
                if (seed != null) ...{
                  'use_random_seed': false,
                  'seed': seed,
                },
              },
            )
            .timeout(const Duration(seconds: 60));
        final data = _unwrap(resp.data);
        final dynamic id = data is Map ? data['task_id'] : null;
        if (id is! String || id.isEmpty) {
          throw VideoGenException(VideoGenErrorKind.decode, '响应缺少 task_id');
        }
        taskId = id;
      } on TimeoutException {
        throw VideoGenException(
            VideoGenErrorKind.timeout, '提交任务超时（服务可能未启动）');
      } on DioException catch (e) {
        throw _fromDio(e);
      }

      // ---- ② 轮询 ----
      final task = await _pollUntilDone(base, config.apiKey, taskId as String,
          timeoutForDuration(duration), token, sw);
      final fileUrl = task.fileUrl;
      if (fileUrl.isEmpty) {
        throw VideoGenException(VideoGenErrorKind.decode, '结果缺少视频地址');
      }
      final absolute = fileUrl.startsWith('http')
          ? fileUrl
          : '$base${fileUrl.startsWith('/') ? '' : '/'}$fileUrl';
      final Response<List<int>> resp;
      try {
        resp = await _dio.get<List<int>>(
          absolute,
          options: Options(
            headers: {
              if (config.apiKey.isNotEmpty)
                'Authorization': 'Bearer ${config.apiKey}',
            },
            responseType: ResponseType.bytes,
            sendTimeout: const Duration(seconds: 30),
            receiveTimeout: const Duration(seconds: 300),
          ),
          cancelToken: token,
        );
      } on DioException catch (e) {
        throw _fromDio(e);
      }
      final bytes = resp.data;
      if (bytes == null || bytes.isEmpty) {
        throw VideoGenException(VideoGenErrorKind.decode, '视频下载为空');
      }
      final dir = await _dayDir();
      final seedInt = int.tryParse(task.seedValue.split(',').first.trim()) ??
          Random().nextInt(1 << 31);
      final ts = DateTime.now().millisecondsSinceEpoch;
      final file = File(p.join(dir.path, 'vid-$ts-$seedInt.mp4'));
      await file.writeAsBytes(bytes, flush: true);
      // sidecar（画廊回放数据源；best-effort）。
      try {
        await File('${file.path}.json').writeAsString(
          jsonEncode({
            'mode': 'video',
            'prompt': promptTrimmed,
            'params': {
              'duration': duration,
              'size': effSize,
              'fps': effFps,
              'seed': seedInt,
              if (hasImage) 'image': imagePath.trim(),
              if (bgmPath != null && bgmPath.trim().isNotEmpty)
                'bgm': bgmPath.trim(),
              if (parents != null && parents.isNotEmpty) 'parents': parents,
            },
            'model': model.isEmpty ? 'server-default' : model,
            'engine': 'videogen',
            'source': source,
            'createdAt': DateTime.now().toIso8601String(),
          }),
          flush: true,
        );
      } catch (_) {}
      sw.stop();
      return VideoGenResult(
        path: file.path,
        seed: seedInt,
        duration: (task.metas['duration'] as num?)?.toInt() ?? duration,
        fps: (task.metas['fps'] as num?)?.toInt() ?? effFps,
        size: effSize,
        metas: task.metas,
        ms: sw.elapsedMilliseconds,
        prompt: promptTrimmed,
        imagePath: hasImage ? imagePath.trim() : '',
        model: model.isEmpty ? kVideoGenDefaultModel : model,
      );
    } on VideoGenException {
      rethrow;
    } on DioException catch (e) {
      throw _fromDio(e);
    } finally {
      _activeToken = null;
    }
  }

  /// `/assemble` 契约（壳端 patch，方案 §5.1）：POST {clip_paths[],
  /// bgm_path?, fade_sec?} → 同 release_task 形状（task_id → query_result
  /// → GET file）。失败 = VideoGenException（UI 降级「无 BGM 成片+提示」）。
  Future<VideoGenResult> _assemble(
    VideoGenConfig config,
    List<String> clipPaths,
    String? bgmPath,
    int fadeSec,
    String prompt,
    String source,
  ) async {
    if (clipPaths.isEmpty) {
      throw VideoGenException(VideoGenErrorKind.notConfigured, '片段列表为空');
    }
    if (!config.isConfigured) {
      throw VideoGenException(VideoGenErrorKind.notConfigured,
          '未配置视频服务（工坊 → 多模态设置 → 视频生成）');
    }
    final base = config.effectiveBaseUrl;
    final hasBgm = bgmPath != null && bgmPath.trim().isNotEmpty;
    final token = CancelToken();
    _activeToken = token;
    final sw = Stopwatch()..start();
    try {
      final dynamic taskId;
      try {
        final resp = await _dio
            .post<dynamic>(
              '$base/assemble',
              options: Options(
                headers: {
                  if (config.apiKey.isNotEmpty)
                    'Authorization': 'Bearer ${config.apiKey}',
                },
                sendTimeout: const Duration(seconds: 30),
                receiveTimeout: const Duration(seconds: 30),
              ),
              cancelToken: token,
              data: {
                'clip_paths': clipPaths,
                if (hasBgm) 'bgm_path': bgmPath.trim(),
                'fade_sec': fadeSec.clamp(0, 10),
              },
            )
            .timeout(const Duration(seconds: 60));
        final data = _unwrap(resp.data);
        final dynamic id = data is Map ? data['task_id'] : null;
        if (id is! String || id.isEmpty) {
          throw VideoGenException(VideoGenErrorKind.decode, '响应缺少 task_id');
        }
        taskId = id;
      } on TimeoutException {
        throw VideoGenException(VideoGenErrorKind.timeout, '装配任务提交超时');
      } on DioException catch (e) {
        throw _fromDio(e);
      }

      final task = await _pollUntilDone(base, config.apiKey, taskId as String,
          const Duration(seconds: 300), token, sw);
      final fileUrl = task.fileUrl;
      if (fileUrl.isEmpty) {
        throw VideoGenException(VideoGenErrorKind.decode, '成片缺少地址');
      }
      final absolute = fileUrl.startsWith('http')
          ? fileUrl
          : '$base${fileUrl.startsWith('/') ? '' : '/'}$fileUrl';
      final Response<List<int>> resp;
      try {
        resp = await _dio.get<List<int>>(
          absolute,
          options: Options(
            headers: {
              if (config.apiKey.isNotEmpty)
                'Authorization': 'Bearer ${config.apiKey}',
            },
            responseType: ResponseType.bytes,
            sendTimeout: const Duration(seconds: 30),
            receiveTimeout: const Duration(seconds: 300),
          ),
          cancelToken: token,
        );
      } on DioException catch (e) {
        throw _fromDio(e);
      }
      final bytes = resp.data;
      if (bytes == null || bytes.isEmpty) {
        throw VideoGenException(VideoGenErrorKind.decode, '成片下载为空');
      }
      final dir = await _dayDir();
      final ts = DateTime.now().millisecondsSinceEpoch;
      final file = File(p.join(dir.path, 'mv-$ts.mp4'));
      await file.writeAsBytes(bytes, flush: true);
      try {
        await File('${file.path}.json').writeAsString(
          jsonEncode({
            'mode': 'video',
            'prompt': prompt,
            'params': {
              'duration': (task.metas['duration'] as num?)?.toInt() ?? 0,
              'kind': 'mv',
              if (hasBgm) 'bgm': bgmPath.trim(),
              'parents': [
                for (final c in clipPaths) {'path': c, 'role': 'clip'},
                if (hasBgm) {'path': bgmPath.trim(), 'role': 'sourceMusic'},
              ],
            },
            'model': 'assemble',
            'engine': 'videogen',
            'source': source,
            'createdAt': DateTime.now().toIso8601String(),
          }),
          flush: true,
        );
      } catch (_) {}
      sw.stop();
      return VideoGenResult(
        path: file.path,
        seed: int.tryParse(task.seedValue.split(',').first.trim()) ?? 0,
        duration: (task.metas['duration'] as num?)?.toInt() ?? 0,
        fps: (task.metas['fps'] as num?)?.toInt() ?? 0,
        size: task.metas['size']?.toString() ?? '',
        metas: task.metas,
        ms: sw.elapsedMilliseconds,
        prompt: prompt,
        imagePath: '',
        model: 'assemble',
      );
    } on VideoGenException {
      rethrow;
    } on DioException catch (e) {
      throw _fromDio(e);
    } finally {
      _activeToken = null;
    }
  }

  Future<_VideoTaskResult> _pollUntilDone(
    String base,
    String apiKey,
    String taskId,
    Duration budget,
    CancelToken token,
    Stopwatch sw,
  ) async {
    final deadline = DateTime.now().add(budget);
    while (true) {
      if (token.isCancelled) {
        throw VideoGenException(VideoGenErrorKind.cancelled, '已取消');
      }
      if (DateTime.now().isAfter(deadline)) {
        throw VideoGenException(
            VideoGenErrorKind.timeout,
            '生成超时（预算 ${budget.inSeconds}s，含排队；已等 '
            '${(sw.elapsedMilliseconds / 1000).toStringAsFixed(0)}s——'
            '消费级卡出片分钟级，可切快档 ltx-video-2b 或缩小尺寸）');
      }
      await Future<void>.delayed(pollInterval);
      if (token.isCancelled) {
        throw VideoGenException(VideoGenErrorKind.cancelled, '已取消');
      }
      final dynamic list;
      try {
        final resp = await _dio
            .post<dynamic>(
              '$base/query_result',
              options: Options(
                headers: {
                  if (apiKey.isNotEmpty) 'Authorization': 'Bearer $apiKey',
                },
                sendTimeout: const Duration(seconds: 15),
                receiveTimeout: const Duration(seconds: 15),
              ),
              cancelToken: token,
              data: {'task_id_list': [taskId]},
            )
            .timeout(const Duration(seconds: 20));
        list = _unwrap(resp.data);
      } on DioException catch (e) {
        final ex = _fromDio(e);
        if (ex.kind == VideoGenErrorKind.cancelled) rethrow;
        if (DateTime.now().isAfter(deadline)) {
          throw VideoGenException(VideoGenErrorKind.timeout, ex.message);
        }
        continue; // 抖动自愈（音乐链同款）
      }
      if (list is! List || list.isEmpty) continue;
      final entry = list.first;
      final status = (entry is Map ? entry['status'] : null) as int?;
      if (status == null || status == 0) continue;
      final resultStr = entry is Map ? entry['result'] : null;
      var fileUrl = '';
      var seedValue = '';
      var metas = const <String, dynamic>{};
      var innerStatus = status;
      if (resultStr is String && resultStr.isNotEmpty) {
        try {
          final decoded = jsonDecode(resultStr);
          if (decoded is List && decoded.isNotEmpty) {
            final item = decoded.first;
            if (item is Map) {
              fileUrl = item['file']?.toString() ?? '';
              seedValue = item['seed_value']?.toString() ?? '';
              final m = item['metas'];
              if (m is Map) metas = Map<String, dynamic>.from(m);
              final s = item['status'];
              if (s is int) innerStatus = s;
            }
          }
        } on FormatException {
          if (status == 1) continue; // 半态续轮
        }
      }
      if (innerStatus == 1 || (status == 1 && fileUrl.isNotEmpty)) {
        return _VideoTaskResult(
            status: 1, fileUrl: fileUrl, seedValue: seedValue, metas: metas);
      }
      if (innerStatus == 2 || status == 2) {
        throw VideoGenException(
            VideoGenErrorKind.server, '服务端生成失败（task $taskId）');
      }
    }
  }

  dynamic _unwrap(dynamic body) {
    if (body is Map) {
      if (body.containsKey('data') && body.containsKey('code')) {
        return body['data'];
      }
      return body;
    }
    return null;
  }

  /// 测试可见的错误映射入口（错误码→kind 是契约面，单测钉死用）。
  /// 命名即纪律，与 instanceOverrideForTest 同款，不引 meta 包注解。
  VideoGenException fromDioForTest(DioException e) => _fromDio(e);

  VideoGenException _fromDio(DioException e) {
    if (CancelToken.isCancel(e)) {
      return VideoGenException(VideoGenErrorKind.cancelled, '已取消');
    }
    final code = e.response?.statusCode ?? 0;
    final detail = (() {
      final d = e.response?.data;
      if (d is Map && d['detail'] != null) return d['detail'].toString();
      return '';
    })();
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.transformTimeout:
        return VideoGenException(
            VideoGenErrorKind.timeout, '连接超时（服务可能未启动）');
      case DioExceptionType.connectionError:
        return VideoGenException(VideoGenErrorKind.unreachable,
            '服务不可达（请确认 tools/videogen-server 已启动；跨机访问需防火墙放行 8901）');
      case DioExceptionType.badResponse:
        if (code == 401 || code == 403) {
          return VideoGenException(
              VideoGenErrorKind.unauthorized, '鉴权失败（API key 错误或已吊销）');
        }
        if (code == 429) {
          return VideoGenException(
              VideoGenErrorKind.serverBusy,
              detail.isNotEmpty ? '服务端正忙：$detail' : '服务端队列已满（429）');
        }
        return VideoGenException(VideoGenErrorKind.server,
            detail.isNotEmpty ? '服务端错误（HTTP $code）：$detail' : '服务端错误（HTTP $code）');
      case DioExceptionType.cancel:
        return VideoGenException(VideoGenErrorKind.cancelled, '已取消');
      case DioExceptionType.badCertificate:
        return VideoGenException(VideoGenErrorKind.unreachable, '证书校验失败');
      case DioExceptionType.unknown:
        return VideoGenException(
            VideoGenErrorKind.unreachable, '网络错误：${e.message ?? e.error ?? ''}');
    }
  }

  /// 超时预算按档位分档：≤5s → 600s；>5s → 900s（消费级卡出片分钟级）。
  static Duration timeoutForDuration(int durationSec) {
    if (durationSec <= 5) return const Duration(seconds: 600);
    return const Duration(seconds: 900);
  }

  /// 健康检查（形状对齐 musicgen）：`GET {base}/health` 可达 + 装载态；
  /// `GET {base}/v1/models` 鉴权 + 档位列表。任何异常折算成结论，绝不抛。
  Future<VideoGenHealth> checkHealth(VideoGenConfig config) async {
    final base = config.effectiveBaseUrl;
    if (!config.enabled || base.isEmpty) {
      return const VideoGenHealth(
          reachable: false, authorized: false, message: '未启用或未配置地址');
    }
    bool? modelsInitialized;
    var loadedModel = '';
    try {
      final resp = await _dio.get<dynamic>('$base/health',
          options: Options(
              receiveTimeout: const Duration(seconds: 6),
              sendTimeout: const Duration(seconds: 6)));
      final data = _unwrap(resp.data);
      final dynamic status = data is Map ? data['status'] : null;
      if (status != null && status != 'ok') {
        return VideoGenHealth(
            reachable: true,
            authorized: false,
            message: '服务状态异常（status=$status）');
      }
      if (data is Map) {
        final mi = data['models_initialized'];
        modelsInitialized = mi is bool ? mi : null;
        loadedModel = data['loaded_model']?.toString() ?? '';
      }
    } on DioException catch (e) {
      final ex = _fromDio(e);
      return VideoGenHealth(
          reachable: false,
          authorized: false,
          message: ex.kind == VideoGenErrorKind.timeout
              ? '服务无响应（超时）'
              : '服务不可达：${ex.message}');
    } catch (e) {
      return VideoGenHealth(
          reachable: false, authorized: false, message: '服务不可达：$e');
    }
    try {
      final resp = await _dio.get<dynamic>('$base/v1/models',
          options: Options(headers: {
            if (config.apiKey.isNotEmpty)
              'Authorization': 'Bearer ${config.apiKey}',
          }, receiveTimeout: const Duration(seconds: 6)));
      final data = _unwrap(resp.data);
      final ids = <String>[];
      final dynamic models = data is Map ? data['models'] : null;
      final dynamic list =
          models is List ? models : (data is Map ? data['data'] : null);
      if (list is List) {
        for (final e in list) {
          final dynamic id = e is Map ? (e['name'] ?? e['id']) : null;
          if (id is String && id.isNotEmpty) ids.add(id);
        }
      }
      return VideoGenHealth(
          reachable: true,
          authorized: true,
          models: ids,
          modelsInitialized: modelsInitialized,
          loadedModel: loadedModel,
          message: ids.isEmpty ? '已连接' : '已连接（${ids.length} 个模型档）');
    } on DioException catch (e) {
      final code = e.response?.statusCode ?? 0;
      if (code == 401 || code == 403) {
        return const VideoGenHealth(
            reachable: true,
            authorized: false,
            message: '服务可达，但 API key 无效（401）');
      }
      return VideoGenHealth(
          reachable: true,
          authorized: true,
          modelsInitialized: modelsInitialized,
          loadedModel: loadedModel,
          message: '已连接（模型列表不可用：HTTP $code）');
    } catch (e) {
      return VideoGenHealth(
          reachable: true,
          authorized: true,
          modelsInitialized: modelsInitialized,
          loadedModel: loadedModel,
          message: '已连接（模型列表不可用：$e）');
    }
  }

  /// 落盘目录：documents/videogen/YYYYMMDD/（imagegen/musicgen 同款布局）。
  static Future<Directory> _dayDir() async {
    final override = docsDirOverride;
    final docs = override != null
        ? await override()
        : await getApplicationDocumentsDirectory();
    final now = DateTime.now();
    final mm = now.month.toString().padLeft(2, '0');
    final dd = now.day.toString().padLeft(2, '0');
    final dir = Directory(p.join(docs.path, 'videogen', '${now.year}$mm$dd'));
    if (!dir.existsSync()) await dir.create(recursive: true);
    return dir;
  }
}
