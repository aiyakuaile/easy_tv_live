import 'package:dpad/dpad.dart';
import 'package:easy_tv_live/util/env_util.dart';
import 'package:easy_tv_live/vod/vod_layout.dart';
import 'package:easy_tv_live/widget/app_focusable.dart';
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

  testWidgets('TV poster focus ring wraps scaled card corners', (tester) async {
    EnvUtil.debugDetectedTV = true;
    addTearDown(() => EnvUtil.debugDetectedTV = false);
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const cardKey = ValueKey('poster-card');
    await tester.pumpWidget(
      MaterialApp(
        home: Dpad(
          theme: const DpadThemeData(
            effects: [
              DpadScaleEffect(scale: 1.06, pressedScale: 0.99),
              DpadGlowEffect(color: Colors.red, blurRadius: 22, opacity: 0.5),
            ],
          ),
          // 全局高亮内缩 2；海报外壳必须覆盖它，否则放大后图片四角越框。
          highlight: const DpadHighlight(
            padding: EdgeInsets.all(-2),
            effects: [DpadHighlightRingEffect(color: Colors.red, width: 2)],
          ),
          child: Scaffold(
            body: Center(
              child: SizedBox(
                width: 164,
                height: 300,
                child: VodFocusShell(
                  autofocus: true,
                  reserveFocusScaleSpace: true,
                  onTap: () {},
                  child: const DecoratedBox(
                    key: cardKey,
                    decoration: BoxDecoration(color: VodColors.surface, borderRadius: BorderRadius.all(Radius.circular(12))),
                    child: ClipRRect(
                      borderRadius: BorderRadius.all(Radius.circular(12)),
                      child: ColoredBox(color: Colors.blue),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final focusable = tester.widget<AppFocusable>(find.byType(AppFocusable));
    expect(focusable.highlight?.padding, const EdgeInsets.all(1));
    final ringEffect = focusable.highlight!.effects.whereType<DpadHighlightRingEffect>().single;
    expect(ringEffect.borderRadius, closeTo(12 * 1.06 + 1, 0.001));

    final cardRect = tester.getRect(find.byKey(cardKey));
    final ringRect = tester.getRect(find.byKey(DpadHighlightRingEffect.debugKey));
    // 四边间隙均匀贴合（外扩 1），上下不再露黑边缝隙、四角不跑出。
    expect(cardRect.left - ringRect.left, closeTo(1, 0.6));
    expect(cardRect.top - ringRect.top, closeTo(1, 0.6));
    expect(ringRect.right - cardRect.right, closeTo(1, 0.6));
    expect(ringRect.bottom - cardRect.bottom, closeTo(1, 0.6));
    expect(tester.takeException(), isNull);
  });
}
