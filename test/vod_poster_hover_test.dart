import 'package:easy_tv_live/vod/vod_layout.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('poster hover has no border or glow, only scale and lift up', (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 164,
              height: 300,
              child: VodFocusShell(
                reserveFocusScaleSpace: true,
                onTap: () {},
                child: const ColoredBox(color: VodColors.surface),
              ),
            ),
          ),
        ),
      ),
    );

    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);
    await gesture.moveTo(tester.getCenter(find.byType(VodFocusShell)));
    await tester.pumpAndSettle();

    final container = tester.widget<AnimatedContainer>(
      find.descendant(of: find.byType(VodFocusShell), matching: find.byType(AnimatedContainer)),
    );
    final decoration = container.decoration! as BoxDecoration;
    // 桌面悬停无边框（TV 焦点由飞移高亮呈现）。
    expect(decoration.border?.top.color ?? Colors.transparent, Colors.transparent);
    // 不加微光阴影。
    expect(decoration.boxShadow, isNull);
    // 只保留放大 + 向上位移（桌面大屏形态上移 8）。
    final scale = tester.widget<AnimatedScale>(find.descendant(of: find.byType(VodFocusShell), matching: find.byType(AnimatedScale)));
    expect(scale.scale, VodFocusShell.focusScale);
    final transforms = tester
        .widgetList<Transform>(find.descendant(of: find.byType(VodFocusShell), matching: find.byType(Transform)))
        .where((t) => t.transform.getTranslation().y != 0);
    expect(transforms, hasLength(1));
    expect(transforms.first.transform.getTranslation().y, -8);
    expect(tester.takeException(), isNull);
  });
}
