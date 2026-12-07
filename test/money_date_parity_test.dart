// [12-07 PARITY1] 돈·날짜 계산 앱 ↔ 서버 parity — 측정 시험.
//
//   사례표: test/fixtures/money_date_parity.json (생성기 functions/test/support/money_date_parity_gen.js)
//   서버 쪽: functions/test/money_date_parity.test.js 가 같은 파일을 읽는다.
//
//   MDP-G1  출퇴근 반올림   AttendanceRules.fromMap + contractStartAt/EndAt + processCheckin/processCheckout
//   MDP-G4  지급 예정일     PaymentDueDateCalculator.calculate
//   MDP-G3  세전 계산       WageCalculator.calculate
//   MDP-G9s 갱신 제안 유효  RenewalProposalModel.effectiveStatusAt
//   MDP-G9a 갱신 시작일     isLateRenewal · earliestRenewalStart
//
//   일치 사례: 앱 값 == expected(엄격). knownMismatch 사례: 앱 값 == 기록된 app 값(알려진 불일치로 분리 통과).
//   → 새 불일치가 생기거나 알려진 불일치의 값이 바뀌면 실패한다.
//   PARITY_DUMP=<경로> 이면 앱 값을 덤프한다(생성기 병합용).
import 'dart:convert';
import 'dart:io';

import 'package:ALfit/models/core/application_model.dart';
import 'package:ALfit/models/core/business_model.dart';
import 'package:ALfit/models/core/renewal_proposal_model.dart';
import 'package:ALfit/utils/attendance_rounding_helper.dart';
import 'package:ALfit/utils/payment_due_date_calculator.dart';
import 'package:ALfit/utils/renewal_effective_date.dart';
import 'package:ALfit/utils/wage_calculator.dart';
import 'package:flutter_test/flutter_test.dart';

DateTime _ms(int v) => DateTime.fromMillisecondsSinceEpoch(v);

