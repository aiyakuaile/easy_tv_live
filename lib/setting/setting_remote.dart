import 'dart:convert';

import 'dart:io';

import 'package:easy_tv_live/tv/html_string.dart';
import 'package:easy_tv_live/util/env_util.dart';
import 'package:easy_tv_live/util/remote_util.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_easyloading_plus/flutter_easyloading_plus.dart';
import 'package:gap/gap.dart';
import 'package:pretty_qr_code/pretty_qr_code.dart';
import 'package:provider/provider.dart';

import '../generated/l10n.dart';
import '../provider/theme_provider.dart';
import '../util/app_theme.dart';
import '../util/log_util.dart';
import '../widget/app_toast.dart';
import 'setting_pane_style.dart';

class SettingRemote extends StatefulWidget {
  /// 内嵌在横屏设置右栏时为 true：不显示返回键，标题栏作内容区头。
  final bool embedded;
  const SettingRemote({super.key, this.embedded = false});

  @override
  State<SettingRemote> createState() => _SettingRemoteState();
}

class _SettingRemoteState extends State<SettingRemote> {
  HttpServer? _server;

  String? _address;
  String? _ip;
  final _port = 9928;
  bool _applying = false;

  late final _controller = TextEditingController(text: context.read<ThemeProvider>().remoteControlLink ?? '');

  Future<void> _localNet() async {
    if (!EnvUtil.isTV()) return;
    _ip = await RemoteUtil.getCurrentIP();
    if (_ip == null || _ip == '') {
      AppToast.error(S.current.setGetLocalIpFailed);
      return;
    }
    _server = await HttpServer.bind(_ip, _port);
    _address = 'http://$_ip:$_port';
    if (mounted) setState(() {});
    await for (HttpRequest request in _server!) {
      if (request.method == 'GET') {
        request.response
          ..headers.contentType = ContentType.html
          ..write(getHtmlString(_address!, S.current.setRemoteConfigItem))
          ..close();
      } else if (request.method == 'POST') {
        String content = await utf8.decoder.bind(request).join();
        Map<String, dynamic> data = jsonDecode(content);
        switch (request.uri.path) {
          case '/':
            _handleRootPost(request, data);
            break;
          default:
            request.response
              ..statusCode = HttpStatus.notFound
              ..write('Not found')
              ..close();
        }
      } else {
        request.response
          ..statusCode = HttpStatus.methodNotAllowed
          ..write('Unsupported request: ${request.method}. Only POST requests are allowed.')
          ..close();
      }
    }
  }

  Future<void> _handleRootPost(HttpRequest request, Map<String, dynamic> data) async {
    String rMsg = S.current.tvParseParma;
    if (data.containsKey('url')) {
      final url = data['url'] as String?;
      if (url == '' || url == null || !url.startsWith('http')) {
        AppToast.error(S.current.tvParsePushError);
        rMsg = S.current.tvParsePushError;
      } else {
        rMsg = S.current.tvParseSuccess;
        context.read<ThemeProvider>().setRemoteControlLink(url);
        _controller.text = url;
        _applyRemoteSetting();
      }
    } else {
      LogUtil.v('Missing parameters');
    }

    final responseData = {'message': rMsg};

    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(json.encode(responseData))
      ..close();
  }

  Future<void> _applyRemoteSetting() async {
    if (_applying) return;
    setState(() => _applying = true);
    EasyLoading.show(status: S.current.setProcessingRemoteConfig);
    try {
      final isApply = await RemoteUtil.getRemoteData(context, false);
      if (isApply) {
        AppToast.success(S.current.setApplyConfigSuccess);
      }
    } catch (e) {
      // 错误链接等异常路径也要关 loading 并给出友好提示，不露原始报错。
      LogUtil.v('应用远程配置失败::::::$e');
      AppToast.error(S.current.vodLoadFailedRetry);
    } finally {
      EasyLoading.dismiss();
      if (mounted) setState(() => _applying = false);
    }
  }

  @override
  void initState() {
    _localNet();
    super.initState();
  }

