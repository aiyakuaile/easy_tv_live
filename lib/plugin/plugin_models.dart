/// 影视插件订阅的数据模型：订阅列表、插件元信息、内容条目、播放信息。
library;

import '../generated/l10n.dart';

/// 容错 int 解析：null/缺失/字符串数字/异常类型都安全返回 0。
int _intValue(dynamic value) {
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value) ?? 0;
  return 0;
}

/// meta.timeouts 秒数容错解析（数字/字符串数字，其余 0）。
int _timeoutSec(dynamic value) {
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value) ?? 0;
  return 0;
}

/// 流过期时间归一化为毫秒 epoch：插件声明毫秒，部分给秒；
/// 小于 1e11 的按秒放大，无效/缺失返回 0。
int normalizeExpiresAt(dynamic value) {
  final n = value is num ? value.toInt() : (value is String ? int.tryParse(value) ?? 0 : 0);
  if (n <= 0) return 0;
  return n < 100000000000 ? n * 1000 : n;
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

  Map<String, dynamic> toJson() => {
    'url': url,
    'name': name,
    'addedAt': addedAt,
    'updatedAt': updatedAt,
    'sources': sources.map((e) => e.toJson()).toList(),
  };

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

  /// 插件类型：source 数据源 / resolver 解析器。解析器不作为影视源
  /// 出现在源列表与首页，只在播放页流需要解析时被宿主调用。
  final String kind;

  /// 解析器声明能处理的主机模式：精确主机、*.example.com（任意子域，
  /// 不含 example.com 本身）、*（任意主机）。数据源为空。
  final List<String> matches;

  /// kind 是否已确认（读过 meta 或清单声明）。旧数据未确认时
  /// meta 补齐会重读一次，避免解析器以默认 source 漏进源列表。
  final bool kindKnown;

  /// 源引擎：plugin 插件源（默认，旧数据）/ cms 采集接口源。
  /// 采集源的 [url] 是接口地址而非插件文件，由原生封装驱动，
  /// 不下载插件、不读 meta，mature/kind 导入时即确认。
  final String engine;

  /// 采集源的站点根地址（详情页兜底用），插件源为空。
  final String detailUrl;

  /// 采集源清单声明的接口形态：json / xml（响应仍按内容自检）。
  final String apiFormat;

  bool get isResolver => kind == 'resolver';
  bool get isCms => engine == 'cms';

  const PluginSourceInfo({
    required this.id,
    required this.name,
    this.version = '',
    required this.url,
    this.description = '',
    this.localPath = '',
    this.mature = false,
    this.matureKnown = false,
    this.kind = 'source',
    this.matches = const [],
    this.kindKnown = false,
    this.engine = 'plugin',
    this.detailUrl = '',
    this.apiFormat = 'json',
  });

  PluginSourceInfo copyWith({
    String? localPath,
    bool? mature,
    bool? matureKnown,
    String? name,
    String? version,
    String? description,
    String? kind,
    List<String>? matches,
    bool? kindKnown,
    String? engine,
    String? detailUrl,
    String? apiFormat,
  }) => PluginSourceInfo(
    id: id,
    name: name ?? this.name,
    version: version ?? this.version,
    url: url,
    description: description ?? this.description,
    localPath: localPath ?? this.localPath,
    mature: mature ?? this.mature,
    matureKnown: matureKnown ?? this.matureKnown,
    kind: kind ?? this.kind,
    matches: matches ?? this.matches,
    kindKnown: kindKnown ?? this.kindKnown,
    engine: engine ?? this.engine,
    detailUrl: detailUrl ?? this.detailUrl,
    apiFormat: apiFormat ?? this.apiFormat,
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
    'kind': kind,
    'matches': matches,
    'kindKnown': kindKnown,
    'engine': engine,
    'detailUrl': detailUrl,
    'apiFormat': apiFormat,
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
    kind: json['kind']?.toString() ?? 'source',
    matches: _stringList(json['matches']),
    kindKnown: json['kindKnown'] == true,
    engine: json['engine']?.toString() ?? 'plugin',
    detailUrl: json['detailUrl']?.toString() ?? '',
    apiFormat: json['apiFormat']?.toString() ?? 'json',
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

  /// 解析器（kind=resolver）能处理的主机模式，见 [PluginSourceInfo.matches]。
  final List<String> matches;
  final bool mature;
  final bool allowInsecureHttp;
  final Map<String, String> defaultHeaders;
  final List<Map<String, dynamic>> settings;

  /// 插件声明必需的宿主能力（如 crypto.rsaEncrypt、codec.decodeText）。
  /// 宿主不支持其中任一项时拒绝加载，见 plugin_host 的能力集判定。
  final List<String> requires;

  /// 插件声明会用到的宿主可选能力（HPP meta.features，如 webview、
  /// charset.legacy）。仅提示宿主/界面参考，不做拦截：宿主没有的
  /// 能力插件应自行降级（与非官方的 requires 拦截不同）。
  final List<String> features;

  /// 插件更新地址（新版插件文件或更新说明页），未声明为空。
  final String updateUrl;

  /// 插件声明会打开/跳转的链接域名（深链/外链白名单），未声明为空。
  final List<String> linkDomains;

  /// 插件声明的调用超时（秒）：read 读类（首页/分类/搜索/详情/直播列表），
  /// playback 取流类（resolvePlayback/resolveLive/解析器）。0 表示未声明，
  /// 宿主用固定默认值。
  final int readTimeoutSec;
  final int playbackTimeoutSec;

  const PluginMeta({
    required this.id,
    required this.name,
    this.version = '',
    this.protocol = 1,
    this.description = '',
    this.kind = 'source',
    this.matches = const [],
    this.mature = false,
    this.allowInsecureHttp = false,
    this.defaultHeaders = const {},
    this.settings = const [],
    this.requires = const [],
    this.features = const [],
    this.updateUrl = '',
    this.linkDomains = const [],
    this.readTimeoutSec = 0,
    this.playbackTimeoutSec = 0,
  });

  /// 读类调用超时：声明值钳在 5–120 秒，未声明用宿主默认。
  Duration readTimeout(Duration fallback) => readTimeoutSec > 0 ? Duration(seconds: readTimeoutSec.clamp(5, 120)) : fallback;

  /// 取流类调用超时：声明值钳在 5–180 秒，未声明用宿主默认。
  Duration playbackTimeout(Duration fallback) => playbackTimeoutSec > 0 ? Duration(seconds: playbackTimeoutSec.clamp(5, 180)) : fallback;

  factory PluginMeta.fromJson(Map<String, dynamic> json) => PluginMeta(
    id: json['id']?.toString() ?? '',
    name: json['name']?.toString() ?? '',
    version: json['version']?.toString() ?? '',
    protocol: (json['protocol'] as num?)?.toInt() ?? 1,
    description: json['description']?.toString() ?? '',
    kind: json['kind']?.toString() ?? 'source',
    matches: _stringList(json['matches']),
    mature: json['mature'] == true,
    allowInsecureHttp: json['allowInsecureHttp'] == true,
    defaultHeaders: ((json['defaultHeaders'] as Map?) ?? const {}).map((k, v) => MapEntry(k.toString(), v.toString())),
    settings: ((json['settings'] as List?) ?? const []).whereType<Map>().map((e) => e.cast<String, dynamic>()).toList(),
    requires: _exactStringList(json['requires']),
    features: _exactStringList(json['features']),
    updateUrl: (json['updateUrl'] ?? json['updateURL'] ?? '').toString(),
    linkDomains: _exactStringList(json['linkDomains']),
    readTimeoutSec: _timeoutSec((json['timeouts'] as Map?)?['read']),
    playbackTimeoutSec: _timeoutSec((json['timeouts'] as Map?)?['playback']),
  );
}

/// 图片变换声明：目前支持 aes-cbc 解密（key/iv 为 base64，
/// padding 为 none / pkcs7）。未知 type 原样保留、加载时忽略。
class VodImageTransform {
  final String type;
  final String key;
  final String iv;
  final String padding;
  const VodImageTransform({this.type = '', this.key = '', this.iv = '', this.padding = ''});

  bool get isAesCbc => type.toLowerCase() == 'aes-cbc' && key.isNotEmpty && iv.isNotEmpty;

  factory VodImageTransform.fromJson(Map<String, dynamic> json) => VodImageTransform(
    type: json['type']?.toString() ?? '',
    key: json['key']?.toString() ?? '',
    iv: json['iv']?.toString() ?? '',
    padding: json['padding']?.toString() ?? '',
  );

  Map<String, dynamic> toJson() => {'type': type, 'key': key, 'iv': iv, 'padding': padding};

  @override
  bool operator ==(Object other) =>
      other is VodImageTransform && type == other.type && key == other.key && iv == other.iv && padding == other.padding;

  @override
  int get hashCode => Object.hash(type, key, iv, padding);
}

/// 图片引用：插件可给字符串地址，或 {url, headers, transform} 对象。
/// headers 是封面防盗链头（Referer/User-Agent 等），加载图片时带上；
/// 与插件 meta.defaultHeaders 合并时条目 headers 优先（会话层合并）。
class VodImageRef {
  final String url;
  final Map<String, String> headers;
  final VodImageTransform? transform;
  const VodImageRef({this.url = '', this.headers = const {}, this.transform});

  factory VodImageRef.fromValue(dynamic value) {
    if (value is String) return VodImageRef(url: value);
    if (value is Map) {
      final map = value.cast<String, dynamic>();
      final rawTransform = map['transform'];
      return VodImageRef(
        url: map['url']?.toString() ?? '',
        headers: _headersOf(map['headers']),
        transform: rawTransform is Map ? VodImageTransform.fromJson(rawTransform.cast<String, dynamic>()) : null,
      );
    }
    return const VodImageRef();
  }

  VodImageRef withDefaultHeaders(Map<String, String> defaults) {
    if (defaults.isEmpty) return this;
    return VodImageRef(url: url, headers: {...defaults, ...headers}, transform: transform);
  }
}

Map<String, String> _headersOf(dynamic value) => value is Map ? value.map((k, v) => MapEntry(k.toString(), v.toString())) : const {};

/// 影视条目（海报墙一张卡）。字段按内容模型动态呈现，有什么显示什么。
class VodItem {
  final String id;
  final String title;
  final String cover;

  /// 封面防盗链头与变换（ImageRef 对象形式时才有）。
  final Map<String, String> coverHeaders;
  final VodImageTransform? coverTransform;

  /// 横版图，详情页头部用；没有时退回竖版封面。
  final String backdrop;
  final Map<String, String> backdropHeaders;
  final VodImageTransform? backdropTransform;

  VodImageRef get coverRef => VodImageRef(url: cover, headers: coverHeaders, transform: coverTransform);
  VodImageRef get backdropRef => VodImageRef(url: backdrop, headers: backdropHeaders, transform: backdropTransform);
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
    this.coverHeaders = const {},
    this.coverTransform,
    this.backdrop = '',
    this.backdropHeaders = const {},
    this.backdropTransform,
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

  factory VodItem.fromJson(Map<String, dynamic> json) {
    final coverRef = VodImageRef.fromValue(json['cover'] ?? json['poster']);
    final backdropRef = VodImageRef.fromValue(json['backdrop']);
    return VodItem(
      id: json['id']?.toString() ?? '',
      title: json['title']?.toString() ?? '',
      cover: coverRef.url,
      coverHeaders: coverRef.headers,
      coverTransform: coverRef.transform,
      backdrop: backdropRef.url,
      backdropHeaders: backdropRef.headers,
      backdropTransform: backdropRef.transform,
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
  }

  /// 合并插件默认请求头到封面/横版图（条目 headers 优先）。
  VodItem withDefaultImageHeaders(Map<String, String> defaults) {
    if (defaults.isEmpty) return this;
    return VodItem(
      id: id,
      title: title,
      cover: cover,
      coverHeaders: {...defaults, ...coverHeaders},
      coverTransform: coverTransform,
      backdrop: backdrop,
      backdropHeaders: {...defaults, ...backdropHeaders},
      backdropTransform: backdropTransform,
      type: type,
      badge: badge,
      subtitle: subtitle,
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

/// 字符串列表原样解析（不按 /、空格拆分，域名/能力名含点号不能拆）：
/// 列表逐项转字符串，单字符串只按逗号拆。
List<String> _exactStringList(dynamic value) {
  if (value is List) return value.map((e) => e.toString().trim()).where((e) => e.isNotEmpty).toList();
  if (value is String && value.isNotEmpty) {
    return value.split(RegExp(r'[,，]')).map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
  }
  return const [];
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

/// 筛选项（年份/地区/类型等由插件定义，宿主只渲染）。
class VodFilterOption {
  final String id;
  final String label;
  const VodFilterOption({required this.id, required this.label});

  factory VodFilterOption.fromJson(Map<String, dynamic> json) =>
      VodFilterOption(id: json['id']?.toString() ?? '', label: (json['label'] ?? json['title'] ?? json['id'] ?? '').toString());

  static List<VodFilterOption> listFromValue(dynamic value) {
    if (value is! List) return const [];
    return value
        .whereType<Map>()
        .map((e) => VodFilterOption.fromJson(e.cast<String, dynamic>()))
        .where((e) => e.id.isNotEmpty && e.label.isNotEmpty)
        .toList();
  }
}

/// 一个筛选维度：默认单选，[multiple] 时可多选。
class VodFilter {
  final String id;
  final String label;
  final List<VodFilterOption> options;
  final bool multiple;
  const VodFilter({required this.id, required this.label, required this.options, this.multiple = false});

  factory VodFilter.fromJson(Map<String, dynamic> json) => VodFilter(
    id: json['id']?.toString() ?? '',
    label: (json['label'] ?? json['title'] ?? json['id'] ?? '').toString(),
    options: VodFilterOption.listFromValue(json['options']),
    multiple: json['multiple'] == true,
  );

  static List<VodFilter> listFromValue(dynamic value) {
    if (value is! List) return const [];
    return value
        .whereType<Map>()
        .map((e) => VodFilter.fromJson(e.cast<String, dynamic>()))
        .where((e) => e.id.isNotEmpty && e.options.isNotEmpty)
        .toList();
  }
}

/// 分类筛选+排序定义（getFilters 返回或静态挂在分类上）。
class VodCatalogFilters {
  final List<VodFilter> filters;
  final List<VodFilterOption> sorts;
  const VodCatalogFilters({this.filters = const [], this.sorts = const []});

  bool get isEmpty => filters.isEmpty && sorts.isEmpty;

  factory VodCatalogFilters.fromValue(dynamic value) {
    if (value is List) return VodCatalogFilters(filters: VodFilter.listFromValue(value));
    if (value is! Map) return const VodCatalogFilters();
    final map = value.cast<String, dynamic>();
    return VodCatalogFilters(filters: VodFilter.listFromValue(map['filters']), sorts: VodFilterOption.listFromValue(map['sorts']));
  }
}

/// 分类。
class VodCategory {
  final String id;
  final String label;

  /// 静态筛选/排序（插件在 getCategories 里直接给出时）；
  /// catalog.getFilters 有返回时以它为准。
  final List<VodFilter> filters;
  final List<VodFilterOption> sorts;
  const VodCategory({required this.id, required this.label, this.filters = const [], this.sorts = const []});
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
  final Map<String, String> avatarHeaders;
  final VodImageTransform? avatarTransform;
  const VodPerson({required this.name, this.role = '', this.avatar = '', this.avatarHeaders = const {}, this.avatarTransform});

  factory VodPerson.fromJson(Map<String, dynamic> json) {
    final ref = VodImageRef.fromValue(json['avatar']);
    return VodPerson(
      name: json['name']?.toString() ?? '',
      role: json['role']?.toString() ?? '',
      avatar: ref.url,
      avatarHeaders: ref.headers,
      avatarTransform: ref.transform,
    );
  }

  VodPerson withDefaultImageHeaders(Map<String, String> defaults) => defaults.isEmpty
      ? this
      : VodPerson(name: name, role: role, avatar: avatar, avatarHeaders: {...defaults, ...avatarHeaders}, avatarTransform: avatarTransform);
}

/// 详情：在条目信息之上增加播放列表、演职、相关推荐。
class VodDetail {
  final String id;
  final String title;
  final String cover;
  final Map<String, String> coverHeaders;
  final VodImageTransform? coverTransform;
  final String backdrop;
  final Map<String, String> backdropHeaders;
  final VodImageTransform? backdropTransform;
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
    this.coverHeaders = const {},
    this.coverTransform,
    this.backdrop = '',
    this.backdropHeaders = const {},
    this.backdropTransform,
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
    coverHeaders: coverHeaders,
    coverTransform: coverTransform,
    backdrop: backdrop,
    backdropHeaders: backdropHeaders,
    backdropTransform: backdropTransform,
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

  /// kind=page 时数据源指定的解析器插件 id；空表示按主机模式匹配。
  final String resolverId;

  /// 流地址过期时间（毫秒 epoch，0 未声明）。过期后宿主带
  /// reason:"refresh" 重新解析换新链。
  final int expiresAt;
  const VodStream({
    required this.url,
    this.format = '',
    this.kind = 'media',
    this.label = '',
    this.live = false,
    this.headers = const {},
    this.resolverId = '',
    this.expiresAt = 0,
  });

  factory VodStream.fromJson(Map<String, dynamic> json) => VodStream(
    url: json['url']?.toString() ?? '',
    format: json['format']?.toString() ?? '',
    kind: json['kind']?.toString() ?? 'media',
    label: json['label']?.toString() ?? '',
    live: json['live'] == true,
    headers: _headersOf(json['headers']),
    resolverId: json['resolverId']?.toString() ?? '',
    expiresAt: normalizeExpiresAt(json['expiresAt']),
  );

  VodStream copyWith({bool? live, Map<String, String>? headers, int? expiresAt}) => VodStream(
    url: url,
    format: format,
    kind: kind,
    label: label,
    live: live ?? this.live,
    headers: headers ?? this.headers,
    resolverId: resolverId,
    expiresAt: expiresAt ?? this.expiresAt,
  );
}

/// 一条外挂字幕轨。
class VodSubtitle {
  final String url;

  /// 展示名（如「简体中文」），未给时界面可用 [language] 兜底。
  final String label;

  /// 语言代码（如 zh-CN、en），未声明为空。
  final String language;

  /// 字幕格式：srt / vtt / ass 等，未声明为空（按地址后缀猜）。
  final String format;
  const VodSubtitle({required this.url, this.label = '', this.language = '', this.format = ''});

  factory VodSubtitle.fromJson(Map<String, dynamic> json) => VodSubtitle(
    url: json['url']?.toString() ?? '',
    label: (json['label'] ?? json['title'] ?? json['name'] ?? '').toString(),
    language: (json['language'] ?? json['lang'] ?? '').toString(),
    format: json['format']?.toString() ?? '',
  );

  /// 插件返回的字幕列表容错解析：字符串项视为纯地址，对象项按字段读，
  /// 无地址的项丢弃。
  static List<VodSubtitle> listFromValue(dynamic value) {
    if (value is! List) return const [];
    final out = <VodSubtitle>[];
    for (final entry in value) {
      if (entry is String && entry.isNotEmpty) {
        out.add(VodSubtitle(url: entry));
      } else if (entry is Map) {
        final subtitle = VodSubtitle.fromJson(entry.cast<String, dynamic>());
        if (subtitle.url.isNotEmpty) out.add(subtitle);
      }
    }
    return out;
  }
}

/// 播放解析结果。
class VodPlayback {
  final List<VodStream> streams;
  final List<({String id, String label})> servers;

  /// 外挂字幕轨，插件在播放结果层声明时由会话层填充。
  final List<VodSubtitle> subtitles;

  /// 播放结果层声明的过期时间（毫秒 epoch，0 未声明）；
  /// 多数插件挂在这一层，个别挂在单条 stream 上，两层都认。
  final int expiresAt;
  const VodPlayback({required this.streams, this.servers = const [], this.subtitles = const [], this.expiresAt = 0});

  /// 首选流的有效过期时间：stream 层优先，其次结果层。
  int get effectiveExpiresAt {
    final stream = firstStream;
    if (stream != null && stream.expiresAt > 0) return stream.expiresAt;
    return expiresAt;
  }

  /// 首选可播放流：media 优先，其次 external；page 是待解析的播放页，
  /// 不直接播（会话层先经解析器转成 media/external）。
  VodStream? get firstStream =>
      streams.where((e) => e.url.isNotEmpty && e.kind == 'media').firstOrNull ??
      streams.where((e) => e.url.isNotEmpty && e.kind == 'external').firstOrNull;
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
  final Map<String, String> logoHeaders;
  final VodImageTransform? logoTransform;
  final String now;
  const VodLiveChannel({
    required this.id,
    required this.name,
    this.logo = '',
    this.logoHeaders = const {},
    this.logoTransform,
    this.now = '',
  });
}
