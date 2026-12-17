import 'package:easy_tv_live/plugin/plugin_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('激活订阅单一事实源', () {
    test('影视激活时，保留 selected 的直播默认源不显示使用中', () {
      const state = ActiveSubscriptionState(kind: ActiveSubscriptionKind.vod, vodUrl: 'https://example.com/vod.json');

      expect(state.isLiveActive(selected: true), isFalse);
      expect(state.isVodActive('https://example.com/vod.json'), isTrue);
      expect(state.isVodActive('https://example.com/other.json'), isFalse);
    });

    test('直播激活时，只有 selected 的直播源显示使用中，影视不显示', () {
      const state = ActiveSubscriptionState(kind: ActiveSubscriptionKind.live, vodUrl: 'https://example.com/vod.json');

      expect(state.isLiveActive(selected: true), isTrue);
      expect(state.isLiveActive(selected: false), isFalse);
      expect(state.isVodActive('https://example.com/vod.json'), isFalse);
    });

    test('任意状态下直播与影视最多一个使用中', () {
      for (final state in [
        const ActiveSubscriptionState(kind: ActiveSubscriptionKind.live, vodUrl: 'vod-a'),
        const ActiveSubscriptionState(kind: ActiveSubscriptionKind.vod, vodUrl: 'vod-a'),
      ]) {
        final activeCount = [
          state.isLiveActive(selected: true),
          state.isVodActive('vod-a'),
          state.isVodActive('vod-b'),
        ].where((e) => e).length;
        expect(activeCount, 1);
      }
    });

    test('旧存储值解析：未知类型按直播，空影视地址不误判', () {
      final live = ActiveSubscriptionState.fromStored(null, null);
      expect(live.kind, ActiveSubscriptionKind.live);
      expect(live.isVodActive(''), isFalse);

      final vod = ActiveSubscriptionState.fromStored('vod', 'vod-a');
      expect(vod.kind, ActiveSubscriptionKind.vod);
      expect(vod.vodUrl, 'vod-a');
    });
  });
}
