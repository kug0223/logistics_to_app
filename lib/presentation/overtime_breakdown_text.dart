// [WAGE_CARD_FU_B1B6B7B8_audit_1 §1 A②] 연장 구간 표기 — 관리자 급여 카드 · 근로자 급여 상세 · 명세 다이얼로그 한 곳.
// 머리 = 계약 초과임을 말하고, 행은 구간·배수만 말한다. 계산·배수는 WageDetailModel 그대로.
abstract final class OvertimeBreakdownText {
  static const title = '계약 초과 근무';
  static const within8h = '8시간 이내 · 1배';
  static const over8h = '8시간 초과 · 1.5배';
}
