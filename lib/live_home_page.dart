import 'dart:async';

import 'dart:io';

import 'package:easy_tv_live/provider/theme_provider.dart';
import 'package:easy_tv_live/util/latency_checker_util.dart';
import 'package:easy_tv_live/util/remote_util.dart';
import 'package:easy_tv_live/widget/focus_button.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:sp_util/sp_util.dart';
import 'package:dpad/dpad.dart';
import 'package:video_player/video_player.dart';

import 'ai/ai_overlay_controller.dart';
import 'ai/ai_playback_bus.dart';
import 'channel_drawer_page.dart';
import 'entity/play_channel_list_model.dart';
import 'generated/l10n.dart';
import 'mobile_video_widget.dart';
import 'table_video_widget.dart';
import 'tv/tv_page.dart';
import 'util/check_version_util.dart';
import 'util/env_util.dart';
import 'util/epg_util.dart';
import 'util/log_util.dart';
import 'util/m3u_util.dart';
import 'util/player_kernel_util.dart';
import 'util/system_ui_util.dart';
import 'widget/empty_page.dart';
import 'util/app_theme.dart';
import 'widget/app_focusable.dart';
import 'widget/app_toast.dart';
import 'widget/live_glass.dart';

class LiveHomePage extends StatefulWidget {
  /// false 表示设置/订阅页在前台：暂停且不启动播放，回首页恢复。
  final bool active;
  const LiveHomePage({super.key, this.active = true});

  @override
  State<LiveHomePage> createState() => _LiveHomePageState();
}

class _LiveHomePageState extends State<LiveHomePage> {
  String toastString = S.current.loading;

  PlayChannelListModel? _channelListModel;

  Channel? _currentChannel;

  int _sourceIndex = 0;

  VideoPlayerController? _playerController;

  /// 请求资源中（拉频道列表）：左上角小转圈，请求回来就消失。
  bool _isRequesting = true;

  /// 播放中缓冲：同位置左上角小转圈。未出首帧时由雪花占位图
  /// 表达加载，不转圈（控制器初始化后监听才同步此状态）。
  bool isBuffering = false;

  bool isPlaying = false;
  double aspectRatio = 16 / 9;

  bool _drawerIsOpen = false;

  /// 横屏频道抽屉每次打开递增，列表据此定位正在播放处。
  int _drawerRevealEpoch = 0;

  int _channelSerialNum = 1;
  int _playGeneration = 0;
  bool _errorHandling = false;
  // 双内核兜底状态：当前线路是否已用 fvp 重试过、全部线路失败后是否已 fvp 兜底过
  bool _fvpRetriedCurrentLine = false;
  bool _fvpFallbackTried = false;
  bool _forceFvp = false;

  /// 影视播放页叠在直播首页上期间为 true：直播控制器已释放，
  /// 一切起播入口（频道表加载完、失败重试、回首页恢复）都不
  /// 能再起播与影视叠播；影视退出后恢复当前频道重播。
  bool _suspendedForVod = false;
  Future<void>? _suspendFuture;

