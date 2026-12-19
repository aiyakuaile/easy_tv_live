import 'dart:async';
import 'dart:io';

import 'package:easy_tv_live/util/log_util.dart';
import 'package:material_ui/material_ui.dart';

/// 直播线路延迟检测：只测首字节时间（TTFB）。
///
/// 发 GET 后等响应头到达即停表并强制断开，不下载 body——旧实现
/// 等完整响应才停表，Range 头很多直播服务器不认，TS/FLV 直播流
/// 会一直下，测的其实是下载/超时。状态码非 2xx/3xx 直接判差，
/// 避免 404 回得快也显示绿。结果缓存 60 秒，网络变化后能刷新；
/// 同一线路的在途检测去重，FutureBuilder 重建不重复发请求。
class LatencyCheckerUtil {
  /// TTFB 小于此值判好（绿）。
  static const int goodThreshold = 300;

  /// TTFB 小于此值判中（蓝），以上判差（橙）。
  static const int averageThreshold = 800;

  static const Duration timeoutDuration = Duration(seconds: 5);
  static const Duration cacheDuration = Duration(seconds: 60);

  static final Map<String, ({Color color, DateTime at})> _cache = {};
  static final Map<String, Future<Color>> _inFlight = {};

  /// 清缓存代次：清缓存后在途的旧检测完成时不再写回，
  /// 免得刚清掉又被旧结果填上。
  static int _generation = 0;

  static void clearCache() {
    _cache.clear();
    _generation++;
  }

  static Future<Color> checkLatencies(String url, {String? userAgent}) {
    final key = '$url\n${userAgent ?? ''}';
    final cached = _cache[key];
    if (cached != null && DateTime.now().difference(cached.at) < cacheDuration) {
      return Future.value(cached.color);
    }
    return _inFlight.putIfAbsent(key, () {
      final generation = _generation;
      return _check(url, userAgent)
          .then((color) {
            if (generation == _generation) {
              _cache[key] = (color: color, at: DateTime.now());
            }
            return color;
          })
          .whenComplete(() => _inFlight.remove(key));
    });
  }

  static Future<Color> _check(String url, String? userAgent) async {
    final uri = Uri.tryParse(url);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      // rtmp/udp 等非 HTTP 线路测不了 TTFB，灰色表示未知，
      // 不再像旧实现那样一律报红误导选线。
      LogUtil.v('线路延迟: 非HTTP线路跳过 $url');
      return Colors.blueGrey;
    }
    final client = HttpClient()..connectionTimeout = timeoutDuration;
    final stopwatch = Stopwatch()..start();
    try {
      Duration remaining() {
        final left = timeoutDuration - stopwatch.elapsed;
        return left > Duration.zero ? left : Duration.zero;
      }

      final request = await client.getUrl(uri).timeout(remaining());
      request.headers.set(HttpHeaders.connectionHeader, 'close');
      // 与播放一致的 UA：订阅带 uaHint 时用它，否则用浏览器 UA，
      // 避免默认 Dart UA 被源站拦截、403 误判红。
      request.headers.set(
        HttpHeaders.userAgentHeader,
        (userAgent != null && userAgent.isNotEmpty)
            ? userAgent
            : 'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 Chrome/124.0 Safari/537.36',
      );
      // close() 在响应头到达时完成（重定向由 HttpClient 跟随，
      // 计入 TTFB，与播放器实际等待一致）；body 不读，
      // finally 里 force 关闭连接即断开，直播流不会一直下。
      final response = await request.close().timeout(remaining());
      stopwatch.stop();
      final duration = stopwatch.elapsed.inMilliseconds;
      final status = response.statusCode;
      LogUtil.v('线路延迟: ${duration}ms status=$status $url');
      if (status < 200 || status >= 400) return Colors.redAccent;
      return classifyLatency(duration);
    } on TimeoutException {
      LogUtil.v('线路延迟: 超时 $url');
      return Colors.blueGrey;
    } catch (e) {
      LogUtil.v('线路延迟: 报错 $url $e');
      return Colors.redAccent;
    } finally {
      client.close(force: true);
    }
  }

  static Color classifyLatency(int duration) {
    if (duration < goodThreshold) {
      return Colors.greenAccent;
    } else if (duration < averageThreshold) {
      return Colors.blueAccent;
    } else {
      return Colors.orangeAccent;
    }
  }
}
