import 'dart:convert';

import 'dart:io';

import 'package:easy_tv_live/entity/remote_model.dart';
import 'package:easy_tv_live/plugin/plugin_store.dart';
import 'package:easy_tv_live/provider/theme_provider.dart';
import 'package:easy_tv_live/util/log_util.dart';
import 'package:easy_tv_live/util/m3u_util.dart';
import 'package:easy_tv_live/util/env_util.dart';
import 'package:easy_tv_live/util/font_util.dart';
import 'package:easy_tv_live/util/github_proxy.dart';
import 'package:easy_tv_live/util/subscription_add_util.dart';
import 'package:material_ui/material_ui.dart';
import 'package:network_info_plus/network_info_plus.dart';
import 'package:provider/provider.dart';
import 'package:sp_util/sp_util.dart';

import '../generated/l10n.dart';
import 'http_util.dart';
import '../widget/app_loading.dart';
import '../widget/app_toast.dart';

class RemoteUtil {
  RemoteUtil._();

  static bool _autoFetching = false;

  /// 首页自动拉取：直播/影视首页都挂，一天只拉一次（本地日期），
  /// 切首页/重启同日不重复；没设远程地址不占当天名额。
  /// 自动拉取静默进行，不弹提示；手动应用/手机推送走
  /// [getRemoteData] 的 force 路径，不受当天名额限制。
  static Future<void> autoFetchOnHome(BuildContext context) async {
    if (_autoFetching) return;
    if (!context.read<ThemeProvider>().isOpenRemoteControl) return;
    final now = DateTime.now();
    final today = '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
    if (SpUtil.getString('lastAutoRemoteFetchDate', defValue: '') == today) return;
    _autoFetching = true;
    try {
      await SpUtil.putString('lastAutoRemoteFetchDate', today);
      if (!context.mounted) return;
      await getRemoteData(context, silent: true);
    } finally {
      _autoFetching = false;
    }
  }

  /// 拉取并应用远程配置。返回 true 表示已应用或 dtaId 未变无需应用。
  /// [force] 手动应用/手机推送时为 true：忽略 dtaId 未变，强制重应用。
  /// [silent] 自动拉取时为 true：失败只记日志，不弹提示。
  static Future<bool> getRemoteData(BuildContext context, {bool force = false, bool silent = false}) async {
    final themeProvider = context.read<ThemeProvider>();
    if (!themeProvider.isOpenRemoteControl) {
      LogUtil.v('未开启远程配置::::::');
      AppLoading.dismiss();
      return false;
    }
    LogUtil.v('请求远程配置项::::::');
    try {
      // 加时间戳绕 CDN/Gist Raw 缓存：手动应用必须拿到最新配置，
      // 否则可能应用到旧版 JSON（订阅没更新还报成功）。
      final link = themeProvider.remoteControlLink!;
      final bust = '${link.contains('?') ? '&' : '?'}_t=${DateTime.now().millisecondsSinceEpoch}';
      final res = await HttpUtil().getRequest('$link$bust', isShowLoading: false);
      Map<String, dynamic>? resJson;
      if (res is Map<String, dynamic>) {
        resJson = res;
      } else if (res is String) {
        final decoded = json.decode(res);
        if (decoded is Map<String, dynamic>) resJson = decoded;
      }
      if (resJson == null) {
        LogUtil.v('远程配置不是 JSON 对象::::::');
        if (!silent) AppToast.show(S.current.remoteConfigParseError);
        return false;
      }
      // 先整份校验解析（version/dtaId 不对直接抛错不应用），
      // 再统一写入，dtaId 最后落盘：中途失败下次还会重试。
      final model = RemoteModel.fromJson(resJson);
      final oldDtaId = SpUtil.getInt('remoteDtaId', defValue: -1);
      if (!force && model.dtaId == oldDtaId) {
        LogUtil.v('远程配置dtaId未变更，本次使用本地设置::::::');
        return true;
      }
      LogUtil.v('开始应用远程配置项::::::');
      await _applyRemoteModel(themeProvider, model);
      await SpUtil.putInt('remoteDtaId', model.dtaId);
      return true;
    } on FormatException catch (e) {
      // 非 JSON、version 不是 3、dtaId 不对：整份不应用。
      LogUtil.v('远程配置无法解析::::::$e');
      if (!silent) AppToast.show(S.current.remoteConfigParseError);
      return false;
    } catch (e) {
      LogUtil.v('请求远程配置项失败::::::$e');
      if (!silent) AppToast.error(S.current.vodLoadFailedRetry);
      return false;
    } finally {
      AppLoading.dismiss();
    }
  }

