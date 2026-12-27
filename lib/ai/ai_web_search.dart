import 'dart:convert';

import 'package:dio/dio.dart';

import '../util/github_proxy.dart';
import '../util/log_util.dart';

/// 一条联网检索结果（标题/链接/摘要/来源渠道）。
class AiWebResult {
  final String title;
  final String url;
  final String snippet;

  /// bing / tavily / github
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

/// 豆瓣榜单一条推荐（标题/理由/封面/榜单名）。
class AiDoubanPick {
  final String title;
  final String reason;
  final String cover;
  final String sourceName;

  const AiDoubanPick({required this.title, this.reason = '', this.cover = '', required this.sourceName});
}

/// 联网找源的检索层：GitHub 仓库搜索优先（订阅源多托管于此），
/// 全网补充时配置了 Tavily 优先用它，失败/无 key 再用
/// Bing HTML（免费、无 key，大陆可达 cn.bing.com）。
/// 只负责发现候选链接，校验/探活在 ai_tools。
/// GitHub 资源下载走数据代理（中文自动代理、失败回落直连）。
///
/// 安全：候选链接来自公网检索结果，一律先过 [isPublicHttpUrl]
/// （拒绝内网/环回/链路本地地址），下载时重定向逐跳复检，
/// 防止被诱导请求局域网服务（插件内网禁止同理）。
class AiWebSearch {
  final String tavilyKey;
  final Dio _dio;

  AiWebSearch({this.tavilyKey = '', Dio? dio})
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

  /// 全网补充检索：配置了 Tavily 优先用它（质量/稳定性更好），
  /// Tavily 全部失败或无结果、或没配 key 时，再用 Bing
  /// 免费检索。两边不同时跑，避免重复请求和结果互相稀释。
  /// [includeDomains] 限定权威站点（Tavily 走 include_domains 参数，
  /// Bing 靠调用方在检索词里写 site: 限定，两边都生效）。
  /// [tavilyQueries] Tavily 实际执行的检索词组数（默认 2 组控成本，
  /// 热门推荐这类要多站点覆盖的可放宽）。
  /// [tavilyCountry]/[bingLocale] 设备所在区域（热门推荐按区域检索时传）：
  /// Tavily 走 country 参数给该国结果加权，Bing 走 cc/setlang 区域语言参数，
  /// 与检索词里的区域关键词一起把结果收敛到用户所在地区。
  Future<List<AiWebResult>> searchWeb(
    List<String> queries, {
    List<String> includeDomains = const [],
    int tavilyQueries = 2,
    String tavilyCountry = '',
    String bingLocale = '',
  }) async {
    if (tavilyKey.trim().isNotEmpty) {
      final tavily = await _merge([
        for (final q in queries.take(tavilyQueries)) _tavily(q, includeDomains: includeDomains, country: tavilyCountry),
      ]);
      // Tavily 有结果就短路是旧毛病：只回一两条也直接返回，
      // 热门推荐抽完只剩一条。结果够多才短路，少了用 Bing
      // 补齐合并（Tavily 排前，权重不受影响）。
      if (tavily.length >= 8) return tavily;
      LogUtil.v('AI Tavily 检索仅 ${tavily.length} 条，Bing 免费检索补齐');
      final bing = await _merge([for (final q in queries) _bing(q, locale: bingLocale)]);
      final seen = <String>{};
      return [
        for (final r in [...tavily, ...bing])
          if (r.url.isNotEmpty && seen.add(r.url)) r,
      ];
    }
    return _merge([for (final q in queries) _bing(q, locale: bingLocale)]);
  }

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

  Future<List<AiWebResult>> _merge(List<Future<List<AiWebResult>>> tasks) async {
    final batches = await Future.wait(
      tasks.map(
        (t) => t.catchError((Object e) {
          LogUtil.v('AI 联网检索渠道失败: $e');
          return <AiWebResult>[];
        }),
      ),
    );
    final seen = <String>{};
    return [
      for (final batch in batches)
        for (final r in batch)
          if (r.url.isNotEmpty && seen.add(r.url)) r,
    ];
  }

