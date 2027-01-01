import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_mili_tts/flutter_mili_tts.dart';
import 'package:flutter_neutts/flutter_neutts.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sp_util/sp_util.dart';

/// 本地 TTS 引擎（mili-tts 中文专精 / NeuTTS 多语言+克隆）的模型
/// 目录、下载管理与合成封装。模型不进安装包，运行时手动下载到
/// 应用支持目录；下载逐文件进行（必需在前、可选在后），每行独立
/// 进度，断点续传 + SHA256 校验后才落正式文件名，换源重试。
/// 合成走两个插件的 worker isolate，不卡 UI；打断语义与
/// Edge/系统播报一致（见 AiVoice.stopSpeak）。

/// 一个可下载模型文件。urls 按优先级排（国内镜像在前、官方兜底），
/// 各源字节一致（同一 SHA256），续传可跨源。
class LocalTtsFile {
  const LocalTtsFile({
    required this.id,
    required this.engine,
    required this.localName,
    required this.sha256,
    required this.bytes,
    required this.displayName,
    required this.purpose,
    required this.required,
    required this.urls,
  });
  final String id;

  /// mili / neutts
  final String engine;
  final String localName;
  final String sha256;
  final int bytes;
  final String displayName;
  final String purpose;

  /// 必需文件排前面；可选文件按需下载。
  final bool required;
  final List<String> urls;

  String get sizeLabel => '${(bytes / 1024 / 1024).toStringAsFixed(1)} MiB';
}

const _miliHosts = ['https://hf-mirror.com', 'https://huggingface.co'];
List<String> _miliUrls(String remotePath) => [for (final h in _miliHosts) '$h/kevinzhow/mili-tts/resolve/v0.2.0/$remotePath'];

/// mili-tts 全部模型仅 Q8_0：必需多音字+苏晴，可选林溪/陆川。
final miliFiles = <LocalTtsFile>[
  LocalTtsFile(
    id: 'mili-yomi',
    engine: 'mili',
    localName: 'mili-yomi-zh-q8_0.gguf',
    sha256: '3b0047ca00e52fbb7b19c74f8d8ccabff23720aa92dfbd1479df695614a54003',
    bytes: 3003648,
    displayName: '多音字模型 mili-yomi-zh · Q8_0',
    purpose: '多音字读音与停顿，必需',
    required: true,
    urls: _miliUrls('mili-yomi-zh/mili-yomi-zh-q8_0.gguf'),
  ),
  LocalTtsFile(
    id: 'mili-suqing',
    engine: 'mili',
    localName: 'mili-tts-zh-suqing-q8_0.gguf',
    sha256: '37d2f9f1754fe12b677038dc17d2cbfef2ca4c29d0d1af244312efb31af5c8f0',
    bytes: 5054688,
    displayName: '苏晴（女声） · Q8_0',
    purpose: '推荐音色，必需',
    required: true,
    urls: _miliUrls('mili-tts-zh/mili-tts-zh-suqing-q8_0.gguf'),
  ),
  LocalTtsFile(
    id: 'mili-linxi',
    engine: 'mili',
    localName: 'mili-tts-zh-linxi-q8_0.gguf',
    sha256: '8896fa5bcf90febedffa89674152c9da0a23a58ae4e03b5997af30d185a0c12e',
    bytes: 5054688,
    displayName: '林溪（女声） · Q8_0',
    purpose: '可选音色',
    required: false,
    urls: _miliUrls('mili-tts-zh/mili-tts-zh-linxi-q8_0.gguf'),
  ),
  LocalTtsFile(
    id: 'mili-luchuan',
    engine: 'mili',
    localName: 'mili-tts-zh-luchuan-q8_0.gguf',
    sha256: '4628d5b23f1f43fc59fee7ba1264cd3b62963849cc3648ccb3e2e3e2db86193e',
    bytes: 5054688,
    displayName: '陆川（男声） · Q8_0',
    purpose: '可选音色',
    required: false,
    urls: _miliUrls('mili-tts-zh/mili-tts-zh-luchuan-q8_0.gguf'),
  ),
];

