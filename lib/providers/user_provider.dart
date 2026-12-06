import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:firebase_auth/firebase_auth.dart';
import '../utils/wage_calculator.dart';
import '../services/insurance_rate_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/core/user_model.dart';
import '../models/core/user_region.dart';
import '../models/core/business_member_model.dart';
import '../models/core/employment_contract_model.dart';
import '../services/business_posting_readiness.dart';
import '../api/api_transport.dart';
import '../services/auth_service.dart';
import '../services/auth/login_gate.dart';
import '../services/member_service.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'notification_provider.dart';
import '../services/fcm_service.dart';
import '../services/firestore_service.dart';
import '../services/session_epoch.dart'; // [F317-SESSION]
import '../utils/navigation_key.dart';
import '../utils/perf_log.dart';
import 'user_snapshot_prefetch.dart';
import '../services/app_check_ready.dart';
import '../services/home_recommend_cache.dart';
import '../utils/sensitive_cache_cleanup.dart';
import '../permissions/admin_permissions.dart' show AdminRole, PermissionFacts;

part 'user_provider_session.dart';

/// [CROSS-DOMAIN-R5.1F.3] 사업장 권한 값의 신선도.
///
/// 권한 bool과 **다른 축**이다. bool은 "무엇이 허용되는가"를, 이것은
/// "그 값이 지금 검증된 것인가"를 말한다.
enum PermissionWatchState {
  /// 아직 한 번도 확인하지 못했다. 거부가 아니다.
  unknown,

  /// 방금 서버 snapshot으로 확인했다. 문서가 없으면 그것도 확인된 사실이다.
  verified,

  /// 확인에 실패했다. 기존 값은 지우지 않지만 검증된 값도 아니다.
  error,
}

/// [CROSS-DOMAIN-R5.1F.3] 권한 판정 결과 — bool 하나로 뭉개지 않는다.
enum PermissionCheck {
  /// 검증된 허용.
  allowed,

  /// 검증된 거부(권한 없음 또는 membership 없음).
  denied,

  /// 아직 모른다 — 거부도, 허용도 아니다.
  unknown,

  /// 확인 실패 — 예전 값이 남아 있을 수 있으나 그것으로 허용하지 않는다.
  error,
}

/// [R5-G] 네 상태를 **화면 표현**으로 옮기는 규칙 — 한 곳에만 둔다.
///
///   메뉴·탭이 bool 하나를 쓰면 "모른다"와 "확인 실패"가 "권한 없음"과 같은
///   모습이 된다. 사용자는 자기 메뉴가 사라진 것을 보고 권한을 빼앗겼다고
///   읽는다. 실제로는 구독이 한 번 끊겼을 뿐일 수 있다.
///
///   그래서 **감추는 것은 확인된 거부일 때뿐**이다. 모르는 동안에는 자리를
///   지키고, 실제 실행은 각 화면의 mutation gate 가 다시 판정한다.
extension PermissionCheckUx on PermissionCheck {
  /// 지금 검증된 허용인가.
  bool get isAllowed => this == PermissionCheck.allowed; // 판정 대기 J42: 시험 전용(앱 호출 0)

  /// 메뉴·탭을 감출 것인가 — 확인된 거부일 때만이다.
  bool get hidesAffordance => this == PermissionCheck.denied;

  /// 아직 확정되지 않았다. 허용으로도 거부로도 쓰지 않는다.
  bool get isPending =>
      this == PermissionCheck.unknown || this == PermissionCheck.error;
}

/// [PERF-L2 · 판정289 §2] 미서명 계약 목록 출처 상태.
///   unknown = 아직 조회하지 않음(로그아웃 직후 포함) · loading = 조회 중 ·
///   loaded = 첫 페이지가 전부 · partial = 더 있음(첫 페이지만 보유) · error = 마지막 조회 실패(이전 목록 유지).
enum PendingContractsStatus { unknown, loading, loaded, partial, error }

class UserProvider with ChangeNotifier {
  final AuthService _authService;

  /// [authService] 는 시험 대역 전용 — 생략하면 운영 구현이다.
  UserProvider({AuthService? authService})
      : _authService = authService ?? AuthService();

  UserModel? _currentUser;
  bool _isLoading = false;
  // signIn/signUp 진행 중임을 표시 — auth 스트림의 null 이벤트가 _isLoading을 리셋하지 않도록 방어
  bool _isSigningIn = false;
  String? _error;
  // 계정 삭제가 끝나지 않은 상태.
  //   S2(user 문서 있음 + accountStatus=deleting)와 S3(user 문서 없음 +
  //   tombstone)을 모두 여기로 모은다. 둘 다 일반 Home 으로 가면 안 되고,
  //   같은 삭제 pipeline 을 재개할 화면으로 가야 한다.
  //   `unknown` 을 `none` 으로 접지 않는다(§27).
  DeletionRecoveryState _deletionRecovery = DeletionRecoveryState.none;
  DeletionRecoveryState get deletionRecovery => _deletionRecovery;
  bool get needsDeletionRecovery =>
      _deletionRecovery != DeletionRecoveryState.none;

  // 하위 관리자 모드
  bool _isAdminMode = false;
  MemberPermissions? _memberPermissions;
  // permissions 로드 완료 여부 (false = 아직 미로드/실패, true = 로드 완료)
  bool _permissionsLoaded = false;
  // [R6 J23] 선택 사업장 권한 읽기가 실패했는가 — `_permissionsLoaded` 는 실패 뒤에도 true 라서
  //   그것만으로 '읽어서 문서 없음'(거부)과 '못 읽음'(확인 실패)을 가르지 못한다.
  bool _selectedPermsReadFailed = false;
  // 다중 사업장 하위관리자: 현재 선택된 사업장 (세션 내 유지)
  String? _selectedSubAdminBusinessId;
  Map<String, String> _subAdminBusinessNames = {};
  Map<String, String> _subAdminBusinessNamesView = const {};

  // [POSTING-V2-02G.1] 배정 사업장별 권한.
  //
  // _memberPermissions는 **선택된 한 사업장**의 권한이라, 배정 전체를 조회하는
  // 공고 목록에는 맞지 않는다. 서버는 mutation마다 대상 사업장의 canManageTo를
  // 보므로 클라이언트도 같은 단위의 truth가 필요하다.
  // 선택-사업장 권한(_memberPermissions)과 listener는 그대로 두고 추가로만 보관한다.
  Map<String, MemberPermissions> _subAdminPermissionsByBusinessView = const {};

  /// 배정 사업장 권한을 한 번이라도 채웠는지.
  ///
  /// false = UNKNOWN(하이드레이션 전/진행 중)이며 "권한 없음"과 **다르다**.
  /// 빈 map을 거부로 읽으면 공고 탭이 잠깐 사라졌다 돌아오고, Shell이 그 사이
  /// 현재 탭을 홈으로 되돌린다.
  bool _subAdminPermissionsLoaded = false;

  /// 지금 map이 담고 있는 사업장 집합 — 재조회 필요 여부 판단용.
  /// 조회에 성공한 사업장만 담는다(실패분은 다음 하이드레이션에서 재시도).
  Set<String> _hydratedPermissionBusinessIds = const {};

  /// [SUBADMIN-SCOPE.40] 마지막 하이드레이션에서 **읽기 자체가 실패한** 사업장.
  ///
  /// map에 없는 사업장은 두 가지다 — member 문서가 없어 확인된 거부, 그리고
  /// 읽지 못해 모르는 것. [_hydratedPermissionBusinessIds]는 둘 다 빼므로
  /// 구별하지 못한다. 공고 목록 범위가 "모름"을 "거부"로 읽어 그 사업장을
  /// 조용히 빼지 않도록 실패만 따로 남긴다.
  Set<String> _permissionReadFailedIds = const {};

  /// [CROSS-DOMAIN-R5.1F.2] **열려 있는 대상 사업장 화면**만의 권한 구독.
  ///
  /// 선택 사업장 listener(_memberPermsSub)는 하나뿐이라, selected=A인 상태에서
  /// target=B 화면(계약 관리·지원자 다이얼로그 등)을 보고 있으면 B의 권한
  /// 회수가 화면에 닿지 않았다. 서버는 막지만 클라이언트에는 stale 권한이 남는다.
  ///
  /// 해결은 "모든 배정 사업장을 상시 구독"이 아니다 — 화면이 살아 있는 동안
  /// **그 사업장 하나만** 본다. 같은 사업장을 여러 surface가 보면 구독은 하나로
  /// 합치고(refcount), 마지막 surface가 닫히면 끊는다. 폴링은 없다.
  /// [CROSS-DOMAIN-R5.1F.4] `sub`가 null이면 **죽은 구독**이다.
  ///
  /// Firestore의 listen 에러는 terminal이다 — 같은 구독이 나중에 snapshot을
  /// 다시 주지 않는다. 그래서 에러가 나면 구독을 끊고 자리를 비워 두되,
  /// refcount(`count`)는 보존한다. 보고 있는 화면 수는 그대로이기 때문이다.
  /// 비어 있는 자리는 "이미 구독 중"이 아니라 "다시 붙일 수 있음"을 뜻한다.
  final Map<String,
          ({StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? sub, int count})>
      _targetPermsSubs = {};

