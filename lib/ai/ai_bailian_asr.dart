import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../util/log_util.dart';
import 'ai_config.dart';

/// 阿里云百炼实时语音识别（WebSocket 流式，模型下拉自选）：
/// 边录边送 16k 单声道 PCM，服务端持续回 result-generated，
/// 边说边出字、实时纠正；说完发 finish-task 收 final。
/// 唤醒与 VAD 仍是本地小模型，VAD 判开口/说完。
class AiBailianAsrException implements Exception {
  final String message;
  const AiBailianAsrException(this.message);
  @override
  String toString() => message;
}

class AiBailianAsr {
  AiBailianAsr(this.config);
  final AiConfig config;
  bool get ready => config.speechReady;

  /// 常见同音误识纠错（转写后本地替换）。
  /// 只收几乎不会是正常用词的误识形，避免误伤正常句子。
  static const _corrections = <String, String>{
    '维仔': 'V仔',
    '威仔': 'V仔',
    '微仔': 'V仔',
    'V再': 'V仔',
    '极简电视': '极简TV',
    '订阅园': '订阅源',
    '订阅原': '订阅源',
    '定阅源': '订阅源',
    '影视园': '影视源',
    '直播园': '直播源',
    '远程配制': '远程配置',
    '数据代里': '数据代理',
    '广告切边过滤': '广告切片过滤',
    '下一级': '下一集',
    '上一级': '上一集',
    '快近': '快进',
    '央事': '央视',
    '为视': '卫视',
  };

  static String clean(String text) {
    var out = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    _corrections.forEach((wrong, right) => out = out.replaceAll(wrong, right));
    return out;
  }

  /// 探活：建连 + run-task 等 task-started，成功即凭据/网络通。
  Future<void> testConnection() async {
    final session = AiBailianAsrSession(config);
    try {
      await session.start();
    } finally {
      await session.close();
    }
  }
}

/// 一轮聆听的流式会话。音频帧在 task-started 前先缓冲，
/// 就绪后按序补发，不丢开口几百毫秒。
class AiBailianAsrSession {
  AiBailianAsrSession(this.config, {this.onPartial});

  final AiConfig config;

  /// 实时 partial（已完成句 + 当前句），边说边出字滚动修正。
  final void Function(String text)? onPartial;

  static const _hotwords = <String, int>{
    'V仔': 5,
    '极简TV': 5,
    '订阅源': 5,
    '影视源': 4,
    '直播源': 4,
    '远程配置': 4,
    '数据代理': 4,
    '广告切片过滤': 4,
    '下一集': 4,
    '上一集': 4,
    '央视': 4,
    '卫视': 4,
    'CCTV': 4,
    'hghub-plugin': 3,
    'LibreTV': 3,
    'OpenRouter': 3,
  };

  WebSocket? _ws;
  StreamSubscription<dynamic>? _sub;
  final String _taskId = _uuid();
  bool _started = false;
  bool _closed = false;
  bool _finishSent = false;
  final List<Uint8List> _pending = [];
  final StringBuffer _completed = StringBuffer();
  String _current = '';
  Completer<void>? _startedCompleter;
  Completer<String>? _finalCompleter;
  String? _error;

  static String _uuid() {
    final r = Random.secure();
    final b = List<int>.generate(16, (_) => r.nextInt(256));
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    String h(int i) => b[i].toRadixString(16).padLeft(2, '0');
    return '${h(0)}${h(1)}${h(2)}${h(3)}-${h(4)}${h(5)}-${h(6)}${h(7)}-${h(8)}${h(9)}-${h(10)}${h(11)}${h(12)}${h(13)}${h(14)}${h(15)}';
  }

  bool get _isQwenAudio => config.bailianModel.startsWith('qwen-audio');

  /// 8k 模型只收 8000Hz，其余 16000Hz。
  int get _sampleRate => config.bailianModel.contains('-8k-') ? 8000 : 16000;

  String get _url {
    final ws = config.bailianWorkspaceId.trim();
    // 填了业务空间 ID 走专属域名，否则走通用域名。
    return ws.isEmpty ? 'wss://dashscope.aliyuncs.com/api-ws/v1/inference' : 'wss://$ws.cn-beijing.maas.aliyuncs.com/api-ws/v1/inference';
  }

