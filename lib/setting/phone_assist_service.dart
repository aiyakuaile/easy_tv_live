import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart' show rootBundle;
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../generated/l10n.dart';
import '../plugin/plugin_host.dart';
import '../plugin/plugin_store.dart';
import '../provider/theme_provider.dart';
import '../util/device_sync_util.dart';
import '../util/log_util.dart';
import '../util/m3u_util.dart';
import '../util/remote_util.dart';
import '../util/subscription_add_util.dart';
import '../widget/app_loading.dart';
import '../widget/app_toast.dart';

/// 手机协助服务单例：全应用只开一个端口（18828）、一个 HttpServer。
///
/// TV 应用启动即常驻开启，应用退出随进程关闭；页面只展示二维码/状态。
///
/// 接口：
/// - GET / 统一网页：Tabs 推送订阅/订阅管理/远程配置/搜索输入，
///   二维码带 ?tab=push|subs|remote|search 自动定位到扫码所在页对应的 Tab；
///   带 &fill=1 时推送/远程按钮改为回填等待中的 TV 输入框（弹窗自动关闭）
/// - POST /push-subscription {url} 推订阅
/// - POST /push-remote {url} 推远程配置
/// - POST /fill {text} 回填到当前等待输入的 TV 输入框
/// - GET /subscriptions 订阅列表（除默认源外直播+影视）；
///   POST /edit-subscription {oldLink,newLink,type} 编辑；POST /delete-subscription {link,type} 删除
/// - POST /sync、/ip、/exit 手机端互联同步

/// 手机协助网页 Tab：二维码带 ?tab=name，扫码打开自动定位。
enum PhoneAssistTab {
  /// 推送订阅链接（手机协助页 / 添加订阅）。
  push,

  /// 订阅管理列表。
  subs,

  /// 推送远程配置链接（远程配置页）。
  remote,

  /// 推送搜索词（影视搜索页，发送后电视立即搜索）。
  search,
}

class PhoneAssistService {
  PhoneAssistService._();
  static final PhoneAssistService instance = PhoneAssistService._();

  static const int port = 18828;

  HttpServer? _server;
  String? _address;
  Future<void>? _starting;
  BuildContext? _context;
  bool _applyingRemote = false;

  /// 互联连接状态（手机端 /ip 绑定后非空），手机协助页监听展示。
  final ValueNotifier<String?> connectedIp = ValueNotifier(null);

  /// 订阅数据变更计数：网页推订阅/编辑链接、App 同步后递增，
  /// 订阅管理页监听后重读列表，TV 上立即看到新数据。
  final ValueNotifier<int> subscriptionsVersion = ValueNotifier(0);

  /// 当前等待回填的输入框回调栈（后打开的优先）。
  final List<ValueChanged<String>> _fillHandlers = [];

  String? get address => _address;

  /// 绑定一个可用于同步/远程配置的 context（页面打开时调用）。
  void attachContext(BuildContext context) => _context = context;

  /// 应用启动时调用（仅 TV）：常驻开启，失败自动重试，不崩。
  Future<void> start() async {
    _starting ??= _start();
    await _starting;
  }

  Future<String?> acquire(BuildContext context) async {
    _context = context;
    await start();
    return _address;
  }

  /// 常驻服务不随页面关闭；保留空实现兼容旧调用。
  void release() {}

  void pushFillHandler(ValueChanged<String> handler) => _fillHandlers.add(handler);
  void popFillHandler(ValueChanged<String> handler) => _fillHandlers.remove(handler);

  Future<void> _start() async {
    for (var attempt = 0; attempt < 30; attempt++) {
      final ip = await RemoteUtil.getCurrentIP();
      if (ip != null && ip.isNotEmpty) {
        try {
          _server = await HttpServer.bind(InternetAddress.anyIPv4, port);
          _address = 'http://$ip:$port';
          unawaited(_serve());
          return;
        } catch (e) {
          LogUtil.v('手机协助服务启动失败(重试): $e');
        }
      }
      await Future.delayed(const Duration(seconds: 2));
    }
    LogUtil.v('手机协助服务启动失败: IP 未就绪');
  }

  Future<void> _serve() async {
    await for (final request in _server!) {
      try {
        await _handle(request);
      } catch (e) {
        LogUtil.v('手机协助请求处理失败: $e');
        _respondJson(request, HttpStatus.internalServerError, {'message': S.current.tvParsePushError});
      }
    }
  }

