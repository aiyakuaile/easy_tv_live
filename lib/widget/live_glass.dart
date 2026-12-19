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

  const LiveGlassPanel({super.key, required this.child, this.radius = 28, this.padding});

  @override
  Widget build(BuildContext context) {
    final borderRadius = BorderRadius.circular(radius);
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: borderRadius,
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.45), blurRadius: 32, offset: const Offset(0, 12))],
      ),
      child: ClipRRect(
        borderRadius: borderRadius,
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
          child: Container(
            padding: padding,
            decoration: BoxDecoration(color: const Color(0xFF0B0F14).withValues(alpha: 0.82), borderRadius: borderRadius),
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
