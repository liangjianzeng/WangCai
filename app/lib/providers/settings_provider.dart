import 'package:flutter/foundation.dart' show debugPrint, TargetPlatform, defaultTargetPlatform;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../agent/mcp/mcp_client.dart' show McpServerConfig;
import '../agent/dev/ssh/secret_store.dart'
    show deleteSshSecrets, migrateSshSecrets, saveSshSecrets;
import '../services/image_gen_service.dart'
    show kImageGenDefaultBaseUrl, kImageGenSizes;
import '../services/music_gen_service.dart'
    show kMusicGenDefaultBaseUrl, kMusicGenDurations;
import '../services/video_gen_service.dart'
    show kVideoGenDefaultBaseUrl, kVideoGenDurations, kVideoGenSizes;

import '../agent/adb/adb_targets.dart';
import '../agent/dev/ssh/ssh_credentials.dart' show SshConfig;
import '../agent/web_search/web_search_provider.dart';
import '../models/agent_persona.dart';
import '../models/api_model.dart';
import '../models/local_model.dart';
import '../models/model_registry.dart';
import '../services/api_key_store.dart' // WangCai 分叉 #9：API key 安全存储
    show migrateApiKeysToSecure, overlayApiKeys, redactApiKeys;
import '../services/settings_service.dart';

/// 持有推理引擎设置（GPU 开??/ 卸载层数），并在变更时持久化到本地文件??
class SettingsNotifier extends StateNotifier<InferenceSettings> {
  final SettingsService _service;

  SettingsNotifier(this._service) : super(const InferenceSettings()) {
    _load();
  }

  Future<void> _load() async {
    final loaded = await _service.load();
    // P2-D3：SSH 密钥迁移安全存储——settings JSON 里的明文密钥一次性搬走
    // （幂等；安全存储不可用时保留明文，连接不中断）。
    var finalSettings = loaded;
    try {
      final migrated = await migrateSshSecrets(loaded.sshConfigs);
      if (migrated != null) {
        finalSettings = loaded.copyWith(sshConfigs: migrated);
      }
    } on Exception catch (_) {}
    // WangCai 分叉 #9（设计 §6.1）：API key 迁安全存储（JSON 明文一次性搬走，
    // 幂等）；随后内存态叠加真钥供请求使用。安全存储不可用 fail-open。
    try {
      finalSettings = await migrateApiKeysToSecure(finalSettings);
      finalSettings = await overlayApiKeys(finalSettings);
    } on Exception catch (_) {}
    if (mounted) state = finalSettings;
  }

  /// 全局 UI 缩放（0.85–1.30）：main.dart 以 devicePixelRatio 乘数应用。
  Future<void> setUiScale(double value) async {
    final clamped = value.clamp(0.85, 1.30);
    state = state.copyWith(uiScale: clamped);
    await _persist();
  }

  Future<void> setGpuLayers(int value) async {
    // 防御性夹紧，避免越界值进入原生层??
    final clamped = value.clamp(0, 999);
    state = state.copyWith(gpuLayers: clamped);
    await _persist();
  }

  /// 设置全局上下文（KV 缓存窗口）——所有本地模型共用的一档
  /// （2026-11-06 拍板：默认 4096「最基本」，滑杆 512 一档至 16K）。
  Future<void> setContextSize(int value) async {
    // 就近对齐 512 刻度并夹进 4096..16384（越界/脏值不进引擎层）。
    final clamped = InferenceSettings.snapContextSize(value);
    state = state.copyWith(contextSize: clamped);
    await _persist();
  }

  /// 设置是否允许 Qwen3 思考模式。默认关闭（直接作答）??
  Future<void> setEnableThinking(bool value) async {
    state = state.copyWith(enableThinking: value);
    await _persist();
  }

  /// 设置某个视觉模型是否加载 mmproj 视觉塔（2026-10-15，方案 P4）。
  /// 切换需重新加载模型生效（视觉塔在 load 时建立）；关闭省 ~0.9GB 内存，
  /// 释放的预算会回到自动 bank / KV。未配置的模型回退全局 autoLoadMmproj。
  Future<void> setVisionEnabled(String modelId, bool value) async {
    final updated = Map<String, bool>.from(state.visionEnabledByModel);
    updated[modelId] = value;
    state = state.copyWith(visionEnabledByModel: updated);
    await _persist();
  }

  /// 设置「默认加载」模型。传 null 表示取消默认??
  /// 持久化到 inference_settings.json（与 MTP 等其他设置同一文件），
  /// 退??App 不会丢失；启动自动加载逻辑按此 id 加载模型??
  Future<void> setDefaultModel(String? modelId) async {
    if (state.defaultModelId == modelId) return;
    // ??null 表示取消默认：必须显式置 clearDefaultModel=true??
    // 否则 copyWith 里的 `defaultModelId ?? this.defaultModelId` 会吞??null??
    // 导致一旦选过就再也无法反选（旧值被保留）??
    state = state.copyWith(
        defaultModelId: modelId, clearDefaultModel: modelId == null);
    await _persist();
  }

  // ---------------------------------------------------------------
  // OpenAI 兼容远程模型（API 接入??
  // ---------------------------------------------------------------

  /// 新增一??API 模型配置??
  Future<void> addApiModel(ApiModelConfig config) async {
    state = state.copyWith(
      apiModels: [...state.apiModels, config],
    );
    await _persist();
  }

  /// 更新一个已??API 模型配置（按 id 定位；不存在则忽略）??
  Future<void> updateApiModel(ApiModelConfig config) async {
    state = state.copyWith(
      apiModels: [
        for (final m in state.apiModels)
          if (m.id == config.id) config else m,
      ],
    );
    await _persist();
  }

  /// 删除一??API 模型配置；若删除的是当前激活模型，自动停用 API??
  Future<void> deleteApiModel(String id) async {
    final removedActive = state.activeApiModelId == id;
    state = state.copyWith(
      apiModels: state.apiModels.where((m) => m.id != id).toList(),
      activeApiModelId: removedActive ? null : state.activeApiModelId,
      clearActiveApiModel: removedActive,
    );
    await _persist();
  }

