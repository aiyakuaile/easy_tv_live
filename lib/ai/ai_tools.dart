import 'dart:async';
import 'dart:convert';
import 'dart:io' show File;
import 'dart:ui' show PlatformDispatcher;

import 'package:material_ui/material_ui.dart';
import 'package:openai_dart/openai_dart.dart';
import 'package:provider/provider.dart';
import 'package:sp_util/sp_util.dart';

import '../plugin/plugin_host.dart' show PluginRuntime;
import '../plugin/plugin_models.dart';
import '../plugin/plugin_service.dart';
import '../plugin/plugin_store.dart';
import '../entity/font_model.dart';
import '../entity/play_channel_list_model.dart';
import '../entity/sub_scribe_model.dart';
import '../provider/theme_provider.dart';
import '../setting/setting_page.dart';
import '../util/ad_slice_filter_util.dart';
import '../util/app_version.dart';
import '../util/date_util.dart';
import '../util/check_version_util.dart';
import '../util/env_util.dart';
import '../util/focus_sound_util.dart';
import '../util/font_util.dart';
import '../util/http_util.dart';
import '../util/remote_util.dart';
import '../util/app_theme.dart';
import '../util/github_proxy.dart';
import '../util/log_util.dart';
import '../util/m3u_util.dart';
import '../util/subscription_add_util.dart';
import '../vod/cms_collection/cms_client.dart';
import '../vod/cms_collection/cms_collection.dart';
import '../vod/favorites.dart';
import '../vod/playback_history.dart';
import '../vod/search_history.dart';
import '../vod/vod_detail_page.dart';
import '../vod/vod_layout.dart';
import '../vod/vod_player_page.dart';
import '../widget/app_toast.dart';
import 'ai_config.dart';
import 'ai_edge_tts.dart';
import 'ai_overlay_controller.dart';
import 'ai_playback_bus.dart';
import 'ai_setting_page.dart';
import 'ai_voice.dart';
import 'ai_web_search.dart';

/// 结果卡种类：影视（搜索/收藏/续播/临时源）、直播（旧卡片兼容），
/// 或热门推荐（联网检索的近期热门作品，尚未找播放源，用户选定后
/// 经 pick_recommendation 才去本地/联网找源）。
enum AiResultKind { media, live, recommendation, subscription }

/// 一张结果卡：UI 直接渲染。
/// [index] 是给 LLM 与用户看的编号（1 起，与卡片左上角数字一致），
/// play_media/open_detail/save_temp_source 按它引用；
/// 内部数组下标转换只在工具层做。
/// 影视卡：[session]/[item] 非空。直播不再出卡（play_live 直接
/// 切源播放），[liveUrl] 等字段只留旧卡片兼容。
class AiResultItem {
  /// 编号可变：播放失败剔除一张后剩余卡片重新编号（1 起连续）。
  int index;
  final AiResultKind kind;
  final String title;
  final String subtitle;
  final String cover;
  final String sourceName;
  final VodSourceSession? session;
  final VodItem? item;

  /// 临时源命中时该候选订阅地址（未保存）；save_temp_source 据此保存。
  /// 只在本地使用，不回传给 LLM。
  final String? tempSourceUrl;

  /// 本地影视卡所属订阅地址：播放时把该订阅设为使用中、
  /// 首页切到影视首页。临时源卡为空，播放时先添加再激活。
  final String subscriptionUrl;

  /// 临时源协议种类（manifest/plugin/sourceList/siteList/cmsApi/cmsList），
  /// 回传 LLM 供播报源类型；本地源为空。
  final String sourceKind;

  /// 直播卡：已校验可达的 m3u8 直链（探活后的最终地址）。
  /// 只在本地使用，不回传给 LLM（播报只给频道名/host/延迟）。
  final String? liveUrl;

  /// 直播卡：探活 TTFB 延迟毫秒。
  final int? latencyMs;

  /// 直播卡：来源 host（卡片与播报展示用）。
  final String sourceHost;

  /// 订阅卡：来源 GitHub 仓库作者/仓库名（长条只展示作者头像、
  /// 作者名/仓库名、源名称、源链接）。
  final String repoOwner;
  final String repoName;

  /// 订阅卡：已添加状态。点击/语音添加成功后原地更新，不退场。
  bool added;

  /// 所属卡片组标识：同一组结果同号，新一组新号（_setResults
  /// 分配）。卡组上过屏后被点击/继续对话触发退场即标识为
  /// 已上屏，同一组不得重复上屏；重新检索出的新组是新号，
  /// 不受影响。恢复旧清单/原地更新状态沿用原号。
  int groupId = 0;

  AiResultItem({
    required this.index,
    this.kind = AiResultKind.media,
    required this.title,
    this.subtitle = '',
    this.cover = '',
    required this.sourceName,
    this.session,
    this.item,
    this.tempSourceUrl,
    this.subscriptionUrl = '',
    this.sourceKind = '',
    this.liveUrl,
    this.latencyMs,
    this.sourceHost = '',
    this.repoOwner = '',
    this.repoName = '',
    this.added = false,
  });

  bool get isLive => kind == AiResultKind.live;
  bool get isRecommendation => kind == AiResultKind.recommendation;
  bool get isSubscription => kind == AiResultKind.subscription;

  Map<String, dynamic> toToolJson() => {
    'index': index,
    'kind': kind.name,
    'title': title,
    if (subtitle.isNotEmpty) 'subtitle': subtitle,
    'source': sourceName,
    if (item != null && item!.year > 0) 'year': item!.year,
    if (item != null && item!.type.isNotEmpty) 'type': item!.type,
    if (tempSourceUrl != null) 'fromTempSource': true,
    if (sourceKind.isNotEmpty) 'sourceKind': sourceKind,
    if (sourceKind.isNotEmpty) 'sourcePriority': _sourcePriority(sourceKind),
    if (isLive && sourceHost.isNotEmpty) 'host': sourceHost,
    if (isLive && latencyMs != null) 'latencyMs': latencyMs,
  };
}

/// 一条已校验合格的直播订阅源（联网发现、未添加）：
/// 列表可解析、频道数够，用户指定频道时源中必须有该频道
/// 且其线路探活通过（无 HLS 线路时以频道存在为准）。
class _LiveSourceCandidate {
  final String url;

  /// 源中命中的频道原名与台号（用户没指定频道时为空/0）。
  final String channelTitle;
  final int channelSerial;
  final int channelCount;

  /// 探活延迟毫秒（没探到 HLS 线路时为 null）。
  final int? latencyMs;
  const _LiveSourceCandidate({
    required this.url,
    this.channelTitle = '',
    this.channelSerial = 0,
    required this.channelCount,
    this.latencyMs,
  });
}

/// 联网发现的候选订阅（已校验、未保存）。LLM 只见编号（1 起），不见地址。
class _TempCandidate {
  final int index;
  final String url;
  final String name;

  /// 协议种类（内部中性名，优先级见 _sourcePriority）：
  /// manifest 插件清单 / plugin 单插件 / sourceList 源列表 /
  /// siteList 站点配置 / cmsList 采集清单 / cmsApi 单采集接口
  final String kind;
  final List<PluginSourceInfo> sources;

  const _TempCandidate({required this.index, required this.url, required this.name, required this.kind, required this.sources});
}

/// 影视源协议优先级（数字越小越优先）：插件协议 > 源列表 >
/// 站点配置 > 采集接口。检索关键词、候选校验与结果排序都按此走，
/// sourceKind 只供内部排序，出卡组时不向用户播报源类型。
int _sourcePriority(String kind) => switch (kind) {
  'local' => 0,
  'manifest' || 'plugin' => 1,
  'sourceList' => 2,
  'siteList' => 3,
  _ => 4,
};

/// 热门推荐的区域档案：按设备所在区域（系统 locale 国家/语言）
/// 选当地权威榜单站点与本地语言检索词。APP 面向全球，不能只认
/// 豆瓣——中国豆瓣/猫眼、美国 IMDb/Rotten Tomatoes、日本映画.com、
/// 韩国 네이버 영화……未映射区域用本地语言+通用榜单（IMDb 等），
/// 关键词始终带年月日+区域，Tavily country / Bing cc/setlang 同步传区域。
class _TrendingRegion {
  final String countryCode;
  final String languageCode;

  /// 检索词里的区域关键词（本地语言国名，如 中国大陆/United States/日本）。
  final String regionKeyword;

  /// Tavily country 参数（小写英文国名，未映射区域留空不传）。
  final String tavilyCountry;

  /// Bing 区域语言（如 zh-CN/en-US/ja-JP），拆 cc/setlang 用。
  final String bingLocale;

  /// 当地权威榜单站点，按优先级排序。
  final List<({String domain, String name})> sites;

  const _TrendingRegion({
    required this.countryCode,
    required this.languageCode,
    required this.regionKeyword,
    required this.tavilyCountry,
    required this.bingLocale,
    required this.sites,
  });

  List<String> get domains => [for (final s in sites) s.domain];

  /// 各地区已知权威站域名→显示名（权重/卡片来源兜底识别）。
  static const knownSiteNames = <String, String>{
    'douban.com': '豆瓣',
    'maoyan.com': '猫眼',
    'guduo.hk': '骨朵',
    'mtime.com': '时光网',
    'imdb.com': 'IMDb',
    'rottentomatoes.com': 'Rotten Tomatoes',
    'metacritic.com': 'Metacritic',
    'eiga.com': '映画.com',
    'filmarks.com': 'Filmarks',
    'movie.naver.com': '네이버 영화',
    'allocine.fr': 'AlloCiné',
    'filmaffinity.com': 'FilmAffinity',
    'kinopoisk.ru': 'Кинопоиск',
    'filmstarts.de': 'FILMSTARTS',
    'moviepilot.de': 'Moviepilot',
    'mymovies.it': 'MYmovies',
    'adorocinema.com': 'AdoroCinema',
    'bookmyshow.com': 'BookMyShow',
  };

  factory _TrendingRegion.current() {
    final dispatcher = PlatformDispatcher.instance;
    var locale = dispatcher.locale;
    var country = (locale.countryCode ?? '').toUpperCase();
    if (country.isEmpty) {
      // 主 locale 没带国家时，从系统语言列表里找同语言带国家的，
      // 还没有就按语言推默认国家（ja→JP、ko→KR、zh→CN…）。
      for (final l in dispatcher.locales) {
        if (l.languageCode == locale.languageCode && (l.countryCode ?? '').isNotEmpty) {
          locale = l;
          country = l.countryCode!.toUpperCase();
          break;
        }
      }
    }
    final language = locale.languageCode.toLowerCase();
    if (country.isEmpty) country = _defaultCountryByLanguage[language] ?? '';
    return _forCountry(country, language);
  }

  static const _defaultCountryByLanguage = <String, String>{
    'zh': 'CN',
    'ja': 'JP',
    'ko': 'KR',
    'de': 'DE',
    'fr': 'FR',
    'es': 'ES',
    'pt': 'BR',
    'it': 'IT',
    'ru': 'RU',
    'th': 'TH',
    'vi': 'VN',
    'id': 'ID',
    'hi': 'IN',
    'en': 'US',
    'ar': 'SA',
    'tr': 'TR',
    'pl': 'PL',
    'nl': 'NL',
    'sv': 'SE',
    'uk': 'UA',
    'fa': 'IR',
    'ur': 'PK',
    'bn': 'BD',
    'ta': 'IN',
    'te': 'IN',
    'ms': 'MY',
    'fil': 'PH',
    'tl': 'PH',
  };

  static _TrendingRegion _forCountry(String country, String language) {
    // 主流区域映射：当地权威榜单站 + 本地语言区域词。
    final mapped = switch (country) {
      'CN' => (
        region: '中国大陆',
        tavily: 'china',
        bing: 'zh-CN',
        sites: [
          (domain: 'movie.douban.com', name: '豆瓣'),
          (domain: 'maoyan.com', name: '猫眼'),
          (domain: 'guduo.hk', name: '骨朵'),
          (domain: 'mtime.com', name: '时光网'),
        ],
      ),
      'HK' => (
        region: '香港',
        tavily: 'hong kong',
        bing: 'zh-HK',
        sites: [
          (domain: 'movie.douban.com', name: '豆瓣'),
          (domain: 'hk01.com', name: '香港01'),
          (domain: 'maoyan.com', name: '猫眼'),
          (domain: 'am730.com.hk', name: 'AM730'),
        ],
      ),
      'TW' => (
        region: '台灣',
        tavily: 'taiwan',
        bing: 'zh-TW',
        sites: [
          (domain: 'tw.movies.yahoo.com', name: 'Yahoo奇摩電影'),
          (domain: 'movie.douban.com', name: '豆瓣'),
          (domain: 'pts.org.tw', name: '公視'),
          (domain: 'maoyan.com', name: '猫眼'),
        ],
      ),
      'US' => (
        region: 'United States',
        tavily: 'united states',
        bing: 'en-US',
        sites: [
          (domain: 'imdb.com', name: 'IMDb'),
          (domain: 'rottentomatoes.com', name: 'Rotten Tomatoes'),
          (domain: 'metacritic.com', name: 'Metacritic'),
          (domain: 'tudum.com', name: 'Netflix Tudum'),
        ],
      ),
      'GB' => (
        region: 'United Kingdom',
        tavily: 'united kingdom',
        bing: 'en-GB',
        sites: [
          (domain: 'imdb.com', name: 'IMDb'),
          (domain: 'rottentomatoes.com', name: 'Rotten Tomatoes'),
          (domain: 'bbc.co.uk', name: 'BBC'),
          (domain: 'channel4.com', name: 'Channel 4'),
        ],
      ),
      'CA' => (
        region: 'Canada',
        tavily: 'canada',
        bing: 'en-CA',
        sites: [
          (domain: 'imdb.com', name: 'IMDb'),
          (domain: 'rottentomatoes.com', name: 'Rotten Tomatoes'),
          (domain: 'cbc.ca', name: 'CBC'),
          (domain: 'metacritic.com', name: 'Metacritic'),
        ],
      ),
      'AU' => (
        region: 'Australia',
        tavily: 'australia',
        bing: 'en-AU',
        sites: [
          (domain: 'imdb.com', name: 'IMDb'),
          (domain: 'rottentomatoes.com', name: 'Rotten Tomatoes'),
          (domain: 'abc.net.au', name: 'ABC'),
          (domain: 'sbs.com.au', name: 'SBS'),
        ],
      ),
      'IN' => (
        region: 'India',
        tavily: 'india',
        bing: 'en-IN',
        sites: [
          (domain: 'imdb.com', name: 'IMDb'),
          (domain: 'bookmyshow.com', name: 'BookMyShow'),
          (domain: 'hotstar.com', name: 'Disney+ Hotstar'),
          (domain: 'rottentomatoes.com', name: 'Rotten Tomatoes'),
        ],
      ),
      'JP' => (
        region: '日本',
        tavily: 'japan',
        bing: 'ja-JP',
        sites: [
          (domain: 'eiga.com', name: '映画.com'),
          (domain: 'filmarks.com', name: 'Filmarks'),
          (domain: 'amazon.co.jp', name: 'Amazon Prime Video'),
          (domain: 'natalie.mu', name: '映画ナタリー'),
        ],
      ),
      'KR' => (
        region: '대한민국',
        tavily: 'south korea',
        bing: 'ko-KR',
        sites: [
          (domain: 'movie.naver.com', name: '네이버 영화'),
          (domain: 'watcha.com', name: '왓챠'),
          (domain: 'kofic.or.kr', name: '영화진흥위원회'),
          (domain: 'imdb.com', name: 'IMDb'),
        ],
      ),
      'DE' => (
        region: 'Deutschland',
        tavily: 'germany',
        bing: 'de-DE',
        sites: [
          (domain: 'filmstarts.de', name: 'FILMSTARTS'),
          (domain: 'moviepilot.de', name: 'Moviepilot'),
          (domain: 'imdb.com', name: 'IMDb'),
          (domain: 'fernsehserien.de', name: 'fernsehserien.de'),
        ],
      ),
      'FR' => (
        region: 'France',
        tavily: 'france',
        bing: 'fr-FR',
        sites: [
          (domain: 'allocine.fr', name: 'AlloCiné'),
          (domain: 'senscritique.com', name: 'SensCritique'),
          (domain: 'imdb.com', name: 'IMDb'),
          (domain: 'france.tv', name: 'france.tv'),
        ],
      ),
      'ES' => (
        region: 'España',
        tavily: 'spain',
        bing: 'es-ES',
        sites: [
          (domain: 'filmaffinity.com', name: 'FilmAffinity'),
          (domain: 'sensacine.com', name: 'SensaCine'),
          (domain: 'imdb.com', name: 'IMDb'),
          (domain: 'rtve.es', name: 'RTVE'),
        ],
      ),
      'MX' => (
        region: 'México',
        tavily: 'mexico',
        bing: 'es-MX',
        sites: [
          (domain: 'sensacine.com.mx', name: 'SensaCine'),
          (domain: 'imdb.com', name: 'IMDb'),
          (domain: 'rottentomatoes.com', name: 'Rotten Tomatoes'),
          (domain: 'filmaffinity.com', name: 'FilmAffinity'),
        ],
      ),
      'IT' => (
        region: 'Italia',
        tavily: 'italy',
        bing: 'it-IT',
        sites: [
          (domain: 'mymovies.it', name: 'MYmovies'),
          (domain: 'comingsoon.it', name: 'ComingSoon'),
          (domain: 'imdb.com', name: 'IMDb'),
          (domain: 'movieplayer.it', name: 'Movieplayer'),
        ],
      ),
      'BR' => (
        region: 'Brasil',
        tavily: 'brazil',
        bing: 'pt-BR',
        sites: [
          (domain: 'adorocinema.com', name: 'AdoroCinema'),
          (domain: 'imdb.com', name: 'IMDb'),
          (domain: 'rottentomatoes.com', name: 'Rotten Tomatoes'),
          (domain: 'globo.com', name: 'Globo'),
        ],
      ),
      'RU' => (
        region: 'Россия',
        tavily: 'russia',
        bing: 'ru-RU',
        sites: [
          (domain: 'kinopoisk.ru', name: 'Кинопоиск'),
          (domain: 'imdb.com', name: 'IMDb'),
          (domain: 'afisha.ru', name: 'Афиша'),
          (domain: 'ivi.ru', name: 'ivi'),
        ],
      ),
      'ID' => (
        region: 'Indonesia',
        tavily: 'indonesia',
        bing: 'id-ID',
        sites: [
          (domain: 'imdb.com', name: 'IMDb'),
          (domain: 'vidio.com', name: 'Vidio'),
          (domain: 'rottentomatoes.com', name: 'Rotten Tomatoes'),
          (domain: 'metacritic.com', name: 'Metacritic'),
        ],
      ),
      'TH' => (
        region: 'ประเทศไทย',
        tavily: 'thailand',
        bing: 'th-TH',
        sites: [
          (domain: 'majorcineplex.com', name: 'Major Cineplex'),
          (domain: 'imdb.com', name: 'IMDb'),
          (domain: 'trueid.net', name: 'TrueID'),
          (domain: 'rottentomatoes.com', name: 'Rotten Tomatoes'),
        ],
      ),
      'VN' => (
        region: 'Việt Nam',
        tavily: 'vietnam',
        bing: 'vi-VN',
        sites: [
          (domain: 'imdb.com', name: 'IMDb'),
          (domain: 'galaxyplay.vn', name: 'Galaxy Play'),
          (domain: 'rottentomatoes.com', name: 'Rotten Tomatoes'),
          (domain: 'metacritic.com', name: 'Metacritic'),
        ],
      ),
      'SG' => (
        region: 'Singapore',
        tavily: 'singapore',
        bing: 'en-SG',
        sites: [
          (domain: 'imdb.com', name: 'IMDb'),
          (domain: 'rottentomatoes.com', name: 'Rotten Tomatoes'),
          (domain: 'metacritic.com', name: 'Metacritic'),
          (domain: 'channelnewsasia.com', name: 'CNA'),
        ],
      ),
      'MY' => (
        region: 'Malaysia',
        tavily: 'malaysia',
        bing: 'en-MY',
        sites: [
          (domain: 'imdb.com', name: 'IMDb'),
          (domain: 'rottentomatoes.com', name: 'Rotten Tomatoes'),
          (domain: 'gsc.com.my', name: 'GSC'),
          (domain: 'metacritic.com', name: 'Metacritic'),
        ],
      ),
      'PH' => (
        region: 'Philippines',
        tavily: 'philippines',
        bing: 'en-PH',
        sites: [
          (domain: 'imdb.com', name: 'IMDb'),
          (domain: 'rottentomatoes.com', name: 'Rotten Tomatoes'),
          (domain: 'clickthecity.com', name: 'ClickTheCity'),
          (domain: 'metacritic.com', name: 'Metacritic'),
        ],
      ),
      _ => null,
    };
    if (mapped != null) {
      return _TrendingRegion(
        countryCode: country,
        languageCode: language,
        regionKeyword: mapped.region,
        tavilyCountry: mapped.tavily,
        bingLocale: mapped.bing,
        sites: mapped.sites,
      );
    }
    // 未映射区域：通用榜单（IMDb/烂番茄/Metacritic）+ 本地语言
    // 检索词 + 区域关键词（国家代码兜底），不硬套中国站点。
    return _TrendingRegion(
      countryCode: country,
      languageCode: language,
      regionKeyword: country.isEmpty ? '' : country,
      tavilyCountry: '',
      bingLocale: country.isEmpty ? '' : '$language-$country',
      sites: const [
        (domain: 'imdb.com', name: 'IMDb'),
        (domain: 'rottentomatoes.com', name: 'Rotten Tomatoes'),
        (domain: 'metacritic.com', name: 'Metacritic'),
      ],
    );
  }

  String statusText(String category) {
    final names = sites.take(2).map((s) => s.name).join('/');
    return languageCode == 'zh' ? '正在$names 等当地榜单找近期热门$category…' : 'Searching $names trending $category in $regionKeyword…';
  }

  String ratingLabel(String rating) => switch (languageCode) {
    'zh' => '评分 $rating',
    'ja' => '評価 $rating',
    'ko' => '평점 $rating',
    _ => '★ $rating',
  };

  /// 类别词本地化：LLM 传的类别多为中文（综艺/电影…），
  /// 非中文区域换成本地说法再检索；认不出就原样用。
  String _localizedCategory(String category) {
    final key = _categoryKey(category);
    if (key == null) return category;
    return _categoryTerms[languageCode]?[key] ?? _categoryTerms['en']![key]!;
  }

  static String? _categoryKey(String category) {
    final c = category.toLowerCase();
    if (c.contains('综艺') || c.contains('variety') || c.contains('バラエティ') || c.contains('예능')) return 'variety';
    if (c.contains('动漫') || c.contains('动画') || c.contains('anime') || c.contains('アニメ')) return 'anime';
    if (c.contains('纪录') || c.contains('documentar') || c.contains('ドキュメンタリー')) return 'doc';
    if (c.contains('电视剧') || c.contains('剧集') || c.contains('tv') || c.contains('series') || c.contains('ドラマ') || c.contains('드라마')) {
      return 'tv';
    }
    if (c.contains('电影') || c.contains('movie') || c.contains('film') || c.contains('映画') || c.contains('영화')) return 'movie';
    if (c.contains('喜剧') || c.contains('comedy') || c.contains('コメディ')) return 'comedy';
    if (c.contains('动作') || c.contains('action')) return 'action';
    if (c.contains('爱情') || c.contains('romance')) return 'romance';
    if (c.contains('科幻') || c.contains('sci')) return 'scifi';
    if (c.contains('悬疑') || c.contains('thriller') || c.contains('mystery')) return 'thriller';
    if (c.contains('恐怖') || c.contains('horror')) return 'horror';
    if (c.contains('儿童') || c.contains('kids') || c.contains('family')) return 'kids';
    return null;
  }

