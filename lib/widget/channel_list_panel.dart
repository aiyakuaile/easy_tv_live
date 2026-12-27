import 'dart:async';

import 'app_focusable.dart';

import 'package:dpad/dpad.dart';
import 'package:easy_tv_live/entity/play_channel_list_model.dart';
import 'package:easy_tv_live/provider/theme_provider.dart';
import 'package:easy_tv_live/util/app_theme.dart';
import 'package:easy_tv_live/util/date_util.dart';
import 'package:easy_tv_live/util/env_util.dart';
import 'package:easy_tv_live/util/epg_util.dart';
import 'package:flutter/services.dart';
import 'package:flutter_spinkit/flutter_spinkit.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../generated/l10n.dart';
import 'live_glass.dart';

/// 分组 / 频道 / 节目单三列频道面板（TV 抽屉与手机/平板共用）。
///
/// 焦点导航全部交给 dpad：
/// - 每列一个 [DpadRegion]，分组/频道列上下循环（wrap），节目单列到头停住；
/// - 左右在列间移动，边缘 stop 防止焦点逃到视频面；
/// - 区域记忆 + entry 标记，打开时落在正在播放的频道，左右往返回到原位置；
/// - 聚焦分组即预览该组频道（不切台），确认才切台，与主流 TV 体验一致。
class ChannelListPanel extends StatefulWidget {
  final PlayChannelListModel? channelListModel;
  final Function(Channel? newChannel)? onTapChannel;

  /// TV 模式打开时自动聚焦正在播放的频道；触屏模式不抢焦点。
  final bool autofocusPlaying;

  /// 毛玻璃样式（浮动面板内的标题/胶囊行，非 TV 横屏与 TV 共用）；竖屏保持原样。
  final bool glassStyle;

  /// 节目单列是否可见（宽屏三栏展开/收起由外层抽屉据此调宽）。
  final ValueChanged<bool>? onEpgVisibilityChanged;

  /// 抽屉每次打开时由外层递增：面板据此把正在播放的分组与
  /// 频道重新定位到视线内，不让用户自己滑动找。竖屏常驻
  /// 列表不传（恒为 0），靠正在播放频道变化时定位。
  final int revealEpoch;

  const ChannelListPanel({
    super.key,
    required this.channelListModel,
    required this.onTapChannel,
    this.autofocusPlaying = false,
    this.glassStyle = false,
    this.onEpgVisibilityChanged,
    this.revealEpoch = 0,
  });

  @override
  State<ChannelListPanel> createState() => _ChannelListPanelState();
}

class _ChannelListPanelState extends State<ChannelListPanel> {
  static const _itemHeight = 50.0;
  static const _epgWidth = 340.0;

  /// 分组 / 频道 / 节目单共用同一圆角。dpad 飞移高亮会读取条目
  /// BoxDecoration 的圆角跟随变形，三者一致时高亮框与选中底
  /// 才是同一形状；条目间距放在焦点节点外（Padding 包 AppFocusable），
  /// 高亮框的范围正好贴合条目本身，不再比选中底大一圈。
  static const _itemRadius = 14.0;
  static final _itemBorderRadius = BorderRadius.circular(_itemRadius);

  /// 分组与频道共用的选中效果：主题色渐变实心底 + 白色粗体字。
  /// 选中态只绑正在播放的分组/频道，焦点移动只滑动 dpad 高亮，
  /// 选中底不跟随焦点（预览分组时选中仍留在原分组）。
  BoxDecoration _glassItemDecoration({required bool selected, required bool hovered}) {
    return BoxDecoration(
      borderRadius: _itemBorderRadius,
      gradient: selected ? LinearGradient(colors: [AppTheme.bright, AppTheme.deep]) : null,
      color: !selected && hovered ? Colors.white.withValues(alpha: 0.07) : null,
    );
  }

  late int _previewGroupIndex;
  List<EpgData>? _epgData;
  int _selEPGIndex = 0;
  Channel? _epgChannel;
  int _epgGeneration = 0;
  Timer? _epgDebounce;
  final _epgCurrentKey = GlobalKey();
  bool _epgScrolledForLoad = false;
  // 每频道一个稳定焦点节点：切组后显式把焦点落到正在播放的频道上，
  // 不能靠 moveRight 的几何落点（会落在与分组行同高的频道上）；
  // 节点也不能在条目间搬家（会丢焦点），所以按频道缓存
  final _channelFocusNodes = <Channel, FocusNode>{};

