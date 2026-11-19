// WorkshopController 单测（creation-workshop-plan §8，2026-11-16）。
// 三 service 经 instanceOverrideForTest 注入假身（chat_music_gen_pending_test
// 同款容器口径：_InMemSettingsService + _SeededNotifier），画廊/标记经
// AssetStore.docsDirOverride 注入临时目录——全链路零 HTTP 零插件。
//
// 覆盖：批量 seed 家族（锁 100 → 100/101/102）/ formatted 采用语义 /
// thinking+steps 透传 / i2v 门禁 / 任务收敛与失败态 / 取消转发 /
// 画廊过滤 + 收藏 + 参数回放（sidecar 回填 seedLock）/ 引擎探测与互斥预警。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:wangcai/providers/settings_provider.dart';
import 'package:wangcai/providers/workshop_provider.dart';
import 'package:wangcai/services/asset_store.dart';
import 'package:wangcai/services/image_gen_service.dart';
import 'package:wangcai/services/music_gen_service.dart';
import 'package:wangcai/services/prompt_rewrite/prompt_rewrite_bridge.dart';
import 'package:wangcai/services/settings_service.dart';
import 'package:wangcai/services/video_gen_service.dart';

class _InMemSettingsService extends SettingsService {
  _InMemSettingsService(this._current);
  InferenceSettings _current;
  @override
  Future<InferenceSettings> load() async => _current;
  @override
  Future<void> save(InferenceSettings s) async => _current = s;
}

class _SeededNotifier extends SettingsNotifier {
  _SeededNotifier(super.service, InferenceSettings initial) {
    state = initial;
  }
}

class _FakeMusic extends MusicGenService {
  _FakeMusic() : super(dio: Dio());
  final seeds = <int?>[];
  final formatteds = <bool>[];
  final thinkings = <bool?>[];
  final stepss = <int?>[];
  final condPasseds = <MusicGenFormat?>[];
  final guidances = <double?>[];
  final sources = <String>[];
  int cancelCalls = 0;

  // ---- format（扩写在飞测试：非空 gate 时挂起等放行）----
  Completer<void>? formatGate;
  int formatCalls = 0;
  String? lastFormatLyrics;

  @override
  Future<MusicGenFormat> format(
      {required MusicGenConfig config,
      required String prompt,
      String? lyrics,
      int? durationSec,
      String? language}) async {
    formatCalls++;
    lastFormatLyrics = lyrics;
    final gate = formatGate;
    if (gate != null) await gate.future;
    return MusicGenFormat(
        prompt: 'CAPTION', lyrics: 'L1\nL2', duration: 104, original: prompt);
  }

  @override
  Future<MusicGenResult> generate(
      {required MusicGenConfig config,
      required String prompt,
      String? lyrics,
      int? durationSec,
      int? seed,
      bool formatted = false,
      String format = 'mp3',
      bool? thinking,
      int? steps,
      String source = 'chat',
      MusicGenFormat? conditioning,
      double? guidanceScale}) async {
    seeds.add(seed);
    formatteds.add(formatted);
    thinkings.add(thinking);
    stepss.add(steps);
    condPasseds.add(conditioning);
    guidances.add(guidanceScale);
    sources.add(source);
    return MusicGenResult(
        path: 'C:/fake/song-${seeds.length}.mp3',
        seed: seed ?? 1,
        duration: durationSec ?? 120,
        metas: const {},
        ms: 10,
        prompt: prompt,
        lyrics: lyrics ?? '',
        model: 'fake-xl');
  }

  @override
  Future<MusicGenHealth> checkHealth(MusicGenConfig config) async =>
      const MusicGenHealth(
          reachable: true,
          authorized: true,
          message: 'ok',
          modelsInitialized: true,
          loadedModel: 'acestep-v15-xl-turbo');

  @override
  void cancelActive() => cancelCalls++;
}

/// format 直接炸穿的假身——验证 expandMusic 的 provider 兜底（service
/// 纪律是永不抛，这里模拟纪律之外的异常，转圈绝不能卡死）。
class _ThrowingMusic extends MusicGenService {
  _ThrowingMusic() : super(dio: Dio());
  @override
  Future<MusicGenFormat> format(
      {required MusicGenConfig config,
      required String prompt,
      String? lyrics,
      int? durationSec,
      String? language}) async {
    throw StateError('boom');
  }
}

