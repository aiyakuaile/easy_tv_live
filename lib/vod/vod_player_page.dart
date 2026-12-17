import 'dart:async';

import 'package:dpad/dpad.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart';

import '../plugin/plugin_models.dart';
import '../util/env_util.dart';
import '../util/log_util.dart';
import '../util/player_kernel_util.dart';
import 'media_proxy.dart';
import 'vod_layout.dart';

/// 影视独立播放页：与现有直播播放逻辑完全分开。
/// 点播显示进度条，遥控器左右快退/快进 10 秒、确认暂停/继续、上下切集；
/// 直播不显示进度条，左右切换线路。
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

  const VodPlayerPage({
    super.key,
    required this.title,
    required this.episodes,
    required this.initialIndex,
    required this.resolve,
    this.isLive = false,
    this.onEpisodeChanged,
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

  VodEpisode get _episode => widget.episodes[_index];

  @override
  void initState() {
    super.initState();
    _index = widget.initialIndex.clamp(0, widget.episodes.length - 1);
    if (_activePageToken == null) {
      _activePageToken = _pageToken;
      _ownsPlayback = true;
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
      var next = _index + 1;
      while (next < widget.episodes.length && widget.episodes[next].locked) {
        next++;
      }
      if (next < widget.episodes.length) {
        LogUtil.v('影视播完，自动下一集: ${_index + 1} -> ${next + 1}');
        _switchEpisode(next - _index);
      } else {
        setState(() {
          _ended = true;
          _showControls = true;
        });
        _hideTimer?.cancel();
      }
      return;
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
      await _retireController(controller);
      if (!_isCurrent(generation)) return;
      // 原生内核失败（格式/防盗链/编码等）切 fvp 重试一次，影视源这类问题多。
      // 直接调 Locked 版：当前任务就在串行队列里，再走 _startStream 会自等死锁。
      if (!forceFvp && !_usingFvp && !_errorRetried) {
        _errorRetried = true;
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

  void _switchEpisode(int delta) {
    final next = _index + delta;
    if (next < 0 || next >= widget.episodes.length) return;
    setState(() => _index = next);
    widget.onEpisodeChanged?.call(next);
    _play();
  }

  void _replay() {
    _completedGeneration = -1;
    setState(() => _ended = false);
    _play(serverId: _serverId);
  }

  void _switchServer(int delta) {
    if (_servers.length < 2) return;
    final current = _servers.indexWhere((e) => e.id == _serverId);
    final next = (current + delta) % _servers.length;
    _play(serverId: _servers[next < 0 ? _servers.length - 1 : next].id);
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
                  onTap: () => _play(serverId: _serverId),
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
                VodChip(title: '重新播放', icon: Icons.replay, selected: true, autofocus: form.usesRemoteFocus, onTap: _replay),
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
      ],
    );
    return PopScope(
      // 返回键一按下就停声，不等页面销毁和返回动画结束。
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) _shutdown();
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: form.isPortrait
            // 竖屏纯触摸：点按显隐控制层，双击暂停/继续，不挂遥控焦点。
            ? GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  if (_showControls) {
                    _hideTimer?.cancel();
                    setState(() => _showControls = false);
                  } else {
                    _pokeControls();
                  }
                },
                onDoubleTap: _togglePlay,
                child: stage,
              )
            // 横屏/TV：遥控方向键控制，触摸点按暂停/唤出控制层。
            : DpadFocusable(
                focusNode: _videoNode,
                autofocus: true,
                tapToSelect: false,
                onSelect: _togglePlay,
                onDirection: (direction) {
                  switch (direction) {
                    case TraversalDirection.left:
                      widget.isLive ? _switchServer(-1) : _seekBy(-10);
                    case TraversalDirection.right:
                      widget.isLive ? _switchServer(1) : _seekBy(10);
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
                    if (_showControls) {
                      _togglePlay();
                    } else {
                      _pokeControls();
                    }
                  },
                  child: stage,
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
                    if (!widget.isLive && widget.episodes.length > 1) ...[
                      TextButton.icon(
                        onPressed: _showEpisodeSheet,
                        icon: const Icon(Icons.list, color: Colors.white),
                        label: const Text('选集', style: TextStyle(color: Colors.white)),
                      ),
                      TextButton.icon(
                        onPressed: _index + 1 < widget.episodes.length ? () => _switchEpisode(1) : null,
                        icon: const Icon(Icons.skip_next, color: Colors.white),
                        label: const Text('下一集', style: TextStyle(color: Colors.white)),
                      ),
                    ],
                    if (widget.isLive && _servers.length > 1)
                      TextButton.icon(
                        onPressed: () => _switchServer(1),
                        icon: const Icon(Icons.swap_horiz, color: Colors.white),
                        label: Text('线路 ${_servers.length}', style: const TextStyle(color: Colors.white)),
                      ),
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

  /// 竖屏选集抽屉：底部弹出网格，点选切集。
  void _showEpisodeSheet() {
    _pokeControls();
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: VodColors.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('选集 · 共 ${widget.episodes.length} 集', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
              const SizedBox(height: 14),
              Flexible(
                child: GridView.builder(
                  shrinkWrap: true,
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 5,
                    crossAxisSpacing: 10,
                    mainAxisSpacing: 10,
                    childAspectRatio: 1.7,
                  ),
                  itemCount: widget.episodes.length,
                  itemBuilder: (context, index) {
                    final current = index == _index;
                    return VodPressable(
                      child: InkWell(
                        onTap: () {
                          Navigator.of(sheetContext).pop();
                          if (!current) {
                            setState(() => _index = index);
                            widget.onEpisodeChanged?.call(index);
                            _play();
                          }
                        },
                        borderRadius: BorderRadius.circular(10),
                        child: AnimatedContainer(
                          duration: VodMotion.duration(context, VodMotion.normal),
                          curve: VodMotion.curve,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: current ? VodColors.accent : VodColors.surfaceHigh,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            widget.episodes[index].label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontWeight: current ? FontWeight.w700 : FontWeight.normal),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _progressSlider(VideoPlayerValue value) {
    // 拖动时滑块和轨道放大，松手恢复。
    return TweenAnimationBuilder<double>(
      tween: Tween(end: _scrubbing ? 1 : 0),
      duration: VodMotion.duration(context, VodMotion.fast),
      curve: VodMotion.curve,
      builder: (context, t, child) => SliderTheme(
        data: SliderTheme.of(context).copyWith(
          trackHeight: 3 + 2 * t,
          thumbShape: RoundSliderThumbShape(enabledThumbRadius: 6 + 4 * t),
          overlayShape: RoundSliderOverlayShape(overlayRadius: 14 + 6 * t),
        ),
        child: child!,
      ),
      child: Slider(
        value: value.duration.inMilliseconds == 0 ? 0 : (value.position.inMilliseconds / value.duration.inMilliseconds).clamp(0.0, 1.0),
        activeColor: VodColors.accent,
        inactiveColor: Colors.white24,
        onChangeStart: (_) {
          setState(() => _scrubbing = true);
          _hideTimer?.cancel();
        },
        onChangeEnd: (_) {
          setState(() => _scrubbing = false);
          _pokeControls();
        },
        onChanged: (ratio) {
          _controller?.seekTo(Duration(milliseconds: (value.duration.inMilliseconds * ratio).round()));
        },
      ),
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
                            ? (_servers.length > 1 ? '直播 · 左右切换线路（${_servers.length} 条）· 确认暂停/继续' : '直播 · 确认暂停/继续')
                            : '左右快退/快进 10 秒 · 确认暂停/继续 · 上下切集 · 播完自动下一集',
                        style: TextStyle(fontSize: form.isTv ? 16 : 12, color: Colors.white54),
                      ),
                    ),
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
