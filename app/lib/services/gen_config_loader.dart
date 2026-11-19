/// 生成配置快照共享 loader（creation-workshop-plan §4.1 +
/// prompt-expansion-plan v2.1 §6 RouteDecider）。
///
/// chat_provider 的 `_imageGenConfig/_musicGenConfig` 与工坊 controller
/// 需要逐字段同构的配置快照——两处各写一份必然漂移（baseUrl 回落/密钥
/// fail-open 语义都是钉过的纪律），收口到本文件单一实现：聊天侧与工坊侧
/// 同一函数，settingsProvider + SecureApiKeyStore 双源组装。
///
/// v2.1 起承担「本地壳 ↔ API 网关」路由：decideRoute 判定落 API 时
/// baseUrl 换网关地址、密钥换网关档 id（`api:` 前缀 / 显式 api / auto
/// 本地不可用 / apiOnly 档位四种触发，见 gen_router.dart 决策表）。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/api_key_store.dart';
import '../services/gen_router.dart';
import '../services/image_gen_service.dart';
import '../services/music_gen_service.dart';
import '../services/video_gen_service.dart';
import '../providers/settings_provider.dart';
import 'settings_service.dart' show InferenceSettings;

/// 共享路由判定（loader 与 UI 留痕/计数共用一份口径，避免双实现漂移）。
RouteOutcome routeForModality(InferenceSettings s, String modality) {
  switch (modality) {
    case 'image':
      return decideRoute(
        route: s.imageGenRoute,
        localConfigured:
            s.imageGenEnabled && s.imageGenBaseUrl.trim().isNotEmpty,
        apiConfigured:
            s.imageGenEnabled && s.imageGenApiBaseUrl.trim().isNotEmpty,
        modelIsApi: s.imageGenModel.trim().startsWith('api:'),
      );
    case 'music':
      return decideRoute(
        route: s.musicGenRoute,
        localConfigured:
            s.musicGenEnabled && s.musicGenBaseUrl.trim().isNotEmpty,
        apiConfigured:
            s.musicGenEnabled && s.musicGenApiBaseUrl.trim().isNotEmpty,
        modelIsApi: s.musicGenModel.trim().startsWith('api:'),
      );
    case 'video':
      return decideRoute(
        route: s.videoGenRoute,
        localConfigured:
            s.workshopVideoEnabled && s.workshopVideoBaseUrl.trim().isNotEmpty,
        apiConfigured: s.workshopVideoEnabled &&
            s.workshopVideoApiBaseUrl.trim().isNotEmpty,
        modelIsApi: s.workshopVideoModel.trim().startsWith('api:'),
      );
    default:
      return const RouteOutcome(GenRoute.localShell, '未知模态');
  }
}

/// 生图配置快照（settings 四项 + 安全存储密钥；密钥仅内存态绝不落盘）。
/// 语义与 chat_provider._imageGenConfig 逐字一致（fail-open：安全存储不可用
/// 时无 key 直连，401 文案引导去设置补 key）。route 落 API 时走网关地址 +
/// 网关密钥档。
Future<ImageGenConfig> loadImageGenConfig(Ref ref) async {
  final s = ref.read(settingsProvider);
  final route = routeForModality(s, 'image');
  final useApi = route.isApi && s.imageGenApiBaseUrl.trim().isNotEmpty;
  var key = '';
  try {
    key = await apiKeyStore
            .read(useApi ? kImageGenGatewayApiKeyId : kImageGenApiKeyId) ??
        '';
  } catch (_) {
    // fail-open（chat_provider 同款纪律）。
  }
  return ImageGenConfig(
    enabled: s.imageGenEnabled,
    baseUrl: useApi ? s.imageGenApiBaseUrl : s.imageGenBaseUrl,
    model: s.imageGenModel,
    defaultSize: s.imageGenDefaultSize,
    apiKey: key,
  );
}

/// 生曲配置快照（同上，[kMusicGenApiKeyId]；route 落 API 时走网关地址 +
/// [kMusicGenGatewayApiKeyId]——asyncTask 族契约与本地壳同构）。
Future<MusicGenConfig> loadMusicGenConfig(Ref ref) async {
  final s = ref.read(settingsProvider);
  final route = routeForModality(s, 'music');
  final useApi = route.isApi && s.musicGenApiBaseUrl.trim().isNotEmpty;
  var key = '';
  try {
    key = await apiKeyStore
            .read(useApi ? kMusicGenGatewayApiKeyId : kMusicGenApiKeyId) ??
        '';
  } catch (_) {}
  return MusicGenConfig(
    enabled: s.musicGenEnabled,
    baseUrl: useApi ? s.musicGenApiBaseUrl : s.musicGenBaseUrl,
    model: s.musicGenModel,
    defaultDuration: s.musicGenDefaultDuration,
    apiKey: key,
  );
}

/// 视频配置快照。`api:` 档 / route=api 密钥走网关 id
/// （[kVideoGenGatewayApiKeyId]），直连壳走 [kVideoGenApiKeyId]——两端各
/// 一把，兜底位的 key 不泄漏给本地壳。
Future<VideoGenConfig> loadVideoGenConfig(Ref ref) async {
  final s = ref.read(settingsProvider);
  final route = routeForModality(s, 'video');
  final useApi =
      route.isApi && s.workshopVideoApiBaseUrl.trim().isNotEmpty;
  final keyId = useApi ? kVideoGenGatewayApiKeyId : kVideoGenApiKeyId;
  var key = '';
  try {
    key = await apiKeyStore.read(keyId) ?? '';
  } catch (_) {}
  return VideoGenConfig(
    enabled: s.workshopVideoEnabled,
    baseUrl: useApi ? s.workshopVideoApiBaseUrl : s.workshopVideoBaseUrl,
    model: s.workshopVideoModel,
    defaultDuration: s.workshopVideoDefaultDuration,
    defaultSize: s.workshopVideoDefaultSize,
    apiKey: key,
  );
}
