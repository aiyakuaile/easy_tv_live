import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:easy_tv_live/util/log_util.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import '../util/http_util.dart';

class DownloadProvider extends ChangeNotifier {
  bool _isDownloading = false;
  double _progress = 0.0;

  bool get isDownloading => _isDownloading;
  double get progress => _progress;

  Future<void> downloadApk(String url) => _downloadUpdate(url, _installApk);

  /// Windows：下载安装包，启动后退出应用，让安装器覆盖安装目录
  /// （应用运行中 exe/dll 被占用，不退出装不上）。
  Future<void> downloadWindowsSetup(String url) => _downloadUpdate(url, _runWindowsSetup);

  Future<void> _downloadUpdate(String url, Future<void> Function(String savePath) onDownloaded) async {
    if (_isDownloading) return;
    _isDownloading = true;
    _progress = 0.0;
    notifyListeners();

    try {
      final fileName = _fileNameOf(url);
      final updateDir = Directory('${(await getTemporaryDirectory()).path}/update');
      final savePath = '${updateDir.path}/$fileName';
      LogUtil.v('download update :::: $url');
      LogUtil.v('update save path:::: $savePath');

      // 文件名含版本号，旧版本残留包不会被误用，顺手清掉省空间。
      await _cleanOldPackages(updateDir, fileName);

      // 已下载好同版本安装包就直接安装，不重复下载。典型场景：安卓
      // 下载完要开安装授权，用户授权返回再点立即更新。
      if (await _isPackageReady(url, savePath)) {
        LogUtil.v('update package already downloaded, install directly: $savePath');
        _progress = 1.0;
        notifyListeners();
        await onDownloaded(savePath);
        return;
      }

      // 未下载完只有 .part，downloadFile 会带 Range 续下（服务器不支持
      // 时自动整包重下）；下载完整后才改名为正式包。
      final code = await HttpUtil().downloadFile(
        url,
        savePath,
        progressCallback: (double currentProgress) {
          _progress = currentProgress;
          notifyListeners();
        },
      );
      if (code == 200) {
        await _writeDoneMarker(url, savePath);
        await onDownloaded(savePath);
      }
    } catch (e) {
      LogUtil.v('install update failed: $e');
    } finally {
      _isDownloading = false;
      notifyListeners();
    }
  }

  String _fileNameOf(String url) {
    final segments = Uri.tryParse(url)?.pathSegments ?? const <String>[];
    if (segments.isNotEmpty && segments.last.isNotEmpty) return segments.last;
    return url.split('/').last;
  }

  /// 删除 update 目录里非当前版本的安装包及其 .part/.done 残留。
  Future<void> _cleanOldPackages(Directory updateDir, String currentFileName) async {
    try {
      if (!await updateDir.exists()) return;
      final keep = {currentFileName, '$currentFileName.part', '$currentFileName.done'};
      await for (final entity in updateDir.list()) {
        if (entity is File && !keep.contains(entity.uri.pathSegments.last)) {
          await entity.delete().catchError((_) => entity);
        }
      }
    } catch (e) {
      LogUtil.v('clean old update packages failed: $e');
    }
  }

  /// 正式包是否已完整下载：downloadFile 只在 .part 写完整后才改名为
  /// 正式包，所以正式包存在即下载完成；再用完成标记核对大小与来源
  /// 地址、文件头核对包类型，任一对不上视为损坏，删掉重新下载。
  /// 无标记的是旧版已下好的包，按改名机制同样视为完整并补写标记。
  Future<bool> _isPackageReady(String url, String savePath) async {
    final file = File(savePath);
    if (!await file.exists()) return false;
    final size = await file.length();
    if (size <= 0 || !await _hasValidHeader(savePath)) {
      await _deletePackage(savePath);
      return false;
    }
    final marker = File('$savePath.done');
    if (await marker.exists()) {
      try {
        final data = jsonDecode(await marker.readAsString()) as Map<String, dynamic>;
        if (data['url'] != url || data['size'] != size) {
          await _deletePackage(savePath);
          return false;
        }
      } catch (_) {
        await _deletePackage(savePath);
        return false;
      }
    } else {
      await _writeDoneMarker(url, savePath);
    }
    // 正式包已完整，残留 .part（旧版重复下载中断留下的）清掉。
    final part = File('$savePath.part');
    if (await part.exists()) await part.delete().catchError((_) => part);
    return true;
  }

  /// APK 是 zip（PK 头），Windows 安装包是 PE（MZ 头）；代理错误页之类
  /// 混进来的文件过不了这关。
  Future<bool> _hasValidHeader(String savePath) async {
    final lower = savePath.toLowerCase();
    final expected = lower.endsWith('.apk')
        ? const [0x50, 0x4B] // PK
        : lower.endsWith('.exe')
        ? const [0x4D, 0x5A] // MZ
        : null;
    if (expected == null) return true;
    try {
      final raf = await File(savePath).open();
      try {
        final head = await raf.read(expected.length);
        for (var i = 0; i < expected.length; i++) {
          if (head.length <= i || head[i] != expected[i]) return false;
        }
        return true;
      } finally {
        await raf.close();
      }
    } catch (_) {
      return false;
    }
  }

  Future<void> _writeDoneMarker(String url, String savePath) async {
    try {
      final size = await File(savePath).length();
      await File('$savePath.done').writeAsString(jsonEncode({'url': url, 'size': size}));
    } catch (e) {
      // 标记写失败不挡安装，下次点击按无标记的完整包处理。
      LogUtil.v('write update done marker failed: $e');
    }
  }

  Future<void> _deletePackage(String savePath) async {
    for (final path in [savePath, '$savePath.done', '$savePath.part']) {
      final file = File(path);
      if (await file.exists()) await file.delete().catchError((_) => file);
    }
  }

  Future<void> _installApk(String savePath) async {
    await const MethodChannel('easy_tv_live/device').invokeMethod('installApk', {'path': savePath});
  }

  Future<void> _runWindowsSetup(String savePath) async {
    await Process.start(savePath, const [], mode: ProcessStartMode.detached);
    // 给安装器留出启动时间再退出，释放安装目录文件占用。
    await Future<void>.delayed(const Duration(milliseconds: 800));
    exit(0);
  }
}
