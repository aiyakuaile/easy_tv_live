import 'package:easy_tv_live/util/env_util.dart';
import 'package:easy_tv_live/util/remote_util.dart';
import 'package:dpad/dpad.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../generated/l10n.dart';
import '../provider/theme_provider.dart';
import '../util/app_theme.dart';
import '../util/log_util.dart';
import '../widget/app_loading.dart';
import '../widget/app_toast.dart';

import 'package:pretty_qr_code/pretty_qr_code.dart';

import 'phone_assist_button.dart';
import 'phone_assist_service.dart';
import 'setting_pane_style.dart';
import '../widget/app_focusable.dart';

class SettingRemote extends StatefulWidget {
  /// 内嵌在横屏设置右栏时为 true：不显示返回键，标题栏作内容区头。
  final bool embedded;
  const SettingRemote({super.key, this.embedded = false});

  @override
  State<SettingRemote> createState() => _SettingRemoteState();
}

class _SettingRemoteState extends State<SettingRemote> {
  bool _applying = false;

  /// TV 未设置远程地址时页内直接展示的扫码地址（手机协助统一端口）。
  String? _qrAddress;
  bool _qrFillActive = false;

  void _onPhoneFill(String text) {
    if (!mounted) return;
    _controller.text = text;
    _onApply(context.read<ThemeProvider>());
  }

