import 'dart:convert';
import 'dart:math' as math;
import 'dart:ffi' show Abi;
import 'dart:ui' show ImageFilter;

import 'dart:io';

import 'package:easy_tv_live/widget/update_download_btn.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:sp_util/sp_util.dart';
import 'package:url_launcher/url_launcher.dart';

import '../generated/l10n.dart';
import 'app_theme.dart';
import 'app_version.dart';
import 'env_util.dart';
import 'http_util.dart';
import 'log_util.dart';
import '../widget/ambient_background.dart';
import '../widget/app_toast.dart';
import '../provider/download_provider.dart';
import '../provider/theme_provider.dart';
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

  static String windowsSetupUrl(String version) {
    return '${EnvUtil.sourceDownloadHost()}/$version/easyTV-$version-windows-setup.exe';
  }

  /// 当前平台应用内升级包地址；非 Android/Windows 返回 APK 地址占位，
  /// 弹窗按钮在那些平台走跳转 Releases，不会下载它。
  static String updateUrl(String version) => Platform.isWindows ? windowsSetupUrl(version) : apkUrl(version);

  /// 首页自动检测：直播/影视首页都挂，一天只查一次（本地日期），
  /// 切首页/重启同日不重复；设置页手动检查不受限。
  static bool _autoChecking = false;

  static Future<void> autoCheckOnHome(BuildContext context) async {
    if (_autoChecking) return;
    _autoChecking = true;
    try {
      await _autoCheckOnHome(context);
    } finally {
      _autoChecking = false;
    }
  }

  static Future<void> _autoCheckOnHome(BuildContext context) async {
    final now = DateTime.now();
    final today = '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
    if (SpUtil.getString('lastAutoVersionCheckDate', defValue: '') == today) return;
    await SpUtil.putString('lastAutoVersionCheckDate', today);
    if (!context.mounted) return;
    final theme = context.read<ThemeProvider>();
    if (theme.useAutoUpdate && Platform.isAndroid) {
      final url = await checkVersionAndAutoUpdate();
      if (context.mounted && url != null) {
        AppToast.show(S.current.newVersionDownloading, top: true);
        context.read<DownloadProvider>().downloadApk(url);
      }
    } else if (theme.useLightVersionCheck) {
      await checkLightVersion();
    } else if (context.mounted) {
      await checkVersion(context, false, false);
    }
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
    final entity = latestVersionEntity!;
    return showDialog<bool>(
      context: context,
      barrierDismissible: false,
      barrierColor: Colors.black.withValues(alpha: 0.55),
      builder: (BuildContext context) =>
          _UpdateDialog(version: entity.latestVersion ?? '', message: entity.latestMsg ?? '', apkUrl: updateUrl(entity.latestVersion!)),
    );
  }

  static Future<void> checkVersion(BuildContext context, [bool isShowLoading = true, isShowLatestToast = true]) async {
    final res = await checkRelease(isShowLoading, isShowLatestToast);
    if (res != null && context.mounted) {
      final isUpdate = await showUpdateDialog(context);
      if (isUpdate == true && !Platform.isAndroid && !Platform.isWindows) {
        launchBrowserUrl(releaseLink);
      }
    }
  }

  static Future<void> launchBrowserUrl(String url) async {
    launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
  }
}

/// 更新弹窗：氛围底（深蓝黑渐变 + 主题光晕）上叠毛玻璃卡片，
/// 主题色只做点缀（图标圆底、版本号胶囊、主按钮），不再整卡铺主题渐变。
///
/// 尺寸锁死在屏幕内：最大宽高按屏幕尺寸减边距钳制，日志面板用
/// [Flexible] 吸收多余/不足的高度并内部纵滚，标题与按钮行固定不被
/// 挤出；矮屏（手机横屏、小窗）压缩内边距与间距，极矮时隐藏
/// 「更新内容」小标题，保证按钮始终完整可见可点。
class _UpdateDialog extends StatelessWidget {
  final String version;
  final String message;
  final String apkUrl;

  const _UpdateDialog({required this.version, required this.message, required this.apkUrl});