  /// 激??停用某个 API 模型。传 null 表示停用（不启用 API 接入）??
  /// 路由策略：本地模型优先，仅当本地不可用时才走激活的 API??
  Future<void> setActiveApiModel(String? modelId) async {
    // 校验：仅允许激活列表内存在??id（或 null 停用）??
    if (modelId != null && !state.apiModels.any((m) => m.id == modelId)) {
      return;
    }
    if (state.activeApiModelId == modelId) return;
    state = state.copyWith(
        activeApiModelId: modelId, clearActiveApiModel: modelId == null);
    await _persist();
  }

  // ---------------------------------------------------------------
  // 本地模型登记（v0.0.3 桌面独立版 Phase 2；与 apiModels 同一持久化）
  // ---------------------------------------------------------------

  /// 登记一个本地 GGUF 模型条目（同路径重复登记直接忽略）。
  Future<void> addLocalModel(LocalModelConfig config) async {
    if (state.localModels.any((m) => m.modelPath == config.modelPath)) return;
    state = state.copyWith(localModels: [...state.localModels, config]);
    await _persist();
  }

  /// 更新一个已登记的本地模型（按 id 定位；不存在则忽略）。
  Future<void> updateLocalModel(LocalModelConfig config) async {
    state = state.copyWith(
      localModels: [
        for (final m in state.localModels)
          if (m.id == config.id) config else m,
      ],
    );
    await _persist();
  }

  /// 移除登记（**只删登记项，不碰磁盘文件**——桌面模型是用户自管的文件）；
  /// 若它正是默认模型，同时清默认标记，免得启动自动加载指向幽灵。
  Future<void> deleteLocalModel(String id) async {
    final removedDefault = state.defaultModelId == id;
    state = state.copyWith(
      localModels: state.localModels.where((m) => m.id != id).toList(),
      defaultModelId: removedDefault ? null : state.defaultModelId,
      clearDefaultModel: removedDefault,
    );
    await _persist();
  }

  /// 引擎安装目录（Phase 3c 按需下载）：null/空白 = 复位数据区默认。
  Future<void> setEnginesDir(String? dir) async {
    final t = (dir ?? '').trim();
    state = t.isEmpty
        ? state.copyWith(clearEnginesDir: true)
        : state.copyWith(enginesDir: t);
    await _persist();
  }

  /// 引擎下载镜像前缀（Phase 3c）：null/空白 = 仅官方直连。
  Future<void> setEngineMirror(String? mirror) async {
    final t = (mirror ?? '').trim();
    state = t.isEmpty
        ? state.copyWith(clearEngineMirror: true)
        : state.copyWith(engineMirror: t);
    await _persist();
  }

  // ---------------------------------------------------------------
  // 智能体（Agent??
  // ---------------------------------------------------------------

  /// 智能体模式总开关??
  Future<void> setAgentEnabled(bool value) async {
    state = state.copyWith(agentEnabled: value);
    await _persist();
  }

  /// 是否启用新智能体模式（Phase 0 重写的事件源 ReactLoopAgent）；
  /// 关闭则回退??runAgent 逻辑（可回退开关）??
  Future<void> setUseNewAgentMode(bool value) async {
    state = state.copyWith(useNewAgentMode: value);
    await _persist();
  }

  /// 指定/取消智能体驱动模型??
  /// - source='local' ??[modelId] 为本地模型目??id??
  /// - source='api' ??[modelId] ??API 模型配置 id??
  /// - ??(null, null) 表示取消指定，跟随默认路由（本地优先，API 兜底）??
  Future<void> setAgentModel(String? source, String? modelId) async {
    if (source == null && modelId == null) {
      // 取消指定：必须显??clearAgentModel=true，否??copyWith 吞掉 null??
      if (state.agentModelId == null) return;
      state = state.copyWith(clearAgentModel: true);
      await _persist();
      return;
    }
    if (source != 'local' && source != 'api') return;
    if (modelId == null || modelId.isEmpty) return;
    // API 模型必须存在于配置列表内，否则拒绝??
    if (source == 'api' && !state.apiModels.any((m) => m.id == modelId)) {
      return;
    }
    if (state.agentModelSource == source && state.agentModelId == modelId) {
      return;
    }
    state = state.copyWith(agentModelSource: source, agentModelId: modelId);
    await _persist();
  }

  /// 智能体模式上下文长度（n_ctx）。夹紧到 1~65536??
  Future<void> setAgentNctx(int value) async {
    final clamped = value.clamp(1, 65536);
    state = state.copyWith(agentNctx: clamped);
    await _persist();
  }

  // ---- 智能体人格（Persona：标准 + 自定义，见 AgentPersona）----

  /// 激活某个人格。仅允许标准人格 id 或列表内存在的自定义 id；
  /// 无效 id 忽略（保持当前激活不变）。
  Future<void> setActivePersona(String personaId) async {
    final valid = personaId == kStandardPersonaId ||
        state.agentPersonas.any((p) => p.id == personaId);
    if (!valid || state.activePersonaId == personaId) return;
    state = state.copyWith(activePersonaId: personaId);
    await _persist();
  }

  /// 新增或更新自定义人格（按 [persona.id] 定位；不存在则追加）。
  Future<void> upsertPersona(AgentPersona persona) async {
    if (persona.id.isEmpty || persona.name.trim().isEmpty) return;
    final trimmed = persona.copyWith(
      name: persona.name.trim(),
      prompt: persona.prompt.trim(),
    );
    final exists = state.agentPersonas.any((p) => p.id == persona.id);
    state = state.copyWith(
      agentPersonas: exists
          ? [
              for (final p in state.agentPersonas)
                if (p.id == persona.id) trimmed else p,
            ]
          : [...state.agentPersonas, trimmed],
    );
    await _persist();
  }

  /// 删除自定义人格；删除的是当前激活人格时回落标准人格。
  Future<void> deletePersona(String personaId) async {
    if (personaId == kStandardPersonaId) return;
    if (!state.agentPersonas.any((p) => p.id == personaId)) return;
    final wasActive = state.activePersonaId == personaId;
    state = state.copyWith(
      agentPersonas:
          state.agentPersonas.where((p) => p.id != personaId).toList(),
      activePersonaId: wasActive ? kStandardPersonaId : null,
    );
    await _persist();
  }

  // ---- 开发模式（Dev Agent）----

  /// 开发模式总开关。开启 = 注册 Dev 工具组 + 注入 DevContext；
  /// 关闭 = 现有行为零回归。
  Future<void> setDevModeEnabled(bool value) async {
    state = state.copyWith(devModeEnabled: value);
    await _persist();
  }

