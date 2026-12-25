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

  /// 弹窗内与次按钮并排时由外部给定宽高；不传走默认尺寸。
  final double? width;
  final double height;

  const UpdateDownloadBtn({super.key, this.apkUrl = '', this.width, this.height = 44});

  @override
  State<UpdateDownloadBtn> createState() => _UpdateDownloadBtnState();
}

class _UpdateDownloadBtnState extends State<UpdateDownloadBtn> {
  // TV 表示遥控聚焦，桌面表示鼠标悬停；默认亮起作主按钮。
  bool _isFocusDownload = true;
  double get btnWidth => widget.width ?? (EnvUtil.isTV() ? 400 : 260);

  @override
  Widget build(BuildContext context) {
    return Consumer<DownloadProvider>(
      builder: (BuildContext context, DownloadProvider provider, Widget? child) {
        return provider.isDownloading
            ? ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: SizedBox(
                  height: widget.height,
                  width: btnWidth,
                  child: Stack(
                    clipBehavior: Clip.hardEdge,
                    alignment: Alignment.center,
                    children: [
                      Positioned.fill(
                        child: AppLoadingBar(
                          value: provider.progress,
                          height: widget.height,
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
            } else if (Platform.isWindows) {
              context.read<DownloadProvider>().downloadWindowsSetup(widget.apkUrl);
            } else {
              Navigator.of(context).pop(true);
            }
          },
          child: ElevatedButton(
            style: ElevatedButton.styleFrom(
              fixedSize: Size(btnWidth, widget.height),
              backgroundColor: _isFocusDownload ? AppTheme.bright : AppTheme.bright.withValues(alpha: 0.3),
              elevation: _isFocusDownload ? 10 : 0,
              overlayColor: Colors.transparent,
              shape: const StadiumBorder(),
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
              } else if (Platform.isWindows) {
                context.read<DownloadProvider>().downloadWindowsSetup(widget.apkUrl);
              } else {
                Navigator.of(context).pop(true);
              }
            },
            child: Text(
              S.current.update,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w700),
            ),
          ),
        ),
      ),
    );
  }
}
