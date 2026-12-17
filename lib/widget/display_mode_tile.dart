import 'package:easy_tv_live/provider/theme_provider.dart';
import 'package:easy_tv_live/util/env_util.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

/// 显示模式选择：单包同时支持手机与电视，默认自动识别，
/// 识别不准时可手动切换，切换后立即生效不用重启。
class DisplayModeTile extends StatelessWidget {
  const DisplayModeTile({super.key});

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<ThemeProvider>();
    final detected = EnvUtil.detectedTV ? '电视' : '手机/桌面';
    return ListTile(
      title: const Text('显示模式'),
      subtitle: Text(EnvUtil.isForcedByDefine ? '当前安装包已固定模式' : '自动识别结果：$detected，识别不准可手动切换'),
      leading: const Icon(Icons.tv),
      trailing: DropdownButton<DisplayMode>(
        value: provider.displayMode,
        underline: const SizedBox.shrink(),
        items: DisplayMode.values.map((mode) => DropdownMenuItem(value: mode, child: Text(mode.label))).toList(),
        onChanged: EnvUtil.isForcedByDefine
            ? null
            : (mode) {
                if (mode != null) {
                  context.read<ThemeProvider>().setDisplayMode(mode);
                }
              },
      ),
    );
  }
}
