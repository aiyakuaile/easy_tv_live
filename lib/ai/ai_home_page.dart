import 'dart:async';
import 'dart:io';
import 'dart:ui' show ImageFilter;

import 'package:material_ui/material_ui.dart';

import '../util/app_theme.dart';
import '../util/github_proxy.dart';
import '../widget/ambient_background.dart';
import 'ai_client.dart';
import 'ai_config.dart';
import 'ai_mascot.dart';
import 'ai_setting_page.dart';
import 'ai_tools.dart';
import 'ai_voice.dart';
import 'ai_web_search.dart';

/// AI 主页：GPT 语音通话形态（非列表对话）。
///
/// 全屏以 IP 吉祥物为中心，底部只显示当前一句字幕（聆听转写 /
/// 思考状态 / 回复当前句），历史收在右上角按钮的浮层里，工具结果
/// 卡片以浮层横排出现。点大麦克风开始通话后持续轮转：
/// 聆听 → 思考 → 说话 → 自动再聆听。
///
/// 随时打断（barge-in）三条链路：
/// 1. 语音：思考/说话期间麦克风保持监听（打断监听会话），听到用户
///    开口（转写出与播报内容不同的字，或思考期音量持续升高）立即
///    停 TTS + 取消生成，同一监听会话直接转为主聆听，不丢已说的话；
/// 2. 点按：点吉祥物/背景/红色停止钮，立即停并转聆听；
/// 3. 识别错：聆听中点「重说」或点吉祥物，丢弃当前转写重新听。
/// 平台限制：部分安卓机型系统识别与 TTS 不能真正同时工作，打断监听
/// 启动失败时自动退化为点按打断，状态条会提示。
/// hover 跳出层：只有 hovered 变化的那张卡动画，其余卡目标值不变、不动。
class _HoverLift extends StatelessWidget {
  const _HoverLift({required this.hovered, required this.child});

  final bool hovered;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(end: hovered ? 1.0 : 0.0),
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      builder: (context, t, child) => Transform.translate(
        offset: Offset(0, -14 * t),
        child: Transform.scale(scale: 1 + 0.13 * t, child: child),
      ),
      child: child,
    );
  }
}

/// AI 页响应式尺寸：按实际可用宽高（非设备类型）分档，
/// 手机竖/横、桌面大窗小窗、键盘弹起时都走同一套收缩规则。
class _AiLayout {
  const _AiLayout(this.width, this.height);

  factory _AiLayout.of(BuildContext context, BoxConstraints constraints) {
    final size = MediaQuery.sizeOf(context);
    return _AiLayout(
      constraints.hasBoundedWidth ? constraints.maxWidth : size.width,
      constraints.hasBoundedHeight ? constraints.maxHeight : size.height,
    );
  }

  final double width;
  final double height;

  /// 高度吃紧（手机横屏 / 桌面小窗 / 键盘弹起）。
  bool get compactHeight => height < 640;
  bool get veryCompactHeight => height < 500;

  /// 桌面大窗：内容限宽居中，不拉满整屏。
  bool get wide => width >= 900;
  double get contentMaxWidth => wide ? 760 : width;

  /// 扇形卡片组最大高度；实际高度再按宽度缩放比收，不留空档。
  double get fanMaxHeight => veryCompactHeight
      ? (height * 0.30).clamp(108.0, 150.0)
      : compactHeight
      ? 182
      : (wide && height >= 900 ? 292 : 254);

  double get subtitleFontSize => veryCompactHeight
      ? 17
      : compactHeight
      ? 19
      : 22;
  double get subtitleMinHeight => veryCompactHeight
      ? 40
      : compactHeight
      ? 48
      : 64;
  double get micSize => veryCompactHeight
      ? 58
      : compactHeight
      ? 66
      : 80;
  double get micOuterSize => veryCompactHeight
      ? 78
      : compactHeight
      ? 90
      : 108;
  double get sideButtonSize => veryCompactHeight
      ? 46
      : compactHeight
      ? 50
      : 54;
}

class AiHomePage extends StatefulWidget {
  /// 语音唤醒/悬浮窗招呼进来时自动开始通话聆听。
  final bool autoStartCall;
  const AiHomePage({super.key, this.autoStartCall = false});

  @override
  State<AiHomePage> createState() => _AiHomePageState();
}

enum _Phase { idle, listening, thinking, speaking }

class _Turn {
  final bool fromUser;
  String text;
  _Turn({required this.fromUser, this.text = ''});
}

class _AiHomePageState extends State<AiHomePage> with TickerProviderStateMixin {
  final _tools = AiTools();
  final _voice = AiVoice();
  final _input = TextEditingController();
  final _history = <_Turn>[];

  late final AnimationController _pulse;

  /// 卡片组入场/退场共用一条时间轴：forward=扇形展开，
  /// reverse=收拢消失。选中卡片时立即 reverse，不等找源/打开播放。
  late final AnimationController _cardsAnim;

  AiConfig? _config;
  AiClient? _client;
  bool _loading = true;

  _Phase _phase = _Phase.idle;

  /// 通话进行中：说话结束自动再聆听，直到挂断。
  bool _inCall = false;
  bool _typing = false;

  /// 当前字幕（只显示一段）：聆听=转写，思考=用户原话，
  /// 说话=正在朗读的那一段（跟 TTS 逐段推进）。
  String _subtitle = '';
  bool _subtitleFromUser = false;
  String _status = '';

  /// 正在播报的文本（回声过滤：打断监听听到的若是播报本身则忽略）。
  String _spokenText = '';

  List<AiResultItem> _cards = const [];
  int? _hoverCardIndex;

  /// 卡片组退场中（选中/关闭/新一轮提交后）：动画播完才真正清空，
  /// 期间新到的结果先排队，退场结束再入场，避免新旧卡片硬切。
  bool _cardsExiting = false;
  int? _selectedCardIndex;
  List<AiResultItem>? _pendingCards;
  int _cardsAnimSeq = 0;

  /// 点卡动作进行中防重复点（退场期间卡片还在画面上）。
  bool _cardActionInProgress = false;

  /// 订阅长条添加中（按卡片编号）：点击后原地更新状态，
  /// 不退场、不消失，与影视卡片选中逻辑完全分开。
  final Set<int> _addingSubscriptionIndexes = {};

  /// 轮次代次：打断/新一轮自增，旧轮次的回调（流式增量、播报完成、
  /// 工具结果）全部作废，避免打断后旧回复又冒出来。
  int _turnSeq = 0;

  /// 监听会话代次与模式：同一会话可在打断监听↔主聆听间转换。
  int _listenSeq = 0;
  bool _listenActive = false;
  bool _listenStarting = false;
  bool _monitorMode = false;
  String _partial = '';
  int _monitorFailures = 0;
  bool _bargeAvailable = true;
  int _loudSamples = 0;

  /// 打断候选：首次听到非回声字的时间与文本。打断门限比主聆听
  /// 更严——须持续有效语音（长够/持续够久）才打断，风扇碎片
  /// 一闪而过的字不触发。
  DateTime? _bargeCandidateSince;
  String _bargeCandidateText = '';

  /// 被挡下的打断碎片记录（归一文本→时刻）：同一碎片反复出现
  /// 是环境噪音特征，学习后直接抑制；短时多次被挡进入嘈杂
  /// 模式，打断门限再抬高两分钟。
  final Map<String, List<DateTime>> _rejectedBarge = {};
  DateTime? _noisyUntil;
  Timer? _monitorRestart;
  Timer? _stopFallback;
  Timer? _quietHintTimer;

  ({String title, String body})? _voiceHint;

  /// 麦克风电平（聆听中显示，排查「声音太小/没收到音」）。
  double _soundLevel = 0;
  double _maxSoundLevel = 0;
  DateTime? _listenStartedAt;

  bool get _zh => Localizations.localeOf(context).languageCode == 'zh';
  String _t(String zh, String en) => _zh ? zh : en;
  bool get _ready => _config?.isReady ?? false;

  AiMascotState get _mascotState => switch (_phase) {
    _Phase.listening => AiMascotState.listening,
    _Phase.thinking => AiMascotState.thinking,
    // 找到结果出卡片时惊喜播报；普通说话挥手形态。
    _Phase.speaking => _cards.isNotEmpty ? AiMascotState.surprise : AiMascotState.speaking,
    _Phase.idle =>
      _voiceHint != null
          ? AiMascotState.confused
          : _cards.isNotEmpty
          ? AiMascotState.happy
          : (!_inCall && _history.isNotEmpty ? AiMascotState.sleeping : AiMascotState.idle),
  };

