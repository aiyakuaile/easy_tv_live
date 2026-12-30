import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:sp_util/sp_util.dart';

import '../setting/phone_assist_service.dart';
import '../util/env_util.dart';
import '../util/log_util.dart';
import '../widget/app_toast.dart';

/// 播放同步的形态分工（一处守卫，各页面不靠自觉）：
/// - 手机（竖屏/横屏）：连接控制端，扫码连电视/桌面，播放同步过去；
/// - TV：接收端，18828 服务启动常开，设置页出二维码；
/// - 桌面：接收端，互联开关默认关，开启后重启应用才启动服务出二维码。
/// 手机永不启动服务，TV/桌面永不做扫码连接端。
abstract final class PlaySyncForm {
  /// 手机形态：移动平台且非 TV（平板同手机走连接端）。
  static bool get isPhone => EnvUtil.isMobile && !EnvUtil.isTV();

  /// TV 形态。
  static bool get isTv => EnvUtil.isTV();

  /// 桌面形态：非移动平台（Windows/macOS/Linux）。
  static bool get isDesktop => !EnvUtil.isMobile;

  /// 接收端形态（TV / 桌面）：出二维码、接播放同步。
  static bool get isReceiver => isTv || isDesktop;

  /// 桌面互联开关（默认关，重启应用后生效）。
  static bool get desktopInterconnectEnabled =>
      SpUtil.getBool(_desktopEnabledKey, defValue: false) ?? false;

  static Future<void> setDesktopInterconnectEnabled(bool value) async {
    await SpUtil.putBool(_desktopEnabledKey, value);
  }

  static const _desktopEnabledKey = 'play_sync_desktop_enabled';

  /// 启动时是否打开 18828 服务：TV 常开；桌面看互联开关；手机永不。
  static bool get shouldStartService =>
      isTv || (isDesktop && desktopInterconnectEnabled);

  /// 形态标识（/ping 回给手机展示用）。
  static String get formName => isTv ? 'tv' : (isDesktop ? 'desktop' : 'phone');
}

/// 手机端与接收端的连接状态。
class PlaySyncState {
  /// 心跳确认可达才为 true；存了地址但探不通时为 false（自动重连中）。
  final bool connected;

  /// 接收端地址，如 http://192.168.1.8:18828；未连接过为 null。
  final String? address;

  /// 接收端设备名（/ping 返回）。
  final String? deviceName;

  /// 接收端形态：tv / desktop。
  final String? form;

  const PlaySyncState({
    this.connected = false,
    this.address,
    this.deviceName,
    this.form,
  });

  PlaySyncState copyWith({bool? connected, String? deviceName, String? form}) {
    return PlaySyncState(
      connected: connected ?? this.connected,
      address: address,
      deviceName: deviceName ?? this.deviceName,
      form: form ?? this.form,
    );
  }
}

/// 手机端播放同步连接控制器（全局单例，连接不绑任何页面）：
/// 扫码连接后地址持久化，心跳每 10 秒探活，连续 2 次失败判断开；
/// 断开后只要地址还在就继续探，接收端回来自动重连；
/// 手动断开清地址。退出同步页面、切路由都不影响连接。
class PlaySyncController {
  PlaySyncController._();
  static final PlaySyncController instance = PlaySyncController._();

  static const _addressKey = 'play_sync_address';
  static const _deviceNameKey = 'play_sync_device_name';
  static const _formKey = 'play_sync_form';

  final ValueNotifier<PlaySyncState> state = ValueNotifier(
    const PlaySyncState(),
  );

  Timer? _heartbeat;
  int _failCount = 0;
  bool _probing = false;

  bool get connected => state.value.connected;

  /// 后续批次播放拦截守卫：互联且手机形态才同步过去。
  bool get shouldSync => connected && PlaySyncForm.isPhone;

