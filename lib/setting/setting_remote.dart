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

  /// 深色玻璃卡片：与设置/赞赏页同一语言，主题色细描边 + 微光。
  BoxDecoration _panelDecoration() {
    return BoxDecoration(
      gradient: const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [Color(0xFF1B1F27), Color(0xFF12151B)]),
      borderRadius: BorderRadius.circular(20),
      border: Border.all(color: AppTheme.accent.withValues(alpha: 0.28)),
      boxShadow: [BoxShadow(color: AppTheme.accent.withValues(alpha: 0.12), blurRadius: 26, spreadRadius: -8)],
    );
  }

  Widget _iconBadge(IconData icon, {double size = 44}) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(color: AppTheme.accent.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(12)),
      child: Icon(icon, size: 22, color: AppTheme.accent),
    );
  }

  Widget _buildMainCard(ThemeProvider themeProvider, {required bool compact}) {
    final link = themeProvider.remoteControlLink ?? '';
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
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.10)),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.10)),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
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
        minimumSize: const Size(128, 54),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
      ),
      icon: _applying
          ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2.2, color: Colors.white))
          : const Icon(Icons.add, size: 20),
      label: Text(S.current.setRemoteConfigAdd),
    );

    return Container(
      padding: EdgeInsets.all(compact ? 20 : 28),
      decoration: _panelDecoration(),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _iconBadge(Icons.cloud_outlined),
              const Gap(14),
              Expanded(
                child: Text(
                  S.current.setRemoteConfig,
                  style: TextStyle(fontSize: compact ? 21 : 24, fontWeight: FontWeight.w700, color: Colors.white),
                ),
              ),
            ],
          ),
          const Gap(14),
          Text(S.current.setRemoteConfigDesc, style: const TextStyle(fontSize: 14, height: 1.6, color: Colors.white60)),
          if (themeProvider.isOpenRemoteControl) ...[
            const Gap(16),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
              decoration: BoxDecoration(
                color: AppTheme.accent.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppTheme.accent.withValues(alpha: 0.30)),
              ),
              child: Row(
                children: [
                  Icon(Icons.info_outline, size: 18, color: AppTheme.accent),
                  const Gap(10),
                  Expanded(
                    child: Text(S.current.setRemoteConfigActiveTip, style: TextStyle(fontSize: 13, height: 1.45, color: AppTheme.accent)),
                  ),
                ],
              ),
            ),
          ],
          const Gap(22),
          if (compact)
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [input, const Gap(14), applyButton])
          else
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: input),
                const Gap(14),
                applyButton,
              ],
            ),
          if (link.isNotEmpty) ...[
            const Gap(22),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.03),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
              ),
              child: Row(
                children: [
                  _iconBadge(Icons.link, size: 40),
                  const Gap(14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          link,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 15, color: Colors.white),
                        ),
                        const Gap(4),
                        Text(S.current.setRemoteConfigAddress, style: const TextStyle(fontSize: 12.5, color: Colors.white38)),
                      ],
                    ),
                  ),
                  const Gap(12),
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(color: AppTheme.accent, shape: BoxShape.circle),
                  ),
                  const Gap(7),
                  Text(
                    S.current.setRemoteConfigEnabled,
                    style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: AppTheme.accent),
                  ),
                  const Gap(6),
                  IconButton(
                    tooltip: S.current.setDeleteRemoteConfig,
                    onPressed: () {
                      themeProvider.setRemoteControlLink('');
                      _controller.text = '';
                    },
                    icon: const Icon(Icons.delete_outline, size: 21, color: Colors.white54),
                  ),
                ],
              ),
            ),
          ],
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
    return Container(
      padding: EdgeInsets.all(compact ? 20 : 24),
      decoration: _panelDecoration(),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            S.current.setRemoteConfigScanPush,
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: Colors.white),
            textAlign: TextAlign.center,
          ),
          const Gap(10),
          Text(
            S.current.setRemoteConfigScanTip,
            style: const TextStyle(fontSize: 13.5, height: 1.55, color: Colors.white60),
            textAlign: TextAlign.center,
          ),
          const Gap(20),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
              boxShadow: [BoxShadow(color: AppTheme.accent.withValues(alpha: 0.20), blurRadius: 24, spreadRadius: -6)],
            ),
            width: compact ? 168 : 196,
            child: PrettyQrView.data(data: _address!),
          ),
          const Gap(16),
          Text(
            _address!,
            style: const TextStyle(fontSize: 12.5, color: Colors.white38),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final showQR = EnvUtil.isTV() && _address != null;
    final querySize = MediaQuery.of(context).size;
    final isHorizontal = querySize.width > querySize.height;
    return Scaffold(
      appBar: widget.embedded
          ? AppBar(automaticallyImplyLeading: false, title: Text(S.current.setRemoteConfig), centerTitle: false)
          : isHorizontal
          ? null
          : AppBar(title: Text(S.current.setRemoteConfig), centerTitle: false),
      backgroundColor: Colors.black,
      body: Consumer<ThemeProvider>(
        builder: (BuildContext context, ThemeProvider themeProvider, Widget? child) {
          return LayoutBuilder(
            builder: (context, constraints) {
              final wide = constraints.maxWidth >= 760;
              final compact = constraints.maxWidth < 560;
              final mainCard = _buildMainCard(themeProvider, compact: compact);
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
                padding: EdgeInsets.all(compact ? 16 : 24),
                child: Center(
                  child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 1180), child: content),
                ),
              );
            },
          );
        },
      ),
    );
  }
}