  /// [CROSS-DOMAIN-R5.1F.3] 사업장별 권한 값이 **지금 검증된 것인지**.
  ///
  /// bool 하나로는 "허용"과 "마지막으로 봤을 때 허용이었음"이 구분되지 않는다.
  /// 구독이 에러를 받으면 기존 값을 지우지 않지만(ERROR ≠ NO_PERMISSION),
  /// 그 값을 지금 검증된 허용처럼 쓰면 안 된다 — 그 차이를 여기 담는다.
  Map<String, PermissionWatchState> _permissionWatchStateView = const {};
  // SA-01: switchToAdminMode 경쟁조건 방지용 세대 카운터
  int _switchGeneration = 0;

  // NotificationProvider 연결용
  NotificationProvider? _notificationProvider;

  StreamSubscription? _authSubscription;
  StreamSubscription? _memberPermsSub; // members/{uid} 실시간 권한 감지
  // 위 구독이 **어느 사업장**을 보고 있는지.
  //   구독 대상을 모르면, 배정이 사라진 사업장에 listener가 다시 붙어도
  //   `_memberPermsSub != null`이라는 이유로 그대로 유지된다.
  String? _memberPermsBusinessId;
  bool _disposed = false;
  // Ghost session 방지용 세대 카운터
  // signOut() 또는 새 _loadUserData 호출 시 증가 → in-flight load가 stale 여부를 확인
  int _loadGeneration = 0;

  // 미서명 계약서 목록 (USER 역할만 사용)
  List<EmploymentContractModel> _pendingContracts = [];
  // FCM contractSignRequested 콜백 참조 (등록/해제 쌍 일치를 위해 보관)
  VoidCallback? _contractFcmCallback;

  void setNotificationProvider(NotificationProvider provider) {
    _notificationProvider = provider;
  }

  UserModel? get currentUser => _currentUser;
  bool get isLoading => _isLoading;
  String? get error => _error;
  bool get isLoggedIn => _currentUser != null;

  /// 미서명 계약서 여부 (노란 바 표시용)
  bool get hasPendingContract => _pendingContracts.isNotEmpty;
  int get pendingContractCount => _pendingContracts.length;

  /// 특정 TO에 연결된 미서명 계약서 (출근 차단 확인용)
  /// 서명 대기 계약 중 가장 가까운 근무 한 건.
  ///
  /// 배너는 목록을 펼치지 않는다 — 한 건이면 그 건을, 여러 건이면 가장 이른
  /// 근무를 대표로 보여주고 나머지는 개수로만 말한다.
  /// 근무일이 없는 계약(슬롯 없는 장기)은 대표가 되지 못하므로 뒤로 민다.
  EmploymentContractModel? get nearestPendingContract {
    if (_pendingContracts.isEmpty) return null;
    EmploymentContractModel? best;
    for (final c in _pendingContracts) {
      final d = c.earliestWorkDate;
      if (d == null) continue;
      final bd = best?.earliestWorkDate;
      if (bd == null || d.compareTo(bd) < 0) best = c;
    }
    return best ?? _pendingContracts.first;
  }

  EmploymentContractModel? pendingContractForTo(String toId) {
    if (toId.isEmpty) return null;
    try {
      return _pendingContracts.firstWhere((c) => c.toId == toId);
    } catch (_) {
      return null;
    }
  }

  bool get isAdmin => _currentUser?.isAdmin ?? false;
  bool get isSuperAdmin => _currentUser?.isSuperAdmin ?? false;
  bool get isBusinessAdmin => _currentUser?.isBusinessAdmin ?? false;
  bool get isUser => _currentUser?.isUser ?? false;
  bool get isSubAdmin => _currentUser?.isSubAdmin ?? false;
  String? get businessId => _currentUser?.businessId;

  // 하위 관리자 모드 관련
  bool get isAdminMode => _isAdminMode;
  MemberPermissions? get memberPermissions => _memberPermissions;
  /// permissions 로드 완료 여부 — false이면 아직 로딩 중 또는 로드 실패
  bool get permissionsLoaded => _permissionsLoaded;
  /// [R6 J23] 선택 사업장 권한의 마지막 읽기가 실패했는가(새 정상 snapshot·읽기 성공이 해소).
  bool get selectedPermissionsReadFailed => _selectedPermsReadFailed;
  String? get selectedSubAdminBusinessId => _selectedSubAdminBusinessId;
  Map<String, String> get subAdminBusinessNames => _subAdminBusinessNamesView;

  /// [R6 J13] 서브관리자 선택 사업장·관리자 모드 저장 키 — 계정(uid)별. 옛 기기 단위 키는 처음 한 번 범위 안일 때만 옮기고 지운다.
  static const _kSubAdminLastBizLegacyKey = 'alfit_subadmin_last_biz_id';
  static const _kSubAdminIsAdminModeLegacyKey = 'alfit_subadmin_is_admin_mode';
  static String subAdminLastBizKeyFor(String uid) => '$_kSubAdminLastBizLegacyKey.$uid';
  static String subAdminIsAdminModeKeyFor(String uid) => '$_kSubAdminIsAdminModeLegacyKey.$uid';

  /// [R6 J13] 옛 기기 단위 서브관리자 키 → 이 계정 키(한 번). 선택 사업장은 이 계정 배정 안일 때만 옮긴다 ·
  ///   옛 키는 옮기든 못 옮기든 지운다(다른 계정으로 새지 않게).
  static Future<void> _migrateSubAdminLegacyKeys(SharedPreferences prefs, String uid, List<String> scope) async {
    final legacyBiz = prefs.getString(_kSubAdminLastBizLegacyKey);
    final legacyMode = prefs.getBool(_kSubAdminIsAdminModeLegacyKey);
    if (legacyBiz == null && legacyMode == null) return;
    final bizKey = subAdminLastBizKeyFor(uid);
    final inScope = legacyBiz != null && scope.contains(legacyBiz);
    if (inScope && prefs.getString(bizKey) == null) {
      await prefs.setString(bizKey, legacyBiz);
      final modeKey = subAdminIsAdminModeKeyFor(uid);
      if (legacyMode != null && prefs.getBool(modeKey) == null) await prefs.setBool(modeKey, legacyMode);
    }
    await prefs.remove(_kSubAdminLastBizLegacyKey);
    await prefs.remove(_kSubAdminIsAdminModeLegacyKey);
  }

  /// 관리자 모드로 전환 또는 사업장 변경 (하위 관리자 전용)
  Future<void> switchToAdminMode(String businessId) async {
    if (!isSubAdmin) return;
    // D1-17 수정: 현재 유저의 subAdminBusinessIds에 포함된 사업장만 허용
    if (_currentUser == null || !_currentUser!.subAdminBusinessIds.contains(businessId)) return;

    // SA-01: 세대 카운터 — 연속 탭 또는 toggleAdminMode 호출 시 stale 재개 방지
    final gen = ++_switchGeneration;
    unawaited(HomeRecommendCache.shared.invalidateAll()); // 역할(모드) 전환 — 추천 표시 캐시 폐기

    _selectedSubAdminBusinessId = businessId;
    _memberPermissions = null; // SA-06: stale 권한 즉시 초기화
    _isAdminMode = true;
    _permissionsLoaded = false;
    _selectedPermsReadFailed = false;
    notifyListeners(); // 로딩 상태 즉시 반영

    // 사업장 ID + isAdminMode 모두 저장 (단일/다중 사업장 구분 없이)
    final prefs = await SharedPreferences.getInstance();
    if (_switchGeneration != gen) return; // SA-01: stale-check
    final uid = _currentUser?.uid;
    if (uid != null) {
      await prefs.setString(subAdminLastBizKeyFor(uid), businessId);
      await prefs.setBool(subAdminIsAdminModeKeyFor(uid), true);
    }

    if (uid != null) {
      try {
        final perms = await MemberService().getMemberPermissions(businessId, uid);
        // SA-02: 연속 사업장 탭 시 나중에 완료된 call이 먼저 완료된 call 결과를 덮어쓰는 것 방지
        if (_selectedSubAdminBusinessId != businessId) return;
        if (_switchGeneration != gen) return; // SA-01: stale-check
        _memberPermissions = perms;
        _selectedPermsReadFailed = false;
      } catch (e) {
        debugPrint('❌ permissions 로드 실패: $e');
        _memberPermissions = null;
        _selectedPermsReadFailed = true;
      }
    }
    if (_switchGeneration != gen) return; // SA-01: stale-check
    _permissionsLoaded = true;
    // [POSTING-V2-02G.1] 배정 집합이 그대로면 재조회하지 않는다 —
    // 사업장 전환 자체로 N개를 다시 읽지 않는다. 관리자 모드 최초 진입 등
    // 아직 map이 비어 있는 경우에만 채운다.
    final switchUser = _currentUser;
    if (switchUser != null && uid != null) {
      await _hydrateSubAdminPermissions(switchUser, uid);
      if (_switchGeneration != gen) return;
    }
    // permissions 완료 후 FCM 업데이트 (race condition 방지)
    FCMService().updateAdminStatus(true);
    // 사업장 변경 시 리스너도 새 사업장으로 재연결
    if (uid != null) _startMemberPermsListener(businessId, uid);
    notifyListeners();
  }

