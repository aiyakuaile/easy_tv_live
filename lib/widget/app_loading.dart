import 'dart:math' as math;

import 'package:flutter/scheduler.dart' show SchedulerPhase;
import 'package:material_ui/material_ui.dart';

import '../util/app_theme.dart';
import '../util/env_util.dart';
import 'app_toast.dart';

/// 全应用统一 loading 样式：一套组件覆盖所有加载场景，
/// 不再各用各的（EasyLoading / SpinKit / Material 转圈混用）。
///
/// - [AppLoadingIndicator]：转圈。主题色圆弧 + 同色淡轨，圆头端点；
/// - [AppLoadingBar]：进度条。圆角轨道 + 主题色填充；
/// - [AppShimmer]：骨架屏微光斜扫；
/// - [AppLoading]：全局浮层（原 EasyLoading 的替代），
///   深色卡片 + 转圈 + 文案，与 AppToast 同一视觉语言。
///
/// 颜色全部读 [AppTheme]，切换主题色即时跟随；
/// 系统「减少动画」时静态呈现，不转圈、不扫光。

/// 统一转圈：主题色圆弧在淡轨上旋转。
///
/// [size] 为直径；[strokeWidth] 不给时按直径比例取；
/// [color] 只在主题色底上（如实心按钮内）才需要改白。
class AppLoadingIndicator extends StatefulWidget {
  final double size;
  final double? strokeWidth;
  final Color? color;

  const AppLoadingIndicator({super.key, this.size = 36, this.strokeWidth, this.color});

  @override
  State<AppLoadingIndicator> createState() => _AppLoadingIndicatorState();
}

class _AppLoadingIndicatorState extends State<AppLoadingIndicator> with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(vsync: this, duration: const Duration(milliseconds: 900));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.stop();
    } else if (!_controller.isAnimating) {
      _controller.repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.color ?? AppTheme.accent;
    final stroke = widget.strokeWidth ?? (widget.size * 0.09).clamp(2.0, 4.0);
    return Semantics(
      label: 'loading',
      child: SizedBox(
        width: widget.size,
        height: widget.size,
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, _) => CustomPaint(
            painter: _ArcPainter(progress: _controller.value, color: color, strokeWidth: stroke),
          ),
        ),
      ),
    );
  }
}

class _ArcPainter extends CustomPainter {
  final double progress;
  final Color color;
  final double strokeWidth;

  const _ArcPainter({required this.progress, required this.color, required this.strokeWidth});

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset(strokeWidth / 2, strokeWidth / 2) & Size(size.width - strokeWidth, size.height - strokeWidth);
    final track = Paint()
      ..color = color.withValues(alpha: 0.18)
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth;
    canvas.drawArc(rect, 0, math.pi * 2, false, track);
    final arc = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;
    // 弧长呼吸伸缩 + 匀速旋转，与骨架微光同一节奏感，
    // 比定长弧旋转更有「在加载」的动态。
    final sweep = math.pi * (0.45 + 0.85 * (0.5 - 0.5 * math.cos(progress * math.pi * 2)));
    final start = -math.pi / 2 + progress * math.pi * 2 * 1.5;
    canvas.drawArc(rect, start, sweep, false, arc);
  }

  @override
  bool shouldRepaint(_ArcPainter old) => old.progress != progress || old.color != color || old.strokeWidth != strokeWidth;
}

/// 统一进度条：圆角轨道 + 主题色填充。
///
/// [value] 为 null 时是不确定进度（一段填充来回滑动）；
/// 下载/音量/观看进度等确定值直接传 0~1。
class AppLoadingBar extends StatefulWidget {
  final double? value;
  final double height;
  final Color? color;
  final Color? trackColor;
  final double? borderRadius;

  const AppLoadingBar({super.key, this.value, this.height = 4, this.color, this.trackColor, this.borderRadius});

  @override
  State<AppLoadingBar> createState() => _AppLoadingBarState();
}

class _AppLoadingBarState extends State<AppLoadingBar> with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(vsync: this, duration: const Duration(milliseconds: 1200));

  bool get _indeterminate => widget.value == null;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncAnimation();
  }

  @override
  void didUpdateWidget(AppLoadingBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncAnimation();
  }

  void _syncAnimation() {
    if (!_indeterminate || MediaQuery.disableAnimationsOf(context)) {
      _controller.stop();
    } else if (!_controller.isAnimating) {
      _controller.repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.color ?? AppTheme.accent;
    final track = widget.trackColor ?? Colors.white.withValues(alpha: 0.12);
    final radius = BorderRadius.circular(widget.borderRadius ?? widget.height / 2);
    return ClipRRect(
      borderRadius: radius,
      child: SizedBox(
        height: widget.height,
        child: ColoredBox(
          color: track,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final width = constraints.maxWidth;
              if (!_indeterminate) {
                return Align(
                  alignment: Alignment.centerLeft,
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 200),
                    curve: Curves.easeOutCubic,
                    width: width * widget.value!.clamp(0.0, 1.0),
                    color: color,
                  ),
                );
              }
              return AnimatedBuilder(
                animation: _controller,
                builder: (context, _) {
                  // 填充段占 40% 宽，从左外滑到右外，扫完停顿再下一轮。
                  final t = (_controller.value / 0.8).clamp(0.0, 1.0);
                  final segment = width * 0.4;
                  final left = -segment + t * (width + segment);
                  return Stack(
                    children: [
                      Positioned(
                        left: left,
                        top: 0,
                        bottom: 0,
                        width: segment,
                        child: DecoratedBox(
                          decoration: BoxDecoration(color: color, borderRadius: radius),
                        ),
                      ),
                    ],
                  );
                },
              );
            },
          ),
        ),
      ),
    );
  }
}

