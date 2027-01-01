import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sp_util/sp_util.dart';
import 'package:video_player/video_player.dart';

import '../util/log_util.dart';
import 'ai_bailian_asr.dart';
import 'ai_edge_tts.dart';
import 'ai_local_tts.dart';
import 'ai_config.dart';
import 'ai_audio_hub.dart';
import 'ai_tinyasr_asr.dart';
import 'ai_vad_gate.dart';
import 'ai_whisper_asr.dart';

/// AI 页语音：阿里百炼 Qwen-Audio-ASR-Flash 实时流式识别（边说边出字）
/// + 短播报（系统 TTS / Edge TTS 可选档，Edge 失败回落系统）。
/// 本地只保留唤醒词与 Silero VAD：一条 PCM 流分发，VAD 判定
/// 开口与说完，开口后音频流式送百炼，partial 实时上屏纠正。
/// 风扇等持续噪音不判人声，不会送流；转写再过文本门限。
///
/// 系统 TTS 音色（本机枚举）：[id] 平台内唯一标识，[locale] 语言标记。
/// 语音识别失败分类，页面据此给可操作的提示（而非笼统「不可用」）。
enum AiVoiceFailure {
  none,

  /// 麦克风权限未给。
  permissionDenied,

  /// 语音识别还没配置（阿里百炼 API Key）。
  speechConfigMissing,

  /// 云端识别请求失败（网络/凭据/额度），细节看 lastErrorDetail。
  cloudFailed,

  /// 采集启动失败（设备占用/无麦克风）。
  listenFailed,

  /// 会话中途出错，细节看 [AiVoice.lastErrorDetail]。
  sessionError,
}

class AiTtsVoice {
  final String id;
  final String name;
  final String locale;
  const AiTtsVoice({required this.id, required this.name, required this.locale});
  bool get isChinese => locale.toLowerCase().startsWith('zh');
  String get languageCode => locale.toLowerCase().replaceAll('_', '-').split('-').first;
}

class AiVoice {
  static const _voiceKey = 'aiTtsVoiceId';

  /// 已选音色 id（空 = 系统默认），持久化本机。
  static String get selectedVoiceId => SpUtil.getString(_voiceKey, defValue: '') ?? '';
  static Future<void> setSelectedVoiceId(String id) async => SpUtil.putString(_voiceKey, id);

  /// 播报引擎：system 系统 TTS（默认）/ edge Edge 神经音色 /
  /// mili 本地中文音色 / neutts 本地多语言+克隆音色。
  /// 本地引擎模型未下载时播报回落系统音色，绝不卡启用。
  static const _ttsEngineKey = 'aiTtsEngine';
  static const _edgeVoiceKey = 'aiEdgeVoiceId';
  static String get ttsEngine {
    final v = SpUtil.getString(_ttsEngineKey, defValue: 'system') ?? 'system';
    return const ['edge', 'mili', 'neutts'].contains(v) ? v : 'system';
  }

  static Future<void> setTtsEngine(String engine) async =>
      SpUtil.putString(_ttsEngineKey, const ['edge', 'mili', 'neutts'].contains(engine) ? engine : 'system');

  /// Edge 音色 id（空 = 按系统语言默认）。
  static String get edgeVoiceId => SpUtil.getString(_edgeVoiceKey, defValue: '') ?? '';
  static Future<void> setEdgeVoiceId(String id) async => SpUtil.putString(_edgeVoiceKey, id);

  /// 系统语言（播报跟随系统走：zh 中文、ja 日文、en 英文…）。
  static String get systemLanguageCode => PlatformDispatcher.instance.locale.languageCode.toLowerCase();
  static String get systemLocaleTag {
    final l = PlatformDispatcher.instance.locale;
    final country = l.countryCode;
    return (country == null || country.isEmpty) ? l.languageCode : '${l.languageCode}-$country';
  }

  static Future<List<AiTtsVoice>> listVoices() async {
    try {
      List<AiTtsVoice> voices;
      if (Platform.isAndroid || Platform.isIOS) {
        final raw = await _ttsChannel.invokeListMethod<dynamic>('voices') ?? const [];
        voices = [
          for (final item in raw)
            if (item is Map)
              AiTtsVoice(id: '${item['id'] ?? ''}', name: '${item['name'] ?? item['id'] ?? ''}', locale: '${item['locale'] ?? ''}'),
        ].where((v) => v.id.isNotEmpty).toList();
      } else if (Platform.isWindows) {
        final r = await Process.run('powershell', [
          '-NoProfile',
          '-NonInteractive',
          '-Command',
          "Add-Type -AssemblyName System.Speech; "
              "(New-Object System.Speech.Synthesis.SpeechSynthesizer).GetInstalledVoices() | "
              "ForEach-Object { \$_.VoiceInfo.Name + '|' + \$_.VoiceInfo.Culture.Name }",
        ]);
        voices = [
          for (final line in '${r.stdout}'.split(RegExp(r'\r?\n')))
            if (line.contains('|'))
              AiTtsVoice(id: line.split('|').first.trim(), name: line.split('|').first.trim(), locale: line.split('|').last.trim()),
        ];
      } else if (Platform.isMacOS) {
        final r = await Process.run('say', ['-v', '?']);
        voices = [];
        for (final line in '${r.stdout}'.split('\n')) {
          final m = RegExp(r'^(\S+(?: \S+)*?)\s{2,}([a-z]{2}_[A-Z]{2})').firstMatch(line.trim());
          if (m != null) voices.add(AiTtsVoice(id: m.group(1)!, name: m.group(1)!, locale: m.group(2)!.replaceAll('_', '-')));
        }
      } else {
        // Linux：espeak/espeak-ng 音色表（spd-say 无音色枚举）。
        voices = [];
        for (final bin in ['espeak-ng', 'espeak']) {
          try {
            final r = await Process.run(bin, ['--voices']);
            for (final line in '${r.stdout}'.split('\n').skip(1)) {
              final parts = line.trim().split(RegExp(r'\s+'));
              if (parts.length >= 4) {
                voices.add(AiTtsVoice(id: '$bin:${parts[3]}', name: parts[3], locale: parts[1]));
              }
            }
            if (voices.isNotEmpty) break;
          } catch (_) {}
        }
      }
      // 音色 id 必须唯一：Linux espeak 多条音色 id 同为语言码（如 zh），
      // 直接进下拉会触发 DropdownButton value 重复断言。按 id 去重，
      // 保留第一条；空 id 已在各分支过滤，这里再兜一层。
      final seenIds = <String>{};
      voices = voices.where((v) => v.id.isNotEmpty && seenIds.add(v.id)).toList();
      final sys = systemLanguageCode;
      voices.sort((a, b) {
        final am = a.languageCode == sys, bm = b.languageCode == sys;
        if (am != bm) return am ? -1 : 1;
        return a.name.compareTo(b.name);
      });
      return voices;
    } catch (_) {
      return const [];
    }
  }

