// [A7 표시 공통 · R5 · 2026-12-04] 신분증 열람 배지 표 — 예전 IdCardHelper.getStatusInfo switch 와 같은 아이콘·문구·색.
import 'package:ALfit/presentation/presentation.dart';
import 'package:ALfit/theme/app_colors.dart';
import 'package:ALfit/utils/id_card_helper.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // 12-04 이전 switch 의 값(고정 사본 — 표가 바뀌면 여기서 걸린다).
  const expected = <String, IdCardBadgeLook>{
    'approved': IdCardBadgeLook(Icons.verified, '신분증완료', AppColors.grey500),
    'pending': IdCardBadgeLook(Icons.hourglass_top, '신분증요청중', AppColors.warning),
    'expired': IdCardBadgeLook(Icons.timer_off_outlined, '신분증만료', AppColors.grey500),
    'rejected': IdCardBadgeLook(Icons.replay, '신분증 재요청 필요', AppColors.warningDark),
    'revokedLegacy': IdCardBadgeLook(Icons.replay, '자동 열람 종료', AppColors.warningDark),
    'revokedExpired': IdCardBadgeLook(Icons.timer_off_outlined, '열람 7일 지남', AppColors.warningDark),
    'revokedNotMember': IdCardBadgeLook(Icons.lock_outline, '열람 대상이 아니에요', AppColors.grey500),
    'revokedInactive': IdCardBadgeLook(Icons.event_busy_outlined, '확정된 근무가 아니라 열람할 수 없어요', AppColors.grey500),
    'none': IdCardBadgeLook(Icons.lock_outline, '신분증미요청', AppColors.grey400),
    // [R6 J14 · 의도된 추가] 일괄 확인 실패 = 확인 불가(예전엔 {} 라 모두 '신분증미요청'으로 보였다).
    'unknown': IdCardBadgeLook(Icons.help_outline, '신분증 확인 불가', AppColors.grey500),
  };

  group('[A7-IDCARD] 신분증 배지 표', () {
    test('표 = 예전 값 9 + 확인 불가 1(J14) · 모르는 값은 미요청', () {
      expect(IdCardBadgePresentations.table, expected);
      expect(IdCardBadgePresentations.of('xyz'), expected['none']);
      expect(IdCardBadgePresentations.of(''), expected['none']);
    });

    test('IdCardHelper.getStatusInfo 와 같은 답(이전 전후 모두)', () {
      for (final s in [...expected.keys, 'xyz']) {
        final info = IdCardHelper.getStatusInfo(s);
        final look = IdCardBadgePresentations.of(s);
        expect(IdCardBadgeLook(info.icon, info.label, info.color), look, reason: s);
      }
    });

    test('배지 상태 상수 = 표 키', () {
      expect(IdCardBadgePresentations.table.keys.toSet(), {
        IdCardBadgeStatus.none,
        IdCardBadgeStatus.pending,
        IdCardBadgeStatus.approved,
        IdCardBadgeStatus.expired,
        IdCardBadgeStatus.rejected,
        IdCardBadgeStatus.revokedLegacy,
        IdCardBadgeStatus.revokedExpired,
        IdCardBadgeStatus.revokedNotMember,
        IdCardBadgeStatus.revokedInactive,
        IdCardBadgeStatus.unknown,
      });
    });

    test('[R6 J14] 확인 불가는 요청 가능으로 세지 않는다 · 일괄 확인 실패는 대상 모두 unknown', () async {
      expect(IdCardHelper.isRequestable(IdCardBadgeStatus.unknown), isFalse);
      expect(IdCardHelper.isRequestable(IdCardBadgeStatus.none), isTrue);
    });
  });
}