  static const _categoryTerms = <String, Map<String, String>>{
    'zh': {
      'variety': '综艺',
      'movie': '电影',
      'tv': '电视剧',
      'anime': '动漫',
      'doc': '纪录片',
      'comedy': '喜剧',
      'action': '动作片',
      'romance': '爱情片',
      'scifi': '科幻片',
      'thriller': '悬疑片',
      'horror': '恐怖片',
      'kids': '儿童片',
    },
    'en': {
      'variety': 'variety shows',
      'movie': 'movies',
      'tv': 'TV series',
      'anime': 'anime',
      'doc': 'documentaries',
      'comedy': 'comedy',
      'action': 'action movies',
      'romance': 'romance movies',
      'scifi': 'sci-fi',
      'thriller': 'thrillers',
      'horror': 'horror movies',
      'kids': 'family movies',
    },
    'ja': {
      'variety': 'バラエティ番組',
      'movie': '映画',
      'tv': 'ドラマ',
      'anime': 'アニメ',
      'doc': 'ドキュメンタリー',
      'comedy': 'コメディ',
      'action': 'アクション映画',
      'romance': '恋愛映画',
      'scifi': 'SF映画',
      'thriller': 'サスペンス',
      'horror': 'ホラー映画',
      'kids': 'ファミリー映画',
    },
    'ko': {
      'variety': '예능',
      'movie': '영화',
      'tv': '드라마',
      'anime': '애니메이션',
      'doc': '다큐멘터리',
      'comedy': '코미디',
      'action': '액션 영화',
      'romance': '로맨스 영화',
      'scifi': 'SF 영화',
      'thriller': '스릴러',
      'horror': '공포 영화',
      'kids': '가족 영화',
    },
    'de': {
      'variety': 'Shows',
      'movie': 'Filme',
      'tv': 'Serien',
      'anime': 'Anime',
      'doc': 'Dokumentationen',
      'comedy': 'Komödien',
      'action': 'Actionfilme',
      'romance': 'Liebesfilme',
      'scifi': 'Science-Fiction',
      'thriller': 'Thriller',
      'horror': 'Horrorfilme',
      'kids': 'Familienfilme',
    },
    'fr': {
      'variety': 'émissions',
      'movie': 'films',
      'tv': 'séries',
      'anime': 'anime',
      'doc': 'documentaires',
      'comedy': 'comédies',
      'action': "films d'action",
      'romance': 'films romantiques',
      'scifi': 'science-fiction',
      'thriller': 'thrillers',
      'horror': "films d'horreur",
      'kids': 'films familiaux',
    },
    'es': {
      'variety': 'programas',
      'movie': 'películas',
      'tv': 'series',
      'anime': 'anime',
      'doc': 'documentales',
      'comedy': 'comedias',
      'action': 'películas de acción',
      'romance': 'películas románticas',
      'scifi': 'ciencia ficción',
      'thriller': 'thrillers',
      'horror': 'películas de terror',
      'kids': 'películas familiares',
    },
    'pt': {
      'variety': 'programas',
      'movie': 'filmes',
      'tv': 'séries',
      'anime': 'anime',
      'doc': 'documentários',
      'comedy': 'comédias',
      'action': 'filmes de ação',
      'romance': 'filmes românticos',
      'scifi': 'ficção científica',
      'thriller': 'thrillers',
      'horror': 'filmes de terror',
      'kids': 'filmes para família',
    },
    'it': {
      'variety': 'programmi',
      'movie': 'film',
      'tv': 'serie TV',
      'anime': 'anime',
      'doc': 'documentari',
      'comedy': 'commedie',
      'action': "film d'azione",
      'romance': 'film romantici',
      'scifi': 'fantascienza',
      'thriller': 'thriller',
      'horror': 'film horror',
      'kids': 'film per famiglie',
    },
    'ru': {
      'variety': 'шоу',
      'movie': 'фильмы',
      'tv': 'сериалы',
      'anime': 'аниме',
      'doc': 'документальные фильмы',
      'comedy': 'комедии',
      'action': 'боевики',
      'romance': 'мелодрамы',
      'scifi': 'фантастика',
      'thriller': 'триллеры',
      'horror': 'ужасы',
      'kids': 'семейные фильмы',
    },
    'id': {
      'variety': 'acara varietas',
      'movie': 'film',
      'tv': 'serial TV',
      'anime': 'anime',
      'doc': 'dokumenter',
      'comedy': 'komedi',
      'action': 'film aksi',
      'romance': 'film romantis',
      'scifi': 'sci-fi',
      'thriller': 'thriller',
      'horror': 'film horor',
      'kids': 'film keluarga',
    },
    'th': {
      'variety': 'รายการวาไรตี้',
      'movie': 'ภาพยนตร์',
      'tv': 'ซีรีส์',
      'anime': 'อนิเมะ',
      'doc': 'สารคดี',
      'comedy': 'ตลก',
      'action': 'หนังแอ็กชัน',
      'romance': 'หนังรัก',
      'scifi': 'ไซไฟ',
      'thriller': 'ระทึกขวัญ',
      'horror': 'หนังสยองขวัญ',
      'kids': 'หนังครอบครัว',
    },
    'vi': {
      'variety': 'chương trình truyền hình',
      'movie': 'phim',
      'tv': 'phim truyền hình',
      'anime': 'anime',
      'doc': 'phim tài liệu',
      'comedy': 'phim hài',
      'action': 'phim hành động',
      'romance': 'phim tình cảm',
      'scifi': 'khoa học viễn tưởng',
      'thriller': 'phim giật gân',
      'horror': 'phim kinh dị',
      'kids': 'phim gia đình',
    },
    'hi': {
      'variety': 'वैरायटी शो',
      'movie': 'फिल्में',
      'tv': 'टीवी सीरीज़',
      'anime': 'एनिमे',
      'doc': 'डॉक्यूमेंट्री',
      'comedy': 'कॉमेडी',
      'action': 'एक्शन फिल्में',
      'romance': 'रोमांस फिल्में',
      'scifi': 'साइंस फिक्शन',
      'thriller': 'थ्रिलर',
      'horror': 'हॉरर फिल्में',
      'kids': 'पारिवारिक फिल्में',
    },
  };

  /// 本地语言的「热门/排行榜」话术词，未映射语言回落英文。
  ({String trending, String ranking, String best}) get _words => switch (languageCode) {
    'de' => (trending: 'beliebt', ranking: 'Rangliste', best: 'beste'),
    'fr' => (trending: 'tendance', ranking: 'classement', best: 'meilleurs'),
    'es' => (trending: 'tendencia', ranking: 'ranking', best: 'mejores'),
    'pt' => (trending: 'em alta', ranking: 'ranking', best: 'melhores'),
    'it' => (trending: 'di tendenza', ranking: 'classifica', best: 'migliori'),
    'ru' => (trending: 'популярные', ranking: 'рейтинг', best: 'лучшие'),
    'id' => (trending: 'trending', ranking: 'peringkat', best: 'terbaik'),
    'th' => (trending: 'ยอดนิยม', ranking: 'อันดับ', best: 'ดีที่สุด'),
    'vi' => (trending: 'thịnh hành', ranking: 'xếp hạng', best: 'hay nhất'),
    'hi' => (trending: 'ट्रेंडिंग', ranking: 'रैंकिंग', best: 'सबसे अच्छे'),
    _ => (trending: 'trending', ranking: 'ranking', best: 'best'),
  };

  String _monthKeyword(DateTime now) => switch (languageCode) {
    'zh' || 'ja' => '${now.year}年${now.month}月',
    'ko' => '${now.year}년 ${now.month}월',
    'en' => '${_monthNames[now.month - 1]} ${now.year}',
    _ => '${now.year}-${now.month.toString().padLeft(2, '0')}',
  };

  static const _monthNames = [
    'January',
    'February',
    'March',
    'April',
    'May',
    'June',
    'July',
    'August',
    'September',
    'October',
    'November',
    'December',
  ];

  /// 检索词组：通用榜单词在前（榜单文章多在新闻/自媒体站，
  /// 摘要里一串《作品名》最好抽），权威站 site: 限定只留一组
  /// 补条目页。时效只带年月/年份——旧版每组都带年月日+区域词
  /// （如「2026年12月27日 热门综艺 排行榜 中国大陆」），搜索引擎
  /// 按字面匹配日期与区域，把结果收窄到个位数且多是无关条目页，
  /// 提取后只剩一条。区域收敛交给 Bing cc/setlang 与
  /// Tavily country 参数，不再写进检索词。
  List<String> queries(String category, String preference, DateTime now) {
    final cat = _localizedCategory(category);
    final pref = preference.trim().isEmpty ? '' : ' ${preference.trim()}';
    final month = _monthKeyword(now);
    String site(int i) => 'site:${sites[i.clamp(0, sites.length - 1)].domain}';
    return switch (languageCode) {
      'zh' => [
        '$month 热门$cat 排行榜$pref',
        '${now.year} 热播$cat 热度榜$pref',
        '$month 最新$cat 推荐$pref',
        '${sites[1.clamp(0, sites.length - 1)].name} $cat 热度榜 $month$pref',
        '${site(0)} $cat 热门 评分$pref',
      ],
      'ja' => [
        '$month 人気$cat ランキング$pref',
        '${now.year} $cat 人気 ランキング$pref',
        '$month $cat おすすめ 人気$pref',
        '${site(0)} $cat 人気$pref',
        '${site(1)} ${now.year} $cat ランキング$pref',
      ],
      'ko' => [
        '$month 인기 $cat 랭킹$pref',
        '${now.year} $cat 인기 순위$pref',
        '$month $cat 추천 인기$pref',
        '${site(0)} $cat 인기$pref',
        '${site(1)} ${now.year} $cat 랭킹$pref',
      ],
      _ => [
        '$month ${_words.trending} $cat ${_words.ranking}$pref',
        '${now.year} ${_words.best} $cat ${_words.ranking}$pref',
        '$month ${_words.trending} $cat$pref',
        '${site(0)} ${_words.trending} $cat$pref',
        '${site(1)} ${now.year} $cat ${_words.ranking}$pref',
      ],
    };
  }

  /// 第一轮抽出的作品不足一张清单时（<5）的放宽检索词：
  /// 去时效、去站点限定，只留类别+榜单话术，宁可旧一点
  /// 也要凑满清单，不让用户只看到一条。
  List<String> broadQueries(String category, String preference, DateTime now) {
    final cat = _localizedCategory(category);
    final pref = preference.trim().isEmpty ? '' : ' ${preference.trim()}';
    return switch (languageCode) {
      'zh' => ['${now.year} $cat 排行榜$pref', '热门$cat 推荐$pref', '$cat 热度榜 TOP10$pref'],
      'ja' => ['${now.year} $cat ランキング$pref', '人気$cat おすすめ$pref'],
      'ko' => ['${now.year} $cat 랭킹$pref', '인기 $cat 추천$pref'],
      _ => ['${now.year} ${_words.trending} $cat ${_words.ranking}$pref', '${_words.best} $cat ${_words.ranking}$pref'],
    };
  }
}

/// AI 工具层：定义给 LLM 的函数工具并执行。所有结果以 Map 回传 LLM，
/// 卡片经 onResults 给 UI，进度经 onStatus 给 UI。
class AiTools {
  AiConfig config;

  AiTools({AiConfig? config}) : config = config ?? AiConfig.loadSync();

  /// 最近一次卡片结果（search_media/continue_watching/list_favorites/
  /// find_sources_online/find_subscription_sources 写入），
  /// play_media/open_detail 按 1 起 index 引用。
  List<AiResultItem> lastResults = [];

  /// 搜索预留池：一次搜索最多备 10 个播放源，上屏只显示前 5 个
  /// （[lastResults]），其余 5 个留在这里不上屏、不进编号指代。
  /// 上屏的源播放失败被剔除时，从池里按顺序补一张上屏凑满 5 个；
  /// 池子用尽后才随失败逐张减少。新一组结果产生时旧池作废。
  List<AiResultItem> _reserveResults = [];

  int _resultGroupSeq = 0;

  /// 已上过屏并退场的卡片组：点击触发问答、继续对话、关闭、
  /// 被新组替换后登记，UI 据此拒绝同一组再次上屏（兜底展示
  /// lastResults、找源失败恢复旧清单、保存源原地更新等路径
  /// 都可能把旧组再推给 UI）。编号指代仍可用 lastResults。
  final Set<int> _retiredResultGroupIds = {};

  /// 本次会话已推荐过的热门作品（类别 → 作品名核心集）。
  /// 榜单/检索每次返回同一批、顺序不变，没有这份记录，
  /// 用户说「换一波」拿到的还是那 5 部。find_trending
  /// 出卡即登记，下一波自动排除；重启应用新会话清零。
  final Map<String, Set<String>> _shownTrendingCores = {};

  bool isResultGroupRetired(int groupId) => groupId != 0 && _retiredResultGroupIds.contains(groupId);

  void markResultGroupRetired(int groupId) {
    if (groupId != 0) _retiredResultGroupIds.add(groupId);
  }

  /// 本次提交/点卡退场的卡片组：工具执行抛异常报「执行失败，
  /// 请稍后重试」时，这一组要重新自动上屏让用户重试/换一张，
  /// 不能只剩一句错误提示、卡片没了。手动关闭卡片不登记，
  /// 关闭后无关工具失败不把卡片推回来；新一组结果产生后
  /// 旧登记自动失效（见 _setResults）。
  int? _reshowOnFailureGroupId;

  /// 本次明确尝试打开的播放源卡片（点卡，或语音/文字明确说
  /// 「播第几个」）。通用执行失败时不能把这张无法播放的源
  /// 原样恢复上屏，必须先剔除它，再恢复剩余卡片。
  AiResultItem? _reshowOnFailureCard;

  void armReshowOnFailure(int groupId, {AiResultItem? attemptedCard}) {
    _reshowOnFailureGroupId = groupId == 0 ? null : groupId;
    _reshowOnFailureCard = attemptedCard != null && attemptedCard.kind == AiResultKind.media && attemptedCard.groupId == groupId
        ? attemptedCard
        : null;
  }

  void disarmReshowOnFailure() {
    _reshowOnFailureGroupId = null;
    _reshowOnFailureCard = null;
  }

  /// 执行失败恢复：登记过的退场卡组换新组号重新上屏
  /// （旧组号已登记已上屏，原样推会被 UI 拒绝）。
  /// 本次尝试的播放源先剔除，剩余卡片重新编号后上屏；
  /// 只剩失败源时剔除后无卡可上。返回恢复结果。
  ({bool reshown, bool dropped, int remaining}) _reshowArmedResults(
    void Function(List<AiResultItem>) onResults, {
    AiResultItem? failedCard,
  }) {
    final armed = _reshowOnFailureGroupId;
    final attempted = _reshowOnFailureCard;
    disarmReshowOnFailure();
    if (lastResults.isEmpty) return (reshown: false, dropped: false, remaining: 0);

    // 工具参数指向的卡片优先于提交时预登记的卡片：模型实际
    // 尝试的是哪一张，就剔除哪一张。即使登记已因新结果失效，
    // 只要失败卡仍在当前结果中，也不能把它原样留给用户重试。
    final failed = failedCard ?? attempted;
    if (failed != null && failed.kind == AiResultKind.media && lastResults.any((card) => identical(card, failed))) {
      final remaining = _dropFailedCard(failed, onResults);
      return (reshown: remaining > 0, dropped: true, remaining: remaining);
    }

    if (armed == null || lastResults.first.groupId != armed || !isResultGroupRetired(armed)) {
      return (reshown: false, dropped: false, remaining: lastResults.length);
    }
    final groupId = ++_resultGroupSeq;
    for (final card in lastResults) {
      card.groupId = groupId;
    }
    onResults(List.of(lastResults));
    return (reshown: true, dropped: false, remaining: lastResults.length);
  }

  List<_TempCandidate> _tempCandidates = [];

  /// 尚未添加的订阅候选编号（1 起）。候选状态只活在工具层，
  /// 工具结果不进对话历史，下一轮模型看不到——必须经
  /// [stateContext] 每轮注入，否则用户说「都加上」时模型
  /// 不知道已有候选，会重新联网检索。
  List<int> get pendingSubscriptionIndexes => [
    for (final c in lastResults)
      if (c.isSubscription && !c.added) c.index,
  ];

  /// 当前卡片/候选状态摘要，每轮对话注入系统上下文，
  /// 让指代操作（都加上/播第二个/保存这个源）有据可依。
  String get stateContext {
    if (lastResults.isEmpty) return '';
    final lines = [
      for (final c in lastResults)
        '第 ${c.index} 个：${c.title}'
            '${c.isSubscription ? '（订阅候选${c.added ? '，已添加' : '，尚未添加'}）' : ''}',
    ];
    final pending = pendingSubscriptionIndexes;
    final retired = lastResults.isNotEmpty && isResultGroupRetired(lastResults.first.groupId);
    return '【当前屏幕状态】上一轮结果${retired ? '卡片已退场（编号仍可指代，不要说卡片还在屏幕上）' : '卡片仍在'}：${lines.join('；')}。'
        '${pending.isEmpty ? '' : '其中订阅候选 ${pending.join('、')} 尚未添加：用户说「都加/全加/都加上/全部添加」时，必须直接调用 save_temp_source 并传 indexes=$pending 添加这些已有候选，禁止重新调用 find_subscription_sources 联网检索；只有用户明确说再找/换一批/找新的时才重新检索。'}'
        '用户用编号指代时按以上编号处理，不要重新搜索。以上名称仅供指代，出卡组时不要复述或介绍任何一张，只简短问用户选哪个。';
  }

  // ---- 本轮指令分类（命令类执行完自动缩回悬浮按钮） ----

  /// 本轮是否执行过一次性命令（播放控制/打开页面/改设置等）：
  /// 这类指令执行完不需要多轮对话，播报确认后对话自动缩回
  /// 悬浮按钮。找片/热门/订阅候选等出卡等选的长任务
  /// 置 [_turnNeedsDialogue]，保留对话等用户选。
  bool _turnHasCommand = false;
  bool _turnNeedsDialogue = false;

  /// 每轮提交前调用，重置本轮分类。
  void beginTurn() {
    _turnHasCommand = false;
    _turnNeedsDialogue = false;
  }

  /// 本轮是纯命令轮：有命令成功执行、且没有任何需要留对话
  /// 等用户下一步的工具。工具失败也算需要留对话（让用户重试/
  /// 澄清），不缩回把错误藏起来。
  bool get turnIsOneShotCommand => _turnHasCommand && !_turnNeedsDialogue;

  void _recordTurnTool(String name, Map<String, dynamic> args, Map<String, dynamic> result) {
    if (result['ok'] != true) {
      _turnNeedsDialogue = true;
      return;
    }
    switch (name) {
      // 出卡/出清单等用户选的长任务：保留对话。
      case 'search_media':
      case 'find_trending':
      case 'pick_recommendation':
      case 'continue_watching':
      case 'list_favorites':
      case 'find_sources_online':
      case 'find_subscription_sources':
      case 'live_guide':
        _turnNeedsDialogue = true;
      // 一次性命令：执行完即可缩回。
      case 'play_media':
      case 'open_detail':
      case 'playback_control':
      case 'open_page':
        _turnHasCommand = true;
      case 'play_live':
      case 'find_live_streams':
      case 'play_live_channel':
      case 'play_live_stream':
      case 'find_live_sources':
        // 直播播出/源已添加是命令，播报后缩回；没找到合格源
        // 要留对话让用户换频道或重试。
        if (result['playing'] != null || (result['addedSources'] as int? ?? 0) > 0) {
          _turnHasCommand = true;
        } else {
          _turnNeedsDialogue = true;
        }
      case 'save_temp_source':
        // 还有候选没添加时用户可能继续加，留对话；全加完才缩回。
        if (pendingSubscriptionIndexes.isEmpty) {
          _turnHasCommand = true;
        } else {
          _turnNeedsDialogue = true;
        }
      case 'app_config':
        // 查询类是问答，留对话听追问；改设置/订阅操作是命令。
        const queries = {
          'get_settings',
          'get_version',
          'list_subscriptions',
          'list_fonts',
          'remote_get',
          'ai_get_config',
          'ai_list_voices',
        };
        if (queries.contains(args['action']?.toString() ?? '')) {
          _turnNeedsDialogue = true;
        } else {
          _turnHasCommand = true;
        }
      case 'library_action':
        if ((args['action']?.toString() ?? '') == 'list_search_history') {
          _turnNeedsDialogue = true;
        } else {
          _turnHasCommand = true;
        }
      default:
        _turnNeedsDialogue = true;
    }
  }

  static const _maxCards = 5;

  /// 搜索预留总数：上屏 5 + 预留 5，失败剔除后从预留补齐。
  static const _reserveCards = 10;
  static const _searchTimeout = Duration(seconds: 14);

