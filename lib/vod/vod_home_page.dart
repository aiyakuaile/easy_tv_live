import 'package:dpad/dpad.dart';
import 'package:flutter/gestures.dart' show Drag;
import 'package:material_ui/material_ui.dart';

import '../plugin/plugin_models.dart';
import '../router_keys.dart';
import '../plugin/plugin_service.dart';
import '../plugin/plugin_store.dart';
import 'vod_detail_page.dart';
import 'vod_layout.dart';
import 'vod_player_page.dart';

/// 竖屏首页专用配色（深炭黑 + 红色主色），不影响横屏/TV 的全局配色。
abstract final class _PortraitColors {
  static const background = Color(0xFF121212);
  static const accent = Color(0xFFE50914);
  static const divider = Color(0xFF262626);
  static const textSecondary = Color(0xFF9A9A9A);
}

/// 量文字宽度（Tab 居中滚动要算每个 Tab 的位置，列表是懒构建的，
/// 不能靠找已构建的 Tab 位置，远处的 Tab 还没建出来）。
double _measureTextWidth(BuildContext context, String text, TextStyle style) {
  final painter = TextPainter(
    text: TextSpan(text: text, style: style),
    textDirection: TextDirection.ltr,
    textScaler: MediaQuery.textScalerOf(context),
    maxLines: 1,
  )..layout();
  return painter.width;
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
  if (index < 0 || index >= widths.length || viewportWidth <= 0) return 0;
  var left = leadingPadding;
  for (var i = 0; i < index; i++) {
    left += widths[i] + spacing;
  }
  final target = left + widths[index] / 2 - viewportWidth / 2;
  return target.clamp(0.0, maxScrollExtent < 0 ? 0.0 : maxScrollExtent);
}

/// 影视首页：激活影视订阅后显示。三种形态两套规则（见 [VodForm]）：
/// 手机竖屏触摸优先（文字源 Tab 即标题栏、搜索/设置固定在右侧、
/// 栏目横向滑动行、下拉刷新）；
/// 手机横屏 / 安卓 TV 大屏布局（左侧栏导航、遥控焦点）。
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
  String? _error;
  bool _settingsOpening = false;
  int _sourceGeneration = 0;

  @override
  void initState() {
    super.initState();
    _initSources();
  }

  Future<void> _initSources() async {
    final generation = ++_sourceGeneration;
    // 先补齐成人标记再过滤，避免成人源未确认时漏出
    await PluginStore.ensureSourceMeta();
    if (!mounted || generation != _sourceGeneration) return;
    _sources = PluginStore.allSources(subscriptionUrl: widget.subscriptionUrl);
    if (_sources.isEmpty) {
      final old = _session;
      _session = null;
      old?.dispose();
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
    _session?.dispose();
    super.dispose();
  }

  Future<void> _openSource(int index) async {
    final generation = ++_sourceGeneration;
    setState(() {
      _sourceIndex = index;
      _loading = true;
      _error = null;
    });
    final old = _session;
    _session = null;
    old?.dispose();
    try {
      final session = await VodSourceSession.open(_sources[index]);
      if (!mounted || generation != _sourceGeneration) {
        session.dispose();
        return;
      }
      setState(() {
        _session = session;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || generation != _sourceGeneration) return;
      setState(() {
        _loading = false;
        _error = '源加载失败：$e';
      });
    }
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
    await _initSources();
  }

  String get _currentSourceName => _sources.isEmpty ? '' : _sources[_sourceIndex.clamp(0, _sources.length - 1)].name;

  @override
  Widget build(BuildContext context) {
    final form = vodFormOf(context);
    final session = _session;
    // 竖屏转横屏后分页容器已卸载，大屏需要自己的会话，补开当前源。
    if (!form.isPortrait && _sources.isNotEmpty && session == null && !_loading && _error == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _session == null && !_loading) _openSource(_sourceIndex.clamp(0, _sources.length - 1));
      });
    }
    return Scaffold(
      backgroundColor: form.isPortrait ? _PortraitColors.background : VodColors.background,
      // 竖屏没有应用标题栏：源名称文字 Tab 本身就是标题栏，
      // 搜索/设置固定在 Tab 行右侧（纯触摸，没有遥控操作）。
      // 横屏/TV 设置在左侧栏底部，可遥控聚焦。
      body: SafeArea(
        // 切源/加载完成时内容淡入上浮，不硬切。
        child: form.isPortrait && _sources.isNotEmpty
            ? _PortraitPager(
                // 源列表变化（设置里开关源）时重建分页，初始页保持当前源。
                key: ValueKey('pager-${widget.subscriptionUrl}-${_sources.map((e) => e.id).join(',')}'),
                sources: _sources,
                initialIndex: _sourceIndex.clamp(0, _sources.length - 1),
                onSourceChanged: (index) => _sourceIndex = index,
                onOpenSettings: _openSettings,
              )
            : VodFadeSlideIn(
                key: ValueKey(
                  session != null && !_loading && _error == null
                      ? 'src-${session.info.id}-${session.info.url}'
                      : 'placeholder-$_loading-$_error',
                ),
                child: session != null && !_loading && _error == null
                    ? _VodSourceView(
                        key: ValueKey(session.info.id + session.info.url),
                        session: session,
                        sources: _sources,
                        sourceIndex: _sourceIndex,
                        onSelectSource: _openSource,
                        sourceBar: _buildSourceBar(form),
                        onOpenSettings: _openSettings,
                      )
                    : _buildPlaceholder(form),
              ),
      ),
    );
  }

  /// 大屏源 Tab：多仓横滑切换；单仓只显示源名。
  /// 竖屏不用这里，源 Tab 在 [_PortraitTopBar] 里和搜索/设置同一行。
  Widget _buildSourceBar(VodForm form) {
    if (form.isPortrait) return const SizedBox.shrink();
    if (_sources.length <= 1) {
      return Padding(
        padding: EdgeInsets.fromLTRB(form.pagePadding, 20, form.pagePadding, 4),
        child: Row(
          children: [
            const Icon(Icons.movie_creation_outlined, color: VodColors.accent, size: 26),
            const SizedBox(width: 10),
            Text(
              _currentSourceName,
              style: TextStyle(fontSize: form.isTv ? 26 : 20, fontWeight: FontWeight.w700),
            ),
          ],
        ),
      );
    }
    return _LargeSourceBar(sources: _sources, sourceIndex: _sourceIndex, form: form, onSelectSource: _openSource);
  }

  /// 无源 / 加载中 / 加载失败：设置入口在任何状态下都必须可达，
  /// 否则切到影视会被困在首页。竖屏靠 Tab 行右侧图标，大屏靠左侧栏占位。
  Widget _buildPlaceholder(VodForm form) {
    final Widget content;
    if (_sources.isEmpty && !_loading) {
      content = VodEmptyState(
        icon: Icons.movie_filter_outlined,
        message: '这个订阅里没有开启的源\n到订阅页的源设置里开启，或打开成人内容开关',
        actionLabel: '打开设置',
        onAction: _openSettings,
      );
    } else if (_error != null) {
      content = VodEmptyState(
        icon: Icons.cloud_off_outlined,
        message: _error!,
        actionLabel: '重试',
        onAction: () => _openSource(_sourceIndex),
      );
    } else {
      // 加载中用海报骨架屏占位，比孤零零的转圈有质感。
      content = VodSkeleton(sectionRows: form.isPortrait);
    }
    if (form.isPortrait) {
      // 加载/失败/无源时也保留源 Tab 行，设置始终可达；搜索此时不可用置灰。
      return Column(
        children: [
          _PortraitTopBar(sources: _sources, sourceIndex: _sourceIndex, onSelectSource: _openSource, onOpenSettings: _openSettings),
          Expanded(child: content),
        ],
      );
    }
    return Row(
      children: [
        _VodRail(entries: const [], current: null, onSelect: (_) {}, onOpenSettings: _openSettings),
        Expanded(child: content),
      ],
    );
  }
}

