import 'dart:ui';

/// Colors used to render a [GrokBot].
///
/// [badgeColor] and [particleColor] are reserved for future effects and are
/// not painted in the current release.
class GrokBotThemeData {
  /// Creates a GrokBot theme.
  const GrokBotThemeData({
    this.bodyColor = const Color(0xff5b7fe5),
    this.eyeColor = const Color(0xfffffdf7),
    this.guideColor = const Color(0xff6e7067),
    this.centroidColor = const Color(0xffe36f3d),
    this.badgeColor = const Color(0xff5b7fe5),
    this.particleColor = const Color(0xffe36f3d),
  });

  /// The body fill color.
  final Color bodyColor;

  /// The eye fill color.
  final Color eyeColor;

  /// The optional spherical guide color.
  final Color guideColor;

  /// The optional eye centroid marker color.
  final Color centroidColor;

  /// Reserved color for a future badge effect.
  final Color badgeColor;

  /// Reserved color for future particle effects.
  final Color particleColor;

  /// A dark-surface color preset.
  static const dark = GrokBotThemeData(
    bodyColor: Color(0xff6689ea),
    eyeColor: Color(0xff181a15),
    guideColor: Color(0xffa5a89d),
    centroidColor: Color(0xffff8b5e),
    badgeColor: Color(0xff6689ea),
    particleColor: Color(0xffff8b5e),
  );

  /// Returns a copy with selected fields replaced.
  GrokBotThemeData copyWith({
    Color? bodyColor,
    Color? eyeColor,
    Color? guideColor,
    Color? centroidColor,
    Color? badgeColor,
    Color? particleColor,
  }) => GrokBotThemeData(
    bodyColor: bodyColor ?? this.bodyColor,
    eyeColor: eyeColor ?? this.eyeColor,
    guideColor: guideColor ?? this.guideColor,
    centroidColor: centroidColor ?? this.centroidColor,
    badgeColor: badgeColor ?? this.badgeColor,
    particleColor: particleColor ?? this.particleColor,
  );

  /// Linearly interpolates between two themes.
  static GrokBotThemeData lerp(GrokBotThemeData a, GrokBotThemeData b, double t) => GrokBotThemeData(
    bodyColor: Color.lerp(a.bodyColor, b.bodyColor, t)!,
    eyeColor: Color.lerp(a.eyeColor, b.eyeColor, t)!,
    guideColor: Color.lerp(a.guideColor, b.guideColor, t)!,
    centroidColor: Color.lerp(a.centroidColor, b.centroidColor, t)!,
    badgeColor: Color.lerp(a.badgeColor, b.badgeColor, t)!,
    particleColor: Color.lerp(a.particleColor, b.particleColor, t)!,
  );
}
