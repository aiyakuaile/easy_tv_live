import 'package:dio/dio.dart';
import 'package:sp_util/sp_util.dart';

import '../generated/l10n.dart';
import 'log_util.dart';

/// 数据代理模式：直连 / 自动（多线路竞速、失败切换）/ 手动（指定一条代理）。
enum DataProxyMode { direct, auto, manual }

/// 一条 GitHub 访问线路（直连、jsDelivr 或前缀拼接代理）。
class ProxyRoute {
  final String id;
  final String _label;

  /// 前缀拼接代理的地址前缀；直连与 jsDelivr 为空（jsDelivr 是改写格式）。
  final String prefix;

  const ProxyRoute({required this.id, required this._label, this.prefix = ''});

  /// 展示名：直连按当前语言（S 未加载时回落中文），其余为域名原样。
  String get label {
    if (id != 'direct') return _label;
    try {
      return S.current.directConnection;
    } catch (_) {
      return _label;
    }
  }
}

/// 某条线路对某个原始 URL 的具体请求地址。
class ProxyCandidate {
  final ProxyRoute route;
  final String url;

  const ProxyCandidate(this.route, this.url);
}

/// 单条线路测速结果。
class ProxyProbeResult {
  final ProxyRoute route;

  /// 往返耗时（毫秒）；失败为 null。
  final int? millis;
  final bool ok;

  const ProxyProbeResult({required this.route, required this.ok, this.millis});

  String get statusLabel => ok ? '${millis}ms' : S.current.unavailable;
}

/// GitHub 资源访问线路管理。
///
/// 所有 GitHub 请求（版本检查、远程配置默认源、字体、赞赏、APK 下载、
/// 影视插件订阅的 manifest 与插件 JS）
/// 都先传原始 github.com / raw.githubusercontent.com 地址进来，
/// 由这里按当前模式展开成候选线路：
/// - 直连：只有原始地址；
/// - 手动：只有用户选的那条代理；
/// - 自动：全部线路（raw 小文件额外加 jsDelivr），上次最快的排最前，
///   小文件竞速谁先成功用谁，大文件顺序尝试、失败换线断点续下。
///
/// 旧版设置（dataValueProxy：0 关闭 / 1 代理1 / 2 代理2）自动迁移：
/// 0 → 直连，1 → 自动（原代理已下线），2 → 手动 ghp.keleyaa.com。
class GithubProxy {
  GithubProxy._();

  static const directRoute = ProxyRoute(id: 'direct', label: '直连');
  static const jsDelivrRoute = ProxyRoute(id: 'jsdelivr', label: 'jsDelivr');

  /// 手动可选的代理线路（前缀拼接模式）。
  static const List<ProxyRoute> proxyRoutes = [
    ProxyRoute(id: 'gh-proxy', label: 'gh-proxy.com', prefix: 'https://gh-proxy.com/'),
    ProxyRoute(id: 'fastgit', label: 'fastgit.cc', prefix: 'https://fastgit.cc/'),
    ProxyRoute(id: 'tvv', label: 'tvv.tw', prefix: 'https://tvv.tw/'),
    ProxyRoute(id: 'imciel', label: 'ghproxy.imciel.com', prefix: 'https://ghproxy.imciel.com/'),
    ProxyRoute(id: 'keleyaa', label: 'ghp.keleyaa.com', prefix: 'http://ghp.keleyaa.com/'),
  ];

  static const _modeKey = 'dataProxyMode';
  static const _manualRouteKey = 'dataProxyManualRoute';
  static const _fastestRouteKey = 'dataProxyFastestRoute';
  static const _legacyKey = 'dataValueProxy';

  static DataProxyMode? _mode;
  static String? _manualRouteId;

  /// 当前模式（首次读取时做旧设置迁移并落盘）。
  static DataProxyMode get mode {
    _ensureLoaded();
    return _mode!;
  }

  /// 手动模式选中的线路。
  static ProxyRoute get manualRoute {
    _ensureLoaded();
    return routeById(_manualRouteId) ?? proxyRoutes.first;
  }

  static ProxyRoute? routeById(String? id) {
    if (id == directRoute.id) return directRoute;
    if (id == jsDelivrRoute.id) return jsDelivrRoute;
    for (final route in proxyRoutes) {
      if (route.id == id) return route;
    }
    return null;
  }

  static void setMode(DataProxyMode mode) {
    _ensureLoaded();
    _mode = mode;
    SpUtil.putString(_modeKey, mode.name);
  }

  static void setManualRoute(String routeId) {
    _ensureLoaded();
    if (routeById(routeId) == null) return;
    _manualRouteId = routeId;
    SpUtil.putString(_manualRouteKey, routeId);
  }

  /// 旧版整数设置 → 新模式/线路（远程配置下发旧值时也走这里）。
  static ({DataProxyMode mode, String? manualRouteId}) migrateLegacy(int legacy) {
    return switch (legacy) {
      0 => (mode: DataProxyMode.direct, manualRouteId: null),
      2 => (mode: DataProxyMode.manual, manualRouteId: 'keleyaa'),
      _ => (mode: DataProxyMode.auto, manualRouteId: null),
    };
  }

