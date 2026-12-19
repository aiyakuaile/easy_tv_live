import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 单个 Android 安装包同时支持手机与电视：启动时通过原生层
/// （官方电视标志 + 屏幕物理尺寸）自动识别设备类型，走对应显示逻辑。
class EnvUtil {
  EnvUtil._();

  static const _deviceChannel = MethodChannel('easy_tv_live/device');

  static bool? _isMobile;
  static bool _detectedTV = false;
  static String _detectedInfo = '';

  /// 必须在 SpUtil 初始化之后、runApp 之前调用。
  static Future<void> init() async {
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

  /// 原生层识别结果。
  static bool get detectedTV => _detectedTV;

  /// 识别依据（屏幕尺寸等），日志用。
  static String get detectedInfo => _detectedInfo;


  static bool isTV() => _detectedTV;

  @visibleForTesting
  static set debugDetectedTV(bool value) => _detectedTV = value;

  static bool get isMobile {
    if (_isMobile != null) return _isMobile!;
    _isMobile = Platform.isAndroid || Platform.isIOS;
    return _isMobile!;
  }

  static String sourceDownloadHost() {
    // 原始 GitHub 地址，实际请求时由 GithubProxy 按数据代理设置改写线路。
    return 'https://github.com/aiyakuaile/easy_tv_live/releases/download';
  }

  static String sourceReleaseHost() {
    return 'https://github.com/aiyakuaile/easy_tv_live/releases';
  }

  static String sourceHomeHost() {
    return 'https://github.com/aiyakuaile/easy_tv_live';
  }

  static String videoDefaultChannelHost() {
    return 'https://raw.githubusercontent.com/aiyakuaile/easy_tv_live/main/temp';
  }

  static String checkVersionHost() {
    return 'https://raw.githubusercontent.com/aiyakuaile/easy_tv_live/main/versions_v3.json';
  }

  static String fontLink() {
    return 'https://raw.githubusercontent.com/aiyakuaile/easy_tv_font/main';
  }

  static String rewardLink() {
    return 'https://raw.githubusercontent.com/aiyakuaile/easy_tv_live/main/reward.txt';
  }
}
