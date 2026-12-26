// Intel Lunar Lake NPU+GPU verify-only 调度核心（纯状态机，不执行推理）。
//
// 这个文件刻意不接入 LocalServerInference 的单 host HTTP 路径：两个视图/两个
// 上下文必须由原生后端显式绑定，不能把两个 llama-server 当成混合推理。
// 这里只负责“可接受令牌的账务、上下文隔离和显式 GPU-only 回退”，不负责模型加载、
// KV/state 传输、采样或后端执行。
library;

enum VerifyViewKind { gpuOriginal, npuConverted }

enum VerifyContextKind { gpu, npu }

enum VerifyPhase { draft, verify, sample, transfer, fallback }

/// 一个 view 必须显式声明后端；npuConverted 不允许再声称自己是 GPU 视图。
class VerifyView {
  const VerifyView({
    required this.id,
    required this.kind,
    required this.modelPath,
    required this.precision,
  });

  final String id;
  final VerifyViewKind kind;
  final String modelPath;
  final String precision;
}

/// 两个上下文是独立 KV/state 拥有者，不共用同一份 KV。
class VerifyContext {
  const VerifyContext({
    required this.id,
    required this.kind,
    required this.contextSize,
  });

  final String id;
  final VerifyContextKind kind;
  final int contextSize;
}

class VerifyPlan {
  const VerifyPlan({required this.views, required this.contexts});

  final List<VerifyView> views;
  final List<VerifyContext> contexts;

  void validate() {
    if (views.length != 2 || contexts.length != 2) {
      throw ArgumentError('verify-only 需要且只能有两个 view 和两个 context');
    }
    if (views.map((v) => v.id).toSet().length != 2) {
      throw ArgumentError('两个 view id 必须不同');
    }
    if (!views.any((v) => v.kind == VerifyViewKind.gpuOriginal) ||
        !views.any((v) => v.kind == VerifyViewKind.npuConverted)) {
      throw ArgumentError('必须同时声明 GPU 原文件视图和 NPU 转换视图');
    }
    if (views.any((v) =>
            v.kind == VerifyViewKind.npuConverted &&
            v.precision.toUpperCase().contains('IQ'))) {
      throw ArgumentError('OpenVINO NPU 视图不支持 IQ 系列精度，必须先转换');
    }
    if (contexts.map((c) => c.id).toSet().length != 2) {
      throw ArgumentError('两个 context id 必须不同');
    }
    if (!contexts.any((c) => c.kind == VerifyContextKind.gpu) ||
        !contexts.any((c) => c.kind == VerifyContextKind.npu)) {
      throw ArgumentError('必须同时声明独立的 GPU 和 NPU context');
    }
    if (contexts.any((c) => c.contextSize <= 0)) {
      throw ArgumentError('context size 必须为正');
    }
  }
}

class VerifyStep {
  const VerifyStep({
    required this.phase,
    required this.elapsedMicros,
    this.acceptedTokens = 0,
    this.contextId,
    this.error,
  });

  final VerifyPhase phase;
  final int elapsedMicros;
  final int acceptedTokens;
  final String? contextId;
  final String? error;

  void validate() {
    if (elapsedMicros <= 0) {
      throw ArgumentError('每个步骤必须有正的 wall-clock 耗时');
    }
    if (acceptedTokens < 0) {
      throw ArgumentError('接受令牌数不能为负');
    }
    if (phase != VerifyPhase.verify && phase != VerifyPhase.fallback &&
        error != null) {
      throw ArgumentError('只有 verify/fallback 步骤可以携带错误');
    }
    if (phase == VerifyPhase.verify && error != null && acceptedTokens != 0) {
      throw ArgumentError('verify 失败步骤不能携带接受令牌');
    }
    if (phase == VerifyPhase.fallback && error == null) {
      throw ArgumentError('GPU-only fallback 必须携带失败原因');
    }
  }
}

class VerifyRunResult {
  const VerifyRunResult({
    required this.acceptedTokens,
    required this.totalElapsedMicros,
    required this.fallbackUsed,
    required this.fallbackReason,
    required this.contextsTouched,
  });

  final int acceptedTokens;
  final int totalElapsedMicros;
  final bool fallbackUsed;
  final String? fallbackReason;
  final Set<String> contextsTouched;

  /// 端到端有效速度：draft/verify/sample/transfer/fallback 全计入分母。
  double get effectiveTokensPerSecond => acceptedTokens /
      (totalElapsedMicros / 1000000.0);

  /// 纯算术门，不是真机验收；true 只表示这组输入数字超过 30 t/s。
  bool exceeds30TokensPerSecond() => effectiveTokensPerSecond > 30.0;
}

class VerifyOnlyScheduler {
  VerifyOnlyScheduler(this.plan) {
    plan.validate();
  }

  final VerifyPlan plan;
  final List<VerifyStep> _steps = <VerifyStep>[];
  final Set<String> _contextsTouched = <String>{};
  String? _fallbackReason;
  bool _verifyFailed = false;
  bool _fallbackSubmitted = false;

  /// 提交一个已由原生后端完成的步骤。调用方必须提供真实 wall-clock 耗时。
  void submit(VerifyStep step) {
    if (_fallbackSubmitted) {
      throw StateError('GPU-only fallback 后不能继续提交混合推理步骤');
    }
    if (_verifyFailed && step.phase != VerifyPhase.fallback) {
      throw StateError('verify 已失败，必须先提交显式 GPU-only fallback');
    }
    step.validate();
    if (step.contextId != null &&
        !plan.contexts.any((c) => c.id == step.contextId)) {
      throw ArgumentError('未知 context: ${step.contextId}');
    }
    if (step.phase == VerifyPhase.verify && step.error != null) {
      _fallbackReason = step.error;
      _verifyFailed = true;
    }
    if (step.phase == VerifyPhase.fallback) {
      if (_fallbackReason == null) {
        throw StateError('没有 verify 失败原因不能直接进入 GPU-only fallback');
      }
      _fallbackReason ??= step.error;
      _fallbackSubmitted = true;
    }
    _steps.add(step);
    if (step.contextId != null) _contextsTouched.add(step.contextId!);
  }

  VerifyRunResult finish() {
    var accepted = 0;
    var elapsed = 0;
    for (final step in _steps) {
      accepted += step.acceptedTokens;
      elapsed += step.elapsedMicros;
    }
    if (_steps.isEmpty) {
      throw StateError('没有步骤，不能宣称有效推理速度');
    }
    if (_fallbackReason != null && !_fallbackSubmitted) {
      throw StateError('verify 已失败但缺少显式 GPU-only fallback 步骤');
    }
    return VerifyRunResult(
      acceptedTokens: accepted,
      totalElapsedMicros: elapsed,
      fallbackUsed: _fallbackReason != null,
      fallbackReason: _fallbackReason,
      contextsTouched: Set<String>.unmodifiable(_contextsTouched),
    );
  }
}

/// 纯函数工具：供原生后端接线时复用，不产生任何性能承诺。
double effectiveTokensPerSecond({
  required int acceptedTokens,
  required int totalElapsedMicros,
}) {
  if (acceptedTokens < 0 || totalElapsedMicros <= 0) {
    throw ArgumentError('acceptedTokens 必须非负，totalElapsedMicros 必须为正');
  }
  return acceptedTokens / (totalElapsedMicros / 1000000.0);
}

// native 计时必须使用 ggml_time_ms（wall clock），不能使用 clock()。
const int kMicrosPerSecond = 1000000;
