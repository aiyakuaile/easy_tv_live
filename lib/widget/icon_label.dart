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

  /// 文字可收缩省略（外层有最大宽度约束的长按钮用）；默认不收缩，
  /// 按文字固有宽度排版，其他调用处行为不变。
  final bool flexible;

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
    this.flexible = false,
  });

  /// 给任意文字样式补上统一行高（Material 按钮 label 等无法用
  /// 本组件处也用它，保证同一中心线）。
  static TextStyle textStyle(TextStyle style) => style.copyWith(height: 1, leadingDistribution: TextLeadingDistribution.even);

  @override
  Widget build(BuildContext context) {
    return Row(
      // flexible 时必须占满外层宽度，Flexible 才能拿到有限约束收缩省略；
      // min 尺寸下 Row 按固有宽排，长文案直接溢出。
      mainAxisSize: flexible ? MainAxisSize.max : MainAxisSize.min,
      mainAxisAlignment: flexible ? MainAxisAlignment.center : MainAxisAlignment.start,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        if (icon != null) ...[Icon(icon, size: iconSize, color: iconColor ?? style.color), SizedBox(width: gap)],
        if (flexible)
          Flexible(
            child: Text(label, maxLines: maxLines, overflow: overflow, style: textStyle(style)),
          )
        else
          Text(label, maxLines: maxLines, overflow: overflow, style: textStyle(style)),
      ],
    );
  }
}
