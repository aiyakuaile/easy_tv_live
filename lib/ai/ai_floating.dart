import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../util/app_theme.dart';
import '../util/env_util.dart';
import 'ai_config.dart';
import 'ai_home_page.dart';
import 'ai_mascot.dart';
import 'ai_overlay_controller.dart';
import 'ai_wake_word.dart';

/// 跟踪根 Navigator 当前最上层路由：对话展开时把返回拦截
/// （PopEntry）注册到这条路由上，见 [_AiFloatingOverlayState]。
/// 对话本身不进路由栈，只借当前路由接系统返回键。
class AiOverlayRouteObserver extends RouteObserver<ModalRoute<dynamic>> with ChangeNotifier {
  AiOverlayRouteObserver._();
  static final AiOverlayRouteObserver instance = AiOverlayRouteObserver._();

  final List<ModalRoute<dynamic>> _stack = [];

  ModalRoute<dynamic>? get topRoute => _stack.isEmpty ? null : _stack.last;

  void _changed() => notifyListeners();

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didPush(route, previousRoute);
    if (route is ModalRoute<dynamic>) {
      _stack.remove(route);
      _stack.add(route);
      _changed();
    }
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didPop(route, previousRoute);
    if (_stack.remove(route)) _changed();
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didRemove(route, previousRoute);
    if (_stack.remove(route)) _changed();
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    super.didReplace(newRoute: newRoute, oldRoute: oldRoute);
    final index = oldRoute is ModalRoute<dynamic> ? _stack.indexOf(oldRoute) : -1;
    if (index >= 0 && newRoute is ModalRoute<dynamic>) {
      _stack[index] = newRoute;
      _changed();
    } else if (newRoute is ModalRoute<dynamic>) {
      _stack.add(newRoute);
      _changed();
    }
  }
}

/// V仔全局层（非 TV）：挂在 MaterialApp builder 的 Navigator 之上，
/// 是所有层级的最上面。两种形态由 [AiAssistantOverlay] 切换：
/// - 对话中：全屏 overlay 铺满屏幕展示对话，**不进路由栈**，
///   路由跳转（播放/详情/设置）不会把对话压到底下；工具导航
///   后自动缩成小悬浮按钮让目标页露出，对话页保活不销毁。
/// - 非对话：显示悬浮窗开关开时是可拖动的 GrokBot 小按钮，
///   无人招呼数秒吸附边缘收成小条；点击/唤醒词完整展开对话。
/// - 开启语音唤醒开关开时前台常听「你好V仔」，命中展开对话
///   自动聆听；对话期唤醒逻辑暂停（与 ASR 共用一条 PCM 流，
///   不抢麦），缩回小按钮后恢复常听。
class AiFloatingOverlay extends StatefulWidget {
  final Widget child;
  const AiFloatingOverlay({super.key, required this.child});

  @override
  State<AiFloatingOverlay> createState() => _AiFloatingOverlayState();
}

class _AiFloatingOverlayState extends State<AiFloatingOverlay> with TickerProviderStateMixin implements PopEntry<void> {
  AiConfig _config = AiConfig.loadSync();
  bool _docked = false;
  bool _dragging = false;
  Offset? _pos; // 左上角位置，null 用默认右下
  bool _dockLeft = false;
  Timer? _dockTimer;
  Timer? _wakeResumeTimer;

  /// 吸附小条视觉宽度；命中区另行放大，见 _buildFloatingButton。
  static const _barWidth = 16.0;
  static const _barHitWidth = 48.0;
  static const _barHitMinHeight = 80.0;

