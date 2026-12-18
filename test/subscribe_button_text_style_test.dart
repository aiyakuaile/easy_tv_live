import 'package:easy_tv_live/entity/sub_scribe_model.dart';
import 'package:easy_tv_live/generated/l10n.dart';
import 'package:easy_tv_live/widget/focus_card.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// 回归：订阅卡「使用中」切换时按钮 emphasized 样式翻转，
/// Material 内部 AnimatedDefaultTextStyle 插值两端 inherit 必须一致，
/// 否则报 "Failed to interpolate TextStyles with different inherit values"
/// （material_ui 的 labelLarge 是 inherit:false）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await S.load(const Locale('zh', 'CN'));
  });

  testWidgets('FocusCard 使用中切换不报 TextStyle inherit 插值错误', (tester) async {
    Widget app(bool active) {
      return MaterialApp(
        theme: ThemeData(brightness: Brightness.dark),
        home: Scaffold(
          body: FocusCard(
            model: SubScribeModel(time: '2026-12-18', link: 'https://example.com/live.m3u'),
            active: active,
            onDelete: () {},
            onUse: () {},
          ),
        ),
      );
    }

    await tester.pumpWidget(app(false));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // 非使用中 -> 使用中：emphasized 翻转，触发按钮文字样式动画插值。
    await tester.pumpWidget(app(true));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // 使用中 -> 非使用中：反向同样插值。
    await tester.pumpWidget(app(false));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
