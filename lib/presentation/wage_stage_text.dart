// [J4 · DEVICE6_followup_audit_1 §4] 관리자 급여 단계·작업 이름 — 한 곳에서 정한다.
//   상태 이름(미계산 · 계산 완료 · 마감 · 이체 완료)은 StatusPresentations.wage(관리자 표)가 정본이다.
//   여기는 그 상태로 옮기는 **작업** 이름과 공개 안내만 둔다.
//   근로자 쪽 P3 이름(정산 중 · 지급 예정 …)은 StatusPresentations.wageWorker 가 그대로 쓴다.
abstract final class WageStageText {
  /// 미계산 → 계산 완료(근로자 비공개).
  static const String calculate = '급여 계산';

  /// 계산 완료 → 미계산.
  static const String cancelCalculate = '계산 취소';

  /// 계산 완료 → 마감(근로자 공개).
  static const String close = '마감';

  /// 마감 → 계산 완료.
  static const String cancelClose = '마감 취소';

  /// 마감의 효과 — 계산 완료까지는 근로자에게 보이지 않는다.
  static const String closeDisclosure = '마감하면 근로자에게 공개돼요';
}
