import 'dart:convert';

import 'dart:io';

import 'package:easy_tv_live/util/app_theme.dart';
import 'package:easy_tv_live/tv/html_string.dart';
import 'package:easy_tv_live/util/date_util.dart';
import 'package:easy_tv_live/util/device_sync_util.dart';
import 'package:easy_tv_live/util/http_util.dart';
import 'package:easy_tv_live/util/log_util.dart';
import 'package:easy_tv_live/util/m3u_util.dart';
import 'package:easy_tv_live/util/remote_util.dart';
import 'package:easy_tv_live/plugin/plugin_host.dart';
import 'package:easy_tv_live/plugin/plugin_models.dart';
import 'package:easy_tv_live/plugin/plugin_store.dart';
import 'package:easy_tv_live/widget/focus_card.dart';
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_easyloading_plus/flutter_easyloading_plus.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pretty_qr_code/pretty_qr_code.dart';
import 'package:sp_util/sp_util.dart';

import '../entity/sub_scribe_model.dart';
import '../generated/l10n.dart';
import '../widget/adaptive_sub_page.dart';
import '../util/env_util.dart';
import '../widget/app_toast.dart';

class SubScribePage extends StatefulWidget {
  final bool isTV;
  final String? remoteIp;

  /// 内嵌在横屏设置右栏时为 true：不显示返回键，标题栏作内容区头，
  /// 列表宽度按右栏实际宽度算，不按整屏宽。
  final bool embedded;
  const SubScribePage({super.key, this.isTV = false, this.remoteIp, this.embedded = false});

  @override
  State<SubScribePage> createState() => _SubScribePageState();
}

class _SubScribePageState extends State<SubScribePage> {
  AppLifecycleListener? _appLifecycleListener;

  List<SubScribeModel> _m3uList = <SubScribeModel>[];
  List<PluginSubscription> _vodSubscriptions = <PluginSubscription>[];

  HttpServer? _server;

  String? _address;
  String? _ip;
  late String? _remoteIP = widget.remoteIp;
  final _port = 8828;

  final _scrollController = ScrollController();

  /// 正在刷新的影视订阅地址集合：对应条目刷新按钮转圈并禁用，防重复点击。
  final Set<String> _refreshingUrls = {};

  @override
  void initState() {
    super.initState();
    _localNet();
    _getData();
    _pasteClipboard();
    _addLifecycleListen();
  }

  Future<void> _bindRemoteIP() async {
    if (EnvUtil.isTV() || _remoteIP == null || _remoteIP == '') return;
    final response = await HttpUtil().postRequest('http://$_remoteIP:$_port/ip', data: {'ip': _ip});
    if (response != null) {
      AppToast.success(S.current.setDeviceConnected);
    } else {
      setState(() {
        _remoteIP = null;
      });
      AppToast.error(S.current.setConnectionFailed);
    }
  }

  void _addLifecycleListen() {
    if (EnvUtil.isTV()) return;
    _appLifecycleListener = AppLifecycleListener(
      onStateChange: (state) {
        LogUtil.v('addLifecycleListen::::::$state');
        if (state == AppLifecycleState.resumed) {
          _pasteClipboard();
        }
      },
    );
  }

