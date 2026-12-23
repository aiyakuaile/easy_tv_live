/// 影视采集接口客户端：把采集协议封装成与插件源一致的能力接口
/// （首页/分类/搜索/详情/播放解析），会话层对两种源一视同仁。
///
/// 选型说明：采集源走原生封装而不是生成适配插件——采集 id 有
/// 18 位大整数，经 JS Number 会丢精度；XML 形态在 JS 沙箱里
/// 没有现成解析器；原生层还能复用现有错误分类与日志。
/// 插件协议本身一行不改，两种源在会话层汇合。
library;

import 'dart:convert';

import 'package:dio/dio.dart';

import '../../generated/l10n.dart';
import '../../plugin/plugin_host.dart' show PluginCallException;
import '../../plugin/plugin_models.dart';
import '../../util/http_error.dart';
import '../../util/log_util.dart';
import 'cms_collection.dart';

class CmsCollectionClient {
  final CmsSourceConfig config;
  final Dio _dio = Dio();

  /// 最近一次详情的集地址缓存：播放解析按集 id 查这里，
  /// 查不到（重启后从历史直接播等）再重拉详情。
  final Map<String, CmsEpisode> _episodeCache = {};

  CmsCollectionClient(this.config);

  static const _userAgent = 'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 Chrome/124.0 Safari/537.36';

  Map<String, String> get _siteHeaders => {
    'User-Agent': _userAgent,
    'Accept': 'application/json, text/plain, */*',
    'Accept-Language': 'zh-CN,zh;q=0.9',
    if (config.siteRoot.isNotEmpty) 'Referer': '${config.siteRoot}/',
  };

  /// 首页：最新更新一栏。
  Future<List<VodSection>> homeSections() async {
    final page = await _fetch({'ac': 'videolist', 'pg': '1'});
    final items = page.videos.map(_itemOf).toList();
    if (items.isEmpty) return const [];
    return [VodSection(id: 'latest', title: S.current.vodLatestUpdates, items: items)];
  }

  /// 分类：ac=list 的分类表；个别接口分类表为空时，
  /// 从最新列表的条目类型里兜底拼（有 id 才拼，不猜）。
  Future<List<VodCategory>> categories() async {
    final page = await _fetch({'ac': 'list'});
    if (page.categories.isNotEmpty) {
      // 父分类只挂直接归属的少量条目、子分类内容不聚合，
      // 展示出来近乎空页（如暴风「电影片」仅 14 条），只留叶子分类。
      return [for (final c in leafCategories(page.categories)) VodCategory(id: c.id, label: c.name)];
    }
    final fallback = await _fetch({'ac': 'videolist', 'pg': '1'});
    final seen = <String>{};
    return [
      for (final video in fallback.videos)
        if (video.typeId.isNotEmpty && video.typeName.isNotEmpty && seen.add(video.typeId))
          VodCategory(id: video.typeId, label: video.typeName),
    ];
  }

  Future<VodPage<VodItem>> catalogList(String categoryId, {String? cursor}) async {
    final pageNumber = int.tryParse(cursor ?? '') ?? 1;
    final page = await _fetch({'ac': 'videolist', 't': categoryId, 'pg': '$pageNumber'});
    return VodPage(page.videos.map(_itemOf).toList(), page.hasNext ? '${pageNumber + 1}' : null);
  }

  Future<VodPage<VodItem>> search(String query, {String? cursor}) async {
    final pageNumber = int.tryParse(cursor ?? '') ?? 1;
    final page = await _fetch({'ac': 'videolist', 'wd': query, 'pg': '$pageNumber'});
    return VodPage(page.videos.map(_itemOf).toList(), page.hasNext ? '${pageNumber + 1}' : null);
  }

