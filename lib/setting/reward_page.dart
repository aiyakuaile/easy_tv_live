import 'package:material_ui/material_ui.dart';

import '../generated/l10n.dart';
import '../util/env_util.dart';
import '../util/http_util.dart';

class RewardPage extends StatefulWidget {
  /// 内嵌在横屏设置右栏时为 true：不显示返回键，标题栏作内容区头。
  final bool embedded;
  const RewardPage({super.key, this.embedded = false});

  @override
  State<RewardPage> createState() => _RewardPageState();
}

class _RewardPageState extends State<RewardPage> {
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
      appBar: AppBar(automaticallyImplyLeading: !widget.embedded, title: Text(S.current.setDonateList)),
      body: SingleChildScrollView(
        padding: const EdgeInsets.only(left: 20, right: 20, bottom: 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(S.current.setDonateWechatTip),
            const Divider(),
            Image.asset('assets/images/appreciate.png'),
            const SizedBox(height: 20),
            Text(S.current.setDonateThanks, style: const TextStyle(fontSize: 17)),
            Text(S.current.setDonateMissingTip, style: const TextStyle(fontSize: 10)),
            const Divider(),
            Text(rewardText, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500, height: 2.0)),
          ],
        ),
      ),
    );
  }
}
