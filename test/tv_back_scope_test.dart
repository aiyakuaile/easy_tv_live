import 'package:easy_tv_live/generated/l10n.dart';
import 'package:easy_tv_live/util/env_util.dart';
import 'package:easy_tv_live/widget/app_toast.dart';
import 'package:easy_tv_live/widget/tv_back_scope.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => EnvUtil.debugDetectedTV = true);
  tearDown(() => EnvUtil.debugDetectedTV = false);

  Widget app() {
    return MaterialApp(
      navigatorKey: AppToast.navigatorKey,
      locale: const Locale('zh', 'CN'),
      localizationsDelegates: [S.delegate, ...GlobalMaterialLocalizations.delegates],
      supportedLocales: S.delegate.supportedLocales,
      home: const TvBackScope(child: Scaffold(body: Center(child: Text('首页')))),
    );
  }

  Future<void> pressBack(WidgetTester tester) async {
    await AppToast.navigatorKey.currentState!.maybePop();
    await tester.pump();
  }

  testWidgets('内层打开时返回先关内层，不提示退出', (tester) async {
    var layerOpen = true;
    bool handler() {
      if (!layerOpen) return false;
      layerOpen = false;
      return true;
    }

    TvBackLayers.register(handler);
    addTearDown(() => TvBackLayers.unregister(handler));
    await tester.pumpWidget(app());
    await tester.pump();

    await pressBack(tester);
    expect(layerOpen, isFalse);
    expect(find.text('再按一次返回退出'), findsNothing);
    expect(find.text('首页'), findsOneWidget);
  });

  testWidgets('最后一层首次返回提示，窗口内第二次退出', (tester) async {
    final platformCalls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      platformCalls.add(call);
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));

    await tester.pumpWidget(app());
    await tester.pump();

    await pressBack(tester);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('再按一次返回退出'), findsOneWidget);
    expect(platformCalls.where((c) => c.method == 'SystemNavigator.pop'), isEmpty);

    await pressBack(tester);
    expect(platformCalls.where((c) => c.method == 'SystemNavigator.pop'), hasLength(1));
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('栈上有路由时返回先 pop 路由，不触发退出提示', (tester) async {
    await tester.pumpWidget(app());
    await tester.pump();
    AppToast.navigatorKey.currentState!.push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('设置页'))));
    await tester.pumpAndSettle();
    expect(find.text('设置页'), findsOneWidget);

    await pressBack(tester);
    await tester.pumpAndSettle();
    expect(find.text('设置页'), findsNothing);
    expect(find.text('首页'), findsOneWidget);
    expect(find.text('再按一次返回退出'), findsNothing);
  });

  testWidgets('enabled 切换不重挂载子组件（进设置不重拉首页数据）', (tester) async {
    var initCount = 0;
    Widget tree(bool enabled) {
      return MaterialApp(
        navigatorKey: AppToast.navigatorKey,
        locale: const Locale('zh', 'CN'),
        localizationsDelegates: [S.delegate, ...GlobalMaterialLocalizations.delegates],
        supportedLocales: S.delegate.supportedLocales,
        home: TvBackScope(
          enabled: enabled,
          child: _InitCounter(onInit: () => initCount++),
        ),
      );
    }

    await tester.pumpWidget(tree(true));
    await tester.pump();
    expect(initCount, 1);

    // 设置/订阅页覆盖首页时 enabled 变 false，回首页变回 true；
    // 两次切换都不能让子组件重新 initState（否则首页整表重拉）。
    await tester.pumpWidget(tree(false));
    await tester.pump();
    await tester.pumpWidget(tree(true));
    await tester.pump();
    expect(initCount, 1);
  });
}

class _InitCounter extends StatefulWidget {
  final void Function() onInit;
  const _InitCounter({required this.onInit});

  @override
  State<_InitCounter> createState() => _InitCounterState();
}

class _InitCounterState extends State<_InitCounter> {
  @override
  void initState() {
    super.initState();
    widget.onInit();
  }

  @override
  Widget build(BuildContext context) => const Scaffold(body: Center(child: Text('首页')));
}
