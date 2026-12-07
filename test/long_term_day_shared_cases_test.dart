// [B1 · 개념 지도 판정 §2 · 2026-12-07] 공유 사례 표 parity — 앱 LongTermDay.verdict ↔ 서버 longTermEligibleOnDay.
//   같은 표(test/fixtures/long_term_day_cases.json)를 functions/test/b1_long_term_workdays.test.js 가 서버 판정·홈/Queue 펼치기로 읽는다.
import 'dart:convert';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/models/core/application_model.dart';
import 'package:ALfit/models/core/long_term_day.dart';

final _re = RegExp(r'^(\d{4})-(\d{2})-(\d{2})(?:T(\d{2}):(\d{2}))?$');

/// KST 벽시계 문자열 → instant.
DateTime kstOf(String s) {
  final m = _re.firstMatch(s)!;
  int g(int i) => int.parse(m.group(i) ?? '0');
  return DateTime.utc(g(1), g(2), g(3), g(4), g(5)).subtract(const Duration(hours: 9));
}

const _reasonCode = {
  LongTermDayReason.eligible: 'ELIGIBLE',
  LongTermDayReason.beforeStart: 'BEFORE_START',
  LongTermDayReason.afterResign: 'AFTER_RESIGN',
  LongTermDayReason.afterEnd: 'AFTER_END',
  LongTermDayReason.noEnd: 'NO_END',
  LongTermDayReason.leave: 'LEAVE',
  LongTermDayReason.nonWorkday: 'NON_WORKDAY',
};

void main() {
  final table = jsonDecode(File('test/fixtures/long_term_day_cases.json').readAsStringSync()) as Map<String, dynamic>;
  final base = table['base'] as Map<String, dynamic>;
  final cases = (table['cases'] as List).cast<Map<String, dynamic>>();

  test('사례 표가 비어 있지 않고 이유 코드가 서버 이름과 같다', () {
    expect(cases.length, greaterThanOrEqualTo(20));
    expect(_reasonCode.values.toSet(), {'ELIGIBLE', 'BEFORE_START', 'AFTER_RESIGN', 'AFTER_END', 'NO_END', 'LEAVE', 'NON_WORKDAY'});
  });

  for (final c in cases) {
    test('${c['id']}', () {
      final raw = {...base, ...(c['app'] as Map<String, dynamic>)};
      final data = <String, dynamic>{
        'uid': 'w1', 'businessId': 'b1', 'status': AppStatus.confirmed, 'type': AppType.longTerm,
        'startTime': '09:00', 'endTime': '18:00', 'appliedAt': Timestamp.fromDate(kstOf('2026-09-01')),
        'wage': 10000, 'wageType': 'hourly', 'selectedWorkType': '분류',
      };
      raw.forEach((k, v) {
        if (v == null) return;
        if (k == 'workDays') {
          data[k] = List<String>.from(v as List);
        } else if (k == 'extraWorkDates' || k == 'leaveDates') {
          data[k] = (v as List).map((x) => Timestamp.fromDate(kstOf(x as String))).toList();
        } else {
          data[k] = Timestamp.fromDate(kstOf(v as String));
        }
      });
      final app = ApplicationModel.fromMap(data, 'lt');
      expect(_reasonCode[LongTermDay.verdict(app, kstOf(c['day'] as String))], c['reason']);
    });
  }
}