  List<Tool> get definitions => [
    Tool.function(
      name: 'search_media',
      description: '仅按具体作品名找播放源，用户要添加/寻找订阅源时禁止调用本工具，应走 find_subscription_sources。先搜用户已添加的全部影视订阅源，先搜用户已添加的全部影视订阅源，全名无命中自动回退核心关键词（去季数/年份/后缀）多轮检索；本地仍无结果时自动去 GitHub 找公开影视订阅源（只找订阅源项目，绝不拿片名去 GitHub 搜影片），校验后只在这些临时订阅源内部检索该作品，不会直接报没有。query 必须是明确片名；用户只有类型/心情/「最新好看的」等模糊需求、没有具体片名时，禁止用类型词调用本工具，先用 find_trending 联网荐热门或先问清偏好。',
      parameters: const {
        'type': 'object',
        'properties': {
          'query': {'type': 'string', 'description': '作品名或关键词'},
        },
        'required': ['query'],
      },
    ),
    Tool.function(
      name: 'play_media',
      description:
          '播放最近一次结果卡片中的一部（按 index 编号，1 起）。用户说「播第X个/就这个」时用。'
          '播放时自动把该片所属影视订阅设为使用中，当前是直播首页时首页自动切到影视首页（联网临时源会先添加该订阅再设为使用中），直播播放器随之释放，不与影视叠播。',
      parameters: const {
        'type': 'object',
        'properties': {
          'index': {'type': 'integer', 'description': '卡片编号（1 起）'},
          'episode': {'type': 'integer', 'description': '可选，第几集（1 起）'},
        },
        'required': ['index'],
      },
    ),
    Tool.function(
      name: 'open_detail',
      description: '打开最近一次结果卡片中一部的详情页（按 index 编号，1 起）。',
      parameters: const {
        'type': 'object',
        'properties': {
          'index': {'type': 'integer', 'description': '卡片编号（1 起）'},
        },
        'required': ['index'],
      },
    ),
    Tool.function(
      name: 'find_trending',
      description:
          '模糊需求专用：用户没给具体片名，只说类型/心情/时效（如「最新有什么好看的综艺」「最近热播的剧」「来部喜剧」）时用。'
          '中文区域先走豆瓣榜单接口（口碑榜/近期热门/热门标签），豆瓣不可用时回退 Tavily/Bing 网络检索；其他区域按当地权威榜单站点与本地语言联网检索（如美国 IMDb/Rotten Tomatoes、日本映画.com）。返回带海报的推荐清单卡片（编号 1 起）展示给用户，等用户选定具体作品后，'
          '再用 pick_recommendation 按编号去找播放源。禁止跳过本步直接在源里搜类型词。用户说换一波/都不喜欢/再来几部时，用相同 category/preference 再次调用本工具，工具会自动排除本次会话已推荐过的，不要复述旧清单。',
      parameters: const {
        'type': 'object',
        'properties': {
          'category': {'type': 'string', 'description': '类别，如 综艺/电影/电视剧/动漫/纪录片'},
          'preference': {'type': 'string', 'description': '可选，用户偏好，如 搞笑/悬疑/适合孩子/国产/欧美'},
        },
        'required': ['category'],
      },
    ),
    Tool.function(
      name: 'pick_recommendation',
      description:
          '用户选定 find_trending 推荐清单中的一部（按 index 编号，1 起，或用户说「就这个/播第二个」）后用：'
          '按该作品名走与 search_media 相同链路：本地全名→核心关键词多轮→仍无结果自动去 GitHub 找公开影视订阅源（不拿片名搜 GitHub），再在临时源内部检索，返回可播放卡片。',
      parameters: const {
        'type': 'object',
        'properties': {
          'index': {'type': 'integer', 'description': '推荐卡片编号（1 起）'},
        },
        'required': ['index'],
      },
    ),
    Tool.function(
      name: 'play_live',
      description:
          '用户想看直播时用（说了频道如 CCTV-5、湖南卫视，或只说看电视/看直播没说频道）。工具内部走完整流程：'
          '先查本地直播订阅，本地源里有该频道就把那个源设为使用中（当前是影视首页时首页自动切到直播首页）并播放该频道；'
          '本地没有直播源、或本地源里没有该频道时，联网寻找直播订阅源（m3u/txt 频道列表），源中没有用户所说频道的直接丢弃，'
          '继续找，目标 5 个、不足 5 个有几个算几个；检测合格的全部添加到订阅，'
          '再把最合适的那个设为使用中、切到直播首页播放对应频道。不要先问用户选线路，不要让用户确认添加。'
          'name 传用户所说的频道名，没说频道时不传。',
      parameters: const {
        'type': 'object',
        'properties': {
          'name': {'type': 'string', 'description': '频道名，用户没说具体频道时不传'},
        },
      },
    ),
    Tool.function(
      name: 'find_live_sources',
      description:
          '订阅管理专用：用户要求添加/寻找直播订阅源（没有要看的具体频道）时用。联网寻找直播订阅源（m3u/txt 频道列表），'
          '目标 5 个、不足 5 个有几个算几个，检测合格的直接全部添加到订阅，不用等用户确认；'
          '不切换当前首页（应用里还没有任何订阅时，第一个自动设为使用中）。用户要看某个频道时改用 play_live，不要用本工具。',
      parameters: const {'type': 'object', 'properties': {}},
    ),
    Tool.function(
      name: 'continue_watching',
      description: '列出最近观看记录（续播），返回卡片，用户选了再 play_media。',
      parameters: const {'type': 'object', 'properties': {}},
    ),
    Tool.function(
      name: 'list_favorites',
      description: '列出收藏的作品，返回卡片，用户选了再 play_media。',
      parameters: const {'type': 'object', 'properties': {}},
    ),
    Tool.function(
      name: 'find_sources_online',
      description:
          '本地源搜不到时去 GitHub 寻找公开影视订阅源（GitHub 只找订阅源，绝不拿作品名去 GitHub 搜影片），校验后只在临时源内部搜索该作品并返回卡片。'
          '找源按协议优先级：hghub-plugin 插件协议（manifest/plugin）> LibreTV 协议（sourceList）'
          '> TVBox 协议（siteList）> CMS 采集接口（cmsApi/cmsList），结果已按此排序；出卡组后只简短问用户选哪个，不介绍片名/源名/源类型。'
          'query 传想看的作品名。候选源只给编号，保存用 save_temp_source。',
      parameters: const {
        'type': 'object',
        'properties': {
          'query': {'type': 'string', 'description': '想看的作品名'},
        },
        'required': ['query'],
      },
    ),
    Tool.function(
      name: 'find_subscription_sources',
      description:
          '订阅管理专用：用户要求添加/寻找影视订阅源（没有具体作品）时用。只在 GitHub 寻找 hghub-plugin 与 LibreTV 协议项目，'
          '按项目最近更新时间排序校验，返回 4-5 条候选，每条来自不同项目、已排除本地已添加的，不用其他协议凑数。'
          '只返回候选源卡片供用户确认，绝不搜索影片、绝不自动添加。确认后用 save_temp_source 按编号添加。',
      parameters: const {'type': 'object', 'properties': {}},
    ),
    Tool.function(
      name: 'save_temp_source',
      description: '把已校验候选源保存为订阅。用户确认后才用；index 保存一条，indexes 一次保存多条（编号均 1 起）。用户说都加/全加时传 indexes 为全部待添加候选编号（见当前屏幕状态），禁止为此重新联网检索。',
      parameters: const {
        'type': 'object',
        'properties': {
          'index': {'type': 'integer', 'description': '候选编号或卡片编号（1 起）'},
          'indexes': {
            'type': 'array',
            'items': {'type': 'integer'},
            'description': '一次保存多个候选编号（1 起）',
          },
        },
      },
    ),
    Tool.function(
      name: 'app_config',
      description:
          '查看或修改应用全部设置、订阅与 AI 自身配置。action: get_settings/get_version/check_update/'
          'set_theme_color/set_font_scale/set_font/list_fonts/set_data_proxy/set_timeout_switch_line/'
          'set_ad_filter/set_auto_update/set_light_version_check/set_left_right_select/set_pre_play_serial/'
          'set_focus_sound/remote_get/remote_set_link/remote_apply/remote_delete/'
          'list_subscriptions/activate_subscription/refresh_subscription/set_source_enabled/set_adult_switch/'
          'add_subscription/delete_subscription/ai_get_config/ai_set_provider/ai_set_model/ai_set_web_search/'
          'ai_list_voices/ai_set_voice。value 传目标值；extra 传第二参数（如源名、开关 on/off）。'
          '删除/远程全量替换等改动类先向用户确认。绝不回传任何 API Key。',
      parameters: const {
        'type': 'object',
        'properties': {
          'action': {'type': 'string', 'description': '动作名'},
          'value': {'type': 'string', 'description': '目标值：名称/链接/倍数/秒数/on/off 等'},
          'extra': {'type': 'string', 'description': '第二参数：如源名称、订阅名称、on/off'},
        },
        'required': ['action'],
      },
    ),
    Tool.function(
      name: 'playback_control',
      description:
          '控制当前正在播放的内容（影视或直播）。action: get_context/pause/resume/toggle/seek_forward/'
          'seek_backward/seek_to/set_speed/next_episode/previous_episode/go_episode/switch_server/'
          'set_volume/next_channel/previous_channel/switch_channel。seconds/speed/episode/volume 按需传，'
          'value 传线路名或频道名。没有正在播放时如实报错。',
      parameters: const {
        'type': 'object',
        'properties': {
          'action': {'type': 'string'},
          'value': {'type': 'string'},
          'seconds': {'type': 'integer'},
          'speed': {'type': 'number'},
          'episode': {'type': 'integer'},
          'volume': {'type': 'number'},
        },
        'required': ['action'],
      },
    ),
    Tool.function(
      name: 'library_action',
      description:
          '收藏/观看历史/搜索历史操作。action: favorite_current/favorite_card/unfavorite_card/'
          'delete_history_card/clear_history/list_search_history/delete_search_history/clear_search_history。'
          'card 类按最近卡片编号 index（1 起）；清空类先确认。',
      parameters: const {
        'type': 'object',
        'properties': {
          'action': {'type': 'string'},
          'index': {'type': 'integer'},
          'value': {'type': 'string'},
        },
        'required': ['action'],
      },
    ),
    Tool.function(
      name: 'live_guide',
      description: '直播节目单与频道分组：返回当前频道、分组频道列表与 EPG 节目单（订阅自带才有）。用户问现在播什么、有哪些台时用。',
      parameters: const {'type': 'object', 'properties': {}},
    ),
    Tool.function(
      name: 'open_page',
      description:
          '打开应用页面。page: settings/subscriptions/ai_settings/remote/favorites/history/live_home/vod_home。'
          '用户说打开设置/订阅管理/模型配置/收藏/历史/回直播/回影视时用。',
      parameters: const {
        'type': 'object',
        'properties': {
          'page': {'type': 'string'},
        },
        'required': ['page'],
      },
    ),
  ];

  Future<Map<String, dynamic>> execute(
    BuildContext ctx,
    String name,
    Map<String, dynamic> args, {
    void Function(List<AiResultItem>)? onResults,
    void Function(String)? onStatus,
  }) async {
    // 对话页挂在 Navigator 之上的自有 Overlay 里，它的 context
    // 没有 Navigator 祖先：点卡片直接传对话页 context 进来时，
    // 播放/详情/直播/打开页面里的 Navigator.of(ctx) 会抛错，
    // 被当成「这个源打开失败」剔除——源其实能播。语音路径
    // 传的本来就是根 Navigator context，所以只有点卡失败。
    // 工具层统一换根 Navigator context，两个入口同路。
    final rootContext = AppToast.navigatorKey.currentContext;
    final effectiveCtx = rootContext != null && rootContext.mounted ? rootContext : ctx;
    // 直播播放中 AI 一调用播放（继续播放/换台/切线路，或播
    // 影视/直播频道），对话立即缩回悬浮状态露出画面，不等
    // 播报结束的 _afterTurn 条件缩回——那条会被回复提问、
    // 卡片在场、同轮找片等条件挡住，视频已经在播、对话还
    // 全屏盖着。执行前先记下是不是直播在播：播影视后播放
    // 上下文会换成影视页，执行完再看就分不清了。
    final wasLivePlaying = AiPlaybackBus.context?.kind == 'live';
    final result = await _executeInner(effectiveCtx, name, args, onResults: onResults, onStatus: onStatus);
    _recordTurnTool(name, args, result);
    if (result['ok'] == true && _startedPlayback(name, args, result, wasLivePlaying: wasLivePlaying)) {
      AiAssistantOverlay.instance.closeConversation();
    }
    return result;
  }

  /// 本次工具调用是否已经让视频播起来（该缩回悬浮露出画面）：
  /// 播影视卡、播直播频道成功即算；直播播放中的继续播放/
  /// 换台/切线路同理。暂停、查询、没找到频道不算，对话保留。
  /// play_media/play_live 内部本就缩回，这里在入口再兜一层，
  /// 所有播放路径口径一致、不靠各分支自觉。
  bool _startedPlayback(String name, Map<String, dynamic> args, Map<String, dynamic> result, {required bool wasLivePlaying}) {
    switch (name) {
      case 'play_media':
        return true;
      case 'play_live':
      case 'find_live_streams':
      case 'play_live_channel':
      case 'play_live_stream':
        return result['playing'] != null;
      case 'playback_control':
        if (!wasLivePlaying) return false;
        final action = args['action']?.toString() ?? '';
        if (action == 'toggle') return result['isPlaying'] == true;
        return const {'resume', 'play', 'switch_channel', 'next_channel', 'previous_channel', 'switch_server'}.contains(action);
      default:
        return false;
    }
  }

  Future<Map<String, dynamic>> _executeInner(
    BuildContext ctx,
    String name,
    Map<String, dynamic> args, {
    void Function(List<AiResultItem>)? onResults,
    void Function(String)? onStatus,
  }) async {
    onResults ??= (_) {};
    onStatus ??= (_) {};
    if (!ctx.mounted) return {'ok': false, 'error': '页面已关闭'};
    // 执行前锁定本次尝试的卡片对象。失败剔除后编号会前移，
    // catch 里再按编号取卡可能误伤下一张，不能那样恢复。
    final attemptedToolCard = name == 'play_media' || name == 'open_detail' ? _cardAt(args) : null;
    try {
      switch (name) {
        case 'search_media':
          return await _searchMedia(args['query']?.toString() ?? '', onResults, onStatus);
        case 'play_media':
          return await _playMedia(ctx, args, onResults, onStatus);
        case 'open_detail':
          return _openDetail(ctx, args, onResults);
        case 'find_trending':
          return await _findTrending(args, onResults, onStatus);
        case 'pick_recommendation':
          return await _pickRecommendation(args, onResults, onStatus);
        case 'play_live':
        // 旧名兼容同一会话的历史调用：语义统一为新直播流程
        // （本地查频道→联网找源添加→设使用中切首页播放）。
        case 'find_live_streams':
        case 'play_live_channel':
          return await _playLive(ctx, args['name']?.toString() ?? '', onStatus);
        case 'play_live_stream':
          final card = _cardAt(args);
          return await _playLive(ctx, card?.title ?? args['name']?.toString() ?? '', onStatus);
        case 'find_live_sources':
          return await _findLiveSources(onStatus);
        case 'continue_watching':
          return await _continueWatching(onResults, onStatus);
        case 'list_favorites':
          return await _listFavorites(onResults, onStatus);
        case 'find_sources_online':
          return await _findSourcesOnline(args['query']?.toString() ?? '', onResults, onStatus);
        case 'find_subscription_sources':
          return await _findSubscriptionSources(args, onResults, onStatus);
        case 'save_temp_source':
          return await _saveTempSource(args, onResults, onStatus);
        case 'app_config':
          return await _appConfig(ctx, args['action']?.toString() ?? '', args['value'], onStatus, extra: args['extra']);
        case 'playback_control':
          return await _playbackControl(args);
        case 'library_action':
          return await _libraryAction(args, onResults);
        case 'live_guide':
          return await AiPlaybackBus.dispatch('live_guide', args);
        case 'open_page':
          return await _openPage(ctx, args['page']?.toString() ?? '');
        default:
          return {'ok': false, 'error': '未知工具: $name'};
      }
    } catch (e) {
      LogUtil.v('AI 工具 $name 执行失败: $e');
      // 报「执行失败，请稍后重试」时，本次退场的卡片组重新
      // 自动上屏（点卡/语音都经 onResults 回 UI，退场动画
      // 未结束时 UI 排队入场）。若失败的是明确尝试的播放源，
      // 先剔除该源，只恢复剩余卡片，不能原样上屏让用户再点。
      final recovery = _reshowArmedResults(onResults, failedCard: attemptedToolCard);
      return {
        'ok': false,
        'error': recovery.dropped
            ? recovery.remaining > 0
                  ? '执行失败，已剔除无法播放的源，剩余 ${recovery.remaining} 个卡片已重新上屏'
                  : '执行失败，已剔除无法播放的源'
            : recovery.reshown
            ? '执行失败，请稍后重试，卡片已重新上屏'
            : '执行失败，请稍后重试',
        if (recovery.dropped) 'remaining': recovery.remaining,
        if (recovery.dropped && recovery.remaining > 0)
          'message': '无法播放的源已剔除，剩余播放源已重新上屏。只简短让用户选另一个（说编号或点卡片），不要逐个介绍。'
        else if (recovery.reshown)
          'message': '卡片组已重新上屏。只简短告诉用户执行失败、可重试或选另一张，不要重新搜索，不要逐个介绍。',
      };
    }
  }

  // ---- 搜索 ----

  /// 纯类型/泛称词：拿它当片名搜源只会搜出一堆无关结果。
  /// 模糊需求必须先 find_trending 荐热门或问清偏好，工具层硬拦兜底，
  /// 不只靠提示词自觉。
  static const _genericQueries = {
    '综艺',
    '电影',
    '电视剧',
    '电视',
    '剧',
    '动漫',
    '动画',
    '纪录片',
    '喜剧',
    '爱情片',
    '动作片',
    '恐怖片',
    '科幻片',
    '悬疑片',
    '好看的',
    '好看',
    '热门',
    '最新',
    '最近',
    '随便',
    '推荐',
    '有什么好看的',
    '最新综艺',
    '热门综艺',
    '热门电影',
    '热门电视剧',
    '热播剧',
    '新剧',
    '新电影',
  };

  static bool _isGenericQuery(String q) =>
      _genericQueries.contains(q) ||
      RegExp(r'^(最新|最近|热门|好看的?|有什么)?(的)?(综艺|电影|电视剧|动漫|纪录片|喜剧|剧)(推荐|吗|呢)?$').hasMatch(q) ||
      // 「最新有什么好看的综艺」这类整句模糊需求同样拦下。
      RegExp(r'^(最新|最近|热门|热播|有什么|哪些|推荐|随便|好看的)').hasMatch(q);

  Map<String, dynamic> get _genericQueryError => {
    'ok': false,
    'error': '需求还不明确：这只是类型、不是具体作品名。不要在源里搜类型词；先用 find_trending 联网检索近期热门作品展示清单，等用户选定具体作品后再找播放源；或先问用户偏好。',
  };

  Future<Map<String, dynamic>> _searchMedia(
    String query,
    void Function(List<AiResultItem>) onResults,
    void Function(String) onStatus,
  ) async {
    final q = query.trim();
    if (q.isEmpty) return {'ok': false, 'error': '搜索词为空'};
    if (_isGenericQuery(q)) return _genericQueryError;
    // subscriptionUrl 传空串 = 全部订阅（allSources 语义：非空才按订阅过滤），
    // 且已沿用源开关与成人源过滤（成人/未确认源在开关关闭时隐藏）。
    final sources = PluginStore.allSources(subscriptionUrl: '');
    final variants = _queryVariants(q);
    if (sources.isNotEmpty) {
      onStatus('正在 ${sources.length} 个本地源里搜索「$q」…');
      final local = await _searchSourcesWithFallback(sources, variants, onStatus: onStatus);
      if (local.hits.isNotEmpty) {
        // 本地有命中就直接出卡：超过 10 组优先取前 10 组
        // （上屏 5 + 预留 5），不足 10 组有几组算几组全部
        // 进卡组，不联网补足到 10。
        final localHits = [
          for (final hit in local.hits) (session: hit.session, item: hit.item, tempSourceUrl: hit.tempSourceUrl, sourceKind: 'local'),
        ];
        final cards = _toCards(localHits, query: q, queries: variants);
        _setResults(cards, onResults);
        // 上屏只显示前 5 个，其余进预留池；回传模型的 count/清单
        // 只算上屏的，预留的不进编号指代。
        final shown = lastResults;
        onStatus(
          _reserveResults.isEmpty ? '找到 ${cards.length} 条，上屏 ${shown.length} 个' : '找到 ${cards.length} 条，上屏 ${shown.length} 个，其余预留补齐',
        );
        return {
          'ok': true,
          'count': shown.length,
          'reserveCount': _reserveResults.length,
          'searchedQueries': local.attempted,
          'matchedQuery': local.matchedQuery,
          'results': shown.map((e) => e.toToolJson()).toList(),
          'message': local.matchedQuery == q
              ? '本地源找到 ${shown.length} 条，已出卡组。只简短问用户选哪个（说编号或点卡片），不要念任何一张的片名/源名，不要逐个介绍。'
              : '全名本地无命中，已自动回退核心关键词找到 ${shown.length} 条，已出卡组。只简短问用户选哪个，可带一句可能含其他季/版本；不要念任何一张的片名/源名，不要逐个介绍。',
        };
      }
    }
    // 本地全名+核心关键词多轮仍无结果：工具层自动联网找源，
    // 不把「要不要联网」甩回给模型/用户，更不直接报没有。
    if (!config.webSearchEnabled) {
      _setResults([], onResults);
      return {
        'ok': true,
        'count': 0,
        'searchedQueries': variants,
        'message': '本地源按 ${variants.join(' / ')} 都没搜到，联网找源已关闭。明确告诉用户去 AI 设置打开联网找源后可自动去 GitHub 找公开影视订阅源、再在源里搜这部片，不要只说没有。',
      };
    }
    onStatus('本地没搜到，正在 GitHub 寻找公开影视订阅源…');
    final online = await _findSourcesOnline(q, onResults, onStatus);
    return {
      ...online,
      'searchedQueries': variants,
      if ((online['count'] as int? ?? 0) == 0)
        'message': '本地已按 ${variants.join(' / ')} 多轮检索、联网也已按协议优先级找源校验并在临时源多轮检索，仍没命中「$q」。如实说明已尝试的链路，建议用户核对片名或换一部，不要只说没有。',
    };
  }

  /// 搜索词回退链：全名 → 去季数/年份/版本后缀的核心名 → 去副标题。
  /// 如「现在就出发 第4季」→「现在就出发」；源站常只收录系列名，
  /// 拿全名搜必然落空，必须自动缩词多轮检索。
  static List<String> _queryVariants(String query) {
    final variants = <String>[];
    void add(String v) {
      final t = v.replaceAll(RegExp(r'\s+'), ' ').trim().replaceAll(RegExp(r'^[《「『“"]+|[》」』”"]+$'), '').trim();
      if (t.length >= 2 && !_isGenericQuery(t) && !variants.contains(t)) variants.add(t);
    }

    add(query);
    var core = query.trim();
    // 去括号内年份/说明、尾部年份。
    core = core.replaceAll(RegExp(r'[（(][^）)]*[）)]'), ' ');
    core = core.replaceAll(RegExp(r'\s*(?:19|20)\d{2}\s*(?:年)?\s*$'), '');
    // 去季数：中文数字/阿拉伯数字/英文 Season/Sxx。
    core = core.replaceAll(RegExp(r'\s*第\s*[0-9一二三四五六七八九十百]+\s*[季部期]\s*$'), '');
    core = core.replaceAll(RegExp(r'\s*(?:season\s*\d+|s\d{1,2})\s*$', caseSensitive: false), '');
    // 去常见版本后缀。
    core = core.replaceAll(RegExp(r'\s*(?:完整版|高清版|修复版|导演剪辑版|特别篇|特别版|番外篇|全集|更新至.*|完结)\s*$'), '');
    add(core);
    // 去副标题：冒号/破折号后多为副标题，核心名在前段。
    final head = core.split(RegExp(r'[:：\-—–]')).first;
    add(head);
    // 末轮再剥一次季数（副标题后带季数等组合形态）。
    add(head.replaceAll(RegExp(r'\s*第\s*[0-9一二三四五六七八九十百]+\s*[季部期]\s*$'), ''));
    return variants.take(4).toList();
  }

  static String _normalizeTitle(String s) => s.toLowerCase().replaceAll(RegExp(r'[\s《》「」『』“”"·:：\-—–_.,，。!！?？]'), '');

  /// 命中是否与任一搜索词相关：源站模糊搜索会塞无关条目，
  /// 无关命中不能算找到、更不能挡住缩词回退与联网兜底。
  static bool _isRelevantTitle(String title, List<String> queries) {
    final t = _normalizeTitle(title);
    if (t.length < 2) return false;
    for (final q in queries) {
      final n = _normalizeTitle(q);
      if (n.length >= 2 && (t.contains(n) || n.contains(t))) return true;
    }
    return false;
  }

  /// 标题与搜索词的接近度：精确同名 0、包含搜索词 1、
  /// 被搜索词包含 2、其余 3，越小越靠前。
  static int _titleScore(String title, List<String> queries) {
    final t = _normalizeTitle(title);
    var best = 3;
    for (final q in queries) {
      final n = _normalizeTitle(q);
      if (n.isEmpty) continue;
      if (t == n) return 0;
      if (t.contains(n)) best = best > 1 ? 1 : best;
      if (n.contains(t) && t.length >= 2) best = best > 2 ? 2 : best;
    }
    return best;
  }

