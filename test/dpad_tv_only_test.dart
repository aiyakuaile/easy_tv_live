import 'package:dpad/dpad.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// 回归：dpad 只在 TV 启用（main.dart 非 TV 只装 DpadTheme，不装 Dpad 根）。
/// 非 TV 下 DpadFocusable 仍须可点按、可用原生焦点遍历（Tab/方向键）
/// 与回车触发，且没有 debug overlay。
void main() {
  testWidgets('非 TV（仅 DpadTheme）点按与原生键盘焦点可用', (tester) async {
    final tapped = <String>[];
    Widget item(String label, {bool autofocus = false}) {
      return DpadFocusable(
        autofocus: autofocus,
        onSelect: () => tapped.add(label),
        child: SizedBox(width: 120, height: 48, child: Center(child: Text(label))),
      );
    }

    await tester.pumpWidget(
      MaterialApp(
        home: DpadTheme(
          data: const DpadThemeData(),
          child: Scaffold(
            body: Column(children: [item('A', autofocus: true), item('B')]),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.textContaining('region:'), findsNothing);

    // 点按触发。
    await tester.tap(find.text('B'));
    await tester.pump();
    expect(tapped, ['B']);

    // 原生方向键遍历 + 回车触发（无 dpad 根接管）。
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(tapped, ['B', 'A']);
    expect(tester.takeException(), isNull);
  });
}
