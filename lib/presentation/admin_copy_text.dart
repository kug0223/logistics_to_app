// [12-07 COPY C5–C10] 관리자 화면에서 여러 곳이 같은 말을 하던 문구 — 한 곳에서 정한다.
//   대표 지시: 짧고 뜻이 분명한 말. 상태·실패 범위·행동 결과의 뜻은 줄이지 않는다(판정 DEVICE5_COPY §4).
//   실패는 '불러오지 못했어요'(전체) / '일부만 불러왔어요'(일부) / '권한 확인 실패'(권한 조회 실패)로 나눈다 —
//   빈 목록·0건·0원·'권한 없음'으로 바꾸지 않는다.
//   '새로고침 실패 · 이전 정보 표시 중'은 근로자와 같은 문구라 WorkerCopyText.staleShown 을 그대로 쓴다.

abstract final class AdminCopyText {
  /// 일부 원천만 읽혔다(나머지는 빠진 채 표시) — 0건으로 읽히지 않게 범위를 말한다.
  static const String partialLoaded = '일부만 불러왔어요';

  /// 사업장이 아직 없다 — 다음 행동은 사업장 등록.
  static const String registerBusinessFirst = '사업장을 등록해 시작하세요';

  /// 계약 발송 막힘 — 사업주 날인 미등록(사업주 본인).
  static const String sealRequiredOwner = '사업주 날인 필요 · 설정 > 사업주 날인에서 등록해 주세요';

  /// 계약 발송 막힘 — 사업주 날인 미등록(서브관리자 · 직접 등록 불가).
  static const String sealRequiredStaff = '사업주 날인 필요 · 사업주에게 등록을 요청해 주세요';

  /// 날인 등록 여부 조회 실패 — 미등록으로 단정하지 않는다.
  static const String sealCheckFailed = '사업주 날인 확인 실패 · 다시 시도해 주세요.';

  /// 계약 권한이 없는 관리자가 확정한 뒤 — 계약서는 홈 '계약 미발송'에서 계약 권한자가 보낸다.
  static const String contractHandoff = "계약서는 홈 '계약 미발송'에서 보내요(계약서 관리 권한 필요)";

  /// 위와 같고, 앞에 확정 사실을 붙인 것(단건 확정 토스트).
  static const String contractHandoffAfterConfirm = '확정됐어요 · $contractHandoff';

  /// 확정된 근무를 빼고 그 자리를 모집 정원으로 되돌린다 — 확정 기록은 지우지 않는다.
  static const String reopenSeat = '확정 기록은 남기고, 이 1자리를 모집 정원으로 돌려요.';

  /// 권한 조회는 됐고 권한이 없다 — '○ 권한 필요'. 이름은 멤버 관리 화면 토글 이름
  ///   (공고 관리 · 근무자 관리 · 급여 관리 · 계약서 관리)을 그대로 쓴다.
  static String permissionNeeded(String permission) => '$permission 권한 필요';

  /// 권한을 확인하지 못했다 — 권한 없음으로 단정하지 않는다.
  static const String permissionCheckFailed = '권한 확인 실패 · 다시 열어 주세요';
}
