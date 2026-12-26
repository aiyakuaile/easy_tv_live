import 'dart:convert';

import 'package:easy_tv_live/provider/theme_provider.dart';
import 'package:easy_tv_live/util/font_util.dart';
import 'package:easy_tv_live/util/http_util.dart';
import 'package:easy_tv_live/util/log_util.dart';
import 'package:easy_tv_live/widget/app_loading.dart';
import 'package:easy_tv_live/widget/app_toast.dart';
import 'package:easy_tv_live/widget/focus_button.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../entity/font_model.dart';
import '../generated/l10n.dart';
import '../util/env_util.dart';
import 'setting_pane_style.dart';

class SettingFontPage extends StatefulWidget {
  final bool isTV;

  /// 内嵌在横屏设置右栏时为 true：不显示返回键，标题栏作内容区头。
  final bool embedded;

  /// 合并进设置「外观」组时为 true：只出内容列、不自带滚动，
  /// 随外观页一起滚动（字号/字体两组功能不变）。
  final bool inline;
  const SettingFontPage({super.key, this.isTV = false, this.embedded = false, this.inline = false});

  @override
  State<SettingFontPage> createState() => _SettingFontPageState();
}

class _SettingFontPageState extends State<SettingFontPage> {
  // 字体列表进程内缓存：设置右栏靠 AnimatedSwitcher 切页，左栏聚焦
  // 分组预览 / 切到其它入口页都会销毁本页，焦点回来又重建、initState
  // 重跑。无缓存时每次重建都重新请求 font.json（离开字体页在左栏
  // 移动焦点也会触发），缓存后重建直接用已有列表、不再发请求。
  static List<FontModel>? _cachedFontList;
  static Future<List<FontModel>?>? _fontListFuture;

  final _fontLink = EnvUtil.fontLink();
  final _fontList = <FontModel>[...?_cachedFontList];
  final _fontScales = [1.0, 1.2, 1.4, 1.6, 1.8, 2.0];

  /// 字号一行横滑的滚动控制与条目定位：选中/聚焦项自动滚到可见区，
  /// 只滚这一行本身，不连带滚动整页（同主题色色点行的做法）。
  final _sizeScrollController = ScrollController();
  final _sizeViewportKey = GlobalKey();
  late final _scaleKeys = List.generate(_fontScales.length, (_) => GlobalKey());

