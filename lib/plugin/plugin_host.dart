import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto_pkg;
import 'package:dio/dio.dart';
import 'package:encrypt/encrypt.dart' as encrypt_pkg;
import 'package:flutter_qjs_next/flutter_qjs.dart';
import 'package:html/dom.dart' as html_dom;
import 'package:html/parser.dart' as html_parser;
import 'package:intl/intl.dart';
import 'package:pointycastle/api.dart' show Digest, PublicKeyParameter;
import 'package:pointycastle/asymmetric/api.dart' show RSAPublicKey;
import 'package:pointycastle/asymmetric/pkcs1.dart' show PKCS1Encoding;
import 'package:pointycastle/asymmetric/rsa.dart' show RSAEngine;
import 'package:pointycastle/digests/sha1.dart' show SHA1Digest;
import 'package:pointycastle/digests/sha256.dart' show SHA256Digest;
import 'package:sp_util/sp_util.dart';

import '../generated/l10n.dart';
import '../util/app_version.dart';
import '../util/http_error.dart';
import '../util/log_util.dart';
import 'plugin_models.dart';
import 'plugin_text_codec.dart';
import 'plugin_webview_page.dart';

/// 宿主实际支持的可选能力：注入 hg.env.features，插件 meta.requires
/// 也按同一份清单判定（另含基础方法名与别名，见 [_unsupportedRequires]）。
/// 只写真正实现的。webview 按平台动态判断：webview_flutter 只支持
/// Android/iOS/macOS，Windows/Linux 不报（插件应自行降级/提示）。
List<String> get hgHostFeatures => <String>[
  if (pluginWebViewSupported) 'webview',
  'charset.legacy',
  'crypto.rsaEncrypt',
  'codec.decodeText',
  'auth.form',
  'settings.form',
];

/// requires 里可接受的基础宿主方法（默认就有，不进 env.features）。
const _hgBasicFeatures = <String>{
  'http.fetch',
  'storage',
  'storage.get',
  'storage.set',
  'storage.delete',
  'storage.keys',
  'storage.clear',
  'cookies',
  'cookies.get',
  'cookies.set',
  'cookies.clear',
  'settings.get',
  'settings.getall',
  'endpoint',
  'log',
  'codec.base64encode',
  'codec.base64decode',
  'codec.hexencode',
  'codec.hexdecode',
  'codec.utf8encode',
  'codec.utf8decode',
  'crypto.digest',
  'crypto.hmac',
  'crypto.aesencrypt',
  'crypto.aesdecrypt',
  'crypto.randombytes',
  'crypto.randomuuid',
  'html.parse',
};

/// requires 写法别名 → 规范名（插件可能写 rsaEncrypt / authForm 等短名）。
const _hgFeatureAliases = <String, String>{
  'rsaencrypt': 'crypto.rsaencrypt',
  'decodetext': 'codec.decodetext',
  'authform': 'auth.form',
  'settingsform': 'settings.form',
  'webview.open': 'webview',
  'charsetlegacy': 'charset.legacy',
  'legacycharset': 'charset.legacy',
};

/// meta.requires 中宿主不支持的项（原样返回插件写法，便于报错展示）。
List<String> _unsupportedRequires(List<String> requires) {
  final supported = <String>{...hgHostFeatures.map((e) => e.toLowerCase()), ..._hgBasicFeatures};
  final unsupported = <String>[];
  for (final raw in requires) {
    var name = raw.trim().toLowerCase();
    if (name.startsWith('hg.')) name = name.substring(3);
    name = _hgFeatureAliases[name] ?? name;
    if (name.isNotEmpty && !supported.contains(name)) unsupported.add(raw.trim());
  }
  return unsupported;
}

/// 插件调用失败（插件抛错、超时、宿主错误统一成这个）。
class PluginCallException implements Exception {
  final String code;
  final String message;

  /// 运行时已被释放（会话层据此自动重建重试，不靠匹配本地化消息文本）。
  final bool unloaded;
  const PluginCallException(this.code, this.message, {this.unloaded = false});
  @override
  String toString() => message.isEmpty ? code : '$code: $message';
}

/// 一个已加载的影视源插件：独立 JS 运行时 + 宿主 API。
///
/// 插件文件是 ES 模块（export const meta / export default 工厂），
/// 这里把 export 语法转成普通脚本后在沙箱执行，工厂拿到的宿主对象
/// 由 JS 垫片构造，实际工作经桥调用 Dart 实现。
class PluginRuntime {
  final PluginMeta meta;
  final JavascriptRuntime _js;
  final _HostBridge _bridge;
  bool _disposed = false;

  /// 进行中的调用数。释放时若还有调用在飞（旋转/切源把首页会话
  /// 释放掉、详情/播放页的解析还没回来），JS 运行时延迟到最后
  /// 一个调用结束再真正销毁，避免在飞的 Promise 被腰斩。
  int _activeCalls = 0;
  bool _disposePending = false;

  bool get isDisposed => _disposed;

  /// 插件声明的镜像端点（endpoints.list()），无声明为空。
  List<({String id, String label, String url})> _endpoints = const [];

  /// 当前端点下标；请求失败自动换下一个镜像重试。
  int _endpointIndex = 0;

  List<({String id, String label, String url})> get endpoints => _endpoints;

  PluginRuntime._(this.meta, this._js, this._bridge);

  /// QuickJS C 栈上限。flutter_qjs_next 默认 Windows 只有 256KiB、
  /// 其他平台 1MiB（Windows 线程栈默认 1MiB，限额必须留余量），
  /// 结果同一批源手机能解析、Windows 全部 stack overflow。
  /// Windows 提到 512KiB（仍留一半线程栈给 Dart/FFI 帧），
  /// 其余平台与默认一致 1MiB。
  static int get _stackSize => Platform.isWindows ? 512 * 1024 : 1024 * 1024;

  /// 能力集合，如 {home, catalog, search, media}。
  Set<String> get capabilities => _bridge.capabilities;

  bool hasCapability(String name) => capabilities.contains(name);

  /// 只读 meta（不执行工厂）：在临时运行时里求值模块顶层。
  static PluginMeta readMeta(String source) {
    final js = getJavascriptRuntime(timeout: 5000, stackSize: _stackSize, memoryLimit: 32 * 1024 * 1024);
    try {
      final code = '${_transformModule(source)}\n;JSON.stringify(__meta || null);';
      final result = js.evaluate(code);
      if (result.isError) {
        LogUtil.v('插件加载失败详情: ${result.stringResult}');
        throw PluginCallException('LOAD_FAILED', S.current.vodErrorSourceUnavailable);
      }
      final decoded = jsonDecode(result.stringResult);
      if (decoded is! Map) {
        throw PluginCallException('LOAD_FAILED', S.current.pluginMissingMeta);
      }
      final meta = PluginMeta.fromJson(decoded.cast<String, dynamic>());
      if (meta.id.isEmpty || meta.name.isEmpty) {
        throw PluginCallException('LOAD_FAILED', S.current.pluginMetaIncomplete);
      }
      if (meta.protocol > 1) {
        throw PluginCallException('UNSUPPORTED', S.current.pluginProtocolTooNew);
      }
      final unsupported = _unsupportedRequires(meta.requires);
      if (unsupported.isNotEmpty) {
        LogUtil.v('插件[${meta.id}] 需要宿主不支持的能力: ${unsupported.join(', ')}');
        throw PluginCallException('UNSUPPORTED', '该源需要当前版本不支持的能力（${unsupported.join('、')}），请更新应用后再试');
      }
      return meta;
    } finally {
      js.dispose();
    }
  }

