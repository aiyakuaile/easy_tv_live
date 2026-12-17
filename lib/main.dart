import 'dart:async';
import 'dart:io';

import 'package:dpad/dpad.dart';
import 'package:easy_tv_live/provider/theme_provider.dart';
import 'package:easy_tv_live/setting/qr_scan_page.dart';
import 'package:easy_tv_live/setting/reward_page.dart';
import 'package:easy_tv_live/setting/setting_font_page.dart';
import 'package:easy_tv_live/setting/setting_remote.dart';
import 'package:easy_tv_live/setting/subscribe_page.dart';
import 'package:easy_tv_live/util/env_util.dart';
import 'package:easy_tv_live/util/log_util.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_easyloading_plus/flutter_easyloading_plus.dart';
import 'package:fvp/fvp.dart' as fvp;
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:sp_util/sp_util.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:window_manager/window_manager.dart';

import 'generated/l10n.dart';
import 'live_home_page.dart';
import 'provider/download_provider.dart';
import 'router_keys.dart';
import 'setting/setting_page.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  LogUtil.init(isDebug: kDebugMode, tag: 'EasyTV');
  await SpUtil.getInstance();
  // 单包手机+电视：启动时识别设备类型（或读用户手动设置的显示模式）
  await EnvUtil.init();
  LogUtil.v('设备识别: detectedTV=${EnvUtil.detectedTV}, displayMode=${EnvUtil.displayMode}, isTV=${EnvUtil.isTV()}');
  if (!EnvUtil.isMobile) {
    final window = WindowManager.instance.getCurrent() ?? WindowManager.instance.getAll().firstOrNull;
    window
      ?..title = '极简TV'
      ..titleBarStyle = TitleBarStyle.normal
      ..backgroundColor = Colors.transparent.toNative()
      ..isVisibleInTaskbar = true
      ..minimumSize = const Size(300, 300 * 9 / 16).toNative()
      ..setSize(const Size(900, 900 * 9 / 16).toNative(), false)
      ..center()
      ..show()
      ..focus();
  }
  unawaited(WakelockPlus.enable());
  fvp.registerWith(
    options: {
      'platforms': ['android', 'ios', 'windows', 'linux', 'macos'],
      // 不写死解码器列表：用各平台默认（Android AMediaCodec、Apple VT、
      // Windows MFT/D3D11、Linux VAAPI 等），保证硬解生效、播放更流畅。
      // 直播低延迟模式：丢帧追赶最新画面，避免越播越延迟、卡顿累积。
      'lowLatency': 2,
      'player': {'cc': '0', 'buffer': '1000+15000'},
      'global': {'logLevel': 'Error'},
    },
  );
  runApp(
    MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
        ChangeNotifierProvider(create: (_) => DownloadProvider()),
      ],
      child: const MyApp(),
    ),
  );
  if (Platform.isAndroid) {
    SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(statusBarColor: Colors.transparent));
  }
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return Selector<ThemeProvider, ({String fontFamily, double textScaleFactor, DisplayMode displayMode})>(
      selector: (_, provider) =>
          (fontFamily: provider.fontFamily, textScaleFactor: provider.textScaleFactor, displayMode: provider.displayMode),
      builder: (context, data, child) {
        String? fontFamily = data.fontFamily;
        if (fontFamily == 'system') {
          fontFamily = null;
        }
        return MaterialApp(
          title: '极简TV',
          theme: ThemeData(
            brightness: Brightness.dark,
            fontFamily: fontFamily,
            colorScheme: ColorScheme.fromSeed(seedColor: Colors.redAccent, brightness: Brightness.dark),
            scaffoldBackgroundColor: Colors.black,
            appBarTheme: const AppBarTheme(
              backgroundColor: Colors.black,
              foregroundColor: Colors.white,
              elevation: 0,
              scrolledUnderElevation: 0,
              centerTitle: true,
            ),
          ),
          routes: {
            RouterKeys.subScribe: (BuildContext context) => const SubScribePage(),
            RouterKeys.setting: (BuildContext context) => const SettingPage(),
            RouterKeys.settingFont: (BuildContext context) => const SettingFontPage(),
            RouterKeys.settingReward: (BuildContext context) => const RewardPage(),
            RouterKeys.settingQrScan: (BuildContext context) => const QrScanPage(),
            RouterKeys.settingRemote: (BuildContext context) => const SettingRemote(),
          },
          localizationsDelegates: [S.delegate, ...GlobalMaterialLocalizations.delegates],
          supportedLocales: S.delegate.supportedLocales,
          localeResolutionCallback: (locale, supportedLocales) {
            if (locale == null) {
              return const Locale('en', 'US');
            }
            for (var supportedLocale in supportedLocales) {
              if (supportedLocale.languageCode == locale.languageCode && supportedLocale.countryCode == locale.countryCode) {
                return supportedLocale;
              }
            }
            for (var supportedLocale in supportedLocales) {
              if (supportedLocale.languageCode == locale.languageCode && supportedLocale.countryCode != locale.countryCode) {
                return supportedLocale;
              }
            }
            return const Locale('en', 'US');
          },
          debugShowCheckedModeBanner: false,
          home: Platform.isWindows || Platform.isLinux
              ? const DragToResizeArea(child: DragToMoveArea(child: LiveHomePage()))
              : const LiveHomePage(),
          builder: (context, child) {
            // dpad 全局遥控焦点导航：包住 Navigator，路由/dialog/sheet 都覆盖。
            // 效果色显式给红（dpad 内部读旧 Theme，material_ui 下默认色不可靠）。
            return Dpad(
              keySet: const DpadKeySet().copyWith(back: [LogicalKeyboardKey.browserBack, ...DpadKeySet.defaultBack]),
              theme: const DpadThemeData(
                effects: [
                  DpadScaleEffect(scale: 1.05),
                  DpadBorderEffect(color: Colors.redAccent, width: 2.5, borderRadius: BorderRadius.all(Radius.circular(8))),
                ],
                scrollPadding: 24,
              ),
              debugOverlay: kDebugMode,
              child: MediaQuery(
                data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(data.textScaleFactor)),
                child: FlutterEasyLoading(child: child),
              ),
            );
          },
        );
      },
    );
  }
}
