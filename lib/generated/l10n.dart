// GENERATED CODE - DO NOT MODIFY BY HAND
import 'package:material_ui/material_ui.dart';
import 'package:intl/intl.dart';

import 'intl/messages_all.dart';

// **************************************************************************
// Generator: Flutter Intl IDE plugin
// Made by Localizely
// **************************************************************************

// ignore_for_file: non_constant_identifier_names, lines_longer_than_80_chars
// ignore_for_file: join_return_with_assignment, prefer_final_in_for_each
// ignore_for_file: avoid_redundant_argument_values, avoid_escaping_inner_quotes

class S {
  S();

  static S? _current;

  static S get current {
    assert(_current != null, 'No instance of S was loaded. Try to initialize the S delegate before accessing S.current.');
    return _current!;
  }

  static const AppLocalizationDelegate delegate = AppLocalizationDelegate();

  static Future<S> load(Locale locale) {
    final name = (locale.countryCode?.isEmpty ?? false) ? locale.languageCode : locale.toString();
    final localeName = Intl.canonicalizedLocale(name);
    return initializeMessages(localeName).then((_) {
      Intl.defaultLocale = localeName;
      final instance = S();
      S._current = instance;

      return instance;
    });
  }

  static S of(BuildContext context) {
    final instance = S.maybeOf(context);
    assert(instance != null, 'No instance of S present in the widget tree. Did you add S.delegate in localizationsDelegates?');
    return instance!;
  }

  static S? maybeOf(BuildContext context) {
    return Localizations.of<S>(context, S);
  }

  /// `极简TV`
  String get appName {
    return Intl.message('极简TV', name: 'appName', desc: '', args: []);
  }

  /// `正在加载…`
  String get loading {
    return Intl.message('正在加载…', name: 'loading', desc: '', args: []);
  }

  /// `线路 {line} 播放：{channel}`
  String lineToast(Object line, Object channel) {
    return Intl.message('线路 ${line} 播放：${channel}', name: 'lineToast', desc: '', args: [line, channel]);
  }

  /// `{channel} 无法播放，请切换其他频道`
  String playError(Object channel) {
    return Intl.message('${channel} 无法播放，请切换其他频道', name: 'playError', desc: '', args: [channel]);
  }

  /// `正在切换到线路 {line}…`
  String switchLine(Object line) {
    return Intl.message('正在切换到线路 ${line}…', name: 'switchLine', desc: '', args: [line]);
  }

  /// `播放出错，正在重新连接…`
  String get playReconnect {
    return Intl.message('播放出错，正在重新连接…', name: 'playReconnect', desc: '', args: []);
  }

  /// `线路 {index}`
  String lineIndex(Object index) {
    return Intl.message('线路 ${index}', name: 'lineIndex', desc: '', args: [index]);
  }

  /// `频道列表`
  String get tipChannelList {
    return Intl.message('频道列表', name: 'tipChannelList', desc: '', args: []);
  }

  /// `切换线路`
  String get tipChangeLine {
    return Intl.message('切换线路', name: 'tipChangeLine', desc: '', args: []);
  }

  /// `选择线路`
  String get selectLine {
    return Intl.message('选择线路', name: 'selectLine', desc: '', args: []);
  }

  /// `正在播放`
  String get nowPlaying {
    return Intl.message('正在播放', name: 'nowPlaying', desc: '', args: []);
  }

  /// `竖屏`
  String get portrait {
    return Intl.message('竖屏', name: 'portrait', desc: '', args: []);
  }

  /// `横屏`
  String get landscape {
    return Intl.message('横屏', name: 'landscape', desc: '', args: []);
  }

  /// `全屏`
  String get fullScreen {
    return Intl.message('全屏', name: 'fullScreen', desc: '', args: []);
  }

  /// `设置`
  String get settings {
    return Intl.message('设置', name: 'settings', desc: '', args: []);
  }

  /// `主页`
  String get homePage {
    return Intl.message('主页', name: 'homePage', desc: '', args: []);
  }

  /// `发布历史`
  String get releaseHistory {
    return Intl.message('发布历史', name: 'releaseHistory', desc: '', args: []);
  }

  /// `检查更新`
  String get checkUpdate {
    return Intl.message('检查更新', name: 'checkUpdate', desc: '', args: []);
  }

  /// `新版本 v{version}`
  String newVersion(Object version) {
    return Intl.message('新版本 v${version}', name: 'newVersion', desc: '', args: [version]);
  }

  /// `立即更新`
  String get update {
    return Intl.message('立即更新', name: 'update', desc: '', args: []);
  }

  /// `已是最新版本`
  String get latestVersion {
    return Intl.message('已是最新版本', name: 'latestVersion', desc: '', args: []);
  }

  /// `发现新版本`
  String get findNewVersion {
    return Intl.message('发现新版本', name: 'findNewVersion', desc: '', args: []);
  }

  /// `更新内容`
  String get updateContent {
    return Intl.message('更新内容', name: 'updateContent', desc: '', args: []);
  }

  /// `提示`
  String get dialogTitle {
    return Intl.message('提示', name: 'dialogTitle', desc: '', args: []);
  }

  /// `确定添加此订阅吗？`
  String get dataSourceContent {
    return Intl.message('确定添加此订阅吗？', name: 'dataSourceContent', desc: '', args: []);
  }

  /// `取消`
  String get dialogCancel {
    return Intl.message('取消', name: 'dialogCancel', desc: '', args: []);
  }

  /// `确定`
  String get dialogConfirm {
    return Intl.message('确定', name: 'dialogConfirm', desc: '', args: []);
  }

  /// `订阅`
  String get subscribe {
    return Intl.message('订阅', name: 'subscribe', desc: '', args: []);
  }

  /// `创建时间`
  String get createTime {
    return Intl.message('创建时间', name: 'createTime', desc: '', args: []);
  }

  /// `更新时间`
  String get updateTime {
    return Intl.message('更新时间', name: 'updateTime', desc: '', args: []);
  }

  /// `确定删除此订阅吗？`
  String get dialogDeleteContent {
    return Intl.message('确定删除此订阅吗？', name: 'dialogDeleteContent', desc: '', args: []);
  }

  /// `删除`
  String get delete {
    return Intl.message('删除', name: 'delete', desc: '', args: []);
  }

  /// `设为默认`
  String get setDefault {
    return Intl.message('设为默认', name: 'setDefault', desc: '', args: []);
  }

  /// `使用中`
  String get inUse {
    return Intl.message('使用中', name: 'inUse', desc: '', args: []);
  }

  /// `参数错误`
  String get tvParseParma {
    return Intl.message('参数错误', name: 'tvParseParma', desc: '', args: []);
  }

  /// `推送成功`
  String get tvParseSuccess {
    return Intl.message('推送成功', name: 'tvParseSuccess', desc: '', args: []);
  }

  /// `请推送有效的订阅链接`
  String get tvParsePushError {
    return Intl.message('请推送有效的订阅链接', name: 'tvParsePushError', desc: '', args: []);
  }

  /// `扫码添加订阅`
  String get tvScanTip {
    return Intl.message('扫码添加订阅', name: 'tvScanTip', desc: '', args: []);
  }

  /// `推送地址：{address}`
  String pushAddress(Object address) {
    return Intl.message('推送地址：${address}', name: 'pushAddress', desc: '', args: [address]);
  }

  /// `注意：手机与电视必须在同一 Wi-Fi 网络下 1、使用极简TV手机版扫码，可快速添加并双向同步数据 2、使用其他应用扫码，在结果页输入订阅链接，点击推送即可添加`
  String get tvPushContent {
    return Intl.message(
      '注意：手机与电视必须在同一 Wi-Fi 网络下\n1、使用极简TV手机版扫码，可快速添加并双向同步数据\n2、使用其他应用扫码，在结果页输入订阅链接，点击推送即可添加',
      name: 'tvPushContent',
      desc: '',
      args: [],
    );
  }

  /// `复制订阅链接后回到此页，可自动添加`
  String get pasterContent {
    return Intl.message('复制订阅链接后回到此页，可自动添加', name: 'pasterContent', desc: '', args: []);
  }

