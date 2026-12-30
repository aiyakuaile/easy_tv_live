import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter_tinyasr/flutter_tinyasr.dart';
import 'package:sp_util/sp_util.dart';

import '../util/github_proxy.dart';
import '../util/log_util.dart';
import 'ai_bailian_asr.dart';

/// 本地 TinyASR 识别（Telegram 开源引擎，社区插件 flutter_tinyasr）：
/// 与 Whisper/百炼并存可选。模型按语言包手动下载（中文包约 36MB），
/// 不进安装包；引擎库随插件进包约 +1.6MB/平台。
/// 语言不写死：默认跟设备语言选包，设置里可改选；
/// 下载源按设备语言选——中文设备先 hf-mirror 镜像，海外先官方，
/// 失败由插件依次切官方 HF / GitHub raw 备用源，SHA-256 校验。
class AiTinyAsrException implements Exception {
  final String message;
  const AiTinyAsrException(this.message);
  @override
  String toString() => message;
}

class AiTinyAsr {
  AiTinyAsr._();
  static final AiTinyAsr instance = AiTinyAsr._();

  /// 可选语言目录（插件目录为准，含英文名/本地名）。
  static List<TinyAsrLanguage> get languages => TinyAsrModels.languages;

  /// 设备语言对应的识别语言码；目录里没有对应包时回退英文。
  static String deviceLanguage() {
    final locale = PlatformDispatcher.instance.locale;
    final tag = locale.countryCode == null || locale.countryCode!.isEmpty
        ? locale.languageCode
        : '${locale.languageCode}-${locale.countryCode}';
    return TinyAsrModels.resolve(tag) ?? TinyAsrModels.resolve(locale.languageCode) ?? 'en';
  }

  /// 归一语言码：目录外的值回退设备语言，保证下拉值唯一存在。
  static String normalizeLanguage(String? code) {
    if (code == null || code.isEmpty) return deviceLanguage();
    return TinyAsrModels.resolve(code) ?? deviceLanguage();
  }

  static TinyAsrLanguage languageByCode(String code) =>
      languages.firstWhere((l) => l.code == normalizeLanguage(code), orElse: () => languages.first);

  /// 语言包下载体积文案（语言模型 + VAD）。
  static String sizeLabel(String code) {
    final model = TinyAsrModels.forLanguage(normalizeLanguage(code));
    final bytes = model.downloadSize + TinyAsrModels.voiceActivity.downloadSize;
    return '${(bytes / 1048576).round()}MB';
  }

  static String _installedKey(String code) => 'ai_tinyasr_installed_${normalizeLanguage(code)}';

  /// 同步就绪标记（下载校验通过后写入），供配置层判断。
  static bool installedFlag(String code) => SpUtil.getBool(_installedKey(code), defValue: false) ?? false;

  /// 模型仓库：中文设备镜像在前，海外官方在前（插件 mirrors
  /// 先于官方源尝试，官方含 HF 与 GitHub raw 两个备用）。
  static TinyAsrModelStore _store() => TinyAsrModelStore(
    mirrors: GithubProxy.isChinese
        ? [Uri.parse('https://hf-mirror.com/TelegramMessenger/TinyASR/resolve/main/models/')]
        : const [],
  );

  /// 语言模型与 VAD 都在才算已下载；不一致清就绪标记。
  static Future<bool> isInstalled(String code) async {
    final store = _store();
    final installed =
        await store.isInstalled(TinyAsrModels.forLanguage(normalizeLanguage(code))) &&
        await store.isInstalled(TinyAsrModels.voiceActivity);
    if (installed != installedFlag(code)) await SpUtil.putBool(_installedKey(code), installed);
    return installed;
  }

  static bool _downloading = false;
  static bool get downloading => _downloading;

  /// 下载语言包 + VAD：插件负责断点续传与校验，进度按
  /// 下载体积加权合并。全部就绪后置就绪标记。
  static Future<void> download(String code, {void Function(double progress)? onProgress}) async {
    if (_downloading) throw const AiTinyAsrException('模型正在下载中');
    _downloading = true;
    try {
      final language = normalizeLanguage(code);
      final store = _store();
      final model = TinyAsrModels.forLanguage(language);
      final vad = TinyAsrModels.voiceActivity;
      final total = model.downloadSize + vad.downloadSize;
      var base = 0;
      for (final item in [model, vad]) {
        await store.obtain(
          item,
          onProgress: (received, _) => onProgress?.call((base + received.clamp(0, item.downloadSize)) / total),
        );
        base += item.downloadSize;
        onProgress?.call(base / total);
      }
      if (!await isInstalled(language)) throw const AiTinyAsrException('模型下载校验失败，重新下载试试');
      LogUtil.v('AI 本地 TinyASR $language 模型下载完成', tag: 'AiTinyAsr');
    } on TinyAsrException catch (e) {
      throw AiTinyAsrException('模型下载失败，检查网络后重试（${e.message}）');
    } finally {
      _downloading = false;
    }
  }

  // —— 引擎常驻，换语言包才重载 ——
  TinyAsrEngine? _engine;
  String _loadedLanguage = '';
  bool _busy = false;
  bool get busy => _busy;

  /// 预加载引擎（开听时调用，首句不用等加载）。
  Future<void> ensureLoaded(String code) async {
    final language = normalizeLanguage(code);
    if (_engine != null && _loadedLanguage == language) return;
    if (!await isInstalled(language)) {
      throw const AiTinyAsrException('本地 TinyASR 模型还没下载，先到模型配置里下载');
    }
    final store = _store();
    try {
      final modelPath = await store.obtain(TinyAsrModels.forLanguage(language));
      final vadPath = await store.obtain(TinyAsrModels.voiceActivity);
      final engine = await TinyAsrEngine.load(modelPath: modelPath, vadPath: vadPath);
      final old = _engine;
      _engine = engine;
      _loadedLanguage = language;
      if (old != null) unawaited(old.dispose());
    } on TinyAsrException catch (e) {
      throw AiTinyAsrException('本地 TinyASR 引擎加载失败：${e.message}');
    }
  }

  /// 整段转写（16k 单声道样本）。忙时返回 null（partial 丢弃用）。
  /// [contextPhrases] 是当前上下文短语（片名/频道名等），
  /// 经上下文偏置提高专名命中，对应 Whisper 热词的位置。
  Future<String?> transcribe(
    String code,
    Float32List samples, {
    bool dropIfBusy = false,
    List<String> contextPhrases = const [],
  }) async {
    if (_busy && dropIfBusy) return null;
    final language = normalizeLanguage(code);
    await ensureLoaded(language);
    _busy = true;
    try {
      final phrases = contextPhrases.where((p) => p.trim().isNotEmpty).take(20).join('，');
      final transcript = await _engine!.transcribe(
        samples,
        language: language,
        context: phrases.isEmpty ? null : TinyAsrContext(title: phrases),
      );
      return AiBailianAsr.clean(transcript.text);
    } on TinyAsrException catch (e) {
      throw AiTinyAsrException('本地识别失败：${e.message}');
    } finally {
      _busy = false;
    }
  }
}
