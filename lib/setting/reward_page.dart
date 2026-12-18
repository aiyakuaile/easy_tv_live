import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../generated/l10n.dart';
import '../util/app_theme.dart';
import '../util/env_util.dart';
import '../util/http_util.dart';

/// 赞赏页视觉与设置页统一：黑底、#161A20 圆角面板、主题色图标徽标与点缀。
const _panelColor = Color(0xFF161A20);
const _panelRadius = 18.0;

/// 主题色图标徽标（与设置页行图标同规格：40×40、圆角 12、主题色淡底）。
class _HeartBadge extends StatelessWidget {
  const _HeartBadge();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(color: AppTheme.accent.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(12)),
      child: Icon(Icons.favorite_border, size: 22, color: AppTheme.accent),
    );
  }
}

/// 赞赏码图：圆角收边 + 细描边 + 主题色微光，不再整幅白图贴边。
class _AppreciateImage extends StatelessWidget {
  const _AppreciateImage();

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(_panelRadius),
        border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
        boxShadow: [BoxShadow(color: AppTheme.accent.withValues(alpha: 0.16), blurRadius: 28, spreadRadius: -6)],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(_panelRadius),
        child: Image.asset('assets/images/appreciate.png', fit: BoxFit.contain),
      ),
    );
  }
}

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
      backgroundColor: Colors.black,
      appBar: AppBar(
        automaticallyImplyLeading: !widget.embedded,
        backgroundColor: Colors.black,
        surfaceTintColor: Colors.transparent,
        title: Text(S.current.setDonateList),
      ),
      body: landscape ? RewardLandscapeView(rewardText: rewardText) : _buildPortrait(),
    );
  }

  /// 竖屏保持原结构：提示 → 赞赏码 → 鸣谢 → 名单，仅换视觉语言。
  Widget _buildPortrait() {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const _HeartBadge(),
              const SizedBox(width: 12),
              Expanded(
                child: Text(S.current.setDonateWechatTip, style: const TextStyle(fontSize: 15, height: 1.45, color: Colors.white70)),
              ),
            ],
          ),
          const SizedBox(height: 18),
          const _AppreciateImage(),
          const SizedBox(height: 22),
          Text(
            S.current.setDonateThanks,
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: Colors.white),
          ),
          const SizedBox(height: 6),
          Text(S.current.setDonateMissingTip, style: const TextStyle(fontSize: 12, height: 1.45, color: Colors.white38)),
          const SizedBox(height: 18),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
            decoration: BoxDecoration(color: _panelColor, borderRadius: BorderRadius.circular(_panelRadius)),
            child: Text(
              rewardText,
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500, height: 1.95, color: Colors.white70),
            ),
          ),
        ],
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

  Widget _scrollButton(IconData icon, double delta) {
    return Expanded(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: IconButton(
          onPressed: () => _scrollBy(delta),
          icon: Icon(icon, size: 26),
          color: Colors.white70,
          focusColor: AppTheme.accent.withValues(alpha: 0.22),
          hoverColor: AppTheme.accent.withValues(alpha: 0.14),
          style: IconButton.styleFrom(
            backgroundColor: Colors.white.withValues(alpha: 0.05),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // 黑底 + 主题深档色微光，与设置页氛围一致；内嵌右栏时同样成立。
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: RadialGradient(
          center: const Alignment(-0.7, -0.9),
          radius: 1.4,
          colors: [AppTheme.deep.withValues(alpha: 0.28), Colors.black],
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 16, 24, 20),
        child: Row(
          children: [
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  // 赞赏码方形适中居中，不再整栏铺满白图。
                  final side = math.min(constraints.maxWidth, constraints.maxHeight);
                  return Center(
                    child: SizedBox(width: side, height: side, child: const _AppreciateImage()),
                  );
                },
              ),
            ),
            const SizedBox(width: 24),
            Expanded(
              child: Container(
                decoration: BoxDecoration(color: _panelColor, borderRadius: BorderRadius.circular(_panelRadius)),
                padding: const EdgeInsets.fromLTRB(20, 18, 20, 14),
                child: Column(
                  children: [
                    Row(
                      children: [
                        const _HeartBadge(),
                        const SizedBox(width: 12),
                        Text(
                          S.current.rewardList,
                          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: Colors.white),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    Divider(height: 1, color: Colors.white.withValues(alpha: 0.08)),
                    Expanded(
                      child: SingleChildScrollView(
                        controller: _scrollController,
                        padding: const EdgeInsets.only(top: 14),
                        child: Text(
                          widget.rewardText,
                          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500, height: 1.9, color: Colors.white70),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(children: [_scrollButton(Icons.keyboard_arrow_up, -100), _scrollButton(Icons.keyboard_arrow_down, 100)]),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
