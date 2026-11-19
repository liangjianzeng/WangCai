// VideoGenService 真机联调（本机 Win 端，tools/videogen-server :8901，
// 2026-11-16 creation-workshop-plan P2 DoD 件）。
//
// 门控（真机三重门纪律，同 music_gen_live_test）：服务不可达 → SKIP 绿
// （CI/无服务环境不假败）。打到真实生产代码：checkHealth 判据 +
// generate 全链路（单飞→release_task→轮询→/v1/video 下载→落盘+sidecar）。
//
// 跑法：tools/videogen-server 真模起服后
//   flutter test test/services/video_gen_live_test.dart
// （LTX 2B 5s·832x480@16fps 首条含装载实测 ~1-3 分钟。）
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:wangcai/services/video_gen_service.dart';

const String kLiveBaseUrl = 'http://127.0.0.1:8901';

void main() {
  late Directory tmp;

  setUpAll(() async {
    tmp = await Directory.systemTemp.createTemp('vidgen_live');
    VideoGenService.docsDirOverride = () async => tmp;
    VideoGenService.pollInterval = const Duration(seconds: 3);
  });

  tearDownAll(() async {
    VideoGenService.docsDirOverride = null;
    VideoGenService.pollInterval = const Duration(seconds: 3);
    if (tmp.existsSync()) await tmp.delete(recursive: true);
  });

  Future<bool> reachable() async {
    final h = await VideoGenService.instance
        .checkHealth(const VideoGenConfig(enabled: true, baseUrl: kLiveBaseUrl));
    if (!h.reachable) {
      // ignore: avoid_print
      print('SKIP: $kLiveBaseUrl 不可达（videogen-server 未起）');
    }
    return h.reachable;
  }

  test('[真机] health + /v1/models 形状', () async {
    if (!await reachable()) return;
    const cfg = VideoGenConfig(enabled: true, baseUrl: kLiveBaseUrl);
    final h = await VideoGenService.instance.checkHealth(cfg);
    expect(h.authorized, isTrue, reason: '可达但鉴权失败：${h.message}');
    expect(h.models, isNotEmpty, reason: '/v1/models 形状须为 {id} 列表');
    // ignore: avoid_print
    print('LIVE health: init=${h.modelsInitialized} loaded=${h.loadedModel} '
        'models=${h.models}');
  });

  test('[真机] t2v 5s·832x480 端到端出片（DoD 片）', () async {
    if (!await reachable()) return;
    const cfg = VideoGenConfig(
        enabled: true, baseUrl: kLiveBaseUrl, model: 'ltx-video-2b');
    final sw = Stopwatch()..start();
    final r = await VideoGenService.instance.generate(
        config: cfg,
        prompt: '一只柴犬在阳光草地上慢跑去接飞盘，电影感浅景深',
        durationSec: 5,
        size: '832x480',
        fps: 16,
        seed: 20261116,
        source: 'workshop');
    sw.stop();
    final f = File(r.path);
    expect(await f.exists(), isTrue);
    expect(await f.length(), greaterThan(1024), reason: 'DoD 片必须是真 mp4');
    expect(r.seed, 20261116, reason: '锁 seed 回读进结果与文件名');
    expect(r.path, contains('-20261116.mp4'));
    expect(r.metaJson()['kind'], 'video');
    // sidecar（工坊画廊回放数据源）。
    final side = File('${r.path}.json');
    expect(await side.exists(), isTrue);
    final j = jsonDecode(await side.readAsString()) as Map<String, dynamic>;
    expect(j['mode'], 'video');
    expect((j['params'] as Map)['size'], '832x480');
    expect(j['source'], 'workshop');
    // ignore: avoid_print
    print('LIVE generate: ${(await f.length()) / 1024}KB '
        'wall=${(sw.elapsedMilliseconds / 1000).toStringAsFixed(1)}s '
        'seed=${r.seed} → ${f.path}');
  }, timeout: const Timeout(Duration(minutes: 10)));
}
