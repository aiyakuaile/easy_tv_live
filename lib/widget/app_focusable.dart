import 'package:dpad/dpad.dart';
import 'package:material_ui/material_ui.dart';

import '../util/env_util.dart';
import '../util/focus_scroll_util.dart';

/// 全仓统一的可交互外壳：焦点语言只给安卓 TV。
///
/// - TV：走 [DpadFocusable]（遥控焦点、聚焦预览、区域记忆），聚焦统一
///   带 dpad 放大效果（主题 [DpadScaleEffect]）。注意 dpad 的 builder
///   与 effects 互斥：传 builder 时主题效果被整体丢弃、飞移高亮也按
///   未缩放矩形画，所以这里不把 builder 交给 dpad，而是自己跟踪聚焦态
///   喂给 builder、把主题放大效果交给 dpad——组件放大与高亮框同源，
///   高亮跟随放大后尺寸贴边，不内缩。builder 内的按下缩放由效果的
///   pressedScale 统一承担，builder 收到的 pressed 在 TV 恒为 false。
/// - 手机/桌面：不占焦点、不做聚焦预览、不保留键盘焦点样式。
///   桌面靠鼠标悬停（builder 的 `state.focused` 在非 TV 表示悬停中）
///   + 点击，手机靠触摸点按；按下态 `state.pressed` 两端一致。
///   [onFocusChange] 在非 TV 永不触发，预览类逻辑只在 TV 生效。
class AppFocusable extends StatefulWidget {
  final Widget child;
  final List<DpadEffect>? effects;
  final DpadFocusableBuilder? builder;
  final VoidCallback? onSelect;
  final VoidCallback? onLongSelect;
  final ValueChanged<bool>? onFocusChange;
  final DpadDirectionCallback? onDirection;
  final bool autofocus;

  /// 出现即抢焦（opt-in）：autofocus 只在焦点域无焦点时生效，
  /// 同页内嵌出现且旧元素持焦时会被忽略。真要抢焦的点
  /// （播完重播、自动下一集取消、错误重试等）传 true，
  /// 挂载后显式落焦；常驻列表项不要用，重挂会反抢回顶。
  final bool grabFocus;
  final bool enabled;
  final bool entry;
  final DpadHighlight? highlight;
  final FocusNode? focusNode;
  final String? debugLabel;
  final String? semanticLabel;
  final bool autoScroll;
  final double? scrollPadding;
  final Duration? scrollDuration;
  final Curve? scrollCurve;
  final DpadRevealAlignment? scrollAlignment;

  /// Tab/胶囊横滑行：焦点落入时横向居中揭示（纵向祖先仍最小
  /// 露出），后面的 Tab 提前可见。默认 false 走 nearest。
  final bool centerHorizontalOnFocus;
  final bool excludeChildFocus;
  final bool tapToSelect;

  /// TV 聚焦是否带 dpad 放大效果。整行宽的控件（如进度条）放大
  /// 会溢出，传 false 只去掉放大、保留微光与高亮；其余默认放大。
  final bool focusScale;

  /// TV 聚焦是否带整件微光。进度条等只想让局部（圆点）发光的
  /// 控件传 false，避免整行宽的微光框。
  final bool focusGlow;

  /// 组件自身形状圆角（胶囊/圆形传 999）。微光效果的外层容器是
  /// dpad 高亮形状探测命中的第一个轮廓，固定 14 会让胶囊按钮的
  /// 焦点框变成小圆角矩形、不贴合按钮形状；传了就让微光容器
  /// 与按钮同圆角，高亮随之贴合。
  final double? focusRadius;

  /// 非对称圆角版 [focusRadius]（如左圆右小圆角的书签标签）：
  /// 微光容器与按钮同形状。传了优先于 [focusRadius]；高亮环本身
  /// dpad 只支持单圆角，这类按钮还要自带自定义 highlight 画框。
  final BorderRadius? focusBorderRadius;

  const AppFocusable({
    super.key,
    required this.child,
    this.effects,
    this.builder,
    this.onSelect,
    this.onLongSelect,
    this.onFocusChange,
    this.onDirection,
    this.autofocus = false,
    this.grabFocus = false,
    this.enabled = true,
    this.entry = false,
    this.highlight,
    this.focusNode,
    this.debugLabel,
    this.semanticLabel,
    this.autoScroll = true,
    this.scrollPadding,
    this.scrollDuration,
    this.scrollCurve,
    this.scrollAlignment,
    this.centerHorizontalOnFocus = false,
    this.excludeChildFocus = true,
    this.tapToSelect = true,
    this.focusScale = true,
    this.focusGlow = true,
    this.focusRadius,
    this.focusBorderRadius,
  }) : assert(effects == null || builder == null, 'Provide either effects or builder, not both.');

  @override
  State<AppFocusable> createState() => _AppFocusableState();
}

class _AppFocusableState extends State<AppFocusable> {
  FocusNode? _ownNode;
  FocusNode get _node => widget.focusNode ?? (_ownNode ??= FocusNode(debugLabel: 'app-grab-focus'));

  @override
  void initState() {
    super.initState();
    if (widget.grabFocus) _scheduleGrab();
  }