  /// 加载插件并执行工厂，枚举能力。
  static Future<PluginRuntime> load(String source, {Map<String, dynamic> settings = const {}}) async {
    final meta = readMeta(source);
    final bridge = _HostBridge(meta: meta, settings: settings);
    final js = getJavascriptRuntime(
      timeout: 10000,
      stackSize: _stackSize,
      memoryLimit: 64 * 1024 * 1024,
      webApis: const JsWebApis(modules: {JsWebModule.url, JsWebModule.encoding, JsWebModule.events}),
    );
    bridge.attach(js);
    final runtime = PluginRuntime._(meta, js, bridge);
    try {
      final code =
          '''
${_hostShim(meta, settings)}
${_transformModule(source)}
;globalThis.__plugin = __factory(globalThis.__hg);
;JSON.stringify(Object.keys(globalThis.__plugin || {}));
''';
      final result = js.evaluate(code);
      if (result.isError) {
        LogUtil.v('插件初始化失败详情: ${result.stringResult}');
        throw PluginCallException('LOAD_FAILED', S.current.vodErrorSourceUnavailable);
      }
      final keys = jsonDecode(result.stringResult);
      if (keys is List) {
        bridge.capabilities = keys.map((e) => e.toString()).toSet();
      }
      // 工厂可能返回 Promise，等它落定后再枚举一次
      final pending = await js.evaluateAsync(
        'Promise.resolve(globalThis.__plugin).then(p => { globalThis.__plugin = p; return JSON.stringify(Object.keys(p || {})); })',
      );
      js.executePendingJobs();
      final done = await js.handlePromise(pending, timeout: const Duration(seconds: 5));
      final resolvedKeys = jsonDecode(done.stringResult);
      if (resolvedKeys is List && resolvedKeys.isNotEmpty) {
        bridge.capabilities = resolvedKeys.map((e) => e.toString()).toSet();
      }
      await runtime._loadEndpoints();
      return runtime;
    } catch (e) {
      runtime.dispose();
      if (e is PluginCallException) rethrow;
      LogUtil.v('插件初始化失败详情: $e');
      throw PluginCallException('LOAD_FAILED', S.current.vodErrorSourceUnavailable);
    }
  }

  /// 调用插件能力方法，如 call('search', 'search', {query: 'x'})。
  /// 返回 JSON 结构（Map/List/标量），插件抛错转成 [PluginCallException]。
  Future<dynamic> call(
    String namespace,
    String method,
    Map<String, dynamic> params, {
    Duration timeout = const Duration(seconds: 30),
  }) async {
    if (_disposed) throw PluginCallException('INTERNAL', S.current.pluginUnloaded, unloaded: true);
    _activeCalls++;
    try {
      // 镜像换线：网络类失败且还有未试过的端点时，切换
      // hg.endpoint.current 后重试同一调用；每个端点最多试一次。
      // 插件内部自己换线的逻辑不受影响（它读到的 current 只是起点）。
      final tried = <int>{_endpointIndex};
      while (true) {
        try {
          return await _callLocked(namespace, method, params, timeout);
        } on PluginCallException catch (e) {
          if (!_isMirrorRetryable(e) || _endpoints.length < 2 || tried.length >= _endpoints.length) rethrow;
          var next = _endpointIndex;
          do {
            next = (next + 1) % _endpoints.length;
          } while (tried.contains(next));
          tried.add(next);
          _setEndpoint(next);
          LogUtil.v('插件[${meta.id}] 请求失败换镜像重试: ${_endpoints[next].label} ${_endpoints[next].url} code=${e.code}');
        }
      }
    } finally {
      _activeCalls--;
      if (_disposePending && _activeCalls == 0) _disposeJs();
    }
  }

  /// 值得换镜像重试的失败：连接/超时/上游 5xx 类。
  /// 参数错误、内容锁定、不支持等换域名也一样，不重试。
  bool _isMirrorRetryable(PluginCallException e) => e.code == 'NETWORK' || e.code == 'TIMEOUT' || e.code == 'UPSTREAM_ERROR';

  String get _endpointStorageKey => 'plugin_endpoint_${meta.id}';

  /// 读取插件声明的镜像端点并注入 hg.endpoint.current：
  /// 优先上次成功换线记住的端点，否则第一个（主站）。
  /// 声明缺失/读取失败不影响插件使用，current 保持 null，
  /// 插件回退自己写死的站点地址。
  Future<void> _loadEndpoints() async {
    if (!hasCapability('endpoints')) return;
    try {
      final value = await _callLocked('endpoints', 'list', {}, meta.readTimeout(const Duration(seconds: 10)));
      if (value is! List) return;
      final list = <({String id, String label, String url})>[];
      for (final raw in value.whereType<Map>()) {
        final map = raw.cast<String, dynamic>();
        final url = map['url']?.toString() ?? '';
        final uri = Uri.tryParse(url);
        if (uri == null || (uri.scheme != 'https' && uri.scheme != 'http') || uri.host.isEmpty) continue;
        list.add((
          id: map['id']?.toString() ?? url,
          label: (map['label'] ?? map['id'] ?? url).toString(),
          url: url.replaceAll(RegExp(r'/+$'), ''),
        ));
      }
      if (list.isEmpty) return;
      _endpoints = list;
      final savedId = SpUtil.getString(_endpointStorageKey);
      final savedIndex = list.indexWhere((e) => e.id == savedId);
      _setEndpoint(savedIndex >= 0 ? savedIndex : 0, persist: false);
    } catch (e) {
      LogUtil.v('插件[${meta.id}] 读取镜像端点失败: $e');
    }
  }

  /// 切换当前端点：改写 JS 侧 __hgEndpointCurrent 并记住选择，
  /// 下次加载直接从可用镜像起步。
  void _setEndpoint(int index, {bool persist = true}) {
    if (index < 0 || index >= _endpoints.length) return;
    _endpointIndex = index;
    final endpoint = _endpoints[index];
    try {
      _js.evaluate('globalThis.__hgEndpointCurrent = ${jsonEncode({'id': endpoint.id, 'label': endpoint.label, 'url': endpoint.url})};');
    } catch (_) {}
    if (persist) unawaited(SpUtil.putString(_endpointStorageKey, endpoint.id));
  }

  Future<dynamic> _callLocked(String namespace, String method, Map<String, dynamic> params, Duration timeout) async {
    final paramsJson = jsonEncode(params);
    final code =
        '''
(async () => {
  const ns = globalThis.__plugin && globalThis.__plugin[${jsonEncode(namespace)}];
  const fn = ns && ns[${jsonEncode(method)}];
  if (typeof fn !== 'function') {
    return JSON.stringify({__error: {code: 'UNSUPPORTED', message: ${jsonEncode(S.current.sourceFeatureUnsupported)}}});
  }
  try {
    const ctx = {requestId: String(Date.now()), deadline: Date.now() + ${timeout.inMilliseconds}, signal: undefined};
    const value = await fn(JSON.parse(${jsonEncode(paramsJson)}), ctx);
    return JSON.stringify({__value: value === undefined ? null : value});
  } catch (e) {
    return JSON.stringify({__error: {
      code: (e && e.code) || 'INTERNAL',
      message: (e && e.message) || String(e),
    }});
  }
})()
''';
    final pending = await _js.evaluateAsync(code);
    _js.executePendingJobs();
    final JsEvalResult done;
    try {
      done = await _js.handlePromise(pending, timeout: timeout);
    } on TimeoutException {
      throw PluginCallException('TIMEOUT', S.current.pluginResponseTimeout);
    }
    if (done.isError) {
      LogUtil.v('插件执行失败详情: ${done.stringResult}');
      throw PluginCallException('INTERNAL', S.current.vodSourceDisconnected);
    }
    final decoded = jsonDecode(done.stringResult);
    if (decoded is Map && decoded['__error'] is Map) {
      final error = (decoded['__error'] as Map).cast<String, dynamic>();
      LogUtil.v('插件抛错详情: code=${error['code']} message=${error['message']}');
      final rawMessage = error['message']?.toString() ?? '';
      // 插件返回循环引用/超深结构时 JSON.stringify 抛 stack overflow /
      // circular，界面只给友好文案，原文留在日志。
      if (rawMessage.contains('stack overflow') || rawMessage.toLowerCase().contains('circular')) {
        throw PluginCallException('UPSTREAM_CHANGED', S.current.vodErrorParseFailed);
      }
      throw PluginCallException(error['code']?.toString() ?? 'INTERNAL', rawMessage.isEmpty ? S.current.pluginCallFailed : rawMessage);
    }
    return decoded is Map ? decoded['__value'] : null;
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    // 还有调用在飞时只标记卸载（新调用会被拒、由会话层重建运行时），
    // JS 本体等在飞调用落定后再销毁，不腰斩 Promise。
    if (_activeCalls > 0) {
      _disposePending = true;
      return;
    }
    _disposeJs();
  }

