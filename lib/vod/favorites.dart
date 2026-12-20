import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:sp_util/sp_util.dart';

import '../plugin/plugin_models.dart';

/// 影视收藏（追剧）：一条记录对应一部作品（源 + 作品 id 唯一）。
///
/// 只存打开详情需要的最小信息：源标识/源名、作品 id、标题、封面，
/// 以及收藏时所在的订阅地址（打开时优先在该订阅里找源，找不到再
/// 全订阅查找；源被关闭/删除时由调用方提示，不在这里崩溃）。
class FavoriteEntry {
  final String sourceId;
  final String sourceName;

  /// 收藏时所在的订阅地址，未知为空（打开时按源标识全订阅查找）。
  final String subscriptionUrl;
  final String mediaId;
  final String title;
  final String cover;

  /// 封面防盗链头与变换，收藏列表显示封面时带上。
  final Map<String, String> coverHeaders;
  final VodImageTransform? coverTransform;

  /// 收藏时间（毫秒时间戳），列表按此倒序（最近收藏在最前）。
  final int addedAt;

  const FavoriteEntry({
    required this.sourceId,
    this.sourceName = '',
    this.subscriptionUrl = '',
    required this.mediaId,
    this.title = '',
    this.cover = '',
    this.coverHeaders = const {},
    this.coverTransform,
    this.addedAt = 0,
  });

  String get key => '$sourceId|$mediaId';

  FavoriteEntry copyWith({
    int? addedAt,
    String? title,
    String? cover,
    Map<String, String>? coverHeaders,
    VodImageTransform? coverTransform,
    String? sourceName,
    String? subscriptionUrl,
  }) => FavoriteEntry(
    sourceId: sourceId,
    sourceName: sourceName ?? this.sourceName,
    subscriptionUrl: subscriptionUrl ?? this.subscriptionUrl,
    mediaId: mediaId,
    title: title ?? this.title,
    cover: cover ?? this.cover,
    coverHeaders: coverHeaders ?? this.coverHeaders,
    coverTransform: coverTransform ?? this.coverTransform,
    addedAt: addedAt ?? this.addedAt,
  );

  Map<String, dynamic> toJson() => {
    'sourceId': sourceId,
    'sourceName': sourceName,
    'subscriptionUrl': subscriptionUrl,
    'mediaId': mediaId,
    'title': title,
    'cover': cover,
    'coverHeaders': coverHeaders,
    if (coverTransform != null) 'coverTransform': coverTransform!.toJson(),
    'addedAt': addedAt,
  };

  factory FavoriteEntry.fromJson(Map<String, dynamic> json) => FavoriteEntry(
    sourceId: json['sourceId']?.toString() ?? '',
    sourceName: json['sourceName']?.toString() ?? '',
    subscriptionUrl: json['subscriptionUrl']?.toString() ?? '',
    mediaId: json['mediaId']?.toString() ?? '',
    title: json['title']?.toString() ?? '',
    cover: VodImageRef.fromValue(json['cover']).url,
    coverHeaders: json['coverHeaders'] is Map
        ? (json['coverHeaders'] as Map).map((k, v) => MapEntry(k.toString(), v.toString()))
        : VodImageRef.fromValue(json['cover']).headers,
    coverTransform: json['coverTransform'] is Map
        ? VodImageTransform.fromJson((json['coverTransform'] as Map).cast<String, dynamic>())
        : VodImageRef.fromValue(json['cover']).transform,
    addedAt: (json['addedAt'] as num?)?.toInt() ?? 0,
  );
}

/// 收藏存储。底层走 sp_util 字符串键值整表 JSON，与播放记录同套路，
/// 条数有上限，低端盒子上读写开销可忽略。
abstract final class VodFavorites {
  static const String _storageKey = 'vod_favorites_v1';

  /// 最多保留条数，超出丢最旧的。
  static const int maxEntries = 500;

  /// 收藏变化信号：详情页/长按菜单切换收藏后，首页「我的收藏」即时刷新。
  static final ValueNotifier<int> changes = ValueNotifier(0);

  /// 全部收藏，最近收藏的在最前。
  static List<FavoriteEntry> all() => decode(SpUtil.getString(_storageKey, defValue: ''));

  static bool isFavorite(String sourceId, String mediaId) {
    if (sourceId.isEmpty || mediaId.isEmpty) return false;
    return all().any((e) => e.sourceId == sourceId && e.mediaId == mediaId);
  }

  /// 切换收藏状态，返回切换后是否已收藏。
  static Future<bool> toggle(FavoriteEntry entry) async {
    if (entry.sourceId.isEmpty || entry.mediaId.isEmpty) return false;
    final entries = all();
    final exists = entries.any((e) => e.key == entry.key);
    final next = exists ? entries.where((e) => e.key != entry.key).toList() : upsert(entries, _stamped(entry));
    await SpUtil.putString(_storageKey, encode(next));
    changes.value++;
    return !exists;
  }

  /// 加入收藏（已收藏则更新标题/封面并置顶）。
  static Future<void> add(FavoriteEntry entry) async {
    if (entry.sourceId.isEmpty || entry.mediaId.isEmpty) return;
    await SpUtil.putString(_storageKey, encode(upsert(all(), _stamped(entry))));
    changes.value++;
  }

  static Future<void> remove(String sourceId, String mediaId) async {
    final entries = all().where((e) => !(e.sourceId == sourceId && e.mediaId == mediaId)).toList();
    await SpUtil.putString(_storageKey, encode(entries));
    changes.value++;
  }

  static Future<void> clear() async {
    await SpUtil.putString(_storageKey, '');
    changes.value++;
  }

  static FavoriteEntry _stamped(FavoriteEntry entry) =>
      entry.addedAt > 0 ? entry : entry.copyWith(addedAt: DateTime.now().millisecondsSinceEpoch);

  // ---- 纯逻辑（可单测，不碰存储）----

  /// 把 [entry] 并入列表：同 key 旧记录移除，新记录置顶，
  /// 按收藏时间倒序并截断到 [cap] 条。
  static List<FavoriteEntry> upsert(List<FavoriteEntry> entries, FavoriteEntry entry, {int cap = maxEntries}) {
    final rest = entries.where((e) => e.key != entry.key).toList();
    final merged = [entry, ...rest]..sort((a, b) => b.addedAt.compareTo(a.addedAt));
    return merged.length <= cap ? merged : merged.sublist(0, cap);
  }

  static String encode(List<FavoriteEntry> entries) => jsonEncode(entries.map((e) => e.toJson()).toList());

  /// 解析整表 JSON；损坏/为空返回空列表，绝不抛错拖垮首页。
  static List<FavoriteEntry> decode(String? raw) {
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final entries = decoded
          .whereType<Map>()
          .map((e) => FavoriteEntry.fromJson(e.cast<String, dynamic>()))
          .where((e) => e.sourceId.isNotEmpty && e.mediaId.isNotEmpty)
          .toList();
      entries.sort((a, b) => b.addedAt.compareTo(a.addedAt));
      return entries;
    } catch (_) {
      return const [];
    }
  }
}
