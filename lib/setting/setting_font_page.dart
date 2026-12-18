import 'dart:convert';

import 'package:easy_tv_live/util/app_theme.dart';
import 'package:easy_tv_live/provider/theme_provider.dart';
import 'package:easy_tv_live/util/font_util.dart';
import 'package:easy_tv_live/util/http_util.dart';
import 'package:easy_tv_live/util/log_util.dart';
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
  const SettingFontPage({super.key, this.isTV = false, this.embedded = false});

  @override
  State<SettingFontPage> createState() => _SettingFontPageState();
}

class _SettingFontPageState extends State<SettingFontPage> {
  final _fontLink = EnvUtil.fontLink();
  final _fontList = <FontModel>[];
  final _fontScales = [1.0, 1.2, 1.4, 1.6, 1.8, 2.0];

  @override
  void initState() {
    _loadFontList();
    super.initState();
  }

  Future<void> _loadFontList() async {
    final res = await HttpUtil().getRequest('$_fontLink/font.json');
    if (res != null) {
      try {
        _fontList.clear();
        List val = json.decode(res);
        _fontList.addAll(val.map((e) => FontModel.fromJson(e)).toList());
        if (mounted) setState(() {});
      } catch (e) {
        LogUtil.e(e);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    // 内嵌右栏：不用竖屏标题栏，分组页同款小标题头 + 平铺行列表，
    // 边距由设置页右栏统一给。独立打开保持原标题栏。
    if (widget.embedded) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SettingPaneHeader(title: S.current.setFont),
          Expanded(child: _buildBody(embedded: true)),
        ],
      );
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

  Widget _buildBody({required bool embedded}) {
    return Consumer<ThemeProvider>(
      builder: (BuildContext context, ThemeProvider themeProvider, Widget? child) {
        // 字号区与主题色选择同款排布：图标徽标行 + 下方选项一排。
        final sizeSection = Padding(
          padding: EdgeInsets.fromLTRB(embedded ? 0 : 15, embedded ? 0 : 15, embedded ? 0 : 15, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SettingPaneRow(icon: Icons.format_size_outlined, title: S.current.setFontSize),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 14),
                child: Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: List.generate(
                    _fontScales.length,
                    (index) => FocusButton(
                      onTap: () {
                        themeProvider.setTextScale(_fontScales[index]);
                      },
                      fontSize: 15,
                      title: '${_fontScales[index]}',
                      selected: themeProvider.textScaleFactor == _fontScales[index],
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            sizeSection,
            const SettingPaneDivider(),
            Flexible(
              child: ListView.separated(
                itemCount: _fontList.length,
                padding: embedded ? EdgeInsets.zero : const EdgeInsets.symmetric(horizontal: 15),
                separatorBuilder: (context, index) => const SettingPaneDivider(),
                itemBuilder: (context, index) {
                  final model = _fontList[index];
                  // 字体条目与设置行同款平铺：图标徽标 + 16 号标题，
                  // 使用/下载按钮在行尾，不再是灰色大卡片。
                  return Stack(
                    children: [
                      SettingPaneRow(
                        icon: Icons.font_download_outlined,
                        title: model.fontName!,
                        trailing: Builder(
                          builder: (context) {
                            return FocusButton(
                              selected: themeProvider.fontFamily == model.fontKey,
                              onTap: themeProvider.fontFamily == model.fontKey
                                  ? null
                                  : () async {
                                      if (model.progress != 0.0) return;
                                      if (model.fontKey == 'system') {
                                        themeProvider.setFontFamily(model.fontKey!);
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
                                        themeProvider.setFontFamily(model.fontKey!, fontUrl);
                                      }
                                    },
                              title: model.progress != 0.0
                                  ? S.current.setDownloading
                                  : themeProvider.fontFamily == model.fontKey
                                  ? S.current.inUse
                                  : S.current.setUse,
                              onFocusChange: (bool isFocus) {
                                if (isFocus) {
                                  Scrollable.ensureVisible(
                                    context,
                                    alignment: 0.5,
                                    duration: const Duration(milliseconds: 300),
                                    curve: Curves.easeIn,
                                  );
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
                          child: LinearProgressIndicator(
                            value: model.progress,
                            minHeight: 2,
                            backgroundColor: Colors.transparent,
                            color: AppTheme.accent,
                          ),
                        ),
                    ],
                  );
                },
              ),
            ),
          ],
        );
      },
    );
  }
}
