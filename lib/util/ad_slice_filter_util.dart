import 'package:sp_util/sp_util.dart';

/// 广告切片过滤开关（设置页「播放与网络」组）：默认开。
/// 媒体代理每次取清单时读 [enabled]，切换后对新播放（含切集/
/// 切线路重新取清单）生效，不热改正在播的流。
class AdSliceFilterUtil {
  AdSliceFilterUtil._();

  static const _enabledKey = 'vodAdSliceFilter';
  static bool? _enabled;

  /// 当前开关：首次读取时从持久化载入（main 已 await SpUtil
  /// 初始化），无记录默认开。
  static bool get enabled => _enabled ??= SpUtil.getBool(_enabledKey, defValue: true) ?? true;

  /// 设置开关并持久化。
  static void setEnabled(bool enabled) {
    _enabled = enabled;
    SpUtil.putBool(_enabledKey, enabled);
  }
}