  static const _ttsChannel = MethodChannel('easy_tv_live/tts');

  bool _speaking = false;
  Process? _ttsProcess;
  void Function()? _onSpeakDone;

  bool get isListening => _audioSub != null;
  bool get isSpeaking => _speaking;

  /// Silero VAD 门控：判开口/说完，风扇噪音不触发上传。
  final AiVadGate vadGate = AiVadGate();

  /// 本会话 VAD 人声是否足以佐证转写可信。门控不可用时放行
  /// （降级回文本门限），可用时要求累计人声达到下限——持续
  /// 环境噪音误识别的文字拿不到这个佐证。
  bool get _vadTrustsTranscript => !vadGate.available || vadGate.sessionSpeech >= const Duration(milliseconds: 64);

  // —— 云端识别会话状态 ——
  StreamSubscription<AiAudioFrame>? _audioSub;
  int _sessionGen = 0;
  bool _sessionDoneFired = true;
  Duration _pauseFor = const Duration(seconds: 32);
  Timer? _silenceTimer;
  DateTime _sessionStartedAt = DateTime.now();
  void Function(String text, bool isFinal)? _resultCb;
  void Function()? _doneCb;
  void Function(AiVoiceFailure failure, String detail)? _onSessionError;
  void Function()? _onTranscribing;

  /// VAD 判到开口：页面据此取消「没说话」倒计时。
  void Function()? _speechStartCb;

  /// 误触发清段继续听：页面据此重新开始「没说话」倒计时，
  /// 与本层重置后的静默计时对齐。
  void Function()? _listenResetCb;

  /// 开口前预滚（最近约 1.5 秒）：VAD 判开口后先把预滚
  /// 补送百炼，不丢句首；没开口不送流，不耗识别额度。
  final List<Float32List> _preRoll = [];
  int _preRollSamples = 0;
  DateTime? _lastSpeechAt;
  bool _speechSeen = false;

  /// 最近约 1.2 秒帧电平窗口：判「有人说话」不能只信 VAD——
  /// 门限放宽（0.35）后环境声被软件 AGC 抬高，VAD 会在没人
  /// 说话、电平条纹丝不动时误判开口，取消没说话倒计时，
  /// 转写为空再清段重倒计时，页面还误报「声音有点小」。
  /// 真人声电平必然随音节起伏：峰谷差明显、峰值高出环境
  /// 基线；持续底噪电平是平的，波动门直接挡下。
  final List<({DateTime at, double db})> _levelWindow = [];

  /// 电平波动是否像真人声：近 0.7 秒峰值够得着（≥-50dBFS，
  /// 再低识别也听不清）、1.2 秒窗口峰谷差 ≥6dB、峰值高出
  /// 环境基线（无基线时以窗口谷值代替）≥5dB。
  bool get _levelFluctuating {
    if (_levelWindow.length < 3) return false;
    final now = _levelWindow.last.at;
    var peak = -90.0;
    var valley = 0.0;
    for (final sample in _levelWindow) {
      if (sample.db < valley) valley = sample.db;
      if (now.difference(sample.at) <= const Duration(milliseconds: 700) && sample.db > peak) {
        peak = sample.db;
      }
    }
    if (peak < -50) return false;
    final reference = vadGate.ambientBaselineDb ?? valley;
    return peak - valley >= 6 && peak - reference >= 5;
  }

  bool _transcribing = false;
  AiBailianAsrSession? _asr;

  /// 本地档（TinyASR / Whisper）：整段样本攒齐，静默后离线
  /// 转写；说话中每约 4 秒分段转写一次作 partial 滚动修正。
  bool _useLocal = false;
  bool _useTinyAsr = false;
  String _whisperModel = 'base';
  String _tinyasrLanguage = '';
  List<String> _contextPhrases = const [];
  final List<Float32List> _localChunks = [];
  DateTime? _lastPartialAt;
  bool _partialInFlight = false;

  String get _whisperLanguage => switch (systemLanguageCode) {
    'zh' => 'zh',
    'en' => 'en',
    _ => '',
  };

  /// 转写代次：打断监听转主聆听（新一轮）时自增，上一轮
  /// 回声转写迟到返回直接丢弃，不回头 teardown/reset 新一轮
  /// 会话——旧实现转主聆听只改静默阈值，会话还停在
  /// _transcribing 丢帧状态，页面显示聆听却一句都录不进去。
  int _transcribeGen = 0;

  /// 本会话最近收到音频帧的时刻（看门狗判采集流是否已死）。
  DateTime? _lastFrameAt;

  /// 最近一次识别失败分类（成功开始聆听后重置为 none）。
  AiVoiceFailure lastFailure = AiVoiceFailure.none;

  /// 失败细节，记日志也给页面拼提示。
  String lastErrorDetail = '';

  void _fail(AiVoiceFailure failure, String detail) {
    lastFailure = failure;
    lastErrorDetail = detail;
    LogUtil.e('AI 语音识别失败[$failure] $detail', tag: 'AiVoice');
  }

