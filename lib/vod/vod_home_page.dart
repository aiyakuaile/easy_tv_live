import 'dart:async';

import '../ai/ai_home_page.dart';
import '../widget/ambient_background.dart';
import '../widget/app_focusable.dart';
import '../widget/icon_label.dart';
import '../widget/tv_back_scope.dart';

import 'package:dpad/dpad.dart';
import 'package:flutter/gestures.dart' show Drag;
import 'package:material_ui/material_ui.dart';

import '../widget/live_glass.dart';

import '../generated/l10n.dart';

import 'package:pretty_qr_code/pretty_qr_code.dart';

import '../setting/phone_assist_service.dart';
import '../plugin/plugin_models.dart';
import '../router_keys.dart';
import '../util/env_util.dart';
import '../util/focus_scroll_util.dart';
import '../util/check_version_util.dart';
import '../util/remote_util.dart';
import '../util/log_util.dart';
import '../plugin/plugin_service.dart';
import '../plugin/plugin_store.dart';
import 'favorites.dart';
import 'playback_history.dart';
import 'search_history.dart';
import 'vod_detail_page.dart';
import 'vod_layout.dart';
import 'vod_player_page.dart';

/// 竖屏首页专用配色（深炭黑底 + 主题色主色），底色不影响横屏/TV 的全局配色。
abstract final class _PortraitColors {
  static const background = Color(0xFF121212);

  /// 主色跟随主题色实心档（Tab 胶囊/选中态，白字可读）。
  static Color get accent => VodColors.brandRedBright;
  static const divider = Color(0xFF262626);
  static const textSecondary = Color(0xFFACACAC);
}

/// 有限性兜底：滚动/分页在未布局、尺寸为 0、重建瞬间可能给出
/// NaN/Infinity（例如 PageController.page 在 viewportDimension 为 0
/// 时是 0/0=NaN），直接 floor/clamp/animateTo 会红屏
/// "Unsupported operation: Infinity or NaN toInt"。
/// 所有 Tab 插值/居中/分页计算入口先过这里。
double _finiteOr(double value, [double fallback = 0]) => value.isFinite ? value : fallback;

/// 量文字宽度（Tab 居中滚动要算每个 Tab 的位置，列表是懒构建的，
/// 不能靠找已构建的 Tab 位置，远处的 Tab 还没建出来）。
double _measureTextWidth(BuildContext context, String text, TextStyle style) {
  final painter = TextPainter(
    text: TextSpan(text: text, style: style),
    textDirection: TextDirection.ltr,
    textScaler: MediaQuery.textScalerOf(context),
    maxLines: 1,
  )..layout();
  final width = painter.width;
  return width.isFinite && width > 0 ? width : 0;
}

/// Tab 居中滚动：算出第 index 个 Tab 居中时的滚动偏移，
/// 首尾滚到头即可（clamp 到可滚动范围，不强求居中）。
double _centeredTabOffset({
  required List<double> widths,
  required int index,
  required double viewportWidth,
  required double leadingPadding,
  required double spacing,
  required double maxScrollExtent,
}) {
  if (index < 0 || index >= widths.length) return 0;
  if (!viewportWidth.isFinite || viewportWidth <= 0) return 0;
  final safeSpacing = _finiteOr(spacing);
  var left = _finiteOr(leadingPadding);
  for (var i = 0; i < index; i++) {
    left += _finiteOr(widths[i]) + safeSpacing;
  }
  final target = left + _finiteOr(widths[index]) / 2 - viewportWidth / 2;
  // maxScrollExtent 未布局时可能是 Infinity/NaN，钳制上限必须有限。
  final cap = maxScrollExtent.isFinite && maxScrollExtent > 0 ? maxScrollExtent : 0.0;
  return _finiteOr(target).clamp(0.0, cap);
}

/// 固定在源 Tab 列最前面的收藏 Tab 标题（竖屏第 0 页 / 大屏第 0 个胶囊）。
String get _favoritesTabTitle => S.current.vodMyFavorites;

/// 源能力对应的顶栏入口（大屏收藏页与源页共用同一份判定）。
List<_VodEntry> _entriesForSession(VodSourceSession session) => [
  if (session.hasHome) _VodEntry.home,
  if (session.hasCatalog) _VodEntry.catalog,
  if (session.hasLive) _VodEntry.live,
];

/// 影视首页：激活影视订阅后显示。三种形态两套规则（见 [VodForm]）：
/// 手机竖屏触摸优先（文字源 Tab 即标题栏、搜索/设置固定在右侧、
/// 栏目横向滑动行、下拉刷新）；
/// 手机横屏 / 安卓 TV 主流影视 App 顶栏布局（源 Tab + 入口在顶栏、
/// 内容全宽、遥控焦点上下进出顶栏）。
/// 多仓顶部 Tab 切源，单仓直接进；按源能力动态显示入口。
/// 内容区顶行上移守卫：列表还没滚到顶（标题/首行被顶栏压住
/// 一截）时，上移先把列表滚回顶部并吞掉这次按键，焦点留在
/// 内容区；已经到顶才放行，焦点离开内容区进 Tab 选中项。
/// 否则首行已聚焦但列表仍有偏移时再按上，焦点直接跑 Tab 栏，
/// 内容区却还停在半截位置，看起来像没滚到顶就跳走了。
bool _vodScrollToTopOnUp(ScrollController controller, TraversalDirection direction) {
  if (direction != TraversalDirection.up || !controller.hasClients) return false;
  final position = controller.position;
  if (position.pixels <= position.minScrollExtent + 1) return false;
  controller.animateTo(position.minScrollExtent, duration: const Duration(milliseconds: 260), curve: Curves.easeOutCubic);
  return true;
}

class VodHomePage extends StatefulWidget {
  /// 当前激活的影视订阅地址，只显示这个订阅里开启的源。
  final String subscriptionUrl;
  const VodHomePage({super.key, required this.subscriptionUrl});

  @override
  State<VodHomePage> createState() => _VodHomePageState();
}

class _VodHomePageState extends State<VodHomePage> {
  List<PluginSourceInfo> _sources = const [];
  int _sourceIndex = 0;
  VodSourceSession? _session;
  bool _loading = true;
  Object? _error;
  bool _settingsOpening = false;
  int _sourceGeneration = 0;

  /// 大屏（含加载/失败/无源占位）是否停在「我的收藏」Tab。
  /// 竖屏分页容器自己管理第 0 页收藏页，不用这个标记；
  /// 默认 false，进入影视首页仍停在第一个源，不默认停收藏页。
  bool _showFavorites = false;

  /// 大屏已打开过的源会话缓存（key=源 id+url）：切回看过的源
  /// 直接复用，不重开插件、不再闪骨架。引用计数保活，dispose 只释放
  /// 首页这份，详情/播放借用中的会话不会被腰斩。
  final Map<String, VodSourceSession> _sessionCache = {};

  /// 大屏当前入口与分类顶栏状态由父级持有：顶栏固定在内容区外，
  /// 切 Tab 只换内容区，顶栏不重建、不闪动。
  _VodEntry? _entry;
  List<_VodEntry> _lastEntries = const [];

  /// TV 启动默认焦点：源列表就绪后一次性落到 Tab 选中项。
  /// 启动首帧源还没加载、选中 Tab 不存在，顶栏设置按钮的
  /// autofocus 会先抢焦，之后选中 Tab 的 autofocus 不会再抢回，
  /// 所以等源就绪显式 requestFocus 一次；只做这一次，之后
  /// 进出设置/切源都不再抢用户当前焦点。
  final GlobalKey<_LargeSourceBarState> _sourceBarKey = GlobalKey();
  bool _initialTabFocusScheduled = false;

  static String _cacheKey(PluginSourceInfo source) => '${source.id}\n${source.url}';

  /// 收藏是首页内层不是路由：TV 返回先退回源首页一层，
  /// 不直接退出应用（最后一层的双击退出由 TvBackScope 处理）。
  /// 分类已是独立路由页，返回走路由 pop，不经这里。
  bool _closeInnerLayer() {
    if (_showFavorites) {
      setState(() => _showFavorites = false);
      return true;
    }
    return false;
  }

  @override
  void initState() {
    super.initState();
    TvBackLayers.register(_closeInnerLayer);
    _initSources();
    // 自动检测与远程配置自动拉取都是一天一次（与直播首页共用闸门），
    // 切回影视首页不重复查/拉。
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      await RemoteUtil.autoFetchOnHome(context);
      if (mounted) CheckVersionUtil.autoCheckOnHome(context);
    });
  }

  Future<void> _initSources({bool refresh = false}) async {
    final generation = ++_sourceGeneration;
    // 先补齐成人标记再过滤，避免成人源未确认时漏出
    await PluginStore.ensureSourceMeta(subscriptionUrl: widget.subscriptionUrl);
    if (!mounted || generation != _sourceGeneration) return;
    _sources = PluginStore.allSources(subscriptionUrl: widget.subscriptionUrl);
    // 源被关/删后缓存里对应的会话一并释放，不留已失效源。
    final validKeys = {for (final source in _sources) _cacheKey(source)};
    for (final key in _sessionCache.keys.where((k) => !validKeys.contains(k)).toList()) {
      _sessionCache.remove(key)?.dispose();
    }
    if (refresh && _sources.isNotEmpty) {
      // 设置返回：当前源内容可能已变， evict 后重开（只内容区骨架）。
      final index = _sourceIndex.clamp(0, _sources.length - 1);
      _sessionCache.remove(_cacheKey(_sources[index]))?.dispose();
      if (_session != null && !_sessionCache.values.contains(_session)) _session = null;
    }
    if (_sources.isEmpty) {
      final old = _session;
      _session = null;
      if (old != null && !_sessionCache.values.contains(old)) old.dispose();
      setState(() => _loading = false);
    } else if (vodFormOf(context).isPortrait) {
      // 竖屏由分页容器管理各源会话（缓存+预加载），这里只给源列表。
      _sourceIndex = _sourceIndex.clamp(0, _sources.length - 1);
      setState(() {
        _loading = false;
        _error = null;
      });
    } else {
      await _openSource(_sourceIndex.clamp(0, _sources.length - 1));
    }
  }

  @override
  void dispose() {
    TvBackLayers.unregister(_closeInnerLayer);
    _sourceGeneration++;
    for (final session in _sessionCache.values) {
      session.dispose();
    }
    _sessionCache.clear();
    final session = _session;
    if (session != null && !_sessionCache.values.contains(session)) session.dispose();
    super.dispose();
  }

  Future<void> _openSource(int index, {bool keepFavorites = false}) async {
    final generation = ++_sourceGeneration;
    final source = _sources[index];
    final cached = _sessionCache[_cacheKey(source)];
    if (cached != null) {
      // 看过的源直接复用会话：内容区淡入切换，不闪骨架、不重拉。
      setState(() {
        _sourceIndex = index;
        _session = cached;
        _loading = false;
        _error = null;
        if (!keepFavorites) _showFavorites = false;
        _applyEntryForSession(cached);
      });
      return;
    }
    setState(() {
      _sourceIndex = index;
      _loading = true;
      _error = null;
      // 点源 Tab 即离开收藏页；旋转补开会话时保留收藏标记。
      if (!keepFavorites) _showFavorites = false;
    });
    // 旧会话留在缓存里不释放，切回来即复用；只断开当前引用。
    _session = null;
    try {
      final session = await VodSourceSession.open(source);
      if (!mounted || generation != _sourceGeneration) {
        // 已切走：仍入缓存，下次切回来复用，不白打开。
        _sessionCache[_cacheKey(source)] = session;
        return;
      }
      _sessionCache[_cacheKey(source)] = session;
      setState(() {
        _session = session;
        _loading = false;
        _applyEntryForSession(session);
      });
    } catch (e) {
      if (!mounted || generation != _sourceGeneration) return;
      setState(() {
        _loading = false;
        LogUtil.v('影视源打开失败: $e');
        _error = e;
      });
    }
  }

  /// 会话就绪后校准入口：当前入口该源不支持时落第一个内容入口。
  /// 分类不是首页内容入口（独立页），不参与落点；只有分类的源
  /// _entry 为空，内容区给打开分类的空状态入口。
  void _applyEntryForSession(VodSourceSession session) {
    _lastEntries = _entriesForSession(session);
    final contentEntries = _lastEntries.where((e) => e != _VodEntry.catalog).toList();
    if (_entry == null || !contentEntries.contains(_entry)) {
      _entry = contentEntries.firstOrNull;
    }
  }

  Future<void> _openSettings() async {
    if (_settingsOpening) return;
    _settingsOpening = true;
    try {
      await _pushAndRefreshIfSourcesChanged(() => Navigator.of(context).pushNamed(RouterKeys.setting));
    } finally {
      _settingsOpening = false;
    }
  }

  bool _aiOpening = false;

  /// AI 助手入口（非 TV 顶栏）：AI 里可能保存了新订阅源，
  /// 返回后源有变化才刷新，与进出设置同一套判断。
  Future<void> _openAi() async {
    if (_aiOpening) return;
    _aiOpening = true;
    try {
      await _pushAndRefreshIfSourcesChanged(
        // AI 主页全屏沉浸，不走 AdaptiveSubPage 的大屏居中面板约束。
        () => Navigator.of(context).push(MaterialPageRoute(fullscreenDialog: true, builder: (_) => const AiHomePage())),
      );
    } finally {
      _aiOpening = false;
    }
  }

  /// push 一个可能改订阅/源开关的页面，回来对比快照：
  /// 没改就不刷新，避免进出页面首页重新获取数据；改了才刷新源列表。
  Future<void> _pushAndRefreshIfSourcesChanged(Future<void> Function() push) async {
    String snapshot() =>
        '${PluginStore.subscriptionsRevision}|${PluginStore.activeVodUrl}|${PluginStore.allSources(subscriptionUrl: widget.subscriptionUrl).map(_cacheKey).join(',')}';
    final before = snapshot();
    await push();
    if (!mounted) return;
    if (snapshot() == before) return;
    final wasFavorites = _showFavorites;
    await _initSources(refresh: true);
    // 大屏停在收藏页进设置/AI，回来仍停收藏页，不被刷新拽回源首页。
    if (mounted && wasFavorites && _sources.isNotEmpty && !vodFormOf(context).isPortrait) {
      setState(() => _showFavorites = true);
    }
  }

  bool _searchOpening = false;

  /// 打开独立搜索页：在当前订阅的各个源里分别搜索，
  /// 有结果的源纵向分区块展示，每源一行横滑结果。
  /// [existingSessions] 是首页已打开的会话（借用不释放），
  /// 其余源由搜索页按需打开、退出时释放。
  Future<void> _openSearch({int? initialIndex, Map<int, VodSourceSession> existingSessions = const {}}) async {
    if (_searchOpening || _sources.isEmpty) return;
    _searchOpening = true;
    try {
      await Navigator.of(context).push(
        VodPageRoute(
          builder: (_) => _VodSearchPage(
            sources: _sources,
            initialIndex: (initialIndex ?? _sourceIndex).clamp(0, _sources.length - 1),
            existingSessions: existingSessions,
          ),
        ),
      );
    } finally {
      _searchOpening = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final form = vodFormOf(context);
    final session = _session;
    // 竖屏转横屏后分页容器已卸载，大屏需要自己的会话，补开当前源。
    if (!form.isPortrait && _sources.isNotEmpty && session == null && !_loading && _error == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _session == null && !_loading) {
          _openSource(_sourceIndex.clamp(0, _sources.length - 1), keepFavorites: _showFavorites);
        }
      });
    }
    return Scaffold(
      backgroundColor: form.isPortrait ? _PortraitColors.background : VodColors.background,
      // 竖屏没有应用标题栏：源名称文字 Tab 本身就是标题栏，
      // 搜索/设置固定在 Tab 行右侧（纯触摸，没有遥控操作）。
      // 横屏/TV 入口与设置都在顶栏右侧，可遥控聚焦。
      body: AmbientBackground(
        child: SafeArea(
          // 横屏纯沉浸式：内容铺满全屏含刘海/挖孔区，不留安全区；
          // 竖屏保持安全区（状态栏正常显示）。TV 靠顶栏边距留安全边。
          top: form.isPortrait,
          bottom: form.isPortrait,
          left: form.isPortrait,
          right: form.isPortrait,
          child: form.isPortrait
              ? (_sources.isNotEmpty
                    ? _PortraitPager(
                        // 源列表变化（设置里开关源）时重建分页，初始页保持当前源。
                        key: ValueKey('pager-${widget.subscriptionUrl}-${_sources.map((e) => e.id).join(',')}'),
                        sources: _sources,
                        initialIndex: _sourceIndex.clamp(0, _sources.length - 1),
                        // 旋转/设置返回重建分页时，停在收藏页就仍落收藏页；
                        // 正常进入（标记为 false）仍落第一个源。
                        initialFavorites: _showFavorites,
                        onSourceChanged: (index) => _sourceIndex = index,
                        onFavoritesChanged: (value) => _showFavorites = value,
                        onOpenSettings: _openSettings,
                        onOpenAi: _openAi,
                        onOpenSearch: (initial, existing) => _openSearch(initialIndex: initial, existingSessions: existing),
                      )
                    : _buildPlaceholder(form))
              : _buildLarge(form, session),
        ),
      ),
    );
  }

  /// 横屏/TV：顶栏固定在内容区外（切 Tab 只换内容区，顶栏不重建
  /// 不闪动），内容区淡入切换；看过的源走会话缓存不闪骨架，
  /// 首次打开的源也只在内容区显示骨架。
  Widget _buildLarge(VodForm form, VodSourceSession? session) {
    // TV 启动默认焦点落 Tab 选中项：源就绪（选中 Tab 已存在）
    // 后下一帧显式落焦一次，抢回启动时设置按钮抢走的焦点。
    if (form.usesRemoteFocus && !_initialTabFocusScheduled && _sources.isNotEmpty) {
      _initialTabFocusScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _sourceBarKey.currentState?.focusSelectedTab();
      });
    }
    final ready = session != null && !_loading && _error == null;
    final Widget content;
    final String contentKey;
    if (_showFavorites) {
      contentKey = 'favorites';
      content = _FavoritesView(session: session, onBrowseHome: _sources.isEmpty ? null : () => setState(() => _showFavorites = false));
    } else if (ready) {
      contentKey = 'src-${session.info.id}-${session.info.url}';
      content = _VodSourceView(
        key: ValueKey(session.info.id + session.info.url),
        session: session,
        sources: _sources,
        sourceIndex: _sourceIndex,
        onSelectSource: _openSource,
        hideTopBar: true,
        controlledEntry: _entry,
        onEntryChanged: (entry) => setState(() => _entry = entry),
        onOpenCategory: () => openVodCategoryPage(context, session),
        onOpenSettings: _openSettings,
        onOpenSearch: () => _openSearch(initialIndex: _sourceIndex, existingSessions: {_sourceIndex: session}),
      );
    } else {
      contentKey = _error != null ? 'error' : (_sources.isEmpty && !_loading ? 'empty' : 'skeleton');
      content = _placeholderContent(form);
    }
    return Column(
      children: [
        // 焦点区域分三层（功能行 / Tab 行 / 内容区，顶栏两层在
        // _LandscapeTopBar 内各圈一个）：方向键先走完自己所在区域
        // （内容区海报上移先落本页标题行右侧的清理按钮等），区域内
        // 该方向没有候选了才离开到相邻区域。不圈区域时是全局空间
        // 导航，几何更近的顶栏会抢在当前页自己的控件前面。
        // 上下跨层对称：内容区走到顶上移、功能行（我的收藏等）
        // 下移，都显式落到 Tab 选中项（entry 标记），不落就近的
        // Tab；再下移才进选中项的当前页内容区。
        _buildTopBar(
          form,
          // 加载中保留上一源的入口，顶栏不因切源增减按钮而跳动；
          // 分类动态显示：选中「我的收藏」时不显示分类按钮（收藏
          // 不属于某个源的分类），切回源 Tab 再按源能力显示。
          entries: [
            for (final entry in (ready ? _entriesForSession(session) : _lastEntries))
              if (!_showFavorites || entry != _VodEntry.catalog) entry,
          ],
          current: _showFavorites ? null : _entry,
          // 分类单独弹出新页面，不在首页上切模式；其余入口切内容。
          onSelectEntry: (entry) {
            if (entry == _VodEntry.catalog) {
              if (session != null) openVodCategoryPage(context, session);
              return;
            }
            setState(() {
              _showFavorites = false;
              _entry = entry;
            });
          },
        ),
        Expanded(
          // 内容区硬裁剪：网格/横滑行 Clip.none 让放大/微光不被
          // 视口裁，但滚动时海报会越界叠到顶栏导航区（单栏目
          // 网格最明显），在顶栏下沿截断，与分类/搜索页一致。
          child: ClipRect(
            child: AnimatedSwitcher(
              duration: VodMotion.duration(context, const Duration(milliseconds: 220)),
              switchInCurve: VodMotion.curve,
              switchOutCurve: Curves.easeInCubic,
              // 退场中的旧页不占焦点、不响应点按：它还留在树里淡出，
              // 不排除的话方向键会落到已切走的旧页控件上（焦点泄漏），
              // 当前页的控件反而排在后面。
              transitionBuilder: (child, animation) {
                final fade = FadeTransition(opacity: animation, child: child);
                return child.key == ValueKey(contentKey) ? fade : ExcludeFocus(child: IgnorePointer(child: fade));
              },
              child: KeyedSubtree(
                key: ValueKey(contentKey),
                // 当前页自成焦点区域（每页一个实例，切页即换区域）：
                // 区域内优先，边缘才离开到顶栏；从顶栏进来按几何最近
                // 落点，不恢复到上次的远处位置。
                child: DpadRegion(debugLabel: 'vod-home-content', enter: DpadEnterBehavior.nearest, child: content),
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// 横屏/TV 顶栏：左品牌、中源 Tab（第一个固定「我的收藏」，
  /// 单仓也与唯一源并列）、右入口+搜索+设置。竖屏不用这里，
  /// 源 Tab 在 [_PortraitTopBar] 里和搜索/设置同一行。
  Widget _buildTopBar(
    VodForm form, {
    required List<_VodEntry> entries,
    required _VodEntry? current,
    required ValueChanged<_VodEntry> onSelectEntry,
  }) {
    if (form.isPortrait) return const SizedBox.shrink();
    return _LandscapeTopBar(
      sourceBarKey: _sourceBarKey,
      titles: [_favoritesTabTitle, for (final source in _sources) source.name],
      selectedIndex: _showFavorites ? 0 : _sourceIndex + 1,
      entries: entries,
      currentEntry: current,
      onSelectEntry: onSelectEntry,
      onOpenSettings: _openSettings,
      // AI 助手仅非 TV（手机横屏/桌面）；TV 顶栏不出现。
      onOpenAi: EnvUtil.isTV() ? null : _openAi,
      // 搜索是独立页面，任何状态（收藏/占位）都能进，前提是订阅里有源。
      onOpenSearch: _sources.isEmpty
          ? null
          : () => _openSearch(initialIndex: _sourceIndex, existingSessions: _session == null ? const {} : {_sourceIndex: _session!}),
      onSelectTab: (index) {
        if (index == 0) {
          setState(() => _showFavorites = true);
        } else if (_showFavorites && index - 1 == _sourceIndex && _session != null && !_loading && _error == null) {
          // 回当前源：会话保留着，直接切回，不重拉。
          setState(() => _showFavorites = false);
        } else if (_showFavorites || index - 1 != _sourceIndex) {
          _openSource(index - 1);
        }
      },
    );
  }

  /// 无源 / 加载中 / 加载失败：设置入口在任何状态下都必须可达，
  /// 否则切到影视会被困在首页。竖屏靠 Tab 行右侧图标，大屏靠顶栏。
  /// 占位内容本体（无源/加载/失败）：大屏只占内容区，顶栏在外面固定。
  Widget _placeholderContent(VodForm form) {
    if (_sources.isEmpty && !_loading) {
      return VodEmptyState(
        icon: Icons.movie_filter_outlined,
        message: S.current.vodNoEnabledSources,
        actionLabel: S.current.vodOpenSettings,
        onAction: _openSettings,
      );
    }
    if (_error != null) {
      return VodErrorState(title: S.current.vodSourceLoadFailed, error: _error, onRetry: () => _openSource(_sourceIndex));
    }
    // 加载中用栏目行骨架屏占位（带微光扫过），与首页真实栏目行
    // 同形并铺满内容区；大屏此前走网格骨架只画两行，下半屏是空的。
    return const VodSkeleton(sectionRows: true);
  }

  Widget _buildPlaceholder(VodForm form) {
    final content = _placeholderContent(form);
    if (form.isPortrait) {
      // 加载/失败/无源时也保留 Tab 行（第一个仍是收藏），设置始终可达；
      // 此时没有可用源会话，搜索/直播图标隐藏，只留设置。
      return Column(
        children: [
          _PortraitTopBar(
            titles: [_favoritesTabTitle, for (final source in _sources) source.name],
            // 无源且没停收藏页时不选中任何 Tab（下标越界即无胶囊）。
            selectedIndex: _showFavorites ? 0 : _sourceIndex + 1,
            onSelectTab: (index) {
              if (index == 0) {
                setState(() => _showFavorites = true);
              } else {
                _openSource(index - 1);
              }
            },
            onOpenSettings: _openSettings,
            onOpenAi: _openAi,
            showSearch: _sources.isNotEmpty,
            onSearch: _sources.isEmpty ? null : () => _openSearch(),
          ),
          Expanded(
            // 内容区硬裁剪：滚动海报不越界叠到 Tab 导航区。
            child: ClipRect(
              child: _showFavorites
                  ? _FavoritesView(session: _session, onBrowseHome: _sources.isEmpty ? null : () => setState(() => _showFavorites = false))
                  : content,
            ),
          ),
        ],
      );
    }
    return content;
  }
}

enum _VodEntry { home, catalog, live }

extension on _VodEntry {
  String get label => switch (this) {
    _VodEntry.home => S.current.vodHome,
    _VodEntry.catalog => S.current.vodCategories,
    _VodEntry.live => S.current.vodLive,
  };
  IconData get icon => switch (this) {
    _VodEntry.home => Icons.home_outlined,
    _VodEntry.catalog => Icons.grid_view_outlined,
    _VodEntry.live => Icons.live_tv_outlined,
  };
}

/// 顶栏源 Tab：横滑胶囊，选中/聚焦的 Tab 自动滚动居中，
/// 遥控左右移动焦点时 Tab 始终在可视区中间附近，不会跑出屏幕。
class _LargeSourceBar extends StatefulWidget {
  /// Tab 标题列：第一个固定「我的收藏」，其后是各源名。
  final List<String> titles;
  final int selectedIndex;
  final ValueChanged<int> onSelectTab;
  const _LargeSourceBar({super.key, required this.titles, required this.selectedIndex, required this.onSelectTab});

  @override
  State<_LargeSourceBar> createState() => _LargeSourceBarState();
}

class _LargeSourceBarState extends State<_LargeSourceBar> {
  // 切源时首页会经历加载占位、源 Tab 栏重建，偏移存静态变量，
  // 重建后从原位置开始，不会先闪回最左边再滚过来。
  static double _savedOffset = 0;

  late final ScrollController _scroll = ScrollController(initialScrollOffset: _finiteOr(_savedOffset));
  double _viewportWidth = 0;

  /// 每 Tab 一个焦点节点：启动默认焦点显式落选中项用，
  /// 不靠 autofocus（启动时选中 Tab 还不存在、设置按钮先抢焦，
  /// autofocus 之后不会抢回）。
  final Map<int, FocusNode> _tabFocusNodes = {};

  FocusNode _tabNode(int index) => _tabFocusNodes.putIfAbsent(index, () => FocusNode(debugLabel: 'vod-home-tab-$index'));

  /// 把焦点落到当前选中 Tab（TV 启动默认焦点）。
  /// 选中项可能还没被懒列表构建（滚动偏移停在远处）：先居中
  /// 滚动，下一帧构建出来再落焦，还没有就再等一帧。
  void focusSelectedTab() {
    if (!mounted) return;
    _center(widget.selectedIndex, animate: false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final node = _tabFocusNodes[widget.selectedIndex];
      if (node != null && node.context != null) {
        node.requestFocus();
      } else {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _tabFocusNodes[widget.selectedIndex]?.requestFocus();
        });
      }
    });
  }

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (_scroll.hasClients && _scroll.offset.isFinite) _savedOffset = _scroll.offset;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _center(widget.selectedIndex, animate: false));
  }

  @override
  void didUpdateWidget(_LargeSourceBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedIndex != widget.selectedIndex || oldWidget.titles.length != widget.titles.length) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _center(widget.selectedIndex, animate: true));
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    for (final node in _tabFocusNodes.values) {
      node.dispose();
    }
    super.dispose();
  }

  void _center(int index, {required bool animate}) {
    if (!mounted || !_scroll.hasClients || !_viewportWidth.isFinite || _viewportWidth <= 0) return;
    if (index < 0 || index >= widget.titles.length) return;
    final metrics = VodLandscapeMetrics.of(context);
    final widths = [
      for (var i = 0; i < widget.titles.length; i++)
        _measureTextWidth(
              context,
              widget.titles[i],
              TextStyle(fontSize: metrics.chipFontSize, fontWeight: i == index ? FontWeight.w600 : FontWeight.normal),
            ) +
            metrics.chipHPadding * 2 +
            2,
    ];
    final target = _centeredTabOffset(
      widths: widths,
      index: index,
      viewportWidth: _viewportWidth,
      leadingPadding: metrics.pagePadding,
      spacing: 10,
      maxScrollExtent: _scroll.position.maxScrollExtent,
    );
    if (!target.isFinite) return;
    if (animate) {
      _scroll.animateTo(target, duration: const Duration(milliseconds: 250), curve: Curves.easeOutCubic);
    } else {
      _scroll.jumpTo(target);
    }
  }

  @override
  Widget build(BuildContext context) {
    final metrics = VodLandscapeMetrics.of(context);
    // 全宽贯穿顶栏：滚动区贴屏幕左右边，首/末 Tab 靠内边距对齐
    // 页面边距；滚动中 Tab 从屏幕边缘渐隐穿出，不在内缩边界被截断。
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth.isFinite) _viewportWidth = constraints.maxWidth;
        final fade = _viewportWidth > 0 ? (28 / _viewportWidth).clamp(0.0, 0.2) : 0.0;
        return ShaderMask(
          shaderCallback: (rect) => LinearGradient(
            colors: const [Colors.transparent, Colors.white, Colors.white, Colors.transparent],
            stops: [0, fade, 1 - fade, 1],
          ).createShader(rect),
          blendMode: BlendMode.dstIn,
          child: ListView.separated(
            controller: _scroll,
            scrollDirection: Axis.horizontal,
            // 上下留白容纳胶囊焦点放大 1.07 与光晕，防横滑视口裁切。
            padding: EdgeInsets.fromLTRB(
              metrics.pagePadding,
              metrics.compactHeight ? 5 : 6,
              metrics.pagePadding,
              metrics.compactHeight ? 5 : 6,
            ),
            itemCount: widget.titles.length,
            separatorBuilder: (_, _) => const SizedBox(width: 10),
            itemBuilder: (context, index) => VodChip(
              title: widget.titles[index],
              fontSize: metrics.chipFontSize,
              hPadding: metrics.chipHPadding,
              selected: index == widget.selectedIndex,
              autofocus: index == widget.selectedIndex,
              entry: index == widget.selectedIndex,
              focusNode: _tabNode(index),
              // TV 焦点左右移动自动居中滚动（AppFocusable 横向
              // 居中揭示）；不再用 onFocusChange 手动 _center，
              // 它会被下一帧的焦点揭示动画覆盖、最终贴边。
              centerOnFocus: true,
              onTap: () {
                _center(index, animate: true);
                if (index != widget.selectedIndex) widget.onSelectTab(index);
              },
            ),
          ),
        );
      },
    );
  }
}