  Future<void> _handle(HttpRequest request) async {
    if (request.method == 'GET' && (request.uri.path == '/logo.png' || request.uri.path == '/favicon.ico')) {
      final data = await rootBundle.load('assets/images/logo.png');
      request.response
        ..headers.contentType = ContentType('image', 'png')
        ..headers.set(HttpHeaders.cacheControlHeader, 'public, max-age=86400')
        ..add(data.buffer.asUint8List())
        ..close();
      return;
    }
    if (request.method == 'GET' && request.uri.path == '/subscriptions') {
      connectedIp.value = request.connectionInfo?.remoteAddress.address;
      final list = await M3uUtil.getLocalData();
      _respondJson(request, HttpStatus.ok, {
        'subscriptions': [
          // 直播在前、影视在后，与 TV 订阅页一致。
          for (final model in list)
            {
              'type': 'live',
              'name': SubscriptionAddUtil.displayName(model),
              'link': model.link ?? '',
              'time': model.time ?? '',
              'active': PluginStore.activeState.isLiveActive(selected: model.selected == true),
              'local': model.local == true,
              // 本地文件路径不可编辑；所有订阅都可删（含使用中/本地）。
              'editable': model.local != true,
              'deletable': true,
            },
          for (final sub in PluginStore.loadSubscriptions())
            {
              'type': 'vod',
              'name': sub.name,
              'link': sub.url,
              'time': '',
              'active': PluginStore.activeState.isVodActive(sub.url),
              'local': false,
              // 影视仅支持修改 tl（订阅名称）；所有订阅都可删，
              // 删使用中后自动回落到其他订阅或空状态。
              'editable': true,
              'deletable': true,
            },
        ],
      });
      return;
    }
    if (request.method == 'GET') {
      connectedIp.value = request.connectionInfo?.remoteAddress.address;
      request.response
        ..headers.contentType = ContentType.html
        ..write(_htmlPage)
        ..close();
      return;
    }
    if (request.method != 'POST') {
      _respondJson(request, HttpStatus.methodNotAllowed, {'message': 'Method not allowed'});
      return;
    }
    final content = await utf8.decoder.bind(request).join();
    final data = content.isEmpty ? <String, dynamic>{} : jsonDecode(content) as Map<String, dynamic>;
    switch (request.uri.path) {
      case '/push-subscription':
        await _pushSubscription(request, data);
      case '/push-remote':
        await _pushRemote(request, data);
      case '/edit-subscription':
        await _editSubscription(request, data);
      case '/delete-subscription':
        await _deleteSubscription(request, data);
      case '/fill':
        final text = (data['text'] as String?)?.trim() ?? '';
        if (text.isEmpty || _fillHandlers.isEmpty) {
          _respondJson(request, HttpStatus.ok, {'ok': false, 'message': S.current.tvParsePushError});
        } else {
          _fillHandlers.last(text);
          _respondJson(request, HttpStatus.ok, {'ok': true, 'message': S.current.tvParseSuccess});
        }
      case '/sync':
        if (_remoteLocked) {
          AppToast.show(S.current.remoteConfigLocked);
          _respondJson(request, HttpStatus.ok, {'ok': false, 'message': S.current.remoteConfigLocked});
          break;
        }
        _respondJson(request, HttpStatus.ok, {'msg': '同步成功'});
        final ctx = _context;
        if (ctx != null && ctx.mounted) await DeviceSyncUtil.applyAllSettings(ctx, data);
        subscriptionsVersion.value++;
      case '/ip':
        connectedIp.value = data['ip'] as String?;
        AppToast.success(S.current.setDeviceConnected);
        _respondJson(request, HttpStatus.ok, {'msg': 'bind Ip success'});
      case '/exit':
        connectedIp.value = null;
        AppToast.show(S.current.setConnectionDisconnected);
        _respondJson(request, HttpStatus.ok, {'msg': 'exit success'});
      default:
        _respondJson(request, HttpStatus.notFound, {'message': 'Not found'});
    }
  }

  bool get _remoteLocked {
    final ctx = _context;
    return ctx != null && ctx.mounted && ctx.read<ThemeProvider>().isRemoteLocked;
  }

  Future<void> _pushSubscription(HttpRequest request, Map<String, dynamic> data) async {
    if (_remoteLocked) {
      AppToast.show(S.current.remoteConfigLocked);
      _respondJson(request, HttpStatus.ok, {'ok': false, 'message': S.current.remoteConfigLocked});
      return;
    }
    final url = (data['url'] as String?)?.trim() ?? '';
    if (!url.startsWith('http')) {
      AppToast.error(S.current.tvParsePushError);
      _respondJson(request, HttpStatus.ok, {'ok': false, 'message': S.current.tvParsePushError});
      return;
    }
    final ok = await SubscriptionAddUtil.addOnlineSubscription(url);
    if (ok) subscriptionsVersion.value++;
    _respondJson(request, HttpStatus.ok, {'ok': ok, 'message': ok ? S.current.tvParseSuccess : S.current.tvParsePushError});
  }

  Future<void> _editSubscription(HttpRequest request, Map<String, dynamic> data) async {
    if (_remoteLocked) {
      AppToast.show(S.current.remoteConfigLocked);
      _respondJson(request, HttpStatus.ok, {'ok': false, 'message': S.current.remoteConfigLocked});
      return;
    }
    final oldLink = (data['oldLink'] as String?)?.trim() ?? '';
    final newLink = (data['newLink'] as String?)?.trim() ?? '';
    String? error;
    if (data['type'] == 'vod') {
      // 影视源仅支持修改 tl：除 tl 外主体/ua/其他参数与原链接不一致直接拒绝。
      if (!newLink.startsWith('http') || !SubscriptionAddUtil.onlyTlChanged(oldLink, newLink)) {
        error = S.current.tvParsePushError;
      } else {
        try {
          await PluginStore.editSubscriptionUrl(oldLink, newLink);
        } catch (e) {
          error = e is PluginCallException && e.message.isNotEmpty ? e.message : S.current.tvParsePushError;
        }
      }
    } else if (!newLink.startsWith('http') || !SubscriptionAddUtil.onlyTlUaChanged(oldLink, newLink)) {
      // 直播源主体与 tl/ua 可改：其他参数/fragment 不一致直接拒绝。
      error = S.current.tvParsePushError;
    } else {
      error = await SubscriptionAddUtil.editSubscriptionLink(oldLink, newLink);
    }
    if (error == null) {
      subscriptionsVersion.value++;
      AppToast.success(S.current.tvParseSuccess);
    }
    _respondJson(request, HttpStatus.ok, {'ok': error == null, 'message': error ?? S.current.tvParseSuccess});
  }

  Future<void> _deleteSubscription(HttpRequest request, Map<String, dynamic> data) async {
    if (_remoteLocked) {
      AppToast.show(S.current.remoteConfigLocked);
      _respondJson(request, HttpStatus.ok, {'ok': false, 'message': S.current.remoteConfigLocked});
      return;
    }
    final link = (data['link'] as String?)?.trim() ?? '';
    String? error;
    if (data['type'] == 'vod') {
      if (!PluginStore.loadSubscriptions().any((e) => e.url == link)) {
        error = S.current.tvParsePushError;
      } else {
        await PluginStore.removeSubscription(link);
        await SubscriptionAddUtil.reconcileActiveAfterDelete();
      }
    } else {
      error = await SubscriptionAddUtil.deleteSubscriptionLink(link);
    }
    if (error == null) {
      subscriptionsVersion.value++;
      AppToast.success(S.current.tvParseSuccess);
    }
    _respondJson(request, HttpStatus.ok, {'ok': error == null, 'message': error ?? S.current.tvParseSuccess});
  }

  Future<void> _pushRemote(HttpRequest request, Map<String, dynamic> data) async {
    final url = (data['url'] as String?)?.trim() ?? '';
    final ctx = _context;
    if (!url.startsWith('http') || ctx == null || !ctx.mounted) {
      AppToast.error(S.current.tvParsePushError);
      _respondJson(request, HttpStatus.ok, {'ok': false, 'message': S.current.tvParsePushError});
      return;
    }
    ctx.read<ThemeProvider>().setRemoteControlLink(url);
    final ok = await _applyRemoteSetting(ctx);
    _respondJson(request, HttpStatus.ok, {'ok': ok, 'message': ok ? S.current.tvParseSuccess : S.current.tvParsePushError});
  }

