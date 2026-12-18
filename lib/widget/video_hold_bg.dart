import 'package:easy_tv_live/util/bing_util.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_spinkit/flutter_spinkit.dart';
import 'package:provider/provider.dart';

import '../generated/l10n.dart';
import '../util/app_theme.dart';
import '../provider/theme_provider.dart';

/// 视频未播放/加载中的背景：深色底 + 主题色暖意渐变 + 猫头鹰图，
/// 和新 logo 同风格。用户开了必应背景时仍用必应图（功能项，不换），
/// 必应图没回来之前先垫品牌背景，不再用老星空图。
class VideoHoldBg extends StatelessWidget {
  final String? toastString;

  const VideoHoldBg({super.key, required this.toastString});

  Widget _brandBackground({required Widget child}) {
    return Container(
      decoration: BoxDecoration(
        gradient: RadialGradient(
          center: Alignment.center,
          radius: 1.1,
          colors: [Color.alphaBlend(AppTheme.deep.withValues(alpha: 0.22), const Color(0xFF0B0D10)), const Color(0xFF0B0D10)],
          stops: const [0, 1],
        ),
      ),
      child: Stack(
        children: [
          Center(
            child: LayoutBuilder(
              builder: (context, constraints) {
                // 小播放区按高度缩，别顶到上下加载文案。
                final size = constraints.maxHeight.isFinite ? (constraints.maxHeight * 0.42).clamp(56, 120).toDouble() : 120.0;
                return ClipRRect(
                  borderRadius: BorderRadius.circular(size * 0.24),
                  child: Image.asset(
                    'assets/images/logo.png',
                    width: size,
                    height: size,
                    // 与影视占位同一解码尺寸，全站只缓存一份。
                    cacheWidth: 192,
                    fit: BoxFit.cover,
                    gaplessPlayback: true,
                  ),
                );
              },
            ),
          ),
          child,
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Selector<ThemeProvider, bool>(
      selector: (_, provider) => provider.isBingBg,
      builder: (BuildContext context, bool isBingBg, Widget? child) {
        if (isBingBg) {
          return FutureBuilder(
            future: BingUtil.getBingImgUrl(),
            builder: (BuildContext context, AsyncSnapshot<String?> snapshot) {
              if (snapshot.hasData && snapshot.data != null) {
                return Container(
                  padding: const EdgeInsets.only(top: 30, bottom: 30),
                  decoration: BoxDecoration(
                    image: DecorationImage(fit: BoxFit.cover, image: NetworkImage(snapshot.data!)),
                  ),
                  child: child,
                );
              }
              return _brandBackground(
                child: Padding(padding: const EdgeInsets.only(top: 30, bottom: 30), child: child),
              );
            },
          );
        }
        return _brandBackground(
          child: Padding(padding: const EdgeInsets.only(top: 30, bottom: 30), child: child),
        );
      },
      child: Column(
        children: [
          SpinKitSpinningLines(color: toastString == '' ? Colors.transparent : AppTheme.bright, size: 40),
          const Spacer(),
          FittedBox(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20.0),
              child: Text(toastString ?? S.current.loading, style: const TextStyle(color: Colors.white, fontSize: 16)),
            ),
          ),
        ],
      ),
    );
  }
}
