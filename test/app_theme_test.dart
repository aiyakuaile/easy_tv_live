import 'dart:math' as math;
import 'dart:ui' show Color;

import 'package:easy_tv_live/util/app_theme.dart';
import 'package:flutter_test/flutter_test.dart';

double _contrast(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
}

void main() {
  tearDown(() => AppTheme.apply('red'));

  test('色板 6-8 种，id 唯一，默认经典红与改版前三档一致', () {
    expect(AppTheme.colors.length, inInclusiveRange(6, 8));
    expect(AppTheme.colors.map((c) => c.id).toSet().length, AppTheme.colors.length);
    final red = AppTheme.colors.first;
    expect(red.id, 'red');
    expect(red.accent, const Color(0xFFFF3B47));
    expect(red.deep, const Color(0xFFA81F1E));
    expect(red.bright, const Color(0xFFE50914));
  });

  test('每种 accent 在深底可读，bright/deep 上白字可读', () {
    const dark = Color(0xFF0B0D10);
    const white = Color(0xFFFFFFFF);
    for (final color in AppTheme.colors) {
      expect(_contrast(color.accent, dark), greaterThanOrEqualTo(4.5), reason: '${color.name} accent');
      expect(_contrast(color.bright, white), greaterThanOrEqualTo(3.0), reason: '${color.name} bright');
      expect(_contrast(color.deep, white), greaterThanOrEqualTo(4.5), reason: '${color.name} deep');
    }
  });

  test('apply/byId：未知 id 回落默认红', () {
    AppTheme.apply('blue');
    expect(AppTheme.current.id, 'blue');
    expect(AppTheme.accent, AppTheme.byId('blue').accent);
    AppTheme.apply('no-such-color');
    expect(AppTheme.current.id, 'red');
    expect(AppTheme.byId(null).id, 'red');
  });
}
