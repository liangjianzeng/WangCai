/// 创作工坊状态层（docs/creation-workshop-plan.md §4.1，2026-11-16）。
///
/// 三模态页签的草稿、任务、画廊、引擎状态全在这一个 controller；
/// **生成本体只调 service**（单飞队列/取消/落盘/sidecar 都在 service），
/// controller 只管视图状态与跨页签协调（切页签不丢草稿、任务不中断）。
///
/// 聊天链纪律：本文件**零 BuildContext、零消息落库**——发送到聊天经
/// ChatNotifier.publishGeneratedAssetToChat 唯一公开入口（§2.3）。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/asset_store.dart';
import '../services/gen_config_loader.dart';
import '../services/image_gen_service.dart';
import '../services/image_prompt_rewriter.dart';
import '../services/music_gen_service.dart';
import '../services/prompt_rewrite/prompt_rewrite_bridge.dart';
import '../services/prompt_rewrite/rewrite_types.dart';
import '../services/video_gen_service.dart';
import 'chat_provider.dart';
import 'settings_provider.dart';

/// 工坊页签。
enum WorkshopTab { music, image, video }

/// 引擎芯片状态（EngineBar 消费；探测判据 §3.2——musicgen 看
/// models_initialized、imagegen 看 model_status，勿单信 health）。
class EngineStatus {
  final bool reachable;
  final bool ready; // 装载完成（models_initialized/modelStatus=ready）
  final String loadedModel;
  final String message;
  const EngineStatus({
    required this.reachable,
    required this.ready,
    this.loadedModel = '',
    this.message = '',
  });

  static const offline =
      EngineStatus(reachable: false, ready: false, message: '离线');
}

/// 页签内一次生成任务（结果卡数据源；跨页签共享列表，切页不中断）。
class WorkshopJob {
  final String id;
  final AssetMode mode;
  final String prompt;
  final int? seed;
  final DateTime startedAt;
  final int batchIndex;
  Object? result; // MusicGenResult/ImageGenResult/VideoGenResult（done 时非空）
  String? error;
  bool cancelled;
  WorkshopJob({
    required this.id,
    required this.mode,
    required this.prompt,
    this.seed,
    required this.batchIndex,
  })  : result = null,
        error = null,
        cancelled = false,
        startedAt = DateTime.now();

  bool get done => result != null;
  bool get failed => error != null && !cancelled;
  int elapsedSecs(DateTime now) => now.difference(startedAt).inSeconds;
}

/// 任意秒数 → 时长档位表最近档（LM 扩写/聊天卡/回放都可能带非档位值，
/// 直写草稿会让时长下拉 fallback 显示与实际生成参数分裂，2026-11-16）。
int nearestDurationStep(int seconds) {
  var best = kMusicGenDurations.first;
  for (final v in kMusicGenDurations) {
    if ((v - seconds).abs() < (best - seconds).abs()) best = v;
  }
  return best;
}

class MusicDraft {
  final String prompt;
  final String lyrics;
  final int duration;
  final bool thinking;
  final int steps;
  final bool seedLock;
  final int seed;
  final int batch;

  /// DiT CFG（guidance_scale，官方默认 7.0）。行业经验的质感杠杆：低=贴 prompt
  /// 但平、高=有细节但易漂；7 出厂不动（不传 = 服务端缺省，老行为零变化）。
  final double guidance;
  final MusicGenFormat? expanded;
  final bool expandedAdopted; // 采用扩写稿且之后未手改 → release 关 use_format

  /// 扩写实际用源留痕（serverNative/loadedLlm/localNpu/api；草稿卡如实标注）。
  final String expandedSource;

  /// /format_input 在飞标记（2026-11-16 「扩写异常」治理：LM 扩写一次
  /// 30~120s，无在飞反馈＝用户以为坏了→连点并发压卡→全超时）。
  final bool expanding;

  const MusicDraft({
    this.prompt = '',
    this.lyrics = '',
    this.duration = 120,
    this.thinking = true,
    this.steps = 8,
    this.seedLock = false,
    this.seed = 0,
    this.batch = 1,
    this.guidance = 7.0,
    this.expanded,
    this.expandedAdopted = false,
    this.expandedSource = '',
    this.expanding = false,
  });

  MusicDraft copyWith({
    String? prompt,
    String? lyrics,
    int? duration,
    bool? thinking,
    int? steps,
    bool? seedLock,
    int? seed,
    int? batch,
    double? guidance,
    MusicGenFormat? expanded,
    bool clearExpanded = false,
    bool? expandedAdopted,
    String? expandedSource,
    bool? expanding,
  }) =>
      MusicDraft(
        prompt: prompt ?? this.prompt,
        lyrics: lyrics ?? this.lyrics,
        duration: duration ?? this.duration,
        thinking: thinking ?? this.thinking,
        steps: steps ?? this.steps,
        seedLock: seedLock ?? this.seedLock,
        seed: seed ?? this.seed,
        batch: batch ?? this.batch,
        guidance: guidance ?? this.guidance,
        expanded: clearExpanded ? null : (expanded ?? this.expanded),
        expandedAdopted: clearExpanded ? false : (expandedAdopted ?? this.expandedAdopted),
        expandedSource:
            clearExpanded ? '' : (expandedSource ?? this.expandedSource),
        expanding: expanding ?? this.expanding,
      );
}

class ImageDraft {
  final String prompt;
  final String negative;
  final String size;
  final bool seedLock;
  final int seed;
  final int batch;
  final ImageRewriteResult? rewritten;
  final bool rewrittenAdopted;

