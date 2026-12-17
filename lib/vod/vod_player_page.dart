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
import 'media_proxy.dart';
import 'playback_history.dart';
import 'vod_layout.dart';

/// 影视独立播放页：与现有直播播放逻辑完全分开。
/// 点播显示进度条（带缓冲段），遥控器左右快退/快进（长按步进加大）、
/// 确认暂停/继续、上下切集、菜单键呼出选集/倍速/线路面板、数字键选集；
/// 直播不显示进度条，左右切换线路。
/// 手机触摸：横屏左右滑调进度、左侧上下滑调亮度、右侧上下滑调音量、
/// 长按倍速；竖屏点按/双击 + 左右滑进度。安卓 TV 不启用触摸手势。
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

  void _pokeControls() {
    setState(() => _showControls = true);
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _showControls = false);
    });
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
    SystemChrome.setPreferredOrientations([DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    _pokeControls();
  }

  void _exitFullscreen() {
    setState(() => _fullscreen = false);
    // 退出全屏回竖屏（和直播横屏按钮一致）；自动方向在离开播放页时恢复，
    // 否则手机还横着拿时立刻又转回横屏，退出等于没退。
    SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    _pokeControls();
  }

  /// 离开播放页恢复自动方向和系统栏，不能把整个应用锁在横屏/竖屏。
  void _restoreOrientation() {
    // 重复叠出的第二个播放页不拥有播放，也没改过方向，不能动第一个页面的全屏状态。
    if (!_showFullscreenButton || (!_ownsPlayback && !_fullscreen)) return;
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  }

  Widget _fullscreenButton() {
    return VodIconButton(
      tooltip: _fullscreen ? '退出全屏' : '全屏',
      onPressed: _fullscreen ? _exitFullscreen : _enterFullscreen,
      icon: _fullscreen ? Icons.fullscreen_exit : Icons.fullscreen,
    );
  }

  void _togglePlay() {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;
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
    final stage = Stack(
      fit: StackFit.expand,
      children: [
        if (controller != null && value != null && value.isInitialized)
          Center(
            child: AspectRatio(aspectRatio: value.aspectRatio == 0 ? 16 / 9 : value.aspectRatio, child: VideoPlayer(controller)),
          ),
        AnimatedOpacity(
          opacity: _loading ? 1 : 0,
          duration: VodMotion.duration(context, VodMotion.fast),
          child: const Center(child: CircularProgressIndicator(color: VodColors.accent)),
        ),
        if (_error != null)
          Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.error_outline, color: VodColors.accent, size: 48),
                const SizedBox(height: 12),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 32),
                  child: Text(_error!, textAlign: TextAlign.center),
                ),
                const SizedBox(height: 16),
                VodChip(
                  title: '重试',
                  selected: true,
                  autofocus: form.usesRemoteFocus,
                  onTap: () {
                    _pendingSeek = _controller?.value.position;
                    _play(serverId: _serverId);
                  },
                ),
              ],
            ),
          ),
        if (_ended && _error == null)
          Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.check_circle_outline, size: 56, color: Colors.white70),
                const SizedBox(height: 12),
                const Text('已播完', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
                const SizedBox(height: 16),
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
          ),
        if (value != null && value.isInitialized && !_loading && _error == null && !_ended)
          Center(
            child: IgnorePointer(
              ignoring: value.isPlaying,
              child: AnimatedScale(
                scale: value.isPlaying ? 0.8 : 1.0,
                duration: VodMotion.duration(context, VodMotion.normal),
                curve: VodMotion.curve,
                child: AnimatedOpacity(
                  opacity: value.isPlaying ? 0 : 1,
                  duration: VodMotion.duration(context, VodMotion.fast),
                  child: GestureDetector(
                    onTap: form.isPortrait ? _togglePlay : null,
                    child: const Icon(Icons.play_circle_fill, size: 72, color: Colors.white70),
                  ),
                ),
              ),
            ),
          ),
        // 控制层淡入淡出 + 轻微位移，隐藏时不拦截触摸。
        IgnorePointer(
          ignoring: !_showControls,
          child: TweenAnimationBuilder<double>(
            tween: Tween(end: _showControls ? 1 : 0),
            duration: VodMotion.duration(context, VodMotion.normal),
            curve: VodMotion.curve,
            builder: (context, t, child) => Opacity(
              opacity: t,
              child: Transform.translate(offset: Offset(0, 14 * (1 - t)), child: child),
            ),
            child: form.isPortrait ? _buildPortraitControls(value) : _buildLargeControls(value, form),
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
        backgroundColor: Colors.black,
        body: Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: _onPageKeyEvent,
          child: form.isPortrait
              // 竖屏纯触摸：点按显隐控制层，双击暂停/继续，
              // 左右滑调进度，长按倍速；不挂遥控焦点。
              ? GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    if (_panelOpen) return;
                    if (_showControls) {
                      _hideTimer?.cancel();
                      setState(() => _showControls = false);
                    } else {
                      _pokeControls();
                    }
                  },
                  onDoubleTap: _panelOpen ? null : _togglePlay,
                  onHorizontalDragStart: _onHorizontalDragStart,
                  onHorizontalDragUpdate: _onHorizontalDragUpdate,
                  onHorizontalDragEnd: _onHorizontalDragEnd,
                  onHorizontalDragCancel: _onHorizontalDragCancel,
                  onLongPressStart: _onLongPressStart,
                  onLongPressEnd: _onLongPressEnd,
                  onLongPressCancel: _endLongPressSpeed,
                  child: stage,
                )
              // 横屏/TV：遥控方向键控制。手机横屏另有触摸手势
              // （左右滑进度、左亮度右音量、长按倍速），
              // 安卓 TV 不挂触摸手势，只保留点按兜底。
              : DpadFocusable(
                  focusNode: _videoNode,
                  autofocus: true,
                  tapToSelect: false,
                  onSelect: _togglePlay,
                  onDirection: (direction) {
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
                    return true;
                  },
                  effects: const [],
                  highlight: DpadHighlight.none,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      if (_panelOpen) return;
                      if (_showControls) {
                        _togglePlay();
                      } else {
                        _pokeControls();
                      }
                    },
                    onHorizontalDragStart: form.isTv ? null : _onHorizontalDragStart,
                    onHorizontalDragUpdate: form.isTv ? null : _onHorizontalDragUpdate,
                    onHorizontalDragEnd: form.isTv ? null : _onHorizontalDragEnd,
                    onHorizontalDragCancel: form.isTv ? null : _onHorizontalDragCancel,
                    onVerticalDragStart: form.isTv ? null : _onVerticalDragStart,
                    onVerticalDragUpdate: form.isTv ? null : _onVerticalDragUpdate,
                    onVerticalDragEnd: form.isTv ? null : _onVerticalDragEnd,
                    onVerticalDragCancel: form.isTv ? null : () => _verticalKind = 0,
                    onLongPressStart: form.isTv ? null : _onLongPressStart,
                    onLongPressEnd: form.isTv ? null : _onLongPressEnd,
                    onLongPressCancel: form.isTv ? null : _endLongPressSpeed,
                    child: stage,
                  ),
                ),
        ),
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
              decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.72), borderRadius: BorderRadius.circular(14)),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (_hudIcon != null) ...[Icon(_hudIcon, color: Colors.white, size: form.isTv ? 30 : 24), const SizedBox(width: 10)],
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
                        color: VodColors.accent,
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
              decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.72), borderRadius: BorderRadius.circular(12)),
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

  String get _titleText => widget.episodes.length > 1 ? '${widget.title} · ${_episode.label}' : widget.title;

  /// 竖屏控制层：顶部返回+标题，底部播放/进度/选集/下一集，全部触摸。
  Widget _buildPortraitControls(VideoPlayerValue? value) {
    final playing = value?.isPlaying ?? false;
    return Stack(
      children: [
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          child: Container(
            padding: EdgeInsets.fromLTRB(4, MediaQuery.paddingOf(context).top + 4, 16, 20),
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Colors.black87, Colors.transparent],
              ),
            ),
            child: Row(
              children: [
                VodIconButton(onPressed: () => Navigator.of(context).maybePop(), icon: Icons.arrow_back),
                Expanded(
                  child: Text(
                    _titleText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: Container(
            padding: EdgeInsets.fromLTRB(12, 24, 12, MediaQuery.paddingOf(context).bottom + 10),
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Colors.transparent, Colors.black87],
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (!widget.isLive && value != null && value.isInitialized)
                  Row(
                    children: [
                      Text(_formatDuration(value.position), style: const TextStyle(fontSize: 12)),
                      Expanded(child: _progressSlider(value)),
                      Text(_formatDuration(value.duration), style: const TextStyle(fontSize: 12)),
                    ],
                  ),
                Row(
                  children: [
                    VodIconButton(onPressed: _togglePlay, icon: playing ? Icons.pause : Icons.play_arrow, size: 30),
                    if (!widget.isLive) ...[
                      VodIconButton(onPressed: () => _seekBy(-10), icon: Icons.replay_10),
                      VodIconButton(onPressed: () => _seekBy(10), icon: Icons.forward_10),
                    ],
                    const Spacer(),
                    if (!widget.isLive)
                      TextButton(
                        onPressed: _openPanel,
                        style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 8), minimumSize: Size.zero),
                        child: Text(
                          _speedLabel,
                          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
                        ),
                      ),
                    if (_servers.length > 1)
                      TextButton.icon(
                        onPressed: _openPanel,
                        style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 6), minimumSize: Size.zero),
                        icon: const Icon(Icons.swap_horiz, color: Colors.white, size: 20),
                        label: const Text('线路', style: TextStyle(color: Colors.white)),
                      ),
                    if (!widget.isLive && widget.episodes.length > 1) ...[
                      TextButton.icon(
                        onPressed: _openPanel,
                        style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 6), minimumSize: Size.zero),
                        icon: const Icon(Icons.list, color: Colors.white, size: 20),
                        label: const Text('选集', style: TextStyle(color: Colors.white)),
                      ),
                      TextButton.icon(
                        onPressed: _nextEpisodeIndex != null ? () => _goToEpisode(_nextEpisodeIndex!) : null,
                        style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 6), minimumSize: Size.zero),
                        icon: const Icon(Icons.skip_next, color: Colors.white, size: 20),
                        label: const Text('下一集', style: TextStyle(color: Colors.white)),
                      ),
                    ],
                    if (_showFullscreenButton) _fullscreenButton(),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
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
                    VodChip(title: '${option}x', selected: _speed == option, onTap: () => _setSpeed(option)),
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
                child: GridView.builder(
                  shrinkWrap: true,
                  physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: columns,
                    crossAxisSpacing: 10,
                    mainAxisSpacing: 10,
                    childAspectRatio: 1.7,
                  ),
                  itemCount: widget.episodes.length,
                  itemBuilder: (context, index) {
                    final current = index == _index;
                    final episode = widget.episodes[index];
                    return VodFocusShell(
                      radius: 10,
                      autofocus: form.usesRemoteFocus && current,
                      onTap: episode.locked ? null : (current ? _closePanel : () => _goToEpisode(index)),
                      child: AnimatedContainer(
                        duration: VodMotion.duration(context, VodMotion.normal),
                        curve: VodMotion.curve,
                        alignment: Alignment.center,
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        decoration: BoxDecoration(
                          color: current ? VodColors.accent : VodColors.surfaceHigh,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (episode.locked) const Icon(Icons.lock_outline, size: 14, color: VodColors.textSecondary),
                            if (current && !episode.locked) const Icon(Icons.play_arrow, size: 16, color: Colors.white),
                            Flexible(
                              child: Text(
                                episode.label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: form.isTv ? 18 : 14,
                                  fontWeight: current ? FontWeight.w700 : FontWeight.normal,
                                  color: episode.locked ? VodColors.textSecondary.withValues(alpha: 0.55) : Colors.white,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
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
                  trackHeight: 3 + 2 * t,
                  thumbShape: RoundSliderThumbShape(enabledThumbRadius: 6 + 4 * t),
                  overlayShape: RoundSliderOverlayShape(overlayRadius: 14 + 6 * t),
                  trackShape: _BufferedSliderTrackShape(buffered),
                ),
                child: child!,
              ),
              child: Slider(
                value: fraction,
                activeColor: VodColors.accent,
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
            if (_scrubbing)
              Positioned(
                left: bubbleLeft,
                top: -36,
                child: IgnorePointer(
                  child: Container(
                    width: 72,
                    alignment: Alignment.center,
                    padding: const EdgeInsets.symmetric(vertical: 5),
                    decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.8), borderRadius: BorderRadius.circular(8)),
                    child: Text(
                      _formatDuration(Duration(milliseconds: (durationMs * fraction).round())),
                      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  /// 横屏/TV 控制层：大字号标题、进度、遥控操作提示。
  Widget _buildLargeControls(VideoPlayerValue? value, VodForm form) {
    final pad = form.pagePadding;
    return Stack(
      children: [
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          child: Container(
            padding: EdgeInsets.fromLTRB(pad, form.isTv ? 32 : 18, pad, 28),
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Colors.black87, Colors.transparent],
              ),
            ),
            child: Text(
              _titleText,
              style: TextStyle(fontSize: form.isTv ? 30 : 20, fontWeight: FontWeight.w700),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: Container(
            padding: EdgeInsets.fromLTRB(pad, 28, pad, form.isTv ? 36 : 20),
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Colors.transparent, Colors.black87],
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (!widget.isLive && value != null && value.isInitialized)
                  Row(
                    children: [
                      Text(_formatDuration(value.position), style: TextStyle(fontSize: form.isTv ? 17 : 13)),
                      Expanded(child: _progressSlider(value)),
                      Text(_formatDuration(value.duration), style: TextStyle(fontSize: form.isTv ? 17 : 13)),
                    ],
                  ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        widget.isLive
                            ? (_servers.length > 1 ? '直播 · 左右切换线路（${_servers.length} 条）· 菜单选线路 · 确认暂停/继续' : '直播 · 确认暂停/继续')
                            : '左右快退/快进 · 长按加速 · 确认暂停/继续 · 上下切集 · 菜单选集/倍速/线路 · 数字键选集',
                        style: TextStyle(fontSize: form.isTv ? 16 : 12, color: Colors.white54),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 12),
                    if (!widget.isLive) VodChip(title: _speedLabel, icon: Icons.speed, onTap: _openPanel),
                    if (_servers.length > 1) ...[
                      const SizedBox(width: 10),
                      VodChip(title: '线路', icon: Icons.swap_horiz, onTap: _openPanel),
                    ],
                    if (!widget.isLive && widget.episodes.length > 1) ...[
                      const SizedBox(width: 10),
                      VodChip(title: '选集', icon: Icons.list, onTap: _openPanel),
                    ],
                    // 手机横屏（自己转屏或点全屏进来）显示全屏/退出全屏，
                    // 状态与竖屏按钮一致；安卓 TV 不显示。
                    if (!form.isTv && _showFullscreenButton) _fullscreenButton(),
                  ],
                ),
              ],
            ),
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
        Paint()..color = sliderTheme.activeTrackColor ?? VodColors.accent,
      );
    }
  }
}
