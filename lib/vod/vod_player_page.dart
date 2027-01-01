import 'dart:async';

import '../widget/app_focusable.dart';
import '../widget/icon_label.dart';

import 'package:dpad/dpad.dart';
import 'package:flutter/services.dart';
import 'package:flutter_volume_controller/flutter_volume_controller.dart';
import 'package:material_ui/material_ui.dart';
import 'package:screen_brightness/screen_brightness.dart';
import 'package:sp_util/sp_util.dart';
import 'package:video_player/video_player.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:window_manager/window_manager.dart';

import '../ai/ai_overlay_controller.dart';
import '../ai/ai_playback_bus.dart';
import '../generated/l10n.dart';
import '../plugin/plugin_models.dart';
import '../plugin/plugin_service.dart' show VodSourceSession, sniffPageStream;
import '../plugin/plugin_store.dart';
import '../util/env_util.dart';
import '../util/http_error.dart';
import '../util/log_util.dart';
import '../util/app_theme.dart';
import '../util/player_kernel_util.dart';
import '../util/system_ui_util.dart';
import '../widget/live_glass.dart';
import '../widget/video_hold_bg.dart';
import 'media_proxy.dart';
import 'playback_history.dart';
import 'vod_layout.dart';

/// 播放页独立面板：选集、倍速、线路各自打开，不再合并。
enum _PanelKind { episodes, speed, server }

/// 影视独立播放页：与现有直播播放逻辑完全分开。
/// 点播显示进度条（带缓冲段），遥控器左右快退/快进（长按步进加大）、
/// 确认暂停/继续、方向键移动焦点、菜单键呼出选集面板、数字键选集；
/// 选集与倍速是控制条上两个独立按钮，各自打开对应面板；
/// 直播不显示进度条，左右切换线路。
/// 手机触摸（横竖屏统一）：单击显隐控制条、双击暂停/继续、
/// 左右滑调进度、长按倍速；横屏另有左侧上下滑调亮度、右侧上下滑调音量。
/// 安卓 TV 不启用触摸手势，只走遥控。
class VodPlayerPage extends StatefulWidget {
  final String title;

  /// 选集列表（点播）或单条（直播频道）。
  final List<VodEpisode> episodes;
  final int initialIndex;

  /// 按集/频道解析播放信息（切集、切线路时调用）。
  /// [refresh] 为流地址过期后的重新解析（reason:"refresh"）。
  final Future<VodPlayback> Function(int index, String? serverId, {bool refresh}) resolve;

  /// 解析所用的源会话（保活用）：播放页存活期间 retain，
  /// 旋转/切源释放首页会话也不会让切集解析报「插件已卸载」。
  final VodSourceSession? session;
  final bool isLive;

  /// 本片所属影视订阅地址：播放时设为使用中，直播首页随之
  /// 切到影视首页。为空时按源 id 反查本地订阅。
  final String subscriptionUrl;

  /// 切集（含自动下一集）时回调，详情页据此高亮当前集。
  final ValueChanged<int>? onEpisodeChanged;

  /// 断点续播起始位置，只作用于打开时的第一集；为空从头播。
  final Duration? startPosition;

  /// 作品上下文，传入后播放中定期/退出时写续播记录；直播不传。
  final PlaybackHistoryContext? historyContext;

  const VodPlayerPage({
    super.key,
    required this.title,
    required this.episodes,
    required this.initialIndex,
    required this.resolve,
    this.session,
    this.isLive = false,
    this.subscriptionUrl = '',
    this.onEpisodeChanged,
    this.startPosition,
    this.historyContext,
  });

  @override
  State<VodPlayerPage> createState() => _VodPlayerPageState();
}

class _VodPlayerPageState extends State<VodPlayerPage> with SingleTickerProviderStateMixin {
  /// 全局只允许一个影视播放页真正播放。新播放页叠上来时（AI 播放中
  /// 换片、连点重复触发）由新页接管：旧页立即停声存进度并从路由栈
  /// 移除，避免两个页面同时出声、退出一层后后台还在播。旧逻辑是新页
  /// 直接自退，播放中让 AI 换新影片就永远切不过去。
  static Object? _activePageToken;
  static _VodPlayerPageState? _activePage;

  final Object _pageToken = Object();
  bool _ownsPlayback = false;

  /// 本页路由，接管时移除旧页路由用（initState 时还拿不到）。
  Route<dynamic>? _route;
  bool _stopped = false;
  VideoPlayerController? _controller;
  final Map<VideoPlayerController, VoidCallback> _controllerListeners = {};
  final Set<VideoPlayerController> _retiredControllers = {};
  Future<void> _startChain = Future.value();
  int _index = 0;
  int _generation = 0;
  bool _loading = true;
  String? _error;

  /// 播放中缓冲的进度条无限循环动画（扫光段在轨道内循环）。
  /// 只在缓冲且控制层展示时 repeat，缓冲结束/控制层隐藏即停，
  /// 不盖雪花、不放转圈——影视缓冲时 UI 层本来就展示，
  /// 提示落在进度条本身。
  late final AnimationController _bufferingAnim = AnimationController(vsync: this, duration: const Duration(milliseconds: 1400));
  bool _showControls = true;
  Timer? _hideTimer;

  /// 缓冲/加载时控制层常显（pinned，TV 暂停亦然）；恢复正常
  /// 播放后由此标记触发重新安排 4 秒自动隐藏。
  bool _controlsPinned = false;

  /// TV 高亮瞬移标记：焦点从全屏视频面（highlight none，但 dpad
  /// 仍以全屏矩形为锚点）落到控件时，飞移会从大框突然缩到按钮，
  /// 观感突兀。置 true 的那一帧高亮 duration 为零、直接出现在
  /// 目标控件，落焦后下一帧恢复正常飞移（控件间移动仍滑动）。
  bool _snapHighlight = false;
  List<({String id, String label})> _servers = const [];
  String? _serverId;
  final FocusNode _videoNode = FocusNode();

  /// 控制条按钮的遥控焦点节点（按按钮 id 复用，跨重建稳定）。
  /// 顶/底两行焦点顺序在构建控制条时登记，方向键按登记顺序移动，
  /// 不靠几何推测，避免全屏视频面抢走焦点。
  final Map<String, FocusNode> _controlNodes = {};

  /// TV 进度条焦点节点：左/右 seek，上/下在顶栏与底栏间移动。
  final FocusNode _progressNode = FocusNode(debugLabel: 'vod-progress');

  /// TV 毛玻璃面板（选集/倍速/线路）条目焦点节点，按条目 id 复用，
  /// 打开面板时显式聚焦当前集/当前倍速，不靠 autofocus 猜时机。
  final Map<String, FocusNode> _panelNodes = {};

  /// 选集面板条目定位键：非 TV 不建焦点节点，靠 GlobalKey 滚动定位当前集。
  final Map<String, GlobalKey> _panelKeys = {};

  /// 选集展示排序（正序/倒序），只影响面板展示顺序，不影响播放顺序。
  bool _episodeDescending = false;

  /// TV 报错层按钮焦点节点（重试/返回）：报错出现即显式聚焦重试，
  /// 不靠 autofocus——视频面已持有焦点时 autofocus 不会抢焦，
  /// 遥控方向键会被视频面吞掉，按钮永远聚焦不到。
  final List<FocusNode> _errorNodes = [FocusNode(debugLabel: 'vod-error-retry'), FocusNode(debugLabel: 'vod-error-back')];
  final ScrollController _panelScrollController = ScrollController();
  List<FocusNode> _topFocusOrder = const [];
  List<FocusNode> _bottomFocusOrder = const [];

  /// 当前落在控制条按钮上的焦点数；大于 0 时控制条不自动隐藏。
  int _controlsFocusCount = 0;
  VodStream? _currentStream;

  /// 本次解析的备选线路队列（首选之外的 media/external/page 流，
  /// 按 streams 顺序）与已试地址：起播失败时逐条自动换线，
  /// page 线先内置嗅探转直链，全部试完才报错。
  List<VodStream> _fallbackStreams = [];
  final Set<String> _triedStreamUrls = {};

  /// _onValue 报错触发的换线进行中（嗅探 page 线要等网络），
  /// 期间重复的错误回调直接忽略，不重复弹出备选线路。
  bool _switchingFallback = false;

  /// 已处理完播的代次，防止 isCompleted 反复触发自动切集。
  int _completedGeneration = -1;

  /// 最后一集播完，停住并提示。
  bool _ended = false;
  bool _usingFvp = false;

  /// 手机全屏（强制横屏 + 沉浸式）。和直播手机端同一套规则：
  /// 竖屏点全屏锁横屏并隐藏系统栏，横屏点退出回竖屏并恢复系统栏，
  /// 离开播放页恢复自动方向。安卓 TV 本来就是全屏，不显示按钮。
  bool _fullscreen = false;
  bool _fullscreenPortrait = false;
  bool get _showFullscreenButton => EnvUtil.isMobile && !EnvUtil.isTV();

  /// 桌面端窗口全屏（window_manager）：与手机锁横屏是两套机制，
  /// 图标跟随窗口真实状态，系统快捷键进出全屏也经监听同步。
  /// [_enteredWindowFullscreen] 只记本页按钮进入的全屏，离开播放页
  /// 时恢复窗口；进播放页前已全屏的窗口不被本页退出。
  Window? _desktopWindow;
  ListenerId? _desktopWindowListenerId;
  bool _windowFullscreen = false;
  bool _enteredWindowFullscreen = false;
  bool get _isDesktop => !EnvUtil.isMobile;
  bool get _showDesktopFullscreenButton => _isDesktop && _desktopWindow != null;
  bool _errorRetried = false;

  /// 当前流过期时间（毫秒 epoch，0 未声明）与到期刷新定时器。
  /// 到期自动带 reason:"refresh" 重解析换新链并续播当前位置；
  /// 暂停中到期先记 pending，恢复播放时再刷新，不打断暂停画面。
  int _streamExpiresAt = 0;
  Timer? _expiryTimer;
  bool _expiryPending = false;
  bool _refreshingStream = false;
  DateTime? _lastStreamRefreshAt;
  int _streamRefreshFailures = 0;
  bool _scrubbing = false;
  final MediaProxy _proxy = MediaProxy();

  /// 倍速选项与当前倍速。切集/切线路/切内核后重新套用到新控制器。
  static const List<double> _speedOptions = [1.0, 1.5, 2.0];
  double _speed = 1.0;

  /// 桌面端画面缩放档位（影视专属，直播/TV/手机不出现）：
  /// 窗口保持全屏，只缩画面层、周围黑边，控制层保持全窗。
  /// 档位持久化记忆，默认 100%。
  static const String _pictureScaleKey = 'vodDesktopPictureScale';
  static const List<double> _pictureScaleOptions = [1.0, 0.8, 0.5];
  double _pictureScale = 1.0;

  String get _pictureScaleLabel => '${(_pictureScale * 100).round()}%';

  /// 循环切换画面缩放：100% → 80% → 50% → 100%。
  void _cyclePictureScale() {
    if (!_isDesktop || widget.isLive) return;
    final index = _pictureScaleOptions.indexWhere((scale) => (scale - _pictureScale).abs() < 0.001);
    final next = _pictureScaleOptions[(index + 1) % _pictureScaleOptions.length];
    setState(() => _pictureScale = next);
    SpUtil.putDouble(_pictureScaleKey, next);
    _pokeControls();
  }

  /// 待定位位置：续播起始、切线路/切内核重试时保留的进度。
  /// 不能 seek 一次就消费掉：HLS（尤其经代理剔广告段后）初始化
  /// 完成时 duration 可能还没就绪、seek 也可能被内核吞掉或随后
  /// 报错切内核重试，位置会回到 0。保留到校验落点为止，未落点
  /// 自动重 seek（见 _applyPendingSeek），落点前不写历史覆盖续播点。
  Duration? _pendingSeek;
  int _pendingSeekAttempts = 0;
  DateTime? _pendingSeekFirstAt;
  DateTime? _pendingSeekLastAt;

  void _setPendingSeek(Duration? target) {
    _pendingSeek = target;
    _pendingSeekAttempts = 0;
    _pendingSeekFirstAt = null;
    _pendingSeekLastAt = null;
  }

  /// 保留进度的最大值：报错/重试时当前 position 可能还是 0
  /// （seek 未落点），不能把待续播位置覆盖成 0。
  void _keepPendingSeek(Duration? position) {
    final pending = _pendingSeek;
    if (position != null && (pending == null || position > pending)) {
      _setPendingSeek(position);
    }
  }

  /// 对当前控制器执行待定位 seek 并校验。duration 未就绪时等
  /// _onValue 后续回调再试；目标超出（剔广告后变短的）总时长时
  /// 钳到片尾前，而不是整段跳过续播。落点（误差 3 秒内）才清除。
  void _applyPendingSeek(VideoPlayerController controller) {
    final pending = _pendingSeek;
    if (pending == null || pending <= Duration.zero) {
      _setPendingSeek(null);
      return;
    }
    final value = controller.value;
    if (!value.isInitialized || value.duration <= Duration.zero) return;
    if (value.position >= pending - const Duration(seconds: 3)) {
      LogUtil.v('影视续播落点: target=${pending.inSeconds}s position=${value.position.inSeconds}s attempts=$_pendingSeekAttempts');
      _setPendingSeek(null);
      return;
    }
    final now = DateTime.now();
    _pendingSeekFirstAt ??= now;
    if (_pendingSeekAttempts >= 5 || now.difference(_pendingSeekFirstAt!) > const Duration(seconds: 15)) {
      LogUtil.v(
        '影视续播 seek 多次未落点，放弃: target=${pending.inSeconds}s position=${value.position.inSeconds}s duration=${value.duration.inSeconds}s',
      );
      _setPendingSeek(null);
      return;
    }
    if (_pendingSeekLastAt != null && now.difference(_pendingSeekLastAt!) < const Duration(milliseconds: 1200)) return;
    _pendingSeekLastAt = now;
    _pendingSeekAttempts++;
    var target = pending;
    final maxTarget = value.duration - const Duration(seconds: 3);
    if (maxTarget > Duration.zero && target > maxTarget) target = maxTarget;
    LogUtil.v('影视续播 seek: target=${target.inSeconds}s duration=${value.duration.inSeconds}s attempt=$_pendingSeekAttempts');
    unawaited(controller.seekTo(target).catchError((_) {}));
  }

  /// 当前打开的面板（选集/倍速/线路各自独立，null 为未打开）。
  /// 打开时暂停控制层自动隐藏，返回键先关面板而不是退出播放页。
  _PanelKind? _panelKind;
  bool get _panelOpen => _panelKind != null;

  /// 本集已取消自动下一集的代次；往回拖出片尾区后重新允许提示。
  int _autoNextCancelledGeneration = -1;

  /// 续播记录节流：播放中每 5 秒写一次。
  DateTime _lastHistorySave = DateTime.fromMillisecondsSinceEpoch(0);

  // ---- 触摸手势（仅手机，安卓 TV 不启用）----
  bool get _touchGestures => EnvUtil.isMobile && !EnvUtil.isTV();

  /// 音量调节只给手机/TV：桌面端去掉，不读/不写系统音量、不弹音量浮层。
  bool get _volumeEnabled => EnvUtil.isMobile;
  double? _brightness;
  double? _volume;
  bool _brightnessChanged = false;
  bool _volumeUiHidden = false;

  /// 手势浮层（进度预览/亮度/音量/倍速/遥控快进共用一个胶囊）。
  String? _hudText;
  IconData? _hudIcon;
  double? _hudValue;
  Timer? _hudTimer;

  /// 左右滑调进度：起始位置与当前预览目标，松手才真正 seek。
  bool _draggingSeek = false;
  double _dragSeekStartX = 0;
  Duration _dragSeekStartPos = Duration.zero;
  Duration _dragSeekTarget = Duration.zero;

  /// 上下滑：1 亮度（左半屏），2 音量（右半屏）。
  int _verticalKind = 0;

  /// 长按倍速中，松开恢复 [_speed]。
  bool _longPressSpeed = false;

  /// 进度条拖动中的比例，松手才 seek，避免拖动中反复 seek 卡顿。
  double? _scrubFraction;

  // ---- 遥控 ----
  /// 左右键长按连发计数，步进随连发加大（10→20→30→45→60 秒）。
  LogicalKeyboardKey? _arrowKey;
  int _arrowRepeat = 0;

  /// 数字键选集输入与提示。
  String _digitText = '';
  Timer? _digitTimer;
  String? _toastText;
  Timer? _toastTimer;

  /// 集名是「立即播放 / 播放 / Play Now」这类通用词时不是真集名，
  /// 选集里显示「第 N 集」，避免第一集显示成立即播放。
  String _episodeDisplayLabel(int index) {
    final label = widget.episodes[index].label.trim();
    final normalized = label.toLowerCase();
    if (normalized.isEmpty || normalized == '立即播放' || normalized == '播放' || normalized == 'play' || normalized == 'play now') {
      return S.current.vodEpisodeNumber('${index + 1}');
    }
    return label;
  }

  @override
  void initState() {
    super.initState();
    // 播放页再确保一次常亮：全局常亮在 main 开启，这里兜底
    // 启动时开启失败/被系统回收的情况，影视播放中不息屏。
    unawaited(WakelockPlus.enable());
    widget.session?.retain();
    _index = widget.initialIndex.clamp(0, widget.episodes.length - 1);
    // 桌面画面缩放恢复上次档位（非法值回 100%）；非桌面恒 100%。
    if (_isDesktop && !widget.isLive) {
      final saved = SpUtil.getDouble(_pictureScaleKey, defValue: 1.0) ?? 1.0;
      _pictureScale = _pictureScaleOptions.firstWhere((scale) => (scale - saved).abs() < 0.001, orElse: () => 1.0);
    }
    _setPendingSeek(widget.startPosition);
    // 遥控长按连发计数：硬件键盘回调先于焦点分发，
    // 方向键处理时步进已按连发次数更新。只计数、不消费事件。
    HardwareKeyboard.instance.addHandler(_onHardwareKey);
    final previous = _activePage;
    _activePage = this;
    _activePageToken = _pageToken;
    _ownsPlayback = true;
    if (previous != null && !identical(previous, this)) {
      previous._retireReplaced();
    }
    // 播放影视把本片所属订阅设为使用中：当前是直播首页时
    // 首页随之切到影视首页，直播页销毁释放；手动从详情页
    // 播放（详情叠在直播首页上）同样生效。AI 播放路径已在
    // 推页前激活，这里同订阅直接跳过。
    if (!widget.isLive) {
      final url = widget.subscriptionUrl.isNotEmpty
          ? widget.subscriptionUrl
          : (widget.session == null ? '' : PluginStore.lookupSource(widget.session!.info.id)?.subscriptionUrl ?? '');
      if (url.isNotEmpty && !(PluginStore.isVodActive && PluginStore.activeVodUrl == url)) {
        unawaited(PluginStore.activateVod(url));
      }
    }
    // 与直播首页互斥：本页叠在直播首页上时（如直播中让 AI
    // 播影视），直播控制器必须释放，不能两个播放器同时存在。
    // 先标记占用并立即挂起停声，建控制器前再 await 释放完成。
    AiPlaybackBus.setVodPlayerActive(this);
    unawaited(AiPlaybackBus.suspendLiveHome());
    AiPlaybackBus.register(this, _handleAiPlayback, _aiPlaybackContext);
    _initDesktopWindow();
    if (_touchGestures) unawaited(_loadBrightnessVolume());
    _play();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route ??= ModalRoute.of(context);
  }