  /// 本次扩写实际用源（chip 行「用源：…」展示；清空稿位同步清零）。
  final String rewrittenSource;

  /// 「出两版选 1」（P3，MJ /describe 同款候选并行供选）：第二次扩写落这里，
  /// 卡片双稿并排选其一采用。
  final ImageRewriteResult? rewrittenAlt;

  const ImageDraft({
    this.prompt = '',
    this.negative = '',
    this.size = '1024x1024',
    this.seedLock = false,
    this.seed = 0,
    this.batch = 1,
    this.rewritten,
    this.rewrittenAdopted = false,
    this.rewrittenSource = '',
    this.rewrittenAlt,
  });

  ImageDraft copyWith({
    String? prompt,
    String? negative,
    String? size,
    bool? seedLock,
    int? seed,
    int? batch,
    ImageRewriteResult? rewritten,
    bool clearRewritten = false,
    bool? rewrittenAdopted,
    String? rewrittenSource,
    ImageRewriteResult? rewrittenAlt,
    bool clearAlt = false,
  }) =>
      ImageDraft(
        prompt: prompt ?? this.prompt,
        negative: negative ?? this.negative,
        size: size ?? this.size,
        seedLock: seedLock ?? this.seedLock,
        seed: seed ?? this.seed,
        batch: batch ?? this.batch,
        rewritten: clearRewritten ? null : (rewritten ?? this.rewritten),
        rewrittenAdopted:
            clearRewritten ? false : (rewrittenAdopted ?? this.rewrittenAdopted),
        rewrittenSource:
            clearRewritten ? '' : (rewrittenSource ?? this.rewrittenSource),
        rewrittenAlt: clearAlt ? null : (rewrittenAlt ?? this.rewrittenAlt),
      );
}

class VideoDraft {
  final String prompt;
  final bool i2v;
  final String imagePath; // i2v 首帧（画廊选图）
  final int duration;
  final String size;
  final int fps;
  final bool seedLock;
  final int seed;

  // ---- 素材输入链条 + 扩写（prompt-expansion-plan v2.1 §4/§5）----

  /// BGM 配乐资产（画廊音乐资产；release_task bgm_path 壳端 mux）。
  final String bgmPath;
  final String bgmName;

  /// 扩写稿（scene/motion/camera 三通道 + 用源留痕）；adopted 后 prompt
  /// 已合入三通道。
  final Map<String, String>? expanded;
  final String expandedSource;
  final String expandedFailReason;
  final bool expandedAdopted;
  final bool expanding;

  const VideoDraft({
    this.prompt = '',
    this.i2v = false,
    this.imagePath = '',
    this.duration = 5,
    this.size = '832x480',
    this.fps = 24,
    this.seedLock = false,
    this.seed = 0,
    this.bgmPath = '',
    this.bgmName = '',
    this.expanded,
    this.expandedSource = '',
    this.expandedFailReason = '',
    this.expandedAdopted = false,
    this.expanding = false,
  });

  VideoDraft copyWith({
    String? prompt,
    bool? i2v,
    String? imagePath,
    bool clearImage = false,
    int? duration,
    String? size,
    int? fps,
    bool? seedLock,
    int? seed,
    String? bgmPath,
    String? bgmName,
    bool clearBgm = false,
    Map<String, String>? expanded,
    bool clearExpanded = false,
    String? expandedSource,
    String? expandedFailReason,
    bool? expandedAdopted,
    bool? expanding,
  }) =>
      VideoDraft(
        prompt: prompt ?? this.prompt,
        i2v: i2v ?? this.i2v,
        imagePath: clearImage ? '' : (imagePath ?? this.imagePath),
        duration: duration ?? this.duration,
        size: size ?? this.size,
        fps: fps ?? this.fps,
        seedLock: seedLock ?? this.seedLock,
        seed: seed ?? this.seed,
        bgmPath: clearBgm ? '' : (bgmPath ?? this.bgmPath),
        bgmName: clearBgm ? '' : (bgmName ?? this.bgmName),
        expanded: clearExpanded ? null : (expanded ?? this.expanded),
        expandedSource: clearExpanded
            ? ''
            : (expandedSource ?? this.expandedSource),
        expandedFailReason: clearExpanded
            ? ''
            : (expandedFailReason ?? this.expandedFailReason),
        expandedAdopted:
            clearExpanded ? false : (expandedAdopted ?? this.expandedAdopted),
        expanding: expanding ?? this.expanding,
      );
}

class WorkshopState {
  final WorkshopTab tab;
  final MusicDraft music;
  final ImageDraft image;
  final VideoDraft video;
  final List<WorkshopJob> jobs;
  final List<AssetEntry> gallery;
  final bool galleryLoading;
  final AssetMode? galleryFilter; // null = 全部
  final Map<AssetMode, EngineStatus> engines;
  final Set<String> compareSel; // 对比抽屉勾选（路径）
  final String? focusAssetPath; // 深链：在工坊打开定位

  /// 扩写四源可用性（模态 → 源名 → 可用；页签来源 chip 数据源，
  /// probeRewriteSources 刷新；缺键 = 未探测）。
  final Map<String, Map<String, bool>> rewriteSources;
  final bool sourcesProbing;

  /// 本机 NPU 扩展能力（无能力 → localNpu 源整档隐藏，§3.1 拍板）。
  final bool npuCapable;
  final bool localEngineLoaded;