  Future<List<AiWebResult>> _bing(String query, {String locale = ''}) async {
    // locale 形如 zh-CN/en-US/ja-JP：拆 cc（国家）+ setlang（语言）。
    // 大陆走 cn.bing.com（大陆可达），其余走 www.bing.com。
    final parts = locale.split('-');
    final cc = parts.length > 1 ? parts.last.toUpperCase() : '';
    final host = cc == 'CN' ? 'cn.bing.com' : 'www.bing.com';
    final resp = await _dio.get<String>(
      'https://$host/search',
      queryParameters: {'q': query, 'count': '20', if (cc.isNotEmpty) 'cc': cc, if (locale.isNotEmpty) 'setlang': locale},
      options: Options(
        responseType: ResponseType.plain,
        headers: {if (locale.isNotEmpty) 'Accept-Language': '$locale,${parts.first};q=0.9'},
      ),
    );
    return parseBingHtml(resp.data ?? '');
  }

  /// 解析 Bing 结果页：每条结果在 li.b_algo 里，标题链接在 h2>a，
  /// 摘要在 b_caption 的 p 里。链接可能是真实地址，也可能是
  /// bing.com/ck/a 跳转（u=a1+base64url 真实地址）。纯函数，便于单测。
  static List<AiWebResult> parseBingHtml(String html) {
    final results = <AiWebResult>[];
    final blockRe = RegExp(r'<li[^>]+class="[^"]*\bb_algo\b[^"]*"[^>]*>(.*?)</li>', dotAll: true);
    // h2 与 a 之间可能夹 span/图标节点，不能要求紧贴。
    final linkRe = RegExp(r'<h2[^>]*>.*?<a[^>]+href="([^"]+)"[^>]*>(.*?)</a>', dotAll: true);
    final snippetRe = RegExp(r'class="[^"]*\bb_caption\b[^"]*"[^>]*>.*?<p[^>]*>(.*?)</p>', dotAll: true);
    final anyParaRe = RegExp(r'<p[^>]*>(.*?)</p>', dotAll: true);
    for (final block in blockRe.allMatches(html)) {
      final body = block.group(1) ?? '';
      final m = linkRe.firstMatch(body);
      if (m == null) continue;
      final url = _unwrapBing(_htmlUnescape(m.group(1) ?? ''));
      if (url.isEmpty) continue;
      final snippet = _stripHtml(snippetRe.firstMatch(body)?.group(1) ?? anyParaRe.firstMatch(body)?.group(1) ?? '');
      results.add(AiWebResult(title: _stripHtml(m.group(2) ?? ''), url: url, snippet: snippet, origin: 'bing'));
      if (results.length >= 20) break;
    }
    return results;
  }

  static String _unwrapBing(String href) {
    final uri = Uri.tryParse(href.startsWith('//') ? 'https:$href' : href);
    if (uri == null) return '';
    if (uri.host.endsWith('bing.com') && uri.path.startsWith('/ck/')) {
      final u = uri.queryParameters['u'] ?? '';
      // u=a1<base64url(真实地址)>，a1 是版本前缀。
      if (u.length > 2 && u.startsWith('a1')) {
        try {
          var b64 = u.substring(2).replaceAll('-', '+').replaceAll('_', '/');
          b64 += '=' * ((4 - b64.length % 4) % 4);
          final decoded = utf8.decode(base64Decode(b64));
          if (decoded.startsWith('http://') || decoded.startsWith('https://')) return decoded;
        } catch (_) {
          return '';
        }
      }
      return '';
    }
    return (uri.scheme == 'http' || uri.scheme == 'https') ? href : '';
  }

