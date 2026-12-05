import 'format_helper.dart';
import 'wage_calculator.dart';

/// 근로기준법 관련 표시 도우미.
///
/// [R6-B · J42 · 2026-12-04] 앱·생성·통합·운영 호출 0 인 기호를 지웠다 — 주휴수당 자동가산 잔재
///   (calculateDailyWageWithHolidayPay · weeklyHolidayPayRate · weeklyHolidayPayThreshold)부터,
///   연도별 최저시급 상수 2 · 근로시간 상수 3(월 소정 포함) · 일급/월급 환산 3.
///   주휴수당 자동계산 없음(CLAUDE.md 임금 구조 설계 원칙) · 최저시급 정본 = WageCalculator.
class LaborStandards {
  /// 현재 연도 최저시급 — WageCalculator에 위임 (Firestore 우선, 로컬 백업)
  static int get currentMinimumWage => WageCalculator.currentMinimumWage;

  /// 금액을 "원" 단위 문자열로 변환
  static String formatCurrencyWithUnit(int amount) => FormatHelper.formatWage(amount);
}