  const WorkshopState({
    this.tab = WorkshopTab.music,
    this.music = const MusicDraft(),
    this.image = const ImageDraft(),
    this.video = const VideoDraft(),
    this.jobs = const [],
    this.gallery = const [],
    this.galleryLoading = false,
    this.galleryFilter,
    this.engines = const {},
    this.compareSel = const {},
    this.focusAssetPath,
    this.rewriteSources = const {},
    this.sourcesProbing = false,
    this.npuCapable = false,
    this.localEngineLoaded = false,
  });

  WorkshopState copyWith({
    WorkshopTab? tab,
    MusicDraft? music,
    ImageDraft? image,
    VideoDraft? video,
    List<WorkshopJob>? jobs,
    List<AssetEntry>? gallery,
    bool? galleryLoading,
    AssetMode? galleryFilter,
    bool clearFilter = false,
    Map<AssetMode, EngineStatus>? engines,
    Set<String>? compareSel,
    String? focusAssetPath,
    bool clearFocus = false,
    Map<String, Map<String, bool>>? rewriteSources,
    bool? sourcesProbing,
    bool? npuCapable,
    bool? localEngineLoaded,
  }) =>
      WorkshopState(
        tab: tab ?? this.tab,
        music: music ?? this.music,
        image: image ?? this.image,
        video: video ?? this.video,
        jobs: jobs ?? this.jobs,
        gallery: gallery ?? this.gallery,
        galleryLoading: galleryLoading ?? this.galleryLoading,
        galleryFilter: clearFilter ? null : (galleryFilter ?? this.galleryFilter),
        engines: engines ?? this.engines,
        compareSel: compareSel ?? this.compareSel,
        focusAssetPath: clearFocus ? null : (focusAssetPath ?? this.focusAssetPath),
        rewriteSources: rewriteSources ?? this.rewriteSources,
        sourcesProbing: sourcesProbing ?? this.sourcesProbing,
        npuCapable: npuCapable ?? this.npuCapable,
        localEngineLoaded: localEngineLoaded ?? this.localEngineLoaded,
      );

  int runningCount(AssetMode mode) => jobs
      .where((j) => j.mode == mode && !j.done && !j.failed && !j.cancelled)
      .length;
}

final assetStoreProvider = Provider<AssetStore>((ref) => AssetStore());

final workshopProvider =
    StateNotifierProvider<WorkshopController, WorkshopState>(
        (ref) => WorkshopController(ref));

class WorkshopController extends StateNotifier<WorkshopState> {
  WorkshopController(this._ref) : super(const WorkshopState());

  final Ref _ref;

  // ------------------------------------------------------------------ 页签/草稿

  void switchTab(WorkshopTab tab) => state = state.copyWith(tab: tab);

  void updateMusic(MusicDraft Function(MusicDraft) f) =>
      state = state.copyWith(music: f(state.music));

  void updateImage(ImageDraft Function(ImageDraft) f) =>
      state = state.copyWith(image: f(state.image));

  void updateVideo(VideoDraft Function(VideoDraft) f) =>
      state = state.copyWith(video: f(state.video));

  /// 用户手改描述/歌词 → 撤「已采用扩写稿」标记（release 交服务端现场增强）。
  void musicEdited({String? prompt, String? lyrics}) =>
      state = state.copyWith(
          music: state.music.copyWith(
              prompt: prompt, lyrics: lyrics, expandedAdopted: false));

  void imageEdited({String? prompt}) => state = state.copyWith(
      image: state.image.copyWith(prompt: prompt, rewrittenAdopted: false));

  // ------------------------------------------------------------------ 扩写回路
  // 统一四源链（prompt-expansion-plan v2.1）：RewriteBridge 组装策略
  // （serverNative/loadedLlm/localNpu/api，页签可钉源），任何失败折叠为
  // 直通稿永不阻塞。来源 chip 的可用性探测与 rewrite 同一实现。

  /// 页签来源 chip 数据源：探测某模态四源可用性（进页签/切源时刷新）。
  Future<void> probeRewriteSources(String modality) async {
    state = state.copyWith(sourcesProbing: true);
    try {
      final probed = await RewriteBridge.probeSources(_ref, modality);
      if (!mounted) return;
      final map = <String, Map<String, bool>>{...state.rewriteSources};
      map[modality] = {for (final e in probed.sources.entries) e.key.name: e.value};
      state = state.copyWith(
          rewriteSources: map,
          sourcesProbing: false,
          npuCapable: probed.npuCapable,
          localEngineLoaded: probed.localLoaded);
    } catch (_) {
      if (!mounted) return;
      state = state.copyWith(sourcesProbing: false);
    }
  }

  /// 音乐扩写：统一链（默认 serverNative=:8900 /format_input，失败顺链
  /// loadedLlm/localNpu/api）。在飞置 expanding（UI 转圈+禁键防并发压卡，
  /// 2026-11-16；service.format 永不抛纪律经 bridge deps 保留）。
  Future<void> expandMusic() async {
    final d = state.music;
    if (d.prompt.trim().isEmpty || d.expanding) return;
    state = state.copyWith(music: state.music.copyWith(expanding: true));
    try {
      final outcome = await RewriteBridge.rewrite(_ref,
          modality: 'music',
          req: RewriteChannelRequest(
            modality: 'music',
            channels: {
              'caption': d.prompt.trim(),
              if (d.lyrics.trim().isNotEmpty) 'lyrics': d.lyrics.trim(),
            },
            params: {'duration': d.duration},
          ));
      final MusicGenFormat f;
      final String usedSource;
      if (!outcome.failed && outcome.source.isNotEmpty) {
        f = RewriteBridge.toMusicFormat(outcome, d.prompt.trim());
        usedSource = outcome.source;
      } else {
        f = MusicGenFormat(
            prompt: '',
            lyrics: '',
            failed: true,
            original: d.prompt,
            failReason:
                outcome.failReason.isEmpty ? '扩写失败' : outcome.failReason);
        usedSource = '';
      }
      // 在飞期间用户可能又动了草稿——只回写扩写位，不碰别的字段。
      state = state.copyWith(
          music: state.music
              .copyWith(expanded: f, expandedSource: usedSource, expanding: false));
    } catch (_) {
      // 最后防线（bridge 纪律是永不抛），也绝不让 expanding 卡死转圈。
      state = state.copyWith(
          music: state.music.copyWith(
              expanded: MusicGenFormat(
                  prompt: '', lyrics: '', failed: true, original: d.prompt,
                  failReason: '扩写发起失败'),
              expanding: false));
    }
  }

