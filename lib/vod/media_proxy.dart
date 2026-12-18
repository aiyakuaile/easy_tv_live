import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../util/log_util.dart';

/// 本地媒体代理：播放器只连 127.0.0.1，代理带齐防盗链请求头去取上游。
///
/// 影视源的清单/分片/密钥常校验 Referer 等请求头，直接把原始地址给播放器时
/// 原生内核对分片的请求头支持不可靠、fvp 也可能忽略，结果是上游返回
/// 403/HTML 页面，播放器报 invalid or unsupported media。
/// 代理统一带 headers 请求上游，并把 HLS 清单里的子资源地址改写为代理地址。
class MediaProxy {
  HttpServer? _server;
  final Map<String, _ProxyTarget> _targets = {};
  int _seq = 0;

  /// 最近一次上游响应状态码，播放失败时拼进错误信息方便定位。
  int? lastUpstreamStatus;
  String? lastUpstreamUrl;

  static const _browserUa =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36';

  int get _port => _server?.port ?? 0;

  Future<void> start() async {
    if (_server != null) return;
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server!.listen(_handle, onError: (Object e) => LogUtil.v('媒体代理错误: $e'));
    LogUtil.v('媒体代理启动: 127.0.0.1:$_port');
  }

  Future<void> stop() async {
    _targets.clear();
    final server = _server;
    _server = null;
    await server?.close(force: true);
  }

  /// 切集/切线路时让旧流的代理地址立即失效。旧播放器即使还有在途请求，
  /// 也只会拿到 404，不会继续拉旧分片在后台出声。
  void clearTargets() {
    _targets.clear();
    // 切集/切线路后旧上游状态码作废，免得新流失败时误报旧的 404。
    lastUpstreamStatus = null;
    lastUpstreamUrl = null;
  }

  /// 注册一个上游地址，返回本地代理地址。[headers] 为该流的防盗链请求头，
  /// 清单改写出的子资源沿用同一组 headers。
  String register(String url, Map<String, String> headers) {
    final id = '${_seq++}';
    _targets[id] = _ProxyTarget(url, headers);
    return 'http://127.0.0.1:$_port/$id';
  }

  Future<void> _handle(HttpRequest request) async {
    final id = request.uri.pathSegments.isEmpty ? '' : request.uri.pathSegments.first;
    final target = _targets[id];
    if (target == null) {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }
    try {
      await _forward(request, target);
    } catch (e) {
      LogUtil.v('媒体代理转发失败: $e url=${target.url}');
      try {
        request.response.statusCode = HttpStatus.badGateway;
        await request.response.close();
      } catch (_) {}
    }
  }

  Future<void> _forward(HttpRequest request, _ProxyTarget target) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15)
      ..badCertificateCallback = (cert, host, port) => true;
    try {
      final upstream = await client.getUrl(Uri.parse(target.url));
      // 先放流自带 headers，再补缺省 UA；Range 透传给上游
      var hasUa = false;
      target.headers.forEach((key, value) {
        upstream.headers.set(key, value);
        if (key.toLowerCase() == 'user-agent') hasUa = true;
      });
      if (!hasUa) upstream.headers.set(HttpHeaders.userAgentHeader, _browserUa);
      final range = request.headers.value(HttpHeaders.rangeHeader);
      if (range != null) upstream.headers.set(HttpHeaders.rangeHeader, range);

      final response = await upstream.close();
      lastUpstreamStatus = response.statusCode;
      lastUpstreamUrl = target.url;
      final finalUrl = response.redirects.isEmpty ? target.url : response.redirects.last.location.toString();
      LogUtil.v('媒体代理上游: ${response.statusCode} $finalUrl');

      final contentType = response.headers.contentType?.mimeType ?? '';
      final isPlaylist =
          contentType.contains('mpegurl') || contentType.contains('m3u') || Uri.parse(finalUrl).path.toLowerCase().endsWith('.m3u8');
      request.response.statusCode = response.statusCode;
      if (response.statusCode == HttpStatus.ok && (isPlaylist || contentType.startsWith('text/'))) {
        final body = await response.transform(utf8.decoder).join();
        if (!body.trimLeft().startsWith('#EXTM3U')) {
          // 上游返回的不是清单（多为防盗链拦截页），原样转发让播放器报错，
          // 错误信息里会带上游状态码定位
          request.response.write(body);
          await request.response.close();
          return;
        }
        final rewritten = rewritePlaylist(body, finalUrl, (absolute) => register(absolute, target.headers));
        request.response.headers.contentType = ContentType('application', 'vnd.apple.mpegurl');
        request.response.write(rewritten);
        await request.response.close();
        return;
      }
      // 普通资源流式转发，透传关键响应头
      for (final name in [
        HttpHeaders.contentTypeHeader,
        HttpHeaders.contentLengthHeader,
        HttpHeaders.contentRangeHeader,
        HttpHeaders.acceptRangesHeader,
      ]) {
        final value = response.headers.value(name);
        if (value != null) request.response.headers.set(name, value);
      }
      await response.pipe(request.response);
    } finally {
      client.close(force: true);
    }
  }

  /// 改写 HLS 清单：分片/子清单行与 #EXT-X-KEY、#EXT-X-MAP、#EXT-X-MEDIA
  /// 等标签里的 URI 属性，全部换成代理地址。相对地址按清单最终 URL 解析。
  static String rewritePlaylist(String body, String playlistUrl, String Function(String absoluteUrl) toProxy) {
    final base = Uri.parse(playlistUrl);
    String resolve(String ref) => toProxy(base.resolve(ref.trim()).toString());
    final lines = body.split('\n');
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i].trim();
      if (line.isEmpty) continue;
      if (line.startsWith('#')) {
        lines[i] = line.replaceAllMapped(RegExp(r'URI="([^"]+)"'), (m) => 'URI="${resolve(m.group(1)!)}"');
      } else {
        lines[i] = resolve(line);
      }
    }
    return lines.join('\n');
  }
}

class _ProxyTarget {
  final String url;
  final Map<String, String> headers;
  const _ProxyTarget(this.url, this.headers);
}