  /// 切换激活工作区 id（持久化到设置；DevSessionController 同步切换）。
  Future<void> setDevWorkspaceId(String value) async {
    if (value.isEmpty) return;
    state = state.copyWith(devWorkspaceId: value);
    await _persist();
  }

  /// 保存/覆盖一条 SSH 配置（按 id 匹配；id 为空则追加）。
  ///
  /// 私钥/登录密码**不落 settings JSON**：先写进安全存储（saveSshSecrets），
  /// state/磁盘只留空槽位；连接前由 resolveSshSecrets 回填。
  /// 安全存储不可用时 fail-open（保留明文，连接照旧可用）。
  Future<void> upsertSshConfig(SshConfig config) async {
    var stored = config;
    try {
      stored = await saveSshSecrets(config);
    } on Exception catch (_) {}
    var list = [...state.sshConfigs];
    final index = list.indexWhere((c) => c.id.isNotEmpty && c.id == config.id);
    if (index >= 0) {
      list[index] = stored;
    } else {
      list.add(stored);
    }
    state = state.copyWith(sshConfigs: list);
    await _persist();
  }

  /// 删除一条 SSH 配置（按 id）；同步清掉安全存储里的凭据。
  Future<void> removeSshConfig(String id) async {
    if (id.isEmpty) return;
    state = state.copyWith(
        sshConfigs: state.sshConfigs.where((c) => c.id != id).toList());
    await _persist();
    await deleteSshSecrets(id);
  }

  // ---------------------------------------------------------------- ADB 远程控制

  /// ADB 远程控制总开关。
  ///
  /// 用户定案：**放行只看这个开关，不做逐次审批**，所以这里不弹确认框；
  /// 边界由"只能连白名单里的目标机 + 命令黑名单"承担（见 adb_tool.dart）。
  Future<void> setAdbEnabled(bool value) async {
    state = state.copyWith(adbEnabled: value);
    await _persist();
  }

  // ---- 图像生成（Unsloth Studio）----

  /// 图像生成总开关。开启时若地址为空且是 Windows，预填本机默认地址
  /// （零配置起步；Linux 留空引导手填 LAN 地址）。
  Future<void> setImageGenEnabled(bool value) async {
    var next = state.copyWith(imageGenEnabled: value);
    if (value &&
        state.imageGenBaseUrl.trim().isEmpty &&
        defaultTargetPlatform == TargetPlatform.windows) {
      next = next.copyWith(imageGenBaseUrl: kImageGenDefaultBaseUrl);
    }
    state = next;
    await _persist();
  }

  /// 生图服务地址（空串 = Windows 回落本机默认 / 其他平台未配置）。
  Future<void> setImageGenBaseUrl(String value) async {
    state = state.copyWith(imageGenBaseUrl: value.trim());
    await _persist();
  }

  /// 生图模型名（服务端扫描目录注册名）。
  Future<void> setImageGenModel(String value) async {
    state = state.copyWith(imageGenModel: value.trim());
    await _persist();
  }

  /// 默认出图尺寸档位（仅接受 kImageGenSizes 内的值）。
  Future<void> setImageGenDefaultSize(String value) async {
    if (!kImageGenSizes.contains(value)) return;
    state = state.copyWith(imageGenDefaultSize: value);
    await _persist();
  }

  /// 生图提示词扩写开关（默认开；关 = 🎨/「/图」回到直发旧行为）。
  Future<void> setImageGenRewriteEnabled(bool value) async {
    state = state.copyWith(imageGenRewriteEnabled: value);
    await _persist();
  }

  /// 扩写模型（apiModels 档 id；空 = 跟随当前 API 主模型）。
  Future<void> setImageGenRewriteModelId(String value) async {
    state = state.copyWith(imageGenRewriteModelId: value.trim());
    await _persist();
  }

  // ---- 音乐生成（ACE-Step，tools/musicgen-server :8900）----

  /// 音乐生成总开关。开启时若地址为空且是 Windows，预填本机默认地址
  /// （零配置起步；Linux 留空引导手填 LAN 地址）。
  Future<void> setMusicGenEnabled(bool value) async {
    var next = state.copyWith(musicGenEnabled: value);
    if (value &&
        state.musicGenBaseUrl.trim().isEmpty &&
        defaultTargetPlatform == TargetPlatform.windows) {
      next = next.copyWith(musicGenBaseUrl: kMusicGenDefaultBaseUrl);
    }
    state = next;
    await _persist();
  }

  /// 生曲服务地址（空串 = Windows 回落本机默认 / 其他平台未配置）。
  Future<void> setMusicGenBaseUrl(String value) async {
    state = state.copyWith(musicGenBaseUrl: value.trim());
    await _persist();
  }

  /// 生曲模型名（DiT 档 id，/v1/models 下拉）。
  Future<void> setMusicGenModel(String value) async {
    state = state.copyWith(musicGenModel: value.trim());
    await _persist();
  }

  /// 默认生曲时长档（仅接受 kMusicGenDurations 内的值）。
  Future<void> setMusicGenDefaultDuration(int value) async {
    if (!kMusicGenDurations.contains(value)) return;
    state = state.copyWith(musicGenDefaultDuration: value);
    await _persist();
  }

  /// 生曲扩写开关（默认开；关 = 「/曲」回到直发旧行为）。
  Future<void> setMusicGenFormatEnabled(bool value) async {
    state = state.copyWith(musicGenFormatEnabled: value);
    await _persist();
  }

  // ---- 创作工坊 · 视频模态（docs/creation-workshop-plan.md）----
  // 图/音连接配置复用 imageGen*/musicGen* setter；这里只放视频与工坊行为项。

  /// 视频生成总开关（开时 Windows 空地址预填本机默认 8901，三模态同款）。
  Future<void> setWorkshopVideoEnabled(bool value) async {
    var next = state.copyWith(workshopVideoEnabled: value);
    if (value &&
        state.workshopVideoBaseUrl.trim().isEmpty &&
        defaultTargetPlatform == TargetPlatform.windows) {
      next = next.copyWith(workshopVideoBaseUrl: kVideoGenDefaultBaseUrl);
    }
    state = next;
    await _persist();
  }

  Future<void> setWorkshopVideoBaseUrl(String value) async {
    state = state.copyWith(workshopVideoBaseUrl: value.trim());
    await _persist();
  }

