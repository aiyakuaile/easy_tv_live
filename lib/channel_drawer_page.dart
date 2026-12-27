import 'dart:math';

import 'package:easy_tv_live/entity/play_channel_list_model.dart';
import 'package:easy_tv_live/util/env_util.dart';
import 'package:easy_tv_live/widget/channel_list_panel.dart';
import 'package:easy_tv_live/widget/live_glass.dart';
import 'package:material_ui/material_ui.dart';

/// 手机/平板频道列表（竖屏在视频下方，横屏为抽屉）。
/// 与 TV 共用三列面板，触屏点击与键盘/遥控焦点导航都支持。
/// 横屏为浮动毛玻璃面板：两栏 600 宽，宽屏且有节目单时展开三栏。
class ChannelDrawerPage extends StatefulWidget {
  final PlayChannelListModel? channelListModel;
  final bool isLandscape;
  final Function(Channel? newChannel)? onTapChannel;

  /// 横屏抽屉每次打开递增，面板据此定位正在播放的分组/频道。
  final int revealEpoch;

  const ChannelDrawerPage({
    super.key,
    required this.channelListModel,
    required this.onTapChannel,
    this.isLandscape = true,
    this.revealEpoch = 0,
  });

  @override
  State<ChannelDrawerPage> createState() => _ChannelDrawerPageState();
}

class _ChannelDrawerPageState extends State<ChannelDrawerPage> {
  bool _showEpg = false;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    if (!widget.isLandscape) {
      final leftInset = MediaQuery.paddingOf(context).left;
      return Container(
        padding: EdgeInsets.only(left: leftInset),
        width: size.width,
        decoration: const BoxDecoration(gradient: LinearGradient(colors: [Colors.black, Colors.black87, Colors.transparent])),
        child: ChannelListPanel(
          channelListModel: widget.channelListModel,
          onTapChannel: widget.onTapChannel,
          autofocusPlaying: EnvUtil.isTV(),
        ),
      );
    }
    // 横屏浮动面板：四周留边距，横屏纯沉浸不避安全区。
    // 两栏小屏保底 360、封顶 600；宽屏（≥960）且节目单有数据时
    // 展开到 980 三栏，无节目单不占空宽，文字宽度优先。
    final margin = size.width < 700 || size.height < 430 ? 16.0 : 28.0;
    final twoColumnWidth = (size.width * 0.58).clamp(360.0, 600.0);
    final threeColumnWidth = min(980.0, size.width * 0.78);
    final panelWidth = _showEpg && size.width >= 960 ? threeColumnWidth : twoColumnWidth;
    final width = min(panelWidth, size.width - margin * 2);
    return Container(
      width: width + margin,
      padding: EdgeInsets.fromLTRB(margin, margin, 0, margin),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOutCubic,
        width: width,
        child: LiveGlassPanel(
          radius: 28,
          child: ChannelListPanel(
            channelListModel: widget.channelListModel,
            onTapChannel: widget.onTapChannel,
            autofocusPlaying: EnvUtil.isTV(),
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