  void _disposeJs() {
    _disposePending = false;
    try {
      _js.evaluate('try { globalThis.__plugin && globalThis.__plugin.dispose && globalThis.__plugin.dispose(); } catch (_) {}');
    } catch (_) {}
    _js.dispose();
  }

  /// ES 模块转普通脚本：export const meta / export default 工厂。
  static String _transformModule(String source) {
    var code = source;
    code = code.replaceAll(RegExp(r'export\s+const\s+meta\s*='), 'const __meta =');
    code = code.replaceAll(RegExp(r'export\s+let\s+meta\s*='), 'const __meta =');
    code = code.replaceAll(RegExp(r'export\s+var\s+meta\s*='), 'const __meta =');
    code = code.replaceAll(RegExp(r'export\s+default\s+function'), 'const __factory = function');
    code = code.replaceAll(RegExp(r'export\s+default\s+async\s+function'), 'const __factory = async function');
    code = code.replaceAll(RegExp(r'export\s+default\s*'), 'const __factory = ');
    // 其余 export 声明直接去掉 export 关键字
    code = code.replaceAll(RegExp(r'^export\s+', multiLine: true), '');
    return code;
  }

  static String _hostShim(PluginMeta meta, Map<String, dynamic> settings) {
    final env = {
      'protocol': '1.0.0-dev',
      'app': {'name': S.current.appName, 'version': AppVersion.version.isEmpty ? '0.0.0' : AppVersion.version},
      'plugin': {'id': meta.id, 'version': meta.version},
      'platform': Platform.operatingSystem,
      'locale': (Intl.defaultLocale ?? 'zh_CN').replaceAll('_', '-'),
      'features': hgHostFeatures,
      'media': {
        'codecs': ['h264', 'hevc'],
        'formats': ['hls', 'progressive'],
      },
    };
    return '''
(() => {
  const __env = ${jsonEncode(env)};
  const __settings = ${jsonEncode(settings)};
  const __metaSettings = ${jsonEncode(meta.settings)};

  // 插件可能传循环引用/超深结构（如把响应对象原样塞回 fetch 请求）。
  // 编解码用显式栈迭代、不用递归：Windows 的 QuickJS 栈只有
  // 512KiB（见 Dart 侧 _stackSize），递归编解码每层都吃 JS 栈，
  // 同一批源手机能解析、Windows 却 stack overflow。迭代后深度
  // 只受下面上限约束，超限抛友好 PluginError，插件 await 处能
  // catch，界面走解析失败文案。路径集查环，共享引用（DAG）放行。
  const __maxDepth = 256;
  function __tooDeep() {
    return new PluginError('UPSTREAM_CHANGED', ${jsonEncode(S.current.vodErrorParseFailed)});
  }
  function encodeValue(root) {
    const encodeLeaf = v => {
      if (v instanceof Uint8Array) {
        let bin = '';
        for (let i = 0; i < v.length; i++) bin += String.fromCharCode(v[i]);
        return {__bytes: btoa(bin)};
      }
      return v;
    };
    if (!root || typeof root !== 'object' || root instanceof Uint8Array) return encodeLeaf(root);
    const rootOut = Array.isArray(root) ? [] : {};
    const seen = new Set([root]);
    const stack = [{src: root, dst: rootOut, keys: Object.keys(root), index: 0, depth: 0}];
    while (stack.length) {
      const frame = stack[stack.length - 1];
      if (frame.index >= frame.keys.length) {
        seen.delete(frame.src);
        stack.pop();
        continue;
      }
      const key = frame.keys[frame.index++];
      const value = frame.src[key];
      if (!Array.isArray(frame.src) && (value === undefined || typeof value === 'function')) continue;
      if (!value || typeof value !== 'object' || value instanceof Uint8Array) {
        frame.dst[key] = encodeLeaf(value);
        continue;
      }
      if (frame.depth + 1 >= __maxDepth || seen.has(value)) throw __tooDeep();
      const childOut = Array.isArray(value) ? [] : {};
      frame.dst[key] = childOut;
      seen.add(value);
      stack.push({src: value, dst: childOut, keys: Object.keys(value), index: 0, depth: frame.depth + 1});
    }
    return rootOut;
  }
  function decodeValue(root) {
    const decodeLeaf = v => {
      if (v && typeof v === 'object' && !Array.isArray(v)) {
        if (typeof v.__bytes === 'string' && Object.keys(v).length === 1) {
          const bin = atob(v.__bytes);
          const bytes = new Uint8Array(bin.length);
          for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
          return {leaf: true, value: bytes};
        }
        if (typeof v.__node === 'number' && Object.keys(v).length === 1) {
          return {leaf: true, value: wrapNode(v.__node)};
        }
      }
      return {leaf: false, value: v};
    };
    if (!root || typeof root !== 'object') return root;
    const rootLeaf = decodeLeaf(root);
    if (rootLeaf.leaf) return rootLeaf.value;
    const rootOut = Array.isArray(root) ? [] : {};
    const stack = [{src: root, dst: rootOut, keys: Object.keys(root), index: 0, depth: 0}];
    while (stack.length) {
      const frame = stack[stack.length - 1];
      if (frame.index >= frame.keys.length) {
        stack.pop();
        continue;
      }
      const key = frame.keys[frame.index++];
      const value = frame.src[key];
      if (!value || typeof value !== 'object') {
        frame.dst[key] = value;
        continue;
      }
      const leaf = decodeLeaf(value);
      if (leaf.leaf) {
        frame.dst[key] = leaf.value;
        continue;
      }
      if (frame.depth + 1 >= __maxDepth) throw __tooDeep();
      const childOut = Array.isArray(value) ? [] : {};
      frame.dst[key] = childOut;
      stack.push({src: value, dst: childOut, keys: Object.keys(value), index: 0, depth: frame.depth + 1});
    }
    return rootOut;
  }
  function syncCall(method, args) {
    const raw = sendMessage('__host', JSON.stringify({method, args: encodeValue(args || [])}));
    const result = typeof raw === 'string' ? JSON.parse(raw) : raw;
    if (result && result.__hostError) throw new PluginError(result.__hostError.code, result.__hostError.message);
    return decodeValue(result ? result.__value : null);
  }
  function asyncCall(method, args) {
    const promise = (async () => {
      const raw = await sendMessage('__hostAsync', JSON.stringify({method, args: encodeValue(args || [])}));
      const result = typeof raw === 'string' ? JSON.parse(raw) : raw;
      if (result && result.__hostError) throw new PluginError(result.__hostError.code, result.__hostError.message);
      return decodeValue(result ? result.__value : null);
    })();
    // 插件若不 await/catch（fire-and-forget），拒绝会被引擎报
    // Unhandled promise rejection；挂空 catch 标记已处理，
    // 真正 await 的调用方仍能收到同一个拒绝。
    promise.catch(() => {});
    return promise;
  }

  class PluginError extends Error {
    constructor(code, message, options) {
      super(message || code);
      this.name = 'PluginError';
      this.code = code;
      if (options) {
        this.retryable = options.retryable;
        this.retryAfterSec = options.retryAfterSec;
        this.details = options.details;
      }
    }
  }

  function wrapNode(id) {
    return {
      get tag() { return syncCall('html.tag', [id]); },
      select(selector) { return syncCall('html.select', [id, selector]); },
      first(selector) { return syncCall('html.first', [id, selector]); },
      text() { return syncCall('html.text', [id]); },
      ownText() { return syncCall('html.ownText', [id]); },
      attr(name) { return syncCall('html.attr', [id, name]); },
      attrs() { return syncCall('html.attrs', [id]); },
      html() { return syncCall('html.html', [id]); },
      outerHtml() { return syncCall('html.outerHtml', [id]); },
      parent() { return syncCall('html.parent', [id]); },
      children() { return syncCall('html.children', [id]); },
    };
  }

  const hg = {
    env: __env,
    PluginError,
    endpoint: {
      // 当前镜像端点 {id,label,url}，宿主在 endpoints.list() 后注入，
      // 请求失败换镜像时由宿主改写，插件每次请求读 current 取 origin。
      get current() { return globalThis.__hgEndpointCurrent || null; },
      url(path) {
        const cur = globalThis.__hgEndpointCurrent;
        if (!cur || !cur.url) throw new PluginError('UNSUPPORTED', ${jsonEncode(S.current.siteLineNotSet)});
        const base = String(cur.url).replace(/[/]+\$/, '');
        const p = String(path || '');
        return p ? base + (p.startsWith('/') ? p : '/' + p) : base;
      },
    },
    http: {
      fetch(request) { return asyncCall('http.fetch', [request || {}]); },
    },
    webview: {
      // 前台网页视图（登录等）：完成条件命中 resolve {finalUrl}，
      // 用户关闭/超时/平台不支持抛 PluginError（CANCELLED/TIMEOUT/UNSUPPORTED）。
      open(params) { return asyncCall('webview.open', [params || {}]); },
    },
    storage: {
      get(key) { return asyncCall('storage.get', [key]); },
      set(key, value, options) { return asyncCall('storage.set', [key, value, options || null]); },
      delete(key) { return asyncCall('storage.delete', [key]); },
      keys(prefix) { return asyncCall('storage.keys', [prefix || null]); },
      clear() { return asyncCall('storage.clear', []); },
    },
    cookies: {
      get(params) { return asyncCall('cookies.get', [params || {}]); },
      set(params) { return asyncCall('cookies.set', [params || {}]); },
      clear(params) { return asyncCall('cookies.clear', [params || null]); },
    },
    settings: {
      get(key) {
        if (Object.prototype.hasOwnProperty.call(__settings, key)) return __settings[key];
        const def = __metaSettings.find(s => s && s.key === key);
        return def ? def.default : undefined;
      },
      getAll() {
        const out = {};
        for (const s of __metaSettings) if (s && s.key) out[s.key] = hg.settings.get(s.key);
        return Object.assign(out, __settings);
      },
    },
    log: {
      debug(...args) { syncCall('log', ['debug', args.map(String)]); },
      info(...args) { syncCall('log', ['info', args.map(String)]); },
      warn(...args) { syncCall('log', ['warn', args.map(String)]); },
      error(...args) { syncCall('log', ['error', args.map(String)]); },
    },
    codec: {
      base64Encode(data, options) { return syncCall('codec.base64Encode', [data, options || null]); },
      base64Decode(text) { return syncCall('codec.base64Decode', [text]); },
      hexEncode(data) { return syncCall('codec.hexEncode', [data]); },
      hexDecode(text) { return syncCall('codec.hexDecode', [text]); },
      utf8Encode(text) { return syncCall('codec.utf8Encode', [text]); },
      utf8Decode(data) { return syncCall('codec.utf8Decode', [data]); },
      decodeText(data, charset) { return syncCall('codec.decodeText', [data, charset]); },
    },
    crypto: {
      digest(algorithm, data) { return syncCall('crypto.digest', [algorithm, data]); },
      hmac(algorithm, key, data) { return syncCall('crypto.hmac', [algorithm, key, data]); },
      aesEncrypt(params, data) { return syncCall('crypto.aesEncrypt', [params, data]); },
      aesDecrypt(params, data) { return syncCall('crypto.aesDecrypt', [params, data]); },
      rsaEncrypt(params, data) { return syncCall('crypto.rsaEncrypt', [params, data]); },
      randomBytes(length) { return syncCall('crypto.randomBytes', [length]); },
      randomUUID() { return syncCall('crypto.randomUUID', []); },
    },
    html: {
      parse(html) { return syncCall('html.parse', [String(html || '')]); },
    },
  };
  globalThis.__hg = hg;
})();
''';
  }
}

