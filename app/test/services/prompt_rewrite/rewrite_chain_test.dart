// 四源扩写链单测（prompt-expansion-plan v2.1 §3.1/§3.3）：链序、钉选「只
// 提示不降级」、auto 顺链降级、passthrough 永不抛、通道机检（歌词逐字保真/
// 描述含原话/密度否决只判 LLM 不判 serverNative）、_finish preserve 只盖
// preserve 通道（2026-11-17 双实锤回归锚）。PromptRewriter 直连 deps 假身，
// 零 HTTP 零 settings。
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:wangcai/models/api_model.dart';
import 'package:wangcai/services/music_gen_service.dart'
    show MusicGenFormat, MusicGenConfig;
import 'package:wangcai/services/prompt_rewrite/channel_templates.dart';
import 'package:wangcai/services/prompt_rewrite/prompt_rewriter.dart';
import 'package:wangcai/services/prompt_rewrite/rewrite_types.dart';

const te = ApiModelConfig(
    id: 'te', name: 'TE', baseUrl: 'http://127.0.0.1:8899/v1', apiKey: '', model: 'qwen3vl-chat');
const apiM = ApiModelConfig(
    id: 'api1', name: 'API', baseUrl: 'https://gw/v1', apiKey: 'k', model: 'm');
const musicCfg = MusicGenConfig(
    enabled: true, baseUrl: 'http://127.0.0.1:8900', model: '', defaultDuration: 120);

RewriteChannelRequest musicReq(
        {String caption = '写首温暖的民谣', String? lyrics, int? duration}) =>
    RewriteChannelRequest(
      modality: 'music',
      channels: {'caption': caption, if (lyrics != null) 'lyrics': lyrics},
      params: {if (duration != null) 'duration': duration},
    );

RewriteChannelRequest imageReq(String desc) =>
    RewriteChannelRequest(modality: 'image', channels: {'description': desc});

RewriteChannelRequest videoReq(String scene) =>
    RewriteChannelRequest(
        modality: 'video',
        channels: {'scene': scene},
        params: {'i2v': false, 'duration': 5});

String musicJson({String? caption, String? lyrics, int? duration}) =>
    jsonEncode({
      'caption': caption ?? '温暖民谣，木吉他指弹与轻柔和声，晨光般的氛围',
      'lyrics': lyrics ??
          List.generate(20, (i) => '歌词行$i').join('\n'), // 20 行 ×5s ≥ 120×0.6
      'meta': {
        'bpm': 92,
        'key': 'C major',
        'time_signature': '4/4',
        'duration': duration ?? 120,
        'language': 'zh',
      },
    });

