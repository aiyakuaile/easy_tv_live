/// 选集分组纯逻辑：集数多时每 50 集一组横滑选择，
/// 支持定位当前集所在组与正序/倒序。下标一律指选集列表原始下标
/// （0 起），倒序只改变展示顺序，不改变下标语义，
/// 播放/续播定位不受展示顺序影响。
/// 另含选集网格布局估算（列数/行数/统一行高），详情页与播放页共用。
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

/// 选集网格布局结果：列数、统一文字行数、统一按钮高度
/// （网格 delegate 的 mainAxisExtent），同一网格所有行等高，
/// 遥控焦点上下移动距离恒定、不跳。
class EpisodeGridLayout {
  final int columns;

  /// 本组最长集名需要的行数（1~[EpisodeGrid.maxLines]），
  /// 按钮文字 maxLines 与此一致，长集名换行完整显示。
  final int lines;

  /// 统一按钮高度：短集名取最小高度不显得空，
  /// 长集名按行数加高。
  final double cellHeight;

  const EpisodeGridLayout({required this.columns, required this.lines, required this.cellHeight});

  @override
  String toString() => 'EpisodeGridLayout(columns: $columns, lines: $lines, cellHeight: $cellHeight)';
}

/// 选集网格布局估算纯逻辑：按本组最长集名估算需要的行数，
/// 统一行高；集名长到首选列数下 3 行也放不下时逐步减少列数
/// （按钮变宽）直到放得下或到达最少列数，极端超长才 3 行省略。
/// 宽度估算偏保守（宁可多算一行），避免估算 2 行实际溢出被截断。
abstract final class EpisodeGrid {
  /// 集名最多显示行数，超出省略。
  static const int maxLines = 3;

  /// 文字行高倍数，与按钮 Text 的 height 一致。
  static const double lineHeightFactor = 1.25;

  /// 换行损耗：后续每行因断行位置（词/日期段不能任意拆）
  /// 实际可用宽度按首行的此比例估算。
  static const double _wrapEfficiency = 0.86;

  /// 估算一段集名在 [fontSize] 下的渲染宽度（逻辑像素）。
  /// 中文/全角按 1em，数字/字母按 0.6em（略宽于常见字体实际值，
  /// 兼顾当前集加粗），空格与半角标点更窄。
  static double estimateLabelWidth(String label, double fontSize) {
    var em = 0.0;
    for (final rune in label.runes) {
      em += _runeEm(rune);
    }
    return em * fontSize;
  }

  static double _runeEm(int rune) {
    if (rune == 0x20) return 0.32; // 空格
    if (rune < 0x80) {
      final isAlnum = (rune >= 0x30 && rune <= 0x39) || (rune >= 0x41 && rune <= 0x5A) || (rune >= 0x61 && rune <= 0x7A);
      return isAlnum ? 0.6 : 0.42; // 半角标点（- . / : 等）
    }
    // 全角/中文/日韩假名等宽字符。
    if (rune >= 0x1100 &&
        (rune <= 0x11FF || // 谚文字母
            (rune >= 0x2E80 && rune <= 0x9FFF) || // 部首/汉字/假名
            (rune >= 0xA000 && rune <= 0xA4FF) ||
            (rune >= 0xAC00 && rune <= 0xD7A3) || // 谚文音节
            (rune >= 0xF900 && rune <= 0xFAFF) ||
            (rune >= 0xFE30 && rune <= 0xFE6F) ||
            (rune >= 0xFF00 && rune <= 0xFF60) || // 全角符号
            (rune >= 0x20000 && rune <= 0x2FA1F))) {
      return 1.0;
    }
    return 0.7;
  }

  /// 单个集名在每行可用宽度 [textWidth] 下需要的行数（不封顶）。
  static int linesForLabel(String label, {required double textWidth, required double fontSize}) {
    if (textWidth <= 0) return maxLines + 1;
    var total = 0;
    for (final segment in label.split('\n')) {
      final width = estimateLabelWidth(segment, fontSize);
      var lines = 1;
      // n 行可容纳宽度：首行全宽，后续行计换行损耗。
      while (width > textWidth * (1 + (lines - 1) * _wrapEfficiency)) {
        lines++;
        if (lines > maxLines + 2) break;
      }
      total += lines;
    }
    return total;
  }

  /// 按本组全部集名解析网格布局。
  ///
  /// [availableWidth] 为网格内容区宽度（已扣页面/面板内边距）；
  /// [preferredColumns] 为该形态首选列数（短集名保持不变）；
  /// [fontSize] 传已乘系统文字缩放的有效字号；
  /// [minCellHeight] 为短集名时的按钮最小高度（触摸/遥控目标）；
  /// [horizontalPadding]/[verticalPadding] 为按钮内文字总内边距。
  static EpisodeGridLayout resolve({
    required List<String> labels,
    required double availableWidth,
    required int preferredColumns,
    required double fontSize,
    required double minCellHeight,
    double spacing = 10,
    double horizontalPadding = 8,
    double verticalPadding = 12,
  }) {
    final preferred = math.max(1, preferredColumns);
    // 最少列数：首选的一半（向上取整），按钮至多变宽一倍，
    // 再宽就宁可 3 行省略也不把网格拉得过长。
    final minColumns = math.min(preferred, math.max(2, (preferred / 2).ceil()));
    if (labels.isEmpty || availableWidth <= 0) {
      return EpisodeGridLayout(columns: preferred, lines: 1, cellHeight: minCellHeight);
    }
    int linesAt(int columns) {
      final cellWidth = (availableWidth - spacing * (columns - 1)) / columns;
      final textWidth = math.max(1.0, cellWidth - horizontalPadding);
      var lines = 1;
      for (final label in labels) {
        lines = math.max(lines, linesForLabel(label, textWidth: textWidth, fontSize: fontSize));
        if (lines > maxLines && columns == minColumns) break;
      }
      return lines;
    }

    var columns = minColumns;
    var lines = maxLines;
    for (var candidate = preferred; candidate >= minColumns; candidate--) {
      final needed = linesAt(candidate);
      if (needed <= maxLines) {
        columns = candidate;
        lines = needed;
        break;
      }
      if (candidate == minColumns) {
        columns = minColumns;
        lines = maxLines; // 极端超长：最宽按钮 + 3 行省略
      }
    }
    final contentHeight = lines * fontSize * lineHeightFactor + verticalPadding;
    return EpisodeGridLayout(columns: columns, lines: lines, cellHeight: math.max(minCellHeight, contentHeight));
  }
}