  /// businesses/{bizId}/members/{uid} 실시간 리스너 — 관리자가 권한 변경/해제 시 즉시 반영
  void _startMemberPermsListener(String businessId, String uid) => _startMemberPermsListenerImpl(businessId, uid);

  /// 근무자 모드로 복귀 (하위 관리자만 호출 가능)
  void toggleAdminMode() {
    if (!isSubAdmin) return;
    // BUG-001: switchToAdminMode in-flight continuation의 stale 재개 차단
    _switchGeneration++;
    unawaited(HomeRecommendCache.shared.invalidateAll()); // 역할(모드) 전환 — 추천 표시 캐시 폐기
    _isAdminMode = false;
    _permissionsLoaded = false;
    // BUG-6 수정: 근무자 모드 복귀 시 stale 권한 캐시 + 리스너 정리
    _memberPermissions = null;
    _memberPermsSub?.cancel();
    _memberPermsSub = null;
    _memberPermsBusinessId = null;
    FCMService().updateAdminStatus(false);
    // fire-and-forget: 모드 상태 영속 (await 불필요)
    final modeUid = _currentUser?.uid;
    if (modeUid != null) {
      SharedPreferences.getInstance().then((prefs) {
        prefs.setBool(subAdminIsAdminModeKeyFor(modeUid), false);
      });
    }
    notifyListeners();
  }

  /// 현재 유저의 유효한 단일 businessId
  /// - USER(일반 직원): users.businessId (소속 사업장)
  /// - SUB_ADMIN: 선택된 사업장 우선, 없으면 첫 번째
  /// - BUSINESS_ADMIN: null (단일값 없음 — managedBusinessIds 리스트 사용)
  String? get effectiveBusinessId {
    final user = _currentUser;
    if (user == null) return null;
    if (user.isSubAdmin) {
      // SA-04: 제거된 사업장 ID 반환 방지 — subAdminBusinessIds 포함 여부 검증
      final selected = _selectedSubAdminBusinessId;
      if (selected != null && user.subAdminBusinessIds.contains(selected)) {
        return selected;
      }
      return user.subAdminBusinessIds.firstOrNull;
    }
    if (user.isUser) return user.businessId;
    return null;
  }

  /// 관리자 역할 셋(슈퍼 · 사장 · 서브관리자) — UserModel.isAdmin 과 같은 답.
  static bool _isAdminRole(UserModel u) {
    final r = PermissionFacts.roleOf(u);
    return r == AdminRole.superAdmin || r == AdminRole.owner || r == AdminRole.subAdmin;
  }

  // ── [POSTING-V2-02G.1] 사업장별 권한 ──────────────────────────────
  //
  // [R6-C2 · 사실 교정 5] 옛 bool/네 상태 판정 API(can · canForBusiness · canForAnyBusiness · checkForBusiness ·
  // checkCurrentBusiness)는 지웠다 — 판정은 AdminPermissions(PermissionFacts) 한 곳. 여기는 그 장치가 읽는 **사실**만 둔다
  // (permissionsForBusiness · subAdminPermissionsLoaded · permissionWatchStateFor · subAdminBusinessesFor 어댑터).

  /// 배정 사업장 권한 하이드레이션 완료 여부. false면 UNKNOWN(거부 아님).
  bool get subAdminPermissionsLoaded => _subAdminPermissionsLoaded;

  /// 해당 사업장의 권한. 없으면 null(미배정·조회 실패·미하이드레이션).
  MemberPermissions? permissionsForBusiness(String businessId) =>
      _subAdminPermissionsByBusinessView[businessId];

  /// [SUBADMIN-SCOPE.40] 배정 사업장을 [check] 기준으로 나눈다 — 배정 전체를
  /// 한 번에 읽는 목록(공고)의 요청 범위용.
  ///
  /// 서버는 요청한 사업장마다 같은 권한을 보고 하나라도 어긋나면 전부 거절한다.
  /// 그래서 배정 전체를 보내면 권한이 섞인 순간 허용된 사업장까지 못 본다.
  ///
  ///   · allowed    — map에 있고 [check]를 통과. 요청에 넣는다.
  ///   · unresolved — 하이드레이션 전, 읽기 실패, 구독 error. 넣지 않는다.
  ///                  거부가 아니다 — 화면이 "확인하지 못함"으로 말해야 한다.
  ///   · (나머지)   — 확인된 거부. 요청에도, 결과에도 없다.
  ///
  /// SUB_ADMIN이 아니면 호출하지 않는다(소유자·SUPER_ADMIN은 사업장별 권한이 없다).
  ({List<String> allowed, List<String> unresolved}) subAdminBusinessesFor(
    bool Function(MemberPermissions p) check,
  ) {
    final user = _currentUser;
    if (user == null || !user.isSubAdmin) {
      return (allowed: const <String>[], unresolved: const <String>[]);
    }
    final ids = user.subAdminBusinessIds;
    if (!subAdminPermissionsLoaded) {
      return (allowed: const <String>[], unresolved: List.unmodifiable(ids));
    }
    final allowed = <String>[];
    final unresolved = <String>[];
    for (final id in ids) {
      final watch = permissionWatchStateFor(id);
      if (watch == PermissionWatchState.error) {
        unresolved.add(id);
        continue;
      }
      final perms = permissionsForBusiness(id);
      if (perms != null) {
        if (check(perms)) allowed.add(id);
        continue;
      }
      // map에 없다 — 읽지 못한 것이면 모름, 아니면 확인된 거부(문서 없음).
      if (_permissionReadFailedIds.contains(id) &&
          watch != PermissionWatchState.verified) {
        unresolved.add(id);
      }
    }
    return (
      allowed: List.unmodifiable(allowed),
      unresolved: List.unmodifiable(unresolved),
    );
  }

  /// [POSTING-V2-03B.1] 사업장 하나의 권한만 map에 반영한다.
  ///
  /// [perms]가 null이면 membership이 사라진 것으로 보고 entry를 제거하고
  /// hydrated 집합에서도 빼, 다음 하이드레이션이 그 사업장을 다시 확인하게 한다.
  void _setBusinessPermission(String businessId, MemberPermissions? perms) {
    final next =
        Map<String, MemberPermissions>.from(_subAdminPermissionsByBusinessView);
    final hydrated = Set<String>.from(_hydratedPermissionBusinessIds);
    if (perms == null) {
      next.remove(businessId);
      hydrated.remove(businessId);
    } else {
      next[businessId] = perms;
      hydrated.add(businessId);
    }
    _subAdminPermissionsByBusinessView = Map.unmodifiable(next);
    _hydratedPermissionBusinessIds = hydrated;
    // [SUBADMIN-SCOPE.40] snapshot이 왔다 = 이 사업장은 더 이상 "읽기 실패"가 아니다.
    if (_permissionReadFailedIds.contains(businessId)) {
      _permissionReadFailedIds =
          Set<String>.from(_permissionReadFailedIds)..remove(businessId);
    }
  }

  void _setPermissionWatchState(String businessId, PermissionWatchState s) {
    final next = Map<String, PermissionWatchState>.from(_permissionWatchStateView);
    next[businessId] = s;
    _permissionWatchStateView = Map.unmodifiable(next);
  }

