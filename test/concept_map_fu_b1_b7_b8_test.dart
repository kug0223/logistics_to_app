// [FU B1·B7·B8 · 개념 지도 판정 · 2026-12-07] 앱 사본을 공용 함수로 옮긴 뒤의 동작.
//   B1 ApplicationModel.isWorkingOnDate / isScheduledOnDate · ApplicationFirestore.isLongTermSeatedOnDate 가
//      공유 사례 표(test/fixtures/long_term_day_cases.json — 서버 node 시험과 같은 표)와 같은 답을 낸다.
//   B7 SettledNetSum — 금액 누락을 0 으로 숨기지 않고 건수로 남긴다(net→gross 0).
//   B8 staffingShortageOf — 모르면 null · 종료 0 · 초과 확정에도 음수 없음.
import 'dart:convert';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/models/core/application_model.dart';
import 'package:ALfit/models/core/attendance_model.dart';
import 'package:ALfit/models/core/wage_detail_model.dart';
import 'package:ALfit/models/ui/invite_capacity_state.dart';
import 'package:ALfit/services/firestore_service.dart';
import 'package:ALfit/utils/settled_net_sum.dart';

final _re = RegExp(r'^(\d{4})-(\d{2})-(\d{2})(?:T(\d{2}):(\d{2}))?$');

DateTime _kst(String s) {
  final m = _re.firstMatch(s)!;
  int g(int i) => int.parse(m.group(i) ?? '0');
  return DateTime.utc(g(1), g(2), g(3), g(4), g(5)).subtract(const Duration(hours: 9));
}

ApplicationModel _app(Map<String, dynamic> raw) {
  final data = <String, dynamic>{
    'uid': 'w1', 'businessId': 'b1', 'status': AppStatus.confirmed, 'type': AppType.longTerm,
    'startTime': '09:00', 'endTime': '18:00', 'appliedAt': Timestamp.fromDate(_kst('2026-09-01')),
    'wage': 10000, 'wageType': 'hourly', 'selectedWorkType': '분류',
  };
  raw.forEach((k, v) {
    if (v == null) return;
    if (k == 'workDays') {
      data[k] = List<String>.from(v as List);
    } else if (k == 'extraWorkDates' || k == 'leaveDates') {
      data[k] = (v as List).map((x) => Timestamp.fromDate(_kst(x as String))).toList();
    } else {
      data[k] = Timestamp.fromDate(_kst(v as String));
    }
  });
  return ApplicationModel.fromMap(data, 'lt');
}

AttendanceModel _att(String id, {String wageStatus = 'confirmed', int? finalWage, WageDetailModel? wd}) => AttendanceModel(
      id: id, applicationId: 'app', userId: 'u1', businessId: 'b1', businessName: 'B',
      workDate: DateTime.utc(2026, 9, 1), workType: '사무', status: AttendanceModel.statusPresent,
      createdAt: DateTime.utc(2026, 9, 1), wageStatus: wageStatus, finalWage: finalWage, wageDetail: wd,
    );

void main() {
  group('B1 앱 사본 = 공유 사례 표', () {
    final table = jsonDecode(File('test/fixtures/long_term_day_cases.json').readAsStringSync()) as Map<String, dynamic>;
    final base = table['base'] as Map<String, dynamic>;
    final cases = (table['cases'] as List).cast<Map<String, dynamic>>();
    for (final c in cases) {
      test('${c['id']} → ${c['reason']}', () {
        final app = _app({...base, ...(c['app'] as Map<String, dynamic>)});
        final day = _kst(c['day'] as String);
        final eligible = c['reason'] == 'ELIGIBLE';
        expect(app.isWorkingOnDate(day), eligible, reason: 'isWorkingOnDate');
        expect(ApplicationFirestore.isLongTermSeatedOnDate(app, day), eligible, reason: '근무 명단·달력 marker');
        // 의도적 차이: 달력 표시는 휴무일도 보인다(회색).
        expect(app.isScheduledOnDate(day), eligible || c['reason'] == 'LEAVE', reason: 'isScheduledOnDate');
      });
    }

    test('요일은 KST 달력일로 읽는다 — KST 토 00:30(= UTC 금 15:30)도 토요일 근무', () {
      final app = _app({...base});
      final t = DateTime.utc(2026, 10, 2, 15, 30); // KST 2026-10-03(토) 00:30
      expect(app.isWorkingOnDate(t), isTrue);
      expect(ApplicationFirestore.isLongTermSeatedOnDate(app, t), isTrue);
    });

    test('열린 계약(종료일 없음)·요일 미지정은 근무일이 아니다 · 요일 미지정도 명시 추가근무일은 근무일', () {
      final open = _app({'workDate': '2026-10-01', 'workDays': ['토']});
      expect(ApplicationFirestore.isLongTermSeatedOnDate(open, _kst('2026-10-03')), isFalse, reason: 'NO_END');
      final noDays = _app({'workDate': '2026-10-01', 'workEndDate': '2026-11-30', 'workDays': <String>[],
          'extraWorkDates': ['2026-10-07']});
      expect(ApplicationFirestore.isLongTermSeatedOnDate(noDays, _kst('2026-10-03')), isFalse, reason: 'NON_WORKDAY');
      expect(ApplicationFirestore.isLongTermSeatedOnDate(noDays, _kst('2026-10-07')), isTrue, reason: '명시 추가근무');
    });
  });

  group('B7 SettledNetSum', () {
    final wd = WageDetailModel(wageType: 'hourly', baseWage: 10320, totalAmount: 100000, netWage: 91000);
    test('알려진 실수령 + 옛 finalWage 를 더하고 누락은 건수로 · 확정 전은 세지 않는다', () {
      final s = SettledNetSum.of([
        _att('a', wd: wd),
        _att('b', wageStatus: 'transferred', finalWage: 50000),
        _att('c'), // 확정인데 금액 없음
        _att('d', wageStatus: 'calculated', wd: wd), // 확정 전 — 공개하지 않는다
      ]);
      expect(s.known, wd.effectiveNetWage + 50000);
      expect(s.missing, 1);
      expect(s.isPartial, isTrue);
      expect(s.missingNote, '부분합 · 확인 필요 1건');
    });
    test('누락 없으면 안내 없음 · 빈 목록 0', () {
      expect(SettledNetSum.of([_att('a', wd: wd)]).missingNote, isNull);
      final e = SettledNetSum.of(const []);
      expect((e.known, e.missing), (0, 0));
    });
  });

  group('B8 staffingShortageOf', () {
    int? s(int? confirmed, int req, {bool closed = false}) => staffingShortageOf(
          capacity: inviteCapacityStateOf(canonicalConfirmed: confirmed, requiredCount: req, isClosed: closed),
          requiredCount: req,
          seatedConfirmed: confirmed ?? 0,
        );
    test('모르면 null(정원을 부족으로 말하지 않는다) · 종료 0 · 초과 확정도 0(음수 없음)', () {
      expect(s(null, 3), isNull);
      expect(s(1, 3), 2);
      expect(s(1, 3, closed: true), 0);
      expect(s(4, 3), 0, reason: "'남은 자리 -1명' 금지");
    });
  });
}
