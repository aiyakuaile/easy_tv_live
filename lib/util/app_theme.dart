import 'dart:ui' show Color;

import '../generated/l10n.dart';

/// 一套可选主题色：三档同色相，深色 UI 上各司其职。
///
/// - [accent]：深底上的强调色（文字/图标/下划线/焦点框/进度），
///   在近黑背景上对比度足够；
/// - [bright]：实心填充档（按钮底/选中块/徽标），白色文字压在上面可读；
/// - [deep]：深档（徽标圆底/骨架强调块/占位渐变的染色来源）。
class AppThemeColor {
  final String id;
  final String _name;
  final Color accent;
  final Color deep;
  final Color bright;

  const AppThemeColor({required this.id, required this._name, required this.accent, required this.deep, required this.bright});

  /// 展示名按当前语言；S 未加载（启动早期/单测）时回落中文名。
  String get name {
    try {
      return switch (id) {
        'red' => S.current.themeColorClassicRed,
        'blue' => S.current.themeColorSkyBlue,
        'green' => S.current.themeColorEmeraldGreen,
        'orange' => S.current.themeColorVibrantOrange,
        'purple' => S.current.themeColorDreamPurple,
        'teal' => S.current.themeColorFreshTeal,
        'pink' => S.current.themeColorCherryPink,
        _ => _name,
      };
    } catch (_) {
      return _name;
    }
  }
}

/// 全应用主题色：色板集中在这里，当前选择静态访问。
///
/// [ThemeProvider] 负责持久化并在构造/切换时调用 [apply] 同步；
/// main 的 Selector 监听主题 id，切换时整棵树重建，所有读
/// [accent]/[deep]/[bright]（含 VodColors 的 getter）的地方即时跟随，
/// 不用重启。logo 本身与语义色（评分金、延迟红黄绿、警告红）不走这里。
abstract final class AppTheme {
  /// 可选色板，首个为默认（现有品牌红，三档与改版前完全一致）。
  static const List<AppThemeColor> colors = [
    AppThemeColor(id: 'red', name: '经典红', accent: Color(0xFFFF3B47), deep: Color(0xFFA81F1E), bright: Color(0xFFE50914)),
    AppThemeColor(id: 'blue', name: '天空蓝', accent: Color(0xFF3D9BFF), deep: Color(0xFF0B4FA8), bright: Color(0xFF1677FF)),
    AppThemeColor(id: 'green', name: '翡翠绿', accent: Color(0xFF3DD68C), deep: Color(0xFF147A3D), bright: Color(0xFF178A4C)),
    AppThemeColor(id: 'orange', name: '活力橙', accent: Color(0xFFFF8A1E), deep: Color(0xFFB34E00), bright: Color(0xFFE86A00)),
    AppThemeColor(id: 'purple', name: '梦幻紫', accent: Color(0xFF9D6BFF), deep: Color(0xFF5B21B6), bright: Color(0xFF7C3AED)),
    AppThemeColor(id: 'teal', name: '清新青', accent: Color(0xFF2DD4BF), deep: Color(0xFF0F766E), bright: Color(0xFF0D9488)),
    AppThemeColor(id: 'pink', name: '樱花粉', accent: Color(0xFFFF5C8A), deep: Color(0xFFAD1457), bright: Color(0xFFE91E63)),
  ];

  static AppThemeColor _current = colors.first;

  static AppThemeColor get current => _current;
  static Color get accent => _current.accent;
  static Color get deep => _current.deep;
  static Color get bright => _current.bright;

  /// 按 id 找色板，未知 id（旧数据/手改）回落默认红。
  static AppThemeColor byId(String? id) {
    for (final color in colors) {
      if (color.id == id) return color;
    }
    return colors.first;
  }

  /// 同步当前主题色（不持久化，持久化归 ThemeProvider）。
  static void apply(String? id) {
    _current = byId(id);
  }
}
