// [A5 PERM 재발 방지 · 2026-12-03] 권한을 화면마다 따로 판정하는 옛 꼴을 막는다.
//
//   규칙(판정은 tools/arch/permission_scan.dart — 전수 목록 a5/inv_permission.tsv 와 같은 스캐너 · 주석·문자열 제외 · 줄 단위):
//     perm_field  — `.canManageTo|Workers|Wage|Contract` · `.canCancelTransfer` · `canManagePostingAnywhere` 직접 읽기
//                   (UserProvider.can/checkCurrentBusiness/checkForBusiness/canForBusiness 의 `(p) => p.canManageX` 포함).
//                   대신 `AdminPermissions.of(context).check(Perm.manageTo, businessId)` · `checkAny` · `scope` · Perm.flagOf/setIn.
//     role_check  — `.isSuperAdmin` · `.isBusinessAdmin` · `.isAdmin` · `== UserRole.X` · `== 'BUSINESS_ADMIN'` 꼴 역할 비교.
//                   대신 `AdminPermissions.role` · `isOwner` · `isSubAdmin` · `isSuperAdmin`.
//                   (가입·로그인 역할 선택 lib/screens/auth · lib/services/auth* · lib/widgets/auth · A1 lib/business_scope 제외)
//     managed_ids — `.managedBusinessIds` 읽기(클라이언트 값 — 인가 근거 아님). 대신 `AdminPermissions.scope` 또는 A1 맥락 scopeIds.
//   판정의 집 lib/permissions/ · 모델 정의 파일은 제외.
//
//   기준선 모드: 현재 위반을 test/arch/baselines/permission.T1.txt + permission.T2.txt(트랙별 · `규칙|파일|개수`)를 합친 값과 **정확히** 비교한다
//     (장치 test/arch/support/arch_baseline.dart · judgment-pending 표식 · 엄격 범위 포함 · R0-T2).
//     · 새 위반(새 파일 · 개수 증가) → 실패.  · 줄었는데 기준선에 남음 → 실패(기준선을 줄인다).
//   ③에서 도메인마다 AdminPermissions 로 옮겨 0 이 되면 줄을 지운다. 빈 기준선 = 엄격 모드.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'support/arch_baseline.dart';

import '../../tools/arch/permission_scan.dart';

/// 줄 단위 검출기라 지점 API 가 없다 — 표식이 겨눈 줄을 지운 사본과의 차이로 J 몫을 가른다.
ArchFileScan scanFileSites(String path, String src) => scanWithCounts(path, src, permissionRuleCounts);

const _homeFile = 'lib/permissions/admin_permissions.dart';