  /// `添加订阅`
  String get addDataSource {
    return Intl.message('添加订阅', name: 'addDataSource', desc: '', args: []);
  }

  /// `请输入或粘贴订阅链接`
  String get addFiledHintText {
    return Intl.message('请输入或粘贴订阅链接', name: 'addFiledHintText', desc: '', args: []);
  }

  /// `该订阅已添加`
  String get addRepeat {
    return Intl.message('该订阅已添加', name: 'addRepeat', desc: '', args: []);
  }

  /// `请输入 http/https 链接`
  String get addNoHttpLink {
    return Intl.message('请输入 http/https 链接', name: 'addNoHttpLink', desc: '', args: []);
  }

  /// `连接超时`
  String get netTimeOut {
    return Intl.message('连接超时', name: 'netTimeOut', desc: '', args: []);
  }

  /// `请求超时`
  String get netSendTimeout {
    return Intl.message('请求超时', name: 'netSendTimeout', desc: '', args: []);
  }

  /// `响应超时`
  String get netReceiveTimeout {
    return Intl.message('响应超时', name: 'netReceiveTimeout', desc: '', args: []);
  }

  /// `服务器响应异常（{code}）`
  String netBadResponse(Object code) {
    return Intl.message('服务器响应异常（${code}）', name: 'netBadResponse', desc: '', args: [code]);
  }

  /// `请求已取消`
  String get netCancel {
    return Intl.message('请求已取消', name: 'netCancel', desc: '', args: []);
  }

  /// `订阅内容解析失败`
  String get parseError {
    return Intl.message('订阅内容解析失败', name: 'parseError', desc: '', args: []);
  }

  /// `默认`
  String get defaultText {
    return Intl.message('默认', name: 'defaultText', desc: '', args: []);
  }

  /// `获取默认订阅失败`
  String get getDefaultError {
    return Intl.message('获取默认订阅失败', name: 'getDefaultError', desc: '', args: []);
  }

  /// `【OK键】刷新`
  String get okRefresh {
    return Intl.message('【OK键】刷新', name: 'okRefresh', desc: '', args: []);
  }

  /// `刷新`
  String get refresh {
    return Intl.message('刷新', name: 'refresh', desc: '', args: []);
  }

  /// `暂无节目信息`
  String get noEPG {
    return Intl.message('暂无节目信息', name: 'noEPG', desc: '', args: []);
  }

  /// `文件不存在`
  String get noFile {
    return Intl.message('文件不存在', name: 'noFile', desc: '', args: []);
  }

  /// `编辑`
  /// `链接主体`
  String get editLinkBase {
    return Intl.message('链接主体', name: 'editLinkBase', desc: '', args: []);
  }

  String get edit {
    return Intl.message('编辑', name: 'edit', desc: '', args: []);
  }

  /// `返回`
  String get vodBack {
    return Intl.message('返回', name: 'vodBack', desc: '', args: []);
  }

  /// `重试`
  String get vodRetry {
    return Intl.message('重试', name: 'vodRetry', desc: '', args: []);
  }

  /// `已收藏`
  String get vodFavorited {
    return Intl.message('已收藏', name: 'vodFavorited', desc: '', args: []);
  }

  /// `收藏`
  String get vodFavorite {
    return Intl.message('收藏', name: 'vodFavorite', desc: '', args: []);
  }

  /// `取消收藏`
  String get vodUnfavorite {
    return Intl.message('取消收藏', name: 'vodUnfavorite', desc: '', args: []);
  }

  /// `已取消收藏`
  String get vodFavoriteRemoved {
    return Intl.message('已取消收藏', name: 'vodFavoriteRemoved', desc: '', args: []);
  }

  /// `暂无可播放的集数`
  String get vodNoPlayableEpisodes {
    return Intl.message('暂无可播放的集数', name: 'vodNoPlayableEpisodes', desc: '', args: []);
  }

  /// `立即播放`
  String get vodPlayNow {
    return Intl.message('立即播放', name: 'vodPlayNow', desc: '', args: []);
  }

  /// `继续播放`
  String get vodContinuePlaying {
    return Intl.message('继续播放', name: 'vodContinuePlaying', desc: '', args: []);
  }

  /// `选集`
  String get vodEpisodes {
    return Intl.message('选集', name: 'vodEpisodes', desc: '', args: []);
  }

  /// `搜索`
  String get vodSearch {
    return Intl.message('搜索', name: 'vodSearch', desc: '', args: []);
  }

  /// `倍速`
  String get vodSpeed {
    return Intl.message('倍速', name: 'vodSpeed', desc: '', args: []);
  }

  /// `{minutes} 分钟`
  String vodDurationMinutes(Object minutes) {
    return Intl.message('${minutes} 分钟', name: 'vodDurationMinutes', desc: '', args: [minutes]);
  }

  /// `继续播放 {name}`
  String vodContinuePlayingEpisode(Object name) {
    return Intl.message('继续播放 ${name}', name: 'vodContinuePlayingEpisode', desc: '', args: [name]);
  }

  /// `播放线路`
  String get vodPlaybackLine {
    return Intl.message('播放线路', name: 'vodPlaybackLine', desc: '', args: []);
  }

  /// `我的收藏`
  String get vodMyFavorites {
    return Intl.message('我的收藏', name: 'vodMyFavorites', desc: '', args: []);
  }

  /// `源加载失败`
  String get vodSourceLoadFailed {
    return Intl.message('源加载失败', name: 'vodSourceLoadFailed', desc: '', args: []);
  }

  /// `分类`
  String get vodCategories {
    return Intl.message('分类', name: 'vodCategories', desc: '', args: []);
  }

  /// `查看详情`
  String get vodViewDetails {
    return Intl.message('查看详情', name: 'vodViewDetails', desc: '', args: []);
  }

  /// `暂无内容`
  String get vodNoContent {
    return Intl.message('暂无内容', name: 'vodNoContent', desc: '', args: []);
  }

  /// `清空`
  String get vodClear {
    return Intl.message('清空', name: 'vodClear', desc: '', args: []);
  }

  /// `线路`
  String get vodLine {
    return Intl.message('线路', name: 'vodLine', desc: '', args: []);
  }

  /// `下一集`
  String get vodNextEpisode {
    return Intl.message('下一集', name: 'vodNextEpisode', desc: '', args: []);
  }

  /// `详情加载失败`
  String get vodDetailLoadFailed {
    return Intl.message('详情加载失败', name: 'vodDetailLoadFailed', desc: '', args: []);
  }

  /// `{score}分`
  String vodScore(Object score) {
    return Intl.message('${score}分', name: 'vodScore', desc: '', args: [score]);
  }

  /// `继续播放 · {time}`
  String vodContinuePlayingAt(Object time) {
    return Intl.message('继续播放 · ${time}', name: 'vodContinuePlayingAt', desc: '', args: [time]);
  }

  /// `继续播放 {name} · {time}`
  String vodContinuePlayingEpisodeAt(Object name, Object time) {
    return Intl.message('继续播放 ${name} · ${time}', name: 'vodContinuePlayingEpisodeAt', desc: '', args: [name, time]);
  }

  /// `播放 {name}`
  String vodPlayEpisode(Object name) {
    return Intl.message('播放 ${name}', name: 'vodPlayEpisode', desc: '', args: [name]);
  }

  /// `简介`
  String get vodSynopsis {
    return Intl.message('简介', name: 'vodSynopsis', desc: '', args: []);
  }

  /// `收起`
  String get vodCollapse {
    return Intl.message('收起', name: 'vodCollapse', desc: '', args: []);
  }

  /// `展开全部`
  String get vodExpandAll {
    return Intl.message('展开全部', name: 'vodExpandAll', desc: '', args: []);
  }

  /// `演职人员`
  String get vodCastAndCrew {
    return Intl.message('演职人员', name: 'vodCastAndCrew', desc: '', args: []);
  }

  /// `定位当前集`
  String get vodLocateCurrentEpisode {
    return Intl.message('定位当前集', name: 'vodLocateCurrentEpisode', desc: '', args: []);
  }

  /// `倒序`
  String get vodDescending {
    return Intl.message('倒序', name: 'vodDescending', desc: '', args: []);
  }

