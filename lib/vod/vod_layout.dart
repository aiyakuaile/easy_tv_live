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
    Widget chip(bool focused) {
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
        scale: focused ? 1.07 : 1.0,
        duration: const Duration(milliseconds: 140),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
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
              if (icon != null) ...[Icon(icon, size: 16, color: fg), const SizedBox(width: 6)],
              Text(
                title,
                style: TextStyle(color: fg, fontSize: form.isTv ? 17 : 14, fontWeight: selected ? FontWeight.w600 : FontWeight.normal),
              ),
            ],
          ),
        ),
      );
    }

    if (form.isPortrait) {
      return InkWell(onTap: enabled ? onTap : null, borderRadius: BorderRadius.circular(999), child: chip(false));
    }
    return DpadFocusable(
      autofocus: autofocus,
      tapToSelect: false,
      onFocusChange: onFocusChange,
      onSelect: enabled ? onTap : null,
      builder: (context, state, child) => GestureDetector(onTap: enabled ? onTap : null, child: chip(state.focused)),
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
      return InkWell(onTap: onTap, borderRadius: BorderRadius.circular(radius), child: child);
    }
    return DpadFocusable(
      autofocus: autofocus,
      // 触摸走内层 GestureDetector，避免一次点击触发两次叠页。
      tapToSelect: false,
      onSelect: onTap,
      builder: (context, state, _) => AnimatedScale(
        scale: state.pressed ? 0.97 : (state.focused ? 1.05 : 1.0),
        duration: const Duration(milliseconds: 150),
        curve: Curves.easeOutCubic,
        child: GestureDetector(
          onTap: onTap,
          child: DecoratedBox(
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
