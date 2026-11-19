// AppRail 高限冒烟（2026-11-16 创作工坊加条目后的生产修复钉板）：
// 14 枚条目 + 底段在裸 Column（旧实现）下矮窗口即溢出——release 里溢出
// 吞异常，用户侧观感就是「入口不见了」。中段条目区改可滚后钉三件事：
// ①矮窗口 pump 不炸溢出；②末条可滚到并点到；③bottomChildren 常驻。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:wangcai/widgets/rail/rail_scaffold.dart';

void main() {
  testWidgets('矮窗口 14 条目：无溢出、可滚到末条、底段常驻', (tester) async {
    await tester.binding.setSurfaceSize(const Size(420, 320));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var tailTaps = 0;
    Widget child(int i) => RailIconButton(
        item: RailItem(
            icon: Icons.circle_outlined,
            tooltip: '条目$i',
            onTap: () {
              if (i == 13) tailTaps++;
            }));
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Row(children: [
          AppRail(
              children: [for (var i = 0; i < 14; i++) child(i)],
              bottomChildren: [child(99)]),
          const Expanded(child: SizedBox()),
        ]),
      ),
    ));
    await tester.pump();
    final tail = find.byTooltip('条目13');
    expect(tail, findsOneWidget);
    // 中段滚到底再点（旧裸 Column 到这步必炸溢出或被裁不可点）。
    await tester.dragUntilVisible(
        tail,
        find
            .ancestor(of: tail, matching: find.byType(SingleChildScrollView))
            .first,
        const Offset(0, -60));
    await tester.tap(tail);
    expect(tailTaps, 1);
    expect(find.byTooltip('条目99'), findsOneWidget); // 底段常驻不滚走
  });
}
