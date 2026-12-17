/// 选集分组纯逻辑：集数多时每 50 集一组横滑选择，
/// 支持定位当前集所在组与正序/倒序。下标一律指选集列表原始下标
/// （0 起），倒序只改变展示顺序，不改变下标语义，
/// 播放/续播定位不受展示顺序影响。
library;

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
