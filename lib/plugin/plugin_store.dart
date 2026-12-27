import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sp_util/sp_util.dart';

import '../generated/l10n.dart';
import '../util/http_error.dart';
import '../util/http_util.dart';
import '../util/log_util.dart';
import 'plugin_host.dart';
import '../vod/cms_collection/cms_client.dart';
import '../vod/cms_collection/cms_collection.dart';
import 'plugin_models.dart';

enum ActiveSubscriptionKind { live, vod }

/// 当前首页激活订阅的单一事实源。
///
/// 直播订阅自身的 selected 只表示“切回直播时使用哪一条”，影视激活时
/// 它仍可保留；界面上的“使用中”必须结合这里的 kind 判断，避免直播和
/// 影视同时显示使用中。
class ActiveSubscriptionState {
  final ActiveSubscriptionKind kind;
  final String vodUrl;

  const ActiveSubscriptionState({required this.kind, this.vodUrl = ''});

  factory ActiveSubscriptionState.fromStored(String? type, String? vodUrl) {
    return ActiveSubscriptionState(kind: type == 'vod' ? ActiveSubscriptionKind.vod : ActiveSubscriptionKind.live, vodUrl: vodUrl ?? '');
  }

  bool get isVod => kind == ActiveSubscriptionKind.vod;

  bool isLiveActive({required bool selected}) => kind == ActiveSubscriptionKind.live && selected;

  bool isVodActive(String subscriptionUrl) => kind == ActiveSubscriptionKind.vod && vodUrl == subscriptionUrl;
}

/// 影视插件订阅的本地存储与下载：订阅列表、插件文件缓存、每订阅成人内容开关。
class PluginStore {
  PluginStore._();

  static const _subscriptionsKey = 'vod_plugin_subscriptions';
  static const _showMatureBySubscriptionKey = 'vod_show_mature_by_subscription';
  static const _activeKindKey = 'active_subscription_type'; // live / vod
  static const _activeVodUrlKey = 'active_vod_subscription_url';
  static const _sourceEnabledKey = 'vod_source_enabled';

  /// 首页动态切换信号：激活直播/影视订阅时通知首页重建。
  static final ValueNotifier<int> activeNotifier = ValueNotifier(0);

  /// 订阅列表变更信号（远程配置全量替换等外部改动）：
  /// 订阅管理页 keep-alive 时靠它重读列表，不显示旧数据。
  static final ValueNotifier<int> subscriptionsVersion = ValueNotifier(0);

  /// 影视订阅刷新代次：刷新当前激活订阅后递增，首页 key 带上它，
  /// 强制影视首页连同各源会话一起重建，吃到刷新后的源列表与插件文件，
  /// 而不是继续用缓存的旧会话。
  static int subscriptionsRevision = 0;

  /// 本次运行内 meta 补齐已失败过的源（订阅地址|源 id|插件地址）。
  /// 失败不落 matureKnown，若不记一笔，每次点源设置/进影视首页都会
  /// 把全部失败源重新下载一遍，看起来像每个源都在发请求；
  /// 记下后本次运行不再重试，重启应用或点刷新（独立路径）才再试。
  static final Set<String> _metaAttemptedThisSession = {};

  /// 进行中的 meta 补齐（key 为订阅地址，空串表示全部订阅）。
  /// 添加订阅后补齐在后台跑，用户马上进影视首页/源设置时共用
  /// 同一个 Future 等结果，不把每个源再请求一遍。
  static final Map<String, Future<void>> _metaInFlight = {};

  static ActiveSubscriptionState get activeState => ActiveSubscriptionState.fromStored(
    SpUtil.getString(_activeKindKey, defValue: 'live'),
    SpUtil.getString(_activeVodUrlKey, defValue: ''),
  );

  static bool get isVodActive => activeState.isVod;
  static String get activeVodUrl => activeState.vodUrl;

  static Future<void> activateLive() async {
    await SpUtil.putString(_activeKindKey, 'live');
    activeNotifier.value++;
  }

  static Future<void> activateVod(String subscriptionUrl) async {
    await SpUtil.putString(_activeKindKey, 'vod');
    await SpUtil.putString(_activeVodUrlKey, subscriptionUrl);
    activeNotifier.value++;
  }

  /// 源开关：默认开启，用户关掉的源不出现在影视首页。
  static Map<String, bool> _sourceEnabled() {
    final raw = SpUtil.getString(_sourceEnabledKey);
    if (raw == null || raw.isEmpty) return {};
    try {
      return (jsonDecode(raw) as Map).map((k, v) => MapEntry(k.toString(), v == true));
    } catch (_) {
      return {};
    }
  }

  static bool isSourceEnabled(String subscriptionUrl, String sourceId) => _sourceEnabled()['$subscriptionUrl|$sourceId'] ?? true;

  static Future<void> setSourceEnabled(String subscriptionUrl, String sourceId, bool enabled) async {
    final map = _sourceEnabled();
    map['$subscriptionUrl|$sourceId'] = enabled;
    await SpUtil.putString(_sourceEnabledKey, jsonEncode(map));
    activeNotifier.value++;
  }

  /// 插件用户设置（meta.settings 声明项的值），按插件 id 存一份 JSON Map。
  /// 未存过的键不在 Map 里，插件 hg.settings.get 时回落 meta 声明的
  /// default；所以保存时只写用户实际改过/填了的键，清空的键直接移除，
  /// 不把默认值固化进存储（插件更新改默认值时能跟上）。
  static String _pluginSettingsKey(String pluginId) => 'plugin_settings_$pluginId';

