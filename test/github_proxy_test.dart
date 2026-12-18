import 'package:easy_tv_live/util/github_proxy.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('旧设置迁移', () {
    test('0 关闭 → 直连', () {
      expect(GithubProxy.migrateLegacy(0).mode, DataProxyMode.direct);
    });
    test('1 旧代理1（旧自动）→ 关闭直连', () {
      expect(GithubProxy.migrateLegacy(1).mode, DataProxyMode.direct);
    });
    test('2 旧代理2 → 手动 keleyaa', () {
      final migrated = GithubProxy.migrateLegacy(2);
      expect(migrated.mode, DataProxyMode.manual);
      expect(migrated.manualRouteId, 'keleyaa');
    });
    test('未知值 → 关闭直连不崩', () {
      expect(GithubProxy.migrateLegacy(99).mode, DataProxyMode.direct);
    });
  });

  group('线路改写', () {
    const raw = 'https://raw.githubusercontent.com/aiyakuaile/easy_tv_live/main/versions.json';

    test('前缀代理拼接原始地址', () {
      final route = GithubProxy.routeById('gh-proxy')!;
      expect(GithubProxy.urlForRoute(route, raw), 'https://gh-proxy.com/$raw');
    });

    test('直连不改写原始地址', () {
      expect(GithubProxy.urlForRoute(GithubProxy.directRoute, raw), raw);
    });

    test('剥掉历史代理前缀还原原始地址', () {
      expect(GithubProxy.normalize('https://old-proxy.example/$raw'), raw);
      expect(GithubProxy.isGithubUrl('https://old-proxy.example/$raw'), isTrue);
      expect(GithubProxy.isGithubUrl('https://example.com/list.m3u'), isFalse);
    });
  });
}
