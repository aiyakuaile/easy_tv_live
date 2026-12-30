import 'package:dpad/dpad.dart';
import 'package:flutter/scheduler.dart' show SchedulerPhase;

import '../widget/ambient_background.dart';
import '../widget/app_focusable.dart';
import '../widget/icon_label.dart';

import 'package:easy_tv_live/router_keys.dart';
import 'package:easy_tv_live/util/app_theme.dart';
import 'package:easy_tv_live/util/app_version.dart';
import 'package:easy_tv_live/setting/reward_page.dart';
import 'package:easy_tv_live/setting/phone_assist_page.dart';
import 'package:easy_tv_live/setting/setting_remote.dart';
import 'package:easy_tv_live/setting/setting_font_page.dart';
import 'package:easy_tv_live/setting/subscribe_page.dart';
import 'package:easy_tv_live/util/ad_slice_filter_util.dart';
import 'package:easy_tv_live/util/env_util.dart';
import 'package:easy_tv_live/util/focus_sound_util.dart';
import 'package:easy_tv_live/util/github_proxy.dart';
import 'package:easy_tv_live/tv/tv_appreciate_page.dart';
import 'package:easy_tv_live/util/check_version_util.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../ai/ai_config.dart';
import '../ai/ai_overlay_controller.dart';
import '../ai/ai_setting_page.dart';
import '../generated/l10n.dart';
import '../widget/app_toast.dart';
import '../widget/adaptive_sub_page.dart';
import '../provider/theme_provider.dart';
import '../sync/play_sync.dart';
import '../sync/play_sync_page.dart';
import '../sync/play_sync_receiver_page.dart';

/// 通用设置页（全端唯一设置页）：按功能分组，一份分组定义三端共用。
///
/// 布局按形态自适应，不丢任何行：
/// - 手机竖屏：沉浸式可伸缩头部（logo 打底 + 主题色渐变）+ 分组卡片
///   单列，纯触摸；主页入口在头部右上角 GitHub 图标，赞赏与订阅管理
///   在首组「关于应用」；
/// - 横屏（不论宽度）/ 安卓 TV / 桌面宽窗口：始终双栏，左栏返回栏固定
///   （右侧扫一扫 / GitHub 主页图标），无 logo 头部；赞赏/订阅管理/
///   远程配置与分组导航同在一个滚动列表、同一套条目样式；右栏显示选中组，
///   桌面端默认选中左栏第一项「赞赏榜」，选中上述入口时右栏内嵌对应页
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
  /// 打开即定位订阅管理：双栏左栏选中「订阅管理」、右栏显示订阅页；
  /// 单列在其上 push 订阅页，返回回到设置。无订阅空首页添加按钮用。
  final bool openSubscriptionManagement;

  const SettingPage({super.key, this.openSubscriptionManagement = false});

  @override
  State<SettingPage> createState() => _SettingPageState();
}

class _SettingPageState extends State<SettingPage> {
  /// 双栏内容总宽上限：大屏 / TV / 桌面宽窗口居中显示，两侧留白，
  /// 避免导航与设置行被拉得过宽、视线移动距离过长。
  static const double _twoPaneMaxWidth = 1180;

  VersionEntity? _latestVersionEntity = CheckVersionUtil.latestVersionEntity;

  double? _aiFloatingSizeDraft;

  /// 双栏形态当前选中的分组下标。
  int _selectedGroupIndex = 0;

  /// 双栏右栏当前内嵌的左栏入口页（赞赏/订阅管理/远程配置）；
  /// null 表示右栏显示选中分组。选中入口不 push 新页，右栏直接切换，
  /// 返回或再选分组切回分组内容。
  /// 各端双栏（横屏 / TV / 桌面 / 平板宽窗口）统一默认选中左栏
  /// 第一项「赞赏」，不落到第一个分组「外观」；竖屏单列不读此值。
  late _SidePage? _sidePage = widget.openSubscriptionManagement ? _SidePage.subscription : _SidePage.donate;

  /// 当前内嵌页是否为进入设置时的默认选中（默认赞赏）：
  /// 决定 TV 初始 autofocus 落在赞赏项而非「外观」分组。
  late bool _sidePageIsDefault = !widget.openSubscriptionManagement;

  /// 左栏初始 autofocus 只在进页首帧有效，之后立即关闭。
  /// 若常驻：选中订阅管理后 _sidePageIsDefault 变 false，「外观」
  /// 条目的 autofocus 随之变 true，源设置弹窗关闭、焦点域恢复时
  /// 它会重新抢焦，其 onFocus 又把右栏切到外观，闪一下才回订阅管理。
  bool _initialNavAutofocus = true;

  /// 左栏分组聚焦预览的分组下标（null 表示无预览，右栏显示当前选中页）。
  /// 预览与选中分离：聚焦分组只预览右栏，不改 [_sidePage] /
  /// [_selectedGroupIndex]。弹窗关闭、焦点恢复时焦点可能瞬时落到
  /// 「外观」再回订阅管理，旧写法 onFocus 直接 _selectGroup 会把
  /// 选中页永久切成外观、内容区也停在外观；现在瞬时聚焦只产生
  /// 预览，焦点回到订阅管理（其聚焦预览即该页）即恢复原页。
  /// 确认键选中、或右移进入内容区，才把预览提交为选中。
  int? _previewGroupIndex;

  /// 左栏入口页聚焦预览的页面（null 表示无预览）。与分组预览同一
  /// 规则：赞赏/订阅管理/手机协助/远程配置聚焦即在右栏显示，
  /// 不再要按确认才切；预览不改 [_sidePage]，确认键选中、或右移
  /// 进入内容区，才提交为选中。两者至多一个非空。
  _SidePage? _previewSidePage;

  /// 右栏已访问过的页面 key（分组 / 入口页）：懒保活——首次显示才
  /// 构建，之后切走只 Offstage 隐藏、不销毁 State。旧写法右栏靠
  /// AnimatedSwitcher 切页，左栏聚焦分组预览、切其它入口页都会把
  /// 当前页销毁，焦点回来重建、initState 重跑，赞赏/订阅等
  /// 所有右栏页都会重新发请求。保活后切页不重建、不重请求，
  /// 滚动位置也保留；未访问的页不构建，进设置不会预发全部请求。
  final Set<String> _visitedRightPanes = {};

  /// 焦点当前是否在右栏内容区。返回键按焦点所在栏分层：
  /// 左栏（导航/返回栏）按返回直接退出设置；右栏按返回只把
  /// 焦点送回左栏当前项，不退出、也不切到上一个选中项。
  bool _focusInContent = false;

