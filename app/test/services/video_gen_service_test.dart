// VideoGenService 单测（music_gen_service_test 同款 _FakeAdapter 惯例；
// docsDirOverride 注入临时目录、pollInterval 置零免真等）。
//
// 覆盖（creation-workshop-plan §8 P1）：异步三步成功路径（release→轮询
// 0→1→/v1/video 下载落盘）/ 请求契约（model/prompt/image_path/duration/
// size/fps/batch_size/use_random_seed+seed）/ seed 回读进文件名与结果 /
// sidecar params 落盘 / status=2 失败 / 缺 task_id→decode / 错误映射
// （401/429+detail/connectionError）/ notConfigured 门禁 / checkHealth
// 三分支（含 models_initialized 判据）/ timeoutForDuration 分档表 /
// metaJson kind=='video' / 落盘布局 videogen/YYYYMMDD。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show Uint8List;

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:wangcai/services/video_gen_service.dart';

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

/// 标准三步剧本（相对 file 路径由服务端给出——app 侧拼 base）。
class _ScriptedApi {
  _ScriptedApi(this.polls, {this.taskId = 't1', this.seedValue = '777'});

  final List<int> polls;
  final String taskId;
  final String seedValue;
  final List<int> bytes = const [1, 2, 3, 4];
  final Map<String, dynamic> metas = const {'duration': 5, 'fps': 16};

  RequestOptions? release;
  RequestOptions? downloadReq;
  int _pollCalls = 0;

  Future<ResponseBody> handle(RequestOptions opts) async {
    if (opts.uri.path.contains('/release_task')) {
      release = opts;
      return _jsonBody({
        'code': 0,
        'data': taskId.isEmpty ? {} : {'task_id': taskId},
      });
    }
    if (opts.uri.path.contains('/query_result')) {
      final i = _pollCalls < polls.length ? _pollCalls++ : polls.length - 1;
      final status = polls[i];
      final resultStr = status == 1
          ? jsonEncode([
              {
                'file': '/v1/video/vid-x.mp4',
                'seed_value': seedValue,
                'metas': metas,
                'status': 1,
              }
            ])
          : '';
      return _jsonBody({
        'code': 0,
        'data': [
          {'status': status, 'result': resultStr}
        ],
      });
    }
    if (opts.uri.path.contains('/v1/video')) {
      downloadReq = opts;
      return ResponseBody(Stream.value(Uint8List.fromList(bytes)), 200);
    }
    if (opts.uri.path.endsWith('/health')) {
      return _jsonBody({
        'code': 0,
        'data': {
          'status': 'ok',
          'models_initialized': true,
          'loaded_model': 'ltx-video-2b',
        },
      });
    }
    if (opts.uri.path.endsWith('/v1/models')) {
      return _jsonBody({
        'code': 0,
        'data': {
          'models': [
            {'id': 'ltx-video-2b'},
            {'id': 'wan-t2v-14b'},
          ],
        },
      });
    }
    return _errorBody(404, {'detail': 'no route'});
  }
}

