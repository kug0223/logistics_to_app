/// [B6 · 개념 지도 판정 §1 행5 · 2026-12-07] D-day 표기 한 곳 — KST 달력 날짜 차(n = `Kst.daysFromToday`).
///
///   n > 0 → `D-n` · n = 0 → `D-Day` · n < 0 → `N일 지남`. `D-0`·'오늘 종료' 같은 동일 배지 사본을 만들지 않는다.
///   문맥('계약 종료 · D-Day', '자동 승인 D-3')은 호출부가 따로 붙인다. D-day 는 실제 종료·승인 상태를 대신하지 않는다.
abstract final class DdayText {
  /// KST 날짜 차 [n] 의 표기.
  static String of(int n) {
    if (n > 0) return 'D-$n';
    if (n == 0) return 'D-Day';
    return '${-n}일 지남';
  }
}
