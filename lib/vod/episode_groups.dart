/// 选集分组纯逻辑：集数多时每 50 集一组横滑选择，
/// 支持定位当前集所在组与正序/倒序。下标一律指选集列表原始下标
/// （0 起），倒序只改变展示顺序，不改变下标语义，
/// 播放/续播定位不受展示顺序影响。
/// 另含选集按钮动态宽度逻辑（按集名长度自适应），详情页与播放页共用。
library;

import 'dart:math' as math;

/// 一组集的范围：原始下标 [start, end)（end 不含）。
class EpisodeGroupRange {
  final int start;
  final int end;
  const EpisodeGroupRange(this.start, this.end);

  int get count => end - start;

  /// 组标签，如「1-50」「101-120」；单集组只显示集号。
  String get label => count <= 1 ? '${start + 1}' : '${start + 1}-$end';

  bool contains(int episodeIndex) => episodeIndex >= start && episodeIndex < end;

  @override
  bool operator ==(Object other) => other is EpisodeGroupRange && other.start == start && other.end == end;

  @override
  int get hashCode => Object.hash(start, end);

  @override
  String toString() => 'EpisodeGroupRange($start, $end)';
}

abstract final class EpisodeGroups {
  /// 每组集数。
  static const int groupSize = 50;

  /// 是否需要分组展示（超过一组才分组，恰好 50 集不分组）。
  static bool needsGrouping(int episodeCount, {int size = groupSize}) => episodeCount > size;

  /// 把 [episodeCount] 集切成每 [size] 集一组；0 集返回空列表。
  static List<EpisodeGroupRange> ranges(int episodeCount, {int size = groupSize}) {
    if (episodeCount <= 0 || size <= 0) return const [];
    return [
      for (var start = 0; start < episodeCount; start += size)
        EpisodeGroupRange(start, start + size > episodeCount ? episodeCount : start + size),
    ];
  }

  /// 第 [episodeIndex] 集所在的组序号（0 起）；
  /// 下标越界时钳制到首/末组，集数为 0 返回 0。
  static int groupIndexFor(int episodeIndex, int episodeCount, {int size = groupSize}) {
    if (episodeCount <= 0 || size <= 0) return 0;
    final clamped = episodeIndex.clamp(0, episodeCount - 1);
    return clamped ~/ size;
  }

  /// 展示顺序下的组序号列表：正序 0,1,2…，倒序末组在前
  /// （最新集所在组排最前，符合追更习惯）。
  static List<int> displayGroupOrder(int groupCount, {required bool descending}) {
    if (groupCount <= 0) return const [];
    final order = [for (var i = 0; i < groupCount; i++) i];
    return descending ? order.reversed.toList() : order;
  }

  /// 一组内集的展示下标：正序从小到大，倒序从大到小。
  static List<int> indicesInGroup(EpisodeGroupRange range, {required bool descending}) {
    final indices = [for (var i = range.start; i < range.end; i++) i];
    return descending ? indices.reversed.toList() : indices;
  }

  /// 无分组时的整表展示下标（集数少时正序/倒序切换用）。
  static List<int> orderedIndices(int episodeCount, {required bool descending}) {
    if (episodeCount <= 0) return const [];
    return indicesInGroup(EpisodeGroupRange(0, episodeCount), descending: descending);
  }
}

/// 选集按钮动态宽度纯逻辑：按钮宽随集名长度自适应，
/// 短集名紧凑、长集名变宽完整显示，不写死列宽。
abstract final class EpisodeButtonWidth {
  /// 按钮左右内边距合计（文字两侧各 14）+ 实测安全余量 2。
  static const double horizontalPadding = 30;

  /// 估算一段集名在 [fontSize] 下的渲染宽度（逻辑像素）。
  /// 中文/全角按 1em，数字/字母按 0.6em，空格与半角标点更窄。
  /// 界面实际用 TextPainter 实测，此估算供无上下文场景与单测。
  static double estimateLabelWidth(String label, double fontSize) {
    var em = 0.0;
    for (final rune in label.runes) {
      em += _runeEm(rune);
    }
    return em * fontSize;
  }

  static double _runeEm(int rune) {
    if (rune == 0x20) return 0.32;
    if (rune < 0x80) {
      final isAlnum = (rune >= 0x30 && rune <= 0x39) || (rune >= 0x41 && rune <= 0x5A) || (rune >= 0x61 && rune <= 0x7A);
      return isAlnum ? 0.6 : 0.42;
    }
    if (rune >= 0x1100 &&
        (rune <= 0x11FF ||
            (rune >= 0x2E80 && rune <= 0x9FFF) ||
            (rune >= 0xA000 && rune <= 0xA4FF) ||
            (rune >= 0xAC00 && rune <= 0xD7A3) ||
            (rune >= 0xF900 && rune <= 0xFAFF) ||
            (rune >= 0xFE30 && rune <= 0xFE6F) ||
            (rune >= 0xFF00 && rune <= 0xFF60) ||
            (rune >= 0x20000 && rune <= 0x2FA1F))) {
      return 1.0;
    }
    return 0.7;
  }

  /// 按集名文字宽度算按钮宽：文字宽 + 内边距，
  /// 钳制在 [minWidth, availableWidth]。
  /// 集名长到超过整行时按钮占满一行，文字换行完整显示不截断。
  static double resolve({required double labelWidth, required double availableWidth, required double minWidth}) {
    if (!labelWidth.isFinite || !availableWidth.isFinite || availableWidth <= 0) return minWidth;
    return (labelWidth + horizontalPadding).clamp(minWidth, math.max(minWidth, availableWidth));
  }
}