  /// `正序`
  String get vodAscending {
    return Intl.message('正序', name: 'vodAscending', desc: '', args: []);
  }

  /// `相关推荐`
  String get vodRelatedRecommendations {
    return Intl.message('相关推荐', name: 'vodRelatedRecommendations', desc: '', args: []);
  }

  /// `特别篇`
  String get vodSpecials {
    return Intl.message('特别篇', name: 'vodSpecials', desc: '', args: []);
  }

  /// `第 {season} 季`
  String vodSeason(Object season) {
    return Intl.message('第 ${season} 季', name: 'vodSeason', desc: '', args: [season]);
  }

  /// `详情加载中`
  String get vodLoadingDetails {
    return Intl.message('详情加载中', name: 'vodLoadingDetails', desc: '', args: []);
  }

  /// `源加载失败：{error}`
  String vodSourceLoadFailedWithError(Object error) {
    return Intl.message('源加载失败：${error}', name: 'vodSourceLoadFailedWithError', desc: '', args: [error]);
  }

  /// `这个订阅里没有开启的源 到订阅页的源设置里开启，或打开成人内容开关`
  String get vodNoEnabledSources {
    return Intl.message('这个订阅里没有开启的源\n到订阅页的源设置里开启，或打开成人内容开关', name: 'vodNoEnabledSources', desc: '', args: []);
  }

  /// `打开设置`
  String get vodOpenSettings {
    return Intl.message('打开设置', name: 'vodOpenSettings', desc: '', args: []);
  }

  /// `首页`
  String get vodHome {
    return Intl.message('首页', name: 'vodHome', desc: '', args: []);
  }

  /// `直播`
  String get vodLive {
    return Intl.message('直播', name: 'vodLive', desc: '', args: []);
  }

  /// `影视`
  String get vodMovies {
    return Intl.message('影视', name: 'vodMovies', desc: '', args: []);
  }

  /// `该源没有可浏览的内容入口`
  String get vodNoBrowsableContent {
    return Intl.message('该源没有可浏览的内容入口', name: 'vodNoBrowsableContent', desc: '', args: []);
  }

  /// `播放失败：{error}`
  String vodPlaybackFailedWithError(Object error) {
    return Intl.message('播放失败：${error}', name: 'vodPlaybackFailedWithError', desc: '', args: [error]);
  }

  /// `该源已被删除，无法打开`
  String get vodSourceDeleted {
    return Intl.message('该源已被删除，无法打开', name: 'vodSourceDeleted', desc: '', args: []);
  }

  /// `该源已关闭，请到订阅设置里开启后再打开`
  String get vodSourceDisabled {
    return Intl.message('该源已关闭，请到订阅设置里开启后再打开', name: 'vodSourceDisabled', desc: '', args: []);
  }

  /// `该源当前不可见，请检查成人内容开关`
  String get vodSourceNotVisible {
    return Intl.message('该源当前不可见，请检查成人内容开关', name: 'vodSourceNotVisible', desc: '', args: []);
  }

  /// `加载更多失败`
  String get vodLoadMoreFailed {
    return Intl.message('加载更多失败', name: 'vodLoadMoreFailed', desc: '', args: []);
  }

  /// `观看历史`
  String get vodWatchHistory {
    return Intl.message('观看历史', name: 'vodWatchHistory', desc: '', args: []);
  }

  /// `已看完`
  String get vodFinished {
    return Intl.message('已看完', name: 'vodFinished', desc: '', args: []);
  }

  /// `看到 {time}`
  String vodWatchedUpTo(Object time) {
    return Intl.message('看到 ${time}', name: 'vodWatchedUpTo', desc: '', args: [time]);
  }

  /// `移除收藏`
  String get vodRemoveFavorite {
    return Intl.message('移除收藏', name: 'vodRemoveFavorite', desc: '', args: []);
  }

  /// `删除记录`
  String get vodDeleteRecord {
    return Intl.message('删除记录', name: 'vodDeleteRecord', desc: '', args: []);
  }

  /// `已移除收藏`
  String get vodFavoriteRemovedToast {
    return Intl.message('已移除收藏', name: 'vodFavoriteRemovedToast', desc: '', args: []);
  }

  /// `已删除记录`
  String get vodRecordDeleted {
    return Intl.message('已删除记录', name: 'vodRecordDeleted', desc: '', args: []);
  }

  /// `清空收藏`
  String get vodClearFavorites {
    return Intl.message('清空收藏', name: 'vodClearFavorites', desc: '', args: []);
  }

  /// `清空历史`
  String get vodClearWatchHistory {
    return Intl.message('清空历史', name: 'vodClearWatchHistory', desc: '', args: []);
  }

  /// `确定清空全部收藏吗？此操作不可恢复。`
  String get vodClearFavoritesConfirm {
    return Intl.message('确定清空全部收藏吗？此操作不可恢复。', name: 'vodClearFavoritesConfirm', desc: '', args: []);
  }

  /// `确定清空全部观看历史吗？此操作不可恢复。`
  String get vodClearWatchHistoryConfirm {
    return Intl.message('确定清空全部观看历史吗？此操作不可恢复。', name: 'vodClearWatchHistoryConfirm', desc: '', args: []);
  }

  /// `已清空收藏`
  String get vodFavoritesCleared {
    return Intl.message('已清空收藏', name: 'vodFavoritesCleared', desc: '', args: []);
  }

  /// `已清空观看历史`
  String get vodWatchHistoryCleared {
    return Intl.message('已清空观看历史', name: 'vodWatchHistoryCleared', desc: '', args: []);
  }

  /// `还没有收藏和观看记录 在首页长按海报即可收藏，播放过的作品会出现在这里`
  String get vodNoFavoritesOrHistory {
    return Intl.message('还没有收藏和观看记录\n在首页长按海报即可收藏，播放过的作品会出现在这里', name: 'vodNoFavoritesOrHistory', desc: '', args: []);
  }

  /// `去首页看看`
  String get vodBrowseHome {
    return Intl.message('去首页看看', name: 'vodBrowseHome', desc: '', args: []);
  }

  /// `暂无分类`
  String get vodNoCategories {
    return Intl.message('暂无分类', name: 'vodNoCategories', desc: '', args: []);
  }

  /// `输入片名开始搜索`
  String get vodSearchHintEmpty {
    return Intl.message('输入片名开始搜索', name: 'vodSearchHintEmpty', desc: '', args: []);
  }

  /// `搜索历史`
  String get vodSearchHistory {
    return Intl.message('搜索历史', name: 'vodSearchHistory', desc: '', args: []);
  }

  /// `热门搜索`
  String get vodHotSearches {
    return Intl.message('热门搜索', name: 'vodHotSearches', desc: '', args: []);
  }

  /// `在 {count} 个源里都没有找到「{query}」`
  String vodSearchNoResults(Object count, Object query) {
    return Intl.message('在 ${count} 个源里都没有找到「${query}」', name: 'vodSearchNoResults', desc: '', args: [count, query]);
  }

  /// `正在各源搜索「{query}」… 已完成 {done}/{total} 个源`
  String vodSearchingSources(Object query, Object done, Object total) {
    return Intl.message('正在各源搜索「${query}」… 已完成 ${done}/${total} 个源', name: 'vodSearchingSources', desc: '', args: [query, done, total]);
  }

  /// `搜索失败：{error}`
  String vodSearchFailed(Object error) {
    return Intl.message('搜索失败：${error}', name: 'vodSearchFailed', desc: '', args: [error]);
  }

  /// `输入片名搜索`
  String get vodSearchHint {
    return Intl.message('输入片名搜索', name: 'vodSearchHint', desc: '', args: []);
  }

  /// `空格`
  ///
  /// In zh_CN, this message translates to:
  /// **'空格'**
  String get vodSearchKeySpace {
    return Intl.message('空格', name: 'vodSearchKeySpace', desc: '', args: []);
  }

  String get vodSearchPhoneInput {
    return Intl.message('手机输入', name: 'vodSearchPhoneInput', desc: '', args: []);
  }

  String get vodSearchKeyInput {
    return Intl.message('按键输入', name: 'vodSearchKeyInput', desc: '', args: []);
  }

