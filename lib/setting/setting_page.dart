import 'package:dpad/dpad.dart';
import 'package:easy_tv_live/router_keys.dart';
import 'package:easy_tv_live/util/app_theme.dart';
import 'package:easy_tv_live/util/app_version.dart';
import 'package:easy_tv_live/setting/reward_page.dart';
import 'package:easy_tv_live/setting/setting_font_page.dart';
import 'package:easy_tv_live/setting/subscribe_page.dart';
import 'package:easy_tv_live/util/env_util.dart';
import 'package:easy_tv_live/util/github_proxy.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:easy_tv_live/plugin/plugin_store.dart';
import 'package:easy_tv_live/tv/tv_appreciate_page.dart';
import 'package:easy_tv_live/util/check_version_util.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../generated/l10n.dart';
import '../widget/adaptive_sub_page.dart';
import '../provider/theme_provider.dart';

/// 通用设置页（全端唯一设置页）：按功能分组，一份分组定义三端共用。
///
/// 布局按形态自适应，不丢任何行：
/// - 手机竖屏：沉浸式可伸缩头部（logo 打底 + 主题色渐变）+ 分组卡片
///   单列，纯触摸；主页入口在头部右上角 GitHub 图标，赞赏与订阅管理
///   在首组「关于应用」；
/// - 横屏（不论宽度）/ 安卓 TV / 桌面宽窗口：始终双栏，左栏返回 + logo
///   （右侧 GitHub 主页图标）固定，赞赏/订阅管理/字体与分组导航同在一个
///   滚动列表；右栏显示选中组，选中赞赏/订阅管理/字体时右栏内嵌对应页
///   （不 push 新页，返回或再选分组切回），导航聚焦即预览切换；TV 遥控左右在
///   两栏间移动，桌面鼠标悬停高亮 + 点按、键盘方向键走同一套焦点。
///   双栏整体限宽居中，大屏两侧留白，不整屏铺满；
/// - 桌面窄窗口：单列卡片，行可键盘聚焦、鼠标悬停高亮。
///
/// 原 TV 旧设置页（扫码赞赏/订阅资源/字体/实验设置/远程配置）已并入：
/// 订阅只有一个入口「订阅管理」，扫一扫紧挨返回按钮（仅手机），实验
/// 设置各项本就与各组重复，不再单设。播放与网络合并为一组。
///
/// 统一规范：图标全部 Material `*_outlined` 一套，放在同尺寸圆角底衬里；
/// 行尾统一 chevron / 开关 / 当前值 + chevron。
class SettingPage extends StatefulWidget {
  const SettingPage({super.key});

  @override
  State<SettingPage> createState() => _SettingPageState();
}

class _SettingPageState extends State<SettingPage> {
  /// 双栏内容总宽上限：大屏 / TV / 桌面宽窗口居中显示，两侧留白，
  /// 避免导航与设置行被拉得过宽、视线移动距离过长。
  static const double _twoPaneMaxWidth = 1180;

  VersionEntity? _latestVersionEntity = CheckVersionUtil.latestVersionEntity;

  /// 双栏形态当前选中的分组下标（成人内容永远是最后一组）。
  int _selectedGroupIndex = 0;

  /// 双栏右栏当前内嵌的左栏入口页（赞赏/订阅管理/字体）；
  /// null 表示右栏显示选中分组。选中入口不 push 新页，右栏直接切换，
  /// 返回或再选分组切回分组内容。
  _SidePage? _sidePage;

  /// 左栏分组导航自己的滚动控制器：只有导航列表滚动，
  /// 返回 + 头部在滚动区之外固定，不随导航滚动。
  final ScrollController _sideNavScrollController = ScrollController();

  @override
  void dispose() {
    _sideNavScrollController.dispose();
    super.dispose();
  }

  void _selectGroup(int index) {
    if (_selectedGroupIndex == index && _sidePage == null) return;
    setState(() {
      _selectedGroupIndex = index;
      _sidePage = null;
    });
  }

