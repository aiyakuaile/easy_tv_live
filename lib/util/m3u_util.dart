import 'dart:async';

import 'package:flutter/foundation.dart';

import 'dart:io';

import 'package:easy_tv_live/entity/play_channel_list_model.dart';
import 'package:easy_tv_live/util/date_util.dart';
import 'package:easy_tv_live/util/env_util.dart';
import 'package:easy_tv_live/util/http_util.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sp_util/sp_util.dart';

import '../entity/sub_scribe_model.dart';
import '../generated/l10n.dart';
import '../router_keys.dart';
import '../setting/setting_page.dart';
import 'log_util.dart';
import '../widget/app_toast.dart';

class M3uUtil {
  M3uUtil._();

  static final Map<String, Channel> _serialNumMap = {};

  static Map<String, Channel> get serialNumMap => _serialNumMap;

  static String? currentPlayChannelLink = '';

  // 获取默认的m3u文件
  static Future<PlayChannelListModel?> getDefaultM3uData() async {
    _serialNumMap.clear();
    String m3uData = '';
    final models = await getLocalData();
    if (models.isNotEmpty) {
      final defaultModel = models.firstWhere((element) => element.selected == true, orElse: () => models.first);
      currentPlayChannelLink = defaultModel.link;
      if (defaultModel.local == true) {
        File m3uFile = File(defaultModel.link!);
        final isExit = await m3uFile.exists();
        LogUtil.v('本地数据是否存在${defaultModel.link}::::::$isExit');
        if (isExit) {
          m3uData = await m3uFile.readAsString();
          await SpUtil.putString('m3u_cache', m3uData);
        } else {
          AppToast.show(S.current.noFile);
          return null;
        }
      } else {
        final newRes = await HttpUtil().getRequest(
          defaultModel.link == 'default' ? EnvUtil.videoDefaultChannelHost() : defaultModel.link!,
          isShowLoading: false,
        );
        if (newRes != null) {
          LogUtil.v('已获取新数据::::::');
          m3uData = newRes;
          await SpUtil.putString('m3u_cache', m3uData);
        } else {
          final oldRes = SpUtil.getString('m3u_cache', defValue: '');
          if (oldRes != '') {
            LogUtil.v('已获取到历史保存的数据::::::');
            m3uData = oldRes!;
          }
        }
      }
      if (m3uData.isEmpty) {
        return null;
      }
    } else {
      m3uData = await _fetchData();
      final defaultModel = SubScribeModel(
        time: DateUtil.formatDate(DateTime.now(), format: DateFormats.full),
        link: 'default',
        selected: true,
      );
      await saveLocalData([defaultModel]);
      currentPlayChannelLink = defaultModel.link;
    }
    String ua = '';
    if (currentPlayChannelLink!.startsWith('http')) {
      Uri.parse(currentPlayChannelLink!).queryParameters.forEach((key, value) {
        if (key == 'ua') {
          ua = value;
        }
      });
    }
    final channelModels = await _parseM3u(m3uData, ua);
    if (channelModels.playList!.isNotEmpty) {
      int index = 1;
      for (int i = 0; i < channelModels.playList!.length; i++) {
        final playModel = channelModels.playList![i];
        if (playModel.channel?.isNotEmpty ?? false) {
          for (int j = 0; j < playModel.channel!.length; j++) {
            final channel = playModel.channel![j];
            channel.serialNum = index;
            channel.groupIndex = i;
            channel.channelIndex = j;
            _serialNumMap[index.toString()] = channel;
            index += 1;
          }
        }
      }
    }
    return channelModels;
  }

  static Future<bool> isChangeChannelLink() async {
    final models = await getLocalData();
    if (models.isEmpty) return currentPlayChannelLink != null && currentPlayChannelLink!.isNotEmpty;
    final defaultModel = models.firstWhere((element) => element.selected == true, orElse: () => models.first);
    return currentPlayChannelLink != defaultModel.link;
  }

  // 获取本地m3u数据
  static Future<List<SubScribeModel>> getLocalData() async {
    return SpUtil.getObjList('local_m3u', (v) => SubScribeModel.fromJson(v), defValue: <SubScribeModel>[])!;
  }

  // 保存本地m3u数据
  static Future<bool> saveLocalData(List<SubScribeModel> models) async {
    final res = await SpUtil.putObjectList('local_m3u', models.map((e) => e.toJson()).toList());
    return res ?? false;
  }

  static Future<String> _fetchData() async {
    final defaultM3u = EnvUtil.videoDefaultChannelHost();
    final res = await HttpUtil().getRequest(defaultM3u, isShowLoading: false);
    if (res == null) {
      AppToast.show(S.current.getDefaultError);
      return '';
    } else {
      return res;
    }
  }

  static bool isLiveLink(String link) {
    final tLink = link.toLowerCase();
    if (tLink.startsWith('http') || tLink.startsWith('r') || tLink.startsWith('p') || tLink.startsWith('s') || tLink.startsWith('w')) {
      return true;
    }
    return false;
  }