  String get vodSearchPhoneRecommend {
    return Intl.message('推荐使用手机扫码输入更便捷', name: 'vodSearchPhoneRecommend', desc: '', args: []);
  }

  /// `暂无频道`
  String get vodNoChannels {
    return Intl.message('暂无频道', name: 'vodNoChannels', desc: '', args: []);
  }

  /// `源连接已断开，请重试`
  String get vodSourceDisconnected {
    return Intl.message('源连接已断开，请重试', name: 'vodSourceDisconnected', desc: '', args: []);
  }

  /// `网络异常，请检查网络后重试`
  String get vodNetworkError {
    return Intl.message('网络异常，请检查网络后重试', name: 'vodNetworkError', desc: '', args: []);
  }

  /// `源响应超时，请稍后重试`
  String get vodSourceTimeout {
    return Intl.message('源响应超时，请稍后重试', name: 'vodSourceTimeout', desc: '', args: []);
  }

  /// `该源暂不支持此功能`
  String get vodSourceUnsupported {
    return Intl.message('该源暂不支持此功能', name: 'vodSourceUnsupported', desc: '', args: []);
  }

  /// `该源加载失败，可能已失效`
  String get vodSourceLoadFailedMaybeInvalid {
    return Intl.message('该源加载失败，可能已失效', name: 'vodSourceLoadFailedMaybeInvalid', desc: '', args: []);
  }

  /// `加载失败，请重试`
  String get vodLoadFailedRetry {
    return Intl.message('加载失败，请重试', name: 'vodLoadFailedRetry', desc: '', args: []);
  }

  /// `加载失败`
  String get vodLoadFailed {
    return Intl.message('加载失败', name: 'vodLoadFailed', desc: '', args: []);
  }

  /// `回到顶部`
  String get vodErrorLoginRequired {
    return Intl.message('该源需要登录或暂无访问权限', name: 'vodErrorLoginRequired', desc: '', args: []);
  }

  String get vodErrorRateLimited {
    return Intl.message('请求过于频繁，请稍后再试', name: 'vodErrorRateLimited', desc: '', args: []);
  }

  String get vodErrorParseFailed {
    return Intl.message('内容解析失败，该源可能已失效', name: 'vodErrorParseFailed', desc: '', args: []);
  }

  String get vodErrorUnsupported {
    return Intl.message('暂不支持此内容或格式，请切换线路或源重试', name: 'vodErrorUnsupported', desc: '', args: []);
  }

  String get vodErrorNoPlayable {
    return Intl.message('暂无可播放的地址', name: 'vodErrorNoPlayable', desc: '', args: []);
  }

  String get vodErrorInvalidSubscription {
    return Intl.message('订阅内容无效，请检查链接后重试', name: 'vodErrorInvalidSubscription', desc: '', args: []);
  }

  String get vodErrorResourceNotFound {
    return Intl.message('资源不存在或已失效，请切换其他源', name: 'vodErrorResourceNotFound', desc: '', args: []);
  }

  String get vodErrorSourceUnavailable {
    return Intl.message('该源暂时不可用，请稍后重试或切换其他源', name: 'vodErrorSourceUnavailable', desc: '', args: []);
  }

  String get vodErrorServer {
    return Intl.message('源服务异常，请稍后重试', name: 'vodErrorServer', desc: '', args: []);
  }

  String get vodErrorPlaybackRetry {
    return Intl.message('播放失败，请切换线路或稍后重试', name: 'vodErrorPlaybackRetry', desc: '', args: []);
  }

  /// `再按一次返回退出`
  String get pressBackAgainToExit {
    return Intl.message('再按一次返回退出', name: 'pressBackAgainToExit', desc: '', args: []);
  }

  String get vodBackToTop {
    return Intl.message('回到顶部', name: 'vodBackToTop', desc: '', args: []);
  }

  /// `未知播放错误`
  String get vodUnknownPlaybackError {
    return Intl.message('未知播放错误', name: 'vodUnknownPlaybackError', desc: '', args: []);
  }

  /// `播放失败（{kernel}内核）：{error} {info}`
  String vodPlaybackFailedKernel(Object kernel, Object error, Object info) {
    return Intl.message('播放失败（${kernel}内核）：${error}\n${info}', name: 'vodPlaybackFailedKernel', desc: '', args: [kernel, error, info]);
  }

  /// `原生`
  String get vodNativeKernel {
    return Intl.message('原生', name: 'vodNativeKernel', desc: '', args: []);
  }

  /// ` · 上游HTTP {status}`
  String vodUpstreamHttp(Object status) {
    return Intl.message(' · 上游HTTP ${status}', name: 'vodUpstreamHttp', desc: '', args: [status]);
  }

  /// `点播`
  String get vodOnDemand {
    return Intl.message('点播', name: 'vodOnDemand', desc: '', args: []);
  }

  /// `格式 {format} · {scene} · {host}{upstream}`
  String vodStreamFormat(Object format, Object scene, Object host, Object upstream) {
    return Intl.message(
      '格式 ${format} · ${scene} · ${host}${upstream}',
      name: 'vodStreamFormat',
      desc: '',
      args: [format, scene, host, upstream],
    );
  }

  /// `未知`
  String get vodUnknown {
    return Intl.message('未知', name: 'vodUnknown', desc: '', args: []);
  }

  /// `没有可播放的地址（解析返回 {count} 条流）`
  String vodNoPlayableAddress(Object count) {
    return Intl.message('没有可播放的地址（解析返回 ${count} 条流）', name: 'vodNoPlayableAddress', desc: '', args: [count]);
  }

  /// `该集未解锁`
  String get vodEpisodeLocked {
    return Intl.message('该集未解锁', name: 'vodEpisodeLocked', desc: '', args: []);
  }

  /// `亮度 {percent}%`
  String vodBrightness(Object percent) {
    return Intl.message('亮度 ${percent}%', name: 'vodBrightness', desc: '', args: [percent]);
  }

  /// `音量 {percent}%`
  String vodVolume(Object percent) {
    return Intl.message('音量 ${percent}%', name: 'vodVolume', desc: '', args: [percent]);
  }

  /// `{speed}x 快进中`
  String vodFastForwarding(Object speed) {
    return Intl.message('${speed}x 快进中', name: 'vodFastForwarding', desc: '', args: [speed]);
  }

  /// `{sign}{seconds} 秒 · {time}`
  String vodSeekSeconds(Object sign, Object seconds, Object time) {
    return Intl.message('${sign}${seconds} 秒 · ${time}', name: 'vodSeekSeconds', desc: '', args: [sign, seconds, time]);
  }

  /// `无第 {number} 集`
  String vodEpisodeNotFound(Object number) {
    return Intl.message('无第 ${number} 集', name: 'vodEpisodeNotFound', desc: '', args: [number]);
  }

  /// `第 {number} 集未解锁`
  String vodEpisodeNumberLocked(Object number) {
    return Intl.message('第 ${number} 集未解锁', name: 'vodEpisodeNumberLocked', desc: '', args: [number]);
  }

  /// `第 {label} 集`
  String vodEpisodeNumber(Object label) {
    return Intl.message('第 ${label} 集', name: 'vodEpisodeNumber', desc: '', args: [label]);
  }

  /// `已取消自动连播`
  String get vodAutoNextCancelled {
    return Intl.message('已取消自动连播', name: 'vodAutoNextCancelled', desc: '', args: []);
  }

  /// `播放失败`
  String get vodPlaybackFailed {
    return Intl.message('播放失败', name: 'vodPlaybackFailed', desc: '', args: []);
  }

  /// `已播完`
  String get vodFinishedPlaying {
    return Intl.message('已播完', name: 'vodFinishedPlaying', desc: '', args: []);
  }

  /// `重新播放`
  String get vodReplay {
    return Intl.message('重新播放', name: 'vodReplay', desc: '', args: []);
  }

  /// `播放下一集`
  String get vodPlayNextEpisode {
    return Intl.message('播放下一集', name: 'vodPlayNextEpisode', desc: '', args: []);
  }

