import 'package:material_ui/material_ui.dart';
import 'package:pretty_qr_code/pretty_qr_code.dart';

import '../setting/phone_assist_service.dart';
import '../setting/setting_pane_style.dart';
import '../util/app_theme.dart';
import '../widget/app_toast.dart';
import 'play_sync.dart';

/// 播放同步接收端页面（TV / 桌面）：显示二维码 + 连接状态，
/// 手机扫码连接后播放同步到本机。桌面多一个互联开关
/// （默认关，重启应用后生效）。手机形态不进此页。
class PlaySyncReceiverPage extends StatefulWidget {
  /// 内嵌在双栏设置右栏时为 true：不显示返回键。
  final bool embedded;
  const PlaySyncReceiverPage({super.key, this.embedded = false});

  @override
  State<PlaySyncReceiverPage> createState() => _PlaySyncReceiverPageState();
}

class _PlaySyncReceiverPageState extends State<PlaySyncReceiverPage> {
  String? _address;
  bool _desktopEnabled = PlaySyncForm.desktopInterconnectEnabled;

  String get _title => PlaySyncForm.isDesktop ? '互联' : '播放同步';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      // 服务已在启动时开启（TV 常开 / 桌面开关开且已重启）才取地址；
      // 桌面刚拨开关未重启时不临时起服务，重启生效口径不变。
      if (!PhoneAssistService.instance.startRequested) return;
      final address = await PhoneAssistService.instance.acquire(context);
      if (mounted) setState(() => _address = address);
    });
  }

  @override
  void dispose() {
    PhoneAssistService.instance.release();
    super.dispose();
  }

  Future<void> _toggleDesktop(bool value) async {
    await PlaySyncForm.setDesktopInterconnectEnabled(value);
    if (!mounted) return;
    setState(() => _desktopEnabled = value);
    AppToast.show(value ? '互联已开启，重启应用后生效' : '互联已关闭，重启应用后生效');
  }

  @override
  Widget build(BuildContext context) {
    final body = _buildBody();
    if (widget.embedded) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SettingPaneHeader(title: _title),
          const SizedBox(height: 6),
          Expanded(child: body),
        ],
      );
    }
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        title: Text(_title),
        centerTitle: false,
      ),
      body: body,
    );
  }

  Widget _buildBody() {
    final serviceRunning = _address != null;
    return SingleChildScrollView(
      padding: widget.embedded
          ? EdgeInsets.zero
          : const EdgeInsets.fromLTRB(24, 14, 24, 36),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SettingPaneRow(
                icon: Icons.connected_tv_outlined,
                title: _title,
                subtitle: PlaySyncForm.isDesktop
                    ? '手机扫码连接后，播放同步到本机'
                    : '手机扫码连接后，播放同步到电视',
              ),
              if (PlaySyncForm.isDesktop) ...[
                const SettingPaneDivider(),
                // 整行可点切换，开关不单独占焦点；桌面悬停高亮。
                InkWell(
                    borderRadius: BorderRadius.circular(12),
                    hoverColor: AppTheme.accent.withValues(alpha: 0.08),
                    onTap: () => _toggleDesktop(!_desktopEnabled),
                    child: SettingPaneRow(
                      icon: Icons.hub_outlined,
                      title: '开启互联',
                      subtitle: '重启应用后生效',
                      trailing: IgnorePointer(
                        child: Switch(
                          value: _desktopEnabled,
                          onChanged: (_) {},
                          activeTrackColor: AppTheme.bright,
                          activeThumbColor: Colors.white,
                          inactiveTrackColor: Colors.white24,
                          inactiveThumbColor: Colors.white70,
                          trackOutlineColor:
                              const WidgetStatePropertyAll(Colors.transparent),
                        ),
                      ),
                    ),
                ),
              ],
              const SizedBox(height: 24),
              if (serviceRunning) ...[
                Center(
                  child: Container(
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    padding: const EdgeInsets.all(16),
                    width: 220,
                    child: PrettyQrView.data(data: '$_address/?tab=sync'),
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  '$_address/?tab=sync',
                  style: const TextStyle(fontSize: 13, color: Colors.white38),
                  textAlign: TextAlign.center,
                ),
              ] else
                Text(
                  PlaySyncForm.isDesktop
                      ? (_desktopEnabled
                            ? '重启应用后显示二维码'
                            : '开启互联并重启应用后显示二维码')
                      : '正在准备二维码…',
                  style: const TextStyle(fontSize: 14, color: Colors.white54),
                  textAlign: TextAlign.center,
                ),
              const SizedBox(height: 20),
              ValueListenableBuilder<String?>(
                valueListenable: PhoneAssistService.instance.connectedIp,
                builder: (context, connectedIp, _) {
                  final connected =
                      connectedIp != null && connectedIp.isNotEmpty;
                  return Text(
                    connected
                        ? '手机已连接，播放将同步到本机'
                        : '用手机极简TV扫一扫连接',
                    style: TextStyle(
                      fontSize: 14,
                      height: 1.55,
                      color: connected ? AppTheme.accent : Colors.white54,
                    ),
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
