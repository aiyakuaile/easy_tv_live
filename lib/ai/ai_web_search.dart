import 'dart:convert';

import 'package:dio/dio.dart';

import '../util/github_proxy.dart';
import '../util/log_util.dart';

/// 一条联网检索结果（标题/链接/摘要/来源渠道）。
class AiWebResult {
  final String title;
  final String url;
  final String snippet;

  /// langsearch / tavily / github
  final String origin;

  /// 检索结果配图（Tavily include_images），无则空。
  final String imageUrl;

  /// GitHub 项目质量信号：星数、最近推送、默认分支、topics。
  /// 找订阅源本质是找项目，用它们给项目排序，而不是只看检索返回顺序。
  final int stars;
  final DateTime? pushedAt;
  final String defaultBranch;
  final List<String> topics;
  final bool archived;
  final bool fork;

  /// 命中该项目的检索词组序号（协议优先级组），越小越优先。
  final int queryRank;

  const AiWebResult({
    required this.title,
    required this.url,
    this.snippet = '',
    required this.origin,
    this.imageUrl = '',
    this.stars = 0,
    this.pushedAt,
    this.defaultBranch = '',
    this.topics = const [],
    this.archived = false,
    this.fork = false,
    this.queryRank = 0,
  });
}

/// 一次联网检索的结果：实际用了哪家搜索引擎、哪些家不可用。
/// [engine] 为 langsearch/tavily，空表示两家都没给出结果；
/// [unavailable] 是不可用原因清单（如「LangSearch 请求失败」），
/// 两家都不可用时上层据此如实告知用户，不拿空结果糊弄。
class AiWebSearchOutcome {
  final List<AiWebResult> results;
  final String engine;
  final List<String> unavailable;
  const AiWebSearchOutcome({required this.results, this.engine = '', this.unavailable = const []});

  /// 配了 Key 的搜索引擎全部失败或无结果。
  bool get allUnavailable => results.isEmpty && unavailable.isNotEmpty;
}

/// 联网找源的检索层：GitHub 仓库搜索优先（订阅源多托管于此），
/// 全网补充走 LangSearch / Tavily 搜索引擎，同一时间只用一家
/// （优先哪家由用户在设置里选），这家失败或无结果才切另一家，
/// 两家都不可用就如实报告。各自用用户自备的 Key，
/// 没配的那家自动跳过。
/// 只负责发现候选链接，校验/探活在 ai_tools。
/// GitHub 资源下载走数据代理（中文自动代理、失败回落直连）。
///
/// 安全：候选链接来自公网检索结果，一律先过 [isPublicHttpUrl]
/// （拒绝内网/环回/链路本地地址），下载时重定向逐跳复检，
/// 防止被诱导请求局域网服务（插件内网禁止同理）。
class AiWebSearch {
  final String tavilyKey;
  final String langsearchKey;

  /// 用户选的优先引擎：langsearch（默认）/ tavily。优先的那家
  /// 没配 Key 时自动排到配了 Key 的另一家后面，不硬等。
  final String priority;
  final Dio _dio;

  /// 两家联网检索至少配了一家的 Key。
  bool get hasSearchKey => tavilyKey.trim().isNotEmpty || langsearchKey.trim().isNotEmpty;

