import 'package:path/path.dart' as p;
import 'package:sp_util/sp_util.dart';

import '../entity/sub_scribe_model.dart';
import '../generated/l10n.dart';
import '../plugin/plugin_host.dart';
import '../plugin/plugin_store.dart';
import '../widget/app_loading.dart';
import '../widget/app_toast.dart';
import 'date_util.dart';
import 'log_util.dart';
import 'm3u_util.dart';

/// 在线订阅添加的统一入口：自动识别影视订阅（插件列表/单个插件），
/// 其余按直播订阅处理。订阅管理页手动添加与手机协助网页推送共用，
/// 避免两处复制识别/去重/保存逻辑。返回 true 表示已添加。
/// 订阅链接拆分结果：主体（scheme+host+path）+ query 参数逐个 + fragment。
class SubscriptionLinkParts {
  final String base;
  final List<MapEntry<String, String>> params;

  /// 链接里原本就有的参数（不含为方便添加而补齐的空 tl/ua），只读展示用。
  final List<MapEntry<String, String>> rawParams;
  final String fragment;
  const SubscriptionLinkParts({required this.base, required this.params, this.rawParams = const [], this.fragment = ''});
}

/// 静默添加一条订阅的结果（远程配置批量添加用，不弹 toast/loading）。
enum SubscriptionAddOutcome {
  /// 新加了一条直播订阅。
  addedLive,

  /// 新加了一条影视订阅。
  addedVod,

  /// 链接已存在（直播或影视），跳过。
  exists,

  /// 不是 http 链接，没加。
  invalid,
}

class SubscriptionAddUtil {
  SubscriptionAddUtil._();

  /// 直播与影视是否一条订阅都没有（首次安装/删光后）。
  static bool get hasAnySubscription => M3uUtil.liveSubscriptionsSync().isNotEmpty || PluginStore.loadSubscriptions().isNotEmpty;

  /// 静默添加：自动识别直播/影视，已存在跳过，不弹任何提示，
  /// 也不做激活（激活时机由调用方决定：手动添加的首个订阅规则、
  /// 远程配置的清单首个订阅规则）。识别失败抛异常，
  /// 调用方决定提示还是记日志跳过。[selectLive] 为 true 时
  /// 新加的直播订阅设为选中（切回直播时使用哪一条）。
  /// 返回结果与影视添加时跳过的不支持条目数。
  static Future<({SubscriptionAddOutcome outcome, int skipped})> addOnlineSubscriptionQuiet(String url, {bool selectLive = false}) async {
    final res = url.trim();
    final live = await M3uUtil.getLocalData();
    if (live.any((element) => element.link == res) || PluginStore.loadSubscriptions().any((e) => e.url == res)) {
      return (outcome: SubscriptionAddOutcome.exists, skipped: 0);
    }
    if (!res.startsWith('http')) {
      return (outcome: SubscriptionAddOutcome.invalid, skipped: 0);
    }
    final skipped = await PluginStore.tryAddVodSubscription(res);
    if (skipped >= 0) {
      return (outcome: SubscriptionAddOutcome.addedVod, skipped: skipped);
    }
    live.add(
      SubScribeModel(
        time: DateUtil.formatDate(DateTime.now(), format: DateFormats.full),
        link: res,
        selected: selectLive,
      ),
    );
    await M3uUtil.saveLocalData(live);
    return (outcome: SubscriptionAddOutcome.addedLive, skipped: 0);
  }