  @override
  void dispose() {
    _server?.close(force: true);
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
    final input = TextField(
      controller: _controller,
      canRequestFocus: !EnvUtil.isTV(),
      maxLines: 1,
      style: const TextStyle(fontSize: 15, color: Colors.white),
      cursorColor: AppTheme.accent,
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
      onChanged: (val) {
        if (val.isEmpty) {
          themeProvider.setRemoteControlLink('');
        }
      },
      onSubmitted: (_) => _onApply(themeProvider),
    );
    final applyButton = FilledButton.icon(
      onPressed: _applying ? null : () => _onApply(themeProvider),
      style: FilledButton.styleFrom(
        backgroundColor: AppTheme.bright,
        foregroundColor: Colors.white,
        disabledBackgroundColor: AppTheme.bright.withValues(alpha: 0.45),
        disabledForegroundColor: Colors.white70,
        minimumSize: const Size(0, 50),
        padding: const EdgeInsets.symmetric(horizontal: 24),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(13)),
        // 从主题 labelLarge 派生，保持 inherit:false 与按钮默认样式一致，
        // 避免样式切换插值时 inherit 不一致报错（见 subscribe_page）。
        textStyle: Theme.of(context).textTheme.labelLarge?.copyWith(fontSize: 15, fontWeight: FontWeight.w600),
      ),
      icon: _applying
          ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2.2, color: Colors.white))
          : const Icon(Icons.check_circle_outline, size: 20),
      label: Text(S.current.setApplyRemoteConfig),
    );
    final deleteButton = OutlinedButton.icon(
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
        textStyle: Theme.of(context).textTheme.labelLarge?.copyWith(fontSize: 15, fontWeight: FontWeight.w600),
      ),
      icon: const Icon(Icons.delete_outline, size: 20),
      label: Text(S.current.setDeleteRemoteConfig),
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

  Widget _buildScanCard({required bool compact}) {
    // 扫码区与主卡同款分组卡片：标题行 + 分隔线 + 二维码，不用特殊玻璃卡。
    return _panel(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SettingPaneRow(
            icon: Icons.qr_code_2_outlined,
            title: S.current.setRemoteConfigScanPush,
            subtitle: S.current.setRemoteConfigScanTip,
          ),
          const SettingPaneDivider(),
          const Gap(18),
          Center(
            child: Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(16)),
              width: compact ? 168 : 196,
              child: PrettyQrView.data(data: _address!),
            ),
          ),
          const Gap(14),
          Text(
            _address!,
            style: const TextStyle(fontSize: 12.5, color: Colors.white38),
            textAlign: TextAlign.center,
          ),
          const Gap(12),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final showQR = EnvUtil.isTV() && _address != null;
    final querySize = MediaQuery.of(context).size;
    final isHorizontal = querySize.width > querySize.height;
    // 内嵌右栏：不用竖屏标题栏，分组页同款小标题头 + 平铺内容，
    // 边距由设置页右栏统一给（与分组页一致），这里不再自带。
    if (widget.embedded) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SettingPaneHeader(title: S.current.setRemoteConfig),
          Expanded(child: _buildBody(showQR: showQR, embedded: true)),
        ],
      );
    }
    return Scaffold(
      appBar: isHorizontal ? null : AppBar(title: Text(S.current.setRemoteConfig), centerTitle: false),
      backgroundColor: Colors.black,
      body: _buildBody(showQR: showQR, embedded: false),
    );
  }

  Widget _buildBody({required bool showQR, required bool embedded}) {
    return Consumer<ThemeProvider>(
      builder: (BuildContext context, ThemeProvider themeProvider, Widget? child) {
        return LayoutBuilder(
          builder: (context, constraints) {
            final wide = constraints.maxWidth >= 760;
            final compact = constraints.maxWidth < 560;
            final mainCard = _buildMainCard(themeProvider);
            final content = wide
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: mainCard),
                      if (showQR) ...[const Gap(20), SizedBox(width: 300, child: _buildScanCard(compact: false))],
                    ],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      mainCard,
                      if (showQR) ...[const Gap(20), _buildScanCard(compact: compact)],
                    ],
                  );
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