  /// 开始聆听：VAD 判开口/说完，整句上传云端转写后回调 final。
  /// 说话期间回调一次空 partial（页面保持「我在听」形态），
  /// 上传转写时回调 [onTranscribing] 显示识别中。
  /// [onDone] 在会话结束时回调一次；启动失败返回 false 且不
  /// 回调 [onDone]，原因看 [lastFailure]。
  Future<bool> startListen({
    required void Function(String text, bool isFinal) onResult,
    void Function()? onDone,
    void Function(AiVoiceFailure failure, String detail)? onError,
    void Function(double level)? onSoundLevel,
    void Function()? onTranscribing,
    void Function()? onSpeechStart,
    void Function()? onListenReset,

    /// 没开口多久判定本轮结束；开口后的断句由 VAD 静默判定。
    Duration pauseFor = const Duration(seconds: 32),

    /// 当前上下文短语（卡片片名/频道/正在播放等）：TinyASR
    /// 经上下文偏置下发；百炼热词需预建词表，暂不逐轮下发。
    List<String> contextPhrases = const [],
  }) async {
    final gen = ++_sessionGen;
    // 新会话接管：先退掉上一会话的总线订阅。旧实现直接覆盖
    // _audioSub，旧订阅泄漏且旧会话 teardown 会误取消新订阅，
    // 唤醒常听时订阅叠加/误杀表现为对话没声音。
    final previousSub = _audioSub;
    _audioSub = null;
    if (previousSub != null) unawaited(previousSub.cancel());
    _onSessionError = onError;
    _resultCb = onResult;
    _doneCb = onDone;
    _onTranscribing = onTranscribing;
    _speechStartCb = onSpeechStart;
    _listenResetCb = onListenReset;
    _pauseFor = pauseFor;
    _sessionDoneFired = false;
    _preRoll.clear();
    _preRollSamples = 0;
    _lastSpeechAt = null;
    _speechSeen = false;
    _levelWindow.clear();
    _transcribing = false;
    _transcribeGen++;
    _lastFrameAt = null;
    unawaited(_asr?.close());
    _asr = null;
    _localChunks.clear();
    _lastPartialAt = null;
    _partialInFlight = false;
    _contextPhrases = contextPhrases;
    _sessionStartedAt = DateTime.now();
    vadGate.markSessionStart();
    await stopSpeak();
    if (gen != _sessionGen) return false;

    final config = AiConfig.loadSync();
    if (!config.speechReady) {
      _fail(
        AiVoiceFailure.speechConfigMissing,
        config.useLocalSpeech ? '${config.speechProviderName}模型还没下载，先到模型配置里下载' : '${config.speechProviderName}语音识别还没配置',
      );
      return false;
    }
    _useLocal = config.useLocalSpeech;
    _useTinyAsr = config.useTinyAsr;
    _whisperModel = config.whisperModel;
    _tinyasrLanguage = config.tinyasrLanguage;
    if (_useLocal) {
      // 本地档开听即预加载模型，首句不用等加载。
      unawaited(
        (_useTinyAsr
                ? AiTinyAsr.instance.ensureLoaded(_tinyasrLanguage)
                : AiWhisperAsr.instance.ensureLoaded(_whisperModel, _whisperLanguage))
            .catchError((Object e) {
              if (gen == _sessionGen) {
                _fail(AiVoiceFailure.cloudFailed, '$e');
                _onSessionError?.call(lastFailure, lastErrorDetail);
              }
            }),
      );
    } else {
      // 百炼流式会话与 VAD 同帧启动，不阻塞开听；建连失败
      // 直接报云端失败，不让页面对着死会话显示聆听。
      _startAsrSession(gen, config);
    }
    unawaited(vadGate.start());
    final sub = await AiAudioHub.instance.listen((frame) {
      onSoundLevel?.call(frame.level);
      _onFrame(frame, gen);
    });
    if (gen != _sessionGen) {
      // 启动期间被新会话/取消接管：只退自己这条订阅，
      // 不碰新会话的 _audioSub。
      await sub?.cancel();
      return false;
    }
    _audioSub = sub;
    if (_audioSub == null) {
      _fail(AiVoiceFailure.permissionDenied, '麦克风权限未授予或采集启动失败');
      return false;
    }
    lastFailure = AiVoiceFailure.none;
    lastErrorDetail = '';
    _armSilenceTimer(gen);
    LogUtil.v(_useLocal ? 'AI ${config.speechProviderName} 开始聆听' : 'AI 百炼实时识别开始聆听', tag: 'AiVoice');
    return true;
  }

  void _startAsrSession(int gen, AiConfig config) {
    final session = AiBailianAsrSession(
      config,
      onPartial: (text) {
        // 边说边出字：partial 实时上屏滚动修正。
        if (gen == _sessionGen && _speechSeen && !_transcribing && text.isNotEmpty && !isNoiseFragment(text)) {
          _resultCb?.call(text, false);
        }
      },
    );
    _asr = session;
    unawaited(() async {
      try {
        await session.start();
      } on AiBailianAsrException catch (e) {
        if (gen != _sessionGen || _asr != session) return;
        _fail(AiVoiceFailure.cloudFailed, e.message);
        _onSessionError?.call(lastFailure, lastErrorDetail);
        await _teardownSession(fireDone: true, gen: gen);
      }
    }());
  }

  void _onFrame(AiAudioFrame frame, int gen) {
    if (gen != _sessionGen || _audioSub == null) return;
    _lastFrameAt = DateTime.now();
    if (_transcribing) return;
    final now = DateTime.now();
    _levelWindow.add((at: now, db: frame.levelDb));
    _levelWindow.removeWhere((sample) => now.difference(sample.at) > const Duration(milliseconds: 1200));
    // VAD 起不来时电平兜底判开口（给它 1 秒启动时间，免得
    // 启动瞬间把环境声当人声）。两条路都必须过电平波动门：
    // VAD 判人声但电平条纹丝不动（持续底噪被 AGC 抬高）
    // 不是有人说话，不开口、不取消没说话倒计时。
    final speech =
        _levelFluctuating &&
        (vadGate.speechActive ||
            (!vadGate.available && now.difference(_sessionStartedAt) > const Duration(seconds: 1) && frame.levelDb >= -38));
    if (speech) {
      _lastSpeechAt = now;
      if (!_speechSeen) {
        _speechSeen = true;
        // 开口：预滚先补送，再流式送后续帧，句首不丢。
        for (final chunk in _preRoll) {
          if (_useLocal) {
            _localChunks.add(chunk);
          } else {
            _asr?.addSamples(chunk);
          }
        }
        _preRoll.clear();
        _preRollSamples = 0;
        _speechStartCb?.call();
        _resultCb?.call('', false);
      }
    }
    if (!_speechSeen) {
      _preRoll.add(frame.samples);
      _preRollSamples += frame.samples.length;
      while (_preRollSamples > 24000 && _preRoll.length > 1) {
        _preRollSamples -= _preRoll.first.length;
        _preRoll.removeAt(0);
      }
      return;
    }
    if (_useLocal) {
      _localChunks.add(frame.samples);
      _maybeLocalPartial(gen, now);
    } else {
      _asr?.addSamples(frame.samples);
    }
    // 说完判定只看 VAD 人声：VAD 静默满 1750ms 收尾提交。
    // 旧实现还要求无「可听活动」（电平高于基线+6 或 -38dB），
    // 软件 AGC 把环境声/视频声抬高后电平长期达标，说完
    // 很久都不提交。VAD 本身带 250ms 静默尾巴，合计约
    // 2s；录音上限 60s 强制收尾。
    final lastSpeech = _lastSpeechAt ?? _sessionStartedAt;
    if (now.difference(lastSpeech) >= const Duration(milliseconds: 1750) ||
        now.difference(_sessionStartedAt) >= const Duration(seconds: 60)) {
      unawaited(_transcribeAndFinish(gen));
    }
  }