void main() {
  group('chainFor / sourceAvailable', () {
    test('音乐 auto：serverNative 领头；图像/视频无 serverNative', () {
      expect(PromptRewriter.chainFor('music', RewriteSourceKind.auto).first,
          RewriteSourceKind.serverNative);
      expect(
          PromptRewriter.chainFor('image', RewriteSourceKind.auto),
          isNot(contains(RewriteSourceKind.serverNative)));
      expect(
          PromptRewriter.chainFor('video', RewriteSourceKind.auto),
          [
            RewriteSourceKind.loadedLlm,
            RewriteSourceKind.localNpu,
            RewriteSourceKind.api
          ]);
    });
    test('钉选 = 单源链', () {
      expect(
          PromptRewriter.chainFor('music', RewriteSourceKind.api),
          [RewriteSourceKind.api]);
    });
    test('可用性判据（§3.1 隐藏/置灰同口径）', () {
      const p = RewritePolicy(); // 全不可用
      expect(PromptRewriter.sourceAvailable(RewriteSourceKind.serverNative, p),
          isFalse);
      expect(PromptRewriter.sourceAvailable(RewriteSourceKind.loadedLlm, p),
          isFalse);
      expect(PromptRewriter.sourceAvailable(RewriteSourceKind.localNpu, p),
          isFalse);
      expect(PromptRewriter.sourceAvailable(RewriteSourceKind.api, p), isFalse);
      const p2 = RewritePolicy(
          teChatModel: te,
          localNpuCapable: true,
          localEngineReady: true,
          apiModel: apiM,
          serverNativeReady: true,
          musicConfig: musicCfg);
      for (final k in RewriteSourceKind.values) {
        expect(PromptRewriter.sourceAvailable(k, p2), isTrue, reason: k.name);
      }
    });
  });

  group('钉选纪律：不可用只提示不自动降级', () {
    test('钉选 localNpu 不可用 → 直通稿带原因，不顺链', () async {
      final rw = PromptRewriter(
          deps: RewriteDeps(
              openAiChat: (_, __) async =>
                  musicJson())); // loadedLlm 明明可用
      final out = await rw.rewrite(
          req: musicReq(),
          policy: const RewritePolicy(pinned: RewriteSourceKind.localNpu));
      expect(out.failed, isTrue);
      expect(out.failReason, contains('不可用'));
      expect(out.channels['caption'], '写首温暖的民谣', reason: '原文直通');
    });
    test('钉选源可用但产出烂 → 直通（也不换源）', () async {
      final rw = PromptRewriter(
          deps: RewriteDeps(openAiChat: (_, __) async => '垃圾输出'));
      final out = await rw.rewrite(
          req: imageReq('一只柴犬'),
          policy: const RewritePolicy(
              pinned: RewriteSourceKind.loadedLlm, teChatModel: te));
      expect(out.failed, isTrue);
      expect(out.channels['description'], '一只柴犬');
    });
  });

  group('auto 顺链降级', () {
    test('serverNative 失败 → loadedLlm 接住（source 标记正确）', () async {
      final rw = PromptRewriter(
          deps: RewriteDeps(
            musicFormat: (_, __, ___, ____) async => null,
            openAiChat: (_, __) async => musicJson(),
          ));
      final out = await rw.rewrite(
          req: musicReq(),
          policy: const RewritePolicy(
              serverNativeReady: true, musicConfig: musicCfg, teChatModel: te));
      expect(out.failed, isFalse);
      expect(out.source, 'loadedLlm');
      expect(out.native, isFalse);
    });
    test('全链不可用 → 「无可用扩写源」直通（attempted=0，永不抛）', () async {
      final rw = PromptRewriter(deps: const RewriteDeps());
      final out = await rw.rewrite(
          req: videoReq('黄昏天台'), policy: const RewritePolicy());
      expect(out.failed, isTrue);
      expect(out.failReason, contains('无可用'));
      expect(out.channels['scene'], '黄昏天台');
    });
    test('openAi 产出坏 → 本地引擎在载时 loadedLlm 源内兜底（同源自检）', () async {
      final good = jsonEncode({
        'scene': '黄昏天台晚霞铺满天际', // contains 原话「黄昏天台」
        'motion': '人物逆风而立，发丝扬起',
        'camera': '缓慢环绕',
      });
      final rw = PromptRewriter(
          deps: RewriteDeps(
            openAiChat: (_, __) async => 'not json',
            localComplete: (_) async => good,
          ));
      final out = await rw.rewrite(
          req: videoReq('黄昏天台'),
          policy: const RewritePolicy(
              teChatModel: te, localNpuCapable: true, localEngineReady: true));
      expect(out.failed, isFalse);
      expect(out.source, 'loadedLlm',
          reason: '本地引擎在载的补全归属 loadedLlm 源（模型已加载语义）');
      expect(out.channels['camera'], '缓慢环绕');
    });
  });

  group('serverNative 语义（2026-11-17 双实锤回归锚）', () {
    test('caption 用 LM 扩写稿（不回填用户原稿）', () async {
      final rw = PromptRewriter(
          deps: RewriteDeps(
              musicFormat: (_, __, ___, ____) async => MusicGenFormat(
                  prompt: '蓝图：指弹木吉他民谣，晨光氛围',
                  lyrics: '[Verse]\n用户没给词',
                  duration: 104,
                  bpm: 128)));
      final out = await rw.rewrite(
          req: musicReq(duration: 104),
          policy: const RewritePolicy(
              serverNativeReady: true, musicConfig: musicCfg));
      expect(out.failed, isFalse, reason: 'serverNative 必须成功收口');
      expect(out.source, 'serverNative');
      expect(out.native, isTrue);
      expect(out.channels['caption'], isNot('写首温暖的民谣'),
          reason: '扩写通道回填用户原稿 = 白扩（曾经的实锤 bug）');
      expect(out.channels['caption'], contains('指弹木吉他民谣'));
    });
    test('密度否决不判 serverNative（12 行/104s 生产口径直通）', () async {
      final rw = PromptRewriter(
          deps: RewriteDeps(
              musicFormat: (_, __, ___, ____) async => MusicGenFormat(
                  prompt: '蓝图 caption',
                  lyrics: List.generate(12, (i) => '行$i').join('\n'),
                  duration: 104)));
      final out = await rw.rewrite(
          req: musicReq(duration: 104),
          policy: const RewritePolicy(
              serverNativeReady: true, musicConfig: musicCfg));
      expect(out.failed, isFalse, reason: '60s<104×0.6 只该否决 LLM 不该否决原生 LM');
    });
    test('用户给过歌词 → 逐字用户稿（LM 篡改无效）', () async {
      final rw = PromptRewriter(
          deps: RewriteDeps(
              musicFormat: (_, __, ___, ____) async => MusicGenFormat(
                  prompt: '扩写曲风',
                  lyrics: 'LM 乱改的词',
                  duration: 60)));
      final out = await rw.rewrite(
          req: musicReq(lyrics: '我的歌词第一行\n我的歌词第二行'),
          policy: const RewritePolicy(
              serverNativeReady: true, musicConfig: musicCfg));
      expect(out.channels['lyrics'], '我的歌词第一行\n我的歌词第二行');
    });
  });

  group('LLM 源机检（channel 模板）', () {
    test('音乐代写歌词密度不足 → 判废顺链（LLM 档该否决）', () async {
      final rw = PromptRewriter(
          deps: RewriteDeps(
              openAiChat: (_, __) async => musicJson(
                  lyrics: '只有两行\n不够撑满', duration: 120)));
      final out = await rw.rewrite(
          req: musicReq(duration: 120),
          policy: const RewritePolicy(teChatModel: te));
      expect(out.failed, isTrue);
    });
    test('歌词 preserve：_finish 只盖 preserve 通道——caption 保留 LLM 扩写',
        () async {
      final rw = PromptRewriter(
          deps: RewriteDeps(
              openAiChat: (_, __) async => musicJson(
                  caption: '被模型扩写过的曲风稿', lyrics: 'LM 想改用户词')));
      final out = await rw.rewrite(
          req: musicReq(lyrics: '用户的原词'),
          policy: const RewritePolicy(teChatModel: te));
      expect(out.failed, isFalse);
      expect(out.channels['lyrics'], '用户的原词', reason: 'preserve 逐字盖回');
      expect(out.channels['caption'], '被模型扩写过的曲风稿',
          reason: '扩写通道绝不能被用户原稿覆盖（2026-11-17 实锤回归锚）');
    });
    test('图像 description 丢原话 → 判废；含原话 → 收', () async {
      final drop = PromptRewriter(
          deps: RewriteDeps(
              openAiChat: (_, __) async =>
                  jsonEncode({'description': '完全不同的一句话', 'negative': '低质'})));
      final bad = await drop.rewrite(
          req: imageReq('戴帽子的柴犬'),
          policy: const RewritePolicy(teChatModel: te));
      expect(bad.failed, isTrue, reason: 'description 不含用户原文必须判废');

      final keep = PromptRewriter(
          deps: RewriteDeps(
              openAiChat: (_, __) async => jsonEncode({
                    'description': '戴帽子的柴犬坐在午后阳光里，毛发细节清晰',
                    'negative': '低质，畸形',
                  })));
      final good = await keep.rewrite(
          req: imageReq('戴帽子的柴犬'),
          policy: const RewritePolicy(teChatModel: te));
      expect(good.failed, isFalse);
      expect(good.channels['description'], contains('戴帽子的柴犬'));
    });
    test('api 源：无 apiModel 档直接跳过；有档走 openAiChat', () async {
      final rw = PromptRewriter(
          deps: RewriteDeps(openAiChat: (_, __) async => musicJson()));
      final noCfg = await rw.rewrite(
          req: musicReq(),
          policy: const RewritePolicy(pinned: RewriteSourceKind.api));
      expect(noCfg.failed, isTrue, reason: 'api 无档 = 不可用直通');
      final yes = await rw.rewrite(
          req: musicReq(),
          policy: const RewritePolicy(
              pinned: RewriteSourceKind.api, apiModel: apiM));
      expect(yes.failed, isFalse);
      expect(yes.source, 'api');
    });
  });

  group('通道模板工具', () {
    test('extractJsonObject：围栏/前后杂质都能抠出对象', () {
      expect(extractJsonObject('```json\n{"a":1}\n```')?['a'], 1);
      expect(extractJsonObject('废话 {"a":{"b":2}} 尾话')?['a'], {'b': 2});
      expect(extractJsonObject('没有大括号'), isNull);
    });
    test('lyricsDensityOk 口径（行数×5 ≥ 时长×0.6，结构标记不计行）', () {
      expect(lyricsDensityOk(List.generate(15, (i) => '行$i').join('\n'), 120),
          isTrue);
      expect(lyricsDensityOk('两行\n歌词', 120), isFalse);
      expect(lyricsDensityOk('[Instrumental]', 120), isTrue,
          reason: '器乐标记 = 有意不唱，不算稀');
      expect(lyricsDensityOk('一行', null), isTrue, reason: '无时长目标不判');
    });
  });
}