/// Dart 侧宿主实现：桥的同步/异步两条通道。
class _HostBridge {
  final PluginMeta meta;
  final Map<String, dynamic> settings;
  Set<String> capabilities = {};
  final Map<int, html_dom.Element> _nodes = {};
  int _nextNodeId = 1;
  final Dio _dio = Dio();

  _HostBridge({required this.meta, required this.settings});

  void attach(JavascriptRuntime js) {
    js.onMessage('__host', (args) {
      try {
        final request = _decodeRequest(args);
        final value = _handleSync(request.method, request.args);
        return jsonEncode({'__value': _encodeValue(value)});
      } on PluginCallException catch (e) {
        return jsonEncode({
          '__hostError': {'code': e.code, 'message': e.message},
        });
      } catch (e) {
        LogUtil.v('插件宿主调用失败详情: $e');
        return jsonEncode({
          '__hostError': {'code': 'INTERNAL', 'message': S.current.vodSourceDisconnected},
        });
      }
    });
    js.onMessage('__hostAsync', (args) async {
      try {
        final request = _decodeRequest(args);
        final value = await _handleAsync(request.method, request.args);
        return jsonEncode({'__value': _encodeValue(value)});
      } on PluginCallException catch (e) {
        return jsonEncode({
          '__hostError': {'code': e.code, 'message': e.message},
        });
      } catch (e) {
        LogUtil.v('插件宿主调用失败详情: $e');
        return jsonEncode({
          '__hostError': {'code': 'INTERNAL', 'message': S.current.vodSourceDisconnected},
        });
      }
    });
  }

  ({String method, List<dynamic> args}) _decodeRequest(dynamic args) {
    final map = (args as Map).cast<String, dynamic>();
    return (method: map['method']?.toString() ?? '', args: ((map['args'] as List?) ?? const []).map(_decodeValue).toList());
  }

  // 与 JS 垫片同限深：超深结构抛友好错误，不让 Dart 递归栈溢出。
  static const _maxDepth = 256;

  dynamic _decodeValue(dynamic value, [int depth = 0]) {
    if (value is List || value is Map) {
      if (depth >= _maxDepth) throw PluginCallException('UPSTREAM_CHANGED', S.current.vodErrorParseFailed);
    }
    if (value is List) return value.map((e) => _decodeValue(e, depth + 1)).toList();
    if (value is Map) {
      if (value.length == 1 && value['__bytes'] is String) {
        return base64Decode(value['__bytes'] as String);
      }
      return value.map((k, v) => MapEntry(k.toString(), _decodeValue(v, depth + 1)));
    }
    return value;
  }

  dynamic _encodeValue(dynamic value, [int depth = 0]) {
    if (value is List || value is Map) {
      if (depth >= _maxDepth) throw PluginCallException('UPSTREAM_CHANGED', S.current.vodErrorParseFailed);
    }
    if (value is Uint8List) return {'__bytes': base64Encode(value)};
    if (value is List) return value.map((e) => _encodeValue(e, depth + 1)).toList();
    if (value is Map) return value.map((k, v) => MapEntry(k.toString(), _encodeValue(v, depth + 1)));
    return value;
  }

  int _registerNode(html_dom.Element element) {
    final id = _nextNodeId++;
    _nodes[id] = element;
    if (_nodes.length > 20000) {
      // 防节点句柄无限增长：粗暴清空旧的（单次调用内通常用不完）
      final keys = _nodes.keys.take(10000).toList();
      for (final key in keys) {
        _nodes.remove(key);
      }
    }
    return id;
  }

  Map<String, int> _nodeRef(html_dom.Element element) => {'__node': _registerNode(element)};

