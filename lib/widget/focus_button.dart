import 'package:dpad/dpad.dart';
import 'package:material_ui/material_ui.dart';

import '../util/app_theme.dart';

/// 基于 dpad 的胶囊按钮：遥控确认键 / 回车 / 空格 / 手柄 A / 点击都能触发，
/// 焦点由 dpad 统一导航（beam 遍历 + 区域记忆），不再手写按键监听。
class FocusButton extends StatelessWidget {
  final String title;
  final bool selected;
  final GestureTapCallback? onTap;
  final ValueChanged<bool>? onFocusChange;
  final bool autofocus;
  final double? fontSize;

  const FocusButton({
    super.key,
    this.title = '',
    this.selected = false,
    this.onTap,
    this.autofocus = false,
    this.onFocusChange,
    this.fontSize,
  });

  @override
  Widget build(BuildContext context) {
    return DpadFocusable(
      autofocus: autofocus,
      onFocusChange: onFocusChange,
      // 已选中项按确认无反应（保持旧行为），但仍可聚焦让用户看到光标位置
      onSelect: onTap == null || selected ? null : onTap,
      builder: (context, state, child) {
        final focused = state.focused;
        return AnimatedScale(
          scale: state.pressed ? 0.96 : (focused ? 1.06 : 1.0),
          duration: const Duration(milliseconds: 150),
          curve: Curves.easeOutCubic,
          child: PhysicalModel(
            shadowColor: Colors.transparent,
            elevation: 0,
            color: Colors.transparent,
            shape: BoxShape.rectangle,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 300),
              constraints: const BoxConstraints(minWidth: 60),
              // 固定 padding：旧版聚焦时横向变宽会引起列表布局跳动，改用缩放表达焦点
              padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 10),
              decoration: BoxDecoration(
                color: _backgroundColor(focused),
                border: Border.all(width: focused || selected ? 1.6 : 1, color: _borderColor(focused)),
                borderRadius: BorderRadius.circular(100),
              ),
              child: Text(
                title,
                textAlign: TextAlign.center,
                style: TextStyle(color: _textColor(focused), fontSize: fontSize),
              ),
            ),
          ),
        );
      },
      child: const SizedBox.shrink(),
    );
  }

  // 与设置行焦点语言一致：聚焦/选中主题色淡底 + 主题色描边，
  // 未选中深色面板底，不再整块高饱和 + 大光晕。
  Color _backgroundColor(bool focused) {
    if (focused || selected) return AppTheme.accent.withValues(alpha: 0.16);
    return const Color(0xFF161A20);
  }

  Color _borderColor(bool focused) {
    if (focused || selected) return AppTheme.accent;
    return const Color(0x14FFFFFF);
  }

  Color _textColor(bool focused) {
    if (focused) return Colors.white;
    if (selected) return AppTheme.accent;
    return Colors.white54;
  }
}