  /// 应用启动时调用（仅手机）：恢复上次连接并开始心跳自动重连。
  void init() {
    if (!PlaySyncForm.isPhone) return;
    final address = SpUtil.getString(_addressKey, defValue: '') ?? '';
    if (address.isEmpty) return;
    state.value = PlaySyncState(
      address: address,
      deviceName: SpUtil.getString(_deviceNameKey, defValue: ''),
      form: SpUtil.getString(_formKey, defValue: ''),
    );
    _startHeartbeat();
    unawaited(_probe());
  }

  /// 扫码内容是否为播放同步二维码（?tab=sync）。
  static bool isSyncQr(String? content) {
    if (content == null || content.isEmpty) return false;
    final uri = Uri.tryParse(content);
    return uri != null && uri.queryParameters['tab'] == 'sync';
  }

  /// 从扫码内容解析接收端地址（scheme://host:port）。
  static String? addressFromQr(String content) {
    final uri = Uri.tryParse(content);
    if (uri == null || uri.host.isEmpty) return null;
    final port = uri.hasPort ? uri.port : PhoneAssistService.port;
    return 'http://${uri.host}:$port';
  }

  /// 连接接收端：先 /ping 确认是极简TV 服务，再持久化并开始心跳。
  Future<bool> connect(String address) async {
    final info = await _ping(address);
    if (info == null) {
      AppToast.error('连接失败，请确认电视/桌面与手机在同一网络');
      return false;
    }
    await SpUtil.putString(_addressKey, address);
    await SpUtil.putString(_deviceNameKey, info.deviceName);
    await SpUtil.putString(_formKey, info.form);
    _failCount = 0;
    state.value = PlaySyncState(
      connected: true,
      address: address,
      deviceName: info.deviceName,
      form: info.form,
    );
    _startHeartbeat();
    AppToast.success('已连接${info.deviceName}');
    return true;
  }

  /// 手动断开：通知接收端清连接标识，清本地地址，停心跳。
  Future<void> disconnect() async {
    final address = state.value.address;
    _heartbeat?.cancel();
    _heartbeat = null;
    _failCount = 0;
    state.value = const PlaySyncState();
    await SpUtil.putString(_addressKey, '');
    await SpUtil.putString(_deviceNameKey, '');
    await SpUtil.putString(_formKey, '');
    if (address != null && address.isNotEmpty) {
      try {
        await http
            .post(Uri.parse('$address/exit'))
            .timeout(const Duration(seconds: 3));
      } catch (_) {
        // 接收端已不在也无妨，本地断开即生效。
      }
    }
    AppToast.show('已断开连接');
  }

  void _startHeartbeat() {
    _heartbeat?.cancel();
    _heartbeat = Timer.periodic(const Duration(seconds: 10), (_) {
      unawaited(_probe());
    });
  }

  Future<void> _probe() async {
    final address = state.value.address;
    if (address == null || address.isEmpty || _probing) return;
    _probing = true;
    try {
      final info = await _ping(address);
      // 探活期间用户手动断开/换了地址，这次结果作废。
      if (state.value.address != address) return;
      if (info != null) {
        _failCount = 0;
        if (!state.value.connected) {
          state.value = state.value.copyWith(
            connected: true,
            deviceName: info.deviceName,
            form: info.form,
          );
          LogUtil.v('播放同步已重连: $address');
        }
      } else {
        _failCount++;
        if (_failCount >= 2 && state.value.connected) {
          state.value = state.value.copyWith(connected: false);
          AppToast.show(state.value.form == 'desktop' ? '与桌面连接已断开，恢复本机播放' : '与电视连接已断开，恢复本机播放');
        }
      }
    } finally {
      _probing = false;
    }
  }

  Future<({String deviceName, String form})?> _ping(String address) async {
    try {
      final response = await http
          .get(Uri.parse('$address/ping'))
          .timeout(const Duration(seconds: 3));
      if (response.statusCode != 200) return null;
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      if (data['ok'] != true) return null;
      final name = (data['deviceName'] as String?)?.trim() ?? '';
      final form = (data['form'] as String?)?.trim() ?? '';
      return (
        deviceName: name.isEmpty ? (form == 'desktop' ? '桌面' : '电视') : name,
        form: form,
      );
    } catch (_) {
      return null;
    }
  }
}
