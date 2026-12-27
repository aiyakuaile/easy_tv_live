import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../util/app_theme.dart';
import 'grokbot/grokbot_widget.dart';

/// AI 小助手的状态，驱动吉祥物形态。
enum AiMascotState { idle, listening, thinking, speaking, happy, confused, sleeping, surprise }

/// AI 吉祥物：极简色块形体 + 双眼表情，代码绘制动画（无图片资源）。
///
/// 形体/表情/状态动画来自开源实现 nasawz/GrokBot（grokbot_widget，
/// BSD-3-Clause，源码 vendored 于 `lib/ai/grokbot/`，协议全文见
/// `lib/ai/grokbot/LICENSE`，Copyright (c) 2026, nasawz）。
/// 本文件做状态映射、主题色适配与形体动画：呼吸挤压、倾斜摇摆、
/// 弹跳、声波圈、思考轨道点、开心星光、睡觉 Zzz、困惑问号，
/// 状态切换时弹性 pop 一下。身体跟随应用主题色，眼睛白色。
/// 展示尺寸克制，由调用方传入（默认 160），形体只占其中约 82%。
class AiMascot extends StatefulWidget {
  final AiMascotState state;
  final double size;

  const AiMascot({super.key, this.state = AiMascotState.idle, this.size = 160});

  @override
  State<AiMascot> createState() => _AiMascotState();
}

class _AiMascotState extends State<AiMascot> with TickerProviderStateMixin {
  late final AnimationController _controller;

  /// 状态切换的弹性 pop（0→1，450ms）。
  late final AnimationController _pop;