/// 横屏/TV 两层导航：上层左品牌、右功能按钮（分类/直播/搜索/设置，
/// icon+文字、无选中态；主页按钮已去掉，默认内容即主页）；
/// 下层源 Tab 横滑（分类按钮弹出独立分类页，不占顶栏）。
/// TV 方向键在两层间空间导航，焦点微光+放大走全局主题。
class _LandscapeTopBar extends StatelessWidget {
  /// Tab 栏状态钥匙：TV 启动默认焦点落选中项时父级经它落焦。
  final GlobalKey<_LargeSourceBarState>? sourceBarKey;
  final List<String> titles;
  final int selectedIndex;
  final List<_VodEntry> entries;
  final _VodEntry? currentEntry;
  final ValueChanged<int> onSelectTab;
  final ValueChanged<_VodEntry> onSelectEntry;
  final VoidCallback onOpenSettings;
  final VoidCallback? onOpenSearch;

  /// AI 助手入口（非 TV 才传，TV 为 null 不显示）。
  final VoidCallback? onOpenAi;
  const _LandscapeTopBar({
    this.sourceBarKey,
    required this.titles,
    required this.selectedIndex,
    required this.entries,
    required this.currentEntry,
    required this.onSelectTab,
    required this.onSelectEntry,
    required this.onOpenSettings,
    this.onOpenSearch,
    this.onOpenAi,
  });

  @override
  Widget build(BuildContext context) {
    final metrics = VodLandscapeMetrics.of(context);
    final showBrandText = metrics.screen.width >= 760;
    // 主页按钮去掉：入口只留分类/直播，默认落点仍是主页内容。
    final navEntries = entries.where((e) => e != _VodEntry.home).toList();
    return Container(
      decoration: BoxDecoration(
        color: VodColors.surface.withValues(alpha: 0.25),
        border: Border(bottom: BorderSide(color: VodColors.divider.withValues(alpha: 0.35))),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 功能行与 Tab 行各是一个焦点区域：从功能行（我的收藏等）
          // 下移离开本区域，进入 Tab 行时按 entry 落到选中项，
          // 不落正下方就近的 Tab；与内容区走到顶上移落选中项对称。
          // Tab 行再下移才进选中项的当前页。Tab 行上移进功能行按
          // 几何最近落点（功能按钮无选中项概念）。
          DpadRegion(
            debugLabel: 'vod-home-topbar-actions',
            enter: DpadEnterBehavior.nearest,
            child: SizedBox(
              height: metrics.compactHeight ? 40 : 46,
              child: Padding(
                padding: EdgeInsets.only(left: metrics.pagePadding, right: metrics.pagePadding - 6),
                child: Row(
                  children: [
                    VodOwlMark(size: metrics.brandSize),
                    if (showBrandText) ...[
                      const SizedBox(width: 10),
                      Text(
                        S.current.appName,
                        style: TextStyle(fontSize: metrics.brandTitleSize, fontWeight: FontWeight.w700, color: Colors.white),
                      ),
                    ],
                    const Spacer(),
                    // 快速切到收藏 Tab（源 Tab 第一个）只在 TV 显示；
                    // 非 TV（手机横屏/桌面）顶部不放快捷入口，
                    // 收藏仍可从源 Tab 第一个进入。注意桌面
                    // vodFormOf 也归 tv 形态，必须用 EnvUtil.isTV() 判。
                    if (EnvUtil.isTV())
                      _TopBarAction(icon: Icons.favorite_border, label: S.current.vodMyFavorites, onTap: () => onSelectTab(0)),
                    for (final entry in navEntries) _TopBarAction(icon: entry.icon, label: entry.label, onTap: () => onSelectEntry(entry)),
                    if (onOpenSearch != null) _TopBarAction(icon: Icons.search, label: S.current.vodSearch, onTap: onOpenSearch!),
                    if (onOpenAi != null)
                      _TopBarAction(
                        icon: Icons.auto_awesome_outlined,
                        label: Localizations.localeOf(context).languageCode == 'zh' ? 'AI 助手' : 'AI',
                        onTap: onOpenAi!,
                      ),
                    _TopBarAction(
                      icon: Icons.settings_outlined,
                      label: S.current.settings,
                      autofocus: entries.isEmpty,
                      onTap: onOpenSettings,
                    ),
                  ],
                ),
              ),
            ),
          ),
          DpadRegion(
            debugLabel: 'vod-home-topbar-tabs',
            enter: DpadEnterBehavior.entry,
            child: SizedBox(
              height: metrics.sourceBarHeight,
              child: _LargeSourceBar(key: sourceBarKey, titles: titles, selectedIndex: selectedIndex, onSelectTab: onSelectTab),
            ),
          ),
        ],
      ),
    );
  }
}

/// 顶栏功能按钮：icon+文字，无选中态；TV 聚焦微光+放大（全局主题），
/// 桌面悬停放大。
class _TopBarAction extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool autofocus;

  /// 只显示图标（竖屏分类页顶栏空间紧，返回不带文字；语义标签保留）。
  final bool iconOnly;
  final VoidCallback onTap;
  const _TopBarAction({required this.icon, required this.label, this.autofocus = false, this.iconOnly = false, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final form = vodFormOf(context);
    final metrics = VodLandscapeMetrics.of(context);
    return Padding(
      padding: const EdgeInsets.only(left: 4),
      child: AppFocusable(
        focusRadius: 12,
        autofocus: autofocus,
        tapToSelect: false,
        semanticLabel: label,
        onSelect: onTap,
        builder: (context, state, child) => GestureDetector(
          onTap: onTap,
          child: AnimatedScale(
            scale: state.pressed ? 0.94 : (state.focused && !form.usesRemoteFocus ? 1.07 : 1.0),
            duration: VodMotion.duration(context, const Duration(milliseconds: 200)),
            curve: VodMotion.curve,
            child: AnimatedContainer(
              duration: VodMotion.duration(context, VodMotion.normal),
              curve: VodMotion.curve,
              padding: EdgeInsets.symmetric(horizontal: iconOnly ? 8 : 12, vertical: iconOnly ? 8 : (metrics.compactHeight ? 5 : 6)),
              decoration: BoxDecoration(
                color: state.focused ? VodColors.surfaceHigh : Colors.transparent,
                borderRadius: BorderRadius.circular(12),
                boxShadow: state.focused && !form.usesRemoteFocus
                    ? [BoxShadow(color: VodColors.accent.withValues(alpha: 0.4), blurRadius: 16)]
                    : null,
              ),
              child: iconOnly
                  ? Icon(icon, size: metrics.actionIconSize, color: state.focused ? Colors.white : VodColors.textSecondary)
                  : IconLabel(
                      icon: icon,
                      iconSize: metrics.actionIconSize,
                      label: label,
                      style: TextStyle(
                        fontSize: metrics.actionLabelSize,
                        fontWeight: FontWeight.w500,
                        color: state.focused ? Colors.white : VodColors.textSecondary,
                      ),
                    ),
            ),
          ),
        ),
        child: const SizedBox.shrink(),
      ),
    );
  }
}

/// 竖屏顶部 Tab 行：源名称纯文字横排可横滑，选中白色大号加粗 +
/// 选中主题色胶囊，未选中灰色；右侧固定搜索/设置图标，
/// 不随 Tab 横滑。源有直播能力时，搜索左侧多一个直播图标入口，
/// 不占用设计稿的 Tab 区，也不会把直播功能藏没。
class _PortraitTopBar extends StatefulWidget {
  /// Tab 标题列：第一个固定「我的收藏」，其后是各源名。
  final List<String> titles;

  /// 选中 Tab 下标（0=收藏，1 起为源）；越界表示不选中任何 Tab。
  final int selectedIndex;
  final ValueChanged<int> onSelectTab;
  final VoidCallback onOpenSettings;

  /// AI 助手入口（竖屏即非 TV；为 null 时不显示）。
  final VoidCallback? onOpenAi;
  final VoidCallback? onSearch;
  final VoidCallback? onLive;
  final bool liveSelected;
  final bool showLive;

  /// 分类入口（独立页）：当前源有分类能力且不在收藏页时显示。
  final VoidCallback? onCategory;
  final bool showCategory;

  /// 搜索图标显隐：收藏页/占位时无源能力，隐藏（设置始终保留）。
  final bool showSearch;

  /// 首页纵向滚动偏移：Tab 栏据此渐变背景/分隔线，滚动时有层次感。
  final ValueNotifier<double>? scrollOffset;

  /// 内容区左右滑切源的分页进度（可为小数）：胶囊与文字按进度插值。
  final ValueNotifier<double>? tabProgress;
  const _PortraitTopBar({
    required this.titles,
    required this.selectedIndex,
    required this.onSelectTab,
    required this.onOpenSettings,
    this.onOpenAi,
    this.onSearch,
    this.onLive,
    this.liveSelected = false,
    this.showLive = false,
    this.onCategory,
    this.showCategory = false,
    this.showSearch = true,
    this.scrollOffset,
    this.tabProgress,
  });

  @override
  State<_PortraitTopBar> createState() => _PortraitTopBarState();
}

class _PortraitTopBarState extends State<_PortraitTopBar> {
  // 切源时首页会经历加载占位、Tab 行重建，偏移存静态变量，
  // 重建后从原位置开始，不会先闪回最左边再滚过来。
  static double _savedOffset = 0;

  late final ScrollController _scroll = ScrollController(initialScrollOffset: _finiteOr(_savedOffset));

  /// Tab 可视区宽度（不含右侧固定的直播/搜索/设置图标），居中按这个算。
  double _viewportWidth = 0;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (_scroll.hasClients && _scroll.offset.isFinite) _savedOffset = _scroll.offset;
    });
    // 初始选中（或重建后）直接定位到选中 Tab 居中，不播动画。
    WidgetsBinding.instance.addPostFrameCallback((_) => _center(widget.selectedIndex, animate: false));
    widget.tabProgress?.addListener(_onTabProgress);
  }

  @override
  void didUpdateWidget(_PortraitTopBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.tabProgress != widget.tabProgress) {
      oldWidget.tabProgress?.removeListener(_onTabProgress);
      widget.tabProgress?.addListener(_onTabProgress);
    }
    // 程序化切换源（设置返回刷新、外部改选中）也要滚到选中项。
    if (oldWidget.selectedIndex != widget.selectedIndex || oldWidget.titles.length != widget.titles.length) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _center(widget.selectedIndex, animate: true));
    }
  }

  /// 滑切源过程中 Tab 栏同步滚动，保持当前 Tab 居中趋势。
  void _onTabProgress() {
    final progress = widget.tabProgress?.value;
    // progress 可能是 NaN（分页未布局时 page=0/0），floor 前必须守卫。
    if (progress == null || !progress.isFinite || !mounted || !_scroll.hasClients) return;
    if (!_viewportWidth.isFinite || _viewportWidth <= 0 || widget.titles.isEmpty) return;
    final clamped = progress.clamp(0.0, (widget.titles.length - 1).toDouble());
    final lower = clamped.floor();
    final upper = clamped.ceil();
    final fraction = clamped - lower;
    double centeredFor(int index) => _centeredTabOffset(
      widths: _tabWidths(index),
      index: index,
      viewportWidth: _viewportWidth,
      leadingPadding: 12,
      spacing: 10,
      maxScrollExtent: _scroll.position.maxScrollExtent,
    );
    final target = centeredFor(lower) * (1 - fraction) + centeredFor(upper) * fraction;
    if (!target.isFinite || !_scroll.offset.isFinite) return;
    if ((_scroll.offset - target).abs() > 0.5) _scroll.jumpTo(target);
  }

  @override
  void dispose() {
    widget.tabProgress?.removeListener(_onTabProgress);
    _scroll.dispose();
    super.dispose();
  }

  /// 按选中态字号量每个 Tab 的文字宽度（居中滚动与胶囊定位共用）。
  List<double> _tabWidths(int selectedIndex) => [
    for (var i = 0; i < widget.titles.length; i++)
      _measureTextWidth(
            context,
            widget.titles[i],
            TextStyle(fontSize: 15, height: 1.1, fontWeight: i == selectedIndex ? FontWeight.w700 : FontWeight.w400),
          ) +
          28,
  ];

  void _center(int index, {required bool animate}) {
    if (!mounted || !_scroll.hasClients || !_viewportWidth.isFinite || _viewportWidth <= 0) return;
    if (index < 0 || index >= widget.titles.length) return;
    // 选中 Tab 字号更大，按切换后的字号算宽度，居中才准。
    final widths = _tabWidths(index);
    final target = _centeredTabOffset(
      widths: widths,
      index: index,
      viewportWidth: _viewportWidth,
      leadingPadding: 12,
      spacing: 10,
      maxScrollExtent: _scroll.position.maxScrollExtent,
    );
    if (!target.isFinite) return;
    if (animate) {
      _scroll.animateTo(target, duration: const Duration(milliseconds: 250), curve: Curves.easeOutCubic);
    } else {
      _scroll.jumpTo(target);
    }
  }

  void _tapTab(int index) {
    // 主流频道栏交互：点哪个 Tab，哪个就平滑滚到中间。
    _center(index, animate: true);
    if (index != widget.selectedIndex) widget.onSelectTab(index);
  }

  @override
  Widget build(BuildContext context) {
    final titles = widget.titles;
    // 每个 Tab 未选中/选中两种字号下的文字宽度，滑切源时按权重插值，
    // 胶囊位置/宽度与文字大小同步连续变化（头条式联动）。
    double weightFor(int index, double? progress) {
      if (progress == null || !progress.isFinite) return index == widget.selectedIndex ? 1 : 0;
      return (1 - (progress - index).abs()).clamp(0.0, 1.0);
    }

    Widget bar(double scrollOffset) {
      // 首页往下滚时 Tab 栏背景渐变为实底 + 分隔线渐显，顶部时融于背景。
      final t = (_finiteOr(scrollOffset) / 48).clamp(0.0, 1.0);
      return AnimatedContainer(
        duration: VodMotion.duration(context, const Duration(milliseconds: 120)),
        decoration: BoxDecoration(
          color: _PortraitColors.background.withValues(alpha: 0.22 + 0.48 * t),
          border: Border(
            bottom: BorderSide(color: _PortraitColors.divider.withValues(alpha: 0.35 + t * 0.65), width: 0.5),
          ),
          boxShadow: t > 0
              ? [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.35 * t),
                    blurRadius: 12,
                    offset: const Offset(0, 4),
                  ),
                ]
              : null,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // 上层左品牌（logo+应用名）、右功能按钮（icon+文字、无选中态），下层源 Tab。
            // 非 TV 顶部不放「我的收藏」快捷入口（收藏在源 Tab
            // 第一个）。固定尺寸排版，不用 FittedBox 整体缩放
            // （缩放会让按钮图标/字号被压小）：360dp 下品牌约 87
            // + 3~5 按钮（分类/直播/搜索/AI/设置）；英文长文案 /
            // 大字号放不下时按实测文字宽度降级为按钮全图标、
            // 语义标签保留，尺寸始终固定不缩放不溢出。
            SizedBox(
              height: 38,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final actions = <({IconData icon, String label, VoidCallback? onTap})>[
                    if (widget.showCategory) (icon: Icons.grid_view_outlined, label: S.current.vodCategories, onTap: widget.onCategory),
                    if (widget.showLive) (icon: Icons.live_tv_outlined, label: S.current.vodLive, onTap: widget.onLive),
                    if (widget.showSearch) (icon: Icons.search, label: S.current.vodSearch, onTap: widget.onSearch),
                    if (widget.onOpenAi != null)
                      (
                        icon: Icons.auto_awesome_outlined,
                        label: Localizations.localeOf(context).languageCode == 'zh' ? 'AI 助手' : 'AI',
                        onTap: widget.onOpenAi,
                      ),
                    (icon: Icons.settings_outlined, label: S.current.settings, onTap: widget.onOpenSettings),
                  ];
                  const brandStyle = TextStyle(fontSize: 15, height: 1, fontWeight: FontWeight.w700, color: Colors.white);
                  const labelStyle = TextStyle(fontSize: 13, height: 1, color: Colors.white);
                  final nameWidth = _measureTextWidth(context, S.current.appName, brandStyle);
                  final labelWidths = [for (final action in actions) _measureTextWidth(context, action.label, labelStyle)];
                  // 品牌：左距 10 + logo 24 + 间距 6 + 应用名。
                  final brandWidth = 10 + 24 + 6 + nameWidth;
                  // 单按钮：左右内边距 5+5 + 图标 18 + 间距 3 + 文字。
                  final labeledWidth = labelWidths.fold<double>(0, (sum, w) => sum + 10 + 18 + 3 + w);
                  final available = constraints.maxWidth.isFinite ? constraints.maxWidth : 360.0;
                  final allIconOnly = brandWidth + labeledWidth + 4 > available;
                  final iconOnlyWidth = actions.length * (10 + 18).toDouble();
                  // 极端大字号下连品牌名都放不下时只留 logo。
                  final showName = !allIconOnly || brandWidth + iconOnlyWidth + 4 <= available;
                  return Row(
                    children: [
                      const SizedBox(width: 10),
                      const VodOwlMark(size: 24),
                      if (showName) ...[const SizedBox(width: 6), Text(S.current.appName, maxLines: 1, softWrap: false, style: brandStyle)],
                      const Spacer(),
                      for (var i = 0; i < actions.length; i++)
                        _PortraitAction(icon: actions[i].icon, label: actions[i].label, iconOnly: allIconOnly, onTap: actions[i].onTap),
                      const SizedBox(width: 4),
                    ],
                  );
                },
              ),
            ),
            SizedBox(
              height: 44,
              child: Row(
                children: [
                  Expanded(
                    child: titles.isEmpty
                        ? const SizedBox.shrink()
                        : LayoutBuilder(
                            builder: (context, constraints) {
                              if (constraints.maxWidth.isFinite) _viewportWidth = constraints.maxWidth;
                              Widget strip(double? rawProgress) {
                                final progress = rawProgress != null && rawProgress.isFinite ? rawProgress : null;
                                return SingleChildScrollView(
                                  controller: _scroll,
                                  scrollDirection: Axis.horizontal,
                                  physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
                                  child: SizedBox(
                                    height: 44,
                                    child: Padding(
                                      padding: const EdgeInsets.only(left: 12, right: 12),
                                      child: Row(
                                        children: [
                                          for (var index = 0; index < titles.length; index++) ...[
                                            if (index > 0) const SizedBox(width: 10),
                                            _PortraitSourceTab(
                                              title: titles[index],
                                              selected: index == widget.selectedIndex,
                                              selectionWeight: progress == null ? null : weightFor(index, progress),
                                              onTap: () => _tapTab(index),
                                            ),
                                          ],
                                        ],
                                      ),
                                    ),
                                  ),
                                );
                              }

                              final progressNotifier = widget.tabProgress;
                              if (progressNotifier == null) return strip(null);
                              return ValueListenableBuilder<double>(
                                valueListenable: progressNotifier,
                                builder: (context, progress, _) => strip(progress),
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    final notifier = widget.scrollOffset;
    if (notifier == null) return bar(48);
    return ValueListenableBuilder<double>(valueListenable: notifier, builder: (context, offset, _) => bar(offset));
  }
}

class _PortraitAction extends StatelessWidget {
  final IconData icon;
  final String label;

  /// 只显示图标（顶栏宽度放不下长文案时的降级，语义标签保留）。
  final bool iconOnly;
  final VoidCallback? onTap;
  const _PortraitAction({required this.icon, required this.label, this.iconOnly = false, this.onTap});
  @override
  Widget build(BuildContext context) {
    final color = onTap == null ? _PortraitColors.textSecondary : Colors.white;
    final button = VodPressable(
      pressedScale: 0.94,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Padding(
          // 固定尺寸：横向内边距 5、图标 18、间距 3、字号 13，
          // 与顶栏宽度实测公式一致，不靠缩放适配。
          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 7),
          child: iconOnly
              ? Icon(icon, size: 18, color: color)
              : IconLabel(
                  icon: icon,
                  iconSize: 18,
                  gap: 3,
                  label: label,
                  style: TextStyle(fontSize: 13, color: color),
                ),
        ),
      ),
    );
    // 带文字时文字本身即语义；只剩图标时补按钮语义标签。
    if (!iconOnly) return button;
    return Semantics(
      button: true,
      label: label,
      child: ExcludeSemantics(child: button),
    );
  }
}

class _PortraitSourceTab extends StatelessWidget {
  final String title;
  final bool selected;
  final VoidCallback? onTap;
  final double? selectionWeight;
  const _PortraitSourceTab({required this.title, required this.selected, this.onTap, this.selectionWeight});

  @override
  Widget build(BuildContext context) {
    final rawWeight = selectionWeight;
    final weight = rawWeight != null && rawWeight.isFinite ? rawWeight.clamp(0.0, 1.0) : (selected ? 1.0 : 0.0);
    final capsule = Container(
      height: 32,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: Color.lerp(Colors.white.withValues(alpha: 0.08), _PortraitColors.accent, weight),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: Colors.white.withValues(alpha: 0.10 * (1 - weight))),
      ),
      child: Text(
        title,
        maxLines: 1,
        style: TextStyle(
          fontSize: 15,
          height: 1.1,
          fontWeight: FontWeight.lerp(FontWeight.w400, FontWeight.w700, weight),
          color: Color.lerp(_PortraitColors.textSecondary, Colors.white, weight),
        ),
      ),
    );
    return VodPressable(
      pressedScale: 0.94,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: selectionWeight != null
            ? capsule
            : AnimatedContainer(
                duration: VodMotion.duration(context, const Duration(milliseconds: 260)),
                curve: VodMotion.curve,
                child: capsule,
              ),
      ),
    );
  }
}

/// 栏目横滑到头时的手势交接：栏目行把 overscroll 转交给分页容器，
/// 继续同方向滑就切源；栏目没滑到头时手势完全归栏目，不误触切源。
class _PortraitPagerScope extends InheritedWidget {
  final void Function(OverscrollNotification notification) onRowOverscroll;
  final void Function(ScrollEndNotification notification) onRowScrollEnd;
  const _PortraitPagerScope({required this.onRowOverscroll, required this.onRowScrollEnd, required super.child});

  static _PortraitPagerScope? of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<_PortraitPagerScope>();

  @override
  bool updateShouldNotify(_PortraitPagerScope oldWidget) => false;
}

