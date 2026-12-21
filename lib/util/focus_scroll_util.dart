import 'dart:math' as math;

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

  /// Tab/胶囊横滑行专用揭示：横向滚动区把目标居中（左右移动时
  /// 后面的 Tab 提前露出来，不用手滑），纵向祖先仍走 nearest
  /// 最小露出（带 [padding]），不把整页拽到居中。dpad 的
  /// center 对所有祖先同等居中，嵌在纵滚页里的横滑行会连带
  /// 纵滚跳页，所以这里按轴分开算。
  static void revealCenterHorizontal(FocusNode node, {required double padding, required Duration duration, required Curve curve}) {
    final context = node.context;
    if (context == null || !context.mounted) return;
    final target = context.findRenderObject();
    if (target is! RenderBox || !target.attached || !target.hasSize) return;
    final scrollables = <ScrollableState>[];
    context.visitAncestorElements((element) {
      if (element is StatefulElement && element.state is ScrollableState) {
        scrollables.add(element.state as ScrollableState);
      }
      return true;
    });
    for (final scrollable in scrollables) {
      _revealIn(scrollable, target, padding: padding, duration: duration, curve: curve);
    }
  }

  /// 点选横滑行里的胶囊后把它居中（桌面点击/竖屏触摸，焦点
  /// 揭示只在 TV 生效）：只动最近的横向滚动区，不碰纵向页面。
  /// 用户手滑拖动时 tap 不触发，不会抢滚动。
  static void centerHorizontalInRow(BuildContext context, {Duration duration = const Duration(milliseconds: 250)}) {
    if (!context.mounted) return;
    final target = context.findRenderObject();
    if (target is! RenderBox || !target.attached || !target.hasSize) return;
    ScrollableState? row;
    context.visitAncestorElements((element) {
      if (row == null && element is StatefulElement && element.state is ScrollableState) {
        final state = element.state as ScrollableState;
        if (axisDirectionToAxis(state.axisDirection) == Axis.horizontal) row = state;
      }
      return row == null;
    });
    if (row == null) return;
    final reduceMotion = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    _revealIn(row!, target, padding: 0, duration: reduceMotion ? Duration.zero : duration, curve: Curves.easeOutCubic);
  }

  static void _revealIn(
    ScrollableState scrollable,
    RenderBox target, {
    required double padding,
    required Duration duration,
    required Curve curve,
  }) {
    final viewport = scrollable.context.findRenderObject();
    if (viewport is! RenderBox || !viewport.hasSize) return;
    final position = scrollable.position;
    if (!position.hasPixels || !position.hasContentDimensions) return;
    final axisDirection = scrollable.axisDirection;
    final horizontal = axisDirectionToAxis(axisDirection) == Axis.horizontal;
    final bounds = MatrixUtils.transformRect(target.getTransformTo(viewport), Offset.zero & target.size);
    final start = horizontal ? bounds.left : bounds.top;
    final end = horizontal ? bounds.right : bounds.bottom;
    final extent = horizontal ? viewport.size.width : viewport.size.height;
    if (!start.isFinite || !end.isFinite || !extent.isFinite || extent <= 0) return;
    double delta;
    if (horizontal) {
      // 横向居中：首尾 clamp 到可滚范围即可，不强求居中。
      delta = (start + end) / 2 - extent / 2;
    } else {
      final pad = math.max(0.0, math.min(padding, (extent - (end - start)) / 2));
      if (end - start + pad * 2 > extent) {
        delta = (start + end) / 2 - extent / 2;
      } else if (start < pad) {
        delta = start - pad;
      } else if (end > extent - pad) {
        delta = end - (extent - pad);
      } else {
        return;
      }
    }
    final reversed = axisDirection == AxisDirection.up || axisDirection == AxisDirection.left;
    final targetOffset = (position.pixels + (reversed ? -delta : delta)).clamp(position.minScrollExtent, position.maxScrollExtent);
    if (!targetOffset.isFinite || (targetOffset - position.pixels).abs() < 0.5) return;
    if (duration == Duration.zero) {
      position.jumpTo(targetOffset);
    } else {
      position.animateTo(targetOffset, duration: duration, curve: curve);
    }
  }
}
