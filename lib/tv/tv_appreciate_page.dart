import 'package:easy_tv_live/setting/reward_page.dart';
import 'package:easy_tv_live/util/env_util.dart';
import 'package:easy_tv_live/util/http_util.dart';
import 'package:material_ui/material_ui.dart';

import '../generated/l10n.dart';
import '../setting/setting_pane_style.dart';

/// TV 赞赏页：左边赞赏码图片，右边赞赏名单自动滚动，
/// 底部上下按钮可遥控聚焦手动滚动，停手 3 秒后恢复自动滚动。
class TvAppreciatePage extends StatefulWidget {
  /// 内嵌在横屏设置右栏时为 true：不用竖屏标题栏，
  /// 只出分组页同款小标题头 + 平铺内容。
  final bool embedded;
  const TvAppreciatePage({super.key, this.embedded = false});

  @override
  State<TvAppreciatePage> createState() => _TvAppreciatePageState();
}

class _TvAppreciatePageState extends State<TvAppreciatePage> {
  String rewardText = '';

  @override
  void initState() {
    _loadReward();
    super.initState();
  }

  Future<void> _loadReward() async {
    final res = await HttpUtil().getRequest(EnvUtil.rewardLink(), isShowLoading: false);
    if (mounted && res != null && res != '') {
      setState(() {
        rewardText = res.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.embedded) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SettingPaneHeader(title: S.current.setDonateList),
          Expanded(child: RewardLandscapeView(rewardText: rewardText, embedded: true)),
        ],
      );
    }
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(leading: const SizedBox.shrink(), title: Text(S.current.wechatRewardTitle), backgroundColor: Colors.black),
      body: RewardLandscapeView(rewardText: rewardText),
    );
  }
}