/// 竖屏内容区左右滑切页（头条式 ViewPager 联动）：
/// 第 0 页固定「我的收藏」，其后每页一个源；Tab 胶囊/文字按
/// 滑动进度插值，Tab 栏同步滚动；源会话缓存住，滑回去不重拉，
/// 相邻页预加载避免滑过去才转圈。默认停在初始源页，不停收藏页。
class _PortraitPager extends StatefulWidget {
  final List<PluginSourceInfo> sources;
  final int initialIndex;

  /// 重建时是否落在收藏页（旋转保留）；正常进入为 false，落初始源。
  final bool initialFavorites;
  final ValueChanged<int> onSourceChanged;

  /// 停在收藏页与否回同步父级（不触发重建），旋转到大屏时保留。
  final ValueChanged<bool> onFavoritesChanged;
  final VoidCallback onOpenSettings;
  final VoidCallback? onOpenAi;

  /// 打开独立搜索页（初始源下标 + 已打开会话借用表）。
  final void Function(int initialIndex, Map<int, VodSourceSession> existingSessions) onOpenSearch;
  const _PortraitPager({
    super.key,
    required this.sources,
    required this.initialIndex,
    this.initialFavorites = false,
    required this.onSourceChanged,
    required this.onFavoritesChanged,
    required this.onOpenSettings,
    this.onOpenAi,
    required this.onOpenSearch,
  });

  @override
  State<_PortraitPager> createState() => _PortraitPagerState();
}

class _PortraitPagerState extends State<_PortraitPager> {
  // 页码：0=收藏，1 起为源（源下标 = 页码 - 1）。
  late final int _initialPage = widget.initialFavorites ? 0 : widget.initialIndex + 1;
  late final PageController _pageController = PageController(initialPage: _initialPage);
  late final ValueNotifier<double> _progress = ValueNotifier(_initialPage.toDouble());
  final ValueNotifier<double> _scrollOffset = ValueNotifier(0);
  late int _currentPage = _initialPage;

  /// 最近停留的源下标：停在收藏页时父级默认源/转横屏仍回到它。
  late int _lastSourceIndex = widget.initialIndex;

  bool get _onFavoritesPage => _currentPage == 0;

  /// 源会话缓存：加载过的源不重复请求，滑回去直接显示。
  final Map<int, Future<VodSourceSession>> _sessionFutures = {};
  final Map<int, VodSourceSession> _sessions = {};
  final Map<int, GlobalKey<_VodSourceViewState>> _pageKeys = {};

  /// 当前页入口：直播状态下禁用滑切源，其余启用。
  _VodEntry? _currentEntry;
  Drag? _rowHandoffDrag;

  /// 切源吸附物理（持有起始页状态，实例复用不重建）。
  final _SnappyPageScrollPhysics _pagePhysics = _SnappyPageScrollPhysics(parent: const BouncingScrollPhysics());

  @override
  void initState() {
    super.initState();
    _pageController.addListener(() {
      if (!_pageController.hasClients) return;
      final page = _pageController.page;
      // 未布局时 page 可能是 NaN（0/0），绝不能写进进度通知，
      // 否则 Tab 胶囊插值 floor() 红屏。只接受有限值并钳制范围。
      if (page == null || !page.isFinite || widget.sources.isEmpty) return;
      // 页数 = 源数 + 1（收藏页），进度上限即源数。
      _progress.value = page.clamp(0.0, widget.sources.length.toDouble());
    });
    _loadSession(_lastSourceIndex);
    WidgetsBinding.instance.addPostFrameCallback((_) => _preloadAdjacent(_currentPage));
  }

  @override
  void dispose() {
    _pageController.dispose();
    _progress.dispose();
    _scrollOffset.dispose();
    for (final session in _sessions.values) {
      session.dispose();
    }
    super.dispose();
  }

  Future<VodSourceSession> _loadSession(int index) {
    return _sessionFutures.putIfAbsent(index, () async {
      final session = await VodSourceSession.open(widget.sources[index]);
      _sessions[index] = session;
      // 当前源页要用它渲染；收藏页也要（打开收藏条目时作当前会话捷径）。
      if (mounted && (index == _currentPage - 1 || _onFavoritesPage)) setState(() {});
      return session;
    });
  }

  /// 预加载相邻页的源会话（收藏页本身无会话，跳过）。
  void _preloadAdjacent(int page) {
    for (final neighborPage in [page - 1, page + 1]) {
      final sourceIndex = neighborPage - 1;
      if (sourceIndex >= 0 && sourceIndex < widget.sources.length) {
        _loadSession(sourceIndex).then((_) {}, onError: (_) {});
      }
    }
  }

  bool get _swipeEnabled => _currentEntry != _VodEntry.live;

  /// 点 Tab：只有跨 Tab（跳过至少一个，距离>1）才直接切，不播滚动动画
  /// （跨多页时滚过中间页很晃）；相邻 Tab 保留滑动动画。
  /// 手指滑动切源的跟手/吸附动画、Tab 栏居中滚动动画都保留。
  void _goToPage(int page) {
    if (page == _currentPage || page < 0 || page > widget.sources.length) return;
    if (!_pageController.hasClients) return;
    if ((page - _currentPage).abs() > 1) {
      _pageController.jumpToPage(page);
    } else {
      _pageController.animateToPage(page, duration: VodMotion.duration(context, VodMotion.normal), curve: VodMotion.curve);
    }
  }

  void _onPageChanged(int page) {
    setState(() {
      _currentPage = page;
      _currentEntry = null;
      if (page > 0) _lastSourceIndex = page - 1;
    });
    _scrollOffset.value = 0;
    widget.onFavoritesChanged(page == 0);
    if (page > 0) {
      // 停收藏页不改父级默认源，滑回/转横屏仍是最近的源。
      widget.onSourceChanged(page - 1);
      _loadSession(page - 1);
    }
    _preloadAdjacent(page);
  }

  /// 栏目行滑到头继续滑：把 overscroll 喂给 PageView 的拖拽，
  /// 页面跟随手指移动，松手按分页物理吸附到相邻源或弹回。
  void _onRowOverscroll(OverscrollNotification notification) {
    if (!_swipeEnabled || notification.dragDetails == null || !_pageController.hasClients) return;
    if (!notification.overscroll.isFinite) return;
    final position = _pageController.position;
    _rowHandoffDrag ??= position.drag(
      DragStartDetails(globalPosition: notification.dragDetails!.globalPosition),
      () => _rowHandoffDrag = null,
    );
    _rowHandoffDrag?.update(
      DragUpdateDetails(globalPosition: notification.dragDetails!.globalPosition, delta: Offset(-notification.overscroll, 0)),
    );
  }

  void _onRowScrollEnd(ScrollEndNotification notification) {
    final drag = _rowHandoffDrag;
    if (drag == null) return;
    _rowHandoffDrag = null;
    drag.end(DragEndDetails(velocity: notification.dragDetails?.velocity ?? Velocity.zero));
  }

  VodSourceSession? get _currentSession => _onFavoritesPage ? null : _sessions[_currentPage - 1];

  @override
  Widget build(BuildContext context) {
    final session = _currentSession;
    return Column(
      children: [
        _PortraitTopBar(
          titles: [_favoritesTabTitle, for (final source in widget.sources) source.name],
          selectedIndex: _currentPage,
          onSelectTab: _goToPage,
          onOpenSettings: widget.onOpenSettings,
          onOpenAi: widget.onOpenAi,
          // 搜索是独立页面，收藏页也能进（在当前订阅各源里分别搜）；
          // 直播图标仍只在有直播能力的源页显示。
          showSearch: true,
          onSearch: () => widget.onOpenSearch(_onFavoritesPage ? _lastSourceIndex : _currentPage - 1, Map.of(_sessions)),
          onLive: session?.hasLive == true ? () => _pageKeys[_currentPage - 1]?.currentState?.togglePortraitEntry(_VodEntry.live) : null,
          liveSelected: _currentEntry == _VodEntry.live,
          showLive: !_onFavoritesPage && (session?.hasLive ?? false),
          onCategory: session == null ? null : () => openVodCategoryPage(context, session),
          showCategory: !_onFavoritesPage && (session?.hasCatalog ?? false),
          scrollOffset: _scrollOffset,
          tabProgress: _progress,
        ),
        Expanded(
          // 内容区硬裁剪：滚动海报不越界叠到 Tab 导航区。
          child: ClipRect(
            child: _PortraitPagerScope(
              onRowOverscroll: _onRowOverscroll,
              onRowScrollEnd: _onRowScrollEnd,
              child: NotificationListener<ScrollNotification>(
                onNotification: (notification) {
                  if (notification.metrics.axis == Axis.vertical && notification.depth == 0) {
                    if (notification.metrics.pixels.isFinite) _scrollOffset.value = notification.metrics.pixels;
                  }
                  // 记录切源拖动起始页，吸附物理据此判断方向与阈值。
                  if (notification.metrics.axis == Axis.horizontal &&
                      notification.depth == 0 &&
                      notification is ScrollStartNotification &&
                      notification.dragDetails != null &&
                      _pageController.hasClients) {
                    final startPage = _pageController.page;
                    _pagePhysics.dragStartPage = startPage != null && startPage.isFinite ? startPage : null;
                  }
                  return false;
                },
                child: PageView.builder(
                  controller: _pageController,
                  // 相邻页提前构建：滑过去先看到骨架/内容，不白屏等待。
                  allowImplicitScrolling: true,
                  physics: _swipeEnabled ? _pagePhysics : const NeverScrollableScrollPhysics(),
                  // 收藏页 + 各源页，滑切手势把收藏也算一页。
                  itemCount: widget.sources.length + 1,
                  onPageChanged: _onPageChanged,
                  itemBuilder: (context, page) => _buildPage(page),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildPage(int page) {
    if (page == 0) {
      return _KeepAlivePage(
        child: _FavoritesView(session: _sessions[_lastSourceIndex], onBrowseHome: () => _goToPage(_lastSourceIndex + 1)),
      );
    }
    final index = page - 1;
    return FutureBuilder<VodSourceSession>(
      future: _loadSession(index),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const VodSkeleton(sectionRows: true);
        }
        if (snapshot.hasError) {
          return VodErrorState(
            title: S.current.vodSourceLoadFailed,
            error: snapshot.error,
            onRetry: () => setState(() {
              _sessionFutures.remove(index);
              _loadSession(index);
            }),
          );
        }
        final session = snapshot.data!;
        final key = _pageKeys.putIfAbsent(index, () => GlobalKey<_VodSourceViewState>());
        // 页保活：滑走再滑回来内容不重拉、滚动位置保留。
        return _KeepAlivePage(
          child: _VodSourceView(
            key: key,
            session: session,
            sources: widget.sources,
            sourceIndex: index,
            onSelectSource: (sourceIndex) => _goToPage(sourceIndex + 1),
            onOpenCategory: () => openVodCategoryPage(context, session),
            onOpenSettings: widget.onOpenSettings,
            onOpenSearch: () => widget.onOpenSearch(index, Map.of(_sessions)),
            showPortraitTopBar: false,
            onEntryChanged: (entry) {
              if (page == _currentPage) setState(() => _currentEntry = entry);
            },
          ),
        );
      },
    );
  }
}

class _KeepAlivePage extends StatefulWidget {
  final Widget child;
  const _KeepAlivePage({required this.child});

  @override
  State<_KeepAlivePage> createState() => _KeepAlivePageState();
}

class _KeepAlivePageState extends State<_KeepAlivePage> with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}

class _VodSourceView extends StatefulWidget {
  final VodSourceSession session;
  final List<PluginSourceInfo> sources;
  final int sourceIndex;
  final ValueChanged<int> onSelectSource;

  /// 打开独立分类页（分类不再是首页内层模式）。
  final VoidCallback? onOpenCategory;
  final VoidCallback onOpenSettings;

  /// 打开独立搜索页。
  final VoidCallback onOpenSearch;

  /// 竖屏分页切源时 Tab 栏在 PageView 外统一绘制，页内不再重复。
  final bool showPortraitTopBar;

  /// 入口（首页/直播）变化通知分页容器，用于禁用/启用滑切源。
  final ValueChanged<_VodEntry?>? onEntryChanged;

  /// 横屏顶栏由父级固定绘制时为 true：页内只渲染内容区，
  /// 入口由父级通过 [controlledEntry] 控制。
  final bool hideTopBar;
  final _VodEntry? controlledEntry;
  const _VodSourceView({
    super.key,
    required this.session,
    required this.sources,
    required this.sourceIndex,
    required this.onSelectSource,
    this.onOpenCategory,
    required this.onOpenSettings,
    required this.onOpenSearch,
    this.showPortraitTopBar = true,
    this.onEntryChanged,
    this.hideTopBar = false,
    this.controlledEntry,
  });

  @override
  State<_VodSourceView> createState() => _VodSourceViewState();
}

class _VodSourceViewState extends State<_VodSourceView> {
  late final List<_VodEntry> _entries;
  _VodEntry? _entry;

  /// 竖屏自带 Tab 行时（非分页容器）是否停在收藏 Tab。
  bool _showPortraitFavorites = false;

  /// 竖屏内容纵向滚动偏移，驱动 Tab 栏背景渐变。
  final ValueNotifier<double> _scrollOffset = ValueNotifier(0);

  @override
  void dispose() {
    _scrollOffset.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _entries = _entriesForSession(widget.session);
    _entry = _entries.where((e) => e != _VodEntry.catalog).firstOrNull;
  }

  /// 当前入口：横屏受控于父级顶栏，竖屏用内部状态。
  _VodEntry? get _effectiveEntry => widget.hideTopBar ? widget.controlledEntry : _entry;

  void _setEntry(_VodEntry? entry) {
    setState(() => _entry = entry);
    widget.onEntryChanged?.call(entry);
  }

  Widget _content([_VodEntry? entry]) {
    final effective = entry ?? _effectiveEntry;
    // 入口切换（首页/分类/搜索/直播）内容淡入上浮，不硬切。
    return VodFadeSlideIn(
      key: ValueKey('entry-$effective-${widget.session.info.id}'),
      child: switch (effective) {
        _VodEntry.home => _HomeSectionsView(session: widget.session),
        _VodEntry.live => _LiveView(session: widget.session),
        // 只有分类的源：首页无内容入口，给打开独立分类页的空状态。
        _VodEntry.catalog || null => VodEmptyState(
          icon: Icons.grid_view_outlined,
          message: S.current.vodNoBrowsableContent,
          actionLabel: widget.session.hasCatalog ? S.current.vodCategories : null,
          onAction: widget.session.hasCatalog ? widget.onOpenCategory : null,
        ),
      },
    );
  }

  /// 竖屏默认落点：有首页进首页；没有首页退回直播；
  /// 只有分类的源落空状态，点按钮进独立分类页。
  _VodEntry? get _portraitDefaultEntry {
    for (final entry in [_VodEntry.home, _VodEntry.live]) {
      if (_entries.contains(entry)) return entry;
    }
    return null;
  }

  _VodEntry? get currentEntry => _effectiveEntry;
  _VodEntry? get portraitDefaultEntry => _portraitDefaultEntry;

  void togglePortraitEntry(_VodEntry entry) {
    _setEntry(_entry == entry ? _portraitDefaultEntry : entry);
  }

  void _togglePortraitEntry(_VodEntry entry) => togglePortraitEntry(entry);

  @override
  Widget build(BuildContext context) {
    final form = vodFormOf(context);
    if (form.isPortrait) {
      // 竖屏：文字源 Tab 即标题栏，默认首页内容；分类/直播收进
      // Tab 行右侧功能按钮（分类弹出独立页），搜索打开独立页面。
      final effectiveEntry = _entry == _VodEntry.catalog ? _portraitDefaultEntry : _entry;
      if (!widget.showPortraitTopBar) return _content(effectiveEntry);
      return Column(
        children: [
          _PortraitTopBar(
            titles: [_favoritesTabTitle, for (final source in widget.sources) source.name],
            selectedIndex: _showPortraitFavorites ? 0 : widget.sourceIndex + 1,
            onSelectTab: (index) {
              if (index == 0) {
                setState(() => _showPortraitFavorites = true);
              } else {
                setState(() => _showPortraitFavorites = false);
                if (index - 1 != widget.sourceIndex) widget.onSelectSource(index - 1);
              }
            },
            onOpenSettings: widget.onOpenSettings,
            // 搜索是独立页面，收藏页也能进；直播只在有能力的源页显示。
            showSearch: true,
            onSearch: widget.onOpenSearch,
            onLive: widget.session.hasLive ? () => _togglePortraitEntry(_VodEntry.live) : null,
            liveSelected: effectiveEntry == _VodEntry.live,
            showLive: !_showPortraitFavorites && widget.session.hasLive,
            onCategory: widget.onOpenCategory,
            showCategory: !_showPortraitFavorites && widget.session.hasCatalog,
            scrollOffset: _scrollOffset,
          ),
          Expanded(
            // 内容区硬裁剪：滚动海报不越界叠到 Tab 导航区。
            child: ClipRect(
              child: NotificationListener<ScrollNotification>(
                onNotification: (notification) {
                  // 只认纵向主滚动，栏目横滑不影响 Tab 栏背景。
                  if (notification.metrics.axis == Axis.vertical && notification.depth == 0) {
                    if (notification.metrics.pixels.isFinite) _scrollOffset.value = notification.metrics.pixels;
                  }
                  return false;
                },
                child: _showPortraitFavorites
                    ? _FavoritesView(session: widget.session, onBrowseHome: () => setState(() => _showPortraitFavorites = false))
                    : _content(effectiveEntry),
              ),
            ),
          ),
        ],
      );
    }
    // 横屏/TV：顶栏由父级固定在内容区外，页内只渲染内容区。
    return _content();
  }
}

/// 最近一次详情跳转（源 + 条目 + 时刻）：只防同一张卡在入场过渡
/// 期间被连点/遥控重复确认叠出两页。不能用「详情页开着就全程
/// 占用」的布尔锁——push 的 Future 要等页面 pop 才完成，锁会
/// 占满整个详情页生命周期。详情页内点相关推荐不走这里：
/// 在当前详情页内切换新片（见 VodDetailPage._switchToRelated），
/// 栈中始终只有一个详情页。
String _lastDetailOpenKey = '';
DateTime? _lastDetailOpenAt;

Future<void> openVodDetail(BuildContext context, VodSourceSession session, VodItem item) async {
  final key = '${session.info.id}\n${item.id}';
  final now = DateTime.now();
  final lastAt = _lastDetailOpenAt;
  // 同一条目 700ms 内重复触发视为连点（入场过渡 340ms，期间
  // 下层卡片仍可能收到第二次点击/确认）；不同条目一律放行。
  if (key == _lastDetailOpenKey && lastAt != null && now.difference(lastAt) < const Duration(milliseconds: 700)) return;
  _lastDetailOpenKey = key;
  _lastDetailOpenAt = now;
  await Navigator.of(context).push(
    VodPageRoute(
      builder: (_) => VodDetailPage(session: session, item: item),
    ),
  );
}

/// 竖屏切源吸附物理：慢滑跟手（拖动本身不拦截），松手吸附更干脆——
/// 拖过约 18% 页宽就吸附到相邻源（不必拖过半屏），
/// 轻 flick（速度够）同理；只蹭一点点则弹回原页，不误触切源。
/// 起始页由分页容器在手势开始时写入 [dragStartPage]，
/// 这样「往回拖」与「往前拖」方向不会混淆。
// ignore: must_be_immutable -- 持有拖动起始页状态，实例由分页容器复用
class _SnappyPageScrollPhysics extends PageScrollPhysics {
  _SnappyPageScrollPhysics({super.parent});

  /// 本次拖动开始时的页码（分页容器写入，吸附后清掉）。
  double? dragStartPage;

  @override
  _SnappyPageScrollPhysics applyTo(ScrollPhysics? ancestor) {
    // 必须返回同一实例，dragStartPage 才能跨 build 保留。
    return this;
  }

  @override
  Simulation? createBallisticSimulation(ScrollMetrics position, double velocity) {
    // 未布局/尺寸为 0 时 pixels/viewport/velocity 可能非有限，
    // 此时不做吸附计算，交给父类物理，避免 NaN 进弹簧模拟红屏。
    if (!velocity.isFinite || !position.pixels.isFinite || !position.viewportDimension.isFinite) {
      dragStartPage = null;
      return null;
    }
    if ((velocity <= 0 && position.pixels <= position.minScrollExtent) || (velocity >= 0 && position.pixels >= position.maxScrollExtent)) {
      dragStartPage = null;
      return super.createBallisticSimulation(position, velocity);
    }
    final viewport = position.viewportDimension;
    if (viewport <= 0) {
      dragStartPage = null;
      return null;
    }
    final page = position.pixels / viewport;
    if (!page.isFinite) {
      dragStartPage = null;
      return null;
    }
    final rawStart = dragStartPage;
    final start = rawStart != null && rawStart.isFinite ? rawStart : null;
    dragStartPage = null;
    double targetPage;
    if (velocity.abs() >= 140) {
      // 有明确甩动方向：吸附到该方向的相邻页。
      targetPage = velocity > 0 ? page.floorToDouble() + 1 : page.ceilToDouble() - 1;
      if ((targetPage - page).abs() < 0.02) targetPage += velocity > 0 ? 1 : -1;
    } else if (start != null) {
      // 慢滑松手：拖过阈值吸附到相邻页，没拖够弹回起始页。
      final delta = page - start;
      if (delta > 0.18) {
        targetPage = start.roundToDouble() + 1;
      } else if (delta < -0.18) {
        targetPage = start.roundToDouble() - 1;
      } else {
        targetPage = start.roundToDouble();
      }
    } else {
      targetPage = page.roundToDouble();
    }
    final maxExtent = position.maxScrollExtent;
    final maxPage = maxExtent.isFinite && maxExtent > 0 ? maxExtent / viewport : targetPage;
    targetPage = _finiteOr(targetPage).clamp(0.0, _finiteOr(maxPage));
    final target = targetPage * viewport;
    if (!target.isFinite || (target - position.pixels).abs() < 0.5) return null;
    return ScrollSpringSimulation(spring, position.pixels, target, velocity, tolerance: toleranceFor(position));
  }
}

bool _quickPlayOpening = false;

/// 长按菜单「立即播放」：拉详情后直接进播放页，
/// 有续播记录回到上次线路/集/秒数，否则第一条有集的线路第一集。
/// 拉取失败统一提示，不白屏、不叠页。
Future<void> playVodItemQuickly(BuildContext context, VodSourceSession session, VodItem item) async {
  // 只防快速播放自身连点叠页；详情页开着时从相关推荐长按
  // 「立即播放」也要能播，不能被详情跳转挡住。
  if (_quickPlayOpening) return;
  _quickPlayOpening = true;
  try {
    final VodDetail detail;
    try {
      detail = await session.detail(item.id);
    } catch (e) {
      if (context.mounted) showVodToast(context, S.current.vodPlaybackFailedWithError(vodFriendlyError(e)), kind: AppToastKind.error);
      return;
    }
    if (!context.mounted) return;
    final history = PlaybackHistory.forMedia(session.info.id, detail.id) ?? PlaybackHistory.forMedia(session.info.id, item.id);
    var playlistIndex = detail.playlists.indexWhere((e) => e.episodes.isNotEmpty);
    var episodeIndex = 0;
    Duration? resume;
    if (history != null && !history.finished) {
      for (var p = 0; p < detail.playlists.length; p++) {
        final episodes = detail.playlists[p].episodes;
        var index = history.episodeId.isEmpty ? -1 : episodes.indexWhere((e) => e.id == history.episodeId);
        if (index < 0 && detail.playlists[p].id == history.playlistId && history.episodeIndex < episodes.length) {
          index = history.episodeIndex;
        }
        if (index >= 0 && !episodes[index].locked) {
          playlistIndex = p;
          episodeIndex = index;
          if (history.isResumable) resume = Duration(seconds: history.positionSec);
          break;
        }
      }
    }
    if (playlistIndex < 0) {
      showVodToast(context, S.current.vodNoPlayableEpisodes);
      return;
    }
    final playlist = detail.playlists[playlistIndex];
    if (playlist.episodes[episodeIndex].locked) {
      final firstUnlocked = playlist.episodes.indexWhere((e) => !e.locked);
      if (firstUnlocked < 0) {
        showVodToast(context, S.current.vodNoPlayableEpisodes);
        return;
      }
      episodeIndex = firstUnlocked;
      resume = null;
    }
    final title = detail.title.isEmpty ? item.title : detail.title;
    final coverRef = detail.cover.isNotEmpty
        ? VodImageRef(url: detail.cover, headers: detail.coverHeaders, transform: detail.coverTransform)
        : item.coverRef;
    final effectiveCover = coverRef.url.isNotEmpty
        ? coverRef
        : VodImageRef(url: detail.backdrop, headers: detail.backdropHeaders, transform: detail.backdropTransform);
    await Navigator.of(context).push(
      VodPageRoute(
        builder: (_) => VodPlayerPage(
          session: session,
          title: title,
          episodes: playlist.episodes,
          initialIndex: episodeIndex,
          startPosition: resume,
          historyContext: PlaybackHistoryContext(
            sourceId: session.info.id,
            sourceName: session.name,
            mediaId: detail.id,
            playlistId: playlist.id,
            title: title,
            cover: effectiveCover.url,
            coverHeaders: effectiveCover.headers,
            coverTransform: effectiveCover.transform,
          ),
          resolve: (index, serverId, {refresh = false}) => session.resolvePlayback(
            mediaId: detail.id,
            episodeId: playlist.episodes[index].id,
            playlistId: playlist.id,
            serverId: serverId,
            reason: refresh ? 'refresh' : 'play',
          ),
        ),
      ),
    );
  } finally {
    _quickPlayOpening = false;
  }
}

/// 解析收藏/历史条目对应的源会话并执行 [action]：
/// 当前源就是它则直接用当前会话；否则在全部订阅里找源、临时开会话，
/// 动作结束后释放（不改当前激活订阅，首页不被拽走）。
/// 源被关闭/隐藏/删除时提示原因，不崩溃。
Future<void> _withSavedSession(
  BuildContext context, {
  required VodSourceSession? currentSession,
  required String sourceId,
  String subscriptionUrl = '',
  required Future<void> Function(VodSourceSession session) action,
}) async {
  if (currentSession != null && currentSession.info.id == sourceId) {
    await action(currentSession);
    return;
  }
  final found = PluginStore.lookupSource(sourceId, preferredSubscriptionUrl: subscriptionUrl);
  if (found == null) {
    if (context.mounted) showVodToast(context, S.current.vodSourceDeleted, kind: AppToastKind.error);
    return;
  }
  if (!found.enabled) {
    if (context.mounted) showVodToast(context, S.current.vodSourceDisabled, kind: AppToastKind.error);
    return;
  }
  if (!found.visible) {
    if (context.mounted) showVodToast(context, S.current.vodSourceNotVisible, kind: AppToastKind.error);
    return;
  }
  VodSourceSession? session;
  try {
    session = await VodSourceSession.open(found.info);
  } catch (e) {
    if (context.mounted) showVodToast(context, S.current.vodSourceLoadFailedWithError(vodFriendlyError(e)), kind: AppToastKind.error);
    return;
  }
  if (!context.mounted) {
    session.dispose();
    return;
  }
  try {
    await action(session);
  } finally {
    session.dispose();
  }
}

/// 打开收藏/观看历史里的作品详情（切换到对应源会话）。
Future<void> openSavedVodItem(
  BuildContext context, {
  required VodSourceSession? currentSession,
  required String sourceId,
  required String mediaId,
  required String title,
  required String cover,
  Map<String, String> coverHeaders = const {},
  VodImageTransform? coverTransform,
  String subscriptionUrl = '',
}) {
  final item = VodItem(id: mediaId, title: title, cover: cover, coverHeaders: coverHeaders, coverTransform: coverTransform);
  return _withSavedSession(
    context,
    currentSession: currentSession,
    sourceId: sourceId,
    subscriptionUrl: subscriptionUrl,
    action: (session) => openVodDetail(context, session, item),
  );
}

/// 立即播放收藏/观看历史里的作品（切换到对应源会话后直达播放页）。
Future<void> playSavedVodItem(
  BuildContext context, {
  required VodSourceSession? currentSession,
  required String sourceId,
  required String mediaId,
  required String title,
  required String cover,
  Map<String, String> coverHeaders = const {},
  VodImageTransform? coverTransform,
  String subscriptionUrl = '',
}) {
  final item = VodItem(id: mediaId, title: title, cover: cover, coverHeaders: coverHeaders, coverTransform: coverTransform);
  return _withSavedSession(
    context,
    currentSession: currentSession,
    sourceId: sourceId,
    subscriptionUrl: subscriptionUrl,
    action: (session) => playVodItemQuickly(context, session, item),
  );
}

/// 海报长按快捷菜单：立即播放 / 查看详情 / 收藏切换，
/// 可追加额外动作（如移除收藏、删除记录）。
/// 竖屏底部抽屉；横屏/TV 居中对话框，选项可遥控聚焦。
Future<void> showVodPosterMenu(
  BuildContext context, {
  required VodSourceSession? session,
  required VodItem item,
  List<({IconData icon, String label, VoidCallback action})> extraActions = const [],

  /// 完整自定义动作（收藏/历史等跨源条目用，动作自带切源逻辑）；
  /// 传入后忽略默认的立即播放/详情/收藏三项。
  List<({IconData icon, String label, VoidCallback action})>? actionsOverride,

  /// 「查看详细」的自定义打开方式：详情页相关推荐长按时传入
  /// 页内切换，避免再 push 一个详情页；不传则正常 push。
  VoidCallback? onOpenDetail,
}) async {
  final form = vodFormOf(context);
  final favorite = session != null && VodFavorites.isFavorite(session.info.id, item.id);
  // 默认三项依赖当前源会话；收藏页等跨源场景传 actionsOverride，
  // 此时 session 可为空，默认动作不会被构建/执行。
  final actions =
      actionsOverride ??
      <({IconData icon, String label, VoidCallback action})>[
        (icon: Icons.play_arrow, label: S.current.vodPlayNow, action: () => playVodItemQuickly(context, session!, item)),
        (icon: Icons.info_outline, label: S.current.vodViewDetails, action: onOpenDetail ?? () => openVodDetail(context, session!, item)),
        (
          icon: favorite ? Icons.favorite : Icons.favorite_border,
          label: favorite ? S.current.vodUnfavorite : S.current.vodFavorite,
          action: () async {
            final now = await VodFavorites.toggle(
              FavoriteEntry(
                sourceId: session!.info.id,
                sourceName: session.name,
                mediaId: item.id,
                title: item.title,
                cover: item.cover,
                coverHeaders: item.coverHeaders,
                coverTransform: item.coverTransform,
              ),
            );
            if (context.mounted) {
              showVodToast(
                context,
                now ? S.current.vodFavorited : S.current.vodFavoriteRemoved,
                kind: now ? AppToastKind.success : AppToastKind.info,
              );
            }
          },
        ),
        ...extraActions,
      ];
  if (form.isPortrait) {
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: VodColors.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (sheetContext) => SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                item.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              for (final action in actions)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(action.icon, color: VodColors.accent),
                  title: Text(action.label, style: const TextStyle(fontSize: 16)),
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    action.action();
                  },
                ),
            ],
          ),
        ),
      ),
    );
    return;
  }
  await showDialog<void>(
    context: context,
    builder: (dialogContext) => Dialog(
      backgroundColor: VodColors.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: form.isTv ? 460 : 380),
        child: Padding(
          padding: EdgeInsets.all(form.isTv ? 28 : 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                item.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: form.isTv ? 24 : 19, fontWeight: FontWeight.w700),
              ),
              SizedBox(height: form.isTv ? 20 : 14),
              for (var i = 0; i < actions.length; i++) ...[
                if (i > 0) const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  child: _PosterMenuOption(
                    icon: actions[i].icon,
                    label: actions[i].label,
                    autofocus: i == 0,
                    onTap: () {
                      Navigator.of(dialogContext).pop();
                      actions[i].action();
                    },
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    ),
  );
}

