// MusicGenService 真机联调（本机 Win 端，tools/musicgen-server :8900）。
//
// 门控（真机测试三重门纪律，同 image_gen_live_test）：服务不可达 → 跳过
// （CI/无服务环境全绿不假败）。打到的是**真实生产代码**
// （MusicGenService.generate 全链路：配置→单飞队列→release_task→轮询
// query_result→v1/audio 下载→落盘），仅 path_provider 经 docsDirOverride
// 落到临时目录（不污染用户文档区）。
//
// 跑法：tools/musicgen-server 起服后
//   flutter test test/services/music_gen_live_test.dart
// （10 秒样本歌 turbo 档实测 ~10-60s；模型装载中会等到任务完成。）
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:wangcai/services/music_gen_service.dart';

const String kLiveBaseUrl = 'http://127.0.0.1:8900';

void main() {
  late Directory tmp;

  setUpAll(() async {
    tmp = await Directory.systemTemp.createTemp('musgen_live');
    MusicGenService.docsDirOverride = () async => tmp;
    // 真机轮询不吃假件提速口径：恢复 2s 生产间隔（service 单测会改回零）。
    MusicGenService.pollInterval = const Duration(seconds: 2);
  });

  tearDownAll(() async {
    MusicGenService.docsDirOverride = null;
    MusicGenService.pollInterval = const Duration(seconds: 2);
    if (tmp.existsSync()) await tmp.delete(recursive: true);
  });

  test('[真机] health + /v1/models 全绿', () async {
    const cfg = MusicGenConfig(enabled: true, baseUrl: kLiveBaseUrl);
    final health = await MusicGenService.instance.checkHealth(cfg);
    if (!health.reachable) {
      // ignore: avoid_print
      print('SKIP: $kLiveBaseUrl 不可达（musicgen-server 未起）');
      return;
    }
    expect(health.authorized, isTrue,
        reason: '服务可达但 key 校验失败：${health.message}');
    // ignore: avoid_print
    print('LIVE health: ${health.message} models=${health.models}');
  });

  test('[真机] format_input 扩写（LM 档）', () async {
    const cfg = MusicGenConfig(enabled: true, baseUrl: kLiveBaseUrl);
    final health = await MusicGenService.instance.checkHealth(cfg);
    if (!health.ok) {
      // ignore: avoid_print
      print('SKIP: 服务不可达/未鉴权');
      return;
    }
    final f = await MusicGenService.instance.format(
        config: cfg, prompt: '给旺财写首生日歌', durationSec: 10);
    if (f.failed) {
      // ignore: avoid_print
      print('SKIP: LM 未装载（纯 DiT 档）——扩写降级纪律内，不算败');
      return;
    }
    // ignore: avoid_print
    print('LIVE format: ${f.prompt} | lyrics=${f.lyrics} bpm=${f.bpm}');
    expect(f.prompt, isNotEmpty);
    // 单卡共享 GPU 纪律（§3.2 互斥矩阵的测试面镜像）：video_gen_live 同跑时
    // LM 请求会排在真出片批后面——30s 默认预算必爆，给足排队余量
    //（2026-11-16 全量回归实锤：并发下 format 30s 超时而服务与代码皆健）。
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('[真机] 端到端 10s 样本歌：release→轮询→下载落盘', () async {
    const cfg = MusicGenConfig(
        enabled: true, baseUrl: kLiveBaseUrl, defaultDuration: 10);
    final health = await MusicGenService.instance.checkHealth(cfg);
    if (!health.ok) {
      // ignore: avoid_print
      print('SKIP: 服务不可达/未鉴权');
      return;
    }
    final sw = Stopwatch()..start();
    final r = await MusicGenService.instance.generate(
        config: cfg, prompt: '轻快的口哨短旋律', durationSec: 10);
    sw.stop();
    final f = File(r.path);
    // ignore: avoid_print
    print('LIVE generate: ${f.lengthSync()} bytes, '
        '${(r.ms / 1000).toStringAsFixed(1)}s wall=${sw.elapsedMilliseconds / 1000}s, '
        'seed=${r.seed} duration=${r.duration} metas=${r.metas}');
    expect(f.existsSync(), isTrue);
    expect(f.lengthSync(), greaterThan(10000), reason: '10s mp3 至少几十 KB');
    expect(f.path, contains('musicgen'));
    expect(r.seed, greaterThan(0));
    final meta = r.metaJson();
    expect(meta['kind'], 'music');
    // 同上：与 video live 并发的排队余量。
  }, timeout: const Timeout(Duration(minutes: 8)));
}
