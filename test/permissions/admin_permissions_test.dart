// [A5 PERM] AdminPermissions — 역할 × 권한 × 사업장 범위 × 모름 상태.
//   모름(unknown·error)은 어떤 질의에서도 허용(allowed)으로 열리지 않는다.
import 'package:ALfit/api/api_result.dart';
import 'package:ALfit/models/core/business_member_model.dart';
import 'package:ALfit/models/core/user_model.dart';
import 'package:ALfit/permissions/admin_permissions.dart';
import 'package:ALfit/providers/user_provider.dart';
import 'package:ALfit/services/auth_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

const allowed = PermissionCheck.allowed;
const denied = PermissionCheck.denied;
const unknown = PermissionCheck.unknown;
const error = PermissionCheck.error;

const toOnly = MemberPermissions(canManageTo: true);
const wageOnly = MemberPermissions(canManageWage: true);

AdminPermissions owner(List<String> ids) =>
    AdminPermissions(PermissionFacts(role: AdminRole.owner, uid: 'o', ownedIds: ids));

AdminPermissions superAdmin() => const AdminPermissions(PermissionFacts(role: AdminRole.superAdmin, uid: 's'));

AdminPermissions sub({
  List<String> assigned = const ['A', 'B'],
  Map<String, MemberPermissions> by = const {},
  Map<String, PermissionWatchState> watch = const {},
  bool hydrated = true,
  Set<String> readFailed = const {},
  String? selectedId,
  MemberPermissions? selectedPerms,
  bool selectedLoaded = false,
  bool selectedReadFailed = false,
}) =>
    AdminPermissions(PermissionFacts(
      role: AdminRole.subAdmin,
      uid: 'u',
      assignedIds: assigned,
      byBusiness: by,
      watch: watch,
      hydrated: hydrated,
      readFailedIds: readFailed,
      selectedId: selectedId,
      selectedPerms: selectedPerms,
      selectedLoaded: selectedLoaded,
      selectedReadFailed: selectedReadFailed,
    ));

UserModel user(UserRole role, {List<String>? managed, List<String> assigned = const []}) => UserModel(
      uid: 'x',
      username: 'x',
      name: 'x',
      email: 'x@alfit.local',
      role: role,
      managedBusinessIds: managed,
      subAdminBusinessIds: assigned,
      createdAt: DateTime(2026, 1, 1),
    );

class _NoAuth extends Fake implements AuthService {}

/// UserProvider 의 공개 값만 흉내(구독·읽기 0).
class _FakeUp extends UserProvider {
  _FakeUp(this._user, {this.map = const {}, this.watchMap = const {}, this.loaded = true, this.unresolvedIds = const [],
      this.selected, this.selectedPerms, this.selectedLoaded = false, this.selectedReadFailed = false})
      : super(authService: _NoAuth());
  final UserModel? _user;
  final Map<String, MemberPermissions> map;
  final Map<String, PermissionWatchState> watchMap;
  final bool loaded;
  final List<String> unresolvedIds;
  final String? selected;
  final MemberPermissions? selectedPerms;
  final bool selectedLoaded;
  final bool selectedReadFailed;

  @override
  UserModel? get currentUser => _user;
  @override
  MemberPermissions? permissionsForBusiness(String businessId) => map[businessId];
  @override
  PermissionWatchState permissionWatchStateFor(String businessId) =>
      watchMap[businessId] ?? PermissionWatchState.unknown;
  @override
  bool get subAdminPermissionsLoaded => loaded;
  @override
  ({List<String> allowed, List<String> unresolved}) subAdminBusinessesFor(bool Function(MemberPermissions p) check) =>
      (allowed: const <String>[], unresolved: unresolvedIds);
  @override
  String? get effectiveBusinessId => selected;
  @override
  MemberPermissions? get memberPermissions => selectedPerms;
  @override
  bool get permissionsLoaded => selectedLoaded;
  @override
  bool get selectedPermissionsReadFailed => selectedReadFailed;
}

