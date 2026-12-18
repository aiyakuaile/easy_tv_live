import 'dart:async';

import 'package:dpad/dpad.dart';
import 'package:flutter/services.dart';
import 'package:flutter_volume_controller/flutter_volume_controller.dart';
import 'package:material_ui/material_ui.dart';
import 'package:screen_brightness/screen_brightness.dart';
import 'package:video_player/video_player.dart';

import '../plugin/plugin_models.dart';
import '../util/env_util.dart';
import '../util/log_util.dart';
import '../util/player_kernel_util.dart';
import 'episode_groups.dart';
import 'media_proxy.dart';
import 'playback_history.dart';
import 'vod_layout.dart';

/// 影视独立播放页：与现有直播播放逻辑完全分开。
/// 点播显示进度条（带缓冲段），遥控器左右快退/快进（长按步进加大）、
/// 确认暂停/继续、上下切集、菜单键呼出选集/倍速/线路面板、数字键选集；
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
  final Future<VodPlayback> Function(int index, String? serverId) resolve;
  final bool isLive;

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
    this.isLive = false,
    this.onEpisodeChanged,
    this.startPosition,
    this.historyContext,
  });

  @override
  State<VodPlayerPage> createState() => _VodPlayerPageState();
}

class _VodPlayerPageState extends State<VodPlayerPage> {
  /// 全局只允许一个影视播放页真正播放。连点或重复触发叠出第二个播放页时，
  /// 第二个直接退出，避免两个页面同时出声、退出一层后后台还在播。
  static Object? _activePageToken;

  final Object _pageToken = Object();
  bool _ownsPlayback = false;
  bool _stopped = false;
  VideoPlayerController? _controller;
  final Map<VideoPlayerController, VoidCallback> _controllerListeners = {};
  final Set<VideoPlayerController> _retiredControllers = {};
  Future<void> _startChain = Future.value();
  int _index = 0;
  int _generation = 0;
  bool _loading = true;
  String? _error;
  bool _showControls = true;
  Timer? _hideTimer;
  List<({String id, String label})> _servers = const [];
  String? _serverId;
  final FocusNode _videoNode = FocusNode();

  /// 控制条按钮的遥控焦点节点（按按钮 id 复用，跨重建稳定）。
  /// 顶/底两行焦点顺序在构建控制条时登记，方向键按登记顺序移动，
  /// 不靠几何推测，避免全屏视频面抢走焦点。
  final Map<String, FocusNode> _controlNodes = {};
  List<FocusNode> _topFocusOrder = const [];
  List<FocusNode> _bottomFocusOrder = const [];

  /// 当前落在控制条按钮上的焦点数；大于 0 时控制条不自动隐藏。
  int _controlsFocusCount = 0;
  VodStream? _currentStream;

  /// 已处理完播的代次，防止 isCompleted 反复触发自动切集。
  int _completedGeneration = -1;

  /// 最后一集播完，停住并提示。
  bool _ended = false;
  bool _usingFvp = false;

  /// 手机全屏（强制横屏 + 沉浸式）。和直播手机端同一套规则：
  /// 竖屏点全屏锁横屏并隐藏系统栏，横屏点退出回竖屏并恢复系统栏，
  /// 离开播放页恢复自动方向。安卓 TV 本来就是全屏，不显示按钮。
  bool _fullscreen = false;
  bool get _showFullscreenButton => EnvUtil.isMobile && !EnvUtil.isTV();
  bool _errorRetried = false;
  bool _scrubbing = false;
  final MediaProxy _proxy = MediaProxy();

