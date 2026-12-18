import 'package:easy_tv_live/widget/volume_brightness_widget.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// 回归：Windows 桌面端 screen_brightness 无应用亮度会抛
/// PlatformException(-11, Could not found application screen brightness)。
/// 非手机环境（测试宿主）下亮度通道一律不调用，音量通道抛错也要兜底，
/// 初始化、左右拖动、dispose 都不能有未捕获异常。
void main() {
  testWidgets('桌面不调用亮度，音量异常兜底', (tester) async {
    final brightnessCalls = <String>[];
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('github.com/aaassseee/screen_brightness'), (call) async {
      brightnessCalls.add(call.method);
      throw PlatformException(code: '-11', message: 'Could not found application screen brightness');
    });
    messenger.setMockMethodCallHandler(const MethodChannel('com.yosemiteyss.flutter_volume_controller/method'), (call) async {
      throw PlatformException(code: '-1', message: 'volume unavailable');
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(const MethodChannel('github.com/aaassseee/screen_brightness'), null);
      messenger.setMockMethodCallHandler(const MethodChannel('com.yosemiteyss.flutter_volume_controller/method'), null);
    });

    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: VolumeBrightnessWidget())));
    await tester.pump();
    expect(tester.takeException(), isNull);

    // 左侧拖动（亮度区）桌面无动作，右侧拖动（音量区）抛错被兜底。
    await tester.dragFrom(const Offset(100, 300), const Offset(0, -120));
    await tester.pump();
    await tester.dragFrom(const Offset(700, 300), const Offset(0, -120));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(brightnessCalls, isEmpty);

    // dispose 恢复音量 UI 也不抛。
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(brightnessCalls, isEmpty);
  });
}