  void _selectSidePage(_SidePage page) {
    if (_sidePage == page) return;
    setState(() => _sidePage = page);
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.watch<ThemeProvider>();
    final size = MediaQuery.sizeOf(context);
    // 双栏条件：安卓 TV、任意横屏、或桌面/平板宽窗口；只有竖屏窄窗口单列。
    final twoPane = EnvUtil.isTV() || size.width > size.height || size.width >= 840;
    // 扫一扫是手机端操作，放页面右上角；订阅管理各端都有。
    final showMobileEntries = EnvUtil.isMobile && !EnvUtil.isTV();
    // 桌面单列也要能键盘聚焦 + 鼠标悬停，不只双栏才有焦点语言。
    final focusable = twoPane || !EnvUtil.isMobile;
    // 双栏时赞赏/订阅管理/字体在左栏滚动列表、主页抽到 logo 右侧 GitHub
    // 图标，分组里不再重复（「关于应用」组随之只在单列出现）。
    final groups = _buildGroups(context, theme, remoteFocus: focusable, twoPane: twoPane);

    if (!twoPane) {
      return Scaffold(
        backgroundColor: Colors.black,
        body: CustomScrollView(
          // 每次进入都从顶部起始，不恢复上次滚动位置。
          primary: false,
          slivers: [
            _buildImmersiveHeader(context, showScan: showMobileEntries),
            SliverToBoxAdapter(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: Transform.translate(
                    // 分组区圆角上浮压住头部底边，沉浸式衔接。
                    offset: const Offset(0, -20),
                    child: Container(
                      decoration: const BoxDecoration(
                        color: Colors.black,
                        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
                      ),
                      padding: const EdgeInsets.fromLTRB(16, 14, 16, 56),
                      child: Column(
                        children: [for (final group in groups) _SettingGroup(group: group, remoteFocus: focusable)],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    }

    return PopScope(
      // 右栏内嵌入口页时，返回先切回分组内容，再按返回才退出设置。
      canPop: _sidePage == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _sidePage != null) setState(() => _sidePage = null);
      },
      child: Scaffold(
        // 与右栏同底色：限宽居中后大屏两侧留白与内容区无色差断层。
        backgroundColor: Colors.black,
        body: SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final contentWidth = constraints.maxWidth < _twoPaneMaxWidth ? constraints.maxWidth : _twoPaneMaxWidth;
              return Center(
                child: SizedBox(
                  width: contentWidth,
                  height: constraints.maxHeight,
                  child: _buildTwoPane(groups, Size(contentWidth, constraints.maxHeight), showScan: showMobileEntries),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  /// 扫一扫（仅手机，设置页右上角入口）：扫码结果为局域网推送地址时
  /// 外部打开，其余作为订阅地址进入订阅管理页。
  Future<void> _openScan(BuildContext context) async {
    final navigator = Navigator.of(context);
    final res = await navigator.pushNamed(RouterKeys.settingQrScan);
    if (!context.mounted || res == null || res == '') return;
    final uri = Uri.parse(res.toString());
    if (uri.host.contains('9928')) {
      launchUrl(uri, mode: LaunchMode.externalApplication);
      return;
    }
    await navigator.push(
      MaterialPageRoute(
        builder: (ctx) => AdaptiveSubPage(child: SubScribePage(remoteIp: uri.host, isTV: false)),
      ),
    );
  }

  /// 赞赏入口（单列 push）：TV 打开扫码赞赏页，其余打开赞赏榜。
  /// 双栏左栏选中时右栏内嵌，不走这里。
  void _openDonate(BuildContext context) {
    if (EnvUtil.isTV()) {
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => AdaptiveSubPage(
            child: Scaffold(
              appBar: AppBar(title: Text(S.current.setScanToDonate)),
              body: const TvAppreciatePage(),
            ),
          ),
        ),
      );
    } else {
      Navigator.pushNamed(context, RouterKeys.settingReward);
    }
  }

  /// 订阅管理入口（单列 push）。双栏左栏选中时右栏内嵌，不走这里。
  void _openSubscriptionManagement(BuildContext context) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => AdaptiveSubPage(child: SubScribePage(isTV: EnvUtil.isTV())),
      ),
    );
  }

  /// 字体入口（单列 push）。双栏左栏选中时右栏内嵌，不走这里。
  void _openFont(BuildContext context) {
    Navigator.pushNamed(context, RouterKeys.settingFont);
  }

  /// 全部分组定义（顺序即展示顺序，竖屏与横屏完全一致）：
  /// 成人内容单独成组放最后。行不设 autofocus——双栏初始焦点落左栏
  /// 第一个分组导航，右栏行不能抢焦点。
  List<_SettingGroupDef> _buildGroups(BuildContext context, ThemeProvider theme, {required bool remoteFocus, required bool twoPane}) {
    return [
      // 双栏时赞赏/订阅管理在左栏滚动列表、主页在 logo 右侧 GitHub
      // 图标，本组只在单列（竖屏/桌面窄窗口）出现，入口不丢。
      if (!twoPane)
        _SettingGroupDef(
          title: S.current.setAboutApp,
          icon: Icons.info_outlined,
          rows: [
            _SettingRow(
              icon: Icons.card_giftcard_outlined,
              title: EnvUtil.isTV() ? S.current.setScanToDonate : S.current.setDonateList,
              onTap: () => _openDonate(context),
            ),
            _SettingRow(
              icon: Icons.subscriptions_outlined,
              title: S.current.setSubscriptionManagement,
              onTap: () => _openSubscriptionManagement(context),
            ),
          ],
        ),
      _SettingGroupDef(
        title: S.current.setAppearance,
        icon: Icons.palette_outlined,
        footer: _ThemeColorPicker(
          remoteFocus: remoteFocus,
          selectedId: theme.themeColorId,
          onSelect: (id) => context.read<ThemeProvider>().setThemeColor(id),
        ),
        rows: [
          // 双栏时字体在左栏滚动列表，外观组不再重复；单列保留此行。
          if (!twoPane) _SettingRow(icon: Icons.font_download_outlined, title: S.current.setFont, onTap: () => _openFont(context)),
          _SettingRow(
            icon: Icons.wallpaper_outlined,
            title: S.current.setBackground,
            subtitle: S.current.setBackgroundSubtitle,
            trailing: _SettingSwitch(value: theme.isBingBg),
            onTap: () {
              context.read<ThemeProvider>().setBingBg(!theme.isBingBg);
            },
          ),
        ],
      ),
      // 播放（超时切线）并入网络组，一组看完播放与网络相关项。
      _SettingGroupDef(
        title: S.current.setPlaybackNetwork,
        icon: Icons.connected_tv_outlined,
        rows: [
          _SettingRow(
            icon: Icons.timer_outlined,
            title: S.current.setTimeoutSwitchLine,
            subtitle: S.current.setTimeoutSwitchLineSubtitle,
            trailing: _ValueTrailing(label: '${theme.timeoutSwitchLine}s'),
            onTap: () => _showOptionDialog(
              context,
              title: S.current.setTimeoutSwitchLine,
              currentValue: theme.timeoutSwitchLine,
              options: const [
                (value: 5, label: '5s'),
                (value: 10, label: '10s'),
                (value: 15, label: '15s'),
                (value: 20, label: '20s'),
                (value: 30, label: '30s'),
                (value: 60, label: '60s'),
              ],
              onChanged: (value) => context.read<ThemeProvider>().setTimeoutSwitchLine(value),
            ),
          ),
          _SettingRow(
            icon: Icons.settings_remote_outlined,
            title: S.current.setRemoteConfig,
            onTap: () {
              Navigator.pushNamed(context, RouterKeys.settingRemote);
            },
          ),
          _SettingRow(
            icon: Icons.hub_outlined,
            title: S.current.setDataProxy,
            subtitle: S.current.setDataProxySubtitle,
            trailing: _ValueTrailing(
              label: switch (theme.dataProxyMode) {
                DataProxyMode.auto => S.current.setAuto,
                DataProxyMode.direct => S.current.setDirect,
                DataProxyMode.manual => theme.dataProxyManualRoute.label,
              },
            ),
            onTap: () => _showProxyDialog(context),
          ),
        ],
      ),
      _SettingGroupDef(
        title: S.current.setUpdate,
        icon: Icons.update_outlined,
        rows: [
          _SettingRow(
            icon: Icons.update_outlined,
            title: S.current.checkUpdate,
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (AppVersion.fullDisplay.isNotEmpty) ...[
                  Text(AppVersion.fullDisplay, style: const TextStyle(fontSize: 13, color: Colors.white54)),
                  const SizedBox(width: 8),
                ],
                if (_latestVersionEntity != null) ...[
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(color: AppTheme.bright, borderRadius: BorderRadius.circular(30)),
                    child: Text(
                      S.current.newVersion(_latestVersionEntity!.latestVersion!),
                      style: const TextStyle(fontSize: 12, color: Colors.white),
                    ),
                  ),
                  const SizedBox(width: 8),
                ],
                const _Chevron(),
              ],
            ),
            onTap: () async {
              await CheckVersionUtil.checkVersion(context);
              setState(() {
                _latestVersionEntity = CheckVersionUtil.latestVersionEntity;
              });
            },
          ),
          _SettingRow(
            icon: Icons.download_for_offline_outlined,
            title: S.current.setAutoUpdate,
            subtitle: S.current.setAutoUpdateSubtitle,
            trailing: _SettingSwitch(value: theme.useAutoUpdate),
            onTap: () {
              context.read<ThemeProvider>().setAutoUpdate(!theme.useAutoUpdate);
            },
          ),
          _SettingRow(
            icon: Icons.notifications_off_outlined,
            title: S.current.setUpdateDoNotDisturb,
            subtitle: S.current.setUpdateDoNotDisturbSubtitle,
            trailing: _SettingSwitch(value: theme.useLightVersionCheck),
            onTap: () {
              context.read<ThemeProvider>().setLightVersionCheck(!theme.useLightVersionCheck);
            },
          ),
        ],
      ),
      // 成人内容单独成组，放最后。
      _SettingGroupDef(
        title: S.current.setAdultContent,
        icon: Icons.no_adult_content_outlined,
        rows: [
          _SettingRow(
            icon: Icons.no_adult_content_outlined,
            title: S.current.setShowAdultSources,
            subtitle: S.current.setShowAdultSourcesSubtitle,
            trailing: _SettingSwitch(value: PluginStore.showMature),
            onTap: () async {
              await PluginStore.setShowMature(!PluginStore.showMature);
              PluginStore.activeNotifier.value++;
              setState(() {});
            },
          ),
        ],
      ),
    ];
  }

  /// 横屏 / 安卓 TV 双栏：左分组导航、右选中组内容。
  ///
  /// 两栏各是一个遥控区域：左栏右移进右栏首行，右栏左移回左栏当前
  /// 选中导航（entry），不会因行位置对齐别的导航而误切分组；左栏内
  /// 上下移动聚焦即切换右栏预览。
  Widget _buildTwoPane(List<_SettingGroupDef> groups, Size size, {required bool showScan}) {
    // size 是限宽后的内容尺寸（不是整屏尺寸）：左栏定宽分档，右栏吃
    // 剩余宽度；小横屏高度/宽度都紧凑，左栏头部与导航行收紧且可滚动。
    final compact = size.height < 500 || size.width < 700;
    final leftWidth = switch (size.width) {
      >= 1024 => 288.0,
      >= 800 => 256.0,
      >= 640 => 224.0,
      _ => (size.width * 0.38).clamp(164.0, 224.0),
    };
    final navPadding = size.width < 640 ? 12.0 : 20.0;
    final contentPadding = size.width >= 1024
        ? 40.0
        : size.width < 640
        ? 20.0
        : 32.0;
    final selectedIndex = _selectedGroupIndex.clamp(0, groups.length - 1);
    final selectedGroup = groups[selectedIndex];

    // 分组划分与竖屏完全一致（同一份 groups）；横屏只是左栏选组、
    // 右栏平铺该组行，不再大标题 + 卡片多层嵌套。
    return Stack(
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: leftWidth,
              child: Container(
                decoration: const BoxDecoration(
                  color: Color(0xFF11151B),
                  border: Border(right: BorderSide(color: Color(0x14FFFFFF))),
                ),
                child: _buildSideNavigation(
                  groups,
                  selectedIndex: selectedIndex,
                  compact: compact,
                  navPadding: navPadding,
                  showScan: showScan,
                ),
              ),
            ),
            Expanded(
              child: DpadRegion(
                debugLabel: 'setting-content',
                enter: DpadEnterBehavior.entry,
                leftEdge: DpadEdgeBehavior.leave,
                rightEdge: DpadEdgeBehavior.stop,
                verticalEdge: DpadEdgeBehavior.stop,
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 200),
                  switchInCurve: Curves.easeOutCubic,
                  switchOutCurve: Curves.easeInCubic,
                  layoutBuilder: (currentChild, previousChildren) =>
                      Stack(fit: StackFit.expand, children: [...previousChildren, ?currentChild]),
                  transitionBuilder: (child, animation) {
                    final content = FadeTransition(
                      opacity: animation,
                      child: SlideTransition(
                        position: Tween<Offset>(begin: const Offset(0.02, 0), end: Offset.zero).animate(animation),
                        child: child,
                      ),
                    );
                    // 退场中的旧内容不占焦点、不响应点按，避免遥控落到已切换走的行上。
                    return child.key == _rightPaneKey(selectedIndex) ? content : ExcludeFocus(child: IgnorePointer(child: content));
                  },
                  child: _sidePage == null
                      ? ListView(
                          key: _rightPaneKey(selectedIndex),
                          primary: false,
                          padding: EdgeInsets.fromLTRB(contentPadding, compact ? 20 : 36, contentPadding, 36),
                          children: [_SettingGroup(group: selectedGroup, remoteFocus: true, flat: true)],
                        )
                      : KeyedSubtree(key: _rightPaneKey(selectedIndex), child: _buildSidePage(_sidePage!)),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  ValueKey<String> _rightPaneKey(int selectedIndex) => _sidePage == null ? ValueKey('group-$selectedIndex') : ValueKey('side-${_sidePage!.name}');

  /// 右栏内嵌的左栏入口页：不 push 新页，直接占右栏内容区；
  /// 各页 embedded 模式不显示返回键，标题栏作内容区头。
  Widget _buildSidePage(_SidePage page) {
    return switch (page) {
      _SidePage.donate => EnvUtil.isTV() ? const TvAppreciatePage() : const RewardPage(embedded: true),
      _SidePage.subscription => SubScribePage(isTV: EnvUtil.isTV(), embedded: true),
      _SidePage.font => const SettingFontPage(embedded: true),
    };
  }

  /// 双栏左栏导航：等价于 Material 3 的 extended NavigationRail
  /// （固定 leading + 可滚动 destinations），但保留自定义实现——
  /// 官方 NavigationRail 的 destination 只有点选回调、没有聚焦回调，
  /// 无法做「遥控聚焦即预览右栏」，也接不进 dpad 的区域入口/边缘
  /// 行为；NavigationDrawer 的 children 整体在一个 ListView 里，
  /// 头部会随滚动。结构按分栏规范：返回 + 头部固定在滚动区之外，
  /// 只有分组导航列表滚动，初始焦点落首组也不会把左栏滚离起始点。
  Widget _buildSideNavigation(
    List<_SettingGroupDef> groups, {
    required int selectedIndex,
    required bool compact,
    required double navPadding,
    required bool showScan,
  }) {
    return DpadRegion(
      debugLabel: 'setting-nav',
      enter: DpadEnterBehavior.entry,
      leftEdge: DpadEdgeBehavior.stop,
      rightEdge: DpadEdgeBehavior.leave,
      verticalEdge: DpadEdgeBehavior.stop,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 固定区：返回 + logo 头部，不在任何滚动容器内。
          Padding(
            key: const ValueKey('setting-side-fixed-header'),
            padding: EdgeInsets.fromLTRB(navPadding, compact ? 16 : 28, navPadding, compact ? 14 : 28),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(child: _buildBackButton(compact)),
                    if (showScan) ...[const SizedBox(width: 8), _buildScanButton(compact)],
                  ],
                ),
                SizedBox(height: compact ? 12 : 24),
                _buildSideHeader(compact),
              ],
            ),
          ),
          // 滚动区：赞赏/订阅管理/字体与分组导航同在一个列表一起滚动，
          // 只有返回 + 头部固定。选中入口右栏内嵌对应页，不 push 新页；
          // 聚焦入口不预览（订阅页会起服务/读剪贴板），确认才切换，
          // 再聚焦/确认任一分组即切回分组内容。
          Expanded(
            child: ListView(
              key: const ValueKey('setting-side-nav-scroll'),
              controller: _sideNavScrollController,
              primary: false,
              padding: EdgeInsets.fromLTRB(navPadding, 0, navPadding, 24),
              children: [
                _SideActionItem(
                  icon: Icons.card_giftcard_outlined,
                  title: EnvUtil.isTV() ? S.current.setScanToDonate : S.current.setDonateList,
                  compact: compact,
                  selected: _sidePage == _SidePage.donate,
                  onSelect: () => _selectSidePage(_SidePage.donate),
                ),
                const SizedBox(height: 6),
                _SideActionItem(
                  icon: Icons.subscriptions_outlined,
                  title: S.current.setSubscriptionManagement,
                  compact: compact,
                  selected: _sidePage == _SidePage.subscription,
                  onSelect: () => _selectSidePage(_SidePage.subscription),
                ),
                const SizedBox(height: 6),
                _SideActionItem(
                  icon: Icons.font_download_outlined,
                  title: S.current.setFont,
                  compact: compact,
                  selected: _sidePage == _SidePage.font,
                  onSelect: () => _selectSidePage(_SidePage.font),
                ),
                SizedBox(height: compact ? 12 : 16),
                for (var i = 0; i < groups.length; i++) ...[
                  if (i > 0) const SizedBox(height: 6),
                  _GroupNavItem(
                    title: groups[i].title,
                    icon: groups[i].icon,
                    selected: _sidePage == null && i == selectedIndex,
                    // 初始焦点落第一个分组导航，不落返回按钮。
                    autofocus: i == 0,
                    compact: compact,
                    onFocus: () => _selectGroup(i),
                    onSelect: () => _selectGroup(i),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 双栏左栏返回按钮：整行可遥控聚焦，确认 / 点按返回上一页。
  Widget _buildBackButton(bool compact) {
    Widget content(bool focused, bool pressed) {
      return AnimatedScale(
        scale: pressed ? 0.98 : (focused ? 1.02 : 1.0),
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOutCubic,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          constraints: BoxConstraints(minHeight: compact ? 44 : 48),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: focused ? AppTheme.accent.withValues(alpha: 0.16) : Colors.transparent,
            borderRadius: BorderRadius.circular(13),
            border: Border.all(color: focused ? AppTheme.accent : Colors.transparent, width: 2),
          ),
          child: Row(
            children: [
              Icon(Icons.arrow_back, size: 22, color: focused ? AppTheme.accent : Colors.white70),
              const SizedBox(width: 10),
              Text(
                S.current.setBack,
                style: TextStyle(
                  fontSize: 16,
                  color: focused ? Colors.white : Colors.white70,
                  fontWeight: focused ? FontWeight.w600 : FontWeight.normal,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return DpadFocusable(
      semanticLabel: S.current.setBack,
      onSelect: () {
        if (_sidePage != null) {
          setState(() => _sidePage = null);
        } else {
          Navigator.of(context).maybePop();
        }
      },
      builder: (context, state, child) => content(state.focused, state.pressed),
      child: content(false, false),
    );
  }

  /// 左栏扫一扫：紧挨返回按钮右侧（仅手机），可遥控聚焦。
  Widget _buildScanButton(bool compact) {
    Widget content(bool focused, bool pressed) {
      return AnimatedScale(
        scale: pressed ? 0.94 : (focused ? 1.05 : 1.0),
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOutCubic,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          width: compact ? 44 : 48,
          height: compact ? 44 : 48,
          decoration: BoxDecoration(
            color: focused ? AppTheme.accent.withValues(alpha: 0.16) : Colors.white.withValues(alpha: 0.05),
            borderRadius: BorderRadius.circular(13),
            border: Border.all(color: focused ? AppTheme.accent : Colors.transparent, width: 2),
          ),
          child: Center(child: _ScanIcon(size: 23, color: focused ? AppTheme.accent : Colors.white)),
        ),
      );
    }

    return Tooltip(
      message: S.current.setScan,
      child: DpadFocusable(
        semanticLabel: S.current.setScan,
        onSelect: () => _openScan(context),
        builder: (context, state, child) => content(state.focused, state.pressed),
        child: content(false, false),
      ),
    );
  }

  /// 双栏左栏头部：logo + 右侧 GitHub 主页图标 + 应用名 / 版本。
  Widget _buildSideHeader(bool compact) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Row(
        children: [
          Image.asset('assets/images/logo.png', width: compact ? 40 : 52),
          const SizedBox(width: 6),
          _buildGithubButton(compact),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  S.current.appName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: compact ? 17 : 20, fontWeight: FontWeight.bold, color: Colors.white),
                ),
                const SizedBox(height: 3),
                Text(
                  AppVersion.display,
                  style: TextStyle(fontSize: 12, color: AppTheme.accent, fontWeight: FontWeight.bold),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 左栏 logo 右侧的 GitHub 主页图标：可遥控聚焦，确认打开项目主页。
  Widget _buildGithubButton(bool compact) {
    Widget content(bool focused, bool pressed) {
      return AnimatedScale(
        scale: pressed ? 0.94 : (focused ? 1.05 : 1.0),
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOutCubic,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          width: compact ? 40 : 44,
          height: compact ? 40 : 44,
          decoration: BoxDecoration(
            color: focused ? AppTheme.accent.withValues(alpha: 0.16) : Colors.white.withValues(alpha: 0.05),
            borderRadius: BorderRadius.circular(13),
            border: Border.all(color: focused ? AppTheme.accent : Colors.transparent, width: 2),
          ),
          child: Center(child: _GithubIcon(size: 22, color: focused ? AppTheme.accent : Colors.white)),
        ),
      );
    }

    return Tooltip(
      message: S.current.homePage,
      child: DpadFocusable(
        semanticLabel: S.current.homePage,
        onSelect: () => CheckVersionUtil.launchBrowserUrl(CheckVersionUtil.homeLink),
        builder: (context, state, child) => content(state.focused, state.pressed),
        child: content(false, false),
      ),
    );
  }

  /// 竖屏沉浸式头部：猫头鹰 logo 打底 + 主题色渐变氛围，
  /// 滚动时伸缩收起，收起后只剩标题栏（返回 / 设置 / 扫一扫 / GitHub）。
  /// 应用名与真实版本号压在头部左下，随收起淡出；「设置」标题反之淡入。
  Widget _buildImmersiveHeader(BuildContext context, {required bool showScan}) {
    const expandedHeight = 252.0;
    final topPadding = MediaQuery.paddingOf(context).top;
    return SliverAppBar(
      pinned: true,
      expandedHeight: expandedHeight,
      collapsedHeight: kToolbarHeight,
      backgroundColor: Colors.black,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      automaticallyImplyLeading: false,
      leading: _headerIconButton(
        tooltip: S.current.setBack,
        onPressed: () => Navigator.of(context).maybePop(),
        child: const Icon(Icons.arrow_back, color: Colors.white, size: 22),
      ),
      actions: [
        if (showScan)
          _headerIconButton(
            tooltip: S.current.setScan,
            onPressed: () => _openScan(context),
            child: const _ScanIcon(size: 22, color: Colors.white),
          ),
        _headerIconButton(
          tooltip: S.current.homePage,
          onPressed: () => CheckVersionUtil.launchBrowserUrl(CheckVersionUtil.homeLink),
          child: const _GithubIcon(size: 22, color: Colors.white),
        ),
        const SizedBox(width: 4),
      ],
      flexibleSpace: LayoutBuilder(
        builder: (context, constraints) {
          final minHeight = kToolbarHeight + topPadding;
          final maxHeight = expandedHeight + topPadding;
          // 0 = 完全展开，1 = 完全收起。
          final t = ((maxHeight - constraints.maxHeight) / (maxHeight - minHeight)).clamp(0.0, 1.0);
          final expandOpacity = (1 - t * 1.6).clamp(0.0, 1.0);
          final titleOpacity = ((t - 0.55) / 0.45).clamp(0.0, 1.0);
          return ClipRect(
            child: Stack(
              fit: StackFit.expand,
              children: [
                // 主题色渐变氛围：深档压底、强调色光晕，底边融入页面黑底。
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [AppTheme.deep.withValues(alpha: 0.85), Colors.black],
                      stops: const [0, 0.75],
                    ),
                  ),
                ),
                Positioned(
                  top: -70,
                  right: -40,
                  child: Container(
                    width: 260,
                    height: 260,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: RadialGradient(colors: [AppTheme.accent.withValues(alpha: 0.45), Colors.transparent]),
                    ),
                  ),
                ),
                // 猫头鹰 logo 打底：右侧大图，左/下渐隐融入渐变。
                // 整体半透明 + 主题深档染色：logo 本色（红）与蓝/绿等
                // 主题色并置时割裂感重，压暗融入主题渐变后各色都自然。
                Positioned(
                  right: -18,
                  bottom: 6,
                  child: Opacity(
                    opacity: expandOpacity * 0.62,
                    child: Transform.translate(
                      offset: Offset(0, t * 36),
                      child: ShaderMask(
                        shaderCallback: (rect) => const LinearGradient(
                          begin: Alignment.centerLeft,
                          end: Alignment.centerRight,
                          colors: [Colors.transparent, Colors.white],
                          stops: [0, 0.38],
                        ).createShader(rect),
                        blendMode: BlendMode.dstIn,
                        child: Image.asset(
                          'assets/images/logo.png',
                          width: 208,
                          height: 208,
                          fit: BoxFit.cover,
                          color: AppTheme.deep.withValues(alpha: 0.32),
                          colorBlendMode: BlendMode.srcATop,
                        ),
                      ),
                    ),
                  ),
                ),
                // 底边渐隐到黑，与上浮的分组区衔接。
                const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Colors.transparent, Colors.black],
                      stops: [0.55, 1],
                    ),
                  ),
                ),
                // 应用名 + 真实版本号：压头部左下，收起时淡出上移。
                Positioned(
                  left: 20,
                  right: 120,
                  bottom: 34,
                  child: Opacity(
                    opacity: expandOpacity,
                    child: Transform.translate(
                      offset: Offset(0, t * 18),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text.rich(
                            TextSpan(
                              children: [
                                TextSpan(text: '${S.current.appName} '),
                                if (Localizations.localeOf(context).languageCode == 'zh')
                                  TextSpan(
                                    text: 'EasyTV',
                                    style: TextStyle(color: AppTheme.accent),
                                  ),
                              ],
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w800, color: Colors.white, height: 1.1),
                          ),
                          if (AppVersion.display.isNotEmpty) ...[
                            const SizedBox(height: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(color: AppTheme.accent.withValues(alpha: 0.55)),
                              ),
                              child: Text(
                                AppVersion.display,
                                style: const TextStyle(fontSize: 12, color: Colors.white, fontWeight: FontWeight.w600),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
                // 收起后的标题栏标题：全宽居中，不受左右图标数量影响
                // （左返回 1 个、右扫一扫+GitHub 2 个，按图标预留边距会偏左）。
                Positioned(
                  top: topPadding,
                  left: 0,
                  right: 0,
                  height: kToolbarHeight,
                  child: IgnorePointer(
                    child: Opacity(
                      opacity: titleOpacity,
                      child: Center(
                        child: Text(
                          S.current.settings,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: Colors.white),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  /// 头部图标按钮：半透明深色圆底，压在 logo / 渐变上也可辨。
  Widget _headerIconButton({required String tooltip, required VoidCallback onPressed, required Widget child}) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: Material(
        color: Colors.black.withValues(alpha: 0.28),
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        child: IconButton(tooltip: tooltip, onPressed: onPressed, icon: child),
      ),
    );
  }

  /// 单选弹窗：整行可点 / 可遥控聚焦，当前值落焦并带选中标记。
  /// 选项值与原下拉完全一致，只是换成大屏友好的整行选择。
  /// 数据代理选择：自动 / 直连 / 手动选线路，打开时测速各线路并显示耗时。
  Future<void> _showProxyDialog(BuildContext context) async {
    final size = MediaQuery.sizeOf(context);
    final remoteFocus = EnvUtil.isTV() || size.width > size.height;
    final theme = context.read<ThemeProvider>();
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        Map<String, ProxyProbeResult>? probeResults;
        var probing = false;
        return StatefulBuilder(
          builder: (dialogContext, setDialogState) {
            if (!probing && probeResults == null) {
              probing = true;
              GithubProxy.probeAll().then((results) {
                if (dialogContext.mounted) {
                  setDialogState(() => probeResults = {for (final r in results) r.route.id: r});
                }
              });
            }
            String? statusOf(String routeId) {
              final result = probeResults?[routeId];
              if (result == null) return S.current.setProxyTesting;
              return result.statusLabel;
            }

            final mode = theme.dataProxyMode;
            final manualId = theme.dataProxyManualRoute.id;
            void close() => Navigator.of(dialogContext).pop();
            return AlertDialog(
              backgroundColor: const Color(0xFF1F242D),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
              title: Text(S.current.setDataProxy, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
              contentPadding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
              content: SizedBox(
                width: 360,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _OptionRow(
                        label: S.current.setAutoRecommended,
                        selected: mode == DataProxyMode.auto,
                        remoteFocus: remoteFocus,
                        onTap: () {
                          theme.setDataProxyMode(DataProxyMode.auto);
                          close();
                        },
                      ),
                      _OptionRow(
                        label: S.current.setDirect,
                        selected: mode == DataProxyMode.direct,
                        remoteFocus: remoteFocus,
                        trailingLabel: statusOf(GithubProxy.directRoute.id),
                        onTap: () {
                          theme.setDataProxyMode(DataProxyMode.direct);
                          close();
                        },
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(14, 14, 14, 4),
                        child: Text(S.current.setManualSelectRoute, style: const TextStyle(fontSize: 13, color: Colors.white54)),
                      ),
                      for (final route in GithubProxy.proxyRoutes)
                        _OptionRow(
                          label: route.label,
                          selected: mode == DataProxyMode.manual && manualId == route.id,
                          remoteFocus: remoteFocus,
                          trailingLabel: statusOf(route.id),
                          onTap: () {
                            theme.setDataProxyManualRoute(route.id);
                            close();
                          },
                        ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(14, 10, 14, 2),
                        child: Text(
                          S.current.setJsDelivrNote(statusOf(GithubProxy.jsDelivrRoute.id) ?? ''),
                          style: const TextStyle(fontSize: 12, color: Colors.white38),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Future<void> _showOptionDialog(
    BuildContext context, {
    required String title,
    required int currentValue,
    required List<({int value, String label})> options,
    required ValueChanged<int> onChanged,
  }) async {
    final size = MediaQuery.sizeOf(context);
    final remoteFocus = EnvUtil.isTV() || size.width > size.height;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          backgroundColor: const Color(0xFF1F242D),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: Text(title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
          contentPadding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
          content: SizedBox(
            width: 320,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final option in options)
                    _OptionRow(
                      label: option.label,
                      selected: option.value == currentValue,
                      remoteFocus: remoteFocus,
                      onTap: () {
                        onChanged(option.value);
                        Navigator.of(dialogContext).pop();
                      },
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 双栏左栏入口（赞赏 / 订阅管理 / 字体）：与分组导航同在一个滚动列表，
/// 卡片底区分；确认后右栏内嵌对应页，选中态主题色高亮，
/// 右栏左移回左栏时落到当前选中入口。
class _SideActionItem extends StatelessWidget {
  final IconData icon;
  final String title;
  final bool compact;
  final bool selected;
  final VoidCallback onSelect;

  const _SideActionItem({required this.icon, required this.title, required this.compact, required this.selected, required this.onSelect});

  @override
  Widget build(BuildContext context) {
    Widget content(bool focused, bool pressed) {
      return AnimatedScale(
        scale: pressed ? 0.98 : (focused ? 1.02 : 1.0),
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOutCubic,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          constraints: BoxConstraints(minHeight: compact ? 44 : 50),
          padding: EdgeInsets.symmetric(horizontal: compact ? 10 : 12, vertical: 8),
          decoration: BoxDecoration(
            color: focused
                ? AppTheme.accent.withValues(alpha: 0.22)
                : selected
                ? AppTheme.accent.withValues(alpha: 0.14)
                : Colors.white.withValues(alpha: 0.05),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: focused ? AppTheme.accent : Colors.transparent, width: 2),
          ),
          child: Row(
            children: [
              Icon(icon, size: compact ? 20 : 22, color: focused || selected ? AppTheme.accent : Colors.white70),
              SizedBox(width: compact ? 8 : 12),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 15,
                    color: focused ? Colors.white : (selected ? AppTheme.accent : Colors.white70),
                    fontWeight: focused || selected ? FontWeight.w600 : FontWeight.normal,
                  ),
                ),
              ),
              Icon(Icons.chevron_right, size: 18, color: focused || selected ? AppTheme.accent : Colors.white38),
            ],
          ),
        ),
      );
    }

    return DpadFocusable(
      entry: selected,
      semanticLabel: title,
      onSelect: onSelect,
      builder: (context, state, child) => Semantics(selected: selected, child: content(state.focused, state.pressed)),
      child: content(false, false),
    );
  }
}

/// 双栏右栏可内嵌的左栏入口页。
enum _SidePage { donate, subscription, font }

/// 一个分组的定义（纯数据）：竖屏渲染成卡片，双栏左栏导航 + 右栏内容共用。
class _SettingGroupDef {
  final String title;

  /// 双栏左栏导航图标（竖屏不用）。
  final IconData icon;
  final List<_SettingRow> rows;

  /// 组内自定义块（如主题色色点选择），渲染在行列表之后。
  final Widget? footer;

  const _SettingGroupDef({required this.title, required this.icon, required this.rows, this.footer});
}

/// 双栏左栏分组导航项：选中主题色高亮（淡底 + 左指示条 + 主题色字），
/// 聚焦再加主题色框 + 微放大；聚焦 / 确认 / 点按都切换右栏预览。
class _GroupNavItem extends StatelessWidget {
  final String title;
  final IconData icon;
  final bool selected;
  final bool autofocus;
  final bool compact;
  final VoidCallback onFocus;
  final VoidCallback onSelect;

  const _GroupNavItem({
    required this.title,
    required this.icon,
    required this.selected,
    required this.autofocus,
    required this.compact,
    required this.onFocus,
    required this.onSelect,
  });

  @override
  Widget build(BuildContext context) {
    Widget content(bool focused, bool pressed) {
      return AnimatedScale(
        scale: pressed ? 0.98 : (focused ? 1.02 : 1.0),
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOutCubic,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          constraints: BoxConstraints(minHeight: compact ? 48 : 56),
          padding: EdgeInsets.symmetric(horizontal: compact ? 8 : 12, vertical: 8),
          decoration: BoxDecoration(
            color: focused
                ? AppTheme.accent.withValues(alpha: 0.22)
                : selected
                ? AppTheme.accent.withValues(alpha: 0.14)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: focused ? AppTheme.accent : Colors.transparent, width: 2),
          ),
          child: Row(
            children: [
              Container(
                width: 4,
                height: 24,
                decoration: BoxDecoration(
                  color: focused || selected ? AppTheme.accent : Colors.transparent,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              SizedBox(width: compact ? 6 : 10),
              Icon(icon, size: compact ? 20 : 22, color: focused || selected ? AppTheme.accent : Colors.white70),
              SizedBox(width: compact ? 8 : 12),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 16,
                    color: focused ? Colors.white : (selected ? AppTheme.accent : Colors.white70),
                    fontWeight: focused || selected ? FontWeight.w600 : FontWeight.normal,
                  ),
                ),
              ),
              // 紧凑左栏不放尾箭头，选中态靠指示条 + 高亮底已足够辨识，
              // 把宽度留给分组标题，避免小横屏标题被省略。
              if (selected && !compact) Icon(Icons.chevron_right, size: 20, color: AppTheme.accent),
            ],
          ),
        ),
      );
    }

    return DpadFocusable(
      autofocus: autofocus,
      // 右栏左移回左栏时落到当前选中导航，不按行位置乱对齐。
      entry: selected,
      semanticLabel: title,
      onFocusChange: (focused) {
        if (focused) onFocus();
      },
      onSelect: onSelect,
      builder: (context, state, child) => Semantics(selected: selected, child: content(state.focused, state.pressed)),
      child: content(false, false),
    );
  }
}

/// 分组：小字灰色组标题 + 行列表，竖屏与横屏右栏同一划分、同一标题。
/// 竖屏行列表装在圆角卡片里；横屏右栏 [flat] 平铺，不再套卡片层。
class _SettingGroup extends StatelessWidget {
  final _SettingGroupDef group;
  final bool remoteFocus;
  final bool flat;

  const _SettingGroup({required this.group, required this.remoteFocus, this.flat = false});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(8, flat ? 0 : 24, 8, 10),
          child: Text(
            group.title,
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Colors.white54, letterSpacing: 1.2),
          ),
        ),
        _SettingGroupCard(group: group, remoteFocus: remoteFocus, flat: flat),
      ],
    );
  }
}

/// 分组行列表：行间细分隔线，自定义块（如主题色）接在行之后。
/// 竖屏外层是圆角卡片；横屏右栏 [flat] 时直接平铺在页面背景上。
class _SettingGroupCard extends StatelessWidget {
  final _SettingGroupDef group;
  final bool remoteFocus;
  final bool flat;

  const _SettingGroupCard({required this.group, required this.remoteFocus, this.flat = false});

  @override
  Widget build(BuildContext context) {
    final rows = group.rows;
    final content = Column(
      children: [
        for (var i = 0; i < rows.length; i++) ...[
          if (i > 0) const Divider(height: 1, thickness: 1, indent: 70, endIndent: 12, color: Color(0x14FFFFFF)),
          // 首行是右栏区域入口：左栏右移落到这里。
          _SettingRowView(row: rows[i], remoteFocus: remoteFocus, entry: i == 0),
        ],
        if (group.footer != null) ...[
          if (rows.isNotEmpty) const Divider(height: 1, thickness: 1, indent: 70, endIndent: 12, color: Color(0x14FFFFFF)),
          group.footer!,
        ],
      ],
    );
    if (flat) return content;
    return Container(
      decoration: BoxDecoration(color: const Color(0xFF161A20), borderRadius: BorderRadius.circular(18)),
      // 卡片圆角硬裁切：色点行等子内容不越出卡片框。
      clipBehavior: Clip.antiAlias,
      padding: const EdgeInsets.all(6),
      child: content,
    );
  }
}

/// 一行设置的描述（纯数据），由 [_SettingRowView] 渲染。
class _SettingRow {
  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback onTap;

  const _SettingRow({required this.icon, required this.title, this.subtitle, this.trailing, required this.onTap});
}

class _SettingRowView extends StatefulWidget {
  final _SettingRow row;
  final bool remoteFocus;

  /// 是否为所在遥控区域的入口（双栏右栏首行）。
  final bool entry;

  const _SettingRowView({required this.row, required this.remoteFocus, this.entry = false});

  @override
  State<_SettingRowView> createState() => _SettingRowViewState();
}

class _SettingRowViewState extends State<_SettingRowView> {
  /// 桌面鼠标悬停高亮（与遥控焦点同一套视觉语言）。
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final row = widget.row;
    Widget content(bool focused, bool pressed) {
      return AnimatedScale(
        scale: pressed ? 0.99 : (focused ? 1.015 : 1.0),
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOutCubic,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          constraints: const BoxConstraints(minHeight: 60),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: focused ? AppTheme.accent.withValues(alpha: 0.16) : Colors.transparent,
            borderRadius: BorderRadius.circular(13),
            border: Border.all(color: focused ? AppTheme.accent : Colors.transparent, width: 2),
          ),
          child: Row(
            children: [
              _IconBadge(icon: row.icon),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(row.title, style: const TextStyle(fontSize: 16, color: Colors.white)),
                    if (row.subtitle != null) ...[
                      const SizedBox(height: 3),
                      Text(row.subtitle!, style: const TextStyle(fontSize: 13, color: Colors.white54)),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 12),
              row.trailing ?? const _Chevron(),
            ],
          ),
        ),
      );
    }

    if (!widget.remoteFocus) {
      // 竖屏纯触摸：水波纹反馈，不引入遥控焦点框。
      return InkWell(onTap: row.onTap, canRequestFocus: false, borderRadius: BorderRadius.circular(13), child: content(false, false));
    }
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: DpadFocusable(
        entry: widget.entry,
        // 触摸走内层 InkWell，避免一次点击触发两次；开关/值等子件不单独占焦点。
        tapToSelect: false,
        onSelect: row.onTap,
        builder: (context, state, child) => InkWell(
          onTap: row.onTap,
          canRequestFocus: false,
          borderRadius: BorderRadius.circular(13),
          child: content(state.focused || _hovered, state.pressed),
        ),
        child: content(false, false),
      ),
    );
  }
}

/// 统一图标底衬：同尺寸、同圆角、主题色淡底 + 主题色 outlined 图标。
class _IconBadge extends StatelessWidget {
  final IconData icon;

  const _IconBadge({required this.icon});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(color: AppTheme.accent.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(12)),
      child: Icon(icon, size: 22, color: AppTheme.accent),
    );
  }
}

/// 统一行尾箭头。
class _Chevron extends StatelessWidget {
  const _Chevron();

  @override
  Widget build(BuildContext context) {
    return const Icon(Icons.chevron_right, size: 22, color: Colors.white38);
  }
}

/// 统一开关样式；整行点击/确认切换，开关本身不单独占焦点。
class _SettingSwitch extends StatelessWidget {
  final bool value;

  const _SettingSwitch({required this.value});

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: Switch(
        value: value,
        onChanged: (_) {},
        activeTrackColor: AppTheme.bright,
        activeThumbColor: Colors.white,
        inactiveTrackColor: Colors.white24,
        inactiveThumbColor: Colors.white70,
        trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
      ),
    );
  }
}

/// 统一「当前值 + 箭头」行尾（原下拉项）。
class _ValueTrailing extends StatelessWidget {
  final String label;

  const _ValueTrailing({required this.label});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(label, style: const TextStyle(fontSize: 15, color: Colors.white70)),
        const SizedBox(width: 4),
        const _Chevron(),
      ],
    );
  }
}

/// 单选弹窗里的一行：选中为主题色字 + 实心圈标记，遥控焦点同样主题色框高亮。
class _OptionRow extends StatelessWidget {
  final String label;
  final bool selected;
  final bool remoteFocus;
  final VoidCallback onTap;

  /// 右侧附加信息（如线路测速结果）。
  final String? trailingLabel;

  const _OptionRow({required this.label, required this.selected, required this.remoteFocus, required this.onTap, this.trailingLabel});

  @override
  Widget build(BuildContext context) {
    Widget content(bool focused, bool pressed) {
      return AnimatedScale(
        scale: pressed ? 0.98 : (focused ? 1.02 : 1.0),
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOutCubic,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          constraints: const BoxConstraints(minHeight: 52),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: focused ? AppTheme.accent.withValues(alpha: 0.16) : Colors.transparent,
            borderRadius: BorderRadius.circular(13),
            border: Border.all(color: focused ? AppTheme.accent : Colors.transparent, width: 2),
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 16,
                    color: selected ? AppTheme.accent : Colors.white,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
                  ),
                ),
              ),
              if (trailingLabel != null) ...[
                Text(trailingLabel!, style: const TextStyle(fontSize: 13, color: Colors.white54)),
                const SizedBox(width: 10),
              ],
              Icon(
                selected ? Icons.radio_button_checked_outlined : Icons.radio_button_unchecked_outlined,
                size: 22,
                color: selected ? AppTheme.accent : Colors.white38,
              ),
            ],
          ),
        ),
      );
    }

