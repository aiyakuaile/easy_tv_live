import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;
import 'package:sp_util/sp_util.dart';

import '../util/github_proxy.dart';
import '../util/log_util.dart';
import 'ai_bailian_asr.dart';
import 'ai_sherpa_bindings.dart';

/// 本地 Whisper 识别（离线、免 Key、免额度）：用已集成的
/// sherpa-onnx 跑 Whisper int8 模型，不新增原生依赖。
/// 评估过 whisper_ggml：iOS 需 15.6+、Linux 无 arm64、构建期
/// 还要下载 FFmpeg，与全平台单包冲突，故不用。
/// 模型按需下载（base 约 153MB / small 约 357MB），断点续传；
/// 推理在常驻子 isolate，模型只加载一次，不卡 UI。
/// 中文质量：base 明显弱于百炼，small 接近可用但下载大、
/// 推理慢；本地档定位离线/无额度兜底。
class AiWhisperException implements Exception {
  final String message;
  const AiWhisperException(this.message);
  @override
  String toString() => message;
}

class AiWhisperModel {
  final String id;
  final Map<String, int> files; // 文件名 -> 精确字节数
  const AiWhisperModel(this.id, this.files);
  int get totalBytes => files.values.fold(0, (a, b) => a + b);
  String get sizeLabel => '${(totalBytes / 1048576).round()}MB';
}

class AiWhisperAsr {
  AiWhisperAsr._();
  static final AiWhisperAsr instance = AiWhisperAsr._();

  static const models = <AiWhisperModel>[
    AiWhisperModel('base', {'base-encoder.int8.onnx': 29120534, 'base-decoder.int8.onnx': 130672026, 'base-tokens.txt': 816730}),
    AiWhisperModel('small', {'small-encoder.int8.onnx': 112442483, 'small-decoder.int8.onnx': 262226114, 'small-tokens.txt': 816730}),
  ];

  static AiWhisperModel modelById(String id) => models.firstWhere((m) => m.id == id, orElse: () => models.first);

  static String _installedKey(String id) => 'ai_whisper_installed_$id';

  /// 同步就绪标记（下载校验通过后写入），供配置层判断。
  static bool installedFlag(String id) => SpUtil.getBool(_installedKey(id), defValue: false) ?? false;

  static Future<Directory> modelDir(String id) async {
    final support = await getApplicationSupportDirectory();
    return Directory('${support.path}/ai_whisper/$id');
  }

  /// 文件齐全且字节数精确才算已下载；不一致清就绪标记。
  static Future<bool> isInstalled(String id) async {
    final model = modelById(id);
    final dir = await modelDir(id);
    for (final entry in model.files.entries) {
      final file = File('${dir.path}/${entry.key}');
      if (!await file.exists() || await file.length() != entry.value) {
        if (installedFlag(id)) await SpUtil.putBool(_installedKey(id), false);
        return false;
      }
    }
    if (!installedFlag(id)) await SpUtil.putBool(_installedKey(id), true);
    return true;
  }

  /// 已下载字节（含断点 .part），设置页显示进度/续传状态。
  static Future<int> downloadedBytes(String id) async {
    final model = modelById(id);
    final dir = await modelDir(id);
    var sum = 0;
    for (final entry in model.files.entries) {
      final done = File('${dir.path}/${entry.key}');
      final part = File('${dir.path}/${entry.key}.part');
      if (await done.exists() && await done.length() == entry.value) {
        sum += entry.value;
      } else if (await part.exists()) {
        sum += (await part.length()).clamp(0, entry.value);
      }
    }
    return sum;
  }

  static bool _downloading = false;
  static bool get downloading => _downloading;

  /// 下载模型三件套：单文件 Range 断点续传，中文优先国内镜像、
  /// 失败换官方源续传同一断点。全部校验字节数后置就绪标记。
  static Future<void> download(String id, {void Function(double progress)? onProgress}) async {
    if (_downloading) throw const AiWhisperException('模型正在下载中');
    _downloading = true;
    try {
      final model = modelById(id);
      final dir = await modelDir(id);
      await dir.create(recursive: true);
      var base = 0;
      for (final entry in model.files.entries) {
        await _downloadFile(model, entry.key, entry.value, dir, (got) {
          onProgress?.call((base + got) / model.totalBytes);
        });
        base += entry.value;
        onProgress?.call(base / model.totalBytes);
      }
      if (!await isInstalled(id)) throw const AiWhisperException('模型下载校验失败，重新下载试试');
      LogUtil.v('AI 本地 Whisper $id 模型下载完成', tag: 'AiWhisper');
    } finally {
      _downloading = false;
    }
  }

  static Future<void> _downloadFile(AiWhisperModel model, String name, int size, Directory dir, void Function(int got) onGot) async {
    final done = File('${dir.path}/$name');
    if (await done.exists() && await done.length() == size) {
      onGot(size);
      return;
    }
    final part = File('${dir.path}/$name.part');
    final hosts = GithubProxy.isChinese ? ['hf-mirror.com', 'huggingface.co'] : ['huggingface.co', 'hf-mirror.com'];
    Object? lastError;
    for (final host in hosts) {
      try {
        await _fetchWithResume('https://$host/csukuangfj/sherpa-onnx-whisper-${model.id}/resolve/main/$name', part, size, onGot);
        if (await part.length() != size) throw const AiWhisperException('模型文件大小不对');
        if (await done.exists()) await done.delete();
        await part.rename(done.path);
        return;
      } catch (e) {
        lastError = e;
        LogUtil.v('AI Whisper 模型 $name 经 $host 下载失败，换源续传: $e', tag: 'AiWhisper');
      }
    }
    throw AiWhisperException('模型下载失败，检查网络后重试（$lastError）');
  }

