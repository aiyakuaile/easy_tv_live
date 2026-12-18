import 'package:easy_tv_live/setting/reward_page.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('parseRewardText splits donors and notes', () {
    final parsed = parseRewardText('说明一行\n\n张三 50元\nSunkistSu 20元\n匿名(72799) 20.5元\n');
    expect(parsed.notes, ['说明一行']);
    expect(parsed.donors.length, 3);
    expect(parsed.donors.first.name, '张三');
    expect(parsed.donors.first.amount, '50');
    expect(parsed.donors.last.name, '匿名(72799)');
    expect(parsed.donors.last.amount, '20.5');
  });
}
