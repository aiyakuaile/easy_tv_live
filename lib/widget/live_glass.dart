import 'dart:ui' show ImageFilter;

import 'package:material_ui/material_ui.dart';

import '../util/app_theme.dart';

/// 直播毛玻璃面板（非 TV 横屏与 TV 共用）：底部按钮栏、时间卡片、频道抽屉、
/// 线路弹窗共用同一视觉语言（深色半透明 + 背景模糊 + 大圆角 + 柔和阴影）。
/// 无描边，主题色只做点缀。
class LiveGlassPanel extends StatelessWidget {
  final Widget child;
  final double radius;
  final EdgeInsetsGeometry? padding;

  /// 底色不透明度。默认 0.45；小胶囊浮在暗背景上时可调高，
  /// 否则玻璃感看不出来、只剩文字。
  final double alpha;

  /// 细描边（可选）：小胶囊靠它在暗背景上界定边缘，大面板不用。
  final Color? borderColor;

  /// 玻璃底色调。默认近黑；压在氛围底上时可换蓝灰，
  /// 让面板与底色同色系、不显一块黑板。
  final Color tint;

  /// 背景模糊强度。默认 16；氛围底上调大更透、光晕晕开。
  final double blurSigma;

  /// 投影浓度。默认 0.45；氛围底上调低，避免黑影割裂底色。
  final double shadowAlpha;

  const LiveGlassPanel({
    super.key,
    required this.child,
    this.radius = 28,
    this.padding,
    this.alpha = 0.45,
    this.borderColor,
    this.tint = const Color(0xFF0B0F14),
    this.blurSigma = 16,
    this.shadowAlpha = 0.45,
  });

  @override
  Widget build(BuildContext context) {
    final borderRadius = BorderRadius.circular(radius);
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: borderRadius,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: shadowAlpha),
            blurRadius: 32,
            offset: const Offset(0, 12),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: borderRadius,
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: blurSigma, sigmaY: blurSigma),
          child: Container(
            padding: padding,
            decoration: BoxDecoration(
              color: tint.withValues(alpha: alpha),
              borderRadius: borderRadius,
              border: borderColor == null ? null : Border.all(color: borderColor!, width: 1),
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}

/// 面板标题：白字加粗 + 主题色短下划线（频道列表 / 节目单 / 选择线路）。
class LiveGlassTitle extends StatelessWidget {
  final String text;
  final double fontSize;
  const LiveGlassTitle(this.text, {super.key, this.fontSize = 17});

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          text,
          style: TextStyle(color: Colors.white, fontSize: fontSize, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 6),
        Container(
          width: 22,
          height: 3,
          decoration: BoxDecoration(color: AppTheme.accent, borderRadius: BorderRadius.circular(2)),
        ),
      ],
    );
  }
}
