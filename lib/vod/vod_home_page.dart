import 'dart:async';
import '../widget/app_focusable.dart';

import 'package:flutter/gestures.dart' show Drag;
import 'package:material_ui/material_ui.dart';

import '../generated/l10n.dart';
import '../plugin/plugin_models.dart';
import '../router_keys.dart';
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

  /// 主色跟随主题色实心档（Tab 下划线/选中态，白字可读）。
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
  List<VodCategory> _catalogCategories = const [];
  String? _catalogSelectedId;
  ValueChanged<VodCategory>? _catalogSelect;

  static String _cacheKey(PluginSourceInfo source) => '${source.id}\n${source.url}';

  @override
  void initState() {
    super.initState();
    _initSources();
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
      _catalogCategories = const [];
      _catalogSelectedId = null;
      _catalogSelect = null;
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

  /// 会话就绪后校准入口：当前入口该源不支持时落第一个入口。
  void _applyEntryForSession(VodSourceSession session) {
    _lastEntries = _entriesForSession(session);
    if (_entry == null || !_lastEntries.contains(_entry)) {
      _entry = _lastEntries.firstOrNull;
    }
    if (_entry != _VodEntry.catalog) {
      _catalogCategories = const [];
      _catalogSelectedId = null;
      _catalogSelect = null;
    }
  }

  /// 横屏退出分类：回首页（或其它入口），顶栏恢复源 Tab；
  /// 只有分类入口的源回收藏页。
  void _exitCatalog() {
    final others = _lastEntries.where((e) => e != _VodEntry.catalog).toList();
    if (others.isEmpty) {
      setState(() => _showFavorites = true);
      return;
    }
    setState(() => _entry = others.contains(_VodEntry.home) ? _VodEntry.home : others.first);
  }

  Future<void> _openSettings() async {
    if (_settingsOpening) return;
    _settingsOpening = true;
    try {
      await Navigator.of(context).pushNamed(RouterKeys.setting);
    } finally {
      _settingsOpening = false;
    }
    if (!mounted) return;
    // 设置里可能改了源开关、成人开关或激活订阅，回来后刷新源列表。
    final wasFavorites = _showFavorites;
    await _initSources(refresh: true);
    // 大屏停在收藏页进设置，回来仍停收藏页，不被刷新拽回源首页。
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
      body: SafeArea(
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
                      onOpenSearch: (initial, existing) => _openSearch(initialIndex: initial, existingSessions: existing),
                    )
                  : _buildPlaceholder(form))
            : _buildLarge(form, session),
      ),
    );
  }

  /// 横屏/TV：顶栏固定在内容区外（切 Tab 只换内容区，顶栏不重建
  /// 不闪动），内容区淡入切换；看过的源走会话缓存不闪骨架，
  /// 首次打开的源也只在内容区显示骨架。
  Widget _buildLarge(VodForm form, VodSourceSession? session) {
    final ready = session != null && !_loading && _error == null;
    final inCatalog = ready && !_showFavorites && _entry == _VodEntry.catalog;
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
        topBarBuilder: (entries, current, onSelect, {categoryTabs, onExitCategory, sourceTitle = ''}) => const SizedBox.shrink(),
        hideTopBar: true,
        controlledEntry: _entry,
        onEntryChanged: (entry) => setState(() => _entry = entry),
        onCatalogChanged: (categories, selectedId, onSelect) {
          if (identical(categories, _catalogCategories) && selectedId == _catalogSelectedId) return;
          setState(() {
            _catalogCategories = categories;
            _catalogSelectedId = selectedId;
            _catalogSelect = onSelect;
          });
        },
        onExitToFavorites: () => setState(() => _showFavorites = true),
        onOpenSettings: _openSettings,
        onOpenSearch: () => _openSearch(initialIndex: _sourceIndex, existingSessions: {_sourceIndex: session}),
      );
    } else {
      contentKey = _error != null ? 'error' : (_sources.isEmpty && !_loading ? 'empty' : 'skeleton');
      content = _placeholderContent(form);
    }
    return Column(
      children: [
        _buildTopBar(
          form,
          // 加载中保留上一源的入口，顶栏不因切源增减按钮而跳动。
          entries: ready ? _entriesForSession(session) : _lastEntries,
          current: _showFavorites ? null : _entry,
          onSelectEntry: (entry) => setState(() {
            _showFavorites = false;
            _entry = entry;
          }),
          categoryTabs: inCatalog
              ? _CategoryFilterBar(
                  categories: _catalogCategories,
                  selectedId: _catalogSelectedId,
                  onSelect: _catalogSelect ?? (_) {},
                  inTopBar: true,
                )
              : null,
          onExitCategory: inCatalog ? _exitCatalog : null,
          sourceTitle: session?.name ?? (_sources.isEmpty ? '' : _sources[_sourceIndex.clamp(0, _sources.length - 1)].name),
        ),
        Expanded(
          child: AnimatedSwitcher(
            duration: VodMotion.duration(context, const Duration(milliseconds: 220)),
            switchInCurve: VodMotion.curve,
            switchOutCurve: Curves.easeInCubic,
            transitionBuilder: (child, animation) => FadeTransition(opacity: animation, child: child),
            child: KeyedSubtree(key: ValueKey(contentKey), child: content),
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
    Widget? categoryTabs,
    VoidCallback? onExitCategory,
    String sourceTitle = '',
  }) {
    if (form.isPortrait) return const SizedBox.shrink();
    return _LandscapeTopBar(
      titles: [_favoritesTabTitle, for (final source in _sources) source.name],
      selectedIndex: _showFavorites ? 0 : _sourceIndex + 1,
      entries: entries,
      currentEntry: current,
      onSelectEntry: onSelectEntry,
      onOpenSettings: _openSettings,
      // 搜索是独立页面，任何状态（收藏/占位）都能进，前提是订阅里有源。
      onOpenSearch: _sources.isEmpty
          ? null
          : () => _openSearch(initialIndex: _sourceIndex, existingSessions: _session == null ? const {} : {_sourceIndex: _session!}),
      // 方案二：横屏分类模式下分类 Tab 顶替源 Tab 占顶栏主位，
      // 左侧返回 + 当前源名小字，顶栏只剩一条；退出分类恢复源 Tab。
      categoryTabs: _showFavorites ? null : categoryTabs,
      onExitCategory: onExitCategory,
      sourceTitle: sourceTitle,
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
            // 无源且没停收藏页时不选中任何 Tab（下标越界即无下划线）。
            selectedIndex: _showFavorites ? 0 : _sourceIndex + 1,
            onSelectTab: (index) {
              if (index == 0) {
                setState(() => _showFavorites = true);
              } else {
                _openSource(index - 1);
              }
            },
            onOpenSettings: _openSettings,
            showSearch: _sources.isNotEmpty,
            onSearch: _sources.isEmpty ? null : () => _openSearch(),
          ),
          Expanded(
            child: _showFavorites
                ? _FavoritesView(session: _session, onBrowseHome: _sources.isEmpty ? null : () => setState(() => _showFavorites = false))
                : content,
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
  const _LargeSourceBar({required this.titles, required this.selectedIndex, required this.onSelectTab});

  @override
  State<_LargeSourceBar> createState() => _LargeSourceBarState();
}

class _LargeSourceBarState extends State<_LargeSourceBar> {
  // 切源时首页会经历加载占位、源 Tab 栏重建，偏移存静态变量，
  // 重建后从原位置开始，不会先闪回最左边再滚过来。
  static double _savedOffset = 0;

  late final ScrollController _scroll = ScrollController(initialScrollOffset: _finiteOr(_savedOffset));
  double _viewportWidth = 0;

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
      leadingPadding: 2,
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
    // 嵌在顶栏中段：高度随顶栏，左右只留小间隙与品牌/入口分隔。
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth.isFinite) _viewportWidth = constraints.maxWidth;
        return ListView.separated(
          controller: _scroll,
          scrollDirection: Axis.horizontal,
          // 上下留白容纳胶囊焦点放大 1.07 与光晕，防横滑视口裁切。
          padding: EdgeInsets.fromLTRB(2, metrics.compactHeight ? 10 : 12, 10, metrics.compactHeight ? 10 : 12),
          itemCount: widget.titles.length,
          separatorBuilder: (_, _) => const SizedBox(width: 10),
          itemBuilder: (context, index) => VodChip(
            title: widget.titles[index],
            fontSize: metrics.chipFontSize,
            hPadding: metrics.chipHPadding,
            selected: index == widget.selectedIndex,
            autofocus: index == widget.selectedIndex,
            onFocusChange: (focused) {
              if (focused) _center(index, animate: true);
            },
            onTap: () {
              _center(index, animate: true);
              if (index != widget.selectedIndex) widget.onSelectTab(index);
            },
          ),
        );
      },
    );
  }
}