  static void _ensureLoaded() {
    if (_mode != null) return;
    final savedMode = SpUtil.getString(_modeKey, defValue: '') ?? '';
    _manualRouteId = SpUtil.getString(_manualRouteKey, defValue: '') ?? '';
    if (_manualRouteId!.isEmpty) _manualRouteId = null;
    final parsed = DataProxyMode.values.where((m) => m.name == savedMode).firstOrNull;
    if (parsed != null) {
      _mode = parsed;
      return;
    }
    // 无新设置：按旧值迁移（旧默认 1 → 自动）。
    final legacy = SpUtil.getInt(_legacyKey, defValue: 1) ?? 1;
    final migrated = migrateLegacy(legacy);
    _mode = migrated.mode;
    _manualRouteId ??= migrated.manualRouteId;
    SpUtil.putString(_modeKey, _mode!.name);
    if (_manualRouteId != null) SpUtil.putString(_manualRouteKey, _manualRouteId!);
    LogUtil.v('数据代理旧设置 $legacy 迁移为 ${_mode!.name}${_manualRouteId != null ? '/$_manualRouteId' : ''}');
  }

  /// 剥掉已知代理前缀（含已下线的），还原原始 GitHub 地址；非 GitHub 地址原样返回。
  static String normalize(String url) {
    final result = url.trim();
    // 历史存下的地址可能带着旧代理前缀（含已下线的）：只要里面嵌着
    // 原始 GitHub 地址，就从那里截出来重走新线路。
    for (final marker in const ['https://raw.githubusercontent.com/', 'https://github.com/']) {
      final index = result.indexOf(marker);
      if (index > 0) return result.substring(index);
    }
    return result;
  }

  static bool isGithubUrl(String url) {
    final uri = Uri.tryParse(normalize(url));
    if (uri == null) return false;
    return uri.host == 'github.com' || uri.host == 'raw.githubusercontent.com';
  }

  /// 把原始地址按某条线路改写；该线路不适用时返回 null（如 jsDelivr 下不了 release 附件）。
  static String? urlForRoute(ProxyRoute route, String originalUrl) {
    final url = normalize(originalUrl);
    if (route.id == directRoute.id) return url;
    if (route.id == jsDelivrRoute.id) return _jsDelivrUrl(url);
    return '${route.prefix}$url';
  }

  /// raw.githubusercontent.com/用户/仓库/分支/路径
  /// → cdn.jsdelivr.net/gh/用户/仓库@分支/路径
  static String? _jsDelivrUrl(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.host != 'raw.githubusercontent.com') return null;
    final segments = uri.pathSegments;
    if (segments.length < 4) return null;
    final owner = segments[0];
    final repo = segments[1];
    final branch = segments[2];
    final path = segments.sublist(3).join('/');
    return 'https://cdn.jsdelivr.net/gh/$owner/$repo@$branch/$path';
  }

  /// 按当前模式展开候选线路（自动模式上次最快的排最前）。
  /// [allowJsDelivr] 为 false 时自动模式不加 jsDelivr 线路：
  /// CDN 有缓存，manifest / 插件 JS 这类要拿最新版的文件不走它。
  static List<ProxyCandidate> candidatesFor(String originalUrl, {bool allowJsDelivr = true}) {
    final url = normalize(originalUrl);
    switch (mode) {
      case DataProxyMode.direct:
        return [ProxyCandidate(directRoute, url)];
      case DataProxyMode.manual:
        final route = manualRoute;
        final rewritten = urlForRoute(route, url);
        return [ProxyCandidate(route, rewritten ?? url)];
      case DataProxyMode.auto:
        final routes = <ProxyRoute>[
          if (allowJsDelivr && _jsDelivrUrl(url) != null) jsDelivrRoute,
          ...proxyRoutes,
          directRoute,
        ];
        final fastestId = SpUtil.getString(_fastestRouteKey, defValue: '') ?? '';
        routes.sort((a, b) {
          if (a.id == fastestId) return -1;
          if (b.id == fastestId) return 1;
          return 0;
        });
        return [
          for (final route in routes)
            if (urlForRoute(route, url) case final rewritten?) ProxyCandidate(route, rewritten),
        ];
    }
  }

  /// 记住自动模式下成功且最快的线路，下次优先。
  static void rememberFastest(String routeId) {
    SpUtil.putString(_fastestRouteKey, routeId);
  }

  /// 设置页测速：各线路请求同一个小文件（versions.json）量往返耗时。
  static Future<List<ProxyProbeResult>> probeAll() async {
    const probeUrl = 'https://raw.githubusercontent.com/aiyakuaile/easy_tv_live/main/versions_v3.json';
    final dio = Dio(BaseOptions(connectTimeout: const Duration(seconds: 6), receiveTimeout: const Duration(seconds: 6)));
    final routes = [directRoute, jsDelivrRoute, ...proxyRoutes];
    final results = await Future.wait([
      for (final route in routes)
        () async {
          final url = urlForRoute(route, probeUrl);
          if (url == null) return ProxyProbeResult(route: route, ok: false);
          final watch = Stopwatch()..start();
          try {
            final response = await dio.get<String>(url, options: Options(responseType: ResponseType.plain));
            watch.stop();
            final ok = response.statusCode == 200 && (response.data?.contains('latest_version') ?? false);
            return ProxyProbeResult(route: route, ok: ok, millis: ok ? watch.elapsedMilliseconds : null);
          } catch (_) {
            return ProxyProbeResult(route: route, ok: false);
          }
        }(),
    ]);
    dio.close(force: true);
    return results;
  }
}