  @override
  void didUpdateWidget(AppFocusable oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.grabFocus && !oldWidget.grabFocus) _scheduleGrab();
  }

  @override
  void dispose() {
    _ownNode?.dispose();
    super.dispose();
  }

  void _scheduleGrab() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !widget.grabFocus || !widget.enabled || !EnvUtil.isTV()) return;
      // 路由护栏：后台页不抢前台焦点。
      final route = ModalRoute.of(context);
      if (route != null && !route.isCurrent) return;
      _node.requestFocus();
    });
  }

  bool _hovered = false;
  bool _pressed = false;

  /// 上次 TV 焦点落点时刻（全仓共享）：长按方向键连发时焦点
  /// 移动间隔远小于滚动动画时长（300ms），动画不断重启、
  /// 焦点跑在滚动前面。间隔 <250ms 视为快速连发，滚动直接
  /// 跳跟随；慢速单按保留平滑滚动。
  static DateTime? _lastFocusGainAt;

  /// 焦点落到本组件时把自己滚进可视区（替代 dpad 内置
  /// autoScroll，见 build 里 autoScroll: false）：参数仍走
  /// dpad 官方的 scrollPadding/Duration/Curve/Alignment 与
  /// [DpadScroll.ensureVisible]，只是时长按连发节奏决定
  /// 跳还是滑。
  void _revealOnFocus() {
    final now = DateTime.now();
    final last = _lastFocusGainAt;
    _lastFocusGainAt = now;
    if (!widget.autoScroll) return;
    final rapid = last != null && now.difference(last) < const Duration(milliseconds: 250);
    final theme = DpadTheme.of(context);
    final padding = widget.scrollPadding ?? theme.scrollPadding;
    final duration = rapid ? Duration.zero : (widget.scrollDuration ?? theme.scrollDuration);
    final curve = widget.scrollCurve ?? theme.scrollCurve;
    final alignment = widget.scrollAlignment ?? theme.scrollAlignment;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final node = FocusManager.instance.primaryFocus;
      final nodeContext = node?.context;
      if (node == null || nodeContext == null || !nodeContext.mounted) return;
      // 焦点已快速移走时本帧的落点作废，新落点自己会滚；
      // 只滚属于本组件的节点（外部传入的 focusNode 直接比对，
      // 内部节点看祖先链是否经过本组件）。
      if (widget.focusNode != null) {
        if (!identical(node, widget.focusNode)) return;
      } else {
        var mine = false;
        nodeContext.visitAncestorElements((element) {
          if (identical(element, context)) mine = true;
          return !mine;
        });
        if (!mine) return;
      }
      final reduceMotion = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
      final effectiveDuration = reduceMotion ? Duration.zero : duration;
      if (widget.centerHorizontalOnFocus) {
        // 横滑 Tab 行居中揭示：不能走 DpadScroll 的 nearest
        // （只最小露出，Tab 贴边、后面的看不见），也不能走它的
        // center（纵向祖先也居中会跳页），按轴分开算。
        FocusScrollUtil.revealCenterHorizontal(node, padding: padding, duration: effectiveDuration, curve: curve);
      } else {
        DpadScroll.ensureVisible(node, padding: padding, duration: effectiveDuration, curve: curve, alignment: alignment);
      }
    });
  }

  /// TV builder 的聚焦态：由 onFocusChange 跟踪后喂回 builder，
  /// builder 本身不交给 dpad（见类注释）。
  bool _tvFocused = false;

  void _setHovered(bool value) {
    if (_hovered != value && mounted) setState(() => _hovered = value);
  }

  void _setPressed(bool value) {
    if (_pressed != value && mounted) setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    if (EnvUtil.isTV()) {
      // builder 组件：内容由 builder 按跟踪到的聚焦态自绘，放大效果
      // 走 dpad effects（主题默认 1.04），高亮按放大后矩形贴边。
      // 显式传 effects 的（如视频面空效果）原样尊重，不叠加放大。
      final useBuilder = widget.builder != null;
      var themeEffects = DpadTheme.of(context).effects.where((e) {
        if (!widget.focusScale && e is DpadScaleEffect) return false;
        if (!widget.focusGlow && e is DpadGlowEffect) return false;
        return true;
      }).toList();
      final glowRadius = widget.focusBorderRadius ?? (widget.focusRadius == null ? null : BorderRadius.circular(widget.focusRadius!));
      if (glowRadius != null) {
        themeEffects = themeEffects
            .map(
              (e) => e is DpadGlowEffect
                  ? DpadGlowEffect(
                      color: e.color,
                      blurRadius: e.blurRadius,
                      spreadRadius: e.spreadRadius,
                      opacity: e.opacity,
                      borderRadius: glowRadius,
                      duration: e.duration,
                    )
                  : e,
            )
            .toList();
      }
      return DpadFocusable(
        effects: useBuilder ? themeEffects : widget.effects,
        onSelect: widget.onSelect,
        onLongSelect: widget.onLongSelect,
        onFocusChange: (focused) {
          if (useBuilder && _tvFocused != focused && mounted) {
            setState(() => _tvFocused = focused);
          }
          if (focused) _revealOnFocus();
          widget.onFocusChange?.call(focused);
        },
        onDirection: widget.onDirection,
        autofocus: widget.autofocus,
        enabled: widget.enabled,
        entry: widget.entry,
        highlight: widget.highlight,
        focusNode: widget.grabFocus ? _node : widget.focusNode,
        debugLabel: widget.debugLabel,
        semanticLabel: widget.semanticLabel,
        // 内置 autoScroll 关掉，改由 _revealOnFocus 用同样的
        // 官方参数滚动，时长才能按连发节奏跳/滑切换。
        autoScroll: false,
        excludeChildFocus: widget.excludeChildFocus,
        tapToSelect: widget.tapToSelect,
        child: useBuilder ? widget.builder!(context, DpadFocusState(focused: _tvFocused, pressed: false), widget.child) : widget.child,
      );
    }

    // 非 TV：悬停代替聚焦呈现，按下态照常；不建 Focus 节点。
    final state = DpadFocusState(focused: _hovered, pressed: _pressed);
    Widget content = widget.child;
    if (widget.excludeChildFocus) {
      content = ExcludeFocus(child: content);
    }
    if (widget.builder != null) {
      content = widget.builder!(context, state, content);
    } else {
      // 非 TV 悬停不要边框效果：过滤掉边框类效果，只保留放大等无框效果。
      final effects = (widget.effects ?? DpadTheme.of(context).effects).where((e) => e is! DpadBorderEffect).toList();
      content = DpadEffect.wrap(context, effects, state, content);
    }
    content = Semantics(
      button: widget.excludeChildFocus && widget.onSelect != null,
      enabled: widget.enabled,
      label: widget.semanticLabel,
      onTap: widget.enabled ? widget.onSelect : null,
      onLongPress: widget.enabled ? widget.onLongSelect : null,
      child: content,
    );
    if (widget.tapToSelect && (widget.onSelect != null || widget.onLongSelect != null)) {
      content = GestureDetector(
        excludeFromSemantics: true,
        behavior: HitTestBehavior.opaque,
        onTap: widget.enabled ? widget.onSelect : null,
        onLongPress: widget.enabled ? widget.onLongSelect : null,
        child: content,
      );
    }
    return MouseRegion(
      cursor: widget.enabled && widget.onSelect != null ? SystemMouseCursors.click : MouseCursor.defer,
      onEnter: (_) => _setHovered(true),
      onExit: (_) {
        _setHovered(false);
        _setPressed(false);
      },
      child: Listener(
        onPointerDown: (_) => _setPressed(true),
        onPointerUp: (_) => _setPressed(false),
        onPointerCancel: (_) => _setPressed(false),
        child: content,
      ),
    );
  }
}

