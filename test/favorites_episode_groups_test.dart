import 'package:easy_tv_live/vod/episode_groups.dart';
import 'package:easy_tv_live/vod/favorites.dart';
import 'package:easy_tv_live/vod/search_history.dart';
import 'package:flutter_test/flutter_test.dart';

FavoriteEntry fav({String sourceId = 'src-a', String mediaId = 'm1', int addedAt = 1000}) => FavoriteEntry(
  sourceId: sourceId,
  sourceName: '源A',
  subscriptionUrl: 'https://example.com/sub.json',
  mediaId: mediaId,
  title: '示例剧',
  cover: 'https://example.com/cover.jpg',
  addedAt: addedAt,
);

void main() {
  group('收藏存储纯逻辑', () {
    test('encode/decode 往返不丢字段', () {
      final decoded = VodFavorites.decode(VodFavorites.encode([fav()]));
      expect(decoded, hasLength(1));
      final e = decoded.single;
      expect(e.sourceId, 'src-a');
      expect(e.sourceName, '源A');
      expect(e.subscriptionUrl, 'https://example.com/sub.json');
      expect(e.mediaId, 'm1');
      expect(e.title, '示例剧');
      expect(e.cover, 'https://example.com/cover.jpg');
      expect(e.addedAt, 1000);
    });

    test('损坏或为空的存储解析为空列表，不抛错', () {
      expect(VodFavorites.decode(null), isEmpty);
      expect(VodFavorites.decode(''), isEmpty);
      expect(VodFavorites.decode('not json'), isEmpty);
      expect(VodFavorites.decode('{"a":1}'), isEmpty);
      // 缺源/作品标识的脏数据被过滤
      expect(VodFavorites.decode('[{"sourceId":"","mediaId":"m1"},{"sourceId":"s","mediaId":""}]'), isEmpty);
    });

    test('upsert 同源同作品去重置顶，不同源同 id 互不串扰', () {
      var entries = VodFavorites.upsert(const [], fav(mediaId: 'm1', addedAt: 100));
      entries = VodFavorites.upsert(entries, fav(mediaId: 'm2', addedAt: 200));
      entries = VodFavorites.upsert(entries, fav(sourceId: 'src-b', mediaId: 'm1', addedAt: 300));
      expect(entries.map((e) => e.key), ['src-b|m1', 'src-a|m2', 'src-a|m1']);
      // 再次收藏同一部：不重复，更新时间置顶
      entries = VodFavorites.upsert(entries, fav(mediaId: 'm1', addedAt: 400));
      expect(entries, hasLength(3));
      expect(entries.first.key, 'src-a|m1');
    });

    test('upsert 超上限丢最旧的', () {
      var entries = <FavoriteEntry>[];
      for (var i = 0; i < 5; i++) {
        entries = VodFavorites.upsert(entries, fav(mediaId: 'm$i', addedAt: i), cap: 3);
      }
      expect(entries.map((e) => e.mediaId), ['m4', 'm3', 'm2']);
    });

    test('decode 按收藏时间倒序', () {
      final raw = VodFavorites.encode([fav(mediaId: 'old', addedAt: 1), fav(mediaId: 'new', addedAt: 9)]);
      expect(VodFavorites.decode(raw).first.mediaId, 'new');
    });
  });

  group('选集分组纯逻辑', () {
    test('恰好 50 集不分组，51 集分组', () {
      expect(EpisodeGroups.needsGrouping(50), isFalse);
      expect(EpisodeGroups.needsGrouping(51), isTrue);
      expect(EpisodeGroups.needsGrouping(0), isFalse);
    });

    test('ranges 每 50 集一组，末组不足补齐', () {
      expect(EpisodeGroups.ranges(0), isEmpty);
      expect(EpisodeGroups.ranges(1), [const EpisodeGroupRange(0, 1)]);
      expect(EpisodeGroups.ranges(120), [
        const EpisodeGroupRange(0, 50),
        const EpisodeGroupRange(50, 100),
        const EpisodeGroupRange(100, 120),
      ]);
      expect(EpisodeGroups.ranges(120).map((e) => e.label), ['1-50', '51-100', '101-120']);
      expect(const EpisodeGroupRange(0, 1).label, '1');
    });

    test('groupIndexFor 定位当前集所在组，越界钳制', () {
      expect(EpisodeGroups.groupIndexFor(0, 120), 0);
      expect(EpisodeGroups.groupIndexFor(49, 120), 0);
      expect(EpisodeGroups.groupIndexFor(50, 120), 1);
      expect(EpisodeGroups.groupIndexFor(119, 120), 2);
      expect(EpisodeGroups.groupIndexFor(999, 120), 2);
      expect(EpisodeGroups.groupIndexFor(-5, 120), 0);
      expect(EpisodeGroups.groupIndexFor(3, 0), 0);
    });

    test('倒序：组序与组内集序同时反转，下标语义不变', () {
      expect(EpisodeGroups.displayGroupOrder(3, descending: false), [0, 1, 2]);
      expect(EpisodeGroups.displayGroupOrder(3, descending: true), [2, 1, 0]);
      const range = EpisodeGroupRange(100, 103);
      expect(EpisodeGroups.indicesInGroup(range, descending: false), [100, 101, 102]);
      expect(EpisodeGroups.indicesInGroup(range, descending: true), [102, 101, 100]);
      expect(EpisodeGroups.orderedIndices(4, descending: true), [3, 2, 1, 0]);
      expect(EpisodeGroups.orderedIndices(0, descending: true), isEmpty);
    });
  });

  group('选集网格布局估算', () {
    // 竖屏详情：内容宽约 352（390 屏宽扣页面边距与角标留白），首选 5 列。
    EpisodeGridLayout portrait(List<String> labels) =>
        EpisodeGrid.resolve(labels: labels, availableWidth: 352, preferredColumns: 5, fontSize: 14, minCellHeight: 42);

    test('短集名保持首选列数、单行、最小高度', () {
      final layout = portrait([for (var i = 1; i <= 25; i++) '第$i集']);
      expect(layout.columns, 5);
      expect(layout.lines, 1);
      expect(layout.cellHeight, 42);
    });

    test('第100集竖屏单行放得下（图标为角标不占文字宽度）', () {
      final layout = portrait([for (var i = 1; i <= 120; i++) '第$i集']);
      expect(layout.columns, 5);
      expect(layout.lines, 1);
    });

    test('日期长集名竖屏换行 3 行完整显示，行高统一加高', () {
      final layout = portrait([for (var i = 1; i <= 25; i++) '2026年12月${i.toString().padLeft(2, '0')}日']);
      expect(layout.columns, 5);
      expect(layout.lines, 3);
      expect(layout.cellHeight, 64.5);
    });

    test('超长集名 3 行放不下时减少列数加宽按钮', () {
      final layout = portrait(['2026年12月18日第25期特别节目完整版']);
      expect(layout.columns, 3);
      expect(layout.lines, 3);
    });

    test('极端超长集名最少列数 + 3 行封顶省略', () {
      final layout = portrait(['这是一个极端超长的集名用来验证三行封顶省略不会无限加高网格']);
      expect(layout.columns, 3);
      expect(layout.lines, EpisodeGrid.maxLines);
      expect(layout.cellHeight, 64.5);
    });

    test('安卓 TV 详情宽格日期集名单行、更长集名 2 行', () {
      EpisodeGridLayout tv(List<String> labels) => EpisodeGrid.resolve(
        labels: labels,
        availableWidth: 1554,
        preferredColumns: 10,
        fontSize: 17,
        minCellHeight: 60,
        verticalPadding: 16,
      );
      expect(tv(['2026年12月18日']).lines, 1);
      expect(tv(['2026年12月18日']).columns, 10);
      final twoLines = tv(['2026年12月18日星期五']);
      expect(twoLines.lines, 2);
      expect(twoLines.cellHeight, 60);
    });

    test('空集名列表回退首选列数与最小高度', () {
      final layout = portrait(const []);
      expect(layout.columns, 5);
      expect(layout.lines, 1);
      expect(layout.cellHeight, 42);
    });

    test('集名宽度估算：中文 1em、数字 0.6em', () {
      expect(EpisodeGrid.estimateLabelWidth('第1集', 14), closeTo(36.4, 0.001));
      expect(EpisodeGrid.estimateLabelWidth('2026', 10), closeTo(24, 0.001));
    });
  });

  group('搜索历史纯逻辑', () {
    test('merge 去重、置顶、去空白、截断', () {
      var history = VodSearchHistory.merge(const [], ' 庆余年 ');
      history = VodSearchHistory.merge(history, '三体');
      history = VodSearchHistory.merge(history, '庆余年');
      expect(history, ['庆余年', '三体']);
      expect(VodSearchHistory.merge(history, '   '), history);
      var capped = <String>[];
      for (var i = 0; i < 25; i++) {
        capped = VodSearchHistory.merge(capped, '词$i');
      }
      expect(capped, hasLength(VodSearchHistory.maxEntries));
      expect(capped.first, '词24');
    });

    test('decode 损坏返回空，脏数据过滤去重', () {
      expect(VodSearchHistory.decode(null), isEmpty);
      expect(VodSearchHistory.decode('oops'), isEmpty);
      expect(VodSearchHistory.decode('["a"," a ","","b"]'), ['a', 'b']);
    });
  });
}