void main() {
  group('[A5-ARCH] 권한 판정 구조 시험(기준선 모드)', () {
    test('ARCH-0a 검출기 — 양성(옛 꼴)', () {
      const src = r'''
class S {
  void a(UserProvider up) {
    if (up.checkCurrentBusiness((p) => p.canManageWage) == PermissionCheck.allowed) {}
    final ok = up.canForBusiness(id,
        (p) => p.canManageTo);
    if (perms.canCancelTransfer && perms.canManageContract) {}
    if (up.canManagePostingAnywhere) {}
    if (user.isBusinessAdmin || user.isSuperAdmin) return;
    if (user.role == UserRole.SUPER_ADMIN) {}
    if (role != 'BUSINESS_ADMIN') {}
    if (roles.contains('SUPER_ADMIN')) {}
    final ids = up.currentUser?.managedBusinessIds ?? [];
  }
}
''';
      expect(permissionRuleCounts('lib/screens/x.dart', src),
          {'perm_field': 4, 'role_check': 4, 'managed_ids': 1});
    });

    test('ARCH-0b 검출기 — 음성(주석·문자열·선언·인자 이름·전달 getter·라벨 case·isSubAdmin)', () {
      const src = r'''
// up.checkCurrentBusiness((p) => p.canManageWage) — 주석은 세지 않는다 · user.isSuperAdmin · managedBusinessIds
/// 문서 주석 p.canManageTo
class S {
  final bool canManageTo;                       // 필드 선언
  S({required this.canManageTo});
  void a() {
    f(canManageWage: wage, managedBusinessIds: ids); // 인자 이름(멤버 읽기 아님)
    final t = 'p.canManageTo · user.isSuperAdmin · .managedBusinessIds'; // 문자열
    if (user.isSubAdmin) {}                     // 범위·라우팅 — 구조 시험 밖(전수 목록만)
    switch (role) { case 'SUPER_ADMIN': return '슈퍼관리자'; }   // 라벨 case
    final x = switch (r) { UserRole.USER => '지원자', _ => '' };
  }
  bool get isSuperAdmin => _currentUser?.isSuperAdmin ?? false; // 전달 getter
}
''';
      expect(permissionRuleCounts('lib/screens/x.dart', src), isEmpty);
    });

    test('ARCH-0d 허용 표식 perm-ok — 표식 줄 · 바로 위 연속 주석 묶음의 다음 코드 줄만 빠진다(J52)', () {
      const src = r'''
void f() {
  // perm-ok: J52 안내 내용 고르기 · 인가 아님
  //   (이어지는 설명 주석)
  if (role == 'BUSINESS_ADMIN') {}
  if (role == 'SUPER_ADMIN') {}
  if (u.isSuperAdmin) {} // perm-ok: 줄 끝 표식
  final ids = u.managedBusinessIds;
}
''';
      expect(permissionRuleCounts('lib/screens/x.dart', src), {'role_check': 1, 'managed_ids': 1},
          reason: '표식 다음 첫 코드 줄과 줄 끝 표식 줄만 빠지고 그 아래 줄은 그대로 센다');
      // 변이: 표식을 지우면 다시 센다 · 빈 줄로 떨어지면 겨누지 않는다
      expect(permissionRuleCounts('lib/screens/x.dart', src.replaceAll('perm-ok:', 'note:')),
          {'role_check': 3, 'managed_ids': 1});
      const gap = r'''
void f() {
  // perm-ok: 떨어진 표식

  if (role == 'BUSINESS_ADMIN') {}
}
''';
      expect(permissionRuleCounts('lib/screens/x.dart', gap), {'role_check': 1});
      // 결정성: 같은 입력 두 번 = 같은 답
      expect(permOkLines(src), permOkLines(src));
      expect(permOkLines(src), {1, 3, 5});
    });

    test('ARCH-0c 제외 파일 — 판정의 집 · 모델 · A1 범위 출처 · 가입 역할 선택', () {
      const src = r'''
void f() {
  if (p.canManageTo && u.isSuperAdmin) {}
  final ids = u.managedBusinessIds;
  if (role == 'BUSINESS_ADMIN') {}
}
''';
      expect(permissionRuleCounts(_homeFile, src), isEmpty);
      expect(permissionRuleCounts('lib/models/core/user_model.dart', src), isEmpty);
      expect(permissionRuleCounts('lib/models/core/business_member_model.dart', src), isEmpty);
      expect(permissionRuleCounts('lib/business_scope/admin_business_context.dart', src), {'perm_field': 1},
          reason: 'A1 은 범위(managedBusinessIds·역할)만 읽는다 — 권한 플래그는 A1 도 직접 읽으면 안 된다');
      expect(permissionRuleCounts('lib/screens/auth/signup/x.dart', src), {'perm_field': 1, 'managed_ids': 1},
          reason: '가입 화면은 역할 선택 비교만 제외');
    });

    registerArchBaselineTests(
      name: 'permission',
      scanFile: scanFileSites,
      fixHint: 'AdminPermissions(lib/permissions/admin_permissions.dart)를 쓰세요',
    );

    // ── [SAME 12-07] 판정 대기 목록(정확 개수) — not_subadmin · assigned_contains · member_perm_query ──
    test('ARCH-6a 판정 대기 검출기 — 양성·음성', () {
      const pos = r'''
class S {
  void a(UserProvider up, UserModel? user) {
    final canSetUp = !isSubAdmin;
    if (!up.isSubAdmin) {}
    if (!(user?.isSubAdmin ?? false)) {}
    if (!context.read<UserProvider>().isSubAdmin) {}
    if (up.currentUser?.isSubAdmin == true) return;
    if (user?.isSubAdmin != true) {}
    final ok = user?.subAdminBusinessIds.contains(id) ?? false;
    final p = await MemberService().getMemberPermissions(bizId, uid);
    final f = MemberService().getMemberPermissions;
  }
}
''';
      expect(permissionPendingCounts('lib/screens/x.dart', pos),
          {'not_subadmin': 6, 'assigned_contains': 1, 'member_perm_query': 2});
      const neg = r'''
// !up.isSubAdmin · subAdminBusinessIds.contains(id) · getMemberPermissions( — 주석
class S {
  void a(UserProvider up, UserModel user) {
    final t = '!up.isSubAdmin';
    if (up.isSubAdmin) { f(); }
    final isSub = user!.isSubAdmin;
    if (perms.isOwner) {}
    final ids = user.subAdminBusinessIds;
  }
}
''';
      expect(permissionPendingCounts('lib/screens/x.dart', neg), isEmpty);
      expect(permissionPendingCounts('lib/services/member_service.dart', 'f() => getMemberPermissions(a, b);'), isEmpty,
          reason: 'lib/services 안 조회는 member_perm_query 밖');
      expect(permissionPendingCounts(_homeFile, pos), isEmpty, reason: '판정의 집 제외');
    });

    test('ARCH-6 판정 대기 현재 지점 == baselines/permission_pending.txt(정확 · 새 지점 0 · 줄면 목록도 줄임)', () {
      final now = <String, int>{};
      for (final e in Directory('lib').listSync(recursive: true)) {
        if (e is! File || !e.path.endsWith('.dart')) continue;
        final path = e.path.replaceAll(r'\', '/');
        permissionPendingCounts(path, e.readAsStringSync()).forEach((r, n) => now['$r|$path'] = n);
      }
      final dups = <String>[];
      final listed = readCountFile('$archBaselineDir/permission_pending.txt', dups: dups);
      expect(dups, isEmpty, reason: dups.join('\n'));
      expect(listed, isNotEmpty, reason: '목록 파일이 없거나 비었다');
      final r = compareExact(listed, now);
      expect(r.added, isEmpty,
          reason: '새 판정 대기 꼴 — AdminPermissions.isOwner · check(perm, id) 를 쓰세요:\n${r.added.join('\n')}');
      expect(r.stale, isEmpty, reason: '줄었거나 해결된 지점이 목록에 남아 있다 — 목록을 현재 값으로 줄이세요:\n${r.stale.join('\n')}');
    });

    test('ARCH-2 판정의 집이 있고 main.dart 가 등록한다', () {
      expect(File(_homeFile).existsSync(), isTrue);
      final main = File('lib/main.dart').readAsStringSync();
      expect(main, contains("import 'permissions/admin_permissions.dart';"));
      expect(main, contains('ProxyProvider<UserProvider, AdminPermissions>'));
    });
  });
}