void main() {
  group('[A5-R] 역할별 규칙', () {
    test('R1 슈퍼관리자 — 모든 사업장·모든 권한 허용 · 범위 = 전체', () {
      final p = superAdmin();
      for (final perm in Perm.values) {
        expect(p.check(perm, 'Z'), allowed);
        expect(p.checkAny(perm), allowed);
      }
      expect(p.check(Perm.manageWage, null), allowed, reason: '슈퍼관리자는 사업장 없이도 허용(서버 early-return)');
      expect(p.scope(Perm.manageTo).isAll, isTrue);
      expect(p.isAdmin && p.isSuperAdmin, isTrue);
    });

    test('R2 사장 — 관리 사업장 전권 · 목록 밖 = 모름(허용 아님) · 사업장 없음 = 모름', () {
      final p = owner(['A', 'B']);
      for (final perm in Perm.values) {
        expect(p.check(perm, 'A'), allowed);
        expect(p.check(perm, 'B'), allowed);
        expect(p.check(perm, 'Z'), unknown, reason: 'managedBusinessIds 는 힌트 — 밖이면 서버가 판단');
        expect(p.can(perm, 'Z'), isFalse);
        expect(p.check(perm, null), unknown);
        expect(p.check(perm, ''), unknown);
      }
      expect(p.scope(Perm.manageTo).ids, ['A', 'B']);
      expect(p.checkMember('A'), allowed);
      expect(p.checkMember('Z'), unknown);
    });

    test('R3 사장 checkAny — 사업장 0 이어도 허용(공고 탭·등록 유도) · scope 는 빈 목록', () {
      final p = owner(const []);
      expect(p.checkAny(Perm.manageTo), allowed);
      expect(p.check(Perm.manageTo, 'A'), unknown);
      expect(p.scope(Perm.manageTo).ids, isEmpty);
    });

    test('R4 일반 근로자 = 거부 · 로그인 전/불러오는 중 = 모름', () {
      const none = AdminPermissions(PermissionFacts(role: AdminRole.none, uid: 'w'));
      expect(none.check(Perm.manageTo, 'A'), denied);
      expect(none.checkAny(Perm.manageTo), denied);
      expect(none.scope(Perm.manageTo).ids, isEmpty);
      expect(none.isAdmin, isFalse);
      const loading = AdminPermissions(PermissionFacts.loading);
      expect(loading.check(Perm.manageTo, 'A'), unknown);
      expect(loading.checkAny(Perm.manageTo), unknown);
      expect(loading.checkMember('A'), unknown);
    });
  });

  group('[A5-S] 서브관리자 — 배정 + 권한 플래그 + 모름', () {
    test('S1 배정 사업장의 플래그대로 · 사업장마다 따로(A 권한이 B 로 새지 않음)', () {
      final p = sub(by: {'A': toOnly, 'B': wageOnly});
      expect(p.check(Perm.manageTo, 'A'), allowed);
      expect(p.check(Perm.manageTo, 'B'), denied);
      expect(p.check(Perm.manageWage, 'A'), denied);
      expect(p.check(Perm.manageWage, 'B'), allowed);
      expect(p.checkMember('A'), allowed);
    });

    test('S2 배정 밖 = 거부(맵에 값이 남아 있어도)', () {
      final p = sub(assigned: ['A'], by: {'A': toOnly, 'C': toOnly});
      expect(p.check(Perm.manageTo, 'C'), denied);
      expect(p.checkMember('C'), denied);
    });

    test('S3 하이드레이션 전 = 모름(거부·허용 아님)', () {
      final p = sub(hydrated: false);
      for (final perm in Perm.values) {
        expect(p.check(perm, 'A'), unknown);
        expect(p.can(perm, 'A'), isFalse);
      }
      expect(p.checkAny(Perm.manageTo), unknown);
      final sc = p.scope(Perm.manageTo);
      expect(sc.ids, isEmpty);
      expect(sc.unresolved, ['A', 'B']);
    });

    test('S4 구독 오류 = error — 옛 허용 값이 남아 있어도 열지 않음', () {
      final p = sub(by: {'A': MemberPermissions.all()}, watch: {'A': PermissionWatchState.error});
      for (final perm in Perm.values) {
        expect(p.check(perm, 'A'), error);
        expect(p.can(perm, 'A'), isFalse);
      }
      expect(p.checkMember('A'), error);
    });

    test('S5 읽기 실패(하이드레이션 뒤) = error · 문서 없음 확인 = 거부', () {
      final p = sub(readFailed: {'A'}, watch: {'B': PermissionWatchState.verified});
      expect(p.check(Perm.manageTo, 'A'), error, reason: '못 읽은 것을 권한 없음으로 말하지 않는다');
      expect(p.check(Perm.manageTo, 'B'), denied, reason: '구독이 문서 없음을 확인 = membership 상실');
      final q = sub(); // 하이드레이션 끝 · 실패 기록 없음 · 맵에 없음 = 문서 없음
      expect(q.check(Perm.manageTo, 'A'), denied);
    });

    test('S6 선택 사업장 값이 맵보다 먼저 와도 쓴다 · 선택 사업장 로드 후 문서 없음 = 거부', () {
      final p = sub(hydrated: false, selectedId: 'A', selectedPerms: toOnly, selectedLoaded: true);
      expect(p.check(Perm.manageTo, 'A'), allowed);
      expect(p.check(Perm.manageTo, 'B'), unknown, reason: '다른 사업장은 여전히 모름');
      final q = sub(hydrated: false, selectedId: 'A', selectedLoaded: true);
      expect(q.check(Perm.manageTo, 'A'), denied);
      final r = sub(hydrated: false, selectedId: 'A', selectedPerms: toOnly, selectedLoaded: false);
      expect(r.check(Perm.manageTo, 'A'), unknown, reason: '선택 사업장 전환 중(아직 안 읽힘)');
    });

    test('S7 사업장 모름(null·빈 값) = 모름 — 선택 사업장으로 조용히 대신하지 않음', () {
      final p = sub(by: {'A': MemberPermissions.all()}, selectedId: 'A', selectedPerms: MemberPermissions.all(), selectedLoaded: true);
      expect(p.check(Perm.manageTo, null), unknown);
      expect(p.check(Perm.manageTo, ''), unknown);
    });

    test('S8 이체 취소 = 급여 권한 + 이체 취소 권한(서버와 같은 순서)', () {
      final p = sub(by: {
        'A': const MemberPermissions(canCancelTransfer: true),
        'B': const MemberPermissions(canManageWage: true, canCancelTransfer: true),
      });
      expect(p.check(Perm.cancelTransfer, 'A'), denied);
      expect(p.check(Perm.cancelTransfer, 'B'), allowed);
    });
  });

  group('[A5-A] 여러 사업장 질의(checkAny · checkAll · scope)', () {
    test('A1 checkAny — 하나라도 허용이면 허용 · 아니면 error > unknown > 거부', () {
      expect(sub(by: {'A': toOnly}, readFailed: {'B'}).checkAny(Perm.manageTo), allowed);
      expect(sub(by: {'A': wageOnly}, readFailed: {'B'}).checkAny(Perm.manageTo), error);
      expect(sub(by: {'A': wageOnly}, hydrated: false).checkAny(Perm.manageTo), unknown);
      expect(sub(by: {'A': wageOnly, 'B': wageOnly}).checkAny(Perm.manageTo), denied);
    });

    test('A2 checkAll — 하나라도 거부면 거부 · 모름이 섞이면 모름 · 빈 목록 = 거부', () {
      final p = sub(by: {'A': wageOnly, 'B': wageOnly});
      expect(p.checkAll(Perm.manageWage, ['A', 'B']), allowed);
      expect(p.checkAll(Perm.manageWage, ['A', 'Z']), denied);
      expect(p.checkAll(Perm.manageWage, const []), denied);
      final q = sub(by: {'A': wageOnly}, readFailed: {'B'});
      expect(q.checkAll(Perm.manageWage, ['A', 'B']), error);
      expect(sub(by: {'A': wageOnly}, readFailed: {'B'}).checkAll(Perm.manageTo, ['A', 'B']), denied,
          reason: '확인된 거부가 모름보다 앞선다');
    });

    test('A3 scope — 허용 / 확인 못 함 / 거부(빠짐) 셋으로', () {
      final p = sub(
        assigned: ['A', 'B', 'C', 'D'],
        by: {'A': toOnly, 'B': wageOnly},
        readFailed: {'C'},
        watch: {'D': PermissionWatchState.error},
      );
      final sc = p.scope(Perm.manageTo);
      expect(sc.ids, ['A']);
      expect(sc.unresolved, ['C', 'D']);
      expect(sc.isAll, isFalse);
    });

    test('A4 모름은 어떤 질의에서도 허용이 아니다(전수)', () {
      final unknowns = [
        sub(hydrated: false),
        sub(by: {'A': MemberPermissions.all(), 'B': MemberPermissions.all()},
            watch: {'A': PermissionWatchState.error, 'B': PermissionWatchState.error}),
        sub(readFailed: {'A', 'B'}),
        const AdminPermissions(PermissionFacts.loading),
      ];
      for (final p in unknowns) {
        for (final perm in Perm.values) {
          for (final id in ['A', 'B', null]) {
            expect(p.check(perm, id).isPending, isTrue, reason: '${p.facts.role} $perm $id');
            expect(p.can(perm, id), isFalse);
          }
          expect(p.checkAny(perm), isNot(allowed));
          expect(p.anyBusiness(perm), isFalse);
          expect(p.checkAll(perm, ['A', 'B']), isNot(allowed));
          expect(p.scope(perm).ids, isEmpty);
        }
      }
    });
  });

  group('[A5-P] Perm · 결과형 다리', () {
    test('P1 라벨 · 플래그 읽기/쓰기 · 급여 끄면 이체 취소도 꺼짐 · 이체 취소 잠금', () {
      expect(Perm.values.map((p) => p.label).toList(), ['공고', '근무자', '급여', '계약서', '이체취소']);
      var m = MemberPermissions.none();
      for (final perm in Perm.values) {
        m = perm.setIn(m, true);
        expect(perm.flagOf(m), isTrue);
      }
      expect(m.toMap(), MemberPermissions.all().toMap());
      m = Perm.manageWage.setIn(m, false);
      expect(m.canCancelTransfer, isFalse);
      expect(Perm.cancelTransfer.lockedIn(m), isTrue);
      expect(Perm.cancelTransfer.lockedIn(MemberPermissions.all()), isFalse);
      expect(Perm.manageTo.lockedIn(MemberPermissions.none()), isFalse);
    });

    test('P2 toApiError — 허용 null · 거부 denied · 모름/실패 transient(다시 시도)', () {
      expect(allowed.toApiError(), isNull);
      expect(denied.toApiError()!.kind, ApiErrorKind.denied);
      expect(unknown.toApiError()!.kind, ApiErrorKind.transient);
      expect(error.toApiError(fn: 'x')!.kind, ApiErrorKind.transient);
      expect(error.toApiError(fn: 'x')!.fn, 'x');
      expect(denied.toApiError()!.code, permissionCheckDeniedCode);
      expect(unknown.toApiError()!.code, permissionCheckPendingCode);
    });
  });

  group('[A5-U] UserProvider 에서 사실 만들기(새 구독·읽기 0)', () {
    test('U1 역할 판별', () {
      expect(PermissionFacts.roleOf(null), AdminRole.unknown);
      expect(PermissionFacts.roleOf(user(UserRole.SUPER_ADMIN)), AdminRole.superAdmin);
      expect(PermissionFacts.roleOf(user(UserRole.BUSINESS_ADMIN, managed: ['A'])), AdminRole.owner);
      expect(PermissionFacts.roleOf(user(UserRole.USER, assigned: ['A'])), AdminRole.subAdmin);
      expect(PermissionFacts.roleOf(user(UserRole.USER)), AdminRole.none);
    });

    test('U2 사장 = managedBusinessIds 그대로', () {
      final p = AdminPermissions.fromUserProvider(_FakeUp(user(UserRole.BUSINESS_ADMIN, managed: ['A'])));
      expect(p.isOwner, isTrue);
      expect(p.check(Perm.manageWage, 'A'), allowed);
      expect(p.check(Perm.manageWage, 'B'), unknown);
    });

    test('U3 서브관리자 = 맵·신선도·하이드레이션·선택 사업장 값 그대로 · 읽기 실패 구분', () {
      final up = _FakeUp(
        user(UserRole.USER, assigned: ['A', 'B', 'C', 'D']),
        map: {'A': toOnly},
        watchMap: {'B': PermissionWatchState.verified, 'D': PermissionWatchState.error},
        unresolvedIds: ['C', 'D'],
        selected: 'A',
        selectedPerms: toOnly,
        selectedLoaded: true,
      );
      final p = AdminPermissions.fromUserProvider(up);
      expect(p.isSubAdmin, isTrue);
      expect(p.facts.readFailedIds, {'C'}, reason: '구독 오류(D)는 watch 가 따로 말한다');
      expect(p.check(Perm.manageTo, 'A'), allowed);
      expect(p.check(Perm.manageTo, 'B'), denied);
      expect(p.check(Perm.manageTo, 'C'), error);
      expect(p.check(Perm.manageTo, 'D'), error);
      expect(p.scope(Perm.manageTo).unresolved, ['C', 'D']);
    });

    test('U4 하이드레이션 전엔 읽기 실패 표시를 만들지 않음(전부 모름)', () {
      final up = _FakeUp(user(UserRole.USER, assigned: ['A']), loaded: false, unresolvedIds: ['A']);
      final p = AdminPermissions.fromUserProvider(up);
      expect(p.facts.readFailedIds, isEmpty);
      expect(p.check(Perm.manageTo, 'A'), unknown);
    });

    testWidgets('U5 of(context) — 등록된 Provider 값 · 등록 없으면 UserProvider 로 만든다 · UserProvider 알림에 따라 바뀐다',
        (tester) async {
      final up = UserProvider(authService: _NoAuth())..debugSetCurrentUser(user(UserRole.BUSINESS_ADMIN, managed: ['A']));
      AdminPermissions? seenProxy;
      AdminPermissions? seenFallback;
      await tester.pumpWidget(ChangeNotifierProvider<UserProvider>.value(
        value: up,
        child: Column(children: [
          ProxyProvider<UserProvider, AdminPermissions>(
            update: (_, u, __) => AdminPermissions.fromUserProvider(u),
            child: Builder(builder: (c) {
              seenProxy = AdminPermissions.of(c);
              return const SizedBox();
            }),
          ),
          Builder(builder: (c) {
            seenFallback = AdminPermissions.of(c);
            return const SizedBox();
          }),
        ]),
      ));
      expect(seenProxy!.check(Perm.manageTo, 'A'), allowed);
      expect(seenFallback!.check(Perm.manageTo, 'A'), allowed);
      up.debugSetCurrentUser(user(UserRole.USER));
      await tester.pump();
      expect(seenProxy!.check(Perm.manageTo, 'A'), denied);
      expect(seenFallback!.check(Perm.manageTo, 'A'), denied);
    });
  });

  group('[R6 J23] 선택 사업장 읽기 성공/실패를 사실로 — selectedLoaded 만으로 거부라 하지 않음', () {
    test('J23-1 반례: 선택 A 로드 끝·값 null·하이드레이션 끝·읽기 실패 {A}·구독 모름 → error(거부 아님)', () {
      final p = sub(selectedId: 'A', selectedLoaded: true, hydrated: true, readFailed: {'A'});
      expect(p.check(Perm.manageTo, 'A'), error);
      expect(p.can(Perm.manageTo, 'A'), isFalse);
    });

    test('J23-2 선택 사업장 읽기 자체가 실패 = error · 하이드레이션 전이어도 error', () {
      expect(sub(selectedId: 'A', selectedLoaded: true, selectedReadFailed: true).check(Perm.manageTo, 'A'), error);
      expect(sub(hydrated: false, selectedId: 'A', selectedLoaded: true, selectedReadFailed: true).check(Perm.manageTo, 'A'),
          error);
      // 옛 선택 값이 남아 있어도 읽기 실패 뒤에는 그 값으로 열지 않는다.
      expect(
          sub(hydrated: false, selectedId: 'A', selectedPerms: toOnly, selectedLoaded: true, selectedReadFailed: true)
              .check(Perm.manageTo, 'A'),
          error);
    });

    test('J23-3 읽기 성공·문서 없음 = 거부 · 실패 뒤 새 verified 문서 없음 = 거부 · 실패 뒤 허용 snapshot = 허용', () {
      expect(sub(selectedId: 'A', selectedLoaded: true).check(Perm.manageTo, 'A'), denied);
      expect(
          sub(selectedId: 'A', selectedLoaded: true, selectedReadFailed: true, readFailed: {'A'},
                  watch: {'A': PermissionWatchState.verified})
              .check(Perm.manageTo, 'A'),
          denied,
          reason: '과거 실패를 새 확인보다 앞세우지 않는다');
      expect(sub(readFailed: {'A'}, by: {'A': toOnly}, watch: {'A': PermissionWatchState.verified}).check(Perm.manageTo, 'A'),
          allowed);
    });

    test('J23-4 Provider 어댑터 — 같은 세 조합', () {
      AdminPermissions of({bool failed = false, List<String> unresolved = const [], Map<String, PermissionWatchState> w = const {},
              Map<String, MemberPermissions> m = const {}}) =>
          AdminPermissions.fromUserProvider(_FakeUp(user(UserRole.USER, assigned: ['A', 'B']),
              selected: 'A', selectedLoaded: true, selectedReadFailed: failed, unresolvedIds: unresolved, watchMap: w, map: m));
      expect(of(unresolved: ['A']).check(Perm.manageTo, 'A'), error, reason: '반례');
      expect(of(failed: true).check(Perm.manageTo, 'A'), error);
      expect(of().check(Perm.manageTo, 'A'), denied, reason: '성공 · 문서 없음');
      expect(of(failed: true, w: {'A': PermissionWatchState.verified}).check(Perm.manageTo, 'A'), denied);
      expect(of(failed: true, unresolved: ['A'], m: {'A': toOnly}).check(Perm.manageTo, 'A'), allowed);
      // 로드 전(selectedLoaded=false)이면 실패 표시는 사실로 옮기지 않는다.
      final pre = AdminPermissions.fromUserProvider(_FakeUp(user(UserRole.USER, assigned: ['A']),
          selected: 'A', selectedLoaded: false, selectedReadFailed: true, loaded: false));
      expect(pre.facts.selectedReadFailed, isFalse);
      expect(pre.check(Perm.manageTo, 'A'), unknown);
    });
  });
}
