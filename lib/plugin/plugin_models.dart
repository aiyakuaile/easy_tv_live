/// 影视插件订阅的数据模型：订阅列表、插件元信息、内容条目、播放信息。
library;

import '../generated/l10n.dart';

/// 容错 int 解析：null/缺失/字符串数字/异常类型都安全返回 0。
int _intValue(dynamic value) {
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value) ?? 0;
  return 0;
}

/// 一条影视订阅（一个订阅地址，内含一个或多个源）。
class PluginSubscription {
  final String url;
  final String name;
  final List<PluginSourceInfo> sources;
  final int addedAt;

  /// 最近一次刷新时间，未刷新过为 0。
  /// 可空 backing + getter 兜底：旧数据缺失/为 null、以及热重载前创建的
  /// 旧对象（新字段未初始化）都安全返回 0，不抛 Null subtype 错误。
  final int? _updatedAt;
  int get updatedAt => _updatedAt ?? 0;

  const PluginSubscription({required this.url, required this.name, required this.sources, required this.addedAt, this._updatedAt});

  Map<String, dynamic> toJson() => {'url': url, 'name': name, 'addedAt': addedAt, 'updatedAt': updatedAt, 'sources': sources.map((e) => e.toJson()).toList()};

  factory PluginSubscription.fromJson(Map<String, dynamic> json) => PluginSubscription(
    url: json['url']?.toString() ?? '',
    name: json['name']?.toString() ?? '',
    addedAt: _intValue(json['addedAt']),
    updatedAt: _intValue(json['updatedAt']),
    sources: ((json['sources'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => PluginSourceInfo.fromJson(e.cast<String, dynamic>()))
        .toList(),
  );
}

/// 订阅里的一个源（一个插件文件）。
class PluginSourceInfo {
  final String id;
  final String name;
  final String version;
  final String url;
  final String description;

  /// 插件文件下载后的本地缓存路径，未下载为空。
  final String localPath;

  /// 插件 meta 里声明的成人内容标记（下载插件读 meta 后为准）。
  final bool mature;

  /// mature 是否已确认（读过插件 meta）。未确认时成人开关关闭则不展示，
  /// 避免成人源在未下载前以 mature=false 漏出来。
  final bool matureKnown;

  const PluginSourceInfo({
    required this.id,
    required this.name,
    this.version = '',
    required this.url,
    this.description = '',
    this.localPath = '',
    this.mature = false,
    this.matureKnown = false,
  });

  PluginSourceInfo copyWith({String? localPath, bool? mature, bool? matureKnown, String? name, String? version, String? description}) =>
      PluginSourceInfo(
        id: id,
        name: name ?? this.name,
        version: version ?? this.version,
        url: url,
        description: description ?? this.description,
        localPath: localPath ?? this.localPath,
        mature: mature ?? this.mature,
        matureKnown: matureKnown ?? this.matureKnown,
      );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'version': version,
    'url': url,
    'description': description,
    'localPath': localPath,
    'mature': mature,
    'matureKnown': matureKnown,
  };

  factory PluginSourceInfo.fromJson(Map<String, dynamic> json) => PluginSourceInfo(
    id: json['id']?.toString() ?? '',
    name: json['name']?.toString() ?? '',
    version: json['version']?.toString() ?? '',
    url: json['url']?.toString() ?? '',
    description: json['description']?.toString() ?? '',
    localPath: json['localPath']?.toString() ?? '',
    mature: json['mature'] == true,
    matureKnown: json['matureKnown'] == true,
  );
}

/// 插件 meta。
class PluginMeta {
  final String id;
  final String name;
  final String version;
  final int protocol;
  final String description;
  final String kind;
  final bool mature;
  final bool allowInsecureHttp;
  final Map<String, String> defaultHeaders;
  final List<Map<String, dynamic>> settings;

  const PluginMeta({
    required this.id,
    required this.name,
    this.version = '',
    this.protocol = 1,
    this.description = '',
    this.kind = 'source',
    this.mature = false,
    this.allowInsecureHttp = false,
    this.defaultHeaders = const {},
    this.settings = const [],
  });

  factory PluginMeta.fromJson(Map<String, dynamic> json) => PluginMeta(
    id: json['id']?.toString() ?? '',
    name: json['name']?.toString() ?? '',
    version: json['version']?.toString() ?? '',
    protocol: (json['protocol'] as num?)?.toInt() ?? 1,
    description: json['description']?.toString() ?? '',
    kind: json['kind']?.toString() ?? 'source',
    mature: json['mature'] == true,
    allowInsecureHttp: json['allowInsecureHttp'] == true,
    defaultHeaders: ((json['defaultHeaders'] as Map?) ?? const {}).map((k, v) => MapEntry(k.toString(), v.toString())),
    settings: ((json['settings'] as List?) ?? const []).whereType<Map>().map((e) => e.cast<String, dynamic>()).toList(),
  );
}

/// 影视条目（海报墙一张卡）。字段按内容模型动态呈现，有什么显示什么。
class VodItem {
  final String id;
  final String title;
  final String cover;

