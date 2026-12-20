import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../generated/l10n.dart';
import '../util/app_theme.dart';
import '../util/log_util.dart';

/// 扫一扫：沉浸式全屏取景。相机预览铺满，顶部浮动半透明返回 + 标题，
/// 中央取景框四角主题色 + 扫描线动画，底部浮动提示。横竖屏一致。
class QrScanPage extends StatefulWidget {
  const QrScanPage({super.key});

  @override
  State<QrScanPage> createState() => _QrScanPageState();
}

class _QrScanPageState extends State<QrScanPage> with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  final MobileScannerController controller = MobileScannerController(autoStart: false, formats: [BarcodeFormat.qrCode]);

  late final AnimationController _scanLine = AnimationController(vsync: this, duration: const Duration(milliseconds: 2000));

  late final Animation<double> _scanCurve = CurvedAnimation(parent: _scanLine, curve: Curves.easeInOut);

  String? _code;

  @override
  void initState() {
    WidgetsBinding.instance.addObserver(this);
    unawaited(controller.start());
    super.initState();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 系统减少动画时扫描线静止在框中央，不来回扫。
    if (MediaQuery.disableAnimationsOf(context)) {
      _scanLine.stop();
      _scanLine.value = 0.5;
    } else if (!_scanLine.isAnimating) {
      _scanLine.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _scanLine.dispose();
    unawaited(controller.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          MobileScanner(
            controller: controller,
            errorBuilder: (context, error) {
              LogUtil.v('相机不可用详情: ${error.errorCode.name} ${error.errorDetails}');
              return Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.no_photography_outlined, size: 48, color: Colors.white54),
                      const SizedBox(height: 16),
                      Text(
                        S.current.setCameraUnavailable,
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Colors.white70, fontSize: 15, height: 1.5),
                      ),
                    ],
                  ),
                ),
              );
            },
            onDetect: (result) async {
              if (_code != null && _code!.isNotEmpty) return;
              if (result.barcodes.isEmpty) return;
              _code = result.barcodes.first.displayValue;
              if (_code != null && _code!.isNotEmpty) {
                await controller.stop();
                debugPrint('onCapture::::$_code');
                if (context.mounted) Navigator.pop(context, _code);
              }
            },
          ),
          // 取景框 + 框外压暗 + 扫描线（不拦截触摸）
          IgnorePointer(child: _ScanFrameOverlay(animation: _scanCurve)),
          // 顶部浮动返回 + 标题
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                child: Row(
                  children: [
                    _FloatingIconButton(icon: Icons.arrow_back, onTap: () => Navigator.pop(context)),
                    const SizedBox(width: 12),
                    Text(
                      S.current.setScan,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                        shadows: [Shadow(color: Colors.black54, blurRadius: 8)],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          // 框下方提示（主流扫码样式，紧跟取景框）
          Positioned(
            left: 0,
            right: 0,
            top: _frameBottom(context) + 20,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.45), borderRadius: BorderRadius.circular(999)),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.qr_code_scanner, size: 18, color: AppTheme.accent),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(S.current.setScanHint, style: const TextStyle(color: Colors.white, fontSize: 14)),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          // 底部闪光灯（相机支持才显示）
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.only(bottom: 32),
                child: Center(
                  child: ValueListenableBuilder<MobileScannerState>(
                    valueListenable: controller,
                    builder: (context, state, _) {
                      if (state.torchState == TorchState.unavailable) return const SizedBox.shrink();
                      final on = state.torchState == TorchState.on;
                      return Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _FloatingIconButton(
                            icon: on ? Icons.flash_on : Icons.flash_off_outlined,
                            onTap: () => unawaited(controller.toggleTorch()),
                          ),
                          const SizedBox(height: 6),
                          Text(S.current.setFlashlight, style: const TextStyle(color: Colors.white70, fontSize: 12)),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  double _frameBottom(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final landscape = size.width > size.height;
    final side = landscape ? size.height * 0.68 : size.width * 0.68;
    return size.height * (landscape ? 0.5 : 0.42) + side / 2;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!controller.value.hasCameraPermission) {
      return;
    }
    switch (state) {
      case AppLifecycleState.detached:
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
        return;
      case AppLifecycleState.resumed:
        if (!controller.value.isStarting) {
          unawaited(controller.start());
        }
      case AppLifecycleState.inactive:
        unawaited(controller.stop());
    }
  }
}

class _FloatingIconButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback onTap;

  const _FloatingIconButton({required this.icon, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.black.withValues(alpha: 0.45),
      shape: const CircleBorder(),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: SizedBox(width: 42, height: 42, child: Icon(icon, color: Colors.white, size: 22)),
      ),
    );
  }
}