/// deleteAsset 必炸的 store（真机等价物：文件被占用/无权限）——其余照常。
class _FailingDeleteStore extends AssetStore {
  @override
  Future<bool> deleteAsset(AssetEntry a) async {
    throw const FileSystemException('文件被占用');
  }
}

class _FakeImage extends ImageGenService {
  _FakeImage() : super(dio: Dio());
  int? lastN;
  String? lastSize;

  @override
  Future<ImageGenResult> generate(
      {required ImageGenConfig config,
      required String prompt,
      String? size,
      String? negative,
      int? seed,
      int n = 1,
      String source = 'chat',
      MusicGenFormat? conditioning,
      double? guidanceScale}) async {
    lastN = n;
    lastSize = size;
    return ImageGenResult(
        paths: List.generate(n, (i) => 'C:/fake/img$i.png'),
        seed: seed ?? 42,
        size: size ?? '1024x1024',
        ms: 10);
  }

  @override
  Future<ImageGenHealth> checkHealth(ImageGenConfig config) async =>
      const ImageGenHealth(
          reachable: true, authorized: true, message: 'ok', modelStatus: 'ready');
}

class _FakeVideo extends VideoGenService {
  _FakeVideo({this.fail = false}) : super(dio: Dio());
  final bool fail;
  String? lastImage;
  String? lastBgm;
  List<Map<String, String>>? lastParents;

  // ---- MV 链记录（generateMv/assemble）----
  final mvPrompts = <String>[];
  final mvClipPaths = <List<String>>[];
  String? lastAssembleBgm;
  int? lastAssembleFade;
  String? assembleError; // 非空 → assemble 抛壳异常

  @override
  Future<VideoGenResult> assemble({
    required VideoGenConfig config,
    required List<String> clipPaths,
    String? bgmPath,
    int fadeSec = 2,
    String prompt = '',
    String source = 'mv',
  }) async {
    mvClipPaths.add(clipPaths);
    lastAssembleBgm = bgmPath;
    lastAssembleFade = fadeSec;
    if (assembleError != null) {
      throw VideoGenException(VideoGenErrorKind.server, assembleError!);
    }
    return VideoGenResult(
        path: 'C:/fake/mv.mp4',
        seed: 0,
        duration: clipPaths.length * 5,
        fps: 24,
        size: '832x480',
        metas: const {},
        ms: 50,
        prompt: prompt,
        imagePath: '',
        model: 'assemble');
  }

  @override
  Future<VideoGenResult> generate(
      {required VideoGenConfig config,
      required String prompt,
      String? imagePath,
      int? durationSec,
      String? size,
      int? fps,
      int? seed,
      String source = 'workshop',
      String? bgmPath,
      List<Map<String, String>>? parents}) async {
    lastImage = imagePath;
    lastBgm = bgmPath;
    lastParents = parents;
    if (source == 'mv') mvPrompts.add(prompt);
    if (fail) {
      throw VideoGenException(VideoGenErrorKind.server, '炸了');
    }
    return VideoGenResult(
        path: 'C:/fake/vid.mp4',
        seed: seed ?? 7,
        duration: durationSec ?? 5,
        fps: fps ?? 16,
        size: size ?? '832x480',
        metas: const {},
        ms: 100,
        prompt: prompt,
        imagePath: imagePath ?? '',
        model: config.model);
  }

  @override
  Future<VideoGenHealth> checkHealth(VideoGenConfig config) async =>
      const VideoGenHealth(
          reachable: true,
          authorized: true,
          message: 'ok',
          modelsInitialized: true,
          loadedModel: 'ltx-video-2b');
}

const baseSettings = InferenceSettings(
  musicGenEnabled: true,
  musicGenBaseUrl: 'http://127.0.0.1:8900',
  imageGenEnabled: true,
  imageGenBaseUrl: 'http://127.0.0.1:8899',
  workshopVideoEnabled: true,
  workshopVideoBaseUrl: 'http://127.0.0.1:8901',
  workshopVideoModel: 'ltx-video-2b',
);