  /// 多源拼凑检索：源按传入顺序（本地订阅顺序/联网候选协议
  /// 优先级顺序）6 并发查，单源内按回退链全名→核心词多轮。
  /// 一直查到凑满 10 个返回相关结果的不同播放源、或全部源
  /// 查完为止，再出卡（上屏显示前 5，失败剔除后从预留补齐）；
  /// 不设源数量上限截断——只查前 N 个源时，前 N 个里只有
  /// 5 个命中就拼到 5 个出卡，后面的源根本没查。不足 10 个
  /// 有几组算几组全部进卡组，不联网补足。预留池每源只出
  /// 最相关的一条，10 组就是 10 个不同播放源，不拿同一源的
  /// 第二条充数。无关命中不算返回结果（不占名额）。
  Future<
    ({
      List<({VodSourceSession session, VodItem item, String? tempSourceUrl, String sourceKind})> hits,
      String matchedQuery,
      List<String> attempted,
    })
  >
  _searchSourcesWithFallback(
    List<PluginSourceInfo> sources,
    List<String> variants, {
    Map<String, String> tempUrlBySourceId = const {},
    Map<String, String> tempKindBySourceId = const {},
    void Function(String)? onStatus,
  }) async {
    // 同一源出现在多个订阅时只查排最前的那份，不重复占名额。
    final seenIds = <String>{};
    final queue = [
      for (final info in sources)
        if (seenIds.add(info.id)) info,
    ];
    final attempted = <String>{};
    final returning =
        <({int order, VodSourceSession session, List<VodItem> items, String matchedQuery, String? tempSourceUrl, String sourceKind})>[];

    Future<void> searchOne(int order, PluginSourceInfo info) async {
      VodSourceSession? session;
      try {
        session = await VodSourceSession.open(info).timeout(_searchTimeout);
        if (!session.hasSearch) {
          session.dispose();
          return;
        }
        for (final variant in variants) {
          attempted.add(variant);
          final page = await session.search(variant).timeout(_searchTimeout);
          final seenItemIds = <String>{};
          final relevant = [
            for (final item in page.items)
              if (item.id.isNotEmpty && item.title.isNotEmpty && _isRelevantTitle(item.title, variants) && seenItemIds.add(item.id)) item,
          ];
          if (relevant.isEmpty) continue;
          // 源内按标题接近度排，同档保持源站返回顺序。
          final ranked = [for (var i = 0; i < relevant.length; i++) (index: i, item: relevant[i])]
            ..sort((a, b) {
              final byScore = _titleScore(a.item.title, variants).compareTo(_titleScore(b.item.title, variants));
              return byScore != 0 ? byScore : a.index.compareTo(b.index);
            });
          returning.add((
            order: order,
            session: session,
            items: [for (final e in ranked.take(_reserveCards)) e.item],
            matchedQuery: variant,
            tempSourceUrl: tempUrlBySourceId[info.id],
            sourceKind: tempKindBySourceId[info.id] ?? '',
          ));
          onStatus?.call(returning.length < _reserveCards ? '已从 ${returning.length} 个源拼到结果，继续找其他源…' : '已从 ${returning.length} 个源拼到结果');
          return;
        }
        session.dispose();
      } catch (e) {
        LogUtil.v('AI 搜索源 ${info.name} 失败: $e');
        session?.dispose();
      }
    }

    var cursor = 0;
    Future<void> worker() async {
      while (cursor < queue.length && returning.length < _reserveCards) {
        final order = cursor++;
        await searchOne(order, queue[order]);
      }
    }

    await Future.wait([for (var i = 0; i < 6 && i < queue.length; i++) worker()]);

    // 按源顺序取前 10 个有结果的源；在途检索多返回的源释放会话。
    returning.sort((a, b) => a.order.compareTo(b.order));
    final selected = returning.take(_reserveCards).toList();
    for (final extra in returning.skip(_reserveCards)) {
      extra.session.dispose();
    }
    // 每源只出最相关的一条：拼的是 10 个不同播放源，
    // 同一源的其余结果不进预留池充数。
    final hits = <({VodSourceSession session, VodItem item, String? tempSourceUrl, String sourceKind})>[
      for (final source in selected)
        (session: source.session, item: source.items.first, tempSourceUrl: source.tempSourceUrl, sourceKind: source.sourceKind),
    ];
    return (
      hits: hits,
      matchedQuery: selected.isEmpty
          ? ''
          : selected.any((e) => e.matchedQuery == variants.first)
          ? variants.first
          : selected.first.matchedQuery,
      attempted: [
        for (final variant in variants)
          if (attempted.contains(variant)) variant,
      ],
    );
  }

  /// 命中转卡片：标题与搜索词越接近越靠前，同名同源去重，截前 10
  /// （上屏 5 + 预留 5，见 [_reserveResults]）。
  /// 未入选命中的会话释放，避免运行时泄漏。
  List<AiResultItem> _toCards(
    List<({VodSourceSession session, VodItem item, String? tempSourceUrl, String sourceKind})> hits, {
    required String query,
    List<String>? queries,
  }) {
    final allQueries = queries ?? [query];

    // 标题接近度优先，同档按源协议优先级（插件 > 源列表 > 站点
    // 配置 > 采集），再同档保持多源拼凑的入选顺序。
    final ranked = [for (var i = 0; i < hits.length; i++) (index: i, hit: hits[i])]
      ..sort((a, b) {
        final byScore = _titleScore(a.hit.item.title, allQueries).compareTo(_titleScore(b.hit.item.title, allQueries));
        if (byScore != 0) return byScore;
        final byPriority = _sourcePriority(a.hit.sourceKind).compareTo(_sourcePriority(b.hit.sourceKind));
        return byPriority != 0 ? byPriority : a.index.compareTo(b.index);
      });
    final sorted = [for (final e in ranked) e.hit];
    final seen = <String>{};
    final cards = <AiResultItem>[];
    final usedSessions = <VodSourceSession>{};
    for (final hit in sorted) {
      if (cards.length >= _reserveCards) break;
      if (!seen.add('${hit.session.info.id}|${hit.item.id}')) continue;
      usedSessions.add(hit.session);
      cards.add(
        AiResultItem(
          index: cards.length + 1,
          title: hit.item.title,
          subtitle: [
            if (hit.item.year > 0) '${hit.item.year}',
            if (hit.item.badge.isNotEmpty) hit.item.badge,
            if (hit.item.subtitle.isNotEmpty) hit.item.subtitle,
          ].join(' · '),
          cover: hit.item.cover,
          sourceName: hit.session.name,
          session: hit.session,
          item: hit.item,
          tempSourceUrl: hit.tempSourceUrl,
          // 本地命中记下所属订阅，播放时设为使用中切影视首页；
          // 临时源未入库，播放时先添加该订阅再激活。
          subscriptionUrl: hit.tempSourceUrl == null ? PluginStore.lookupSource(hit.session.info.id)?.subscriptionUrl ?? '' : '',
          sourceKind: hit.sourceKind,
        ),
      );
    }
    for (final hit in hits) {
      if (!usedSessions.contains(hit.session)) hit.session.dispose();
    }
    return cards;
  }

  void _setResults(List<AiResultItem> cards, void Function(List<AiResultItem>) onResults, {bool keepReserve = false}) {
    final oldReserve = _reserveResults;
    // 新一组卡片分配新组号；恢复旧清单（同一批卡片）沿用原
    // 组号，已退场的组号会被 UI 拒绝重复上屏。
    if (cards.isNotEmpty && cards.any((e) => e.groupId == 0)) {
      final groupId = ++_resultGroupSeq;
      for (final card in cards) {
        card.groupId = groupId;
      }
    }
    // 已产生新一组结果（或结果已清空）：旧组的失败恢复登记
    // 失效，之后执行失败不再把旧组推回来。
    if (cards.isEmpty || cards.first.groupId != _reshowOnFailureGroupId) {
      disarmReshowOnFailure();
    }
    // 影视搜索结果是预留池：上屏只显示前 5 个，其余留作失败
    // 剔除后的补齐（_dropFailedCard 传 keepReserve 沿用旧池，
    // 不在这里重切）。推荐/订阅/收藏等非搜索卡组原样上屏。
    final List<AiResultItem> shown;
    if (keepReserve) {
      shown = cards;
    } else if (cards.length > _maxCards && cards.every((e) => e.kind == AiResultKind.media)) {
      shown = cards.take(_maxCards).toList();
      _reserveResults = cards.skip(_maxCards).take(_reserveCards - _maxCards).toList();
    } else {
      shown = cards;
      _reserveResults = [];
    }
    // 旧卡片会话释放所有者引用；详情/播放页借用的引用不受影响。
    // 预留池里的会话要留着补齐，不能跟着旧上屏卡一起释放。
    final kept = [...shown, ..._reserveResults].map((e) => e.session).whereType<VodSourceSession>().toSet();
    for (final old in [...lastResults, ...oldReserve]) {
      final session = old.session;
      if (session != null && !kept.contains(session)) session.dispose();
    }
    lastResults = shown;
    onResults(shown);
  }

  /// 按 1 起编号取卡片（内部下标转换只在这里）。
  AiResultItem? _cardAt(Map<String, dynamic> args) {
    final index = (args['index'] as num?)?.toInt() ?? int.tryParse('${args['index'] ?? ''}');
    if (index == null || index < 1 || index > lastResults.length) return null;
    return lastResults[index - 1];
  }

  // ---- 播放 / 详情 ----

  /// 播放源打开失败：剔除失败的源，从预留池补一张凑满 5 个，
  /// 重新编号、换新组号重新上屏（旧组已随点击/继续对话退场
  /// 登记，不能原样复活；新组号是新一轮展示）。预留池用尽后
  /// 随失败逐张减少，剩余为空时只清掉结果。
  /// 返回剩余卡片数。
  int _dropFailedCard(AiResultItem failed, void Function(List<AiResultItem>) onResults) {
    final remaining = [
      for (final c in lastResults)
        if (!identical(c, failed)) c,
    ];
    // 从预留池按顺序补齐到 5 个：全部上屏源都失败时，后面的
    // 预留源依次顶上，直到预留池也用尽才逐张减少。
    while (remaining.length < _maxCards && _reserveResults.isNotEmpty) {
      remaining.add(_reserveResults.removeAt(0));
    }
    if (remaining.isEmpty) {
      final session = failed.session;
      lastResults = [];
      _reserveResults = [];
      session?.dispose();
      return 0;
    }
    for (var i = 0; i < remaining.length; i++) {
      remaining[i].index = i + 1;
      remaining[i].groupId = _resultGroupSeq + 1;
    }
    _resultGroupSeq++;
    _setResults(remaining, onResults, keepReserve: true);
    return remaining.length;
  }

  Future<Map<String, dynamic>> _playMedia(
    BuildContext ctx,
    Map<String, dynamic> args,
    void Function(List<AiResultItem>) onResults,
    void Function(String) onStatus,
  ) async {
    final card = _cardAt(args);
    if (card == null) return {'ok': false, 'error': '没有这个编号的卡片，先搜索或列出记录'};
    // 编号指向旧直播卡时按频道名走直播流程（用户说「播第X个」不分种类）。
    if (card.isLive) return _playLive(ctx, card.title, onStatus);
    // 推荐卡还没找播放源：先按片名找源出可播放卡片，不能直接播。
    if (card.isRecommendation) {
      return {'ok': false, 'error': '这是热门推荐卡，还没找播放源。用户选定后用 pick_recommendation 按编号找源，再播找到的卡片'};
    }
    final session = card.session;
    final item = card.item;
    // 打开失败不让卡组消失：剔除这个源，剩余的重新上屏让
    // 用户换一个；只剩它一个时剔除后无卡可上，如实报错。
    Map<String, dynamic> fail(String error) {
      final left = _dropFailedCard(card, onResults);
      return {
        'ok': false,
        'error': left > 0 ? '$error，已剔除该源，剩余 $left 个已重新上屏' : error,
        'remaining': left,
        if (left > 0) 'message': '剩余播放源已重新上屏。只简短让用户选另一个（说编号或点卡片），不要逐个介绍。',
      };
    }

    if (session == null || item == null) return fail('这张卡片已失效');
    onStatus('正在打开「${card.title}」…');
    final VodDetail detail;
    try {
      detail = await session.detail(item.id).timeout(const Duration(seconds: 30));
    } catch (e) {
      LogUtil.v('AI 打开播放源失败 ${card.sourceName}「${card.title}」: $e');
      return fail('「${card.title}」这个源打开失败');
    }
    // 详情拿到后到播放页推进路由栈之间的任何异常，都属于这个源
    // 打开失败：走 fail 剔除该源并恢复剩余卡片，不能冒泡到通用
    // 「执行失败」后把无法播放的卡原样重新上屏。
    try {
      final playlistIndex = detail.playlists.indexWhere((p) => p.episodes.any((e) => !e.locked));
      if (playlistIndex < 0) return fail('「${card.title}」暂无可播放的集');
      final playlist = detail.playlists[playlistIndex];
      var episodeIndex = playlist.episodes.indexWhere((e) => !e.locked);
      Duration? resume;
      final wanted = (args['episode'] as num?)?.toInt();
      if (wanted != null && wanted >= 1 && wanted <= playlist.episodes.length && !playlist.episodes[wanted - 1].locked) {
        episodeIndex = wanted - 1;
      } else {
        // 没指定集时按续播记录定位（同线路、同集、未看完）。
        final history = PlaybackHistory.forMedia(session.info.id, detail.id);
        if (history != null && history.isResumable && history.playlistId == playlist.id) {
          final idx = playlist.episodes.indexWhere((e) => e.id == history.episodeId && !e.locked);
          if (idx >= 0) {
            episodeIndex = idx;
            resume = Duration(seconds: history.positionSec);
          }
        }
      }
      if (!ctx.mounted) return {'ok': false, 'error': '页面已关闭'};
      final title = detail.title.isEmpty ? card.title : detail.title;
      final coverRef = detail.cover.isNotEmpty
          ? VodImageRef(url: detail.cover, headers: detail.coverHeaders, transform: detail.coverTransform)
          : item.coverRef;
      // 播放影视先把该片所属订阅设为使用中：当前是直播首页
      // 时首页随之切到影视首页，直播页销毁、直播播放器释放，
      // 不与影视播放器同时存在；返回也落到影视首页。
      final wasVodHome = PluginStore.isVodActive;
      var subscriptionUrl = card.subscriptionUrl;
      if (subscriptionUrl.isEmpty) {
        subscriptionUrl = PluginStore.lookupSource(session.info.id)?.subscriptionUrl ?? '';
      }
      final tempUrl = card.tempSourceUrl ?? '';
      if (subscriptionUrl.isEmpty && tempUrl.isNotEmpty) {
        // 联网临时源还没入库：先添加该订阅才能设为使用中、
        // 切影视首页。添加失败不挡播放，直播互斥挂起兜底。
        try {
          final added = await PluginStore.tryAddVodSubscription(tempUrl);
          if (added >= 0) {
            subscriptionUrl = tempUrl;
            PluginStore.subscriptionsVersion.value++;
          }
        } catch (e) {
          LogUtil.v('AI 播放前添加临时订阅失败 $tempUrl: $e');
        }
      }
      if (subscriptionUrl.isNotEmpty && !(PluginStore.isVodActive && PluginStore.activeVodUrl == subscriptionUrl)) {
        await PluginStore.activateVod(subscriptionUrl);
      }
      // 首页切影视后直播页将销毁；推播放页前先挂起并等直播
      // 控制器释放完成，严格互斥，不靠销毁的异步释放兜底。
      await AiPlaybackBus.suspendLiveHome();
      if (!ctx.mounted) return {'ok': false, 'error': '页面已关闭'};
      // 不 await push：播放页生命周期不该堵住工具循环。
      unawaited(
        Navigator.of(ctx).push(
          VodPageRoute(
            builder: (_) => VodPlayerPage(
              session: session,
              subscriptionUrl: subscriptionUrl,
              title: title,
              episodes: playlist.episodes,
              initialIndex: episodeIndex,
              startPosition: resume,
              historyContext: PlaybackHistoryContext(
                sourceId: session.info.id,
                sourceName: session.name,
                mediaId: detail.id,
                playlistId: playlist.id,
                title: title,
                cover: coverRef.url,
                coverHeaders: coverRef.headers,
                coverTransform: coverRef.transform,
              ),
              resolve: (index, serverId, {refresh = false}) => session.resolvePlayback(
                mediaId: detail.id,
                episodeId: playlist.episodes[index].id,
                playlistId: playlist.id,
                serverId: serverId,
                reason: refresh ? 'refresh' : 'play',
              ),
            ),
          ),
        ),
      );
      // 播放页已推进路由栈：结束对话缩成小悬浮按钮露出画面。
      // 缩回失败不代表播放源失败，不能因此剔除已打开的源。
      try {
        AiAssistantOverlay.instance.closeConversation();
      } catch (e) {
        LogUtil.v('AI 打开播放后缩回对话失败: $e');
      }
      return {
        'ok': true,
        'playing': title,
        'episode': playlist.episodes[episodeIndex].label,
        if (resume != null) 'resumedAtSec': resume.inSeconds,
        'subscriptionActivated': subscriptionUrl.isNotEmpty,
        'switchedHome': !wasVodHome && subscriptionUrl.isNotEmpty,
        if (!wasVodHome && subscriptionUrl.isNotEmpty) 'message': '已把该片所属影视订阅设为使用中，首页已切到影视，正在播放「$title」。一句话告诉用户即可',
      };
    } catch (e) {
      LogUtil.v('AI 打开播放源失败 ${card.sourceName}「${card.title}」: $e');
      return fail('「${card.title}」这个源打开失败');
    }
  }

  Map<String, dynamic> _openDetail(BuildContext ctx, Map<String, dynamic> args, void Function(List<AiResultItem>) onResults) {
    final card = _cardAt(args);
    if (card == null) return {'ok': false, 'error': '没有这个编号的卡片，先搜索或列出记录'};
    if (card.isLive) return {'ok': false, 'error': '直播频道没有详情页，用 play_live 按频道名播放'};
    if (card.isRecommendation) return {'ok': false, 'error': '这是热门推荐卡，还没找播放源。先用 pick_recommendation 按编号找源'};

    Map<String, dynamic> fail(String error) {
      final left = _dropFailedCard(card, onResults);
      return {
        'ok': false,
        'error': left > 0 ? '$error，已剔除该源，剩余 $left 个已重新上屏' : error,
        'remaining': left,
        if (left > 0) 'message': '剩余播放源已重新上屏。只简短让用户选另一个（说编号或点卡片），不要逐个介绍。',
      };
    }

    final session = card.session;
    final item = card.item;
    if (session == null || item == null) return fail('这张卡片已失效');
    if (!ctx.mounted) return {'ok': false, 'error': '页面已关闭'};
    try {
      unawaited(
        Navigator.of(ctx).push(
          VodPageRoute(
            builder: (_) => VodDetailPage(session: session, item: item),
          ),
        ),
      );
    } catch (e) {
      LogUtil.v('AI 打开详情失败 ${card.sourceName}「${card.title}」: $e');
      return fail('「${card.title}」这个源打开失败');
    }
    try {
      AiAssistantOverlay.instance.closeConversation();
    } catch (e) {
      LogUtil.v('AI 打开详情后缩回对话失败: $e');
    }
    return {'ok': true, 'opened': card.title};
  }

  // ---- 热门推荐（模糊需求先荐后找） ----

  /// 模糊需求第一步：中文区域先走豆瓣榜单接口（口碑榜/近期热门/
  /// 热门标签），不可用回退 Tavily（优先）/Bing（免费）网络检索；
  /// 其他区域按当地榜单联网检索。抽作品名出推荐清单，等用户选定
  /// 再找播放源。作品名只从榜单/检索结果里抽，LLM 不编造清单。
  Future<Map<String, dynamic>> _findTrending(
    Map<String, dynamic> args,
    void Function(List<AiResultItem>) onResults,
    void Function(String) onStatus,
  ) async {
    final category = (args['category']?.toString() ?? '').trim();
    final preference = (args['preference']?.toString() ?? '').trim();
    if (category.isEmpty) return {'ok': false, 'error': '类别为空，先问用户想看什么类型'};
    if (!config.webSearchEnabled) {
      return {'ok': false, 'error': '联网检索已在 AI 设置里关闭。先问用户偏好或具体片名，不要直接在源里搜类型词'};
    }
    final now = DateTime.now();
    // 全球化：按设备区域（系统 locale 国家/语言）选当地权威榜单站点
    // 与本地语言检索词——中国豆瓣/猫眼、美国 IMDb/Rotten Tomatoes、
    // 日本映画.com……未映射区域用本地语言+通用榜单。关键词带
    // 年月日时效+区域，避免旧榜单/其他地区榜单冒充本地「最新」。
    // site: 限定检索词 + Tavily include_domains/country + Bing 区域
    // 区域参数多重保险，检索结果收敛到用户所在地区。
    final profile = _TrendingRegion.current();
    final web = AiWebSearch(tavilyKey: config.tavilyKey);
    // 中文区域推荐先走豆瓣榜单接口（口碑榜→近期热门→热门标签），
    // 拿到够数清单直接出卡，不再联网检索；豆瓣不可用（403/反爬/
    // 映射不出类别偏好）或只拿到几部时，回退/补齐走 Tavily/Bing。
    final shownCores = _shownTrendingCores.putIfAbsent(category, () => {});
    bool isFresh(String title) => !shownCores.contains(AiWebSearch.titleCore(title));
    var doubanPicks = <({String title, String reason, String host, String cover})>[];
    final zhRegion = profile.languageCode == 'zh' || const {'CN', 'HK', 'TW'}.contains(profile.countryCode);
    if (zhRegion) {
      onStatus('正在看豆瓣榜单找近期热门$category…');
      final douban = await web.fetchDoubanTrending(category: category, preference: preference, excludeCores: shownCores);
      doubanPicks = [
        for (final pick in douban.take(_maxCards)) (title: pick.title, reason: pick.reason, host: pick.sourceName, cover: pick.cover),
      ];
      LogUtil.v('AI 热门推荐豆瓣榜单：拿到 ${doubanPicks.length} 部（$category）');
      if (doubanPicks.length >= _maxCards) {
        final covers = await _trendingCovers(web, doubanPicks, const [], profile);
        final cards = [
          for (var i = 0; i < doubanPicks.length; i++)
            AiResultItem(
              index: i + 1,
              kind: AiResultKind.recommendation,
              title: doubanPicks[i].title,
              subtitle: doubanPicks[i].reason,
              cover: covers[i],
              sourceName: doubanPicks[i].host,
            ),
        ];
        shownCores.addAll(cards.map((e) => AiWebSearch.titleCore(e.title)));
        _setResults(cards, onResults);
        return {
          'ok': true,
          'count': cards.length,
          'category': category,
          'region': profile.countryCode,
          'source': 'douban',
          'results': cards.map((e) => e.toToolJson()).toList(),
          'message':
              '已展示近期热门$category推荐卡组，共 ${cards.length} 部。只简短问用户想看哪部（说编号或点卡片），不要点名或介绍任何一部；'
              '用户选定后用 pick_recommendation 按编号找播放源。不要现在就搜源。',
        };
      }
      if (doubanPicks.isNotEmpty) {
        onStatus('豆瓣只拿到几部，再联网补齐近期热门$category…');
      } else {
        onStatus('豆瓣榜单不可用，联网检索近期热门$category…');
      }
    } else {
      onStatus(profile.statusText(category));
    }
    var results = await web.searchWeb(
      profile.queries(category, preference, now),
      includeDomains: profile.domains,
      tavilyQueries: 5,
      tavilyCountry: profile.tavilyCountry,
      bingLocale: profile.bingLocale,
    );
    var rawPicks = _extractTrendingTitles(results, category, profile);
    var picks = rawPicks.where((e) => isFresh(e.title)).toList();
    LogUtil.v('AI 热门推荐第一轮：检索 ${results.length} 条，抽出 ${rawPicks.length} 部、新鲜 ${picks.length} 部（$category）');
    if (picks.length + doubanPicks.length < _maxCards) {
      // 抽不满一张清单就放宽检索词再搜一轮合并重抽——检索词
      // 过窄/摘要形态不合时第一轮可能只剩一两部，不能就这么
      // 把一条记录当清单给用户。
      onStatus('再扩大范围找找近期热门$category…');
      final broad = await web.searchWeb(
        profile.broadQueries(category, preference, now),
        tavilyQueries: 3,
        tavilyCountry: profile.tavilyCountry,
        bingLocale: profile.bingLocale,
      );
      final seen = {for (final r in results) r.url};
      results = [
        ...results,
        for (final r in broad)
          if (seen.add(r.url)) r,
      ];
      rawPicks = _extractTrendingTitles(results, category, profile);
      picks = rawPicks.where((e) => isFresh(e.title)).toList();
      LogUtil.v('AI 热门推荐放宽轮：合并检索 ${results.length} 条，抽出 ${rawPicks.length} 部、新鲜 ${picks.length} 部（$category）');
    }
    if (doubanPicks.isNotEmpty) {
      // 豆瓣只拿到几部：豆瓣的排前，网络检索结果去重补齐清单。
      String core(String t) => t.replaceAll(RegExp(r'\s+'), '').replaceAll(RegExp(r'第[0-9一二三四五六七八九十]+[季部期]'), '').toLowerCase();
      final seenTitles = {for (final pick in doubanPicks) core(pick.title)};
      picks = [
        ...doubanPicks,
        for (final pick in picks)
          if (seenTitles.add(core(pick.title))) pick,
      ].take(_maxCards).toList();
    } else {
      picks = picks.take(_maxCards).toList();
    }
    if (results.isEmpty && picks.isEmpty) {
      return {'ok': true, 'count': 0, 'message': '联网没检索到近期热门$category。问用户偏好（类型/国产还是欧美/和谁看）或有没有想看的具体作品，不要在源里搜「$category」'};
    }
    if (picks.isEmpty && rawPicks.isNotEmpty) {
      // 抽到的全是本轮已推荐过的：榜单这一类暂时没有新的，
      // 不能把旧清单再端一遍，也不能拿摘要口头复述。
      return {'ok': true, 'count': 0, 'message': '这一类近期热门本轮都推荐过了，暂时没有新的。问用户换个类型或偏好（如国产/欧美、搞笑/悬疑），不要把之前推荐过的再念一遍。'};
    }
    if (picks.isEmpty) {
      // 抽不出可靠作品名时把检索摘要给 LLM 口头介绍，仍不许搜类型词。
      return {
        'ok': true,
        'count': 0,
        'webSnippets': [
          for (final r in results.take(6)) {'title': r.title, 'snippet': _clip(r.snippet, 160)},
        ],
        'message': '没抽出结构化清单。根据 webSnippets 口头介绍几部近期热门$category（只说摘要里出现的作品名），问用户想看哪部；用户选定具体作品后再 search_media 找源。禁止搜类型词。',
      };
    }
    // 海报：检索配图优先，没有就抓条目页 og:image（当地榜单站详情页），
    // 并发限 4，抓不到回落火焰图标，不阻塞清单本身太久。
    final covers = await _trendingCovers(web, picks, results, profile);
    final cards = [
      for (var i = 0; i < picks.length; i++)
        AiResultItem(
          index: i + 1,
          kind: AiResultKind.recommendation,
          title: picks[i].title,
          subtitle: picks[i].reason,
          cover: covers[i],
          sourceName: picks[i].host,
        ),
    ];
    shownCores.addAll(cards.map((e) => AiWebSearch.titleCore(e.title)));
    _setResults(cards, onResults);
    return {
      'ok': true,
      'count': cards.length,
      'category': category,
      'region': profile.countryCode,
      'results': cards.map((e) => e.toToolJson()).toList(),
      'message':
          '已展示近期热门$category推荐卡组，共 ${cards.length} 部。只简短问用户想看哪部（说编号或点卡片），不要点名或介绍任何一部；'
          '用户选定后用 pick_recommendation 按编号找播放源。不要现在就搜源。',
    };
  }