/// 取景框覆盖层：框外压暗、四角主题色圆角括号、框内扫描线上下扫动。
class _ScanFrameOverlay extends StatelessWidget {
  final Animation<double> animation;

  const _ScanFrameOverlay({required this.animation});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = Size(constraints.maxWidth, constraints.maxHeight);
        final landscape = size.width > size.height;
        final frameSide = landscape ? size.height * 0.68 : size.width * 0.68;
        // 主流扫码框略高于屏幕中心，给下方提示和闪光灯留位置。
        final frame = Rect.fromCenter(
          center: Offset(size.width / 2, size.height * (landscape ? 0.5 : 0.42)),
          width: frameSide,
          height: frameSide,
        );
        return AnimatedBuilder(
          animation: animation,
          builder: (context, _) {
            return CustomPaint(
              size: size,
              painter: _ScanFramePainter(frame: frame, progress: animation.value, color: AppTheme.accent),
            );
          },
        );
      },
    );
  }
}

class _ScanFramePainter extends CustomPainter {
  final Rect frame;
  final double progress;
  final Color color;

  const _ScanFramePainter({required this.frame, required this.progress, required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    // 框外压暗（挖掉取景框的圆角矩形）
    final dimPath = Path()
      ..addRect(Offset.zero & size)
      ..addRRect(RRect.fromRectAndRadius(frame, const Radius.circular(20)))
      ..fillType = PathFillType.evenOdd;
    canvas.drawPath(dimPath, Paint()..color = Colors.black.withValues(alpha: 0.6));

    // 四角括号
    const cornerLength = 30.0;
    const radius = 20.0;
    final cornerPaint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round;
    final corners = <(Offset, Offset, Offset)>[
      // (角点, 横向端点, 纵向端点)
      (frame.topLeft, frame.topLeft + const Offset(cornerLength, 0), frame.topLeft + const Offset(0, cornerLength)),
      (frame.topRight, frame.topRight + const Offset(-cornerLength, 0), frame.topRight + const Offset(0, cornerLength)),
      (frame.bottomLeft, frame.bottomLeft + const Offset(cornerLength, 0), frame.bottomLeft + const Offset(0, -cornerLength)),
      (frame.bottomRight, frame.bottomRight + const Offset(-cornerLength, 0), frame.bottomRight + const Offset(0, -cornerLength)),
    ];
    for (final (corner, horizontal, vertical) in corners) {
      final path = Path()
        ..moveTo(horizontal.dx, horizontal.dy)
        ..lineTo(corner.dx + (horizontal.dx > corner.dx ? radius : -radius), corner.dy)
        ..quadraticBezierTo(corner.dx, corner.dy, corner.dx, corner.dy + (vertical.dy > corner.dy ? radius : -radius))
        ..lineTo(vertical.dx, vertical.dy);
      canvas.drawPath(path, cornerPaint);
    }

    // 扫描线：主题色渐变光带 + 中心亮线，框内上下扫动
    final y = frame.top + frame.height * progress;
    final inset = 14.0;
    final lineRect = Rect.fromLTRB(frame.left + inset, y - 18, frame.right - inset, y + 18);
    final glowPaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [color.withValues(alpha: 0), color.withValues(alpha: 0.28), color.withValues(alpha: 0)],
      ).createShader(lineRect);
    canvas.drawRect(lineRect, glowPaint);
    canvas.drawLine(
      Offset(frame.left + inset, y),
      Offset(frame.right - inset, y),
      Paint()
        ..color = color
        ..strokeWidth = 2.5
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(_ScanFramePainter oldDelegate) =>
      oldDelegate.frame != frame || oldDelegate.progress != progress || oldDelegate.color != color;
}