  Future<List<AiWebResult>> _tavily(String query, {List<String> includeDomains = const [], String country = ''}) async {
    // site: 是给 Bing 的限定写法；Tavily 已有 include_domains，
    // 词里再带 site: 会被当字面词双重收窄，结果骤减。
    final cleaned = query.replaceAll(RegExp(r'site:\S+\s*'), '').trim();
    final resp = await _dio.post<dynamic>(
      'https://api.tavily.com/search',
      data: {
        'api_key': tavilyKey.trim(),
        'query': cleaned.isEmpty ? query : cleaned,
        'max_results': 8,
        'search_depth': 'basic',
        'include_images': true,
        'include_image_descriptions': true,
        if (includeDomains.isNotEmpty) 'include_domains': includeDomains,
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

  /// 抓页面 og:image 作海报（豆瓣条目页/猫眼详情页都有）。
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

  /// 豆瓣榜单推荐（模糊需求主链路）：口碑榜集合 → 近期热门 →
  /// 热门标签三条内部接口依次尝试，免 Key、带 UA/Referer。
  /// 任一条拿到够数清单即返回；每条只拿到几部时跨接口合并去重；
  /// 全部失败/被反爬拦（403/验证码）返回已拿到的部分或空，
  /// 由调用方回退 Tavily/Bing 网络检索。类别/偏好映射不出
  /// 豆瓣口径（如「适合下雨天」这类场景偏好）时直接返回空，
  /// 不拿无关榜单凑数，交给网络检索按语义找。
  /// [excludeCores] 本次会话已推荐过的作品名核心（换一波时传）：
  /// 榜单本身每次返回同一批、顺序不变，不排除就永远是前 5 部。
  /// 排除后按新鲜部数计够数：第一条接口的新鲜货不够 5 部时
  /// 自动继续查下一条接口补齐，而不是把旧的再端上来。
  Future<List<AiDoubanPick>> fetchDoubanTrending({
    required String category,
    String preference = '',
    Set<String> excludeCores = const {},
  }) async {
    final endpoints = _doubanEndpoints(category, preference);
    if (endpoints.isEmpty) return const [];
    final merged = <AiDoubanPick>[];
    final seen = <String>{};
    for (final ep in endpoints) {
      try {
        final resp = await _dio
            .get<dynamic>(
              ep.url,
              queryParameters: ep.query,
              options: Options(
                headers: {'Referer': ep.referer, 'Accept': 'application/json', 'Accept-Language': 'zh-CN,zh;q=0.9'},
                receiveTimeout: const Duration(seconds: 8),
              ),
            )
            .timeout(const Duration(seconds: 9));
        final data = resp.data is String ? jsonDecode(resp.data as String) : resp.data;
        final picks = parseDoubanPicks(data, ep.sourceName);
        LogUtil.v('AI 豆瓣榜单 ${ep.sourceName} 拿到 ${picks.length} 部（$category）');
        for (final pick in picks) {
          final core = titleCore(pick.title);
          if (seen.add(core) && !excludeCores.contains(core)) merged.add(pick);
        }
        if (merged.length >= 5) return merged.take(12).toList();
      } catch (e) {
        LogUtil.v('AI 豆瓣榜单 ${ep.sourceName} 不可用，回退下一条/网络检索: $e');
      }
    }
    return merged.take(12).toList();
  }

  /// 类别+偏好 → 豆瓣接口链。类型偏好（悬疑/喜剧…）只有
  /// search_subjects 的 tag 口径对得上，口碑榜是全类型榜，
  /// 拿它答类型需求只会给无关清单，所以类型偏好只走 tag 接口，
  /// 失败直接回退网络检索；无偏好/区域/时效偏好走完整三条链。
  static List<({String url, Map<String, String> query, String sourceName, String referer})> _doubanEndpoints(
    String category,
    String preference,
  ) {
    final cat = category.trim();
    final pref = preference.trim();
    final text = '$cat $pref';
    // 媒介判定：综艺/动漫/纪录片/电视剧/电影；类别本身是类型词
    // （「喜剧」）时按电影类型处理。
    final medium = cat.contains('综艺') || cat.contains('真人秀')
        ? 'show'
        : (cat.contains('动漫') || cat.contains('动画') || cat.contains('番剧'))
        ? 'anime'
        : cat.contains('纪录')
        ? 'doc'
        : (cat.contains('电视剧') ||
              cat.contains('剧集') ||
              cat.contains('美剧') ||
              cat.contains('英剧') ||
              cat.contains('韩剧') ||
              cat.contains('日剧') ||
              cat.contains('港剧') ||
              cat.contains('国产剧') ||
              (cat.contains('剧') && !cat.contains('剧情') && !cat.contains('喜剧')))
        ? 'tv'
        : (cat.contains('电影') || cat.contains('影片') || cat.contains('片子') || _doubanGenreTag(cat) != null)
        ? 'movie'
        : '';
    if (medium.isEmpty) return const [];

    final genre = _doubanGenreTag(pref) ?? (medium == 'movie' ? _doubanGenreTag(cat) : null);
    // 区域偏好：国产/华语 vs 国外各国，决定口碑榜与标签口径。
    final foreign = RegExp(r'国外|海外|欧美|美国|美剧|英国|英剧|韩国|韩剧|日本|日剧|港剧|香港').hasMatch(text);
    final regionTag = switch (medium) {
      'movie' =>
        text.contains('韩国')
            ? '韩国'
            : text.contains('日本')
            ? '日本'
            : RegExp(r'欧美|美国|英国').hasMatch(text)
            ? '欧美'
            : RegExp(r'国产|华语|中国').hasMatch(text)
            ? '华语'
            : null,
      'tv' =>
        text.contains('美剧') || RegExp(r'欧美|美国').hasMatch(text)
            ? '美剧'
            : text.contains('英剧') || text.contains('英国')
            ? '英剧'
            : text.contains('韩剧') || text.contains('韩国')
            ? '韩剧'
            : text.contains('日剧') || text.contains('日本')
            ? '日剧'
            : text.contains('港剧') || text.contains('香港')
            ? '港剧'
            : RegExp(r'国产|华语|中国').hasMatch(text)
            ? '国产剧'
            : null,
      _ => null,
    };
    // 时效/口碑偏好映射到豆瓣现成口径。
    final qualityTag = RegExp(r'高分|评分高|口碑好').hasMatch(pref)
        ? '豆瓣高分'
        : RegExp(r'最新|新片|新上映|刚上映').hasMatch(pref)
        ? '最新'
        : pref.contains('经典')
        ? '经典'
        : pref.contains('冷门')
        ? '冷门佳片'
        : null;
    // 偏好存在但豆瓣口径表达不了（场景/心情类）→ 不走豆瓣，
    // 交网络检索按语义找，避免给一份无关榜单。
    if (pref.isNotEmpty && genre == null && regionTag == null && qualityTag == null && !foreign) {
      final generic = RegExp(r'^(热门|好看|推荐|最新|最近|热播|口碑|高分|火|流行|随便|都行|无所谓|近期|当下|现在|有什么|一些|几部|的|了|\s)+$');
      if (!generic.hasMatch(pref)) return const [];
    }

    final isMovie = medium == 'movie';
    final searchType = isMovie ? 'movie' : 'tv';
    final defaultTag = switch (medium) {
      'show' => '综艺',
      'anime' => '日本动画',
      'doc' => '纪录片',
      _ => '热门',
    };
    final tag = genre ?? regionTag ?? qualityTag ?? defaultTag;
    final searchSubjects = (
      url: 'https://movie.douban.com/j/search_subjects',
      query: {'type': searchType, 'tag': tag, 'sort': qualityTag == '最新' ? 'time' : 'recommend', 'page_limit': '20', 'page_start': '0'},
      sourceName: '豆瓣$tag',
      referer: 'https://movie.douban.com/',
    );
    if (genre != null) return [searchSubjects];

    final collectionId = switch (medium) {
      'show' => foreign ? 'show_global_best_weekly' : 'show_chinese_best_weekly',
      'tv' => foreign ? 'tv_global_best_weekly' : 'tv_chinese_best_weekly',
      'movie' => 'movie_weekly_best',
      _ => '',
    };
    final recentHot = (
      url: 'https://m.douban.com/rexxar/api/v2/subject/recent_hot/$searchType',
      query: {
        'start': '0',
        'limit': '20',
        'category': switch (medium) {
          'show' => 'show',
          'movie' => qualityTag ?? '热门',
          _ => 'tv',
        },
        'type': switch (medium) {
          'show' => foreign ? '国外综艺' : '国内综艺',
          'anime' => '动画',
          'doc' => '纪录片',
          'movie' => regionTag ?? '全部',
          _ => regionTag ?? '国产剧',
        },
      },
      sourceName: '豆瓣近期热门',
      referer: 'https://m.douban.com/',
    );
    return [
      if (collectionId.isNotEmpty)
        (
          url: 'https://m.douban.com/rexxar/api/v2/subject_collection/$collectionId/items',
          query: {'start': '0', 'count': '20', 'for_mobile': '1'},
          sourceName: '豆瓣口碑榜',
          referer: 'https://m.douban.com/',
        ),
      recentHot,
      searchSubjects,
    ];
  }

  /// 类型词 → 豆瓣 tag；「搞笑」归喜剧、「适合孩子」归动画。
  static String? _doubanGenreTag(String text) {
    const map = {
      '喜剧': '喜剧',
      '搞笑': '喜剧',
      '悬疑': '悬疑',
      '烧脑': '悬疑',
      '科幻': '科幻',
      '动作': '动作',
      '爱情': '爱情',
      '恐怖': '恐怖',
      '惊悚': '惊悚',
      '犯罪': '犯罪',
      '战争': '战争',
      '武侠': '武侠',
      '奇幻': '奇幻',
      '冒险': '冒险',
      '动画': '动画',
      '孩子': '动画',
      '儿童': '动画',
      '剧情': '剧情',
    };
    for (final e in map.entries) {
      if (text.contains(e.key)) return e.value;
    }
    return null;
  }

  /// 解析豆瓣三条接口的返回（形态各异，容错抽取）：
  /// search_subjects 的 subjects[]（rate/cover/title）、
  /// 口碑榜 subject_collection_items[]（rating.value/cover.url/
  /// card_subtitle）、recent_hot 的 subjects[]（pic.normal/
  /// rating.value/card_subtitle），条目也可能包在 target/subject 里。
  /// 纯函数，便于单测。
  static List<AiDoubanPick> parseDoubanPicks(dynamic data, String sourceName) {
    if (data is! Map) return const [];
    List<dynamic>? items;
    for (final key in ['subject_collection_items', 'subjects', 'items']) {
      final v = data[key];
      if (v is List && v.isNotEmpty) {
        items = v;
        break;
      }
      if (v is Map && v['items'] is List) {
        items = v['items'] as List;
        break;
      }
    }
    if (items == null) return const [];
    final picks = <AiDoubanPick>[];
    final seen = <String>{};
    for (final e in items.whereType<Map>()) {
      final m = (e['target'] is Map
          ? e['target'] as Map
          : e['subject'] is Map
          ? e['subject'] as Map
          : e);
      final title = (m['title'] ?? m['name'])?.toString().trim() ?? '';
      if (title.length < 2 || title.length > 60) continue;
      if (!seen.add(titleCore(title))) continue;
      var cover = '';
      final coverRaw = m['cover'] ?? m['cover_url'] ?? m['pic'] ?? m['image'] ?? m['poster'];
      if (coverRaw is String) cover = coverRaw;
      if (coverRaw is Map) {
        cover = (coverRaw['url'] ?? coverRaw['large'] ?? coverRaw['normal'] ?? '').toString();
      }
      if (cover.startsWith('http://')) cover = 'https://${cover.substring(7)}';
      if (!isPublicHttpUrl(cover)) cover = '';
      // 签名直链默认高 120 太糊，参数可调高（签名不含尺寸）。
      cover = cover.replaceAll(RegExp(r'/h/\d+/'), '/h/400/');
      final ratingRaw = m['rate'] ?? (m['rating'] is Map ? (m['rating'] as Map)['value'] : m['rating']) ?? m['score'];
      final rating = double.tryParse(ratingRaw?.toString() ?? '') ?? 0;
      final subtitle = (m['card_subtitle'] ?? m['info'] ?? m['subtitle'] ?? m['year'])?.toString().trim() ?? '';
      final reason = [if (rating > 0) '评分 ${rating.toStringAsFixed(1)}', if (subtitle.isNotEmpty) subtitle].join(' · ');
      picks.add(
        AiDoubanPick(
          title: title,
          reason: reason.length > 48 ? '${reason.substring(0, 48)}…' : reason,
          cover: cover,
          sourceName: sourceName,
        ),
      );
      if (picks.length >= 20) break;
    }
    return picks;
  }

  /// 按作品名查海报（推荐卡配图兜底）。根源：榜单站条目页
  /// （豆瓣/IMDb 等）对无 cookie 的程序请求普遍反爬 403，
  /// og:image 抓不到；改走公开搜索接口拿封面：
  /// 中文区豆瓣移动端条目搜索（影视综艺都在，封面签名直链
  /// 无需 Referer），动画补 Bangumi，全球电视/综艺补 TVmaze。
  /// 只认标题对得上的条目，防配错图；失败返回空。
  Future<String> fetchPosterByTitle(String title, {String languageCode = '', String countryCode = ''}) async {
    final name = title.trim();
    if (name.isEmpty) return '';
    final zh = languageCode.toLowerCase() == 'zh' || const {'CN', 'TW', 'HK', 'SG'}.contains(countryCode.toUpperCase());
    if (zh) {
      final douban = await _doubanPoster(name);
      if (douban.isNotEmpty) return douban;
      final bangumi = await _bangumiPoster(name);
      if (bangumi.isNotEmpty) return bangumi;
    }
    final tvmaze = await _tvmazePoster(name);
    if (tvmaze.isNotEmpty) return tvmaze;
    if (!zh) {
      final bangumi = await _bangumiPoster(name);
      if (bangumi.isNotEmpty) return bangumi;
    }
    return '';
  }

  Future<String> _doubanPoster(String name) async {
    try {
      final resp = await _dio.get<dynamic>(
        'https://m.douban.com/rexxar/api/v2/search/subjects',
        queryParameters: {'q': name, 'type': 'movie', 'count': '5'},
        options: Options(headers: const {'Referer': 'https://m.douban.com/', 'Accept': 'application/json'}),
      );
      final data = resp.data is String ? jsonDecode(resp.data as String) : resp.data;
      final items = (data is Map ? data['subjects'] : null) is Map ? (data['subjects'] as Map)['items'] : null;
      if (items is! List) return '';
      String? fuzzy;
      for (final e in items.whereType<Map>()) {
        final target = e['target'];
        if (target is! Map) continue;
        final t = target['title']?.toString().trim() ?? '';
        var cover = target['cover_url']?.toString() ?? '';
        if (t.isEmpty || cover.isEmpty || !isPublicHttpUrl(cover)) continue;
        // 签名直链默认高 120 太糊，参数可调高（签名不含尺寸）。
        cover = cover.replaceAll(RegExp(r'/h/\d+/'), '/h/400/');
        if (_sameTitle(t, name)) return cover;
        fuzzy ??= (titleCore(t) == titleCore(name) || t.contains(name) || name.contains(t)) ? cover : null;
      }
      return fuzzy ?? '';
    } catch (e) {
      LogUtil.v('AI 豆瓣查海报失败 $name: $e');
      return '';
    }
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

  /// 图床防盗链 Referer：豆瓣图床无 Referer 返回 418，
  /// 带任意 Referer 即出图；猫眼/美团、Bangumi 同理带站内来源。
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

  static String _stripHtml(String s) => _htmlUnescape(s.replaceAll(RegExp(r'<[^>]+>'), '')).replaceAll(RegExp(r'\s+'), ' ').trim();

  static String _htmlUnescape(String s) => s
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#x27;', "'")
      .replaceAll('&#39;', "'");
}
