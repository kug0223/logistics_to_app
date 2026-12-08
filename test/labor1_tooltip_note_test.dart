// [LABOR1 · _54 국소 교정] 연간 통계 월별 막대 툴팁 — 세전·실수령 + 일부 누락이면 '부분합 · 확인 필요 N건'.
//   근거: records/requests/NOTI2_BADGE2_LABOR1_followup_1.md §1
//   (세전 100,000/실수령 90,000 확정 1건 + 세전 누락/실수령 30,000 확정 1건 → 세전 10만을 완전합으로 보이지 않는다).
import 'package:flutter_test/flutter_test.dart';
import 'package:ALfit/services/admin_stats_service.dart';
import 'package:ALfit/utils/settled_pay_sum.dart';

String _fmt(int v) => '$v원';

MonthlyTrend _trend(SettledPaySum? s, {int totalWage = 120000}) => MonthlyTrend(
      year: 2026,
      month: 12,
      workCount: 2,
      totalWage: totalWage,
      workerCount: 2,
      paySum: s,
    );

void main() {
  group('LABOR1-T 월별 툴팁 부분합 안내', () {
    test('T1 혼합 누락 — 세전 부분합 안내가 붙는다(완전합처럼 보이지 않음)', () {
      final t = _trend(const SettledPaySum(
          count: 2, netKnown: 120000, netMissing: 0, grossKnown: 100000, grossMissing: 1));
      final text = t.tooltipText(_fmt);
      expect(text, contains('세전 100000원'));
      expect(text, contains('실수령 120000원'));
      expect(text, contains('세전 부분합 · 확인 필요 1건'));
      expect(text, isNot(contains('실수령 부분합')));
    });

    test('T2 전부 알려짐 — 안내 없음', () {
      final t = _trend(const SettledPaySum(
          count: 2, netKnown: 120000, netMissing: 0, grossKnown: 130000, grossMissing: 0));
      final text = t.tooltipText(_fmt);
      expect(text, contains('세전 130000원'));
      expect(text, isNot(contains('부분합')));
    });

    test('T3 세전 전부 모름 — 금액 칸이 확인 필요 · 부분합 안내는 없음', () {
      final t = _trend(const SettledPaySum(
          count: 2, netKnown: 120000, netMissing: 0, grossKnown: null, grossMissing: 2));
      final text = t.tooltipText(_fmt);
      expect(text, contains('세전 확인 필요'));
      expect(text, isNot(contains('부분합')));
    });

    test('T4 실수령 일부 누락 — 실수령 부분합 안내', () {
      final t = _trend(const SettledPaySum(
          count: 3, netKnown: 90000, netMissing: 1, grossKnown: 100000, grossMissing: 0));
      expect(t.tooltipText(_fmt), contains('실수령 부분합 · 확인 필요 1건'));
    });

    test('T5 월·근태 줄 유지', () {
      final t = _trend(const SettledPaySum(
          count: 1, netKnown: 90000, netMissing: 0, grossKnown: 100000, grossMissing: 0));
      final text = t.tooltipText(_fmt);
      expect(text.startsWith('12월\n'), isTrue);
      expect(text, contains('전체 근태 2건'));
    });
  });
}