  /// 未设置地址：注册回填并取地址出码；已设置：注销回填（改走修改弹窗）。
  void _syncInlineQr(bool showQr) {
    if (showQr && !_qrFillActive) {
      _qrFillActive = true;
      PhoneAssistService.instance.pushFillHandler(_onPhoneFill);
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        final address = await PhoneAssistService.instance.acquire(context);
        if (mounted && _qrFillActive) setState(() => _qrAddress = address);
      });
    } else if (!showQr && _qrFillActive) {
      _qrFillActive = false;
      PhoneAssistService.instance.popFillHandler(_onPhoneFill);
    }
  }

  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    // initState 缓存，dispose 不再 context.read（TV 分支未用输入框时
    // late 初始化会拖到 dispose，祖先已停用报错）。
    _controller = TextEditingController(text: context.read<ThemeProvider>().remoteControlLink ?? '');
  }

  Future<void> _applyRemoteSetting() async {
    if (_applying) return;
    setState(() => _applying = true);
    AppLoading.show(status: S.current.setProcessingRemoteConfig);
    try {
      // 手动应用强制重应用：dtaId 没变也重新拉取应用。
      final isApply = await RemoteUtil.getRemoteData(context, force: true);
      if (isApply) {
        AppToast.success(S.current.setApplyConfigSuccess);
      }
    } catch (e) {
      // 错误链接等异常路径也要关 loading 并给出友好提示，不露原始报错。
      LogUtil.v('应用远程配置失败::::::$e');
      AppToast.error(S.current.vodLoadFailedRetry);
    } finally {
      AppLoading.dismiss();
      if (mounted) setState(() => _applying = false);
    }
  }

  @override
  void dispose() {
    if (_qrFillActive) PhoneAssistService.instance.popFillHandler(_onPhoneFill);
    _controller.dispose();
    super.dispose();
  }

  /// 竖屏独立打开时是设置页分组卡片（深色面板、圆角 18、内边距 6）；
  /// 内嵌右栏时与分组内容页一样黑底平铺，不套卡片。
  Widget _panel({required Widget child}) {
    if (widget.embedded) return child;
    return Container(
      decoration: BoxDecoration(color: SettingPaneStyle.panelColor, borderRadius: BorderRadius.circular(18)),
      clipBehavior: Clip.antiAlias,
      padding: const EdgeInsets.all(6),
      child: child,
    );
  }

  Widget _buildMainCard(ThemeProvider themeProvider) {
    if (EnvUtil.isTV()) {
      final address = themeProvider.remoteControlLink?.trim() ?? '';
      final hasAddress = address.isNotEmpty;
      _syncInlineQr(!hasAddress);
      return _panel(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SettingPaneRow(icon: Icons.cloud_outlined, title: S.current.setRemoteConfigAddress, subtitle: S.current.setRemoteConfigDesc),
            const SettingPaneDivider(),
            if (!hasAddress) ...[
              // 未设置远程地址：直接出二维码，扫码填地址后自动应用。
              const SizedBox(height: 20),
              Center(
                child: Container(
                  decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(16)),
                  padding: const EdgeInsets.all(16),
                  width: 220,
                  child: _qrAddress == null ? const SizedBox(height: 188) : PrettyQrView.data(data: '$_qrAddress/?tab=remote&fill=1'),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                S.current.setRemoteConfigScanTip,
                style: const TextStyle(fontSize: 14, height: 1.5, color: Colors.white70),
                textAlign: TextAlign.center,
              ),
              if (_qrAddress != null) ...[
                const SizedBox(height: 8),
                Text(
                  '$_qrAddress/?tab=remote&fill=1',
                  style: const TextStyle(fontSize: 12, color: Colors.white38),
                  textAlign: TextAlign.center,
                ),
              ],
              const SizedBox(height: 16),
            ] else ...[
              // 已设置：显示地址，只读不可改，删除后回到出码状态重新添加。
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 14, 12, 6),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.link, size: 20, color: AppTheme.accent),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        address,
                        style: const TextStyle(fontSize: 15, height: 1.45, color: Colors.white),
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.info_outline, size: 17, color: AppTheme.accent),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(S.current.setRemoteConfigActiveTip, style: TextStyle(fontSize: 13, height: 1.45, color: AppTheme.accent)),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                child: Wrap(
                  spacing: 12,
                  runSpacing: 10,
                  children: [
                    // 已添加后随时手动同步：强制重应用，不受 dtaId 闸门影响。
                    TvFocusEffect(
                      focusRadius: 13,
                      onSelect: _applying ? null : _applyRemoteSetting,
                      child: FilledButton.icon(
                        onPressed: _applying ? null : _applyRemoteSetting,
                        style: FilledButton.styleFrom(
                          backgroundColor: AppTheme.bright,
                          foregroundColor: Colors.white,
                          disabledBackgroundColor: const Color(0xFF2A2E37),
                          disabledForegroundColor: Colors.white70,
                          minimumSize: const Size(0, 44),
                          padding: const EdgeInsets.symmetric(horizontal: 18),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(13)),
                          textStyle: Theme.of(context).textTheme.labelLarge?.copyWith(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            height: 1,
                            leadingDistribution: TextLeadingDistribution.even,
                          ),
                        ),
                        icon: _applying
                            ? AppLoadingIndicator(size: 18, strokeWidth: 2.2, color: Colors.white)
                            : const Icon(Icons.sync, size: 20),
                        label: Text(S.current.setApplyRemoteConfig),
                      ),
                    ),
                    TvFocusEffect(
                      focusRadius: 13,
                      onSelect: _applying
                          ? null
                          : () {
                              themeProvider.setRemoteControlLink('');
                              _controller.text = '';
                            },
                      child: OutlinedButton.icon(
                        onPressed: _applying
                            ? null
                            : () {
                                themeProvider.setRemoteControlLink('');
                                _controller.text = '';
                              },
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.white70,
                          minimumSize: const Size(0, 44),
                          padding: const EdgeInsets.symmetric(horizontal: 18),
                          side: BorderSide(color: AppTheme.accent.withValues(alpha: 0.45)),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(13)),
                        ),
                        icon: const Icon(Icons.delete_outline, size: 20),
                        label: Text(S.current.setDeleteRemoteConfig),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      );
    }
    final locked = themeProvider.isOpenRemoteControl;
    final input = DpadHighlightTheme(
      data: DpadHighlight.none,
      child: TextField(
        cursorColor: AppTheme.accent,
        controller: _controller,
        // 已添加：只读不可修改，删除后才能重新添加。
        readOnly: locked,
        enableInteractiveSelection: !locked,
        maxLines: 1,
        keyboardType: TextInputType.url,
        textInputAction: TextInputAction.none,
        onSubmitted: (_) {},
        style: TextStyle(fontSize: 15, color: locked ? Colors.white70 : Colors.white),
        decoration: InputDecoration(
          hintText: S.current.setRemoteConfigAddressHint,
          hintStyle: const TextStyle(color: Colors.white38, fontSize: 15),
          prefixIcon: Icon(Icons.link, size: 20, color: AppTheme.accent),
          filled: true,
          fillColor: Colors.white.withValues(alpha: 0.04),
          contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(13),
            borderSide: BorderSide(color: AppTheme.accent.withValues(alpha: 0.18)),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(13),
            borderSide: BorderSide(color: AppTheme.accent.withValues(alpha: 0.18)),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(13),
            borderSide: BorderSide(color: AppTheme.accent, width: 1.6),
          ),
        ),
      ),
    );
    final applyButton = TvFocusEffect(
      focusRadius: 13,
      onSelect: _applying ? null : () => _onApply(themeProvider),
      child: FilledButton.icon(
        onPressed: _applying ? null : () => _onApply(themeProvider),
        style: FilledButton.styleFrom(
          backgroundColor: AppTheme.bright,
          foregroundColor: Colors.white,
          disabledBackgroundColor: const Color(0xFF2A2E37),
          disabledForegroundColor: Colors.white70,
          minimumSize: const Size(0, 50),
          padding: const EdgeInsets.symmetric(horizontal: 24),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(13)),
          // 从主题 labelLarge 派生，保持 inherit:false 与按钮默认样式一致，
          // 避免样式切换插值时 inherit 不一致报错（见 subscribe_page）。
          textStyle: Theme.of(context).textTheme.labelLarge
              ?.copyWith(fontSize: 15, fontWeight: FontWeight.w600, height: 1, leadingDistribution: TextLeadingDistribution.even),
        ),
        icon: _applying
            ? AppLoadingIndicator(size: 18, strokeWidth: 2.2, color: Colors.white)
            : const Icon(Icons.check_circle_outline, size: 20),
        label: Text(S.current.setApplyRemoteConfig),
      ),
    );
    final deleteButton = TvFocusEffect(
      focusRadius: 13,
      onSelect: _applying
          ? null
          : () {
              themeProvider.setRemoteControlLink('');
              _controller.text = '';
            },
      child: OutlinedButton.icon(
        onPressed: _applying
            ? null
            : () {
                themeProvider.setRemoteControlLink('');
                _controller.text = '';
              },
        style: OutlinedButton.styleFrom(
          foregroundColor: Colors.white70,
          disabledForegroundColor: Colors.white38,
          minimumSize: const Size(0, 50),
          padding: const EdgeInsets.symmetric(horizontal: 24),
          side: BorderSide(color: AppTheme.accent.withValues(alpha: 0.45)),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(13)),
          // 从主题 labelLarge 派生，保持 inherit:false 与按钮默认样式一致，
          // 避免样式切换插值时 inherit 不一致报错（见 subscribe_page）。
          textStyle: Theme.of(context).textTheme.labelLarge
              ?.copyWith(fontSize: 15, fontWeight: FontWeight.w600, height: 1, leadingDistribution: TextLeadingDistribution.even),
        ),
        icon: const Icon(Icons.delete_outline, size: 20),
        label: Text(S.current.setDeleteRemoteConfig),
      ),
    );

    // 右栏/竖屏已有标题栏，卡内不再重复大标题；按设置页分组卡片行排布：
    // 说明行 → 输入框 → 生效提示 → 按钮（输入框下面）。远程配置只有一个链接。
    return _panel(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SettingPaneRow(icon: Icons.cloud_outlined, title: S.current.setRemoteConfigAddress, subtitle: S.current.setRemoteConfigDesc),
          const SettingPaneDivider(),
          Padding(padding: const EdgeInsets.fromLTRB(12, 14, 12, 6), child: input),
          if (!locked)
            Align(
              alignment: Alignment.centerRight,
              child: PhoneAssistButton(
                tab: PhoneAssistTab.remote,
                onFill: (text) {
                  _controller.text = text;
                  _onApply(themeProvider);
                },
              ),
            ),
          if (themeProvider.isOpenRemoteControl)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.info_outline, size: 17, color: AppTheme.accent),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(S.current.setRemoteConfigActiveTip, style: TextStyle(fontSize: 13, height: 1.45, color: AppTheme.accent)),
                  ),
                ],
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 14, 12, 12),
            child: Wrap(spacing: 12, runSpacing: 10, children: [applyButton, if (themeProvider.isOpenRemoteControl) deleteButton]),
          ),
        ],
      ),
    );
  }

  void _onApply(ThemeProvider themeProvider) {
    final url = _controller.text.trim();
    if (url.isNotEmpty) {
      if (url.startsWith('http')) {
        themeProvider.setRemoteControlLink(url);
        _applyRemoteSetting();
      } else {
        AppToast.show(S.current.setEnterAccessibleHttpLink);
      }
    } else {
      AppToast.show(S.current.setRemoteConfigAddressHint);
    }
  }

  @override
  Widget build(BuildContext context) {
    final querySize = MediaQuery.of(context).size;
    final isHorizontal = querySize.width > querySize.height;
    // 内嵌右栏：不用竖屏标题栏，分组页同款小标题头 + 平铺内容，
    // 边距由设置页右栏统一给（与分组页一致），这里不再自带。
    if (widget.embedded) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SettingPaneHeader(title: S.current.setRemoteConfig),
          Expanded(child: _buildBody(embedded: true)),
        ],
      );
    }
    return Scaffold(
      appBar: isHorizontal ? null : AppBar(title: Text(S.current.setRemoteConfig), centerTitle: false),
      backgroundColor: Colors.black,
      body: _buildBody(embedded: false),
    );
  }

  Widget _buildBody({required bool embedded}) {
    return Consumer<ThemeProvider>(
      builder: (BuildContext context, ThemeProvider themeProvider, Widget? child) {
        return LayoutBuilder(
          builder: (context, constraints) {
            final compact = constraints.maxWidth < 560;
            final content = _buildMainCard(themeProvider);
            return SingleChildScrollView(
              padding: embedded ? EdgeInsets.zero : EdgeInsets.fromLTRB(compact ? 16 : 24, 14, compact ? 16 : 24, 36),
              child: Center(
                child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 1180), child: content),
              ),
            );
          },
        );
      },
    );
  }
}