  /// 采用扩写稿（风格+歌词写入草稿；formatted 语义对齐确认卡「未改动」判定）。
  /// LM 回的 duration 是任意秒数（实测 104/134），而时长下拉只有档位表——
  /// 取最近档收编，杜绝「下拉显示 30s 实际生成 104s」的表里分裂（2026-11-16）。
  void adoptMusicExpansion() {
    final e = state.music.expanded;
    if (e == null || e.failed || e.prompt.isEmpty) return;
    int duration = state.music.duration;
    final ed = e.duration;
    if (ed != null && ed > 0) duration = nearestDurationStep(ed);
    // LM 常把口语短提示判成器乐（实测两条中文 prompt 都回 [Instrumental]）
    // ——用户明明有歌词时，绝不让器乐标记覆盖掉他写的词。
    final adoptLyrics = (e.lyrics.trim() == '[Instrumental]' &&
            state.music.lyrics.trim().isNotEmpty)
        ? state.music.lyrics
        : e.lyrics;
    state = state.copyWith(
        music: state.music.copyWith(
            prompt: e.prompt, lyrics: adoptLyrics, duration: duration,
            expandedAdopted: true));
  }

  /// 图像扩写：统一链（loadedLlm :8899 TE 默认，顺链 localNpu/api）；
  /// 失败 failed=true，UI 提示「直发即可」（与聊天确认卡降级纪律同源，
  /// 工坊不阻塞）。用户没填负面词时顺带预填扩写产出的 negative。
  Future<void> rewriteImage() async {
    final d = state.image;
    if (d.prompt.trim().isEmpty) return;
    final outcome = await RewriteBridge.rewrite(_ref,
        modality: 'image',
        req: RewriteChannelRequest(
          modality: 'image',
          channels: {
            'description': d.prompt.trim(),
            if (d.negative.trim().isNotEmpty) 'negative': d.negative.trim(),
          },
        ));
    ImageRewriteResult r;
    String usedSource = '';
    String? prefillNegative;
    if (!outcome.failed && outcome.source.isNotEmpty) {
      final desc = outcome.channels['description']?.trim() ?? '';
      r = desc.isEmpty
          ? ImageRewriteResult(
              original: d.prompt.trim(), rewritten: '', failed: true)
          : ImageRewriteResult(
              original: d.prompt.trim(), rewritten: desc, failed: false);
      usedSource = outcome.source;
      if (d.negative.trim().isEmpty) {
        final neg = outcome.channels['negative']?.trim() ?? '';
        if (neg.isNotEmpty) prefillNegative = neg;
      }
    } else {
      r = ImageRewriteResult(
          original: d.prompt.trim(), rewritten: '', failed: true);
    }
    state = state.copyWith(
        image: state.image.copyWith(
            rewritten: r,
            rewrittenSource: usedSource,
            clearAlt: true,
            negative: prefillNegative));
  }

  /// 「出两版选 1」（P3，MJ /describe 候选并排）：再扩一版落 alt 位。
  Future<void> rewriteImageAlt() async {
    final d = state.image;
    if (d.prompt.trim().isEmpty) return;
    final outcome = await RewriteBridge.rewrite(_ref,
        modality: 'image',
        req: RewriteChannelRequest(
          modality: 'image',
          channels: {
            'description': d.prompt.trim(),
            if (d.negative.trim().isNotEmpty) 'negative': d.negative.trim(),
          },
        ));
    if (!outcome.failed && outcome.source.isNotEmpty) {
      final desc = outcome.channels['description']?.trim() ?? '';
      if (desc.isNotEmpty) {
        state = state.copyWith(
            image: state.image.copyWith(
                rewrittenAlt: ImageRewriteResult(
                    original: d.prompt.trim(),
                    rewritten: desc,
                    failed: false)));
      }
    }
  }

  void adoptImageRewrite({bool useAlt = false}) {
    final r = useAlt ? state.image.rewrittenAlt : state.image.rewritten;
    if (r == null || r.failed || r.rewritten.isEmpty) return;
    state = state.copyWith(
        image: state.image.copyWith(
            prompt: r.rewritten, rewrittenAdopted: true));
  }

