// 관리자 권한 판정 — 앱의 **유일한** 판정 지점.
//
//   질문은 하나다: "이 사람이 **이 사업장**에서 이 일을 할 수 있는가" — `check(Perm, businessId)`.
//   선택 사업장을 묻고 싶으면 A1 `AdminBusinessContext.focusId` 를 넣어 묻는다(선택 전용 판정식 없음).
//   배정 전체 중 하나라도 — `checkAny(Perm)` · 목록 요청 범위 — `scope(Perm)` · 여러 사업장 모두 — `checkAll`.
//
//   규칙(역할별 · 설계 A5_design.md):
//     슈퍼관리자 : 모든 사업장 허용(서버 assertBizAdmin 이 먼저 통과시킨다).
//     사장       : 관리 사업장(managedBusinessIds) 안이면 전권 · 목록 밖이면 **모름**(목록은 앱 표시용 힌트 — 서버가 최종).
//                  checkAny 는 언제나 허용(사업장 0 이어도 공고 탭·등록 유도).
//     서브관리자 : 배정 사업장 + 그 사업장 멤버 문서의 권한 플래그(UserProvider 가 이미 구독하는 값 그대로).
//                  배정 밖 = 거부 · 구독 오류 = error · 아직 못 읽음 = unknown · 읽기 실패 = error · 문서 없음 확인 = 거부.
//     로그인 전·불러오는 중 = unknown · 그 밖 사용자 = 거부.
//   **모름(unknown·error)은 허용이 아니다.** 실행 버튼은 `isAllowed`(검증된 허용)만 연다.
//   메뉴·탭 자리 지키기는 기존 `PermissionCheckUx.hidesAffordance`(확인된 거부일 때만 감춤 · R5-G) 그대로.
//
//   앱 판정은 표시·UX 용이다. 인가는 서버가 대상 사업장 기준으로 다시 한다(CLAUDE.md 정책 4).
//   이 파일은 새 구독·새 읽기를 만들지 않는다 — UserProvider 의 기존 구독 값만 읽는다.
import 'package:flutter/widgets.dart';
import 'package:provider/provider.dart';

import '../api/api_result.dart';
import '../models/core/business_member_model.dart';
import '../models/core/user_model.dart';
import '../providers/user_provider.dart';

export '../providers/user_provider.dart' show PermissionCheck, PermissionCheckUx, PermissionWatchState;

/// 사업장 단위 권한 종류(멤버 문서 permissions 의 다섯 플래그).
enum Perm {
  manageTo('공고'),
  manageWorkers('근무자'),
  manageWage('급여'),
  manageContract('계약서'),

  /// 서버 `callableCancelTransfer` 가 급여 권한 → 이체 취소 권한을 차례로 본다 → 둘 다 있어야 허용.
  cancelTransfer('이체취소');

  const Perm(this.label);

  /// 화면 표시 이름(권한 요약·편집 화면 공용).
  final String label;

  /// 이 권한이 [p] 에서 허용되는가.
  bool allowedBy(MemberPermissions p) => switch (this) {
        Perm.manageTo => p.canManageTo,
        Perm.manageWorkers => p.canManageWorkers,
        Perm.manageWage => p.canManageWage,
        Perm.manageContract => p.canManageContract,
        Perm.cancelTransfer => p.canManageWage && p.canCancelTransfer,
      };

  /// [p] 의 이 플래그 값 그대로(편집 화면용 — 의존 관계 없이).
  bool flagOf(MemberPermissions p) => switch (this) {
        Perm.manageTo => p.canManageTo,
        Perm.manageWorkers => p.canManageWorkers,
        Perm.manageWage => p.canManageWage,
        Perm.manageContract => p.canManageContract,
        Perm.cancelTransfer => p.canCancelTransfer,
      };