  /// 视频模型档（含 `api:` 兜底前缀；不校验枚举——网关可扩档）。
  Future<void> setWorkshopVideoModel(String value) async {
    state = state.copyWith(workshopVideoModel: value.trim());
    await _persist();
  }

  Future<void> setWorkshopVideoApiBaseUrl(String value) async {
    state = state.copyWith(workshopVideoApiBaseUrl: value.trim());
    await _persist();
  }

  /// 视频时长档（仅接受 kVideoGenDurations）。
  Future<void> setWorkshopVideoDefaultDuration(int value) async {
    if (!kVideoGenDurations.contains(value)) return;
    state = state.copyWith(workshopVideoDefaultDuration: value);
    await _persist();
  }

  /// 视频分辨率档（仅接受 kVideoGenSizes）。
  Future<void> setWorkshopVideoDefaultSize(String value) async {
    if (!kVideoGenSizes.contains(value)) return;
    state = state.copyWith(workshopVideoDefaultSize: value);
    await _persist();
  }

  /// 工坊批量数记忆（1-4 夹取）。
  Future<void> setWorkshopDefaultBatch(int value) async {
    state = state.copyWith(workshopDefaultBatch: value.clamp(1, 4));
    await _persist();
  }

  // ---- 统一扩写框架 + API 直驱 + 画廊策略（prompt-expansion-plan v2.1）----

  static const Set<String> _kRewriteSourceValues = {
    'auto', 'serverNative', 'loadedLlm', 'localNpu', 'api'
  };
  static const Set<String> _kClarifyModeValues = {'auto', 'off', 'always'};
  static const Set<String> _kRouteValues = {'auto', 'localShell', 'api'};

  /// 扩写源钉选（modality: music|image|video；auto = 默认优先级链）。
  Future<void> setPromptRewriteSource(String modality, String value) async {
    if (!_kRewriteSourceValues.contains(value)) return;
    switch (modality) {
      case 'music':
        state = state.copyWith(promptRewriteSourceMusic: value);
        break;
      case 'image':
        state = state.copyWith(promptRewriteSourceImage: value);
        break;
      default:
        state = state.copyWith(promptRewriteSourceVideo: value);
    }
    await _persist();
  }

  /// 扩写模型（localNpu = 本地模型库 id；api = apiModels 档 id）。
  Future<void> setPromptRewriteModel(String modality, String value) async {
    final v = value.trim();
    switch (modality) {
      case 'music':
        state = state.copyWith(promptRewriteModelMusic: v);
        break;
      case 'image':
        state = state.copyWith(promptRewriteModelImage: v);
        break;
      default:
        state = state.copyWith(promptRewriteModelVideo: v);
    }
    await _persist();
  }

  /// 提问模式（auto 缺口才问 | off 不问 | always 基线两问）。
  Future<void> setPromptClarify(String modality, String value) async {
    if (!_kClarifyModeValues.contains(value)) return;
    switch (modality) {
      case 'music':
        state = state.copyWith(promptClarifyMusic: value);
        break;
      case 'image':
        state = state.copyWith(promptClarifyImage: value);
        break;
      default:
        state = state.copyWith(promptClarifyVideo: value);
    }
    await _persist();
  }

  /// 本地 NPU 扩写模型自动加载策略（ask|workshopOpen|never）。
  Future<void> setLocalNpuAutoLoad(String value) async {
    if (!{'ask', 'workshopOpen', 'never'}.contains(value)) return;
    state = state.copyWith(localNpuAutoLoad: value);
    await _persist();
  }

  /// 生成路由（RouteDecider：auto|localShell|api）。
  Future<void> setGenRoute(String modality, String value) async {
    if (!_kRouteValues.contains(value)) return;
    switch (modality) {
      case 'image':
        state = state.copyWith(imageGenRoute: value);
        break;
      case 'music':
        state = state.copyWith(musicGenRoute: value);
        break;
      default:
        state = state.copyWith(videoGenRoute: value);
    }
    await _persist();
  }

  /// 图像 API 网关地址（openaiSync 族）。
  Future<void> setImageGenApiBaseUrl(String value) async {
    state = state.copyWith(imageGenApiBaseUrl: value.trim());
    await _persist();
  }

  /// 音乐 API 网关地址（asyncTask 族）。
  Future<void> setMusicGenApiBaseUrl(String value) async {
    state = state.copyWith(musicGenApiBaseUrl: value.trim());
    await _persist();
  }

  /// API 生成成功计数（当月本地计数；跨月自动清零——账务透明不做对接）。
  Future<void> recordApiGen(String modality) async {
    final now = DateTime.now();
    final month =
        '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}';
    var counts = Map<String, int>.from(state.apiGenCounts);
    if (state.apiGenMonth != month) {
      counts = {};
    }
    counts[modality] = (counts[modality] ?? 0) + 1;
    state = state.copyWith(apiGenCounts: counts, apiGenMonth: month);
    await _persist();
  }

  // ---- 画廊策略（§11.4 收编）----

  Future<void> setGalleryCleanupDays(int value) async {
    state = state.copyWith(galleryCleanupDays: value.clamp(7, 3650));
    await _persist();
  }

  Future<void> setGalleryDeleteConfirm(bool value) async {
    state = state.copyWith(galleryDeleteConfirm: value);
    await _persist();
  }

  Future<void> setGalleryReferenceHint(bool value) async {
    state = state.copyWith(galleryReferenceHint: value);
    await _persist();
  }

  Future<void> setVideoBgmFadeSec(int value) async {
    state = state.copyWith(videoBgmFadeSec: value.clamp(0, 10));
    await _persist();
  }

  /// 提问 chip 词库自沉淀（同词去重）。
  Future<void> addPromptVocab(String id, String word) async {
    final w = word.trim();
    if (id.isEmpty || w.isEmpty) return;
    final map = <String, List<String>>{};
    for (final e in state.promptVocabAdditions.entries) {
      map[e.key] = List<String>.from(e.value);
    }
    final list = map[id] ?? <String>[];
    if (!list.contains(w) && list.length < 20) list.add(w);
    map[id] = list;
    state = state.copyWith(promptVocabAdditions: map);
    await _persist();
  }

  Future<void> resetPromptVocab() async {
    state = state.copyWith(promptVocabAdditions: const {});
    await _persist();
  }

  // ---- 生成模型候选注册表（去写死；设置页「多模态设置」管理）----