  AiWebSearch({this.tavilyKey = '', this.langsearchKey = '', this.priority = 'langsearch', Dio? dio})
    : _dio =
          dio ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 10),
              receiveTimeout: const Duration(seconds: 20),
              headers: const {
                'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0 Safari/537.36',
              },
            ),
          );

  /// GitHub 项目检索：关键词必须短而准。GitHub 仓库搜索把空格
  /// 分隔的词全部按 AND 处理，旧版「协议名 + manifest + 影视插件 +
  /// 订阅」这类长串实测多为 0 结果；正确做法是按协议用项目圈内
  /// 真实叫法短词搜项目（如 hghub-plugin、libretv-sources、
  /// tvbox 配置），再从项目描述/README/文件树抽订阅链接。
  /// [sorts] 与 [queries] 一一对应（stars/updated），缺省 stars；
  /// 结果带星数/推送时间/topics 供调用方按项目质量重排。
  /// 未登录搜索限额约 10 次/分钟，结果静态缓存 15 分钟防撞限。
  static final _githubSearchCache = <String, ({DateTime at, List<AiWebResult> results})>{};

  Future<List<AiWebResult>> searchGithub(List<String> queries, {List<String> sorts = const [], int perPage = 10}) async {
    final batches = await Future.wait([
      for (var i = 0; i < queries.length; i++)
        _githubReposCached(queries[i], sort: i < sorts.length ? sorts[i] : 'stars', perPage: perPage, queryRank: i).catchError((Object e) {
          LogUtil.v('AI GitHub 项目检索失败 ${queries[i]}: $e');
          return <AiWebResult>[];
        }),
    ]);
    final seen = <String>{};
    return [
      for (final batch in batches)
        for (final r in batch)
          if (r.url.isNotEmpty && seen.add(r.url)) r,
    ];
  }

  Future<List<AiWebResult>> _githubReposCached(String query, {required String sort, required int perPage, required int queryRank}) async {
    final key = '$query|$sort|$perPage|$queryRank';
    final hit = _githubSearchCache[key];
    if (hit != null && DateTime.now().difference(hit.at) < const Duration(minutes: 15)) return hit.results;
    final results = await _githubRepos(query, sort: sort, perPage: perPage, queryRank: queryRank);
    if (results.isNotEmpty) _githubSearchCache[key] = (at: DateTime.now(), results: results);
    return results;
  }

  /// 全网补充检索：搜索引擎只用一家——用户选的优先引擎先跑
  /// （默认 LangSearch），它整组检索词全部失败或无结果
  /// 才切另一家；一家只要给出结果就用这家的，不再跑另一家，
  /// 不并行汇总。两家都不可用时 outcome.allUnavailable 为真，
  /// 上层告知用户。哪家没配 Key 就跳过哪家。
  /// 不指定搜索渠道/站点：不传 include_domains/includeDomains，
  /// 结果来源由搜索 API 自行决定。
  /// [maxQueries] 实际执行的检索词组数（默认 2 组控成本，
  /// 热门推荐这类要多词组覆盖的可放宽）。
  /// [country] 设备所在区域（Tavily country 参数给该国结果加权；
  /// LangSearch 无区域参数，靠检索词本身收敛）。
  /// [freshness] LangSearch 时效过滤（oneDay/oneWeek/oneMonth/
  /// oneYear），热门推荐传 oneMonth 把旧榜单挡在外面；
  /// 切到 Tavily 时无此参数，靠检索词里的年月收敛。
  /// [onSwitch] 切换搜索引擎时回调（from/to 为展示名），
  /// 上层可播报「切换另一家继续找」。
  Future<AiWebSearchOutcome> searchWebOutcome(
    List<String> queries, {
    int maxQueries = 2,
    String country = '',
    String freshness = '',
    void Function(String from, String to)? onSwitch,
  }) async {
    final picked = queries.where((q) => q.trim().isNotEmpty).take(maxQueries).toList();
    if (picked.isEmpty) return const AiWebSearchOutcome(results: []);
    final langsearch = (id: 'langsearch', name: 'LangSearch', run: (q) => _langsearch(q, freshness: freshness));
    final tavily = (id: 'tavily', name: 'Tavily', run: (q) => _tavily(q, country: country));
    // 顺序即用户选的优先顺序；没配 Key 的一家不进队列，
    // 所以只配了一家时它自然就是优先（也是唯一）引擎。
    final ordered = priority == 'tavily' ? [tavily, langsearch] : [langsearch, tavily];
    final engines = <({String id, String name, Future<List<AiWebResult>> Function(String) run})>[
      for (final e in ordered)
        if ((e.id == 'langsearch' ? langsearchKey : tavilyKey).trim().isNotEmpty) e,
    ];
    final unavailable = <String>[];
    for (var i = 0; i < engines.length; i++) {
      final engine = engines[i];
      if (i > 0) onSwitch?.call(engines[i - 1].name, engine.name);
      var failures = 0;
      final batches = await Future.wait(
        picked.map(
          (q) => engine.run(q).catchError((Object e) {
            failures++;
            LogUtil.v('AI 联网检索 ${engine.name} 失败「$q」: $e');
            return <AiWebResult>[];
          }),
        ),
      );
      final seen = <String>{};
      final results = [
        for (final batch in batches)
          for (final r in batch)
            if (r.url.isNotEmpty && seen.add(r.url)) r,
      ];
      if (results.isNotEmpty) {
        return AiWebSearchOutcome(results: results, engine: engine.id, unavailable: unavailable);
      }
      unavailable.add(failures >= picked.length ? '${engine.name} 请求失败' : '${engine.name} 无结果');
      LogUtil.v(
        'AI 联网检索 ${engine.name} 不可用（失败 $failures/${picked.length} 组），${i + 1 < engines.length ? '切换 ${engines[i + 1].name}' : '无备用搜索引擎'}',
      );
    }
    return AiWebSearchOutcome(results: const [], unavailable: unavailable);
  }

  /// 同 [searchWebOutcome]，只要结果列表的调用方用这个
  /// （如联网找直播源的全网补充，GitHub 主链还在前面）。
  Future<List<AiWebResult>> searchWeb(List<String> queries, {int maxQueries = 2, String country = '', String freshness = ''}) async =>
      (await searchWebOutcome(queries, maxQueries: maxQueries, country: country, freshness: freshness)).results;

  /// GitHub 先行、全网补充，合并时 GitHub 结果排前，
  /// 候选截断时优先保留 GitHub 候选。
  Future<List<AiWebResult>> searchAll(List<String> queries, {List<String> githubQueries = const []}) async {
    final github = githubQueries.isEmpty ? const <AiWebResult>[] : await searchGithub(githubQueries);
    final web = await searchWeb(queries);
    final seen = <String>{};
    return [
      for (final r in [...github, ...web])
        if (r.url.isNotEmpty && seen.add(r.url)) r,
    ];
  }

  /// LangSearch 联网检索（api.langsearch.com/v1/web-search，
  /// Bearer Key）：count 条结果在 data.webPages.value，
  /// 每条 name/url/snippet，contents.highlights 带与检索词
  /// 相关的摘录段，拼进摘要供上层抽作品名。
  Future<List<AiWebResult>> _langsearch(String query, {String freshness = ''}) async {
    final resp = await _dio.post<dynamic>(
      'https://api.langsearch.com/v1/web-search',
      data: {
        'query': query,
        'count': 10,
        if (freshness.isNotEmpty) 'freshness': freshness,
        'contents': {'highlights': true},
      },
      options: Options(contentType: Headers.jsonContentType, headers: {'Authorization': 'Bearer ${langsearchKey.trim()}'}),
    );
    final data = resp.data is String ? jsonDecode(resp.data as String) : resp.data;
    if (data is! Map) return const [];
    final code = data['code'];
    if (code is num && code != 200) {
      throw StateError('LangSearch 检索失败 code=$code ${data['msg'] ?? ''}');
    }
    final pages = (data['data'] is Map ? (data['data'] as Map)['webPages'] : null);
    final value = pages is Map ? pages['value'] : null;
    if (value is! List) return const [];
    return [
      for (final e in value.whereType<Map>())
        if ((e['url']?.toString() ?? '').isNotEmpty)
          AiWebResult(
            title: e['name']?.toString() ?? '',
            url: e['url'].toString(),
            snippet: [
              if ((e['snippet']?.toString() ?? '').isNotEmpty) e['snippet'].toString(),
              if (e['highlights'] is List)
                for (final h in (e['highlights'] as List))
                  if (h.toString().isNotEmpty) h.toString(),
            ].join(' '),
            origin: 'langsearch',
          ),
    ];
  }

  Future<List<AiWebResult>> _tavily(String query, {String country = ''}) async {
    final resp = await _dio.post<dynamic>(
      'https://api.tavily.com/search',
      data: {
        'api_key': tavilyKey.trim(),
        'query': query,
        'max_results': 8,
        'search_depth': 'basic',
        'include_images': true,
        'include_image_descriptions': true,
        // country 给设备所在国的结果加权（小写英文国名）。
        if (country.isNotEmpty) 'country': country,
      },
      options: Options(contentType: Headers.jsonContentType),
    );
    final data = resp.data is String ? jsonDecode(resp.data as String) : resp.data;
    if (data is! Map || data['results'] is! List) return const [];
    // 配图是顶层 images 数组（url+description），按描述与结果
    // 标题/摘要的包含关系挂回对应结果，挂不上就留空，不乱配。
    final images = <({String url, String desc})>[
      if (data['images'] is List)
        for (final e in (data['images'] as List))
          if (e is Map && (e['url']?.toString() ?? '').isNotEmpty)
            (url: e['url'].toString(), desc: e['description']?.toString() ?? '')
          else if (e is String && e.isNotEmpty)
            (url: e, desc: ''),
    ];
    String imageFor(String title, String snippet) {
      // 配图描述常是作品名本身或带《作品名》，与结果标题/摘要里
      // 的引号作品名对上才挂；只对标题首词匹配命中率太低。
      final quoted = [
        for (final re in [RegExp(r'《([^》]{2,40})》'), RegExp(r'[「『]([^」』]{2,40})[」』]')])
          for (final m in re.allMatches('$title $snippet')) m.group(1)!.trim(),
      ];
      for (final img in images) {
        if (img.desc.isEmpty) continue;
        if (quoted.any((name) => img.desc.contains(name))) return img.url;
        final head = title.split(RegExp(r'[\s_\-|（(]')).first.trim();
        if (head.length >= 2 && img.desc.contains(head)) return img.url;
        if (snippet.isNotEmpty && img.desc.length >= 6 && snippet.contains(img.desc.substring(0, 6))) return img.url;
      }
      return '';
    }

    return [
      for (final e in (data['results'] as List).whereType<Map>())
        AiWebResult(
          title: e['title']?.toString() ?? '',
          url: e['url']?.toString() ?? '',
          snippet: e['content']?.toString() ?? '',
          origin: 'tavily',
          imageUrl: imageFor(e['title']?.toString() ?? '', e['content']?.toString() ?? ''),
        ),
    ];
  }

  /// 抓页面 og:image 作海报（条目页一般都有）。
  /// 只取 head 区域、公网地址复检；失败返回空，卡片回落图标。
  Future<String> fetchOgImage(String pageUrl) async {
    try {
      final origin = Uri.tryParse(pageUrl);
      final html = await fetchText(
        pageUrl,
        maxBytes: 512 * 1024,
        headers: {
          'Accept': 'text/html,application/xhtml+xml',
          'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
          if (origin != null && origin.host.isNotEmpty) 'Referer': '${origin.scheme}://${origin.host}/',
        },
      );
      final head = html.length > 120000 ? html.substring(0, 120000) : html;
      for (final pattern in [
        RegExp(r'''<meta[^>]+(?:property|name)=["'](?:og:image|twitter:image)["'][^>]+content=["']([^"']+)["']''', caseSensitive: false),
        RegExp(r'''<meta[^>]+content=["']([^"']+)["'][^>]+(?:property|name)=["'](?:og:image|twitter:image)["']''', caseSensitive: false),
        RegExp(r'''<meta[^>]+itemprop=["']image["'][^>]+content=["']([^"']+)["']''', caseSensitive: false),
        RegExp(r'''"image"\s*:\s*"(https?://[^"]+)"'''),
      ]) {
        final m = pattern.firstMatch(head);
        final raw = _htmlUnescape(m?.group(1)?.trim() ?? '');
        if (raw.isEmpty) continue;
        final resolved = Uri.parse(pageUrl).resolve(raw).toString();
        if (isPublicHttpUrl(resolved)) return resolved;
      }
    } catch (e) {
      LogUtil.v('AI 抓海报图失败 $pageUrl: $e');
    }
    return '';
  }

  /// 按作品名查海报（推荐卡配图兜底）。根源：条目页
  /// 对无 cookie 的程序请求普遍反爬 403，og:image 抓不到；
  /// 改走公开搜索接口拿封面：动画走 Bangumi，全球电视/综艺
  /// 走 TVmaze，中文区先 Bangumi（中文名对得上），其余先
  /// TVmaze。只认标题对得上的条目，防配错图；失败返回空。
  Future<String> fetchPosterByTitle(String title, {String languageCode = '', String countryCode = ''}) async {
    final name = title.trim();
    if (name.isEmpty) return '';
    final zh = languageCode.toLowerCase() == 'zh' || const {'CN', 'TW', 'HK', 'SG'}.contains(countryCode.toUpperCase());
    final order = zh ? [_bangumiPoster, _tvmazePoster] : [_tvmazePoster, _bangumiPoster];
    for (final fetch in order) {
      final cover = await fetch(name);
      if (cover.isNotEmpty) return cover;
    }
    return '';
  }

  Future<String> _bangumiPoster(String name) async {
    try {
      final resp = await _dio.get<dynamic>(
        'https://api.bgm.tv/search/subject/${Uri.encodeComponent(name)}',
        queryParameters: {'type': '2', 'responseGroup': 'small', 'max_results': '5'},
        options: Options(headers: const {'Accept': 'application/json'}),
      );
      final data = resp.data is String ? jsonDecode(resp.data as String) : resp.data;
      final list = data is Map ? data['list'] : null;
      if (list is! List) return '';
      for (final e in list.whereType<Map>()) {
        final cn = e['name_cn']?.toString().trim() ?? '';
        final orig = e['name']?.toString().trim() ?? '';
        final images = e['images'];
        final cover = (images is Map ? (images['large'] ?? images['common'])?.toString() : null) ?? '';
        if (cover.isEmpty) continue;
        final url = cover.startsWith('http://') ? 'https://${cover.substring(7)}' : cover;
        if ((_sameTitle(cn, name) || _sameTitle(orig, name)) && isPublicHttpUrl(url)) return url;
      }
    } catch (e) {
      LogUtil.v('AI Bangumi 查海报失败 $name: $e');
    }
    return '';
  }

  Future<String> _tvmazePoster(String name) async {
    try {
      final resp = await _dio.get<dynamic>(
        'https://api.tvmaze.com/singlesearch/shows',
        queryParameters: {'q': name},
        options: Options(headers: const {'Accept': 'application/json'}, validateStatus: (s) => s != null && s < 500),
      );
      final data = resp.data is String ? jsonDecode(resp.data as String) : resp.data;
      if (data is! Map) return '';
      final t = data['name']?.toString().trim() ?? '';
      final image = data['image'];
      final cover = (image is Map ? (image['original'] ?? image['medium'])?.toString() : null) ?? '';
      if (cover.isNotEmpty && _sameTitle(t, name) && isPublicHttpUrl(cover)) return cover;
    } catch (e) {
      LogUtil.v('AI TVmaze 查海报失败 $name: $e');
    }
    return '';
  }

  static String titleCore(String s) => s
      .replaceAll(RegExp(r'\s+'), '')
      .replaceAll(RegExp(r'第[0-9一二三四五六七八九十]+[季部期]'), '')
      .replaceAll(RegExp(r'[（(](?:19|20)\d{2}[）)]'), '')
      .toLowerCase();

  static bool _sameTitle(String a, String b) {
    final x = titleCore(a);
    final y = titleCore(b);
    return x.isNotEmpty && x == y;
  }

  /// 图床防盗链 Referer：部分图床无 Referer 不出图，
  /// 带站内来源即出图；Bangumi 同理。
  /// 显示（Image.network headers）与验证共用。
  static Map<String, String>? imageHeaders(String url) {
    final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
    if (host.endsWith('doubanio.com')) return const {'Referer': 'https://movie.douban.com/'};
    if (host.endsWith('meituan.net') || host.endsWith('maoyan.com')) return const {'Referer': 'https://www.maoyan.com/'};
    if (host.endsWith('bgm.tv')) return const {'Referer': 'https://bgm.tv/'};
    return null;
  }

  /// 验证图片地址真能出图（状态 200 且 content-type 是图片，
  /// 只读首块即断开）。防盗链/失效图提前挡下，换下一个候选，
  /// 不让卡片落到占位图。
  Future<bool> verifyImage(String url) async {
    if (!isPublicHttpUrl(url)) return false;
    try {
      final resp = await _dio
          .get<ResponseBody>(
            url,
            options: Options(
              responseType: ResponseType.stream,
              validateStatus: (s) => s != null && s < 400,
              receiveTimeout: const Duration(seconds: 8),
              headers: {'Accept': 'image/*', ...?imageHeaders(url)},
            ),
          )
          .timeout(const Duration(seconds: 8));
      final type = resp.headers.value('content-type') ?? '';
      await resp.data?.stream.listen((_) {}).cancel();
      return (resp.statusCode ?? 0) == 200 && type.startsWith('image/');
    } catch (e) {
      LogUtil.v('AI 海报验证失败 $url: $e');
      return false;
    }
  }

  /// GitHub 项目搜索（免登录）。只搜项目本身，订阅链接随后从
  /// 项目描述、README 与文件树里抽——订阅源的真实托管形态就是
  /// 一个项目在 README 里给出订阅地址，文件树里放订阅文件。
  Future<List<AiWebResult>> _githubRepos(String query, {String sort = 'stars', int perPage = 10, int queryRank = 0}) async {
    final data = await _githubApiGet('/search/repositories', {'q': query, 'per_page': '$perPage', 'sort': sort, 'order': 'desc'});
    if (data is! Map || data['items'] is! List) return const [];
    return [
      for (final e in (data['items'] as List).whereType<Map>())
        AiWebResult(
          title: e['full_name']?.toString() ?? '',
          url: e['html_url']?.toString() ?? '',
          snippet: e['description']?.toString() ?? '',
          origin: 'github',
          stars: (e['stargazers_count'] as num?)?.toInt() ?? 0,
          pushedAt: DateTime.tryParse(e['pushed_at']?.toString() ?? ''),
          defaultBranch: e['default_branch']?.toString() ?? '',
          topics: [for (final t in (e['topics'] as List? ?? const [])) t.toString()],
          archived: e['archived'] == true,
          fork: e['fork'] == true,
          queryRank: queryRank,
        ),
    ];
  }

  /// api.github.com 不在数据代理四 host 内，借 proxyCandidateFor
  /// 适当尝试代理（Worker 放行 api.github.com 后国内更快），
  /// 失败回落直连；代理明确拒绝（403）后本会话不再尝试，避免每次白等。
  static bool _apiProxyRejected = false;

  Future<dynamic> _githubApiGet(String path, Map<String, String> query) async {
    final directUrl = Uri.https('api.github.com', path, query).toString();
    final candidates = <ProxyCandidate>[
      if (!_apiProxyRejected) ...[?GithubProxy.proxyCandidateFor(directUrl)],
      ProxyCandidate(url: directUrl, originalUrl: directUrl, viaProxy: false),
    ];
    DioException? lastError;
    for (final candidate in candidates) {
      try {
        final resp = await _dio.get<dynamic>(
          candidate.url,
          options: Options(
            headers: {'Accept': 'application/vnd.github+json', ...candidate.headers},
            connectTimeout: candidate.connectTimeout,
          ),
        );
        return resp.data is String ? jsonDecode(resp.data as String) : resp.data;
      } on DioException catch (e) {
        lastError = e;
        if (candidate.viaProxy) {
          if (e.response?.statusCode == 403) _apiProxyRejected = true;
          LogUtil.v('AI GitHub API 代理失败，回落直连: $e');
        }
      }
    }
    throw lastError!;
  }

  static ({String owner, String repo})? _repoParts(String repoHtmlUrl) {
    final uri = Uri.tryParse(repoHtmlUrl);
    if (uri == null || uri.host != 'github.com' || uri.pathSegments.length < 2) return null;
    return (owner: uri.pathSegments[0], repo: uri.pathSegments[1].replaceAll(RegExp(r'\.git$'), ''));
  }

  /// 从一个 GitHub 项目里抽订阅候选链接，顺序即推荐顺序：
  /// 项目描述里的链接 → README 里明示的订阅链接（含相对链接、
  /// jsDelivr/ghproxy 镜像统一还原成 raw 地址去重）→ 文件树里
  /// 像订阅的文件。README 是项目作者亲自写的订阅入口，权重最高。
  static final _projectCandidateCache = <String, ({DateTime at, List<String> urls})>{};

  Future<List<String>> githubProjectCandidateUrls(AiWebResult project, {int max = 6}) async {
    final parts = _repoParts(project.url);
    if (parts == null) return const [];
    final cacheKey = '${parts.owner}/${parts.repo}@${project.pushedAt?.toIso8601String() ?? ''}';
    final hit = _projectCandidateCache[cacheKey];
    if (hit != null && DateTime.now().difference(hit.at) < const Duration(minutes: 30)) {
      return hit.urls.take(max).toList();
    }
    final branch = project.defaultBranch.isNotEmpty ? project.defaultBranch : 'HEAD';
    final scored = <String, int>{};
    void add(String raw, int score) {
      final url = canonicalSubscriptionUrl(raw);
      if (url.isEmpty || !isPublicHttpUrl(url)) return;
      final total = score + subscriptionUrlScore(url);
      if (total <= 0) return;
      if ((scored[url] ?? -1) < total) scored[url] = total;
    }

    for (final url in extractUrls(project.snippet)) {
      add(url, 60);
    }
    final readme = await _fetchReadme(parts.owner, parts.repo, branch);
    if (readme.isNotEmpty) {
      final base = 'https://raw.githubusercontent.com/${parts.owner}/${parts.repo}/$branch/';
      for (final url in extractSubscriptionUrls(readme, baseUrl: base)) {
        add(url, 100);
      }
    }
    try {
      for (final url in await githubRepoCandidateFiles(project.url, max: 8)) {
        add(url, 40);
      }
    } catch (e) {
      LogUtil.v('AI 读 GitHub 项目文件树失败 ${project.title}: $e');
    }
    final urls = scored.keys.toList()..sort((a, b) => scored[b]!.compareTo(scored[a]!));
    if (urls.isNotEmpty) _projectCandidateCache[cacheKey] = (at: DateTime.now(), urls: urls);
    return urls.take(max).toList();
  }

  /// 拉项目 README 原文（raw 直链走数据代理，不占 GitHub API 限额）。
  Future<String> _fetchReadme(String owner, String repo, String branch) async {
    for (final name in const ['README.md', 'readme.md', 'README', 'Readme.md']) {
      try {
        final text = await fetchText('https://raw.githubusercontent.com/$owner/$repo/$branch/$name', maxBytes: 512 * 1024);
        if (text.trim().isNotEmpty) return text;
      } catch (_) {
        // 换下一个常见文件名。
      }
    }
    return '';
  }

  /// 从 README/描述文本抽订阅链接：裸链接、Markdown 链接、
  /// 代码块里的地址、相对路径链接（按 [baseUrl] 还原）。
  static List<String> extractSubscriptionUrls(String text, {String baseUrl = ''}) {
    final found = <String>{};
    for (final url in extractUrls(text)) {
      final canonical = canonicalSubscriptionUrl(url);
      if (canonical.isNotEmpty) found.add(canonical);
    }
    // Markdown 相对链接：[订阅](sources.json) / [接口](./tvbox.json)
    if (baseUrl.isNotEmpty) {
      final relRe = RegExp(r'\]\(\s*<?([^)\s>]+)>?\s*\)');
      for (final m in relRe.allMatches(text)) {
        final rel = (m.group(1) ?? '').trim();
        if (rel.isEmpty || rel.startsWith('#') || rel.startsWith('mailto:')) continue;
        if (rel.startsWith('http://') || rel.startsWith('https://')) continue;
        final resolved = Uri.parse(baseUrl).resolve(rel).toString();
        final canonical = canonicalSubscriptionUrl(resolved);
        if (canonical.isNotEmpty) found.add(canonical);
      }
    }
    return found.toList();
  }

  /// 订阅链接归一：剥掉 Markdown/代码块残留标点，把 GitHub blob、
  /// jsDelivr、ghproxy 等镜像形态统一还原成 raw 地址，
  /// 这样同一订阅的多个镜像只算一个候选、已添加判定也对得上。
  static String canonicalSubscriptionUrl(String raw) {
    var url = _htmlUnescape(raw.trim()).replaceAll(RegExp(r'^[<(\[`"“]+'), '').replaceAll(RegExp(r'[>)\]`"”.,;，。；]+$'), '');
    if (url.isEmpty) return '';
    // ghproxy 类前缀镜像：https://gh-proxy.com/https://raw.githubusercontent.com/...
    final embedded = RegExp(r'https?://(?:raw\.githubusercontent\.com|github\.com)/\S+').firstMatch(url);
    if (embedded != null && embedded.start > 0) url = embedded.group(0)!;
    final uri = Uri.tryParse(url);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) return '';
    final host = uri.host.toLowerCase();
    final seg = uri.pathSegments;
    // jsDelivr GitHub 镜像：cdn.jsdelivr.net/gh/owner/repo@branch/path
    if ((host == 'cdn.jsdelivr.net' || host == 'fastly.jsdelivr.net') && seg.length >= 3 && seg[0] == 'gh') {
      final repoAt = seg[2].split('@');
      final branch = repoAt.length > 1 ? repoAt.sublist(1).join('@') : 'HEAD';
      return 'https://raw.githubusercontent.com/${seg[1]}/${repoAt[0]}/$branch/${seg.sublist(3).join('/')}';
    }
    // GitHub 网页文件页 → raw
    if (host == 'github.com' && seg.length >= 5 && (seg[2] == 'blob' || seg[2] == 'raw')) {
      return 'https://raw.githubusercontent.com/${seg[0]}/${seg[1]}/${seg.sublist(3).join('/')}';
    }
    if (host == 'raw.githubusercontent.com' && seg.length >= 4) {
      var rest = seg.sublist(2);
      if (rest.length >= 3 && rest[0] == 'refs' && rest[1] == 'heads') rest = rest.sublist(2);
      return 'https://raw.githubusercontent.com/${seg[0]}/${seg[1]}/${rest.join('/')}';
    }
    // Gist 页面 → raw
    if (host == 'gist.github.com' && seg.length >= 2) {
      return 'https://gist.githubusercontent.com/${seg[0]}/${seg[1]}/raw';
    }
    return url;
  }

  /// 订阅链接形态分：越像四协议订阅入口分越高，明显不是的给负分剔除。
  static int subscriptionUrlScore(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null) return -1;
    final lower = url.toLowerCase();
    final path = uri.path.toLowerCase();
    final name = path.split('/').last;
    // 明显成人订阅文件不进候选（与成人源过滤口径一致）。
    if (RegExp(r'(^|[/_-])(18|adult|porn|xxx)([/_.-]|$)').hasMatch(path)) return -1;
    if (path.endsWith('.md') ||
        path.endsWith('.png') ||
        path.endsWith('.jpg') ||
        path.endsWith('.svg') ||
        path.endsWith('.m3u') ||
        path.endsWith('.m3u8') ||
        path.contains('/releases') ||
        path.contains('/issues') ||
        path.contains('/wiki') ||
        uri.host == 'img.shields.io' ||
        uri.host == 'star-history.dera.page') {
      return -1;
    }
    var score = 0;
    if (name.contains('manifest')) score += 100;
    if (name.contains('sources') || name.contains('source-list') || name.contains('subscribe') || name.contains('subscription')) {
      score += 90;
    }
    if (name.contains('tvbox') || name.contains('sites') || name.contains('config') || name == 'jsm.json' || name == 'oktv.json') {
      score += 80;
    }
    if (lower.contains('api.php/provide/vod') || lower.contains('provide/vod')) score += 75;
    if (path.contains('/subs/') || path.contains('/plugin')) score += 60;
    if (path.endsWith('.json')) score += 45;
    if (path.endsWith('.js')) score += name.contains('.source.') ? 55 : 15;
    if (uri.query.toLowerCase().contains('source=json') || uri.query.toLowerCase().contains('act=config')) score += 55;
    if (uri.host == 'raw.githubusercontent.com' || uri.host == 'gist.githubusercontent.com') score += 20;
    // 无扩展名短路径（如 https://example.com/tv）是 TVBox 常见
    // 订阅形态，保留但低分，靠校验环节把关。
    if (score == 0 && path.isNotEmpty && path != '/' && !name.contains('.')) score = 10;
    return score;
  }

  /// 项目相关性分（名称/描述/topics 命中圈内叫法），只作
  /// 最近更新排序的次序；不计星数——高星停更项目订阅多已失效。
  /// 归档项目直接沉底。
  static double githubProjectScore(AiWebResult project) {
    if (project.archived) return -1000;
    final text = '${project.title} ${project.snippet} ${project.topics.join(' ')}'.toLowerCase();
    var score = 0.0;
    const strong = ['hghub', 'libretv', 'tvbox', '影视仓', '订阅源', '点播源', '影视源', '采集接口', 'manifest'];
    const weak = ['订阅', '接口', '配置', 'sources', 'plugin', 'cms', 'vod', '影视', '直播源'];
    for (final word in strong) {
      if (text.contains(word)) score += 30;
    }
    for (final word in weak) {
      if (text.contains(word)) score += 10;
    }
    final pushed = project.pushedAt;
    if (pushed != null) {
      final days = DateTime.now().difference(pushed).inDays;
      if (days <= 30) {
        score += 20;
      } else if (days <= 180) {
        score += 12;
      } else if (days <= 365) {
        score += 6;
      } else if (days > 730) {
        score -= 10;
      }
    }
    if (project.fork) score -= 5;
    return score;
  }

  /// 仓库文件树里挑像订阅的文件，拼 raw 地址。根目录的 json
  /// 多半就是订阅文件（jsm.json/oktv.json/sources.json 这类），
  /// 不再要求路径必须带关键词；插件 JS 只认 plugins 目录或
  /// .source.js，库文件（drpy/cheerio/crypto 等）剔除。
  /// [live] 时改为挑直播列表文件（.m3u/.txt，iptv/live 语义）。
  Future<List<String>> githubRepoCandidateFiles(String repoHtmlUrl, {int max = 4, bool live = false}) async {
    final parts = _repoParts(repoHtmlUrl);
    if (parts == null) return const [];
    final data = await _githubApiGet('/repos/${parts.owner}/${parts.repo}/git/trees/HEAD', {'recursive': '1'});
    if (data is! Map || data['tree'] is! List) return const [];
    final scored = <({int score, String url})>[];
    for (final e in (data['tree'] as List).whereType<Map>()) {
      if (e['type'] != 'blob') continue;
      final path = e['path']?.toString() ?? '';
      final lower = path.toLowerCase();
      final name = lower.split('/').last;
      final depth = '/'.allMatches(path).length;
      if (lower.contains('node_modules/') || lower.startsWith('.github/')) continue;
      if (live) {
        if (!lower.endsWith('.m3u') && !lower.endsWith('.txt')) continue;
        var score = const ['iptv', 'live', 'm3u', 'cn', 'china', 'cctv', 'channel'].where(lower.contains).length * 10;
        if (lower.endsWith('.m3u')) score += 5;
        score -= depth * 3;
        if (score <= 0) continue;
        scored.add((score: score, url: 'https://raw.githubusercontent.com/${parts.owner}/${parts.repo}/HEAD/$path'));
        continue;
      }
      const notSubscription = {
        'package.json',
        'package-lock.json',
        'tsconfig.json',
        'composer.json',
        'deno.json',
        'jsconfig.json',
        'vercel.json',
        'app.json',
        'project.json',
      };
      if (notSubscription.contains(name)) continue;
      final url = 'https://raw.githubusercontent.com/${parts.owner}/${parts.repo}/HEAD/$path';
      if (lower.endsWith('.json')) {
        var score = subscriptionUrlScore(url);
        if (score < 0) continue;
        if (depth == 0) score += 35; // 根目录 json 多半就是订阅入口
        score -= depth * 4;
        scored.add((score: score, url: url));
      } else if (lower.endsWith('.js')) {
        final isPlugin = lower.contains('plugin') || name.contains('.source.');
        if (!isPlugin || name.endsWith('.min.js')) continue;
        if (const ['drpy', 'cheerio', 'crypto', 'jquery', 'gbk'].any(name.contains)) continue;
        var score = subscriptionUrlScore(url) + 30 - depth * 4;
        if (score <= 0) continue;
        scored.add((score: score, url: url));
      }
    }
    scored.sort((a, b) => b.score.compareTo(a.score));
    return scored.take(max).map((e) => e.url).toList();
  }

  /// 下载文本（候选校验用）：GitHub 地址走数据代理候选
  /// （中文自动代理在前、失败回落直连，复用 GithubProxy），
  /// 非 GitHub 直连。逐跳校验重定向目标为公网地址，
  /// 截断超大响应。失败抛异常，调用方按候选不可用处理。
  Future<String> fetchText(String url, {int maxBytes = 2 * 1024 * 1024, Map<String, String> headers = const {}}) async {
    final original = GithubProxy.normalize(url.trim());
    if (!isPublicHttpUrl(original)) throw StateError('非公网地址，已拒绝: $original');
    final candidates = GithubProxy.isGithubUrl(original)
        ? GithubProxy.candidatesFor(original)
        : [ProxyCandidate(url: original, originalUrl: original, viaProxy: false)];
    Object? lastError;
    for (final candidate in candidates) {
      try {
        return await _fetchTextOnce(candidate, maxBytes: maxBytes, headers: headers);
      } catch (e) {
        lastError = e;
        if (candidate.viaProxy) LogUtil.v('AI GitHub 下载代理失败，回落直连 $original: $e');
      }
    }
    throw lastError!;
  }

  Future<String> _fetchTextOnce(ProxyCandidate candidate, {required int maxBytes, Map<String, String> headers = const {}}) async {
    var current = candidate.url;
    // 代理形态下 current 是代理地址，公网校验对原始地址做；
    // 重定向目标若是原始 GitHub 地址，换回代理形态继续。
    var logical = candidate.originalUrl;
    for (var hop = 0; hop <= 3; hop++) {
      if (!isPublicHttpUrl(logical)) throw StateError('非公网地址，已拒绝: $logical');
      final resp = await _dio.get<List<int>>(
        current,
        options: Options(
          responseType: ResponseType.bytes,
          followRedirects: false,
          validateStatus: (s) => s != null && s < 400,
          headers: {...headers, ...candidate.headers},
          connectTimeout: candidate.connectTimeout,
        ),
      );
      final status = resp.statusCode ?? 0;
      if (status >= 300) {
        final location = resp.headers.value('location') ?? '';
        if (location.isEmpty) throw StateError('重定向无目标: $logical');
        logical = GithubProxy.normalize(Uri.parse(logical).resolve(location).toString());
        current = candidate.viaProxy && GithubProxy.isGithubUrl(logical) ? '${GithubProxy.proxyBaseUrl}/$logical' : logical;
        continue;
      }
      final bytes = resp.data ?? const <int>[];
      final clipped = bytes.length > maxBytes ? bytes.sublist(0, maxBytes) : bytes;
      final text = utf8.decode(clipped, allowMalformed: true);
      // 代理挂了常返回 200 的 HTML 错误页，当失败处理以便回落直连。
      if (candidate.viaProxy) {
        final head = text.trimLeft().toLowerCase();
        if (head.startsWith('<!doctype html') || head.startsWith('<html')) {
          throw StateError('代理返回 HTML 错误页: ${candidate.originalUrl}');
        }
      }
      return text;
    }
    throw StateError('重定向次数过多: ${candidate.originalUrl}');
  }

  /// 直播直链探活 + 测延迟：GET playlist 计首字节时间（TTFB，
  /// 含逐跳重定向；每跳复检公网地址），首块内容须像 HLS 清单
  /// （含 #EXTM3U）才算可用。成功返回延迟毫秒与最终地址
  /// （播放用最终地址，免再走一遍重定向），失败返回 null。
  Future<({int latencyMs, String finalUrl})?> probeStream(String url, {Duration timeout = const Duration(seconds: 6)}) async {
    var current = url.trim();
    final watch = Stopwatch()..start();
    for (var hop = 0; hop <= 3; hop++) {
      if (!isPublicHttpUrl(current)) return null;
      final left = timeout - watch.elapsed;
      if (left <= Duration.zero) return null;
      try {
        final resp = await _dio
            .get<ResponseBody>(
              current,
              options: Options(
                responseType: ResponseType.stream,
                followRedirects: false,
                validateStatus: (s) => s != null && s < 400,
                receiveTimeout: left,
                headers: const {'Accept': '*/*'},
              ),
            )
            .timeout(left);
        final status = resp.statusCode ?? 0;
        if (status >= 300) {
          final location = resp.headers.value('location') ?? '';
          // 不读重定向响应体，直接断开，免得慢响应拖住探活。
          await resp.data?.stream.listen((_) {}).cancel();
          if (location.isEmpty) return null;
          current = Uri.parse(current).resolve(location).toString();
          continue;
        }
        final body = resp.data;
        if (body == null) return null;
        // 等首块数据到达即停表（首字节），只验清单头，不下载分片。
        final first = await body.stream.first.timeout(timeout - watch.elapsed);
        watch.stop();
        final head = utf8.decode(first, allowMalformed: true);
        if (!head.contains('#EXTM3U')) return null;
        return (latencyMs: watch.elapsedMilliseconds, finalUrl: current);
      } catch (e) {
        LogUtil.v('AI 直播探活失败 $current: $e');
        return null;
      }
    }
    return null;
  }

  /// 公网 http(s) 地址判定：拒绝环回/私网/链路本地/保留段、
  /// localhost 与 .local、纯数字主机（整数 IP 混淆）、带账号信息的地址。
  /// 域名解析到内网（DNS rebinding）不在此层拦截，属已知残余风险。
  static bool isPublicHttpUrl(String url) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) return false;
    if (uri.userInfo.isNotEmpty) return false;
    final host = uri.host.toLowerCase();
    if (host.isEmpty || host == 'localhost' || host.endsWith('.local') || host.endsWith('.internal')) return false;
    if (RegExp(r'^\d+$').hasMatch(host)) return false;
    final v4 = RegExp(r'^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$').firstMatch(host);
    if (v4 != null) {
      final parts = [for (var i = 1; i <= 4; i++) int.parse(v4.group(i)!)];
      if (parts.any((p) => p > 255)) return false;
      final a = parts[0], b = parts[1];
      if (a == 0 || a == 10 || a == 127) return false;
      if (a == 172 && b >= 16 && b <= 31) return false;
      if (a == 192 && b == 168) return false;
      if (a == 169 && b == 254) return false;
      if (a == 100 && b >= 64 && b <= 127) return false;
      if (a == 192 && b == 0) return false;
      if (a >= 224) return false;
      return true;
    }
    if (host.contains(':')) {
      // IPv6 字面量：环回/未指定/链路本地 fe80::/10/唯一本地 fc00::/7。
      final h = host.replaceAll('[', '').replaceAll(']', '');
      if (h == '::1' || h == '::') return false;
      if (h.startsWith('fe8') || h.startsWith('fe9') || h.startsWith('fea') || h.startsWith('feb')) return false;
      if (h.startsWith('fc') || h.startsWith('fd')) return false;
      return true;
    }
    return host.contains('.');
  }

  /// 从文本（摘要/标题）里抽 http(s) 链接。
  static List<String> extractUrls(String text) {
    final re = RegExp(
      r'https?://[^\s<>"'
      "'"
      r'\)\]\}`，。；、]+',
    );
    return re.allMatches(text).map((m) => m.group(0)!.replaceAll(RegExp(r'[.,;]+$'), '')).toList();
  }

  static String _htmlUnescape(String s) => s
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#x27;', "'")
      .replaceAll('&#39;', "'");
}