  /// 本应用状态 → GrokBot 状态（表情池 + 眨眼/换表情节奏）。
  /// speaking 无同名状态，用 playful 的活泼表情池模拟说话神态。
  static const _states = {
    AiMascotState.idle: GrokBotState.idle,
    AiMascotState.listening: GrokBotState.listening,
    AiMascotState.thinking: GrokBotState.thinking,
    AiMascotState.speaking: GrokBotState.playful,
    AiMascotState.happy: GrokBotState.happy,
    AiMascotState.confused: GrokBotState.confused,
    AiMascotState.sleeping: GrokBotState.sleeping,
    AiMascotState.surprise: GrokBotState.surprised,
  };

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: const Duration(seconds: 12))..repeat();
    _pop = AnimationController(vsync: this, duration: const Duration(milliseconds: 450), value: 1);
  }

  @override
  void didUpdateWidget(AiMascot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.state != widget.state) {
      _pop.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    _pop.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final state = widget.state;
    final size = widget.size;
    final bodySize = size * 0.82;
    final accent = AppTheme.accent;
    return SizedBox(
      width: size,
      height: size,
      child: AnimatedBuilder(
        animation: Listenable.merge([_controller, _pop]),
        builder: (context, child) {
          final t = reduceMotion ? 0.0 : _controller.value * 12;
          final m = _motion(state, t, size);
          // 切换 pop：先缩后弹过头再落回（elasticOut 的简化正弦衰减）。
          final popScale = reduceMotion ? 1.0 : 1 + math.sin(_pop.value * math.pi * 2.2) * 0.07 * (1 - _pop.value);
          return Stack(
            alignment: Alignment.center,
            clipBehavior: Clip.none,
            children: [
              // 地面影子，随浮动缩放。
              Positioned(
                bottom: size * 0.04,
                child: Container(
                  width: bodySize * 0.62 * (1 + m.bob / (size * 0.9)),
                  height: size * 0.05,
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.28),
                    borderRadius: BorderRadius.all(Radius.elliptical(bodySize * 0.31, size * 0.025)),
                  ),
                ),
              ),
              if (!reduceMotion) ..._behind(state, t, size, accent),
              Transform(
                alignment: Alignment.center,
                transform: Matrix4.identity()
                  ..translateByDouble(0, m.bob, 0, 1)
                  ..rotateZ(m.tilt)
                  ..scaleByDouble(m.scaleX * popScale, m.scaleY * popScale, 1, 1),
                child: child,
              ),
              if (!reduceMotion) ..._front(state, t, size, accent),
            ],
          );
        },
        child: GrokBot(
          size: bodySize,
          state: _states[state]!,
          shape: GrokBotShape.blob,
          autoExpression: !reduceMotion,
          autoBlink: !reduceMotion,
          theme: GrokBotThemeData(bodyColor: accent, eyeColor: const Color(0xFFFFFDF7)),
          semanticLabel: 'AI',
        ),
      ),
    );
  }

  /// 每状态的形体运动：浮动 bob、倾斜 tilt、呼吸/挤压 scaleX/scaleY。
  ({double bob, double tilt, double scaleX, double scaleY}) _motion(AiMascotState state, double t, double size) {
    final u = size / 200; // 幅度随展示尺寸缩放
    return switch (state) {
      // 待机：慢呼吸 + 左右轻晃，像在发呆哼歌。
      AiMascotState.idle => (
        bob: math.sin(t * 1.9) * 4 * u,
        tilt: math.sin(t * 0.95) * 0.035,
        scaleX: 1 + math.sin(t * 1.9) * 0.018,
        scaleY: 1 - math.sin(t * 1.9) * 0.014,
      ),
      // 聆听：探身凑近（整体放大）+ 快速小点头，竖起耳朵听。
      AiMascotState.listening => (
        bob: math.sin(t * 3.4) * 2.6 * u,
        tilt: math.sin(t * 1.7) * 0.045,
        scaleX: 1.045 + math.sin(t * 3.4) * 0.012,
        scaleY: 1.045 - math.sin(t * 3.4) * 0.01,
      ),
      // 思考：歪头慢摇，几乎不浮动，专注。
      AiMascotState.thinking => (
        bob: math.sin(t * 1.4) * 1.4 * u,
        tilt: 0.06 + math.sin(t * 1.1) * 0.055,
        scaleX: 0.985 + math.sin(t * 1.4) * 0.01,
        scaleY: 0.985 - math.sin(t * 1.4) * 0.008,
      ),
      // 说话：随语调挤压弹跳，左右小摆。
      AiMascotState.speaking => (
        bob: -math.sin(t * 7.5).abs() * 3.4 * u,
        tilt: math.sin(t * 3.75) * 0.04,
        scaleX: 1 + math.sin(t * 7.5) * 0.04,
        scaleY: 1 - math.sin(t * 7.5) * 0.045,
      ),
      // 开心：蹦跳，落地压扁、起跳拉长。
      AiMascotState.happy => (
        bob: -math.sin(t * 4.6).abs() * 11 * u,
        tilt: math.sin(t * 2.3) * 0.06,
        scaleX: 1 + math.cos(t * 9.2) * 0.035,
        scaleY: 1 - math.cos(t * 9.2) * 0.04,
      ),
      // 困惑：快速左右晃头。
      AiMascotState.confused => (
        bob: math.sin(t * 2.6) * 2 * u,
        tilt: math.sin(t * 5.2) * 0.075,
        scaleX: 1 + math.sin(t * 2.6) * 0.012,
        scaleY: 1 - math.sin(t * 2.6) * 0.01,
      ),
      // 睡觉：深呼吸慢胀缩，头垂向一边。
      AiMascotState.sleeping => (
        bob: math.sin(t * 1.15) * 1.6 * u,
        tilt: 0.09 + math.sin(t * 0.58) * 0.02,
        scaleX: 1 + math.sin(t * 1.15) * 0.03,
        scaleY: 1 - math.sin(t * 1.15) * 0.024,
      ),
      // 惊喜：持续小弹 + 摆头。
      AiMascotState.surprise => (
        bob: -math.sin(t * 5.6).abs() * 6 * u,
        tilt: math.sin(t * 2.8) * 0.05,
        scaleX: 1.03 + math.sin(t * 5.6) * 0.03,
        scaleY: 1.03 - math.sin(t * 5.6) * 0.035,
      ),
    };
  }

  /// 身体后面的点缀：声波圈（聆听/说话/惊喜）、思考轨道点。
  List<Widget> _behind(AiMascotState state, double t, double size, Color accent) {
    switch (state) {
      case AiMascotState.listening:
        return _rings(t, size, accent, period: 1.7, count: 2, alpha: 0.4);
      case AiMascotState.speaking:
        return _rings(t, size, accent, period: 1.15, count: 2, alpha: 0.3);
      case AiMascotState.surprise:
        return _rings(t, size, accent, period: 0.9, count: 3, alpha: 0.45);
      case AiMascotState.thinking:
        // 三颗小点绕头顶轨道转，像脑子里在转圈想。
        return [
          for (var i = 0; i < 3; i++)
            Builder(
              builder: (_) {
                final a = t * 2.1 + i * math.pi * 2 / 3;
                final r = size * 0.44;
                final d = size * (0.045 + 0.02 * (0.5 + 0.5 * math.sin(a * 2)));
                return Transform.translate(
                  offset: Offset(math.cos(a) * r, math.sin(a) * r * 0.82 - size * 0.06),
                  child: Container(
                    width: d,
                    height: d,
                    decoration: BoxDecoration(color: accent.withValues(alpha: 0.75), shape: BoxShape.circle),
                  ),
                );
              },
            ),
        ];
      default:
        return const [];
    }
  }

  /// 身体前面的点缀：开心星光、睡觉 Zzz、困惑问号。
  List<Widget> _front(AiMascotState state, double t, double size, Color accent) {
    switch (state) {
      case AiMascotState.happy:
      case AiMascotState.surprise:
        // 四颗星光在四周明暗闪烁、微微上下飘。
        const spots = [(-0.42, -0.34), (0.44, -0.28), (-0.46, 0.16), (0.42, 0.22)];
        return [
          for (var i = 0; i < spots.length; i++)
            Builder(
              builder: (_) {
                final tw = 0.5 + 0.5 * math.sin(t * 4.4 + i * 1.7);
                final d = size * (0.05 + 0.055 * tw);
                return Transform.translate(
                  offset: Offset(spots[i].$1 * size, spots[i].$2 * size + math.sin(t * 2.2 + i) * size * 0.02),
                  child: Icon(
                    Icons.auto_awesome,
                    size: d,
                    color: Color.lerp(accent, Colors.white, 0.45)!.withValues(alpha: 0.35 + 0.6 * tw),
                  ),
                );
              },
            ),
        ];
      case AiMascotState.sleeping:
        // Zzz 依次升起变大淡出。
        return [
          for (var i = 0; i < 3; i++)
            Builder(
              builder: (_) {
                final p = ((t / 3.2) + i / 3) % 1.0;
                return Transform.translate(
                  offset: Offset(size * (0.3 + p * 0.14), -size * (0.3 + p * 0.3)),
                  child: Opacity(
                    opacity: (1 - p) * 0.85,
                    child: Text(
                      'Z',
                      style: TextStyle(
                        fontSize: size * (0.11 + p * 0.09),
                        fontWeight: FontWeight.w800,
                        color: Color.lerp(accent, Colors.white, 0.5),
                      ),
                    ),
                  ),
                );
              },
            ),
        ];
      case AiMascotState.confused:
        // 头顶问号上下跳、左右晃。
        return [
          Transform.translate(
            offset: Offset(size * 0.34, -size * 0.42 + math.sin(t * 3.6).abs() * -size * 0.05),
            child: Transform.rotate(
              angle: math.sin(t * 3.6) * 0.18,
              child: Text(
                '?',
                style: TextStyle(fontSize: size * 0.24, fontWeight: FontWeight.w900, color: Color.lerp(accent, Colors.white, 0.35)),
              ),
            ),
          ),
        ];
      default:
        return const [];
    }
  }

  /// 扩散声波圈：从身体边缘向外扩、变淡。
  List<Widget> _rings(double t, double size, Color accent, {required double period, required int count, required double alpha}) {
    return [
      for (var i = 0; i < count; i++)
        Builder(
          builder: (_) {
            final p = ((t / period) + i / count) % 1.0;
            final d = size * (0.84 + p * 0.34);
            return Container(
              width: d,
              height: d,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(
                  color: accent.withValues(alpha: alpha * (1 - p)),
                  width: math.max(1.5, size * 0.014),
                ),
              ),
            );
          },
        ),
    ];
  }
}