const miliVoiceIds = ['suqing', 'linxi', 'luchuan'];
const miliVoiceNames = {'suqing': '苏晴（女声）', 'linxi': '林溪（女声）', 'luchuan': '陆川（男声）'};

/// NeuTTS 模型源：ModelScope（国内快，仅 GGUF）→ hf-mirror → 官方；
/// 音色 .mtv 只有 HF 镜像两源。各源字节一致（同一 SHA256）。
List<String> _neuttsGgufUrls(String localName, String remotePath) => [
  'https://modelscope.cn/models/oddmeta/neutts-mini-1-q8-0/resolve/master/$localName',
  'https://hf-mirror.com/Kiyowwu/neuvoice-models/resolve/main/$remotePath',
  'https://huggingface.co/Kiyowwu/neuvoice-models/resolve/main/$remotePath',
];
List<String> _neuttsVoiceUrls(String name) => [
  'https://hf-mirror.com/Kiyowwu/neuvoice-models/resolve/main/voices/$name.mtv',
  'https://huggingface.co/Kiyowwu/neuvoice-models/resolve/main/voices/$name.mtv',
];

class NeuVoiceDef {
  const NeuVoiceDef(this.name, this.displayName, this.language, this.transcript, this.sha256, this.bytes);
  final String name;
  final String displayName;
  final String language;
  final String transcript;
  final String sha256;
  final int bytes;
}

/// 内置音色（中文 wei/mei/hao 在前，其余语言可选）。
const neuttsVoices = [
  NeuVoiceDef('wei', 'Wei（中文女声）', 'zh', '原子如此微小,以至于这句话末尾的句号处可以', 'cc5b07399c4ed3b24f3c9be91e3d8d4f5c045bae2b9ea690cff7417f5181c1f8', 88508),
  NeuVoiceDef('mei', 'Mei（中文女声）', 'zh', '薄墙不可能长时间抵抗得住一次坚决的', 'e590e90b3300548838bf66dbe6608e39f7bdaa089818bafce715e20631640819', 92596),
  NeuVoiceDef('hao', 'Hao（中文男声）', 'zh', '土耳其三面环海：西面是爱琴海，北面是黑海', 'e1fb0ef28716c666ef4045e305dd881201281306b2199ef347f812a3a5d45b00', 98748),
  NeuVoiceDef(
    'amelia',
    'Amelia（英文）',
    'en',
    'It is part of the National Underground Railroad Network',
    '70269ae8443989c559e65ff56c9d2e30bc9dd5f64bd411f4cc375f782011a48e',
    88376,
  ),
  NeuVoiceDef(
    'camille',
    'Camille（法文）',
    'fr',
    'Il peut être tiré en fil fin, qui peut être tordu',
    '40803ece455a4b124c60212cee381cecb121b52a790bd5ebd4b898ee49b962a0',
    80180,
  ),
  NeuVoiceDef('haruka', 'Haruka（日文）', 'ja', 'この共鳴では、磁場と電波の作用で', 'a36b4389780693d10860b75aa97248b5e6412c4f551c194b96542c496ab1165d', 96592),
  NeuVoiceDef(
    'minji',
    'Minji（韩文）',
    'ko',
    '잠수함은 물밑에서 움직이도록 설계된 배이며,',
    '1a80ca5b32a7c29dd18b892be07ab21c6abacbcdab50291b67402de67fdfa1b7',
    90376,
  ),
];