  /// `{seconds} 秒后播放下一集`
  String vodNextEpisodeIn(Object seconds) {
    return Intl.message('${seconds} 秒后播放下一集', name: 'vodNextEpisodeIn', desc: '', args: [seconds]);
  }

  /// `直播中`
  String get vodLiveNow {
    return Intl.message('直播中', name: 'vodLiveNow', desc: '', args: []);
  }

  /// `暂停`
  String get vodPause {
    return Intl.message('暂停', name: 'vodPause', desc: '', args: []);
  }

  /// `播放`
  String get vodPlay {
    return Intl.message('播放', name: 'vodPlay', desc: '', args: []);
  }

  /// `退出全屏`
  String get vodExitFullScreen {
    return Intl.message('退出全屏', name: 'vodExitFullScreen', desc: '', args: []);
  }

  /// `全屏`
  String get vodFullScreen {
    return Intl.message('全屏', name: 'vodFullScreen', desc: '', args: []);
  }

  /// `选集 · 共 {count} 集`
  String vodEpisodesCount(Object count) {
    return Intl.message('选集 · 共 ${count} 集', name: 'vodEpisodesCount', desc: '', args: [count]);
  }

  /// `暂无可切换的线路`
  String get vodNoLineToSwitch {
    return Intl.message('暂无可切换的线路', name: 'vodNoLineToSwitch', desc: '', args: []);
  }

  /// `左右切换线路 · 菜单选线路`
  String get vodLiveKeyHints {
    return Intl.message('左右切换线路 · 菜单选线路', name: 'vodLiveKeyHints', desc: '', args: []);
  }

  /// `左右快退快进 · 菜单选集 · 数字键选集`
  String get vodVodKeyHints {
    return Intl.message('左右快退快进 · 菜单选集 · 数字键选集', name: 'vodVodKeyHints', desc: '', args: []);
  }

  /// `无频道数据`
  String get vodNoChannelData {
    return Intl.message('无频道数据', name: 'vodNoChannelData', desc: '', args: []);
  }

  /// `该分组无频道`
  String get vodGroupNoChannels {
    return Intl.message('该分组无频道', name: 'vodGroupNoChannels', desc: '', args: []);
  }

  /// `节目单`
  String get vodProgramGuide {
    return Intl.message('节目单', name: 'vodProgramGuide', desc: '', args: []);
  }

  /// `切换源`
  String get vodSwitchSource {
    return Intl.message('切换源', name: 'vodSwitchSource', desc: '', args: []);
  }

  /// `本地`
  /// `下载中…{percent}%`
  String vodDownloading(Object percent) {
    return Intl.message('下载中…${percent}%', name: 'vodDownloading', desc: '', args: [percent]);
  }

  /// `扫一扫`
  String get setScan {
    return Intl.message('扫一扫', name: 'setScan', desc: '', args: []);
  }

  /// `将二维码放入取景框内，即可自动识别`
  String get setFlashlight {
    return Intl.message('闪光灯', name: 'setFlashlight', desc: '', args: []);
  }

  String get setScanHint {
    return Intl.message('将二维码放入取景框内，即可自动识别', name: 'setScanHint', desc: '', args: []);
  }

  String get setCameraUnavailable {
    return Intl.message('相机不可用\n请检查相机权限后重试', name: 'setCameraUnavailable', desc: '', args: []);
  }

  /// `赞赏榜`
  String get setDonateList {
    return Intl.message('赞赏榜', name: 'setDonateList', desc: '', args: []);
  }

  /// `使用微信扫一扫下方赞赏码，支持本软件！`
  String get setDonateWechatTip {
    return Intl.message('使用微信扫一扫下方赞赏码，支持本软件！', name: 'setDonateWechatTip', desc: '', args: []);
  }

  /// `🌈特别鸣谢以下老铁！`
  String get setDonateThanks {
    return Intl.message('🌈特别鸣谢以下老铁！', name: 'setDonateThanks', desc: '', args: []);
  }

  /// `若有遗漏请前往 GitHub 联系我补充`
  String get setDonateMissingTip {
    return Intl.message('若有遗漏请前往 GitHub 联系我补充', name: 'setDonateMissingTip', desc: '', args: []);
  }

  /// `字体设置`
  String get setFontSettings {
    return Intl.message('字体设置', name: 'setFontSettings', desc: '', args: []);
  }

  /// `字体大小`
  String get setFontSize {
    return Intl.message('字体大小', name: 'setFontSize', desc: '', args: []);
  }

  /// `下载中`
  String get setDownloading {
    return Intl.message('下载中', name: 'setDownloading', desc: '', args: []);
  }

  /// `使用`
  String get setUse {
    return Intl.message('使用', name: 'setUse', desc: '', args: []);
  }

  /// `关于应用`
  String get setAboutApp {
    return Intl.message('关于应用', name: 'setAboutApp', desc: '', args: []);
  }

  /// `扫码赞赏`
  String get setScanToDonate {
    return Intl.message('扫码赞赏', name: 'setScanToDonate', desc: '', args: []);
  }

  /// `订阅管理`
  String get setSubscriptionManagement {
    return Intl.message('订阅管理', name: 'setSubscriptionManagement', desc: '', args: []);
  }

  /// `管理直播与影视订阅、开启或关闭源`

  /// `超时自动切换线路`
  String get setTimeoutSwitchLine {
    return Intl.message('超时自动切换线路', name: 'setTimeoutSwitchLine', desc: '', args: []);
  }

  /// `超过多少秒未播放则自动切换下一个线路`
  String get setTimeoutSwitchLineSubtitle {
    return Intl.message('超过多少秒未播放则自动切换下一个线路', name: 'setTimeoutSwitchLineSubtitle', desc: '', args: []);
  }

  /// `外观`
  String get setAppearance {
    return Intl.message('外观', name: 'setAppearance', desc: '', args: []);
  }

  /// `字体`
  String get setFont {
    return Intl.message('字体', name: 'setFont', desc: '', args: []);
  }

  /// `背景美化`
  String get setBackground {
    return Intl.message('背景美化', name: 'setBackground', desc: '', args: []);
  }

  /// `未播放时的屏幕背景,每日更换图片`
  String get setBackgroundSubtitle {
    return Intl.message('未播放时的屏幕背景,每日更换图片', name: 'setBackgroundSubtitle', desc: '', args: []);
  }

  /// `播放与网络`
  String get setPlaybackNetwork {
    return Intl.message('播放与网络', name: 'setPlaybackNetwork', desc: '', args: []);
  }

  /// `远程配置`
  /// `手机协助`
  String get setPhoneAssistConnected {
    return Intl.message('协助已连接', name: 'setPhoneAssistConnected', desc: '', args: []);
  }

  String get setPhoneAssist {
    return Intl.message('手机协助', name: 'setPhoneAssist', desc: '', args: []);
  }

  /// `手机扫码协助电视完成配置`
  String get setPhoneAssistTip {
    return Intl.message('手机扫码协助电视完成配置', name: 'setPhoneAssistTip', desc: '', args: []);
  }

  /// `任意手机扫码打开网页，可推送订阅链接和远程配置链接；装了极简TV 的手机扫码可同步订阅与设置到电视。请确保手机与电视在同一 Wi-Fi 网络。`
  String get setPhoneAssistDesc {
    return Intl.message(
      '任意手机扫码打开网页，可推送订阅链接和远程配置链接；装了极简TV 的手机扫码可同步订阅与设置到电视。请确保手机与电视在同一 Wi-Fi 网络。',
      name: 'setPhoneAssistDesc',
      desc: '',
      args: [],
    );
  }

  /// `手机扫码打开输入网页，发送后内容会填入当前输入框。请确保手机与电视在同一 Wi-Fi 网络。`
  String get setPhoneAssistFillTip {
    return Intl.message('手机扫码打开输入网页，发送后内容会填入当前输入框。请确保手机与电视在同一 Wi-Fi 网络。', name: 'setPhoneAssistFillTip', desc: '', args: []);
  }

  String get setRemoteConfig {
    return Intl.message('远程配置', name: 'setRemoteConfig', desc: '', args: []);
  }

  /// `数据代理`
  String get setDataProxy {
    return Intl.message('数据代理', name: 'setDataProxy', desc: '', args: []);
  }