    if (!remoteFocus) {
      return InkWell(onTap: onTap, canRequestFocus: false, borderRadius: BorderRadius.circular(13), child: content(false, false));
    }
    return DpadFocusable(
      autofocus: selected,
      tapToSelect: false,
      onSelect: onTap,
      builder: (context, state, child) => InkWell(
        onTap: onTap,
        canRequestFocus: false,
        borderRadius: BorderRadius.circular(13),
        child: content(state.focused, state.pressed),
      ),
      child: content(false, false),
    );
  }
}

/// 主题色选择：色点一排横向滚动（不换行），选中打勾 + 白描边；
/// 横屏/安卓 TV 每点可遥控聚焦，左右移动跟随滚动，确认即切换并持久化
/// （整应用即时跟随，不用重启），竖屏点按。选中项自动滚到可见区。
class _ThemeColorPicker extends StatefulWidget {
  final bool remoteFocus;
  final String selectedId;
  final ValueChanged<String> onSelect;

  const _ThemeColorPicker({required this.remoteFocus, required this.selectedId, required this.onSelect});

  @override
  State<_ThemeColorPicker> createState() => _ThemeColorPickerState();
}

class _ThemeColorPickerState extends State<_ThemeColorPicker> {
  final _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _ensureVisible(widget.selectedId, animate: false));
  }

  @override
  void didUpdateWidget(_ThemeColorPicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedId != widget.selectedId) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _ensureVisible(widget.selectedId, animate: true));
    }
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  /// 只滚动色点横行本身，把选中/聚焦色点带到可见区。
  /// 不能用 Scrollable.ensureVisible：它会连带滚动所有祖先滚动区，
  /// 竖屏进入设置页时就会把整页滚到主题色所在的中间位置。
  /// 已完整可见时不滚动、只做最小位移：每次点选/聚焦都居中滚动会让
  /// 整行在描边动画期间持续移动，选中边界看起来一闪一闪。
  void _ensureVisible(String id, {required bool animate}) {
    if (!mounted || !_scrollController.hasClients) return;
    final index = AppTheme.colors.indexWhere((c) => c.id == id);
    if (index < 0) return;
    final position = _scrollController.position;
    // 与下方 ListView 的 padding / 色点尺寸 / 间距保持一致。
    final dotSize = widget.remoteFocus ? 42.0 : 38.0;
    final left = 4 + index * (dotSize + 12);
    final right = left + dotSize;
    final viewLeft = position.pixels;
    final viewRight = viewLeft + position.viewportDimension;
    // 留 4px 边距容纳选中描边；完整可见就不动。
    if (left >= viewLeft + 4 && right <= viewRight - 4) return;
    final target = (left < viewLeft + 4 ? left - 4 : right - position.viewportDimension + 4).clamp(0.0, position.maxScrollExtent);
    if ((target - position.pixels).abs() < 1) return;
    if (animate) {
      _scrollController.animateTo(target, duration: const Duration(milliseconds: 260), curve: Curves.easeOutCubic);
    } else {
      _scrollController.jumpTo(target);
    }
  }

  @override
  Widget build(BuildContext context) {
    final selected = AppTheme.byId(widget.selectedId);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              // 不能 const：_IconBadge 读 AppTheme.accent，const 会让框架跳过重建，
              // 切换主题色后图标颜色停在旧值。
              _IconBadge(icon: Icons.palette_outlined),
              const SizedBox(width: 14),
              Expanded(
                child: Text(S.current.setThemeColor, style: const TextStyle(fontSize: 16, color: Colors.white)),
              ),
              Text(selected.name, style: const TextStyle(fontSize: 15, color: Colors.white70)),
              const SizedBox(width: 4),
            ],
          ),
          const SizedBox(height: 14),
          Padding(
            padding: const EdgeInsets.only(left: 54),
            // 色点行独立重绘层：头部伸缩/整页重建不连带重绘色点边界。
            child: RepaintBoundary(
              child: SizedBox(
                height: 60,
                child: ListView.separated(
                  controller: _scrollController,
                  scrollDirection: Axis.horizontal,
                  physics: const BouncingScrollPhysics(),
                  // 硬裁切在卡片框内滚动：Clip.none 时回弹/滚动会把色点
                  // 画到卡片框外（竖屏越界被裁、滚出框外）。
                  clipBehavior: Clip.hardEdge,
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 9),
                  itemCount: AppTheme.colors.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 12),
                  itemBuilder: (context, index) {
                    final color = AppTheme.colors[index];
                    return _ThemeColorDot(
                      // 稳定 key：整页重建时色点元素/动画状态不串位。
                      key: ValueKey(color.id),
                      color: color,
                      selected: color.id == widget.selectedId,
                      remoteFocus: widget.remoteFocus,
                      onSelect: () => widget.onSelect(color.id),
                      onFocus: () => _ensureVisible(color.id, animate: true),
                    );
                  },
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 单个主题色点：实心档填充（白勾可读），选中白描边+打勾，
/// 遥控聚焦时白圈放大，和设置行焦点语言一致。
/// 描边宽度恒定、内圈尺寸恒定，选中/聚焦只动画颜色与光晕：
/// 旧写法动画描边宽度（1→2.5→3）会让内圈直径随之变化，
/// 活动边界在动画中一闪一闪。
class _ThemeColorDot extends StatelessWidget {
  final AppThemeColor color;
  final bool selected;
  final bool remoteFocus;
  final VoidCallback onSelect;
  final VoidCallback? onFocus;

  const _ThemeColorDot({
    super.key,
    required this.color,
    required this.selected,
    required this.remoteFocus,
    required this.onSelect,
    this.onFocus,
  });

  @override
  Widget build(BuildContext context) {
    Widget dot(bool focused, bool pressed) {
      final size = remoteFocus ? 42.0 : 38.0;
      return AnimatedScale(
        scale: pressed ? 0.92 : (focused ? 1.15 : 1.0),
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOutCubic,
        child: SizedBox(
          width: size,
          height: size,
          child: Stack(
            fit: StackFit.expand,
            children: [
              // 内圈恒定满尺寸，不随描边状态缩放。
              DecoratedBox(
                decoration: BoxDecoration(color: color.bright, shape: BoxShape.circle),
              ),
              // 描边叠加在外缘：宽度恒定 2.5，只动画颜色与光晕。
              AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOutCubic,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: focused || selected ? Colors.white : Colors.transparent, width: 2.5),
                  boxShadow: focused ? [BoxShadow(color: color.accent.withValues(alpha: 0.55), blurRadius: 14)] : null,
                ),
              ),
              if (selected) const Icon(Icons.check, size: 22, color: Colors.white),
            ],
          ),
        ),
      );
    }

    final semantics = Semantics(
      button: true,
      selected: selected,
      label: S.current.setThemeColorName(color.name),
      child: Tooltip(message: color.name, child: dot(false, false)),
    );
    if (!remoteFocus) {
      return InkWell(onTap: onSelect, canRequestFocus: false, customBorder: const CircleBorder(), child: semantics);
    }
    return DpadFocusable(
      semanticLabel: S.current.setThemeColorName(color.name),
      tapToSelect: false,
      // 色点行自己负责横向跟随滚动；dpad 再自动滚动会双动画抢同一
      // ScrollPosition，聚焦边界抖动闪烁。
      autoScroll: false,
      onSelect: onSelect,
      onFocusChange: (focused) {
        if (focused) onFocus?.call();
      },
      builder: (context, state, child) =>
          InkWell(onTap: onSelect, canRequestFocus: false, customBorder: const CircleBorder(), child: dot(state.focused, state.pressed)),
      child: semantics,
    );
  }
}