  /// [CROSS-DOMAIN-R5.1F.4] 아무도 보고 있지 않을 때만 신선도를 비운다.
  ///
  /// 대상 사업장 구독 하나가 닫혀도 선택 사업장 listener가 같은 사업장을
  /// 보고 있으면 그 값은 여전히 검증된 값이다 — verified를 unknown으로
  /// 되돌리면 멀쩡한 CTA가 "확인 불가"가 된다.
  void _releaseWatchStateIfUnwatched(String businessId) {
    final watchedByTarget = _targetPermsSubs[businessId]?.sub != null;
    final watchedBySelected =
        _memberPermsSub != null && _memberPermsBusinessId == businessId;
    if (watchedByTarget || watchedBySelected) return;
    _clearPermissionWatchState(businessId);
  }

  void _clearPermissionWatchState(String businessId) {
    if (!_permissionWatchStateView.containsKey(businessId)) return;
    final next = Map<String, PermissionWatchState>.from(_permissionWatchStateView);
    next.remove(businessId);
    _permissionWatchStateView = Map.unmodifiable(next);
  }

  /// 이 사업장 권한 값이 지금 검증된 것인지. 구독하지 않는 사업장은 unknown.
  PermissionWatchState permissionWatchStateFor(String businessId) =>
      _permissionWatchStateView[businessId] ?? PermissionWatchState.unknown;

  /// [CROSS-DOMAIN-R5.1F.5] 선택 사업장 권한 전송 상태 — UI 구독용.
  ///
  /// 권한 bool은 그대로인데 신선도만 바뀌는 전이(verified → error)가 있다.
  /// Selector가 bool만 보고 있으면 값이 true→true라 다시 그리지 않는다.
  /// 이 값을 함께 구독해야 그 전이가 화면에 닿는다.
  PermissionWatchState get currentBusinessPermissionHealth {
    final user = _currentUser;
    if (user == null || !user.isSubAdmin) return PermissionWatchState.verified;
    final bizId = _selectedSubAdminBusinessId ?? _memberPermsBusinessId;
    if (bizId == null) return PermissionWatchState.unknown;
    return permissionWatchStateFor(bizId);
  }

  /// [CROSS-DOMAIN-R5.1F.2] 대상 사업장 권한을 화면이 열려 있는 동안만 구독한다.
  ///
  /// 반환값은 해제 함수다 — `dispose`에서 반드시 호출한다. 두 번 불러도 안전하다.
  /// SUB_ADMIN이 아니면(소유자·SUPER_ADMIN·일반 USER) 권한 map 자체가 판정에
  /// 쓰이지 않으므로 구독하지 않고 no-op을 돌려준다 — 불필요한 read를 만들지 않는다.
  ///
  /// 선택 사업장 listener와 **분리돼 있다.** 여기서는 `_memberPermissions`나
  /// 선택 context를 건드리지 않는다. 대상 사업장 판정에 쓰이는 map만 갱신한다 —
  /// A의 권한이 B 화면에 적용되거나 그 반대가 되는 일이 없어야 한다.
  VoidCallback watchBusinessPermissions(String businessId) {
    final user = _currentUser;
    if (businessId.isEmpty || user == null || !user.isSubAdmin) {
      return () {};
    }
    final existing = _targetPermsSubs[businessId];
    if (existing != null) {
      // [R5.1F.4] 자리가 비어 있으면(이전 구독이 에러로 죽었다면) 다시 붙인다.
      //   죽은 구독을 "이미 구독 중"으로 오인하면 그 사업장은 화면이 전부
      //   닫힐 때까지 영영 미검증으로 남는다.
      _targetPermsSubs[businessId] = (
        sub: existing.sub ?? _attachTargetPermsListener(businessId, user.uid),
        count: existing.count + 1,
      );
    } else {
      _targetPermsSubs[businessId] =
          (sub: _attachTargetPermsListener(businessId, user.uid), count: 1);
    }

    var released = false;
    return () {
      if (released) return;
      released = true;
      final cur = _targetPermsSubs[businessId];
      if (cur == null) return;
      if (cur.count <= 1) {
        cur.sub?.cancel();
        _targetPermsSubs.remove(businessId);
        // 더 이상 보고 있지 않으니 "지금 검증됨"도 아니다 — unknown으로 되돌린다.
        _releaseWatchStateIfUnwatched(businessId);
      } else {
        _targetPermsSubs[businessId] = (sub: cur.sub, count: cur.count - 1);
      }
    };
  }

  /// [CROSS-DOMAIN-R5.1F.4] 에러로 죽은 대상 사업장 구독을 다시 붙인다.
  ///
  /// 아무도 보고 있지 않거나(entry 없음) 이미 살아 있으면 아무 일도 하지
  /// 않는다 — 같은 사업장에 구독이 둘 생기지 않는다. refcount는 건드리지
  /// 않는다(보고 있는 화면 수는 변하지 않았다).
  /// 타이머도, 자동 반복도 없다 — 화면의 재시도와 기존 refresh 생명주기만
  /// 이 함수를 부른다.
  void retryBusinessPermissionWatch(String businessId) {
    final user = _currentUser;
    if (user == null || !user.isSubAdmin) return;
    final cur = _targetPermsSubs[businessId];
    if (cur == null || cur.sub != null) return;
    _targetPermsSubs[businessId] = (
      sub: _attachTargetPermsListener(businessId, user.uid),
      count: cur.count,
    );
    // 다시 붙였을 뿐 아직 답을 받지 못했다 — error도 verified도 아니다.
    _setPermissionWatchState(businessId, PermissionWatchState.unknown);
    notifyListeners();
  }

  /// [CROSS-DOMAIN-R5.1F.4] 에러로 죽은 대상 사업장 구독 전부를 다시 붙인다.
  ///
  /// 사용자가 만든 결정적 refresh(당겨서 새로고침·resume·access refresh)에
  /// 얹혀 동작한다. **열려 있는** 사업장만 대상이다 — 배정 전체를 구독하지
  /// 않는다.
  void retryDeadPermissionWatches() {
    final dead = _targetPermsSubs.entries
        .where((e) => e.value.sub == null)
        .map((e) => e.key)
        .toList();
    for (final id in dead) {
      retryBusinessPermissionWatch(id);
    }
  }

  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>
      _attachTargetPermsListener(String businessId, String uid) {
    // 해제 함수와 dispose에서 모두 취소한다. refcount map에 담기므로
    // lint가 취소 경로를 따라가지 못한다.
    // ignore: cancel_subscriptions
    final sub = FirebaseFirestore.instance
        .collection('businesses')
        .doc(businessId)
        .collection('members')
        .doc(uid)
        .snapshots()
        .listen((snap) {
        if (_disposed) return;
        try {
          final data = snap.data();
          // membership이 사라지면 entry를 지운다 — AdminPermissions.check 가 곧바로
          // 거부(문서 없음)로 본다(fail-closed). 선택 사업장 복구 로직은 타지 않는다.
          _setBusinessPermission(
            businessId,
            data == null
                ? null
                : MemberPermissions.fromMap(
                    (data['permissions'] as Map<String, dynamic>?) ?? {}),
          );
          // 지금 보고 있는 사업장이 곧 선택 사업장이면 그 값도 같은 snapshot으로
          // 맞춘다 — 두 자리가 다른 값을 들고 있으면 화면마다 답이 달라진다.
          if (_memberPermsBusinessId == businessId ||
              _selectedSubAdminBusinessId == businessId) {
            _memberPermissions = data == null
                ? null
                : _subAdminPermissionsByBusinessView[businessId];
          }
          // [R5.1F.3] 문서가 없다는 것도 **확인된 사실**이다 — membership 상실은
          //   에러가 아니라 검증된 거부다.
          _setPermissionWatchState(businessId, PermissionWatchState.verified);
          notifyListeners();
        } catch (e) {
          debugPrint('⚠️ [R5.1F.2] target perms 파싱 실패 (권한 유지): $e');
          _setPermissionWatchState(businessId, PermissionWatchState.error);
          notifyListeners();
        }
    }, onError: (e) {
      // 읽기 실패는 권한 없음이 아니다 — 기존 값을 그대로 둔다.
      // 다만 그 값은 더 이상 "검증된 허용"이 아니다(R5.1F.3).
      debugPrint('⚠️ [R5.1F.2] target perms 리스너 에러 ($businessId): $e');
      if (_disposed) return;
      _setPermissionWatchState(businessId, PermissionWatchState.error);
      // [R5.1F.4] Firestore의 listen 에러는 terminal이다 — 이 구독은 다시
      //   snapshot을 주지 않는다. 죽은 구독을 registry에 남겨 두면 다음
      //   watch/retry가 "이미 구독 중"으로 오인한다. 끊고 자리를 비운다.
      //   refcount는 그대로다 — 보고 있는 화면 수는 변하지 않았다.
      _markTargetPermsListenerDead(businessId);
      notifyListeners();
    });
    return sub;
  }

