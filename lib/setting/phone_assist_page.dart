import 'package:material_ui/material_ui.dart';
import 'package:pretty_qr_code/pretty_qr_code.dart';

import '../generated/l10n.dart';
import '../util/app_theme.dart';
import 'phone_assist_service.dart';
import 'setting_pane_style.dart';

/// 手机协助（仅 TV）：一个码、一个端口，统一所有扫码远程管理。
///
/// - 无手机端：任意手机扫码打开网页，推送订阅链接 / 远程配置链接；
/// - 有手机端：装了极简TV 的手机扫同一码，走现有互联同步。
///
/// 服务由 [PhoneAssistService] 单例统一管理，页面打开期间 acquire，
/// dispose 时 release（与各输入框扫码回填共用，不另起端口）。
class PhoneAssistPage extends StatefulWidget {
  /// 内嵌在横屏设置右栏时为 true：不显示返回键，标题栏作内容区头。
  final bool embedded;
  const PhoneAssistPage({super.key, this.embedded = false});

  /// 手机协助服务端口（新端口，不复用旧订阅/远程配置端口）。
  static const int port = PhoneAssistService.port;

  @override
  State<PhoneAssistPage> createState() => _PhoneAssistPageState();
}

class _PhoneAssistPageState extends State<PhoneAssistPage> {
  String? _address;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final address = await PhoneAssistService.instance.acquire(context);
      if (mounted) setState(() => _address = address);
    });
  }

  @override
  void dispose() {
    PhoneAssistService.instance.release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final body = _buildBody();
    if (widget.embedded) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SettingPaneHeader(title: S.current.setPhoneAssist),
          const SizedBox(height: 6),
          Expanded(child: body),
        ],
      );
    }
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(backgroundColor: Colors.black, title: Text(S.current.setPhoneAssist), centerTitle: false),
      body: body,
    );
  }

  Widget _buildBody() {
    return SingleChildScrollView(
      padding: widget.embedded ? EdgeInsets.zero : const EdgeInsets.fromLTRB(24, 14, 24, 36),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SettingPaneRow(icon: Icons.phone_android_outlined, title: S.current.setPhoneAssist, subtitle: S.current.setPhoneAssistTip),
              const SettingPaneDivider(),
              const SizedBox(height: 24),
              Center(
                child: Container(
                  decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(16)),
                  padding: const EdgeInsets.all(16),
                  width: 220,
                  child: _address == null ? const SizedBox(height: 190) : PrettyQrView.data(data: '$_address/?tab=push'),
                ),
              ),
              if (_address != null) ...[
                const SizedBox(height: 16),
                Text(
                  '$_address/?tab=push',
                  style: const TextStyle(fontSize: 13, color: Colors.white38),
                  textAlign: TextAlign.center,
                ),
              ],
              const SizedBox(height: 20),
              ValueListenableBuilder<String?>(
                valueListenable: PhoneAssistService.instance.connectedIp,
                builder: (context, connectedIp, _) {
                  final connected = connectedIp != null && connectedIp.isNotEmpty;
                  return Text(
                    connected ? S.current.setDeviceConnectedSyncTip : S.current.setPhoneAssistDesc,
                    style: TextStyle(fontSize: 14, height: 1.55, color: connected ? AppTheme.accent : Colors.white54),
                    textAlign: TextAlign.center,
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}
