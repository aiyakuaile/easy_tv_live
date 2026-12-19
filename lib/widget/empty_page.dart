import 'package:material_ui/material_ui.dart';

import '../generated/l10n.dart';
import '../util/app_theme.dart';
import '../util/env_util.dart';
import 'app_focusable.dart';

/// 空状态页（无源/无频道等）：月夜电视占位图 + 刷新按钮。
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
              'assets/images/placeholder_empty.webp',
              width: 180,
              height: 180,
              cacheWidth: 480,
              fit: BoxFit.cover,
              gaplessPlayback: true,
            ),
          ),
          const SizedBox(height: 20),
          TvFocusEffect(
            focusRadius: 999,
            autofocus: EnvUtil.isTV(),
            onSelect: onRefresh,
            child: ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: AppTheme.bright),
              onPressed: onRefresh,
              child: Text(
                '      ${EnvUtil.isTV() ? S.current.okRefresh : S.current.refresh}      ',
                style: const TextStyle(color: Colors.white),
              ),
            ),
          ),
          if (!EnvUtil.isMobile)
            Padding(
              padding: const EdgeInsets.only(top: 20.0),
              child: TvFocusEffect(
                focusRadius: 999,
                onSelect: onEnterSetting,
                child: TextButton(
                  onPressed: onEnterSetting,
                  child: Text('       ${S.current.vodSwitchSource}       ', style: const TextStyle(color: Colors.white)),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
