// [R6-A J27 · 2026-12-04] 관리자 화면 묶음(셀 A)의 D11·D12·D14 — 기기 시간대 무관 KST 결과.
//   입력 출처 ↔ API(판정 §A J27 · R6_A_report.md 대응표):
//     · 저장 DATE_ONLY 시각(workDate · desiredStartDate) → Kst.dayOf
//     · 달력 칸(연·월·일 성분) → Kst.dayOfCivil · 달력 축 자체 = 근무일 키 DateTime.utc(y, m, d)
//     · 주·월 경계(명세 주차) → DateTime.utc 키(일 단위 정확 · 일광절약 영향 없음)
//     · 기본 연도 → Kst.today().year
//   TZ 매트릭스(KST-9 · UTC0 · PST8 · NZS-13)에서 같은 답이어야 한다(A6_TZ_OFFSET_MIN 이 있으면 적용 확인).
import 'dart:io';

import 'package:ALfit/models/core/attendance_model.dart';
import 'package:ALfit/screens/payroll/payslip_period_helper.dart';
import 'package:ALfit/time/time.dart';
import 'package:flutter_test/flutter_test.dart';

DateTime _kstMid(int y, int m, int d) => Kst.midnightOf(y, m, d);

AttendanceModel _att(String id, DateTime workDate) => AttendanceModel(
    id: id, applicationId: 'app-$id', userId: 'u1', businessId: 'b1', businessName: 'QA',
    workDate: workDate, workType: '분류', status: AttendanceModel.statusPresent,
    createdAt: DateTime.utc(2026, 11, 1));

