/// 生曲任务进行中状态（入口①的**临时占位**，convId → 任务）。
///
/// 占位**不落库**——生成中杀 App 不留「正在生成」脏消息（imageGenJobsProvider
/// 评审定案同款纪律，ThinkingStreamCard 等既有占位全部是临时 state）。
/// 成功/失败才写最终 assistant 消息（messagesProvider 500ms 轮询自动上屏）。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

class MusicGenJob {
  final String conversationId;
  final String prompt;

  /// 本任务的时长档（秒，来自设置默认档，占位卡展示用）。
  final int duration;
  final DateTime startedAt;
  const MusicGenJob({
    required this.conversationId,
    required this.prompt,
    required this.duration,
    required this.startedAt,
  });

  /// 已进行秒数（占位卡实时刷新）。
  int elapsedSecs(DateTime now) => now.difference(startedAt).inSeconds;
}

class MusicGenJobsNotifier extends StateNotifier<Map<String, MusicGenJob>> {
  MusicGenJobsNotifier() : super(const {});

  void start(MusicGenJob job) {
    state = {...state, job.conversationId: job};
  }

  void finish(String conversationId) {
    if (!state.containsKey(conversationId)) return;
    state = {...state}..remove(conversationId);
  }
}

final musicGenJobsProvider =
    StateNotifierProvider<MusicGenJobsNotifier, Map<String, MusicGenJob>>(
        (ref) => MusicGenJobsNotifier());
