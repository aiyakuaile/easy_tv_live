import 'dart:ui' show ImageFilter;

import 'package:dpad/dpad.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../generated/l10n.dart';
import '../plugin/plugin_models.dart';
import '../plugin/plugin_service.dart';
import '../util/env_util.dart';
import '../util/focus_scroll_util.dart';
import 'episode_groups.dart';
import 'favorites.dart';
import 'playback_history.dart';
import 'vod_home_page.dart' show VodPosterCard, showVodPosterMenu;
import 'vod_layout.dart';
import 'vod_player_page.dart';
import '../widget/app_focusable.dart';

/// 影视详情页：按内容模型动态呈现——封面/横版图、标题、评分、
/// 年份/地区/类型/状态、标签、简介、演职、线路切换、选集、相关推荐，
/// 有什么显示什么。
/// 竖屏：沉浸式——横版大图全幅铺到状态栏下，悬浮返回钮，
/// 标题/评分压在底部渐变上，上滑大图视差收缩、顶栏渐变实底；
/// 横屏/TV：大图打底渐变 + 左右分栏，播放按钮与选集可遥控聚焦。
/// 背景淡淡磨砂玻璃：轻模糊 + 一层极淡白罩，压在大图上、
/// 渐变罩之下，只柔化背景不抢内容。RepaintBoundary 隔离，
/// 内容滚动/焦点变化不带动背景重绘。
class _FrostedVeil extends StatelessWidget {
  const _FrostedVeil();

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: ClipRect(
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 6, sigmaY: 6),
          child: const ColoredBox(color: Color(0x0DFFFFFF)),
        ),
      ),
    );
  }
}

class VodDetailPage extends StatefulWidget {
  final VodSourceSession session;
  final VodItem item;
  const VodDetailPage({super.key, required this.session, required this.item});

  @override
  State<VodDetailPage> createState() => _VodDetailPageState();
}

class _VodDetailPageState extends State<VodDetailPage> {
  /// 当前展示的作品：点相关推荐时在当前详情页内切换到新片，
  /// 不再 push 新详情页——栈中始终只有一个详情页，返回直接
  /// 回进入详情前的页面，不逐层回上一部片。
  late VodItem _item;
  late Future<VodDetail> _future;

  /// 加载代次：页内切换/重试后，旧请求的迟到结果直接丢弃，
  /// 不覆盖新片的详情/收藏/续播状态。
  int _loadGeneration = 0;

  /// 页内切换后新详情播放钮抢焦（TV 落到默认位置）；
  /// 首次进入仍靠 autofocus。
  bool _grabPlayFocus = false;
  int _playlistIndex = 0;

  /// 当前集（最近播放/选中），选集网格里高亮。
  int _currentEpisodeIndex = 0;

  /// 本作品的续播记录（源 + 作品），详情加载后与播放返回后刷新。
  PlaybackHistoryEntry? _history;

  /// 用户已手动选过线路/集后，不再用续播记录覆盖选择。
  bool _userSelected = false;
  bool _playerOpening = false;
  bool _descriptionExpanded = false;
  final ScrollController _portraitScroll = ScrollController();
  final ScrollController _largeScroll = ScrollController();
  double _scrollOffset = 0;

  /// 是否已收藏（详情页收藏按钮状态，切换即时持久化）。
  bool _isFavorite = false;

  /// 已加载的详情缓存：重试/刷新失败时保留内容不白屏。
  VodDetail? _cachedDetail;
  Object? _loadError;

  /// 选集展示：倒序开关 + 当前选中的 50 集分组
  /// （null = 跟随当前集所在组，定位当前集时也回到 null）。
  bool _episodeDescending = false;
  int? _selectedEpisodeGroup;
  final GlobalKey _episodeSectionKey = GlobalKey();

  @override
  void dispose() {
    // 释放保活引用：首页会话可能已因旋转/切源释放自己那份，
    // 详情页这份释放后运行时才真正销毁。
    widget.session.release();
    _portraitScroll.dispose();
    _largeScroll.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    // 保活源会话：旋转时首页分页容器卸载会释放它的会话，
    // 详情/播放页还在用同一会话，不能被腰斩。
    widget.session.retain();
    _item = widget.item;
    _loadDetail();
  }

  void _loadDetail() {
    final generation = ++_loadGeneration;
    final item = _item;
    _isFavorite = VodFavorites.isFavorite(widget.session.info.id, item.id);
    _future = widget.session.detail(item.id);
    // 详情回来后套用续播记录：定位到上次的线路与集。
    _future
        .then((detail) {
          // 页内已切换到别的片/又重试：旧结果丢弃，不串片。
          if (!mounted || generation != _loadGeneration) return;
          _cachedDetail = detail;
          _loadError = null;
          _isFavorite =
              VodFavorites.isFavorite(widget.session.info.id, detail.id) || VodFavorites.isFavorite(widget.session.info.id, item.id);
          _applyHistory(detail);
        })
        .catchError((Object e) {
          if (!mounted || generation != _loadGeneration) return;
          // 已有详情时失败只提示不白屏；首次失败由错误状态整页呈现。
          if (_cachedDetail != null) setState(() => _loadError = e);
        });
  }

