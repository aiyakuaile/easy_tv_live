import 'package:easy_tv_live/util/app_version.dart';
import 'package:easy_tv_live/util/check_version_util.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  tearDown(AppVersion.debugReset);

  test('未初始化时版本为空，不展示假版本', () {
    AppVersion.debugReset();
    expect(AppVersion.version, '');
    expect(AppVersion.display, '');
    expect(AppVersion.fullDisplay, '');
  });

  test('真实 versionName/versionCode 展示与检测比较共用', () {
    AppVersion.debugSet(version: '3.1.2', buildNumber: '20270101');
    expect(AppVersion.version, '3.1.2');
    expect(AppVersion.buildNumber, '20270101');
    expect(AppVersion.display, 'v3.1.2');
    expect(AppVersion.fullDisplay, 'v3.1.2+20270101');
    expect(CheckVersionUtil.version, '3.1.2');
    expect(CheckVersionUtil.compareVersion('3.1.3', CheckVersionUtil.version), greaterThan(0));
    expect(CheckVersionUtil.compareVersion('3.1.2', CheckVersionUtil.version), 0);
  });
}
