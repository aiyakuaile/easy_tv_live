/// HLS 广告切片过滤：剔除采集站混进媒体清单的广告分片段。
///
/// 原理是清单层段组剔除：按 `#EXT-X-DISCONTINUITY` 把分片切成段组，
/// 三条规则按可靠度依次判定整组是否为插入广告——
/// 1. URL 特征段：组内全部分片地址都命中广告路径特征；
/// 2. 纯时长中插段：段时长 ≤30s 且前后邻段都 ≥120s（两长夹一短）；
/// 3. 片头插入段：首分片前有 DISCONTINUITY、首段 ≤90s 且 ≤20 片、
///    其后仍有分段。
///
/// 误杀防护优先于漏删：
/// - 多分组封装源（每 N 片一个 DISCONTINUITY、片头组与余组同构）
///   结构上与片头广告无法区分，跳过规则 3；
/// - 删的是整组分片，不删 DISCONTINUITY 标记本身（删标记会让
///   PTS 时间轴错乱），只清首分片前那个失去语义的标记；
/// - 组内 `#EXT-X-KEY` / `#EXT-X-MAP` 保留，正片可能复用同一套
///   解密/初始化配置；
/// - 没有任何一组命中时原样返回清单文本，一个字节不动；
/// - 全部段组都命中时同样原样返回，宁可带广告播也不能播空。
///
/// 必须在清单地址改写成代理地址之前调用：URL 特征只在原始地址上
/// 完整。主清单（带 `#EXT-X-STREAM-INF`）不处理，子清单各自过滤。
library;

/// 过滤结果：处理后的清单文本与剔除统计（供日志定位）。
typedef HlsAdFilterResult = ({String playlist, int removedGroups, int removedSegments});

/// 广告分片地址特征：采集云常把中插广告放在 adjump / advert /
/// ads 这类路径下。组内全部分片都命中才整组删，混入一个正片
/// 分片就整段放过。
final _adUrlPattern = RegExp(r'adjump|advert|/ads?/', caseSensitive: false);

/// 剔除 [playlist] 中的广告段组，返回过滤结果。
HlsAdFilterResult stripHlsAdSegmentGroups(String playlist) {
  const unchanged = (removedGroups: 0, removedSegments: 0);
  // 主清单只引用子清单，没有分片段组可剔，子清单请求时各自过滤。
  if (playlist.contains('#EXT-X-STREAM-INF')) {
    return (playlist: playlist, removedGroups: unchanged.removedGroups, removedSegments: unchanged.removedSegments);
  }
  final parsed = _parse(playlist);
  if (parsed == null || parsed.groups.length < 2) {
    // 没有 DISCONTINUITY 分组就无从区分广告段与正片段，不动。
    return (playlist: playlist, removedGroups: 0, removedSegments: 0);
  }
  final groups = parsed.groups;
  final removed = <int>{};
  for (var i = 0; i < groups.length; i++) {
    if (_isAdGroup(groups, i)) removed.add(i);
  }
  if (removed.isEmpty || removed.length == groups.length) {
    return (playlist: playlist, removedGroups: 0, removedSegments: 0);
  }
  var removedSegments = 0;
  for (final i in removed) {
    removedSegments += groups[i].segments.length;
  }
  return (playlist: _rebuild(parsed, removed), removedGroups: removed.length, removedSegments: removedSegments);
}

bool _isAdGroup(List<_Group> groups, int index) {
  final group = groups[index];
  if (group.segments.isEmpty) return false;
  // 规则 1：URL 特征段，组内全部分片都命中广告路径。
  if (group.segments.every((s) => _adUrlPattern.hasMatch(s.uri))) return true;
  // 规则 2：纯时长中插段，两长夹一短。全片都是短段的源邻段
  // 不够长，不会触发。
  if (group.duration <= 30 &&
      index > 0 &&
      index < groups.length - 1 &&
      groups[index - 1].duration >= 120 &&
      groups[index + 1].duration >= 120) {
    return true;
  }
  // 规则 3：片头插入段。首分片前没有 DISCONTINUITY 的源，片头
  // 与正片同组，结构上分不开，不动。
  if (index == 0 &&
      group.leadingDiscontinuity &&
      group.duration <= 90 &&
      group.segments.length <= 20 &&
      groups.skip(1).any((g) => g.segments.isNotEmpty) &&
      !_isUniformGrouped(groups)) {
    return true;
  }
  return false;
}

/// 多分组封装源判定：每 N 片一个 DISCONTINUITY 切组，片头组与
/// 其余组分片数同构。这类源的片头组是正片封装的一部分，与片头
/// 广告结构上无法区分，宁可漏删不误删。
bool _isUniformGrouped(List<_Group> groups) {
  if (groups.length < 4) return false;
  final headCount = groups.first.segments.length;
  if (headCount == 0) return false;
  final rest = groups.skip(1).where((g) => g.segments.isNotEmpty).toList();
  if (rest.length < 3) return false;
  // 其余组过半与片头组分片数完全一致，即等分封装的签名
  // （末组常是余数不满一组，不要求全部一致）。
  final sameCount = rest.where((g) => g.segments.length == headCount).length;
  return sameCount * 2 >= rest.length;
}

class _Segment {
  _Segment(this.duration, this.uri, this.lines);

  /// `#EXTINF` 时长；解析不出记为无穷大，让时长规则自然不触发。
  final double duration;
  final String uri;

  /// 该分片的全部行（标签行 + 地址行），原样保留顺序。
  final List<String> lines;
}

class _Group {
  _Group(this.leadingDiscontinuity);

