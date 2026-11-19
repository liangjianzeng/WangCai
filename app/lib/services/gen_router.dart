/// RouteDecider —— 生成本身的「本地壳 ↔ API 网关」双通道路由
/// （方案 docs/prompt-expansion-plan.md v2.1 §6/§11.1）。
///
/// 与扩写来源正交：允许「扩写走本地 TE（免费）+ 成片走 API（错峰）」组合；
/// 实际路由在草稿卡与成片 sidecar 留痕（source 记 `api:<model>`）。
///
/// 决策表：
/// - `apiOnly` 档位（本地做不了的 1080p/长视频等）→ 恒 api（明码 costHint，
///   不本地空跑一轮失败降级）；
/// - 模型 `api:` 前缀 → api（与视频既有 isApiMode 口径一致）；
/// - 显式 `api`：网关已配置 → api；未配置 → localShell（reason 提示）；
/// - 显式 `localShell` → 本地；
/// - `auto`（默认）：本地已配置 → 本地（吃显存、免费、排队互斥）；
///   本地未配置且网关已配置 → api（错峰泄压阀）。
library;

enum GenRoute { localShell, api }

class RouteOutcome {
  final GenRoute route;
  final String reason;
  const RouteOutcome(this.route, this.reason);
  bool get isApi => route == GenRoute.api;
}

RouteOutcome decideRoute({
  required String route, // settings 值：auto | localShell | api
  required bool localConfigured, // 本地壳地址已配置（enabled+baseUrl 非空）
  required bool apiConfigured, // 网关地址+key 已配置
  bool apiOnly = false,
  bool modelIsApi = false,
}) {
  if (apiOnly) {
    return const RouteOutcome(GenRoute.api, '档位仅 API 可用（apiOnly）');
  }
  if (modelIsApi || route == 'api') {
    if (apiConfigured) {
      return const RouteOutcome(GenRoute.api, 'API 网关直驱');
    }
    return const RouteOutcome(GenRoute.localShell, 'API 未配置，回落本地壳');
  }
  if (route == 'localShell') {
    return const RouteOutcome(GenRoute.localShell, '钉选本地壳');
  }
  // auto
  if (localConfigured) {
    return const RouteOutcome(GenRoute.localShell, '本地就绪（auto）');
  }
  if (apiConfigured) {
    return const RouteOutcome(GenRoute.api, '本地不可用，auto 落 API（错峰泄压）');
  }
  return const RouteOutcome(GenRoute.localShell, '两侧均未配置（按本地走）');
}

/// adapter 协议族（按 provider 协议注册，不按模型名——§6.1）。
enum GenAdapterFamily {
  /// OpenAI 兼容同步单发（/v1/images/generations b64 族——与本地生图壳
  /// 同构，app 侧请求体零分叉）。
  openaiSync,

  /// 异步任务族（提交 release_task → 轮询 query_result——与音乐/视频壳
  /// 同构，app 轮询基建直接复用）。
  asyncTask,

  /// 壳私有契约（现三壳直连链路）。
  shellPrivate,
}

/// 按模态推断协议族（路由到 API 时决定网关应实现的契约面）。
GenAdapterFamily adapterFamilyFor(String modality) {
  switch (modality) {
    case 'image':
      return GenAdapterFamily.openaiSync;
    case 'music':
    case 'video':
      return GenAdapterFamily.asyncTask;
    default:
      return GenAdapterFamily.asyncTask;
  }
}
