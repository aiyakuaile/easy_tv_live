import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/services.dart';
import 'package:sp_util/sp_util.dart';
import 'package:speech_to_text/speech_to_text.dart';

import '../util/log_util.dart';
import 'ai_vad_gate.dart';

/// AI 页语音：speech_to_text 点按切换/长按说话实时转写 + 系统 TTS
/// 短播报回复（可停）。只做封装，状态由页面持有。
///
/// Windows 识别就用 speech_to_text 插件的系统默认识别器（SAPI
/// dictation，插件忽略 localeId），不另绕自研通道；识别语言由
/// Windows 默认语音识别设置决定。插件的 hasPermission 恒 true、
/// locales() 写死 en-US/en-GB 都不可信，所以只另外探一遍系统
/// 默认识别器的语言给页面状态提示（胶囊显示实际语言、与系统
/// 语言不一致时提示去改默认识别），探查不参与识别本身。
/// SAPI 按短语逐段给 final，Windows 段落先累积，静默一小会儿
/// 才整句提交，避免说半句停顿就被截断发送。
///
/// 系统识别没有真降噪，一点动静就可能出字：桌面端并行 Silero
/// VAD 门控（见 ai_vad_gate.dart），风扇等持续噪音误识别出的
/// 文字没有真人声佐证就挡下；移动端双路抢麦不启用，靠文本
/// 门限：单字（明确指令字除外）/纯语气词/重复碎片不提交也不
/// 上屏，低置信度或低电平的短句同样挡下。
///
/// TTS 不用 flutter_tts：其 Windows 插件构建依赖 nuget.exe 拉
/// CppWinRT，本地没装 nuget 就编不过。改为自研：Android/iOS 走
/// 原生通道（TextToSpeech / AVSpeechSynthesizer），桌面走系统命令
/// （Windows SAPI PowerShell / macOS say / Linux spd-say·espeak）。
/// 系统 TTS 音色（本机枚举）：[id] 平台内唯一标识，[locale] 语言标记。
/// 语音识别失败分类，页面据此给可操作的提示（而非笼统「不可用」）。
enum AiVoiceFailure {
  none,

  /// 麦克风权限未给（移动端 initialize 后 hasPermission 仍 false）。
  permissionDenied,

  /// 系统没装系统语言对应的语音识别器。
  noRecognizerForLanguage,

  /// initialize 本身失败（Windows 多为语音识别未设置/无默认识别器，
  /// 桌面其它平台多为无识别服务）。
  initFailed,

  /// initialize 成功但 listen 没真正启动（Windows SetDictationState 失败
  /// 时插件只回 false，speech_to_text 又把这个 false 吞了）。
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

  /// 系统语言（跟随系统走：zh 中文、ja 日文、en 英文…），识别与播报共用。
  static String get systemLanguageCode => PlatformDispatcher.instance.locale.languageCode.toLowerCase();
  static String get systemLocaleTag {
    final l = PlatformDispatcher.instance.locale;
    final country = l.countryCode;
    return (country == null || country.isEmpty) ? l.languageCode : '${l.languageCode}-$country';
  }

  /// 枚举本机可用音色，系统语言在前。失败返回空（设置页只剩系统默认）。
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

  final SpeechToText _stt = SpeechToText();

  bool _sttReady = false;
  bool _speaking = false;
  Process? _ttsProcess;
  void Function()? _onSpeakDone;

  bool get isListening => _stt.isListening;
  bool get isSpeaking => _speaking;

  /// Silero VAD 门控（桌面端）。思考期人声确认回调页面可接，
  /// 不必等 ASR 出字就能打断；风扇噪音不会触发。
  final AiVadGate vadGate = AiVadGate();
  set onVadSpeechConfirmed(void Function()? cb) => vadGate.onSpeechConfirmed = cb;

  /// 本会话 VAD 人声是否足以佐证转写可信。门控不可用时放行
  /// （降级回文本门限），可用时要求累计人声达到下限——持续
  /// 环境噪音误识别的文字拿不到这个佐证。
  bool get _vadTrustsTranscript => !vadGate.available || vadGate.sessionSpeech >= const Duration(milliseconds: 64);

