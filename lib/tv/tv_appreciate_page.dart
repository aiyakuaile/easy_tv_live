import 'package:easy_tv_live/setting/reward_page.dart';
import 'package:easy_tv_live/util/env_util.dart';
import 'package:easy_tv_live/util/http_util.dart';
import 'package:material_ui/material_ui.dart';

import '../generated/l10n.dart';

/// TV 赞赏页：左边赞赏码图片，右边赞赏名单自动滚动，
/// 底部上下按钮可遥控聚焦手动滚动，停手 3 秒后恢复自动滚动。
class TvAppreciatePage extends StatefulWidget {
  const TvAppreciatePage({super.key});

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
    return Scaffold(
      backgroundColor: const Color(0xFF1E2022),
      appBar: AppBar(leading: const SizedBox.shrink(), title: Text(S.current.wechatRewardTitle), backgroundColor: const Color(0xFF1E2022)),
      body: RewardLandscapeView(rewardText: rewardText),
    );
  }
}
