import 'package:easy_tv_live/util/github_proxy.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('旧设置迁移', () {
    test('0 关闭 → 直连', () {
      expect(GithubProxy.migrateLegacy(0).mode, DataProxyMode.direct);
    });
    test('1 旧代理1 → 自动', () {
      expect(GithubProxy.migrateLegacy(1).mode, DataProxyMode.auto);
    });
    test('2 旧代理2 → 手动 keleyaa', () {
      final migrated = GithubProxy.migrateLegacy(2);
      expect(migrated.mode, DataProxyMode.manual);
      expect(migrated.manualRouteId, 'keleyaa');
    });
    test('未知值 → 自动不崩', () {
      expect(GithubProxy.migrateLegacy(99).mode, DataProxyMode.auto);
    });
  });

  group('线路改写', () {
    const raw = 'https://raw.githubusercontent.com/aiyakuaile/easy_tv_live/main/versions.json';
    const release = 'https://github.com/aiyakuaile/easy_tv_live/releases/download/3.0.0/easyTV-3.0.0.apk';

    test('前缀代理拼接原始地址', () {
      final route = GithubProxy.routeById('gh-proxy')!;
      expect(GithubProxy.urlForRoute(route, raw), 'https://gh-proxy.com/$raw');
    });

    test('jsDelivr 只改写 raw 小文件', () {
      expect(
        GithubProxy.urlForRoute(GithubProxy.jsDelivrRoute, raw),
        'https://cdn.jsdelivr.net/gh/aiyakuaile/easy_tv_live@main/versions.json',
      );
      expect(GithubProxy.urlForRoute(GithubProxy.jsDelivrRoute, release), isNull);
    });

    test('剥掉历史代理前缀还原原始地址', () {
      expect(GithubProxy.normalize('https://old-proxy.example/$raw'), raw);
      expect(GithubProxy.isGithubUrl('https://old-proxy.example/$raw'), isTrue);
      expect(GithubProxy.isGithubUrl('https://example.com/list.m3u'), isFalse);
    });
  });
}
