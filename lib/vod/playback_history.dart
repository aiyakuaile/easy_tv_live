import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:sp_util/sp_util.dart';

import '../plugin/plugin_models.dart';

/// 影视播放记录（断点续播 + 后续「观看历史」栏目共用同一份数据）。
///
/// 一条记录对应一部作品（源 + 作品 id 唯一），记录最近一次播放的
/// 集、秒数与总时长。详情页据此显示「继续播放 <原始集名>」并定位到秒；
/// 历史栏目直接读 [PlaybackHistory.all] 渲染列表（已按最近播放排序，
/// 带标题/封面/进度），收藏栏目后续可按同样的 key 另存一份集合。
class PlaybackHistoryEntry {
  /// 源标识（插件源 id），不同源的同名作品互不串扰。
  final String sourceId;
  final String sourceName;

  /// 作品 id（详情 id）。
  final String mediaId;

  /// 播放线路 id，续播时优先回到同一条线路。
  final String playlistId;

  /// 集 id 与序号（序号从 0 起，与选集列表下标一致）。
  final String episodeId;
  final int episodeIndex;
  final String episodeLabel;

  /// 已播秒数与总时长秒数（总时长未知为 0）。
  final int positionSec;
  final int durationSec;

  final String title;
  final String cover;

  /// 封面防盗链头与变换，历史列表显示封面时带上。
  final Map<String, String> coverHeaders;
  final VodImageTransform? coverTransform;

  /// 最近一次更新时间（毫秒时间戳），历史列表按此倒序。
  final int updatedAt;

  /// 是否已看完（最后一集播完，或已自动指向下一集开头时为 false）。
  final bool finished;

  const PlaybackHistoryEntry({
    required this.sourceId,
    this.sourceName = '',
    required this.mediaId,
    this.playlistId = '',
    this.episodeId = '',
    this.episodeIndex = 0,
    this.episodeLabel = '',
    this.positionSec = 0,
    this.durationSec = 0,
    this.title = '',
    this.cover = '',
    this.coverHeaders = const {},
    this.coverTransform,
    this.updatedAt = 0,
    this.finished = false,
  });

  /// 唯一键：源 + 作品。
  String get key => '$sourceId|$mediaId';

  /// 播放进度 0–1，总时长未知时为 0。
  double get progress => durationSec <= 0 ? 0 : (positionSec / durationSec).clamp(0.0, 1.0);

  /// 剩余秒数，总时长未知时为 -1。
  int get remainingSec => durationSec <= 0 ? -1 : durationSec - positionSec;

  /// 是否值得断点续播：播过开头、还没到片尾。
  /// 开头几秒不算进度；只剩片尾十几秒时从头/下一集更合理。
  bool get isResumable => !finished && positionSec >= 5 && (remainingSec < 0 || remainingSec > 15);

  PlaybackHistoryEntry copyWith({
    String? playlistId,
    String? episodeId,
    int? episodeIndex,
    String? episodeLabel,
    int? positionSec,
    int? durationSec,
    int? updatedAt,
    bool? finished,
  }) => PlaybackHistoryEntry(
    sourceId: sourceId,
    sourceName: sourceName,
    mediaId: mediaId,
    playlistId: playlistId ?? this.playlistId,
    episodeId: episodeId ?? this.episodeId,
    episodeIndex: episodeIndex ?? this.episodeIndex,
    episodeLabel: episodeLabel ?? this.episodeLabel,
    positionSec: positionSec ?? this.positionSec,
    durationSec: durationSec ?? this.durationSec,
    title: title,
    cover: cover,
    coverHeaders: coverHeaders,
    coverTransform: coverTransform,
    updatedAt: updatedAt ?? this.updatedAt,
    finished: finished ?? this.finished,
  );

  Map<String, dynamic> toJson() => {
    'sourceId': sourceId,
    'sourceName': sourceName,
    'mediaId': mediaId,
    'playlistId': playlistId,
    'episodeId': episodeId,
    'episodeIndex': episodeIndex,
    'episodeLabel': episodeLabel,
    'positionSec': positionSec,
    'durationSec': durationSec,
    'title': title,
    'cover': cover,
    'coverHeaders': coverHeaders,
    if (coverTransform != null) 'coverTransform': coverTransform!.toJson(),
    'updatedAt': updatedAt,
    'finished': finished,
  };

