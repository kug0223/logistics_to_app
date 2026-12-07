// [12-07 COPY C1–C4] 근로자 화면에서 여러 곳이 같은 말을 하던 문구 — 한 곳에서 정한다.
//   대표 지시: 짧고 뜻이 분명한 말. 상태·실패 범위·행동 결과의 뜻은 줄이지 않는다(판정 DEVICE5_COPY §4).

abstract final class WorkerCopyText {
  /// 근무 종료 시각이 지났는데 출근 기록이 없다(종료 전에는 '출근 기록이 없어요'를 쓴다).
  static const String shiftEndedNoCheckIn = '근무 시간 지남 · 출근 기록 없음';

  /// [B5 · 12-07 invalid] 예정 시작 == 종료 약속 — 근무 중·종료·퇴근 미확인을 시간만으로 말하지 않는다.
  ///   관리자 근태 현황도 같은 말을 쓴다(판정 B3B5 audit_1 §2).
  static const String shiftTimeInvalid = '근무시간 확인 필요';

  /// 새로고침이 실패해 이전에 받은 목록을 그대로 보여 주는 중(빈 목록·0건으로 바꾸지 않는다).
  static const String staleShown = '새로고침 실패 · 이전 정보 표시 중';

  /// 지원 직후 결과를 확인하지 못했을 때 — 접수됐을 수도 있다(실패로 단정하지 않는다).
  static const String applyResultUnknown = '접수됐을 수 있어요. 내 지원에서 확인해 주세요.';
}
