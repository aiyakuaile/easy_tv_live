import 'plugin_host.dart' show PluginCallException, PluginRuntime;
import 'plugin_models.dart';
import 'plugin_store.dart';

/// 已打开的影视源：插件运行时 + 类型化能力调用。
/// UI 只跟这一层打交道，不直接碰 JS 返回的原始结构。
class VodSourceSession {
  final PluginSourceInfo info;
  final PluginRuntime runtime;

  VodSourceSession(this.info, this.runtime);

  static Future<VodSourceSession> open(PluginSourceInfo info) async {
    final source = await PluginStore.loadPluginSource(info);
    final runtime = await PluginRuntime.load(source);
    return VodSourceSession(info, runtime);
  }

  String get name => runtime.meta.name.isNotEmpty ? runtime.meta.name : info.name;
  bool get hasHome => runtime.hasCapability('home');
  bool get hasCatalog => runtime.hasCapability('catalog');
  bool get hasSearch => runtime.hasCapability('search');
  bool get hasMedia => runtime.hasCapability('media');
  bool get hasLive => runtime.hasCapability('live');

  void dispose() => runtime.dispose();

  Future<List<VodSection>> homeSections() async {
    final value = await runtime.call('home', 'getSections', {});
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
                .map((e) => VodItem.fromJson(e.cast<String, dynamic>()))
                .where((e) => e.id.isNotEmpty && e.title.isNotEmpty)
                .toList(),
          );
        })
        .where((e) => e.items.isNotEmpty)
        .toList();
  }

  Future<List<VodCategory>> categories() async {
    final value = await runtime.call('catalog', 'getCategories', {});
    final list = value is List ? value : _pageItems(value);
    final result = <VodCategory>[];
    void addAll(List<dynamic> entries) {
      for (final raw in entries.whereType<Map>()) {
        final map = raw.cast<String, dynamic>();
        final id = map['id']?.toString() ?? '';
        final label = (map['label'] ?? map['title'] ?? id).toString();
        if (id.isNotEmpty) result.add(VodCategory(id: id, label: label));
        if (map['children'] is List) addAll(map['children'] as List);
      }
    }

    addAll(list);
    return result;
  }

  Future<VodPage<VodItem>> catalogList(String categoryId, {String? cursor}) async {
    final value = await runtime.call('catalog', 'list', {'categoryId': categoryId, 'cursor': ?cursor});
    return _itemPage(value);
  }

  Future<VodPage<VodItem>> search(String query, {String? cursor}) async {
    final value = await runtime.call('search', 'search', {'query': query, 'cursor': ?cursor});
    return _itemPage(value);
  }

  /// 热门搜索词（可选能力）：源在 search 命名空间提供
  /// getHotKeywords / hotKeywords / getHotWords 任一方法时才有数据；
  /// 源没提供返回空列表，界面不显示假数据。
  Future<List<String>> hotKeywords() async {
    for (final method in const ['getHotKeywords', 'hotKeywords', 'getHotWords']) {
      try {
        final value = await runtime.call('search', method, {}, timeout: const Duration(seconds: 10));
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
    for (final method in const ['suggest', 'getSuggestions']) {
      try {
        final value = await runtime.call('search', method, {'query': query}, timeout: const Duration(seconds: 8));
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
    final value = await runtime.call('media', 'getDetail', {'id': id});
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
          label: (playlist['label'] ?? playlist['title'] ?? '播放列表').toString(),
          kind: playlist['kind']?.toString() ?? 'main',
          episodes: episodes,
        ),
      );
    }
    final item = VodItem.fromJson(map);
    // 演职：优先 people 数组；插件只给导演/演员字符串时拆开补上
    final people = ((map['people'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => VodPerson.fromJson(e.cast<String, dynamic>()))
        .where((e) => e.name.isNotEmpty)
        .toList();
    if (people.isEmpty) {
      void addNames(dynamic raw, String role) {
        if (raw is! String || raw.isEmpty) return;
        for (final name in raw.split(RegExp(r'[,，/、]')).map((e) => e.trim()).where((e) => e.isNotEmpty).take(12)) {
          people.add(VodPerson(name: name, role: role));
        }
      }

      addNames(map['director'] ?? map['directors'], '导演');
      addNames(map['actor'] ?? map['actors'] ?? map['cast'], '演员');
    }
    final seasonLabels = <int, String>{};
    for (final raw in ((map['seasons'] as List?) ?? const []).whereType<Map>()) {
      final season = raw.cast<String, dynamic>();
      final number = (season['number'] as num?)?.toInt();
      final label = season['label']?.toString() ?? '';
      if (number != null && label.isNotEmpty) seasonLabels[number] = label;
    }
    return VodDetail(
      id: map['id']?.toString() ?? id,
      title: item.title,
      cover: item.cover,
      backdrop: item.backdrop,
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
          .map((e) => VodItem.fromJson(e.cast<String, dynamic>()))
          .where((e) => e.id.isNotEmpty && e.title.isNotEmpty)
          .toList(),
      seasonLabels: seasonLabels,
      playlists: playlists,
    );
  }

  Future<VodPlayback> resolvePlayback({required String mediaId, required String episodeId, String? playlistId, String? serverId}) async {
    final value = await runtime.call('media', 'resolvePlayback', {
      'mediaId': mediaId,
      'episodeId': episodeId,
      'playlistId': ?playlistId,
      'serverId': ?serverId,
      'reason': 'play',
      'codecs': ['h264', 'hevc'],
    }, timeout: const Duration(seconds: 45));
    return _playback(value);
  }

  Future<List<VodLiveGroup>> liveGroups() async {
    final value = await runtime.call('live', 'getGroups', {});
    final list = value is List ? value : _pageItems(value);
    return list.whereType<Map>().map((raw) {
      final map = raw.cast<String, dynamic>();
      return VodLiveGroup(id: map['id']?.toString() ?? '', label: (map['label'] ?? map['title'] ?? '').toString());
    }).toList();
  }

  Future<VodPage<VodLiveChannel>> liveChannels({String? groupId, String? cursor}) async {
    final value = await runtime.call('live', 'listChannels', {'groupId': ?groupId, 'cursor': ?cursor});
    final items = _pageItems(value)
        .whereType<Map>()
        .map((raw) {
          final map = raw.cast<String, dynamic>();
          return VodLiveChannel(
            id: map['id']?.toString() ?? '',
            name: (map['name'] ?? map['title'] ?? '').toString(),
            logo: VodItem.fromJson({'cover': map['logo']}).cover,
            now: map['now']?.toString() ?? '',
          );
        })
        .where((e) => e.id.isNotEmpty && e.name.isNotEmpty)
        .toList();
    return VodPage(items, _pageNext(value));
  }

  Future<VodPlayback> resolveLive(String channelId, {String? serverId}) async {
    final value = await runtime.call('live', 'resolve', {
      'channelId': channelId,
      'serverId': ?serverId,
      'codecs': ['h264', 'hevc'],
      'reason': 'play',
    }, timeout: const Duration(seconds: 45));
    final playback = _playback(value);
    // 直播流统一标记 live，播放页据此不显示进度条
    return VodPlayback(
      streams: playback.streams
          .map((e) => VodStream(url: e.url, format: e.format, kind: e.kind, label: e.label, live: true, headers: e.headers))
          .toList(),
      servers: playback.servers,
    );
  }

  VodPlayback _playback(dynamic value) {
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
    final merged = streams.map((stream) {
      final headers = {...runtime.meta.defaultHeaders, ...stream.headers};
      return VodStream(url: stream.url, format: stream.format, kind: stream.kind, label: stream.label, live: stream.live, headers: headers);
    }).toList();
    return VodPlayback(streams: merged, servers: servers);
  }

  VodPage<VodItem> _itemPage(dynamic value) {
    final items = _pageItems(value)
        .whereType<Map>()
        .map((e) => VodItem.fromJson(e.cast<String, dynamic>()))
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
