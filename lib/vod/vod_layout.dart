import 'package:dpad/dpad.dart';
import 'package:material_ui/material_ui.dart';

import '../util/env_util.dart';

/// 影视界面的三种形态，和直播源同一套分工：
/// - [phonePortrait] 手机竖屏：触摸优先，顶部栏 + 右上角设置，
///   没有遥控器，不按遥控焦点设计；
/// - [phoneLandscape] 手机横屏：大屏布局，左侧栏导航，
///   触摸与方向键都能用；
/// - [tv] 安卓 TV：永远大屏遥控 UI，焦点高亮放大、字号间距更大。
enum VodForm { phonePortrait, phoneLandscape, tv }

VodForm vodFormOf(BuildContext context) {
  if (EnvUtil.isTV()) return VodForm.tv;
  // 桌面端按大屏处理（键盘方向键导航），手机按横竖屏切换。
  if (!EnvUtil.isMobile) return VodForm.tv;
  return MediaQuery.orientationOf(context) == Orientation.portrait ? VodForm.phonePortrait : VodForm.phoneLandscape;
}

extension VodFormX on VodForm {
  bool get isPortrait => this == VodForm.phonePortrait;
  bool get isTv => this == VodForm.tv;

  /// 大屏形态（横屏/TV）走遥控焦点；竖屏纯触摸。
  bool get usesRemoteFocus => !isPortrait;

  /// 页面左右边距：电视要留安全区，竖屏贴边。
  double get pagePadding => switch (this) {
    VodForm.phonePortrait => 16,
    VodForm.phoneLandscape => 24,
    VodForm.tv => 48,
  };

  /// 海报网格列数。
  int posterColumns(double width) => switch (this) {
    VodForm.phonePortrait => width < 360 ? 3 : 3,
    VodForm.phoneLandscape => width > 1000 ? 6 : 5,
    VodForm.tv => width > 1500 ? 7 : 6,
  };
}

/// 影视深色配色，首页/详情/播放控制层统一。
abstract final class VodColors {
  static const background = Color(0xFF0B0D10);
  static const surface = Color(0xFF161A20);
  static const surfaceHigh = Color(0xFF1F242D);
  static const accent = Color(0xFFFF3B47);
  static const score = Color(0xFFFFB020);
  static const textPrimary = Colors.white;
  static const textSecondary = Color(0xFF9AA3AF);
  static const divider = Color(0xFF232830);
}

/// 影视 UI 动效统一参数：时长克制、曲线一致，低端盒子也跑得动。
/// 只用位移/缩放/透明度，不做重模糊和大面积阴影动画。
abstract final class VodMotion {
  static const fast = Duration(milliseconds: 180);
  static const normal = Duration(milliseconds: 260);
  static const slow = Duration(milliseconds: 340);
  static const curve = Curves.easeOutCubic;

  /// 系统开了「减少动画」时直接到位，不播动画。
  static bool reduced(BuildContext context) => MediaQuery.disableAnimationsOf(context);
  static Duration duration(BuildContext context, Duration value) => reduced(context) ? Duration.zero : value;
}

/// 触摸按压反馈：按下缩到 0.96，松开/取消回弹。
/// 用 Listener 旁听指针，不抢子件的点击/滚动手势。
class VodPressable extends StatefulWidget {
  final Widget child;
  final double pressedScale;
  final bool enabled;
  const VodPressable({super.key, required this.child, this.pressedScale = 0.96, this.enabled = true});

  @override
  State<VodPressable> createState() => _VodPressableState();
}

class _VodPressableState extends State<VodPressable> {
  bool _pressed = false;

  void _set(bool value) {
    if (widget.enabled && _pressed != value) setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: (_) => _set(true),
      onPointerUp: (_) => _set(false),
      onPointerCancel: (_) => _set(false),
      child: AnimatedScale(
        scale: _pressed ? widget.pressedScale : 1.0,
        duration: VodMotion.duration(context, const Duration(milliseconds: 130)),
        curve: VodMotion.curve,
        child: widget.child,
      ),
    );
  }
}

/// 内容入场：淡入 + 轻微上浮，按序号错开一点。
/// 同一个 [id] 只播一次，列表滚动回收重建时不再反复触发；
/// 序号太靠后（首屏之外）直接显示，避免滚动时一片片闪。
class VodFadeSlideIn extends StatefulWidget {
  final Widget child;
  final int index;

