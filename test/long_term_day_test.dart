// [B1 · P3 2026-12-07] LongTermDay.verdict — 서버 정본 commitment_dates.longTermEligibleOnDay 와 같은 사례 표.
//
//   사례는 functions/test/commitment_dates.test.js 의 근무일 판정 사례(T1–T8b · T16–T18b · OE1 · BD1 · O1–O11 · O-PRE · O-KST)를
//   같은 입력·같은 기대값으로 옮겼다(서버는 읽기만 했다). 겹침용 열린 구간(OE2/OE3/OE4 longTermCommitmentOnDay)은 이 함수의
//   범위가 아니다 — 근무일 판정은 종료를 모르면 NO_END 다.
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/models/core/application_model.dart';
import 'package:ALfit/models/core/long_term_day.dart';

/// KST 자정 시각(저장 DATE_ONLY 관례).
DateTime kstMidnight(int y, int m, int d) => DateTime.utc(y, m, d).subtract(const Duration(hours: 9));
DateTime kstAt(int y, int m, int d, int hh, int mm) => DateTime.utc(y, m, d, hh, mm).subtract(const Duration(hours: 9));
Timestamp ts(DateTime d) => Timestamp.fromDate(d);

const _absent = Object();

/// 서버 시험의 longApp — 토요일 근무 09:00~18:00 · 10/1 ~ 11/30.
ApplicationModel longApp({
  List<String> workDays = const ['토'],
  Object? workEndDate = _absent,
  DateTime? desiredStartDate,
  DateTime? confirmedAt,
  DateTime? actualResignDate,
  List<DateTime>? extraWorkDates,
  List<DateTime>? leaveDates,
}) {
  final end = identical(workEndDate, _absent) ? kstMidnight(2026, 11, 30) : workEndDate as DateTime?;
  return ApplicationModel.fromMap({
    'uid': 'w1',
    'businessId': 'b1',
    'status': AppStatus.confirmed,
    'type': AppType.longTerm,
    'workDays': workDays,
    'startTime': '09:00',
    'endTime': '18:00',
    'workDate': ts(kstMidnight(2026, 10, 1)),
    'appliedAt': ts(kstMidnight(2026, 10, 1)),
    'wage': 10000,
    'wageType': 'hourly',
    'selectedWorkType': '분류',
    if (end != null) 'workEndDate': ts(end),
    if (desiredStartDate != null) 'desiredStartDate': ts(desiredStartDate),
    if (confirmedAt != null) 'confirmedAt': ts(confirmedAt),
    if (actualResignDate != null) 'actualResignDate': ts(actualResignDate),
    if (extraWorkDates != null) 'extraWorkDates': extraWorkDates.map(ts).toList(),
    if (leaveDates != null) 'leaveDates': leaveDates.map(ts).toList(),
  }, 'lt');
}

ApplicationModel weekdayApp({
  DateTime? desiredStartDate,
  DateTime? actualResignDate,
  List<DateTime>? extraWorkDates,
  List<DateTime>? leaveDates,
}) =>
    longApp(
        workDays: const ['월', '화', '수', '목', '금'],
        desiredStartDate: desiredStartDate,
        actualResignDate: actualResignDate,
        extraWorkDates: extraWorkDates,
        leaveDates: leaveDates);

LongTermDayReason v(ApplicationModel a, int y, int m, int d) => LongTermDay.verdict(a, DateTime.utc(y, m, d));
bool on(ApplicationModel a, int y, int m, int d) => LongTermDay.isWorkDay(a, DateTime.utc(y, m, d));

