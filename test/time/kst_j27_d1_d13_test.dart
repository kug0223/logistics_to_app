// [R6-T1b J27 · 2026-12-04] D1·D2·D3·D5·D8·D13(서비스·도우미 쪽) — 기기 시간대 무관 KST 결과.
//   입력 출처 ↔ API 대응(판정 §A J27 · 보고서 R6_T1b_report.md 표):
//     · 저장 DATE_ONLY 시각(slot.date · workDate · leave/extra · confirmedAt) → Kst.dayOf
//     · CF 'YYYY-MM-DD' 키(unclosed workDateStr) → Kst.parseDayKey
//     · 근무일 + 'HH:mm'(계약·퇴근 예정) → Kst.atMinutes(instant) · 표시 = Kst.wall 성분
//   TZ 매트릭스(KST-9 · UTC0 · PST8 · NZS-13)에서 같은 답이어야 한다(A6_TZ_OFFSET_MIN 이 있으면 적용 확인).
import 'dart:io';

import 'package:ALfit/models/core/application_model.dart';
import 'package:ALfit/models/core/business_model.dart';
import 'package:ALfit/screens/business_admin/unclosed_action_queue_screen.dart';
import 'package:ALfit/services/firestore_service.dart';
import 'package:ALfit/services/unclosed_action_queue_service.dart';
import 'package:ALfit/time/time.dart';
import 'package:ALfit/utils/attendance_review_helper.dart';
import 'package:ALfit/utils/attendance_rounding_helper.dart';
import 'package:cloud_firestore/cloud_firestore.dart' show Timestamp;
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

/// KST y-m-d 자정 instant(저장 DATE_ONLY 관례).
DateTime _kstMid(int y, int m, int d) => Kst.midnightOf(y, m, d);

ApplicationModel _longTerm({
  required DateTime workDate,
  DateTime? desiredStart,
  DateTime? end,
  DateTime? confirmedAt,
  List<DateTime>? leave,
  List<DateTime>? extra,
  List<String> days = const ['월', '수'],
}) =>
    ApplicationModel(
      id: 'a1',
      businessId: 'b1',
      businessName: 'B',
      toTitle: 'T',
      workDate: workDate,
      startTime: '09:00',
      endTime: '18:00',
      uid: 'u1',
      selectedWorkType: 'w',
      wage: 10000,
      status: 'CONFIRMED',
      appliedAt: workDate,
      workDays: days,
      workEndDate: end,
      desiredStartDate: desiredStart,
      confirmedAt: confirmedAt,
      leaveDates: leave,
      extraWorkDates: extra,
    );