  /// 返回拦截第二道：系统返回已由 AiAssistantOverlay.didPopRoute
  /// 前置消费（先收悬浮窗）；这里借顶层路由的 PopEntry 兜
  /// maybePop 等程序化返回，canPop=false 挡住底层路由被弹。
  /// 对话在 Navigator 之上、不在路由栈里，没有 ModalRoute
  /// 祖先，BackButtonListener/PopScope 都用不了（前者要求祖先有
  /// Router，本应用是 Navigator，点击展开即报 route 错误）。
  /// 改把 PopEntry 注册到根 Navigator 当前最上层路由：对话展开时
  /// canPop=false，系统返回先落到这里收对话，不弹底层页面；
  /// 缩回即注销，底层页面返回恢复原样。
  @override
  final ValueNotifier<bool> canPopNotifier = ValueNotifier<bool>(false);
  ModalRoute<dynamic>? _popRoute;
  bool _backHandling = false;

  /// 对话页自带 Overlay：它在 Navigator 之外，没有 Overlay 祖先，
  /// 页内 Tooltip/TextField 选区工具栏会报 No Overlay found。
  /// entry 只建一次，缩回再展开状态保活。
  late final OverlayEntry _dialogueEntry = OverlayEntry(builder: (_) => const AiHomePage());

  /// 悬浮按钮大小（设置可调，最小 64 即原大小）。
  double get _botSize => _config.floatingSize.clamp(AiConfig.minFloatingSize, AiConfig.maxFloatingSize);
  double get _barHeight => _botSize * 0.875;

  /// 开启动画：关→开时先屏幕中间大 V仔弹出停留，再飞回边缘
  /// 悬浮位缩小落位。控制器 1.7s 分三段（弹出/停留/飞回）。
  late final AnimationController _intro = AnimationController(vsync: this, duration: const Duration(milliseconds: 1700));
  bool get _introPlaying => _intro.isAnimating;

  /// 悬浮→全屏 Hero 共享元素转场：悬浮 bot 与对话页舞台吉祥物
  /// 是同一个元素，位置/尺寸连续插值飞过去，落点交接显形；
  /// 对话页背景延迟揭开、页内吉祥物飞行期隐藏，否则两个同色
  /// bot 叠在一起只看得见页面大小变化，看不见 bot 在飞。
  /// 缩回时反向：页内吉祥物先隐形，bot 本体飞回悬浮位。
  late final AnimationController _expand = AnimationController(vsync: this, duration: const Duration(milliseconds: 860));

  /// 转场起点矩形（展开瞬间悬浮按钮/小条所在位置）。
  Rect _expandFrom = Rect.zero;

  /// 舞台吉祥物落点矩形（实测对话页布局，见 _measureStageRect）。
  Rect? _stageRect;

  /// 本次转场是否有飞行 bot（悬浮开关开且未减弱动画）。
  bool _heroTransition = false;

  AiAssistantOverlay get _overlay => AiAssistantOverlay.instance;

  @override
  void initState() {
    super.initState();
    AiConfig.settingsRevision.addListener(_onSettingsChanged);
    _overlay.addListener(_onOverlayChanged);
    _overlay.taskRunning.addListener(_syncWake);
    AiOverlayRouteObserver.instance.addListener(_syncPopEntry);
    _syncPopEntry();
    AiWakeWord.instance.onWake = _onWake;
    _intro.addStatusListener((status) {
      if (status == AnimationStatus.completed && mounted) {
        setState(() {});
        _armDockTimer();
      }
    });
    // 转场收尾要重建：收回完成才把悬浮按钮放出来，展开完成
    // 才解除对话层的手势屏蔽。
    _expand.addStatusListener((status) {
      if (status == AnimationStatus.completed || status == AnimationStatus.dismissed) {
        _overlay.heroInFlight.value = false;
      }
      if (mounted) setState(() {});
    });
    // Hero 交接点：展开到 86% 页内吉祥物显形、飞行 bot 淡出；
    // 缩回一开始页内吉祥物隐形，飞行 bot 在原位接管。
    _expand.addListener(() {
      if (!_heroTransition) return;
      _overlay.heroInFlight.value = _overlay.isOpen ? _expand.value < 0.86 : _expand.value > 0.02;
    });
    _syncWake(immediate: true);
    _armDockTimer();
  }

