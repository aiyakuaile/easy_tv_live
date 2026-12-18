import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../generated/l10n.dart';
import '../util/app_theme.dart';
import '../util/env_util.dart';
import '../util/http_util.dart';

/// 赞赏页视觉与设置页统一：黑底、深色玻璃面板、主题色细描边微光。
const _panelRadius = 20.0;

/// 名单卡片：深色玻璃渐变 + 主题色细描边 + 微光阴影。
BoxDecoration _panelDecoration() {
  return BoxDecoration(
    gradient: const LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFF1B1F27), Color(0xFF12151B)],
    ),
    borderRadius: BorderRadius.circular(_panelRadius),
    border: Border.all(color: AppTheme.accent.withValues(alpha: 0.32)),
    boxShadow: [BoxShadow(color: AppTheme.accent.withValues(alpha: 0.12), blurRadius: 26, spreadRadius: -8)],
  );
}

/// 名单行：解析「名字 金额元」为名字左、金额右；其余行作说明文字。
class _RewardList extends StatelessWidget {
  final String rewardText;
  const _RewardList({required this.rewardText});

  static final _donorPattern = RegExp(r'^(.+?)\s+(\d+(?:\.\d+)?)\s*元$');

  @override
  Widget build(BuildContext context) {
    final children = <Widget>[];
    for (final rawLine in rewardText.split('\n')) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;
      final match = _donorPattern.firstMatch(line);
      if (match == null) {
        children.add(
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Text(line, style: const TextStyle(fontSize: 12.5, height: 1.5, color: Colors.white38)),
          ),
        );
      } else {
        final amount = double.parse(match.group(2)!);
        final amountText = amount == amount.roundToDouble() ? amount.toInt().toString() : amount.toString();
        children.add(
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 7),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    match.group(1)!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500, color: Colors.white70),
                  ),
                ),
                const SizedBox(width: 16),
                Text(
                  '¥ $amountText',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: AppTheme.accent),
                ),
              ],
            ),
          ),
        );
      }
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children);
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
          Text(S.current.setDonateWechatTip, style: const TextStyle(fontSize: 15, height: 1.45, color: Colors.white70)),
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
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 16),
            decoration: _panelDecoration(),
            child: _RewardList(rewardText: rewardText),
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
                decoration: _panelDecoration(),
                padding: const EdgeInsets.fromLTRB(22, 18, 22, 14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      S.current.rewardList,
                      style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: Colors.white),
                    ),
                    const SizedBox(height: 6),
                    Container(
                      width: 24,
                      height: 3,
                      decoration: BoxDecoration(color: AppTheme.accent, borderRadius: BorderRadius.circular(2)),
                    ),
                    const SizedBox(height: 12),
                    Divider(height: 1, color: Colors.white.withValues(alpha: 0.08)),
                    Expanded(
                      child: SingleChildScrollView(
                        controller: _scrollController,
                        padding: const EdgeInsets.only(top: 8),
                        child: _RewardList(rewardText: widget.rewardText),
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