  Future<void> setModelRegistry(List<GenerationModelEntry> entries) async {
    state = state.copyWith(generationModelRegistry: entries);
    await _persist();
  }

  /// 把某模态某来源的默认档换成 modelId（rank 轮转：选中项 rank=0，
  /// 原默认降为备选 1，其余顺延）。
  Future<void> setRegistryDefault(
      String modality, String source, String modelId) async {
    final list = [...state.generationModelRegistry];
    final idx = [
      for (var i = 0; i < list.length; i++)
        if (list[i].modality == modality &&
            list[i].source == source &&
            list[i].modelId == modelId)
          i
    ];
    if (idx.isEmpty) return;
    final picked = list[idx.first];
    final siblings = list.asMap().entries.where((e) =>
        e.value.modality == modality &&
        e.value.source == source &&
        e.key != idx.first);
    var rank = 1;
    for (final e in siblings.toList()
      ..sort((a, b) => a.value.rank.compareTo(b.value.rank))) {
      list[e.key] = e.value.copyWith(rank: rank++);
    }
    list[idx.first] = picked.copyWith(rank: 0);
    state = state.copyWith(generationModelRegistry: list);
    await _persist();
  }

  /// 新增/更新一条候选（按 modality+source+modelId 去重覆盖）。
  Future<void> upsertRegistryEntry(GenerationModelEntry entry) async {
    final list = [...state.generationModelRegistry];
    final i = list.indexWhere((e) =>
        e.modality == entry.modality &&
        e.source == entry.source &&
        e.modelId == entry.modelId);
    if (i >= 0) {
      list[i] = entry;
    } else {
      list.add(entry);
    }
    state = state.copyWith(generationModelRegistry: list);
    await _persist();
  }

  Future<void> removeRegistryEntry(
      String modality, String source, String modelId) async {
    final list = state.generationModelRegistry
        .where((e) =>
            !(e.modality == modality &&
                e.source == source &&
                e.modelId == modelId))
        .toList();
    state = state.copyWith(generationModelRegistry: list);
    await _persist();
  }

  /// 保存/覆盖一台 ADB 目标机（按 id 匹配，id 为空则追加）。
  ///
  /// 同一 ip:port 只留一条：手滑重复添加会让"默认目标机"（取第一条）变得不可预期。
  Future<void> upsertAdbTarget(AdbTarget target) async {
    var list = [...state.adbTargets];
    final byId = list.indexWhere((t) => t.id.isNotEmpty && t.id == target.id);
    if (byId >= 0) {
      list[byId] = target;
    } else {
      final dup = list.indexWhere((t) => t.serial == target.serial);
      if (dup >= 0) {
        list[dup] = target.copyWith(id: list[dup].id);
      } else {
        list.add(target.id.isEmpty
            ? target.copyWith(id: 'adb-${DateTime.now().millisecondsSinceEpoch}')
            : target);
      }
    }
    state = state.copyWith(adbTargets: list);
    await _persist();
  }

  /// 删除一台 ADB 目标机（只删配置；授权密钥是全局一把，保留）。
  Future<void> removeAdbTarget(String id) async {
    if (id.isEmpty) return;
    state = state.copyWith(
        adbTargets: state.adbTargets.where((t) => t.id != id).toList());
    await _persist();
  }

  /// 清除全部 ADB 目标机（同样保留密钥；密钥重置在设置页单独做）。
  Future<void> clearAdbTargets() async {
    state = state.copyWith(adbTargets: const []);
    await _persist();
  }

  /// 清除全部 SSH 配置（含安全存储里的凭据）。
  Future<void> clearSshConfig() async {
    final ids = state.sshConfigs.map((c) => c.id).toList();
    state = state.copyWith(clearSshConfig: true);
    await _persist();
    for (final id in ids) {
      await deleteSshSecrets(id);
    }
  }

  /// 危险命令策略：'deny'（黑名单直接拒绝）/ 'ask'（转用户审批）。
  Future<void> setDangerousCommandPolicy(String value) async {
    const allowed = {'deny', 'ask'};
    if (!allowed.contains(value)) return;
    state = state.copyWith(dangerousCommandPolicy: value);
    await _persist();
  }

  /// 工具循环轮次上限（1~100，与引擎 AgentConfig assert 对齐；复杂任务可到 100）。
  Future<void> setAgentMaxRounds(int value) async {
    final clamped = value.clamp(1, 100);
    state = state.copyWith(agentMaxRounds: clamped);
    await _persist();
  }

  /// web_search ÿ?غϵ??????ޣ?1~10??DSH max_uses ???壩??
  Future<void> setAgentMaxSearchesPerTurn(int value) async {
    final clamped = value.clamp(1, 10);
    state = state.copyWith(agentMaxSearchesPerTurn: clamped);
    await _persist();
  }

  /// 并发会话槽位（1~4）：同时允许执行回合的会话数量。
  Future<void> setAgentMaxConcurrentTurns(int value) async {
    final clamped = value.clamp(1, 4);
    state = state.copyWith(agentMaxConcurrentTurns: clamped);
    await _persist();
  }

  /// API 档主动压缩预算（token 估算，4096~200000，默认 32768）。
  Future<void> setAgentApiContextBudget(int value) async {
    final clamped = value.clamp(4096, 200000);
    state = state.copyWith(agentApiContextBudget: clamped);
    await _persist();
  }

  /// 每轮生成 token 预算??28~16384??6k 上限按需配置）??
  Future<void> setAgentTokensPerRound(int value) async {
    final clamped = value.clamp(128, 16384);
    state = state.copyWith(agentTokensPerRound: clamped);
    await _persist();
  }

  /// 单工具执行超时（毫秒??s~120s）??
  Future<void> setAgentToolTimeoutMs(int value) async {
    final clamped = value.clamp(1000, 120000);
    state = state.copyWith(agentToolTimeoutMs: clamped);
    await _persist();
  }

  /// 并行工具调用开关??
  Future<void> setAgentAllowParallelTools(bool value) async {
    state = state.copyWith(agentAllowParallelTools: value);
    await _persist();
  }

  /// 并行工具并发上限??~8；运行期再按模型能力夹紧）??
  Future<void> setAgentMaxParallel(int value) async {
    final clamped = value.clamp(2, 8);
    state = state.copyWith(agentMaxParallel: clamped);
    await _persist();
  }

