// 模型候选注册表 + RouteDecider 单测（v2.1 §3.2/§6，「模型不写死」拍板件）：
// 出厂模板每「模态×来源」= 1 默认 + 2 备选（rank 0..2）、apiOnly 档恒走
// API、序列化往返与脏数据容错、候选排序/默认名回落；路由决策表全分支。
import 'package:flutter_test/flutter_test.dart';

import 'package:wangcai/models/model_registry.dart';
import 'package:wangcai/services/gen_config_loader.dart' show routeForModality;
import 'package:wangcai/services/gen_router.dart';
import 'package:wangcai/services/settings_service.dart';

void main() {
  group('出厂模板（不写死纪律的形态锚：候选只是模板可增删）', () {
    for (final modality in ['music', 'image', 'video']) {
      for (final source in ['localShell', 'api']) {
        test('$modality×$source：≥1 默认 + 备选，rank 从 0 连排', () {
          final c =
              registryCandidates(kDefaultModelRegistry, modality, source);
          expect(c.length, greaterThanOrEqualTo(2));
          expect(c.first.rank, 0, reason: 'rank 0 默认在首位');
          for (var i = 0; i < c.length; i++) {
            expect(c[i].rank, i, reason: 'rank 连排不乱序');
          }
        });
      }
    }
    test('api 档带计费提示；apiOnly 档声明（1080p 能力补充）', () {
      final veo = kDefaultModelRegistry.firstWhere(
          (e) => e.modality == 'video' && e.modelId == 'api:veo-fast');
      expect(veo.apiOnly, isTrue);
      expect(veo.costHint, isNotEmpty);
      expect(veo.isApi, isTrue);
    });
    test('默认本地名：rank0 优先，空表回落服务端缺省 \'\'', () {
      expect(registryDefaultModel(kDefaultModelRegistry, 'video'),
          'ltx-video-2b');
      expect(registryDefaultModel(const [], 'video'), '');
    });
    test('toJson/fromJson 往返 + 脏数据容错', () {
      const e = GenerationModelEntry(
          modality: 'video',
          source: 'api',
          modelId: 'api:x',
          label: 'X',
          caps: {'apiOnly': true},
          rank: 1,
          costHint: '按秒计费');
      final back = GenerationModelEntry.fromJson(e.toJson())!;
      expect(back.modelId, 'api:x');
      expect(back.isApi, isTrue);
      expect(back.apiOnly, isTrue);
      expect(back.rank, 1);
      expect(GenerationModelEntry.fromJson({'modality': 'hologram', 'modelId': 'a'}),
          isNull, reason: '未知模态丢条目');
      expect(GenerationModelEntry.fromJson({'modality': 'image', 'modelId': ''}),
          isNull, reason: '无 modelId 丢条目');
      final noLabel = GenerationModelEntry.fromJson(
          {'modality': 'image', 'modelId': 'm1'})!;
      expect(noLabel.label, 'm1', reason: '缺 label 用 modelId 兜底');
    });
  });

  group('RouteDecider 决策表（§6 拍板：错峰泄压为主）', () {
    test('apiOnly 恒走 API（本地做不了的档位）', () {
      final o = decideRoute(
          route: 'auto',
          localConfigured: true,
          apiConfigured: true,
          apiOnly: true);
      expect(o.isApi, isTrue);
      expect(o.reason, contains('apiOnly'));
    });
    test('钉选 api：网关未配 → 如实回落本地壳（含原因留痕）', () {
      final o = decideRoute(
          route: 'api', localConfigured: true, apiConfigured: false);
      expect(o.route, GenRoute.localShell);
      expect(o.reason, contains('回落'));
    });
    test('api: 前缀模型 = 钉 api（与 route 值无关）', () {
      final o = decideRoute(
          route: 'auto',
          localConfigured: true,
          apiConfigured: true,
          modelIsApi: true);
      expect(o.isApi, isTrue);
    });
    test('钉 localShell 无条件本地', () {
      final o = decideRoute(
          route: 'localShell', localConfigured: false, apiConfigured: true);
      expect(o.route, GenRoute.localShell);
    });
    test('auto：本地就绪走本地；本地没配才落 API（错峰泄压）', () {
      expect(
          decideRoute(
                  route: 'auto', localConfigured: true, apiConfigured: true)
              .route,
          GenRoute.localShell);
      final toApi = decideRoute(
          route: 'auto', localConfigured: false, apiConfigured: true);
      expect(toApi.isApi, isTrue);
      expect(toApi.reason, contains('错峰'));
      expect(
          decideRoute(
                  route: 'auto', localConfigured: false, apiConfigured: false)
              .route,
          GenRoute.localShell,
          reason: '两侧皆空按本地走（isConfigured 门禁兜底）');
    });
  });

  group('routeForModality：settings → 决策表接线', () {
    InferenceSettings video({String route = 'auto', String local = 'http://x', String api = ''}) =>
        InferenceSettings(
          workshopVideoEnabled: true,
          workshopVideoBaseUrl: local,
          workshopVideoApiBaseUrl: api,
          workshopVideoModel: 'ltx-video-2b',
          videoGenRoute: route,
        );
    test('三模态各读各的 route/地址字段', () {
      expect(routeForModality(video(route: 'api', api: 'http://gw'), 'video').isApi,
          isTrue);
      expect(routeForModality(video(), 'video').route, GenRoute.localShell);
      expect(
          routeForModality(
                  const InferenceSettings(
                      musicGenEnabled: true,
                      musicGenBaseUrl: '',
                      musicGenApiBaseUrl: 'http://gw',
                      musicGenRoute: 'auto'),
                  'music')
              .isApi,
          isTrue,
          reason: '本地空 + 网关有 → auto 落 API');
      expect(
          routeForModality(
                  const InferenceSettings(
                      imageGenEnabled: false,
                      imageGenBaseUrl: 'http://x',
                      imageGenRoute: 'auto'),
                  'image')
              .route,
          GenRoute.localShell,
          reason: '未启用不算 localConfigured（但兜底仍走本地形状）');
    });
    test('未知模态不炸', () {
      expect(routeForModality(const InferenceSettings(), 'hologram').route,
          GenRoute.localShell);
    });
  });
}
