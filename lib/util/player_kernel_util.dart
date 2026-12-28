import 'dart:async';
import 'dart:io';

import 'package:fvp/fvp.dart' as fvp;
import 'package:fvp/mdk.dart' as mdk;

/// 播放场景：直播与点播只差 fvp 缓冲大小（直播小缓冲快切台，点播大缓冲求稳）。
enum PlaybackScene { live, vod }

/// 双内核播放：安卓/iOS 默认原生播放器（ExoPlayer/AVPlayer，直播流畅），
/// 原生不支持的协议/格式自动切 fvp（libmdk）兜底；桌面端无官方实现，恒用 fvp。
///
/// fvp 接管靠替换 VideoPlayerPlatform.instance，内部保存了官方实现，
/// 再次 registerWith 且 platforms 不含当前平台即可还原，因此可按源动态切换。
/// 切换必须在创建新播放器之前、旧播放器释放之后进行。
class PlayerKernelUtil {
  PlayerKernelUtil._();

  static bool _fvpActive = false;
  static PlaybackScene _scene = PlaybackScene.live;

  /// 当前 fvp 选项对应的场景（原生内核播放时仅作记录，下次切 fvp 时生效）。
  static PlaybackScene get scene => _scene;

  /// 当前是否由 fvp 接管（仅安卓/iOS 有意义，桌面恒为 true）。
  static bool get fvpActive => _fvpActive || (!Platform.isAndroid && !Platform.isIOS);

  static Map<String, dynamic> _options({required bool includeMobile, required PlaybackScene scene}) {
    final isLive = scene == PlaybackScene.live;
    return {
      'platforms': [
        if (includeMobile) ...['android', 'ios'],
        'windows',
        'linux',
        'macos',
      ],
      // 不写死解码器列表：用各平台默认硬解（Android AMediaCodec、Apple VT、
      // Windows MFT/D3D11、Linux VAAPI 等）。
      // 不传 lowLatency（fvp 默认 0）：直播也不追最新画面，只要不卡就行；
      // 该选项会丢帧追赶缓冲末端、压小探测时长，点播上还会播快乱跳，完全不用。
      // 缓冲 min+max（毫秒）：直播小缓冲快切台；点播放大，避免网络抖动就卡顿重连。
      'player': {'cc': '0', 'buffer': isLive ? '1000+15000' : '3000+60000'},
      // fvp/libmdk 日志全关：mdk 自身 logLevel Off，ffmpeg 层 quiet。
      // 应用自己的播放日志走 LogUtil，不受影响。
      'global': {'logLevel': 'Off', 'ffmpeg.loglevel': 'quiet'},
    };
  }

  /// 压住 fvp 日志。不能只靠 registerWith 的 global 选项：
  /// fvp 的 dartPluginClass 会在 main 前自动注册一次，其内部
  /// _setupMdk 延迟执行并把 log 设为 all；安卓/iOS 初始注册
  /// platforms 不含本平台时 registerWith 提前返回、global 选项
  /// 根本没存进去，自动注册那次的 all 就一直生效刷屏。
  /// 因此每次注册后同步关一次，再延迟一拍关一次，保证排在
  /// fvp 内部延迟的 _setupMdk 之后执行、最终状态为 Off。
  static void _silenceFvpLog() {
    void apply() {
      try {
        mdk.setGlobalOption('logLevel', 'Off');
        mdk.setGlobalOption('ffmpeg.loglevel', 'quiet');
      } catch (_) {
        // 原生库未就绪时忽略，registerWith 的 global 选项兜底。
      }
    }

    apply();
    unawaited(Future<void>.delayed(Duration.zero, apply));
  }

  /// 启动时注册：桌面端 fvp，安卓/iOS 先用原生，播放时按源再切。
  static void registerInitial() {
    _scene = PlaybackScene.live;
    fvp.registerWith(options: _options(includeMobile: false, scene: _scene));
    _silenceFvpLog();
    _fvpActive = false;
  }

  /// 播放前确保内核与场景选项正确。[useFvp] 为 true 时让 fvp 接管安卓/iOS，
  /// 为 false 时还原官方原生实现；[scene] 决定 fvp 的 buffer 大小。
  /// 必须在旧播放器释放之后、新播放器创建之前调用（选项在创建播放器时读取）。
  /// 桌面端恒 fvp，但场景变化时仍要重新注册以更新选项。
  static void ensureKernel({required bool useFvp, PlaybackScene scene = PlaybackScene.live}) {
    final sceneChanged = scene != _scene;
    _scene = scene;
    if (!Platform.isAndroid && !Platform.isIOS) {
      if (sceneChanged) {
        fvp.registerWith(options: _options(includeMobile: false, scene: scene));
        _silenceFvpLog();
      }
      return;
    }
    if (useFvp == _fvpActive && !(useFvp && sceneChanged)) return;
    // 原生播放时 platforms 不含当前平台，fvp 内部直接返回、不更新选项；
    // 场景已记录在 _scene，下次切 fvp 时按新场景注册。
    fvp.registerWith(
      options: _options(includeMobile: useFvp, scene: scene),
    );
    _silenceFvpLog();
    _fvpActive = useFvp;
  }

  /// 该播放源是否必须用 fvp（原生不支持）。
  ///
  /// 安卓 ExoPlayer 支持 HLS/DASH/RTSP/SmoothStreaming 及 MP4/MKV/TS/FLV 等，
  /// 不支持 RTMP、UDP 组播。iOS AVPlayer 只支持 HLS 与 MP4/MOV。
  static bool needsFvp(String url) {
    if (!Platform.isAndroid && !Platform.isIOS) return true;
    final uri = Uri.tryParse(url.trim());
    final scheme = uri?.scheme.toLowerCase() ?? '';
    if (Platform.isAndroid) {
      return scheme == 'rtmp' || scheme == 'rtmps' || scheme == 'udp' || scheme == 'rtp';
    }
    // iOS
    if (scheme != 'http' && scheme != 'https') return true;
    final path = (uri?.path ?? '').toLowerCase();
    return !(path.endsWith('.m3u8') || path.endsWith('.mp4') || path.endsWith('.mov') || path.endsWith('.m4v'));
  }

  /// 原生播放错误是否属于格式不支持（应切 fvp 重试同一条线路）。
  ///
  /// 官方 video_player 把 ExoPlayer 的 PlaybackException 拼进 errorDescription，
  /// 按错误码关键词分类；网络类错误换内核无用，返回 false 走切线路。
  /// iOS 错误信息不规整，不做分类（返回 false，靠全线路失败后兜底）。
  static bool isFormatError(String? errorDescription) {
    if (!Platform.isAndroid || errorDescription == null) return false;
    const formatCodes = [
      'PARSING_CONTAINER_UNSUPPORTED',
      'PARSING_MANIFEST_UNSUPPORTED',
      'PARSING_CONTAINER_MALFORMED',
      'PARSING_MANIFEST_MALFORMED',
      'DECODING_FORMAT_UNSUPPORTED',
      'DECODING_FORMAT_EXCEEDS_CAPABILITIES',
      'DECODER_INIT_FAILED',
      'DECODING_FAILED',
    ];
    return formatCodes.any(errorDescription.contains);
  }
}
