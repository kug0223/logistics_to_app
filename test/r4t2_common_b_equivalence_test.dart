// [R4-T2 · 2026-12-04] 공용 화면·입력 B 정리의 '화면 출력 그대로' 증명.
//   ① 하드 색 → AppColors 토큰: 바꾼 토큰이 예전 리터럴과 같은 값(값이 다르면 J38 표식으로 남겼다).
//   ② 일정 화면 수입 문구: 예전 NumberFormat('#,###') + '원' == Money.won(음수·0·큰 수 포함).
//   ③ 일정 화면 필터 빈 상태: 예전 `_selectedFilter == confirmed ? '확정' : '대기'` == 표의 짧은 이름(필터 값은 confirmed·pending 둘).
//   ④ 도움말 화면 관리자 판정: 예전 role == BUSINESS_ADMIN || SUPER_ADMIN == PermissionFacts.roleOf(owner·superAdmin).
import 'package:ALfit/models/core/application_model.dart' show AppStatus;
import 'package:ALfit/models/core/user_model.dart';
import 'package:ALfit/permissions/admin_permissions.dart';
import 'package:ALfit/presentation/money_format.dart';
import 'package:ALfit/presentation/status_tables.dart';
import 'package:ALfit/theme/app_colors.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';

UserModel _u(UserRole role, {List<String> sub = const []}) => UserModel(
      uid: 'u1', username: 'u1', name: '이름', email: 'u1@test.local', role: role,
      subAdminBusinessIds: sub,
    );

void main() {
  test('하드 색 → 같은 값 토큰', () {
    expect(AppColors.surface, Colors.white);
    expect(AppColors.textOnDark, Colors.white);
    expect(AppColors.surface.withValues(alpha: 0.07), Colors.white.withValues(alpha: 0.07));
    expect(AppColors.textOnDark.withValues(alpha: 0.75), Colors.white.withValues(alpha: 0.75));
  });

  test('수입 문구 NumberFormat(#,###)+원 == Money.won', () {
    final old = NumberFormat('#,###');
    for (final n in [0, 7, 999, 1000, 12345, 1234567, -1500, 2147483647]) {
      expect(Money.won(n), '${old.format(n)}원', reason: '$n');
    }
  });

  test('필터 빈 상태 짧은 이름 == 예전 삼항', () {
    for (final f in [AppStatus.confirmed, AppStatus.pending]) {
      final old = f == AppStatus.confirmed ? '확정' : '대기';
      expect(StatusPresentations.application[f]?.short ?? '대기', old, reason: f);
    }
  });

  test('도움말 관리자 판정 == 예전 역할 비교', () {
    for (final r in UserRole.values) {
      for (final sub in const [<String>[], ['b1']]) {
        final u = _u(r, sub: sub);
        final old = r == UserRole.BUSINESS_ADMIN || r == UserRole.SUPER_ADMIN;
        final role = PermissionFacts.roleOf(u);
        expect(role == AdminRole.owner || role == AdminRole.superAdmin, old, reason: '$r $sub');
      }
    }
    // 사용자 문서가 없으면(null) 예전 role == null → false · 지금 unknown → false.
    final none = PermissionFacts.roleOf(null);
    expect(none == AdminRole.owner || none == AdminRole.superAdmin, isFalse);
  });
}
