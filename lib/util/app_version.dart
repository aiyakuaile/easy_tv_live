import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'log_util.dart';

/// 应用真实版本：启动时用 package_info_plus 读平台实际
/// versionName / versionCode（来源是 pubspec 的 version 字段，
/// 构建时写入各平台包信息），不再写死版本号。
/// 版本检测比较、设置页展示、插件环境信息都读这里。
class AppVersion {
  AppVersion._();

  static PackageInfo? _info;

  /// 必须在 runApp 之前调用；失败不阻塞启动，[version] 为空，
  /// 版本检测会跳过比较而不是拿写死值误判。
  static Future<void> init() async {
    if (_info != null) return;
    try {
      _info = await PackageInfo.fromPlatform();
      LogUtil.v('应用版本: ${_info!.version}+${_info!.buildNumber} (${_info!.packageName})');
    } catch (e) {
      LogUtil.v('应用版本读取失败: $e');
    }
  }

  /// versionName，如 3.0.0；未初始化/读取失败为空。
  static String get version => _info?.version ?? '';

  /// versionCode，如 20261217；未初始化/读取失败为空。
  static String get buildNumber => _info?.buildNumber ?? '';

  /// 展示用短版本，如 v3.0.0；读不到时为空，界面不显示假版本。
  static String get display => version.isEmpty ? '' : 'v$version';

  /// 展示用完整版本，如 v3.0.0+20261217。
  static String get fullDisplay {
    if (version.isEmpty) return '';
    return buildNumber.isEmpty ? 'v$version' : 'v$version+$buildNumber';
  }

  @visibleForTesting
  static void debugSet({required String version, String buildNumber = ''}) {
    _info = PackageInfo(appName: '极简TV', packageName: 'com.aiyakuaile.tvlive', version: version, buildNumber: buildNumber);
  }

  @visibleForTesting
  static void debugReset() => _info = null;
}
