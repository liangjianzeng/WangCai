// MusicGenService 单测（mock dio HttpClientAdapter，image_gen_service_test
// 同款惯例；path_provider 经 docsDirOverride 注入临时目录）。
//
// 覆盖（方案 §8 P0）：异步三步成功路径（release→轮询 0→1→下载落盘）/
// 请求契约（thinking/use_format/batch_size/model 省略/seed 固定与随机）/
// seed_value 回读 / result 字符串解析（file/seed_value/metas）/ status=2
// 失败 / 缺 task_id→decode / 错误映射（401→unauthorized、429+detail→
// serverBusy、connectionError→unreachable）/ format_input 成功与降级
// （failed=true 永不抛）/ 超时分档表 / notConfigured 门禁 / checkHealth
// 三分支 / genMeta kind=='music' / 落盘布局 musicgen/YYYYMMDD。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show Uint8List;

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:wangcai/services/music_gen_service.dart';

/// 按请求回调的假适配器（断言请求体/头 + 定制响应）。
class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this.onRequest);

  final Future<ResponseBody> Function(RequestOptions options) onRequest;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    if (cancelFuture != null) {
      final cancelled = Completer<void>();
      cancelFuture.then((_) {
        if (!cancelled.isCompleted) cancelled.complete();
      });
      unawaited(cancelled.future);
    }
    return onRequest(options);
  }
}

ResponseBody _jsonBody(Object json) => ResponseBody(
      Stream.value(utf8.encode(jsonEncode(json))),
      200,
      headers: {Headers.contentTypeHeader: [Headers.jsonContentType]},
    );

ResponseBody _errorBody(int code, Map<String, dynamic> json) => ResponseBody(
      Stream.value(utf8.encode(jsonEncode(json))),
      code,
      headers: {Headers.contentTypeHeader: [Headers.jsonContentType]},
    );

/// 标准三步剧本：release 下发 task → 轮询按剧本回放 → 下载回 mp3 字节。
class _ScriptedApi {
  final List<int> polls; // 每次 query_result 回的 status
  RequestOptions? release;
  RequestOptions? pollReq;
  RequestOptions? downloadReq;
  final String resultJsonOverride;
  _ScriptedApi(this.polls,
      {this.resultJsonOverride = '', List<int> audio = const [1, 2, 3, 4]})
      : _audio = audio;
  final List<int> _audio;
  int _pollCalls = 0;

  Future<ResponseBody> handle(RequestOptions opts) async {
    if (opts.uri.path.contains('/release_task')) {
      // 断言请求体/头（opts.data 为请求 JSON）。
      release = opts;
      return _jsonBody({
        'data': {'task_id': 't1', 'status': 'queued', 'queue_position': 1},
        'code': 200,
        'error': null,
      });
    }
    if (opts.uri.path.contains('/query_result')) {
      pollReq = opts;
      final i = _pollCalls < polls.length ? _pollCalls++ : polls.length - 1;
      final status = polls[i];
      final resultStr = resultJsonOverride.isNotEmpty
          ? resultJsonOverride
          : jsonEncode([
              {
                'file': '/v1/audio?path=%2Ftmp%2Fa.mp3',
                'status': status,
                'seed_value': '777',
                'metas': {'bpm': 120, 'duration': 120, 'keyscale': 'C Major'},
              }
            ]);
      return _jsonBody({
        'data': [
          {'task_id': 't1', 'status': status, 'result': resultStr}
        ],
        'code': 200,
        'error': null,
      });
    }
    if (opts.uri.path.contains('/v1/audio') ||
        opts.uri.queryParameters.containsKey('path') ||
        opts.uri.path.endsWith('.mp3')) {
      downloadReq = opts;
      return ResponseBody(Stream.value(Uint8List.fromList(_audio)), 200);
    }
    return _errorBody(404, {'detail': 'no route'});
  }
}