  /// 相关推荐（点击/长按「查看详细」）：在当前详情页内切换到新片，
  /// 不 push——栈中只有一个详情页，返回直接回进入详情前的页面。
  /// 同源会话不变，retain/release 仍是 initState/dispose 一对，
  /// 切换不增减引用、不泄漏。
  void _switchToRelated(VodItem item) {
    if (item.id == _item.id) return;
    setState(() {
      _item = item;
      _playlistIndex = 0;
      _currentEpisodeIndex = 0;
      _history = null;
      _userSelected = false;
      _descriptionExpanded = false;
      _cachedDetail = null;
      _loadError = null;
      _episodeDescending = false;
      _selectedEpisodeGroup = null;
      _scrollOffset = 0;
      _grabPlayFocus = true;
      _loadDetail();
    });
    // 回到顶部：内容已换成新片骨架、旧滚动位置作废；
    // 骨架期滚动视图未挂载时新内容本身从顶部开始，
    // 挂载中的则显式跳回 0（横竖屏两个控制器都校正）。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      for (final controller in [_portraitScroll, _largeScroll]) {
        if (controller.hasClients && controller.offset != 0) controller.jumpTo(0);
      }
    });
  }

  /// 收藏/取消收藏，真实持久化（首页「我的收藏」即时刷新）。
  Future<void> _toggleFavorite(VodDetail detail) async {
    final itemId = _item.id;
    // 取消收藏时把条目 id 下的旧记录一并清掉，避免 id 不一致留残留；
    // 只在条目 id 下有记录时直接移除，不再走 toggle（会误加一条）。
    if (_isFavorite && detail.id != _item.id) {
      final underDetailId = VodFavorites.isFavorite(widget.session.info.id, detail.id);
      await VodFavorites.remove(widget.session.info.id, _item.id);
      if (!underDetailId) {
        if (!mounted || _item.id != itemId) return;
        setState(() => _isFavorite = false);
        showVodToast(context, S.current.vodFavoriteRemoved);
        return;
      }
    }
    final coverRef = detail.cover.isNotEmpty
        ? VodImageRef(url: detail.cover, headers: detail.coverHeaders, transform: detail.coverTransform)
        : _item.coverRef;
    final effectiveCover = coverRef.url.isNotEmpty
        ? coverRef
        : VodImageRef(url: detail.backdrop, headers: detail.backdropHeaders, transform: detail.backdropTransform);
    final now = await VodFavorites.toggle(
      FavoriteEntry(
        sourceId: widget.session.info.id,
        sourceName: widget.session.name,
        mediaId: detail.id,
        title: detail.title.isEmpty ? _item.title : detail.title,
        cover: effectiveCover.url,
        coverHeaders: effectiveCover.headers,
        coverTransform: effectiveCover.transform,
      ),
    );
    // 期间已页内切换到别的片：收藏已落盘，但不覆盖新片的按钮状态。
    if (!mounted || _item.id != itemId) return;
    setState(() => _isFavorite = now);
    showVodToast(
      context,
      now ? S.current.vodFavorited : S.current.vodFavoriteRemoved,
      kind: now ? AppToastKind.success : AppToastKind.info,
    );
  }

  /// 读取续播记录并定位当前集。集 id 对不上时按 id 在各线路里找，
  /// 找不到（源已换集单）则忽略记录，从第一集开始。
  void _applyHistory(VodDetail detail) {
    final entry = PlaybackHistory.forMedia(widget.session.info.id, detail.id) ?? PlaybackHistory.forMedia(widget.session.info.id, _item.id);
    if (!mounted) return;
    setState(() => _history = entry);
    // 已看完的作品从第一集重新开始，不定位到最后一集。
    if (entry == null || entry.finished || _userSelected) return;
    for (var p = 0; p < detail.playlists.length; p++) {
      final episodes = detail.playlists[p].episodes;
      var index = -1;
      if (entry.episodeId.isNotEmpty) index = episodes.indexWhere((e) => e.id == entry.episodeId);
      if (index < 0 && detail.playlists[p].id == entry.playlistId && entry.episodeIndex < episodes.length) {
        index = entry.episodeIndex;
      }
      if (index >= 0) {
        setState(() {
          _playlistIndex = p;
          _currentEpisodeIndex = index;
          _selectedEpisodeGroup = null;
        });
        return;
      }
    }
  }

  /// 续播记录是否正指向当前线路的当前集（决定按钮文案与起始秒数）。
  bool _historyMatchesCurrent(VodDetail detail) {
    final entry = _history;
    if (entry == null || entry.finished) return false;
    final playlist = detail.playlists[_playlistIndex.clamp(0, detail.playlists.length - 1)];
    if (_currentEpisodeIndex < 0 || _currentEpisodeIndex >= playlist.episodes.length) return false;
    final episode = playlist.episodes[_currentEpisodeIndex];
    if (entry.episodeId.isNotEmpty && entry.episodeId == episode.id) return true;
    // 集 id 对不上（源换了 id）时与 _applyHistory 一致按线路+集序兜底，
    // 但 id 能在本线路找到其他集时不兜底，避免续到错集。
    if (entry.episodeId.isNotEmpty && playlist.episodes.any((e) => e.id == entry.episodeId)) return false;
    return entry.playlistId == playlist.id && entry.episodeIndex == _currentEpisodeIndex;
  }

  Future<void> _play(VodDetail detail, int episodeIndex) async {
    // 防连点/遥控重复触发叠出多个播放页同时出声。
    if (_playerOpening) return;
    final playlist = detail.playlists[_playlistIndex.clamp(0, detail.playlists.length - 1)];
    if (episodeIndex < 0 || episodeIndex >= playlist.episodes.length) return;
    if (playlist.episodes[episodeIndex].locked) return;
    _playerOpening = true;
    setState(() => _currentEpisodeIndex = episodeIndex);
    // 点的正是上次那一集才断点续播到秒，点其他集从头播。
    final resume = _historyMatchesCurrent(detail) && _history!.isResumable ? Duration(seconds: _history!.positionSec) : null;
    final coverRef = detail.cover.isNotEmpty
        ? VodImageRef(url: detail.cover, headers: detail.coverHeaders, transform: detail.coverTransform)
        : _item.coverRef;
    final effectiveCover = coverRef.url.isNotEmpty
        ? coverRef
        : VodImageRef(url: detail.backdrop, headers: detail.backdropHeaders, transform: detail.backdropTransform);
    try {
      await Navigator.of(context).push(
        VodPageRoute(
          builder: (_) => VodPlayerPage(
            session: widget.session,
            title: detail.title.isEmpty ? _item.title : detail.title,
            episodes: playlist.episodes,
            initialIndex: episodeIndex,
            startPosition: resume,
            historyContext: PlaybackHistoryContext(
              sourceId: widget.session.info.id,
              sourceName: widget.session.name,
              mediaId: detail.id,
              playlistId: playlist.id,
              title: detail.title.isEmpty ? _item.title : detail.title,
              cover: effectiveCover.url,
              coverHeaders: effectiveCover.headers,
              coverTransform: effectiveCover.transform,
            ),
            // 自动下一集/手动切集后同步当前集高亮
            onEpisodeChanged: (index) {
              if (mounted) {
                setState(() {
                  _currentEpisodeIndex = index;
                  _selectedEpisodeGroup = null;
                });
              }
            },
            resolve: (index, serverId, {refresh = false}) => widget.session.resolvePlayback(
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
      _playerOpening = false;
      // 播放返回后刷新续播记录，按钮文案与当前集跟上最新进度。
      if (mounted) _applyHistory(detail);
    }
  }

  @override
  Widget build(BuildContext context) {
    final form = vodFormOf(context);
    final body = FutureBuilder<VodDetail>(
      future: _future,
      builder: (context, snapshot) {
        // 已有详情时（重试中/重试失败）保留内容，不闪骨架不白屏。
        // 骨架→内容只做交叉淡入、不做位移入场：整页上浮动画会让
        // 加载完成瞬间整屏抖一下（位移量按屏高比例，竖屏尤其明显）。
        final Widget child;
        if (snapshot.connectionState == ConnectionState.waiting && _cachedDetail == null) {
          // 详情专属骨架（backdrop/标题/播放钮/简介/选集结构），不用列表骨架。
          child = KeyedSubtree(
            key: const ValueKey('detail-skeleton'),
            child: _withPortraitBack(form, _VodDetailSkeleton(item: _item, form: form)),
          );
        } else if (snapshot.hasError && _cachedDetail == null) {
          child = KeyedSubtree(
            key: const ValueKey('detail-error'),
            child: _withPortraitBack(
              form,
              VodErrorState(title: S.current.vodDetailLoadFailed, error: snapshot.error, onRetry: () => setState(_loadDetail)),
            ),
          );
        } else {
          final detail = snapshot.data ?? _cachedDetail!;
          if (detail.playlists.isEmpty || detail.playlists.every((e) => e.episodes.isEmpty)) {
            child = KeyedSubtree(
              key: const ValueKey('detail-empty'),
              child: _withPortraitBack(form, VodEmptyState(icon: Icons.movie_outlined, message: S.current.vodNoPlayableEpisodes)),
            );
          } else {
            child = KeyedSubtree(
              key: const ValueKey('detail-content'),
              child: form.isPortrait ? _buildPortrait(detail) : _buildLarge(detail, form),
            );
          }
        }
        return AnimatedSwitcher(
          duration: VodMotion.duration(context, VodMotion.normal),
          switchInCurve: VodMotion.curve,
          switchOutCurve: Curves.easeInCubic,
          // 两层都铺满全屏叠放交叉淡入，布局尺寸不变、不跳位。
          layoutBuilder: (currentChild, previousChildren) => Stack(fit: StackFit.expand, children: [...previousChildren, ?currentChild]),
          child: child,
        );
      },
    );
    return AnnotatedRegion<SystemUiOverlayStyle>(
      // 沉浸式：透明状态栏 + 浅色图标，只作用于本页，离开自动恢复。
      value: const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.light,
        statusBarBrightness: Brightness.dark,
      ),
      child: Scaffold(
        backgroundColor: VodColors.background,
        // 横屏纯沉浸式铺满全屏（含刘海区），不套 SafeArea；竖屏 body 自带状态栏留白。
        body: body,
      ),
    );
  }

  /// 竖屏无标题栏：加载/失败/空状态也要有悬浮返回钮。
  Widget _withPortraitBack(VodForm form, Widget child) {
    if (!form.isPortrait) return child;
    return Stack(
      children: [
        Positioned.fill(child: child),
        Positioned(left: 16, top: MediaQuery.paddingOf(context).top + 4, width: 48, height: 48, child: _floatingBackButton(0)),
      ],
    );
  }

  // ---------- 竖屏 ----------

  Widget _buildPortrait(VodDetail detail) {
    final coverRef = detail.cover.isNotEmpty
        ? VodImageRef(url: detail.cover, headers: detail.coverHeaders, transform: detail.coverTransform)
        : _item.coverRef;
    final backdropRef = detail.backdrop.isNotEmpty
        ? VodImageRef(url: detail.backdrop, headers: detail.backdropHeaders, transform: detail.backdropTransform)
        : coverRef;
    final backdrop = backdropRef.url;
    final width = MediaQuery.sizeOf(context).width;
    final topPadding = MediaQuery.paddingOf(context).top;
    // 大图展开高度约 320；没有横版图时封面放大裁切打底。
    final headerHeight = (width * 0.82).clamp(300.0, 340.0);
    final collapseRange = (headerHeight - kToolbarHeight - topPadding).clamp(1.0, double.infinity);
    final collapse = _scrollOffset.isFinite ? (_scrollOffset / collapseRange).clamp(0.0, 1.0) : 0.0;
    final title = detail.title.isEmpty ? _item.title : detail.title;
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (notification.depth == 0 && notification.metrics.pixels.isFinite && (notification.metrics.pixels - _scrollOffset).abs() > 1) {
          setState(() => _scrollOffset = notification.metrics.pixels);
        }
        return false;
      },
      child: CustomScrollView(
        controller: _portraitScroll,
        physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
        slivers: [
          SliverAppBar(
            expandedHeight: headerHeight,
            pinned: true,
            stretch: true,
            elevation: 0,
            scrolledUnderElevation: 0,
            surfaceTintColor: Colors.transparent,
            // 上滑后顶栏渐变为深色实底，标题渐显。
            backgroundColor: Color.lerp(Colors.transparent, VodColors.background, collapse),
            leadingWidth: 64,
            leading: Padding(padding: const EdgeInsets.only(left: 16), child: _floatingBackButton(collapse)),
            title: Opacity(
              opacity: collapse,
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
              ),
            ),
            flexibleSpace: FlexibleSpaceBar(
              stretchModes: const [StretchMode.zoomBackground],
              background: Stack(
                fit: StackFit.expand,
                children: [
                  ClipRect(
                    child: Transform.translate(
                      // 视差：大图慢速跟随滚动；下拉由 stretch 放大。
                      offset: Offset(0, _scrollOffset.clamp(0, collapseRange) * 0.28),
                      child: VodCoverImage(
                        url: backdrop,
                        headers: backdropRef.headers,
                        transform: backdropRef.transform,
                        cacheWidth: 1080,
                        fallbackText: title,
                      ),
                    ),
                  ),
                  const Positioned.fill(child: _FrostedVeil()),
                  const DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Color(0x66000000), Colors.transparent, VodColors.background],
                        stops: [0, 0.38, 1],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(16, 4, 16, 32 + MediaQuery.viewPaddingOf(context).bottom),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _immersiveTitleMeta(detail),
                  if (_loadError != null) ...[
                    const SizedBox(height: 14),
                    VodInlineError(error: _loadError!, onRetry: () => setState(_loadDetail)),
                  ],
                  const SizedBox(height: 18),
                  IntrinsicHeight(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(
                          child: VodPressable(
                            pressedScale: 0.97,
                            child: FilledButton.icon(
                              onPressed: () => _play(detail, _currentEpisodeIndex),
                              style: FilledButton.styleFrom(
                                backgroundColor: VodColors.brandRedBright,
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(vertical: 15),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                              ),
                              icon: const Icon(Icons.play_arrow, size: 24),
                              label: AnimatedSwitcher(
                                duration: VodMotion.duration(context, VodMotion.fast),
                                child: Text(
                                  _playButtonLabel(detail),
                                  key: ValueKey(_playButtonLabel(detail)),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 17,
                                    fontWeight: FontWeight.w700,
                                    height: 1,
                                    leadingDistribution: TextLeadingDistribution.even,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        _favoriteCircleButton(detail, iconSize: 24),
                      ],
                    ),
                  ),
                  ..._detailSections(detail, VodForm.phonePortrait),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 悬浮半透明圆形返回钮；顶栏变实底后圆底渐隐。
  Widget _floatingBackButton(double collapse) {
    return Center(
      child: VodPressable(
        child: Material(
          color: Colors.black.withValues(alpha: 0.38 * (1 - collapse)),
          shape: const CircleBorder(),
          clipBehavior: Clip.antiAlias,
          child: IconButton(
            icon: const Icon(Icons.arrow_back, color: Colors.white),
            onPressed: () => Navigator.of(context).maybePop(),
          ),
        ),
      ),
    );
  }

  /// 沉浸式标题区：大号标题 + 一行评分·年份·类型·状态，无卡片无边框。
  Widget _immersiveTitleMeta(VodDetail detail) {
    final item = detail.asItem;
    final meta = <String>[
      if (detail.year > 0) '${detail.year}',
      if (detail.region.isNotEmpty) detail.region,
      if (item.typeLabel.isNotEmpty) item.typeLabel,
      if (item.statusLabel.isNotEmpty) item.statusLabel,
      if (detail.durationSec > 0) S.current.vodDurationMinutes((detail.durationSec / 60).round()),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          detail.title.isEmpty ? _item.title : detail.title,
          style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w800, height: 1.2),
        ),
        if (detail.score > 0 || meta.isNotEmpty) ...[
          const SizedBox(height: 10),
          Wrap(
            spacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (detail.score > 0)
                Text(
                  S.current.vodScore(detail.score.toStringAsFixed(1)),
                  style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: VodColors.score),
                ),
              for (var i = 0; i < meta.length; i++) ...[
                if (detail.score > 0 || i > 0) const Text('·', style: TextStyle(color: VodColors.textSecondary)),
                Text(meta[i], style: const TextStyle(fontSize: 14, color: VodColors.textSecondary)),
              ],
            ],
          ),
        ],
        if (detail.tags.isNotEmpty) ...[
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [for (final tag in detail.tags.take(8)) Text('#$tag', style: TextStyle(fontSize: 13, color: VodColors.accent))],
          ),
        ],
      ],
    );
  }

  // ---------- 横屏 / TV ----------

  Widget _buildLarge(VodDetail detail, VodForm form) {
    final coverRef = detail.cover.isNotEmpty
        ? VodImageRef(url: detail.cover, headers: detail.coverHeaders, transform: detail.coverTransform)
        : _item.coverRef;
    final cover = coverRef.url;
    final backdropRef = detail.backdrop.isNotEmpty
        ? VodImageRef(url: detail.backdrop, headers: detail.backdropHeaders, transform: detail.backdropTransform)
        : coverRef;
    final backdrop = backdropRef.url;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (backdrop.isNotEmpty) ...[
          VodCoverImage(
            url: backdrop,
            headers: backdropRef.headers,
            transform: backdropRef.transform,
            cacheWidth: 1600,
            fallbackText: detail.title,
          ),
          const Positioned.fill(child: _FrostedVeil()),
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.centerLeft,
                end: Alignment.centerRight,
                colors: [Color(0xF20B0D10), Color(0x990B0D10)],
              ),
            ),
          ),
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Colors.transparent, VodColors.background],
                stops: [0.55, 1],
              ),
            ),
          ),
        ],
        Padding(
          // 大图全幅打底。手机横屏纯沉浸式不考虑安全区，内容按页面边距
          // 直接铺到刘海/挖孔区；TV 保留自身安全边距。
          padding: EdgeInsets.fromLTRB(
            form.pagePadding + (form.isTv ? MediaQuery.viewPaddingOf(context).left : 0),
            (form.isTv ? 36 : 20) + (form.isTv ? MediaQuery.viewPaddingOf(context).top : 0),
            form.pagePadding + (form.isTv ? MediaQuery.viewPaddingOf(context).right : 0),
            24 + (form.isTv ? MediaQuery.viewPaddingOf(context).bottom : 0),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  VodChip(title: S.current.vodBack, icon: Icons.arrow_back, onTap: () => Navigator.of(context).maybePop()),
                  const SizedBox(height: 20),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(14),
                    child: VodCoverImage(
                      url: cover,
                      headers: coverRef.headers,
                      transform: coverRef.transform,
                      width: form.isTv ? 220 : 160,
                      height: form.isTv ? 312 : 227,
                      cacheWidth: 480,
                      fallbackText: detail.title,
                    ),
                  ),
                ],
              ),
              // 栏间距扣掉内容区左侧内边距，视觉间距不变。
              SizedBox(width: form.isTv ? 32 : 16),
              Expanded(
                // 右侧内容自成焦点区域：上移时区域内优先。简介/演职
                // 这类无焦点区块隔开上下按钮，滚到选集/推荐后播放钮
                // 等上部按钮已被列表缓存回收、不存在焦点节点，此时
                // 全局空间导航只剩左侧固定返回钮一个上方候选，焦点
                // 跳过去、列表却不往上滚，屏幕外按钮永远够不到。
                // 区域内无候选时 dpad 会先把列表往上滚一截再重试，
                // 上部按钮重建后落焦；滚到顶才离开区域去返回钮。
                // 从返回钮进来按几何最近落点，不恢复旧位置。
                child: DpadRegion(
                  debugLabel: 'vod-detail-content',
                  enter: DpadEnterBehavior.nearest,
                  child: ListView(
                    controller: _largeScroll,
                    physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
                    // 左右/上内边距容纳播放钮等焦点放大 1.07 与光晕，
                    // 否则滚动视口会把贴边按钮左边裁掉一点。
                    padding: const EdgeInsets.fromLTRB(12, 12, 12, 16),
                    children: [
                      _titleAndMeta(detail, form),
                      if (_loadError != null) ...[
                        const SizedBox(height: 14),
                        VodInlineError(error: _loadError!, onRetry: () => setState(_loadDetail)),
                      ],
                      const SizedBox(height: 20),
                      _largePlayRow(detail, form),
                      ..._detailSections(detail, form),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// 大屏（横屏/桌面/TV）播放钮行：宽度随文案自适应，
  /// 最小 280 与竖屏一致，最大 420 且不超过右栏可用宽
  /// （扣间距 12 + 收藏圆 54）；文案再长省略号截断不溢出。
  /// 收藏圆贴播放钮右侧跟随其实际宽度。竖屏不走这里。
  Widget _largePlayRow(VodDetail detail, VodForm form) {
    final label = _playButtonLabel(detail);
    return LayoutBuilder(
      builder: (context, constraints) {
        final available = (constraints.maxWidth - 12 - 54).clamp(0.0, double.infinity);
        final maxWidth = available < 420 ? available : 420.0;
        final minWidth = available < 280 ? available : 280.0;
        // 按实际渲染参数量文案固有宽：字号 17、非 TV 选中态 w600 /
        // TV 深色 normal、图标 24 + 间距 6、横向内边距 TV 22 / 非 TV 16。
        final painter = TextPainter(
          text: TextSpan(
            text: label,
            style: TextStyle(fontSize: 17, fontWeight: EnvUtil.isTV() ? FontWeight.normal : FontWeight.w600),
          ),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          maxLines: 1,
        )..layout();
        // +32 余量：量字与实际渲染字体回退有差，不加余量长文案
        // 算出来刚过 280、视觉上还是最小宽，撑宽不明显。
        final intrinsic = painter.width + 24 + 6 + (form.isTv ? 44 : 32) + 32;
        painter.dispose();
        final width = intrinsic.clamp(minWidth, maxWidth);
        return IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                width: width,
                child: VodChip(
                  title: label,
                  icon: Icons.play_arrow,
                  // 形状/高度与竖屏一致：圆角 12、图标 24、
                  // 字号 17、纵向内边距 15，高 54；收藏圆同高 54。
                  vPadding: 15,
                  fontSize: 17,
                  iconSize: 24,
                  borderRadius: 12,
                  centerContent: true,
                  flexibleLabel: true,
                  // 非 TV（横屏/桌面）播放钮主题色高亮；
                  // TV 保持深色，纯主题色只给选中态。
                  // 焦点框由 AppFocusable 按实际宽度贴合（圆角 12）。
                  selected: !EnvUtil.isTV(),
                  autofocus: true,
                  // 页内切换相关推荐后内容重挂载，TV 焦点落播放钮。
                  grabFocus: _grabPlayFocus,
                  onTap: () => _play(detail, _currentEpisodeIndex),
                ),
              ),
              const SizedBox(width: 12),
              _favoriteCircleButton(detail, iconSize: 24),
            ],
          ),
        );
      },
    );
  }

  /// 收藏钮：圆形纯 icon、无文字，直径与播放钮同高（Row 拉伸 +
  /// 正方形比例保证等高）。已收藏主题色实心白心，未收藏深色底
  /// 空心；TV 焦点框走圆形（focusRadius 999）。
  Widget _favoriteCircleButton(VodDetail detail, {required double iconSize}) {
    Widget circle(bool focused, bool pressed) {
      final bg = _isFavorite
          ? VodColors.brandRedBright
          : focused
          ? VodColors.surfaceHigh
          : VodColors.surface;
      return AnimatedScale(
        scale: pressed ? 0.94 : 1.0,
        duration: VodMotion.duration(context, const Duration(milliseconds: 130)),
        curve: VodMotion.curve,
        child: AnimatedContainer(
          duration: VodMotion.duration(context, VodMotion.normal),
          curve: VodMotion.curve,
          decoration: BoxDecoration(
            color: bg,
            shape: BoxShape.circle,
            border: _isFavorite ? null : Border.all(color: VodColors.divider),
          ),
          alignment: Alignment.center,
          child: AnimatedSwitcher(
            duration: VodMotion.duration(context, VodMotion.fast),
            transitionBuilder: (child, animation) => ScaleTransition(
              scale: animation,
              child: FadeTransition(opacity: animation, child: child),
            ),
            child: Icon(
              _isFavorite ? Icons.favorite : Icons.favorite_border,
              key: ValueKey(_isFavorite),
              size: iconSize,
              color: _isFavorite || focused ? Colors.white : VodColors.textSecondary,
            ),
          ),
        ),
      );
    }

    return AspectRatio(
      aspectRatio: 1,
      child: AppFocusable(
        focusRadius: 999,
        semanticLabel: _isFavorite ? S.current.vodFavorited : S.current.vodFavorite,
        onSelect: () => _toggleFavorite(detail),
        builder: (context, state, child) =>
            GestureDetector(onTap: () => _toggleFavorite(detail), child: circle(state.focused, state.pressed)),
        child: GestureDetector(onTap: () => _toggleFavorite(detail), child: circle(false, false)),
      ),
    );
  }

  // 相关推荐切换见 _switchToRelated：当前页内换片，不 push。

  /// 定位当前集：切回当前集所在分组，并把选集区滚进可视范围。
  void _locateCurrentEpisode(VodPlaylist playlist) {
    setState(() => _selectedEpisodeGroup = null);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = _episodeSectionKey.currentContext;
      if (target != null) {
        Scrollable.ensureVisible(target, duration: VodMotion.duration(context, VodMotion.normal), curve: VodMotion.curve, alignment: 0.08);
      }
    });
  }

  /// 播放按钮文案用原始集名，不自己拼「第 X 集」：
  /// 集名可能是日期/期号/标题（如「2026年12月18日」），拼集号会误导。
  /// 太长时中间省略保留头尾，日期尾巴等可辨识部分不丢。
  String _episodeDisplayName(String label) {
    final name = label.trim();
    if (name.length <= 16) return name;
    return '${name.substring(0, 9)}…${name.substring(name.length - 6)}';
  }

  /// 集名本身就是「立即播放 / 播放 / Play Now」这类通用词时，
  /// 再拼「播放 / 继续播放」会重复（icon + 播放 立即播放），按无集名处理。
  bool _isGenericPlayLabel(String name) {
    final normalized = name.trim().toLowerCase();
    return normalized.isEmpty || normalized == '立即播放' || normalized == '播放' || normalized == 'play' || normalized == 'play now';
  }

  String _playButtonLabel(VodDetail detail) {
    final playlist = detail.playlists[_playlistIndex.clamp(0, detail.playlists.length - 1)];
    final episode = playlist.episodes[_currentEpisodeIndex.clamp(0, playlist.episodes.length - 1)];
    final rawName = _episodeDisplayName(episode.label);
    final generic = _isGenericPlayLabel(rawName);
    // 通用词/空集名在多集时按「第 N 集」显示，续播文案不丢集号。
    final name = generic && playlist.episodes.length > 1 ? S.current.vodEpisodeNumber('${_currentEpisodeIndex + 1}') : rawName;
    if (_historyMatchesCurrent(detail)) {
      final entry = _history!;
      if (entry.isResumable) {
        final at = _formatClock(entry.positionSec);
        return playlist.episodes.length <= 1 ? S.current.vodContinuePlayingAt(at) : S.current.vodContinuePlayingEpisodeAt(name, at);
      }
      // 上一集已看完、记录指向本集开头。
      if (entry.positionSec < 5 && _currentEpisodeIndex > 0) {
        return S.current.vodContinuePlayingEpisode(name);
      }
    }
    // 首次播放只显示「立即播放」，不再拼「播放 + 集名」。
    if (playlist.episodes.length <= 1 || _currentEpisodeIndex == 0) return S.current.vodPlayNow;
    return S.current.vodContinuePlayingEpisode(name);
  }

  String _formatClock(int seconds) {
    final hours = seconds ~/ 3600;
    final minutes = (seconds % 3600) ~/ 60;
    final rest = (seconds % 60).toString().padLeft(2, '0');
    return hours > 0 ? '$hours:${minutes.toString().padLeft(2, '0')}:$rest' : '$minutes:$rest';
  }

  Widget _titleAndMeta(VodDetail detail, VodForm form) {
    final item = detail.asItem;
    final meta = <String>[
      if (detail.year > 0) '${detail.year}',
      if (detail.region.isNotEmpty) detail.region,
      if (item.typeLabel.isNotEmpty) item.typeLabel,
      if (item.statusLabel.isNotEmpty) item.statusLabel,
      if (detail.durationSec > 0) S.current.vodDurationMinutes((detail.durationSec / 60).round()),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          detail.title.isEmpty ? _item.title : detail.title,
          style: TextStyle(fontSize: form.isTv ? 38 : (form.isPortrait ? 22 : 28), fontWeight: FontWeight.w800, height: 1.2),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (detail.score > 0)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(color: VodColors.score.withValues(alpha: 0.16), borderRadius: BorderRadius.circular(6)),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.star, size: 15, color: VodColors.score),
                    const SizedBox(width: 3),
                    Text(
                      detail.score.toStringAsFixed(1),
                      style: const TextStyle(color: VodColors.score, fontWeight: FontWeight.w700),
                    ),
                  ],
                ),
              ),
            for (final text in meta)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(color: VodColors.surfaceHigh, borderRadius: BorderRadius.circular(6)),
                child: Text(
                  text,
                  style: TextStyle(fontSize: form.isTv ? 15 : 13, color: VodColors.textSecondary),
                ),
              ),
          ],
        ),
        if (detail.tags.isNotEmpty) ...[
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              for (final tag in detail.tags.take(8))
                Text(
                  '#$tag',
                  style: TextStyle(fontSize: form.isTv ? 15 : 13, color: VodColors.accent),
                ),
            ],
          ),
        ],
      ],
    );
  }

  /// 简介 / 演职 / 线路 / 选集 / 相关推荐，横竖屏共用内容、各自排版参数。
  List<Widget> _detailSections(VodDetail detail, VodForm form) {
    final playlist = detail.playlists[_playlistIndex.clamp(0, detail.playlists.length - 1)];
    return [
      if (detail.description.isNotEmpty) ...[
        const SizedBox(height: 24),
        VodSectionHeader(title: S.current.vodSynopsis),
        const SizedBox(height: 10),
        AnimatedSize(
          duration: VodMotion.duration(context, VodMotion.normal),
          curve: VodMotion.curve,
          alignment: Alignment.topCenter,
          child: Text(
            detail.description,
            maxLines: form.isPortrait && !_descriptionExpanded ? 4 : null,
            overflow: form.isPortrait && !_descriptionExpanded ? TextOverflow.ellipsis : null,
            style: TextStyle(fontSize: form.isTv ? 17 : 15, color: VodColors.textSecondary, height: 1.65),
          ),
        ),
        if (form.isPortrait && detail.description.length > 90)
          TextButton(
            onPressed: () => setState(() => _descriptionExpanded = !_descriptionExpanded),
            child: Text(_descriptionExpanded ? S.current.vodCollapse : S.current.vodExpandAll, style: TextStyle(color: VodColors.accent)),
          ),
      ],
      if (detail.people.isNotEmpty) ...[
        const SizedBox(height: 24),
        VodSectionHeader(title: S.current.vodCastAndCrew),
        const SizedBox(height: 12),
        SizedBox(
          height: form.isTv ? 104 : 88,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
            itemCount: detail.people.length,
            separatorBuilder: (_, _) => const SizedBox(width: 16),
            itemBuilder: (context, index) {
              final person = detail.people[index];
              return SizedBox(
                width: 72,
                child: Column(
                  children: [
                    ClipOval(
                      child: VodCoverImage(
                        url: person.avatar,
                        headers: person.avatarHeaders,
                        transform: person.avatarTransform,
                        width: form.isTv ? 60 : 48,
                        height: form.isTv ? 60 : 48,
                        cacheWidth: 120,
                        fallbackText: person.name,
                        fallbackIcon: Icons.person_outline,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(person.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13)),
                    if (person.role.isNotEmpty)
                      Text(
                        person.role,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12, color: VodColors.textSecondary),
                      ),
                  ],
                ),
              );
            },
          ),
        ),
      ],
      if (detail.playlists.length > 1) ...[
        const SizedBox(height: 24),
        VodSectionHeader(title: S.current.vodPlaybackLine),
        const SizedBox(height: 12),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            for (var i = 0; i < detail.playlists.length; i++)
              VodChip(
                title: detail.playlists[i].label.isEmpty ? S.current.lineIndex(i + 1) : detail.playlists[i].label,
                selected: i == _playlistIndex,
                onTap: () => setState(() {
                  _userSelected = true;
                  _playlistIndex = i;
                  _currentEpisodeIndex = 0;
                  _selectedEpisodeGroup = null;
                }),
              ),
          ],
        ),
      ],
      const SizedBox(height: 24),
      Row(
        key: _episodeSectionKey,
        children: [
          Expanded(
            child: VodSectionHeader(title: S.current.vodEpisodes, count: playlist.episodes.length),
          ),
          if (playlist.episodes.length > 1) ...[
            VodChip(
              title: S.current.vodLocateCurrentEpisode,
              icon: Icons.my_location_outlined,
              onTap: () => _locateCurrentEpisode(playlist),
            ),
            const SizedBox(width: 10),
            VodChip(
              title: _episodeDescending ? S.current.vodDescending : S.current.vodAscending,
              icon: Icons.swap_vert,
              selected: _episodeDescending,
              onTap: () => setState(() => _episodeDescending = !_episodeDescending),
            ),
          ],
        ],
      ),
      const SizedBox(height: 12),
      ..._episodeGroups(detail, playlist, form),
      if (detail.related.isNotEmpty) ...[
        const SizedBox(height: 28),
        VodSectionHeader(title: S.current.vodRelatedRecommendations),
        const SizedBox(height: 12),
        SizedBox(
          height: form.isTv ? 300 : 216,
          child: ListView.separated(
            // 聚焦放大 1.06 后卡片上下溢出行高，不裁切，
            // 否则卡顶/底被视口切平、与焦点框之间露黑边缝隙。
            clipBehavior: Clip.none,
            scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
            itemCount: detail.related.length,
            separatorBuilder: (_, _) => const SizedBox(width: 12),
            itemBuilder: (context, index) {
              VodCoverPrecache.precache(context, detail.related.skip(index + 1).take(3).map((e) => e.coverRef), cacheWidth: 420);
              return SizedBox(
                width: form.isTv ? 164 : 118,
                child: VodFadeSlideIn(
                  index: index,
                  id: 'related-${widget.session.info.id}-${detail.related[index].id}',
                  child: VodPosterCard(
                    item: detail.related[index],
                    onTap: () => _switchToRelated(detail.related[index]),
                    onLongPress: () => showVodPosterMenu(
                      context,
                      session: widget.session,
                      item: detail.related[index],
                      // 长按「查看详细」同样页内切换，不叠详情页。
                      onOpenDetail: () => _switchToRelated(detail.related[index]),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    ];
  }

  /// 选集流式布局：按钮宽度按集名动态生成，长名更宽完整显示、
  /// 短名紧凑；分集带季号时按季分组显示。
  List<Widget> _episodeGroups(VodDetail detail, VodPlaylist playlist, VodForm form) {
    Widget grid(List<(int, VodEpisode)> entries) {
      return VodEpisodeFlow(
        fontSize: form.isTv ? 17 : 14,
        minHeight: form.isTv ? 60 : 42,
        minWidth: switch (form) {
          VodForm.phonePortrait => 56,
          VodForm.phoneLandscape => 64,
          VodForm.tv => 76,
        },
        currentColor: VodColors.brandRedBright,
        choices: [
          for (final (index, episode) in entries)
            VodEpisodeChoice(
              // 源可能把每集都命名为「立即播放」等通用词（或空集名），
              // 选集里一律显示「第 N 集」，真集名保留原样。
              label: _isGenericPlayLabel(episode.label) ? S.current.vodEpisodeNumber('${index + 1}') : episode.label.trim(),
              current: index == _currentEpisodeIndex,
              locked: episode.locked,
              onTap: () => _play(detail, index),
            ),
        ],
      );
    }

    final count = playlist.episodes.length;
    List<(int, VodEpisode)> entriesOf(List<int> indices) => [for (final i in indices) (i, playlist.episodes[i])];
    final hasSeason = playlist.episodes.any((e) => e.season != null);
    if (hasSeason) {
      // 带季号按季分组（季内正序/倒序切换），不叠加 50 集分组。
      final seasons = <int, List<(int, VodEpisode)>>{};
      for (var i = 0; i < count; i++) {
        seasons.putIfAbsent(playlist.episodes[i].season ?? 0, () => []).add((i, playlist.episodes[i]));
      }
      final keys = seasons.keys.toList()..sort();
      final orderedKeys = _episodeDescending ? keys.reversed.toList() : keys;
      return [
        for (final season in orderedKeys) ...[
          Padding(
            padding: const EdgeInsets.only(top: 14, bottom: 10),
            child: Text(
              detail.seasonLabels[season] ?? (season == 0 ? S.current.vodSpecials : S.current.vodSeason(season)),
              style: TextStyle(fontSize: form.isTv ? 18 : 15, fontWeight: FontWeight.w600, color: VodColors.textSecondary),
            ),
          ),
          grid(_episodeDescending ? seasons[season]!.reversed.toList() : seasons[season]!),
        ],
      ];
    }
    if (!EpisodeGroups.needsGrouping(count)) {
      return [grid(entriesOf(EpisodeGroups.orderedIndices(count, descending: _episodeDescending)))];
    }
    // 集数多：每 50 集一组横滑选择，只渲染选中组（低端盒子不卡），
    // 默认选中当前集所在组；倒序时组序与组内集序同时反转。
    final ranges = EpisodeGroups.ranges(count);
    final currentGroup = EpisodeGroups.groupIndexFor(_currentEpisodeIndex, count);
    final selectedGroup = (_selectedEpisodeGroup ?? currentGroup).clamp(0, ranges.length - 1);
    final groupOrder = EpisodeGroups.displayGroupOrder(ranges.length, descending: _episodeDescending);
    return [
      SizedBox(
        height: form.isTv ? 56 : 46,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
          itemCount: groupOrder.length,
          separatorBuilder: (_, _) => const SizedBox(width: 10),
          itemBuilder: (context, i) {
            final groupIndex = groupOrder[i];
            // Builder 取胶囊自身 context：点选后横向居中
            // （桌面/竖屏），TV 焦点移动走 centerOnFocus
            // 横向居中、纵向页面只最小露出不跳页。
            return Builder(
              builder: (chipContext) => VodChip(
                title: ranges[groupIndex].label,
                selected: groupIndex == selectedGroup,
                centerOnFocus: true,
                onTap: () {
                  setState(() => _selectedEpisodeGroup = groupIndex);
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (chipContext.mounted) FocusScrollUtil.centerHorizontalInRow(chipContext);
                  });
                },
              ),
            );
          },
        ),
      ),
      const SizedBox(height: 12),
      grid(entriesOf(EpisodeGroups.indicesInGroup(ranges[selectedGroup], descending: _episodeDescending))),
    ];
  }
}

/// 详情页专属加载骨架：按详情真实结构占位，与影视列表骨架明显区分。
/// 竖屏沉浸式——backdrop 大图区（用条目已知的横版图/封面打底，
/// 没有图时品牌暖色渐变 + 猫头鹰水印）、标题/元信息行、播放按钮、
/// 简介行、选集网格；横屏/安卓 TV——左海报右信息，backdrop 全幅打底。
/// 占位块静态 + 统一微光斜扫（AppShimmer，与列表骨架同节奏）；
/// 系统「减少动画」时完全静态。
/// 配色走品牌深色 + 主题色（brandRed/brandRedBright 跟随设置，cream 不变）。
class _VodDetailSkeleton extends StatelessWidget {
  final VodItem item;
  final VodForm form;
  const _VodDetailSkeleton({required this.item, required this.form});

  VodForm get _form => form;

  /// 静态占位块（微光由外层 AppShimmer 统一扫过）；
  /// [warm] 为带主题色暖意的块，[accent] 为播放钮/当前集这类主题色块。
  Widget _block({double? width, double? height, double radius = 6, bool warm = false, bool accent = false, Widget? child}) {
    final base = accent
        ? VodColors.brandRed
        : warm
        ? Color.alphaBlend(VodColors.brandRed.withValues(alpha: 0.18), VodColors.surface)
        : VodColors.surfaceHigh;
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: base,
        borderRadius: BorderRadius.circular(radius),
        border: accent ? Border.all(color: VodColors.brandRedBright.withValues(alpha: 0.45)) : null,
      ),
      alignment: Alignment.center,
      child: child,
    );
  }

  /// backdrop 大图：条目已知图打底 + 底部渐变融入背景；
  /// 无图时用复古电视横版占位图打底。
  Widget _backdrop({required VodImageRef ref, int cacheWidth = 1080}) {
    return Stack(
      fit: StackFit.expand,
      children: [
        if (ref.url.isNotEmpty)
          VodCoverImage(url: ref.url, headers: ref.headers, transform: ref.transform, cacheWidth: cacheWidth, fallbackText: item.title)
        else
          const VodPlaceholderImage(asset: VodPlaceholders.videoLoading, cacheWidth: 800),
        const Positioned.fill(child: _FrostedVeil()),
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0x66000000), Colors.transparent, VodColors.background],
              stops: [0, 0.4, 1],
            ),
          ),
        ),
      ],
    );
  }

  /// 分区标题骨架：主题色竖条 + 标题条（与真实 VodSectionHeader 同形）。
  Widget _sectionHeader() {
    return Row(
      children: [
        Container(
          width: 4,
          height: _form.isTv ? 24 : 18,
          decoration: BoxDecoration(color: VodColors.brandRedBright, borderRadius: BorderRadius.circular(2)),
        ),
        const SizedBox(width: 10),
        _block(width: _form.isTv ? 92 : 72, height: _form.isTv ? 20 : 16, radius: 4),
      ],
    );
  }

  /// 标题（条目已知则直接显示真实标题，加载完不跳变）+ 元信息/标签行。
  List<Widget> _titleMeta({required double titleSize}) {
    final title = item.title.trim();
    return [
      if (title.isNotEmpty)
        Text(
          title,
          style: TextStyle(fontSize: titleSize, fontWeight: FontWeight.w800, height: 1.2, color: VodColors.cream),
        )
      else
        FractionallySizedBox(
          alignment: Alignment.centerLeft,
          widthFactor: 0.62,
          child: _block(height: titleSize, radius: 6),
        ),
      const SizedBox(height: 10),
      Row(
        children: [
          // 评分胶囊（主题色描边）+ 年份/地区/类型条，高度与真实行一致。
          _block(
            width: 62,
            height: _form.isPortrait ? 18 : (_form.isTv ? 24 : 22),
            radius: 6,
            warm: true,
            child: Icon(Icons.star, size: 13, color: VodColors.brandRedBright.withValues(alpha: 0.8)),
          ),
          const SizedBox(width: 10),
          _block(width: 44, height: 14, radius: 4),
          const SizedBox(width: 10),
          _block(width: 56, height: 14, radius: 4),
          const SizedBox(width: 10),
          _block(width: 72, height: 14, radius: 4),
        ],
      ),
      const SizedBox(height: 10),
      Row(
        children: [
          for (var i = 0; i < 3; i++) ...[
            if (i > 0) const SizedBox(width: 8),
            _block(width: 54.0 + i * 14, height: _form.isTv ? 18 : 16, radius: 10, warm: true),
          ],
        ],
      ),
    ];
  }

  /// 简介行骨架：三行长短不一的文字条。
  List<Widget> _description() {
    return [
      _sectionHeader(),
      const SizedBox(height: 12),
      for (final (i, factor) in const [(0, 1.0), (1, 0.94), (2, 0.58)]) ...[
        if (i > 0) const SizedBox(height: 8),
        FractionallySizedBox(
          alignment: Alignment.centerLeft,
          widthFactor: factor,
          child: _block(height: _form.isTv ? 16 : 14, radius: 4),
        ),
      ],
    ];
  }

  /// 选集骨架：与真实选集一样流式不等宽按钮，
  /// 第一格红色提示当前集位置，其余深色块带居中集名条。
  List<Widget> _episodes() {
    final widths = _form.isTv
        ? const [76.0, 92.0, 76.0, 120.0, 76.0, 92.0, 76.0, 76.0]
        : const [56.0, 68.0, 56.0, 96.0, 56.0, 68.0, 56.0, 56.0];
    return [
      _sectionHeader(),
      const SizedBox(height: 12),
      Wrap(
        spacing: 10,
        runSpacing: 10,
        children: [
          for (var index = 0; index < widths.length; index++)
            SizedBox(
              width: widths[index],
              height: _form.isTv ? 60 : 42,
              child: _block(
                radius: 10,
                accent: index == 0,
                warm: index != 0,
                child: FractionallySizedBox(
                  widthFactor: 0.42,
                  child: Container(
                    height: 10,
                    decoration: BoxDecoration(
                      color: (index == 0 ? VodColors.cream : VodColors.textSecondary).withValues(alpha: 0.35),
                      borderRadius: BorderRadius.circular(5),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    ];
  }

  Widget _buildPortrait(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    // 与真实竖屏详情同一大图高度，加载完布局不跳。SliverAppBar 的
    // 总高度 = expandedHeight + 状态栏高，骨架少了状态栏那截的话，
    // 加载完成时标题以下整块会下移一个状态栏高度（肉眼一抖）。
    final headerHeight = (width * 0.82).clamp(300.0, 340.0) + MediaQuery.paddingOf(context).top;
    final backdropRef = item.backdrop.isNotEmpty ? item.backdropRef : item.coverRef;
    return ListView(
      physics: const NeverScrollableScrollPhysics(),
      padding: EdgeInsets.only(bottom: 32 + MediaQuery.viewPaddingOf(context).bottom),
      children: [
        SizedBox(
          height: headerHeight,
          child: _backdrop(ref: backdropRef),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ..._titleMeta(titleSize: 30),
              const SizedBox(height: 18),
              Row(
                children: [
                  Expanded(
                    child: _block(
                      height: 54,
                      radius: 12,
                      accent: true,
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(Icons.play_arrow, size: 24, color: VodColors.cream.withValues(alpha: 0.9)),
                          const SizedBox(width: 8),
                          Container(
                            width: 76,
                            height: 14,
                            decoration: BoxDecoration(
                              color: VodColors.cream.withValues(alpha: 0.45),
                              borderRadius: BorderRadius.circular(7),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  _block(
                    width: 96,
                    height: 54,
                    radius: 12,
                    child: Icon(Icons.favorite_border, size: 22, color: VodColors.textSecondary.withValues(alpha: 0.7)),
                  ),
                ],
              ),
              const SizedBox(height: 24),
              ..._description(),
              const SizedBox(height: 24),
              ..._episodes(),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildLarge(BuildContext context) {
    final backdropRef = item.backdrop.isNotEmpty ? item.backdropRef : item.coverRef;
    return Stack(
      fit: StackFit.expand,
      children: [
        // backdrop 全幅打底 + 左深右浅渐变，与真实横屏/TV 详情一致。
        _backdrop(ref: backdropRef, cacheWidth: 1600),
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.centerLeft,
              end: Alignment.centerRight,
              colors: [Color(0xE60B0D10), Color(0x800B0D10)],
            ),
          ),
        ),
        Padding(
          // 骨架与真实横屏详情同布局：手机横屏不留安全区，TV 保留安全边距。
          padding: EdgeInsets.fromLTRB(
            _form.pagePadding + (_form.isTv ? MediaQuery.viewPaddingOf(context).left : 0),
            (_form.isTv ? 36 : 20) + (_form.isTv ? MediaQuery.viewPaddingOf(context).top : 0),
            _form.pagePadding + (_form.isTv ? MediaQuery.viewPaddingOf(context).right : 0),
            24 + (_form.isTv ? MediaQuery.viewPaddingOf(context).bottom : 0),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _block(
                    width: 84,
                    height: _form.isTv ? 44 : 40,
                    radius: 22,
                    child: Icon(Icons.arrow_back, size: 18, color: VodColors.cream.withValues(alpha: 0.75)),
                  ),
                  const SizedBox(height: 20),
                  // 左海报：条目封面打底，无图时猫头鹰水印块。
                  ClipRRect(
                    borderRadius: BorderRadius.circular(14),
                    child: SizedBox(
                      width: _form.isTv ? 220 : 160,
                      height: _form.isTv ? 312 : 227,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          if (item.cover.isNotEmpty)
                            VodCoverImage(
                              url: item.cover,
                              headers: item.coverHeaders,
                              transform: item.coverTransform,
                              cacheWidth: 480,
                              fallbackText: item.title,
                            )
                          else
                            _block(radius: 14, warm: true),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
              SizedBox(width: _form.isTv ? 32 : 16),
              Expanded(
                child: ListView(
                  physics: const NeverScrollableScrollPhysics(),
                  // 与真实右栏同一内边距，加载完内容不下移。
                  padding: const EdgeInsets.fromLTRB(12, 12, 12, 16),
                  children: [
                    ..._titleMeta(titleSize: _form.isTv ? 38 : 28),
                    const SizedBox(height: 20),
                    Row(
                      children: [
                        _block(
                          width: _form.isTv ? 196 : 168,
                          height: _form.isTv ? 44 : 40,
                          radius: 26,
                          accent: true,
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(Icons.play_arrow, size: 22, color: VodColors.cream.withValues(alpha: 0.9)),
                              const SizedBox(width: 8),
                              Container(
                                width: 72,
                                height: 14,
                                decoration: BoxDecoration(
                                  color: VodColors.cream.withValues(alpha: 0.45),
                                  borderRadius: BorderRadius.circular(7),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 12),
                        _block(
                          width: _form.isTv ? 128 : 112,
                          height: _form.isTv ? 44 : 40,
                          radius: 26,
                          child: Icon(Icons.favorite_border, size: 20, color: VodColors.textSecondary.withValues(alpha: 0.7)),
                        ),
                      ],
                    ),
                    const SizedBox(height: 24),
                    ..._description(),
                    const SizedBox(height: 24),
                    ..._episodes(),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: S.current.vodLoadingDetails,
      child: AppShimmer(child: _form.isPortrait ? _buildPortrait(context) : _buildLarge(context)),
    );
  }
}