  Future<void> _pasteClipboard() async {
    if (EnvUtil.isTV()) return;
    final clipData = await Clipboard.getData(Clipboard.kTextPlain);
    if (!mounted) return;
    final clipText = clipData?.text;
    if (clipText != null && clipText.startsWith('http')) {
      final res = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (BuildContext context) {
          return AlertDialog(
            backgroundColor: const Color(0xff3C3F41),
            title: Text(S.current.dialogTitle),
            content: Text('${S.current.dataSourceContent}\n$clipText'),
            actions: [
              TextButton(
                style: _buttonStyle(),
                onPressed: () {
                  Navigator.of(context).pop(false);
                },
                child: Text(S.current.dialogCancel),
              ),
              TextButton(
                style: _buttonStyle(),
                onPressed: () {
                  Navigator.of(context).pop(true);
                },
                child: Text(S.current.dialogConfirm),
              ),
            ],
          );
        },
      );
      if (res == true) {
        await _pareUrl(clipText);
      }
      Clipboard.setData(const ClipboardData(text: ''));
    }
  }

  Future<void> _localNet() async {
    _ip = await RemoteUtil.getCurrentIP();
    if (_ip == null || _ip == '') {
      AppToast.error(S.current.setGetLocalIpFailed);
      return;
    }
    await _bindRemoteIP();
    _server = await HttpServer.bind(_ip, _port);
    _address = 'http://$_ip:$_port';
    setState(() {});
    await for (HttpRequest request in _server!) {
      if (request.method == 'GET') {
        request.response
          ..headers.contentType = ContentType.html
          ..write(getHtmlString(_address!))
          ..close();
      } else if (request.method == 'POST') {
        String content = await utf8.decoder.bind(request).join();
        Map<String, dynamic> data = jsonDecode(content);
        switch (request.uri.path) {
          case '/':
            _handleRootPost(request, data);
            break;
          case '/sync':
            _handleSyncPost(request, data);
            break;
          case '/ip':
            _handleIpPost(request, data);
            break;
          case '/exit':
            _handleIpExitPost();
            request.response
              ..statusCode = HttpStatus.ok
              ..headers.contentType = ContentType.json
              ..write(json.encode({'msg': 'exit success!!!'}))
              ..close();
            break;
          default:
            request.response
              ..statusCode = HttpStatus.notFound
              ..write('Not found')
              ..close();
        }
      } else {
        request.response
          ..statusCode = HttpStatus.methodNotAllowed
          ..write('Unsupported request: ${request.method}. Only POST requests are allowed.')
          ..close();
      }
    }
  }

  Future<void> _handleRootPost(HttpRequest request, Map<String, dynamic> data) async {
    String rMsg = S.current.tvParseParma;
    if (data.containsKey('url')) {
      final url = data['url'] as String?;
      if (url == '' || url == null || !url.startsWith('http')) {
        AppToast.error(S.current.tvParsePushError);
        rMsg = S.current.tvParsePushError;
      } else {
        rMsg = S.current.tvParseSuccess;
        _pareUrl(url);
      }
    } else {
      LogUtil.v('Missing parameters');
    }

    final responseData = {'message': rMsg};

    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(json.encode(responseData))
      ..close();
  }

  Future<void> _handleSyncPost(HttpRequest request, Map<String, dynamic> data) async {
    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(json.encode({'msg': '同步成功'}))
      ..close();
    await DeviceSyncUtil.applyAllSettings(context, data);
    _getData();
  }

  Future<void> _handleIpPost(HttpRequest request, Map<String, dynamic> data) async {
    _remoteIP = data['ip'] as String?;
    setState(() {});
    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(json.encode({'msg': 'bind Ip success'}))
      ..close();
  }

  void _handleIpExitPost() {
    _remoteIP = null;
    setState(() {});
    AppToast.show(S.current.setConnectionDisconnected);
  }

  Future<void> _getData() async {
    final res = await M3uUtil.getLocalData();
    // 旧数据可能有多条 selected（或一条都没有）。selected 只保留一条，
    // 作为切回直播时的默认源；是否显示“使用中”另由激活状态决定。
    if (res.isNotEmpty) {
      final selectedIndex = res.indexWhere((element) => element.selected == true);
      var changed = false;
      for (var i = 0; i < res.length; i++) {
        final shouldSelect = i == (selectedIndex < 0 ? 0 : selectedIndex);
        if (res[i].selected != shouldSelect) {
          res[i].selected = shouldSelect;
          changed = true;
        }
      }
      if (changed) await M3uUtil.saveLocalData(res);
    }
    if (!mounted) return;
    setState(() {
      _m3uList = res;
      _vodSubscriptions = PluginStore.loadSubscriptions();
    });
  }

  @override
  void dispose() {
    if (_remoteIP != null) HttpUtil().postRequest('http://$_remoteIP:$_port/exit', data: {'ip': _ip}, isShowLoading: false);
    _appLifecycleListener?.dispose();
    _scrollController.dispose();
    _server?.close(force: true);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: widget.isTV ? const Color(0xFF1E2022) : null,
      appBar: AppBar(
        backgroundColor: widget.isTV ? const Color(0xFF1E2022) : null,
        title: Text(S.current.subscribe),
        centerTitle: false,
        leading: widget.isTV || widget.embedded ? const SizedBox.shrink() : null,
        actions: [
          TextButton(style: _buttonStyle(), onPressed: _addLocalM3u, child: Text(S.current.setAddLocal)),
          TextButton(style: _buttonStyle(), onPressed: _addM3uSource, child: Text(S.current.setAddOnline)),
        ],
      ),
      body: Column(
        children: [
          if ((Platform.isAndroid || Platform.isIOS) && !widget.isTV && _remoteIP != null)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              color: AppTheme.accent.withValues(alpha: 0.18),
              child: Row(
                children: [
                  Text(S.current.setDeviceConnectedSyncTip),
                  const Spacer(),
                  TextButton(style: _buttonStyle(), onPressed: _showSyncBottomSheet, child: Text(S.current.setSyncNow)),
                ],
              ),
            ),
          Flexible(
            // 按实际可用宽度分栏（内嵌右栏时不是整屏宽）：够宽且 TV/桌面
            // 才显示右侧扫码/同步区；否则列表占满。横屏订阅条目一行两条，
            // 右侧区收窄定宽给列表留两列宽度；竖屏一行一条、原 45% 分栏。
            child: LayoutBuilder(
              builder: (context, constraints) {
                final size = MediaQuery.sizeOf(context);
                final landscape = size.width > size.height;
                final showSidePanel = (widget.isTV || !EnvUtil.isMobile) && constraints.maxWidth >= 640;
                final listWidth = !showSidePanel
                    ? constraints.maxWidth
                    : landscape
                    ? constraints.maxWidth - (constraints.maxWidth * 0.36).clamp(240.0, 320.0) - 1
                    : constraints.maxWidth * 0.45;
                return Row(
                  children: [
                    SizedBox(
                      width: listWidth,
                      child: _buildSubscriptionList(twoColumns: landscape),
                    ),
                    if (showSidePanel) const VerticalDivider(width: 1, thickness: 1),
                    if (showSidePanel && (_remoteIP == null || _remoteIP == ''))
                      Expanded(
                        child: Container(
                          padding: const EdgeInsets.all(30.0),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              Text(S.current.tvScanTip, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
                              Container(
                                decoration: const BoxDecoration(color: Colors.white),
                                margin: const EdgeInsets.all(10),
                                padding: const EdgeInsets.all(10),
                                width: 150,
                                child: _address == null ? null : PrettyQrView.data(data: _address!),
                              ),
                              if (_address != null)
                                Container(margin: const EdgeInsets.only(bottom: 20), child: Text(S.current.pushAddress(_address ?? ''))),
                              Text(S.current.tvPushContent),
                            ],
                          ),
                        ),
                      ),
                    if (showSidePanel && widget.isTV && (_remoteIP != null && _remoteIP != ''))
                      Expanded(
                        child: ListView(
                          children: [
                            Text(S.current.setDeviceConnectedSyncListTip),
                            const SizedBox(height: 12),
                            ListTile(
                              title: Text(S.current.setSyncAllSettings),
                              onTap: () {
                                _syncData(0);
                              },
                            ),
                            ListTile(
                              title: Text(S.current.setSyncSubscriptions),
                              onTap: () {
                                _syncData(1);
                              },
                            ),
                            ListTile(
                              title: Text(S.current.setSyncFontSettings),
                              onTap: () {
                                _syncData(2);
                              },
                            ),
                            ListTile(
                              title: Text(S.current.setSyncBackgroundSettings),
                              onTap: () {
                                _syncData(3);
                              },
                            ),
                          ],
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
          if (!widget.isTV)
            Padding(
              padding: const EdgeInsets.all(12),
              child: Text(S.current.pasterContent, style: const TextStyle(color: Color(0xFF999999))),
            ),
          SizedBox(height: MediaQuery.of(context).padding.bottom + 10),
        ],
      ),
    );
  }

  /// 本页按钮统一样式：文字跟随当前主题色，与设置页一致，
  /// 不固定红色或其它杂色；紧凑时收内边距适配两列窄卡片。
  ButtonStyle _buttonStyle({bool compact = false, bool emphasized = false}) {
    return TextButton.styleFrom(
      foregroundColor: AppTheme.accent,
      disabledForegroundColor: AppTheme.accent.withValues(alpha: 0.5),
      padding: compact ? const EdgeInsets.symmetric(horizontal: 6, vertical: 4) : null,
      minimumSize: compact ? const Size(0, 36) : null,
      tapTargetSize: compact ? MaterialTapTargetSize.shrinkWrap : null,
      textStyle: emphasized ? const TextStyle(fontWeight: FontWeight.w600) : null,
    );
  }

  /// 订阅条目列表：竖屏一行一条；横屏一行两条（两列等宽、同行等高，
  /// 卡片紧凑排版）。遥控焦点按几何位置在两列间左右/上下移动，
  /// 卡片内按钮即焦点落点，与单列时一致。
  Widget _buildSubscriptionList({required bool twoColumns}) {
    final itemCount = _m3uList.length + _vodSubscriptions.length;
    if (!twoColumns) {
      return ListView.separated(
        padding: const EdgeInsets.all(12),
        controller: _scrollController,
        itemBuilder: (context, index) => _buildSubscriptionItem(index, compact: false),
        separatorBuilder: (context, index) => const SizedBox(height: 10),
        itemCount: itemCount,
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.all(12),
      controller: _scrollController,
      itemBuilder: (context, row) {
        final first = row * 2;
        final second = first + 1;
        return IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: _buildSubscriptionItem(first, compact: true)),
              const SizedBox(width: 10),
              Expanded(child: second < itemCount ? _buildSubscriptionItem(second, compact: true) : const SizedBox.shrink()),
            ],
          ),
        );
      },
      separatorBuilder: (context, index) => const SizedBox(height: 10),
      itemCount: (itemCount + 1) ~/ 2,
    );
  }

  Widget _buildSubscriptionItem(int index, {required bool compact}) {
    if (index >= _m3uList.length) {
      return _buildVodCard(_vodSubscriptions[index - _m3uList.length], compact: compact);
    }
    final model = _m3uList[index];
    return FocusCard(
      model: model,
      compact: compact,
      active: PluginStore.activeState.isLiveActive(selected: model.selected == true),
      onDelete: () async {
        _m3uList.removeAt(index);
        await M3uUtil.saveLocalData(_m3uList);
        await _getData();
      },
      onUse: () async {
        for (var element in _m3uList) {
          element.selected = false;
        }
        model.selected = true;
        await SpUtil.remove('m3u_cache');
        await M3uUtil.saveLocalData(_m3uList);
        await PluginStore.activateLive();
        setState(() {});
      },
      onEdit: (val) async {
        model.link = val;
        await M3uUtil.saveLocalData(_m3uList);
        setState(() {});
      },
    );
  }

  /// 刷新一条影视订阅：重新拉取插件列表并更新变更的源。
  /// 刷新中按钮转圈禁用并有加载提示，成功/失败都有结果提示；
  /// 失败只展示友好文案，原始异常只记日志。
  Future<void> _refreshVodSubscription(PluginSubscription subscription) async {
    if (_refreshingUrls.contains(subscription.url)) return;
    setState(() => _refreshingUrls.add(subscription.url));
    EasyLoading.show(status: S.current.setRefreshingSubscription);
    try {
      await PluginStore.refreshSubscription(subscription.url);
      if (!mounted) return;
      await _getData();
      AppToast.success(S.current.setSubscriptionRefreshed);
    } catch (e) {
      LogUtil.v('影视订阅刷新失败: $e');
      if (!mounted) return;
      AppToast.error(e is PluginCallException && e.message.isNotEmpty ? e.message : S.current.setSubscriptionRefreshFailed);
    } finally {
      EasyLoading.dismiss();
      if (mounted) setState(() => _refreshingUrls.remove(subscription.url));
    }
  }

  /// 影视订阅卡片：和直播订阅同一个列表，带「影视」标签区分。
  /// 点「刷新」重新拉取插件列表/更新源，点「启用」激活为首页，
  /// 点「源设置」逐个开关里面的源。标签、选中态与按钮颜色全部
  /// 跟随当前主题色，与设置页一致。
  Widget _buildVodCard(PluginSubscription subscription, {bool compact = false}) {
    final active = PluginStore.activeState.isVodActive(subscription.url);
    final refreshing = _refreshingUrls.contains(subscription.url);
    final enabledCount = subscription.sources.where((e) => PluginStore.isSourceEnabled(subscription.url, e.id)).length;
    return Container(
      padding: compact
          ? const EdgeInsets.only(top: 16, left: 16, right: 6, bottom: 8)
          : const EdgeInsets.only(top: 20, left: 20, right: 10, bottom: 12),
      decoration: BoxDecoration(
        color: active ? AppTheme.bright.withValues(alpha: 0.5) : const Color(0xFF2B2D30),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        mainAxisSize: compact ? MainAxisSize.max : MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                margin: const EdgeInsets.only(right: 10),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
                decoration: BoxDecoration(color: AppTheme.bright, borderRadius: BorderRadius.circular(4)),
                child: Text(S.current.setVodTag, style: const TextStyle(color: Colors.white, fontSize: 12)),
              ),
              Expanded(
                child: Text(
                  subscription.name,
                  style: TextStyle(fontSize: compact ? 17 : 20),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          SizedBox(height: compact ? 10 : 12),
          Text(
            S.current.setSourcesEnabledCount(enabledCount, subscription.sources.length, subscription.url),
            style: TextStyle(color: Colors.white.withValues(alpha: 0.5), fontSize: compact ? 13 : 14),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          if (compact) const Spacer() else const SizedBox(height: 12),
          if (compact) const SizedBox(height: 6),
          // 按钮右对齐排布；窄卡片/长文案（英文）放不下时自动换行，
          // 不溢出。刷新中转圈并禁用，防重复点击。
          Align(
            alignment: Alignment.centerRight,
            child: Wrap(
              alignment: WrapAlignment.end,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                TextButton.icon(
                  style: _buttonStyle(compact: compact),
                  onPressed: refreshing ? null : () => _refreshVodSubscription(subscription),
                  icon: refreshing
                      ? SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: AppTheme.accent))
                      : const Icon(Icons.refresh, size: 18),
                  label: Text(S.current.refresh),
                ),
                TextButton(
                  style: _buttonStyle(compact: compact),
                  onPressed: () => _showSourceSettings(subscription),
                  child: Text(S.current.setSourceSettings),
                ),
                TextButton(
                  style: _buttonStyle(compact: compact),
                  onPressed: () async {
                    await PluginStore.removeSubscription(subscription.url);
                    await _getData();
                  },
                  child: Text(S.current.delete),
                ),
                TextButton(
                  // 使用中是当前选中态：主题色加粗，与普通按钮区分。
                  style: _buttonStyle(compact: compact, emphasized: active),
                  onPressed: active
                      ? () {}
                      : () async {
                          await PluginStore.activateVod(subscription.url);
                          setState(() {});
                          AppToast.show(S.current.setSwitchedToVodHome);
                        },
                  child: Text(active ? S.current.inUse : S.current.setDefault),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 源设置：逐个开启/关闭订阅里的源，成人源受成人开关叠加控制。
  Future<void> _showSourceSettings(PluginSubscription subscription) async {
    await PluginStore.ensureSourceMeta();
    if (!mounted) return;
    final fresh = PluginStore.loadSubscriptions().where((e) => e.url == subscription.url).firstOrNull ?? subscription;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      constraints: BoxConstraints(maxWidth: AdaptiveSubPage.sheetMaxWidthFor(MediaQuery.sizeOf(context)) ?? double.infinity),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(10))),
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setSheetState) {
            return ConstrainedBox(
              constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AppBar(
                    elevation: 0,
                    backgroundColor: Colors.transparent,
                    title: Text(S.current.setSourceSettingsTitle(fresh.name)),
                    centerTitle: true,
                    automaticallyImplyLeading: false,
                  ),
                  Flexible(
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: fresh.sources.length,
                      itemBuilder: (context, index) {
                        final source = fresh.sources[index];
                        // 已确认的成人源标题前拼 🔞，不加文字标签；未确认源不拼。
                        final isMature = source.mature && source.matureKnown;
                        // 成人源去掉子标题描述；未确认源在开关关闭时仍保留提示，
                        // 说明它为何暂时不显示。
                        final hiddenUnconfirmed = !PluginStore.showMature && !source.matureKnown;
                        return SwitchListTile(
                          // 开关跟随主题色，与设置页开关同款，不用默认杂色。
                          activeTrackColor: AppTheme.bright,
                          activeThumbColor: Colors.white,
                          inactiveTrackColor: Colors.white24,
                          inactiveThumbColor: Colors.white70,
                          trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
                          title: Text(isMature ? '🔞 ${source.name}' : source.name, overflow: TextOverflow.ellipsis),
                          subtitle: hiddenUnconfirmed ? Text(S.current.setAdultHiddenTip) : null,
                          value: PluginStore.isSourceEnabled(fresh.url, source.id),
                          onChanged: (value) async {
                            await PluginStore.setSourceEnabled(fresh.url, source.id, value);
                            setSheetState(() {});
                            setState(() {});
                          },
                        );
                      },
                    ),
                  ),
                  SizedBox(height: MediaQuery.of(context).padding.bottom + 12),
                ],
              ),
            );
          },
        );
      },
    );
    await _getData();
  }

  Future<void> _addLocalM3u() async {
    final picked = await FilePicker.pickFile(type: FileType.custom, allowedExtensions: ['m3u', 'm3u8', 'txt']);
    if (picked != null) {
      // 把文件拷进应用支持目录再存路径：系统文件选择器给的可能是缓存副本，
      // 缓存被清后订阅源会失效，拷一份自己的才长期可用。
      final supportDir = await getApplicationSupportDirectory();
      final localDir = Directory(p.join(supportDir.path, 'local_m3u'));
      await localDir.create(recursive: true);
      final target = File(p.join(localDir.path, picked.name));
      await target.writeAsBytes(await picked.readAsBytes(), flush: true);
      final file = target;
      LogUtil.v('添加本地订阅源::::：${file.path}');
      final hasIndex = _m3uList.indexWhere((element) => element.link == file.path);
      LogUtil.v('添加:hasIndex:::：$hasIndex');
      if (hasIndex != -1) {
        AppToast.show(S.current.addRepeat);
        return;
      }
      final sub = SubScribeModel(
        time: DateUtil.formatDate(DateTime.now(), format: DateFormats.full),
        link: file.path,
        selected: false,
        local: true,
      );
      _m3uList.add(sub);
      await M3uUtil.saveLocalData(_m3uList);
      setState(() {
        Future.delayed(const Duration(milliseconds: 300), () {
          if (_scrollController.positions.isNotEmpty) {
            _scrollController.animateTo(
              _scrollController.position.maxScrollExtent,
              duration: const Duration(milliseconds: 300),
              curve: Curves.easeInOut,
            );
          }
        });
      });
    }
  }

  Future<void> _addM3uSource() async {
    final textController = TextEditingController();
    final res = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      constraints: BoxConstraints(maxWidth: AdaptiveSubPage.sheetMaxWidthFor(MediaQuery.sizeOf(context)) ?? double.infinity),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(10))),
      builder: (context) {
        return SingleChildScrollView(
          child: LayoutBuilder(
            builder: (context, _) {
              return SizedBox(
                height: 120 + MediaQuery.of(context).viewInsets.bottom,
                child: Column(
                  children: [
                    SizedBox.fromSize(
                      size: const Size.fromHeight(44),
                      child: AppBar(
                        elevation: 0,
                        backgroundColor: Colors.transparent,
                        title: Text(S.current.addDataSource),
                        centerTitle: true,
                        automaticallyImplyLeading: false,
                        actions: [
                          TextButton(
                            style: _buttonStyle(),
                            onPressed: () {
                              Navigator.pop(context, textController.text);
                            },
                            child: Text(S.current.dialogConfirm),
                          ),
                        ],
                      ),
                    ),
                    Flexible(
                      child: Container(
                        margin: const EdgeInsets.symmetric(vertical: 10, horizontal: 20),
                        child: TextField(
                          controller: textController,
                          autofocus: true,
                          cursorColor: AppTheme.accent,
                          maxLines: 1,
                          decoration: InputDecoration(hintText: S.current.addFiledHintText, border: InputBorder.none),
                        ),
                      ),
                    ),
                    SizedBox(height: MediaQuery.of(context).padding.bottom + 20),
                  ],
                ),
              );
            },
          ),
        );
      },
    );
    if (res == null || res == '') return;
    _pareUrl(res);
  }

  Future<void> _pareUrl(String res) async {
    LogUtil.v('添加网络订阅源::::：$res');
    // 同一个添加入口自动识别：影视订阅（插件列表/单个插件）打影视标签，
    // 其余按直播订阅处理。
    if (res.startsWith('http')) {
      EasyLoading.show(status: S.current.setIdentifyingSubscription);
      final isVod = await PluginStore.tryAddVodSubscription(res);
      EasyLoading.dismiss();
      if (isVod) {
        AppToast.success(S.current.setVodSubscriptionAdded);
        await _getData();
        return;
      }
    }
    final hasIndex = _m3uList.indexWhere((element) => element.link == res);
    LogUtil.v('添加:hasIndex:::：$hasIndex');
    if (hasIndex != -1) {
      AppToast.show(S.current.addRepeat);
      return;
    }
    if (res.startsWith('http') && hasIndex == -1) {
      LogUtil.v('添加：$res');
      final sub = SubScribeModel(
        time: DateUtil.formatDate(DateTime.now(), format: DateFormats.full),
        link: res,
        selected: false,
      );
      _m3uList.add(sub);
      await M3uUtil.saveLocalData(_m3uList);
      setState(() {
        Future.delayed(const Duration(milliseconds: 300), () {
          if (_scrollController.positions.isNotEmpty) {
            _scrollController.animateTo(
              _scrollController.position.maxScrollExtent,
              duration: const Duration(milliseconds: 300),
              curve: Curves.easeInOut,
            );
          }
        });
      });
    } else {
      AppToast.show(S.current.addNoHttpLink);
    }
  }

  Future<void> _showSyncBottomSheet() async {
    final res = await showModalBottomSheet<int>(
      context: context,
      constraints: BoxConstraints(maxWidth: AdaptiveSubPage.sheetMaxWidthFor(MediaQuery.sizeOf(context)) ?? double.infinity),
      builder: (context) {
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(S.current.setDataSync, style: const TextStyle(fontSize: 15)),
            ),
            const Divider(thickness: 1, height: 1),
            ListTile(
              title: Text(S.current.setSyncAllSettings),
              onTap: () {
                Navigator.pop(context, 0);
              },
            ),
            ListTile(
              title: Text(S.current.setSyncSubscriptions),
              onTap: () {
                Navigator.pop(context, 1);
              },
            ),
            ListTile(
              title: Text(S.current.setSyncFontSettings),
              onTap: () {
                Navigator.pop(context, 2);
              },
            ),
            ListTile(
              title: Text(S.current.setSyncBackgroundSettings),
              onTap: () {
                Navigator.pop(context, 3);
              },
            ),
          ],
        );
      },
    );
    if (res == null) return;
    _syncData(res);
  }

  Future<void> _syncData(int type) async {
    if (!mounted) return;
    EasyLoading.show(status: S.current.setSyncing);
    final Map<String, dynamic> params;
    if (type == 0) {
      params = await DeviceSyncUtil.syncAllSettings(context);
    } else if (type == 1) {
      params = await DeviceSyncUtil.syncVideoList();
    } else if (type == 2) {
      if (!mounted) return;
      params = await DeviceSyncUtil.syncFont(context);
    } else if (type == 3) {
      if (!mounted) return;
      params = await DeviceSyncUtil.syncPrettify(context);
    } else {
      params = {};
    }
    final response = await HttpUtil().postRequest('http://$_remoteIP:$_port/sync', data: params, isShowLoading: false);
    if (response != null) {
      AppToast.success(S.current.setSyncSuccess);
    } else {
      AppToast.error(S.current.setSyncFailed);
    }
  }
}
