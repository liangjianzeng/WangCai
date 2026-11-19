/// 音乐生成服务（ACE-Step 1.5 官方 `acestep-api`，**直连原生异步协议**）。
/// 方案见 docs/music-gen-integration-plan.md（2026-11-15 评审版）。
///
/// 与生图链的关键差异（方案 §0）：
/// - **异步三步**：`POST /release_task` 拿 task_id → 2s 间隔轮询
///   `POST /query_result` → `GET /v1/audio?path=…` 下载字节流落盘。
///   整首歌 20~40s 级，轮询开销可忽略；取消 = 掐断轮询（服务端无 cancel
///   端点，任务自然完成仅占一次队列，结果丢弃）。
/// - **响应双格式都要接**：业务层包装 `{"code":200,"data":…,"error":…}`，
///   HTTP 错误层 `{"detail":"…"}`（400/401/429/500）——[MusicGenException]
///   归一化。
/// - 纪律与裁决全部照 `image_gen_service.dart`：纯 Dart + dio 零原生依赖
///   （不进平台网关）、单飞队列（Future 链，不用 package:synchronized）、
///   CancelToken 真取消、超分时长档预算、配置快照由调用方传入、密钥不落
///   settings JSON（SecureApiKeyStore，id = [kMusicGenApiKeyId]）。
library;

import 'dart:async' show TimeoutException;
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Windows 本机默认地址（tools/musicgen-server 启动壳）。Linux 端无默认，
/// 需在设置里手填局域网地址（防火墙放行 8900）。
const String kMusicGenDefaultBaseUrl = 'http://127.0.0.1:8900';

/// 生曲请求的斜杠命令前缀（与 `/图 ` 同款，由 home_screen 在发送入口消费）。
const String kMusicGenSlashPrefix = '/曲 ';

/// 允许的时长档位（秒；设置页下拉。ACE-Step 原生支持 10~600，档位收紧到
/// 一首歌体量，600s 的 10 分钟超长档留给服务端高级用法）。
const List<int> kMusicGenDurations = [30, 60, 120, 180, 300];

/// 默认模型名。**空串 = 用服务端缺省模型**（release_task 省略 model 字段）。
/// 设置页经 `GET /v1/models` 下拉选，不要求人手填注册名（imagegen 同款口径）。
const String kMusicGenDefaultModel = '';

/// SecureApiKeyStore 的密钥 id（前缀 `wangcai.apikey.` 由 store 拼）。
const String kMusicGenApiKeyId = 'acestep-music';

/// API 网关密钥 id（方案 v2.1 §6：musicgen-gateway——asyncTask 族网关
/// release_task/query_result 契约；只进 SecureApiKeyStore）。
const String kMusicGenGatewayApiKeyId = 'musicgen-gateway';

/// 一次生曲调用的配置快照（来自 InferenceSettings + 安全存储，调用方负责
/// 取新值；[apiKey] 仅内存态）。
class MusicGenConfig {
  final bool enabled;
  final String baseUrl;
  final String model;
  final int defaultDuration;
  final String apiKey;

  const MusicGenConfig({
    required this.enabled,
    required this.baseUrl,
    this.model = kMusicGenDefaultModel,
    this.defaultDuration = 120,
    this.apiKey = '',
  });

  /// 生效地址：空串时 Windows 回落本机默认，其余平台视为未配置。
  String get effectiveBaseUrl {
    final t = baseUrl.trim();
    if (t.isNotEmpty) {
      return t.endsWith('/') ? t.substring(0, t.length - 1) : t;
    }
    if (Platform.isWindows) return kMusicGenDefaultBaseUrl;
    return '';
  }

  bool get isConfigured => enabled && effectiveBaseUrl.isNotEmpty;

  /// 生效时长（脏值回落默认档）。
  int get effectiveDuration =>
      kMusicGenDurations.contains(defaultDuration) ? defaultDuration : 120;
}