  /// 分组/频道两列各自的滚动定位：显示时把正在播放的组名与
  /// 频道名滚到视线内（居中），不靠用户自己滑动。
  final _groupScrollController = ScrollController();
  final _channelScrollController = ScrollController();

  /// 最近一次 build 的条目高（随形态变化），定位偏移按它算。
  double _lastItemHeight = _itemHeight;

  /// 上次已知的正在播放位置：外部切台（上下台/AI/数字选台/
  /// 换直播源）改变它时重新定位；用户在面板里预览其他分组
  /// 不改变它，不会被拽回。
  int _lastPlayGroupIndex = 0;
  int _lastPlayChannelIndex = 0;
  bool _revealScheduled = false;

  FocusNode _focusNodeOf(Channel channel) =>
      _channelFocusNodes.putIfAbsent(channel, () => FocusNode(debugLabel: 'channel-${channel.title}'));

  PlayChannelListModel? get _model => widget.channelListModel;
  List<PlayModel> get _groups => _model?.playList ?? const [];
  int get _playGroupIndex => _model?.playGroupIndex ?? 0;
  int get _playChannelIndex => _model?.playChannelIndex ?? 0;

  List<Channel> _channelsOf(int groupIndex) {
    if (groupIndex < 0 || groupIndex >= _groups.length) return const [];
    return _groups[groupIndex].channel ?? const [];
  }

  Channel? get _playingChannel {
    final channels = _channelsOf(_playGroupIndex);
    if (_playChannelIndex < 0 || _playChannelIndex >= channels.length) return null;
    return channels[_playChannelIndex];
  }

  @override
  void initState() {
    super.initState();
    _previewGroupIndex = _playGroupIndex;
    _lastPlayGroupIndex = _playGroupIndex;
    _lastPlayChannelIndex = _playChannelIndex;
    _scheduleEpgLoad(_playingChannel, immediate: true);
    // 首次显示就定位到正在播放的分组/频道，不停在列表头部。
    _scheduleRevealPlaying();
  }

