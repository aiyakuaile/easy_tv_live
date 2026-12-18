import 'dart:async';
import 'app_focusable.dart';

import 'package:dpad/dpad.dart';
import 'package:easy_tv_live/entity/play_channel_list_model.dart';
import 'package:easy_tv_live/provider/theme_provider.dart';
import 'package:easy_tv_live/util/app_theme.dart';
import 'package:easy_tv_live/util/date_util.dart';
import 'package:easy_tv_live/util/epg_util.dart';
import 'package:flutter/services.dart';
import 'package:flutter_spinkit/flutter_spinkit.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../generated/l10n.dart';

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

  const ChannelListPanel({super.key, required this.channelListModel, required this.onTapChannel, this.autofocusPlaying = false});

  @override
  State<ChannelListPanel> createState() => _ChannelListPanelState();
}

class _ChannelListPanelState extends State<ChannelListPanel> {
  static const _itemHeight = 50.0;
  static const _epgWidth = 260.0;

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
    _scheduleEpgLoad(_playingChannel, immediate: true);
  }

  @override
  void dispose() {
    _epgDebounce?.cancel();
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
        final groupBase = panelWidth < 420 ? 84.0 : (panelWidth > 700 ? 112.0 : 100.0);
        final groupWidth = (groupBase * textScale).clamp(76.0, 140.0);
        final epgWidth = panelWidth > 900 ? 300.0 : _epgWidth;
        final showEpg = panelWidth > groupWidth + 300 + epgWidth && _epgData != null && _epgData!.isNotEmpty;
        final itemHeight = MediaQuery.sizeOf(context).height < 430 ? 46.0 : _itemHeight;
        return Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: (node, event) => _onKeyEvent(context, node, event),
          child: Row(
            children: [
              SizedBox(
                width: groupWidth,
                child: DpadRegion(
                  debugLabel: 'channel-groups',
                  verticalEdge: DpadEdgeBehavior.wrap,
                  leftEdge: DpadEdgeBehavior.stop,
                  rightEdge: DpadEdgeBehavior.leave,
                  child: ListView.builder(
                    itemExtent: itemHeight,
                    scrollCacheExtent: const ScrollCacheExtent.pixels(600),
                    padding: const EdgeInsets.only(bottom: 100),
                    itemCount: _groups.length,
                    itemBuilder: (context, index) {
                      final isPlayingGroup = index == _playGroupIndex;
                      return AppFocusable(
                        entry: isPlayingGroup,
                        highlight: DpadHighlight.none,
                        onFocusChange: (focused) {
                          if (focused) _onGroupFocused(index);
                        },
                        onSelect: () => _onGroupSelect(context, index),
                        builder: (context, state, child) {
                          return Container(
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              gradient: state.focused
                                  ? LinearGradient(
                                      colors: [AppTheme.bright.withValues(alpha: 0.7), AppTheme.bright.withValues(alpha: 0.25)],
                                    )
                                  : isPlayingGroup
                                  ? LinearGradient(colors: [AppTheme.accent.withValues(alpha: 0.6), AppTheme.accent.withValues(alpha: 0.3)])
                                  : null,
                            ),
                            child: Text(
                              _groups[index].group ?? '',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: state.focused ? Colors.white : (isPlayingGroup ? AppTheme.accent : Colors.white),
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          );
                        },
                        child: const SizedBox.expand(),
                      );
                    },
                  ),
                ),
              ),
              VerticalDivider(width: 0.1, color: Colors.white.withValues(alpha: 0.1)),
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
                          itemExtent: itemHeight,
                          scrollCacheExtent: const ScrollCacheExtent.pixels(600),
                          padding: const EdgeInsets.only(bottom: 100),
                          itemCount: previewChannels.length,
                          itemBuilder: (context, index) {
                            final channel = previewChannels[index];
                            final isPlaying = _previewGroupIndex == _playGroupIndex && index == _playChannelIndex;
                            return AppFocusable(
                              entry: isPlaying,
                              focusNode: _focusNodeOf(channel),
                              autofocus: widget.autofocusPlaying && isPlaying,
                              scrollAlignment: DpadRevealAlignment.center,
                              highlight: DpadHighlight.none,
                              onFocusChange: (focused) {
                                if (focused) _onChannelFocused(channel);
                              },
                              onSelect: () => _onChannelSelect(context, _previewGroupIndex, index, channel),
                              builder: (context, state, child) {
                                return Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 20),
                                  decoration: BoxDecoration(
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
                                      Expanded(
                                        child: Text(
                                          '${channel.serialNum ?? ''} ${channel.title ?? ''}',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            color: state.focused ? Colors.white : (isPlaying ? AppTheme.accent : Colors.white),
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ),
                                      if (isPlaying) SpinKitWave(size: 20, color: AppTheme.accent.withValues(alpha: 0.8)),
                                    ],
                                  ),
                                );
                              },
                              child: const SizedBox.expand(),
                            );
                          },
                        ),
                ),
              ),
              if (showEpg) ...[
                VerticalDivider(width: 0.1, color: Colors.white.withValues(alpha: 0.1)),
                SizedBox(
                  width: epgWidth,
                  child: Material(
                    color: Colors.black.withValues(alpha: 0.1),
                    child: Column(
                      children: [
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
                              itemCount: _epgData!.length,
                              itemBuilder: (context, index) {
                                final data = _epgData![index];
                                final isCurrent = index == _selEPGIndex;
                                return AppFocusable(
                                  entry: isCurrent,
                                  highlight: DpadHighlight.none,
                                  onSelect: null,
                                  builder: (context, state, child) {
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
          ),
        );
      },
    );
  }
}
