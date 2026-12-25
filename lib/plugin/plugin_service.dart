import '../generated/l10n.dart';
import '../util/log_util.dart';
import 'plugin_host.dart' show PluginCallException, PluginRuntime;
import '../vod/cms_collection/cms_client.dart';
import '../vod/cms_collection/cms_collection.dart';
import 'plugin_models.dart';
import 'plugin_store.dart';

/// 会话引用计数：打开者持有一份（[disposeOwner] 释放），
/// 借用方（详情/播放/搜索页）[retain]/[release] 成对增减。
/// 计数归零才真正释放运行时——旋转时首页分页容器卸载释放了
/// 自己那份，压在上面的详情/播放页还持有引用，会话不死。
class SessionRefCount {
  int _refs = 1;
  bool _ownerReleased = false;

  int get refs => _refs;

  void retain() => _refs++;

  /// 释放一份借用引用；返回是否已归零（该释放运行时了）。
  bool release() {
    _refs--;
    return _refs <= 0;
  }

  /// 打开者释放自己那份（幂等）；返回是否已归零。
  bool disposeOwner() {
    if (_ownerReleased) return false;
    _ownerReleased = true;
    return release();
  }

  /// 计数归零后又被调用而复活时，补回一份引用，
  /// 免得复活的运行时没人负责释放（至少不被误判归零）。
  void revive() {
    if (_refs <= 0) _refs = 1;
  }
}

/// 已卸载自动重建重试一次：调用前发现运行时已卸载、或调用中
/// 被释放抛「插件已卸载」，都先 [reopen] 重建运行时再重试；
/// 其他错误原样抛，不重试。重试仍失败也原样抛。
Future<T> callWithRevive<T>({
  required bool Function() isDisposed,
  required Future<void> Function() reopen,
  required Future<T> Function() call,
}) async {
  if (isDisposed()) await reopen();
  try {
    return await call();
  } on PluginCallException catch (e) {
    // unloaded 标志为当前路径；中文消息匹配保留兼容旧异常/单测构造。
    if (!e.unloaded && !(e.code == 'INTERNAL' && e.message.contains('插件已卸载'))) rethrow;
    await reopen();
    return call();
  }
}

/// 已打开的影视源：插件运行时 + 类型化能力调用。
/// UI 只跟这一层打交道，不直接碰 JS 返回的原始结构。
///
/// 所有权：打开者负责 [dispose]；借用方（详情/播放/搜索页）
/// 用 [retain]/[release] 保活。即使所有引用都释放了运行时被
/// 销毁，之后再调用也会自动重建运行时重试一次，不把内部的
/// 「插件已卸载」抛给用户（旋转/切源释放首页会话、详情页还
/// 在用同一会话就是这类路径）。
class VodSourceSession {
  final PluginSourceInfo info;

  /// 插件源的 JS 运行时；采集接口源为 null，走原生封装客户端。
  PluginRuntime? _runtime;
  final CmsCollectionClient? _cms;
  final SessionRefCount _refCount = SessionRefCount();
  Future<PluginRuntime>? _reopening;

  VodSourceSession._(this.info, this._runtime, this._cms);

  static Future<VodSourceSession> open(PluginSourceInfo info) async {
    if (info.isCms) {
      // 采集源不下载插件、不起 JS 运行时，原生封装直接驱动。
      return VodSourceSession._(
        info,
        null,
        CmsCollectionClient(
          CmsSourceConfig(
            name: info.name,
            apiUrl: info.url,
            detailUrl: info.detailUrl,
            isAdult: info.mature,
            format: info.apiFormat == 'xml' ? CmsApiFormat.xml : CmsApiFormat.json,
          ),
        ),
      );
    }
    final source = await PluginStore.loadPluginSource(info);
    final runtime = await PluginRuntime.load(source);
    return VodSourceSession._(info, runtime, null);
  }

  bool get _isCms => _cms != null;

  /// 当前运行时（插件源，可能已释放待重建，仅供读 meta/能力）。
  PluginRuntime? get runtime => _runtime;

