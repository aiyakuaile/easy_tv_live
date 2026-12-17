import 'dart:math';

import 'package:easy_tv_live/entity/play_channel_list_model.dart';
import 'package:easy_tv_live/util/env_util.dart';
import 'package:easy_tv_live/widget/channel_list_panel.dart';
import 'package:material_ui/material_ui.dart';

/// 手机/平板频道列表（竖屏在视频下方，横屏为抽屉）。
/// 与 TV 共用三列面板，触屏点击与键盘/遥控焦点导航都支持。
class ChannelDrawerPage extends StatelessWidget {
  final PlayChannelListModel? channelListModel;
  final bool isLandscape;
  final Function(Channel? newChannel)? onTapChannel;

  const ChannelDrawerPage({super.key, required this.channelListModel, required this.onTapChannel, this.isLandscape = true});

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final drawWidth = max(size.width * 0.55 + MediaQuery.paddingOf(context).left, 360.0);
    return Container(
      padding: EdgeInsets.only(left: MediaQuery.paddingOf(context).left),
      width: isLandscape ? min(drawWidth, size.width) : size.width,
      decoration: const BoxDecoration(gradient: LinearGradient(colors: [Colors.black, Colors.black87, Colors.transparent])),
      child: ChannelListPanel(channelListModel: channelListModel, onTapChannel: onTapChannel, autofocusPlaying: EnvUtil.isTV()),
    );
  }
}