  Future<void> _playVideo(String entMsg) async {
    if (!widget.active || _suspendedForVod) return;
    if (_currentChannel == null || (_currentChannel!.urls?.isEmpty ?? true)) {
      return;
    }
    final generation = ++_playGeneration;
    _errorHandling = false;
    _channelSerialNum = _currentChannel!.serialNum ?? 1;
    int timeoutNum = 15;
    if (mounted) {
      context.read<ThemeProvider>().setPrePlaySerialNum(_channelSerialNum);
      timeoutNum = context.read<ThemeProvider>().timeoutSwitchLine;
    }
    toastString = S.current.lineToast(_sourceIndex + 1, _currentChannel!.title ?? '');
    isPlaying = false;
    isBuffering = false;
    setState(() {});
    final url = _currentChannel!.urls![_sourceIndex > _currentChannel!.urls!.length - 1 ? 0 : _sourceIndex].toString();
    LogUtil.v('PlayVideo:【$entMsg】正在播放:$_sourceIndex::${_currentChannel!.toJson()}');
    try {
      if (_playerController != null) {
        final old = _playerController!;
        _playerController = null;
        old.removeListener(_videoListener);
        // 未初始化完成的旧控制器也要释放，否则切台/切内核后它会成孤儿。
        try {
          unawaited(old.setVolume(0).catchError((_) {}));
          await old.pause();
        } catch (_) {}
        try {
          await old.dispose();
        } catch (_) {}
        if (mounted) setState(() {});
      }
      if (generation != _playGeneration || !mounted) return;
      await Future.delayed(Duration.zero);
      LogUtil.v('检测User-Agent::::::${_channelListModel?.uaHint}');
      final httpHeader = <String, String>{};
      if (_channelListModel != null && _channelListModel!.uaHint != null && _channelListModel!.uaHint!.isNotEmpty) {
        httpHeader['User-Agent'] = _channelListModel!.uaHint!;
      }
      final useFvp = _forceFvp || PlayerKernelUtil.needsFvp(url);
      PlayerKernelUtil.ensureKernel(useFvp: useFvp);
      LogUtil.v('播放内核: ${useFvp ? 'fvp' : '原生'} url=$url');
      _playerController = VideoPlayerController.networkUrl(
        Uri.parse(url),
        videoPlayerOptions: VideoPlayerOptions(
          allowBackgroundPlayback: false,
          mixWithOthers: false,
          webOptions: const VideoPlayerWebOptions(controls: VideoPlayerWebOptionsControls.enabled()),
        ),
        httpHeaders: httpHeader,
      );
      unawaited(_playerController!.setVolume(1.0).catchError((_) {}));
      final controller = _playerController!;
      await controller.initialize().timeout(
        Duration(seconds: timeoutNum),
        onTimeout: () {
          LogUtil.v('视频初始化超时');
          throw TimeoutException('Video initialization timeout', Duration(seconds: timeoutNum));
        },
      );
      if (generation != _playGeneration || !mounted) {
        // 快速切台/切到影视首页时旧播放器初始化完成已过期，
        // 直接释放避免串台、后台出声。
        if (identical(_playerController, controller)) _playerController = null;
        controller.removeListener(_videoListener);
        try {
          await controller.pause();
        } catch (_) {}
        await controller.dispose();
        return;
      }
      controller.addListener(_videoListener);
      if (!widget.active) {
        // 初始化期间进了设置/订阅页：不启动，回首页再播。
        if (mounted) {
          setState(() {
            isPlaying = controller.value.isPlaying;
          });
        }
        await controller.pause();
        return;
      }
      unawaited(controller.play().catchError((_) {}));
      setState(() {
        isPlaying = controller.value.isPlaying;
        isBuffering = controller.value.isBuffering;
        toastString = '';
        aspectRatio = _playerController?.value.aspectRatio ?? 16 / 9;
      });
    } catch (e) {
      if (generation != _playGeneration || !mounted) return;
      LogUtil.v('播放出错:::::$e');
      final handled = await _handlePlayFailure(e.toString());
      if (!handled && mounted) {
        setState(() {
          isPlaying = false;
          isBuffering = false;
          toastString = S.current.playError(_currentChannel!.title ?? '');
        });
      }
    }
  }

  /// 播放失败处理：格式不支持先 fvp 重试同一条线路；网络类切线路；
  /// 全部线路失败后用 fvp 兜底重试第一条。返回 true 表示已安排重试。
  Future<bool> _handlePlayFailure(String? errorDescription) async {
    final urls = _currentChannel!.urls!;
    final currentUrl = urls[_sourceIndex > urls.length - 1 ? 0 : _sourceIndex].toString();
    final usingFvp = _forceFvp || PlayerKernelUtil.needsFvp(currentUrl);
    // 格式不支持且还没用 fvp 试过这条线路：同线路切 fvp 重试
    if (!usingFvp && !_fvpRetriedCurrentLine && PlayerKernelUtil.isFormatError(errorDescription)) {
      _fvpRetriedCurrentLine = true;
      _forceFvp = true;
      LogUtil.v('格式不支持，切 fvp 重试当前线路: $errorDescription');
      await Future.delayed(const Duration(seconds: 1));
      unawaited(_playVideo('格式不支持切fvp重试'));
      return true;
    }
    _forceFvp = false;
    _fvpRetriedCurrentLine = false;
    _sourceIndex += 1;
    if (_sourceIndex > urls.length - 1) {
      // 全部线路失败：还没 fvp 兜底过则用 fvp 试第一条
      if (!_fvpFallbackTried && !PlayerKernelUtil.needsFvp(urls.first.toString())) {
        _fvpFallbackTried = true;
        _forceFvp = true;
        _sourceIndex = 0;
        LogUtil.v('全部线路失败，fvp 兜底重试第一条');
        setState(() {
          toastString = S.current.playReconnect;
        });
        await Future.delayed(const Duration(seconds: 2));
        unawaited(_playVideo('全部线路失败fvp兜底'));
        return true;
      }
      // 无明确错误描述（多为直播流中断）：保持原有自动重连行为
      if (errorDescription == null) {
        _fvpFallbackTried = false;
        _sourceIndex = 0;
        setState(() {
          toastString = S.current.playReconnect;
        });
        await Future.delayed(const Duration(seconds: 2));
        unawaited(_playVideo('播放中断自动重连'));
        return true;
      }
      _sourceIndex = urls.length - 1;
      return false;
    }
    setState(() {
      toastString = S.current.switchLine(_sourceIndex + 1);
    });
    await Future.delayed(const Duration(seconds: 2));
    unawaited(_playVideo('播放失败切换线路'));
    return true;
  }

