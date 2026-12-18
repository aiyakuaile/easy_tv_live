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
    setState(() {});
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
    EasyLoading.show(status: S.current.setProcessingRemoteConfig);
    final isApply = await RemoteUtil.getRemoteData(context, false);
    if (isApply) {
      AppToast.success(S.current.setApplyConfigSuccess);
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
      backgroundColor: isHorizontal ? const Color(0xFF1E2022) : null,
      body: SingleChildScrollView(
        child: Consumer<ThemeProvider>(
          builder: (BuildContext context, ThemeProvider themeProvider, Widget? child) {
            return Padding(
              padding: const EdgeInsets.only(left: 20, right: 20, top: 30),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    margin: const EdgeInsets.only(bottom: 30),
                    child: Text(
                      themeProvider.isOpenRemoteControl ? S.current.setRemoteConfigActiveTip : '',
                      style: TextStyle(fontSize: 18, color: Colors.red),
                    ),
                  ),
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: double.infinity,
                        child: TextField(
                          controller: _controller,
                          canRequestFocus: !EnvUtil.isTV(),
                          maxLines: 1,
                          style: const TextStyle(fontSize: 16),
                          textAlign: TextAlign.justify,
                          decoration: InputDecoration(
                            hintText: S.current.setRemoteConfigAddressHint,
                            labelText: S.current.setRemoteConfigAddress,
                          ),
                          onChanged: (val) {
                            if (val.isEmpty) {
                              themeProvider.setRemoteControlLink('');
                            }
                          },
                        ),
                      ),
                      Gap(20),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          ElevatedButton(
                            onPressed: () {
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
                            },
                            child: Text(S.current.setApplyRemoteConfig),
                          ),
                          Gap(20),
                          if (themeProvider.isOpenRemoteControl)
                            ElevatedButton(
                              onPressed: () {
                                themeProvider.setRemoteControlLink('');
                                _controller.text = '';
                              },
                              child: Text(S.current.setDeleteRemoteConfig),
                            ),
                        ],
                      ),
                    ],
                  ),
                  Gap(50),
                  if (showQR)
                    Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(S.current.setRemoteConfigScanTip, style: const TextStyle(fontSize: 16)),
                        Gap(10),
                        Container(
                          decoration: const BoxDecoration(color: Colors.white),
                          margin: const EdgeInsets.all(10),
                          padding: const EdgeInsets.all(10),
                          width: 150,
                          child: _address == null ? null : PrettyQrView.data(data: _address!),
                        ),
                      ],
                    ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}
