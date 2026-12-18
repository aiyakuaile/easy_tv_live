import 'package:easy_tv_live/widget/volume_brightness_widget.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// 回归：Windows 桌面端 screen_brightness 无应用亮度会抛
/// PlatformException(-11, Could not found application screen brightness)；
/// 桌面端音量调节已去掉。非手机环境（测试宿主）下亮度/音量通道一律
/// 不调用，左右拖动不弹亮度/音量条，初始化与 dispose 无未捕获异常。
void main() {
  testWidgets('桌面不调用亮度与音量，不弹调节条', (tester) async {
    final brightnessCalls = <String>[];
    final volumeCalls = <String>[];
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('github.com/aaassseee/screen_brightness'), (call) async {
      brightnessCalls.add(call.method);
      throw PlatformException(code: '-11', message: 'Could not found application screen brightness');
    });
    messenger.setMockMethodCallHandler(const MethodChannel('com.yosemiteyss.flutter_volume_controller/method'), (call) async {
      volumeCalls.add(call.method);
      throw PlatformException(code: '-1', message: 'volume unavailable');
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(const MethodChannel('github.com/aaassseee/screen_brightness'), null);
      messenger.setMockMethodCallHandler(const MethodChannel('com.yosemiteyss.flutter_volume_controller/method'), null);
    });

    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: VolumeBrightnessWidget())));
    await tester.pump();
    expect(tester.takeException(), isNull);

    // 左侧拖动（亮度区）与右侧拖动（音量区）桌面都无动作、不弹调节条。
    for (final start in [const Offset(100, 300), const Offset(700, 300)]) {
      final gesture = await tester.startGesture(start);
      await gesture.moveBy(const Offset(0, -120));
      await tester.pump();
      expect(find.byIcon(Icons.light_mode), findsNothing);
      expect(find.byIcon(Icons.volume_up_outlined), findsNothing);
      await gesture.up();
      await tester.pump();
    }
    expect(tester.takeException(), isNull);
    expect(brightnessCalls, isEmpty);
    expect(volumeCalls, isEmpty);

    // dispose 也不恢复音量 UI（桌面从未隐藏过）。
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(brightnessCalls, isEmpty);
    expect(volumeCalls, isEmpty);
  });
}