  /// 이 플래그를 [v] 로 바꾼 값. 급여 권한을 끄면 이체 취소도 끈다(편집 화면 기존 규칙).
  MemberPermissions setIn(MemberPermissions p, bool v) => switch (this) {
        Perm.manageTo => p.copyWith(canManageTo: v),
        Perm.manageWorkers => p.copyWith(canManageWorkers: v),
        Perm.manageWage =>
          v ? p.copyWith(canManageWage: true) : p.copyWith(canManageWage: false, canCancelTransfer: false),
        Perm.manageContract => p.copyWith(canManageContract: v),
        Perm.cancelTransfer => p.copyWith(canCancelTransfer: v),
      };

  /// 편집 화면에서 이 플래그를 켤 수 없는가(이체 취소는 급여 권한이 먼저).
  bool lockedIn(MemberPermissions p) => this == Perm.cancelTransfer && !p.canManageWage;
}

/// 관리자 역할 — 판정 규칙이 갈리는 단위.
enum AdminRole {
  /// 로그인 전·사용자 문서 불러오는 중. 판정 = unknown.
  unknown,

  /// 관리자 아님(일반 근로자).
  none,

  /// 사업주(BUSINESS_ADMIN).
  owner,

  /// 서브관리자(USER + 배정 사업장 1개 이상).
  subAdmin,

  /// 슈퍼관리자.
  superAdmin,
}

/// 목록 요청 범위 — `ids == null` 이면 전체(슈퍼관리자).
@immutable
class PermScope {
  const PermScope({required this.ids, this.unresolved = const []});

  /// 요청에 넣을 사업장(검증된 허용). null = 전체.
  final List<String>? ids;

  /// 확인하지 못한 사업장 — 요청에서 빼되 거부로 말하지 않는다(화면은 '확인하지 못함').
  final List<String> unresolved;

  bool get isAll => ids == null;
}

/// 판정 입력(한 순간의 사실). UserProvider 의 공개 값으로만 만든다 — 시험은 직접 만든다.
@immutable
class PermissionFacts {
  const PermissionFacts({
    required this.role,
    this.uid,
    this.ownedIds = const [],
    this.assignedIds = const [],
    this.byBusiness = const {},
    this.watch = const {},
    this.hydrated = false,
    this.readFailedIds = const {},
    this.selectedId,
    this.selectedPerms,
    this.selectedLoaded = false,
    this.selectedReadFailed = false,
  });

  final AdminRole role;
  final String? uid;

  /// 사장 관리 사업장(users.managedBusinessIds — 앱 표시용 힌트).
  final List<String> ownedIds;

  /// 서브관리자 배정 사업장(users.subAdminBusinessIds).
  final List<String> assignedIds;

  /// 서브관리자 사업장별 권한(UserProvider 하이드레이션·구독 값).
  final Map<String, MemberPermissions> byBusiness;

  /// 사업장별 구독 신선도(없으면 unknown).
  final Map<String, PermissionWatchState> watch;

  /// 배정 사업장 권한을 한 번이라도 채웠는가.
  final bool hydrated;

  /// 하이드레이션에서 읽기 자체가 실패한 사업장(거부 아님).
  final Set<String> readFailedIds;

  /// 서브관리자 선택 사업장과 그 구독 값(맵보다 먼저 채워질 수 있다).
  final String? selectedId;
  final MemberPermissions? selectedPerms;
  final bool selectedLoaded;

  /// [R6 J23] 선택 사업장 권한 읽기가 실패했다 — selectedLoaded 는 실패 뒤에도 true 라서
  ///   그것만으로 '문서 없음 확인'(거부)으로 삼지 않는다.
  final bool selectedReadFailed;

  static const loading = PermissionFacts(role: AdminRole.unknown);

  static AdminRole roleOf(UserModel? u) {
    if (u == null) return AdminRole.unknown;
    if (u.isSuperAdmin) return AdminRole.superAdmin;
    if (u.isBusinessAdmin) return AdminRole.owner;
    if (u.isSubAdmin) return AdminRole.subAdmin;
    return AdminRole.none;
  }