  /// `默认关闭，手动选择线路后用于 GitHub 资源访问`
  String get setDataProxySubtitle {
    return Intl.message('默认关闭，手动选择线路后用于 GitHub 资源访问', name: 'setDataProxySubtitle', desc: '', args: []);
  }

  /// `关闭（直连）`
  String get setDirect {
    return Intl.message('关闭（直连）', name: 'setDirect', desc: '', args: []);
  }

  /// `更新`
  String get setUpdate {
    return Intl.message('更新', name: 'setUpdate', desc: '', args: []);
  }

  /// `自动更新`
  String get setAutoUpdate {
    return Intl.message('自动更新', name: 'setAutoUpdate', desc: '', args: []);
  }

  /// `发现新版本将会自动下载并安装`
  String get setAutoUpdateSubtitle {
    return Intl.message('发现新版本将会自动下载并安装', name: 'setAutoUpdateSubtitle', desc: '', args: []);
  }

  /// `更新提示免打扰`
  String get setUpdateDoNotDisturb {
    return Intl.message('更新提示免打扰', name: 'setUpdateDoNotDisturb', desc: '', args: []);
  }

  /// `开启后,播放页面的更新弹窗将会变成普通的消息提醒`
  String get setUpdateDoNotDisturbSubtitle {
    return Intl.message('开启后,播放页面的更新弹窗将会变成普通的消息提醒', name: 'setUpdateDoNotDisturbSubtitle', desc: '', args: []);
  }

  /// `成人内容`
  String get setAdultContent {
    return Intl.message('成人内容', name: 'setAdultContent', desc: '', args: []);
  }

  /// `显示成人内容源`
  String get setShowAdultSources {
    return Intl.message('显示成人内容源', name: 'setShowAdultSources', desc: '', args: []);
  }

  /// `默认隐藏标记为成人内容的影视源`
  String get setShowAdultSourcesSubtitle {
    return Intl.message('默认隐藏标记为成人内容的影视源', name: 'setShowAdultSourcesSubtitle', desc: '', args: []);
  }

  /// `返回`
  String get setBack {
    return Intl.message('返回', name: 'setBack', desc: '', args: []);
  }

  /// `测速中…`
  String get setProxyTesting {
    return Intl.message('测速中…', name: 'setProxyTesting', desc: '', args: []);
  }

  /// `手动选择线路`
  String get setManualSelectRoute {
    return Intl.message('手动选择线路', name: 'setManualSelectRoute', desc: '', args: []);
  }

  /// `主题色`
  String get setThemeColor {
    return Intl.message('主题色', name: 'setThemeColor', desc: '', args: []);
  }

  /// `主题色 {name}`
  String setThemeColorName(Object name) {
    return Intl.message('主题色 ${name}', name: 'setThemeColorName', desc: '', args: [name]);
  }

  /// `无法获取本机IP`
  String get setGetLocalIpFailed {
    return Intl.message('无法获取本机IP', name: 'setGetLocalIpFailed', desc: '', args: []);
  }

  /// `远程配置项`
  String get setRemoteConfigItem {
    return Intl.message('远程配置项', name: 'setRemoteConfigItem', desc: '', args: []);
  }

  /// `处理远程配置`
  String get setProcessingRemoteConfig {
    return Intl.message('处理远程配置', name: 'setProcessingRemoteConfig', desc: '', args: []);
  }

  /// `应用配置成功`
  String get setApplyConfigSuccess {
    return Intl.message('应用配置成功', name: 'setApplyConfigSuccess', desc: '', args: []);
  }

  /// `远程配置已生效，远程配置修改后将会覆盖应用内设置，请知悉`
  String get setRemoteConfigActiveTip {
    return Intl.message('远程配置已生效，远程配置修改后将会覆盖应用内设置，请知悉', name: 'setRemoteConfigActiveTip', desc: '', args: []);
  }

  /// `请输入远程配置地址`
  String get setRemoteConfigAddressHint {
    return Intl.message('请输入远程配置地址', name: 'setRemoteConfigAddressHint', desc: '', args: []);
  }

  /// `远程配置地址`
  String get setRemoteConfigAddress {
    return Intl.message('远程配置地址', name: 'setRemoteConfigAddress', desc: '', args: []);
  }

  /// `请输入可访问的 http 链接`
  String get setEnterAccessibleHttpLink {
    return Intl.message('请输入可访问的 http 链接', name: 'setEnterAccessibleHttpLink', desc: '', args: []);
  }

  /// `应用远程配置`
  String get setApplyRemoteConfig {
    return Intl.message('应用远程配置', name: 'setApplyRemoteConfig', desc: '', args: []);
  }

  /// `删除远程配置`
  String get setDeleteRemoteConfig {
    return Intl.message('删除远程配置', name: 'setDeleteRemoteConfig', desc: '', args: []);
  }

  /// `手机扫描下方二维码进行推送远程配置地址`
  String get setRemoteConfigScanTip {
    return Intl.message('手机扫描下方二维码进行推送远程配置地址', name: 'setRemoteConfigScanTip', desc: '', args: []);
  }

  String get setRemoteConfigDesc {
    return Intl.message('通过远程链接导入配置，应用后将自动获取最新配置并覆盖应用内设置。', name: 'setRemoteConfigDesc', desc: '', args: []);
  }

  String get setRemoteConfigScanPush {
    return Intl.message('手机扫码推送', name: 'setRemoteConfigScanPush', desc: '', args: []);
  }

  /// `设备已连接`
  String get setDeviceConnected {
    return Intl.message('设备已连接', name: 'setDeviceConnected', desc: '', args: []);
  }

  /// `连接失败`
  String get setConnectionFailed {
    return Intl.message('连接失败', name: 'setConnectionFailed', desc: '', args: []);
  }

  /// `连接已断开`
  String get setConnectionDisconnected {
    return Intl.message('连接已断开', name: 'setConnectionDisconnected', desc: '', args: []);
  }

  /// `本地添加`
  String get setAddLocal {
    return Intl.message('本地添加', name: 'setAddLocal', desc: '', args: []);
  }

  /// `网络添加`
  String get setAddOnline {
    return Intl.message('网络添加', name: 'setAddOnline', desc: '', args: []);
  }

  /// `设备连接成功，可以同步啦！`
  String get setDeviceConnectedSyncTip {
    return Intl.message('设备连接成功，可以同步啦！', name: 'setDeviceConnectedSyncTip', desc: '', args: []);
  }

  /// `立即同步`
  String get setSyncNow {
    return Intl.message('立即同步', name: 'setSyncNow', desc: '', args: []);
  }

  /// `设备连接成功 您可以同步下列数据到移动端：`
  String get setDeviceConnectedSyncListTip {
    return Intl.message('设备连接成功\n您可以同步下列数据到移动端：', name: 'setDeviceConnectedSyncListTip', desc: '', args: []);
  }

  /// `同步所有设置`
  String get setSyncAllSettings {
    return Intl.message('同步所有设置', name: 'setSyncAllSettings', desc: '', args: []);
  }

  /// `同步订阅源`
  String get setSyncSubscriptions {
    return Intl.message('同步订阅源', name: 'setSyncSubscriptions', desc: '', args: []);
  }

  /// `同步字体设置`
  String get setSyncFontSettings {
    return Intl.message('同步字体设置', name: 'setSyncFontSettings', desc: '', args: []);
  }

  /// `同步美化设置`
  String get setSyncBackgroundSettings {
    return Intl.message('同步美化设置', name: 'setSyncBackgroundSettings', desc: '', args: []);
  }

  /// `已开启 {enabled}/{total} 个源`
  String setSourcesEnabledCount(Object enabled, Object total) {
    return Intl.message('已开启 ${enabled}/${total} 个源', name: 'setSourcesEnabledCount', desc: '', args: [enabled, total]);
  }

  /// `源设置`
  String get setSourceSettings {
    return Intl.message('源设置', name: 'setSourceSettings', desc: '', args: []);
  }

  /// `已切换到影视首页`
  String get setSwitchedToVodHome {
    return Intl.message('已切换到影视首页', name: 'setSwitchedToVodHome', desc: '', args: []);
  }

