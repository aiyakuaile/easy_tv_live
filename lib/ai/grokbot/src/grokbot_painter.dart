import 'dart:math' as math;

import 'package:flutter/rendering.dart';

import 'data/shape_data.dart';
import 'geometry.dart';
import 'theme.dart';

class GrokBotPainter extends CustomPainter {
  const GrokBotPainter({
    required this.rings,
    required this.shape,
    required this.gaze,
    required this.turn,
    required this.eyeScale,
    required this.blinkScale,
    required this.flipX,
    required this.emphasis,
    required this.showGuides,
    required this.theme,
  });

  final List<List<Offset>> rings;
  final GrokBotShapeData shape;
  final Offset gaze;
  final double turn;
  final double eyeScale;
  final double blinkScale;
  final bool flipX;
  final bool emphasis;
  final bool showGuides;
  final GrokBotThemeData theme;

  Path _ringPath(List<Offset> ring) {
    final path = Path()..moveTo(ring.first.dx, ring.first.dy);
    for (final point in ring.skip(1)) {
      path.lineTo(point.dx, point.dy);
    }
    return path..close();
  }

  void _applyBodySquash(Canvas canvas, double bodyScale) {
    canvas
      ..translate(grokBotFaceCenter, grokBotFaceCenter)
      ..scale(bodyScale, 1)
      ..translate(-grokBotFaceCenter, -grokBotFaceCenter);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final side = math.min(size.width, size.height);
    final scaleToCanvas = side / grokBotViewBoxSize;
    canvas
      ..save()
      ..translate((size.width - side) / 2, (size.height - side) / 2)
      ..scale(scaleToCanvas)
      ..translate(grokBotViewBoxInset, grokBotViewBoxInset);

    if (flipX) {
      canvas
        ..translate(grokBotBodyWidth, 0)
        ..scale(-1, 1);
    }

    final body = bodyPathFor(shape);
    final bodyScale = (shape.squashOnTurn ? math.max(math.cos(turn), .55) : 1.0).toDouble();
    final bodyPaint = Paint()
      ..style = PaintingStyle.fill
      ..color = theme.bodyColor;

    canvas.save();
    _applyBodySquash(canvas, bodyScale);
    canvas.drawPath(body, bodyPaint);
    canvas.restore();

    final origin = Offset(grokBotFaceCenter + shape.faceX, grokBotFaceCenter + shape.faceY);
    if (showGuides) {
      canvas.drawOval(
        Rect.fromCenter(center: origin, width: 210 * shape.faceScaleX, height: 70),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = theme.guideColor,
      );
    }

    canvas.save();
    _applyBodySquash(canvas, bodyScale);
    canvas.clipPath(body);
    canvas
      ..translate(grokBotFaceCenter, grokBotFaceCenter)
      ..scale(1 / bodyScale, 1)
      ..translate(-grokBotFaceCenter, -grokBotFaceCenter);

    final mappedGaze = mapNormalizedGaze(gaze);
    final baseScale = eyeScale * (emphasis ? 1.18 : 1) * shape.eyeScale;
    final radius = (105 * math.min(shape.faceScaleX, shape.faceScaleY)).toDouble();
    final eyePaint = Paint()
      ..style = PaintingStyle.fill
      ..color = theme.eyeColor;
    final projectedCenters = <Offset>[];

    for (final ring in rings) {
      final corrected = ring
          .map(
            (point) => Offset(
              origin.dx + (point.dx - grokBotFaceCenter) * shape.faceScaleX,
              origin.dy + (point.dy - grokBotFaceCenter) * shape.faceScaleY,
            ),
          )
          .toList(growable: false);
      final center = centroid(corrected);
      final projection = projectEye(
        centroid: center,
        origin: origin,
        radius: radius,
        turn: turn,
        gaze: mappedGaze,
        scale: baseScale,
        blinkScale: blinkScale,
      );
      projectedCenters.add(projection.center);
      if (!projection.visible) continue;
      canvas
        ..save()
        ..translate(projection.center.dx, projection.center.dy)
        ..scale(projection.scaleX, projection.scaleY)
        ..translate(-center.dx, -center.dy)
        ..drawPath(_ringPath(corrected), eyePaint)
        ..restore();
    }
    canvas.restore();

    if (showGuides) {
      final marker = Paint()
        ..style = PaintingStyle.fill
        ..color = theme.centroidColor;
      for (final point in projectedCenters) {
        canvas.drawCircle(point, 3.5, marker);
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant GrokBotPainter oldDelegate) =>
      oldDelegate.rings != rings ||
      oldDelegate.shape != shape ||
      oldDelegate.gaze != gaze ||
      oldDelegate.turn != turn ||
      oldDelegate.eyeScale != eyeScale ||
      oldDelegate.blinkScale != blinkScale ||
      oldDelegate.flipX != flipX ||
      oldDelegate.emphasis != emphasis ||
      oldDelegate.showGuides != showGuides ||
      oldDelegate.theme != theme;
}
