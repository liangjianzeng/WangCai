/// 音乐气泡播放器（docs/music-gen-integration-plan.md §5.4，2026-11-16）。
///
/// 渲染条件：assistant 消息 `audioPath != null` 且 genMeta `kind=='music'`
/// （无 genMeta 或 kind 缺失 → 走既有语音气泡渲染，向后兼容老消息——
/// `audioPath` 字段与语音回复共用，分流判据必须在 genMeta）。
///
/// 形态：▶/⏸ + 进度条 + 时间 + BPM/seed 摘要 + 折叠歌词。播放用
/// `audioplayers`（pubspec 已有，voice_service/wake_cue 同款依赖）；同一
/// 时刻只允许一路音乐（静态共享 player，切歌先停旧的——语音播报位独立，
/// 互不抢占）。
library;

import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../screens/workshop/workshop_screen.dart';
import '../services/asset_store.dart';

class MusicBubblePlayer extends StatefulWidget {
  const MusicBubblePlayer({
    super.key,
    required this.path,
    required this.meta,
  });

  /// 本地音频文件绝对路径（musicgen/YYYYMMDD/song-*.mp3）。
  final String path;

  /// genMeta JSON（kind/music 契约：lyrics/duration/seed/metas）。
  final Map<String, dynamic> meta;

  @override
  State<MusicBubblePlayer> createState() => _MusicBubblePlayerState();
}

class _MusicBubblePlayerState extends State<MusicBubblePlayer> {
  // 同一时刻只一路音乐：静态共享 player + 路径标记（切歌先停旧的；
  // toggle 时按路径判「本气泡就是当前在放的那路」走暂停/续播）。
  static AudioPlayer? _sharedPlayer;
  static String? _sharedPath;

  AudioPlayer? _player;
  bool _playing = false;
  Duration _pos = Duration.zero;
  Duration _dur = Duration.zero;
  bool _lyricsExpanded = false;
  StreamSubscription<Duration>? _posSub;
  StreamSubscription<Duration>? _durSub;
  StreamSubscription<PlayerState>? _stateSub;

  String get _lyrics => widget.meta['lyrics']?.toString() ?? '';
  int get _expectedDurationSec =>
      (widget.meta['duration'] as num?)?.toInt() ?? 0;
  Map<String, dynamic> get _metas =>
      widget.meta['metas'] is Map<String, dynamic>
          ? widget.meta['metas'] as Map<String, dynamic>
          : const {};

  @override
  void dispose() {
    _posSub?.cancel();
    _durSub?.cancel();
    _stateSub?.cancel();
    // 本气泡的实例正是共享 player → 停掉防泄漏（切走后旧实例再无引用）。
    if (_player != null && _sharedPlayer == _player) {
      _sharedPlayer = null;
      _sharedPath = null;
      _player!.dispose();
    }
    super.dispose();
  }

  Future<void> _toggle() async {
    if (_playing) {
      await _player?.pause();
      return;
    }
    // 本气泡就是共享位当前那路（暂停态）→ 直接续播。
    if (_player != null && _sharedPath == widget.path) {
      await _player!.resume();
      return;
    }
    // 换歌：停掉共享位的旧实例（含别处气泡在放的）。
    if (_sharedPlayer != null) {
      await _sharedPlayer?.stop();
      await _sharedPlayer?.dispose();
      if (identical(_player, _sharedPlayer)) _player = null;
      _sharedPlayer = null;
      _sharedPath = null;
    }
    if (_player == null) {
      final p = AudioPlayer();
      _posSub = p.onPositionChanged.listen((d) {
        if (mounted) setState(() => _pos = d);
      });
      _durSub = p.onDurationChanged.listen((d) {
        if (mounted) setState(() => _dur = d);
      });
      _stateSub = p.onPlayerStateChanged.listen((s) {
        if (mounted) setState(() => _playing = s == PlayerState.playing);
      });
      _player = p;
      _sharedPlayer = p;
      _sharedPath = widget.path;
      try {
        await p.play(DeviceFileSource(widget.path));
      } catch (_) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
              content: Text('播放失败：音频文件缺失或格式不支持',
                  style: TextStyle(color: Colors.white))));
        }
      }
      return;
    }
    await _player!.resume();
  }

  String _fmt(Duration d) {
    final m = d.inMinutes;
    final s = d.inSeconds % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final bpm = _metas['bpm'];
    final total = _dur.inSeconds > 0
        ? _dur
        : Duration(seconds: _expectedDurationSec);
    return Container(
      margin: const EdgeInsets.only(top: 2, bottom: 6),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              IconButton(
                visualDensity: VisualDensity.compact,
                iconSize: 30,
                onPressed: _toggle,
                icon: Icon(_playing ? Icons.pause_circle : Icons.play_circle,
                    color: theme.colorScheme.primary),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    LinearProgressIndicator(
                      value: total.inSeconds > 0 &&
                              _pos.inSeconds <= total.inSeconds
                          ? _pos.inSeconds / total.inSeconds
                          : 0,
                      minHeight: 4,
                      borderRadius: BorderRadius.circular(2),
                    ),
                    const SizedBox(height: 4),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(_fmt(_pos),
                            style: TextStyle(
                                fontSize: 11,
                                color: theme.colorScheme.onSurfaceVariant)),
                        Text(
                          '${total.inSeconds > 0 ? _fmt(total) : ''}'
                          '${bpm is num ? ' · BPM ${bpm.toInt()}' : ''}'
                          '${widget.meta['seed'] != null ? ' · seed ${widget.meta['seed']}' : ''}',
                          style: TextStyle(
                              fontSize: 11,
                              color: theme.colorScheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
          // 歌词折叠（genMeta.lyrics；空 = 纯器乐不渲染）。
          if (_lyrics.isNotEmpty) ...[
            InkWell(
              onTap: () =>
                  setState(() => _lyricsExpanded = !_lyricsExpanded),
              child: Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                        _lyricsExpanded
                            ? Icons.expand_less
                            : Icons.lyrics,
                        size: 15,
                        color: theme.colorScheme.onSurfaceVariant),
                    const SizedBox(width: 4),
                    Text('歌词',
                        style: TextStyle(
                            fontSize: 12,
                            color: theme.colorScheme.onSurfaceVariant)),
                  ],
                ),
              ),
            ),
            if (_lyricsExpanded)
              Padding(
                padding: const EdgeInsets.only(top: 4, left: 4),
                child: Text(
                  _lyrics,
                  style: TextStyle(
                      fontSize: 12.5,
                      height: 1.6,
                      color: theme.colorScheme.onSurfaceVariant),
                ),
              ),
          ],
          // 深链（§2.3 双向链聊天侧）：带 genMeta 参数回工坊定位画廊微调。
          Align(
            alignment: Alignment.centerRight,
            child: Consumer(builder: (context, ref, _) {
              return TextButton.icon(
                onPressed: () => WorkshopScreen.openWithAsset(
                  context,
                  AssetEntry(
                    mode: AssetMode.music,
                    path: widget.path,
                    createdAt: DateTime.now(),
                    bytes: 0,
                    sidecar: widget.meta,
                  ),
                ),
                style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8)),
                icon: const Icon(Icons.tune, size: 15),
                label: const Text('在工坊打开',
                    style: TextStyle(fontSize: 12)),
              );
            }),
          ),
        ],
      ),
    );
  }
}