  Future<void> start() async {
    if (!config.speechReady) {
      throw const AiBailianAsrException('语音识别还没配置，先到模型配置里填阿里百炼 API Key');
    }
    _startedCompleter = Completer<void>();
    try {
      _ws = await WebSocket.connect(
        _url,
        headers: {'Authorization': 'Bearer ${config.bailianApiKey.trim()}', 'user-agent': 'EasyTV'},
      ).timeout(const Duration(seconds: 10));
    } on WebSocketException catch (e) {
      LogUtil.e('AI 百炼识别建连失败: $e', tag: 'AiBailianAsr');
      throw AiBailianAsrException(_friendlyHandshake('$e'));
    } on TimeoutException {
      throw const AiBailianAsrException('语音识别连接超时，检查网络后再试');
    } catch (e) {
      LogUtil.e('AI 百炼识别建连失败: $e', tag: 'AiBailianAsr');
      throw const AiBailianAsrException('语音识别连接失败，检查网络后再试');
    }
    if (_closed) {
      await _ws?.close();
      return;
    }
    _sub = _ws!.listen(_onMessage, onError: _onSocketError, onDone: _onSocketDone, cancelOnError: false);
    _ws!.add(
      jsonEncode({
        'header': {'action': 'run-task', 'task_id': _taskId, 'streaming': 'duplex'},
        'payload': {
          'task_group': 'audio',
          'task': 'asr',
          'function': 'recognition',
          'model': config.bailianModel,
          'parameters': {
            'format': 'pcm',
            'sample_rate': _sampleRate,
            // Qwen-Audio-ASR-Flash 支持多语种提示，中英混说都认；
            // Fun-ASR 只认第一个，只给中文。
            'language_hints': _isQwenAudio ? ['zh', 'en'] : ['zh'],
            'max_sentence_silence': 1750,
            // 即时热词（权重 1-5）：应用专名优先识别，仅 Qwen-Audio
            // 支持即时词表，Fun-ASR 走预编译热词不传。热词仅主业务
            // 空间支持（官方文档）。
            if (_isQwenAudio) 'vocabulary': _hotwords,
          },
          'input': <String, dynamic>{},
        },
      }),
    );
    await _startedCompleter!.future.timeout(
      const Duration(seconds: 10),
      onTimeout: () => throw const AiBailianAsrException('语音识别启动超时，检查网络后再试'),
    );
  }

  String _friendlyHandshake(String detail) {
    if (detail.contains('401') || detail.contains('403')) {
      return '阿里百炼 API Key 无效，检查模型配置里的语音识别配置';
    }
    if (detail.contains('429')) return '阿里百炼免费额度或请求频率已达上限，稍后再试';
    return '语音识别连接失败，检查网络和模型配置后再试';
  }

  /// 送一帧 16k 单声道样本（Float32 -1..1），转 PCM16 二进制帧。
  void addSamples(Float32List samples) {
    if (_closed || _finishSent) return;
    // 采集固定 16k；8k 模型相邻两样本平均降采样到 8k 再送。
    final step = _sampleRate == 8000 ? 2 : 1;
    final count = samples.length ~/ step;
    final bytes = ByteData(count * 2);
    for (var i = 0; i < count; i++) {
      final v = step == 1 ? samples[i] : (samples[i * 2] + samples[i * 2 + 1]) / 2;
      bytes.setInt16(i * 2, (v.clamp(-1.0, 1.0) * 32767).round(), Endian.little);
    }
    final frame = bytes.buffer.asUint8List();
    if (!_started || _ws == null) {
      // 建连期缓冲上限约 10 秒，防异常时无限攒。
      if (_pending.fold<int>(0, (a, e) => a + e.length) < 320000) _pending.add(frame);
      return;
    }
    _ws!.add(frame);
  }

  /// 说完：发 finish-task，等 task-finished 回 final 全文。
  Future<String> finish() async {
    if (_error != null) throw AiBailianAsrException(_error!);
    if (_ws == null) {
      // 还没建连就收尾（极短句）：等启动完成再收。
      await _startedCompleter?.future;
    }
    if (_error != null) throw AiBailianAsrException(_error!);
    _finalCompleter = Completer<String>();
    if (!_finishSent) {
      _finishSent = true;
      _ws?.add(
        jsonEncode({
          'header': {'action': 'finish-task', 'task_id': _taskId, 'streaming': 'duplex'},
          'payload': {'input': <String, dynamic>{}},
        }),
      );
    }
    try {
      return await _finalCompleter!.future.timeout(const Duration(seconds: 15));
    } on TimeoutException {
      // 超时用已收到的 partial 兜底，不让整句白说。
      final text = AiBailianAsr.clean('$_completed$_current');
      if (text.isNotEmpty) return text;
      throw const AiBailianAsrException('语音识别超时，检查网络后再试');
    }
  }