  /// 组前是否有 `#EXT-X-DISCONTINUITY`（首组即首分片前那个）。
  final bool leadingDiscontinuity;
  final List<_Segment> segments = [];

  double get duration => segments.fold(0, (sum, s) => sum + s.duration);

  /// 组被剔除时仍要保留的行：KEY/MAP 是状态标签，后续正片可能
  /// 复用同一套解密/初始化配置，删掉会让正片解不开。
  List<String> get retainedLines => [
    for (final segment in segments)
      for (final line in segment.lines)
        if (_isKeyOrMap(line)) line,
  ];
}

class _ParsedPlaylist {
  _ParsedPlaylist(this.header, this.groups, this.footer, this.trailingNewline);

  final List<String> header;
  final List<_Group> groups;
  final List<String> footer;
  final bool trailingNewline;
}

/// 清单级标签：只出现在首分片前，剔除任何段组都不能带走。
bool _isHeaderTag(String line) => const [
  '#EXTM3U',
  '#EXT-X-VERSION',
  '#EXT-X-TARGETDURATION',
  '#EXT-X-MEDIA-SEQUENCE',
  '#EXT-X-DISCONTINUITY-SEQUENCE',
  '#EXT-X-PLAYLIST-TYPE',
  '#EXT-X-I-FRAMES-ONLY',
  '#EXT-X-INDEPENDENT-SEGMENTS',
  '#EXT-X-ALLOW-CACHE',
  '#EXT-X-START',
  '#EXT-X-SERVER-CONTROL',
  '#EXT-X-PART-INF',
  '#EXT-X-DEFINE',
  '#EXT-X-SESSION-KEY',
  '#EXT-X-SESSION-DATA',
  '#EXT-X-CONTENT-STEERING',
].any((prefix) => line == prefix || line.startsWith('$prefix:'));

bool _isKeyOrMap(String line) =>
    line.startsWith('#EXT-X-KEY:') || line == '#EXT-X-KEY' || line.startsWith('#EXT-X-MAP:') || line == '#EXT-X-MAP';

/// 解析媒体清单为头 / 段组 / 尾。结构异常（分片没有 EXTINF 等）
/// 返回 null，调用方原样放行，过滤绝不能把能播的清单改坏。
_ParsedPlaylist? _parse(String playlist) {
  final header = <String>[];
  final footer = <String>[];
  final groups = <_Group>[];
  // 等待归属下一个分片的标签行（KEY/MAP/PROGRAM-DATE-TIME 等）。
  var pending = <String>[];
  var seenSegment = false;
  var pendingDiscontinuity = false;

  _Group currentGroup() {
    if (groups.isEmpty) groups.add(_Group(pendingDiscontinuity));
    return groups.last;
  }

  for (final rawLine in playlist.split('\n')) {
    final line = rawLine.trim();
    if (line.isEmpty) continue;
    if (line == '#EXT-X-DISCONTINUITY') {
      if (!seenSegment && groups.isEmpty) {
        // 首分片前的标记：记在首组上，规则 3 的前提。
        pendingDiscontinuity = true;
      } else {
        groups.add(_Group(true));
      }
      continue;
    }
    if (line.startsWith('#EXTINF')) {
      pending.add(line);
      continue;
    }
    if (line.startsWith('#')) {
      if (line == '#EXT-X-ENDLIST') {
        footer.add(line);
      } else if (!seenSegment && (_isHeaderTag(line) || (pending.isEmpty && !_isKeyOrMap(line)))) {
        // 首分片前的清单级标签（版本/目标时长/媒体序列等）进头，
        // 即使排在 KEY 之后也不能被首组剔除带走。
        // KEY/MAP 是状态标签，归属首分片，剔除首组时靠保留逻辑存活。
        header.add(line);
      } else {
        pending.add(line);
      }
      continue;
    }
    // 非标签行即分片地址，必须有 EXTINF 打头才是合法分片。
    final extinfIndex = pending.indexWhere((l) => l.startsWith('#EXTINF'));
    if (extinfIndex < 0) return null;
    final duration = double.tryParse(pending[extinfIndex].substring('#EXTINF:'.length).split(',').first.trim()) ?? double.infinity;
    currentGroup().segments.add(_Segment(duration, line, [...pending, line]));
    pending = <String>[];
    seenSegment = true;
  }
  if (!seenSegment) return null;
  // 尾随标签（ENDLIST 之外）归尾部，顺序不敏感。
  footer.insertAll(0, pending);
  return _ParsedPlaylist(header, groups, footer, playlist.endsWith('\n'));
}

String _rebuild(_ParsedPlaylist parsed, Set<int> removed) {
  final out = <String>[...parsed.header];
  for (var i = 0; i < parsed.groups.length; i++) {
    final group = parsed.groups[i];
    if (i == 0) {
      // 首组保留时其前导标记原样保留；首组被剔除时该标记失去
      // 语义（前面没有时间轴），一并清掉，只留 KEY/MAP。
      if (!removed.contains(i) && group.leadingDiscontinuity) {
        out.add('#EXT-X-DISCONTINUITY');
      }
    } else {
      // 组间标记一律保留：删标记会让 PTS 时间轴错乱（只闻广告
      // 声不见画面），连续两个标记播放器可正常处理。
      out.add('#EXT-X-DISCONTINUITY');
    }
    if (removed.contains(i)) {
      out.addAll(group.retainedLines);
    } else {
      for (final segment in group.segments) {
        out.addAll(segment.lines);
      }
    }
  }
  out.addAll(parsed.footer);
  final text = out.join('\n');
  return parsed.trailingNewline ? '$text\n' : text;
}