class _PosterMenuOption extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool autofocus;
  final VoidCallback onTap;
  const _PosterMenuOption({required this.icon, required this.label, this.autofocus = false, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final form = vodFormOf(context);
    return AppFocusable(
      focusRadius: 14,
      autofocus: autofocus,
      tapToSelect: false,
      semanticLabel: label,
      onSelect: onTap,
      builder: (context, state, child) => GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: VodMotion.duration(context, VodMotion.normal),
          curve: VodMotion.curve,
          padding: EdgeInsets.symmetric(horizontal: 18, vertical: form.isTv ? 16 : 12),
          decoration: BoxDecoration(
            color: state.focused ? VodColors.accent : VodColors.surfaceHigh,
            borderRadius: BorderRadius.circular(14),
          ),
          child: IconLabel(
            icon: icon,
            iconSize: form.isTv ? 26 : 22,
            gap: 12,
            label: label,
            style: TextStyle(fontSize: form.isTv ? 20 : 16, fontWeight: FontWeight.w600, color: Colors.white),
          ),
        ),
      ),
      child: const SizedBox.shrink(),
    );
  }
}

/// 海报卡：圆角封面、评分角标、更新标记、标题与副标题。
/// 竖屏纯触摸，大屏遥控聚焦放大描边。
class VodPosterCard extends StatelessWidget {
  final VodItem item;
  final VoidCallback onTap;

  /// 长按快捷菜单（触摸长按 / TV 遥控长按确认键）；为空则无长按。
  final VoidCallback? onLongPress;
  final bool autofocus;

  /// 外部焦点节点 / TV 方向键拦截（收藏页标题行与海报行互通落焦用）。
  final FocusNode? focusNode;
  final bool Function(TraversalDirection direction)? onDirection;

  /// 观看进度 0–1（观看历史卡用），>0 时海报底部显示进度条。
  final double progress;

  /// 竖屏紧凑卡：海报严格 2:3、评分在右上角、更新标记在左下角。
  /// 竖屏首页栏目行与分类网格共用同一款卡，布局一致；
  /// 横屏/TV 走大屏卡。
  final bool portraitHome;
  const VodPosterCard({
    super.key,
    required this.item,
    required this.onTap,
    this.onLongPress,
    this.autofocus = false,
    this.focusNode,
    this.onDirection,
    this.portraitHome = false,
    this.progress = 0,
  });

  String get _portraitSubtitle {
    if (item.subtitle.isNotEmpty) return item.subtitle;
    final genre = item.tags.isNotEmpty ? item.tags.take(2).join(' / ') : item.typeLabel;
    final parts = [if (item.year > 0) '${item.year}', genre, item.region].where((e) => e.isNotEmpty).toList();
    if (parts.isNotEmpty) return parts.join(' · ');
    return item.badge.isEmpty ? item.statusLabel : '';
  }

  String get _portraitBadge => item.badge.isNotEmpty ? item.badge : item.statusLabel;

  @override
  Widget build(BuildContext context) {
    if (portraitHome) {
      return VodPressable(
        child: InkWell(
          onTap: onTap,
          onLongPress: onLongPress,
          borderRadius: BorderRadius.circular(8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AspectRatio(
                aspectRatio: 2 / 3,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      VodCoverImage(
                        url: item.cover,
                        headers: item.coverHeaders,
                        transform: item.coverTransform,
                        cacheWidth: 360,
                        fallbackText: item.title,
                      ),
                      const Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        height: 36,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [Colors.transparent, Colors.black54],
                            ),
                          ),
                        ),
                      ),
                      if (item.score > 0)
                        Positioned(
                          right: 5,
                          top: 5,
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                            decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.62), borderRadius: BorderRadius.circular(5)),
                            child: Text(
                              item.score.toStringAsFixed(1),
                              style: const TextStyle(fontSize: 11, height: 1.2, fontWeight: FontWeight.w700, color: Color(0xFFFFB020)),
                            ),
                          ),
                        ),
                      if (progress > 0)
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 0,
                          child: AppLoadingBar(value: progress.clamp(0.0, 1.0), height: 3, trackColor: Colors.black54, borderRadius: 0),
                        ),
                      if (_portraitBadge.isNotEmpty)
                        Positioned(
                          left: 5,
                          bottom: 5,
                          child: Container(
                            constraints: const BoxConstraints(maxWidth: 120),
                            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                            decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.62), borderRadius: BorderRadius.circular(5)),
                            child: Text(
                              _portraitBadge,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 11, height: 1.2, color: Colors.white),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                item.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 14, height: 1.2, fontWeight: FontWeight.w500, color: Colors.white),
              ),
              if (_portraitSubtitle.isNotEmpty)
                Text(
                  _portraitSubtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12, height: 1.25, color: _PortraitColors.textSecondary),
                ),
            ],
          ),
        ),
      );
    }
    return VodFocusShell(
      // 与整卡底面 12 圆角一致（原靠默认值，写明防漂移）。
      radius: 12,
      autofocus: autofocus,
      focusNode: focusNode,
      onDirection: onDirection,
      onTap: onTap,
      onLongPress: onLongPress,
      reserveFocusScaleSpace: true,
      // 整卡底面：焦点框完整包住海报+标题，标题区不再透明被
      // spotlight 选中底色糊住；圆角与焦点框一致贴边。
      child: DecoratedBox(
        decoration: BoxDecoration(color: VodColors.surface, borderRadius: BorderRadius.circular(12)),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: ClipRRect(
                  borderRadius: const BorderRadius.vertical(top: Radius.circular(12)),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      VodCoverImage(
                        url: item.cover,
                        headers: item.coverHeaders,
                        transform: item.coverTransform,
                        cacheWidth: 420,
                        fallbackText: item.title,
                      ),
                      // 底部渐变托住角标文字
                      const Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        height: 44,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [Colors.transparent, Colors.black87],
                            ),
                          ),
                        ),
                      ),
                      if (item.score > 0)
                        Positioned(
                          left: 6,
                          top: 6,
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.72), borderRadius: BorderRadius.circular(6)),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.star, size: 12, color: VodColors.score),
                                const SizedBox(width: 2),
                                Text(
                                  item.score.toStringAsFixed(1),
                                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: VodColors.score),
                                ),
                              ],
                            ),
                          ),
                        ),
                      if (item.badge.isNotEmpty)
                        Positioned(
                          right: 6,
                          bottom: 6,
                          child: Text(item.badge, style: const TextStyle(fontSize: 11, color: Colors.white)),
                        ),
                      if (progress > 0)
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 0,
                          child: AppLoadingBar(value: progress.clamp(0.0, 1.0), height: 3, trackColor: Colors.black54, borderRadius: 0),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              // 标题左右各留 8、底部留 6：悬停/聚焦描边框住整卡时，
              // 剧名不紧贴框线。文字区总高与 metrics.cardTextHeight 对齐。
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: VodLandscapeMetrics.of(context).cardTitleSize, height: 1.25, fontWeight: FontWeight.w500),
                    ),
                    if (item.cardSubtitle.isNotEmpty)
                      Text(
                        item.cardSubtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: VodLandscapeMetrics.of(context).cardSubtitleSize,
                          height: 1.3,
                          color: VodColors.textSecondary,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PosterGrid extends StatefulWidget {
  final List<VodItem> items;
  final VodSourceSession session;

  /// 竖屏下拉刷新；大屏传 null（遥控没有下拉手势）。
  final Future<void> Function()? onRefresh;

  /// 加载更多（分页游标），null 表示没有下一页。
  final VoidCallback? onLoadMore;
  final bool loadingMore;

  /// 加载更多失败（已有内容保留，底部提示可重试）。
  final Object? loadMoreError;

  /// 网格所在窗格实际宽（分类页大屏左栏筛选时右侧窗格宽）；
  /// null = 全宽旧行为。列数/卡宽按它反推，不再按整屏算，
  /// 否则左栏占宽后列数偏多、卡被挤细。
  final double? availableWidth;
  const _PosterGrid({
    required this.items,
    required this.session,
    this.onRefresh,
    this.onLoadMore,
    this.loadingMore = false,
    this.loadMoreError,
    this.availableWidth,
  });

  @override
  State<_PosterGrid> createState() => _PosterGridState();
}

class _PosterGridState extends State<_PosterGrid> {
  final ScrollController _scroll = ScrollController();
  final ValueNotifier<bool> _showBackToTop = ValueNotifier(false);

  @override
  void dispose() {
    _scroll.dispose();
    _showBackToTop.dispose();
    super.dispose();
  }

  bool _onScroll(ScrollNotification notification) {
    if (notification.metrics.axis != Axis.vertical) return false;
    final metrics = notification.metrics;
    // 竖屏滚过约一屏半出现回到顶部。
    _showBackToTop.value = metrics.pixels > metrics.viewportDimension * 1.5;
    // 滚动接近底部自动加载下一页，不再常驻「加载更多」按钮；
    // TV 遥控焦点下移带动滚动，同样触发。
    _maybeLoadMore(metrics);
    return false;
  }

  void _maybeLoadMore(ScrollMetrics metrics) {
    if (widget.onLoadMore == null || widget.loadingMore || widget.loadMoreError != null) return;
    if (!metrics.pixels.isFinite || !metrics.maxScrollExtent.isFinite || !metrics.viewportDimension.isFinite) return;
    if (metrics.pixels > metrics.maxScrollExtent - metrics.viewportDimension * 0.8) {
      widget.onLoadMore!();
    }
  }

  @override
  void didUpdateWidget(_PosterGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    _scheduleFillCheck();
  }

  @override
  void initState() {
    super.initState();
    _scheduleFillCheck();
  }

  /// 内容不满一屏（滚不动）但还有下一页时，自动补加载，
  /// 否则没有滚动事件、永远触发不了下一页。
  void _scheduleFillCheck() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      _maybeLoadMore(_scroll.position);
    });
  }

  @override
  Widget build(BuildContext context) {
    final form = vodFormOf(context);
    final metrics = VodLandscapeMetrics.of(context);
    // 列数按内容区实际宽反推（顶栏布局全宽；分类页左栏筛选时
    // 按右侧窗格宽扣左右内边距），竖屏保持旧列数。
    final pad = form.isPortrait ? form.pagePadding : metrics.pagePadding;
    // 左栏窗格内左侧内边距收窄（左栏已有右内边距与分隔线），
    // 右侧仍留页面边距；全宽时左右同为页面边距，旧行为不变。
    final leftPad = widget.availableWidth == null ? pad : (metrics.compactHeight ? 14.0 : 20.0);
    final avail = widget.availableWidth == null
        ? metrics.contentWidth
        : (widget.availableWidth! - leftPad - pad).clamp(160.0, double.infinity);
    final columns = form.isPortrait ? form.posterColumns(metrics.screen.width) : metrics.posterColumnsFor(avail);
    // 竖屏网格与首页栏目行同款卡：海报 2:3 + 文字区 40，
    // 宽高比按实际卡宽推导（旧写死 0.60 与骨架/真实卡都对不上，
    // 加载完成跳动、海报比例被压）。
    final portraitCardWidth = (metrics.screen.width - pad * 2 - 12 * (columns - 1)) / columns;
    Widget grid = NotificationListener<ScrollNotification>(
      onNotification: _onScroll,
      child: GridView.builder(
        // 放大+微光不被网格视口裁切。
        clipBehavior: Clip.none,
        // 缓存两行高：默认 250 小于一行海报高，往下滚后上一行
        // 被回收，上移在内容区找不到候选就直接跳 Tab/页眉，
        // 还没滚回顶部。留住上方两行，上移逐行走并滚动揭示。
        scrollCacheExtent: ScrollCacheExtent.pixels(
          (metrics.gridCardWidth(avail) * 1.5 + metrics.cardTextHeight + metrics.gridMainSpacing) * 2,
        ),
        controller: _scroll,
        // 惯性滚动 + 弹性回弹，不生硬停住。
        physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
        padding: EdgeInsets.fromLTRB(leftPad, metrics.compactHeight ? 10 : 14, pad, 20),
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: columns,
          crossAxisSpacing: form.isPortrait ? 12 : metrics.gridSpacing,
          mainAxisSpacing: form.isPortrait ? 16 : metrics.gridMainSpacing,
          childAspectRatio: form.isPortrait
              ? portraitCardWidth / (portraitCardWidth * 1.5 + 40)
              : metrics.gridAspectFor(metrics.gridCardWidth(avail)),
        ),
        itemCount: widget.items.length,
        itemBuilder: (context, index) {
          // 预加载下一行相邻封面，滑下去不白等（去重+封顶在工具里）。
          VodCoverPrecache.precache(
            context,
            widget.items.skip(index + columns).take(columns).map((e) => e.coverRef),
            cacheWidth: form.isPortrait ? 360 : 420,
          );
          return VodFadeSlideIn(
            index: index,
            id: 'grid-${widget.session.info.id}-${widget.items[index].id}',
            child: VodPosterCard(
              item: widget.items[index],
              // 竖屏分类网格与首页栏目行同款紧凑卡（角标位置/标题间距一致）。
              portraitHome: form.isPortrait,
              autofocus: form.usesRemoteFocus && index == 0,
              // 首行上移先滚到顶，到顶才离开内容区进 Tab/页眉。
              onDirection: index < columns ? (direction) => _vodScrollToTopOnUp(_scroll, direction) : null,
              onTap: () => openVodDetail(context, widget.session, widget.items[index]),
              onLongPress: () => showVodPosterMenu(context, session: widget.session, item: widget.items[index]),
            ),
          );
        },
      ),
    );
    if (form.isPortrait && widget.onRefresh != null) {
      grid = RefreshIndicator(color: VodColors.accent, backgroundColor: VodColors.surface, onRefresh: widget.onRefresh!, child: grid);
    }
    if (form.isPortrait) {
      grid = Stack(
        children: [
          Positioned.fill(child: grid),
          Positioned(
            right: 16,
            bottom: 16 + MediaQuery.viewPaddingOf(context).bottom,
            child: ValueListenableBuilder<bool>(
              valueListenable: _showBackToTop,
              builder: (context, visible, _) => VodBackToTopButton(
                visible: visible,
                onTap: () => _scroll.animateTo(0, duration: VodMotion.duration(context, VodMotion.slow), curve: VodMotion.curve),
              ),
            ),
          ),
        ],
      );
    }
    // 底部只在加载中/失败时出现提示，不常驻「加载更多」按钮：
    // 滚到底自动触发下一页（见 _maybeLoadMore）。
    // 结构必须恒定：闲置时直接 return grid、加载时才包 Column
    // 会让 GridView 换父级重建，ScrollPosition 归零、首项
    // autofocus 还会把焦点拉回顶部，表现为加载更多重置到顶部。
    // 恒定 Column + 底部提示增删，滚动位置与焦点都延续。
    if (!widget.loadingMore && widget.loadMoreError == null) {
      return Column(children: [Expanded(child: grid)]);
    }
    return Column(
      children: [
        Expanded(child: grid),
        Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: widget.loadingMore
              ? const AppLoadingIndicator(size: 22, strokeWidth: 2)
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(S.current.vodLoadMoreFailed, style: TextStyle(fontSize: 13, color: VodColors.textSecondary)),
                    const SizedBox(width: 10),
                    VodChip(title: S.current.vodRetry, icon: Icons.refresh, onTap: widget.onLoadMore),
                  ],
                ),
        ),
      ],
    );
  }
}

class _AsyncBody<T> extends StatelessWidget {
  final Future<T> future;
  final Widget Function(T data) builder;
  final VoidCallback onRetry;

  /// 加载中骨架形态：栏目行 / 海报网格。
  final bool skeletonRows;

  /// 分类页首次加载骨架带分类条占位（竖屏），数据回来不跳动。
  final bool skeletonCategoryBar;
  const _AsyncBody({
    required this.future,
    required this.builder,
    required this.onRetry,
    this.skeletonRows = false,
    this.skeletonCategoryBar = false,
  });

  @override
  Widget build(BuildContext context) {
    // 兜底挂 ignore：FutureBuilder 仍收到错误走错误页，但页面在
    // 错误到达前被卸载时，插件抛错不会变成 Unhandled Exception。
    future.ignore();
    return FutureBuilder<T>(
      future: future,
      builder: (context, snapshot) {
        // 骨架→内容淡入过渡，不硬切。
        final Widget child;
        if (snapshot.connectionState == ConnectionState.waiting) {
          child = VodSkeleton(key: const ValueKey('skeleton'), sectionRows: skeletonRows, categoryBar: skeletonCategoryBar);
        } else if (snapshot.hasError) {
          child = VodErrorState(key: const ValueKey('error'), error: snapshot.error, onRetry: onRetry);
        } else {
          child = KeyedSubtree(key: const ValueKey('content'), child: builder(snapshot.data as T));
        }
        return AnimatedSwitcher(
          duration: VodMotion.duration(context, VodMotion.normal),
          switchInCurve: VodMotion.curve,
          switchOutCurve: Curves.easeInCubic,
          // 退场旧态（骨架/错误页重试按钮）不占焦点，焦点只走当前态。
          transitionBuilder: (transitionChild, animation) {
            final fade = FadeTransition(opacity: animation, child: transitionChild);
            return transitionChild.key == child.key ? fade : ExcludeFocus(child: IgnorePointer(child: fade));
          },
          child: child,
        );
      },
    );
  }
}

/// 「我的收藏」+「观看历史」本地分区数据（有才显示）。
/// 只出现在收藏 Tab 页内，源首页栏目里不再重复展示。
List<VodSection> _savedSections() {
  final favorites = VodFavorites.all();
  final history = PlaybackHistory.all();
  return [
    if (favorites.isNotEmpty)
      VodSection(
        id: '__favorites__',
        title: S.current.vodMyFavorites,
        items: [
          for (final e in favorites)
            VodItem(
              id: e.mediaId,
              title: e.title,
              cover: e.cover,
              coverHeaders: e.coverHeaders,
              coverTransform: e.coverTransform,
              subtitle: e.sourceName,
            ),
        ],
      ),
    if (history.isNotEmpty)
      VodSection(
        id: '__history__',
        title: S.current.vodWatchHistory,
        items: [
          for (final e in history)
            VodItem(
              id: e.mediaId,
              title: e.title,
              cover: e.cover,
              coverHeaders: e.coverHeaders,
              coverTransform: e.coverTransform,
              subtitle: _historySubtitle(e),
            ),
        ],
      ),
  ];
}

String _historySubtitle(PlaybackHistoryEntry entry) {
  // 历史副标题用原始集名，不拼「第 X 集」（集名可能是日期/期号）；
  // 通用词/空集名（源把每集都命名为「立即播放」）按「第 N 集」显示。
  final rawEpisode = entry.episodeLabel.trim();
  final normalized = rawEpisode.toLowerCase();
  final episode = normalized.isEmpty || normalized == '立即播放' || normalized == '播放' || normalized == 'play' || normalized == 'play now'
      ? S.current.vodEpisodeNumber('${entry.episodeIndex + 1}')
      : rawEpisode;
  if (entry.finished) return [episode, S.current.vodFinished].where((e) => e.isNotEmpty).join(' · ');
  if (entry.positionSec > 0) {
    final at = '${entry.positionSec ~/ 60}:${(entry.positionSec % 60).toString().padLeft(2, '0')}';
    return [episode, S.current.vodWatchedUpTo(at)].where((e) => e.isNotEmpty).join(' · ');
  }
  return episode.isEmpty ? entry.sourceName : episode;
}

/// 收藏/历史条目的原始记录（打开时要按源切换会话）。
({String sourceId, String subscriptionUrl, double progress})? _savedMeta(VodSection section, int index) {
  if (section.id == '__favorites__') {
    final all = VodFavorites.all();
    if (index >= all.length) return null;
    return (sourceId: all[index].sourceId, subscriptionUrl: all[index].subscriptionUrl, progress: 0.0);
  }
  if (section.id == '__history__') {
    final all = PlaybackHistory.all();
    if (index >= all.length) return null;
    return (sourceId: all[index].sourceId, subscriptionUrl: '', progress: all[index].progress);
  }
  return null;
}

/// 「我的收藏」Tab 内容页：收藏区 + 观看历史区分区展示，
/// 复用现有卡片、跨源打开详情/立即播放、长按移除逻辑。
/// [session] 只是同源打开时的捷径，可为空（条目按记录的源临时开会话）。
/// 竖屏是分页第 0 页（栏目行滑到头继续滑可切到源页）；
/// 横屏/TV 卡片可遥控聚焦，但不抢焦点——焦点留在收藏 Tab 上，
/// 按下方向键即可达卡片/空状态按钮，不困焦点。
class _FavoritesView extends StatefulWidget {
  final VodSourceSession? session;

  /// 空状态「去首页看看」动作；无可用源时为空（只留文字引导）。
  final VoidCallback? onBrowseHome;
  const _FavoritesView({required this.session, this.onBrowseHome});

  @override
  State<_FavoritesView> createState() => _FavoritesViewState();
}

class _FavoritesViewState extends State<_FavoritesView> {
  // 清理入口/空状态按钮的焦点节点：清理后被清分区的按钮随分区消失，
  // 焦点要落到剩余分区入口（或空状态按钮），不能丢在已卸载的按钮上。
  final FocusNode _clearFavoritesNode = FocusNode(debugLabel: 'clear-favorites');
  final FocusNode _clearHistoryNode = FocusNode(debugLabel: 'clear-history');
  final FocusNode _browseHomeNode = FocusNode(debugLabel: 'favorites-browse-home');
  // 每分区首张海报节点：上下显式互通落焦（见 _clearButton/_card），
  // 不靠区域 restore/entry 猜落点——从下方上移进分区时 entry 会
  // 落清理按钮、跳过海报行，逆序就断了。
  final FocusNode _firstFavoritesPosterNode = FocusNode(debugLabel: 'favorites-first-poster');
  final FocusNode _firstHistoryPosterNode = FocusNode(debugLabel: 'history-first-poster');
  final ScrollController _largeScroll = ScrollController();

  @override
  void dispose() {
    _clearFavoritesNode.dispose();
    _clearHistoryNode.dispose();
    _browseHomeNode.dispose();
    _firstFavoritesPosterNode.dispose();
    _firstHistoryPosterNode.dispose();
    _largeScroll.dispose();
    super.dispose();
  }