  /// 左栏各条目的焦点节点（key：side-<页名> / group-<下标>），
  /// 右栏返回时显式落回当前显示页对应的左栏条目。
  final Map<String, FocusNode> _navFocusNodes = {};

  FocusNode _navFocusNode(String key) => _navFocusNodes.putIfAbsent(key, () => FocusNode(debugLabel: 'setting-nav-$key'));

  /// TV 显式落焦左栏初始项：autofocus 只在焦点域无焦点时生效，
  /// 从首页按钮 push 进来时旧按钮仍持有焦点，autofocus 被忽略，
  /// 飞移高亮残留在旧按钮位置。首帧主动 requestFocus；转场
  /// 动画结束再兜底一次——转场期间后台首页重建/卸载可能把
  /// 焦点抢走或让首帧落焦失效，只在焦点不在本页时才补，
  /// 不打断用户已移动的焦点。
  void _focusInitialNavItem({bool onlyIfFocusOutsidePage = false}) {
    if (!mounted || !EnvUtil.isTV()) return;
    final node = _navFocusNode(widget.openSubscriptionManagement ? 'side-subscription' : 'side-donate');
    if (node.hasFocus) return;
    if (onlyIfFocusOutsidePage) {
      final primaryContext = FocusManager.instance.primaryFocus?.context;
      var insidePage = false;
      primaryContext?.visitAncestorElements((element) {
        if (identical(element, context)) insidePage = true;
        return !insidePage;
      });
      if (insidePage) return;
    }
    node.requestFocus();
  }