/// 横屏/TV 顶栏（主流影视 App 首页）：左品牌、中源 Tab 横滑、
/// 右入口（首页/分类/直播）+ 搜索 + 设置，内容区全宽。
/// 小横屏入口只显图标保 Tab 区宽度；平板/TV 图标+文字。
/// 全部可遥控聚焦：左右在顶栏内移动，下键进内容、上键回顶栏
/// （dpad 空间导航），焦点样式与海报卡一致（TV 主题色框+光晕，桌面悬停无框）。
class _LandscapeTopBar extends StatelessWidget {
  final List<String> titles;
  final int selectedIndex;
  final List<_VodEntry> entries;
  final _VodEntry? currentEntry;
  final ValueChanged<int> onSelectTab;
  final ValueChanged<_VodEntry> onSelectEntry;
  final VoidCallback onOpenSettings;

  /// 打开独立搜索页；为空时不显示搜索图标（订阅里没有源）。
  final VoidCallback? onOpenSearch;

  /// 分类模式（方案二）：分类 Tab 顶替源 Tab 占顶栏主位，
  /// 左侧返回 + 当前源名小字，顶栏只剩一条；为空时显示源 Tab。
  final Widget? categoryTabs;
  final VoidCallback? onExitCategory;
  final String sourceTitle;
  const _LandscapeTopBar({
    required this.titles,
    required this.selectedIndex,
    required this.entries,
    required this.currentEntry,
    required this.onSelectTab,
    required this.onSelectEntry,
    required this.onOpenSettings,
    this.onOpenSearch,
    this.categoryTabs,
    this.onExitCategory,
    this.sourceTitle = '',
  });

  @override
  Widget build(BuildContext context) {
    final metrics = VodLandscapeMetrics.of(context);
    final showLabels = !metrics.compactHeight && metrics.screen.width >= 860;
    final showBrandText = metrics.screen.width >= 760;
    // 入口按能力排在顶栏右侧；搜索是独立页面，单独一个图标按钮。
    final navEntries = entries;
    return Container(
      height: metrics.sourceBarHeight,
      decoration: const BoxDecoration(
        color: VodColors.surface,
        border: Border(bottom: BorderSide(color: VodColors.divider)),
      ),
      padding: EdgeInsets.only(left: metrics.pagePadding, right: metrics.pagePadding - 6),
      child: Row(
        children: [
          if (categoryTabs != null) ...[
            // 分类模式：返回 + 当前源名小字，分类 Tab 占主位。
            _TopBarAction(icon: Icons.arrow_back, label: S.current.vodBack, showLabel: false, selected: false, onTap: onExitCategory ?? () {}),
            if (sourceTitle.isNotEmpty) ...[
              const SizedBox(width: 6),
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: metrics.screen.width >= 1100 ? 180 : 110),
                child: Text(
                  sourceTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13, color: VodColors.textSecondary),
                ),
              ),
            ],
            const SizedBox(width: 10),
            Expanded(child: categoryTabs!),
          ] else ...[
            VodOwlMark(size: metrics.brandSize),
            if (showBrandText) ...[
              const SizedBox(width: 10),
              Text(
                S.current.vodMovies,
                style: TextStyle(fontSize: metrics.brandTitleSize, fontWeight: FontWeight.w700, color: Colors.white),
              ),
            ],
            SizedBox(width: metrics.compactHeight ? 10 : 18),
            Expanded(
              child: _LargeSourceBar(titles: titles, selectedIndex: selectedIndex, onSelectTab: onSelectTab),
            ),
          ],
          // 分类模式顶栏只留分类主位 + 搜索/设置，入口收起；
          // 点返回退出分类即恢复源 Tab 与入口。
          for (final entry in categoryTabs != null ? const <_VodEntry>[] : navEntries)
            _TopBarAction(
              icon: entry.icon,
              label: entry.label,
              showLabel: showLabels,
              selected: entry == currentEntry,
              onTap: () => onSelectEntry(entry),
            ),
          if (onOpenSearch != null) _TopBarAction(icon: Icons.search, label: S.current.vodSearch, showLabel: false, selected: false, onTap: onOpenSearch!),
          _TopBarAction(
            icon: Icons.settings_outlined,
            label: S.current.settings,
            showLabel: false,
            selected: false,
            autofocus: entries.isEmpty,
            onTap: onOpenSettings,
          ),
        ],
      ),
    );
  }
}