  /// 解析 m3u/txt 播放列表。纯函数（不依赖 UI），大列表在 isolate 里跑，
  /// 避免解析几千个频道时卡住电视界面。分组/频道用 Map 索引，O(n) 完成，
  /// 合并同名频道多线路的语义与旧版一致。
  static PlayChannelListModel parsePlaylist(String m3u, String ua, String defaultGroup) {
    final lines = m3u.split('\n');
    final playListModel = PlayChannelListModel(type: PlayListType.txt, playList: [], uaHint: ua);
    final groupMap = <String, PlayModel>{};
    final channelMap = <String, Channel>{};

    PlayModel groupOf(String name) {
      return groupMap.putIfAbsent(name, () {
        final model = PlayModel(group: name, channel: []);
        playListModel.playList!.add(model);
        return model;
      });
    }

    // 订阅源常把公告塞进频道列表（如“请更新最新版”“感谢支持”），直接过滤
    bool isNoticeChannel(String title) => title.contains('更新') || title.contains('支持');

    Channel channelOf(String group, String title, {String id = '', String logo = ''}) {
      return channelMap.putIfAbsent('$group\u0000$title', () {
        final model = Channel(id: id, logo: logo, title: title, urls: []);
        groupOf(group).channel!.add(model);
        return model;
      });
    }

    void addUrls(Channel channel, String link) {
      if (link.contains('#')) {
        channel.urls!.addAll(link.split('#'));
      } else {
        channel.urls!.add(link);
      }
    }

    String paramValue(List<String> params, String key) {
      for (final param in params) {
        if (param.startsWith(key)) return param.split('=').last;
      }
      return '';
    }

    if (m3u.startsWith('#EXTM3U') || m3u.startsWith('#EXTINF')) {
      playListModel.type = PlayListType.m3u;
      var tempGroupTitle = '';
      var tempChannelName = '';
      for (var i = 0; i < lines.length - 1; i++) {
        var line = lines[i];
        if (line.startsWith('#EXTM3U')) {
          final params = line.replaceAll('"', '').split(' ');
          final tvgUrl = paramValue(params, 'x-tvg-url');
          if (tvgUrl.isNotEmpty) {
            playListModel.epgUrl = tvgUrl;
          }
        } else if (line.startsWith('#EXTINF:')) {
          if (line.startsWith('#EXTINF:-1,')) {
            line = line.replaceFirst('#EXTINF:-1,', '#EXTINF:-1 ');
          }
          final lineList = line.split(',');
          final params = lineList.first.replaceAll('"', '').split(' ');
          var groupTitle = paramValue(params, 'group-title=');
          if (groupTitle.isEmpty) groupTitle = defaultGroup;
          final tvgLogo = paramValue(params, 'tvg-logo=');
          var tvgId = paramValue(params, 'tvg-name=');
          if (tvgId.isEmpty) tvgId = paramValue(params, 'tvg-id=');
          tempGroupTitle = groupTitle;
          tempChannelName = lineList.last;
          if (isNoticeChannel(tempChannelName) || isNoticeChannel(tempGroupTitle)) {
            // 公告频道/公告分组整条跳过，含其后的链接行
            tempChannelName = '';
            continue;
          }
          final channel = channelOf(tempGroupTitle, tempChannelName, id: tvgId, logo: tvgLogo);
          final lineNext = lines[i + 1];
          if (isLiveLink(lineNext)) {
            addUrls(channel, lineNext);
            i += 1;
          } else if (i + 2 < lines.length && isLiveLink(lines[i + 2])) {
            addUrls(channel, lines[i + 2]);
            i += 2;
          }
        } else if (isLiveLink(line)) {
          final channel = channelMap['$tempGroupTitle\u0000$tempChannelName'];
          channel?.urls?.add(line);
        } else if (line.startsWith('#UA-Hint')) {
          if (ua.isEmpty) {
            playListModel.uaHint = line.split(' ').firstWhere((item) => item.contains('/'), orElse: () => '');
          }
        }
      }
    } else {
      var tempGroup = defaultGroup;
      var tempGroupIsNotice = false;
      for (var i = 0; i < lines.length - 1; i++) {
        final lineList = lines[i].split(',');
        if (lineList.length < 2) continue;
        final groupTitle = lineList[0];
        final channelLink = lineList[1];
        if (isLiveLink(channelLink)) {
          if (tempGroupIsNotice || isNoticeChannel(groupTitle)) continue;
          addUrls(channelOf(tempGroup, groupTitle, id: groupTitle), channelLink);
        } else {
          tempGroup = groupTitle == '' ? '$defaultGroup${i + 1}' : groupTitle;
          tempGroupIsNotice = isNoticeChannel(tempGroup);
          if (!tempGroupIsNotice) groupOf(tempGroup);
        }
      }
    }
    // 过滤公告后可能留下空分组，一并去掉
    playListModel.playList!.removeWhere((group) => group.channel == null || group.channel!.isEmpty);
    return playListModel;
  }

  static Future<PlayChannelListModel> _parseM3u(String m3u, String ua) async {
    final defaultGroup = S.current.defaultText;
    // 大列表丢到 isolate 解析，界面不卡
    final playListModel = m3u.length > 200000
        ? await compute(_parsePlaylistIsolate, (m3u, ua, defaultGroup))
        : parsePlaylist(m3u, ua, defaultGroup);
    if (playListModel.playList!.isEmpty) {
      AppToast.error(S.current.parseError);
    }
    if (playListModel.uaHint!.isNotEmpty) AppToast.show('User-Agent=${playListModel.uaHint}');
    return playListModel;
  }

  /// 打开通用设置页（TV/桌面/平板直播入口与移动端、影视端同一页）。
  static Future<bool?> openAddSource(BuildContext context) async {
    return Navigator.push<bool>(
      context,
      PageRouteBuilder(
        settings: const RouteSettings(name: RouterKeys.setting),
        pageBuilder: (context, animation, secondaryAnimation) {
          return const SettingPage();
        },
        transitionsBuilder: (context, animation, secondaryAnimation, child) {
          var begin = const Offset(0.0, -1.0);
          var end = Offset.zero;
          var curve = Curves.ease;

          var tween = Tween(begin: begin, end: end).chain(CurveTween(curve: curve));

          return SlideTransition(position: animation.drive(tween), child: child);
        },
      ),
    );
  }
}

PlayChannelListModel _parsePlaylistIsolate((String, String, String) args) {
  return M3uUtil.parsePlaylist(args.$1, args.$2, args.$3);
}