  /// 被新播放页接管：立即停声存续播进度，帧后把本页路由从栈里
  /// 移除（新页已在上面，不能 pop，会把新页弹掉）。dispose 再走
  /// 一遍 _shutdown 是幂等的；命令总线注销按 owner 比对，不会
  /// 误注销新页的注册。
  void _retireReplaced() {
    _shutdown();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final route = _route;
      if (mounted && route != null && route.isActive) {
        Navigator.of(context).removeRoute(route);
      }
    });
  }

  AiPlaybackContext _aiPlaybackContext() => AiPlaybackContext(
    kind: widget.isLive ? 'live' : 'vod',
    title: widget.title,
    episodeLabel: widget.episodes.isEmpty ? '' : _episodeDisplayLabel(_index),
    isPlaying: _controller?.value.isPlaying ?? false,
    positionSec: _controller?.value.position.inSeconds ?? 0,
    durationSec: _controller?.value.duration.inSeconds ?? 0,
    speed: _speed,
    episodeIndex: _index,
    episodeCount: widget.isLive ? 0 : widget.episodes.length,
    servers: [for (final e in _servers) e.label],
    currentServer: _servers.where((e) => e.id == _serverId).firstOrNull?.label ?? '',
    channelName: widget.isLive ? widget.title : '',
  );

  Future<Map<String, dynamic>> _handleAiPlayback(String action, Map<String, dynamic> args) async {
    final controller = _controller;
    switch (action) {
      case 'pause':
        await controller?.pause();
        _saveHistory();
        return {'ok': true, 'message': '已暂停'};
      case 'resume':
      case 'play':
        if (_expiryPending || _streamExpired) {
          unawaited(_refreshStream(_generation));
        } else {
          await controller?.play();
        }
        return {'ok': true, 'message': '已继续播放'};
      case 'toggle':
        _togglePlay();
        return {'ok': true, 'isPlaying': _controller?.value.isPlaying ?? false};
      case 'seek_forward':
        _seekBy((args['seconds'] as num?)?.toInt() ?? 30);
        return {'ok': true, 'message': '已快进'};
      case 'seek_backward':
        _seekBy(-((args['seconds'] as num?)?.toInt() ?? 10));
        return {'ok': true, 'message': '已快退'};
      case 'seek_to':
        final sec = (args['seconds'] as num?)?.toInt();
        if (sec == null || controller == null) return {'ok': false, 'error': '缺少目标秒数'};
        _setPendingSeek(null);
        await controller.seekTo(Duration(seconds: sec.clamp(0, controller.value.duration.inSeconds)));
        return {'ok': true, 'positionSec': sec};
      case 'set_speed':
        final speed = (args['speed'] as num?)?.toDouble() ?? double.tryParse('${args['value'] ?? ''}');
        if (speed == null) return {'ok': false, 'error': '倍速请给数字，如 1.5'};
        _setSpeed(speed.clamp(0.5, 3.0));
        return {'ok': true, 'speed': _speed};
      case 'next_episode':
        final next = _nextEpisodeIndex;
        if (next == null) return {'ok': false, 'error': '已经是最后一集'};
        _goToEpisode(next);
        return {'ok': true, 'episode': next + 1};
      case 'previous_episode':
        if (_index <= 0) return {'ok': false, 'error': '已经是第一集'};
        _goToEpisode(_index - 1);
        return {'ok': true, 'episode': _index};
      case 'go_episode':
        final ep = (args['episode'] as num?)?.toInt() ?? int.tryParse('${args['value'] ?? ''}');
        if (ep == null || ep < 1 || ep > widget.episodes.length) return {'ok': false, 'error': '集数超出范围'};
        _goToEpisode(ep - 1);
        return {'ok': true, 'episode': ep};
      case 'switch_server':
        if (_servers.length < 2) return {'ok': false, 'error': '当前只有一条线路'};
        final wanted = '${args['value'] ?? ''}'.trim();
        final target = wanted.isEmpty ? null : _servers.where((e) => e.label == wanted || e.id == wanted).firstOrNull;
        if (target != null) {
          _switchServerTo(target.id);
        } else {
          _switchServer(1);
        }
        return {'ok': true, 'message': '已切换线路'};
      case 'set_volume':
        final v = (args['volume'] as num?)?.toDouble() ?? double.tryParse('${args['value'] ?? ''}');
        if (v == null) return {'ok': false, 'error': '音量请给 0-100'};
        final normalized = (v > 1 ? v / 100 : v).clamp(0.0, 1.0);
        await FlutterVolumeController.setVolume(normalized);
        await controller?.setVolume(normalized);
        return {'ok': true, 'volume': (normalized * 100).round()};
      case 'favorite_current':
        final ctx = widget.historyContext;
        if (ctx == null) return {'ok': false, 'error': '当前播放没有可收藏的作品信息'};
        return {
          'ok': true,
          'favoriteContext': {
            'sourceId': ctx.sourceId,
            'sourceName': ctx.sourceName,
            'mediaId': ctx.mediaId,
            'title': ctx.title,
            'cover': ctx.cover,
          },
        };
      default:
        return {'ok': false, 'error': '播放页不支持这个动作: $action'};
    }
  }

  @override
  void dispose() {
    AiPlaybackBus.unregister(this);
    _bufferingAnim.dispose();
    widget.session?.release();
    _shutdown();
    _videoNode.dispose();
    _progressNode.dispose();
    _panelScrollController.dispose();
    for (final node in _controlNodes.values) {
      node.dispose();
    }
    for (final node in _panelNodes.values) {
      node.dispose();
    }
    for (final node in _errorNodes) {
      node.dispose();
    }
    super.dispose();
  }

  /// 离开播放页立即停声：先作废所有异步代次，再停控制器和代理。
  /// 不能等 dispose 的异步释放慢慢完成，否则返回动画期间还在出声，
  /// 且新页面若已切换播放内核，旧控制器的释放会落到另一套实现上，
  /// 旧播放器就成了后台孤儿继续播。
  void _shutdown() {
    HardwareKeyboard.instance.removeHandler(_onHardwareKey);
    _releaseDesktopWindow();
    _hudTimer?.cancel();
    _digitTimer?.cancel();
    _toastTimer?.cancel();
    _expiryTimer?.cancel();
    _restoreBrightnessVolume();
    // 退出保存续播进度。已播完的记录在完播处理里写过（指向下一集/
    // 已看完），这里不能再用片尾位置覆盖。
    if (_ownsPlayback && !_ended && _completedGeneration != _generation) _saveHistory();
    _restoreOrientation();
    // 只有当前占用播放的本页退出才恢复直播；被新影视页接管
    // 的旧页退出时新页还在播，不能把直播放出来叠播。
    final wasActivePage = identical(_activePage, this);
    AiPlaybackBus.clearVodPlayerActive(this);
    if (_stopped && _controller == null) {
      _releasePageToken();
      if (wasActivePage) unawaited(AiPlaybackBus.resumeLiveHome());
      return;
    }
    _stopped = true;
    _generation++;
    _hideTimer?.cancel();
    final controller = _controller;
    _controller = null;
    final retiring = controller != null ? _retireController(controller) : Future<void>.value();
    unawaited(retiring);
    unawaited(_proxy.stop());
    _releasePageToken();
    // 等影视控制器释放完成再恢复直播重播：直播起播会切播放
    // 内核，影视控制器还没释放完就切，旧控制器会成孤儿。
    if (wasActivePage) {
      unawaited(retiring.then((_) => AiPlaybackBus.resumeLiveHome()));
    }
  }

  void _releasePageToken() {
    if (_ownsPlayback && identical(_activePageToken, _pageToken)) {
      _activePageToken = null;
    }
    if (identical(_activePage, this)) _activePage = null;
    _ownsPlayback = false;
  }

  bool _isCurrent(int generation, [VideoPlayerController? controller]) {
    return !_stopped && mounted && generation == _generation && (controller == null || identical(_controller, controller));
  }

  /// 停掉一个控制器：摘监听、静音、暂停、释放，幂等且不抛错。
  /// pause 必须在切换播放内核之前发出，见 _shutdown 注释。
  Future<void> _retireController(VideoPlayerController controller) async {
    if (!_retiredControllers.add(controller)) return;
    if (identical(_controller, controller)) _controller = null;
    final listener = _controllerListeners.remove(controller);
    if (listener != null) controller.removeListener(listener);
    try {
      unawaited(controller.setVolume(0).catchError((_) {}));
      await controller.pause();
    } catch (_) {}
    try {
      await controller.dispose();
    } catch (_) {}
  }

  Future<void> _stopCurrentController() async {
    final controller = _controller;
    _controller = null;
    if (controller != null) await _retireController(controller);
  }

  void _onValue(VideoPlayerController controller) {
    // 只认当前控制器：已切集/已退出的旧控制器回调一律忽略，
    // 否则旧错误会把新集又切一遍，造成多个播放器叠播。
    if (!_isCurrent(_generation, controller)) return;
    // 全屏中切集/换线比例翻转（竖↔横）：方向跟随新源，
    // 画面本身按真实 AspectRatio 适配，不拉伸不裁切。
    if (_fullscreen && EnvUtil.isMobile && !EnvUtil.isTV() && controller.value.aspectRatio > 0) {
      final portrait = controller.value.aspectRatio < 1;
      if (portrait != _fullscreenPortrait) _applyFullscreenOrientation(portrait);
    }
    // 初始化后才报的播放错误也要处理，不能静默黑屏
    if (controller.value.hasError && _error == null) {
      final desc = controller.value.errorDescription ?? S.current.vodUnknownPlaybackError;
      LogUtil.v('影视播放错误: $desc url=${_currentStream?.url} fvp=$_usingFvp');
      // 流已过期导致的失败：先重解析换新链，不切内核、不报错。
      if (_streamExpired && _canRefreshStream) {
        unawaited(_refreshStream(_generation));
        return;
      }
      if (!_usingFvp && !_errorRetried && _currentStream != null) {
        _errorRetried = true;
        _keepPendingSeek(controller.value.position);
        unawaited(_startStream(_currentStream!, _generation, forceFvp: true));
        return;
      }
      // 换线进行中（嗅探 page 线等网络）：重复错误回调忽略。
      if (_switchingFallback) return;
      // 还有未试过的备选线路：自动换下一条续播，不直接报错。
      if (_fallbackStreams.isNotEmpty) {
        _switchingFallback = true;
        if (!widget.isLive) _keepPendingSeek(controller.value.position);
        // 嗅探 page 线要等网络，先进加载态，不留冻结画面无提示。
        setState(() => _loading = true);
        unawaited(_tryFallbackStream(_generation, desc).whenComplete(() => _switchingFallback = false));
        return;
      }
      LogUtil.v('影视播放失败详情: kernel=${_usingFvp ? 'fvp' : 'native'} desc=$desc ${_streamInfo()}');
      _setError(_playbackFriendlyError(desc));
      return;
    }
    // 点播自然播完：有下一集自动切（走同一条串行启动路径，不叠播），
    // 最后一集停住提示。isCompleted 会反复回调，按代次只处理一次。
    if (!widget.isLive && controller.value.isCompleted && _completedGeneration != _generation) {
      _completedGeneration = _generation;
      final next = _nextEpisodeIndex;
      // 续播记录先指向下一集开头（取消连播/退出后详情页继续播下一集），
      // 没有下一集则标记整部看完。
      if (next != null) {
        _saveHistory(
          episodeIndex: next,
          position: Duration.zero,
          duration: Duration(seconds: widget.episodes[next].durationSec),
          force: true,
        );
      } else {
        _saveHistory(position: controller.value.duration, duration: controller.value.duration, finished: true, force: true);
      }
      if (next != null && _autoNextCancelledGeneration != _generation) {
        LogUtil.v('影视播完，自动下一集: ${_index + 1} -> ${next + 1}');
        _goToEpisode(next, saveCurrent: false);
      } else {
        setState(() {
          _ended = true;
          _showControls = true;
        });
        _hideTimer?.cancel();
        // 焦点交给重播钮 grabFocus，不再还给视频面吞方向键。
      }
      return;
    }
    // 待续播定位校验：duration 就绪后补 seek，未落点间隔重试。
    if (_pendingSeek != null) _applyPendingSeek(controller);
    // 播放中定期保存续播进度（5 秒节流）；往回拖出片尾区后，
    // 本集取消连播的标记失效，再到片尾重新提示。
    final value = controller.value;
    if (!widget.isLive && value.isInitialized && value.duration > Duration.zero) {
      final remaining = value.duration - value.position;
      if (remaining > const Duration(seconds: 12) && _autoNextCancelledGeneration == _generation) {
        _autoNextCancelledGeneration = -1;
      }
      if (value.isPlaying && value.position.inSeconds >= 5 && DateTime.now().difference(_lastHistorySave) >= const Duration(seconds: 5)) {
        _saveHistory();
      }
    }
    _syncControlsPin();
    setState(() {});
  }

  /// 缓冲（含加载）状态下控制层一直展示不要消失，缓冲在控制层
  /// 已隐藏后开始也要重新呼出；TV 暂停同样常显。恢复正常播放
  /// 后重新安排 4 秒自动隐藏。非 TV 暂停保持原有显隐口径。
  bool get _shouldPinControls {
    if (_error != null || _ended) return false;
    if (_loading) return true;
    final value = _controller?.value;
    if (value == null || !value.isInitialized) return false;
    return value.isBuffering || (EnvUtil.isTV() && !value.isPlaying);
  }

  /// 缓冲扫光动画启停：缓冲且控制层展示时循环，余者停。
  /// 在 build 里按状态同步，覆盖缓冲开始/结束、报错、播完、
  /// 控制层显隐所有路径，不靠各处手动启停漏停。
  /// repeat/stop 不同步通知 value 监听，在 build 中调用安全。
  void _syncBufferingAnimation(bool buffering) {
    if (buffering && _showControls) {
      if (!_bufferingAnim.isAnimating) _bufferingAnim.repeat();
    } else if (_bufferingAnim.isAnimating) {
      _bufferingAnim.stop();
    }
  }

  void _syncControlsPin() {
    if (_shouldPinControls) {
      _controlsPinned = true;
      _hideTimer?.cancel();
      _showControls = true;
    } else if (_controlsPinned) {
      _controlsPinned = false;
      if (_showControls && !_panelOpen) _scheduleHide();
    }
  }

  /// 播放失败只展示分类文案；内核、原始报错、流地址等详情只进日志。
  /// 分类兜底（加载失败）换成播放语境文案，其余分类（网络/超时/格式等）沿用。
  String _playbackFriendlyError(Object error) {
    // 上游明确回了状态码就按状态码定性：404 资源不存在、401 需登录、
    // 403 拒绝访问（防盗链/地区限制）、5xx 服务异常，
    // 不被播放器笼统的 Source error 盖成网络/播放失败。
    final upstream = httpStatusFriendlyError(_proxy.lastUpstreamStatus);
    if (upstream != null) return upstream;
    final friendly = vodFriendlyError(error);
    return friendly == S.current.vodLoadFailedRetry ? S.current.vodErrorPlaybackRetry : friendly;
  }

  /// 进入报错态：TV 报错层出现即聚焦第一个按钮（重试），
  /// 方向键在重试/返回间移动，OK 执行，返回键正常退出页面。
  void _setError(String message) {
    final snap = EnvUtil.isTV() && _videoNode.hasFocus;
    setState(() {
      _loading = false;
      _error = message;
      if (snap) _snapHighlight = true;
    });
    if (snap) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _clearSnapHighlight());
    }
    if (!EnvUtil.isTV()) return;
    _hideTimer?.cancel();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _stopped || _error == null) return;
      if (_errorNodes.first.context != null) {
        _errorNodes.first.requestFocus();
      } else {
        // 报错层还没挂载完，下一帧再落焦。
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !_stopped && _error != null && _errorNodes.first.context != null) {
            _errorNodes.first.requestFocus();
          }
        });
      }
    });
  }

  bool _onErrorDirection(int index, TraversalDirection direction) {
    final target = switch (direction) {
      TraversalDirection.left || TraversalDirection.up => index - 1,
      TraversalDirection.right || TraversalDirection.down => index + 1,
    };
    if (target >= 0 && target < _errorNodes.length) {
      _errorNodes[target].requestFocus();
    }
    return true;
  }

  /// 流信息仅供日志排查，不上界面。
  String _streamInfo() {
    final stream = _currentStream;
    if (stream == null) return '';
    final host = Uri.tryParse(stream.url)?.host ?? '';
    return 'format=${stream.format} live=${widget.isLive || stream.live} host=$host upstream=${_proxy.lastUpstreamStatus}';
  }

  /// 呼出控制条并安排自动隐藏。暂停、加载、出错、面板打开、
  /// 焦点在控制条上、正在拖进度时不自动隐藏（主流播放器行为：
  /// 停下来或正在操作时控制条常驻），条件解除后下一轮检查再隐藏；
  /// 手动单击隐藏不受此限。
  void _pokeControls() {
    if (!mounted) return;
    setState(() => _showControls = true);
    _scheduleHide();
  }

  void _scheduleHide([Duration delay = const Duration(seconds: 4)]) {
    _hideTimer?.cancel();
    _hideTimer = Timer(delay, () {
      if (!mounted || !_showControls) return;
      // 焦点计数自愈：按钮被面板/错误态摘掉时若漏了失焦回调，
      // 以节点真实焦点为准，避免控制条永远不自动隐藏。
      if (_controlsFocusCount > 0 && !_progressNode.hasFocus && !_controlNodes.values.any((node) => node.hasFocus)) {
        _controlsFocusCount = 0;
      }
      final value = _controller?.value;
      final paused = value != null && value.isInitialized && !value.isPlaying;
      // 缓冲/加载（TV 含暂停）：控制层常显，不自动隐藏（恢复
      // 播放后 _syncControlsPin 重新安排 4 秒隐藏）。
      if (_shouldPinControls) {
        _controlsPinned = true;
        if (!_showControls) setState(() => _showControls = true);
        _scheduleHide(const Duration(seconds: 2));
        return;
      }
      if (_panelOpen || _error != null || _scrubbing || _draggingSeek) {
        _scheduleHide(const Duration(seconds: 2));
        return;
      }
      // TV：正常播放时焦点停在按钮/进度条上也要自动隐藏，否则遥控
      // 聚焦一次后 UI 层永远不消失；隐藏前把焦点还给视频面，
      // 下一次方向/OK 先呼出 UI 并聚焦对应控件（见 _onVideoDirection）。
      if (!EnvUtil.isTV() && (paused || _controlsFocusCount > 0)) {
        _scheduleHide(const Duration(seconds: 2));
        return;
      }
      if (EnvUtil.isTV() && (_controlsFocusCount > 0 || _progressNode.hasFocus)) _videoNode.requestFocus();
      setState(() => _showControls = false);
    });
  }

  /// 手动隐藏控制条（单击画面）。焦点若在按钮上，先还给视频面，
  /// 免得遥控对着看不见的按钮操作。
  void _hideControls() {
    _hideTimer?.cancel();
    if (_controlsFocusCount > 0 || _progressNode.hasFocus) _videoNode.requestFocus();
    setState(() => _showControls = false);
  }

  void _toggleControlsVisibility() {
    if (_panelOpen) return;
    if (_showControls) {
      _hideControls();
    } else {
      _pokeControls();
    }
  }

  Future<void> _play({String? serverId}) async {
    if (_stopped) return;
    final generation = ++_generation;
    final index = _index;
    _errorRetried = false;
    _fallbackStreams = [];
    _triedStreamUrls.clear();
    _switchingFallback = false;
    _expiryTimer?.cancel();
    _streamExpiresAt = 0;
    _expiryPending = false;
    _streamRefreshFailures = 0;
    _digitTimer?.cancel();
    _digitText = '';
    setState(() {
      _loading = true;
      _error = null;
      _ended = false;
      // TV 加载（缓冲）状态 UI 层常显，不消失。
      if (EnvUtil.isTV()) _showControls = true;
    });
    _pokeControls();
    // 切集/切线路/重试先停旧再解析新地址。旧实现等解析完才停，
    // 解析慢时旧集一直播，新集起来后就像两个视频叠在一起。
    await _stopCurrentController();
    _proxy.clearTargets();
    if (!_isCurrent(generation)) return;
    try {
      final playback = await widget.resolve(index, serverId);
      if (!_isCurrent(generation)) return;
      _servers = playback.servers;
      _serverId = serverId;
      _scheduleStreamExpiry(playback.effectiveExpiresAt, generation);
      final stream = playback.firstStream;
      if (stream == null) {
        LogUtil.v('影视解析无可播放流: streams=${playback.streams.length}');
        throw Exception(S.current.vodErrorNoPlayable);
      }
      _setFallbackStreams(playback);
      await _startStream(stream, generation);
    } catch (e) {
      if (!_isCurrent(generation)) return;
      // 解析失败只给人话原因，内部错误（如插件已卸载）不直出；
      // 原始异常进日志方便排查。
      LogUtil.v('影视播放解析失败: $e');
      _setError(vodFriendlyError(e));
    }
  }

  /// 启动串行化：切集、重试、原生切 fvp 的启动排队执行，
  /// 任意时刻最多一个控制器在初始化/播放，不会并发叠播。
  Future<void> _startStream(VodStream stream, int generation, {bool forceFvp = false}) {
    final task = _startChain.then((_) => _startStreamLocked(stream, generation, forceFvp: forceFvp));
    _startChain = task.catchError((_) {});
    return task;
  }

  /// 登记本次解析的备选线路：首选之外的 media/external/page 流
  /// 按 streams 顺序排队，首选地址记为已试。
  void _setFallbackStreams(VodPlayback playback) {
    final first = playback.firstStream;
    _triedStreamUrls
      ..clear()
      ..addAll([if (first != null) first.url]);
    _fallbackStreams = playback.streams
        .where((e) => e.url.isNotEmpty && !identical(e, first) && (e.kind == 'media' || e.kind == 'external' || e.kind == 'page'))
        .toList();
  }

  /// 取下一条未试过的备选线路：page 线先内置嗅探转直链，
  /// 嗅探不到或与已试地址重复就跳过继续下一条；没有了返回 null。
  Future<VodStream?> _nextFallbackStream() async {
    while (_fallbackStreams.isNotEmpty) {
      final candidate = _fallbackStreams.removeAt(0);
      if (!_triedStreamUrls.add(candidate.url)) continue;
      if (candidate.kind != 'page') return candidate;
      final sniffed = await sniffPageStream(candidate);
      if (sniffed == null || !_triedStreamUrls.add(sniffed.url)) continue;
      return sniffed;
    }
    return null;
  }

  /// _onValue 报错后的自动换线：取到备选线路就起播（新线路重新
  /// 给一次原生→fvp 重试），全部试完才按原错误进报错态。
  Future<void> _tryFallbackStream(int generation, String errorDesc) async {
    final fallback = await _nextFallbackStream();
    if (!_isCurrent(generation)) return;
    if (fallback == null) {
      LogUtil.v('影视播放失败详情: kernel=${_usingFvp ? 'fvp' : 'native'} desc=$errorDesc ${_streamInfo()}');
      _setError(_playbackFriendlyError(errorDesc));
      return;
    }
    _errorRetried = false;
    LogUtil.v('影视播放失败，自动换线: kind=${fallback.kind} label=${fallback.label} url=${fallback.url}');
    await _startStream(fallback, generation);
  }

  Future<void> _startStreamLocked(VodStream stream, int generation, {bool forceFvp = false}) async {
    // 先停旧控制器，再切播放内核。顺序反了的话，旧控制器的暂停/释放
    // 会发给另一套内核实现，旧播放器无人能停，就在后台继续出声。
    await _stopCurrentController();
    _proxy.clearTargets();
    if (!_isCurrent(generation)) return;
    // 建影视控制器/切播放内核前，等直播首页控制器释放完成，
    // 全局同一时刻只留一个视频播放器。无直播首页时立即返回。
    await AiPlaybackBus.suspendLiveHome();
    if (!_isCurrent(generation)) return;

    _currentStream = stream;
    if (_error != null || !_loading) {
      setState(() {
        _loading = true;
        _error = null;
        if (EnvUtil.isTV()) _showControls = true;
      });
    }
    _usingFvp = forceFvp || PlayerKernelUtil.needsFvp(stream.url);
    // 点播/影视直播只差缓冲大小：点播大缓冲求稳，影视直播源小缓冲快切换。
    final scene = (widget.isLive || stream.live) ? PlaybackScene.live : PlaybackScene.vod;
    PlayerKernelUtil.ensureKernel(useFvp: _usingFvp, scene: scene);
    LogUtil.v(
      '影视播放: kernel=${_usingFvp ? 'fvp' : '原生'} fvpActive=${PlayerKernelUtil.fvpActive} scene=${scene.name} '
      'format=${stream.format} url=${stream.url} headers=${stream.headers.keys.join(',')}',
    );
    // 走本地媒体代理：代理带齐防盗链 headers 取清单/分片/密钥，
    // 播放器只连 127.0.0.1，避免上游 403 返回拦截页。
    await _proxy.start();
    if (!_isCurrent(generation)) return;
    final proxyUrl = _proxy.register(stream.url, stream.headers);
    final controller = VideoPlayerController.networkUrl(
      Uri.parse(proxyUrl),
      videoPlayerOptions: VideoPlayerOptions(allowBackgroundPlayback: false, mixWithOthers: false),
    );
    _controller = controller;
    void listener() => _onValue(controller);
    _controllerListeners[controller] = listener;
    controller.addListener(listener);
    try {
      await controller.initialize().timeout(const Duration(seconds: 30));
      if (!_isCurrent(generation, controller)) {
        await _retireController(controller);
        return;
      }
      // 续播/切线路保留进度：先 seek 再 play，但不消费待定位位置——
      // duration 未就绪或 seek 被吞时 _onValue 会校验落点并重试，
      // 报错切内核也保留目标，不会从头播。倍速套用到新控制器。
      _applyPendingSeek(controller);
      if (_speed != 1.0) await controller.setPlaybackSpeed(_speed);
      await controller.play();
      _applyPendingSeek(controller);
      if (!_isCurrent(generation, controller)) {
        await _retireController(controller);
        return;
      }
      setState(() => _loading = false);
      _pokeControls();
    } catch (e) {
      // 超时/失败的控制器先彻底停掉再重试。初始化超时不等于初始化取消，
      // 不释放的话它可能稍后自己初始化完成并出声。
      final failedPosition = controller.value.position;
      await _retireController(controller);
      if (!_isCurrent(generation)) return;
      // 原生内核失败（格式/防盗链/编码等）切 fvp 重试一次，影视源这类问题多。
      // 直接调 Locked 版：当前任务就在串行队列里，再走 _startStream 会自等死锁。
      if (!forceFvp && !_usingFvp && !_errorRetried) {
        _errorRetried = true;
        _keepPendingSeek(failedPosition);
        LogUtil.v('影视原生播放失败，切 fvp 重试: $e');
        await _startStreamLocked(stream, generation, forceFvp: true);
        return;
      }
      // 还有未试过的备选线路：自动换下一条（page 线先嗅探），
      // 不直接报错；新线路重新给一次原生→fvp 重试机会。
      // 直接调 Locked 版：当前任务就在串行队列里，再走 _startStream 会自等死锁。
      final fallback = await _nextFallbackStream();
      if (!_isCurrent(generation)) return;
      if (fallback != null) {
        _errorRetried = false;
        _keepPendingSeek(failedPosition);
        LogUtil.v('影视起播失败，自动换线: kind=${fallback.kind} label=${fallback.label} url=${fallback.url}');
        await _startStreamLocked(fallback, generation);
        return;
      }
      // 启动失败且流已过期（解析到启动之间到期/暂停久了回来）：
      // 重解析换新链再播，不直接报错。
      if (_streamExpired && _canRefreshStream) {
        _keepPendingSeek(failedPosition);
        unawaited(_refreshStream(generation));
        return;
      }
      LogUtil.v('影视播放启动失败详情: kernel=${_usingFvp ? 'fvp' : 'native'} error=$e ${_streamInfo()}');
      _setError(_playbackFriendlyError(e));
    }
  }

  /// 当前流是否已到声明的过期时间（留 5 秒提前量，
  /// 签名临界时分片请求先开始失败）。
  bool get _streamExpired => _streamExpiresAt > 0 && DateTime.now().millisecondsSinceEpoch >= _streamExpiresAt - 5000;

  /// 防循环刷新：两次刷新至少间隔 20 秒，连续失败 3 次后停手
  /// （走正常报错/手动重试），新链过期时间不前进也不再自动刷。
  bool get _canRefreshStream {
    if (_refreshingStream || _streamRefreshFailures >= 3) return false;
    final last = _lastStreamRefreshAt;
    return last == null || DateTime.now().difference(last) >= const Duration(seconds: 20);
  }

  /// 按声明的过期时间排到期刷新。已过期/临界（≤5 秒）的
  /// 不排定时器，靠播放失败路径触发刷新，避免解析完立刻自刷成环。
  void _scheduleStreamExpiry(int expiresAt, int generation) {
    _expiryTimer?.cancel();
    _streamExpiresAt = expiresAt;
    _expiryPending = false;
    if (expiresAt <= 0) return;
    final delayMs = expiresAt - DateTime.now().millisecondsSinceEpoch;
    if (delayMs <= 5000) return;
    LogUtil.v('影视流过期刷新已排期: ${delayMs ~/ 1000}s 后');
    _expiryTimer = Timer(Duration(milliseconds: delayMs), () {
      if (!_isCurrent(generation) || _error != null || _ended) return;
      final controller = _controller;
      // 暂停中到期不打断画面，恢复播放时再刷新。
      if (!widget.isLive && controller != null && controller.value.isInitialized && !controller.value.isPlaying) {
        _expiryPending = true;
        return;
      }
      unawaited(_refreshStream(generation));
    });
  }

  /// 流过期重解析：先解析新链（旧流继续播，不停），成功后
  /// 保留当前位置切到新流；失败保留旧流并延后重试，
  /// 连续失败 3 次停手。切集/退出（代次变化）后结果作废。
  Future<void> _refreshStream(int generation) async {
    if (!_isCurrent(generation) || !_canRefreshStream) return;
    _refreshingStream = true;
    _lastStreamRefreshAt = DateTime.now();
    _expiryPending = false;
    final index = _index;
    final previousExpiresAt = _streamExpiresAt;
    try {
      LogUtil.v('影视流过期，重新解析换新链');
      final playback = await widget.resolve(index, _serverId, refresh: true);
      if (!_isCurrent(generation) || index != _index) return;
      final stream = playback.firstStream;
      if (stream == null) throw Exception(S.current.vodErrorNoPlayable);
      _servers = playback.servers;
      if (!widget.isLive) _keepPendingSeek(_controller?.value.position);
      _errorRetried = false;
      _setFallbackStreams(playback);
      // 新链过期时间没前进（插件回了同一条旧链）时不再排期，
      // 防到期立刻再刷成环；播放真失败时走报错路径。
      final nextExpiresAt = playback.effectiveExpiresAt;
      _scheduleStreamExpiry(nextExpiresAt > previousExpiresAt ? nextExpiresAt : 0, generation);
      _streamRefreshFailures = 0;
      await _startStream(stream, generation);
    } catch (e) {
      if (!_isCurrent(generation)) return;
      _streamRefreshFailures++;
      LogUtil.v('影视流过期刷新失败($_streamRefreshFailures/3): $e');
      if (_streamRefreshFailures < 3 && _error == null) {
        // 旧流可能还能播一阵，30 秒后再试，不打断当前播放。
        _expiryTimer?.cancel();
        _expiryTimer = Timer(const Duration(seconds: 30), () {
          if (_isCurrent(generation) && _error == null && !_ended) unawaited(_refreshStream(generation));
        });
      } else if (_error == null && (_controller == null || _controller!.value.hasError)) {
        // 旧流已经报错/不在了，刷新又失败：进报错态给手动重试，
        // 不留黑屏无提示。
        _setError(vodFriendlyError(e));
      }
    } finally {
      _refreshingStream = false;
    }
  }

  /// 桌面端接上当前窗口并监听全屏进出，图标状态以窗口为准。
  /// 拿不到窗口（如窗口管理器未就绪）就不显示全屏按钮，不给假按钮。
  void _initDesktopWindow() {
    if (!_isDesktop) return;
    try {
      final window = WindowManager.instance.getCurrent() ?? WindowManager.instance.getAll().firstOrNull;
      if (window == null) return;
      _desktopWindow = window;
      _windowFullscreen = window.isFullScreen;
      _desktopWindowListenerId = window.addListener((event) {
        switch (event) {
          case WindowEnteredFullScreenEvent():
            if (mounted) setState(() => _windowFullscreen = true);
          case WindowExitedFullScreenEvent():
            _enteredWindowFullscreen = false;
            if (mounted) setState(() => _windowFullscreen = false);
          default:
            break;
        }
      });
    } catch (e) {
      LogUtil.v('桌面窗口全屏初始化失败: $e');
      _desktopWindow = null;
      _desktopWindowListenerId = null;
    }
  }

  void _toggleDesktopFullscreen() {
    final window = _desktopWindow;
    if (window == null) return;
    final target = !window.isFullScreen;
    _enteredWindowFullscreen = target;
    window.isFullScreen = target;
    // 先按目标状态切图标，窗口事件到达后再校准，避免点击后图标迟滞。
    setState(() => _windowFullscreen = target);
    _pokeControls();
  }

  /// 离开播放页：摘窗口监听；本页进入的全屏恢复窗口，
  /// 进页前已全屏的不动。重复调用（返回回调 + dispose）幂等。
  void _releaseDesktopWindow() {
    final window = _desktopWindow;
    if (window == null) return;
    if (_desktopWindowListenerId != null) {
      window.removeListener(_desktopWindowListenerId!);
      _desktopWindowListenerId = null;
    }
    if (_enteredWindowFullscreen && window.isFullScreen) {
      window.isFullScreen = false;
    }
    _enteredWindowFullscreen = false;
    _desktopWindow = null;
  }

  /// 当前视频真实比例：竖屏源（<1）全屏锁竖屏沉浸，
  /// 横屏/方形/超宽锁横屏；比例未就绪按横屏处理，
  /// 就绪后切集比例翻转时 _onValue 再同步方向。
  bool get _videoIsPortrait {
    final aspect = _controller?.value.aspectRatio ?? 0;
    return aspect > 0 && aspect < 1;
  }

  void _applyFullscreenOrientation(bool portrait) {
    _fullscreenPortrait = portrait;
    if (portrait) {
      SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
      SystemUiUtil.setImmersiveOverride(true);
    } else {
      SystemUiUtil.setImmersiveOverride(false);
      SystemChrome.setPreferredOrientations([DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
    }
  }

  void _enterFullscreen() {
    setState(() => _fullscreen = true);
    _applyFullscreenOrientation(_videoIsPortrait);
    _pokeControls();
  }

  void _exitFullscreen() {
    setState(() => _fullscreen = false);
    _fullscreenPortrait = false;
    SystemUiUtil.setImmersiveOverride(false);
    // 退出全屏回竖屏（和直播横屏按钮一致）；自动方向在离开播放页时恢复，
    // 否则手机还横着拿时立刻又转回横屏，退出等于没退。
    // 只锁方向：转回竖屏后系统栏自动恢复，不在这里抢先切（否则横屏画面上先闪出状态栏）。
    SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
    _pokeControls();
  }

  /// 离开播放页恢复自动方向和系统栏，不能把整个应用锁在横屏/竖屏。
  void _restoreOrientation() {
    // 离开播放页无条件恢复自动方向（TV/桌面内部跳过）：
    // 退出全屏锁的 portraitUp、全屏锁的横屏都不能带回
    // 详情/首页。系统栏随实际方向走。
    SystemUiUtil.restoreAutoOrientation();
  }

  bool get _progressAvailable => !widget.isLive && (_controller?.value.isInitialized ?? false);

  /// TV：UI 层隐藏时第一次按键只呼出 UI 并聚焦对应控件，
  /// 不执行动作；再次按键（焦点已在控件上）才执行。
  /// 映射：左/右→进度条（直播无进度条→线路钮，无则播放键），
  /// 上→顶栏首项（返回），下→播放键，OK→播放键。
  /// 落焦后下一帧恢复高亮飞移。主题 data 变化只在下一次焦点
  /// 变化时被 dpad 重新解析，不影响已落焦的高亮位置。
  void _clearSnapHighlight() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _snapHighlight) setState(() => _snapHighlight = false);
    });
  }

  void _showControlsAndFocus(FocusNode? target) {
    // 焦点在全屏视频面时瞬移落焦，不从大框飞缩到按钮；
    // 焦点已在控件/面板上时保留正常飞移滑动。
    final snap = EnvUtil.isTV() && _videoNode.hasFocus;
    setState(() {
      _showControls = true;
      if (snap) _snapHighlight = true;
    });
    _scheduleHide();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _stopped || _panelOpen) {
        if (snap) _clearSnapHighlight();
        return;
      }
      final node = (target != null && target.context != null) ? target : _controlNode('play');
      if (node.context != null) {
        node.requestFocus();
      } else {
        _videoNode.requestFocus();
      }
      if (snap) _clearSnapHighlight();
    });
  }

  FocusNode? _hiddenKeyTarget(TraversalDirection? direction) {
    return switch (direction) {
      TraversalDirection.left || TraversalDirection.right =>
        _progressAvailable ? _progressNode : (_servers.length > 1 ? _controlNode('server') : _controlNode('play')),
      TraversalDirection.up => _controlNode('back'),
      TraversalDirection.down => _controlNode('play'),
      null => _controlNode('play'),
    };
  }

  void _togglePlay() {
    if (_error != null) {
      if (EnvUtil.isTV() && _errorNodes.first.context != null) _errorNodes.first.requestFocus();
      return;
    }
    // TV UI 隐藏时 OK 先呼出 UI 并聚焦播放键，不直接暂停/继续。
    if (EnvUtil.isTV() && !_showControls && !_panelOpen && _error == null && !_ended) {
      _showControlsAndFocus(_hiddenKeyTarget(null));
      return;
    }
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) {
      _pokeControls();
      return;
    }
    if (controller.value.isPlaying) {
      unawaited(controller.pause().catchError((_) {}));
      _saveHistory();
      // TV 暂停状态 UI 层一直展示不要消失（见 _syncControlsPin）。
    } else if (_expiryPending || _streamExpired) {
      // 暂停期间流已过期：恢复播放先重解析换新链并续播当前位置，
      // 不拿过期地址硬播到报错。
      unawaited(_refreshStream(_generation));
    } else {
      unawaited(controller.play().catchError((_) {}));
    }
    _pokeControls();
  }

  void _seekBy(int seconds) {
    final controller = _controller;
    if (controller == null || widget.isLive) return;
    final value = controller.value;
    if (!value.isInitialized) return;
    var target = value.position + Duration(seconds: seconds);
    if (target < Duration.zero) target = Duration.zero;
    if (target > value.duration) target = value.duration;
    _setPendingSeek(null); // 用户手动 seek 优先，取消待续播定位
    unawaited(controller.seekTo(target).catchError((_) {}));
    _pokeControls();
  }

  /// 下一集下标（跳过锁定集），没有返回 null。
  int? get _nextEpisodeIndex {
    var next = _index + 1;
    while (next < widget.episodes.length && widget.episodes[next].locked) {
      next++;
    }
    return next < widget.episodes.length ? next : null;
  }

  void _switchEpisode(int delta) => _goToEpisode(_index + delta);

  void _goToEpisode(int index, {bool saveCurrent = true}) {
    if (index < 0 || index >= widget.episodes.length || index == _index) return;
    if (widget.episodes[index].locked) {
      _showToast(S.current.vodEpisodeLocked);
      return;
    }
    if (saveCurrent) _saveHistory();
    _setPendingSeek(null);
    _closePanel(refocus: false);
    setState(() => _index = index);
    widget.onEpisodeChanged?.call(index);
    _play();
    _refocusVideo();
  }

  void _replay() {
    _completedGeneration = -1;
    _setPendingSeek(null);
    setState(() => _ended = false);
    _play(serverId: _serverId);
    _refocusVideo();
  }

  void _switchServer(int delta) {
    if (_servers.length < 2) return;
    final current = _servers.indexWhere((e) => e.id == _serverId);
    final next = (current + delta) % _servers.length;
    _switchServerTo(_servers[next < 0 ? _servers.length - 1 : next].id);
  }

  /// 切线路保留当前进度与倍速，只换播放地址。
  void _switchServerTo(String serverId) {
    if (serverId == _serverId || (_serverId == null && _servers.isNotEmpty && serverId == _servers.first.id)) {
      _closePanel();
      return;
    }
    _saveHistory();
    _keepPendingSeek(_controller?.value.position);
    _closePanel(refocus: false);
    _play(serverId: serverId);
    _refocusVideo();
  }

  void _setSpeed(double speed) {
    setState(() => _speed = speed);
    unawaited(_controller?.setPlaybackSpeed(speed).catchError((_) {}) ?? Future<void>.value());
    // 大屏毛玻璃倍速弹窗选完即关（TV 焦点回倍速钮）；竖屏抽屉保持原行为。
    if (_panelKind == _PanelKind.speed &&
        !(EnvUtil.isMobile && !EnvUtil.isTV() && MediaQuery.orientationOf(context) == Orientation.portrait)) {
      _closePanel();
    } else {
      _pokeControls();
    }
  }

  String get _speedLabel => _speed == 1.0 ? S.current.vodSpeed : '${_speed.toStringAsFixed(1)}x';

  // ---- 续播记录 ----

  /// 写一条续播记录。默认记当前集当前进度；完播指向下一集时
  /// 由调用方指定集与位置。开头几秒不记，避免刚打开就覆盖旧进度。
  void _saveHistory({int? episodeIndex, Duration? position, Duration? duration, bool finished = false, bool force = false}) {
    final ctx = widget.historyContext;
    if (ctx == null || widget.isLive) return;
    final index = episodeIndex ?? _index;
    if (index < 0 || index >= widget.episodes.length) return;
    final episode = widget.episodes[index];
    final pos = position ?? _controller?.value.position ?? Duration.zero;
    final dur = duration ?? _controller?.value.duration ?? Duration.zero;
    if (!force && pos.inSeconds < 5) return;
    // 待续播还没落点时位置在开头附近，不能把旧续播点覆盖掉。
    final pending = _pendingSeek;
    if (!force && pending != null && pos < pending - const Duration(seconds: 10)) return;
    _lastHistorySave = DateTime.now();
    unawaited(
      PlaybackHistory.save(
        PlaybackHistoryEntry(
          sourceId: ctx.sourceId,
          sourceName: ctx.sourceName,
          mediaId: ctx.mediaId,
          playlistId: ctx.playlistId,
          episodeId: episode.id,
          episodeIndex: index,
          episodeLabel: _episodeDisplayLabel(index),
          positionSec: pos.inSeconds,
          durationSec: dur.inSeconds > 0 ? dur.inSeconds : episode.durationSec,
          title: ctx.title,
          cover: ctx.cover,
          coverHeaders: ctx.coverHeaders,
          coverTransform: ctx.coverTransform,
          finished: finished,
        ),
      ),
    );
  }

  // ---- 面板（选集 / 倍速 / 线路各自独立）----

  FocusNode _panelNode(String id) => _panelNodes.putIfAbsent(id, () => FocusNode(debugLabel: 'vod-panel-$id'));

  void _openPanel(_PanelKind kind) {
    if (_panelKind == kind) return;
    _hideTimer?.cancel();
    final snap = EnvUtil.isTV() && _videoNode.hasFocus;
    setState(() {
      _panelKind = kind;
      _showControls = true;
      if (snap) _snapHighlight = true;
    });
    if (snap) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _clearSnapHighlight());
    }
    if (!EnvUtil.isTV()) {
      // 非 TV 大屏选集打开即滚动定位到正在播放集（竖屏抽屉保持原样）。
      if (kind == _PanelKind.episodes && !(EnvUtil.isMobile && MediaQuery.orientationOf(context) == Orientation.portrait)) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _locateCurrentEpisodeInPanel());
      }
      return;
    }
    // 打开即显式聚焦当前集/当前倍速/当前线路：面板是内嵌浮层，
    // autofocus 时机不可靠（焦点还在视频面/控制钮上），必须手动落焦。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _panelKind != kind) return;
      final id = switch (kind) {
        _PanelKind.episodes => 'ep-$_index',
        _PanelKind.speed => 'speed-$_speed',
        _PanelKind.server => 'server-${_serverId ?? (_servers.isNotEmpty ? _servers.first.id : '')}',
      };
      var node = _panelNodes[id];
      if (node == null || node.context == null || !node.canRequestFocus) {
        node = _panelNodes.entries.where((e) => e.value.context != null && e.value.canRequestFocus).firstOrNull?.value;
      }
      node?.requestFocus();
      // 当前集靠后时把聚焦项滚进面板可视区。
      final ctx = node?.context;
      if (ctx != null) {
        Scrollable.ensureVisible(ctx, alignment: 0.5, duration: const Duration(milliseconds: 200), curve: Curves.easeOutCubic);
      }
    });
  }

  /// 选集面板展示顺序：倒序只反转展示，集索引本身不变。
  List<int> get _episodeDisplayOrder {
    final order = List.generate(widget.episodes.length, (i) => i);
    return _episodeDescending ? order.reversed.toList() : order;
  }

  /// 定位当前集：把正在播放集滚进面板可视区；TV 同时落焦到当前集。
  void _locateCurrentEpisodeInPanel() {
    if (!mounted || _panelKind != _PanelKind.episodes) return;
    final id = 'ep-$_index';
    if (EnvUtil.isTV()) _panelNodes[id]?.requestFocus();
    final ctx = _panelKeys[id]?.currentContext ?? _panelNodes[id]?.context;
    if (ctx != null) {
      Scrollable.ensureVisible(ctx, alignment: 0.5, duration: const Duration(milliseconds: 240), curve: Curves.easeOutCubic);
    }
  }

  void _closePanel({bool refocus = true}) {
    if (!_panelOpen) return;
    final kind = _panelKind;
    setState(() => _panelKind = null);
    _pokeControls();
    if (!refocus) return;
    if (EnvUtil.isTV()) {
      // 焦点回打开面板的按钮（选集/倍速/线路），无则播放键。
      final id = switch (kind) {
        _PanelKind.episodes => 'episodes',
        _PanelKind.speed => 'speed',
        _PanelKind.server => 'server',
        null => 'play',
      };
      _showControlsAndFocus(_controlNodes[id] ?? _controlNode('play'));
    } else {
      _refocusVideo();
    }
  }

  /// 面板/倒计时按钮拿走焦点后，把遥控焦点还给视频面。
  /// 竖屏纯触摸不挂焦点，直接跳过。
  void _refocusVideo() {
    if (EnvUtil.isMobile && !EnvUtil.isTV() && MediaQuery.orientationOf(context) == Orientation.portrait) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_stopped && !_panelOpen && _error == null) _videoNode.requestFocus();
    });
  }

  // ---- 手势浮层 / 提示 ----

  void _showHud(IconData icon, String text, {double? value, Duration? autoHide}) {
    _hudTimer?.cancel();
    setState(() {
      _hudIcon = icon;
      _hudText = text;
      _hudValue = value;
    });
    if (autoHide != null) {
      _hudTimer = Timer(autoHide, () {
        if (mounted) setState(() => _hudText = null);
      });
    }
  }

  void _hideHud() {
    _hudTimer?.cancel();
    if (_hudText != null) setState(() => _hudText = null);
  }

  void _showToast(String text, {Duration duration = const Duration(milliseconds: 1600)}) {
    _toastTimer?.cancel();
    setState(() => _toastText = text);
    _toastTimer = Timer(duration, () {
      if (mounted) setState(() => _toastText = null);
    });
  }

  // ---- 触摸手势（手机横竖屏；安卓 TV 不挂）----

  Future<void> _loadBrightnessVolume() async {
    // 亮度只给手机手势：桌面端不调用（Windows 无应用亮度会抛错）；
    // 音量桌面端已去掉，同样不调用系统音量接口。
    if (_touchGestures) {
      try {
        _brightness = await ScreenBrightness().application;
      } catch (_) {}
    }
    if (_volumeEnabled) {
      try {
        _volume = await FlutterVolumeController.getVolume() ?? 0.5;
        // 手势调音量时不弹系统音量条，用自己的浮层；离开页面恢复。
        await FlutterVolumeController.updateShowSystemUI(false);
        _volumeUiHidden = true;
      } catch (_) {}
    }
  }

  void _restoreBrightnessVolume() {
    if (_volumeUiHidden) {
      _volumeUiHidden = false;
      unawaited(FlutterVolumeController.updateShowSystemUI(true).catchError((_) {}));
    }
    // 亮度只作用于本页窗口，离开恢复系统亮度，不影响其他页面。
    if (_brightnessChanged) {
      _brightnessChanged = false;
      unawaited(ScreenBrightness().resetApplicationScreenBrightness().catchError((_) {}));
    }
  }

  void _onHorizontalDragStart(DragStartDetails details) {
    if (widget.isLive || _panelOpen) return;
    final value = _controller?.value;
    if (value == null || !value.isInitialized || value.duration <= Duration.zero) return;
    _draggingSeek = true;
    _dragSeekStartX = details.globalPosition.dx;
    _dragSeekStartPos = value.position;
    _dragSeekTarget = value.position;
    _hideTimer?.cancel();
  }

  void _onHorizontalDragUpdate(DragUpdateDetails details) {
    if (!_draggingSeek) return;
    final value = _controller?.value;
    if (value == null) return;
    final width = MediaQuery.sizeOf(context).width;
    // 整屏滑动跨度：短片至少 60 秒、长片至多 300 秒，手感与片长无关。
    final spanSec = (value.duration.inSeconds * 0.5).clamp(60, 300).toDouble();
    final deltaSec = (details.globalPosition.dx - _dragSeekStartX) / width * spanSec;
    var target = _dragSeekStartPos + Duration(milliseconds: (deltaSec * 1000).round());
    if (target < Duration.zero) target = Duration.zero;
    if (target > value.duration) target = value.duration;
    _dragSeekTarget = target;
    final delta = target.inSeconds - _dragSeekStartPos.inSeconds;
    _showHud(
      delta >= 0 ? Icons.fast_forward : Icons.fast_rewind,
      '${_formatDuration(target)} / ${_formatDuration(value.duration)}  ${delta >= 0 ? '+' : ''}${delta}s',
    );
  }

  void _onHorizontalDragEnd(DragEndDetails details) {
    if (!_draggingSeek) return;
    _draggingSeek = false;
    _setPendingSeek(null);
    unawaited(_controller?.seekTo(_dragSeekTarget).catchError((_) {}) ?? Future<void>.value());
    _saveHistory(position: _dragSeekTarget);
    _hideHud();
    if (_showControls) _pokeControls();
  }

  void _onHorizontalDragCancel() {
    _draggingSeek = false;
    _hideHud();
  }

  void _onVerticalDragStart(DragStartDetails details) {
    if (_panelOpen) return;
    final width = MediaQuery.sizeOf(context).width;
    _verticalKind = details.localPosition.dx < width / 2 ? 1 : 2;
    // 左侧亮度手势仅手机、右侧音量桌面不启用；桌面鼠标上下拖动不调亮度/音量。
    if ((_verticalKind == 1 && !_touchGestures) || (_verticalKind == 2 && !_volumeEnabled)) {
      _verticalKind = 0;
      return;
    }
    // 首次手势前若还没读到系统值，补读一次，避免从默认值跳变。
    if ((_verticalKind == 1 && _brightness == null) || (_verticalKind == 2 && _volume == null)) {
      unawaited(_loadBrightnessVolume());
    }
  }

  void _onVerticalDragUpdate(DragUpdateDetails details) {
    if (_verticalKind == 0 || _panelOpen) return;
    final height = MediaQuery.sizeOf(context).height;
    final delta = -details.delta.dy / (height * 0.7);
    if (_verticalKind == 1) {
      if (!_touchGestures) return;
      final next = ((_brightness ?? 0.5) + delta).clamp(0.0, 1.0);
      if ((next - (_brightness ?? 0.5)).abs() < 0.005 && _brightness != null) return;
      _brightness = next;
      _brightnessChanged = true;
      unawaited(ScreenBrightness().setApplicationScreenBrightness(next).catchError((_) {}));
      _showHud(Icons.light_mode, S.current.vodBrightness((next * 100).round()), value: next);
    } else {
      if (!_volumeEnabled) return;
      final next = ((_volume ?? 0.5) + delta).clamp(0.0, 1.0);
      if ((next - (_volume ?? 0.5)).abs() < 0.005 && _volume != null) return;
      _volume = next;
      unawaited(FlutterVolumeController.setVolume(next).catchError((_) {}));
      _showHud(next == 0 ? Icons.volume_off : Icons.volume_up, S.current.vodVolume((next * 100).round()), value: next);
    }
  }

  void _onVerticalDragEnd(DragEndDetails details) {
    _verticalKind = 0;
    _hudTimer?.cancel();
    _hudTimer = Timer(const Duration(milliseconds: 500), () {
      if (mounted) setState(() => _hudText = null);
    });
  }

  void _onLongPressStart(LongPressStartDetails details) {
    if (widget.isLive || _panelOpen) return;
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;
    _longPressSpeed = true;
    const temp = 2.0;
    unawaited(controller.setPlaybackSpeed(temp).catchError((_) {}));
    _showHud(Icons.fast_forward, S.current.vodFastForwarding(temp));
  }

  void _onLongPressEnd(LongPressEndDetails details) => _endLongPressSpeed();

  void _endLongPressSpeed() {
    if (!_longPressSpeed) return;
    _longPressSpeed = false;
    unawaited(_controller?.setPlaybackSpeed(_speed).catchError((_) {}) ?? Future<void>.value());
    _hideHud();
  }

  // ---- 遥控（安卓 TV / 横屏方向键）----

  /// 只计数不消费：方向键仍由视频面焦点处理，
  /// 这里记录连发次数决定本次 seek 步进。
  bool _onHardwareKey(KeyEvent event) {
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowLeft || key == LogicalKeyboardKey.arrowRight) {
      if (event is KeyDownEvent) {
        _arrowKey = key;
        _arrowRepeat = 0;
      } else if (event is KeyRepeatEvent && key == _arrowKey) {
        _arrowRepeat++;
      } else if (event is KeyUpEvent && key == _arrowKey) {
        _arrowKey = null;
        _arrowRepeat = 0;
      }
    }
    // 桌面不占焦点，播放快捷键直接走硬件键盘：空格暂停/继续、
    // 左右快退/快进（直播切线路）、上下切集、Esc 关面板/退全屏/返回，
    // 数字/媒体/菜单键复用页面级处理。TV 走遥控焦点，手机走触摸。
    if (EnvUtil.isTV() || EnvUtil.isMobile || _stopped) return false;
    if (event is KeyUpEvent) return false;
    if (key == LogicalKeyboardKey.escape) {
      if (event is! KeyDownEvent) return true;
      if (_panelOpen) {
        _closePanel();
      } else if (_desktopWindow?.isFullScreen ?? false) {
        // 全屏中 Esc 先退全屏（主流桌面播放器行为），再按一次才返回。
        _toggleDesktopFullscreen();
      } else if (mounted && Navigator.of(context).canPop()) {
        Navigator.of(context).pop();
      }
      return true;
    }
    if (_panelOpen) return false;
    // Z 循环画面缩放（桌面影视专属，与现有快捷键不冲突）。
    if (key == LogicalKeyboardKey.keyZ && !widget.isLive) {
      if (event is KeyDownEvent) _cyclePictureScale();
      return true;
    }
    if (key == LogicalKeyboardKey.space || key == LogicalKeyboardKey.enter) {
      if (event is KeyDownEvent && _error == null && !_ended) _togglePlay();
      return true;
    }
    switch (key) {
      case LogicalKeyboardKey.arrowLeft:
        if (_error == null && !_ended) widget.isLive ? _switchServer(-1) : _remoteSeek(-1);
        return true;
      case LogicalKeyboardKey.arrowRight:
        if (_error == null && !_ended) widget.isLive ? _switchServer(1) : _remoteSeek(1);
        return true;
      case LogicalKeyboardKey.arrowUp:
        if (event is KeyDownEvent) _switchEpisode(-1);
        return true;
      case LogicalKeyboardKey.arrowDown:
        if (event is KeyDownEvent) _switchEpisode(1);
        return true;
      default:
        return _onPageKeyEvent(_videoNode, event) == KeyEventResult.handled;
    }
  }

  /// 长按左右的 seek 步进：点按 10 秒，连发越久步进越大。
  int get _remoteSeekStep => switch (_arrowRepeat) {
    <= 3 => 10,
    <= 7 => 20,
    <= 13 => 30,
    <= 21 => 45,
    _ => 60,
  };

  void _remoteSeek(int direction) {
    final step = _remoteSeekStep;
    _seekBy(direction * step);
    final value = _controller?.value;
    if (value != null && value.isInitialized) {
      var target = value.position + Duration(seconds: direction * step);
      if (target < Duration.zero) target = Duration.zero;
      if (target > value.duration) target = value.duration;
      _showHud(
        direction > 0 ? Icons.fast_forward : Icons.fast_rewind,
        S.current.vodSeekSeconds(direction > 0 ? '+' : '-', step, _formatDuration(target)),
        autoHide: const Duration(milliseconds: 900),
      );
    }
  }

  /// 菜单键/数字键/媒体键不在方向键集里，页面级监听处理，
  /// 其余按键放行给方向键焦点。直播数字键选台在直播页，
  /// 这里只在影视点播选集，互不冲突。
  KeyEventResult _onPageKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.contextMenu) {
      _panelOpen
          ? _closePanel()
          : _openPanel(widget.isLive ? _PanelKind.server : (widget.episodes.length > 1 ? _PanelKind.episodes : _PanelKind.speed));
      return KeyEventResult.handled;
    }
    if (_panelOpen) return KeyEventResult.ignored;
    if (key == LogicalKeyboardKey.mediaFastForward && !widget.isLive) {
      _seekBy(30);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.mediaRewind && !widget.isLive) {
      _seekBy(-30);
      return KeyEventResult.handled;
    }
    // 主键盘数字与小键盘数字都认（不同遥控器固件映射不一）。
    final numpad = {
      LogicalKeyboardKey.numpad0: '0',
      LogicalKeyboardKey.numpad1: '1',
      LogicalKeyboardKey.numpad2: '2',
      LogicalKeyboardKey.numpad3: '3',
      LogicalKeyboardKey.numpad4: '4',
      LogicalKeyboardKey.numpad5: '5',
      LogicalKeyboardKey.numpad6: '6',
      LogicalKeyboardKey.numpad7: '7',
      LogicalKeyboardKey.numpad8: '8',
      LogicalKeyboardKey.numpad9: '9',
    };
    final label = numpad[key] ?? key.keyLabel;
    if (!widget.isLive && widget.episodes.length > 1 && label.length == 1 && '0123456789'.contains(label)) {
      _handleDigitInput(label);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _handleDigitInput(String digit) {
    if (digit == '0' && _digitText.isEmpty) return;
    if (_digitText.length >= 4) return;
    _digitTimer?.cancel();
    setState(() => _digitText += digit);
    // 输入停顿后跳转，和直播数字选台同一节奏。
    _digitTimer = Timer(const Duration(milliseconds: 1500), _jumpToDigitEpisode);
  }

  void _jumpToDigitEpisode() {
    final text = _digitText;
    setState(() => _digitText = '');
    final number = int.tryParse(text);
    if (number == null) return;
    // 优先按集号匹配（季/特别篇集号可能与下标不一致），其次按序号。
    var index = widget.episodes.indexWhere((e) => e.episodeNumber != null && e.episodeNumber!.round() == number);
    if (index < 0 && number >= 1 && number <= widget.episodes.length) index = number - 1;
    if (index < 0) {
      _showToast(S.current.vodEpisodeNotFound(number));
      return;
    }
    if (widget.episodes[index].locked) {
      _showToast(S.current.vodEpisodeNumberLocked(number));
      return;
    }
    _showToast(_episodeDisplayLabel(index));
    _goToEpisode(index);
  }

  /// 取消本次自动连播（片尾倒计时卡上的按钮）。
  void _cancelAutoNext() {
    setState(() => _autoNextCancelledGeneration = _generation);
    _showToast(S.current.vodAutoNextCancelled);
    _refocusVideo();
  }

  String _formatDuration(Duration duration) {
    final hours = duration.inHours;
    final minutes = duration.inMinutes.remainder(60).toString().padLeft(2, '0');
    final seconds = duration.inSeconds.remainder(60).toString().padLeft(2, '0');
    return hours > 0 ? '$hours:$minutes:$seconds' : '$minutes:$seconds';
  }

  @override
  Widget build(BuildContext context) {
    final form = vodFormOf(context);
    final controller = _controller;
    final value = controller?.value;
    final buffering = value != null && value.isInitialized && value.isPlaying && value.isBuffering;
    _syncBufferingAnimation(buffering && !_loading && _error == null && !_ended && !widget.isLive);
    final rawStage = Stack(
      fit: StackFit.expand,
      children: [
        // 舞台底色纯黑：加载/出错/黑边时不带主题色。
        const Positioned.fill(child: ColoredBox(color: Colors.black)),
        if (controller != null && value != null && value.isInitialized)
          // 桌面画面缩放只缩画面层：宽高同比例内缩居中、周围黑边，
          // 控制层/手势层在上层保持全窗。非桌面恒 100%，与原来一致。
          // Tween 首帧 begin=end，恢复记忆档位时不播动画，切换才平滑过渡。
          Center(
            child: TweenAnimationBuilder<double>(
              tween: Tween(end: _isDesktop && !widget.isLive ? _pictureScale : 1.0),
              duration: VodMotion.duration(context, const Duration(milliseconds: 200)),
              curve: VodMotion.curve,
              // Transform 只做视觉缩放、不改布局约束，画面宽高比不被拉变形。
              builder: (context, scale, child) => Transform.scale(scale: scale, child: child),
              child: AspectRatio(aspectRatio: value.aspectRatio == 0 ? 16 / 9 : value.aspectRatio, child: VideoPlayer(controller)),
            ),
          ),
        // 雪花占位只在首帧未出时显示（与直播一致）：吉祥物电视图 +
        // 动态雪花，不再放中心大 loading。播放中缓冲保留已有画面，
        // 不盖雪花，提示落在进度条扫光循环。控制层在其上层。
        if (_loading) _buildLoading(),
        // 非 TV 暂停大图标（缓冲保留画面，提示在进度条扫光）：
        // 纯视觉不拦截触摸，暂停/继续走双击与控制条播放键。
        if (!form.isTv && value != null && value.isInitialized && !_loading && !buffering && _error == null && !_ended)
          Center(
            child: IgnorePointer(
              child: AnimatedScale(
                scale: value.isPlaying ? 0.8 : 1.0,
                duration: VodMotion.duration(context, VodMotion.normal),
                curve: VodMotion.curve,
                child: AnimatedOpacity(
                  opacity: value.isPlaying ? 0 : 1,
                  duration: VodMotion.duration(context, VodMotion.fast),
                  child: Container(
                    width: form.isTv ? 96 : 78,
                    height: form.isTv ? 96 : 78,
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.45),
                      shape: BoxShape.circle,
                      border: Border.all(color: VodColors.accent.withValues(alpha: 0.35)),
                    ),
                    child: Icon(Icons.play_arrow, size: form.isTv ? 52 : 42, color: VodColors.cream),
                  ),
                ),
              ),
            ),
          ),
        // 手势层在画面之上、控制条之下：点按钮/拖进度只命中上层控件，
        // 不会穿透触发显隐或暂停；点画面空白才走单击/双击/滑动手势。
        _buildGestureLayer(form),
        if (_error != null) _buildError(form),
        if (_ended && _error == null) _buildEnded(form),
        // 控制层淡入淡出，顶栏上滑、底栏下滑（位移在各栏内按 t 施加）；
        // 隐藏时不拦截触摸。出错/播完时整层撤下，只留占位上的
        // 重试/重播等按钮，遥控焦点不会困在控制条里回不去；
        // 面板打开时排除控制条焦点，焦点只在面板内移动。
        if (_error == null && !_ended)
          ExcludeFocus(
            // UI 隐藏时一并排除焦点：高亮层在根部 Overlay，不随
            // 控制层淡出，焦点残留在进度条/按钮上会留一个空框。
            excluding: _panelOpen || (EnvUtil.isTV() && !_showControls),
            child: IgnorePointer(
              ignoring: !_showControls,
              child: TweenAnimationBuilder<double>(
                tween: Tween(end: _showControls ? 1 : 0),
                duration: VodMotion.duration(context, VodMotion.normal),
                curve: VodMotion.curve,
                builder: (context, t, _) => form.isPortrait ? _buildPortraitControls(value, t) : _buildLargeControls(value, form, t),
              ),
            ),
          ),
        _buildHud(form),
        _buildDigitToast(form),
        if (_autoNextVisible(value)) _buildAutoNextCard(value!, form),
        if (_panelOpen) _buildPanel(form),
      ],
    );
    // TV 高亮主题与根部一致，仅 _snapHighlight 那一帧 duration 为零：
    // UI 隐藏时第一键落焦直接出现在目标控件，不从全屏大框飞缩。
    final stage = EnvUtil.isTV()
        ? DpadHighlightTheme(
            data: DpadHighlight(
              duration: _snapHighlight ? Duration.zero : const Duration(milliseconds: 240),
              curve: Curves.easeOutCubic,
              padding: const EdgeInsets.all(1),
              nudgeOffset: 8,
              effects: [
                DpadHighlightSpotlightEffect(color: AppTheme.accent, opacity: 0.16),
                DpadHighlightRingEffect(color: AppTheme.accent, width: 2, pressedScale: 0.98),
              ],
            ),
            child: rawStage,
          )
        : rawStage;
    return PopScope(
      // 面板打开时返回键先关面板；否则返回一按下就停声，
      // 不等页面销毁和返回动画结束。
      canPop: !_panelOpen,
      onPopInvokedWithResult: (didPop, _) {
        // V仔全屏展开时这次返回先收悬浮窗，面板不连带关闭。
        if (!didPop && AiAssistantOverlay.instance.isOpen) return;
        if (didPop) {
          _shutdown();
        } else if (_panelOpen) {
          _closePanel();
        }
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: _onPageKeyEvent,
          child: form.isPortrait
              // 竖屏纯触摸，不挂遥控焦点；手势在 stage 内的手势层。
              ? stage
              // 横屏/TV：视频面接遥控方向键与确认键。
              // excludeChildFocus 必须关：控制条按钮是视频面的子件，
              // 默认排除会让遥控永远进不了控制条。
              : AppFocusable(
                  focusNode: _videoNode,
                  autofocus: true,
                  tapToSelect: false,
                  excludeChildFocus: false,
                  onSelect: _togglePlay,
                  onDirection: _onVideoDirection,
                  effects: const [],
                  highlight: DpadHighlight.none,
                  child: stage,
                ),
        ),
      ),
    );
  }

  /// 画面手势层。手机横竖屏统一：单击显隐控制条、双击暂停/继续、
  /// 左右滑调进度、长按倍速；横屏另有左亮度/右音量上下滑。
  /// 原横屏单击暂停改为双击暂停（与竖屏及主流播放器一致），
  /// 快进快退靠左右滑进度与长按倍速（无 ±10 秒按钮）。
  /// 拖动/长按识别成功后单击自动取消，不会误触显隐；
  /// 安卓 TV 不挂触摸手势，只留点按呼出控制条作鼠标兜底。
  Widget _buildGestureLayer(VodForm form) {
    if (form.isTv) {
      return Positioned.fill(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {
            if (!_panelOpen) _pokeControls();
          },
        ),
      );
    }
    return Positioned.fill(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _toggleControlsVisibility,
        onDoubleTap: _panelOpen ? null : (_ended ? _replay : _togglePlay),
        onHorizontalDragStart: _onHorizontalDragStart,
        onHorizontalDragUpdate: _onHorizontalDragUpdate,
        onHorizontalDragEnd: _onHorizontalDragEnd,
        onHorizontalDragCancel: _onHorizontalDragCancel,
        onVerticalDragStart: form.isPortrait ? null : _onVerticalDragStart,
        onVerticalDragUpdate: form.isPortrait ? null : _onVerticalDragUpdate,
        onVerticalDragEnd: form.isPortrait ? null : _onVerticalDragEnd,
        onVerticalDragCancel: form.isPortrait ? null : () => _verticalKind = 0,
        onLongPressStart: _onLongPressStart,
        onLongPressEnd: _onLongPressEnd,
        onLongPressCancel: _endLongPressSpeed,
      ),
    );
  }

  /// 视频面遥控方向键。TV 控制条隐藏时第一键只呼出 UI 并落焦，
  /// 显示时上下移动焦点（上→顶栏首项、下→播放键），不切集；
  /// 左右快退/快进（直播切线路）。非 TV 保持原有上下切集。
  bool _onVideoDirection(TraversalDirection direction) {
    if (_error != null) {
      // 焦点若还在视频面，方向键先把焦点送进报错层按钮。
      if (EnvUtil.isTV() && _errorNodes.first.context != null) _errorNodes.first.requestFocus();
      return true;
    }
    if (_panelOpen || _ended) return true;
    // TV UI 隐藏时方向键先呼出 UI 并聚焦对应控件，不执行动作；
    // 焦点落到控件后再次按键才执行（进度条左右 seek、按钮移动/确认）。
    if (EnvUtil.isTV() && !_showControls) {
      _showControlsAndFocus(_hiddenKeyTarget(direction));
      return true;
    }
    if (EnvUtil.isTV() && (direction == TraversalDirection.up || direction == TraversalDirection.down)) {
      // TV 上下只移动焦点，不切集。
      _showControlsAndFocus(_hiddenKeyTarget(direction));
      return true;
    }
    if (!EnvUtil.isTV() && _showControls && direction == TraversalDirection.down && _bottomFocusOrder.isNotEmpty) {
      _bottomFocusOrder.first.requestFocus();
      _pokeControls();
      return true;
    }
    switch (direction) {
      case TraversalDirection.left:
        widget.isLive ? _switchServer(-1) : _remoteSeek(-1);
      case TraversalDirection.right:
        widget.isLive ? _switchServer(1) : _remoteSeek(1);
      case TraversalDirection.up:
        _switchEpisode(-1);
      case TraversalDirection.down:
        _switchEpisode(1);
    }
    // 切集/切线路到边界无动作时也要呼出控制条。
    _pokeControls();
    return true;
  }

  /// 月夜电视占位图 + 语义徽标，错误/播完共用。
  Widget _stateBadge({required double size, required IconData icon, Color? badgeColor}) {
    return Stack(
      clipBehavior: Clip.none,
      children: [
        VodPlaceholderImage(asset: VodPlaceholders.empty, width: size, height: size, radius: 20, cacheWidth: 480),
        Positioned(
          right: -10,
          bottom: -10,
          child: Container(
            padding: const EdgeInsets.all(7),
            decoration: BoxDecoration(color: badgeColor ?? VodColors.brandRed, shape: BoxShape.circle),
            child: Icon(icon, size: 18, color: VodColors.cream),
          ),
        ),
      ],
    );
  }

  /// 首帧未出占位：复用直播的吉祥物电视雪花图 + 动态雪花
  /// （VideoHoldBg），底部文案带集名；无中心大 loading。
  /// 播放中缓冲不用雪花，保留已有画面，进度条扫光循环提示。
  /// 影视强制品牌图，不跟随必应背景设置。
  Widget _buildLoading() {
    return const IgnorePointer(child: VideoHoldBg(toastString: ''));
  }

  /// TV 报错层按钮：显式焦点节点 + 方向键在重试/返回间移动，
  /// 视觉与 VodChip 一致，焦点由飞移高亮贴边呈现。
  Widget _errorButton({
    required int index,
    required String title,
    required IconData icon,
    bool selected = false,
    required VoidCallback onTap,
  }) {
    return AppFocusable(
      focusNode: _errorNodes[index],
      focusRadius: 999,
      tapToSelect: false,
      semanticLabel: title,
      onSelect: onTap,
      onDirection: (direction) => _onErrorDirection(index, direction),
      builder: (context, state, child) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 9),
          decoration: BoxDecoration(
            color: selected
                ? VodColors.brandRedBright
                : state.focused
                ? VodColors.surfaceHigh
                : VodColors.surface,
            borderRadius: BorderRadius.circular(999),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 16, color: selected || state.focused ? Colors.white : VodColors.textSecondary),
              const SizedBox(width: 6),
              Text(
                title,
                style: TextStyle(
                  color: selected || state.focused ? Colors.white : VodColors.textSecondary,
                  fontSize: 17,
                  height: 1.3,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
                ),
              ),
            ],
          ),
        ),
      ),
      child: const SizedBox.shrink(),
    );
  }

  /// 错误占位：月夜电视占位图 + 断网徽标 + 原因 + 重试/返回。
  Widget _buildError(VodForm form) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 36),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _stateBadge(size: form.isTv ? 200 : 160, icon: Icons.cloud_off_outlined),
            const SizedBox(height: 20),
            Text(
              S.current.vodPlaybackFailed,
              style: TextStyle(fontSize: form.isTv ? 25 : 19, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: Text(
                _error!,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: form.isTv ? 16 : 13, color: VodColors.textSecondary, height: 1.5),
              ),
            ),
            const SizedBox(height: 22),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (form.isTv) ...[
                  _errorButton(
                    index: 0,
                    title: S.current.vodRetry,
                    icon: Icons.refresh,
                    onTap: () {
                      _keepPendingSeek(_controller?.value.position);
                      _play(serverId: _serverId);
                    },
                  ),
                  const SizedBox(width: 12),
                  _errorButton(index: 1, title: S.current.vodBack, icon: Icons.arrow_back, onTap: () => Navigator.of(context).maybePop()),
                ] else ...[
                  VodChip(
                    title: S.current.vodRetry,
                    icon: Icons.refresh,
                    autofocus: form.usesRemoteFocus,
                    onTap: () {
                      _keepPendingSeek(_controller?.value.position);
                      _play(serverId: _serverId);
                    },
                  ),
                  const SizedBox(width: 12),
                  VodChip(title: S.current.vodBack, icon: Icons.arrow_back, onTap: () => Navigator.of(context).maybePop()),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// 播完占位：月夜电视占位图 + 完成徽标 + 重播/下一集。
  Widget _buildEnded(VodForm form) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _stateBadge(size: form.isTv ? 200 : 160, icon: Icons.check),
          const SizedBox(height: 20),
          Text(
            S.current.vodFinishedPlaying,
            style: TextStyle(fontSize: form.isTv ? 25 : 19, fontWeight: FontWeight.w700),
          ),
          if (widget.episodes.length > 1) ...[
            const SizedBox(height: 5),
            Text(
              _episodeDisplayLabel(_index),
              style: TextStyle(fontSize: form.isTv ? 16 : 13, color: VodColors.textSecondary),
            ),
          ],
          const SizedBox(height: 22),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              VodChip(
                title: S.current.vodReplay,
                icon: Icons.replay,
                autofocus: form.usesRemoteFocus,
                grabFocus: form.isTv,
                onTap: _replay,
              ),
              if (_nextEpisodeIndex != null) ...[
                const SizedBox(width: 12),
                VodChip(
                  title: S.current.vodPlayNextEpisode,
                  icon: Icons.skip_next,
                  onTap: () => _goToEpisode(_nextEpisodeIndex!, saveCurrent: false),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  /// 手势/遥控浮层胶囊：进度预览、亮度、音量、倍速、快进共用。
  Widget _buildHud(VodForm form) {
    return IgnorePointer(
      child: Center(
        child: AnimatedOpacity(
          opacity: _hudText == null ? 0 : 1,
          duration: VodMotion.duration(context, VodMotion.fast),
          child: AnimatedScale(
            scale: _hudText == null ? 0.92 : 1.0,
            duration: VodMotion.duration(context, VodMotion.fast),
            curve: VodMotion.curve,
            child: Container(
              padding: EdgeInsets.symmetric(horizontal: form.isTv ? 28 : 20, vertical: form.isTv ? 16 : 12),
              decoration: BoxDecoration(
                color: VodColors.surface.withValues(alpha: 0.88),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: VodColors.accent.withValues(alpha: 0.25)),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (_hudIcon != null) ...[
                        Icon(_hudIcon, color: VodColors.cream, size: form.isTv ? 30 : 24),
                        const SizedBox(width: 10),
                      ],
                      Text(
                        _hudText ?? '',
                        style: TextStyle(fontSize: form.isTv ? 24 : 17, fontWeight: FontWeight.w700),
                      ),
                    ],
                  ),
                  if (_hudValue != null) ...[
                    const SizedBox(height: 10),
                    SizedBox(
                      width: 160,
                      child: AppLoadingBar(value: _hudValue!.clamp(0.0, 1.0), height: 4, trackColor: Colors.white24),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 数字选集输入与短提示，顶部居中大字。
  Widget _buildDigitToast(VodForm form) {
    final text = _digitText.isNotEmpty ? S.current.vodEpisodeNumber(_digitText) : _toastText;
    return IgnorePointer(
      child: Align(
        alignment: Alignment.topCenter,
        child: Padding(
          padding: EdgeInsets.only(top: form.isTv ? 72 : 56),
          child: AnimatedSlide(
            offset: text == null ? const Offset(0, -0.6) : Offset.zero,
            duration: VodMotion.duration(context, VodMotion.fast),
            curve: VodMotion.curve,
            child: AnimatedOpacity(
              opacity: text == null ? 0 : 1,
              duration: VodMotion.duration(context, VodMotion.fast),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 10),
                decoration: BoxDecoration(
                  color: VodColors.surface.withValues(alpha: 0.88),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: VodColors.accent.withValues(alpha: 0.45)),
                ),
                child: Text(
                  text ?? '',
                  style: TextStyle(fontSize: form.isTv ? 34 : 24, fontWeight: FontWeight.w800),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 片尾约 8 秒的自动下一集倒计时是否显示。
  bool _autoNextVisible(VideoPlayerValue? value) {
    if (widget.isLive || _panelOpen || _ended || _error != null) return false;
    if (value == null || !value.isInitialized || !value.isPlaying) return false;
    if (_nextEpisodeIndex == null || _autoNextCancelledGeneration == _generation) return false;
    if (value.duration <= Duration.zero) return false;
    final remaining = value.duration - value.position;
    return remaining > Duration.zero && remaining <= const Duration(seconds: 8);
  }

  Widget _buildAutoNextCard(VideoPlayerValue value, VodForm form) {
    final next = _nextEpisodeIndex!;
    final remainingSec = (value.duration - value.position).inSeconds + 1;
    return Positioned(
      right: form.isPortrait ? 16 : form.pagePadding,
      bottom: form.isPortrait ? 128 : (form.isTv ? 150 : 118),
      child: VodFadeSlideIn(
        child: Container(
          padding: const EdgeInsets.fromLTRB(18, 14, 14, 14),
          decoration: BoxDecoration(
            color: VodColors.surface.withValues(alpha: 0.94),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: VodColors.accent.withValues(alpha: 0.25)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    S.current.vodNextEpisodeIn(remainingSec),
                    style: TextStyle(fontSize: form.isTv ? 19 : 15, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    _episodeDisplayLabel(next),
                    style: TextStyle(fontSize: form.isTv ? 16 : 13, color: VodColors.textSecondary),
                  ),
                ],
              ),
              const SizedBox(width: 16),
              // 安卓 TV 上自动聚焦取消按钮，确认键即可取消；
              // 取消或切集后焦点还给视频面。
              VodChip(title: S.current.dialogCancel, autofocus: form.isTv, grabFocus: form.isTv, onTap: _cancelAutoNext),
            ],
          ),
        ),
      ),
    );
  }

  // ---- 控制条（顶栏 + 底栏，三形态共用一套按钮样式）----

  FocusNode _controlNode(String id) => _controlNodes.putIfAbsent(id, () => FocusNode(debugLabel: 'vod-control-$id'));

  void _onControlFocusChange(bool focused) {
    _controlsFocusCount += focused ? 1 : -1;
    if (_controlsFocusCount < 0) _controlsFocusCount = 0;
    // 焦点在控制条上移动时刷新隐藏计时，配合 _scheduleHide 的
    // 焦点常驻规则，遥控操作中途控制条不会消失。
    if (focused) _pokeControls();
  }

  /// 控制条按钮的方向键：左右按登记顺序在本行移动，上下在顶/底行
  /// 之间跳（按序号对齐），顶行再上、底行再下回到视频面。
  /// 全程确定性顺序，不靠几何推测。
  bool _onControlDirection({
    required List<FocusNode> row,
    required bool isTop,
    required FocusNode node,
    required TraversalDirection direction,
  }) {
    _pokeControls();
    final index = row.indexOf(node);
    switch (direction) {
      case TraversalDirection.left:
        if (index > 0) row[index - 1].requestFocus();
      case TraversalDirection.right:
        if (index >= 0 && index < row.length - 1) row[index + 1].requestFocus();
      case TraversalDirection.up:
        if (isTop) {
          _videoNode.requestFocus();
        } else if (EnvUtil.isTV() && _progressAvailable) {
          _progressNode.requestFocus();
        } else if (_topFocusOrder.isNotEmpty) {
          _topFocusOrder[index.clamp(0, _topFocusOrder.length - 1)].requestFocus();
        }
      case TraversalDirection.down:
        if (!isTop) {
          _videoNode.requestFocus();
        } else if (EnvUtil.isTV() && _progressAvailable) {
          _progressNode.requestFocus();
        } else if (_bottomFocusOrder.isNotEmpty) {
          _bottomFocusOrder[index.clamp(0, _bottomFocusOrder.length - 1)].requestFocus();
        }
    }
    return true;
  }

  /// TV 进度条遥控：左/右 seek（长按连发步进同视频面），
  /// 上回顶栏、下回底栏播放键，OK 暂停/继续；每次按键重置自动隐藏。
  bool _onProgressDirection(TraversalDirection direction) {
    _pokeControls();
    switch (direction) {
      case TraversalDirection.left:
        _remoteSeek(-1);
      case TraversalDirection.right:
        _remoteSeek(1);
      case TraversalDirection.up:
        if (_topFocusOrder.isNotEmpty) {
          _topFocusOrder.first.requestFocus();
        } else {
          _videoNode.requestFocus();
        }
      case TraversalDirection.down:
        _controlNode('play').requestFocus();
    }
    return true;
  }

  /// 控制条统一按钮：一套 Material 图标、统一圆底衬（半透明白），
  /// 主播放键非 TV 主题色实心大圆、TV 保持深色半透（纯主题色只给
  /// 选中态）；TV 遥控焦点由飞移高亮呈现，桌面悬停无框，
  /// 一眼可见。竖屏纯触摸（按压缩放），横屏/TV 可遥控聚焦，
  /// 同时保留触摸点击。禁用态不登记进焦点顺序。
  Widget _controlButton({
    required String id,
    required VodForm form,
    required List<FocusNode> row,
    required bool isTop,
    IconData? icon,
    String? label,
    bool pill = false,
    bool primary = false,
    String? tooltip,
    VoidCallback? onPressed,
  }) {
    final enabled = onPressed != null;
    final node = _controlNode(id);
    if (enabled && form.usesRemoteFocus && !row.contains(node)) row.add(node);
    final height = primary
        ? (form.isTv
              ? 64.0
              : form.isPortrait
              ? 54.0
              : 56.0)
        : (form.isTv ? 52.0 : 46.0);
    final iconSize = primary ? (form.isTv ? 34.0 : 28.0) : (form.isTv ? 27.0 : 23.0);
    final fg = enabled ? Colors.white : Colors.white38;

    Widget visual(bool focused, bool pressed) {
      // 主播放键：非 TV（手机竖/横屏、桌面）主题色实心高亮；
      // 真 TV 深色半透。用 EnvUtil.isTV() 判，桌面 form 归 tv 形态不误判。
      final hovered = focused && !EnvUtil.isTV();
      final bg = primary && !EnvUtil.isTV()
          ? VodColors.brandRedBright
          : Colors.white.withValues(alpha: hovered ? (primary ? 0.28 : 0.22) : (primary ? 0.18 : 0.12));
      return AnimatedScale(
        scale: pressed ? 0.94 : (focused && !form.usesRemoteFocus ? 1.08 : 1.0),
        duration: VodMotion.duration(context, const Duration(milliseconds: 160)),
        curve: VodMotion.curve,
        child: AnimatedContainer(
          duration: VodMotion.duration(context, VodMotion.fast),
          curve: VodMotion.curve,
          height: height,
          constraints: pill ? null : BoxConstraints(minWidth: height),
          padding: pill ? EdgeInsets.symmetric(horizontal: form.isTv ? 20 : 15) : EdgeInsets.zero,
          decoration: BoxDecoration(
            color: enabled ? bg : bg.withValues(alpha: 0.30),
            borderRadius: BorderRadius.circular(999),
            // 辉光只给 TV 聚焦；键鼠悬停靠微放大 + 淡填充，不带辉光。
            boxShadow: focused && EnvUtil.isTV() ? [BoxShadow(color: AppTheme.accent.withValues(alpha: 0.35), blurRadius: 10)] : null,
          ),
          child: label == null
              ? Icon(icon, size: iconSize, color: fg)
              : IconLabel(
                  icon: icon,
                  iconSize: iconSize,
                  gap: 7,
                  label: label,
                  style: TextStyle(fontSize: form.isTv ? 17 : 14, fontWeight: FontWeight.w700, color: fg),
                ),
        ),
      );
    }

    final semanticLabel = tooltip ?? label ?? '';
    if (form.isPortrait) {
      return Semantics(
        button: true,
        label: semanticLabel,
        enabled: enabled,
        child: VodPressable(
          pressedScale: 0.92,
          enabled: enabled,
          child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: onPressed, child: visual(false, false)),
        ),
      );
    }
    return Semantics(
      button: true,
      label: semanticLabel,
      enabled: enabled,
      child: AppFocusable(
        focusNode: node,
        focusRadius: 999,
        // 控制按钮自带显式高亮（与选集面板条目同款）：只靠舞台局部
        // DpadHighlightTheme 解析时 TV 焦点框不显示，显式给出胶囊框
        // （spotlight + 2px 环、外扩 1 骑按钮边缘）保证微光+放大+框齐全。
        // snap 那一帧 duration 为零，呼出 UI 时框直接落在按钮上不飞缩；
        // 非 TV 分支不使用 highlight，悬停呈现不变。
        highlight: DpadHighlight(
          duration: _snapHighlight ? Duration.zero : const Duration(milliseconds: 240),
          curve: Curves.easeOutCubic,
          padding: const EdgeInsets.all(1),
          nudgeOffset: 8,
          effects: [
            DpadHighlightSpotlightEffect(color: AppTheme.accent, opacity: 0.16, borderRadius: 999),
            DpadHighlightRingEffect(color: AppTheme.accent, width: 2, pressedScale: 0.98, borderRadius: 999),
          ],
        ),
        enabled: enabled,
        tapToSelect: false,
        semanticLabel: semanticLabel.isEmpty ? null : semanticLabel,
        onSelect: onPressed,
        onFocusChange: _onControlFocusChange,
        onDirection: (direction) => _onControlDirection(row: row, isTop: isTop, node: node, direction: direction),
        builder: (context, state, child) =>
            GestureDetector(behavior: HitTestBehavior.opaque, onTap: onPressed, child: visual(state.focused, state.pressed)),
        child: visual(false, false),
      ),
    );
  }

  /// 栏外壳：显隐位移 + 淡入淡出，并吸收栏内空白处的点按/拖动/长按
  /// （只刷新隐藏计时），不穿透到手势层触发显隐/暂停/滑动调进度；
  /// 栏内按钮与进度条在更上层，照常命中。
  Widget _barShell({required double t, required bool top, required Widget child}) {
    return Transform.translate(
      offset: Offset(0, (top ? -30 : 30) * (1 - t)),
      child: Opacity(
        opacity: t.clamp(0.0, 1.0),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _pokeControls,
          onHorizontalDragStart: (_) {},
          onVerticalDragStart: (_) {},
          onLongPressStart: (_) {},
          child: child,
        ),
      ),
    );
  }

  Widget _liveBadge(VodForm form) {
    return Container(
      padding: EdgeInsets.symmetric(horizontal: form.isTv ? 10 : 8, vertical: 2),
      decoration: BoxDecoration(color: VodColors.brandRedBright, borderRadius: BorderRadius.circular(6)),
      child: Text(
        S.current.vodLive,
        style: TextStyle(fontSize: form.isTv ? 14 : 11, fontWeight: FontWeight.w800, color: Colors.white),
      ),
    );
  }

  /// 顶部黑渐变标题栏：返回 + 标题/集名两级，右侧线路入口。
  /// 选集与倍速是底栏两个独立按钮，各自打开对应面板。
  Widget _topBar(VodForm form, double t) {
    final pad = form.isPortrait ? 12.0 : form.pagePadding;
    final subtitle = widget.isLive ? S.current.vodLiveNow : (widget.episodes.length > 1 ? _episodeDisplayLabel(_index) : null);
    return Positioned(
      left: 0,
      right: 0,
      top: 0,
      child: _barShell(
        t: t,
        top: true,
        child: Container(
          padding: EdgeInsets.fromLTRB(
            pad,
            // 横屏沉浸式不留状态栏安全区；竖屏才避开状态栏。
            (form.isPortrait ? MediaQuery.paddingOf(context).top : 0) +
                (form.isTv
                    ? 28
                    : form.isPortrait
                    ? 8
                    : 14),
            pad,
            form.isTv ? 34 : 24,
          ),
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0xCC000000), Color(0x59000000), Colors.transparent],
              stops: [0, 0.65, 1],
            ),
          ),
          child: Row(
            children: [
              _controlButton(
                id: 'back',
                form: form,
                row: _topFocusOrder,
                isTop: true,
                icon: Icons.arrow_back,
                tooltip: S.current.vodBack,
                onPressed: () => Navigator.of(context).maybePop(),
              ),
              SizedBox(width: form.isTv ? 18 : 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      widget.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: form.isTv
                            ? 27
                            : form.isPortrait
                            ? 17
                            : 20,
                        fontWeight: FontWeight.w700,
                        height: 1.15,
                      ),
                    ),
                    if (subtitle != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Row(
                          children: [
                            if (widget.isLive) ...[_liveBadge(form), const SizedBox(width: 8)],
                            Flexible(
                              child: Text(
                                subtitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: form.isTv ? 16 : 13, color: VodColors.textSecondary),
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
              if (_servers.length > 1) ...[
                const SizedBox(width: 10),
                _controlButton(
                  id: 'server',
                  form: form,
                  row: _topFocusOrder,
                  isTop: true,
                  icon: Icons.swap_horiz,
                  // 竖屏顶栏宽度有限，线路只留图标给标题让位。
                  label: form.isPortrait ? null : S.current.vodLine,
                  pill: !form.isPortrait,
                  tooltip: S.current.vodLine,
                  onPressed: () => _openPanel(_PanelKind.server),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// 底部渐变控制区外壳（内边距/渐变三形态统一，内容各自排布）。
  Widget _bottomBar(VodForm form, double t, Widget child) {
    final pad = form.isPortrait ? 14.0 : form.pagePadding;
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: _barShell(
        t: t,
        top: false,
        child: Container(
          padding: EdgeInsets.fromLTRB(
            pad,
            form.isTv ? 38 : 26,
            pad,
            // 横屏沉浸式不留手势条安全区；竖屏才避开。
            (form.isPortrait ? MediaQuery.paddingOf(context).bottom : 0) +
                (form.isTv
                    ? 34
                    : form.isPortrait
                    ? 12
                    : 16),
          ),
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Colors.transparent, Color(0x59000000), Color(0xCC000000)],
              stops: [0, 0.35, 1],
            ),
          ),
          child: child,
        ),
      ),
    );
  }

  Widget _playButton(VodForm form, VideoPlayerValue? value) {
    final playing = value?.isPlaying ?? false;
    return _controlButton(
      id: 'play',
      form: form,
      row: _bottomFocusOrder,
      isTop: false,
      icon: playing ? Icons.pause : Icons.play_arrow,
      tooltip: playing ? S.current.vodPause : S.current.vodPlay,
      primary: true,
      onPressed: _togglePlay,
    );
  }

  /// 全屏按钮：手机锁横屏沉浸，桌面切窗口全屏，图标随各自状态变。
  /// 与选集/倍速/下一集同展示逻辑：竖屏只显示图标，横屏/TV/桌面
  /// 显示图标 + 文字胶囊，文字随全屏状态切换。
  Widget _fullscreenControlButton(VodForm form) {
    final fullscreen = _isDesktop ? _windowFullscreen : _fullscreen;
    return _controlButton(
      id: 'fullscreen',
      form: form,
      row: _bottomFocusOrder,
      isTop: false,
      icon: fullscreen ? Icons.fullscreen_exit : Icons.fullscreen,
      label: form.isPortrait ? null : (fullscreen ? S.current.vodExitFullScreen : S.current.vodFullScreen),
      pill: !form.isPortrait,
      tooltip: fullscreen ? S.current.vodExitFullScreen : S.current.vodFullScreen,
      onPressed: _isDesktop ? _toggleDesktopFullscreen : (fullscreen ? _exitFullscreen : _enterFullscreen),
    );
  }

  /// 选集独立按钮：直接打开选集面板（与倍速分开）。
  Widget _episodesButton(VodForm form) {
    return _controlButton(
      id: 'episodes',
      form: form,
      row: _bottomFocusOrder,
      isTop: false,
      icon: Icons.playlist_play,
      label: form.isPortrait ? null : S.current.vodEpisodes,
      pill: !form.isPortrait,
      tooltip: S.current.vodEpisodes,
      onPressed: () => _openPanel(_PanelKind.episodes),
    );
  }

  /// 倍速独立按钮：直接打开倍速面板（与选集分开）。
  /// 手机竖屏只显示图标给底栏让位；横屏/TV/桌面显示图标 + 文字胶囊。
  Widget _speedButton(VodForm form) {
    return _controlButton(
      id: 'speed',
      form: form,
      row: _bottomFocusOrder,
      isTop: false,
      icon: Icons.speed,
      label: form.isPortrait ? null : _speedLabel,
      pill: !form.isPortrait,
      tooltip: S.current.vodSpeed,
      onPressed: () => _openPanel(_PanelKind.speed),
    );
  }

  /// 画面缩放按钮（桌面影视专属）：胶囊直接显示当前百分比，
  /// 点击循环 100% → 80% → 50%；hover 走统一按钮的微放大+淡填充，无白边。
  Widget _pictureScaleButton(VodForm form) {
    return _controlButton(
      id: 'pictureScale',
      form: form,
      row: _bottomFocusOrder,
      isTop: false,
      icon: Icons.aspect_ratio,
      label: _pictureScaleLabel,
      pill: true,
      tooltip: '${S.current.vodPictureScale} (Z)',
      onPressed: _cyclePictureScale,
    );
  }

  /// 下一集按钮是否显示：多集且后面还有可播集才显示，最后一集
  /// （含后面只剩锁定集）直接隐藏，不留禁用态占位。
  bool get _showNextEpisodeButton => !widget.isLive && widget.episodes.length > 1 && _nextEpisodeIndex != null;

  /// 下一集按钮：放底栏右侧区域，与选集/倍速同款胶囊风格；
  /// 竖屏只显示图标，横屏/TV/桌面显示图标 + 文字。
  Widget _nextEpisodeButton(VodForm form) {
    return _controlButton(
      id: 'next',
      form: form,
      row: _bottomFocusOrder,
      isTop: false,
      icon: Icons.skip_next,
      label: form.isPortrait ? null : S.current.vodNextEpisode,
      pill: !form.isPortrait,
      tooltip: S.current.vodNextEpisode,
      onPressed: () => _goToEpisode(_nextEpisodeIndex!),
    );
  }

  /// 显示用当前位置：拖进度时跟随拖动目标，松手后回到真实位置。
  Duration _displayPosition(VideoPlayerValue value) {
    if (_scrubbing && _scrubFraction != null) {
      return Duration(milliseconds: (value.duration.inMilliseconds * _scrubFraction!).round());
    }
    return value.position;
  }

  /// 当前/总时间，等宽数字防跳动；当前时间白色加粗，总时长灰色。
  Widget _timeText(VideoPlayerValue value, VodForm form) {
    final size = form.isTv ? 17.0 : 13.0;
    const features = [FontFeature.tabularFigures()];
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: _formatDuration(_displayPosition(value)),
            style: TextStyle(fontSize: size, fontWeight: FontWeight.w700, color: Colors.white, fontFeatures: features),
          ),
          TextSpan(
            text: ' / ${_formatDuration(value.duration)}',
            style: TextStyle(fontSize: size, color: VodColors.textSecondary, fontFeatures: features),
          ),
        ],
      ),
    );
  }

  /// 竖屏控制层：顶栏返回+标题+线路；底栏进度行（时间+可拖进度）
  /// 左侧播放键，右侧选集/倍速/下一集/全屏（下一集非最后一集才显示），
  /// 选集与倍速是两个独立按钮。无快进快退键，快进靠左右滑与长按倍速。
  Widget _buildPortraitControls(VideoPlayerValue? value, double t) {
    const form = VodForm.phonePortrait;
    _topFocusOrder = [];
    _bottomFocusOrder = [];
    final showProgress = !widget.isLive && value != null && value.isInitialized;
    return Stack(
      children: [
        _topBar(form, t),
        _bottomBar(
          form,
          t,
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (showProgress)
                Row(
                  children: [
                    Text(
                      _formatDuration(_displayPosition(value)),
                      style: const TextStyle(fontSize: 12, fontFeatures: [FontFeature.tabularFigures()]),
                    ),
                    Expanded(child: _progressSlider(value)),
                    Text(
                      _formatDuration(value.duration),
                      style: const TextStyle(fontSize: 12, color: VodColors.textSecondary, fontFeatures: [FontFeature.tabularFigures()]),
                    ),
                  ],
                ),
              const SizedBox(height: 6),
              if (widget.isLive)
                Row(children: [_playButton(form, value), const Spacer(), if (_showFullscreenButton) _fullscreenControlButton(form)])
              else
                Row(
                  children: [
                    _playButton(form, value),
                    const Spacer(),
                    if (widget.episodes.length > 1) ...[_episodesButton(form), const SizedBox(width: 10)],
                    _speedButton(form),
                    if (_showNextEpisodeButton) ...[const SizedBox(width: 10), _nextEpisodeButton(form)],
                    if (_showFullscreenButton) ...[const SizedBox(width: 10), _fullscreenControlButton(form)],
                  ],
                ),
            ],
          ),
        ),
      ],
    );
  }

  /// 倍速选项卡：与设置/影视页一致的深色面板、主题色选中描边与
  /// 图标徽标，不再用简陋的纯文字胶囊。竖屏触摸、TV 遥控聚焦、
  /// 桌面悬停呈现一致。
  Widget _speedOption(VodForm form, double option) {
    final selected = _speed == option;
    final label = '${option.toStringAsFixed(1)}x';

    Widget visual(bool focused, bool pressed) {
      return AnimatedScale(
        scale: pressed ? 0.97 : (focused && !form.usesRemoteFocus ? 1.03 : 1.0),
        duration: VodMotion.duration(context, const Duration(milliseconds: 180)),
        curve: VodMotion.curve,
        child: AnimatedContainer(
          duration: VodMotion.duration(context, VodMotion.normal),
          curve: VodMotion.curve,
          height: form.isTv ? 82 : 68,
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: selected
                  ? [VodColors.brandRedBright.withValues(alpha: 0.28), VodColors.surfaceHigh]
                  : [VodColors.surfaceHigh, VodColors.surface],
            ),
            borderRadius: BorderRadius.circular(16),
            // 选中态主题色描边保留；TV 聚焦由飞移高亮呈现，桌面悬停无边框。
            border: Border.all(color: selected ? VodColors.accent : VodColors.divider, width: selected ? 1.6 : 1.2),
            boxShadow: focused || selected
                ? [
                    BoxShadow(
                      color: VodColors.accent.withValues(alpha: focused ? 0.42 : 0.22),
                      blurRadius: 18,
                      offset: const Offset(0, 6),
                    ),
                  ]
                : null,
          ),
          child: Stack(
            children: [
              Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        color: selected ? VodColors.brandRedBright : Colors.white.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(11),
                      ),
                      child: Icon(Icons.speed, size: 20, color: selected ? Colors.white : VodColors.textSecondary),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      label,
                      style: TextStyle(
                        fontSize: form.isTv ? 19 : 16,
                        height: 1.1,
                        fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                        color: selected || focused ? Colors.white : VodColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              if (selected)
                Positioned(
                  top: 8,
                  right: 8,
                  child: Container(
                    width: 20,
                    height: 20,
                    decoration: BoxDecoration(color: VodColors.brandRedBright, shape: BoxShape.circle),
                    child: const Icon(Icons.check, size: 13, color: Colors.white),
                  ),
                ),
            ],
          ),
        ),
      );
    }

    final child = Semantics(button: true, selected: selected, label: label, child: visual(false, false));
    if (form.isPortrait) {
      return VodPressable(
        pressedScale: 0.97,
        child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: () => _setSpeed(option), child: child),
      );
    }
    return AppFocusable(
      autofocus: form.usesRemoteFocus && selected,
      focusRadius: 16,
      tapToSelect: false,
      semanticLabel: label,
      onSelect: () => _setSpeed(option),
      builder: (context, state, _) =>
          GestureDetector(behavior: HitTestBehavior.opaque, onTap: () => _setSpeed(option), child: visual(state.focused, state.pressed)),
      child: child,
    );
  }

  /// 大屏毛玻璃面板条目：与直播线路弹窗同款——选中主题色淡填充 +
  /// 白字加粗 + 圆形对勾，聚焦白淡填充，飞移高亮贴合 14 圆角。
  /// 选集传 [solidSelected]：选中主题色不透明填充、白字，不加对勾。
  Widget _glassPanelItem({
    required String id,
    required String label,
    required bool selected,
    bool enabled = true,
    IconData? trailingIcon,
    VoidCallback? onTap,
    double? width,
    bool solidSelected = false,
    double height = 64,
    double radius = 14,
  }) {
    final node = _panelNode(id);
    return SizedBox(
      key: _panelKeys.putIfAbsent(id, () => GlobalKey()),
      width: width,
      child: AppFocusable(
        focusNode: node,
        focusRadius: radius,
        // dpad 高亮按放大（1.06）后矩形绘制，只外扩 1 让 2px 环骑在
        // 按钮边缘、同心圆角贴合形状；再按宽度百分比外扩会与放大叠加，
        // 焦点框比按钮大一圈不贴合（选集按钮尤其明显）。
        highlight: DpadHighlight(
          duration: const Duration(milliseconds: 240),
          curve: Curves.easeOutCubic,
          padding: const EdgeInsets.all(1),
          nudgeOffset: 8,
          effects: [
            DpadHighlightSpotlightEffect(color: AppTheme.accent, opacity: 0.16, borderRadius: radius * 1.06 + 1),
            DpadHighlightRingEffect(color: AppTheme.accent, width: 2, pressedScale: 0.98, borderRadius: radius * 1.06 + 1),
          ],
        ),
        enabled: enabled,
        tapToSelect: false,
        semanticLabel: label,
        onSelect: enabled ? onTap : null,
        builder: (context, state, child) {
          // 非 TV 的 state.focused 是鼠标悬停：微放大 + 淡填充
          // 加深作高亮（无白框无辉光）；TV 聚焦放大/微光由
          // dpad 效果承担，这里不自放大，避免长出焦点框。
          final hovered = !EnvUtil.isTV() && state.focused;
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: enabled ? onTap : null,
            child: AnimatedScale(
              scale: state.pressed ? 0.97 : (hovered ? 1.04 : 1.0),
              duration: const Duration(milliseconds: 160),
              curve: Curves.easeOutCubic,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOutCubic,
                height: height,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                decoration: BoxDecoration(
                  color: selected
                      ? (solidSelected ? AppTheme.accent : AppTheme.accent.withValues(alpha: hovered ? 0.26 : 0.16))
                      : Colors.white.withValues(alpha: hovered ? 0.16 : (state.focused ? 0.10 : 0.05)),
                  borderRadius: BorderRadius.circular(radius),
                ),
                child: Row(
                  mainAxisAlignment: width == null ? MainAxisAlignment.start : MainAxisAlignment.center,
                  children: [
                    Flexible(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: !enabled
                              ? Colors.white38
                              : selected || state.focused
                              ? Colors.white
                              : Colors.white.withValues(alpha: 0.78),
                          fontSize: 17,
                          fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                        ),
                      ),
                    ),
                    if (trailingIcon != null) ...[
                      const SizedBox(width: 8),
                      Icon(trailingIcon, size: 18, color: Colors.white38),
                    ] else if (selected && !solidSelected) ...[
                      const SizedBox(width: 10),
                      Container(
                        width: 22,
                        height: 22,
                        decoration: BoxDecoration(color: AppTheme.bright, shape: BoxShape.circle),
                        child: const Icon(Icons.check, color: Colors.white, size: 15),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          );
        },
        child: const SizedBox.shrink(),
      ),
    );
  }

  double _episodeItemWidth(String label) {
    final painter = TextPainter(
      text: TextSpan(
        text: label,
        style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
      ),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    return (painter.width + 56).clamp(96.0, 300.0);
  }

  /// 大屏选集/倍速/线路毛玻璃弹窗：锚定右下、控制条上方，
  /// 与直播线路弹窗同一套 LiveGlassPanel + LiveGlassTitle 样式；
  /// TV DpadRegion 圈定焦点、打开显式聚焦当前项（见 _openPanel），
  /// 手机横屏/桌面同款 UI 触摸/鼠标点按，带关闭按钮、点外部关闭。
  Widget _buildTvGlassPanel(VodForm form) {
    final isTv = EnvUtil.isTV();
    final size = MediaQuery.sizeOf(context);
    final title = switch (_panelKind) {
      _PanelKind.speed => S.current.vodSpeed,
      _PanelKind.server => S.current.vodPlaybackLine,
      _ => S.current.vodEpisodesCount(widget.episodes.length),
    };
    final width = (_panelKind == _PanelKind.episodes ? 680.0 : 420.0).clamp(0.0, size.width - (isTv ? 96 : 48));
    // 选集面板尽量高：底边只留 12 与进度条顶边隔开（TV/桌面大屏
    // 进度条顶边距底 150，手机横屏 124），顶边留小边距，中间
    // 全给选集列表；小高度屏由 maxHeight 钳制、列表内部滚动。
    // 倍速/线路面板保持原位置与高度。
    final isEpisodes = _panelKind == _PanelKind.episodes;
    final panelBottom = isEpisodes ? (form.isTv ? 162.0 : 136.0) : (isTv ? 216.0 : 108.0);
    final contentMaxHeight = isEpisodes
        ? (size.height - panelBottom - (form.isTv ? 16.0 : 8.0) - 90).clamp(72.0, double.infinity)
        : (size.height - (isTv ? 380 : 240)).clamp(140.0, double.infinity);
    return Stack(
      children: [
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _closePanel,
            child: Container(color: Colors.black.withValues(alpha: 0.25)),
          ),
        ),
        Align(
          alignment: Alignment.bottomRight,
          child: Padding(
            padding: EdgeInsets.only(right: isTv ? 48 : 24, bottom: panelBottom),
            child: TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: 1),
              duration: const Duration(milliseconds: 240),
              curve: Curves.easeOutCubic,
              builder: (context, t, child) => Opacity(
                opacity: t,
                child: Transform.translate(offset: Offset(0, 16 * (1 - t)), child: child),
              ),
              child: SizedBox(
                width: width,
                child: LiveGlassPanel(
                  radius: 28,
                  padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
                  child: Material(
                    color: Colors.transparent,
                    // 区域圈住整个面板（含标题行定位/排序按钮）：
                    // 只圈内容区时区域边缘 stop，遥控上移进不了
                    // 标题行按钮，等于没给焦点。
                    child: DpadRegion(
                      debugLabel: 'vod-panel',
                      verticalEdge: DpadEdgeBehavior.stop,
                      horizontalEdge: DpadEdgeBehavior.stop,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(child: LiveGlassTitle(title, fontSize: 19)),
                              if (_panelKind == _PanelKind.episodes && widget.episodes.length > 1) ...[
                                _glassPanelItem(
                                  id: 'ep-locate',
                                  label: S.current.vodLocateCurrentEpisode,
                                  selected: false,
                                  width: 128,
                                  height: 40,
                                  radius: 999,
                                  onTap: _locateCurrentEpisodeInPanel,
                                ),
                                const SizedBox(width: 8),
                                _glassPanelItem(
                                  id: 'ep-sort',
                                  label: _episodeDescending ? S.current.vodDescending : S.current.vodAscending,
                                  selected: _episodeDescending,
                                  solidSelected: true,
                                  width: 84,
                                  height: 40,
                                  radius: 999,
                                  onTap: () {
                                    setState(() => _episodeDescending = !_episodeDescending);
                                    WidgetsBinding.instance.addPostFrameCallback((_) => _locateCurrentEpisodeInPanel());
                                  },
                                ),
                                const SizedBox(width: 8),
                              ],
                              if (!isTv)
                                IconButton(
                                  onPressed: _closePanel,
                                  icon: const Icon(Icons.close, color: Colors.white70, size: 20),
                                  visualDensity: VisualDensity.compact,
                                  // 键鼠悬停高亮：淡填充底，无边框无辉光。
                                  style: IconButton.styleFrom(hoverColor: Colors.white.withValues(alpha: 0.14)),
                                ),
                            ],
                          ),
                          const SizedBox(height: 14),
                          ConstrainedBox(
                            constraints: BoxConstraints(maxHeight: contentMaxHeight),
                            // TV 聚焦放大 1.06 后左列按钮左缘越过滚动区
                            // 左边界，默认 hardEdge 裁剪把放大左半边切平，
                            // 焦点环（根 Overlay 不裁剪）悬在可见填充左侧
                            // 不贴合。TV 放开滚动区裁剪、改由外层 ClipRect
                            // 只横向放宽 16（线路整宽条目 380×3%+环，
                            // 选集最大按钮宽 300 亦够，落在面板内边距内），
                            // 纵向仍按视口裁剪，滚动不盖标题行。
                            // 非 TV expand=0，裁剪与原来一致。
                            child: ClipRect(
                              clipper: _PanelHorizontalClipper(isTv ? 16 : 0),
                              child: SingleChildScrollView(
                                clipBehavior: isTv ? Clip.none : Clip.hardEdge,
                                controller: _panelScrollController,
                                child: switch (_panelKind) {
                                  // 倍速只是三选一，做胶囊按钮横排，不用列表样式。
                                  _PanelKind.speed => Row(
                                    children: [
                                      for (var i = 0; i < _speedOptions.length; i++) ...[
                                        if (i > 0) const SizedBox(width: 12),
                                        Expanded(
                                          child: _glassPanelItem(
                                            id: 'speed-${_speedOptions[i]}',
                                            label: '${_speedOptions[i].toStringAsFixed(1)}x',
                                            selected: _speed == _speedOptions[i],
                                            width: 112,
                                            height: 52,
                                            radius: 999,
                                            solidSelected: true,
                                            onTap: () => _setSpeed(_speedOptions[i]),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                  _PanelKind.server =>
                                    _servers.length > 1
                                        ? Column(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              for (var i = 0; i < _servers.length; i++)
                                                Padding(
                                                  padding: const EdgeInsets.only(bottom: 8),
                                                  child: _glassPanelItem(
                                                    id: 'server-${_servers[i].id}',
                                                    label: _servers[i].label.isEmpty ? S.current.lineIndex(i + 1) : _servers[i].label,
                                                    selected: _serverId == null ? i == 0 : _servers[i].id == _serverId,
                                                    onTap: () => _switchServerTo(_servers[i].id),
                                                  ),
                                                ),
                                            ],
                                          )
                                        : Padding(
                                            padding: const EdgeInsets.only(bottom: 8),
                                            child: Text(S.current.vodNoLineToSwitch, style: const TextStyle(color: Colors.white54)),
                                          ),
                                  _ => Wrap(
                                    spacing: 10,
                                    runSpacing: 10,
                                    children: [
                                      for (final i in _episodeDisplayOrder)
                                        _glassPanelItem(
                                          id: 'ep-$i',
                                          label: _episodeDisplayLabel(i),
                                          selected: i == _index,
                                          enabled: !widget.episodes[i].locked,
                                          trailingIcon: widget.episodes[i].locked ? Icons.lock_outline : null,
                                          width: _episodeItemWidth(_episodeDisplayLabel(i)),
                                          solidSelected: true,
                                          onTap: i == _index ? _closePanel : () => _goToEpisode(i),
                                        ),
                                    ],
                                  ),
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
            ),
          ),
        ),
      ],
    );
  }

  /// 独立面板：选集/倍速/线路各开各的，只显示对应内容。
  /// 竖屏底部抽屉，横屏/TV 右侧栏；播放不中断，返回键先关面板。
  Widget _buildPanel(VodForm form) {
    // TV 与手机横屏/桌面选集/倍速走同款毛玻璃弹窗；竖屏抽屉、
    // 非 TV 线路面板保持原样，不影响竖屏端。
    if (EnvUtil.isTV() || (!form.isPortrait && _panelKind != _PanelKind.server)) return _buildTvGlassPanel(form);
    final content = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {},
      onHorizontalDragStart: (_) {},
      onVerticalDragStart: (_) {},
      onLongPressStart: (_) {},
      child: Container(
        decoration: BoxDecoration(
          color: VodColors.surface,
          borderRadius: form.isPortrait
              ? const BorderRadius.vertical(top: Radius.circular(20))
              : const BorderRadius.horizontal(left: Radius.circular(20)),
        ),
        padding: EdgeInsets.fromLTRB(20, 14, 20, form.isPortrait ? MediaQuery.paddingOf(context).bottom + 18 : 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(switch (_panelKind) {
                    _PanelKind.speed => S.current.vodSpeed,
                    _PanelKind.server => S.current.vodPlaybackLine,
                    _ => S.current.vodEpisodesCount(widget.episodes.length),
                  }, style: TextStyle(fontSize: form.isTv ? 24 : 18, fontWeight: FontWeight.w800)),
                ),
                VodIconButton(onPressed: _closePanel, icon: Icons.close),
              ],
            ),
            const SizedBox(height: 16),
            if (_panelKind == _PanelKind.speed) ...[
              Row(
                children: [
                  for (var i = 0; i < _speedOptions.length; i++) ...[
                    if (i > 0) const SizedBox(width: 12),
                    Expanded(child: _speedOption(form, _speedOptions[i])),
                  ],
                ],
              ),
            ],
            if (_panelKind == _PanelKind.server && _servers.length > 1) ...[
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  for (var i = 0; i < _servers.length; i++)
                    VodChip(
                      title: _servers[i].label.isEmpty ? S.current.lineIndex(i + 1) : _servers[i].label,
                      selected: _serverId == null ? i == 0 : _servers[i].id == _serverId,
                      autofocus: form.usesRemoteFocus && (_serverId == null ? i == 0 : _servers[i].id == _serverId),
                      onTap: () => _switchServerTo(_servers[i].id),
                    ),
                ],
              ),
            ] else if (_panelKind == _PanelKind.server)
              Padding(
                padding: const EdgeInsets.only(top: 16),
                child: Text(S.current.vodNoLineToSwitch, style: const TextStyle(color: VodColors.textSecondary)),
              ),
            if (_panelKind == _PanelKind.episodes && widget.episodes.length > 1) ...[
              Flexible(
                // 与详情页同一套流式动态宽度：长集名按钮变宽完整显示，
                // 短集名紧凑；集多时面板内纵向滚动。
                child: SingleChildScrollView(
                  physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
                  child: VodEpisodeFlow(
                    fontSize: form.isTv ? 18 : 14,
                    minHeight: form.isTv ? 58 : 42,
                    minWidth: switch (form) {
                      VodForm.phonePortrait => 56,
                      VodForm.phoneLandscape => 60,
                      VodForm.tv => 72,
                    },
                    currentColor: VodColors.accent,
                    choices: [
                      for (var index = 0; index < widget.episodes.length; index++)
                        VodEpisodeChoice(
                          label: _episodeDisplayLabel(index),
                          current: index == _index,
                          locked: widget.episodes[index].locked,
                          autofocus: form.usesRemoteFocus && index == _index,
                          onTap: index == _index ? _closePanel : () => _goToEpisode(index),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
    return Stack(
      children: [
        // 遮罩吸收点按/拖动，点空白关面板，手势不穿透到播放层。
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _closePanel,
            onHorizontalDragStart: (_) {},
            onVerticalDragStart: (_) {},
            onLongPressStart: (_) {},
            child: Container(color: Colors.black54),
          ),
        ),
        if (form.isPortrait)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.72),
              child: TweenAnimationBuilder<double>(
                tween: Tween(begin: 0, end: 1),
                duration: VodMotion.duration(context, VodMotion.normal),
                curve: VodMotion.curve,
                builder: (context, t, child) => FractionalTranslation(translation: Offset(0, 1 - t), child: child),
                child: content,
              ),
            ),
          )
        else
          Positioned(
            right: 0,
            top: 0,
            bottom: 0,
            width: form.isTv ? 540 : 430,
            child: TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: 1),
              duration: VodMotion.duration(context, VodMotion.normal),
              curve: VodMotion.curve,
              builder: (context, t, child) => FractionalTranslation(translation: Offset(1 - t, 0), child: child),
              child: content,
            ),
          ),
      ],
    );
  }

  /// 进度条：缓冲段浅色显示，拖动时滑块放大、时间气泡跟随，
  /// 松手才真正 seek（拖动中反复 seek 在低端盒子上很卡）。
  /// 播放中缓冲时轨道内扫光段无限循环（indeterminate），
  /// 已播段与圆点位置保留，仍可拖动/遥控 seek。
  Widget _progressSlider(VideoPlayerValue value) {
    final buffering = !_loading && _error == null && !_ended && !_scrubbing && value.isInitialized && value.isPlaying && value.isBuffering;
    final durationMs = value.duration.inMilliseconds;
    final fraction = _scrubFraction ?? (durationMs == 0 ? 0.0 : (value.position.inMilliseconds / durationMs).clamp(0.0, 1.0));
    final buffered = <(double, double)>[
      if (durationMs > 0)
        for (final range in value.buffered)
          ((range.start.inMilliseconds / durationMs).clamp(0.0, 1.0), (range.end.inMilliseconds / durationMs).clamp(0.0, 1.0)),
    ];
    Widget buildSlider({bool focused = false}) {
      Widget buildLayout() => LayoutBuilder(
        builder: (context, constraints) {
          final bubbleLeft = (fraction * constraints.maxWidth - 36).clamp(0.0, (constraints.maxWidth - 72).clamp(0.0, double.infinity));
          return Stack(
            clipBehavior: Clip.none,
            children: [
              TweenAnimationBuilder<double>(
                tween: Tween(end: (_scrubbing || focused) ? 1 : 0),
                duration: VodMotion.duration(context, VodMotion.fast),
                curve: VodMotion.curve,
                builder: (context, t, child) => SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 3.5 + 2 * t + (buffering ? 1.5 : 0),
                    // TV 聚焦只落在圆点：圆点放大，overlay 微光晕开，
                    // 不给整条进度条画框。
                    thumbShape: _GlowThumbShape(enabledThumbRadius: 6 + 9 * t, glow: t),
                    overlayShape: RoundSliderOverlayShape(overlayRadius: 14 + 10 * t),
                    trackShape: _BufferedSliderTrackShape(buffered, indeterminate: buffering ? _bufferingAnim.value : null),
                  ),
                  child: child!,
                ),
                // Slider 本体不接焦点（TV 焦点在外层 AppFocusable 上，
                // 左右 seek 由 _onProgressDirection 处理）；触摸拖动不受影响。
                child: Focus(
                  canRequestFocus: false,
                  skipTraversal: true,
                  child: Slider(
                    value: fraction,
                    activeColor: VodColors.brandRedBright,
                    thumbColor: Colors.white,
                    overlayColor: WidgetStatePropertyAll(VodColors.brandRedBright.withValues(alpha: focused ? 0.35 : 0.18)),
                    inactiveColor: Colors.white24,
                    onChangeStart: (ratio) {
                      setState(() {
                        _scrubbing = true;
                        _scrubFraction = ratio;
                      });
                      _hideTimer?.cancel();
                    },
                    onChanged: (ratio) => setState(() => _scrubFraction = ratio),
                    onChangeEnd: (ratio) {
                      final target = Duration(milliseconds: (durationMs * ratio).round());
                      _setPendingSeek(null);
                      unawaited(_controller?.seekTo(target).catchError((_) {}) ?? Future<void>.value());
                      _saveHistory(position: target);
                      setState(() {
                        _scrubbing = false;
                        _scrubFraction = null;
                      });
                      _pokeControls();
                    },
                  ),
                ),
              ),
              if (_scrubbing)
                Positioned(
                  left: bubbleLeft,
                  top: -36,
                  child: IgnorePointer(
                    child: Container(
                      width: 72,
                      alignment: Alignment.center,
                      padding: const EdgeInsets.symmetric(vertical: 5),
                      decoration: BoxDecoration(
                        color: VodColors.surface.withValues(alpha: 0.92),
                        borderRadius: BorderRadius.circular(9),
                        border: Border.all(color: VodColors.brandRedBright.withValues(alpha: 0.55)),
                      ),
                      child: Text(
                        _formatDuration(Duration(milliseconds: (durationMs * fraction).round())),
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: VodColors.cream,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      );
      if (!buffering) return buildLayout();
      // 每帧重建 SliderTheme 换轨道扫光相位；Slider 本体走
      // TweenAnimationBuilder 的 child 复用，不重建手势层。
      return AnimatedBuilder(animation: _bufferingAnim, builder: (context, _) => buildLayout());
    }

    if (!EnvUtil.isTV()) return buildSlider();
    // TV 进度条可聚焦但弱化呈现：不要整条焦点框/底色/微光，
    // 焦点只落在圆点上（圆点放大+微光，见 _GlowThumbShape）；
    // 左/右 seek、上/下回顶/底栏、OK 暂停/继续。
    return AppFocusable(
      focusNode: _progressNode,
      focusScale: false,
      focusGlow: false,
      highlight: DpadHighlight.none,
      tapToSelect: false,
      semanticLabel: '${_formatDuration(value.position)} / ${_formatDuration(value.duration)}',
      onSelect: _togglePlay,
      onFocusChange: _onControlFocusChange,
      onDirection: _onProgressDirection,
      builder: (context, state, child) => SizedBox(
        height: 48,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: buildSlider(focused: state.focused),
        ),
      ),
      child: const SizedBox.shrink(),
    );
  }

  /// 横屏/TV 控制层：顶栏同竖屏（字号放大）；底栏整行进度条，
  /// 下一行左侧播放/时间，右侧选集/倍速/下一集（非最后一集才显示）加全屏
  /// （手机横屏锁方向、桌面窗口全屏；安卓 TV 本来全屏不显示）。
  /// 无快进快退键，快进靠左右滑、长按倍速与遥控左右键。
  Widget _buildLargeControls(VideoPlayerValue? value, VodForm form, double t) {
    _topFocusOrder = [];
    _bottomFocusOrder = [];
    final showProgress = !widget.isLive && value != null && value.isInitialized;
    final gap = form.isTv ? 16.0 : 12.0;
    return Stack(
      children: [
        _topBar(form, t),
        _bottomBar(
          form,
          t,
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (showProgress) _progressSlider(value),
              const SizedBox(height: 4),
              Row(
                children: [
                  _playButton(form, value),
                  if (!widget.isLive) ...[
                    SizedBox(width: gap + 6),
                    if (showProgress) _timeText(value, form),
                  ] else ...[
                    SizedBox(width: gap + 6),
                    _liveBadge(form),
                  ],
                  const Spacer(),
                  if (!widget.isLive && widget.episodes.length > 1) ...[_episodesButton(form), SizedBox(width: gap)],
                  if (!widget.isLive) _speedButton(form),
                  if (_showNextEpisodeButton) ...[SizedBox(width: gap), _nextEpisodeButton(form)],
                  // 画面缩放只给桌面影视：真 TV/手机横屏（isMobile）不出现，直播不加。
                  if (_isDesktop && !widget.isLive) ...[SizedBox(width: gap), _pictureScaleButton(form)],
                  // 桌面与 TV 共用大屏形态（form.isTv），全屏按钮按平台
                  // 判断而非形态：手机横屏与桌面显示，真 TV 不显示。
                  if (_showFullscreenButton || _showDesktopFullscreenButton) ...[SizedBox(width: gap), _fullscreenControlButton(form)],
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// 面板内容区裁剪：只横向放宽，纵向保持视口边界。
/// TV 聚焦放大后左/右列按钮越过滚动区左右边界，放宽后放大
/// 填充完整可见、焦点环贴合按钮边缘；纵向不放宽，滚动内容
/// 不盖住标题行。expand=0 时与默认裁剪一致（非 TV）。
class _PanelHorizontalClipper extends CustomClipper<Rect> {
  final double expand;
  const _PanelHorizontalClipper(this.expand);

  @override
  Rect getClip(Size size) => Rect.fromLTRB(-expand, 0, size.width + expand, size.height);

  @override
  bool shouldReclip(_PanelHorizontalClipper oldClipper) => oldClipper.expand != expand;
}

/// 进度条圆点：TV 聚焦/拖动时圆点放大并带一圈微光，
/// 焦点只落在圆点上，不给整条进度条画框。
class _GlowThumbShape extends RoundSliderThumbShape {
  final double glow;
  const _GlowThumbShape({required super.enabledThumbRadius, required this.glow});

  @override
  void paint(
    PaintingContext context,
    Offset center, {
    required Animation<double> activationAnimation,
    required Animation<double> enableAnimation,
    required bool isDiscrete,
    required TextPainter labelPainter,
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required TextDirection textDirection,
    required double value,
    required double textScaleFactor,
    required Size sizeWithOverflow,
  }) {
    if (glow > 0) {
      context.canvas.drawCircle(
        center,
        enabledThumbRadius + 10 * glow,
        Paint()
          ..color = VodColors.brandRedBright.withValues(alpha: 0.35 * glow)
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, 8 * glow),
      );
    }
    super.paint(
      context,
      center,
      activationAnimation: activationAnimation,
      enableAnimation: enableAnimation,
      isDiscrete: isDiscrete,
      labelPainter: labelPainter,
      parentBox: parentBox,
      sliderTheme: sliderTheme,
      textDirection: textDirection,
      value: value,
      textScaleFactor: textScaleFactor,
      sizeWithOverflow: sizeWithOverflow,
    );
  }
}

/// 带缓冲段的进度条轨道：未缓冲深灰、已缓冲浅白、已播红色。
/// 播放中缓冲时另有一段扫光在轨道内无限循环（indeterminate），
/// 已播段与圆点保留。只做矩形/渐变绘制，低端盒子逐帧重绘也无压力。
class _BufferedSliderTrackShape extends RoundedRectSliderTrackShape {
  /// 缓冲区间（起止比例 0–1）。
  final List<(double, double)> buffered;

  /// 缓冲扫光相位 0–1；null 表示不在缓冲，不画扫光。
  final double? indeterminate;
  const _BufferedSliderTrackShape(this.buffered, {this.indeterminate});

  @override
  void paint(
    PaintingContext context,
    Offset offset, {
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required TextDirection textDirection,
    required Offset thumbCenter,
    Offset? secondaryOffset,
    bool isDiscrete = false,
    bool isEnabled = false,
    double additionalActiveTrackHeight = 2,
  }) {
    if (sliderTheme.trackHeight == null || sliderTheme.trackHeight! <= 0) return;
    final trackRect = getPreferredRect(
      parentBox: parentBox,
      offset: offset,
      sliderTheme: sliderTheme,
      isEnabled: isEnabled,
      isDiscrete: isDiscrete,
    );
    final radius = Radius.circular(trackRect.height / 2);
    final canvas = context.canvas;
    canvas.drawRRect(RRect.fromRectAndRadius(trackRect, radius), Paint()..color = sliderTheme.inactiveTrackColor ?? Colors.white24);
    if (buffered.isNotEmpty) {
      canvas.save();
      canvas.clipRRect(RRect.fromRectAndRadius(trackRect, radius));
      final bufferedPaint = Paint()..color = Colors.white.withValues(alpha: 0.45);
      for (final (start, end) in buffered) {
        if (end <= start) continue;
        canvas.drawRect(
          Rect.fromLTRB(trackRect.left + trackRect.width * start, trackRect.top, trackRect.left + trackRect.width * end, trackRect.bottom),
          bufferedPaint,
        );
      }
      canvas.restore();
    }
    if (thumbCenter.dx > trackRect.left) {
      canvas.drawRRect(
        RRect.fromLTRBR(trackRect.left, trackRect.top, thumbCenter.dx, trackRect.bottom, radius),
        Paint()..color = sliderTheme.activeTrackColor ?? VodColors.brandRedBright,
      );
    }
    // 缓冲扫光：亮段从轨道左外扫到右外循环，边缘渐隐；
    // 白色核心在已播红段与未播灰段上都看得见。
    final phase = indeterminate;
    if (phase != null && trackRect.width > 0) {
      final segmentWidth = trackRect.width * 0.3;
      final segmentLeft = trackRect.left - segmentWidth + phase * (trackRect.width + segmentWidth);
      final segmentRect = Rect.fromLTWH(segmentLeft, trackRect.top, segmentWidth, trackRect.height);
      canvas.save();
      canvas.clipRRect(RRect.fromRectAndRadius(trackRect, radius));
      canvas.drawRect(
        segmentRect,
        Paint()
          ..shader = LinearGradient(
            colors: [
              Colors.white.withValues(alpha: 0),
              VodColors.brandRedBright.withValues(alpha: 0.55),
              Colors.white.withValues(alpha: 0.95),
              VodColors.brandRedBright.withValues(alpha: 0.55),
              Colors.white.withValues(alpha: 0),
            ],
            stops: const [0, 0.3, 0.5, 0.7, 1],
          ).createShader(segmentRect),
      );
      canvas.restore();
    }
  }
}
