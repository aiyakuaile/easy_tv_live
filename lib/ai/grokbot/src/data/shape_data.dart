import '../models.dart';

class GrokBotShapeData {
  const GrokBotShapeData(
    this.faceX,
    this.faceY,
    this.faceScaleX,
    this.faceScaleY,
    this.eyeScale,
    this.squashOnTurn,
    this.radius,
    this.aspectX,
    this.aspectY,
  );

  final double faceX;
  final double faceY;
  final double faceScaleX;
  final double faceScaleY;
  final double eyeScale;
  final bool squashOnTurn;
  final String radius;
  final double aspectX;
  final double aspectY;
}

const grokBotShapeData = <GrokBotShape, GrokBotShapeData>{
  GrokBotShape.blob: GrokBotShapeData(0, 0, 1, 1, 1, false, '50%', 1, 1),
  GrokBotShape.pebble: GrokBotShapeData(2, 0, .97, .86, 1, false, '43% 57% 48% 52%', 1.02, .94),
  GrokBotShape.bean: GrokBotShapeData(0, 0, .72, .9, .87, true, '58% 42% 54% 46%', .92, 1.02),
  GrokBotShape.egg: GrokBotShapeData(0, 2, .77, .97, .93, false, '50% 50% 56% 44%', .88, 1.05),
  GrokBotShape.squircle: GrokBotShapeData(0, 0, 1, 1, 1, false, '28%', 1, 1),
  GrokBotShape.tablet: GrokBotShapeData(0, 0, .94, .65, .82, true, '28%', .78, 1.08),
  GrokBotShape.capsule: GrokBotShapeData(0, 0, .64, .92, .81, false, '50% / 32%', .64, 1.08),
  GrokBotShape.cylinder: GrokBotShapeData(0, 0, .85, .96, .99, false, '42% / 18%', .82, 1.04),
  GrokBotShape.hex: GrokBotShapeData(0, 0, .91, .91, 1, false, '18%', 1, 1),
  GrokBotShape.gem: GrokBotShapeData(0, 0, .89, .89, .99, false, '35% 15% 38% 18%', .95, 1.02),
  GrokBotShape.crystal: GrokBotShapeData(0, 0, .71, .89, .86, false, '12% 38% 16% 42%', .9, 1.05),
  GrokBotShape.wedge: GrokBotShapeData(0, 24, .7, .7, .79, false, '15% 50% 50% 15%', 1, 1),
  GrokBotShape.shield: GrokBotShapeData(0, 0, .79, .98, .95, false, '45% 45% 58% 58%', .95, 1.05),
  GrokBotShape.dome: GrokBotShapeData(0, 4, .85, .68, .82, false, '50% 50% 30% 30%', 1.02, .92),
  GrokBotShape.arch: GrokBotShapeData(0, 0, .67, .97, .85, false, '50% 50% 22% 22%', .9, 1.05),
  GrokBotShape.cloud: GrokBotShapeData(0, 4, .79, .7, .81, true, '42% 58% 48% 52%', 1.05, .88),
  GrokBotShape.teardrop: GrokBotShapeData(0, 22, .79, .79, .88, false, '50% 50% 62% 38%', .9, 1.05),
  GrokBotShape.leaf: GrokBotShapeData(0, 0, .73, .91, .88, false, '62% 38% 62% 38%', .88, 1.05),
};
