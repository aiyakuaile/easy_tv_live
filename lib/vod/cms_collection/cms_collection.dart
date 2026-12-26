/// 影视采集接口的统一封装（纯解析层，无网络、无界面依赖）。
///
/// 采集接口是影视站点的事实标准约定：一个接口地址加 `ac` 参数
/// 就能拿分类（ac=list）、分类列表（ac=videolist&t=&pg=）、
/// 搜索（ac=videolist&wd=&pg=）与详情（ac=videolist&ids=），
/// 返回 JSON 或 XML 两种形态。本文件把订阅清单的各种包装形态
/// 与接口响应的两种形态统一解析成同一组数据结构，
/// 上层（订阅存储、会话、界面）只跟这组结构打交道。
library;

import 'dart:convert';

import 'package:crypto/crypto.dart' as crypto_pkg;
import 'package:xml/xml.dart' as xml_pkg;

/// 接口返回形态。实际响应以内容自检为准（JSON/XML 自动识别），
/// 这里只是清单声明的提示。
enum CmsApiFormat { json, xml }

/// 一个采集接口源的配置（订阅清单里的一项）。
class CmsSourceConfig {
  final String name;

  /// 采集接口地址，如 https://example.com/api.php/provide/vod
  final String apiUrl;

  /// 站点根地址（详情页兜底抓取用），可空，空时由接口地址推导。
  final String detailUrl;

  /// 清单声明的成人标记，导入即确认。
  final bool isAdult;
  final CmsApiFormat format;

  const CmsSourceConfig({
    required this.name,
    required this.apiUrl,
    this.detailUrl = '',
    this.isAdult = false,
    this.format = CmsApiFormat.json,
  });

  /// 源的稳定标识：接口地址哈希。清单刷新、源顺序变化都不影响，
  /// 启用开关/成人开关/收藏/历史靠它对齐。
  String get stableId => 'cms_${crypto_pkg.sha1.convert(utf8.encode(apiUrl.trim())).toString().substring(0, 16)}';

  CmsSourceConfig withName(String name) =>
      CmsSourceConfig(name: name, apiUrl: apiUrl, detailUrl: detailUrl, isAdult: isAdult, format: format);

  /// 站点根地址：优先清单给的 detail，否则取接口地址的 origin。
  String get siteRoot {
    if (detailUrl.trim().isNotEmpty) return detailUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final uri = Uri.tryParse(apiUrl.trim());
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) return '';
    return uri.origin;
  }
}

/// 订阅清单解析结果。
class CmsSubscriptionParse {
  final String name;
  final List<CmsSourceConfig> sources;

  /// 跳过的不支持条目数（爬虫类源、缺接口地址等），供界面提示。
  final int skipped;
  const CmsSubscriptionParse({this.name = '', required this.sources, this.skipped = 0});
}

/// 地址本身就是单个采集接口（路径命中采集接口约定）。
///
/// 入口文件不止 `api.php` 一种：不少站点改名成 `xxxapi.php`
/// （如 `xinlangapi.php/provide/vod`）。按路径段匹配——某段以
/// `api.php` 结尾、紧跟 `provide/vod` 两段才算命中，普通链接里
/// 偶然出现这些词不会误伤。
bool isCmsApiUrl(String url) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) return false;
  final segments = uri.pathSegments.map((e) => e.toLowerCase()).toList();
  final entryPattern = RegExp(r'^[a-z0-9_.-]*api\.php$');
  for (var i = 0; i + 2 < segments.length; i++) {
    if (!entryPattern.hasMatch(segments[i])) continue;
    if (segments[i + 1] != 'provide') continue;
    final vod = segments[i + 2];
    if (vod == 'vod' || vod.startsWith('vod.')) return true;
  }
  return false;
}