  /// 视频扩写（v2.1 新增——此前原话直进 release）：scene/motion/camera
  /// 三通道，i2v 主体不改（机检 verbatim 包含，模板层强制）。
  Future<void> expandVideo() async {
    final d = state.video;
    if (d.prompt.trim().isEmpty || d.expanding) return;
    state = state.copyWith(video: state.video.copyWith(expanding: true));
    try {
      final outcome = await RewriteBridge.rewrite(_ref,
          modality: 'video',
          req: RewriteChannelRequest(
            modality: 'video',
            channels: {'scene': d.prompt.trim()},
            params: {'i2v': d.i2v, 'duration': d.duration},
          ));
      if (!mounted) return;
      if (!outcome.failed && outcome.source.isNotEmpty) {
        state = state.copyWith(
            video: state.video.copyWith(
                expanded: {
                  'scene': outcome.channels['scene'] ?? d.prompt.trim(),
                  'motion': outcome.channels['motion'] ?? '',
                  'camera': outcome.channels['camera'] ?? '',
                },
                expandedSource: outcome.source,
                expandedFailReason: '',
                expandedAdopted: false,
                expanding: false));
      } else {
        state = state.copyWith(
            video: state.video.copyWith(
                clearExpanded: true,
                expandedFailReason: outcome.failReason.isEmpty
                    ? '扩写失败（原话直发即可）'
                    : outcome.failReason,
                expanding: false));
      }
    } catch (_) {
      if (!mounted) return;
      state = state.copyWith(video: state.video.copyWith(expanding: false));
    }
  }

  /// 采用视频扩写稿：三通道合成 prompt（scene，motion，camera 拼接）。
  void adoptVideoExpansion() {
    final e = state.video.expanded;
    if (e == null || e.isEmpty) return;
    final parts = [
      e['scene']?.trim() ?? '',
      e['motion']?.trim() ?? '',
      e['camera']?.trim() ?? '',
    ].where((s) => s.isNotEmpty).join('，');
    if (parts.isEmpty) return;
    state = state.copyWith(
        video: state.video.copyWith(prompt: parts, expandedAdopted: true));
  }

  void videoEdited({String? prompt}) => state = state.copyWith(
      video: state.video.copyWith(prompt: prompt, expandedAdopted: false));

  // ------------------------------------------------------------------ 素材输入链条（v2.1 §5）

  /// 图像资产 → i2v 首帧（画廊卡「用作视频首帧」/资产选择器共用）。
  void useAsFirstFrame(AssetEntry a) {
    state = state.copyWith(
        tab: WorkshopTab.video,
        video: state.video.copyWith(i2v: true, imagePath: a.path));
  }

  /// 音乐资产 → 视频 BGM（画廊卡「用作视频配乐」；壳端 ffmpeg mux）。
  void useAsBgm(AssetEntry a) {
    state = state.copyWith(
        tab: WorkshopTab.video,
        video: state.video.copyWith(bgmPath: a.path, bgmName: a.name));
  }

  /// 资产被成片引用数（lineage；删除提示数据源，§5.2）。
  Future<int> referenceCount(String path) async {
    try {
      return await _ref.read(assetStoreProvider).countReferences(path);
    } catch (_) {
      return 0;
    }
  }

  /// MV 自动分镜（P3）：以母乐 caption 为风格基底，逐段挂景别/叙事位提示，
  /// 走同一条四源扩写链（scene/motion/camera）。单段失败 = 该段基底直通
  /// （永不抛纪律），向导侧仍可手改。
  Future<List<String>> autoShotList(AssetEntry musicAsset, int count) async {
    const shotHints = [
      '开场远景空镜，交代环境氛围',
      '主角近景，情绪引入',
      '场景切换，节奏感画面',
      '特写细节，光影强调',
      '运动跟拍，动感构图',
      '群像/大场面，情绪推进',
      '抒情慢镜，柔光氛围',
      '高潮快切蒙太奇',
      '转折对比画面',
      '安静喘息段落，留白构图',
      '呼应开场的场景再现',
      '结尾定格渐暗，收束感',
    ];
    final base = musicAsset.prompt.trim().isNotEmpty
        ? musicAsset.prompt.trim()
        : musicAsset.name;
    final out = <String>[];
    for (var i = 0; i < count; i++) {
      final hint = shotHints[i % shotHints.length];
      final seed = '$base，$hint';
      try {
        final outcome = await RewriteBridge.rewrite(_ref,
            modality: 'video',
            req: RewriteChannelRequest(
              modality: 'video',
              channels: {'scene': seed},
              params: {'i2v': false, 'duration': 5},
            ));
        if (outcome.failed) {
          out.add(seed);
          continue;
        }
        final parts = [
          outcome.channels['scene'] ?? seed,
          outcome.channels['motion'] ?? '',
          outcome.channels['camera'] ?? '',
        ].where((x) => x.trim().isNotEmpty).join('，');
        out.add(parts.isEmpty ? seed : parts);
      } catch (_) {
        out.add(seed);
      }
    }
    return out;
  }

  /// MV 成片（§5.1/§11.2 拍板：默认精选段；整歌由向导侧明示耗时后传入）。
  /// 队列纪律：逐段 release_task（service 单飞队列串行 + 互斥账不变），
  /// 全部完成后壳端 /assemble concat+mux；已完成片段留盘（幂等续跑面）。
  Future<void> generateMv({
    required AssetEntry musicAsset,
    required List<String> segmentPrompts,
    String size = '832x480',
    int fps = 24,
    int duration = 5,
  }) async {
    if (segmentPrompts.isEmpty) return;
    final s = _ref.read(settingsProvider);
    final cfg = await loadVideoGenConfig(_ref);
    final job = WorkshopJob(
      id: 'wjmv_${DateTime.now().millisecondsSinceEpoch}',
      mode: AssetMode.video,
      prompt: 'MV · ${musicAsset.name}',
      batchIndex: 1,
    );
    _appendJobs([job]);
    try {
      final clipPaths = <String>[];
      for (final seg in segmentPrompts) {
        if (seg.trim().isEmpty) continue;
        final r = await VideoGenService.instance.generate(
          config: cfg,
          prompt: seg.trim(),
          durationSec: duration,
          size: size,
          fps: fps,
          source: 'mv',
        );
        clipPaths.add(r.path);
      }
      if (clipPaths.isEmpty) {
        throw VideoGenException(VideoGenErrorKind.decode, '无有效片段');
      }
      final finalCut = await VideoGenService.instance.assemble(
        config: cfg,
        clipPaths: clipPaths,
        bgmPath: musicAsset.path,
        fadeSec: s.videoBgmFadeSec,
        prompt: 'MV · ${musicAsset.name}',
        source: 'mv',
      );
      _finishJob(job.id, result: finalCut);
      if (routeForModality(s, 'video').isApi) {
        unawaited(_ref.read(settingsProvider.notifier).recordApiGen('video'));
      }
    } on VideoGenException catch (e) {
      _finishJob(job.id,
          error: e.message, cancelled: e.kind == VideoGenErrorKind.cancelled);
    } catch (e) {
      _finishJob(job.id, error: '$e');
    }
    unawaited(refreshGallery());
  }

