// 生曲确认卡状态机单测（docs/music-gen-integration-plan.md §5.2，2026-11-16；
// 锚定 chat_provider.generateMusicDirect / confirmMusicGen /
// regenerateMusicFormat 与 groupMessages 的 MusicGenConfirmUnit 分流，
// chat_image_gen_pending_test 同款容器口径）。
//
// ①扩写开+服务配置 → 只出确认卡不起 job；②确认（未改稿）→ formatted=true
// 直用扩写稿（use_format 关防二次改写）；③编辑歌词 → formatted=false 交
// 服务端现场增强；④用原话 → 原话直发；⑤扩写关/扩写失败 → 直发（永不
// 阻塞）；⑥重扩只刷新卡面；⑦单飞互斥；⑧结果消息带 audioPath +
// genMeta.kind=='music'；⑨MusicGenConfirmUnit 分流 + 脏 genMeta 不当卡。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:wangcai/models/chat_message.dart';
import 'package:wangcai/platform/inference_backend.dart';
// storageServiceProvider 两文件同名可见，统一从 shared_providers 取。
import 'package:wangcai/providers/chat_provider.dart'
    hide storageServiceProvider;
import 'package:wangcai/providers/music_gen_provider.dart';
import 'package:wangcai/providers/project_provider.dart';
import 'package:wangcai/providers/settings_provider.dart';
import 'package:wangcai/providers/shared_providers.dart';
import 'package:wangcai/services/music_gen_service.dart';
import 'package:wangcai/services/settings_service.dart';
import 'package:wangcai/services/storage_service.dart';
import 'package:wangcai/widgets/agent_workflow.dart';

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
      throw UnimplementedError('生曲状态机不触引擎');
}

/// 假生曲服务：不起 HTTP。format 按剧本回放（或失败）；generate 记录参数。
class _FakeMusicGen extends MusicGenService {
  _FakeMusicGen({this.formatResults});
  final List<MusicGenFormat>? formatResults;
  String formatCalls = '0';
  final String paths = 'C:/fake/song.mp3';

  final prompts = <String>[];
  final lyricsPassed = <String?>[];
  final durationsPassed = <int?>[];
  final formattedPassed = <bool>[];
  Completer<void>? gate;

  @override
  Future<MusicGenFormat> format(
      {required MusicGenConfig config,
      required String prompt,
      String? lyrics,
      int? durationSec,
      String? language}) async {
    formatCalls = '${int.parse(formatCalls) + 1}';
    final r = formatResults;
    if (r == null) {
      // 缺省成功稿（与 make() 默认一致）：null = 正常扩写。
      return MusicGenFormat(
          prompt: '欢快的儿童生日歌，木吉他+口琴',
          lyrics: '[Verse]\n旺财旺财',
          duration: 180);
    }
    if (r.isEmpty) {
      return MusicGenFormat(prompt: '', lyrics: '', failed: true, original: prompt);
    }
    final i = int.parse(formatCalls) - 1;
    return r[i < r.length ? i : r.length - 1];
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
    prompts.add(prompt);
    lyricsPassed.add(lyrics);
    durationsPassed.add(durationSec);
    formattedPassed.add(formatted);
    if (gate != null) await gate!.future;
    return MusicGenResult(
        path: paths,
        seed: 777,
        duration: durationSec ?? 120,
        metas: const {'bpm': 120},
        ms: 10,
        prompt: prompt,
        lyrics: lyrics ?? '',
        model: 'acestep-v15-turbo');
  }
}

InferenceSettings _settings({bool format = true}) => InferenceSettings(
      musicGenEnabled: true,
      musicGenBaseUrl: 'http://127.0.0.1:8900',
      musicGenFormatEnabled: format,
      musicGenDefaultDuration: 180,
    );

Future<List<ChatMessage>> _msgs(StorageService s) => s.getAllMessages('c1');

