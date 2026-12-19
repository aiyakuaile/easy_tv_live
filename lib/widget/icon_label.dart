import 'package:material_ui/material_ui.dart';

/// icon+文字按钮的统一排版：图标与文字共用一条中心线。
///
/// 文字默认行高大于字号（约 1.4 倍）且 leading 分布不均，Row 按
/// 行盒居中时字形光学中心会偏上/偏下，看起来与图标不在一条线。
/// 这里文字行高锁 1、leading 均匀分布，Row 交叉轴居中，
/// 全仓 icon+文字按钮（顶栏、搜索键、播放器、设置、Chip 等）
/// 都走这一处，不再各写各的 Row。
class IconLabel extends StatelessWidget {
  final IconData? icon;
  final double iconSize;
  final Color? iconColor;
  final String label;
  final TextStyle style;
  final double gap;
  final int maxLines;
  final TextOverflow? overflow;

  const IconLabel({
    super.key,
    this.icon,
    this.iconSize = 20,
    this.iconColor,
    required this.label,
    required this.style,
    this.gap = 6,
    this.maxLines = 1,
    this.overflow,
  });

  /// 给任意文字样式补上统一行高（Material 按钮 label 等无法用
  /// 本组件处也用它，保证同一中心线）。
  static TextStyle textStyle(TextStyle style) => style.copyWith(height: 1, leadingDistribution: TextLeadingDistribution.even);

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        if (icon != null) ...[Icon(icon, size: iconSize, color: iconColor ?? style.color), SizedBox(width: gap)],
        Text(label, maxLines: maxLines, overflow: overflow, style: textStyle(style)),
      ],
    );
  }
}