  /// 横版图，详情页头部用；没有时退回竖版封面。
  final String backdrop;
  final String type;
  final String badge;
  final String subtitle;
  final String description;
  final List<String> tags;

  /// 评分 0–10，0 表示未提供。
  final double score;

  /// 年份，0 表示未提供。
  final int year;

  /// 地区（内容模型外常见扩展字段，插件给了就显示）。
  final String region;

  /// 更新状态：ongoing / finished / upcoming，空表示未提供。
  final String status;
  final int episodeCount;
  final int totalEpisodes;
  final int durationSec;

  const VodItem({
    required this.id,
    required this.title,
    this.cover = '',
    this.backdrop = '',
    this.type = '',
    this.badge = '',
    this.subtitle = '',
    this.description = '',
    this.tags = const [],
    this.score = 0,
    this.year = 0,
    this.region = '',
    this.status = '',
    this.episodeCount = 0,
    this.totalEpisodes = 0,
    this.durationSec = 0,
  });

  factory VodItem.fromJson(Map<String, dynamic> json) => VodItem(
    id: json['id']?.toString() ?? '',
    title: json['title']?.toString() ?? '',
    cover: _imageUrl(json['cover'] ?? json['poster']),
    backdrop: _imageUrl(json['backdrop']),
    type: json['type']?.toString() ?? '',
    badge: (json['badge'] ?? json['note'] ?? '').toString(),
    subtitle: (json['subtitle'] ?? '').toString(),
    description: (json['description'] ?? json['synopsis'] ?? '').toString(),
    tags: _stringList(json['tags'] ?? json['genres']),
    score: (json['score'] as num?)?.toDouble() ?? double.tryParse('${json['score'] ?? ''}') ?? 0,
    year: (json['year'] as num?)?.toInt() ?? int.tryParse('${json['year'] ?? ''}') ?? 0,
    region: (json['region'] ?? json['area'] ?? json['country'] ?? '').toString(),
    status: json['status']?.toString() ?? '',
    episodeCount: (json['episodeCount'] as num?)?.toInt() ?? 0,
    totalEpisodes: (json['totalEpisodes'] as num?)?.toInt() ?? 0,
    durationSec: (json['durationSec'] as num?)?.toInt() ?? 0,
  );

  /// 类型中文名，未知/未提供返回空。
  String get typeLabel => switch (type) {
    'movie' => S.current.vodTypeMovie,
    'series' => S.current.vodTypeSeries,
    'anime' => S.current.vodTypeAnime,
    'variety' => S.current.vodTypeVariety,
    'documentary' => S.current.vodTypeDocumentary,
    'short' => S.current.vodTypeShort,
    'live' => S.current.vodTypeLive,
    _ => '',
  };

  String get statusLabel => switch (status) {
    'ongoing' => episodeCount > 0 ? S.current.vodUpdatedToEpisode(episodeCount) : S.current.vodOngoing,
    'finished' => totalEpisodes > 0 ? S.current.vodTotalEpisodes(totalEpisodes) : S.current.vodSeriesFinished,
    'upcoming' => S.current.vodUpcoming,
    _ => '',
  };

  /// 卡片副标题：优先插件给的 subtitle，否则拼年份/类型/状态。
  String get cardSubtitle {
    if (subtitle.isNotEmpty) return subtitle;
    return [if (year > 0) '$year', typeLabel, statusLabel].where((e) => e.isNotEmpty).join(' · ');
  }
}

String _imageUrl(dynamic value) {
  if (value is String) return value;
  if (value is Map) return value['url']?.toString() ?? '';
  return '';
}

List<String> _stringList(dynamic value) {
  if (value is List) return value.map((e) => e.toString()).where((e) => e.isNotEmpty).toList();
  if (value is String && value.isNotEmpty) {
    return value.split(RegExp(r'[,，/、\s]+')).where((e) => e.isNotEmpty).toList();
  }
  return const [];
}

/// 分页结果。
class VodPage<T> {
  final List<T> items;
  final String? next;
  const VodPage(this.items, this.next);
}

/// 首页分区。
class VodSection {
  final String id;
  final String title;
  final List<VodItem> items;
  const VodSection({required this.id, required this.title, required this.items});
}

/// 分类。
class VodCategory {
  final String id;
  final String label;
  const VodCategory({required this.id, required this.label});
}

/// 一集。
class VodEpisode {
  final String id;
  final String label;
  final int index;
  final String title;
  final int? season;
  final double? episodeNumber;
  final int durationSec;
  final bool locked;
  final String lockReason;

