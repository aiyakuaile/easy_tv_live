import 'package:easy_tv_live/generated/l10n.dart';
import 'package:easy_tv_live/plugin/plugin_host.dart' show PluginCallException;
import 'package:flutter/widgets.dart' show Locale;
import 'package:easy_tv_live/plugin/plugin_service.dart' show SessionRefCount, callWithRevive;
import 'package:easy_tv_live/vod/vod_layout.dart' show vodFriendlyError;
import 'package:flutter_test/flutter_test.dart';

void main() {
  setUpAll(() async {
    await S.load(const Locale('zh', 'CN'));
  });
  group('SessionRefCount', () {
    test('借用方保活时打开者释放不归零', () {
      final count = SessionRefCount();
      count.retain(); // 详情页保活
      expect(count.disposeOwner(), isFalse); // 首页旋转释放自己那份
      expect(count.release(), isTrue); // 详情页关闭才归零
    });

    test('打开者释放幂等', () {
      final count = SessionRefCount();
      expect(count.disposeOwner(), isTrue);
      expect(count.disposeOwner(), isFalse);
      expect(count.refs, 0);
    });

    test('归零后复活补回引用', () {
      final count = SessionRefCount();
      count.disposeOwner();
      count.revive();
      expect(count.refs, 1);
    });
  });

  group('callWithRevive', () {
    test('调用前已卸载先重建再调用', () async {
      var disposed = true;
      var reopened = 0;
      final result = await callWithRevive(
        isDisposed: () => disposed,
        reopen: () async {
          reopened++;
          disposed = false;
        },
        call: () async => 'ok',
      );
      expect(result, 'ok');
      expect(reopened, 1);
    });

    test('调用中被释放抛插件已卸载时重建重试一次', () async {
      var calls = 0;
      var reopened = 0;
      final result = await callWithRevive(
        isDisposed: () => false,
        reopen: () async => reopened++,
        call: () async {
          calls++;
          if (calls == 1) throw const PluginCallException('INTERNAL', '插件已卸载');
          return 'ok';
        },
      );
      expect(result, 'ok');
      expect(calls, 2);
      expect(reopened, 1);
    });

    test('其他错误不重试原样抛', () async {
      var calls = 0;
      await expectLater(
        callWithRevive(
          isDisposed: () => false,
          reopen: () async {},
          call: () async {
            calls++;
            throw const PluginCallException('NETWORK', '网络请求失败');
          },
        ),
        throwsA(isA<PluginCallException>()),
      );
      expect(calls, 1);
    });

    test('重试仍失败原样抛且只重试一次', () async {
      var calls = 0;
      await expectLater(
        callWithRevive(
          isDisposed: () => false,
          reopen: () async {},
          call: () async {
            calls++;
            throw const PluginCallException('INTERNAL', '插件已卸载');
          },
        ),
        throwsA(isA<PluginCallException>()),
      );
      expect(calls, 2);
    });
  });

  group('vodFriendlyError', () {
    test('插件已卸载不直出内部文案', () {
      expect(vodFriendlyError(const PluginCallException('INTERNAL', '插件已卸载')), '源连接已断开，请重试');
    });

    test('无可播放地址归类为友好文案', () {
      expect(vodFriendlyError(Exception('没有可播放的地址')), '暂无可播放的地址');
    });

    test('原始技术报错不透传到界面', () {
      final raw = Exception('TypeError: Cannot read properties of undefined at https://example.com/a.m3u8?token=secret');
      final friendly = vodFriendlyError(raw);
      expect(friendly, '加载失败，请重试');
      expect(friendly, isNot(contains('example.com')));
      expect(friendly, isNot(contains('TypeError')));
    });

    test('按类别输出统一文案', () {
      expect(vodFriendlyError(const PluginCallException('NETWORK', 'SocketException: failed host lookup')), '网络异常，请检查网络后重试');
      expect(vodFriendlyError(const PluginCallException('TIMEOUT', 'connection timeout')), '源响应超时，请稍后重试');
      expect(vodFriendlyError(const PluginCallException('UPSTREAM_CHANGED', 'response is not valid JSON')), '内容解析失败，该源可能已失效');
      expect(vodFriendlyError(Exception('PARSING_CONTAINER_UNSUPPORTED')), '暂不支持此内容或格式，请切换线路或源重试');
      expect(vodFriendlyError(const PluginCallException('AUTH_REQUIRED', '401 unauthorized')), '该源需要登录或暂无访问权限');
      expect(vodFriendlyError(const PluginCallException('NOT_FOUND', '404')), '资源不存在或已失效，请切换其他源');
    });

    test('状态码先于解析/网络判定，404 不是网络错误', () {
      expect(vodFriendlyError(Exception('HTTP 404 <html>not valid json</html> network')), '资源不存在或已失效，请切换其他源');
      expect(vodFriendlyError(Exception('410 Gone')), '资源不存在或已失效，请切换其他源');
      expect(vodFriendlyError(Exception('403 Forbidden')), '该源需要登录或暂无访问权限');
      expect(vodFriendlyError(Exception('502 Bad Gateway')), '源服务异常，请稍后重试');
      expect(vodFriendlyError(Exception('connection refused')), '网络异常，请检查网络后重试');
    });
  });
}