/// GitHub 标记图标（Material 图标集无品牌图标，手绘官方轮廓路径）。
class _GithubIcon extends StatelessWidget {
  final double size;
  final Color color;

  const _GithubIcon({required this.size, required this.color});

  @override
  Widget build(BuildContext context) {
    return CustomPaint(size: Size.square(size), painter: _GithubIconPainter(color));
  }
}

class _GithubIconPainter extends CustomPainter {
  final Color color;

  const _GithubIconPainter(this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.width / 24;
    canvas.scale(scale, scale);
    final path = Path()..moveTo(12, 0.297);
    void r(double x1, double y1, double x2, double y2, double x3, double y3) => path.relativeCubicTo(x1, y1, x2, y2, x3, y3);
    r(-6.63, 0, -12, 5.373, -12, 12);
    r(0, 5.303, 3.438, 9.8, 8.205, 11.385);
    r(0.6, 0.113, 0.82, -0.258, 0.82, -0.577);
    r(0, -0.285, -0.01, -1.04, -0.015, -2.04);
    r(-3.338, 0.724, -4.042, -1.61, -4.042, -1.61);
    path.cubicTo(4.422, 18.07, 3.633, 17.7, 3.633, 17.7);
    r(-1.087, -0.744, 0.084, -0.729, 0.084, -0.729);
    r(1.205, 0.084, 1.838, 1.236, 1.838, 1.236);
    r(1.07, 1.835, 2.809, 1.305, 3.495, 0.998);
    r(0.108, -0.776, 0.417, -1.305, 0.76, -1.605);
    r(-2.665, -0.3, -5.466, -1.332, -5.466, -5.93);
    r(0, -1.31, 0.465, -2.38, 1.235, -3.22);
    r(-0.135, -0.303, -0.54, -1.523, 0.105, -3.176);
    r(0, 0, 1.005, -0.322, 3.3, 1.23);
    r(0.96, -0.267, 1.98, -0.399, 3, -0.405);
    r(1.02, 0.006, 2.04, 0.138, 3, 0.405);
    r(2.28, -1.552, 3.285, -1.23, 3.285, -1.23);
    r(0.645, 1.653, 0.24, 2.873, 0.12, 3.176);
    r(0.765, 0.84, 1.23, 1.91, 1.23, 3.22);
    r(0, 4.61, -2.805, 5.625, -5.475, 5.92);
    r(0.42, 0.36, 0.81, 1.096, 0.81, 2.22);
    r(0, 1.606, -0.015, 2.896, -0.015, 3.286);
    r(0, 0.315, 0.21, 0.69, 0.825, 0.57);
    path.cubicTo(20.565, 22.092, 24, 17.592, 24, 12.297);
    r(0, -6.627, -5.373, -12, -12, -12);
    path.close();
    canvas.drawPath(path, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_GithubIconPainter oldDelegate) => oldDelegate.color != color;
}

/// 扫一扫图标：四角取景框 + 中央扫描线 + 二维码小方块，
/// 比 Material 自带 qr_code_scanner 更干净，竖屏/横屏共用。
class _ScanIcon extends StatelessWidget {
  final double size;
  final Color color;