/// NeuTTS 文件：必需 backbone+decoder+默认音色 wei，可选其余音色
/// 与克隆编码器（仅克隆时需要，克隆出的 .mtv 长期复用）。
final neuttsFiles = <LocalTtsFile>[
  LocalTtsFile(
    id: 'neutts-backbone',
    engine: 'neutts',
    localName: 'neutts-backbone-q8_0.gguf',
    sha256: '03385d49ed39ff33cb560cb996b4d687c2bd504d9f9cc4bc1e829ee6deb7c119',
    bytes: 54083840,
    displayName: 'NeuTTS 主模型 backbone · Q8_0',
    purpose: '必需',
    required: true,
    urls: _neuttsGgufUrls('neutts-backbone-q8_0.gguf', 'core/neutts-backbone-q8_0.gguf'),
  ),
  LocalTtsFile(
    id: 'neutts-decoder',
    engine: 'neutts',
    localName: 'neutts-decoder-q8_0.gguf',
    sha256: '3d08dd4dc9ba827b15aa14dc6e3f84bf5fee78d72f4e70ceb204090025bdc72d',
    bytes: 24452704,
    displayName: 'NeuTTS 解码器 decoder · Q8_0',
    purpose: '必需',
    required: true,
    urls: _neuttsGgufUrls('neutts-decoder-q8_0.gguf', 'core/neutts-decoder-q8_0.gguf'),
  ),
  for (final v in neuttsVoices)
    LocalTtsFile(
      id: 'neutts-voice-${v.name}',
      engine: 'neutts',
      localName: '${v.name}.mtv',
      sha256: v.sha256,
      bytes: v.bytes,
      displayName: '音色 ${v.displayName}',
      purpose: v.name == 'wei' ? '默认音色，必需' : '可选音色',
      required: v.name == 'wei',
      urls: _neuttsVoiceUrls(v.name),
    ),
  LocalTtsFile(
    id: 'neutts-encoder',
    engine: 'neutts',
    localName: 'neutts-voice-encoder-q8_0.gguf',
    sha256: '716fae94ff76eabd4dca162e6b07f37f4c8b020478bf67ee84dc0b7f9a7a4f08',
    bytes: 49207712,
    displayName: '声音克隆编码器 · Q8_0',
    purpose: '可选，仅克隆自己的声音时需要',
    required: false,
    urls: _neuttsGgufUrls('neutts-voice-encoder-q8_0.gguf', 'encoder/neutts-voice-encoder-q8_0.gguf'),
  ),
];

List<LocalTtsFile> filesForEngine(String engine) => engine == 'mili' ? miliFiles : neuttsFiles;

/// 单文件下载状态。downloaded 只在长度+SHA 双验通过后为真。
class LocalTtsFileState {
  bool downloaded = false;
  bool downloading = false;
  double progress = 0;
  String? note;
  String? error;
}

/// 下载状态单一来源：设置页各行与就绪判定都读这里，
/// 每次转换 notifyListeners，下载完成立即翻转，不用刷新页面。
class LocalTtsStore extends ChangeNotifier {
  LocalTtsStore._();
  static final LocalTtsStore instance = LocalTtsStore._();

  String? _dir;
  bool _initialized = false;
  final Map<String, LocalTtsFileState> states = {
    for (final f in [...miliFiles, ...neuttsFiles]) f.id: LocalTtsFileState(),
  };
  final Map<String, Future<void>> _inFlight = {};
  bool _busy = false;
  bool get busy => _busy;

  Future<String> dir() async {
    if (_dir != null) return _dir!;
    final support = await getApplicationSupportDirectory();
    _dir = p.join(support.path, 'local_tts');
    await Directory(_dir!).create(recursive: true);
    return _dir!;
  }

  String pathOf(LocalTtsFile f) => p.join(_dir ?? '', f.localName);

  /// 启动/进设置页时核对磁盘：长度+SHA 双验才算已下载。
  Future<void> init() async {
    await dir();
    if (_initialized) return;
    _initialized = true;
    for (final f in states.keys) {
      final file = [...miliFiles, ...neuttsFiles].firstWhere((e) => e.id == f);
      states[f]!.downloaded = await _fileOk(file);
    }
    notifyListeners();
  }

  Future<bool> _fileOk(LocalTtsFile f) async {
    try {
      final file = File(pathOf(f));
      if (!await file.exists()) return false;
      if (await file.length() != f.bytes) return false;
      final digest = await sha256.bind(file.openRead()).first;
      return digest.toString() == f.sha256;
    } on FileSystemException {
      return false;
    }
  }