  /// 入场去重标识（如源+栏目+条目 id）；为空时每次构建都播。
  final String? id;
  const VodFadeSlideIn({super.key, required this.child, this.index = 0, this.id});

  @override
  State<VodFadeSlideIn> createState() => _VodFadeSlideInState();
}

class _VodFadeSlideInState extends State<VodFadeSlideIn> with SingleTickerProviderStateMixin {
  static final Set<String> _seen = {};
  AnimationController? _controller;
  late final bool _animate;

  @override
  void initState() {
    super.initState();
    final id = widget.id;
    _animate = widget.index < 12 && (id == null || !_seen.contains(id));
    if (id != null) {
      if (_seen.length > 600) _seen.clear();
      _seen.add(id);
    }
    if (_animate) {
      _controller = AnimationController(vsync: this, duration: const Duration(milliseconds: 420))..forward();
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    if (!_animate || controller == null || VodMotion.reduced(context)) return widget.child;
    // 每个序号延迟约 45ms 开始，整体仍在半秒内收尾。
    final start = (widget.index * 0.11).clamp(0.0, 0.55);
    final animation = CurvedAnimation(
      parent: controller,
      curve: Interval(start, 1, curve: VodMotion.curve),
    );
    return FadeTransition(
      opacity: animation,
      child: SlideTransition(
        position: Tween(begin: const Offset(0, 0.045), end: Offset.zero).animate(animation),
        child: widget.child,
      ),
    );
  }
}

/// 页面转场：淡入 + 轻微上浮缩放，返回时反向。
/// 首页→详情、详情→播放共用，替代默认生硬跳转。
class VodPageRoute<T> extends PageRouteBuilder<T> {
  VodPageRoute({required WidgetBuilder builder})
    : super(
        transitionDuration: VodMotion.slow,
        reverseTransitionDuration: const Duration(milliseconds: 260),
        pageBuilder: (context, animation, secondaryAnimation) => builder(context),
        transitionsBuilder: (context, animation, secondaryAnimation, child) {
          if (VodMotion.reduced(context)) return child;
          final curved = CurvedAnimation(parent: animation, curve: VodMotion.curve, reverseCurve: Curves.easeInCubic);
          return FadeTransition(
            opacity: curved,
            child: SlideTransition(
              position: Tween(begin: const Offset(0, 0.035), end: Offset.zero).animate(curved),
              child: ScaleTransition(scale: Tween(begin: 0.985, end: 1.0).animate(curved), child: child),
            ),
          );
        },
      );
}

/// 骨架屏：海报形状的占位块呼吸式明暗，不用模糊扫光，低端机也流畅。
class VodSkeleton extends StatefulWidget {
  /// 竖屏首页栏目行骨架（标题条 + 一行海报），false 为海报网格骨架。
  final bool sectionRows;
  const VodSkeleton({super.key, this.sectionRows = false});

  @override
  State<VodSkeleton> createState() => _VodSkeletonState();
}

class _VodSkeletonState extends State<VodSkeleton> with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(vsync: this, duration: const Duration(milliseconds: 900))
    ..repeat(reverse: true);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Widget _block({double? width, double? height, double radius = 8}) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) => Opacity(opacity: 0.45 + _controller.value * 0.4, child: child),
      child: Container(
        width: width,
        height: height,
        decoration: BoxDecoration(color: VodColors.surfaceHigh, borderRadius: BorderRadius.circular(radius)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final form = vodFormOf(context);
    if (VodMotion.reduced(context)) {
      return const Center(child: CircularProgressIndicator(color: VodColors.accent));
    }
    // 海报占位要和真实卡片同形：用 Stack 把色块铺满 2:3 区域。
    Widget card() => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AspectRatio(
          aspectRatio: 2 / 3,
          child: _block(radius: form.isPortrait ? 8 : 12),
        ),
        const SizedBox(height: 8),
        _block(height: 13, radius: 4),
        const SizedBox(height: 6),
        FractionallySizedBox(widthFactor: 0.6, child: _block(height: 11, radius: 4)),
      ],
    );
    if (widget.sectionRows) {
      return ListView(
        physics: const NeverScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(form.isPortrait ? 12 : form.pagePadding, 14, form.isPortrait ? 12 : form.pagePadding, 20),
        children: [
          for (var section = 0; section < 3; section++) ...[
            Row(
              children: [
                Container(
                  width: 4,
                  height: 18,
                  decoration: BoxDecoration(color: VodColors.accent, borderRadius: BorderRadius.circular(2)),
                ),
                const SizedBox(width: 8),
                _block(width: 96, height: 17, radius: 4),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var i = 0; i < 3; i++) ...[if (i > 0) const SizedBox(width: 8), Expanded(child: card())],
              ],
            ),
            const SizedBox(height: 22),
          ],
        ],
      );
    }
    final width = MediaQuery.sizeOf(context).width;
    return GridView.builder(
      physics: const NeverScrollableScrollPhysics(),
      padding: EdgeInsets.fromLTRB(form.pagePadding, 12, form.pagePadding, 20),
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: form.posterColumns(width),
        crossAxisSpacing: form.isTv ? 20 : 12,
        mainAxisSpacing: form.isTv ? 24 : 16,
        childAspectRatio: 0.60,
      ),
      itemCount: form.posterColumns(width) * 2,
      itemBuilder: (context, index) => card(),
    );
  }
}