  Future<void> _transcribeAndFinish(int gen, {bool forced = false}) async {
    if (_transcribing || gen != _sessionGen) return;
    if (!_speechSeen) {
      await _teardownSession(fireDone: true, gen: gen);
      return;
    }
    _transcribing = true;
    _silenceTimer?.cancel();
    _onTranscribing?.call();
    final tgen = _transcribeGen;
    try {
      final String text;
      if (_useLocal) {
        final samples = _concatLocal();
        text = await _transcribeLocal(samples) ?? '';
      } else {
        final session = _asr;
        if (session == null) throw const AiBailianAsrException('语音识别连接失败，检查网络后再试');
        text = await session.finish();
      }
      if (gen != _sessionGen || tgen != _transcribeGen) return;
      if (text.isEmpty || isNoiseFragment(text) || isRepetitiveNoise(text) || !_vadTrustsTranscript) {
        LogUtil.v('AI 百炼识别噪音/空结果已挡「$text」', tag: 'AiVoice');
        if (forced) {
          await _teardownSession(fireDone: true, gen: gen);
        } else {
          // 主聆听误触发：清掉这段继续听，不结束通话轮转。
          _resetSegment();
        }
        return;
      }
      LogUtil.v('AI 百炼识别 final「$text」', tag: 'AiVoice');
      _resultCb?.call(text, true);
      await _teardownSession(fireDone: true, gen: gen);
    } on AiBailianAsrException catch (e) {
      if (gen != _sessionGen || tgen != _transcribeGen) return;
      _fail(AiVoiceFailure.cloudFailed, e.message);
      _onSessionError?.call(lastFailure, lastErrorDetail);
      await _teardownSession(fireDone: true, gen: gen);
    } on AiWhisperException catch (e) {
      if (gen != _sessionGen || tgen != _transcribeGen) return;
      _fail(AiVoiceFailure.cloudFailed, e.message);
      _onSessionError?.call(lastFailure, lastErrorDetail);
      await _teardownSession(fireDone: true, gen: gen);
    } on AiTinyAsrException catch (e) {
      if (gen != _sessionGen || tgen != _transcribeGen) return;
      _fail(AiVoiceFailure.cloudFailed, e.message);
      _onSessionError?.call(lastFailure, lastErrorDetail);
      await _teardownSession(fireDone: true, gen: gen);
    }
  }

  Float32List _concatLocal() {
    final total = _localChunks.fold<int>(0, (a, c) => a + c.length);
    final out = Float32List(total);
    var offset = 0;
    for (final chunk in _localChunks) {
      out.setRange(offset, offset + chunk.length, chunk);
      offset += chunk.length;
    }
    return out;
  }

  /// 本地整段转写分发：TinyASR 带上下文偏置，Whisper 原路。
  Future<String?> _transcribeLocal(Float32List samples, {bool dropIfBusy = false}) => _useTinyAsr
      ? AiTinyAsr.instance.transcribe(_tinyasrLanguage, samples, dropIfBusy: dropIfBusy, contextPhrases: _contextPhrases)
      : AiWhisperAsr.instance.transcribe(_whisperModel, _whisperLanguage, samples, dropIfBusy: dropIfBusy);

  /// 本地档 partial：说话满约 4 秒分段转写上屏，忙时丢弃
  /// 不排队，final 整段覆盖。
  void _maybeLocalPartial(int gen, DateTime now) {
    if (_partialInFlight || _transcribing) return;
    final last = _lastPartialAt ?? _sessionStartedAt;
    if (now.difference(last) < const Duration(seconds: 4)) return;
    _lastPartialAt = now;
    _partialInFlight = true;
    final samples = _concatLocal();
    unawaited(() async {
      try {
        final text = await _transcribeLocal(samples, dropIfBusy: true);
        if (gen == _sessionGen && _speechSeen && !_transcribing && text != null && text.isNotEmpty && !isNoiseFragment(text)) {
          _resultCb?.call(text, false);
        }
      } catch (_) {
        // partial 失败不打扰，final 再报。
      } finally {
        _partialInFlight = false;
      }
    }());
  }

  void _resetSegment() {
    // 误触发清段继续听：旧流式会话关掉，开新会话。
    unawaited(_asr?.close());
    _asr = null;
    _preRoll.clear();
    _preRollSamples = 0;
    _lastSpeechAt = null;
    _speechSeen = false;
    _levelWindow.clear();
    _transcribing = false;
    _localChunks.clear();
    _lastPartialAt = null;
    _sessionStartedAt = DateTime.now();
    vadGate.markSessionStart();
    if (!_useLocal) _startAsrSession(_sessionGen, AiConfig.loadSync());
    _armSilenceTimer(_sessionGen);
    _listenResetCb?.call();
  }

