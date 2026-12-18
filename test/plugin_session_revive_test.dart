import 'package:easy_tv_live/plugin/plugin_host.dart' show PluginCallException;
import 'package:easy_tv_live/plugin/plugin_service.dart' show SessionRefCount, callWithRevive;
import 'package:easy_tv_live/vod/vod_layout.dart' show vodFriendlyError;
import 'package:flutter_test/flutter_test.dart';

void main() {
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

    test('Exception 前缀被剥掉', () {
      expect(vodFriendlyError(Exception('没有可播放的地址')), '没有可播放的地址');
    });
  });
}
