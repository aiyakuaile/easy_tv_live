import 'package:easy_tv_live/vod/vod_layout.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<void> pumpSkeleton(WidgetTester tester, {required bool sectionRows, Size size = const Size(1920, 1080)}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              const SizedBox(height: 72),
              Expanded(child: VodSkeleton(sectionRows: sectionRows)),
            ],
          ),
        ),
      ),
    );
    await tester.pump();
  }

  double bottommostBlock(WidgetTester tester) {
    var bottom = 0.0;
    for (final element in find.byType(Container).evaluate()) {
      final box = element.renderObject;
      if (box is RenderBox && box.hasSize) {
        final rect = box.localToGlobal(Offset.zero) & box.size;
        if (rect.bottom > bottom) bottom = rect.bottom;
      }
    }
    return bottom;
  }

  testWidgets('large section skeleton fills content height', (tester) async {
    await pumpSkeleton(tester, sectionRows: true);
    expect(tester.takeException(), isNull);
    // 骨架块应延伸到画面底部附近，而不是只占上半屏。
    expect(bottommostBlock(tester), greaterThan(1000));
  });

  // 回归：内容宽约 1602 时旧骨架栏目行用 Row 拼卡片，
  // 张数向上取整后总宽超出行宽，RenderFlex 溢出 103px。
  // 现在横向 ListView 露半张，不应再溢出。
  testWidgets('section skeleton does not overflow at 1602 content width', (tester) async {
    await pumpSkeleton(tester, sectionRows: true, size: const Size(1691, 950));
    expect(tester.takeException(), isNull);
  });

  testWidgets('large grid skeleton fills content height', (tester) async {
    await pumpSkeleton(tester, sectionRows: false);
    expect(tester.takeException(), isNull);
    expect(bottommostBlock(tester), greaterThan(1000));
  });

  // 回归：大屏骨架卡内缩预留放大空间后，可用高比
  // 「海报 2:3 + 文字区」少约 2.2px，海报定高时 Column 底部溢出。
  // 海报改 Expanded 吸收差值后，各尺寸栏目/网格骨架都不应溢出。
  testWidgets('skeleton cards do not overflow bottom at large sizes', (tester) async {
    for (final size in [const Size(1920, 1080), const Size(1691, 950), const Size(1280, 720), const Size(960, 540)]) {
      for (final sectionRows in [true, false]) {
        await pumpSkeleton(tester, sectionRows: sectionRows, size: size);
        expect(tester.takeException(), isNull, reason: '$size sectionRows=$sectionRows');
      }
    }
  });
}