  /// 残留会话转新一轮主聆听：同一订阅不重启，但会话状态
  /// 必须整段重置——播报回声的录音段、_speechSeen、
  /// _transcribing 丢帧状态、VAD 累计全部清掉，在途回声
  /// 转写代次失效。旧实现只改静默阈值，上一轮还在
  /// 上传回声时新一轮帧被 _transcribing 整帧丢弃，页面
  /// 显示「我在听」实际一句都录不进去。返回 false 表示
  /// 订阅已死，调用方须重新 startListen。
  bool convertToMainListen() {
    if (_audioSub == null) return false;
    _transcribeGen++;
    _pauseFor = const Duration(seconds: 32);
    _resetSegment();
    LogUtil.v('AI 打断监听转主聆听（会话状态已重置）', tag: 'AiVoice');
    return true;
  }

  /// 静默计时：pauseFor 内没判到人声，本轮结束通知页面
  /// 重听。开口后由 VAD 断句
  /// 收尾，这里只兜没开口的会话，绝不截断正在说的话。
  void _armSilenceTimer(int gen) {
    _silenceTimer?.cancel();
    _silenceTimer = Timer.periodic(const Duration(milliseconds: 150), (timer) {
      if (gen != _sessionGen || _audioSub == null) {
        timer.cancel();
        return;
      }
      // 采集流看门狗：订阅还在但 1.8 秒没来一帧 = 总线流已死
      // （系统回收/音频焦点切换后静默断流），重启采集让帧恢复，
      // 别让页面对着死流显示聆听。转写期帧仍在收，不误判。
      final lastFrame = _lastFrameAt ?? _sessionStartedAt;
      if (DateTime.now().difference(lastFrame) >= const Duration(milliseconds: 1800)) {
        LogUtil.v('AI 聆听无帧到达，重启采集流', tag: 'AiVoice');
        _lastFrameAt = DateTime.now();
        AiAudioHub.instance.restartCaptureIfStale();
      }
      if (!_speechSeen && !_transcribing && DateTime.now().difference(_sessionStartedAt) >= _pauseFor) {
        timer.cancel();
        unawaited(_teardownSession(fireDone: true, gen: gen));
        return;
      }
      // 说完兜底：帧流稀疏/停滞时 _onFrame 里的静默判定
      // 不再被触发，靠计时器同样 1750ms 收尾提交，不干等。
      final lastSpeech = _lastSpeechAt;
      if (_speechSeen &&
          !_transcribing &&
          lastSpeech != null &&
          DateTime.now().difference(lastSpeech) >= const Duration(milliseconds: 1750)) {
        timer.cancel();
        unawaited(_transcribeAndFinish(gen));
      }
    });
  }

  /// 点麦克风立即结束：已开口就整段上传转写，没开口直接结束。
  Future<void> stopListen() async {
    if (_audioSub == null) {
      await _teardownSession(fireDone: true, force: true);
      return;
    }
    await _transcribeAndFinish(_sessionGen, forced: true);
  }

  Future<void> cancelListen() async {
    final gen = ++_sessionGen;
    await _teardownSession(fireDone: false, force: true);
    // VAD 随会话停，免得无人对话时还占着总线引用不放麦；
    // 期间已有新会话开听则不许停它的 VAD。
    if (gen == _sessionGen) await vadGate.stop();
  }

  /// 结束会话。带 [gen] 时只有仍是当前会话才执行，旧会话
  /// 迟到的收尾（转写返回/静默计时）不误杀新会话的订阅；
  /// [force] 为显式取消，当前订阅一律退掉。
  Future<void> _teardownSession({required bool fireDone, int? gen, bool force = false}) async {
    if (!force && gen != null && gen != _sessionGen) return;
    _silenceTimer?.cancel();
    _silenceTimer = null;
    final sub = _audioSub;
    _audioSub = null;
    await sub?.cancel();
    unawaited(_asr?.close());
    _asr = null;
    _preRoll.clear();
    _preRollSamples = 0;
    _localChunks.clear();
    _speechSeen = false;
    _levelWindow.clear();
    _transcribing = false;
    if (fireDone) _fireDone();
  }

  void _fireDone() {
    if (_sessionDoneFired) return;
    _sessionDoneFired = true;
    _doneCb?.call();
  }

  /// 噪音碎片判定（纯文本）：单字非指令、纯语气词、重复字碎片。
  /// 页面静默超时提交 partial 前也用它挡一遍。明确短指令放行：
  /// 停/播/是/否/好/对/行、数字（选第几个）、stop/wait/yes/no/ok 等。
  static bool isNoiseFragment(String text) {
    final s = text.replaceAll(RegExp(r'[\s，。！？、,.!?；;：:…·\-—_~～]'), '').toLowerCase();
    if (s.isEmpty) return true;
    const commands = {
      '停',
      '播',
      '是',
      '否',
      '好',
      '对',
      '行',
      '换',
      '等等',
      '谢谢',
      '好好',
      '拜拜',
      '看看',
      '听听',
      '说说',
      '试试',
      'stop',
      'wait',
      'yes',
      'no',
      'ok',
      'play',
      'pause',
      'next',
    };
    if (commands.contains(s)) return false;
    const fillers = {'嗯', '啊', '哦', '噢', '呃', '额', '唔', '哼', '咦', '哎', '唉', 'um', 'uh', 'er', 'ah', 'oh', 'hmm', 'mm'};
    // 纯语气词（含连读 嗯嗯/啊啊）：去掉语气词后什么都不剩。
    var rest = s;
    for (final f in fillers) {
      rest = rest.replaceAll(f, '');
    }
    if (rest.isEmpty) return true;
    final runes = s.runes.toList();
    if (runes.length == 1) {
      // 单个数字是选片指令，其余单字多为动静误识别。
      return !RegExp(r'^[0-9一二三四五六七八九十]$').hasMatch(s);
    }
    // 两字重复（呵呵/啦啦式碎片）且非指令词。
    if (runes.length == 2 && runes[0] == runes[1]) return true;
    return false;
  }

