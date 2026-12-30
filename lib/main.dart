import 'dart:async';
import 'dart:io';

import 'package:dpad/dpad.dart';
import 'package:easy_tv_live/provider/theme_provider.dart';
import 'package:easy_tv_live/setting/qr_scan_page.dart';
import 'package:easy_tv_live/setting/reward_page.dart';
import 'package:easy_tv_live/setting/setting_font_page.dart';
import 'package:easy_tv_live/setting/setting_remote.dart';
import 'package:easy_tv_live/setting/phone_assist_overlay.dart';
import 'package:easy_tv_live/setting/phone_assist_service.dart';
import 'package:easy_tv_live/util/app_theme.dart';
import 'package:easy_tv_live/util/app_version.dart';
import 'package:easy_tv_live/util/env_util.dart';
import 'package:easy_tv_live/util/focus_scroll_util.dart';
import 'package:easy_tv_live/util/focus_sound_util.dart';
import 'package:easy_tv_live/util/log_util.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart';
import 'package:easy_tv_live/util/player_kernel_util.dart';
import 'package:easy_tv_live/util/system_ui_util.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:sp_util/sp_util.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:window_manager/window_manager.dart';

import 'ai/ai_client.dart';
import 'ai/ai_floating.dart';
import 'ai/ai_overlay_controller.dart';
import 'generated/l10n.dart';
import 'home_page.dart';
import 'provider/download_provider.dart';
import 'router_keys.dart';
import 'sync/play_sync.dart';
import 'sync/play_sync_floating.dart';
import 'widget/adaptive_sub_page.dart';
import 'widget/app_toast.dart';
import 'setting/setting_page.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  LogUtil.init(isDebug: kDebugMode, tag: 'EasyTV');
  await SpUtil.getInstance();
  // V仔 会话以应用启动为边界：每次启动开启新会话；本次运行内
  // 点击展开/缩回都保留同一会话的历史上下文，不清空。
  AiClient.startNewSession();
  // 单包手机+电视：启动时识别设备类型（或读用户手动设置的显示模式）
  await EnvUtil.init();
  // 读平台实际版本号（pubspec version 写入包信息），供版本检测与设置展示。
  await AppVersion.init();
  LogUtil.v('设备识别: detectedTV=${EnvUtil.detectedTV}, isTV=${EnvUtil.isTV()}, ${EnvUtil.detectedInfo}');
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
  // 全局常亮：任何页面 dispose 都不要 disable，关掉后没人
  // 重开，播放中会按系统超时息屏（直播切影视曾因此息屏）。
  unawaited(WakelockPlus.enable());
  // 双内核：桌面 fvp，安卓/iOS 默认原生，播放时按源协议动态切换（见 PlayerKernelUtil）
  PlayerKernelUtil.registerInitial();
  // 播放同步接收端服务：TV 启动常开；桌面互联开关开（重启生效）才开；
  // 手机永不启动服务，只做连接控制端并恢复上次连接心跳。
  if (PlaySyncForm.shouldStartService) unawaited(PhoneAssistService.instance.start());
  PlaySyncController.instance.init();
  // V仔全屏对话的系统返回前置拦截：runApp 前注册，排在
  // WidgetsApp 的 Navigator 返回处理之前，先收悬浮窗再走路由。
  AiAssistantOverlay.instance.installBackInterceptor();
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
    // 主题色 id 进 Selector：切换时 MaterialApp + dpad 主题重建，
    // 整棵树重绘，所有读 AppTheme/VodColors 的地方即时跟随。
    return Selector<ThemeProvider, ({String fontFamily, double textScaleFactor, String themeColorId})>(
      selector: (_, provider) =>
          (fontFamily: provider.fontFamily, textScaleFactor: provider.textScaleFactor, themeColorId: provider.themeColorId),
      builder: (context, data, child) {
        String? fontFamily = data.fontFamily;
        if (fontFamily == 'system') {
          fontFamily = null;
        }
        // 全局 loading 走 AppLoading、Toast 走 AppToast，样式统一。
        return MaterialApp(
          navigatorKey: AppToast.navigatorKey,
          // AiOverlayRouteObserver 只跟踪当前路由，供 V仔对话展开时
          // 注册返回拦截（对话不进路由栈，见 ai_floating.dart）。
          navigatorObservers: [homeCoverObserver, AiOverlayRouteObserver.instance],
          onGenerateTitle: (context) => S.current.appName,
          theme: ThemeData(
            brightness: Brightness.dark,
            fontFamily: fontFamily,
            colorScheme: ColorScheme.fromSeed(seedColor: AppTheme.accent, brightness: Brightness.dark),
            scaffoldBackgroundColor: Colors.black,
            // 焦点样式只给 TV：桌面/手机点击后不保留焦点高亮，
            // 桌面靠悬停反馈（hoverColor），手机靠水波纹。
            focusColor: EnvUtil.isTV() ? null : Colors.transparent,
            hoverColor: AppTheme.accent.withValues(alpha: 0.08),
            appBarTheme: const AppBarTheme(
              backgroundColor: Colors.black,
              foregroundColor: Colors.white,
              elevation: 0,
              scrolledUnderElevation: 0,
              centerTitle: true,
            ),
          ),
          routes: {
            RouterKeys.setting: (BuildContext context) => const SettingPage(),
            RouterKeys.settingFont: (BuildContext context) => const AdaptiveSubPage(child: SettingFontPage()),
            RouterKeys.settingReward: (BuildContext context) => const AdaptiveSubPage(child: RewardPage()),
            RouterKeys.settingQrScan: (BuildContext context) => const QrScanPage(),
            RouterKeys.settingRemote: (BuildContext context) => const AdaptiveSubPage(child: SettingRemote()),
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
          scrollBehavior: const _AppScrollBehavior(),
          // 桌面只保留边缘缩放区：标题栏是原生 normal 样式，拖拽窗口走
          // 系统标题栏即可。内容区不能再包 DragToMoveArea，否则按住鼠标
          // 左键拖 Tab/横滑列表会被窗口拖拽抢走。
          home: Platform.isWindows || Platform.isLinux ? DragToResizeArea(child: HomePage()) : const HomePage(),
          builder: (context, child) {
            // dpad 只在安卓 TV 启用：全局遥控焦点导航包住 Navigator，
            // 路由/dialog/sheet 都覆盖，debug overlay 也只在 TV debug 出现。
            // 手机/平板/桌面不装 dpad 根、也不占焦点：AppFocusable
            // 在非 TV 只做悬停/点按呈现，DpadTheme 只提供悬停效果参数。
            // 效果色显式给主题色（dpad 内部读旧 Theme，material_ui 下默认色不可靠）。
            // 横屏纯沉浸式（隐藏状态栏、内容铺满含刘海区）、竖屏恢复，
            // 由方向统一驱动，覆盖所有路由；TV/桌面不干预。
            // 官方 example 的飞移高亮搭配：高亮在项之间滑动并跟随
            // 组件圆角，单项效果只保留轻微放大，不再叠加固定圆角的
            // 硬边框（圆角与组件不一致、切换时是跳框而非滑动）。
            final dpadTheme = DpadThemeData(
              effects: const [DpadScaleEffect(scale: 1.04, pressedScale: 0.99, duration: Duration(milliseconds: 180))],
              scrollPadding: 56,
              // 遥控焦点滚动平滑跟随，不瞬间跳过去。
              scrollDuration: const Duration(milliseconds: 300),
              scrollCurve: Curves.easeOutCubic,
            );
            // TV 聚焦定版：微光 + 放大。1.06 放大 + 主题色 Glow 微光
            // 外晕，不堆阴影/tint。同色按钮（如红色 Play）焦点环与
            // 底色同色分不出，靠微光外晕 + 放大区分；桌面悬停仍用
            // 上面的 1.04 微放大不变。
            final tvDpadTheme = dpadTheme.copyWith(
              effects: [
                const DpadScaleEffect(scale: 1.06, pressedScale: 0.99, duration: Duration(milliseconds: 180)),
                // 微光只贴 Focus 框外一圈：小 blur、零 spread、低透明，
                // 不要一大片红晕（blur 22/opacity 0.5 观感过头）。
                DpadGlowEffect(
                  color: AppTheme.accent,
                  blurRadius: 8,
                  spreadRadius: 0,
                  opacity: 0.35,
                  borderRadius: const BorderRadius.all(Radius.circular(14)),
                  duration: const Duration(milliseconds: 180),
                ),
              ],
            );
            final content = MediaQuery(
              data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(data.textScaleFactor)),
              child: child ?? const SizedBox.shrink(),
            );
            return DefaultTextStyle(
              style: const TextStyle(decoration: TextDecoration.none),
              child: LandscapeImmersive(
                child: EnvUtil.isTV()
                    ? Dpad(
                        keySet: const DpadKeySet().copyWith(back: [LogicalKeyboardKey.browserBack, ...DpadKeySet.defaultBack]),
                        theme: tvDpadTheme,
                        // 焦点框统一外扩 1 包住内容：内缩 -2 会让框切进
                        // 放大后的组件内部（按钮框在里面、海报四角跑出）。
                        // 外扩 1 让 2px 环骑在内容边缘，全仓同一样式。
                        highlight: DpadHighlight(
                          duration: const Duration(milliseconds: 240),
                          curve: Curves.easeOutCubic,
                          padding: const EdgeInsets.all(1),
                          nudgeOffset: 8,
                          effects: [
                            DpadHighlightSpotlightEffect(color: AppTheme.accent, opacity: 0.16),
                            DpadHighlightRingEffect(color: AppTheme.accent, width: 2, pressedScale: 0.98),
                          ],
                        ),
                        debugOverlay: false,
                        // 焦点音效只接根这一层：移动 tick、撞边低音，
                        // 不接 DpadRegion.onEdge，避免双响。撞边同时
                        // 把滚动区滚到真正顶/底（长表单长按跟随）。
                        onFocusChange: FocusSoundUtil.onFocusChange,
                        onBlockedMove: (direction) {
                          FocusSoundUtil.onBlockedMove();
                          FocusScrollUtil.onBlockedMove(direction);
                        },
                        child: PhoneAssistOverlay(child: content),
                      )
                    : DpadTheme(
                        data: dpadTheme,
                        // 播放同步已连接悬浮按钮在最顶层（仅手机已连接时显示），
                        // 其下是接收端已连接标识（桌面互联时）与 V仔悬浮层。
                        child: PlaySyncFloatingOverlay(
                          child: PhoneAssistOverlay(child: AiFloatingOverlay(child: content)),
                        ),
                      ),
              ),
            );
          },
        );
      },
    );
  }
}

/// 桌面键鼠：Flutter 默认滚动拖拽不含鼠标，按住左键拖 Tab/横滑
/// 列表不会滚动。把 mouse 加入 dragDevices 后内容区手势优先，
/// 单击仍走点按（未移动时 tap 胜出）。
class _AppScrollBehavior extends MaterialScrollBehavior {
  const _AppScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => {...super.dragDevices, PointerDeviceKind.mouse};
}