  Future<bool> _applyRemoteSetting(BuildContext context) async {
    if (_applyingRemote) return false;
    _applyingRemote = true;
    AppLoading.show(status: S.current.setProcessingRemoteConfig);
    try {
      // 手机推送强制重应用：dtaId 没变也重新拉取应用。
      final isApply = await RemoteUtil.getRemoteData(context, force: true);
      if (isApply) AppToast.success(S.current.setApplyConfigSuccess);
      return isApply;
    } catch (e) {
      LogUtil.v('应用远程配置失败::::::$e');
      AppToast.error(S.current.vodLoadFailedRetry);
      return false;
    } finally {
      AppLoading.dismiss();
      _applyingRemote = false;
    }
  }

  void _respondJson(HttpRequest request, int status, Map<String, dynamic> body) {
    request.response
      ..statusCode = status
      ..headers.contentType = ContentType.json
      ..write(json.encode(body))
      ..close();
  }

  static const String _style = r'''
  * { -webkit-tap-highlight-color: transparent; }
  body { margin:0; min-height:100vh; font-family:-apple-system,BlinkMacSystemFont,"PingFang SC","Microsoft YaHei",sans-serif;
         color:#fff; background:
           radial-gradient(560px 360px at 85% -80px, rgba(229,9,20,.34), transparent 65%),
           radial-gradient(480px 320px at -10% 30%, rgba(255,59,71,.14), transparent 60%),
           linear-gradient(165deg,#171b23 0%,#0c0f14 55%,#090b0f 100%);
         background-attachment:fixed; }
  .wrap { max-width:520px; margin:0 auto; padding:calc(28px + env(safe-area-inset-top)) 18px calc(44px + env(safe-area-inset-bottom)); box-sizing:border-box; }
  .brand { display:flex; align-items:center; gap:14px; margin:6px 2px 18px; }
  .logo { width:56px; height:56px; flex:0 0 56px; border-radius:16px; display:grid; place-items:center;
          background:linear-gradient(150deg,#ff4650,#c4000d); box-shadow:0 12px 28px rgba(229,9,20,.38), inset 0 1px 0 rgba(255,255,255,.35); }
  .wordmark { font-size:27px; font-weight:800; letter-spacing:.4px; line-height:1.05; }
  .wordmark span { color:#ff3b47; }
  .subtitle { margin-top:4px; color:rgba(255,255,255,.62); font-size:14px; letter-spacing:2px; }
  .status { margin-left:auto; display:inline-flex; align-items:center; gap:7px; padding:7px 11px; border-radius:999px;
            background:rgba(61,214,140,.12); border:1px solid rgba(61,214,140,.28); color:#7ce8ae; font-size:12.5px; white-space:nowrap; }
  .status i { width:8px; height:8px; border-radius:50%; background:#3dd68c; box-shadow:0 0 0 0 rgba(61,214,140,.55); animation:pulse 1.8s infinite; }
  @keyframes pulse { 70% { box-shadow:0 0 0 8px rgba(61,214,140,0); } 100% { box-shadow:0 0 0 0 rgba(61,214,140,0); } }
  .tip { color:rgba(255,255,255,.58); font-size:13.5px; line-height:1.65; margin:0 2px 20px; }
  .card { position:relative; background:linear-gradient(160deg,rgba(255,255,255,.085),rgba(255,255,255,.035));
          border:1px solid rgba(255,255,255,.1); border-radius:22px; padding:20px; margin-bottom:16px;
          box-shadow:0 18px 40px rgba(0,0,0,.38), inset 0 1px 0 rgba(255,255,255,.08);
          -webkit-backdrop-filter:blur(14px); backdrop-filter:blur(14px); }
  .card h2 { display:flex; align-items:center; gap:9px; font-size:16.5px; margin:0 0 7px; letter-spacing:.3px; }
  .card h2::before { content:""; width:4px; height:16px; border-radius:3px; background:linear-gradient(#ff5a63,#e50914); }
  .card p { color:rgba(255,255,255,.52); font-size:13px; line-height:1.6; margin:0 0 15px; }
  input { width:100%; box-sizing:border-box; padding:14px 15px; border-radius:14px; border:1px solid rgba(255,255,255,.14);
          background:rgba(0,0,0,.32); color:#fff; font-size:15px; outline:none; transition:border-color .18s, box-shadow .18s, background .18s; }
  input::placeholder { color:rgba(255,255,255,.32); }
  input:focus { border-color:#ff3b47; background:rgba(0,0,0,.42); box-shadow:0 0 0 3px rgba(255,59,71,.22); }
  button { width:100%; margin-top:13px; padding:14px; border:0; border-radius:14px; cursor:pointer;
           background:linear-gradient(135deg,#ff4650,#d90412 60%,#b8000c); color:#fff; font-size:15.5px; font-weight:700; letter-spacing:1px;
           box-shadow:0 10px 24px rgba(229,9,20,.34), inset 0 1px 0 rgba(255,255,255,.28);
           transition:transform .12s, filter .12s, opacity .12s; }
  button:active { transform:scale(.975); filter:brightness(1.12); }
  button:disabled { opacity:.5; box-shadow:none; }
  button.ghost { background:rgba(255,255,255,.07); border:1px solid rgba(255,255,255,.13); color:rgba(255,255,255,.72);
                 box-shadow:none; font-weight:600; }
  .msg { min-height:0; margin-top:0; font-size:13.5px; line-height:1.5; border-radius:10px; transition:all .2s; }
  .msg.ok, .msg.err { margin-top:12px; padding:10px 12px; }
  .msg.ok { color:#7ce8ae; background:rgba(61,214,140,.11); border:1px solid rgba(61,214,140,.24); }
  .msg.err { color:#ff9aa1; background:rgba(255,59,71,.1); border:1px solid rgba(255,59,71,.26); }
  textarea { width:100%; box-sizing:border-box; padding:12px 14px; border-radius:14px; border:1px solid rgba(255,255,255,.14);
             background:rgba(0,0,0,.32); color:#fff; font-size:14px; line-height:1.55; outline:none; resize:vertical;
             font-family:inherit; word-break:break-all; transition:border-color .18s, box-shadow .18s, background .18s; }
  textarea:focus { border-color:#ff3b47; background:rgba(0,0,0,.42); box-shadow:0 0 0 3px rgba(255,59,71,.22); }
  .sub-item { padding:11px 0; border-top:1px solid rgba(255,255,255,.08); }
  .sub-row { display:flex; align-items:center; gap:10px; }
  .sub-main { flex:1; min-width:0; }
  .sub-sub { margin-top:3px; color:rgba(255,255,255,.42); font-size:12px; white-space:nowrap; overflow:hidden; text-overflow:ellipsis; }
  .sub-item:first-child { border-top:0; padding-top:2px; }
  .sub-head { display:flex; align-items:center; gap:8px; flex-wrap:wrap; }
  .sub-name { font-size:15px; font-weight:700; word-break:break-all; }
  .badge { padding:2.5px 9px; border-radius:999px; font-size:11.5px; white-space:nowrap;
           background:rgba(255,59,71,.14); border:1px solid rgba(255,59,71,.3); color:#ff9aa1; }
  .badge.dim { background:rgba(255,255,255,.07); border-color:rgba(255,255,255,.14); color:rgba(255,255,255,.6); }
  .sub-link { margin-top:7px; color:rgba(255,255,255,.45); font-size:12.5px; line-height:1.6; word-break:break-all; }
  .sub-item textarea { margin-top:11px; }
  .sub-actions { display:flex; gap:7px; flex:0 0 auto; }
  .sub-actions button { width:auto; margin-top:0; padding:7px 13px; font-size:13px; border-radius:999px; }
  .sub-edit { display:none; margin-top:13px; padding:14px; border-radius:14px;
              background:rgba(0,0,0,.24); border:1px solid rgba(255,255,255,.09); }
  .sub-edit.open { display:block; }
  .field { margin-bottom:11px; }
  .field label { display:block; margin:0 2px 6px; color:rgba(255,255,255,.55); font-size:12.5px; letter-spacing:.4px; word-break:break-all; }
  .field input { padding:11px 13px; font-size:14px; border-radius:11px; }
  .field input[readonly] { color:rgba(255,255,255,.55); background:rgba(255,255,255,.04); border-color:rgba(255,255,255,.08); }
  .sub-empty { color:rgba(255,255,255,.45); font-size:13.5px; padding:6px 0 2px; }
  .tabs { display:flex; gap:4px; padding:4px; margin:0 0 16px; border-radius:999px;
          background:rgba(255,255,255,.06); border:1px solid rgba(255,255,255,.09); }
  .tabs button { flex:1; width:auto; margin:0; padding:10px 4px; border-radius:999px; font-size:14.5px;
                 background:transparent; color:rgba(255,255,255,.58); box-shadow:none; letter-spacing:.5px; }
  .tabs button.on { background:linear-gradient(135deg,#ff4650,#d90412); color:#fff;
                    box-shadow:0 6px 16px rgba(229,9,20,.32); }
  .pane { display:none; animation:fadein .22s ease; }
  .pane.on { display:block; }
  @keyframes fadein { from { opacity:0; transform:translateY(6px); } to { opacity:1; transform:none; } }
  .modal-mask { position:fixed; inset:0; z-index:50; display:none; align-items:flex-end; justify-content:center;
                background:rgba(4,6,10,.62); -webkit-backdrop-filter:blur(6px); backdrop-filter:blur(6px); }
  .modal-mask.open { display:flex; }
  .modal { width:100%; max-width:520px; max-height:88vh; overflow-y:auto; box-sizing:border-box;
           padding:20px 20px calc(20px + env(safe-area-inset-bottom));
           background:linear-gradient(165deg,#1d232e,#12161e); border:1px solid rgba(255,255,255,.12);
           border-radius:24px 24px 0 0; box-shadow:0 -18px 50px rgba(0,0,0,.55);
           animation:slideup .26s cubic-bezier(.2,.9,.3,1); }
  @media (min-width:560px) { .modal-mask { align-items:center; padding:20px; } .modal { border-radius:24px; } }
  @keyframes slideup { from { transform:translateY(40px); opacity:.4; } to { transform:none; opacity:1; } }
  .modal h3 { margin:0 0 4px; font-size:17px; word-break:break-all; }
  .modal .modal-sub { color:rgba(255,255,255,.5); font-size:13px; line-height:1.6; margin-bottom:16px; }
  .modal-btns { display:flex; gap:9px; margin-top:4px; }
  .modal-btns button { flex:1; }
  .modal-btns button.ghost { margin-top:13px; }
  .lang-btn { width:auto; margin:0 0 0 8px; padding:7px 12px; border-radius:999px; font-size:12.5px; letter-spacing:.5px;
              background:rgba(255,255,255,.07); border:1px solid rgba(255,255,255,.14); color:rgba(255,255,255,.75); box-shadow:none; }
  .foot { text-align:center; color:rgba(255,255,255,.3); font-size:12px; letter-spacing:1.5px; margin-top:26px; }
''';

