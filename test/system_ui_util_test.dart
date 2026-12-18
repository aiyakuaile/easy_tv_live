import 'package:easy_tv_live/util/system_ui_util.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('SystemUiUtil.modeFor', () {
    test('手机横屏纯沉浸式，竖屏恢复状态栏', () {
      expect(SystemUiUtil.modeFor(isMobile: true, isTv: false, orientation: Orientation.landscape), SystemUiMode.immersiveSticky);
      expect(SystemUiUtil.modeFor(isMobile: true, isTv: false, orientation: Orientation.portrait), SystemUiMode.edgeToEdge);
    });

    test('安卓 TV 不干预系统栏（本来就没有状态栏）', () {
      expect(SystemUiUtil.modeFor(isMobile: true, isTv: true, orientation: Orientation.landscape), isNull);
      expect(SystemUiUtil.modeFor(isMobile: true, isTv: true, orientation: Orientation.portrait), isNull);
    });

    test('桌面端不干预系统栏', () {
      expect(SystemUiUtil.modeFor(isMobile: false, isTv: false, orientation: Orientation.landscape), isNull);
      expect(SystemUiUtil.modeFor(isMobile: false, isTv: false, orientation: Orientation.portrait), isNull);
    });
  });
}
