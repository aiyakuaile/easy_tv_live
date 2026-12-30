import 'dart:async';
import 'dart:io';
import 'dart:ui' show ImageFilter;

import 'package:material_ui/material_ui.dart';

import '../util/app_theme.dart';
import '../util/github_proxy.dart';
import '../widget/ambient_background.dart';
import '../widget/app_toast.dart';
import 'ai_client.dart';
import 'ai_config.dart';
import 'ai_mascot.dart';
import 'ai_overlay_controller.dart';
import 'ai_playback_bus.dart';
import 'ai_setting_page.dart';
import 'ai_tools.dart';
import 'ai_voice.dart';
import 'ai_web_search.dart';

/// AI 主页：GPT 语音通话形态（非列表对话）。
///
/// 全屏以 IP 吉祥物为中心，底部字幕区最多显示两行：聆听转写 /
/// AI 执行输出（工具进度逐行滚动）/ 回复当前句，导航栏不放
/// 执行输出。工具结果卡片以浮层横排出现。点大麦克风开始通话后持续轮转：
/// 聆听 → 思考 → 说话 → 自动再聆听。
///
/// 打断只有一条链路：点红色打断按钮，立即停并转聆听。
/// 思考/说话期间不开麦监听（无说话打断），点屏幕/吉祥物
/// 也不打断；播报结束自动新开一轮主聆听。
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

  /// 卡片组最大高度；实际高度再按宽度缩放比收，不留空档。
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

  /// 字幕区预留两行高度（字号 × 行高 1.35 × 2），一行/两行
  /// 切换时布局不跳、吉祥物不被顶动。
  double get subtitleMinHeight => veryCompactHeight
      ? 46
      : compactHeight
      ? 52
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

/// 自适应文本：最多显示 [maxLines] 行。先按基准字号换行用满
/// 行数，仍装不下再按内容长度自动缩小字号适配容器（短句保持
/// 基准字号），字号变化平滑过渡；极长触到下限才省略兜底。
/// 字幕用两行，执行输出/思考行仍单行。
class _AutoFitText extends StatelessWidget {
  const _AutoFitText(this.text, {super.key, required this.style, this.maxLines = 1});

  final String text;
  final TextStyle style;
  final int maxLines;

  /// 字号下限：再小不可读，超出部分省略。
  static const double _minFontSize = 10;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final baseSize = style.fontSize ?? 14;
        var targetSize = baseSize;
        if (constraints.hasBoundedWidth && constraints.maxWidth > 0 && text.isNotEmpty) {
          final direction = Directionality.of(context);
          final scaler = MediaQuery.textScalerOf(context);
          bool fits(double fontSize) {
            final painter = TextPainter(
              text: TextSpan(
                text: text,
                style: style.copyWith(fontSize: fontSize),
              ),
              maxLines: maxLines,
              textDirection: direction,
              textScaler: scaler,
            )..layout(maxWidth: constraints.maxWidth);
            // 不可断的长词一行就超宽时不算装下，继续缩字号。
            final ok = !painter.didExceedMaxLines && painter.width <= constraints.maxWidth + 0.5;
            painter.dispose();
            return ok;
          }

          if (!fits(baseSize)) {
            if (!fits(_minFontSize)) {
              targetSize = _minFontSize;
            } else {
              // 二分找刚好装进 maxLines 行的最大字号：换行点随
              // 字号变化不连续，比例估算不准，实测判定最稳。
              var lo = _minFontSize;
              var hi = baseSize;
              for (var i = 0; i < 10; i++) {
                final mid = (lo + hi) / 2;
                if (fits(mid)) {
                  lo = mid;
                } else {
                  hi = mid;
                }
              }
              targetSize = lo;
            }
          }
        }
        return SizedBox(
          width: constraints.hasBoundedWidth ? constraints.maxWidth : null,
          child: TweenAnimationBuilder<double>(
            tween: Tween(end: targetSize),
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
            builder: (context, fontSize, _) => Text(
              text,
              textAlign: TextAlign.center,
              maxLines: maxLines,
              softWrap: maxLines > 1,
              overflow: TextOverflow.ellipsis,
              style: style.copyWith(fontSize: fontSize),
            ),
          ),
        );
      },
    );
  }
}

/// 对话页本体：由全局 overlay 层全屏展示（不进路由栈），
/// 缩成小悬浮按钮时保活。展开/缩回由 [AiAssistantOverlay] 驱动，
/// 唤醒词招呼进来自动开始聆听。
class AiHomePage extends StatefulWidget {
  const AiHomePage({super.key});

  /// 舞台吉祥物的定位键：悬浮层 Hero 转场实测它的落点矩形，
  /// 飞行 bot 连续插值到这里再交接显形。
  static final GlobalKey mascotKey = GlobalKey(debugLabel: 'aiStageMascot');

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

  /// 卡片组入场/退场共用一条时间轴：forward=卡组展开，
  /// reverse=收拢消失。只在新卡组替换旧组、或手动关闭时 reverse；
  /// 提交新一句话、点卡播放都不退场，卡组常驻直到新组上屏。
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

  /// AI 执行输出（工具进度）：在字幕位置单行滚动展示，不进
  /// 导航栏。新行排队逐行滚入，每行至少停留一会儿，始终只
  /// 显示一行，字幕空间大小不变。
  String _execLine = '';
  int _execLineSeq = 0;
  final List<String> _execQueue = [];
  Timer? _execTimer;
  DateTime? _execShownAt;

  /// 模型思考过程：主流交互小字单行滚动，位于字幕上方，
  /// 与执行输出（工具进度）和实际文本（转写/播报字幕）区分。
  /// 只显示思考的最新一句，逐句滚入，不进历史不播报。
  final StringBuffer _reasoningBuffer = StringBuffer();
  String _reasoningLine = '';
  int _reasoningOrdinal = -1;
  Timer? _reasoningTimer;
  DateTime? _reasoningShownAt;

  List<AiResultItem> _cards = const [];
  int? _hoverCardIndex;

  /// 卡组横滑控制器：影视/推荐/直播大卡与订阅卡共用。
  /// 新卡组上屏时重置到开头，同一组原地刷新不跳动。
  final _cardsScrollController = ScrollController();

  /// 卡片组退场中（被新组替换/手动关闭后）：动画播完才真正清空，
  /// 期间新到的结果先排队，退场结束再入场，避免新旧卡片硬切。
  bool _cardsExiting = false;
  int? _selectedCardIndex;
  List<AiResultItem>? _pendingCards;
  int _cardsAnimSeq = 0;

  /// 点卡动作进行中防重复点（卡组常驻，执行期间仍可点）。
  bool _cardActionInProgress = false;

  /// 点卡动作代次：打断/结束对话自增作废进行中的点卡动作，
  /// 其收尾（续听/结束会话/提示）全部不再执行，不把已打断
  /// 或已结束的会话自动开麦复活。
  int _cardActionSeq = 0;

  /// 任务在悬浮期间完成、结果还没被用户展开看过：展开时先
  /// 展示结果/卡组/字幕，不自动开麦把结果盖掉；用户点麦克风、
  /// 打字或点卡开始下一步时清掉。
  bool _completedWhileMinimized = false;

  /// AI 返回 auto_listen=false 且 keep_open=true 后结束会话、
  /// 保留全屏供用户自己看：此状态下点卡收尾、展开自动开听
  /// 都不得自动开麦复活会话；用户点麦克风或提交新一句话
  /// 才清掉重新开始。
  bool _sessionEndedKeepOpen = false;

  /// AI 任务执行中（思考/工具/播报/点卡动作）：界面收起/展开
  /// 都不中断它，只有红色打断按钮/结束对话才取消。
  bool get _taskRunning =>
      _phase == _Phase.thinking || _phase == _Phase.speaking || _cardActionInProgress || _addingSubscriptionIndexes.isNotEmpty;

