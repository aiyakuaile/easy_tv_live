import 'package:easy_tv_live/widget/app_loading.dart';
import 'package:easy_tv_live/widget/app_toast.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('unified indicator, bar and shimmer render without exception', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              AppLoadingIndicator(size: 40),
              AppLoadingIndicator(size: 16, strokeWidth: 2),
              AppLoadingBar(value: 0.5),
              AppLoadingBar(),
              AppShimmer(child: SizedBox(width: 100, height: 20)),
            ],
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(AppLoadingIndicator), findsNWidgets(2));
    expect(find.byType(AppLoadingBar), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('global loading overlay is reference counted', (tester) async {
    await tester.pumpWidget(
      MaterialApp(navigatorKey: AppToast.navigatorKey, home: const Scaffold(body: SizedBox.expand())),
    );
    await tester.pump();

    // 多余 dismiss 不误关、不崩。
    AppLoading.dismiss();
    await tester.pump();
    expect(find.byType(AppLoadingIndicator), findsNothing);

    // 嵌套 show：内层 dismiss 后外层仍显示，全部 dismiss 才消失。
    AppLoading.show(status: '外层');
    AppLoading.show();
    await tester.pump();
    expect(find.text('外层'), findsOneWidget);
    AppLoading.dismiss();
    await tester.pump();
    expect(find.text('外层'), findsOneWidget);
    AppLoading.dismiss();
    await tester.pump();
    expect(find.byType(AppLoadingIndicator), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
