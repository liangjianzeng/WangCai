/// 出片任务进行中状态（聊天入口①的**临时占位**，convId → 任务）。
///
/// 与 imageGenJobsProvider/musicGenJobsProvider 同款纪律：占位不落库，
/// 成功/失败才写最终 assistant 消息（messagesProvider 轮询上屏）。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

class VideoGenJob {
  final String conversationId;
  final String prompt;

  /// 本任务的档位（占位卡展示用）。
  final int duration;
  final String size;
  final DateTime startedAt;
  const VideoGenJob({
    required this.conversationId,
    required this.prompt,
    required this.duration,
    required this.size,
    required this.startedAt,
  });

  /// 已进行秒数（占位卡实时刷新；分钟级任务，展示按分钟粒度即可）。
  int elapsedSecs(DateTime now) => now.difference(startedAt).inSeconds;
}

class VideoGenJobsNotifier extends StateNotifier<Map<String, VideoGenJob>> {
  VideoGenJobsNotifier() : super(const {});

  void start(VideoGenJob job) {
    state = {...state, job.conversationId: job};
  }

  void finish(String conversationId) {
    if (!state.containsKey(conversationId)) return;
    state = {...state}..remove(conversationId);
  }
}

final videoGenJobsProvider =
    StateNotifierProvider<VideoGenJobsNotifier, Map<String, VideoGenJob>>(
        (ref) => VideoGenJobsNotifier());