  // ------------------------------------------------------------------ 生成

  /// 音乐批量：N 首排队（service 单飞队列天然串行），seed 锁定时逐首 +i
  /// 便于横向对比同 seed 家族；不锁定 = 各首独立随机。
  Future<void> generateMusic() async {
    final d = state.music;
    if (d.prompt.trim().isEmpty) return;
    final s = _ref.read(settingsProvider);
    final route = routeForModality(s, 'music');
    final cfg = await loadMusicGenConfig(_ref);
    final n = d.batch.clamp(1, 4);
    final count = state.runningCount(AssetMode.music);
    if (count >= n) return; // 本批全在飞（UI 已置灰，双保险）
    final jobs = <WorkshopJob>[];
    for (var i = 0; i < n; i++) {
      final job = WorkshopJob(
        id: 'wjm_${DateTime.now().millisecondsSinceEpoch}_$i',
        mode: AssetMode.music,
        prompt: d.prompt.trim(),
        seed: d.seedLock ? d.seed + i : null,
        batchIndex: i + 1,
      );
      jobs.add(job);
    }
    _appendJobs(jobs);
    var anySuccess = false;
    for (var i = 0; i < n; i++) {
      final job = jobs[i];
      try {
        final r = await MusicGenService.instance.generate(
          config: cfg,
          prompt: d.prompt.trim(),
          lyrics: d.lyrics.trim().isEmpty ? null : d.lyrics.trim(),
          durationSec: d.duration,
          seed: job.seed,
          thinking: d.thinking,
          steps: d.steps,
          formatted: d.expandedAdopted,
          // 采用扩写稿 → 其 metas（bpm/key/拍号/人声语言）随 release 下发
          conditioning: d.expandedAdopted ? d.expanded : null,
          // CFG 偏离官方默认才下发（7.0 = 不传，行为与旧版逐字节一致）
          guidanceScale: d.guidance == 7.0 ? null : d.guidance,
          source: route.isApi ? 'api' : 'workshop',
        );
        _finishJob(job.id, result: r);
        anySuccess = true;
      } on MusicGenException catch (e) {
        _finishJob(job.id,
            error: e.message, cancelled: e.kind == MusicGenErrorKind.cancelled);
      } catch (e) {
        _finishJob(job.id, error: '$e');
      }
    }
    if (route.isApi && anySuccess) {
      unawaited(_ref.read(settingsProvider.notifier).recordApiGen('music'));
    }
    unawaited(refreshGallery());
  }

  Future<void> generateImage() async {
    final d = state.image;
    if (d.prompt.trim().isEmpty) return;
    final s = _ref.read(settingsProvider);
    final route = routeForModality(s, 'image');
    final cfg = await loadImageGenConfig(_ref);
    final job = WorkshopJob(
      id: 'wji_${DateTime.now().millisecondsSinceEpoch}',
      mode: AssetMode.image,
      prompt: d.prompt.trim(),
      seed: d.seedLock ? d.seed : null,
      batchIndex: 1,
    );
    _appendJobs([job]);
    try {
      final r = await ImageGenService.instance.generate(
        config: cfg,
        prompt: d.prompt.trim(),
        size: d.size,
        negative: d.negative.trim().isEmpty ? null : d.negative.trim(),
        seed: job.seed,
        n: d.batch.clamp(1, 4),
        source: route.isApi ? 'api' : 'workshop',
      );
      _finishJob(job.id, result: r);
      if (route.isApi) {
        unawaited(_ref.read(settingsProvider.notifier).recordApiGen('image'));
      }
    } on ImageGenException catch (e) {
      _finishJob(job.id,
          error: e.message, cancelled: e.kind == ImageGenErrorKind.cancelled);
    } catch (e) {
      _finishJob(job.id, error: '$e');
    }
    unawaited(refreshGallery());
  }

