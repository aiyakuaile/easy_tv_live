import 'package:easy_tv_live/vod/vod_layout.dart';
import 'package:easy_tv_live/widget/focus_button.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// 回归：白框效果全仓去掉。桌面悬停（非 TV）VodChip / FocusButton
/// 无边框，只放大+微光/淡底；TV 焦点由飞移高亮呈现（测试环境非 TV）。
void main() {
  Future<void> hover(WidgetTester tester, Finder finder) async {
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);
    await gesture.moveTo(tester.getCenter(finder));
    await tester.pumpAndSettle();
  }

  testWidgets('VodChip hover has no border', (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: Center(child: VodChip(title: '源一', onTap: () {}))),
      ),
    );
    await hover(tester, find.byType(VodChip));
    final container = tester.widget<AnimatedContainer>(
      find.descendant(of: find.byType(VodChip), matching: find.byType(AnimatedContainer)),
    );
    final decoration = container.decoration! as BoxDecoration;
    expect(decoration.border?.top.color ?? Colors.transparent, Colors.transparent);
    expect(decoration.boxShadow, isNotNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('FocusButton hover has no border', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: Center(child: FocusButton(title: '1.0x', onTap: () {}))),
      ),
    );
    await hover(tester, find.byType(FocusButton));
    final container = tester.widget<AnimatedContainer>(
      find.descendant(of: find.byType(FocusButton), matching: find.byType(AnimatedContainer)),
    );
    final decoration = container.decoration! as BoxDecoration;
    expect(decoration.border?.top.color ?? Colors.transparent, Colors.transparent);
    expect(tester.takeException(), isNull);
  });
}
