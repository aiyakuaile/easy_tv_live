import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'env_util.dart';

/// 系统栏（状态栏/导航栏）统一管理：只由屏幕方向决定，不由页面决定。
///
/// 手机横屏 = 纯沉浸式：隐藏状态栏与导航栏，内容铺满全屏，
/// 刘海/挖孔区也铺满（不留安全区）。手机竖屏 = edgeToEdge：
/// 状态栏正常显示。安卓 TV 本来就没有状态栏、桌面端没有系统栏，
/// 两者一律不碰。
///
/// 收口到一处的原因：以前直播横屏、影视播放全屏各管一段，
/// 影视首页/详情横屏没人管（状态栏还在），播放页退出时又无条件
/// 恢复 edgeToEdge，回到横屏详情会把状态栏带回来。现在方向是
/// 唯一输入：旋转到横屏自动沉浸、转回竖屏自动恢复，进出设置页/
/// 详情页/播放页都不需要各自恢复，也不会出现关了回不来的情况。
class SystemUiUtil {
  SystemUiUtil._();

  /// 上次已应用的模式，避免每次重建都重复调用平台通道。
  static SystemUiMode? _applied;

  /// 竖屏视频全屏沉浸覆盖：竖屏源全屏仍是竖屏方向，
  /// 只按方向判会恢复状态栏，故全屏期间强制沉浸，
  /// 退出全屏/离开页面必须关掉恢复方向规则。
  static bool _immersiveOverride = false;

  static void setImmersiveOverride(bool value) {
    if (_immersiveOverride == value) return;
    _immersiveOverride = value;
    if (!EnvUtil.isMobile || EnvUtil.isTV()) return;
    _applied = null;
    final mode = value ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge;
    _applied = mode;
    SystemChrome.setEnabledSystemUIMode(mode);
  }

  /// 纯决策函数（可单测）：返回 null 表示不干预系统栏。
  static SystemUiMode? modeFor({required bool isMobile, required bool isTv, required Orientation orientation}) {
    if (!isMobile || isTv) return null;
    return orientation == Orientation.landscape ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge;
  }

  /// 恢复自动横竖屏（竖屏 + 左右横屏）。直播竖屏/横屏按钮、
  /// 播放页全屏都会锁方向，离开那些页面必须释放，否则影视
  /// 首页/详情被残留锁钉死在一个方向不跟随旋转。
  /// TV/桌面没有方向概念，不碰。
  static void restoreAutoOrientation() {
    if (!EnvUtil.isMobile || EnvUtil.isTV()) return;
    setImmersiveOverride(false);
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
  }

  /// 按当前方向应用系统栏模式。重复调用同模式无副作用。
  static void applyForOrientation(Orientation orientation) {
    if (_immersiveOverride) return;
    final mode = modeFor(isMobile: EnvUtil.isMobile, isTv: EnvUtil.isTV(), orientation: orientation);
    if (mode == null || mode == _applied) return;
    _applied = mode;
    SystemChrome.setEnabledSystemUIMode(mode);
  }
}

/// 包住整个应用（Navigator 之上）：方向一变就同步系统栏，
/// 所有路由（首页/详情/播放/设置）共用同一套规则。
class LandscapeImmersive extends StatelessWidget {
  final Widget child;

  const LandscapeImmersive({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    return OrientationBuilder(
      builder: (context, orientation) {
        // 构建期不能直接调平台通道，放到帧后；方向没变时内部去重。
        WidgetsBinding.instance.addPostFrameCallback((_) => SystemUiUtil.applyForOrientation(orientation));
        return child;
      },
    );
  }
}
