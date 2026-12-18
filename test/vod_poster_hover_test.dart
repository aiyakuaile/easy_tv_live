import 'package:easy_tv_live/vod/vod_layout.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('poster hover has no border, only scale and theme glow', (tester) async {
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
    // 桌面悬停无边框（TV 焦点框才保留主题色边框）。
    expect(decoration.border!.top.color, Colors.transparent);
    // 主题色微光保留。
    expect(decoration.boxShadow, isNotNull);
    expect(decoration.boxShadow!.first.color, VodColors.accent.withValues(alpha: 0.5));
    expect(tester.takeException(), isNull);
  });
}
