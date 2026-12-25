import 'dart:ui' show PlatformDispatcher;

import 'package:intl/intl.dart';
import 'package:sp_util/sp_util.dart';

/// 数据代理模式：关（直连）/ 自动（默认）。
/// 自动时仅中文语言走自建 Cloudflare GitHub 代理，失败回退原始直连；
/// 非中文语言始终直连。
enum DataProxyMode { off, auto }

/// 一次具体请求候选（自建代理或原始直连）。
class ProxyCandidate {
  /// 实际请求地址（代理时为前缀拼接地址）。
  final String url;

  /// 原始 GitHub 地址。
  final String originalUrl;

  /// 是否经自建代理。
  final bool viaProxy;

  const ProxyCandidate({required this.url, required this.originalUrl, required this.viaProxy});

  String get label => viaProxy ? 'proxy' : 'direct';

  /// 代理候选的标识头；直连为空。
  Map<String, String> get headers => viaProxy ? GithubProxy.clientHeaders : const {};

  /// 代理候选单独缩短连接超时，代理挂了尽快回退直连。
  Duration? get connectTimeout => viaProxy ? const Duration(seconds: 5) : null;
}

/// GitHub 资源访问线路管理。
///
/// 所有 GitHub 请求（版本检查、远程配置默认源、字体、赞赏、APK 下载、
/// 影视插件订阅 manifest 与插件 JS、CMS 源清单）都先传原始地址进来，
/// 由这里按当前设置给出有序候选：
/// - 关 / 非中文 / 代理域名未填：原始地址直连；
/// - 自动 + 中文：自建代理在前、原始直连在后，失败自动回退。
/// 仅代理 github.com、raw.githubusercontent.com、gist.github.com、
/// gist.githubusercontent.com 四个 host。
class GithubProxy {
  GithubProxy._();

  /// 自建 Cloudflare 代理域名（不带尾斜杠，拼接形态
  /// `$proxyBaseUrl/<原始URL>` 与 Worker 路径一致）。
  /// 域名不写进源码，编译时注入：CI 从仓库 Secret 读取，
  /// 本地调试启动参数加 `--dart-define=GH_PROXY_BASE_URL=https://<域名>`。
  /// 未注入时为空，自动模式直接走直连。
  static const proxyBaseUrl = String.fromEnvironment('GH_PROXY_BASE_URL');

  /// 与 Worker 的 CLIENT_ID 一致的应用标识，代理请求带此 header 才放行。
  static const _clientId = 'easytv-71e113d2e75ceeac64612b75';

  static const _githubHosts = {'github.com', 'raw.githubusercontent.com', 'gist.github.com', 'gist.githubusercontent.com'};

  static const _modeKey = 'dataProxyMode';

  static DataProxyMode? _mode;

  /// 当前模式（无设置默认自动；老 manual 升自动，老 direct 保留为关）。
  static DataProxyMode get mode {
    _mode ??= switch (SpUtil.getString(_modeKey, defValue: '') ?? '') {
      'direct' || 'off' => DataProxyMode.off,
      _ => DataProxyMode.auto,
    };
    return _mode!;
  }

  static void setMode(DataProxyMode mode) {
    _mode = mode;
    SpUtil.putString(_modeKey, mode.name);
  }

  /// 当前语言是否中文（跟随系统，无应用内语言设置）。
  static bool get isChinese {
    final locale = Intl.defaultLocale;
    if (locale != null && locale.isNotEmpty) return locale.startsWith('zh');
    return PlatformDispatcher.instance.locale.languageCode == 'zh';
  }

  /// 剥掉已知代理前缀（含已下线的公共线路与自建代理），还原原始地址；
  /// 非 GitHub 地址原样返回。
  static String normalize(String url) {
    final result = url.trim();
    for (final host in _githubHosts) {
      for (final scheme in const ['https', 'http']) {
        final marker = '$scheme://$host/';
        final index = result.indexOf(marker);
        if (index > 0) return result.substring(index);
      }
    }
    return result;
  }

  static bool isGithubUrl(String url) {
    final uri = Uri.tryParse(normalize(url));
    return uri != null && _githubHosts.contains(uri.host);
  }

  /// 代理标识头。
  static const clientHeaders = {'X-EasyTV-Client': _clientId};

  /// 非 GitHub 地址（如采集接口）直连失败时的代理候选：
  /// 自动 + 中文 + 代理域名已注入才有，否则 null（不重试）。
  /// Worker 侧只放行采集接口路径，调用方需自行限定目标形态。
  static ProxyCandidate? proxyCandidateFor(String originalUrl) {
    if (mode != DataProxyMode.auto || !isChinese || proxyBaseUrl.isEmpty) return null;
    final url = originalUrl.trim();
    return ProxyCandidate(url: '$proxyBaseUrl/$url', originalUrl: url, viaProxy: true);
  }

  /// 当前设置下这个原始地址的有序请求候选（代理在前、直连兜底）。
  static List<ProxyCandidate> candidatesFor(String originalUrl) {
    final url = normalize(originalUrl);
    final direct = ProxyCandidate(url: url, originalUrl: url, viaProxy: false);
    if (mode != DataProxyMode.auto || !isChinese || proxyBaseUrl.isEmpty || !isGithubUrl(url)) {
      return [direct];
    }
    return [ProxyCandidate(url: '$proxyBaseUrl/$url', originalUrl: url, viaProxy: true), direct];
  }
}
