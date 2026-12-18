import 'dart:ui';

import 'package:easy_tv_live/generated/l10n.dart';
import 'package:easy_tv_live/plugin/plugin_host.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sp_util/sp_util.dart';

/// 插件传循环引用/超深结构给宿主 API、或返回循环结构时，
/// 不得 stack overflow / Unhandled promise rejection，只抛友好错误。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await SpUtil.getInstance();
    await S.load(const Locale('zh', 'CN'));
  });

  const source = '''
export const meta = {id: 'overflow-test', name: 'Overflow', version: '1.0.0'};
export default function(hg) {
  return {
    home: {
      async circularFetch() {
        const req = {url: 'https://example.com/'};
        req.self = req;
        await hg.http.fetch(req);
        return {sections: []};
      },
      async deepFetch() {
        let v = {url: 'https://example.com/'};
        for (let i = 0; i < 1000; i++) v = {next: v};
        await hg.http.fetch(v);
        return {sections: []};
      },
      async moderatelyDeep() {
        // 100 层在限深内且迭代编解码不吃 JS 栈，Windows 小栈也应放行
        let v = {url: 'https://example.com/'};
        for (let i = 0; i < 100; i++) v = {next: v};
        await hg.storage.set('deep', v);
        const back = await hg.storage.get('deep');
        let depth = 0;
        for (let cur = back; cur && cur.next; cur = cur.next) depth++;
        if (depth !== 100) throw new Error('depth mismatch: ' + depth);
        return {sections: []};
      },
      async fireAndForget() {
        const req = {url: 'https://example.com/'};
        req.self = req;
        hg.http.fetch(req);
        return {sections: []};
      },
      async circularReturn() {
        const out = {sections: []};
        out.self = out;
        return out;
      },
      async sharedRef() {
        const shared = {a: 1};
        await hg.storage.set('k', {x: shared, y: shared});
        return {sections: []};
      },
    },
  };
}
''';

  test('循环/超深传参和循环返回值只抛友好错误', () async {
    final PluginRuntime runtime;
    try {
      runtime = await PluginRuntime.load(source);
    } on PluginCallException {
      rethrow;
    } catch (e) {
      // 本机测试环境缺 QuickJS 原生引擎时跳过（真机/CI 有引擎时照常跑）
      markTestSkipped('QuickJS 引擎不可用: $e');
      return;
    }
    try {
      for (final method in ['circularFetch', 'deepFetch', 'circularReturn']) {
        await expectLater(
          runtime.call('home', method, {}),
          throwsA(isA<PluginCallException>().having((e) => e.code, 'code', 'UPSTREAM_CHANGED')),
          reason: method,
        );
      }
      // fire-and-forget 不 await 也不应未捕获，调用本身正常返回
      final ok = await runtime.call('home', 'fireAndForget', {});
      expect(ok, isA<Map>());
      // 共享引用（非环）放行
      final shared = await runtime.call('home', 'sharedRef', {});
      expect(shared, isA<Map>());
      // 限深内的深层结构放行且往返完整
      final deep = await runtime.call('home', 'moderatelyDeep', {});
      expect(deep, isA<Map>());
    } finally {
      runtime.dispose();
    }
  });
}
