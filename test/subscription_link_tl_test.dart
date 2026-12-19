import 'package:easy_tv_live/util/subscription_add_util.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('影视源仅改 tl', () {
    test('withTl 只更新 tl，其余参数与 fragment 原样保留', () {
      expect(
        SubscriptionAddUtil.withTl('https://a.com/list.json?ua=X&tl=old&token=1#frag', '新 名'),
        'https://a.com/list.json?ua=X&tl=%E6%96%B0+%E5%90%8D&token=1#frag',
      );
      expect(SubscriptionAddUtil.withTl('https://a.com/list.json?ua=X', 'abc'), 'https://a.com/list.json?ua=X&tl=abc');
      expect(SubscriptionAddUtil.withTl('https://a.com/list.json?tl=old&ua=X', ''), 'https://a.com/list.json?ua=X');
    });

    test('onlyTlChanged 拒绝改主体/ua/其他参数', () {
      const old = 'https://a.com/list.json?ua=X&tl=old&token=1#frag';
      expect(SubscriptionAddUtil.onlyTlChanged(old, 'https://a.com/list.json?ua=X&tl=new&token=1#frag'), isTrue);
      expect(SubscriptionAddUtil.onlyTlChanged(old, 'https://a.com/list.json?ua=X&token=1#frag'), isTrue);
      expect(SubscriptionAddUtil.onlyTlChanged(old, 'https://b.com/list.json?ua=X&tl=old&token=1#frag'), isFalse);
      expect(SubscriptionAddUtil.onlyTlChanged(old, 'https://a.com/list.json?ua=Y&tl=old&token=1#frag'), isFalse);
      expect(SubscriptionAddUtil.onlyTlChanged(old, 'https://a.com/list.json?ua=X&tl=old&token=2#frag'), isFalse);
      expect(SubscriptionAddUtil.onlyTlChanged(old, 'https://a.com/list.json?ua=X&tl=old&token=1'), isFalse);
    });
  });

  group('直播源主体与 tl/ua 可改', () {
    test('withTlUa 改主体/tl/ua，其余参数与 fragment 原样保留，空值不拼接', () {
      expect(
        SubscriptionAddUtil.withTlUa(
          'https://a.com/list.m3u?token=abc&tl=old#frag',
          tl: '新源',
          ua: 'MyUA',
          base: 'https://b.com/new.m3u',
        ),
        'https://b.com/new.m3u?token=abc&tl=%E6%96%B0%E6%BA%90&ua=MyUA#frag',
      );
      expect(
        SubscriptionAddUtil.withTlUa('https://a.com/list.m3u?tl=old&ua=X&token=abc', tl: '', ua: ''),
        'https://a.com/list.m3u?token=abc',
      );
    });

    test('onlyTlUaChanged 允许改主体/tl/ua，拒绝改其他参数/fragment', () {
      const old = 'https://a.com/list.m3u?tl=old&ua=X&token=abc#frag';
      expect(SubscriptionAddUtil.onlyTlUaChanged(old, 'https://b.com/x.m3u?tl=new&ua=Y&token=abc#frag'), isTrue);
      expect(SubscriptionAddUtil.onlyTlUaChanged(old, 'https://b.com/x.m3u?token=abc#frag'), isTrue);
      expect(SubscriptionAddUtil.onlyTlUaChanged(old, 'https://b.com/x.m3u?tl=old&ua=X&token=xyz#frag'), isFalse);
      expect(SubscriptionAddUtil.onlyTlUaChanged(old, 'https://b.com/x.m3u?tl=old&ua=X&token=abc'), isFalse);
      expect(SubscriptionAddUtil.onlyTlUaChanged(old, 'https://b.com/x.m3u?tl=old&ua=X&token=abc&extra=1#frag'), isFalse);
    });
  });
}
