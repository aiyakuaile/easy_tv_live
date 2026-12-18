import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../util/app_theme.dart';
import '../util/env_util.dart';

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

  bool _volumeUiHidden = false;

  /// 手势调亮度只给手机：桌面端显示器亮度接口不可靠
  /// （Windows 无应用亮度时会抛 PlatformException），TV 也用不上。
  bool get _brightnessEnabled => EnvUtil.isMobile && !EnvUtil.isTV();

  /// 手势调音量只给手机/TV：桌面端去掉音量调节，不读/不写系统音量、
  /// 不隐藏系统音量 UI、不弹音量条，音量交给系统自己管。
  bool get _volumeEnabled => EnvUtil.isMobile;

  @override
  void initState() {
    _loadSystemData();
    super.initState();
  }

  Future<void> _loadSystemData() async {
    if (_brightnessEnabled) {
      try {
        _brightness = await ScreenBrightness().application;
      } catch (_) {}
    }
    if (_volumeEnabled) {
      try {
        _volume = await FlutterVolumeController.getVolume() ?? 0.5;
        await FlutterVolumeController.updateShowSystemUI(false);
        _volumeUiHidden = true;
      } catch (_) {}
    }
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    // 恢复系统音量 UI，避免全局状态泄漏到其他页面
    if (_volumeUiHidden) {
      _volumeUiHidden = false;
      unawaited(FlutterVolumeController.updateShowSystemUI(true).catchError((_) {}));
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 桌面端亮度/音量手势都不启用：整块惰性占位，不挂手势识别，
    // 鼠标点按/双击直接落到下层视频面（显隐菜单、暂停/继续）。
    if (!_brightnessEnabled && !_volumeEnabled) {
      return const IgnorePointer(child: SizedBox.expand());
    }
    return Padding(
      padding: const EdgeInsets.all(44),
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onVerticalDragStart: (DragStartDetails details) {
          final width = MediaQuery.of(context).size.width;
          if (details.localPosition.dx > width / 2 && _volumeEnabled) {
            _controlType = 2;
          } else if (details.localPosition.dx <= width / 2 && _brightnessEnabled) {
            _controlType = 1;
          } else {
            _controlType = 0;
          }
        },
        onVerticalDragUpdate: (DragUpdateDetails details) {
          if (_controlType == 2 && _volumeEnabled) {
            _volume = (_volume + (-details.delta.dy / 500)).clamp(0.0, 1.0);
            unawaited(FlutterVolumeController.setVolume(_volume).catchError((_) {}));
          } else if (_controlType == 1 && _brightnessEnabled) {
            _brightness = (_brightness + (-details.delta.dy / 500)).clamp(0.0, 1.0);
            unawaited(ScreenBrightness().setApplicationScreenBrightness(_brightness).catchError((_) {}));
          } else {
            return;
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