  bool _isFavorites(VodSection section) => section.id == '__favorites__';

  /// 分区标题右侧的一键清理入口（收藏/历史分别清理，互不影响）。
  /// 胶囊按钮：TV 遥控可聚焦（微光+放大、胶囊焦点框），竖屏触摸点按。
  FocusNode _clearNodeOf(VodSection section) => _isFavorites(section) ? _clearFavoritesNode : _clearHistoryNode;
  FocusNode _firstPosterNodeOf(VodSection section) => _isFavorites(section) ? _firstFavoritesPosterNode : _firstHistoryPosterNode;

  Widget _clearButton(BuildContext context, VodSection section, {bool isFirstSection = false, VodSection? previousSection}) {
    final favorites = _isFavorites(section);
    final form = vodFormOf(context);
    return VodChip(
      title: favorites ? S.current.vodClearFavorites : S.current.vodClearWatchHistory,
      icon: Icons.delete_outline,
      // 分区区域入口：从上方进入分区先落清理按钮（标题行在
      // 海报行上方，上下距离最近），再下移才到海报。竖屏触摸不标。
      entry: !form.isPortrait,
      focusNode: _clearNodeOf(section),
      // 上下显式逆序：下移落本分区首张海报；上移落上一分区
      // 海报（下移链的逆序），首个分区上移先滚回顶部、到顶
      // 才放行进 Tab。不靠 restore/entry：从下方进入分区时
      // entry 落清理按钮会跳过海报行，上移顺序就不是逆序。
      onDirection: (direction) {
        if (direction == TraversalDirection.down) {
          final target = _firstPosterNodeOf(section);
          if (target.context != null) {
            target.requestFocus();
            return true;
          }
          return false;
        }
        if (direction == TraversalDirection.up) {
          if (previousSection != null) {
            final target = _firstPosterNodeOf(previousSection);
            if (target.context != null) {
              target.requestFocus();
              return true;
            }
            return false;
          }
          if (isFirstSection) return _vodScrollToTopOnUp(_largeScroll, direction);
        }
        return false;
      },
      fontSize: form.isTv ? 15 : 13,
      hPadding: 14,
      onTap: () => _confirmClear(context, favorites: favorites),
    );
  }