  @override
  void didUpdateWidget(ChannelListPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    final modelChanged = !identical(oldWidget.channelListModel, widget.channelListModel);
    final playingChanged = _lastPlayGroupIndex != _playGroupIndex || _lastPlayChannelIndex != _playChannelIndex;
    _lastPlayGroupIndex = _playGroupIndex;
    _lastPlayChannelIndex = _playChannelIndex;
    if (modelChanged) {
      // 换了直播源（新模型）：预览回到正在播放的分组（新源
      // 已重置为第 1 组第 1 个频道），旧频道的焦点节点作废，
      // 节目单按新频道重拉，两列重新定位。
      _previewGroupIndex = _playGroupIndex;
      final staleNodes = _channelFocusNodes.values.toList();
      _channelFocusNodes.clear();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        for (final node in staleNodes) {
          node.dispose();
        }
      });
      _epgChannel = null;
      _scheduleEpgLoad(_playingChannel, immediate: true);
      _scheduleRevealPlaying();
    } else if (widget.revealEpoch != oldWidget.revealEpoch) {
      // 抽屉重新打开：不管上次浏览停在哪，都回到正在播放处。
      _scheduleRevealPlaying();
    } else if (playingChanged) {
      // 外部切台后正在播放位置变了：跟随定位（竖屏常驻列表
      // 也靠这条），预览分组一并跟到新频道所在组。
      _scheduleRevealPlaying(animate: true);
    }
  }

  /// 下一帧把正在播放的分组与频道滚到各自列的视线内（居中）。
  /// 预览分组不在播放组时先切回预览再定位，等频道列按新组
  /// 重建后下一帧再滚，避免拿旧组条目数算偏移。
  void _scheduleRevealPlaying({bool animate = false}) {
    if (_revealScheduled) return;
    _revealScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _revealScheduled = false;
      if (!mounted || _groups.isEmpty) return;
      if (_previewGroupIndex != _playGroupIndex) {
        setState(() => _previewGroupIndex = _playGroupIndex);
        _scheduleRevealPlaying(animate: animate);
        return;
      }
      _scrollToPlaying(animate: animate);
    });
  }

  void _scrollToPlaying({bool animate = false}) {
    void reveal(ScrollController controller, int index) {
      if (!controller.hasClients || index < 0) return;
      final position = controller.position;
      final topPadding = widget.glassStyle ? 4.0 : 0.0;
      final target = (topPadding + index * _lastItemHeight - position.viewportDimension / 2 + _lastItemHeight / 2).clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      );
      if ((position.pixels - target).abs() < 1) return;
      if (animate) {
        unawaited(controller.animateTo(target, duration: const Duration(milliseconds: 220), curve: Curves.easeOutCubic));
      } else {
        controller.jumpTo(target);
      }
    }

    reveal(_groupScrollController, _playGroupIndex);
    reveal(_channelScrollController, _playChannelIndex);
  }

  @override
  void dispose() {
    _epgDebounce?.cancel();
    _groupScrollController.dispose();
    _channelScrollController.dispose();
    for (final node in _channelFocusNodes.values) {
      node.dispose();
    }
    super.dispose();
  }

  void _scheduleEpgLoad(Channel? channel, {bool immediate = false}) {
    if (channel == null || identical(channel, _epgChannel)) return;
    _epgDebounce?.cancel();
    final generation = ++_epgGeneration;
    void load() => unawaited(_loadEpg(channel, generation));
    if (immediate) {
      load();
    } else {
      // 快速上下浏览时防抖，避免每个频道都打一次 EPG 请求
      _epgDebounce = Timer(const Duration(milliseconds: 300), load);
    }
  }

  Future<void> _loadEpg(Channel channel, int generation) async {
    final res = await EpgUtil.getEpg(channel);
    if (!mounted || generation != _epgGeneration) return;
    if (res == null || res.epgData == null || res.epgData!.isEmpty) {
      setState(() {
        _epgChannel = channel;
        _epgData = null;
        _selEPGIndex = 0;
      });
      return;
    }
    final now = DateUtil.formatDate(DateTime.now(), format: 'HH:mm');
    var selIndex = res.epgData!.lastIndexWhere((e) => (e.start ?? '').compareTo(now) < 0);
    if (selIndex < 0) selIndex = 0;
    setState(() {
      _epgChannel = channel;
      _epgData = res.epgData;
      _selEPGIndex = selIndex;
      _epgScrolledForLoad = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _epgScrolledForLoad) return;
      _epgScrolledForLoad = true;
      final ctx = _epgCurrentKey.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(ctx, alignment: 0.3, duration: const Duration(milliseconds: 220));
      }
    });
  }

  void _onGroupFocused(int index) {
    if (_previewGroupIndex != index) {
      setState(() => _previewGroupIndex = index);
    }
  }

  void _onGroupSelect(BuildContext context, int index) {
    if (index == _playGroupIndex) {
      Scaffold.of(context).closeDrawer();
      return;
    }
    final channels = _channelsOf(index);
    setState(() {
      _previewGroupIndex = index;
      _model?.playGroupIndex = index;
      _model?.playChannelIndex = 0;
    });
    if (channels.isNotEmpty) {
      widget.onTapChannel?.call(channels.first);
      _epgChannel = null;
      _scheduleEpgLoad(channels.first, immediate: true);
    }
    // 焦点移到频道列正在播放的频道（新组第一个）
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (channels.isEmpty) return;
      final node = _focusNodeOf(channels.first);
      final dpad = Dpad.maybeOf(context);
      if (dpad == null || !dpad.requestFocus(node)) {
        node.requestFocus();
      }
    });
  }

  void _onChannelFocused(Channel channel) {
    _scheduleEpgLoad(channel);
  }

  void _onChannelSelect(BuildContext context, int groupIndex, int channelIndex, Channel channel) {
    if (groupIndex == _playGroupIndex && channelIndex == _playChannelIndex) {
      Scaffold.of(context).closeDrawer();
      return;
    }
    setState(() {
      _model?.playGroupIndex = groupIndex;
      _model?.playChannelIndex = channelIndex;
    });
    widget.onTapChannel?.call(channel);
    _epgChannel = null;
    _scheduleEpgLoad(channel, immediate: true);
  }

  KeyEventResult _onKeyEvent(BuildContext context, FocusNode node, KeyEvent event) {
    // TV 返回只走 TvBackScope（系统 popRoute → PopScope → 内层关闭）：
    // 遥控返回键同一次按键既发 goBack 键事件、又发 popRoute，这里若
    // 再关一次抽屉，键事件先到把抽屉关掉（onDrawerChanged 同步置
    // _drawerIsOpen=false），随后 popRoute 到 TvBackScope 时内层已无
    // 可关，就会误报「再按一次返回退出」。非 TV 没有 TvBackScope，
    // 保留 Esc/返回键关抽屉。
    if (EnvUtil.isTV()) return KeyEventResult.ignored;
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape ||
        key == LogicalKeyboardKey.browserBack ||
        key == LogicalKeyboardKey.goBack ||
        key == LogicalKeyboardKey.gameButtonB) {
      if (Scaffold.of(context).isDrawerOpen) {
        Scaffold.of(context).closeDrawer();
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  /// 当前节目已播进度（0~1），时间解析失败回落 0。
  double _epgProgress(String? start, String? end) {
    int? minutes(String? value) {
      final parts = (value ?? '').split(':');
      if (parts.length != 2) return null;
      final hour = int.tryParse(parts[0]);
      final minute = int.tryParse(parts[1]);
      if (hour == null || minute == null) return null;
      return hour * 60 + minute;
    }

    final startMin = minutes(start);
    var endMin = minutes(end);
    if (startMin == null || endMin == null) return 0;
    if (endMin <= startMin) endMin += 24 * 60;
    final now = DateTime.now();
    var nowMin = now.hour * 60 + now.minute;
    if (nowMin < startMin) nowMin += 24 * 60;
    return ((nowMin - startMin) / (endMin - startMin)).clamp(0.0, 1.0);
  }

  @override
  Widget build(BuildContext context) {
    if (_groups.isEmpty) {
      return Center(
        child: Text(S.current.vodNoChannelData, style: const TextStyle(color: Colors.white)),
      );
    }
    final previewChannels = _channelsOf(_previewGroupIndex);
    // 按面板实际宽适配（抽屉只占屏宽一部分）：以前拿整屏宽判 EPG，
    // TV 抽屉 528 宽时 EPG 硬挤进来，频道列只剩一百多像素。
    return LayoutBuilder(
      builder: (context, constraints) {
        final panelWidth = constraints.maxWidth.isFinite ? constraints.maxWidth : MediaQuery.sizeOf(context).width;
        final textScale = context.read<ThemeProvider>().textScaleFactor;
        // 文字宽度优先：分组列要容得下 5–6 个汉字（旧 100 宽扣掉
        // 内边距只剩约 3.5 字），节目单列要容得下完整节目名；
        // 频道列保底 340，三栏放不下就不展开节目单。
        final groupBase = panelWidth < 420 ? 96.0 : (panelWidth > 700 ? 140.0 : 124.0);
        final groupWidth = (groupBase * textScale).clamp(88.0, 168.0);
        final epgWidth = panelWidth > 980 ? 360.0 : _epgWidth;
        final showEpg = panelWidth > groupWidth + 340 + epgWidth && _epgData != null && _epgData!.isNotEmpty;
        if (widget.glassStyle) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) widget.onEpgVisibilityChanged?.call(_epgData != null && _epgData!.isNotEmpty);
          });
        }
        // TV 毛玻璃档：字号/行高放大一档，遥控焦点由飞移高亮呈现。
        final tvGlass = widget.glassStyle && EnvUtil.isTV();
        // 条目底透明时，整件微光的阴影会透进框内：中心亮、边缘
        // 被 blur 摊薄，环与内层亮填充之间留一圈暗带，看起来像
        // focus 框与底色有间隙。本面板条目关掉整件微光，改用
        // 均匀 spotlight 填充——填充与环同矩形，一路贴到环内边，
        // 无间隙；宽条目不放大（1.06 会胀满列宽、贴边线），框与选中底同尺寸、留列内边距。
        final itemHighlight = DpadHighlight(
          duration: const Duration(milliseconds: 240),
          curve: Curves.easeOutCubic,
          padding: const EdgeInsets.all(1),
          nudgeOffset: 8,
          effects: [
            DpadHighlightSpotlightEffect(color: AppTheme.accent, opacity: 0.28),
            DpadHighlightRingEffect(color: AppTheme.accent, width: 2, pressedScale: 0.98),
          ],
        );
        final itemHeight = MediaQuery.sizeOf(context).height < 430 ? 46.0 : (tvGlass ? 56.0 : _itemHeight);
        _lastItemHeight = itemHeight;
        final panelRow = Row(
          children: [
            SizedBox(
              width: groupWidth,
              child: DpadRegion(
                debugLabel: 'channel-groups',
                verticalEdge: DpadEdgeBehavior.wrap,
                leftEdge: DpadEdgeBehavior.stop,
                rightEdge: DpadEdgeBehavior.leave,
                child: ListView.builder(
                  controller: _groupScrollController,
                  itemExtent: itemHeight,
                  scrollCacheExtent: const ScrollCacheExtent.pixels(600),
                  padding: widget.glassStyle ? const EdgeInsets.fromLTRB(16, 4, 8, 16) : const EdgeInsets.only(bottom: 100),
                  itemCount: _groups.length,
                  itemBuilder: (context, index) {
                    final isPlayingGroup = index == _playGroupIndex;
                    return Padding(
                      padding: EdgeInsets.symmetric(vertical: widget.glassStyle ? 3 : 0),
                      child: AppFocusable(
                        entry: isPlayingGroup,
                        // 玻璃档条目圆角 _itemRadius，非玻璃档为直角矩形。
                        focusRadius: widget.glassStyle ? _itemRadius : 0,
                        focusGlow: false,
                        focusScale: false,
                        highlight: itemHighlight,
                        scrollAlignment: DpadRevealAlignment.center,
                        onFocusChange: (focused) {
                          if (focused) _onGroupFocused(index);
                        },
                        onSelect: () => _onGroupSelect(context, index),
                        builder: (context, state, child) {
                          // 选中固定在正在播放的分组，不随焦点预览移动。
                          final glassSelected = widget.glassStyle && isPlayingGroup;
                          return Container(
                            alignment: Alignment.center,
                            padding: widget.glassStyle ? const EdgeInsets.symmetric(horizontal: 12, vertical: 4) : null,
                            decoration: widget.glassStyle
                                ? _glassItemDecoration(selected: glassSelected, hovered: state.focused && !tvGlass)
                                : BoxDecoration(
                                    gradient: state.focused
                                        ? LinearGradient(
                                            colors: [AppTheme.bright.withValues(alpha: 0.7), AppTheme.bright.withValues(alpha: 0.25)],
                                          )
                                        : isPlayingGroup
                                        ? LinearGradient(
                                            colors: [AppTheme.accent.withValues(alpha: 0.6), AppTheme.accent.withValues(alpha: 0.3)],
                                          )
                                        : null,
                                  ),
                            child: Text(
                              _groups[index].group ?? '',
                              textAlign: TextAlign.center,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: widget.glassStyle
                                    ? (glassSelected ? Colors.white : Colors.white.withValues(alpha: 0.55))
                                    : (state.focused ? Colors.white : (isPlayingGroup ? AppTheme.accent : Colors.white)),
                                fontWeight: widget.glassStyle && !glassSelected ? FontWeight.w500 : FontWeight.bold,
                                fontSize: widget.glassStyle ? (tvGlass ? 17 : 15) : null,
                              ),
                            ),
                          );
                        },
                        child: const SizedBox.expand(),
                      ),
                    );
                  },
                ),
              ),
            ),
            VerticalDivider(
              width: 1,
              indent: widget.glassStyle ? 12 : 0,
              endIndent: widget.glassStyle ? 16 : 0,
              color: Colors.white.withValues(alpha: widget.glassStyle ? 0.07 : 0.1),
            ),
            Expanded(
              child: DpadRegion(
                debugLabel: 'channels',
                verticalEdge: DpadEdgeBehavior.wrap,
                leftEdge: DpadEdgeBehavior.leave,
                rightEdge: showEpg ? DpadEdgeBehavior.leave : DpadEdgeBehavior.stop,
                child: previewChannels.isEmpty
                    ? Center(
                        child: Text(S.current.vodGroupNoChannels, style: const TextStyle(color: Colors.white54)),
                      )
                    : ListView.builder(
                        controller: _channelScrollController,
                        itemExtent: itemHeight,
                        scrollCacheExtent: const ScrollCacheExtent.pixels(600),
                        padding: widget.glassStyle ? const EdgeInsets.fromLTRB(8, 4, 16, 16) : const EdgeInsets.only(bottom: 100),
                        itemCount: previewChannels.length,
                        itemBuilder: (context, index) {
                          final channel = previewChannels[index];
                          final isPlaying = _previewGroupIndex == _playGroupIndex && index == _playChannelIndex;
                          return Padding(
                            padding: EdgeInsets.symmetric(vertical: widget.glassStyle ? 3 : 0),
                            child: AppFocusable(
                              entry: isPlaying,
                              // 玻璃档条目圆角 _itemRadius，非玻璃档为直角矩形。
                              focusRadius: widget.glassStyle ? _itemRadius : 0,
                              focusGlow: false,
                              focusScale: false,
                              highlight: itemHighlight,
                              focusNode: _focusNodeOf(channel),
                              autofocus: widget.autofocusPlaying && isPlaying,
                              scrollAlignment: DpadRevealAlignment.center,
                              onFocusChange: (focused) {
                                if (focused) _onChannelFocused(channel);
                              },
                              onSelect: () => _onChannelSelect(context, _previewGroupIndex, index, channel),
                              builder: (context, state, child) {
                                return Container(
                                  padding: EdgeInsets.symmetric(horizontal: widget.glassStyle ? 16 : 20),
                                  // 与分组同一选中效果/圆角，选中固定在正在播放的频道。
                                  decoration: widget.glassStyle
                                      ? _glassItemDecoration(selected: isPlaying, hovered: state.focused && !tvGlass)
                                      : BoxDecoration(
                                          gradient: state.focused
                                              ? LinearGradient(
                                                  colors: [AppTheme.bright.withValues(alpha: 0.7), AppTheme.bright.withValues(alpha: 0.15)],
                                                )
                                              : isPlaying
                                              ? LinearGradient(colors: [AppTheme.accent.withValues(alpha: 0.3), Colors.transparent])
                                              : null,
                                        ),
                                  child: Row(
                                    children: [
                                      if (widget.glassStyle)
                                        SizedBox(
                                          width: 38,
                                          child: Text(
                                            '${channel.serialNum ?? ''}',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              color: isPlaying ? Colors.white.withValues(alpha: 0.75) : Colors.white.withValues(alpha: 0.4),
                                              fontSize: tvGlass ? 14 : 13,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        ),
                                      Expanded(
                                        child: Text(
                                          widget.glassStyle ? (channel.title ?? '') : '${channel.serialNum ?? ''} ${channel.title ?? ''}',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            color: widget.glassStyle
                                                ? (isPlaying ? Colors.white : Colors.white.withValues(alpha: 0.78))
                                                : (state.focused ? Colors.white : (isPlaying ? AppTheme.accent : Colors.white)),
                                            fontWeight: widget.glassStyle && !isPlaying ? FontWeight.w500 : FontWeight.bold,
                                            fontSize: widget.glassStyle ? (tvGlass ? 17 : 15) : null,
                                          ),
                                        ),
                                      ),
                                      if (isPlaying)
                                        SpinKitWave(
                                          size: 20,
                                          color: widget.glassStyle ? Colors.white : AppTheme.accent.withValues(alpha: 0.8),
                                        ),
                                    ],
                                  ),
                                );
                              },
                              child: const SizedBox.expand(),
                            ),
                          );
                        },
                      ),
              ),
            ),
            if (showEpg) ...[
              VerticalDivider(
                width: 1,
                indent: widget.glassStyle ? 12 : 0,
                endIndent: widget.glassStyle ? 16 : 0,
                color: Colors.white.withValues(alpha: widget.glassStyle ? 0.07 : 0.1),
              ),
              SizedBox(
                width: epgWidth,
                child: Material(
                  color: widget.glassStyle ? Colors.transparent : Colors.black.withValues(alpha: 0.1),
                  child: Column(
                    children: [
                      if (!widget.glassStyle)
                        Container(
                          height: 44,
                          alignment: Alignment.center,
                          child: Text(S.current.vodProgramGuide, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
                        ),
                      Flexible(
                        child: DpadRegion(
                          debugLabel: 'epg',
                          verticalEdge: DpadEdgeBehavior.stop,
                          leftEdge: DpadEdgeBehavior.leave,
                          rightEdge: DpadEdgeBehavior.stop,
                          child: ListView.builder(
                            scrollCacheExtent: const ScrollCacheExtent.pixels(600),
                            padding: widget.glassStyle ? const EdgeInsets.fromLTRB(16, 4, 16, 16) : null,
                            itemCount: _epgData!.length,
                            itemBuilder: (context, index) {
                              final data = _epgData![index];
                              final isCurrent = index == _selEPGIndex;
                              return Padding(
                                padding: EdgeInsets.symmetric(vertical: widget.glassStyle ? 3 : 0),
                                child: AppFocusable(
                                  entry: isCurrent,
                                  // 玻璃档条目圆角 _itemRadius，非玻璃档为直角矩形。
                                  focusRadius: widget.glassStyle ? _itemRadius : 0,
                                  focusGlow: false,
                                  focusScale: false,
                                  highlight: itemHighlight,
                                  onSelect: null,
                                  builder: (context, state, child) {
                                    if (widget.glassStyle) {
                                      final isPast = index < _selEPGIndex;
                                      final textColor = isCurrent ? Colors.white : Colors.white.withValues(alpha: isPast ? 0.38 : 0.72);
                                      return Container(
                                        key: isCurrent ? _epgCurrentKey : null,
                                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                                        decoration: BoxDecoration(
                                          color: isCurrent ? AppTheme.accent.withValues(alpha: 0.16) : null,
                                          borderRadius: _itemBorderRadius,
                                        ),
                                        child: Column(
                                          mainAxisSize: MainAxisSize.min,
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            // 节目名独占整行宽度（旧排版与时间/正在播放
                                            // 挤一行，只剩 6–8 字）；时间与状态在上一行。
                                            Row(
                                              children: [
                                                Text(
                                                  data.start ?? '',
                                                  style: TextStyle(
                                                    color: isCurrent ? AppTheme.accent : textColor,
                                                    fontSize: tvGlass ? 14 : 13,
                                                    fontWeight: FontWeight.w600,
                                                  ),
                                                ),
                                                const Spacer(),
                                                if (isCurrent)
                                                  Text(
                                                    S.current.nowPlaying,
                                                    style: TextStyle(color: AppTheme.accent, fontSize: 11, fontWeight: FontWeight.w600),
                                                  ),
                                              ],
                                            ),
                                            const SizedBox(height: 4),
                                            Text(
                                              data.title ?? '',
                                              maxLines: 2,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                color: textColor,
                                                fontSize: tvGlass ? 16 : 15,
                                                height: 1.25,
                                                fontWeight: isCurrent ? FontWeight.w700 : FontWeight.w500,
                                              ),
                                            ),
                                            if (isCurrent) ...[
                                              const SizedBox(height: 8),
                                              ClipRRect(
                                                borderRadius: BorderRadius.circular(2),
                                                child: LinearProgressIndicator(
                                                  value: _epgProgress(data.start, data.end),
                                                  minHeight: 3,
                                                  backgroundColor: Colors.white.withValues(alpha: 0.14),
                                                  valueColor: AlwaysStoppedAnimation(AppTheme.accent),
                                                ),
                                              ),
                                            ],
                                          ],
                                        ),
                                      );
                                    }
                                    final color = state.focused || isCurrent ? AppTheme.accent : Colors.white;
                                    return Container(
                                      key: isCurrent ? _epgCurrentKey : null,
                                      constraints: const BoxConstraints(minHeight: 40),
                                      padding: const EdgeInsets.all(10),
                                      alignment: Alignment.centerLeft,
                                      color: state.focused ? AppTheme.accent.withValues(alpha: 0.25) : null,
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            '${data.start}-${data.end}',
                                            style: TextStyle(
                                              fontWeight: isCurrent ? FontWeight.bold : FontWeight.normal,
                                              color: color,
                                              fontSize: isCurrent ? 17 : 15,
                                            ),
                                          ),
                                          Text(
                                            '${data.title}',
                                            style: TextStyle(
                                              fontWeight: isCurrent ? FontWeight.bold : FontWeight.normal,
                                              color: color,
                                              fontSize: isCurrent ? 17 : 15,
                                            ),
                                          ),
                                        ],
                                      ),
                                    );
                                  },
                                  child: const SizedBox.shrink(),
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ],
        );
        return Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: (node, event) => _onKeyEvent(context, node, event),
          child: widget.glassStyle
              ? Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(24, 20, 0, 8),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          LiveGlassTitle(S.current.tipChannelList, fontSize: tvGlass ? 19 : 17),
                          const Spacer(),
                          if (showEpg)
                            SizedBox(
                              width: epgWidth,
                              child: Padding(
                                padding: const EdgeInsets.only(left: 16, right: 16),
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    LiveGlassTitle(S.current.vodProgramGuide, fontSize: tvGlass ? 19 : 17),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Padding(
                                        padding: const EdgeInsets.only(top: 3),
                                        child: Text(
                                          _epgChannel?.title ?? '',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(color: Colors.white.withValues(alpha: 0.45), fontSize: 13),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    Expanded(child: panelRow),
                  ],
                )
              : panelRow,
        );
      },
    );
  }
}