  bool isDownloaded(String id) => states[id]?.downloaded ?? false;

  /// 引擎就绪：必需文件齐 + 所选音色文件在。
  bool engineReady(String engine, String voiceId) {
    if (engine == 'mili') {
      return isDownloaded('mili-yomi') && isDownloaded('mili-$voiceId');
    }
    final voiceFile = voiceId.startsWith('clone:')
        ? File(p.join(_dir ?? '', 'cloned', '${voiceId.substring(6)}.mtv')).existsSync()
        : isDownloaded('neutts-voice-$voiceId');
    return isDownloaded('neutts-backbone') && isDownloaded('neutts-decoder') && voiceFile;
  }

  /// 下载单个文件（同文件重复调用合并同一传输，不跳行）。
  Future<void> download(LocalTtsFile f) {
    final existing = _inFlight[f.id];
    if (existing != null) return existing;
    final future = _download(f).whenComplete(() => _inFlight.remove(f.id));
    _inFlight[f.id] = future;
    return future;
  }

  Future<void> _download(LocalTtsFile f) async {
    await dir();
    final state = states[f.id]!;
    if (state.downloaded) return;
    state
      ..downloading = true
      ..error = null
      ..note = '准备下载…';
    notifyListeners();
    try {
      await _downloadVerified(f, (fraction, note) {
        // 进度单调高水位，换源/续传不回跳；UI 节流由行组件负责。
        if (fraction > state.progress) state.progress = fraction;
        if (note != null) state.note = note;
        notifyListeners();
      });
      state
        ..downloaded = true
        ..progress = 1
        ..note = '已下载，校验通过';
    } catch (e) {
      state.error = '$e';
      state.note = null;
    } finally {
      state.downloading = false;
      notifyListeners();
    }
  }

  /// 逐个下载一组文件：失败不跳过其余，最后如实汇总。
  Future<List<String>> downloadMany(List<LocalTtsFile> files) async {
    if (_busy) return const [];
    _busy = true;
    notifyListeners();
    final failed = <String>[];
    try {
      for (final f in files) {
        if (states[f.id]!.downloaded) continue;
        await download(f);
        if (!states[f.id]!.downloaded) failed.add(f.displayName);
      }
    } finally {
      _busy = false;
      notifyListeners();
    }
    return failed;
  }

  Future<void> _downloadVerified(LocalTtsFile f, void Function(double fraction, String? note) onProgress) async {
    if (await _fileOk(f)) {
      onProgress(1, '已下载，校验通过');
      return;
    }
    final failures = <String>[];
    for (var round = 0; round < 2; round++) {
      for (final url in f.urls) {
        final host = Uri.parse(url).host;
        try {
          await _attempt(f, url, host, onProgress, retrying: failures.isNotEmpty);
          onProgress(1, '已下载，校验通过');
          return;
        } catch (e) {
          failures.add('$host：${_describe(e)}');
          onProgress(_partFraction(f), '源 $host 失败，正在换源重试…');
        }
        final isLast = round == 1 && url == f.urls.last;
        if (!isLast) {
          await Future<void>.delayed(Duration(milliseconds: 800 * failures.length.clamp(1, 4)));
        }
      }
    }
    throw '下载失败（${failures.join('；')}），请检查网络后点重试，已下载部分保留可续传';
  }

  double _partFraction(LocalTtsFile f) {
    try {
      final part = File('${pathOf(f)}.part');
      if (!part.existsSync() || f.bytes == 0) return 0;
      return (part.lengthSync() / f.bytes).clamp(0.0, 1.0);
    } on FileSystemException {
      return 0;
    }
  }

  String _describe(Object e) {
    if (e is TimeoutException) return '超时（${e.message ?? '无响应'}）';
    if (e is HttpException) return e.message;
    if (e is SocketException) return '网络错误（${e.message}）';
    if (e is FileSystemException) return '写文件失败（${e.message}）';
    return '$e';
  }

