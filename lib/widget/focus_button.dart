import 'app_focusable.dart';
import 'package:material_ui/material_ui.dart';

import '../util/app_theme.dart';
import '../util/env_util.dart';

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
    return AppFocusable(
      autofocus: autofocus,
      // 胶囊按钮（borderRadius 100）：焦点框同为胶囊形。
      focusRadius: 999,
      onFocusChange: onFocusChange,
      // 已选中项按确认无反应（保持旧行为），但仍可聚焦让用户看到光标位置
      onSelect: onTap == null || selected ? null : onTap,
      builder: (context, state, child) {
        final focused = state.focused;
        return AnimatedScale(
          // TV 遥控聚焦由飞移高亮贴边呈现，组件不自放大（自放大长出框外、框内缩）。
          scale: state.pressed ? 0.96 : (focused && !EnvUtil.isTV() ? 1.06 : 1.0),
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
                border: Border.all(width: selected ? 1.6 : 1, color: selected ? AppTheme.accent : Colors.transparent),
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

  // 选中态主题色淡底 + 描边；TV 聚焦由飞移高亮呈现，桌面悬停只淡底+放大。
  Color _backgroundColor(bool focused) {
    if (focused || selected) return AppTheme.accent.withValues(alpha: 0.16);
    return const Color(0xFF161A20);
  }

  Color _textColor(bool focused) {
    if (focused) return Colors.white;
    if (selected) return AppTheme.accent;
    return Colors.white54;
  }
}
