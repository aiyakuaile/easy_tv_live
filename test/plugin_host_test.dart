import 'dart:io';

import 'package:easy_tv_live/plugin/plugin_host.dart';
import 'package:easy_tv_live/plugin/plugin_models.dart';
import 'package:easy_tv_live/plugin/plugin_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sp_util/sp_util.dart';

/// 用本地真实影视插件验证宿主：加载、meta、能力枚举、分类/搜索/详情/播放解析。
/// 网络不可达时允许在网络步骤失败，但加载与能力枚举必须成功。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await SpUtil.getInstance();
  });

  test('真实插件加载与能力枚举', () async {
    final file = File(Platform.environment['VOD_PLUGIN_FILE'] ?? '/tmp/vod-plugin-test.js');
    if (!file.existsSync()) {
      markTestSkipped('本地没有真实插件文件');
      return;
    }
    final source = file.readAsStringSync();
    final meta = PluginRuntime.readMeta(source);
    // ignore: avoid_print
    print('meta: id=${meta.id} name=${meta.name} version=${meta.version} mature=${meta.mature}');
    expect(meta.id, isNotEmpty);

    final session = await VodSourceSession.open(PluginSourceInfo(id: meta.id, name: meta.name, url: 'local', localPath: file.path));
    try {
      // ignore: avoid_print
      print('capabilities: ${session.runtime.capabilities}');
      expect(session.hasCatalog, isTrue);
      expect(session.hasSearch, isTrue);
      expect(session.hasMedia, isTrue);

      // 以下依赖上游网络，失败只记录不判死
      try {
        final categories = await session.categories();
        // ignore: avoid_print
        print('categories: ${categories.map((e) => e.label).toList()}');
        if (categories.isNotEmpty) {
          final page = await session.catalogList(categories.first.id);
          // ignore: avoid_print
          print('catalog items: ${page.items.length} first=${page.items.firstOrNull?.title}');
          if (page.items.isNotEmpty) {
            final detail = await session.detail(page.items.first.id);
            // ignore: avoid_print
            print(
              'detail: ${detail.title} playlists=${detail.playlists.length} '
              'episodes=${detail.playlists.firstOrNull?.episodes.length}',
            );
            final episode = detail.playlists.firstOrNull?.episodes.firstOrNull;
            if (episode != null) {
              final playback = await session.resolvePlayback(
                mediaId: detail.id,
                episodeId: episode.id,
                playlistId: detail.playlists.first.id,
              );
              // ignore: avoid_print
              print(
                'playback streams: ${playback.streams.length} '
                'format=${playback.firstStream?.format} hasUrl=${playback.firstStream?.url.isNotEmpty}',
              );
            }
          }
        }
      } catch (e) {
        // ignore: avoid_print
        print('网络步骤未跑通（上游不可达或结构变化）: $e');
      }
    } finally {
      session.dispose();
    }
  }, timeout: const Timeout(Duration(minutes: 3)));
}