/// 带按压回弹的图标按钮（搜索/设置/播放控制层通用）。
class VodIconButton extends StatelessWidget {
  final IconData icon;
  final String? tooltip;
  final VoidCallback? onPressed;
  final Color? color;
  final double size;
  const VodIconButton({super.key, required this.icon, this.tooltip, this.onPressed, this.color, this.size = 24});

  @override
  Widget build(BuildContext context) {
    return VodPressable(
      pressedScale: 0.88,
      enabled: onPressed != null,
      child: IconButton(
        tooltip: tooltip,
        onPressed: onPressed,
        icon: AnimatedSwitcher(
          duration: VodMotion.duration(context, VodMotion.fast),
          transitionBuilder: (child, animation) => ScaleTransition(
            scale: animation,
            child: FadeTransition(opacity: animation, child: child),
          ),
          child: Icon(icon, key: ValueKey(icon), size: size, color: color),
        ),
      ),
    );
  }
}

/// 胶囊选项（源 Tab / 分类 / 线路 / 选集通用）。
/// 竖屏纯触摸；大屏可遥控聚焦，焦点时红底放大。
class VodChip extends StatelessWidget {
  final String title;
  final bool selected;
  final bool autofocus;
  final bool enabled;
  final IconData? icon;
  final VoidCallback? onTap;

  /// 大屏遥控焦点变化回调（源 Tab 居中滚动用）；竖屏不触发。
  final ValueChanged<bool>? onFocusChange;
  const VodChip({
    super.key,
    required this.title,
    this.selected = false,
    this.autofocus = false,
    this.enabled = true,
    this.icon,
    this.onTap,
    this.onFocusChange,
  });

  @override
  Widget build(BuildContext context) {
    final form = vodFormOf(context);
    Widget chip(bool focused, [bool pressed = false]) {
      final bg = !enabled
          ? VodColors.surface
          : selected
          ? VodColors.accent
          : focused
          ? VodColors.surfaceHigh
          : VodColors.surface;
      final fg = !enabled
          ? VodColors.textSecondary.withValues(alpha: 0.5)
          : selected || focused
          ? Colors.white
          : VodColors.textSecondary;
      return AnimatedScale(
        scale: pressed ? 0.94 : (focused ? 1.07 : 1.0),
        duration: VodMotion.duration(context, const Duration(milliseconds: 180)),
        curve: VodMotion.curve,
        child: AnimatedContainer(
          duration: VodMotion.duration(context, VodMotion.normal),
          curve: VodMotion.curve,
          padding: EdgeInsets.symmetric(horizontal: form.isTv ? 22 : 16, vertical: form.isPortrait ? 9 : 10),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: focused ? Colors.white : Colors.transparent, width: 2),
            boxShadow: focused ? [BoxShadow(color: VodColors.accent.withValues(alpha: 0.45), blurRadius: 18)] : null,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                TweenAnimationBuilder<Color?>(
                  tween: ColorTween(end: fg),
                  duration: VodMotion.duration(context, VodMotion.normal),
                  builder: (context, color, child) => Icon(icon, size: 16, color: color),
                ),
                const SizedBox(width: 6),
              ],
              AnimatedDefaultTextStyle(
                duration: VodMotion.duration(context, VodMotion.normal),
                curve: VodMotion.curve,
                style: TextStyle(color: fg, fontSize: form.isTv ? 17 : 14, fontWeight: selected ? FontWeight.w600 : FontWeight.normal),
                child: Text(title),
              ),
            ],
          ),
        ),
      );
    }

    if (form.isPortrait) {
      return VodPressable(
        pressedScale: 0.94,
        enabled: enabled,
        child: InkWell(onTap: enabled ? onTap : null, borderRadius: BorderRadius.circular(999), child: chip(false)),
      );
    }
    return DpadFocusable(
      autofocus: autofocus,
      tapToSelect: false,
      onFocusChange: onFocusChange,
      onSelect: enabled ? onTap : null,
      builder: (context, state, child) => GestureDetector(onTap: enabled ? onTap : null, child: chip(state.focused, state.pressed)),
      child: GestureDetector(onTap: enabled ? onTap : null, child: chip(false)),
    );
  }
}