  Future<void> _videoListener() async {
    if (_playerController == null || _currentChannel == null || !mounted) return;
    final value = _playerController!.value;
    // 缓冲状态先同步再处理错误：报错分支 return 不能挡住
    // buffering 结束的同步，否则左上角转圈残留。
    final buffering = value.isInitialized && value.isBuffering;
    // 比例以控制器实时值为准：初始化时尺寸可能未就绪，
    // 切台/换线后竖横翻转也要跟随，不能一直用旧比例。
    final aspect = value.aspectRatio > 0 ? value.aspectRatio : aspectRatio;
    if (isPlaying != value.isPlaying || isBuffering != buffering || (aspect - aspectRatio).abs() > 0.001) {
      setState(() {
        isPlaying = value.isPlaying;
        isBuffering = buffering;
        aspectRatio = aspect;
      });
    }
    if (value.hasError && !value.isCompleted) {
      if (_errorHandling) return;
      _errorHandling = true;
      final handled = await _handlePlayFailure(value.errorDescription);
      if (!handled && mounted) {
        setState(() {
          isPlaying = false;
          isBuffering = false;
          toastString = S.current.playError(_currentChannel!.title ?? '');
        });
      }
    }
  }

  void _onTapChannel(Channel? model) {
    _currentChannel = model;
    _sourceIndex = 0;
    _fvpRetriedCurrentLine = false;
    _fvpFallbackTried = false;
    _forceFvp = false;
    if (_channelListModel != null && model != null) {
      _channelListModel!.playGroupIndex = model.groupIndex;
      _channelListModel!.playChannelIndex = model.channelIndex;
    }
    LogUtil.v('切换频道:::::${_currentChannel?.toJson()}');
    unawaited(_playVideo('onTapChannel方法进入'));
  }

  @override
  void initState() {
    super.initState();
    // 影视播放期间才挂载（播放中切使用中的直播源）：先挂起，
    // 频道表照常加载，影视退出后再起播，不在影视页后台出声。
    _suspendedForVod = AiPlaybackBus.vodPlayerActive;
    // 挂起期间命令总线归影视播放页，不能在这里抢注册；
    // 影视退出恢复时再注册回来。
    if (!_suspendedForVod) {
      AiPlaybackBus.register(this, _handleAiPlayback, _aiPlaybackContext);
    }
    AiPlaybackBus.registerLiveHome(this, suspend: _suspendForVod, resume: _resumeAfterVod);
    Future.delayed(Duration.zero, _loadData);
  }

  /// 影视播放页起播前挂起直播：作废在途初始化/失败重试，
  /// 静音、暂停、释放控制器并等释放完成，影视才建自己的
  /// 控制器（两边共用播放内核切换，叠着会互相抢内核）。
  /// 重复调用返回同一次释放，影视起播 await 它才算真互斥。
  Future<void> _suspendForVod() {
    if (_suspendedForVod && _suspendFuture != null) return _suspendFuture!;
    _suspendedForVod = true;
    _playGeneration++;
    final controller = _playerController;
    _playerController = null;
    if (mounted) {
      setState(() {
        isPlaying = false;
        isBuffering = false;
      });
    }
    final future = () async {
      if (controller == null) return;
      controller.removeListener(_videoListener);
      try {
        await controller.setVolume(0);
      } catch (_) {}
      try {
        await controller.pause();
      } catch (_) {}
      try {
        await controller.dispose();
      } catch (_) {}
    }();
    _suspendFuture = future;
    return future;
  }

  /// 影视播放页退出后恢复：等挂起释放真正结束再重播当前
  /// 频道（线路下标保留）。设置/订阅页在前台时只解除挂起，
  /// 回首页走 didUpdateWidget 的恢复分支起播。
  Future<void> _resumeAfterVod() async {
    if (!_suspendedForVod) return;
    _suspendedForVod = false;
    final suspending = _suspendFuture;
    _suspendFuture = null;
    if (suspending != null) await suspending;
    if (!mounted || _suspendedForVod) return;
    // 影视页退出时已注销自己的命令注册，直播把总线接回来，
    // 回直播后 AI 换台/暂停才有播放页响应。
    AiPlaybackBus.register(this, _handleAiPlayback, _aiPlaybackContext);
    if (!widget.active) return;
    if (_currentChannel != null) {
      unawaited(_playVideo('影视播放结束恢复直播'));
    }
  }

  Future<void> _loadData() async {
    await RemoteUtil.autoFetchOnHome(context);
    await _parseData(true);
    if (mounted) {
      // 自动检测一天一次，直播/影视首页共用同一入口。
      await CheckVersionUtil.autoCheckOnHome(context);
    }
  }

