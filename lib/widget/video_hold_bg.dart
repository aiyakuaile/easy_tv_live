import 'package:easy_tv_live/util/bing_util.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_spinkit/flutter_spinkit.dart';
import 'package:provider/provider.dart';

import '../generated/l10n.dart';
import '../util/app_theme.dart';
import '../provider/theme_provider.dart';

/// 视频未播放/加载中的背景：复古电视横版占位图铺满 + 压暗，
/// 加载文案叠在上面。用户开了必应背景时仍用必应图（功能项，不换），
/// 必应图没回来之前先垫占位图。
class VideoHoldBg extends StatelessWidget {
  final String? toastString;

  const VideoHoldBg({super.key, required this.toastString});

  Widget _brandBackground({required Widget child}) {
    return Stack(
      fit: StackFit.expand,
      children: [
        Image.asset('assets/images/placeholder_video_loading.webp', cacheWidth: 800, fit: BoxFit.cover, gaplessPlayback: true),
        // 压暗一层，加载转圈与文案在图上可读。
        const DecoratedBox(decoration: BoxDecoration(color: Color(0x59000000))),
        child,
      ],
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