  String get name => _isCms ? info.name : (_runtime!.meta.name.isNotEmpty ? _runtime!.meta.name : info.name);
  bool get hasHome => _isCms || _runtime!.hasCapability('home');
  bool get hasCatalog => _isCms || _runtime!.hasCapability('catalog');
  bool get hasSearch => _isCms || _runtime!.hasCapability('search');
  bool get hasMedia => _isCms || _runtime!.hasCapability('media');
  bool get hasLive => !_isCms && _runtime!.hasCapability('live');

  /// 插件声明的调用超时（meta.timeouts），未声明用各调用点固定默认。
  Duration _readTimeout(PluginRuntime rt, [Duration fallback = const Duration(seconds: 30)]) {
    final declared = rt.meta.readTimeout(fallback);
    // 探测类调用（筛选/热词/联想）有更短的宿主上限：声明值只缩短不延长，
    // 免得输入联想等满插件的读超时。
    return fallback < const Duration(seconds: 30) && declared > fallback ? fallback : declared;
  }

  Duration _playbackTimeout(PluginRuntime rt) => rt.meta.playbackTimeout(const Duration(seconds: 45));

  /// 借用保活：详情/播放/搜索页打开时调用，关闭时 [release]。
  void retain() => _refCount.retain();

  void release() {
    if (_refCount.release()) _runtime?.dispose();
  }

  /// 打开者释放自己那份引用（幂等）。还有借用方时运行时不死；
  /// 全部释放后运行时销毁，但会话对象仍可被再次调用复活。
  void dispose() {
    if (_refCount.disposeOwner()) _runtime?.dispose();
  }

  /// 重建运行时（并发调用共用同一次重建）。
  Future<PluginRuntime> _reopen() {
    return _reopening ??= () async {
      try {
        LogUtil.v('影视源会话已释放，自动重建运行时: ${info.name}');
        final source = await PluginStore.loadPluginSource(info);
        final runtime = await PluginRuntime.load(source);
        _runtime = runtime;
        _refCount.revive();
        return runtime;
      } finally {
        _reopening = null;
      }
    }();
  }

  /// 所有插件调用的统一入口：运行时已卸载时自动重建并重试一次。
  Future<T> _withRuntime<T>(Future<T> Function(PluginRuntime runtime) action) {
    return callWithRevive(
      isDisposed: () => _runtime!.isDisposed,
      reopen: () async {
        // 调用中被释放的旧运行时先确保标记卸载，再重建新的。
        _runtime?.dispose();
        await _reopen();
      },
      call: () => action(_runtime!),
    );
  }

  Future<List<VodSection>> homeSections() async {
    if (_isCms) return _cms!.homeSections();
    final value = await _withRuntime((rt) => rt.call('home', 'getSections', {}, timeout: _readTimeout(rt)));
    final items = _pageItems(value);
    return items
        .whereType<Map>()
        .map((raw) {
          final map = raw.cast<String, dynamic>();
          return VodSection(
            id: map['id']?.toString() ?? '',
            title: map['title']?.toString() ?? '',
            items: ((map['items'] as List?) ?? const [])
                .whereType<Map>()
                .map((e) => VodItem.fromJson(e.cast<String, dynamic>()).withDefaultImageHeaders(_runtime!.meta.defaultHeaders))
                .where((e) => e.id.isNotEmpty && e.title.isNotEmpty)
                .toList(),
          );
        })
        .where((e) => e.items.isNotEmpty)
        .toList();
  }

  Future<List<VodCategory>> categories() async {
    if (_isCms) return _cms!.categories();
    final value = await _withRuntime((rt) => rt.call('catalog', 'getCategories', {}, timeout: _readTimeout(rt)));
    final list = value is List ? value : _pageItems(value);
    final result = <VodCategory>[];
    void addAll(List<dynamic> entries) {
      for (final raw in entries.whereType<Map>()) {
        final map = raw.cast<String, dynamic>();
        final id = map['id']?.toString() ?? '';
        final label = (map['label'] ?? map['title'] ?? id).toString();
        if (id.isNotEmpty) {
          result.add(
            VodCategory(
              id: id,
              label: label,
              filters: VodFilter.listFromValue(map['filters']),
              sorts: VodFilterOption.listFromValue(map['sorts']),
            ),
          );
        }
        if (map['children'] is List) addAll(map['children'] as List);
      }
    }

    addAll(list);
    return result;
  }

