import 'dart:async';

import 'package:easy_tv_live/util/env_util.dart';
import 'package:easy_tv_live/util/log_util.dart';
import 'package:easy_tv_live/util/m3u_util.dart';
import 'package:easy_tv_live/widget/app_focusable.dart';
import 'package:easy_tv_live/widget/date_position_widget.dart';
import 'package:easy_tv_live/widget/live_glass.dart';
import 'package:easy_tv_live/widget/video_hold_bg.dart';
import 'package:easy_tv_live/widget/volume_brightness_widget.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:easy_tv_live/widget/app_loading.dart';
import 'package:video_player/video_player.dart';
import 'package:window_manager/window_manager.dart';

import 'generated/l10n.dart';

class TableVideoWidget extends StatefulWidget {
  final VideoPlayerController? controller;
  final GestureTapCallback? changeChannelSources;
  final String? toastString;
  final bool isLandscape;
  final bool isPlaying;

  /// 请求资源中（拉频道列表）/播放中缓冲：左上角小转圈。
  /// 未出首帧不转圈，由雪花占位图表达加载。
  final bool isRequesting;
  final bool isBuffering;
  final double aspectRatio;
  final bool drawerIsOpen;
  final GestureTapCallback onChangeSubSource;
  final GestureTapCallback onPreviousChannel;
  final GestureTapCallback onNextChannel;
  final GestureTapCallback onSwitchSource;

  /// 竖屏源全屏切换（手机竖屏）：非空时右下按钮走此回调
  /// 进/出竖屏全屏，不再旋转横屏把竖屏画面塞进横框。
  final VoidCallback? onToggleFullscreen;
  final bool isFullscreen;
  const TableVideoWidget({
    super.key,
    required this.controller,
    required this.isPlaying,
    this.isRequesting = false,
    this.isBuffering = false,
    required this.aspectRatio,
    required this.drawerIsOpen,
    required this.onChangeSubSource,
    required this.onPreviousChannel,
    required this.onNextChannel,
    required this.onSwitchSource,
    this.toastString,
    this.changeChannelSources,
    this.isLandscape = true,
    this.onToggleFullscreen,
    this.isFullscreen = false,
  });

  @override
  State<TableVideoWidget> createState() => _TableVideoWidgetState();
}

class _TableVideoWidgetState extends State<TableVideoWidget> {
  Window? _window;
  ListenerId? _windowListenerId;
  bool _isFullScreen = false;
  bool _isShowMenuBar = true;

  bool _isShowOpView = true;

  // Timer? _timer;
  @override
  void initState() {
    super.initState();
    if (!EnvUtil.isMobile) {
      _window = WindowManager.instance.getCurrent() ?? WindowManager.instance.getAll().firstOrNull;
      _window?.aspectRatio = widget.aspectRatio > 0 ? widget.aspectRatio : 16 / 9;
      _isFullScreen = _window?.isFullScreen ?? false;
      _windowListenerId = _window?.addListener((event) {
        switch (event) {
          case WindowResizedEvent(:final newSize):
            final show = newSize.toSize().width >= 600;
            if (show != _isShowOpView && mounted) {
              setState(() => _isShowOpView = show);
            }
          case WindowEnteredFullScreenEvent():
            if (mounted) setState(() => _isFullScreen = true);
          case WindowExitedFullScreenEvent():
            if (mounted) setState(() => _isFullScreen = false);
          default:
            break;
        }
      });
    }
  }

  @override
  void didUpdateWidget(TableVideoWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 桌面窗口比例跟随视频真实比例：竖屏源窗口收窄居中完整显示。
    if (!EnvUtil.isMobile && widget.aspectRatio > 0 && (widget.aspectRatio - oldWidget.aspectRatio).abs() > 0.001) {
      _window?.aspectRatio = widget.aspectRatio;
    }
  }

  @override
  void dispose() {
    if (_windowListenerId != null) {
      _window?.removeListener(_windowListenerId!);
    }
    super.dispose();
  }