  /// `{name} · 源设置`
  String setSourceSettingsTitle(Object name) {
    return Intl.message('${name} · 源设置', name: 'setSourceSettingsTitle', desc: '', args: [name]);
  }

  /// `成人内容开关关闭时不显示`
  String get setAdultHiddenTip {
    return Intl.message('成人内容开关关闭时不显示', name: 'setAdultHiddenTip', desc: '', args: []);
  }

  /// `正在识别订阅`
  String get setIdentifyingSubscription {
    return Intl.message('正在识别订阅', name: 'setIdentifyingSubscription', desc: '', args: []);
  }

  /// `已添加影视订阅`
  String get setVodSubscriptionAdded {
    return Intl.message('已添加影视订阅', name: 'setVodSubscriptionAdded', desc: '', args: []);
  }

  /// `正在刷新订阅…`
  String get setRefreshingSubscription {
    return Intl.message('正在刷新订阅…', name: 'setRefreshingSubscription', desc: '', args: []);
  }

  /// `订阅已刷新`
  String get setSubscriptionRefreshed {
    return Intl.message('订阅已刷新', name: 'setSubscriptionRefreshed', desc: '', args: []);
  }

  /// `刷新失败，请检查网络后重试`
  String get setSubscriptionRefreshFailed {
    return Intl.message('刷新失败，请检查网络后重试', name: 'setSubscriptionRefreshFailed', desc: '', args: []);
  }

  /// `数据同步`
  String get setDataSync {
    return Intl.message('数据同步', name: 'setDataSync', desc: '', args: []);
  }

  /// `正在同步…`
  String get setSyncing {
    return Intl.message('正在同步…', name: 'setSyncing', desc: '', args: []);
  }

  /// `同步成功`
  String get setSyncSuccess {
    return Intl.message('同步成功', name: 'setSyncSuccess', desc: '', args: []);
  }

  /// `同步失败`
  String get setSyncFailed {
    return Intl.message('同步失败', name: 'setSyncFailed', desc: '', args: []);
  }

  /// `新版本开始下载，稍后为您自动安装`
  String get newVersionDownloading {
    return Intl.message('新版本开始下载，稍后为您自动安装', name: 'newVersionDownloading', desc: '', args: []);
  }

  /// `已是最后一个节目`
  String get lastProgram {
    return Intl.message('已是最后一个节目', name: 'lastProgram', desc: '', args: []);
  }

  /// `已是第一个节目`
  String get firstProgram {
    return Intl.message('已是第一个节目', name: 'firstProgram', desc: '', args: []);
  }

  /// `🤣没有更多线路！`
  String get noMoreLines {
    return Intl.message('🤣没有更多线路！', name: 'noMoreLines', desc: '', args: []);
  }

  /// `进入设置`
  String get openSettings {
    return Intl.message('进入设置', name: 'openSettings', desc: '', args: []);
  }

  /// `打开频道列表`
  String get openChannelList {
    return Intl.message('打开频道列表', name: 'openChannelList', desc: '', args: []);
  }

  /// `上一个节目`
  String get previousProgram {
    return Intl.message('上一个节目', name: 'previousProgram', desc: '', args: []);
  }

  /// `下一个节目`
  String get nextProgram {
    return Intl.message('下一个节目', name: 'nextProgram', desc: '', args: []);
  }

  /// `已是第一个频道`
  String get firstChannel {
    return Intl.message('已是第一个频道', name: 'firstChannel', desc: '', args: []);
  }

  /// `已是最后一个频道`
  String get lastChannel {
    return Intl.message('已是最后一个频道', name: 'lastChannel', desc: '', args: []);
  }

  /// `无节目数据，请重新选台`
  String get noProgramDataReselect {
    return Intl.message('无节目数据，请重新选台', name: 'noProgramDataReselect', desc: '', args: []);
  }

  /// `开始播放：{channel}`
  String startPlayingChannel(Object channel) {
    return Intl.message('开始播放：${channel}', name: 'startPlayingChannel', desc: '', args: [channel]);
  }

  /// `播放画面，确认打开频道列表`
  String get playbackSurfaceSemantic {
    return Intl.message('播放画面，确认打开频道列表', name: 'playbackSurfaceSemantic', desc: '', args: []);
  }

  /// `使用微信扫一扫，为我打赏！`
  String get wechatRewardTitle {
    return Intl.message('使用微信扫一扫，为我打赏！', name: 'wechatRewardTitle', desc: '', args: []);
  }

  /// `赞赏名单`
  String get rewardList {
    return Intl.message('赞赏名单', name: 'rewardList', desc: '', args: []);
  }

  /// `订阅源`
  String get subscriptionSource {
    return Intl.message('订阅源', name: 'subscriptionSource', desc: '', args: []);
  }

  /// `添加{source}`
  String addSourceHeading(Object source) {
    return Intl.message('添加${source}', name: 'addSourceHeading', desc: '', args: [source]);
  }

  /// `请输入可访问的 http 链接`
  String get pushLinkHint {
    return Intl.message('请输入可访问的 http 链接', name: 'pushLinkHint', desc: '', args: []);
  }

  /// `立即推送`
  String get pushNow {
    return Intl.message('立即推送', name: 'pushNow', desc: '', args: []);
  }

  /// `经典红`
  String get themeColorClassicRed {
    return Intl.message('经典红', name: 'themeColorClassicRed', desc: '', args: []);
  }

  /// `天空蓝`
  String get themeColorSkyBlue {
    return Intl.message('天空蓝', name: 'themeColorSkyBlue', desc: '', args: []);
  }

  /// `翡翠绿`
  String get themeColorEmeraldGreen {
    return Intl.message('翡翠绿', name: 'themeColorEmeraldGreen', desc: '', args: []);
  }

  /// `活力橙`
  String get themeColorVibrantOrange {
    return Intl.message('活力橙', name: 'themeColorVibrantOrange', desc: '', args: []);
  }

  /// `梦幻紫`
  String get themeColorDreamPurple {
    return Intl.message('梦幻紫', name: 'themeColorDreamPurple', desc: '', args: []);
  }

  /// `清新青`
  String get themeColorFreshTeal {
    return Intl.message('清新青', name: 'themeColorFreshTeal', desc: '', args: []);
  }

  /// `樱花粉`
  String get themeColorCherryPink {
    return Intl.message('樱花粉', name: 'themeColorCherryPink', desc: '', args: []);
  }

  /// `发现新版本，请及时更新哦！`
  String get newVersionUpdateHint {
    return Intl.message('发现新版本，请及时更新哦！', name: 'newVersionUpdateHint', desc: '', args: []);
  }

  /// `正在处理…`
  String get processing {
    return Intl.message('正在处理…', name: 'processing', desc: '', args: []);
  }

  /// `同步成功`
  String get syncSuccess {
    return Intl.message('同步成功', name: 'syncSuccess', desc: '', args: []);
  }

  /// `远程配置无法解析`
  String get remoteConfigParseError {
    return Intl.message('远程配置无法解析', name: 'remoteConfigParseError', desc: '', args: []);
  }

  /// `直连`
  String get directConnection {
    return Intl.message('直连', name: 'directConnection', desc: '', args: []);
  }

  /// `不可用`
  String get unavailable {
    return Intl.message('不可用', name: 'unavailable', desc: '', args: []);
  }

  /// `返回内容无效`
  String get invalidResponseContent {
    return Intl.message('返回内容无效', name: 'invalidResponseContent', desc: '', args: []);
  }

  /// `线路 {route} 返回内容无效`
  String routeInvalidResponseContent(Object route) {
    return Intl.message('线路 ${route} 返回内容无效', name: 'routeInvalidResponseContent', desc: '', args: [route]);
  }

  /// `线路返回 HTML 错误页`
  String get routeHtmlErrorPage {
    return Intl.message('线路返回 HTML 错误页', name: 'routeHtmlErrorPage', desc: '', args: []);
  }

  /// `下载中断 {received}/{total}`
  String downloadInterrupted(Object received, Object total) {
    return Intl.message('下载中断 ${received}/${total}', name: 'downloadInterrupted', desc: '', args: [received, total]);
  }

