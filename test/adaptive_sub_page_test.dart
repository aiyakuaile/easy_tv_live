import 'package:easy_tv_live/widget/adaptive_sub_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('portrait and narrow windows stay full screen', () {
    expect(AdaptiveSubPage.panelWidthFor(const Size(390, 844)), isNull);
    expect(AdaptiveSubPage.panelWidthFor(const Size(640, 360)), isNull);
    expect(AdaptiveSubPage.sheetMaxWidthFor(const Size(390, 844)), isNull);
  });

  test('landscape panel width adapts and caps', () {
    expect(AdaptiveSubPage.panelWidthFor(const Size(844, 390)), 640);
    expect(AdaptiveSubPage.panelWidthFor(const Size(1280, 720)), 900);
    expect(AdaptiveSubPage.panelWidthFor(const Size(1920, 1080)), 900);
    expect(AdaptiveSubPage.panelWidthFor(const Size(1920, 1080), maxWidth: 720), 720);
    expect(AdaptiveSubPage.sheetMaxWidthFor(const Size(1920, 1080)), 640);
  });
}