  /// 当前会话实际用的识别语言（如 zh-CN / en-US），页面状态提示用。
  /// Windows 为系统默认识别器的 Culture（探查所得），移动端为下发的 localeId。
  String activeRecognizerLocale = '';

  /// 实际识别语言是英文、与系统语言不一致时为 true，页面据此提示用户
  /// （移动端为无系统语言识别器回落英文，Windows 为默认识别器是英文）。
  bool recognizerFellBackToEnglish = false;

  /// 最近一次结果置信度（-1 = 平台未给），只记日志排查用。
  double lastConfidence = -1;

  // —— Windows 短语段累积：SAPI 逐段 final，静默后整句提交 ——
  final List<String> _segments = [];
  Timer? _segmentTimer;
  void Function(String text, bool isFinal)? _resultCb;
  void Function()? _doneCb;
  bool _noSpaceSession = true;
  bool _monitorSession = false;
  bool _sessionDoneFired = true;

  // —— 噪音门限信号：本会话电平峰值/采样数（Windows 插件不回电平） ——
  double _maxLevel = -1000;
  int _levelSamples = 0;

  /// 环境电平基线样本（跨会话保留）：持续底噪（风扇）会把基线
  /// 抬高，真人声须明显高出基线才算突起。Windows 不回电平，
  /// 那边基线由 VAD 门控的 PCM 电平维护。
  final List<double> _recentLevels = [];

  double? get _ambientLevelBaseline {
    if (_recentLevels.length < 40) return null;
    final sorted = [..._recentLevels]..sort();
    return sorted[(sorted.length * 0.25).floor()];
  }

  /// 最近一次识别失败分类（成功开始聆听后重置为 none）。
  AiVoiceFailure lastFailure = AiVoiceFailure.none;

  /// 失败细节：插件 errorMsg / 异常原文 / 已装识别器列表，记日志也给页面拼提示。
  String lastErrorDetail = '';

  /// 已探到的识别器语言列表（Windows 为 SAPI Culture，其余为 locales()）。
  List<String> recognizerLocales = const [];

  void Function(AiVoiceFailure failure, String detail)? _onSessionError;

  void _fail(AiVoiceFailure failure, String detail) {
    lastFailure = failure;
    lastErrorDetail = detail;
    LogUtil.e('AI 语音识别失败[$failure] $detail', tag: 'AiVoice');
  }

  /// 初始化语音识别（申请麦克风权限）并探识别器语言（提示用）。
  /// 失败返回 false 且 [lastFailure] 给出原因；不缓存失败，
  /// 用户装好语言包/开好权限后下次点麦克风即可重试。
  Future<bool> initStt() async {
    if (_sttReady) return true;
    lastFailure = AiVoiceFailure.none;
    lastErrorDetail = '';
    try {
      _sttReady = await _stt.initialize(
        onError: (error) {
          // 会话中途的错误也走这里；transient（如没听清）只记日志不打扰。
          LogUtil.e('AI 语音识别错误码 ${error.errorMsg} permanent=${error.permanent}', tag: 'AiVoice');
          if (!error.permanent) return;
          final failure = _classifyError(error.errorMsg);
          lastFailure = failure;
          lastErrorDetail = error.errorMsg;
          _onSessionError?.call(failure, error.errorMsg);
        },
        onStatus: (status) => LogUtil.v('AI 语音识别状态 $status', tag: 'AiVoice'),
      );
    } catch (e) {
      _sttReady = false;
      _fail(AiVoiceFailure.initFailed, 'initialize 异常: $e');
      return false;
    }
    if (!_sttReady) {
      // Windows 的 hasPermission 恒 true，查了也白查；其余平台靠它分权限问题。
      var permission = true;
      if (!Platform.isWindows) {
        try {
          permission = await _stt.hasPermission;
        } catch (_) {}
      }
      final code = _stt.lastError?.errorMsg ?? '';
      _fail(
        permission ? AiVoiceFailure.initFailed : AiVoiceFailure.permissionDenied,
        'initialize=false hasPermission=$permission${code.isEmpty ? '' : ' error=$code'}',
      );
      return false;
    }
    // 探一遍识别器表（记日志/回落判定）；无系统语言识别器不硬拦，
    // startListen 回落英文并置 recognizerFellBackToEnglish 提示。
    await _probeRecognizers();
    return true;
  }