  /// [CROSS-DOMAIN-R5.1F.4] terminal error가 난 구독 자리를 비운다.
  void _markTargetPermsListenerDead(String businessId) {
    final cur = _targetPermsSubs[businessId];
    if (cur == null || cur.sub == null) return;
    cur.sub!.cancel();
    _targetPermsSubs[businessId] = (sub: null, count: cur.count);
  }

  /// 배정 사업장별 권한을 채운다.
  ///
  /// 범위는 **배정 집합**이지 선택 사업장이 아니다 — 사업장을 A→B로 바꿨다고
  /// N개를 다시 읽지 않는다. 배정 집합이 달라졌거나 이전에 실패한 사업장이
  /// 있을 때만 조회한다. 사업장별 try/catch로 한 곳의 실패가 나머지를
  /// 무효로 만들지 않는다(실패한 곳은 fail-closed로 남고 다음 기회에 재시도).
  ///
  /// [force] = true면 이미 채워진 사업장도 다시 읽는다.
  /// 배정 집합은 그대로인데 권한만 바뀐 경우는 캐시 비교로 알 수 없기 때문이다 —
  /// 명시적 access refresh 전용이고 일반 하이드레이션은 기존 최적화를 유지한다.
  Future<void> _hydrateSubAdminPermissions(
    UserModel user,
    String uid, {
    int? gen,
    bool force = false,
  }) async {
    final ids = user.subAdminBusinessIds;
    if (ids.isEmpty) {
      _subAdminPermissionsByBusinessView = const {};
      _hydratedPermissionBusinessIds = const {};
      _permissionReadFailedIds = const {};
      _subAdminPermissionsLoaded = true;
      return;
    }

    final idSet = ids.toSet();
    if (!force &&
        _subAdminPermissionsLoaded &&
        _hydratedPermissionBusinessIds.length == idSet.length &&
        _hydratedPermissionBusinessIds.containsAll(idSet)) {
      return; // 같은 배정 집합이고 전부 성공 — 재조회 없음
    }

    // [SUBADMIN-SCOPE.40] 실패 여부를 함께 들고 온다 — null 은 "문서 없음"(확인된
    //   거부)이고, 읽기 실패와 같은 null 로 섞으면 범위 판정이 둘을 구별하지 못한다.
    final entries = await Future.wait(ids.map((bizId) async {
      try {
        return (id: bizId,
            perms: await MemberService().getMemberPermissions(bizId, uid),
            failed: false);
      } catch (e) {
        debugPrint('⚠️ [02G.1] 사업장 권한 조회 실패 ($bizId): $e');
        return (id: bizId, perms: null, failed: true);
      }
    }));
    if (_disposed) return;
    if (gen != null && _loadGeneration != gen) return;

    final map = <String, MemberPermissions>{};
    final failed = <String>{};
    for (final e in entries) {
      final v = e.perms;
      if (v != null) map[e.id] = v;
      if (e.failed) failed.add(e.id);
    }
    _subAdminPermissionsByBusinessView = Map.unmodifiable(map);
    // 성공한 사업장만 기록 — 실패분은 다음 하이드레이션에서 다시 시도된다.
    _hydratedPermissionBusinessIds = map.keys.toSet();
    _permissionReadFailedIds = failed;
    _subAdminPermissionsLoaded = true;
  }

  /// 선택 사업장 membership만 사라졌을 때의 복구.
  ///
  /// selected business ≠ 관리자 자격이다. 남은 배정이 하나라도 있으면
  /// 관리자 모드를 유지하고 selected context만 정상화한다.
  /// 모든 배정이 사라진 경우에만 기존 정책대로 관리자 모드를 끝낸다.
  Future<void> _recoverFromSelectedMembershipLoss(String lostBusinessId) async {
    final uid = _currentUser?.uid;
    await refreshSubAdminAccessState();
    if (_disposed) return;

    // 서버 재조회가 실패했어도 "이 사업장을 잃었다"는
    //   snapshot으로 **직접 관찰한 사실**이다. canonical scope에서 그것만 지운다.
    //   지역 변수로만 빼면 subAdminBusinessIds에 그대로 남아 Posting READ scope
    //   (02G canonical)가 계속 그 사업장을 포함하고, callableGetAdminTOs가
    //   통째로 거부된다. refresh가 성공했다면 이미 빠져 있어 no-op이다.
    _pruneKnownLostMembership(lostBusinessId);

    final user = _currentUser;
    final remaining = user == null || !user.isSubAdmin
        ? const <String>[]
        : user.subAdminBusinessIds;

    if (remaining.isEmpty) {
      _endAdminMode();
      return;
    }
    // 남은 배정이 있다 — prune으로 selected가 비었을 수 있으므로 정상화한다.
    if (uid != null) _normalizeSelectedContext(uid);
    notifyListeners();
  }

  /// 직접 관찰한 membership 상실만 canonical state에 반영한다.
  ///
  /// 허용: [A,B] − knownLost(B) = [A]
  /// 금지: 서버 조회 실패를 이유로 나머지 배정이나 권한까지 추측해 제거하는 것.
  /// 다음 성공적인 사용자 재조회가 이 로컬 보정을 서버 값으로 덮는다.
  void _pruneKnownLostMembership(String lostBusinessId) {
    final user = _currentUser;
    if (user == null) return;
    if (user.subAdminBusinessIds.contains(lostBusinessId)) {
      _currentUser = user.copyWith(
        subAdminBusinessIds: user.subAdminBusinessIds
            .where((id) => id != lostBusinessId)
            .toList(),
      );
    }
    _setBusinessPermission(lostBusinessId, null);
    if (_selectedSubAdminBusinessId == lostBusinessId) {
      _selectedSubAdminBusinessId = null;
    }
    // 삭제된 문서를 계속 구독하지 않는다. refresh가 stale ids로 여기에
    // 다시 붙였을 수 있다 — _normalizeSelectedContext가 새 대상으로 옮긴다.
    if (_memberPermsBusinessId == lostBusinessId) {
      _memberPermsSub?.cancel();
      _memberPermsSub = null;
      _memberPermsBusinessId = null;
    }
  }

  /// 선택 사업장 context 정상화 — refresh와 복구가 공유한다.
  ///
  /// 새 선택은 effectiveBusinessId의 기존 canonical resolver가 정한다.
  /// listener는 연결 전 cancel이 있어 동시에 살아 있는 구독이 하나를 넘지 않는다.
  void _normalizeSelectedContext(String uid) {
    final active = effectiveBusinessId;
    _memberPermissions =
        active == null ? null : _subAdminPermissionsByBusinessView[active];
    if (active == null) {
      // 남은 배정이 없다 — 어떤 사업장도 구독하지 않는다.
      _memberPermsSub?.cancel();
      _memberPermsSub = null;
      _memberPermsBusinessId = null;
      return;
    }
    // 이미 그 사업장을 보고 있으면 그대로 둔다. 다른 사업장(또는 배정이
    // 사라진 사업장)을 보고 있으면 옮긴다 — _startMemberPermsListener가
    // 연결 전에 이전 구독을 cancel한다.
    if (_memberPermsSub != null && _memberPermsBusinessId == active) return;
    _startMemberPermsListener(active, uid);
    // 저장된 선택 사업장도 새 context로 정렬 — 다음 실행에서 이미 없는
    // 사업장을 복원하려 시도하지 않게 한다.
    SharedPreferences.getInstance().then((prefs) {
      prefs.setString(subAdminLastBizKeyFor(uid), active);
    });
  }

  /// 관리자 모드 종료 — 기존 SM-05 정리 패턴 그대로.
  void _endAdminMode() {
    // 관리 scope가 하나도 없다 — 남은 구독을 정리한다.
    //   (호출 전에 이미 끊겼으면 no-op)
    _memberPermsSub?.cancel();
    _memberPermsSub = null;
    _memberPermsBusinessId = null;
    _memberPermissions = null;
    if (!_isAdminMode) {
      notifyListeners();
      return;
    }
    _isAdminMode = false;
    _permissionsLoaded = false;
    FCMService().updateAdminStatus(false);
    final modeUid = _currentUser?.uid;
    if (modeUid != null) {
      SharedPreferences.getInstance().then((prefs) {
        prefs.setBool(subAdminIsAdminModeKeyFor(modeUid), false);
      });
    }
    notifyListeners();
  }

