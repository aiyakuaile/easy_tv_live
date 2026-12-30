import 'package:material_ui/material_ui.dart';

import '../util/app_theme.dart';
import '../widget/app_toast.dart';
import 'play_sync.dart';
import 'play_sync_page.dart';

/// 手机端「已连接」悬浮按钮：挂在 MaterialApp builder 最顶层，
/// 不受路由遮盖；仅手机形态且已连接时显示，可拖动贴边，
/// 点击打开播放同步页面。TV/桌面直接透传 child。
class PlaySyncFloatingOverlay extends StatefulWidget {
  final Widget child;
  const PlaySyncFloatingOverlay({super.key, required this.child});

  @override
  State<PlaySyncFloatingOverlay> createState() =>
      _PlaySyncFloatingOverlayState();
}

class _PlaySyncFloatingOverlayState extends State<PlaySyncFloatingOverlay> {
  /// 左上角位置，null 用默认左下（避开 V仔默认右下）。
  Offset? _pos;
  bool _dragging = false;

  static const _width = 118.0;
  static const _height = 44.0;

  @override
  Widget build(BuildContext context) {
    if (!PlaySyncForm.isPhone) return widget.child;
    return ValueListenableBuilder<PlaySyncState>(
      valueListenable: PlaySyncController.instance.state,
      builder: (context, state, _) {
        if (!state.connected) return widget.child;
        final size = MediaQuery.sizeOf(context);
        final padding = MediaQuery.paddingOf(context);
        final defaultPos = Offset(
          14,
          size.height - padding.bottom - _height - 96,
        );
        final pos = _clamp(_pos ?? defaultPos, size, padding);
        return Stack(
          children: [
            widget.child,
            AnimatedPositioned(
              duration: _dragging
                  ? Duration.zero
                  : const Duration(milliseconds: 240),
              curve: Curves.easeOutCubic,
              left: pos.dx,
              top: pos.dy,
              child: GestureDetector(
                onTap: () {
                  final navigator = AppToast.navigatorKey.currentState;
                  if (navigator != null) {
                    PlaySyncPage.open(navigator.context);
                  }
                },
                onPanStart: (_) => setState(() => _dragging = true),
                onPanUpdate: (details) {
                  setState(() {
                    _pos = _clamp(
                      (_pos ?? pos) + details.delta,
                      size,
                      padding,
                    );
                  });
                },
                onPanEnd: (_) {
                  setState(() {
                    _dragging = false;
                    // 松手贴最近的左右边缘。
                    final current = _pos ?? pos;
                    final dockLeft = current.dx + _width / 2 < size.width / 2;
                    _pos = _clamp(
                      Offset(dockLeft ? 10 : size.width - _width - 10, current.dy),
                      size,
                      padding,
                    );
                  });
                },
                child: Container(
                  width: _width,
                  height: _height,
                  decoration: BoxDecoration(
                    color: AppTheme.bright.withValues(alpha: 0.94),
                    borderRadius: BorderRadius.circular(999),
                    boxShadow: const [
                      BoxShadow(
                        color: Colors.black45,
                        blurRadius: 14,
                        offset: Offset(0, 5),
                      ),
                    ],
                  ),
                  child: const Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        Icons.connected_tv_outlined,
                        size: 18,
                        color: Colors.white,
                      ),
                      SizedBox(width: 6),
                      Text(
                        '已连接',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: Colors.white,
                          decoration: TextDecoration.none,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Offset _clamp(Offset pos, Size size, EdgeInsets padding) {
    return Offset(
      pos.dx.clamp(6, size.width - _width - 6),
      pos.dy.clamp(padding.top + 8, size.height - padding.bottom - _height - 8),
    );
  }
}
