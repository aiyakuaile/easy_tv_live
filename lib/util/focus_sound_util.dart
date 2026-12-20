import 'dart:async';
import 'dart:io';

import 'package:easy_tv_live/util/env_util.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:sp_util/sp_util.dart';

/// 焦点音效音量档位（设置页 TV 专属）：关 / 小 / 中 / 大，默认中。
/// [volume] 是传给原生 SoundPool 的播放缩放（0~1），tick 与 edge 共用。
enum FocusSoundLevel {
  off(0),
  low(0.12),
  medium(0.35),
  high(1.0);

  const FocusSoundLevel(this.volume);

  final double volume;
}

/// TV 焦点音效：dpad 回调驱动，Android 原生 SoundPool 播放
/// （MainActivity 的 playFocusSound），零新依赖、低延迟。
/// 只在真 TV 响；手机/桌面根本不装 dpad 根，这里再兜底一层。
class FocusSoundUtil {
  FocusSoundUtil._();

  static const _channel = MethodChannel('easy_tv_live/device');
  static const _levelKey = 'focusSoundLevel';

  static FocusNode? _lastNode;
  static Route<dynamic>? _lastRoute;
  static DateTime? _lastTickAt;
  static DateTime? _lastEdgeAt;
  static DateTime? _lastNullAt;
  static FocusSoundLevel? _level;

  /// 当前档位：首次读取时从持久化载入（main 已 await SpUtil 初始化），
  /// 无记录或越界一律默认中。
  static FocusSoundLevel get level {
    final cached = _level;
    if (cached != null) return cached;
    final index = SpUtil.getInt(_levelKey, defValue: FocusSoundLevel.medium.index) ?? FocusSoundLevel.medium.index;
    return _level = (index >= 0 && index < FocusSoundLevel.values.length) ? FocusSoundLevel.values[index] : FocusSoundLevel.medium;
  }

  /// 设置档位并持久化；试听由调用方接 [preview]。
  static void setLevel(FocusSoundLevel level) {
    _level = level;
    SpUtil.putInt(_levelKey, level.index);
  }

  /// 调节时试听一声 tick（按新档位音量，关档静默）。
  /// 不走焦点移动的节流/去重，但记下时刻，避免紧接着的焦点
  /// 移动 tick 与试听叠成两声。
  static void preview() {
    if (!_enabled) return;
    _lastTickAt = DateTime.now();
    _play('tick');
  }

  /// 焦点变化：只有从一个真实节点移到另一个才 tick。
  /// 首次落焦（之前无焦点）不响；焦点短暂丢失后 150ms 内的
  /// 重新落焦多为页面切换/路由恢复，也不响。
  /// 快速连按节流到 50ms 一声，避免叠爆。
  static void onFocusChange(FocusNode? node) {
    if (!_enabled) return;
    final now = DateTime.now();
    if (node == null) {
      _lastNullAt = now;
      _lastNode = null;
      _lastRoute = null;
      return;
    }
    final previous = _lastNode;
    final previousRoute = _lastRoute;
    final context = node.context;
    final route = (context != null && context.mounted) ? ModalRoute.of(context) : null;
    _lastNode = node;
    _lastRoute = route;
    if (previous == null || identical(previous, node)) return;
    // 跨路由落焦是页面切换/返回恢复，不是遥控移动，不响。
    if (!identical(previousRoute, route)) return;
    final nullAt = _lastNullAt;
    if (nullAt != null && now.difference(nullAt) < const Duration(milliseconds: 150)) return;
    final lastTick = _lastTickAt;
    if (lastTick != null && now.difference(lastTick) < const Duration(milliseconds: 50)) return;
    _lastTickAt = now;
    _play('tick');
  }

  /// 撞边：只接 Dpad 根这一层（不接 DpadRegion.onEdge），不双响。
  /// 节流 120ms，长按顶边不连珠炮。
  static void onBlockedMove() {
    if (!_enabled) return;
    final now = DateTime.now();
    final lastEdge = _lastEdgeAt;
    if (lastEdge != null && now.difference(lastEdge) < const Duration(milliseconds: 120)) return;
    _lastEdgeAt = now;
    _play('edge');
  }

  static bool get _enabled => Platform.isAndroid && EnvUtil.isTV();

  static void _play(String kind) {
    final volume = level.volume;
    // 关档直接静音，不打原生通道。
    if (volume <= 0) return;
    unawaited(_channel.invokeMethod<void>('playFocusSound', {'kind': kind, 'volume': volume}).catchError((_) {}));
  }
}