/// `/format_input` 的结果（服务端 5Hz LM 增强：caption/歌词/元数据补全）。
/// 确认卡流的「扩写稿」即此结构——确认卡上歌词可编辑、风格行只读展示。
class MusicGenFormat {
  final String prompt; // 增强后 caption
  final String lyrics; // 格式化歌词（[Verse]/[Chorus] 结构标记）
  final int? duration;
  final int? bpm;
  final String keyScale;
  final String timeSignature;
  final String vocalLanguage;

  /// 扩写失败标记（[format] 任何异常都折算成 failed=true，永不阻塞——
  /// compaction 同源降级纪律；调用方直接走直发）。
  final bool failed;
  final String original;

  /// 失败原因（服务端 body error / 超时口径，仅内存 UI 展示用——
  /// 不进 [toJson]，genMeta 契约不变；用户有权知道是「服务不可用」
  /// 还是「LM 超时」，2026-11-16 「扩写生成异常」治理）。
  final String failReason;

  const MusicGenFormat({
    required this.prompt,
    required this.lyrics,
    this.duration,
    this.bpm,
    this.keyScale = '',
    this.timeSignature = '',
    this.vocalLanguage = '',
    this.failed = false,
    this.original = '',
    this.failReason = '',
  });

  /// genMeta.formatted 的 JSON 结构（确认卡契约，单真源）。
  Map<String, dynamic> toJson() => {
        'prompt': prompt,
        'lyrics': lyrics,
        if (duration != null) 'duration': duration,
        if (bpm != null) 'bpm': bpm,
        'key_scale': keyScale,
        'time_signature': timeSignature,
        'vocal_language': vocalLanguage,
      };

  static MusicGenFormat fromJson(Map<String, dynamic> j, String original) =>
      MusicGenFormat(
        prompt: j['prompt']?.toString() ?? '',
        lyrics: j['lyrics']?.toString() ?? '',
        duration: (j['duration'] as num?)?.toInt(),
        bpm: (j['bpm'] as num?)?.toInt(),
        keyScale: j['key_scale']?.toString() ?? '',
        timeSignature: j['time_signature']?.toString() ?? '',
        vocalLanguage: j['vocal_language']?.toString() ?? '',
        original: original,
      );
}

/// 一次成功生曲的结果（音频已落盘）。
class MusicGenResult {
  /// 本地 mp3 文件绝对路径。
  final String path;

  /// 实际使用的随机种子（query_result.seed_value 回读；同 seed 同参数
  /// 可复现相近歌曲，随消息存 genMeta）。
  final int seed;

  /// 实际时长（秒；服务端 metas.duration）。
  final int duration;

  /// 服务端元数据（bpm/keyscale/timesignature/genres，气泡文案与 genMeta 用）。
  final Map<String, dynamic> metas;
  final int ms;
  final String prompt;
  final String lyrics;
  final String model;

  const MusicGenResult({
    required this.path,
    required this.seed,
    required this.duration,
    required this.metas,
    required this.ms,
    required this.prompt,
    required this.lyrics,
    required this.model,
  });

  /// 溯源元数据（ChatMessage.genMeta 的 JSON 结构，单真源；kind 字段区分
  /// 音乐消息与语音回复共用的 audioPath）。
  Map<String, dynamic> metaJson() => {
        'kind': 'music',
        'seed': seed,
        'duration': duration,
        'format': 'mp3',
        'ms': ms,
        'model': model,
        'prompt': prompt,
        'lyrics': lyrics,
        'metas': metas,
      };
}

class MusicGenErrorKind {
  final String name;
  const MusicGenErrorKind._(this.name);

  static const notConfigured = MusicGenErrorKind._('notConfigured');
  static const unreachable = MusicGenErrorKind._('unreachable');
  static const timeout = MusicGenErrorKind._('timeout');
  static const unauthorized = MusicGenErrorKind._('unauthorized');
  static const serverBusy = MusicGenErrorKind._('serverBusy');
  static const server = MusicGenErrorKind._('server');
  static const decode = MusicGenErrorKind._('decode');
  static const cancelled = MusicGenErrorKind._('cancelled');

  @override
  String toString() => name;
}

class MusicGenException implements Exception {
  final MusicGenErrorKind kind;
  final String message;
  MusicGenException(this.kind, this.message);