  /// final 噪音门限：文本碎片，或低置信度/低电平的短句。
  /// Windows 插件置信度写死 0.85、不回电平，只靠文本碎片判定。
  /// 重复型噪音文本：持续噪音误识别常产出同字/同词组反复的
  /// 长串，真人说话词汇多样性明显更高。
  static bool isRepetitiveNoise(String text) {
    final s = text.replaceAll(RegExp(r'[\s，。！？、,.!?；;：:…·\-—_~～]'), '').toLowerCase();
    final runes = s.runes.toList();
    if (runes.length < 8) return false;
    if (runes.toSet().length / runes.length <= 0.3) return true;
    final bigrams = <String, int>{};
    for (var i = 0; i + 1 < runes.length; i++) {
      final bg = String.fromCharCodes(runes.sublist(i, i + 2));
      bigrams[bg] = (bigrams[bg] ?? 0) + 1;
    }
    final maxRepeat = bigrams.values.fold(0, (a, b) => a > b ? a : b);
    return maxRepeat >= 3 && bigrams.length <= 4;
  }

  /// 播报代次：stopSpeak/新一轮 speak 自增，旧分段循环据此退出，
  /// 不会停了又接着念下一段。
  int _speakGen = 0;

  void _finishSpeak() {
    if (!_speaking) return;
    _speaking = false;
    _ttsProcess = null;
    final done = _onSpeakDone;
    _onSpeakDone = null;
    done?.call();
  }

  /// 播报分段：先按句切，长句再按分句标点切到约 38 字一段，
  /// 太碎的尾巴并回上一段。字幕与朗读共用同一份分段，逐段推进。
  static List<String> speechSegments(String text) {
    final short = shortenForSpeech(text);
    if (short.isEmpty) return const [];
    final segments = <String>[];
    void addChunk(String chunk) {
      final c = chunk.trim();
      if (c.isEmpty) return;
      if (c.length < 8 && segments.isNotEmpty && segments.last.length + c.length <= 44) {
        segments[segments.length - 1] += c;
      } else {
        segments.add(c);
      }
    }

    for (final m in RegExp(r'[^。！？.!?…]+[。！？.!?…]*').allMatches(short)) {
      final sentence = m.group(0)!.trim();
      if (sentence.length <= 38) {
        addChunk(sentence);
        continue;
      }
      var buf = '';
      for (final cm in RegExp(r'[^，、；：,;:]+[，、；：,;:]*').allMatches(sentence)) {
        final clause = cm.group(0)!;
        if (buf.isNotEmpty && buf.length + clause.length > 38) {
          addChunk(buf);
          buf = '';
        }
        buf += clause;
        while (buf.length > 38) {
          // 硬切优先落在空格处，别把英文单词切成两半。
          var cut = buf.lastIndexOf(' ', 38);
          if (cut < 20) cut = 38;
          addChunk(buf.substring(0, cut));
          buf = buf.substring(cut).trimLeft();
        }
      }
      addChunk(buf);
    }
    return segments;
  }

  /// 短播报：只念开头一小段（去 markdown、截到约 90 字），按
  /// [speechSegments] 逐段念，每段开念前回调 [onSegment]，
  /// 页面字幕据此跟朗读节奏一段段推进，不整段闪现。
  Future<void> speak(String text, {String? languageTag, void Function()? onDone, void Function(String segment)? onSegment}) async {
    final lang = languageTag ?? systemLocaleTag;
    final segments = speechSegments(text);
    if (segments.isEmpty) {
      onDone?.call();
      return;
    }
    await stopSpeak();
    final gen = ++_speakGen;
    _speaking = true;
    _onSpeakDone = onDone;
    try {
      if (ttsEngine == 'edge') {
        await _speakEdge(shortenForSpeech(text), segments, lang, gen, onSegment);
      } else if (ttsEngine == 'mili' || ttsEngine == 'neutts') {
        await _speakLocal(ttsEngine, shortenForSpeech(text), segments, lang, gen, onSegment);
      } else {
        for (final segment in segments) {
          if (gen != _speakGen || !_speaking) return;
          onSegment?.call(segment);
          await _speakOne(segment, lang, gen);
        }
      }
    } catch (_) {
      // 单段失败不卡死整轮，下面统一收尾。
    }
    if (gen == _speakGen) _finishSpeak();
  }

  /// Edge 播报：整段文本一次合成、一次播放。
  ///
  /// Edge 单次请求远不止几十字的额度（播报上限才 90 字），
  /// 旧实现把给字幕切的约 38 字分段当合成单元逐段合成、逐段
  /// 新建播放器：每段语调重置、段间有建连/起播间隙，听感
  /// 就是念一点跳下一段、不连贯。分段只用于字幕推进——按
  /// 各段字数占比把估算总时长切开，定时推进字幕，音频本身
  /// 一条连续播完。合成/播放失败整轮回落系统 TTS 逐段念。
  Future<void> _speakEdge(String wholeText, List<String> segments, String lang, int gen, void Function(String segment)? onSegment) async {
    final voiceId = AiEdgeTts.voiceById(edgeVoiceId, systemLanguageCode).id;
    Uint8List? bytes;
    try {
      bytes = await AiEdgeTts.synthesize(wholeText, voiceId: voiceId);
    } catch (e) {
      LogUtil.v('Edge TTS 回落系统播报: $e', tag: 'AiVoice');
    }
    if (gen != _speakGen || !_speaking) return;
    if (bytes == null) {
      for (final segment in segments) {
        if (gen != _speakGen || !_speaking) return;
        onSegment?.call(segment);
        await _speakOne(segment, lang, gen);
      }
      return;
    }
    // 字幕定时推进：48kbps 固定码率，字节数换算总时长是准的；
    // 各段按字数占比分摊。首段立即显示，其余到点切换；
    // 被打断（gen 变）后定时器自失效，不会把字幕推进到旧轮次。
    final estimatedMs = bytes.length * 8 / 48;
    final totalChars = segments.fold<int>(0, (sum, s) => sum + s.length);
    final timers = <Timer>[];
    onSegment?.call(segments.first);
    var elapsedChars = 0;
    for (var i = 1; i < segments.length; i++) {
      elapsedChars += segments[i - 1].length;
      final atMs = totalChars == 0 ? 0 : (estimatedMs * elapsedChars / totalChars).round();
      final segment = segments[i];
      timers.add(
        Timer(Duration(milliseconds: atMs), () {
          if (gen == _speakGen && _speaking) onSegment?.call(segment);
        }),
      );
    }
    final played = await _playAudio(bytes, gen, ext: 'mp3', estimatedMs: (bytes.length * 8 / 48).round());
    for (final timer in timers) {
      timer.cancel();
    }
    if (!played && gen == _speakGen && _speaking) {
      // 播放器起不来（平台解码问题）：整轮回落系统逐段念完。
      for (final segment in segments) {
        if (gen != _speakGen || !_speaking) return;
        onSegment?.call(segment);
        await _speakOne(segment, lang, gen);
      }
    }
  }