  dynamic _handleSync(String method, List<dynamic> args) {
    switch (method) {
      case 'log':
        LogUtil.v('插件[${meta.id}] ${args.isNotEmpty ? args[0] : ''}: ${args.length > 1 ? args[1] : ''}');
        return null;
      case 'codec.base64Encode':
        final options = args.length > 1 && args[1] is Map ? (args[1] as Map) : const {};
        var encoded = base64Encode(_bytesOf(args[0]));
        if (options['urlSafe'] == true) encoded = encoded.replaceAll('+', '-').replaceAll('/', '_');
        if (options['pad'] == false) encoded = encoded.replaceAll('=', '');
        return encoded;
      case 'codec.base64Decode':
        return base64Decode(_padBase64(args[0].toString().replaceAll('-', '+').replaceAll('_', '/')));
      case 'codec.hexEncode':
        return _bytesOf(args[0]).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
      case 'codec.hexDecode':
        final hex = args[0].toString().replaceAll(RegExp(r'\s'), '');
        // 严格校验：奇数长度、带 +/- 号或非 hex 字符一律拒绝，
        // 不让 int.parse 把 '+f' 之类悄悄吃掉。
        if (hex.length.isOdd || !RegExp(r'^[0-9a-fA-F]*$').hasMatch(hex)) {
          throw PluginCallException('INVALID_ARGUMENT', 'hexDecode 参数不是合法的十六进制字符串');
        }
        return Uint8List.fromList([for (var i = 0; i + 1 < hex.length; i += 2) int.parse(hex.substring(i, i + 2), radix: 16)]);
      case 'codec.utf8Encode':
        return Uint8List.fromList(utf8.encode(args[0].toString()));
      case 'codec.utf8Decode':
        return utf8.decode(_bytesOf(args[0]), allowMalformed: true);
      case 'codec.decodeText':
        return decodePluginText(_bytesOf(args[0]), args.length > 1 ? args[1]?.toString() : null);
      case 'crypto.digest':
        return Uint8List.fromList(_hash(args[0].toString()).convert(_bytesOf(args[1])).bytes);
      case 'crypto.hmac':
        final hmac = crypto_pkg.Hmac(_hash(args[0].toString()), _bytesOf(args[1]));
        return Uint8List.fromList(hmac.convert(_bytesOf(args[2])).bytes);
      case 'crypto.aesEncrypt':
        return _aes(args[0], _bytesOf(args[1]), encrypt: true);
      case 'crypto.aesDecrypt':
        return _aes(args[0], _bytesOf(args[1]), encrypt: false);
      case 'crypto.rsaEncrypt':
        return _rsaEncrypt(args.isNotEmpty ? args[0] : null, args.length > 1 ? args[1] : null);
      case 'crypto.randomBytes':
        final length = (args[0] as num).toInt().clamp(0, 65536);
        final random = Random.secure();
        return Uint8List.fromList(List.generate(length, (_) => random.nextInt(256)));
      case 'crypto.randomUUID':
        final random = Random.secure();
        final bytes = List.generate(16, (_) => random.nextInt(256));
        bytes[6] = (bytes[6] & 0x0f) | 0x40;
        bytes[8] = (bytes[8] & 0x3f) | 0x80;
        final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
        return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
      case 'html.parse':
        final document = html_parser.parse(args[0].toString());
        return _nodeRef(document.documentElement ?? document.body ?? document.head!);
      case 'html.tag':
        return _nodes[args[0]]?.localName ?? '';
      case 'html.select':
        final root = _nodes[args[0]];
        if (root == null) return const [];
        return root.querySelectorAll(args[1].toString()).map(_nodeRef).toList();
      case 'html.first':
        final root = _nodes[args[0]];
        final found = root?.querySelector(args[1].toString());
        return found == null ? null : _nodeRef(found);
      case 'html.text':
        return _nodes[args[0]]?.text.replaceAll(RegExp(r'\s+'), ' ').trim() ?? '';
      case 'html.ownText':
        final node = _nodes[args[0]];
        if (node == null) return '';
        return node.nodes.whereType<html_dom.Text>().map((e) => e.text).join().trim();
      case 'html.attr':
        return _nodes[args[0]]?.attributes[args[1].toString()];
      case 'html.attrs':
        return _nodes[args[0]]?.attributes.map((k, v) => MapEntry(k.toString(), v)) ?? const {};
      case 'html.html':
        return _nodes[args[0]]?.innerHtml ?? '';
      case 'html.outerHtml':
        return _nodes[args[0]]?.outerHtml ?? '';
      case 'html.parent':
        final parent = _nodes[args[0]]?.parent;
        return parent == null ? null : _nodeRef(parent);
      case 'html.children':
        return _nodes[args[0]]?.children.map(_nodeRef).toList() ?? const [];
      default:
        throw PluginCallException('UNSUPPORTED', S.current.hostMethodUnsupported(method));
    }
  }

  Future<dynamic> _handleAsync(String method, List<dynamic> args) async {
    switch (method) {
      case 'http.fetch':
        return _httpFetch((args[0] as Map).cast<String, dynamic>());
      case 'webview.open':
        return _webviewOpen((args[0] as Map).cast<String, dynamic>());
      case 'storage.get':
        return _storageGet(args[0].toString());
      case 'storage.set':
        await _storageSet(args[0].toString(), args.length > 1 ? args[1] : null);
        return null;
      case 'storage.delete':
        await _storageDelete(args[0].toString());
        return null;
      case 'storage.keys':
        return _storageKeys(args.isNotEmpty ? args[0]?.toString() : null);
      case 'storage.clear':
        await _storageClear();
        return null;
      case 'cookies.get':
        return _cookiesGet(((args[0] as Map)['url'] ?? '').toString());
      case 'cookies.set':
        await _cookiesSet((args[0] as Map).cast<String, dynamic>());
        return null;
      case 'cookies.clear':
        await _cookiesClear(args.isNotEmpty && args[0] is Map ? (args[0] as Map)['url']?.toString() : null);
        return null;
      default:
        throw PluginCallException('UNSUPPORTED', S.current.hostMethodUnsupported(method));
    }
  }

  // ---- http ----

