// DO NOT EDIT. This is code generated via package:intl/generate_localized.dart
// This is a library that provides messages for a zh_CN locale. All the
// messages from the main program should be duplicated here with the same
// function name.

// Ignore issues from commonly used lints in this file.
// ignore_for_file:unnecessary_brace_in_string_interps, unnecessary_new
// ignore_for_file:prefer_single_quotes,comment_references, directives_ordering
// ignore_for_file:annotate_overrides,prefer_generic_function_type_aliases
// ignore_for_file:unused_import, file_names, avoid_escaping_inner_quotes
// ignore_for_file:unnecessary_string_interpolations, unnecessary_string_escapes

import 'package:intl/intl.dart';
import 'package:intl/message_lookup_by_library.dart';

final messages = new MessageLookup();

typedef String MessageIfAbsent(String messageStr, List<dynamic> args);

class MessageLookup extends MessageLookupByLibrary {
  String get localeName => 'zh_CN';

  static String m0(source) => "添加${source}";
  static String m1(error) => "AES 解密失败：${error}";
  static String m2(error) => "AES 加密失败：${error}";
  static String m3(received, total) => "下载中断 ${received}/${total}";
  static String m4(method) => "宿主不支持 ${method}";
  static String m5(index) => "线路 ${index}";
  static String m6(line, channel) => "线路 ${line} 播放：${channel}";
  static String m7(code) => "服务器响应异常（${code}）";
  static String m8(error) => "网络请求失败：${error}";
  static String m9(version) => "新版本 v${version}";
  static String m10(channel) => "${channel} 无法播放，请切换其他频道";
  static String m11(error) => "插件执行失败：${error}";
  static String m12(error) => "插件初始化失败：${error}";
  static String m13(error) => "插件加载失败：${error}";
  static String m14(address) => "推送地址：${address}";
  static String m15(route) => "线路 ${route} 返回内容无效";
  static String m16(code) => "相机不可用：${code}\n请检查相机权限后重试";
  static String m17(status) => "jsDelivr ${status}，自动模式下用于版本、字体等小文件";
  static String m18(name) => "${name} · 源设置";
  static String m19(enabled, total, url) => "${enabled}/${total} 个源开启 · ${url}";
  static String m20(name) => "主题色 ${name}";
  static String m21(channel) => "开始播放：${channel}";
  static String m22(line) => "正在切换到线路 ${line}…";
  static String m23(algorithm) => "不支持的摘要算法 ${algorithm}";
  static String m24(percent) => "亮度 ${percent}%";
  static String m25(time) => "继续播放 · ${time}";
  static String m26(name) => "继续播放 ${name}";
  static String m27(name, time) => "继续播放 ${name} · ${time}";
  static String m28(percent) => "下载中…${percent}%";
  static String m29(minutes) => "${minutes} 分钟";
  static String m30(number) => "无第 ${number} 集";
  static String m31(label) => "第 ${label} 集";
  static String m32(number) => "第 ${number} 集未解锁";
  static String m33(count) => "选集 · 共 ${count} 集";
  static String m34(speed) => "${speed}x 快进中";
  static String m35(seconds) => "${seconds} 秒后播放下一集";
  static String m36(count) => "没有可播放的地址（解析返回 ${count} 条流）";
  static String m37(name) => "播放 ${name}";
  static String m38(kernel, error, info) => "播放失败（${kernel}内核）：${error}\n${info}";
  static String m39(error) => "播放失败：${error}";
  static String m40(score) => "${score}分";
  static String m41(error) => "搜索失败：${error}";
  static String m42(count, query) => "在 ${count} 个源里都没有找到「${query}」";
  static String m43(query, done, total) => "正在各源搜索「${query}」… 已完成 ${done}/${total} 个源";
  static String m44(season) => "第 ${season} 季";
  static String m45(sign, seconds, time) => "${sign}${seconds} 秒 · ${time}";
  static String m46(error) => "源加载失败：${error}";
  static String m47(format, scene, host, upstream) => "格式 ${format} · ${scene} · ${host}${upstream}";
  static String m48(count) => "全 ${count} 集";
  static String m49(count) => "更新至 ${count} 集";
  static String m50(status) => " · 上游HTTP ${status}";
  static String m51(percent) => "音量 ${percent}%";
  static String m52(time) => "看到 ${time}";