  /// 分类筛选定义：优先 catalog.getFilters（可选方法），
  /// 不支持/失败/无返回时回退分类上静态挂的 filters/sorts。
  Future<VodCatalogFilters> catalogFilters(VodCategory category) async {
    // 采集接口没有筛选/排序定义，筛选栏自然不显示。
    if (_isCms) return const VodCatalogFilters();
    final fallback = VodCatalogFilters(filters: category.filters, sorts: category.sorts);
    try {
      final value = await _withRuntime(
        (rt) => rt.call('catalog', 'getFilters', {'categoryId': category.id}, timeout: _readTimeout(rt, const Duration(seconds: 10))),
      );
      if (value == null) return fallback;
      // getFilters 有明确返回（哪怕为空）就以它为准，不再叠加静态。
      if (value is Map && (value.containsKey('filters') || value.containsKey('sorts'))) {
        return VodCatalogFilters.fromValue(value);
      }
      if (value is List) return VodCatalogFilters.fromValue(value);
      return fallback;
    } on PluginCallException catch (e) {
      if (e.code != 'UNSUPPORTED') LogUtil.v('getFilters 失败，回退静态筛选: ${e.code} ${e.message}');
      return fallback;
    } catch (_) {
      return fallback;
    }
  }

  Future<VodPage<VodItem>> catalogList(String categoryId, {String? cursor, Map<String, List<String>>? filters, String? sort}) async {
    if (_isCms) return _cms!.catalogList(categoryId, cursor: cursor);
    final cleanFilters = <String, List<String>>{
      for (final entry in (filters ?? const <String, List<String>>{}).entries)
        if (entry.key.isNotEmpty && entry.value.isNotEmpty) entry.key: entry.value,
    };
    final value = await _withRuntime(
      (rt) => rt.call('catalog', 'list', {
        'categoryId': categoryId,
        'cursor': ?cursor,
        if (cleanFilters.isNotEmpty) 'filters': cleanFilters,
        if (sort != null && sort.isNotEmpty) 'sort': sort,
      }, timeout: _readTimeout(rt)),
    );
    return _itemPage(value);
  }

  Future<VodPage<VodItem>> search(String query, {String? cursor}) async {
    if (_isCms) return _cms!.search(query, cursor: cursor);
    final value = await _withRuntime((rt) => rt.call('search', 'search', {'query': query, 'cursor': ?cursor}, timeout: _readTimeout(rt)));
    return _itemPage(value);
  }

  /// 热门搜索词（可选能力）：源在 search 命名空间提供
  /// getHotKeywords / hotKeywords / getHotWords 任一方法时才有数据；
  /// 源没提供返回空列表，界面不显示假数据。
  Future<List<String>> hotKeywords() async {
    if (_isCms) return const [];
    for (final method in const ['getHotKeywords', 'hotKeywords', 'getHotWords']) {
      try {
        final value = await _withRuntime((rt) => rt.call('search', method, {}, timeout: _readTimeout(rt, const Duration(seconds: 10))));
        final words = _keywordList(value);
        if (words.isNotEmpty) return words;
      } on PluginCallException catch (e) {
        if (e.code != 'UNSUPPORTED') return const [];
      } catch (_) {
        return const [];
      }
    }
    return const [];
  }

  /// 输入联想（可选能力）：源提供 suggest / getSuggestions 时返回联想词；
  /// 源不支持返回 null（界面就此停用联想，不再反复探测），
  /// 源支持但无结果返回空列表。
  Future<List<String>?> suggest(String query) async {
    if (_isCms) return null;
    for (final method in const ['suggest', 'getSuggestions']) {
      try {
        final value = await _withRuntime(
          (rt) => rt.call('search', method, {'query': query}, timeout: _readTimeout(rt, const Duration(seconds: 8))),
        );
        return _keywordList(value);
      } on PluginCallException catch (e) {
        if (e.code != 'UNSUPPORTED') return const [];
      } catch (_) {
        return const [];
      }
    }
    return null;
  }