/// 解析订阅清单内容。识别不了返回 null（调用方走其他订阅类型）；
/// 识别出是采集源清单但没有可用源时返回空 sources + skipped，
/// 调用方据此报错提示，而不是猜测或误当其他订阅。
///
/// 支持的包装形态：
/// - `{name, sources: [{name, url, detail, isAdult}]}` 源列表
/// - 裸数组 `[{name, url/baseUrl}]` 或纯地址字符串数组
/// - `{sites: [{name, type, api}]}` 站点清单：type 1 为 JSON 采集接口、
///   type 0 为 XML 采集接口，type 3 为爬虫类源（不支持，跳过计数），
///   其余类型仅当 api 命中采集接口约定时采信
/// 直播相关字段（liveSources / lives 等）一律忽略，不解析。
CmsSubscriptionParse? parseCmsSubscription(String content, {required String baseUrl}) {
  final text = content.trimLeft().replaceFirst('\uFEFF', '').trimLeft();
  if (!text.startsWith('{') && !text.startsWith('[')) return null;
  final decoded = decodeTolerantJson(text);
  if (decoded == null) return null;
  final base = Uri.tryParse(baseUrl);

  String resolve(String raw) {
    final value = raw.trim();
    if (value.isEmpty || base == null) return value;
    try {
      return base.resolve(value).toString();
    } catch (_) {
      return value;
    }
  }

  // 裸数组：纯点播源列表。
  if (decoded is List) {
    final result = _parseSourceEntries(decoded, resolve);
    // 数组里一个像源的条目都没有：不是采集源清单，不猜。
    if (result.sources.isEmpty && result.skipped == 0) return null;
    return CmsSubscriptionParse(sources: result.sources, skipped: result.skipped);
  }
  if (decoded is! Map) return null;
  final map = decoded.cast<String, dynamic>();
  // 插件清单走原有协议，这里不接管。
  if (map['plugins'] is List) return null;
  // 清单名有的写 name、有的写 title，都认；都没有时上层用域名兜底，
  // 不能写死通用名，否则添加多个订阅卡片全长一个样分不清。
  final name = (map['name'] ?? map['title'] ?? '').toString().trim();
  if (map['sources'] is List) {
    final result = _parseSourceEntries(map['sources'] as List, resolve);
    return CmsSubscriptionParse(name: name, sources: result.sources, skipped: result.skipped);
  }
  if (map['sites'] is List) {
    final result = _parseSiteEntries(map['sites'] as List, resolve);
    return CmsSubscriptionParse(name: name, sources: result.sources, skipped: result.skipped);
  }
  // 只有多仓地址列表、没有可直连的源：识别为影视订阅但无可用源，
  // 明确报错而不是误当直播订阅加进去。
  if (map['urls'] is List && (map['urls'] as List).isNotEmpty) {
    return CmsSubscriptionParse(name: name, sources: const [], skipped: (map['urls'] as List).length);
  }
  return null;
}

/// 单个采集接口地址直接成订阅（单仓一源）。
/// 没给名称时订阅名与源名都用站点域名：接口本身不返回站名，
/// 写死通用名会让多个单源订阅在列表里全长一个样。
CmsSubscriptionParse singleCmsSubscription(String url, {String name = ''}) {
  final apiUrl = url.trim();
  final host = Uri.tryParse(apiUrl)?.host ?? '';
  final effective = name.trim().isNotEmpty ? name.trim() : host;
  return CmsSubscriptionParse(
    name: effective,
    sources: [CmsSourceConfig(name: effective, apiUrl: apiUrl)],
  );
}

({List<CmsSourceConfig> sources, int skipped}) _parseSourceEntries(List<dynamic> entries, String Function(String) resolve) {
  final sources = <CmsSourceConfig>[];
  final seen = <String>{};
  var skipped = 0;
  for (final entry in entries) {
    // 纯地址字符串条目：没有名称/类型等结构佐证，必须本身
    // 命中采集接口约定，任意网址数组不算采集源清单。
    if (entry is String) {
      final apiUrl = resolve(entry);
      if (!_isHttpUrl(apiUrl) || !isCmsApiUrl(apiUrl)) {
        skipped++;
        continue;
      }
      if (seen.add(_dedupeKey(apiUrl))) {
        sources.add(CmsSourceConfig(name: Uri.tryParse(apiUrl)?.host ?? apiUrl, apiUrl: apiUrl));
      }
      continue;
    }
    if (entry is! Map) continue;
    final map = entry.cast<String, dynamic>();
    final rawValue = map['url'] ?? map['baseUrl'] ?? map['api'];
    // 地址必须是字符串且指向具体接口路径：数字/对象强转、
    // 只有域名的网址都不是可用采集源。
    if (rawValue is! String || rawValue.trim().isEmpty) {
      skipped++;
      continue;
    }
    final apiUrl = resolve(rawValue);
    if (!_isUsableApiUrl(apiUrl)) {
      skipped++;
      continue;
    }
    if (!seen.add(_dedupeKey(apiUrl))) continue;
    final detail = (map['detail'] ?? map['detailUrl'] ?? '').toString();
    sources.add(
      CmsSourceConfig(
        name: _entryName(map, apiUrl),
        apiUrl: apiUrl,
        detailUrl: detail.trim().isEmpty ? '' : resolve(detail),
        isAdult: _truthy(map['isAdult'] ?? map['adult'] ?? map['mature']),
      ),
    );
    if (sources.length >= 100) break;
  }
  return (sources: _dedupeSourceNames(sources), skipped: skipped);
}

