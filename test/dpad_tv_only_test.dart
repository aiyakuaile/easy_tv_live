import 'package:dpad/dpad.dart';
import 'package:easy_tv_live/widget/app_focusable.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// 回归：焦点只给 TV。非 TV（测试环境 EnvUtil.isTV() 为 false）下
/// AppFocusable 只做悬停/点按：不占焦点、不触发聚焦预览回调、
/// 方向键/回车不触发，且没有 dpad debug overlay。
void main() {
  testWidgets('非 TV 点按与悬停可用，不占焦点', (tester) async {
    final tapped = <String>[];
    final focusChanges = <bool>[];
    Widget item(String label) {
      return AppFocusable(
        autofocus: true,
        onSelect: () => tapped.add(label),
        onFocusChange: focusChanges.add,
        builder: (context, state, child) => Container(
          width: 120,
          height: 48,
          color: state.focused ? Colors.red : Colors.grey,
          child: Center(child: Text(label)),
        ),
        child: const SizedBox(width: 120, height: 48),
      );
    }

    await tester.pumpWidget(
      MaterialApp(
        home: DpadTheme(
          data: const DpadThemeData(),
          child: Scaffold(body: Column(children: [item('A'), item('B')])),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.textContaining('region:'), findsNothing);
    // autofocus 在非 TV 不生效，没有元素持有焦点。
    expect(FocusManager.instance.primaryFocus, isA<FocusScopeNode>());

    // 鼠标悬停呈现高亮（builder 的 focused 在非 TV 表示悬停）。
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: Offset.zero);
    await gesture.moveTo(tester.getCenter(find.text('B')));
    await tester.pump();
    final container = tester.widget<Container>(find.ancestor(of: find.text('B'), matching: find.byType(Container)).first);
    expect(container.color, Colors.red);

    // 点按触发，点击后仍不保留焦点。
    await tester.tap(find.text('B'));
    await tester.pump();
    expect(tapped, ['B']);
    expect(FocusManager.instance.primaryFocus, isA<FocusScopeNode>());

    // 方向键/回车不走焦点遍历，不触发任何一项。
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(tapped, ['B']);
    expect(focusChanges, isEmpty);
    expect(tester.takeException(), isNull);
  });
}
