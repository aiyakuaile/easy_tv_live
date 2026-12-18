import 'package:dpad/dpad.dart';
import 'package:material_ui/material_ui.dart';

import '../util/app_theme.dart';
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

  /// 强调色跟随用户主题色（设置-外观-主题色），不再写死红。
  /// accent 深底文字/图标/下划线，brandRed 深档徽标/骨架，
  /// brandRedBright 实心填充档（白字可读）；名字保留兼容既有调用。
  static Color get accent => AppTheme.accent;
  static Color get brandRed => AppTheme.deep;
  static Color get brandRedBright => AppTheme.bright;

  /// 猫头鹰奶白色，占位首字/徽标图标用。
  static const cream = Color(0xFFF6E7CE);
  static const score = Color(0xFFFFB020);
  static const textPrimary = Colors.white;
  static const textSecondary = Color(0xFFA9B3C0);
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

/// 猫头鹰标志小图（复用应用内 logo 资产）：占位/空状态/错误状态统一品牌元素。
/// 全站固定 cacheWidth 192，图片缓存只解码一份，海报墙再多占位也不重复解码；
/// [opacity] 走颜色调制压暗，不加 Opacity 图层，低端盒子更省。
class VodOwlMark extends StatelessWidget {
  final double size;
  final double opacity;
  const VodOwlMark({super.key, required this.size, this.opacity = 1});

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(size * 0.24),
      child: Image.asset(
        'assets/images/logo.png',
        width: size,
        height: size,
        cacheWidth: 192,
        fit: BoxFit.cover,
        gaplessPlayback: true,
        color: opacity >= 1 ? null : Color.fromRGBO(255, 255, 255, opacity),
        colorBlendMode: opacity >= 1 ? null : BlendMode.modulate,
      ),
    );
  }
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

  Widget _block({double? width, double? height, double radius = 8, Widget? child}) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) => Opacity(opacity: 0.45 + _controller.value * 0.4, child: child),
      child: Container(
        width: width,
        height: height,
        // 带一点主题色暖意的深色块，和海报占位渐变同调。
        decoration: BoxDecoration(
          color: Color.alphaBlend(VodColors.brandRed.withValues(alpha: 0.16), VodColors.surface),
          borderRadius: BorderRadius.circular(radius),
        ),
        alignment: Alignment.center,
        child: child,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final form = vodFormOf(context);
    if (VodMotion.reduced(context)) {
      return Center(child: CircularProgressIndicator(color: VodColors.brandRedBright));
    }
    // 海报占位要和真实卡片同形：用 Stack 把色块铺满 2:3 区域。
    Widget card() => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AspectRatio(
          aspectRatio: 2 / 3,
          // 海报块中央淡猫头鹰水印，和加载占位同元素，不抢内容。
          child: _block(radius: form.isPortrait ? 8 : 12, child: const VodOwlMark(size: 40, opacity: 0.16)),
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
          ? VodColors.brandRedBright
          : focused
          ? VodColors.surfaceHigh
          : VodColors.surface;
      final fg = !enabled
          ? VodColors.textSecondary.withValues(alpha: 0.72)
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

  /// 长按（触摸长按 / 安卓 TV 遥控长按确认键）回调，如海报快捷菜单。
  /// 传入后遥控确认改为松手触发（dpad 区分短按/长按的既有机制），
  /// 焦点移动不受影响；不传则保持原有按下即触发。
  final VoidCallback? onLongPress;
  final double radius;
  final Widget child;
  const VodFocusShell({super.key, this.autofocus = false, this.onTap, this.onLongPress, this.radius = 12, required this.child});

  @override
  Widget build(BuildContext context) {
    final form = vodFormOf(context);
    if (form.isPortrait) {
      // 竖屏纯触摸：按下缩放回弹，松开恢复。
      return VodPressable(
        enabled: onTap != null,
        child: InkWell(onTap: onTap, onLongPress: onLongPress, borderRadius: BorderRadius.circular(radius), child: child),
      );
    }
    return DpadFocusable(
      autofocus: autofocus,
      // 触摸走内层 GestureDetector，避免一次点击触发两次叠页。
      tapToSelect: false,
      onSelect: onTap,
      onLongSelect: onLongPress,
      builder: (context, state, _) => AnimatedScale(
        scale: state.pressed ? 0.97 : (state.focused ? 1.05 : 1.0),
        duration: VodMotion.duration(context, const Duration(milliseconds: 210)),
        curve: VodMotion.curve,
        child: GestureDetector(
          onTap: onTap,
          onLongPress: onLongPress,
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
          Text(
            '$count',
            style: TextStyle(fontSize: form.isTv ? 15 : 13, color: VodColors.textSecondary),
          ),
        ],
      ],
    );
  }
}

/// 空状态统一呈现：猫头鹰图 + 语义图标小徽标 + 文案，带可选操作按钮。
class VodEmptyState extends StatelessWidget {
  final IconData icon;
  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;
  const VodEmptyState({super.key, required this.icon, required this.message, this.actionLabel, this.onAction});

  @override
  Widget build(BuildContext context) {
    final form = vodFormOf(context);
    final owlSize = form.isTv ? 96.0 : 76.0;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 40),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Stack(
              clipBehavior: Clip.none,
              children: [
                VodOwlMark(size: owlSize),
                Positioned(
                  right: -10,
                  bottom: -10,
                  child: Container(
                    padding: const EdgeInsets.all(7),
                    decoration: BoxDecoration(
                      color: VodColors.surfaceHigh,
                      shape: BoxShape.circle,
                      border: Border.all(color: VodColors.divider),
                    ),
                    child: Icon(icon, size: 18, color: VodColors.cream),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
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

/// 封面/海报图统一组件：渐变占位 → 加载完成淡入 → 失败兜底图。
///
/// 占位是带主题色暖意的深色渐变 + 小猫头鹰图（不是纯色块），加载中不闪白；
/// 失败时同款渐变 + 猫头鹰 + 标题首字，海报墙不出现破图。
/// 头像/频道台标等传了自定义 [fallbackIcon] 的小图不放猫头鹰，
/// 保持图标/首字兜底，只换同调配色。
/// [cacheWidth] 限制解码尺寸，低端盒子内存更稳（海报 360、
/// 横版大图 1280、头像 120 左右即可）。
class VodCoverImage extends StatelessWidget {
  final String url;
  final BoxFit fit;
  final double? width;
  final double? height;
  final int? cacheWidth;

  /// 兜底图上显示的文字（一般传标题，取首字）；为空只显示图标。
  final String fallbackText;
  final IconData fallbackIcon;
  const VodCoverImage({
    super.key,
    required this.url,
    this.fit = BoxFit.cover,
    this.width,
    this.height,
    this.cacheWidth,
    this.fallbackText = '',
    this.fallbackIcon = Icons.movie_outlined,
  });

  Widget _placeholder({required bool failed}) {
    final initial = fallbackText.trim().characters.firstOrNull;
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color.alphaBlend(VodColors.brandRed.withValues(alpha: 0.22), VodColors.surface),
            VodColors.surface,
            Color.alphaBlend(VodColors.brandRed.withValues(alpha: 0.14), VodColors.background),
          ],
          stops: const [0, 0.55, 1],
        ),
      ),
      alignment: Alignment.center,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final shortest = constraints.biggest.shortestSide;
          final m = shortest.isFinite && shortest > 0 ? shortest : 120.0;
          // 头像/台标等自定义图标的小图：保持图标/首字，只换主题配色。
          if (fallbackIcon != Icons.movie_outlined) {
            return failed && initial != null
                ? Text(
                    initial,
                    style: TextStyle(
                      fontSize: (m * 0.42).clamp(14, 34),
                      fontWeight: FontWeight.w700,
                      color: VodColors.cream.withValues(alpha: 0.85),
                    ),
                  )
                : Icon(
                    fallbackIcon,
                    size: (m * 0.5).clamp(16, 40),
                    color: VodColors.cream.withValues(alpha: failed ? 0.75 : 0.45),
                  );
          }
          final owlSize = (m * 0.32).clamp(28, 72).toDouble();
          if (!failed) return VodOwlMark(size: owlSize, opacity: 0.72);
          if (initial == null || m < 72) return VodOwlMark(size: owlSize);
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              VodOwlMark(size: owlSize),
              SizedBox(height: (m * 0.06).clamp(6, 12)),
              Text(
                initial,
                style: TextStyle(
                  fontSize: (m * 0.17).clamp(16, 30),
                  fontWeight: FontWeight.w700,
                  color: VodColors.cream.withValues(alpha: 0.9),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (url.isEmpty) return _placeholder(failed: true);
    return Image.network(
      url,
      fit: fit,
      width: width,
      height: height,
      cacheWidth: cacheWidth,
      // 首帧没到之前显示渐变占位，到了淡入，不硬蹦。
      frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
        if (wasSynchronouslyLoaded) return child;
        return Stack(
          fit: StackFit.passthrough,
          children: [
            Positioned.fill(child: _placeholder(failed: false)),
            AnimatedOpacity(
              opacity: frame == null ? 0 : 1,
              duration: VodMotion.duration(context, VodMotion.normal),
              curve: VodMotion.curve,
              child: child,
            ),
          ],
        );
      },
      errorBuilder: (_, _, _) => _placeholder(failed: true),
    );
  }
}

/// 滚动预加载相邻封面：列表构建到哪就提前解码后面几张，
/// 滑过去直接显示。全局去重 + 总量封顶，避免低端盒子爆内存；
/// 预加载失败静默（正式显示时还会走兜底图）。
abstract final class VodCoverPrecache {
  static final Set<String> _done = {};
  static const int _cap = 240;

  static void precache(BuildContext context, Iterable<String> urls, {int cacheWidth = 360}) {
    for (final url in urls) {
      if (url.isEmpty || _done.contains(url)) continue;
      if (_done.length >= _cap) _done.clear();
      _done.add(url);
      precacheImage(ResizeImage(NetworkImage(url), width: cacheWidth), context, onError: (_, _) {});
    }
  }
}

/// 把插件/网络异常翻成用户能看懂的话（统一错误样式共用）。
String vodFriendlyError(Object error) {
  final text = error.toString();
  if (text.contains('NETWORK') || text.contains('SocketException') || text.contains('Connection') || text.contains('下载失败')) {
    return '网络异常，请检查网络后重试';
  }
  if (text.contains('TIMEOUT') || text.contains('超时')) return '源响应超时，请稍后重试';
  if (text.contains('UNSUPPORTED') || text.contains('不支持')) return '该源暂不支持此功能';
  if (text.contains('LOAD_FAILED') || text.contains('插件')) return '该源加载失败，可能已失效';
  // 去掉 "CODE: " 前缀，只留人话部分；太长截断，避免把堆栈贴到界面上。
  final message = text.replaceFirst(RegExp(r'^[A-Z_]+:\s*'), '').trim();
  if (message.isEmpty) return '加载失败，请重试';
  return message.length > 80 ? '${message.substring(0, 80)}…' : message;
}

/// 统一错误状态（首页/详情/搜索/分类共用）：猫头鹰图 + 断网徽标 + 标题 + 原因 + 重试。
/// 重试按钮大屏可遥控聚焦（autofocus），竖屏触摸。
class VodErrorState extends StatelessWidget {
  final String title;
  final Object? error;
  final VoidCallback? onRetry;
  const VodErrorState({super.key, this.title = '加载失败', this.error, this.onRetry});

  @override
  Widget build(BuildContext context) {
    final form = vodFormOf(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 40),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Stack(
              clipBehavior: Clip.none,
              children: [
                VodOwlMark(size: form.isTv ? 104 : 84),
                Positioned(
                  right: -10,
                  bottom: -10,
                  child: Container(
                    padding: const EdgeInsets.all(7),
                    decoration: BoxDecoration(color: VodColors.brandRed, shape: BoxShape.circle),
                    child: const Icon(Icons.cloud_off_outlined, size: 18, color: VodColors.cream),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            Text(
              title,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: form.isTv ? 24 : 18, fontWeight: FontWeight.w700, color: VodColors.textPrimary),
            ),
            if (error != null) ...[
              const SizedBox(height: 8),
              Text(
                vodFriendlyError(error!),
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: form.isTv ? 17 : 14, color: VodColors.textSecondary, height: 1.5),
              ),
            ],
            if (onRetry != null) ...[
              const SizedBox(height: 22),
              VodChip(title: '重试', icon: Icons.refresh, selected: true, autofocus: true, onTap: onRetry),
            ],
          ],
        ),
      ),
    );
  }
}

/// 保留已加载内容时的顶部错误条：内容不白屏，错误可见可重试。
class VodInlineError extends StatelessWidget {
  final Object error;
  final VoidCallback? onRetry;
  const VodInlineError({super.key, required this.error, this.onRetry});

  @override
  Widget build(BuildContext context) {
    final form = vodFormOf(context);
    return Container(
      margin: EdgeInsets.fromLTRB(form.isPortrait ? 12 : form.pagePadding, 10, form.isPortrait ? 12 : form.pagePadding, 4),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: VodColors.brandRedBright.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: VodColors.brandRedBright.withValues(alpha: 0.45)),
      ),
      child: Row(
        children: [
          Icon(Icons.cloud_off_outlined, size: 20, color: VodColors.brandRedBright),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              vodFriendlyError(error),
              style: TextStyle(fontSize: form.isTv ? 16 : 13, color: VodColors.textPrimary, height: 1.35),
            ),
          ),
          if (onRetry != null) ...[const SizedBox(width: 10), VodChip(title: '重试', icon: Icons.refresh, onTap: onRetry)],
        ],
      ),
    );
  }
}

