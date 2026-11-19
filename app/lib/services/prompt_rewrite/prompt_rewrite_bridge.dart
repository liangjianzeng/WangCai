/// 扩写桥（方案 v2.1 §3.1 落地装配层）：把 InferenceSettings + 安全存储 +
/// 本地引擎状态组装成 [RewritePolicy]/[RewriteDeps]，供工坊页签与
/// chat_provider 共用一条四源链——两处各写一份必然漂移，收口单实现
/// （gen_config_loader 同源纪律）。
library;

import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/api_model.dart';
import '../../platform/app_log.dart';
import '../../providers/settings_provider.dart';
import '../../providers/shared_providers.dart';
import '../api_key_store.dart';
import '../image_gen_service.dart' show kImageGenApiKeyId, kImageGenChatModelId;
import '../music_gen_service.dart';
import '../openai_service.dart';
import '../settings_service.dart' show InferenceSettings;
import 'channel_templates.dart';
import 'prompt_rewriter.dart';
import 'rewrite_types.dart';

class RewriteBridge {
  /// 测试注入点：替换 loadedLlm/api 源的 openAiChat 实现。FakeAsync 下真实
  /// Dio socket 续体永不被驱动 → auto 链顺到 LLM 源即吊死（2026-11-17 smoke
  /// 实锤）；widget 测试必须注入假身（返回 null = 该源失败顺链）。生产不设，
  /// 零影响。
  static Future<String?> Function(
      ApiModelConfig config, List<Map<String, dynamic>> messages)?
      openAiChatOverrideForTest;

  /// 主入口：按 settings 组装策略并执行扩写（永不抛，失败 = 直通稿）。
  static Future<RewriteOutcome> rewrite(
    Ref ref, {
    required String modality,
    required RewriteChannelRequest req,
  }) async {
    final s = ref.read(settingsProvider);
    final policy = await buildPolicy(ref, s, modality);
    final deps = buildDeps(ref);
    return PromptRewriter(deps: deps).rewrite(req: req, policy: policy);
  }

  /// 页签 chip 用：各源可用性（与 rewrite 内判定同一实现）+ NPU 能力位
  /// （无能力整档隐藏判据）+ 本地引擎在载态（一键加载按钮判据）。
  static Future<
      ({Map<RewriteSourceKind, bool> sources, bool npuCapable,
      bool localLoaded})> probeSources(Ref ref, String modality) async {
    final s = ref.read(settingsProvider);
    final policy = await buildPolicy(ref, s, modality);
    return (
      sources: {
        for (final k in RewriteSourceKind.values)
          if (k != RewriteSourceKind.auto)
            k: PromptRewriter.sourceAvailable(k, policy),
      },
      npuCapable: policy.localNpuCapable,
      localLoaded: policy.localEngineReady,
    );
  }

  static String _sourceSetting(InferenceSettings s, String modality) {
    switch (modality) {
      case 'music':
        return s.promptRewriteSourceMusic;
      case 'image':
        return s.promptRewriteSourceImage;
      default:
        return s.promptRewriteSourceVideo;
    }
  }

  static String _modelSetting(InferenceSettings s, String modality) {
    switch (modality) {
      case 'music':
        return s.promptRewriteModelMusic;
      case 'image':
        return s.promptRewriteModelImage;
      default:
        return s.promptRewriteModelVideo;
    }
  }

