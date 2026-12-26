import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import '../util/log_util.dart';

/// 语音唤醒（sherpa-onnx KWS，中文 zipformer int8 模型约 5MB，
/// Apache-2.0）。App 前台任意页面常听，听到「你好V仔」回调；
/// 对话期暂停（防 AI 自己的播报/用户对话自触发），离开对话恢复。
/// 默认关，用户在 AI 设置里开启才启动麦克风采集。
/// 启动失败（无权限/模型异常）静默降级，不阻塞应用。
class AiWakeWord {
  AiWakeWord._();
  static final AiWakeWord instance = AiWakeWord._();

  static const wakePhrase = '你好V仔';
  // 唤醒词拼音 token 序列（模型 tokens 表）：V 按「维/威」两种读法各一条，提高命中。
  static const _keyword = 'n ǐ h ǎo w éi z ǎi @你好V仔\nn ǐ h ǎo w ēi z ǎi @你好V仔';

  final AudioRecorder _recorder = AudioRecorder();
  sherpa.KeywordSpotter? _spotter;
  sherpa.OnlineStream? _stream;
  StreamSubscription<Uint8List>? _sub;
  bool _starting = false;
  bool _paused = false;
  static bool _bindingsReady = false;

  void Function()? onWake;

  bool get running => _spotter != null && _sub != null;
  bool get paused => _paused;

  Future<bool> start() async {
    if (running) return true;
    if (_starting) return false;
    _starting = true;
    try {
      if (!await _recorder.hasPermission(request: true)) {
        LogUtil.v('AI 唤醒无麦克风权限，未启动', tag: 'AiWake');
        return false;
      }
      final dir = await getApplicationSupportDirectory();
      final encoder = await _extract('assets/models/kws_encoder.onnx', '${dir.path}/kws_encoder.onnx');
      final decoder = await _extract('assets/models/kws_decoder.onnx', '${dir.path}/kws_decoder.onnx');
      final joiner = await _extract('assets/models/kws_joiner.onnx', '${dir.path}/kws_joiner.onnx');
      final tokens = await _extract('assets/models/kws_tokens.txt', '${dir.path}/kws_tokens.txt');
      if (!_bindingsReady) {
        sherpa.initBindings();
        _bindingsReady = true;
      }
      final keywordBytes = utf8.encode(_keyword);
      _spotter = sherpa.KeywordSpotter(
        sherpa.KeywordSpotterConfig(
          model: sherpa.OnlineModelConfig(
            transducer: sherpa.OnlineTransducerModelConfig(encoder: encoder, decoder: decoder, joiner: joiner),
            tokens: tokens,
            numThreads: 1,
            debug: false,
          ),
          keywordsBuf: _keyword,
          keywordsBufSize: keywordBytes.length,
          // 阈值略严于默认 0.25：节目声音误唤醒是头号风险。
          keywordsThreshold: 0.35,
        ),
      );
      _stream = _spotter!.createStream();
      final pcm = await _recorder.startStream(
        const RecordConfig(encoder: AudioEncoder.pcm16bits, sampleRate: 16000, numChannels: 1, echoCancel: true, noiseSuppress: true),
      );
      _sub = pcm.listen(
        _onPcm,
        onError: (Object e) {
          LogUtil.e('AI 唤醒采集出错，停止: $e', tag: 'AiWake');
          unawaited(stop());
        },
      );
      LogUtil.v('AI 语音唤醒已启动（$wakePhrase）', tag: 'AiWake');
      return true;
    } catch (e) {
      LogUtil.e('AI 唤醒启动失败: $e', tag: 'AiWake');
      await stop();
      return false;
    } finally {
      _starting = false;
    }
  }

  Future<String> _extract(String asset, String path) async {
    final file = File(path);
    final data = await rootBundle.load(asset);
    if (!await file.exists() || await file.length() != data.lengthInBytes) {
      await file.writeAsBytes(data.buffer.asUint8List(), flush: true);
    }
    return path;
  }

  void _onPcm(Uint8List bytes) {
    final spotter = _spotter;
    final stream = _stream;
    if (spotter == null || stream == null || _paused) return;
    final view = ByteData.sublistView(bytes);
    final samples = Float32List(bytes.length ~/ 2);
    for (var i = 0; i < samples.length; i++) {
      samples[i] = view.getInt16(i * 2, Endian.little) / 32768.0;
    }
    try {
      stream.acceptWaveform(samples: samples, sampleRate: 16000);
      while (spotter.isReady(stream)) {
        spotter.decode(stream);
      }
      final keyword = spotter.getResult(stream).keyword;
      if (keyword.isNotEmpty) {
        LogUtil.v('AI 唤醒命中: $keyword', tag: 'AiWake');
        spotter.reset(stream);
        onWake?.call();
      }
    } catch (e) {
      LogUtil.e('AI 唤醒推理出错，停止: $e', tag: 'AiWake');
      unawaited(stop());
    }
  }

  /// 对话期暂停：不喂 PCM（采集保持，恢复零延迟），防自触发。
  void pause() => _paused = true;
  void resume() {
    _paused = false;
    final spotter = _spotter;
    final stream = _stream;
    if (spotter != null && stream != null) {
      try {
        spotter.reset(stream);
      } catch (_) {}
    }
  }

  Future<void> stop() async {
    await _sub?.cancel();
    _sub = null;
    try {
      await _recorder.stop();
    } catch (_) {}
    try {
      _stream?.free();
    } catch (_) {}
    _stream = null;
    try {
      _spotter?.free();
    } catch (_) {}
    _spotter = null;
    _paused = false;
  }
}
