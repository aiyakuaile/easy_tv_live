import 'dart:async';

import 'package:easy_tv_live/widget/app_focusable.dart';

import 'package:dpad/dpad.dart';
import 'package:easy_tv_live/entity/play_channel_list_model.dart';
import 'package:easy_tv_live/tv/tv_channel_drawer_page.dart';
import 'package:easy_tv_live/util/app_theme.dart';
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
  final bool isPlaying;

  /// 请求资源中（拉频道列表）/播放中缓冲：左上角小转圈。
  /// 未出首帧不转圈，由雪花占位图表达加载。
  final bool isRequesting;
  final bool isBuffering;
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
    this.isPlaying = false,
    this.isRequesting = false,
    this.isBuffering = false,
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

  @override
  void didUpdateWidget(TvPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 失败页刷新/改源成功、按钮随 EmptyPage 卸载后，焦点回视频面，
    // 不留在已消失的按钮上。
    if (oldWidget.toastString == 'UNKNOWN' && widget.toastString != 'UNKNOWN') {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_drawerIsOpen) _videoNode.requestFocus();
      });
    }
  }

  DateTime _lastChannelSwitch = DateTime.fromMillisecondsSinceEpoch(0);
  bool _busy = false;
  Timer? _digitTimer;
  Timer? _cancelTimer;

  bool _drawerIsOpen = false;

  /// 频道抽屉每次打开递增，列表据此定位正在播放的分组/频道。
  int _drawerRevealEpoch = 0;

  /// 切台/选台提示：结构化数据（频道号 + 名称）渲染成玻璃胶囊，
  /// 不再拼【号】名称大字。visible 单独控制淡入淡出：
  /// 先淡出再移除数据，避免消失时硬切。
  final ValueNotifier<({String? number, String title, bool visible})?> _overlay = ValueNotifier(null);
  String _digitInput = '';
  Timer? _overlayRemoveTimer;

  bool get _digitSelecting => _digitInput.isNotEmpty && _digitTimer != null;

  void _showOverlay({String? number, required String title, Duration duration = const Duration(seconds: 2)}) {
    _cancelTimer?.cancel();
    _overlayRemoveTimer?.cancel();
    _overlay.value = (number: number, title: title, visible: true);
    _cancelTimer = Timer(duration, () {
      _cancelTimer = null;
      final current = _overlay.value;
      if (current == null) return;
      _overlay.value = (number: current.number, title: current.title, visible: false);
      _overlayRemoveTimer = Timer(const Duration(milliseconds: 280), () => _overlay.value = null);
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
      _showOverlay(number: '${channel.serialNum}', title: channel.title ?? '');
      widget.channelListModel?.playChannelIndex = channel.channelIndex;
      widget.channelListModel?.playGroupIndex = channel.groupIndex;
      widget.onTapChannel?.call(channel);
    } else {
      _showOverlay(title: offset < 0 ? S.current.firstChannel : S.current.lastChannel);
    }
  }

  Future<void> _openSetting(BuildContext context, {bool openSubscriptionManagement = false}) async {
    if (_busy) return;
    _busy = true;
    try {
      unawaited(widget.controller?.setVolume(0).catchError((_) {}) ?? Future<void>.value());
      await M3uUtil.openAddSource(context, openSubscriptionManagement: openSubscriptionManagement);
      // 只有订阅链接真变了才重新拉数据，进出设置本身不触发。
      if (await M3uUtil.isChangeChannelLink()) {
        widget.onChangeSubSource?.call();
      } else {
        unawaited(widget.controller?.setVolume(1).catchError((_) {}) ?? Future<void>.value());
      }
    } finally {
      _busy = false;
      // 从失败页「订阅管理」按钮进入且仍失败：焦点由按钮自己
      // 收回（见 EmptyPage），不抢回视频面，否则两按钮够不到。
      if (mounted && !(openSubscriptionManagement && widget.toastString == 'UNKNOWN')) {
        _videoNode.requestFocus();
      }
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
      LatencyCheckerUtil.clearCache();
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
      unawaited(widget.controller?.play().catchError((_) {}) ?? Future<void>.value());
      return;
    }
    LogUtil.v('确认键:::打开频道列表');
    _openDrawer(context);
  }

  /// 数字选台 / 菜单 / 音量 / 语音键不在 dpad 键集里，页面级监听处理，
  /// 其余按键放行给 dpad（方向、确认、返回）。
  KeyEventResult _onKeyEvent(BuildContext context, FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    // 失败页按键归按钮（方向/确认走 dpad），数字选台/菜单不开抽屉抢焦点。
    if (widget.toastString == 'UNKNOWN') return KeyEventResult.ignored;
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
    if (digitNum == '0' && _digitInput.isEmpty) return;
    _digitTimer?.cancel();
    _overlayRemoveTimer?.cancel();
    _digitInput += digitNum;
    // 输入中只显示频道号胶囊（无名称），确认跳转后换成号+名称。
    _overlay.value = (number: _digitInput, title: '', visible: true);
    _digitTimer = Timer(const Duration(seconds: 2), () {
      _digitTimer = null;
      final input = _digitInput;
      _digitInput = '';
      final channel = M3uUtil.serialNumMap[input];
      if (channel == null) {
        _showOverlay(title: S.current.noProgramDataReselect);
      } else {
        _showOverlay(number: '${channel.serialNum}', title: channel.title ?? '');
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
    _overlayRemoveTimer?.cancel();
    _digitTimer?.cancel();
    _videoNode.dispose();
    _overlay.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      key: _scaffoldKey,
      backgroundColor: Colors.black,
      drawer: TVChannelDrawerPage(
        channelListModel: widget.channelListModel,
        onTapChannel: widget.onTapChannel,
        revealEpoch: _drawerRevealEpoch,
      ),
      drawerEdgeDragWidth: MediaQuery.of(context).size.width * 0.3,
      drawerScrimColor: Colors.transparent,
      onDrawerChanged: (bool isOpen) {
        setState(() {
          _drawerIsOpen = isOpen;
          // 每次打开频道列表都定位到正在播放的分组/频道。
          if (isOpen) _drawerRevealEpoch++;
        });
        if (!isOpen) {
          // 抽屉不是路由、没有自动焦点恢复，关闭后显式把焦点还给视频面
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && widget.toastString != 'UNKNOWN') _videoNode.requestFocus();
          });
        }
      },
      body: Builder(
        builder: (context) {
          return Focus(
            canRequestFocus: false,
            skipTraversal: true,
            onKeyEvent: (node, event) => _onKeyEvent(context, node, event),
            // 失败页必须在视频面之外：视频面 AppFocusable 默认
            // excludeChildFocus，按钮嵌在里面永远拿不到焦点，
            // 方向键全被视频面 onDirection（换台/设置/线路）吃掉。
            // 失败时视频面不挂载，单一按键所有者是失败页按钮；
            // 失败消失视频面重挂 autofocus，焦点回视频面。
            child: widget.toastString == 'UNKNOWN'
                ? EmptyPage(
                    onRefresh: () => widget.onChangeSubSource?.call(),
                    onOpenSubscriptionManagement: () => _openSetting(context, openSubscriptionManagement: true),
                  )
                // 触摸兜底：手机误切到电视模式时没有遥控可用，
                // 点按开频道列表、长按进设置（可切回手机模式）
                : GestureDetector(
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
                      child: Container(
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
                                : VideoHoldBg(toastString: _drawerIsOpen ? '' : widget.toastString, animateSnow: !_drawerIsOpen),
                            if (_drawerIsOpen) const DatePositionWidget(glass: true, large: true),
                            // 请求资源/播放中缓冲时左上角小转圈；首帧未出只靠雪花。
                            if ((widget.isRequesting || widget.isBuffering) && !_drawerIsOpen)
                              const Positioned(top: 28, left: 28, child: IgnorePointer(child: AppLoadingIndicator(size: 28))),
                            ValueListenableBuilder<({String? number, String title, bool visible})?>(
                              valueListenable: _overlay,
                              builder: (BuildContext context, overlay, Widget? child) {
                                if (overlay == null) return const SizedBox.shrink();
                                return Align(
                                  alignment: Alignment.topRight,
                                  child: Padding(
                                    padding: const EdgeInsets.all(28),
                                    child: IgnorePointer(
                                      child: AnimatedOpacity(
                                        opacity: overlay.visible ? 1 : 0,
                                        duration: const Duration(milliseconds: 240),
                                        curve: Curves.easeOut,
                                        child: AnimatedSlide(
                                          offset: overlay.visible ? Offset.zero : const Offset(0, -0.18),
                                          duration: const Duration(milliseconds: 240),
                                          curve: Curves.easeOut,
                                          // 玻璃胶囊：主题色圆点 + 频道号 | 名称。
                                          // alpha 调高 + 细描边，暗背景上也看得出胶囊边缘，
                                          // 不再只剩一排大字。
                                          child: LiveGlassPanel(
                                            radius: 999,
                                            alpha: 0.62,
                                            borderColor: Colors.white.withValues(alpha: 0.14),
                                            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
                                            child: ConstrainedBox(
                                              constraints: const BoxConstraints(maxWidth: 440),
                                              child: Row(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  Container(
                                                    width: 8,
                                                    height: 8,
                                                    decoration: BoxDecoration(color: AppTheme.accent, shape: BoxShape.circle),
                                                  ),
                                                  if (overlay.number != null) ...[
                                                    const SizedBox(width: 10),
                                                    Text(
                                                      overlay.number!,
                                                      style: TextStyle(
                                                        color: AppTheme.accent,
                                                        fontSize: 20,
                                                        fontWeight: FontWeight.w700,
                                                        height: 1,
                                                        letterSpacing: 0.5,
                                                      ),
                                                    ),
                                                  ],
                                                  if (overlay.title.isNotEmpty) ...[
                                                    if (overlay.number != null) ...[
                                                      const SizedBox(width: 12),
                                                      Container(width: 1, height: 18, color: Colors.white.withValues(alpha: 0.22)),
                                                      const SizedBox(width: 12),
                                                    ] else
                                                      const SizedBox(width: 10),
                                                    Flexible(
                                                      child: Text(
                                                        overlay.title,
                                                        maxLines: 1,
                                                        overflow: TextOverflow.ellipsis,
                                                        style: const TextStyle(
                                                          color: Colors.white,
                                                          fontSize: 22,
                                                          fontWeight: FontWeight.w600,
                                                          height: 1,
                                                        ),
                                                      ),
                                                    ),
                                                  ],
                                                ],
                                              ),
                                            ),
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
                    ),
                  ),
          );
        },
      ),
    );
  }
}