void main() {
  late Directory tmp;

  setUpAll(() {
    MusicGenService.docsDirOverride = () async => tmp;
    MusicGenService.pollInterval = Duration.zero; // 轮询免 2s 真等
  });

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('musgen_test');
  });

  tearDown(() async {
    await tmp.delete(recursive: true);
  });

  MusicGenService svcWith(_FakeAdapter adapter) {
    final dio = Dio()..httpClientAdapter = adapter;
    return MusicGenService(dio: dio);
  }

  const enabledCfg = MusicGenConfig(
      enabled: true, baseUrl: 'http://127.0.0.1:9999', apiKey: 'sk-test');

  group('generate 异步三步成功路径', () {
    test('release→轮询(0,0,1)→下载落盘 + 请求契约 + seed 回读', () async {
      final api = _ScriptedApi([0, 0, 1]);
      final svc = svcWith(_FakeAdapter(api.handle));

      final r = await svc.generate(config: enabledCfg, prompt: '欢快的生日歌');

      // 落盘：musicgen/YYYYMMDD/song-<ts>-<seed>.mp3，字节为下载原始流。
      final f = File(r.path);
      expect(f.existsSync(), isTrue);
      expect(f.readAsBytesSync(), [1, 2, 3, 4]);
      expect(f.path, contains('musicgen'));
      expect(f.path, endsWith('.mp3'));
      expect(f.parent.parent.path, contains('musicgen'));
      // seed 从 query_result.seed_value 回读（非请求侧固定值）。
      expect(r.seed, 777);
      expect(r.duration, 120);
      expect(r.metas['bpm'], 120);
      // 请求契约。
      final rel = api.release!.data as Map;
      expect(api.release!.uri.path, contains('/release_task'));
      expect(rel.containsKey('model'), isFalse,
          reason: '空模型应省略 model 字段（服务端缺省）');
      expect(rel['prompt'], '欢快的生日歌');
      expect(rel['thinking'], true);
      expect(rel['use_format'], true, reason: '直发未过 format_input → 服务端现场增强');
      expect(rel['batch_size'], 1);
      expect(rel['audio_format'], 'mp3');
      expect(rel['audio_duration'], 120, reason: '配置默认档');
      expect(rel.containsKey('seed'), isFalse, reason: '未给 seed → 服务端随机');
      expect(api.release!.headers['Authorization'], 'Bearer sk-test');
      // 轮询契约：POST /query_result 带 task_id_list。
      expect(api.pollReq!.uri.path, contains('/query_result'));
      expect((api.pollReq!.data as Map)['task_id_list'], ['t1']);
      // genMeta 契约（kind=='music' 驱动气泡分流）。
      final meta = r.metaJson();
      expect(meta['kind'], 'music');
      expect(meta['seed'], 777);
      expect(meta['duration'], 120);
      expect(meta['model'], 'acestep-v15-turbo',
          reason: '空模型 → meta 记服务端缺省名，溯源不空');
      expect(meta['prompt'], '欢快的生日歌');
      expect(meta.containsKey('ms'), isTrue);
    });

    test('formatted=true → use_format 关（防二次增强）', () async {
      final api = _ScriptedApi([1]);
      final svc = svcWith(_FakeAdapter(api.handle));
      await svc.generate(
          config: enabledCfg, prompt: 'p', formatted: true);
      expect((api.release!.data as Map)['use_format'], false);
    });

    test('conditioning 透传：扩写 metas 随 release 下发（release_task 原生'
        '同名参数）；不传时请求体零多余键', () async {
      final api = _ScriptedApi([1]);
      final svc = svcWith(_FakeAdapter(api.handle));
      await svc.generate(
          config: enabledCfg,
          prompt: 'p',
          formatted: true,
          conditioning: const MusicGenFormat(
              prompt: 'P',
              lyrics: 'L',
              bpm: 100,
              keyScale: 'E minor',
              timeSignature: '4',
              vocalLanguage: 'zh'),
          guidanceScale: 6.5);
      final rel = api.release!.data as Map;
      expect(rel['bpm'], 100);
      expect(rel['key_scale'], 'E minor');
      expect(rel['time_signature'], '4');
      expect(rel['vocal_language'], 'zh');
      expect(rel['guidance_scale'], 6.5,
          reason: 'CFG 显式传值 → release_task 原生键下发');
      // 不传 conditioning → 老形状（空 vocal_language 不下发，防把
      // 'unknown'/空串写死进请求）。
      final api2 = _ScriptedApi([1]);
      await svcWith(_FakeAdapter(api2.handle))
          .generate(config: enabledCfg, prompt: 'p');
      final rel2 = api2.release!.data as Map;
      expect(rel2.containsKey('bpm'), isFalse);
      expect(rel2.containsKey('key_scale'), isFalse);
      expect(rel2.containsKey('time_signature'), isFalse);
      expect(rel2.containsKey('vocal_language'), isFalse);
      expect(rel2.containsKey('guidance_scale'), isFalse,
          reason: '不传 CFG = 服务端缺省 7.0，老形状零变化');
    });

    test('显式 model/时长/seed 透传 + use_random_seed 关', () async {
      final api = _ScriptedApi([1]);
      final svc = svcWith(_FakeAdapter(api.handle));
      final r = await svc.generate(
          config: const MusicGenConfig(enabled: true, baseUrl: "http://127.0.0.1:9999", apiKey: "sk-test", model: "acestep-v15-turbo"),
          prompt: 'p',
          durationSec: 60,
          seed: 42);
      final rel = api.release!.data as Map;
      expect(rel['model'], 'acestep-v15-turbo');
      expect(rel['audio_duration'], 60);
      expect(rel['use_random_seed'], false);
      expect(rel['seed'], 42);
      expect(r.metaJson()['model'], 'acestep-v15-turbo');
    });

    test('下载 URL 相对路径拼 base + Bearer 随下载', () async {
      final api = _ScriptedApi([1]);
      final svc = svcWith(_FakeAdapter(api.handle));
      await svc.generate(config: enabledCfg, prompt: 'p');
      expect(api.downloadReq!.uri.host, '127.0.0.1');
      expect(api.downloadReq!.uri.port, 9999);
      expect(api.downloadReq!.uri.queryParameters['path'], '/tmp/a.mp3');
      expect(api.downloadReq!.headers['Authorization'], 'Bearer sk-test');
    });

    test('绝对 URL 的 file 字段原样下载（不拼 base）', () async {
      final api = _ScriptedApi([1],
          resultJsonOverride: jsonEncode([
            {
              'file': 'http://other-host:1/x.mp3',
              'status': 1,
              'seed_value': '5',
              'metas': {}
            }
          ]));
      final svc = svcWith(_FakeAdapter(api.handle));
      final r = await svc.generate(config: enabledCfg, prompt: 'p');
      expect(r.seed, 5);
    });
  });

  group('generate 失败路径', () {
    test('status=2 → server 异常', () async {
      final api = _ScriptedApi([2]);
      final svc = svcWith(_FakeAdapter(api.handle));
      await expectLater(
          svc.generate(config: enabledCfg, prompt: 'p'),
          throwsA(isA<MusicGenException>()
              .having((e) => e.kind, 'kind', MusicGenErrorKind.server)));
    });

    test('release 缺 task_id → decode', () async {
      final svc = svcWith(_FakeAdapter((opts) async => _jsonBody({
            'data': {'no_task': 1},
            'code': 200,
            'error': null,
          })));
      await expectLater(
          svc.generate(config: enabledCfg, prompt: 'p'),
          throwsA(isA<MusicGenException>()
              .having((e) => e.kind, 'kind', MusicGenErrorKind.decode)));
    });

    test('401 → unauthorized', () async {
      final svc = svcWith(_FakeAdapter(
          (opts) async => _errorBody(401, {
                'detail': 'Not authenticated',
              })));
      await expectLater(
          svc.generate(config: enabledCfg, prompt: 'p'),
          throwsA(isA<MusicGenException>()
              .having((e) => e.kind, 'kind', MusicGenErrorKind.unauthorized)));
    });

    test('429 带 detail → serverBusy 且透出服务端原话', () async {
      final svc = svcWith(_FakeAdapter(
          (opts) async => _errorBody(429, {'detail': 'queue is full'})));
      await expectLater(
          svc.generate(config: enabledCfg, prompt: 'p'),
          throwsA(isA<MusicGenException>()
              .having((e) => e.kind, 'kind', MusicGenErrorKind.serverBusy)
              .having((e) => e.message, 'msg', contains('queue is full'))));
    });

    test('connectionError → unreachable', () async {
      final svc = svcWith(_FakeAdapter((opts) async {
        throw DioException(
            requestOptions: opts, type: DioExceptionType.connectionError);
      }));
      await expectLater(
          svc.generate(config: enabledCfg, prompt: 'p'),
          throwsA(isA<MusicGenException>()
              .having((e) => e.kind, 'kind', MusicGenErrorKind.unreachable)
              .having((e) => e.message, 'msg', contains('8900'))));
    });

    test('notConfigured 门禁：未启用/空提示词（baseUrl 空串在 Windows 会回落'
        '本机默认——回落行为由静态口径测试钉住，此处不平台相关断言）', () async {
      final svc = svcWith(_FakeAdapter((opts) async => _jsonBody({})));
      await expectLater(
          svc.generate(
              config: const MusicGenConfig(enabled: false, baseUrl: "http://127.0.0.1:9999"), prompt: 'p'),
          throwsA(isA<MusicGenException>().having(
              (e) => e.kind, 'kind', MusicGenErrorKind.notConfigured)));
      await expectLater(
          svc.generate(config: enabledCfg, prompt: '   '),
          throwsA(isA<MusicGenException>().having(
              (e) => e.kind, 'kind', MusicGenErrorKind.notConfigured)));
    });
  });

  group('format（服务端扩写，降级纪律）', () {
    test('成功 → caption/lyrics/元数据齐备', () async {
      RequestOptions? captured;
      final svc = svcWith(_FakeAdapter((opts) async {
        captured = opts;
        return _jsonBody({
          'data': {
            'caption': '欢快的流行歌曲，木吉他',
            'lyrics': '[Verse]\n歌词',
            'bpm': 120,
            'key_scale': 'C Major',
            'time_signature': '4',
            'duration': 180,
            'vocal_language': 'zh',
          },
          'code': 200,
        });
      }));
      final f = await svc.format(
          config: enabledCfg, prompt: '给旺财写首生日歌', durationSec: 180);
      expect(f.failed, isFalse);
      expect(f.prompt, '欢快的流行歌曲，木吉他');
      expect(f.lyrics, '[Verse]\n歌词');
      expect(f.bpm, 120);
      expect(f.duration, 180);
      expect(f.vocalLanguage, 'zh');
      expect(f.original, '给旺财写首生日歌');
      // 请求契约：param_obj JSON 串。
      expect(captured!.uri.path, contains('/format_input'));
      final body = captured!.data as Map;
      expect(body['prompt'], '给旺财写首生日歌');
      final paramObj = jsonDecode(body['param_obj'] as String) as Map;
      expect(paramObj['duration'], 180);
      // 语种先验不传 → 不下发（交 5Hz LM language CoT 自判；旧版硬写 zh
      // 会把英文歌词请求带偏，2026-11-17 契约收口）。
      expect(paramObj.containsKey('language'), isFalse);
      // 显式先验才进 param_obj。
      RequestOptions? captured2;
      final svc2 = svcWith(_FakeAdapter((opts) async {
        captured2 = opts;
        return _jsonBody({
          'data': {'caption': 'x', 'lyrics': 'y'},
          'code': 200,
        });
      }));
      await svc2.format(
          config: enabledCfg, prompt: 'p', lyrics: 'L', language: 'en');
      final po2 =
          jsonDecode((captured2!.data as Map)['param_obj'] as String) as Map;
      expect(po2['language'], 'en');
      // toJson/fromJson 往返（genMeta.formatted 契约）。
      final back = MusicGenFormat.fromJson(f.toJson(), 'orig');
      expect(back.prompt, f.prompt);
      expect(back.lyrics, f.lyrics);
      expect(back.bpm, 120);
    });

    test('网络异常 → failed=true 折算，绝不抛（降级纪律）', () async {
      final svc = svcWith(_FakeAdapter((opts) async {
        throw DioException(
            requestOptions: opts, type: DioExceptionType.connectionError);
      }));
      final f = await svc.format(config: enabledCfg, prompt: 'p');
      expect(f.failed, isTrue);
      expect(f.original, 'p');
    });

    test('未配置服务 → failed=true', () async {
      final svc = svcWith(_FakeAdapter((opts) async => _jsonBody({})));
      final f = await svc.format(
          config: const MusicGenConfig(enabled: false, baseUrl: "http://127.0.0.1:9999"), prompt: 'p');
      expect(f.failed, isTrue);
    });

    test('服务端 wrap code=500 → failed 且 failReason 带原文（吞错治理）', () async {
      final svc = svcWith(_FakeAdapter((opts) async => _jsonBody({
            'data': null,
            'code': 500,
            'error': 'format_sample failed: lm decode error',
          })));
      final f = await svc.format(config: enabledCfg, prompt: 'p');
      expect(f.failed, isTrue);
      expect(f.failReason, contains('lm decode error'),
          reason: 'HTTP 200 + body code=500 不能被吞成空失败——UI 要给用户看原因');
    });

    test('receiveTimeout → failed 且口径为超时（区别于不可达）', () async {
      final svc = svcWith(_FakeAdapter((opts) async {
        throw DioException(
            requestOptions: opts, type: DioExceptionType.receiveTimeout);
      }));
      final f = await svc.format(config: enabledCfg, prompt: 'p');
      expect(f.failed, isTrue);
      expect(f.failReason, contains('超时'));
    });
  });

  group('checkHealth 三分支', () {
    test('全绿（wrapped 格式 + models 列表）', () async {
      final svc = svcWith(_FakeAdapter((opts) async {
        if (opts.uri.path == '/health') {
          return _jsonBody({
            'data': {'status': 'ok', 'service': 'ACE-Step API'},
            'code': 200,
          });
        }
        return _jsonBody({
          'data': {
            'models': [
              {'name': 'acestep-v15-turbo', 'is_default': true},
            ],
            'default_model': 'acestep-v15-turbo',
          },
          'code': 200,
        });
      }));
      final h = await svc.checkHealth(enabledCfg);
      expect(h.ok, isTrue);
      expect(h.models, ['acestep-v15-turbo']);
      expect(h.message, contains('1 个模型'));
    });

    test('服务可达但 key 无效（401）', () async {
      final svc = svcWith(_FakeAdapter((opts) async {
        if (opts.uri.path == '/health') {
          return _jsonBody({
            'data': {'status': 'ok'},
            'code': 200,
          });
        }
        return _errorBody(401, {'detail': 'bad key'});
      }));
      final h = await svc.checkHealth(enabledCfg);
      expect(h.reachable, isTrue);
      expect(h.authorized, isFalse);
      expect(h.message, contains('401'));
    });

    test('服务不可达', () async {
      final svc = svcWith(_FakeAdapter((opts) async {
        throw DioException(
            requestOptions: opts, type: DioExceptionType.connectionError);
      }));
      final h = await svc.checkHealth(enabledCfg);
      expect(h.reachable, isFalse);
      expect(h.authorized, isFalse);
    });

    test('未启用/未配置 → 直接灰', () async {
      final svc = svcWith(_FakeAdapter((opts) async => _jsonBody({})));
      final h = await svc.checkHealth(const MusicGenConfig(enabled: false, baseUrl: "http://127.0.0.1:9999"));
      expect(h.reachable, isFalse);
      expect(h.message, contains('未启用'));
    });
  });

  group('静态口径', () {
    test('超时分档表：≤60s→180 / ≤180s→300 / >180s→600', () {
      expect(MusicGenService.timeoutForDuration(30).inSeconds, 180);
      expect(MusicGenService.timeoutForDuration(60).inSeconds, 180);
      expect(MusicGenService.timeoutForDuration(120).inSeconds, 300);
      expect(MusicGenService.timeoutForDuration(180).inSeconds, 300);
      expect(MusicGenService.timeoutForDuration(300).inSeconds, 600);
    });

    test('默认地址回落：Windows 预填 8900，effectiveDuration 脏值回落 120', () {
      expect(kMusicGenDefaultBaseUrl, 'http://127.0.0.1:8900');
      expect(kMusicGenSlashPrefix, '/曲 ');
      const cfg = MusicGenConfig(enabled: true, baseUrl: '', defaultDuration: 999);
      expect(cfg.effectiveDuration, 120);
    });
  });
}