  static const String _script = r'''

const I18N = {
  zh: { title:'手机协助', subtitle:'极简电视 · 手机协助', connected:'已连接', tip:'手机与电视在同一 Wi-Fi 下，推送后电视端会立即处理。',
    tabPush:'推送订阅', tabSubs:'订阅管理', tabRemote:'远程配置', tabSearch:'搜索输入',
    pushTitle:'推送订阅链接', pushDesc:'直播或影视订阅地址，电视会自动识别并添加。', pushPh:'请输入订阅链接', pushBtn:'推送订阅',
    subsTitle:'订阅管理', subsDesc:'电视上的全部订阅，点编辑在弹窗中逐项修改。', loading:'加载中…',
    remoteTitle:'推送远程配置链接', remoteDesc:'远程配置地址，推送后电视会自动获取并应用配置。', remotePh:'请输入远程配置链接', remoteBtn:'推送远程配置',
    searchTitle:'推送搜索词', searchDesc:'在电视搜索页扫码时发送，电视会立即按此词搜索；中文输入更便捷。', searchPh:'请输入搜索词', searchBtn:'发送并搜索',
    disconnect:'断开连接', foot:'EASYTV · 手机协助', disconnected:'已断开连接', disconnectedDesc:'可关闭此页面，重新扫码再次连接。',
    enterContent:'请输入内容', enterHttp:'请输入可访问的 http 链接', sending:'推送中…', sendOk:'推送成功', sendFail:'推送失败，请重试',
    sendFailWifi:'推送失败，请确认与电视在同一 Wi-Fi 后重试', emptySubs:'暂无订阅，推送一条链接即可添加。', loadFail:'订阅列表加载失败，请刷新页面重试。',
    sub:'订阅', vod:'影视', live:'直播', active:'使用中', local:'本地', edit:'编辑', del:'删除', cancel:'取消', save:'保存修改',
    editTitle:'编辑订阅', editVod:'影视源仅可修改 tl，其余参数只读展示。', editLive:'主体与 tl/ua 可修改，其余参数只读展示。',
    baseRo:'链接主体（只读）', base:'链接主体', tlLabel:'tl（订阅名称）', uaRo:'ua（User-Agent，只读）', uaLabel:'ua（User-Agent）',
    roSuffix:'（只读）', fragRo:'#fragment（只读）', saving:'保存中…', saveFail:'保存失败，请重试', saveFailWifi:'保存失败，请确认与电视在同一 Wi-Fi 后重试',
    delTitle:'删除订阅', delConfirm:'确定删除「{name}」？删除后不可恢复。', deleting:'删除中…', delFail:'删除失败，请重试',
    delFailWifi:'删除失败，请确认与电视在同一 Wi-Fi 后重试', langBtn:'EN' },
  en: { title:'Phone Assist', subtitle:'EasyTV · Phone Assist', connected:'Connected', tip:'Phone and TV on the same Wi-Fi. The TV handles it right away.',
    tabPush:'Push Sub', tabSubs:'Subs', tabRemote:'Remote', tabSearch:'Search',
    pushTitle:'Push subscription', pushDesc:'Live or video subscription link. The TV detects and adds it.', pushPh:'Subscription link', pushBtn:'Push',
    subsTitle:'Subscriptions', subsDesc:'All subscriptions on the TV. Tap Edit to change fields.', loading:'Loading…',
    remoteTitle:'Push remote config', remoteDesc:'Remote config link. The TV fetches and applies it.', remotePh:'Remote config link', remoteBtn:'Push config',
    searchTitle:'Push search text', searchDesc:'Sent from the TV search page; the TV searches right away.', searchPh:'Search text', searchBtn:'Send & search',
    disconnect:'Disconnect', foot:'EASYTV · PHONE ASSIST', disconnected:'Disconnected', disconnectedDesc:'Close this page and scan again to reconnect.',
    enterContent:'Enter something first', enterHttp:'Enter a reachable http link', sending:'Sending…', sendOk:'Sent', sendFail:'Failed. Try again',
    sendFailWifi:'Failed. Check same Wi-Fi and retry', emptySubs:'No subscriptions yet. Push a link to add one.', loadFail:'Failed to load. Refresh and retry.',
    sub:'Subscription', vod:'Video', live:'Live', active:'Active', local:'Local', edit:'Edit', del:'Delete', cancel:'Cancel', save:'Save',
    editTitle:'Edit subscription', editVod:'Video source: only tl is editable; other params are read-only.', editLive:'Base, tl and ua are editable; other params are read-only.',
    baseRo:'Link base (read-only)', base:'Link base', tlLabel:'tl (name)', uaRo:'ua (User-Agent, read-only)', uaLabel:'ua (User-Agent)',
    roSuffix:' (read-only)', fragRo:'#fragment (read-only)', saving:'Saving…', saveFail:'Save failed. Try again', saveFailWifi:'Save failed. Check same Wi-Fi and retry',
    delTitle:'Delete subscription', delConfirm:'Delete "{name}"? This cannot be undone.', deleting:'Deleting…', delFail:'Delete failed. Try again',
    delFailWifi:'Delete failed. Check same Wi-Fi and retry', langBtn:'中文' }
};
let LANG = localStorage.getItem('easytv-lang') || ((navigator.language || 'zh').toLowerCase().startsWith('zh') ? 'zh' : 'en');
function t(k) { return (I18N[LANG] && I18N[LANG][k]) || I18N.zh[k] || k; }
function applyLang() {
  document.documentElement.lang = LANG === 'zh' ? 'zh-CN' : 'en';
  document.title = t('title');
  document.querySelectorAll('[data-i18n]').forEach(function (el) { el.textContent = t(el.dataset.i18n); });
  document.querySelectorAll('[data-i18n-ph]').forEach(function (el) { el.placeholder = t(el.dataset.i18nPh); });
  const lb = document.getElementById('langBtn'); if (lb) lb.textContent = t('langBtn');
}
function toggleLang() {
  LANG = LANG === 'zh' ? 'en' : 'zh';
  localStorage.setItem('easytv-lang', LANG);
  applyLang();
  if (document.getElementById('subList')) loadSubscriptions();
}
async function disconnect() {
  try { await fetch('/exit', {method:'POST', headers:{'Content-Type':'application/json'}, body:'{}'}); } catch (e) {}
  document.body.innerHTML = '<div class="wrap"><div class="brand"><div class="logo"><img src="/logo.png" alt="EasyTV" style="width:56px;height:56px;border-radius:16px;object-fit:cover"></div><div><div class="wordmark">Easy<span>TV</span></div><div class="subtitle">' + t('subtitle') + '</div></div></div><div class="card"><h2>' + t('disconnected') + '</h2><p>' + t('disconnectedDesc') + '</p></div></div>';
}
async function push(path, inputId, msgId, btnId, key) {
  const input = document.getElementById(inputId);
  const msg = document.getElementById(msgId);
  const btn = document.getElementById(btnId);
  const value = input.value.trim();
  msg.className = 'msg';
  if (!value) { msg.textContent = t('enterContent'); msg.classList.add('err'); return; }
  if (key === 'url' && !value.startsWith('http')) { msg.textContent = t('enterHttp'); msg.classList.add('err'); return; }
  // 带 fill=1 扫码（TV 弹窗等待回填）：推送/远程按钮改走 /fill 回填弹窗，不直接执行，避免重复添加/应用。
  if (new URLSearchParams(location.search).get('fill') === '1' && (path === '/push-subscription' || path === '/push-remote')) {
    path = '/fill'; key = 'text';
  }
  btn.disabled = true; msg.textContent = t('sending');
  try {
    const body = {}; body[key] = value;
    const res = await fetch(path, {method:'POST', headers:{'Content-Type':'application/json'}, body: JSON.stringify(body)});
    const data = await res.json().catch(() => ({}));
    const ok = data.ok === true;
    msg.textContent = (LANG === 'zh' && data.message) ? data.message : (ok ? t('sendOk') : t('sendFail'));
    msg.classList.add(ok ? 'ok' : 'err');
    if (ok) { input.value = ''; if (path === '/push-subscription' && typeof loadSubscriptions === 'function') loadSubscriptions(); }
  } catch (e) {
    msg.textContent = t('sendFailWifi');
    msg.classList.add('err');
  } finally { btn.disabled = false; }
}
function splitLink(link) {
  let rest = link, fragment = '';
  const hash = rest.indexOf('#');
  if (hash >= 0) { fragment = rest.slice(hash + 1); rest = rest.slice(0, hash); }
  const q = rest.indexOf('?');
  if (q < 0) return {base: rest, params: [{key:'tl',value:''},{key:'ua',value:''}], rawParams: [], fragment: fragment};
  const params = rest.slice(q + 1).split('&').filter(Boolean).map(function (pair) {
    const eq = pair.indexOf('=');
    const k = eq < 0 ? pair : pair.slice(0, eq);
    const v = eq < 0 ? '' : pair.slice(eq + 1);
    try { return {key: decodeURIComponent(k.replace(/\+/g, ' ')), value: decodeURIComponent(v.replace(/\+/g, ' '))}; }
    catch (e) { return {key: k, value: v}; }
  });
  const rawParams = params.slice();
  ['tl','ua'].forEach(function (k) { if (!params.some(function (p) { return p.key === k; })) params.push({key:k, value:''}); });
  params.sort(function (a, b) { const o = ['tl','ua']; const ia = o.indexOf(a.key), ib = o.indexOf(b.key);
    if (ia >= 0 && ib >= 0) return ia - ib; if (ia >= 0) return -1; if (ib >= 0) return 1; return 0; });
  return {base: rest.slice(0, q), params: params, rawParams: rawParams, fragment: fragment};
}
function joinLink(base, params, fragment) {
  let result = base.trim().replace(/[?&]+$/, '');
  params = params.filter(function (p) { return p.value.trim(); });
  if (params.length) {
    const query = params.map(function (p) { return encodeURIComponent(p.key) + '=' + encodeURIComponent(p.value); }).join('&');
    result += (result.indexOf('?') >= 0 ? '&' : '?') + query;
  }
  if (fragment) result += '#' + fragment;
  return result;
}
function withTl(link, tl) {
  // 只更新 tl：主体、其余参数原文与 fragment 保持不变，tl 为空移除。
  let rest = link, fragment = '';
  const hash = rest.indexOf('#');
  if (hash >= 0) { fragment = rest.slice(hash); rest = rest.slice(0, hash); }
  const q = rest.indexOf('?');
  const base = q < 0 ? rest : rest.slice(0, q);
  const segments = q < 0 ? [] : rest.slice(q + 1).split('&').filter(Boolean);
  const next = []; let replaced = false;
  segments.forEach(function (segment) {
    const key = segment.split('=')[0];
    let decoded = key;
    try { decoded = decodeURIComponent(key.replace(/\+/g, ' ')); } catch (e) {}
    if (decoded === 'tl') {
      if (tl && !replaced) { next.push('tl=' + encodeURIComponent(tl)); replaced = true; }
    } else next.push(segment);
  });
  if (tl && !replaced) next.push('tl=' + encodeURIComponent(tl));
  return base + (next.length ? '?' + next.join('&') : '') + fragment;
}
function withTlUa(link, tl, ua, baseOverride) {
  // 更新主体与 tl/ua：其余参数原文与 fragment 保持不变，空值移除对应参数。
  const updates = {tl: tl, ua: ua};
  let rest = link, fragment = '';
  const hash = rest.indexOf('#');
  if (hash >= 0) { fragment = rest.slice(hash); rest = rest.slice(0, hash); }
  const q = rest.indexOf('?');
  const base = baseOverride && baseOverride.trim() ? baseOverride.trim() : (q < 0 ? rest : rest.slice(0, q));
  const segments = q < 0 ? [] : rest.slice(q + 1).split('&').filter(Boolean);
  const next = []; const replaced = {};
  segments.forEach(function (segment) {
    const key = segment.split('=')[0];
    let decoded = key;
    try { decoded = decodeURIComponent(key.replace(/\+/g, ' ')); } catch (e) {}
    if (Object.prototype.hasOwnProperty.call(updates, decoded)) {
      if (updates[decoded] && !replaced[decoded]) { next.push(decoded + '=' + encodeURIComponent(updates[decoded])); replaced[decoded] = true; }
    } else next.push(segment);
  });
  Object.keys(updates).forEach(function (k) {
    if (updates[k] && !replaced[k]) next.push(k + '=' + encodeURIComponent(updates[k]));
  });
  return base + (next.length ? '?' + next.join('&') : '') + fragment;
}
function switchTab(name) {
  document.querySelectorAll('.tabs button').forEach(function (b) { b.classList.toggle('on', b.dataset.tab === name); });
  document.querySelectorAll('.pane').forEach(function (p) { p.classList.toggle('on', p.id === 'pane-' + name); });
  if (name === 'subs') loadSubscriptions();
}
function openModal(title, sub) {
  const mask = document.getElementById('modalMask');
  document.getElementById('modalTitle').textContent = title;
  document.getElementById('modalSub').textContent = sub || '';
  const body = document.getElementById('modalBody'); body.textContent = '';
  const msg = document.getElementById('modalMsg'); msg.className = 'msg'; msg.textContent = '';
  mask.classList.add('open');
  document.body.style.overflow = 'hidden';
  return body;
}
function closeModal() {
  document.getElementById('modalMask').classList.remove('open');
  document.body.style.overflow = '';
}
function modalMsg(text, ok) {
  const msg = document.getElementById('modalMsg');
  msg.textContent = text; msg.className = 'msg ' + (ok ? 'ok' : 'err');
}
async function loadSubscriptions() {
  const box = document.getElementById('subList');
  if (!box) return;
  try {
    const res = await fetch('/subscriptions');
    const data = await res.json();
    box.textContent = '';
    const list = data.subscriptions || [];
    if (!list.length) { box.innerHTML = '<div class="sub-empty">' + t('emptySubs') + '</div>'; return; }
    list.forEach(function (sub) {
      const item = document.createElement('div'); item.className = 'sub-item';
      const row = document.createElement('div'); row.className = 'sub-row';
      const main = document.createElement('div'); main.className = 'sub-main';
      const head = document.createElement('div'); head.className = 'sub-head';
      const name = document.createElement('span'); name.className = 'sub-name'; name.textContent = sub.name || t('sub');
      head.appendChild(name);
      const typeBadge = document.createElement('span'); typeBadge.className = 'badge dim';
      typeBadge.textContent = sub.type === 'vod' ? t('vod') : t('live'); head.appendChild(typeBadge);
      if (sub.active) { const b = document.createElement('span'); b.className = 'badge'; b.textContent = t('active'); head.appendChild(b); }
      if (sub.local) { const b = document.createElement('span'); b.className = 'badge dim'; b.textContent = t('local'); head.appendChild(b); }
      main.appendChild(head);
      const subEl = document.createElement('div'); subEl.className = 'sub-sub';
      subEl.textContent = sub.link || ''; main.appendChild(subEl);
      row.appendChild(main);
      const actions = document.createElement('div'); actions.className = 'sub-actions';
      if (sub.editable) {
        const editBtn = document.createElement('button'); editBtn.className = 'ghost'; editBtn.textContent = t('edit');
        editBtn.onclick = function () { openEditModal(sub); };
        actions.appendChild(editBtn);
      }
      if (sub.deletable) {
        const delBtn = document.createElement('button'); delBtn.className = 'ghost'; delBtn.textContent = t('del');
        delBtn.onclick = function () { openDeleteModal(sub); };
        actions.appendChild(delBtn);
      }
      if (actions.children.length) row.appendChild(actions);
      item.appendChild(row);
      box.appendChild(item);
    });
  } catch (e) {
    box.innerHTML = '<div class="sub-empty">' + t('loadFail') + '</div>';
  }
}
function openEditModal(sub) {
  const isVod = sub.type === 'vod';
  const body = openModal(t('editTitle'), isVod ? t('editVod') : t('editLive'));
  const parts = splitLink(sub.link);
  function addField(label, value, readOnly) {
    const wrap = document.createElement('div'); wrap.className = 'field';
    const lab = document.createElement('label'); lab.textContent = label;
    const input = document.createElement('input'); input.type = 'text'; input.value = value;
    if (readOnly) input.readOnly = true;
    wrap.appendChild(lab); wrap.appendChild(input); body.appendChild(wrap);
    return input;
  }
  const tlParam = parts.rawParams.find(function (p) { return p.key === 'tl'; });
  let baseInput = null, tlInput, uaInput = null;
  if (isVod) {
    addField(t('baseRo'), parts.base, true);
    tlInput = addField(t('tlLabel'), tlParam ? tlParam.value : '');
    parts.rawParams.forEach(function (p) {
      if (p.key === 'tl') return;
      addField((p.key === 'ua' ? t('uaRo') : p.key + t('roSuffix')), p.value, true);
    });
  } else {
    baseInput = addField(t('base'), parts.base);
    const uaParam = parts.rawParams.find(function (p) { return p.key === 'ua'; });
    tlInput = addField(t('tlLabel'), tlParam ? tlParam.value : '');
    uaInput = addField(t('uaLabel'), uaParam ? uaParam.value : '');
    parts.rawParams.forEach(function (p) {
      if (p.key === 'tl' || p.key === 'ua') return;
      addField(p.key + t('roSuffix'), p.value, true);
    });
  }
  if (parts.fragment) addField(t('fragRo'), parts.fragment, true);
  const btns = document.createElement('div'); btns.className = 'modal-btns';
  const cancelBtn = document.createElement('button'); cancelBtn.className = 'ghost'; cancelBtn.textContent = t('cancel');
  cancelBtn.onclick = closeModal;
  const saveBtn = document.createElement('button'); saveBtn.textContent = t('save');
  saveBtn.onclick = async function () {
    let value;
    if (isVod) {
      value = withTl(sub.link, tlInput.value.trim());
    } else {
      // 主体框粘贴带参数完整链接：自动拆分，tl/ua 填入对应框（已有填写优先），其余参数与原链接比对由服务端校验。
      const baseParts = splitLink(baseInput.value.trim());
      const baseTl = baseParts.rawParams.find(function (p) { return p.key === 'tl'; });
      const baseUa = baseParts.rawParams.find(function (p) { return p.key === 'ua'; });
      if (baseTl && !tlInput.value.trim()) tlInput.value = baseTl.value;
      if (baseUa && !uaInput.value.trim()) uaInput.value = baseUa.value;
      baseInput.value = baseParts.base;
      value = withTlUa(sub.link, tlInput.value.trim(), uaInput.value.trim(), baseParts.base);
      // 主体里带的其他参数若与原链接不一致，拼回让服务端明确拒绝，避免静默丢弃。
      const extra = baseParts.rawParams.filter(function (p) { return p.key !== 'tl' && p.key !== 'ua'; });
      const origExtra = parts.rawParams.filter(function (p) { return p.key !== 'tl' && p.key !== 'ua'; });
      const sameExtra = extra.length === origExtra.length && extra.every(function (p, i) { return p.key === origExtra[i].key && p.value === origExtra[i].value; });
      if (extra.length && !sameExtra) {
        value = joinLink(baseParts.base, baseParts.rawParams, baseParts.fragment);
      }
    }
    if (!value.startsWith('http')) { modalMsg(t('enterHttp'), false); return; }
    saveBtn.disabled = true; modalMsg(t('saving'), true);
    try {
      const r = await fetch('/edit-subscription', {method:'POST', headers:{'Content-Type':'application/json'},
        body: JSON.stringify({oldLink: sub.link, newLink: value, type: sub.type})});
      const d = await r.json().catch(() => ({}));
      if (d.ok) { closeModal(); loadSubscriptions(); }
      else modalMsg((LANG === 'zh' && d.message) ? d.message : t('saveFail'), false);
    } catch (e) {
      modalMsg(t('saveFailWifi'), false);
    } finally { saveBtn.disabled = false; }
  };
  btns.appendChild(cancelBtn); btns.appendChild(saveBtn);
  body.appendChild(btns);
}
function openDeleteModal(sub) {
  const body = openModal(t('delTitle'), t('delConfirm').replace('{name}', sub.name || ''));
  const btns = document.createElement('div'); btns.className = 'modal-btns';
  const cancelBtn = document.createElement('button'); cancelBtn.className = 'ghost'; cancelBtn.textContent = t('cancel');
  cancelBtn.onclick = closeModal;
  const delBtn = document.createElement('button'); delBtn.textContent = t('del');
  delBtn.onclick = async function () {
    delBtn.disabled = true; modalMsg(t('deleting'), true);
    try {
      const r = await fetch('/delete-subscription', {method:'POST', headers:{'Content-Type':'application/json'},
        body: JSON.stringify({link: sub.link, type: sub.type})});
      const d = await r.json().catch(() => ({}));
      if (d.ok) { closeModal(); loadSubscriptions(); }
      else modalMsg((LANG === 'zh' && d.message) ? d.message : t('delFail'), false);
    } catch (e) {
      modalMsg(t('delFailWifi'), false);
    } finally { delBtn.disabled = false; }
  };
  btns.appendChild(cancelBtn); btns.appendChild(delBtn);
  body.appendChild(btns);
}
(function initTab() {
  applyLang();
  const params = new URLSearchParams(location.search);
  let tab = params.get('tab');
  // 旧二维码 ?fill=1 无 tab：通用输入已并入搜索 Tab。
  if (!tab && params.get('fill') === '1') tab = 'search';
  if (['push', 'subs', 'remote', 'search'].indexOf(tab) >= 0 && tab !== 'push') switchTab(tab);
  if (tab !== 'subs' && document.getElementById('subList')) loadSubscriptions();
})();
''';