  /// 智能体生成温度（0~2）??
  Future<void> setAgentTemperature(double value) async {
    state = state.copyWith(agentTemperature: value.clamp(0.0, 2.0));
    await _persist();
  }

  // ---- API 档智能体参数（双场景档分流；local 档用上面的平铺 setter）----

  /// API 档轮次上限（1~100，与引擎 AgentConfig assert 对齐）。
  Future<void> setAgentApiMaxRounds(int value) async {
    state = state.copyWith(agentApiMaxRounds: value.clamp(1, 100));
    await _persist();
  }

  /// API 档每步生成预算（1024~32768）。
  Future<void> setAgentApiTokensPerRound(int value) async {
    state = state.copyWith(agentApiTokensPerRound: value.clamp(1024, 32768));
    await _persist();
  }

  /// API 档温度（0~2）。
  Future<void> setAgentApiTemperature(double value) async {
    state = state.copyWith(agentApiTemperature: value.clamp(0.0, 2.0));
    await _persist();
  }

  /// API 档单工具超时（1s~120s）。
  Future<void> setAgentApiToolTimeoutMs(int value) async {
    state = state.copyWith(agentApiToolTimeoutMs: value.clamp(1000, 120000));
    await _persist();
  }

  /// API 档并行工具开关。
  Future<void> setAgentApiAllowParallelTools(bool value) async {
    state = state.copyWith(agentApiAllowParallelTools: value);
    await _persist();
  }

  /// API 档并行上限（2~8）。
  Future<void> setAgentApiMaxParallel(int value) async {
    state = state.copyWith(agentApiMaxParallel: value.clamp(2, 8));
    await _persist();
  }

  /// 思考失控守卫阈值（1000~65536 字符；默认 6000）。
  Future<void> setAgentThinkingMaxChars(int value) async {
    state = state.copyWith(agentThinkingMaxChars: value.clamp(1000, 65536));
    await _persist();
  }

  /// 智能体工具决策步是否允许思考（默认关：端侧思考失控治理）。
  Future<void> setAgentThinkingOnToolSteps(bool value) async {
    state = state.copyWith(agentThinkingOnToolSteps: value);
    await _persist();
  }

  /// 对话区文字整体缩放（0.7~1.3，1.0 = 默认字号）。
  Future<void> setChatTextScale(double value) async {
    state = state.copyWith(chatTextScale: value.clamp(0.7, 1.3));
    await _persist();
  }

  /// composer 快捷图标白名单（更多 → 快捷设置；默认空 = 全关）。
  Future<void> setComposerQuickActions(List<String> ids) async {
    state = state.copyWith(composerQuickActions: ids);
    await _persist();
  }

  /// 自动压缩阈值（占用详情面板刻度条滑块，0.5–0.95）。
  Future<void> setAutoCompactThreshold(double value) async {
    state =
        state.copyWith(autoCompactThreshold: value.clamp(0.5, 0.95));
    await _persist();
  }

  /// 应用外观：system / light / dark（更多 → 外观）。
  Future<void> setThemeMode(String value) async {
    const known = {'system', 'light', 'dark'};
    if (!known.contains(value)) return;
    state = state.copyWith(themeMode: value);
    await _persist();
  }

  /// 关窗最小化到托盘（更多 → 窗口）：true = 关窗隐藏到托盘；false = 关窗直接退出。
  Future<void> setCloseToTray(bool value) async {
    state = state.copyWith(closeToTray: value);
    await _persist();
  }

  /// 紧凑窄长窗模式（更多 → 窗口）。实际改窗尺寸由调用方触发
  /// WindowCompact.apply（见 home_screen 开关 handler），此处只持久化标志。
  Future<void> setCompactWindow(bool value) async {
    state = state.copyWith(compactWindow: value);
    await _persist();
  }

  /// 开/关单个快捷图标。
  Future<void> toggleComposerQuickAction(String id, bool on) async {
    final cur = [...state.composerQuickActions];
    if (on) {
      if (!cur.contains(id)) cur.add(id);
    } else {
      cur.remove(id);
    }
    await setComposerQuickActions(cur);
  }

  /// 子代理工具注册开关??
  Future<void> setAgentSubagentEnabled(bool value) async {
    state = state.copyWith(agentSubagentEnabled: value);
    await _persist();
  }

  /// 子代理专用 API 模型（'' = 跟随主模型；仅 API 档生效）??
  Future<void> setAgentSubagentApiModelId(String value) async {
    state = state.copyWith(agentSubagentApiModelId: value);
    await _persist();
  }

  /// 压缩摘要专用 API 模型（'' = 跟随子代理模型；P1-B 按步模型路由）。
  Future<void> setAgentCompressionApiModelId(String value) async {
    state = state.copyWith(agentCompressionApiModelId: value);
    await _persist();
  }

  /// goal 无人值守续跑轮数上限（1~20）。
  Future<void> setAgentGoalMaxRounds(int value) async {
    state = state.copyWith(agentGoalMaxRounds: value.clamp(1, 20));
    await _persist();
  }

  /// 新增/更新 MCP server（按 id 覆盖；P2-B）。
  Future<void> upsertMcpServer(McpServerConfig server) async {
    final list = [...state.mcpServers];
    final idx = list.indexWhere((s) => s.id == server.id);
    if (idx >= 0) {
      list[idx] = server;
    } else {
      list.add(server);
    }
    state = state.copyWith(mcpServers: list);
    await _persist();
  }

  /// 删除 MCP server。
  Future<void> removeMcpServer(String id) async {
    final list = state.mcpServers.where((s) => s.id != id).toList();
    if (list.length == state.mcpServers.length) return;
    state = state.copyWith(mcpServers: list);
    await _persist();
  }

  /// 端侧 ASR：增强档 / 热词分类 / 自定义热词（语音设置卡）。
  Future<void> setAsrEnhancedMode(bool value) async {
    state = state.copyWith(asrEnhancedMode: value);
    await _persist();
  }

  Future<void> setAsrHotwordCategories(List<String> ids) async {
    state = state.copyWith(asrHotwordCategories: ids);
    await _persist();
  }

  Future<void> setAsrHotwordCustom(String words) async {
    state = state.copyWith(asrHotwordCustom: words);
    await _persist();
  }

