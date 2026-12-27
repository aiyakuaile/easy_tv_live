import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:record/record.dart';

import '../util/log_util.dart';

/// 一帧麦克风 PCM（16kHz 单声道，样本已归一化到 -1..1）。
class AiAudioFrame {
  final Float32List samples;

  /// 本帧 RMS 电平 dBFS。
  final double levelDb;

  const AiAudioFrame(this.samples, this.levelDb);

  /// 给页面电平条/打断音量判定用的 0..10 标度：
  /// -45dB≈2.5（太小）、-30dB≈5（正常说话）、-27dB≈5.5（开口打断）。
  double get level => ((levelDb + 60) / 6).clamp(0.0, 10.0);
}

/// 全应用唯一麦克风采集：一条 16k PCM 流分发给唤醒词 KWS、
/// Silero VAD、云端识别录音三个订阅方。以前三者各开一路采集，
/// 安卓上互相抢麦（唤醒占麦时系统识别只收到静音）；现在只有
/// 一个 AudioRecorder，谁都不用让麦，对话期唤醒只是逻辑暂停
/// 不处理帧，采集本身不断。
///
/// 麦克状态机（本次冲突的根源修复）：启停全部串行化到一条
/// transition 链上，任何时刻只有一个 start/stop 在执行。
/// 旧实现 stop 是裸 async：最后一个订阅方离开触发 stop 后，
/// 新订阅方立刻进来会与 recorder.stop() 并行 startStream，
/// record 插件状态被打乱，表现为开了唤醒就对话没声音；
/// 引用计数用裸 int 增减，重复取消/失败回滚还会把计数
/// 减穿，导致有人订阅却停采集。现在订阅方以 token 集合
/// 记账（重复取消无副作用），stop 执行前复查集合非空就
/// 放弃，stop 执行中进来的订阅方排队等 stop 完成再启动。
class AiAudioHub {
  AiAudioHub._();
  static final AiAudioHub instance = AiAudioHub._();

  final AudioRecorder _recorder = AudioRecorder();
  final StreamController<AiAudioFrame> _frames = StreamController<AiAudioFrame>.broadcast();

  /// 当前订阅方 token 集合。集合非空 = 应该采集，空 = 应该停。
  final Set<Object> _tokens = {};
  StreamSubscription<Uint8List>? _recorderSub;
  bool _capturing = false;

  /// 最近收到 PCM 帧的时刻与采集启动时刻：流静默死亡
  /// （系统回收/音频焦点切换后不再来帧也不报 done）时
  /// _capturing 仍为 true，旧 listen() 直接返回成功，
  /// 页面显示聆听实际没录音。靠帧新鲜度判死并重启。
  DateTime? _lastFrameAt;
  DateTime? _captureStartedAt;
  Timer? _watchdog;

  /// 采集代次：每次真正停/出错自增，旧 stream 的 onDone/onError
  /// 回调据此识别自己已过期，不误杀新一轮采集。
  int _captureGen = 0;

  /// 启停串行链：所有 transition 依次执行，绝不并行。
  Future<void> _transition = Future<void>.value();

  bool get capturing => _capturing;

  /// 当前订阅方数量（日志/诊断用）。
  int get listenerCount => _tokens.length;

  Stream<AiAudioFrame> get frames => _frames.stream;

  /// 订阅并确保采集启动。采集起不来返回 null（权限/设备问题，
  /// 调用方据此提示或降级），订阅方不用自己管引用计数。
  /// [requestPermission] 为 true 时无权限会弹系统授权（主聆听/
  /// 开启唤醒时）；VAD 这类旁路传 false，没权限就静默失败
  /// 降级，不抢着弹窗。
  Future<StreamSubscription<AiAudioFrame>?> listen(
    void Function(AiAudioFrame frame) onFrame, {
    bool requestPermission = true,
    void Function(Object error)? onError,
  }) async {
    final token = Object();
    _tokens.add(token);
    final sub = _frames.stream.listen(onFrame, onError: onError);
    final ok = await _enqueue(() => _startIfNeeded(requestPermission: requestPermission));
    if (!ok || !_tokens.contains(token)) {
      _tokens.remove(token);
      await sub.cancel();
      _scheduleStopIfIdle();
      return null;
    }
    // 包一层：取消时摘 token，最后一个离开排队停采集释放麦克风。
    return _HubSubscription(sub, () {
      if (_tokens.remove(token)) _scheduleStopIfIdle();
    });
  }

