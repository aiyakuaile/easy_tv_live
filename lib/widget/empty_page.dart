import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../generated/l10n.dart';
import '../util/app_theme.dart';
import '../util/env_util.dart';
import 'ambient_background.dart';
import 'app_focusable.dart';
import 'icon_label.dart';

/// 空状态页（获取订阅源失败/无频道等）：月夜电视占位图 +
/// 刷新按钮；各端统一在刷新旁再放「订阅管理」，直接进设置页
/// 订阅管理改源。
class EmptyPage extends StatefulWidget {
  final GestureTapCallback onRefresh;

  /// 打开设置页并定位订阅管理；返回后仍失败时焦点回到本按钮。
  final FutureOr<void> Function()? onOpenSubscriptionManagement;
  const EmptyPage({super.key, required this.onRefresh, this.onOpenSubscriptionManagement});

  @override
  State<EmptyPage> createState() => _EmptyPageState();
}

class _EmptyPageState extends State<EmptyPage> {
  final _refreshFocusNode = FocusNode(debugLabel: 'empty-page-refresh');
  final _subscriptionFocusNode = FocusNode(debugLabel: 'empty-page-subscription-management');

  @override
  void initState() {
    super.initState();
    // autofocus 只在作用域无焦点时生效；失败页出现时视频面刚卸载、
    // 焦点可能还没释放，显式落焦刷新按钮保证遥控够得到。
    if (EnvUtil.isTV()) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _refreshFocusNode.requestFocus();
      });
    }
  }

  @override
  void dispose() {
    _refreshFocusNode.dispose();
    _subscriptionFocusNode.dispose();
    super.dispose();
  }

  Future<void> _openSubscriptionManagement() async {
    await widget.onOpenSubscriptionManagement?.call();
    if (!mounted || !EnvUtil.isTV()) return;
    // 设置页 pop 后焦点恢复可能落在视频面；仍停在失败页时
    // 显式把焦点还给订阅管理按钮，左右键可在两按钮间移动。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _subscriptionFocusNode.requestFocus();
    });
  }

  Widget _pillButton({
    required String label,
    required VoidCallback onSelect,
    required bool primary,
    bool autofocus = false,
    FocusNode? focusNode,
  }) {
    return AppFocusable(
      autofocus: autofocus,
      focusNode: focusNode,
      // 胶囊按钮：焦点框同为胶囊形、贴合按钮边缘。
      focusRadius: 999,
      onSelect: onSelect,
      semanticLabel: label,
      builder: (context, state, child) {
        final active = state.focused;
        // TV 聚焦放大/微光由 dpad 主题承担，组件不自放大；
        // 桌面悬停微放大 + 填充加深，无白框无辉光。
        final hovered = active && !EnvUtil.isTV();
        final color = primary
            ? (hovered ? AppTheme.accent : AppTheme.bright)
            : (active ? const Color(0xFF252B34) : const Color(0xFF161A20));
        return AnimatedScale(
          scale: state.pressed ? 0.96 : (hovered ? 1.04 : 1.0),
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOutCubic,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 14),
            decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(999)),
            child: Text(
              label,
              style: TextStyle(
                color: primary || active ? Colors.white : Colors.white70,
                fontSize: 16,
                fontWeight: FontWeight.w600,
                height: 1,
              ),
            ),
          ),
        );
      },
      child: const SizedBox.shrink(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final showSubscriptionManagement = widget.onOpenSubscriptionManagement != null;
    return Center(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.center,
        mainAxisAlignment: MainAxisAlignment.center,
        mainAxisSize: MainAxisSize.min,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(24),
            child: Image.asset(
              'assets/images/placeholder_empty.webp',
              width: 180,
              height: 180,
              cacheWidth: 480,
              fit: BoxFit.cover,
              gaplessPlayback: true,
            ),
          ),
          const SizedBox(height: 20),
          Wrap(
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 12,
            runSpacing: 12,
            children: [
              _pillButton(
                label: EnvUtil.isTV() ? S.current.okRefresh : S.current.refresh,
                onSelect: widget.onRefresh,
                primary: true,
                autofocus: EnvUtil.isTV(),
                focusNode: _refreshFocusNode,
              ),
              if (showSubscriptionManagement)
                _pillButton(
                  label: S.current.setSubscriptionManagement,
                  onSelect: () => unawaited(_openSubscriptionManagement()),
                  primary: false,
                  focusNode: _subscriptionFocusNode,
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 无任何订阅时的统一空首页（直播/影视都无源，首次安装即此状态）：
/// 说明应用不提供源，引导添加订阅。TV 焦点落添加按钮；
/// 桌面鼠标悬停微放大+填充加深，无白框无辉光。
class NoSubscriptionPage extends StatelessWidget {
  final VoidCallback onAddSubscription;
  const NoSubscriptionPage({super.key, required this.onAddSubscription});

  @override
  Widget build(BuildContext context) {
    return AmbientBackground(
      child: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(24),
                  child: Image.asset(
                    'assets/images/placeholder_empty.webp',
                    width: 180,
                    height: 180,
                    cacheWidth: 480,
                    fit: BoxFit.cover,
                    gaplessPlayback: true,
                  ),
                ),
                const SizedBox(height: 24),
                Text(
                  S.current.noSubscriptionTitle,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w600, height: 1.2),
                ),
                const SizedBox(height: 10),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 520),
                  child: Text(
                    S.current.noSubscriptionDesc,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.white.withValues(alpha: 0.72), fontSize: 15, height: 1.5),
                  ),
                ),
                const SizedBox(height: 28),
                AppFocusable(
                  autofocus: EnvUtil.isTV(),
                  entry: true,
                  focusRadius: 999,
                  onSelect: onAddSubscription,
                  semanticLabel: S.current.addDataSource,
                  builder: (context, state, child) {
                    // TV 聚焦放大/微光由 dpad 主题承担，组件不自放大；
                    // 非 TV 悬停微放大，填充由主题亮色再加深一档。
                    final hovered = state.focused && !EnvUtil.isTV();
                    return AnimatedScale(
                      scale: hovered ? 1.04 : 1.0,
                      duration: const Duration(milliseconds: 160),
                      curve: Curves.easeOutCubic,
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 160),
                        padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 14),
                        decoration: BoxDecoration(
                          color: hovered ? AppTheme.accent : AppTheme.bright,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: IconLabel(
                          icon: Icons.add,
                          iconSize: 20,
                          label: S.current.addDataSource,
                          style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w600),
                        ),
                      ),
                    );
                  },
                  child: const SizedBox.shrink(),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