  /// 权威站点权重：本区域榜单站按档案顺序递减（第一站最高），
  /// 其他地区已知权威站次之，普通站点最低。
  static double _authorityWeight(String host, _TrendingRegion profile) {
    for (var i = 0; i < profile.sites.length; i++) {
      if (_hostMatches(host, profile.sites[i].domain)) return 3.0 - i * 0.3;
    }
    if (_TrendingRegion.knownSiteNames.keys.any((d) => _hostMatches(host, d))) return 1.8;
    return 1.0;
  }

  static bool _hostMatches(String host, String domain) =>
      host == domain || host.endsWith('.$domain') || domain.endsWith('.$host') && host.contains('.');

  static String _authorityName(String host, _TrendingRegion profile) {
    for (final site in profile.sites) {
      if (_hostMatches(host, site.domain)) return site.name;
    }
    for (final e in _TrendingRegion.knownSiteNames.entries) {
      if (_hostMatches(host, e.key)) return e.value;
    }
    return host;
  }

  /// 从检索结果抽候选作品：①标题/摘要里的《作品名》/「作品名」/
  /// “Title” 引号标题（各语言习惯不同）；②当地榜单站条目页的
  /// 页面标题（去掉站点后缀与年份）。跨结果出现越多、排名越靠前、
  /// 站点越权威越优先；至多 10 部。reason 带评分（摘要里抽到
  /// x.x 分 / x.x/10 / x% 时），host 显示站点名。
  List<({String title, String reason, String host, String cover})> _extractTrendingTitles(
    List<AiWebResult> results,
    String category,
    _TrendingRegion profile,
  ) {
    final score = <String, double>{};
    final reason = <String, String>{};
    final host = <String, String>{};
    final quotedRes = [RegExp(r'《([^》]{2,40})》'), RegExp(r'[「『]([^」』]{2,40})[」』]'), RegExp(r'[“"]([^”"]{2,60})[”"]')];
    final ratingRe = RegExp(r'(\d(?:\.\d)?)\s*(?:分|/10|점|点)');
    final percentRe = RegExp(r'(\d{2,3})\s*%');
    void add(String name, AiWebResult r, int rank, {required bool inTitle, double bonus = 0}) {
      final n = name.trim().replaceAll(RegExp(r'\s+'), ' ');
      if (n.length < 2 || n.length > 60 || _isGenericQuery(n) || n == category) return;
      if (_isGenericTrendingPhrase(n)) return;
      final h = Uri.tryParse(r.url)?.host ?? '';
      final weight = _authorityWeight(h, profile);
      score[n] = (score[n] ?? 0) + weight * ((inTitle ? 2.0 : 1.0) + (results.length - rank) / results.length) + bonus;
      if (!reason.containsKey(n) || weight > _authorityWeight(host[n] ?? '', profile)) {
        final text = '${r.title} ${r.snippet}';
        final rating = ratingRe.firstMatch(text)?.group(1);
        final percent = rating == null ? percentRe.firstMatch(text)?.group(1) : null;
        final around = _reasonAround(r.snippet, n);
        reason[n] = [
          if (rating != null) profile.ratingLabel(rating),
          if (percent != null) '$percent%',
          if (around.isNotEmpty) around,
        ].join(' · ');
        host[n] = _authorityName(h, profile);
      }
    }

    for (var i = 0; i < results.length; i++) {
      final r = results[i];
      final seenHere = <String>{};
      for (var p = 0; p < quotedRes.length; p++) {
        for (final m in quotedRes[p].allMatches('${r.title} ${r.snippet}')) {
          final name = m.group(1)!.trim();
          // 英文引号在普通文章里多是引语而非作品名：只认标题里的，
          // 或权威榜单站摘要里的，防普通引语混进推荐清单。
          if (p == 2 && !r.title.contains(name) && _authorityWeight(Uri.tryParse(r.url)?.host ?? '', profile) < 1.8) {
            continue;
          }
          if (seenHere.add(name)) add(name, r, i, inTitle: r.title.contains(name));
        }
      }
      // 榜单文章形态（Bing 摘要最常见，旧版只认《》全漏）：
      // 「第4名：后会友期 第5名：偏爱之恋 第二季…」「1后会友期
      // 29.4%」「#先出发再说#」以及标题里 | 分隔的作品串
      // （「…|先出发再说|现在就出发第 4 季|音乐缘计划 3_新浪新闻」）。
      final text = '${r.title} ${r.snippet}';
      for (final m in RegExp(r'第\s*\d{1,2}\s*名\s*[:：]?\s*([^\s，。；、|/《》#]{2,20})').allMatches(text)) {
        final name = m.group(1)!.trim();
        if (seenHere.add(name)) add(name, r, i, inTitle: false, bonus: 0.8);
      }
      for (final m in RegExp(r'(?:^|[\s，。；、])\d{1,2}\s*([^\s，。；、|/《》#%]{2,20}?)\s+\d+(?:\.\d+)?\s*%').allMatches(text)) {
        final name = m.group(1)!.trim();
        if (seenHere.add(name)) add(name, r, i, inTitle: false, bonus: 0.8);
      }
      for (final m in RegExp(r'#([^#\s]{2,24})#').allMatches(text)) {
        final name = m.group(1)!.trim();
        // 话题标签多是「后会友期登顶」这类事件句，只认不带
        // 动词尾巴的短标签，防把话题当作品名。
        if (RegExp(r'(登顶|夺冠|热搜|开播|定档|收官|破亿|话题)$').hasMatch(name)) continue;
        if (seenHere.add(name)) add(name, r, i, inTitle: r.title.contains(name), bonus: 0.4);
      }
      if (RegExp(r'(榜|热门|热播|推荐|TOP\s*\d|排行榜)', caseSensitive: false).hasMatch(r.title) && r.title.contains('|')) {
        for (final seg in r.title.split('|')) {
          final name = seg.trim().replaceAll(RegExp(r'_.*$'), '').trim();
          if (name.length < 2 || name.length > 24) continue;
          // 平台/站点/榜单话术段不是作品名。
          if (RegExp(r'(TV|视频|新闻|专业版|榜|热门|推荐|综艺|电影|电视剧|爱奇艺|芒果|腾讯|优酷|哔哩|B站|微博|抖音|快手|央视|卫视)').hasMatch(name) &&
              !RegExp(r'第.+[季部]').hasMatch(name)) {
            continue;
          }
          if (seenHere.add(name)) add(name, r, i, inTitle: true, bonus: 0.4);
        }
      }
      // 条目页标题抽名：当地榜单站的详情页标题去站点后缀即作品名
      // （豆瓣「XXX (豆瓣)」、IMDb「XXX (2026) - IMDb」、
      // 映画.com「XXX - 映画.com」等）。只认权威站+详情页路径形态，
      // 榜单/列表页标题是泛称，不抽。
      final h = Uri.tryParse(r.url)?.host ?? '';
      if (_authorityWeight(h, profile) >= 1.8 && _looksLikeEntryPage(r.url)) {
        final name = _entryTitleName(r.title);
        if (name.isNotEmpty && seenHere.add(name)) add(name, r, i, inTitle: true);
      }
    }
    final ranked = score.keys.where((n) => (score[n] ?? 0) >= 1.0).toList()..sort((a, b) => score[b]!.compareTo(score[a]!));
    // 候选池放大到 15：换一波要排除已推荐的，只抽 5 部过滤完就没了。
    return [for (final name in ranked.take(15)) (title: name, reason: reason[name] ?? '', host: host[name] ?? '', cover: '')];
  }

  /// 引号里抽到的泛称/句子不是作品名：榜单话术词、整句标点、
  /// 过长词组都挡掉（各语言常见说法）。
  static bool _isGenericTrendingPhrase(String n) {
    if (RegExp(r'[。！？；.!?;]').hasMatch(n)) return true;
    if (n.split(' ').length > 8) return true;
    final lower = n.toLowerCase();
    const generic = [
      '排行榜',
      '推荐',
      '热门',
      '最新',
      '全集',
      '在线观看',
      '高清',
      '榜单',
      '热播',
      '口碑',
      'ランキング',
      '人気',
      'おすすめ',
      '랭킹',
      '인기',
      '추천',
      'trending',
      'popular',
      'best ',
      'top ',
      'ranking',
      'chart',
      'watch online',
      'beliebt',
      'tendance',
      'tendencia',
      'em alta',
      'populaire',
      'classement',
    ];
    return generic.any(lower.contains) && n.length <= 24;
  }

  static bool _looksLikeEntryPage(String url) {
    final u = url.toLowerCase();
    return u.contains('/subject/') ||
        u.contains('/title/') ||
        u.contains('/m/') ||
        u.contains('/movie/') ||
        u.contains('/movies/') ||
        u.contains('/film/') ||
        u.contains('/films/') ||
        u.contains('/tv/') ||
        u.contains('/series/') ||
        RegExp(r'/\d{4,}(?:/|$)').hasMatch(u);
  }

  /// 条目页标题去后缀：站点名、年份、剧情简介类尾巴。
  static String _entryTitleName(String title) {
    var name = title
        .replaceAll(RegExp(r'\s*[（(]豆瓣[）)]\s*$'), '')
        .replaceAll(RegExp(r'的(剧情简介|演职员|短评|影评).*$'), '')
        .replaceAll(
          RegExp(
            r'\s*[-–—|_]\s*(IMDb|Rotten Tomatoes|Metacritic|映画\.com|Filmarks|AlloCiné|FilmAffinity|豆瓣|猫眼电影|猫眼|骨朵|时光网).*$',
            caseSensitive: false,
          ),
          '',
        )
        .replaceAll(RegExp(r'\s*[（(](?:19|20)\d{2}[）)]\s*$'), '')
        .trim();
    if (name.contains(' | ')) name = name.split(' | ').first.trim();
    if (name.contains('_')) name = name.split('_').first.trim();
    return name;
  }

  /// 给推荐清单配海报：检索配图 → 按片名查封面接口（豆瓣移动端
  /// 搜索/Bangumi/TVmaze，条目页 og:image 多被反爬拦、只作最后
  /// 兜底）。每个候选先验证真能出图（防盗链带 Referer 验），
  /// 验不过换下一个。并发 4。
  Future<List<String>> _trendingCovers(
    AiWebSearch web,
    List<({String title, String reason, String host, String cover})> picks,
    List<AiWebResult> results,
    _TrendingRegion profile,
  ) async {
    final covers = List<String>.filled(picks.length, '');
    Future<void> fill(int i) async {
      final name = picks[i].title;
      // 豆瓣榜单自带封面：验证能出图就直接用（图床 Referer 已处理）。
      if (picks[i].cover.isNotEmpty && await web.verifyImage(picks[i].cover)) {
        covers[i] = picks[i].cover;
        return;
      }
      final mentioning = results.where((r) => r.title.contains(name) || r.snippet.contains(name)).toList()
        ..sort(
          (a, b) => _authorityWeight(
            Uri.tryParse(b.url)?.host ?? '',
            profile,
          ).compareTo(_authorityWeight(Uri.tryParse(a.url)?.host ?? '', profile)),
        );
      for (final r in mentioning) {
        if (r.imageUrl.isNotEmpty && await web.verifyImage(r.imageUrl)) {
          covers[i] = r.imageUrl;
          return;
        }
      }
      final byTitle = await web.fetchPosterByTitle(name, languageCode: profile.languageCode, countryCode: profile.countryCode);
      if (byTitle.isNotEmpty && await web.verifyImage(byTitle)) {
        covers[i] = byTitle;
        return;
      }
      for (final r in mentioning.where((r) => _looksLikeEntryPage(r.url)).take(2)) {
        final img = await web.fetchOgImage(r.url);
        if (img.isNotEmpty && await web.verifyImage(img)) {
          covers[i] = img;
          return;
        }
      }
    }

    for (var start = 0; start < picks.length; start += 4) {
      await Future.wait([for (var i = start; i < picks.length && i < start + 4; i++) fill(i)]);
    }
    return covers;
  }

  /// 摘要里作品名附近的一小句作推荐理由，抽不到就留空。
  String _reasonAround(String snippet, String name) {
    final s = snippet.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (s.isEmpty) return '';
    final at = s.indexOf(name);
    if (at < 0) return _clip(s, 42);
    final start = (at - 6).clamp(0, s.length);
    return _clip(s.substring(start), 42);
  }

  static String _clip(String s, int max) => s.length <= max ? s : '${s.substring(0, max)}…';

  /// 用户选定推荐作品后才找播放源：本地先搜，本地没有再联网找源。
  Future<Map<String, dynamic>> _pickRecommendation(
    Map<String, dynamic> args,
    void Function(List<AiResultItem>) onResults,
    void Function(String) onStatus,
  ) async {
    final card = _cardAt(args);
    if (card == null) return {'ok': false, 'error': '没有这个编号的推荐卡片，先用 find_trending 给清单'};
    if (!card.isRecommendation) return {'ok': false, 'error': '这张不是推荐卡片；影视卡用 play_media，直播用 play_live 按频道名播放'};
    final title = card.title;
    // 找源失败时恢复推荐清单，用户还能换一部选，不被清空。
    final recommendationCards = List<AiResultItem>.of(lastResults);
    onStatus('好，正在找《$title》的播放源…');
    // 与手动 search_media 同一链路：本地全名→核心关键词多轮→
    // 仍无结果自动联网 GitHub 优先找源。点卡片不走简化版。
    final found = await _searchMedia(title, onResults, onStatus);
    if ((found['count'] as int? ?? 0) > 0) {
      return {
        ...found,
        'picked': title,
        'message': '找到 ${found['count']} 条可播放结果，已出卡组。只简短问用户选哪个（说编号或点卡片），不要念片名/源名/源类型，不要逐个介绍；用户确认后 play_media。',
      };
    }
    // 恢复清单只为编号指代（换一部说编号即可），卡组已上过屏
    // 并退场，UI 不会重复上屏，播报不要说清单还在屏幕上。
    _setResults(recommendationCards, onResults);
    return {...found, 'picked': title, 'message': '${found['message'] ?? '本地与联网都没命中《$title》。'} 问用户换一部推荐（说编号即可）还是核对片名。'};
  }

  // ---- 直播 ----

  /// 直播完整流程（用户定）：本地直播订阅里有该频道就把那个源
  /// 设为使用中播放（影视首页自动切直播首页）；本地没有直播源、
  /// 或本地源里没有该频道时联网找直播订阅源——源中没有用户所说
  /// 频道的直接丢弃，继续找，目标 5 个、不足有几个算几个，
  /// 检测合格的全部添加订阅，再把最合适的设为使用中切首页播放。
  Future<Map<String, dynamic>> _playLive(BuildContext ctx, String name, void Function(String) onStatus) async {
    // 跨 await 只用先取好的导航器/主题，不再回头用 ctx。
    final navigator = Navigator.of(ctx);
    ThemeProvider? theme;
    try {
      theme = ctx.read<ThemeProvider>();
    } catch (_) {
      theme = null;
    }
    final query = name.trim();
    final variants = query.isEmpty ? const <String>[] : _channelVariants(query);
    final local = await M3uUtil.getLocalData();
    if (local.isNotEmpty) {
      if (query.isEmpty) {
        final target = local.where((e) => e.selected == true).firstOrNull ?? local.first;
        return _activateAndPlayLive(
          navigator,
          theme,
          link: target.link ?? '',
          channelTitle: '',
          addedSources: 0,
          fromLocal: true,
          onStatus: onStatus,
        );
      }
      onStatus('正在本地直播源里找「$query」…');
      final hit = await _findChannelInLocal(local, variants);
      if (hit != null) {
        return _activateAndPlayLive(
          navigator,
          theme,
          link: hit.link,
          channelTitle: hit.title,
          channelSerial: hit.serial,
          addedSources: 0,
          fromLocal: true,
          onStatus: onStatus,
        );
      }
      LogUtil.v('AI 本地直播源里没有「$query」，转联网找源');
    }
    if (!config.webSearchEnabled) {
      return {
        'ok': false,
        'error': local.isEmpty ? '本地还没有直播源，联网找源已在 AI 设置里关闭。引导用户去模型配置打开联网找源，或手动添加直播订阅' : '本地直播源里没有「$query」，联网找源已在 AI 设置里关闭。引导用户打开联网找源后我再去找',
      };
    }
    onStatus(query.isEmpty ? '本地没有直播源，正在联网寻找直播源…' : '本地没有「$query」，正在联网寻找直播源…');
    final qualified = await _discoverLiveSources(query, variants, onStatus);
    if (qualified.isEmpty) {
      return {
        'ok': true,
        'count': 0,
        'addedSources': 0,
        'channel': query,
        'message': query.isEmpty ? '联网没找到检测合格的直播源，稍后再试或手动添加直播订阅' : '联网找的直播源里都没有「$query」或检测没通过，换个频道名或稍后再试',
      };
    }
    final added = await _addLiveSubscriptions(qualified);
    // 播放源选探活延迟最低的；都没探到延迟时用发现顺序第一个。
    final best = [...qualified]..sort((a, b) => (a.latencyMs ?? 1 << 30).compareTo(b.latencyMs ?? 1 << 30));
    return _activateAndPlayLive(
      navigator,
      theme,
      link: best.first.url,
      channelTitle: best.first.channelTitle,
      channelSerial: best.first.channelSerial > 0 ? best.first.channelSerial : null,
      addedSources: added,
      fromLocal: false,
      onStatus: onStatus,
    );
  }

  /// 订阅管理找直播源：联网找至多 5 个合格源直接添加
  /// （不足有几个算几个），不切首页；应用里还没有任何订阅时
  /// 第一个自动设为使用中并切直播首页（首个订阅规则）。
  Future<Map<String, dynamic>> _findLiveSources(void Function(String) onStatus) async {
    if (!config.webSearchEnabled) return {'ok': false, 'error': '联网找源已在 AI 设置里关闭，引导用户去模型配置打开'};
    final hadAny = SubscriptionAddUtil.hasAnySubscription;
    onStatus('正在联网寻找直播源…');
    final qualified = await _discoverLiveSources('', const [], onStatus);
    if (qualified.isEmpty) {
      return {'ok': true, 'count': 0, 'addedSources': 0, 'message': '联网没找到检测合格的新的直播源，稍后再试'};
    }
    final added = await _addLiveSubscriptions(qualified);
    var activated = false;
    if (!hadAny && added > 0) {
      final list = await M3uUtil.getLocalData();
      final first = list.where((e) => e.link == qualified.first.url).firstOrNull;
      if (first != null) {
        for (final s in list) {
          s.selected = identical(s, first);
        }
        await M3uUtil.saveLocalData(list);
        await PluginStore.activateLive();
        activated = true;
      }
    }
    return {
      'ok': true,
      'count': added,
      'addedSources': added,
      'activated': activated,
      'message': activated ? '已添加 $added 个直播源，第一个已设为使用中，首页切到直播；一句话告诉用户' : '已添加 $added 个直播源到订阅，当前首页不变；一句话告诉用户，想看哪个频道直接说频道名',
    };
  }

