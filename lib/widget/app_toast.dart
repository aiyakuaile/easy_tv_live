import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../util/app_theme.dart';
import '../util/env_util.dart';

/// Toast 语义：图标与描边色按此区分。
enum AppToastKind {
  /// 一般提示：主题色信息图标。
  info,

  /// 成功：主题色对勾图标。
  success,

  /// 失败：语义红感叹号图标（不跟主题色，错误要一眼可辨）。
  error,
}

/// 全应用统一 Toast：深色圆角胶囊 + 主题色图标/描边，
/// 淡入上滑，底部居中（不挡底部控制条），TV 大字号。
///
/// 走根 Navigator 的 Overlay，不依赖调用方 context，
/// 直播/影视/设置/工具类都走这里，不再各用各的样式。
/// 新提示替换旧提示，不排队堆叠。
abstract final class AppToast {
  /// 根 Navigator key，main 的 MaterialApp 挂上后才能弹。
  static final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();

  static OverlayEntry? _entry;
  static Timer? _timer;
  static _AppToastState? _state;

  static void show(String message, {AppToastKind kind = AppToastKind.info, bool top = false}) {
    final overlay = navigatorKey.currentState?.overlay;
    if (overlay == null || message.trim().isEmpty) return;
    _timer?.cancel();
    _entry?.remove();
    _entry = null;
    _state = null;

    late final OverlayEntry entry;
    entry = OverlayEntry(
      builder: (context) => _AppToast(message: message, kind: kind, top: top, onState: (state) => _state = state),
    );
    _entry = entry;
    overlay.insert(entry);

    // 长文案多停一会儿，短提示 2 秒。
    final duration = Duration(milliseconds: message.length > 24 ? 3200 : 2000);
    _timer = Timer(duration, () => _dismiss(entry));
  }

  static void success(String message) => show(message, kind: AppToastKind.success);

  static void error(String message) => show(message, kind: AppToastKind.error);

  static Future<void> _dismiss(OverlayEntry entry) async {
    if (_entry != entry) return;
    await _state?.hide();
    if (_entry == entry) {
      entry.remove();
      _entry = null;
      _state = null;
    }
  }
}

class _AppToast extends StatefulWidget {
  final String message;
  final AppToastKind kind;
  final bool top;
  final ValueChanged<_AppToastState> onState;

  const _AppToast({required this.message, required this.kind, required this.top, required this.onState});

  @override
  State<_AppToast> createState() => _AppToastState();
}

class _AppToastState extends State<_AppToast> with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _fade;
  late final Animation<Offset> _slide;

  @override
  void initState() {
    super.initState();
    widget.onState(this);
    _controller = AnimationController(vsync: this, duration: const Duration(milliseconds: 260));
    final curve = CurvedAnimation(parent: _controller, curve: Curves.easeOutCubic);
    _fade = curve;
    // 底部提示上滑入场，顶部提示下滑入场。
    _slide = Tween<Offset>(begin: Offset(0, widget.top ? -0.6 : 0.6), end: Offset.zero).animate(curve);
    _controller.forward();
  }

  Future<void> hide() async {
    if (!mounted) return;
    await _controller.reverse();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isTv = EnvUtil.isTV();
    final media = MediaQuery.of(context);
    final isPortrait = media.orientation == Orientation.portrait;
    final accent = switch (widget.kind) {
      AppToastKind.error => const Color(0xFFFF5252),
      _ => AppTheme.accent,
    };
    final icon = switch (widget.kind) {
      AppToastKind.success => Icons.check_circle_rounded,
      AppToastKind.error => Icons.error_rounded,
      AppToastKind.info => Icons.info_rounded,
    };

    return IgnorePointer(
      child: Align(
        alignment: widget.top ? Alignment.topCenter : Alignment.bottomCenter,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            24,
            // 顶部提示避开竖屏状态栏；横屏沉浸式不留安全区。
            widget.top ? 24 + (isPortrait ? media.viewPadding.top : 0) : 0,
            24,
            // 底部提示抬高到控制条上方；竖屏避手势条，
            // 横屏沉浸式不避（与既有逻辑一致）。
            widget.top ? 0 : (isTv ? 72 : 88) + (isPortrait ? media.viewPadding.bottom : 0),
          ),
          child: FadeTransition(
            opacity: _fade,
            child: SlideTransition(
              position: _slide,
              child: Semantics(
                liveRegion: true,
                child: Container(
                  constraints: BoxConstraints(maxWidth: isTv ? 720 : 520),
                  padding: EdgeInsets.symmetric(horizontal: isTv ? 24 : 18, vertical: isTv ? 16 : 12),
                  decoration: BoxDecoration(
                    color: const Color(0xFF1F242D).withValues(alpha: 0.94),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: accent.withValues(alpha: 0.45)),
                    boxShadow: const [BoxShadow(color: Color(0x66000000), blurRadius: 18, offset: Offset(0, 6))],
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(icon, size: isTv ? 28 : 20, color: accent),
                      SizedBox(width: isTv ? 14 : 10),
                      Flexible(
                        child: Text(
                          widget.message,
                          style: TextStyle(color: Colors.white, fontSize: isTv ? 21 : 15, fontWeight: FontWeight.w600, height: 1.3, decoration: TextDecoration.none),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