  /// 本地引擎播报：与 Edge 同一条管线——整段一次合成、
  /// 一条音频连续播完，字幕按段字数占比定时推进。
  /// 模型未下载/合成失败整轮回落系统 TTS 逐段念。
  Future<void> _speakLocal(
    String engine,
    String wholeText,
    List<String> segments,
    String lang,
    int gen,
    void Function(String segment)? onSegment,
  ) async {
    Uint8List? bytes;
    try {
      bytes = await LocalTtsEngine.instance.synthesize(engine, wholeText, languageCode: systemLanguageCode);
    } catch (e) {
      LogUtil.v('本地 TTS($engine) 回落系统播报: $e', tag: 'AiVoice');
    }
    if (gen != _speakGen || !_speaking) return;
    if (bytes == null) {
      for (final segment in segments) {
        if (gen != _speakGen || !_speaking) return;
        onSegment?.call(segment);
        await _speakOne(segment, lang, gen);
      }
      return;
    }
    final estimatedMs = LocalTtsEngine.wavDurationMs(bytes);
    final totalChars = segments.fold<int>(0, (sum, s) => sum + s.length);
    final timers = <Timer>[];
    onSegment?.call(segments.first);
    var elapsedChars = 0;
    for (var i = 1; i < segments.length; i++) {
      elapsedChars += segments[i - 1].length;
      final atMs = totalChars == 0 ? 0 : (estimatedMs * elapsedChars / totalChars).round();
      final segment = segments[i];
      timers.add(
        Timer(Duration(milliseconds: atMs), () {
          if (gen == _speakGen && _speaking) onSegment?.call(segment);
        }),
      );
    }
    final played = await _playAudio(bytes, gen, ext: 'wav', estimatedMs: estimatedMs);
    for (final timer in timers) {
      timer.cancel();
    }
    if (!played && gen == _speakGen && _speaking) {
      for (final segment in segments) {
        if (gen != _speakGen || !_speaking) return;
        onSegment?.call(segment);
        await _speakOne(segment, lang, gen);
      }
    }
  }

  VideoPlayerController? _edgePlayer;
  Completer<void>? _edgePlayDone;

  /// 播一段合成音频（Edge mp3 / 本地 wav，落临时文件走现有
  /// video_player 内核，不新增音频依赖）。播完返回 true；
  /// 起播失败返回 false 供回落；被 stopSpeak 打断也返回
  /// false 且 gen 已变，调用方不会误回落。
  Future<bool> _playAudio(Uint8List bytes, int gen, {required String ext, required int estimatedMs}) async {
    File? file;
    VideoPlayerController? controller;
    try {
      final dir = await getTemporaryDirectory();
      file = File('${dir.path}/ai_tts_${DateTime.now().microsecondsSinceEpoch}.$ext');
      await file.writeAsBytes(bytes, flush: true);
      if (gen != _speakGen || !_speaking) return false;
      controller = VideoPlayerController.file(file);
      _edgePlayer = controller;
      await controller.initialize();
      if (gen != _speakGen || !_speaking) return false;
      final done = Completer<void>();
      _edgePlayDone = done;
      // 完成判定以估算全程为准（Edge 48kbps CBR 按字节算准，
      // 本地 wav 按采样数算准），播放器信号只作旁证，
      // 绝不提前收尾掐最后一个音节。
      final estimated = Duration(milliseconds: estimatedMs);
      await controller.play();
      LogUtil.v('合成音频播放 bytes=${bytes.length} estimated=$estimated reported=${controller.value.duration}', tag: 'AiVoice');
      final playCalledAt = DateTime.now();
      DateTime? startedAt;
      DateTime? stalledSince;
      var resumeTries = 0;
      var finishReason = 'interrupted';
      while (gen == _speakGen && _speaking) {
        final value = controller.value;
        if (value.hasError) {
          finishReason = 'error';
          break;
        }
        final now = DateTime.now();
        if (startedAt == null && (value.isPlaying || value.position > const Duration(milliseconds: 200))) {
          startedAt = now;
        }
        if (startedAt == null) {
          // 起播失败：3 秒还没真正开播，返回 false 回落系统。
          if (now.difference(playCalledAt) > const Duration(seconds: 3)) {
            finishReason = 'never-started';
            break;
          }
        } else {
          final wall = now.difference(startedAt);
          // 位置走到估算尾部：真播完了（尾部静音也在估算内，
          // 不会掐最后一个音节）。
          if (value.position >= estimated - const Duration(milliseconds: 200)) {
            finishReason = 'position-end';
            break;
          }
          // 墙钟已走满全程且播放器已停/报完成：播完收尾。
          if (wall >= estimated + const Duration(milliseconds: 600) && (value.isCompleted || !value.isPlaying)) {
            finishReason = 'wall-end';
            break;
          }
          // 硬上限：播放器状态卡死也别无限等。
          if (wall >= estimated + const Duration(milliseconds: 2500)) {
            finishReason = 'wall-cap';
            break;
          }
          // 中途被暂停（音频焦点被抢等）：位置没到尾部却停了，
          // 主动恢复播放，别把半句话当播完 dispose 掉。
          if (!value.isPlaying && !value.isCompleted && value.position < estimated - const Duration(milliseconds: 500)) {
            stalledSince ??= now;
            if (now.difference(stalledSince) > const Duration(milliseconds: 700) && resumeTries < 3) {
              resumeTries++;
              stalledSince = null;
              LogUtil.v('合成音频中途暂停，恢复播放 try=$resumeTries position=${value.position}', tag: 'AiVoice');
              unawaited(controller.play().catchError((_) {}));
            }
          } else {
            stalledSince = null;
          }
        }
        // 100ms 轮询；stopSpeak 完成 done 时立即醒来退出。
        await Future.any([Future<void>.delayed(const Duration(milliseconds: 100)), done.future]);
      }
      LogUtil.v(
        '合成音频播放结束 reason=$finishReason estimated=$estimated '
        'position=${controller.value.position} duration=${controller.value.duration} '
        'isPlaying=${controller.value.isPlaying} isCompleted=${controller.value.isCompleted}',
        tag: 'AiVoice',
      );
      if (finishReason == 'never-started' || finishReason == 'error') return false;
      return !controller.value.hasError;
    } catch (e) {
      LogUtil.v('合成音频播放失败: $e', tag: 'AiVoice');
      return false;
    } finally {
      if (identical(_edgePlayer, controller)) _edgePlayer = null;
      _edgePlayDone = null;
      if (controller != null) {
        // 先 await pause 取消 video_player 的 position 定时器再 dispose，
        // 否则在途 getCurrentPosition 撞已释放通道抛 channel-error。
        final retiring = controller;
        unawaited(() async {
          try {
            await retiring.pause();
          } catch (_) {}
          try {
            await retiring.dispose();
          } catch (_) {}
        }());
      }
      if (file != null) unawaited(file.delete().catchError((_) => file!));
    }
  }

