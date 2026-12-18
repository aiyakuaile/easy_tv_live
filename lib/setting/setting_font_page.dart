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
    return Scaffold(
      backgroundColor: widget.isTV ? const Color(0xFF1E2022) : null,
      appBar: AppBar(
        leading: widget.isTV || widget.embedded ? const SizedBox.shrink() : null,
        title: Text(S.current.setFontSettings),
        backgroundColor: widget.isTV ? const Color(0xFF1E2022) : null,
      ),
      body: Consumer<ThemeProvider>(
        builder: (BuildContext context, ThemeProvider themeProvider, Widget? child) {
          return Column(
            children: [
              Container(
                padding: const EdgeInsets.all(15),
                alignment: Alignment.centerLeft,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(S.current.setFontSize, style: const TextStyle(fontSize: 17)),
                    const SizedBox(height: 10),
                    Wrap(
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
                  ],
                ),
              ),
              Flexible(
                child: ListView.separated(
                  itemCount: _fontList.length,
                  padding: const EdgeInsets.all(15),
                  separatorBuilder: (context, index) {
                    return const SizedBox(height: 15);
                  },
                  itemBuilder: (context, index) {
                    final model = _fontList[index];
                    return ClipRRect(
                      borderRadius: BorderRadius.circular(8.0),
                      child: Container(
                        height: 80,
                        color: const Color(0xFF2B2D30),
                        child: Stack(
                          children: [
                            Container(
                              height: 80,
                              alignment: Alignment.center,
                              padding: const EdgeInsets.symmetric(horizontal: 15.0),
                              child: Row(
                                children: [
                                  Text(model.fontName!, style: const TextStyle(fontSize: 17)),
                                  const Spacer(),
                                  Builder(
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
                                ],
                              ),
                            ),
                            if (model.progress! > 0)
                              Positioned(
                                left: 0,
                                right: 0,
                                bottom: 0,
                                child: LinearProgressIndicator(
                                  value: model.progress,
                                  minHeight: 2,
                                  backgroundColor: Colors.transparent,
                                  color: AppTheme.accent,
                                ),
                              ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
