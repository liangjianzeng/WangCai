import 'package:flutter_test/flutter_test.dart';
import 'package:wangcai/engine/verify_only_scheduler.dart';

VerifyPlan validPlan() => const VerifyPlan(
      views: [
        VerifyView(
          id: 'gpu-original',
          kind: VerifyViewKind.gpuOriginal,
          modelPath: r'E:\models\Qwen4-IQ3_XXS.gguf',
          precision: 'IQ3_XXS',
        ),
        VerifyView(
          id: 'npu-converted',
          kind: VerifyViewKind.npuConverted,
          modelPath: r'E:\models\Qwen4-NPU-Q4_K.gguf',
          precision: 'Q4_K',
        ),
      ],
      contexts: [
        VerifyContext(
          id: 'gpu-ctx',
          kind: VerifyContextKind.gpu,
          contextSize: 131072,
        ),
        VerifyContext(
          id: 'npu-ctx',
          kind: VerifyContextKind.npu,
          contextSize: 131072,
        ),
      ],
    );

void main() {
  group('VerifyPlan', () {
    test('接受两个独立视图和两个独立 context', () {
      final plan = validPlan();
      plan.validate();
      expect(plan.views.length, 2);
      expect(plan.contexts.length, 2);
    });

    test('NPU 视图拒绝 IQ 精度', () {
      final plan = VerifyPlan(
        views: [
          const VerifyView(
            id: 'gpu-original',
            kind: VerifyViewKind.gpuOriginal,
            modelPath: 'gpu.gguf',
            precision: 'IQ3_XXS',
          ),
          const VerifyView(
            id: 'npu-converted',
            kind: VerifyViewKind.npuConverted,
            modelPath: 'npu.gguf',
            precision: 'IQ3_XXS',
          ),
        ],
        contexts: validPlan().contexts,
      );
      expect(() => plan.validate(), throwsArgumentError);
    });

    test('拒绝两个 context 共用 id', () {
      final plan = VerifyPlan(
        views: validPlan().views,
        contexts: [
          const VerifyContext(
            id: 'same',
            kind: VerifyContextKind.gpu,
            contextSize: 1024,
          ),
          const VerifyContext(
            id: 'same',
            kind: VerifyContextKind.npu,
            contextSize: 1024,
          ),
        ],
      );
      expect(() => plan.validate(), throwsArgumentError);
    });
  });

  group('VerifyOnlyScheduler', () {
    test('R_eff 包含 draft/verify/sample/transfer 全阶段耗时', () {
      final scheduler = VerifyOnlyScheduler(validPlan());
      scheduler.submit(const VerifyStep(
        phase: VerifyPhase.draft,
        elapsedMicros: 10000,
        acceptedTokens: 0,
        contextId: 'gpu-ctx',
      ));
      scheduler.submit(const VerifyStep(
        phase: VerifyPhase.verify,
        elapsedMicros: 20000,
        acceptedTokens: 2,
        contextId: 'npu-ctx',
      ));
      scheduler.submit(const VerifyStep(
        phase: VerifyPhase.sample,
        elapsedMicros: 5000,
        acceptedTokens: 0,
      ));
      scheduler.submit(const VerifyStep(
        phase: VerifyPhase.transfer,
        elapsedMicros: 5000,
        acceptedTokens: 0,
        contextId: 'npu-ctx',
      ));
      final result = scheduler.finish();
      expect(result.acceptedTokens, 2);
      expect(result.totalElapsedMicros, 40000);
      expect(result.effectiveTokensPerSecond, closeTo(50.0, 0.001));
      expect(result.contextsTouched, {'gpu-ctx', 'npu-ctx'});
      expect(result.fallbackUsed, isFalse);
    });

    test('verify 失败必须显式 GPU-only fallback，失败阶段不计接受令牌', () {
      final scheduler = VerifyOnlyScheduler(validPlan());
      scheduler.submit(const VerifyStep(
        phase: VerifyPhase.verify,
        elapsedMicros: 10000,
        error: 'NPU operator unsupported',
        contextId: 'npu-ctx',
      ));
      expect(
        () => scheduler.finish(),
        throwsStateError,
        reason: '不能在没有 fallback 时宣称成功',
      );
      scheduler.submit(const VerifyStep(
        phase: VerifyPhase.fallback,
        elapsedMicros: 30000,
        acceptedTokens: 3,
        contextId: 'gpu-ctx',
        error: 'NPU operator unsupported; GPU-only fallback',
      ));
      final result = scheduler.finish();
      expect(result.fallbackUsed, isTrue);
      expect(result.fallbackReason, contains('NPU operator unsupported'));
      expect(result.acceptedTokens, 3);
      expect(result.totalElapsedMicros, 40000);
      expect(result.effectiveTokensPerSecond, closeTo(75.0, 0.001));
    });

    test('verify 失败后必须先 fallback，不能继续提交混合步骤', () {
      final scheduler = VerifyOnlyScheduler(validPlan());
      scheduler.submit(const VerifyStep(
        phase: VerifyPhase.verify,
        elapsedMicros: 1000,
        error: 'unsupported',
      ));
      expect(
        () => scheduler.submit(const VerifyStep(
          phase: VerifyPhase.draft,
          elapsedMicros: 1000,
          contextId: 'gpu-ctx',
        )),
        throwsStateError,
      );
    });

    test('fallback 后禁止继续提交混合步骤', () {
      final scheduler = VerifyOnlyScheduler(validPlan());
      scheduler.submit(const VerifyStep(
        phase: VerifyPhase.verify,
        elapsedMicros: 1000,
        error: 'unsupported',
      ));
      scheduler.submit(const VerifyStep(
        phase: VerifyPhase.fallback,
        elapsedMicros: 1000,
        acceptedTokens: 1,
        contextId: 'gpu-ctx',
        error: 'unsupported',
      ));
      expect(
        () => scheduler.submit(const VerifyStep(
          phase: VerifyPhase.verify,
          elapsedMicros: 1000,
          acceptedTokens: 1,
          contextId: 'npu-ctx',
        )),
        throwsStateError,
      );
    });

    test('未知 context 和零耗时步骤被拒绝', () {
      final scheduler = VerifyOnlyScheduler(validPlan());
      expect(
        () => scheduler.submit(const VerifyStep(
          phase: VerifyPhase.draft,
          elapsedMicros: 1000,
          contextId: 'missing',
        )),
        throwsArgumentError,
      );
      expect(
        () => scheduler.submit(const VerifyStep(
          phase: VerifyPhase.draft,
          elapsedMicros: 0,
        )),
        throwsArgumentError,
      );
    });

    test('空 run 不产生无穷速度或达标宣称', () {
      final scheduler = VerifyOnlyScheduler(validPlan());
      expect(() => scheduler.finish(), throwsStateError);
    });
  });

  test('纯函数拒绝非法分母', () {
    expect(
      () => effectiveTokensPerSecond(
        acceptedTokens: 1,
        totalElapsedMicros: 0,
      ),
      throwsArgumentError,
    );
  });
}
