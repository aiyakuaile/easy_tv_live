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
/// 本文件只做状态映射与主题色适配：身体跟随应用主题色，眼睛白色。
/// 展示尺寸克制，由调用方传入（默认 160），形体只占其中约 82%。
class AiMascot extends StatefulWidget {
  final AiMascotState state;
  final double size;

  const AiMascot({super.key, this.state = AiMascotState.idle, this.size = 160});

  @override
  State<AiMascot> createState() => _AiMascotState();
}

class _AiMascotState extends State<AiMascot> with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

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
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final state = widget.state;
    final bodySize = widget.size * 0.82;
    return SizedBox(
      width: widget.size,
      height: widget.size,
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, child) {
          final t = reduceMotion ? 0.0 : _controller.value * 12;
          // 轻浮动：待机慢浮，聆听/说话轻快，思考/睡觉几乎不动。
          // 表情与眨眼由 GrokBot 内部状态机驱动，这里只叠加整体浮动。
          final lively =
              state == AiMascotState.listening ||
              state == AiMascotState.speaking ||
              state == AiMascotState.happy ||
              state == AiMascotState.surprise;
          final calm = state == AiMascotState.thinking || state == AiMascotState.sleeping;
          final bobAmp = calm ? 1.2 : (lively ? 3.0 : 4.0);
          final bob = math.sin(t * (lively ? 3.2 : 1.8)) * bobAmp * (widget.size / 200);
          return Stack(
            alignment: Alignment.center,
            children: [
              // 地面影子，随浮动缩放。
              Positioned(
                bottom: widget.size * 0.04,
                child: Container(
                  width: bodySize * 0.62 * (1 - bob / 90),
                  height: widget.size * 0.05,
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.28),
                    borderRadius: BorderRadius.all(Radius.elliptical(bodySize * 0.31, widget.size * 0.025)),
                  ),
                ),
              ),
              Transform.translate(offset: Offset(0, bob), child: child),
            ],
          );
        },
        child: GrokBot(
          size: bodySize,
          state: _states[state]!,
          shape: GrokBotShape.blob,
          autoExpression: !reduceMotion,
          autoBlink: !reduceMotion,
          theme: GrokBotThemeData(bodyColor: AppTheme.accent, eyeColor: const Color(0xFFFFFDF7)),
          semanticLabel: 'AI',
        ),
      ),
    );
  }
}
