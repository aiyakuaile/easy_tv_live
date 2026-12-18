import 'dart:async';

import 'package:easy_tv_live/setting/reward_page.dart';
import 'package:easy_tv_live/util/env_util.dart';
import 'package:easy_tv_live/util/http_util.dart';
import 'package:material_ui/material_ui.dart';

/// TV 赞赏页：与横屏/竖屏同一张卡片，名单自动滚动，
/// 遥控聚焦行时暂停自动滚动，停手 3 秒后恢复。
class TvAppreciatePage extends StatefulWidget {
  const TvAppreciatePage({super.key});

  @override
  State<TvAppreciatePage> createState() => _TvAppreciatePageState();
}

class _TvAppreciatePageState extends State<TvAppreciatePage> {
  String rewardText = '';
  final _scrollController = ScrollController();
  Timer? _autoScrollTimer;
  Timer? _resumeScrollTimer;
  bool _isUserScrolling = false;

  @override
  void initState() {
    _loadReward();
    Future.delayed(const Duration(seconds: 3), () {
      if (mounted) _startAutoScroll();
    });
    super.initState();
  }

  @override
  void dispose() {
    _autoScrollTimer?.cancel();
    _resumeScrollTimer?.cancel();
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _loadReward() async {
    final res = await HttpUtil().getRequest(EnvUtil.rewardLink(), isShowLoading: false);
    if (mounted && res != null && res != '') {
      setState(() {
        rewardText = res.toString();
      });
    }
  }

  void _startAutoScroll() {
    _autoScrollTimer?.cancel();
    _autoScrollTimer = Timer.periodic(const Duration(milliseconds: 50), (timer) {
      if (!mounted || rewardText.isEmpty || _isUserScrolling) return;
      if (!_scrollController.hasClients) return;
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

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: NotificationListener<ScrollNotification>(
        onNotification: (notification) {
          if (notification is UserScrollNotification) _handleManualScroll();
          return false;
        },
        child: DonateCard(rewardText: rewardText, listController: _scrollController),
      ),
    );
  }
}