  const VodEpisode({
    required this.id,
    required this.label,
    this.index = 0,
    this.title = '',
    this.season,
    this.episodeNumber,
    this.durationSec = 0,
    this.locked = false,
    this.lockReason = '',
  });

  factory VodEpisode.fromJson(Map<String, dynamic> json, int fallbackIndex) => VodEpisode(
    id: json['id']?.toString() ?? '',
    label: (json['label'] ?? json['title'] ?? '${fallbackIndex + 1}').toString(),
    index: (json['index'] as num?)?.toInt() ?? fallbackIndex + 1,
    title: json['title']?.toString() ?? '',
    season: (json['season'] as num?)?.toInt(),
    episodeNumber: (json['episodeNumber'] as num?)?.toDouble(),
    durationSec: (json['durationSec'] as num?)?.toInt() ?? 0,
    locked: json['locked'] == true,
    lockReason: json['lockReason']?.toString() ?? '',
  );
}

/// 一条播放列表（线路）。
class VodPlaylist {
  final String id;
  final String label;

  /// main / dub / extra / other，默认 main。
  final String kind;
  final List<VodEpisode> episodes;
  const VodPlaylist({required this.id, required this.label, this.kind = 'main', required this.episodes});
}

/// 演职人员。
class VodPerson {
  final String name;
  final String role;
  final String avatar;
  const VodPerson({required this.name, this.role = '', this.avatar = ''});

  factory VodPerson.fromJson(Map<String, dynamic> json) =>
      VodPerson(name: json['name']?.toString() ?? '', role: json['role']?.toString() ?? '', avatar: _imageUrl(json['avatar']));
}

/// 详情：在条目信息之上增加播放列表、演职、相关推荐。
class VodDetail {
  final String id;
  final String title;
  final String cover;
  final String backdrop;
  final String type;
  final String description;
  final List<String> tags;
  final double score;
  final int year;
  final String region;
  final String status;
  final int episodeCount;
  final int totalEpisodes;
  final int durationSec;
  final List<VodPerson> people;
  final List<VodItem> related;

  /// 季展示名：季号 -> 名称。
  final Map<int, String> seasonLabels;
  final List<VodPlaylist> playlists;

  const VodDetail({
    required this.id,
    required this.title,
    this.cover = '',
    this.backdrop = '',
    this.type = '',
    this.description = '',
    this.tags = const [],
    this.score = 0,
    this.year = 0,
    this.region = '',
    this.status = '',
    this.episodeCount = 0,
    this.totalEpisodes = 0,
    this.durationSec = 0,
    this.people = const [],
    this.related = const [],
    this.seasonLabels = const {},
    required this.playlists,
  });

  /// 复用条目的标签拼装逻辑（类型/状态中文名）。
  VodItem get asItem => VodItem(
    id: id,
    title: title,
    cover: cover,
    backdrop: backdrop,
    type: type,
    description: description,
    tags: tags,
    score: score,
    year: year,
    region: region,
    status: status,
    episodeCount: episodeCount,
    totalEpisodes: totalEpisodes,
    durationSec: durationSec,
  );
}

/// 一条可播放流。
class VodStream {
  final String url;
  final String format;
  final String kind;
  final String label;
  final bool live;
  final Map<String, String> headers;
  const VodStream({required this.url, this.format = '', this.kind = 'media', this.label = '', this.live = false, this.headers = const {}});

  factory VodStream.fromJson(Map<String, dynamic> json) => VodStream(
    url: json['url']?.toString() ?? '',
    format: json['format']?.toString() ?? '',
    kind: json['kind']?.toString() ?? 'media',
    label: json['label']?.toString() ?? '',
    live: json['live'] == true,
    headers: ((json['headers'] as Map?) ?? const {}).map((k, v) => MapEntry(k.toString(), v.toString())),
  );
}

/// 播放解析结果。
class VodPlayback {
  final List<VodStream> streams;
  final List<({String id, String label})> servers;
  const VodPlayback({required this.streams, this.servers = const []});

  VodStream? get firstStream => streams.where((e) => e.url.isNotEmpty && e.kind == 'media').firstOrNull;
}

/// 直播分组与频道（插件 live 能力）。
class VodLiveGroup {
  final String id;
  final String label;
  const VodLiveGroup({required this.id, required this.label});
}

class VodLiveChannel {
  final String id;
  final String name;
  final String logo;
  final String now;
  const VodLiveChannel({required this.id, required this.name, this.logo = '', this.now = ''});
}
