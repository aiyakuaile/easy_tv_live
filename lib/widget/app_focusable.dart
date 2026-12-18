import 'package:dpad/dpad.dart';
import 'package:material_ui/material_ui.dart';

import '../util/env_util.dart';

/// 全仓统一的可交互外壳：焦点语言只给安卓 TV。
///
/// - TV：原样走 [DpadFocusable]（遥控焦点、聚焦预览、区域记忆）。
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
  final bool excludeChildFocus;
  final bool tapToSelect;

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
    this.excludeChildFocus = true,
    this.tapToSelect = true,
  }) : assert(effects == null || builder == null, 'Provide either effects or builder, not both.');

  @override
  State<AppFocusable> createState() => _AppFocusableState();
}

class _AppFocusableState extends State<AppFocusable> {
  bool _hovered = false;
  bool _pressed = false;

  void _setHovered(bool value) {
    if (_hovered != value && mounted) setState(() => _hovered = value);
  }

  void _setPressed(bool value) {
    if (_pressed != value && mounted) setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    if (EnvUtil.isTV()) {
      return DpadFocusable(
        effects: widget.effects,
        builder: widget.builder,
        onSelect: widget.onSelect,
        onLongSelect: widget.onLongSelect,
        onFocusChange: widget.onFocusChange,
        onDirection: widget.onDirection,
        autofocus: widget.autofocus,
        enabled: widget.enabled,
        entry: widget.entry,
        highlight: widget.highlight,
        focusNode: widget.focusNode,
        debugLabel: widget.debugLabel,
        semanticLabel: widget.semanticLabel,
        autoScroll: widget.autoScroll,
        scrollPadding: widget.scrollPadding,
        scrollDuration: widget.scrollDuration,
        scrollCurve: widget.scrollCurve,
        scrollAlignment: widget.scrollAlignment,
        excludeChildFocus: widget.excludeChildFocus,
        tapToSelect: widget.tapToSelect,
        child: widget.child,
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
      // 非 TV 悬停不要边框效果（主题默认含 DpadBorderEffect，只给 TV
      // 遥控焦点）：过滤掉边框，只保留放大等无框效果。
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
