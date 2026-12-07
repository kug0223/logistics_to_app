// [W1 12-07] 주급 주차 조회 구간 — weeksOfMonth 기준(월요일이 속한 달 · 월~일 · 다음 달로 넘어가면 자르지 않음).
//
//   주차는 월~일 전체인데 데이터는 달력 월로만 읽어, 달을 걸치는 주차에서 다음 달 근무가 빠졌다.
//   조회 구간 = 달력 월 ∪ 그 달 주차 구간. 읽은 뒤 월 보기(달력 월)와 주급 보기(주차 구간)로 나눈다.
import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/models/core/attendance_model.dart';
import 'package:ALfit/screens/payroll/payslip_period_helper.dart';
import 'package:ALfit/time/kst.dart';

DateTime _k(int y, int m, int d) => DateTime.utc(y, m, d);

AttendanceModel _rec(String id, int y, int m, int d) => AttendanceModel(
      id: id,
      applicationId: 'app1',
      userId: 'u1',
      businessId: 'b1',
      businessName: '사업장',
      workDate: Kst.midnightOf(y, m, d), // 근무일 = KST 자정 instant
      workType: '분류',
      status: AttendanceModel.statusPresent,
      createdAt: Kst.midnightOf(y, m, d),
    );

void main() {
  group('W1-U1 weekWindowOf · weeklyFetchRangeOf', () {
    // (연, 월, 첫 월요일, 마지막 일요일, 조회 끝(반열린 · KST 자정 그 날))
    final cases = <(int, int, DateTime, DateTime, DateTime)>[
      // 11/1(일) → 첫 월요일 11/2 · 5주차 = 11/30~12/6
      (2026, 11, _k(2026, 11, 2), _k(2026, 12, 6), _k(2026, 12, 7)),
      // 12/7(월)이 12월 1주차 · 4주차 = 12/28~2027-01-03
      (2026, 12, _k(2026, 12, 7), _k(2027, 1, 3), _k(2027, 1, 4)),
      // 1/1(금) → 첫 월요일 1/4 · 4주차 = 1/25~1/31(달 안에서 끝남 → 조회 끝 = 2/1)
      (2027, 1, _k(2027, 1, 4), _k(2027, 1, 31), _k(2027, 2, 1)),
      // 윤년 2028-02: 2/1(화) → 첫 월요일 2/7 · 4주차 = 2/28~3/5
      (2028, 2, _k(2028, 2, 7), _k(2028, 3, 5), _k(2028, 3, 6)),
      // 1일이 월요일인 달: 2027-02(28일 · 정확히 4주) · 2026-06(5주 · 7/5 까지)
      (2027, 2, _k(2027, 2, 1), _k(2027, 2, 28), _k(2027, 3, 1)),
      (2026, 6, _k(2026, 6, 1), _k(2026, 7, 5), _k(2026, 7, 6)),
    ];
    for (final (y, m, first, last, fetchEnd) in cases) {
      test('$y-$m 주차 구간 ${first.month}/${first.day}~${last.month}/${last.day}', () {
        final w = PayslipPeriodHelper.weekWindowOf(y, m);
        expect(w.first, first);
        expect(w.last, last);
        expect(w.first.weekday, DateTime.monday);
        expect(w.last.weekday, DateTime.sunday);
        // weeksOfMonth 와 같은 기준이다(첫 주 시작 · 마지막 주 끝).
        final weeks = PayslipPeriodHelper.weeksOfMonth(y, m);
        expect(weeks.first.start, first);
        expect(weeks.last.end, last);

        final r = PayslipPeriodHelper.weeklyFetchRangeOf(y, m);
        expect(r.start, Kst.monthRangeOf(y, m).start, reason: '시작 = 달력 월 1일(첫 월요일은 늘 1일 이후)');
        expect(r.end, Kst.midnightOf(fetchEnd.year, fetchEnd.month, fetchEnd.day));
        expect(r.end.isBefore(Kst.monthRangeOf(y, m).end), isFalse, reason: '달력 월을 늘 덮는다');
        expect(r.end.difference(r.start).inDays, lessThanOrEqualTo(42), reason: '최대 6주');
      });
    }

    test('1일이 월요일이면 1일이 1주차 시작', () {
      expect(DateTime.utc(2027, 2, 1).weekday, DateTime.monday);
      expect(DateTime.utc(2026, 6, 1).weekday, DateTime.monday);
      expect(PayslipPeriodHelper.weeksOfMonth(2027, 2).first.start, _k(2027, 2, 1));
    });
  });

  group('W1-U2 달을 걸치는 주차 — 기록 나누기', () {
    final all = [
      _rec('n30', 2026, 11, 30),
      for (var d = 1; d <= 6; d++) _rec('d$d', 2026, 12, d),
      _rec('d7', 2026, 12, 7),
      _rec('d28', 2026, 12, 28),
      for (var d = 1; d <= 3; d++) _rec('j$d', 2027, 1, d),
      _rec('j4', 2027, 1, 4),
    ];
    List<String> ids(List<AttendanceModel> l) => l.map((r) => r.id).toList();

    test('11월 5주차(11/30~12/6) 주간 명세 = 11/30 + 12/1~12/6 (7일)', () {
      final split = PayslipPeriodHelper.splitMonthAndWeekWindow(all, 2026, 11);
      final w5 = PayslipPeriodHelper.weeksOfMonth(2026, 11)[4];
      expect(w5.weekNo, 5);
      expect(ids(PayslipPeriodHelper.filterByWeek(split.weekWindow, w5)),
          ['n30', 'd1', 'd2', 'd3', 'd4', 'd5', 'd6']);
      // 월 보기(달력 11월)에는 12월 날짜가 없다.
      expect(ids(split.month), ['n30']);
    });

    test('12월 4주차(12/28~1/3) = 12/28 + 1/1~1/3 · 1/4 는 1월', () {
      final split = PayslipPeriodHelper.splitMonthAndWeekWindow(all, 2026, 12);
      final w4 = PayslipPeriodHelper.weeksOfMonth(2026, 12)[3];
      expect(ids(PayslipPeriodHelper.filterByWeek(split.weekWindow, w4)), ['d28', 'j1', 'j2', 'j3']);
      expect(split.weekWindow.any((r) => r.id == 'j4'), isFalse);
    });

    test('12월 월 보기에는 다음 달 날짜가 섞이지 않는다', () {
      final split = PayslipPeriodHelper.splitMonthAndWeekWindow(all, 2026, 12);
      expect(ids(split.month), ['d1', 'd2', 'd3', 'd4', 'd5', 'd6', 'd7', 'd28']);
    });

    test('12/1~12/6 은 12월 주차 어디에도 없다(전달 5주차 소속 · 기존 규칙 유지)', () {
      final split = PayslipPeriodHelper.splitMonthAndWeekWindow(all, 2026, 12);
      for (final w in PayslipPeriodHelper.weeksOfMonth(2026, 12)) {
        expect(PayslipPeriodHelper.filterByWeek(split.weekWindow, w).map((r) => r.id),
            isNot(contains(anyOf('d1', 'd2', 'd3', 'd4', 'd5', 'd6'))));
      }
      for (var d = 1; d <= 6; d++) {
        final wk = PayslipPeriodHelper.weekOfWorkDate(Kst.midnightOf(2026, 12, d));
        expect((wk.year, wk.month, wk.weekNo), (2026, 11, 5));
      }
      final jan2 = PayslipPeriodHelper.weekOfWorkDate(Kst.midnightOf(2027, 1, 2));
      expect((jan2.year, jan2.month, jan2.weekNo), (2026, 12, 4));
    });

    test('isInWeekWindow — 양끝 포함', () {
      expect(PayslipPeriodHelper.isInWeekWindow(Kst.midnightOf(2026, 12, 7), 2026, 12), isTrue);
      expect(PayslipPeriodHelper.isInWeekWindow(Kst.midnightOf(2027, 1, 3), 2026, 12), isTrue);
      expect(PayslipPeriodHelper.isInWeekWindow(Kst.midnightOf(2027, 1, 4), 2026, 12), isFalse);
      expect(PayslipPeriodHelper.isInWeekWindow(Kst.midnightOf(2026, 12, 6), 2026, 12), isFalse);
    });
  });
}