  Future<Map<String, dynamic>> _httpFetch(Map<String, dynamic> request) async {
    final rawUrl = request['url']?.toString() ?? '';
    var uri = Uri.tryParse(rawUrl);
    if (uri == null || !uri.hasScheme) {
      throw PluginCallException('INVALID_ARGUMENT', S.current.invalidRequestUrl);
    }
    if (uri.scheme != 'https' && !(uri.scheme == 'http' && meta.allowInsecureHttp)) {
      // 多数影视源上游是 http，放宽为允许 http，避免源全灭
      if (uri.scheme != 'http') {
        throw PluginCallException('NETWORK', S.current.onlyHttpRequestsAllowed);
      }
    }
    final query = request['query'];
    if (query is Map && query.isNotEmpty) {
      final merged = Map<String, String>.from(uri.queryParameters);
      query.forEach((k, v) {
        if (v != null) merged[k.toString()] = v.toString();
      });
      uri = uri.replace(queryParameters: merged);
    }
    final method = (request['method']?.toString() ?? 'GET').toUpperCase();
    final headers = <String, String>{};
    if (request['headers'] is Map) {
      (request['headers'] as Map).forEach((k, v) => headers[k.toString()] = v.toString());
    }
    headers.putIfAbsent('User-Agent', () => 'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 Chrome/124.0 Safari/537.36');
    if (request['credentials'] != 'omit') {
      final cookieHeader = _cookieHeaderFor(uri);
      if (cookieHeader.isNotEmpty) headers.putIfAbsent('Cookie', () => cookieHeader);
    }
    dynamic body;
    final rawBody = request['body'];
    if (rawBody is Map && rawBody.containsKey('json')) {
      body = jsonEncode(rawBody['json']);
      headers.putIfAbsent('Content-Type', () => 'application/json');
    } else if (rawBody is Map && rawBody.containsKey('form')) {
      body = (rawBody['form'] as Map).entries
          .map((e) => '${Uri.encodeQueryComponent(e.key.toString())}=${Uri.encodeQueryComponent(e.value.toString())}')
          .join('&');
      headers.putIfAbsent('Content-Type', () => 'application/x-www-form-urlencoded');
    } else if (rawBody is Uint8List) {
      body = rawBody;
    } else if (rawBody != null) {
      body = rawBody.toString();
    }
    final timeoutMs = ((request['timeoutMs'] as num?)?.toInt() ?? 15000).clamp(1000, 30000);
    final maxBytes = ((request['maxBytes'] as num?)?.toInt() ?? 2 * 1024 * 1024).clamp(1024, 8 * 1024 * 1024);
    final retry = ((request['retry'] as num?)?.toInt() ?? 0).clamp(0, 2);
    final responseType = request['responseType']?.toString() ?? 'text';

    DioException? lastError;
    for (var attempt = 0; attempt <= retry; attempt++) {
      try {
        final response = await _dio.request<List<int>>(
          uri.toString(),
          data: (method == 'GET' || method == 'HEAD') ? null : body,
          options: Options(
            method: method,
            headers: headers,
            responseType: ResponseType.bytes,
            sendTimeout: Duration(milliseconds: timeoutMs),
            receiveTimeout: Duration(milliseconds: timeoutMs),
            followRedirects: request['redirect'] != 'manual' && body == null,
            maxRedirects: 5,
            validateStatus: (_) => true,
          ),
        );
        final bytes = Uint8List.fromList(response.data ?? const []);
        if (bytes.length > maxBytes) {
          throw PluginCallException('UPSTREAM_ERROR', S.current.responseTooLarge);
        }
        final responseHeaders = <String, String>{};
        response.headers.forEach((name, values) {
          responseHeaders[name.toLowerCase()] = values.join(', ');
        });
        final setCookies = response.headers['set-cookie'] ?? const <String>[];
        if (request['credentials'] != 'omit') {
          await _saveSetCookies(uri, setCookies);
        }
        // charset：请求显式指定优先，省略取响应头 content-type 的
        // charset，再回退 UTF-8（HPP http.fetch 规范）。
        final charset = _requestCharset(request, responseHeaders);
        dynamic data;
        if (responseType == 'bytes') {
          data = bytes;
        } else if (responseType == 'json') {
          final text = decodePluginText(bytes, charset);
          try {
            data = jsonDecode(text);
          } catch (_) {
            // 非 2xx（如 404 的 HTML 页）不是解析问题：把原文和状态码
            // 交回插件判断，不冒充 UPSTREAM_CHANGED 更不冒充网络错误。
            final status = response.statusCode ?? 0;
            if (status >= 200 && status < 300) {
              throw PluginCallException('UPSTREAM_CHANGED', S.current.responseNotValidJson);
            }
            data = text;
          }
        } else {
          data = decodePluginText(bytes, charset);
        }
        return {
          'status': response.statusCode ?? 0,
          'ok': (response.statusCode ?? 0) >= 200 && (response.statusCode ?? 0) < 300,
          'url': response.realUri.toString(),
          'headers': responseHeaders,
          'setCookies': setCookies,
          'data': data,
          'fromCache': false,
        };
      } on PluginCallException {
        rethrow;
      } on DioException catch (e) {
        lastError = e;
        if (attempt < retry) {
          await Future<void>.delayed(Duration(milliseconds: attempt == 0 ? 400 : 1200));
          continue;
        }
      }
    }
    LogUtil.v('插件网络请求失败详情: ${lastError?.message}');
    if (lastError == null) {
      throw PluginCallException('NETWORK', S.current.vodNetworkError);
    }
    // 按状态码/类型定性：404 资源不存在、403 无权限、5xx 服务异常、
    // 超时单独一类，只有连接失败才是网络错误。
    final classified = dioErrorClassification(lastError);
    throw PluginCallException(classified.code, classified.message);
  }

  /// http.fetch 的解码字符集：request.charset 优先，其次响应头
  /// content-type 的 charset 参数，都没有返回 null（回退 UTF-8）。
  String? _requestCharset(Map<String, dynamic> request, Map<String, String> responseHeaders) {
    final declared = request['charset']?.toString().trim() ?? '';
    if (declared.isNotEmpty) return declared;
    final contentType = responseHeaders['content-type'] ?? '';
    final match = RegExp(r'charset\s*=\s*"?([^";\s]+)', caseSensitive: false).firstMatch(contentType);
    return match?.group(1);
  }

  // ---- webview（前台网页视图，登录等） ----

  /// hg.webview.open({url, title?, doneWhen:{urlPrefix?, cookieNames?},
  /// timeoutSec?})：完成时把页面 document.cookie 存入本插件普通
  /// cookie 罐（domain=finalUrl host），返回 {finalUrl}。
  Future<Map<String, dynamic>> _webviewOpen(Map<String, dynamic> params) async {
    final url = params['url']?.toString() ?? '';
    final uri = Uri.tryParse(url);
    if (uri == null || (uri.scheme != 'https' && uri.scheme != 'http') || uri.host.isEmpty) {
      throw PluginCallException('INVALID_ARGUMENT', S.current.invalidRequestUrl);
    }
    final doneWhen = params['doneWhen'] is Map ? (params['doneWhen'] as Map).cast<String, dynamic>() : const <String, dynamic>{};
    final cookieNames = ((doneWhen['cookieNames'] as List?) ?? const [])
        .map((e) => e.toString().trim())
        .where((e) => e.isNotEmpty)
        .toList();
    // timeoutSec 默认 300、上限 600（HPP 规范），下限防误传 0 立即超时。
    final timeoutSec = ((params['timeoutSec'] as num?)?.toInt() ?? 300).clamp(10, 600);
    final PluginWebViewResult result;
    try {
      result = await openPluginWebView(
        url: url,
        title: params['title']?.toString(),
        urlPrefix: doneWhen['urlPrefix']?.toString(),
        cookieNames: cookieNames,
        timeoutSec: timeoutSec,
      );
    } on PluginWebViewException catch (e) {
      throw PluginCallException(e.code, e.message);
    }
    final finalUri = Uri.tryParse(result.finalUrl);
    if (finalUri != null && finalUri.host.isNotEmpty && result.cookieHeader.isNotEmpty) {
      for (final part in result.cookieHeader.split(';')) {
        final eq = part.indexOf('=');
        if (eq <= 0) continue;
        await _cookiesSet({
          'url': result.finalUrl,
          'cookie': {'name': part.substring(0, eq).trim(), 'value': part.substring(eq + 1).trim(), 'domain': finalUri.host, 'path': '/'},
        });
      }
    }
    LogUtil.v('插件[${meta.id}] webview 完成: host=${finalUri?.host}');
    return {'finalUrl': result.finalUrl};
  }

  // ---- storage（按插件 id 隔离，sp_util 持久化） ----

  String get _storagePrefix => 'plugin_storage_${meta.id}_';

  dynamic _storageGet(String key) {
    final raw = SpUtil.getString('$_storagePrefix$key');
    if (raw == null || raw.isEmpty) return null;
    try {
      return jsonDecode(raw);
    } catch (_) {
      return raw;
    }
  }

  Future<void> _storageSet(String key, dynamic value) async {
    await SpUtil.putString('$_storagePrefix$key', jsonEncode(value));
  }

  Future<void> _storageDelete(String key) async {
    await SpUtil.remove('$_storagePrefix$key');
  }

  List<String> _storageKeys(String? prefix) {
    final keys = SpUtil.getKeys() ?? const <String>{};
    return keys
        .where((k) => k.startsWith(_storagePrefix))
        .map((k) => k.substring(_storagePrefix.length))
        .where((k) => prefix == null || k.startsWith(prefix))
        .toList();
  }

  Future<void> _storageClear() async {
    for (final key in _storageKeys(null)) {
      await _storageDelete(key);
    }
  }

  // ---- cookies（基础版：按插件隔离的简单罐） ----

  String get _cookieKey => 'plugin_cookies_${meta.id}';