bool _isCard(ChatMessage m) {
  if (m.genMeta == null) return false;
  try {
    final j = jsonDecode(m.genMeta!);
    return j is Map && j['pendingMusicGen'] == true;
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
    tmp = Directory.systemTemp.createTempSync('wc_muspending_');
    StorageService.dbPathOverrideForTest = '${tmp.path}/test.db';
    storage = StorageService();
  });

  tearDown(() async {
    MusicGenService.instanceOverrideForTest = null;
    StorageService.dbPathOverrideForTest = null;
    await StorageService.closeForTest();
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  ProviderContainer make({MusicGenService? gen, InferenceSettings? settings}) {
    MusicGenService.instanceOverrideForTest =
        gen ?? _FakeMusicGen(formatResults: [
          MusicGenFormat(
            prompt: '欢快的儿童生日歌，木吉他+口琴',
            lyrics: '[Verse]\n旺财旺财',
            duration: 180,
            bpm: 120,
          ),
        ]);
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

  test('扩写开+服务配置：只落 user + 确认卡，不起 job', () async {
    final gen = _FakeMusicGen(formatResults: [
      MusicGenFormat(
          prompt: '欢快的儿童生日歌，木吉他+口琴',
          lyrics: '[Verse]\n旺财旺财',
          duration: 180)
    ]);
    final c = make(gen: gen);
    addTearDown(c.dispose);

    await notifier(c).generateMusicDirect('c1', '/曲 给旺财写首生日歌');

    expect(gen.prompts, isEmpty, reason: '确认前绝不起 job');
    expect(c.read(musicGenJobsProvider), isEmpty);
    final msgs = await _msgs(storage);
    expect(msgs.map((m) => m.role).toList(),
        [MessageRole.user, MessageRole.assistant]);
    expect(msgs[0].content, '给旺财写首生日歌', reason: '「/曲 」前缀已剥');
    expect(_isCard(msgs[1]), isTrue);
    final meta = jsonDecode(msgs[1].genMeta!) as Map<String, dynamic>;
    expect(meta['pendingMusicGen'], true);
    expect(meta['confirmed'], false);
    expect(meta['original'], '给旺财写首生日歌');
    final formatted = meta['formatted'] as Map<String, dynamic>;
    expect(formatted['prompt'], '欢快的儿童生日歌，木吉他+口琴');
    expect(formatted['lyrics'], '[Verse]\n旺财旺财');
    expect(formatted['duration'], 180);
    expect(msgs[1].content, '欢快的儿童生日歌，木吉他+口琴');
  });

  test('确认未改稿：同 id 置 confirmed，formatted=true（防二次改写）', () async {
    final gen = _FakeMusicGen();
    final c = make(gen: gen);
    addTearDown(c.dispose);

    await notifier(c).generateMusicDirect('c1', '给旺财写首生日歌');
    final card = (await _msgs(storage)).firstWhere(_isCard);

    await notifier(c).confirmMusicGen('c1', card.id);

    expect(gen.prompts, ['欢快的儿童生日歌，木吉他+口琴']);
    expect(gen.lyricsPassed.single, '[Verse]\n旺财旺财');
    expect(gen.durationsPassed.single, 180);
    expect(gen.formattedPassed.single, isTrue,
        reason: '未改动 → 已格式化稿直用，关 use_format');
    final msgs = await _msgs(storage);
    final confirmed = msgs.firstWhere((m) => m.id == card.id);
    expect(
        (jsonDecode(confirmed.genMeta!) as Map)['confirmed'], true);
    final result = msgs.firstWhere((m) => m.id.startsWith('musa_'));
    expect(result.audioPath, 'C:/fake/song.mp3');
    final rmeta = jsonDecode(result.genMeta!) as Map<String, dynamic>;
    expect(rmeta['kind'], 'music');
    expect(rmeta['seed'], 777);
    expect(c.read(musicGenJobsProvider), isEmpty, reason: '完成后 job 清位');
  });

  test('编辑歌词：formatted=false 交服务端现场增强', () async {
    final gen = _FakeMusicGen();
    final c = make(gen: gen);
    addTearDown(c.dispose);

    await notifier(c).generateMusicDirect('c1', '写首生日歌');
    final card = (await _msgs(storage)).firstWhere(_isCard);

    await notifier(c).confirmMusicGen('c1', card.id,
        editedLyrics: '[Verse]\n用户改的词');

    expect(gen.prompts, ['欢快的儿童生日歌，木吉他+口琴']);
    expect(gen.lyricsPassed.single, '[Verse]\n用户改的词');
    expect(gen.formattedPassed.single, isFalse,
        reason: '改过词 → use_format=true 让服务端按新词重增强');
  });

  test('用原话：原话直发', () async {
    final gen = _FakeMusicGen();
    final c = make(gen: gen);
    addTearDown(c.dispose);

    await notifier(c).generateMusicDirect('c1', '给旺财写首生日歌');
    final card = (await _msgs(storage)).firstWhere(_isCard);
    await notifier(c).confirmMusicGen('c1', card.id, useOriginal: true);

    expect(gen.prompts, ['给旺财写首生日歌']);
    expect(gen.formattedPassed.single, isFalse);
  });

  test('扩写关 = 直发（不出卡）', () async {
    final gen = _FakeMusicGen();
    final c = make(gen: gen, settings: _settings(format: false));
    addTearDown(c.dispose);

    await notifier(c).generateMusicDirect('c1', '写首歌');

    expect(gen.prompts, ['写首歌']);
    expect((await _msgs(storage)).any(_isCard), isFalse);
  });

  test('扩写失败（failed）= 直发（降级纪律，永不阻塞）', () async {
    final gen = _FakeMusicGen(formatResults: []); // 空 → failed:true
    final c = make(gen: gen);
    addTearDown(c.dispose);

    await notifier(c).generateMusicDirect('c1', '写首歌');

    expect(gen.prompts, ['写首歌'], reason: 'format 失败 → 直发原话');
    expect((await _msgs(storage)).any(_isCard), isFalse);
  });

  test('重扩：卡面刷新不落 confirmed，确认走新稿', () async {
    final gen = _FakeMusicGen(formatResults: [
      const MusicGenFormat(
          prompt: '第一稿风格', lyrics: '词1', duration: 180),
      const MusicGenFormat(
          prompt: '第二稿风格', lyrics: '词2', duration: 120),
    ]);
    final c = make(gen: gen);
    addTearDown(c.dispose);

    await notifier(c).generateMusicDirect('c1', '写首歌');
    final card = (await _msgs(storage)).firstWhere(_isCard);

    await notifier(c).regenerateMusicFormat('c1', card.id);
    var msgs = await _msgs(storage);
    final refreshed = msgs.firstWhere((m) => m.id == card.id);
    expect(
        ((jsonDecode(refreshed.genMeta!) as Map)['formatted']
            as Map)['prompt'],
        '第二稿风格');
    expect((jsonDecode(refreshed.genMeta!) as Map)['confirmed'], false,
        reason: '重扩只刷新卡面');
    expect(refreshed.content, '第二稿风格');

    // 重扩后确认（卡传现值）→ formatted=false（稿已被卡透传为现值，
    // 与重扩稿一致但走通用路径——行为正确性以 generate 参数为准）。
    await notifier(c).confirmMusicGen('c1', card.id,
        editedPrompt: '第二稿风格', editedLyrics: '词2', durationSec: 120);
    expect(gen.prompts.single, '第二稿风格');
    expect(gen.lyricsPassed.single, '词2');
    expect(gen.durationsPassed.single, 120);
  });

  test('单飞互斥：job 在飞时再发 → 只回「已有任务」提示', () async {
    final gen = _FakeMusicGen()..gate = Completer<void>();
    final c = make(gen: gen);
    addTearDown(c.dispose);

    // 扩写开 → 先出确认卡，confirm 起 job（gate 挂住 generate 制造在飞态；
    // confirm 不 await——await 会死锁在 gate 上，chat_image_gen_pending 同款）。
    await notifier(c).generateMusicDirect('c1', '第一首');
    final card = (await _msgs(storage)).firstWhere(_isCard);
    final running = notifier(c).confirmMusicGen('c1', card.id);
    for (var i = 0; i < 200 && gen.prompts.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    await notifier(c).generateMusicDirect('c1', '第二首');

    expect(gen.prompts, ['欢快的儿童生日歌，木吉他+口琴'],
        reason: '第二单没排队进去（busy 检查先于扩写）');
    final msgs = await _msgs(storage);
    expect(msgs.any((m) => m.content.contains('已有生曲任务')), isTrue,
        reason: 'busy 提示已落库');

    gen.gate!.complete();
    await running;
    expect(c.read(musicGenJobsProvider), isEmpty);
  });

  test('失败落库：错误文案带原描述可重试', () async {
    final gen = _FailingMusicGen();
    final c = make(gen: gen);
    addTearDown(c.dispose);

    await notifier(c).generateMusicDirect('c1', '写首歌');
    final msgs = await _msgs(storage);
    final err = msgs.firstWhere((m) => m.id.startsWith('muse_'));
    expect(err.content, contains('生曲失败'));
    expect(err.content, contains('写首歌'));
    expect(c.read(musicGenJobsProvider), isEmpty);
  });

  group('groupMessages 确认卡分流', () {
    ChatMessage card(String id, {bool confirmed = false, String? dirty}) =>
        ChatMessage(
          id: id,
          conversationId: 'c1',
          role: MessageRole.assistant,
          content: '欢快的儿童生日歌',
          genMeta: dirty ??
              jsonEncode({
                'pendingMusicGen': true,
                'original': '给旺财写首生日歌',
                'formatted': {'prompt': '欢快的儿童生日歌', 'lyrics': '词'},
                'confirmed': confirmed,
              }),
        );

    test('干净单卡回合 → MusicGenConfirmUnit', () {
      final units = groupMessages([
        ChatMessage(
            id: 'u1',
            conversationId: 'c1',
            role: MessageRole.user,
            content: '给旺财写首生日歌'),
        card('p1'),
      ]);
      expect(units.length, 2);
      expect(units[0], isA<UserUnit>());
      expect(units[1], isA<MusicGenConfirmUnit>());
    });

    test('confirmed 后回归普通回答（TurnUnit）', () {
      final units = groupMessages([card('p1', confirmed: true)]);
      expect(units.single, isA<TurnUnit>());
    });

    test('脏 genMeta 不当卡；isPendingMusicGenCard 校验', () {
      expect(isPendingMusicGenCard(card('p1', dirty: '{坏 json')), isFalse);
      expect(isPendingMusicGenCard(ChatMessage(
          id: 'n',
          conversationId: 'c1',
          role: MessageRole.assistant,
          content: '普通回答')), isFalse);
      // 生图卡 ≠ 生曲卡（互不误分流）。
      expect(isPendingMusicGenCard(ChatMessage(
          id: 'g',
          conversationId: 'c1',
          role: MessageRole.assistant,
          content: 'x',
          genMeta: jsonEncode({
            'pendingImageGen': true,
            'original': 'x',
            'rewritten': 'y',
            'confirmed': false,
          }))), isFalse);
    });
  });
}

/// generate 必抛（MusicGenException）的假件（失败文案路径）。
class _FailingMusicGen extends MusicGenService {
  @override
  Future<MusicGenFormat> format(
      {required MusicGenConfig config,
      required String prompt,
      String? lyrics,
      int? durationSec,
      String? language}) async {
    return MusicGenFormat(
        prompt: '', lyrics: '', failed: true, original: prompt);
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
    throw MusicGenException(
        MusicGenErrorKind.unreachable, '服务不可达（测试注入）');
  }
}
