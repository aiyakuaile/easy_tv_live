import 'package:dpad/dpad.dart';
import 'package:easy_tv_live/router_keys.dart';
import 'package:easy_tv_live/util/app_theme.dart';
import 'package:easy_tv_live/util/app_version.dart';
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
import '../provider/theme_provider.dart';

/// 通用设置页（全端唯一设置页）：按功能分组，一份分组定义三端共用。
///
/// 布局按形态自适应，不丢任何行：
/// - 手机竖屏：AppBar + 头部 + 分组卡片单列，纯触摸；
/// - 横屏（不论宽度）/ 安卓 TV / 桌面宽窗口：始终双栏，左栏 logo、返回
///   与分组导航，右栏只显示选中组，导航聚焦即预览切换；TV 遥控左右在
///   两栏间移动，桌面鼠标悬停高亮 + 点按、键盘方向键走同一套焦点。
///   双栏整体限宽居中，大屏两侧留白，不整屏铺满；
/// - 桌面窄窗口：单列卡片，行可键盘聚焦、鼠标悬停高亮。
///
/// 原 TV 旧设置页（扫码赞赏/订阅资源/字体/实验设置/远程配置）已并入：
/// 订阅只有一个入口「订阅管理」（首组、赞赏之下），扫一扫在页面右上角
/// （仅手机），实验设置各项本就与各组重复，不再单设。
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

  /// 左栏分组导航自己的滚动控制器：只有导航列表滚动，
  /// 返回 + 头部在滚动区之外固定，不随导航滚动。
  final ScrollController _sideNavScrollController = ScrollController();

  @override
  void dispose() {
    _sideNavScrollController.dispose();
    super.dispose();
  }

  void _selectGroup(int index) {
    if (_selectedGroupIndex == index) return;
    setState(() => _selectedGroupIndex = index);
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
    final groups = _buildGroups(context, theme, remoteFocus: focusable);

    if (!twoPane) {
      return Scaffold(
        appBar: AppBar(
          title: Text(S.current.settings),
          actions: [
            if (showMobileEntries)
              IconButton(icon: const Icon(Icons.qr_code_scanner_outlined), tooltip: '扫一扫', onPressed: () => _openScan(context)),
          ],
        ),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: ListView(
              // 每次进入都从顶部起始，不恢复上次滚动位置。
              primary: false,
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 36),
              children: [
                _buildHeader(),
                for (final group in groups) _SettingGroup(group: group, remoteFocus: focusable),
              ],
            ),
          ),
        ),
      );
    }

    return Scaffold(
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
    await navigator.push(MaterialPageRoute(builder: (ctx) => SubScribePage(remoteIp: uri.host, isTV: false)));
  }

  /// 全部分组定义（顺序即展示顺序，竖屏与横屏完全一致）：
  /// 成人内容单独成组放最后。行不设 autofocus——双栏初始焦点落左栏
  /// 第一个分组导航，右栏行不能抢焦点。
  List<_SettingGroupDef> _buildGroups(BuildContext context, ThemeProvider theme, {required bool remoteFocus}) {
    return [
      _SettingGroupDef(
        title: '关于应用',
        icon: Icons.info_outlined,
        rows: [
          _SettingRow(
            icon: Icons.card_giftcard_outlined,
            title: EnvUtil.isTV() ? '扫码赞赏' : '赞赏榜',
            onTap: () {
              if (EnvUtil.isTV()) {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => Scaffold(
                      appBar: AppBar(title: const Text('扫码赞赏')),
                      body: const TvAppreciatePage(),
                    ),
                  ),
                );
              } else {
                Navigator.pushNamed(context, RouterKeys.settingReward);
              }
            },
          ),
          _SettingRow(
            icon: Icons.subscriptions_outlined,
            title: '订阅管理',
            subtitle: '管理直播与影视订阅、开启或关闭源',
            onTap: () {
              Navigator.of(context).push(MaterialPageRoute(builder: (_) => SubScribePage(isTV: EnvUtil.isTV())));
            },
          ),
          _SettingRow(
            icon: Icons.home_outlined,
            title: S.current.homePage,
            onTap: () {
              CheckVersionUtil.launchBrowserUrl(CheckVersionUtil.homeLink);
            },
          ),
          _SettingRow(
            icon: Icons.description_outlined,
            title: S.current.releaseHistory,
            onTap: () {
              CheckVersionUtil.launchBrowserUrl(CheckVersionUtil.releaseLink);
            },
          ),
        ],
      ),
      _SettingGroupDef(
        title: '播放',
        icon: Icons.play_circle_outlined,
        rows: [
          _SettingRow(
            icon: Icons.timer_outlined,
            title: '超时自动切换线路',
            subtitle: '超过多少秒未播放则自动切换下一个线路',
            trailing: _ValueTrailing(label: '${theme.timeoutSwitchLine}s'),
            onTap: () => _showOptionDialog(
              context,
              title: '超时自动切换线路',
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
        ],
      ),
      _SettingGroupDef(
        title: '外观',
        icon: Icons.palette_outlined,
        footer: _ThemeColorPicker(
          remoteFocus: remoteFocus,
          selectedId: theme.themeColorId,
          onSelect: (id) => context.read<ThemeProvider>().setThemeColor(id),
        ),
        rows: [
          _SettingRow(
            icon: Icons.font_download_outlined,
            title: '字体',
            onTap: () {
              Navigator.pushNamed(context, RouterKeys.settingFont);
            },
          ),
          _SettingRow(
            icon: Icons.wallpaper_outlined,
            title: '背景美化',
            subtitle: '未播放时的屏幕背景,每日更换图片',
            trailing: _SettingSwitch(value: theme.isBingBg),
            onTap: () {
              context.read<ThemeProvider>().setBingBg(!theme.isBingBg);
            },
          ),
        ],
      ),
      _SettingGroupDef(
        title: '网络与高级',
        icon: Icons.lan_outlined,
        rows: [
          _SettingRow(
            icon: Icons.settings_remote_outlined,
            title: '远程配置',
            onTap: () {
              Navigator.pushNamed(context, RouterKeys.settingRemote);
            },
          ),
          _SettingRow(
            icon: Icons.hub_outlined,
            title: '数据代理',
            subtitle: 'GitHub 资源访问加速，自动模式多线路竞速',
            trailing: _ValueTrailing(
              label: switch (theme.dataProxyMode) {
                DataProxyMode.auto => '自动',
                DataProxyMode.direct => '直连',
                DataProxyMode.manual => theme.dataProxyManualRoute.label,
              },
            ),
            onTap: () => _showProxyDialog(context),
          ),
        ],
      ),
      _SettingGroupDef(
        title: '更新',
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
            title: '自动更新',
            subtitle: '发现新版本将会自动下载并安装',
            trailing: _SettingSwitch(value: theme.useAutoUpdate),
            onTap: () {
              context.read<ThemeProvider>().setAutoUpdate(!theme.useAutoUpdate);
            },
          ),
          _SettingRow(
            icon: Icons.notifications_off_outlined,
            title: '更新提示免打扰',
            subtitle: '开启后,播放页面的更新弹窗将会变成普通的消息提醒',
            trailing: _SettingSwitch(value: theme.useLightVersionCheck),
            onTap: () {
              context.read<ThemeProvider>().setLightVersionCheck(!theme.useLightVersionCheck);
            },
          ),
        ],
      ),
      // 成人内容单独成组，放最后。
      _SettingGroupDef(
        title: '成人内容',
        icon: Icons.no_adult_content_outlined,
        rows: [
          _SettingRow(
            icon: Icons.no_adult_content_outlined,
            title: '显示成人内容源',
            subtitle: '默认隐藏标记为成人内容的影视源',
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
                child: _buildSideNavigation(groups, selectedIndex: selectedIndex, compact: compact, navPadding: navPadding),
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
                    // 退场中的旧组不占焦点、不响应点按，避免遥控落到已切换走的行上。
                    return child.key == ValueKey(selectedIndex) ? content : ExcludeFocus(child: IgnorePointer(child: content));
                  },
                  child: ListView(
                    key: ValueKey(selectedIndex),
                    primary: false,
                    padding: EdgeInsets.fromLTRB(contentPadding, compact ? 20 : 36, contentPadding, 36),
                    children: [_SettingGroup(group: selectedGroup, remoteFocus: true, flat: true)],
                  ),
                ),
              ),
            ),
          ],
        ),
        if (showScan)
          Positioned(
            top: compact ? 12 : 24,
            right: contentPadding - 8,
            child: Material(
              color: Colors.transparent,
              child: IconButton(
                icon: const Icon(Icons.qr_code_scanner_outlined, color: Colors.white),
                tooltip: '扫一扫',
                onPressed: () => _openScan(context),
              ),
            ),
          ),
      ],
    );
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
                _buildBackButton(compact),
                SizedBox(height: compact ? 14 : 24),
                _buildSideHeader(compact),
              ],
            ),
          ),
          // 滚动区：只有分组导航，独立控制器与固定区互不影响。
          Expanded(
            child: ListView(
              key: const ValueKey('setting-side-nav-scroll'),
              controller: _sideNavScrollController,
              primary: false,
              padding: EdgeInsets.fromLTRB(navPadding, 0, navPadding, 24),
              children: [
                for (var i = 0; i < groups.length; i++) ...[
                  if (i > 0) const SizedBox(height: 6),
                  _GroupNavItem(
                    title: groups[i].title,
                    icon: groups[i].icon,
                    selected: i == selectedIndex,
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
                '返回',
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
      semanticLabel: '返回',
      onSelect: () => Navigator.of(context).maybePop(),
      builder: (context, state, child) => content(state.focused, state.pressed),
      child: content(false, false),
    );
  }

  /// 双栏左栏头部：logo + 应用名 / 版本，横向排布。
  Widget _buildSideHeader(bool compact) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        children: [
          Image.asset('assets/images/logo.png', width: compact ? 40 : 52),
          const SizedBox(width: 12),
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

  /// 竖屏头部：logo 居中 + 应用名，版本号缀在右上角。
  Widget _buildHeader() {
    return Column(
      children: [
        const SizedBox(height: 16),
        Image.asset('assets/images/logo.png', width: 80),
        const SizedBox(height: 12),
        Stack(
          clipBehavior: Clip.none,
          children: [
            Text(S.current.appName, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
            Positioned(
              top: 0,
              right: -45,
              child: Text(
                AppVersion.display,
                style: TextStyle(fontSize: 12, color: AppTheme.accent, fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
      ],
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
              if (result == null) return '测速中…';
              return result.statusLabel;
            }

            final mode = theme.dataProxyMode;
            final manualId = theme.dataProxyManualRoute.id;
            void close() => Navigator.of(dialogContext).pop();
            return AlertDialog(
              backgroundColor: const Color(0xFF1F242D),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
              title: const Text('数据代理', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
              contentPadding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
              content: SizedBox(
                width: 360,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _OptionRow(
                        label: '自动（推荐）',
                        selected: mode == DataProxyMode.auto,
                        remoteFocus: remoteFocus,
                        onTap: () {
                          theme.setDataProxyMode(DataProxyMode.auto);
                          close();
                        },
                      ),
                      _OptionRow(
                        label: '直连',
                        selected: mode == DataProxyMode.direct,
                        remoteFocus: remoteFocus,
                        trailingLabel: statusOf(GithubProxy.directRoute.id),
                        onTap: () {
                          theme.setDataProxyMode(DataProxyMode.direct);
                          close();
                        },
                      ),
                      const Padding(
                        padding: EdgeInsets.fromLTRB(14, 14, 14, 4),
                        child: Text('手动选择线路', style: TextStyle(fontSize: 13, color: Colors.white54)),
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
                          'jsDelivr ${statusOf(GithubProxy.jsDelivrRoute.id)}，自动模式下用于版本、字体等小文件',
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
        );
      },
    );
  }
}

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

  /// 只滚动色点横行本身，把选中/聚焦色点带到可见区居中。
  /// 不能用 Scrollable.ensureVisible：它会连带滚动所有祖先滚动区，
  /// 竖屏进入设置页时就会把整页滚到主题色所在的中间位置。
  void _ensureVisible(String id, {required bool animate}) {
    if (!mounted || !_scrollController.hasClients) return;
    final index = AppTheme.colors.indexWhere((c) => c.id == id);
    if (index < 0) return;
    final position = _scrollController.position;
    // 与下方 ListView 的 padding / 色点尺寸 / 间距保持一致。
    final dotSize = widget.remoteFocus ? 42.0 : 38.0;
    final center = 4 + index * (dotSize + 12) + dotSize / 2;
    final target = (center - position.viewportDimension / 2).clamp(0.0, position.maxScrollExtent);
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
              const Expanded(
                child: Text('主题色', style: TextStyle(fontSize: 16, color: Colors.white)),
              ),
              Text(selected.name, style: const TextStyle(fontSize: 15, color: Colors.white70)),
              const SizedBox(width: 4),
            ],
          ),
          const SizedBox(height: 14),
          Padding(
            padding: const EdgeInsets.only(left: 54),
            child: SizedBox(
              height: 56,
              child: ListView.separated(
                controller: _scrollController,
                scrollDirection: Axis.horizontal,
                physics: const BouncingScrollPhysics(),
                clipBehavior: Clip.none,
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 7),
                itemCount: AppTheme.colors.length,
                separatorBuilder: (_, _) => const SizedBox(width: 12),
                itemBuilder: (context, index) {
                  final color = AppTheme.colors[index];
                  return _ThemeColorDot(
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
        ],
      ),
    );
  }
}

/// 单个主题色点：实心档填充（白勾可读），选中白描边+打勾，
/// 遥控聚焦时白圈放大，和设置行焦点语言一致。
class _ThemeColorDot extends StatelessWidget {
  final AppThemeColor color;
  final bool selected;
  final bool remoteFocus;
  final VoidCallback onSelect;
  final VoidCallback? onFocus;

  const _ThemeColorDot({required this.color, required this.selected, required this.remoteFocus, required this.onSelect, this.onFocus});

  @override
  Widget build(BuildContext context) {
    Widget dot(bool focused, bool pressed) {
      final size = remoteFocus ? 42.0 : 38.0;
      return AnimatedScale(
        scale: pressed ? 0.92 : (focused ? 1.15 : 1.0),
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOutCubic,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          width: size,
          height: size,
          decoration: BoxDecoration(
            color: color.bright,
            shape: BoxShape.circle,
            border: Border.all(color: focused || selected ? Colors.white : Colors.white24, width: focused ? 3 : (selected ? 2.5 : 1)),
            boxShadow: focused ? [BoxShadow(color: color.accent.withValues(alpha: 0.55), blurRadius: 14)] : null,
          ),
          child: selected ? const Icon(Icons.check, size: 22, color: Colors.white) : null,
        ),
      );
    }

    final semantics = Semantics(
      button: true,
      selected: selected,
      label: '主题色 ${color.name}',
      child: Tooltip(message: color.name, child: dot(false, false)),
    );
    if (!remoteFocus) {
      return InkWell(onTap: onSelect, canRequestFocus: false, customBorder: const CircleBorder(), child: semantics);
    }
    return DpadFocusable(
      semanticLabel: '主题色 ${color.name}',
      tapToSelect: false,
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
