/// generate_music —— 调本地/局域网 ACE-Step 生曲（入口②·智能体工具）。
///
/// 与聊天区入口①（「/曲」前缀 → 确认卡流）共用 [MusicGenService]（单飞
/// 队列全局串行，两入口天然互斥排队）。开关语义照 weather/web_search 先例：
/// 设置关闭时接入层根本不注册，模型看不见该工具，不会幻觉调用。
///
/// [onGenerated] 回调由接入层传入（chat_provider）：把成曲以带 audioPath
/// 的 assistant 消息落库（genMeta.kind=='music' 驱动播放气泡），保证重进
/// 会话可回看（onTodosChanged 同款先例）。
///
/// **扩写纪律（方案 §5.5，照 generate_image_tool 头注释同款）**：本工具
/// **不过** /format_input 确认流——智能体回合里模型给的 prompt/lyrics 本就是
/// LLM 按工具描述写的完整稿，再套一层「扩写→等用户确认」会把自主回合
/// 卡死在人机上。确认卡流只属于入口①（口语直发场景）。直发路径内部
/// formatted=false → 服务端 release_task 自带 use_format=true 现场增强。
///
/// **互斥提示**：生曲与生图共用 16GB 显存（单卡），两服务同开必爆——
/// 服务端错峰使用（方案 §4.5 互斥矩阵）。
library;

import '../../services/music_gen_service.dart';
import '../tool_definition.dart';

ToolDefinition createGenerateMusicTool({
  required Future<MusicGenConfig> Function() configLoader,
  void Function(MusicGenResult result)? onGenerated,

  /// 测试注入口（默认 [MusicGenService.instance] 单例）。
  MusicGenService? service,
}) {
  final svc = service ?? MusicGenService.instance;
  return ToolDefinition(
    name: 'generate_music',
    isConcurrencySafe: (_) => false, // 服务端队列串行：独占执行（同 generate_image）
    timeout: const Duration(minutes: 10), // 覆盖 300s 档预算 + 排队余量
    description: '调用本地音乐生成服务（ACE-Step）写歌。当用户要求'
        '「写首歌/唱歌/配乐/生日歌/BGM」，或你的回答需要一段音乐时调用。'
        '返回本地音频路径，歌曲会自动出现在聊天区（可播放）。支持歌词'
        '（会唱）或纯器乐；默认约 2 分钟。串行排队：前面有生成任务时需等待。',
    parameters: {
      'type': 'object',
      'properties': {
        'prompt': {
          'type': 'string',
          'description': '歌曲风格描述（建议具体：曲风/乐器/情绪/人声性别，'
              '中英文均可，如「欢快的儿童生日歌，木吉他+口琴，童声」）',
        },
        'lyrics': {
          'type': 'string',
          'description': '歌词（可选；支持 [Verse]/[Chorus]/[Bridge] 结构标记，'
              '中英文均可。留空 = 纯器乐或由模型代写）',
        },
        'duration': {
          'type': 'integer',
          'description': '歌曲时长秒数（可选，30/60/120/180/300，默认 120）',
        },
        'seed': {
          'type': 'integer',
          'description': '随机种子（可选；同 seed 同参数可复现相近歌曲）',
        },
      },
      'required': ['prompt'],
    },
    execute: (args) async {
      final prompt = (args['prompt'] as String?)?.trim() ?? '';
      if (prompt.isEmpty) return ToolResult.error('缺少 prompt 参数');
      final cfg = await configLoader();
      final lyrics = (args['lyrics'] as String?)?.trim();
      final duration = args['duration'] is int ? args['duration'] as int : null;
      final seed = args['seed'] is int ? args['seed'] as int : null;
      try {
        final result = await svc.generate(
          config: cfg,
          prompt: prompt,
          lyrics: (lyrics == null || lyrics.isEmpty) ? null : lyrics,
          durationSec: duration,
          seed: seed,
        );
        onGenerated?.call(result);
        final secs = (result.ms / 1000).toStringAsFixed(1);
        final mm = result.duration ~/ 60;
        final ss = (result.duration % 60).toString().padLeft(2, '0');
        final bpm = result.metas['bpm'];
        return ToolResult(content:
            '已生成歌曲（$mm:$ss，seed ${result.seed}，$secs 秒'
            '${bpm is num ? '，BPM ${bpm.toInt()}' : ''}），已插入聊天区：\n'
            '${result.path}');
      } on MusicGenException catch (e) {
        return ToolResult.error('生曲失败：${e.message}');
      } catch (e) {
        return ToolResult.error('生曲失败：$e');
      }
    },
  );
}
