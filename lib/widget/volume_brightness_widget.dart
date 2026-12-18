import 'package:material_ui/material_ui.dart';

import '../util/app_theme.dart';

import 'package:flutter_volume_controller/flutter_volume_controller.dart';
import 'package:screen_brightness/screen_brightness.dart';

class VolumeBrightnessWidget extends StatefulWidget {
  const VolumeBrightnessWidget({super.key});

  @override
  State<VolumeBrightnessWidget> createState() => _VolumeBrightnessWidgetState();
}

class _VolumeBrightnessWidgetState extends State<VolumeBrightnessWidget> {
  double _volume = 0.5;
  double _brightness = 0.5;

  // 1.brightness
  // 2.volume
  int _controlType = 0;

  @override
  void initState() {
    _loadSystemData();
    super.initState();
  }

  Future<void> _loadSystemData() async {
    _brightness = await ScreenBrightness().application;
    _volume = await FlutterVolumeController.getVolume() ?? 0.5;
    await FlutterVolumeController.updateShowSystemUI(false);
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    // 恢复系统音量 UI，避免全局状态泄漏到其他页面
    FlutterVolumeController.updateShowSystemUI(true);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(44),
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onVerticalDragStart: (DragStartDetails details) {
          final width = MediaQuery.of(context).size.width;
          if (details.localPosition.dx > width / 2) {
            _controlType = 2;
          } else {
            _controlType = 1;
          }
        },
        onVerticalDragUpdate: (DragUpdateDetails details) {
          if (_controlType == 2) {
            _volume = (_volume + (-details.delta.dy / 500)).clamp(0.0, 1.0);
            FlutterVolumeController.setVolume(_volume);
          } else {
            _brightness = (_brightness + (-details.delta.dy / 500)).clamp(0.0, 1.0);
            ScreenBrightness().setApplicationScreenBrightness(_brightness);
          }
          setState(() {});
        },
        onVerticalDragEnd: (DragEndDetails details) {
          setState(() {
            _controlType = 0;
          });
        },
        onVerticalDragCancel: () {
          setState(() {
            _controlType = 0;
          });
        },
        child: Container(
          alignment: Alignment.topCenter,
          padding: const EdgeInsets.only(top: 20),
          child: _controlType == 0
              ? null
              : Container(
                  width: 150,
                  height: 30,
                  padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 12),
                  decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.5), borderRadius: BorderRadius.circular(15)),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(_controlType == 1 ? Icons.light_mode : Icons.volume_up_outlined, color: Colors.white, size: 20),
                      const SizedBox(width: 5),
                      Expanded(
                        child: LinearProgressIndicator(
                          value: _controlType == 1 ? _brightness : _volume,
                          backgroundColor: Colors.white.withValues(alpha: 0.5),
                          color: AppTheme.accent,
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                    ],
                  ),
                ),
        ),
      ),
    );
  }
}