  static Future<bool> addOnlineSubscription(String url) async {
    final res = url.trim();
    LogUtil.v('添加网络订阅源::::：$res');
    // 添加前无任何订阅时，这是第一个订阅：自动设为使用中
    // 并切到对应首页，不用再手动启用。后加的订阅不抢激活、
    // 不切首页，由用户在订阅管理手动启用切换。
    final isFirst = !hasAnySubscription;
    if (!res.startsWith('http')) {
      // 本地文件路径等非 http 输入与已存直播链接重复时提示重复，
      // 其余提示链接不对；都不走识别、不闪 loading。
      final live = await M3uUtil.getLocalData();
      AppToast.show(live.any((element) => element.link == res) ? S.current.addRepeat : S.current.addNoHttpLink);
      return false;
    }
    try {
      AppLoading.show(status: S.current.setIdentifyingSubscription);
      final result = await addOnlineSubscriptionQuiet(res, selectLive: isFirst);
      switch (result.outcome) {
        case SubscriptionAddOutcome.addedVod:
          if (isFirst) await PluginStore.activateVod(res);
          final parts = [S.current.setVodSubscriptionAdded, if (result.skipped > 0) S.current.cmsSkippedSources(result.skipped)];
          AppToast.success(parts.join('，'));
          return true;
        case SubscriptionAddOutcome.addedLive:
          if (isFirst) await PluginStore.activateLive();
          return true;
        case SubscriptionAddOutcome.exists:
          // 已存在的影视订阅按添加成功提示（原行为），直播提示重复。
          if (PluginStore.loadSubscriptions().any((e) => e.url == res)) {
            AppToast.success(S.current.setVodSubscriptionAdded);
            return true;
          }
          AppToast.show(S.current.addRepeat);
          return false;
        case SubscriptionAddOutcome.invalid:
          AppToast.show(S.current.addNoHttpLink);
          return false;
      }
    } catch (e) {
      LogUtil.v('添加订阅失败: $e');
      AppToast.error(e is PluginCallException && e.message.isNotEmpty ? e.message : S.current.downloadFailedCheckNetwork);
      return false;
    } finally {
      AppLoading.dismiss();
    }
  }

  /// 订阅显示名：与订阅卡片一致（tl 参数、本地文件名、链接末段）。
  static String displayName(SubScribeModel model) {
    final link = model.link ?? '';
    if (link.contains('?')) {
      final tl = Uri.tryParse(link)?.queryParameters['tl'];
      if (tl != null) return tl;
    }
    if (model.local == true) return p.basename(link);
    return link.split('?').first.split('/').last;
  }

  /// 拆链接：主体与 query 参数分开，供编辑弹窗逐个输入框修改。
  /// 例：https://a.com/list.m3u?tl=我的源&token=abc
  ///   -> base=https://a.com/list.m3u, params=[tl=我的源, token=abc]
  /// 支持的参数固定显示（方便添加）：tl 订阅名称、ua User-Agent。
  static const supportedParams = ['tl', 'ua'];

  static SubscriptionLinkParts splitLink(String link) {
    final uri = Uri.tryParse(link.trim());
    final SubscriptionLinkParts parts;
    if (uri == null || !uri.hasScheme) {
      final q = link.indexOf('?');
      parts = q < 0
          ? SubscriptionLinkParts(base: link.trim(), params: const [])
          : SubscriptionLinkParts(base: link.substring(0, q), params: _parseQuery(link.substring(q + 1)));
    } else {
      final base = uri.replace(query: '', fragment: '').toString().replaceAll(RegExp(r'[?#]+$'), '');
      parts = SubscriptionLinkParts(base: base, params: _parseQuery(uri.query), fragment: uri.fragment);
    }
    final params = [...parts.params];
    for (final key in supportedParams) {
      if (!params.any((e) => e.key == key)) params.add(MapEntry(key, ''));
    }
    // tl/ua 排前面，其余保持原序。
    params.sort((a, b) {
      final ia = supportedParams.indexOf(a.key), ib = supportedParams.indexOf(b.key);
      if (ia >= 0 && ib >= 0) return ia.compareTo(ib);
      if (ia >= 0) return -1;
      if (ib >= 0) return 1;
      return 0;
    });
    return SubscriptionLinkParts(base: parts.base, params: params, rawParams: parts.params, fragment: parts.fragment);
  }

  static List<MapEntry<String, String>> _parseQuery(String query) {
    if (query.isEmpty) return const [];
    return [
      for (final pair in query.split('&'))
        if (pair.isNotEmpty)
          MapEntry(
            Uri.decodeQueryComponent(pair.split('=').first),
            pair.contains('=') ? Uri.decodeQueryComponent(pair.substring(pair.indexOf('=') + 1)) : '',
          ),
    ];
  }