  /// 本地直播订阅里找频道：使用中的源先查，命中即用；
  /// 没命中再并行查其余源（至多 8 个），取匹配最好的一条。
  Future<({String link, String title, int serial})?> _findChannelInLocal(List<SubScribeModel> local, List<String> variants) async {
    final ordered = [...local.where((e) => e.selected == true), ...local.where((e) => e.selected != true)];
    Future<({String link, String title, int serial, int score})?> check(SubScribeModel model) async {
      final link = model.link ?? '';
      if (link.isEmpty) return null;
      try {
        final content = model.local == true ? await File(link).readAsString() : await HttpUtil().getRequestStrict<String>(link);
        if (content == null || content.isEmpty) return null;
        final ua = Uri.tryParse(link)?.queryParameters['ua'] ?? '';
        final parsed = M3uUtil.parsePlaylist(content.replaceFirst('\uFEFF', '').trimLeft(), ua, '');
        final match = _matchChannel(parsed, variants);
        if (match == null) return null;
        return (link: link, title: match.title, serial: match.serial, score: match.score);
      } catch (e) {
        LogUtil.v('AI 查本地直播源失败 $link: $e');
        return null;
      }
    }

    final first = await check(ordered.first);
    if (first != null) return (link: first.link, title: first.title, serial: first.serial);
    if (ordered.length == 1) return null;
    final rest = await Future.wait(ordered.skip(1).take(8).map(check));
    final hits = rest.whereType<({String link, String title, int serial, int score})>().toList()
      ..sort((a, b) => a.score.compareTo(b.score));
    if (hits.isEmpty) return null;
    final hit = hits.first;
    return (link: hit.link, title: hit.title, serial: hit.serial);
  }

  /// 在解析好的频道列表里找频道：台号与直播首页
  /// getDefaultM3uData 的编号口径一致（分组顺序逐个编号），
  /// 供预播台号定位。精确匹配优先，其次包含匹配靠前者。
  ({String title, int serial, int score, List<String> urls})? _matchChannel(PlayChannelListModel parsed, List<String> variants) {
    ({String title, int serial, int score, List<String> urls})? best;
    var serial = 0;
    for (final group in parsed.playList ?? const <PlayModel>[]) {
      for (final channel in group.channel ?? const <Channel>[]) {
        serial++;
        final title = (channel.title ?? '').trim();
        if (title.isEmpty) continue;
        final score = _channelScore(title, variants);
        if (score < 0) continue;
        if (best == null || score < best.score) {
          best = (title: title, serial: serial, score: score, urls: channel.urls ?? const <String>[]);
          if (score == 0) return best;
        }
      }
    }
    return best;
  }

  /// 联网发现合格直播订阅源，目标 5 个：GitHub 先找，
  /// 不够全网补充，再换一组 GitHub 叫法继续找；
  /// 不足 5 个有几个算几个。已添加的链接与同项目重复源排除。
  Future<List<_LiveSourceCandidate>> _discoverLiveSources(String query, List<String> variants, void Function(String) onStatus) async {
    final web = AiWebSearch(tavilyKey: config.tavilyKey);
    final existing = {
      for (final s in M3uUtil.liveSubscriptionsSync()) AiWebSearch.canonicalSubscriptionUrl(s.link ?? ''),
      for (final s in PluginStore.loadSubscriptions()) AiWebSearch.canonicalSubscriptionUrl(s.url),
    };
    final qualified = <_LiveSourceCandidate>[];
    final qualifiedRepos = <String>{};
    final checkedUrls = <String>{};
    var validatedCount = 0;
    final pending = <String>[];
    final repoByUrl = <String, String>{};

    Future<void> collect(List<AiWebResult> results) async {
      for (final r in results) {
        for (final url in [r.url, ...AiWebSearch.extractUrls('${r.title} ${r.snippet}')]) {
          if (_looksLikeLiveListUrl(url) && AiWebSearch.isPublicHttpUrl(url)) pending.add(url);
        }
        if (r.origin == 'github') {
          try {
            final files = await web.githubRepoCandidateFiles(r.url, max: 6, live: true);
            for (final file in files) {
              repoByUrl[file] = _githubRepoKey(r.url);
              pending.add(file);
            }
          } catch (e) {
            LogUtil.v('AI 读 GitHub 直播仓库文件树失败: $e');
          }
        }
      }
    }

    Future<void> validatePending() async {
      // GitHub 列表排前（下载走数据代理），批内并行校验。
      final urls = _githubFirst(
        pending.where((url) {
          if (!checkedUrls.add(url)) return false;
          return !existing.contains(AiWebSearch.canonicalSubscriptionUrl(url));
        }),
      );
      pending.clear();
      var cursor = 0;
      while (qualified.length < 5 && cursor < urls.length && validatedCount < 40) {
        final batch = urls.skip(cursor).take(6).toList();
        cursor += batch.length;
        validatedCount += batch.length;
        onStatus('正在检测直播源（已合格 ${qualified.length}/5）…');
        final results = await Future.wait(
          batch.map((url) async {
            try {
              return await _validateLiveSource(web, url, query, variants);
            } catch (e) {
              LogUtil.v('AI 直播源检测失败 $url: $e');
              return null;
            }
          }),
        );
        for (var i = 0; i < batch.length && qualified.length < 5; i++) {
          final candidate = results[i];
          if (candidate == null) continue;
          // 同一 GitHub 项目只取一条合格源，保多样性；
          // 该项目其他文件在它合格前仍可继续检测。
          final repo = (repoByUrl[batch[i]] ?? _githubRepoKey(batch[i])).toLowerCase();
          if (repo.isNotEmpty && !qualifiedRepos.add(repo)) continue;
          qualified.add(candidate);
        }
      }
    }

    await collect(
      await web.searchGithub(const ['iptv m3u china', 'iptv live channels m3u', '直播源 m3u'], sorts: const ['updated', 'updated', 'updated']),
    );
    await validatePending();
    if (qualified.length < 5) {
      onStatus('合格直播源还不够，正在全网继续寻找…');
      await collect(await web.searchWeb([if (query.isNotEmpty) '$query 直播源 m3u', 'iptv 直播源 m3u 频道列表 github', '直播源订阅 m3u txt 频道']));
      await validatePending();
    }
    if (qualified.length < 5) {
      onStatus('正在换一组叫法继续寻找直播源…');
      await collect(
        await web.searchGithub(const ['iptv playlist', 'm3u channels', '电视直播源'], sorts: const ['updated', 'updated', 'updated']),
      );
      await validatePending();
    }
    LogUtil.v('AI 联网直播源：检测 $validatedCount 个候选，合格 ${qualified.length} 个');
    return qualified;
  }

  /// 检测一个直播订阅源是否合格：列表能下载解析、频道数够；
  /// 用户指定频道时源中没有该频道直接丢弃，有则其 HLS 线路
  /// 至少一条探活通过；没指定频道时抽样频道线路探活。
  Future<_LiveSourceCandidate?> _validateLiveSource(AiWebSearch web, String url, String query, List<String> variants) async {
    final content = await web.fetchText(url, maxBytes: 4 * 1024 * 1024);
    final parsed = M3uUtil.parsePlaylist(content.replaceFirst('\uFEFF', '').trimLeft(), '', '');
    var channelCount = 0;
    final sampleLines = <String>[];
    for (final group in parsed.playList ?? const <PlayModel>[]) {
      for (final channel in group.channel ?? const <Channel>[]) {
        final urls = (channel.urls ?? const <String>[]).map(_cleanStreamUrl).where(AiWebSearch.isPublicHttpUrl).toList();
        if (urls.isEmpty) continue;
        channelCount++;
        final hls = urls.where(_isM3u8Url).firstOrNull;
        if (hls != null && sampleLines.length < 6 && channelCount % 7 == 1) sampleLines.add(hls);
      }
    }
    if (channelCount < 5) return null;
    if (query.isNotEmpty) {
      final match = _matchChannel(parsed, variants);
      if (match == null) return null;
      final hlsLines = match.urls.map(_cleanStreamUrl).where((u) => _isM3u8Url(u) && AiWebSearch.isPublicHttpUrl(u)).take(4).toList();
      int? latency;
      if (hlsLines.isNotEmpty) {
        final probed = await Future.wait(hlsLines.map(web.probeStream));
        final ok = probed.whereType<({int latencyMs, String finalUrl})>().map((e) => e.latencyMs).toList()..sort();
        if (ok.isEmpty) return null;
        latency = ok.first;
      }
      return _LiveSourceCandidate(
        url: url,
        channelTitle: match.title,
        channelSerial: match.serial,
        channelCount: channelCount,
        latencyMs: latency,
      );
    }
    int? latency;
    if (sampleLines.isNotEmpty) {
      final probed = await Future.wait(sampleLines.map(web.probeStream));
      final ok = probed.whereType<({int latencyMs, String finalUrl})>().map((e) => e.latencyMs).toList()..sort();
      if (ok.isEmpty) return null;
      latency = ok.first;
    }
    return _LiveSourceCandidate(url: url, channelCount: channelCount, latencyMs: latency);
  }

  /// 把合格直播源全部添加进订阅（已存在的跳过），返回新增数。
  /// 不在此设使用中：播放时由 [_activateAndPlayLive] 设，
  /// 纯添加时保持当前首页不变。
  Future<int> _addLiveSubscriptions(List<_LiveSourceCandidate> candidates) async {
    final list = await M3uUtil.getLocalData();
    final existing = {for (final s in list) AiWebSearch.canonicalSubscriptionUrl(s.link ?? '')};
    var added = 0;
    for (final candidate in candidates) {
      if (!existing.add(AiWebSearch.canonicalSubscriptionUrl(candidate.url))) continue;
      list.add(
        SubScribeModel(
          time: DateUtil.formatDate(DateTime.now(), format: DateFormats.full),
          link: candidate.url,
          selected: false,
        ),
      );
      added++;
    }
    if (added > 0) {
      await M3uUtil.saveLocalData(list);
      PluginStore.subscriptionsVersion.value++;
    }
    return added;
  }