  List<Map<String, dynamic>> _loadCookies() {
    final raw = SpUtil.getString(_cookieKey);
    if (raw == null || raw.isEmpty) return [];
    try {
      return (jsonDecode(raw) as List).whereType<Map>().map((e) => e.cast<String, dynamic>()).toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> _saveCookies(List<Map<String, dynamic>> cookies) async {
    await SpUtil.putString(_cookieKey, jsonEncode(cookies));
  }

  bool _cookieMatches(Map<String, dynamic> cookie, Uri uri) {
    final domain = (cookie['domain'] ?? '').toString();
    if (domain.isNotEmpty && uri.host != domain && !uri.host.endsWith('.$domain')) return false;
    final path = (cookie['path'] ?? '/').toString();
    if (!uri.path.startsWith(path)) return false;
    final expiresAt = (cookie['expiresAt'] as num?)?.toInt();
    if (expiresAt != null && expiresAt < DateTime.now().millisecondsSinceEpoch) return false;
    return true;
  }

  String _cookieHeaderFor(Uri uri) {
    return _loadCookies().where((c) => _cookieMatches(c, uri)).map((c) => '${c['name']}=${c['value']}').join('; ');
  }

  List<Map<String, dynamic>> _cookiesGet(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null) return const [];
    return _loadCookies().where((c) => _cookieMatches(c, uri)).toList();
  }

  Future<void> _cookiesSet(Map<String, dynamic> params) async {
    final uri = Uri.tryParse(params['url']?.toString() ?? '');
    final cookie = (params['cookie'] as Map?)?.cast<String, dynamic>() ?? const {};
    if (uri == null || cookie['name'] == null) return;
    final cookies = _loadCookies()
      ..removeWhere((c) => c['name'] == cookie['name'] && (c['domain'] ?? uri.host) == (cookie['domain'] ?? uri.host));
    cookies.add({
      'name': cookie['name'].toString(),
      'value': cookie['value']?.toString() ?? '',
      'domain': (cookie['domain'] ?? uri.host).toString(),
      'path': (cookie['path'] ?? '/').toString(),
      if (cookie['expiresAt'] != null) 'expiresAt': cookie['expiresAt'],
    });
    await _saveCookies(cookies);
  }

  Future<void> _cookiesClear(String? url) async {
    if (url == null || url.isEmpty) {
      await SpUtil.remove(_cookieKey);
      return;
    }
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    await _saveCookies(_loadCookies().where((c) => !_cookieMatches(c, uri)).toList());
  }

  Future<void> _saveSetCookies(Uri uri, List<String> setCookies) async {
    if (setCookies.isEmpty) return;
    for (final raw in setCookies) {
      final parts = raw.split(';');
      final first = parts.first.trim();
      final eq = first.indexOf('=');
      if (eq <= 0) continue;
      var domain = uri.host;
      var path = '/';
      for (final part in parts.skip(1)) {
        final kv = part.trim().split('=');
        if (kv.length != 2) continue;
        if (kv[0].toLowerCase() == 'domain') domain = kv[1].trim().replaceFirst(RegExp(r'^\.'), '');
        if (kv[0].toLowerCase() == 'path') path = kv[1].trim();
      }
      await _cookiesSet({
        'url': uri.toString(),
        'cookie': {'name': first.substring(0, eq), 'value': first.substring(eq + 1), 'domain': domain, 'path': path},
      });
    }
  }

  // ---- crypto helpers ----

  crypto_pkg.Hash _hash(String algorithm) {
    switch (algorithm.toLowerCase()) {
      case 'md5':
        return crypto_pkg.md5;
      case 'sha1':
        return crypto_pkg.sha1;
      case 'sha256':
        return crypto_pkg.sha256;
      case 'sha512':
        return crypto_pkg.sha512;
      default:
        throw PluginCallException('INVALID_ARGUMENT', S.current.unsupportedDigestAlgorithm(algorithm));
    }
  }

  Uint8List _aes(dynamic params, Uint8List data, {required bool encrypt}) {
    final map = (params as Map).cast<String, dynamic>();
    final modeName = (map['mode'] ?? 'cbc').toString().toLowerCase();
    final key = encrypt_pkg.Key(_bytesOf(map['key']));
    final ivBytes = map['iv'] == null ? null : _bytesOf(map['iv']);
    final mode = switch (modeName) {
      'ecb' => encrypt_pkg.AESMode.ecb,
      'ctr' => encrypt_pkg.AESMode.ctr,
      'gcm' => encrypt_pkg.AESMode.gcm,
      _ => encrypt_pkg.AESMode.cbc,
    };
    final padding = map['padding']?.toString() == 'none' ? null : 'PKCS7';
    final encrypter = encrypt_pkg.Encrypter(encrypt_pkg.AES(key, mode: mode, padding: padding));
    final iv = ivBytes == null ? encrypt_pkg.IV(Uint8List(16)) : encrypt_pkg.IV(ivBytes);
    try {
      if (encrypt) {
        return encrypter.encryptBytes(data, iv: iv).bytes;
      }
      return Uint8List.fromList(encrypter.decryptBytes(encrypt_pkg.Encrypted(data), iv: iv));
    } catch (e) {
      LogUtil.v('插件 AES ${encrypt ? '加密' : '解密'}失败详情: $e');
      throw PluginCallException('INVALID_ARGUMENT', S.current.vodErrorParseFailed);
    }
  }

  /// hg.crypto.rsaEncrypt(params, data)：同步 RSA 公钥加密，返回密文字节。
  /// params 兼容 {publicKey, padding} 对象与直接传公钥字符串/字节两种形态，
  /// data 兼容 Uint8Array 与字符串（按 UTF-8）。padding 支持 pkcs1（默认）、
  /// oaep-sha1、oaep-sha256（oaep 可另带 hash 字段指定）。
  Uint8List _rsaEncrypt(dynamic params, dynamic data) {
    var rawParams = params;
    var rawData = data;
    // 参数顺序写反的兼容：首参是字节、次参是参数对象时交换。
    if ((rawParams is Uint8List || rawParams is List) && rawData is Map) {
      final swap = rawParams;
      rawParams = rawData;
      rawData = swap;
    }
    dynamic publicKeyValue;
    var padding = 'pkcs1';
    String? hashName;
    if (rawParams is Map) {
      final map = rawParams.cast<String, dynamic>();
      publicKeyValue = map['publicKey'] ?? map['public_key'] ?? map['key'] ?? map['pem'];
      padding = (map['padding'] ?? map['pad'] ?? map['scheme'] ?? 'pkcs1').toString();
      hashName = (map['hash'] ?? map['oaepHash'])?.toString();
      rawData ??= map['data'];
    } else {
      publicKeyValue = rawParams;
    }
    if (publicKeyValue == null) {
      throw PluginCallException('INVALID_ARGUMENT', 'rsaEncrypt 缺少 publicKey 参数');
    }
    final key = _parseRsaPublicKey(publicKeyValue);
    final plain = _bytesOf(rawData);
    final normalized = padding.toLowerCase().replaceAll(RegExp(r'[\s_]'), '-');
    try {
      if (normalized == 'pkcs1' || normalized == 'pkcs1-v1.5' || normalized == 'pkcs1v15' || normalized == 'rsaes-pkcs1-v1-5') {
        final cipher = PKCS1Encoding(RSAEngine())..init(true, PublicKeyParameter<RSAPublicKey>(key));
        if (plain.length > cipher.inputBlockSize) {
          throw PluginCallException('INVALID_ARGUMENT', 'rsaEncrypt 待加密数据过长（上限 ${cipher.inputBlockSize} 字节）');
        }
        return cipher.process(plain);
      }
      if (normalized == 'oaep' || normalized == 'oaep-sha1' || normalized == 'oaep-sha256' || normalized == 'rsa-oaep') {
        final useSha256 = normalized.endsWith('sha256') || (hashName?.toLowerCase().replaceAll('-', '') == 'sha256');
        return _rsaOaepEncrypt(key, plain, useSha256 ? SHA256Digest() : SHA1Digest());
      }
    } on PluginCallException {
      rethrow;
    } catch (e) {
      LogUtil.v('插件 RSA 加密失败详情: $e');
      throw PluginCallException('INVALID_ARGUMENT', 'rsaEncrypt 加密失败，请检查公钥与数据长度');
    }
    throw PluginCallException('INVALID_ARGUMENT', 'rsaEncrypt 不支持的 padding：$padding');
  }

  /// 标准 RSAES-OAEP（RFC 8017）加密。
  /// 不直接用 pointycastle 的 OAEPEncoding：它是旧版 RFC 2437 v2.0 格式
  /// （EM 无前导 0x00、DB 长一字节），与 openssl/服务端标准 OAEP 不互通。
  /// 这里用 pointycastle 的 RSAEngine + SHA 摘要按现行标准拼 EM。
  Uint8List _rsaOaepEncrypt(RSAPublicKey key, Uint8List plain, Digest digest) {
    final modulus = key.modulus!;
    final k = (modulus.bitLength + 7) ~/ 8;
    final hLen = digest.digestSize;
    if (plain.length > k - 2 * hLen - 2) {
      throw PluginCallException('INVALID_ARGUMENT', 'rsaEncrypt 待加密数据过长（上限 ${k - 2 * hLen - 2} 字节）');
    }
    final lHash = digest.process(Uint8List(0));
    final db = Uint8List(k - hLen - 1);
    db.setRange(0, hLen, lHash);
    db[db.length - plain.length - 1] = 0x01;
    db.setRange(db.length - plain.length, db.length, plain);
    final random = Random.secure();
    final seed = Uint8List.fromList(List.generate(hLen, (_) => random.nextInt(256)));
    final dbMask = _mgf1(seed, db.length, digest);
    final maskedDb = Uint8List.fromList([for (var i = 0; i < db.length; i++) db[i] ^ dbMask[i]]);
    final seedMask = _mgf1(maskedDb, hLen, digest);
    final maskedSeed = Uint8List.fromList([for (var i = 0; i < hLen; i++) seed[i] ^ seedMask[i]]);
    // EM = 0x00 || maskedSeed || maskedDB；前导 0 不改变整数值，
    // 喂给 RSAEngine 时从 offset 1 起送 k-1 字节。
    final em = Uint8List(k)
      ..setRange(1, 1 + hLen, maskedSeed)
      ..setRange(1 + hLen, k, maskedDb);
    final engine = RSAEngine()..init(true, PublicKeyParameter<RSAPublicKey>(key));
    final out = Uint8List(engine.outputBlockSize);
    final length = engine.processBlock(em, 1, k - 1, out, 0);
    return out.sublist(0, length);
  }

  /// MGF1 掩码生成（计数器 4 字节大端，与 OAEP 的 hash 相同）。
  Uint8List _mgf1(Uint8List seed, int length, Digest digest) {
    final out = Uint8List(length);
    final counter = Uint8List(4);
    var offset = 0;
    for (var i = 0; offset < length; i++) {
      counter[0] = (i >> 24) & 0xff;
      counter[1] = (i >> 16) & 0xff;
      counter[2] = (i >> 8) & 0xff;
      counter[3] = i & 0xff;
      digest.reset();
      digest.update(seed, 0, seed.length);
      digest.update(counter, 0, counter.length);
      final block = Uint8List(digest.digestSize);
      digest.doFinal(block, 0);
      final take = min(block.length, length - offset);
      out.setRange(offset, offset + take, block);
      offset += take;
    }
    return out;
  }

  /// 解析 RSA 公钥：PEM / base64 DER / 原始 DER 字节，
  /// 结构兼容 SubjectPublicKeyInfo 与 PKCS#1 RSAPublicKey 裸格式。
  RSAPublicKey _parseRsaPublicKey(dynamic value) {
    final Uint8List der;
    if (value is Uint8List) {
      der = value;
    } else if (value is List) {
      der = _bytesOf(value);
    } else {
      var text = value.toString().trim();
      // PEM：去掉头尾行后剩下的就是 base64 DER。
      text = text.replaceAll(RegExp(r'-----BEGIN [^-]+-----'), '').replaceAll(RegExp(r'-----END [^-]+-----'), '');
      text = text.replaceAll(RegExp(r'\s'), '').replaceAll('-', '+').replaceAll('_', '/');
      if (text.isEmpty) {
        throw PluginCallException('INVALID_ARGUMENT', 'rsaEncrypt 公钥为空');
      }
      try {
        der = base64Decode(_padBase64(text));
      } catch (_) {
        throw PluginCallException('INVALID_ARGUMENT', 'rsaEncrypt 公钥不是合法的 PEM/base64');
      }
    }
    try {
      final outer = _readDer(der, 0);
      if (outer.tag != 0x30) throw const FormatException('not a sequence');
      final children = _derChildren(outer.content);
      if (children.isEmpty) throw const FormatException('empty sequence');
      final List<_DerNode> keyParts;
      if (children.first.tag == 0x30) {
        // SubjectPublicKeyInfo: SEQUENCE { SEQUENCE { OID, NULL? }, BIT STRING }
        final algorithm = _derChildren(children.first.content);
        if (algorithm.isEmpty || algorithm.first.tag != 0x06 || !_isRsaEncryptionOid(algorithm.first.content)) {
          throw PluginCallException('INVALID_ARGUMENT', 'rsaEncrypt 仅支持 RSA 公钥');
        }
        if (children.length < 2 || children[1].tag != 0x03 || children[1].content.isEmpty || children[1].content.first != 0) {
          throw const FormatException('bad bit string');
        }
        final inner = _readDer(children[1].content, 1);
        if (inner.tag != 0x30) throw const FormatException('bad inner sequence');
        keyParts = _derChildren(inner.content);
      } else {
        // PKCS#1 RSAPublicKey: SEQUENCE { INTEGER n, INTEGER e }
        keyParts = children;
      }
      if (keyParts.length < 2 || keyParts[0].tag != 0x02 || keyParts[1].tag != 0x02) {
        throw const FormatException('bad key integers');
      }
      final modulus = _derInteger(keyParts[0].content);
      final exponent = _derInteger(keyParts[1].content);
      if (modulus.bitLength < 512 || exponent < BigInt.from(3) || exponent.isEven) {
        throw PluginCallException('INVALID_ARGUMENT', 'rsaEncrypt 公钥参数不合法');
      }
      return RSAPublicKey(modulus, exponent);
    } on PluginCallException {
      rethrow;
    } catch (e) {
      LogUtil.v('插件 RSA 公钥解析失败详情: $e');
      throw PluginCallException('INVALID_ARGUMENT', 'rsaEncrypt 公钥解析失败');
    }
  }

  /// rsaEncryption OID 1.2.840.113549.1.1.1 的 DER 内容字节。
  bool _isRsaEncryptionOid(Uint8List content) {
    const oid = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01];
    if (content.length != oid.length) return false;
    for (var i = 0; i < oid.length; i++) {
      if (content[i] != oid[i]) return false;
    }
    return true;
  }