  /// [POSTING-V2-03B.1] SUB_ADMIN 접근 상태 전체를 서버 기준으로 다시 맞춘다.
  ///
  /// users/{uid}에는 realtime listener가 없고, 선택하지 않은 사업장의 member
  /// 문서에도 listener가 없다. 그래서 다른 관리자·다른 기기가 바꾼 배정과 권한은
  /// 이 명시적 경로로만 따라잡을 수 있다.
  ///
  ///   1. users/{uid} 재조회 → 최신 subAdminBusinessIds
  ///   2. 배정에서 빠진 선택 사업장 정리 (listener도 해제)
  ///   3. 배정 전체 권한 **강제** 재조회 (force: 캐시가 있어도 다시 읽는다 —
  ///      배정은 그대로인데 권한만 바뀐 경우를 캐시 비교로는 알 수 없다)
  ///   4. 남은 사업장 기준으로 선택 사업장 권한·listener 정렬
  ///
  /// 동시 호출은 하나로 합친다 — resume과 당겨서 새로고침이 겹쳐도 read가 두 배가
  /// 되지 않는다. 새 realtime listener는 만들지 않는다.
  Future<void> refreshSubAdminAccessState() {
    final inFlight = _accessRefreshInFlight;
    if (inFlight != null) return inFlight;
    final started = _runSubAdminAccessRefresh();
    _accessRefreshInFlight = started;
    return started.whenComplete(() {
      if (identical(_accessRefreshInFlight, started)) {
        _accessRefreshInFlight = null;
      }
    });
  }

  Future<void>? _accessRefreshInFlight;

  /// [POSTING-V2-03N.1] 관리자 scope를 canonical 값으로 다시 맞춘다 — role 무관.
  ///
  /// Posting 목록은 SUB_ADMIN이면 `subAdminBusinessIds`, BUSINESS_ADMIN이면
  /// `managedBusinessIds`를 scope로 보낸다. 둘 다 런타임에 줄어들 수 있다 —
  /// 전자는 배정 회수, 후자는 사업장 삭제(CF가 `arrayRemove`)나
  /// SUPER_ADMIN의 `adminIds` 변경으로.
  ///
  /// SUB_ADMIN은 기존 [refreshSubAdminAccessState]를 그대로 쓴다(권한 맵까지
  /// 재조회). BUSINESS_ADMIN은 권한 맵이라는 개념이 없으므로 **users 문서 1건**만
  /// 다시 읽는다 — 새 membership 아키텍처를 만들지 않는다.
  /// 동시 호출은 같은 in-flight future로 합친다.
  Future<void> refreshAdminScopeState() {
    final user = _currentUser;
    if (user == null) return Future.value();
    if (user.isSubAdmin) return refreshSubAdminAccessState();
    if (PermissionFacts.roleOf(user) != AdminRole.owner) return Future.value();

    final inFlight = _accessRefreshInFlight;
    if (inFlight != null) return inFlight;
    final started = _reloadCurrentUserDoc();
    _accessRefreshInFlight = started;
    return started.whenComplete(() {
      if (identical(_accessRefreshInFlight, started)) {
        _accessRefreshInFlight = null;
      }
    });
  }

  /// users/{uid} 재조회만 한다. 실패하면 기존 상태를 유지한다 —
  /// 못 읽었다는 이유로 범위를 추측해 줄이지 않는다.
  Future<void> _reloadCurrentUserDoc() async {
    final uid = _currentUser?.uid;
    if (uid == null) return;
    try {
      final doc =
          await FirebaseFirestore.instance.collection('users').doc(uid).get();
      if (_disposed) return;
      // 계정 전환 후 stale 응답이 덮어쓰는 것 방지 (_loadUserData와 동일 방어)
      if (_authService.currentUser?.uid != uid) return;
      final data = doc.data();
      if (doc.exists && data != null) {
        _currentUser = UserModel.fromMap(data, doc.id);
        notifyListeners();
      }
    } catch (e) {
      debugPrint('⚠️ [03N.1] 관리 사업장 갱신 실패: $e');
    }
  }

  Future<void> _runSubAdminAccessRefresh() async {
    final current = _currentUser;
    if (current == null || !current.isSubAdmin) return;
    final uid = current.uid;

    try {
      final doc =
          await FirebaseFirestore.instance.collection('users').doc(uid).get();
      if (_disposed) return;
      // 계정 전환 후 stale 응답이 덮어쓰는 것 방지 (_loadUserData와 동일 방어)
      if (_authService.currentUser?.uid != uid) return;
      final data = doc.data();
      if (doc.exists && data != null) {
        _currentUser = UserModel.fromMap(data, doc.id);
      }
    } catch (e) {
      // 배정을 못 읽었으면 기존 상태를 유지한다 — 추측해서 범위를 줄이지 않는다.
      debugPrint('⚠️ [03B.1] 배정 갱신 실패: $e');
    }

    final refreshed = _currentUser;
    if (_disposed || refreshed == null) return;
    if (!refreshed.isSubAdmin) {
      // 관리자 자격 자체를 잃었다 — 남은 권한 상태를 비운다.
      _memberPermsSub?.cancel();
      _memberPermsSub = null;
    _memberPermsBusinessId = null;
      _memberPermissions = null;
      _clearSubAdminPermissionMap();
      notifyListeners();
      return;
    }

    // 선택 사업장이 배정에서 빠졌으면 선택만 해제한다.
    //   새 선택은 effectiveBusinessId의 기존 canonical resolver가 정한다 —
    //   여기서 별도 ordering 정책을 만들지 않는다(유효하면 유지, 아니면 첫 배정).
    final selected = _selectedSubAdminBusinessId;
    if (selected != null && !refreshed.subAdminBusinessIds.contains(selected)) {
      _selectedSubAdminBusinessId = null;
      _memberPermsSub?.cancel();
      _memberPermsSub = null;
    _memberPermsBusinessId = null;
    }

    await _hydrateSubAdminPermissions(refreshed, uid, force: true);
    if (_disposed) return;

    // 선택 사업장 권한·listener·저장값을 최신 scope로 맞춘다.
    _permissionsLoaded = true;
    _normalizeSelectedContext(uid);
    // [CROSS-DOMAIN-R5.1F.4] terminal error로 죽은 대상 사업장 구독을 이 기회에
    //   다시 붙인다. 열려 있는 화면의 사업장만이고, 타이머는 없다 — 사용자가
    //   만든 refresh(당겨서 새로고침·resume·명시 재시도)에 얹혀 동작한다.
    retryDeadPermissionWatches();
    notifyListeners();
  }

  void _clearSubAdminPermissionMap() {
    _subAdminPermissionsByBusinessView = const {};
    _hydratedPermissionBusinessIds = const {};
    _permissionReadFailedIds = const {};
    _subAdminPermissionsLoaded = false;
  }

  @override
  void dispose() {
    _disposed = true;
    _authSubscription?.cancel();
    _memberPermsSub?.cancel();
    for (final e in _targetPermsSubs.values) {
      e.sub?.cancel();
    }
    _targetPermsSubs.clear();
    if (_contractFcmCallback != null) {
      FCMService().removeUserContractRefreshListener(_contractFcmCallback!);
    }
    super.dispose();
  }

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  // 초기화 - Firebase Auth 상태 리스닝
  void initialize() {
    // [판정281 C281-01] 이번 세션에서 시작한 탈퇴가 BEGIN 뒤 실패하면 삭제 파이프라인이 여기로 알린다.
    AuthService.deletionRecoveryHook = enterDeletionRecovery;
    // [12-06 감사7 F7-05] 다른 기기에서 탈퇴를 시작한 계정 등 — 어떤 호출이든 서버가 탈퇴 진행 중으로 거절하면 재개 화면으로.
    ApiTransport.onAccountDeletionInProgress = () {
      if (!AuthService.deletionPipelineRunning) enterDeletionRecovery(DeletionRecoveryState.required);
    };
    // 앱 재시작 시 Firebase Auth가 토큰을 복원하는 동안 isLoading=true 유지.
    // 이렇게 해야 AuthWrapper가 "isLoggedIn=false" 를 먼저 보여주는 flash를 방지할 수 있다.
    _isLoading = true;

    // [M-1] 외국인 계정 승인 FCM 수신 시 프로필 재로드 콜백 등록
    // pending → active 전환을 앱 재시작 없이 즉시 감지할 수 있도록 FCMService와 연결
    // UserProvider는 앱 수명 동안 유지되므로 refreshUserData는 항상 유효한 콜백
    FCMService().setUserProfileRefreshCallback(refreshUserData);
    _authSubscription = _authService.authStateChanges.listen((User? firebaseUser) async {
      if (_disposed) return;
      // [F317-SESSION] 인증 사용자가 바뀐 순간(계정 전환 · 로그아웃 · 다시 로그인) 세션 세대를 동기로 올린다 —
      //   그 전에 출발한 읽기 묶음 응답·이름 조회가 새 세션의 화면·캐시에 들어가지 않게. 가입 중 이벤트도 같다.
      SessionEpoch.observeAuthUid(firebaseUser?.uid);
      if (firebaseUser != null) {
        final load = _loadUserData(firebaseUser.uid);
        // [LOGIN-INIT-SINGLE] 로그인 버튼 경로 중에 시작된 로드는 signIn 이 합류한다 — 같은 사용자·같은 세션의
        //   두 번째 _loadUserData(사용자 문서·미서명 계약·FCM 재호출)를 만들지 않는다.
        //   _loadUserData 는 첫 await 전에 세대를 올리므로 지금 값이 이 로드의 세대다.
        if (_isSigningIn) {
          _signInLoad = (uid: firebaseUser.uid, gen: _loadGeneration, future: load);
        }
        await load;
      } else {
        _currentUser = null;
        // signIn/signUp 진행 중에 _auth.signOut() 또는 세션 교체로 null 이벤트가 오면
        // _isLoading 을 리셋하지 않는다 — signIn() finally 블록이 정리를 담당한다.
        if (!_isSigningIn) _isLoading = false;
        notifyListeners();
      }
    }, onError: (error) {
      if (_disposed) return;
      debugPrint('❌ Auth 상태 변경 에러: $error');
      if (error.toString().contains('invalid-user-token') ||
          error.toString().contains('user-token-expired')) {
        debugPrint('🔄 토큰 만료 - 자동 로그아웃');
        signOut();
      }
    });
  }

