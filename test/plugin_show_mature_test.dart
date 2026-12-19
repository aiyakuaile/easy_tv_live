import 'package:easy_tv_live/plugin/plugin_models.dart';
import 'package:easy_tv_live/plugin/plugin_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sp_util/sp_util.dart';

PluginSubscription sub(String url, List<PluginSourceInfo> sources) =>
    PluginSubscription(url: url, name: url, addedAt: 0, sources: sources);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SpUtil.getInstance();
    await SpUtil.clear();
  });

  test('每订阅成人开关独立且默认关闭', () async {
    expect(PluginStore.showMatureFor('a'), isFalse);
    await PluginStore.setShowMatureFor('a', true);
    expect(PluginStore.showMatureFor('a'), isTrue);
    expect(PluginStore.showMatureFor('b'), isFalse);
  });

  test('hasMatureContent 判定已确认成人与未确认', () {
    expect(
      PluginStore.hasMatureContent(sub('a', [const PluginSourceInfo(id: '1', name: 'x', url: 'u', matureKnown: true)])),
      isFalse,
    );
    expect(
      PluginStore.hasMatureContent(
        sub('a', [const PluginSourceInfo(id: '1', name: 'x', url: 'u', mature: true, matureKnown: true)]),
      ),
      isTrue,
    );
    expect(
      PluginStore.hasMatureContent(sub('a', [const PluginSourceInfo(id: '1', name: 'x', url: 'u')])),
      isTrue,
    );
  });

  test('allSources 按订阅开关过滤', () async {
    await PluginStore.saveSubscriptions([
      sub('a', [const PluginSourceInfo(id: '1', name: 'adult', url: 'u', mature: true, matureKnown: true)]),
      sub('b', [const PluginSourceInfo(id: '2', name: 'adult2', url: 'u', mature: true, matureKnown: true)]),
    ]);
    expect(PluginStore.allSources(subscriptionUrl: 'a'), isEmpty);
    await PluginStore.setShowMatureFor('a', true);
    expect(PluginStore.allSources(subscriptionUrl: 'a').length, 1);
    expect(PluginStore.allSources(subscriptionUrl: 'b'), isEmpty);
  });
}
