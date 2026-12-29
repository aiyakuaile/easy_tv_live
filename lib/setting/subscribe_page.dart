import 'dart:async';
import 'dart:io';

import 'package:easy_tv_live/util/app_theme.dart';
import 'package:easy_tv_live/util/date_util.dart';
import 'package:easy_tv_live/util/device_sync_util.dart';
import 'package:easy_tv_live/util/http_util.dart';
import 'package:easy_tv_live/util/log_util.dart';
import 'package:easy_tv_live/util/m3u_util.dart';
import 'package:easy_tv_live/util/remote_util.dart';
import 'package:easy_tv_live/util/subscription_add_util.dart';
import 'package:easy_tv_live/setting/phone_assist_button.dart';
import 'package:easy_tv_live/setting/phone_assist_page.dart';
import 'package:easy_tv_live/setting/phone_assist_service.dart';
import 'package:easy_tv_live/plugin/plugin_form_page.dart';
import 'package:easy_tv_live/plugin/plugin_host.dart';
import 'package:easy_tv_live/plugin/plugin_models.dart';
import 'package:easy_tv_live/plugin/plugin_store.dart';
import 'package:easy_tv_live/widget/focus_card.dart';
import 'package:file_picker/file_picker.dart';
import 'package:dpad/dpad.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pretty_qr_code/pretty_qr_code.dart';
import 'package:sp_util/sp_util.dart';

import '../entity/sub_scribe_model.dart';
import '../generated/l10n.dart';

import 'package:easy_tv_live/widget/app_focusable.dart';

