import 'package:material_ui/material_ui.dart';

import '../util/app_theme.dart';

/// 横屏设置右栏内容页的共享样式，与分组内容页（外观 / 播放与网络 /
/// 更新）同一套感觉：黑底平铺、13 号小标题、图标徽标行、行间细分隔线，
/// 不再各页自带大标题栏 / 特殊卡片。竖屏与独立打开的子页不走这里。
class SettingPaneStyle {
  SettingPaneStyle._();

  /// 分组卡片 / 条目面板底色。
  static const panelColor = Color(0xFF161A20);

  /// 行间细分隔线颜色。
  static const dividerColor = Color(0xFF232830);
}

/// 右栏内容区头：与分组标题同规格（13 号、白色 54%、字距 1.2），
/// 可在右侧放操作按钮（如订阅管理的添加本地 / 添加在线）。
class SettingPaneHeader extends StatelessWidget {
  final String title;
  final Widget? trailing;

  const SettingPaneHeader({super.key, required this.title, this.trailing});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 10),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Colors.white54, letterSpacing: 1.2),
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

/// 与设置行 _IconBadge 同规格：40×40、圆角 12、主题色淡底 + 主题色图标。
class SettingIconBadge extends StatelessWidget {
  final IconData icon;

  const SettingIconBadge({super.key, required this.icon});

  @override
  Widget build(BuildContext context) {
    // 不能 const 构造调用处：读 AppTheme.accent，const 会跳过主题切换重建。
    return Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(color: AppTheme.accent.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(12)),
      child: Icon(icon, size: 22, color: AppTheme.accent),
    );
  }
}

/// 设置页同款行间分隔线：默认缩进到标题文字处（图标徽标 + 间距）。
class SettingPaneDivider extends StatelessWidget {
  final double indent;

  const SettingPaneDivider({super.key, this.indent = 70});

  @override
  Widget build(BuildContext context) {
    return Divider(height: 1, thickness: 1, indent: indent, endIndent: 12, color: SettingPaneStyle.dividerColor);
  }
}

/// 设置页同款行（不可点版）：图标徽标 + 标题 16 + 副标题 13，
/// 最小高 60、内边距与设置行一致，尾部可放开关 / 值 / 按钮。
class SettingPaneRow extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? trailing;

  const SettingPaneRow({super.key, required this.icon, required this.title, this.subtitle, this.trailing});

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: const BoxConstraints(minHeight: 60),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Row(
        children: [
          SettingIconBadge(icon: icon),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(title, style: const TextStyle(fontSize: 16, color: Colors.white)),
                if (subtitle != null) ...[
                  const SizedBox(height: 3),
                  Text(subtitle!, style: const TextStyle(fontSize: 13, height: 1.45, color: Colors.white54)),
                ],
              ],
            ),
          ),
          if (trailing != null) ...[const SizedBox(width: 12), trailing!],
        ],
      ),
    );
  }
}
