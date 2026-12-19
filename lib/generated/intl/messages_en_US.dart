// DO NOT EDIT. This is code generated via package:intl/generate_localized.dart
// This is a library that provides messages for a en_US locale. All the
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
  String get localeName => 'en_US';

  static String m0(source) => "Add ${source}";
  static String m1(error) => "AES decryption failed: ${error}";
  static String m2(error) => "AES encryption failed: ${error}";
  static String m3(received, total) => "Download interrupted ${received}/${total}";
  static String m4(method) => "Host does not support ${method}";
  static String m5(index) => "Line ${index}";
  static String m6(line, channel) => "Playing line ${line}: ${channel}";
  static String m7(code) => "Server error (${code})";
  static String m8(error) => "Network request failed: ${error}";
  static String m9(version) => "New Version v${version}";
  static String m10(channel) => "${channel} cannot be played. Try another channel.";
  static String m11(error) => "Plugin execution failed: ${error}";
  static String m12(error) => "Failed to initialize plugin: ${error}";
  static String m13(error) => "Failed to load plugin: ${error}";
  static String m14(address) => "Push URL: ${address}";
  static String m15(route) => "Route ${route} returned invalid content";
  static String m18(name) => "${name} · Source Settings";
  static String m19(enabled, total) => "${enabled}/${total} sources enabled";
  static String m20(name) => "Theme Color ${name}";
  static String m21(channel) => "Now playing: ${channel}";
  static String m22(line) => "Switching to line ${line}…";
  static String m23(algorithm) => "Unsupported digest algorithm ${algorithm}";
  static String m24(percent) => "Brightness ${percent}%";
  static String m25(time) => "Continue · ${time}";
  static String m26(name) => "Continue ${name}";
  static String m27(name, time) => "Continue ${name} · ${time}";
  static String m28(percent) => "Downloading… ${percent}%";
  static String m29(minutes) => "${minutes} min";
  static String m30(number) => "Episode ${number} not found";
  static String m31(label) => "Episode ${label}";
  static String m32(number) => "Episode ${number} is locked";
  static String m33(count) => "Episodes · ${count} total";
  static String m34(speed) => "Fast-forwarding at ${speed}x";
  static String m35(seconds) => "Playing next episode in ${seconds} seconds";
  static String m36(count) => "No playable address (resolver returned ${count} streams)";
  static String m37(name) => "Play ${name}";
  static String m38(kernel, error, info) => "Playback failed (${kernel} kernel): ${error}\n${info}";
  static String m39(error) => "Playback failed: ${error}";
  static String m40(score) => "${score}";
  static String m41(error) => "Search failed: ${error}";
  static String m42(count, query) => "No results for “${query}” in ${count} sources";
  static String m43(query, done, total) => "Searching all sources for “${query}”… ${done}/${total} sources done";
  static String m44(season) => "Season ${season}";
  static String m45(sign, seconds, time) => "${sign}${seconds}s · ${time}";
  static String m46(error) => "Failed to load source: ${error}";
  static String m47(format, scene, host, upstream) => "Format ${format} · ${scene} · ${host}${upstream}";
  static String m48(count) => "${count} episodes total";
  static String m49(count) => "Updated to episode ${count}";
  static String m50(status) => " · Upstream HTTP ${status}";
  static String m51(percent) => "Volume ${percent}%";
  static String m52(time) => "Watched up to ${time}";

  final messages = _notInlinedMessages(_notInlinedMessages);
  static Map<String, Function> _notInlinedMessages(_) => <String, Function>{
    "actor": MessageLookupByLibrary.simpleMessage("Actor"),
    "addDataSource": MessageLookupByLibrary.simpleMessage("Add Subscription"),
    "addFiledHintText": MessageLookupByLibrary.simpleMessage("Enter or paste a subscription link"),
    "addNoHttpLink": MessageLookupByLibrary.simpleMessage("Enter an http/https link"),
    "addRepeat": MessageLookupByLibrary.simpleMessage("This subscription has already been added"),
    "addSourceHeading": m0,
    "aesDecryptFailed": m1,
    "aesEncryptFailed": m2,
    "appName": MessageLookupByLibrary.simpleMessage("EasyTV"),
    "checkUpdate": MessageLookupByLibrary.simpleMessage("Check for Updates"),
    "createTime": MessageLookupByLibrary.simpleMessage("Created"),
    "dataSourceContent": MessageLookupByLibrary.simpleMessage("Add this subscription?"),
    "defaultText": MessageLookupByLibrary.simpleMessage("Default"),
    "delete": MessageLookupByLibrary.simpleMessage("Delete"),
    "dialogCancel": MessageLookupByLibrary.simpleMessage("Cancel"),
    "dialogConfirm": MessageLookupByLibrary.simpleMessage("Confirm"),
    "dialogDeleteContent": MessageLookupByLibrary.simpleMessage("Delete this subscription?"),
    "dialogTitle": MessageLookupByLibrary.simpleMessage("Notice"),
    "directConnection": MessageLookupByLibrary.simpleMessage("Direct"),
    "director": MessageLookupByLibrary.simpleMessage("Director"),
    "downloadFailedCheckNetwork": MessageLookupByLibrary.simpleMessage(
      "Download failed. Please check your network or data proxy settings.",
    ),
    "downloadInterrupted": m3,
    "editLinkBase": MessageLookupByLibrary.simpleMessage("Link Base"),
    "edit": MessageLookupByLibrary.simpleMessage("Edit"),
    "enterSubscriptionUrl": MessageLookupByLibrary.simpleMessage("Please enter an http/https subscription URL"),
    "findNewVersion": MessageLookupByLibrary.simpleMessage("Update Available"),
    "firstChannel": MessageLookupByLibrary.simpleMessage("This is the first channel"),
    "firstProgram": MessageLookupByLibrary.simpleMessage("This is the first program"),
    "fullScreen": MessageLookupByLibrary.simpleMessage("Fullscreen"),
    "getDefaultError": MessageLookupByLibrary.simpleMessage("Failed to load the default subscription"),
    "homePage": MessageLookupByLibrary.simpleMessage("Homepage"),
    "hostMethodUnsupported": m4,
    "inUse": MessageLookupByLibrary.simpleMessage("In Use"),
    "invalidPluginList": MessageLookupByLibrary.simpleMessage("Subscription content is not a valid plugin list"),
    "invalidRequestUrl": MessageLookupByLibrary.simpleMessage("Invalid request URL"),
    "invalidResponseContent": MessageLookupByLibrary.simpleMessage("Invalid response content"),
    "landscape": MessageLookupByLibrary.simpleMessage("Landscape"),
    "lastChannel": MessageLookupByLibrary.simpleMessage("This is the last channel"),
    "lastProgram": MessageLookupByLibrary.simpleMessage("This is the last program"),
    "latestVersion": MessageLookupByLibrary.simpleMessage("Already Up to Date"),
    "lineIndex": m5,
    "lineToast": m6,
    "loading": MessageLookupByLibrary.simpleMessage("Loading…"),
    "netBadResponse": m7,
    "netCancel": MessageLookupByLibrary.simpleMessage("Request Canceled"),
    "netReceiveTimeout": MessageLookupByLibrary.simpleMessage("Response timed out"),
    "netSendTimeout": MessageLookupByLibrary.simpleMessage("Request timed out"),
    "netTimeOut": MessageLookupByLibrary.simpleMessage("Connection timed out"),
    "networkRequestFailed": m8,
    "newVersion": m9,
    "newVersionDownloading": MessageLookupByLibrary.simpleMessage("New version is downloading and will be installed automatically shortly"),
    "newVersionUpdateHint": MessageLookupByLibrary.simpleMessage("A new version is available. Please update soon!"),
    "nextProgram": MessageLookupByLibrary.simpleMessage("Next Program"),
    "noAvailableSourceInSubscription": MessageLookupByLibrary.simpleMessage("No available sources in this subscription"),
    "noEPG": MessageLookupByLibrary.simpleMessage("No Program Info"),
    "noFile": MessageLookupByLibrary.simpleMessage("File Not Found"),
    "noMoreLines": MessageLookupByLibrary.simpleMessage("🤣No more lines!"),
    "noProgramDataReselect": MessageLookupByLibrary.simpleMessage("No program data. Please select a channel again."),
    "okRefresh": MessageLookupByLibrary.simpleMessage("[OK] Refresh"),
    "onlyHttpRequestsAllowed": MessageLookupByLibrary.simpleMessage("Only http/https requests are allowed"),
    "openChannelList": MessageLookupByLibrary.simpleMessage("Open Channel List"),
    "openSettings": MessageLookupByLibrary.simpleMessage("Open Settings"),
    "parseError": MessageLookupByLibrary.simpleMessage("Failed to parse the subscription"),
    "pasterContent": MessageLookupByLibrary.simpleMessage("Copy a subscription link, then return here to add it automatically"),
    "playError": m10,
    "playReconnect": MessageLookupByLibrary.simpleMessage("Playback error. Reconnecting…"),
    "playbackSurfaceSemantic": MessageLookupByLibrary.simpleMessage("Video playback. Confirm to open the channel list."),
    "playlist": MessageLookupByLibrary.simpleMessage("Playlist"),
    "pluginCallFailed": MessageLookupByLibrary.simpleMessage("Plugin call failed"),
    "pluginExecutionFailed": m11,
    "pluginInitFailed": m12,
    "pluginLoadFailed": m13,
    "pluginMetaIncomplete": MessageLookupByLibrary.simpleMessage("Plugin meta is incomplete"),
    "pluginMissingMeta": MessageLookupByLibrary.simpleMessage("Plugin is missing meta"),
    "pluginProtocolTooNew": MessageLookupByLibrary.simpleMessage("Plugin protocol version is too new. Please update the app."),
    "pluginResponseTimeout": MessageLookupByLibrary.simpleMessage("Plugin response timed out"),
    "pluginUnloaded": MessageLookupByLibrary.simpleMessage("Plugin unloaded"),
    "portrait": MessageLookupByLibrary.simpleMessage("Portrait"),
    "previousProgram": MessageLookupByLibrary.simpleMessage("Previous Program"),
    "processing": MessageLookupByLibrary.simpleMessage("Processing…"),
    "pushAddress": m14,
    "pushLinkHint": MessageLookupByLibrary.simpleMessage("Enter an accessible HTTP link"),
    "pushNow": MessageLookupByLibrary.simpleMessage("Push Now"),
    "refresh": MessageLookupByLibrary.simpleMessage("Refresh"),
    "releaseHistory": MessageLookupByLibrary.simpleMessage("Release History"),
    "remoteConfigParseError": MessageLookupByLibrary.simpleMessage("Could not parse the remote config"),
    "responseNotValidJson": MessageLookupByLibrary.simpleMessage("Response is not valid JSON"),
    "responseTooLarge": MessageLookupByLibrary.simpleMessage("Response body too large"),
    "rewardList": MessageLookupByLibrary.simpleMessage("Donors"),
    "routeHtmlErrorPage": MessageLookupByLibrary.simpleMessage("The route returned an HTML error page"),
    "routeInvalidResponseContent": m15,
    "setAboutApp": MessageLookupByLibrary.simpleMessage("About"),
    "setAddLocal": MessageLookupByLibrary.simpleMessage("Add Local"),
    "setAddOnline": MessageLookupByLibrary.simpleMessage("Add Online"),
    "setAdultContent": MessageLookupByLibrary.simpleMessage("Adult Content"),
    "setAdultHiddenTip": MessageLookupByLibrary.simpleMessage("Hidden while the adult content switch is off"),
    "setAppearance": MessageLookupByLibrary.simpleMessage("Appearance"),
    "setApplyConfigSuccess": MessageLookupByLibrary.simpleMessage("Configuration applied successfully"),
    "setApplyRemoteConfig": MessageLookupByLibrary.simpleMessage("Apply Remote Config"),
    "setAutoUpdate": MessageLookupByLibrary.simpleMessage("Auto Update"),
    "setAutoUpdateSubtitle": MessageLookupByLibrary.simpleMessage("Automatically download and install new versions when available"),
    "setBack": MessageLookupByLibrary.simpleMessage("Back"),
    "setBackground": MessageLookupByLibrary.simpleMessage("Background"),
    "setBackgroundSubtitle": MessageLookupByLibrary.simpleMessage("Screen background when nothing is playing, changed daily"),
    "setCameraUnavailable": MessageLookupByLibrary.simpleMessage("Camera unavailable\nPlease check the camera permission and try again"),
    "setConnectionDisconnected": MessageLookupByLibrary.simpleMessage("Connection disconnected"),
    "setConnectionFailed": MessageLookupByLibrary.simpleMessage("Connection failed"),
    "setDataProxy": MessageLookupByLibrary.simpleMessage("Data Proxy"),
    "setDataProxySubtitle": MessageLookupByLibrary.simpleMessage("Off by default; select a route manually for GitHub resources"),
    "setDataSync": MessageLookupByLibrary.simpleMessage("Data Sync"),
    "setDefault": MessageLookupByLibrary.simpleMessage("Set as Default"),
    "setDeleteRemoteConfig": MessageLookupByLibrary.simpleMessage("Delete Remote Config"),
    "setDeviceConnected": MessageLookupByLibrary.simpleMessage("Device connected"),
    "setDeviceConnectedSyncListTip": MessageLookupByLibrary.simpleMessage(
      "Device connected\nYou can sync the following data to your mobile device:",
    ),
    "setDeviceConnectedSyncTip": MessageLookupByLibrary.simpleMessage("Device connected. You can sync now!"),
    "setDirect": MessageLookupByLibrary.simpleMessage("Off (Direct)"),
    "setDonateList": MessageLookupByLibrary.simpleMessage("Donors"),
    "setDonateMissingTip": MessageLookupByLibrary.simpleMessage("If anyone is missing, please contact me on GitHub to add them"),
    "setDonateThanks": MessageLookupByLibrary.simpleMessage("🌈Special thanks to the following supporters!"),
    "setDonateWechatTip": MessageLookupByLibrary.simpleMessage("Scan the QR code below with WeChat to support this app!"),
    "setDownloading": MessageLookupByLibrary.simpleMessage("Downloading"),
    "setEnterAccessibleHttpLink": MessageLookupByLibrary.simpleMessage("Enter an accessible HTTP link"),
    "setFont": MessageLookupByLibrary.simpleMessage("Font"),
    "setFontSettings": MessageLookupByLibrary.simpleMessage("Font Settings"),
    "setFontSize": MessageLookupByLibrary.simpleMessage("Font Size"),
    "setGetLocalIpFailed": MessageLookupByLibrary.simpleMessage("Failed to get the local IP address"),
    "setIdentifyingSubscription": MessageLookupByLibrary.simpleMessage("Identifying subscription"),
    "setManualSelectRoute": MessageLookupByLibrary.simpleMessage("Select a route manually"),
    "setPlaybackNetwork": MessageLookupByLibrary.simpleMessage("Playback & Network"),
    "setProcessingRemoteConfig": MessageLookupByLibrary.simpleMessage("Processing remote config"),
    "setProxyTesting": MessageLookupByLibrary.simpleMessage("Testing…"),
    "setRefreshingSubscription": MessageLookupByLibrary.simpleMessage("Refreshing subscription…"),
    "setPhoneAssistConnected": MessageLookupByLibrary.simpleMessage("Phone Assist Connected"),
    "setPhoneAssist": MessageLookupByLibrary.simpleMessage("Phone Assist"),
    "setPhoneAssistTip": MessageLookupByLibrary.simpleMessage("Use your phone to help set up this TV"),
    "setPhoneAssistDesc": MessageLookupByLibrary.simpleMessage(
      "Scan with any phone to push a subscription link or a remote config link from the web page. Scan with EasyTV on your phone to sync subscriptions and settings to this TV. Make sure both are on the same Wi-Fi network.",
    ),
    "setPhoneAssistFillTip": MessageLookupByLibrary.simpleMessage(
      "Scan with your phone to type on the web page; the text will fill this input. Make sure both are on the same Wi-Fi network.",
    ),
    "setRemoteConfig": MessageLookupByLibrary.simpleMessage("Remote Config"),
    "setRemoteConfigActiveTip": MessageLookupByLibrary.simpleMessage(
      "Remote config is active. Changes to it will override in-app settings.",
    ),
    "setRemoteConfigAddress": MessageLookupByLibrary.simpleMessage("Remote Config Address"),
    "setRemoteConfigAddressHint": MessageLookupByLibrary.simpleMessage("Enter the remote config address"),
    "setRemoteConfigItem": MessageLookupByLibrary.simpleMessage("Remote Config Item"),
    "setRemoteConfigScanTip": MessageLookupByLibrary.simpleMessage(
      "Scan the QR code below with your phone to push the remote config address",
    ),
    "setRemoteConfigDesc": MessageLookupByLibrary.simpleMessage(
      "Import settings from a remote link. Applying it fetches the latest config and overrides in-app settings.",
    ),
    "setRemoteConfigScanPush": MessageLookupByLibrary.simpleMessage("Push from Phone"),
    "setScan": MessageLookupByLibrary.simpleMessage("Scan"),
    "setFlashlight": MessageLookupByLibrary.simpleMessage("Flashlight"),
    "setScanHint": MessageLookupByLibrary.simpleMessage("Place the QR code inside the frame to scan"),
    "setScanToDonate": MessageLookupByLibrary.simpleMessage("Scan to Donate"),
    "setShowAdultSources": MessageLookupByLibrary.simpleMessage("Show Adult Content Sources"),
    "setShowAdultSourcesSubtitle": MessageLookupByLibrary.simpleMessage("VOD sources marked as adult content are hidden by default"),
    "setSourceSettings": MessageLookupByLibrary.simpleMessage("Source Settings"),
    "setSourceSettingsTitle": m18,
    "setSourcesEnabledCount": m19,
    "setSubscriptionManagement": MessageLookupByLibrary.simpleMessage("Subscription Management"),
    "setSubscriptionRefreshFailed": MessageLookupByLibrary.simpleMessage("Refresh failed. Check your network and try again"),
    "setSubscriptionRefreshed": MessageLookupByLibrary.simpleMessage("Subscription refreshed"),
    "setSwitchedToVodHome": MessageLookupByLibrary.simpleMessage("Switched to the VOD home"),
    "setSyncAllSettings": MessageLookupByLibrary.simpleMessage("Sync All Settings"),
    "setSyncBackgroundSettings": MessageLookupByLibrary.simpleMessage("Sync Background Settings"),
    "setSyncFailed": MessageLookupByLibrary.simpleMessage("Sync failed"),
    "setSyncFontSettings": MessageLookupByLibrary.simpleMessage("Sync Font Settings"),
    "setSyncNow": MessageLookupByLibrary.simpleMessage("Sync Now"),
    "setSyncSubscriptions": MessageLookupByLibrary.simpleMessage("Sync Subscription Sources"),
    "setSyncSuccess": MessageLookupByLibrary.simpleMessage("Sync successful"),
    "setSyncing": MessageLookupByLibrary.simpleMessage("Syncing…"),
    "setThemeColor": MessageLookupByLibrary.simpleMessage("Theme Color"),
    "setThemeColorName": m20,
    "setTimeoutSwitchLine": MessageLookupByLibrary.simpleMessage("Auto-switch Line on Timeout"),
    "setTimeoutSwitchLineSubtitle": MessageLookupByLibrary.simpleMessage(
      "Switch to the next line if playback does not start within the selected time",
    ),
    "setUpdate": MessageLookupByLibrary.simpleMessage("Updates"),
    "setUpdateDoNotDisturb": MessageLookupByLibrary.simpleMessage("Quiet Update Notifications"),
    "setUpdateDoNotDisturbSubtitle": MessageLookupByLibrary.simpleMessage(
      "When on, update pop-ups on the playback page become simple message notifications",
    ),
    "setUse": MessageLookupByLibrary.simpleMessage("Use"),
    "setVodSubscriptionAdded": MessageLookupByLibrary.simpleMessage("VOD subscription added"),
    "settings": MessageLookupByLibrary.simpleMessage("Settings"),
    "siteLineNotSet": MessageLookupByLibrary.simpleMessage("No site line configured"),
    "sourceFeatureUnsupported": MessageLookupByLibrary.simpleMessage("This source does not support this feature"),
    "startPlayingChannel": m21,
    "subscribe": MessageLookupByLibrary.simpleMessage("Subscriptions"),
    "subscriptionAlreadyAdded": MessageLookupByLibrary.simpleMessage("This subscription has already been added"),
    "subscriptionSource": MessageLookupByLibrary.simpleMessage("Subscription Source"),
    "switchLine": m22,
    "syncSuccess": MessageLookupByLibrary.simpleMessage("Sync successful"),
    "themeColorCherryPink": MessageLookupByLibrary.simpleMessage("Cherry Blossom Pink"),
    "themeColorClassicRed": MessageLookupByLibrary.simpleMessage("Classic Red"),
    "themeColorDreamPurple": MessageLookupByLibrary.simpleMessage("Dream Purple"),
    "themeColorEmeraldGreen": MessageLookupByLibrary.simpleMessage("Emerald Green"),
    "themeColorFreshTeal": MessageLookupByLibrary.simpleMessage("Fresh Teal"),
    "themeColorSkyBlue": MessageLookupByLibrary.simpleMessage("Sky Blue"),
    "themeColorVibrantOrange": MessageLookupByLibrary.simpleMessage("Vibrant Orange"),
    "tipChangeLine": MessageLookupByLibrary.simpleMessage("Switch Line"),
    "selectLine": MessageLookupByLibrary.simpleMessage("Select Line"),
    "nowPlaying": MessageLookupByLibrary.simpleMessage("Now Playing"),
    "tipChannelList": MessageLookupByLibrary.simpleMessage("Channels"),
    "tvParseParma": MessageLookupByLibrary.simpleMessage("Invalid Parameters"),
    "tvParsePushError": MessageLookupByLibrary.simpleMessage("Please push a valid subscription link"),
    "tvParseSuccess": MessageLookupByLibrary.simpleMessage("Pushed Successfully"),
    "tvPushContent": MessageLookupByLibrary.simpleMessage(
      "Note: Your phone and TV must be on the same Wi-Fi network.\n1. Scan with EasyTV on your phone to add data and sync both ways.\n2. Scan with another app, enter the subscription link on the result page, and tap Push to add it.",
    ),
    "tvScanTip": MessageLookupByLibrary.simpleMessage("Scan to Add a Subscription"),
    "unavailable": MessageLookupByLibrary.simpleMessage("Unavailable"),
    "unsupportedDigestAlgorithm": m23,
    "update": MessageLookupByLibrary.simpleMessage("Update Now"),
    "updateContent": MessageLookupByLibrary.simpleMessage("What's New"),
    "updateTime": MessageLookupByLibrary.simpleMessage("Updated"),
    "vodAscending": MessageLookupByLibrary.simpleMessage("Ascending"),
    "vodAutoNextCancelled": MessageLookupByLibrary.simpleMessage("Auto-play next episode cancelled"),
    "vodBack": MessageLookupByLibrary.simpleMessage("Back"),
    "vodErrorLoginRequired": MessageLookupByLibrary.simpleMessage("This source requires sign-in or isn't accessible"),
    "vodErrorRateLimited": MessageLookupByLibrary.simpleMessage("Too many requests. Please try again later."),
    "vodErrorParseFailed": MessageLookupByLibrary.simpleMessage("Couldn't parse the content. This source may no longer be available."),
    "vodErrorUnsupported": MessageLookupByLibrary.simpleMessage("This content or format isn't supported. Try another line or source."),
    "vodErrorNoPlayable": MessageLookupByLibrary.simpleMessage("No playable address available"),
    "vodErrorInvalidSubscription": MessageLookupByLibrary.simpleMessage("Invalid subscription. Check the link and try again."),
    "vodErrorResourceNotFound": MessageLookupByLibrary.simpleMessage("This resource no longer exists. Try another source."),
    "vodErrorSourceUnavailable": MessageLookupByLibrary.simpleMessage(
      "This source is unavailable right now. Try again later or switch sources.",
    ),
    "vodErrorServer": MessageLookupByLibrary.simpleMessage("The source service returned an error. Please try again later."),
    "vodErrorPlaybackRetry": MessageLookupByLibrary.simpleMessage("Playback failed. Try another line or try again later."),
    "pressBackAgainToExit": MessageLookupByLibrary.simpleMessage("Press back again to exit"),
    "vodBackToTop": MessageLookupByLibrary.simpleMessage("Back to Top"),
    "vodBrightness": m24,
    "vodBrowseHome": MessageLookupByLibrary.simpleMessage("Browse Home"),
    "vodCastAndCrew": MessageLookupByLibrary.simpleMessage("Cast & Crew"),
    "vodCategories": MessageLookupByLibrary.simpleMessage("Categories"),
    "vodClear": MessageLookupByLibrary.simpleMessage("Clear"),
    "vodClearFavorites": MessageLookupByLibrary.simpleMessage("Clear Favorites"),
    "vodClearFavoritesConfirm": MessageLookupByLibrary.simpleMessage("Clear all favorites? This can't be undone."),
    "vodClearWatchHistory": MessageLookupByLibrary.simpleMessage("Clear History"),
    "vodClearWatchHistoryConfirm": MessageLookupByLibrary.simpleMessage("Clear all watch history? This can't be undone."),
    "vodCollapse": MessageLookupByLibrary.simpleMessage("Show Less"),
    "vodContinuePlayingAt": m25,
    "vodContinuePlayingEpisode": m26,
    "vodContinuePlayingEpisodeAt": m27,
    "vodDeleteRecord": MessageLookupByLibrary.simpleMessage("Delete Record"),
    "vodDescending": MessageLookupByLibrary.simpleMessage("Descending"),
    "vodDetailLoadFailed": MessageLookupByLibrary.simpleMessage("Failed to load details"),
    "vodDownloading": m28,
    "vodDurationMinutes": m29,
    "vodEpisodeLocked": MessageLookupByLibrary.simpleMessage("This episode is locked"),
    "vodEpisodeNotFound": m30,
    "vodEpisodeNumber": m31,
    "vodEpisodeNumberLocked": m32,
    "vodEpisodes": MessageLookupByLibrary.simpleMessage("Episodes"),
    "vodEpisodesCount": m33,
    "vodExitFullScreen": MessageLookupByLibrary.simpleMessage("Exit Full Screen"),
    "vodExpandAll": MessageLookupByLibrary.simpleMessage("Show All"),
    "vodFastForwarding": m34,
    "vodFavorite": MessageLookupByLibrary.simpleMessage("Favorite"),
    "vodFavoriteRemoved": MessageLookupByLibrary.simpleMessage("Removed from Favorites"),
    "vodFavoriteRemovedToast": MessageLookupByLibrary.simpleMessage("Removed from Favorites"),
    "vodFavorited": MessageLookupByLibrary.simpleMessage("Added to Favorites"),
    "vodFavoritesCleared": MessageLookupByLibrary.simpleMessage("Favorites cleared"),
    "vodFinished": MessageLookupByLibrary.simpleMessage("Finished"),
    "vodFinishedPlaying": MessageLookupByLibrary.simpleMessage("Finished"),
    "vodFullScreen": MessageLookupByLibrary.simpleMessage("Full Screen"),
    "vodGroupNoChannels": MessageLookupByLibrary.simpleMessage("No channels in this group"),
    "vodHome": MessageLookupByLibrary.simpleMessage("Home"),
    "vodHotSearches": MessageLookupByLibrary.simpleMessage("Trending Searches"),
    "vodLine": MessageLookupByLibrary.simpleMessage("Line"),
    "vodLive": MessageLookupByLibrary.simpleMessage("Live"),
    "vodLiveKeyHints": MessageLookupByLibrary.simpleMessage("Left/Right: switch line · Menu: choose line"),
    "vodLiveNow": MessageLookupByLibrary.simpleMessage("Live"),
    "vodLoadFailed": MessageLookupByLibrary.simpleMessage("Failed to load"),
    "vodLoadFailedRetry": MessageLookupByLibrary.simpleMessage("Failed to load. Please try again."),
    "vodLoadMoreFailed": MessageLookupByLibrary.simpleMessage("Failed to load more"),
    "vodLoadingDetails": MessageLookupByLibrary.simpleMessage("Loading details"),
    "vodLocateCurrentEpisode": MessageLookupByLibrary.simpleMessage("Go to Current Episode"),
    "vodMovies": MessageLookupByLibrary.simpleMessage("Movies"),
    "vodMyFavorites": MessageLookupByLibrary.simpleMessage("My Favorites"),
    "vodNativeKernel": MessageLookupByLibrary.simpleMessage("native"),
    "vodNetworkError": MessageLookupByLibrary.simpleMessage("Network error. Check your connection and try again."),
    "vodNextEpisode": MessageLookupByLibrary.simpleMessage("Next Episode"),
    "vodNextEpisodeIn": m35,
    "vodNoBrowsableContent": MessageLookupByLibrary.simpleMessage("This source has no browsable content"),
    "vodNoCategories": MessageLookupByLibrary.simpleMessage("No categories"),
    "vodNoChannelData": MessageLookupByLibrary.simpleMessage("No channel data"),
    "vodNoChannels": MessageLookupByLibrary.simpleMessage("No channels"),
    "vodNoContent": MessageLookupByLibrary.simpleMessage("No content"),
    "vodNoEnabledSources": MessageLookupByLibrary.simpleMessage(
      "No sources are enabled in this subscription\nEnable one in the source settings on the Subscriptions page, or turn on the adult content switch",
    ),
    "vodNoFavoritesOrHistory": MessageLookupByLibrary.simpleMessage(
      "No favorites or watch history yet\nLong-press a poster on the Home page to favorite it. Titles you play will appear here.",
    ),
    "vodNoLineToSwitch": MessageLookupByLibrary.simpleMessage("No other lines available"),
    "vodNoPlayableAddress": m36,
    "vodNoPlayableEpisodes": MessageLookupByLibrary.simpleMessage("No playable episodes"),
    "vodOnDemand": MessageLookupByLibrary.simpleMessage("On Demand"),
    "vodOngoing": MessageLookupByLibrary.simpleMessage("Ongoing"),
    "vodOpenSettings": MessageLookupByLibrary.simpleMessage("Open Settings"),
    "vodPause": MessageLookupByLibrary.simpleMessage("Pause"),
    "vodPlay": MessageLookupByLibrary.simpleMessage("Play"),
    "vodPlayEpisode": m37,
    "vodPlayNextEpisode": MessageLookupByLibrary.simpleMessage("Play Next Episode"),
    "vodPlayNow": MessageLookupByLibrary.simpleMessage("Play Now"),
    "vodContinuePlaying": MessageLookupByLibrary.simpleMessage("Continue"),
    "vodPlaybackFailed": MessageLookupByLibrary.simpleMessage("Playback Failed"),
    "vodPlaybackFailedKernel": m38,
    "vodPlaybackFailedWithError": m39,
    "vodPlaybackLine": MessageLookupByLibrary.simpleMessage("Playback Line"),
    "vodProgramGuide": MessageLookupByLibrary.simpleMessage("Program Guide"),
    "vodRecordDeleted": MessageLookupByLibrary.simpleMessage("Record deleted"),
    "vodRelatedRecommendations": MessageLookupByLibrary.simpleMessage("Related"),
    "vodRemoveFavorite": MessageLookupByLibrary.simpleMessage("Remove from Favorites"),
    "vodReplay": MessageLookupByLibrary.simpleMessage("Replay"),
    "vodRetry": MessageLookupByLibrary.simpleMessage("Retry"),
    "vodScore": m40,
    "vodSearch": MessageLookupByLibrary.simpleMessage("Search"),
    "vodSearchFailed": m41,
    "vodSearchHint": MessageLookupByLibrary.simpleMessage("Search by title"),
    "vodSearchKeySpace": MessageLookupByLibrary.simpleMessage("Space"),
    "vodSearchPhoneInput": MessageLookupByLibrary.simpleMessage("Phone Input"),
    "vodSearchKeyInput": MessageLookupByLibrary.simpleMessage("Keypad Input"),
    "vodSearchPhoneRecommend": MessageLookupByLibrary.simpleMessage("Recommended: scan with your phone for easier input"),
    "vodSearchHintEmpty": MessageLookupByLibrary.simpleMessage("Enter a title to start searching"),
    "vodSearchHistory": MessageLookupByLibrary.simpleMessage("Search History"),
    "vodSearchNoResults": m42,
    "vodSearchingSources": m43,
    "vodSeason": m44,
    "vodSeekSeconds": m45,
    "vodSeriesFinished": MessageLookupByLibrary.simpleMessage("Finished"),
    "vodSourceDeleted": MessageLookupByLibrary.simpleMessage("This source has been deleted and can't be opened"),
    "vodSourceDisabled": MessageLookupByLibrary.simpleMessage("This source is disabled. Enable it in the subscription settings first."),
    "vodSourceDisconnected": MessageLookupByLibrary.simpleMessage("Source connection lost. Please try again."),
    "vodSourceLoadFailed": MessageLookupByLibrary.simpleMessage("Failed to load source"),
    "vodSourceLoadFailedMaybeInvalid": MessageLookupByLibrary.simpleMessage("This source failed to load and may no longer be available"),
    "vodSourceLoadFailedWithError": m46,
    "vodSourceNotVisible": MessageLookupByLibrary.simpleMessage("This source is currently hidden. Check the adult content switch."),
    "vodSourceTimeout": MessageLookupByLibrary.simpleMessage("The source timed out. Please try again later."),
    "vodSourceUnsupported": MessageLookupByLibrary.simpleMessage("This source doesn't support this feature yet"),
    "vodSpecials": MessageLookupByLibrary.simpleMessage("Specials"),
    "vodSpeed": MessageLookupByLibrary.simpleMessage("Speed"),
    "vodStreamFormat": m47,
    "vodSubscription": MessageLookupByLibrary.simpleMessage("VOD Subscription"),
    "vodSwitchSource": MessageLookupByLibrary.simpleMessage("Switch Source"),
    "vodSynopsis": MessageLookupByLibrary.simpleMessage("Synopsis"),
    "vodTotalEpisodes": m48,
    "vodTypeAnime": MessageLookupByLibrary.simpleMessage("Anime"),
    "vodTypeDocumentary": MessageLookupByLibrary.simpleMessage("Documentary"),
    "vodTypeLive": MessageLookupByLibrary.simpleMessage("Live"),
    "vodTypeMovie": MessageLookupByLibrary.simpleMessage("Movie"),
    "vodTypeSeries": MessageLookupByLibrary.simpleMessage("Series"),
    "vodTypeShort": MessageLookupByLibrary.simpleMessage("Short Drama"),
    "vodTypeVariety": MessageLookupByLibrary.simpleMessage("Variety Show"),
    "vodUnfavorite": MessageLookupByLibrary.simpleMessage("Remove from Favorites"),
    "vodUnknown": MessageLookupByLibrary.simpleMessage("Unknown"),
    "vodUnknownPlaybackError": MessageLookupByLibrary.simpleMessage("Unknown playback error"),
    "vodUpcoming": MessageLookupByLibrary.simpleMessage("Coming Soon"),
    "vodUpdatedToEpisode": m49,
    "vodUpstreamHttp": m50,
    "vodViewDetails": MessageLookupByLibrary.simpleMessage("View Details"),
    "vodVodKeyHints": MessageLookupByLibrary.simpleMessage("Left/Right: seek · Menu: episodes · Number keys: jump to episode"),
    "vodVolume": m51,
    "vodWatchHistory": MessageLookupByLibrary.simpleMessage("Watch History"),
    "vodWatchHistoryCleared": MessageLookupByLibrary.simpleMessage("Watch history cleared"),
    "vodWatchedUpTo": m52,
    "wechatRewardTitle": MessageLookupByLibrary.simpleMessage("Scan with WeChat to tip me!"),
  };
}
