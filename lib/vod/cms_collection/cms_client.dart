/// 影视采集接口客户端：把采集协议封装成与插件源一致的能力接口
/// （首页/分类/搜索/详情/播放解析），会话层对两种源一视同仁。
///
/// 选型说明：采集源走原生封装而不是生成适配插件——采集 id 有
/// 18 位大整数，经 JS Number 会丢精度；XML 形态在 JS 沙箱里
/// 没有现成解析器；原生层还能复用现有错误分类与日志。
/// 插件协议本身一行不改，两种源在会话层汇合。
library;

import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';

import '../../generated/l10n.dart';
import '../../plugin/plugin_host.dart' show PluginCallException;
import '../../plugin/plugin_models.dart';
import '../../util/github_proxy.dart';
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

  /// 本次运行内已确认直连不通、改走代理的采集接口 host。
  /// 首页多栏目并行发多个同 host 请求时，避免每个都先等一遍
  /// 直连连接超时再逐个切代理；记住后后续请求直接走代理。
  /// 代理也失败时清除记忆，下次请求重新直连试。
  /// 跨 client 实例共享（同一 host 可能被多个订阅引用）。
  static final Set<String> _proxyHosts = {};

  /// 同 host 首批并发请求的直连探活门控：第一个请求负责探活，
  /// 其余等它的判定结果（true=直连可达，false=已切代理），
  /// 不再各自等一遍直连超时。
  static final Map<String, Completer<bool>> _directProbes = {};

  static const _userAgent = 'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 Chrome/124.0 Safari/537.36';

  Map<String, String> get _siteHeaders => {
    'User-Agent': _userAgent,
    'Accept': 'application/json, text/plain, */*',
    'Accept-Language': 'zh-CN,zh;q=0.9',
    if (config.siteRoot.isNotEmpty) 'Referer': '${config.siteRoot}/',
  };

  /// 分类表缓存：分类基本不变，首页拼栏目与分类页共用一份，
  /// 不重复拉 ac=list。失败不缓存，下次重试。
  Future<List<VodCategory>>? _categoriesFuture;

  /// 首页请求去重：切源/重建并发触发时共用同一次拉取。
  Future<List<VodSection>>? _homeFuture;

  /// 首页多栏目：最新更新 + 代表性分类各一栏横滑行，
  /// 栏目名即分类名。
  /// 全部并行拉取，单栏失败只丢该栏；全失败才抛错走错误页。
  Future<List<VodSection>> homeSections() {
    return _homeFuture ??= _loadHomeSections().whenComplete(() => _homeFuture = null);
  }

  Future<List<VodSection>> _loadHomeSections() async {
    // 最新更新与分类表并行；分类表失败只影响分类栏目，
    // 最新更新照常出（反之亦然），不互相拖垮。
    final latestFuture = _fetch({'ac': 'videolist', 'pg': '1'});
    final categoriesFuture = categories().then<List<VodCategory>?>((e) => e, onError: (_) => null);
    Object? latestError;
    final latestItems = await latestFuture.then(
      (page) => page.videos.map(_itemOf).toList(),
      onError: (Object e) {
        latestError = e;
        return <VodItem>[];
      },
    );
    final picked = _pickHomeCategories(await categoriesFuture ?? const []);
    final categorySections = await Future.wait([
      for (final category in picked)
        _fetch({'ac': 'videolist', 't': category.id, 'pg': '1'}).then<VodSection?>(
          (page) => VodSection(id: 'cat-${category.id}', title: category.label, items: page.videos.map(_itemOf).toList()),
          onError: (_) => null,
        ),
    ]);
    final sections = <VodSection>[
      if (latestItems.isNotEmpty) VodSection(id: 'latest', title: S.current.vodLatestUpdates, items: latestItems),
      for (final section in categorySections)
        if (section != null && section.items.isNotEmpty) section,
    ];
    if (sections.isEmpty && latestError != null) throw latestError!;
    return sections;
  }

  /// 从叶子分类里挑代表性栏目：按 电影/电视剧/综艺/动漫/
  /// 纪录片 的关键词组各取第一个命中的，再按原顺序补足到
  /// 6 栏。成人向分类不进首页（源级成人开关管的是整源，
  /// 首页栏目不主动推这类内容）。
  List<VodCategory> _pickHomeCategories(List<VodCategory> categories) {
    const blocked = ['福利', '伦理', '成人', '写真', '美女', '激情', '情色', '午夜', '18禁', '三级'];
    final pool = [
      for (final c in categories)
        if (!blocked.any(c.label.contains)) c,
    ];
    const groups = [
      ['电影', '动作片', '喜剧片', '爱情片', '科幻片', '剧情片'],
      ['电视剧', '连续剧', '国产剧', '港台剧', '日韩剧', '欧美剧', '海外剧'],
      ['综艺'],
      ['动漫', '动画'],
      ['纪录片', '记录片'],
      ['短剧'],
    ];
    final picked = <VodCategory>[];
    final used = <String>{};
    for (final keywords in groups) {
      for (final category in pool) {
        if (used.contains(category.id)) continue;
        if (keywords.any(category.label.contains)) {
          picked.add(category);
          used.add(category.id);
          break;
        }
      }
    }
    for (final category in pool) {
      if (picked.length >= 6) break;
      if (used.add(category.id)) picked.add(category);
    }
    return picked.take(6).toList();
  }

  /// 分类：ac=list 的分类表；个别接口分类表为空时，
  /// 从最新列表的条目类型里兜底拼（有 id 才拼，不猜）。
  Future<List<VodCategory>> categories() {
    return _categoriesFuture ??= _loadCategories().catchError((Object e) {
      _categoriesFuture = null;
      throw e;
    });
  }

  Future<List<VodCategory>> _loadCategories() async {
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

  /// 搜索。pageSize 传给 MacCMS 官方 pagesize 参数（最大 100）；
  /// 个别魔改源带 pagesize 回空/异常，retryWithoutPageSize 时
  /// 去参重试一次，避免把源误判为无结果。
  Future<VodPage<VodItem>> search(String query, {String? cursor, int? pageSize, bool retryWithoutPageSize = false}) async {
    final pageNumber = int.tryParse(cursor ?? '') ?? 1;
    var page = await _fetch({
      'ac': 'videolist',
      'wd': query,
      'pg': '$pageNumber',
      if (pageSize != null && pageSize > 0) 'pagesize': '${pageSize.clamp(1, 100)}',
    });
    if (page.videos.isEmpty && pageSize != null && retryWithoutPageSize) {
      page = await _fetch({'ac': 'videolist', 'wd': query, 'pg': '$pageNumber'});
    }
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

  /// 请求入口：采集接口先按 host 路由记忆决定直连还是代理。
  /// - 已记住该 host 直连不通：直接走代理，不再等直连超时；
  /// - 同 host 已有请求在探活：等它的判定，不各自等超时；
  /// - 否则本请求探活：直连连接失败切代理时记住 host 并放行
  ///   等待者走代理，收到响应（直连可达）时放行等待者直连。
  /// 无代理候选（关/非中文/域名未注入）时不做任何门控，原样直连。
  Future<String> _fetchText(String url) async {
    if (!isCmsApiUrl(url)) return _fetchTextAttempt(url);
    final host = Uri.tryParse(url)?.host ?? '';
    final candidate = host.isEmpty ? null : GithubProxy.proxyCandidateFor(url);
    if (candidate == null) return _fetchTextAttempt(url);
    if (_proxyHosts.contains(host)) {
      return _fetchViaRememberedProxy(url, candidate, host);
    }
    final pending = _directProbes[host];
    if (pending != null) {
      final directOk = await pending.future;
      if (!directOk && _proxyHosts.contains(host)) {
        final remembered = GithubProxy.proxyCandidateFor(url);
        if (remembered != null) return _fetchViaRememberedProxy(url, remembered, host);
      }
      return _fetchTextAttempt(url);
    }
    final probe = Completer<bool>();
    _directProbes[host] = probe;
    void settle(bool directOk) {
      if (!probe.isCompleted) probe.complete(directOk);
    }

    try {
      return await _fetchTextAttempt(url, onProxySwitch: () => settle(false), onDirectReachable: () => settle(true));
    } finally {
      // 非连接类失败（接收超时、状态码等）不证明直连不通，
      // 等待者按直连放行，各自走原有重试逻辑。
      settle(true);
      if (identical(_directProbes[host], probe)) _directProbes.remove(host);
    }
  }

  /// 已记住走代理的 host：直接经代理请求；代理也失败则清除
  /// 记忆，下次请求重新直连试（本次抛代理的分类错误）。
  Future<String> _fetchViaRememberedProxy(String url, ProxyCandidate candidate, String host) async {
    try {
      final text = await _fetchTextAttempt(candidate.url, triedProxy: true, extraHeaders: candidate.headers);
      // 并发请求里先失败的可能已清掉记忆，本次成功说明代理可用，回填。
      _proxyHosts.add(host);
      return text;
    } catch (_) {
      if (_proxyHosts.remove(host)) {
        LogUtil.v('采集接口代理失败清除路由记忆 ${config.name} $host，下次重新直连');
      }
      rethrow;
    }
  }

  Future<String> _fetchTextAttempt(
    String url, {
    bool isRetry = false,
    bool triedAlternateScheme = false,
    bool triedProxy = false,
    Map<String, String> extraHeaders = const {},
    void Function()? onProxySwitch,
    void Function()? onDirectReachable,
  }) async {
    try {
      final response = await _dio.get<List<int>>(
        url,
        options: Options(
          responseType: ResponseType.bytes,
          connectTimeout: const Duration(seconds: 10),
          sendTimeout: const Duration(seconds: 15),
          receiveTimeout: const Duration(seconds: 20),
          headers: {..._siteHeaders, ...extraHeaders},
          validateStatus: (_) => true,
        ),
      );
      // 直连收到响应即证明 host 可达，放行同 host 等待者直连，
      // 不必等本请求把响应体处理完。
      if (!triedProxy) onDirectReachable?.call();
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
      // 非连接类失败（接收超时、证书等）说明连接已建立，
      // 放行同 host 等待者直连，不让它们陪等重试。
      if (!triedProxy && e.type != DioExceptionType.connectionError && e.type != DioExceptionType.connectionTimeout) {
        onDirectReachable?.call();
      }
      // 采集接口直连连接超时/连接失败：数据代理自动+中文时经自建
      // 代理重试一次（Worker 只放行采集接口路径）；代理也失败抛
      // 原始直连错误，不让代理错误掩盖源站问题。直连成功不走代理。
      if (!triedProxy && isCmsApiUrl(url) && (e.type == DioExceptionType.connectionError || e.type == DioExceptionType.connectionTimeout)) {
        final candidate = GithubProxy.proxyCandidateFor(url);
        if (candidate != null) {
          // 记住该 host 本次运行改走代理，后续请求不再先等直连
          // 超时；切换日志只在首次记住时打一次，并发等待者随之
          // 直接走代理，不逐个打印。
          final host = Uri.tryParse(url)?.host ?? '';
          if (host.isNotEmpty && _proxyHosts.add(host)) {
            LogUtil.v('采集接口直连失败经代理重试 ${config.name}: ${e.type} ${e.error}');
          }
          onProxySwitch?.call();
          try {
            return await _fetchTextAttempt(candidate.url, triedProxy: true, extraHeaders: candidate.headers);
          } catch (_) {
            // 代理也失败：清除记忆，下次请求重新直连试。
            _proxyHosts.remove(host);
            final classified = dioErrorClassification(e);
            LogUtil.v('采集接口代理重试也失败 ${config.name}: ${e.type} ${e.error}');
            throw PluginCallException(classified.code, classified.message);
          }
        }
      }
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
        return _fetchTextAttempt(
          alternate,
          isRetry: isRetry,
          triedAlternateScheme: true,
          triedProxy: triedProxy,
          extraHeaders: extraHeaders,
          onProxySwitch: onProxySwitch,
          onDirectReachable: onDirectReachable,
        );
      }
      // 采集站多走 CDN 分块传输，偶发连接中断/超时，网络类失败重试一次；
      // 服务端明确答复（有状态码）不重试。
      if (!isRetry && e.response?.statusCode == null) {
        LogUtil.v('采集接口请求失败重试 ${config.name}: ${e.type} ${e.error}');
        return _fetchTextAttempt(
          url,
          isRetry: true,
          triedAlternateScheme: triedAlternateScheme,
          triedProxy: triedProxy,
          extraHeaders: extraHeaders,
          onProxySwitch: onProxySwitch,
          onDirectReachable: onDirectReachable,
        );
      }
      final classified = dioErrorClassification(e);
      LogUtil.v('采集接口请求失败 ${config.name}: ${e.type} ${e.response?.statusCode} ${e.error}');
      throw PluginCallException(classified.code, classified.message);
    }
  }
}
