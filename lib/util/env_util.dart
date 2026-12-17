import 'dart:io';

import 'package:flutter/services.dart';
import 'package:sp_util/sp_util.dart';

/// 单个 Android 安装包同时支持手机与电视：启动时通过原生层
/// （官方电视标志 + 屏幕物理尺寸）自动识别设备类型，走对应显示逻辑。
class EnvUtil {
  EnvUtil._();

  static const _deviceChannel = MethodChannel('easy_tv_live/device');

  /// 编译期强制覆盖：--dart-define=isTV=true/false。
  /// 未传（空字符串）时走运行时识别，单包发布用这一条路；
  /// Apple TV 等无法运行时识别的平台继续靠它强制。
  static const _forcedIsTV = String.fromEnvironment('isTV');

  static bool? _isMobile;
  static bool _detectedTV = false;
  static String _detectedInfo = '';

  static const List<String> proxyList = ['', 'https://easytv.suntengfei.top/', 'http://ghp.keleyaa.com/'];

  /// 必须在 SpUtil 初始化之后、runApp 之前调用。
  static Future<void> init() async {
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

  /// 原生层识别结果。
  static bool get detectedTV => _detectedTV;

  /// 识别依据（屏幕尺寸等），日志用。
  static String get detectedInfo => _detectedInfo;


  static bool isTV() {
    if (_forcedIsTV.isNotEmpty) return _forcedIsTV == 'true';
    return _detectedTV;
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