  Future<void> generateVideo() async {
    final d = state.video;
    if (d.prompt.trim().isEmpty) return;
    if (d.i2v && d.imagePath.isEmpty) return;
    final s = _ref.read(settingsProvider);
    final route = routeForModality(s, 'video');
    final cfg = await loadVideoGenConfig(_ref);
    final job = WorkshopJob(
      id: 'wjv_${DateTime.now().millisecondsSinceEpoch}',
      mode: AssetMode.video,
      prompt: d.prompt.trim(),
      seed: d.seedLock ? d.seed : null,
      batchIndex: 1,
    );
    _appendJobs([job]);
    final hasBgm = d.bgmPath.trim().isNotEmpty;
    final parents = <Map<String, String>>[
      if (d.i2v && d.imagePath.trim().isNotEmpty)
        {'path': d.imagePath.trim(), 'role': 'firstFrame'},
      if (hasBgm) {'path': d.bgmPath.trim(), 'role': 'bgm'},
    ];
    try {
      final r = await VideoGenService.instance.generate(
        config: cfg,
        prompt: d.prompt.trim(),
        imagePath: d.i2v ? d.imagePath : null,
        durationSec: d.duration,
        size: d.size,
        fps: d.fps,
        seed: job.seed,
        source: route.isApi ? 'api' : 'workshop',
        bgmPath: hasBgm ? d.bgmPath.trim() : null,
        parents: parents.isEmpty ? null : parents,
      );
      _finishJob(job.id, result: r);
      if (route.isApi) {
        unawaited(_ref.read(settingsProvider.notifier).recordApiGen('video'));
      }
    } on VideoGenException catch (e) {
      _finishJob(job.id,
          error: e.message, cancelled: e.kind == VideoGenErrorKind.cancelled);
    } catch (e) {
      _finishJob(job.id, error: '$e');
    }
    unawaited(refreshGallery());
  }

  /// 取消某模态在飞任务（掐当前；队列中后续自然完成被丢弃——service 语义）。
  void cancel(AssetMode mode) {
    switch (mode) {
      case AssetMode.music:
        MusicGenService.instance.cancelActive();
      case AssetMode.image:
        ImageGenService.instance.cancelActive();
      case AssetMode.video:
        VideoGenService.instance.cancelActive();
    }
  }

  void _appendJobs(List<WorkshopJob> jobs) =>
      state = state.copyWith(jobs: [...jobs, ...state.jobs].take(40).toList());

  void _finishJob(String id, {Object? result, String? error, bool cancelled = false}) {
    final jobs = [
      for (final j in state.jobs)
        if (j.id == id)
          (j
            ..result = result
            ..error = error
            ..cancelled = cancelled)
        else
          j,
    ];
    state = state.copyWith(jobs: jobs);
  }

  // ------------------------------------------------------------------ 画廊/回放/桥

  Future<void> refreshGallery() async {
    state = state.copyWith(galleryLoading: true);
    try {
      final store = _ref.read(assetStoreProvider);
      final all = await store.scanAll();
      if (!mounted) return; // 异步续写守卫（dispose 后 scan 才回是常态）。
      final f = state.galleryFilter;
      state = state.copyWith(
          gallery: f == null ? all : all.where((a) => a.mode == f).toList(),
          galleryLoading: false);
    } catch (_) {
      if (!mounted) return;
      state = state.copyWith(galleryLoading: false);
    }
  }

  void setGalleryFilter(AssetMode? mode) {
    state = state.copyWith(galleryFilter: mode, clearFilter: mode == null);
    unawaited(refreshGallery());
  }

  Future<void> toggleFavorite(AssetEntry a) async {
    await _ref.read(assetStoreProvider).toggleFavorite(a.path);
    await refreshGallery();
  }

  /// 删除资产（2026-11-16 用户「历史生成素材允许删除，删除提示确认即可」——
  /// 确认框在 UI 层，这里只管删盘+收状态）。成功：画廊移除、对比选中与深链
  /// 定位同步清掉；失败（文件被占用/权限）返回 false 交 UI 提示，状态不动。
  Future<bool> deleteAsset(AssetEntry a) async {
    try {
      await _ref.read(assetStoreProvider).deleteAsset(a);
    } catch (_) {
      return false;
    }
    final gallery = state.gallery.where((x) => x.path != a.path).toList();
    final sel = {...state.compareSel}..remove(a.path);
    state = state.copyWith(
        gallery: gallery,
        compareSel: sel,
        clearFocus: state.focusAssetPath == a.path);
    return true;
  }

  Future<void> touchOpened(AssetEntry a) async {
    await _ref.read(assetStoreProvider).touchOpened(a.path);
  }

  /// 参数回放（A/B 实战「微调控」产品化）：sidecar 回填对应页签草稿并切页。
  bool replayAsset(AssetEntry a) {
    if (!a.replayable) return false;
    final p = a.params;
    switch (a.mode) {
      case AssetMode.music:
        state = state.copyWith(
          tab: WorkshopTab.music,
          music: state.music.copyWith(
            prompt: a.prompt,
            lyrics: a.sidecar?['lyrics']?.toString() ?? state.music.lyrics,
            duration: p['duration'] is num
                ? nearestDurationStep((p['duration'] as num).toInt())
                : state.music.duration,
            thinking: p['thinking'] as bool? ?? state.music.thinking,
            steps: (p['steps'] as num?)?.toInt() ?? state.music.steps,
            seedLock: true,
            seed: (p['seed'] as num?)?.toInt() ?? state.music.seed,
            clearExpanded: true,
            expanding: false, // 回放即重置上下文（在飞的扩写回来也只落旧位）
          ),
        );
      case AssetMode.image:
        state = state.copyWith(
          tab: WorkshopTab.image,
          image: state.image.copyWith(
            prompt: a.prompt,
            negative: p['negative']?.toString() ?? state.image.negative,
            size: p['size']?.toString() ?? state.image.size,
            seedLock: true,
            seed: (p['seed'] as num?)?.toInt() ?? state.image.seed,
            clearRewritten: true,
          ),
        );
      case AssetMode.video:
        state = state.copyWith(
          tab: WorkshopTab.video,
          video: state.video.copyWith(
            prompt: a.prompt,
            duration: (p['duration'] as num?)?.toInt() ?? state.video.duration,
            size: p['size']?.toString() ?? state.video.size,
            fps: (p['fps'] as num?)?.toInt() ?? state.video.fps,
            seedLock: true,
            seed: (p['seed'] as num?)?.toInt() ?? state.video.seed,
            imagePath: p['image']?.toString(),
            i2v: (p['image']?.toString().isNotEmpty ?? false),
            // 素材链回填（§5.2：parents/image/bgm 一并复原——MV/BGM 复跑同配方）。
            bgmPath: p['bgm']?.toString() ?? '',
            bgmName: p['bgm']?.toString().isNotEmpty == true
                ? p['bgm'].toString().split(RegExp(r'[\\/]')).last
                : '',
            clearBgm: !(p['bgm']?.toString().isNotEmpty ?? false),
            clearExpanded: true,
          ),
        );
    }
    return true;
  }