({List<CmsSourceConfig> sources, int skipped}) _parseSiteEntries(List<dynamic> entries, String Function(String) resolve) {
  final sources = <CmsSourceConfig>[];
  final seen = <String>{};
  var skipped = 0;
  for (final entry in entries) {
    if (entry is! Map) {
      skipped++;
      continue;
    }
    final map = entry.cast<String, dynamic>();
    final type = _intOf(map['type']);
    final rawValue = map['api'] ?? map['url'];
    final apiUrl = rawValue is String ? resolve(rawValue) : '';
    // type 3 是爬虫类源（需动态加载外部代码），不支持，跳过计数；
    // 其余未知类型仅当地址命中采集接口约定时采信。
    final format = switch (type) {
      0 => CmsApiFormat.xml,
      1 => CmsApiFormat.json,
      _ => isCmsApiUrl(apiUrl) ? CmsApiFormat.json : null,
    };
    if (format == null || !_isUsableApiUrl(apiUrl)) {
      skipped++;
      continue;
    }
    if (!seen.add(_dedupeKey(apiUrl))) continue;
    sources.add(
      CmsSourceConfig(
        name: _entryName(map, apiUrl),
        apiUrl: apiUrl,
        isAdult: _truthy(map['isAdult'] ?? map['adult'] ?? map['mature']),
        format: format,
      ),
    );
    if (sources.length >= 100) break;
  }
  return (sources: _dedupeSourceNames(sources), skipped: skipped);
}

String _entryName(Map<String, dynamic> map, String apiUrl) {
  // 站点清单条目有的只有 key 没有 name；都没有才用域名。
  final name = (map['name'] ?? map['title'] ?? map['key'] ?? '').toString().trim();
  return name.isNotEmpty ? name : (Uri.tryParse(apiUrl)?.host ?? apiUrl);
}

/// 同一清单里源名重复时加区分：优先补域名（能看出是哪个站），
/// 域名也相同再加序号。源 tab/源设置靠名字区分，重名没法选。
List<CmsSourceConfig> _dedupeSourceNames(List<CmsSourceConfig> sources) {
  final counts = <String, int>{};
  for (final source in sources) {
    counts[source.name] = (counts[source.name] ?? 0) + 1;
  }
  if (counts.values.every((count) => count == 1)) return sources;
  final used = <String>{};
  return [
    for (final source in sources)
      () {
        if (counts[source.name] == 1) {
          used.add(source.name);
          return source;
        }
        final host = Uri.tryParse(source.apiUrl)?.host ?? '';
        var candidate = host.isNotEmpty && host != source.name ? '${source.name} · $host' : source.name;
        var suffix = 2;
        final base = candidate;
        while (!used.add(candidate)) {
          candidate = '$base ${suffix++}';
        }
        return candidate == source.name ? source : source.withName(candidate);
      }(),
  ];
}

bool _isHttpUrl(String url) {
  final uri = Uri.tryParse(url.trim());
  return uri != null && (uri.scheme == 'http' || uri.scheme == 'https') && uri.host.isNotEmpty;
}

/// 可用采集接口地址：http(s) 且带具体路径（只有域名/根路径
/// 不是接口）。命中采集接口约定的自然满足。
bool _isUsableApiUrl(String url) {
  final uri = Uri.tryParse(url.trim());
  return _isHttpUrl(url) && uri!.pathSegments.any((e) => e.isNotEmpty);
}

String _dedupeKey(String apiUrl) => apiUrl.trim().replaceAll(RegExp(r'/+$'), '').toLowerCase();

bool _truthy(dynamic value) => value == true || value == 1 || value?.toString().toLowerCase() == 'true';

int? _intOf(dynamic value) {
  if (value is num) return value.toInt();
  return int.tryParse(value?.toString() ?? '');
}