void main() {
  tearDown(AppClock.resetForTest);

  test('T0 실행 시간대가 기대와 같다(조용한 폴백 방지)', () {
    final expected = Platform.environment['A6_TZ_OFFSET_MIN'];
    if (expected == null) return;
    expect(DateTime(2026, 12, 3).timeZoneOffset.inMinutes, int.parse(expected));
  });

  group('[D14] 명세 주차 = 근무일 키(UTC) · 기기 시간대 무관', () {
    test('2026-07: 첫 월요일 7/6 · 5주차 끝 8/2 · 모두 UTC 키', () {
      final w = PayslipPeriodHelper.weeksOfMonth(2026, 7);
      expect(w.first.start, DateTime.utc(2026, 7, 6));
      expect(w.first.end, DateTime.utc(2026, 7, 12));
      expect(w.last.end, DateTime.utc(2026, 8, 2));
      expect(w.every((p) => p.start.isUtc && p.end.isUtc), isTrue);
      // 7일 간격이 정확하다(일광절약 기기에서도 자정 유지).
      for (final p in w) {
        expect(Kst.isDayKey(p.start), isTrue);
        expect(p.end.difference(p.start).inDays, 6);
      }
    });

    test('연말: 2026-12 마지막 주 12/28(월)~2027-01-03 · 2027-01 첫 주 1/4', () {
      final dec = PayslipPeriodHelper.weeksOfMonth(2026, 12);
      expect(dec.last.start, DateTime.utc(2026, 12, 28));
      expect(dec.last.end, DateTime.utc(2027, 1, 3));
      expect(PayslipPeriodHelper.weeksOfMonth(2027, 1).first.start, DateTime.utc(2027, 1, 4));
    });

    test('weekOfWorkDate: KST 자정 근무일 → 그 주(월 귀속 = 월요일의 달)', () {
      // 7/5(일) KST 자정 = UTC 7/4 15:00 — 기기 성분으로 읽으면 UTC−8 기기에서 7/4(토)가 된다.
      final sun = PayslipPeriodHelper.weekOfWorkDate(_kstMid(2026, 7, 5));
      expect((sun.year, sun.month, sun.start), (2026, 6, DateTime.utc(2026, 6, 29)));
      final mon = PayslipPeriodHelper.weekOfWorkDate(_kstMid(2026, 7, 6));
      expect((mon.month, mon.weekNo, mon.start), (7, 1, DateTime.utc(2026, 7, 6)));
      // 1/1(금) KST 자정 → 2026-12-28 주(12월 5주차).
      final ny = PayslipPeriodHelper.weekOfWorkDate(_kstMid(2027, 1, 1));
      expect((ny.year, ny.month, ny.start), (2026, 12, DateTime.utc(2026, 12, 28)));
    });

    test('filterByWeek: 주 경계 월요일 00:00 KST · 일요일 근무가 같은 주에 든다', () {
      final w = PayslipPeriodHelper.weeksOfMonth(2026, 7).first; // 7/6~7/12
      final recs = [
        _att('a', _kstMid(2026, 7, 5)), // 전 주
        _att('b', _kstMid(2026, 7, 6)), // 첫 날
        _att('c', _kstMid(2026, 7, 12)), // 끝 날
        _att('d', _kstMid(2026, 7, 13)), // 다음 주
      ];
      expect(PayslipPeriodHelper.filterByWeek(recs, w).map((r) => r.id), ['b', 'c']);
    });
  });

  group('[D11·D12·D14] 오늘·연도 = KST', () {
    test('KST 1/1 00:30(= UTC 12/31 15:30): 오늘 키 1/1 · 연도 2027', () {
      AppClock.fixForTest(DateTime.utc(2026, 12, 31, 15, 30));
      expect(Kst.today(), DateTime.utc(2027, 1, 1));
      expect(Kst.today().year, 2027);
    });

    test('KST 12/31 23:30(= UTC 14:30): 오늘 키 12/31 · 연도 2026', () {
      AppClock.fixForTest(DateTime.utc(2026, 12, 31, 14, 30));
      expect(Kst.today(), DateTime.utc(2026, 12, 31));
      expect(Kst.today().year, 2026);
    });

    test('달력 칸(local 자정·UTC 키 모두) → dayOfCivil 같은 키 · 오늘(KST)까지 비활성 판정 같은 답', () {
      AppClock.fixForTest(DateTime.utc(2026, 12, 4, 16, 0)); // KST 12/5 01:00
      final today = Kst.today();
      for (final cell in [DateTime(2026, 12, 5), DateTime.utc(2026, 12, 5)]) {
        final k = Kst.dayOfCivil(cell);
        expect(k, DateTime.utc(2026, 12, 5));
        expect(k.isAfter(today), isFalse, reason: '오늘(KST) 칸은 고를 수 없다(예전 KST 기기 답)');
      }
      expect(Kst.dayOfCivil(DateTime(2026, 12, 6)).isAfter(today), isTrue);
    });

    test('저장 DATE_ONLY 비교(장기 시작일 vs 보는 날): Kst.dayOf 키끼리 — 같은 날 isBefore 아님', () {
      final start = Kst.dayOf(_kstMid(2026, 12, 5));
      final view = Kst.dayOf(_kstMid(2026, 12, 5));
      expect(start.isBefore(view), isFalse);
      expect(Kst.dayOf(_kstMid(2026, 12, 4)).isBefore(view), isTrue);
      // 같은 날 근태·지원 workDate 는 UTC 키 == 로 같다.
      expect(Kst.dayOf(_kstMid(2026, 12, 5)) == Kst.dayOf(_kstMid(2026, 12, 5).toLocal()), isTrue);
    });

    test('월 앵커·주 앵커(근무 탭): UTC 키 · 월 넘김 · 주 월요일', () {
      final sel = DateTime.utc(2026, 12, 31);
      final anchor = DateTime.utc(sel.year, sel.month, 1);
      expect(DateTime.utc(anchor.year, anchor.month + 1, 1), DateTime.utc(2027, 1, 1));
      final diff = (sel.weekday - DateTime.monday) % 7;
      expect(DateTime.utc(sel.year, sel.month, sel.day - diff), Kst.weekStart(sel));
    });
  });
}
