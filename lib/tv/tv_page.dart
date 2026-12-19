import 'dart:async';

import 'package:easy_tv_live/widget/app_focusable.dart';

import 'package:dpad/dpad.dart';
import 'package:easy_tv_live/entity/play_channel_list_model.dart';
import 'package:easy_tv_live/tv/tv_channel_drawer_page.dart';
import 'package:easy_tv_live/util/latency_checker_util.dart';
import 'package:easy_tv_live/util/log_util.dart';
import 'package:easy_tv_live/util/m3u_util.dart';
import 'package:easy_tv_live/widget/date_position_widget.dart';
import 'package:easy_tv_live/widget/live_glass.dart';
import 'package:easy_tv_live/widget/tv_back_scope.dart';
import 'package:easy_tv_live/widget/empty_page.dart';
import 'package:easy_tv_live/widget/video_hold_bg.dart';
import 'package:flutter/services.dart';
import 'package:easy_tv_live/widget/app_loading.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sp_util/sp_util.dart';
import 'package:video_player/video_player.dart';

import '../generated/l10n.dart';

/// 电视播放页：全屏视频面是单个 dpad 焦点项，方向键做业务动作
/// （上/下切台、左设置、右线路、确认开频道列表），
/// 抽屉/设置/线路 sheet 内部则由 dpad 做真正的焦点导航。
class TvPage extends StatefulWidget {
  final PlayChannelListModel? channelListModel;
  final Function(Channel? newChannel)? onTapChannel;
  final int channelSerialNum;
  final VideoPlayerController? controller;
  final Future<void> Function()? changeChannelSources;
  final GestureTapCallback? onChangeSubSource;
  final String? toastString;
  final bool isLandscape;
  final bool isBuffering;
  final bool isPlaying;
  final double aspectRatio;

  const TvPage({
    super.key,
    this.channelListModel,
    this.onTapChannel,
    this.controller,
    this.changeChannelSources,
    this.onChangeSubSource,
    this.toastString,
    this.isLandscape = false,
    this.isBuffering = false,
    this.isPlaying = false,
    this.aspectRatio = 16 / 9,
    required this.channelSerialNum,
  });

  @override
  State<TvPage> createState() => _TvPageState();
}

class _TvPageState extends State<TvPage> {
  final _videoNode = FocusNode(debugLabel: 'tv-video-surface');
  final _scaffoldKey = GlobalKey<ScaffoldState>();

  /// 频道列表是抽屉不是路由：注册为内层返回层，列表打开时
  /// 返回只关列表，不退出应用。
  bool _closeDrawerLayer() {
    if (!_drawerIsOpen) return false;
    _scaffoldKey.currentState?.closeDrawer();
    return true;
  }

  @override
  void initState() {
    super.initState();
    TvBackLayers.register(_closeDrawerLayer);
  }

  DateTime _lastChannelSwitch = DateTime.fromMillisecondsSinceEpoch(0);
  bool _busy = false;
  Timer? _digitTimer;
  Timer? _cancelTimer;

  bool _drawerIsOpen = false;

  final ValueNotifier<String> _digitSelValue = ValueNotifier('');

  bool get _digitSelecting => _digitSelValue.value.isNotEmpty && _digitTimer != null;

  void _showOverlay(String text, {Duration duration = const Duration(seconds: 2)}) {
    _cancelTimer?.cancel();
    _digitSelValue.value = text;
    _cancelTimer = Timer(duration, () {
      _cancelTimer = null;
      _digitSelValue.value = '';
    });
  }