  @override
  Widget build(BuildContext context) {
    final large = CheckVersionUtil.isTV || !EnvUtil.isMobile;
    final size = MediaQuery.sizeOf(context);
    // 矮屏分档：横屏手机/桌面小窗 <560，极矮 <400。
    final compact = size.height < 560;
    final tiny = size.height < 400;
    final outerH = size.width < 420 ? 14.0 : 20.0;
    final outerV = compact ? 12.0 : 24.0;
    final maxWidth = math.min(large ? 560.0 : 360.0, math.max(0.0, size.width - outerH * 2));
    final maxHeight = math.max(0.0, size.height - outerV * 2);
    final radius = BorderRadius.circular(tiny ? 22 : 28);
    final buttonHeight = tiny ? 42.0 : (compact ? 44.0 : (large ? 52.0 : 46.0));
    final innerH = tiny ? 16.0 : (compact ? 20.0 : (large ? 32.0 : 24.0));
    final innerV = tiny ? 12.0 : (compact ? 16.0 : (large ? 28.0 : 22.0));
    final iconBox = tiny ? 36.0 : (compact ? 40.0 : (large ? 48.0 : 42.0));
    // 系统大字体下也锁得住：弹窗内字号缩放封顶。
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.3,
      child: Center(
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: outerH, vertical: outerV),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth, maxHeight: maxHeight),
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: radius,
                boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.5), blurRadius: 40, offset: const Offset(0, 16))],
              ),
              child: ClipRRect(
                borderRadius: radius,
                child: Stack(
                  children: [
                    const Positioned.fill(child: AmbientBackground(child: SizedBox.expand())),
                    Positioned.fill(
                      child: BackdropFilter(
                        filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: const Color(0xFF141A24).withValues(alpha: 0.58),
                            borderRadius: radius,
                            border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
                          ),
                        ),
                      ),
                    ),
                    Padding(
                      padding: EdgeInsets.fromLTRB(innerH, innerV, innerH, innerV),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Container(
                                width: iconBox,
                                height: iconBox,
                                decoration: BoxDecoration(color: AppTheme.accent.withValues(alpha: 0.16), shape: BoxShape.circle),
                                child: Icon(Icons.rocket_launch_rounded, color: AppTheme.accent, size: iconBox * 0.54),
                              ),
                              const SizedBox(width: 14),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      S.current.findNewVersion,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: Colors.white,
                                        fontSize: tiny ? 17 : (compact ? 19 : (large ? 22 : 19)),
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    const SizedBox(height: 5),
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 2),
                                      decoration: BoxDecoration(
                                        color: AppTheme.accent.withValues(alpha: 0.16),
                                        borderRadius: BorderRadius.circular(999),
                                        border: Border.all(color: AppTheme.accent.withValues(alpha: 0.35)),
                                      ),
                                      child: Text(
                                        'v$version',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(color: AppTheme.accent, fontSize: 12.5, fontWeight: FontWeight.w700),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              _GlassCircleButton(icon: Icons.close_rounded, onTap: () => Navigator.of(context).pop(false)),
                            ],
                          ),
                          SizedBox(height: tiny ? 10 : (compact ? 14 : (large ? 22 : 18))),
                          if (!tiny) ...[
                            Text(
                              S.current.updateContent,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.92),
                                fontSize: compact ? 15 : (large ? 16 : 15),
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Container(
                              width: 22,
                              height: 3,
                              decoration: BoxDecoration(color: AppTheme.accent, borderRadius: BorderRadius.circular(2)),
                            ),
                            SizedBox(height: compact ? 10 : 12),
                          ],
                          // 日志区是唯一可伸缩部分：高屏封顶 280/240 不撑大弹窗，
                          // 矮屏被压缩、内部纵滚，标题与按钮不被挤出屏幕。
                          Flexible(
                            child: Container(
                              width: double.infinity,
                              constraints: BoxConstraints(maxHeight: large ? 280 : 240),
                              padding: EdgeInsets.symmetric(horizontal: 16, vertical: tiny ? 10 : 14),
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.04),
                                borderRadius: BorderRadius.circular(16),
                                border: Border.all(color: Colors.white.withValues(alpha: 0.06)),
                              ),
                              child: SingleChildScrollView(
                                child: Text(
                                  message,
                                  style: TextStyle(
                                    color: Colors.white.withValues(alpha: 0.78),
                                    fontSize: compact ? 14 : (large ? 15 : 14),
                                    height: 1.55,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          SizedBox(height: tiny ? 12 : (compact ? 16 : (large ? 24 : 20))),
                          LayoutBuilder(
                            builder: (context, constraints) {
                              const gap = 12.0;
                              final cancelWidth = (constraints.maxWidth - gap) * 2 / 5;
                              final updateWidth = (constraints.maxWidth - gap) * 3 / 5;
                              return Row(
                                children: [
                                  _GlassPillButton(
                                    label: S.current.dialogCancel,
                                    width: cancelWidth,
                                    height: buttonHeight,
                                    onTap: () => Navigator.of(context).pop(false),
                                  ),
                                  const SizedBox(width: gap),
                                  UpdateDownloadBtn(apkUrl: apkUrl, width: updateWidth, height: buttonHeight),
                                ],
                              );
                            },
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 玻璃圆钮（关闭）：TV 焦点框贴合圆形，桌面 hover 淡填充，触摸点按。
class _GlassCircleButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback onTap;

  const _GlassCircleButton({required this.icon, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return TvFocusEffect(
      focusRadius: 999,
      onSelect: onTap,
      child: Material(
        color: Colors.white.withValues(alpha: 0.06),
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          customBorder: const CircleBorder(),
          hoverColor: Colors.white.withValues(alpha: 0.10),
          onTap: onTap,
          child: SizedBox(width: 38, height: 38, child: Icon(icon, color: Colors.white.withValues(alpha: 0.75), size: 20)),
        ),
      ),
    );
  }
}

/// 玻璃胶囊次按钮（取消）：与主按钮同高，弱填充区分层级。
class _GlassPillButton extends StatelessWidget {
  final String label;
  final double width;
  final double height;
  final VoidCallback onTap;

  const _GlassPillButton({required this.label, required this.width, required this.height, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return TvFocusEffect(
      focusRadius: 999,
      onSelect: onTap,
      child: Material(
        color: Colors.white.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(999),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          borderRadius: BorderRadius.circular(999),
          hoverColor: Colors.white.withValues(alpha: 0.10),
          onTap: onTap,
          child: SizedBox(
            width: width,
            height: height,
            child: Center(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: Colors.white.withValues(alpha: 0.85), fontSize: 15, fontWeight: FontWeight.w600),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class VersionEntity {
  final String? latestVersion;
  final String? latestMsg;

  VersionEntity({this.latestVersion, this.latestMsg});
}
