import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../util/log_util.dart';

/// Edge TTS 音色（微软神经音色，中文为主，附英/日/韩常用）。
class AiEdgeVoice {
  final String id;
  final String name;
  final String locale;
  const AiEdgeVoice({required this.id, required this.name, required this.locale});
}

/// Edge TTS 播报客户端：自有 Dart 实现 WebSocket 协议
/// （api.msedgeservices.com 朗读端点），无 Key、无额度，
/// 返回 mp3 字节。非官方接口偶发 403/断流，调用方失败回落
/// 系统 TTS，不做唯一通道。
class AiEdgeTts {
  // Edge 朗读端点的公开客户端令牌（浏览器内置值，非用户凭据）。
  static const _clientToken = '6A5AA1D4EAFF4E9FB37E23D68491D6F4';
  static const _chromiumVersion = '143.0.3650.75';
  static const _endpoint = 'wss://api.msedgeservices.com/tts/cognitiveservices/websocket/v1';

  static const List<AiEdgeVoice> voices = [
    AiEdgeVoice(id: 'zh-CN-XiaoxiaoNeural', name: '晓晓 · 女声温柔', locale: 'zh-CN'),
    AiEdgeVoice(id: 'zh-CN-XiaoyiNeural', name: '晓伊 · 女声活泼', locale: 'zh-CN'),
    AiEdgeVoice(id: 'zh-CN-YunjianNeural', name: '云健 · 男声沉稳', locale: 'zh-CN'),
    AiEdgeVoice(id: 'zh-CN-YunxiNeural', name: '云希 · 男声阳光', locale: 'zh-CN'),
    AiEdgeVoice(id: 'zh-CN-YunxiaNeural', name: '云夏 · 少年男声', locale: 'zh-CN'),
    AiEdgeVoice(id: 'zh-CN-YunyangNeural', name: '云扬 · 新闻男声', locale: 'zh-CN'),
    AiEdgeVoice(id: 'zh-CN-liaoning-XiaobeiNeural', name: '晓贝 · 东北话', locale: 'zh-CN'),
    AiEdgeVoice(id: 'zh-CN-shaanxi-XiaoniNeural', name: '晓妮 · 陕西话', locale: 'zh-CN'),
    AiEdgeVoice(id: 'zh-HK-HiuGaaiNeural', name: '曉佳 · 粤语女声', locale: 'zh-HK'),
    AiEdgeVoice(id: 'zh-HK-WanLungNeural', name: '雲龍 · 粤语男声', locale: 'zh-HK'),
    AiEdgeVoice(id: 'zh-TW-HsiaoChenNeural', name: '曉臻 · 台湾女声', locale: 'zh-TW'),
    AiEdgeVoice(id: 'zh-TW-YunJheNeural', name: '雲哲 · 台湾男声', locale: 'zh-TW'),
    AiEdgeVoice(id: 'en-US-AriaNeural', name: 'Aria · English female', locale: 'en-US'),
    AiEdgeVoice(id: 'en-US-GuyNeural', name: 'Guy · English male', locale: 'en-US'),
    AiEdgeVoice(id: 'ja-JP-NanamiNeural', name: '七海 · 日本語', locale: 'ja-JP'),
    AiEdgeVoice(id: 'ko-KR-SunHiNeural', name: '선희 · 한국어', locale: 'ko-KR'),
  ];

  /// 没选过音色时按系统语言给默认音色。
  static String defaultVoiceId(String languageCode) => switch (languageCode) {
    'en' => 'en-US-AriaNeural',
    'ja' => 'ja-JP-NanamiNeural',
    'ko' => 'ko-KR-SunHiNeural',
    _ => 'zh-CN-XiaoxiaoNeural',
  };

  static AiEdgeVoice voiceById(String id, String languageCode) =>
      voices.where((v) => v.id == id).firstOrNull ?? voices.firstWhere((v) => v.id == defaultVoiceId(languageCode));