  /// UserProvider 의 기존 값 그대로 — 새 구독·새 읽기 0.
  factory PermissionFacts.fromUserProvider(UserProvider up) {
    final u = up.currentUser;
    final role = roleOf(u);
    if (u == null) return loading;
    if (role == AdminRole.owner) {
      return PermissionFacts(role: role, uid: u.uid, ownedIds: List.unmodifiable(u.managedBusinessIds));
    }
    if (role != AdminRole.subAdmin) return PermissionFacts(role: role, uid: u.uid);

    final assigned = List<String>.unmodifiable(u.subAdminBusinessIds);
    final selected = up.effectiveBusinessId;
    final ids = {...assigned, if (selected != null) selected};
    final by = <String, MemberPermissions>{};
    final watch = <String, PermissionWatchState>{};
    for (final id in ids) {
      final p = up.permissionsForBusiness(id);
      if (p != null) by[id] = p;
      watch[id] = up.permissionWatchStateFor(id);
    }
    final hydrated = up.subAdminPermissionsLoaded;
    // 하이드레이션 뒤 '확인 못 함' = 구독 오류 ∪ (읽기 실패 · 구독으로 확인 안 됨). 오류는 watch 가 따로 말한다.
    final readFailed = hydrated
        ? up
            .subAdminBusinessesFor((_) => true)
            .unresolved
            .where((id) => watch[id] != PermissionWatchState.error)
            .toSet()
        : const <String>{};
    return PermissionFacts(
      role: role,
      uid: u.uid,
      assignedIds: assigned,
      byBusiness: Map.unmodifiable(by),
      watch: Map.unmodifiable(watch),
      hydrated: hydrated,
      readFailedIds: Set.unmodifiable(readFailed),
      selectedId: selected,
      selectedPerms: up.memberPermissions,
      selectedLoaded: up.permissionsLoaded,
      selectedReadFailed: up.permissionsLoaded && up.selectedPermissionsReadFailed,
    );
  }
}

/// 관리자 권한 판정 하나. 화면은 `AdminPermissions.of(context)` 로 얻는다.
@immutable
class AdminPermissions {
  const AdminPermissions(this.facts);

  factory AdminPermissions.fromUserProvider(UserProvider up) =>
      AdminPermissions(PermissionFacts.fromUserProvider(up));

  /// main.dart 의 `ProxyProvider<UserProvider, AdminPermissions>` 값. 등록이 없는 호스트(시험)는 UserProvider 로 만든다.
  static AdminPermissions of(BuildContext context, {bool listen = true}) {
    try {
      return Provider.of<AdminPermissions>(context, listen: listen);
    } on ProviderNotFoundException {
      return AdminPermissions.fromUserProvider(Provider.of<UserProvider>(context, listen: listen));
    }
  }

  final PermissionFacts facts;

  AdminRole get role => facts.role;
  bool get isSuperAdmin => role == AdminRole.superAdmin;
  bool get isOwner => role == AdminRole.owner;
  bool get isSubAdmin => role == AdminRole.subAdmin;

  /// 관리자 화면 대상인가(사장·서브관리자·슈퍼관리자).
  bool get isAdmin => isSuperAdmin || isOwner || isSubAdmin;

  /// 이 사업장에서 [perm] 을 할 수 있는가 — 네 상태. 사업장을 모르면(null·빈 값) unknown.
  PermissionCheck check(Perm perm, String? businessId) => _check(businessId, perm.allowedBy);

  /// 검증된 허용일 때만 true — 실행 버튼·진입 차단용.
  bool can(Perm perm, String? businessId) => check(perm, businessId) == PermissionCheck.allowed;

  /// 이 사업장 관리자인가(권한 플래그 무관 · 멤버 관계만). 계약 관리·알림 진입의 '관계 없음' 판정용.
  PermissionCheck checkMember(String? businessId) => _check(businessId, (_) => true);

  /// [R6 J20·J22·J25] '지금 보는 사업장'(focus) 단위 질문 — 홈·관리자 셸·탭.
  ///   [focusId] 가 있으면 그 사업장 check(사장 목록 밖 = 모름) · 없으면 서브관리자는 선택 사업장,
  ///   사장·슈퍼관리자는 '전체'(checkAny). 로그인 전·불러오는 중 = 모름(허용 아님 · J22).
  PermissionCheck checkFocus(Perm perm, [String? focusId]) {
    final id = (focusId != null && focusId.isNotEmpty) ? focusId : (isSubAdmin ? facts.selectedId : null);
    return id == null ? checkAny(perm) : check(perm, id);
  }