  Future<void> _speakOne(String segment, String lang, int gen) async {
    // 看门狗：单段最多约 38 字，正常几秒念完。原生 TTS/
    // 桌面进程偶发卡死不回调时，超时停掉整轮播报收尾，
    // 不让页面一直停在「说话中」没人说话还占着状态。
    final timeout = Duration(milliseconds: (6000 + segment.length * 450).clamp(8000, 25000));
    if (Platform.isAndroid || Platform.isIOS) {
      // 原生 speak 的 Future 在播完/被停时完成。
      try {
        await _ttsChannel.invokeMethod('speak', {'text': segment, 'lang': lang, 'voice': selectedVoiceId}).timeout(timeout);
      } on TimeoutException {
        LogUtil.e('系统 TTS 播报超时，停掉本轮: $segment', tag: 'AiVoice');
        try {
          await _ttsChannel.invokeMethod('stop');
        } catch (_) {}
        throw TimeoutException('system tts timeout', timeout);
      }
      return;
    }
    final process = await _startDesktopTts(segment, languageTag: lang);
    if (gen != _speakGen || !_speaking) {
      process.kill();
      return;
    }
    _ttsProcess = process;
    try {
      await process.exitCode.timeout(timeout);
    } on TimeoutException {
      LogUtil.e('桌面 TTS 播报超时，停掉本轮: $segment', tag: 'AiVoice');
      process.kill();
      throw TimeoutException('desktop tts timeout', timeout);
    } finally {
      if (identical(_ttsProcess, process)) _ttsProcess = null;
    }
  }

  Future<Process> _startDesktopTts(String text, {required String languageTag}) {
    final langCode = languageTag.toLowerCase().replaceAll('_', '-').split('-').first;
    final voice = selectedVoiceId;
    if (Platform.isWindows) {
      // 文本经环境变量传入，避免引号/注入问题；SAPI 选对应语言语音。
      final script =
          "Add-Type -AssemblyName System.Speech; "
          "\$s = New-Object System.Speech.Synthesis.SpeechSynthesizer; "
          "try { if (\$env:EASYTV_TTS_VOICE) { \$s.SelectVoice(\$env:EASYTV_TTS_VOICE) } "
          "else { \$v = \$s.GetInstalledVoices() | Where-Object { \$_.VoiceInfo.Culture.Name -like (\$env:EASYTV_TTS_LANG + '*') } | Select-Object -First 1; "
          "if (\$v) { \$s.SelectVoice(\$v.VoiceInfo.Name) } } } catch {}; "
          "\$s.Rate = 1; \$s.Speak(\$env:EASYTV_TTS_TEXT)";
      return Process.start(
        'powershell',
        ['-NoProfile', '-NonInteractive', '-Command', script],
        environment: {'EASYTV_TTS_TEXT': text, 'EASYTV_TTS_VOICE': voice, 'EASYTV_TTS_LANG': langCode},
      );
    }
    if (Platform.isMacOS) {
      if (voice.isNotEmpty) return Process.start('say', ['-v', voice, text]);
      // 无所选音色：按系统语言从本机音色表挑，无匹配回落英文 Samantha。
      return listVoices().then((voices) {
        final match = voices.where((v) => v.languageCode == langCode).firstOrNull;
        return Process.start('say', ['-v', match?.id ?? 'Samantha', text]);
      });
    }
    // Linux：选了 espeak 音色走 espeak，否则 spd-say。
    if (voice.contains(':')) {
      final parts = voice.split(':');
      return Process.start(parts.first, ['-v', parts.sublist(1).join(':'), text]);
    }
    return Process.start('spd-say', ['-l', langCode, '-w', text]);
  }

  Future<void> stopSpeak() async {
    if (!_speaking) return;
    _speakGen++;
    final edgePlayer = _edgePlayer;
    _edgePlayer = null;
    if (edgePlayer != null) unawaited(edgePlayer.pause().catchError((_) {}));
    final edgeDone = _edgePlayDone;
    if (edgeDone != null && !edgeDone.isCompleted) edgeDone.complete();
    _ttsProcess?.kill();
    _ttsProcess = null;
    // 本地引擎合成中打断：取消合成，不留半截任务占状态。
    unawaited(LocalTtsEngine.instance.cancel());
    if (Platform.isAndroid || Platform.isIOS) {
      try {
        await _ttsChannel.invokeMethod('stop');
      } catch (_) {}
    }
    _finishSpeak();
  }

  /// 回复文本 → 可播报短句：剥 markdown 标记，取前两句/90 字。
  static String shortenForSpeech(String text) {
    var s = text
        .replaceAll(RegExp(r'```[\s\S]*?```'), ' ')
        .replaceAll(RegExp(r'[*_#>`~]'), '')
        .replaceAll(RegExp(r'\[([^\]]*)\]\([^)]*\)'), r'$1')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (s.length <= 90) return s;
    final cut = s.substring(0, 90);
    final lastStop = cut.lastIndexOf(RegExp(r'[。！？.!?]'));
    return lastStop > 30 ? cut.substring(0, lastStop + 1) : cut;
  }

  void dispose() {
    unawaited(vadGate.dispose());
    unawaited(cancelListen());
    unawaited(stopSpeak());
  }
}