  /// 倍速选项与当前倍速。切集/切线路/切内核后重新套用到新控制器。
  static const List<double> _speedOptions = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0];
  double _speed = 1.0;

  /// 待定位位置：续播起始、切线路/切内核重试时保留的进度。
  /// 新控制器初始化完成后先 seek 到这里再播放，避免先出声后跳。
  Duration? _pendingSeek;

  /// 选集/倍速/线路面板是否打开。打开时暂停控制层自动隐藏，
  /// 返回键先关面板而不是退出播放页。
  bool _panelOpen = false;

  /// 本集已取消自动下一集的代次；往回拖出片尾区后重新允许提示。
  int _autoNextCancelledGeneration = -1;

  /// 续播记录节流：播放中每 5 秒写一次。
  DateTime _lastHistorySave = DateTime.fromMillisecondsSinceEpoch(0);

  // ---- 触摸手势（仅手机，安卓 TV 不启用）----
  bool get _touchGestures => EnvUtil.isMobile && !EnvUtil.isTV();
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

  VodEpisode get _episode => widget.episodes[_index];

  @override
  void initState() {
    super.initState();
    _index = widget.initialIndex.clamp(0, widget.episodes.length - 1);
    _pendingSeek = widget.startPosition;
    // 遥控长按连发计数：硬件键盘回调先于焦点分发，
    // 方向键处理时步进已按连发次数更新。只计数、不消费事件。
    HardwareKeyboard.instance.addHandler(_onHardwareKey);
    if (_activePageToken == null) {
      _activePageToken = _pageToken;
      _ownsPlayback = true;
      if (_touchGestures) unawaited(_loadBrightnessVolume());
      _play();
    } else {
      _stopped = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && Navigator.of(context).canPop()) Navigator.of(context).pop();
      });
    }
  }

  @override
  void dispose() {
    _shutdown();
    _videoNode.dispose();
    for (final node in _controlNodes.values) {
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
    _hudTimer?.cancel();
    _digitTimer?.cancel();
    _toastTimer?.cancel();
    _restoreBrightnessVolume();
    // 退出保存续播进度。已播完的记录在完播处理里写过（指向下一集/
    // 已看完），这里不能再用片尾位置覆盖。
    if (_ownsPlayback && !_ended && _completedGeneration != _generation) _saveHistory();
    _restoreOrientation();
    if (_stopped && _controller == null) {
      _releasePageToken();
      return;
    }
    _stopped = true;
    _generation++;
    _hideTimer?.cancel();
    final controller = _controller;
    _controller = null;
    if (controller != null) unawaited(_retireController(controller));
    unawaited(_proxy.stop());
    _releasePageToken();
  }

  void _releasePageToken() {
    if (_ownsPlayback && identical(_activePageToken, _pageToken)) {
      _activePageToken = null;
    }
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
    // 初始化后才报的播放错误也要处理，不能静默黑屏
    if (controller.value.hasError && _error == null) {
      final desc = controller.value.errorDescription ?? '未知播放错误';
      LogUtil.v('影视播放错误: $desc url=${_currentStream?.url} fvp=$_usingFvp');
      if (!_usingFvp && !_errorRetried && _currentStream != null) {
        _errorRetried = true;
        _pendingSeek = controller.value.position;
        unawaited(_startStream(_currentStream!, _generation, forceFvp: true));
        return;
      }
      setState(() {
        _loading = false;
        _error = '播放失败（${_usingFvp ? 'fvp' : '原生'}内核）：$desc\n${_streamInfo()}';
      });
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
        _refocusVideo();
      }
      return;
    }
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
    setState(() {});
  }

  String _streamInfo() {
    final stream = _currentStream;
    if (stream == null) return '';
    final host = Uri.tryParse(stream.url)?.host ?? '';
    final upstream = _proxy.lastUpstreamStatus == null ? '' : ' · 上游HTTP ${_proxy.lastUpstreamStatus}';
    final scene = (widget.isLive || stream.live) ? '直播' : '点播';
    return '格式 ${stream.format.isEmpty ? '未知' : stream.format} · $scene · $host$upstream';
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
      if (_controlsFocusCount > 0 && !_controlNodes.values.any((node) => node.hasFocus)) {
        _controlsFocusCount = 0;
      }
      final value = _controller?.value;
      final paused = value != null && value.isInitialized && !value.isPlaying;
      if (_panelOpen || _loading || _error != null || paused || _controlsFocusCount > 0 || _scrubbing || _draggingSeek) {
        _scheduleHide(const Duration(seconds: 2));
        return;
      }
      setState(() => _showControls = false);
    });
  }

  /// 手动隐藏控制条（单击画面）。焦点若在按钮上，先还给视频面，
  /// 免得遥控对着看不见的按钮操作。
  void _hideControls() {
    _hideTimer?.cancel();
    if (_controlsFocusCount > 0) _videoNode.requestFocus();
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
    _digitTimer?.cancel();
    _digitText = '';
    setState(() {
      _loading = true;
      _error = null;
      _ended = false;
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
      final stream = playback.firstStream;
      if (stream == null) {
        throw Exception('没有可播放的地址（解析返回 ${playback.streams.length} 条流）');
      }
      await _startStream(stream, generation);
    } catch (e) {
      if (!_isCurrent(generation)) return;
      setState(() {
        _loading = false;
        _error = '$e';
      });
    }
  }

  /// 启动串行化：切集、重试、原生切 fvp 的启动排队执行，
  /// 任意时刻最多一个控制器在初始化/播放，不会并发叠播。
  Future<void> _startStream(VodStream stream, int generation, {bool forceFvp = false}) {
    final task = _startChain.then((_) => _startStreamLocked(stream, generation, forceFvp: forceFvp));
    _startChain = task.catchError((_) {});
    return task;
  }

  Future<void> _startStreamLocked(VodStream stream, int generation, {bool forceFvp = false}) async {
    // 先停旧控制器，再切播放内核。顺序反了的话，旧控制器的暂停/释放
    // 会发给另一套内核实现，旧播放器无人能停，就在后台继续出声。
    await _stopCurrentController();
    _proxy.clearTargets();
    if (!_isCurrent(generation)) return;

    _currentStream = stream;
    if (_error != null || !_loading) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    _usingFvp = forceFvp || PlayerKernelUtil.needsFvp(stream.url);
    // 点播/影视直播只差缓冲大小：点播大缓冲求稳，影视直播源小缓冲快切换。
    final scene = (widget.isLive || stream.live) ? PlaybackScene.live : PlaybackScene.vod;
    PlayerKernelUtil.ensureKernel(useFvp: _usingFvp, scene: scene);
    LogUtil.v(
      '影视播放: kernel=${_usingFvp ? 'fvp' : '原生'} scene=${scene.name} '
      'format=${stream.format} url=${stream.url} headers=${stream.headers.keys.join(',')}',
    );
    // 走本地媒体代理：代理带齐防盗链 headers 取清单/分片/密钥，
    // 播放器只连 127.0.0.1，避免上游 403 返回拦截页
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
      // 续播/切线路保留进度：先定位再出声；倍速套用到新控制器。
      final pending = _pendingSeek;
      _pendingSeek = null;
      if (pending != null && pending > Duration.zero && controller.value.duration > pending + const Duration(seconds: 5)) {
        await controller.seekTo(pending);
        if (!_isCurrent(generation, controller)) {
          await _retireController(controller);
          return;
        }
      }
      if (_speed != 1.0) await controller.setPlaybackSpeed(_speed);
      await controller.play();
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
        if (failedPosition > Duration.zero) _pendingSeek = failedPosition;
        LogUtil.v('影视原生播放失败，切 fvp 重试: $e');
        await _startStreamLocked(stream, generation, forceFvp: true);
        return;
      }
      setState(() {
        _loading = false;
        _error = '播放失败（${_usingFvp ? 'fvp' : '原生'}内核）：$e\n${_streamInfo()}';
      });
    }
  }

  void _enterFullscreen() {
    setState(() => _fullscreen = true);
    // 只锁方向：转到横屏后 LandscapeImmersive 自动隐藏系统栏进沉浸式。
    SystemChrome.setPreferredOrientations([DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
    _pokeControls();
  }

  void _exitFullscreen() {
    setState(() => _fullscreen = false);
    // 退出全屏回竖屏（和直播横屏按钮一致）；自动方向在离开播放页时恢复，
    // 否则手机还横着拿时立刻又转回横屏，退出等于没退。
    // 只锁方向：转回竖屏后系统栏自动恢复，不在这里抢先切（否则横屏画面上先闪出状态栏）。
    SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
    _pokeControls();
  }

  /// 离开播放页恢复自动方向和系统栏，不能把整个应用锁在横屏/竖屏。
  void _restoreOrientation() {
    // 重复叠出的第二个播放页不拥有播放，也没改过方向，不能动第一个页面的全屏状态。
    if (!_showFullscreenButton || (!_ownsPlayback && !_fullscreen)) return;
    // 只恢复自动方向；系统栏随实际方向走：回横屏详情保持沉浸、回竖屏恢复显示。
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
  }

  void _togglePlay() {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) {
      _pokeControls();
      return;
    }
    if (controller.value.isPlaying) {
      controller.pause();
      _saveHistory();
    } else {
      controller.play();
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
    controller.seekTo(target);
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
      _showToast('该集未解锁');
      return;
    }
    if (saveCurrent) _saveHistory();
    _pendingSeek = null;
    _closePanel(refocus: false);
    setState(() => _index = index);
    widget.onEpisodeChanged?.call(index);
    _play();
    _refocusVideo();
  }

  void _replay() {
    _completedGeneration = -1;
    _pendingSeek = null;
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
    _pendingSeek = _controller?.value.position;
    _closePanel(refocus: false);
    _play(serverId: serverId);
    _refocusVideo();
  }

  void _setSpeed(double speed) {
    setState(() => _speed = speed);
    _controller?.setPlaybackSpeed(speed);
    _pokeControls();
  }

  String get _speedLabel => _speed == 1.0 ? '倍速' : '${_speed}x';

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
          episodeLabel: episode.label,
          positionSec: pos.inSeconds,
          durationSec: dur.inSeconds > 0 ? dur.inSeconds : episode.durationSec,
          title: ctx.title,
          cover: ctx.cover,
          finished: finished,
        ),
      ),
    );
  }

  // ---- 面板（选集 / 倍速 / 线路）----

  void _openPanel() {
    if (_panelOpen) return;
    _hideTimer?.cancel();
    setState(() {
      _panelOpen = true;
      _showControls = true;
    });
  }

  void _closePanel({bool refocus = true}) {
    if (!_panelOpen) return;
    setState(() => _panelOpen = false);
    _pokeControls();
    if (refocus) _refocusVideo();
  }

  /// 面板/倒计时按钮拿走焦点后，把遥控焦点还给视频面。
  /// 竖屏纯触摸不挂焦点，直接跳过。
  void _refocusVideo() {
    if (EnvUtil.isMobile && !EnvUtil.isTV() && MediaQuery.orientationOf(context) == Orientation.portrait) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_stopped && !_panelOpen) _videoNode.requestFocus();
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

  void _showToast(String text) {
    _toastTimer?.cancel();
    setState(() => _toastText = text);
    _toastTimer = Timer(const Duration(milliseconds: 1600), () {
      if (mounted) setState(() => _toastText = null);
    });
  }

  // ---- 触摸手势（手机横竖屏；安卓 TV 不挂）----

  Future<void> _loadBrightnessVolume() async {
    try {
      _brightness = await ScreenBrightness().application;
    } catch (_) {}
    try {
      _volume = await FlutterVolumeController.getVolume() ?? 0.5;
      // 手势调音量时不弹系统音量条，用自己的浮层；离开页面恢复。
      await FlutterVolumeController.updateShowSystemUI(false);
      _volumeUiHidden = true;
    } catch (_) {}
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
    _controller?.seekTo(_dragSeekTarget);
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
      final next = ((_brightness ?? 0.5) + delta).clamp(0.0, 1.0);
      if ((next - (_brightness ?? 0.5)).abs() < 0.005 && _brightness != null) return;
      _brightness = next;
      _brightnessChanged = true;
      unawaited(ScreenBrightness().setApplicationScreenBrightness(next).catchError((_) {}));
      _showHud(Icons.light_mode, '亮度 ${(next * 100).round()}%', value: next);
    } else {
      final next = ((_volume ?? 0.5) + delta).clamp(0.0, 1.0);
      if ((next - (_volume ?? 0.5)).abs() < 0.005 && _volume != null) return;
      _volume = next;
      unawaited(FlutterVolumeController.setVolume(next).catchError((_) {}));
      _showHud(next == 0 ? Icons.volume_off : Icons.volume_up, '音量 ${(next * 100).round()}%', value: next);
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
    final temp = _speed >= 2.0 ? 3.0 : 2.0;
    controller.setPlaybackSpeed(temp);
    _showHud(Icons.fast_forward, '${temp}x 快进中');
  }

  void _onLongPressEnd(LongPressEndDetails details) => _endLongPressSpeed();

  void _endLongPressSpeed() {
    if (!_longPressSpeed) return;
    _longPressSpeed = false;
    _controller?.setPlaybackSpeed(_speed);
    _hideHud();
  }

  // ---- 遥控（安卓 TV / 横屏方向键）----

  /// 只计数不消费：方向键仍由视频面焦点处理，
  /// 这里记录连发次数决定本次 seek 步进。
  bool _onHardwareKey(KeyEvent event) {
    final key = event.logicalKey;
    if (key != LogicalKeyboardKey.arrowLeft && key != LogicalKeyboardKey.arrowRight) return false;
    if (event is KeyDownEvent) {
      _arrowKey = key;
      _arrowRepeat = 0;
    } else if (event is KeyRepeatEvent && key == _arrowKey) {
      _arrowRepeat++;
    } else if (event is KeyUpEvent && key == _arrowKey) {
      _arrowKey = null;
      _arrowRepeat = 0;
    }
    return false;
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
        '${direction > 0 ? '+' : '-'}$step 秒 · ${_formatDuration(target)}',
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
      _panelOpen ? _closePanel() : _openPanel();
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
      _showToast('无第 $number 集');
      return;
    }
    if (widget.episodes[index].locked) {
      _showToast('第 $number 集未解锁');
      return;
    }
    _showToast('第 ${widget.episodes[index].label} 集');
    _goToEpisode(index);
  }

  /// 取消本次自动连播（片尾倒计时卡上的按钮）。
  void _cancelAutoNext() {
    setState(() => _autoNextCancelledGeneration = _generation);
    _showToast('已取消自动连播');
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
    final stage = Stack(
      fit: StackFit.expand,
      children: [
        // 品牌色调暗底：加载/出错/黑边时不是纯黑，和占位新风格同调。
        Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                // 主题深色档派生暗底，换主题色时舞台底色同步变调。
                colors: [
                  Color.alphaBlend(VodColors.brandRed.withValues(alpha: 0.22), VodColors.background),
                  VodColors.background,
                  Color.alphaBlend(VodColors.brandRed.withValues(alpha: 0.10), VodColors.background),
                ],
                stops: const [0, 0.55, 1],
              ),
            ),
          ),
        ),
        if (controller != null && value != null && value.isInitialized)
          Center(
            child: AspectRatio(aspectRatio: value.aspectRatio == 0 ? 16 / 9 : value.aspectRatio, child: VideoPlayer(controller)),
          ),
        if (_loading) _buildLoading(form),
        // 暂停大图标 / 缓冲转圈：纯视觉不拦截触摸，
        // 暂停/继续走双击与控制条播放键，避免单击误触。
        if (value != null && value.isInitialized && !_loading && _error == null && !_ended)
          Center(
            child: IgnorePointer(
              child: AnimatedScale(
                scale: value.isPlaying && !buffering ? 0.8 : 1.0,
                duration: VodMotion.duration(context, VodMotion.normal),
                curve: VodMotion.curve,
                child: AnimatedOpacity(
                  opacity: value.isPlaying && !buffering ? 0 : 1,
                  duration: VodMotion.duration(context, VodMotion.fast),
                  child: Container(
                    width: form.isTv ? 96 : 78,
                    height: form.isTv ? 96 : 78,
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.45),
                      shape: BoxShape.circle,
                      border: Border.all(color: Colors.white.withValues(alpha: 0.22)),
                    ),
                    child: buffering
                        ? Padding(
                            padding: const EdgeInsets.all(22),
                            child: CircularProgressIndicator(color: VodColors.brandRedBright, strokeWidth: 3.5),
                          )
                        : Icon(Icons.play_arrow, size: form.isTv ? 52 : 42, color: VodColors.cream),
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
            excluding: _panelOpen,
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
    return PopScope(
      // 面板打开时返回键先关面板；否则返回一按下就停声，
      // 不等页面销毁和返回动画结束。
      canPop: !_panelOpen,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) {
          _shutdown();
        } else if (_panelOpen) {
          _closePanel();
        }
      },
      child: Scaffold(
        backgroundColor: VodColors.background,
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
              : DpadFocusable(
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
  /// 快进快退靠左右滑进度、长按倍速与控制条 ±10 秒键。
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

  /// 视频面遥控方向键。控制条隐藏时：左右快退/快进（直播切线路）、
  /// 上下切集，动作同时呼出控制条，不浪费第一下按键；
  /// 控制条显示时：下键改为进底控制行（按钮遥控可达，顶行由底行
  /// 上键到达），上键仍是上一集、左右仍是快退/快进且长按连发
  /// 加速不变，尽量不改既有遥控习惯。确认键始终暂停/继续。
  bool _onVideoDirection(TraversalDirection direction) {
    if (_panelOpen || _error != null || _ended) return true;
    if (_showControls && direction == TraversalDirection.down && _bottomFocusOrder.isNotEmpty) {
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

  /// 加载占位：复古电视横版占位图铺满舞台 + 转圈 + 集名。
  Widget _buildLoading(VodForm form) {
    final spinnerSize = form.isTv ? 64.0 : 52.0;
    return Stack(
      fit: StackFit.expand,
      children: [
        const VodPlaceholderImage(asset: VodPlaceholders.videoLoading, cacheWidth: 800),
        // 压暗一层，保证转圈与文字在图上可读。
        const DecoratedBox(decoration: BoxDecoration(color: Color(0x59000000))),
        Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: spinnerSize,
                height: spinnerSize,
                child: CircularProgressIndicator(
                  color: VodColors.brandRedBright,
                  strokeWidth: 3,
                  backgroundColor: Colors.white.withValues(alpha: 0.10),
                ),
              ),
              const SizedBox(height: 18),
              Text(
                '正在加载…',
                style: TextStyle(fontSize: form.isTv ? 19 : 15, fontWeight: FontWeight.w600, color: VodColors.cream),
              ),
              if (widget.episodes.length > 1) ...[
                const SizedBox(height: 5),
                Text(
                  _episode.label,
                  style: TextStyle(fontSize: form.isTv ? 16 : 13, color: VodColors.textSecondary),
                ),
              ],
            ],
          ),
        ),
      ],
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
              '播放失败',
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
                VodChip(
                  title: '重试',
                  icon: Icons.refresh,
                  selected: true,
                  autofocus: form.usesRemoteFocus,
                  onTap: () {
                    _pendingSeek = _controller?.value.position;
                    _play(serverId: _serverId);
                  },
                ),
                const SizedBox(width: 12),
                VodChip(title: '返回', icon: Icons.arrow_back, onTap: () => Navigator.of(context).maybePop()),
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
            '已播完',
            style: TextStyle(fontSize: form.isTv ? 25 : 19, fontWeight: FontWeight.w700),
          ),
          if (widget.episodes.length > 1) ...[
            const SizedBox(height: 5),
            Text(
              _episode.label,
              style: TextStyle(fontSize: form.isTv ? 16 : 13, color: VodColors.textSecondary),
            ),
          ],
          const SizedBox(height: 22),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              VodChip(title: '重新播放', icon: Icons.replay, selected: true, autofocus: form.usesRemoteFocus, onTap: _replay),
              if (_nextEpisodeIndex != null) ...[
                const SizedBox(width: 12),
                VodChip(title: '播放下一集', icon: Icons.skip_next, onTap: () => _goToEpisode(_nextEpisodeIndex!, saveCurrent: false)),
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
                border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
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
                      child: LinearProgressIndicator(
                        value: _hudValue!.clamp(0.0, 1.0),
                        minHeight: 4,
                        backgroundColor: Colors.white24,
                        color: VodColors.brandRedBright,
                        borderRadius: BorderRadius.circular(2),
                      ),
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
    final text = _digitText.isNotEmpty ? '第 $_digitText 集' : _toastText;
    return IgnorePointer(
      child: Align(
        alignment: Alignment.topCenter,
        child: Padding(
          padding: EdgeInsets.only(top: form.isTv ? 72 : 56),
          child: AnimatedOpacity(
            opacity: text == null ? 0 : 1,
            duration: VodMotion.duration(context, VodMotion.fast),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 10),
              decoration: BoxDecoration(
                color: VodColors.surface.withValues(alpha: 0.88),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
              ),
              child: Text(
                text ?? '',
                style: TextStyle(fontSize: form.isTv ? 34 : 24, fontWeight: FontWeight.w800),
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
            border: Border.all(color: Colors.white12),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '$remainingSec 秒后播放下一集',
                    style: TextStyle(fontSize: form.isTv ? 19 : 15, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    '第 ${widget.episodes[next].label} 集',
                    style: TextStyle(fontSize: form.isTv ? 16 : 13, color: VodColors.textSecondary),
                  ),
                ],
              ),
              const SizedBox(width: 16),
              // 安卓 TV 上自动聚焦取消按钮，确认键即可取消；
              // 取消或切集后焦点还给视频面。
              VodChip(title: '取消', autofocus: form.isTv, onTap: _cancelAutoNext),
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
  /// 之间跳（按序号对齐），顶行再上、底行再下回到视频面
  /// （恢复左右快进、上下切集）。全程确定性顺序，不靠几何推测。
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
        } else if (_topFocusOrder.isNotEmpty) {
          _topFocusOrder[index.clamp(0, _topFocusOrder.length - 1)].requestFocus();
        }
      case TraversalDirection.down:
        if (!isTop) {
          _videoNode.requestFocus();
        } else if (_bottomFocusOrder.isNotEmpty) {
          _bottomFocusOrder[index.clamp(0, _bottomFocusOrder.length - 1)].requestFocus();
        }
    }
    return true;
  }

  /// 控制条统一按钮：一套 Material 图标、统一圆底衬（半透明白），
  /// 主播放键品牌红大圆；遥控焦点时红底 + 白框 + 放大 + 红晕，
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
      final bg = primary || focused ? VodColors.brandRedBright : Colors.white.withValues(alpha: 0.12);
      return AnimatedScale(
        scale: pressed ? 0.94 : (focused ? 1.08 : 1.0),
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
            border: Border.all(
              color: focused ? Colors.white : Colors.white.withValues(alpha: primary ? 0.20 : 0.10),
              width: focused ? 2.5 : 1,
            ),
            boxShadow: focused || primary
                ? [
                    BoxShadow(
                      color: VodColors.brandRedBright.withValues(alpha: focused ? 0.55 : 0.35),
                      blurRadius: focused ? 22 : 14,
                    ),
                  ]
                : null,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (icon != null) Icon(icon, size: iconSize, color: fg),
              if (icon != null && label != null) const SizedBox(width: 7),
              if (label != null)
                Text(
                  label,
                  style: TextStyle(fontSize: form.isTv ? 17 : 14, fontWeight: FontWeight.w700, color: fg),
                ),
            ],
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
      child: DpadFocusable(
        focusNode: node,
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
        '直播',
        style: TextStyle(fontSize: form.isTv ? 14 : 11, fontWeight: FontWeight.w800, color: Colors.white),
      ),
    );
  }

  /// 顶部渐变标题栏：返回 + 标题/集名两级，右侧线路/选集入口。
  /// 次要功能收在顶栏右侧与面板里，底栏只留播放核心操作。
  Widget _topBar(VodForm form, double t) {
    final pad = form.isPortrait ? 12.0 : form.pagePadding;
    final subtitle = widget.isLive ? '直播中' : (widget.episodes.length > 1 ? _episode.label : null);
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
                tooltip: '返回',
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
                  // 竖屏顶栏宽度有限，线路/选集只留图标给标题让位。
                  label: form.isPortrait ? null : '线路',
                  pill: !form.isPortrait,
                  tooltip: '线路',
                  onPressed: _openPanel,
                ),
              ],
              if (!widget.isLive && widget.episodes.length > 1) ...[
                const SizedBox(width: 10),
                _controlButton(
                  id: 'episodes',
                  form: form,
                  row: _topFocusOrder,
                  isTop: true,
                  icon: Icons.playlist_play,
                  label: form.isPortrait ? null : '选集',
                  pill: !form.isPortrait,
                  tooltip: '选集',
                  onPressed: _openPanel,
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
      tooltip: playing ? '暂停' : '播放',
      primary: true,
      onPressed: _togglePlay,
    );
  }

  Widget _fullscreenControlButton(VodForm form) {
    return _controlButton(
      id: 'fullscreen',
      form: form,
      row: _bottomFocusOrder,
      isTop: false,
      icon: _fullscreen ? Icons.fullscreen_exit : Icons.fullscreen,
      tooltip: _fullscreen ? '退出全屏' : '全屏',
      onPressed: _fullscreen ? _exitFullscreen : _enterFullscreen,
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

  /// 竖屏控制层：顶栏返回+标题+线路/选集；底栏进度行（时间+可拖进度）
  /// 加一排均布核心键（播放/-10/+10/倍速/下一集/全屏），
  /// 次要功能（线路/选集/倍速选项）收进面板，不挤占竖屏宽度。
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
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    _playButton(form, value),
                    _controlButton(
                      id: 'rewind10',
                      form: form,
                      row: _bottomFocusOrder,
                      isTop: false,
                      icon: Icons.replay_10,
                      tooltip: '快退 10 秒',
                      onPressed: () => _seekBy(-10),
                    ),
                    _controlButton(
                      id: 'forward10',
                      form: form,
                      row: _bottomFocusOrder,
                      isTop: false,
                      icon: Icons.forward_10,
                      tooltip: '快进 10 秒',
                      onPressed: () => _seekBy(10),
                    ),
                    // 竖屏倍速只留文字胶囊（倍速/1.5x），省下图标宽度防拥挤。
                    _controlButton(
                      id: 'speed',
                      form: form,
                      row: _bottomFocusOrder,
                      isTop: false,
                      label: _speedLabel,
                      pill: true,
                      tooltip: '倍速',
                      onPressed: _openPanel,
                    ),
                    if (widget.episodes.length > 1)
                      _controlButton(
                        id: 'next',
                        form: form,
                        row: _bottomFocusOrder,
                        isTop: false,
                        icon: Icons.skip_next,
                        tooltip: '下一集',
                        onPressed: _nextEpisodeIndex != null ? () => _goToEpisode(_nextEpisodeIndex!) : null,
                      ),
                    if (_showFullscreenButton) _fullscreenControlButton(form),
                  ],
                ),
            ],
          ),
        ),
      ],
    );
  }

  /// 选集按钮右上角标：当前集白底红播放图标，锁定集深底锁图标。
  /// 角标探出按钮边角，不占文字宽度，长集名换行不受挤压；
  /// 安卓 TV 焦点框仍贴合按钮本体，角标骑在框角上不影响焦点移动。
  Widget _episodeBadge({required bool locked, required bool isTv}) {
    final size = isTv ? 20.0 : 18.0;
    return Positioned(
      top: -5,
      right: -5,
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: locked ? const Color(0xFF2A3038) : Colors.white,
          shape: BoxShape.circle,
          border: locked ? Border.all(color: VodColors.divider) : null,
          boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.35), blurRadius: 4, offset: const Offset(0, 1))],
        ),
        child: Icon(
          locked ? Icons.lock_outline : Icons.play_arrow,
          size: isTv ? 13 : 12,
          color: locked ? VodColors.textSecondary : VodColors.accent,
        ),
      ),
    );
  }

  /// 选集 / 倍速 / 线路统一面板：竖屏底部抽屉，横屏/TV 右侧栏。
  /// 菜单键、控制层按钮都能打开；播放不中断，返回键先关面板。
  Widget _buildPanel(VodForm form) {
    final columns = switch (form) {
      VodForm.phonePortrait => 5,
      VodForm.phoneLandscape => 6,
      VodForm.tv => 5,
    };
    Widget sectionLabel(String text) => Padding(
      padding: const EdgeInsets.only(top: 18, bottom: 10),
      child: Text(
        text,
        style: TextStyle(fontSize: form.isTv ? 18 : 15, fontWeight: FontWeight.w700, color: VodColors.textSecondary),
      ),
    );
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
                  child: Text(
                    widget.isLive ? '播放线路' : '选集 · 共 ${widget.episodes.length} 集',
                    style: TextStyle(fontSize: form.isTv ? 24 : 18, fontWeight: FontWeight.w800),
                  ),
                ),
                VodIconButton(onPressed: _closePanel, icon: Icons.close),
              ],
            ),
            if (!widget.isLive) ...[
              sectionLabel('倍速'),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  for (final option in _speedOptions)
                    VodChip(
                      title: '${option}x',
                      selected: _speed == option,
                      // 没有选集网格可落焦时（单集），遥控先落在当前倍速上。
                      autofocus: form.usesRemoteFocus && widget.episodes.length <= 1 && _speed == option,
                      onTap: () => _setSpeed(option),
                    ),
                ],
              ),
            ],
            if (_servers.length > 1) ...[
              sectionLabel('线路'),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  for (var i = 0; i < _servers.length; i++)
                    VodChip(
                      title: _servers[i].label.isEmpty ? '线路 ${i + 1}' : _servers[i].label,
                      selected: _serverId == null ? i == 0 : _servers[i].id == _serverId,
                      // 直播没有选集网格，遥控先落在当前线路上。
                      autofocus: form.usesRemoteFocus && widget.isLive && (_serverId == null ? i == 0 : _servers[i].id == _serverId),
                      onTap: () => _switchServerTo(_servers[i].id),
                    ),
                ],
              ),
            ] else if (widget.isLive)
              const Padding(
                padding: EdgeInsets.only(top: 16),
                child: Text('暂无可切换的线路', style: TextStyle(color: VodColors.textSecondary)),
              ),
            if (!widget.isLive && widget.episodes.length > 1) ...[
              sectionLabel('选集'),
              Flexible(
                // 与详情页同一套估算：按最长集名定列数/行数/统一行高，
                // 长集名换行完整显示，短集名保持首选列数与最小高度。
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final fontSize = form.isTv ? 18.0 : 14.0;
                    final layout = EpisodeGrid.resolve(
                      labels: [for (final episode in widget.episodes) episode.label],
                      // 扣掉网格右内边距（给当前/锁定角标留出不被裁切的空间）。
                      availableWidth: constraints.maxWidth - 6,
                      preferredColumns: columns,
                      fontSize: MediaQuery.textScalerOf(context).scale(fontSize),
                      minCellHeight: form.isTv ? 58 : 42,
                      verticalPadding: form.isTv ? 16 : 12,
                    );
                    return GridView.builder(
                      shrinkWrap: true,
                      physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
                      // 角标探出按钮右上角，顶部/右侧留边距避免被网格裁切；
                      // 滚动时角标随内容走，不越出面板。
                      padding: const EdgeInsets.only(top: 6, right: 6),
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: layout.columns,
                        crossAxisSpacing: 10,
                        mainAxisSpacing: 10,
                        mainAxisExtent: layout.cellHeight,
                      ),
                      itemCount: widget.episodes.length,
                      itemBuilder: (context, index) {
                        final current = index == _index;
                        final episode = widget.episodes[index];
                        return VodFocusShell(
                          radius: 10,
                          autofocus: form.usesRemoteFocus && current,
                          onTap: episode.locked ? null : (current ? _closePanel : () => _goToEpisode(index)),
                          child: Stack(
                            clipBehavior: Clip.none,
                            children: [
                              Positioned.fill(
                                child: AnimatedContainer(
                                  duration: VodMotion.duration(context, VodMotion.normal),
                                  curve: VodMotion.curve,
                                  alignment: Alignment.center,
                                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                                  decoration: BoxDecoration(
                                    color: current ? VodColors.accent : VodColors.surfaceHigh,
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: Text(
                                    episode.label,
                                    maxLines: layout.lines,
                                    overflow: TextOverflow.ellipsis,
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      fontSize: fontSize,
                                      height: EpisodeGrid.lineHeightFactor,
                                      fontWeight: current ? FontWeight.w700 : FontWeight.normal,
                                      color: episode.locked ? VodColors.textSecondary.withValues(alpha: 0.55) : Colors.white,
                                    ),
                                  ),
                                ),
                              ),
                              // 播放/锁定图标做右上角标，不占文字宽度、不挤压集名。
                              if (episode.locked || current) _episodeBadge(locked: episode.locked, isTv: form.isTv),
                            ],
                          ),
                        );
                      },
                    );
                  },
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
  Widget _progressSlider(VideoPlayerValue value) {
    final durationMs = value.duration.inMilliseconds;
    final fraction = _scrubFraction ?? (durationMs == 0 ? 0.0 : (value.position.inMilliseconds / durationMs).clamp(0.0, 1.0));
    final buffered = <(double, double)>[
      if (durationMs > 0)
        for (final range in value.buffered)
          ((range.start.inMilliseconds / durationMs).clamp(0.0, 1.0), (range.end.inMilliseconds / durationMs).clamp(0.0, 1.0)),
    ];
    return LayoutBuilder(
      builder: (context, constraints) {
        final bubbleLeft = (fraction * constraints.maxWidth - 36).clamp(0.0, (constraints.maxWidth - 72).clamp(0.0, double.infinity));
        return Stack(
          clipBehavior: Clip.none,
          children: [
            TweenAnimationBuilder<double>(
              tween: Tween(end: _scrubbing ? 1 : 0),
              duration: VodMotion.duration(context, VodMotion.fast),
              curve: VodMotion.curve,
              builder: (context, t, child) => SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 3.5 + 2 * t,
                  thumbShape: RoundSliderThumbShape(enabledThumbRadius: 6 + 4 * t),
                  overlayShape: RoundSliderOverlayShape(overlayRadius: 14 + 6 * t),
                  trackShape: _BufferedSliderTrackShape(buffered),
                ),
                child: child!,
              ),
              // 进度条不接遥控焦点：安卓 TV 快退/快进走视频面左右键，
              // 焦点只在控制条按钮间移动，顺序可预期。触摸拖动不受影响。
              child: Focus(
                canRequestFocus: false,
                skipTraversal: true,
                child: Slider(
                  value: fraction,
                  activeColor: VodColors.brandRedBright,
                  thumbColor: Colors.white,
                  overlayColor: WidgetStatePropertyAll(VodColors.brandRedBright.withValues(alpha: 0.18)),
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
                    _controller?.seekTo(target);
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
  }

  /// 横屏/TV 控制层：顶栏同竖屏（字号放大）；底栏整行进度条，
  /// 下一行播放/-10/+10/下一集/时间，右侧倍速与全屏（手机），
  /// 安卓 TV 右侧留一句遥控提示（菜单/数字键入口）。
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
                    SizedBox(width: gap),
                    _controlButton(
                      id: 'rewind10',
                      form: form,
                      row: _bottomFocusOrder,
                      isTop: false,
                      icon: Icons.replay_10,
                      tooltip: '快退 10 秒',
                      onPressed: () => _seekBy(-10),
                    ),
                    SizedBox(width: gap),
                    _controlButton(
                      id: 'forward10',
                      form: form,
                      row: _bottomFocusOrder,
                      isTop: false,
                      icon: Icons.forward_10,
                      tooltip: '快进 10 秒',
                      onPressed: () => _seekBy(10),
                    ),
                    if (widget.episodes.length > 1) ...[
                      SizedBox(width: gap),
                      _controlButton(
                        id: 'next',
                        form: form,
                        row: _bottomFocusOrder,
                        isTop: false,
                        icon: Icons.skip_next,
                        tooltip: '下一集',
                        onPressed: _nextEpisodeIndex != null ? () => _goToEpisode(_nextEpisodeIndex!) : null,
                      ),
                    ],
                    SizedBox(width: gap + 6),
                    if (showProgress) _timeText(value, form),
                  ] else ...[
                    SizedBox(width: gap + 6),
                    _liveBadge(form),
                  ],
                  const Spacer(),
                  if (form.isTv)
                    Padding(
                      padding: const EdgeInsets.only(right: 18),
                      child: Text(
                        widget.isLive ? '左右切换线路 · 菜单选线路' : '菜单选集/倍速/线路 · 数字键选集',
                        style: const TextStyle(fontSize: 15, color: Colors.white54),
                      ),
                    ),
                  if (!widget.isLive)
                    _controlButton(
                      id: 'speed',
                      form: form,
                      row: _bottomFocusOrder,
                      isTop: false,
                      icon: Icons.speed,
                      label: _speedLabel,
                      pill: true,
                      onPressed: _openPanel,
                    ),
                  if (!form.isTv && _showFullscreenButton) ...[SizedBox(width: gap), _fullscreenControlButton(form)],
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// 带缓冲段的进度条轨道：未缓冲深灰、已缓冲浅白、已播红色。
/// 只做矩形绘制，低端盒子逐帧重绘也无压力。
class _BufferedSliderTrackShape extends RoundedRectSliderTrackShape {
  /// 缓冲区间（起止比例 0–1）。
  final List<(double, double)> buffered;
  const _BufferedSliderTrackShape(this.buffered);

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
  }
}