  final messages = _notInlinedMessages(_notInlinedMessages);
  static Map<String, Function> _notInlinedMessages(_) => <String, Function>{
    "actor": MessageLookupByLibrary.simpleMessage("演员"),
    "addDataSource": MessageLookupByLibrary.simpleMessage("添加订阅"),
    "addFiledHintText": MessageLookupByLibrary.simpleMessage("请输入或粘贴订阅链接"),
    "addNoHttpLink": MessageLookupByLibrary.simpleMessage("请输入 http/https 链接"),
    "addRepeat": MessageLookupByLibrary.simpleMessage("该订阅已添加"),
    "addSourceHeading": m0,
    "aesDecryptFailed": m1,
    "aesEncryptFailed": m2,
    "allRoutesUnavailable": MessageLookupByLibrary.simpleMessage("所有线路均不可用"),
    "appName": MessageLookupByLibrary.simpleMessage("极简TV"),
    "checkUpdate": MessageLookupByLibrary.simpleMessage("检查更新"),
    "createTime": MessageLookupByLibrary.simpleMessage("创建时间"),
    "dataSourceContent": MessageLookupByLibrary.simpleMessage("确定添加此订阅吗？"),
    "defaultText": MessageLookupByLibrary.simpleMessage("默认"),
    "delete": MessageLookupByLibrary.simpleMessage("删除"),
    "dialogCancel": MessageLookupByLibrary.simpleMessage("取消"),
    "dialogConfirm": MessageLookupByLibrary.simpleMessage("确定"),
    "dialogDeleteContent": MessageLookupByLibrary.simpleMessage("确定删除此订阅吗？"),
    "dialogTitle": MessageLookupByLibrary.simpleMessage("提示"),
    "directConnection": MessageLookupByLibrary.simpleMessage("直连"),
    "director": MessageLookupByLibrary.simpleMessage("导演"),
    "downloadFailedCheckNetwork": MessageLookupByLibrary.simpleMessage("下载失败，请检查网络或数据代理设置"),
    "downloadInterrupted": m3,
    "edit": MessageLookupByLibrary.simpleMessage("编辑"),
    "enterSubscriptionUrl": MessageLookupByLibrary.simpleMessage("请输入 http/https 订阅地址"),
    "findNewVersion": MessageLookupByLibrary.simpleMessage("发现新版本"),
    "firstChannel": MessageLookupByLibrary.simpleMessage("已是第一个频道"),
    "firstProgram": MessageLookupByLibrary.simpleMessage("已是第一个节目"),
    "fullScreen": MessageLookupByLibrary.simpleMessage("全屏"),
    "getDefaultError": MessageLookupByLibrary.simpleMessage("获取默认订阅失败"),
    "homePage": MessageLookupByLibrary.simpleMessage("主页"),
    "hostMethodUnsupported": m4,
    "inUse": MessageLookupByLibrary.simpleMessage("使用中"),
    "invalidPluginList": MessageLookupByLibrary.simpleMessage("订阅内容不是有效的插件列表"),
    "invalidRequestUrl": MessageLookupByLibrary.simpleMessage("请求地址不合法"),
    "invalidResponseContent": MessageLookupByLibrary.simpleMessage("返回内容无效"),
    "landscape": MessageLookupByLibrary.simpleMessage("横屏"),
    "lastChannel": MessageLookupByLibrary.simpleMessage("已是最后一个频道"),
    "lastProgram": MessageLookupByLibrary.simpleMessage("已是最后一个节目"),
    "latestVersion": MessageLookupByLibrary.simpleMessage("已是最新版本"),
    "lineIndex": m5,
    "lineToast": m6,
    "loading": MessageLookupByLibrary.simpleMessage("正在加载…"),
    "netBadResponse": m7,
    "netCancel": MessageLookupByLibrary.simpleMessage("请求已取消"),
    "netReceiveTimeout": MessageLookupByLibrary.simpleMessage("响应超时"),
    "netSendTimeout": MessageLookupByLibrary.simpleMessage("请求超时"),
    "netTimeOut": MessageLookupByLibrary.simpleMessage("连接超时"),
    "networkRequestFailed": m8,
    "newVersion": m9,
    "newVersionDownloading": MessageLookupByLibrary.simpleMessage("新版本开始下载，稍后为您自动安装"),
    "newVersionUpdateHint": MessageLookupByLibrary.simpleMessage("发现新版本，请及时更新哦！"),
    "nextProgram": MessageLookupByLibrary.simpleMessage("下一个节目"),
    "noAvailableSourceInSubscription": MessageLookupByLibrary.simpleMessage("订阅里没有可用源"),
    "noEPG": MessageLookupByLibrary.simpleMessage("暂无节目信息"),
    "noFile": MessageLookupByLibrary.simpleMessage("文件不存在"),
    "noMoreLines": MessageLookupByLibrary.simpleMessage("🤣没有更多线路！"),
    "noProgramDataReselect": MessageLookupByLibrary.simpleMessage("无节目数据，请重新选台"),
    "okRefresh": MessageLookupByLibrary.simpleMessage("【OK键】刷新"),
    "onlyHttpRequestsAllowed": MessageLookupByLibrary.simpleMessage("只允许 http/https 请求"),
    "openChannelList": MessageLookupByLibrary.simpleMessage("打开频道列表"),
    "openSettings": MessageLookupByLibrary.simpleMessage("进入设置"),
    "parseError": MessageLookupByLibrary.simpleMessage("订阅内容解析失败"),
    "pasterContent": MessageLookupByLibrary.simpleMessage("复制订阅链接后回到此页，可自动添加"),
    "playError": m10,
    "playReconnect": MessageLookupByLibrary.simpleMessage("播放出错，正在重新连接…"),
    "playbackSurfaceSemantic": MessageLookupByLibrary.simpleMessage("播放画面，确认打开频道列表"),
    "playlist": MessageLookupByLibrary.simpleMessage("播放列表"),
    "pluginCallFailed": MessageLookupByLibrary.simpleMessage("插件调用失败"),
    "pluginExecutionFailed": m11,
    "pluginInitFailed": m12,
    "pluginLoadFailed": m13,
    "pluginMetaIncomplete": MessageLookupByLibrary.simpleMessage("插件 meta 不完整"),
    "pluginMissingMeta": MessageLookupByLibrary.simpleMessage("插件缺少 meta"),
    "pluginProtocolTooNew": MessageLookupByLibrary.simpleMessage("插件协议版本过高，请更新应用"),
    "pluginResponseTimeout": MessageLookupByLibrary.simpleMessage("插件响应超时"),
    "pluginUnloaded": MessageLookupByLibrary.simpleMessage("插件已卸载"),
    "portrait": MessageLookupByLibrary.simpleMessage("竖屏"),
    "previousProgram": MessageLookupByLibrary.simpleMessage("上一个节目"),
    "processing": MessageLookupByLibrary.simpleMessage("正在处理…"),
    "pushAddress": m14,
    "pushLinkHint": MessageLookupByLibrary.simpleMessage("请输入可访问的 http 链接"),
    "pushNow": MessageLookupByLibrary.simpleMessage("立即推送"),
    "refresh": MessageLookupByLibrary.simpleMessage("刷新"),
    "releaseHistory": MessageLookupByLibrary.simpleMessage("发布历史"),
    "remoteConfigParseError": MessageLookupByLibrary.simpleMessage("远程配置无法解析"),
    "responseNotValidJson": MessageLookupByLibrary.simpleMessage("响应不是合法 JSON"),
    "responseTooLarge": MessageLookupByLibrary.simpleMessage("响应体过大"),
    "rewardList": MessageLookupByLibrary.simpleMessage("💝 赞赏榜 💝"),
    "routeHtmlErrorPage": MessageLookupByLibrary.simpleMessage("线路返回 HTML 错误页"),
    "routeInvalidResponseContent": m15,
    "setAboutApp": MessageLookupByLibrary.simpleMessage("关于应用"),
    "setAddLocal": MessageLookupByLibrary.simpleMessage("本地添加"),
    "setAddOnline": MessageLookupByLibrary.simpleMessage("网络添加"),
    "setAdultContent": MessageLookupByLibrary.simpleMessage("成人内容"),
    "setAdultHiddenTip": MessageLookupByLibrary.simpleMessage("成人内容开关关闭时不显示"),
    "setAppearance": MessageLookupByLibrary.simpleMessage("外观"),
    "setApplyConfigSuccess": MessageLookupByLibrary.simpleMessage("应用配置成功"),
    "setApplyRemoteConfig": MessageLookupByLibrary.simpleMessage("应用远程配置"),
    "setAuto": MessageLookupByLibrary.simpleMessage("自动"),
    "setAutoRecommended": MessageLookupByLibrary.simpleMessage("自动（推荐）"),
    "setAutoUpdate": MessageLookupByLibrary.simpleMessage("自动更新"),
    "setAutoUpdateSubtitle": MessageLookupByLibrary.simpleMessage("发现新版本将会自动下载并安装"),
    "setBack": MessageLookupByLibrary.simpleMessage("返回"),
    "setBackground": MessageLookupByLibrary.simpleMessage("背景美化"),
    "setBackgroundSubtitle": MessageLookupByLibrary.simpleMessage("未播放时的屏幕背景,每日更换图片"),
    "setCameraUnavailable": m16,
    "setConnectionDisconnected": MessageLookupByLibrary.simpleMessage("连接已断开"),
    "setConnectionFailed": MessageLookupByLibrary.simpleMessage("连接失败"),
    "setDataProxy": MessageLookupByLibrary.simpleMessage("数据代理"),
    "setDataProxySubtitle": MessageLookupByLibrary.simpleMessage("GitHub 资源访问加速，自动模式多线路竞速"),
    "setDataSync": MessageLookupByLibrary.simpleMessage("数据同步"),
    "setDefault": MessageLookupByLibrary.simpleMessage("设为默认"),
    "setDeleteRemoteConfig": MessageLookupByLibrary.simpleMessage("删除远程配置"),
    "setDeviceConnected": MessageLookupByLibrary.simpleMessage("设备已连接"),
    "setDeviceConnectedSyncListTip": MessageLookupByLibrary.simpleMessage("设备连接成功\n您可以同步下列数据到移动端："),
    "setDeviceConnectedSyncTip": MessageLookupByLibrary.simpleMessage("设备连接成功，可以同步啦！"),
    "setDirect": MessageLookupByLibrary.simpleMessage("直连"),
    "setDonateList": MessageLookupByLibrary.simpleMessage("赞赏榜"),
    "setDonateMissingTip": MessageLookupByLibrary.simpleMessage("若有遗漏请前往 GitHub 联系我补充"),
    "setDonateThanks": MessageLookupByLibrary.simpleMessage("🌈特别鸣谢以下老铁！"),
    "setDonateWechatTip": MessageLookupByLibrary.simpleMessage("使用微信扫一扫下方赞赏码，支持本软件！"),
    "setDownloading": MessageLookupByLibrary.simpleMessage("下载中"),
    "setEnterAccessibleHttpLink": MessageLookupByLibrary.simpleMessage("请输入可访问的 http 链接"),
    "setFont": MessageLookupByLibrary.simpleMessage("字体"),
    "setFontSettings": MessageLookupByLibrary.simpleMessage("字体设置"),
    "setFontSize": MessageLookupByLibrary.simpleMessage("字体大小"),
    "setGetLocalIpFailed": MessageLookupByLibrary.simpleMessage("无法获取本机IP"),
    "setIdentifyingSubscription": MessageLookupByLibrary.simpleMessage("正在识别订阅"),
    "setJsDelivrNote": m17,
    "setManualSelectRoute": MessageLookupByLibrary.simpleMessage("手动选择线路"),
    "setNetworkAdvanced": MessageLookupByLibrary.simpleMessage("网络与高级"),
    "setPlayback": MessageLookupByLibrary.simpleMessage("播放"),
    "setProcessingRemoteConfig": MessageLookupByLibrary.simpleMessage("处理远程配置"),
    "setProxyTesting": MessageLookupByLibrary.simpleMessage("测速中…"),
    "setRemoteConfig": MessageLookupByLibrary.simpleMessage("远程配置"),
    "setRemoteConfigActiveTip": MessageLookupByLibrary.simpleMessage("远程配置已生效，远程配置修改后将会覆盖应用内设置，请知悉"),
    "setRemoteConfigAddress": MessageLookupByLibrary.simpleMessage("远程配置地址"),
    "setRemoteConfigAddressHint": MessageLookupByLibrary.simpleMessage("请输入远程配置地址"),
    "setRemoteConfigItem": MessageLookupByLibrary.simpleMessage("远程配置项"),
    "setRemoteConfigScanTip": MessageLookupByLibrary.simpleMessage("手机扫描下方二维码进行推送远程配置地址"),
    "setScan": MessageLookupByLibrary.simpleMessage("扫一扫"),
    "setFlashlight": MessageLookupByLibrary.simpleMessage("闪光灯"),
    "setScanHint": MessageLookupByLibrary.simpleMessage("将二维码放入取景框内，即可自动识别"),
    "setScanToDonate": MessageLookupByLibrary.simpleMessage("扫码赞赏"),
    "setShowAdultSources": MessageLookupByLibrary.simpleMessage("显示成人内容源"),
    "setShowAdultSourcesSubtitle": MessageLookupByLibrary.simpleMessage("默认隐藏标记为成人内容的影视源"),
    "setSourceSettings": MessageLookupByLibrary.simpleMessage("源设置"),
    "setSourceSettingsTitle": m18,
    "setSourcesEnabledCount": m19,
    "setSubscriptionManagement": MessageLookupByLibrary.simpleMessage("订阅管理"),
    "setSubscriptionManagementSubtitle": MessageLookupByLibrary.simpleMessage("管理直播与影视订阅、开启或关闭源"),
    "setSwitchedToVodHome": MessageLookupByLibrary.simpleMessage("已切换到影视首页"),
    "setSyncAllSettings": MessageLookupByLibrary.simpleMessage("同步所有设置"),
    "setSyncBackgroundSettings": MessageLookupByLibrary.simpleMessage("同步美化设置"),
    "setSyncFailed": MessageLookupByLibrary.simpleMessage("同步失败"),
    "setSyncFontSettings": MessageLookupByLibrary.simpleMessage("同步字体设置"),
    "setSyncNow": MessageLookupByLibrary.simpleMessage("立即同步"),
    "setSyncSubscriptions": MessageLookupByLibrary.simpleMessage("同步订阅源"),
    "setSyncSuccess": MessageLookupByLibrary.simpleMessage("同步成功"),
    "setSyncing": MessageLookupByLibrary.simpleMessage("正在同步…"),
    "setThemeColor": MessageLookupByLibrary.simpleMessage("主题色"),
    "setThemeColorName": m20,
    "setTimeoutSwitchLine": MessageLookupByLibrary.simpleMessage("超时自动切换线路"),
    "setTimeoutSwitchLineSubtitle": MessageLookupByLibrary.simpleMessage("超过多少秒未播放则自动切换下一个线路"),
    "setUpdate": MessageLookupByLibrary.simpleMessage("更新"),
    "setUpdateDoNotDisturb": MessageLookupByLibrary.simpleMessage("更新提示免打扰"),
    "setUpdateDoNotDisturbSubtitle": MessageLookupByLibrary.simpleMessage("开启后,播放页面的更新弹窗将会变成普通的消息提醒"),
    "setUse": MessageLookupByLibrary.simpleMessage("使用"),
    "setVodSubscriptionAdded": MessageLookupByLibrary.simpleMessage("已添加影视订阅"),
    "setVodTag": MessageLookupByLibrary.simpleMessage("影视"),
    "settings": MessageLookupByLibrary.simpleMessage("设置"),
    "siteLineNotSet": MessageLookupByLibrary.simpleMessage("未设置站点线路"),
    "sourceFeatureUnsupported": MessageLookupByLibrary.simpleMessage("该源不支持此功能"),
    "startPlayingChannel": m21,
    "subscribe": MessageLookupByLibrary.simpleMessage("订阅"),
    "subscriptionAlreadyAdded": MessageLookupByLibrary.simpleMessage("该订阅已添加"),
    "subscriptionSource": MessageLookupByLibrary.simpleMessage("订阅源"),
    "switchLine": m22,
    "syncSuccess": MessageLookupByLibrary.simpleMessage("同步成功"),
    "themeColorCherryPink": MessageLookupByLibrary.simpleMessage("樱花粉"),
    "themeColorClassicRed": MessageLookupByLibrary.simpleMessage("经典红"),
    "themeColorDreamPurple": MessageLookupByLibrary.simpleMessage("梦幻紫"),
    "themeColorEmeraldGreen": MessageLookupByLibrary.simpleMessage("翡翠绿"),
    "themeColorFreshTeal": MessageLookupByLibrary.simpleMessage("清新青"),
    "themeColorSkyBlue": MessageLookupByLibrary.simpleMessage("天空蓝"),
    "themeColorVibrantOrange": MessageLookupByLibrary.simpleMessage("活力橙"),
    "tipChangeLine": MessageLookupByLibrary.simpleMessage("切换线路"),
    "tipChannelList": MessageLookupByLibrary.simpleMessage("频道列表"),
    "tvParseParma": MessageLookupByLibrary.simpleMessage("参数错误"),
    "tvParsePushError": MessageLookupByLibrary.simpleMessage("请推送有效的订阅链接"),
    "tvParseSuccess": MessageLookupByLibrary.simpleMessage("推送成功"),
    "tvPushContent": MessageLookupByLibrary.simpleMessage(
      "注意：手机与电视必须在同一 Wi-Fi 网络下\n1、使用极简TV手机版扫码，可快速添加并双向同步数据\n2、使用其他应用扫码，在结果页输入订阅链接，点击推送即可添加",
    ),
    "tvScanTip": MessageLookupByLibrary.simpleMessage("扫码添加订阅"),
    "unavailable": MessageLookupByLibrary.simpleMessage("不可用"),
    "unsupportedDigestAlgorithm": m23,
    "update": MessageLookupByLibrary.simpleMessage("立即更新"),
    "updateContent": MessageLookupByLibrary.simpleMessage("更新内容"),
    "vodAscending": MessageLookupByLibrary.simpleMessage("正序"),
    "vodAutoNextCancelled": MessageLookupByLibrary.simpleMessage("已取消自动连播"),
    "vodBack": MessageLookupByLibrary.simpleMessage("返回"),
    "vodBackToTop": MessageLookupByLibrary.simpleMessage("回到顶部"),
    "vodBrightness": m24,
    "vodBrowseHome": MessageLookupByLibrary.simpleMessage("去首页看看"),
    "vodCastAndCrew": MessageLookupByLibrary.simpleMessage("演职人员"),
    "vodCategories": MessageLookupByLibrary.simpleMessage("分类"),
    "vodClear": MessageLookupByLibrary.simpleMessage("清空"),
    "vodCollapse": MessageLookupByLibrary.simpleMessage("收起"),
    "vodContinuePlayingAt": m25,
    "vodContinuePlayingEpisode": m26,
    "vodContinuePlayingEpisodeAt": m27,
    "vodDeleteRecord": MessageLookupByLibrary.simpleMessage("删除记录"),
    "vodDescending": MessageLookupByLibrary.simpleMessage("倒序"),
    "vodDetailLoadFailed": MessageLookupByLibrary.simpleMessage("详情加载失败"),
    "vodDownloading": m28,
    "vodDurationMinutes": m29,
    "vodEpisodeLocked": MessageLookupByLibrary.simpleMessage("该集未解锁"),
    "vodEpisodeNotFound": m30,
    "vodEpisodeNumber": m31,
    "vodEpisodeNumberLocked": m32,
    "vodEpisodes": MessageLookupByLibrary.simpleMessage("选集"),
    "vodEpisodesCount": m33,
    "vodExitFullScreen": MessageLookupByLibrary.simpleMessage("退出全屏"),
    "vodExpandAll": MessageLookupByLibrary.simpleMessage("展开全部"),
    "vodFastForwarding": m34,
    "vodFavorite": MessageLookupByLibrary.simpleMessage("收藏"),
    "vodFavoriteRemoved": MessageLookupByLibrary.simpleMessage("已取消收藏"),
    "vodFavoriteRemovedToast": MessageLookupByLibrary.simpleMessage("已移除收藏"),
    "vodFavorited": MessageLookupByLibrary.simpleMessage("已收藏"),
    "vodFinished": MessageLookupByLibrary.simpleMessage("已看完"),
    "vodFinishedPlaying": MessageLookupByLibrary.simpleMessage("已播完"),
    "vodFullScreen": MessageLookupByLibrary.simpleMessage("全屏"),
    "vodGroupNoChannels": MessageLookupByLibrary.simpleMessage("该分组无频道"),
    "vodHome": MessageLookupByLibrary.simpleMessage("首页"),
    "vodHotSearches": MessageLookupByLibrary.simpleMessage("热门搜索"),
    "vodLine": MessageLookupByLibrary.simpleMessage("线路"),
    "vodLive": MessageLookupByLibrary.simpleMessage("直播"),
    "vodLiveKeyHints": MessageLookupByLibrary.simpleMessage("左右切换线路 · 菜单选线路"),
    "vodLiveNow": MessageLookupByLibrary.simpleMessage("直播中"),
    "vodLoadFailed": MessageLookupByLibrary.simpleMessage("加载失败"),
    "vodLoadFailedRetry": MessageLookupByLibrary.simpleMessage("加载失败，请重试"),
    "vodLoadMoreFailed": MessageLookupByLibrary.simpleMessage("加载更多失败"),
    "vodLoadingDetails": MessageLookupByLibrary.simpleMessage("详情加载中"),
    "vodLocal": MessageLookupByLibrary.simpleMessage("本地"),
    "vodLocateCurrentEpisode": MessageLookupByLibrary.simpleMessage("定位当前集"),
    "vodMovies": MessageLookupByLibrary.simpleMessage("影视"),
    "vodMyFavorites": MessageLookupByLibrary.simpleMessage("我的收藏"),
    "vodNativeKernel": MessageLookupByLibrary.simpleMessage("原生"),
    "vodNetworkError": MessageLookupByLibrary.simpleMessage("网络异常，请检查网络后重试"),
    "vodNextEpisode": MessageLookupByLibrary.simpleMessage("下一集"),
    "vodNextEpisodeIn": m35,
    "vodNoBrowsableContent": MessageLookupByLibrary.simpleMessage("该源没有可浏览的内容入口"),
    "vodNoCategories": MessageLookupByLibrary.simpleMessage("暂无分类"),
    "vodNoChannelData": MessageLookupByLibrary.simpleMessage("无频道数据"),
    "vodNoChannels": MessageLookupByLibrary.simpleMessage("暂无频道"),
    "vodNoContent": MessageLookupByLibrary.simpleMessage("暂无内容"),
    "vodNoEnabledSources": MessageLookupByLibrary.simpleMessage("这个订阅里没有开启的源\n到订阅页的源设置里开启，或打开成人内容开关"),
    "vodNoFavoritesOrHistory": MessageLookupByLibrary.simpleMessage("还没有收藏和观看记录\n在首页长按海报即可收藏，播放过的作品会出现在这里"),
    "vodNoLineToSwitch": MessageLookupByLibrary.simpleMessage("暂无可切换的线路"),
    "vodNoPlayableAddress": m36,
    "vodNoPlayableEpisodes": MessageLookupByLibrary.simpleMessage("暂无可播放的集数"),
    "vodOnDemand": MessageLookupByLibrary.simpleMessage("点播"),
    "vodOngoing": MessageLookupByLibrary.simpleMessage("连载中"),
    "vodOpenSettings": MessageLookupByLibrary.simpleMessage("打开设置"),
    "vodPause": MessageLookupByLibrary.simpleMessage("暂停"),
    "vodPlay": MessageLookupByLibrary.simpleMessage("播放"),
    "vodPlayEpisode": m37,
    "vodPlayNextEpisode": MessageLookupByLibrary.simpleMessage("播放下一集"),
    "vodPlayNow": MessageLookupByLibrary.simpleMessage("立即播放"),
    "vodPlaybackFailed": MessageLookupByLibrary.simpleMessage("播放失败"),
    "vodPlaybackFailedKernel": m38,
    "vodPlaybackFailedWithError": m39,
    "vodPlaybackLine": MessageLookupByLibrary.simpleMessage("播放线路"),
    "vodProgramGuide": MessageLookupByLibrary.simpleMessage("节目单"),
    "vodRecordDeleted": MessageLookupByLibrary.simpleMessage("已删除记录"),
    "vodRelatedRecommendations": MessageLookupByLibrary.simpleMessage("相关推荐"),
    "vodRemoveFavorite": MessageLookupByLibrary.simpleMessage("移除收藏"),
    "vodReplay": MessageLookupByLibrary.simpleMessage("重新播放"),
    "vodRetry": MessageLookupByLibrary.simpleMessage("重试"),
    "vodScore": m40,
    "vodSearch": MessageLookupByLibrary.simpleMessage("搜索"),
    "vodSearchFailed": m41,
    "vodSearchHint": MessageLookupByLibrary.simpleMessage("输入片名搜索"),
    "vodSearchHintEmpty": MessageLookupByLibrary.simpleMessage("输入片名开始搜索"),
    "vodSearchHistory": MessageLookupByLibrary.simpleMessage("搜索历史"),
    "vodSearchNoResults": m42,
    "vodSearchingSources": m43,
    "vodSeason": m44,
    "vodSeekSeconds": m45,
    "vodSeriesFinished": MessageLookupByLibrary.simpleMessage("已完结"),
    "vodSourceDeleted": MessageLookupByLibrary.simpleMessage("该源已被删除，无法打开"),
    "vodSourceDisabled": MessageLookupByLibrary.simpleMessage("该源已关闭，请到订阅设置里开启后再打开"),
    "vodSourceDisconnected": MessageLookupByLibrary.simpleMessage("源连接已断开，请重试"),
    "vodSourceLoadFailed": MessageLookupByLibrary.simpleMessage("源加载失败"),
    "vodSourceLoadFailedMaybeInvalid": MessageLookupByLibrary.simpleMessage("该源加载失败，可能已失效"),
    "vodSourceLoadFailedWithError": m46,
    "vodSourceNotVisible": MessageLookupByLibrary.simpleMessage("该源当前不可见，请检查成人内容开关"),
    "vodSourceTimeout": MessageLookupByLibrary.simpleMessage("源响应超时，请稍后重试"),
    "vodSourceUnsupported": MessageLookupByLibrary.simpleMessage("该源暂不支持此功能"),
    "vodSpecials": MessageLookupByLibrary.simpleMessage("特别篇"),
    "vodSpeed": MessageLookupByLibrary.simpleMessage("倍速"),
    "vodStreamFormat": m47,
    "vodSubscription": MessageLookupByLibrary.simpleMessage("影视订阅"),
    "vodSwitchSource": MessageLookupByLibrary.simpleMessage("切换源"),
    "vodSynopsis": MessageLookupByLibrary.simpleMessage("简介"),
    "vodTotalEpisodes": m48,
    "vodTypeAnime": MessageLookupByLibrary.simpleMessage("动漫"),
    "vodTypeDocumentary": MessageLookupByLibrary.simpleMessage("纪录片"),
    "vodTypeLive": MessageLookupByLibrary.simpleMessage("直播"),
    "vodTypeMovie": MessageLookupByLibrary.simpleMessage("电影"),
    "vodTypeSeries": MessageLookupByLibrary.simpleMessage("剧集"),
    "vodTypeShort": MessageLookupByLibrary.simpleMessage("短剧"),
    "vodTypeVariety": MessageLookupByLibrary.simpleMessage("综艺"),
    "vodUnfavorite": MessageLookupByLibrary.simpleMessage("取消收藏"),
    "vodUnknown": MessageLookupByLibrary.simpleMessage("未知"),
    "vodUnknownPlaybackError": MessageLookupByLibrary.simpleMessage("未知播放错误"),
    "vodUpcoming": MessageLookupByLibrary.simpleMessage("即将上线"),
    "vodUpdatedToEpisode": m49,
    "vodUpstreamHttp": m50,
    "vodViewDetails": MessageLookupByLibrary.simpleMessage("查看详情"),
    "vodVodKeyHints": MessageLookupByLibrary.simpleMessage("左右快退快进 · 菜单选集 · 数字键选集"),
    "vodVolume": m51,
    "vodWatchHistory": MessageLookupByLibrary.simpleMessage("观看历史"),
    "vodWatchedUpTo": m52,
    "wechatRewardTitle": MessageLookupByLibrary.simpleMessage("使用微信扫一扫，为我打赏！"),
  };
}
