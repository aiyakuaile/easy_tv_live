import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

/// sherpa-onnx 原生绑定全局只初始化一次：唤醒词 KWS 与 Silero
/// VAD 共用同一份绑定，各自维护 _bindingsReady 会重复
/// initBindings，第二次初始化可能扰动已创建的原生对象。
bool _ready = false;

void ensureSherpaBindings() {
  if (_ready) return;
  sherpa.initBindings();
  _ready = true;
}