void main() {
  late Directory tmp;

  setUpAll(() {
    VideoGenService.docsDirOverride = () async => tmp;
    VideoGenService.pollInterval = Duration.zero;
  });

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('vidgen_test');
  });

  tearDown(() async {
    await tmp.delete(recursive: true);
  });

  VideoGenService svcWith(_FakeAdapter adapter) {
    final dio = Dio()..httpClientAdapter = adapter;
    return VideoGenService(dio: dio);
  }

  /// 假适配器拿到的 opts.data 是序列化前的原 Map（真适配器才是 String）——
  /// 两种形态都吃，测试对 dio 序列化时机不敏感。
  Map<String, dynamic> bodyOf(RequestOptions o) => o.data is String
      ? jsonDecode(o.data as String) as Map<String, dynamic>
      : Map<String, dynamic>.from(o.data as Map);

  const cfg = VideoGenConfig(
    enabled: true,
    baseUrl: 'http://127.0.0.1:8901',
    model: 'ltx-video-2b',
    apiKey: 'sk-test',
  );

  group('三步成功路径', () {
    test('release→轮询 0→1→下载：落盘 videogen/YYYYMMDD + sidecar', () async {
      final api = _ScriptedApi([0, 1], seedValue: '777');
      final svc = svcWith(_FakeAdapter(api.handle));
      final r = await svc.generate(
        config: cfg,
        prompt: '柴犬打盹',
        durationSec: 5,
        size: '832x480',
        fps: 16,
        seed: 777,
        source: 'workshop',
      );
      // 文件名带 seed；目录布局 documents/videogen/YYYYMMDD。
      expect(r.path, contains('videogen'));
      expect(r.path, contains('-777.mp4'));
      final day = DateTime.now();
      final yyyymmdd = '${day.year.toString().padLeft(4, '0')}'
          '${day.month.toString().padLeft(2, '0')}'
          '${day.day.toString().padLeft(2, '0')}';
      expect(r.path, contains(yyyymmdd));
      final file = File(r.path);
      expect(await file.exists(), isTrue);
      expect(await file.length(), 4);
      expect(r.seed, 777); // seed_value 回读
      expect(r.metaJson()['kind'], 'video');
      expect(r.metaJson()['fps'], 16);

      // sidecar（画廊回放数据源）。
      final side = File('${r.path}.json');
      expect(await side.exists(), isTrue);
      final j = jsonDecode(await side.readAsString()) as Map<String, dynamic>;
      expect(j['mode'], 'video');
      expect(j['prompt'], '柴犬打盹');
      expect(j['source'], 'workshop');
      expect((j['params'] as Map)['seed'], 777);
      expect((j['params'] as Map)['size'], '832x480');
    });

    test('请求契约：body 字段 + base 拼接相对 file + 下载带 Bearer', () async {
      final api = _ScriptedApi([1]);
      final svc = svcWith(_FakeAdapter(api.handle));
      final r = await svc.generate(
          config: cfg, prompt: 'p', durationSec: 3, size: '512x512', fps: 8, seed: 5);
      final body = bodyOf(api.release!);
      expect(body['model'], 'ltx-video-2b');
      expect(body['prompt'], 'p');
      expect(body['duration'], 3);
      expect(body['size'], '512x512');
      expect(body['fps'], 8);
      expect(body['batch_size'], 1);
      expect(body['use_random_seed'], false);
      expect(body['seed'], 5);
      expect(body.containsKey('image_path'), isFalse);
      // 相对 file '/v1/video/vid-x.mp4' → base 绝对化后下载。
      expect(api.downloadReq!.uri.toString(),
          'http://127.0.0.1:8901/v1/video/vid-x.mp4');
      expect(api.downloadReq!.headers['Authorization'], 'Bearer sk-test');
      expect(r.size, '512x512');
    });

    test('i2v：image_path 进请求体 + 结果回写 imagePath', () async {
      final img = File('${tmp.path}/first.png')..writeAsBytesSync([1, 2, 3]);
      final api = _ScriptedApi([1]);
      final svc = svcWith(_FakeAdapter(api.handle));
      final r = await svc.generate(
          config: cfg, prompt: 'p', imagePath: img.path, seed: 1);
      final body = bodyOf(api.release!);
      expect(body['image_path'], img.path);
      expect(r.imagePath, img.path);
    });

    test('i2v 非法扩展名 → notConfigured 拒发', () async {
      final svc = svcWith(_FakeAdapter((_) async => _errorBody(500, {})));
      await expectLater(
          svc.generate(config: cfg, prompt: 'p', imagePath: 'C:/a/b.gif'),
          throwsA(predicate((e) =>
              e is VideoGenException &&
              e.kind == VideoGenErrorKind.notConfigured)));
    });

    test('未传 seed → seed/use_random_seed 双缺省（服务端缺省即随机）', () async {
      final api = _ScriptedApi([1]);
      final svc = svcWith(_FakeAdapter(api.handle));
      await svc.generate(config: cfg, prompt: 'p');
      final body = bodyOf(api.release!);
      // musicgen 同款约定：不传 = 让服务端自己随机（server.py 缺省 true）。
      expect(body.containsKey('use_random_seed'), isFalse);
      expect(body.containsKey('seed'), isFalse);
    });
  });

  group('失败与映射', () {
    test('status=2 → server', () async {
      final api = _ScriptedApi([2]);
      final svc = svcWith(_FakeAdapter(api.handle));
      await expectLater(
          svc.generate(config: cfg, prompt: 'p'),
          throwsA(predicate((e) =>
              e is VideoGenException && e.kind == VideoGenErrorKind.server)));
    });

    test('缺 task_id → decode', () async {
      final api = _ScriptedApi([1], taskId: '');
      final svc = svcWith(_FakeAdapter(api.handle));
      await expectLater(
          svc.generate(config: cfg, prompt: 'p'),
          throwsA(predicate((e) =>
              e is VideoGenException && e.kind == VideoGenErrorKind.decode)));
    });

    test('401 → unauthorized；429+detail → serverBusy；连接失败 → unreachable',
        () async {
      VideoGenException map(DioException e) =>
          VideoGenService(dio: Dio()).fromDioForTest(e);
      expect(map(DioException(requestOptions: RequestOptions(), type: DioExceptionType.badResponse,
              response: Response(requestOptions: RequestOptions(), statusCode: 401)))
          .kind, VideoGenErrorKind.unauthorized);
      expect(map(DioException(requestOptions: RequestOptions(), type: DioExceptionType.badResponse,
              response: Response(
                  requestOptions: RequestOptions(),
                  statusCode: 429,
                  data: {'detail': '队列已满'})))
          .kind, VideoGenErrorKind.serverBusy);
      expect(map(DioException(requestOptions: RequestOptions(), type: DioExceptionType.connectionError))
          .kind, VideoGenErrorKind.unreachable);
    });

    // 空 baseUrl 档不可测：Windows 下 effectiveBaseUrl 回退
    // kVideoGenDefaultBaseUrl——有默认地址就不算未配置，生产语义如此。
    test('空提示词 / 未启用 → notConfigured 门禁', () async {
      final svc = svcWith(_FakeAdapter((_) async => _errorBody(500, {})));
      await expectLater(svc.generate(config: cfg, prompt: '  '),
          throwsA(predicate((e) => e is VideoGenException &&
              e.kind == VideoGenErrorKind.notConfigured)));
      await expectLater(
          svc.generate(
              config: const VideoGenConfig(enabled: false, baseUrl: 'http://x'),
              prompt: 'p'),
          throwsA(predicate((e) => e is VideoGenException &&
              e.kind == VideoGenErrorKind.notConfigured)));
    });
  });

  group('健康与档位', () {
    test('checkHealth：ok + models_initialized + models 列表', () async {
      final api = _ScriptedApi([1]);
      final svc = svcWith(_FakeAdapter(api.handle));
      final h = await svc.checkHealth(cfg);
      expect(h.reachable, isTrue);
      expect(h.authorized, isTrue);
      expect(h.modelsInitialized, isTrue);
      expect(h.loadedModel, 'ltx-video-2b');
      expect(h.models, containsAll(<String>['ltx-video-2b', 'wan-t2v-14b']));
    });

    test('checkHealth：不可达 → reachable=false 不抛', () async {
      final svc = svcWith(_FakeAdapter(
          (_) async => throw DioException(
              requestOptions: RequestOptions(), type: DioExceptionType.connectionError)));
      final h = await svc.checkHealth(cfg);
      expect(h.reachable, isFalse);
      expect(h.ok, isFalse);
    });

    test('checkHealth：401 档 → reachable 不 authorized', () async {
      final svc = svcWith(_FakeAdapter((opts) async {
        if (opts.uri.path.endsWith('/health')) return _jsonBody({'code': 0, 'data': {'status': 'ok'}});
        return _errorBody(401, {'detail': 'no'});
      }));
      final h = await svc.checkHealth(cfg);
      expect(h.reachable, isTrue);
      expect(h.authorized, isFalse);
    });

    test('超时预算分档：≤5s 600s，>5s 900s', () {
      expect(VideoGenService.timeoutForDuration(5).inSeconds, 600);
      expect(VideoGenService.timeoutForDuration(8).inSeconds, 900);
    });

    test('isApiMode：api: 前缀档位判定', () {
      const api = VideoGenConfig(enabled: true, baseUrl: 'https://gw', model: 'api:videogen');
      expect(api.isApiMode, isTrue);
      expect(cfg.isApiMode, isFalse);
    });
  });
}