  AiVoiceFailure _classifyError(String errorMsg) {
    final m = errorMsg.toLowerCase();
    if (m.contains('permission') || m.contains('not-allowed') || m.contains('audio')) {
      return AiVoiceFailure.permissionDenied;
    }
    if (m.contains('language') || m.contains('locale')) return AiVoiceFailure.noRecognizerForLanguage;
    return AiVoiceFailure.sessionError;
  }

  /// 探识别器表。探不到不硬拦，实际选择在 startListen 里做。
  Future<void> _probeRecognizers() async {
    try {
      if (Platform.isWindows) {
        // 插件 locales() 写死英文、hasPermission 恒 true，探一遍 SAPI
        // 只为知道默认识别器实际语言给页面提示，识别仍走插件默认。
        final r = await Process.run('powershell', [
          '-NoProfile',
          '-NonInteractive',
          '-Command',
          'Add-Type -AssemblyName System.Speech; '
              '[System.Speech.Recognition.SpeechRecognitionEngine]::InstalledRecognizers() | '
              'ForEach-Object { \$_.Culture.Name }; '
              // 插件用默认识别器且忽略 localeId：默认是英文时胶囊要如实
              // 显示英文并提示改默认识别（无参构造即默认识别器）。
              'try { \$e = New-Object System.Speech.Recognition.SpeechRecognitionEngine; '
              '"DEFAULT:" + \$e.RecognizerInfo.Culture.Name; \$e.Dispose() } catch {}',
        ]).timeout(const Duration(seconds: 8));
        final lines = '${r.stdout}'.split(RegExp(r'\r?\n')).map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
        recognizerLocales = lines.where((s) => !s.startsWith('DEFAULT:')).toList();
        final defaultLocale = lines.where((s) => s.startsWith('DEFAULT:')).map((s) => s.substring(8)).firstOrNull;
        if (defaultLocale != null && defaultLocale.isNotEmpty) {
          activeRecognizerLocale = defaultLocale;
          LogUtil.v('AI 语音默认识别器: $defaultLocale，已装: ${recognizerLocales.join(', ')}', tag: 'AiVoice');
          return;
        }
        // 探不到默认识别器时实际语言未知，别假装是中文。
        activeRecognizerLocale = '';
      } else {
        recognizerLocales = (await _stt.locales()).map((l) => l.localeId).toList();
        if (recognizerLocales.isNotEmpty && !recognizerLocales.any(_matchesSystemLanguage)) {
          LogUtil.v('AI 语音 locales 无系统语言 $systemLocaleTag，将回落英文: ${recognizerLocales.join(', ')}', tag: 'AiVoice');
        }
        return;
      }
    } catch (e) {
      LogUtil.e('AI 语音识别器检测失败，放行尝试: $e', tag: 'AiVoice');
      return;
    }
    LogUtil.v('AI 语音已装识别器: ${recognizerLocales.join(', ')}', tag: 'AiVoice');
  }

  bool _matchesSystemLanguage(String locale) => locale.toLowerCase().replaceAll('_', '-').split('-').first == systemLanguageCode;

