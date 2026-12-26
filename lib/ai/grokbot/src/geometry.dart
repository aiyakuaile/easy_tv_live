import 'dart:math' as math;
import 'dart:ui';

import 'data/shape_data.dart';

const double grokBotFaceCenter = 114.2705;
const double grokBotBodyWidth = 228.541;
const double grokBotViewBoxSize = 259;
const double grokBotViewBoxInset = 15;

double clampDouble(double value, double minimum, double maximum) => math.max(minimum, math.min(maximum, value));

Offset centroid(List<Offset> ring) {
  var x = 0.0;
  var y = 0.0;
  for (final point in ring) {
    x += point.dx;
    y += point.dy;
  }
  return Offset(x / ring.length, y / ring.length);
}

Offset mapNormalizedGaze(Offset gaze) => Offset(clampDouble(gaze.dx, -1, 1) * 13.2, clampDouble(gaze.dy, -1, 1) * 8.4);

List<String> _expandRadius(List<String> values) => switch (values.length) {
  0 => const ['0', '0', '0', '0'],
  1 => [values[0], values[0], values[0], values[0]],
  2 => [values[0], values[1], values[0], values[1]],
  3 => [values[0], values[1], values[2], values[1]],
  _ => values.take(4).toList(),
};

double _parseRadius(String token, double axisSize) {
  final value = token.trim();
  if (value.endsWith('%')) {
    return (double.tryParse(value.substring(0, value.length - 1)) ?? 0) / 100 * axisSize;
  }
  return double.tryParse(value) ?? 0;
}

List<Radius> parseBorderRadius(String css, double width, double height) {
  final parts = css.split('/');
  final horizontal = _expandRadius(parts.first.trim().split(RegExp(r'\s+')).where((x) => x.isNotEmpty).toList());
  final verticalSource = parts.length > 1 ? parts[1] : parts[0];
  final vertical = _expandRadius(verticalSource.trim().split(RegExp(r'\s+')).where((x) => x.isNotEmpty).toList());
  final radii = List<Radius>.generate(
    4,
    (index) => Radius.elliptical(_parseRadius(horizontal[index], width), _parseRadius(vertical[index], height)),
  );

  void clampPair(int a, int b, double size, bool horizontalAxis) {
    final first = horizontalAxis ? radii[a].x : radii[a].y;
    final second = horizontalAxis ? radii[b].x : radii[b].y;
    final sum = first + second;
    if (sum <= size || sum <= 0) return;
    final scale = size / sum;
    Radius scaled(Radius radius) =>
        horizontalAxis ? Radius.elliptical(radius.x * scale, radius.y) : Radius.elliptical(radius.x, radius.y * scale);
    radii[a] = scaled(radii[a]);
    radii[b] = scaled(radii[b]);
  }

  clampPair(0, 1, width, true);
  clampPair(3, 2, width, true);
  clampPair(0, 3, height, false);
  clampPair(1, 2, height, false);
  return radii;
}

Path bodyPathFor(GrokBotShapeData shape) {
  final width = 210 * shape.aspectX;
  final height = 210 * shape.aspectY;
  final left = grokBotFaceCenter - width / 2;
  final top = grokBotFaceCenter - height / 2;
  final radii = parseBorderRadius(shape.radius, width, height);
  return Path()..addRRect(
    RRect.fromRectAndCorners(
      Rect.fromLTWH(left, top, width, height),
      topLeft: radii[0],
      topRight: radii[1],
      bottomRight: radii[2],
      bottomLeft: radii[3],
    ),
  );
}

class ProjectedEye {
  const ProjectedEye(this.center, this.scaleX, this.scaleY, this.visible);

  final Offset center;
  final double scaleX;
  final double scaleY;
  final bool visible;
}

ProjectedEye projectEye({
  required Offset centroid,
  required Offset origin,
  required double radius,
  required double turn,
  required Offset gaze,
  required double scale,
  required double blinkScale,
}) {
  final offset = centroid.dx - origin.dx;
  final baseLongitude = math.asin(clampDouble(offset / math.max(radius, 1), -1, 1));
  final longitude = baseLongitude + turn;
  final depth = math.cos(longitude);
  final perspective = math.max(depth, .02) / math.max(math.cos(baseLongitude), .02);
  return ProjectedEye(
    Offset(origin.dx + radius * math.sin(longitude) + gaze.dx, centroid.dy + gaze.dy),
    clampDouble(perspective * scale, .02, 2.4),
    clampDouble(blinkScale * scale, .02, 2.4),
    depth > .02,
  );
}