  @override
  void dispose() {
    AiConfig.settingsRevision.removeListener(_onSettingsChanged);
    _overlay.removeListener(_onOverlayChanged);
    _overlay.taskRunning.removeListener(_syncWake);
    AiOverlayRouteObserver.instance.removeListener(_syncPopEntry);
    _popRoute?.unregisterPopEntry(this);
    _popRoute = null;
    canPopNotifier.dispose();
    if (_dialogueEntry.mounted) _dialogueEntry.remove();
    _dialogueEntry.dispose();
    _dockTimer?.cancel();
    _wakeResumeTimer?.cancel();
    _intro.dispose();
    _expand.dispose();
    super.dispose();
  }

  void _onSettingsChanged() {
    if (!mounted) return;
    final wasEnabled = _config.floatingEnabled;
    setState(() {
      _config = AiConfig.loadSync();
      _docked = false;
    });
    // 刚开启：先屏幕中间大 V仔，再动画飞回边缘悬浮位。
    if (!wasEnabled && _config.floatingEnabled && !_overlay.isOpen) {
      _dockTimer?.cancel();
      _intro.forward(from: 0);
    }
    _syncWake();
    _armDockTimer();
  }

  /// 悬浮按钮当前矩形（转场起点/终点）：吸附时是贴边小条，
  /// 完整形态是 bot 本体；位置口径与 _buildFloatingButton 一致。
  Rect _buttonRect(Size size, {required bool docked}) {
    final pos = _pos ?? Offset(size.width - _botSize - 16, size.height - _botSize - 110);
    final clamped = Offset(pos.dx.clamp(0, size.width - _botSize), pos.dy.clamp(40, size.height - _botSize - 20));
    if (!docked) return Rect.fromLTWH(clamped.dx, clamped.dy, _botSize, _botSize);
    return Rect.fromLTWH(_dockLeft ? 0 : size.width - _barWidth, clamped.dy, _barWidth, _barHeight);
  }

  /// 对话层窗口当前矩形：Hero 转场时延迟扩散，先让 bot 单独
  /// 飞一段，背景再从按钮位置长出来铺满。
  Rect _windowRect(Size size) {
    final from = _expandFrom == Rect.zero
        ? Rect.fromCenter(center: Offset(size.width / 2, size.height / 2), width: _botSize, height: _botSize)
        : _expandFrom;
    final raw = _heroTransition ? ((_expand.value - 0.30) / 0.70).clamp(0.0, 1.0) : _expand.value;
    return Rect.lerp(from, Offset.zero & size, Curves.easeInOutCubic.transform(raw))!;
  }

  /// 实测舞台吉祥物落点。对话层窗口 Positioned 在 rect 处，
  /// 页内 Transform 又平移 -rect.topLeft，两者正好抵消，
  /// localToGlobal 本身就是吉祥物全屏时的真实位置，不能再加
  /// 窗口偏移——展开时窗口还在按钮处，加了会把落点推出屏幕
  /// 外（bot 飞向错误位置、与页内吉祥物对不上，没有共享
  /// 过渡感）；缩回时窗口全屏偏移为零，加不加都对，所以
  /// 只有展开方向坏、返回方向正常。
  void _measureStageRect() {
    final ctx = AiHomePage.mascotKey.currentContext;
    final box = ctx?.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return;
    _stageRect = box.localToGlobal(Offset.zero) & box.size;
  }