  /// 开始聆听，[onResult] 实时回调转写文本（partial + final）。
  /// [onDone] 在识别会话结束（结束 stop / 超时 / 出错）时回调一次；
  /// 启动失败返回 false 且不回调 [onDone]，原因看 [lastFailure]。
  /// [onError] 只报 permanent 会话错误。
  Future<bool> startListen({
    required void Function(String text, bool isFinal) onResult,
    void Function()? onDone,
    void Function(AiVoiceFailure failure, String detail)? onError,
    void Function(double level)? onSoundLevel,

    /// 语音通话打断监听（barge-in）时为 false：边播报边听，
    /// 听到用户开口由页面停 TTS，而不是开听就先停。
    bool stopSpeaking = true,

    /// 静默多久判定说完。主聆听短（转轮快），打断监听长（少重启）。
    Duration pauseFor = const Duration(milliseconds: 2600),
  }) async {
    _onSessionError = onError;
    _resultCb = onResult;
    _doneCb = onDone;
    _noSpaceSession = const {'zh', 'ja', 'ko', 'th'}.contains(systemLanguageCode);
    recognizerFellBackToEnglish = false;
    _monitorSession = !stopSpeaking;
    vadGate.markSessionStart();
    // VAD 门控与识别并行启动，不阻塞开听；失败静默降级。
    unawaited(vadGate.start());
    _segments.clear();
    _segmentTimer?.cancel();
    _sessionDoneFired = false;
    _maxLevel = -1000;
    _levelSamples = 0;
    if (stopSpeaking) await stopSpeak();

    // 全平台走 speech_to_text 插件；Windows 即系统默认识别器
    // （插件忽略 localeId），识别语言跟随 Windows 默认语音设置。
    if (!await initStt()) return false;
    final localeId = await _resolveLocaleId();
    if (!Platform.isWindows) {
      activeRecognizerLocale = localeId.replaceAll('_', '-');
    } else if (activeRecognizerLocale.isNotEmpty && systemLanguageCode != 'en' && activeRecognizerLocale.toLowerCase().startsWith('en')) {
      // 默认识别器是英文、系统语言不是英文：如实提示，不假装跟随。
      recognizerFellBackToEnglish = true;
      LogUtil.e('AI 语音 Windows 默认识别器 $activeRecognizerLocale 与系统语言 $systemLocaleTag 不一致', tag: 'AiVoice');
    }
    try {
      await _stt.listen(
        onSoundLevelChange: (level) {
          if (level > _maxLevel) _maxLevel = level;
          _levelSamples++;
          _recentLevels.add(level);
          if (_recentLevels.length > 400) _recentLevels.removeAt(0);
          onSoundLevel?.call(level);
        },
        onResult: (result) {
          lastConfidence = result.confidence;
          if (result.finalResult) {
            LogUtil.v(
              'AI 语音 final「${result.recognizedWords}」confidence=${result.confidence} '
              'maxLevel=$_maxLevel locale=$activeRecognizerLocale',
              tag: 'AiVoice',
            );
          }
          _handleResult(result.recognizedWords, result.finalResult, confidence: result.confidence);
        },
        listenOptions: SpeechListenOptions(
          localeId: localeId,
          partialResults: true,
          // dictation = 自由听写模型（安卓 FREE_FORM），比 confirmation 准。
          listenMode: ListenMode.dictation,
          listenFor: const Duration(seconds: 60),
          pauseFor: pauseFor,
          cancelOnError: true,
          // 在线识别通常比离线准，不强制 onDevice；自动标点助断句。
          autoPunctuation: true,
        ),
      );
    } catch (e) {
      _fail(AiVoiceFailure.listenFailed, 'listen 异常: $e');
      return false;
    }
    if (Platform.isWindows) {
      // Windows listen 启动失败只回 false 且被 speech_to_text 吞掉，
      // 表现为「点了没反应」：等状态回调一小会儿，没进入 listening 就报失败。
      await Future<void>.delayed(const Duration(milliseconds: 450));
      if (!_stt.isListening && lastFailure == AiVoiceFailure.none) {
        _fail(AiVoiceFailure.listenFailed, 'listen 后未进入 listening 状态（SAPI dictation 未激活）');
        return false;
      }
    }
    lastFailure = AiVoiceFailure.none;
    lastErrorDetail = '';
    // 会话被系统结束（超时/出错）时兜底通知。
    unawaited(
      Future.doWhile(() async {
        await Future<void>.delayed(const Duration(milliseconds: 300));
        return isListening;
      }).then((_) => _flushSegments()),
    );
    return true;
  }

