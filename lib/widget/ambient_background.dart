import 'package:material_ui/material_ui.dart';

import '../util/app_theme.dart';

/// 页面氛围底色：深蓝黑渐变打底，主题色与暖色微光在角落晕染。
///
/// 只做静态渐变（无模糊、无动画），低端盒子也无负担；光晕压在
/// 内容之下且不拦截指针/焦点。透明度刻意压低：白字与灰字在
/// 光晕最亮处仍保持可读，氛围只在边缘与留白处显现。
class AmbientBackground extends StatelessWidget {
  final Widget child;

  const AmbientBackground({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final accent = AppTheme.accent;
    final deep = AppTheme.deep;
    return Stack(
      fit: StackFit.expand,
      children: [
        // 底：左上略带蓝灰、右下沉到近黑，与效果图的深色氛围一致。
        const Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [Color(0xFF18202F), Color(0xFF0D1018), Color(0xFF080A10)],
                stops: [0, 0.55, 1],
              ),
            ),
          ),
        ),
        // 主题色光晕：右下为主（效果图红光位置），左上为辅，
        // 跟随用户主题色切换。
        Positioned.fill(
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(1.05, 1.15),
                  radius: 1.05,
                  colors: [accent.withValues(alpha: 0.42), accent.withValues(alpha: 0.18), Colors.transparent],
                  stops: const [0, 0.45, 1],
                ),
              ),
            ),
          ),
        ),
        Positioned.fill(
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(-1.1, -1.2),
                  radius: 0.95,
                  colors: [deep.withValues(alpha: 0.34), Colors.transparent],
                  stops: const [0, 1],
                ),
              ),
            ),
          ),
        ),
        // 暖色微光：右上一点暖意，与主题色冷暖呼应；
        // 透明度最低，只提氛围不抢内容。
        const Positioned.fill(
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: Alignment(1.15, -1.1),
                  radius: 0.85,
                  colors: [Color(0x38FF8A3D), Colors.transparent],
                  stops: [0, 1],
                ),
              ),
            ),
          ),
        ),
        // 顶部光晕：导航栏区域也有主题色晕染，透底时看得见氛围。
        Positioned.fill(
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(0.55, -1.25),
                  radius: 1.0,
                  colors: [accent.withValues(alpha: 0.30), Colors.transparent],
                  stops: const [0, 1],
                ),
              ),
            ),
          ),
        ),
        child,
      ],
    );
  }
}
