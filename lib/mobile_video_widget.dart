import 'dart:async';

import 'package:easy_tv_live/router_keys.dart';
import 'package:easy_tv_live/util/system_ui_util.dart';
import 'package:easy_tv_live/table_video_widget.dart';
import 'package:easy_tv_live/util/m3u_util.dart';
import 'package:easy_tv_live/widget/empty_page.dart';
import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart';

import 'generated/l10n.dart';

class MobileVideoWidget extends StatefulWidget {
  final VideoPlayerController? controller;
  final GestureTapCallback? changeChannelSources;
  final String? toastString;
  final bool isLandscape;
  final Widget drawChild;
  final bool isPlaying;
  final bool isRequesting;
  final bool isBuffering;
  final double aspectRatio;
  final GestureTapCallback onChangeSubSource;
  final GestureTapCallback onPreviousChannel;
  final GestureTapCallback onNextChannel;
  final GestureTapCallback onSwitchSource;

  const MobileVideoWidget({
    super.key,
    required this.controller,
    required this.drawChild,
    required this.isPlaying,
    this.isRequesting = false,
    this.isBuffering = false,
    required this.aspectRatio,
    // 数据源改变
    required this.onChangeSubSource,
    required this.onPreviousChannel,
    required this.onNextChannel,
    required this.onSwitchSource,
    this.toastString,
    // 线路切换
    this.changeChannelSources,
    this.isLandscape = true,
  });

  @override
  State<MobileVideoWidget> createState() => _MobileVideoWidgetState();
}

class _MobileVideoWidgetState extends State<MobileVideoWidget> {
  bool _portraitFullscreen = false;

  double get _aspect => widget.aspectRatio > 0 ? widget.aspectRatio : 16 / 9;
  bool get _isPortraitVideo => _aspect < 1;

  void _togglePortraitFullscreen() {
    setState(() => _portraitFullscreen = !_portraitFullscreen);
    SystemUiUtil.setImmersiveOverride(_portraitFullscreen);
  }

  @override
  void didUpdateWidget(MobileVideoWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 全屏中切到横屏源：退出竖屏全屏恢复列表布局，
    // 横屏源走原旋转横屏全屏，不回退。
    if (_portraitFullscreen && !_isPortraitVideo) {
      _portraitFullscreen = false;
      SystemUiUtil.setImmersiveOverride(false);
    }
  }

  @override
  void dispose() {
    if (_portraitFullscreen) SystemUiUtil.setImmersiveOverride(false);
    super.dispose();
  }

  TableVideoWidget _video({required bool fullscreen}) {
    return TableVideoWidget(
      controller: widget.controller,
      toastString: widget.toastString,
      isLandscape: false,
      aspectRatio: _aspect,
      isPlaying: widget.isPlaying,
      isRequesting: widget.isRequesting,
      isBuffering: widget.isBuffering,
      changeChannelSources: widget.changeChannelSources,
      onChangeSubSource: widget.onChangeSubSource,
      drawerIsOpen: false,
      onPreviousChannel: widget.onPreviousChannel,
      onNextChannel: widget.onNextChannel,
      onSwitchSource: widget.onSwitchSource,
      // 竖屏源右下按钮进/出竖屏全屏；横屏源保持旋转横屏。
      onToggleFullscreen: _isPortraitVideo ? _togglePortraitFullscreen : null,
      isFullscreen: fullscreen,
    );
  }

  @override
  Widget build(BuildContext context) {
    // 竖屏源全屏：隐藏顶栏与频道列表，画面按真实比例
    // 在全屏区域内完整显示（不拉伸、不裁切），控制按钮随行。
    if (_portraitFullscreen) {
      return Scaffold(backgroundColor: Colors.black, body: _video(fullscreen: true));
    }
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.black,
        centerTitle: true,
        title: Text(S.current.appName),
        actions: [
          IconButton(
            onPressed: () async {
              unawaited(widget.controller?.pause().catchError((_) {}) ?? Future<void>.value());
              await Navigator.of(context).pushNamed(RouterKeys.setting);
              // 扫一扫/添加订阅已迁移到设置页，返回时检查订阅是否变化
              final isChange = await M3uUtil.isChangeChannelLink();
              if (isChange) {
                widget.onChangeSubSource.call();
              } else {
                unawaited(widget.controller?.play().catchError((_) {}) ?? Future<void>.value());
              }
            },
            icon: const Icon(Icons.settings_outlined),
          ),
        ],
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          // 按视频真实比例定高：横屏源满宽，竖屏/方形源
          // 高度封顶保留频道列表，居中完整显示不塞 16:9 框。
          final maxVideoHeight = constraints.maxHeight * 0.72;
          var videoWidth = constraints.maxWidth;
          var videoHeight = videoWidth / _aspect;
          if (videoHeight > maxVideoHeight) {
            videoHeight = maxVideoHeight;
            videoWidth = videoHeight * _aspect;
          }
          return Column(
            children: [
              Container(
                color: Colors.black,
                alignment: Alignment.center,
                child: SizedBox(width: videoWidth, height: videoHeight, child: _video(fullscreen: false)),
              ),
              Flexible(
                child: widget.toastString == 'UNKNOWN'
                    ? EmptyPage(
                        onRefresh: widget.onChangeSubSource,
                        onOpenSubscriptionManagement: () async {
                          unawaited(widget.controller?.pause().catchError((_) {}) ?? Future<void>.value());
                          await M3uUtil.openAddSource(context, openSubscriptionManagement: true);
                          if (!mounted) return;
                          // 返回时检查订阅是否变化，变了才重拉，没变恢复播放。
                          final isChange = await M3uUtil.isChangeChannelLink();
                          if (isChange) {
                            widget.onChangeSubSource.call();
                          } else {
                            unawaited(widget.controller?.play().catchError((_) {}) ?? Future<void>.value());
                          }
                        },
                      )
                    : widget.drawChild,
              ),
            ],
          );
        },
      ),
    );
  }
}