  /// 拼链接：主体 + 参数（逐个编码）+ fragment，保存时重新拼成完整链接。
  static String joinLink(String base, List<MapEntry<String, String>> params, {String fragment = ''}) {
    var result = base.trim();
    while (result.endsWith('?') || result.endsWith('&')) {
      result = result.substring(0, result.length - 1);
    }
    final filled = params.where((e) => e.value.trim().isNotEmpty).toList();
    if (filled.isNotEmpty) {
      final query = filled.map((e) => '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}').join('&');
      result = '$result${result.contains('?') ? '&' : '?'}$query';
    }
    if (fragment.isNotEmpty) result = '$result#$fragment';
    return result;
  }

  /// 链接里的 tl（订阅名称），没有返回 null。
  static String? tlOf(String link) {
    final tl = Uri.tryParse(link.trim())?.queryParameters['tl']?.trim();
    return tl == null || tl.isEmpty ? null : tl;
  }

  /// 只更新链接的 tl 参数：主体、其余参数原文与 fragment 保持不变，
  /// tl 为空时移除 tl。影视源仅支持改 tl，保存走这里拼接。
  static String withTl(String link, String tl) => _withParams(link, {'tl': tl});

  /// 只更新链接的 tl/ua 参数：主体、其余参数原文与 fragment 保持不变，
  /// 空值移除对应参数。直播源仅支持改 tl/ua，保存走这里拼接。
  static String withTlUa(String link, {required String tl, required String ua, String? base}) =>
      _withParams(link, {'tl': tl, 'ua': ua}, baseOverride: base);

  static String _withParams(String link, Map<String, String> updates, {String? baseOverride}) {
    var rest = link.trim();
    var fragment = '';
    final hash = rest.indexOf('#');
    if (hash >= 0) {
      fragment = rest.substring(hash);
      rest = rest.substring(0, hash);
    }
    final q = rest.indexOf('?');
    final base = baseOverride?.trim().isNotEmpty == true ? baseOverride!.trim() : (q < 0 ? rest : rest.substring(0, q));
    final segments = q < 0 ? <String>[] : rest.substring(q + 1).split('&').where((e) => e.isNotEmpty).toList();
    final replacedKeys = <String>{};
    final next = <String>[];
    for (final segment in segments) {
      final key = segment.split('=').first;
      String decodedKey;
      try {
        decodedKey = Uri.decodeQueryComponent(key);
      } catch (_) {
        decodedKey = key;
      }
      if (updates.containsKey(decodedKey)) {
        final value = updates[decodedKey]!.trim();
        if (value.isNotEmpty && !replacedKeys.contains(decodedKey)) {
          next.add('$decodedKey=${Uri.encodeQueryComponent(value)}');
          replacedKeys.add(decodedKey);
        }
      } else {
        next.add(segment);
      }
    }
    for (final entry in updates.entries) {
      final value = entry.value.trim();
      if (value.isNotEmpty && !replacedKeys.contains(entry.key)) {
        next.add('${entry.key}=${Uri.encodeQueryComponent(value)}');
      }
    }
    final query = next.isEmpty ? '' : '?${next.join('&')}';
    return '$base$query$fragment';
  }

  /// 新旧链接是否只差 tl：主体、fragment 及其余参数原文必须完全一致。
  /// 影视源编辑服务端校验用，改主体/ua/其他参数一律拒绝。
  static bool onlyTlChanged(String oldLink, String newLink) => _onlyParamsChanged(oldLink, newLink, const {'tl'});

  /// 新旧链接是否只差主体/tl/ua：fragment 及其余参数原文必须完全一致。
  /// 直播源编辑服务端校验用，主体可改，改其他参数/fragment 一律拒绝。
  static bool onlyTlUaChanged(String oldLink, String newLink) =>
      _onlyParamsChanged(oldLink, newLink, const {'tl', 'ua'}, allowBaseChange: true);

