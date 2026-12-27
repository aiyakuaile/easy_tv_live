import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../widget/app_focusable.dart';
import '../widget/app_toast.dart';

/// hg.webview.open 是否可用：webview_flutter 只支持 Android/iOS/macOS，
/// Windows/Linux 无实现，宿主不报 webview 特性、调用抛 UNSUPPORTED。
bool get pluginWebViewSupported => Platform.isAndroid || Platform.isIOS || Platform.isMacOS;

/// webview 打开失败（用户关闭/超时/平台不支持），宿主转 PluginCallException。
class PluginWebViewException implements Exception {
  final String code;
  final String message;
  const PluginWebViewException(this.code, this.message);
  @override
  String toString() => '$code: $message';
}

/// webview 完成结果：最终地址 + 页面 document.cookie 原文
/// （宿主据此把 cookie 存入该插件的普通 cookie 罐）。
class PluginWebViewResult {
  final String finalUrl;
  final String cookieHeader;
  const PluginWebViewResult(this.finalUrl, this.cookieHeader);
}

/// 打开前台网页视图（HPP hg.webview.open）：顶栏显示标题与当前域名、
/// 带关闭按钮；[urlPrefix] 导航命中或 [cookieNames] 全部出现即完成，
/// 返回最终地址。用户关闭抛 CANCELLED，[timeoutSec] 超时抛 TIMEOUT
/// 并关页，不支持平台抛 UNSUPPORTED。
Future<PluginWebViewResult> openPluginWebView({
  required String url,
  String? title,
  String? urlPrefix,
  List<String> cookieNames = const [],
  int timeoutSec = 300,
}) async {
  if (!pluginWebViewSupported) {
    throw const PluginWebViewException('UNSUPPORTED', '当前平台不支持网页登录，请在手机或电视上完成该源的登录');
  }
  final navigator = AppToast.navigatorKey.currentState;
  if (navigator == null) {
    throw const PluginWebViewException('INTERNAL', '无法打开网页视图，请稍后再试');
  }
  final result = await navigator.push<Object?>(
    MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => _PluginWebViewPage(url: url, title: title, urlPrefix: urlPrefix, cookieNames: cookieNames, timeoutSec: timeoutSec),
    ),
  );
  if (result is PluginWebViewResult) return result;
  if (result is PluginWebViewException) throw result;
  // 系统返回键/手势关页没有返回值，按用户取消处理。
  throw const PluginWebViewException('CANCELLED', '已取消网页登录');
}

class _PluginWebViewPage extends StatefulWidget {
  final String url;
  final String? title;
  final String? urlPrefix;
  final List<String> cookieNames;
  final int timeoutSec;

  const _PluginWebViewPage({required this.url, this.title, this.urlPrefix, this.cookieNames = const [], required this.timeoutSec});

  @override
  State<_PluginWebViewPage> createState() => _PluginWebViewPageState();
}

class _PluginWebViewPageState extends State<_PluginWebViewPage> {
  late final WebViewController _controller;
  Timer? _timeoutTimer;
  Timer? _cookieTimer;
  String _currentUrl = '';
  bool _done = false;

  @override
  void initState() {
    super.initState();
    _currentUrl = widget.url;
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: (request) {
            _onUrlChanged(request.url);
            return NavigationDecision.navigate;
          },
          onUrlChange: (change) {
            final url = change.url;
            if (url != null) _onUrlChanged(url);
          },
          onPageFinished: (url) {
            _onUrlChanged(url);
            unawaited(_checkCookies());
          },
        ),
      )
      ..loadRequest(Uri.parse(widget.url));
    _timeoutTimer = Timer(Duration(seconds: widget.timeoutSec), () {
      _close(const PluginWebViewException('TIMEOUT', '网页登录超时，请重试'));
    });
    if (widget.cookieNames.isNotEmpty) {
      // cookie 可能由页面 JS 异步写入、无导航事件，轮询 document.cookie 判定。
      _cookieTimer = Timer.periodic(const Duration(milliseconds: 500), (_) => unawaited(_checkCookies()));
    }
  }

  @override
  void dispose() {
    _timeoutTimer?.cancel();
    _cookieTimer?.cancel();
    super.dispose();
  }

  void _onUrlChanged(String url) {
    if (_done || url.isEmpty) return;
    if (mounted && url != _currentUrl) setState(() => _currentUrl = url);
    final prefix = widget.urlPrefix;
    if (prefix != null && prefix.isNotEmpty && url.startsWith(prefix)) {
      unawaited(_finish(url));
    }
  }

  Future<String> _readCookieHeader() async {
    try {
      final raw = await _controller.runJavaScriptReturningResult('document.cookie');
      // Android 返回带引号的 JSON 字符串，iOS/macOS 返回原文，统一去引号。
      var text = raw.toString().trim();
      if (text.length >= 2 && text.startsWith('"') && text.endsWith('"')) {
        text = text.substring(1, text.length - 1).replaceAll(r'\"', '"').replaceAll(r'\\', r'\');
      }
      return text;
    } catch (_) {
      return '';
    }
  }

  Future<void> _checkCookies() async {
    if (_done || widget.cookieNames.isEmpty) return;
    final header = await _readCookieHeader();
    if (_done || header.isEmpty) return;
    final names = <String>{
      for (final part in header.split(';'))
        if (part.contains('=')) part.substring(0, part.indexOf('=')).trim(),
    };
    if (widget.cookieNames.every(names.contains)) {
      await _finish(_currentUrl, cookieHeader: header);
    }
  }

  /// 完成条件命中：读当前页 cookie 后关页返回。
  /// document.cookie 读不到 HttpOnly cookie，这类登录态靠插件后续
  /// 请求自带（宿主罐只存读得到的普通 cookie，与规范一致）。
  Future<void> _finish(String finalUrl, {String? cookieHeader}) async {
    if (_done) return;
    _done = true;
    final header = cookieHeader ?? await _readCookieHeader();
    if (!mounted) return;
    Navigator.of(context).pop(PluginWebViewResult(finalUrl, header));
  }

  void _close(Object result) {
    if (_done) return;
    _done = true;
    if (mounted) Navigator.of(context).pop(result);
  }

  void _cancel() => _close(const PluginWebViewException('CANCELLED', '已取消网页登录'));

  @override
  Widget build(BuildContext context) {
    final host = Uri.tryParse(_currentUrl)?.host ?? '';
    final title = (widget.title ?? '').trim();
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        automaticallyImplyLeading: false,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              title.isNotEmpty ? title : '网页登录',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
            if (host.isNotEmpty)
              Text(
                host,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12, color: Colors.white54),
              ),
          ],
        ),
        actions: [
          // TV 靠遥控：关闭按钮 autofocus 落焦、dpad 可达，确认键关闭；
          // 非 TV 原样 IconButton 点按关闭。
          TvFocusEffect(
            autofocus: true,
            focusRadius: 999,
            onSelect: _cancel,
            semanticLabel: '关闭',
            child: IconButton(tooltip: '关闭', icon: const Icon(Icons.close), onPressed: _cancel),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: WebViewWidget(controller: _controller),
    );
  }
}
