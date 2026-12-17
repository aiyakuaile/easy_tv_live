import 'package:dpad/dpad.dart';
import 'package:easy_tv_live/entity/play_channel_list_model.dart';
import 'package:easy_tv_live/provider/theme_provider.dart';
import 'package:easy_tv_live/util/check_version_util.dart';
import 'package:easy_tv_live/util/env_util.dart';
import 'package:easy_tv_live/util/m3u_util.dart';
import 'package:easy_tv_live/widget/channel_list_panel.dart';
import 'package:easy_tv_live/widget/focus_button.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sp_util/sp_util.dart';

PlayChannelListModel _model() {
  Channel ch(int serial, String title, int group, int index) =>
      Channel(id: '', title: title, urls: ['http://example.com/$serial'], serialNum: serial, groupIndex: group, channelIndex: index);
  return PlayChannelListModel(
    playGroupIndex: 0,
    playChannelIndex: 0,
    playList: [
      PlayModel(group: '央视', channel: [ch(1, 'CCTV1', 0, 0), ch(2, 'CCTV2', 0, 1), ch(3, 'CCTV3', 0, 2)]),
      PlayModel(group: '卫视', channel: [ch(4, '湖南卫视', 1, 0), ch(5, '浙江卫视', 1, 1)]),
    ],
  );
}