  void _switchChannelByOffset(int offset) {
    // 长按方向键会连发，切台节流避免播放器被反复重建
    final now = DateTime.now();
    if (now.difference(_lastChannelSwitch) < const Duration(milliseconds: 300)) return;
    _lastChannelSwitch = now;
    final target = widget.channelSerialNum + offset;
    final channel = M3uUtil.serialNumMap[target.toString()];
    if (channel != null) {
      _showOverlay('【${channel.serialNum}】${channel.title}');
      widget.channelListModel?.playChannelIndex = channel.channelIndex;
      widget.channelListModel?.playGroupIndex = channel.groupIndex;
      widget.onTapChannel?.call(channel);
    } else {
      _showOverlay(offset < 0 ? S.current.firstChannel : S.current.lastChannel);
    }
  }

  Future<void> _openSetting(BuildContext context) async {
    if (_busy) return;
    _busy = true;
    try {
      widget.controller?.pause();
      await M3uUtil.openAddSource(context);
      final m3uData = SpUtil.getString('m3u_cache', defValue: '')!;
      if (m3uData == '') {
        widget.onChangeSubSource?.call();
      } else {
        widget.controller?.play();
      }
    } finally {
      _busy = false;
      if (mounted) _videoNode.requestFocus();
    }
  }

  Future<void> _openLineSheet() async {
    if (_busy) return;
    _busy = true;
    try {
      await widget.changeChannelSources?.call();
    } finally {
      _busy = false;
      if (mounted) _videoNode.requestFocus();
    }
  }

  void _openDrawer(BuildContext context) {
    if (!Scaffold.of(context).isDrawerOpen) {
      LatencyCheckerUtil.latencies.clear();
      Scaffold.of(context).openDrawer();
    }
  }

  bool _onDirection(BuildContext context, TraversalDirection direction) {
    if (_digitSelecting || _drawerIsOpen) return true;
    switch (direction) {
      case TraversalDirection.up:
        LogUtil.v('按了上键');
        _switchChannelByOffset(-1);
      case TraversalDirection.down:
        LogUtil.v('按了下键');
        _switchChannelByOffset(1);
      case TraversalDirection.left:
        LogUtil.v('按了左键');
        unawaited(_openSetting(context));
      case TraversalDirection.right:
        LogUtil.v('按了右键');
        unawaited(_openLineSheet());
    }
    return true;
  }

  void _onSelect(BuildContext context) {
    if (_digitSelecting || _drawerIsOpen) return;
    if (widget.toastString == 'UNKNOWN') {
      widget.onChangeSubSource?.call();
      return;
    }
    final value = widget.controller?.value;
    LogUtil.v('按了确认键:::isPlaying:${widget.isPlaying}:::video:value:$value');
    if (value != null && value.isInitialized && !value.isPlaying && !value.isBuffering) {
      widget.controller?.play();
      return;
    }
    LogUtil.v('确认键:::打开频道列表');
    _openDrawer(context);
  }

  /// 数字选台 / 菜单 / 音量 / 语音键不在 dpad 键集里，页面级监听处理，
  /// 其余按键放行给 dpad（方向、确认、返回）。
  KeyEventResult _onKeyEvent(BuildContext context, FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final label = event.logicalKey.keyLabel;
    if (label.length == 1 && '0123456789'.contains(label)) {
      _handleDigitInput(label);
      return KeyEventResult.handled;
    }
    switch (event.logicalKey) {
      case LogicalKeyboardKey.contextMenu:
        if (!_digitSelecting && !_drawerIsOpen) {
          LogUtil.v('按了菜单键');
          _openDrawer(context);
        }
        return KeyEventResult.handled;
      case LogicalKeyboardKey.audioVolumeUp:
        LogUtil.v('按了音量加键');
        return KeyEventResult.ignored;
      case LogicalKeyboardKey.audioVolumeDown:
        LogUtil.v('按了音量减键');
        return KeyEventResult.ignored;
      case LogicalKeyboardKey.f5:
        LogUtil.v('按了语音键');
        return KeyEventResult.ignored;
      default:
        return KeyEventResult.ignored;
    }
  }