import '../widget/adaptive_sub_page.dart';
import '../util/env_util.dart';
import '../widget/app_loading.dart';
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

  String? _ip;
  late String? _remoteIP = widget.remoteIp;
  final _port = PhoneAssistPage.port;

  final _scrollController = ScrollController();

  /// 正在刷新的影视订阅地址集合：对应条目刷新按钮转圈并禁用，防重复点击。
  final Set<String> _refreshingUrls = {};

  /// 源设置打开中（等源信息补齐）的订阅地址集合：防等待期间重复
  /// 点击叠开多个源设置弹窗。
  final Set<String> _openingSourceSettingsUrls = {};

  /// 剪贴板链接询问进行中（含确认后的订阅处理）：防切回前台时重复弹窗。
  bool _checkingClipboard = false;

  /// 首次加载完成标记：未完成时列表为空不算无订阅，避免空状态闪现。
  bool _loaded = false;

  /// 插件设置/登录入口预判结果（源 id|地址|版本 -> 有设置/有登录或操作）。
  /// 打开源设置弹窗时异步逐源读 meta 预判，不在列表 build 里同步读；
  /// 结果回来递增版本信号，弹窗列表随之补上入口按钮。
  final Map<String, ({bool settings, bool auth})> _pluginFormEntries = {};
  final Set<String> _pluginFormProbed = {};
  final ValueNotifier<int> _pluginFormEntriesVersion = ValueNotifier(0);

  @override
  void initState() {
    super.initState();
    _initRemote();
    // 手机协助网页推订阅/编辑链接、App 同步后重读列表，TV 上立即刷新。
    PhoneAssistService.instance.subscriptionsVersion.addListener(_onSubscriptionsChanged);
    PluginStore.subscriptionsVersion.addListener(_onSubscriptionsChanged);
    _getData();
    _pasteClipboard();
    _addLifecycleListen();
  }

  Future<void> _bindRemoteIP() async {
    if (EnvUtil.isTV() || _remoteIP == null || _remoteIP == '') return;
    final response = await HttpUtil().postRequest('http://$_remoteIP:$_port/ip', data: {'ip': _ip});
    if (!mounted) return;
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

  /// 手机端扫手机协助码后进入本页：记录本机 IP 并向 TV 绑定互联，
  /// 同步走手机协助端口；TV 端本页不再起扫码服务（统一在手机协助页）。
  Future<void> _initRemote() async {
    if (EnvUtil.isTV() || _remoteIP == null || _remoteIP == '') return;
    _ip = await RemoteUtil.getCurrentIP();
    await _bindRemoteIP();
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
      _loaded = true;
    });
  }

  void _onSubscriptionsChanged() {
    if (mounted) _getData();
  }

  @override
  void dispose() {
    PhoneAssistService.instance.subscriptionsVersion.removeListener(_onSubscriptionsChanged);
    PluginStore.subscriptionsVersion.removeListener(_onSubscriptionsChanged);
    if (_remoteIP != null) HttpUtil().postRequest('http://$_remoteIP:$_port/exit', data: {'ip': _ip}, isShowLoading: false);
    _appLifecycleListener?.dispose();
    _scrollController.dispose();
    _pluginFormEntriesVersion.dispose();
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
                if (!widget.isTV) TextButton(style: _headerButtonStyle(), onPressed: _addLocalM3u, child: Text(S.current.setAddLocal)),
                TvFocusEffect(
                  focusRadius: 13,
                  onSelect: _addM3uSource,
                  child: TextButton(style: _headerButtonStyle(), onPressed: _addM3uSource, child: Text(S.current.setAddOnline)),
                ),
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
          if (!widget.isTV) TextButton(style: _buttonStyle(), onPressed: _addLocalM3u, child: Text(S.current.setAddLocal)),
          TvFocusEffect(
            focusRadius: 13,
            onSelect: _addM3uSource,
            child: TextButton(style: _buttonStyle(), onPressed: _addM3uSource, child: Text(S.current.setAddOnline)),
          ),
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
        if (_loaded && _m3uList.isEmpty && _vodSubscriptions.isEmpty)
          Expanded(child: _buildEmptyState())
        else
          Flexible(
            // 扫码配置已统一到手机协助页，本页列表占满宽度；
            // 横屏按可用宽度适配 1/2 列。
            child: LayoutBuilder(
              builder: (context, constraints) {
                final size = MediaQuery.sizeOf(context);
                final landscape = size.width > size.height;
                final columns = landscape ? _subscriptionColumns(constraints.maxWidth - (widget.embedded ? 0 : 32)) : 1;
                return _buildSubscriptionList(columns: columns);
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

  /// 无订阅空状态：TV 直接显示手机协助二维码扫码添加，不用再点按钮；
  /// 非 TV 显示提示文案 + 添加按钮引导。有订阅走原列表。
  Widget _buildEmptyState() {
    if (EnvUtil.isTV()) return const _TvSubscriptionQr();
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              S.current.noSubscriptionTitle,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w600, height: 1.2),
            ),
            const SizedBox(height: 10),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: Text(
                S.current.noSubscriptionDesc,
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white.withValues(alpha: 0.72), fontSize: 14.5, height: 1.5),
              ),
            ),
            const SizedBox(height: 24),
            TextButton(
              style: _buttonStyle().copyWith(
                backgroundColor: WidgetStateProperty.resolveWith(
                  (states) => states.contains(WidgetState.hovered)
                      ? AppTheme.accent.withValues(alpha: 0.28)
                      : AppTheme.accent.withValues(alpha: 0.16),
                ),
                padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 24, vertical: 12)),
              ),
              onPressed: _addM3uSource,
              child: Text(S.current.setAddOnline),
            ),
          ],
        ),
      ),
    );
  }

  /// 标题行右侧按钮：紧凑高度，让标题行与分组标题行同高。
  ButtonStyle _headerButtonStyle() {
    return _buttonStyle(compact: true).copyWith(
      minimumSize: const WidgetStatePropertyAll(Size(0, 40)),
      padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 14, vertical: 8)),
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
      textStyle: Theme.of(context).textTheme.labelLarge?.copyWith(
        fontWeight: emphasized ? FontWeight.w600 : FontWeight.w500,
        height: 1,
        leadingDistribution: TextLeadingDistribution.even,
      ),
    ).copyWith(
      backgroundColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.focused) || states.contains(WidgetState.hovered)
            ? AppTheme.accent.withValues(alpha: 0.16)
            : Colors.transparent,
      ),
      shape: const WidgetStatePropertyAll(RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(13)))),
    );
  }

  /// 横屏列数按列表实际可用宽度适配：卡片最小宽度约 232（图标徽标 +
  /// 标题 + 按钮区再窄就挤，按钮可换行兜底），列间距 16。
  /// 小屏（<474）1 列、其余 2 列（最多 2 列，3 列太拥挤）。
  static int _subscriptionColumns(double availableWidth) {
    return ((availableWidth + 16) ~/ 248).clamp(1, 2);
  }

  /// 订阅管理列表展示顺序：直播与影视混排，按添加时间正序
  /// （先添加的在前）。无添加时间的老数据按最旧处理、彼此保持
  /// 原相对顺序（seq 兜底，Dart sort 不稳定也不能乱跳）。
  /// 只影响本页展示：存储顺序、源 tab 顺序与激活逻辑都不动。
  List<({SubScribeModel? live, PluginSubscription? vod})> get _sortedEntries {
    final entries = <({SubScribeModel? live, PluginSubscription? vod, int addedMs, int seq})>[];
    var seq = 0;
    for (final model in _m3uList) {
      final ms = DateTime.tryParse((model.time ?? '').replaceAll('/', '-'))?.millisecondsSinceEpoch ?? 0;
      entries.add((live: model, vod: null, addedMs: ms, seq: seq++));
    }
    for (final sub in _vodSubscriptions) {
      entries.add((live: null, vod: sub, addedMs: sub.addedAt, seq: seq++));
    }
    entries.sort((a, b) {
      final byTime = a.addedMs.compareTo(b.addedMs);
      return byTime != 0 ? byTime : a.seq.compareTo(b.seq);
    });
    return [for (final e in entries) (live: e.live, vod: e.vod)];
  }

  /// 订阅条目列表：竖屏一行一条；横屏按可用宽度 1/2 列（多列时
  /// 等宽、同行等高，卡片紧凑排版）。遥控焦点按几何位置在列间
  /// 左右/上下移动，卡片内按钮即焦点落点，与单列时一致。
  Widget _buildSubscriptionList({required int columns, double rightPadding = 0}) {
    final entries = _sortedEntries;
    final itemCount = entries.length;
    if (columns <= 1) {
      return ListView.separated(
        padding: widget.embedded ? EdgeInsets.only(right: rightPadding) : const EdgeInsets.fromLTRB(16, 16, 16, 16),
        controller: _scrollController,
        itemBuilder: (context, index) => _buildSubscriptionItem(entries[index], compact: false),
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
                      ? _buildSubscriptionItem(entries[row * columns + column], compact: true)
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

  Widget _buildSubscriptionItem(({SubScribeModel? live, PluginSubscription? vod}) entry, {required bool compact}) {
    if (entry.vod != null) {
      return _buildVodCard(entry.vod!, compact: compact);
    }
    final model = entry.live!;
    return FocusCard(
      model: model,
      compact: compact,
      active: PluginStore.activeState.isLiveActive(selected: model.selected == true),
      onDelete: () async {
        _m3uList.remove(model);
        await M3uUtil.saveLocalData(_m3uList);
        await SubscriptionAddUtil.reconcileActiveAfterDelete();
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
        final error = await SubscriptionAddUtil.editSubscriptionLink(model.link ?? '', val);
        if (error != null) AppToast.error(error);
        await _getData();
      },
    );
  }

  /// 刷新一条影视订阅：重新拉取插件列表并更新变更的源。
  /// 刷新中按钮转圈禁用并有加载提示，成功/失败都有结果提示；
  /// 失败只展示友好文案，原始异常只记日志。
  Future<void> _refreshVodSubscription(PluginSubscription subscription) async {
    if (_refreshingUrls.contains(subscription.url)) return;
    setState(() => _refreshingUrls.add(subscription.url));
    AppLoading.show(status: S.current.setRefreshingSubscription);
    try {
      final skipped = await PluginStore.refreshSubscription(subscription.url);
      if (!mounted) return;
      await _getData();
      AppToast.success(
        skipped > 0 ? '${S.current.setSubscriptionRefreshed}，${S.current.cmsSkippedSources(skipped)}' : S.current.setSubscriptionRefreshed,
      );
    } catch (e) {
      LogUtil.v('影视订阅刷新失败: $e');
      if (!mounted) return;
      AppToast.error(e is PluginCallException && e.message.isNotEmpty ? e.message : S.current.setSubscriptionRefreshFailed);
    } finally {
      AppLoading.dismiss();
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
    // 解析器不是影视源，不计入开启数。
    final dataSources = subscription.sources.where((e) => !e.isResolver).toList();
    final enabledCount = dataSources.where((e) => PluginStore.isSourceEnabled(subscription.url, e.id)).length;
    // 只显示创建/更新时间 + 源开启个数，不显示链接；刷新过显示更新时间。
    // 两项分两行展示：一行拼在一起太长，窄卡片放不下会被省略。
    final refreshed = subscription.updatedAt > subscription.addedAt;
    final timeMs = refreshed ? subscription.updatedAt : subscription.addedAt;
    final subtitle = [
      if (timeMs > 0)
        '${refreshed ? S.current.updateTime : S.current.createTime}：${DateUtil.formatDateMs(timeMs, format: DateFormats.yMoDHM)}',
      S.current.setSourcesEnabledCount(enabledCount, dataSources.length),
    ].join('\n');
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
              style: const TextStyle(color: Colors.white54, fontSize: 13, height: 1.5),
              maxLines: 2,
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
                TvFocusEffect(
                  focusRadius: 13,
                  onSelect: refreshing ? null : () => _refreshVodSubscription(subscription),
                  child: TextButton.icon(
                    style: _buttonStyle(compact: compact),
                    onPressed: refreshing ? null : () => _refreshVodSubscription(subscription),
                    icon: refreshing ? const AppLoadingIndicator(size: 16, strokeWidth: 2) : const Icon(Icons.refresh, size: 18),
                    label: Text(S.current.refresh),
                  ),
                ),
                TvFocusEffect(
                  focusRadius: 13,
                  onSelect: () => _showSourceSettings(subscription),
                  child: TextButton(
                    style: _buttonStyle(compact: compact),
                    onPressed: () => _showSourceSettings(subscription),
                    child: Text(S.current.setSourceSettings),
                  ),
                ),
                TvFocusEffect(
                  focusRadius: 13,
                  onSelect: () async {
                    await PluginStore.removeSubscription(subscription.url);
                    await SubscriptionAddUtil.reconcileActiveAfterDelete();
                    await _getData();
                  },
                  child: TextButton(
                    style: _buttonStyle(compact: compact),
                    onPressed: () async {
                      await PluginStore.removeSubscription(subscription.url);
                      await SubscriptionAddUtil.reconcileActiveAfterDelete();
                      await _getData();
                    },
                    child: Text(S.current.delete),
                  ),
                ),
                TvFocusEffect(
                  focusRadius: 13,
                  onSelect: active
                      ? () {}
                      : () async {
                          await PluginStore.activateVod(subscription.url);
                          setState(() {});
                          AppToast.show(S.current.setSwitchedToVodHome);
                        },
                  child: TextButton(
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
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 源设置整行开关的弱化高亮：整行宽 spotlight 淡填充（0.08），
  /// 环圆角跟随行卡 14，不整行红填充。
  DpadHighlight get _sourceRowHighlight => DpadHighlight(
    duration: const Duration(milliseconds: 240),
    curve: Curves.easeOutCubic,
    padding: const EdgeInsets.all(1),
    effects: [
      DpadHighlightSpotlightEffect(color: AppTheme.accent, opacity: 0.08),
      DpadHighlightRingEffect(color: AppTheme.accent, width: 2, borderRadius: 14, pressedScale: 0.98),
    ],
  );

  /// 源设置开关行：自定义行高/间距，不用 SwitchListTile
  /// （其行高在弹窗里会与下一行叠在一起、开关被裁）。
  /// 带插件设置/登录入口时整行不再是一个焦点（外层焦点会排除
  /// 内层按钮焦点，遥控够不着按钮）：入口按钮与开关各自成焦点，
  /// 点行面仍切换开关。
  Widget _sourceSwitchRow({
    required String title,
    String? subtitle,
    IconData? icon,
    required bool value,
    required ValueChanged<bool> onChanged,
    String? pluginFormLabel,
    IconData pluginFormIcon = Icons.tune,
    VoidCallback? onPluginForm,
  }) {
    final titleColumn = Expanded(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 16)),
          if (subtitle != null) ...[
            const SizedBox(height: 3),
            Text(subtitle, style: TextStyle(fontSize: 13, color: Colors.white.withValues(alpha: 0.6))),
          ],
        ],
      ),
    );
    final switchWidget = Switch(
      activeTrackColor: AppTheme.bright,
      activeThumbColor: Colors.white,
      inactiveTrackColor: Colors.white24,
      inactiveThumbColor: Colors.white70,
      trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
      value: value,
      onChanged: onChanged,
    );
    Widget rowContent({required bool withPluginForm}) {
      return Material(
        color: Colors.white.withValues(alpha: 0.04),
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => onChanged(!value),
          hoverColor: AppTheme.accent.withValues(alpha: 0.08),
          child: Container(
            constraints: const BoxConstraints(minHeight: 64),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: Row(
              children: [
                if (icon != null) ...[Icon(icon, size: 24), const SizedBox(width: 14)],
                titleColumn,
                if (withPluginForm) ...[
                  const SizedBox(width: 8),
                  TvFocusEffect(
                    focusRadius: 13,
                    onSelect: onPluginForm,
                    child: TextButton.icon(
                      style: _buttonStyle(compact: true),
                      onPressed: onPluginForm,
                      icon: Icon(pluginFormIcon, size: 18),
                      label: Text(pluginFormLabel ?? ''),
                    ),
                  ),
                  const SizedBox(width: 4),
                  TvFocusEffect(focusRadius: 999, onSelect: () => onChanged(!value), child: switchWidget),
                ] else ...[
                  const SizedBox(width: 12),
                  switchWidget,
                ],
              ],
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 5, 16, 5),
      child: onPluginForm == null
          ? TvFocusEffect(
              focusRadius: 14,
              focusScale: false,
              highlight: _sourceRowHighlight,
              onSelect: () => onChanged(!value),
              child: rowContent(withPluginForm: false),
            )
          : rowContent(withPluginForm: true),
    );
  }

  static String _pluginFormKey(PluginSourceInfo source) => '${source.id}|${source.url}|${source.version}';

  /// 预判哪些源有插件设置/登录入口：设置看 meta.settings；
  /// auth/ui 能力不在 meta 里声明（协议靠执行工厂枚举），为
  /// 判断入口逐个加载全部插件运行时太重（工厂 + 线路探测），
  /// 这里用源码里必需方法名的特征预判入口显隐，点开表单页后
  /// 以运行时 capabilities 为准。只探已缓存到本地的插件文件，
  /// 未缓存的源等 meta 补齐后下次打开再探，不额外发下载请求。
  Future<void> _probePluginFormEntries(List<PluginSourceInfo> sources) async {
    final pending = sources.where((s) => !s.isCms && s.localPath.isNotEmpty && !_pluginFormProbed.contains(_pluginFormKey(s))).toList();
    for (var start = 0; start < pending.length; start += 4) {
      var changed = false;
      await Future.wait([
        for (final source in pending.skip(start).take(4))
          () async {
            final key = _pluginFormKey(source);
            _pluginFormProbed.add(key);
            try {
              final text = await PluginStore.loadPluginSource(source);
              final meta = PluginRuntime.readMeta(text);
              final hasSettings = meta.settings.isNotEmpty;
              final hasAuth =
                  (RegExp(r'\bgetMethods\b').hasMatch(text) && RegExp(r'\bgetProfile\b').hasMatch(text)) ||
                  RegExp(r'\bgetActions\b').hasMatch(text);
              if (hasSettings || hasAuth) {
                _pluginFormEntries[key] = (settings: hasSettings, auth: hasAuth);
                changed = true;
              }
            } catch (e) {
              LogUtil.v('插件设置入口预判失败 ${source.id}: $e');
            }
          }(),
      ]);
      if (changed && mounted) _pluginFormEntriesVersion.value++;
    }
  }

  /// 打开插件设置/登录表单页（入口文案硬编码中英，待补 l10n）。
  Future<void> _openPluginForm(PluginSourceInfo source) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => AdaptiveSubPage(child: PluginFormPage(info: source)),
      ),
    );
    if (mounted) await _getData();
  }

  /// 源设置：逐个开启/关闭订阅里的源；含成人内容时顶部有本订阅独立成人开关。
  Future<void> _showSourceSettings(PluginSubscription subscription) async {
    if (!_openingSourceSettingsUrls.add(subscription.url)) return;
    try {
      // 添加订阅后源信息在后台补齐，点击源设置要等它完成才开弹窗：
      // 先 toast 说明在同步，别让点击看起来没反应、以为程序卡了。
      if (PluginStore.hasPendingSourceMeta(subscriptionUrl: subscription.url)) {
        AppToast.show(S.current.setSyncingSourceInfo);
      }
      await PluginStore.ensureSourceMeta(subscriptionUrl: subscription.url);
    } finally {
      _openingSourceSettingsUrls.remove(subscription.url);
    }
    if (!mounted) return;
    final fresh = PluginStore.loadSubscriptions().where((e) => e.url == subscription.url).firstOrNull ?? subscription;
    // 插件设置/登录入口异步预判，弹窗先开、按钮随后补上，
    // 不让读全部插件 meta 挡住弹窗打开。
    unawaited(_probePluginFormEntries(fresh.sources));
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
                  if (PluginStore.hasMatureContent(fresh))
                    _sourceSwitchRow(
                      icon: Icons.no_adult_content_outlined,
                      title: S.current.setShowAdultSources,
                      subtitle: S.current.setShowAdultSourcesSubtitle,
                      value: PluginStore.showMatureFor(fresh.url),
                      onChanged: (value) async {
                        await PluginStore.setShowMatureFor(fresh.url, value);
                        setSheetState(() {});
                        setState(() {});
                      },
                    ),
                  Flexible(
                    child: ValueListenableBuilder<int>(
                      valueListenable: _pluginFormEntriesVersion,
                      builder: (context, _, _) => ListView.builder(
                        shrinkWrap: true,
                        itemCount: fresh.sources.length,
                        itemBuilder: (context, index) {
                          final source = fresh.sources[index];
                          // 已确认的成人源标题前拼 🔞，不加文字标签；未确认源不拼。
                          final isMature = source.mature && source.matureKnown;
                          // 成人源去掉子标题描述；未确认源在开关关闭时仍保留提示，
                          // 说明它为何暂时不显示。
                          final hiddenUnconfirmed = !PluginStore.showMatureFor(fresh.url) && !source.matureKnown;
                          // 插件声明了设置或有登录/操作能力才显示入口
                          // （预判结果，见 _probePluginFormEntries）。
                          final formEntry = _pluginFormEntries[_pluginFormKey(source)];
                          final zh = Localizations.localeOf(context).languageCode == 'zh';
                          return _sourceSwitchRow(
                            title: isMature ? '🔞 ${source.name}' : source.name,
                            // 解析器在源设置里可见可开关（关掉就不参与解析），
                            // 但不作为影视源出现在首页源列表。
                            subtitle: source.isResolver
                                ? S.current.setResolverPlugin
                                : hiddenUnconfirmed
                                ? S.current.setAdultHiddenTip
                                : null,
                            value: PluginStore.isSourceEnabled(fresh.url, source.id),
                            onChanged: (value) async {
                              await PluginStore.setSourceEnabled(fresh.url, source.id, value);
                              setSheetState(() {});
                              setState(() {});
                            },
                            pluginFormLabel: formEntry == null
                                ? null
                                : formEntry.settings && formEntry.auth
                                ? (zh ? '设置/登录' : 'Settings/Sign In')
                                : formEntry.auth
                                ? (zh ? '登录' : 'Sign In')
                                : (zh ? '设置' : 'Settings'),
                            pluginFormIcon: formEntry != null && formEntry.auth && !formEntry.settings ? Icons.login : Icons.tune,
                            onPluginForm: formEntry == null ? null : () => _openPluginForm(source),
                          );
                        },
                      ),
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
      // 第一个订阅（此前直播/影视都无订阅）自动设为使用中。
      final isFirst = !SubscriptionAddUtil.hasAnySubscription;
      final sub = SubScribeModel(
        time: DateUtil.formatDate(DateTime.now(), format: DateFormats.full),
        link: file.path,
        selected: isFirst,
        local: true,
      );
      _m3uList.add(sub);
      await M3uUtil.saveLocalData(_m3uList);
      if (isFirst) await PluginStore.activateLive();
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
    if (widget.isTV) {
      await PhoneAssistButton.showPhoneAssistQrDialog(context, (text) {
        if (text.isNotEmpty) _pareUrl(text);
      }, tab: PhoneAssistTab.push);
      return;
    }
    final textController = TextEditingController();
    final focusNode = FocusNode();
    Future.delayed(const Duration(milliseconds: 400), () {
      if (focusNode.canRequestFocus) focusNode.requestFocus();
    });
    final res = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      constraints: BoxConstraints(maxWidth: AdaptiveSubPage.sheetMaxWidthFor(MediaQuery.sizeOf(context)) ?? double.infinity),
      showDragHandle: false,
      backgroundColor: SettingPaneStyle.panelColor,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (context) {
        return SingleChildScrollView(
          child: LayoutBuilder(
            builder: (context, _) {
              return Padding(
                padding: EdgeInsets.fromLTRB(20, 18, 20, 20 + MediaQuery.of(context).viewInsets.bottom),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            S.current.addDataSource,
                            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: Colors.white),
                          ),
                        ),
                        PhoneAssistButton(tab: PhoneAssistTab.push, onFill: (text) => Navigator.pop(context, text)),
                        TextButton(
                          style: _buttonStyle().copyWith(
                            minimumSize: const WidgetStatePropertyAll(Size(72, 44)),
                            padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 18, vertical: 10)),
                          ),
                          onPressed: () => Navigator.pop(context, textController.text),
                          child: Text(S.current.dialogConfirm),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    SizedBox(
                      height: 56,
                      child: DpadHighlightTheme(
                        data: DpadHighlight.none,
                        child: TextField(
                          cursorColor: AppTheme.accent,
                          controller: textController,
                          focusNode: focusNode,
                          keyboardType: TextInputType.url,
                          maxLines: 1,
                          textInputAction: TextInputAction.none,
                          onSubmitted: (_) {},
                          style: const TextStyle(color: Colors.white),
                          decoration: InputDecoration(
                            hintText: S.current.addFiledHintText,
                            hintStyle: const TextStyle(color: Colors.white38),
                            filled: true,
                            fillColor: Colors.white.withValues(alpha: 0.06),
                            contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
                            constraints: const BoxConstraints(minHeight: 56),
                            border: OutlineInputBorder(borderSide: BorderSide.none, borderRadius: BorderRadius.circular(13)),
                            enabledBorder: OutlineInputBorder(
                              borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.12)),
                              borderRadius: BorderRadius.circular(13),
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderSide: BorderSide(color: AppTheme.accent, width: 2),
                              borderRadius: BorderRadius.circular(13),
                            ),
                            disabledBorder: OutlineInputBorder(borderSide: BorderSide.none, borderRadius: BorderRadius.circular(13)),
                          ),
                        ),
                      ),
                    ),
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
    final ok = await SubscriptionAddUtil.addOnlineSubscription(res);
    if (ok && mounted) await _getData();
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
          ],
        );
      },
    );
    if (res == null) return;
    _syncData(res);
  }

  Future<void> _syncData(int type) async {
    if (!mounted) return;
    AppLoading.show(status: S.current.setSyncing);
    try {
      final Map<String, dynamic> params;
      if (type == 0) {
        params = await DeviceSyncUtil.syncAllSettings(context);
      } else if (type == 1) {
        params = await DeviceSyncUtil.syncVideoList();
      } else if (type == 2) {
        if (!mounted) return;
        params = await DeviceSyncUtil.syncFont(context);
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
      AppLoading.dismiss();
    }
  }
}