Widget _app(Widget child) {
  return ChangeNotifierProvider(
    create: (_) => ThemeProvider(),
    child: MaterialApp(
      builder: Dpad.wrap(),
      home: Scaffold(body: child),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await SpUtil.getInstance();
    await EnvUtil.init();
  });

  test('语义化版本比较', () {
    expect(CheckVersionUtil.compareVersion('2.10.0', '2.9.9'), greaterThan(0));
    expect(CheckVersionUtil.compareVersion('3.0.0', '3.0.0'), 0);
    expect(CheckVersionUtil.compareVersion('v3.0.1', '3.0.0'), greaterThan(0));
    expect(CheckVersionUtil.compareVersion('2.9.9', '3.0.0'), lessThan(0));
  });

  test('显示模式存储值解析', () {
    expect(DisplayMode.fromStorage('tv'), DisplayMode.tv);
    expect(DisplayMode.fromStorage('mobile'), DisplayMode.mobile);
    expect(DisplayMode.fromStorage(null), DisplayMode.auto);
    expect(DisplayMode.fromStorage('unknown'), DisplayMode.auto);
  });

  test('m3u 解析：分组、同名频道合并多线路、EPG 地址', () {
    const m3u =
        '#EXTM3U x-tvg-url="https://epg.example.com/epg.xml"\n'
        '#EXTINF:-1 tvg-name="CCTV1" group-title="央视",CCTV1\n'
        'http://example.com/cctv1-a\n'
        '#EXTINF:-1 tvg-name="CCTV1" group-title="央视",CCTV1\n'
        'http://example.com/cctv1-b\n'
        '#EXTINF:-1 group-title="卫视",湖南卫视\n'
        'http://example.com/hunan\n';
    final model = M3uUtil.parsePlaylist(m3u, '', '默认');
    expect(model.type, PlayListType.m3u);
    expect(model.epgUrl, 'https://epg.example.com/epg.xml');
    expect(model.playList!.length, 2);
    expect(model.playList![0].channel!.length, 1);
    expect(model.playList![0].channel![0].urls!.length, 2);
    expect(model.playList![1].channel![0].title, '湖南卫视');
  });

  test('解析过滤含“更新/支持”的公告频道', () {
    const m3u =
        '#EXTM3U\n'
        '#EXTINF:-1 group-title="公告",请更新到最新版本\n'
        'http://example.com/notice1\n'
        '#EXTINF:-1 group-title="央视",CCTV1\n'
        'http://example.com/cctv1\n'
        '#EXTINF:-1 group-title="央视",感谢支持本源\n'
        'http://example.com/notice2\n';
    final model = M3uUtil.parsePlaylist(m3u, '', '默认');
    expect(model.playList!.length, 1);
    expect(model.playList![0].group, '央视');
    expect(model.playList![0].channel!.length, 1);
    expect(model.playList![0].channel![0].title, 'CCTV1');

    const txt =
        '央视,#genre#\n'
        '更新通知,http://example.com/notice\n'
        'CCTV1,http://example.com/cctv1\n';
    final txtModel = M3uUtil.parsePlaylist(txt, '', '默认');
    expect(txtModel.playList![0].channel!.length, 1);
    expect(txtModel.playList![0].channel![0].title, 'CCTV1');

    // 组名含“更新/支持”时整组过滤（频道名本身不带也要过滤）
    const m3uNoticeGroup =
        '#EXTM3U\n'
        '#EXTINF:-1 group-title="更新通知",CCTV1\n'
        'http://example.com/notice-group\n'
        '#EXTINF:-1 group-title="央视",CCTV2\n'
        'http://example.com/cctv2\n';
    final groupModel = M3uUtil.parsePlaylist(m3uNoticeGroup, '', '默认');
    expect(groupModel.playList!.length, 1);
    expect(groupModel.playList![0].group, '央视');

    const txtNoticeGroup =
        '感谢支持,#genre#\n'
        'CCTV1,http://example.com/notice-group\n'
        '央视,#genre#\n'
        'CCTV2,http://example.com/cctv2\n';
    final txtGroupModel = M3uUtil.parsePlaylist(txtNoticeGroup, '', '默认');
    expect(txtGroupModel.playList!.length, 1);
    expect(txtGroupModel.playList![0].group, '央视');
  });

  test('txt 解析：分组标题行 + 频道行', () {
    const txt =
        '央视,#genre#\n'
        'CCTV1,http://example.com/cctv1\n'
        'CCTV2,http://example.com/cctv2\n';
    final model = M3uUtil.parsePlaylist(txt, '', '默认');
    expect(model.type, PlayListType.txt);
    expect(model.playList!.length, 1);
    expect(model.playList![0].group, '央视');
    expect(model.playList![0].channel!.length, 2);
  });

  testWidgets('FocusButton 遥控确认键触发，已选中不重复触发', (tester) async {
    var taps = 0;
    await tester.pumpWidget(_app(FocusButton(title: '线路1', autofocus: true, onTap: () => taps++)));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(taps, 1);

    await tester.pumpWidget(_app(FocusButton(title: '线路1', autofocus: true, selected: true, onTap: () => taps++)));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(taps, 1);
  });

  testWidgets('频道面板 dpad 导航：下移切台、左移预览分组、确认切组', (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final model = _model();
    Channel? tapped;
    await tester.pumpWidget(
      _app(ChannelListPanel(channelListModel: model, onTapChannel: (channel) => tapped = channel, autofocusPlaying: true)),
    );
    await tester.pump(const Duration(milliseconds: 500));

    // 打开落在正在播放的 CCTV1，下移 + 确认切到 CCTV2
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump(const Duration(milliseconds: 300));
    expect(tapped?.title, 'CCTV2');
    expect(model.playChannelIndex, 1);

    // 左移到分组列，下移预览卫视（频道列应显示湖南卫视），确认切组播首频道
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('湖南卫视'), findsOneWidget);
    expect(tapped?.title, 'CCTV2', reason: '预览分组不应切台');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump(const Duration(milliseconds: 500));
    expect(tapped?.title, '湖南卫视');
    expect(model.playGroupIndex, 1);
    expect(model.playChannelIndex, 0);

    // 焦点已移到频道列，下移确认切到浙江卫视
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump(const Duration(milliseconds: 300));
    expect(tapped?.title, '浙江卫视');

    // 频道列上下循环：再下移回到湖南卫视
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump(const Duration(milliseconds: 300));
    expect(tapped?.title, '湖南卫视');

    await tester.pump(const Duration(seconds: 2));
  });
}
