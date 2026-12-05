// [R6-T1b · 2026-12-04] 관리자 권한 시험 대역 — AdminPermissions(PermissionFacts.fromUserProvider) 사실 입구.
//
//   옛 대역은 UserProvider.can / canForBusiness / checkForBusiness 를 덮어써 "권한 있음"을 말했다.
//   R6(J20–J25) 뒤 화면은 AdminPermissions 로 묻고, 그 장치는 bool 이 아니라 **사실**을 읽는다:
//     · 사용자(역할) — currentUser · 사장 = managedBusinessIds 안의 사업장만 허용(J25 · 목록 밖 = 모름)
//     · 서브관리자 — 배정(subAdminBusinessIds) · 사업장별 권한 값(permissionsForBusiness) ·
//       구독 상태(permissionWatchStateFor) · 하이드레이션(subAdminPermissionsLoaded) · 선택 사업장 값
//   이 대역은 같은 뜻(허용/거부/확인 실패/모름)을 그 사실로 준다 — 판정을 약하게 만들지 않는다.
import 'package:ALfit/models/core/business_member_model.dart';
import 'package:ALfit/models/core/user_model.dart';
import 'package:ALfit/providers/user_provider.dart';

/// 사장 — [ids] 가 관리 목록(이 목록 안 사업장만 허용).
UserModel ownerFactUser(List<String> ids, {String uid = 'owner-1', String name = '사장'}) => UserModel(
      uid: uid,
      username: uid,
      name: name,
      email: '$uid@test.local',
      role: UserRole.BUSINESS_ADMIN,
      managedBusinessIds: ids,
    );

/// 서브관리자 — [ids] 에 배정.
UserModel subAdminFactUser(List<String> ids, {String uid = 'sub-1', String name = '부관리자'}) => UserModel(
      uid: uid,
      username: uid,
      name: name,
      email: '$uid@test.local',
      role: UserRole.USER,
      subAdminBusinessIds: ids,
    );

/// UserProvider 대역에 섞어 쓰는 사실 입구. [factUser] 와 사업장별 [factPermsFor] · [factWatchFor] 만 정하면 된다.
///   factPermsFor null + watch verified = 확인된 거부(문서 없음) · watch error = 확인 실패 · hydrated false = 모름.
mixin PermFactsDouble on UserProvider {
  UserModel? get factUser;
  MemberPermissions? factPermsFor(String businessId) => null;
  PermissionWatchState factWatchFor(String businessId) => PermissionWatchState.verified;
  bool get factHydrated => true;

  /// 서브관리자의 선택 사업장 — 기본 = 첫 배정 사업장.
  String? get factSelectedId {
    final u = factUser;
    if (u == null || !u.isSubAdmin || u.subAdminBusinessIds.isEmpty) return null;
    return u.subAdminBusinessIds.first;
  }

  @override
  UserModel? get currentUser => factUser;
  @override
  String? get effectiveBusinessId => factSelectedId;
  @override
  MemberPermissions? permissionsForBusiness(String businessId) => factPermsFor(businessId);
  @override
  PermissionWatchState permissionWatchStateFor(String businessId) => factWatchFor(businessId);
  @override
  bool get subAdminPermissionsLoaded => factHydrated;
  @override
  bool get permissionsLoaded => factHydrated;
  @override
  MemberPermissions? get memberPermissions {
    final id = factSelectedId;
    return id == null ? null : factPermsFor(id);
  }
}

/// 권한 맵 짧은 표기 — `perms({'canManageWorkers': true})`.
MemberPermissions perms(Map<String, bool> m) => MemberPermissions.fromMap(m);

/// 네 상태 → 같은 뜻의 사실(권한 값). allowed = 모든 권한 · denied = 권한 없음 · 나머지 = 값 없음.
MemberPermissions? permsOfCheck(PermissionCheck c) => switch (c) {
      PermissionCheck.allowed => MemberPermissions.all(),
      PermissionCheck.denied => MemberPermissions.none(),
      _ => null,
    };

/// 네 상태 → 같은 뜻의 구독 상태. error = 구독 오류 · unknown = 아직 모름 · 나머지 = 확인됨.
PermissionWatchState watchOfCheck(PermissionCheck c) => switch (c) {
      PermissionCheck.error => PermissionWatchState.error,
      PermissionCheck.unknown => PermissionWatchState.unknown,
      _ => PermissionWatchState.verified,
    };

/// 사업장별 네 상태 표로 주는 서브관리자 대역의 공통 몸통([checks] 는 바꿀 수 있다 — 권한 회수·복구 시험).
///   모름(unknown)이 하나라도 있으면 하이드레이션 전으로 둔다(값 있는 사업장의 판정은 그대로).
mixin SubAdminCheckMapDouble on PermFactsDouble {
  Map<String, PermissionCheck> get checks;
  @override
  MemberPermissions? factPermsFor(String businessId) => permsOfCheck(checks[businessId] ?? PermissionCheck.denied);
  @override
  PermissionWatchState factWatchFor(String businessId) => watchOfCheck(checks[businessId] ?? PermissionCheck.denied);
  @override
  bool get factHydrated => !checks.values.contains(PermissionCheck.unknown);
}