  @override
  String toString() => 'MusicGenException(${kind.name}: $message)';
}

/// 健康检查结果（设置页「测试连接」/chip 置灰依据）。
class MusicGenHealth {
  final bool reachable;

  /// /v1/models（需 Bearer）是否通过；reachable 但 false = 密钥错误。
  final bool authorized;
  final int modelCount;

  /// /v1/models 返回的 DiT 模型 id 列表（设置页下拉数据源；拿不到时空表）。
  final List<String> models;

  /// 人读诊断（绿/红文案直接用）。
  final String message;

  /// 引擎装载态（creation-workshop-plan §3.2）：/health 的
  /// `data.models_initialized`——**status==ok 但模型没装完是常态**
  /// （懒加载首请求才触发装载，本会话实测），引擎状态条必须看这个字段
  /// 而不是只看 health。null = 服务端没回该字段（按就绪处理）。
  final bool? modelsInitialized;

  /// /health 的 `data.loaded_model`（如 acestep-v15-xl-turbo；空 = 未报）。
  final String loadedModel;
  const MusicGenHealth({
    required this.reachable,
    required this.authorized,
    this.modelCount = 0,
    this.models = const [],
    required this.message,
    this.modelsInitialized,
    this.loadedModel = '',
  });

  bool get ok => reachable && authorized;
}

/// 轮询到的单任务终态（query_result.result 内层 JSON 的解析形态）。
class _MusicTaskResult {
  final int status; // 1=成功 2=失败
  final String fileUrl; // /v1/audio?path=…（相对路径，需拼 base）
  final String seedValue; // 逗号分隔（batch=1 时单值）
  final Map<String, dynamic> metas;
  const _MusicTaskResult({
    required this.status,
    this.fileUrl = '',
    this.seedValue = '',
    this.metas = const {},
  });
}

