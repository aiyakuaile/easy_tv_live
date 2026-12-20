import 'dart:convert';

import 'package:sp_util/sp_util.dart';

/// 影视搜索历史：全局一份（跨源共用，片名本身与源无关），
/// 最近搜的在最前，去重，上限 20 条，可整体清空。
abstract final class VodSearchHistory {
  static const String _storageKey = 'vod_search_history_v1';
  static const int maxEntries = 20;

  static List<String> all() => decode(SpUtil.getString(_storageKey, defValue: ''));

  /// 记一次搜索（空词不记；重复词移到最前）。
  static Future<void> record(String query) async {
    final next = merge(all(), query);
    if (next.isEmpty) return;
    await SpUtil.putString(_storageKey, encode(next));
  }

  static Future<void> remove(String query) async {
    await SpUtil.putString(_storageKey, encode(all().where((e) => e != query).toList()));
  }

  static Future<void> clear() async {
    await SpUtil.putString(_storageKey, '');
  }

  // ---- 纯逻辑（可单测，不碰存储）----

  /// 把 [query] 并入历史：去首尾空白、去重、置顶、截断到 [cap] 条。
  static List<String> merge(List<String> entries, String query, {int cap = maxEntries}) {
    final word = query.trim();
    if (word.isEmpty) return List.of(entries);
    final merged = [word, ...entries.where((e) => e != word)];
    return merged.length <= cap ? merged : merged.sublist(0, cap);
  }

  static String encode(List<String> entries) => jsonEncode(entries);

  /// 解析历史 JSON；损坏/为空返回空列表，绝不抛错。
  static List<String> decode(String? raw) {
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final seen = <String>{};
      return decoded.map((e) => e.toString().trim()).where((e) => e.isNotEmpty && seen.add(e)).take(maxEntries).toList();
    } catch (_) {
      return const [];
    }
  }
}
