// 工坊壳 widget 冒烟（creation-workshop-plan §8 P0 DoD 的下限件）：
// 全屏壳能 pump、EngineBar 三芯片渲染、页签互切工作台正确换体、互斥预警
// 在 ≥2 就绪时出现。三 service 经 instanceOverrideForTest 注入假身
// （health 全就绪）、画廊经 docsDirOverride 注入空临时目录——零 HTTP。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:wangcai/models/local_model.dart';
import 'package:wangcai/providers/settings_provider.dart';
import 'package:wangcai/providers/workshop_provider.dart';
import 'package:wangcai/screens/workshop/workshop_screen.dart';
import 'package:wangcai/services/api_key_store.dart';
import 'package:wangcai/services/asset_store.dart';
import 'package:wangcai/services/image_gen_service.dart';
import 'package:wangcai/services/music_gen_service.dart';
import 'package:wangcai/services/prompt_rewrite/prompt_rewrite_bridge.dart';
import 'package:wangcai/services/settings_service.dart';
import 'package:wangcai/services/video_gen_service.dart';
import 'package:wangcai/widgets/rewrite_source_chips.dart';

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
  Completer<void>? formatGate; // 非空 = format 挂起（在飞态测试）
  int formatCalls = 0;

  @override
  Future<MusicGenHealth> checkHealth(MusicGenConfig config) async =>
      const MusicGenHealth(
          reachable: true,
          authorized: true,
          message: 'ok',
          modelsInitialized: true,
          loadedModel: 'acestep-v15-xl-turbo');

  @override
  Future<MusicGenFormat> format(
      {required MusicGenConfig config,
      required String prompt,
      String? lyrics,
      int? durationSec,
      String? language}) async {
    formatCalls++;
    final gate = formatGate;
    if (gate != null) await gate.future;
    return MusicGenFormat(
        prompt: '蓝图 caption',
        lyrics: List.generate(12, (i) => '歌词行$i').join('\n'),
        duration: 104,
        bpm: 128,
        keyScale: 'C Major',
        original: prompt);
  }
}

class _FakeImage extends ImageGenService {
  _FakeImage() : super(dio: Dio());
  @override
  Future<ImageGenHealth> checkHealth(ImageGenConfig config) async =>
      const ImageGenHealth(
          reachable: true, authorized: true, message: 'ok', modelStatus: 'ready');
}