class MusicGenService {
  MusicGenService({Dio? dio})
      : _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 10),
              // 有意不设 receiveTimeout（openai_service/image_gen_service 同款
              // 口径）：下载与生成都是长请求，超时分档在请求级 Future.timeout
              // 与轮询预算控制。
            ));

  static final MusicGenService _default = MusicGenService();

  /// 测试注入口：替换全局单例（chat_provider 生曲路径走 [instance]，
  /// 状态机单测注入假件免真 HTTP；image_gen_service 同款惯例）。
  static MusicGenService? instanceOverrideForTest;

  static MusicGenService get instance => instanceOverrideForTest ?? _default;

  final Dio _dio;

  /// 测试注入口：覆盖**文档目录**（单测不走 path_provider 插件）；
  /// musicgen/YYYYMMDD 子目录结构照常生效。
  static Future<Directory> Function()? docsDirOverride;

  /// 轮询间隔（测试注入口：置 Duration.zero 免 2s 真等；生产恒 2s）。
  static Duration pollInterval = const Duration(seconds: 2);

  // ---- 单飞队列（Future 链；服务端单卡串行 + 官方队列 maxsize 200）----
  Future<void> _queueTail = Future<void>.value();
  CancelToken? _activeToken;

  /// 当前是否有请求在飞。
  bool get hasActive => _activeToken != null;

  /// 取消当前在飞任务（掐断轮询/下载；排队中的不取消——P0 队列深度通常
  /// 为 0/1）。服务端无 cancel 端点：任务自然完成仅占一次队列，结果丢弃。
  void cancelActive() {
    _activeToken?.cancel('用户取消');
  }

  /// 队列化执行一次生曲；返回已落盘的本地 mp3 路径与溯源参数。
  ///
  /// 创作工坊参数外露（docs/creation-workshop-plan.md §3.3，2026-11-16）：
  /// [thinking]/[steps] 缺省 null = 沿用官方推荐（true / 8 步），工坊参数面板
  /// 显式传值覆盖；聊天链调用点不传 = 行为逐字节不变。[source] 记进 sidecar
  /// （workshop/chat/agent），画廊回放与清理策略消费。
  Future<MusicGenResult> generate({
    required MusicGenConfig config,
    required String prompt,
    String? lyrics,
    int? durationSec,
    int? seed,

    /// true = prompt/lyrics 已过 `/format_input`（确认卡流），release 时
    /// 关 `use_format` 防二次增强；false = 直发（智能体工具/降级路径），
    /// 让服务端 LM 现场增强。
    bool formatted = false,
    String format = 'mp3',
    bool? thinking,
    int? steps,
    String source = 'chat',

    /// 扩写/确认流产出的结构化元数据（bpm/key/拍号/人声语言）。
    /// **此前这四个字段只进确认卡展示不下发**——而 `release_task` 原生
    /// 接受同名参数（vendor GenerateMusicRequest 实锤），且服务端纪律是
    /// 「metas 缺了才由 LM CoT 补、用户给了优先」。透传下去 = 扩写维度
    /// 真实参与生成，而非纸面摆设（2026-11-17 契约核对收口）。
    MusicGenFormat? conditioning,

    /// DiT CFG（官方 release_task `guidance_scale`，缺省 7.0）。null = 不下发
    /// （服务端缺省），工坊拉离 7.0 才传——质感/贴合度杠杆（行业经验：低贴
    /// prompt 但平、高有细节但易漂）。
    double? guidanceScale,
  }) {
    return _enqueue(() => _generate(config, prompt, lyrics, durationSec, seed,
        formatted, format, thinking, steps, source,
        conditioning: conditioning, guidanceScale: guidanceScale));
  }

  /// 服务端 LM 扩写（确认卡流的「先扩写」）。**任何异常都折算成
  /// failed=true 返回**，绝不抛——扩写永不阻塞主流程（compaction 同源
  /// 纪律；调用方拿 failed 就直发 [generate]）。
  Future<MusicGenFormat> format({
    required MusicGenConfig config,
    required String prompt,
    String? lyrics,
    int? durationSec,

    /// 语种先验。null = **不下发**，交给 5Hz LM 的 language CoT 从歌词/描述
    /// 自判（industry 正解，不再硬写 zh）——此前默认 'zh' 会把英文歌词请求
    /// 带偏（vendor handler：empty/unknown 即忽略，user_metadata 优先）。
    String? language,
  }) async {
    final original = prompt.trim();
    try {
      if (original.isEmpty) {
        return MusicGenFormat(
            prompt: '', lyrics: '', failed: true, original: original);
      }
      if (!config.isConfigured) {
        return MusicGenFormat(
            prompt: '', lyrics: '', failed: true, original: original);
      }
      final base = config.effectiveBaseUrl;
      final paramObj = jsonEncode({
        if (durationSec != null) 'duration': durationSec,
        if (language != null && language.isNotEmpty && language != 'unknown')
          'language': language,
      });
      final dynamic resp;
      try {
        resp = await _dio.post<dynamic>(
          '$base/format_input',
          options: Options(
            headers: {
              if (config.apiKey.isNotEmpty)
                'Authorization': 'Bearer ${config.apiKey}',
            },
            sendTimeout: const Duration(seconds: 30),
            // LM CoT + 约束解码一次调用：空闲卡实测 25~40s，同卡有
            // 生图/生曲在飞时更长——60s 会误伤成「扩写异常」（2026-11-16
            // 实测口径），放宽到 120s；再慢就按失败直发，不吊用户。
            receiveTimeout: const Duration(seconds: 120),
          ),
          data: {
            'prompt': original,
            'lyrics': lyrics?.trim() ?? '',
            'param_obj': paramObj,
          },
        );
      } on DioException catch (e) {
        final timed = e.type == DioExceptionType.receiveTimeout ||
            e.type == DioExceptionType.connectionTimeout ||
            e.type == DioExceptionType.sendTimeout;
        return MusicGenFormat(
            prompt: '',
            lyrics: '',
            failed: true,
            original: original,
            failReason: timed ? '扩写超时（LM 繁忙，可稍后重试或直发）' : '服务不可达');
      }
      // 服务端失败走 HTTP 200 + body code=500 + error（wrap_response 约定）
      // ——_unwrap 只取 data 会把错误吞成空结果，这里显式留原因。
      if (resp.data is Map && (resp.data as Map)['code'] != 200) {
        return MusicGenFormat(
            prompt: '',
            lyrics: '',
            failed: true,
            original: original,
            failReason:
                (resp.data as Map)['error']?.toString() ?? '服务端扩写失败');
      }
      final data = _unwrap(resp.data);
      if (data == null) {
        return MusicGenFormat(
            prompt: '',
            lyrics: '',
            failed: true,
            original: original,
            failReason: '响应格式异常');
      }
      return MusicGenFormat(
        prompt: data['caption']?.toString() ?? original,
        lyrics: data['lyrics']?.toString() ?? '',
        duration: (data['duration'] as num?)?.toInt(),
        bpm: (data['bpm'] as num?)?.toInt(),
        keyScale: data['key_scale']?.toString() ?? '',
        timeSignature: data['time_signature']?.toString() ?? '',
        vocalLanguage: data['vocal_language']?.toString() ?? '',
        original: original,
      );
    } catch (_) {
      // 降级纪律：扩写失败不阻塞，直发原话。
      return MusicGenFormat(
          prompt: '',
          lyrics: '',
          failed: true,
          original: original,
          failReason: '扩写异常');
    }
  }

  Future<T> _enqueue<T>(Future<T> Function() job) {
    final run = _queueTail.then((_) => job());
    // 链继续挂接：本任务失败（含取消）不断链——后续任务照常执行。
    _queueTail = run.then<void>((_) {}, onError: (_) {});
    return run;
  }

  Future<MusicGenResult> _generate(
    MusicGenConfig config,
    String prompt,
    String? lyrics,
    int? durationSec,
    int? seed,
    bool formatted,
    String format,
    bool? thinking,
    int? steps,
    String source, {
    MusicGenFormat? conditioning,
    double? guidanceScale,
  }) async {
    final promptTrimmed = prompt.trim();
    if (promptTrimmed.isEmpty) {
      throw MusicGenException(MusicGenErrorKind.notConfigured, '描述为空');
    }
    if (!config.isConfigured) {
      throw MusicGenException(
          MusicGenErrorKind.notConfigured,
          config.enabled
              ? '未配置服务地址（设置 → API 接入 → 音乐生成）'
              : '音乐生成未启用（设置 → API 接入 → 音乐生成）');
    }
    final base = config.effectiveBaseUrl;
    final model = config.model.trim(); // 空 = 省略 model 字段，走服务端缺省
    final duration = durationSec ?? config.effectiveDuration;
    final token = CancelToken();
    _activeToken = token;
    final sw = Stopwatch()..start();
    try {
      // ---- ① 提交任务 ----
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
                'lyrics': lyrics?.trim() ?? '',
                'thinking': thinking ?? true, // LM 生成音频码 + CoT 元数据（官方推荐；工坊可关）
                'audio_format': format,
                'audio_duration': duration,
                // 确认卡流已 format_input 过：关 use_format 防二次增强。
                'use_format': !formatted,
                'batch_size': 1, // 显存与时长账：要 N 首就排队 N 次
                'inference_steps': steps ?? 8, // XL/turbo 官方 8 步蒸馏（工坊可拉）
                // 扩写结构化 metas 下发（release_task 原生同名参数；给了就
                // 优先于服务端 LM CoT 补全——vendor release_task_models 注释）。
                if (conditioning?.bpm != null) 'bpm': conditioning!.bpm,
                if (conditioning != null &&
                    conditioning.keyScale.trim().isNotEmpty)
                  'key_scale': conditioning.keyScale.trim(),
                if (conditioning != null &&
                    conditioning.timeSignature.trim().isNotEmpty)
                  'time_signature': conditioning.timeSignature.trim(),
                if (conditioning != null &&
                    conditioning.vocalLanguage.isNotEmpty &&
                    conditioning.vocalLanguage != 'unknown')
                  'vocal_language': conditioning.vocalLanguage,
                // CFG：工坊拉离官方默认才下发（null = 服务端缺省 7.0）。
                if (guidanceScale != null) 'guidance_scale': guidanceScale,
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
          throw MusicGenException(MusicGenErrorKind.decode, '响应缺少 task_id');
        }
        taskId = id;
      } on TimeoutException {
        throw MusicGenException(
            MusicGenErrorKind.timeout, '提交任务超时（服务可能未启动）');
      } on DioException catch (e) {
        throw _fromDio(e);
      }

      // ---- ② 轮询至终态（2s 间隔；预算按时长分档）----
      final budget = timeoutForDuration(duration);
      final task = await _pollUntilDone(base, config.apiKey, taskId as String,
          budget, token, sw);

      // ---- ③ 下载音频字节流落盘（不走 b64 JSON，防内存尖峰）----
      final fileUrl = task.fileUrl;
      if (fileUrl.isEmpty) {
        throw MusicGenException(MusicGenErrorKind.decode, '结果缺少音频地址');
      }
      final absolute = fileUrl.startsWith('http')
          ? fileUrl
          : '$base${fileUrl.startsWith('/') ? '' : '/'}$fileUrl';
      final Response<List<int>> audioResp;
      try {
        audioResp = await _dio.get<List<int>>(
          absolute,
          options: Options(
            headers: {
              if (config.apiKey.isNotEmpty)
                'Authorization': 'Bearer ${config.apiKey}',
            },
            responseType: ResponseType.bytes,
            sendTimeout: const Duration(seconds: 30),
            receiveTimeout: const Duration(seconds: 120),
          ),
          cancelToken: token,
        );
      } on DioException catch (e) {
        throw _fromDio(e);
      }
      final bytes = audioResp.data;
      if (bytes == null || bytes.isEmpty) {
        throw MusicGenException(MusicGenErrorKind.decode, '音频下载为空');
      }
      final dir = await _dayDir();
      final seedInt = int.tryParse(task.seedValue.split(',').first.trim()) ??
          Random().nextInt(1 << 31);
      final ts = DateTime.now().millisecondsSinceEpoch;
      final ext = format == 'mp3' ? 'mp3' : (format == 'wav' ? 'wav' : 'flac');
      final file = File(p.join(dir.path, 'song-$ts-$seedInt.$ext'));
      await file.writeAsBytes(bytes, flush: true);
      // sidecar 参数（creation-workshop-plan §4.2）：同名 .json 与音频并排，
      // 画廊「参数回放」的数据源。写失败不阻塞出片（best-effort，画廊降级）。
      try {
        await File('${file.path}.json').writeAsString(
          jsonEncode({
            'mode': 'music',
            'prompt': promptTrimmed,
            'lyrics': lyrics?.trim() ?? '',
            'params': {
              'thinking': thinking ?? true,
              'steps': steps ?? 8,
              'duration': duration,
              'seed': seedInt,
              'formatted': formatted,
            },
            'model': model.isEmpty ? 'server-default' : model,
            'engine': 'musicgen',
            'source': source,
            'createdAt': DateTime.now().toIso8601String(),
          }),
          flush: true,
        );
      } catch (_) {}
      sw.stop();
      return MusicGenResult(
        path: file.path,
        seed: seedInt,
        duration: (task.metas['duration'] as num?)?.toInt() ?? duration,
        metas: task.metas,
        ms: sw.elapsedMilliseconds,
        prompt: promptTrimmed,
        lyrics: lyrics?.trim() ?? '',
        model: model.isEmpty ? 'acestep-v15-turbo' : model,
      );
    } on MusicGenException {
      rethrow;
    } on DioException catch (e) {
      throw _fromDio(e);
    } finally {
      _activeToken = null;
    }
  }

  /// 轮询 `/query_result`：0=进行中 1=成功 2=失败。整体预算 [budget]
  /// （含排队与服务端生成），到点抛 timeout。轮询间隙检查取消。
  Future<_MusicTaskResult> _pollUntilDone(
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
        throw MusicGenException(MusicGenErrorKind.cancelled, '已取消');
      }
      if (DateTime.now().isAfter(deadline)) {
        throw MusicGenException(
            MusicGenErrorKind.timeout,
            '生成超时（预算 ${budget.inSeconds}s，含排队；'
            '已等 ${(sw.elapsedMilliseconds / 1000).toStringAsFixed(0)}s）');
      }
      await Future<void>.delayed(pollInterval);
      if (token.isCancelled) {
        throw MusicGenException(MusicGenErrorKind.cancelled, '已取消');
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
        // 包装解包后 data **直接是任务条目数组**（release_task 的 data 才
        // 是 {task_id} 对象——两种形状都在 _unwrap 出口处理，这里不再翻键）。
        list = _unwrap(resp.data);
      } on DioException catch (e) {
        // 轮询单次网络抖动不致命：还没到预算就继续等（连接级错误照样
        // 吃预算，服务重启场景自愈）。
        final ex = _fromDio(e);
        if (ex.kind == MusicGenErrorKind.cancelled) rethrow;
        if (DateTime.now().isAfter(deadline)) {
          throw MusicGenException(MusicGenErrorKind.timeout, ex.message);
        }
        continue;
      }
      if (list is! List || list.isEmpty) continue;
      final entry = list.first;
      final status = (entry is Map ? entry['status'] : null) as int?;
      if (status == null || status == 0) continue; // queued/running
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
          // result 字符串还没拼完（服务端半态）：按进行中处理，继续轮。
          if (status == 1) continue;
        }
      }
      if (innerStatus == 1 || (status == 1 && fileUrl.isNotEmpty)) {
        return _MusicTaskResult(
            status: 1, fileUrl: fileUrl, seedValue: seedValue, metas: metas);
      }
      if (innerStatus == 2 || status == 2) {
        throw MusicGenException(
            MusicGenErrorKind.server, '服务端生成失败（task $taskId）');
      }
      // 其余（如 result 空但外层成功）：下一轮继续。
    }
  }

  /// 业务层包装解包：`{"code":200,"data":…,"error":…}` → data；形状不对
  /// 返回 null（decode 由调用方判）。
  dynamic _unwrap(dynamic body) {
    if (body is Map) {
      if (body.containsKey('data') && body.containsKey('code')) {
        return body['data'];
      }
      return body;
    }
    return null;
  }

  /// DioException → 带口径的 MusicGenException（文案区分 unreachable /
  /// unauthorized / 429 队列满 / 超时，设置页与聊天报错共用）。
  MusicGenException _fromDio(DioException e) {
    if (CancelToken.isCancel(e)) {
      return MusicGenException(MusicGenErrorKind.cancelled, '已取消');
    }
    final code = e.response?.statusCode ?? 0;
    // HTTP 错误层 {"detail": "…"} 优先透出服务端原话。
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
        return MusicGenException(
            MusicGenErrorKind.timeout, '连接超时（服务可能未启动）');
      case DioExceptionType.connectionError:
        return MusicGenException(MusicGenErrorKind.unreachable,
            '服务不可达（请确认 tools/musicgen-server 已启动；跨机访问需防火墙放行 8900）');
      case DioExceptionType.badResponse:
        if (code == 401 || code == 403) {
          return MusicGenException(
              MusicGenErrorKind.unauthorized, '鉴权失败（API key 错误或已吊销）');
        }
        if (code == 429) {
          return MusicGenException(
              MusicGenErrorKind.serverBusy,
              detail.isNotEmpty
                  ? '服务端正忙：$detail'
                  : '服务端队列已满（429），请稍后重试');
        }
        return MusicGenException(MusicGenErrorKind.server,
            detail.isNotEmpty ? '服务端错误（HTTP $code）：$detail' : '服务端错误（HTTP $code）');
      case DioExceptionType.cancel:
        return MusicGenException(MusicGenErrorKind.cancelled, '已取消');
      case DioExceptionType.badCertificate:
        return MusicGenException(
            MusicGenErrorKind.unreachable, '证书校验失败');
      case DioExceptionType.unknown:
        return MusicGenException(
            MusicGenErrorKind.unreachable, '网络错误：${e.message ?? e.error ?? ''}');
    }
  }

  /// 超时预算按时长分档（含排队 + 首载；imagegen 超时同款分档思路）：
  /// ≤60s 歌 → 180s；≤180s → 300s；>180s → 600s。
  static Duration timeoutForDuration(int durationSec) {
    if (durationSec <= 60) return const Duration(seconds: 180);
    if (durationSec <= 180) return const Duration(seconds: 300);
    return const Duration(seconds: 600);
  }

  /// 健康检查：`GET {base}/health`（免鉴权，ACE-Step 原生路径非 /api/health）
  /// 测可达性；`GET {base}/v1/models`（需 Bearer）测密钥并拉 DiT 档列表。
  /// 任一步网络异常都折算成可达性结论，绝不抛——设置页绿灯/红灯直接消费。
  Future<MusicGenHealth> checkHealth(MusicGenConfig config) async {
    final base = config.effectiveBaseUrl;
    if (!config.enabled || base.isEmpty) {
      return const MusicGenHealth(
          reachable: false,
          authorized: false,
          message: '未启用或未配置地址');
    }
    bool? modelsInitialized;
    var loadedModel = '';
    try {
      final resp = await _dio.get<dynamic>('$base/health',
          options: Options(
              receiveTimeout: const Duration(seconds: 6),
              sendTimeout: const Duration(seconds: 6)));
      // 包装格式 data.status=="ok"；兼容裸 {"status":"ok"}。
      final data = _unwrap(resp.data);
      final dynamic status = data is Map ? data['status'] : null;
      if (status != null && status != 'ok') {
        return MusicGenHealth(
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
      return MusicGenHealth(
          reachable: false,
          authorized: false,
          message: ex.kind == MusicGenErrorKind.timeout
              ? '服务无响应（超时）'
              : '服务不可达：${ex.message}');
    } catch (e) {
      return MusicGenHealth(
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
      // 形状 A：{"models":[{"name":…},…],"default_model":…}；
      // 形状 B（OpenAI 风）：{"data":[{"id":…},…]}。都接。
      final dynamic models = data is Map ? data['models'] : null;
      final dynamic list = models is List ? models : (data is Map ? data['data'] : null);
      if (list is List) {
        for (final e in list) {
          final dynamic id = e is Map ? (e['name'] ?? e['id']) : null;
          if (id is String && id.isNotEmpty) ids.add(id);
        }
      }
      return MusicGenHealth(
          reachable: true,
          authorized: true,
          modelCount: ids.length,
          models: ids,
          modelsInitialized: modelsInitialized,
          loadedModel: loadedModel,
          message: ids.isEmpty ? '已连接' : '已连接（${ids.length} 个模型）');
    } on DioException catch (e) {
      final code = e.response?.statusCode ?? 0;
      if (code == 401 || code == 403) {
        return const MusicGenHealth(
            reachable: true,
            authorized: false,
            message: '服务可达，但 API key 无效（401）');
      }
      // /v1/models 个别实现缺失：health 已过即视为可用（保守放行）。
      return MusicGenHealth(
          reachable: true, authorized: true, message: '已连接（模型列表不可用：HTTP $code）');
    } catch (e) {
      return MusicGenHealth(
          reachable: true, authorized: true, message: '已连接（模型列表不可用：$e）');
    }
  }

  /// 落盘目录：documents/musicgen/YYYYMMDD/（imagegen/YYYYMMDD 同款布局；
  /// Linux 走 XDG 自动正确）。先只增不删（清理策略 P2 与 imagegen 一并定）。
  static Future<Directory> _dayDir() async {
    final override = docsDirOverride;
    final docs = override != null ? await override() : await getApplicationDocumentsDirectory();
    final now = DateTime.now();
    final mm = now.month.toString().padLeft(2, '0');
    final dd = now.day.toString().padLeft(2, '0');
    final dir = Directory(p.join(docs.path, 'musicgen',
        '${now.year}$mm$dd'));
    if (!dir.existsSync()) await dir.create(recursive: true);
    return dir;
  }
}
