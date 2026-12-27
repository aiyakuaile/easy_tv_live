import 'dart:math';

import 'package:easy_tv_live/entity/play_channel_list_model.dart';
import 'package:easy_tv_live/widget/channel_list_panel.dart';
import 'package:easy_tv_live/widget/live_glass.dart';
import 'package:material_ui/material_ui.dart';

/// 电视频道抽屉：浮动毛玻璃面板（与非 TV 横屏同风格）+ dpad 遥控导航，
/// 打开落在正在播放的频道。两栏常驻，宽屏且节目单有数据时展开三栏，
/// 无节目单不占空宽。
class TVChannelDrawerPage extends StatefulWidget {
  final PlayChannelListModel? channelListModel;
  final Function(Channel? newChannel)? onTapChannel;

  /// 抽屉每次打开递增，面板据此定位正在播放的分组/频道。
  final int revealEpoch;

  const TVChannelDrawerPage({super.key, this.channelListModel, this.onTapChannel, this.revealEpoch = 0});

  @override
  State<TVChannelDrawerPage> createState() => _TVChannelDrawerPageState();
}

class _TVChannelDrawerPageState extends State<TVChannelDrawerPage> {
  bool _showEpg = false;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    const margin = 28.0;
    // 两栏 560–640，三栏封顶 1060：分组/频道/节目名都要留够文字宽度。
    final twoColumnWidth = (size.width * 0.46).clamp(560.0, 640.0);
    final threeColumnWidth = min(1060.0, size.width * 0.74);
    final panelWidth = _showEpg && size.width >= 960 ? threeColumnWidth : twoColumnWidth;
    final width = min(panelWidth, size.width - margin * 2);
    return Container(
      width: width + margin,
      padding: const EdgeInsets.fromLTRB(margin, margin, 0, margin),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOutCubic,
        width: width,
        child: LiveGlassPanel(
          radius: 28,
          child: ChannelListPanel(
            channelListModel: widget.channelListModel,
            onTapChannel: widget.onTapChannel,
            autofocusPlaying: true,
            glassStyle: true,
            revealEpoch: widget.revealEpoch,
            onEpgVisibilityChanged: (visible) {
              if (visible != _showEpg && mounted) {
                setState(() => _showEpg = visible);
              }
            },
          ),
        ),
      ),
    );
  }
}