  Future<void> _attempt(
    LocalTtsFile f,
    String url,
    String host,
    void Function(double, String?) onProgress, {
    required bool retrying,
  }) async {
    final target = File(pathOf(f));
    await target.parent.create(recursive: true);
    final part = File('${target.path}.part');
    var existing = await part.exists() ? await part.length() : 0;
    if (existing > f.bytes) {
      await part.delete();
      existing = 0;
    }
    if (existing == f.bytes && existing > 0) {
      onProgress(1, '校验已下载文件…');
      if (await _partOk(f, part)) {
        await _install(part, target);
        return;
      }
      await part.delete();
      existing = 0;
    }
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15)
      ..idleTimeout = const Duration(seconds: 30)
      ..userAgent = 'easy_tv_live'
      ..autoUncompress = false;
    IOSink? sink;
    try {
      final request = await client
          .getUrl(Uri.parse(url))
          .timeout(const Duration(seconds: 20), onTimeout: () => throw TimeoutException('连接 $host'));
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      if (existing > 0) request.headers.set(HttpHeaders.rangeHeader, 'bytes=$existing-');
      final response = await request.close().timeout(const Duration(seconds: 30), onTimeout: () => throw TimeoutException('等待 $host 响应'));
      if (response.statusCode == HttpStatus.requestedRangeNotSatisfiable && existing > 0) {
        await response.drain<void>().catchError((_) {});
        await part.delete();
        throw const HttpException('源文件与本地残片不匹配，已清除残片');
      }
      final resumed = existing > 0 && response.statusCode == HttpStatus.partialContent;
      if (existing > 0 && response.statusCode == HttpStatus.ok) {
        existing = 0;
        onProgress(0, '源 $host 不支持续传，从头下载…');
      } else if (response.statusCode != HttpStatus.ok && response.statusCode != HttpStatus.partialContent) {
        await response.drain<void>().catchError((_) {});
        throw HttpException('HTTP ${response.statusCode}');
      }
      if (resumed) {
        final range = response.headers.value('content-range') ?? '';
        final start = int.tryParse(RegExp(r'bytes (\d+)-').firstMatch(range)?.group(1) ?? '');
        if (start != existing) {
          await response.drain<void>().catchError((_) {});
          throw HttpException('续传位置不匹配（$range）');
        }
      }
      final expectedRemaining = f.bytes - existing;
      if (response.contentLength != -1 && response.contentLength != expectedRemaining) {
        await response.drain<void>().catchError((_) {});
        throw HttpException('源文件大小不符（${response.contentLength} ≠ $expectedRemaining）');
      }
      onProgress(f.bytes == 0 ? 0 : existing / f.bytes, existing > 0 ? '断点续传中（$host）…' : (retrying ? '换源重试中（$host）…' : '下载中（$host）…'));
      final out = part.openWrite(mode: existing > 0 ? FileMode.append : FileMode.write);
      sink = out;
      var received = existing;
      await for (final chunk in response.timeout(
        const Duration(seconds: 30),
        onTimeout: (ctrl) {
          ctrl.addError(TimeoutException('下载停滞（$host 30 秒无数据）'));
          ctrl.close();
        },
      )) {
        if (received + chunk.length > f.bytes) {
          await out.close();
          sink = null;
          await part.delete();
          throw const HttpException('源返回数据超出文件大小，已清除残片');
        }
        out.add(chunk);
        received += chunk.length;
        onProgress(f.bytes == 0 ? 0 : received / f.bytes, null);
      }
      await out.flush();
      await out.close();
      sink = null;
      if (received != f.bytes) {
        throw HttpException('连接提前结束（$received/${f.bytes} 字节，残片保留可续传）');
      }
    } finally {
      try {
        await sink?.close();
      } catch (_) {}
      client.close(force: true);
    }
    onProgress(1, '校验 SHA256…');
    if (!await _partOk(f, part)) {
      await part.delete();
      throw const HttpException('SHA256 校验不符，已清除残片换源重下');
    }
    await _install(part, target);
  }

  Future<bool> _partOk(LocalTtsFile f, File part) async {
    try {
      if (await part.length() != f.bytes) return false;
      final digest = await sha256.bind(part.openRead()).first;
      return digest.toString() == f.sha256;
    } on FileSystemException {
      return false;
    }
  }

  Future<void> _install(File part, File target) async {
    if (await target.exists()) await target.delete();
    await part.rename(target.path);
  }
}