/// Material 按钮（TextButton/IconButton/SwitchListTile 等）的 TV
/// 聚焦包装：这类按钮自带焦点节点，不走 dpad，聚焦只有 Material
/// 底色、没有微光+放大，飞移高亮也跟不过来。TV 时外层接管焦点
/// （内层按钮排除焦点、点按仍走内层），确认键走 [onSelect]，
/// 与全仓 AppFocusable 同款微光+放大；非 TV 原样透传，桌面悬停/
/// 手机触摸行为不变。
class TvFocusEffect extends StatelessWidget {
  final VoidCallback? onSelect;
  final bool autofocus;
  final ValueChanged<bool>? onFocusChange;
  final String? semanticLabel;

  /// 内层按钮自身形状圆角（胶囊/圆形传 999），透传给
  /// [AppFocusable.focusRadius] 让焦点框贴合按钮形状；
  /// 不传则微光容器固定 14 圆角会被高亮形状探测先命中，
  /// 胶囊/圆形按钮的焦点框变成小圆角矩形。
  final double? focusRadius;

  /// 非对称圆角版 [focusRadius]，透传给
  /// [AppFocusable.focusBorderRadius]。
  final BorderRadius? focusBorderRadius;

  /// 整行宽控件（如源设置开关行）放大 1.06 会溢出弹窗，传 false
  /// 只去放大、保留微光与高亮框。
  final bool focusScale;

  /// 自定义高亮（整行宽控件弱化 spotlight 淡填充时用）。
  final DpadHighlight? highlight;
  final Widget child;

  const TvFocusEffect({
    super.key,
    required this.onSelect,
    required this.child,
    this.autofocus = false,
    this.onFocusChange,
    this.semanticLabel,
    this.focusRadius,
    this.focusBorderRadius,
    this.focusScale = true,
    this.highlight,
  });

  @override
  Widget build(BuildContext context) {
    if (!EnvUtil.isTV()) return child;
    return AppFocusable(
      autofocus: autofocus,
      focusRadius: focusRadius,
      focusBorderRadius: focusBorderRadius,
      focusScale: focusScale,
      highlight: highlight,
      enabled: onSelect != null,
      onSelect: onSelect,
      onFocusChange: onFocusChange,
      semanticLabel: semanticLabel,
      // 点按走内层 Material 按钮，避免一次点击触发两次。
      tapToSelect: false,
      builder: (context, state, child) => child,
      child: child,
    );
  }
}
