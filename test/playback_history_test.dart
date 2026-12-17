import 'package:easy_tv_live/vod/playback_history.dart';
import 'package:flutter_test/flutter_test.dart';

PlaybackHistoryEntry entry({
  String sourceId = 'src-a',
  String mediaId = 'm1',
  int episodeIndex = 2,
  int positionSec = 754,
  int durationSec = 2700,
  int updatedAt = 1000,
  bool finished = false,
}) => PlaybackHistoryEntry(
  sourceId: sourceId,
  sourceName: '源A',
  mediaId: mediaId,
  playlistId: 'line-1',
  episodeId: 'ep3',
  episodeIndex: episodeIndex,
  episodeLabel: '3',
  positionSec: positionSec,
  durationSec: durationSec,
  title: '示例剧',
  cover: 'https://example.com/cover.jpg',
  updatedAt: updatedAt,
  finished: finished,
);

void main() {
  group('续播记录序列化', () {
    test('encode/decode 往返不丢字段', () {
      final decoded = PlaybackHistory.decode(PlaybackHistory.encode([entry()]));
      expect(decoded, hasLength(1));
      final e = decoded.single;
      expect(e.sourceId, 'src-a');
      expect(e.mediaId, 'm1');
      expect(e.playlistId, 'line-1');
      expect(e.episodeId, 'ep3');
      expect(e.episodeIndex, 2);
      expect(e.positionSec, 754);
      expect(e.durationSec, 2700);
      expect(e.title, '示例剧');
      expect(e.cover, 'https://example.com/cover.jpg');
      expect(e.finished, isFalse);
    });

    test('损坏或为空的存储解析为空列表，不抛错', () {
      expect(PlaybackHistory.decode(null), isEmpty);
      expect(PlaybackHistory.decode(''), isEmpty);
      expect(PlaybackHistory.decode('not json'), isEmpty);
      expect(PlaybackHistory.decode('{"a":1}'), isEmpty);
      // 缺源/作品 id 的脏数据被过滤
      expect(PlaybackHistory.decode('[{"mediaId":"x"},{"sourceId":"s"}]'), isEmpty);
    });

    test('decode 按更新时间倒序', () {
      final raw = PlaybackHistory.encode([
        entry(mediaId: 'old', updatedAt: 100),
        entry(mediaId: 'new', updatedAt: 300),
        entry(mediaId: 'mid', updatedAt: 200),
      ]);
      expect(PlaybackHistory.decode(raw).map((e) => e.mediaId), ['new', 'mid', 'old']);
    });
  });

  group('续播记录合并', () {
    test('同源同作品覆盖旧记录并置顶', () {
      final merged = PlaybackHistory.upsert([
        entry(mediaId: 'm2', updatedAt: 500),
        entry(updatedAt: 100),
      ], entry(positionSec: 900, updatedAt: 800));
      expect(merged, hasLength(2));
      expect(merged.first.mediaId, 'm1');
      expect(merged.first.positionSec, 900);
    });

    test('不同源的同 id 作品互不覆盖', () {
      final merged = PlaybackHistory.upsert([entry(sourceId: 'src-b', updatedAt: 100)], entry(updatedAt: 200));
      expect(merged, hasLength(2));
    });

    test('超出上限丢最旧的', () {
      final many = [for (var i = 0; i < 5; i++) entry(mediaId: 'm$i', updatedAt: i)];
      final merged = PlaybackHistory.upsert(many, entry(mediaId: 'new', updatedAt: 99), cap: 3);
      expect(merged.map((e) => e.mediaId), ['new', 'm4', 'm3']);
    });
  });

  group('是否值得续播', () {
    test('中段进度可续播，进度比例正确', () {
      final e = entry(positionSec: 1350, durationSec: 2700);
      expect(e.isResumable, isTrue);
      expect(e.progress, 0.5);
      expect(e.remainingSec, 1350);
    });

    test('开头几秒、片尾、已看完都不续播', () {
      expect(entry(positionSec: 3).isResumable, isFalse);
      expect(entry(positionSec: 2690, durationSec: 2700).isResumable, isFalse);
      expect(entry(positionSec: 754, finished: true).isResumable, isFalse);
    });

    test('总时长未知时只要播过开头就可续播', () {
      final e = entry(positionSec: 120, durationSec: 0);
      expect(e.isResumable, isTrue);
      expect(e.progress, 0);
      expect(e.remainingSec, -1);
    });
  });
}