void main() {
  setUpAll(() => initializeDateFormatting('ko_KR'));
  tearDown(AppClock.resetForTest);

  test('T0 실행 시간대가 기대와 같다(조용한 폴백 방지)', () {
    final expected = Platform.environment['A6_TZ_OFFSET_MIN'];
    if (expected == null) return;
    expect(DateTime(2026, 12, 3).timeZoneOffset.inMinutes, int.parse(expected));
  });

  group('[D1] slotDatesFromRaw = 저장 시각 그대로(소비처가 KST 날로)', () {
    test('KST 12/3 자정 슬롯 → Kst.dayOf = 12/3', () {
      final raw = {'date': Timestamp.fromDate(_kstMid(2026, 12, 3))};
      final d = FirestoreService.slotDatesFromRaw([raw]).single;
      expect(d.isAtSameMomentAs(_kstMid(2026, 12, 3)), isTrue);
      expect(Kst.dayOf(d), DateTime.utc(2026, 12, 3));
    });
  });

  group('[D13] isLongTermSeatedOnDate — 저장 시각 · KST 근무일 키로 비교', () {
    // 2026-12-07 = 월요일(KST)
    final mon = _kstMid(2026, 12, 7);
    final tue = _kstMid(2026, 12, 8);
    final app = _longTerm(workDate: _kstMid(2026, 12, 1), end: _kstMid(2026, 12, 31));
    test('요일 규칙 — 월 운영 · 화 아님', () {
      expect(ApplicationFirestore.isLongTermSeatedOnDate(app, mon, '월'), isTrue);
      expect(ApplicationFirestore.isLongTermSeatedOnDate(app, tue, '화'), isFalse);
    });
    test('휴무일(저장 시각)은 그 KST 날에 빠진다 · 추가 근무일은 들어온다', () {
      final a = _longTerm(workDate: _kstMid(2026, 12, 1), end: _kstMid(2026, 12, 31), leave: [mon], extra: [tue]);
      expect(ApplicationFirestore.isLongTermSeatedOnDate(a, mon, '월'), isFalse, reason: '휴무');
      expect(ApplicationFirestore.isLongTermSeatedOnDate(a, tue, '화'), isTrue, reason: '추가 근무');
    });
    test('시작·종료 경계(KST) — 종료일 당일 포함 · 다음 날 제외 · 확정일이 늦으면 확정일부터', () {
      final a = _longTerm(workDate: _kstMid(2026, 12, 1), end: mon);
      expect(ApplicationFirestore.isLongTermSeatedOnDate(a, mon, '월'), isTrue);
      expect(ApplicationFirestore.isLongTermSeatedOnDate(a, _kstMid(2026, 12, 9), '수'), isFalse);
      // 확정 = KST 12/7 23:30(UTC 14:30) → 시작 12/7 · 12/2(수) 제외
      final c = _longTerm(workDate: _kstMid(2026, 12, 1), end: _kstMid(2026, 12, 31),
          confirmedAt: DateTime.utc(2026, 12, 7, 14, 30));
      expect(ApplicationFirestore.isLongTermSeatedOnDate(c, _kstMid(2026, 12, 2), '수'), isFalse);
      expect(ApplicationFirestore.isLongTermSeatedOnDate(c, mon, '월'), isTrue);
    });
  });

  group('[D8] 미마감 큐 — CF 키 → Kst.parseDayKey · 경과 일수 KST', () {
    UnclosedQueueItem? item(String s) => UnclosedQueueItem.tryFromMap(
        {'businessId': 'b', 'businessName': 'B', 'totalConfirmed': 2, 'closedCount': 1, 'workDateStr': s});
    test('키 · 표시 · 없는 날짜 제외', () {
      expect(item('2026-12-03')!.workDate, DateTime.utc(2026, 12, 3));
      expect(formatUnclosedWorkDate(item('2026-12-03')!.workDate), startsWith('12월 3일'));
      expect(item('2026-02-30'), isNull);
      expect(item('2026-13-01'), isNull);
    });
    test('경과 일수 — KST 자정 직후(UTC 15:00)에 어제 = 1', () {
      AppClock.fixForTest(DateTime.utc(2026, 12, 3, 15, 0, 1)); // KST 12/4 00:00:01
      expect(unclosedDaysAgo(item('2026-12-03')!.workDate), 1);
      expect(unclosedDaysAgo(item('2026-12-04')!.workDate), 0);
      AppClock.fixForTest(DateTime.utc(2026, 12, 3, 14, 59, 59)); // KST 12/3 23:59:59
      expect(unclosedDaysAgo(item('2026-12-03')!.workDate), 0);
    });
  });

  group('[D5] 근무일 + HH:mm = KST 시각 · 표시 = KST 벽시계', () {
    test('계약 시작·종료(야간 익일) instant', () {
      final s = contractStartAt(_kstMid(2026, 12, 3), '09:00');
      expect(s.isAtSameMomentAs(DateTime.utc(2026, 12, 3, 0)), isTrue);
      final e = contractEndAt(_kstMid(2026, 12, 3), '22:00', '06:00');
      expect(e.isAtSameMomentAs(DateTime.utc(2026, 12, 3, 21)), isTrue, reason: 'KST 12/4 06:00');
      // 근무일 키를 줘도 같은 날
      expect(contractStartAt(DateTime.utc(2026, 12, 3), '09:00').isAtSameMomentAs(s), isTrue);
    });
    test('반올림 표시 문자열은 KST 벽시계(기기 시간대 무관)', () {
      final r = processCheckin(
          offsetMinutes: 0, referenceAt: contractStartAt(_kstMid(2026, 12, 3), '09:00'), rules: const AttendanceRules());
      expect(r.rounded, '09:00');
    });
    test('퇴근 미체크 판정 — KST 18:00 전 아님 · 뒤 처리 대상', () {
      final wd = _kstMid(2026, 12, 3);
      bool at(DateTime now) => AttendanceReviewHelper.requiresReviewNow(
          now: now, workDate: wd, scheduledStart: '09:00', scheduledEnd: '18:00', attendance: null);
      expect(at(DateTime.utc(2026, 12, 2, 23, 59)), isFalse, reason: 'KST 08:59 — 시작 전');
      expect(at(DateTime.utc(2026, 12, 3, 0, 0)), isTrue, reason: 'KST 09:00 — 시작했는데 출근 없음');
    });
  });
}