  /// 应用一份已校验的配置：数据代理 + 外观 + 订阅全量替换。
  /// 代理先落，订阅添加随即走新代理。
  /// 单条订阅识别失败记日志跳过，不拖垮整份；其余写入失败抛错，
  /// dtaId 不落盘，下次重试（已加的订阅重试时按已存在跳过）。
  static Future<void> _applyRemoteModel(ThemeProvider theme, RemoteModel model) async {
    if (model.dataProxy != null) {
      theme.setDataProxyMode(model.dataProxy == 'off' ? DataProxyMode.off : DataProxyMode.auto);
    }
    if (model.themeColor != null) theme.setThemeColor(model.themeColor!);
    if (model.fontScale != null) theme.setTextScale(model.fontScale!);
    final font = model.font;
    if (font != null) {
      if (font.key == 'system') {
        theme.setFontFamily('system', '', font.name);
      } else {
        final fontUrl = '${EnvUtil.fontLink()}/fonts/${font.key}.${font.type}';
        // 下载失败也先落盘：下次启动构造时还会重试加载，
        // 期间回落系统字体渲染，不拖垮整份配置。
        final ok = await FontUtil().loadFont(fontUrl, font.key);
        if (!ok) LogUtil.v('远程配置字体下载失败，启动时重试: $fontUrl');
        theme.setFontFamily(font.key, fontUrl, font.name);
      }
    }
    ({String link, bool isVod})? firstAdded;

    final subscriptions = model.subscriptions;
    if (subscriptions != null) {
      // 完全按远程来：先清全部订阅（直播+影视，手动的也清），
      // 再逐条识别添加，清单顺序即订阅顺序。
      await M3uUtil.saveLocalData([]);
      await PluginStore.saveSubscriptions([]);
      await SpUtil.remove('m3u_cache');
      for (final link in subscriptions) {
        try {
          final result = await SubscriptionAddUtil.addOnlineSubscriptionQuiet(link);
          switch (result.outcome) {
            case SubscriptionAddOutcome.addedLive:
              firstAdded ??= (link: link, isVod: false);
            case SubscriptionAddOutcome.addedVod:
              firstAdded ??= (link: link, isVod: true);
            case SubscriptionAddOutcome.exists:
              LogUtil.v('远程配置订阅已存在，跳过: $link');
            case SubscriptionAddOutcome.invalid:
              LogUtil.v('远程配置订阅不是 http 链接，跳过: $link');
          }
        } catch (e) {
          LogUtil.v('远程配置订阅添加失败，跳过: $link $e');
        }
      }
      // 完全按远程来：激活清单顺序第一个成功添加的订阅，
      // 由它决定首页；清单为空或全部添加失败则回空首页。
      if (firstAdded != null) {
        if (firstAdded.isVod) {
          await PluginStore.activateVod(firstAdded.link);
        } else {
          await _selectLive(firstAdded.link);
          await PluginStore.activateLive();
        }
      } else {
        await SubscriptionAddUtil.reconcileActiveAfterDelete();
      }
      LogUtil.v(
        '远程配置订阅同步完成::::::远程${subscriptions.length}条，本地直播${(await M3uUtil.getLocalData()).length}条，影视${PluginStore.loadSubscriptions().length}条',
      );
      // 通知订阅管理页（keep-alive）重读列表，手动订阅已清掉要立刻反映。
      PluginStore.subscriptionsVersion.value++;
      PluginStore.activeNotifier.value++;
    }
  }

  static Future<void> _selectLive(String link) async {
    final live = await M3uUtil.getLocalData();
    var changed = false;
    for (final model in live) {
      final selected = model.link == link;
      if (model.selected != selected) {
        model.selected = selected;
        changed = true;
      }
    }
    if (changed) {
      await M3uUtil.saveLocalData(live);
      await SpUtil.remove('m3u_cache');
    }
  }

  static Future<String?> getCurrentIP() async {
    String? currentIP = '';
    try {
      currentIP = await NetworkInfo().getWifiIP();
    } catch (e) {
      LogUtil.v(e.toString());
    }
    if (currentIP == null || currentIP == '') {
      try {
        for (var interface in await NetworkInterface.list()) {
          for (var addr in interface.addresses) {
            LogUtil.v('Name: ${interface.name}  IP Address: ${addr.address}  IPV4: ${InternetAddress.anyIPv4}');
            if (addr.type == InternetAddressType.IPv4 && addr.address.startsWith('192')) {
              currentIP = addr.address;
            }
          }
        }
      } catch (e) {
        LogUtil.v(e.toString());
      }
    }
    return currentIP;
  }
}
