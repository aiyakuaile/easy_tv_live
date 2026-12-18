import 'package:material_ui/material_ui.dart';

import '../generated/l10n.dart';
import '../util/app_theme.dart';
import '../util/env_util.dart';

/// 空状态页（无源/无频道等）：猫头鹰图 + 刷新按钮，和新 logo 同风格。
class EmptyPage extends StatelessWidget {
  final GestureTapCallback onRefresh;
  final GestureTapCallback? onEnterSetting;
  const EmptyPage({super.key, required this.onRefresh, this.onEnterSetting});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.center,
        mainAxisAlignment: MainAxisAlignment.center,
        mainAxisSize: MainAxisSize.min,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(24),
            child: Image.asset(
              'assets/images/logo.png',
              width: 96,
              height: 96,
              // 与影视占位同一解码尺寸，全站只缓存一份。
              cacheWidth: 192,
              fit: BoxFit.cover,
              gaplessPlayback: true,
            ),
          ),
          const SizedBox(height: 20),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppTheme.bright),
            onPressed: onRefresh,
            child: Text(
              '      ${EnvUtil.isTV() ? S.current.okRefresh : S.current.refresh}      ',
              style: const TextStyle(color: Colors.white),
            ),
          ),
          if (!EnvUtil.isMobile)
            Padding(
              padding: const EdgeInsets.only(top: 20.0),
              child: TextButton(
                onPressed: onEnterSetting,
                child: const Text('       切换源       ', style: TextStyle(color: Colors.white)),
              ),
            ),
        ],
      ),
    );
  }
}
