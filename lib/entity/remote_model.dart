import 'package:easy_tv_live/util/log_util.dart';

/// 远程配置 v3 模型：只认 `version: 3` 格式，其余格式直接抛
/// [FormatException] 不应用。字段原生 JSON 类型，全可选、缺失不改；
/// 单个字段类型/取值不对时跳过该字段并记日志，不拖垮整份配置。
class RemoteModel {
  RemoteModel({required this.dtaId, this.subscriptions, this.dataProxy, this.themeColor, this.font, this.fontScale});

  factory RemoteModel.fromJson(Map<String, dynamic> json) {
    final version = json['version'];
    if (version is! num || version != 3) {
      throw FormatException('远程配置 version 不是 3: $version');
    }
    final dtaId = json['dtaId'];
    if (dtaId is! int) {
      throw FormatException('远程配置 dtaId 不是整数: $dtaId');
    }
    return RemoteModel(
      dtaId: dtaId,
      subscriptions: _parseSubscriptions(json),
      dataProxy: _parseEnum(json, 'dataProxy', const {'auto', 'off'}),
      themeColor: _parseEnum(json, 'themeColor', const {'red', 'blue', 'green', 'orange', 'purple', 'teal', 'pink'}),
      font: _parseFont(json),
      fontScale: _parseFontScale(json),
    );
  }

  final int dtaId;

  /// 混合订阅链接（直播/影视逐条自动识别）；出现即全量替换全部订阅，
  /// 完全以远程清单为准（空数组清空），替换后激活清单顺序第一个
  /// 成功添加的订阅决定首页。null 表示配置没给，不动现有订阅。
  final List<String>? subscriptions;

  /// auto / off：数据代理模式；null 不改。
  final String? dataProxy;

  /// 主题色 id（AppTheme.colors 之一）；null 不改。
  final String? themeColor;

  /// 字体 {key, name, type}；null 不改。key=system 为系统默认。
  final ({String key, String name, String type})? font;

  /// 字号缩放 1.0–2.0；null 不改。
  final double? fontScale;

  static void _skip(String field, Object? value) {
    LogUtil.v('远程配置字段 $field 不合法，跳过: $value');
  }

  /// 枚举字符串字段：缺失返回 null，类型/取值不对跳过返回 null。
  static String? _parseEnum(Map<String, dynamic> json, String field, Set<String> allowed) {
    final value = json[field];
    if (value == null) return null;
    if (value is String && allowed.contains(value)) return value;
    _skip(field, value);
    return null;
  }

  static ({String key, String name, String type})? _parseFont(Map<String, dynamic> json) {
    final value = json['font'];
    if (value == null) return null;
    if (value is Map) {
      final key = value['key'];
      final name = value['name'];
      final type = value['type'];
      if (key is String && key.trim().isNotEmpty && (key == 'system' || (type is String && type.trim().isNotEmpty))) {
        return (key: key.trim(), name: name is String ? name : '', type: type is String ? type.trim() : '');
      }
    }
    _skip('font', value);
    return null;
  }

  static double? _parseFontScale(Map<String, dynamic> json) {
    final value = json['fontScale'];
    if (value == null) return null;
    if (value is num && value >= 1.0 && value <= 2.0) return value.toDouble();
    _skip('fontScale', value);
    return null;
  }

  static List<String>? _parseSubscriptions(Map<String, dynamic> json) {
    final value = json['subscriptions'];
    if (value == null) return null;
    if (value is! List) {
      _skip('subscriptions', value);
      return null;
    }
    final links = <String>[];
    for (final item in value) {
      if (item is String && item.trim().isNotEmpty) {
        final link = item.trim();
        if (!links.contains(link)) links.add(link);
      } else {
        _skip('subscriptions[]', item);
      }
    }
    // 清单非空却一条可用链接都没有：整字段跳过，避免把订阅误删光；
    // 明确给的空数组则照常返回空清单（全量替换为空）。
    if (value.isNotEmpty && links.isEmpty) {
      _skip('subscriptions', value);
      return null;
    }
    return links;
  }
}
