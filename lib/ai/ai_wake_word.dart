import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import '../util/log_util.dart';
import 'ai_audio_hub.dart';
import 'ai_sherpa_bindings.dart';

/// 语音唤醒（sherpa-onnx KWS，中文 zipformer int8 模型约 5MB，
/// Apache-2.0）。App 前台任意页面常听，听到「你好V仔」回调。
///
/// 从音频总线的同一条 PCM 流取帧：对话期逻辑暂停（不处理帧、
/// 防自触发），采集本身不断、不用让麦——ASR/VAD 与唤醒共用
/// 一路麦克风，安卓抢麦问题从结构上消失。
/// 默认关，用户在 AI 设置里开启才启动。启动失败静默降级。
///
/// 状态机（本次冲突的根源修复）：旧实现 _paused 是裸 bool，
/// start() 异步解压模型期间对话展开调用 pause() 置 true，
/// start() 后半段又无条件写 _paused=false 把暂停覆盖掉，
/// 于是对话中唤醒仍在处理帧：听到用户说话/TTS 就反复
/// onWake 抢对话，表现为开了唤醒无法对话。现在暂停是
/// 独立的 _pauseRequested 意图位，start 完成时按意图位
/// 落状态、绝不覆盖；start/stop 用代次失效在途操作，
/// stop 后迟到的 start 完成回调自己退订不常听。
class AiWakeWord {
  AiWakeWord._();
  static final AiWakeWord instance = AiWakeWord._();

  static const wakePhrase = '你好V仔';
  // 唤醒词拼音 token 序列（模型 tokens 表）：V 按「维/威」两种读法各一条，提高命中。
  static const _keyword = 'n ǐ h ǎo w éi z ǎi @你好V仔\nn ǐ h ǎo w ēi z ǎi @你好V仔';

  sherpa.KeywordSpotter? _spotter;
  sherpa.OnlineStream? _stream;
  StreamSubscription<AiAudioFrame>? _sub;

  /// 用户开关希望常听（start 置 true，stop 清）。
  bool _wantRunning = false;

  /// 对话期暂停意图：pause 置 true、resume 清。start 在途
  /// 完成时只读它决定是否处理帧，永不写它。
  bool _pauseRequested = false;

  /// 启停代次：stop/新 start 自增，在途旧操作完成时比对失效。
  int _gen = 0;
  Future<bool>? _starting;
  DateTime? _lastWakeAt;

  void Function()? onWake;

  bool get running => _spotter != null && _sub != null;
  bool get paused => _pauseRequested;

  Future<bool> start() {
    _wantRunning = true;
    if (running) return Future<bool>.value(true);
    final pending = _starting;
    if (pending != null) {
      // 在途 start 可能已被 stop 作废（开关快速关→开）：它
      // 完成后若仍希望常听就再启一次，不把这次 start 吞掉。
      return pending.then((ok) => ok || running || !_wantRunning ? ok : start());
    }
    final gen = ++_gen;
    final future = _start(gen);
    _starting = future;
    unawaited(
      future.whenComplete(() {
        if (identical(_starting, future)) _starting = null;
      }),
    );
    return future;
  }

  Future<bool> _start(int gen) async {
    try {
      if (_spotter == null) {
        final dir = await getApplicationSupportDirectory();
        final encoder = await _extract('assets/models/kws_encoder.onnx', '${dir.path}/kws_encoder.onnx');
        final decoder = await _extract('assets/models/kws_decoder.onnx', '${dir.path}/kws_decoder.onnx');
        final joiner = await _extract('assets/models/kws_joiner.onnx', '${dir.path}/kws_joiner.onnx');
        final tokens = await _extract('assets/models/kws_tokens.txt', '${dir.path}/kws_tokens.txt');
        if (gen != _gen || !_wantRunning) return false;
        ensureSherpaBindings();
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
      }
      spotterReset();
      final sub = await AiAudioHub.instance.listen(_onFrame);
      if (gen != _gen || !_wantRunning) {
        // 启动期间被 stop：订阅刚回来就退掉，别常听。
        await sub?.cancel();
        return false;
      }
      if (sub == null) {
        LogUtil.v('AI 唤醒无麦克风权限，未启动', tag: 'AiWake');
        return false;
      }
      _sub = sub;
      LogUtil.v('AI 语音唤醒已启动（$wakePhrase，总线 PCM，paused=$_pauseRequested）', tag: 'AiWake');
      return true;
    } catch (e) {
      LogUtil.e('AI 唤醒启动失败: $e', tag: 'AiWake');
      if (gen == _gen) await stop();
      return false;
    }
  }

  void spotterReset() {
    final spotter = _spotter;
    final stream = _stream;
    if (spotter != null && stream != null) {
      try {
        spotter.reset(stream);
      } catch (_) {}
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

  void _onFrame(AiAudioFrame frame) {
    final spotter = _spotter;
    final stream = _stream;
    // 对话期暂停意图一置位立刻不处理帧，包括 start 在途
    // 刚订阅上来的帧——暂停不依赖 start 是否已完成。
    if (spotter == null || stream == null || _pauseRequested || !_wantRunning) return;
    try {
      stream.acceptWaveform(samples: frame.samples, sampleRate: 16000);
      while (spotter.isReady(stream)) {
        spotter.decode(stream);
      }
      final keyword = spotter.getResult(stream).keyword;
      if (keyword.isNotEmpty) {
        spotter.reset(stream);
        // 命中先自暂停再回调展开对话：回调链再长也不会在
        // 对话展开前被下一帧重复命中抢话；缩回时 resume 恢复。
        final now = DateTime.now();
        if (_lastWakeAt != null && now.difference(_lastWakeAt!) < const Duration(milliseconds: 1500)) return;
        _lastWakeAt = now;
        _pauseRequested = true;
        LogUtil.v('AI 唤醒命中: $keyword', tag: 'AiWake');
        onWake?.call();
      }
    } catch (e) {
      LogUtil.e('AI 唤醒推理出错，停止: $e', tag: 'AiWake');
      unawaited(stop());
    }
  }

  /// 对话期逻辑暂停：同步置意图位，不处理帧防自触发。
  /// 采集不断，ASR/VAD 继续用同一条 PCM 流，不存在让麦/抢麦。
  void pause() {
    _pauseRequested = true;
    spotterReset();
  }

  /// 缩回悬浮后恢复常听。只清暂停意图并确保已启动；
  /// 对话还开着时调用方（悬浮层状态机）不会走到这里。
  void resume() {
    _pauseRequested = false;
    spotterReset();
    if (_wantRunning && !running) unawaited(start());
  }

  Future<void> stop() async {
    _wantRunning = false;
    _pauseRequested = false;
    _gen++;
    final sub = _sub;
    _sub = null;
    await sub?.cancel();
    try {
      _stream?.free();
    } catch (_) {}
    _stream = null;
    try {
      _spotter?.free();
    } catch (_) {}
    _spotter = null;
  }
}