  static Future<void> _fetchWithResume(String url, File part, int size, void Function(int got) onGot) async {
    var offset = await part.exists() ? await part.length() : 0;
    if (offset > size) {
      await part.delete();
      offset = 0;
    }
    if (offset == size) {
      onGot(size);
      return;
    }
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final request = await client.getUrl(Uri.parse(url));
      if (offset > 0) request.headers.set(HttpHeaders.rangeHeader, 'bytes=$offset-');
      final response = await request.close();
      if (response.statusCode == 200) {
        offset = 0; // 服务端不支持续传，从头写
      } else if (response.statusCode != 206) {
        throw AiWhisperException('下载返回 ${response.statusCode}');
      }
      final sink = part.openWrite(mode: offset > 0 ? FileMode.append : FileMode.write);
      var got = offset;
      var lastReport = 0;
      try {
        await for (final chunk in response) {
          sink.add(chunk);
          got += chunk.length;
          if (got - lastReport > 1048576) {
            lastReport = got;
            onGot(got.clamp(0, size));
          }
        }
        await sink.flush();
      } finally {
        await sink.close();
      }
      onGot(got.clamp(0, size));
    } finally {
      client.close(force: true);
    }
  }

  // —— 常驻推理 isolate ——
  SendPort? _workerPort;
  String _loadedKey = '';
  bool _busy = false;
  bool get busy => _busy;

  Future<SendPort> _ensureWorker() async {
    if (_workerPort != null) return _workerPort!;
    final ready = ReceivePort();
    await Isolate.spawn(_whisperWorkerMain, ready.sendPort, debugName: 'ai-whisper');
    _workerPort = await ready.first as SendPort;
    return _workerPort!;
  }

  Future<String> _call(List<Object?> message) async {
    final port = await _ensureWorker();
    final reply = ReceivePort();
    port.send([...message, reply.sendPort]);
    final result = await reply.first;
    if (result is List && result.first == 'error') {
      throw AiWhisperException('${result[1]}');
    }
    return '${result is List ? result[1] : result}';
  }

  /// 预加载模型（开听时调用，首句不用等加载）。
  Future<void> ensureLoaded(String modelId, String language) async {
    final key = '$modelId/$language';
    if (_loadedKey == key) return;
    if (!await isInstalled(modelId)) {
      throw const AiWhisperException('本地 Whisper 模型还没下载，先到模型配置里下载');
    }
    final dir = await modelDir(modelId);
    await _call([
      'load',
      '${dir.path}/$modelId-encoder.int8.onnx',
      '${dir.path}/$modelId-decoder.int8.onnx',
      '${dir.path}/$modelId-tokens.txt',
      language,
    ]);
    _loadedKey = key;
  }

  /// 整段转写（16k 单声道样本）。忙时返回 null（partial 丢弃用）。
  Future<String?> transcribe(String modelId, String language, Float32List samples, {bool dropIfBusy = false}) async {
    if (_busy && dropIfBusy) return null;
    await ensureLoaded(modelId, language);
    _busy = true;
    try {
      final text = await _call(['transcribe', samples]);
      return AiBailianAsr.clean(text);
    } finally {
      _busy = false;
    }
  }
}

/// 推理子 isolate：模型常驻，逐条处理 load/transcribe。
void _whisperWorkerMain(SendPort mainPort) {
  ensureSherpaBindings();
  final inbox = ReceivePort();
  mainPort.send(inbox.sendPort);
  sherpa.OfflineRecognizer? recognizer;
  inbox.listen((message) {
    if (message is! List) return;
    final reply = message.last as SendPort;
    try {
      switch (message.first) {
        case 'load':
          recognizer?.free();
          recognizer = sherpa.OfflineRecognizer(
            sherpa.OfflineRecognizerConfig(
              model: sherpa.OfflineModelConfig(
                whisper: sherpa.OfflineWhisperModelConfig(
                  encoder: message[1] as String,
                  decoder: message[2] as String,
                  language: message[4] as String,
                  task: 'transcribe',
                ),
                tokens: message[3] as String,
                modelType: 'whisper',
                numThreads: 4,
              ),
            ),
          );
          reply.send(['ok', '']);
        case 'transcribe':
          final rec = recognizer;
          if (rec == null) throw const AiWhisperException('本地 Whisper 模型未加载');
          final stream = rec.createStream();
          try {
            stream.acceptWaveform(samples: message[1] as Float32List, sampleRate: 16000);
            rec.decode(stream);
            reply.send(['ok', rec.getResult(stream).text]);
          } finally {
            stream.free();
          }
      }
    } catch (e) {
      reply.send(['error', '本地识别失败：$e']);
    }
  });
}
