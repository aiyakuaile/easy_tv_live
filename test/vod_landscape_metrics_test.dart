import 'dart:ui' show Size;

import 'package:easy_tv_live/vod/vod_layout.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('横屏顶栏布局指标断点', () {
    test('手机小横屏压缩顶栏与边距，内容全宽', () {
      for (final size in [const Size(640, 360), const Size(844, 390), const Size(915, 412)]) {
        final m = VodLandscapeMetrics.resolve(VodForm.phoneLandscape, size);
        expect(m.compactHeight, isTrue, reason: '$size');
        expect(m.sourceBarHeight, 48);
        expect(m.pagePadding, 16);
        expect(m.contentWidth, size.width - 32);
      }
    });

    test('平板横屏放大顶栏边距与卡宽', () {
      final m = VodLandscapeMetrics.resolve(VodForm.phoneLandscape, const Size(1180, 820));
      expect(m.compactHeight, isFalse);
      expect(m.sourceBarHeight, 56);
      expect(m.pagePadding, 28);
      expect(m.targetCardWidth, greaterThan(140));
    });

    test('TV 三档保留安全边距与大顶栏', () {
      final hd = VodLandscapeMetrics.resolve(VodForm.tv, const Size(960, 540));
      final fhd = VodLandscapeMetrics.resolve(VodForm.tv, const Size(1280, 720));
      final big = VodLandscapeMetrics.resolve(VodForm.tv, const Size(1920, 1080));
      expect(hd.pagePadding, 36);
      expect(fhd.pagePadding, 44);
      expect(big.pagePadding, 52);
      expect(big.sourceBarHeight, greaterThan(hd.sourceBarHeight));
      expect(big.targetCardWidth, greaterThan(hd.targetCardWidth));
    });

    test('网格列数随内容宽走，卡宽不挤不稀', () {
      final cases = <(VodForm, Size)>[
        (VodForm.phoneLandscape, const Size(640, 360)),
        (VodForm.phoneLandscape, const Size(915, 412)),
        (VodForm.phoneLandscape, const Size(1180, 820)),
        (VodForm.tv, const Size(960, 540)),
        (VodForm.tv, const Size(1280, 720)),
        (VodForm.tv, const Size(1920, 1080)),
      ];
      for (final (form, size) in cases) {
        final m = VodLandscapeMetrics.resolve(form, size);
        final cols = m.posterColumnsFor(m.contentWidth);
        final card = m.gridCardWidth(m.contentWidth);
        expect(cols, inInclusiveRange(4, 9), reason: '$form $size cols=$cols');
        expect(card, inInclusiveRange(104, 200), reason: '$form $size card=$card');
        // 栏目行卡宽与网格卡宽接近，同一屏两种卡不差太多。
        final section = m.sectionCardWidthFor(m.contentWidth);
        expect((section - card).abs(), lessThan(36), reason: '$form $size section=$section card=$card');
        // 行高 = 海报 2:3 + 文字区。
        expect(m.sectionRailHeightFor(section), closeTo(section * 1.5 + m.cardTextHeight, 0.01));
      }
    });

    test('小横屏一屏至少看一整栏加下一栏标题', () {
      // 640×360：顶栏 48 + 栏目标题约 36 + 栏目行高，应小于屏高。
      final m = VodLandscapeMetrics.resolve(VodForm.phoneLandscape, const Size(640, 360));
      final card = m.sectionCardWidthFor(m.contentWidth);
      final total = m.sourceBarHeight + 12 + m.sectionTitleSize + 8 + m.sectionRailHeightFor(card);
      expect(total, lessThan(360));
    });

    test('直播频道列数随宽走', () {
      final small = VodLandscapeMetrics.resolve(VodForm.phoneLandscape, const Size(640, 360));
      final tv = VodLandscapeMetrics.resolve(VodForm.tv, const Size(1280, 720));
      expect(small.liveColumnsFor(small.contentWidth), inInclusiveRange(2, 3));
      expect(tv.liveColumnsFor(tv.contentWidth), inInclusiveRange(3, 5));
    });
  });
}