  static const String _htmlPage =
      '''<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<meta name="theme-color" content="#0c0f14">
<title>手机协助</title>
<link rel="icon" href="/logo.png">
<style>$_style</style>
</head>
<body>
<div class="wrap">
  <div class="brand"><div class="logo"><img src="/logo.png" alt="EasyTV" style="width:56px;height:56px;border-radius:16px;object-fit:cover"></div><div><div class="wordmark">Easy<span>TV</span></div><div class="subtitle" data-i18n="subtitle">极简电视 · 手机协助</div></div><div class="status"><i></i><span data-i18n="connected">已连接</span></div><button class="lang-btn" id="langBtn" onclick="toggleLang()">EN</button></div>
  <div class="tip" data-i18n="tip">手机与电视在同一 Wi-Fi 下，推送后电视端会立即处理。</div>
  <div class="tabs">
    <button data-tab="push" class="on" onclick="switchTab('push')"><span data-i18n="tabPush">推送订阅</span></button>
    <button data-tab="subs" onclick="switchTab('subs')"><span data-i18n="tabSubs">订阅管理</span></button>
    <button data-tab="remote" onclick="switchTab('remote')"><span data-i18n="tabRemote">远程配置</span></button>
    <button data-tab="search" onclick="switchTab('search')"><span data-i18n="tabSearch">搜索输入</span></button>
  </div>
  <div class="pane on" id="pane-push">
    <div class="card">
      <h2 data-i18n="pushTitle">推送订阅链接</h2>
      <p data-i18n="pushDesc">直播或影视订阅地址，电视会自动识别并添加。</p>
      <input id="subUrl" type="url" data-i18n-ph="pushPh" placeholder="请输入订阅链接">
      <button id="subBtn" onclick="push('/push-subscription','subUrl','subMsg','subBtn','url')"><span data-i18n="pushBtn">推送订阅</span></button>
      <div class="msg" id="subMsg"></div>
    </div>
  </div>
  <div class="pane" id="pane-subs">
    <div class="card">
      <h2 data-i18n="subsTitle">订阅管理</h2>
      <p data-i18n="subsDesc">电视上的全部订阅，点编辑在弹窗中逐项修改。</p>
      <div id="subList"><div class="sub-empty" data-i18n="loading">加载中…</div></div>
    </div>
  </div>
  <div class="pane" id="pane-remote">
    <div class="card">
      <h2 data-i18n="remoteTitle">推送远程配置链接</h2>
      <p data-i18n="remoteDesc">远程配置地址，推送后电视会自动获取并应用配置。</p>
      <input id="remoteUrl" type="url" data-i18n-ph="remotePh" placeholder="请输入远程配置链接">
      <button id="remoteBtn" onclick="push('/push-remote','remoteUrl','remoteMsg','remoteBtn','url')"><span data-i18n="remoteBtn">推送远程配置</span></button>
      <div class="msg" id="remoteMsg"></div>
    </div>
  </div>
  <div class="pane" id="pane-search">
    <div class="card">
      <h2 data-i18n="searchTitle">推送搜索词</h2>
      <p data-i18n="searchDesc">在电视搜索页扫码时发送，电视会立即按此词搜索；中文输入更便捷。</p>
      <input id="fillText" type="search" data-i18n-ph="searchPh" placeholder="请输入搜索词">
      <button id="fillBtn" onclick="push('/fill','fillText','fillMsg','fillBtn','text')"><span data-i18n="searchBtn">发送并搜索</span></button>
      <div class="msg" id="fillMsg"></div>
    </div>
  </div>
  <button class="ghost" style="margin-top:2px" onclick="disconnect()"><span data-i18n="disconnect">断开连接</span></button>
  <div class="foot" data-i18n="foot">EASYTV · 手机协助</div>
</div>
<div class="modal-mask" id="modalMask" onclick="if(event.target===this)closeModal()">
  <div class="modal">
    <h3 id="modalTitle"></h3>
    <div class="modal-sub" id="modalSub"></div>
    <div id="modalBody"></div>
    <div class="msg" id="modalMsg"></div>
  </div>
</div>
<script>$_script</script>
</body>
</html>''';
}