/// 轻提示（收藏成功、源不可用等）：深色胶囊，底部居中，
/// 不抢焦点，遥控操作不受影响。
void showVodToast(BuildContext context, String message) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) return;
  messenger.hideCurrentSnackBar();
  messenger.showSnackBar(
    SnackBar(
      content: Text(message, style: const TextStyle(color: Colors.white)),
      backgroundColor: VodColors.surfaceHigh,
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      margin: EdgeInsets.fromLTRB(24, 0, 24, 24 + MediaQuery.viewPaddingOf(context).bottom),
      duration: const Duration(seconds: 2),
    ),
  );
}

/// 回到顶部按钮（竖屏纵滚用）：淡入淡出 + 轻微上浮，
/// 位置避开手势条安全区。显隐由调用方按滚动偏移控制。
class VodBackToTopButton extends StatelessWidget {
  final bool visible;
  final VoidCallback onTap;
  const VodBackToTopButton({super.key, required this.visible, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      ignoring: !visible,
      child: AnimatedSlide(
        offset: visible ? Offset.zero : const Offset(0, 0.35),
        duration: VodMotion.duration(context, VodMotion.normal),
        curve: VodMotion.curve,
        child: AnimatedOpacity(
          opacity: visible ? 1 : 0,
          duration: VodMotion.duration(context, VodMotion.normal),
          curve: VodMotion.curve,
          child: VodPressable(
            pressedScale: 0.9,
            child: Material(
              color: VodColors.surfaceHigh,
              shape: const CircleBorder(side: BorderSide(color: VodColors.divider)),
              elevation: 6,
              clipBehavior: Clip.antiAlias,
              child: IconButton(
                tooltip: '回到顶部',
                onPressed: onTap,
                icon: const Icon(Icons.arrow_upward, color: Colors.white),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
