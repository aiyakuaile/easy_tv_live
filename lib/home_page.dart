import 'package:material_ui/material_ui.dart';

import 'live_home_page.dart';
import 'util/m3u_util.dart';
import 'plugin/plugin_store.dart';
import 'router_keys.dart';
import 'setting/setting_page.dart';
import 'util/subscription_add_util.dart';
import 'util/system_ui_util.dart';
import 'vod/vod_home_page.dart';
import 'widget/empty_page.dart';
import 'widget/tv_back_scope.dart';

/// 设置/订阅页覆盖首页时为 true：首页不切换、不启动播放，
/// 切源只更新状态，回首页才按最新订阅重建并播放。
class HomeCoverObserver extends RouteObserver<ModalRoute<void>> {
  final ValueNotifier<bool> covered = ValueNotifier(false);
  int _coverCount = 0;

  bool _isCoverRoute(Route<dynamic>? route) {
    final name = route?.settings.name;
    return name == RouterKeys.setting;
  }

  void _update(int delta) {
    _coverCount = (_coverCount + delta).clamp(0, 99);
    covered.value = _coverCount > 0;
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didPush(route, previousRoute);
    if (_isCoverRoute(route)) _update(1);
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didPop(route, previousRoute);
    if (_isCoverRoute(route)) _update(-1);
    // pop 回第一层（首页）：记时刻，TvBackScope 守卫同一次返回键的
    // 第二次分发，避免刚回首页就误报「再按一次退出」。
    if (previousRoute?.isFirst ?? false) tvLastPopToHomeAt = DateTime.now();
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didRemove(route, previousRoute);
    if (_isCoverRoute(route)) _update(-1);
    if (previousRoute?.isFirst ?? false) tvLastPopToHomeAt = DateTime.now();
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    super.didReplace(newRoute: newRoute, oldRoute: oldRoute);
    if (_isCoverRoute(oldRoute)) _update(-1);
    if (_isCoverRoute(newRoute)) _update(1);
  }
}

final homeCoverObserver = HomeCoverObserver();

typedef _HomeDescriptor = ({bool isVod, String url, int revision, String liveLink});

/// 首页动态切换：订阅页激活哪个订阅，首页就显示哪种界面。
/// 激活直播源显示直播首页，激活影视源显示影视首页，状态持久化。
/// 设置/订阅页在前台时不切换首页（否则直播会在订阅页后台出声），
/// 回到首页才按最新状态重建；直播首页同时暂停。
class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  _HomeDescriptor? _shown;
  bool _pendingSwitch = false;
  int _liveEpoch = 0;

  /// 上次已为其恢复自动方向的影视首页标识，去重防重复调平台通道，
  /// 也避免播放页全屏锁方向期间首页重建把锁解掉。
  String? _orientationRestoredFor;

  _HomeDescriptor get _current => (
    isVod: PluginStore.isVodActive,
    url: PluginStore.activeVodUrl,
    revision: PluginStore.subscriptionsRevision,
    // 使用中的直播源也进描述符：AI/订阅页换直播源时直播首页
    // 必须重建加载新源频道，不能继续播旧源。
    liveLink: _selectedLiveLink,
  );

  String get _selectedLiveLink {
    final live = M3uUtil.liveSubscriptionsSync();
    if (live.isEmpty) return '';
    return (live.where((e) => e.selected == true).firstOrNull ?? live.first).link ?? '';
  }

  Widget _buildChild(_HomeDescriptor descriptor, {required bool covered}) {
    if (descriptor.isVod) {
      // key 带订阅刷新代次：刷新当前订阅后整页连同各源会话重建，
      // 不继续用刷新前的旧源列表/旧插件会话。
      return VodHomePage(key: ValueKey('vod-${descriptor.url}-r${descriptor.revision}'), subscriptionUrl: descriptor.url);
    }
    return LiveHomePage(key: ValueKey('live-$_liveEpoch-${descriptor.liveLink}'), active: !covered);
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: homeCoverObserver.covered,
      builder: (context, covered, _) {
        return ValueListenableBuilder<int>(
          valueListenable: PluginStore.activeNotifier,
          builder: (context, _, _) {
            final current = _current;
            // 直播/影视一条订阅都没有（首次安装/删光）：统一空首页
            // 引导添加，不进直播/影视首页白屏或报错。设置页在前台
            // 时也保持空首页：旧写法 covered 时 _shown 为空会现挂
            // 一个直播首页在后台，其视频面/失败页 autofocus 会把
            // 焦点从设置页抢走（TV 焦点框残留在旧按钮位置）。
            // covered 且从未显示过首页（空首页进设置、刚添加第一个
            // 订阅）同样不现挂直播/影视首页抢焦点，回首页再建。
            if (!SubscriptionAddUtil.hasAnySubscription || (covered && _shown == null)) {
              _shown = null;
              _pendingSwitch = false;
              return TvBackScope(
                enabled: !covered,
                child: NoSubscriptionPage(
                  onAddSubscription: () {
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        settings: const RouteSettings(name: RouterKeys.setting),
                        builder: (_) => const SettingPage(openSubscriptionManagement: true),
                      ),
                    );
                  },
                ),
              );
            }
            if (covered) {
              // 前台是设置/订阅页：保持原首页（直播暂停），切源只记待办。
              if (_shown != null && _shown != current) _pendingSwitch = true;
              _shown ??= current;
              return TvBackScope(enabled: false, child: _buildChild(_shown!, covered: true));
            }
            if (_pendingSwitch) {
              // 回首页才切换；直播切直播也要重建，加载新源频道。
              if (!current.isVod && _shown != null && !_shown!.isVod) _liveEpoch++;
              _pendingSwitch = false;
            }
            _shown = current;
            if (current.isVod) {
              // 影视首页必须跟随自动横竖屏：直播竖屏/横屏按钮、
              // 播放页退出全屏留下的方向锁在这里释放。只在
              // 切到影视/从设置页回来时恢复一次。
              final key = '${current.url}-r${current.revision}';
              if (_orientationRestoredFor != key) {
                _orientationRestoredFor = key;
                WidgetsBinding.instance.addPostFrameCallback((_) => SystemUiUtil.restoreAutoOrientation());
              }
            } else {
              _orientationRestoredFor = null;
            }
            // TV 返回：一层层 pop，最后一层双击才退出（内层如
            // 频道抽屉先关）。covered 时前台是设置/订阅路由，
            // 返回先 pop 那一层，不经这里。
            return TvBackScope(child: _buildChild(current, covered: false));
          },
        );
      },
    );
  }
}
