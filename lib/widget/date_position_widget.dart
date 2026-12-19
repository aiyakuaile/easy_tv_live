import 'package:material_ui/material_ui.dart';

import '../util/date_util.dart';
import 'live_glass.dart';

class DatePositionWidget extends StatelessWidget {
  /// 非 TV 横屏直播的毛玻璃胶囊样式；TV 保持原大号日期卡。
  final bool glass;
  const DatePositionWidget({super.key, this.glass = false});

  @override
  Widget build(BuildContext context) {
    if (glass) {
      final now = DateTime.now();
      final languageCode = Localizations.localeOf(context).languageCode;
      final dateText = languageCode == 'zh' ? DateUtil.formatDate(now, format: 'M月d日') : DateUtil.formatDate(now, format: 'MM/dd');
      return Positioned(
        top: 28,
        right: 28,
        child: IgnorePointer(
          child: LiveGlassPanel(
            radius: 24,
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  DateUtil.formatDate(now, format: 'HH:mm'),
                  style: const TextStyle(color: Colors.white, fontSize: 28, fontWeight: FontWeight.w700, height: 1.1),
                ),
                const SizedBox(width: 14),
                Container(width: 1, height: 34, color: Colors.white.withValues(alpha: 0.14)),
                const SizedBox(width: 14),
                Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(dateText, style: const TextStyle(color: Colors.white, fontSize: 13, height: 1.25)),
                    Text(
                      DateUtil.getWeekday(now, languageCode: languageCode),
                      style: TextStyle(color: Colors.white.withValues(alpha: 0.55), fontSize: 12, height: 1.25),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
    }
    return Positioned(
      top: 10,
      right: 10,
      child: IgnorePointer(
        child: Card(
          color: Colors.black12,
          child: Padding(
            padding: const EdgeInsets.all(12.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(DateUtil.formatDate(DateTime.now(), format: 'HH:mm'), style: const TextStyle(fontSize: 50)),
                Text(DateUtil.formatDate(DateTime.now(), format: 'yyyy/MM/dd'), style: const TextStyle(fontSize: 20)),
                Text(
                  DateUtil.getWeekday(DateTime.now(), languageCode: Localizations.localeOf(context).languageCode),
                  style: const TextStyle(fontSize: 20),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
