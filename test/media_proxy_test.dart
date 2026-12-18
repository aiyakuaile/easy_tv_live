import 'dart:convert';
import 'dart:io';

import 'package:easy_tv_live/vod/media_proxy.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('HLS 清单改写：相对/绝对分片、KEY、子清单', () {
    const playlist =
        '#EXTM3U\n'
        '#EXT-X-VERSION:3\n'
        '#EXT-X-MEDIA-SEQUENCE:42\n'
        '#EXT-X-KEY:METHOD=AES-128,URI="key.bin?token=abc",IV=0x1234\n'
        '#EXT-X-MAP:URI="init.mp4"\n'
        '#EXTINF:6.006,\n'
        'seg1.ts?sign=xyz\n'
        '#EXT-X-DISCONTINUITY\n'
        '#EXTINF:5.5,\n'
        'https://cdn.example.com/abs/seg2.ts\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=800000\n'
        'sub/720p.m3u8\n';
    final rewritten = MediaProxy.rewritePlaylist(
      playlist,
      'https://v.example.com/live/index.m3u8?auth=1',
      (absolute) => 'PROXY($absolute)',
    );
    expect(rewritten, contains('URI="PROXY(https://v.example.com/live/key.bin?token=abc)"'));
    expect(rewritten, contains('URI="PROXY(https://v.example.com/live/init.mp4)"'));
    expect(rewritten, contains('PROXY(https://v.example.com/live/seg1.ts?sign=xyz)'));
    expect(rewritten, contains('PROXY(https://cdn.example.com/abs/seg2.ts)'));
    expect(rewritten, contains('PROXY(https://v.example.com/live/sub/720p.m3u8)'));
    expect(rewritten, contains('#EXTM3U'));
    // 时长/序号/不连续标签原样保留，分片顺序不变（否则会播快/乱序）
    expect(rewritten, contains('#EXT-X-MEDIA-SEQUENCE:42'));
    expect(rewritten, contains('#EXTINF:6.006,'));
    expect(rewritten, contains('#EXT-X-DISCONTINUITY'));
    expect(rewritten, contains('#EXTINF:5.5,'));
    expect(rewritten.indexOf('seg1.ts'), lessThan(rewritten.indexOf('seg2.ts')));
  });

  test('代理转发：带 headers 取上游、改写清单、记录状态码', () async {
    String? seenReferer;
    String? seenUa;
    final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    upstream.listen((request) async {
      seenReferer = request.headers.value('referer');
      seenUa = request.headers.value(HttpHeaders.userAgentHeader);
      if (request.uri.path == '/index.m3u8') {
        request.response.headers.contentType = ContentType('application', 'vnd.apple.mpegurl');
        request.response.write('#EXTM3U\n#EXTINF:6.0,\nseg1.ts\n');
      } else {
        request.response.write('segment-bytes');
      }
      await request.response.close();
    });

    final proxy = MediaProxy();
    await proxy.start();
    try {
      final proxyUrl = proxy.register('http://127.0.0.1:${upstream.port}/index.m3u8', {'Referer': 'https://www.example.com/'});
      final client = HttpClient();
      final playlist = await (await (await client.getUrl(Uri.parse(proxyUrl))).close()).transform(utf8.decoder).join();
      expect(seenReferer, 'https://www.example.com/');
      expect(seenUa, contains('Mozilla'));
      expect(proxy.lastUpstreamStatus, 200);
      // 清单里的分片已被改写为代理地址
      final segmentUrl = playlist.split('\n').lastWhere((line) => line.startsWith('http'));
      expect(segmentUrl, startsWith('http://127.0.0.1:'));
      final segment = await (await (await client.getUrl(Uri.parse(segmentUrl))).close()).transform(utf8.decoder).join();
      expect(segment, 'segment-bytes');
      client.close(force: true);
    } finally {
      await proxy.stop();
      await upstream.close(force: true);
    }
  });

  test('清单带 Range 请求不透传：上游 206 部分清单不能原样转发', () async {
    // fvp/libmdk 探测清单时带 Range；上游若回 206 部分清单且未改写，
    // 相对分片地址会按代理地址解析全部 404，报 invalid or unsupported media。
    final seenRanges = <String, String?>{};
    final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    upstream.listen((request) async {
      seenRanges[request.uri.path] = request.headers.value(HttpHeaders.rangeHeader);
      const playlist = '#EXTM3U\n#EXTINF:6.0,\nseg1.ts\n';
      if (request.uri.path == '/index.m3u8' || request.uri.path == '/playlist') {
        request.response.headers.contentType = ContentType('application', 'vnd.apple.mpegurl');
        if (request.headers.value(HttpHeaders.rangeHeader) != null) {
          request.response.statusCode = HttpStatus.partialContent;
          request.response.write(playlist.substring(0, 8));
        } else {
          request.response.write(playlist);
        }
      } else if (request.headers.value(HttpHeaders.rangeHeader) != null) {
        request.response.statusCode = HttpStatus.partialContent;
        request.response.headers.set(HttpHeaders.contentRangeHeader, 'bytes 0-3/13');
        request.response.write('segm');
      } else {
        request.response.write('segment-bytes');
      }
      await request.response.close();
    });

    final proxy = MediaProxy();
    await proxy.start();
    try {
      final client = HttpClient();
      for (final path in ['/index.m3u8', '/playlist']) {
        final proxyUrl = proxy.register('http://127.0.0.1:${upstream.port}$path', const {});
        final req = await client.getUrl(Uri.parse(proxyUrl));
        req.headers.set(HttpHeaders.rangeHeader, 'bytes=0-');
        final resp = await req.close();
        final body = await resp.transform(utf8.decoder).join();
        expect(resp.statusCode, HttpStatus.ok, reason: path);
        expect(body, contains('#EXTM3U'), reason: path);
        // 分片已被改写为代理地址，而不是相对地址 seg1.ts
        final segmentUrl = body.split('\n').lastWhere((line) => line.startsWith('http'));
        expect(segmentUrl, startsWith('http://127.0.0.1:'), reason: path);
        // 分片的 Range 照常透传
        final segReq = await client.getUrl(Uri.parse(segmentUrl));
        segReq.headers.set(HttpHeaders.rangeHeader, 'bytes=0-3');
        final segResp = await segReq.close();
        expect(segResp.statusCode, HttpStatus.partialContent);
        expect(await segResp.transform(utf8.decoder).join(), 'segm');
      }
      // .m3u8 清单上游没收到 Range；无扩展名清单重取时也没带
      expect(seenRanges['/index.m3u8'], isNull);
      expect(seenRanges['/seg1.ts'], 'bytes=0-3');
      client.close(force: true);
    } finally {
      await proxy.stop();
      await upstream.close(force: true);
    }
  });
}