  /// 把插件返回的词表（字符串数组 / 对象数组 / {items:[...]}）统一成词列表。
  List<String> _keywordList(dynamic value) {
    final raw = value is Map && value['items'] is List ? value['items'] as List : value;
    if (raw is! List) return const [];
    final seen = <String>{};
    final words = <String>[];
    for (final entry in raw) {
      final word = entry is Map
          ? (entry['keyword'] ?? entry['title'] ?? entry['label'] ?? entry['word'] ?? '').toString().trim()
          : entry.toString().trim();
      if (word.isNotEmpty && seen.add(word)) words.add(word);
      if (words.length >= 20) break;
    }
    return words;
  }

  Future<VodDetail> detail(String id) async {
    if (_isCms) return _cms!.detail(id);
    final value = await _withRuntime((rt) => rt.call('media', 'getDetail', {'id': id}, timeout: _readTimeout(rt)));
    final map = (value as Map).cast<String, dynamic>();
    final playlists = <VodPlaylist>[];
    for (final raw in ((map['playlists'] as List?) ?? const []).whereType<Map>()) {
      final playlist = raw.cast<String, dynamic>();
      final episodes = <VodEpisode>[];
      final rawEpisodes = (playlist['episodes'] as List?) ?? const [];
      for (var i = 0; i < rawEpisodes.length; i++) {
        final episode = rawEpisodes[i];
        if (episode is Map) {
          episodes.add(VodEpisode.fromJson(episode.cast<String, dynamic>(), i));
        }
      }
      playlists.add(
        VodPlaylist(
          id: playlist['id']?.toString() ?? 'main',
          label: (playlist['label'] ?? playlist['title'] ?? S.current.playlist).toString(),
          kind: playlist['kind']?.toString() ?? 'main',
          episodes: episodes,
        ),
      );
    }
    final item = VodItem.fromJson(map);
    // 演职：优先 people 数组；插件只给导演/演员字符串时拆开补上
    final people = ((map['people'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => VodPerson.fromJson(e.cast<String, dynamic>()).withDefaultImageHeaders(_runtime!.meta.defaultHeaders))
        .where((e) => e.name.isNotEmpty)
        .toList();
    if (people.isEmpty) {
      void addNames(dynamic raw, String role) {
        if (raw is! String || raw.isEmpty) return;
        for (final name in raw.split(RegExp(r'[,，/、]')).map((e) => e.trim()).where((e) => e.isNotEmpty).take(12)) {
          people.add(VodPerson(name: name, role: role));
        }
      }

      addNames(map['director'] ?? map['directors'], S.current.director);
      addNames(map['actor'] ?? map['actors'] ?? map['cast'], S.current.actor);
    }
    final seasonLabels = <int, String>{};
    for (final raw in ((map['seasons'] as List?) ?? const []).whereType<Map>()) {
      final season = raw.cast<String, dynamic>();
      final number = (season['number'] as num?)?.toInt();
      final label = season['label']?.toString() ?? '';
      if (number != null && label.isNotEmpty) seasonLabels[number] = label;
    }
    final mergedItem = item.withDefaultImageHeaders(_runtime!.meta.defaultHeaders);
    return VodDetail(
      id: map['id']?.toString() ?? id,
      title: item.title,
      cover: mergedItem.cover,
      coverHeaders: mergedItem.coverHeaders,
      coverTransform: mergedItem.coverTransform,
      backdrop: mergedItem.backdrop,
      backdropHeaders: mergedItem.backdropHeaders,
      backdropTransform: mergedItem.backdropTransform,
      type: item.type,
      description: item.description,
      tags: item.tags,
      score: item.score,
      year: item.year,
      region: item.region,
      status: item.status,
      episodeCount: item.episodeCount,
      totalEpisodes: item.totalEpisodes,
      durationSec: item.durationSec,
      people: people,
      related: ((map['related'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => VodItem.fromJson(e.cast<String, dynamic>()).withDefaultImageHeaders(_runtime!.meta.defaultHeaders))
          .where((e) => e.id.isNotEmpty && e.title.isNotEmpty)
          .toList(),
      seasonLabels: seasonLabels,
      playlists: playlists,
    );
  }

  /// [reason] play 首次取流 / refresh 流过期后重新解析换新链。
  Future<VodPlayback> resolvePlayback({
    required String mediaId,
    required String episodeId,
    String? playlistId,
    String? serverId,
    String reason = 'play',
  }) async {
    if (_isCms) {
      // 采集源中转页线路同样经解析器机制转直链，与插件源一致。
      return _resolvePageStreams(
        await _cms!.resolvePlayback(mediaId: mediaId, episodeId: episodeId),
        reason: reason,
      );
    }
    final value = await _withRuntime(
      (rt) => rt.call('media', 'resolvePlayback', {
        'mediaId': mediaId,
        'episodeId': episodeId,
        'playlistId': ?playlistId,
        'serverId': ?serverId,
        'reason': reason,
        'codecs': ['h264', 'hevc'],
      }, timeout: _playbackTimeout(rt)),
    );
    return _resolvePageStreams(_playback(value), reason: reason);
  }

  Future<List<VodLiveGroup>> liveGroups() async {
    final value = await _withRuntime((rt) => rt.call('live', 'getGroups', {}, timeout: _readTimeout(rt)));
    final list = value is List ? value : _pageItems(value);
    return list.whereType<Map>().map((raw) {
      final map = raw.cast<String, dynamic>();
      return VodLiveGroup(id: map['id']?.toString() ?? '', label: (map['label'] ?? map['title'] ?? '').toString());
    }).toList();
  }

  Future<VodPage<VodLiveChannel>> liveChannels({String? groupId, String? cursor}) async {
    final value = await _withRuntime(
      (rt) => rt.call('live', 'listChannels', {'groupId': ?groupId, 'cursor': ?cursor}, timeout: _readTimeout(rt)),
    );
    final items = _pageItems(value)
        .whereType<Map>()
        .map((raw) {
          final map = raw.cast<String, dynamic>();
          final logoRef = VodImageRef.fromValue(map['logo']).withDefaultHeaders(_runtime!.meta.defaultHeaders);
          return VodLiveChannel(
            id: map['id']?.toString() ?? '',
            name: (map['name'] ?? map['title'] ?? '').toString(),
            logo: logoRef.url,
            logoHeaders: logoRef.headers,
            logoTransform: logoRef.transform,
            now: map['now']?.toString() ?? '',
          );
        })
        .where((e) => e.id.isNotEmpty && e.name.isNotEmpty)
        .toList();
    return VodPage(items, _pageNext(value));
  }

  Future<VodPlayback> resolveLive(String channelId, {String? serverId, String reason = 'play'}) async {
    final value = await _withRuntime(
      (rt) => rt.call('live', 'resolve', {
        'channelId': channelId,
        'serverId': ?serverId,
        'codecs': ['h264', 'hevc'],
        'reason': reason,
      }, timeout: _playbackTimeout(rt)),
    );
    final playback = await _resolvePageStreams(_playback(value), reason: reason);
    // 直播流统一标记 live，播放页据此不显示进度条
    return VodPlayback(
      streams: playback.streams.map((e) => e.copyWith(live: true)).toList(),
      servers: playback.servers,
      expiresAt: playback.expiresAt,
    );
  }

  /// 数据源返回 kind=page（播放页地址）且没有可直接播的 media 流时，
  /// 在全部已订阅插件里找解析器把它转成 media/external。
  /// 指定 resolverId 优先，其次按 matches 主机模式匹配；候选逐个尝试，
  /// 解析器再返回 page 视为无效（不递归解析）。无可用解析器给友好提示。
  Future<VodPlayback> _resolvePageStreams(VodPlayback playback, {String reason = 'play'}) async {
    final hasMedia = playback.streams.any((e) => e.url.isNotEmpty && e.kind == 'media');
    final page = playback.streams.where((e) => e.url.isNotEmpty && e.kind == 'page').firstOrNull;
    if (hasMedia || page == null) return playback;
    final candidates = PluginStore.resolverCandidates(resolverId: page.resolverId, pageUrl: page.url);
    if (candidates.isEmpty) {
      LogUtil.v('播放页需要解析器但无匹配: host=${Uri.tryParse(page.url)?.host} resolverId=${page.resolverId}');
      throw PluginCallException('RESOLVER_REQUIRED', S.current.vodErrorResolverNeeded);
    }
    // 传给解析器的头剔除 Authorization/Cookie，避免把数据源的
    // 登录凭证泄给第三方解析器插件。
    final safeHeaders = {
      for (final entry in page.headers.entries)
        if (!{'authorization', 'cookie'}.contains(entry.key.toLowerCase())) entry.key: entry.value,
    };
    Object? lastError;
    for (final candidate in candidates) {
      PluginRuntime? runtime;
      try {
        final source = await PluginStore.loadPluginSource(candidate);
        runtime = await PluginRuntime.load(source);
        if (runtime.meta.kind != 'resolver' || !runtime.hasCapability('resolver')) {
          throw PluginCallException('UNSUPPORTED', S.current.vodErrorResolverNeeded);
        }
        final value = await runtime.call('resolver', 'resolve', {
          'url': page.url,
          'headers': safeHeaders,
          'reason': reason,
          'codecs': ['h264', 'hevc'],
        }, timeout: runtime.meta.playbackTimeout(const Duration(seconds: 45)));
        final resolved = _playbackOf(value, runtime.meta.defaultHeaders);
        final valid = resolved.streams.where((e) => e.url.isNotEmpty && (e.kind == 'media' || e.kind == 'external')).toList();
        if (valid.isEmpty) {
          // 解析器又返回 page（或空流）：不递归，换下一个候选。
          throw PluginCallException('RESOLVER_INVALID', S.current.vodErrorResolverNeeded);
        }
        return VodPlayback(
          streams: valid,
          servers: resolved.servers.isNotEmpty ? resolved.servers : playback.servers,
          expiresAt: resolved.expiresAt > 0 ? resolved.expiresAt : playback.expiresAt,
        );
      } catch (e) {
        lastError = e;
        LogUtil.v('解析器 ${candidate.id} 解析失败: $e');
      } finally {
        runtime?.dispose();
      }
    }
    if (lastError is PluginCallException) throw lastError;
    throw PluginCallException('RESOLVER_REQUIRED', S.current.vodErrorResolverNeeded);
  }

  VodPlayback _playback(dynamic value) => _playbackOf(value, _runtime!.meta.defaultHeaders);

  VodPlayback _playbackOf(dynamic value, Map<String, String> defaultHeaders) {
    final map = (value as Map).cast<String, dynamic>();
    final streams = ((map['streams'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => VodStream.fromJson(e.cast<String, dynamic>()))
        .where((e) => e.url.isNotEmpty)
        .toList();
    final servers = ((map['servers'] as List?) ?? const [])
        .whereType<Map>()
        .map((raw) {
          final server = raw.cast<String, dynamic>();
          return (id: server['id']?.toString() ?? '', label: (server['label'] ?? server['id'] ?? '').toString());
        })
        .where((e) => e.id.isNotEmpty)
        .toList();
    // 合并插件默认请求头（防盗链），流自身 headers 优先
    final merged = streams.map((stream) => stream.copyWith(headers: {...defaultHeaders, ...stream.headers})).toList();
    return VodPlayback(streams: merged, servers: servers, expiresAt: normalizeExpiresAt(map['expiresAt']));
  }

  VodPage<VodItem> _itemPage(dynamic value) {
    final items = _pageItems(value)
        .whereType<Map>()
        .map((e) => VodItem.fromJson(e.cast<String, dynamic>()).withDefaultImageHeaders(_runtime!.meta.defaultHeaders))
        .where((e) => e.id.isNotEmpty && e.title.isNotEmpty)
        .toList();
    return VodPage(items, _pageNext(value));
  }

  List<dynamic> _pageItems(dynamic value) {
    if (value is List) return value;
    if (value is Map && value['items'] is List) return value['items'] as List;
    return const [];
  }

  String? _pageNext(dynamic value) {
    if (value is Map && value['next'] != null) return value['next'].toString();
    return null;
  }
}
