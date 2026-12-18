import 'package:easy_tv_live/plugin/plugin_models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('updatedAt missing or null defaults to 0', () {
    final missing = PluginSubscription.fromJson({'url': 'u', 'name': 'n', 'addedAt': 1, 'sources': []});
    final nullValue = PluginSubscription.fromJson({'url': 'u', 'name': 'n', 'addedAt': 1, 'updatedAt': null, 'sources': []});
    final stringValue = PluginSubscription.fromJson({'url': 'u', 'name': 'n', 'addedAt': '1', 'updatedAt': '2', 'sources': []});
    expect(missing.updatedAt, 0);
    expect(nullValue.updatedAt, 0);
    expect(stringValue.updatedAt, 2);
    expect(const PluginSubscription(url: 'u', name: 'n', sources: [], addedAt: 1).updatedAt, 0);
  });
}