/// 本地引擎合成：整段文本一次合成返回 WAV 字节（24kHz），
/// 与 Edge 整段合成同一条播放管线。引擎实例常驻复用，
/// 切音色重开；打断时 cancel（mili 杀 worker 懒重启，
/// NeuTTS 关闭实例下次重开），不留半截合成占状态。
class LocalTtsEngine {
  LocalTtsEngine._();
  static final LocalTtsEngine instance = LocalTtsEngine._();

  MiliTts? _mili;
  String? _miliVoice;
  NeuTts? _neutts;
  final Set<String> _neuttsOpenedVoices = {};

  static const _miliVoiceKey = 'aiMiliVoiceId';
  static const _neuttsVoiceKey = 'aiNeuttsVoiceId';
  static String get miliVoiceId {
    final v = SpUtil.getString(_miliVoiceKey, defValue: 'suqing') ?? 'suqing';
    return miliVoiceIds.contains(v) ? v : 'suqing';
  }

  static Future<void> setMiliVoiceId(String id) async => SpUtil.putString(_miliVoiceKey, id);

  /// NeuTTS 音色：内置名或 clone:<名字>。
  static String get neuttsVoiceId => SpUtil.getString(_neuttsVoiceKey, defValue: 'wei') ?? 'wei';
  static Future<void> setNeuttsVoiceId(String id) async => SpUtil.putString(_neuttsVoiceKey, id);

  LocalTtsFile _file(String id) => [...miliFiles, ...neuttsFiles].firstWhere((f) => f.id == id);

  Future<Uint8List> synthesize(String engine, String text, {required String languageCode}) async {
    final store = LocalTtsStore.instance;
    await store.init();
    if (engine == 'mili') {
      final voice = miliVoiceId;
      if (!store.engineReady('mili', voice)) {
        throw StateError('mili-tts 模型未下载完整');
      }
      if (_mili == null || _miliVoice != voice) {
        await _mili?.close();
        _mili = await MiliTts.open(voiceModelPath: store.pathOf(_file('mili-$voice')), yomiModelPath: store.pathOf(_file('mili-yomi')));
        _miliVoice = voice;
      }
      final result = await _mili!.synthesize(text);
      return result.wavBytes;
    }
    final voice = neuttsVoiceId;
    if (!store.engineReady('neutts', voice)) {
      throw StateError('NeuTTS 模型未下载完整');
    }
    _neutts ??= await NeuTts.openAsync(
      backbonePath: store.pathOf(_file('neutts-backbone')),
      decoderPath: store.pathOf(_file('neutts-decoder')),
      dataDir: await NeuTts.bundledDataDir(),
    );
    final String voicePath;
    final String transcript;
    final String voiceLang;
    if (voice.startsWith('clone:')) {
      final name = voice.substring(6);
      voicePath = p.join(await store.dir(), 'cloned', '$name.mtv');
      transcript = SpUtil.getString('aiNeuttsCloneTranscript_$name', defValue: '') ?? '';
      voiceLang = 'zh';
    } else {
      final def = neuttsVoices.firstWhere((v) => v.name == voice, orElse: () => neuttsVoices.first);
      voicePath = store.pathOf(_file('neutts-voice-${def.name}'));
      transcript = def.transcript;
      voiceLang = def.language;
    }
    if (!_neuttsOpenedVoices.contains(voice)) {
      await _neutts!.voiceOpenAsync(name: voice, voicePath: voicePath, transcript: transcript, language: voiceLang);
      _neuttsOpenedVoices.add(voice);
    }
    final lang =
        neuttsVoices.any((v) => v.language == languageCode) ||
            const ['zh', 'en', 'fr', 'de', 'es', 'pt', 'it', 'ko', 'ja'].contains(languageCode)
        ? languageCode
        : voiceLang;
    final pcm = await _neutts!.synthesizeAsync(text, voice: voice, language: lang);
    return _pcmToWav(pcm, 24000);
  }

