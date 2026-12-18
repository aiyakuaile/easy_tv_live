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
import '../util/env_util.dart';

class SubScribePage extends StatefulWidget {
  final bool isTV;
  final String? remoteIp;

  const SubScribePage({super.key, this.isTV = false, this.remoteIp});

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
      EasyLoading.showToast('设备已连接');
    } else {
      setState(() {
        _remoteIP = null;
      });
      EasyLoading.showToast('连接失败');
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
                onPressed: () {
                  Navigator.of(context).pop(false);
                },
                child: Text(S.current.dialogCancel),
              ),
              TextButton(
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
      EasyLoading.showToast('无法获取本机IP');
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
        EasyLoading.showError(S.current.tvParsePushError);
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
    EasyLoading.showToast('连接已断开');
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
        leading: widget.isTV ? const SizedBox.shrink() : null,
        actions: [
          TextButton(onPressed: _addLocalM3u, child: Text('本地添加')),
          TextButton(onPressed: _addM3uSource, child: Text('网络添加')),
        ],
      ),
      body: Column(
        children: [
          if ((Platform.isAndroid || Platform.isIOS) && !widget.isTV && _remoteIP != null)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              color: Colors.green.withValues(alpha: 0.3),
              child: Row(
                children: [
                  const Text('设备连接成功，可以同步啦！'),
                  const Spacer(),
                  TextButton(onPressed: _showSyncBottomSheet, child: const Text('立即同步')),
                ],
              ),
            ),
          Flexible(
            child: Row(
              children: [
                SizedBox(
                  width: widget.isTV ? MediaQuery.of(context).size.width * 0.3 : MediaQuery.of(context).size.width,
                  child: ListView.separated(
                    padding: const EdgeInsets.all(12),
                    controller: _scrollController,
                    itemBuilder: (context, index) {
                      if (index >= _m3uList.length) {
                        return _buildVodCard(_vodSubscriptions[index - _m3uList.length]);
                      }
                      final model = _m3uList[index];
                      return Builder(
                        builder: (context) {
                          return FocusCard(
                            model: model,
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
                        },
                      );
                    },
                    separatorBuilder: (context, index) {
                      return const SizedBox(height: 10);
                    },
                    itemCount: _m3uList.length + _vodSubscriptions.length,
                  ),
                ),
                if (widget.isTV || !EnvUtil.isMobile) const VerticalDivider(),
                if ((widget.isTV || !EnvUtil.isMobile) && (_remoteIP == null || _remoteIP == ''))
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
                if (widget.isTV && (_remoteIP != null && _remoteIP != ''))
                  Expanded(
                    child: ListView(
                      children: [
                        const Text('设备连接成功\n您可以同步下列数据到移动端：'),
                        const SizedBox(height: 12),
                        ListTile(
                          title: const Text('同步所有设置'),
                          onTap: () {
                            _syncData(0);
                          },
                        ),
                        ListTile(
                          title: const Text('同步订阅源'),
                          onTap: () {
                            _syncData(1);
                          },
                        ),
                        ListTile(
                          title: const Text('同步字体设置'),
                          onTap: () {
                            _syncData(2);
                          },
                        ),
                        ListTile(
                          title: const Text('同步美化设置'),
                          onTap: () {
                            _syncData(3);
                          },
                        ),
                      ],
                    ),
                  ),
              ],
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

  /// 影视订阅卡片：和直播订阅同一个列表，带「影视」标签区分。
  /// 点「启用」激活为首页，点「源设置」逐个开关里面的源。
  Widget _buildVodCard(PluginSubscription subscription) {
    final active = PluginStore.activeState.isVodActive(subscription.url);
    final enabledCount = subscription.sources.where((e) => PluginStore.isSourceEnabled(subscription.url, e.id)).length;
    return Container(
      padding: const EdgeInsets.only(top: 20, left: 20, right: 10, bottom: 12),
      decoration: BoxDecoration(
        color: active ? AppTheme.bright.withValues(alpha: 0.5) : const Color(0xFF2B2D30),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                margin: const EdgeInsets.only(right: 10),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
                decoration: BoxDecoration(color: AppTheme.bright, borderRadius: BorderRadius.circular(4)),
                child: const Text('影视', style: TextStyle(color: Colors.white, fontSize: 12)),
              ),
              Expanded(
                child: Text(subscription.name, style: const TextStyle(fontSize: 20), overflow: TextOverflow.ellipsis),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            '$enabledCount/${subscription.sources.length} 个源开启 · ${subscription.url}',
            style: TextStyle(color: Colors.white.withValues(alpha: 0.5), fontSize: 14),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 12),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Spacer(),
              TextButton(onPressed: () => _showSourceSettings(subscription), child: const Text('源设置')),
              TextButton(
                onPressed: () async {
                  await PluginStore.removeSubscription(subscription.url);
                  await _getData();
                },
                child: Text(S.current.delete),
              ),
              TextButton(
                onPressed: active
                    ? () {}
                    : () async {
                        await PluginStore.activateVod(subscription.url);
                        setState(() {});
                        EasyLoading.showToast('已切换到影视首页');
                      },
                child: Text(active ? S.current.inUse : S.current.setDefault),
              ),
            ],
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
                    title: Text('${fresh.name} · 源设置'),
                    centerTitle: true,
                    automaticallyImplyLeading: false,
                  ),
                  Flexible(
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: fresh.sources.length,
                      itemBuilder: (context, index) {
                        final source = fresh.sources[index];
                        final hiddenByMature = !PluginStore.showMature && (source.mature || !source.matureKnown);
                        return SwitchListTile(
                          title: Row(
                            children: [
                              Expanded(child: Text(source.name, overflow: TextOverflow.ellipsis)),
                              // 成人徽标是警示语义色，保留红不跟随主题。
                              if (source.mature)
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                  decoration: BoxDecoration(color: Colors.redAccent, borderRadius: BorderRadius.circular(4)),
                                  child: const Text('成人', style: TextStyle(color: Colors.white, fontSize: 11)),
                                ),
                            ],
                          ),
                          subtitle: hiddenByMature ? const Text('成人内容开关关闭时不显示') : null,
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
        EasyLoading.showToast(S.current.addRepeat);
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
      EasyLoading.show(status: '正在识别订阅');
      final isVod = await PluginStore.tryAddVodSubscription(res);
      EasyLoading.dismiss();
      if (isVod) {
        EasyLoading.showSuccess('已添加影视订阅');
        await _getData();
        return;
      }
    }
    final hasIndex = _m3uList.indexWhere((element) => element.link == res);
    LogUtil.v('添加:hasIndex:::：$hasIndex');
    if (hasIndex != -1) {
      EasyLoading.showToast(S.current.addRepeat);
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
      EasyLoading.showToast(S.current.addNoHttpLink);
    }
  }

  Future<void> _showSyncBottomSheet() async {
    final res = await showModalBottomSheet<int>(
      context: context,
      builder: (context) {
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: Text('数据同步', style: TextStyle(fontSize: 15)),
            ),
            const Divider(thickness: 1, height: 1),
            ListTile(
              title: const Text('同步所有设置'),
              onTap: () {
                Navigator.pop(context, 0);
              },
            ),
            ListTile(
              title: const Text('同步订阅源'),
              onTap: () {
                Navigator.pop(context, 1);
              },
            ),
            ListTile(
              title: const Text('同步字体设置'),
              onTap: () {
                Navigator.pop(context, 2);
              },
            ),
            ListTile(
              title: const Text('同步美化设置'),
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
    EasyLoading.show(status: '开始同步');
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
      EasyLoading.showSuccess('同步成功');
    } else {
      EasyLoading.showToast('同步失败');
    }
  }
}