  /// 清理前确认：TV 默认聚焦「取消」，确认键误按不会直接清掉；
  /// 返回键关弹窗不清理。清理只动对应一份数据，另一份原样保留。
  Future<void> _confirmClear(BuildContext context, {required bool favorites}) async {
    final form = vodFormOf(context);
    final label = favorites ? S.current.vodClearFavorites : S.current.vodClearWatchHistory;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => Dialog(
        backgroundColor: VodColors.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: form.isTv ? 460 : 380),
          child: Padding(
            padding: EdgeInsets.all(form.isTv ? 28 : 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: form.isTv ? 24 : 19, fontWeight: FontWeight.w700),
                ),
                SizedBox(height: form.isTv ? 14 : 10),
                Text(
                  favorites ? S.current.vodClearFavoritesConfirm : S.current.vodClearWatchHistoryConfirm,
                  style: TextStyle(fontSize: form.isTv ? 17 : 15, height: 1.5, color: VodColors.textSecondary),
                ),
                SizedBox(height: form.isTv ? 24 : 18),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    VodChip(title: S.current.dialogCancel, autofocus: true, onTap: () => Navigator.of(dialogContext).pop(false)),
                    const SizedBox(width: 12),
                    VodChip(title: label, onTap: () => Navigator.of(dialogContext).pop(true)),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (confirmed != true || !context.mounted) return;
    if (favorites) {
      await VodFavorites.clear();
    } else {
      await PlaybackHistory.clear();
    }
    if (!context.mounted) return;
    showVodToast(context, favorites ? S.current.vodFavoritesCleared : S.current.vodWatchHistoryCleared);
    // 被清分区的入口已卸载：TV 焦点落到剩余分区入口，
    // 两份都空了落空状态按钮，不让焦点悬空。
    if (form.isTv) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final target = VodFavorites.all().isNotEmpty
            ? _clearFavoritesNode
            : PlaybackHistory.all().isNotEmpty
            ? _clearHistoryNode
            : _browseHomeNode;
        if (target.context != null) target.requestFocus();
      });
    }
  }

  void _openItem(BuildContext context, VodSection section, int index) {
    final item = section.items[index];
    final meta = _savedMeta(section, index);
    if (meta == null) return;
    openSavedVodItem(
      context,
      currentSession: widget.session,
      sourceId: meta.sourceId,
      mediaId: item.id,
      title: item.title,
      cover: item.cover,
      coverHeaders: item.coverHeaders,
      coverTransform: item.coverTransform,
      subscriptionUrl: meta.subscriptionUrl,
    );
  }

  void _longPressItem(BuildContext context, VodSection section, int index) {
    final item = section.items[index];
    final meta = _savedMeta(section, index);
    if (meta == null) return;
    // 动作自带切源逻辑（条目可能属于其它源）。
    final isFavorite = section.id == '__favorites__';
    showVodPosterMenu(
      context,
      session: widget.session,
      item: item,
      actionsOverride: [
        (
          icon: Icons.play_arrow,
          label: S.current.vodPlayNow,
          action: () => playSavedVodItem(
            context,
            currentSession: widget.session,
            sourceId: meta.sourceId,
            mediaId: item.id,
            title: item.title,
            cover: item.cover,
            coverHeaders: item.coverHeaders,
            coverTransform: item.coverTransform,
            subscriptionUrl: meta.subscriptionUrl,
          ),
        ),
        (icon: Icons.info_outline, label: S.current.vodViewDetails, action: () => _openItem(context, section, index)),
        (
          icon: isFavorite ? Icons.favorite_border : Icons.delete_outline,
          label: isFavorite ? S.current.vodRemoveFavorite : S.current.vodDeleteRecord,
          action: () async {
            if (isFavorite) {
              await VodFavorites.remove(meta.sourceId, item.id);
            } else {
              await PlaybackHistory.remove(meta.sourceId, item.id);
            }
            if (context.mounted) showVodToast(context, isFavorite ? S.current.vodFavoriteRemovedToast : S.current.vodRecordDeleted);
          },
        ),
      ],
    );
  }

  Widget _card(BuildContext context, VodSection section, int index, {required bool portrait, VodSection? nextSection}) {
    final item = section.items[index];
    final meta = _savedMeta(section, index);
    return VodFadeSlideIn(
      index: index,
      id: 'saved-${section.id}-${meta?.sourceId}-${item.id}',
      child: VodPosterCard(
        item: item,
        portraitHome: portrait,
        focusNode: index == 0 && !portrait ? _firstPosterNodeOf(section) : null,
        // 上下显式逆序：上移落本分区清理按钮，下移落下一分区
        // 清理按钮（末分区下移不拦截）。与清理按钮的上下互通
        // 组成完整链：清空→海报→清空→海报，上移严格逆序。
        onDirection: portrait
            ? null
            : (direction) {
                if (direction == TraversalDirection.up) {
                  final target = _clearNodeOf(section);
                  if (target.context != null) {
                    target.requestFocus();
                    return true;
                  }
                }
                if (direction == TraversalDirection.down && nextSection != null) {
                  final target = _clearNodeOf(nextSection);
                  if (target.context != null) {
                    target.requestFocus();
                    return true;
                  }
                }
                return false;
              },
        progress: meta?.progress ?? 0,
        onTap: () => _openItem(context, section, index),
        onLongPress: () => _longPressItem(context, section, index),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // 收藏/历史变化即时刷新（详情页收藏、播放返回、长按移除）。
    return ListenableBuilder(
      listenable: Listenable.merge([VodFavorites.changes, PlaybackHistory.changes]),
      builder: (context, _) {
        final sections = _savedSections();
        if (sections.isEmpty) return _buildEmpty(context);
        return vodFormOf(context).isPortrait ? _buildPortrait(context, sections) : _buildLarge(context, sections);
      },
    );
  }

  Widget _buildEmpty(BuildContext context) {
    // 不用带 autofocus 的通用空状态：焦点留在收藏 Tab/顶栏，
    // 按钮靠方向键可达，不抢不困。
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 40),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.favorite_border, size: 56, color: VodColors.textSecondary.withValues(alpha: 0.8)),
            const SizedBox(height: 16),
            Text(
              S.current.vodNoFavoritesOrHistory,
              textAlign: TextAlign.center,
              style: TextStyle(color: VodColors.textSecondary, height: 1.5),
            ),
            if (widget.onBrowseHome != null) ...[
              const SizedBox(height: 20),
              VodChip(title: S.current.vodBrowseHome, focusNode: _browseHomeNode, onTap: widget.onBrowseHome),
            ],
          ],
        ),
      ),
    );
  }

  /// 竖屏：与源首页同款栏目行（标题 + 一行横滑海报）。
  Widget _buildPortrait(BuildContext context, List<VodSection> sections) {
    return ListView.builder(
      physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
      padding: const EdgeInsets.fromLTRB(12, 14, 12, 20),
      itemCount: sections.length,
      itemBuilder: (context, index) {
        final section = sections[index];
        return VodFadeSlideIn(
          index: index,
          id: 'saved-section-${section.id}',
          child: Padding(
            padding: EdgeInsets.only(bottom: index == sections.length - 1 ? 0 : 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 4,
                      height: 18,
                      decoration: BoxDecoration(color: _PortraitColors.accent, borderRadius: BorderRadius.circular(2)),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        section.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 18, height: 1.2, fontWeight: FontWeight.w700, color: Colors.white),
                      ),
                    ),
                    const SizedBox(width: 12),
                    _clearButton(context, section),
                  ],
                ),
                const SizedBox(height: 10),
                LayoutBuilder(
                  builder: (context, constraints) {
                    final cardWidth = (constraints.maxWidth - 16) / 3.15;
                    return SizedBox(
                      height: cardWidth * 1.5 + 40,
                      // 栏目横滑优先；滑到头继续滑时 overscroll 交接给分页切源。
                      child: NotificationListener<ScrollNotification>(
                        onNotification: (notification) {
                          final scope = _PortraitPagerScope.of(context);
                          if (scope != null && notification.depth == 0) {
                            if (notification is OverscrollNotification) scope.onRowOverscroll(notification);
                            if (notification is ScrollEndNotification) scope.onRowScrollEnd(notification);
                          }
                          return false;
                        },
                        child: ListView.separated(
                          scrollDirection: Axis.horizontal,
                          physics: const BouncingScrollPhysics(),
                          itemCount: section.items.length,
                          separatorBuilder: (_, _) => const SizedBox(width: 8),
                          itemBuilder: (context, itemIndex) =>
                              SizedBox(width: cardWidth, child: _card(context, section, itemIndex, portrait: true)),
                        ),
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// 横屏/TV：与源首页同款大屏栏目行，卡片遥控可达。
  Widget _buildLarge(BuildContext context, List<VodSection> sections) {
    final metrics = VodLandscapeMetrics.of(context);
    final cardWidth = metrics.sectionCardWidthFor(metrics.contentWidth);
    final railHeight = metrics.sectionRailHeightFor(cardWidth);
    return ListView.builder(
      controller: _largeScroll,
      // 只有收藏/历史两分区，缓存整页：默认 250 小于一分区高，
      // 滚到历史区后收藏分区被回收，上移找不到候选直接跳 Tab，
      // 还没滚回顶部。两分区都留住，上移逐行走并滚动揭示。
      scrollCacheExtent: ScrollCacheExtent.pixels((railHeight + 120) * 2),
      physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
      padding: const EdgeInsets.only(bottom: 24),
      itemCount: sections.length,
      itemBuilder: (context, index) {
        final section = sections[index];
        return VodFadeSlideIn(
          index: index,
          id: 'saved-section-${section.id}',
          // 每分区一个焦点区域：Tab 下移进分区落清理按钮
          // （区域入口）；分区内/跨分区的上下由清理按钮与海报
          // 的 onDirection 显式互通，保证清空→海报→清空→
          // 海报、上移严格逆序（restore/entry 猜落点会跳行）。
          child: DpadRegion(
            debugLabel: 'vod-favorites-${section.id}',
            memoryKey: 'vod-favorites/${section.id}',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    metrics.pagePadding,
                    metrics.compactHeight ? 12 : 18,
                    metrics.pagePadding,
                    metrics.compactHeight ? 8 : 12,
                  ),
                  child: Row(
                    children: [
                      Expanded(child: VodSectionHeader(title: section.title)),
                      const SizedBox(width: 12),
                      _clearButton(context, section, isFirstSection: index == 0, previousSection: index > 0 ? sections[index - 1] : null),
                    ],
                  ),
                ),
                SizedBox(
                  height: railHeight,
                  child: ListView.separated(
                    // 放大+微光不被横滑行视口裁切。
                    clipBehavior: Clip.none,
                    scrollDirection: Axis.horizontal,
                    physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
                    padding: EdgeInsets.symmetric(horizontal: metrics.pagePadding),
                    itemCount: section.items.length,
                    separatorBuilder: (_, _) => SizedBox(width: metrics.gridSpacing),
                    itemBuilder: (context, itemIndex) {
                      VodCoverPrecache.precache(context, section.items.skip(itemIndex + 1).take(4).map((e) => e.coverRef), cacheWidth: 420);
                      return SizedBox(
                        width: cardWidth,
                        child: _card(
                          context,
                          section,
                          itemIndex,
                          portrait: false,
                          nextSection: index + 1 < sections.length ? sections[index + 1] : null,
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _HomeSectionsView extends StatefulWidget {
  final VodSourceSession session;
  const _HomeSectionsView({required this.session});

  @override
  State<_HomeSectionsView> createState() => _HomeSectionsViewState();
}

class _HomeSectionsViewState extends State<_HomeSectionsView> {
  late Future<List<VodSection>> _future;
  List<VodSection>? _cached;

  /// 刷新失败时保留已加载内容，顶部错误条提示重试，不白屏。
  Object? _refreshError;
  final ScrollController _portraitScroll = ScrollController();
  final ScrollController _largeScroll = ScrollController();
  final ValueNotifier<bool> _showBackToTop = ValueNotifier(false);

  @override
  void initState() {
    super.initState();
    _future = widget.session.homeSections();
  }

  @override
  void dispose() {
    _portraitScroll.dispose();
    _largeScroll.dispose();
    _showBackToTop.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    // 刷新时保留已有内容，不闪回加载圈；失败也保留旧内容并提示。
    try {
      final sections = await widget.session.homeSections();
      if (mounted) {
        setState(() {
          _cached = sections;
          _refreshError = null;
        });
      }
    } catch (e) {
      if (!mounted) return;
      if (_cached == null) {
        // 不能写 setState(() => _future = ...)：闭包返回 Future 会抛
        // setState 断言且不排重建，新 Future 的错误无人监听变未捕获异常。
        setState(() {
          _future = widget.session.homeSections();
        });
        // 重建前先挂 ignore 兜底：FutureBuilder 仍能收到错误走错误页，
        // 但若页面已卸载/重建被打断，插件抛错（如 stack overflow）
        // 也不会变成 Unhandled Exception。
        _future.ignore();
      } else {
        setState(() => _refreshError = e);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    // 收藏/历史已移到收藏 Tab 页，源首页只展示源自己的栏目。
    final cached = _cached;
    if (cached != null) return _withErrorBanner(_buildSections(cached));
    return _AsyncBody<List<VodSection>>(
      future: _future,
      onRetry: _refresh,
      skeletonRows: true,
      builder: (sections) {
        _cached = sections;
        return _withErrorBanner(_buildSections(sections));
      },
    );
  }

  Widget _withErrorBanner(Widget child) {
    final error = _refreshError;
    if (error == null) return child;
    return Column(
      children: [
        VodInlineError(error: error, onRetry: _refresh),
        Expanded(child: child),
      ],
    );
  }

  Widget _buildSections(List<VodSection> sections) {
    final form = vodFormOf(context);
    final visibleSections = sections.where((section) => section.items.isNotEmpty).toList();
    if (visibleSections.isEmpty) {
      return VodEmptyState(icon: Icons.inbox_outlined, message: S.current.vodNoContent, actionLabel: S.current.refresh, onAction: _refresh);
    }
    if (form.isPortrait) {
      return _buildPortraitSections(visibleSections);
    }
    // 大屏单栏目用海报网格铺满。
    if (visibleSections.length == 1) {
      return _PosterGrid(items: visibleSections.first.items, session: widget.session, onRefresh: _refresh);
    }
    final metrics = VodLandscapeMetrics.of(context);
    final cardWidth = metrics.sectionCardWidthFor(metrics.contentWidth);
    final railHeight = metrics.sectionRailHeightFor(cardWidth);
    return ListView.builder(
      controller: _largeScroll,
      // 缓存两分区高：默认 250 小于一分区高，往下滚后上一分区
      // 被回收，上移在内容区找不到候选就直接跳 Tab，还没滚回
      // 顶部。留住上方两分区，上移逐分区走并滚动揭示。
      scrollCacheExtent: ScrollCacheExtent.pixels((railHeight + 120) * 2),
      physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
      padding: const EdgeInsets.only(bottom: 24),
      itemCount: visibleSections.length,
      itemBuilder: (context, index) {
        final section = visibleSections[index];
        return VodFadeSlideIn(
          index: index,
          id: 'section-${widget.session.info.id}-${section.id}-${section.title}',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: EdgeInsets.fromLTRB(
                  metrics.pagePadding,
                  metrics.compactHeight ? 12 : 18,
                  metrics.pagePadding,
                  metrics.compactHeight ? 8 : 12,
                ),
                child: VodSectionHeader(title: section.title),
              ),
              SizedBox(
                height: railHeight,
                child: ListView.separated(
                  // 聚焦放大 1.06 后卡片上下溢出行高，不裁切，
                  // 否则卡顶/底被视口切平、与焦点框之间露黑边缝隙。
                  clipBehavior: Clip.none,
                  scrollDirection: Axis.horizontal,
                  physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
                  padding: EdgeInsets.symmetric(horizontal: metrics.pagePadding),
                  itemCount: section.items.length,
                  separatorBuilder: (_, _) => SizedBox(width: metrics.gridSpacing),
                  itemBuilder: (context, itemIndex) {
                    VodCoverPrecache.precache(context, section.items.skip(itemIndex + 1).take(4).map((e) => e.coverRef), cacheWidth: 420);
                    return SizedBox(
                      width: cardWidth,
                      child: VodFadeSlideIn(
                        index: itemIndex,
                        id: 'home-${widget.session.info.id}-${section.id}-${section.items[itemIndex].id}',
                        child: VodPosterCard(
                          item: section.items[itemIndex],
                          autofocus: form.usesRemoteFocus && index == 0 && itemIndex == 0,
                          // 首分区海报是内容区顶行：未到顶上移先滚
                          // 回顶部，到顶才进 Tab 选中项。
                          onDirection: index == 0 ? (direction) => _vodScrollToTopOnUp(_largeScroll, direction) : null,
                          onTap: () => openVodDetail(context, widget.session, section.items[itemIndex]),
                          onLongPress: () => showVodPosterMenu(context, session: widget.session, item: section.items[itemIndex]),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  /// 竖屏：栏目纵向滚动，每栏一行海报可左右滑动看全部，
  /// 无轮播、无分类行、无「更多」；下拉刷新 + 回到顶部保留。
  Widget _buildPortraitSections(List<VodSection> visibleSections) {
    final list = RefreshIndicator(
      color: VodColors.accent,
      backgroundColor: VodColors.surface,
      onRefresh: _refresh,
      child: NotificationListener<ScrollNotification>(
        onNotification: (notification) {
          if (notification.metrics.axis == Axis.vertical && notification.depth == 0) {
            _showBackToTop.value = notification.metrics.pixels > notification.metrics.viewportDimension * 1.5;
          }
          return false;
        },
        child: ListView.builder(
          controller: _portraitScroll,
          physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
          padding: const EdgeInsets.fromLTRB(12, 14, 12, 20),
          itemCount: visibleSections.length,
          itemBuilder: (context, index) {
            final section = visibleSections[index];
            return VodFadeSlideIn(
              index: index,
              id: 'section-${widget.session.info.id}-${section.id}-${section.title}',
              child: Padding(
                padding: EdgeInsets.only(bottom: index == visibleSections.length - 1 ? 0 : 18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 4,
                          height: 18,
                          decoration: BoxDecoration(color: _PortraitColors.accent, borderRadius: BorderRadius.circular(2)),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            section.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 18, height: 1.2, fontWeight: FontWeight.w700, color: Colors.white),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    // 栏目内全部条目横向滑动：卡宽约三列，第四张露出一点边提示可滑。
                    LayoutBuilder(
                      builder: (context, constraints) {
                        final cardWidth = (constraints.maxWidth - 16) / 3.15;
                        return SizedBox(
                          height: cardWidth * 1.5 + 40,
                          // 栏目横滑优先；滑到头继续滑时 overscroll 交接给分页切源。
                          child: NotificationListener<ScrollNotification>(
                            onNotification: (notification) {
                              final scope = _PortraitPagerScope.of(context);
                              if (scope != null && notification.depth == 0) {
                                if (notification is OverscrollNotification) scope.onRowOverscroll(notification);
                                if (notification is ScrollEndNotification) scope.onRowScrollEnd(notification);
                              }
                              return false;
                            },
                            child: ListView.separated(
                              scrollDirection: Axis.horizontal,
                              physics: const BouncingScrollPhysics(),
                              itemCount: section.items.length,
                              separatorBuilder: (_, _) => const SizedBox(width: 8),
                              itemBuilder: (context, itemIndex) {
                                VodCoverPrecache.precache(
                                  context,
                                  section.items.skip(itemIndex + 1).take(3).map((e) => e.coverRef),
                                  cacheWidth: 360,
                                );
                                return SizedBox(
                                  width: cardWidth,
                                  child: VodFadeSlideIn(
                                    index: itemIndex,
                                    id: 'home-${widget.session.info.id}-${section.id}-${section.items[itemIndex].id}',
                                    child: VodPosterCard(
                                      item: section.items[itemIndex],
                                      portraitHome: true,
                                      onTap: () => openVodDetail(context, widget.session, section.items[itemIndex]),
                                      onLongPress: () =>
                                          showVodPosterMenu(context, session: widget.session, item: section.items[itemIndex]),
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
                        );
                      },
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
    return Stack(
      children: [
        Positioned.fill(child: list),
        Positioned(
          right: 16,
          bottom: 16 + MediaQuery.viewPaddingOf(context).bottom,
          child: ValueListenableBuilder<bool>(
            valueListenable: _showBackToTop,
            builder: (context, visible, _) => VodBackToTopButton(
              visible: visible,
              onTap: () => _portraitScroll.animateTo(0, duration: VodMotion.duration(context, VodMotion.slow), curve: VodMotion.curve),
            ),
          ),
        ),
      ],
    );
  }
}

/// 分类 Tab 条：沿用首页源 Tab 的胶囊选中效果（VodChip，
/// 选中主题色胶囊+白字，焦点胶囊框贴合+微光放大），与返回键、
/// 右侧源名同处页眉一行（分类实际不多，一行放得下；溢出时
/// 横滑、边缘渐隐不截断）；选中分类是页眉区域入口，内容区
/// 走到顶上移落回它。
class _CategoryFilterBar extends StatefulWidget {
  final List<VodCategory> categories;
  final String? selectedId;
  final ValueChanged<VodCategory> onSelect;

  /// 末个分类右移的落点（竖屏页眉右侧筛选下拉按钮）：分类行是
  /// 横滑列表，空间导航右移只会滚列表够不到按钮，显式接力。
  final VoidCallback? onRightEdge;

  /// 大屏/TV 分类下移的落点（左栏筛选入口）：不靠空间导航猜，
  /// 页眉↓先落左栏，再右移进右侧海报，链路固定。
  final VoidCallback? onDownEdge;
  const _CategoryFilterBar({required this.categories, required this.selectedId, required this.onSelect, this.onRightEdge, this.onDownEdge});

  @override
  State<_CategoryFilterBar> createState() => _CategoryFilterBarState();
}

class _CategoryFilterBarState extends State<_CategoryFilterBar> {
  final ScrollController _scroll = ScrollController();
  double _viewportWidth = 0;

  @override
  void initState() {
    super.initState();
    // 初始选中可能不在首屏（恢复上次分类）：直接定位居中，
    // 不让用户手滑找。TV 焦点落入另有 centerOnFocus 居中。
    WidgetsBinding.instance.addPostFrameCallback((_) => _centerSelected(animate: false));
  }

  @override
  void didUpdateWidget(_CategoryFilterBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 选中切换（点选/遥控确认/程序化切换）或分类列变化：
    // 平滑滚到选中分类居中，各端一致。
    if (oldWidget.selectedId != widget.selectedId || oldWidget.categories.length != widget.categories.length) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _centerSelected(animate: true));
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// 按量宽算选中分类居中偏移（懒列表远处分类还没构建，
  /// 不能靠找已构建胶囊位置，与源 Tab 居中同一套算法）。
  void _centerSelected({required bool animate}) {
    if (!mounted || !_scroll.hasClients || _viewportWidth <= 0) return;
    final index = widget.categories.indexWhere((c) => c.id == widget.selectedId);
    if (index < 0) return;
    final form = vodFormOf(context);
    final metrics = VodLandscapeMetrics.of(context);
    final fontSize = form.isPortrait ? 14.0 : metrics.chipFontSize;
    final hPadding = form.isPortrait ? 14.0 : metrics.chipHPadding;
    final widths = [
      for (var i = 0; i < widget.categories.length; i++)
        _measureTextWidth(
              context,
              widget.categories[i].label,
              TextStyle(fontSize: fontSize, fontWeight: i == index ? FontWeight.w600 : FontWeight.normal),
            ) +
            hPadding * 2,
    ];
    final target = _centeredTabOffset(
      widths: widths,
      index: index,
      viewportWidth: _viewportWidth,
      leadingPadding: form.isPortrait ? 8 : 16,
      spacing: form.isPortrait ? 8 : 10,
      maxScrollExtent: _scroll.position.maxScrollExtent,
    );
    if (!target.isFinite) return;
    if (animate) {
      _scroll.animateTo(target, duration: const Duration(milliseconds: 250), curve: Curves.easeOutCubic);
    } else {
      _scroll.jumpTo(target);
    }
  }

  @override
  Widget build(BuildContext context) {
    final form = vodFormOf(context);
    final metrics = VodLandscapeMetrics.of(context);
    final categories = widget.categories;
    final selectedId = widget.selectedId;
    final onSelect = widget.onSelect;
    final onRightEdge = widget.onRightEdge;
    final onDownEdge = widget.onDownEdge;
    if (categories.isEmpty) return SizedBox(height: form.isPortrait ? 46 : metrics.chipBarHeight);
    return SizedBox(
      height: form.isPortrait ? 46 : metrics.chipBarHeight,
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth.isFinite) _viewportWidth = constraints.maxWidth;
          // 渐隐区与列表左右内边距同宽：静止时首/末分类在渐隐区外
          // 不被淡化，横滑溢出时从边缘渐隐穿出；内边距同时给焦点
          // 放大+微光留缓冲，不被视口裁切。
          final fade = constraints.maxWidth > 0 ? ((form.isPortrait ? 8 : 16) / constraints.maxWidth).clamp(0.0, 0.2) : 0.0;
          return ShaderMask(
            shaderCallback: (rect) => LinearGradient(
              colors: const [Colors.transparent, Colors.white, Colors.white, Colors.transparent],
              stops: [0, fade, 1 - fade, 1],
            ).createShader(rect),
            blendMode: BlendMode.dstIn,
            child: ListView.separated(
              controller: _scroll,
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
              padding: EdgeInsets.fromLTRB(
                form.isPortrait ? 8 : 16,
                form.isPortrait ? 5 : (metrics.compactHeight ? 5 : 6),
                form.isPortrait ? 12 : 16,
                form.isPortrait ? 5 : (metrics.compactHeight ? 5 : 6),
              ),
              itemCount: categories.length,
              separatorBuilder: (_, _) => SizedBox(width: form.isPortrait ? 8 : 10),
              itemBuilder: (context, index) {
                final category = categories[index];
                final selected = category.id == selectedId;
                return VodChip(
                  title: category.label,
                  fontSize: form.isPortrait ? 14 : metrics.chipFontSize,
                  hPadding: form.isPortrait ? 14 : metrics.chipHPadding,
                  vPadding: form.isPortrait ? 7 : null,
                  selected: selected,
                  autofocus: selected,
                  entry: selected,
                  onDirection: (index == categories.length - 1 && onRightEdge != null) || onDownEdge != null
                      ? (direction) {
                          if (direction == TraversalDirection.right && index == categories.length - 1 && onRightEdge != null) {
                            onRightEdge();
                            return true;
                          }
                          if (direction == TraversalDirection.down && onDownEdge != null) {
                            onDownEdge();
                            return true;
                          }
                          return false;
                        }
                      : null,
                  // TV 焦点左右移动自动居中：旧写法 ensureVisible
                  // 传的是 itemBuilder 的 context（指向整个列表
                  // 而非胶囊），根本没滚；且会被焦点揭示的
                  // nearest 动画覆盖。改走 centerOnFocus 横向
                  // 居中揭示，点选居中走 didUpdateWidget。
                  centerOnFocus: true,
                  onTap: () {
                    if (selected) {
                      _centerSelected(animate: true);
                    } else {
                      onSelect(category);
                    }
                  },
                );
              },
            ),
          );
        },
      ),
    );
  }
}

bool _categoryOpening = false;

/// 打开独立分类页：分类单独弹出新页面，不在首页上切模式；
/// 返回（系统返回/页眉返回按钮）pop 回首页，首页状态原样保留。
Future<void> openVodCategoryPage(BuildContext context, VodSourceSession session) async {
  if (_categoryOpening) return;
  _categoryOpening = true;
  try {
    await Navigator.of(context).push(VodPageRoute(builder: (_) => _VodCategoryPage(session: session)));
  } finally {
    _categoryOpening = false;
  }
}

/// 独立分类页：页眉一行（返回键 + 分类项 + 右侧「源名称 | 分类」）
/// 与内容区各是一个焦点区域，逻辑与首页互不干扰。页眉区域入口是
/// 选中分类 Tab：内容区走到顶上移落回它，不落就近 Tab；左移到
/// 返回按钮。分类 Tab 切换只换本页网格，不动首页 Tab/入口。
class _VodCategoryPage extends StatefulWidget {
  final VodSourceSession session;

  const _VodCategoryPage({required this.session});

  @override
  State<_VodCategoryPage> createState() => _VodCategoryPageState();
}

class _VodCategoryPageState extends State<_VodCategoryPage> {
  List<VodCategory> _categories = const [];
  String? _selectedId;
  ValueChanged<VodCategory>? _select;

  /// 筛选状态（内容区持有、回同步页眉）：竖屏页眉右上筛选下拉
  /// 按钮（只在当前分类有筛选/排序定义时出现）；大屏/TV 筛选在
  /// 内容区左栏常驻，页眉不放按钮，分类下移直达左栏入口。
  bool _hasFilters = false;
  int _filterSelectedCount = 0;
  VoidCallback? _openFilterDropdown;
  VoidCallback? _focusFilterRail;
  final FocusNode _filterButtonNode = FocusNode();

  @override
  void initState() {
    super.initState();
    // 借用首页会话保活：旋转/首页重建释放时本页还在用，不能被腰斩。
    widget.session.retain();
  }

  @override
  void dispose() {
    _filterButtonNode.dispose();
    widget.session.release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final form = vodFormOf(context);
    final metrics = VodLandscapeMetrics.of(context);
    final pad = form.isPortrait ? form.pagePadding : metrics.pagePadding;
    return Scaffold(
      backgroundColor: form.isPortrait ? _PortraitColors.background : VodColors.background,
      body: AmbientBackground(
        child: SafeArea(
          top: form.isPortrait,
          bottom: form.isPortrait,
          left: form.isPortrait,
          right: form.isPortrait,
          child: Column(
            children: [
              DpadRegion(
                debugLabel: 'vod-category-header',
                enter: DpadEnterBehavior.entry,
                child: Container(
                  decoration: BoxDecoration(
                    color: (form.isPortrait ? _PortraitColors.background : VodColors.surface).withValues(alpha: 0.25),
                    border: Border(bottom: BorderSide(color: VodColors.divider.withValues(alpha: 0.35))),
                  ),
                  // 页眉一行：返回键 + 分类项 + 右侧「源名称 | 分类」。
                  // 分类实际不多，不再上下两层占高；分类项占中间弹性区，
                  // 溢出横滑，右侧源名限宽省略不挤分类项。手机竖屏宽
                  // 度紧：返回只留图标、去掉右侧源名，整行让给分类项，
                  // 不再与胶囊重叠拥挤（横屏/TV 保持原样）。
                  child: Padding(
                    padding: EdgeInsets.only(left: form.isPortrait ? 4 : pad - 6, right: form.isPortrait ? 4 : pad),
                    child: Row(
                      children: [
                        _TopBarAction(
                          icon: Icons.arrow_back,
                          label: S.current.vodBack,
                          autofocus: form.isTv,
                          iconOnly: form.isPortrait,
                          onTap: () => Navigator.of(context).maybePop(),
                        ),
                        Expanded(
                          child: _CategoryFilterBar(
                            categories: _categories,
                            selectedId: _selectedId,
                            onSelect: _select ?? (_) {},
                            onRightEdge: form.isPortrait && _hasFilters ? () => _filterButtonNode.requestFocus() : null,
                            onDownEdge: !form.isPortrait && _hasFilters ? _focusFilterRail : null,
                          ),
                        ),
                        if (!form.isPortrait)
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 280),
                            child: Text(
                              widget.session.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.right,
                              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: Colors.white, height: 1),
                            ),
                          ),
                        // 竖屏筛选下拉按钮：页眉右上角，点开锚定下拉
                        // 弹层选筛选/排序；已选数挂在文案后。大屏/TV
                        // 筛选在左栏常驻，这里不放按钮。无筛选定义的
                        // 分类不显示。
                        if (form.isPortrait && _hasFilters) ...[
                          const SizedBox(width: 4),
                          VodChip(
                            title: _filterSelectedCount > 0
                                ? '${S.current.vodCategories} · $_filterSelectedCount'
                                : S.current.vodCategories,
                            icon: Icons.tune,
                            fontSize: 13,
                            hPadding: 12,
                            vPadding: 6,
                            selected: _filterSelectedCount > 0,
                            focusNode: _filterButtonNode,
                            onTap: _openFilterDropdown,
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
              Expanded(
                // 内容区硬裁剪：网格 Clip.none 让放大/微光不被视口裁，
                // 但滚动时海报会越界叠到导航区，这里在导航下沿截断。
                child: ClipRect(
                  child: DpadRegion(
                    debugLabel: 'vod-category-content',
                    enter: DpadEnterBehavior.nearest,
                    child: _CatalogView(
                      session: widget.session,
                      onCategoriesChanged: (categories, selectedId, onSelect) {
                        if (identical(categories, _categories) && selectedId == _selectedId) return;
                        setState(() {
                          _categories = categories;
                          _selectedId = selectedId;
                          _select = onSelect;
                        });
                      },
                      onFilterStateChanged: (hasFilters, selectedCount, openDropdown, focusRail) {
                        // 回调本身也要更新（闭包随内容区状态走），
                        // 不能因数值相同就跳过赋值。
                        _openFilterDropdown = openDropdown;
                        _focusFilterRail = focusRail;
                        if (hasFilters == _hasFilters && selectedCount == _filterSelectedCount) return;
                        setState(() {
                          _hasFilters = hasFilters;
                          _filterSelectedCount = selectedCount;
                        });
                      },
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 一个筛选维度组：维度名一行 + 胶囊换行排列（VodChip，
/// 选中主题色填充，与分类胶囊统一）。竖屏下拉弹层与大屏/TV
/// 左栏共用同一组渲染，只差字号/内边距与焦点落点。
class _FilterGroup extends StatelessWidget {
  final String label;
  final List<VodFilterOption> options;
  final Set<String> selectedIds;
  final ValueChanged<VodFilterOption> onTap;

  /// 胶囊 key 前缀（维度 id / sort）：getFilters 异步替换定义时
  /// 同 id 胶囊保持元素身份，TV 焦点不因重建丢失。
  final String keyPrefix;

  /// 左栏入口胶囊的焦点节点（清空钮下移/清空后落它）；非入口传 null。
  final FocusNode? entryNode;
  final String? entryOptionId;

  /// 首行胶囊上移回栏头清空钮（左栏首组传）：清空可用时聚焦它
  /// 并返回 true；无已选（清空禁用）返回 false，上移走空间导航
  /// 直达页眉。非首组/竖屏下拉传 null。
  final bool Function()? onUpToClear;
  const _FilterGroup({
    required this.label,
    required this.options,
    required this.selectedIds,
    required this.onTap,
    required this.keyPrefix,
    this.entryNode,
    this.entryOptionId,
    this.onUpToClear,
  });

  @override
  Widget build(BuildContext context) {
    final form = vodFormOf(context);
    final metrics = VodLandscapeMetrics.of(context);
    final fontSize = form.isPortrait ? 13.0 : metrics.chipFontSize - 1;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: fontSize, fontWeight: FontWeight.w600, color: VodColors.textSecondary, height: 1),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: form.isPortrait ? 8 : 10,
          runSpacing: form.isPortrait ? 8 : 10,
          children: [
            for (final option in options)
              // Builder 取胶囊自身 context：首组胶囊上移时按与入口
              // 胶囊的纵坐标判定是否在首行（Wrap 换行行数不定，
              // 不能只认入口一个）。首行上移先回清空钮，再上移
              // 才回页眉，与下移链对称；非首行上移走空间导航。
              Builder(
                builder: (chipContext) => VodChip(
                  key: ValueKey('filter-$keyPrefix-${option.id}'),
                  title: option.label,
                  fontSize: fontSize,
                  hPadding: form.isPortrait ? 12 : metrics.chipHPadding - 4,
                  vPadding: form.isPortrait ? 6 : 7,
                  selected: selectedIds.contains(option.id),
                  entry: entryNode != null && option.id == entryOptionId,
                  focusNode: entryNode != null && option.id == entryOptionId ? entryNode : null,
                  onDirection: entryNode != null && onUpToClear != null
                      ? (direction) {
                          if (direction != TraversalDirection.up) return false;
                          final chipBox = chipContext.findRenderObject();
                          final entryBox = entryNode!.context?.findRenderObject();
                          if (chipBox is! RenderBox || entryBox is! RenderBox || !chipBox.hasSize || !entryBox.hasSize) {
                            return false;
                          }
                          final sameRow = (chipBox.localToGlobal(Offset.zero).dy - entryBox.localToGlobal(Offset.zero).dy).abs() < 4;
                          return sameRow && onUpToClear!();
                        }
                      : null,
                  // 左栏纵滚揭示走 AppFocusable 焦点揭示
                  // （nearest + padding，不贴边被裁）；旧写法
                  // ensureVisible 传的是分组 Column 的 context
                  // 而非胶囊，且与焦点揭示动画互相覆盖，已删。
                  onTap: () => onTap(option),
                ),
              ),
          ],
        ),
      ],
    );
  }
}

class _CatalogView extends StatefulWidget {
  final VodSourceSession session;

  /// 分类列表/选中回同步分类页页眉：分类 Tab 在页眉焦点区域内，
  /// 与返回按钮同区，内容区上移落回选中 Tab。
  final void Function(List<VodCategory> categories, String? selectedId, ValueChanged<VodCategory> onSelect)? onCategoriesChanged;

  /// 筛选状态回同步页眉（有无定义/已选数/竖屏开下拉/大屏落焦左栏）。
  final void Function(bool hasFilters, int selectedCount, VoidCallback openDropdown, VoidCallback focusRail)? onFilterStateChanged;
  const _CatalogView({required this.session, this.onCategoriesChanged, this.onFilterStateChanged});

  @override
  State<_CatalogView> createState() => _CatalogViewState();
}

class _CatalogViewState extends State<_CatalogView> {
  late Future<List<VodCategory>> _categoriesFuture;
  VodCategory? _category;
  Future<void> _loadFuture = Future.value();
  List<VodItem> _items = const [];
  String? _next;
  bool _loadingMore = false;
  int _generation = 0;

  /// 刷新/加载更多失败时保留已有内容，错误条/底部提示重试。
  Object? _loadError;
  Object? _loadMoreError;

  List<VodCategory> _categories = const [];

  /// 当前分类的筛选/排序定义与选中态；切分类全部重置。
  /// 默认全不选：插件给的 default/selected 之类默认选中一律忽略
  /// （模型层不解析），只有用户点选才选中，查询不带空参数。
  List<VodFilter> _filters = const [];
  List<VodFilterOption> _sorts = const [];
  final Map<String, Set<String>> _selectedFilters = {};
  String? _selectedSort;
  int _filtersGeneration = 0;

  /// 大屏/TV 左栏入口胶囊焦点节点：清空钮下移/清空后落它，
  /// 无已选时页眉分类下移也直达它。
  final FocusNode _filterRailEntryNode = FocusNode(debugLabel: 'vod-filter-rail-entry');

  /// 左栏栏头清空钮焦点节点：有已选时页眉分类下移先落它，
  /// 再下移进首个筛选项；无已选时禁用且不占焦点。
  final FocusNode _filterClearNode = FocusNode(debugLabel: 'vod-filter-clear');

  /// 竖屏下拉弹层是否开着，防连点叠开两层。
  bool _filterDropdownOpen = false;

  @override
  void dispose() {
    _filterRailEntryNode.dispose();
    _filterClearNode.dispose();
    super.dispose();
  }

  bool get _hasFilters => _filters.isNotEmpty || _sorts.isNotEmpty;

  int get _filterSelectedCount => _selectedFilters.values.fold(0, (sum, ids) => sum + ids.length) + (_selectedSort == null ? 0 : 1);

  /// 已选摘要：各维度选中项标签 + 排序标签，收起时一行展示。
  String get _filterSummary {
    final labels = <String>[
      for (final filter in _filters)
        for (final option in filter.options)
          if (_selectedFilters[filter.id]?.contains(option.id) ?? false) option.label,
      for (final option in _sorts)
        if (option.id == _selectedSort) option.label,
    ];
    return labels.join(' · ');
  }

  /// 页眉分类下移落焦左栏：有已选先落栏头清空钮（再下移进
  /// 首个筛选项），无已选清空禁用不占焦点、直达首个筛选项。
  /// 目标还没挂上（定义刚到/选项为空）时不吞焦点，留在页眉
  /// 等下一次下移。
  void _focusFilterRailEntry() {
    if (_filterSelectedCount > 0 && _filterClearNode.context != null) {
      _filterClearNode.requestFocus();
    } else {
      _focusFilterEntryChip();
    }
  }

  /// 落焦左栏首个筛选项（清空钮下移/清空后/无已选下移）。
  void _focusFilterEntryChip() {
    if (_filterRailEntryNode.context != null) _filterRailEntryNode.requestFocus();
  }

  /// 首行筛选项上移回清空钮：可用时聚焦并返回 true；无已选
  /// 返回 false，上移走空间导航直达页眉选中分类。
  bool _focusFilterClear() {
    if (_filterSelectedCount == 0 || _filterClearNode.context == null) return false;
    _filterClearNode.requestFocus();
    return true;
  }

  void _clearFilters() {
    setState(() {
      _selectedFilters.clear();
      _selectedSort = null;
      _reloadFirst();
    });
    _reportFilterState();
    // 左栏清空后清空钮禁用并退出焦点链，TV 焦点若在它上面会丢，
    // 显式落到首个筛选项（此时已选为零，不再回清空钮）。
    if (EnvUtil.isTV()) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _focusFilterEntryChip();
      });
    }
  }

  void _reportFilterState() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        widget.onFilterStateChanged?.call(_hasFilters, _filterSelectedCount, _openPortraitFilterDropdown, _focusFilterRailEntry);
      }
    });
  }

  Map<String, List<String>> get _activeFilters => {
    for (final entry in _selectedFilters.entries)
      if (entry.value.isNotEmpty) entry.key: entry.value.toList(),
  };

  @override
  void initState() {
    super.initState();
    _categoriesFuture = _loadCategories();
  }

  Future<List<VodCategory>> _loadCategories() {
    return widget.session.categories().then((categories) {
      _categories = categories;
      if (categories.isNotEmpty && mounted) {
        final initial = categories.first;
        _category = initial;
        _resetFilters(initial);
        _loadFuture = _loadFirst(initial);
      }
      _reportCategories();
      return categories;
    });
  }

  void _reportCategories() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onCategoriesChanged?.call(_categories, _category?.id, _selectCategory);
    });
  }

  void _selectCategory(VodCategory category) {
    if (!mounted) return;
    setState(() {
      _category = category;
      _items = const [];
      _next = null;
      _loadError = null;
      _loadMoreError = null;
      _resetFilters(category);
      _loadFuture = _loadFirst(category);
    });
    _reportCategories();
  }

  /// 切分类重置筛选：先用静态定义占位渲染，getFilters 返回后替换；
  /// 代次守卫防旧分类的异步返回串到新分类。
  void _resetFilters(VodCategory category) {
    _selectedFilters.clear();
    _selectedSort = null;
    _filters = category.filters;
    _sorts = category.sorts;
    _reportFilterState();
    final generation = ++_filtersGeneration;
    widget.session.catalogFilters(category).then((result) {
      if (!mounted || generation != _filtersGeneration || _category?.id != category.id) return;
      setState(() {
        _filters = result.filters;
        _sorts = result.sorts;
        // 定义变了就清掉已不存在的选中项，避免传插件不认的 id。
        _selectedFilters.removeWhere((id, _) => !_filters.any((f) => f.id == id));
        if (_selectedSort != null && !_sorts.any((o) => o.id == _selectedSort)) _selectedSort = null;
      });
      _reportFilterState();
    });
  }

  void _toggleFilter(VodFilter filter, VodFilterOption option) {
    final selected = _selectedFilters.putIfAbsent(filter.id, () => <String>{});
    setState(() {
      if (filter.multiple) {
        selected.contains(option.id) ? selected.remove(option.id) : selected.add(option.id);
      } else if (selected.contains(option.id)) {
        selected.clear();
      } else {
        selected
          ..clear()
          ..add(option.id);
      }
      _reloadFirst();
    });
    _reportFilterState();
  }

  void _toggleSort(VodFilterOption option) {
    setState(() {
      _selectedSort = _selectedSort == option.id ? null : option.id;
      _reloadFirst();
    });
    _reportFilterState();
  }

  /// 筛选变化重查第一页：清游标与旧内容，焦点留在筛选胶囊上。
  void _reloadFirst() {
    final category = _category;
    if (category == null) return;
    _items = const [];
    _next = null;
    _loadError = null;
    _loadMoreError = null;
    _loadFuture = _loadFirst(category);
  }

  Future<void> _loadFirst(VodCategory category) async {
    final generation = ++_generation;
    try {
      final page = await widget.session.catalogList(category.id, filters: _activeFilters, sort: _selectedSort);
      if (!mounted || generation != _generation) return;
      setState(() {
        _items = page.items;
        _next = page.next;
        _loadError = null;
        _loadMoreError = null;
      });
    } catch (e) {
      if (!mounted || generation != _generation) return;
      // 已有内容保留不白屏；没有内容时由错误状态整页提示。
      setState(() => _loadError = e);
      if (_items.isEmpty) rethrow;
    }
  }

  Future<void> _refresh() async {
    final category = _category;
    if (category == null) return;
    final future = _loadFirst(category);
    // 不能写 setState(() => _loadFuture = future)：闭包返回 Future
    // 会抛 setState 断言（与首页 _refresh 同类 bug）。
    setState(() {
      _loadFuture = future;
    });
    await future.catchError((_) {});
  }

  Future<void> _loadMore() async {
    final category = _category;
    final next = _next;
    if (category == null || next == null || _loadingMore) return;
    setState(() {
      _loadingMore = true;
      _loadMoreError = null;
    });
    final generation = _generation;
    try {
      final page = await widget.session.catalogList(category.id, cursor: next, filters: _activeFilters, sort: _selectedSort);
      if (!mounted || generation != _generation) return;
      setState(() {
        _items = [..._items, ...page.items];
        _next = page.next;
      });
    } catch (e) {
      // 加载更多失败保留已有内容，底部提示重试
      if (mounted) setState(() => _loadMoreError = e);
    } finally {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  /// 筛选维度组列表（左栏/竖屏下拉共用）：各维度 + 排序一组，
  /// 组间分隔。左栏时首个有选项的胶囊挂入口焦点节点。
  List<Widget> _filterGroups({required bool rail, VoidCallback? afterToggle}) {
    // 入口胶囊：首个有选项的维度首项，没有则排序首项。
    String? entryPrefix;
    String? entryOptionId;
    if (rail) {
      for (final filter in _filters) {
        if (filter.options.isNotEmpty) {
          entryPrefix = filter.id;
          entryOptionId = filter.options.first.id;
          break;
        }
      }
      if (entryPrefix == null && _sorts.isNotEmpty) {
        entryPrefix = 'sort';
        entryOptionId = _sorts.first.id;
      }
    }
    void toggleFilter(VodFilter filter, VodFilterOption option) {
      _toggleFilter(filter, option);
      afterToggle?.call();
    }

    void toggleSort(VodFilterOption option) {
      _toggleSort(option);
      afterToggle?.call();
    }

    final groups = <Widget>[
      for (final filter in _filters)
        if (filter.options.isNotEmpty)
          _FilterGroup(
            label: filter.label,
            options: filter.options,
            selectedIds: _selectedFilters[filter.id] ?? const {},
            keyPrefix: filter.id,
            entryNode: entryPrefix == filter.id ? _filterRailEntryNode : null,
            entryOptionId: entryPrefix == filter.id ? entryOptionId : null,
            onUpToClear: entryPrefix == filter.id ? _focusFilterClear : null,
            onTap: (option) => toggleFilter(filter, option),
          ),
      if (_sorts.isNotEmpty)
        _FilterGroup(
          label: S.current.vodSort,
          options: _sorts,
          selectedIds: _selectedSort == null ? const {} : {_selectedSort!},
          keyPrefix: 'sort',
          entryNode: entryPrefix == 'sort' ? _filterRailEntryNode : null,
          entryOptionId: entryPrefix == 'sort' ? entryOptionId : null,
          onUpToClear: entryPrefix == 'sort' ? _focusFilterClear : null,
          onTap: toggleSort,
        ),
    ];
    return [
      for (var i = 0; i < groups.length; i++) ...[
        if (i > 0) ...[
          const SizedBox(height: 18),
          Divider(height: 1, color: VodColors.divider.withValues(alpha: 0.6)),
          const SizedBox(height: 18),
        ],
        groups[i],
      ],
    ];
  }

  /// 大屏/TV 左栏筛选：常驻左侧竖排各维度+排序，右侧是结果。
  /// 栏头（筛选标题+已选数、已选摘要、清空）固定在左栏顶部，
  /// 不随选项纵滚，当前选择始终可见；只有维度组区滚动。
  /// 清空后栏头不消失，TV 焦点不因清空钮卸载而丢失。
  /// 焦点链：页眉分类↓清空钮（有已选时）↓首个筛选项，栏内
  /// 上下/左右空间导航，首行上移先回清空钮、再上移回页眉选中
  /// 分类（无已选时清空不占焦点，下移直达筛选项、首行上移
  /// 直达页眉）；右移到行尾继续右移跨进右侧海报，海报首列
  /// 左移回左栏。
  Widget _buildFilterRail(BuildContext context) {
    final form = vodFormOf(context);
    final metrics = VodLandscapeMetrics.of(context);
    final screenWidth = metrics.screen.width;
    // 栏宽随屏宽走并钳制：手机横屏不挤海报，TV/桌面留足换行宽。
    final railWidth = form.isTv ? (screenWidth * 0.19).clamp(260.0, 340.0) : (screenWidth * 0.27).clamp(200.0, 244.0);
    return Container(
      width: railWidth,
      decoration: BoxDecoration(
        color: VodColors.surface.withValues(alpha: 0.28),
        border: Border(right: BorderSide(color: VodColors.divider.withValues(alpha: 0.5))),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 固定栏头：滚动区之外，选项滚多远当前选择都看得见。
          Padding(
            padding: EdgeInsets.fromLTRB(metrics.pagePadding, 16, 18, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.tune, size: 18, color: VodColors.accent),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _filterSelectedCount > 0 ? '${S.current.vodCategories} · $_filterSelectedCount' : S.current.vodCategories,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: metrics.chipFontSize, fontWeight: FontWeight.w700, color: Colors.white, height: 1),
                      ),
                    ),
                    // 无已选时清空禁用且不占焦点：下移直达筛选项、
                    // 首行上移直达页眉，不多一停。有已选时是左栏
                    // 焦点链首站：页眉下移先落它，下移进首个筛选
                    // 项，上移走空间导航回页眉选中分类。
                    ExcludeFocus(
                      excluding: _filterSelectedCount == 0,
                      child: VodChip(
                        title: S.current.vodClear,
                        icon: Icons.close,
                        enabled: _filterSelectedCount > 0,
                        fontSize: metrics.chipFontSize - 2,
                        hPadding: 12,
                        vPadding: 6,
                        focusNode: _filterClearNode,
                        onDirection: (direction) {
                          if (direction != TraversalDirection.down) return false;
                          if (_filterRailEntryNode.context == null) return false;
                          _focusFilterEntryChip();
                          return true;
                        },
                        onTap: _clearFilters,
                      ),
                    ),
                  ],
                ),
                if (_filterSelectedCount > 0) ...[
                  const SizedBox(height: 10),
                  Text(
                    _filterSummary,
                    style: TextStyle(fontSize: metrics.chipFontSize - 2, color: VodColors.textSecondary, height: 1.35),
                  ),
                ],
              ],
            ),
          ),
          Expanded(
            child: SingleChildScrollView(
              physics: const BouncingScrollPhysics(),
              padding: EdgeInsets.fromLTRB(metrics.pagePadding, 10, 18, 24),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: _filterGroups(rail: true)),
            ),
          ),
        ],
      ),
    );
  }

  /// 竖屏筛选下拉：页眉右上按钮锚定的下拉弹层（右上对齐、
  /// 页眉下沿展开），维度组纵滚；点选即刷新背后结果、弹层
  /// 不关可连选多项，点外侧/返回/关闭钮收起。栏头显示已选
  /// 摘要与清空。
  Future<void> _openPortraitFilterDropdown() async {
    if (_filterDropdownOpen || !_hasFilters) return;
    _filterDropdownOpen = true;
    try {
      await showGeneralDialog<void>(
        context: context,
        barrierDismissible: true,
        barrierLabel: S.current.vodCategories,
        // 遮罩调淡：下拉是毛玻璃，背后内容要透得出来才有玻璃感。
        barrierColor: Colors.black.withValues(alpha: 0.32),
        transitionDuration: VodMotion.duration(context, VodMotion.normal),
        transitionBuilder: (context, animation, _, child) {
          final curved = CurvedAnimation(parent: animation, curve: VodMotion.curve, reverseCurve: Curves.easeInCubic);
          return FadeTransition(
            opacity: curved,
            child: SlideTransition(
              position: Tween<Offset>(begin: const Offset(0, -0.04), end: Offset.zero).animate(curved),
              child: child,
            ),
          );
        },
        pageBuilder: (dialogContext, _, _) {
          final size = MediaQuery.sizeOf(dialogContext);
          return SafeArea(
            child: Align(
              alignment: Alignment.topRight,
              child: Padding(
                // 页眉高 46，下拉贴其下沿右对齐展开。
                padding: const EdgeInsets.fromLTRB(12, 52, 12, 12),
                child: Material(
                  color: Colors.transparent,
                  // 毛玻璃：半透明底 + 背景模糊（与直播玻璃面板
                  // 同一套 LiveGlassPanel），底色比原实底 surface
                  // 抬亮一档、alpha 0.62 保文字可读，细描边界定边缘。
                  child: SizedBox(
                    width: (size.width - 24).clamp(0.0, 360.0),
                    child: ConstrainedBox(
                      constraints: BoxConstraints(maxHeight: size.height * 0.74),
                      child: LiveGlassPanel(
                        radius: 20,
                        alpha: 0.62,
                        tint: const Color(0xFF232A33),
                        blurSigma: 18,
                        borderColor: Colors.white.withValues(alpha: 0.08),
                        shadowAlpha: 0.35,
                        child: StatefulBuilder(
                          builder: (context, setDialogState) {
                            void refresh() {
                              if (context.mounted) setDialogState(() {});
                            }

                            return Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(18, 16, 10, 0),
                                  child: Row(
                                    children: [
                                      Icon(Icons.tune, size: 17, color: VodColors.accent),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Text(
                                          _filterSelectedCount > 0
                                              ? '${S.current.vodCategories} · $_filterSelectedCount'
                                              : S.current.vodCategories,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: Colors.white, height: 1),
                                        ),
                                      ),
                                      VodChip(
                                        title: S.current.vodClear,
                                        icon: Icons.close,
                                        enabled: _filterSelectedCount > 0,
                                        fontSize: 12,
                                        hPadding: 10,
                                        vPadding: 5,
                                        onTap: () {
                                          _clearFilters();
                                          refresh();
                                        },
                                      ),
                                      const SizedBox(width: 4),
                                      InkWell(
                                        onTap: () => Navigator.of(dialogContext).maybePop(),
                                        borderRadius: BorderRadius.circular(999),
                                        child: const Padding(
                                          padding: EdgeInsets.all(7),
                                          child: Icon(Icons.keyboard_arrow_up, size: 20, color: VodColors.textSecondary),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                if (_filterSelectedCount > 0)
                                  Padding(
                                    padding: const EdgeInsets.fromLTRB(18, 8, 18, 12),
                                    child: Text(
                                      _filterSummary,
                                      style: const TextStyle(fontSize: 12.5, color: VodColors.textSecondary, height: 1.35),
                                    ),
                                  ),
                                Flexible(
                                  child: SingleChildScrollView(
                                    physics: const BouncingScrollPhysics(),
                                    padding: EdgeInsets.fromLTRB(18, _filterSelectedCount > 0 ? 8 : 20, 18, 18),
                                    child: _hasFilters
                                        ? Column(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: _filterGroups(rail: false, afterToggle: refresh),
                                          )
                                        : Text(
                                            S.current.vodNoContent,
                                            style: const TextStyle(fontSize: 13, color: VodColors.textSecondary),
                                          ),
                                  ),
                                ),
                              ],
                            );
                          },
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      );
    } finally {
      _filterDropdownOpen = false;
    }
  }

  /// 右侧/全宽结果区：海报网格硬裁（Clip.none+缓存海报不越界
  /// 叠到页眉/左栏上）；[paneWidth] 为左栏布局时右侧窗格宽，
  /// 网格列数按它反推。
  Widget _buildResults(BuildContext context, {double? paneWidth}) {
    return ClipRect(
      child: _items.isNotEmpty
          ? _PosterGrid(
              items: _items,
              session: widget.session,
              onRefresh: _refresh,
              onLoadMore: _next == null ? null : _loadMore,
              loadingMore: _loadingMore,
              loadMoreError: _loadMoreError,
              availableWidth: paneWidth,
            )
          : _AsyncBody<void>(
              future: _loadFuture,
              onRetry: _refresh,
              builder: (_) => _items.isEmpty
                  ? VodEmptyState(
                      icon: Icons.inbox_outlined,
                      message: S.current.vodNoContent,
                      actionLabel: S.current.refresh,
                      onAction: _refresh,
                    )
                  : _PosterGrid(
                      items: _items,
                      session: widget.session,
                      onRefresh: _refresh,
                      onLoadMore: _next == null ? null : _loadMore,
                      loadingMore: _loadingMore,
                      loadMoreError: _loadMoreError,
                      availableWidth: paneWidth,
                    ),
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final form = vodFormOf(context);
    return _AsyncBody<List<VodCategory>>(
      future: _categoriesFuture,
      onRetry: () => setState(() {
        _categoriesFuture = _loadCategories();
      }),
      builder: (categories) {
        if (categories.isEmpty) return VodEmptyState(icon: Icons.grid_view_outlined, message: S.current.vodNoCategories);
        // 大屏/TV 两栏：左筛选栏常驻、右结果；竖屏结果全宽，
        // 筛选走页眉右上下拉。无筛选定义的分类不显示左栏，
        // 右侧全宽与改前一致。
        if (!form.isPortrait && _hasFilters) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildFilterRail(context),
              Expanded(
                child: Column(
                  children: [
                    if (_loadError != null && _items.isNotEmpty) VodInlineError(error: _loadError!, onRetry: _refresh),
                    Expanded(
                      child: LayoutBuilder(builder: (context, constraints) => _buildResults(context, paneWidth: constraints.maxWidth)),
                    ),
                  ],
                ),
              ),
            ],
          );
        }
        return Column(
          children: [
            if (_loadError != null && _items.isNotEmpty) VodInlineError(error: _loadError!, onRetry: _refresh),
            Expanded(child: _buildResults(context)),
          ],
        );
      },
    );
  }
}

/// 一个源在搜索页里的状态：会话（借用首页已打开的或搜索页自开）、
/// 结果、分页游标与错误。无结果/不支持搜索的源不展示区块。
class _SourceSearch {
  final int index;
  final PluginSourceInfo info;
  VodSourceSession? session;
  bool ownedSession = false;
  Future<VodSourceSession?>? opening;
  bool unsupported = false;
  bool searching = false;
  bool searched = false;
  Object? error;
  List<VodItem> items = const [];
  String? next;
  bool loadingMore = false;
  Object? loadMoreError;
  _SourceSearch(this.index, this.info);

  String get name => session?.name ?? info.name;

  /// 仅展示有结果的源：搜索失败/无结果/不支持搜索的源都不占区块。
  bool get visible => items.isNotEmpty;
}

/// 独立搜索页：点搜索弹出，不再嵌在首页里。
/// 在当前订阅的各个源中分别搜索（限并发，防多仓时低端盒子卡顿），
/// 有结果的源全部展示：每个源一个区块，源名称一行标题，
/// 下面该源结果左右横向滚动一行；纵向滚动看各个源。
/// 搜索失败/无结果/不支持搜索的源不展示，仅展示有结果的源。
/// 搜索历史/热门词/输入联想保留在本页（热门/联想取初始源的）。
class _VodSearchPage extends StatefulWidget {
  final List<PluginSourceInfo> sources;

  /// 进入搜索页时停留的源（热门词/联想取它，搜索顺序也排第一）。
  final int initialIndex;

  /// 首页已打开的会话借用表（下标→会话），退出时不释放；
  /// 不在表里的源由搜索页打开、退出时释放。
  final Map<int, VodSourceSession> existingSessions;
  const _VodSearchPage({required this.sources, required this.initialIndex, this.existingSessions = const {}});

  @override
  State<_VodSearchPage> createState() => _VodSearchPageState();
}

class _VodSearchPageState extends State<_VodSearchPage> {
  final TextEditingController _controller = TextEditingController();
  late final List<_SourceSearch> _states = [for (var i = 0; i < widget.sources.length; i++) _SourceSearch(i, widget.sources[i])];
  String _query = '';
  bool _hasSearched = false;
  int _generation = 0;

  /// TV 自带键盘：焦点所在区（键盘/结果）、
  /// 每个键的焦点节点（从结果区返回时回到上次的键）。
  bool _tvFocusInResults = false;
  String _tvLastKey = 'A';
  final Map<String, FocusNode> _tvKeyNodes = {};

  /// TV 输入方式：默认手机输入（左栏直接展示二维码），
  /// 切到按键输入才显示字母键盘。
  bool _tvPhoneInput = true;
  String? _tvAssistAddress;
  bool _tvFillHandlerActive = false;
  final FocusNode _tvPhoneTabNode = FocusNode();
  final FocusNode _tvKeyTabNode = FocusNode();

  List<String> _history = const [];
  List<String> _hotWords = const [];
  List<String> _suggestions = const [];
  bool? _suggestSupported;
  Timer? _suggestTimer;

  _SourceSearch get _initial => _states[widget.initialIndex.clamp(0, _states.length - 1)];

  @override
  void initState() {
    super.initState();
    // 借用的首页会话保活：旋转时首页分页容器卸载释放会话，
    // 搜索页（及从搜索打开的详情）还在用，不能被腰斩。
    for (final session in widget.existingSessions.values.toSet()) {
      session.retain();
    }
    _history = VodSearchHistory.all();
    if (EnvUtil.isTV()) _activateTvPhoneInput();
    // 热门词取初始源（源提供才显示，不造假数据）。
    _ensureSession(_initial).then((session) async {
      if (session == null || !session.hasSearch) return;
      final words = await session.hotKeywords();
      if (mounted && words.isNotEmpty) setState(() => _hotWords = words);
    });
  }

  @override
  void dispose() {
    _generation++;
    _suggestTimer?.cancel();
    for (final node in _tvKeyNodes.values) {
      node.dispose();
    }
    _tvPhoneTabNode.dispose();
    _tvKeyTabNode.dispose();
    _deactivateTvPhoneInput();
    _controller.dispose();
    for (final state in _states) {
      if (state.ownedSession) state.session?.dispose();
    }
    for (final session in widget.existingSessions.values.toSet()) {
      session.release();
    }
    super.dispose();
  }

  /// 打开（或借用）源会话；不支持搜索标记 unsupported。
  Future<VodSourceSession?> _ensureSession(_SourceSearch state) {
    if (state.session != null) return Future.value(state.session);
    return state.opening ??= () async {
      try {
        final existing = widget.existingSessions[state.index];
        if (existing != null) {
          state.session = existing;
          state.ownedSession = false;
        } else {
          state.session = await VodSourceSession.open(state.info);
          state.ownedSession = true;
        }
        if (!state.session!.hasSearch) state.unsupported = true;
        return state.session;
      } catch (e) {
        state.error = e;
        return null;
      } finally {
        state.opening = null;
      }
    }();
  }

  void _onTextChanged(String text) {
    _suggestTimer?.cancel();
    final query = text.trim();
    if (query.isEmpty || _suggestSupported == false) {
      if (_suggestions.isNotEmpty) setState(() => _suggestions = const []);
      return;
    }
    _suggestTimer = Timer(const Duration(milliseconds: 350), () async {
      final session = await _ensureSession(_initial);
      if (session == null || !session.hasSearch || !mounted || _controller.text.trim() != query) return;
      final words = await session.suggest(query);
      if (!mounted || _controller.text.trim() != query) return;
      if (words == null) {
        _suggestSupported = false;
        return;
      }
      _suggestSupported = true;
      setState(() => _suggestions = words.where((e) => e != query).take(8).toList());
    });
  }

  void _submit([String? word, bool keepFocus = false, bool recordHistory = true]) {
    final query = (word ?? _controller.text).trim();
    if (query.isEmpty) return;
    if (word != null) _controller.text = word;
    if (!keepFocus) FocusScope.of(context).unfocus();
    _suggestTimer?.cancel();
    final generation = ++_generation;
    setState(() {
      _query = query;
      _hasSearched = true;
      _suggestions = const [];
      for (final state in _states) {
        state
          ..items = const []
          ..next = null
          ..error = null
          ..loadMoreError = null
          ..searched = false
          ..searching = !state.unsupported;
      }
    });
    if (recordHistory) {
      VodSearchHistory.record(query).then((_) {
        if (mounted) setState(() => _history = VodSearchHistory.all());
      });
    }
    // 初始源排第一，其余按订阅顺序；限 3 并发逐个搜，
    // 有结果的源区块陆续出现，不等全部搜完才展示。
    final order = [
      _initial,
      for (final state in _states)
        if (state != _initial) state,
    ];
    var cursor = 0;
    Future<void> worker() async {
      while (cursor < order.length && generation == _generation && mounted) {
        final state = order[cursor++];
        await _searchOne(state, generation);
      }
    }

    for (var i = 0; i < 3 && i < order.length; i++) {
      worker();
    }
  }

  Future<void> _searchOne(_SourceSearch state, int generation) async {
    if (state.unsupported) {
      state
        ..searching = false
        ..searched = true;
      return;
    }
    final session = await _ensureSession(state);
    if (!mounted || generation != _generation) return;
    if (session == null || state.unsupported) {
      setState(() {
        state
          ..searching = false
          ..searched = true;
      });
      return;
    }
    try {
      final page = await session.search(_query);
      if (!mounted || generation != _generation) return;
      setState(() {
        state
          ..items = page.items
          ..next = page.next
          ..error = null
          ..searching = false
          ..searched = true;
      });
    } catch (e) {
      if (!mounted || generation != _generation) return;
      setState(() {
        state
          ..error = e
          ..searching = false
          ..searched = true;
      });
    }
  }

  Future<void> _loadMore(_SourceSearch state) async {
    final session = state.session;
    final next = state.next;
    if (session == null || next == null || state.loadingMore) return;
    final generation = _generation;
    setState(() {
      state
        ..loadingMore = true
        ..loadMoreError = null;
    });
    try {
      final page = await session.search(_query, cursor: next);
      if (!mounted || generation != _generation) return;
      setState(() {
        state
          ..items = [...state.items, ...page.items]
          ..next = page.next;
      });
    } catch (e) {
      if (mounted) setState(() => state.loadMoreError = e);
    } finally {
      if (mounted) setState(() => state.loadingMore = false);
    }
  }

  Future<void> _clearHistory() async {
    await VodSearchHistory.clear();
    if (mounted) setState(() => _history = const []);
  }

  Widget _buildGuide(VodForm form) {
    if (_history.isEmpty && _hotWords.isEmpty) {
      if (form.isTv) {
        // TV 空状态：居中毛玻璃卡，不再是一张大图沉在页面下方。
        return Center(
          child: LiveGlassPanel(
            radius: 28,
            padding: const EdgeInsets.symmetric(horizontal: 56, vertical: 40),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 76,
                  height: 68,
                  decoration: BoxDecoration(color: VodColors.accent.withValues(alpha: 0.16), shape: BoxShape.circle),
                  child: Icon(Icons.search, size: 36, color: VodColors.accent),
                ),
                const SizedBox(height: 20),
                Text(
                  S.current.vodSearchHintEmpty,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 20, color: VodColors.textSecondary),
                ),
              ],
            ),
          ),
        );
      }
      return VodEmptyState(icon: Icons.search, message: S.current.vodSearchHintEmpty);
    }
    final pad = form.isPortrait ? form.pagePadding : VodLandscapeMetrics.of(context).pagePadding;
    return ListView(
      physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
      padding: EdgeInsets.fromLTRB(pad, 8, pad, 24),
      children: [
        if (_history.isNotEmpty) ...[
          Row(
            children: [
              Expanded(child: VodSectionHeader(title: S.current.vodSearchHistory)),
              VodChip(title: S.current.vodClear, icon: Icons.delete_outline, onTap: _clearHistory),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [for (final word in _history) VodChip(title: word, icon: Icons.history, onTap: () => _submit(word))],
          ),
        ],
        if (_hotWords.isNotEmpty) ...[
          if (_history.isNotEmpty) const SizedBox(height: 28),
          VodSectionHeader(title: S.current.vodHotSearches),
          const SizedBox(height: 12),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              for (final word in _hotWords) VodChip(title: word, icon: Icons.local_fire_department_outlined, onTap: () => _submit(word)),
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildResults(VodForm form, {double? padOverride, bool tvPane = false}) {
    final visible = _states.where((e) => e.visible).toList();
    final searchingCount = _states.where((e) => e.searching).length;
    if (visible.isEmpty && searchingCount == 0) {
      return VodEmptyState(icon: Icons.search_off_outlined, message: S.current.vodSearchNoResults(_states.length, _query));
    }
    final pad = padOverride ?? (form.isPortrait ? 12.0 : VodLandscapeMetrics.of(context).pagePadding);
    final progressRow = searchingCount == 0
        ? null
        : Row(
            children: [
              const AppLoadingIndicator(size: 16, strokeWidth: 2),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  S.current.vodSearchingSources(_query, _states.length - searchingCount, _states.length),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13, color: VodColors.textSecondary),
                ),
              ),
            ],
          );
    final resultsList = ListView.builder(
      clipBehavior: Clip.none,
      physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
      // TV 顶部留放大/微光缓冲，首行聚焦不被下方 ClipRect 裁平。
      padding: EdgeInsets.only(top: tvPane ? 8 : 8, bottom: 24),
      itemCount: visible.length,
      itemBuilder: (context, index) => _buildSourceSection(form, visible[index], padOverride: padOverride, compact: tvPane),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 进度独占固定高区域（各端一致）：搜索中区块陆续插入、
        // 完成时进度行消失都不改变 Column 结构与列表视口高度，
        // 否则搜索中滑动时列表元素错位复用会崩。
        SizedBox(
          height: 24,
          child: Padding(padding: EdgeInsets.fromLTRB(pad, 0, pad, 2), child: progressRow),
        ),
        Expanded(child: tvPane ? ClipRect(child: resultsList) : resultsList),
      ],
    );
  }

  /// 一个源的区块：源名称一行标题 + 结果一行横滑。
  Widget _buildSourceSection(VodForm form, _SourceSearch state, {double? padOverride, bool compact = false}) {
    final pad = padOverride ?? (form.isPortrait ? 12.0 : VodLandscapeMetrics.of(context).pagePadding);
    return VodFadeSlideIn(
      // 稳定 Key：搜索中结果按源顺序插入中间区块时，元素按源
      // 对应复用（含横滑行 KeepAlive 状态），不按位置错位串源。
      key: ValueKey('search-src-${state.info.id}-$_query'),
      id: 'search-src-${state.info.id}-$_query',
      child: Padding(
        padding: EdgeInsets.only(bottom: compact ? 8 : 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(pad, compact ? 6 : 10, pad, compact ? 6 : 10),
              child: Row(
                children: [
                  Expanded(
                    child: VodSectionHeader(title: state.name, count: state.items.length),
                  ),
                  if (state.loadingMore) const AppLoadingIndicator(size: 16, strokeWidth: 2),
                ],
              ),
            ),
            _SourceResultRow(
              key: ValueKey('search-row-${state.info.id}-$_query'),
              state: state,
              onLoadMore: () => _loadMore(state),
              padOverride: padOverride,
              compact: compact,
            ),
          ],
        ),
      ),
    );
  }

  /// TV 搜索页：成熟 TV 方案复刻（Netflix/YouTube/国内影视 TV）——
  /// 左自带字母键盘、右联想与结果，输入只出联想、按搜索键才搜，
  /// 不依赖系统键盘。右移进结果区，返回先回键盘再退页。
  Widget _buildTvSearch(VodForm form) {
    final pad = VodLandscapeMetrics.of(context).pagePadding;
    final query = _controller.text;
    return PopScope<void>(
      // 焦点在结果区时返回只退回键盘，不退出搜索页。
      canPop: !_tvFocusInResults,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _focusTvKeyboard();
      },
      child: Scaffold(
        backgroundColor: VodColors.background,
        body: AmbientBackground(
          child: Stack(
            children: [
              Padding(
                // 上下间距一致：右栏内容顶距与页面底距同为 24。
                padding: EdgeInsets.fromLTRB(pad, 24, pad, 24),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final keyboardWidth = (constraints.maxWidth * 0.36).clamp(380.0, 520.0);
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SizedBox(
                          width: keyboardWidth,
                          child: Column(
                            children: [
                              Focus(
                                canRequestFocus: false,
                                skipTraversal: true,
                                onFocusChange: (hasFocus) {
                                  if (hasFocus && _tvFocusInResults) setState(() => _tvFocusInResults = false);
                                },
                                child: Row(
                                  children: [
                                    _SearchBackButton(onTap: () => Navigator.of(context).maybePop()),
                                    const SizedBox(width: 16),
                                    Text(
                                      S.current.vodSearch,
                                      style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w700, color: Colors.white, height: 1),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 14),
                              Expanded(
                                child: Stack(
                                  clipBehavior: Clip.none,
                                  children: [
                                    Positioned.fill(
                                      child: LiveGlassPanel(
                                        radius: 28,
                                        alpha: 0.18,
                                        tint: const Color(0xFF1A2434),
                                        blurSigma: 24,
                                        shadowAlpha: 0.16,
                                        borderColor: Colors.white.withValues(alpha: 0.08),
                                        padding: const EdgeInsets.fromLTRB(28, 24, 28, 28),
                                        child: _buildTvInputPane(query),
                                      ),
                                    ),
                                    Positioned(
                                      left: -22,
                                      top: 104,
                                      child: Column(
                                        children: [
                                          _tvInputTag(phone: true, icon: Icons.smartphone, label: S.current.vodSearchPhoneInput),
                                          const SizedBox(height: 10),
                                          _tvInputTag(phone: false, icon: Icons.keyboard_outlined, label: S.current.vodSearchKeyInput),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 44),
                        Expanded(
                          child: ClipRect(
                            child: Padding(padding: const EdgeInsets.fromLTRB(12, 0, 12, 0), child: _buildTvResultsPane(form, query)),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 左栏：顶部大字号已输入文字 + 手机输入/按键输入切换，
  /// 默认手机输入直接展示二维码，切到按键输入才显示字母键盘。
  Widget _buildTvInputPane(String query) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 52,
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(
              query.isEmpty ? S.current.vodSearchHint : query,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: query.isEmpty ? 22 : 32,
                fontWeight: FontWeight.w700,
                letterSpacing: query.isEmpty ? 0 : 2,
                color: query.isEmpty ? VodColors.textSecondary.withValues(alpha: 0.75) : Colors.white,
                height: 1,
              ),
            ),
          ),
        ),
        // 输入区底线整宽：空时淡线，有字时主题色。
        Container(
          height: 2,
          decoration: BoxDecoration(
            color: query.isEmpty ? Colors.white.withValues(alpha: 0.14) : VodColors.accent,
            borderRadius: BorderRadius.circular(1),
          ),
        ),
        const SizedBox(height: 16),
        Expanded(child: _tvPhoneInput ? _buildTvPhoneQr() : _buildTvKeyboardGrid(query)),
      ],
    );
  }

  /// 输入方式标签形状：左 14 大圆角 / 右 6 小圆角的书签耳。
  static const _tvInputTagRadius = BorderRadius.horizontal(left: Radius.circular(14), right: Radius.circular(6));

  /// 耳朵标签专属高亮：dpad 内置环/spotlight 只支持单圆角，
  /// 套全局高亮右侧会被画成 14 大圆角、不贴标签形状；自定义
  /// 效果按左 14 / 右 6 非对称画框。padding 按聚焦放大 1.06
  /// 后尺寸外扩（46×3%+1 / 44×3%+1），框均匀包住放大后标签。
  /// static final 只建一次，闭包效果每次新建会重播飞移动画。
  static final _tvInputTagHighlight = DpadHighlight(
    duration: const Duration(milliseconds: 240),
    curve: Curves.easeOutCubic,
    padding: const EdgeInsets.symmetric(horizontal: 46 * 0.03 + 1, vertical: 44 * 0.03 + 1),
    nudgeOffset: 8,
    effects: [DpadHighlightCustomEffect(_buildTvInputTagHighlight)],
  );

  static Widget _buildTvInputTagHighlight(BuildContext context, DpadHighlightState state) {
    // state.radius 是探测到的左上角圆角（已含聚焦放大倍率）；
    // 右侧按 6/14 比例还原，再加外扩量与标签同心。
    final detected = state.radius ?? 14 * 1.06;
    final scale = detected / 14;
    const expand = 2.35;
    final maxRadius = state.rect.shortestSide / 2;
    final radius = BorderRadius.horizontal(
      left: Radius.circular((detected + expand).clamp(0.0, maxRadius)),
      right: Radius.circular((6 * scale + expand).clamp(0.0, maxRadius)),
    );
    Widget frame = DecoratedBox(
      decoration: BoxDecoration(
        color: VodColors.accent.withValues(alpha: 0.16),
        borderRadius: radius,
        border: Border.all(color: VodColors.accent, width: 2),
      ),
    );
    if (state.pressed) frame = Transform.scale(scale: 0.98, child: frame);
    return state.positioned(frame);
  }

  /// 输入方式小标签：挂在卡片左边缘外侧的 icon 标签，
  /// 选中主题色实底，未选中深色底；确认键切换。
  Widget _tvInputTag({required bool phone, required IconData icon, required String label}) {
    final selected = _tvPhoneInput == phone;
    return AppFocusable(
      // 微光容器与高亮框都跟随左圆右小圆角的标签形状。
      focusBorderRadius: _tvInputTagRadius,
      highlight: _tvInputTagHighlight,
      tapToSelect: false,
      autofocus: phone,
      focusNode: phone ? _tvPhoneTabNode : _tvKeyTabNode,
      semanticLabel: label,
      onSelect: () => _tvSwitchInput(phone),
      onFocusChange: (focused) {
        if (focused && _tvFocusInResults) setState(() => _tvFocusInResults = false);
      },
      builder: (context, state, child) => GestureDetector(
        onTap: () => _tvSwitchInput(phone),
        child: AnimatedContainer(
          duration: VodMotion.duration(context, VodMotion.fast),
          curve: VodMotion.curve,
          width: 46,
          height: 44,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            // 未选中蓝灰实底（氛围底上要看得清）+ 淡边框，聚焦亮一档；选中纯主题色。
            color: selected
                ? VodColors.accent
                : (state.focused ? const Color(0xFF3D4E68) : const Color(0xFF2E3A4D).withValues(alpha: 0.94)),
            border: selected ? null : Border.all(color: Colors.white.withValues(alpha: state.focused ? 0.32 : 0.2)),
            borderRadius: _tvInputTagRadius,
          ),
          child: Icon(icon, size: 22, color: selected || state.focused ? Colors.white : Colors.white.withValues(alpha: 0.82)),
        ),
      ),
      child: const SizedBox(width: 46, height: 44),
    );
  }

  void _tvSwitchInput(bool phone) {
    if (_tvPhoneInput == phone) return;
    setState(() => _tvPhoneInput = phone);
    if (phone) {
      _activateTvPhoneInput();
    } else {
      _deactivateTvPhoneInput();
      // 切到按键输入焦点直接落键盘上次的键，不停在切换框。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _focusTvKeyboard();
      });
    }
  }

  /// 手机输入：二维码直接展示（不用点小钮弹窗），
  /// 手机发送后经回填回调同步文字并立即搜索。
  Widget _buildTvPhoneQr() {
    final address = _tvAssistAddress;
    // 二维码按左卡剩余高度自适应：先给推荐文案留位，码取剩余空间。
    return LayoutBuilder(
      builder: (context, constraints) {
        const textReserve = 44.0; // 推荐文案 + 间距
        final qrSize = (constraints.maxHeight - textReserve).clamp(120.0, 240.0);
        return Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(16)),
                padding: const EdgeInsets.all(12),
                width: qrSize,
                height: qrSize,
                child: address == null
                    ? const Center(child: AppLoadingIndicator(size: 32))
                    : PrettyQrView.data(data: '$address/?tab=search'),
              ),
              const SizedBox(height: 14),
              Text(
                S.current.vodSearchPhoneRecommend,
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: Colors.white, height: 1),
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        );
      },
    );
  }

  void _tvPhoneFill(String text) {
    _controller.text = text;
    setState(() {});
    _onTextChanged(text);
    _submit(text, true);
  }

  void _activateTvPhoneInput() {
    if (!_tvFillHandlerActive) {
      _tvFillHandlerActive = true;
      PhoneAssistService.instance.pushFillHandler(_tvPhoneFill);
    }
    if (_tvAssistAddress == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        final address = await PhoneAssistService.instance.acquire(context);
        if (mounted && address != null) setState(() => _tvAssistAddress = address);
      });
    }
  }

  void _deactivateTvPhoneInput() {
    if (!_tvFillHandlerActive) return;
    _tvFillHandlerActive = false;
    PhoneAssistService.instance.popFillHandler(_tvPhoneFill);
  }

  /// 按键输入：字母键盘网格 + 功能键行。
  Widget _buildTvKeyboardGrid(String query) {
    const rows = [
      ['A', 'B', 'C', 'D', 'E', 'F'],
      ['G', 'H', 'I', 'J', 'K', 'L'],
      ['M', 'N', 'O', 'P', 'Q', 'R'],
      ['S', 'T', 'U', 'V', 'W', 'X'],
      ['Y', 'Z', '0', '1', '2', '3'],
      ['4', '5', '6', '7', '8', '9'],
    ];
    return Column(
      children: [
        for (final row in rows)
          Expanded(
            child: Row(
              children: [
                for (final key in row)
                  Expanded(
                    child: _tvKey(key, label: key, autofocus: key == 'A', onPress: () => _tvType(key)),
                  ),
              ],
            ),
          ),
        Expanded(
          child: Row(
            children: [
              Expanded(
                flex: 2,
                child: _tvKey('backspace', icon: Icons.backspace_outlined, semanticLabel: S.current.delete, onPress: _tvBackspace),
              ),
              Expanded(
                flex: 3,
                child: _tvKey('space', label: S.current.vodSearchKeySpace, onPress: () => _tvType(' ')),
              ),
              Expanded(
                flex: 3,
                child: _tvKey('clear', label: S.current.vodClear, onPress: _tvClear),
              ),
              Expanded(
                flex: 4,
                child: _tvKey('search', label: S.current.vodSearch, enabled: query.trim().isNotEmpty, onPress: () => _submit(null, true)),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// 键盘单个键：全局 TV 微光+放大焦点，确认键输入。
  Widget _tvKey(
    String id, {
    String? label,
    IconData? icon,
    String? semanticLabel,
    bool autofocus = false,
    bool enabled = true,
    required VoidCallback onPress,
  }) {
    return Padding(
      padding: const EdgeInsets.all(5),
      child: AppFocusable(
        focusRadius: 12,
        tapToSelect: false,
        autofocus: autofocus,
        focusNode: _tvKeyNodes.putIfAbsent(id, () => FocusNode()),
        semanticLabel: semanticLabel ?? label,
        onSelect: onPress,
        onFocusChange: (focused) {
          if (focused) {
            _tvLastKey = id;
            if (_tvFocusInResults) setState(() => _tvFocusInResults = false);
          }
        },
        builder: (context, state, child) => GestureDetector(
          onTap: onPress,
          child: AnimatedContainer(
            duration: VodMotion.duration(context, VodMotion.fast),
            curve: VodMotion.curve,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              // 纯主题色只留给选中态；键盘键（含搜索）深色底白字，
              // 聚焦靠全局微光+放大与底色提亮区分。
              color: id == 'search'
                  ? VodColors.surfaceHigh.withValues(alpha: enabled ? 1 : 0.45)
                  : Colors.white.withValues(alpha: state.focused ? 0.16 : 0.06),
              borderRadius: BorderRadius.circular(12),
            ),
            child: label == null
                ? Icon(icon, size: 26, color: Colors.white.withValues(alpha: enabled ? 1 : 0.6))
                : IconLabel(
                    icon: icon,
                    iconSize: 26,
                    gap: 8,
                    label: label,
                    style: TextStyle(
                      fontSize: label.length > 1 ? 19 : 22,
                      fontWeight: FontWeight.w600,
                      color: Colors.white.withValues(alpha: enabled ? 1 : 0.6),
                    ),
                  ),
          ),
        ),
        child: const SizedBox.expand(),
      ),
    );
  }

  /// 右栏：空输入展示历史/热门；输入后只出联想（历史/热门在下），
  /// 按搜索键后才展示结果。焦点进入右栏即记为结果区（返回先回键盘）。
  Widget _buildTvResultsPane(VodForm form, String query) {
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (hasFocus) {
        if (hasFocus && !_tvFocusInResults) setState(() => _tvFocusInResults = true);
      },
      child: query.trim().isEmpty
          ? _buildTvGuide()
          : (_hasSearched && _query == query.trim() ? _buildResults(form, padOverride: 4, tvPane: true) : _buildTvPending()),
    );
  }

  Widget _buildTvGuide() {
    if (_history.isEmpty && _hotWords.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.search, size: 56, color: VodColors.textSecondary.withValues(alpha: 0.6)),
            const SizedBox(height: 20),
            Text(S.current.vodSearchHintEmpty, style: const TextStyle(fontSize: 20, color: VodColors.textSecondary)),
          ],
        ),
      );
    }
    return ListView(
      clipBehavior: Clip.none,
      physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
      // 与结果区标题同左界（右栏内边距 12 + 此处 4）。
      padding: const EdgeInsets.fromLTRB(4, 2, 4, 24),
      children: [
        if (_history.isNotEmpty) ...[
          Row(
            children: [
              Expanded(child: VodSectionHeader(title: S.current.vodSearchHistory)),
              VodChip(title: S.current.vodClear, icon: Icons.delete_outline, onTap: _clearHistory),
            ],
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [for (final word in _history) VodChip(title: word, icon: Icons.history, onTap: () => _tvPickWord(word))],
          ),
        ],
        if (_hotWords.isNotEmpty) ...[
          if (_history.isNotEmpty) const SizedBox(height: 32),
          VodSectionHeader(title: S.current.vodHotSearches),
          const SizedBox(height: 14),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              for (final word in _hotWords)
                VodChip(title: word, icon: Icons.local_fire_department_outlined, onTap: () => _tvPickWord(word)),
            ],
          ),
        ],
      ],
    );
  }

  /// 未按搜索键：联想词在上，历史/热门在下，不自动搜索。
  Widget _buildTvPending() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_suggestions.isNotEmpty) ...[
          SizedBox(
            height: 56,
            child: ListView.separated(
              clipBehavior: Clip.none,
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
              itemCount: _suggestions.length,
              separatorBuilder: (_, _) => const SizedBox(width: 12),
              itemBuilder: (context, index) => VodChip(
                title: _suggestions[index],
                icon: Icons.search,
                centerOnFocus: true,
                onTap: () => _tvPickWord(_suggestions[index]),
              ),
            ),
          ),
          const SizedBox(height: 12),
        ],
        // 历史/热门独立裁切，滚动不能压到上方联想行。
        Expanded(child: ClipRect(child: _buildTvGuide())),
      ],
    );
  }

  /// 点选联想/历史/热门词：同步顶部文字并立即搜索，焦点留在右栏。
  void _tvPickWord(String word) {
    _controller.text = word;
    setState(() {});
    _submit(word, true);
    // 被点选的词条随结果刷新卸载，焦点不能丢：落回键盘上次的键。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final primary = FocusManager.instance.primaryFocus;
      if (primary == null || primary is FocusScopeNode) _focusTvKeyboard();
    });
  }

  void _tvType(String text) => _tvSetQuery(_controller.text + text);

  void _tvBackspace() {
    final runes = _controller.text.runes.toList();
    if (runes.isEmpty) return;
    runes.removeLast();
    _tvSetQuery(String.fromCharCodes(runes));
  }

  void _tvClear() => _tvSetQuery('');

  /// 键盘输入统一入口：只同步文字与联想，不自动搜索，
  /// 按搜索键才搜；清空则取消在途搜索回到历史/热门。
  void _tvSetQuery(String text) {
    _controller.text = text;
    setState(() {});
    _onTextChanged(text);
    if (text.trim().isEmpty) {
      _generation++;
      setState(() {
        _query = '';
        _hasSearched = false;
      });
    }
  }

  /// 从结果区返回：焦点回到上次停留的键盘键。
  void _focusTvKeyboard() {
    if (_tvPhoneInput) {
      _tvPhoneTabNode.requestFocus();
      return;
    }
    final node = _tvKeyNodes[_tvLastKey] ?? _tvKeyNodes['A'];
    node?.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final form = vodFormOf(context);
    // TV 专属搜索（左卡片+遥控键盘）只给真 Android TV：
    // 桌面端 vodFormOf 也归 tv 大屏形态，必须用 EnvUtil.isTV() 判，
    // 否则 Windows 会误入 TV 搜索。桌面走下方大屏搜索（鼠标/键盘输入）。
    if (EnvUtil.isTV()) return _buildTvSearch(form);
    final pad = form.isPortrait ? form.pagePadding : VodLandscapeMetrics.of(context).pagePadding;
    return Scaffold(
      backgroundColor: form.isPortrait ? _PortraitColors.background : VodColors.background,
      body: AmbientBackground(
        child: SafeArea(
          // 横屏纯沉浸式铺满；竖屏保留安全区。
          top: form.isPortrait,
          bottom: form.isPortrait,
          left: form.isPortrait,
          right: form.isPortrait,
          child: Stack(
            children: [
              Column(
                children: [
                  // 导航区与内容分区：半透明底透氛围+底分隔线（同分类页页眉），
                  // 内容区下方硬裁剪，滚动海报不叠到搜索栏上。
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: (form.isPortrait ? _PortraitColors.background : VodColors.surface).withValues(alpha: 0.25),
                      border: Border(bottom: BorderSide(color: VodColors.divider.withValues(alpha: 0.35))),
                    ),
                    child: Column(
                      children: [
                        Padding(
                          padding: EdgeInsets.fromLTRB(
                            pad - 8,
                            form.isPortrait ? 8 : (VodLandscapeMetrics.of(context).compactHeight ? 10 : 16),
                            pad,
                            12,
                          ),
                          child: Row(
                            children: [
                              _SearchBackButton(onTap: () => Navigator.of(context).maybePop()),
                              const SizedBox(width: 4),
                              Expanded(
                                child: TextField(
                                  controller: _controller,
                                  // 竖屏与桌面（物理键盘）进页直接可打字；
                                  // 手机横屏保持原样不自动弹键盘。
                                  autofocus: form.isPortrait || !EnvUtil.isMobile,
                                  style: TextStyle(fontSize: form.isTv ? 19 : 16),
                                  decoration: InputDecoration(
                                    hintText: S.current.vodSearchHint,
                                    hintStyle: const TextStyle(color: VodColors.textSecondary),
                                    prefixIcon: const Icon(Icons.search, color: VodColors.textSecondary),
                                    suffixIcon: _controller.text.isEmpty
                                        ? null
                                        : IconButton(
                                            tooltip: S.current.vodClear,
                                            icon: const Icon(Icons.clear, color: VodColors.textSecondary),
                                            onPressed: () {
                                              _controller.clear();
                                              _onTextChanged('');
                                              setState(() {});
                                            },
                                          ),
                                    filled: true,
                                    fillColor: VodColors.surface.withValues(alpha: 0.55),
                                    contentPadding: EdgeInsets.symmetric(vertical: form.isTv ? 18 : 14),
                                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(999), borderSide: BorderSide.none),
                                    // 本分支只剩非真 TV（竖/横屏/桌面），
                                    // 聚焦保留主题色边框，桌面打字时看得清焦点。
                                    focusedBorder: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(999),
                                      borderSide: BorderSide(color: VodColors.accent, width: 1.5),
                                    ),
                                  ),
                                  textInputAction: TextInputAction.search,
                                  onChanged: (text) {
                                    setState(() {});
                                    _onTextChanged(text);
                                  },
                                  onSubmitted: (_) => _submit(),
                                ),
                              ),
                              const SizedBox(width: 12),
                              VodChip(title: S.current.vodSearch, onTap: () => _submit()),
                            ],
                          ),
                        ),
                        if (_suggestions.isNotEmpty)
                          SizedBox(
                            height: form.isTv ? 56 : 48,
                            child: ListView.separated(
                              scrollDirection: Axis.horizontal,
                              physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
                              padding: EdgeInsets.fromLTRB(pad, 0, pad, 8),
                              itemCount: _suggestions.length,
                              separatorBuilder: (_, _) => const SizedBox(width: 10),
                              itemBuilder: (context, index) => VodChip(
                                title: _suggestions[index],
                                icon: Icons.search,
                                centerOnFocus: true,
                                onTap: () => _submit(_suggestions[index]),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  // 内容区硬裁剪：结果列表 Clip.none，滚动时海报在导航下沿截断。
                  Expanded(child: ClipRect(child: _hasSearched ? _buildResults(form) : _buildGuide(form))),
                ],
              ),
              // 手机协助是 TV 专属（真 TV 走 _buildTvSearch 内置二维码），
              // 本分支（竖/横屏/桌面）不放入口。
            ],
          ),
        ),
      ),
    );
  }
}

/// 搜索页返回按钮：竖屏触摸，大屏遥控可聚焦。
class _SearchBackButton extends StatelessWidget {
  final VoidCallback onTap;
  const _SearchBackButton({required this.onTap});

  @override
  Widget build(BuildContext context) {
    final form = vodFormOf(context);
    if (form.isPortrait) {
      return VodIconButton(tooltip: S.current.vodBack, onPressed: onTap, icon: Icons.arrow_back, color: Colors.white);
    }
    return AppFocusable(
      focusRadius: 12,
      tapToSelect: false,
      semanticLabel: S.current.vodBack,
      onSelect: onTap,
      builder: (context, state, child) => GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: VodMotion.duration(context, VodMotion.normal),
          curve: VodMotion.curve,
          padding: const EdgeInsets.all(9),
          decoration: BoxDecoration(
            color: state.focused ? VodColors.surfaceHigh : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
            boxShadow: state.focused && !form.usesRemoteFocus
                ? [BoxShadow(color: VodColors.accent.withValues(alpha: 0.4), blurRadius: 16)]
                : null,
          ),
          child: Icon(Icons.arrow_back, size: form.isTv ? 26 : 22, color: Colors.white),
        ),
      ),
      child: const SizedBox.shrink(),
    );
  }
}

/// 一个源的搜索结果行：海报横向滚动，滑近行尾自动加载该源下一页
/// （不常驻加载更多按钮）；失败在行尾给重试。
class _SourceResultRow extends StatefulWidget {
  final _SourceSearch state;
  final VoidCallback onLoadMore;

  /// TV 搜索右栏内嵌时收窄横向内边距；为空走各形态默认。
  final double? padOverride;

  /// TV 搜索右栏紧凑版：海报宽为首页的约七成，标题能多显示些字。
  final bool compact;
  const _SourceResultRow({super.key, required this.state, required this.onLoadMore, this.padOverride, this.compact = false});

  @override
  State<_SourceResultRow> createState() => _SourceResultRowState();
}

class _SourceResultRowState extends State<_SourceResultRow> with AutomaticKeepAliveClientMixin {
  final ScrollController _scroll = ScrollController();

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_maybeLoadMore);
    _scheduleFillCheck();
  }

  @override
  void didUpdateWidget(_SourceResultRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    _scheduleFillCheck();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _maybeLoadMore() {
    final state = widget.state;
    if (!_scroll.hasClients || state.next == null || state.loadingMore || state.loadMoreError != null) return;
    final position = _scroll.position;
    if (!position.pixels.isFinite || !position.maxScrollExtent.isFinite || !position.viewportDimension.isFinite) return;
    if (position.pixels > position.maxScrollExtent - position.viewportDimension * 0.6) {
      widget.onLoadMore();
    }
  }

  /// 结果不满一行宽（滚不动）但还有下一页时自动补加载。
  void _scheduleFillCheck() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _maybeLoadMore();
    });
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final form = vodFormOf(context);
    final state = widget.state;
    final session = state.session;
    if (session == null) return const SizedBox.shrink();
    final metrics = VodLandscapeMetrics.of(context);
    final pad = widget.padOverride ?? (form.isPortrait ? 12.0 : metrics.pagePadding);
    final baseCardWidth = form.isPortrait
        ? (MediaQuery.sizeOf(context).width - 24 - 16) / 3.15
        : metrics.sectionCardWidthFor(metrics.contentWidth);
    final cardWidth = widget.compact ? baseCardWidth * 0.72 : baseCardWidth;
    // 竖屏卡高=海报1.5宽+标题副标题约38，行高40外加列表上下内边距各4，
    // 漏算内边距会溢出几像素（横屏走 metrics 含内边距故正常）。
    final rowHeight = form.isPortrait ? cardWidth * 1.5 + 48 : metrics.sectionRailHeightFor(cardWidth);
    final showTail = state.loadingMore || state.loadMoreError != null;
    return SizedBox(
      height: rowHeight,
      child: ListView.separated(
        // 同首页栏目行：聚焦放大不被横滑视口裁切上下边。
        clipBehavior: Clip.none,
        controller: _scroll,
        scrollDirection: Axis.horizontal,
        physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
        padding: EdgeInsets.symmetric(horizontal: pad, vertical: form.isPortrait ? 4 : 6),
        itemCount: state.items.length + (showTail ? 1 : 0),
        separatorBuilder: (_, _) => SizedBox(width: widget.compact ? 14 : (form.isPortrait ? 8 : metrics.gridSpacing)),
        itemBuilder: (context, index) {
          if (index >= state.items.length) {
            return SizedBox(
              width: cardWidth,
              child: Center(
                child: state.loadingMore
                    ? const AppLoadingIndicator(size: 20, strokeWidth: 2)
                    : VodChip(title: S.current.vodRetry, icon: Icons.refresh, onTap: widget.onLoadMore),
              ),
            );
          }
          final item = state.items[index];
          VodCoverPrecache.precache(
            context,
            state.items.skip(index + 1).take(3).map((e) => e.coverRef),
            cacheWidth: form.isPortrait ? 360 : 420,
          );
          return SizedBox(
            width: cardWidth,
            child: VodPosterCard(
              item: item,
              portraitHome: form.isPortrait,
              onTap: () => openVodDetail(context, session, item),
              onLongPress: () => showVodPosterMenu(context, session: session, item: item),
            ),
          );
        },
      ),
    );
  }
}

class _LiveView extends StatefulWidget {
  final VodSourceSession session;
  const _LiveView({required this.session});

  @override
  State<_LiveView> createState() => _LiveViewState();
}

class _LiveViewState extends State<_LiveView> {
  bool _playerOpening = false;
  late Future<List<VodLiveGroup>> _groupsFuture;
  VodLiveGroup? _group;
  Future<VodPage<VodLiveChannel>>? _channelsFuture;

  @override
  void initState() {
    super.initState();
    _groupsFuture = widget.session
        .liveGroups()
        .then((groups) {
          if (mounted) {
            setState(() {
              _group = groups.firstOrNull;
              _channelsFuture = widget.session.liveChannels(groupId: _group?.id);
            });
          }
          return groups;
        })
        .catchError((_) {
          if (mounted) {
            setState(() {
              _channelsFuture = widget.session.liveChannels();
            });
          }
          return <VodLiveGroup>[];
        });
  }

  Future<void> _playChannel(VodLiveChannel channel) async {
    if (_playerOpening) return;
    _playerOpening = true;
    try {
      await Navigator.of(context).push(
        VodPageRoute(
          builder: (_) => VodPlayerPage(
            session: widget.session,
            title: channel.name,
            episodes: [VodEpisode(id: channel.id, label: channel.name)],
            initialIndex: 0,
            isLive: true,
            resolve: (_, serverId, {refresh = false}) =>
                widget.session.resolveLive(channel.id, serverId: serverId, reason: refresh ? 'refresh' : 'play'),
          ),
        ),
      );
    } finally {
      _playerOpening = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final form = vodFormOf(context);
    return _AsyncBody<List<VodLiveGroup>>(
      future: _groupsFuture,
      onRetry: () => setState(() {
        _groupsFuture = widget.session.liveGroups();
      }),
      builder: (groups) {
        return Column(
          children: [
            if (groups.length > 1)
              SizedBox(
                height: VodLandscapeMetrics.of(context).chipBarHeight,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: EdgeInsets.fromLTRB(
                    VodLandscapeMetrics.of(context).pagePadding,
                    8,
                    VodLandscapeMetrics.of(context).pagePadding,
                    8,
                  ),
                  itemCount: groups.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 10),
                  itemBuilder: (context, index) {
                    final group = groups[index];
                    // Builder 取胶囊自身 context：点选后居中滚动
                    // （桌面/竖屏），TV 焦点移动走 centerOnFocus。
                    return Builder(
                      builder: (chipContext) => VodChip(
                        title: group.label,
                        fontSize: VodLandscapeMetrics.of(context).chipFontSize,
                        hPadding: VodLandscapeMetrics.of(context).chipHPadding,
                        selected: group.id == _group?.id,
                        centerOnFocus: true,
                        onTap: () {
                          setState(() {
                            _group = group;
                            _channelsFuture = widget.session.liveChannels(groupId: group.id);
                          });
                          WidgetsBinding.instance.addPostFrameCallback((_) {
                            if (chipContext.mounted) FocusScrollUtil.centerHorizontalInRow(chipContext);
                          });
                        },
                      ),
                    );
                  },
                ),
              ),
            Expanded(
              child: _channelsFuture == null
                  ? const SizedBox.shrink()
                  : _AsyncBody<VodPage<VodLiveChannel>>(
                      future: _channelsFuture!,
                      onRetry: () => setState(() {
                        _channelsFuture = widget.session.liveChannels(groupId: _group?.id);
                      }),
                      builder: (page) {
                        if (page.items.isEmpty) {
                          return VodEmptyState(icon: Icons.live_tv_outlined, message: S.current.vodNoChannels);
                        }
                        // 竖屏频道列表（触摸），大屏频道卡网格（遥控聚焦）。
                        if (form.isPortrait) {
                          return ListView.separated(
                            physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
                            padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
                            itemCount: page.items.length,
                            separatorBuilder: (_, _) => const Divider(height: 1, color: VodColors.divider),
                            itemBuilder: (context, index) => VodFadeSlideIn(
                              index: index,
                              id: 'live-${widget.session.info.id}-${page.items[index].id}',
                              child: _channelTile(page.items[index]),
                            ),
                          );
                        }
                        final metrics = VodLandscapeMetrics.of(context);
                        return GridView.builder(
                          physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
                          padding: EdgeInsets.fromLTRB(metrics.pagePadding, 12, metrics.pagePadding, 20),
                          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: metrics.liveColumnsFor(metrics.contentWidth),
                            crossAxisSpacing: 14,
                            mainAxisSpacing: 14,
                            childAspectRatio: metrics.compactHeight ? 2.9 : 2.6,
                          ),
                          itemCount: page.items.length,
                          itemBuilder: (context, index) => VodFocusShell(
                            autofocus: index == 0,
                            radius: 14,
                            reserveFocusScaleSpace: true,
                            onTap: () => _playChannel(page.items[index]),
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 18),
                              decoration: BoxDecoration(color: VodColors.surface, borderRadius: BorderRadius.circular(14)),
                              child: Row(
                                children: [
                                  _channelLogo(page.items[index], 56, 40),
                                  const SizedBox(width: 14),
                                  Expanded(child: _channelTexts(page.items[index], form)),
                                  Icon(Icons.play_circle_outline, color: VodColors.accent),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        );
      },
    );
  }

  Widget _channelLogo(VodLiveChannel channel, double width, double height) {
    if (channel.logo.isEmpty) return VodOwlMark(size: height * 0.8, opacity: 0.85);
    return VodCoverImage(
      url: channel.logo,
      headers: channel.logoHeaders,
      transform: channel.logoTransform,
      width: width,
      height: height,
      fit: BoxFit.contain,
      cacheWidth: 160,
      fallbackIcon: Icons.live_tv_outlined,
    );
  }

  Widget _channelTexts(VodLiveChannel channel, VodForm form) {
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          channel.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: form.isTv ? 19 : 16, fontWeight: FontWeight.w500),
        ),
        if (channel.now.isNotEmpty)
          Text(
            channel.now,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 13, color: VodColors.textSecondary),
          ),
      ],
    );
  }

  Widget _channelTile(VodLiveChannel channel) {
    return VodPressable(
      pressedScale: 0.98,
      child: InkWell(
        onTap: () => _playChannel(channel),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Row(
            children: [
              _channelLogo(channel, 52, 36),
              const SizedBox(width: 14),
              Expanded(child: _channelTexts(channel, VodForm.phonePortrait)),
              Icon(Icons.play_circle_outline, color: VodColors.accent),
            ],
          ),
        ),
      ),
    );
  }
}