  void _onOverlayChanged() {
    if (!mounted) return;
    _syncPopEntry();
    // 转场从按钮当前位置扩散；缩回时按钮以完整形态重现，
    // 终点取完整 bot 矩形（吸附小条展开进来也收回完整形态）。
    final size = MediaQuery.sizeOf(context);
    _expandFrom = _buttonRect(size, docked: _overlay.isOpen && _docked);
    _heroTransition = _config.floatingEnabled && !MediaQuery.disableAnimationsOf(context);
    if (_heroTransition) {
      // 缩回时对话页已构建可直接实测；展开首帧后页内布局就绪
      // 再测一次，飞行途中落点自动校正到舞台吉祥物真实位置。
      _measureStageRect();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _measureStageRect();
      });
      _overlay.heroInFlight.value = true;
    } else {
      _overlay.heroInFlight.value = false;
    }
    if (MediaQuery.disableAnimationsOf(context)) {
      _expand.value = _overlay.isOpen ? 1 : 0;
    } else if (_overlay.isOpen) {
      unawaited(_expand.forward());
    } else {
      unawaited(_expand.reverse());
    }
    setState(() {
      if (!_overlay.isOpen) _docked = false;
    });
    if (_overlay.isOpen) _dockTimer?.cancel();
    // 麦克状态机单一入口：展开同步暂停唤醒，缩回延迟恢复。
    _syncWake();
    if (!_overlay.isOpen) _armDockTimer();
  }

  /// 对话展开时把返回拦截注册到当前最上层路由，缩回注销；
  /// 对话开着时底层路由变化（工具导航先缩回，一般不会）也跟随迁移。
  void _syncPopEntry() {
    final target = _overlay.isOpen ? AiOverlayRouteObserver.instance.topRoute : null;
    if (_popRoute == target) return;
    _popRoute?.unregisterPopEntry(this);
    _popRoute = target;
    _popRoute?.registerPopEntry(this);
  }

  @override
  void onPopInvoked(bool didPop) {}

  @override
  void onPopInvokedWithResult(bool didPop, void result) {
    if (didPop || !_overlay.isOpen || _backHandling) return;
    _backHandling = true;
    // 回调在路由遍历 PopEntry 集合时触发，同步注销自己会并发修改
    // 集合报错；延到帧后处理：子浮层开着先关它，否则收成小按钮。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _backHandling = false;
      if (!mounted || !_overlay.isOpen) return;
      _overlay.handleBack();
    });
  }

  /// 唤醒麦克状态机单一决策入口（设置变化/展开/缩回都走这里，
  /// 不再各处分别 pause/resume/start 互相覆盖）：
  /// - 没显示 V仔或唤醒开关关：停唤醒，退总线订阅；
  /// - 对话展开：同步暂停唤醒（意图位立刻生效，包括 start
  ///   在途的唤醒），采集不断供 ASR/VAD 同一条 PCM 流；
  /// - 缩回悬浮：延迟 600ms 再恢复常听——对话页取消聆听
  ///   会话与 TTS 尾音还没散就恢复，会把尾音当唤醒词
  ///   立刻重新展开抢话；延迟期间再展开则取消恢复。
  /// - 悬浮期间 AI 任务还在后台执行（含播报）：唤醒常听
  ///   继续暂停，不被播报声误触发展开，点悬浮按钮展开
  ///   不受影响；任务结束经 taskRunning 通知再恢复常听。
  void _syncWake({bool immediate = false}) {
    _wakeResumeTimer?.cancel();
    _wakeResumeTimer = null;
    if (EnvUtil.isTV()) return;
    // 入口只能从悬浮窗进：没显示 V仔时唤醒也不开对话。
    if (!_config.floatingEnabled || !_config.wakeEnabled) {
      unawaited(AiWakeWord.instance.stop());
      return;
    }
    if (_overlay.isOpen || _overlay.taskRunning.value) {
      AiWakeWord.instance.pause();
      return;
    }
    void resume() {
      // 延迟到期复查最新状态：期间可能已展开/关开关。
      _config = AiConfig.loadSync();
      if (!_config.floatingEnabled || !_config.wakeEnabled || _overlay.isOpen || _overlay.taskRunning.value) {
        _syncWake();
        return;
      }
      AiWakeWord.instance.resume();
      unawaited(AiWakeWord.instance.start());
    }

    if (immediate) {
      resume();
    } else {
      _wakeResumeTimer = Timer(const Duration(milliseconds: 600), resume);
    }
  }

  void _armDockTimer() {
    _dockTimer?.cancel();
    if (!_config.floatingEnabled || _overlay.isOpen) return;
    _dockTimer = Timer(const Duration(seconds: 4), () {
      if (mounted && !_overlay.isOpen && !_dragging) setState(() => _docked = true);
    });
  }

  void _onWake() {
    // 命中先暂停再展开：展开转场期间唤醒不处理帧，
    // 不会被用户紧接着的话/TTS 重复命中抢对话。
    AiWakeWord.instance.pause();
    _overlay.show(autoStartCall: true);
  }

  void _openFromButton() {
    // 直接展开：转场本身从小条/bot 当前位置扩散到全屏，
    // 不再先滑出完整 bot 等 380ms 才硬切全屏。展开后延时
    // 自动启动监听（对话页等转场落稳再开麦，见 AiHomePage）。
    _overlay.show(autoStartCall: true);
  }

  @override
  Widget build(BuildContext context) {
    if (EnvUtil.isTV()) return widget.child;
    final open = _overlay.isOpen;
    return Stack(
      children: [
        widget.child,
        // 对话层：Navigator 之上全屏铺满，不进路由栈。缩下去时
        // 只透明+不接手势，页面保活（历史/卡片/播报都还在）。
        if (_overlay.isBuilt) _buildDialogueLayer(context, open),
        // 转场中的飞行 bot：从按钮位置放大飞向舞台中央淡出，
        // 与对话层扩散同步，视觉上是 bot 本体长成全屏对话。
        if (_heroTransition && _expand.isAnimating) _buildFlyingBot(context),
        // 收回转场播完（_expand 归零）才放出悬浮按钮，避免与
        // 飞行 bot 重叠闪现。
        if (!open && _config.floatingEnabled && !_introPlaying && _expand.value == 0) _buildFloatingButton(context),
        if (!open && _config.floatingEnabled && _introPlaying) _buildIntro(context),
      ],
    );
  }

  /// 对话层转场：圆角窗口从悬浮按钮矩形扩散到全屏。窗口内
  /// 对话页始终按全屏尺寸布局（Transform 抵消窗口偏移），
  /// 内容不随窗口缩放重排，只是被逐渐揭开；圆角随扩散收直，
  /// 透明度略滞后于窗口扩散，背景先长出来再显形。
  Widget _buildDialogueLayer(BuildContext context, bool open) {
    final size = MediaQuery.sizeOf(context);
    return AnimatedBuilder(
      animation: _expand,
      builder: (context, _) {
        final rect = _windowRect(size);
        final t = (rect.width / size.width).clamp(0.0, 1.0);
        final radius = (1 - t) * _botSize / 2;
        // Hero 转场背景晚显形：bot 先单独飞，页面再淡入揭开。
        final opacity = _heroTransition
            ? Curves.easeOut.transform(((_expand.value - 0.42) / 0.48).clamp(0.0, 1.0))
            : Curves.easeOut.transform(((_expand.value - 0.12) / 0.88).clamp(0.0, 1.0));
        return Positioned.fromRect(
          rect: rect,
          child: IgnorePointer(
            // 转场未播完不接手势，防扩散途中误触对话控件。
            ignoring: !open || _expand.value < 1,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(radius),
              child: Opacity(
                opacity: opacity,
                child: OverflowBox(
                  alignment: Alignment.topLeft,
                  minWidth: size.width,
                  maxWidth: size.width,
                  minHeight: size.height,
                  maxHeight: size.height,
                  child: Transform.translate(
                    offset: Offset(-rect.left, -rect.top),
                    // 返回拦截走注册到当前路由的 PopEntry（见
                    // _syncPopEntry），不在这里包 BackButtonListener：
                    // 它要求祖先有 Router，本应用只有 Navigator，
                    // 点击展开构建对话页时即报 route 错误。
                    child: Overlay(initialEntries: [_dialogueEntry]),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// Hero 飞行 bot：与对话页舞台吉祥物同一元素，中心与尺寸
  /// 从悬浮位连续插值到实测落点，带上弧、倾斜与光晕，飞行
  /// 轨迹可感知；落点与页内吉祥物同位同尺寸交叉淡入交接。
  /// 缩回时同一时间轴反向，bot 从舞台飞回悬浮位。
  Widget _buildFlyingBot(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return AnimatedBuilder(
      animation: _expand,
      builder: (context, _) {
        final from = _expandFrom == Rect.zero
            ? Rect.fromCenter(center: Offset(size.width / 2, size.height / 2), width: _botSize, height: _botSize)
            : _expandFrom;
        // 吸附小条展开：bot 从小条里长出来，起始尺寸取小条高。
        final startSize = math.min(_botSize, math.max(from.width, from.height));
        final stage =
            _stageRect ??
            Rect.fromCenter(
              center: Offset(size.width / 2, size.height * 0.38),
              width: math.min(200.0, size.width * 0.44),
              height: math.min(200.0, size.width * 0.44),
            );
        // 飞行占转场前 78%（约 670ms），落点停稳后才交接。
        final fly = Curves.easeInOutCubic.transform((_expand.value / 0.78).clamp(0.0, 1.0));
        final center = Offset.lerp(from.center, stage.center, fly)!;
        final arc = -math.sin(fly * math.pi) * 56;
        final bulge = 1 + 0.07 * math.sin(fly * math.pi);
        final botSize = (startSize + (stage.width - startSize) * fly) * bulge;
        final direction = (stage.center.dx - from.center.dx).sign;
        final tilt = -0.16 * math.sin(fly * math.pi) * (direction == 0 ? 1 : direction);
        // 展开末段淡出交给页内吉祥物；缩回初段反向淡入接管。
        final opacity = ((1 - _expand.value) / 0.12).clamp(0.0, 1.0);
        return Positioned(
          left: center.dx - botSize / 2,
          top: center.dy - botSize / 2 + arc,
          child: IgnorePointer(
            child: Opacity(
              opacity: opacity,
              child: Transform.rotate(
                angle: tilt,
                child: Container(
                  width: botSize,
                  height: botSize,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    boxShadow: [
                      BoxShadow(
                        color: AppTheme.accent.withValues(alpha: 0.18 + 0.30 * math.sin(fly * math.pi)),
                        blurRadius: 36,
                        spreadRadius: 2,
                      ),
                    ],
                  ),
                  child: AiMascot(state: AiMascotState.happy, size: botSize),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildFloatingButton(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final pos = _pos ?? Offset(size.width - _botSize - 16, size.height - _botSize - 110);
    final clamped = Offset(pos.dx.clamp(0, size.width - _botSize), pos.dy.clamp(40, size.height - _botSize - 20));
    // 吸附小条：视觉只露 16px 主题色小条贴边缘，命中区向内
    // 放大到 48 宽、至少 80 高（透明），贴边也好点；视觉小条
    // 在命中区内靠边缘对齐、纵向居中，位置观感不变。
    final hitWidth = _docked ? _barHitWidth : _botSize;
    final hitHeight = _docked ? math.max(_barHeight, _barHitMinHeight) : _botSize;
    final visualHeight = _docked ? _barHeight : _botSize;
    final dockedLeft = _dockLeft ? 0.0 : size.width - hitWidth;
    final top = math.min(math.max(0.0, clamped.dy - (hitHeight - visualHeight) / 2), math.max(0.0, size.height - hitHeight));
    return AnimatedPositioned(
      duration: _dragging ? Duration.zero : const Duration(milliseconds: 380),
      curve: Curves.easeOutBack,
      left: _docked ? dockedLeft : clamped.dx,
      top: top,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _openFromButton,
        onPanStart: (_) {
          _dragging = true;
          _dockTimer?.cancel();
          if (_docked) setState(() => _docked = false);
        },
        onPanUpdate: (d) {
          setState(() => _pos = clamped + d.delta);
        },
        onPanEnd: (_) {
          _dragging = false;
          // 松手吸附最近的左右边缘，短暂停留完整形态再收小条。
          final current = _pos ?? clamped;
          _dockLeft = current.dx + _botSize / 2 < size.width / 2;
          setState(() {
            _pos = Offset(_dockLeft ? 8 : size.width - _botSize - 8, current.dy);
          });
          _armDockTimer();
        },
        child: Semantics(
          button: true,
          label: 'V仔',
          child: SizedBox(
            width: hitWidth,
            height: hitHeight,
            child: Align(
              alignment: _docked ? (_dockLeft ? Alignment.centerLeft : Alignment.centerRight) : Alignment.center,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 380),
                // 不能用 easeOutBack：它会过冲到 t≈1.1，decoration
                // 插值把 boxShadow blurRadius 从 10 往 0 插过头成
                // 负数，触发 Shadow blurRadius 非负断言。位置的
                // AnimatedPositioned 仍保留 easeOutBack 弹性。
                curve: Curves.easeOutCubic,
                width: _docked ? _barWidth : _botSize,
                height: _docked ? _barHeight : _botSize,
                decoration: BoxDecoration(
                  color: _docked ? AppTheme.accent : Colors.transparent,
                  borderRadius: BorderRadius.horizontal(
                    left: Radius.circular(_dockLeft ? 0 : 14),
                    right: Radius.circular(_dockLeft ? 14 : 0),
                  ),
                  boxShadow: _docked ? [BoxShadow(color: AppTheme.accent.withValues(alpha: 0.45), blurRadius: 10)] : null,
                ),
                child: _docked
                    ? const Center(child: Icon(Icons.auto_awesome, size: 11, color: Colors.white))
                    : AiMascot(state: AiMascotState.idle, size: _botSize),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 开启动画层：中间大 V仔弹性弹出（光晕扩散+名字浮现）停留，
  /// 然后沿弧线飞向边缘悬浮位并缩小，落位后交给悬浮按钮。
  Widget _buildIntro(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final bigSize = math.min(220.0, size.width * 0.45);
    final target = _pos ?? Offset(size.width - _botSize - 16, size.height - _botSize - 110);
    final center = Offset(size.width / 2 - bigSize / 2, size.height / 2 - bigSize / 2 - 30);
    return AnimatedBuilder(
      animation: _intro,
      builder: (context, _) {
        final t = _intro.value;
        // 弹出 0~0.22（弹性），停留到 0.55，飞回 0.55~1。
        final pop = Curves.elasticOut.transform((t / 0.22).clamp(0.0, 1.0));
        final fly = Curves.easeInOutCubic.transform(((t - 0.55) / 0.45).clamp(0.0, 1.0));
        final currentSize = bigSize + (_botSize - bigSize) * fly;
        final base = Offset.lerp(center, target, fly)!;
        // 飞回带一点上弧，不走死直线。
        final arc = -math.sin(fly * math.pi) * 36;
        final labelOpacity = ((t - 0.12) / 0.15).clamp(0.0, 1.0) * (1 - fly);
        return Positioned(
          left: base.dx,
          top: base.dy + arc,
          child: IgnorePointer(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: currentSize,
                  height: currentSize,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    boxShadow: [
                      BoxShadow(
                        // pop 是 elasticOut，会过冲 >1；alpha/blur/spread
                        // 全部 clamp 到合法非负区间，防 Shadow 断言。
                        color: AppTheme.accent.withValues(alpha: (0.35 * pop * (1 - fly)).clamp(0.0, 1.0)),
                        blurRadius: math.max(0.0, 48 * pop),
                        spreadRadius: math.max(0.0, 6 * pop),
                      ),
                    ],
                  ),
                  child: Transform.scale(
                    scale: 0.5 + 0.5 * pop,
                    child: AiMascot(state: AiMascotState.happy, size: currentSize),
                  ),
                ),
                const SizedBox(height: 10),
                Opacity(
                  opacity: labelOpacity,
                  child: const Text(
                    'V仔',
                    style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: Colors.white),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
