// [12-06 R3 · 판정 CORE_FLOW_WAGE_final_audit_1 §4.1] 근무일 = KST 근무 시작일 · 충돌 = 날짜가 붙은 실제 구간 — 앱 **행동** 시험.
//   서버 짝: functions/test/r3_adjacent_overlap.test.js (같은 표본) · 시각 식 골든: test/time_overlap_parity_guard_test.dart
//
//   R3A-1 지원 판정기(단기 후보): 전날 야간 약속 ↔ 오늘 새벽 = 충돌 · 같은 날 새벽 = 충돌 아님 · 이틀 = 아님
//   R3A-2 지원 판정기(단기 후보 ↔ 장기 약속): 전날 휴무면 아님 · 전날 추가근무면 충돌
//   R3A-3 지원 판정기(장기 후보): 단기·장기 약속과 인접일 충돌 · 충돌일은 후보 쪽 날짜
//   R3A-4 일정 충돌 서비스(지원 창 업무 목록): 전날 야간 약속이 오늘 새벽 업무를 막는다 · 같은 날 새벽 업무는 막지 않는다
import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/models/core/application_model.dart';
import 'package:ALfit/models/core/work_detail_model.dart';
import 'package:ALfit/services/schedule_conflict_service.dart';
import 'package:ALfit/widgets/dialogs/apply/commitment_conflict.dart';

/// 2026-12 KST 자정 instant(저장 규약: UTC 로는 전날 15:00).
DateTime kst(int day) => DateTime.utc(2026, 12, day).subtract(const Duration(hours: 9));

ApplicationModel _c({
  int day = 10,
  String start = '22:00',
  String end = '06:00',
  List<String>? workDays,
  int? endDay,
  List<DateTime>? leaveDates,
  List<DateTime>? extraWorkDates,
}) =>
    ApplicationModel(
      id: 'c_$day$start',
      uid: 'w1',
      toId: 'toOther',
      slotId: 'slotX',
      businessId: 'bizOther',
      businessName: '다른 사업장',
      toTitle: '다른 공고',
      selectedWorkType: '홀서빙',
      wdId: 'wdOther',
      startTime: start,
      endTime: end,
      wage: 12000,
      wageType: 'hourly',
      status: AppStatus.confirmed,
      applicationType: workDays == null ? null : 'long_term',
      workDays: workDays,
      workDate: kst(day),
      workEndDate: endDay == null ? null : kst(endDay),
      appliedAt: DateTime(2026, 11, 20),
      leaveDates: leaveDates,
      extraWorkDates: extraWorkDates,
    );

bool _short(List<ApplicationModel> cs, int day, String s, String e) => CommitmentConflictResolver.forShortTerm(
      commitments: cs,
      workDate: kst(day),
      startTime: s,
      endTime: e,
    ).blocksNewApplication;

CommitmentConflictDecision _long(List<ApplicationModel> cs, List<String> days, String s, String e,
        {int from = 1, int to = 31}) =>
    CommitmentConflictResolver.forLongTerm(
      commitments: cs,
      startDate: kst(from),
      endDate: kst(to),
      workDays: days,
      startTime: s,
      endTime: e,
    );

WorkDetailModel _work(String s, String e) => WorkDetailModel(
      wdId: 'wdCand',
      workType: '홀서빙',
      workTypeIcon: 'box',
      workTypeColor: '#000000',
      workTypeBackgroundColor: '#FFFFFF',
      wage: 12000,
      wageType: 'hourly',
      requiredCount: 5,
      startTime: s,
      endTime: e,
    );

void main() {
  test('R3A-1 단기 후보 ↔ 단기 약속', () {
    final night = _c(day: 10); // 10일 22:00 ~ 11일 06:00
    expect(_short([night], 11, '01:00', '03:00'), isTrue, reason: '다음 날 새벽');
    expect(_short([night], 10, '01:00', '03:00'), isFalse, reason: '같은 날 새벽은 그 야간 전');
    expect(_short([night], 12, '01:00', '03:00'), isFalse, reason: '이틀 뒤');
    expect(_short([night], 11, '06:00', '09:00'), isFalse, reason: '끝 = 시작');
    expect(_short([_c(day: 11, start: '01:00', end: '03:00')], 10, '22:00', '06:00'), isTrue, reason: '내가 전날 야간');
    expect(_short([_c(day: 10, start: '06:00', end: '22:01')], 10, '22:00', '06:00'), isTrue, reason: '같은 날 1분 겹침');
  });

  test('R3A-2 단기 후보 ↔ 장기 약속(휴무·추가근무)', () {
    // 12/10 = 목.
    expect(_short([_c(day: 1, endDay: 31, workDays: const ['목'])], 11, '01:00', '03:00'), isTrue);
    expect(_short([_c(day: 1, endDay: 31, workDays: const ['목'], leaveDates: [kst(10)])], 11, '01:00', '03:00'), isFalse,
        reason: '전날 휴무');
    expect(_short([_c(day: 1, endDay: 31, workDays: const ['목'], extraWorkDates: [kst(11)])], 12, '01:00', '03:00'), isTrue,
        reason: '전날(금) 추가근무 야간');
  });

  test('R3A-3 장기 후보', () {
    // 후보 매주 금 01:00~03:00 ↔ 단기 약속 10일(목) 야간 → 11일(금) 충돌, 충돌일 = 후보 날짜 11일
    final d1 = _long([_c(day: 10)], const ['금'], '01:00', '03:00');
    expect(d1.blocksNewApplication, isTrue);
    expect(_long([_c(day: 10)], const ['목'], '01:00', '03:00').blocksNewApplication, isFalse);
    // 장기 ↔ 장기: 약속 매주 목 야간 ↔ 후보 매주 금 새벽
    final lt = _c(day: 1, endDay: 31, workDays: const ['목']);
    final d2 = _long([lt], const ['금'], '01:00', '03:00');
    expect(d2.blocksNewApplication, isTrue);
    expect(d2.conflictDate, DateTime.utc(2026, 12, 4), reason: '첫 금요일(후보 쪽 날짜)');
    expect(_long([lt], const ['목'], '01:00', '03:00').blocksNewApplication, isFalse, reason: '같은 요일 새벽');
    expect(_long([lt], const ['토'], '01:00', '03:00').blocksNewApplication, isFalse);
    // 후보 야간 ↔ 약속 다음 날 새벽
    expect(_long([_c(day: 1, endDay: 31, start: '01:00', end: '03:00', workDays: const ['금'])], const ['목'], '22:00', '06:00')
        .blocksNewApplication, isTrue);
  });

  test('R3A-4 일정 충돌 서비스 — 전날 야간 약속', () async {
    final svc = ScheduleConflictService(commitmentsSource: () async => [_c(day: 10)]);
    final early = _work('01:00', '03:00');
    final day = _work('10:00', '14:00');
    final r11 = await svc.checkConflictsForWorkDetails(workDate: kst(11), workDetails: [early, day]);
    expect(r11[early.id]!.level, ConflictLevel.blocked, reason: '11일 새벽 ↔ 10일 야간');
    expect(r11[day.id]!.level, ConflictLevel.ok);
    final r10 = await svc.checkConflictsForWorkDetails(workDate: kst(10), workDetails: [early]);
    expect(r10[early.id]!.level, isNot(ConflictLevel.blocked), reason: '같은 날 새벽은 그 야간 전');
    final r12 = await svc.checkConflictsForWorkDetails(workDate: kst(12), workDetails: [early]);
    expect(r12[early.id]!.level, ConflictLevel.ok, reason: '이틀 뒤');
  });
}