  /// 保存某个热词分类的用户差量编辑（增词/删词；空表 = 清除该分类覆盖，
  /// 恢复内置词表）。
  Future<void> setAsrHotwordCategoryEdit(
      String catId, List<String> added, List<String> removed) async {
    final nextAdded = {...state.asrHotwordAdded};
    final nextRemoved = {...state.asrHotwordRemoved};
    if (added.isEmpty) {
      nextAdded.remove(catId);
    } else {
      nextAdded[catId] = added;
    }
    if (removed.isEmpty) {
      nextRemoved.remove(catId);
    } else {
      nextRemoved[catId] = removed;
    }
    state = state.copyWith(
        asrHotwordAdded: nextAdded, asrHotwordRemoved: nextRemoved);
    await _persist();
  }

  /// 置顶/取消置顶会话（P2 抽屉重构）。
  Future<void> togglePinnedConversation(String id) async {
    final list = [...state.pinnedConversationIds];
    if (!list.remove(id)) list.add(id);
    state = state.copyWith(pinnedConversationIds: list);
    await _persist();
  }

  /// Dev 工具逐组开关（P2-D1）。
  Future<void> setDevToolGroupEnabled(String group, bool value) async {
    state =
        state.copyWith(devToolToggles: {...state.devToolToggles, group: value});
    await _persist();
  }

  /// 上下文超限自动压缩开关??
  /// 智能体提示词档位（auto/compact/full）：auto = API 恒完整、本地按模型
  /// id/大小自动判精简档（2026-10-27 K90 真机定案，见 agent_tier.dart）。
  Future<void> setAgentPromptTierMode(String value) async {
    state = state.copyWith(
        agentPromptTierMode:
            const ['auto', 'compact', 'full'].contains(value) ? value : 'auto');
    await _persist();
  }

  Future<void> setAgentCompactEnabled(bool value) async {
    state = state.copyWith(agentCompactEnabled: value);
    await _persist();
  }

  /// 超长工具输出溢写开关??
  Future<void> setAgentSpillEnabled(bool value) async {
    state = state.copyWith(agentSpillEnabled: value);
    await _persist();
  }

  // ---- 语音交互总控（ASR&TTS 重构专项 §6；消费方 = VoiceService）----

  /// 语音交互总开关（关 = 不占麦不加载模型，零 footprint）。
  Future<void> setVoiceEnabled(bool value) async {
    state = state.copyWith(voiceEnabled: value);
    await _persist();
  }

  /// 唤醒对话开关。
  Future<void> setVoiceWakeEnabled(bool value) async {
    state = state.copyWith(voiceWakeEnabled: value);
    await _persist();
  }

  /// 唤醒对话「定稿后自动发送」（D2：默认自动）。
  Future<void> setVoiceWakeAutoSend(bool value) async {
    state = state.copyWith(voiceWakeAutoSend: value);
    await _persist();
  }

  /// 唤醒后无输入结束秒数（3–30）。
  Future<void> setVoiceWakeNoInputSec(int value) async {
    state = state.copyWith(voiceWakeNoInputSec: value.clamp(3, 30));
    await _persist();
  }

  /// 单次输入最长秒数（5–600）。
  Future<void> setVoiceWakeMaxInputSec(int value) async {
    state = state.copyWith(voiceWakeMaxInputSec: value.clamp(5, 600));
    await _persist();
  }

  /// VAD 段尾静音定稿毫秒（600–1200）。
  Future<void> setVoiceVadTailSilenceMs(int value) async {
    state = state.copyWith(voiceVadTailSilenceMs: value.clamp(600, 1200));
    await _persist();
  }

  /// TTS 引擎（'offline' 离线默认 / 'edge' 在线优先，失败回落离线）。
  Future<void> setVoiceTtsEngine(String value) async {
    state = state.copyWith(voiceTtsEngine: value == 'edge' ? 'edge' : 'offline');
    await _persist();
  }

  /// 自动朗读总开关（生效 = voiceEnabled && voiceAutoSpeak）。
  Future<void> setVoiceAutoSpeak(bool value) async {
    state = state.copyWith(voiceAutoSpeak: value);
    await _persist();
  }

  /// 快速响应模式（SenseVoice/TTS 常驻预热）。
  Future<void> setVoiceQuickResponse(bool value) async {
    state = state.copyWith(voiceQuickResponse: value);
    await _persist();
  }

  /// 常驻语音唤醒「汪柴」（KWS）开关——副作用（引导下载/起停麦）在设置页处理。
  Future<void> setVoiceWakeKws(bool value) async {
    state = state.copyWith(voiceWakeKws: value);
    await _persist();
  }

  /// 唤醒灵敏度（UI 0.3–0.9；到底层阈值的映射在 kwsThresholdFromSensitivity）。
  Future<void> setVoiceWakeSensitivity(double value) async {
    state = state.copyWith(voiceWakeSensitivity: value.clamp(0.3, 0.9));
    await _persist();
  }

  // ---- 语音播报（Edge TTS）----

  /// Edge TTS 总开关。
  Future<void> setEdgeTtsEnabled(bool value) async {
    state = state.copyWith(edgeTtsEnabled: value);
    await _persist();
  }

  /// 自动播报开关。
  Future<void> setEdgeTtsAutoSpeak(bool value) async {
    state = state.copyWith(edgeTtsAutoSpeak: value);
    await _persist();
  }

  /// 音色（ShortName）。
  Future<void> setEdgeTtsVoice(String value) async {
    state = state.copyWith(edgeTtsVoice: value);
    await _persist();
  }

  /// 语速（-50 ~ +100）。
  Future<void> setEdgeTtsRate(int value) async {
    state = state.copyWith(edgeTtsRate: value.clamp(-50, 100));
    await _persist();
  }

  /// 音调（-50 ~ +50 Hz）。
  Future<void> setEdgeTtsPitch(int value) async {
    state = state.copyWith(edgeTtsPitch: value.clamp(-50, 50));
    await _persist();
  }

  /// 音量（-50 ~ +50）。
  Future<void> setEdgeTtsVolume(int value) async {
    state = state.copyWith(edgeTtsVolume: value.clamp(-50, 50));
    await _persist();
  }

  /// 回合轨迹自动落盘开关（P0 轨迹导出）。
  Future<void> setAgentTraceExportEnabled(bool value) async {
    state = state.copyWith(agentTraceExportEnabled: value);
    await _persist();
  }

  /// 联网搜索工具总开关??
  Future<void> setWebSearchEnabled(bool value) async {
    state = state.copyWith(webSearchEnabled: value);
    await _persist();
    _reapplyWebSearchProvider();
  }