String _ymd(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

Map<String, dynamic> _g1(Map<String, dynamic> c) {
  final rules = AttendanceRules.fromMap(Map<String, dynamic>.from(c['rules'] as Map));
  final wd = _ms(c['workDateMs'] as int);
  final punch = _ms(c['punchMs'] as int);
  if (c['kind'] == 'in') {
    final ref = contractStartAt(wd, c['start'] as String);
    final r = processCheckin(offsetMinutes: punch.difference(ref).inMinutes, referenceAt: ref, rules: rules);
    return {'atMs': r.roundedAt.millisecondsSinceEpoch, 'flag': r.type == RoundingType.late};
  }
  final ref = contractEndAt(wd, c['start'] as String, c['end'] as String);
  final r = processCheckout(offsetMinutes: punch.difference(ref).inMinutes, referenceAt: ref, rules: rules);
  return {'atMs': r.roundedAt.millisecondsSinceEpoch, 'flag': r.type == RoundingType.earlyLeave};
}

Map<String, dynamic> _g4(Map<String, dynamic> c) {
  final r = PaymentDueDateCalculator.calculate(
    payScheduleType: c['type'] as String?,
    payScheduleDay: c['day'] as int?,
    workDate: _ms(c['workDateMs'] as int),
  );
  if (r == null) return {'ymd': null, 'ms': null};
  // 앱 계산기는 UTC 플래그 달력일을 돌려준다 — 서버(UTC 런타임) local 자정과 같은 epoch 여야 한다.
  expect(r.isUtc, isTrue, reason: '${c['id']} UTC 플래그 아님');
  return {'ymd': _ymd(r), 'ms': r.millisecondsSinceEpoch};
}

const _g3Fields = [
  'scheduledMinutes', 'actualMinutes', 'workMinutes', 'overtimeMinutes', 'earlyArrivalMinutes',
  'nightMinutes', 'baseAmount', 'overtimeAmount', 'earlyArrivalAmount', 'nightAmount', 'totalAmount',
  'appliedMinimumWage', 'appliedSupplementWage', 'contractExcessMinutes', 'premiumOvertimeMinutes',
];

Map<String, dynamic> _g3(Map<String, dynamic> c) {
  final i = c['input'] as Map<String, dynamic>;
  final w = WageCalculator.calculate(
    wageType: i['wageType'] as String,
    baseWage: i['baseWage'] as int,
    workDate: DateTime.utc(i['year'] as int, 6, 15),
    scheduledStart: i['scheduledStart'] as String,
    scheduledEnd: i['scheduledEnd'] as String,
    actualStart: i['actualStart'] as String,
    actualEnd: i['actualEnd'] as String,
    breakMinutes: i['breakMinutes'] as int,
    scheduledBreakMinutes: i['scheduledBreakMinutes'] as int,
    nightAllowanceApplied: i['nightAllowanceApplied'] as bool,
    nightIncluded: i['nightIncluded'] as bool,
    additionalAmount: i['additionalAmount'] as int,
    baseHourlyWage: i['baseHourlyWage'] as int?,
  );
  final m = <String, dynamic>{
    'scheduledMinutes': w.scheduledMinutes,
    'actualMinutes': w.actualMinutes,
    'workMinutes': w.workMinutes,
    'overtimeMinutes': w.overtimeMinutes,
    'earlyArrivalMinutes': w.earlyArrivalMinutes,
    'nightMinutes': w.nightMinutes,
    'baseAmount': w.baseAmount,
    'overtimeAmount': w.overtimeAmount,
    'earlyArrivalAmount': w.earlyArrivalAmount,
    'nightAmount': w.nightAmount,
    'totalAmount': w.totalAmount,
    'appliedMinimumWage': w.appliedMinimumWage,
    'appliedSupplementWage': w.appliedSupplementWage,
    'contractExcessMinutes': w.contractExcessMinutes,
    'premiumOvertimeMinutes': w.premiumOvertimeMinutes,
  };
  assert(m.keys.toList().join() == _g3Fields.join());
  return m;
}

Map<String, dynamic> _g9s(Map<String, dynamic> c) {
  final start = _ms(c['effectiveStartMs'] as int);
  final p = RenewalProposalModel(
    id: 'p1',
    businessId: 'b1',
    businessName: '사업장',
    workerUid: 'w1',
    oldApplicationId: 'a1',
    status: c['statusPersisted'] as String,
    effectiveStart: start,
    effectiveEnd: start.add(const Duration(days: 90)),
    workDays: (c['workDays'] as List?)?.cast<String>(),
    startTime: c['startTime'] as String?,
  );
  return {'status': p.effectiveStatusAt(_ms(c['nowMs'] as int))};
}

Map<String, dynamic> _g9a(Map<String, dynamic> c) {
  final end = _ms(c['endMs'] as int);
  final viaResign = c['via'] == 'actualResignDate';
  final app = ApplicationModel(
    id: 'app1',
    businessId: 'biz1',
    businessName: '사업장',
    toTitle: '장기',
    workDate: end.subtract(const Duration(days: 92)),
    // 퇴사일 경로: 계약 종료는 더 뒤 · 퇴사일이 실제 끝(서버 actualResignDate ?? workEndDate 와 같은 출처)
    workEndDate: viaResign ? end.add(const Duration(days: 30)) : end,
    actualResignDate: viaResign ? end : null,
    workDays: const ['월', '화', '수', '목', '금'],
    startTime: '09:00',
    endTime: '18:00',
    uid: 'w1',
    selectedWorkType: '사무',
    wage: 12000,
    wageType: 'hourly',
    status: AppStatus.confirmed,
    appliedAt: end.subtract(const Duration(days: 100)),
  );
  final today = _ms(c['nowMs'] as int);
  final earliest = earliestRenewalStart(app, today);
  // 기본 제안 시작일은 최소 시작일과 같아야 한다(같은 출처).
  expect(defaultRenewalPeriod(app, today).start, earliest, reason: '${c['id']} 기본 시작일 ≠ 최소 시작일');
  return {'late': isLateRenewal(app, today), 'earliest': _ymd(earliest)};
}

void main() {
  final doc = jsonDecode(File('test/fixtures/money_date_parity.json').readAsStringSync()) as Map<String, dynamic>;
  final dump = <String, Map<String, dynamic>>{};

  void run(String sec, Map<String, dynamic> Function(Map<String, dynamic>) f, int minCases) {
    final cases = (doc[sec] as List).cast<Map<String, dynamic>>();
    expect(cases.length, greaterThanOrEqualTo(minCases), reason: '$sec 사례 수');
    final fails = <String>[];
    var known = 0;
    dump[sec] = {};
    for (final c in cases) {
      final got = f(c);
      dump[sec]![c['id'] as String] = got;
      final km = c['knownMismatch'];
      final want = km != null ? c['app'] : c['expected'];
      if (km != null) known++;
      if (jsonEncode(got) != jsonEncode(want) && !_deepEq(got, want)) {
        fails.add('${c['id']}${km != null ? ' [알려진 $km · 앱 값 변함]' : ''}: 앱=${jsonEncode(got)} 기대=${jsonEncode(want)}');
      }
    }
    // ignore: avoid_print
    print('MDP $sec: ${cases.length}건 · 알려진 불일치 $known · 실패 ${fails.length}');
    expect(fails, isEmpty, reason: fails.take(15).join('\n'));
  }

  tearDownAll(() {
    final p = Platform.environment['PARITY_DUMP'];
    if (p != null && p.isNotEmpty) File(p).writeAsStringSync(jsonEncode(dump));
  });

  test('MDP-G1 출퇴근 반올림 앱 == 사례표', () => run('g1', _g1, 1000));
  test('MDP-G4 지급 예정일 앱 == 사례표', () => run('g4', _g4, 300));
  test('MDP-G3 세전 계산 앱 == 사례표', () => run('g3', _g3, 400));
  test('MDP-G9s 갱신 제안 유효 상태 앱 == 사례표', () => run('g9s', _g9s, 300));
  test('MDP-G9a 갱신 시작일·만료 판정 앱 == 사례표', () => run('g9a', _g9a, 100));
}

bool _deepEq(dynamic a, dynamic b) {
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final k in a.keys) {
      if (!b.containsKey(k) || !_deepEq(a[k], b[k])) return false;
    }
    return true;
  }
  if (a is num && b is num) return a == b;
  return a == b;
}

