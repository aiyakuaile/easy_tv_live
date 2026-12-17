import 'package:material_ui/material_ui.dart';

import '../plugin/plugin_models.dart';
import '../plugin/plugin_service.dart';
import 'vod_home_page.dart' show VodPosterCard, openVodDetail;
import 'vod_layout.dart';
import 'vod_player_page.dart';

/// 影视详情页：按内容模型动态呈现——封面/横版图、标题、评分、
/// 年份/地区/类型/状态、标签、简介、演职、线路切换、选集、相关推荐，
/// 有什么显示什么。
/// 竖屏：纵向滚动 + 顶部横版图，触摸操作；
/// 横屏/TV：左右分栏，播放按钮与选集可遥控聚焦，当前集高亮。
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
  bool _playerOpening = false;
  bool _descriptionExpanded = false;
  final ScrollController _portraitScroll = ScrollController();
  double _scrollOffset = 0;

  @override
  void dispose() {
    _portraitScroll.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _future = widget.session.detail(widget.item.id);
  }

  Future<void> _play(VodDetail detail, int episodeIndex) async {
    // 防连点/遥控重复触发叠出多个播放页同时出声。
    if (_playerOpening) return;
    final playlist = detail.playlists[_playlistIndex.clamp(0, detail.playlists.length - 1)];
    if (episodeIndex < 0 || episodeIndex >= playlist.episodes.length) return;
    if (playlist.episodes[episodeIndex].locked) return;
    _playerOpening = true;
    setState(() => _currentEpisodeIndex = episodeIndex);
    try {
      await Navigator.of(context).push(
        VodPageRoute(
          builder: (_) => VodPlayerPage(
            title: detail.title.isEmpty ? widget.item.title : detail.title,
            episodes: playlist.episodes,
            initialIndex: episodeIndex,
            // 自动下一集/手动切集后同步当前集高亮
            onEpisodeChanged: (index) {
              if (mounted) setState(() => _currentEpisodeIndex = index);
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
    }
  }

  @override
  Widget build(BuildContext context) {
    final form = vodFormOf(context);
    return Scaffold(
      backgroundColor: VodColors.background,
      // 竖屏有顶部栏返回；大屏靠遥控返回键 + 页面内返回按钮。
      appBar: form.isPortrait
          ? AppBar(
              backgroundColor: VodColors.background,
              surfaceTintColor: Colors.transparent,
              title: Text(widget.item.title, maxLines: 1, overflow: TextOverflow.ellipsis),
            )
          : null,
      body: SafeArea(
        top: !form.isPortrait,
        child: FutureBuilder<VodDetail>(
          future: _future,
          builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.waiting) {
              return const VodSkeleton(sectionRows: true);
            }
            if (snapshot.hasError) {
              return VodEmptyState(
                icon: Icons.cloud_off_outlined,
                message: '详情加载失败：${snapshot.error}',
                actionLabel: '重试',
                onAction: () => setState(() => _future = widget.session.detail(widget.item.id)),
              );
            }
            final detail = snapshot.data!;
            if (detail.playlists.isEmpty || detail.playlists.every((e) => e.episodes.isEmpty)) {
              return const VodEmptyState(icon: Icons.movie_outlined, message: '暂无可播放的集数');
            }
            return VodFadeSlideIn(child: form.isPortrait ? _buildPortrait(detail) : _buildLarge(detail, form));
          },
        ),
      ),
    );
  }

  // ---------- 竖屏 ----------

  Widget _buildPortrait(VodDetail detail) {
    final cover = detail.cover.isNotEmpty ? detail.cover : widget.item.cover;
    final backdrop = detail.backdrop.isNotEmpty ? detail.backdrop : cover;
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (notification.depth == 0 && (notification.metrics.pixels - _scrollOffset).abs() > 1) {
          setState(() => _scrollOffset = notification.metrics.pixels);
        }
        return false;
      },
      child: ListView(
        controller: _portraitScroll,
        physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
        padding: const EdgeInsets.only(bottom: 32),
        children: [
          if (backdrop.isNotEmpty)
            Stack(
              children: [
                AspectRatio(
                  aspectRatio: 16 / 9,
                  child: ClipRect(
                    child: Transform.translate(
                      // 头部图视差：滚动时背景图慢速跟随，下拉时轻微放大。
                      offset: Offset(0, _scrollOffset.clamp(0, 240) * 0.32),
                      child: Transform.scale(
                        scale: 1 + (-_scrollOffset).clamp(0, 120) / 600,
                        child: Image.network(
                          backdrop,
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => Container(color: VodColors.surfaceHigh),
                        ),
                      ),
                    ),
                  ),
                ),
                const Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Colors.transparent, VodColors.background],
                        stops: [0.45, 1],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    if (cover.isNotEmpty)
                      ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: Image.network(
                          cover,
                          width: 96,
                          height: 136,
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => Container(width: 96, height: 136, color: VodColors.surfaceHigh),
                        ),
                      ),
                    const SizedBox(width: 14),
                    Expanded(child: _titleAndMeta(detail, VodForm.phonePortrait)),
                  ],
                ),
                const SizedBox(height: 18),
                SizedBox(
                  width: double.infinity,
                  child: VodPressable(
                    pressedScale: 0.97,
                    child: FilledButton.icon(
                      onPressed: () => _play(detail, _currentEpisodeIndex),
                      style: FilledButton.styleFrom(
                        backgroundColor: VodColors.accent,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
                      ),
                      icon: const Icon(Icons.play_arrow),
                      label: AnimatedSwitcher(
                        duration: VodMotion.duration(context, VodMotion.fast),
                        child: Text(_playButtonLabel(detail), key: ValueKey(_playButtonLabel(detail))),
                      ),
                    ),
                  ),
                ),
                ..._detailSections(detail, VodForm.phonePortrait),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ---------- 横屏 / TV ----------

  Widget _buildLarge(VodDetail detail, VodForm form) {
    final cover = detail.cover.isNotEmpty ? detail.cover : widget.item.cover;
    final backdrop = detail.backdrop;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (backdrop.isNotEmpty) ...[
          VodFadeSlideIn(
            child: Image.network(backdrop, fit: BoxFit.cover, errorBuilder: (_, _, _) => const SizedBox.shrink()),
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
        ],
        Padding(
          padding: EdgeInsets.fromLTRB(form.pagePadding, form.isTv ? 36 : 20, form.pagePadding, 24),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  VodChip(title: '返回', icon: Icons.arrow_back, onTap: () => Navigator.of(context).maybePop()),
                  const SizedBox(height: 20),
                  if (cover.isNotEmpty)
                    ClipRRect(
                      borderRadius: BorderRadius.circular(14),
                      child: Image.network(
                        cover,
                        width: form.isTv ? 220 : 160,
                        height: form.isTv ? 312 : 227,
                        fit: BoxFit.cover,
                        errorBuilder: (_, _, _) =>
                            Container(width: form.isTv ? 220 : 160, height: form.isTv ? 312 : 227, color: VodColors.surfaceHigh),
                      ),
                    ),
                ],
              ),
              SizedBox(width: form.isTv ? 44 : 28),
              Expanded(
                child: ListView(
                  physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
                  padding: const EdgeInsets.only(bottom: 16),
                  children: [
                    _titleAndMeta(detail, form),
                    const SizedBox(height: 20),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: VodChip(
                        title: _playButtonLabel(detail),
                        icon: Icons.play_arrow,
                        selected: true,
                        autofocus: true,
                        onTap: () => _play(detail, _currentEpisodeIndex),
                      ),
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

  String _playButtonLabel(VodDetail detail) {
    final playlist = detail.playlists[_playlistIndex.clamp(0, detail.playlists.length - 1)];
    if (playlist.episodes.length <= 1) return '立即播放';
    final episode = playlist.episodes[_currentEpisodeIndex.clamp(0, playlist.episodes.length - 1)];
    return _currentEpisodeIndex == 0 ? '播放第 ${episode.label} 集' : '继续播放第 ${episode.label} 集';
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
            child: Text(_descriptionExpanded ? '收起' : '展开全部', style: const TextStyle(color: VodColors.accent)),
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
                    CircleAvatar(
                      radius: form.isTv ? 30 : 24,
                      backgroundColor: VodColors.surfaceHigh,
                      backgroundImage: person.avatar.isEmpty ? null : NetworkImage(person.avatar),
                      child: person.avatar.isEmpty
                          ? Text(person.name.characters.firstOrNull ?? '', style: const TextStyle(color: VodColors.textSecondary))
                          : null,
                    ),
                    const SizedBox(height: 6),
                    Text(person.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13)),
                    if (person.role.isNotEmpty)
                      Text(
                        person.role,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 11, color: VodColors.textSecondary),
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
                  _playlistIndex = i;
                  _currentEpisodeIndex = 0;
                }),
              ),
          ],
        ),
      ],
      const SizedBox(height: 24),
      VodSectionHeader(title: '选集', count: playlist.episodes.length),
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
            itemBuilder: (context, index) => SizedBox(
              width: form.isTv ? 164 : 118,
              child: VodFadeSlideIn(
                index: index,
                id: 'related-${widget.session.info.id}-${detail.related[index].id}',
                child: VodPosterCard(
                  item: detail.related[index],
                  onTap: () => openVodDetail(context, widget.session, detail.related[index]),
                ),
              ),
            ),
          ),
        ),
      ],
    ];
  }

  /// 选集网格；分集带季号时按季分组显示。
  List<Widget> _episodeGroups(VodDetail detail, VodPlaylist playlist, VodForm form) {
    final columns = switch (form) {
      VodForm.phonePortrait => 5,
      VodForm.phoneLandscape => 8,
      VodForm.tv => 10,
    };
    Widget grid(List<(int, VodEpisode)> entries) {
      return GridView.builder(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: columns,
          crossAxisSpacing: 10,
          mainAxisSpacing: 10,
          childAspectRatio: 1.7,
        ),
        itemCount: entries.length,
        itemBuilder: (context, i) {
          final (index, episode) = entries[i];
          final current = index == _currentEpisodeIndex;
          return VodFocusShell(
            radius: 10,
            onTap: episode.locked ? null : () => _play(detail, index),
            child: AnimatedScale(
              scale: current ? 1.04 : 1.0,
              duration: VodMotion.duration(context, VodMotion.normal),
              curve: VodMotion.curve,
              child: AnimatedContainer(
                duration: VodMotion.duration(context, VodMotion.normal),
                curve: VodMotion.curve,
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(horizontal: 4),
                decoration: BoxDecoration(
                  color: current ? VodColors.accent : VodColors.surface,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: current ? VodColors.accent : VodColors.divider),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (episode.locked) const Icon(Icons.lock_outline, size: 14, color: VodColors.textSecondary),
                    if (current && !episode.locked) const Icon(Icons.play_arrow, size: 16, color: Colors.white),
                    Flexible(
                      child: Text(
                        episode.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: form.isTv ? 17 : 14,
                          fontWeight: current ? FontWeight.w700 : FontWeight.normal,
                          color: episode.locked
                              ? VodColors.textSecondary.withValues(alpha: 0.55)
                              : current
                              ? Colors.white
                              : VodColors.textPrimary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      );
    }

    final indexed = [for (var i = 0; i < playlist.episodes.length; i++) (i, playlist.episodes[i])];
    final hasSeason = indexed.any((e) => e.$2.season != null);
    if (!hasSeason) return [grid(indexed)];
    final seasons = <int, List<(int, VodEpisode)>>{};
    for (final entry in indexed) {
      seasons.putIfAbsent(entry.$2.season ?? 0, () => []).add(entry);
    }
    final keys = seasons.keys.toList()..sort();
    return [
      for (final season in keys) ...[
        Padding(
          padding: const EdgeInsets.only(top: 14, bottom: 10),
          child: Text(
            detail.seasonLabels[season] ?? (season == 0 ? '特别篇' : '第 $season 季'),
            style: TextStyle(fontSize: form.isTv ? 18 : 15, fontWeight: FontWeight.w600, color: VodColors.textSecondary),
          ),
        ),
        grid(seasons[season]!),
      ],
    ];
  }
}
