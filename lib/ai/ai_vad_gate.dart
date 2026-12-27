import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import '../util/log_util.dart';
import 'ai_audio_hub.dart';
import 'ai_sherpa_bindings.dart';

/// Silero VAD 语音门控（sherpa-onnx，模型 0.64MB MIT）。
///
/// 从音频总线的同一条 PCM 流取帧（不再单独开麦）：风扇等持续
/// 环境噪音 Silero 不判人声，噪音误触发的录音没有
/// VAD 人声佐证就挡下。
///
/// 全平台启用（总线单路采集，无抢麦问题）。启动失败（无权限/
/// 模型异常）静默降级为不可用，调用方回落文本门限，不阻塞识别。
class AiVadGate {
  static bool get supported => true;

  sherpa.VoiceActivityDetector? _vad;
  StreamSubscription<AiAudioFrame>? _sub;
  int _gen = 0;

  /// 门控是否在跑。false 时调用方不要用它挡转写（降级）。
  bool get available => _vad != null && _sub != null;

  /// 当前是否判到人声。
  bool speechActive = false;

  /// 最近一次判到人声的时刻。
  DateTime? lastSpeechAt;

  /// 本会话累计人声时长（markSessionStart 清零）。
  Duration sessionSpeech = Duration.zero;

  /// 本会话首次判到人声的时刻。
  DateTime? sessionFirstSpeechAt;

  // —— 环境噪音基线：帧电平 dB 环形样本，低分位即持续底噪 ——
  final List<double> _recentDb = [];
  static const _maxDbSamples = 600;

  /// 环境底噪基线 dBFS（样本不足返回 null）。风扇持续转时基线
  /// 随之抬高，持续低电平不算人声突起。
  double? get ambientBaselineDb {
    if (_recentDb.length < 60) return null;
    final sorted = [..._recentDb]..sort();
    return sorted[(sorted.length * 0.25).floor()];
  }

  /// 最近电平是否明显高出环境基线（真人声突起而非持续底噪）。
  bool get levelAboveAmbient {
    final base = ambientBaselineDb;
    if (base == null || _recentDb.isEmpty) return true;
    return _recentDb.last >= base + 8;
  }

  final List<double> _pending = [];

  void markSessionStart() {
    sessionSpeech = Duration.zero;
    sessionFirstSpeechAt = null;
  }

  /// 启停串行链：对话每轮 cancelListen 停 VAD、下一轮又启，
  /// 旧实现 stop 的 await 恢复后会把新会话刚建的 _vad/_sub
  /// 一并 free/置空，VAD 整轮不可用、开口判定回落电平，
  /// 表现为说话没反应。现在 start/stop 排队依次执行，
  /// stop 只动自己那一代的局部引用，绝不误杀新会话。
  Future<void> _lifecycle = Future<void>.value();

  Future<bool> start() {
    final result = _lifecycle.then((_) => _start());
    _lifecycle = result.then((_) {}, onError: (_) {});
    return result;
  }

  Future<bool> _start() async {
    if (available) return true;
    final gen = ++_gen;
    try {
      final modelPath = await _extractModel();
      if (gen != _gen) return false;
      ensureSherpaBindings();
      final vad = sherpa.VoiceActivityDetector(
        config: sherpa.VadModelConfig(
          sileroVad: sherpa.SileroVadModelConfig(
            model: modelPath,
            // 正常音量远讲概率偏低，门限放宽到 0.35（默认 0.5
            // 要大声才判人声）；风扇持续噪音 Silero 仍不判，
            // 靠神经判定而非电平。最短人声 0.1s 保短指令。
            threshold: 0.35,
            minSilenceDuration: 0.25,
            minSpeechDuration: 0.1,
            windowSize: 512,
            maxSpeechDuration: 30,
          ),
          sampleRate: 16000,
          numThreads: 1,
          debug: false,
        ),
        bufferSizeInSeconds: 30,
      );
      _vad = vad;
      // 旁路门控不弹窗要权限：没权限就降级，主聆听会去申请。
      final sub = await AiAudioHub.instance.listen(_onFrame, requestPermission: false);
      if (gen != _gen) {
        await sub?.cancel();
        if (identical(_vad, vad)) {
          _vad = null;
          vad.free();
        }
        return false;
      }
      if (sub == null) {
        LogUtil.v('AI VAD 无麦克风权限，门控降级', tag: 'AiVad');
        if (identical(_vad, vad)) _vad = null;
        vad.free();
        return false;
      }
      _sub = sub;
      LogUtil.v('AI VAD 门控已启动（Silero，总线 PCM）', tag: 'AiVad');
      return true;
    } catch (e) {
      LogUtil.e('AI VAD 启动失败，门控降级: $e', tag: 'AiVad');
      return false;
    }
  }

  Future<String> _extractModel() async {
    final dir = await getApplicationSupportDirectory();
    final file = File('${dir.path}/silero_vad.onnx');
    final data = await rootBundle.load('assets/models/silero_vad.onnx');
    if (!await file.exists() || await file.length() != data.lengthInBytes) {
      await file.writeAsBytes(data.buffer.asUint8List(), flush: true);
    }
    return file.path;
  }

  void _onFrame(AiAudioFrame frame) {
    final vad = _vad;
    if (vad == null) return;
    _recentDb.add(frame.levelDb);
    if (_recentDb.length > _maxDbSamples) _recentDb.removeAt(0);
    _pending.addAll(frame.samples);
    while (_pending.length >= 512) {
      final window = Float32List.fromList(_pending.sublist(0, 512));
      _pending.removeRange(0, 512);
      try {
        vad.acceptWaveform(window);
        speechActive = vad.isDetected();
        // 排空已完成段落，避免内部缓冲堆满。
        while (!vad.isEmpty()) {
          vad.pop();
        }
      } catch (e) {
        LogUtil.e('AI VAD 推理出错，门控降级: $e', tag: 'AiVad');
        unawaited(stop());
        return;
      }
      if (speechActive) {
        final now = DateTime.now();
        lastSpeechAt = now;
        sessionFirstSpeechAt ??= now;
        sessionSpeech += const Duration(milliseconds: 32);
      }
    }
  }

  Future<void> stop() {
    final result = _lifecycle.then((_) => _stop());
    _lifecycle = result.then((_) {}, onError: (_) {});
    return result;
  }

  Future<void> _stop() async {
    _gen++;
    // 只摘自己这一代的引用：串行链保证执行时没有并行 start，
    // 摘完再 await 取消订阅也不会碰到新会话的对象。
    final sub = _sub;
    _sub = null;
    final vad = _vad;
    _vad = null;
    speechActive = false;
    _pending.clear();
    await sub?.cancel();
    vad?.free();
  }

  Future<void> dispose() => stop();
}
