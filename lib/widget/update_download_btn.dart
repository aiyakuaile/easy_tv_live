import 'dart:io';

import 'package:easy_tv_live/util/app_theme.dart';
import 'package:easy_tv_live/widget/app_loading.dart';
import 'package:easy_tv_live/provider/download_provider.dart';
import 'package:easy_tv_live/util/env_util.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../generated/l10n.dart';
import 'app_focusable.dart';

class UpdateDownloadBtn extends StatefulWidget {
  final String apkUrl;

  const UpdateDownloadBtn({super.key, this.apkUrl = ''});

  @override
  State<UpdateDownloadBtn> createState() => _UpdateDownloadBtnState();
}

class _UpdateDownloadBtnState extends State<UpdateDownloadBtn> {
  // TV 表示遥控聚焦，桌面表示鼠标悬停；默认亮起作主按钮。
  bool _isFocusDownload = true;
  double btnWidth = EnvUtil.isTV() ? 400 : 260;

  @override
  Widget build(BuildContext context) {
    return Consumer<DownloadProvider>(
      builder: (BuildContext context, DownloadProvider provider, Widget? child) {
        return provider.isDownloading
            ? ClipRRect(
                borderRadius: BorderRadius.circular(44),
                child: SizedBox(
                  height: 44,
                  width: btnWidth,
                  child: Stack(
                    clipBehavior: Clip.hardEdge,
                    alignment: Alignment.center,
                    children: [
                      Positioned.fill(
                        child: AppLoadingBar(
                          value: provider.progress,
                          height: 44,
                          trackColor: AppTheme.accent.withValues(alpha: 0.2),
                          borderRadius: 0,
                        ),
                      ),
                      Text(
                        S.current.vodDownloading((provider.progress * 100).toStringAsFixed(1)),
                        style: const TextStyle(color: Colors.white),
                      ),
                    ],
                  ),
                ),
              )
            : child!;
      },
      child: MouseRegion(
        onEnter: (_) => setState(() => _isFocusDownload = true),
        onExit: (_) => setState(() => _isFocusDownload = false),
        child: TvFocusEffect(
          focusRadius: 999,
          autofocus: EnvUtil.isTV(),
          onFocusChange: (bool isFocus) {
            if (!EnvUtil.isTV()) return;
            setState(() {
              _isFocusDownload = isFocus;
            });
          },
          onSelect: () {
            if (Platform.isAndroid) {
              context.read<DownloadProvider>().downloadApk(widget.apkUrl);
            } else {
              Navigator.of(context).pop(true);
            }
          },
          child: ElevatedButton(
            style: ElevatedButton.styleFrom(
              fixedSize: Size(btnWidth, 44),
              backgroundColor: _isFocusDownload ? AppTheme.bright : AppTheme.bright.withValues(alpha: 0.3),
              elevation: _isFocusDownload ? 10 : 0,
              overlayColor: Colors.transparent,
            ),
            autofocus: EnvUtil.isTV(),
            onFocusChange: (bool isFocus) {
              if (!EnvUtil.isTV()) return;
              setState(() {
                _isFocusDownload = isFocus;
              });
            },
            onPressed: () {
              if (Platform.isAndroid) {
                context.read<DownloadProvider>().downloadApk(widget.apkUrl);
              } else {
                Navigator.of(context).pop(true);
              }
            },
            child: Text(S.current.update, style: const TextStyle(color: Colors.white)),
          ),
        ),
      ),
    );
  }
}