  /// 选实际下发的 localeId：本机识别器表里匹配系统语言的优先
  /// （精确地区 > 同语言任意地区）；表非空却无匹配则回落英文并置
  /// [recognizerFellBackToEnglish]；表为空探不到时按系统语言尝试。
  Future<String> _resolveLocaleId() async {
    if (Platform.isWindows) return systemLocaleTag.replaceAll('-', '_'); // 插件忽略，仅占位
    try {
      final locales = (await _stt.locales()).map((l) => l.localeId).toList();
      recognizerLocales = locales;
      if (locales.isNotEmpty) {
        final sys = systemLocaleTag.replaceAll('-', '_').toLowerCase();
        for (final l in locales) {
          if (l.replaceAll('-', '_').toLowerCase() == sys) return l;
        }
        final same = locales.where(_matchesSystemLanguage).firstOrNull;
        if (same != null) return same;
        if (systemLanguageCode != 'en') {
          recognizerFellBackToEnglish = true;
          LogUtil.e('AI 语音无 $systemLocaleTag 识别器，回落英文', tag: 'AiVoice');
        }
        return locales.where((l) => l.toLowerCase().startsWith('en')).firstOrNull ?? 'en_US';
      }
    } catch (_) {}
    return systemLocaleTag.replaceAll('-', '_');
  }

  String get _joinedSegments => _segments.join(_noSpaceSession ? '' : ' ');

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

  bool _isNoiseFinal(String text, double confidence) {
    if (isNoiseFragment(text) || isRepetitiveNoise(text)) return true;
    // VAD 门控：本会话没有真人声佐证的 final 是环境噪音误识别。
    if (!_vadTrustsTranscript) {
      LogUtil.v('AI 语音无 VAD 人声佐证已挡「${text.trim()}」sessionSpeech=${vadGate.sessionSpeech.inMilliseconds}ms', tag: 'AiVoice');
      return true;
    }
    final len = text.replaceAll(RegExp(r'[\s，。！？、,.!?；;：:]'), '').runes.length;
    if (!Platform.isWindows && confidence >= 0 && confidence < 0.3 && len <= 6) return true;
    if (_levelSamples >= 3 && len <= 4) {
      // 安卓 RMS 约 -2..10，正常说话多在 4 以上；峰值还不到 2 是动静。
      // 有环境基线时更严：峰值须高出持续底噪（风扇）一截。
      final base = _ambientLevelBaseline;
      if (Platform.isAndroid && _maxLevel < (base == null ? 2.0 : math.max(2.0, base + 1.5))) return true;
      // iOS 电平为 dB（负数），峰值低于 -50 基本没人声。
      if (Platform.isIOS && _maxLevel < (base == null ? -50.0 : math.max(-50.0, base + 8))) return true;
    }
    return false;
  }

  /// 结果入口：噪音碎片不上屏不提交；非 Windows 透传；Windows
  /// 逐段 final 先累积，静默一小会儿（主聆听 1.6s / 打断监听
  /// 0.9s）才整句 final，避免说半句停顿就被提交、后半句丢失。
  void _handleResult(String text, bool isFinal, {double confidence = -1}) {
    if (!isFinal) {
      // 碎片 partial 不上屏（单字/语气词），长成真话再显示；
      // 已有定稿段落时 partial 是续句，不挡。
      if (_segments.isEmpty && isNoiseFragment(text)) return;
      // VAD 门控可用却还没判到人声：多半是风扇误识别，先不上屏，
      // 真开口后 VAD 确认、后续 partial 自然显示。
      if (_segments.isEmpty && vadGate.available && vadGate.sessionSpeech == Duration.zero) return;
      if (!Platform.isWindows) {
        _resultCb?.call(text, false);
        return;
      }
      final trimmed = text.trim();
      // hypothesis 是当前短语的临时稿，拼在已定稿段落之后上屏。
      final shown = _joinedSegments + (_segments.isEmpty || trimmed.isEmpty ? trimmed : (_noSpaceSession ? trimmed : ' $trimmed'));
      if (shown.isNotEmpty) _resultCb?.call(shown, false);
      // 只有已有定稿段落时才靠静默整句提交；纯 hypothesis 等 final。
      if (_segments.isNotEmpty) _armSegmentTimer();
      return;
    }
    if (_isNoiseFinal(text, confidence)) {
      LogUtil.v('AI 语音噪音碎片已挡「${text.trim()}」confidence=$confidence maxLevel=$_maxLevel', tag: 'AiVoice');
      if (Platform.isWindows && _segments.isNotEmpty) {
        // 前面已有真话段落：丢掉这段噪音，静默后整句提交真话。
        _armSegmentTimer();
      } else {
        // 无真话：结束本会话通知页面重听。Windows 插件 final 后
        // 同会话后续结果会被其 Dart 层丢弃，必须停掉重开新会话，
        // 不能留着等静默超时把用户下一句吞了。
        if (_stt.isListening) unawaited(_stt.stop());
        _fireDone();
      }
      return;
    }
    if (!Platform.isWindows) {
      _resultCb?.call(text, true);
      _fireDone();
      return;
    }
    final trimmed = text.trim();
    if (trimmed.isNotEmpty && (_segments.isEmpty || _segments.last != trimmed)) {
      _segments.add(trimmed);
    }
    if (_joinedSegments.isNotEmpty) _resultCb?.call(_joinedSegments, false);
    _armSegmentTimer();
  }

