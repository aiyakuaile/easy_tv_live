import 'package:dio/dio.dart';
import 'package:sp_util/sp_util.dart';

import '../generated/l10n.dart';
import 'log_util.dart';

/// 数据代理模式：关闭（直连，默认）/ 手动（用户指定一条代理线路）。
/// 不再有自动竞速：用户选了才用，不选就不用。
enum DataProxyMode { direct, manual }

/// 一条 GitHub 访问线路（直连或前缀拼接代理）。
class ProxyRoute {
  final String id;
  final String _label;

  /// 前缀拼接代理的地址前缀；直连为空。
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
/// 影视插件订阅的 manifest 与插件 JS）都先传原始 github.com /
/// raw.githubusercontent.com 地址进来，由这里按当前设置改写：
/// - 关闭（默认）：原始地址直连，不走任何代理；
/// - 手动：只走用户选的那一条代理线路，失败不自动换线。
///
/// 旧设置迁移：旧「自动」→ 关闭；旧手动保留所选线路；
/// 更旧的整数设置（dataValueProxy：0 关闭 / 1 代理1 / 2 代理2）：
/// 0、1 → 关闭（代理1 已下线），2 → 手动 ghp.keleyaa.com。
class GithubProxy {
  GithubProxy._();

  static const directRoute = ProxyRoute(id: 'direct', label: '直连');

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
      2 => (mode: DataProxyMode.manual, manualRouteId: 'keleyaa'),
      _ => (mode: DataProxyMode.direct, manualRouteId: null),
    };
  }

  static void _ensureLoaded() {
    if (_mode != null) return;
    final savedMode = SpUtil.getString(_modeKey, defValue: '') ?? '';
    _manualRouteId = SpUtil.getString(_manualRouteKey, defValue: '') ?? '';
    if (_manualRouteId!.isEmpty) _manualRouteId = null;
    if (savedMode == DataProxyMode.manual.name) {
      // 手动保留所选线路；线路已不存在时回落关闭，不擅自换一条代理。
      final route = routeById(_manualRouteId);
      _mode = (route != null && route.id != directRoute.id) ? DataProxyMode.manual : DataProxyMode.direct;
      if (_mode == DataProxyMode.direct) SpUtil.putString(_modeKey, _mode!.name);
      return;
    }
    if (savedMode == DataProxyMode.direct.name) {
      _mode = DataProxyMode.direct;
      return;
    }
    if (savedMode == 'auto') {
      // 旧自动模式已去掉，迁移为关闭（直连）。
      _mode = DataProxyMode.direct;
      SpUtil.putString(_modeKey, _mode!.name);
      LogUtil.v('数据代理旧自动模式迁移为关闭（直连）');
      return;
    }
    // 无新设置：按更旧的整数值迁移（无旧值默认关闭）。
    final legacy = SpUtil.getInt(_legacyKey, defValue: 0) ?? 0;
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
    // 原始 GitHub 地址，就从那里截出来重走当前设置。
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

  /// 把原始地址按某条线路改写。
  static String urlForRoute(ProxyRoute route, String originalUrl) {
    final url = normalize(originalUrl);
    if (route.id == directRoute.id) return url;
    return '${route.prefix}$url';
  }

  /// 当前设置下这个原始地址实际要请求的线路与地址（只有一条）。
  static ProxyCandidate candidateFor(String originalUrl) {
    final url = normalize(originalUrl);
    if (mode == DataProxyMode.manual) {
      final route = manualRoute;
      return ProxyCandidate(route, urlForRoute(route, url));
    }
    return ProxyCandidate(directRoute, url);
  }

  /// 设置页测速：各线路请求同一个小文件（versions_v3.json）量往返耗时。
  static Future<List<ProxyProbeResult>> probeAll() async {
    const probeUrl = 'https://raw.githubusercontent.com/aiyakuaile/easy_tv_live/main/versions_v3.json';
    final dio = Dio(BaseOptions(connectTimeout: const Duration(seconds: 6), receiveTimeout: const Duration(seconds: 6)));
    final routes = [directRoute, ...proxyRoutes];
    final results = await Future.wait([
      for (final route in routes)
        () async {
          final url = urlForRoute(route, probeUrl);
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