  static Map<String, dynamic> loadPluginSettings(String pluginId) {
    if (pluginId.isEmpty) return {};
    final raw = SpUtil.getString(_pluginSettingsKey(pluginId));
    if (raw == null || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) return decoded.cast<String, dynamic>();
    } catch (_) {}
    return {};
  }

  /// 保存插件用户设置并通知首页重建会话：协议要求改设置后宿主重建
  /// 插件（hg.settings 是加载时快照，没有变更钩子），这里递增代次 +
  /// 激活信号，影视首页连同各源会话一起重建吃到新值。
  static Future<void> savePluginSettings(String pluginId, Map<String, dynamic> values) async {
    if (pluginId.isEmpty) return;
    if (values.isEmpty) {
      await SpUtil.remove(_pluginSettingsKey(pluginId));
    } else {
      await SpUtil.putString(_pluginSettingsKey(pluginId), jsonEncode(values));
    }
    notifyPluginRuntimeChanged();
  }

  /// 插件运行时状态变化（设置保存、登录/退出、ui 动作完成）后
  /// 通知首页重建源会话：工厂可能把设置/令牌缓存在闭包里，
  /// 不重建就吃不到新状态。
  static void notifyPluginRuntimeChanged() {
    subscriptionsRevision++;
    activeNotifier.value++;
  }

  /// 每订阅独立的成人内容开关，默认关闭；旧全局开关不迁移继承，
  /// 安全默认关闭，用户在各订阅源设置里逐个打开。
  static Map<String, bool> _showMatureBySubscription() {
    final raw = SpUtil.getString(_showMatureBySubscriptionKey);
    if (raw == null || raw.isEmpty) return {};
    try {
      return (jsonDecode(raw) as Map).map((k, v) => MapEntry(k.toString(), v == true));
    } catch (_) {
      return {};
    }
  }

  static bool showMatureFor(String subscriptionUrl) => _showMatureBySubscription()[subscriptionUrl] ?? false;

  static Future<void> setShowMatureFor(String subscriptionUrl, bool value) async {
    final map = _showMatureBySubscription();
    map[subscriptionUrl] = value;
    await SpUtil.putString(_showMatureBySubscriptionKey, jsonEncode(map));
    activeNotifier.value++;
  }

  /// 该订阅是否存在成人内容：已确认成人源，或未确认源
  /// （未确认可能含成人内容，开关关闭时隐藏，需显示开关供用户决定）。
  static bool hasMatureContent(PluginSubscription subscription) => subscription.sources
      .where((source) => !source.isResolver)
      .any((source) => (source.mature && source.matureKnown) || !source.matureKnown);

  static List<PluginSubscription> loadSubscriptions() {
    final raw = SpUtil.getString(_subscriptionsKey);
    if (raw == null || raw.isEmpty) return [];
    try {
      return (jsonDecode(raw) as List).whereType<Map>().map((e) => PluginSubscription.fromJson(e.cast<String, dynamic>())).toList();
    } catch (_) {
      return [];
    }
  }

  static Future<void> saveSubscriptions(List<PluginSubscription> subscriptions) async {
    await SpUtil.putString(_subscriptionsKey, jsonEncode(subscriptions.map((e) => e.toJson()).toList()));
  }

  /// 可用源：指定订阅（默认当前激活的影视订阅）内，源开关开启，
  /// 且成人源在成人开关关闭时隐藏（mature 未确认的也先隐藏，确认后再放行）。
  static List<PluginSourceInfo> allSources({String? subscriptionUrl}) {
    final url = subscriptionUrl ?? activeVodUrl;
    final sources = <PluginSourceInfo>[];
    for (final subscription in loadSubscriptions()) {
      if (url.isNotEmpty && subscription.url != url) continue;
      for (final source in subscription.sources) {
        // 解析器不是影视源，不进源列表/首页。
        if (source.isResolver) continue;
        if (!isSourceEnabled(subscription.url, source.id)) continue;
        if (!showMatureFor(subscription.url) && (source.mature || !source.matureKnown)) continue;
        sources.add(source);
      }
    }
    return sources;
  }

  /// 按源标识在全部订阅里找源（收藏/观看历史跨源打开详情用）。
  ///
  /// 优先顺序：指定订阅 > 当前激活订阅 > 其它订阅；同优先级里
  /// 已开启且可见的源优先。返回源信息与其所在订阅、是否开启、
  /// 是否可见（成人开关关闭时成人/未确认源不可见）；
  /// 找不到（源已被删除）返回 null，调用方提示用户而不是崩溃。
  static ({PluginSourceInfo info, String subscriptionUrl, bool enabled, bool visible})? lookupSource(
    String sourceId, {
    String? preferredSubscriptionUrl,
  }) {
    if (sourceId.isEmpty) return null;
    final candidates = <({PluginSourceInfo info, String subscriptionUrl, bool enabled, bool visible, int rank})>[];
    for (final subscription in loadSubscriptions()) {
      for (final source in subscription.sources) {
        if (source.isResolver) continue;
        if (source.id != sourceId) continue;
        final enabled = isSourceEnabled(subscription.url, source.id);
        final visible = showMatureFor(subscription.url) || (!source.mature && source.matureKnown);
        var rank = 2;
        if (subscription.url == activeVodUrl) rank = 1;
        if (preferredSubscriptionUrl != null && preferredSubscriptionUrl.isNotEmpty && subscription.url == preferredSubscriptionUrl) {
          rank = 0;
        }
        candidates.add((info: source, subscriptionUrl: subscription.url, enabled: enabled, visible: visible, rank: rank));
      }
    }
    if (candidates.isEmpty) return null;
    candidates.sort((a, b) {
      final byRank = a.rank.compareTo(b.rank);
      if (byRank != 0) return byRank;
      final aUsable = a.enabled && a.visible ? 0 : 1;
      final bUsable = b.enabled && b.visible ? 0 : 1;
      return aUsable.compareTo(bUsable);
    });
    final best = candidates.first;
    return (info: best.info, subscriptionUrl: best.subscriptionUrl, enabled: best.enabled, visible: best.visible);
  }

  /// 全部已订阅插件中的解析器候选：流指定 resolverId 的排最前，
  /// 其余按 matches 主机模式匹配度排序（精确 > *.子域 > *）。
  /// 用户在源设置里关掉的解析器不参与。找不到返回空列表。
  static List<PluginSourceInfo> resolverCandidates({String resolverId = '', required String pageUrl}) {
    final host = Uri.tryParse(pageUrl)?.host.toLowerCase() ?? '';
    final scored = <({PluginSourceInfo info, int score})>[];
    for (final subscription in loadSubscriptions()) {
      for (final source in subscription.sources) {
        if (!source.isResolver) continue;
        if (!isSourceEnabled(subscription.url, source.id)) continue;
        if (resolverId.isNotEmpty && source.id == resolverId) {
          scored.add((info: source, score: 100000));
          continue;
        }
        var best = -1;
        for (final pattern in source.matches) {
          final score = _matchScore(pattern, host);
          if (score > best) best = score;
        }
        if (best >= 0) scored.add((info: source, score: best));
      }
    }
    scored.sort((a, b) => b.score.compareTo(a.score));
    // 同一解析器可能在多个订阅里重复出现，按 id+地址去重保序。
    final seen = <String>{};
    return [
      for (final e in scored)
        if (seen.add('${e.info.id}|${e.info.url}')) e.info,
    ];
  }

  /// 主机模式匹配分：不匹配 -1；* 为 0；*.example.com 按后缀长度；
  /// 精确主机最高。*.example.com 只匹配任意子域，不含 example.com 本身。
  static int _matchScore(String rawPattern, String host) {
    if (host.isEmpty) return -1;
    var pattern = rawPattern.trim().toLowerCase();
    pattern = pattern.replaceFirst(RegExp(r'^[a-z][a-z0-9+.-]*://'), '');
    pattern = pattern.split('/').first.split(':').first;
    if (pattern.isEmpty) return -1;
    if (pattern == '*') return 0;
    if (pattern.startsWith('*.')) {
      final suffix = pattern.substring(1); // .example.com
      return host.length > suffix.length && host.endsWith(suffix) ? 1000 + suffix.length : -1;
    }
    return host == pattern ? 10000 + pattern.length : -1;
  }

  /// 补齐源的 mature 标记：未确认的源下载插件读 meta 并缓存文件。
  /// 旧订阅添加时没读 meta，成人源会以 mature=false 漏出，靠这里修正。
  /// 这一步要逐个下载清单内每个插件，源多/网络差时很慢，所以添加
  /// 订阅时只在后台跑、不阻塞添加返回（见 [_ensureSourceMetaInBackground]）；
  /// 真正需要确认结果的影视首页/源设置才 await，且与后台共用同一个
  /// 进行中 Future，不重复请求。最多 8 并发下载。
  /// [subscriptionUrl] 给定时只补这一条订阅，不顺带下载其它订阅的源：
  /// 点某条订阅的源设置，不该触发全部订阅的插件下载。
  /// 是否还有源信息待补齐（与 [_ensureSourceMetaImpl] 同一判定）：
  /// 界面在 await 补齐前先问一句，有待补齐就给用户可见提示，
  /// 别让点击/进首页看起来没反应。已确认源、采集源、本次运行
  /// 已失败过的源都不算待补齐，补齐会零请求直接返回。
  static bool hasPendingSourceMeta({String? subscriptionUrl}) {
    for (final subscription in loadSubscriptions()) {
      if (subscriptionUrl != null && subscription.url != subscriptionUrl) continue;
      for (final source in subscription.sources) {
        if (source.isCms ||
            (source.matureKnown && source.kindKnown) ||
            _metaAttemptedThisSession.contains('${subscription.url}|${source.id}|${source.url}')) {
          continue;
        }
        return true;
      }
    }
    return false;
  }

  static Future<void> ensureSourceMeta({String? subscriptionUrl}) {
    final key = subscriptionUrl ?? '';
    final running = _metaInFlight[key];
    if (running != null) return running;
    late final Future<void> task;
    task = _ensureSourceMetaImpl(subscriptionUrl: subscriptionUrl).whenComplete(() {
      if (identical(_metaInFlight[key], task)) _metaInFlight.remove(key);
    });
    _metaInFlight[key] = task;
    return task;
  }

  static Future<void> _ensureSourceMetaImpl({String? subscriptionUrl}) async {
    final subscriptions = loadSubscriptions();
    for (final subscription in subscriptions) {
      if (subscriptionUrl != null && subscription.url != subscriptionUrl) continue;
      final pending = <PluginSourceInfo>[];
      for (final source in subscription.sources) {
        // 已确认源零请求；本次运行已失败过的源也不再重试。
        // kind 未确认的旧数据也要补读一次 meta（有本地缓存时不发请求），
        // 否则解析器会以默认 source 漏进源列表。
        if (source.isCms ||
            (source.matureKnown && source.kindKnown) ||
            _metaAttemptedThisSession.contains('${subscription.url}|${source.id}|${source.url}')) {
          continue;
        }
        pending.add(source);
      }
      for (var start = 0; start < pending.length; start += 8) {
        final batch = pending.skip(start).take(8);
        final confirmed = <PluginSourceInfo>[];
        await Future.wait([
          for (final source in batch)
            () async {
              try {
                final content = source.localPath.isNotEmpty && await File(source.localPath).exists()
                    ? await File(source.localPath).readAsString()
                    : await _downloadTextWithRetry(source.url);
                final meta = PluginRuntime.readMeta(content);
                final localPath = source.localPath.isNotEmpty ? source.localPath : await _cachePluginFile(meta.id, content);
                confirmed.add(
                  source.copyWith(
                    localPath: localPath,
                    mature: meta.mature,
                    matureKnown: true,
                    kind: meta.kind,
                    matches: meta.matches,
                    kindKnown: true,
                    name: meta.name,
                    // 保留订阅清单给的版本号：刷新时靠它判断源是否变化，
                    // 被 meta 版本覆盖后两者对不上，全部源会被误判为已更新
                    // 而重置未确认、重新下载。
                    version: source.version.isNotEmpty ? source.version : meta.version,
                  ),
                );
              } catch (e) {
                LogUtil.v('影视源 meta 读取失败 ${source.id}: $e');
                _metaAttemptedThisSession.add('${subscription.url}|${source.id}|${source.url}');
              }
            }(),
        ]);
        // 每批确认完就合并落盘：后台补齐期间用户可能删订阅/改开关，
        // 合并时以最新存储为准，只回填仍存在的源的 meta 字段，
        // 不把已删订阅写回来，也不覆盖期间的其它修改。
        if (confirmed.isNotEmpty) await _mergeConfirmedMeta(subscription.url, confirmed);
      }
    }
  }

  /// 把已确认的源 meta 合并进最新存储并通知界面刷新源列表。
  static Future<void> _mergeConfirmedMeta(String subscriptionUrl, List<PluginSourceInfo> confirmed) async {
    final byKey = {for (final source in confirmed) '${source.id}|${source.url}': source};
    var changed = false;
    final next = loadSubscriptions().map((subscription) {
      if (subscription.url != subscriptionUrl) return subscription;
      final sources = subscription.sources.map((source) {
        final meta = byKey['${source.id}|${source.url}'];
        if (meta == null) return source;
        changed = true;
        return source.copyWith(
          localPath: meta.localPath,
          mature: meta.mature,
          matureKnown: true,
          kind: meta.kind,
          matches: meta.matches,
          kindKnown: true,
          name: meta.name,
          version: source.version.isNotEmpty ? source.version : meta.version,
        );
      }).toList();
      return PluginSubscription(
        url: subscription.url,
        name: subscription.name,
        addedAt: subscription.addedAt,
        updatedAt: subscription.updatedAt,
        sources: _dedupeSourceNames(sources),
      );
    }).toList();
    if (!changed) return;
    await saveSubscriptions(next);
    activeNotifier.value++;
  }

  /// 添加订阅后后台补齐 meta：订阅清单下载完即添加成功，逐源下载
  /// 插件读成人/kind 标记不是添加的必要条件（未确认源在成人开关
  /// 关闭时本就隐藏，不会漏出），不该让添加 loading 等全部源请求完。
  /// 补齐失败也不影响添加结果，未确认源进影视首页/源设置时还会再补。
  static void _ensureSourceMetaInBackground(String subscriptionUrl) {
    unawaited(
      ensureSourceMeta(subscriptionUrl: subscriptionUrl).catchError((Object e) {
        LogUtil.v('影视源 meta 后台补齐失败: $e');
      }),
    );
  }

  /// 自动识别订阅类型：插件列表 JSON、单个插件 JS、采集源清单
  /// （源列表/站点清单/裸数组）或单个采集接口地址按影视订阅添加。
  /// 返回跳过的不支持条目数（>=0 表示已添加，界面据此提示）；
  /// 不是影视订阅返回 -1，调用方按直播订阅处理。
  static Future<int> tryAddVodSubscription(String url) async {
    final trimmed = url.trim();
    if (!trimmed.startsWith('http')) return -1;
    if (loadSubscriptions().any((e) => e.url == trimmed)) return 0;
    // 单个采集接口地址直接成订阅：先 ac=list 探活并校验结构，
    // 地址形态对但接口不存在/返回的不是采集数据时明确报错，
    // 不把死链接加进订阅。
    if (isCmsApiUrl(trimmed)) {
      final subscription = await _probeSingleCms(trimmed);
      await saveSubscriptions(loadSubscriptions()..add(subscription));
      return 0;
    }
    // .json 地址是订阅清单形态（插件列表/采集源清单），不是直播
    // 播放列表：下载失败必须明确报错，绝不能回落直播添加路径——
    // 否则清单会被当直播订阅加进去，首个订阅时还会激活直播首页，
    // 添加影视订阅反而把首页切成直播。直播地址（m3u/txt/无扩展名）
    // 下载失败仍回落直播原有逻辑，不影响直播添加。
    final looksLikeJsonManifest = (Uri.tryParse(trimmed)?.path.toLowerCase() ?? '').endsWith('.json');
    final String content;
    try {
      content = await _downloadRawText(trimmed);
    } on PluginCallException catch (e) {
      // 404/410 是服务端明确答复资源不存在：直接报错，
      // 不要吞掉再当直播订阅加进去。
      if (e.code == 'NOT_FOUND' || looksLikeJsonManifest) rethrow;
      return -1;
    } catch (_) {
      if (looksLikeJsonManifest) {
        throw PluginCallException('NETWORK', S.current.downloadFailedCheckNetwork);
      }
      return -1;
    }
    final head = content.trimLeft();
    final isManifest = head.startsWith('{') && _looksLikeManifest(head);
    final isPlugin = head.contains('export const meta') || head.contains('export default');
    final isCmsList = !isManifest && !isPlugin && parseCmsSubscription(content, baseUrl: trimmed) != null;
    if (!isManifest && !isPlugin && !isCmsList) {
      // JSON 内容（对象/数组）不是直播播放列表：解析不出插件清单/
      // 采集源清单就是无效订阅，明确报错，绝不回落直播添加——
      // 随便一个 JSON（空对象、版本文件、远程配置等）都不能加进来。
      if (head.startsWith('{') || head.startsWith('[')) {
        throw PluginCallException(
          'INVALID_ARGUMENT',
          RegExp(r'"(sources|sites|plugins)"\s*:').hasMatch(head)
              ? S.current.noAvailableSourceInSubscription
              : S.current.invalidSubscriptionContent,
        );
      }
      // .json 地址返回的却不是 JSON 清单/插件：同样明确报错。
      if (looksLikeJsonManifest) {
        throw PluginCallException('INVALID_ARGUMENT', S.current.invalidSubscriptionContent);
      }
      // 已成功下载的内容回落直播前先验形态：必须是 m3u/txt
      // 播放列表（有频道行），HTML 错误页/纯文本报错不加。
      // 下载本身失败（网络问题）仍按旧逻辑回落，见上方 catch。
      if (!_looksLikeLivePlaylist(content)) {
        throw PluginCallException('INVALID_ARGUMENT', S.current.invalidSubscriptionContent);
      }
      return -1;
    }
    final parsed = await _parseSubscription(trimmed, content);
    await saveSubscriptions(loadSubscriptions()..add(parsed.subscription));
    _ensureSourceMetaInBackground(trimmed);
    return parsed.skipped;
  }

  /// 插件清单判定：plugins 必须是非空数组，且至少一项带字符串
  /// id 与 url。空数组、条目缺关键字段的 JSON 不是有效清单。
  static bool _looksLikeManifest(String content) {
    try {
      final decoded = jsonDecode(content);
      if (decoded is! Map || decoded['plugins'] is! List) return false;
      return (decoded['plugins'] as List).any(
        (e) =>
            e is Map &&
            e['id'] is String &&
            (e['id'] as String).trim().isNotEmpty &&
            e['url'] is String &&
            (e['url'] as String).trim().isNotEmpty,
      );
    } catch (_) {
      return false;
    }
  }

  /// 单个采集接口探活：ac=list 能拿到分类（或最新列表兜底拼出
  /// 分类）才算可用源；网络失败/结构不对抛错，不添加。
  static Future<PluginSubscription> _probeSingleCms(String url) async {
    final parse = singleCmsSubscription(url, name: _tlOf(url) ?? '');
    final categories = await CmsCollectionClient(parse.sources.first).categories();
    if (categories.isEmpty) {
      throw PluginCallException('INVALID_ARGUMENT', S.current.noAvailableSourceInSubscription);
    }
    return _subscriptionFromCms(url, parse);
  }

  /// 直播播放列表形态：m3u 有 #EXTINF 频道行，或 txt 有
  /// 「频道名,链接」行。只扫前段足够判定，防大列表逐行成本。
  static bool _looksLikeLivePlaylist(String content) {
    final scheme = RegExp(r'^(https?|rtmp|rtsp|udp|rtp|srt|ws)://', caseSensitive: false);
    var scanned = 0;
    for (final rawLine in content.split('\n')) {
      if (++scanned > 2000) break;
      final line = rawLine.trim();
      if (line.startsWith('#EXTINF')) return true;
      final comma = line.indexOf(',');
      if (comma > 0 && scheme.hasMatch(line.substring(comma + 1).trim())) return true;
    }
    return false;
  }

  /// 添加订阅：地址可以是订阅列表 JSON，也可以是单个插件 .js。
  /// 返回新增的订阅；已存在或失败抛 [PluginCallException]。
  static Future<PluginSubscription> addSubscription(String url) async {
    final trimmed = url.trim();
    if (!trimmed.startsWith('http')) {
      throw PluginCallException('INVALID_ARGUMENT', S.current.enterSubscriptionUrl);
    }
    final existing = loadSubscriptions();
    if (existing.any((e) => e.url == trimmed)) {
      throw PluginCallException('INVALID_ARGUMENT', S.current.subscriptionAlreadyAdded);
    }
    if (isCmsApiUrl(trimmed)) {
      final subscription = await _probeSingleCms(trimmed);
      existing.add(subscription);
      await saveSubscriptions(existing);
      return subscription;
    }
    final content = await _downloadRawText(trimmed);
    final subscription = (await _parseSubscription(trimmed, content)).subscription;
    existing.add(subscription);
    await saveSubscriptions(existing);
    _ensureSourceMetaInBackground(trimmed);
    return loadSubscriptions().firstWhere((e) => e.url == trimmed, orElse: () => subscription);
  }

  /// 编辑影视订阅链接：影视源仅支持修改 tl（订阅名称），调用方已校验
  /// 除 tl 外主体与参数不变。这里只更新地址与显示名，不重新拉取解析，
  /// 源列表/开关/添加时间原样保留；激活中的同步切换激活地址。
  static Future<void> editSubscriptionUrl(String oldUrl, String newUrl) async {
    final trimmed = newUrl.trim();
    if (!trimmed.startsWith('http')) {
      throw PluginCallException('INVALID_ARGUMENT', S.current.enterSubscriptionUrl);
    }
    final subscriptions = loadSubscriptions();
    final index = subscriptions.indexWhere((e) => e.url == oldUrl);
    if (index < 0) throw PluginCallException('INVALID_ARGUMENT', S.current.tvParsePushError);
    if (trimmed == oldUrl) return;
    if (subscriptions.any((e) => e.url == trimmed)) {
      throw PluginCallException('INVALID_ARGUMENT', S.current.subscriptionAlreadyAdded);
    }
    final old = subscriptions[index];
    final tl = _tlOf(trimmed);
    subscriptions[index] = PluginSubscription(
      url: trimmed,
      // tl 即订阅名称；清空 tl 时保留原名称，不重新拉取解析。
      name: tl ?? old.name,
      addedAt: old.addedAt,
      updatedAt: old.updatedAt,
      sources: old.sources,
    );
    await saveSubscriptions(subscriptions);
    // 源开关 key 带订阅地址，迁移到新链接。
    final enabled = _sourceEnabled();
    final migrated = <String, bool>{};
    enabled.forEach((key, value) {
      migrated[key.startsWith('$oldUrl|') ? '$trimmed|${key.substring(oldUrl.length + 1)}' : key] = value;
    });
    await SpUtil.putString(_sourceEnabledKey, jsonEncode(migrated));
    if (isVodActive && activeVodUrl == oldUrl) {
      await SpUtil.putString(_activeVodUrlKey, trimmed);
      subscriptionsRevision++;
      activeNotifier.value++;
    }
  }

  /// 链接里的 tl（订阅名称），没有返回 null。
  static String? _tlOf(String url) {
    final tl = Uri.tryParse(url.trim())?.queryParameters['tl']?.trim();
    return tl == null || tl.isEmpty ? null : tl;
  }

  /// 订阅显示名：tl 优先，其次清单声明的 name/title，
  /// 都没有用地址推导（域名；GitHub raw/gist 地址域名全一样，
  /// 用仓库名/作者名区分）。绝不写死通用名——添加多个订阅时
  /// 卡片不显示链接，名字一样就完全分不清哪个是哪个。
  static String _subscriptionName(String url, String? manifestName) {
    final tl = _tlOf(url);
    if (tl != null) return tl;
    final declared = manifestName?.trim() ?? '';
    if (declared.isNotEmpty) return declared;
    final uri = Uri.tryParse(url.trim());
    if (uri != null && uri.host.isNotEmpty) {
      final segments = uri.pathSegments.where((e) => e.isNotEmpty).toList();
      if ((uri.host == 'raw.githubusercontent.com' || uri.host == 'github.com') && segments.length >= 2) {
        return segments[1];
      }
      if (uri.host == 'gist.githubusercontent.com' && segments.isNotEmpty) {
        return segments.first;
      }
      return uri.host;
    }
    return S.current.vodSubscription;
  }

  /// 同一订阅里源名重复时加区分：优先补域名，域名也相同再加序号。
  /// 源 tab/源设置靠名字区分，重名没法选。
  static List<PluginSourceInfo> _dedupeSourceNames(List<PluginSourceInfo> sources) {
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
          final host = Uri.tryParse(source.url)?.host ?? '';
          var candidate = host.isNotEmpty && host != source.name ? '${source.name} · $host' : source.name;
          var suffix = 2;
          final base = candidate;
          while (!used.add(candidate)) {
            candidate = '$base ${suffix++}';
          }
          return candidate == source.name ? source : source.copyWith(name: candidate);
        }(),
    ];
  }

  /// 删除一条影视订阅：所有订阅都可删（含使用中）。删使用中后的
  /// 激活回落由调用方 SubscriptionAddUtil.reconcileActiveAfterDelete
  /// 统一处理（同类优先），这里不擅自切直播。
  static Future<void> removeSubscription(String url) async {
    final subscriptions = loadSubscriptions()..removeWhere((e) => e.url == url);
    await saveSubscriptions(subscriptions);
  }

  /// 刷新一条影视订阅：重新拉取订阅列表，源有增删改随之更新；
  /// 版本变化（或列表没给版本号、无法判断）的源重新下载插件文件并
  /// 回填 meta，版本未变的源保留本地缓存不重复下载。单个源下载失败
  /// 时保留它的旧缓存与旧标记，不让一次刷新把可用源刷没；新源下载
  /// 失败则保持未确认，之后进首页时还会重试补齐。
  /// 列表本身拉取/解析失败抛 [PluginCallException]，旧订阅原样保留。
  static Future<int> refreshSubscription(String url) async {
    final subscriptions = loadSubscriptions();
    final index = subscriptions.indexWhere((e) => e.url == url);
    if (index < 0) return 0;
    final old = subscriptions[index];
    // 单个采集接口订阅没有清单可拉，刷新只更新时间、源配置原样保留。
    // 老版本添加时写死的通用名（影视订阅/VOD）借刷新换成域名，
    // 用户自己改过 tl 的名字不动。
    if (isCmsApiUrl(url) && old.sources.every((e) => e.isCms)) {
      final generic = old.name.trim().isEmpty || old.name == S.current.vodSubscription || old.name == '影视订阅' || old.name == 'VOD';
      subscriptions[index] = PluginSubscription(
        url: url,
        name: generic ? _subscriptionName(url, null) : old.name,
        addedAt: old.addedAt,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
        sources: old.sources,
      );
      await saveSubscriptions(subscriptions);
      return 0;
    }
    final content = await _downloadRawText(url);
    final result = await _parseSubscription(url, content, keepLocalPaths: old.sources);
    final parsed = result.subscription;
    final sources = await _refreshChangedSources(url, parsed.sources, old.sources);
    subscriptions[index] = PluginSubscription(
      url: url,
      name: parsed.name,
      addedAt: old.addedAt,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
      sources: _dedupeSourceNames(sources),
    );
    await saveSubscriptions(subscriptions);
    // 刷新的是当前激活订阅时通知首页重建（key 带代次，会话一并换新）；
    // 非激活订阅只更新本地数据，不打扰当前首页。
    if (isVodActive && activeVodUrl == url) {
      subscriptionsRevision++;
      activeNotifier.value++;
    }
    return result.skipped;
  }

  /// 给刷新后未确认（新增或版本变化）的源下载插件文件并回填 meta，
  /// 最多 4 个并发；下载失败的源回退到旧缓存/旧标记（有的话）。
  static Future<List<PluginSourceInfo>> _refreshChangedSources(
    String url,
    List<PluginSourceInfo> sources,
    List<PluginSourceInfo> oldSources,
  ) async {
    final result = List<PluginSourceInfo>.of(sources);
    final pending = [
      for (var i = 0; i < sources.length; i++)
        if (!sources[i].isCms && !sources[i].matureKnown) i,
    ];
    for (var start = 0; start < pending.length; start += 4) {
      final batch = pending.skip(start).take(4);
      await Future.wait([
        for (final i in batch)
          () async {
            final source = sources[i];
            try {
              final content = await _downloadText(source.url);
              final meta = PluginRuntime.readMeta(content);
              final localPath = await _cachePluginFile(meta.id, content);
              result[i] = source.copyWith(
                localPath: localPath,
                mature: meta.mature,
                matureKnown: true,
                kind: meta.kind,
                matches: meta.matches,
                kindKnown: true,
                name: meta.name,
                version: source.version.isNotEmpty ? source.version : meta.version,
              );
            } catch (e) {
              LogUtil.v('影视源刷新下载失败 ${source.id}: $e');
              _metaAttemptedThisSession.add('$url|${source.id}|${source.url}');
              final old = oldSources.where((e) => e.id == source.id).firstOrNull;
              if (old != null && old.localPath.isNotEmpty) {
                result[i] = source.copyWith(
                  localPath: old.localPath,
                  mature: old.mature,
                  matureKnown: old.matureKnown,
                  kind: old.kind,
                  matches: old.matches,
                  kindKnown: old.kindKnown,
                  version: old.version,
                );
              }
            }
          }(),
      ]);
    }
    return result;
  }

  /// 解析订阅内容：插件列表/单个插件走原有协议，采集源清单走
  /// 统一封装；两者互不干扰。返回订阅与跳过的不支持条目数。
  static Future<({PluginSubscription subscription, int skipped})> _parseSubscription(
    String url,
    String content, {
    List<PluginSourceInfo> keepLocalPaths = const [],
  }) async {
    final trimmed = content.trimLeft();
    // 采集源清单（源列表/站点清单/裸数组）：直播字段一律忽略。
    final cms = parseCmsSubscription(content, baseUrl: url);
    if (cms != null) {
      if (cms.sources.isEmpty) {
        throw PluginCallException(
          'INVALID_ARGUMENT',
          cms.skipped > 0
              ? '${S.current.noAvailableSourceInSubscription}，${S.current.cmsSkippedSources(cms.skipped)}'
              : S.current.noAvailableSourceInSubscription,
        );
      }
      return (subscription: _subscriptionFromCms(url, cms), skipped: cms.skipped);
    }
    // 单个插件文件：直接读 meta 作为一个源
    if (!trimmed.startsWith('{')) {
      final meta = PluginRuntime.readMeta(content);
      final localPath = await _cachePluginFile(meta.id, content);
      return (
        skipped: 0,
        subscription: PluginSubscription(
          url: url,
          name: _tlOf(url) ?? meta.name,
          addedAt: DateTime.now().millisecondsSinceEpoch,
          sources: [
            PluginSourceInfo(
              id: meta.id,
              name: meta.name,
              version: meta.version,
              url: url,
              description: meta.description,
              localPath: localPath,
              mature: meta.mature,
              matureKnown: true,
              kind: meta.kind,
              matches: meta.matches,
              kindKnown: true,
            ),
          ],
        ),
      );
    }
    // 订阅列表 JSON
    final decoded = jsonDecode(content);
    if (decoded is! Map || decoded['plugins'] is! List) {
      throw PluginCallException('INVALID_ARGUMENT', S.current.invalidPluginList);
    }
    final base = Uri.parse(url);
    final sources = <PluginSourceInfo>[];
    var skipped = 0;
    final seenIds = <String>{};
    for (final entry in decoded['plugins'] as List) {
      // 条目必须带字符串 id 与 url，地址解析后是 http(s)；
      // 不合规条目跳过计数，全不合规时下方按无可用源报错。
      if (entry is! Map) {
        skipped++;
        continue;
      }
      final map = entry.cast<String, dynamic>();
      final rawId = map['id'];
      final rawUrl = map['url'];
      if (rawId is! String || rawId.trim().isEmpty || rawUrl is! String || rawUrl.trim().isEmpty) {
        skipped++;
        continue;
      }
      final pluginUrl = rawUrl.trim();
      final id = rawId.trim();
      final resolved = base.resolve(pluginUrl);
      if ((resolved.scheme != 'http' && resolved.scheme != 'https') || resolved.host.isEmpty || !seenIds.add(id)) {
        skipped++;
        continue;
      }
      final version = map['version']?.toString() ?? '';
      final resolvedUrl = base.resolve(pluginUrl).toString();
      final old = keepLocalPaths.where((e) => e.id == id).firstOrNull;
      // 刷新时只有版本与地址都没变的源才保留本地插件缓存与成人标记；
      // 版本变化、换了地址、或列表没给版本号（无从判断是否更新）的源
      // 视为待更新：清缓存并标未确认，由刷新流程重新下载回填。
      final unchanged = old != null && version.isNotEmpty && old.version == version && old.url == resolvedUrl;
      final declaredName = (map['name'] ?? map['title'])?.toString().trim() ?? '';
      sources.add(
        PluginSourceInfo(
          id: id,
          // 清单没给源名（或给空串）时用 id、再不行用插件地址域名，
          // 不能留空名；meta 补齐后会换成插件声明的名字。
          name: declaredName.isNotEmpty ? declaredName : (id.isNotEmpty ? id : (Uri.tryParse(resolvedUrl)?.host ?? resolvedUrl)),
          version: version,
          url: resolvedUrl,
          description: map['description']?.toString() ?? '',
          localPath: unchanged ? old.localPath : '',
          mature: unchanged ? old.mature : false,
          matureKnown: unchanged ? old.matureKnown : false,
          // 清单声明了 kind/matches 就先采信；没声明的等 meta 补齐确认，
          // 刷新未变化的源保留旧确认结果。
          kind: map['kind']?.toString() ?? (unchanged ? old.kind : 'source'),
          matches: map['matches'] is List
              ? (map['matches'] as List).map((e) => e.toString()).where((e) => e.isNotEmpty).toList()
              : (unchanged ? old.matches : const []),
          kindKnown: map['kind'] != null || (unchanged && old.kindKnown),
        ),
      );
    }
    if (sources.isEmpty) {
      throw PluginCallException('INVALID_ARGUMENT', S.current.noAvailableSourceInSubscription);
    }
    return (
      skipped: skipped,
      subscription: PluginSubscription(
        url: url,
        name: _subscriptionName(url, (decoded['name'] ?? decoded['title'])?.toString()),
        addedAt: DateTime.now().millisecondsSinceEpoch,
        sources: _dedupeSourceNames(sources),
      ),
    );
  }

  /// 采集源清单转订阅：源 id 用接口地址稳定哈希（刷新保留开关），
  /// 成人标记导入即确认，kind 固定 source 且已确认，不走 meta 补齐。
  static PluginSubscription _subscriptionFromCms(String url, CmsSubscriptionParse cms) {
    return PluginSubscription(
      url: url,
      name: _subscriptionName(url, cms.name),
      addedAt: DateTime.now().millisecondsSinceEpoch,
      sources: _dedupeSourceNames([
        for (final source in cms.sources)
          PluginSourceInfo(
            id: source.stableId,
            name: source.name,
            url: source.apiUrl,
            description: Uri.tryParse(source.apiUrl)?.host ?? '',
            mature: source.isAdult,
            matureKnown: true,
            kind: 'source',
            kindKnown: true,
            engine: 'cms',
            detailUrl: source.detailUrl,
            apiFormat: source.format == CmsApiFormat.xml ? 'xml' : 'json',
          ),
      ]),
    );
  }

  /// 取得插件源码：优先本地缓存，没有则下载并缓存，同时回填 mature 标记。
  static Future<String> loadPluginSource(PluginSourceInfo source) async {
    if (source.isCms) {
      throw PluginCallException('UNSUPPORTED', S.current.vodErrorUnsupported);
    }
    if (source.localPath.isNotEmpty) {
      final file = File(source.localPath);
      if (await file.exists()) {
        return file.readAsString();
      }
    }
    final content = await _downloadText(source.url);
    final meta = PluginRuntime.readMeta(content);
    final localPath = await _cachePluginFile(meta.id, content);
    await _updateSource(
      source.copyWith(
        localPath: localPath,
        mature: meta.mature,
        matureKnown: true,
        kind: meta.kind,
        matches: meta.matches,
        kindKnown: true,
        name: meta.name,
        version: source.version.isNotEmpty ? source.version : meta.version,
      ),
    );
    return content;
  }

  static Future<void> _updateSource(PluginSourceInfo updated) async {
    final subscriptions = loadSubscriptions();
    var changed = false;
    final next = subscriptions.map((subscription) {
      final sources = subscription.sources.map((source) {
        if (source.id == updated.id && source.url == updated.url) {
          changed = true;
          return updated;
        }
        return source;
      }).toList();
      return PluginSubscription(
        url: subscription.url,
        name: subscription.name,
        addedAt: subscription.addedAt,
        updatedAt: subscription.updatedAt,
        sources: _dedupeSourceNames(sources),
      );
    }).toList();
    if (changed) await saveSubscriptions(next);
  }

  static Future<String> _cachePluginFile(String id, String content) async {
    final supportDir = await getApplicationSupportDirectory();
    final dir = Directory(p.join(supportDir.path, 'vod_plugins'));
    await dir.create(recursive: true);
    final safeId = id.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    final file = File(p.join(dir.path, '$safeId.js'));
    await file.writeAsString(content, flush: true);
    return file.path;
  }

  /// 下载上限：manifest 与单个插件 JS 都远小于此，超限视为无效内容。
  static const _maxDownloadLength = 4 * 1024 * 1024;

  /// 内容形态校验：必须是插件列表 JSON 或插件 JS。
  /// 代理线路返回的 HTML 错误页、纯文本报错（如 404: Not Found）过不了，
  /// 判为下载失败，不会污染插件缓存与完整性校验。
  @visibleForTesting
  static bool isValidPluginContent(dynamic data) {
    if (data is! String || data.isEmpty || data.length > _maxDownloadLength) return false;
    final head = data.trimLeft().replaceFirst('\uFEFF', '').trimLeft();
    if (head.startsWith('{')) return _looksLikeManifest(head);
    return RegExp(r'export\s+(const|let|var)\s+meta\s*=|export\s+default\b').hasMatch(data);
  }

  /// 下载 manifest / 插件 JS。GitHub 地址按数据代理设置走一条线路
  /// （数据代理自动+中文时走自建代理、失败回退直连，复用 HttpUtil + GithubProxy），
  /// 非 GitHub 地址直连不受影响；两种都做内容形态校验。
  /// meta 补齐专用下载：并发拉清单内全部插件时偶发连接被拒/503，
  /// 失败立刻放弃会让源整轮未确认被隐藏；隔 1 秒重试一次再放弃。
  static Future<String> _downloadTextWithRetry(String url) async {
    try {
      return await _downloadText(url);
    } catch (_) {
      await Future<void>.delayed(const Duration(seconds: 1));
      return _downloadText(url);
    }
  }

  static Future<String> _downloadText(String url) => _download(url, validator: isValidPluginContent);

  /// 下载订阅清单原文（插件列表/采集源清单形态各异，只做大小上限，
  /// 形态判定交给解析层；HTML 错误页仍由 HttpUtil 拦截）。
  static Future<String> _downloadRawText(String url) =>
      _download(url, validator: (data) => data is String && data.isNotEmpty && data.length <= _maxDownloadLength);

  static Future<String> _download(String url, {required bool Function(dynamic) validator}) async {
    final String? content;
    try {
      content = await HttpUtil().getRequestStrict<String>(
        url,
        validator: validator,
        options: Options(
          responseType: ResponseType.plain,
          sendTimeout: const Duration(seconds: 15),
          receiveTimeout: const Duration(seconds: 30),
          headers: {'User-Agent': 'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 Chrome/124.0 Safari/537.36'},
        ),
      );
    } on DioException catch (e) {
      // 按状态码/类型定性：404/410 资源不存在或已失效、403 无权限、
      // 5xx 服务异常、超时/连接失败才是网络错误，不再一律报网络。
      final classified = dioErrorClassification(e);
      LogUtil.v('影视订阅下载失败 $url status=${e.response?.statusCode} type=${e.type}');
      throw PluginCallException(classified.code, classified.message);
    } catch (e) {
      LogUtil.v('影视订阅下载失败 $url $e');
      throw PluginCallException('NETWORK', S.current.downloadFailedCheckNetwork);
    }
    if (content == null) {
      LogUtil.v('影视订阅下载失败 $url');
      throw PluginCallException('UPSTREAM_CHANGED', S.current.vodErrorParseFailed);
    }
    return content.startsWith('\uFEFF') ? content.substring(1) : content;
  }
}
