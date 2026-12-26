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

abstract final class AiPlaybackBus {
  static Object? _owner;
  static AiPlaybackHandler? _handler;
  static AiPlaybackContextProvider? _contextProvider;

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
