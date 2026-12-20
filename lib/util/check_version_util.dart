import 'dart:convert';
import 'dart:ffi' show Abi;

import 'dart:io';

import 'package:easy_tv_live/widget/update_download_btn.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../generated/l10n.dart';
import 'app_theme.dart';
import 'app_version.dart';
import 'env_util.dart';
import 'http_util.dart';
import 'log_util.dart';
import '../widget/app_toast.dart';
import '../widget/app_focusable.dart';

class CheckVersionUtil {
  /// 当前版本读平台实际 versionName（见 AppVersion），不写死。
  static String get version => AppVersion.version;
  static final releaseLink = EnvUtil.sourceReleaseHost();
  static final homeLink = EnvUtil.sourceHomeHost();
  static VersionEntity? latestVersionEntity;
  static bool isTV = EnvUtil.isTV();

  /// 语义化版本比较：逐段比数字，返回 >0 表示 a 比 b 新。
  static int compareVersion(String a, String b) {
    List<int> parse(String v) => v.replaceFirst(RegExp(r'^v'), '').split(RegExp(r'[.+-]')).map((part) => int.tryParse(part) ?? 0).toList();
    final pa = parse(a);
    final pb = parse(b);
    for (var i = 0; i < pa.length || i < pb.length; i++) {
      final va = i < pa.length ? pa[i] : 0;
      final vb = i < pb.length ? pb[i] : 0;
      if (va != vb) return va.compareTo(vb);
    }
    return 0;
  }

  /// 按设备架构选包：x86_64 用 -x86_64 后缀包，其余（arm64）用无后缀包。
  static String apkUrl(String version) {
    final suffix = Abi.current() == Abi.androidX64 ? '-x86_64' : '';
    return '${EnvUtil.sourceDownloadHost()}/$version/easyTV-$version$suffix.apk';
  }

  static Future<String?> checkVersionAndAutoUpdate() async {
    final latestVersionEntity = await checkRelease(false, false);
    if (latestVersionEntity != null) {
      return apkUrl(latestVersionEntity.latestVersion!);
    }
    return null;
  }

  static Future<void> checkLightVersion() async {
    final latestVersionEntity = await checkRelease(false, false);
    if (latestVersionEntity != null) {
      AppToast.show(S.current.newVersionUpdateHint, top: true);
    }
  }

  static Future<VersionEntity?> checkRelease([bool isShowLoading = true, isShowLatestToast = true]) async {
    if (latestVersionEntity != null) return latestVersionEntity;
    await AppVersion.init();
    if (version.isEmpty) {
      // 读不到真实版本就不比较，避免拿空/假版本误报更新或误报最新。
      LogUtil.v('当前版本未知，跳过版本检测');
      return null;
    }
    try {
      final res = await HttpUtil().getRequest(
        EnvUtil.checkVersionHost(),
        isShowLoading: isShowLoading,
        validator: (data) => data is String && data.contains('latest_version'),
      );
      if (res != null) {
        final resMap = json.decode(res);
        final latestVersion = resMap['latest_version'] as String?;
        final latestMsg = (resMap['update_log'] as List?)?.join('\n');
        if (latestVersion != null && compareVersion(latestVersion, version) > 0) {
          latestVersionEntity = VersionEntity(latestVersion: latestVersion, latestMsg: latestMsg);
          return latestVersionEntity;
        } else {
          if (isShowLatestToast) AppToast.show(S.current.latestVersion, top: true);
          LogUtil.v('已是最新版::::::::');
        }
      }
      return null;
    } catch (e) {
      LogUtil.e('检查更新错误:::::$e');
      return null;
    }
  }

  static Future<bool?> showUpdateDialog(BuildContext context) async {
    return showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (BuildContext context) {
        return Center(
          child: Container(
            width: isTV || !EnvUtil.isMobile ? 600 : 300,
            decoration: BoxDecoration(
              color: const Color(0xFF2B2D30),
              borderRadius: BorderRadius.circular(8),
              gradient: LinearGradient(colors: [AppTheme.deep, AppTheme.bright], begin: Alignment.topCenter, end: Alignment.bottomCenter),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Stack(
                  children: [
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(20),
                      alignment: Alignment.center,
                      child: Text('${S.current.findNewVersion}🚀', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w500)),
                    ),
                    Positioned(
                      right: 0,
                      child: TvFocusEffect(
                        focusRadius: 999,
                        onSelect: () => Navigator.of(context).pop(false),
                        child: IconButton(
                          onPressed: () {
                            Navigator.of(context).pop(false);
                          },
                          icon: const Icon(Icons.close),
                        ),
                      ),
                    ),
                  ],
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  constraints: const BoxConstraints(minHeight: 200, minWidth: 300),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '🎒 v${CheckVersionUtil.latestVersionEntity!.latestVersion}${S.current.updateContent}',
                        style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500),
                      ),
                      Padding(padding: const EdgeInsets.all(20), child: Text('${CheckVersionUtil.latestVersionEntity!.latestMsg}')),
                    ],
                  ),
                ),
                UpdateDownloadBtn(
                  apkUrl: apkUrl(latestVersionEntity!.latestVersion!),
                ),
                const SizedBox(height: 30),
              ],
            ),
          ),
        );
      },
    );
  }

  static Future<void> checkVersion(BuildContext context, [bool isShowLoading = true, isShowLatestToast = true]) async {
    final res = await checkRelease(isShowLoading, isShowLatestToast);
    if (res != null && context.mounted) {
      final isUpdate = await showUpdateDialog(context);
      if (isUpdate == true && !Platform.isAndroid) {
        launchBrowserUrl(releaseLink);
      }
    }
  }

  static Future<void> launchBrowserUrl(String url) async {
    launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
  }
}

class VersionEntity {
  final String? latestVersion;
  final String? latestMsg;

  VersionEntity({this.latestVersion, this.latestMsg});
}
