import 'package:easy_tv_live/channel_drawer_page.dart';
import 'package:easy_tv_live/entity/play_channel_list_model.dart';
import 'package:easy_tv_live/generated/l10n.dart';
import 'package:easy_tv_live/provider/theme_provider.dart';
import 'package:easy_tv_live/tv/tv_channel_drawer_page.dart';
import 'package:easy_tv_live/widget/date_position_widget.dart';
import 'package:easy_tv_live/util/app_theme.dart';
import 'package:easy_tv_live/widget/channel_list_panel.dart';
import 'package:easy_tv_live/widget/live_glass.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sp_util/sp_util.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await SpUtil.getInstance();
  });

  Widget app(Widget child) {
    return ChangeNotifierProvider(
      create: (_) => ThemeProvider(),
      child: MaterialApp(
        locale: const Locale('zh', 'CN'),
        localizationsDelegates: [S.delegate, ...GlobalMaterialLocalizations.delegates],
        supportedLocales: S.delegate.supportedLocales,
        home: Scaffold(body: child),
      ),
    );
  }

  PlayChannelListModel model() {
    Channel ch(int serial, String title) =>
        Channel(id: '', title: title, urls: ['http://example.com/$serial'], serialNum: serial, groupIndex: 0, channelIndex: serial - 1);
    return PlayChannelListModel(
      playList: [
        PlayModel(group: '央视', channel: [ch(1, 'CCTV-1 综合'), ch(2, 'CCTV-2 财经')]),
        PlayModel(group: '卫视', channel: [ch(3, '湖南卫视')]),
      ],
    );
  }

  testWidgets('横屏频道抽屉为浮动毛玻璃面板，两栏带标题', (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      app(
        Align(
          alignment: Alignment.centerLeft,
          child: ChannelDrawerPage(channelListModel: model(), onTapChannel: (_) {}),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(LiveGlassPanel), findsOneWidget);
    expect(find.text('频道列表'), findsOneWidget);
    expect(find.text('央视'), findsOneWidget);
    expect(find.text('CCTV-1 综合'), findsOneWidget);
    // 无节目单数据时保持两栏宽（600 + 左边距 28），不占空宽。
    expect(tester.getSize(find.byType(ChannelDrawerPage)).width, 628);
    expect(tester.takeException(), isNull);
  });

  testWidgets('TV 频道抽屉为浮动毛玻璃面板，两栏带标题', (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      app(
        Align(
          alignment: Alignment.centerLeft,
          child: TVChannelDrawerPage(channelListModel: model(), onTapChannel: (_) {}),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(LiveGlassPanel), findsOneWidget);
    expect(find.text('频道列表'), findsOneWidget);
    expect(find.text('CCTV-1 综合'), findsOneWidget);
    // 无节目单数据时保持两栏宽（640 + 左边距 28），不占空宽。
    expect(tester.getSize(find.byType(TVChannelDrawerPage)).width, 668);
    expect(tester.takeException(), isNull);
  });

  testWidgets('分组与频道选中效果和圆角一致，未选中分组无选中底', (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app(ChannelListPanel(channelListModel: model(), onTapChannel: (_) {}, glassStyle: true)));
    await tester.pump(const Duration(milliseconds: 500));

    BoxDecoration decorationOf(String text) {
      final container = tester.widget<Container>(find.ancestor(of: find.text(text), matching: find.byType(Container)).first);
      return container.decoration! as BoxDecoration;
    }

    final group = decorationOf('央视');
    final channel = decorationOf('CCTV-1 综合');
    // 同一渐变、同一圆角（dpad 高亮读取此圆角跟随）。
    expect(group.gradient, channel.gradient);
    expect(group.borderRadius, channel.borderRadius);
    expect(group.borderRadius, BorderRadius.circular(14));
    expect((group.gradient! as LinearGradient).colors, [AppTheme.bright, AppTheme.deep]);
    // 未播放的分组没有选中底，选中不随预览/焦点移动。
    expect(decorationOf('卫视').gradient, isNull);
    expect(decorationOf('CCTV-2 财经').gradient, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('TV 频道抽屉为浮动毛玻璃面板，两栏带标题', (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      app(Align(alignment: Alignment.centerLeft, child: TVChannelDrawerPage(channelListModel: model(), onTapChannel: (_) {}))),
    );
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(LiveGlassPanel), findsOneWidget);
    expect(find.text('频道列表'), findsOneWidget);
    expect(find.text('CCTV-1 综合'), findsOneWidget);
    // 无节目单数据时保持两栏宽（600 + 左边距 28），不占空宽。
    expect(tester.getSize(find.byType(TVChannelDrawerPage)).width, 628);
    expect(tester.takeException(), isNull);
  });

  testWidgets('时间卡片毛玻璃胶囊显示时间与日期', (tester) async {
    await tester.pumpWidget(app(const Stack(children: [DatePositionWidget(glass: true)])));
    await tester.pump();
    expect(find.byType(LiveGlassPanel), findsOneWidget);
    expect(find.textContaining('月'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