  /// 克隆自己的声音：录音样本 + 编码器 → .mtv 保存复用。
  /// 返回警告文案列表（空 = 无警告）。
  Future<List<String>> cloneVoice({
    required String name,
    required Float32List samples,
    required int sampleRate,
    required String transcript,
  }) async {
    final store = LocalTtsStore.instance;
    await store.init();
    if (!store.isDownloaded('neutts-backbone') || !store.isDownloaded('neutts-decoder') || !store.isDownloaded('neutts-encoder')) {
      throw StateError('克隆需要先下载 NeuTTS 主模型、解码器和克隆编码器');
    }
    _neutts ??= await NeuTts.openAsync(
      backbonePath: store.pathOf(_file('neutts-backbone')),
      decoderPath: store.pathOf(_file('neutts-decoder')),
      dataDir: await NeuTts.bundledDataDir(),
    );
    final outDir = Directory(p.join(await store.dir(), 'cloned'));
    await outDir.create(recursive: true);
    final outPath = p.join(outDir.path, '$name.mtv');
    final warnings = await _neutts!.createVoiceAsync(
      name: 'clone:$name',
      encoderPath: store.pathOf(_file('neutts-encoder')),
      samples: samples,
      sampleRate: sampleRate,
      transcript: transcript,
      language: 'zh',
      outVoicePath: outPath,
    );
    _neuttsOpenedVoices.add('clone:$name');
    await SpUtil.putString('aiNeuttsCloneTranscript_$name', transcript);
    final names = clonedVoiceNames();
    if (!names.contains(name)) {
      await SpUtil.putStringList('aiNeuttsClonedVoices', [...names, name]);
    }
    return VoiceCloneWarning.describe(warnings);
  }

  static List<String> clonedVoiceNames() => SpUtil.getStringList('aiNeuttsClonedVoices') ?? const [];

  /// 打断合成：mili 取消当前合成（worker 懒重启），
  /// NeuTTS 关闭实例（下次合成重开模型，约数百毫秒）。
  Future<void> cancel() async {
    try {
      await _mili?.cancelCurrent();
    } catch (_) {}
    _mili = null;
    _miliVoice = null;
    try {
      _neutts?.close();
    } catch (_) {}
    _neutts = null;
    _neuttsOpenedVoices.clear();
  }

  static Uint8List _pcmToWav(Float32List pcm, int sampleRate) {
    final dataBytes = pcm.length * 2;
    final out = ByteData(44 + dataBytes);
    void writeString(int offset, String s) {
      for (var i = 0; i < s.length; i++) {
        out.setUint8(offset + i, s.codeUnitAt(i));
      }
    }

    writeString(0, 'RIFF');
    out.setUint32(4, 36 + dataBytes, Endian.little);
    writeString(8, 'WAVE');
    writeString(12, 'fmt ');
    out.setUint32(16, 16, Endian.little);
    out.setUint16(20, 1, Endian.little);
    out.setUint16(22, 1, Endian.little);
    out.setUint32(24, sampleRate, Endian.little);
    out.setUint32(28, sampleRate * 2, Endian.little);
    out.setUint16(32, 2, Endian.little);
    out.setUint16(34, 16, Endian.little);
    writeString(36, 'data');
    out.setUint32(40, dataBytes, Endian.little);
    for (var i = 0; i < pcm.length; i++) {
      final v = (pcm[i].clamp(-1.0, 1.0) * 32767).round();
      out.setInt16(44 + i * 2, v, Endian.little);
    }
    return out.buffer.asUint8List();
  }

  /// WAV 时长（毫秒），字幕推进与播放完成判定用。
  static int wavDurationMs(Uint8List wav) {
    if (wav.length <= 44) return 0;
    return ((wav.length - 44) / 2 / 24000 * 1000).round();
  }
}