/// 顶栏入口按钮：图标（+文字），选中主题色下划线，TV 聚焦主题色框、桌面悬停无框放大。
class _TopBarAction extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool showLabel;
  final bool selected;
  final bool autofocus;
  final VoidCallback onTap;
  const _TopBarAction({
    required this.icon,
    required this.label,
    required this.showLabel,
    required this.selected,
    this.autofocus = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final form = vodFormOf(context);
    final metrics = VodLandscapeMetrics.of(context);
    return Padding(
      padding: const EdgeInsets.only(left: 4),
      child: AppFocusable(
        autofocus: autofocus,
        tapToSelect: false,
        semanticLabel: label,
        onSelect: onTap,
        builder: (context, state, child) => GestureDetector(
          onTap: onTap,
          child: AnimatedScale(
            scale: state.pressed ? 0.94 : (state.focused ? 1.07 : 1.0),
            duration: VodMotion.duration(context, const Duration(milliseconds: 200)),
            curve: VodMotion.curve,
            child: AnimatedContainer(
              duration: VodMotion.duration(context, VodMotion.normal),
              curve: VodMotion.curve,
              padding: EdgeInsets.symmetric(horizontal: showLabel ? 12 : 9, vertical: metrics.compactHeight ? 7 : 9),
              decoration: BoxDecoration(
                color: state.focused ? VodColors.surfaceHigh : Colors.transparent,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: state.focused && form.usesRemoteFocus ? VodColors.accent : Colors.transparent, width: 2),
                boxShadow: state.focused ? [BoxShadow(color: VodColors.accent.withValues(alpha: 0.4), blurRadius: 16)] : null,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(icon, size: metrics.actionIconSize, color: selected || state.focused ? Colors.white : VodColors.textSecondary),
                      if (showLabel) ...[
                        const SizedBox(width: 6),
                        Text(
                          label,
                          style: TextStyle(
                            fontSize: metrics.actionLabelSize,
                            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                            color: selected || state.focused ? Colors.white : VodColors.textSecondary,
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 3),
                  AnimatedContainer(
                    duration: VodMotion.duration(context, VodMotion.normal),
                    curve: VodMotion.curve,
                    width: selected ? 18 : 0,
                    height: 3,
                    decoration: BoxDecoration(color: VodColors.accent, borderRadius: BorderRadius.circular(2)),
                  ),
                ],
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
/// 下方短红色下划线，未选中灰色小一号；右侧固定搜索/设置图标，
/// 不随 Tab 横滑。源有直播能力时，搜索左侧多一个直播图标入口，
/// 不占用设计稿的 Tab 区，也不会把直播功能藏没。
class _PortraitTopBar extends StatefulWidget {
  /// Tab 标题列：第一个固定「我的收藏」，其后是各源名。
  final List<String> titles;

  /// 选中 Tab 下标（0=收藏，1 起为源）；越界表示不选中任何 Tab。
  final int selectedIndex;
  final ValueChanged<int> onSelectTab;
  final VoidCallback onOpenSettings;
  final VoidCallback? onSearch;
  final VoidCallback? onLive;
  final bool liveSelected;
  final bool showLive;

  /// 搜索图标显隐：收藏页/占位时无源能力，隐藏（设置始终保留）。
  final bool showSearch;

  /// 首页纵向滚动偏移：Tab 栏据此渐变背景/分隔线，滚动时有层次感。
  final ValueNotifier<double>? scrollOffset;

  /// 内容区左右滑切源的分页进度（可为小数）：下划线与文字按进度插值。
  final ValueNotifier<double>? tabProgress;
  const _PortraitTopBar({
    required this.titles,
    required this.selectedIndex,
    required this.onSelectTab,
    required this.onOpenSettings,
    this.onSearch,
    this.onLive,
    this.liveSelected = false,
    this.showLive = false,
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
      spacing: 22,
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

  /// 按选中态字号量每个 Tab 的文字宽度（居中滚动与下划线定位共用）。
  List<double> _tabWidths(int selectedIndex) => [
    for (var i = 0; i < widget.titles.length; i++)
      _measureTextWidth(
        context,
        widget.titles[i],
        TextStyle(fontSize: i == selectedIndex ? 20 : 16, height: 1.1, fontWeight: i == selectedIndex ? FontWeight.w700 : FontWeight.w400),
      ),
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
      spacing: 22,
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
    // 下划线位置/宽度与文字大小同步连续变化（头条式联动）。
    final smallWidths = [
      for (final title in titles)
        _measureTextWidth(context, title, const TextStyle(fontSize: 16, height: 1.1, fontWeight: FontWeight.w400)),
    ];
    final largeWidths = [
      for (final title in titles)
        _measureTextWidth(context, title, const TextStyle(fontSize: 20, height: 1.1, fontWeight: FontWeight.w700)),
    ];
    double weightFor(int index, double? progress) {
      if (progress == null || !progress.isFinite) return index == widget.selectedIndex ? 1 : 0;
      return (1 - (progress - index).abs()).clamp(0.0, 1.0);
    }

    ({double left, double width}) underlineFor(double? progress) {
      var left = 12.0;
      for (var i = 0; i < titles.length; i++) {
        final w = weightFor(i, progress);
        final tabWidth = smallWidths[i] + (largeWidths[i] - smallWidths[i]) * w;
        if (w > 0) {
          // 下划线在相邻 Tab 之间按权重混合位置与宽度。
          final underlineWidth = tabWidth * 0.5;
          final underlineLeft = left + tabWidth * 0.25;
          if (progress == null || w == 1) return (left: underlineLeft, width: underlineWidth);
          // 混合当前与下一个有重量的 Tab
          var nextLeft = left + tabWidth + 22;
          for (var j = i + 1; j < titles.length; j++) {
            final wj = weightFor(j, progress);
            final tabWidthJ = smallWidths[j] + (largeWidths[j] - smallWidths[j]) * wj;
            if (wj > 0) {
              final fraction = wj;
              return (
                left: underlineLeft * (1 - fraction) + (nextLeft + tabWidthJ * 0.25) * fraction,
                width: underlineWidth * (1 - fraction) + tabWidthJ * 0.5 * fraction,
              );
            }
            nextLeft += tabWidthJ + 22;
          }
          return (left: underlineLeft, width: underlineWidth);
        }
        left += tabWidth + 22;
      }
      return (left: 12, width: 0);
    }

    Widget bar(double scrollOffset) {
      // 首页往下滚时 Tab 栏背景渐变为实底 + 分隔线渐显，顶部时融于背景。
      final t = (_finiteOr(scrollOffset) / 48).clamp(0.0, 1.0);
      return AnimatedContainer(
        duration: VodMotion.duration(context, const Duration(milliseconds: 120)),
        decoration: BoxDecoration(
          color: Color.lerp(_PortraitColors.background, const Color(0xFF1A1A1A), t),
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
        child: SizedBox(
          height: 54,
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
                            final rawUnderline = underlineFor(progress);
                            final underline = (
                              left: _finiteOr(rawUnderline.left, 12),
                              width: _finiteOr(rawUnderline.width).clamp(0.0, double.infinity),
                            );
                            return SingleChildScrollView(
                              controller: _scroll,
                              scrollDirection: Axis.horizontal,
                              physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
                              child: SizedBox(
                                height: 54,
                                child: Stack(
                                  children: [
                                    Padding(
                                      padding: const EdgeInsets.only(left: 12, right: 12, top: 9),
                                      child: Row(
                                        children: [
                                          for (var index = 0; index < titles.length; index++) ...[
                                            if (index > 0) const SizedBox(width: 22),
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
                                    // 红色下划线：点选时动画滑动，滑切源时按进度连续跟随。
                                    if (progress == null)
                                      AnimatedPositioned(
                                        duration: VodMotion.duration(context, const Duration(milliseconds: 300)),
                                        curve: VodMotion.curve,
                                        left: underline.left,
                                        bottom: 7,
                                        width: underline.width,
                                        height: 3,
                                        child: DecoratedBox(
                                          decoration: BoxDecoration(
                                            color: _PortraitColors.accent,
                                            borderRadius: BorderRadius.circular(999),
                                          ),
                                        ),
                                      )
                                    else
                                      Positioned(
                                        left: underline.left,
                                        bottom: 7,
                                        width: underline.width,
                                        height: 3,
                                        child: DecoratedBox(
                                          decoration: BoxDecoration(
                                            color: _PortraitColors.accent,
                                            borderRadius: BorderRadius.circular(999),
                                          ),
                                        ),
                                      ),
                                  ],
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
              if (widget.showLive)
                VodIconButton(
                  tooltip: S.current.vodLive,
                  onPressed: widget.onLive,
                  icon: Icons.live_tv_outlined,
                  color: widget.liveSelected ? _PortraitColors.accent : Colors.white,
                ),
              if (widget.showSearch)
                VodIconButton(
                  tooltip: S.current.vodSearch,
                  onPressed: widget.onSearch,
                  icon: Icons.search,
                  color: widget.onSearch == null ? _PortraitColors.textSecondary.withValues(alpha: 0.68) : Colors.white,
                ),
              VodIconButton(tooltip: S.current.settings, onPressed: widget.onOpenSettings, icon: Icons.settings_outlined, color: Colors.white),
            ],
          ),
        ),
      );
    }

    final notifier = widget.scrollOffset;
    if (notifier == null) return bar(48);
    return ValueListenableBuilder<double>(valueListenable: notifier, builder: (context, offset, _) => bar(offset));
  }
}

class _PortraitSourceTab extends StatelessWidget {
  final String title;
  final bool selected;
  final VoidCallback? onTap;

  /// 滑切源时的选中权重 0~1：字号/字重/颜色按权重连续插值。
  /// 为空时按 selected 的 0/1 用动画过渡。
  final double? selectionWeight;
  const _PortraitSourceTab({required this.title, required this.selected, this.onTap, this.selectionWeight});

  @override
  Widget build(BuildContext context) {
    return VodPressable(
      pressedScale: 0.94,
      child: InkWell(
        onTap: onTap,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.end,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              height: 30,
              child: Align(
                alignment: Alignment.bottomLeft,
                // 字号/字重/颜色渐变过渡；滑切源时按进度连续插值。
                child: Builder(
                  builder: (context) {
                    final rawWeight = selectionWeight;
                    final weight = rawWeight != null && rawWeight.isFinite ? rawWeight.clamp(0.0, 1.0) : null;
                    if (weight != null) {
                      return Text(
                        title,
                        maxLines: 1,
                        style: TextStyle(
                          fontSize: 16 + 4 * weight,
                          height: 1.1,
                          fontWeight: FontWeight.lerp(FontWeight.w400, FontWeight.w700, weight),
                          color: Color.lerp(_PortraitColors.textSecondary, Colors.white, weight),
                        ),
                      );
                    }
                    return AnimatedDefaultTextStyle(
                      duration: VodMotion.duration(context, const Duration(milliseconds: 260)),
                      curve: VodMotion.curve,
                      style: TextStyle(
                        fontSize: selected ? 20 : 16,
                        height: 1.1,
                        fontWeight: selected ? FontWeight.w700 : FontWeight.w400,
                        color: selected ? Colors.white : _PortraitColors.textSecondary,
                      ),
                      child: Text(title, maxLines: 1),
                    );
                  },
                ),
              ),
            ),
            // 下划线由 Tab 行统一滑动绘制，这里只占位对齐基线。
            const SizedBox(height: 15),
          ],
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
/// 第 0 页固定「我的收藏」，其后每页一个源；Tab 下划线/文字按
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
      // 否则 Tab 下划线插值 floor() 红屏。只接受有限值并钳制范围。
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
          // 搜索是独立页面，收藏页也能进（在当前订阅各源里分别搜）；
          // 直播图标仍只在有直播能力的源页显示。
          showSearch: true,
          onSearch: () => widget.onOpenSearch(_onFavoritesPage ? _lastSourceIndex : _currentPage - 1, Map.of(_sessions)),
          onLive: session?.hasLive == true ? () => _pageKeys[_currentPage - 1]?.currentState?.togglePortraitEntry(_VodEntry.live) : null,
          liveSelected: _currentEntry == _VodEntry.live,
          showLive: !_onFavoritesPage && (session?.hasLive ?? false),
          scrollOffset: _scrollOffset,
          tabProgress: _progress,
        ),
        Expanded(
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
            topBarBuilder: (_, _, _, {categoryTabs, onExitCategory, sourceTitle = ''}) => const SizedBox.shrink(),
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

  /// 横屏/TV 顶栏构建器：入口状态在源页内，顶栏由父级按当前入口组装。
  /// 分类模式传 [categoryTabs] 顶替源 Tab（方案二），
  /// [onExitCategory] 为顶栏返回动作，[sourceTitle] 为左侧源名小字。
  final Widget Function(
    List<_VodEntry> entries,
    _VodEntry? current,
    ValueChanged<_VodEntry> onSelect, {
    Widget? categoryTabs,
    VoidCallback? onExitCategory,
    String sourceTitle,
  })
  topBarBuilder;

  /// 只有分类入口的源退出分类时回收藏页（恢复源 Tab）。
  final VoidCallback? onExitToFavorites;
  final VoidCallback onOpenSettings;

  /// 打开独立搜索页。
  final VoidCallback onOpenSearch;

  /// 竖屏分页切源时 Tab 栏在 PageView 外统一绘制，页内不再重复。
  final bool showPortraitTopBar;

  /// 入口（首页/分类/直播）变化通知分页容器，用于禁用/启用滑切源。
  final ValueChanged<_VodEntry?>? onEntryChanged;

  /// 横屏顶栏由父级固定绘制时为 true：页内只渲染内容区，
  /// 入口由父级通过 [controlledEntry] 控制，分类数据回同步父级。
  final bool hideTopBar;
  final _VodEntry? controlledEntry;
  final void Function(List<VodCategory> categories, String? selectedId, ValueChanged<VodCategory> onSelect)? onCatalogChanged;
  const _VodSourceView({
    super.key,
    required this.session,
    required this.sources,
    required this.sourceIndex,
    required this.onSelectSource,
    required this.topBarBuilder,
    this.onExitToFavorites,
    required this.onOpenSettings,
    required this.onOpenSearch,
    this.showPortraitTopBar = true,
    this.onEntryChanged,
    this.hideTopBar = false,
    this.controlledEntry,
    this.onCatalogChanged,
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

  /// 横屏分类模式顶栏分类 Tab 数据（分类页加载/切换时回同步）。
  List<VodCategory> _catalogCategories = const [];
  String? _catalogSelectedId;
  ValueChanged<VodCategory>? _catalogSelect;

  @override
  void dispose() {
    _scrollOffset.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _entries = _entriesForSession(widget.session);
    _entry = _entries.firstOrNull;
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
        _VodEntry.catalog => _CatalogView(
          session: widget.session,
          onCategoriesChanged: (categories, selectedId, onSelect) {
            if (!mounted) return;
            widget.onCatalogChanged?.call(categories, selectedId, onSelect);
            if (identical(categories, _catalogCategories) && selectedId == _catalogSelectedId) return;
            setState(() {
              _catalogCategories = categories;
              _catalogSelectedId = selectedId;
              _catalogSelect = onSelect;
            });
          },
        ),
        _VodEntry.live => _LiveView(session: widget.session),
        null => VodEmptyState(icon: Icons.inbox_outlined, message: S.current.vodNoBrowsableContent),
      },
    );
  }

  /// 竖屏默认落点：有首页进首页；没有首页的源退回分类/搜索/直播，
  /// 避免去掉分类入口展示后这类源在竖屏无内容可看。
  _VodEntry? get _portraitDefaultEntry {
    for (final entry in [_VodEntry.home, _VodEntry.catalog, _VodEntry.live]) {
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

  /// 退出分类：回首页（或其它入口），顶栏恢复源 Tab；
  /// 只有分类入口的源回收藏页。
  void _exitCatalog() {
    final others = _entries.where((e) => e != _VodEntry.catalog).toList();
    if (others.isEmpty) {
      widget.onExitToFavorites?.call();
      return;
    }
    _setEntry(others.contains(_VodEntry.home) ? _VodEntry.home : others.first);
  }

  @override
  Widget build(BuildContext context) {
    final form = vodFormOf(context);
    if (form.isPortrait) {
      // 竖屏：文字源 Tab 即标题栏，默认首页内容；不展示分类入口，
      // 直播收进 Tab 行右侧图标，再点一次回到默认内容；搜索打开独立页面。
      // 横屏选过分类后转竖屏也回到首页（不改状态，转回去仍是分类）。
      final effectiveEntry = _entry == _VodEntry.catalog && widget.session.hasHome ? _VodEntry.home : _entry;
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
            scrollOffset: _scrollOffset,
          ),
          Expanded(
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
        ],
      );
    }
    // 横屏/TV：顶栏由父级固定在内容区外时只渲染内容；
    // 否则顶栏 + 全宽内容。分类模式分类 Tab 顶替源 Tab
    // 占顶栏主位（方案二），退出分类恢复源 Tab。
    if (widget.hideTopBar) return _content();
    final inCatalog = _effectiveEntry == _VodEntry.catalog;
    return Column(
      children: [
        widget.topBarBuilder(
          _entries,
          _effectiveEntry,
          _setEntry,
          categoryTabs: inCatalog
              ? _CategoryFilterBar(
                  categories: _catalogCategories,
                  selectedId: _catalogSelectedId,
                  onSelect: _catalogSelect ?? (_) {},
                  inTopBar: true,
                )
              : null,
          onExitCategory: inCatalog ? _exitCatalog : null,
          sourceTitle: widget.session.name,
        ),
        Expanded(child: _content()),
      ],
    );
  }
}

bool _detailOpening = false;

Future<void> openVodDetail(BuildContext context, VodSourceSession session, VodItem item) async {
  if (_detailOpening) return;
  _detailOpening = true;
  try {
    await Navigator.of(context).push(
      VodPageRoute(
        builder: (_) => VodDetailPage(session: session, item: item),
      ),
    );
  } finally {
    _detailOpening = false;
  }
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
  if (_quickPlayOpening || _detailOpening) return;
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
    final cover = detail.cover.isNotEmpty ? detail.cover : item.cover;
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
            cover: cover.isNotEmpty ? cover : detail.backdrop,
          ),
          resolve: (index, serverId) => session.resolvePlayback(
            mediaId: detail.id,
            episodeId: playlist.episodes[index].id,
            playlistId: playlist.id,
            serverId: serverId,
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
  String subscriptionUrl = '',
}) {
  final item = VodItem(id: mediaId, title: title, cover: cover);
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
  String subscriptionUrl = '',
}) {
  final item = VodItem(id: mediaId, title: title, cover: cover);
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
}) async {
  final form = vodFormOf(context);
  final favorite = session != null && VodFavorites.isFavorite(session.info.id, item.id);
  // 默认三项依赖当前源会话；收藏页等跨源场景传 actionsOverride，
  // 此时 session 可为空，默认动作不会被构建/执行。
  final actions =
      actionsOverride ??
      <({IconData icon, String label, VoidCallback action})>[
        (icon: Icons.play_arrow, label: S.current.vodPlayNow, action: () => playVodItemQuickly(context, session!, item)),
        (icon: Icons.info_outline, label: S.current.vodViewDetails, action: () => openVodDetail(context, session!, item)),
        (
          icon: favorite ? Icons.favorite : Icons.favorite_border,
          label: favorite ? S.current.vodUnfavorite : S.current.vodFavorite,
          action: () async {
            final now = await VodFavorites.toggle(
              FavoriteEntry(sourceId: session!.info.id, sourceName: session.name, mediaId: item.id, title: item.title, cover: item.cover),
            );
            if (context.mounted) showVodToast(context, now ? S.current.vodFavorited : S.current.vodFavoriteRemoved, kind: now ? AppToastKind.success : AppToastKind.info);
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
            border: Border.all(color: state.focused && form.usesRemoteFocus ? VodColors.accent : Colors.transparent, width: 2),
          ),
          child: Row(
            children: [
              Icon(icon, size: form.isTv ? 26 : 22, color: Colors.white),
              const SizedBox(width: 12),
              Text(
                label,
                style: TextStyle(fontSize: form.isTv ? 20 : 16, fontWeight: FontWeight.w600, color: Colors.white),
              ),
            ],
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
                      VodCoverImage(url: item.cover, cacheWidth: 360, fallbackText: item.title),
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
                          child: LinearProgressIndicator(
                            value: progress.clamp(0.0, 1.0),
                            minHeight: 3,
                            backgroundColor: Colors.black54,
                            valueColor: AlwaysStoppedAnimation(_PortraitColors.accent),
                          ),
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
      autofocus: autofocus,
      onTap: onTap,
      onLongPress: onLongPress,
      reserveFocusScaleSpace: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  VodCoverImage(url: item.cover, cacheWidth: 420, fallbackText: item.title),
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
                      child: LinearProgressIndicator(
                        value: progress.clamp(0.0, 1.0),
                        minHeight: 3,
                        backgroundColor: Colors.black54,
                        valueColor: AlwaysStoppedAnimation(VodColors.accent),
                      ),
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
                    style: TextStyle(fontSize: VodLandscapeMetrics.of(context).cardSubtitleSize, height: 1.3, color: VodColors.textSecondary),
                  ),
              ],
            ),
          ),
        ],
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
  const _PosterGrid({
    required this.items,
    required this.session,
    this.onRefresh,
    this.onLoadMore,
    this.loadingMore = false,
    this.loadMoreError,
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
    // 列数按内容区实际宽反推（顶栏布局全宽），竖屏保持旧列数。
    final avail = metrics.contentWidth;
    final columns = form.isPortrait ? form.posterColumns(metrics.screen.width) : metrics.posterColumnsFor(avail);
    final pad = form.isPortrait ? form.pagePadding : metrics.pagePadding;
    // 竖屏网格与首页栏目行同款卡：海报 2:3 + 文字区 40，
    // 宽高比按实际卡宽推导（旧写死 0.60 与骨架/真实卡都对不上，
    // 加载完成跳动、海报比例被压）。
    final portraitCardWidth = (metrics.screen.width - pad * 2 - 12 * (columns - 1)) / columns;
    Widget grid = NotificationListener<ScrollNotification>(
      onNotification: _onScroll,
      child: GridView.builder(
        controller: _scroll,
        // 惯性滚动 + 弹性回弹，不生硬停住。
        physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
        padding: EdgeInsets.fromLTRB(pad, metrics.compactHeight ? 10 : 14, pad, 20),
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
            widget.items.skip(index + columns).take(columns).map((e) => e.cover),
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
    if (!widget.loadingMore && widget.loadMoreError == null) return grid;
    return Column(
      children: [
        Expanded(child: grid),
        Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: widget.loadingMore
              ? SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2, color: VodColors.accent))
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
  const _AsyncBody({required this.future, required this.builder, required this.onRetry, this.skeletonRows = false, this.skeletonCategoryBar = false});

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
          transitionBuilder: (child, animation) => FadeTransition(opacity: animation, child: child),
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
        items: [for (final e in favorites) VodItem(id: e.mediaId, title: e.title, cover: e.cover, subtitle: e.sourceName)],
      ),
    if (history.isNotEmpty)
      VodSection(
        id: '__history__',
        title: S.current.vodWatchHistory,
        items: [for (final e in history) VodItem(id: e.mediaId, title: e.title, cover: e.cover, subtitle: _historySubtitle(e))],
      ),
  ];
}

String _historySubtitle(PlaybackHistoryEntry entry) {
  // 历史副标题用原始集名，不拼「第 X 集」（集名可能是日期/期号）。
  final episode = entry.episodeLabel.trim();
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
class _FavoritesView extends StatelessWidget {
  final VodSourceSession? session;

  /// 空状态「去首页看看」动作；无可用源时为空（只留文字引导）。
  final VoidCallback? onBrowseHome;
  const _FavoritesView({required this.session, this.onBrowseHome});

  void _openItem(BuildContext context, VodSection section, int index) {
    final item = section.items[index];
    final meta = _savedMeta(section, index);
    if (meta == null) return;
    openSavedVodItem(
      context,
      currentSession: session,
      sourceId: meta.sourceId,
      mediaId: item.id,
      title: item.title,
      cover: item.cover,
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
      session: session,
      item: item,
      actionsOverride: [
        (
          icon: Icons.play_arrow,
          label: S.current.vodPlayNow,
          action: () => playSavedVodItem(
            context,
            currentSession: session,
            sourceId: meta.sourceId,
            mediaId: item.id,
            title: item.title,
            cover: item.cover,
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

  Widget _card(BuildContext context, VodSection section, int index, {required bool portrait}) {
    final item = section.items[index];
    final meta = _savedMeta(section, index);
    return VodFadeSlideIn(
      index: index,
      id: 'saved-${section.id}-${meta?.sourceId}-${item.id}',
      child: VodPosterCard(
        item: item,
        portraitHome: portrait,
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
            if (onBrowseHome != null) ...[const SizedBox(height: 20), VodChip(title: S.current.vodBrowseHome, selected: true, onTap: onBrowseHome)],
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
      physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
      padding: const EdgeInsets.only(bottom: 24),
      itemCount: sections.length,
      itemBuilder: (context, index) {
        final section = sections[index];
        return VodFadeSlideIn(
          index: index,
          id: 'saved-section-${section.id}',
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
                  scrollDirection: Axis.horizontal,
                  physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
                  padding: EdgeInsets.symmetric(horizontal: metrics.pagePadding),
                  itemCount: section.items.length,
                  separatorBuilder: (_, _) => SizedBox(width: metrics.gridSpacing),
                  itemBuilder: (context, itemIndex) {
                    VodCoverPrecache.precache(context, section.items.skip(itemIndex + 1).take(4).map((e) => e.cover), cacheWidth: 420);
                    return SizedBox(width: cardWidth, child: _card(context, section, itemIndex, portrait: false));
                  },
                ),
              ),
            ],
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
  final ValueNotifier<bool> _showBackToTop = ValueNotifier(false);

  @override
  void initState() {
    super.initState();
    _future = widget.session.homeSections();
  }

  @override
  void dispose() {
    _portraitScroll.dispose();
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
                  scrollDirection: Axis.horizontal,
                  physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
                  padding: EdgeInsets.symmetric(horizontal: metrics.pagePadding),
                  itemCount: section.items.length,
                  separatorBuilder: (_, _) => SizedBox(width: metrics.gridSpacing),
                  itemBuilder: (context, itemIndex) {
                    VodCoverPrecache.precache(context, section.items.skip(itemIndex + 1).take(4).map((e) => e.cover), cacheWidth: 420);
                    return SizedBox(
                      width: cardWidth,
                      child: VodFadeSlideIn(
                        index: itemIndex,
                        id: 'home-${widget.session.info.id}-${section.id}-${section.items[itemIndex].id}',
                        child: VodPosterCard(
                          item: section.items[itemIndex],
                          autofocus: form.usesRemoteFocus && index == 0 && itemIndex == 0,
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
      color: _PortraitColors.accent,
      backgroundColor: const Color(0xFF1C1C1C),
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
                                  section.items.skip(itemIndex + 1).take(3).map((e) => e.cover),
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

/// 分类 Tab 条：单行文字 Tab + 主题色下划线。
/// 横屏分类模式（方案二）它顶替源 Tab 占顶栏主位（[inTopBar]，
/// 无自身底边框/高度随顶栏）；竖屏分类时在内容上方一行。
/// TV 遥控聚焦主题色框+下划线，桌面悬停无框，聚焦/选中自动滚到可视区。
class _CategoryFilterBar extends StatelessWidget {
  final List<VodCategory> categories;
  final String? selectedId;
  final ValueChanged<VodCategory> onSelect;
  final bool inTopBar;
  const _CategoryFilterBar({required this.categories, required this.selectedId, required this.onSelect, this.inTopBar = false});

  @override
  Widget build(BuildContext context) {
    final form = vodFormOf(context);
    final metrics = VodLandscapeMetrics.of(context);
    final pad = inTopBar ? 4.0 : (form.isPortrait ? form.pagePadding : metrics.pagePadding);
    return Container(
      height: inTopBar ? metrics.sourceBarHeight : (form.isPortrait ? 48 : metrics.chipBarHeight),
      decoration: inTopBar
          ? null
          : const BoxDecoration(
              border: Border(bottom: BorderSide(color: VodColors.divider)),
            ),
      child: categories.isEmpty
          ? Align(
              alignment: Alignment.centerLeft,
              child: Text(
                S.current.vodCategories,
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: Colors.white),
              ),
            )
          : ListView.separated(
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
              padding: EdgeInsets.symmetric(horizontal: pad, vertical: form.isPortrait ? 4 : 6),
              itemCount: categories.length,
              separatorBuilder: (_, _) => SizedBox(width: form.isTv ? 28 : 20),
              itemBuilder: (context, index) {
                final category = categories[index];
                return _CategoryTab(title: category.label, selected: category.id == selectedId, onTap: () => onSelect(category));
              },
            ),
    );
  }
}

class _CategoryTab extends StatelessWidget {
  final String title;
  final bool selected;
  final VoidCallback onTap;
  const _CategoryTab({required this.title, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final form = vodFormOf(context);
    final metrics = VodLandscapeMetrics.of(context);
    Widget tab(bool focused, [bool pressed = false]) {
      return AnimatedScale(
        scale: pressed ? 0.95 : (focused ? 1.06 : 1.0),
        duration: VodMotion.duration(context, const Duration(milliseconds: 180)),
        curve: VodMotion.curve,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          decoration: BoxDecoration(
            border: Border.all(color: focused && form.usesRemoteFocus ? VodColors.accent : Colors.transparent, width: 2),
            borderRadius: BorderRadius.circular(10),
            color: focused ? VodColors.surfaceHigh : Colors.transparent,
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                title,
                maxLines: 1,
                style: TextStyle(
                  fontSize: form.isPortrait ? 16 : metrics.chipFontSize + 1,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected || focused ? Colors.white : VodColors.textSecondary,
                ),
              ),
              const SizedBox(height: 5),
              AnimatedContainer(
                duration: VodMotion.duration(context, VodMotion.normal),
                curve: VodMotion.curve,
                width: selected ? 22 : 0,
                height: 3,
                decoration: BoxDecoration(color: VodColors.accent, borderRadius: BorderRadius.circular(2)),
              ),
            ],
          ),
        ),
      );
    }

    if (form.isPortrait) {
      return VodPressable(
        pressedScale: 0.95,
        child: InkWell(onTap: onTap, borderRadius: BorderRadius.circular(10), child: tab(false)),
      );
    }
    return AppFocusable(
      tapToSelect: false,
      semanticLabel: title,
      onSelect: onTap,
      onFocusChange: (focused) {
        if (focused) {
          Scrollable.ensureVisible(context, alignment: 0.5, duration: const Duration(milliseconds: 250), curve: Curves.easeOutCubic);
        }
      },
      builder: (context, state, child) => GestureDetector(onTap: onTap, child: tab(state.focused, state.pressed)),
      child: GestureDetector(onTap: onTap, child: tab(false)),
    );
  }
}

class _CatalogView extends StatefulWidget {
  final VodSourceSession session;

  /// 分类列表/选中回同步源页：横屏分类 Tab 顶替源 Tab 占顶栏主位，
  /// 顶栏的分类条由源页按这份数据组装，点选回调回这里切换。
  final void Function(List<VodCategory> categories, String? selectedId, ValueChanged<VodCategory> onSelect)? onCategoriesChanged;
  const _CatalogView({required this.session, this.onCategoriesChanged});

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

  @override
  void initState() {
    super.initState();
    _categoriesFuture = _loadCategories();
  }

  Future<List<VodCategory>> _loadCategories() {
    return widget.session.categories().then((categories) {
      _categories = categories;
      if (categories.isNotEmpty && mounted) {
        _category = categories.first;
        _loadFuture = _loadFirst(categories.first);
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
      _loadFuture = _loadFirst(category);
    });
    _reportCategories();
  }

  Future<void> _loadFirst(VodCategory category) async {
    final generation = ++_generation;
    try {
      final page = await widget.session.catalogList(category.id);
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
    try {
      final page = await widget.session.catalogList(category.id, cursor: next);
      if (!mounted) return;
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

  @override
  Widget build(BuildContext context) {
    return _AsyncBody<List<VodCategory>>(
      future: _categoriesFuture,
      skeletonCategoryBar: true,
      onRetry: () => setState(() {
        _categoriesFuture = _loadCategories();
      }),
      builder: (categories) {
        if (categories.isEmpty) return VodEmptyState(icon: Icons.grid_view_outlined, message: S.current.vodNoCategories);
        final form = vodFormOf(context);
        return Column(
          children: [
            // 竖屏分类条在内容上方；横屏分类 Tab 已顶替源 Tab
            // 占顶栏主位（方案二），内容区不再重复一行。
            if (form.isPortrait) _CategoryFilterBar(categories: categories, selectedId: _category?.id, onSelect: _selectCategory),
            if (_loadError != null && _items.isNotEmpty) VodInlineError(error: _loadError!, onRetry: _refresh),
            Expanded(
              child: _items.isNotEmpty
                  ? _PosterGrid(
                      items: _items,
                      session: widget.session,
                      onRefresh: _refresh,
                      onLoadMore: _next == null ? null : _loadMore,
                      loadingMore: _loadingMore,
                      loadMoreError: _loadMoreError,
                    )
                  : _AsyncBody<void>(
                      future: _loadFuture,
                      onRetry: _refresh,
                      builder: (_) => _items.isEmpty
                          ? VodEmptyState(icon: Icons.inbox_outlined, message: S.current.vodNoContent, actionLabel: S.current.refresh, onAction: _refresh)
                          : _PosterGrid(
                              items: _items,
                              session: widget.session,
                              onRefresh: _refresh,
                              onLoadMore: _next == null ? null : _loadMore,
                              loadingMore: _loadingMore,
                              loadMoreError: _loadMoreError,
                            ),
                    ),
            ),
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
  bool get visible => items.isNotEmpty || error != null;
}

/// 独立搜索页：点搜索弹出，不再嵌在首页里。
/// 在当前订阅的各个源中分别搜索（限并发，防多仓时低端盒子卡顿），
/// 有结果的源全部展示：每个源一个区块，源名称一行标题，
/// 下面该源结果左右横向滚动一行；纵向滚动看各个源。
/// 无结果/不支持搜索的源不展示；失败的源保留区块可重试。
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

  void _submit([String? word]) {
    final query = (word ?? _controller.text).trim();
    if (query.isEmpty) return;
    if (word != null) _controller.text = word;
    FocusScope.of(context).unfocus();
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
    VodSearchHistory.record(query).then((_) {
      if (mounted) setState(() => _history = VodSearchHistory.all());
    });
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

  void _retrySource(_SourceSearch state) {
    setState(() {
      state
        ..error = null
        ..searching = true
        ..searched = false;
    });
    _searchOne(state, _generation);
  }

  Future<void> _loadMore(_SourceSearch state) async {
    final session = state.session;
    final next = state.next;
    if (session == null || next == null || state.loadingMore) return;
    setState(() {
      state
        ..loadingMore = true
        ..loadMoreError = null;
    });
    try {
      final page = await session.search(_query, cursor: next);
      if (!mounted) return;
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

  Widget _buildResults(VodForm form) {
    final visible = _states.where((e) => e.visible).toList();
    final searchingCount = _states.where((e) => e.searching).length;
    if (visible.isEmpty && searchingCount == 0) {
      return VodEmptyState(icon: Icons.search_off_outlined, message: S.current.vodSearchNoResults(_states.length, _query));
    }
    final pad = form.isPortrait ? 12.0 : VodLandscapeMetrics.of(context).pagePadding;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (searchingCount > 0)
          Padding(
            padding: EdgeInsets.fromLTRB(pad, 2, pad, 6),
            child: Row(
              children: [
                SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: VodColors.accent)),
                const SizedBox(width: 10),
                Text(
                  S.current.vodSearchingSources(_query, _states.length - searchingCount, _states.length),
                  style: const TextStyle(fontSize: 13, color: VodColors.textSecondary),
                ),
              ],
            ),
          ),
        Expanded(
          child: ListView.builder(
            physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
            padding: EdgeInsets.only(bottom: 24),
            itemCount: visible.length,
            itemBuilder: (context, index) => _buildSourceSection(form, visible[index]),
          ),
        ),
      ],
    );
  }

  /// 一个源的区块：源名称一行标题 + 结果一行横滑。
  Widget _buildSourceSection(VodForm form, _SourceSearch state) {
    final pad = form.isPortrait ? 12.0 : VodLandscapeMetrics.of(context).pagePadding;
    return VodFadeSlideIn(
      id: 'search-src-${state.info.id}-$_query',
      child: Padding(
        padding: const EdgeInsets.only(bottom: 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(pad, 10, pad, 10),
              child: Row(
                children: [
                  Expanded(
                    child: VodSectionHeader(title: state.name, count: state.items.isEmpty ? null : state.items.length),
                  ),
                  if (state.loadingMore)
                    SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: VodColors.accent)),
                ],
              ),
            ),
            if (state.items.isEmpty && state.error != null)
              Padding(
                padding: EdgeInsets.symmetric(horizontal: pad, vertical: form.isPortrait ? 4 : 6),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        S.current.vodSearchFailed(vodFriendlyError(state.error!)),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 13, color: VodColors.textSecondary),
                      ),
                    ),
                    const SizedBox(width: 10),
                    VodChip(title: S.current.vodRetry, icon: Icons.refresh, onTap: () => _retrySource(state)),
                  ],
                ),
              )
            else
              _SourceResultRow(state: state, onLoadMore: () => _loadMore(state)),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final form = vodFormOf(context);
    final pad = form.isPortrait ? form.pagePadding : VodLandscapeMetrics.of(context).pagePadding;
    return Scaffold(
      backgroundColor: form.isPortrait ? _PortraitColors.background : VodColors.background,
      body: SafeArea(
        // 横屏纯沉浸式铺满；竖屏保留安全区。
        top: form.isPortrait,
        bottom: form.isPortrait,
        left: form.isPortrait,
        right: form.isPortrait,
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
                      autofocus: form.isPortrait,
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
                        fillColor: VodColors.surface,
                        contentPadding: EdgeInsets.symmetric(vertical: form.isTv ? 18 : 14),
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(999), borderSide: BorderSide.none),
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
                  VodChip(title: S.current.vodSearch, selected: true, onTap: () => _submit()),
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
                  itemBuilder: (context, index) =>
                      VodChip(title: _suggestions[index], icon: Icons.search, onTap: () => _submit(_suggestions[index])),
                ),
              ),
            Expanded(child: _hasSearched ? _buildResults(form) : _buildGuide(form)),
          ],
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
            border: Border.all(color: state.focused && form.usesRemoteFocus ? VodColors.accent : Colors.transparent, width: 2),
            boxShadow: state.focused ? [BoxShadow(color: VodColors.accent.withValues(alpha: 0.4), blurRadius: 16)] : null,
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
  const _SourceResultRow({required this.state, required this.onLoadMore});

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
    final pad = form.isPortrait ? 12.0 : metrics.pagePadding;
    final cardWidth = form.isPortrait
        ? (MediaQuery.sizeOf(context).width - 24 - 16) / 3.15
        : metrics.sectionCardWidthFor(metrics.contentWidth);
    final rowHeight = form.isPortrait ? cardWidth * 1.5 + 40 : metrics.sectionRailHeightFor(cardWidth);
    final showTail = state.loadingMore || state.loadMoreError != null;
    return SizedBox(
      height: rowHeight,
      child: ListView.separated(
        controller: _scroll,
        scrollDirection: Axis.horizontal,
        physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
        padding: EdgeInsets.symmetric(horizontal: pad, vertical: form.isPortrait ? 4 : 6),
        itemCount: state.items.length + (showTail ? 1 : 0),
        separatorBuilder: (_, _) => SizedBox(width: form.isPortrait ? 8 : metrics.gridSpacing),
        itemBuilder: (context, index) {
          if (index >= state.items.length) {
            return SizedBox(
              width: cardWidth,
              child: Center(
                child: state.loadingMore
                    ? CircularProgressIndicator(strokeWidth: 2, color: VodColors.accent)
                    : VodChip(title: S.current.vodRetry, icon: Icons.refresh, onTap: widget.onLoadMore),
              ),
            );
          }
          final item = state.items[index];
          VodCoverPrecache.precache(
            context,
            state.items.skip(index + 1).take(3).map((e) => e.cover),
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
            resolve: (_, serverId) => widget.session.resolveLive(channel.id, serverId: serverId),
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
                    return VodChip(
                      title: group.label,
                      fontSize: VodLandscapeMetrics.of(context).chipFontSize,
                      hPadding: VodLandscapeMetrics.of(context).chipHPadding,
                      selected: group.id == _group?.id,
                      onTap: () => setState(() {
                        _group = group;
                        _channelsFuture = widget.session.liveChannels(groupId: group.id);
                      }),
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
