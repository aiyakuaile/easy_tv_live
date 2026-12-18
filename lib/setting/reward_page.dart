import 'package:dpad/dpad.dart';
import 'package:material_ui/material_ui.dart';

import '../generated/l10n.dart';
import '../util/app_theme.dart';
import '../util/env_util.dart';
import '../util/http_util.dart';

/// 一条赞赏记录：名字 + 金额（原文「名字 50元」解析而来）。
class DonorEntry {
  final String name;
  final String amount;
  const DonorEntry(this.name, this.amount);
}

/// 解析 reward.txt：带金额的行是赞赏记录，其余非空行是说明文字。
({List<DonorEntry> donors, List<String> notes}) parseRewardText(String text) {
  final donors = <DonorEntry>[];
  final notes = <String>[];
  final pattern = RegExp(r'^(.+?)\s+(\d+(?:\.\d+)?)\s*元$');
  for (final raw in text.split('\n')) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    final match = pattern.firstMatch(line);
    if (match != null) {
      donors.add(DonorEntry(match.group(1)!.trim(), match.group(2)!));
    } else {
      notes.add(line);
    }
  }
  return (donors: donors, notes: notes);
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
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: widget.embedded
          ? null
          : AppBar(backgroundColor: Colors.black, automaticallyImplyLeading: true, title: Text(S.current.setDonateList)),
      body: DonateCard(rewardText: rewardText),
    );
  }
}

/// 赞赏卡片：横屏右栏、竖屏、TV 共用同一套。
/// 居中限宽深色玻璃卡，赞赏码白底圆角居中，下方赞赏名单行列表滚动。
class DonateCard extends StatelessWidget {
  final String rewardText;

  /// TV 自动滚动名单时传入。
  final ScrollController? listController;

  const DonateCard({super.key, required this.rewardText, this.listController});

  static const _avatarColors = [
    Color(0xFFE5484D),
    Color(0xFFF76B15),
    Color(0xFFFFC53D),
    Color(0xFF46A758),
    Color(0xFF0090FF),
    Color(0xFF6E56CF),
    Color(0xFFD6409F),
    Color(0xFF12A594),
  ];

  @override
  Widget build(BuildContext context) {
    final parsed = parseRewardText(rewardText);
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxHeight < 560;
        final qrSize = compact ? 150.0 : 210.0;
        return Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Container(
              margin: EdgeInsets.fromLTRB(20, compact ? 12 : 24, 20, compact ? 12 : 24),
              decoration: BoxDecoration(
                color: const Color(0xFF14171D).withValues(alpha: 0.92),
                borderRadius: BorderRadius.circular(24),
                border: Border.all(color: AppTheme.accent.withValues(alpha: 0.35)),
                boxShadow: [BoxShadow(color: AppTheme.accent.withValues(alpha: 0.18), blurRadius: 36, spreadRadius: 2)],
              ),
              child: Column(
                children: [
                  SizedBox(height: compact ? 16 : 26),
                  Container(
                    width: 46,
                    height: 46,
                    decoration: BoxDecoration(
                      color: AppTheme.bright,
                      borderRadius: BorderRadius.circular(14),
                      boxShadow: [BoxShadow(color: AppTheme.accent.withValues(alpha: 0.45), blurRadius: 16)],
                    ),
                    child: const Icon(Icons.favorite, color: Colors.white, size: 26),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    S.current.setDonateList,
                    style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w700, color: Colors.white),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    S.current.setDonateThanks,
                    style: const TextStyle(fontSize: 13, color: Colors.white54),
                    textAlign: TextAlign.center,
                  ),
                  SizedBox(height: compact ? 14 : 20),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(18),
                      boxShadow: [BoxShadow(color: AppTheme.accent.withValues(alpha: 0.30), blurRadius: 24)],
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: Image.asset('assets/images/appreciate.png', width: qrSize, height: qrSize, fit: BoxFit.cover),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 24),
                    child: Text(
                      S.current.setDonateWechatTip,
                      style: const TextStyle(fontSize: 13, color: Colors.white70),
                      textAlign: TextAlign.center,
                    ),
                  ),
                  SizedBox(height: compact ? 12 : 18),
                  Divider(height: 1, color: Colors.white.withValues(alpha: 0.08), indent: 24, endIndent: 24),
                  Expanded(child: _buildDonorList(parsed)),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
                    child: Text(
                      S.current.setDonateMissingTip,
                      style: const TextStyle(fontSize: 11, color: Colors.white38),
                      textAlign: TextAlign.center,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildDonorList(({List<DonorEntry> donors, List<String> notes}) parsed) {
    if (parsed.donors.isEmpty && parsed.notes.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    return ListView.builder(
      controller: listController,
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
      itemCount: parsed.notes.length + parsed.donors.length,
      itemBuilder: (context, index) {
        if (index < parsed.notes.length) {
          return Padding(
            padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
            child: Text(
              parsed.notes[index],
              style: const TextStyle(fontSize: 12, color: Colors.white54, height: 1.5),
              textAlign: TextAlign.center,
            ),
          );
        }
        final i = index - parsed.notes.length;
        final donor = parsed.donors[i];
        final color = _avatarColors[donor.name.hashCode.abs() % _avatarColors.length];
        final row = Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: Colors.white.withValues(alpha: 0.05))),
          ),
          child: Row(
            children: [
              Stack(
                clipBehavior: Clip.none,
                children: [
                  CircleAvatar(
                    radius: 19,
                    backgroundColor: color.withValues(alpha: 0.85),
                    child: Text(
                      donor.name.characters.first,
                      style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: Colors.white),
                    ),
                  ),
                  if (i < 3)
                    Positioned(
                      right: -3,
                      bottom: -3,
                      child: Container(
                        width: 16,
                        height: 16,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: const [Color(0xFFFFC53D), Color(0xFFC0C8D2), Color(0xFFCD7F32)][i],
                          shape: BoxShape.circle,
                          border: Border.all(color: const Color(0xFF14171D), width: 1.5),
                        ),
                        child: Text(
                          '${i + 1}',
                          style: const TextStyle(fontSize: 9, fontWeight: FontWeight.w800, color: Colors.black87),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  donor.name,
                  style: const TextStyle(fontSize: 15, color: Colors.white),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Text(
                '¥ ${donor.amount}',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: AppTheme.accent),
              ),
              const SizedBox(width: 6),
              Icon(Icons.favorite, size: 15, color: AppTheme.accent.withValues(alpha: 0.8)),
            ],
          ),
        );
        // TV 遥控逐行聚焦滚动；触摸端点按无动作。
        return DpadFocusable(
          semanticLabel: donor.name,
          onSelect: () {},
          builder: (context, state, child) => Container(
            decoration: BoxDecoration(
              color: state.focused ? AppTheme.accent.withValues(alpha: 0.14) : Colors.transparent,
              borderRadius: BorderRadius.circular(12),
            ),
            child: child,
          ),
          child: row,
        );
      },
    );
  }
}
