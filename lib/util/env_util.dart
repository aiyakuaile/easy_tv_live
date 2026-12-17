import 'dart:io';

import 'package:flutter/services.dart';
import 'package:sp_util/sp_util.dart';

/// 显示模式：自动识别 / 强制电视 / 强制手机。
///
/// 单个 Android 安装包同时支持手机与电视：启动时通过原生层
/// （Leanback 特性 + UiMode）判断设备类型，再走对应的显示逻辑。
/// 用户也可以在设置里手动覆盖，识别不准时不用换包。
enum DisplayMode {
  auto('auto', '自动识别'),
  tv('tv', '电视模式'),
  mobile('mobile', '手机模式');

  const DisplayMode(this.storageValue, this.label);

  final String storageValue;
  final String label;

  static DisplayMode fromStorage(String? value) {
    return DisplayMode.values.firstWhere((mode) => mode.storageValue == value, orElse: () => DisplayMode.auto);
  }
}

class EnvUtil {
  EnvUtil._();

  static const _deviceChannel = MethodChannel('easy_tv_live/device');
  static const _displayModeKey = 'displayMode';

  /// 编译期强制覆盖：--dart-define=isTV=true/false。
  /// 未传（空字符串）时走运行时识别，单包发布用这一条路；
  /// Apple TV 等无法运行时识别的平台继续靠它强制。
  static const _forcedIsTV = String.fromEnvironment('isTV');

  static bool? _isMobile;
  static bool _detectedTV = false;
  static String _detectedInfo = '';
  static DisplayMode _displayMode = DisplayMode.auto;

  static const List<String> proxyList = ['', 'https://easytv.suntengfei.top/', 'http://ghp.keleyaa.com/'];

  /// 必须在 SpUtil 初始化之后、runApp 之前调用。
  static Future<void> init() async {
    _displayMode = DisplayMode.fromStorage(SpUtil.getString(_displayModeKey, defValue: 'auto'));
    if (_forcedIsTV.isNotEmpty) {
      _detectedTV = _forcedIsTV == 'true';
      return;
    }
    if (Platform.isAndroid) {
      try {
        final info = await _deviceChannel.invokeMapMethod<String, dynamic>('deviceInfo');
        _detectedTV = info?['isTelevision'] as bool? ?? false;
        final width = info?['widthPixels'];
        final height = info?['heightPixels'];
        final diagonal = (info?['diagonalInches'] as num?)?.toDouble() ?? 0;
        if (width != null && height != null) {
          _detectedInfo = '屏幕 $width×$height${diagonal > 0 ? '，约 ${diagonal.toStringAsFixed(1)} 英寸' : ''}';
        }
      } on PlatformException {
        _detectedTV = false;
      } on MissingPluginException {
        _detectedTV = false;
      }
    }
  }

  static DisplayMode get displayMode => _displayMode;

  /// 原生层识别结果（不含手动覆盖），设置页展示用。
  static bool get detectedTV => _detectedTV;

  /// 识别依据（屏幕尺寸等），设置页展示用。
  static String get detectedInfo => _detectedInfo;

  static bool get isForcedByDefine => _forcedIsTV.isNotEmpty;

  static Future<void> setDisplayMode(DisplayMode mode) async {
    _displayMode = mode;
    await SpUtil.putString(_displayModeKey, mode.storageValue);
  }

  static bool isTV() {
    if (_forcedIsTV.isNotEmpty) return _forcedIsTV == 'true';
    return switch (_displayMode) {
      DisplayMode.tv => true,
      DisplayMode.mobile => false,
      DisplayMode.auto => _detectedTV,
    };
  }

  static int get _proxyIndex => SpUtil.getInt('dataValueProxy', defValue: 1)!;

  static bool get isMobile {
    if (_isMobile != null) return _isMobile!;
    _isMobile = Platform.isAndroid || Platform.isIOS;
    return _isMobile!;
  }

  static String sourceDownloadHost() {
    return '${proxyList[_proxyIndex]}https://github.com/aiyakuaile/easy_tv_live/releases/download';
  }

  static String sourceReleaseHost() {
    return 'https://github.com/aiyakuaile/easy_tv_live/releases';
  }

  static String sourceHomeHost() {
    return 'https://github.com/aiyakuaile/easy_tv_live';
  }

  static String videoDefaultChannelHost() {
    return '${proxyList[_proxyIndex]}https://raw.githubusercontent.com/aiyakuaile/easy_tv_live/main/temp';
  }

  static String checkVersionHost() {
    return '${proxyList[_proxyIndex]}https://raw.githubusercontent.com/aiyakuaile/easy_tv_live/main/versions.json';
  }

  static String fontLink() {
    return '${proxyList[_proxyIndex]}https://raw.githubusercontent.com/aiyakuaile/easy_tv_font/main';
  }

  static String rewardLink() {
    return '${proxyList[_proxyIndex]}https://raw.githubusercontent.com/aiyakuaile/easy_tv_live/main/reward.txt';
  }
}