  BigInt _derInteger(Uint8List content) {
    var value = BigInt.zero;
    for (final byte in content) {
      value = (value << 8) | BigInt.from(byte);
    }
    return value;
  }

  Uint8List _bytesOf(dynamic value) {
    if (value is Uint8List) return value;
    if (value is List) return Uint8List.fromList(value.map((e) => (e as num).toInt() & 0xff).toList());
    return Uint8List.fromList(utf8.encode(value?.toString() ?? ''));
  }

  String _padBase64(String text) {
    final remainder = text.length % 4;
    if (remainder == 0) return text;
    return text + '=' * (4 - remainder);
  }
}

/// 一个 DER 节点：tag + 内容字节（不含 tag/长度头）。
class _DerNode {
  final int tag;
  final Uint8List content;
  final int totalLength;
  const _DerNode(this.tag, this.content, this.totalLength);
}

/// 从 [offset] 读一个 DER TLV（只支持单字节 tag 与短/长长度形式，
/// 公钥结构用不到更多）。格式不对抛 [FormatException]。
_DerNode _readDer(Uint8List bytes, int offset) {
  if (offset + 2 > bytes.length) throw const FormatException('truncated der');
  final tag = bytes[offset];
  if ((tag & 0x1F) == 0x1F) throw const FormatException('multi-byte tag');
  var cursor = offset + 1;
  final firstLength = bytes[cursor++];
  final int length;
  if (firstLength < 0x80) {
    length = firstLength;
  } else {
    final lengthBytes = firstLength & 0x7F;
    if (lengthBytes == 0 || lengthBytes > 4 || cursor + lengthBytes > bytes.length) {
      throw const FormatException('bad der length');
    }
    var value = 0;
    for (var i = 0; i < lengthBytes; i++) {
      value = (value << 8) | bytes[cursor++];
    }
    length = value;
  }
  if (cursor + length > bytes.length) throw const FormatException('truncated der content');
  return _DerNode(tag, Uint8List.sublistView(bytes, cursor, cursor + length), cursor + length - offset);
}

/// 把 SEQUENCE 内容拆成子节点列表。
List<_DerNode> _derChildren(Uint8List content) {
  final children = <_DerNode>[];
  var offset = 0;
  while (offset < content.length) {
    final node = _readDer(content, offset);
    children.add(node);
    offset += node.totalLength;
  }
  return children;
}