enum _VodEntry { home, catalog, search, live }

extension on _VodEntry {
  String get label => switch (this) {
    _VodEntry.home => '首页',
    _VodEntry.catalog => '分类',
    _VodEntry.search => '搜索',
    _VodEntry.live => '直播',
  };
  IconData get icon => switch (this) {
    _VodEntry.home => Icons.home_outlined,
    _VodEntry.catalog => Icons.grid_view_outlined,
    _VodEntry.search => Icons.search,
    _VodEntry.live => Icons.live_tv_outlined,
  };
}

/// 大屏源 Tab：横滑胶囊，选中/聚焦的 Tab 自动滚动居中，
/// 遥控左右移动焦点时 Tab 始终在可视区中间附近，不会跑出屏幕。
class _LargeSourceBar extends StatefulWidget {
  final List<PluginSourceInfo> sources;
  final int sourceIndex;
  final VodForm form;
  final ValueChanged<int> onSelectSource;
  const _LargeSourceBar({required this.sources, required this.sourceIndex, required this.form, required this.onSelectSource});

  @override
  State<_LargeSourceBar> createState() => _LargeSourceBarState();
}

class _LargeSourceBarState extends State<_LargeSourceBar> {
  // 切源时首页会经历加载占位、源 Tab 栏重建，偏移存静态变量，
  // 重建后从原位置开始，不会先闪回最左边再滚过来。
  static double _savedOffset = 0;

  late final ScrollController _scroll = ScrollController(initialScrollOffset: _savedOffset);
  double _viewportWidth = 0;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (_scroll.hasClients) _savedOffset = _scroll.offset;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _center(widget.sourceIndex, animate: false));
  }

  @override
  void didUpdateWidget(_LargeSourceBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.sourceIndex != widget.sourceIndex || oldWidget.sources.length != widget.sources.length) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _center(widget.sourceIndex, animate: true));
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _center(int index, {required bool animate}) {
    if (!mounted || !_scroll.hasClients || _viewportWidth <= 0) return;
    final form = widget.form;
    final widths = [
      for (var i = 0; i < widget.sources.length; i++)
        _measureTextWidth(
              context,
              widget.sources[i].name,
              TextStyle(fontSize: form.isTv ? 17 : 14, fontWeight: i == index ? FontWeight.w600 : FontWeight.normal),
            ) +
            (form.isTv ? 22 : 16) * 2 +
            2,
    ];
    final target = _centeredTabOffset(
      widths: widths,
      index: index,
      viewportWidth: _viewportWidth,
      leadingPadding: form.pagePadding,
      spacing: 10,
      maxScrollExtent: _scroll.position.maxScrollExtent,
    );
    if (animate) {
      _scroll.animateTo(target, duration: const Duration(milliseconds: 250), curve: Curves.easeOutCubic);
    } else {
      _scroll.jumpTo(target);
    }
  }

  @override
  Widget build(BuildContext context) {
    final form = widget.form;
    return SizedBox(
      height: form.isTv ? 72 : 56,
      child: LayoutBuilder(
        builder: (context, constraints) {
          _viewportWidth = constraints.maxWidth;
          return ListView.separated(
            controller: _scroll,
            scrollDirection: Axis.horizontal,
            padding: EdgeInsets.fromLTRB(form.pagePadding, 16, form.pagePadding, 8),
            itemCount: widget.sources.length,
            separatorBuilder: (_, _) => const SizedBox(width: 10),
            itemBuilder: (context, index) => VodChip(
              title: widget.sources[index].name,
              selected: index == widget.sourceIndex,
              autofocus: index == widget.sourceIndex,
              onFocusChange: (focused) {
                if (focused) _center(index, animate: true);
              },
              onTap: () {
                _center(index, animate: true);
                if (index != widget.sourceIndex) widget.onSelectSource(index);
              },
            ),
          );
        },
      ),
    );
  }
}

/// 大屏左侧栏：入口导航 + 底部设置。竖屏不使用。
class _VodRail extends StatelessWidget {
  final List<_VodEntry> entries;
  final _VodEntry? current;
  final ValueChanged<_VodEntry> onSelect;
  final VoidCallback onOpenSettings;
  const _VodRail({required this.entries, required this.current, required this.onSelect, required this.onOpenSettings});