  // ---- 联网搜索（SearXNG）实例配??----
  // 每项保存后立即热更新 WebSearchSeam 里的 provider（配置未变则复用实例），
  // 改地址无需重启应用??

  /// SearXNG 实例地址，如 `http://192.168.1.20:8080`；空 = 未配置??
  Future<void> setWebSearchSearXngBaseUrl(String value) async {
    state = state.copyWith(webSearchSearXngBaseUrl: value.trim());
    await _persist();
    _reapplyWebSearchProvider();
  }

  /// SearXNG API key（私有实例才需要；??= 无密钥）??
  Future<void> setWebSearchSearXngApiKey(String value) async {
    state = state.copyWith(
        webSearchSearXngApiKey: value.trim().isEmpty ? null : value.trim());
    await _persist();
    _reapplyWebSearchProvider();
  }

  /// 引擎白名单（逗号分隔，如 `bing,sogou`）；??= 由实例决定全部引擎??
  /// 实例上存在不可达引擎时，只填可达引擎可把搜索从二十秒级降到秒级??
  Future<void> setWebSearchSearXngEngines(String value) async {
    state = state.copyWith(
        webSearchSearXngEngines: value.trim().isEmpty ? null : value.trim());
    await _persist();
    _reapplyWebSearchProvider();
  }

  /// 端侧直连引擎总开关（打开时优先级最高，忽略 SearXNG 地址）。
  Future<void> setWebSearchDirectEnabled(bool value) async {
    state = state.copyWith(webSearchDirectEnabled: value);
    await _persist();
    _reapplyWebSearchProvider();
  }

  /// 直连引擎开关（SearXNG 地址为空时生效）。
  Future<void> setWebSearchDirectEngineEnabled(
      String engineId, bool enabled) async {
    final current = List<String>.of(state.webSearchDirectEngines);
    if (enabled) {
      if (!current.contains(engineId)) current.add(engineId);
    } else {
      current.remove(engineId);
    }
    state = state.copyWith(webSearchDirectEngines: current);
    await _persist();
    _reapplyWebSearchProvider();
  }

  /// 低风险引擎每 10 分钟窗口请求预算（1~20）。
  Future<void> setWebSearchDirectLowRiskPerWindow(int value) async {
    state = state.copyWith(webSearchDirectLowRiskPerWindow: value.clamp(1, 20));
    await _persist();
    _reapplyWebSearchProvider();
  }

  /// 高风险引擎每 10 分钟窗口请求预算（1~6）。
  Future<void> setWebSearchDirectHighRiskPerWindow(int value) async {
    state = state.copyWith(webSearchDirectHighRiskPerWindow: value.clamp(1, 6));
    await _persist();
    _reapplyWebSearchProvider();
  }

  /// 搜索语言（如 `zh-CN`）；??= 不指定??
  Future<void> setWebSearchSearXngLanguage(String value) async {
    state = state.copyWith(
        webSearchSearXngLanguage: value.trim().isEmpty ? null : value.trim());
    await _persist();
    _reapplyWebSearchProvider();
  }

  /// 单次搜索最多返回条数（1~20）??
  Future<void> setWebSearchSearXngMaxResults(int value) async {
    state = state.copyWith(webSearchSearXngMaxResults: value.clamp(1, 20));
    await _persist();
    _reapplyWebSearchProvider();
  }

  /// 单次搜索超时（毫秒，3s~120s）??
  Future<void> setWebSearchSearXngTimeoutMs(int value) async {
    state =
        state.copyWith(webSearchSearXngTimeoutMs: value.clamp(3000, 120000));
    await _persist();
    _reapplyWebSearchProvider();
  }

  /// 按当前设置重建联网搜??provider（内容未变时复用现有实例，不会打断连接池）??
  /// 内部按 `webSearchDirectEnabled` 总开关分流：打开=端侧直连（最高优先级），
  /// 关闭=SearXNG（或未配置诊断）。
  void _reapplyWebSearchProvider() {
    try {
      applySearXNGProviderFromSettings(state);
    } catch (_) {
      // 热更新失败不影响设置本身的保存：下一轮对话构建注册表时会再试一次??
    }
  }

  /// shell 执行工具开关??
  Future<void> setAgentShellEnabled(bool value) async {
    state = state.copyWith(agentShellEnabled: value);
    await _persist();
  }

  /// python_exec 工具开关??
  Future<void> setAgentPythonEnabled(bool value) async {
    state = state.copyWith(agentPythonEnabled: value);
    await _persist();
  }

  /// 沙箱完整文件访问授权（danger-full-access 前置）??
  Future<void> setAgentFullFileAccess(bool value) async {
    state = state.copyWith(agentFullFileAccess: value);
    await _persist();
  }

  /// 长期记忆开关（默认关闭：跨会话记忆可能积累偶发错误）??
  Future<void> setAgentMemoryEnabled(bool value) async {
    state = state.copyWith(agentMemoryEnabled: value);
    await _persist();
  }

  /// 是否默认加载视觉投影器（mmproj）??
  Future<void> setAutoLoadMmproj(bool value) async {
    state = state.copyWith(autoLoadMmproj: value);
    await _persist();
  }

  /// GPU/CPU 占用率监控呈现开关??
  Future<void> setShowResourceMonitor(bool value) async {
    state = state.copyWith(showResourceMonitor: value);
    await _persist();
  }

  /// 占用率采样周期（秒，0~30?? = 仅推理时采样）??
  Future<void> setResourceSampleIntervalSec(int value) async {
    final clamped = value.clamp(0, 30);
    state = state.copyWith(resourceSampleIntervalSec: clamped);
    await _persist();
  }

  Future<void> _persist() async {
    try {
      // 分叉 #9：落盘前清洗 API key（内存态保留真钥，JSON 只存空串）。
      await _service.save(redactApiKeys(state));
    } catch (e) {
      // 持久化失败不应阻??UI 交互；内存状态已更新??
      // 记录日志便于定位（此前完全静默，失败时用户无感知）??
      debugPrint('[Settings] persist failed: $e');
    }
  }
}

final settingsServiceProvider =
    Provider<SettingsService>((ref) => SettingsService());

final settingsProvider =
    StateNotifierProvider<SettingsNotifier, InferenceSettings>((ref) {
  final service = ref.watch(settingsServiceProvider);
  return SettingsNotifier(service);
});
