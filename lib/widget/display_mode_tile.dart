import 'package:easy_tv_live/provider/theme_provider.dart';
import 'package:easy_tv_live/util/env_util.dart';
import 'package:easy_tv_live/widget/focus_button.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

/// 显示模式选择：单包同时支持手机与电视，默认自动识别，
/// 识别不准时可手动切换，切换后立即生效不用重启。
/// 用胶囊按钮而不是下拉框：遥控和触摸都能直接选，
/// 手机误切到电视模式后也能切回来。
class DisplayModeTile extends StatelessWidget {
  const DisplayModeTile({super.key});

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<ThemeProvider>();
    final detected = EnvUtil.detectedTV ? '电视' : '手机/桌面';
    return ListTile(
      title: const Text('显示模式'),
      subtitle: Text(
        EnvUtil.isForcedByDefine
            ? '当前安装包已固定模式'
            : '自动识别结果：$detected${EnvUtil.detectedInfo.isEmpty ? '' : '（${EnvUtil.detectedInfo}）'}，识别不准可手动切换',
      ),
      leading: const Icon(Icons.tv),
      trailing: EnvUtil.isForcedByDefine
          ? null
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final mode in DisplayMode.values) ...[
                  FocusButton(
                    title: mode.label,
                    selected: provider.displayMode == mode,
                    fontSize: 13,
                    onTap: () => context.read<ThemeProvider>().setDisplayMode(mode),
                  ),
                  const SizedBox(width: 8),
                ],
              ],
            ),
    );
  }
}