  Future<VodDetail> detail(String id) async {
    final page = await _fetch({'ac': 'videolist', 'ids': id});
    final video = page.videos.where((e) => e.id == id).firstOrNull ?? page.videos.firstOrNull;
    if (video == null) {
      throw PluginCallException('NOT_FOUND', S.current.vodErrorParseFailed);
    }
    var playlists = video.playlists;
    // 接口没给播放地址时爬详情页兜底提取直链。
    if (playlists.every((e) => !e.hasMedia)) {
      final scraped = await _scrapeDetailPlaylists(id);
      if (scraped.isNotEmpty) playlists = scraped;
    }
    _cacheEpisodes(playlists);
    final item = _itemOf(video);
    final episodeCount = playlists.fold(0, (max, e) => e.episodes.length > max ? e.episodes.length : max);
    return VodDetail(
      id: video.id,
      title: video.title,
      cover: item.cover,
      coverHeaders: item.coverHeaders,
      type: item.type,
      description: video.description,
      tags: item.tags,
      score: video.score,
      year: item.year,
      region: video.area,
      episodeCount: episodeCount,
      people: [
        for (final name in _splitNames(video.director)) VodPerson(name: name, role: S.current.director),
        for (final name in _splitNames(video.actor)) VodPerson(name: name, role: S.current.actor),
      ],
      playlists: [
        for (var i = 0; i < playlists.length; i++)
          VodPlaylist(
            id: 'line_$i',
            label: playlists[i].label.isNotEmpty ? playlists[i].label : '${S.current.playlist} ${i + 1}',
            episodes: [
              for (var j = 0; j < playlists[i].episodes.length; j++)
                VodEpisode(
                  id: playlists[i].episodes[j].stableId,
                  label: playlists[i].episodes[j].label.isNotEmpty ? playlists[i].episodes[j].label : '${j + 1}',
                  index: j + 1,
                ),
            ],
          ),
      ],
    );
  }

  Future<VodPlayback> resolvePlayback({required String mediaId, required String episodeId}) async {
    var episode = _episodeCache[episodeId];
    if (episode == null) {
      // 缓存未命中（从历史/收藏直接播）：重拉详情再查。
      await detail(mediaId);
      episode = _episodeCache[episodeId];
    }
    if (episode == null) {
      throw PluginCallException('NOT_FOUND', S.current.vodErrorNoPlayable);
    }
    return VodPlayback(
      streams: [VodStream(url: episode.url, format: episode.format, kind: episode.kind, label: episode.label, headers: _siteHeaders)],
    );
  }

  void _cacheEpisodes(List<CmsPlaylist> playlists) {
    for (final playlist in playlists) {
      for (final episode in playlist.episodes) {
        _episodeCache[episode.stableId] = episode;
      }
    }
    if (_episodeCache.length > 5000) _episodeCache.clear();
  }

  VodItem _itemOf(CmsVideo video) {
    final cover = _absoluteUrl(video.cover);
    return VodItem(
      id: video.id,
      title: video.title,
      cover: cover,
      coverHeaders: cover.isEmpty ? const {} : _siteHeaders,
      badge: video.remarks,
      subtitle: [
        if (video.year.isNotEmpty) video.year,
        if (video.typeName.isNotEmpty) video.typeName,
        if (video.area.isNotEmpty) video.area,
      ].join(' · '),
      description: video.description,
      tags: [if (video.typeName.isNotEmpty) video.typeName, if (video.language.isNotEmpty) video.language],
      score: video.score,
      year: int.tryParse(video.year) ?? 0,
      region: video.area,
    );
  }

  String _absoluteUrl(String raw) {
    final value = raw.trim();
    if (value.isEmpty) return '';
    if (value.startsWith('http://') || value.startsWith('https://')) return value;
    final root = config.siteRoot;
    if (root.isEmpty) return value;
    try {
      return Uri.parse('$root/').resolve(value).toString();
    } catch (_) {
      return value;
    }
  }

  List<String> _splitNames(String raw) => raw.split(RegExp(r'[,，/、]')).map((e) => e.trim()).where((e) => e.isNotEmpty).take(12).toList();

  /// 详情页兜底：抓站点详情页 HTML，提取媒体直链拼成一条线路。
  /// 失败静默返回空，详情照常展示（无线路时界面走无可播放提示）。
  Future<List<CmsPlaylist>> _scrapeDetailPlaylists(String id) async {
    final root = config.siteRoot;
    if (root.isEmpty) return const [];
    try {
      final text = await _fetchText('$root/index.php/vod/detail/id/$id.html');
      final urls = <String>{};
      for (final match in RegExp(
        r'https?://[^\s"'
        "'"
        r'<>\\]+?\.(?:m3u8|mp4)(?:\?[^\s"'
        "'"
        r'<>\\]*)?',
      ).allMatches(text)) {
        urls.add(match.group(0)!);
        if (urls.length >= 200) break;
      }
      if (urls.isEmpty) return const [];
      final episodes = [for (final url in urls) CmsEpisode(label: '', url: url, kind: streamKindOf(url), format: streamFormatOf(url))];
      return [CmsPlaylist(label: '', episodes: episodes)];
    } catch (e) {
      LogUtil.v('采集源详情页兜底抓取失败 ${config.name}: $e');
      return const [];
    }
  }

