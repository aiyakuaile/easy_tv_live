import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../util/app_theme.dart';
import '../util/env_util.dart';
import '../widget/app_toast.dart';
import 'ai_config.dart';
import 'ai_home_page.dart';
import 'ai_mascot.dart';
import 'ai_wake_word.dart';

/// AI 全局悬浮层（非 TV）：挂在 MaterialApp builder 的 Navigator 之上，
/// 任意页面可见。两个开关都在 AI 设置里：
/// - 显示悬浮窗：GrokBot 形象悬浮，可拖动；无人对话数秒后自动吸附
///   屏幕边缘收成小条，点击/唤醒完整展开进 AI 对话，动画过渡。
/// - 开启语音唤醒：sherpa-onnx KWS 前台常听「你好V仔」，命中
///   同样展开进对话（自动开始聆听）；对话期暂停防自触发。
class AiFloatingOverlay extends StatefulWidget {
  final Widget child;
  const AiFloatingOverlay({super.key, required this.child});

  @override
  State<AiFloatingOverlay> createState() => _AiFloatingOverlayState();
}

class _AiFloatingOverlayState extends State<AiFloatingOverlay> {
  AiConfig _config = AiConfig.loadSync();
  bool _docked = false;
  bool _aiOpen = false;
  bool _dragging = false;
  Offset? _pos; // 左上角位置，null 用默认右下
  bool _dockLeft = false;
  Timer? _dockTimer;

  static const _botSize = 64.0;
  static const _barWidth = 16.0;
  static const _barHeight = 56.0;

  @override
  void initState() {
    super.initState();
    AiConfig.settingsRevision.addListener(_onSettingsChanged);
    AiWakeWord.instance.onWake = _onWake;
    _syncWake();
    _armDockTimer();
  }

  @override
  void dispose() {
    AiConfig.settingsRevision.removeListener(_onSettingsChanged);
    _dockTimer?.cancel();
    super.dispose();
  }

  void _onSettingsChanged() {
    if (!mounted) return;
    setState(() {
      _config = AiConfig.loadSync();
      _docked = false;
    });
    _syncWake();
    _armDockTimer();
  }

  void _syncWake() {
    if (EnvUtil.isTV()) return;
    if (_config.wakeEnabled && !_aiOpen) {
      unawaited(AiWakeWord.instance.start());
    } else if (!_config.wakeEnabled) {
      unawaited(AiWakeWord.instance.stop());
    }
  }

  void _armDockTimer() {
    _dockTimer?.cancel();
    if (!_config.floatingEnabled) return;
    _dockTimer = Timer(const Duration(seconds: 4), () {
      if (mounted && !_aiOpen && !_dragging) setState(() => _docked = true);
    });
  }

  void _onWake() {
    if (_aiOpen) return;
    unawaited(_openAi(autoStartCall: true));
  }

  Future<void> _openAi({bool autoStartCall = false}) async {
    final navigator = AppToast.navigatorKey.currentState;
    if (navigator == null || _aiOpen) return;
    // 先完整展开再进对话：小条滑出成完整 bot，动画播完推页面。
    if (_docked) {
      setState(() => _docked = false);
      await Future<void>.delayed(const Duration(milliseconds: 380));
    }
    _dockTimer?.cancel();
    _aiOpen = true;
    AiWakeWord.instance.pause();
    if (mounted) setState(() {});
    await navigator.push(MaterialPageRoute(fullscreenDialog: true, builder: (_) => AiHomePage(autoStartCall: autoStartCall)));
    _aiOpen = false;
    AiWakeWord.instance.resume();
    _syncWake();
    if (mounted) setState(() {});
    _armDockTimer();
  }

  @override
  Widget build(BuildContext context) {
    if (EnvUtil.isTV() || !_config.floatingEnabled || _aiOpen) {
      return widget.child;
    }
    final size = MediaQuery.sizeOf(context);
    final pos = _pos ?? Offset(size.width - _botSize - 16, size.height - _botSize - 110);
    final clamped = Offset(pos.dx.clamp(0, size.width - _botSize), pos.dy.clamp(40, size.height - _botSize - 20));
    // 吸附小条：贴左/右边缘，只露一条主题色小条 + 半个 bot 眼睛位。
    final dockedLeft = _dockLeft ? 0.0 : size.width - _barWidth;
    return Stack(
      children: [
        widget.child,
        AnimatedPositioned(
          duration: _dragging ? Duration.zero : const Duration(milliseconds: 380),
          curve: Curves.easeOutBack,
          left: _docked ? dockedLeft : clamped.dx,
          top: clamped.dy,
          child: GestureDetector(
            onTap: () => unawaited(_openAi()),
            onPanStart: (_) {
              _dragging = true;
              _dockTimer?.cancel();
              if (_docked) setState(() => _docked = false);
            },
            onPanUpdate: (d) {
              setState(() => _pos = clamped + d.delta);
            },
            onPanEnd: (_) {
              _dragging = false;
              // 松手吸附最近的左右边缘，短暂停留完整形态再收小条。
              final current = _pos ?? clamped;
              _dockLeft = current.dx + _botSize / 2 < size.width / 2;
              setState(() {
                _pos = Offset(_dockLeft ? 8 : size.width - _botSize - 8, current.dy);
              });
              _armDockTimer();
            },
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 380),
              curve: Curves.easeOutBack,
              width: _docked ? _barWidth : _botSize,
              height: _docked ? _barHeight : _botSize,
              decoration: BoxDecoration(
                color: _docked ? AppTheme.accent : Colors.transparent,
                borderRadius: BorderRadius.horizontal(
                  left: Radius.circular(_dockLeft ? 0 : 14),
                  right: Radius.circular(_dockLeft ? 14 : 0),
                ),
                boxShadow: _docked ? [BoxShadow(color: AppTheme.accent.withValues(alpha: 0.45), blurRadius: 10)] : null,
              ),
              child: _docked
                  ? const Center(child: Icon(Icons.auto_awesome, size: 11, color: Colors.white))
                  : const AiMascot(state: AiMascotState.idle, size: _botSize),
            ),
          ),
        ),
      ],
    );
  }
}
