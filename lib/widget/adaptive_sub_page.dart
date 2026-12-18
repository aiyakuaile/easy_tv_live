import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// 横屏 / TV / 桌面宽窗口下，push 出来的子页只占内容区：
/// 限宽居中成一块面板，不整屏铺满；竖屏（及窄窗口）保持全屏。
///
/// 宽度自适应：与设置双栏右栏同量级，随窗口变宽在 640~900 间走，
/// 小横屏也不会被挤得太窄。面板全高、两侧留白 + 细边框，
/// 遥控焦点在面板内正常移动（不改变焦点树结构）。
class AdaptiveSubPage extends StatelessWidget {
  final Widget child;

  /// 面板最大宽度上限（大屏封顶，避免内容行过长）。
  final double maxWidth;

  const AdaptiveSubPage({super.key, required this.child, this.maxWidth = 900});

  /// 给定窗口尺寸算面板宽度；返回 null 表示全屏（竖屏/窄窗口）。
  static double? panelWidthFor(Size size, {double maxWidth = 900}) {
    if (size.width <= size.height || size.width < 700) return null;
    // 约占窗口 72%，夹在 640 与上限之间；窗口本身不够宽时不超窗口。
    final target = (size.width * 0.72).clamp(640.0, maxWidth);
    return math.min(target, size.width);
  }

  /// 底部弹窗在横屏下的最大宽度（竖屏不限，null 表示不加约束）。
  static double? sheetMaxWidthFor(Size size) {
    if (size.width <= size.height || size.width < 700) return null;
    return math.min(640.0, size.width * 0.8);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = Size(constraints.maxWidth, constraints.maxHeight);
        final panelWidth = panelWidthFor(size, maxWidth: maxWidth);
        if (panelWidth == null || panelWidth >= constraints.maxWidth) {
          return child;
        }
        return ColoredBox(
          color: Colors.black,
          child: Center(
            child: Container(
              width: panelWidth,
              height: constraints.maxHeight,
              decoration: const BoxDecoration(
                border: Border.symmetric(vertical: BorderSide(color: Color(0xFF262B33))),
              ),
              child: ClipRect(child: child),
            ),
          ),
        );
      },
    );
  }
}
