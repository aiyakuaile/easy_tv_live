import 'package:easy_tv_live/util/env_util.dart';
import 'package:easy_tv_live/util/log_util.dart';
import 'package:easy_tv_live/util/m3u_util.dart';
import 'package:easy_tv_live/widget/date_position_widget.dart';
import 'package:easy_tv_live/widget/video_hold_bg.dart';
import 'package:easy_tv_live/widget/volume_brightness_widget.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_spinkit/flutter_spinkit.dart';
import 'package:video_player/video_player.dart';
import 'package:window_manager/window_manager.dart';

import 'generated/l10n.dart';

class TableVideoWidget extends StatefulWidget {
  final VideoPlayerController? controller;
  final GestureTapCallback? changeChannelSources;
  final String? toastString;
  final bool isLandscape;
  final bool isBuffering;
  final bool isPlaying;
  final double aspectRatio;
  final bool drawerIsOpen;
  final GestureTapCallback onChangeSubSource;
  final GestureTapCallback onPreviousChannel;
  final GestureTapCallback onNextChannel;
  final GestureTapCallback onSwitchSource;
  const TableVideoWidget({
    super.key,
    required this.controller,
    required this.isBuffering,
    required this.isPlaying,
    required this.aspectRatio,
    required this.drawerIsOpen,
    required this.onChangeSubSource,
    required this.onPreviousChannel,
    required this.onNextChannel,
    required this.onSwitchSource,
    this.toastString,
    this.changeChannelSources,
    this.isLandscape = true,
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
      _window?.aspectRatio = 16 / 9;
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
  void dispose() {
    if (_windowListenerId != null) {
      _window?.removeListener(_windowListenerId!);
    }
    super.dispose();
  }

  Future<void> _pushSettingPage(BuildContext context) async {
    widget.controller?.pause();
    await M3uUtil.openAddSource(context);
    final isChange = await M3uUtil.isChangeChannelLink();
    if (isChange) {
      widget.onChangeSubSource.call();
    } else {
      widget.controller?.play();
    }
  }

  void _pushChannelDrawer(BuildContext context) {
    setState(() {
      _isShowMenuBar = false;
    });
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
              widget.controller?.pause();
            } else {
              widget.controller?.play();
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
                      if (!widget.isPlaying && !widget.drawerIsOpen)
                        GestureDetector(
                          onTap: () {
                            widget.controller?.play();
                          },
                          child: const Icon(Icons.play_circle_outline, color: Colors.white, size: 50),
                        ),
                      if (widget.isBuffering && !widget.drawerIsOpen) const SpinKitSpinningLines(color: Colors.white),
                    ],
                  )
                : VideoHoldBg(toastString: widget.drawerIsOpen ? '' : widget.toastString),
          ),
        ),
        if (_isShowOpView) ...[
          if (widget.drawerIsOpen || (!widget.drawerIsOpen && _isShowMenuBar && widget.isLandscape)) const DatePositionWidget(),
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
          if (widget.isLandscape && !widget.drawerIsOpen)
            AnimatedPositioned(
              left: 0,
              right: 0,
              bottom: _isShowMenuBar || !widget.isPlaying ? 20 : -50,
              duration: const Duration(milliseconds: 100),
              child: Container(
                height: 50,
                padding: const EdgeInsets.symmetric(horizontal: 15),
                child: Row(
                  children: [
                    const Spacer(),
                    IconButton(
                      tooltip: S.current.openSettings,
                      style: IconButton.styleFrom(
                        backgroundColor: Colors.black87,
                        side: const BorderSide(color: Colors.white),
                      ),
                      icon: const Icon(Icons.settings, color: Colors.white),
                      onPressed: () async {
                        widget.controller?.pause();
                        await M3uUtil.openAddSource(context);
                        final isChange = await M3uUtil.isChangeChannelLink();
                        if (isChange) {
                          widget.onChangeSubSource.call();
                        } else {
                          widget.controller?.play();
                        }
                      },
                    ),
                    const SizedBox(width: 12),
                    IconButton(
                      tooltip: S.current.tipChannelList,
                      style: IconButton.styleFrom(
                        backgroundColor: Colors.black87,
                        side: const BorderSide(color: Colors.white),
                      ),
                      icon: const Icon(Icons.list_alt, color: Colors.white),
                      onPressed: () {
                        setState(() {
                          _isShowMenuBar = false;
                        });
                        Scaffold.of(context).openDrawer();
                      },
                    ),
                    const SizedBox(width: 12),
                    IconButton(
                      tooltip: S.current.tipChangeLine,
                      style: IconButton.styleFrom(
                        backgroundColor: Colors.black87,
                        side: const BorderSide(color: Colors.white),
                      ),
                      icon: const Icon(Icons.legend_toggle, color: Colors.white),
                      onPressed: () {
                        setState(() {
                          _isShowMenuBar = false;
                        });
                        widget.changeChannelSources?.call();
                      },
                    ),
                    if (EnvUtil.isMobile) const SizedBox(width: 12),
                    if (EnvUtil.isMobile)
                      IconButton(
                        tooltip: S.current.portrait,
                        onPressed: () async {
                          SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
                        },
                        style: IconButton.styleFrom(
                          backgroundColor: Colors.black87,
                          side: const BorderSide(color: Colors.white),
                        ),
                        icon: const Icon(Icons.screen_rotation, color: Colors.white),
                      ),
                    if (!EnvUtil.isMobile) const SizedBox(width: 12),
                    if (!EnvUtil.isMobile)
                      IconButton(
                        tooltip: S.current.fullScreen,
                        onPressed: () {
                          LogUtil.v('isFullScreen:::::$_isFullScreen');
                          _window?.isFullScreen = !_isFullScreen;
                        },
                        style: IconButton.styleFrom(
                          backgroundColor: Colors.black87,
                          side: const BorderSide(color: Colors.white),
                        ),
                        icon: Icon(_isFullScreen ? Icons.close_fullscreen : Icons.fit_screen_outlined, color: Colors.white),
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
                tooltip: S.current.landscape,
                onPressed: () async {
                  SystemChrome.setPreferredOrientations([DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
                },
                style: IconButton.styleFrom(backgroundColor: Colors.black45, iconSize: 20),
                icon: const Icon(Icons.screen_rotation, color: Colors.white),
              ),
            ),
        ],
      ],
    );
  }
}