  Future<void> _pushSettingPage(BuildContext context) async {
    unawaited(widget.controller?.pause().catchError((_) {}) ?? Future<void>.value());
    await M3uUtil.openAddSource(context);
    final isChange = await M3uUtil.isChangeChannelLink();
    if (isChange) {
      widget.onChangeSubSource.call();
    } else {
      unawaited(widget.controller?.play().catchError((_) {}) ?? Future<void>.value());
    }
  }

  void _pushChannelDrawer(BuildContext context) {
    // 抽屉打开时底部按钮栏保持可见（设计图同屏展示），不隐藏菜单。
    Scaffold.of(context).openDrawer();
  }

  void _nextChannel() {
    setState(() {
      _isShowMenuBar = false;
    });
    LogUtil.v('下一个：：：：');
    widget.onNextChannel();
  }

  void _previousChannel() {
    setState(() {
      _isShowMenuBar = false;
    });
    widget.onPreviousChannel();
  }

  void _toggleLine() {
    setState(() {
      _isShowMenuBar = false;
    });
    LogUtil.v('切换源：：：：');
    widget.onSwitchSource();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        InkWell(
          onTap: widget.isLandscape
              ? () {
                  _isShowMenuBar = !_isShowMenuBar;
                  setState(() {});
                }
              : null,
          onDoubleTap: () {
            if (widget.isPlaying) {
              unawaited(widget.controller?.pause().catchError((_) {}) ?? Future<void>.value());
            } else {
              unawaited(widget.controller?.play().catchError((_) {}) ?? Future<void>.value());
            }
          },
          onHover: (bool isHover) {
            // if (isHover) {
            //   _timer?.cancel();
            //   _timer = Timer(const Duration(seconds: 8), () {
            //   });
            // }
          },
          child: Container(
            alignment: Alignment.center,
            color: Colors.black,
            child: widget.controller?.value.isInitialized ?? false
                ? Stack(
                    alignment: Alignment.center,
                    children: [
                      AspectRatio(
                        aspectRatio: widget.aspectRatio,
                        child: SizedBox(width: double.infinity, child: VideoPlayer(widget.controller!)),
                      ),
                      if (!widget.isPlaying && !widget.isBuffering && !widget.drawerIsOpen)
                        GestureDetector(
                          onTap: () {
                            unawaited(widget.controller?.play().catchError((_) {}) ?? Future<void>.value());
                          },
                          child: const Icon(Icons.play_circle_outline, color: Colors.white, size: 50),
                        ),
                    ],
                  )
                : VideoHoldBg(toastString: widget.drawerIsOpen ? '' : widget.toastString, animateSnow: !widget.drawerIsOpen),
          ),
        ),
        // 请求资源/播放中缓冲时左上角小转圈，结束即消失。
        if ((widget.isRequesting || widget.isBuffering) && !widget.drawerIsOpen)
          const Positioned(top: 20, left: 20, child: IgnorePointer(child: AppLoadingIndicator(size: 24))),
        if (_isShowOpView) ...[
          // 缓冲/请求中控制层常显：isPlaying 缓冲时仍为 true，
          // 不能只靠播放状态判断显隐，否则菜单收起后缓冲也看不到控制层。
          if (widget.drawerIsOpen || (widget.isLandscape && (_isShowMenuBar || widget.isBuffering || widget.isRequesting)))
            const DatePositionWidget(glass: true),
          if (widget.isLandscape)
            Builder(
              builder: (BuildContext context) {
                return Row(
                  children: [
                    Material(
                      color: Colors.transparent,
                      child: SizedBox(
                        width: 80,
                        height: MediaQuery.of(context).size.height,
                        child: Column(
                          children: [
                            Expanded(
                              child: InkWell(
                                onTap: () => _pushSettingPage(context),
                                child: Tooltip(
                                  message: S.current.openSettings,
                                  child: SizedBox(width: 80, height: MediaQuery.of(context).size.height),
                                ),
                              ),
                            ),
                            Expanded(
                              child: InkWell(
                                onTap: () => _pushChannelDrawer(context),
                                child: Tooltip(
                                  message: S.current.openChannelList,
                                  child: SizedBox(width: 80, height: MediaQuery.of(context).size.height),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    Expanded(child: const VolumeBrightnessWidget()),
                    Material(
                      color: Colors.transparent,
                      child: SizedBox(
                        width: 80,
                        height: MediaQuery.of(context).size.height,
                        child: Column(
                          children: [
                            Expanded(
                              child: Tooltip(
                                message: S.current.previousProgram,
                                child: InkWell(onTap: _previousChannel),
                              ),
                            ),
                            Expanded(
                              child: Tooltip(
                                message: S.current.tipChangeLine,
                                child: InkWell(onTap: _toggleLine),
                              ),
                            ),
                            Expanded(
                              child: Tooltip(
                                message: S.current.nextProgram,
                                child: InkWell(onTap: _nextChannel),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          if (widget.isLandscape)
            AnimatedPositioned(
              right: 28,
              bottom: _isShowMenuBar || !widget.isPlaying || widget.drawerIsOpen || widget.isBuffering || widget.isRequesting ? 28 : -90,
              duration: const Duration(milliseconds: 260),
              curve: Curves.easeOutCubic,
              child: LiveGlassPanel(
                radius: 24,
                padding: const EdgeInsets.all(8),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _LiveBarButton(icon: Icons.list_alt, label: S.current.tipChannelList, onTap: () => _pushChannelDrawer(context)),
                    const SizedBox(width: 8),
                    _LiveBarButton(icon: Icons.alt_route, label: S.current.vodLine, onTap: () => widget.changeChannelSources?.call()),
                    const SizedBox(width: 8),
                    _LiveBarButton(icon: Icons.settings_outlined, label: S.current.settings, onTap: () => _pushSettingPage(context)),
                    const SizedBox(width: 8),
                    if (EnvUtil.isMobile)
                      _LiveBarButton(
                        icon: Icons.stay_current_portrait_outlined,
                        label: S.current.portrait,
                        onTap: () async {
                          SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
                        },
                      )
                    else
                      _LiveBarButton(
                        icon: _isFullScreen ? Icons.fullscreen_exit : Icons.fullscreen,
                        label: _isFullScreen ? S.current.vodExitFullScreen : S.current.fullScreen,
                        onTap: () {
                          LogUtil.v('isFullScreen:::::$_isFullScreen');
                          _window?.isFullScreen = !_isFullScreen;
                        },
                      ),
                  ],
                ),
              ),
            ),
          if (!widget.isLandscape)
            Positioned(
              right: 15,
              bottom: 15,
              child: IconButton(
                tooltip: widget.onToggleFullscreen != null
                    ? (widget.isFullscreen ? S.current.vodExitFullScreen : S.current.fullScreen)
                    : S.current.landscape,
                onPressed:
                    widget.onToggleFullscreen ??
                    () async {
                      SystemChrome.setPreferredOrientations([DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
                    },
                style: IconButton.styleFrom(backgroundColor: Colors.black45, iconSize: 20),
                icon: Icon(
                  widget.onToggleFullscreen != null
                      ? (widget.isFullscreen ? Icons.fullscreen_exit : Icons.fullscreen)
                      : Icons.screen_rotation,
                  color: Colors.white,
                ),
              ),
            ),
        ],
      ],
    );
  }
}

/// 底部毛玻璃按钮栏的胶囊按钮：icon + 文字，深色淡底；桌面悬停只放大上移，无边框无微光。
class _LiveBarButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  const _LiveBarButton({required this.icon, required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: label,
      child: AppFocusable(
        onSelect: onTap,
        // 按钮栏按钮实际圆角 16（非全胶囊），焦点框同圆角。
        focusRadius: 16,
        builder: (context, state, child) {
          final hovered = state.focused;
          return AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeOutCubic,
            transform: Matrix4.translationValues(0, hovered && !state.pressed && !EnvUtil.isTV() ? -2 : 0, 0)
              ..scaleByDouble(
                state.pressed ? 0.96 : (hovered && !EnvUtil.isTV() ? 1.04 : 1.0),
                state.pressed ? 0.96 : (hovered && !EnvUtil.isTV() ? 1.04 : 1.0),
                1,
                1,
              ),
            transformAlignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: hovered ? 0.14 : 0.08),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, color: Colors.white, size: 20),
                const SizedBox(width: 7),
                Text(
                  label,
                  style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w600),
                ),
              ],
            ),
          );
        },
        child: const SizedBox.shrink(),
      ),
    );
  }
}