  @override
  Widget build(BuildContext context) {
    final form = vodFormOf(context);
    final width = form.isTv ? 148.0 : 92.0;
    return Container(
      width: width,
      decoration: const BoxDecoration(
        color: VodColors.surface,
        border: Border(right: BorderSide(color: VodColors.divider)),
      ),
      padding: EdgeInsets.symmetric(vertical: form.isTv ? 28 : 16, horizontal: 10),
      child: Column(
        children: [
          Icon(Icons.movie_creation_outlined, color: VodColors.accent, size: form.isTv ? 34 : 26),
          const SizedBox(height: 6),
          Text(
            '影视',
            style: TextStyle(fontSize: form.isTv ? 20 : 15, fontWeight: FontWeight.w700),
          ),
          SizedBox(height: form.isTv ? 36 : 22),
          for (final entry in entries)
            _RailItem(
              icon: entry.icon,
              label: entry.label,
              selected: entry == current,
              autofocus: entry == current,
              onTap: () => onSelect(entry),
            ),
          const Spacer(),
          _RailItem(icon: Icons.settings_outlined, label: '设置', selected: false, autofocus: entries.isEmpty, onTap: onOpenSettings),
        ],
      ),
    );
  }
}

class _RailItem extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool selected;
  final bool autofocus;
  final VoidCallback onTap;
  const _RailItem({required this.icon, required this.label, required this.selected, this.autofocus = false, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final form = vodFormOf(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: DpadFocusable(
        autofocus: autofocus,
        tapToSelect: false,
        semanticLabel: label,
        onSelect: onTap,
        builder: (context, state, child) => GestureDetector(
          onTap: onTap,
          child: AnimatedScale(
            scale: state.pressed ? 0.95 : (state.focused ? 1.06 : 1.0),
            duration: VodMotion.duration(context, const Duration(milliseconds: 200)),
            curve: VodMotion.curve,
            child: AnimatedContainer(
              duration: VodMotion.duration(context, VodMotion.normal),
              curve: VodMotion.curve,
              padding: EdgeInsets.symmetric(vertical: form.isTv ? 14 : 10),
              decoration: BoxDecoration(
                color: selected ? VodColors.accent : (state.focused ? VodColors.surfaceHigh : Colors.transparent),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: state.focused ? Colors.white : Colors.transparent, width: 2),
              ),
              child: Column(
                children: [
                  TweenAnimationBuilder<Color?>(
                    tween: ColorTween(end: selected || state.focused ? Colors.white : VodColors.textSecondary),
                    duration: VodMotion.duration(context, VodMotion.normal),
                    builder: (context, color, child) => Icon(icon, size: form.isTv ? 28 : 22, color: color),
                  ),
                  const SizedBox(height: 4),
                  AnimatedDefaultTextStyle(
                    duration: VodMotion.duration(context, VodMotion.normal),
                    curve: VodMotion.curve,
                    style: TextStyle(
                      fontSize: form.isTv ? 16 : 13,
                      color: selected || state.focused ? Colors.white : VodColors.textSecondary,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
                    ),
                    child: Text(label),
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
  final List<PluginSourceInfo> sources;
  final int sourceIndex;
  final ValueChanged<int> onSelectSource;
  final VoidCallback onOpenSettings;
  final VoidCallback? onSearch;
  final bool searchSelected;
  final VoidCallback? onLive;
  final bool liveSelected;
  final bool showLive;

  /// 首页纵向滚动偏移：Tab 栏据此渐变背景/分隔线，滚动时有层次感。
  final ValueNotifier<double>? scrollOffset;

  /// 内容区左右滑切源的分页进度（可为小数）：下划线与文字按进度插值。
  final ValueNotifier<double>? tabProgress;
  const _PortraitTopBar({
    required this.sources,
    required this.sourceIndex,
    required this.onSelectSource,
    required this.onOpenSettings,
    this.onSearch,
    this.searchSelected = false,
    this.onLive,
    this.liveSelected = false,
    this.showLive = false,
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

  late final ScrollController _scroll = ScrollController(initialScrollOffset: _savedOffset);

  /// Tab 可视区宽度（不含右侧固定的直播/搜索/设置图标），居中按这个算。
  double _viewportWidth = 0;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (_scroll.hasClients) _savedOffset = _scroll.offset;
    });
    // 初始选中（或重建后）直接定位到选中 Tab 居中，不播动画。
    WidgetsBinding.instance.addPostFrameCallback((_) => _center(widget.sourceIndex, animate: false));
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
    if (oldWidget.sourceIndex != widget.sourceIndex || oldWidget.sources.length != widget.sources.length) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _center(widget.sourceIndex, animate: true));
    }
  }

  /// 滑切源过程中 Tab 栏同步滚动，保持当前 Tab 居中趋势。
  void _onTabProgress() {
    final progress = widget.tabProgress?.value;
    if (progress == null || !mounted || !_scroll.hasClients || _viewportWidth <= 0 || widget.sources.isEmpty) return;
    final clamped = progress.clamp(0.0, (widget.sources.length - 1).toDouble());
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
    for (var i = 0; i < widget.sources.length; i++)
      _measureTextWidth(
        context,
        widget.sources[i].name,
        TextStyle(fontSize: i == selectedIndex ? 20 : 16, height: 1.1, fontWeight: i == selectedIndex ? FontWeight.w700 : FontWeight.w400),
      ),
  ];

  void _center(int index, {required bool animate}) {
    if (!mounted || !_scroll.hasClients || _viewportWidth <= 0) return;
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
    if (animate) {
      _scroll.animateTo(target, duration: const Duration(milliseconds: 250), curve: Curves.easeOutCubic);
    } else {
      _scroll.jumpTo(target);
    }
  }

  void _tapTab(int index) {
    // 主流频道栏交互：点哪个 Tab，哪个就平滑滚到中间。
    _center(index, animate: true);
    if (index != widget.sourceIndex) widget.onSelectSource(index);
  }

  @override
  Widget build(BuildContext context) {
    final sources = widget.sources;
    // 每个 Tab 未选中/选中两种字号下的文字宽度，滑切源时按权重插值，
    // 下划线位置/宽度与文字大小同步连续变化（头条式联动）。
    final smallWidths = [
      for (final source in sources)
        _measureTextWidth(context, source.name, const TextStyle(fontSize: 16, height: 1.1, fontWeight: FontWeight.w400)),
    ];
    final largeWidths = [
      for (final source in sources)
        _measureTextWidth(context, source.name, const TextStyle(fontSize: 20, height: 1.1, fontWeight: FontWeight.w700)),
    ];
    double weightFor(int index, double? progress) {
      if (progress == null) return index == widget.sourceIndex ? 1 : 0;
      return (1 - (progress - index).abs()).clamp(0.0, 1.0);
    }

    ({double left, double width}) underlineFor(double? progress) {
      var left = 12.0;
      for (var i = 0; i < sources.length; i++) {
        final w = weightFor(i, progress);
        final tabWidth = smallWidths[i] + (largeWidths[i] - smallWidths[i]) * w;
        if (w > 0) {
          // 下划线在相邻 Tab 之间按权重混合位置与宽度。
          final underlineWidth = tabWidth * 0.5;
          final underlineLeft = left + tabWidth * 0.25;
          if (progress == null || w == 1) return (left: underlineLeft, width: underlineWidth);
          // 混合当前与下一个有重量的 Tab
          var nextLeft = left + tabWidth + 22;
          for (var j = i + 1; j < sources.length; j++) {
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
      final t = (scrollOffset / 48).clamp(0.0, 1.0);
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
                child: sources.isEmpty
                    ? const SizedBox.shrink()
                    : LayoutBuilder(
                        builder: (context, constraints) {
                          _viewportWidth = constraints.maxWidth;
                          Widget strip(double? progress) {
                            final underline = underlineFor(progress);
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
                                          for (var index = 0; index < sources.length; index++) ...[
                                            if (index > 0) const SizedBox(width: 22),
                                            _PortraitSourceTab(
                                              title: sources[index].name,
                                              selected: index == widget.sourceIndex,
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
                  tooltip: '直播',
                  onPressed: widget.onLive,
                  icon: Icons.live_tv_outlined,
                  color: widget.liveSelected ? _PortraitColors.accent : Colors.white,
                ),
              VodIconButton(
                tooltip: '搜索',
                onPressed: widget.onSearch,
                icon: Icons.search,
                color: widget.onSearch == null
                    ? _PortraitColors.textSecondary.withValues(alpha: 0.45)
                    : widget.searchSelected
                    ? _PortraitColors.accent
                    : Colors.white,
              ),
              VodIconButton(tooltip: '设置', onPressed: widget.onOpenSettings, icon: Icons.settings_outlined, color: Colors.white),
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
                    final weight = selectionWeight;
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

/// 竖屏内容区左右滑切源（头条式 ViewPager 联动）：
/// 每页一个源，Tab 下划线/文字按滑动进度插值，Tab 栏同步滚动；
/// 源会话缓存住，滑回去不重拉，相邻页预加载避免滑过去才转圈。
class _PortraitPager extends StatefulWidget {
  final List<PluginSourceInfo> sources;
  final int initialIndex;
  final ValueChanged<int> onSourceChanged;
  final VoidCallback onOpenSettings;
  const _PortraitPager({
    super.key,
    required this.sources,
    required this.initialIndex,
    required this.onSourceChanged,
    required this.onOpenSettings,
  });

  @override
  State<_PortraitPager> createState() => _PortraitPagerState();
}

class _PortraitPagerState extends State<_PortraitPager> {
  late final PageController _pageController = PageController(initialPage: widget.initialIndex);
  late final ValueNotifier<double> _progress = ValueNotifier(widget.initialIndex.toDouble());
  final ValueNotifier<double> _scrollOffset = ValueNotifier(0);
  late int _currentIndex = widget.initialIndex;

  /// 源会话缓存：加载过的源不重复请求，滑回去直接显示。
  final Map<int, Future<VodSourceSession>> _sessionFutures = {};
  final Map<int, VodSourceSession> _sessions = {};
  final Map<int, GlobalKey<_VodSourceViewState>> _pageKeys = {};

  /// 当前页入口：搜索/直播状态下禁用滑切源，回到首页才启用。
  _VodEntry? _currentEntry;
  Drag? _rowHandoffDrag;

  @override
  void initState() {
    super.initState();
    _pageController.addListener(() {
      if (_pageController.hasClients && _pageController.page != null) {
        _progress.value = _pageController.page!;
      }
    });
    _loadSession(_currentIndex);
    WidgetsBinding.instance.addPostFrameCallback((_) => _preloadAdjacent(_currentIndex));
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
      if (mounted && index == _currentIndex) setState(() {});
      return session;
    });
  }

  void _preloadAdjacent(int index) {
    for (final neighbor in [index - 1, index + 1]) {
      if (neighbor >= 0 && neighbor < widget.sources.length) {
        _loadSession(neighbor).then((_) {}, onError: (_) {});
      }
    }
  }

  bool get _swipeEnabled => _currentEntry == null || _currentEntry == _VodEntry.home || _currentEntry == _VodEntry.catalog;

  void _goToPage(int index) {
    if (index == _currentIndex) return;
    _pageController.animateToPage(index, duration: VodMotion.duration(context, const Duration(milliseconds: 340)), curve: VodMotion.curve);
  }

  void _onPageChanged(int index) {
    setState(() {
      _currentIndex = index;
      _currentEntry = null;
    });
    _scrollOffset.value = 0;
    widget.onSourceChanged(index);
    _loadSession(index);
    _preloadAdjacent(index);
  }

  /// 栏目行滑到头继续滑：把 overscroll 喂给 PageView 的拖拽，
  /// 页面跟随手指移动，松手按分页物理吸附到相邻源或弹回。
  void _onRowOverscroll(OverscrollNotification notification) {
    if (!_swipeEnabled || notification.dragDetails == null || !_pageController.hasClients) return;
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

  VodSourceSession? get _currentSession => _sessions[_currentIndex];

  @override
  Widget build(BuildContext context) {
    final session = _currentSession;
    return Column(
      children: [
        _PortraitTopBar(
          sources: widget.sources,
          sourceIndex: _currentIndex,
          onSelectSource: _goToPage,
          onOpenSettings: widget.onOpenSettings,
          onSearch: session?.hasSearch == true ? () => _pageKeys[_currentIndex]?.currentState?.togglePortraitEntry(_VodEntry.search) : null,
          searchSelected: _currentEntry == _VodEntry.search,
          onLive: session?.hasLive == true ? () => _pageKeys[_currentIndex]?.currentState?.togglePortraitEntry(_VodEntry.live) : null,
          liveSelected: _currentEntry == _VodEntry.live,
          showLive: session?.hasLive ?? false,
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
                  _scrollOffset.value = notification.metrics.pixels;
                }
                return false;
              },
              child: PageView.builder(
                controller: _pageController,
                physics: _swipeEnabled ? const PageScrollPhysics(parent: BouncingScrollPhysics()) : const NeverScrollableScrollPhysics(),
                itemCount: widget.sources.length,
                onPageChanged: _onPageChanged,
                itemBuilder: (context, index) => _buildPage(index),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildPage(int index) {
    return FutureBuilder<VodSourceSession>(
      future: _loadSession(index),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const VodSkeleton(sectionRows: true);
        }
        if (snapshot.hasError) {
          return VodEmptyState(
            icon: Icons.cloud_off_outlined,
            message: '源加载失败：${snapshot.error}',
            actionLabel: '重试',
            onAction: () => setState(() {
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
            onSelectSource: _goToPage,
            sourceBar: const SizedBox.shrink(),
            onOpenSettings: widget.onOpenSettings,
            showPortraitTopBar: false,
            onEntryChanged: (entry) {
              if (index == _currentIndex) setState(() => _currentEntry = entry);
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
  final Widget sourceBar;
  final VoidCallback onOpenSettings;

  /// 竖屏分页切源时 Tab 栏在 PageView 外统一绘制，页内不再重复。
  final bool showPortraitTopBar;

  /// 入口（首页/搜索/直播）变化通知分页容器，用于禁用/启用滑切源。
  final ValueChanged<_VodEntry?>? onEntryChanged;
  const _VodSourceView({
    super.key,
    required this.session,
    required this.sources,
    required this.sourceIndex,
    required this.onSelectSource,
    required this.sourceBar,
    required this.onOpenSettings,
    this.showPortraitTopBar = true,
    this.onEntryChanged,
  });

  @override
  State<_VodSourceView> createState() => _VodSourceViewState();
}

class _VodSourceViewState extends State<_VodSourceView> {
  late final List<_VodEntry> _entries;
  _VodEntry? _entry;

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
    final session = widget.session;
    _entries = [
      if (session.hasHome) _VodEntry.home,
      if (session.hasCatalog) _VodEntry.catalog,
      if (session.hasSearch) _VodEntry.search,
      if (session.hasLive) _VodEntry.live,
    ];
    _entry = _entries.firstOrNull;
  }

  Widget _content([_VodEntry? entry]) {
    final effective = entry ?? _entry;
    // 入口切换（首页/分类/搜索/直播）内容淡入上浮，不硬切。
    return VodFadeSlideIn(
      key: ValueKey('entry-$effective-${widget.session.info.id}'),
      child: switch (effective) {
        _VodEntry.home => _HomeSectionsView(session: widget.session),
        _VodEntry.catalog => _CatalogView(session: widget.session),
        _VodEntry.search => _SearchView(session: widget.session),
        _VodEntry.live => _LiveView(session: widget.session),
        null => const VodEmptyState(icon: Icons.inbox_outlined, message: '该源没有可浏览的内容入口'),
      },
    );
  }

  /// 竖屏默认落点：有首页进首页；没有首页的源退回分类/搜索/直播，
  /// 避免去掉分类入口展示后这类源在竖屏无内容可看。
  _VodEntry? get _portraitDefaultEntry {
    for (final entry in [_VodEntry.home, _VodEntry.catalog, _VodEntry.search, _VodEntry.live]) {
      if (_entries.contains(entry)) return entry;
    }
    return null;
  }

  _VodEntry? get currentEntry => _entry;
  _VodEntry? get portraitDefaultEntry => _portraitDefaultEntry;

  void togglePortraitEntry(_VodEntry entry) {
    setState(() => _entry = _entry == entry ? _portraitDefaultEntry : entry);
    widget.onEntryChanged?.call(_entry);
  }

  void _togglePortraitEntry(_VodEntry entry) => togglePortraitEntry(entry);

  @override
  Widget build(BuildContext context) {
    final form = vodFormOf(context);
    if (form.isPortrait) {
      // 竖屏：文字源 Tab 即标题栏，默认首页内容；不展示分类入口，
      // 搜索/直播收进 Tab 行右侧图标，再点一次回到默认内容。
      // 横屏选过分类后转竖屏也回到首页（不改状态，转回去仍是分类）。
      final effectiveEntry = _entry == _VodEntry.catalog && widget.session.hasHome ? _VodEntry.home : _entry;
      if (!widget.showPortraitTopBar) return _content(effectiveEntry);
      return Column(
        children: [
          _PortraitTopBar(
            sources: widget.sources,
            sourceIndex: widget.sourceIndex,
            onSelectSource: widget.onSelectSource,
            onOpenSettings: widget.onOpenSettings,
            onSearch: widget.session.hasSearch ? () => _togglePortraitEntry(_VodEntry.search) : null,
            searchSelected: effectiveEntry == _VodEntry.search,
            onLive: widget.session.hasLive ? () => _togglePortraitEntry(_VodEntry.live) : null,
            liveSelected: effectiveEntry == _VodEntry.live,
            showLive: widget.session.hasLive,
            scrollOffset: _scrollOffset,
          ),
          Expanded(
            child: NotificationListener<ScrollNotification>(
              onNotification: (notification) {
                // 只认纵向主滚动，栏目横滑不影响 Tab 栏背景。
                if (notification.metrics.axis == Axis.vertical && notification.depth == 0) {
                  _scrollOffset.value = notification.metrics.pixels;
                }
                return false;
              },
              child: _content(effectiveEntry),
            ),
          ),
        ],
      );
    }
    // 横屏/TV：左侧栏导航，右侧源 Tab + 内容。
    return Row(
      children: [
        _VodRail(
          entries: _entries,
          current: _entry,
          onSelect: (entry) => setState(() => _entry = entry),
          onOpenSettings: widget.onOpenSettings,
        ),
        Expanded(
          child: Column(
            children: [
              widget.sourceBar,
              Expanded(child: _content()),
            ],
          ),
        ),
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

/// 封面图加载完成时淡入，避免图片突然蹦出来。
Widget _coverFadeIn(BuildContext context, Widget child, int? frame, bool wasSynchronouslyLoaded) {
  if (wasSynchronouslyLoaded || frame == null) return child;
  return TweenAnimationBuilder<double>(
    tween: Tween(begin: 0, end: 1),
    duration: VodMotion.duration(context, VodMotion.normal),
    curve: VodMotion.curve,
    builder: (context, value, child) => Opacity(opacity: value, child: child),
    child: child,
  );
}

/// 海报卡：圆角封面、评分角标、更新标记、标题与副标题。
/// 竖屏纯触摸，大屏遥控聚焦放大描边。
class VodPosterCard extends StatelessWidget {
  final VodItem item;
  final VoidCallback onTap;
  final bool autofocus;

  /// 竖屏首页紧凑卡：海报严格 2:3、评分在右上角、更新标记在左下角。
  /// 只用于竖屏首页栏目行，不改变横屏/TV 与搜索/分类网格的卡片。
  final bool portraitHome;
  const VodPosterCard({super.key, required this.item, required this.onTap, this.autofocus = false, this.portraitHome = false});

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
    final form = vodFormOf(context);
    if (portraitHome) {
      return VodPressable(
        child: InkWell(
          onTap: onTap,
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
                      if (item.cover.isNotEmpty)
                        Image.network(
                          item.cover,
                          fit: BoxFit.cover,
                          frameBuilder: _coverFadeIn,
                          errorBuilder: (_, _, _) => const _CoverPlaceholder(),
                        )
                      else
                        const _CoverPlaceholder(),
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
                              style: const TextStyle(fontSize: 10, height: 1.2, color: Colors.white),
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
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (item.cover.isNotEmpty)
                    Image.network(
                      item.cover,
                      fit: BoxFit.cover,
                      frameBuilder: _coverFadeIn,
                      errorBuilder: (_, _, _) => const _CoverPlaceholder(),
                    )
                  else
                    const _CoverPlaceholder(),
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
                ],
              ),
            ),
          ),
          const SizedBox(height: 7),
          Text(
            item.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: form.isTv ? 17 : 14, fontWeight: FontWeight.w500),
          ),
          if (item.cardSubtitle.isNotEmpty)
            Text(
              item.cardSubtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: form.isTv ? 14 : 12, color: VodColors.textSecondary),
            ),
        ],
      ),
    );
  }
}

class _CoverPlaceholder extends StatelessWidget {
  const _CoverPlaceholder();
  @override
  Widget build(BuildContext context) => Container(
    color: VodColors.surfaceHigh,
    child: const Icon(Icons.movie_outlined, size: 40, color: VodColors.textSecondary),
  );
}

class _PosterGrid extends StatelessWidget {
  final List<VodItem> items;
  final VodSourceSession session;

  /// 竖屏下拉刷新；大屏传 null（遥控没有下拉手势）。
  final Future<void> Function()? onRefresh;

  /// 加载更多（分页游标），null 表示没有下一页。
  final VoidCallback? onLoadMore;
  final bool loadingMore;
  const _PosterGrid({required this.items, required this.session, this.onRefresh, this.onLoadMore, this.loadingMore = false});

  @override
  Widget build(BuildContext context) {
    final form = vodFormOf(context);
    final width = MediaQuery.sizeOf(context).width;
    Widget grid = GridView.builder(
      // 惯性滚动 + 弹性回弹，不生硬停住。
      physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
      padding: EdgeInsets.fromLTRB(form.pagePadding, 12, form.pagePadding, 20),
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: form.posterColumns(width),
        crossAxisSpacing: form.isTv ? 20 : 12,
        mainAxisSpacing: form.isTv ? 24 : 16,
        childAspectRatio: 0.60,
      ),
      itemCount: items.length,
      itemBuilder: (context, index) => VodFadeSlideIn(
        index: index,
        id: 'grid-${session.info.id}-${items[index].id}',
        child: VodPosterCard(
          item: items[index],
          autofocus: form.usesRemoteFocus && index == 0,
          onTap: () => openVodDetail(context, session, items[index]),
        ),
      ),
    );
    if (form.isPortrait && onRefresh != null) {
      grid = RefreshIndicator(color: VodColors.accent, backgroundColor: VodColors.surface, onRefresh: onRefresh!, child: grid);
    }
    if (onLoadMore == null && !loadingMore) return grid;
    return Column(
      children: [
        Expanded(child: grid),
        Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: loadingMore
              ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2, color: VodColors.accent))
              : VodChip(title: '加载更多', icon: Icons.expand_more, onTap: onLoadMore),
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
  const _AsyncBody({required this.future, required this.builder, required this.onRetry, this.skeletonRows = false});

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<T>(
      future: future,
      builder: (context, snapshot) {
        // 骨架→内容淡入过渡，不硬切。
        final Widget child;
        if (snapshot.connectionState == ConnectionState.waiting) {
          child = VodSkeleton(key: const ValueKey('skeleton'), sectionRows: skeletonRows);
        } else if (snapshot.hasError) {
          child = VodEmptyState(
            key: const ValueKey('error'),
            icon: Icons.cloud_off_outlined,
            message: '加载失败：${snapshot.error}',
            actionLabel: '重试',
            onAction: onRetry,
          );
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

class _HomeSectionsView extends StatefulWidget {
  final VodSourceSession session;
  const _HomeSectionsView({required this.session});

  @override
  State<_HomeSectionsView> createState() => _HomeSectionsViewState();
}

class _HomeSectionsViewState extends State<_HomeSectionsView> {
  late Future<List<VodSection>> _future;
  List<VodSection>? _cached;

  @override
  void initState() {
    super.initState();
    _future = widget.session.homeSections();
  }

  Future<void> _refresh() async {
    // 刷新时保留已有内容，不闪回加载圈；失败也保留旧内容。
    try {
      final sections = await widget.session.homeSections();
      if (mounted) setState(() => _cached = sections);
    } catch (_) {
      if (_cached == null && mounted) {
        setState(() => _future = widget.session.homeSections());
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final form = vodFormOf(context);
    Widget buildSections(List<VodSection> sections) {
      if (sections.isEmpty) {
        return VodEmptyState(icon: Icons.inbox_outlined, message: '暂无内容', actionLabel: '刷新', onAction: _refresh);
      }
      if (form.isPortrait) {
        // 竖屏新设计：栏目纵向滚动，每栏一行海报可左右滑动看全部，
        // 无轮播、无分类行、无「更多」；下拉刷新保留。
        final visibleSections = sections.where((section) => section.items.isNotEmpty).toList();
        if (visibleSections.isEmpty) {
          return VodEmptyState(icon: Icons.inbox_outlined, message: '暂无内容', actionLabel: '刷新', onAction: _refresh);
        }
        return RefreshIndicator(
          color: _PortraitColors.accent,
          backgroundColor: const Color(0xFF1C1C1C),
          onRefresh: _refresh,
          child: ListView.builder(
            physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
            padding: const EdgeInsets.fromLTRB(12, 14, 12, 20),
            itemCount: visibleSections.length,
            itemBuilder: (context, index) {
              final section = visibleSections[index];
              return VodFadeSlideIn(
                index: index,
                id: 'section-${widget.session.info.id}-${section.title}',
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
                                itemBuilder: (context, itemIndex) => SizedBox(
                                  width: cardWidth,
                                  child: VodFadeSlideIn(
                                    index: itemIndex,
                                    id: 'home-${widget.session.info.id}-${section.title}-${section.items[itemIndex].id}',
                                    child: VodPosterCard(
                                      item: section.items[itemIndex],
                                      portraitHome: true,
                                      onTap: () => openVodDetail(context, widget.session, section.items[itemIndex]),
                                    ),
                                  ),
                                ),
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
        );
      }
      if (sections.length == 1) {
        return _PosterGrid(items: sections.first.items, session: widget.session, onRefresh: _refresh);
      }
      final railHeight = switch (form) {
        VodForm.phonePortrait => 216.0,
        VodForm.phoneLandscape => 248.0,
        VodForm.tv => 316.0,
      };
      final cardWidth = switch (form) {
        VodForm.phonePortrait => 118.0,
        VodForm.phoneLandscape => 140.0,
        VodForm.tv => 172.0,
      };
      Widget list = ListView.builder(
        physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
        padding: const EdgeInsets.only(bottom: 24),
        itemCount: sections.length,
        itemBuilder: (context, index) {
          final section = sections[index];
          return VodFadeSlideIn(
            index: index,
            id: 'section-${widget.session.info.id}-${section.title}',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: EdgeInsets.fromLTRB(form.pagePadding, 18, form.pagePadding, 12),
                  child: VodSectionHeader(title: section.title, count: section.items.length),
                ),
                SizedBox(
                  height: railHeight,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
                    padding: EdgeInsets.symmetric(horizontal: form.pagePadding),
                    itemCount: section.items.length,
                    separatorBuilder: (_, _) => SizedBox(width: form.isTv ? 18 : 12),
                    itemBuilder: (context, itemIndex) => SizedBox(
                      width: cardWidth,
                      child: VodFadeSlideIn(
                        index: itemIndex,
                        id: 'home-${widget.session.info.id}-${section.title}-${section.items[itemIndex].id}',
                        child: VodPosterCard(
                          item: section.items[itemIndex],
                          autofocus: form.usesRemoteFocus && index == 0 && itemIndex == 0,
                          onTap: () => openVodDetail(context, widget.session, section.items[itemIndex]),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      );
      // 下拉刷新是竖屏独有手势；大屏靠遥控切源/重进刷新。
      if (form.isPortrait) {
        list = RefreshIndicator(color: VodColors.accent, backgroundColor: VodColors.surface, onRefresh: _refresh, child: list);
      }
      return list;
    }

    final cached = _cached;
    if (cached != null) return buildSections(cached);
    return _AsyncBody<List<VodSection>>(
      future: _future,
      onRetry: _refresh,
      skeletonRows: true,
      builder: (sections) {
        _cached = sections;
        return buildSections(sections);
      },
    );
  }
}

class _CatalogView extends StatefulWidget {
  final VodSourceSession session;
  const _CatalogView({required this.session});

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

  @override
  void initState() {
    super.initState();
    _categoriesFuture = widget.session.categories().then((categories) {
      if (categories.isNotEmpty && mounted) {
        _category = categories.first;
        _loadFuture = _loadFirst(categories.first);
      }
      return categories;
    });
  }

  Future<void> _loadFirst(VodCategory category) async {
    final generation = ++_generation;
    final page = await widget.session.catalogList(category.id);
    if (!mounted || generation != _generation) return;
    setState(() {
      _items = page.items;
      _next = page.next;
    });
  }

  Future<void> _refresh() async {
    final category = _category;
    if (category == null) return;
    final future = _loadFirst(category);
    setState(() => _loadFuture = future);
    await future.catchError((_) {});
  }

  Future<void> _loadMore() async {
    final category = _category;
    final next = _next;
    if (category == null || next == null || _loadingMore) return;
    setState(() => _loadingMore = true);
    try {
      final page = await widget.session.catalogList(category.id, cursor: next);
      if (!mounted) return;
      setState(() {
        _items = [..._items, ...page.items];
        _next = page.next;
      });
    } catch (_) {
      // 加载更多失败保留已有内容，用户可再点一次
    } finally {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final form = vodFormOf(context);
    return _AsyncBody<List<VodCategory>>(
      future: _categoriesFuture,
      onRetry: () => setState(() => _categoriesFuture = widget.session.categories()),
      builder: (categories) {
        if (categories.isEmpty) return const VodEmptyState(icon: Icons.grid_view_outlined, message: '暂无分类');
        return Column(
          children: [
            SizedBox(
              height: form.isTv ? 64 : 52,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
                padding: EdgeInsets.fromLTRB(form.pagePadding, 6, form.pagePadding, 6),
                itemCount: categories.length,
                separatorBuilder: (_, _) => const SizedBox(width: 10),
                itemBuilder: (context, index) {
                  final category = categories[index];
                  return VodChip(
                    title: category.label,
                    selected: category.id == _category?.id,
                    onTap: () => setState(() {
                      _category = category;
                      _items = const [];
                      _next = null;
                      _loadFuture = _loadFirst(category);
                    }),
                  );
                },
              ),
            ),
            Expanded(
              child: _items.isNotEmpty
                  ? _PosterGrid(
                      items: _items,
                      session: widget.session,
                      onRefresh: _refresh,
                      onLoadMore: _next == null ? null : _loadMore,
                      loadingMore: _loadingMore,
                    )
                  : _AsyncBody<void>(
                      future: _loadFuture,
                      onRetry: _refresh,
                      builder: (_) => _items.isEmpty
                          ? VodEmptyState(icon: Icons.inbox_outlined, message: '暂无内容', actionLabel: '刷新', onAction: _refresh)
                          : _PosterGrid(
                              items: _items,
                              session: widget.session,
                              onRefresh: _refresh,
                              onLoadMore: _next == null ? null : _loadMore,
                              loadingMore: _loadingMore,
                            ),
                    ),
            ),
          ],
        );
      },
    );
  }
}

class _SearchView extends StatefulWidget {
  final VodSourceSession session;
  const _SearchView({required this.session});

  @override
  State<_SearchView> createState() => _SearchViewState();
}

class _SearchViewState extends State<_SearchView> {
  final TextEditingController _controller = TextEditingController();
  Future<void>? _future;
  List<VodItem> _items = const [];
  String? _next;
  bool _loadingMore = false;
  String _query = '';

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final query = _controller.text.trim();
    if (query.isEmpty) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _query = query;
      _items = const [];
      _next = null;
      _future = _searchFirst(query);
    });
  }

  Future<void> _searchFirst(String query) async {
    final page = await widget.session.search(query);
    if (!mounted) return;
    setState(() {
      _items = page.items;
      _next = page.next;
    });
  }

  Future<void> _loadMore() async {
    final next = _next;
    if (next == null || _loadingMore) return;
    setState(() => _loadingMore = true);
    try {
      final page = await widget.session.search(_query, cursor: next);
      if (!mounted) return;
      setState(() {
        _items = [..._items, ...page.items];
        _next = page.next;
      });
    } catch (_) {
    } finally {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final form = vodFormOf(context);
    return Column(
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(form.pagePadding, form.isPortrait ? 8 : 16, form.pagePadding, 12),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _controller,
                  autofocus: form.isPortrait,
                  style: TextStyle(fontSize: form.isTv ? 19 : 16),
                  decoration: InputDecoration(
                    hintText: '输入片名搜索',
                    hintStyle: const TextStyle(color: VodColors.textSecondary),
                    prefixIcon: const Icon(Icons.search, color: VodColors.textSecondary),
                    filled: true,
                    fillColor: VodColors.surface,
                    contentPadding: EdgeInsets.symmetric(vertical: form.isTv ? 18 : 14),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(999), borderSide: BorderSide.none),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(999),
                      borderSide: const BorderSide(color: VodColors.accent, width: 1.5),
                    ),
                  ),
                  textInputAction: TextInputAction.search,
                  onSubmitted: (_) => _submit(),
                ),
              ),
              const SizedBox(width: 12),
              VodChip(title: '搜索', selected: true, onTap: _submit),
            ],
          ),
        ),
        Expanded(
          child: _future == null
              ? const VodEmptyState(icon: Icons.search, message: '输入片名开始搜索')
              : _AsyncBody<void>(
                  future: _future!,
                  onRetry: _submit,
                  builder: (_) => _items.isEmpty
                      ? const VodEmptyState(icon: Icons.search_off_outlined, message: '没有找到相关内容')
                      : _PosterGrid(
                          items: _items,
                          session: widget.session,
                          onLoadMore: _next == null ? null : _loadMore,
                          loadingMore: _loadingMore,
                        ),
                ),
        ),
      ],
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
            setState(() => _channelsFuture = widget.session.liveChannels());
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
      onRetry: () => setState(() => _groupsFuture = widget.session.liveGroups()),
      builder: (groups) {
        return Column(
          children: [
            if (groups.length > 1)
              SizedBox(
                height: form.isTv ? 64 : 52,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: EdgeInsets.fromLTRB(form.pagePadding, 6, form.pagePadding, 6),
                  itemCount: groups.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 10),
                  itemBuilder: (context, index) {
                    final group = groups[index];
                    return VodChip(
                      title: group.label,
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
                      onRetry: () => setState(() => _channelsFuture = widget.session.liveChannels(groupId: _group?.id)),
                      builder: (page) {
                        if (page.items.isEmpty) {
                          return const VodEmptyState(icon: Icons.live_tv_outlined, message: '暂无频道');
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
                        final width = MediaQuery.sizeOf(context).width;
                        return GridView.builder(
                          physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
                          padding: EdgeInsets.fromLTRB(form.pagePadding, 12, form.pagePadding, 20),
                          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: form.isTv ? (width > 1500 ? 4 : 3) : 3,
                            crossAxisSpacing: 16,
                            mainAxisSpacing: 16,
                            childAspectRatio: 2.6,
                          ),
                          itemCount: page.items.length,
                          itemBuilder: (context, index) => VodFocusShell(
                            autofocus: index == 0,
                            radius: 14,
                            onTap: () => _playChannel(page.items[index]),
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 18),
                              decoration: BoxDecoration(color: VodColors.surface, borderRadius: BorderRadius.circular(14)),
                              child: Row(
                                children: [
                                  _channelLogo(page.items[index], 56, 40),
                                  const SizedBox(width: 14),
                                  Expanded(child: _channelTexts(page.items[index], form)),
                                  const Icon(Icons.play_circle_outline, color: VodColors.accent),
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
    if (channel.logo.isEmpty) return Icon(Icons.live_tv_outlined, size: height * 0.8, color: VodColors.textSecondary);
    return Image.network(
      channel.logo,
      width: width,
      height: height,
      fit: BoxFit.contain,
      errorBuilder: (_, _, _) => Icon(Icons.live_tv_outlined, size: height * 0.8, color: VodColors.textSecondary),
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
              const Icon(Icons.play_circle_outline, color: VodColors.accent),
            ],
          ),
        ),
      ),
    );
  }
}