/// TV 无订阅时直接显示的手机协助二维码：扫码打开推送页添加订阅，
/// 添加成功后订阅列表刷新，本组件随空状态一并消失。
/// 服务与手机协助页共用单例，acquire/release 配对。
class _TvSubscriptionQr extends StatefulWidget {
  const _TvSubscriptionQr();

  @override
  State<_TvSubscriptionQr> createState() => _TvSubscriptionQrState();
}

class _TvSubscriptionQrState extends State<_TvSubscriptionQr> {
  String? _address;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final address = await PhoneAssistService.instance.acquire(context);
      if (mounted) setState(() => _address = address);
    });
  }

  @override
  void dispose() {
    PhoneAssistService.instance.release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              S.current.noSubscriptionTitle,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w600, height: 1.2),
            ),
            const SizedBox(height: 18),
            Container(
              decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(16)),
              padding: const EdgeInsets.all(16),
              width: 220,
              child: _address == null ? const SizedBox(height: 190) : PrettyQrView.data(data: '$_address/?tab=push'),
            ),
            const SizedBox(height: 16),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: Text(
                S.current.setPhoneAssistDesc,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 14, height: 1.55, color: Colors.white54),
              ),
            ),
            if (_address != null) ...[
              const SizedBox(height: 8),
              Text(
                '$_address/?tab=push',
                style: const TextStyle(fontSize: 13, color: Colors.white38),
                textAlign: TextAlign.center,
              ),
            ],
          ],
        ),
      ),
    );
  }
}