void main() {
  group('LTD 서버 사례 표(commitment_dates.test.js)', () {
    test('T1 희망 시작일 이전은 BEFORE_START', () {
      final a = longApp(desiredStartDate: kstMidnight(2026, 10, 15));
      expect(on(a, 2026, 10, 10), isFalse);
      expect(v(a, 2026, 10, 10), LongTermDayReason.beforeStart);
    });
    test('T2 효력 시작 이후 근무요일은 근무일 · 시작일 자체가 근무요일 아니면 아님', () {
      final a = longApp(desiredStartDate: kstMidnight(2026, 10, 15));
      expect(on(a, 2026, 10, 17), isTrue);
      expect(on(a, 2026, 10, 15), isFalse);
    });
    test('T3 희망일이 없으면 확정일 이전은 근무일 아님', () {
      final a = longApp(confirmedAt: kstAt(2026, 10, 12, 14, 30));
      expect(on(a, 2026, 10, 3), isFalse);
      expect(on(a, 2026, 10, 17), isTrue);
    });
    test('T4 명시 희망 시작일을 confirmedAt 이 덮지 않는다', () {
      final a = longApp(desiredStartDate: kstMidnight(2026, 10, 5), confirmedAt: kstAt(2026, 10, 20, 9, 0));
      expect(LongTermDay.effectiveStart(a), DateTime.utc(2026, 10, 5));
      expect(on(a, 2026, 10, 10), isTrue);
    });
    test('T5 퇴사일 포함 · 다음 날 AFTER_RESIGN', () {
      final a = longApp(actualResignDate: kstMidnight(2026, 10, 24));
      expect(on(a, 2026, 10, 24), isTrue);
      expect(on(a, 2026, 10, 31), isFalse);
      expect(v(a, 2026, 10, 31), LongTermDayReason.afterResign);
    });
    test('T5b workEndDate 포함 · 다음 날 AFTER_END', () {
      final a = longApp(workEndDate: kstMidnight(2026, 10, 24));
      expect(on(a, 2026, 10, 24), isTrue);
      expect(v(a, 2026, 10, 31), LongTermDayReason.afterEnd);
    });
    test('T6/T7 KST 자정 시각 입력도 KST 달력일로 읽는다', () {
      final a = longApp();
      // 2026-10-10(토) KST 자정 = 10-09T15:00Z · 1ms 전은 10/09(금).
      expect(LongTermDay.isWorkDay(a, DateTime.utc(2026, 10, 9, 15)), isTrue);
      expect(LongTermDay.isWorkDay(a, DateTime.utc(2026, 10, 9, 14, 59, 59, 999)), isFalse);
    });
    test('T8b confirmedAt 이 KST 새벽이면 보정일도 KST 달력일', () {
      final a = longApp(confirmedAt: kstAt(2026, 10, 12, 2, 0));
      expect(LongTermDay.effectiveStart(a), DateTime.utc(2026, 10, 12));
      expect(on(a, 2026, 10, 10), isFalse);
    });
    test('T16 근무요일이 아니면 NON_WORKDAY', () {
      expect(on(longApp(), 2026, 10, 13), isFalse);
      expect(v(longApp(), 2026, 10, 13), LongTermDayReason.nonWorkday);
    });
    test('T17 추가근무일은 요일을 이긴다', () {
      expect(on(longApp(extraWorkDates: [kstMidnight(2026, 10, 13)]), 2026, 10, 13), isTrue);
    });
    test('T18 휴무일은 근무요일을 지운다(LEAVE)', () {
      final a = longApp(leaveDates: [kstMidnight(2026, 10, 17)]);
      expect(on(a, 2026, 10, 17), isFalse);
      expect(v(a, 2026, 10, 17), LongTermDayReason.leave);
    });
    test('T18b/O-PRE 추가근무가 휴무보다 먼저다', () {
      expect(on(longApp(extraWorkDates: [kstMidnight(2026, 10, 13)], leaveDates: [kstMidnight(2026, 10, 13)]), 2026, 10, 13),
          isTrue);
      expect(on(weekdayApp(extraWorkDates: [kstMidnight(2026, 10, 10)], leaveDates: [kstMidnight(2026, 10, 10)]), 2026, 10, 10),
          isTrue);
    });
    test('OE1 종료를 모르면 NO_END(근무일 아님 — 한 달을 지어내지 않는다)', () {
      final a = longApp(workEndDate: null);
      expect(on(a, 2026, 10, 17), isFalse);
      expect(v(a, 2026, 10, 17), LongTermDayReason.noEnd);
      expect(LongTermDay.workDaysInMonth(a, 2026, 10), isEmpty);
    });
    test('요일 미지정(workDays 빈 목록)은 NON_WORKDAY · 명시 추가근무만 근무일', () {
      final a = longApp(workDays: const [], extraWorkDates: [kstMidnight(2026, 10, 14)]);
      expect(v(a, 2026, 10, 17), LongTermDayReason.nonWorkday);
      expect(on(a, 2026, 10, 14), isTrue);
    });
    test('O1/O3/O4 정규일 · 비정규일 · 비정규일 추가근무', () {
      expect(on(weekdayApp(), 2026, 10, 12), isTrue);
      expect(on(weekdayApp(), 2026, 10, 10), isFalse);
      final a = weekdayApp(extraWorkDates: [kstMidnight(2026, 10, 10)]);
      expect(on(a, 2026, 10, 10), isTrue);
      expect(on(a, 2026, 10, 17), isFalse);
    });
    test('O6/O7 휴무는 그 날만 지운다', () {
      final a = weekdayApp(leaveDates: [kstMidnight(2026, 10, 12)]);
      expect(on(a, 2026, 10, 12), isFalse);
      expect(on(a, 2026, 10, 19), isTrue);
    });
    test('O8 효력 구간 밖 추가근무는 근무일 아님', () {
      final a = weekdayApp(
          desiredStartDate: kstMidnight(2026, 10, 15),
          extraWorkDates: [kstMidnight(2026, 10, 10), kstMidnight(2026, 12, 5)]);
      expect(on(a, 2026, 10, 10), isFalse);
      expect(on(a, 2026, 12, 5), isFalse);
      final b = weekdayApp(desiredStartDate: kstMidnight(2026, 10, 15), extraWorkDates: [kstMidnight(2026, 10, 17)]);
      expect(on(b, 2026, 10, 17), isTrue);
    });
    test('O9 구간 밖 휴무는 아무 것도 바꾸지 않는다', () {
      final a = weekdayApp(leaveDates: [kstMidnight(2026, 12, 7)]);
      expect(on(a, 2026, 12, 7), isFalse);
      expect(on(a, 2026, 10, 12), isTrue);
    });
    test('O10/O11 퇴사일 당일 추가근무는 근무일 · 다음 날은 아님', () {
      expect(on(weekdayApp(actualResignDate: kstMidnight(2026, 10, 17), extraWorkDates: [kstMidnight(2026, 10, 17)]), 2026, 10, 17),
          isTrue);
      expect(on(weekdayApp(actualResignDate: kstMidnight(2026, 10, 17), extraWorkDates: [kstMidnight(2026, 10, 18)]), 2026, 10, 18),
          isFalse);
    });
    test('O-KST 추가근무 날짜도 KST 달력일로 비교한다(UTC 전날 15:00 저장 = 그 날)', () {
      final a = weekdayApp(extraWorkDates: [DateTime.utc(2026, 10, 10, 15)]); // = KST 10/11(일)
      expect(on(a, 2026, 10, 11), isTrue);
      expect(on(a, 2026, 10, 10), isFalse);
    });
  });

  group('LTD 월 펼치기', () {
    test('10월 토요일 = 3·10·17·24·31 · 키는 근무일 키(UTC 자정)', () {
      final days = LongTermDay.workDaysInMonth(longApp(), 2026, 10);
      expect(days, [for (final d in [3, 10, 17, 24, 31]) DateTime.utc(2026, 10, d)]);
    });
  });
}