  @override
  void initState() {
    super.initState();
    _loadFontList();
    // 进入页面时把当前选中字号带到可见区（选中 1.8/2.0 时不在首屏内）。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final index = _fontScales.indexOf(context.read<ThemeProvider>().textScaleFactor);
      if (index >= 0) _ensureScaleVisible(index, animate: false);
    });
  }

  @override
  void dispose() {
    _sizeScrollController.dispose();
    super.dispose();
  }

  /// 只滚动字号横行，把第 [index] 个选项带到可见区；已完整可见时
  /// 不滚动、只做最小位移，避免聚焦移动时整行持续滑动。
  void _ensureScaleVisible(int index, {required bool animate}) {
    if (!mounted || !_sizeScrollController.hasClients) return;
    final itemContext = _scaleKeys[index].currentContext;
    final viewportContext = _sizeViewportKey.currentContext;
    if (itemContext == null || viewportContext == null) return;
    final itemBox = itemContext.findRenderObject() as RenderBox?;
    final viewportBox = viewportContext.findRenderObject() as RenderBox?;
    if (itemBox == null || viewportBox == null || !itemBox.hasSize || !viewportBox.hasSize) return;
    final dx = itemBox.localToGlobal(Offset.zero).dx - viewportBox.localToGlobal(Offset.zero).dx;
    final itemWidth = itemBox.size.width;
    final viewportWidth = viewportBox.size.width;
    // 留 8px 边距容纳聚焦缩放；完整可见就不动。
    const margin = 8.0;
    if (dx >= margin && dx + itemWidth <= viewportWidth - margin) return;
    final position = _sizeScrollController.position;
    final target = (position.pixels + (dx < margin ? dx - margin : dx + itemWidth - viewportWidth + margin)).clamp(
      0.0,
      position.maxScrollExtent,
    );
    if ((target - position.pixels).abs() < 1) return;
    if (animate) {
      _sizeScrollController.animateTo(target, duration: const Duration(milliseconds: 260), curve: Curves.easeOutCubic);
    } else {
      _sizeScrollController.jumpTo(target);
    }
  }

  /// 清单到手后补齐当前字体显示名（设置页字体行尾展示）。
  void _syncDisplayName(List<FontModel> list) {
    if (!mounted) return;
    final theme = context.read<ThemeProvider>();
    for (final model in list) {
      if (model.fontKey == theme.fontFamily) {
        theme.syncFontDisplayName(model.fontKey!, model.fontName ?? '');
        break;
      }
    }
  }

  Future<void> _loadFontList() async {
    if (_cachedFontList != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _syncDisplayName(_cachedFontList!));
      return;
    }
    // 并发重建共用同一次请求，不重复发。
    final list = await (_fontListFuture ??= _fetchFontList());
    if (list == null) {
      _fontListFuture = null; // 失败不缓存，下次进入重试。
      return;
    }
    _cachedFontList = list;
    _syncDisplayName(list);
    if (mounted) {
      setState(() {
        _fontList
          ..clear()
          ..addAll(list);
      });
    }
  }

  Future<List<FontModel>?> _fetchFontList() async {
    // 静默请求：字体列表不弹全局 loading（失败也不弹提示，列表为空即可）。
    final res = await HttpUtil().getRequest('$_fontLink/font.json', isShowLoading: false);
    if (res == null) return null;
    try {
      final List val = json.decode(res);
      return val.map((e) => FontModel.fromJson(e)).toList();
    } catch (e) {
      LogUtil.e(e);
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    // 内嵌右栏：不用竖屏标题栏，两组各带分组页同款小标题头，
    // 边距由设置页右栏统一给。独立打开保持原标题栏。
    if (widget.inline) {
      return _buildBody(embedded: true, inline: true);
    }
    if (widget.embedded) {
      return _buildBody(embedded: true);
    }
    return Scaffold(
      backgroundColor: widget.isTV ? Colors.black : null,
      appBar: AppBar(
        leading: widget.isTV ? const SizedBox.shrink() : null,
        title: Text(S.current.setFontSettings),
        backgroundColor: widget.isTV ? Colors.black : null,
      ),
      body: _buildBody(embedded: false),
    );
  }

  Widget _buildBody({required bool embedded, bool inline = false}) {
    return Consumer<ThemeProvider>(
      builder: (BuildContext context, ThemeProvider themeProvider, Widget? child) {
        // 整页一个上下滚动列表：字体大小一组、字体一组，
        // 不再字号区固定 + 字体列表单独滚动。竖横屏同一排布。
        final children = <Widget>[
          // 第一组：字体大小。选项一行横向可左右滑动（不换行），
          // 选中进入页面自动可见，遥控聚焦跟随滚动。
          SettingPaneHeader(title: S.current.setFontSize),
          SingleChildScrollView(
            key: _sizeViewportKey,
            controller: _sizeScrollController,
            scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(),
            // 硬裁切在组内滚动，回弹时选项不画到组外。
            clipBehavior: Clip.hardEdge,
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
            child: Row(
              children: [
                for (var index = 0; index < _fontScales.length; index++) ...[
                  if (index > 0) const SizedBox(width: 10),
                  FocusButton(
                    key: _scaleKeys[index],
                    onTap: () {
                      if (themeProvider.isRemoteLocked) {
                        AppToast.show(S.current.remoteConfigLocked);
                        return;
                      }
                      themeProvider.setTextScale(_fontScales[index]);
                      // 字号变大后按钮变宽，选中项可能被挤出可见区，带回来。
                      WidgetsBinding.instance.addPostFrameCallback((_) => _ensureScaleVisible(index, animate: true));
                    },
                    onFocusChange: (bool isFocus) {
                      if (isFocus) WidgetsBinding.instance.addPostFrameCallback((_) => _ensureScaleVisible(index, animate: true));
                    },
                    fontSize: 15,
                    title: '${_fontScales[index]}',
                    selected: themeProvider.textScaleFactor == _fontScales[index],
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 22),
          // 第二组：字体修改。条目与设置行同款平铺：图标徽标 +
          // 16 号标题，使用/下载按钮在行尾，不再是灰色大卡片。
          SettingPaneHeader(title: S.current.setFont),
          for (var index = 0; index < _fontList.length; index++) ...[
            if (index > 0) const SettingPaneDivider(),
            _buildFontRow(_fontList[index], themeProvider),
          ],
        ];
        if (inline) {
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children);
        }
        return ListView(
          primary: false,
          physics: const BouncingScrollPhysics(),
          padding: EdgeInsets.fromLTRB(embedded ? 0 : 15, embedded ? 0 : 15, embedded ? 0 : 15, embedded ? 0 : 24),
          children: children,
        );
      },
    );
  }

  Widget _buildFontRow(FontModel model, ThemeProvider themeProvider) {
    return Stack(
      children: [
        SettingPaneRow(
          icon: Icons.font_download_outlined,
          title: model.fontName!,
          trailing: Builder(
            builder: (context) {
              return FocusButton(
                selected: themeProvider.fontFamily == model.fontKey,
                onTap: () async {
                  if (themeProvider.isRemoteLocked) {
                    AppToast.show(S.current.remoteConfigLocked);
                    return;
                  }
                  if (themeProvider.fontFamily == model.fontKey) return;
                  if (model.progress != 0.0) return;
                  if (model.fontKey == 'system') {
                    themeProvider.setFontFamily(model.fontKey!, '', model.fontName ?? '');
                    return;
                  }
                  final fontUrl = '$_fontLink/fonts/${model.fontKey!}.${model.fontType}';
                  debugPrint('FocusButton::::onTap::::$fontUrl');
                  final res = await FontUtil().loadFont(
                    fontUrl,
                    model.fontKey!,
                    progressCallback: (double progress) {
                      LogUtil.v('progress=========$progress');
                      setState(() {
                        model.progress = progress;
                      });
                    },
                  );
                  if (res && context.mounted) {
                    setState(() {
                      model.progress = 0.0;
                    });
                    themeProvider.setFontFamily(model.fontKey!, fontUrl, model.fontName ?? '');
                  }
                },
                title: model.progress != 0.0
                    ? S.current.setDownloading
                    : themeProvider.fontFamily == model.fontKey
                    ? S.current.inUse
                    : S.current.setUse,
                onFocusChange: (bool isFocus) {
                  if (isFocus) {
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (context.mounted) {
                        Scrollable.ensureVisible(
                          context,
                          alignment: 0.5,
                          duration: const Duration(milliseconds: 300),
                          curve: Curves.easeIn,
                        );
                      }
                    });
                  }
                },
              );
            },
          ),
        ),
        if (model.progress! > 0)
          Positioned(
            left: 70,
            right: 12,
            bottom: 0,
            child: AppLoadingBar(value: model.progress, height: 2, trackColor: Colors.transparent),
          ),
      ],
    );
  }
}
