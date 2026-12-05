// [A7 표시 공통 · R5 · 2026-12-04] 신분증 열람 배지(관리자 지원자 행) — 배지 상태 문자열 → 아이콘·문구·색 한 벌.
//
//   배지 상태 문자열은 IdCardHelper.statusStringOf 가 만든다(요청 없음 'none' · 'pending' · 'approved' · 'expired' ·
//   'rejected' · 열람권이 끝난 이유 4 'revoked…'). 열람 요청 자체의 상태 표([StatusPresentations.idCardAccess])와
//   말·색이 다르다 — 이 배지는 '지금 이 사람 신분증을 볼 수 있나 · 무엇을 하면 되나'를 말한다.
//   색은 한 가지(아이콘·글자 같은 색 · 바탕은 그 색 15%)라 StatusTone 짝 대신 색을 그대로 둔다(값은 예전 화면과 같다):
//     완료·만료·사실 안내 = grey500(R7-P1-6 §14 · 강한 색은 확정에만) · 미요청 = grey400 · 요청 중 = warning ·
//     다시 요청하면 되는 것(거절 · 자동 열람 종료 · 7일 지남) = warningDark.
//   표에 없는 값은 미요청('none')과 같게 낸다(예전 switch 의 default).
//   [R6 J14] 'unknown' = 상태를 읽지 못함(확인 불가 · grey500 · 요청 가능으로 세지 않음) — 실패를 '미요청'으로 접지 않는다.
import 'package:flutter/material.dart';

import '../theme/app_colors.dart';

/// 배지 상태 문자열(IdCardHelper.statusStringOf 의 값).
abstract final class IdCardBadgeStatus {
  static const String none = 'none';
  static const String pending = 'pending';
  static const String approved = 'approved';
  static const String expired = 'expired';
  static const String rejected = 'rejected';
  static const String revokedLegacy = 'revokedLegacy';
  static const String revokedExpired = 'revokedExpired';
  static const String revokedNotMember = 'revokedNotMember';
  static const String revokedInactive = 'revokedInactive';

  /// [R6 J14] 상태를 읽지 못했다(일괄 확인 실패) — 미요청과 다르다.
  static const String unknown = 'unknown';
}

/// 배지 한 벌.
@immutable
class IdCardBadgeLook {
  const IdCardBadgeLook(this.icon, this.label, this.color);
  final IconData icon;
  final String label;
  final Color color;

  @override
  bool operator ==(Object other) =>
      other is IdCardBadgeLook && other.icon == icon && other.label == label && other.color == color;

  @override
  int get hashCode => Object.hash(icon, label, color);

  @override
  String toString() => 'IdCardBadgeLook($label)';
}

abstract final class IdCardBadgePresentations {
  static const Map<String, IdCardBadgeLook> table = {
    IdCardBadgeStatus.approved: IdCardBadgeLook(Icons.verified, '신분증완료', AppColors.grey500),
    IdCardBadgeStatus.pending: IdCardBadgeLook(Icons.hourglass_top, '신분증요청중', AppColors.warning),
    IdCardBadgeStatus.expired: IdCardBadgeLook(Icons.timer_off_outlined, '신분증만료', AppColors.grey500),
    // 거절은 지난 사실 — 할 일(다시 요청)을 말한다(빨강 아님).
    IdCardBadgeStatus.rejected: IdCardBadgeLook(Icons.replay, '신분증 재요청 필요', AppColors.warningDark),
    IdCardBadgeStatus.revokedLegacy: IdCardBadgeLook(Icons.replay, '자동 열람 종료', AppColors.warningDark),
    IdCardBadgeStatus.revokedExpired: IdCardBadgeLook(Icons.timer_off_outlined, '열람 7일 지남', AppColors.warningDark),
    IdCardBadgeStatus.revokedNotMember: IdCardBadgeLook(Icons.lock_outline, '열람 대상이 아니에요', AppColors.grey500),
    IdCardBadgeStatus.revokedInactive:
        IdCardBadgeLook(Icons.event_busy_outlined, '확정된 근무가 아니라 열람할 수 없어요', AppColors.grey500),
    IdCardBadgeStatus.none: IdCardBadgeLook(Icons.lock_outline, '신분증미요청', AppColors.grey400),
    IdCardBadgeStatus.unknown: IdCardBadgeLook(Icons.help_outline, '신분증 확인 불가', AppColors.grey500),
  };

  /// 표에 없는 값 = 미요청.
  static IdCardBadgeLook of(String status) => table[status] ?? table[IdCardBadgeStatus.none]!;
}