/// 宽容 JSON 解码：容忍注释与尾随逗号（站点清单配置常见写法）。
/// 解不出来返回 null，不抛错。
dynamic decodeTolerantJson(String text) {
  try {
    return jsonDecode(text);
  } catch (_) {
    // 继续走宽容清洗
  }
  try {
    return jsonDecode(_stripJsonNoise(text));
  } catch (_) {
    return null;
  }
}

/// 去掉字符串外的 // 与 /* */ 注释、尾随逗号。逐字符扫描，
/// 字符串内的同形内容原样保留。
String _stripJsonNoise(String text) {
  final out = StringBuffer();
  var inString = false;
  var escaped = false;
  for (var i = 0; i < text.length; i++) {
    final ch = text[i];
    if (inString) {
      out.write(ch);
      if (escaped) {
        escaped = false;
      } else if (ch == '\\') {
        escaped = true;
      } else if (ch == '"') {
        inString = false;
      }
      continue;
    }
    if (ch == '"') {
      inString = true;
      out.write(ch);
      continue;
    }
    if (ch == '/' && i + 1 < text.length && text[i + 1] == '/') {
      while (i < text.length && text[i] != '\n') {
        i++;
      }
      if (i < text.length) out.write('\n');
      continue;
    }
    if (ch == '/' && i + 1 < text.length && text[i + 1] == '*') {
      i += 2;
      while (i + 1 < text.length && !(text[i] == '*' && text[i + 1] == '/')) {
        i++;
      }
      i++;
      continue;
    }
    if (ch == ',') {
      // 尾随逗号：向后看下一个非空白字符是 ] 或 } 就丢掉这个逗号。
      var j = i + 1;
      while (j < text.length && ' \t\r\n'.contains(text[j])) {
        j++;
      }
      if (j < text.length && (text[j] == ']' || text[j] == '}')) continue;
    }
    out.write(ch);
  }
  return out.toString();
}

// ---- 接口响应 ----

/// 分类。parentId 为父分类 id（顶层为 '0' 或空）：
/// 父分类在采集接口里只挂直接归属的少量条目（子分类内容不聚合），
/// 展示时应剔除有子分类的父分类，只留叶子分类。
class CmsCategory {
  final String id;
  final String name;
  final String parentId;
  const CmsCategory({required this.id, required this.name, this.parentId = ''});
}

/// 剔除有子分类的父分类，只留叶子分类；全是顶层时原样返回。
List<CmsCategory> leafCategories(List<CmsCategory> categories) {
  final parentIds = {
    for (final c in categories)
      if (c.parentId.isNotEmpty && c.parentId != '0') c.parentId,
  };
  if (parentIds.isEmpty) return categories;
  final leaves = [
    for (final c in categories)
      if (!parentIds.contains(c.id)) c,
  ];
  return leaves.isEmpty ? categories : leaves;
}

/// 一集播放地址。kind：media 直链可播 / page 播放页待解析 / external 外部打开。
class CmsEpisode {
  final String label;
  final String url;
  final String kind;
  final String format;
  const CmsEpisode({required this.label, required this.url, required this.kind, this.format = ''});

  /// 集的稳定标识：地址哈希，详情重拉、线路顺序变化都不影响历史对齐。
  String get stableId => 'ep_${crypto_pkg.sha1.convert(utf8.encode(url)).toString().substring(0, 16)}';
}

/// 一条播放线路。
class CmsPlaylist {
  final String label;
  final List<CmsEpisode> episodes;
  const CmsPlaylist({required this.label, required this.episodes});

  bool get hasDirectStream => episodes.any((e) => e.kind == 'media' && e.format == 'hls');
  bool get hasMedia => episodes.any((e) => e.kind == 'media');
}

/// 一部作品（列表条目与详情共用，详情多带 playlists）。
class CmsVideo {
  /// 全程字符串：采集站 id 有 18 位大整数，经数值类型会丢精度。
  final String id;
  final String title;
  final String cover;
  final String typeName;

  /// 分类 id（条目自带），分类表为空时靠它兜底拼分类。
  final String typeId;
  final String remarks;
  final String year;
  final String area;
  final String language;
  final String director;
  final String actor;
  final String description;
  final double score;
  final List<CmsPlaylist> playlists;

  const CmsVideo({
    required this.id,
    required this.title,
    this.cover = '',
    this.typeName = '',
    this.typeId = '',
    this.remarks = '',
    this.year = '',
    this.area = '',
    this.language = '',
    this.director = '',
    this.actor = '',
    this.description = '',
    this.score = 0,
    this.playlists = const [],
  });
}

