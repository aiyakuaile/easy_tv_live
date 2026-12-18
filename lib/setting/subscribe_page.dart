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
import 'setting_pane_style.dart';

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

  /// 剪贴板链接询问进行中（含确认后的订阅处理）：防切回前台时重复弹窗。
  bool _checkingClipboard = false;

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
    if (EnvUtil.isTV() || _checkingClipboard) return;
    _checkingClipboard = true;
    try {
      final clipData = await Clipboard.getData(Clipboard.kTextPlain);
      if (!mounted) return;
      final clipText = clipData?.text;
      if (clipText == null || !clipText.startsWith('http')) return;
      final res = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (BuildContext context) {
          return AlertDialog(
            backgroundColor: const Color(0xFF1F242D),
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
      // 确认后先清理剪贴板再处理订阅：处理耗时/失败期间切回前台
      // 也不会拿同一链接重复弹询问框。取消同样清理，避免反复询问。
      try {
        await Clipboard.setData(const ClipboardData(text: ''));
      } catch (e) {
        LogUtil.e('clear clipboard failed: $e');
      }
      if (res == true) {
        await _pareUrl(clipText);
      }
    } finally {
      _checkingClipboard = false;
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
    final body = _buildBody();
    // 内嵌右栏：不用竖屏标题栏，分组页同款小标题头（添加按钮在标题行右侧）
    // + 平铺内容，边距由设置页右栏统一给。
    if (widget.embedded) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SettingPaneHeader(
            title: S.current.setSubscriptionManagement,
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextButton(style: _headerButtonStyle(), onPressed: _addLocalM3u, child: Text(S.current.setAddLocal)),
                TextButton(style: _headerButtonStyle(), onPressed: _addM3uSource, child: Text(S.current.setAddOnline)),
              ],
            ),
          ),
          const SizedBox(height: 6),
          Expanded(child: body),
        ],
      );
    }
    return Scaffold(
      backgroundColor: widget.isTV ? Colors.black : null,
      appBar: AppBar(
        backgroundColor: widget.isTV ? Colors.black : null,
        title: Text(S.current.subscribe),
        centerTitle: false,
        leading: widget.isTV ? const SizedBox.shrink() : null,
        actions: [
          TextButton(style: _buttonStyle(), onPressed: _addLocalM3u, child: Text(S.current.setAddLocal)),
          TextButton(style: _buttonStyle(), onPressed: _addM3uSource, child: Text(S.current.setAddOnline)),
        ],
      ),
      body: body,
    );
  }

  Widget _buildBody() {
    return Column(
      children: [
        if ((Platform.isAndroid || Platform.isIOS) && !widget.isTV && _remoteIP != null)
          Container(
            margin: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            padding: const EdgeInsets.symmetric(horizontal: 16),
            decoration: BoxDecoration(color: AppTheme.accent.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(13)),
            child: Row(
              children: [
                Expanded(
                  child: Text(S.current.setDeviceConnectedSyncTip, style: const TextStyle(fontSize: 14, color: Colors.white)),
                ),
                TextButton(style: _buttonStyle(), onPressed: _showSyncBottomSheet, child: Text(S.current.setSyncNow)),
              ],
            ),
          ),
        Flexible(
          // 按实际可用宽度分栏（内嵌右栏时不是整屏宽）：够宽且 TV/桌面
          // 才显示右侧扫码/同步区；否则列表占满。横屏订阅条目按列表
          // 实际可用宽度适配 1/2/3 列（见 _subscriptionColumns），
          // 右侧区收窄定宽给列表留宽度；竖屏一行一条、原 45% 分栏。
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
              // 内嵌且扫码栏显示时，列表右侧留间距不贴分割线。
              final listRightGap = showSidePanel && widget.embedded ? 16.0 : 0.0;
              // 列表内边距占掉的宽度不算可用宽度（内嵌时边距由设置页给）。
              final columns = landscape ? _subscriptionColumns(listWidth - listRightGap - (widget.embedded ? 0 : 32)) : 1;
              return Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    width: listWidth,
                    child: _buildSubscriptionList(columns: columns, rightPadding: listRightGap),
                  ),
                  if (showSidePanel) const VerticalDivider(width: 1, thickness: 1, color: SettingPaneStyle.dividerColor),
                  if (showSidePanel && (_remoteIP == null || _remoteIP == ''))
                    Expanded(
                      // 扫码栏在右区水平居中、上下居中：左右对称边距，
                      // 内容限宽 300，标题/二维码/说明同一中轴对齐；
                      // 高度不够时可滚动，不裁切。
                      child: LayoutBuilder(
                        builder: (context, sideConstraints) {
                          return SingleChildScrollView(
                            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
                            child: ConstrainedBox(
                              constraints: BoxConstraints(minHeight: sideConstraints.maxHeight > 32 ? sideConstraints.maxHeight - 32 : 0),
                              child: Center(
                                child: ConstrainedBox(
                                  constraints: const BoxConstraints(maxWidth: 300),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    crossAxisAlignment: CrossAxisAlignment.stretch,
                                    children: [
                                      Row(
                                        mainAxisAlignment: MainAxisAlignment.center,
                                        children: [
                                          const SettingIconBadge(icon: Icons.qr_code_2_outlined),
                                          const SizedBox(width: 16),
                                          Flexible(
                                            child: Text(
                                              S.current.tvScanTip,
                                              style: const TextStyle(fontSize: 16, color: Colors.white),
                                              textAlign: TextAlign.center,
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 18),
                                      Center(
                                        child: Container(
                                          decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(16)),
                                          padding: const EdgeInsets.all(16),
                                          width: 178,
                                          child: _address == null ? const SizedBox(height: 150) : PrettyQrView.data(data: _address!),
                                        ),
                                      ),
                                      if (_address != null) ...[
                                        const SizedBox(height: 16),
                                        Text(
                                          S.current.pushAddress(_address ?? ''),
                                          style: const TextStyle(fontSize: 12.5, color: Colors.white38),
                                          textAlign: TextAlign.center,
                                        ),
                                      ],
                                      const SizedBox(height: 16),
                                      Text(
                                        S.current.tvPushContent,
                                        style: const TextStyle(fontSize: 13, height: 1.45, color: Colors.white54),
                                        textAlign: TextAlign.center,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  if (showSidePanel && widget.isTV && (_remoteIP != null && _remoteIP != ''))
                    Expanded(
                      child: ListView(
                        padding: const EdgeInsets.only(left: 24),
                        children: [
                          SettingPaneRow(icon: Icons.sync_outlined, title: S.current.setDeviceConnectedSyncListTip),
                          const SettingPaneDivider(),
                          for (final (index, label) in [
                            (0, S.current.setSyncAllSettings),
                            (1, S.current.setSyncSubscriptions),
                            (2, S.current.setSyncFontSettings),
                            (3, S.current.setSyncBackgroundSettings),
                          ]) ...[
                            if (index > 0) const SettingPaneDivider(),
                            InkWell(
                              onTap: () => _syncData(index),
                              borderRadius: BorderRadius.circular(13),
                              child: SettingPaneRow(
                                icon: Icons.sync_alt_outlined,
                                title: label,
                                trailing: const Icon(Icons.chevron_right, size: 22, color: Colors.white38),
                              ),
                            ),
                          ],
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
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
            child: Text(S.current.pasterContent, style: const TextStyle(fontSize: 13, color: Colors.white38)),
          ),
        if (!widget.embedded) SizedBox(height: MediaQuery.of(context).padding.bottom + 16),
      ],
    );
  }

  /// 标题行右侧按钮：紧凑高度，让标题行与分组标题行同高。
  ButtonStyle _headerButtonStyle() {
    return _buttonStyle(compact: true).copyWith(
      minimumSize: const WidgetStatePropertyAll(Size(0, 28)),
      padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 8, vertical: 2)),
    );
  }

  /// 本页按钮统一样式：文字跟随当前主题色，与设置页一致，
  /// 不固定红色或其它杂色；紧凑时收内边距适配多列窄卡片。
  ButtonStyle _buttonStyle({bool compact = false, bool emphasized = false}) {
    return TextButton.styleFrom(
      foregroundColor: AppTheme.accent,
      disabledForegroundColor: AppTheme.accent.withValues(alpha: 0.5),
      padding: compact ? const EdgeInsets.symmetric(horizontal: 6, vertical: 4) : null,
      minimumSize: compact ? const Size(0, 36) : null,
      tapTargetSize: compact ? MaterialTapTargetSize.shrinkWrap : null,
      // 始终给 textStyle 且从主题 labelLarge 派生：material_ui 的
      // labelLarge 是 inherit:false，若 emphasized 时给 inherit:true 的
      // 裸 TextStyle、非 emphasized 时给 null（回落 labelLarge），
      // 使用中切换时 Material 内部 AnimatedDefaultTextStyle 插值会因
      // inherit 不一致报错。派生样式 inherit 两端一致且保留主题字体。
      textStyle: Theme.of(context).textTheme.labelLarge?.copyWith(fontWeight: emphasized ? FontWeight.w600 : FontWeight.w500),
    );
  }

  /// 横屏列数按列表实际可用宽度适配：卡片最小宽度约 232（图标徽标 +
  /// 标题 + 按钮区再窄就挤，按钮可换行兜底），列间距 16。
  /// 小屏（<474）1 列、其余 2 列（最多 2 列，3 列太拥挤）。
  static int _subscriptionColumns(double availableWidth) {
    return ((availableWidth + 16) ~/ 248).clamp(1, 2);
  }

  /// 订阅条目列表：竖屏一行一条；横屏按可用宽度 1/2 列（多列时
  /// 等宽、同行等高，卡片紧凑排版）。遥控焦点按几何位置在列间
  /// 左右/上下移动，卡片内按钮即焦点落点，与单列时一致。
  Widget _buildSubscriptionList({required int columns, double rightPadding = 0}) {
    final itemCount = _m3uList.length + _vodSubscriptions.length;
    if (columns <= 1) {
      return ListView.separated(
        padding: widget.embedded ? EdgeInsets.only(right: rightPadding) : const EdgeInsets.fromLTRB(16, 16, 16, 16),
        controller: _scrollController,
        itemBuilder: (context, index) => _buildSubscriptionItem(index, compact: false),
        separatorBuilder: (context, index) => const SizedBox(height: 16),
        itemCount: itemCount,
      );
    }
    return ListView.separated(
      padding: widget.embedded ? EdgeInsets.only(right: rightPadding) : const EdgeInsets.fromLTRB(16, 16, 16, 16),
      controller: _scrollController,
      itemBuilder: (context, row) {
        return IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var column = 0; column < columns; column++) ...[
                if (column > 0) const SizedBox(width: 16),
                Expanded(
                  child: row * columns + column < itemCount
                      ? _buildSubscriptionItem(row * columns + column, compact: true)
                      : const SizedBox.shrink(),
                ),
              ],
            ],
          ),
        );
      },
      separatorBuilder: (context, index) => const SizedBox(height: 16),
      itemCount: (itemCount + columns - 1) ~/ columns,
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

  /// 影视订阅卡片：和直播订阅同一个列表，靠图标区分不加标签。
  /// 点「刷新」重新拉取插件列表/更新源，点「启用」激活为首页，
  /// 点「源设置」逐个开关里面的源。选中态与按钮颜色全部
  /// 跟随当前主题色，与设置页一致。
  Widget _buildVodCard(PluginSubscription subscription, {bool compact = false}) {
    final active = PluginStore.activeState.isVodActive(subscription.url);
    final refreshing = _refreshingUrls.contains(subscription.url);
    final enabledCount = subscription.sources.where((e) => PluginStore.isSourceEnabled(subscription.url, e.id)).length;
    // 只显示创建/更新时间 + 源开启个数，不显示链接；刷新过显示更新时间。
    final refreshed = subscription.updatedAt > subscription.addedAt;
    final timeMs = refreshed ? subscription.updatedAt : subscription.addedAt;
    final subtitle = [
      if (timeMs > 0)
        '${refreshed ? S.current.updateTime : S.current.createTime}：${DateUtil.formatDateMs(timeMs, format: DateFormats.yMoDHM)}',
      S.current.setSourcesEnabledCount(enabledCount, subscription.sources.length),
    ].join(' · ');
    return Container(
      padding: const EdgeInsets.only(top: 16, left: 16, right: 16, bottom: 16),
      decoration: BoxDecoration(
        // 与分组卡片同底色；使用中用主题色淡底 + 细描边，不再整卡高饱和。
        color: active ? AppTheme.accent.withValues(alpha: 0.14) : SettingPaneStyle.panelColor,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: active ? AppTheme.accent.withValues(alpha: 0.55) : Colors.transparent),
      ),
      child: Column(
        mainAxisSize: compact ? MainAxisSize.max : MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              SettingIconBadge(icon: Icons.movie_outlined),
              const SizedBox(width: 16),
              Expanded(
                child: Text(
                  subscription.name,
                  style: const TextStyle(fontSize: 16, color: Colors.white),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const SizedBox(height: 15),
          Padding(
            padding: const EdgeInsets.only(left: 56),
            child: Text(
              subtitle,
              style: const TextStyle(color: Colors.white54, fontSize: 13),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (compact) const Spacer() else const SizedBox(height: 15),
          if (compact) const SizedBox(height: 15),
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
    await PluginStore.ensureSourceMeta(subscriptionUrl: subscription.url);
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
    // 同一个添加入口自动识别：影视订阅（插件列表/单个插件），
    // 其余按直播订阅处理。识别/解析/保存任一步失败（网络超时、异常、
    // 解析失败）都必须关掉 loading 并给友好提示，不能让转圈一直挂着。
    try {
      if (res.startsWith('http')) {
        EasyLoading.show(status: S.current.setIdentifyingSubscription);
        final isVod = await PluginStore.tryAddVodSubscription(res);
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
        if (!mounted) return;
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
    } catch (e) {
      LogUtil.v('添加订阅失败: $e');
      AppToast.error(e is PluginCallException && e.message.isNotEmpty ? e.message : S.current.downloadFailedCheckNetwork);
    } finally {
      EasyLoading.dismiss();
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
    try {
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
    } catch (e) {
      LogUtil.v('同步数据失败: $e');
      AppToast.error(S.current.setSyncFailed);
    } finally {
      EasyLoading.dismiss();
    }
  }
}
