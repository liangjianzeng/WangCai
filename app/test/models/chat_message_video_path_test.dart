// ChatMessage.videoPath 序列化往返（创作工坊视频投递的存储契约，2026-11-16）。
// toMap 落 videoPath 键 / fromMap 回读 / copyWith 透传——发布通道与重进
// 会话回看共用这条链，钉死防漂移。
import 'package:flutter_test/flutter_test.dart';

import 'package:wangcai/models/chat_message.dart';

void main() {
  test('videoPath：toMap/fromMap 往返 + copyWith 透传', () {
    final m = ChatMessage(
      id: 'wksp_1',
      conversationId: 'c1',
      role: MessageRole.assistant,
      content: '🎬 工坊出品 · 柴犬',
      videoPath: 'C:/docs/videogen/20261116/vid-1-7.mp4',
      genMeta: '{"kind":"video","seed":7}',
    );
    final map = m.toMap();
    expect(map['videoPath'], 'C:/docs/videogen/20261116/vid-1-7.mp4');
    final back = ChatMessage.fromMap(map);
    expect(back.videoPath, m.videoPath);
    expect(back.genMeta, m.genMeta);

    // copyWith 不丢 videoPath（编辑 genMeta 的链路会走它）。
    final edited = m.copyWith(content: '改文案');
    expect(edited.videoPath, m.videoPath);
  });

  test('无 videoPath 的旧消息形状不受影响（imagePath 双向不变量仍在）', () {
    final m = ChatMessage(
      id: 'm1',
      conversationId: 'c1',
      role: MessageRole.assistant,
      content: '图来了',
      imagePaths: const ['C:/a.png'],
    );
    expect(m.imagePath, 'C:/a.png');
    expect(m.videoPath, isNull);
    final back = ChatMessage.fromMap(m.toMap());
    expect(back.videoPath, isNull);
    expect(back.imagePaths, const ['C:/a.png']);
  });
}
