import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../generated/l10n.dart';
import '../util/env_util.dart';
import 'app_toast.dart';

/// 首页内层返回处理：返回 true 表示这一层已关闭（如频道抽屉、
/// 影视分类），本次返回到此为止，不再往下走。
typedef TvBackLayerHandler = bool Function();

/// 首页内层（非路由）的返回层注册表。
///
/// 抽屉/分类这类内层不是路由，系统返回不会自动关它们——不拦截
/// 就会直接落到根路由把应用退出。内层打开时注册、关闭/销毁时
/// 注销，[TvBackScope] 按后注册先处理逐层关闭。
abstract final class TvBackLayers {
  static final List<TvBackLayerHandler> _handlers = [];

  static void register(TvBackLayerHandler handler) {
    if (!_handlers.contains(handler)) _handlers.add(handler);
  }

  static void unregister(TvBackLayerHandler handler) => _handlers.remove(handler);

  /// 逐层询问内层，任一层关闭了就停。
  static bool handle() {
    for (final handler in _handlers.reversed.toList()) {
      if (handler()) return true;
    }
    return false;
  }
}

/// TV 首页返回作用域：一层层 pop，最后一层双击才退出。
///
/// - 栈上有路由（设置/详情/播放/搜索/弹窗/线路面板）时，
///   返回先 pop 顶层路由，本作用域在根路由不会被触发；
/// - 根路由上还有内层（频道抽屉/影视分类）时，先关内层；
/// - 只剩最后一层时，首次返回提示「再按一次返回退出」，
///   窗口期内再按一次才退出应用，超时重新计数。
///
/// 只在安卓 TV 生效；手机/桌面返回行为不变。
class TvBackScope extends StatefulWidget {
  final Widget child;
  final bool enabled;

  const TvBackScope({super.key, required this.child, this.enabled = true});

  @override
  State<TvBackScope> createState() => _TvBackScopeState();
}

/// 最近一次 pop 回首页（第一层）的时刻，由首页路由观察者写入。
///
/// TV 返回键会被分发两次（键事件 + 系统 popRoute）：第一次 pop
/// 上层路由回首页，第二次紧接着落到首页 PopScope，若不拦截就会
/// 在刚回到首页的同时误报「再按一次退出」。守卫窗口内忽略。
DateTime? tvLastPopToHomeAt;

class _TvBackScopeState extends State<TvBackScope> {
  static const _exitWindow = Duration(seconds: 2);
  static const _popToHomeGuard = Duration(milliseconds: 500);

  /// 同一次返回键重复分发的防抖窗口（与 pop 回首页守卫同宽）。
  ///
  /// 频道列表关了却同时误报退出的真因不在这里：面板曾自带返回键
  /// 处理，键事件先关抽屉（绕过本作用域、防抖记不到时刻），随后
  /// 系统 popRoute 到这里时内层已无可关才误报。已改为 TV 返回只
  /// 走本作用域（见 channel_list_panel 的 _onKeyEvent）。防抖保留
  /// 作保险：窗口内的重复分发一律忽略，真正的第二次按键（看到
  /// 提示后再按）不受影响。
  static const _backDebounce = Duration(milliseconds: 500);

  Timer? _exitTimer;
  bool _exitArmed = false;
  DateTime? _lastBackAt;

  @override
  void dispose() {
    _exitTimer?.cancel();
    super.dispose();
  }

  void _onBack() {
    if (!widget.enabled) return;
    // 本路由不是当前顶层时不处理（上层路由先 pop）。
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return;
    // 刚 pop 回首页的那次返回不算数：同一次按键的第二次分发
    // 落到这里时上层刚被 pop，提示退出就是误报。
    final now = DateTime.now();
    final poppedAt = tvLastPopToHomeAt;
    if (poppedAt != null && now.difference(poppedAt) < _popToHomeGuard) return;
    if (route?.secondaryAnimation?.status == AnimationStatus.reverse) return;
    // 同一次按键的第二次分发直接忽略（见 [_backDebounce]）：
    // 第一次已关内层/武装退出，第二次进来只会误报或误退。
    final lastBackAt = _lastBackAt;
    if (lastBackAt != null && now.difference(lastBackAt) < _backDebounce) return;
    _lastBackAt = now;
    // 内层先关一层，并取消已武装的退出，避免关抽屉后紧接着的
    // 一次返回被误判为第二次退出。
    if (TvBackLayers.handle()) {
      _exitTimer?.cancel();
      _exitArmed = false;
      return;
    }
    if (_exitArmed) {
      _exitTimer?.cancel();
      _exitArmed = false;
      SystemNavigator.pop();
      return;
    }
    _exitArmed = true;
    AppToast.show(S.current.pressBackAgainToExit);
    _exitTimer?.cancel();
    _exitTimer = Timer(_exitWindow, () => _exitArmed = false);
  }

  @override
  Widget build(BuildContext context) {
    if (!EnvUtil.isTV() || !widget.enabled) return PopScope<void>(canPop: true, child: widget.child);
    return PopScope<void>(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _onBack();
      },
      child: widget.child,
    );
  }
}
