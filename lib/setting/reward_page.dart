import 'dart:async';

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
    final size = MediaQuery.sizeOf(context);
    final landscape = size.width > size.height;
    return Scaffold(
      appBar: AppBar(automaticallyImplyLeading: !widget.embedded, title: Text(S.current.setDonateList)),
      body: landscape
          ? RewardLandscapeView(rewardText: rewardText)
          : SingleChildScrollView(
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

/// 横屏 / TV 赞赏布局：左边赞赏码图片，右边赞赏名单自动滚动。
class RewardLandscapeView extends StatefulWidget {
  final String rewardText;
  const RewardLandscapeView({super.key, required this.rewardText});

  @override
  State<RewardLandscapeView> createState() => _RewardLandscapeViewState();
}

class _RewardLandscapeViewState extends State<RewardLandscapeView> {
  final _scrollController = ScrollController();
  Timer? _autoScrollTimer;
  Timer? _resumeScrollTimer;
  bool _isUserScrolling = false;

  @override
  void initState() {
    super.initState();
    Future.delayed(const Duration(seconds: 3), () {
      if (mounted) _startAutoScroll();
    });
  }

  @override
  void dispose() {
    _autoScrollTimer?.cancel();
    _resumeScrollTimer?.cancel();
    _scrollController.dispose();
    super.dispose();
  }

  void _startAutoScroll() {
    _autoScrollTimer?.cancel();
    _autoScrollTimer = Timer.periodic(const Duration(milliseconds: 50), (timer) {
      if (!mounted || widget.rewardText.isEmpty || _isUserScrolling) return;
      if (_scrollController.hasClients) {
        final maxScroll = _scrollController.position.maxScrollExtent;
        final currentScroll = _scrollController.offset;
        if (currentScroll >= maxScroll) {
          _autoScrollTimer?.cancel();
          _scrollController.jumpTo(0);
          Future.delayed(const Duration(seconds: 3), () {
            if (mounted && !_isUserScrolling) _startAutoScroll();
          });
        } else {
          _scrollController.jumpTo(currentScroll + 1.0);
        }
      }
    });
  }

  void _handleManualScroll() {
    _isUserScrolling = true;
    _autoScrollTimer?.cancel();
    _resumeScrollTimer?.cancel();
    _resumeScrollTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) {
        setState(() {
          _isUserScrolling = false;
          _startAutoScroll();
        });
      }
    });
  }

  void _scrollBy(double delta) {
    if (!_scrollController.hasClients) return;
    _handleManualScroll();
    final target = (_scrollController.offset + delta).clamp(0.0, _scrollController.position.maxScrollExtent);
    _scrollController.animateTo(target, duration: const Duration(milliseconds: 300), curve: Curves.linear);
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(child: Image.asset('assets/images/appreciate.png', fit: BoxFit.contain)),
        Expanded(
          child: Container(
            color: Theme.of(context).cardColor,
            child: Column(
              children: [
                const SizedBox(height: 10.0),
                Text(S.current.rewardList, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
                const Divider(),
                Expanded(
                  child: SingleChildScrollView(
                    controller: _scrollController,
                    child: Text(widget.rewardText, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500)),
                  ),
                ),
                Row(
                  children: [
                    Expanded(
                      child: IconButton(onPressed: () => _scrollBy(-100), icon: const Icon(Icons.keyboard_arrow_up)),
                    ),
                    Expanded(
                      child: IconButton(onPressed: () => _scrollBy(100), icon: const Icon(Icons.keyboard_arrow_down)),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