  /// 合成一段文本为 mp3。失败抛异常，调用方回落系统 TTS；
  /// 偶发 403 先重试一次再放弃。
  static Future<Uint8List> synthesize(String text, {required String voiceId}) async {
    Object? lastError;
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        return await _synthesizeOnce(text, voiceId: voiceId);
      } catch (e) {
        lastError = e;
        LogUtil.v('Edge TTS 合成失败 attempt=$attempt: $e', tag: 'AiEdgeTts');
        if (attempt == 0) await Future<void>.delayed(const Duration(milliseconds: 600));
      }
    }
    throw StateError('Edge TTS 合成失败: $lastError');
  }

  static Future<Uint8List> _synthesizeOnce(String text, {required String voiceId}) async {
    final voice = voices.where((v) => v.id == voiceId).firstOrNull;
    final locale = voice?.locale ?? 'zh-CN';
    final connectionId = _randomHex32();
    final url =
        '$_endpoint?Ocp-Apim-Subscription-Key=$_clientToken'
        '&ConnectionId=$connectionId'
        '&Sec-MS-GEC=${_secMsGec()}'
        '&Sec-MS-GEC-Version=1-$_chromiumVersion';
    final ws = await WebSocket.connect(
      url,
      headers: {
        'User-Agent':
            'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
            '(KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36 Edg/143.0.0.0',
        'Origin': 'chrome-extension://jdiccldimpdaibmpdkjnbmckianbfold',
        'Pragma': 'no-cache',
        'Cache-Control': 'no-cache',
        'Accept-Encoding': 'gzip, deflate, br',
        'Accept-Language': 'en-US,en;q=0.9',
        'Cookie': 'muid=${_randomHex32().toUpperCase()};',
      },
    ).timeout(const Duration(seconds: 8));
    try {
      ws.add(
        'X-Timestamp:${_timestamp()}\r\n'
        'Content-Type:application/json; charset=utf-8\r\n'
        'Path:speech.config\r\n\r\n'
        '{"context":{"synthesis":{"audio":{"metadataoptions":'
        '{"sentenceBoundaryEnabled":"false","wordBoundaryEnabled":"false"},'
        '"outputFormat":"audio-24khz-48kbitrate-mono-mp3"}}}}',
      );
      ws.add(
        'X-RequestId:$connectionId\r\n'
        'Content-Type:application/ssml+xml\r\n'
        'X-Timestamp:${_timestamp()}Z\r\n'
        'Path:ssml\r\n\r\n'
        "<speak version='1.0' xmlns='http://www.w3.org/2001/10/synthesis' "
        "xml:lang='$locale'><voice name='$voiceId'>"
        "<prosody pitch='+0Hz' rate='+5%' volume='+0%'>${_escapeXml(text)}</prosody>"
        '</voice></speak>',
      );
      final audio = BytesBuilder(copy: false);
      var turnEnded = false;
      await for (final message in ws.timeout(const Duration(seconds: 15))) {
        if (message is String) {
          if (message.contains('Path:turn.end')) {
            turnEnded = true;
            break;
          }
        } else if (message is List<int>) {
          // 二进制帧：2 字节大端头长 + 文本头 + mp3 数据。
          if (message.length < 2) continue;
          final headerLength = (message[0] << 8) | message[1];
          if (message.length < 2 + headerLength) continue;
          final header = utf8.decode(message.sublist(2, 2 + headerLength), allowMalformed: true);
          if (!header.contains('Path:audio')) continue;
          audio.add(message.sublist(2 + headerLength));
        }
      }
      final bytes = audio.takeBytes();
      if (bytes.isEmpty) throw StateError('Edge TTS 返回空音频');
      // 连接中途断开时 await for 会正常结束、bytes 是半截 mp3，
      // 不校验就会播一半突然断。没收到 turn.end 一律算失败，
      // 走重试/回落系统 TTS，绝不把半截音频当成功。
      if (!turnEnded) throw StateError('Edge TTS 合成未完成（连接中断，${bytes.length} 字节）');
      // 截断兜底：48kbps 下中文约 1100 字节/字、英文约
      // 350 字节/字，低于 300 字节/字必是合成被截断，
      // 按失败走重试/回落，绝不播半句话。
      if (text.length >= 8 && bytes.length < text.length * 300) {
        throw StateError('Edge TTS 合成疑似截断（${text.length} 字仅 ${bytes.length} 字节）');
      }
      return bytes;
    } finally {
      unawaited(ws.close().catchError((_) => ws));
    }
  }

  /// Sec-MS-GEC：Windows 文件时间（取整到 5 分钟）拼客户端
  /// 令牌做 SHA-256，大写十六进制。本机时钟偏差过大时服务端
  /// 会 403，重试与回落兜底。
  static String _secMsGec() {
    var ticks = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000 + 11644473600;
    ticks -= ticks % 300;
    ticks *= 10000000;
    return sha256.convert(utf8.encode('$ticks$_clientToken')).toString().toUpperCase();
  }

  static String _randomHex32() {
    final random = Random.secure();
    return List.generate(16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  }

  static String _timestamp() {
    final n = DateTime.now().toUtc();
    const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    String p(int v) => v.toString().padLeft(2, '0');
    return '${days[n.weekday - 1]} ${months[n.month - 1]} ${p(n.day)} ${n.year} '
        '${p(n.hour)}:${p(n.minute)}:${p(n.second)} GMT+0000 (Coordinated Universal Time)';
  }

  static String _escapeXml(String text) =>
      text.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;').replaceAll('"', '&quot;').replaceAll("'", '&apos;');
}