/// 骨架屏微光：一道低亮斜光扫过占位块（srcATop 只提亮块本身，
/// 不染背景空隙），扫完停顿再下一轮；减少动画时完全静态。
/// 首页/分类/详情骨架共用，节奏与亮度一致。
class AppShimmer extends StatefulWidget {
  final Widget child;

  const AppShimmer({super.key, required this.child});

  @override
  State<AppShimmer> createState() => _AppShimmerState();
}

class _AppShimmerState extends State<AppShimmer> with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(vsync: this, duration: const Duration(milliseconds: 1500));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.stop();
    } else if (!_controller.isAnimating) {
      _controller.repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context)) return widget.child;
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, child) {
          // 前 70% 时间扫过，后 30% 停顿，避免一直闪。
          final t = (_controller.value / 0.7).clamp(0.0, 1.0);
          final x = -1.2 + t * 2.4;
          return ShaderMask(
            blendMode: BlendMode.srcATop,
            shaderCallback: (rect) => LinearGradient(
              begin: Alignment(x - 0.55, -0.35),
              end: Alignment(x + 0.55, 0.35),
              colors: [Colors.white.withValues(alpha: 0), Colors.white.withValues(alpha: 0.13), Colors.white.withValues(alpha: 0)],
            ).createShader(rect),
            child: child,
          );
        },
        child: widget.child,
      ),
    );
  }
}

/// 全局 loading 浮层：深色圆角卡片 + [AppLoadingIndicator] + 文案，
/// 与 AppToast 同一视觉语言（同底色、同主题色描边）。
///
/// 走根 Navigator 的 Overlay，不依赖调用方 context；
/// 引用计数：嵌套 show（页面 show 里又触发 HttpUtil show）时
/// 内层 dismiss 不会把外层的一起关掉，全部 dismiss 才消失；
/// 没有 show 的多余 dismiss 直接忽略，不会误关别人的。
/// 显示期间拦截触摸（与原 EasyLoading userInteractions=false 一致），
/// 避免加载中重复点按。
abstract final class AppLoading {
  static OverlayEntry? _entry;
  static int _count = 0;
  static String? _status;
  static bool _syncScheduled = false;

  static void show({String? status}) {
    _count++;
    if (status != null) _status = status;
    _sync();
  }

  static void dismiss() {
    if (_count > 0) _count--;
    if (_count == 0) _status = null;
    _sync();
  }

  static void _sync() {
    // show/dismiss 可能在 build 期被调用（如字体页 initState 里发请求，
    // HttpUtil 同步 show）：此时 insert/remove/markNeedsBuild 都会对
    // Overlay 做 build 期 setState 而抛错。非空闲阶段一律延后到帧后
    // 再同步，计数与文案已先记下，帧后按最新状态呈现；
    // 期间 show/dismiss 抵消到 0 就不再弹。postFrameCallbacks 阶段
    // 本身在帧后，允许直接同步，避免回调里再排一帧死循环。
    final phase = WidgetsBinding.instance.schedulerPhase;
    if (phase != SchedulerPhase.idle && phase != SchedulerPhase.postFrameCallbacks) {
      if (!_syncScheduled) {
        _syncScheduled = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _syncScheduled = false;
          _sync();
        });
        WidgetsBinding.instance.scheduleFrame();
      }
      return;
    }
    if (_count == 0) {
      _entry?.remove();
      _entry = null;
      return;
    }
    if (_entry != null) {
      // 已在显示：文案可能变了，标记重建即可。
      _entry!.markNeedsBuild();
      return;
    }
    final overlay = AppToast.navigatorKey.currentState?.overlay;
    if (overlay == null) {
      // Navigator 还没就绪（启动早期）：等下一帧重试，
      // 期间 dismiss 到 0 就不再弹。
      if (!_syncScheduled) {
        _syncScheduled = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _syncScheduled = false;
          _sync();
        });
      }
      return;
    }
    _entry = OverlayEntry(builder: (context) => _AppLoadingOverlay(status: _status));
    overlay.insert(_entry!);
  }
}

class _AppLoadingOverlay extends StatelessWidget {
  final String? status;

  const _AppLoadingOverlay({required this.status});

  @override
  Widget build(BuildContext context) {
    final isTv = EnvUtil.isTV();
    return Positioned.fill(
      child: AbsorbPointer(
        child: Center(
          child: Container(
            constraints: BoxConstraints(maxWidth: isTv ? 480 : 320),
            padding: EdgeInsets.symmetric(horizontal: isTv ? 36 : 28, vertical: isTv ? 30 : 24),
            decoration: BoxDecoration(
              color: const Color(0xFF1F242D).withValues(alpha: 0.94),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: AppTheme.accent.withValues(alpha: 0.45)),
              boxShadow: const [BoxShadow(color: Color(0x66000000), blurRadius: 18, offset: Offset(0, 6))],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                AppLoadingIndicator(size: isTv ? 52 : 40),
                if (status != null && status!.isNotEmpty) ...[
                  SizedBox(height: isTv ? 18 : 14),
                  Text(
                    status!,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.white, fontSize: isTv ? 19 : 15, fontWeight: FontWeight.w600, height: 1.3),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