  Animation<double>? _routeAnimation;
  void _onRouteAnimationStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed) {
      _focusInitialNavItem(onlyIfFocusOutsidePage: true);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final animation = ModalRoute.of(context)?.animation;
    if (!identical(animation, _routeAnimation)) {
      _routeAnimation?.removeStatusListener(_onRouteAnimationStatus);
      _routeAnimation = animation;
      _routeAnimation?.addStatusListener(_onRouteAnimationStatus);
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _focusInitialNavItem();
      if (_initialNavAutofocus) {
        setState(() => _initialNavAutofocus = false);
      }
      // 单列无左栏：定位订阅管理即在其上 push 订阅页，返回回设置。
      if (widget.openSubscriptionManagement) {
        final size = MediaQuery.sizeOf(context);
        final twoPane = EnvUtil.isTV() || size.width > size.height || size.width >= 840;
        if (!twoPane) _openSubscriptionManagement(context);
      }
    });
  }

  /// 左栏分组导航自己的滚动控制器：只有导航列表滚动，
  /// 返回栏在滚动区之外固定，不随导航滚动。
  final ScrollController _sideNavScrollController = ScrollController();

  @override
  void dispose() {
    _routeAnimation?.removeStatusListener(_onRouteAnimationStatus);
    _sideNavScrollController.dispose();
    for (final node in _navFocusNodes.values) {
      node.dispose();
    }
    super.dispose();
  }

  void _selectGroup(int index) {
    if (_selectedGroupIndex == index && _sidePage == null && _previewGroupIndex == null && _previewSidePage == null) return;
    setState(() {
      _selectedGroupIndex = index;
      _sidePage = null;
      _sidePageIsDefault = false;
      _previewGroupIndex = null;
      _previewSidePage = null;
    });
  }

  void _selectSidePage(_SidePage page) {
    if (_sidePage == page && _previewGroupIndex == null && _previewSidePage == null) return;
    setState(() {
      _sidePage = page;
      _sidePageIsDefault = false;
      _previewGroupIndex = null;
      _previewSidePage = null;
    });
  }

  /// 分组聚焦只预览，不改变当前选中页（见 [_previewGroupIndex]）。
  void _previewGroup(int index) {
    final preview = (_sidePage == null && _selectedGroupIndex == index) ? null : index;
    if (_previewGroupIndex == preview && _previewSidePage == null) return;
    setState(() {
      _previewGroupIndex = preview;
      _previewSidePage = null;
    });
  }

  /// 入口页聚焦只预览，与分组同一规则：聚焦即显示，不等确认。
  void _previewSide(_SidePage page) {
    final preview = _sidePage == page ? null : page;
    if (_previewSidePage == preview && _previewGroupIndex == null) return;
    setState(() {
      _previewSidePage = preview;
      _previewGroupIndex = null;
    });
  }

  void _setFocusInContent(bool value) {
    if (_focusInContent == value) return;
    final phase = WidgetsBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.idle || phase == SchedulerPhase.postFrameCallbacks) {
      // 同步更新 PopScope，避免刚进右栏就按返回时仍按左栏退出。
      setState(() => _focusInContent = value);
    } else {
      // 焦点回调可能发生在 build 期，延后一帧再更新。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _focusInContent != value) {
          setState(() => _focusInContent = value);
        }
      });
    }
  }

  /// 右栏按返回：焦点回左栏当前显示页对应的条目（预览优先，
  /// 与右栏画面、左栏选中态三者一致），不切页、不退出。
  void _focusCurrentNavItem() {
    final key = _previewGroupIndex != null
        ? 'group-$_previewGroupIndex'
        : _previewSidePage != null
        ? 'side-${_previewSidePage!.name}'
        : _sidePage != null
        ? 'side-${_sidePage!.name}'
        : 'group-$_selectedGroupIndex';
    final node = _navFocusNodes[key];
    if (node == null) return;
    node.requestFocus();
    final nodeContext = node.context;
    if (nodeContext != null) {
      Scrollable.ensureVisible(nodeContext, alignment: 0.5, duration: const Duration(milliseconds: 200), curve: Curves.easeOutCubic);
    }
  }

  /// 焦点回到返回栏：清掉预览，右栏恢复当前选中页。
  void _clearPreview() {
    if (_previewGroupIndex == null && _previewSidePage == null) return;
    setState(() {
      _previewGroupIndex = null;
      _previewSidePage = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.watch<ThemeProvider>();
    final size = MediaQuery.sizeOf(context);
    // 双栏条件：安卓 TV、任意横屏、或桌面/平板宽窗口；只有竖屏窄窗口单列。
    final landscape = size.width > size.height;
    final twoPane = EnvUtil.isTV() || landscape || size.width >= 840;
    // 扫一扫是手机端操作，放页面右上角；订阅管理各端都有。
    final showMobileEntries = EnvUtil.isMobile && !EnvUtil.isTV();
    // 焦点语言只给 TV（dpad 遥控）：不设 autofocus、不做聚焦预览；
    // 桌面靠鼠标悬停 + 点击，手机/平板纯触摸点选。
    final focusable = EnvUtil.isTV();
    // 双栏时赞赏/订阅管理/远程配置在左栏滚动列表、主页抽到返回栏右侧 GitHub
    // 图标，分组里不再重复（「关于应用」组随之只在单列出现）。
    // 手机竖屏（单列且非 TV 的移动端）：外观组字体抽成一行 push 子页；
    // 横屏/TV/桌面（含桌面窄窗口单列）保持字体内嵌外观组不变。
    final phonePortrait = !twoPane && EnvUtil.isMobile && !EnvUtil.isTV();
    final groups = _buildGroups(context, theme, remoteFocus: focusable, twoPane: twoPane, phonePortrait: phonePortrait);

    if (!twoPane) {
      return Scaffold(
        backgroundColor: Colors.black,
        body: AmbientBackground(
          child: CustomScrollView(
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
                        decoration: BoxDecoration(
                          color: const Color(0xFF0B0D12).withValues(alpha: 0.55),
                          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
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
        ),
      );
    }

    return PopScope(
      // 返回按焦点所在栏分层：左栏直接退出设置；右栏只回左栏当前项。
      // 不再按旧选中页拦截返回（旧写法会先切回上一个分组，
      // 表现为按返回没退出、还跳回上一个左栏选中项）。
      canPop: !_focusInContent,
      onPopInvokedWithResult: (didPop, _) {
        // V仔全屏展开时这次返回先收悬浮窗，设置页不连带动作。
        if (AiAssistantOverlay.instance.isOpen) return;
        // 上面还压着弹窗（如源设置）时，这次返回是关弹窗的。
        if (didPop || ModalRoute.of(context)?.isCurrent != true) return;
        if (_focusInContent) _focusCurrentNavItem();
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: AmbientBackground(
          child: SafeArea(
            left: !landscape,
            right: !landscape,
            top: !landscape,
            bottom: !landscape,
            child: LayoutBuilder(
              builder: (context, constraints) {
                // 桌面窗口铺满（键鼠操作，居中留空浪费宽度）；
                // TV/手机横屏保持限宽居中，遥控/触摸视线集中。
                final isDesktop = !EnvUtil.isMobile && !EnvUtil.isTV();
                final contentWidth = isDesktop || constraints.maxWidth < _twoPaneMaxWidth ? constraints.maxWidth : _twoPaneMaxWidth;
                return Center(
                  child: SizedBox(
                    width: contentWidth,
                    height: constraints.maxHeight,
                    child: _buildTwoPane(
                      groups,
                      Size(contentWidth, constraints.maxHeight),
                      showScan: showMobileEntries,
                      focusable: focusable,
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  /// 扫一扫（仅手机，设置页右上角入口）：播放同步码（?tab=sync）走连接
  /// 流程进同步页；旧协助码走原订阅管理页流程不变。
  Future<void> _openScan(BuildContext context) async {
    final navigator = Navigator.of(context);
    final res = await navigator.pushNamed(RouterKeys.settingQrScan);
    if (!context.mounted || res == null || res == '') return;
    final content = res.toString();
    if (PlaySyncController.isSyncQr(content)) {
      final address = PlaySyncController.addressFromQr(content);
      if (address != null && await PlaySyncController.instance.connect(address) && context.mounted) {
        await PlaySyncPage.open(context);
      }
      return;
    }
    final uri = Uri.parse(content);
    await navigator.push(
      MaterialPageRoute(
        settings: const RouteSettings(name: RouterKeys.setting),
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
        settings: const RouteSettings(name: RouterKeys.setting),
        builder: (_) => AdaptiveSubPage(child: SubScribePage(isTV: EnvUtil.isTV())),
      ),
    );
  }

  /// 全部分组定义（顺序即展示顺序，竖屏与横屏完全一致）：
  /// 行不设 autofocus——双栏初始焦点落左栏
  /// 第一个分组导航，右栏行不能抢焦点。
  /// 字体设置入口（仅手机竖屏 push）：字号/字体列表都在子页里。
  void _openFontSettings(BuildContext context) {
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AdaptiveSubPage(child: SettingFontPage())));
  }

  /// 模型配置入口（非 TV）：回来刷新分组副标题的配置状态。
  Future<void> _openAiSettings(BuildContext context) async {
    // 模型配置页背景铺满全屏，仅内容限宽居中，不走 AdaptiveSubPage 面板约束。
    await Navigator.of(context).push(MaterialPageRoute(fullscreenDialog: true, builder: (_) => const AiSettingPage()));
    if (mounted) setState(() {});
  }

  /// 「显示 V仔」开关：开启只校验 AI 模型配置。语音识别
  /// 是可选的，没配置时展开后走打字输入，不挡开启。
  Future<void> _toggleShowVzai(bool zh) async {
    final config = AiConfig.loadSync();
    if (config.floatingEnabled) {
      await AiConfig.setFloatingEnabled(false);
      if (mounted) setState(() {});
      return;
    }
    if (!config.isReady) {
      AppToast.show(zh ? '请先在模型配置中完成 AI 模型配置' : 'Finish AI model setup in Model Settings first');
      return;
    }
    await AiConfig.setFloatingEnabled(true);
    if (mounted) setState(() {});
  }

  List<_SettingGroupDef> _buildGroups(
    BuildContext context,
    ThemeProvider theme, {
    required bool remoteFocus,
    required bool twoPane,
    required bool phonePortrait,
  }) {
    // AI 文案走中英双语小 helper，不进 arb（与 AI 页同一套路）。
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    String t(String zhText, String enText) => zh ? zhText : enText;
    final aiConfig = AiConfig.loadSync();
    return [
      // 双栏时赞赏/订阅管理在左栏滚动列表、主页在返回栏右侧 GitHub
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
        // 外观与字体合成一页：主题色之后直接接字号/字体两组，
        // 左栏不再单设字体项。仅手机竖屏例外：主题色留外层，
        // 字体抽成一行（当前字体名 + 箭头），点击 push 字体子页。
        footer: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _ThemeColorPicker(
              remoteFocus: remoteFocus,
              selectedId: theme.themeColorId,
              onSelect: (id) {
                final theme = context.read<ThemeProvider>();
                theme.setThemeColor(id);
              },
            ),
            const Divider(height: 1, thickness: 1, indent: 70, endIndent: 12, color: Color(0xFF232830)),
            if (phonePortrait)
              _SettingRowView(
                remoteFocus: false,
                row: _SettingRow(
                  icon: Icons.font_download_outlined,
                  title: S.current.setFont,
                  trailing: _ValueTrailing(
                    label: theme.fontDisplayName.isNotEmpty
                        ? theme.fontDisplayName
                        : theme.fontFamily == 'system'
                        ? S.current.defaultText
                        : theme.fontFamily,
                  ),
                  onTap: () {
                    _openFontSettings(context);
                  },
                ),
              )
            else ...[
              const SizedBox(height: 16),
              const SettingFontPage(inline: true),
            ],
          ],
        ),
        rows: [
          // 焦点音效只在 TV 有（遥控焦点 tick/撞边音），非 TV 不出现此行。
          if (EnvUtil.isTV())
            _SettingRow(
              icon: Icons.volume_up_outlined,
              title: S.current.setFocusSound,
              subtitle: S.current.setFocusSoundSubtitle,
              trailing: _ValueTrailing(label: _focusSoundLevelLabel(FocusSoundUtil.level)),
              onTap: () => _showFocusSoundDialog(context),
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
          // 广告切片过滤全端同一行：整行点击/确认切换，开关不单独
          // 占焦点；切换后对新播放生效。
          _SettingRow(
            icon: Icons.content_cut_outlined,
            title: S.current.setAdSliceFilter,
            subtitle: S.current.setAdSliceFilterSubtitle,
            trailing: _SettingSwitch(value: AdSliceFilterUtil.enabled),
            onTap: () {
              setState(() => AdSliceFilterUtil.setEnabled(!AdSliceFilterUtil.enabled));
            },
          ),
          // 双栏时远程配置在左栏滚动列表、右栏内嵌；单列保留此行 push。
          if (!twoPane)
            _SettingRow(
              icon: Icons.settings_remote_outlined,
              title: S.current.setRemoteConfig,
              onTap: () {
                Navigator.pushNamed(context, RouterKeys.settingRemote);
              },
            ),
          // 手机协助仅 TV：单列时在此 push 打开，双栏时在左栏内嵌。
          if (!twoPane && EnvUtil.isTV())
            _SettingRow(
              icon: Icons.phone_android_outlined,
              title: S.current.setPhoneAssist,
              onTap: () {
                Navigator.of(context).push(MaterialPageRoute(builder: (_) => AdaptiveSubPage(child: const PhoneAssistPage())));
              },
            ),
          // 播放同步仅手机：连接电视/桌面，状态在行尾实时显示。
          if (PlaySyncForm.isPhone)
            _SettingRow(
              icon: Icons.connected_tv_outlined,
              title: '播放同步',
              subtitle: '连接电视/桌面，播放同步过去',
              trailing: ValueListenableBuilder<PlaySyncState>(
                valueListenable: PlaySyncController.instance.state,
                builder: (context, state, _) => _ValueTrailing(
                  label: state.connected ? '已连接' : '未连接',
                ),
              ),
              onTap: () => PlaySyncPage.open(context),
            ),
          // 桌面互联单列入口：双栏时在左栏内嵌（见 _SidePage.playSync）。
          if (!twoPane && PlaySyncForm.isDesktop)
            _SettingRow(
              icon: Icons.hub_outlined,
              title: '互联',
              subtitle: '开启后手机可扫码连接，播放同步到本机',
              onTap: () {
                Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => AdaptiveSubPage(child: const PlaySyncReceiverPage())),
                );
              },
            ),
          _SettingRow(
            icon: Icons.hub_outlined,
            title: S.current.setDataProxy,
            subtitle: S.current.setDataProxySubtitle,
            trailing: _ValueTrailing(
              label: switch (theme.dataProxyMode) {
                DataProxyMode.off => S.current.setDirect,
                DataProxyMode.auto => S.current.setAuto,
              },
            ),
            onTap: () {
              _showProxyDialog(context);
            },
          ),
        ],
      ),
      // AI助手仅非 TV：V仔入口只能从悬浮窗进，这里控制显示开关
      // （开启只校验 AI 模型配置，语音识别可选）、悬浮大小、
      // 语音唤醒与模型配置。
      if (!EnvUtil.isTV())
        _SettingGroupDef(
          title: t('AI助手', 'AI Assistant'),
          icon: Icons.auto_awesome_outlined,
          rows: [
            _SettingRow(
              icon: Icons.smart_toy_outlined,
              title: t('显示 V仔', 'Show V仔'),
              subtitle: aiConfig.floatingEnabled
                  ? t('悬浮在任意页面，点它开始对话', 'Floating on every page, tap to talk')
                  : t('开启后悬浮在任意页面，点它开始对话', 'Floats on every page once enabled'),
              trailing: _SettingSwitch(value: aiConfig.floatingEnabled),
              onTap: () => _toggleShowVzai(zh),
            ),
            if (aiConfig.floatingEnabled)
              _SettingRow(
                icon: Icons.open_in_full_outlined,
                title: t('V仔大小', 'V仔 Size'),
                subtitle: t('悬浮按钮大小', 'Floating button size'),
                trailing: SizedBox(
                  width: 180,
                  child: Slider(
                    value: (_aiFloatingSizeDraft ?? aiConfig.floatingSize).clamp(AiConfig.minFloatingSize, AiConfig.maxFloatingSize),
                    min: AiConfig.minFloatingSize,
                    max: AiConfig.maxFloatingSize,
                    divisions: 12,
                    activeColor: AppTheme.bright,
                    onChanged: (v) {
                      setState(() => _aiFloatingSizeDraft = v);
                      AiConfig.setFloatingSize(v);
                    },
                  ),
                ),
                onTap: () {},
              ),
            _SettingRow(
              icon: Icons.mic_outlined,
              title: t('开启语音唤醒', 'Voice Wake-up'),
              subtitle: t('显示 V仔后，前台任意页面说「你好V仔」唤醒对话', 'With V仔 shown, say "你好V仔" on any page'),
              trailing: _SettingSwitch(value: aiConfig.wakeEnabled),
              onTap: () async {
                await AiConfig.setWakeEnabled(!aiConfig.wakeEnabled);
                if (mounted) setState(() {});
              },
            ),
            _SettingRow(
              icon: Icons.tune_outlined,
              title: t('模型配置', 'Model Settings'),
              subtitle: aiConfig.isReady
                  ? t('已配置 ${AiConfig.templateById(aiConfig.providerId).name} · ${aiConfig.model}', 'Configured · ${aiConfig.model}')
                  : t('服务商、API Key、模型、语音识别与联网找源', 'Provider, API key, model, speech and online search'),
              onTap: () => _openAiSettings(context),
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
                if (AppVersion.display.isNotEmpty) ...[
                  Text(AppVersion.display, style: const TextStyle(fontSize: 13, color: Colors.white54)),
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
              if (!mounted) return;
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
    ];
  }

  /// 横屏 / 安卓 TV 双栏：左分组导航、右选中组内容。
  ///
  /// 两栏各是一个遥控区域：左栏右移进右栏首行，右栏左移回左栏当前
  /// 选中导航（entry），不会因行位置对齐别的导航而误切分组；左栏内
  /// 上下移动聚焦即切换右栏预览。
  Widget _buildTwoPane(List<_SettingGroupDef> groups, Size size, {required bool showScan, required bool focusable}) {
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
    // 右栏显示：聚焦预览优先（分组或入口页，至多一个），
    // 无预览时显示当前选中页。左栏所有条目聚焦即显示，规则统一。
    final previewIndex = _previewGroupIndex?.clamp(0, groups.length - 1);
    final displaySidePage = _previewSidePage ?? _sidePage;
    final showGroup = previewIndex != null || displaySidePage == null;
    final contentGroupIndex = previewIndex ?? selectedIndex;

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
                decoration: BoxDecoration(
                  color: const Color(0xFF11151B).withValues(alpha: 0.42),
                  border: Border(right: BorderSide(color: const Color(0xFF232830).withValues(alpha: 0.7))),
                ),
                child: _buildSideNavigation(
                  groups,
                  selectedIndex: selectedIndex,
                  compact: compact,
                  navPadding: navPadding,
                  showScan: showScan,
                  focusable: focusable,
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
                // 右移进入内容区即提交预览为选中（分组或入口页），
                // 左移回左栏时入口落点（entry）随之指向该条目，
                // 不再跳回旧选中页。
                onFocusChange: (focused) {
                  _setFocusInContent(focused);
                  if (!focused) return;
                  final previewGroup = _previewGroupIndex;
                  final previewSide = _previewSidePage;
                  if (previewGroup == null && previewSide == null) return;
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (!mounted) return;
                    if (previewGroup != null && _previewGroupIndex == previewGroup) {
                      _selectGroup(previewGroup);
                    } else if (previewSide != null && _previewSidePage == previewSide) {
                      _selectSidePage(previewSide);
                    }
                  });
                },
                child: _buildRightPanes(
                  groups,
                  contentGroupIndex: contentGroupIndex,
                  showGroup: showGroup,
                  displaySidePage: displaySidePage,
                  contentPadding: contentPadding,
                  compact: compact,
                  focusable: focusable,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  /// 右栏保活栈：所有已访问页面都在树里，只有当前页可见/可聚焦，
  /// 其余 Offstage + ExcludeFocus + IgnorePointer + TickerMode 关闭
  /// （不占焦点、不响应点按、不跑动画，State 与滚动位置保留）。
  /// 切换只改可见性，不销毁重建，initState 不重跑、不重复请求。
  Widget _buildRightPanes(
    List<_SettingGroupDef> groups, {
    required int contentGroupIndex,
    required bool showGroup,
    required _SidePage? displaySidePage,
    required double contentPadding,
    required bool compact,
    required bool focusable,
  }) {
    final currentKey = showGroup ? 'group-$contentGroupIndex' : 'side-${displaySidePage!.name}';
    // 懒构建：当前页首次显示才加入保活栈（build 内只登记 key、
    // 不 setState，本帧随即按登记结果构建该页）。
    _visitedRightPanes.add(currentKey);
    final topPadding = compact ? 20.0 : 36.0;
    return Stack(
      fit: StackFit.expand,
      children: [
        for (var i = 0; i < groups.length; i++)
          _keepAlivePane(
            paneKey: 'group-$i',
            active: currentKey == 'group-$i',
            child: ListView(
              primary: false,
              padding: EdgeInsets.fromLTRB(contentPadding, topPadding, contentPadding, 36),
              children: [_SettingGroup(group: groups[i], remoteFocus: focusable, flat: true)],
            ),
          ),
        for (final page in _SidePage.values)
          _keepAlivePane(
            paneKey: 'side-${page.name}',
            active: currentKey == 'side-${page.name}',
            // 内嵌页与分组页同一套边距：各页只出小标题头 + 平铺内容，
            // 不再自带大标题栏 / 特殊卡片，避免右栏切换时风格突兀。
            child: Padding(padding: EdgeInsets.fromLTRB(contentPadding, topPadding, contentPadding, 36), child: _buildSidePage(page)),
          ),
      ],
    );
  }

  Widget _keepAlivePane({required String paneKey, required bool active, required Widget child}) {
    return Positioned.fill(
      key: ValueKey(paneKey),
      child: Offstage(
        offstage: !active,
        child: ExcludeFocus(
          excluding: !active,
          child: IgnorePointer(
            ignoring: !active,
            child: TickerMode(
              enabled: active,
              // 切入淡入 + 轻微右滑（原 AnimatedSwitcher 的过渡）；
              // 隐藏页动画停在起点，切回时重新播入场。
              child: AnimatedOpacity(
                opacity: active ? 1 : 0,
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeOutCubic,
                child: AnimatedSlide(
                  offset: active ? Offset.zero : const Offset(0.02, 0),
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.easeOutCubic,
                  child: _visitedRightPanes.contains(paneKey) ? child : const SizedBox.shrink(),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 右栏内嵌的左栏入口页：不 push 新页，直接占右栏内容区；
  /// 各页 embedded 模式不显示返回键，标题栏作内容区头。
  Widget _buildSidePage(_SidePage page) {
    return switch (page) {
      _SidePage.donate => EnvUtil.isTV() ? const TvAppreciatePage(embedded: true) : const RewardPage(embedded: true),
      _SidePage.subscription => SubScribePage(isTV: EnvUtil.isTV(), embedded: true),
      _SidePage.remote => const SettingRemote(embedded: true),
      _SidePage.phoneAssist => const PhoneAssistPage(embedded: true),
      _SidePage.playSync => const PlaySyncReceiverPage(embedded: true),
    };
  }

  /// 双栏左栏导航：等价于 Material 3 的 extended NavigationRail
  /// （固定 leading + 可滚动 destinations），但保留自定义实现——
  /// 官方 NavigationRail 的 destination 只有点选回调、没有聚焦回调，
  /// 无法做「遥控聚焦即预览右栏」，也接不进 dpad 的区域入口/边缘
  /// 行为；NavigationDrawer 的 children 整体在一个 ListView 里，
  /// 头部会随滚动。结构按分栏规范：返回栏固定在滚动区之外，
  /// 只有分组导航列表滚动，初始焦点落首组也不会把左栏滚离起始点。
  Widget _buildSideNavigation(
    List<_SettingGroupDef> groups, {
    required int selectedIndex,
    required bool compact,
    required double navPadding,
    required bool showScan,
    required bool focusable,
  }) {
    return DpadRegion(
      debugLabel: 'setting-nav',
      enter: DpadEnterBehavior.entry,
      leftEdge: DpadEdgeBehavior.stop,
      rightEdge: DpadEdgeBehavior.leave,
      verticalEdge: DpadEdgeBehavior.stop,
      onFocusChange: (focused) {
        if (focused) _setFocusInContent(false);
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 固定区：只有返回栏，不在任何滚动容器内（无 logo 头部）。
          Padding(
            key: const ValueKey('setting-side-fixed-header'),
            padding: EdgeInsets.fromLTRB(navPadding, compact ? 16 : 28, navPadding, compact ? 10 : 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // 返回栏：返回在左，扫一扫 / GitHub 图标在右。
                // 小横屏左栏窄且扫码也在场时返回只留图标，三颗按钮同尺寸
                // 排一行不溢出；其余情况返回整行可聚焦、文字保留。
                Row(
                  children: [
                    if (compact && showScan) ...[
                      _buildBackButton(compact, iconOnly: true),
                      const Spacer(),
                    ] else
                      Expanded(child: _buildBackButton(compact)),
                    if (showScan) ...[SizedBox(width: compact ? 6 : 8), _buildScanButton(compact ? 42 : 48)],
                    // TV 无浏览器跳转场景，不展示 GitHub 主页入口。
                    if (!EnvUtil.isTV()) ...[SizedBox(width: compact ? 6 : 8), _buildGithubButton(compact ? (showScan ? 42 : 44) : 48)],
                    if (AppVersion.display.isNotEmpty) ...[
                      const SizedBox(width: 8),
                      Text(AppVersion.display, style: const TextStyle(fontSize: 12, color: Colors.white38)),
                    ],
                  ],
                ),
              ],
            ),
          ),
          // 滚动区：赞赏/订阅管理/远程配置与分组导航同在一个列表一起滚动，
          // 条目同一样式；只有返回栏固定。所有条目统一聚焦即在右栏显示
          // （预览），确认或右移进内容区才提交选中，不 push 新页。
          Expanded(
            child: ListView(
              key: const ValueKey('setting-side-nav-scroll'),
              controller: _sideNavScrollController,
              primary: false,
              padding: EdgeInsets.fromLTRB(navPadding, 0, navPadding, 24),
              children: [
                _SideNavItem(
                  icon: Icons.card_giftcard_outlined,
                  title: EnvUtil.isTV() ? S.current.setScanToDonate : S.current.setDonateList,
                  compact: compact,
                  selected: _previewGroupIndex == null && (_previewSidePage ?? _sidePage) == _SidePage.donate,
                  autofocus: focusable && _initialNavAutofocus && _sidePageIsDefault,
                  onFocus: focusable ? () => _previewSide(_SidePage.donate) : null,
                  focusNode: _navFocusNode('side-donate'),
                  onSelect: () => _selectSidePage(_SidePage.donate),
                ),
                const SizedBox(height: 6),
                _SideNavItem(
                  icon: Icons.subscriptions_outlined,
                  title: S.current.setSubscriptionManagement,
                  compact: compact,
                  selected: _previewGroupIndex == null && (_previewSidePage ?? _sidePage) == _SidePage.subscription,
                  autofocus: focusable && _initialNavAutofocus && widget.openSubscriptionManagement,
                  onFocus: focusable ? () => _previewSide(_SidePage.subscription) : null,
                  focusNode: _navFocusNode('side-subscription'),
                  onSelect: () => _selectSidePage(_SidePage.subscription),
                ),
                // 手机协助仅 TV 有：一个码统一扫码推送与 App 同步。
                if (EnvUtil.isTV()) ...[
                  const SizedBox(height: 6),
                  _SideNavItem(
                    icon: Icons.phone_android_outlined,
                    title: S.current.setPhoneAssist,
                    compact: compact,
                    selected: _previewGroupIndex == null && (_previewSidePage ?? _sidePage) == _SidePage.phoneAssist,
                    onFocus: focusable ? () => _previewSide(_SidePage.phoneAssist) : null,
                    focusNode: _navFocusNode('side-phoneAssist'),
                    onSelect: () => _selectSidePage(_SidePage.phoneAssist),
                  ),
                ],
                // 播放同步接收端：TV 出二维码，桌面互联开关+二维码。
                // 手机双栏（横屏）不出现，手机入口在播放与网络组行。
                if (PlaySyncForm.isReceiver) ...[
                  const SizedBox(height: 6),
                  _SideNavItem(
                    icon: Icons.connected_tv_outlined,
                    title: PlaySyncForm.isDesktop ? '互联' : '播放同步',
                    compact: compact,
                    selected: _previewGroupIndex == null && (_previewSidePage ?? _sidePage) == _SidePage.playSync,
                    onFocus: focusable ? () => _previewSide(_SidePage.playSync) : null,
                    focusNode: _navFocusNode('side-playSync'),
                    onSelect: () => _selectSidePage(_SidePage.playSync),
                  ),
                ],
                const SizedBox(height: 6),
                _SideNavItem(
                  icon: Icons.settings_remote_outlined,
                  title: S.current.setRemoteConfig,
                  compact: compact,
                  selected: _previewGroupIndex == null && (_previewSidePage ?? _sidePage) == _SidePage.remote,
                  onFocus: focusable ? () => _previewSide(_SidePage.remote) : null,
                  focusNode: _navFocusNode('side-remote'),
                  onSelect: () => _selectSidePage(_SidePage.remote),
                ),
                const SizedBox(height: 6),
                for (var i = 0; i < groups.length; i++) ...[
                  if (i > 0) const SizedBox(height: 6),
                  _SideNavItem(
                    title: groups[i].title,
                    icon: groups[i].icon,
                    selected:
                        _previewSidePage == null &&
                        i == (_previewGroupIndex ?? selectedIndex) &&
                        (_previewGroupIndex != null || _sidePage == null),
                    // TV/桌面初始焦点落第一个分组导航，不落返回按钮；
                    // 手机/平板触摸点选，不抢焦点、不做聚焦预览。
                    autofocus: focusable && _initialNavAutofocus && !_sidePageIsDefault && !widget.openSubscriptionManagement && i == 0,
                    compact: compact,
                    onFocus: focusable ? () => _previewGroup(i) : null,
                    focusNode: _navFocusNode('group-$i'),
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
  /// [iconOnly] 时只留箭头图标（小横屏与扫一扫 / GitHub 同排），
  /// 语义与提示仍是「返回」。
  Widget _buildBackButton(bool compact, {bool iconOnly = false}) {
    Widget content(bool focused, bool pressed) {
      return AnimatedScale(
        scale: pressed ? 0.98 : (focused && !EnvUtil.isTV() ? 1.02 : 1.0),
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOutCubic,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          constraints: BoxConstraints(minWidth: iconOnly ? 42 : 0, minHeight: iconOnly ? 42 : (compact ? 44 : 48)),
          padding: EdgeInsets.symmetric(horizontal: iconOnly ? 0 : 12, vertical: 8),
          decoration: BoxDecoration(
            color: focused ? AppTheme.accent.withValues(alpha: 0.16) : Colors.transparent,
            borderRadius: BorderRadius.circular(13),
          ),
          child: Row(
            mainAxisSize: iconOnly ? MainAxisSize.min : MainAxisSize.max,
            mainAxisAlignment: iconOnly ? MainAxisAlignment.center : MainAxisAlignment.start,
            children: [
              Icon(Icons.arrow_back, size: 22, color: focused ? AppTheme.accent : Colors.white70),
              if (!iconOnly) ...[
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
            ],
          ),
        ),
      );
    }

    final button = AppFocusable(
      focusRadius: 13,
      semanticLabel: S.current.setBack,
      onFocusChange: (focused) {
        if (focused) _clearPreview();
      },
      onSelect: () {
        // 返回按钮在左栏：直接退出设置，不先切回上一个选中页。
        // 用 pop 而非 maybePop，避免右栏焦点状态下 PopScope 拦截。
        Navigator.of(context).pop();
      },
      builder: (context, state, child) => content(state.focused, state.pressed),
      child: content(false, false),
    );
    return iconOnly ? Tooltip(message: S.current.setBack, child: button) : button;
  }

  /// 返回栏右侧扫一扫（仅手机）：与 GitHub 同尺寸方形图标按钮，可遥控聚焦。
  Widget _buildScanButton(double size) {
    Widget content(bool focused, bool pressed) {
      return AnimatedScale(
        scale: pressed ? 0.94 : (focused && !EnvUtil.isTV() ? 1.05 : 1.0),
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOutCubic,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          width: size,
          height: size,
          decoration: BoxDecoration(
            color: focused ? AppTheme.accent.withValues(alpha: 0.16) : Colors.white.withValues(alpha: 0.05),
            borderRadius: BorderRadius.circular(13),
          ),
          child: Center(child: _ScanIcon(size: 22, color: focused ? AppTheme.accent : Colors.white)),
        ),
      );
    }

    return Tooltip(
      message: S.current.setScan,
      child: AppFocusable(
        focusRadius: 13,
        semanticLabel: S.current.setScan,
        onSelect: () => _openScan(context),
        builder: (context, state, child) => content(state.focused, state.pressed),
        child: content(false, false),
      ),
    );
  }

  /// 返回栏右侧的 GitHub 主页图标：与扫一扫同尺寸方形图标按钮，
  /// 可遥控聚焦，确认打开项目主页。
  Widget _buildGithubButton(double size) {
    Widget content(bool focused, bool pressed) {
      return AnimatedScale(
        scale: pressed ? 0.94 : (focused && !EnvUtil.isTV() ? 1.05 : 1.0),
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOutCubic,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          width: size,
          height: size,
          decoration: BoxDecoration(
            color: focused ? AppTheme.accent.withValues(alpha: 0.16) : Colors.white.withValues(alpha: 0.05),
            borderRadius: BorderRadius.circular(13),
          ),
          child: Center(child: _GithubIcon(size: 21, color: focused ? AppTheme.accent : Colors.white)),
        ),
      );
    }

    return Tooltip(
      message: S.current.homePage,
      child: AppFocusable(
        focusRadius: 13,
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
                          color: AppTheme.deep.withValues(alpha: 0.6),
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
        child: TvFocusEffect(
          focusRadius: 999,
          onSelect: onPressed,
          semanticLabel: tooltip,
          child: IconButton(tooltip: tooltip, onPressed: onPressed, icon: child),
        ),
      ),
    );
  }

  /// 单选弹窗：整行可点 / 可遥控聚焦，当前值落焦并带选中标记。
  /// 选项值与原下拉完全一致，只是换成大屏友好的整行选择。
  /// 数据代理选择：关 / 自动（默认自动，中文时走自建代理、失败回退直连）。
  Future<void> _showProxyDialog(BuildContext context) async {
    final remoteFocus = EnvUtil.isTV();
    final theme = context.read<ThemeProvider>();
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        final mode = theme.dataProxyMode;
        void close() => Navigator.of(dialogContext).pop();
        return AlertDialog(
          backgroundColor: const Color(0xFF1F242D),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: Text(S.current.setDataProxy, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
          contentPadding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
          content: SizedBox(
            width: 360,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _OptionRow(
                  label: S.current.setAuto,
                  selected: mode == DataProxyMode.auto,
                  remoteFocus: remoteFocus,
                  onTap: () {
                    theme.setDataProxyMode(DataProxyMode.auto);
                    close();
                  },
                ),
                _OptionRow(
                  label: S.current.setDirect,
                  selected: mode == DataProxyMode.off,
                  remoteFocus: remoteFocus,
                  onTap: () {
                    theme.setDataProxyMode(DataProxyMode.off);
                    close();
                  },
                ),
              ],
            ),
          ),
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
    final remoteFocus = EnvUtil.isTV();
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

  String _focusSoundLevelLabel(FocusSoundLevel level) => switch (level) {
    FocusSoundLevel.off => S.current.setFocusSoundOff,
    FocusSoundLevel.low => S.current.setFocusSoundLow,
    FocusSoundLevel.medium => S.current.setFocusSoundMedium,
    FocusSoundLevel.high => S.current.setFocusSoundHigh,
  };

  /// 焦点音效档位弹窗（仅 TV）：关 / 小 / 中 / 大，选中即持久化并
  /// 试听一声，弹窗不关闭，可连续换档对比，返回键关闭。
  /// 行样式与焦点框复用单选弹窗的 _OptionRow（贴合行形状）。
  Future<void> _showFocusSoundDialog(BuildContext context) async {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (dialogContext, setDialogState) {
            return AlertDialog(
              backgroundColor: const Color(0xFF1F242D),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
              title: Text(S.current.setFocusSound, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
              contentPadding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
              content: SizedBox(
                width: 320,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final level in FocusSoundLevel.values)
                        _OptionRow(
                          label: _focusSoundLevelLabel(level),
                          selected: level == FocusSoundUtil.level,
                          remoteFocus: true,
                          onTap: () {
                            FocusSoundUtil.setLevel(level);
                            FocusSoundUtil.preview();
                            setDialogState(() {});
                            // 行尾当前档位同步刷新（关弹窗后即是新值）。
                            if (mounted) setState(() {});
                          },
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
}

/// 双栏右栏可内嵌的左栏入口页。
enum _SidePage { donate, subscription, remote, phoneAssist, playSync }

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

/// 双栏左栏导航条目（赞赏 / 订阅管理与各分组同一套样式）：
/// 选中主题色高亮（淡底 + 左指示条 + 主题色字），聚焦再加主题色框 +
/// 微放大。所有条目统一：聚焦即在右栏显示（预览），确认 / 点按 /
/// 右移进内容区提交选中。
class _SideNavItem extends StatelessWidget {
  final String title;
  final IconData icon;
  final bool selected;
  final bool autofocus;
  final bool compact;
  final VoidCallback? onFocus;
  final VoidCallback onSelect;
  final FocusNode? focusNode;

  const _SideNavItem({
    required this.title,
    required this.icon,
    required this.selected,
    this.autofocus = false,
    required this.compact,
    this.onFocus,
    required this.onSelect,
    this.focusNode,
  });

  @override
  Widget build(BuildContext context) {
    Widget content(bool focused, bool pressed) {
      return AnimatedScale(
        scale: pressed ? 0.98 : (focused && !EnvUtil.isTV() ? 1.02 : 1.0),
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
                  style: IconLabel.textStyle(
                    TextStyle(
                      fontSize: 16,
                      color: focused ? Colors.white : (selected ? AppTheme.accent : Colors.white70),
                      fontWeight: focused || selected ? FontWeight.w600 : FontWeight.normal,
                    ),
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

    return AppFocusable(
      focusRadius: 14,
      focusNode: focusNode,
      autofocus: autofocus,
      // 右栏左移回左栏时落到当前选中导航，不按行位置乱对齐。
      entry: selected,
      semanticLabel: title,
      onFocusChange: (focused) {
        if (focused) onFocus?.call();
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
          if (i > 0) const Divider(height: 1, thickness: 1, indent: 70, endIndent: 12, color: Color(0xFF232830)),
          // 首行是右栏区域入口：左栏右移落到这里。
          _SettingRowView(row: rows[i], remoteFocus: remoteFocus, entry: i == 0),
        ],
        if (group.footer != null) ...[
          if (rows.isNotEmpty) const Divider(height: 1, thickness: 1, indent: 70, endIndent: 12, color: Color(0xFF232830)),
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
        scale: pressed ? 0.99 : (focused && !widget.remoteFocus ? 1.015 : 1.0),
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

    // TV 走遥控焦点；桌面悬停、手机触摸都由 AppFocusable 呈现，不占焦点。
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: AppFocusable(
        focusRadius: 13,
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

  const _OptionRow({required this.label, required this.selected, required this.remoteFocus, required this.onTap});

  @override
  Widget build(BuildContext context) {
    Widget content(bool focused, bool pressed) {
      return AnimatedScale(
        scale: pressed ? 0.98 : (focused && !remoteFocus ? 1.02 : 1.0),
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

    return AppFocusable(
      focusRadius: 13,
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

/// 主题色选择：色点一排横向滚动（不换行），选中打勾（无白描边）；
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
          // 色点一排靠右对齐：放得下时整排贴右边缘；放不下（竖屏窄）
          // 保留横向滚动，选中/聚焦自动滚到可见区。
          // 色点行独立重绘层：头部伸缩/整页重建不连带重绘色点边界。
          RepaintBoundary(
            child: SizedBox(
              height: 60,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final dotSize = widget.remoteFocus ? 42.0 : 38.0;
                  final contentWidth = 8 + AppTheme.colors.length * dotSize + (AppTheme.colors.length - 1) * 12;
                  Widget dotAt(int index) {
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
                  }

                  if (contentWidth <= constraints.maxWidth) {
                    return Align(
                      alignment: Alignment.centerRight,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 9),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            for (var i = 0; i < AppTheme.colors.length; i++) ...[if (i > 0) const SizedBox(width: 12), dotAt(i)],
                          ],
                        ),
                      ),
                    );
                  }
                  return ListView.separated(
                    controller: _scrollController,
                    scrollDirection: Axis.horizontal,
                    physics: const BouncingScrollPhysics(),
                    // 硬裁切在卡片框内滚动：Clip.none 时回弹/滚动会把色点
                    // 画到卡片框外（竖屏越界被裁、滚出框外）。
                    clipBehavior: Clip.hardEdge,
                    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 9),
                    itemCount: AppTheme.colors.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 12),
                    itemBuilder: (context, index) => dotAt(index),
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

/// 单个主题色点：实心档填充（白勾可读），选中打勾；
/// TV 遥控聚焦主题色圈+放大，桌面悬停无边框只放大+光晕。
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
        scale: pressed ? 0.92 : (focused && !remoteFocus ? 1.15 : 1.0),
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
                  boxShadow: focused && !remoteFocus ? [BoxShadow(color: color.accent.withValues(alpha: 0.55), blurRadius: 14)] : null,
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
    return AppFocusable(
      focusRadius: 999,
      semanticLabel: S.current.setThemeColorName(color.name),
      tapToSelect: false,
      // 色点是圆形，焦点环跟随圆形并用该色点颜色，不用主题色方框。
      highlight: DpadHighlight(
        duration: const Duration(milliseconds: 240),
        curve: Curves.easeOutCubic,
        padding: const EdgeInsets.all(3),
        effects: [
          DpadHighlightSpotlightEffect(color: color.accent, opacity: 0.22),
          DpadHighlightRingEffect(color: color.accent, width: 2.5, borderRadius: 999, pressedScale: 0.98),
        ],
      ),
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
