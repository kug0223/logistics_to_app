// [COPY-3 · DEVICE5_COPY_decision_1 §4-3] 지급 주기 묶음 이름 = 월 지급/주 지급/일 지급 · 한 곳.
import 'dart:io';

import 'package:ALfit/presentation/pay_schedule_group_text.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('PSG-1 필터 키·원 값 → 묶음 이름', () {
    expect(PayScheduleGroupText.of('monthly'), '월 지급');
    expect(PayScheduleGroupText.of('weekly'), '주 지급');
    expect(PayScheduleGroupText.of('daily'), '일 지급');
    expect(PayScheduleGroupText.of('same_day'), '일 지급');
    expect(PayScheduleGroupText.of('next_day'), '일 지급');
    expect(PayScheduleGroupText.of(null), isNull);
    expect(PayScheduleGroupText.of('hourly'), isNull);
  });

  test('PSG-2 급여 대시보드에 지급 주기 묶음을 임금 형태 말(월급/주급/일급)로 쓰는 사본 없음', () {
    final dir = Directory('lib/screens/business_admin/payroll');
    final hits = <String>[];
    for (final f in dir.listSync().whereType<File>()) {
      final name = f.uri.pathSegments.last;
      if (!name.startsWith('payroll_payment_dashboard')) continue;
      final lines = f.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final l = lines[i].trimLeft();
        if (l.startsWith('//')) continue;
        if (RegExp(r"'(월급|주급|일급)'").hasMatch(l)) hits.add('$name:${i + 1}');
      }
    }
    expect(hits, isEmpty, reason: 'PayScheduleGroupText 사용');
  });
}
