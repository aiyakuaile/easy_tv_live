import 'dart:io';

import 'package:fvp/fvp.dart' as fvp;

/// 双内核播放：安卓/iOS 默认原生播放器（ExoPlayer/AVPlayer，直播流畅），
/// 原生不支持的协议/格式自动切 fvp（libmdk）兜底；桌面端无官方实现，恒用 fvp。
///
/// fvp 接管靠替换 VideoPlayerPlatform.instance，内部保存了官方实现，
/// 再次 registerWith 且 platforms 不含当前平台即可还原，因此可按源动态切换。
/// 切换必须在创建新播放器之前、旧播放器释放之后进行。
class PlayerKernelUtil {
  PlayerKernelUtil._();

  static bool _fvpActive = false;

  /// 当前是否由 fvp 接管（仅安卓/iOS 有意义，桌面恒为 true）。
  static bool get fvpActive => _fvpActive || (!Platform.isAndroid && !Platform.isIOS);

  static Map<String, dynamic> _options({required bool includeMobile}) {
    return {
      'platforms': [
        if (includeMobile) ...['android', 'ios'],
        'windows',
        'linux',
        'macos',
      ],
      // 不写死解码器列表：用各平台默认硬解（Android AMediaCodec、Apple VT、
      // Windows MFT/D3D11、Linux VAAPI 等）。
      // 直播低延迟模式：丢帧追赶最新画面，避免越播越延迟、卡顿累积。
      'lowLatency': 2,
      'player': {'cc': '0', 'buffer': '1000+15000'},
      'global': {'logLevel': 'Error'},
    };
  }

  /// 启动时注册：桌面端 fvp，安卓/iOS 先用原生，播放时按源再切。
  static void registerInitial() {
    fvp.registerWith(options: _options(includeMobile: false));
    _fvpActive = false;
  }

  /// 播放前确保内核正确。[useFvp] 为 true 时让 fvp 接管安卓/iOS，
  /// 为 false 时还原官方原生实现。桌面端无操作（恒 fvp）。
  static void ensureKernel({required bool useFvp}) {
    if (!Platform.isAndroid && !Platform.isIOS) return;
    if (useFvp == _fvpActive) return;
    fvp.registerWith(options: _options(includeMobile: useFvp));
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