  /// 把直播源设为使用中并播放对应频道：选中该源、激活直播
  /// （当前是影视首页时首页自动切到直播首页），预播台号定位
  /// 频道，回首页后经播放总线确认切到该频道。
  Future<Map<String, dynamic>> _activateAndPlayLive(
    NavigatorState navigator,
    ThemeProvider? theme, {
    required String link,
    required String channelTitle,
    int? channelSerial,
    required int addedSources,
    required bool fromLocal,
    required void Function(String) onStatus,
  }) async {
    final wasVodHome = PluginStore.isVodActive;
    final list = await M3uUtil.getLocalData();
    final target = list.where((e) => e.link == link).firstOrNull;
    if (target == null) return {'ok': false, 'error': '直播源添加失败，请稍后再试'};
    final changedSource = target.selected != true;
    for (final s in list) {
      s.selected = identical(s, target);
    }
    await M3uUtil.saveLocalData(list);
    // 换了使用中的源：旧频道缓存作废，拉取失败也不能播旧源频道。
    if (changedSource) await SpUtil.remove('m3u_cache');
    if (channelSerial != null && channelSerial > 0) {
      theme?.setPrePlaySerialNum(channelSerial);
    }
    onStatus(wasVodHome ? '正在把直播源设为使用中，切到直播首页…' : '正在打开直播…');
    await PluginStore.activateLive();
    navigator.popUntil((route) => route.isFirst);
    AiAssistantOverlay.instance.closeConversation();
    // 等直播首页挂载并加载频道表，确认切到目标频道；
    // 预播台号已定位时它一加载就播该频道，这里再切一次兜底
    // （已在直播首页同源时靠这一步换台）。
    var confirmed = false;
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (DateTime.now().isBefore(deadline)) {
      final context = AiPlaybackBus.context;
      if (context != null && context.kind == 'live') {
        if (channelTitle.isEmpty) {
          confirmed = true;
          break;
        }
        if (context.channelName == channelTitle) {
          confirmed = true;
          break;
        }
        final result = await AiPlaybackBus.dispatch('switch_channel', {'value': channelTitle});
        if (result['ok'] == true) {
          confirmed = true;
          break;
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 700));
    }
    final playing = channelTitle.isEmpty ? '直播' : channelTitle;
    return {
      'ok': true,
      'playing': playing,
      'addedSources': addedSources,
      'switchedHome': wasVodHome,
      'confirmed': confirmed,
      'message':
          '${addedSources > 0
              ? '已添加 $addedSources 个直播源，'
              : fromLocal
              ? '本地直播源里有这个频道，'
              : ''}'
          '已把直播源设为使用中${wasVodHome ? '，首页已切到直播' : ''}，'
          '${confirmed ? '正在播放「$playing」' : '正在打开「$playing」'}。一句话告诉用户即可，不要再问选哪条线路',
    };
  }

  /// 频道名归一：大写、去分隔符、去画质/频道后缀。
  static String _normChannel(String s) => s.toUpperCase().replaceAll(RegExp(r'[\s\-_·]'), '').replaceAll(RegExp(r'(高清|超清|HD|4K|频道)$'), '');

  /// 频道名变体：央视五套/中央五套 → CCTV-5，央视 → CCTV 前缀。
  static List<String> _channelVariants(String name) {
    final variants = <String>{name};
    const numerals = {
      '一': 1,
      '二': 2,
      '三': 3,
      '四': 4,
      '五': 5,
      '六': 6,
      '七': 7,
      '八': 8,
      '九': 9,
      '十': 10,
      '十一': 11,
      '十二': 12,
      '十三': 13,
      '十四': 14,
      '十五': 15,
      '十六': 16,
      '十七': 17,
    };
    final setMatch = RegExp(r'^(?:央视|中央)(.+?)套$').firstMatch(name.trim());
    if (setMatch != null) {
      final n = numerals[setMatch.group(1)] ?? int.tryParse(setMatch.group(1) ?? '');
      if (n != null) variants.add('CCTV-$n');
    }
    if (name.contains('央视')) variants.add(name.replaceAll('央视', 'CCTV'));
    return variants.toList();
  }

  /// 频道匹配分：0 精确、1 包含、-1 不匹配（任一变体命中即可）。
  static int _channelScore(String channel, List<String> variants) {
    final c = _normChannel(channel);
    if (c.isEmpty) return -1;
    var best = -1;
    for (final v in variants) {
      final q = _normChannel(v);
      if (q.isEmpty) continue;
      if (c == q) return 0;
      if (c.contains(q) || q.contains(c)) best = 1;
    }
    return best;
  }

  static bool _isM3u8Url(String url) {
    final uri = Uri.tryParse(url.trim());
    return uri != null && uri.path.toLowerCase().endsWith('.m3u8');
  }

  static bool _looksLikeLiveListUrl(String url) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null) return false;
    final path = uri.path.toLowerCase();
    return path.endsWith('.m3u') || path.endsWith('.txt');
  }

  /// 清洗列表里的线路地址：去空白与 $线路名 后缀（m3u8 之后的部分）。
  static String _cleanStreamUrl(String raw) {
    var url = raw.trim();
    final dollar = url.indexOf(r'$');
    if (dollar > 0 && url.substring(0, dollar).toLowerCase().contains('.m3u8')) {
      url = url.substring(0, dollar);
    }
    return url;
  }

  // ---- 续播 / 收藏 ----

  Future<Map<String, dynamic>> _continueWatching(void Function(List<AiResultItem>) onResults, void Function(String) onStatus) async {
    final entries = PlaybackHistory.all().take(_maxCards).toList();
    if (entries.isEmpty) return {'ok': true, 'count': 0, 'message': '还没有观看记录'};
    onStatus('正在整理观看记录…');
    final cards = await _cardsFromEntries(
      entries.map(
        (e) => (
          sourceId: e.sourceId,
          sourceName: e.sourceName,
          mediaId: e.mediaId,
          title: e.title,
          cover: e.cover,
          coverHeaders: e.coverHeaders,
          coverTransform: e.coverTransform,
          subtitle: [
            if (e.episodeLabel.isNotEmpty) e.episodeLabel,
            if (e.finished) '已看完' else if (e.durationSec > 0) '看到 ${(e.progress * 100).round()}%',
          ].join(' · '),
          subscriptionUrl: '',
        ),
      ),
    );
    _setResults(cards, onResults);
    return {
      'ok': true,
      'count': cards.length,
      'results': cards.map((e) => e.toToolJson()).toList(),
      'message': '已展示 ${cards.length} 条观看记录卡组。只简短问用户续播哪部（说编号或点卡片），不要念片名，不要逐个介绍。',
    };
  }

  Future<Map<String, dynamic>> _listFavorites(void Function(List<AiResultItem>) onResults, void Function(String) onStatus) async {
    final entries = VodFavorites.all().take(_maxCards).toList();
    if (entries.isEmpty) return {'ok': true, 'count': 0, 'message': '还没有收藏'};
    onStatus('正在整理收藏…');
    final cards = await _cardsFromEntries(
      entries.map(
        (e) => (
          sourceId: e.sourceId,
          sourceName: e.sourceName,
          mediaId: e.mediaId,
          title: e.title,
          cover: e.cover,
          coverHeaders: e.coverHeaders,
          coverTransform: e.coverTransform,
          subtitle: '',
          subscriptionUrl: e.subscriptionUrl,
        ),
      ),
    );
    _setResults(cards, onResults);
    return {
      'ok': true,
      'count': cards.length,
      'results': cards.map((e) => e.toToolJson()).toList(),
      'message': '已展示 ${cards.length} 条收藏卡组。只简短问用户看哪部（说编号或点卡片），不要念片名，不要逐个介绍。',
    };
  }

  /// 收藏/历史条目转卡片：跨订阅找源（成人不可见/已关闭的源跳过，
  /// 与首页口径一致），临时开会话；源已删除的条目不展示。
  Future<List<AiResultItem>> _cardsFromEntries(
    Iterable<
      ({
        String sourceId,
        String sourceName,
        String mediaId,
        String title,
        String cover,
        Map<String, String> coverHeaders,
        VodImageTransform? coverTransform,
        String subtitle,
        String subscriptionUrl,
      })
    >
    entries,
  ) async {
    final cards = <AiResultItem>[];
    final sessionsBySourceId = <String, VodSourceSession>{};
    for (final entry in entries) {
      final lookup = PluginStore.lookupSource(entry.sourceId, preferredSubscriptionUrl: entry.subscriptionUrl);
      if (lookup == null || !lookup.enabled || !lookup.visible) continue;
      var session = sessionsBySourceId[entry.sourceId];
      if (session == null) {
        try {
          session = await VodSourceSession.open(lookup.info).timeout(_searchTimeout);
        } catch (e) {
          LogUtil.v('AI 打开源 ${lookup.info.name} 失败: $e');
          continue;
        }
        sessionsBySourceId[entry.sourceId] = session;
      }
      cards.add(
        AiResultItem(
          index: cards.length + 1,
          title: entry.title,
          subtitle: entry.subtitle,
          cover: entry.cover,
          sourceName: entry.sourceName.isNotEmpty ? entry.sourceName : session.name,
          session: session,
          subscriptionUrl: lookup.subscriptionUrl,
          item: VodItem(
            id: entry.mediaId,
            title: entry.title,
            cover: entry.cover,
            coverHeaders: entry.coverHeaders,
            coverTransform: entry.coverTransform,
          ),
        ),
      );
    }
    return cards;
  }

  // ---- 联网找源 ----

  /// 发现候选订阅地址：只在 GitHub 找项目，不走 Tavily/Bing。
  /// 本质是找项目——四协议的订阅源都托管在 GitHub 项目里，订阅
  /// 链接写在项目描述/README，订阅文件放在仓库文件树。检索词用
  /// 项目圈内真实叫法的短词（长串多词 AND 实测多为 0 结果），
  /// 按协议优先级分组；项目按相关性+星数+最近推送排序后，
  /// 逐个抽描述/README/文件树里的订阅链接。找不到只会是
  /// 检索方式问题，不存在「没有项目」。
  /// 入参不带作品名：GitHub 只用来找公开影视订阅源项目，
  /// 绝不拿片名去 GitHub 搜影片；影片只在校验后的订阅源
  /// 内部检索。检索词全部是写死的通用订阅叫法。
  /// [subscriptionOnly] 订阅管理专用：只查 hghub-plugin 与 LibreTV
  /// 两组项目，候选按项目最近更新时间排序供上层校验出 4-5 条
  /// 不同项目的订阅；为具体作品找临时源时仍走四协议优先级全查。
  /// 排序一律按最近更新、不按星数：高星停更项目的订阅多已失效。
  Future<({AiWebSearch web, List<String> urls, Map<String, String> repoByUrl})> _discoverSourceUrls(
    void Function(String) onStatus, {
    bool subscriptionOnly = false,
  }) async {
    final web = AiWebSearch(tavilyKey: config.tavilyKey);
    final candidateUrls = <String>[];
    final seenUrls = <String>{};
    final repoByUrl = <String, String>{};
    final inspectedRepos = <String>{};

    Future<void> inspectProjects(List<AiWebResult> projects, {required int limit, int? perGroupLimit}) async {
      // 按项目最近更新时间排（归档沉底），不按星数：星高但
      // 长期不维护的项目订阅链接多已失效，校验也过不了。
      // 相关性分只作同更新时间的次序。
      final ranked = projects.where((r) => r.origin == 'github' && !inspectedRepos.contains(r.url)).toList()
        ..sort((a, b) {
          if (a.archived != b.archived) return a.archived ? 1 : -1;
          final byUpdated = (b.pushedAt ?? DateTime(2000)).compareTo(a.pushedAt ?? DateTime(2000));
          if (byUpdated != 0) return byUpdated;
          return AiWebSearch.githubProjectScore(b).compareTo(AiWebSearch.githubProjectScore(a));
        });
      // 订阅管理两协议都要有项目进检查名单：按组各取最近更新的
      // 项目，不能让一组把检查名额占满、另一组根本没被抽链接。
      final List<AiWebResult> batch;
      if (perGroupLimit == null) {
        batch = ranked.take(limit).toList();
      } else {
        final takenPerGroup = <int, int>{};
        batch = [
          for (final project in ranked)
            if ((takenPerGroup[project.queryRank] = (takenPerGroup[project.queryRank] ?? 0) + 1) <= perGroupLimit) project,
        ].take(limit).toList();
      }
      // 分批并行抽链接（README raw + 文件树），并发 4 防撞
      // GitHub 未登录限额；结果保持项目排序入池。
      final perProject = <List<String>>[];
      for (var start = 0; start < batch.length; start += 4) {
        perProject.addAll(
          await Future.wait(
            batch.skip(start).take(4).map((project) async {
              try {
                return await web.githubProjectCandidateUrls(project);
              } catch (e) {
                LogUtil.v('AI 抽 GitHub 项目订阅链接失败 ${project.title}: $e');
                return <String>[];
              }
            }),
          ),
        );
      }
      for (var i = 0; i < batch.length; i++) {
        inspectedRepos.add(batch[i].url);
        // 每项目最多 3 条链接进候选池：一个 hghub 项目文件树里
        // 有几十个插件 .js，不限量会把候选池灌满截断，
        // 另一协议的订阅链接根本进不了池——此前只出 2 条的根源。
        for (final url in perProject[i].take(3)) {
          // 记住链接出自哪个 GitHub 项目（作者/仓库名），
          // 订阅长条展示作者信息靠它，外部链接也不丢归属。
          repoByUrl.putIfAbsent(url, () => batch[i].title);
          if (seenUrls.add(url)) candidateUrls.add(url);
        }
      }
    }

    onStatus('正在 GitHub 寻找影视订阅项目…');
    await inspectProjects(
      await web.searchGithub(
        subscriptionOnly
            ? const ['hghub-plugin', 'libretv-sources']
            : const ['hghub-plugin', 'libretv-sources', '点播源 订阅', 'tvbox 配置', '影视仓 接口', '采集接口 订阅'],
        sorts: const ['updated', 'updated', 'updated', 'updated', 'updated', 'updated'],
        perPage: subscriptionOnly ? 30 : 10,
      ),
      limit: subscriptionOnly ? 24 : 14,
      perGroupLimit: subscriptionOnly ? 12 : null,
    );
    if (candidateUrls.length < (subscriptionOnly ? 8 : 6)) {
      // 换一组同义叫法再找一轮项目（仍只在 GitHub）。
      onStatus('正在 GitHub 换一组叫法继续寻找订阅项目…');
      await inspectProjects(
        await web.searchGithub(
          subscriptionOnly
              ? const ['HGhub 插件', 'LibreTV 影视源']
              : const ['HGhub 插件', 'LibreTV 影视源', '视频源 订阅', 'tvbox 接口', '影视仓 配置', 'sources cms 影视'],
          sorts: const ['updated', 'updated', 'updated', 'updated', 'updated', 'updated'],
          perPage: subscriptionOnly ? 30 : 10,
        ),
        limit: 16,
        perGroupLimit: subscriptionOnly ? 8 : null,
      );
    }
    // 排除本地已添加：链接归一后相同，或候选出自已添加订阅的
    // 同一 GitHub 项目（同项目另一条链接也不再推荐）。
    final existing = {
      for (final sub in PluginStore.loadSubscriptions()) AiWebSearch.canonicalSubscriptionUrl(sub.url).replaceFirst(RegExp(r'/$'), ''),
    };
    final existingRepos = {
      for (final sub in PluginStore.loadSubscriptions())
        if (_githubRepoKey(AiWebSearch.canonicalSubscriptionUrl(sub.url)).isNotEmpty)
          _githubRepoKey(AiWebSearch.canonicalSubscriptionUrl(sub.url)),
    };
    final fresh = candidateUrls.where((url) {
      if (!AiWebSearch.isPublicHttpUrl(url)) return false;
      if (existing.contains(AiWebSearch.canonicalSubscriptionUrl(url).replaceFirst(RegExp(r'/$'), ''))) return false;
      final repo = (repoByUrl[url] ?? _githubRepoKey(url)).toLowerCase();
      return repo.isEmpty || !existingRepos.contains(repo);
    });
    // 订阅管理候选池保持项目最近更新顺序（发现顺序即更新序），
    // 不再按链接形态协议优先重排截断；找临时源仍协议优先。
    final urls = (subscriptionOnly ? fresh.toList() : _protocolFirst(fresh)).take(subscriptionOnly ? 72 : 18).toList();
    LogUtil.v('AI GitHub 找订阅项目：检查 ${inspectedRepos.length} 个项目，候选 ${urls.length} 条');
    return (web: web, urls: urls, repoByUrl: repoByUrl);
  }

  /// GitHub 仓库标识（owner/repo），非 GitHub 地址返回空。
  /// 订阅候选按项目排名取前 2 时用它去重，同一仓库只占一个名额。
  String _githubRepoKey(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null) return '';
    final host = uri.host.toLowerCase();
    if (host != 'raw.githubusercontent.com' && host != 'github.com' && host != 'gist.githubusercontent.com') return '';
    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segments.length < 2) return '';
    return '${segments[0].toLowerCase()}/${segments[1].toLowerCase()}';
  }

  ({String owner, String repo}) _repoPartsOf(String ownerRepo) {
    final parts = ownerRepo.split('/');
    if (parts.length < 2) return (owner: '', repo: '');
    return (owner: parts[0], repo: parts.sublist(1).join('/'));
  }

  /// 订阅管理：只找源、校验、展示候选，不搜影片、不自动添加。
  /// 返回 4-5 条：hghub-plugin / LibreTV 两协议项目按最近更新
  /// 排序校验，每条来自不同项目（一项目只出一条），
  /// 本地已添加的在发现层已排除。
  Future<Map<String, dynamic>> _findSubscriptionSources(
    Map<String, dynamic> args,
    void Function(List<AiResultItem>) onResults,
    void Function(String) onStatus,
  ) async {
    if (!config.webSearchEnabled) return {'ok': false, 'error': '联网找源已在 AI 设置里关闭'};
    final discovered = await _discoverSourceUrls(onStatus, subscriptionOnly: true);
    if (discovered.urls.isEmpty) {
      _tempCandidates = [];
      _setResults([], onResults);
      return {'ok': true, 'count': 0, 'message': '没有找到新的可用订阅候选（已添加的已排除），可稍后重试'};
    }
    // 项目标识：链接出自哪个 GitHub 项目优先，外部链接退回
    // 链接自身仓库/地址。一项目只取一条，校验失败才试同项目
    // 下一条链接，成功后该项目其余链接全部跳过。
    String projectKeyOf(String url) {
      final repo = (discovered.repoByUrl[url] ?? '').trim().toLowerCase();
      if (repo.isNotEmpty) return repo;
      final key = _githubRepoKey(url);
      return key.isNotEmpty ? key : url.toLowerCase();
    }

    final validated = <_TempCandidate>[];
    final takenProjects = <String>{};
    // 分批并行校验（批内保持最近更新顺序取舍），逐个串行校验
    // 失效链接会把等待拖得很长；凑满 5 条即停。
    var cursor = 0;
    while (validated.length < 5 && cursor < discovered.urls.length) {
      final batch = <String>[];
      while (batch.length < 6 && cursor < discovered.urls.length) {
        final url = discovered.urls[cursor++];
        if (!takenProjects.contains(projectKeyOf(url))) batch.add(url);
      }
      if (batch.isEmpty) break;
      onStatus('正在校验订阅候选（已找到 ${validated.length}/5）…');
      final results = await Future.wait(
        batch.map((url) async {
          try {
            return await _validateCandidate(discovered.web, url);
          } catch (e) {
            LogUtil.v('AI 订阅候选校验失败 $url: $e');
            return null;
          }
        }),
      );
      for (var i = 0; i < batch.length && validated.length < 5; i++) {
        final candidate = results[i];
        if (candidate == null) continue;
        final isPlugin = candidate.kind == 'manifest' || candidate.kind == 'plugin';
        final isSourceList = candidate.kind == 'sourceList';
        if (!isPlugin && !isSourceList) continue;
        if (!takenProjects.add(projectKeyOf(batch[i]))) continue;
        validated.add(candidate);
      }
    }
    _tempCandidates = [
      for (var i = 0; i < validated.length; i++)
        _TempCandidate(
          index: i + 1,
          url: validated[i].url,
          name: validated[i].name,
          kind: validated[i].kind,
          sources: validated[i].sources,
        ),
    ];
    final cards = [
      for (final c in _tempCandidates)
        AiResultItem(
          index: c.index,
          kind: AiResultKind.subscription,
          title: c.name,
          sourceName: c.name,
          tempSourceUrl: c.url,
          sourceKind: c.kind,
          repoOwner: _repoPartsOf(discovered.repoByUrl[c.url] ?? _githubRepoKey(c.url)).owner,
          repoName: _repoPartsOf(discovered.repoByUrl[c.url] ?? _githubRepoKey(c.url)).repo,
        ),
    ];
    _setResults(cards, onResults);
    return {
      'ok': true,
      'count': cards.length,
      'candidates': [
        for (final c in _tempCandidates)
          {
            'index': c.index,
            'name': c.name,
            'kind': c.kind,
            'priority': _sourcePriority(c.kind),
            'sourceCount': c.sources.length,
            'host': Uri.tryParse(c.url)?.host ?? '',
          },
      ],
      'message': cards.isEmpty
          ? '候选链接校验都没通过，暂时没有可添加的订阅源'
          : '已展示 ${cards.length} 条订阅候选卡组，尚未添加。只简短问用户加哪几条还是全加，'
                '不要念候选名称/作者/源类型，不要逐个介绍；确认后 save_temp_source。不要搜索影片。',
    };
  }

  /// 联网找源检索：候选按顺序逐个校验、候选内多源拼凑，
  /// 首个有命中的候选直接出卡：超过 10 组优先取前 10 组
  /// （上屏 5 + 预留 5），不足 10 组有几组算几组全部进
  /// 卡组，不跨候选补足到 10。
  Future<Map<String, dynamic>> _findSourcesOnline(
    String query,
    void Function(List<AiResultItem>) onResults,
    void Function(String) onStatus,
  ) async {
    final q = query.trim();
    if (q.isEmpty) return {'ok': false, 'error': '作品名为空'};
    if (_isGenericQuery(q)) return _genericQueryError;
    if (!config.webSearchEnabled) return {'ok': false, 'error': '联网找源已在 AI 设置里关闭'};
    final variants = _queryVariants(q);
    var matchedQuery = '';
    var attempted = variants;
    final validated = <_TempCandidate>[];

    Map<String, dynamic> finish(List<({VodSourceSession session, VodItem item, String? tempSourceUrl, String sourceKind})> hits) {
      final cards = _toCards(hits, query: q, queries: variants);
      _tempCandidates = validated;
      if (cards.isEmpty) {
        _setResults([], onResults);
        return {
          'ok': true,
          'count': 0,
          'candidates': [
            for (final c in _tempCandidates)
              {
                'index': c.index,
                'name': c.name,
                'kind': c.kind,
                'priority': _sourcePriority(c.kind),
                'sourceCount': c.sources.length,
                'host': Uri.tryParse(c.url)?.host ?? '',
              },
          ],
          'searchedQueries': attempted,
          'matchedQuery': '',
          'message': validated.isEmpty
              ? '候选链接校验都没通过（不是可用影视源或已失效）'
              : '按顺序校验了 ${validated.length} 个可用候选源并逐个多轮搜索，都没命中「$q」；用户想留着可用 save_temp_source 保存',
        };
      }
      _setResults(cards, onResults);
      final shown = lastResults;
      onStatus(_reserveResults.isEmpty ? '找到 ${cards.length} 条，上屏 ${shown.length} 个' : '找到 ${cards.length} 条，上屏 ${shown.length} 个，其余预留补齐');
      return {
        'ok': true,
        'count': shown.length,
        'reserveCount': _reserveResults.length,
        'results': shown.map((e) => e.toToolJson()).toList(),
        'candidates': [
          for (final c in _tempCandidates)
            {
              'index': c.index,
              'name': c.name,
              'kind': c.kind,
              'priority': _sourcePriority(c.kind),
              'sourceCount': c.sources.length,
              'host': Uri.tryParse(c.url)?.host ?? '',
            },
        ],
        'searchedQueries': attempted,
        'matchedQuery': matchedQuery,
        'message': '找到 ${shown.length} 条可播放结果，已出卡组。只简短问用户选哪个（说编号或点卡片），不要念片名/源名/源类型，不要逐个介绍；用户确认后 play_media。',
      };
    }

    final discovered = await _discoverSourceUrls(onStatus);
    final web = discovered.web;
    final urls = discovered.urls;
    if (urls.isEmpty) {
      return {'ok': true, 'count': 0, 'message': '检索结果里没有像订阅源的链接'};
    }

    for (final url in urls) {
      onStatus('正在校验候选源（第 ${validated.length + 1} 个）…');
      _TempCandidate? candidate;
      try {
        // 候选内多取几源进池：要拼满 10 个不同播放源，
        // 只取前 16 个时成人/解析器/无命中一过滤就拼不满。
        candidate = await _validateCandidate(web, url, maxDeclaredSources: 32);
      } catch (e) {
        LogUtil.v('AI 候选源校验失败 $url: $e');
      }
      if (candidate == null) continue;
      final indexed = _TempCandidate(
        index: validated.length + 1,
        url: candidate.url,
        name: candidate.name,
        kind: candidate.kind,
        sources: candidate.sources,
      );
      validated.add(indexed);
      onStatus('正在「${indexed.name}」里搜索「$q」…');
      final searched = await _searchSourcesWithFallback(
        indexed.sources,
        variants,
        tempUrlBySourceId: {for (final src in indexed.sources) src.id: indexed.url},
        tempKindBySourceId: {for (final src in indexed.sources) src.id: indexed.kind},
        onStatus: onStatus,
      );
      matchedQuery = searched.matchedQuery;
      attempted = searched.attempted;
      // 首个有命中的候选直接出卡，不足 10 组不跨候选补足。
      if (searched.hits.isNotEmpty) return finish(searched.hits);
    }
    return finish(const []);
  }

  /// 按 URL 形态推测协议优先级：manifest/插件 > sources 源列表 >
  /// sites/站点配置 > 采集接口 > 未知。同级保持项目质量顺序。
  int _guessedPriority(String url) {
    final lower = url.toLowerCase();
    if (lower.contains('manifest') || lower.contains('plugin') || lower.endsWith('.js')) return 1;
    if (lower.contains('sources')) return 2;
    if (lower.contains('tvbox') || lower.contains('sites') || lower.contains('config')) return 3;
    if (isCmsApiUrl(url) || lower.contains('cms') || lower.contains('api.php')) return 4;
    return 5;
  }

  List<String> _protocolFirst(Iterable<String> urls) {
    final list = urls.toList();
    final order = {for (var i = 0; i < list.length; i++) list[i]: i};
    list.sort((a, b) {
      final byPriority = _guessedPriority(a).compareTo(_guessedPriority(b));
      if (byPriority != 0) return byPriority;
      // 同协议内保持发现顺序（项目质量排序），不再二次打乱。
      return order[a]!.compareTo(order[b]!);
    });
    return list;
  }

  /// GitHub 地址稳定排前，其余保持原序。
  List<String> _githubFirst(Iterable<String> urls) {
    final github = <String>[];
    final rest = <String>[];
    for (final url in urls) {
      (GithubProxy.isGithubUrl(url) ? github : rest).add(url);
    }
    return [...github, ...rest];
  }

  /// 轻量校验候选（只验不存）：下载内容判形态——插件清单/单插件/
  /// 采集清单/单采集接口；直播列表与普通网页拒绝。
  /// 成人源过滤：采集源看 isAdult 标记；插件源下载读 meta 确认
  /// mature/kind（未确认不放行，与 allSources 口径一致），解析器剔除。
  Future<_TempCandidate?> _validateCandidate(AiWebSearch web, String url, {int maxDeclaredSources = 6}) async {
    if (isCmsApiUrl(url)) {
      final parse = singleCmsSubscription(url);
      final categories = await CmsCollectionClient(parse.sources.first).categories().timeout(_searchTimeout);
      if (categories.isEmpty) return null;
      return _TempCandidate(index: -1, url: url, name: parse.name, kind: 'cmsApi', sources: _cmsSources(parse));
    }
    final content = await web.fetchText(url);
    final head = content.trimLeft();
    // 单插件 JS
    if (head.contains('export const meta') || head.contains('export default')) {
      final meta = PluginRuntime.readMeta(content);
      if (meta.mature || meta.kind == 'resolver') return null;
      return _TempCandidate(
        index: -1,
        url: url,
        name: meta.name,
        kind: 'plugin',
        sources: [
          PluginSourceInfo(
            id: meta.id,
            name: meta.name,
            version: meta.version,
            url: url,
            mature: false,
            matureKnown: true,
            kind: meta.kind,
            kindKnown: true,
          ),
        ],
      );
    }
    if (!head.startsWith('{') && !head.startsWith('[')) return null;
    // 采集源清单
    final cms = parseCmsSubscription(content, baseUrl: url);
    if (cms != null) {
      final sources = _cmsSources(cms);
      if (sources.isEmpty) return null;
      // 按清单形态分协议种类：sources 源列表优先于 sites 站点配置，
      // 裸数组等其余采集清单按最低档。
      final kind = RegExp(r'"sources"\s*:').hasMatch(content)
          ? 'sourceList'
          : RegExp(r'"sites"\s*:').hasMatch(content)
          ? 'siteList'
          : 'cmsList';
      return _TempCandidate(
        index: -1,
        url: url,
        name: cms.name.isNotEmpty ? cms.name : (Uri.tryParse(url)?.host ?? url),
        kind: kind,
        sources: sources,
      );
    }
    // 插件清单
    dynamic decoded;
    try {
      decoded = jsonDecode(content);
    } catch (_) {
      return null;
    }
    if (decoded is! Map || decoded['plugins'] is! List) return null;
    final base = Uri.parse(url);
    final declared = <PluginSourceInfo>[];
    for (final entry in (decoded['plugins'] as List).whereType<Map>()) {
      final id = entry['id']?.toString().trim() ?? '';
      final rawUrl = entry['url']?.toString().trim() ?? '';
      if (id.isEmpty || rawUrl.isEmpty) continue;
      final resolved = base.resolve(rawUrl).toString();
      if (!AiWebSearch.isPublicHttpUrl(resolved)) continue;
      declared.add(
        PluginSourceInfo(
          id: id,
          name: entry['name']?.toString().trim().isNotEmpty == true ? entry['name'].toString().trim() : id,
          version: entry['version']?.toString() ?? '',
          url: resolved,
        ),
      );
      if (declared.length >= maxDeclaredSources) break;
    }
    if (declared.isEmpty) return null;
    // 逐源下载插件读 meta 确认成人/kind，未确认或成人的不进临时搜索。
    // 并行下载但按清单顺序收集，源顺序不被完成先后打乱。
    final checked = await Future.wait(
      declared.map((source) async {
        try {
          final js = await web.fetchText(source.url);
          final meta = PluginRuntime.readMeta(js);
          if (meta.mature || meta.kind == 'resolver') return null;
          return source.copyWith(
            name: meta.name.isNotEmpty ? meta.name : source.name,
            mature: false,
            matureKnown: true,
            kind: meta.kind,
            kindKnown: true,
          );
        } catch (e) {
          LogUtil.v('AI 临时源插件 meta 读取失败 ${source.name}: $e');
          return null;
        }
      }),
    );
    final confirmed = [for (final source in checked) ?source];
    if (confirmed.isEmpty) return null;
    final name = (decoded['name'] ?? decoded['title'])?.toString().trim() ?? '';
    return _TempCandidate(
      index: -1,
      url: url,
      name: name.isNotEmpty ? name : (Uri.tryParse(url)?.host ?? url),
      kind: 'manifest',
      sources: confirmed,
    );
  }

  List<PluginSourceInfo> _cmsSources(CmsSubscriptionParse parse) => [
    for (final s in parse.sources)
      if (!s.isAdult && AiWebSearch.isPublicHttpUrl(s.apiUrl))
        PluginSourceInfo(
          id: s.stableId,
          name: s.name,
          url: s.apiUrl,
          mature: false,
          matureKnown: true,
          kind: 'source',
          kindKnown: true,
          engine: 'cms',
          detailUrl: s.detailUrl,
          apiFormat: s.format == CmsApiFormat.xml ? 'xml' : 'json',
        ),
  ];

  Future<Map<String, dynamic>> _saveTempSource(
    Map<String, dynamic> args,
    void Function(List<AiResultItem>) onResults,
    void Function(String) onStatus,
  ) async {
    final indexes = <int>{
      if (args['index'] is num) (args['index'] as num).toInt(),
      if (int.tryParse('${args['index'] ?? ''}') != null) int.parse('${args['index']}'),
      if (args['indexes'] is List)
        for (final value in args['indexes'] as List)
          if (value is num) value.toInt(),
    }.toList()..sort();
    if (indexes.isEmpty && args['all'] == true) indexes.addAll(pendingSubscriptionIndexes);
    if (indexes.isEmpty) return {'ok': false, 'error': '缺少编号'};
    // 添加前无任何订阅时，第一个添加成功的自动设为使用中
    // （与手动添加首个订阅规则一致）；已有订阅不抢激活。
    final isFirst = !SubscriptionAddUtil.hasAnySubscription;
    String? firstSavedUrl;
    final saved = <String>[];
    final failed = <int>[];
    var skipped = 0;
    for (final index in indexes) {
      String? url;
      var name = '';
      final at = index - 1;
      if (at >= 0 && at < lastResults.length && lastResults[at].tempSourceUrl != null) {
        url = lastResults[at].tempSourceUrl;
        name = lastResults[at].isSubscription ? lastResults[at].title : lastResults[at].sourceName;
      } else if (at >= 0 && at < _tempCandidates.length) {
        url = _tempCandidates[at].url;
        name = _tempCandidates[at].name;
      }
      if (url == null || !AiWebSearch.isPublicHttpUrl(url)) {
        failed.add(index);
        continue;
      }
      onStatus('正在添加订阅源（${saved.length + failed.length + 1}/${indexes.length}）…');
      final result = await PluginStore.tryAddVodSubscription(url);
      if (result < 0) {
        failed.add(index);
      } else {
        skipped += result;
        firstSavedUrl ??= url;
        saved.add(name.isEmpty ? '第 $index 条' : name);
        // 订阅卡原地更新已添加状态，不退场消失。
        if (at >= 0 && at < lastResults.length && lastResults[at].isSubscription) {
          lastResults[at].added = true;
        }
      }
    }
    if (saved.isEmpty) return {'ok': false, 'error': '没有添加成功，候选可能已失效'};
    if (isFirst && firstSavedUrl != null) await PluginStore.activateVod(firstSavedUrl);
    PluginStore.subscriptionsVersion.value++;
    if (lastResults.isNotEmpty && lastResults.first.isSubscription) {
      onResults(List.of(lastResults));
    }
    return {
      'ok': true,
      'saved': saved,
      'savedCount': saved.length,
      'failedIndexes': failed,
      'skipped': skipped,
      'message': '已添加 ${saved.length} 条影视订阅：${saved.join('、')}${isFirst ? '，第一个已设为使用中' : ''}。不要顺带搜索影片。',
    };
  }

  // ---- 播放控制 / 资料库 / 打开页面 ----

  Future<Map<String, dynamic>> _playbackControl(Map<String, dynamic> args) async {
    final action = args['action']?.toString() ?? '';
    if (action == 'get_context') {
      final ctx = AiPlaybackBus.context;
      return ctx == null ? {'ok': false, 'error': '当前没有正在播放的内容'} : {'ok': true, 'context': ctx.toJson()};
    }
    if (action == 'favorite_current') return _libraryAction({'action': 'favorite_current'}, (_) {});
    final result = await AiPlaybackBus.dispatch(action, args);
    final ctx = AiPlaybackBus.context;
    return {...result, if (ctx != null) 'context': ctx.toJson()};
  }

  Future<Map<String, dynamic>> _libraryAction(Map<String, dynamic> args, void Function(List<AiResultItem>) onResults) async {
    final action = args['action']?.toString() ?? '';
    final index = (args['index'] as num?)?.toInt() ?? int.tryParse('${args['index'] ?? ''}');
    AiResultItem? card;
    if (index != null && index >= 1 && index <= lastResults.length) card = lastResults[index - 1];
    switch (action) {
      case 'favorite_current':
        final r = await AiPlaybackBus.dispatch('favorite_current', const {});
        final fc = r['favoriteContext'];
        if (r['ok'] != true || fc is! Map) return r;
        await VodFavorites.add(
          FavoriteEntry(
            sourceId: '${fc['sourceId'] ?? ''}',
            sourceName: '${fc['sourceName'] ?? ''}',
            mediaId: '${fc['mediaId'] ?? ''}',
            title: '${fc['title'] ?? ''}',
            cover: '${fc['cover'] ?? ''}',
          ),
        );
        return {'ok': true, 'message': '已收藏《${fc['title'] ?? ''}》'};
      case 'favorite_card':
      case 'unfavorite_card':
        if (card?.session == null || card?.item == null) return {'ok': false, 'error': '请指明要收藏的卡片编号'};
        final entry = FavoriteEntry(
          sourceId: card!.session!.info.id,
          sourceName: card.session!.name,
          mediaId: card.item!.id,
          title: card.item!.title,
          cover: card.cover,
        );
        if (action == 'favorite_card') {
          await VodFavorites.add(entry);
          return {'ok': true, 'message': '已收藏《${entry.title}》'};
        }
        await VodFavorites.remove(entry.sourceId, entry.mediaId);
        return {'ok': true, 'message': '已取消收藏《${entry.title}》'};
      case 'delete_history_card':
        if (card?.session == null || card?.item == null) return {'ok': false, 'error': '请指明要删除的历史卡片编号'};
        await PlaybackHistory.remove(card!.session!.info.id, card.item!.id);
        return {'ok': true, 'message': '已删除《${card.title}》的观看记录'};
      case 'clear_history':
        await PlaybackHistory.clear();
        return {'ok': true, 'message': '观看历史已清空'};
      case 'clear_favorites':
        await VodFavorites.clear();
        return {'ok': true, 'message': '收藏已清空'};
      case 'list_search_history':
        return {'ok': true, 'searchHistory': VodSearchHistory.all()};
      case 'delete_search_history':
        final word = args['value']?.toString().trim() ?? '';
        if (word.isEmpty) return {'ok': false, 'error': '请指明要删除的搜索词'};
        await VodSearchHistory.remove(word);
        return {'ok': true, 'message': '已删除搜索记录「$word」'};
      case 'clear_search_history':
        await VodSearchHistory.clear();
        return {'ok': true, 'message': '搜索历史已清空'};
      default:
        return {'ok': false, 'error': '未知 action: $action'};
    }
  }

  Future<Map<String, dynamic>> _openPage(BuildContext ctx, String page) async {
    final navigator = Navigator.of(ctx);
    // 目标页走路由栈：对话缩成小悬浮按钮露出它。
    AiAssistantOverlay.instance.closeConversation();
    switch (page) {
      case 'settings':
        navigator.push(MaterialPageRoute(builder: (_) => const SettingPage()));
        return {'ok': true, 'opened': 'settings'};
      case 'subscriptions':
        navigator.push(MaterialPageRoute(builder: (_) => const SettingPage(openSubscriptionManagement: true)));
        return {'ok': true, 'opened': 'subscriptions'};
      case 'ai_settings':
        navigator.push(MaterialPageRoute(fullscreenDialog: true, builder: (_) => const AiSettingPage()));
        return {'ok': true, 'opened': 'ai_settings'};
      case 'remote':
        navigator.push(MaterialPageRoute(builder: (_) => const SettingPage()));
        return {'ok': true, 'opened': 'settings', 'message': '已打开设置，远程配置在设置里；也可直接让我查看/应用/删除远程配置'};
      case 'live_home':
        // 回直播要真切首页：把使用中的直播源激活，影视首页
        // 才会换成直播首页，只 pop 回去仍停在影视首页。
        if (M3uUtil.liveSubscriptionsSync().isEmpty) {
          return {'ok': false, 'error': '还没有直播源，说个频道名我去联网找源添加，或让我添加直播源'};
        }
        await PluginStore.activateLive();
        navigator.popUntil((route) => route.isFirst);
        return {'ok': true, 'opened': page, 'message': '已切到直播首页'};
      case 'vod_home':
        if (PluginStore.activeVodUrl.isEmpty) {
          return {'ok': false, 'error': '还没有影视订阅，先添加影视订阅源'};
        }
        await PluginStore.activateVod(PluginStore.activeVodUrl);
        navigator.popUntil((route) => route.isFirst);
        return {'ok': true, 'opened': page, 'message': '已切到影视首页'};
      case 'favorites':
      case 'history':
        navigator.popUntil((route) => route.isFirst);
        return {'ok': true, 'opened': page, 'message': '已回到首页，收藏/历史在影视首页栏目里'};
      default:
        return {'ok': false, 'error': '未知页面: $page'};
    }
  }

  static bool? _parseBool(dynamic value) => switch ('${value ?? ''}'.trim().toLowerCase()) {
    'on' || 'true' || '1' || '开' || '开启' || '打开' => true,
    'off' || 'false' || '0' || '关' || '关闭' => false,
    _ => null,
  };

  // ---- 应用配置 ----

  Future<Map<String, dynamic>> _appConfig(
    BuildContext ctx,
    String action,
    dynamic value,
    void Function(String) onStatus, {
    dynamic extra,
  }) async {
    ThemeProvider? theme;
    try {
      theme = ctx.read<ThemeProvider>();
    } catch (_) {
      theme = null;
    }
    final wanted = value?.toString().trim() ?? '';
    switch (action) {
      case 'get_settings':
        return {
          'ok': true,
          'version': AppVersion.version,
          'themeColor': theme?.themeColor.name ?? AppTheme.current.name,
          'themeColorId': theme?.themeColorId ?? AppTheme.current.id,
          'themeColors': [
            for (final c in AppTheme.colors) {'id': c.id, 'name': c.name},
          ],
          'fontScale': theme?.textScaleFactor ?? 1.0,
          'fontFamily': theme?.fontFamily ?? 'system',
          'fontDisplayName': theme?.fontDisplayName ?? '',
          'dataProxy': GithubProxy.mode.name,
          'timeoutSwitchLineSec': theme?.timeoutSwitchLine,
          'adSliceFilter': AdSliceFilterUtil.enabled,
          'autoUpdate': theme?.useAutoUpdate,
          'lightVersionCheck': theme?.useLightVersionCheck,
          'leftRightSelect': theme?.useLeftRightSelect,
          'prePlaySerialNum': theme?.prePlaySerialNum,
          'focusSoundLevel': FocusSoundUtil.level.name,
          'remoteConfigLink': theme?.remoteControlLink ?? '',
          'ai': {
            'provider': config.providerId,
            'model': config.model,
            'webSearchEnabled': config.webSearchEnabled,
            'ttsEngine': AiVoice.ttsEngine,
            'ttsVoiceId': AiVoice.selectedVoiceId,
            'edgeVoiceId': AiVoice.edgeVoiceId,
          },
        };
      case 'get_version':
        await AppVersion.init();
        return {'ok': true, 'version': AppVersion.version, 'display': AppVersion.display};
      case 'check_update':
        onStatus('正在检查更新…');
        final entity = await CheckVersionUtil.checkRelease(false, false);
        if (entity == null) return {'ok': true, 'hasUpdate': false, 'version': AppVersion.version, 'message': '已是最新版'};
        if (ctx.mounted) {
          // 更新弹窗走路由层：先缩对话露出它。
          AiAssistantOverlay.instance.closeConversation();
          unawaited(CheckVersionUtil.checkVersion(ctx, false, false));
        }
        return {'ok': true, 'hasUpdate': true, 'latestVersion': entity.latestVersion, 'updateLog': entity.latestMsg ?? ''};
      case 'list_subscriptions':
        return {
          'ok': true,
          'vod': [
            for (final s in PluginStore.loadSubscriptions())
              {
                'name': s.name,
                'url': s.url,
                'active': PluginStore.isVodActive && PluginStore.activeVodUrl == s.url,
                'showMature': PluginStore.showMatureFor(s.url),
                'hasMatureContent': PluginStore.hasMatureContent(s),
                'sources': [
                  for (final src in s.sources)
                    {
                      'id': src.id,
                      'name': src.name,
                      'enabled': PluginStore.isSourceEnabled(s.url, src.id),
                      'mature': src.mature,
                      'matureKnown': src.matureKnown,
                      'kind': src.kind,
                    },
                ],
              },
          ],
          'live': [
            for (final s in M3uUtil.liveSubscriptionsSync())
              {
                'name': Uri.tryParse(s.link ?? '')?.host ?? (s.link ?? ''),
                'url': s.link ?? '',
                'selected': s.selected == true,
                'active': !PluginStore.isVodActive && s.selected == true,
              },
          ],
        };
      case 'set_theme_color':
        final color = AppTheme.colors.where((c) => c.id == wanted || c.name == wanted).firstOrNull;
        if (color == null) return {'ok': false, 'error': '没有这个主题色，可选：${AppTheme.colors.map((c) => c.name).join('、')}'};
        if (theme != null) {
          theme.setThemeColor(color.id);
        } else {
          AppTheme.apply(color.id);
        }
        return {'ok': true, 'themeColor': color.name};
      case 'set_font_scale':
        final scale = switch (value) {
          num n => n.toDouble(),
          '大' || '大一点' || '放大' => (theme?.textScaleFactor ?? 1.0) + 0.2,
          '小' || '小一点' || '缩小' => (theme?.textScaleFactor ?? 1.0) - 0.2,
          '默认' || '恢复默认' => 1.0,
          _ => double.tryParse(wanted),
        };
        if (scale == null) return {'ok': false, 'error': '字号请给倍数（1.0–2.0）或大/小/默认'};
        final clamped = scale.clamp(1.0, 2.0);
        theme?.setTextScale(clamped);
        return {'ok': true, 'fontScale': clamped};
      case 'list_fonts':
        final fonts = await _fetchFonts();
        if (fonts == null) return {'ok': false, 'error': '字体清单拉取失败，检查网络'};
        return {
          'ok': true,
          'fonts': [
            for (final f in fonts) {'name': f.fontName, 'key': f.fontKey},
          ],
          'current': theme?.fontFamily,
        };
      case 'set_font':
      case 'set_font_system':
        if (action == 'set_font_system' || wanted.isEmpty || wanted == '系统' || wanted == 'system' || wanted == '默认') {
          theme?.setFontFamily('system');
          return {'ok': true, 'fontFamily': 'system', 'message': '已切回系统字体'};
        }
        final fonts = await _fetchFonts();
        final font = fonts?.where((f) => f.fontName == wanted || f.fontKey == wanted).firstOrNull;
        if (font == null) return {'ok': false, 'error': '字体清单里没有「$wanted」，先 list_fonts 看看'};
        if (font.fontKey == 'system') {
          theme?.setFontFamily('system', '', font.fontName ?? '');
          return {'ok': true, 'fontFamily': 'system'};
        }
        final fontUrl = '${EnvUtil.fontLink()}/fonts/${font.fontKey}.${font.fontType}';
        onStatus('正在下载字体「${font.fontName}」…');
        final ok = await FontUtil().loadFont(fontUrl, font.fontKey!);
        if (!ok) return {'ok': false, 'error': '字体下载失败，检查网络后重试'};
        theme?.setFontFamily(font.fontKey!, fontUrl, font.fontName ?? '');
        return {'ok': true, 'fontFamily': font.fontKey, 'fontName': font.fontName};
      case 'set_data_proxy':
        final mode = switch (wanted) {
          'off' || '关' || '关闭' => DataProxyMode.off,
          'auto' || '自动' || '开' || '开启' => DataProxyMode.auto,
          _ => null,
        };
        if (mode == null) return {'ok': false, 'error': '数据代理只能设 auto（自动）或 off（关）'};
        if (theme != null) {
          theme.setDataProxyMode(mode);
        } else {
          GithubProxy.setMode(mode);
        }
        return {'ok': true, 'dataProxy': mode.name};
      case 'set_timeout_switch_line':
        final sec = int.tryParse(wanted.replaceAll('s', '').replaceAll('秒', ''));
        if (sec == null || ![5, 10, 15, 20, 30, 60].contains(sec)) {
          return {'ok': false, 'error': '超时切线可选 5/10/15/20/30/60 秒'};
        }
        theme?.setTimeoutSwitchLine(sec);
        return {'ok': true, 'timeoutSwitchLineSec': sec};
      case 'set_ad_filter':
        final on = _parseBool(value);
        if (on == null) return {'ok': false, 'error': '广告切片过滤请给 on/off'};
        AdSliceFilterUtil.setEnabled(on);
        return {'ok': true, 'adSliceFilter': on};
      case 'set_auto_update':
        final on = _parseBool(value);
        if (on == null) return {'ok': false, 'error': '自动更新请给 on/off'};
        theme?.setAutoUpdate(on);
        return {'ok': true, 'autoUpdate': on};
      case 'set_light_version_check':
        final on = _parseBool(value);
        if (on == null) return {'ok': false, 'error': '更新提醒请给 on/off'};
        theme?.setLightVersionCheck(on);
        return {'ok': true, 'lightVersionCheck': on};
      case 'set_left_right_select':
        final on = _parseBool(value);
        if (on == null) return {'ok': false, 'error': '左右选台请给 on/off'};
        theme?.setLeftRightSelect(on);
        return {'ok': true, 'leftRightSelect': on};
      case 'set_pre_play_serial':
        final numValue = int.tryParse(wanted);
        if (numValue == null || numValue < 1) return {'ok': false, 'error': '预播台号请给正整数'};
        theme?.setPrePlaySerialNum(numValue);
        return {'ok': true, 'prePlaySerialNum': numValue};
      case 'set_focus_sound':
        final level = switch (wanted) {
          'off' || '关' || '关闭' => FocusSoundLevel.off,
          'low' || '小' => FocusSoundLevel.low,
          'medium' || '中' => FocusSoundLevel.medium,
          'high' || '大' => FocusSoundLevel.high,
          _ => null,
        };
        if (level == null) return {'ok': false, 'error': '焦点音效可选 关/小/中/大（TV 专属）'};
        FocusSoundUtil.setLevel(level);
        return {'ok': true, 'focusSoundLevel': level.name};
      case 'remote_get':
        return {'ok': true, 'remoteConfigLink': theme?.remoteControlLink ?? '', 'configured': theme?.isOpenRemoteControl ?? false};
      case 'remote_set_link':
        if (!AiWebSearch.isPublicHttpUrl(wanted)) return {'ok': false, 'error': '远程配置链接不是公网 http(s) 地址'};
        theme?.setRemoteControlLink(wanted);
        return {'ok': true, 'message': '远程配置链接已保存，应用前请向用户确认（应用会全量替换订阅）'};
      case 'remote_apply':
        if (!(theme?.isOpenRemoteControl ?? false)) return {'ok': false, 'error': '还没设置远程配置链接'};
        onStatus('正在应用远程配置…');
        final ok = await RemoteUtil.getRemoteData(ctx, force: true);
        return ok ? {'ok': true, 'message': '远程配置已应用'} : {'ok': false, 'error': '远程配置应用失败，链接或配置内容有问题'};
      case 'remote_delete':
        theme?.setRemoteControlLink('');
        return {'ok': true, 'message': '远程配置已删除，当前订阅与设置保持不变'};
      case 'activate_subscription':
        final vod = PluginStore.loadSubscriptions().where((s) => s.url == wanted || s.name == wanted).firstOrNull;
        if (vod != null) {
          await PluginStore.activateVod(vod.url);
          return {'ok': true, 'active': vod.name, 'kind': 'vod'};
        }
        final liveList = await M3uUtil.getLocalData();
        final live = liveList.where((s) => s.link == wanted || (Uri.tryParse(s.link ?? '')?.host ?? '') == wanted).firstOrNull;
        if (live != null) {
          final changedSource = live.selected != true;
          for (final s in liveList) {
            s.selected = identical(s, live);
          }
          await M3uUtil.saveLocalData(liveList);
          if (changedSource) await SpUtil.remove('m3u_cache');
          await PluginStore.activateLive();
          PluginStore.activeNotifier.value++;
          return {'ok': true, 'active': live.link, 'kind': 'live'};
        }
        return {'ok': false, 'error': '没找到这个订阅，先 list_subscriptions 看看'};
      case 'refresh_subscription':
        final vod = PluginStore.loadSubscriptions().where((s) => s.url == wanted || s.name == wanted).firstOrNull;
        if (vod == null) return {'ok': false, 'error': '只支持刷新影视订阅，先 list_subscriptions 看看'};
        onStatus('正在刷新订阅「${vod.name}」…');
        try {
          final skipped = await PluginStore.refreshSubscription(vod.url);
          PluginStore.subscriptionsVersion.value++;
          return {'ok': true, 'refreshed': vod.name, 'skipped': skipped};
        } catch (_) {
          return {'ok': false, 'error': '刷新失败，旧订阅原样保留'};
        }
      case 'set_source_enabled':
        final on = _parseBool(extra);
        if (on == null) return {'ok': false, 'error': 'extra 请给 on/off'};
        for (final sub in PluginStore.loadSubscriptions()) {
          final src = sub.sources.where((e) => e.id == wanted || e.name == wanted).firstOrNull;
          if (src != null) {
            await PluginStore.setSourceEnabled(sub.url, src.id, on);
            return {'ok': true, 'source': src.name, 'enabled': on, 'subscription': sub.name};
          }
        }
        return {'ok': false, 'error': '没找到这个源，先 list_subscriptions 看源名'};
      case 'set_adult_switch':
        final on = _parseBool(extra.isNotEmpty ? extra : value);
        final subName = extra.isNotEmpty ? wanted : '';
        final sub = PluginStore.loadSubscriptions().where((s) => s.url == subName || s.name == subName).firstOrNull;
        if (on == null || sub == null) return {'ok': false, 'error': 'value 给订阅名、extra 给 on/off'};
        await PluginStore.setShowMatureFor(sub.url, on);
        return {'ok': true, 'subscription': sub.name, 'showMature': on};
      case 'add_subscription':
        if (!AiWebSearch.isPublicHttpUrl(wanted)) return {'ok': false, 'error': '订阅链接不是公网 http(s) 地址'};
        onStatus('正在添加订阅…');
        final isFirst = !SubscriptionAddUtil.hasAnySubscription;
        final result = await SubscriptionAddUtil.addOnlineSubscriptionQuiet(wanted, selectLive: isFirst);
        switch (result.outcome) {
          case SubscriptionAddOutcome.addedVod:
            if (isFirst) await PluginStore.activateVod(wanted);
            PluginStore.subscriptionsVersion.value++;
            return {'ok': true, 'added': 'vod', 'skipped': result.skipped};
          case SubscriptionAddOutcome.addedLive:
            if (isFirst) await PluginStore.activateLive();
            PluginStore.subscriptionsVersion.value++;
            return {'ok': true, 'added': 'live'};
          case SubscriptionAddOutcome.exists:
            return {'ok': true, 'added': 'exists', 'message': '这个订阅已经添加过了'};
          case SubscriptionAddOutcome.invalid:
            return {'ok': false, 'error': '链接无效'};
        }
      case 'delete_subscription':
        if (wanted.isEmpty) return {'ok': false, 'error': '请指明要删除的订阅（名称或链接）'};
        final vod = PluginStore.loadSubscriptions().where((s) => s.url == wanted || s.name == wanted).firstOrNull;
        if (vod != null) {
          await PluginStore.removeSubscription(vod.url);
          await SubscriptionAddUtil.reconcileActiveAfterDelete();
          PluginStore.subscriptionsVersion.value++;
          return {'ok': true, 'deleted': vod.name, 'kind': 'vod'};
        }
        final live = M3uUtil.liveSubscriptionsSync()
            .where((s) => s.link == wanted || (Uri.tryParse(s.link ?? '')?.host ?? '') == wanted)
            .firstOrNull;
        if (live?.link != null) {
          final error = await SubscriptionAddUtil.deleteSubscriptionLink(live!.link!);
          if (error != null) return {'ok': false, 'error': error};
          PluginStore.subscriptionsVersion.value++;
          return {'ok': true, 'deleted': live.link, 'kind': 'live'};
        }
        return {'ok': false, 'error': '没找到这个订阅，先 list_subscriptions 看看'};
      case 'ai_get_config':
        return {
          'ok': true,
          'provider': config.providerId,
          'providers': [
            for (final t in AiConfig.templates)
              {'id': t.id, 'name': t.name, 'configured': AiConfig.loadProviderSync(t.id).apiKey.isNotEmpty},
          ],
          'model': config.model,
          'webSearchEnabled': config.webSearchEnabled,
          'tavilyConfigured': config.tavilyKey.isNotEmpty,
          'ttsEngine': AiVoice.ttsEngine,
          'ttsVoiceId': AiVoice.selectedVoiceId,
          'edgeVoiceId': AiVoice.edgeVoiceId,
        };
      case 'ai_set_provider':
        final wantedLower = wanted.toLowerCase();
        final template = AiConfig.templates
            .where((t) => t.id == wantedLower || t.name.toLowerCase() == wantedLower || wanted.isNotEmpty && t.name.contains(wanted))
            .firstOrNull;
        if (template == null) return {'ok': false, 'error': '供应商可选：${AiConfig.templates.map((t) => t.name).join('、')}'};
        final target = AiConfig.loadProviderSync(template.id);
        if (target.apiKey.isEmpty) {
          return {'ok': false, 'error': '${template.name} 还没填 API Key，先去模型配置页填写，Key 不能经对话传入'};
        }
        config = target;
        await config.save();
        return {'ok': true, 'provider': template.id, 'model': config.model};
      case 'ai_set_model':
        if (wanted.isEmpty) return {'ok': false, 'error': '请给模型名'};
        config = config.copyWith(model: wanted);
        await config.save();
        return {'ok': true, 'model': wanted};
      case 'ai_set_web_search':
        final on = _parseBool(value);
        if (on == null) return {'ok': false, 'error': '联网找源请给 on/off'};
        config = config.copyWith(webSearchEnabled: on);
        await config.save();
        return {'ok': true, 'webSearchEnabled': on};
      case 'ai_list_voices':
        final voices = await AiVoice.listVoices();
        return {
          'ok': true,
          'engine': AiVoice.ttsEngine,
          'voices': [
            for (final v in voices.take(30)) {'id': v.id, 'name': v.name, 'locale': v.locale},
          ],
          'current': AiVoice.selectedVoiceId,
          'edgeVoices': [
            for (final v in AiEdgeTts.voices) {'id': v.id, 'name': v.name, 'locale': v.locale},
          ],
          'currentEdgeVoice': AiVoice.edgeVoiceId,
        };
      case 'ai_set_voice':
        if (wanted == 'edge' || wanted == 'Edge TTS' || wanted == 'Edge') {
          await AiVoice.setTtsEngine('edge');
          return {'ok': true, 'ttsEngine': 'edge', 'edgeVoiceId': AiVoice.edgeVoiceId};
        }
        if (wanted == '系统音色' || wanted == '系统') {
          await AiVoice.setTtsEngine('system');
          return {'ok': true, 'ttsEngine': 'system', 'ttsVoiceId': AiVoice.selectedVoiceId};
        }
        final edgeVoice = AiEdgeTts.voices.where((v) => v.id == wanted || v.name == wanted || v.name.startsWith(wanted)).firstOrNull;
        if (edgeVoice != null && wanted.isNotEmpty) {
          await AiVoice.setEdgeVoiceId(edgeVoice.id);
          await AiVoice.setTtsEngine('edge');
          return {'ok': true, 'ttsEngine': 'edge', 'edgeVoiceId': edgeVoice.id, 'voiceName': edgeVoice.name};
        }
        if (wanted.isEmpty || wanted == '默认' || wanted == '系统默认') {
          await AiVoice.setTtsEngine('system');
          await AiVoice.setSelectedVoiceId('');
          return {'ok': true, 'ttsEngine': 'system', 'ttsVoiceId': '', 'message': '已切回系统默认音色'};
        }
        final voices = await AiVoice.listVoices();
        final voice = voices.where((v) => v.id == wanted || v.name == wanted).firstOrNull;
        if (voice == null) return {'ok': false, 'error': '没有这个音色，先 ai_list_voices 看看（系统音色与 Edge 音色都在里面）'};
        await AiVoice.setTtsEngine('system');
        await AiVoice.setSelectedVoiceId(voice.id);
        return {'ok': true, 'ttsEngine': 'system', 'ttsVoiceId': voice.id, 'voiceName': voice.name};
      default:
        return {'ok': false, 'error': '未知 action: $action'};
    }
  }

  Future<List<FontModel>?> _fetchFonts() async {
    try {
      final res = await HttpUtil().getRequest('${EnvUtil.fontLink()}/font.json', isShowLoading: false);
      final val = res is String ? jsonDecode(res) : res;
      if (val is List) return val.map((e) => FontModel.fromJson(e)).toList();
    } catch (_) {}
    return null;
  }
}