  Future<CmsPage> _fetch(Map<String, String> params) async {
    final uri = Uri.parse(config.apiUrl);
    final merged = {...uri.queryParameters, ...params};
    final text = await _fetchText(uri.replace(queryParameters: merged).toString());
    final page = parseCmsResponse(text);
    if (page == null) {
      // Cloudflare 等防护的挑战页常以 200 返回 HTML，不是接口结构变化，
      // 按上游不可用定性，日志带响应开头方便定位是哪类拦截。
      final head = text.trimLeft();
      final isChallenge = head.startsWith('<!DOCTYPE') || head.startsWith('<html') || head.contains('Just a moment');
      LogUtil.v(
        '采集接口响应无法解析 ${config.name} ${config.apiUrl} ${isChallenge ? '疑似防护挑战页' : ''} ${head.substring(0, head.length.clamp(0, 80))}',
      );
      throw PluginCallException(
        isChallenge ? 'UPSTREAM_ERROR' : 'UPSTREAM_CHANGED',
        isChallenge ? S.current.vodNetworkError : S.current.vodErrorParseFailed,
      );
    }
    return page;
  }

  Future<String> _fetchText(String url, {bool isRetry = false, bool triedAlternateScheme = false}) async {
    try {
      final response = await _dio.get<List<int>>(
        url,
        options: Options(
          responseType: ResponseType.bytes,
          connectTimeout: const Duration(seconds: 10),
          sendTimeout: const Duration(seconds: 15),
          receiveTimeout: const Duration(seconds: 20),
          headers: _siteHeaders,
          validateStatus: (_) => true,
        ),
      );
      final status = response.statusCode ?? 0;
      if (status < 200 || status >= 300) {
        throw PluginCallException(
          status == 404 || status == 410 ? 'NOT_FOUND' : 'UPSTREAM_ERROR',
          status == 404 || status == 410 ? S.current.vodErrorParseFailed : S.current.vodNetworkError,
        );
      }
      final bytes = response.data ?? const <int>[];
      if (bytes.length > 8 * 1024 * 1024) {
        throw PluginCallException('UPSTREAM_ERROR', S.current.responseTooLarge);
      }
      return utf8.decode(bytes, allowMalformed: true);
    } on PluginCallException {
      rethrow;
    } on DioException catch (e) {
      // 清单里不少源写的是 http 明文地址，国内直连常被中间设备重置，
      // 同站 https 往往可达（非凡/量子实测如此）；反之 https 证书或
      // 防护拦截时 http 也可能通。连接类失败换协议再试一次。
      final uri = Uri.tryParse(url);
      if (!triedAlternateScheme &&
          uri != null &&
          (uri.scheme == 'http' || uri.scheme == 'https') &&
          (e.type == DioExceptionType.connectionError ||
              e.type == DioExceptionType.badCertificate ||
              e.type == DioExceptionType.connectionTimeout)) {
        final alternate = uri.replace(scheme: uri.scheme == 'http' ? 'https' : 'http').toString();
        LogUtil.v('采集接口换协议重试 ${config.name}: ${uri.scheme} -> ${uri.scheme == 'http' ? 'https' : 'http'} (${e.type} ${e.error})');
        return _fetchText(alternate, isRetry: isRetry, triedAlternateScheme: true);
      }
      // 采集站多走 CDN 分块传输，偶发连接中断/超时，网络类失败重试一次；
      // 服务端明确答复（有状态码）不重试。
      if (!isRetry && e.response?.statusCode == null) {
        LogUtil.v('采集接口请求失败重试 ${config.name}: ${e.type} ${e.error}');
        return _fetchText(url, isRetry: true, triedAlternateScheme: triedAlternateScheme);
      }
      final classified = dioErrorClassification(e);
      LogUtil.v('采集接口请求失败 ${config.name}: ${e.type} ${e.response?.statusCode} ${e.error}');
      throw PluginCallException(classified.code, classified.message);
    }
  }
}
