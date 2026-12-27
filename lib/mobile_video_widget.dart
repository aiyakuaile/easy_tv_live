import 'dart:async';
import 'dart:math';

import 'package:easy_tv_live/router_keys.dart';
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
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.black,
        centerTitle: true,
        title: Text(S.current.appName),
        actions: [
          IconButton(
            onPressed: () async {
              // if (!EnvUtil.isMobile) {
              // }
              unawaited(widget.controller?.pause().catchError((_) {}) ?? Future<void>.value());
              await Navigator.of(context).pushNamed(RouterKeys.setting);
              // 扫一扫/添加订阅已迁移到设置页，返回时检查订阅是否变化
              final isChange = await M3uUtil.isChangeChannelLink();
              if (isChange) {
                widget.onChangeSubSource.call();
              } else {
                unawaited(widget.controller?.play().catchError((_) {}) ?? Future<void>.value());
              }
              // if (!EnvUtil.isMobile) {
              // }
            },
            icon: const Icon(Icons.settings_outlined),
          ),
        ],
      ),
      body: Column(
        children: [
          AspectRatio(
            aspectRatio: max(widget.aspectRatio, 16 / 9),
            child: TableVideoWidget(
              controller: widget.controller,
              toastString: widget.toastString,
              isLandscape: false,
              aspectRatio: max(widget.aspectRatio, 16 / 9),
              isPlaying: widget.isPlaying,
              isRequesting: widget.isRequesting,
              isBuffering: widget.isBuffering,
              changeChannelSources: widget.changeChannelSources,
              onChangeSubSource: widget.onChangeSubSource,
              drawerIsOpen: false,
              onPreviousChannel: widget.onPreviousChannel,
              onNextChannel: widget.onNextChannel,
              onSwitchSource: widget.onSwitchSource,
            ),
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
      ),
    );
  }
}
