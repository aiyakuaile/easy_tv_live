import 'dart:convert';

import 'dart:io';

import 'package:easy_tv_live/entity/remote_model.dart';
import 'package:easy_tv_live/provider/theme_provider.dart';
import 'package:easy_tv_live/util/log_util.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_easyloading_plus/flutter_easyloading_plus.dart';
import 'package:network_info_plus/network_info_plus.dart';
import 'package:provider/provider.dart';
import 'package:sp_util/sp_util.dart';

import '../generated/l10n.dart';
import 'http_util.dart';
import '../widget/app_toast.dart';

class RemoteUtil {
  RemoteUtil._();
  static Future<bool> getRemoteData(BuildContext context, [bool isShowLoading = true]) async {
    final themeProvider = context.read<ThemeProvider>();
    final isOpenRemoteControl = themeProvider.isOpenRemoteControl;
    if (!isOpenRemoteControl) {
      LogUtil.v('未开启远程配置::::::');
      EasyLoading.dismiss();
      return false;
    }
    LogUtil.v('请求远程配置项::::::');
    try {
      final res = await HttpUtil().getRequest(themeProvider.remoteControlLink!, isShowLoading: isShowLoading);
      Map<String, dynamic>? resJson;
      if (res is Map<String, dynamic>) {
        resJson = res;
      } else if (res is String) {
        resJson = json.decode(res) as Map<String, dynamic>?;
      }
      if (resJson == null) {
        AppToast.show(S.current.remoteConfigParseError);
        return false;
      }
      final oldDtaId = SpUtil.getInt('remoteDtaId', defValue: -1);
      if (resJson['dtaId'] != oldDtaId) {
        LogUtil.v('开始应用远程配置项::::::');
        final remoteModel = RemoteModel.fromJson(resJson);
        await themeProvider.setRemoteData(remoteModel);
      } else {
        LogUtil.v('远程配置dtaId未变更，本次使用本地设置::::::');
      }
      return true;
    } catch (e) {
      // 错误链接返回 HTML/非 JSON 时 json.decode 抛 FormatException，
      // 字段类型不对时 fromJson 抛 TypeError（Error 不是 Exception）：
      // 都在这里兜住给友好提示，finally 关 loading，不再卡住转圈。
      LogUtil.v('请求远程配置项失败::::::$e');
      AppToast.error(S.current.vodLoadFailedRetry);
      return false;
    } finally {
      EasyLoading.dismiss();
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