  void _syncTaskRunning() {
    final running = _taskRunning;
    if (AiAssistantOverlay.instance.taskRunning.value != running) {
      AiAssistantOverlay.instance.taskRunning.value = running;
    }
  }

  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    _syncTaskRunning();
  }

  /// 订阅卡片添加中（按卡片编号）：点击后原地更新状态，
  /// 不退场、不消失，与影视卡片选中逻辑完全分开。
  final Set<int> _addingSubscriptionIndexes = {};

  /// 轮次代次：打断/新一轮自增，旧轮次的回调（流式增量、播报完成、
  /// 工具结果）全部作废，避免打断后旧回复又冒出来。
  int _turnSeq = 0;

  /// 监听会话代次：只有主聆听一种会话，思考/说话期不开麦。
  int _listenSeq = 0;
  bool _listenActive = false;
  bool _listenStarting = false;

  /// 本轮聆听是 AI 执行结束自动触发的：30 秒没回答就停止
  /// 对话回悬浮；手动点麦克风/唤醒触发的不受此限。
  bool _autoListenRound = false;

  /// 悬浮展开后的延时自动开听：等 Hero 转场落稳再开麦，
  /// 展开途中说话不丢句首；延时内关闭/打字/已手动开听
  /// 都取消这次自动触发。
  Timer? _autoStartTimer;
  int _autoStartSeq = 0;

  /// 没说话倒计时：聆听开始后 30 秒内没有任何对话（没开口、
  /// 没转写），页面显示剩余秒数，到期停止对话回悬浮。
  /// 开口/出字/提交/关闭等任一对话发生即销毁定时器，
  /// 不留后台计时占状态。
  static const _noSpeechTimeout = Duration(seconds: 30);
  Timer? _noSpeechTimer;
  int _noSpeechRemaining = 30;
  bool get _noSpeechCounting => _noSpeechTimer != null;
  String _partial = '';
  Timer? _stopFallback;
  Timer? _quietHintTimer;

  ({String title, String body})? _voiceHint;

  /// 麦克风电平（聆听中显示，排查「声音太小/没收到音」）。
  double _soundLevel = 0;
  double _maxSoundLevel = 0;
  DateTime? _listenStartedAt;

  /// 本轮电平是否真波动过（近 1.2 秒峰谷差 ≥1 格≈6dB）：
  /// 「声音有点小」只在真有人出声尝试（电平在动）但峰值
  /// 太低时提示；没人说话电平是平的，不误报、只走倒计时。
  bool _heardFluctuation = false;
  final List<({DateTime at, double level})> _levelWindow = [];
  DateTime? _lastLevelUiAt;

  /// 误触发清段重倒计时的连续次数：一直没有有效对话就
  /// 不无限续命，到上限直接停聆听收起界面回悬浮。
  int _noiseResetCount = 0;

  bool get _zh => Localizations.localeOf(context).languageCode == 'zh';
  String _t(String zh, String en) => _zh ? zh : en;
  bool get _ready => _config?.isReady ?? false;

  /// 语音识别是否已配置：没配置不挡 V仔，展开/续聊/打断
  /// 一律走打字输入，不开麦、不报配置缺失。
  bool get _speechReady => _config?.speechReady ?? false;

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
    AiAssistantOverlay.instance.addListener(_onOverlayChanged);
    unawaited(_loadConfig());
  }

  /// overlay 展开/缩回只切换界面形态，不动任务生命周期：
  /// 展开刷新配置（任务执行中不重建客户端，见 _loadConfig），
  /// 悬浮点击/唤醒进来的延时自动开听（任务执行中/结果未看
  /// 时不开麦）；收起只停聆听（悬浮时不开麦，麦克风让给
  /// 唤醒常听），思考、工具与播报继续在后台执行，状态行、
  /// 字幕与卡组保活，再展开直接接上，不重启、不重复执行。
  void _onOverlayChanged() {
    if (!mounted) return;
    if (AiAssistantOverlay.instance.isOpen) {
      if (!_pulse.isAnimating) _pulse.repeat();
      unawaited(_loadConfig());
      if (_completedWhileMinimized) {
        // 这次展开就是看结果：字幕区优先显示保留的结果，
        // 看过即清标记——下次展开恢复自动开麦，不再每次
        // 展开都不开麦。清标记延后到本帧渲染之后，本帧
        // 仍按未看状态展示结果且不开麦。
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && AiAssistantOverlay.instance.isOpen) _completedWhileMinimized = false;
        });
      }
    } else {
      _pulse.stop();
      _cancelAutoStart();
      // 缩下去收键盘，别让输入法留在目标页面上。
      FocusManager.instance.primaryFocus?.unfocus();
      _autoListenRound = false;
      unawaited(_cancelListenSession());
      if (_phase == _Phase.listening) {
        // 聆听不是执行中的任务：收起即停麦回待机，字幕保留。
        _inCall = false;
        setState(() => _phase = _Phase.idle);
      }
      // 思考/说话/点卡动作中收起：什么都不取消，任务继续跑；
      // 完成时 _afterTurn/_play 收尾会保留结果等展开查看。
    }
  }

  void _cancelAutoStart() {
    _autoStartSeq++;
    _autoStartTimer?.cancel();
    _autoStartTimer = null;
  }

  /// 启动没说话倒计时（页面 30 秒、语音层 pauseFor 32 秒兜底，页面
  /// 计时到期主动收尾，语音层静默判定作兜底）。[seq] 绑
  /// 本轮聆听会话，旧轮次的计时不误杀新一轮。
  void _startNoSpeechCountdown(int seq) {
    _cancelNoSpeechCountdown();
    _noSpeechRemaining = _noSpeechTimeout.inSeconds;
    final deadline = DateTime.now().add(_noSpeechTimeout);
    _noSpeechTimer = Timer.periodic(const Duration(milliseconds: 100), (timer) {
      if (!mounted || seq != _listenSeq || _phase != _Phase.listening) {
        _cancelNoSpeechCountdown();
        return;
      }
      final leftMs = deadline.difference(DateTime.now()).inMilliseconds;
      if (leftMs <= 0) {
        _expireNoSpeechCountdown(seq);
        return;
      }
      final remaining = (leftMs / 1000).ceil();
      if (remaining != _noSpeechRemaining) {
        setState(() => _noSpeechRemaining = remaining);
      }
    });
  }

  /// 销毁没说话倒计时定时器：对话已发生或聆听已结束时调用。
  void _cancelNoSpeechCountdown() {
    _noSpeechTimer?.cancel();
    _noSpeechTimer = null;
  }

  /// 倒计时结束仍没有任何对话：先销毁定时器，停聆听后
  /// 只收起界面回到悬浮状态。
  void _expireNoSpeechCountdown(int seq) {
    _cancelNoSpeechCountdown();
    if (!mounted || seq != _listenSeq || _phase != _Phase.listening) return;
    if (_partial.trim().isNotEmpty || _typing) return;
    _autoListenRound = false;
    _inCall = false;
    unawaited(_cancelListenSession());
    setState(() {
      _phase = _Phase.idle;
      _subtitleFromUser = false;
      _subtitle = '';
      _clearExecLines();
    });
    AiAssistantOverlay.instance.minimize();
  }

  /// 延时自动开听：Hero 转场 860ms 落稳后再开麦。延时内
  /// 关闭、切打字、手动开听、或一轮还在思考/说话，
  /// 都不再叠加开听。
  void _scheduleAutoStart() {
    _cancelAutoStart();
    final seq = _autoStartSeq;
    _autoStartTimer = Timer(const Duration(milliseconds: 950), () {
      _autoStartTimer = null;
      if (!mounted || seq != _autoStartSeq) return;
      if (!AiAssistantOverlay.instance.isOpen || !_ready || _cardActionInProgress || _addingSubscriptionIndexes.isNotEmpty) return;
      if (_phase != _Phase.idle) return;
      // 没配语音识别：展开直接进打字输入，不自动开听。
      if (!_speechReady) {
        _enterTypingMode();
        return;
      }
      if (_typing || _sessionEndedKeepOpen) return;
      _startCall();
    });
  }

  /// 进打字输入：语音识别没配置时的默认输入方式。停掉
  /// 聆听倒计时、复位待机，输入条展开等用户打字。
  void _enterTypingMode() {
    _cancelNoSpeechCountdown();
    _autoListenRound = false;
    if (!mounted) return;
    setState(() {
      _typing = true;
      _voiceHint = null;
      if (_phase == _Phase.listening) _phase = _Phase.idle;
    });
  }

  @override
  void dispose() {
    AiAssistantOverlay.instance.removeListener(_onOverlayChanged);
    AiAssistantOverlay.instance.taskRunning.value = false;
    _turnSeq++;
    _listenSeq++;
    _stopFallback?.cancel();
    _autoStartTimer?.cancel();
    _cancelNoSpeechCountdown();
    _quietHintTimer?.cancel();
    _execTimer?.cancel();
    _reasoningTimer?.cancel();
    _client?.cancelCurrent();
    _pulse.dispose();
    _cardsAnim.dispose();
    _cardsScrollController.dispose();
    _voice.dispose();
    _input.dispose();
    super.dispose();
  }

  Future<void> _loadConfig() async {
    // 展开看结果的标记在本帧后就清（见 _onOverlayChanged），
    // 先记下本次展开是不是来看结果的，await 回来别误开麦。
    final viewingMinimizedResult = _completedWhileMinimized;
    final config = await AiConfig.load();
    if (!mounted) return;
    final autoStart = AiAssistantOverlay.instance.consumeAutoStart();
    if (_taskRunning && _client != null) {
      // 任务执行中展开/收起反复切换：绝不重建客户端，否则
      // 打断按钮取消的是新实例、旧任务还在跑，工具状态也对
      // 不上。配置变化等任务结束、下次展开再刷新生效；
      // 自动开听请求直接丢弃，任务完成后的续听由 _afterTurn
      // 按当时界面形态决定。
      return;
    }
    _tools.config = config;
    setState(() {
      _config = config;
      // 客户端与页面共用同一份工具状态：逐源搜索游标、卡片与
      // 打断取消都作用在同一实例，点推荐卡直调也不例外。
      _client = config.isReady ? AiClient(config, tools: _tools) : null;
      _loading = false;
    });
    // 悬浮期间完成的结果还没看：展开先展示，不自动开麦盖掉。
    if (AiAssistantOverlay.instance.isOpen && autoStart && config.isReady && !viewingMinimizedResult) {
      _scheduleAutoStart();
    }
  }

  // —— 卡片组入场/退场 ——

  /// 展示一组新卡片：卡组常驻不自动下屏，只有新卡组到达才
  /// 替换旧组（旧组先退场、新组再入场，不硬切）；退场途中
  /// 到达的结果排队，退场结束自动接上。没有新组就一直显示。
  void _showCards(List<AiResultItem> results) {
    if (!mounted || results.isEmpty) return;
    final groupId = results.first.groupId;
    // 已被替换/手动关闭的卡组不再重复上屏：兜底展示、恢复
    // 旧清单、保存源回推等路径再推同一组一律忽略。
    // 重新检索是新组号照常上。
    if (_tools.isResultGroupRetired(groupId)) return;
    // 同一组卡片的状态更新（订阅已添加标记等）：原地刷新，
    // 不退场再入场；退场中的同一组不排队复活。
    if (groupId != 0 && _cards.isNotEmpty && _cards.first.groupId == groupId) {
      if (!_cardsExiting) setState(() => _cards = List.of(results));
      return;
    }
    if (groupId != 0 && _pendingCards != null && _pendingCards!.isNotEmpty && _pendingCards!.first.groupId == groupId) {
      return;
    }
    if (_cardsExiting || _cards.isNotEmpty) {
      // 排队组被更新的组覆盖：被覆盖的组登记已上屏，
      // 不许之后再被推回来。
      if (_pendingCards != null && _pendingCards!.isNotEmpty && _pendingCards!.first.groupId != groupId) {
        _tools.markResultGroupRetired(_pendingCards!.first.groupId);
      }
      _pendingCards = List.of(results);
      if (!_cardsExiting) _dismissCards();
      return;
    }
    _cardsAnimSeq++;
    // 新组真正上屏这一刻才重置横滑位置：排队期间不动旧组，
    // 退场动画播完、旧组已清空时重置，新组入场即从开头
    // （装得下时居中）开始，不闪现旧组滑动到的位置。
    // 同一组原地刷新在上面已提前返回，不会走到这里。
    if (_cardsScrollController.hasClients) {
      _cardsScrollController.jumpTo(0);
    }
    setState(() {
      _cards = List.of(results);
      _cardsExiting = false;
      _selectedCardIndex = null;
      _hoverCardIndex = null;
    });
    _cardsAnim.forward(from: 0);
  }

  /// 卡片组退场：只在被新卡组替换、或用户手动点关闭时走
  /// 这里，动画播完才清空数据（有排队新组则接着入场）。
  /// 提交新一句话、点卡播放不退场。
  void _dismissCards({int? selectedIndex, bool clearPending = false}) {
    if (clearPending) {
      // 被清掉的排队组同样标识已上屏，不许之后再冒出来。
      if (_pendingCards != null && _pendingCards!.isNotEmpty) {
        _tools.markResultGroupRetired(_pendingCards!.first.groupId);
      }
      _pendingCards = null;
    }
    if (_cards.isEmpty) return;
    // 退场即标识已下屏：被新组替换/手动关闭后，
    // 这一组不能再重复上屏。
    _tools.markResultGroupRetired(_cards.first.groupId);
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

  // —— AI 执行输出（字幕区单行滚动） ——

  /// 推一行执行输出：当前无行直接显示；已有行排队逐行滚入，
  /// 每行至少停留 850ms，看得清又不拖。积压超过 4 行说明
  /// 进度刷得比滚动快，丢中间行保最新，不让展示落后执行。
  void _pushExecLine(String line) {
    final text = line.trim();
    if (!mounted || text.isEmpty) return;
    if (text == _execLine || (_execQueue.isNotEmpty && _execQueue.last == text)) return;
    if (_execLine.isEmpty) {
      setState(() {
        _execLine = text;
        _execLineSeq++;
        _execShownAt = DateTime.now();
      });
      return;
    }
    _execQueue.add(text);
    while (_execQueue.length > 4) {
      _execQueue.removeAt(0);
    }
    _scheduleExecRoll();
  }

  void _scheduleExecRoll() {
    if (_execTimer != null || _execQueue.isEmpty) return;
    final shownFor = _execShownAt == null ? const Duration(seconds: 1) : DateTime.now().difference(_execShownAt!);
    final wait = const Duration(milliseconds: 850) - shownFor;
    _execTimer = Timer(wait.isNegative ? Duration.zero : wait, () {
      _execTimer = null;
      if (!mounted || _execQueue.isEmpty) return;
      setState(() {
        _execLine = _execQueue.removeAt(0);
        _execLineSeq++;
        _execShownAt = DateTime.now();
      });
      _scheduleExecRoll();
    });
  }

  /// 清执行输出（说话/聆听/待机时字幕让给转写与播报段）。
  /// 只改字段不 setState，调用方都在重建路径上。
  /// 思考行同生命周期：离开思考阶段一并收起。
  void _clearExecLines() {
    _execTimer?.cancel();
    _execTimer = null;
    _execQueue.clear();
    _execLine = '';
    _execShownAt = null;
    _reasoningTimer?.cancel();
    _reasoningTimer = null;
    _reasoningBuffer.clear();
    _reasoningLine = '';
    _reasoningOrdinal = -1;
    _reasoningShownAt = null;
  }

  /// 思考增量：累积后只取最新一句小字单行滚动展示。
  /// 同一句内原地长大，换句才滚入；刷新节流 450ms，
  /// 不让逐 token 的增量把界面刷闪。
  void _pushReasoning(String delta) {
    if (!mounted || delta.isEmpty) return;
    _reasoningBuffer.write(delta);
    _reasoningTimer?.cancel();
    final shownFor = _reasoningShownAt == null ? const Duration(seconds: 1) : DateTime.now().difference(_reasoningShownAt!);
    final wait = const Duration(milliseconds: 450) - shownFor;
    if (wait <= Duration.zero) {
      _flushReasoning();
    } else {
      _reasoningTimer = Timer(wait, _flushReasoning);
    }
  }

  void _flushReasoning() {
    _reasoningTimer = null;
    if (!mounted) return;
    final segments = _reasoningBuffer
        .toString()
        .split(RegExp(r'[。！？!?\n]+'))
        .map((e) => e.replaceAll(RegExp(r'\s+'), ' ').trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (segments.isEmpty) return;
    var line = segments.last;
    if (line.length > 72) line = '…${line.substring(line.length - 72)}';
    if (line == _reasoningLine) return;
    setState(() {
      // 思考行出现后，「正在想…」占位执行行让位，避免重复。
      if (_execLine.startsWith('正在想') || _execLine.startsWith('Thinking')) {
        _execQueue.clear();
        _execLine = '';
        _execShownAt = null;
      }
      _reasoningLine = line;
      _reasoningOrdinal = segments.length - 1;
      _reasoningShownAt = DateTime.now();
    });
  }

  // —— 通话轮转 ——

  void _startCall() {
    if (!_ready || _phase == _Phase.thinking || _phase == _Phase.speaking || _phase == _Phase.listening) return;
    _completedWhileMinimized = false;
    _sessionEndedKeepOpen = false;
    // 没配语音识别点语音按钮：改开打字输入，不报错。
    if (!_speechReady) {
      _enterTypingMode();
      return;
    }
    setState(() {
      _inCall = true;
      _typing = false;
      _voiceHint = null;
    });
    unawaited(_listenTurn());
  }

  /// 真正结束对话（结束对话按钮）：取消任务、停播报与聆听。
  /// 左上角关闭/系统返回只是收起界面，不走这里。
  void _endCall() {
    _completedWhileMinimized = false;
    _cancelAutoStart();
    _autoListenRound = false;
    _turnSeq++;
    _cardActionSeq++;
    _tools.clearPendingVersionConfirmation();
    _client?.cancelCurrent();
    unawaited(_voice.stopSpeak());
    unawaited(_cancelListenSession());
    setState(() {
      _inCall = false;
      _typing = false;
      _phase = _Phase.idle;
      _subtitle = '';
      _clearExecLines();
    });
  }

  /// 任务在悬浮态执行完成：直接结束会话，不等 30 秒无语音
  /// 倒计时——停聆听/倒计时/自动开听、退出通话与打字态，
  /// 不续聊、不开麦；字幕、执行行与卡组作为结果保留，
  /// 展开先看结果（_completedWhileMinimized 挡自动开听）。
  /// 全屏态执行完不走这里，仍按原口径自动续聊。
  void _endSessionAfterMinimizedCompletion() {
    _completedWhileMinimized = true;
    _inCall = false;
    _autoListenRound = false;
    _typing = false;
    _cancelAutoStart();
    _cancelNoSpeechCountdown();
    unawaited(_cancelListenSession());
    setState(() => _phase = _Phase.idle);
  }

  /// 主聆听一轮：转写实时上字幕，说完（final/静默）自动提交。
  /// 每轮都新开会话：思考/说话期不开麦，没有打断监听会话
  /// 可转换，上一轮残留状态不会污染这一轮。
  Future<void> _listenTurn({bool auto = false}) async {
    // 缩成小按钮时不聆听：麦克风让给唤醒词常听。
    if (!mounted || !_ready || !AiAssistantOverlay.instance.isOpen) return;
    // 没配语音识别不聆听：续聊/打断后回到打字输入。
    if (!_speechReady) {
      _inCall = false;
      _enterTypingMode();
      return;
    }
    // 全屏聆听统一口径：30 秒没说话就停止对话回悬浮。
    // 展开自动开听、手动点麦克风、AI 执行结束续听都一样，
    // 不再区分入口（旧实现展开/手动入口 auto=false，超时
    // 只回待机留在全屏，用户看到的就是不自动回悬浮）。
    _autoListenRound = true;
    setState(() {
      _phase = _Phase.listening;
      _subtitleFromUser = true;
      _subtitle = _t('我在听…', 'Listening…');
      _clearExecLines();
    });
    // 上一会话还在启动中：等它落定再决定，绝不把这一轮的
    // 开听请求吞掉（旧守卫直接 return，页面显示聆听却没会话）。
    var waited = 0;
    while (_listenStarting && waited < 3000) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      waited += 100;
      if (!mounted || !_inCall || _phase != _Phase.listening) return;
    }
    if (_listenActive && _voice.isListening) {
      // 残留会话不能直接复用：它的 onDone/onResult 回调绑的
      // 是上一轮的 seq，超时回调会被 seq 守卫吞掉，30 秒没
      // 说话永远等不到 _onListenDone 回悬浮。先取消再新开
      // 会话，回调与本轮 seq 对齐。
      await _cancelListenSession();
      if (!mounted || !_inCall || _phase != _Phase.listening) return;
    }
    _listenActive = false;
    await _startListenSession();
  }

  /// 提交一句话：思考（可语音/点按打断）→ 说话（可打断）→
  /// 自动触发下一轮聆听，30 秒没回答停止对话回悬浮。
  Future<void> _submit(String raw) async {
    // 点卡动作/订阅添加执行中不并发提交新一轮：两边抢工具
    // 状态与卡组。输入框文字保留，动作结束再发。
    if (_cardActionInProgress || _addingSubscriptionIndexes.isNotEmpty) return;
    _cancelNoSpeechCountdown();
    _autoListenRound = false;
    final text = raw.trim();
    final client = _client;
    if (text.isEmpty || client == null) return;
    _completedWhileMinimized = false;
    _sessionEndedKeepOpen = false;
    // 卡组不自动下屏：提交新一句话（含语音「播第几个」、订阅
    // 「都加上」）旧卡组都留在屏幕上；本轮若产生新卡组由
    // _showCards 替换，没有新组就一直显示，编号指代始终有效。
    final seq = ++_turnSeq;
    // 若上一轮还在生成（打字插话等），先取消，避免两轮并发抢工具/历史。
    client.cancelCurrent();
    // 提交前结束主聆听会话；思考/说话期不开麦，打断只靠按钮。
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
      _voiceHint = null;
      _input.clear();
    });
    _tools.beginTurn();
    _clearExecLines();
    _pushExecLine(_t('正在想…', 'Thinking…'));
    try {
      final answer = await client.send(
        text,
        _tools,
        // 对话在 Navigator 之上，工具导航要用根 Navigator 的
        // context，页面推进路由栈、对话自动缩成小按钮露出它。
        AppToast.navigatorKey.currentContext ?? context,
        onDelta: (delta) {
          // 流式增量只累积进历史，不上字幕：整段上屏会先闪巨长
          // 一行、句末又只剩尾巴。字幕等说话阶段跟朗读逐段推进。
          if (!mounted || seq != _turnSeq) return;
          reply.text += delta;
        },
        onStatus: (status) {
          if (mounted && seq == _turnSeq) _pushExecLine(status);
        },
        onReasoning: (delta) {
          if (mounted && seq == _turnSeq) _pushReasoning(delta);
        },
        onResults: (results) {
          if (!mounted || seq != _turnSeq) return;
          _showCards(results);
        },
      );
      if (!mounted || seq != _turnSeq) return;
      // AI 每轮回答必须返回监听参数
      // [[auto_listen:true|false,keep_open:true|false]]：
      // 参数是是否自动启动监听的唯一裁决依据（见 _afterTurn），
      // 只做状态裁决，不进历史、不朗读、不上字幕。
      final listenDecision = _parseListenDecision(answer);
      final cleanAnswer = _stripListenDecision(answer);
      if (cleanAnswer.isNotEmpty) {
        reply.text = cleanAnswer;
      } else {
        reply.text = _stripListenDecision(reply.text);
      }
      if (_cards.isEmpty && !_cardsExiting && _pendingCards == null && _tools.lastResults.isNotEmpty) {
        _showCards(_tools.lastResults);
      }
      final speakText = reply.text.trim();
      if (speakText.isEmpty) {
        _afterTurn(seq, replyText: speakText, userText: text, listenDecision: listenDecision);
        return;
      }
      setState(() {
        _phase = _Phase.speaking;
        _clearExecLines();
        _subtitleFromUser = false;
        _subtitle = AiVoice.speechSegments(speakText).firstOrNull ?? '';
      });
      await _voice.speak(
        speakText,
        onSegment: (segment) {
          if (mounted && seq == _turnSeq && _phase == _Phase.speaking) {
            setState(() => _subtitle = segment);
          }
        },
        onDone: () {
          if (mounted && seq == _turnSeq && _phase == _Phase.speaking) {
            _afterTurn(seq, replyText: speakText, userText: text, listenDecision: listenDecision);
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
        _clearExecLines();
        _subtitleFromUser = false;
        _subtitle = AiVoice.speechSegments(message).firstOrNull ?? message;
      });
      await _voice.speak(
        message,
        onSegment: (segment) {
          if (mounted && seq == _turnSeq && _phase == _Phase.speaking) {
            setState(() => _subtitle = segment);
          }
        },
        onDone: () {
          if (mounted && seq == _turnSeq && _phase == _Phase.speaking) {
            _afterTurn(seq, allowAutoMinimize: false, userText: text);
          }
        },
      );
    }
  }

  /// 一轮结束先裁决是否需要自动监听：只有确实等用户回答/
  /// 选择/确认时才开麦（或留打字输入）；用户明确自己来/
  /// 别管了、任务完成无需回复时直接结束会话退悬浮。
  /// 用户明确表示自己来/别管了/结束：最高优先级，直接结束
  /// 会话，不被工具等待状态或模型判断覆盖。
  /// 解析 AI 回答末尾的监听参数。标准形式
  /// [[auto_listen:false,keep_open:true]]；容忍空格、大小写、
  /// 省略 keep_open、JSON 写法与旧标记，取最后一个为准。
  /// 无参数返回 null，走关键词/工具等待/问号兜底。
  static ({bool autoListen, bool keepOpen})? _parseListenDecision(String text) {
    final param = RegExp(
      r'\[\[\s*auto_listen\s*:\s*(true|false)(?:\s*,\s*keep_open\s*:\s*(true|false))?\s*\]\]',
      caseSensitive: false,
    ).allMatches(text).lastOrNull;
    if (param != null) {
      return (autoListen: param.group(1)!.toLowerCase() == 'true', keepOpen: param.group(2)?.toLowerCase() == 'true');
    }
    final json = RegExp(
      r'\{\s*"auto_listen"\s*:\s*(true|false)(?:\s*,\s*"keep_open"\s*:\s*(true|false))?\s*\}',
      caseSensitive: false,
    ).allMatches(text).lastOrNull;
    if (json != null) {
      return (autoListen: json.group(1)!.toLowerCase() == 'true', keepOpen: json.group(2)?.toLowerCase() == 'true');
    }
    if (text.contains('[[end_session]]')) return (autoListen: false, keepOpen: false);
    if (text.contains('[[continue_listening]]')) return (autoListen: true, keepOpen: false);
    return null;
  }

  /// 剥掉监听参数与旧标记：参数不进字幕/朗读/历史。
  static String _stripListenDecision(String text) => text
      .replaceAll(RegExp(r'\[\[\s*auto_listen\s*:\s*(?:true|false)(?:\s*,\s*keep_open\s*:\s*(?:true|false))?\s*\]\]', caseSensitive: false), '')
      .replaceAll(RegExp(r'\{\s*"auto_listen"\s*:\s*(?:true|false)(?:\s*,\s*"keep_open"\s*:\s*(?:true|false))?\s*\}', caseSensitive: false), '')
      .replaceAll('[[continue_listening]]', '')
      .replaceAll('[[end_session]]', '')
      .trim();

  /// 结束会话：不开麦、不等 30 秒倒计时，卡组与结果保留；
  /// 清掉待确认/待续批等待状态。用户说自己来/别管了时
  /// [minimize] 为 false——保留当前全屏页面供用户自己看，
  /// 不退悬浮；任务完成无需回复等既有场景才退悬浮。
  /// 结束后点麦克风/打字/点卡可再开始。
  void _finishSessionAndMinimize({bool minimize = true}) {
    _completedWhileMinimized = false;
    _sessionEndedKeepOpen = !minimize;
    _cancelAutoStart();
    _cancelNoSpeechCountdown();
    _autoListenRound = false;
    _tools.clearPendingUserDecision();
    unawaited(_cancelListenSession());
    setState(() {
      _inCall = false;
      _typing = false;
      _phase = _Phase.idle;
      _clearExecLines();
    });
    if (minimize) AiAssistantOverlay.instance.minimize();
  }

  void _afterTurn(int seq, {String replyText = '', String userText = '', ({bool autoListen, bool keepOpen})? listenDecision, bool allowAutoMinimize = true}) {
    if (!mounted || seq != _turnSeq) return;
    if (!AiAssistantOverlay.instance.isOpen) {
      // 任务在悬浮期间完成：直接结束会话，不等倒计时续聊；
      // 结果、字幕、执行行与卡组保留，展开就能看到。
      _endSessionAfterMinimizedCompletion();
      return;
    }
    final trimmed = replyText.trim();
    final asksQuestion = trimmed.endsWith('？') || trimmed.endsWith('?');
    // 自动监听裁决：AI 回答返回的 auto_listen 参数是唯一
    // 依据——参数为 false 时即使工具挂着分批待续/版本确认/
    // 出卡等选/询问联网，也停监听结束会话（keep_open=true
    // 或用户明确自己看时保留全屏不退悬浮）；参数为 true
    // 才开麦。工具等待状态、回复问号只在参数
    // 缺失时兜底，不能压过参数。代码不做关键词意图判断：
    // 停不停由 AI 对本轮话题/用户意图的语义判断返回的参数
    // 决定，代码只解析执行。
    if (listenDecision != null && !listenDecision.autoListen) {
      _finishSessionAndMinimize(minimize: !listenDecision.keepOpen);
      return;
    }
    final shouldListen = listenDecision?.autoListen ?? (_tools.awaitingUserDecision || asksQuestion);
    if (!shouldListen) {
      _finishSessionAndMinimize();
      return;
    }
    // 卡组常驻不挡命令类缩回：缩回悬浮只是收起对话，卡组状态
    // 保留，重新展开还在。出卡等选的轮次由 turnIsOneShotCommand
    // 本身排除（needsDialogue），不会误缩回。
    if (listenDecision == null &&
        allowAutoMinimize &&
        !asksQuestion &&
        _tools.turnIsOneShotCommand &&
        !_cardsExiting &&
        _pendingCards == null &&
        AiAssistantOverlay.instance.isOpen) {
      _inCall = false;
      unawaited(_cancelListenSession());
      setState(() {
        _phase = _Phase.idle;
        _clearExecLines();
      });
      AiAssistantOverlay.instance.minimize();
      return;
    }
    if (_typing) {
      unawaited(_cancelListenSession());
      setState(() {
        _phase = _Phase.idle;
        _subtitleFromUser = false;
        _subtitle = _speechReady ? _t('点麦克风继续聊', 'Tap the mic to keep talking') : _t('打字告诉我', 'Type to keep talking');
        _clearExecLines();
      });
      return;
    }
    // 没配语音识别：一轮结束回到打字输入，不自动开听。
    if (!_speechReady) {
      _inCall = false;
      _enterTypingMode();
      setState(() {
        _phase = _Phase.idle;
        _subtitleFromUser = false;
        _subtitle = _t('打字告诉我', 'Type to keep talking');
        _clearExecLines();
      });
      return;
    }
    _inCall = true;
    unawaited(_listenTurn(auto: true));
  }

  // —— 打断 ——

  /// 点打断按钮立即打断思考/说话，转入聆听。
  /// 说话打断已去掉，这是唯一打断入口。
  void _interrupt() {
    if (_phase != _Phase.thinking && _phase != _Phase.speaking && !_cardActionInProgress) return;
    _completedWhileMinimized = false;
    _turnSeq++;
    _cardActionSeq++;
    _tools.clearPendingVersionConfirmation();
    _client?.cancelCurrent();
    unawaited(_voice.stopSpeak());
    // 没配语音识别打断后回打字输入，不转聆听。
    if (!_speechReady) {
      setState(() {
        _inCall = false;
        _phase = _Phase.idle;
        _clearExecLines();
      });
      _enterTypingMode();
      return;
    }
    if (!_inCall) setState(() => _inCall = true);
    unawaited(_listenTurn());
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
    await _startListenSession();
  }

  // —— 主聆听会话 ——

  /// ASR 上下文偏置短语：当前卡片片名/源名、正在播放的
  /// 作品/频道、最近对话里提到的《作品名》。用户下一句多半
  /// 在指这些专名，偏置后同音误识大幅减少。
  List<String> _asrContextPhrases() {
    final phrases = <String>[];
    for (final card in _cards.take(5)) {
      phrases.add(card.title);
      if (card.sourceName.isNotEmpty) phrases.add(card.sourceName);
      if (card.repoName.isNotEmpty) phrases.add(card.repoName);
    }
    final playback = AiPlaybackBus.context;
    if (playback != null) {
      if (playback.title.isNotEmpty) phrases.add(playback.title);
      if (playback.channelName.isNotEmpty) phrases.add(playback.channelName);
      phrases.addAll(playback.servers.take(4));
    }
    for (final turn in _history.reversed.take(6)) {
      for (final m in RegExp(r'[《「『]([^》」』]{2,24})[》」』]').allMatches(turn.text)) {
        phrases.add(m.group(1)!);
      }
    }
    return phrases;
  }

  Future<void> _startListenSession() async {
    if (_listenStarting || _listenActive) return;
    _listenStarting = true;
    final seq = ++_listenSeq;
    _partial = '';
    if (mounted) setState(() => _startNoSpeechCountdown(seq));
    final ok = await _voice.startListen(
      // 页面 30 秒倒计时为准到期回悬浮；语音层静默判定多留
      // 2 秒作兜底，不抢先触发让倒计时显示对不上。
      pauseFor: _noSpeechTimeout + const Duration(seconds: 2),
      contextPhrases: _asrContextPhrases(),
      onSoundLevel: (level) => _onSoundLevel(seq, level),
      onTranscribing: () {
        if (!mounted || seq != _listenSeq) return;
        // 已开口在转写：对话已发生，倒计时销毁。
        _cancelNoSpeechCountdown();
        _pushExecLine(_t('正在识别…', 'Transcribing…'));
      },
      onSpeechStart: () {
        // VAD 判到开口：对话已发生，倒计时销毁，不再回悬浮。
        if (!mounted || seq != _listenSeq) return;
        if (_noSpeechCounting) setState(_cancelNoSpeechCountdown);
      },
      onListenReset: () {
        // 误触发清段继续听：重新开始 30 秒倒计时并显示。
        // 但连续清段一直没有有效对话（环境声反复误触发）
        // 不无限续命：第 3 次直接停聆听收起界面回悬浮。
        if (!mounted || seq != _listenSeq || _phase != _Phase.listening || !_listenActive) return;
        _noiseResetCount++;
        if (_noiseResetCount >= 3) {
          _partial = '';
          _expireNoSpeechCountdown(seq);
          return;
        }
        setState(() {
          _maxSoundLevel = 0;
          _heardFluctuation = false;
          _levelWindow.clear();
          _listenStartedAt = DateTime.now();
          _startNoSpeechCountdown(seq);
        });
      },
      onResult: (text, isFinal) => _onListenResult(seq, text, isFinal),
      onDone: () => _onListenDone(seq),
      onError: (failure, detail) {
        if (!mounted || seq != _listenSeq) return;
        _cancelNoSpeechCountdown();
        if (_partial.trim().isEmpty) {
          // 云端识别失败不自动重听刷请求：结束本轮，提示后
          // 用户修好配置/网络再点麦克风。
          _autoListenRound = false;
          setState(() {
            _inCall = false;
            _phase = _Phase.idle;
            _subtitle = '';
            _clearExecLines();
          });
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
      _cancelNoSpeechCountdown();
      _autoListenRound = false;
      setState(() {
        _inCall = false;
        _phase = _Phase.idle;
        _subtitle = '';
      });
      _showVoiceFailure(_voice.lastFailure);
      return;
    }
    _listenActive = true;
    if (mounted) {
      // 重置电平统计。
      _noiseResetCount = 0;
      setState(() {
        _clearExecLines();
        _soundLevel = 0;
        _maxSoundLevel = 0;
        _heardFluctuation = false;
        _levelWindow.clear();
        _listenStartedAt = DateTime.now();
      });
      _quietHintTimer?.cancel();
      _quietHintTimer = Timer(const Duration(milliseconds: 4500), () {
        if (mounted && _phase == _Phase.listening) setState(() {});
      });
    }
  }

  Future<void> _cancelListenSession() async {
    _cancelNoSpeechCountdown();
    _listenSeq++;
    _listenActive = false;
    _partial = '';
    _stopFallback?.cancel();
    await _voice.cancelListen();
  }

  void _onListenResult(int seq, String text, bool isFinal) {
    if (!mounted || seq != _listenSeq) return;
    if (text.trim().isNotEmpty) _cancelNoSpeechCountdown();
    _partial = text;
    setState(() {
      _subtitleFromUser = true;
      _subtitle = text.isEmpty ? _t('我在听…', 'Listening…') : text;
    });
    if (isFinal && text.trim().isNotEmpty) {
      _listenActive = false;
      _noiseResetCount = 0;
      unawaited(_submit(text));
    }
  }

  /// 电平回调：主聆听显示电平条，并记录波动供「声音小」
  /// 提示判定。刷新阈值 0.15 格（旧 0.6 格太粗，说话时
  /// 条看着基本不动），80ms 节流防回调刷爆重建。
  void _onSoundLevel(int seq, double level) {
    if (!mounted || seq != _listenSeq) return;
    if (_phase != _Phase.listening) return;
    if (level > _maxSoundLevel) _maxSoundLevel = level;
    final now = DateTime.now();
    _levelWindow.add((at: now, level: level));
    _levelWindow.removeWhere((sample) => now.difference(sample.at) > const Duration(milliseconds: 1200));
    if (!_heardFluctuation && _levelWindow.length >= 3) {
      var peak = 0.0;
      var valley = 10.0;
      for (final sample in _levelWindow) {
        if (sample.level > peak) peak = sample.level;
        if (sample.level < valley) valley = sample.level;
      }
      if (peak - valley >= 1.0) _heardFluctuation = true;
    }
    if ((level - _soundLevel).abs() < 0.15) return;
    final lastUi = _lastLevelUiAt;
    if (lastUi != null && now.difference(lastUi) < const Duration(milliseconds: 80)) return;
    _lastLevelUiAt = now;
    setState(() => _soundLevel = level);
  }

  void _onListenDone(int seq) {
    if (!mounted || seq != _listenSeq) return;
    _cancelNoSpeechCountdown();
    _listenActive = false;
    if (_phase != _Phase.listening) return;
    final text = _partial.trim();
    // 静默超时提交 partial 前过噪音门限，动静碎片不提交。
    if (text.isNotEmpty && !AiVoice.isNoiseFragment(text)) {
      unawaited(_submit(text));
    } else if (_autoListenRound && !_typing) {
      // AI 执行结束自动聆听，30 秒没回答：停止对话回悬浮。
      _autoListenRound = false;
      _inCall = false;
      setState(() {
        _phase = _Phase.idle;
        _subtitleFromUser = false;
        _subtitle = '';
        _clearExecLines();
      });
      AiAssistantOverlay.instance.minimize();
    } else {
      // 手动聆听没说话/只有噪音：回待机，点麦克风再听。
      _autoListenRound = false;
      setState(() {
        _phase = _Phase.idle;
        _subtitleFromUser = false;
        _subtitle = _t('点麦克风继续聊', 'Tap the mic to keep talking');
        _clearExecLines();
      });
    }
  }

  // —— 播放卡片 ——

  /// 点订阅卡片添加：原地更新状态（添加中 → 已添加），
  /// 卡片不消失、不退场，不打断通话轮转。
  Future<void> _addSubscription(AiResultItem item) async {
    if (item.added || _addingSubscriptionIndexes.contains(item.index)) return;
    // 添加算任务（_taskRunning 含添加中）：缩回悬浮不恢复
    // 唤醒、展开不自动开麦，不与添加并发。
    setState(() => _addingSubscriptionIndexes.add(item.index));
    _syncTaskRunning();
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
      _syncTaskRunning();
    }
  }

  Future<void> _play(AiResultItem item) async {
    if (_cardActionInProgress) return;
    _completedWhileMinimized = false;
    _cardActionInProgress = true;
    final seq = ++_cardActionSeq;
    bool cancelled() => seq != _cardActionSeq;
    _syncTaskRunning();
    // 点卡不退场：卡组常驻，只给被点卡选中高亮。播放失败
    // 卡组原样还在，用户直接选另一张，不剔除失败源；推荐卡
    // 找源出的新卡组到达时再替换这一组。
    setState(() => _selectedCardIndex = item.index);
    _turnSeq++;
    _client?.cancelCurrent();
    await _voice.stopSpeak();
    await _cancelListenSession();
    if (!mounted || cancelled()) {
      _cardActionInProgress = false;
      _syncTaskRunning();
      if (mounted && _selectedCardIndex == item.index) {
        setState(() => _selectedCardIndex = null);
      }
      return;
    }
    setState(() {
      _phase = _Phase.thinking;
      _subtitle = item.title;
      _subtitleFromUser = false;
    });
    _clearExecLines();
    _pushExecLine(
      item.isSubscription
          ? _t('正在添加订阅源…', 'Adding subscription…')
          : item.isRecommendation
          ? _t('正在找播放源…', 'Finding a source…')
          : _t('正在打开播放…', 'Opening…'),
    );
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
          if (mounted && !cancelled()) _showCards(results);
        },
        onStatus: (status) {
          if (mounted && !cancelled()) _pushExecLine(status);
        },
      );
      // 打断/结束对话后工具返回：不再弹提示、不再走收尾，
      // 页面状态由打断/结束动作接管。
      if (cancelled()) return;
      if (item.isRecommendation && result['ok'] == true && (result['count'] as int? ?? 0) == 0 && result['cancelled'] != true && mounted) {
        final text = result['needsOnlineConfirmation'] == true
            ? _t('本地源都搜完了，没有符合的。说“联网找”我就联网搜订阅源继续找', 'No local source matched. Say “search online” and I will look for subscription sources')
            : result['webSearchDisabled'] == true
            ? _t('本地源都搜完了，没有符合的。先去 AI 设置打开联网找源', 'No local source matched. Enable online source search in AI settings first')
            : _t('这部暂时没找到符合的播放源，换一部试试', 'No matching source found for this one yet — try another');
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
      }
      if (item.isSubscription && result['ok'] == true && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_t('订阅源已添加', 'Subscription added'))));
      }
      if (result['ok'] != true && mounted) {
        // 点卡推页前失败（详情打不开等）把具体原因留在
        // AI 页面执行行与提示里，对话不退悬浮装作已播放。
        final errorText = result['error']?.toString() ?? _t('播放失败，换一个试试', 'Could not play this one');
        _pushExecLine(errorText);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(errorText)));
      }
    } catch (_) {
      if (mounted && !cancelled()) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_t('播放失败，换一个试试', 'Could not play this one'))));
      }
    } finally {
      _cardActionInProgress = false;
      _syncTaskRunning();
      if (mounted && _selectedCardIndex == item.index) {
        setState(() => _selectedCardIndex = null);
      }
      // 被打断/结束对话作废的点卡动作不收尾：不续听、不结束
      // 会话、不自动开麦复活。
      if (cancelled()) {
        // 状态已由打断/结束动作接管。
      } else if (mounted && !AiAssistantOverlay.instance.isOpen) {
        // 点卡任务在悬浮期间完成（找源出新卡组/播放已触发/
        // 失败原因在执行行）：直接结束会话不等倒计时，
        // 结果保留等展开看，不清字幕与执行行。
        _endSessionAfterMinimizedCompletion();
      } else if (mounted) {
        if (_sessionEndedKeepOpen) {
          // 用户已结束会话自己看：点卡收尾不自动开麦复活，
          // 卡组保留全屏；点麦克风/提交新一句话再开始。
          _inCall = false;
          setState(() {
            _phase = _Phase.idle;
            _clearExecLines();
            _subtitleFromUser = false;
            _subtitle = _speechReady ? _t('点麦克风继续聊', 'Tap the mic to keep talking') : _t('打字告诉我', 'Type to keep talking');
          });
        } else if (AiAssistantOverlay.instance.isOpen && !_speechReady) {
          // 没配语音识别：点卡执行完回打字输入，不自动开听。
          _inCall = false;
          setState(() {
            _phase = _Phase.idle;
            _clearExecLines();
            _subtitleFromUser = false;
            _subtitle = _t('打字告诉我', 'Type to keep talking');
          });
          _enterTypingMode();
        } else if (AiAssistantOverlay.instance.isOpen && !_typing) {
          // 点卡执行完对话还在（播放失败卡组常驻/推荐出源卡等）：
          // 自动触发聆听，30 秒没回答回悬浮。播放已打开时
          // 对话已缩回悬浮，不开麦。
          _inCall = true;
          unawaited(_listenTurn(auto: true));
        } else {
          setState(() {
            _phase = _Phase.idle;
            _clearExecLines();
            _subtitleFromUser = false;
            _subtitle = _speechReady ? _t('点麦克风继续聊', 'Tap the mic to keep talking') : _t('打字告诉我', 'Type to keep talking');
          });
        }
      }
    }
  }

  void _showVoiceFailure(AiVoiceFailure failure) {
    // 语音没配置不是故障：直接进打字输入，不弹配置提示。
    if (failure == AiVoiceFailure.speechConfigMissing) {
      _enterTypingMode();
      return;
    }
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
      AiVoiceFailure.speechConfigMissing => (
        title: _t('语音识别还没配置', 'Speech recognition is not set up'),
        body: _voice.lastErrorDetail.isNotEmpty
            ? _voice.lastErrorDetail
            : _t(
                '到模型配置里填好阿里百炼 API Key 后再点麦克风；也可以先打字告诉我。',
                'Fill in the Bailian API key in Model Settings, then tap the mic again. Or type for now.',
              ),
      ),
      AiVoiceFailure.cloudFailed => (
        title: (_config?.useLocalSpeech ?? false)
            ? _t('本地语音识别失败', 'Local speech recognition failed')
            : _t('云端语音识别失败', 'Cloud speech recognition failed'),
        body: _voice.lastErrorDetail.isEmpty
            ? _t('检查网络和模型配置里的语音识别凭据后再试，或先打字告诉我。', 'Check your network and speech credentials in Model Settings, or type instead.')
            : _voice.lastErrorDetail,
      ),
      AiVoiceFailure.listenFailed => (
        title: _t('麦克风启动失败', 'Microphone failed to start'),
        body: windows
            ? _t(
                '确认麦克风没被其他应用占用，再到 Windows 设置 → 隐私和安全性 → 麦克风，允许桌面应用访问。弄好再点麦克风。',
                'Make sure no other app is using the microphone, and allow desktop apps under Windows Settings → Privacy & security → Microphone.',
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
    // 配置页走路由栈：先收起界面缩成小按钮露出它（任务
    // 不中断），回来展开时自动刷新配置并延时开听。
    AiAssistantOverlay.instance.minimize();
    await AppToast.navigatorKey.currentState?.push(MaterialPageRoute(fullscreenDialog: true, builder: (_) => const AiSettingPage()));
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
              return Column(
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
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(_AiLayout layout) {
    return Padding(
      // 关闭图标字形距左边界 15px：左 padding 7 + 40 命中区内
      // 24 图标居中的 8 = 15。命中区仍有 40 宽，不难按。
      padding: EdgeInsets.fromLTRB(7, layout.veryCompactHeight ? 0 : 6, 8, 0),
      child: Row(
        children: [
          IconButton(
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints.tightFor(width: 40, height: 40),
            tooltip: _t('关闭', 'Close'),
            onPressed: () => AiAssistantOverlay.instance.minimize(),
            icon: const Icon(Icons.close_rounded, color: Colors.white),
          ),
          Expanded(child: Center(child: _buildPhasePill(layout))),
          IconButton(
            tooltip: _t('模型配置', 'Model Settings'),
            onPressed: () => unawaited(_openSettings()),
            icon: const Icon(Icons.settings_outlined, color: Colors.white),
          ),
        ],
      ),
    );
  }

  Widget _buildPhasePill(_AiLayout layout) {
    final (label, color) = switch (_phase) {
      _Phase.listening => (
        '${_t('聆听中', 'Listening')} · ${(_config?.useLocalSpeech ?? false) ? _t('本地识别', 'Local') : _t('云端识别', 'Cloud')}${_noSpeechCounting ? ' · ${_noSpeechRemaining}s' : ''}',
        const Color(0xFF3DDC84),
      ),
      _Phase.thinking => (_t('思考中', 'Thinking'), AppTheme.bright),
      _Phase.speaking => (_t('说话中', 'Speaking'), AppTheme.bright),
      _Phase.idle => (_inCall ? _t('对话中', 'Talking') : _t('V仔', 'V仔'), Colors.white.withValues(alpha: 0.75)),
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

  /// Hero 转场期间隐藏页内吉祥物：飞行中的悬浮 bot 就是它
  /// 本人，落点交接时淡入显形，位置尺寸与飞行终点一致。
  Widget _heroMascot(Widget mascot) {
    return ValueListenableBuilder<bool>(
      valueListenable: AiAssistantOverlay.instance.heroInFlight,
      builder: (context, inFlight, child) =>
          AnimatedOpacity(opacity: inFlight ? 0 : 1, duration: const Duration(milliseconds: 160), child: child),
      child: mascot,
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
          child: TweenAnimationBuilder<double>(
            tween: Tween(end: target),
            duration: const Duration(milliseconds: 420),
            curve: Curves.easeOutCubic,
            builder: (context, value, _) => _heroMascot(AiMascot(key: AiHomePage.mascotKey, state: _mascotState, size: value)),
          ),
        );
      },
    );
  }

  /// 字幕区：预留两行高度。执行输出在此单行滚动（新行自下
  /// 滚入、旧行向上滚出）；聆听转写/说话朗读段最多两行，
  /// 先换行用满两行、仍装不下再缩字号自适应。
  Widget _buildSubtitle(_AiLayout layout) {
    final idle = _phase == _Phase.idle && !_inCall;
    // 悬浮期间完成的结果还没看：idle 也优先显示保留的
    // 字幕/执行行（最后一句结果或失败原因），不被
    // 「点麦克风继续聊」盖掉。
    final retainedResult = idle && _completedWhileMinimized ? (_execLine.isNotEmpty ? _execLine : _subtitle) : '';
    // 说话时字幕让给播报段；其余阶段有执行输出就显示执行行。
    final showExec = !idle && _phase != _Phase.speaking && _execLine.isNotEmpty;
    final text = retainedResult.isNotEmpty
        ? retainedResult
        : idle
        ? (_history.isEmpty
              ? _speechReady
                    ? _t('嗨，我是V仔！点麦克风，我们聊聊想看什么。', 'Hi, I am V仔! Tap the mic and tell me what to watch.')
                    : _t('嗨，我是V仔！打字告诉我想看什么。', 'Hi, I am V仔! Type what you want to watch.')
              : _speechReady
              ? _t('点麦克风继续聊', 'Tap the mic to keep talking')
              : _t('打字告诉我', 'Type to keep talking'))
        : showExec
        ? _execLine
        : _subtitle;
    // 聆听转写逐字更新不换 key：同一行原地长大、字号平滑
    // 缩小，不逐字滚动切换；其余阶段换段才滚动。
    final childKey = ValueKey((
      showExec,
      showExec ? _execLineSeq : 0,
      _phase,
      _subtitleFromUser,
      showExec || _phase == _Phase.listening ? '' : text,
    ));
    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: layout.contentMaxWidth),
        child: Padding(
          padding: EdgeInsets.fromLTRB(layout.wide ? 48 : 24, 4, layout.wide ? 48 : 24, 2),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _buildReasoningLine(layout),
              ConstrainedBox(
                constraints: BoxConstraints(minHeight: layout.veryCompactHeight && _cards.isNotEmpty ? 32 : layout.subtitleMinHeight),
                child: Center(
                  child: ClipRect(
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 320),
                      switchInCurve: Curves.easeOutCubic,
                      switchOutCurve: Curves.easeInCubic,
                      layoutBuilder: (currentChild, previousChildren) =>
                          Stack(alignment: Alignment.center, children: [...previousChildren, ?currentChild]),
                      transitionBuilder: (child, animation) {
                        // 滚动方向：新行自下滚入，旧行向上滚出。
                        final incoming = child.key == childKey;
                        final offset = Tween<Offset>(begin: Offset(0, incoming ? 1.1 : -1.1), end: Offset.zero).animate(animation);
                        return SlideTransition(
                          position: offset,
                          child: FadeTransition(opacity: animation, child: child),
                        );
                      },
                      // 字幕/转写最多两行自适应；执行输出保持单行
                      // 滚动。装不下自动缩小字号适配容器（极长触到
                      // 字号下限才省略兜底）。
                      child: _AutoFitText(
                        text,
                        key: childKey,
                        maxLines: showExec ? 1 : 2,
                        style: TextStyle(
                          color: showExec
                              ? Colors.white.withValues(alpha: 0.88)
                              : _subtitleFromUser && !idle
                              ? Colors.white
                              : Colors.white.withValues(alpha: 0.94),
                          fontSize: showExec ? layout.subtitleFontSize - 3 : (idle ? layout.subtitleFontSize - 3 : layout.subtitleFontSize),
                          fontWeight: FontWeight.w600,
                          height: 1.35,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 思考行：主流交互小字单行滚动，灰字加「思考」标识，
  /// 与下方执行输出/实际文本明显区分。无思考时高度收起，
  /// 字幕区空间不变。
  Widget _buildReasoningLine(_AiLayout layout) {
    final show = _phase == _Phase.thinking && _reasoningLine.isNotEmpty;
    return AnimatedSize(
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
      child: show
          ? Padding(
              padding: const EdgeInsets.only(bottom: 2),
              child: ClipRect(
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 300),
                  switchInCurve: Curves.easeOutCubic,
                  switchOutCurve: Curves.easeInCubic,
                  layoutBuilder: (currentChild, previousChildren) =>
                      Stack(alignment: Alignment.center, children: [...previousChildren, ?currentChild]),
                  transitionBuilder: (child, animation) {
                    final incoming = child.key == ValueKey(_reasoningOrdinal);
                    final offset = Tween<Offset>(begin: Offset(0, incoming ? 1.1 : -1.1), end: Offset.zero).animate(animation);
                    return SlideTransition(
                      position: offset,
                      child: FadeTransition(opacity: animation, child: child),
                    );
                  },
                  child: Row(
                    key: ValueKey(_reasoningOrdinal),
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(Icons.psychology_alt_outlined, size: 13, color: Colors.white.withValues(alpha: 0.45)),
                      const SizedBox(width: 4),
                      Flexible(
                        child: _AutoFitText(
                          _reasoningLine,
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.55),
                            fontSize: 12.5,
                            fontWeight: FontWeight.w400,
                            height: 1.3,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            )
          : const SizedBox.shrink(),
    );
  }

  /// 工具结果卡片：无外层包裹，标题/关闭悬浮一行；订阅源用横向滚动
  /// 卡片展示源信息，其余结果左右滑动大卡展示。整组高度随时间轴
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
                                  : _cards.first.searchRound > 0
                                  ? _t(
                                      '第${_cards.first.searchRound}轮找到 ${_cards.length} 个，点一个播放，或说「播第几个」，没有就说继续',
                                      'Round ${_cards.first.searchRound}: ${_cards.length} results — tap one, or say continue',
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
                              // 手动关闭是唯一主动下屏：关后同组不再
                              // 被兜底推回，重新检索出新组才上屏。
                              onPressed: () => _dismissCards(clearPending: true),
                              icon: Icon(Icons.close_rounded, color: Colors.white.withValues(alpha: 0.6), size: 19),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  if (_cards.isNotEmpty && _cards.first.isSubscription) _buildSubscriptionCards(layout) else _buildResultCards(layout),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// 订阅源候选横向滚动卡片：单行横滑，不再纵向长条占满空间。
  /// 每张标编号（1 起，与语音「第几个」/工具 index 一致），
  /// 只展示仓库作者头像、作者名/仓库名、源名称、源链接。
  /// 没有添加按钮；整卡可点，点击添加后原地更新状态
  /// （添加中/已添加），不消失。
  Widget _buildSubscriptionCards(_AiLayout layout) {
    final cards = _cards.take(5).toList();
    final value = _cardsAnim.value.clamp(0.0, 1.0);
    final cardWidth = layout.veryCompactHeight
        ? 198.0
        : layout.compactHeight
        ? 214.0
        : 234.0;
    final cardHeight = layout.veryCompactHeight
        ? 118.0
        : layout.compactHeight
        ? 130.0
        : 142.0;
    final gap = layout.compactHeight ? 10.0 : 12.0;
    final totalWidth = cards.length * cardWidth + (cards.length - 1) * gap;
    return LayoutBuilder(
      builder: (context, constraints) {
        final fits = totalWidth <= constraints.maxWidth;
        return SizedBox(
          // 上下留白给 hover 上浮与阴影，滚动区不裁切。
          height: cardHeight + 18,
          child: SingleChildScrollView(
            controller: _cardsScrollController,
            scrollDirection: Axis.horizontal,
            physics: fits ? const NeverScrollableScrollPhysics() : const BouncingScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(4, 6, 4, 12),
            child: ConstrainedBox(
              // 内容装得下时居中，装不下时从左横滑。
              constraints: BoxConstraints(minWidth: fits ? constraints.maxWidth - 8 : 0),
              child: Row(
                mainAxisAlignment: fits ? MainAxisAlignment.center : MainAxisAlignment.start,
                children: [
                  for (var i = 0; i < cards.length; i++) ...[
                    if (i > 0) SizedBox(width: gap),
                    Builder(
                      builder: (context) {
                        final start = i * 0.09;
                        final t = Interval(start, start + 0.58, curve: Curves.easeOutBack).transform(value);
                        final tc = t.clamp(0.0, 1.0);
                        final hovered = !_cardsExiting && _hoverCardIndex == i;
                        return Opacity(
                          opacity: tc,
                          child: Transform.translate(
                            offset: Offset((1 - tc) * 28, (1 - tc) * 12),
                            child: Transform.scale(
                              scale: 0.96 + 0.04 * t,
                              child: MouseRegion(
                                onEnter: (_) {
                                  if (!_cardsExiting && _hoverCardIndex != i) {
                                    setState(() => _hoverCardIndex = i);
                                  }
                                },
                                onExit: (_) {
                                  if (_hoverCardIndex == i) setState(() => _hoverCardIndex = null);
                                },
                                child: _buildSubscriptionCard(cards[i], layout, width: cardWidth, height: cardHeight, hovered: hovered),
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
      },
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

  Widget _buildSubscriptionCard(
    AiResultItem item,
    _AiLayout layout, {
    required double width,
    required double height,
    bool hovered = false,
  }) {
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
      builder: (context, lift, child) => Transform.translate(offset: Offset(0, -4 * lift), child: child),
      child: Container(
        width: width,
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
              padding: EdgeInsets.fromLTRB(compact ? 12 : 14, compact ? 10 : 12, compact ? 12 : 14, compact ? 10 : 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      // 编号徽标：从 1 开始，与语音「第几个」一致。
                      Container(
                        constraints: const BoxConstraints(minWidth: 26),
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(color: AppTheme.accent, borderRadius: BorderRadius.circular(999)),
                        child: Text(
                          '${item.index}',
                          style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w800, height: 1.1),
                        ),
                      ),
                      const SizedBox(width: 8),
                      _repoAvatar(item, compact ? 32 : 36),
                      const Spacer(),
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
                  SizedBox(height: compact ? 8 : 10),
                  Text(
                    repoLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: Colors.white, fontSize: compact ? 14.5 : 15.5, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    item.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: Colors.white.withValues(alpha: 0.88), fontSize: 12.5, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    item.tempSourceUrl ?? '',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: Colors.white.withValues(alpha: 0.55), fontSize: 11.5),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 结果卡左右滑动：最多 20 张大卡单行横滑，方便观看；
  /// 装得下时居中，装不下从左滑。入场逐张错峰上浮淡入，
  /// hover 抬升，被点卡高亮，替换退场时其余卡淡出。
  Widget _buildResultCards(_AiLayout layout) {
    final cards = _cards.take(20).toList();
    final value = _cardsAnim.value.clamp(0.0, 1.0);
    final cardWidth = layout.veryCompactHeight
        ? 96.0
        : layout.compactHeight
        ? 112.0
        : layout.wide
        ? 164.0
        : 148.0;
    final coverHeight = layout.veryCompactHeight
        ? 64.0
        : layout.compactHeight
        ? 88.0
        : layout.wide
        ? 196.0
        : 160.0;
    final cardHeight = coverHeight + 76;
    final gap = layout.compactHeight ? 10.0 : 12.0;
    final totalWidth = cards.length * cardWidth + (cards.length - 1) * gap;
    return LayoutBuilder(
      builder: (context, constraints) {
        final fits = totalWidth <= constraints.maxWidth;
        return SizedBox(
          height: cardHeight + 18,
          child: SingleChildScrollView(
            controller: _cardsScrollController,
            scrollDirection: Axis.horizontal,
            physics: fits ? const NeverScrollableScrollPhysics() : const BouncingScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(4, 6, 4, 12),
            child: ConstrainedBox(
              constraints: BoxConstraints(minWidth: fits ? constraints.maxWidth - 8 : 0),
              child: Row(
                mainAxisAlignment: fits ? MainAxisAlignment.center : MainAxisAlignment.start,
                children: [
                  for (var i = 0; i < cards.length; i++) ...[
                    if (i > 0) SizedBox(width: gap),
                    Builder(
                      builder: (context) {
                        final start = (i > 8 ? 8 : i) * 0.05;
                        final t = Interval(start, start + 0.6, curve: Curves.easeOutBack).transform(value);
                        final tc = t.clamp(0.0, 1.0);
                        final selected = cards[i].index == _selectedCardIndex;
                        final hovered = !_cardsExiting && _hoverCardIndex == i;
                        return MouseRegion(
                          onEnter: (_) {
                            if (!_cardsExiting && _hoverCardIndex != i) {
                              setState(() => _hoverCardIndex = i);
                            }
                          },
                          onExit: (_) {
                            if (_hoverCardIndex == i) setState(() => _hoverCardIndex = null);
                          },
                          child: Opacity(
                            opacity: _cardsExiting && !selected ? tc * 0.35 : tc,
                            child: Transform.translate(
                              offset: Offset((1 - tc) * 28, (1 - tc) * 14 - (selected ? 10 * (1 - value) : 0)),
                              child: Transform.scale(
                                scale: (0.94 + 0.06 * t) * (selected ? 1 + 0.08 * (1 - value) : 1),
                                child: _HoverLift(
                                  hovered: hovered,
                                  child: _buildResultCard(
                                    cards[i],
                                    hovered: hovered,
                                    glow: selected ? 1 : 0,
                                    width: cardWidth,
                                    coverHeight: coverHeight,
                                  ),
                                ),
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
      },
    );
  }

  Widget _buildResultCard(AiResultItem item, {bool hovered = false, double glow = 0, double width = 148, double coverHeight = 160}) {
    return Container(
      width: width,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        // 卡片不加透明度，全实色：渐变描边与卡身都是不透明色，
        // 不透出背景，层次靠阴影分。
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
                    height: coverHeight,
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
                            // 图床防盗链：部分图床无 Referer 不出图，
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
                      // 没配语音时输入条常驻，提交后继续打字续聊。
                      if (_speechReady) setState(() => _typing = false);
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
                      if (_speechReady) setState(() => _typing = false);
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

  /// 语音控制坞：键盘 / 大语音按钮（开始·说完）/ 打断·重说或结束对话。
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
                onTap: () => setState(() {
                  _typing = !_typing;
                  if (_typing) _cancelNoSpeechCountdown();
                }),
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
                _sideButton(layout, tooltip: _t('结束对话', 'End conversation'), icon: Icons.mic_off_rounded, danger: true, onTap: _endCall)
              else
                SizedBox(width: layout.sideButtonSize, height: layout.sideButtonSize),
              if (layout.veryCompactHeight && _inCall && _phase != _Phase.idle) ...[
                SizedBox(width: layout.compactHeight ? 20 : 30),
                _sideButton(layout, tooltip: _t('结束对话', 'End conversation'), icon: Icons.mic_off_rounded, danger: true, onTap: _endCall),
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
                  // 「声音有点小」只在电平真波动过（有人出声尝试）
                  // 但峰值太低时提示；没人说话电平是平的，只显示
                  // 倒计时，不误报。倒计时中附带剩余秒数。
                  _heardFluctuation &&
                          _partial.trim().isEmpty &&
                          _listenStartedAt != null &&
                          DateTime.now().difference(_listenStartedAt!).inSeconds >= 2 &&
                          _maxSoundLevel < 2.5
                      ? _noSpeechCounting
                            ? _t(
                                '声音有点小，靠近麦克风再说 · $_noSpeechRemaining 秒后回到悬浮',
                                'Too quiet — move closer to the mic · back in ${_noSpeechRemaining}s',
                              )
                            : _t('声音有点小，靠近麦克风再说', 'Too quiet — move closer to the mic')
                      : _noSpeechCounting
                      ? _t('$_noSpeechRemaining 秒内没说话，自动回到悬浮', 'No speech in ${_noSpeechRemaining}s — back to the floating button')
                      : _t('说完自动发送 · 识别错了点重说', 'Auto-sends when you finish · tap replay if misheard'),
                _Phase.thinking => _t('点打断按钮可以打断', 'Tap the interrupt button to interrupt'),
                _Phase.speaking => _t('点打断按钮可以打断', 'Tap the interrupt button to interrupt'),
                _Phase.idle =>
                  _speechReady ? _t('点语音按钮开始对话', 'Tap the voice button to start talking') : _t('打字告诉我想看什么', 'Type what you want to watch'),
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
              icon: const Icon(Icons.mic_off_rounded, size: 17),
              label: Text(_t('结束对话', 'End conversation')),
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
          ? _t('V仔正在说话，点打断按钮可以打断', 'V仔 is talking — tap the interrupt button')
          : _t('开始语音对话', 'Start voice conversation'),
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
            } else if (!busy) {
              _startCall();
            }
            // busy 时点语音按钮不打断：只能点打断按钮。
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
                listening ? Icons.check_rounded : Icons.graphic_eq_rounded,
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
      // 左 padding 7 与对话页眉一致：关闭图标字形距左边界 15px；
      // 说明文字另加横向 padding 保持原阅读宽度。
      padding: const EdgeInsets.fromLTRB(7, 10, 28, 24),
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
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints.tightFor(width: 40, height: 40),
                    tooltip: _t('关闭', 'Close'),
                    onPressed: () => AiAssistantOverlay.instance.minimize(),
                    icon: const Icon(Icons.close_rounded, color: Colors.white),
                  ),
                ),
                Center(
                  child: _heroMascot(AiMascot(key: AiHomePage.mascotKey, state: AiMascotState.idle, size: mascotSize)),
                ),
                const SizedBox(height: 14),
                Center(
                  child: Text(
                    _t('先给我配一把钥匙', 'One key to wake me up'),
                    style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w700),
                  ),
                ),
                const SizedBox(height: 10),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 21),
                  child: Text(
                    _t(
                      '填入 AI 服务商的 API Key（也可以顺手填 Tavily Key 让推荐更准），我就能帮你找片、播片啦。',
                      'Add your AI provider API key (a Tavily key helps recommendations too), and I can find and play shows for you.',
                    ),
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.white.withValues(alpha: 0.7), fontSize: 14.5, height: 1.55),
                  ),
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