  @override
  void initState() {
    super.initState();
    _pulse = AnimationController(vsync: this, duration: const Duration(milliseconds: 1600))..repeat();
    _cardsAnim = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 920),
      reverseDuration: const Duration(milliseconds: 340),
    );
    // VAD 人声确认（桌面 Silero 门控）：思考期真开口立即打断，
    // 不等 ASR 出字；风扇噪音 VAD 不判人声，不会误触发。
    _voice.onVadSpeechConfirmed = () {
      if (!mounted || !_monitorMode || _phase != _Phase.thinking) return;
      _interrupt(carryPartial: _partial);
    };
    unawaited(_loadConfig());
  }

  @override
  void dispose() {
    _turnSeq++;
    _listenSeq++;
    _monitorRestart?.cancel();
    _stopFallback?.cancel();
    _quietHintTimer?.cancel();
    _client?.cancelCurrent();
    _pulse.dispose();
    _cardsAnim.dispose();
    _voice.dispose();
    _input.dispose();
    super.dispose();
  }

  Future<void> _loadConfig() async {
    final config = await AiConfig.load();
    if (!mounted) return;
    setState(() {
      _config = config;
      _client = config.isReady ? AiClient(config) : null;
      _loading = false;
    });
    if (widget.autoStartCall && config.isReady) _startCall();
  }

  // —— 卡片组入场/退场 ——

  /// 展示一组新卡片：旧组还在画面上时先退场再入场，不硬切；
  /// 退场途中到达的结果排队，退场结束自动接上。
  void _showCards(List<AiResultItem> results) {
    if (!mounted || results.isEmpty) return;
    // 同一组订阅长条的状态更新（已添加标记）：原地刷新，
    // 不退场再入场。
    if (!_cardsExiting &&
        _cards.isNotEmpty &&
        _cards.first.isSubscription &&
        results.first.isSubscription &&
        _cards.length == results.length &&
        [for (var i = 0; i < _cards.length; i++) _cards[i].tempSourceUrl == results[i].tempSourceUrl].every((e) => e)) {
      setState(() => _cards = List.of(results));
      return;
    }
    if (_cardsExiting || _cards.isNotEmpty) {
      _pendingCards = List.of(results);
      if (!_cardsExiting) _dismissCards();
      return;
    }
    _cardsAnimSeq++;
    setState(() {
      _cards = List.of(results);
      _cardsExiting = false;
      _selectedCardIndex = null;
      _hoverCardIndex = null;
    });
    _cardsAnim.forward(from: 0);
  }

  /// 卡片组立即退场：选中时被选卡上冲放大、其余收拢散开，
  /// 动画播完才清空数据。选中/关闭/新一轮提交都走这里，
  /// 不等后续找源或播放打开，页面上不残留旧卡片组。
  void _dismissCards({int? selectedIndex, bool clearPending = false}) {
    if (clearPending) _pendingCards = null;
    if (_cards.isEmpty) return;
    if (_cardsExiting) {
      if (selectedIndex != null && _selectedCardIndex != selectedIndex) {
        setState(() => _selectedCardIndex = selectedIndex);
      }
      return;
    }
    final seq = ++_cardsAnimSeq;
    setState(() {
      _cardsExiting = true;
      _selectedCardIndex = selectedIndex;
      _hoverCardIndex = null;
    });
    unawaited(
      _cardsAnim.reverse().whenComplete(() {
        if (!mounted || seq != _cardsAnimSeq || !_cardsExiting) return;
        final pending = _pendingCards;
        _pendingCards = null;
        setState(() {
          _cards = const [];
          _cardsExiting = false;
          _selectedCardIndex = null;
        });
        if (pending != null && pending.isNotEmpty) _showCards(pending);
      }),
    );
  }

  // —— 通话轮转 ——

  void _startCall() {
    if (!_ready) return;
    setState(() {
      _inCall = true;
      _typing = false;
      _voiceHint = null;
    });
    unawaited(_listenTurn());
  }

  void _endCall() {
    _turnSeq++;
    _client?.cancelCurrent();
    unawaited(_voice.stopSpeak());
    unawaited(_cancelListenSession());
    setState(() {
      _inCall = false;
      _phase = _Phase.idle;
      _subtitle = '';
      _status = '';
      _spokenText = '';
    });
  }

  /// 主聆听一轮：转写实时上字幕，说完（final/静默）自动提交。
  Future<void> _listenTurn({String carryPartial = ''}) async {
    if (!mounted || !_ready) return;
    setState(() {
      _phase = _Phase.listening;
      _subtitleFromUser = true;
      _subtitle = carryPartial.isEmpty ? _t('我在听…', 'Listening…') : carryPartial;
      _status = '';
      _spokenText = '';
    });
    if (_listenActive && _voice.isListening) {
      // 打断监听会话直接转主聆听：已说的话不丢，继续听完。
      _monitorMode = false;
      _partial = carryPartial;
      _voice.changePauseFor(const Duration(milliseconds: 3500));
      return;
    }
    // 会话已被系统结束但标记未清：清掉重开，别对着死会话改静默判定。
    _listenActive = false;
    await _startListenSession(monitor: false);
  }

  /// 提交一句话：思考（可语音/点按打断）→ 说话（可打断）→ 通话中自动再听。
  Future<void> _submit(String raw) async {
    final text = raw.trim();
    final client = _client;
    if (text.isEmpty || client == null) return;
    // 新一句话（含语音「播第几个」）一提交，旧卡片组立即退场；
    // 订阅长条除外：语音「全部添加」后要原地更新已添加状态，
    // 不能消失，等新结果或用户关闭再走。
    if (_cards.isEmpty || !_cards.first.isSubscription) {
      _dismissCards(clearPending: true);
    }
    final seq = ++_turnSeq;
    // 若上一轮还在生成（打字插话等），先取消，避免两轮并发抢工具/历史。
    client.cancelCurrent();
    // 提交前的主聆听会话结束；随后开打断监听守着思考/说话全程。
    await _cancelListenSession();
    await _voice.stopSpeak();
    if (!mounted || seq != _turnSeq) return;
    final reply = _Turn(fromUser: false);
    setState(() {
      _history.add(_Turn(fromUser: true, text: text));
      _history.add(reply);
      _phase = _Phase.thinking;
      _subtitleFromUser = true;
      _subtitle = text;
      _status = _t('正在想…', 'Thinking…');
      _voiceHint = null;
      _input.clear();
    });
    _startMonitor(seq);
    try {
      final answer = await client.send(
        text,
        _tools,
        context,
        onDelta: (delta) {
          // 流式增量只累积进历史，不上字幕：整段上屏会先闪巨长
          // 一行、句末又只剩尾巴。字幕等说话阶段跟朗读逐段推进。
          if (!mounted || seq != _turnSeq) return;
          reply.text += delta;
        },
        onStatus: (status) {
          if (mounted && seq == _turnSeq) setState(() => _status = status);
        },
        onResults: (results) {
          if (!mounted || seq != _turnSeq) return;
          _showCards(results);
        },
      );
      if (!mounted || seq != _turnSeq) return;
      if (answer.trim().isNotEmpty) reply.text = answer;
      if (_cards.isEmpty && !_cardsExiting && _pendingCards == null && _tools.lastResults.isNotEmpty) {
        _showCards(_tools.lastResults);
      }
      final speakText = reply.text.trim();
      if (speakText.isEmpty) {
        _afterTurn(seq);
        return;
      }
      setState(() {
        _phase = _Phase.speaking;
        _status = '';
        _subtitleFromUser = false;
        _subtitle = AiVoice.speechSegments(speakText).firstOrNull ?? '';
        _spokenText = AiVoice.shortenForSpeech(speakText);
      });
      // 打断监听若在思考期已静默结束，这里补开，边播边听。
      if (!_listenActive) _startMonitor(seq);
      await _voice.speak(
        speakText,
        onSegment: (segment) {
          if (mounted && seq == _turnSeq && _phase == _Phase.speaking) {
            setState(() => _subtitle = segment);
          }
        },
        onDone: () {
          if (mounted && seq == _turnSeq && _phase == _Phase.speaking) {
            _afterTurn(seq);
          }
        },
      );
    } on AiChatCancelled {
      // 已被打断：页面状态由打断动作接管，这里什么都不做。
    } catch (e) {
      if (!mounted || seq != _turnSeq) return;
      final message = e is AiClientException ? e.message : _t('出错了，稍后再试一次吧。', 'Something went wrong, please try again.');
      reply.text = message;
      setState(() {
        _phase = _Phase.speaking;
        _status = '';
        _subtitleFromUser = false;
        _subtitle = AiVoice.speechSegments(message).firstOrNull ?? message;
        _spokenText = message;
      });
      if (!_listenActive) _startMonitor(seq);
      await _voice.speak(
        message,
        onSegment: (segment) {
          if (mounted && seq == _turnSeq && _phase == _Phase.speaking) {
            setState(() => _subtitle = segment);
          }
        },
        onDone: () {
          if (mounted && seq == _turnSeq && _phase == _Phase.speaking) {
            _afterTurn(seq);
          }
        },
      );
    }
  }

  /// 一轮结束：通话中自动再聆听，否则回待机。
  void _afterTurn(int seq) {
    if (!mounted || seq != _turnSeq) return;
    _spokenText = '';
    if (_inCall) {
      unawaited(_listenTurn());
    } else {
      unawaited(_cancelListenSession());
      setState(() {
        _phase = _Phase.idle;
        _status = '';
      });
    }
  }

  // —— 打断 ——

  /// 立即打断思考/说话，转入聆听。[carryPartial] 为打断时已听到的字。
  void _interrupt({String carryPartial = ''}) {
    if (_phase != _Phase.thinking && _phase != _Phase.speaking) return;
    _turnSeq++;
    _client?.cancelCurrent();
    unawaited(_voice.stopSpeak());
    _spokenText = '';
    if (!_inCall) setState(() => _inCall = true);
    unawaited(_listenTurn(carryPartial: carryPartial));
  }

  /// 识别错了：丢弃当前转写，重新听。
  Future<void> _redoListen() async {
    if (_phase != _Phase.listening) return;
    await _cancelListenSession();
    if (!mounted) return;
    setState(() {
      _partial = '';
      _subtitle = _t('好，重新说…', 'Okay, say it again…');
    });
    await _startListenSession(monitor: false);
  }

  /// 点吉祥物/背景：思考/说话=打断，聆听=重说，待机=开始通话。
  void _tapStage() {
    switch (_phase) {
      case _Phase.thinking:
      case _Phase.speaking:
        _interrupt();
      case _Phase.listening:
        unawaited(_redoListen());
      case _Phase.idle:
        _startCall();
    }
  }

  // —— 监听会话（主聆听 / 打断监听共用） ——

  Future<void> _startListenSession({required bool monitor}) async {
    if (_listenStarting || _listenActive) return;
    _listenStarting = true;
    final seq = ++_listenSeq;
    _monitorMode = monitor;
    _partial = '';
    _loudSamples = 0;
    _bargeCandidateSince = null;
    _bargeCandidateText = '';
    final ok = await _voice.startListen(
      // 打断监听边播边听，不能开听就停播报。
      stopSpeaking: !monitor,
      pauseFor: monitor ? const Duration(seconds: 10) : const Duration(milliseconds: 3500),
      onSoundLevel: (level) => _onSoundLevel(seq, level),
      onResult: (text, isFinal) => _onListenResult(seq, text, isFinal),
      onDone: () => _onListenDone(seq),
      onError: (failure, detail) {
        if (!mounted || seq != _listenSeq) return;
        if (_monitorMode) {
          _monitorFailed();
        } else if (_partial.trim().isEmpty) {
          _showVoiceFailure(failure);
        }
      },
    );
    _listenStarting = false;
    if (!mounted || seq != _listenSeq) {
      // 启动期间被取消/挂断：把刚起来的识别会话停掉，别留着空听。
      if (ok) unawaited(_voice.cancelListen());
      return;
    }
    if (!ok) {
      _listenActive = false;
      if (monitor) {
        _monitorFailed();
      } else {
        setState(() {
          _inCall = false;
          _phase = _Phase.idle;
          _subtitle = '';
        });
        _showVoiceFailure(_voice.lastFailure);
      }
      return;
    }
    _listenActive = true;
    if (monitor) _monitorFailures = 0;
    if (!monitor && mounted) {
      if (_voice.recognizerFellBackToEnglish) {
        _voiceHint = (
          title: _t('当前是英文识别', 'Currently recognizing English'),
          body: Platform.isWindows
              ? _t(
                  'Windows 默认语音识别是英文，与系统语言（${AiVoice.systemLocaleTag}）不一致。'
                      '到 Windows 设置 → 时间和语言 → 语音，把默认语音识别设为对应语言后会自动跟随。',
                  'The Windows default speech recognizer is English, not your system language '
                      '(${AiVoice.systemLocaleTag}). Set the default recognizer in Windows Settings → Time & language → Speech.',
                )
              : _t(
                  '本机没有 ${AiVoice.systemLocaleTag} 语音识别器，先用英文识别；装好对应语言包后会自动跟随系统语言。',
                  'No ${AiVoice.systemLocaleTag} recognizer on this device, using English for now. Install the language pack and it will follow your system language.',
                ),
        );
      }
      // 刷新状态胶囊里的实际识别语言，并重置电平统计。
      setState(() {
        _soundLevel = 0;
        _maxSoundLevel = 0;
        _listenStartedAt = DateTime.now();
      });
      _quietHintTimer?.cancel();
      _quietHintTimer = Timer(const Duration(milliseconds: 4500), () {
        if (mounted && _phase == _Phase.listening) setState(() {});
      });
    }
  }

  Future<void> _cancelListenSession() async {
    _listenSeq++;
    _listenActive = false;
    _monitorMode = false;
    _partial = '';
    _monitorRestart?.cancel();
    _stopFallback?.cancel();
    await _voice.cancelListen();
  }

  void _onListenResult(int seq, String text, bool isFinal) {
    if (!mounted || seq != _listenSeq) return;
    if (_monitorMode) {
      _onMonitorResult(text, isFinal);
      return;
    }
    _partial = text;
    setState(() {
      _subtitleFromUser = true;
      _subtitle = text.isEmpty ? _t('我在听…', 'Listening…') : text;
    });
    if (isFinal && text.trim().isNotEmpty) {
      _listenActive = false;
      unawaited(_submit(text));
    }
  }

  /// 打断监听听到内容：与播报不同的字 = 用户开口，立即打断；
  /// 与播报相同 = 回声，忽略（会话继续）。
  void _onMonitorResult(String text, bool isFinal) {
    final heard = text.trim();
    if (heard.isEmpty) return;
    if (_isEcho(heard)) {
      _bargeCandidateSince = null;
      if (isFinal) _restartMonitorSoon();
      return;
    }
    const stopWords = {'停', '停下', '别说了', '等一下', '等等', 'stop', 'wait'};
    final norm = heard.replaceAll(RegExp(r'[\s，。！？、,.!?；;：:]'), '').toLowerCase();
    final isStop = stopWords.contains(norm);
    // 碎片/重复型噪音不打断；final 被挡记入环境噪音学习。
    if (!isStop && (AiVoice.isNoiseFragment(heard) || AiVoice.isRepetitiveNoise(heard))) {
      if (isFinal) _rejectBarge(norm);
      return;
    }
    // 已学习的噪音碎片反复出现：直接抑制。
    if (!isStop && (_rejectedBarge[norm]?.length ?? 0) >= 2) {
      if (isFinal) _rejectBarge(norm);
      return;
    }
    final now = DateTime.now();
    _bargeCandidateSince ??= now;
    final grew = norm.length > _bargeCandidateText.length;
    _bargeCandidateText = norm;
    final heldMs = now.difference(_bargeCandidateSince!).inMilliseconds;
    final noisy = _noisyUntil != null && now.isBefore(_noisyUntil!);
    // 更严打断门限：停词立即；其余须有效语音持续——partial 要
    // 长够且持续够久（嘈杂模式再抬高），final 短句须有持续
    // 过程佐证，两字碎片永不打断。VAD 门控可用时另须真人声
    // 累计佐证（播报期 TTS 也会触发 VAD，故只作必要条件之一）。
    final vadOk = !_voice.vadGate.available || _voice.vadGate.sessionSpeech >= const Duration(milliseconds: 200);
    final bool pass;
    if (isStop) {
      pass = true;
    } else if (!vadOk) {
      pass = false;
    } else if (isFinal) {
      pass = norm.length >= 5 || (norm.length >= 3 && heldMs >= (noisy ? 1200 : 600));
    } else {
      pass = noisy ? (norm.length >= 8 && heldMs >= 1200 && grew) : (norm.length >= 8 || (norm.length >= 5 && heldMs >= 500));
    }
    if (!pass) {
      if (isFinal) _rejectBarge(norm);
      return;
    }
    _bargeCandidateSince = null;
    _bargeCandidateText = '';
    if (isFinal) {
      // 这句已经说完：打断并直接提交，不必再听一遍。
      _listenActive = false;
      _monitorMode = false;
      _turnSeq++;
      _client?.cancelCurrent();
      unawaited(_voice.stopSpeak());
      _spokenText = '';
      if (!_inCall) setState(() => _inCall = true);
      unawaited(_submit(heard));
    } else {
      // 还在说：打断并把同一会话转主聆听，已听到的字带过去。
      _interrupt(carryPartial: heard);
    }
  }

  /// 打断碎片被挡：记录学习并续上打断监听；30 秒内被挡 3 次
  /// 判定环境嘈杂（如风扇持续误识别），两分钟内打断门限抬高。
  void _rejectBarge(String norm) {
    final now = DateTime.now();
    final list = _rejectedBarge.putIfAbsent(norm, () => []);
    list.removeWhere((t) => now.difference(t) > const Duration(seconds: 90));
    list.add(now);
    final recent = _rejectedBarge.values.expand((e) => e).where((t) => now.difference(t) <= const Duration(seconds: 30)).length;
    if (recent >= 3) _noisyUntil = now.add(const Duration(minutes: 2));
    _bargeCandidateSince = null;
    _bargeCandidateText = '';
    _restartMonitorSoon();
  }

  /// 电平回调：主聆听显示电平条；思考期打断监听靠音量判定开口。
  void _onSoundLevel(int seq, double level) {
    if (!mounted || seq != _listenSeq) return;
    if (!_monitorMode && _phase == _Phase.listening) {
      if (level > _maxSoundLevel) _maxSoundLevel = level;
      // 只在变化明显时刷新，避免电平回调刷爆重建。
      if ((level - _soundLevel).abs() >= 0.6) setState(() => _soundLevel = level);
      return;
    }
    if (!_monitorMode) return;
    if (_phase != _Phase.thinking) return;
    // 安卓 RMS 约 -2..10，正常说话多在 5 以上；连续 5 个采样才
    // 触发，持续底噪（风扇）电平恒定不突起、靠 VAD/文本门限挡。
    if (level >= 5.5) {
      if (++_loudSamples >= 5) {
        _loudSamples = 0;
        _interrupt(carryPartial: _partial);
      }
    } else {
      _loudSamples = 0;
    }
  }

  void _onListenDone(int seq) {
    if (!mounted || seq != _listenSeq) return;
    final wasMonitor = _monitorMode;
    _listenActive = false;
    if (wasMonitor) {
      // 打断监听静默超时结束：思考/说话还在继续就续上，保持持续监听。
      if (_phase == _Phase.thinking || _phase == _Phase.speaking) {
        _restartMonitorSoon();
      }
      return;
    }
    if (_phase != _Phase.listening) return;
    final text = _partial.trim();
    // 静默超时提交 partial 前过噪音门限，动静碎片不提交、继续听。
    if (text.isNotEmpty && !AiVoice.isNoiseFragment(text)) {
      unawaited(_submit(text));
    } else if (_inCall) {
      // 通话中没说话：继续听，不打扰。
      unawaited(_listenTurn());
    } else {
      setState(() {
        _phase = _Phase.idle;
        _subtitle = '';
      });
    }
  }

  void _startMonitor(int turnSeq) {
    if (_listenActive || !_bargeAvailable) return;
    // 稍等片刻再开，避免把用户上一句的尾音当成打断。
    _monitorRestart?.cancel();
    _monitorRestart = Timer(const Duration(milliseconds: 350), () {
      if (!mounted || turnSeq != _turnSeq) return;
      if (_phase != _Phase.thinking && _phase != _Phase.speaking) return;
      if (!_listenActive) unawaited(_startListenSession(monitor: true));
    });
  }

  void _restartMonitorSoon() {
    _monitorRestart?.cancel();
    _monitorRestart = Timer(const Duration(milliseconds: 600), () {
      if (!mounted) return;
      if ((_phase == _Phase.thinking || _phase == _Phase.speaking) && !_listenActive && _bargeAvailable) {
        unawaited(_startListenSession(monitor: true));
      }
    });
  }

  /// 打断监听起不来（平台识别与播报冲突等）：退化为点按打断并明示。
  void _monitorFailed() {
    _listenActive = false;
    if (++_monitorFailures >= 3) {
      _bargeAvailable = false;
      if (mounted && (_phase == _Phase.thinking || _phase == _Phase.speaking)) {
        setState(() => _status = _t('这台设备边播边听不兼容，点我可以打断', 'Tap me to interrupt on this device'));
      }
      return;
    }
    _restartMonitorSoon();
  }

  bool _isEcho(String heard) {
    if (_spokenText.isEmpty) return false;
    String norm(String s) => s.replaceAll(RegExp(r'[\s，。！？、,.!?；;：:]'), '').toLowerCase();
    final h = norm(heard);
    final s = norm(_spokenText);
    if (h.isEmpty || s.isEmpty) return false;
    return s.contains(h) || h.contains(s);
  }

  // —— 播放卡片 ——

  /// 点订阅长条添加：原地更新状态（添加中 → 已添加），
  /// 长条不消失、不退场，不打断通话轮转。
  Future<void> _addSubscription(AiResultItem item) async {
    if (item.added || _addingSubscriptionIndexes.contains(item.index)) return;
    setState(() => _addingSubscriptionIndexes.add(item.index));
    try {
      final result = await _tools.execute(
        context,
        'save_temp_source',
        {'index': item.index},
        onResults: (results) {
          if (mounted) _showCards(results);
        },
      );
      if (!mounted) return;
      if (result['ok'] == true) {
        setState(() => item.added = true);
      } else {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(result['error']?.toString() ?? _t('添加失败，换一条试试', 'Could not add this one'))));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_t('添加失败，换一条试试', 'Could not add this one'))));
      }
    } finally {
      if (mounted) setState(() => _addingSubscriptionIndexes.remove(item.index));
    }
  }

  Future<void> _play(AiResultItem item) async {
    if (_cardActionInProgress) return;
    _cardActionInProgress = true;
    // 选中即退场：不等找源/打开播放，卡片组立刻带动画消失；
    // 推荐卡找源出的新卡片会在退场结束后入场。
    _dismissCards(selectedIndex: item.index);
    _turnSeq++;
    _client?.cancelCurrent();
    await _voice.stopSpeak();
    await _cancelListenSession();
    if (!mounted) return;
    setState(() {
      _phase = _Phase.thinking;
      _status = item.isSubscription
          ? _t('正在添加订阅源…', 'Adding subscription…')
          : item.isRecommendation
          ? _t('正在找播放源…', 'Finding a source…')
          : _t('正在打开播放…', 'Opening…');
      _subtitle = item.title;
      _subtitleFromUser = false;
    });
    try {
      final result = await _tools.execute(
        context,
        item.isSubscription
            ? 'save_temp_source'
            : item.isLive
            ? 'play_live_stream'
            : item.isRecommendation
            ? 'pick_recommendation'
            : 'play_media',
        {'index': item.index},
        onResults: (results) {
          if (mounted) _showCards(results);
        },
        onStatus: (status) {
          if (mounted) setState(() => _status = status);
        },
      );
      if (item.isRecommendation && result['ok'] == true && (result['count'] as int? ?? 0) == 0 && mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(_t('这部暂时没找到播放源，换一部试试', 'No source found for this one yet — try another'))));
      }
      if (item.isSubscription && result['ok'] == true && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_t('订阅源已添加', 'Subscription added'))));
      }
      if (result['ok'] != true && mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(result['error']?.toString() ?? _t('播放失败，换一个试试', 'Could not play this one'))));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_t('播放失败，换一个试试', 'Could not play this one'))));
      }
    } finally {
      _cardActionInProgress = false;
      if (mounted) {
        setState(() {
          _phase = _Phase.idle;
          _status = '';
          _subtitle = '';
        });
        // 通话中点播回来继续听。
        if (_inCall) unawaited(_listenTurn());
      }
    }
  }

  void _showVoiceFailure(AiVoiceFailure failure) {
    final windows = Platform.isWindows;
    final hint = switch (failure) {
      AiVoiceFailure.permissionDenied => (
        title: _t('麦克风权限没开', 'Microphone permission is off'),
        body: windows
            ? _t(
                '到 Windows 设置 → 隐私和安全性 → 麦克风，允许桌面应用访问麦克风，再点一次麦克风。',
                'In Windows Settings → Privacy & security → Microphone, allow desktop apps, then tap the mic again.',
              )
            : _t('到系统设置里给本应用打开麦克风权限，再点一次麦克风。', 'Allow microphone access for this app in system settings, then tap the mic again.'),
      ),
      AiVoiceFailure.noRecognizerForLanguage => (
        title: _t('系统语言语音识别没设好', 'Speech recognition for your system language is not set up'),
        body: windows
            ? _t(
                '到 Windows 设置 → 时间和语言 → 语音，添加与系统语言（${AiVoice.systemLocaleTag}）对应的语音识别，装好再点麦克风。',
                'In Windows Settings → Time & language → Speech, add speech recognition for your system language (${AiVoice.systemLocaleTag}), then tap the mic again.',
              )
            : _t(
                '系统里还没有 ${AiVoice.systemLocaleTag} 语音识别，先打字告诉我吧。',
                'No ${AiVoice.systemLocaleTag} recognizer on this device yet — please type for now.',
              ),
      ),
      AiVoiceFailure.initFailed || AiVoiceFailure.listenFailed => (
        title: windows
            ? _t('Windows 语音识别没准备好', 'Windows speech recognition is not ready')
            : _t('语音识别启动失败', 'Speech recognition failed to start'),
        body: windows
            ? _t(
                '到 Windows 设置 → 时间和语言 → 语音，确认已装与系统语言对应的语音识别；再到隐私和安全性 → 麦克风，允许桌面应用访问。弄好再点麦克风。',
                'In Windows Settings → Time & language → Speech, make sure speech recognition for your system language is installed; also allow desktop apps under Privacy & security → Microphone.',
              )
            : _t('先打字告诉我吧，稍后再点麦克风试试。', 'Please type for now, and try the mic again later.'),
      ),
      _ => (
        title: _t('语音识别中断了', 'Speech recognition was interrupted'),
        body: _t('再点一次麦克风试试，或先打字告诉我。', 'Tap the mic to try again, or type instead.'),
      ),
    };
    setState(() => _voiceHint = hint);
  }

  Future<void> _openSettings() async {
    await Navigator.of(context).push(MaterialPageRoute(fullscreenDialog: true, builder: (_) => const AiSettingPage()));
    if (mounted) unawaited(_loadConfig());
  }

  void _showHistory() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      constraints: const BoxConstraints(maxWidth: 760),
      builder: (context) => DraggableScrollableSheet(
        initialChildSize: 0.55,
        minChildSize: 0.3,
        maxChildSize: 0.9,
        expand: false,
        builder: (context, scrollController) => ClipRRect(
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
            child: Container(
              color: const Color(0xFF141C2E).withValues(alpha: 0.88),
              child: Column(
                children: [
                  const SizedBox(height: 10),
                  Container(
                    width: 42,
                    height: 5,
                    decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.3), borderRadius: BorderRadius.circular(999)),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 14, 20, 6),
                    child: Row(
                      children: [
                        Text(
                          _t('对话记录', 'Conversation'),
                          style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w700),
                        ),
                        const Spacer(),
                        IconButton(
                          tooltip: _t('关闭', 'Close'),
                          onPressed: () => Navigator.of(context).pop(),
                          icon: Icon(Icons.close_rounded, color: Colors.white.withValues(alpha: 0.7)),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: _history.isEmpty
                        ? Center(
                            child: Text(_t('还没有对话', 'No conversation yet'), style: TextStyle(color: Colors.white.withValues(alpha: 0.55))),
                          )
                        : ListView.builder(
                            controller: scrollController,
                            padding: const EdgeInsets.fromLTRB(20, 6, 20, 24),
                            itemCount: _history.length,
                            itemBuilder: (context, i) {
                              final turn = _history[i];
                              if (turn.text.trim().isEmpty) return const SizedBox.shrink();
                              return Padding(
                                padding: const EdgeInsets.only(bottom: 14),
                                child: Column(
                                  crossAxisAlignment: turn.fromUser ? CrossAxisAlignment.end : CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      turn.fromUser ? _t('你', 'You') : _t('V仔', 'V仔'),
                                      style: TextStyle(
                                        color: turn.fromUser ? AppTheme.bright : Colors.white.withValues(alpha: 0.5),
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    const SizedBox(height: 3),
                                    SelectableText(
                                      turn.text,
                                      style: TextStyle(color: Colors.white.withValues(alpha: 0.92), fontSize: 15, height: 1.45),
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  // —— UI ——

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: AmbientBackground(
        child: SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final layout = _AiLayout.of(context, constraints);
              if (_loading) return const Center(child: CircularProgressIndicator());
              if (!_ready) return _buildSetupGuide(layout);
              return Stack(
                children: [
                  // 背景大面积点按：打断/重说/开始通话。
                  Positioned.fill(
                    child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: _tapStage),
                  ),
                  Column(
                    children: [
                      _buildHeader(layout),
                      Expanded(child: _buildStage(layout)),
                      if (_cards.isNotEmpty) _buildCardsOverlay(layout),
                      // 键盘弹起且高度吃紧时让位给输入条，避免整列溢出。
                      if (!((_typing || _voiceHint != null) && layout.veryCompactHeight)) _buildSubtitle(layout),
                      if (_voiceHint != null) _buildVoiceHint(layout),
                      if (_typing) _buildTypingBar(layout),
                      _buildControls(layout),
                    ],
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(_AiLayout layout) {
    return Padding(
      padding: EdgeInsets.fromLTRB(8, layout.veryCompactHeight ? 0 : 6, 8, 0),
      child: Row(
        children: [
          IconButton(
            visualDensity: layout.veryCompactHeight ? VisualDensity.compact : null,
            tooltip: _t('返回', 'Back'),
            onPressed: () => Navigator.of(context).maybePop(),
            icon: const Icon(Icons.arrow_back_rounded, color: Colors.white),
          ),
          Expanded(child: Center(child: _buildPhasePill(layout))),
          IconButton(
            tooltip: _t('对话记录', 'Conversation history'),
            onPressed: _showHistory,
            icon: const Icon(Icons.history_rounded, color: Colors.white),
          ),
          IconButton(
            tooltip: _t('AI 配置', 'AI Settings'),
            onPressed: () => unawaited(_openSettings()),
            icon: const Icon(Icons.settings_outlined, color: Colors.white),
          ),
        ],
      ),
    );
  }

  Widget _buildPhasePill(_AiLayout layout) {
    final recognizer = _voice.activeRecognizerLocale;
    final (label, color) = switch (_phase) {
      _Phase.listening => (
        recognizer.isEmpty ? _t('聆听中', 'Listening') : '${_t('聆听中', 'Listening')} · $recognizer',
        const Color(0xFF3DDC84),
      ),
      _Phase.thinking => (_status.isEmpty ? _t('思考中', 'Thinking') : _status, AppTheme.bright),
      _Phase.speaking => (_t('说话中', 'Speaking'), AppTheme.bright),
      _Phase.idle => (_inCall ? _t('通话中', 'In call') : _t('V仔', 'V仔'), Colors.white.withValues(alpha: 0.75)),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.09),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: Colors.white.withValues(alpha: 0.15)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 8),
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: (layout.width - 196).clamp(104.0, 240.0)),
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white, fontSize: 13.5, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }

  /// 吉祥物舞台：居中克制展示，状态动画驱动。
  Widget _buildStage(_AiLayout layout) {
    return LayoutBuilder(
      builder: (context, constraints) {
        // 吉祥物克制展示：按舞台剩余空间缩放但封顶不大，
        // 横屏/小窗/出卡片时自动变小，不顶溢出。
        final byWidth = constraints.maxWidth * (layout.wide ? 0.22 : 0.44);
        final byHeight = constraints.maxHeight * 0.96;
        final cap = layout.wide && layout.height >= 900 ? 220.0 : 200.0;
        var target = [byWidth, byHeight, cap].reduce((a, b) => a < b ? a : b);
        if (_cards.isNotEmpty) target *= 0.86;
        target = target.clamp(0.0, cap);
        return Center(
          child: GestureDetector(
            onTap: _tapStage,
            child: TweenAnimationBuilder<double>(
              tween: Tween(end: target),
              duration: const Duration(milliseconds: 420),
              curve: Curves.easeOutCubic,
              builder: (context, value, _) => AiMascot(state: _mascotState, size: value),
            ),
          ),
        );
      },
    );
  }

  /// 字幕：只显示当前一句，大字居中。
  Widget _buildSubtitle(_AiLayout layout) {
    final idle = _phase == _Phase.idle && !_inCall;
    final text = idle
        ? (_history.isEmpty
              ? _t('嗨，我是V仔！点麦克风，我们聊聊想看什么。', 'Hi, I am V仔! Tap the mic and tell me what to watch.')
              : _t('点麦克风继续聊', 'Tap the mic to keep talking'))
        : _subtitle;
    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: layout.contentMaxWidth),
        child: Padding(
          padding: EdgeInsets.fromLTRB(layout.wide ? 48 : 24, 4, layout.wide ? 48 : 24, 2),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: layout.veryCompactHeight && _cards.isNotEmpty ? 32 : layout.subtitleMinHeight),
            child: Center(
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 240),
                child: Text(
                  text,
                  key: ValueKey((_phase, _subtitleFromUser, _phase == _Phase.speaking ? _subtitle : '')),
                  textAlign: TextAlign.center,
                  maxLines: layout.veryCompactHeight ? 2 : 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: _subtitleFromUser && !idle ? Colors.white : Colors.white.withValues(alpha: 0.94),
                    fontSize: idle ? layout.subtitleFontSize - 3 : layout.subtitleFontSize,
                    fontWeight: FontWeight.w600,
                    height: 1.35,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 工具结果卡片：无外层包裹，标题/关闭悬浮一行；订阅源用横向
  /// 长条逐条展示源信息，其余结果直接扇形铺开。整组高度随时间轴
  /// 展开/收拢，页面布局不硬跳；标题淡入上浮。
  Widget _buildCardsOverlay(_AiLayout layout) {
    return AnimatedBuilder(
      animation: _cardsAnim,
      builder: (context, _) {
        final value = _cardsAnim.value.clamp(0.0, 1.0);
        final expand = Curves.easeOutCubic.transform(value);
        return ClipRect(
          child: Align(
            alignment: Alignment.topCenter,
            heightFactor: expand,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 2),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Opacity(
                    opacity: expand,
                    child: Transform.translate(
                      offset: Offset(0, (1 - expand) * -10),
                      child: Row(
                        children: [
                          const SizedBox(width: 28),
                          Expanded(
                            child: Text(
                              _cards.isNotEmpty && _cards.first.isSubscription
                                  ? _t(
                                      '找到 ${_cards.length} 条订阅源，点一条添加，或说「全部添加」',
                                      '${_cards.length} subscriptions — tap one to add, or say add all',
                                    )
                                  : _cards.isNotEmpty && _cards.first.isRecommendation
                                  ? _t(
                                      '近期热门 ${_cards.length} 部，点一部我去找播放源，或说「第几个」',
                                      '${_cards.length} trending picks — tap one and I will find a source',
                                    )
                                  : _t('找到 ${_cards.length} 个，点一个播放，或说「播第几个」', '${_cards.length} results — tap one, or say which'),
                              textAlign: TextAlign.center,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: Colors.white.withValues(alpha: 0.82), fontSize: 13, fontWeight: FontWeight.w600),
                            ),
                          ),
                          SizedBox(
                            width: 28,
                            height: 28,
                            child: IconButton(
                              tooltip: _t('关闭', 'Dismiss'),
                              padding: EdgeInsets.zero,
                              visualDensity: VisualDensity.compact,
                              onPressed: () => _dismissCards(clearPending: true),
                              icon: Icon(Icons.close_rounded, color: Colors.white.withValues(alpha: 0.6), size: 19),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  if (_cards.isNotEmpty && _cards.first.isSubscription) _buildSubscriptionBars(layout) else _buildFanCards(layout),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// 订阅源候选长条：只展示仓库作者头像、作者名/仓库名、
  /// 源名称、源链接。没有添加按钮和其他信息；整条可点，
  /// 点击添加后原地更新状态（添加中/已添加），不消失。
  Widget _buildSubscriptionBars(_AiLayout layout) {
    final cards = _cards.take(5).toList();
    final value = _cardsAnim.value.clamp(0.0, 1.0);
    final barHeight = layout.compactHeight ? 68.0 : 78.0;
    final gap = layout.compactHeight ? 8.0 : 10.0;
    final maxListHeight = layout.veryCompactHeight
        ? (layout.height * 0.4).clamp(130.0, 210.0)
        : layout.compactHeight
        ? 320.0
        : 420.0;
    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: 680, maxHeight: maxListHeight),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < cards.length; i++) ...[
                if (i > 0) SizedBox(height: gap),
                Builder(
                  builder: (context) {
                    final start = i * 0.09;
                    final t = Interval(start, start + 0.58, curve: Curves.easeOutBack).transform(value);
                    final tc = t.clamp(0.0, 1.0);
                    final hovered = !_cardsExiting && _hoverCardIndex == i;
                    return Opacity(
                      opacity: tc,
                      child: Transform.translate(
                        offset: Offset((1 - tc) * 36, (1 - tc) * 10),
                        child: Transform.scale(
                          scale: 0.97 + 0.03 * t,
                          child: MouseRegion(
                            onEnter: (_) {
                              if (!_cardsExiting && _hoverCardIndex != i) {
                                setState(() => _hoverCardIndex = i);
                              }
                            },
                            onExit: (_) {
                              if (_hoverCardIndex == i) setState(() => _hoverCardIndex = null);
                            },
                            child: _buildSubscriptionBar(cards[i], layout, height: barHeight, hovered: hovered),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _repoAvatar(AiResultItem item, double size) {
    final fallback = Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: AppTheme.accent, shape: BoxShape.circle),
      child: Text(
        item.repoOwner.isEmpty ? '?' : item.repoOwner.characters.first.toUpperCase(),
        style: TextStyle(color: Colors.white, fontSize: size * 0.42, fontWeight: FontWeight.w700),
      ),
    );
    if (item.repoOwner.isEmpty) return fallback;
    final direct = 'https://github.com/${item.repoOwner}.png?size=96';
    final candidate = GithubProxy.candidatesFor(direct).first;
    return ClipOval(
      child: Image.network(
        candidate.url,
        width: size,
        height: size,
        fit: BoxFit.cover,
        headers: candidate.viaProxy ? GithubProxy.clientHeaders : null,
        errorBuilder: (_, _, _) => candidate.viaProxy
            ? Image.network(direct, width: size, height: size, fit: BoxFit.cover, errorBuilder: (_, _, _) => fallback)
            : fallback,
      ),
    );
  }

  Widget _buildSubscriptionBar(AiResultItem item, _AiLayout layout, {required double height, bool hovered = false}) {
    final compact = layout.compactHeight;
    final adding = _addingSubscriptionIndexes.contains(item.index);
    final repoLabel = item.repoOwner.isEmpty
        ? item.repoName
        : item.repoName.isEmpty
        ? item.repoOwner
        : '${item.repoOwner}/${item.repoName}';
    return TweenAnimationBuilder<double>(
      tween: Tween(end: hovered && !item.added ? 1.0 : 0.0),
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      builder: (context, lift, child) => Transform.translate(offset: Offset(0, -2 * lift), child: child),
      child: Container(
        height: height,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(18),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [AppTheme.bright, AppTheme.accent, AppTheme.deep],
          ),
          boxShadow: [
            BoxShadow(color: Colors.black.withValues(alpha: 0.34), blurRadius: hovered ? 24 : 14, offset: const Offset(0, 8)),
            BoxShadow(
              color: AppTheme.accent.withValues(alpha: hovered ? 0.50 : 0.20),
              blurRadius: hovered ? 28 : 15,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        padding: const EdgeInsets.all(1.4),
        child: Material(
          color: Color.alphaBlend(AppTheme.deep.withValues(alpha: 0.55), const Color(0xFF14181D)),
          borderRadius: BorderRadius.circular(18),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: item.added || adding ? null : () => unawaited(_addSubscription(item)),
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: compact ? 12 : 16),
              child: Row(
                children: [
                  _repoAvatar(item, compact ? 42 : 48),
                  SizedBox(width: compact ? 10 : 14),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          repoLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: Colors.white, fontSize: compact ? 14.5 : 15.5, fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          item.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: Colors.white.withValues(alpha: 0.88), fontSize: 12.5, fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          item.tempSourceUrl ?? '',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: Colors.white.withValues(alpha: 0.55), fontSize: 11.5),
                        ),
                      ],
                    ),
                  ),
                  // 状态位：添加中转圈，已添加打勾；不是按钮。
                  if (adding)
                    const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.2, color: Colors.white))
                  else if (item.added)
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.check_circle_rounded, color: AppTheme.bright, size: 20),
                        const SizedBox(width: 4),
                        Text(
                          _t('已添加', 'Added'),
                          style: TextStyle(color: AppTheme.bright, fontSize: 12.5, fontWeight: FontWeight.w700),
                        ),
                      ],
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 扇形铺开：最多 5 张。入场时卡片从中心底部一叠逐张弹开——
  /// 横向展开 + 上冲 + 旋转归位 + 回弹缩放，背后一圈主题光晕扩散；
  /// 退场沿同一时间轴收拢，选中卡额外上冲放大、其余向两侧散开下沉。
  /// hover 只让被选中的那张跳出放大，其余卡片保持不动：
  /// 每张卡带稳定 key，z 序变化时元素不串位、动画不重播；
  /// hover 位移/缩放用独立 Animated 层，只对选中卡变化。
  Widget _buildFanCards(_AiLayout layout) {
    final cards = _cards.take(5).toList();
    const cardWidth = 112.0;
    // 步距接近卡宽，只轻微重叠，标题区不被邻卡压住；窄屏整体等比缩小。
    const step = 100.0;
    final n = cards.length;
    final fanWidth = cardWidth + (n - 1) * step;
    final center = (n - 1) / 2;
    final order = [for (var i = 0; i < n; i++) i]
      ..sort((a, b) {
        // 退场时选中卡压在最上层，入场/hover 时 hover 卡最上层。
        final top = _cardsExiting ? cards.indexWhere((c) => c.index == _selectedCardIndex) : _hoverCardIndex;
        if (a == top) return 1;
        if (b == top) return -1;
        return a.compareTo(b);
      });
    final value = _cardsAnim.value.clamp(0.0, 1.0);
    final exitProgress = _cardsExiting ? 1 - value : 0.0;
    // 按可用宽度与高度预算等比缩放整组扇形：竖屏收窄不溢出且不留
    // 固定高度空档，横屏/小窗按高度预算收，桌面大窗可适度放大。
    final scaleByWidth = (layout.width - 24) / fanWidth;
    final fanBudget = layout.fanMaxHeight * (_typing && layout.veryCompactHeight ? 0.78 : 1.0);
    final scale = [scaleByWidth, fanBudget / 254, layout.wide ? 1.15 : 1.0].reduce((a, b) => a < b ? a : b);
    return SizedBox(
      height: 254 * scale,
      child: Center(
        child: SizedBox(
          width: fanWidth * scale,
          height: 254 * scale,
          child: FittedBox(
            fit: BoxFit.contain,
            child: SizedBox(
              width: fanWidth,
              height: 254,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  // 入场光晕圈：随展开扩散变淡，给扇形一个「绽放」感。
                  if (value > 0 && value < 1)
                    Positioned(
                      left: fanWidth / 2 - 90 - 70 * value,
                      top: 127 - 90 - 70 * value,
                      child: IgnorePointer(
                        child: Container(
                          width: 180 + 140 * value,
                          height: 180 + 140 * value,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            border: Border.all(color: AppTheme.bright.withValues(alpha: 0.35 * (1 - value)), width: 2),
                            boxShadow: [
                              BoxShadow(color: AppTheme.accent.withValues(alpha: 0.18 * (1 - value)), blurRadius: 42, spreadRadius: 6),
                            ],
                          ),
                        ),
                      ),
                    ),
                  for (final i in order)
                    Positioned(
                      key: ValueKey('fan-pos-${cards[i].index}-${cards[i].title}'),
                      left: i * step,
                      top: 18 + (i - center).abs() * 9,
                      child: MouseRegion(
                        onEnter: (_) {
                          if (!_cardsExiting && _hoverCardIndex != i) {
                            setState(() => _hoverCardIndex = i);
                          }
                        },
                        onExit: (_) {
                          if (_hoverCardIndex == i) setState(() => _hoverCardIndex = null);
                        },
                        child: Builder(
                          builder: (context) {
                            // 逐张错峰：每张在自己的区间内带回弹展开。
                            final start = i * 0.09;
                            final t = Interval(start, start + 0.58, curve: Curves.easeOutBack).transform(value);
                            final tc = t.clamp(0.0, 1.0);
                            final selected = _cardsExiting && cards[i].index == _selectedCardIndex;
                            // 入场：从中心底部一叠展开到扇形位置。
                            var dx = (center - i) * step * (1 - tc);
                            var dy = (1 - tc) * 118;
                            var scale = 0.48 + 0.52 * t;
                            final angle = (i - center) * 0.085 * tc + (i - center) * 0.17 * (1 - tc);
                            if (_cardsExiting) {
                              if (selected) {
                                // 选中卡：上冲放大，像被「抽走」去播放；
                                // 抵消收拢的下沉量，避免先冲后坠。
                                dy = dy * (1 - exitProgress) - 36 * exitProgress;
                                scale *= 1 + 0.20 * exitProgress;
                              } else {
                                // 其余卡：向两侧散开下沉。
                                dx += (i - center) * 26 * exitProgress;
                                dy += 34 * exitProgress;
                              }
                            }
                            // 入场中段光晕最强，落定后收回常态。
                            final glow = (1 - (tc * 2 - 1).abs()).clamp(0.0, 1.0);
                            return Transform.translate(
                              offset: Offset(dx, dy),
                              child: Transform.rotate(
                                angle: angle,
                                alignment: Alignment.bottomCenter,
                                child: Transform.scale(
                                  scale: scale,
                                  child: _HoverLift(
                                    hovered: !_cardsExiting && _hoverCardIndex == i,
                                    child: _buildResultCard(
                                      cards[i],
                                      hovered: !_cardsExiting && _hoverCardIndex == i,
                                      glow: selected ? 1 : glow,
                                    ),
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildResultCard(AiResultItem item, {bool hovered = false, double glow = 0}) {
    return Container(
      width: 112,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        // 卡片不加透明度，全实色：渐变描边与卡身都是不透明色，
        // 不透出背景，扇形重叠时层次靠阴影分。
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [AppTheme.bright, AppTheme.accent, AppTheme.deep],
        ),
        boxShadow: [
          BoxShadow(color: Colors.black.withValues(alpha: 0.34), blurRadius: hovered ? 26 : 14, offset: const Offset(0, 8)),
          BoxShadow(
            color: AppTheme.accent.withValues(alpha: hovered ? 0.55 : 0.22 + 0.38 * glow),
            blurRadius: hovered ? 30 : 16 + 26 * glow,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      padding: const EdgeInsets.all(1.4),
      child: Material(
        // 实色卡身：主题色压暗的不透明底，白字可读。
        color: Color.alphaBlend(AppTheme.deep.withValues(alpha: 0.55), const Color(0xFF14181D)),
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => unawaited(_play(item)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Stack(
                children: [
                  SizedBox(
                    width: double.infinity,
                    height: 102,
                    child: item.isLive || item.isSubscription || (item.isRecommendation && item.cover.isEmpty)
                        ? Container(
                            color: Color.alphaBlend(AppTheme.deep.withValues(alpha: 0.38), const Color(0xFF14181D)),
                            alignment: Alignment.center,
                            child: Icon(
                              item.isLive
                                  ? Icons.live_tv_rounded
                                  : item.isSubscription
                                  ? Icons.rss_feed_rounded
                                  : Icons.whatshot_rounded,
                              color: AppTheme.bright,
                              size: 44,
                            ),
                          )
                        : item.cover.isEmpty
                        ? Image.asset('assets/images/placeholder_poster.webp', fit: BoxFit.cover)
                        : Image.network(
                            item.cover,
                            fit: BoxFit.cover,
                            cacheWidth: 280,
                            // 图床防盗链：豆瓣无 Referer 返回 418，
                            // 按图床带站内来源才出图。
                            headers: AiWebSearch.imageHeaders(item.cover),
                            errorBuilder: (_, _, _) => Image.asset('assets/images/placeholder_poster.webp', fit: BoxFit.cover),
                            loadingBuilder: (_, child, progress) =>
                                progress == null ? child : Image.asset('assets/images/placeholder_poster.webp', fit: BoxFit.cover),
                          ),
                  ),
                  Positioned(
                    left: 6,
                    top: 6,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                      decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.55), borderRadius: BorderRadius.circular(999)),
                      child: Text(
                        '${item.index}',
                        style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
                  Positioned(
                    right: 6,
                    bottom: 6,
                    child: Container(
                      padding: const EdgeInsets.all(5),
                      decoration: BoxDecoration(color: AppTheme.accent, shape: BoxShape.circle),
                      child: Icon(
                        item.isSubscription
                            ? Icons.add_rounded
                            : item.isRecommendation
                            ? Icons.search_rounded
                            : Icons.play_arrow_rounded,
                        color: Colors.white,
                        size: 16,
                      ),
                    ),
                  ),
                ],
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 7, 8, 2),
                child: Text(
                  item.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white, fontSize: 13.5, fontWeight: FontWeight.w600),
                ),
              ),
              // 归属渠道源名称独立一行展示，不与副标题挤在一起被截断。
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 1, 8, 0),
                child: Row(
                  children: [
                    Icon(Icons.dns_rounded, size: 11, color: AppTheme.bright.withValues(alpha: 0.9)),
                    const SizedBox(width: 3),
                    Expanded(
                      child: Text(
                        item.isLive && item.sourceHost.isNotEmpty ? item.sourceHost : item.sourceName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: Colors.white.withValues(alpha: 0.88), fontSize: 11.5, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 1, 8, 8),
                child: Text(
                  item.isLive ? (item.latencyMs != null ? '延迟 ${item.latencyMs}ms' : item.subtitle) : item.subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: Colors.white.withValues(alpha: 0.58), fontSize: 11.5),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildVoiceHint(_AiLayout layout) {
    final hint = _voiceHint!;
    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: layout.contentMaxWidth,
          maxHeight: layout.veryCompactHeight ? (layout.height * 0.22).clamp(64.0, 84.0) : double.infinity,
        ),
        child: Padding(
          padding: EdgeInsets.fromLTRB(16, 2, 16, layout.compactHeight ? 4 : 8),
          child: SingleChildScrollView(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(18),
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
                child: Container(
                  padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: Colors.white.withValues(alpha: 0.18)),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.mic_off_rounded, color: AppTheme.bright, size: 22),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              hint.title,
                              style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w700),
                            ),
                            const SizedBox(height: 4),
                            Text(hint.body, style: TextStyle(color: Colors.white.withValues(alpha: 0.74), fontSize: 13.5, height: 1.45)),
                            const SizedBox(height: 8),
                            TextButton.icon(
                              onPressed: () => setState(() {
                                _voiceHint = null;
                                _typing = true;
                              }),
                              style: TextButton.styleFrom(
                                foregroundColor: AppTheme.bright,
                                padding: EdgeInsets.zero,
                                minimumSize: Size.zero,
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                              icon: const Icon(Icons.keyboard_rounded, size: 18),
                              label: Text(_t('先打字告诉我', 'Type instead')),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: _t('关闭', 'Dismiss'),
                        visualDensity: VisualDensity.compact,
                        onPressed: () => setState(() => _voiceHint = null),
                        icon: Icon(Icons.close_rounded, color: Colors.white.withValues(alpha: 0.6), size: 19),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTypingBar(_AiLayout layout) {
    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: layout.contentMaxWidth),
        child: Padding(
          padding: EdgeInsets.fromLTRB(16, 2, 16, layout.compactHeight ? 4 : 8),
          child: Container(
            padding: const EdgeInsets.fromLTRB(18, 4, 6, 4),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(28),
              border: Border.all(color: Colors.white.withValues(alpha: 0.16)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _input,
                    autofocus: true,
                    textInputAction: TextInputAction.send,
                    onSubmitted: (v) {
                      setState(() => _typing = false);
                      unawaited(_submit(v));
                    },
                    style: const TextStyle(color: Colors.white, fontSize: 15.5),
                    decoration: InputDecoration(
                      isDense: true,
                      border: InputBorder.none,
                      hintText: _t('想看什么？打字告诉我', 'What do you want to watch?'),
                      hintStyle: TextStyle(color: Colors.white.withValues(alpha: 0.45), fontSize: 15),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Material(
                  color: AppTheme.accent,
                  shape: const CircleBorder(),
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: () {
                      final v = _input.text;
                      setState(() => _typing = false);
                      unawaited(_submit(v));
                    },
                    child: const SizedBox(width: 42, height: 42, child: Icon(Icons.arrow_upward_rounded, color: Colors.white, size: 22)),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 通话控制坞：键盘 / 大麦克风（开始·说完·打断）/ 重说或挂断。
  Widget _buildControls(_AiLayout layout) {
    final busy = _phase == _Phase.thinking || _phase == _Phase.speaking;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        16,
        2,
        16,
        layout.veryCompactHeight
            ? 8
            : layout.compactHeight
            ? 10
            : 16,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _sideButton(
                layout,
                tooltip: _typing ? _t('收起键盘', 'Hide keyboard') : _t('打字输入', 'Type instead'),
                icon: _typing ? Icons.keyboard_hide_rounded : Icons.keyboard_rounded,
                active: _typing,
                onTap: () => setState(() => _typing = !_typing),
              ),
              SizedBox(width: layout.compactHeight ? 20 : 30),
              _buildMicButton(layout),
              SizedBox(width: layout.compactHeight ? 20 : 30),
              if (busy)
                _sideButton(layout, tooltip: _t('打断它', 'Interrupt'), icon: Icons.stop_rounded, danger: true, onTap: _interrupt)
              else if (_phase == _Phase.listening)
                _sideButton(
                  layout,
                  tooltip: _t('识别错了，重新说', 'Heard wrong — say again'),
                  icon: Icons.replay_rounded,
                  onTap: () => unawaited(_redoListen()),
                )
              else if (_inCall)
                _sideButton(layout, tooltip: _t('挂断', 'End call'), icon: Icons.call_end_rounded, danger: true, onTap: _endCall)
              else
                SizedBox(width: layout.sideButtonSize, height: layout.sideButtonSize),
              if (layout.veryCompactHeight && _inCall && _phase != _Phase.idle) ...[
                SizedBox(width: layout.compactHeight ? 20 : 30),
                _sideButton(layout, tooltip: _t('挂断', 'End call'), icon: Icons.call_end_rounded, danger: true, onTap: _endCall),
              ],
            ],
          ),
          if (_phase == _Phase.listening) ...[
            SizedBox(height: layout.compactHeight ? 7 : 12),
            // 麦克风电平条：说话时应明显跳动，不动就是没收到音。
            SizedBox(
              width: 150,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: LinearProgressIndicator(
                  value: (_soundLevel / 10).clamp(0.02, 1.0),
                  minHeight: 5,
                  backgroundColor: Colors.white.withValues(alpha: 0.14),
                  valueColor: AlwaysStoppedAnimation(_soundLevel >= 2.5 ? const Color(0xFF3DDC84) : Colors.white.withValues(alpha: 0.45)),
                ),
              ),
            ),
          ],
          if (!layout.veryCompactHeight) ...[
            const SizedBox(height: 10),
            Text(
              switch (_phase) {
                _Phase.listening =>
                  _partial.trim().isEmpty &&
                          _listenStartedAt != null &&
                          DateTime.now().difference(_listenStartedAt!).inSeconds >= 4 &&
                          _maxSoundLevel < 2.5
                      ? _t('声音有点小，靠近麦克风再说', 'Too quiet — move closer to the mic')
                      : _t('说完自动发送 · 识别错了点重说', 'Auto-sends when you finish · tap replay if misheard'),
                _Phase.thinking =>
                  _bargeAvailable ? _t('直接开口或点我，就能打断', 'Just start talking, or tap me, to interrupt') : _t('点我可以打断', 'Tap me to interrupt'),
                _Phase.speaking =>
                  _bargeAvailable ? _t('直接开口或点我，就能打断', 'Just start talking, or tap me, to interrupt') : _t('点我可以打断', 'Tap me to interrupt'),
                _Phase.idle => _t('点麦克风开始语音通话', 'Tap the mic to start a voice call'),
              },
              style: TextStyle(color: Colors.white.withValues(alpha: 0.58), fontSize: 13),
              textAlign: TextAlign.center,
            ),
          ],
          if (_inCall && !layout.veryCompactHeight)
            TextButton.icon(
              onPressed: _endCall,
              style: TextButton.styleFrom(
                foregroundColor: Colors.white.withValues(alpha: 0.65),
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.symmetric(horizontal: 12, vertical: layout.compactHeight ? 2 : 8),
              ),
              icon: const Icon(Icons.call_end_rounded, size: 17),
              label: Text(_t('挂断', 'End call')),
            ),
        ],
      ),
    );
  }

  Widget _sideButton(
    _AiLayout layout, {
    required String tooltip,
    required IconData icon,
    required VoidCallback onTap,
    bool active = false,
    bool danger = false,
  }) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: danger
            ? const Color(0xFFE83A2E).withValues(alpha: 0.9)
            : active
            ? AppTheme.accent.withValues(alpha: 0.35)
            : Colors.white.withValues(alpha: 0.10),
        shape: CircleBorder(side: BorderSide(color: Colors.white.withValues(alpha: 0.16))),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: SizedBox(
            width: layout.sideButtonSize,
            height: layout.sideButtonSize,
            child: Icon(icon, color: Colors.white, size: layout.compactHeight ? 22 : 25),
          ),
        ),
      ),
    );
  }

  Widget _buildMicButton(_AiLayout layout) {
    final listening = _phase == _Phase.listening;
    final busy = _phase == _Phase.thinking || _phase == _Phase.speaking;
    return Semantics(
      button: true,
      label: listening
          ? _t('说完了，发送', 'Done talking, send')
          : busy
          ? _t('打断并说话', 'Interrupt and talk')
          : _t('开始语音通话', 'Start voice call'),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: () {
            if (listening) {
              // 说完了：结束聆听立即发送（不等静默判定）。
              final text = _partial.trim();
              if (text.isNotEmpty) {
                _listenActive = false;
                unawaited(_submit(text));
              } else {
                unawaited(_voice.stopListen());
                _stopFallback?.cancel();
                _stopFallback = Timer(const Duration(milliseconds: 1800), () {
                  if (mounted && _phase == _Phase.listening && _partial.trim().isNotEmpty) {
                    unawaited(_submit(_partial.trim()));
                  }
                });
              }
            } else if (busy) {
              _interrupt();
            } else {
              _startCall();
            }
          },
          child: AnimatedBuilder(
            animation: _pulse,
            builder: (context, child) {
              final t = _pulse.value;
              return SizedBox(
                width: layout.micOuterSize,
                height: layout.micOuterSize,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    if (listening)
                      for (final phase in [t, (t + 0.5) % 1.0])
                        Container(
                          width: layout.micSize + phase * (layout.micOuterSize - layout.micSize),
                          height: layout.micSize + phase * (layout.micOuterSize - layout.micSize),
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            border: Border.all(color: AppTheme.accent.withValues(alpha: (1 - phase) * 0.55), width: 2),
                          ),
                        ),
                    child!,
                  ],
                ),
              );
            },
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 220),
              width: layout.micSize,
              height: layout.micSize,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [AppTheme.bright, AppTheme.accent, AppTheme.deep],
                ),
                boxShadow: [
                  BoxShadow(
                    color: AppTheme.accent.withValues(alpha: listening ? 0.55 : 0.32),
                    blurRadius: listening ? 30 : 18,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              child: Icon(
                listening
                    ? Icons.check_rounded
                    : busy
                    ? Icons.mic_rounded
                    : Icons.call_rounded,
                color: Colors.white,
                size: layout.compactHeight ? 30 : 36,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSetupGuide(_AiLayout layout) {
    final mascotSize = [layout.width * 0.42, layout.height * 0.24, 160.0].reduce((a, b) => a < b ? a : b).clamp(96.0, 160.0);
    return ListView(
      padding: const EdgeInsets.fromLTRB(28, 10, 28, 24),
      children: [
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Align(
                  alignment: Alignment.centerLeft,
                  child: IconButton(
                    tooltip: _t('返回', 'Back'),
                    onPressed: () => Navigator.of(context).maybePop(),
                    icon: const Icon(Icons.arrow_back_rounded, color: Colors.white),
                  ),
                ),
                Center(
                  child: AiMascot(state: AiMascotState.idle, size: mascotSize),
                ),
                const SizedBox(height: 14),
                Center(
                  child: Text(
                    _t('先给我配一把钥匙', 'One key to wake me up'),
                    style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w700),
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  _t(
                    '填入 AI 服务商的 API Key（也可以顺手填 Tavily Key 让推荐更准），我就能帮你找片、播片啦。',
                    'Add your AI provider API key (a Tavily key helps recommendations too), and I can find and play shows for you.',
                  ),
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.white.withValues(alpha: 0.7), fontSize: 14.5, height: 1.55),
                ),
                const SizedBox(height: 26),
                Center(
                  child: FilledButton.icon(
                    onPressed: () => unawaited(_openSettings()),
                    style: FilledButton.styleFrom(
                      backgroundColor: AppTheme.accent,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 14),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
                    ),
                    icon: const Icon(Icons.key_rounded),
                    label: Text(_t('去配置', 'Set Up'), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