  @override
  void didUpdateWidget(LiveHomePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active && !widget.active) {
      // 设置/订阅页到前台：只静音保活不暂停，暂停会让直播流
      // 回首页时重新拉流，看起来像首页重新获取数据。
      unawaited(_playerController?.setVolume(0).catchError((_) {}));
    } else if (!oldWidget.active && widget.active && !_suspendedForVod) {
      final controller = _playerController;
      if (controller != null && controller.value.isInitialized) {
        unawaited(controller.setVolume(1).catchError((_) {}));
        if (!controller.value.isPlaying) unawaited(controller.play().catchError((_) {}));
      } else if (_currentChannel != null) {
        unawaited(_playVideo('回首页恢复播放'));
      }
    }
  }

  @override
  void dispose() {
    AiPlaybackBus.unregister(this);
    AiPlaybackBus.unregisterLiveHome(this);
    // 切到影视首页时作废在途初始化，并先静音/暂停再释放；
    // 只 dispose 的话，释放完成前声音还在，内核切换后还可能停不掉。
    _playGeneration++;
    // 竖屏/横屏按钮锁的方向随直播页离开一并释放，
    // 不能把影视首页钉死在一个方向。
    SystemUiUtil.restoreAutoOrientation();
    // 常亮是 main 启动时全局开启的，直播页离开不能关：切影视
    // 首页播影视时本页 dispose 关掉后没人再开，影视播放中就
    // 会按系统超时息屏。
    final controller = _playerController;
    _playerController = null;
    if (controller != null) {
      controller.removeListener(_videoListener);
      // pause 必须 await 完再 dispose：video_player 播放中每 100ms
      // 定时查 position，pause 先取消定时器；pause/dispose 并发时
      // 在途的 getCurrentPosition 会撞上已释放的通道抛 channel-error。
      unawaited(() async {
        try {
          await controller.setVolume(0);
        } catch (_) {}
        try {
          await controller.pause();
        } catch (_) {}
        try {
          await controller.dispose();
        } catch (_) {}
      }());
    }
    super.dispose();
  }

  Future<void> _parseData([bool isSkipRestSerialNum = false]) async {
    if (!mounted) return;
    if (!_isRequesting) setState(() => _isRequesting = true);
    // 拉取前记下当前在播的源链接，拉完与新源比对：换了新
    // 直播源就重置到第 1 组第一个频道，不沿用旧源的台号
    // 落到新源的任意频道。冷启动时内存里没有旧链接，靠持久
    // 化的上次在播链接比对（同源冷启动仍续播上次频道）。
    final previousLink = M3uUtil.currentPlayChannelLink ?? '';
    final PlayChannelListModel? resMap;
    try {
      resMap = await M3uUtil.getDefaultM3uData();
    } finally {
      // 请求回来（成功/失败）请求转圈就消失；之后起播靠雪花
      // 占位，播放中缓冲再由缓冲状态驱动同一位置小转圈。
      if (mounted && _isRequesting) setState(() => _isRequesting = false);
    }
    // 拉取期间切走首页/订阅管理返回时页面可能已 dispose，
    // 后续 setState 与起播一律不再执行。
    if (!mounted) return;
    _channelListModel = resMap;
    _sourceIndex = 0;
    final currentLink = M3uUtil.currentPlayChannelLink ?? '';
    final lastPlayedLink = SpUtil.getString('last_play_live_link', defValue: '') ?? '';
    final sourceChanged =
        currentLink.isNotEmpty &&
        ((previousLink.isNotEmpty && previousLink != currentLink) || (lastPlayedLink.isNotEmpty && lastPlayedLink != currentLink));
    if (currentLink.isNotEmpty) {
      await SpUtil.putString('last_play_live_link', currentLink);
      if (!mounted) return;
    }
    // 新直播源（或订阅变更后重拉）自动定位重置：第 0 组
    // 第 0 个频道，即用户看到的第 1 组第一个频道。
    final resetToFirst = !isSkipRestSerialNum || sourceChanged;
    if (resetToFirst) {
      context.read<ThemeProvider>().setPrePlaySerialNum(1);
    }
    if ((_channelListModel?.playList?.isNotEmpty) ?? false) {
      if (mounted) {
        Channel? channel;
        if (resetToFirst) {
          _channelListModel!.playGroupIndex = 0;
          _channelListModel!.playChannelIndex = 0;
          final firstGroup = _channelListModel!.playList!.first;
          channel = (firstGroup.channel?.isNotEmpty ?? false) ? firstGroup.channel!.first : M3uUtil.serialNumMap['1'];
        } else {
          final preNum = context.read<ThemeProvider>().prePlaySerialNum;
          channel = M3uUtil.serialNumMap[preNum.toString()] ?? M3uUtil.serialNumMap['1'];
        }
        _onTapChannel(channel);
        if (_channelListModel!.type == PlayListType.m3u) {
          if (_channelListModel?.epgUrl != null && _channelListModel?.epgUrl != '') {
            unawaited(EpgUtil.loadEPGXML(_channelListModel!.epgUrl!));
          }
        }
      }
    } else {
      setState(() {
        _currentChannel = null;
        final old = _playerController;
        _playerController = null;
        if (old != null) {
          old.removeListener(_videoListener);
          // 同 dispose：先 await pause 取消 position 定时器再释放。
          unawaited(() async {
            try {
              await old.pause();
            } catch (_) {}
            try {
              await old.dispose();
            } catch (_) {}
          }());
        }
        isPlaying = false;
        isBuffering = false;
        toastString = 'UNKNOWN';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (EnvUtil.isTV()) {
      return TvPage(
        channelSerialNum: _channelSerialNum,
        channelListModel: _channelListModel,
        onTapChannel: _onTapChannel,
        toastString: toastString,
        controller: _playerController,
        isPlaying: isPlaying,
        isRequesting: _isRequesting,
        isBuffering: isBuffering,
        aspectRatio: aspectRatio,
        onChangeSubSource: _parseData,
        changeChannelSources: _changeChannelSources,
      );
    }
    return Material(
      child: OrientationBuilder(
        builder: (context, orientation) {
          // 系统栏由 LandscapeImmersive 按方向统一管理（横屏沉浸/竖屏恢复），
          // 这里只按方向选布局，不再单独切系统栏。
          if (orientation == Orientation.portrait) {
            return MobileVideoWidget(
              toastString: toastString,
              controller: _playerController,
              changeChannelSources: _changeChannelSources,
              isLandscape: false,
              isPlaying: isPlaying,
              isRequesting: _isRequesting,
              isBuffering: isBuffering,
              aspectRatio: aspectRatio,
              onChangeSubSource: _parseData,
              drawChild: ChannelDrawerPage(channelListModel: _channelListModel, onTapChannel: _onTapChannel, isLandscape: false),
              onPreviousChannel: _previousChannel,
              onNextChannel: _nextChannel,
              onSwitchSource: _switchSource,
            );
          }
          return PopScope(
            canPop: false,
            onPopInvokedWithResult: (didPop, _) {
              // V仔全屏展开时这次返回先收悬浮窗，直播页不连带动作。
              if (!didPop && AiAssistantOverlay.instance.isOpen) return;
              if (!didPop) {
                SystemChrome.setPreferredOrientations([
                  DeviceOrientation.portraitUp,
                  DeviceOrientation.landscapeLeft,
                  DeviceOrientation.landscapeRight,
                ]);
              }
            },
            child: Scaffold(
              drawer: ChannelDrawerPage(
                channelListModel: _channelListModel,
                onTapChannel: _onTapChannel,
                isLandscape: true,
                revealEpoch: _drawerRevealEpoch,
              ),
              drawerEdgeDragWidth: MediaQuery.of(context).size.width * 0.3,
              drawerScrimColor: Colors.transparent,
              onDrawerChanged: (bool isOpened) {
                setState(() {
                  _drawerIsOpen = isOpened;
                  // 每次打开频道列表都定位到正在播放的分组/频道。
                  if (isOpened) _drawerRevealEpoch++;
                });
              },
              body: Builder(
                builder: (context) {
                  return CallbackShortcuts(
                    bindings: <ShortcutActivator, VoidCallback>{
                      const SingleActivator(LogicalKeyboardKey.arrowUp): _previousChannel,
                      const SingleActivator(LogicalKeyboardKey.arrowDown): _nextChannel,
                      const SingleActivator(LogicalKeyboardKey.arrowLeft): () => _pushChannelDrawer(context),
                      const SingleActivator(LogicalKeyboardKey.arrowRight): () => _switchSource(),
                      const SingleActivator(LogicalKeyboardKey.arrowRight, alt: true): () => _changeChannelSources(),
                      if (Platform.isMacOS) const SingleActivator(LogicalKeyboardKey.comma, meta: true): () => _pushSettingPage(context),
                      if (Platform.isWindows || Platform.isLinux)
                        const SingleActivator(LogicalKeyboardKey.comma, control: true): () => _pushSettingPage(context),
                    },
                    child: Focus(
                      autofocus: true,
                      child: toastString == 'UNKNOWN'
                          ? InkWell(
                              canRequestFocus: false,
                              onTap: _parseData,
                              // onHover: (bool isHover) {
                              //   if (isHover) {
                              //   } else {
                              //   }
                              // },
                              child: EmptyPage(
                                onRefresh: _parseData,
                                onOpenSubscriptionManagement: () async {
                                  await M3uUtil.openAddSource(context, openSubscriptionManagement: true);
                                  await _parseData();
                                },
                              ),
                            )
                          : TableVideoWidget(
                              toastString: toastString,
                              controller: _playerController,
                              isPlaying: isPlaying,
                              isRequesting: _isRequesting,
                              isBuffering: isBuffering,
                              aspectRatio: aspectRatio,
                              drawerIsOpen: _drawerIsOpen,
                              changeChannelSources: _changeChannelSources,
                              onChangeSubSource: _parseData,
                              isLandscape: true,
                              onPreviousChannel: _previousChannel,
                              onNextChannel: _nextChannel,
                              onSwitchSource: _switchSource,
                            ),
                    ),
                  );
                },
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _changeChannelSources() async {
    LogUtil.v('_changeChannelSources:::::::::::');
    final sources = _currentChannel?.urls ?? const <String>[];
    if (sources.isEmpty) return;
    // 横屏与 TV：毛玻璃线路弹窗（非 TV 锚定右下按钮栏上方，TV 锚定右下）；
    // 竖屏保持原底部弹层。
    final isLandscape = MediaQuery.orientationOf(context) == Orientation.landscape;
    if (EnvUtil.isTV() || isLandscape) {
      final selectedIndex = await _showLineGlassPanel(sources, tv: EnvUtil.isTV());
      if (selectedIndex != null && _sourceIndex != selectedIndex) {
        _sourceIndex = selectedIndex;
        LogUtil.v('切换线路:====线路${_sourceIndex + 1}');
        unawaited(_playVideo('changeChannelSources方法进入'));
      }
      return;
    }
    final selectedIndex = await showModalBottomSheet(
      context: context,
      useRootNavigator: true,
      barrierColor: Colors.transparent,
      backgroundColor: Colors.black87,
      builder: (BuildContext context) {
        return SingleChildScrollView(
          child: DpadRegion(
            debugLabel: 'line-sources',
            horizontalEdge: DpadEdgeBehavior.lineWrap,
            verticalEdge: DpadEdgeBehavior.stop,
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.only(left: 20, right: 20, top: 20, bottom: 40),
              color: Colors.transparent,
              child: Wrap(
                spacing: 10,
                runSpacing: 10,
                children: List.generate(sources.length, (index) {
                  return Stack(
                    clipBehavior: Clip.none,
                    children: [
                      FocusButton(
                        autofocus: _sourceIndex == index,
                        onTap: _sourceIndex == index
                            ? null
                            : () {
                                Navigator.pop(context, index);
                              },
                        title: S.current.lineIndex(index + 1),
                        selected: _sourceIndex == index,
                      ),
                      Positioned(
                        top: -2,
                        right: 8,
                        child: FutureBuilder<Color>(
                          future: LatencyCheckerUtil.checkLatencies(sources[index], userAgent: _channelListModel?.uaHint),
                          initialData: Colors.transparent,
                          builder: (BuildContext context, AsyncSnapshot<Color> snapshot) {
                            return Container(
                              width: 8,
                              height: 8,
                              decoration: BoxDecoration(color: snapshot.data, borderRadius: BorderRadius.circular(4)),
                            );
                          },
                        ),
                      ),
                    ],
                  );
                }),
              ),
            ),
          ),
        );
      },
    );
    if (selectedIndex != null && _sourceIndex != selectedIndex) {
      _sourceIndex = selectedIndex;
      LogUtil.v('切换线路:====线路${_sourceIndex + 1}');
      unawaited(_playVideo('changeChannelSources方法进入'));
    }
  }

  /// 毛玻璃线路弹窗：右下毛玻璃面板，延迟色点 + 当前线路对勾。
  /// TV 档放大一档、遥控焦点主题色框、打开落在当前线路。
  Future<int?> _showLineGlassPanel(List<String> sources, {bool tv = false}) {
    return showGeneralDialog<int>(
      context: context,
      useRootNavigator: true,
      barrierDismissible: true,
      barrierLabel: S.current.selectLine,
      barrierColor: Colors.black.withValues(alpha: 0.25),
      transitionDuration: const Duration(milliseconds: 240),
      transitionBuilder: (context, animation, secondaryAnimation, child) {
        final curved = CurvedAnimation(parent: animation, curve: Curves.easeOutCubic);
        return FadeTransition(
          opacity: curved,
          child: SlideTransition(
            position: Tween<Offset>(begin: const Offset(0, 0.04), end: Offset.zero).animate(curved),
            child: child,
          ),
        );
      },
      pageBuilder: (context, animation, secondaryAnimation) {
        final size = MediaQuery.sizeOf(context);
        return Align(
          alignment: Alignment.bottomRight,
          child: Padding(
            // 与底部按钮栏右边缘对齐，锚定在其上方。
            padding: EdgeInsets.only(right: tv ? 48 : 28, bottom: tv ? 48 : 104),
            child: SizedBox(
              width: tv ? 420 : 340,
              child: LiveGlassPanel(
                radius: 28,
                padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
                child: Material(
                  color: Colors.transparent,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      LiveGlassTitle(S.current.selectLine, fontSize: tv ? 19 : 17),
                      const SizedBox(height: 14),
                      ConstrainedBox(
                        constraints: BoxConstraints(maxHeight: size.height - 220),
                        child: DpadRegion(
                          debugLabel: 'line-glass',
                          verticalEdge: DpadEdgeBehavior.stop,
                          horizontalEdge: DpadEdgeBehavior.stop,
                          // TV 聚焦放大 1.06 后整宽条目左右缘越过列表
                          // 视口，默认 hardEdge 把放大填充切平，焦点环
                          // （根 Overlay 不裁剪）悬在可见填充外不贴合。
                          // 与影视选集面板同款：放开列表裁剪、外层
                          // ClipRect 只横向放宽 16（够条目宽 380×3%+环，
                          // 落在面板 20 内边距内），纵向仍按视口裁剪。
                          child: ClipRect(
                            clipper: _LinePanelHorizontalClipper(tv ? 16 : 0),
                            child: ListView.builder(
                              clipBehavior: tv ? Clip.none : Clip.hardEdge,
                              shrinkWrap: true,
                              itemCount: sources.length,
                              itemBuilder: (context, index) {
                                final selected = _sourceIndex == index;
                                return Padding(
                                  padding: const EdgeInsets.only(bottom: 8),
                                  child: AppFocusable(
                                    autofocus: tv && selected,
                                    // 线路条目圆角 14，焦点框同圆角。
                                    focusRadius: 14,
                                    // 与影视选集条目同款显式高亮：按放大
                                    // 1.06 后矩形绘制，只外扩 1 让 2px 环
                                    // 骑按钮边缘、同心圆角 14×1.06+1 贴合；
                                    // 走全局高亮时圆角靠形状探测，与放大后
                                    // 按钮不一致，框比按钮大一圈。
                                    highlight: tv
                                        ? DpadHighlight(
                                            duration: const Duration(milliseconds: 240),
                                            curve: Curves.easeOutCubic,
                                            padding: const EdgeInsets.all(1),
                                            nudgeOffset: 8,
                                            effects: [
                                              DpadHighlightSpotlightEffect(
                                                color: AppTheme.accent,
                                                opacity: 0.16,
                                                borderRadius: 14 * 1.06 + 1,
                                              ),
                                              DpadHighlightRingEffect(
                                                color: AppTheme.accent,
                                                width: 2,
                                                pressedScale: 0.98,
                                                borderRadius: 14 * 1.06 + 1,
                                              ),
                                            ],
                                          )
                                        : null,
                                    onSelect: selected ? null : () => Navigator.pop(context, index),
                                    builder: (context, state, child) {
                                      return AnimatedContainer(
                                        duration: const Duration(milliseconds: 180),
                                        curve: Curves.easeOutCubic,
                                        height: tv ? 64 : 54,
                                        padding: const EdgeInsets.symmetric(horizontal: 16),
                                        decoration: BoxDecoration(
                                          color: selected
                                              ? AppTheme.accent.withValues(alpha: 0.16)
                                              : Colors.white.withValues(alpha: state.focused ? 0.1 : 0.05),
                                          borderRadius: BorderRadius.circular(14),
                                        ),
                                        child: Row(
                                          children: [
                                            FutureBuilder<Color>(
                                              future: LatencyCheckerUtil.checkLatencies(
                                                sources[index],
                                                userAgent: _channelListModel?.uaHint,
                                              ),
                                              initialData: Colors.transparent,
                                              builder: (context, snapshot) {
                                                return Container(
                                                  width: 8,
                                                  height: 8,
                                                  decoration: BoxDecoration(color: snapshot.data, shape: BoxShape.circle),
                                                );
                                              },
                                            ),
                                            const SizedBox(width: 12),
                                            Expanded(
                                              child: Text(
                                                S.current.lineIndex(index + 1),
                                                style: TextStyle(
                                                  color: selected ? Colors.white : Colors.white.withValues(alpha: 0.78),
                                                  fontSize: tv ? 17 : 15,
                                                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                                                ),
                                              ),
                                            ),
                                            if (selected)
                                              Container(
                                                width: 22,
                                                height: 22,
                                                decoration: BoxDecoration(color: AppTheme.bright, shape: BoxShape.circle),
                                                child: const Icon(Icons.check, color: Colors.white, size: 15),
                                              ),
                                          ],
                                        ),
                                      );
                                    },
                                    child: const SizedBox.shrink(),
                                  ),
                                );
                              },
                            ),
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
      },
    );
  }

  AiPlaybackContext _aiPlaybackContext() => AiPlaybackContext(
    kind: 'live',
    title: _currentChannel?.title ?? '',
    channelName: _currentChannel?.title ?? '',
    isPlaying: _playerController?.value.isPlaying ?? isPlaying,
    servers: [for (var i = 0; i < (_currentChannel?.urls?.length ?? 0); i++) '线路${i + 1}'],
    currentServer: '线路${_sourceIndex + 1}',
  );

  Future<Map<String, dynamic>> _handleAiPlayback(String action, Map<String, dynamic> args) async {
    switch (action) {
      case 'pause':
        await _playerController?.pause();
        return {'ok': true, 'message': '已暂停直播'};
      case 'resume':
      case 'play':
        await _playerController?.play();
        return {'ok': true, 'message': '已继续播放'};
      case 'toggle':
        if (_playerController?.value.isPlaying ?? false) {
          await _playerController?.pause();
        } else {
          await _playerController?.play();
        }
        return {'ok': true, 'isPlaying': _playerController?.value.isPlaying ?? false};
      case 'next_channel':
        _nextChannel();
        return {'ok': true, 'message': '已切到下一个频道'};
      case 'previous_channel':
        _previousChannel();
        return {'ok': true, 'message': '已切到上一个频道'};
      case 'switch_channel':
        final wanted = '${args['value'] ?? args['name'] ?? ''}'.trim().toLowerCase().replaceAll(RegExp(r'[\s-]'), '');
        Channel? found;
        for (final group in _channelListModel?.playList ?? const <PlayModel>[]) {
          for (final ch in group.channel ?? const <Channel>[]) {
            final title = (ch.title ?? '').toLowerCase().replaceAll(RegExp(r'[\s-]'), '');
            if (title == wanted || title.contains(wanted) || wanted.contains(title)) {
              found = ch;
              break;
            }
          }
          if (found != null) break;
        }
        if (found == null) return {'ok': false, 'error': '当前直播订阅里没找到这个频道'};
        _onTapChannel(found);
        return {'ok': true, 'channel': found.title};
      case 'switch_server':
        _switchSource();
        return {'ok': true, 'message': '已切换直播线路'};
      case 'set_volume':
        final v = (args['volume'] as num?)?.toDouble() ?? double.tryParse('${args['value'] ?? ''}');
        if (v == null) return {'ok': false, 'error': '音量请给 0-100'};
        final normalized = (v > 1 ? v / 100 : v).clamp(0.0, 1.0);
        await _playerController?.setVolume(normalized);
        return {'ok': true, 'volume': (normalized * 100).round()};
      case 'live_guide':
        final groups = <Map<String, dynamic>>[];
        for (final group in _channelListModel?.playList ?? const <PlayModel>[]) {
          groups.add({
            'group': group.group ?? '',
            'channels': [for (final ch in (group.channel ?? const <Channel>[]).take(30)) ch.title ?? ''],
          });
        }
        final epg = await EpgUtil.getEpg(_currentChannel);
        return {
          'ok': true,
          'currentChannel': _currentChannel?.title ?? '',
          'groups': groups.take(20).toList(),
          'epg': epg == null
              ? null
              : [
                  for (final e in epg.epgData ?? const <EpgData>[]) {'title': e.title, 'start': e.start, 'end': e.end},
                ],
        };
      default:
        return {'ok': false, 'error': '直播不支持这个动作: $action'};
    }
  }

  void _nextChannel() {
    if (toastString == 'UNKNOWN') return;
    final lastIndex = _channelSerialNum + 1;
    final channel = M3uUtil.serialNumMap[lastIndex.toString()];
    if (channel != null) {
      _channelListModel!.playChannelIndex = channel.channelIndex;
      _channelListModel!.playGroupIndex = channel.groupIndex;
      _onTapChannel.call(channel);
    } else {
      AppToast.show(S.current.lastProgram);
    }
  }

  void _previousChannel() {
    if (toastString == 'UNKNOWN') return;
    final lastIndex = _channelSerialNum - 1;
    final channel = M3uUtil.serialNumMap[lastIndex.toString()];
    if (channel != null) {
      _channelListModel!.playChannelIndex = channel.channelIndex;
      _channelListModel!.playGroupIndex = channel.groupIndex;
      _onTapChannel.call(channel);
    } else {
      AppToast.show(S.current.firstProgram);
    }
  }

  void _switchSource() {
    if (toastString == 'UNKNOWN') return;
    _sourceIndex = (_sourceIndex + 1) % _currentChannel!.urls!.length;
    if (_currentChannel!.urls!.length == 1) {
      AppToast.show(S.current.noMoreLines);
    }
    unawaited(_playVideo('switchSource点击屏幕切换线路方法进入'));
  }

  Future<void> _pushSettingPage(BuildContext context) async {
    LogUtil.v('设置：：：：');
    unawaited(_playerController?.setVolume(0).catchError((_) {}) ?? Future<void>.value());
    await M3uUtil.openAddSource(context);
    final isChange = await M3uUtil.isChangeChannelLink();
    if (isChange) {
      unawaited(_parseData());
    } else {
      unawaited(_playerController?.setVolume(1).catchError((_) {}) ?? Future<void>.value());
    }
  }

  void _pushChannelDrawer(BuildContext context) {
    if (toastString == 'UNKNOWN') return;
    LogUtil.v('节目菜单：：：：');
    Scaffold.of(context).openDrawer();
  }
}

/// 线路面板横向裁剪放宽：TV 聚焦放大后整宽条目左右溢出列表
/// 视口，只横向放宽 [expand] 让放大填充完整可见、焦点环骑边缘，
/// 纵向不放宽，滚动内容不盖标题行。
class _LinePanelHorizontalClipper extends CustomClipper<Rect> {
  final double expand;
  const _LinePanelHorizontalClipper(this.expand);

  @override
  Rect getClip(Size size) => Rect.fromLTRB(-expand, 0, size.width + expand, size.height);

  @override
  bool shouldReclip(_LinePanelHorizontalClipper oldClipper) => oldClipper.expand != expand;
}
