import 'package:material_ui/material_ui.dart';

import '../router_keys.dart';
import '../setting/setting_pane_style.dart';
import '../util/app_theme.dart';
import '../widget/app_toast.dart';
import 'play_sync.dart';

/// 播放同步页面（仅手机）：专管同步和互联这一件事。
///
/// 连接状态全局常驻（[PlaySyncController]），退出本页不断开；
/// 已连接时悬浮按钮常驻最顶层，点它回到本页。
class PlaySyncPage extends StatelessWidget {
  const PlaySyncPage({super.key});

  /// 打开同步页（悬浮按钮与设置入口共用，防重复 push）。
  static bool _open = false;

  static Future<void> open(BuildContext context) async {
    if (_open) return;
    _open = true;
    try {
      await Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => const PlaySyncPage()),
      );
    } finally {
      _open = false;
    }
  }

  Future<void> _scanAndConnect(BuildContext context) async {
    final navigator = Navigator.of(context);
    final res = await navigator.pushNamed(RouterKeys.settingQrScan);
    if (res == null || res == '') return;
    final content = res.toString();
    final address = PlaySyncController.isSyncQr(content)
        ? PlaySyncController.addressFromQr(content)
        : null;
    if (address == null) {
      AppToast.error('请扫描电视/桌面上的播放同步二维码');
      return;
    }
    await PlaySyncController.instance.connect(address);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        title: const Text('播放同步'),
        centerTitle: false,
      ),
      body: ValueListenableBuilder<PlaySyncState>(
        valueListenable: PlaySyncController.instance.state,
        builder: (context, state, _) {
          final connected = state.connected;
          final hasTarget = state.address != null && state.address!.isNotEmpty;
          return SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 36),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Container(
                      decoration: BoxDecoration(
                        color: SettingPaneStyle.panelColor,
                        borderRadius: BorderRadius.circular(16),
                      ),
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Column(
                        children: [
                          SettingPaneRow(
                            icon: connected
                                ? Icons.connected_tv_outlined
                                : Icons.tv_off_outlined,
                            title: connected
                                ? '已连接${state.deviceName ?? '电视'}'
                                : hasTarget
                                ? '正在重连${state.deviceName ?? '电视'}'
                                : '未连接电视/桌面',
                            subtitle: connected
                                ? '手机触发的播放将在电视/桌面播放'
                                : hasTarget
                                ? '连接恢复后自动同步播放'
                                : '扫码连接后，播放同步到电视/桌面',
                            trailing: connected
                                ? Container(
                                    width: 10,
                                    height: 10,
                                    decoration: BoxDecoration(
                                      color: AppTheme.accent,
                                      shape: BoxShape.circle,
                                    ),
                                  )
                                : null,
                          ),
                          if (hasTarget) ...[
                            const SettingPaneDivider(),
                            SettingPaneRow(
                              icon: Icons.lan_outlined,
                              title: state.address!,
                              subtitle: state.form == 'desktop'
                                  ? '桌面端'
                                  : '电视端',
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 20),
                    FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: AppTheme.bright,
                        foregroundColor: Colors.white,
                        minimumSize: const Size.fromHeight(52),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      onPressed: () => _scanAndConnect(context),
                      icon: const Icon(Icons.qr_code_scanner_outlined),
                      label: Text(connected ? '扫码连接其他设备' : '扫码连接'),
                    ),
                    if (hasTarget) ...[
                      const SizedBox(height: 12),
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.white70,
                          side: const BorderSide(color: Colors.white24),
                          minimumSize: const Size.fromHeight(52),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                        onPressed: () =>
                            PlaySyncController.instance.disconnect(),
                        icon: const Icon(Icons.link_off_outlined),
                        label: const Text('断开连接'),
                      ),
                    ],
                    const SizedBox(height: 20),
                    const Text(
                      '连接期间退出本页不断开，已连接按钮常驻屏幕边缘，点它回到这里。',
                      style: TextStyle(
                        fontSize: 13,
                        height: 1.55,
                        color: Colors.white54,
                      ),
                      textAlign: TextAlign.center,
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