  const _ScanIcon({required this.size, required this.color});

  @override
  Widget build(BuildContext context) {
    return CustomPaint(size: Size.square(size), painter: _ScanIconPainter(color));
  }
}

class _ScanIconPainter extends CustomPainter {
  final Color color;

  const _ScanIconPainter(this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width;
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = s * 0.09
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final inset = s * 0.06;
    final arm = s * 0.26;
    final r = s * 0.10;
    // 四个圆角取景框角
    for (final (dx, dy) in [(0.0, 0.0), (1.0, 0.0), (0.0, 1.0), (1.0, 1.0)]) {
      final x = dx == 0 ? inset : s - inset;
      final y = dy == 0 ? inset : s - inset;
      final sx = dx == 0 ? 1.0 : -1.0;
      final sy = dy == 0 ? 1.0 : -1.0;
      final path = Path()
        ..moveTo(x + sx * arm, y)
        ..lineTo(x + sx * r, y)
        ..quadraticBezierTo(x, y, x, y + sy * r)
        ..lineTo(x, y + sy * arm);
      canvas.drawPath(path, stroke);
    }
    // 中央扫描线（主题强调色在调用方传入 color 时已体现，这里用同色实线）
    final linePaint = Paint()
      ..color = color
      ..strokeWidth = s * 0.09
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(Offset(s * 0.24, s * 0.5), Offset(s * 0.76, s * 0.5), linePaint);
    // 上下两个小方块，暗示二维码码点
    final dotPaint = Paint()..color = color;
    final dot = s * 0.11;
    canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromCenter(center: Offset(s * 0.5, s * 0.30), width: dot, height: dot), Radius.circular(dot * 0.3)),
      dotPaint,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromCenter(center: Offset(s * 0.5, s * 0.70), width: dot, height: dot), Radius.circular(dot * 0.3)),
      dotPaint,
    );
  }

  @override
  bool shouldRepaint(_ScanIconPainter oldDelegate) => oldDelegate.color != color;
}
