import 'package:material_ui/material_ui.dart';

import '../generated/l10n.dart';
import '../util/app_theme.dart';
import '../sync/play_sync.dart';
import 'phone_assist_service.dart';

/// 接收端（TV/桌面互联）全局「协助已连接」固定标识：连接期间一直显示，
/// 不受路由影响。手机是连接控制端，不显示此标识（有自己的悬浮按钮）。
class PhoneAssistOverlay extends StatelessWidget {
  final Widget child;
  const PhoneAssistOverlay({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    if (PlaySyncForm.isPhone) return child;
    PhoneAssistService.instance.attachContext(context);
    return Stack(
      children: [
        child,
        Positioned(
          top: 18,
          right: 18,
          child: IgnorePointer(
            child: ValueListenableBuilder<String?>(
              valueListenable: PhoneAssistService.instance.connectedIp,
              builder: (context, ip, _) {
                if (ip == null || ip.isEmpty) return const SizedBox.shrink();
                return Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  decoration: BoxDecoration(
                    color: AppTheme.accent.withValues(alpha: 0.92),
                    borderRadius: BorderRadius.circular(999),
                    boxShadow: const [BoxShadow(color: Colors.black45, blurRadius: 12, offset: Offset(0, 4))],
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.phone_android_outlined, size: 16, color: Colors.white),
                      const SizedBox(width: 6),
                      Text(
                        S.current.setPhoneAssistConnected,
                        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Colors.white, decoration: TextDecoration.none),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ],
    );
  }
}