  /// [R6 J24] 지금 보는 범위의 사업장 id — 서브관리자 = 선택 사업장 하나 · 사장 = 관리 목록(앱 힌트) · 그 밖 = 빈 목록.
  ///   슈퍼관리자 '전체'는 id 목록이 아니라 [scope] 의 null 이다 — 이 목록을 쓰는 reader(관리자 홈 등)는 슈퍼관리자 경로가 아니다.
  List<String> get focusScopeIds => switch (role) {
        AdminRole.subAdmin => [if (facts.selectedId != null) facts.selectedId!],
        AdminRole.owner => facts.ownedIds,
        _ => const <String>[],
      };

  /// 관리 사업장 중 하나라도 [perm] 이 되는가 — 탭·메뉴 노출용.
  PermissionCheck checkAny(Perm perm) {
    switch (role) {
      case AdminRole.unknown:
        return PermissionCheck.unknown;
      case AdminRole.none:
        return PermissionCheck.denied;
      case AdminRole.owner:
      case AdminRole.superAdmin:
        return PermissionCheck.allowed;
      case AdminRole.subAdmin:
        return _fold(facts.assignedIds.map((id) => check(perm, id)), anyAllowed: true);
    }
  }

  bool anyBusiness(Perm perm) => checkAny(perm) == PermissionCheck.allowed;

  /// [ids] 모두에서 [perm] 이 되는가 — 여러 사업장을 한 번에 다루는 화면(통계 등). 빈 목록 = 거부.
  PermissionCheck checkAll(Perm perm, Iterable<String> ids) {
    final list = ids.toList();
    if (list.isEmpty) return PermissionCheck.denied;
    return _fold(list.map((id) => check(perm, id)), anyAllowed: false);
  }

  /// 목록 요청 범위 — 허용된 사업장 · 확인하지 못한 사업장(거부로 빼지 않음). 슈퍼관리자 = 전체(null).
  PermScope scope(Perm perm) {
    switch (role) {
      case AdminRole.superAdmin:
        return const PermScope(ids: null);
      case AdminRole.owner:
        return PermScope(ids: facts.ownedIds);
      case AdminRole.unknown:
      case AdminRole.none:
        return const PermScope(ids: []);
      case AdminRole.subAdmin:
        final allowed = <String>[];
        final unresolved = <String>[];
        for (final id in facts.assignedIds) {
          final c = check(perm, id);
          if (c == PermissionCheck.allowed) {
            allowed.add(id);
          } else if (c.isPending) {
            unresolved.add(id);
          }
        }
        return PermScope(ids: List.unmodifiable(allowed), unresolved: List.unmodifiable(unresolved));
    }
  }

  PermissionCheck _check(String? businessId, bool Function(MemberPermissions) test) {
    switch (role) {
      case AdminRole.unknown:
        return PermissionCheck.unknown;
      case AdminRole.none:
        return PermissionCheck.denied;
      case AdminRole.superAdmin:
        return PermissionCheck.allowed;
      case AdminRole.owner:
        if (businessId == null || businessId.isEmpty) return PermissionCheck.unknown;
        return facts.ownedIds.contains(businessId) ? PermissionCheck.allowed : PermissionCheck.unknown;
      case AdminRole.subAdmin:
        if (businessId == null || businessId.isEmpty) return PermissionCheck.unknown;
        if (!facts.assignedIds.contains(businessId)) return PermissionCheck.denied;
        final w = facts.watch[businessId] ?? PermissionWatchState.unknown;
        if (w == PermissionWatchState.error) return PermissionCheck.error;
        final isSelected = businessId == facts.selectedId && facts.selectedLoaded;
        final selectedOk = isSelected && !facts.selectedReadFailed;
        final p = facts.byBusiness[businessId] ?? (selectedOk ? facts.selectedPerms : null);
        if (p != null) return test(p) ? PermissionCheck.allowed : PermissionCheck.denied;
        // 권한 값이 없다 — 확인해서 없는 것인지, 모르는 것인지 가른다(R6 J23 순서).
        //   ① 구독이 문서 없음을 확인(verified) = 거부 — 과거 읽기 실패보다 새 snapshot 이 앞선다.
        if (w == PermissionWatchState.verified) return PermissionCheck.denied;
        //   ② 읽기 실패(선택 사업장 읽기 · 하이드레이션) = error — selectedLoaded 만으로 거부라 하지 않는다.
        if (isSelected && facts.selectedReadFailed) return PermissionCheck.error;
        if (facts.readFailedIds.contains(businessId)) return PermissionCheck.error;
        //   ③ 선택 사업장을 읽었고 문서가 없다 = 거부 · 아직 못 채움 = 모름.
        if (isSelected) return PermissionCheck.denied;
        if (!facts.hydrated) return PermissionCheck.unknown;
        return PermissionCheck.denied;
    }
  }