  /// 把一次启停动作排到串行链尾，返回其结果。链本身吞掉异常，
  /// 一次失败不堵死后续启停。
  Future<bool> _enqueue(Future<bool> Function() action) {
    final result = _transition.then((_) => action());
    _transition = result.then((_) {}, onError: (_) {});
    return result;
  }

  void _scheduleStopIfIdle() {
    unawaited(
      _enqueue(() async {
        // 执行时复查：期间又有订阅方进来就不停，采集不断。
        if (_tokens.isNotEmpty) return true;
        await _stopCapture();
        return false;
      }),
    );
  }

  /// 采集流是否已静默死亡：启动后 1.8 秒仍无帧，或帧间隔
  /// 超过 1.8 秒（正常帧间隔远小于此）。
  bool get _captureStale {
    if (!_capturing) return false;
    final ref = _lastFrameAt ?? _captureStartedAt;
    return ref != null && DateTime.now().difference(ref) >= const Duration(milliseconds: 1800);
  }

  /// 外部（聆听会话看门狗）发现无帧时请求重启采集。
  void restartCaptureIfStale() {
    if (_tokens.isEmpty || !_captureStale) return;
    unawaited(
      _enqueue(() async {
        if (_tokens.isEmpty || !_captureStale) return _capturing;
        LogUtil.v('AI 音频总线流已静默死亡，重启采集', tag: 'AiAudio');
        await _stopCapture();
        return _startIfNeeded(requestPermission: false);
      }),
    );
  }

  Future<bool> _startIfNeeded({required bool requestPermission}) async {
    if (_capturing && !_captureStale) return true;
    if (_capturing) await _stopCapture();
    if (_tokens.isEmpty) return false;
    try {
      if (!await _recorder.hasPermission(request: requestPermission)) {
        LogUtil.v('AI 音频总线无麦克风权限，未启动', tag: 'AiAudio');
        return false;
      }
      // 等权限期间订阅方全走了：别把麦克风打开没人用。
      if (_tokens.isEmpty) return false;
      final stream = await _recorder.startStream(
        const RecordConfig(
          encoder: AudioEncoder.pcm16bits,
          sampleRate: 16000,
          numChannels: 1,
          // 只开回声消除+自动增益，不开 OEM 噪音抑制：各厂商
          // NS 会把远处/弱辅音一起压掉、引入失真，流式模型
          // 反而更难认且容易句中判静默。风扇等持续噪音由
          // Silero VAD 门控和文本门限挡，不靠采集端硬压。
          echoCancel: true,
          noiseSuppress: false,
          autoGain: true,
          // 采集绝不抢音频焦点：record 默认 audioInterruption=pause，
          // 安卓端据此以 AUDIOFOCUS_GAIN 申请永久焦点，唤醒常听
          // 一开就把正在播放的视频顶成焦点丢失自动暂停（同应用
          // 两个焦点请求方也互抢）。唤醒/聆听只是旁路收音，
          // 焦点归播放器；来电等真打断靠流断开+看门狗重启兜底。
          audioInterruption: AudioInterruptionMode.none,
          // iOS 同理：playAndRecord 带 mixWithOthers，
          // 采集启动不打断视频声音（其余为插件默认项）。
          iosConfig: IosRecordConfig(
            categoryOptions: [
              IosAudioCategoryOption.mixWithOthers,
              IosAudioCategoryOption.defaultToSpeaker,
              IosAudioCategoryOption.allowBluetooth,
              IosAudioCategoryOption.allowBluetoothA2DP,
            ],
          ),
          // 安卓用语音识别专用音源：厂商为 ASR 调过增益/频响，
          // 默认音源正常音量远讲电平太低，要喊才判到人声。
          androidConfig: AndroidRecordConfig(audioSource: AndroidAudioSource.voiceRecognition),
        ),
      );
      _capturing = true;
      _captureStartedAt = DateTime.now();
      _lastFrameAt = null;
      _watchdog?.cancel();
      _watchdog = Timer.periodic(const Duration(milliseconds: 700), (_) => restartCaptureIfStale());
      final gen = ++_captureGen;
      _recorderSub = stream.listen(
        _onPcm,
        onError: (Object e) {
          if (gen != _captureGen) return;
          LogUtil.e('AI 音频总线采集出错: $e', tag: 'AiAudio');
          unawaited(
            _enqueue(() async {
              if (gen == _captureGen) await _stopCapture();
              return false;
            }),
          );
        },
        onDone: () {
          if (gen != _captureGen) return;
          // 非主动停止却断流（设备被系统回收等）：清状态，
          // 还有订阅方时排队重启一次，别让对话对着死流空听。
          LogUtil.v('AI 音频总线采集流结束，订阅方 ${_tokens.length} 个', tag: 'AiAudio');
          unawaited(
            _enqueue(() async {
              if (gen != _captureGen) return _capturing;
              await _stopCapture();
              if (_tokens.isEmpty) return false;
              await Future<void>.delayed(const Duration(milliseconds: 300));
              return _startIfNeeded(requestPermission: false);
            }),
          );
        },
      );
      LogUtil.v('AI 音频总线已启动（16k PCM 单路分发，订阅方 ${_tokens.length} 个）', tag: 'AiAudio');
      // 启动期间订阅方全走了：排队停，别留麦克风常开。
      if (_tokens.isEmpty) _scheduleStopIfIdle();
      return true;
    } catch (e) {
      LogUtil.e('AI 音频总线启动失败: $e', tag: 'AiAudio');
      await _stopCapture();
      return false;
    }
  }