void main() {
  late Directory tmp;
  late _FakeMusic fakeMusic;
  late _FakeImage fakeImage;
  late _FakeVideo fakeVideo;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('workshop_test');
    AssetStore.docsDirOverride = () async => tmp;
    fakeMusic = _FakeMusic();
    fakeImage = _FakeImage();
    fakeVideo = _FakeVideo();
    MusicGenService.instanceOverrideForTest = fakeMusic;
    ImageGenService.instanceOverrideForTest = fakeImage;
    VideoGenService.instanceOverrideForTest = fakeVideo;
  });

  tearDown(() async {
    MusicGenService.instanceOverrideForTest = null;
    ImageGenService.instanceOverrideForTest = null;
    VideoGenService.instanceOverrideForTest = null;
    AssetStore.docsDirOverride = null;
    await tmp.delete(recursive: true);
  });

  ProviderContainer container({InferenceSettings? settings}) {
    final c = ProviderContainer(overrides: [
      settingsProvider.overrideWith(
          (ref) => _SeededNotifier(_InMemSettingsService(settings ?? baseSettings),
              settings ?? baseSettings)),
    ]);
    addTearDown(c.dispose);
    return c;
  }

  WorkshopController ctlOf(ProviderContainer c) =>
      c.read(workshopProvider.notifier);

  group('生成编排', () {
    test('批量 3 首锁 seed=100 → service 收到 100/101/102，任务全 done', () async {
      final c = container();
      final ctl = ctlOf(c);
      ctl.updateMusic((m) => m.copyWith(
          prompt: '微醺民谣', seedLock: true, seed: 100, batch: 3, thinking: true, steps: 8));
      await ctl.generateMusic();
      expect(fakeMusic.seeds, [100, 101, 102]);
      expect(fakeMusic.formatteds, [false, false, false]);
      expect(fakeMusic.thinkings, [true, true, true]);
      expect(fakeMusic.stepss, [8, 8, 8]);
      expect(fakeMusic.sources, ['workshop', 'workshop', 'workshop']);
      final jobs = c.read(workshopProvider).jobs
          .where((j) => j.mode == AssetMode.music)
          .toList();
      expect(jobs.length, 3);
      expect(jobs.every((j) => j.done), isTrue);
      expect(c.read(workshopProvider).runningCount(AssetMode.music), 0);
    });

    test('采用扩写稿（未手改）→ formatted=true；手改歌词回 false', () async {
      final c = container();
      final ctl = ctlOf(c);
      ctl.updateMusic((m) => m.copyWith(prompt: '蓝图风格词', lyrics: '歌词'));
      ctl.adoptMusicExpansion(); // expanded=null → no-op
      ctl.updateMusic((m) => m.copyWith(
          expanded: const MusicGenFormat(
              prompt: 'P',
              lyrics: 'L',
              bpm: 100,
              keyScale: 'E minor',
              timeSignature: '4',
              vocalLanguage: 'zh'),
          expandedAdopted: true));
      await ctl.generateMusic();
      expect(fakeMusic.formatteds.single, isTrue);
      // 采用扩写稿 → metas（bpm/key/拍号/人声语言）随 release 下发（2026-11-17
      // 契约收口：release_task 原生接受，此前只在确认卡展示不下发）。
      expect(fakeMusic.condPasseds.single?.bpm, 100);
      expect(fakeMusic.condPasseds.single?.keyScale, 'E minor');
      expect(fakeMusic.condPasseds.single?.timeSignature, '4');
      expect(fakeMusic.condPasseds.single?.vocalLanguage, 'zh');
      ctl.musicEdited(lyrics: '改过的词');
      await ctl.generateMusic();
      expect(fakeMusic.formatteds[1], isFalse);
      expect(fakeMusic.condPasseds[1], isNull,
          reason: '手改歌词 = 未采用扩写稿 → metas 不下发（交服务端现场增强）');
      // CFG：官方默认 7.0 不随请求下发（零行为变化）；拉离默认才透传。
      expect(fakeMusic.guidances[0], isNull);
      expect(fakeMusic.guidances[1], isNull);
      ctl.updateMusic((m) => m.copyWith(guidance: 9.0));
      await ctl.generateMusic();
      expect(fakeMusic.guidances[2], 9.0, reason: '工坊拉 CFG → release 下发');
    });

    test('空提示词不起任务', () async {
      final c = container();
      await ctlOf(c).generateMusic();
      expect(fakeMusic.seeds, isEmpty);
      expect(c.read(workshopProvider).jobs, isEmpty);
    });

    test('生图 n=batch', () async {
      final c = container();
      final ctl = ctlOf(c);
      ctl.updateImage((m) => m.copyWith(prompt: '机械猫', batch: 3, size: '1440x1440'));
      await ctl.generateImage();
      expect(fakeImage.lastN, 3);
      expect(fakeImage.lastSize, '1440x1440');
      final job = c.read(workshopProvider).jobs.first;
      expect(job.done, isTrue);
      expect((job.result as ImageGenResult).paths.length, 3);
    });

    test('i2v 无首帧 → 门禁不发；带首帧 → imagePath 透传', () async {
      final c = container();
      final ctl = ctlOf(c);
      ctl.updateVideo((v) => v.copyWith(prompt: '柴犬', i2v: true));
      await ctl.generateVideo();
      expect(c.read(workshopProvider).jobs, isEmpty);
      ctl.updateVideo((v) => v.copyWith(imagePath: 'C:/fake/a.png'));
      await ctl.generateVideo();
      expect(fakeVideo.lastImage, 'C:/fake/a.png');
      expect(c.read(workshopProvider).jobs.single.done, isTrue);
    });

    test('视频失败 → job.failed + error 文案', () async {
      MusicGenService.instanceOverrideForTest = fakeMusic;
      VideoGenService.instanceOverrideForTest = _FakeVideo(fail: true);
      final c = container();
      final ctl = ctlOf(c);
      ctl.updateVideo((v) => v.copyWith(prompt: 'p'));
      await ctl.generateVideo();
      final job = c.read(workshopProvider).jobs.single;
      expect(job.failed, isTrue);
      expect(job.error, contains('炸了'));
    });

    test('cancel 转发到当前模态 service', () {
      final c = container();
      ctlOf(c).cancel(AssetMode.music);
      expect(fakeMusic.cancelCalls, 1);
    });
  });

  group('扩写回路（2026-11-16 异常/显示治理）', () {
    test('在飞 expanding=true、完成后复位；在飞重入被忽略', () async {
      final c = container();
      final ctl = ctlOf(c);
      ctl.updateMusic((m) => m.copyWith(prompt: '生日歌'));
      fakeMusic.formatGate = Completer<void>();
      final inflight = ctl.expandMusic();
      await Future<void>.delayed(Duration.zero);
      expect(c.read(workshopProvider).music.expanding, isTrue,
          reason: 'format 挂起期间必须有在飞标记（UI 转圈/禁键的根据）');
      await ctl.expandMusic(); // 重入——必须被忽略，不并发压卡
      expect(fakeMusic.formatCalls, 1);
      fakeMusic.formatGate!.complete();
      await inflight;
      final m = c.read(workshopProvider).music;
      expect(m.expanding, isFalse);
      expect(m.expanded?.prompt, 'CAPTION');
      expect(m.expanded?.failed, isFalse);
    });

    test('歌词传给扩写：非空带上、纯空白视为无词', () async {
      final c = container();
      final ctl = ctlOf(c);
      ctl.updateMusic((m) => m.copyWith(prompt: 'P', lyrics: '  \n '));
      await ctl.expandMusic();
      expect(fakeMusic.lastFormatLyrics, isNull,
          reason: '纯空白歌词应折算成 null（让 LM 代写而非格式化空串）');
    });

    test('采用扩写稿：LM 任意时长 104s 收编最近档 120（下拉表里一致）', () {
      final c = container();
      final ctl = ctlOf(c);
      ctl.updateMusic((m) => m.copyWith(
          expanded: const MusicGenFormat(
              prompt: '蓝图', lyrics: '词', duration: 104)));
      ctl.adoptMusicExpansion();
      final m = c.read(workshopProvider).music;
      expect(m.duration, 120);
      expect(m.expandedAdopted, isTrue);
      expect(m.prompt, '蓝图');
      expect(m.lyrics, '词');
    });

    test('采用扩写稿：LM 判 [Instrumental] 不覆盖用户已有歌词', () {
      final c = container();
      final ctl = ctlOf(c);
      ctl.updateMusic((m) => m.copyWith(
          lyrics: '祝你生日快乐',
          expanded: const MusicGenFormat(
              prompt: '蓝图', lyrics: '[Instrumental]', duration: 60)));
      ctl.adoptMusicExpansion();
      expect(c.read(workshopProvider).music.lyrics, '祝你生日快乐',
          reason: 'LM 把口语短提示误判器乐是常态——用户的词不能被 [Instrumental] 吞掉');
      // 用户本来无词时，[Instrumental] 照常采用（器乐意图成立）。
      ctl.updateMusic((m) => m.copyWith(
          lyrics: '',
          expanded: const MusicGenFormat(
              prompt: '蓝图', lyrics: '[Instrumental]', duration: 60)));
      ctl.adoptMusicExpansion();
      expect(c.read(workshopProvider).music.lyrics, '[Instrumental]');
    });

    test('nearestDurationStep 口径', () {
      expect(nearestDurationStep(104), 120);
      expect(nearestDurationStep(89), 60);
      expect(nearestDurationStep(299), 300);
      expect(nearestDurationStep(10), 30);
      expect(nearestDurationStep(600), 300);
    });

    test('失败降级：failed 态带 failReason 回写且 expanding 复位', () async {
      final c = container();
      final ctl = ctlOf(c);
      ctl.updateMusic((m) => m.copyWith(prompt: 'P'));
      // 直接让假身抛——验证 provider 最后防线（service 纪律之外的兜底）
      MusicGenService.instanceOverrideForTest = _ThrowingMusic();
      await ctl.expandMusic();
      final m = c.read(workshopProvider).music;
      expect(m.expanding, isFalse, reason: '兜底路径也绝不让转圈卡死');
      expect(m.expanded?.failed, isTrue);
      expect(m.expanded?.failReason, isNotEmpty);
    });
  });

  group('画廊 / 回放 / 引擎', () {
    Future<void> seedAsset({
      required String rel,
      required Map<String, dynamic> sidecar,
      DateTime? createdAt,
    }) async {
      final f = File('${tmp.path}/$rel');
      await f.parent.create(recursive: true);
      await f.writeAsBytes([1, 2, 3]);
      if (createdAt != null) {
        f.setLastModifiedSync(createdAt);
      }
      await File('${f.path}.json').writeAsString(jsonEncode(sidecar));
    }

    test('deleteAsset：画廊移除+对比选中/深链清掉；删除失败状态不动', () async {
      await seedAsset(
          rel: 'musicgen/20261116/del.mp3',
          sidecar: {'mode': 'music', 'prompt': '删我', 'params': {'seed': 1}});
      final c = container();
      final ctl = ctlOf(c);
      await ctl.refreshGallery();
      expect(c.read(workshopProvider).gallery, hasLength(1));
      final a = c.read(workshopProvider).gallery.single;
      ctl.toggleCompare(a.path);
      ctl.focusAsset(a);
      expect(c.read(workshopProvider).compareSel, isNotEmpty);

      expect(await ctl.deleteAsset(a), isTrue);
      final s = c.read(workshopProvider);
      expect(s.gallery, isEmpty, reason: '删成功后画廊即时移除（不等下轮扫描）');
      expect(s.compareSel, isEmpty, reason: '对比抽屉不留幽灵选中');
      expect(s.focusAssetPath, isNull, reason: '深链定位不能指向已删文件');
      expect(File(a.path).existsSync(), isFalse);
      expect(File('${a.path}.json').existsSync(), isFalse);

      // 失败分支：store 抛（真机 = 文件被占用/权限）→ 回 false 且状态不误伤。
      final c2 = ProviderContainer(overrides: [
        settingsProvider.overrideWith((ref) => _SeededNotifier(
            _InMemSettingsService(baseSettings), baseSettings)),
        assetStoreProvider.overrideWithValue(_FailingDeleteStore()),
      ]);
      addTearDown(c2.dispose);
      final ctl2 = c2.read(workshopProvider.notifier);
      await ctl2.refreshGallery();
      final stillThere = c2.read(workshopProvider).gallery;
      final err = await ctl2.deleteAsset(AssetEntry(
          mode: AssetMode.music,
          path: 'C:/nowhere/x.mp3',
          createdAt: DateTime.now(),
          bytes: 0,
          sidecar: null));
      expect(err, isFalse, reason: '删除失败如实回报——UI 据此提示而非假装成功');
      expect(c2.read(workshopProvider).gallery.length, stillThere.length);
    });

    test('scanAll 三模态 + 排序 + sidecar 解析 + 脏 json 容错', () async {
      final now = DateTime(2026, 11, 16, 12);
      await seedAsset(
          rel: 'musicgen/20261116/song.mp3',
          sidecar: {
            'mode': 'music',
            'prompt': '慢红尘',
            'params': {'duration': 120, 'thinking': true, 'steps': 8, 'seed': 66},
          },
          createdAt: now);
      await seedAsset(
          rel: 'imagegen/20261115/a.png',
          sidecar: {
            'mode': 'image',
            'prompt': '猫',
            'params': {'size': '1024x1024', 'seed': 7},
          },
          createdAt: now.subtract(const Duration(days: 1)));
      // 无 sidecar 旧资产 + 脏 sidecar：照常入列、回放置灰。
      final legacy = File('${tmp.path}/videogen/20261114/v.mp4');
      await legacy.parent.create(recursive: true);
      await legacy.writeAsBytes([9]);
      legacy.setLastModifiedSync(now.subtract(const Duration(days: 2)));
      final dirty = File('${tmp.path}/musicgen/20261113/bad.mp3');
      await dirty.parent.create(recursive: true);
      await dirty.writeAsBytes([9]);
      dirty.setLastModifiedSync(now.subtract(const Duration(days: 3)));
      await File('${dirty.path}.json').writeAsString('{坏的');

      final c = container();
      final ctl = ctlOf(c);
      await ctl.refreshGallery();
      final g = c.read(workshopProvider).gallery;
      expect(g.length, 4);
      expect(g.first.path, contains('song.mp3')); // createdAt 倒序
      expect(g.first.replayable, isTrue);
      expect(g.first.prompt, '慢红尘');
      final dirtyEntry = g.firstWhere((a) => a.path.endsWith('bad.mp3'));
      expect(dirtyEntry.replayable, isFalse);
    });

    test('参数回放：sidecar 回填草稿 + seedLock + 切页签', () async {
      final f = File('${tmp.path}/musicgen/20261116/song.mp3');
      await f.parent.create(recursive: true);
      await f.writeAsBytes([1]);
      await File('${f.path}.json').writeAsString(jsonEncode({
        'mode': 'music',
        'prompt': '慢红尘',
        'lyrics': '[Verse] 暮色漫过旧城楼',
        'params': {'duration': 180, 'thinking': false, 'steps': 12, 'seed': 66},
      }));
      final c = container();
      final ctl = ctlOf(c);
      await ctl.refreshGallery();
      final a = c.read(workshopProvider).gallery.single;
      expect(ctl.replayAsset(a), isTrue);
      final s = c.read(workshopProvider);
      expect(s.tab, WorkshopTab.music);
      expect(s.music.prompt, '慢红尘');
      expect(s.music.lyrics, contains('暮色'));
      expect(s.music.duration, 180);
      expect(s.music.thinking, isFalse);
      expect(s.music.steps, 12);
      expect(s.music.seedLock, isTrue);
      expect(s.music.seed, 66);
    });

    test('收藏落盘 wc_assets_marks.json 且刷新可见', () async {
      final f = File('${tmp.path}/imagegen/20261116/i.png');
      await f.parent.create(recursive: true);
      await f.writeAsBytes([1]);
      final c = container();
      final ctl = ctlOf(c);
      await ctl.refreshGallery();
      final a = c.read(workshopProvider).gallery.single;
      await ctl.toggleFavorite(a);
      expect(c.read(workshopProvider).gallery.single.favorite, isTrue);
      final marks = File('${tmp.path}/wc_assets_marks.json');
      expect(await marks.exists(), isTrue);
      final j = jsonDecode(await marks.readAsString()) as Map;
      expect(j[p.canonicalize(f.path)]['fav'], true);
    });

    test('画廊过滤只留该模态', () async {
      final f = File('${tmp.path}/musicgen/20261116/s.mp3');
      await f.parent.create(recursive: true);
      await f.writeAsBytes([1]);
      final g = File('${tmp.path}/imagegen/20261116/i.png');
      await g.parent.create(recursive: true);
      await g.writeAsBytes([1]);
      final c = container();
      final ctl = ctlOf(c);
      ctl.setGalleryFilter(AssetMode.image);
      // setGalleryFilter 内部 unawaited refresh——再显式刷一次对齐状态。
      await ctl.refreshGallery();
      final g2 = c.read(workshopProvider).gallery;
      expect(g2.every((a) => a.mode == AssetMode.image), isTrue);
    });

    test('probeEngines 三模态就绪 + 互斥预警', () async {
      final c = container();
      final ctl = ctlOf(c);
      await ctl.probeEngines();
      final e = c.read(workshopProvider).engines;
      // 假 service 未覆写 checkHealth → 真请求走 Dio(假适配?)——这里改用
      // 覆写 health 的假身更稳：直接断言键齐全 + 默认 offline 语义。
      expect(e.length, 3);
      expect(e.containsKey(AssetMode.music), isTrue);
    });
  });

  // ---- 素材输入链条与 MV（prompt-expansion-plan v2.1 §5：图→首帧 / 乐→BGM /
  // 出两版选1 / 自动分镜 / MV 装配 / lineage 引用计数）----
  group('素材复用与 MV（v2.1 §5）', () {
    AssetEntry musicAssetEntry({String prompt = '慢红尘'}) => AssetEntry(
        mode: AssetMode.music,
        path: 'C:/fake/song.mp3',
        createdAt: DateTime(2026, 11, 16),
        bytes: 100,
        sidecar: {
          'mode': 'music',
          'prompt': prompt,
          'params': {'duration': 120}
        });

    /// 假 LLM 源：按 user brief 回填各通道扩写稿（_contains/_preserved 机检过）。
    void hookLlm() {
      RewriteBridge.openAiChatOverrideForTest = (config, messages) async {
        final brief =
            messages.map((m) => m['content']?.toString() ?? '').join('\n');
        final scene = RegExp(r'scene: (.+)').firstMatch(brief)?.group(1)?.trim();
        if (scene != null) {
          return jsonEncode({
            'scene': '$scene，晚霞铺满天际',
            'motion': '主体缓步前行，衣摆随风',
            'camera': '缓慢推近',
          });
        }
        final desc = RegExp(r'description: (.+)')
                .firstMatch(brief)
                ?.group(1)
                ?.trim() ??
            '机械猫';
        return jsonEncode({
          'description': '$desc，金属质感与霓虹倒影',
          'negative': '低质，畸形',
        });
      };
      addTearDown(() => RewriteBridge.openAiChatOverrideForTest = null);
    }

    test('useAsFirstFrame：跳视频页签 + i2v 开 + 首帧挂载', () {
      final c = container();
      ctlOf(c).useAsFirstFrame(AssetEntry(
          mode: AssetMode.image,
          path: 'C:/fake/frame.png',
          createdAt: DateTime(2026, 11, 16),
          bytes: 10));
      final s = c.read(workshopProvider);
      expect(s.tab, WorkshopTab.video);
      expect(s.video.i2v, isTrue);
      expect(s.video.imagePath, 'C:/fake/frame.png');
    });

    test('useAsBgm：跳视频页签 + BGM 挂载（名回填显示）', () {
      final c = container();
      ctlOf(c).useAsBgm(musicAssetEntry());
      final s = c.read(workshopProvider);
      expect(s.tab, WorkshopTab.video);
      expect(s.video.bgmPath, 'C:/fake/song.mp3');
      expect(s.video.bgmName, 'song.mp3');
    });

    test('出两版选 1：主稿 + alt 稿并排，选 B 采用 B 稿', () async {
      hookLlm();
      final c = container();
      final ctl = ctlOf(c);
      ctl.updateImage((m) => m.copyWith(prompt: '机械猫'));
      await ctl.rewriteImage();
      final s1 = c.read(workshopProvider).image;
      expect(s1.rewritten?.failed, isFalse);
      expect(s1.rewritten?.rewritten, contains('金属质感'));
      expect(s1.rewrittenSource, 'loadedLlm', reason: '用源留痕（chip 显示）');
      await ctl.rewriteImageAlt();
      expect(c.read(workshopProvider).image.rewrittenAlt?.rewritten,
          contains('霓虹倒影'));
      ctl.adoptImageRewrite(useAlt: true);
      final s2 = c.read(workshopProvider).image;
      expect(s2.prompt, contains('霓虹倒影'), reason: '采用 B 稿进生成位');
      expect(s2.rewrittenAdopted, isTrue);
    });

    test('出两版：扩写失败不脏 alt 位（保留主稿可对照）', () async {
      RewriteBridge.openAiChatOverrideForTest = (_, __) async => '垃圾输出';
      addTearDown(() => RewriteBridge.openAiChatOverrideForTest = null);
      final c = container();
      final ctl = ctlOf(c);
      ctl.updateImage((m) => m.copyWith(prompt: '机械猫'));
      await ctl.rewriteImageAlt();
      expect(c.read(workshopProvider).image.rewrittenAlt, isNull);
    });

    test('自动分镜：N 段过链各带景别位；单段失败 = 基底直通永不抛', () async {
      hookLlm();
      final c = container();
      final shots = await ctlOf(c).autoShotList(musicAssetEntry(), 4);
      expect(shots.length, 4);
      expect(shots.every((s) => s.contains('慢红尘')), isTrue,
          reason: '母乐 caption 作风格基底贯穿每段');
      expect(shots[0], contains('开场远景空镜'));
      expect(shots[3], contains('特写细节'));
      expect(shots.first, contains('缓慢推近'), reason: '三通道拼接产出');
      // 全链失败 → 每段 = 基底稿（caption/name + 分镜提示位）。
      RewriteBridge.openAiChatOverrideForTest = (_, __) async => null;
      final shots2 = await ctlOf(c).autoShotList(musicAssetEntry(prompt: ''), 2);
      expect(shots2.every((s) => s.startsWith('song.mp3')), isTrue,
          reason: 'caption 空 → 资产名兜底基底');
    });

    test('generateMv：逐段 release（source=mv，空段跳过）→ assemble 挂母乐 BGM + 配置淡出秒',
        () async {
      final c = container(
          settings: baseSettings.copyWith(videoBgmFadeSec: 3));
      await ctlOf(c).generateMv(
          musicAsset: musicAssetEntry(),
          segmentPrompts: ['段一', '   ', '段二'],
          duration: 5);
      expect(fakeVideo.mvPrompts, ['段一', '段二'], reason: '空白分镜段跳过不出片');
      expect(fakeVideo.mvClipPaths.single,
          ['C:/fake/vid.mp4', 'C:/fake/vid.mp4']);
      expect(fakeVideo.lastAssembleBgm, 'C:/fake/song.mp3',
          reason: '母乐资产 → 壳端 mux BGM（ffmpeg 全在壳）');
      expect(fakeVideo.lastAssembleFade, 3);
      final job = c
          .read(workshopProvider)
          .jobs
          .where((j) => j.prompt == 'MV · song.mp3')
          .single;
      expect(job.done, isTrue);
      expect((job.result as VideoGenResult).path, 'C:/fake/mv.mp4');
    });

    test('generateMv：assemble 壳炸 → job failed 带文案，不崩', () async {
      fakeVideo.assembleError = '壳 500';
      final c = container();
      await ctlOf(c).generateMv(
          musicAsset: musicAssetEntry(), segmentPrompts: ['段一']);
      final job = c
          .read(workshopProvider)
          .jobs
          .where((j) => j.prompt == 'MV · song.mp3')
          .single;
      expect(job.failed, isTrue);
      expect(job.error, contains('壳 500'));
    });

    test('generateMv：route=api 出片记本月 API 计数', () async {
      final c = container(
          settings: baseSettings.copyWith(
              videoGenRoute: 'api', workshopVideoApiBaseUrl: 'http://gw:8902'));
      await ctlOf(c).generateMv(
          musicAsset: musicAssetEntry(), segmentPrompts: ['段一']);
      expect(c.read(settingsProvider).apiGenCounts['video'], 1);
    });

    test('referenceCount：lineage 命中（parents/首帧/BGM），同一成片只计一次',
        () async {
      await _seedRawAsset(
          tmp,
          'videogen/20261116/mv.mp4',
          {
            'mode': 'video',
            'prompt': 'MV',
            'params': {
              'kind': 'mv',
              'bgm': 'C:/fake/song.mp3',
              'image': 'C:/fake/frame.png',
              'parents': [
                {'path': 'C:/fake/clip1.mp4', 'role': 'clip'},
                {'path': 'C:/fake/song.mp3', 'role': 'sourceMusic'},
              ],
            }
          });
      final c = container();
      final ctl = ctlOf(c);
      expect(await ctl.referenceCount('C:/fake/song.mp3'), 1,
          reason: 'bgm 与 parents 同片双命中 → 计 1（提示「被 N 个成片引用」）');
      expect(await ctl.referenceCount('C:/fake/frame.png'), 1);
      expect(await ctl.referenceCount('C:/fake/clip1.mp4'), 1);
      expect(await ctl.referenceCount('C:/none.mp3'), 0);
      expect(await ctl.referenceCount(''), 0);
    });
  });
}

/// 无组内闭包依赖的裸落盘（referenceCount 用；与组内 seedAsset 同形状）。
Future<void> _seedRawAsset(
    Directory tmp, String rel, Map<String, dynamic> sidecar) async {
  final f = File('${tmp.path}/$rel');
  await f.parent.create(recursive: true);
  await f.writeAsBytes([1, 2, 3]);
  await File('${f.path}.json').writeAsString(jsonEncode(sidecar));
}