  /// 여러 판정 접기. anyAllowed: 하나라도 허용이면 허용 · 아니면: 하나라도 거부면 거부.
  /// 남은 경우 error > unknown > (anyAllowed ? denied : allowed).
  static PermissionCheck _fold(Iterable<PermissionCheck> cs, {required bool anyAllowed}) {
    var sawError = false, sawUnknown = false;
    for (final c in cs) {
      switch (c) {
        case PermissionCheck.allowed:
          if (anyAllowed) return PermissionCheck.allowed;
        case PermissionCheck.denied:
          if (!anyAllowed) return PermissionCheck.denied;
        case PermissionCheck.error:
          sawError = true;
        case PermissionCheck.unknown:
          sawUnknown = true;
      }
    }
    if (sawError) return PermissionCheck.error;
    if (sawUnknown) return PermissionCheck.unknown;
    return anyAllowed ? PermissionCheck.denied : PermissionCheck.allowed;
  }
}

/// 권한 판정을 화면 오류 표시(`ApiErrorView`·토스트)로 잇는다.
///   허용 = null · 거부 = 권한 없음(denied) · 모름/확인 실패 = 일시(transient · '다시 시도') — 허용으로 열지 않는다.
///   code 는 앱이 만든 값(서버 코드 아님 — A4 의 timeout·offline 처럼): [permissionCheckDeniedCode] · [permissionCheckPendingCode].
const permissionCheckDeniedCode = 'app-permission-denied';
const permissionCheckPendingCode = 'app-permission-pending';

extension PermissionCheckApiError on PermissionCheck {
  /// [R6 J25] 실행을 막을 때의 안내 — 확인된 거부만 [deniedMessage] · 모름/확인 실패는 '권한 없음'으로 단정하지 않는다.
  String? blockedMessage(String deniedMessage) => switch (this) {
        PermissionCheck.allowed => null,
        PermissionCheck.denied => deniedMessage,
        PermissionCheck.unknown || PermissionCheck.error => '권한을 확인하지 못했어요. 잠시 뒤 다시 시도해 주세요',
      };

  ApiError? toApiError({String? fn}) {
    if (this == PermissionCheck.allowed) return null;
    final denied = this == PermissionCheck.denied;
    return ApiError(
      kind: denied ? ApiErrorKind.denied : ApiErrorKind.transient,
      code: denied ? permissionCheckDeniedCode : permissionCheckPendingCode,
      fn: fn,
    );
  }
}

/// [R6 J26] 권한 요약 라벨 — 같은 focus 의 **현재 허용**만(이체취소 = 급여 AND 이체취소 · 서버 callableCancelTransfer 와 같은 식).
///   모름·확인 실패인 권한은 '지금 할 수 있다'고 적지 않는다.
List<String> permissionSummaryLabels(AdminPermissions perms, [String? focusId]) => [
      for (final p in Perm.values)
        if (perms.checkFocus(p, focusId) == PermissionCheck.allowed) p.label,
    ];