  /// 深链入口（聊天气泡「在工坊打开」）：切到对应页签 + 画廊定位 + 回放参数。
  void focusAsset(AssetEntry a) {
    final tab = switch (a.mode) {
      AssetMode.music => WorkshopTab.music,
      AssetMode.image => WorkshopTab.image,
      AssetMode.video => WorkshopTab.video,
    };
    state = state.copyWith(
        tab: tab, focusAssetPath: a.path, galleryFilter: a.mode);
    unawaited(touchOpened(a));
    replayAsset(a);
  }

  /// 发送到聊天（§2.3 唯一落库通道 = ChatNotifier 公开入口）。
  /// 目标会话：当前打开的会话；没有则新建「创作工坊」会话。
  Future<String> sendToChat(AssetEntry a) async {
    final chat = _ref.read(chatNotifierProvider.notifier);
    var conversationId = _ref.read(currentConversationIdProvider);
    if (conversationId == null || conversationId.isEmpty) {
      await _ref.read(conversationsProvider.notifier).create(title: '创作工坊');
      final list = _ref.read(conversationsProvider);
      conversationId = list.isNotEmpty ? list.first.id : '';
      if (conversationId.isEmpty) return '';
    }
    final text = switch (a.mode) {
      AssetMode.music => '🎵 工坊出品 · ${a.prompt}',
      AssetMode.image => '🎨 工坊出品 · ${a.prompt}',
      AssetMode.video => '🎬 工坊出品 · ${a.prompt}',
    };
    String? genMeta;
    if (a.sidecar != null) genMeta = _workshopGenMeta(a);
    await chat.publishGeneratedAssetToChat(
      conversationId,
      text: text,
      audioPath: a.mode == AssetMode.music ? a.path : null,
      imagePaths: a.mode == AssetMode.image ? [a.path] : null,
      videoPath: a.mode == AssetMode.video ? a.path : null,
      genMetaJson: genMeta,
    );
    return conversationId;
  }

  /// sidecar → genMeta（音乐 kind=music 复用气泡契约；图像无 kind；
  /// 视频 kind=video 由气泡渲染层处理）。
  String _workshopGenMeta(AssetEntry a) {
    final base = Map<String, dynamic>.from(a.sidecar!);
    if (a.mode == AssetMode.music) base['kind'] = 'music';
    if (a.mode == AssetMode.video) base['kind'] = 'video';
    try {
      return jsonEncode(base);
    } catch (_) {
      return '{}';
    }
  }

  void toggleCompare(String path) {
    final sel = {...state.compareSel};
    if (!sel.remove(path) && sel.length < 4) sel.add(path);
    state = state.copyWith(compareSel: sel);
  }

  void clearCompare() => state = state.copyWith(compareSel: const {});

  // ------------------------------------------------------------------ 引擎条

  /// 探测三引擎（EngineBar 10s 轮询调；离屏停表由 widget 侧 Timer 管）。
  Future<void> probeEngines() async {
    final s = _ref.read(settingsProvider);
    final engines = <AssetMode, EngineStatus>{};
    // 音乐（:8900，/health + models_initialized——勿单信 status，§3.2）。
    if (s.musicGenEnabled) {
      final cfg = await loadMusicGenConfig(_ref);
      final h = await MusicGenService.instance.checkHealth(cfg);
      engines[AssetMode.music] = EngineStatus(
        reachable: h.reachable,
        ready: h.reachable && (h.modelsInitialized ?? true),
        loadedModel: h.loadedModel,
        message: h.message,
      );
    } else {
      engines[AssetMode.music] = EngineStatus.offline;
    }
    // 图像（:8899，/api/health model_status）。
    if (s.imageGenEnabled) {
      final cfg = await loadImageGenConfig(_ref);
      final h = await ImageGenService.instance.checkHealth(cfg);
      engines[AssetMode.image] = EngineStatus(
        reachable: h.reachable,
        ready: h.reachable && !h.loading,
        message: h.message,
      );
    } else {
      engines[AssetMode.image] = EngineStatus.offline;
    }
    // 视频（:8901，musicgen 同形状）。
    if (s.workshopVideoEnabled) {
      final cfg = await loadVideoGenConfig(_ref);
      final h = await VideoGenService.instance.checkHealth(cfg);
      engines[AssetMode.video] = EngineStatus(
        reachable: h.reachable,
        ready: h.reachable && (h.modelsInitialized ?? true),
        loadedModel: h.loadedModel,
        message: h.message,
      );
    } else {
      engines[AssetMode.video] = EngineStatus.offline;
    }
    if (!mounted) return;
    state = state.copyWith(engines: engines);
  }

  /// 互斥预警：16GB 单卡 ≥2 引擎在线（imagegen 13.9G/musicgen ~6.2G/videogen
  /// 快档 ~8G——README 互斥矩阵的 UI 化，§3.2）。
  bool get mutualExclusionWarn =>
      state.engines.values.where((e) => e.reachable).length >= 2;
}