  void _armSegmentTimer() {
    _segmentTimer?.cancel();
    _segmentTimer = Timer(Duration(milliseconds: _monitorSession ? 900 : 1600), () => _flushSegments());
  }

  /// 整句提交并结束本会话（Windows 累积段落时用）。
  void _flushSegments() {
    _segmentTimer?.cancel();
    if (!Platform.isWindows) {
      _fireDone();
      return;
    }
    final text = _joinedSegments.trim();
    _segments.clear();
    if (text.isNotEmpty && !isNoiseFragment(text) && !isRepetitiveNoise(text) && _vadTrustsTranscript) _resultCb?.call(text, true);
    if (_stt.isListening) unawaited(_stt.stop());
    _fireDone();
  }

  void _fireDone() {
    if (_sessionDoneFired) return;
    _sessionDoneFired = true;
    _doneCb?.call();
  }

  /// 会话中途改静默判定：打断监听（长静默）转主聆听（短静默）时用，
  /// 同一会话不重启，已听到的字不丢。Windows 累积段落同步切主聆听口径。
  void changePauseFor(Duration pauseFor) {
    _monitorSession = pauseFor > const Duration(seconds: 5);
    // 会话可能已被系统结束（静默超时）而页面 _listenActive 还没清，
    // speech_to_text 未监听时 changePauseFor 抛 ListenNotStartedException，必须守卫。
    if (_stt.isListening) {
      try {
        _stt.changePauseFor(pauseFor);
      } on ListenNotStartedException {
        // 守卫与调用之间会话刚结束：静默判定改不了就算了，页面侧会重开会话。
      }
    }
    if (_segments.isNotEmpty) _armSegmentTimer();
  }

  /// 松手结束聆听，等待 final 结果回调。
  Future<void> stopListen() async {
    if (Platform.isWindows && _segments.isNotEmpty) {
      _flushSegments();
      return;
    }
    if (_stt.isListening) await _stt.stop();
  }

  Future<void> cancelListen() async {
    // 等门控停完再返回，避免下一会话 start 与本次 stop 竞态误杀。
    await vadGate.stop();
    _segmentTimer?.cancel();
    _segments.clear();
    _sessionDoneFired = true;
    if (_stt.isListening) await _stt.cancel();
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
      for (final segment in segments) {
        if (gen != _speakGen || !_speaking) return;
        onSegment?.call(segment);
        await _speakOne(segment, lang, gen);
      }
    } catch (_) {
      // 单段失败不卡死整轮，下面统一收尾。
    }
    if (gen == _speakGen) _finishSpeak();
  }

  Future<void> _speakOne(String segment, String lang, int gen) async {
    if (Platform.isAndroid || Platform.isIOS) {
      // 原生 speak 的 Future 在播完/被停时完成。
      await _ttsChannel.invokeMethod('speak', {'text': segment, 'lang': lang, 'voice': selectedVoiceId});
      return;
    }
    final process = await _startDesktopTts(segment, languageTag: lang);
    if (gen != _speakGen || !_speaking) {
      process.kill();
      return;
    }
    _ttsProcess = process;
    await process.exitCode;
    if (identical(_ttsProcess, process)) _ttsProcess = null;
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
    _ttsProcess?.kill();
    _ttsProcess = null;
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