  factory PlaybackHistoryEntry.fromJson(Map<String, dynamic> json) => PlaybackHistoryEntry(
    sourceId: json['sourceId']?.toString() ?? '',
    sourceName: json['sourceName']?.toString() ?? '',
    mediaId: json['mediaId']?.toString() ?? '',
    playlistId: json['playlistId']?.toString() ?? '',
    episodeId: json['episodeId']?.toString() ?? '',
    episodeIndex: (json['episodeIndex'] as num?)?.toInt() ?? 0,
    episodeLabel: json['episodeLabel']?.toString() ?? '',
    positionSec: (json['positionSec'] as num?)?.toInt() ?? 0,
    durationSec: (json['durationSec'] as num?)?.toInt() ?? 0,
    title: json['title']?.toString() ?? '',
    cover: VodImageRef.fromValue(json['cover']).url,
    coverHeaders: json['coverHeaders'] is Map
        ? (json['coverHeaders'] as Map).map((k, v) => MapEntry(k.toString(), v.toString()))
        : VodImageRef.fromValue(json['cover']).headers,
    coverTransform: json['coverTransform'] is Map
        ? VodImageTransform.fromJson((json['coverTransform'] as Map).cast<String, dynamic>())
        : VodImageRef.fromValue(json['cover']).transform,
    updatedAt: (json['updatedAt'] as num?)?.toInt() ?? 0,
    finished: json['finished'] == true,
  );
}

/// 播放页需要的作品上下文：详情页打开播放页时传入，
/// 播放页据此写记录；为空（直播频道等）则不记录。
class PlaybackHistoryContext {
  final String sourceId;
  final String sourceName;
  final String mediaId;
  final String playlistId;
  final String title;
  final String cover;
  final Map<String, String> coverHeaders;
  final VodImageTransform? coverTransform;

  const PlaybackHistoryContext({
    required this.sourceId,
    this.sourceName = '',
    required this.mediaId,
    this.playlistId = '',
    this.title = '',
    this.cover = '',
    this.coverHeaders = const {},
    this.coverTransform,
  });
}

/// 播放记录存储。底层走 sp_util 的字符串键值，整表 JSON 一次读写，
/// 条数有上限，低端盒子上读写开销可忽略。
abstract final class PlaybackHistory {
  static const String _storageKey = 'vod_playback_history_v1';

  /// 最多保留条数，超出丢最旧的。
  static const int maxEntries = 200;

  /// 记录变化信号：播放写入/删除后，首页「观看历史」栏目即时刷新。
  static final ValueNotifier<int> changes = ValueNotifier(0);

  /// 全部记录，最近播放的在最前。历史栏目直接用这个列表。
  static List<PlaybackHistoryEntry> all() => decode(SpUtil.getString(_storageKey, defValue: ''));

  /// 查一部作品的记录，没有返回 null。
  static PlaybackHistoryEntry? forMedia(String sourceId, String mediaId) {
    if (sourceId.isEmpty || mediaId.isEmpty) return null;
    for (final entry in all()) {
      if (entry.sourceId == sourceId && entry.mediaId == mediaId) return entry;
    }
    return null;
  }

  /// 写入/更新一条记录（同源同作品覆盖旧的，并排到最前）。
  static Future<void> save(PlaybackHistoryEntry entry) async {
    if (entry.sourceId.isEmpty || entry.mediaId.isEmpty) return;
    final stamped = entry.updatedAt > 0 ? entry : entry.copyWith(updatedAt: DateTime.now().millisecondsSinceEpoch);
    await SpUtil.putString(_storageKey, encode(upsert(all(), stamped)));
    changes.value++;
  }

  /// 删除一部作品的记录（历史栏目单条删除用）。
  static Future<void> remove(String sourceId, String mediaId) async {
    final entries = all().where((e) => !(e.sourceId == sourceId && e.mediaId == mediaId)).toList();
    await SpUtil.putString(_storageKey, encode(entries));
    changes.value++;
  }

  /// 清空全部记录（历史栏目清空用）。
  static Future<void> clear() async {
    await SpUtil.putString(_storageKey, '');
    changes.value++;
  }

  // ---- 纯逻辑（可单测，不碰存储）----

  /// 把 [entry] 并入列表：同 key 旧记录移除，新记录置顶，
  /// 按更新时间倒序并截断到 [cap] 条。
  static List<PlaybackHistoryEntry> upsert(List<PlaybackHistoryEntry> entries, PlaybackHistoryEntry entry, {int cap = maxEntries}) {
    final rest = entries.where((e) => e.key != entry.key).toList();
    final merged = [entry, ...rest]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return merged.length <= cap ? merged : merged.sublist(0, cap);
  }

  static String encode(List<PlaybackHistoryEntry> entries) => jsonEncode(entries.map((e) => e.toJson()).toList());

  /// 解析整表 JSON；损坏/为空返回空列表，绝不抛错拖垮详情页。
  static List<PlaybackHistoryEntry> decode(String? raw) {
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final entries = decoded
          .whereType<Map>()
          .map((e) => PlaybackHistoryEntry.fromJson(e.cast<String, dynamic>()))
          .where((e) => e.sourceId.isNotEmpty && e.mediaId.isNotEmpty)
          .toList();
      entries.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      return entries;
    } catch (_) {
      return const [];
    }
  }
}
