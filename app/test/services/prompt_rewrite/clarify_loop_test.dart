// ClarifyLoop 提问框架单测（v2.1 §4，默认 auto 拍板件）：off 零差异、auto
// 只问缺口且 ≤2 问、always 基线两问封顶、已给参数豁免（时长给了就不问时长）、
// 词库合并去重、applyClarifyAnswers 各 id 落位（时长进 params、曲风并进
// caption、纯音乐落 [Instrumental]、未知 id 保守进主通道）。
import 'package:flutter_test/flutter_test.dart';

import 'package:wangcai/services/prompt_rewrite/clarify_loop.dart';
import 'package:wangcai/services/prompt_rewrite/rewrite_types.dart';

RewriteChannelRequest req(String modality, Map<String, String> ch,
        [Map<String, dynamic> params = const {}]) =>
    RewriteChannelRequest(modality: modality, channels: ch, params: params);

void main() {
  test('off = 零差异（任何输入都不问）', () {
    for (final m in ['music', 'image', 'video']) {
      final p = planClarification(m, req(m, const {'caption': ''}), ClarifyMode.off);
      expect(p.shouldAsk, isFalse, reason: m);
    }
    expect(clarifyModeOf('nonsense'), ClarifyMode.auto, reason: '默认 auto（拍板）');
    expect(clarifyModeOf('always'), ClarifyMode.always);
  });

  test('auto：输入足够肥 → 不问；太瘦 → 问缺口且 ≤2', () {
    final rich = planClarification(
        'music',
        req('music', {'caption': '温暖的英伦民谣，木吉他指弹加女声和声，副歌有弦乐铺底'},
            {'duration': 120}),
        ClarifyMode.auto);
    expect(rich.shouldAsk, isFalse, reason: '曲风信息量足 + 时长已给');

    final thin = planClarification('music', req('music', const {'caption': '歌'}),
        ClarifyMode.auto);
    expect(thin.questions.map((q) => q.id),
        containsAll(['music.duration', 'music.genre']));
    expect(thin.questions.length, lessThanOrEqualTo(kMaxClarifyQuestions));
  });

  test('auto：时长已给 → 时长问被豁免（哪怕 caption 薄）', () {
    final p = planClarification(
        'music', req('music', const {'caption': '歌'}, {'duration': 60}),
        ClarifyMode.auto);
    expect(p.questions.any((q) => q.id == 'music.duration'), isFalse);
    expect(p.questions.any((q) => q.id == 'music.genre'), isTrue);
  });

  test('always：基线问题冒出但 ≤2 封顶；chips 来自词库', () {
    final p = planClarification(
        'video',
        req('video', {
          'scene': '赛博朋克雨夜街巷霓虹灯牌倒影里机械猫缓步前行' // 足够肥，auto 会沉默
        }, {'duration': 5}),
        ClarifyMode.always);
    expect(p.shouldAsk, isTrue);
    expect(p.questions.length, kMaxClarifyQuestions);
    final cam = p.questions.where((q) => q.id == 'video.camera').single;
    expect(cam.chips, contains('环绕'));
    final autoQuiet = planClarification(
        'video',
        req('video', {
          'scene': '赛博朋克雨夜街巷霓虹灯牌倒影里机械猫缓步前行'
        }, {'duration': 5}),
        ClarifyMode.auto);
    expect(autoQuiet.shouldAsk, isFalse, reason: '肥输入 auto 沉默对照');
  });

  test('vocabAdditions：沉淀词并入 chips（去重不重复）', () {
    final p = planClarification('image', req('image', const {'description': '猫'}),
        ClarifyMode.auto,
        vocabAdditions: const {
          'image.style': ['水墨', '写实摄影'] // 后者已在出厂库
        });
    final style = p.questions.firstWhere((q) => q.id == 'image.style');
    expect(style.chips, contains('水墨'));
    expect(style.chips.where((c) => c == '写实摄影').length, 1);
  });

  group('applyClarifyAnswers 落位', () {
    test('时长进 params（int），曲风并进 caption（顿号分隔）', () {
      final base = req('music', const {'caption': '民谣'});
      final out = applyClarifyAnswers(base, {
        'music.duration': '120',
        'music.genre': '国风',
      });
      expect(out.params['duration'], 120);
      expect(out.channels['caption'], '民谣，国风');
    });
    test('纯音乐 → lyrics [Instrumental] + language instrumental', () {
      final out = applyClarifyAnswers(req('music', const {'caption': '曲'}),
          {'music.language': '纯音乐'});
      expect(out.channels['lyrics'], '[Instrumental]');
      expect(out.params['language'], 'instrumental');
    });
    test('video.motion/camera 落各自通道；image.style 并进 description', () {
      final v = applyClarifyAnswers(req('video', const {'scene': '天台晚霞'}),
          {'video.motion': '人物迎风而立', 'video.camera': '环绕'});
      expect(v.channels['scene'], '天台晚霞，人物迎风而立');
      expect(v.channels['camera'], '环绕');
      final i = applyClarifyAnswers(req('image', const {'description': '柴犬'}),
          {'image.style': '赛博朋克'});
      expect(i.channels['description'], '柴犬，赛博朋克');
    });
    test('未知 id 保守进模态主通道（答案永不丢）', () {
      final out = applyClarifyAnswers(req('video', const {'scene': '街巷'}),
          {'mystery.id': '航拍视角'});
      expect(out.channels['scene'], '街巷，航拍视角');
    });
    test('空答案零改动', () {
      final base = req('music', const {'caption': '曲'});
      expect(applyClarifyAnswers(base, {'music.genre': '   '}).channels['caption'],
          '曲');
    });
  });
}