class _FakeVideo extends VideoGenService {
  _FakeVideo() : super(dio: Dio());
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

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('workshop_ui');
    AssetStore.docsDirOverride = () async => tmp;
    // 扩写链的 loadMusicGenConfig 要读安全存储（插件通道）——假时钟下
    // 永不完成会把 expandMusic 吊死在 in-flight；换内存实现走微任务。
    apiKeyStore = MemoryApiKeyStore();
    fakeMusic = _FakeMusic();
    MusicGenService.instanceOverrideForTest = fakeMusic;
    ImageGenService.instanceOverrideForTest = _FakeImage();
    VideoGenService.instanceOverrideForTest = _FakeVideo();
    // auto 链顺到 loadedLlm/api 源会走真实 Dio（假时钟下 socket 续体不驱动
    // =吊死）——注入「该源失败」假身，链在 serverNative 收口。
    RewriteBridge.openAiChatOverrideForTest = (_, __) async => null;
  });

  tearDown(() async {
    apiKeyStore = SecureApiKeyStore();
    MusicGenService.instanceOverrideForTest = null;
    ImageGenService.instanceOverrideForTest = null;
    VideoGenService.instanceOverrideForTest = null;
    RewriteBridge.openAiChatOverrideForTest = null;
    AssetStore.docsDirOverride = null;
    // Image.file 的解码流可能还攥着句柄（Windows deleteSync errno 32）——
    // 让真事件循环转一圈放行 IO 再删，删不动就退避重试。
    for (var i = 0; i < 40 && tmp.existsSync(); i++) {
      try {
        await tmp.delete(recursive: true);
      } catch (_) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
    }
  });

  /// 等真实 IO/通道落定（plugins_panel_test settleIoUntil 同款纪律）：
  /// 画廊扫描是 dart:io——假时钟里永远不完成，galleryLoading 吊死会让
  /// 头部转圈永远转、pumpAndSettle 直接超时；条件轮询，等不到就报出来。
  Future<void> settleWorkshop(WidgetTester tester, ProviderContainer c) async {
    await tester.runAsync(() async {
      for (var i = 0; i < 200; i++) {
        await tester.pump(const Duration(milliseconds: 20));
        await Future<void>.delayed(const Duration(milliseconds: 5));
        final s = c.read(workshopProvider);
        if (i >= 8 && !s.galleryLoading && s.engines.length == 3) break;
      }
    });
    // 数据回写可能发生在最后一次 pump 之后——runAsync 外补帧让树追上状态。
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 50));
    final s = c.read(workshopProvider);
    expect(s.galleryLoading, isFalse, reason: '画廊扫描没落定（runAsync 没生效？）');
    expect(s.engines.length, 3, reason: 'probeEngines 没回写（microtask 没跑？）');
  }

  Future<ProviderContainer> pumpWorkshop(WidgetTester tester,
      {Size size = const Size(1200, 900)}) async {
    // 真·逻辑像素定屏：setSurfaceSize 走 physicalSize 而测试窗默认 dpr=3——
    // 「1200 宽」实际只有 400 逻辑像素，宽屏用例一直在走窄屏分支（画廊不
    // 渲染都没断言抓到，2026-11-16 删除用例才暴露）。直控 view+dpr=1。
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final c = ProviderContainer(overrides: [
      settingsProvider.overrideWith((ref) =>
          _SeededNotifier(_InMemSettingsService(baseSettings), baseSettings)),
    ]);
    addTearDown(c.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
        container: c, child: const MaterialApp(home: WorkshopScreen())));
    await settleWorkshop(tester, c);
    return c;
  }

  testWidgets('宽屏：标题/三页签/EngineBar 三芯片/互斥预警/音乐工作台', (tester) async {
    final c = await pumpWorkshop(tester);
    expect(find.text('创作工坊'), findsOneWidget);
    // 风格融合后：页签 = Material 图标+小字（设置页语言），chip 去 emoji。
    expect(find.widgetWithText(Tab, '音乐'), findsOneWidget);
    expect(find.textContaining('音乐 :8900'), findsOneWidget);
    expect(find.textContaining('图像 :8899'), findsOneWidget);
    expect(find.textContaining('视频 :8901'), findsOneWidget);
    // 三引擎假 health 全就绪 → 互斥预警常驻。
    expect(c.read(workshopProvider).engines.values.where((e) => e.reachable).length, 3,
        reason: '假身 checkHealth 应全可达（probeEngines 未生效？）');
    expect(find.textContaining('个引擎同时在卡'), findsOneWidget);
    // 音乐工作台默认体：扩写按钮 + 批量生成键。
    expect(find.textContaining('生成 1 首'), findsOneWidget);
  });

  testWidgets('页签互切：视频体出现 i2v 档位，图像体出现生成 N 张', (tester) async {
    await pumpWorkshop(tester);
    await tester.tap(find.widgetWithText(Tab, '视频'));
    await tester.pumpAndSettle();
    expect(find.text('文生视频'), findsOneWidget);
    expect(find.text('图生视频'), findsOneWidget);
    expect(find.text('生成视频'), findsOneWidget);
    await tester.tap(find.widgetWithText(Tab, '图像'));
    await tester.pumpAndSettle();
    expect(find.textContaining('生成 1 张'), findsOneWidget);
  });

  testWidgets('扩写在飞反馈 + 扩写稿卡（原话对照/歌词全文展开/采用收编档位）',
      (tester) async {
    final c = await pumpWorkshop(tester);
    final ctl = c.read(workshopProvider.notifier);
    ctl.updateMusic((m) => m.copyWith(prompt: '写首生日歌'));
    fakeMusic.formatGate = Completer<void>();
    unawaited(ctl.expandMusic()); // 假时钟下不 await——挂在 gate 上
    await tester.pump();
    expect(find.text('扩写中…'), findsOneWidget,
        reason: '在飞必须有按钮级反馈（旧版无反馈=用户以为坏了连点压卡）');
    expect(find.textContaining('正在写歌曲蓝图'), findsOneWidget);
    fakeMusic.formatGate!.complete();
    for (var i = 0; i < 50 && c.read(workshopProvider).music.expanded == null; i++) {
      await tester.pump();
    }
    expect(find.text('扩写蓝图'), findsOneWidget);
    expect(find.textContaining('原话：写首生日歌'), findsOneWidget);
    expect(find.textContaining('展开全文（共 12 行）'), findsOneWidget,
        reason: '长歌词默认 8 行折叠但必须可展开全文');
    await tester.tap(find.textContaining('展开全文'));
    await tester.pump();
    expect(find.textContaining('收起歌词'), findsOneWidget);
    // 采用：LM 任意 104s → 收编 120 档（时长下拉表里一致的前提）。
    await tester.tap(find.text('采用'));
    await tester.pump();
    expect(c.read(workshopProvider).music.duration, 120);
  });

  testWidgets('歌词密度预警：稀疏歌词+长时长提示后半段糊化；充足则安静',
      (tester) async {
    final c = await pumpWorkshop(tester);
    final ctl = c.read(workshopProvider.notifier);
    ctl.updateMusic((m) => m.copyWith(
        prompt: 'P', lyrics: '祝你生日快乐\n天天都快乐', duration: 120));
    await tester.pump();
    expect(find.textContaining('歌词偏少'), findsOneWidget,
        reason: '2 行 ≈10s 撑不满 120s——正是「后面听不出唱什么」的成因，必须提示');
    ctl.updateMusic(
        (m) => m.copyWith(lyrics: List.generate(20, (i) => '行$i').join('\n')));
    await tester.pump();
    expect(find.textContaining('歌词偏少'), findsNothing,
        reason: '20 行 ≈100s 对 120s 目标足够，不唠叨');
    ctl.updateMusic((m) => m.copyWith(clearExpanded: true, lyrics: ''));
    await tester.pump();
    expect(find.textContaining('歌词偏少'), findsNothing,
        reason: '空歌词=器乐/LM 代写，不唠叨');
  });

  testWidgets('画廊删除：删除键→确认框→取消保留→再删确认→卡片消失', (tester) async {
    // 真文件入画廊（AssetStore 扫 tmp 目录，删除走真文件系统）。
    await tester.runAsync(() async {
      final img = File('${tmp.path}/imagegen/20261116/a.png');
      await img.parent.create(recursive: true);
      await img.writeAsBytes([137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82, 0, 0, 0, 1, 0, 0, 0, 1, 8, 6, 0, 0, 0, 31, 21, 196, 137, 0, 0, 0, 13, 73, 68, 65, 84, 120, 218, 99, 100, 96, 248, 95, 15, 0, 2, 135, 1, 128, 235, 71, 186, 146, 0, 0, 0, 0, 73, 69, 78, 68, 174, 66, 96, 130]); // 真 1x1 png
      await File('${img.path}.json')
          .writeAsString('{"mode":"image","prompt":"机械猫"}');
    });
    final c = await pumpWorkshop(tester);
    // ignore: avoid_print
    expect(find.textContaining('机械猫'), findsOneWidget);

    await tester.tap(find.byTooltip('删除'));
    // _confirmDelete 里有 referenceCount().timeout(1500ms) 尽力而为守卫：
    // 裸 pumpAndSettle 不保证把假钟推到超时点、真 IO 续体也未必在窗口内落地
    // ——runAsync 边放行事件循环边补帧直到对话框现身（本文件既定纪律）。
    await tester.runAsync(() async {
      for (var i = 0; i < 100; i++) {
        await tester.pump(const Duration(milliseconds: 20));
        await Future<void>.delayed(const Duration(milliseconds: 5));
        if (find.text('删除作品').evaluate().isNotEmpty) break;
      }
    });
    expect(find.text('删除作品'), findsOneWidget, reason: '不可逆操作必须先过确认框');

    await tester.tap(find.widgetWithText(TextButton, '取消'));
    await tester.pumpAndSettle();
    expect(await tester.runAsync(() => File('${tmp.path}/imagegen/20261116/a.png').exists()), isTrue,
        reason: '取消不能误删');

    await tester.tap(find.byTooltip('删除'));
    await tester.runAsync(() async {
      for (var i = 0; i < 100; i++) {
        await tester.pump(const Duration(milliseconds: 20));
        await Future<void>.delayed(const Duration(milliseconds: 5));
        if (find.widgetWithText(FilledButton, '删除').evaluate().isNotEmpty) {
          break;
        }
      }
    });
    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await tester.pump(); // 关对话框
    // deleteAsset 走真文件系统——假时钟里 await 永不完成；且 IO 续体排在
    // fake 微任务队列，runAsync 窗口里要边放行事件循环边补帧（settleWorkshop
    // 同款），干等 Future.delayed 不 pump 会让链吊死在 exists() 续体上。
    await tester.runAsync(() async {
      for (var i = 0; i < 100; i++) {
        await tester.pump(const Duration(milliseconds: 20));
        await Future<void>.delayed(const Duration(milliseconds: 5));
        if (c.read(workshopProvider).gallery.isEmpty) break;
      }
    });
    await tester.pumpAndSettle();
    expect(find.textContaining('还没有作品'), findsOneWidget,
        reason: '删除后画廊即时更新为空态');
    expect(await tester.runAsync(() => File('${tmp.path}/imagegen/20261116/a.png').exists()), isFalse);
    expect(await tester.runAsync(
            () => File('${tmp.path}/imagegen/20261116/a.png.json').exists()), isFalse,
        reason: 'sidecar 不留孤儿');
  });

  testWidgets('画廊血缘徽标 + 删除引用提示（v2.1 §5.2）', (tester) async {
    final imgPath = '${tmp.path}/imagegen/20261116/f.png';
    await tester.runAsync(() async {
      final img = File(imgPath);
      await img.parent.create(recursive: true);
      await img.writeAsBytes([1]);
      await File('${img.path}.json')
          .writeAsString('{"mode":"image","prompt":"首帧图"}');
      final mv = File('${tmp.path}/videogen/20261116/mv.mp4');
      await mv.parent.create(recursive: true);
      await mv.writeAsBytes([9]);
      mv.setLastModifiedSync(DateTime(2026, 11, 15)); // 画廊倒序：图卡在首
      await File('${mv.path}.json').writeAsString(jsonEncode({
        'mode': 'video',
        'prompt': 'MV 成片',
        'params': {
          'kind': 'mv',
          'bgm': '${tmp.path}/musicgen/20261116/song.mp3',
          'image': imgPath,
          'parents': [
            {'path': imgPath, 'role': 'firstFrame'}
          ],
        }
      }));
    });
    final c = await pumpWorkshop(tester);
    expect(find.byIcon(Icons.movie_filter), findsOneWidget,        reason: 'MV 成片徽标（kind=mv）');
    expect(find.byIcon(Icons.music_note), findsWidgets,
        reason: '带配乐徽标（页签图标同形，计数只要求出现）');
    expect(find.byIcon(Icons.image_outlined), findsWidgets,
        reason: '带首帧徽标');

    // 删被引用图 → 确认框明示「正被 1 个成片引用」；sidecar 扫描是真 IO，
    // runAsync 边放行事件循环边补帧（画廊删除用例同款纪律），500ms 超时
    // 兜底不触发 → 引用数真实上报。删除键在缩略图 Stack 内（与 prompt 文本
    // 非祖先关系），画廊 createdAt 倒序 → 第一张是最新入列的图卡。
    expect(find.textContaining('首帧图'), findsOneWidget);
    // 预热 sidecar 扫描（Windows 首扫目录 IO 可超 500ms——预热后正式
    // 确认框路径秒回，不撞 1.5s 尽力而为超时）。
    await tester.runAsync(() async {
      final n = await c.read(workshopProvider.notifier).referenceCount(imgPath);
      expect(n, 1, reason: 'lineage 命中面自检（parents+image 同片 → 1）');
    });
    await tester.tap(find.byTooltip('删除').first);
    await tester.runAsync(() async {
      for (var i = 0; i < 100; i++) {
        await tester.pump(const Duration(milliseconds: 20));
        await Future<void>.delayed(const Duration(milliseconds: 10));
        if (find.text('删除作品').evaluate().isNotEmpty) break;
      }
    });
    expect(find.text('删除作品'), findsOneWidget);
    expect(find.textContaining('正被 1 个成片引用'), findsOneWidget,
        reason: 'lineage 引用提示（parents+image 同片命中 → 计 1）');
    await tester.tap(find.widgetWithText(TextButton, '取消'));
    await tester.pumpAndSettle();
  });

  testWidgets('多模态设置页：AppBar ⚙ 入口 + 六大区块渲染 + 出厂候选',
      (tester) async {
    // 超高视口：ListView 惰性构建，矮屏下区块在视口外不 build。
    await pumpWorkshop(tester, size: const Size(1200, 9000));
    await tester.tap(find.byTooltip('多模态设置'));
    await tester.pumpAndSettle();
    for (final t in [
      '三壳服务',
      '扩写与提问',
      '生成路由与 API 网关',
      '模型候选注册表',
      '画廊与清理',
      '提问词库（chip 自沉淀）',
    ]) {
      expect(find.text(t), findsWidgets, reason: '区块缺失：$t');
    }
    expect(find.textContaining('LTX-Video 2B'), findsWidgets,
        reason: '注册表出厂候选渲染（模型不写死——来自 kDefaultModelRegistry）');
    expect(find.textContaining('可灵'), findsWidgets);
  });

  testWidgets('扩写来源 chip：无 NPU 能力整档隐藏；有本地模型才现身',
      (tester) async {
    Future<ProviderContainer> pumpChips(List<LocalModelConfig> models,
        {String pin = 'auto'}) async {
      final s = baseSettings.copyWith(
          localModels: models, promptRewriteSourceImage: pin);
      final c = ProviderContainer(overrides: [
        settingsProvider.overrideWith(
            (ref) => _SeededNotifier(_InMemSettingsService(s), s)),
      ]);
      addTearDown(c.dispose);
      // StateNotifier 无订阅者时 mounted=false → probe 结果被 mounted 守卫吞掉；
      // 先订阅保活（真实页面里由页签 watch 承担）。
      final sub = c.listen(workshopProvider, (_, __) {});
      addTearDown(sub.close);
      await c.read(workshopProvider.notifier).probeRewriteSources('image');
      // key 必给：两阶段用不同 container 但同 const 子树 → updateChild 短路，
      // Consumer 不重绑旧 container，chip 停留在旧状态（实锤）。
      await tester.pumpWidget(UncontrolledProviderScope(
          container: c,
          child: MaterialApp(
              home: Scaffold(
                  body: RewriteSourceChips(
                      key: ValueKey('chips-${models.length}-$pin'),
                      modality: 'image')))));
      await tester.pump();
      return c;
    }

    await pumpChips(const []);
    expect(find.text('自动'), findsOneWidget);
    expect(find.text('本地 NPU'), findsNothing,
        reason: '无 NPU 能力整档隐藏（非置灰——§3.1 拍板）');

    final c = await pumpChips(const [
      LocalModelConfig(id: 'm1', name: 'm1', modelPath: 'C:/m/gguf')
    ]);
    expect(c.read(workshopProvider).npuCapable, isTrue,
        reason: 'probe 后判据：${c.read(workshopProvider).rewriteSources}');
    expect(find.text('本地 NPU'), findsOneWidget);

    // 钉选 localNpu 且引擎未载 → 行内双加载键（2026-11-17 拍板：本地加载
    // 只给 CPU/NPU/API，GPU 系无任何入口——键面即验收面）。
    await pumpChips(const [
      LocalModelConfig(id: 'm1', name: 'm1', modelPath: 'C:/m/gguf')
    ], pin: 'localNpu');
    expect(find.text('NPU 加载'), findsOneWidget);
    expect(find.text('CPU 加载'), findsOneWidget);
    expect(find.text('一键加载'), findsNothing);
  });

  testWidgets('窄屏（<900dp）：画廊收进 AppBar 抽屉入口', (tester) async {
    await pumpWorkshop(tester, size: const Size(420, 900));
    expect(find.byTooltip('画廊'), findsOneWidget);
    await tester.tap(find.byTooltip('画廊'));
    await tester.pumpAndSettle();
    // 底部抽屉起 + 空画廊占位（无资产不炸）。
    expect(find.textContaining('创作工坊'), findsWidgets);
  });
}
