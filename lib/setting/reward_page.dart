import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../generated/l10n.dart';
import '../util/app_theme.dart';
import '../util/env_util.dart';
import '../util/http_util.dart';
import 'setting_pane_style.dart';
import '../widget/app_focusable.dart';

/// 赞赏页视觉与设置页统一：黑底、深色玻璃面板、主题色细描边微光。
const _panelRadius = 20.0;

/// 名单卡片：深色玻璃渐变 + 主题色细描边 + 微光阴影。
BoxDecoration _panelDecoration() {
  return BoxDecoration(
    gradient: const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [Color(0xFF1B1F27), Color(0xFF12151B)]),
    borderRadius: BorderRadius.circular(_panelRadius),
    border: Border.all(color: AppTheme.accent.withValues(alpha: 0.32)),
    boxShadow: [BoxShadow(color: AppTheme.accent.withValues(alpha: 0.12), blurRadius: 26, spreadRadius: -8)],
  );
}

/// 名单行：解析「名字 金额元」只展示名字，金额各端都不显示；
/// 其余行作说明文字。
class _RewardList extends StatelessWidget {
  final String rewardText;

  /// 横屏平铺版行样式（分隔线 + 16 号白字）；竖屏保持原样。
  final bool flat;
  const _RewardList({required this.rewardText, this.flat = false});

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
            padding: EdgeInsets.symmetric(horizontal: flat ? 12 : 0, vertical: flat ? 6 : 4),
            child: Text(line, style: const TextStyle(fontSize: 12.5, height: 1.5, color: Colors.white38)),
          ),
        );
      } else {
        if (flat && children.isNotEmpty) children.add(const SettingPaneDivider(indent: 12));
        children.add(
          Padding(
            padding: EdgeInsets.symmetric(horizontal: flat ? 12 : 0, vertical: flat ? 10 : 7),
            child: Text(
              match.group(1)!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: flat ? 16 : 15,
                fontWeight: flat ? FontWeight.normal : FontWeight.w500,
                color: flat ? Colors.white : Colors.white70,
              ),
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
  /// 横屏平铺版：圆角 18 + 细描边，不带主题色光晕，与分组页一致；
  /// 竖屏保持原样。
  final bool flat;
  const _AppreciateImage({this.flat = false});

  @override
  Widget build(BuildContext context) {
    final radius = flat ? 18.0 : _panelRadius;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: AppTheme.accent.withValues(alpha: 0.18)),
        boxShadow: flat ? null : [BoxShadow(color: AppTheme.accent.withValues(alpha: 0.16), blurRadius: 28, spreadRadius: -6)],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: Image.asset('assets/images/appreciate.png', fit: BoxFit.contain),
      ),
    );
  }
}

/// 赞赏名单进程内缓存：设置右栏 AnimatedSwitcher 切页会销毁/重建
/// 赞赏页（左栏聚焦分组预览、切其它入口页再回来），initState 重跑
/// 就会重复请求 reward.txt。缓存后重建直接用已有文本；
/// TV 赞赏页与普通赞赏页共用同一份。
class RewardTextCache {
  static String? _text;
  static Future<String?>? _future;

  static String? get cached => _text;

  static Future<String?> load() async {
    if (_text != null) return _text;
    final res = await (_future ??= HttpUtil().getRequest(EnvUtil.rewardLink(), isShowLoading: false));
    if (res == null || res == '') {
      _future = null; // 失败不缓存，下次进入重试。
      return null;
    }
    return _text = res.toString();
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
  String rewardText = RewardTextCache.cached ?? '';

  @override
  void initState() {
    _loadReward();
    super.initState();
  }

  Future<void> _loadReward() async {
    final text = await RewardTextCache.load();
    if (mounted && text != null && text != rewardText) {
      setState(() => rewardText = text);
    }
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final landscape = size.width > size.height;
    // 内嵌右栏：不用竖屏标题栏，分组页同款小标题头 + 平铺内容。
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

  /// 内嵌右栏时父级已给分组页同款边距，这里不再自带边距/背景。
  final bool embedded;
  const RewardLandscapeView({super.key, required this.rewardText, this.embedded = false});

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
        child: TvFocusEffect(
          focusRadius: 13,
          onSelect: () => _scrollBy(delta),
          child: IconButton(
            onPressed: () => _scrollBy(delta),
            icon: Icon(icon, size: 26),
            color: Colors.white70,
            focusColor: AppTheme.accent.withValues(alpha: 0.22),
            hoverColor: AppTheme.accent.withValues(alpha: 0.14),
            style: IconButton.styleFrom(
              backgroundColor: Colors.transparent,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(13)),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // 与分组内容页同一套感觉：黑底平铺、无渐变微光、无玻璃卡；
    // 左边赞赏码，右边名单行列表（图标徽标头 + 细分隔线 + 自动滚动）。
    final content = Row(
      children: [
        Expanded(
          flex: 3,
          child: LayoutBuilder(
            builder: (context, constraints) {
              // 赞赏码方形适中居中，不再整栏铺满白图。
              final side = math.min(constraints.maxWidth, constraints.maxHeight);
              return Center(
                child: SizedBox(width: side, height: side, child: const _AppreciateImage(flat: true)),
              );
            },
          ),
        ),
        const SizedBox(width: 32),
        // 名单只显示名字、不显示金额，列宽收窄，不占一半。
        Expanded(
          flex: 2,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SettingPaneRow(icon: Icons.card_giftcard_outlined, title: S.current.rewardList),
              const SettingPaneDivider(),
              Expanded(
                child: SingleChildScrollView(
                  controller: _scrollController,
                  child: _RewardList(rewardText: widget.rewardText, flat: true),
                ),
              ),
              const SettingPaneDivider(indent: 12),
              const SizedBox(height: 6),
              Row(children: [_scrollButton(Icons.keyboard_arrow_up, -100), _scrollButton(Icons.keyboard_arrow_down, 100)]),
            ],
          ),
        ),
      ],
    );
    if (widget.embedded) return content;
    return Padding(padding: const EdgeInsets.fromLTRB(24, 16, 24, 20), child: content);
  }
}
