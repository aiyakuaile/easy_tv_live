import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../plugin/plugin_models.dart';
import '../plugin/plugin_service.dart';
import 'episode_groups.dart';
import 'favorites.dart';
import 'playback_history.dart';
import 'vod_home_page.dart' show VodPosterCard, openVodDetail, showVodPosterMenu;
import 'vod_layout.dart';
import 'vod_player_page.dart';

/// 影视详情页：按内容模型动态呈现——封面/横版图、标题、评分、
/// 年份/地区/类型/状态、标签、简介、演职、线路切换、选集、相关推荐，
/// 有什么显示什么。
/// 竖屏：沉浸式——横版大图全幅铺到状态栏下，悬浮返回钮，
/// 标题/评分压在底部渐变上，上滑大图视差收缩、顶栏渐变实底；
/// 横屏/TV：大图打底渐变 + 左右分栏，播放按钮与选集可遥控聚焦。
class VodDetailPage extends StatefulWidget {
  final VodSourceSession session;
  final VodItem item;
  const VodDetailPage({super.key, required this.session, required this.item});

  @override
  State<VodDetailPage> createState() => _VodDetailPageState();
}

class _VodDetailPageState extends State<VodDetailPage> {
  late Future<VodDetail> _future;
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
    _portraitScroll.dispose();
    _largeScroll.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _loadDetail();
  }

  void _loadDetail() {
    _isFavorite = VodFavorites.isFavorite(widget.session.info.id, widget.item.id);
    _future = widget.session.detail(widget.item.id);
    // 详情回来后套用续播记录：定位到上次的线路与集。
    _future
        .then((detail) {
          _cachedDetail = detail;
          _loadError = null;
          _isFavorite =
              VodFavorites.isFavorite(widget.session.info.id, detail.id) || VodFavorites.isFavorite(widget.session.info.id, widget.item.id);
          if (mounted) _applyHistory(detail);
        })
        .catchError((Object e) {
          // 已有详情时失败只提示不白屏；首次失败由错误状态整页呈现。
          if (mounted && _cachedDetail != null) setState(() => _loadError = e);
        });
  }

  /// 收藏/取消收藏，真实持久化（首页「我的收藏」即时刷新）。
  Future<void> _toggleFavorite(VodDetail detail) async {
    // 取消收藏时把条目 id 下的旧记录一并清掉，避免 id 不一致留残留；
    // 只在条目 id 下有记录时直接移除，不再走 toggle（会误加一条）。
    if (_isFavorite && detail.id != widget.item.id) {
      final underDetailId = VodFavorites.isFavorite(widget.session.info.id, detail.id);
      await VodFavorites.remove(widget.session.info.id, widget.item.id);
      if (!underDetailId) {
        if (!mounted) return;
        setState(() => _isFavorite = false);
        showVodToast(context, '已取消收藏');
        return;
      }
    }
    final cover = detail.cover.isNotEmpty ? detail.cover : widget.item.cover;
    final now = await VodFavorites.toggle(
      FavoriteEntry(
        sourceId: widget.session.info.id,
        sourceName: widget.session.name,
        mediaId: detail.id,
        title: detail.title.isEmpty ? widget.item.title : detail.title,
        cover: cover.isNotEmpty ? cover : detail.backdrop,
      ),
    );
    if (!mounted) return;
    setState(() => _isFavorite = now);
    showVodToast(context, now ? '已收藏' : '已取消收藏');
  }

  /// 读取续播记录并定位当前集。集 id 对不上时按 id 在各线路里找，
  /// 找不到（源已换集单）则忽略记录，从第一集开始。
  void _applyHistory(VodDetail detail) {
    final entry =
        PlaybackHistory.forMedia(widget.session.info.id, detail.id) ?? PlaybackHistory.forMedia(widget.session.info.id, widget.item.id);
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
    if (entry.episodeId.isNotEmpty) return entry.episodeId == episode.id;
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
    final cover = detail.cover.isNotEmpty ? detail.cover : widget.item.cover;
    try {
      await Navigator.of(context).push(
        VodPageRoute(
          builder: (_) => VodPlayerPage(
            title: detail.title.isEmpty ? widget.item.title : detail.title,
            episodes: playlist.episodes,
            initialIndex: episodeIndex,
            startPosition: resume,
            historyContext: PlaybackHistoryContext(
              sourceId: widget.session.info.id,
              sourceName: widget.session.name,
              mediaId: detail.id,
              playlistId: playlist.id,
              title: detail.title.isEmpty ? widget.item.title : detail.title,
              cover: cover.isNotEmpty ? cover : detail.backdrop,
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
            resolve: (index, serverId) => widget.session.resolvePlayback(
              mediaId: detail.id,
              episodeId: playlist.episodes[index].id,
              playlistId: playlist.id,
              serverId: serverId,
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
        if (snapshot.connectionState == ConnectionState.waiting && _cachedDetail == null) {
          // 详情专属骨架（backdrop/标题/播放钮/简介/选集结构），不用列表骨架。
          return _withPortraitBack(form, _VodDetailSkeleton(item: widget.item, form: form));
        }
        if (snapshot.hasError && _cachedDetail == null) {
          return _withPortraitBack(form, VodErrorState(title: '详情加载失败', error: snapshot.error, onRetry: () => setState(_loadDetail)));
        }
        final detail = snapshot.data ?? _cachedDetail!;
        if (detail.playlists.isEmpty || detail.playlists.every((e) => e.episodes.isEmpty)) {
          return _withPortraitBack(form, const VodEmptyState(icon: Icons.movie_outlined, message: '暂无可播放的集数'));
        }
        return VodFadeSlideIn(child: form.isPortrait ? _buildPortrait(detail) : _buildLarge(detail, form));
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
        body: form.isPortrait ? body : SafeArea(top: false, bottom: false, left: false, right: false, child: body),
      ),
    );
  }

  /// 竖屏无标题栏：加载/失败/空状态也要有悬浮返回钮。
  Widget _withPortraitBack(VodForm form, Widget child) {
    if (!form.isPortrait) return child;
    return Stack(
      children: [
        Positioned.fill(child: child),
        Positioned(left: 16, top: MediaQuery.paddingOf(context).top + 8, child: _floatingBackButton(0)),
      ],
    );
  }

  // ---------- 竖屏 ----------

  Widget _buildPortrait(VodDetail detail) {
    final cover = detail.cover.isNotEmpty ? detail.cover : widget.item.cover;
    final backdrop = detail.backdrop.isNotEmpty ? detail.backdrop : cover;
    final width = MediaQuery.sizeOf(context).width;
    final topPadding = MediaQuery.paddingOf(context).top;
    // 大图约占竖屏上半部；没有横版图时封面放大裁切打底。
    final headerHeight = (width * 0.98).clamp(300.0, 440.0);
    final collapseRange = (headerHeight - kToolbarHeight - topPadding).clamp(1.0, double.infinity);
    final collapse = _scrollOffset.isFinite ? (_scrollOffset / collapseRange).clamp(0.0, 1.0) : 0.0;
    final title = detail.title.isEmpty ? widget.item.title : detail.title;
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
                      child: VodCoverImage(url: backdrop, cacheWidth: 1080, fallbackText: title),
                    ),
                  ),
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
                  Row(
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
                                style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      VodPressable(
                        pressedScale: 0.94,
                        child: OutlinedButton.icon(
                          onPressed: () => _toggleFavorite(detail),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: _isFavorite ? VodColors.accent : Colors.white,
                            side: BorderSide(color: _isFavorite ? VodColors.accent : VodColors.divider),
                            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                          ),
                          icon: Icon(_isFavorite ? Icons.favorite : Icons.favorite_border, size: 22),
                          label: Text(_isFavorite ? '已收藏' : '收藏', style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                        ),
                      ),
                    ],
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
      if (detail.durationSec > 0) '${(detail.durationSec / 60).round()} 分钟',
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          detail.title.isEmpty ? widget.item.title : detail.title,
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
                  '${detail.score.toStringAsFixed(1)}分',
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
    final cover = detail.cover.isNotEmpty ? detail.cover : widget.item.cover;
    final backdrop = detail.backdrop.isNotEmpty ? detail.backdrop : cover;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (backdrop.isNotEmpty) ...[
          VodFadeSlideIn(
            child: VodCoverImage(url: backdrop, cacheWidth: 1600, fallbackText: detail.title),
          ),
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
          // 大图全幅打底，内容避开刘海/挖孔（左右）与手势条（底部）。
          padding: EdgeInsets.fromLTRB(
            form.pagePadding + MediaQuery.viewPaddingOf(context).left,
            (form.isTv ? 36 : 20) + MediaQuery.viewPaddingOf(context).top,
            form.pagePadding + MediaQuery.viewPaddingOf(context).right,
            24 + MediaQuery.viewPaddingOf(context).bottom,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  VodChip(title: '返回', icon: Icons.arrow_back, onTap: () => Navigator.of(context).maybePop()),
                  const SizedBox(height: 20),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(14),
                    child: VodCoverImage(
                      url: cover,
                      width: form.isTv ? 220 : 160,
                      height: form.isTv ? 312 : 227,
                      cacheWidth: 480,
                      fallbackText: detail.title,
                    ),
                  ),
                ],
              ),
              SizedBox(width: form.isTv ? 44 : 28),
              Expanded(
                child: ListView(
                  controller: _largeScroll,
                  physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
                  padding: const EdgeInsets.only(bottom: 16),
                  children: [
                    _titleAndMeta(detail, form),
                    if (_loadError != null) ...[
                      const SizedBox(height: 14),
                      VodInlineError(error: _loadError!, onRetry: () => setState(_loadDetail)),
                    ],
                    const SizedBox(height: 20),
                    Row(
                      children: [
                        VodChip(
                          title: _playButtonLabel(detail),
                          icon: Icons.play_arrow,
                          selected: true,
                          autofocus: true,
                          onTap: () => _play(detail, _currentEpisodeIndex),
                        ),
                        const SizedBox(width: 12),
                        VodChip(
                          title: _isFavorite ? '已收藏' : '收藏',
                          icon: _isFavorite ? Icons.favorite : Icons.favorite_border,
                          selected: _isFavorite,
                          onTap: () => _toggleFavorite(detail),
                        ),
                      ],
                    ),
                    ..._detailSections(detail, form),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// 打开相关推荐的嵌套详情，返回时恢复本页滚动位置
  /// （横竖屏各自的滚动控制器都记下，回来校正到原处不跳顶）。
  Future<void> _openRelated(VodItem item) async {
    final form = vodFormOf(context);
    final controller = form.isPortrait ? _portraitScroll : _largeScroll;
    final saved = controller.hasClients ? controller.offset : null;
    await openVodDetail(context, widget.session, item);
    if (!mounted || saved == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && controller.hasClients && (controller.offset - saved).abs() > 1) {
        controller.jumpTo(saved.clamp(0.0, controller.position.maxScrollExtent));
      }
    });
  }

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

  String _playButtonLabel(VodDetail detail) {
    final playlist = detail.playlists[_playlistIndex.clamp(0, detail.playlists.length - 1)];
    final episode = playlist.episodes[_currentEpisodeIndex.clamp(0, playlist.episodes.length - 1)];
    final name = _episodeDisplayName(episode.label);
    if (_historyMatchesCurrent(detail)) {
      final entry = _history!;
      if (entry.isResumable) {
        final at = _formatClock(entry.positionSec);
        return playlist.episodes.length <= 1 ? '继续播放 · $at' : '继续播放 $name · $at';
      }
      // 上一集已看完、记录指向本集开头。
      if (entry.positionSec < 5 && _currentEpisodeIndex > 0) return '继续播放 $name';
    }
    if (playlist.episodes.length <= 1) return '立即播放';
    return _currentEpisodeIndex == 0 ? '播放 $name' : '继续播放 $name';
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
      if (detail.durationSec > 0) '${(detail.durationSec / 60).round()} 分钟',
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          detail.title.isEmpty ? widget.item.title : detail.title,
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
        VodSectionHeader(title: '简介'),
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
            child: Text(_descriptionExpanded ? '收起' : '展开全部', style: TextStyle(color: VodColors.accent)),
          ),
      ],
      if (detail.people.isNotEmpty) ...[
        const SizedBox(height: 24),
        VodSectionHeader(title: '演职人员'),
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
        VodSectionHeader(title: '播放线路'),
        const SizedBox(height: 12),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            for (var i = 0; i < detail.playlists.length; i++)
              VodChip(
                title: detail.playlists[i].label.isEmpty ? '线路 ${i + 1}' : detail.playlists[i].label,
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
            child: VodSectionHeader(title: '选集', count: playlist.episodes.length),
          ),
          if (playlist.episodes.length > 1) ...[
            VodChip(title: '定位当前集', icon: Icons.my_location_outlined, onTap: () => _locateCurrentEpisode(playlist)),
            const SizedBox(width: 10),
            VodChip(
              title: _episodeDescending ? '倒序' : '正序',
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
        VodSectionHeader(title: '相关推荐'),
        const SizedBox(height: 12),
        SizedBox(
          height: form.isTv ? 300 : 216,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
            itemCount: detail.related.length,
            separatorBuilder: (_, _) => const SizedBox(width: 12),
            itemBuilder: (context, index) {
              VodCoverPrecache.precache(context, detail.related.skip(index + 1).take(3).map((e) => e.cover), cacheWidth: 420);
              return SizedBox(
                width: form.isTv ? 164 : 118,
                child: VodFadeSlideIn(
                  index: index,
                  id: 'related-${widget.session.info.id}-${detail.related[index].id}',
                  child: VodPosterCard(
                    item: detail.related[index],
                    onTap: () => _openRelated(detail.related[index]),
                    onLongPress: () => showVodPosterMenu(context, session: widget.session, item: detail.related[index]),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    ];
  }

  /// 选集按钮右上角标：当前集白底红播放图标，锁定集深底锁图标。
  /// 角标探出按钮边角，不占文字宽度，长集名换行不受挤压；
  /// 安卓 TV 焦点框仍贴合按钮本体，角标骑在框角上不影响焦点移动。
  Widget _episodeBadge({required bool locked, required bool isTv}) {
    final size = isTv ? 20.0 : 18.0;
    return Positioned(
      top: -5,
      right: -5,
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: locked ? const Color(0xFF2A3038) : Colors.white,
          shape: BoxShape.circle,
          border: locked ? Border.all(color: VodColors.divider) : null,
          boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.35), blurRadius: 4, offset: const Offset(0, 1))],
        ),
        child: Icon(
          locked ? Icons.lock_outline : Icons.play_arrow,
          size: isTv ? 13 : 12,
          color: locked ? VodColors.textSecondary : VodColors.accent,
        ),
      ),
    );
  }

  /// 选集网格；分集带季号时按季分组显示。
  List<Widget> _episodeGroups(VodDetail detail, VodPlaylist playlist, VodForm form) {
    final columns = switch (form) {
      VodForm.phonePortrait => 5,
      VodForm.phoneLandscape => 8,
      VodForm.tv => 10,
    };
    Widget grid(List<(int, VodEpisode)> entries) {
      final fontSize = form.isTv ? 17.0 : 14.0;
      // 按本组最长集名定列数/行数/统一行高：长集名（如日期命名）
      // 换行完整显示，不再单行省略成一排「2026…」分不清；
      // 短集名保持首选列数与最小高度，居中不显得空。
      return LayoutBuilder(
        builder: (context, constraints) {
          final layout = EpisodeGrid.resolve(
            labels: [for (final (_, episode) in entries) episode.label],
            // 扣掉网格右内边距（给当前/锁定角标留出不被裁切的空间）。
            availableWidth: constraints.maxWidth - 6,
            preferredColumns: columns,
            fontSize: MediaQuery.textScalerOf(context).scale(fontSize),
            minCellHeight: form.isTv ? 60 : 42,
            verticalPadding: form.isTv ? 16 : 12,
          );
          return GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            // 角标探出按钮右上角，顶部/右侧留边距避免被网格裁切。
            padding: const EdgeInsets.only(top: 6, right: 6),
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: layout.columns,
              crossAxisSpacing: 10,
              mainAxisSpacing: 10,
              mainAxisExtent: layout.cellHeight,
            ),
            itemCount: entries.length,
            itemBuilder: (context, i) {
              final (index, episode) = entries[i];
              final current = index == _currentEpisodeIndex;
              return VodFocusShell(
                radius: 10,
                onTap: episode.locked ? null : () => _play(detail, index),
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Positioned.fill(
                      child: AnimatedContainer(
                        duration: VodMotion.duration(context, VodMotion.normal),
                        curve: VodMotion.curve,
                        alignment: Alignment.center,
                        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                        decoration: BoxDecoration(
                          color: current ? VodColors.brandRedBright : VodColors.surfaceHigh,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: Colors.transparent),
                        ),
                        child: Text(
                          episode.label,
                          maxLines: layout.lines,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: fontSize,
                            height: EpisodeGrid.lineHeightFactor,
                            fontWeight: current ? FontWeight.w700 : FontWeight.normal,
                            color: episode.locked
                                ? VodColors.textSecondary.withValues(alpha: 0.8)
                                : current
                                ? Colors.white
                                : VodColors.textPrimary,
                          ),
                        ),
                      ),
                    ),
                    // 播放/锁定图标做右上角标，不占文字宽度、不挤压集名。
                    if (episode.locked || current) _episodeBadge(locked: episode.locked, isTv: form.isTv),
                  ],
                ),
              );
            },
          );
        },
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
              detail.seasonLabels[season] ?? (season == 0 ? '特别篇' : '第 $season 季'),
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
            return VodChip(
              title: ranges[groupIndex].label,
              selected: groupIndex == selectedGroup,
              onTap: () => setState(() => _selectedEpisodeGroup = groupIndex),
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
/// 占位块呼吸明暗（相位错开成波浪）+ 大图区微光扫过；
/// 系统「减少动画」时静态呈现，不转圈、不闪烁。
/// 配色走品牌深色 + 主题色（brandRed/brandRedBright 跟随设置，cream 不变）。
class _VodDetailSkeleton extends StatefulWidget {
  final VodItem item;
  final VodForm form;
  const _VodDetailSkeleton({required this.item, required this.form});

  @override
  State<_VodDetailSkeleton> createState() => _VodDetailSkeletonState();
}

class _VodDetailSkeletonState extends State<_VodDetailSkeleton> with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(vsync: this, duration: const Duration(milliseconds: 1500));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (VodMotion.reduced(context)) {
      _controller.stop();
    } else if (!_controller.isAnimating) {
      _controller.repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  bool get _reduced => VodMotion.reduced(context);
  VodForm get _form => widget.form;

  /// 呼吸占位块：透明度随相位错开起伏；[warm] 为带主题色暖意的块，
  /// [accent] 为播放钮/当前集这类主题色块。
  Widget _block({
    double? width,
    double? height,
    double radius = 6,
    double phase = 0,
    bool warm = false,
    bool accent = false,
    Widget? child,
  }) {
    final base = accent
        ? VodColors.brandRed
        : warm
        ? Color.alphaBlend(VodColors.brandRed.withValues(alpha: 0.18), VodColors.surface)
        : VodColors.surfaceHigh;
    final block = Container(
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
    if (_reduced) return Opacity(opacity: 0.75, child: block);
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        // 三角波呼吸，相位错开让相邻块依次明暗，不整片同闪。
        final t = (_controller.value + phase) % 1.0;
        final wave = t < 0.5 ? t * 2 : (1 - t) * 2;
        return Opacity(opacity: 0.5 + wave * 0.45, child: child);
      },
      child: block,
    );
  }

  /// 大图区微光：一道奶白斜光缓慢扫过 backdrop/海报。
  Widget _shimmer() {
    if (_reduced) return const SizedBox.shrink();
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final s = _controller.value * 1.7 - 0.35;
        final a = s.clamp(0.0, 1.0);
        final b = (s + 0.18).clamp(a, 1.0);
        final c = (s + 0.36).clamp(b, 1.0);
        return DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Colors.transparent, VodColors.cream.withValues(alpha: 0.07), Colors.transparent],
              stops: [a, b, c],
            ),
          ),
        );
      },
    );
  }

  /// backdrop 大图：条目已知图打底 + 底部渐变融入背景；
  /// 无图时品牌暖色渐变 + 猫头鹰水印居中。
  Widget _backdrop({required String url, int cacheWidth = 1080}) {
    return Stack(
      fit: StackFit.expand,
      children: [
        if (url.isNotEmpty)
          VodCoverImage(url: url, cacheWidth: cacheWidth, fallbackText: widget.item.title)
        else ...[
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  Color.alphaBlend(VodColors.brandRed.withValues(alpha: 0.28), VodColors.background),
                  Color.alphaBlend(VodColors.brandRed.withValues(alpha: 0.12), VodColors.background),
                  VodColors.background,
                ],
              ),
            ),
          ),
          Center(child: VodOwlMark(size: _form.isTv ? 96 : 72, opacity: 0.2)),
        ],
        Positioned.fill(child: _shimmer()),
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
  Widget _sectionHeader(double phase) {
    return Row(
      children: [
        Container(
          width: 4,
          height: _form.isTv ? 24 : 18,
          decoration: BoxDecoration(color: VodColors.brandRedBright, borderRadius: BorderRadius.circular(2)),
        ),
        const SizedBox(width: 10),
        _block(width: _form.isTv ? 92 : 72, height: _form.isTv ? 20 : 16, radius: 4, phase: phase),
      ],
    );
  }

  /// 标题（条目已知则直接显示真实标题，加载完不跳变）+ 元信息/标签行。
  List<Widget> _titleMeta({required double titleSize}) {
    final title = widget.item.title.trim();
    return [
      if (title.isNotEmpty)
        Text(
          title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: titleSize, fontWeight: FontWeight.w800, height: 1.2, color: VodColors.cream),
        )
      else
        FractionallySizedBox(
          alignment: Alignment.centerLeft,
          widthFactor: 0.62,
          child: _block(height: titleSize, radius: 6),
        ),
      const SizedBox(height: 12),
      Row(
        children: [
          // 评分胶囊（主题色描边）+ 年份/地区/类型条
          _block(
            width: 62,
            height: 22,
            radius: 6,
            phase: 0.1,
            warm: true,
            child: Icon(Icons.star, size: 13, color: VodColors.brandRedBright.withValues(alpha: 0.8)),
          ),
          const SizedBox(width: 10),
          _block(width: 44, height: 14, radius: 4, phase: 0.15),
          const SizedBox(width: 10),
          _block(width: 56, height: 14, radius: 4, phase: 0.2),
          const SizedBox(width: 10),
          _block(width: 72, height: 14, radius: 4, phase: 0.25),
        ],
      ),
      const SizedBox(height: 12),
      Row(
        children: [
          for (var i = 0; i < 3; i++) ...[
            if (i > 0) const SizedBox(width: 8),
            _block(width: 54.0 + i * 14, height: 20, radius: 10, phase: 0.2 + i * 0.07, warm: true),
          ],
        ],
      ),
    ];
  }

  /// 简介行骨架：三行长短不一的文字条。
  List<Widget> _description() {
    return [
      _sectionHeader(0.3),
      const SizedBox(height: 12),
      for (final (i, factor) in const [(0, 1.0), (1, 0.94), (2, 0.58)]) ...[
        if (i > 0) const SizedBox(height: 8),
        FractionallySizedBox(
          alignment: Alignment.centerLeft,
          widthFactor: factor,
          child: _block(height: _form.isTv ? 16 : 14, radius: 4, phase: 0.35 + i * 0.07),
        ),
      ],
    ];
  }

  /// 选集网格骨架：列数/格高与真实选集一致（短集名最小高度），
  /// 第一格红色提示当前集位置，其余深色块带居中集名条。
  List<Widget> _episodes() {
    final columns = switch (_form) {
      VodForm.phonePortrait => 5,
      VodForm.phoneLandscape => 8,
      VodForm.tv => 10,
    };
    return [
      _sectionHeader(0.5),
      const SizedBox(height: 12),
      GridView.builder(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: columns,
          crossAxisSpacing: 10,
          mainAxisSpacing: 10,
          mainAxisExtent: _form.isTv ? 60 : 42,
        ),
        itemCount: columns * 2,
        itemBuilder: (context, index) => _block(
          radius: 10,
          phase: 0.55 + (index % columns) * 0.05,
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
    ];
  }

  Widget _buildPortrait() {
    final width = MediaQuery.sizeOf(context).width;
    // 与真实竖屏详情同一大图高度，加载完布局不跳。
    final headerHeight = (width * 0.98).clamp(300.0, 440.0);
    final backdrop = widget.item.backdrop.isNotEmpty ? widget.item.backdrop : widget.item.cover;
    return ListView(
      physics: const NeverScrollableScrollPhysics(),
      padding: EdgeInsets.only(bottom: 32 + MediaQuery.viewPaddingOf(context).bottom),
      children: [
        SizedBox(
          height: headerHeight,
          child: _backdrop(url: backdrop),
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
                      height: 52,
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
                    height: 52,
                    radius: 12,
                    phase: 0.12,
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

  Widget _buildLarge() {
    final backdrop = widget.item.backdrop.isNotEmpty ? widget.item.backdrop : widget.item.cover;
    return Stack(
      fit: StackFit.expand,
      children: [
        // backdrop 全幅打底 + 左深右浅渐变，与真实横屏/TV 详情一致。
        _backdrop(url: backdrop, cacheWidth: 1600),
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
          padding: EdgeInsets.fromLTRB(
            _form.pagePadding + MediaQuery.viewPaddingOf(context).left,
            (_form.isTv ? 36 : 20) + MediaQuery.viewPaddingOf(context).top,
            _form.pagePadding + MediaQuery.viewPaddingOf(context).right,
            24 + MediaQuery.viewPaddingOf(context).bottom,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _block(
                    width: 84,
                    height: _form.isTv ? 44 : 38,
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
                          if (widget.item.cover.isNotEmpty)
                            VodCoverImage(url: widget.item.cover, cacheWidth: 480, fallbackText: widget.item.title)
                          else
                            _block(radius: 14, warm: true, child: const VodOwlMark(size: 64, opacity: 0.22)),
                          Positioned.fill(child: _shimmer()),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
              SizedBox(width: _form.isTv ? 44 : 28),
              Expanded(
                child: ListView(
                  physics: const NeverScrollableScrollPhysics(),
                  padding: const EdgeInsets.only(bottom: 16),
                  children: [
                    ..._titleMeta(titleSize: _form.isTv ? 38 : 28),
                    const SizedBox(height: 20),
                    Row(
                      children: [
                        _block(
                          width: _form.isTv ? 196 : 168,
                          height: _form.isTv ? 52 : 44,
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
                          height: _form.isTv ? 52 : 44,
                          radius: 26,
                          phase: 0.12,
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
    return Semantics(label: '详情加载中', child: _form.isPortrait ? _buildPortrait() : _buildLarge());
  }
}