  void _handleDigitInput(String digitNum) {
    if (widget.channelListModel == null || _cancelTimer != null) return;
    if (digitNum == '0' && _digitSelValue.value.isEmpty) return;
    _digitTimer?.cancel();
    _digitSelValue.value += digitNum;
    _digitTimer = Timer(const Duration(seconds: 2), () {
      _digitTimer = null;
      final channel = M3uUtil.serialNumMap[_digitSelValue.value];
      if (channel == null) {
        _showOverlay(S.current.noProgramDataReselect);
      } else {
        _showOverlay(S.current.startPlayingChannel(channel.title ?? ''));
        widget.channelListModel?.playChannelIndex = channel.channelIndex;
        widget.channelListModel?.playGroupIndex = channel.groupIndex;
        widget.onTapChannel?.call(channel);
      }
    });
  }

  @override
  void dispose() {
    TvBackLayers.unregister(_closeDrawerLayer);
    _cancelTimer?.cancel();
    _digitTimer?.cancel();
    _videoNode.dispose();
    _digitSelValue.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      key: _scaffoldKey,
      backgroundColor: Colors.black,
      drawer: TVChannelDrawerPage(channelListModel: widget.channelListModel, onTapChannel: widget.onTapChannel),
      drawerEdgeDragWidth: MediaQuery.of(context).size.width * 0.3,
      drawerScrimColor: Colors.transparent,
      onDrawerChanged: (bool isOpen) {
        setState(() {
          _drawerIsOpen = isOpen;
        });
        if (!isOpen) {
          // 抽屉不是路由、没有自动焦点恢复，关闭后显式把焦点还给视频面
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _videoNode.requestFocus();
          });
        }
      },
      body: Builder(
        builder: (context) {
          return Focus(
            canRequestFocus: false,
            skipTraversal: true,
            onKeyEvent: (node, event) => _onKeyEvent(context, node, event),
            // 触摸兜底：手机误切到电视模式时没有遥控可用，
            // 点按开频道列表、长按进设置（可切回手机模式）
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => Scaffold.of(context).openDrawer(),
              onLongPress: () => _openSetting(context),
              child: AppFocusable(
                focusNode: _videoNode,
                autofocus: true,
                effects: const [],
                highlight: DpadHighlight.none,
                tapToSelect: false,
                semanticLabel: S.current.playbackSurfaceSemantic,
                onDirection: (direction) => _onDirection(context, direction),
                onSelect: () => _onSelect(context),
                child: widget.toastString == 'UNKNOWN'
                    ? EmptyPage(onRefresh: () => widget.onChangeSubSource?.call())
                    : Container(
                        alignment: Alignment.center,
                        color: Colors.black,
                        child: Stack(
                          alignment: Alignment.center,
                          children: [
                            widget.controller?.value.isInitialized == true
                                ? AspectRatio(
                                    aspectRatio: widget.aspectRatio,
                                    child: SizedBox(width: double.infinity, child: VideoPlayer(widget.controller!)),
                                  )
                                : VideoHoldBg(toastString: _drawerIsOpen ? '' : widget.toastString),
                            if (_drawerIsOpen) const DatePositionWidget(glass: true, large: true),
                            if (widget.isBuffering && !_drawerIsOpen) const AppLoadingIndicator(size: 56),
                            ValueListenableBuilder<String>(
                              valueListenable: _digitSelValue,
                              builder: (BuildContext context, String value, Widget? child) {
                                if (value.isEmpty) return const SizedBox.shrink();
                                return Align(
                                  alignment: Alignment.topRight,
                                  child: Padding(
                                    padding: const EdgeInsets.all(28),
                                    child: LiveGlassPanel(
                                      radius: 24,
                                      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
                                      child: Text(
                                        value,
                                        style: const TextStyle(color: Colors.white, fontSize: 40, fontWeight: FontWeight.w700, height: 1.1),
                                      ),
                                    ),
                                  ),
                                );
                              },
                            ),
                          ],
                        ),
                      ),
              ),
            ),
          );
        },
      ),
    );
  }
}
