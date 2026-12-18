import 'dart:math';

import 'package:easy_tv_live/entity/play_channel_list_model.dart';
import 'package:easy_tv_live/widget/channel_list_panel.dart';
import 'package:material_ui/material_ui.dart';

/// 电视频道抽屉：三列面板 + dpad 遥控导航，打开落在正在播放的频道。
class TVChannelDrawerPage extends StatelessWidget {
  final PlayChannelListModel? channelListModel;
  final Function(Channel? newChannel)? onTapChannel;

  const TVChannelDrawerPage({super.key, this.channelListModel, this.onTapChannel});

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    // 720p 档保底 520，1080p 约 704，大屏封顶 760 不遮满屏。
    final drawWidth = (size.width * 0.55).clamp(520.0, 760.0);
    return Container(
      padding: EdgeInsets.only(left: MediaQuery.paddingOf(context).left),
      width: min(drawWidth, size.width),
      decoration: const BoxDecoration(gradient: LinearGradient(colors: [Colors.black, Colors.black87, Colors.transparent])),
      child: ChannelListPanel(channelListModel: channelListModel, onTapChannel: onTapChannel, autofocusPlaying: true),
    );
  }
}
