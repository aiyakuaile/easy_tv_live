import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import '../util/log_util.dart';

/// Silero VAD 语音门控（sherpa-onnx，模型 0.64MB MIT）。
///
/// 系统 ASR（speech_to_text）拿不到 PCM、降噪后的音频也喂不回去，
/// 所以 RNNoise/DeepFilterNet 这类降噪对识别链路无从下手；成熟
/// 做法是并行一路麦克风 PCM 过神经 VAD，只把「真有人声」作为
/// 转写可信的门：风扇等持续环境噪音 Silero 不判人声，ASR 被
/// 噪音误识别出的文字没有 VAD 人声佐证就挡下。
///
/// 只在桌面端启用：Windows/macOS/Linux 麦克风共享模式可与系统
/// 识别并行采集；移动端双路抢麦易冲突，那边继续用文本门限。
/// 启动失败（无权限/设备占用/模型异常）静默降级为不可用，
/// 调用方回落原有门限，不阻塞识别。
class AiVadGate {
  static bool get supported => Platform.isWindows || Platform.isMacOS || Platform.isLinux;

  static bool _bindingsReady = false;

  final AudioRecorder _recorder = AudioRecorder();
  sherpa.VoiceActivityDetector? _vad;
  StreamSubscription<Uint8List>? _sub;
  bool _starting = false;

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

  /// 人声持续确认回调（本会话累计首次越过 300ms 时触发一次），
  /// 页面思考期据此立即打断，不必等 ASR 出字。
  void Function()? onSpeechConfirmed;
  bool _confirmedFired = false;

  // —— 环境噪音基线：窗口 RMS dB 环形样本，低分位即持续底噪 ——
  final List<double> _recentDb = [];
  static const _maxDbSamples = 600; // 32ms/窗 ≈ 19 秒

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
    _confirmedFired = false;
  }

  Future<bool> start() async {
    if (!supported || available) return available;
    if (_starting) return false;
    _starting = true;
    try {
      if (!await _recorder.hasPermission(request: false)) {
        LogUtil.v('AI VAD 无麦克风权限，门控降级', tag: 'AiVad');
        return false;
      }
      final modelPath = await _extractModel();
      if (!_bindingsReady) {
        sherpa.initBindings();
        _bindingsReady = true;
      }
      _vad = sherpa.VoiceActivityDetector(
        config: sherpa.VadModelConfig(
          sileroVad: sherpa.SileroVadModelConfig(
            model: modelPath,
            // 风扇场景门限略严于默认 0.5；最短人声 0.15s 保住
            // 「停」这类短指令，静默 0.4s 判定说完。
            threshold: 0.55,
            minSilenceDuration: 0.4,
            minSpeechDuration: 0.15,
            windowSize: 512,
            maxSpeechDuration: 30,
          ),
          sampleRate: 16000,
          numThreads: 1,
          debug: false,
        ),
        bufferSizeInSeconds: 30,
      );
      final stream = await _recorder.startStream(
        const RecordConfig(
          encoder: AudioEncoder.pcm16bits,
          sampleRate: 16000,
          numChannels: 1,
          // 平台支持时开回声消除+噪音抑制：播报期 VAD 少被
          // 自己的 TTS 触发，风扇底噪也先压一层再进 VAD。
          echoCancel: true,
          noiseSuppress: true,
        ),
      );
      _sub = stream.listen(
        _onPcm,
        onError: (Object e) {
          LogUtil.e('AI VAD 采集出错，门控降级: $e', tag: 'AiVad');
          unawaited(stop());
        },
      );
      LogUtil.v('AI VAD 门控已启动（Silero）', tag: 'AiVad');
      return true;
    } catch (e) {
      LogUtil.e('AI VAD 启动失败，门控降级: $e', tag: 'AiVad');
      await stop();
      return false;
    } finally {
      _starting = false;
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

  void _onPcm(Uint8List bytes) {
    final vad = _vad;
    if (vad == null) return;
    final view = ByteData.sublistView(bytes);
    for (var i = 0; i + 1 < bytes.length; i += 2) {
      _pending.add(view.getInt16(i, Endian.little) / 32768.0);
    }
    while (_pending.length >= 512) {
      final window = Float32List.fromList(_pending.sublist(0, 512));
      _pending.removeRange(0, 512);
      _trackLevel(window);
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
        if (!_confirmedFired && sessionSpeech >= const Duration(milliseconds: 300)) {
          _confirmedFired = true;
          onSpeechConfirmed?.call();
        }
      }
    }
  }

  void _trackLevel(Float32List window) {
    var sum = 0.0;
    for (final s in window) {
      sum += s * s;
    }
    final rms = math.sqrt(sum / window.length);
    final db = rms <= 0 ? -90.0 : 20 * (math.log(rms) / math.ln10);
    _recentDb.add(db);
    if (_recentDb.length > _maxDbSamples) _recentDb.removeAt(0);
  }

  Future<void> stop() async {
    await _sub?.cancel();
    _sub = null;
    try {
      await _recorder.stop();
    } catch (_) {}
    _vad?.free();
    _vad = null;
    speechActive = false;
    _pending.clear();
  }

  Future<void> dispose() async {
    await stop();
    await _recorder.dispose();
  }
}