  /// [LOGIN-INIT-SINGLE] 로그인 버튼 경로 중 authStateChanges 가 시작한 로드(같은 진입 한 번).
  ///   signIn 이 합류하고 나면 비운다. 결과를 보관하지 않는다 — 세대가 바뀌면(로그아웃·다른 로드) 쓰지 않는다.
  ({String uid, int gen, Future<void> future})? _signInLoad;

  // 사용자 데이터 로드
  Future<void> _loadUserData(String uid) => _loadUserDataImpl(uid);

  /// homeRegion bootstrap
  /// 신규 USER는 가입 시 homeRegion을 직접 입력 → homeRegion != null → 즉시 return.
  /// 가입 전 기존 사용자(address는 있지만 homeRegion=null)만 address 파싱을 시도한다.
  /// 실패(오프라인·파싱 오류)는 조용히 삼키고 다음 로그인 시 재시도.
  Future<void> _bootstrapHomeRegion(String uid, UserModel user, {required int gen}) async {
    if (user.homeRegion != null) return; // 이미 설정됨
    final addr = user.address;
    if (addr == null || addr.isEmpty) return; // 주소 없음 → skip
    final region = parseKoreanAddress(addr);
    if (region == null) return; // 파싱 실패 → 추천 fallback 동작
    // [PERF-L2] 홈이 먼저 열린다 — 로그아웃·다른 계정 로드 뒤의 늦은 쓰기를 막는다.
    if (_disposed || _loadGeneration != gen || _currentUser?.uid != uid) return;
    try {
      await FirestoreService().updateUserDocument(uid, {'homeRegion': region.toMap()});
      if (_disposed || _loadGeneration != gen) return;
      // _currentUser에 반영 — [PERF-L2] 홈이 이미 열려 있을 수 있으므로 알린다.
      if (_currentUser?.uid == uid) {
        _currentUser = _currentUser!.copyWith(homeRegion: region);
        notifyListeners();
      }
    } catch (e) {
      // 오프라인 또는 일시 네트워크 오류 — 다음 로그인 시 재시도
      debugPrint('⚠️ homeRegion bootstrap 실패 (다음 로그인 시 재시도): $e');
    }
  }

  // 로그인 한 번에 같은 조회(같은 uid·미서명 필터·50건)가 세 번 나갔다
  //   — authStateChanges 와 signIn 이 각자 _loadUserData 를 돌고, 홈 로드가 또 부른다.
  //   **같은 진입**의 호출만 지금 날아가는 요청에 합류한다(완료되면 지운다 — 결과를 보관하지 않는다).
  //   서명·출퇴근 뒤 갱신은 합류하지 않는다: 변경 전에 출발한 응답을 받으면 끝난 계약이 배너에 남는다.
  Future<void>? _pendingContractsInFlight;
  String? _pendingContractsInFlightUid;
  int _pendingContractsSeq = 0;

  /// [PERF-L2 · 판정289 §2] 미서명 계약 목록의 출처 상태 — 홈이 이 조회를 기다리지 않게 되면서
  ///   "아직 모름"과 "없음"이 같은 빈 목록이 됐다. 그 둘을 가른다. 화면 표시(배너)는 그대로다.
  PendingContractsStatus _pendingContractsStatus = PendingContractsStatus.unknown;
  PendingContractsStatus get pendingContractsStatus => _pendingContractsStatus; // 판정 대기 J42: 시험 전용(앱 호출 0)

  /// [PERF-L2] 홈 진입을 막지 않는 부가 초기화 — 오류는 관찰해 남기고, 세대가 바뀐 뒤 끝난 것은 무시한다.
  ///   부가 실패로 전역 로딩을 다시 켜지 않는다.
  void _runAuxInit(int gen, String label, Future<void> Function() task) {
    PerfLog.mark('user.aux.start', () => {'task': label});
    Future<void> f;
    try {
      f = task();
    } catch (e) {
      f = Future<void>.error(e);
    }
    unawaited(f.then((_) {
      if (_disposed || _loadGeneration != gen) return;
      PerfLog.mark('user.aux.done', () => {'task': label, 'ok': true});
    }, onError: (Object e) {
      if (_disposed || _loadGeneration != gen) return;
      debugPrint('⚠️ [$label] 부가 초기화 실패(홈은 계속): $e');
      PerfLog.mark('user.aux.done', () => {'task': label, 'ok': false});
    }));
  }

  /// 시험 전용 — 인증 없이 현재 사용자를 정한다(미서명 계약 갱신 경로 시험).
  @visibleForTesting
  void debugSetCurrentUser(UserModel? user) {
    _currentUser = user;
    notifyListeners();
  }

  /// 미서명 계약서 목록 갱신 — 로그인 시·서명 완료 후 호출
  ///
  /// [joinInFlight] 로그인·홈 로드처럼 같은 진입의 호출만 true.
  Future<void> refreshPendingContracts({bool joinInFlight = false}) {
    final uid = _currentUser?.uid;
    if (uid == null || !isUser) return Future<void>.value();
    final cur = _pendingContractsInFlight;
    if (joinInFlight && cur != null && _pendingContractsInFlightUid == uid) {
      return cur;
    }
    final seq = ++_pendingContractsSeq;
    _pendingContractsStatus = PendingContractsStatus.loading;
    final request = _fetchPendingContracts(uid, seq);
    _pendingContractsInFlight = request;
    _pendingContractsInFlightUid = uid;
    unawaited(request.whenComplete(() {
      if (identical(_pendingContractsInFlight, request)) {
        _pendingContractsInFlight = null;
      }
    }));
    return request;
  }

  Future<void> _fetchPendingContracts(String uid, int seq) async {
    try {
      // [BUNDLE1] 근로자 홈 묶음 함수로 읽는다(같은 응답 · 구서버면 원래 getMyContracts) — 콜드 인스턴스 공유.
      final result = await FirestoreService().getPendingWorkerContracts(uid);
      // 늦은 응답: 그 사이 더 새 조회가 출발했거나 계정이 바뀌었으면 쓰지 않는다.
      if (_disposed || seq != _pendingContractsSeq || _currentUser?.uid != uid) {
        return;
      }
      _pendingContracts = result.items;
      // 첫 페이지(50)만 읽는 선재 한계는 그대로다 — 더 있으면 PARTIAL 로 말한다(전수로 인증하지 않는다).
      _pendingContractsStatus = result.hasMore
          ? PendingContractsStatus.partial
          : PendingContractsStatus.loaded;
      notifyListeners();
    } catch (e) {
      debugPrint('⚠️ 미서명 계약서 조회 실패: $e');
      if (_disposed || seq != _pendingContractsSeq || _currentUser?.uid != uid) return;
      // 이전 목록은 지우지 않는다(기존 동작) — 상태만 ERROR 로 둔다.
      _pendingContractsStatus = PendingContractsStatus.error;
      notifyListeners();
    }
  }

  // 사용자 데이터 새로고침
  Future<void> refreshUserData() async {
    final user = _authService.currentUser;
    if (user != null) {
      await _loadUserData(user.uid);
    }
  }

