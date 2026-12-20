import 'package:material_ui/material_ui.dart';
import 'package:pretty_qr_code/pretty_qr_code.dart';

import '../generated/l10n.dart';
import '../util/app_theme.dart';
import '../util/env_util.dart';
import 'phone_assist_service.dart';

export 'phone_assist_service.dart' show PhoneAssistTab;
import 'setting_pane_style.dart';
import '../widget/app_focusable.dart';
import '../widget/icon_label.dart';

/// TV 输入框旁的「手机协助」扫码回填入口（仅 TV 显示）。
///
/// 点击弹出二维码，任意手机扫码打开统一协助网页并自动定位到 [tab]，
/// 发送后内容经 [PhoneAssistService] 回填到 [onFill]，弹窗自动关闭。
/// 服务与手机协助页共用单例，不另起端口。
class PhoneAssistButton extends StatelessWidget {
  final ValueChanged<String> onFill;

  /// 紧凑模式：只显示小图标圆钮（搜索页角落用），不占搜索栏宽度。
  final bool compact;

  /// 扫码打开网页时自动定位的 Tab（按所在页面传）。
  final PhoneAssistTab tab;
  const PhoneAssistButton({super.key, required this.onFill, this.compact = false, this.tab = PhoneAssistTab.push});

  @override
  Widget build(BuildContext context) {
    if (!EnvUtil.isTV()) return const SizedBox.shrink();
    if (compact) {
      return TvFocusEffect(
        focusRadius: 999,
        onSelect: () => showPhoneAssistQrDialog(context, onFill, tab: tab),
        semanticLabel: S.current.setPhoneAssist,
        child: IconButton(
          tooltip: S.current.setPhoneAssist,
          style: IconButton.styleFrom(
            foregroundColor: AppTheme.accent,
            backgroundColor: Colors.white.withValues(alpha: 0.08),
            minimumSize: const Size(48, 48),
            shape: const CircleBorder(),
          ),
          onPressed: () => showPhoneAssistQrDialog(context, onFill, tab: tab),
          icon: const Icon(Icons.qr_code_2_outlined, size: 22),
        ),
      );
    }
    return TvFocusEffect(
      focusRadius: 13,
      onSelect: () => showPhoneAssistQrDialog(context, onFill, tab: tab),
      child: TextButton.icon(
        style:
            TextButton.styleFrom(
              foregroundColor: AppTheme.accent,
              minimumSize: const Size(0, 44),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              shape: const RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(13))),
            ).copyWith(
              backgroundColor: WidgetStateProperty.resolveWith(
                (states) => states.contains(WidgetState.focused) || states.contains(WidgetState.hovered)
                    ? AppTheme.accent.withValues(alpha: 0.16)
                    : Colors.transparent,
              ),
            ),
        onPressed: () => showPhoneAssistQrDialog(context, onFill, tab: tab),
        icon: const Icon(Icons.qr_code_2_outlined, size: 20),
        label: Text(S.current.setPhoneAssist, style: IconLabel.textStyle(const TextStyle())),
      ),
    );
  }

  static Future<void> showPhoneAssistQrDialog(
    BuildContext context,
    ValueChanged<String> onFill, {
    PhoneAssistTab tab = PhoneAssistTab.push,
  }) async {
    final service = PhoneAssistService.instance;
    final address = await service.acquire(context);
    if (!context.mounted || address == null) {
      service.release();
      return;
    }
    var filled = false;
    void handler(String text) {
      filled = true;
      if (context.mounted) Navigator.of(context).pop();
      onFill(text);
    }

    service.pushFillHandler(handler);
    try {
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          backgroundColor: SettingPaneStyle.panelColor,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: Text(S.current.setPhoneAssist, style: const TextStyle(color: Colors.white, fontSize: 18)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(16)),
                padding: const EdgeInsets.all(14),
                width: 200,
                child: PrettyQrView.data(data: '$address/?tab=${tab.name}&fill=1'),
              ),
              const SizedBox(height: 14),
              Text(
                S.current.setPhoneAssistFillTip,
                style: const TextStyle(fontSize: 13.5, height: 1.5, color: Colors.white54),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Text('$address/?tab=${tab.name}&fill=1', style: const TextStyle(fontSize: 12, color: Colors.white38)),
            ],
          ),
          actions: [
            TvFocusEffect(
              focusRadius: 999,
              autofocus: true,
              onSelect: () => Navigator.of(dialogContext).pop(),
              child: TextButton(onPressed: () => Navigator.of(dialogContext).pop(), child: Text(S.current.dialogCancel)),
            ),
          ],
        ),
      );
    } finally {
      service.popFillHandler(handler);
      service.release();
      if (!filled) {
        // 未回填直接关闭：无事发生，输入框保持原样。
      }
    }
  }
}