  static Future<RewritePolicy> buildPolicy(
      Ref ref, InferenceSettings s, String modality) async {
    // serverNative：音乐本机 ACE-Step 的 /format_input（**恒走本地壳地址**——
    // 网关没有 ACE-Step LM；route=api 不影响扩写源判定）。
    MusicGenConfig? musicCfgForNative;
    if (modality == 'music' && s.musicGenEnabled) {
      var key = '';
      try {
        key = await apiKeyStore.read(kMusicGenApiKeyId) ?? '';
      } catch (_) {}
      musicCfgForNative = MusicGenConfig(
        enabled: true,
        baseUrl: s.musicGenBaseUrl,
        model: s.musicGenModel,
        defaultDuration: s.musicGenDefaultDuration,
        apiKey: key,
      );
    }

    // loadedLlm：:8899 壳 TE chat（与生图共驻 Qwen3-VL——零加载成本复用）。
    ApiModelConfig? teChat;
    final teBase = s.imageGenBaseUrl.trim();
    if (teBase.isNotEmpty) {
      var key = '';
      try {
        key = await apiKeyStore.read(kImageGenApiKeyId) ?? '';
      } catch (_) {}
      teChat = ApiModelConfig(
        id: 'loadedLlm-te',
        name: '已加载 TE（:8899 chat）',
        baseUrl: teBase,
        apiKey: key,
        model: kImageGenChatModelId,
      );
    }

    // api 源：模态钉选档 → 当前 API 主模型 → 首个配置档。
    final wantId = _modelSetting(s, modality);
    ApiModelConfig? apiModel;
    for (final m in s.apiModels) {
      if (wantId.isNotEmpty && m.id == wantId) {
        apiModel = m;
        break;
      }
    }
    if (apiModel == null) {
      for (final m in s.apiModels) {
        if (m.id == s.activeApiModelId) {
          apiModel = m;
          break;
        }
      }
    }
    if (apiModel == null && wantId.isEmpty && s.apiModels.isNotEmpty) {
      apiModel = s.apiModels.first;
    }

    // 本地引擎态（loadedLlm 兜底 / localNpu 判据；探测失败按不可用）。
    var localReady = false;
    try {
      localReady = await ref.read(inferenceServiceProvider).isModelLoaded();
    } catch (_) {
      localReady = false;
    }
    // NPU 能力：平台支持本地引擎且本地模型库非空（无能力 → localNpu 整档
    // 隐藏，非置灰——§3.1 拍板）。
    final npuCapable =
        (Platform.isWindows || Platform.isAndroid) && s.localModels.isNotEmpty;

    return RewritePolicy(
      pinned: rewriteSourceKindOf(_sourceSetting(s, modality)),
      apiModelId: wantId,
      apiModel: apiModel,
      teChatModel: teChat,
      serverNativeReady: musicCfgForNative != null,
      localEngineReady: localReady,
      localNpuCapable: npuCapable,
      musicConfig: musicCfgForNative,
    );
  }

  static RewriteDeps buildDeps(Ref ref) {
    return RewriteDeps(
      musicFormat: (config, prompt, lyrics, durationSec) async {
        try {
          final f = await MusicGenService.instance.format(
            config: config,
            prompt: prompt,
            lyrics: lyrics,
            durationSec: durationSec,
          );
          return f;
        } catch (e) {
          // 扩写源失败必须留痕（2026-11-17 排障纪律：吞异常 = 「本地 NPU失败」
          // 黑盒，装机现场无从定位——失败原因进 app.log，UI 仍按直通折叠）。
          AppLog.write('[rewrite] musicFormat 异常(${config.baseUrl}): $e');
          return null;
        }
      },
      openAiChat: (config, messages) async {
        final ov = openAiChatOverrideForTest;
        if (ov != null) {
          try {
            return await ov(config, messages);
          } catch (_) {
            return null;
          }
        }
        try {
          return await OpenAiService().chatCompletionOnce(
            config: config,
            messages: messages,
            temperature: 0.7,
            maxTokens: 1024,
            timeout: const Duration(seconds: 45),
          );
        } catch (e) {
          AppLog.write(
              '[rewrite] openAiChat 异常(${config.baseUrl} · ${config.model}): $e');
          return null;
        }
      },
      localComplete: (prompt) async {
        try {
          final backend = ref.read(inferenceServiceProvider);
          if (!await backend.isModelLoaded()) {
            AppLog.write('[rewrite] localComplete 跳过：本地引擎无已载模型');
            return null;
          }
          final out =
              await backend.complete(prompt: prompt, maxTokens: 1024);
          if (out == null || out.trim().isEmpty) {
            AppLog.write('[rewrite] localComplete 返回空（引擎在载但零产出）');
          }
          return out;
        } catch (e) {
          AppLog.write('[rewrite] localComplete 异常: $e');
          return null;
        }
      },
    );
  }

  /// serverNative/链上产出 → MusicGenFormat（确认卡/生曲链路零分叉）。
  static MusicGenFormat toMusicFormat(RewriteOutcome o, String original) {
    if (o.channels.isEmpty ||
        (o.channels['caption']?.trim().isEmpty ?? true)) {
      return MusicGenFormat(
          prompt: original,
          lyrics: o.channels['lyrics'] ?? '',
          failed: true,
          original: original,
          failReason: o.failReason);
    }
    return MusicGenFormat.fromJson(
        musicFormatFromChannels(o.channels, o.meta, original), original);
  }
}