  /// 임시 Auth flow에서 in-flight _loadUserData 무효화.
  /// 비밀번호 재설정 시트처럼 signInWithCustomToken → 작업 → signOut 패턴에서
  /// _auth.signOut() 직전에 호출해 stale _loadUserData가 ghost state를 설정하지 못하도록 한다.
  /// 전체 signOut() side effect(FCM·SubAdmin·ContractListener 정리)는 발생시키지 않는다.
  void invalidatePendingUserLoads() {
    _loadGeneration++;
  }

  // 로그인
  Future<bool> signIn(String username, String password) => _signInImpl(username, password);

  /// 서버 custom token 으로 로그인한다(카카오 · 가입 완료).
  ///
  ///   아이디 로그인([signIn])과 같은 틀이다 — 로딩 표시 · authStateChanges 로드 합류 · 삭제 재개 예외.
  ///   계정 상태 판정은 [AuthService.signInWithCustomToken] 과 `_loadUserData` 가 [LoginGate] 로 한다.
  Future<bool> signInWithCustomToken(String customToken) => _signInWithCustomTokenImpl(customToken);

  /// 다른 UID(역할 추가로 생긴 계정 등)로 옮긴다.
  ///
  ///   먼저 **기존 로그아웃 경로 전체**([signOut])로 이전 UID 의 알림 · 권한 구독 · FCM 토큰 · 캐시 ·
  ///   관리자 모드 기억을 정리한 뒤 새 토큰으로 들어간다. 두 UID 의 상태가 한순간도 섞이지 않는다.
  Future<bool> switchAccountWithCustomToken(String customToken) async {
    await signOut();
    if (_disposed) return false;
    return signInWithCustomToken(customToken);
  }

  /// [ALFIT-AUTH-KAKAO-ONBOARDING.1 · 판정281 C281-01] 이 세션에서 삭제가 시작(BEGIN)된 뒤 실패했다 —
  ///   앱 gate 를 서버 사실(삭제중/모름)에 맞춘다.
  ///
  ///   users 문서는 실시간 구독이 아니라서(authStateChanges + 단발 읽기) PreData 가 서버를 deleting 으로
  ///   바꿔도 캐시 모델은 active 로 남는다. 그래서 여기서 현재 사용자를 내리고 재개 상태로 바꾼 뒤,
  ///   스택의 일반 화면(설정 · 탈퇴 화면 · 시트)을 모두 걷어내고 AuthWrapper 를 다시 세운다 — AuthWrapper 는
  ///   어떤 일반 화면보다 먼저 삭제 재개 화면을 보인다. 뒤로가기로 일반 화면에 돌아갈 길이 남지 않는다.
  ///   unknown 을 none 으로 접지 않는다(§27). 이미 재개 화면이면 상태만 갱신한다(화면 재구성 0).
  void enterDeletionRecovery(DeletionRecoveryState state) {
    if (state == DeletionRecoveryState.none) return;
    final alreadyRecovering =
        _deletionRecovery != DeletionRecoveryState.none && _currentUser == null;
    _loadGeneration++; // 진행 중 로드가 active 모델을 다시 세우지 못하게
    unawaited(HomeRecommendCache.shared.invalidateAll()); // 탈퇴 재개 진입 — 추천 표시 캐시 폐기
    // 일반 화면용 구독은 끊는다(재개 화면은 쓰지 않는다). 세션·FCM 정리는 파이프라인/로그아웃 몫이다.
    _notificationProvider?.clearUser();
    _memberPermsSub?.cancel();
    _memberPermsSub = null;
    _memberPermsBusinessId = null;
    _currentUser = null;
    _deletionRecovery = state;
    _isAdminMode = false;
    _error = null;
    _isLoading = false;
    notifyListeners();
    if (!alreadyRecovering) redirectToLogin();
  }

  // 로그아웃
  Future<void> signOut() => _signOutImpl();

  // 에러 초기화
  void clearError() {
    _error = null;
    notifyListeners();
  }
  
  /// 서버가 방금 저장(또는 삭제)을 **확정한** 내 서명을 현재 사용자 모델에 반영한다.
  ///
  ///   예전 호출부는 `refreshUserData()`(= `_loadUserData`)로 users 를 통째로 다시 적재했다 — 전역 로딩 표지 ·
  ///   미서명 계약·FCM·지역 보정까지 다시 돌아 서명 하나 바꾸는 데 앱 전체가 다시 준비 상태를 탔다.
  ///   서버(`callableSaveUserSignature`)는 받은 값을 그대로 쓰거나 필드를 지운다 — 같은 값을 여기 둔다.
  ///   쓰기는 여전히 CF 전용이다(이 함수는 서버에 아무것도 쓰지 않는다). 다른 계정이면 반영하지 않는다.
  ///   다음 정식 재조회가 서버 값으로 덮는다.
  void applyConfirmedSignature({required String uid, String? signatureBase64}) {
    final u = _currentUser;
    if (_disposed || u == null || u.uid != uid) return;
    _currentUser = (signatureBase64 == null || signatureBase64.isEmpty)
        ? u.copyWith(clearSignature: true)
        : u.copyWith(signatureBase64: signatureBase64);
    notifyListeners();
  }

  /// 서버(`callableSaveSeal`)가 방금 확정한 내 날인을 현재 모델에 반영한다.
  ///   서버는 `sealBase64`(없으면 null)와 `sealType`(없으면 'stamp')만 쓴다 — 같은 규칙으로 둔다.
  ///   이 함수는 서버에 쓰지 않는다(날인 쓰기는 CF 전용 그대로). 다른 계정이면 반영하지 않는다.
  void applyConfirmedSeal({required String uid, String? sealBase64, required String sealType}) {
    final u = _currentUser;
    if (_disposed || u == null || u.uid != uid) return;
    final has = sealBase64 != null && sealBase64.isNotEmpty;
    _currentUser = has
        ? u.copyWith(sealBase64: sealBase64, sealType: sealType)
        : u.copyWith(clearSeal: true, sealType: 'stamp');
    notifyListeners();
  }

  Future<void> refreshCurrentUser() async {
    if (_currentUser != null) {
      final uid = _currentUser!.uid; // UID 스냅샷 — Firestore 응답 도착 후 재검증
      try {
        final doc = await FirebaseFirestore.instance
            .collection('users')
            .doc(uid)
            .get();

        final data = doc.data();
        if (_disposed) return;
        // signOut 또는 계정 전환 후 stale 응답이 _currentUser를 덮어쓰는 것 방지
        if (_authService.currentUser?.uid != uid) return;
        if (doc.exists && data != null) {
          _currentUser = UserModel.fromMap(data, doc.id);
          // SubAdmin: permissions도 함께 갱신 (서버에서 권한 변경 시 즉시 반영)
          if (_currentUser!.isSubAdmin) {
            final bizId = _selectedSubAdminBusinessId ?? _currentUser!.subAdminBusinessIds.firstOrNull;
            if (bizId != null) {
              try {
                _memberPermissions = await MemberService().getMemberPermissions(bizId, _currentUser!.uid);
                _selectedPermsReadFailed = false;
              } catch (e) {
                debugPrint('⚠️ permissions 갱신 실패: $e');
                _selectedPermsReadFailed = true;
              }
              if (_disposed) return;
            }
            // [POSTING-V2-02G.1] 새 배정 집합을 인지하는 지점 —
            // 사업장별 권한 map도 같은 집합 기준으로 다시 채운다.
            await _hydrateSubAdminPermissions(_currentUser!, _currentUser!.uid);
            if (_disposed) return;
          }
          notifyListeners();
        }
      } catch (e) {
        debugPrint('❌ 사용자 정보 새로고침 실패: $e');
      }
    }
  }

  // TO 즐겨찾기
  bool isFavoriteTo(String toId) =>
      _currentUser?.favoriteToIds.contains(toId) ?? false;

  Future<void> toggleFavoriteTo(String toId) async {
    final user = _currentUser;
    if (user == null) return;

    final wasFav = user.favoriteToIds.contains(toId);
    final updated = wasFav
        ? (List<String>.from(user.favoriteToIds)..remove(toId))
        : [...user.favoriteToIds, toId];

    _currentUser = user.copyWith(favoriteToIds: updated);
    notifyListeners();

    try {
      await FirebaseFirestore.instance.collection('users').doc(user.uid).update({
        'favoriteToIds': wasFav
            ? FieldValue.arrayRemove([toId])
            : FieldValue.arrayUnion([toId]),
      });
    } catch (e) {
      _currentUser = user;
      notifyListeners();
      debugPrint('❌ TO 즐겨찾기 토글 실패: $e');
    }
  }
}