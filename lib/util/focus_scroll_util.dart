import 'package:flutter/widgets.dart';

/// TV 焦点撞边时把页面滚到真正的顶/底。
///
/// 长表单长按上键：焦点很快跑到最上面的元素，但 dpad 的
/// ensureVisible 只保证元素可见（带 padding），元素上方还有
/// 标题/说明时页面并不在顶部。撞边（onBlockedMove）说明这个
/// 方向已无元素可落，此时把焦点所在滚动区滚到极值，
/// 松手即在页面顶/底。
///
/// 只接 Dpad 根的 onBlockedMove 这一层，与焦点音效同层共存，
/// 不接 DpadRegion.onEdge，避免重复触发。
class FocusScrollUtil {
  FocusScrollUtil._();

  static void onBlockedMove(TraversalDirection direction) {
    if (direction != TraversalDirection.up && direction != TraversalDirection.down) return;
    final node = FocusManager.instance.primaryFocus;
    final context = node?.context;
    if (context == null || !context.mounted) return;

    // 焦点祖先里的滚动区由内向外：先滚最内层还能往该方向
    // 滚的那个（嵌套列表先到自己的顶/底），内层已到极值
    // 才轮到外层页面。
    final scrollables = <ScrollableState>[];
    context.visitAncestorElements((element) {
      if (element is StatefulElement && element.state is ScrollableState) {
        scrollables.add(element.state as ScrollableState);
      }
      return true;
    });

    for (final scrollable in scrollables) {
      final axisDirection = scrollable.axisDirection;
      if (axisDirectionToAxis(axisDirection) != Axis.vertical) continue;
      final position = scrollable.position;
      if (!position.hasPixels || !position.hasContentDimensions) continue;
      // 视觉顶/底对应的像素极值：反向滚动区（reverse）互换。
      final toTop = direction == TraversalDirection.up;
      final target = (axisDirection == AxisDirection.down) == toTop ? position.minScrollExtent : position.maxScrollExtent;
      if ((position.pixels - target).abs() < 0.5) continue;
      final reduceMotion = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
      if (reduceMotion) {
        position.jumpTo(target);
      } else {
        position.animateTo(target, duration: const Duration(milliseconds: 300), curve: Curves.easeOutCubic);
      }
      return;
    }
  }
}