/// 一页接口响应。
class CmsPage {
  final List<CmsVideo> videos;
  final List<CmsCategory> categories;
  final int page;
  final int pageCount;
  const CmsPage({this.videos = const [], this.categories = const [], this.page = 1, this.pageCount = 1});

  bool get hasNext => page < pageCount;
}

/// 解析接口响应文本（JSON/XML 按内容自检）。结构不对返回 null。
CmsPage? parseCmsResponse(String text) {
  final head = text.trimLeft().replaceFirst('\uFEFF', '').trimLeft();
  if (head.startsWith('{')) return _parseJsonResponse(head);
  if (head.startsWith('<')) return _parseXmlResponse(head);
  return null;
}

CmsPage? _parseJsonResponse(String text) {
  final decoded = decodeTolerantJson(text);
  if (decoded is! Map) return null;
  final map = decoded.cast<String, dynamic>();
  final categories = <CmsCategory>[];
  final seenCategories = <String>{};
  for (final entry in ((map['class'] as List?) ?? const []).whereType<Map>()) {
    final item = entry.cast<String, dynamic>();
    final id = _idString(item['type_id']);
    final name = (item['type_name'] ?? '').toString().trim();
    if (id.isNotEmpty && name.isNotEmpty && seenCategories.add(id)) {
      categories.add(CmsCategory(id: id, name: name, parentId: _idString(item['type_pid'])));
    }
  }
  final videos = <CmsVideo>[];
  for (final entry in ((map['list'] as List?) ?? const []).whereType<Map>()) {
    final video = _videoFromJson(entry.cast<String, dynamic>());
    if (video != null) videos.add(video);
  }
  return CmsPage(videos: videos, categories: categories, page: _intOf(map['page']) ?? 1, pageCount: _intOf(map['pagecount']) ?? 1);
}

CmsVideo? _videoFromJson(Map<String, dynamic> map) {
  final id = _idString(map['vod_id']);
  final title = (map['vod_name'] ?? '').toString().trim();
  if (id.isEmpty || title.isEmpty) return null;
  return CmsVideo(
    id: id,
    title: title,
    cover: (map['vod_pic'] ?? '').toString().trim(),
    typeName: (map['type_name'] ?? '').toString().trim(),
    typeId: _idString(map['type_id']),
    remarks: (map['vod_remarks'] ?? '').toString().trim(),
    year: (map['vod_year'] ?? '').toString().trim(),
    area: (map['vod_area'] ?? '').toString().trim(),
    language: (map['vod_lang'] ?? '').toString().trim(),
    director: (map['vod_director'] ?? '').toString().trim(),
    actor: (map['vod_actor'] ?? '').toString().trim(),
    description: stripHtmlText((map['vod_content'] ?? map['vod_blurb'] ?? '').toString()),
    score: double.tryParse((map['vod_score'] ?? '').toString()) ?? 0,
    playlists: parsePlaylists((map['vod_play_from'] ?? '').toString(), (map['vod_play_url'] ?? '').toString()),
  );
}

CmsPage? _parseXmlResponse(String text) {
  final xml_pkg.XmlDocument document;
  try {
    document = xml_pkg.XmlDocument.parse(text);
  } catch (_) {
    return null;
  }
  final categories = <CmsCategory>[];
  final seenCategories = <String>{};
  for (final ty in document.findAllElements('ty')) {
    final id = ty.getAttribute('id')?.trim() ?? '';
    final name = ty.innerText.trim();
    if (id.isNotEmpty && name.isNotEmpty && seenCategories.add(id)) {
      categories.add(CmsCategory(id: id, name: name, parentId: ty.getAttribute('pid')?.trim() ?? ''));
    }
  }
  final listElement = document.findAllElements('list').firstOrNull;
  final videos = <CmsVideo>[];
  for (final element in document.findAllElements('video')) {
    String field(String tag) => element.getElement(tag)?.innerText.trim() ?? '';
    final id = field('id');
    final title = field('name');
    if (id.isEmpty || title.isEmpty) continue;
    // XML 形态的线路在 dl/dd 里，flag 是线路名，内容与 JSON 同格式。
    final from = <String>[];
    final urls = <String>[];
    for (final dd in element.findAllElements('dd')) {
      from.add(dd.getAttribute('flag')?.trim() ?? '');
      urls.add(dd.innerText.trim());
    }
    videos.add(
      CmsVideo(
        id: id,
        title: title,
        cover: field('pic'),
        typeName: field('type'),
        remarks: field('note').isNotEmpty ? field('note') : field('state'),
        year: field('year'),
        area: field('area'),
        language: field('lang'),
        director: field('director'),
        actor: field('actor'),
        description: stripHtmlText(field('des')),
        playlists: parsePlaylists(from.join(r'$$$'), urls.join(r'$$$')),
      ),
    );
  }
  return CmsPage(
    videos: videos,
    categories: categories,
    page: int.tryParse(listElement?.getAttribute('page') ?? '') ?? 1,
    pageCount: int.tryParse(listElement?.getAttribute('pagecount') ?? '') ?? 1,
  );
}

