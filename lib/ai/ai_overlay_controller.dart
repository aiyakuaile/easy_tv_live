import 'package:flutter/widgets.dart';

/// V仔助手全局层控制器：对话不进路由栈，而是挂在 Navigator 之上
/// 的全屏 overlay（见 ai_floating.dart），路由跳转（播放/详情/
/// 设置）不会把对话压到底下。
///
/// 状态只有两种形态：
/// - 对话中：全屏 overlay 铺满屏幕盖住一切；
/// - 非对话：缩成小悬浮按钮/边缘小条（悬浮开关开时），或完全
///   隐藏只等唤醒词/入口招呼。
/// 对话页保活不销毁，缩下去再展开历史与卡片都在。
class AiAssistantOverlay extends ChangeNotifier with WidgetsBindingObserver {
  AiAssistantOverlay._();
  static final AiAssistantOverlay instance = AiAssistantOverlay._();

  bool _open = false;

  /// 对话页是否已构建（首次展开后保活）。
  bool _built = false;
  bool _autoStartPending = false;

  /// AI 任务是否正在执行（思考/工具/播报/点卡动作）：界面
  /// 收起后任务继续在后台跑，悬浮层据此暂停唤醒常听，避免
  /// 播报声或环境声把对话误展开；任务结束再恢复唤醒。
  final ValueNotifier<bool> taskRunning = ValueNotifier<bool>(false);

  bool get isOpen => _open;
  bool get isBuilt => _built;

  /// Hero 共享元素转场进行中：悬浮 bot 本体在飞向对话页舞台
  /// 吉祥物位置（或反向飞回），对话页里的吉祥物先隐藏，落点
  /// 交接时才显形，避免两个同色 bot 叠在一起看不出飞行。
  final ValueNotifier<bool> heroInFlight = ValueNotifier<bool>(false);

  bool _backInterceptorInstalled = false;

  /// 系统返回前置拦截：必须在 runApp 前注册（见 main），这样
  /// didPopRoute 排在 WidgetsApp 的 Navigator 处理之前。对话
  /// 全屏展开时系统返回先收成悬浮窗、绝不落到路由栈——否则
  /// 底层路由先退（或抽屉/面板等 LocalHistory 先关、页面自带
  /// PopScope 同次被触发），V仔还全屏盖在上面。缩回后放行，
  /// 返回恢复路由自己的导航。弹窗/底表同理：先收 V仔，
  /// 下一次返回才关弹窗。
  void installBackInterceptor() {
    if (_backInterceptorInstalled) return;
    _backInterceptorInstalled = true;
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  Future<bool> didPopRoute() async {
    if (!_open) return false;
    handleBack();
    return true;
  }

  /// 消费一次返回：只把全屏界面收成小悬浮按钮，不中断正在
  /// 执行的 AI 任务。系统返回（didPopRoute）与借顶层路由的
  /// PopEntry 共用。
  void handleBack() => minimize();

  /// 完整展开全屏对话。[autoStartCall] 为唤醒词招呼进来时自动
  /// 开始聆听。
  void show({bool autoStartCall = false}) {
    _built = true;
    if (autoStartCall) _autoStartPending = true;
    if (_open) {
      // 已在对话中被唤醒词再次招呼：只补自动聆听请求。
      if (autoStartCall) notifyListeners();
      return;
    }
    _open = true;
    notifyListeners();
  }

  /// 只收起界面回悬浮：关闭按钮/系统返回/打开模型配置、工具
  /// 导航到播放/详情/直播/页面、命令执行完自动缩回、聆听
  /// 超时，全部走这里。界面形态与任务生命周期解耦——正在
  /// 执行的思考、工具与播报不取消，继续在后台完成；对话页
  /// 只停聆听（悬浮时不开麦），历史、卡片与执行状态保活，
  /// 再展开直接接上。真正的打断只有红色打断按钮/结束对话。
  void minimize() {
    if (!_open) return;
    _autoStartPending = false;
    _open = false;
    notifyListeners();
  }

  /// 对话页取走待处理的自动聆听请求（只生效一次）。
  bool consumeAutoStart() {
    final pending = _autoStartPending;
    _autoStartPending = false;
    return pending;
  }
}