  Future<void> close() async {
    _closed = true;
    await _sub?.cancel();
    _sub = null;
    try {
      await _ws?.close();
    } catch (_) {}
    _ws = null;
  }

  void _onMessage(dynamic message) {
    if (message is! String) return;
    Map<String, dynamic> data;
    try {
      data = jsonDecode(message) as Map<String, dynamic>;
    } catch (_) {
      return;
    }
    final header = data['header'] as Map<String, dynamic>? ?? const {};
    final event = header['event'] as String? ?? '';
    switch (event) {
      case 'task-started':
        _started = true;
        for (final frame in _pending) {
          _ws?.add(frame);
        }
        _pending.clear();
        if (!(_startedCompleter?.isCompleted ?? true)) _startedCompleter!.complete();
      case 'result-generated':
        final payload = data['payload'] as Map<String, dynamic>? ?? const {};
        final output = payload['output'] as Map<String, dynamic>? ?? const {};
        final sentence = output['sentence'] as Map<String, dynamic>? ?? const {};
        if (sentence['heartbeat'] == true) return;
        final text = sentence['text'] as String? ?? '';
        if (text.isEmpty) return;
        if (sentence['sentence_end'] == true) {
          _completed.write(text);
          _current = '';
        } else {
          _current = text;
        }
        onPartial?.call(AiBailianAsr.clean('$_completed$_current'));
      case 'task-finished':
        final text = AiBailianAsr.clean('$_completed$_current');
        if (!(_finalCompleter?.isCompleted ?? true)) _finalCompleter!.complete(text);
      case 'task-failed':
        final code = header['error_code'] ?? '';
        final msg = header['error_message'] ?? '';
        LogUtil.e('AI 百炼识别 task-failed code=$code msg=$msg', tag: 'AiBailianAsr');
        _error = _friendlyTaskError('$code $msg');
        if (!(_startedCompleter?.isCompleted ?? true)) {
          _startedCompleter!.completeError(AiBailianAsrException(_error!));
        }
        if (!(_finalCompleter?.isCompleted ?? true)) {
          _finalCompleter!.completeError(AiBailianAsrException(_error!));
        }
    }
  }

  String _friendlyTaskError(String detail) {
    final d = detail.toLowerCase();
    if (d.contains('401') || d.contains('403') || d.contains('invalidapikey') || d.contains('unauthorized')) {
      return '阿里百炼 API Key 无效，检查模型配置里的语音识别配置';
    }
    if (d.contains('arrearage')) {
      return '阿里百炼账号欠费或模型免费额度未开通，检查百炼控制台后再试';
    }
    if (d.contains('429') || d.contains('quota') || d.contains('throttling') || d.contains('limit')) {
      return '阿里百炼免费额度或请求频率已达上限，稍后再试';
    }
    return '语音识别失败，检查网络和模型配置后再试';
  }

  void _onSocketError(Object e) {
    LogUtil.e('AI 百炼识别连接出错: $e', tag: 'AiBailianAsr');
    _error ??= '语音识别连接中断，检查网络后再试';
    if (!(_startedCompleter?.isCompleted ?? true)) {
      _startedCompleter!.completeError(AiBailianAsrException(_error!));
    }
    if (!(_finalCompleter?.isCompleted ?? true)) {
      // 已有 partial 时用它兜底收尾。
      final text = AiBailianAsr.clean('$_completed$_current');
      if (text.isNotEmpty) {
        _finalCompleter!.complete(text);
      } else {
        _finalCompleter!.completeError(AiBailianAsrException(_error!));
      }
    }
  }

  void _onSocketDone() {
    if (_closed) return;
    if (!(_finalCompleter?.isCompleted ?? true)) {
      final text = AiBailianAsr.clean('$_completed$_current');
      if (text.isNotEmpty) {
        _finalCompleter!.complete(text);
      } else if (_finishSent) {
        _finalCompleter!.complete('');
      }
    }
  }
}
