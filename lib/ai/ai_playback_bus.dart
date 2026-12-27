/// AI 播放命令总线：当前播放页（影视/直播）注册自己，AI 工具经总线
/// 下发暂停/快进/倍速/下一集/换线路/音量/换台等命令，并读当前上下文。
/// 没有播放页注册时命令返回未播放，不假装成功。
class AiPlaybackContext {
  final String kind; // vod / live
  final String title;
  final String episodeLabel;
  final bool isPlaying;
  final int positionSec;
  final int durationSec;
  final double speed;
  final int episodeIndex;
  final int episodeCount;
  final List<String> servers;
  final String currentServer;
  final String channelName;
  const AiPlaybackContext({
    required this.kind,
    this.title = '',
    this.episodeLabel = '',
    this.isPlaying = false,
    this.positionSec = 0,
    this.durationSec = 0,
    this.speed = 1,
    this.episodeIndex = 0,
    this.episodeCount = 0,
    this.servers = const [],
    this.currentServer = '',
    this.channelName = '',
  });
  Map<String, dynamic> toJson() => {
    'kind': kind,
    'title': title,
    'episodeLabel': episodeLabel,
    'isPlaying': isPlaying,
    'positionSec': positionSec,
    'durationSec': durationSec,
    'speed': speed,
    'episode': episodeCount > 0 ? episodeIndex + 1 : null,
    'episodeCount': episodeCount,
    'servers': servers,
    'currentServer': currentServer,
    'channelName': channelName,
  };
}

typedef AiPlaybackHandler = Future<Map<String, dynamic>> Function(String action, Map<String, dynamic> args);
typedef AiPlaybackContextProvider = AiPlaybackContext? Function();

/// 直播首页挂起/恢复：影视播放页叠在直播首页上时，直播控制器
/// 必须先释放、影视退出后再恢复重播，全局同一时刻只留一个
/// 视频播放器（两边还共用播放内核切换，叠播会互相抢内核）。
typedef LiveHomeSuspend = Future<void> Function();
typedef LiveHomeResume = Future<void> Function();

abstract final class AiPlaybackBus {
  static Object? _owner;
  static AiPlaybackHandler? _handler;
  static AiPlaybackContextProvider? _contextProvider;

  static Object? _liveHomeOwner;
  static LiveHomeSuspend? _suspendLiveHome;
  static LiveHomeResume? _resumeLiveHome;

  /// 最近一次挂起释放的 Future：直播页被切首页销毁注销后，
  /// 影视起播再问挂起仍要等这次释放完成，不能当已释放。
  static Future<void>? _liveSuspendFuture;

  /// 当前占用播放的影视播放页。直播首页在影视播放期间才挂载
  /// （如播放中切了使用中的直播源）时据此先挂起，不后台自播。
  static Object? _vodPlayerOwner;
  static bool get vodPlayerActive => _vodPlayerOwner != null;

  static void setVodPlayerActive(Object owner) => _vodPlayerOwner = owner;

  static void clearVodPlayerActive(Object owner) {
    if (identical(_vodPlayerOwner, owner)) _vodPlayerOwner = null;
  }

  static void registerLiveHome(Object owner, {required LiveHomeSuspend suspend, required LiveHomeResume resume}) {
    _liveHomeOwner = owner;
    _suspendLiveHome = suspend;
    _resumeLiveHome = resume;
  }

  static void unregisterLiveHome(Object owner) {
    if (!identical(_liveHomeOwner, owner)) return;
    _liveHomeOwner = null;
    _suspendLiveHome = null;
    _resumeLiveHome = null;
  }

  /// 挂起直播首页并等其控制器释放完成；无直播首页时立即返回。
  static Future<void> suspendLiveHome() async {
    try {
      final suspend = _suspendLiveHome;
      if (suspend != null) {
        _liveSuspendFuture = suspend();
      }
      await _liveSuspendFuture;
    } catch (_) {}
  }

  /// 影视播放页退出后恢复直播首页播放当前频道。
  /// 首页已切影视、直播页已销毁时无注册，直接返回不恢复。
  static Future<void> resumeLiveHome() async {
    _liveSuspendFuture = null;
    try {
      await _resumeLiveHome?.call();
    } catch (_) {}
  }

  static void register(Object owner, AiPlaybackHandler handler, AiPlaybackContextProvider contextProvider) {
    _owner = owner;
    _handler = handler;
    _contextProvider = contextProvider;
  }

  static void unregister(Object owner) {
    if (!identical(_owner, owner)) return;
    _owner = null;
    _handler = null;
    _contextProvider = null;
  }

  static AiPlaybackContext? get context => _contextProvider?.call();
  static bool get hasPlayer => _handler != null;

  static Future<Map<String, dynamic>> dispatch(String action, Map<String, dynamic> args) async {
    final handler = _handler;
    if (handler == null) {
      return {'ok': false, 'error': '当前没有正在播放的内容，先播放一部作品或一个直播频道再控制'};
    }
    try {
      return await handler(action, args);
    } catch (_) {
      return {'ok': false, 'error': '播放控制执行失败'};
    }
  }
}