  /// 软件自动增益（慢速 AGC）：系统 AGC 各厂商口径不一，
  /// 正常音量远讲常只有 -40dBFS 上下，VAD/云端都难认。
  /// 按帧峰值平滑调整增益把人声抬到可用电平，最高 +16dB；
  /// 太安静的帧（纯底噪）不抬，免得把风扇放大喂给 VAD。
  double _gain = 1.0;

  void _onPcm(Uint8List bytes) {
    if (bytes.length < 2) return;
    _lastFrameAt = DateTime.now();
    final view = ByteData.sublistView(bytes);
    final samples = Float32List(bytes.length ~/ 2);
    var sum = 0.0;
    var peak = 0.0;
    for (var i = 0; i < samples.length; i++) {
      final s = view.getInt16(i * 2, Endian.little) / 32768.0;
      samples[i] = s;
      sum += s * s;
      if (s.abs() > peak) peak = s.abs();
    }
    final rms = math.sqrt(sum / samples.length);
    final db = rms <= 0 ? -90.0 : 20 * (math.log(rms) / math.ln10);
    // 目标峰值 0.55；峰值过低且 RMS 在底噪区不追增益。
    if (peak > 0.004) {
      final target = (0.55 / peak).clamp(1.0, 6.3);
      // 降增益快（防爆音）、升增益慢（防底噪忽大忽小）。
      _gain += (target - _gain) * (target < _gain ? 0.5 : 0.04);
    }
    if (_gain > 1.01) {
      var gsum = 0.0;
      for (var i = 0; i < samples.length; i++) {
        samples[i] = (samples[i] * _gain).clamp(-1.0, 1.0);
        gsum += samples[i] * samples[i];
      }
      final grms = math.sqrt(gsum / samples.length);
      final gdb = grms <= 0 ? -90.0 : 20 * (math.log(grms) / math.ln10);
      if (!_frames.isClosed) _frames.add(AiAudioFrame(samples, gdb));
      return;
    }
    if (!_frames.isClosed) _frames.add(AiAudioFrame(samples, db));
  }

  /// 真正停采集。只在串行链内调用，执行期间不会有并行 start。
  Future<void> _stopCapture() async {
    _watchdog?.cancel();
    _watchdog = null;
    _captureGen++;
    final sub = _recorderSub;
    _recorderSub = null;
    await sub?.cancel();
    if (_capturing) {
      _capturing = false;
      try {
        await _recorder.stop();
      } catch (_) {}
      LogUtil.v('AI 音频总线已停（无订阅方）', tag: 'AiAudio');
    }
  }
}

class _HubSubscription implements StreamSubscription<AiAudioFrame> {
  _HubSubscription(this._inner, this._onCancel);
  final StreamSubscription<AiAudioFrame> _inner;
  final void Function() _onCancel;
  bool _cancelled = false;

  @override
  Future<void> cancel() async {
    if (_cancelled) return;
    _cancelled = true;
    await _inner.cancel();
    _onCancel();
  }

  @override
  void onData(void Function(AiAudioFrame data)? handleData) => _inner.onData(handleData);
  @override
  void onError(Function? handleError) => _inner.onError(handleError);
  @override
  void onDone(void Function()? handleDone) => _inner.onDone(handleDone);
  @override
  void pause([Future<void>? resumeSignal]) => _inner.pause(resumeSignal);
  @override
  void resume() => _inner.resume();
  @override
  bool get isPaused => _inner.isPaused;
  @override
  Future<E> asFuture<E>([E? futureValue]) => _inner.asFuture(futureValue);
}