/// 大屏焦点外壳：海报卡、频道卡等可聚焦元素共用。
/// 竖屏直接返回子件（纯触摸），不引入遥控焦点。
class VodFocusShell extends StatelessWidget {
  final bool autofocus;
  final VoidCallback? onTap;
  final double radius;
  final Widget child;
  const VodFocusShell({super.key, this.autofocus = false, this.onTap, this.radius = 12, required this.child});

  @override
  Widget build(BuildContext context) {
    final form = vodFormOf(context);
    if (form.isPortrait) {
      // 竖屏纯触摸：按下缩放回弹，松开恢复。
      return VodPressable(
        enabled: onTap != null,
        child: InkWell(onTap: onTap, borderRadius: BorderRadius.circular(radius), child: child),
      );
    }
    return DpadFocusable(
      autofocus: autofocus,
      // 触摸走内层 GestureDetector，避免一次点击触发两次叠页。
      tapToSelect: false,
      onSelect: onTap,
      builder: (context, state, _) => AnimatedScale(
        scale: state.pressed ? 0.97 : (state.focused ? 1.05 : 1.0),
        duration: VodMotion.duration(context, const Duration(milliseconds: 210)),
        curve: VodMotion.curve,
        child: GestureDetector(
          onTap: onTap,
          child: AnimatedContainer(
            duration: VodMotion.duration(context, VodMotion.normal),
            curve: VodMotion.curve,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(radius),
              border: Border.all(color: state.focused ? Colors.white : Colors.transparent, width: 2.5),
              boxShadow: state.focused
                  ? [BoxShadow(color: VodColors.accent.withValues(alpha: 0.5), blurRadius: 24, spreadRadius: 1)]
                  : null,
            ),
            child: child,
          ),
        ),
      ),
      child: child,
    );
  }
}

/// 分区标题：红色竖条 + 标题 + 数量。
class VodSectionHeader extends StatelessWidget {
  final String title;
  final int? count;
  const VodSectionHeader({super.key, required this.title, this.count});

  @override
  Widget build(BuildContext context) {
    final form = vodFormOf(context);
    return Row(
      children: [
        Container(
          width: 4,
          height: form.isTv ? 24 : 18,
          decoration: BoxDecoration(color: VodColors.accent, borderRadius: BorderRadius.circular(2)),
        ),
        const SizedBox(width: 10),
        Text(
          title,
          style: TextStyle(fontSize: form.isTv ? 24 : 18, fontWeight: FontWeight.w700, color: VodColors.textPrimary),
        ),
        if (count != null) ...[
          const SizedBox(width: 8),
          Text('$count', style: const TextStyle(fontSize: 13, color: VodColors.textSecondary)),
        ],
      ],
    );
  }
}

/// 空状态 / 错误状态统一呈现，带可选操作按钮。
class VodEmptyState extends StatelessWidget {
  final IconData icon;
  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;
  const VodEmptyState({super.key, required this.icon, required this.message, this.actionLabel, this.onAction});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 40),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 56, color: VodColors.textSecondary.withValues(alpha: 0.6)),
            const SizedBox(height: 16),
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(color: VodColors.textSecondary, height: 1.5),
            ),
            if (actionLabel != null && onAction != null) ...[
              const SizedBox(height: 20),
              VodChip(title: actionLabel!, selected: true, autofocus: true, onTap: onAction),
            ],
          ],
        ),
      ),
    );
  }
}
