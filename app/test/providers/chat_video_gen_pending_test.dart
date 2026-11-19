// 出片确认卡状态机单测（prompt-expansion-plan v2.1 §5.2/§6 chat 侧统一草稿
// 确认；锚定 chat_provider.generateVideoDirect / confirmVideoGen /
// regenerateVideoRewrite / cancelVideoGen 与 groupMessages 的
// VideoGenConfirmUnit 分流；chat_music_gen_pending_test 同款容器口径）。
//
// ①扩写成功 → 只落 user + 确认卡不起 job；②确认未改稿 → 拼接稿直发；
// ③卡面编辑 → 编辑稿直发；④用原话 → 原话直发；⑤扩写失败/壳未配置 →
// 直发且占位不残留（永不阻塞）；⑥重扩只刷卡面；⑦单飞互斥；⑧失败落库；
// ⑨route=api 计数；⑩VideoGenConfirmUnit 分流 + 脏 genMeta 不当卡。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:wangcai/models/chat_message.dart';
import 'package:wangcai/platform/inference_backend.dart';
// storageServiceProvider 两文件同名可见，统一从 shared_providers 取。
import 'package:wangcai/providers/chat_provider.dart'
    hide storageServiceProvider;
import 'package:wangcai/providers/project_provider.dart';
import 'package:wangcai/providers/settings_provider.dart';
import 'package:wangcai/providers/shared_providers.dart';
import 'package:wangcai/providers/video_gen_provider.dart';
import 'package:wangcai/services/api_key_store.dart';
import 'package:wangcai/services/prompt_rewrite/prompt_rewrite_bridge.dart';
import 'package:wangcai/services/settings_service.dart';
import 'package:wangcai/services/storage_service.dart';
import 'package:wangcai/services/video_gen_service.dart';
import 'package:wangcai/widgets/agent_workflow.dart';

const kOriginal = '机械猫在雨夜霓虹街巷缓步前行';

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

class _NullInference implements InferenceBackend {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('出片状态机不触引擎');
}

/// 假出片服务：不起 HTTP；generate 记录参数、可挂闸、可抛。
class _FakeVideoGen extends VideoGenService {
  _FakeVideoGen({this.throwOnGenerate});
  final VideoGenException? throwOnGenerate;
  final prompts = <String>[];
  final durationsPassed = <int?>[];
  final sourcesPassed = <String>[];
  int cancels = 0;
  Completer<void>? gate;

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
    prompts.add(prompt);
    durationsPassed.add(durationSec);
    sourcesPassed.add(source);
    if (gate != null) await gate!.future;
    if (throwOnGenerate != null) throw throwOnGenerate!;
    return VideoGenResult(
        path: 'C:/fake/vid.mp4',
        seed: 7,
        duration: durationSec ?? 5,
        fps: fps ?? 24,
        size: size ?? '832x480',
        metas: const {},
        ms: 100,
        prompt: prompt,
        imagePath: imagePath ?? '',
        model: config.model);
  }

  @override
  void cancelActive() => cancels++;

  @override
  Future<VideoGenHealth> checkHealth(VideoGenConfig config) async =>
      const VideoGenHealth(
          reachable: true,
          authorized: true,
          message: 'ok',
          modelsInitialized: true,
          loadedModel: 'ltx-video-2b');
}

InferenceSettings _settings(
        {bool enabled = true, String route = 'auto', bool te = true}) =>
    InferenceSettings(
      workshopVideoEnabled: enabled,
      workshopVideoBaseUrl: 'http://127.0.0.1:8901',
      workshopVideoModel: 'ltx-video-2b',
      workshopVideoDefaultDuration: 5,
      workshopVideoDefaultSize: '832x480',
      videoGenRoute: route,
      workshopVideoApiBaseUrl: 'http://gw.local:8902',
      // loadedLlm 源判据：:8899 壳地址非空（扩写走注入的假 openAiChat）。
      imageGenEnabled: te,
      imageGenBaseUrl: te ? 'http://127.0.0.1:8899' : '',
    );

/// 假 LLM 回复剧本：scene 含原话前缀（视频模板 _contains 机检）。
String _videoJson({String extra = '，全息广告的光斑在积水里晃动'}) => jsonEncode({
      'scene': '$kOriginal$extra',
      'motion': '关节伺服轻响，尾巴平衡摆动，雨水沿装甲滑落',
      'camera': '低角度缓慢推轨，浅景深',
    });