  /// `插件加载失败：{error}`
  String pluginLoadFailed(Object error) {
    return Intl.message('插件加载失败：${error}', name: 'pluginLoadFailed', desc: '', args: [error]);
  }

  /// `插件缺少 meta`
  String get pluginMissingMeta {
    return Intl.message('插件缺少 meta', name: 'pluginMissingMeta', desc: '', args: []);
  }

  /// `插件 meta 不完整`
  String get pluginMetaIncomplete {
    return Intl.message('插件 meta 不完整', name: 'pluginMetaIncomplete', desc: '', args: []);
  }

  /// `插件协议版本过高，请更新应用`
  String get pluginProtocolTooNew {
    return Intl.message('插件协议版本过高，请更新应用', name: 'pluginProtocolTooNew', desc: '', args: []);
  }

  /// `插件初始化失败：{error}`
  String pluginInitFailed(Object error) {
    return Intl.message('插件初始化失败：${error}', name: 'pluginInitFailed', desc: '', args: [error]);
  }

  /// `插件已卸载`
  String get pluginUnloaded {
    return Intl.message('插件已卸载', name: 'pluginUnloaded', desc: '', args: []);
  }

  /// `该源不支持此功能`
  String get sourceFeatureUnsupported {
    return Intl.message('该源不支持此功能', name: 'sourceFeatureUnsupported', desc: '', args: []);
  }

  /// `插件响应超时`
  String get pluginResponseTimeout {
    return Intl.message('插件响应超时', name: 'pluginResponseTimeout', desc: '', args: []);
  }

  /// `插件执行失败：{error}`
  String pluginExecutionFailed(Object error) {
    return Intl.message('插件执行失败：${error}', name: 'pluginExecutionFailed', desc: '', args: [error]);
  }

  /// `插件调用失败`
  String get pluginCallFailed {
    return Intl.message('插件调用失败', name: 'pluginCallFailed', desc: '', args: []);
  }

  /// `未设置站点线路`
  String get siteLineNotSet {
    return Intl.message('未设置站点线路', name: 'siteLineNotSet', desc: '', args: []);
  }

  /// `宿主不支持 {method}`
  String hostMethodUnsupported(Object method) {
    return Intl.message('宿主不支持 ${method}', name: 'hostMethodUnsupported', desc: '', args: [method]);
  }

  /// `请求地址不合法`
  String get invalidRequestUrl {
    return Intl.message('请求地址不合法', name: 'invalidRequestUrl', desc: '', args: []);
  }

  /// `只允许 http/https 请求`
  String get onlyHttpRequestsAllowed {
    return Intl.message('只允许 http/https 请求', name: 'onlyHttpRequestsAllowed', desc: '', args: []);
  }

  /// `响应体过大`
  String get responseTooLarge {
    return Intl.message('响应体过大', name: 'responseTooLarge', desc: '', args: []);
  }

  /// `响应不是合法 JSON`
  String get responseNotValidJson {
    return Intl.message('响应不是合法 JSON', name: 'responseNotValidJson', desc: '', args: []);
  }

  /// `网络请求失败：{error}`
  String networkRequestFailed(Object error) {
    return Intl.message('网络请求失败：${error}', name: 'networkRequestFailed', desc: '', args: [error]);
  }

  /// `不支持的摘要算法 {algorithm}`
  String unsupportedDigestAlgorithm(Object algorithm) {
    return Intl.message('不支持的摘要算法 ${algorithm}', name: 'unsupportedDigestAlgorithm', desc: '', args: [algorithm]);
  }

  /// `AES 加密失败：{error}`
  String aesEncryptFailed(Object error) {
    return Intl.message('AES 加密失败：${error}', name: 'aesEncryptFailed', desc: '', args: [error]);
  }

  /// `AES 解密失败：{error}`
  String aesDecryptFailed(Object error) {
    return Intl.message('AES 解密失败：${error}', name: 'aesDecryptFailed', desc: '', args: [error]);
  }

  /// `电影`
  String get vodTypeMovie {
    return Intl.message('电影', name: 'vodTypeMovie', desc: '', args: []);
  }

  /// `剧集`
  String get vodTypeSeries {
    return Intl.message('剧集', name: 'vodTypeSeries', desc: '', args: []);
  }

  /// `动漫`
  String get vodTypeAnime {
    return Intl.message('动漫', name: 'vodTypeAnime', desc: '', args: []);
  }

  /// `综艺`
  String get vodTypeVariety {
    return Intl.message('综艺', name: 'vodTypeVariety', desc: '', args: []);
  }

  /// `纪录片`
  String get vodTypeDocumentary {
    return Intl.message('纪录片', name: 'vodTypeDocumentary', desc: '', args: []);
  }

  /// `短剧`
  String get vodTypeShort {
    return Intl.message('短剧', name: 'vodTypeShort', desc: '', args: []);
  }

  /// `直播`
  String get vodTypeLive {
    return Intl.message('直播', name: 'vodTypeLive', desc: '', args: []);
  }

  /// `更新至 {count} 集`
  String vodUpdatedToEpisode(Object count) {
    return Intl.message('更新至 ${count} 集', name: 'vodUpdatedToEpisode', desc: '', args: [count]);
  }

  /// `连载中`
  String get vodOngoing {
    return Intl.message('连载中', name: 'vodOngoing', desc: '', args: []);
  }

  /// `全 {count} 集`
  String vodTotalEpisodes(Object count) {
    return Intl.message('全 ${count} 集', name: 'vodTotalEpisodes', desc: '', args: [count]);
  }

  /// `已完结`
  String get vodSeriesFinished {
    return Intl.message('已完结', name: 'vodSeriesFinished', desc: '', args: []);
  }

  /// `即将上线`
  String get vodUpcoming {
    return Intl.message('即将上线', name: 'vodUpcoming', desc: '', args: []);
  }

  /// `播放列表`
  String get playlist {
    return Intl.message('播放列表', name: 'playlist', desc: '', args: []);
  }

  /// `导演`
  String get director {
    return Intl.message('导演', name: 'director', desc: '', args: []);
  }

  /// `演员`
  String get actor {
    return Intl.message('演员', name: 'actor', desc: '', args: []);
  }

  /// `请输入 http/https 订阅地址`
  String get enterSubscriptionUrl {
    return Intl.message('请输入 http/https 订阅地址', name: 'enterSubscriptionUrl', desc: '', args: []);
  }

  /// `该订阅已添加`
  String get subscriptionAlreadyAdded {
    return Intl.message('该订阅已添加', name: 'subscriptionAlreadyAdded', desc: '', args: []);
  }

  /// `订阅内容不是有效的插件列表`
  String get invalidPluginList {
    return Intl.message('订阅内容不是有效的插件列表', name: 'invalidPluginList', desc: '', args: []);
  }

  /// `订阅里没有可用源`
  String get noAvailableSourceInSubscription {
    return Intl.message('订阅里没有可用源', name: 'noAvailableSourceInSubscription', desc: '', args: []);
  }

  /// `影视订阅`
  String get vodSubscription {
    return Intl.message('影视订阅', name: 'vodSubscription', desc: '', args: []);
  }

  /// `下载失败，请检查网络或数据代理设置`
  String get downloadFailedCheckNetwork {
    return Intl.message('下载失败，请检查网络或数据代理设置', name: 'downloadFailedCheckNetwork', desc: '', args: []);
  }
}

class AppLocalizationDelegate extends LocalizationsDelegate<S> {
  const AppLocalizationDelegate();

  List<Locale> get supportedLocales {
    return const <Locale>[
      Locale.fromSubtags(languageCode: 'zh', countryCode: 'CN'),
      Locale.fromSubtags(languageCode: 'en', countryCode: 'US'),
    ];
  }

  @override
  bool isSupported(Locale locale) => _isSupported(locale);
  @override
  Future<S> load(Locale locale) => S.load(locale);
  @override
  bool shouldReload(AppLocalizationDelegate old) => false;

  bool _isSupported(Locale locale) {
    for (var supportedLocale in supportedLocales) {
      if (supportedLocale.languageCode == locale.languageCode) {
        return true;
      }
    }
    return false;
  }
}
