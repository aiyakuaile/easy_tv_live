import 'package:easy_tv_live/plugin/plugin_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('影视订阅内容形态校验', () {
    test('插件列表 JSON 通过', () {
      expect(PluginStore.isValidPluginContent('{"name":"x","plugins":[{"id":"a","url":"a.js"}]}'), isTrue);
    });

    test('插件 JS 通过', () {
      expect(PluginStore.isValidPluginContent('export const meta = {id:"a"};\nexport default function(hg){}'), isTrue);
      expect(PluginStore.isValidPluginContent('// license\nexport default function(hg){}'), isTrue);
    });

    test('代理 HTML 错误页与纯文本报错不通过', () {
      expect(PluginStore.isValidPluginContent('<!DOCTYPE html><html><body>error</body></html>'), isFalse);
      expect(PluginStore.isValidPluginContent('<html>502 Bad Gateway</html>'), isFalse);
      expect(PluginStore.isValidPluginContent('404: Not Found'), isFalse);
    });

    test('非插件 JSON、空内容与超限不通过', () {
      expect(PluginStore.isValidPluginContent('{"latest_version":"3.0.0"}'), isFalse);
      expect(PluginStore.isValidPluginContent(''), isFalse);
      expect(PluginStore.isValidPluginContent(null), isFalse);
      expect(PluginStore.isValidPluginContent('export const meta = {};${'x' * (4 * 1024 * 1024)}'), isFalse);
    });
  });
}