/// 按 user brief（'scene: …' 行）回填原话的剧本——保证 _contains 机检过。
String _videoJsonFor(List<Map<String, dynamic>> messages,
    {String extra = '，全息广告的光斑在积水里晃动'}) {
  final brief = messages.map((m) => m['content']?.toString() ?? '')
      .join('\n');
  final seed = RegExp(r'scene: (.+)').firstMatch(brief)?.group(1)?.trim() ??
      kOriginal;
  return jsonEncode({
    'scene': '$seed$extra',
    'motion': '关节伺服轻响，尾巴平衡摆动，雨水沿装甲滑落',
    'camera': '低角度缓慢推轨，浅景深',
  });
}

Future<List<ChatMessage>> _msgs(StorageService s) => s.getAllMessages('c1');

bool _isCard(ChatMessage m) {
  if (m.genMeta == null) return false;
  try {
    final j = jsonDecode(m.genMeta!);
    return j is Map && j['pendingVideoGen'] == true;
  } catch (_) {
    return false;
  }
}

void main() {
  late Directory tmp;
  late StorageService storage;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('wc_vidpending_');
    StorageService.dbPathOverrideForTest = '${tmp.path}/test.db';
    storage = StorageService();
    // buildPolicy/loadVideoGenConfig 要读安全存储——假时钟下换内存实现。
    apiKeyStore = MemoryApiKeyStore();
  });

  tearDown(() async {
    VideoGenService.instanceOverrideForTest = null;
    RewriteBridge.openAiChatOverrideForTest = null;
    apiKeyStore = SecureApiKeyStore();
    StorageService.dbPathOverrideForTest = null;
    await StorageService.closeForTest();
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  ProviderContainer make({
    VideoGenService? gen,
    InferenceSettings? settings,
    Future<String?> Function(dynamic config, List<Map<String, dynamic>>
            messages)?
        chat,
  }) {
    VideoGenService.instanceOverrideForTest = gen ?? _FakeVideoGen();
    RewriteBridge.openAiChatOverrideForTest =
        chat ?? (config, messages) async => _videoJsonFor(messages);
    final s = settings ?? _settings();
    final svc = _InMemSettingsService(s);
    return ProviderContainer(overrides: [
      storageServiceProvider.overrideWithValue(storage),
      activeProjectIdProvider.overrideWith((ref) => 'p_default'),
      inferenceServiceProvider.overrideWithValue(_NullInference()),
      settingsProvider.overrideWith((ref) => _SeededNotifier(svc, s)),
      chatNotifierProvider.overrideWith((ref) => ChatNotifier(
            ref,
            ref.read(inferenceServiceProvider),
            ref.read(storageServiceProvider),
          )),
    ]);
  }

  ChatNotifier notifier(ProviderContainer c) =>
      c.read(chatNotifierProvider.notifier);

  test('扩写成功：只落 user + 确认卡（三通道），不起 job，占位转正不留痕',
      () async {
    final gen = _FakeVideoGen();
    final c = make(gen: gen);
    addTearDown(c.dispose);

    await notifier(c).generateVideoDirect('c1', '/影 $kOriginal');

    expect(gen.prompts, isEmpty, reason: '确认前绝不起 job');
    expect(c.read(videoGenJobsProvider), isEmpty);
    final msgs = await _msgs(storage);
    expect(msgs.map((m) => m.role).toList(),
        [MessageRole.user, MessageRole.assistant]);
    expect(msgs[0].content, kOriginal, reason: '「/影 」前缀已剥');
    expect(_isCard(msgs[1]), isTrue);
    expect(msgs[1].content, contains('低角度缓慢推轨'),
        reason: '占位卡被同 id upsert 为扩写拼接稿');
    expect(msgs[1].content.contains('扩写中'), isFalse);
    final meta = jsonDecode(msgs[1].genMeta!) as Map<String, dynamic>;
    expect(meta['pendingVideoGen'], true);
    expect(meta['confirmed'], false);
    expect(meta['original'], kOriginal);
    expect(meta['source'], 'loadedLlm');
    expect(meta['duration'], 5);
    final ch = meta['channels'] as Map<String, dynamic>;
    expect(ch['scene'], startsWith(kOriginal), reason: 'scene 含原话（机检口径）');
    expect(ch['motion'], isNotEmpty);
    expect(ch['camera'], isNotEmpty);
  });

  test('确认未改稿：同 id 置 confirmed，三通道拼接稿直发（source=chat）',
      () async {
    final gen = _FakeVideoGen();
    final c = make(gen: gen);
    addTearDown(c.dispose);

    await notifier(c).generateVideoDirect('c1', kOriginal);
    final card = (await _msgs(storage)).firstWhere(_isCard);
    final ch =
        ((jsonDecode(card.genMeta!) as Map)['channels'] as Map).cast<String, String>();
    final joined = [ch['scene'], ch['motion'], ch['camera']]
        .where((x) => (x ?? '').isNotEmpty)
        .join('，');

    await notifier(c).confirmVideoGen('c1', card.id);

    expect(gen.prompts, [joined]);
    expect(gen.durationsPassed.single, 5);
    expect(gen.sourcesPassed.single, 'chat');
    final msgs = await _msgs(storage);
    final confirmed = msgs.firstWhere((m) => m.id == card.id);
    expect((jsonDecode(confirmed.genMeta!) as Map)['confirmed'], true);
    expect(confirmed.content, joined);
    final result = msgs.firstWhere((m) => m.id.startsWith('vida_'));
    expect(result.videoPath, 'C:/fake/vid.mp4');
    final rmeta = jsonDecode(result.genMeta!) as Map<String, dynamic>;
    expect(rmeta['kind'], 'video');
    expect(rmeta['seed'], 7);
    expect(result.content, contains('seed 7'));
    expect(c.read(videoGenJobsProvider), isEmpty, reason: '完成后 job 清位');
  });

  test('卡面编辑通道：编辑稿直发（未动通道沿用扩写稿）', () async {
    final gen = _FakeVideoGen();
    final c = make(gen: gen);
    addTearDown(c.dispose);

    await notifier(c).generateVideoDirect('c1', kOriginal);
    final card = (await _msgs(storage)).firstWhere(_isCard);

    await notifier(c).confirmVideoGen('c1', card.id, channels: {
      'scene': '赛博朋克都市天台，霓虹招牌闪烁',
      'motion': '',
      'camera': '环绕升镜',
    });

    expect(gen.prompts.single, '赛博朋克都市天台，霓虹招牌闪烁，环绕升镜',
        reason: '空通道被跳过，编辑值生效');
  });

  test('用原话：original 直发', () async {
    final gen = _FakeVideoGen();
    final c = make(gen: gen);
    addTearDown(c.dispose);

    await notifier(c).generateVideoDirect('c1', kOriginal);
    final card = (await _msgs(storage)).firstWhere(_isCard);
    await notifier(c).confirmVideoGen('c1', card.id, useOriginal: true);

    expect(gen.prompts, [kOriginal]);
  });

  test('扩写失败（LLM 回炉垃圾）：占位删除 + 原话直发，不留「扩写中」',
      () async {
    final gen = _FakeVideoGen();
    final c = make(gen: gen, chat: (_, __) async => '这不是 JSON');
    addTearDown(c.dispose);

    await notifier(c).generateVideoDirect('c1', kOriginal);

    expect(gen.prompts, [kOriginal], reason: '扩写失败 → 直发（永不阻塞）');
    final msgs = await _msgs(storage);
    expect(msgs.any(_isCard), isFalse);
    expect(msgs.any((m) => m.content.contains('扩写中')), isFalse,
        reason: '占位必须删干净，否则历史里永远挂着转圈卡');
  });

  test('壳未配置：不出卡不扩写，直发起 job', () async {
    final gen = _FakeVideoGen();
    final c = make(gen: gen, settings: _settings(enabled: false));
    addTearDown(c.dispose);

    await notifier(c).generateVideoDirect('c1', kOriginal);

    expect(gen.prompts, [kOriginal]);
    expect((await _msgs(storage)).any(_isCard), isFalse);
  });

  test('重扩：卡面三通道刷新、confirmed 不动，不滚雪球（对 original 重扩）',
      () async {
    var script = [_videoJson(extra: '，第一稿氛围'), _videoJson(extra: '，第二稿氛围')];
    var call = 0;
    final gen = _FakeVideoGen();
    final c = make(
        gen: gen,
        chat: (_, __) async => script[
            call < script.length ? call++ : script.length - 1]);
    addTearDown(c.dispose);

    await notifier(c).generateVideoDirect('c1', kOriginal);
    final card = (await _msgs(storage)).firstWhere(_isCard);

    await notifier(c).regenerateVideoRewrite('c1', card.id);
    final refreshed =
        (await _msgs(storage)).firstWhere((m) => m.id == card.id);
    final meta = jsonDecode(refreshed.genMeta!) as Map<String, dynamic>;
    expect((meta['channels'] as Map)['scene'], contains('第二稿氛围'));
    expect(meta['confirmed'], false, reason: '重扩只刷卡面');
    expect(refreshed.content, contains('第二稿氛围'));
    expect((meta['channels'] as Map)['scene'], isNot(contains('第一稿氛围')),
        reason: '重扩对 original 重走链，不在旧稿上叠加');
  });

  test('单飞互斥：job 在飞时再发 → 只回「已有出片任务」提示', () async {
    final gen = _FakeVideoGen()..gate = Completer<void>();
    final c = make(gen: gen);
    addTearDown(c.dispose);

    await notifier(c).generateVideoDirect('c1', '第一支');
    final card = (await _msgs(storage)).firstWhere(_isCard);
    final running = notifier(c).confirmVideoGen('c1', card.id);
    for (var i = 0; i < 200 && gen.prompts.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    await notifier(c).generateVideoDirect('c1', '第二支');

    expect(gen.prompts.length, 1, reason: '第二单没排队进去');
    final msgs = await _msgs(storage);
    expect(msgs.any((m) => m.content.contains('已有出片任务')), isTrue);

    gen.gate!.complete();
    await running;
    expect(c.read(videoGenJobsProvider), isEmpty);
  });

  test('失败落库：错误文案带原提示词可重试；取消文案单独', () async {
    final gen = _FakeVideoGen(
        throwOnGenerate: VideoGenException(
            VideoGenErrorKind.server, '壳 500（测试注入）'));
    final c = make(gen: gen, chat: (_, __) async => null);
    addTearDown(c.dispose);

    await notifier(c).generateVideoDirect('c1', kOriginal);
    final msgs = await _msgs(storage);
    final err = msgs.firstWhere((m) => m.id.startsWith('vide_'));
    expect(err.content, contains('出片失败'));
    expect(err.content, contains(kOriginal));
    expect(c.read(videoGenJobsProvider), isEmpty);

    // 取消路径：壳抛 cancelled → 单独文案（不是失败）。独立会话 id，
    // 不与上半段「壳 500」错误消息同池串台。
    final gen2 = _FakeVideoGen(
        throwOnGenerate: VideoGenException(
            VideoGenErrorKind.cancelled, '用户取消'));
    final c2 = make(gen: gen2, chat: (_, __) async => null);
    addTearDown(c2.dispose);
    await notifier(c2).generateVideoDirect('c2', kOriginal);
    final cancelled =
        (await storage.getAllMessages('c2')).firstWhere((m) => m.id.startsWith('vide_'));
    expect(cancelled.content, contains('已取消'));
    notifier(c2).cancelVideoGen();
    expect((gen2 as _FakeVideoGen).cancels, 1, reason: '取消键掐在飞请求');
  });

  test('route=api：成功出片记一次本月 API 计数', () async {
    final gen = _FakeVideoGen();
    final c = make(gen: gen, settings: _settings(route: 'api'));
    addTearDown(c.dispose);

    await notifier(c).generateVideoDirect('c1', kOriginal);
    final card = (await _msgs(storage)).firstWhere(_isCard);
    await notifier(c).confirmVideoGen('c1', card.id);

    expect(c.read(settingsProvider).apiGenCounts['video'], 1);
  });

  group('groupMessages 出片确认卡分流', () {
    ChatMessage card(String id, {bool confirmed = false, String? dirty}) =>
        ChatMessage(
          id: id,
          conversationId: 'c1',
          role: MessageRole.assistant,
          content: '机械猫…，推轨',
          genMeta: dirty ??
              jsonEncode({
                'pendingVideoGen': true,
                'original': kOriginal,
                'channels': {
                  'scene': kOriginal,
                  'motion': '行走',
                  'camera': '推轨'
                },
                'confirmed': confirmed,
              }),
        );

    test('干净单卡回合 → VideoGenConfirmUnit', () {
      final units = groupMessages([
        ChatMessage(
            id: 'u1',
            conversationId: 'c1',
            role: MessageRole.user,
            content: kOriginal),
        card('p1'),
      ]);
      expect(units.length, 2);
      expect(units[0], isA<UserUnit>());
      expect(units[1], isA<VideoGenConfirmUnit>());
    });

    test('confirmed 后回归普通回答（TurnUnit）', () {
      final units = groupMessages([card('p1', confirmed: true)]);
      expect(units.single, isA<TurnUnit>());
    });

    test('脏 genMeta 不当卡；isPendingVideoGenCard 三卡互不误分流', () {
      expect(isPendingVideoGenCard(card('p1', dirty: '{坏 json')), isFalse);
      expect(
          isPendingVideoGenCard(ChatMessage(
              id: 'n',
              conversationId: 'c1',
              role: MessageRole.assistant,
              content: '普通回答')),
          isFalse);
      expect(
          isPendingVideoGenCard(ChatMessage(
              id: 'g',
              conversationId: 'c1',
              role: MessageRole.assistant,
              content: 'x',
              genMeta: jsonEncode({
                'pendingImageGen': true,
                'original': 'x',
                'rewritten': 'y',
                'confirmed': false,
              }))),
          isFalse);
      expect(
          isPendingVideoGenCard(ChatMessage(
              id: 'm',
              conversationId: 'c1',
              role: MessageRole.assistant,
              content: 'x',
              genMeta: jsonEncode({
                'pendingMusicGen': true,
                'original': 'x',
                'formatted': {'prompt': 'y'},
                'confirmed': false,
              }))),
          isFalse);
    });
  });
}
