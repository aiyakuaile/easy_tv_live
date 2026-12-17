import 'package:material_ui/material_ui.dart';

import 'live_home_page.dart';
import 'plugin/plugin_store.dart';
import 'vod/vod_home_page.dart';

/// 首页动态切换：订阅页激活哪个订阅，首页就显示哪种界面。
/// 激活直播源显示直播首页，激活影视源显示影视首页，状态持久化。
class HomePage extends StatelessWidget {
  const HomePage({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: PluginStore.activeNotifier,
      builder: (context, _, _) {
        if (PluginStore.isVodActive) {
          return VodHomePage(key: ValueKey('vod-${PluginStore.activeVodUrl}'), subscriptionUrl: PluginStore.activeVodUrl);
        }
        return const LiveHomePage();
      },
    );
  }
}