  static bool _onlyParamsChanged(String oldLink, String newLink, Set<String> editableKeys, {bool allowBaseChange = false}) {
    List<String> signature(String link) {
      var rest = link.trim();
      var fragment = '';
      final hash = rest.indexOf('#');
      if (hash >= 0) {
        fragment = rest.substring(hash);
        rest = rest.substring(0, hash);
      }
      final q = rest.indexOf('?');
      final base = q < 0 ? rest : rest.substring(0, q);
      final segments = q < 0 ? const <String>[] : rest.substring(q + 1).split('&').where((e) => e.isNotEmpty);
      return [
        if (!allowBaseChange) base,
        fragment,
        for (final segment in segments)
          if (!_isEditableSegment(segment, editableKeys)) segment,
      ];
    }

    final a = signature(oldLink), b = signature(newLink);
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static bool _isEditableSegment(String segment, Set<String> editableKeys) {
    final key = segment.split('=').first;
    try {
      return editableKeys.contains(Uri.decodeQueryComponent(key));
    } catch (_) {
      return editableKeys.contains(key);
    }
  }

  /// 删除后校正激活状态：所有订阅都可删（含使用中/本地），
  /// 删掉使用中的自动切到其他订阅（同类优先，其次另一类），
  /// 删光则回空首页（hasAnySubscription 为 false 时首页显示空状态）。
  static Future<void> reconcileActiveAfterDelete() async {
    final live = await M3uUtil.getLocalData();
    final vod = PluginStore.loadSubscriptions();
    final state = PluginStore.activeState;
    if (state.isVod && vod.any((e) => e.url == state.vodUrl)) return;
    if (!state.isVod && live.any((e) => e.selected == true)) return;
    // 激活的已被删：同类优先。
    if (state.isVod && vod.isNotEmpty) {
      await PluginStore.activateVod(vod.first.url);
      return;
    }
    if (live.isNotEmpty) {
      for (var i = 0; i < live.length; i++) {
        live[i].selected = i == 0;
      }
      await M3uUtil.saveLocalData(live);
      await SpUtil.remove('m3u_cache');
      await PluginStore.activateLive();
      return;
    }
    if (vod.isNotEmpty) {
      await PluginStore.activateVod(vod.first.url);
      return;
    }
    await SpUtil.remove('m3u_cache');
    await PluginStore.activateLive();
  }

  /// 删除一条直播订阅：所有订阅都可删（含使用中/本地），
  /// 删使用中后自动回落到其他订阅或空状态。
  /// 返回 null 成功，否则失败文案。
  static Future<String?> deleteSubscriptionLink(String link) async {
    final list = await M3uUtil.getLocalData();
    final index = list.indexWhere((e) => e.link == link);
    if (index < 0) return S.current.tvParsePushError;
    list.removeAt(index);
    await M3uUtil.saveLocalData(list);
    await reconcileActiveAfterDelete();
    return null;
  }

  /// 编辑一条直播订阅链接（订阅卡片与手机协助网页共用）。
  /// 本地源不可编辑，与卡片规则一致。
  /// 返回 null 表示成功，否则为失败提示文案。
  static Future<String?> editSubscriptionLink(String oldLink, String newLink) async {
    final res = newLink.trim();
    if (!res.startsWith('http')) return S.current.addNoHttpLink;
    final list = await M3uUtil.getLocalData();
    final index = list.indexWhere((e) => e.link == oldLink);
    if (index < 0) return S.current.tvParsePushError;
    final model = list[index];
    if (model.local == true) return S.current.tvParsePushError;
    if (res == oldLink) return null;
    if (list.any((e) => e.link == res)) return S.current.addRepeat;
    model.link = res;
    await M3uUtil.saveLocalData(list);
    // 编辑的是当前使用中的源：清频道缓存，下次进直播按新链接拉取。
    if (model.selected == true) await SpUtil.remove('m3u_cache');
    return null;
  }
}