/// 解析播放线路：from 与 url 都按 $$$ 分线路，线路内按 # 分集，
/// 每集是「集名$地址」。直链线路（m3u8）排前面，中转页线路靠后，
/// 组内保持原顺序。
List<CmsPlaylist> parsePlaylists(String playFrom, String playUrl) {
  if (playUrl.trim().isEmpty) return const [];
  final names = playFrom.split(r'$$$');
  final lines = playUrl.split(r'$$$');
  final playlists = <CmsPlaylist>[];
  for (var i = 0; i < lines.length; i++) {
    final episodes = <CmsEpisode>[];
    final seen = <String>{};
    for (final part in lines[i].split('#')) {
      final segment = part.trim();
      if (segment.isEmpty) continue;
      final sep = segment.indexOf(r'$');
      final label = sep > 0 ? segment.substring(0, sep).trim() : '';
      final url = (sep >= 0 ? segment.substring(sep + 1) : segment).trim();
      if (url.isEmpty || !seen.add(url)) continue;
      episodes.add(CmsEpisode(label: label, url: url, kind: streamKindOf(url), format: streamFormatOf(url)));
    }
    if (episodes.isEmpty) continue;
    final name = i < names.length ? names[i].trim() : '';
    playlists.add(CmsPlaylist(label: name, episodes: episodes));
  }
  // 稳定排序：m3u8 直链 > 其他直链 > 播放页。
  final indexed = playlists.asMap().entries.toList()
    ..sort((a, b) {
      final rankA = a.value.hasDirectStream ? 0 : (a.value.hasMedia ? 1 : 2);
      final rankB = b.value.hasDirectStream ? 0 : (b.value.hasMedia ? 1 : 2);
      return rankA != rankB ? rankA.compareTo(rankB) : a.key.compareTo(b.key);
    });
  return [for (final entry in indexed) entry.value];
}

/// 地址形态：媒体直链 / 播放页 / 外部协议。
String streamKindOf(String url) {
  final lower = url.toLowerCase();
  if (lower.startsWith('magnet:') || lower.startsWith('ed2k:') || lower.startsWith('thunder:')) return 'external';
  if (streamFormatOf(url).isNotEmpty) return 'media';
  return 'page';
}

String streamFormatOf(String url) {
  final path = (Uri.tryParse(url)?.path ?? url).toLowerCase();
  if (path.contains('.m3u8')) return 'hls';
  if (path.endsWith('.mp4') || path.endsWith('.m4v')) return 'mp4';
  if (path.endsWith('.mkv')) return 'mkv';
  if (path.endsWith('.flv')) return 'flv';
  if (path.endsWith('.ts')) return 'ts';
  if (path.endsWith('.mov')) return 'mov';
  if (path.endsWith('.webm')) return 'webm';
  return '';
}

/// id 全程字符串：整数原样转字符串（Dart int 64 位装得下 18 位 id），
/// 浮点形态（带小数点/指数）取整后转字符串，不经 double 格式化丢精度。
String _idString(dynamic value) {
  if (value == null) return '';
  if (value is int) return value.toString();
  if (value is num) return value.toInt().toString();
  return value.toString().trim();
}

/// 简介去 HTML 标签与实体，压空白。
String stripHtmlText(String raw) {
  if (raw.isEmpty) return '';
  var text = raw
      .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
      .replaceAll(RegExp(r'</p\s*>', caseSensitive: false), '\n')
      .replaceAll(RegExp(r'<[^>]*>'), '');
  text = text
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'");
  return text.replaceAll(RegExp(r'[ \t]+'), ' ').replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();
}
