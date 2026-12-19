import 'dart:math' as math;

import 'package:easy_tv_live/util/bing_util.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../generated/l10n.dart';
import '../provider/theme_provider.dart';

/// 视频未播放/加载中的背景：复古电视横版占位图铺满 + 压暗，
/// 电视屏幕区域叠代码动态雪花模拟视频加载，加载文案叠在下方。
/// 这里不放转圈：左上角小转圈是请求资源（拉频道列表）的指示，
/// 由页面层叠加，请求完消失；视频起播/缓冲只靠雪花。
/// 用户开了必应背景时仍用必应图（功能项，不换），必应图没回来
/// 之前先垫占位图；必应图没有电视屏幕，不叠雪花。
class VideoHoldBg extends StatelessWidget {
  final String? toastString;

  /// 是否动雪花。抽屉打开时调用方传 false，只剩静态图。
  final bool animateSnow;

  /// 是否跟随必应背景设置。影视播放页复用雪花设计时传 false，
  /// 强制品牌占位图 + 雪花，不被必应图顶掉。
  final bool useBingBg;

  const VideoHoldBg({super.key, required this.toastString, this.animateSnow = true, this.useBingBg = true});

  Widget _content() {
    return Column(
      children: [
        const Spacer(),
        FittedBox(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20.0),
            child: Text(toastString ?? S.current.loading, style: const TextStyle(color: Colors.white, fontSize: 16)),
          ),
        ),
      ],
    );
  }

  Widget _brandBackground() {
    return LayoutBuilder(
      builder: (context, constraints) {
        // 占位图 800x450（吉祥物版），电视屏幕亮区像素 x 415-554、
        // y 183-296（亮度阈值实测，右/下取排他边 555/297）。
        // 归一化坐标按 BoxFit.cover 的缩放与居中裁剪映射到当前尺寸，
        // 雪花层与图中屏幕对齐，任意宽高比不漂移。
        const imageW = 800.0, imageH = 450.0;
        const screen = Rect.fromLTRB(415 / imageW, 183 / imageH, 555 / imageW, 297 / imageH);
        final scale = math.max(constraints.maxWidth / imageW, constraints.maxHeight / imageH);
        final dx = (constraints.maxWidth - imageW * scale) / 2;
        final dy = (constraints.maxHeight - imageH * scale) / 2;
        final rect = Rect.fromLTRB(
          dx + screen.left * imageW * scale,
          dy + screen.top * imageH * scale,
          dx + screen.right * imageW * scale,
          dy + screen.bottom * imageH * scale,
        );
        return Stack(
          fit: StackFit.expand,
          children: [
            Image.asset('assets/images/placeholder_video_loading.webp', cacheWidth: 800, fit: BoxFit.cover, gaplessPlayback: true),
            // 压暗一层，文案在图上可读；雪花在压暗之上保持屏幕亮度。
            const DecoratedBox(decoration: BoxDecoration(color: Color(0x59000000))),
            if (animateSnow)
              Positioned.fromRect(
                rect: rect,
                child: ClipRRect(
                  // 屏幕圆角约 16px（原图坐标），随 cover 缩放。
                  borderRadius: BorderRadius.circular(16 * scale),
                  child: const _TvSnow(),
                ),
              ),
            Padding(padding: const EdgeInsets.only(top: 30, bottom: 30), child: _content()),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!useBingBg) return _brandBackground();
    return Selector<ThemeProvider, bool>(
      selector: (_, provider) => provider.isBingBg,
      builder: (BuildContext context, bool isBingBg, Widget? child) {
        if (isBingBg) {
          return FutureBuilder(
            future: BingUtil.getBingImgUrl(),
            builder: (BuildContext context, AsyncSnapshot<String?> snapshot) {
              if (snapshot.hasData && snapshot.data != null) {
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    DecoratedBox(
                      decoration: BoxDecoration(
                        image: DecorationImage(fit: BoxFit.cover, image: NetworkImage(snapshot.data!)),
                      ),
                    ),
                    Padding(padding: const EdgeInsets.only(top: 30, bottom: 30), child: _content()),
                  ],
                );
              }
              return _brandBackground();
            },
          );
        }
        return _brandBackground();
      },
    );
  }
}

/// 电视雪花：约 12fps 换一帧随机噪点（关键帧式跳帧，不做平滑过渡，
/// 才是老电视无信号雪花的质感）。噪点密度按面积缩放，大屏不稀疏。
class _TvSnow extends StatefulWidget {
  const _TvSnow();

  @override
  State<_TvSnow> createState() => _TvSnowState();
}

class _TvSnowState extends State<_TvSnow> with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(vsync: this, duration: const Duration(seconds: 1))..repeat();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) => CustomPaint(painter: _TvSnowPainter(frame: (_controller.value * 12).floor())),
    );
  }
}

class _TvSnowPainter extends CustomPainter {
  final int frame;

  const _TvSnowPainter({required this.frame});

  @override
  void paint(Canvas canvas, Size size) {
    final glow = Paint()..color = const Color(0xFF6E757D);
    canvas.drawRect(Offset.zero & size, glow);

    final random = math.Random(frame * 7919 + 13);
    final cell = math.max(1.5, size.width / 140);
    final paint = Paint();
    final count = (size.width * size.height / (cell * cell) * 0.28).round();
    for (var i = 0; i < count; i++) {
      final v = random.nextInt(256);
      paint.color = Color.fromARGB(28 + random.nextInt(52), v, v, v);
      canvas.drawRect(Rect.fromLTWH(random.nextDouble() * size.width, random.nextDouble() * size.height, cell, cell), paint);
    }
    // 扫描线：隔行压暗，强化 CRT 感。
    paint.color = const Color(0x0A000000);
    for (var y = 0.0; y < size.height; y += cell * 2) {
      canvas.drawRect(Rect.fromLTWH(0, y, size.width, cell * 0.7), paint);
    }
  }

  @override
  bool shouldRepaint(_TvSnowPainter oldDelegate) => oldDelegate.frame != frame;
}
