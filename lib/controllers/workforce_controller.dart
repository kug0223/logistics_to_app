import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/ui/admin_to_list_ui_models.dart';
import '../models/core/to_model.dart';
import '../models/core/user_model.dart';
import '../models/core/work_detail_data.dart';
import '../providers/user_provider.dart';
import '../permissions/admin_permissions.dart';
import '../services/firestore_service.dart';
import '../services/read_bundle_hub.dart'; // [F317-INVALIDATION]
import '../services/to_lookup.dart'; // [bundle7] 공고 단건 — 권한 거절 / 일시 실패 구분
import '../utils/close_state_utils.dart';
import '../utils/format_helper.dart';
import '../time/time.dart';

/// [POSTING-V2-02B.2] mutation이 일어난 화면.
///
/// 자기 화면은 이미 성공 콜백으로 local refresh를 끝냈으므로,
/// global invalidation으로 자기 자신을 다시 갱신하지 않는다.
enum AdminMutationOrigin { home, jobs, workforce }

/// [R8-P4.1] 공고 하나만 다시 읽은 결과.
///
/// 저장은 이미 성공한 뒤에 도는 갱신이므로, 실패를 "저장 실패"로 말하면 안 된다.
/// 호출부가 문구를 고를 수 있도록 결과를 구분해서 돌려준다.
enum TOGroupRefreshOutcome {
  /// 최신 상태로 교체됨
  refreshed,

  /// 문서가 없어졌다 — 목록에서 제거했다 (읽기 실패와 구분된 뒤에만 이 값)
  removed,

  /// 읽지 못했다 — 기존 목록을 그대로 둔다 (ERROR ≠ EMPTY)
  failed,

  /// 읽기 권한 거절 — 기존 목록을 그대로 둔다(failed 와 같은 행동).
  ///   호출부는 '다시 하면 된다'를 약속하지 않고 지금 볼 수 없다는 사실만 말한다.
  denied,

  /// 더 최신 갱신이 이미 돌았다 — 이 결과는 버린다
  superseded,

  /// 현재 목록에 없는 공고 (필터에 걸렸거나 아직 안 실림)
  notInList,
}

/// [SUBADMIN-SCOPE.40] 공고 권한을 확인하지 못해 물을 사업장이 하나도 없다.
///
/// 거부도, 0건도 아니다. 목록 화면은 이것을 `loadError`로 받아
/// "권한을 확인하지 못함 + 다시 시도"로 보인다. 다시 시도는 권한을 먼저 다시 읽는다.
class PostingScopeUnresolved implements Exception {
  const PostingScopeUnresolved(this.businessIds);

  /// 확인하지 못한 사업장.
  final List<String> businessIds;

  @override
  String toString() => 'PostingScopeUnresolved(${businessIds.length})';
}

/// 리스트·캘린더 뷰가 공유하는 단일 데이터 소스
///
/// 두 뷰는 이 컨트롤러의 [items]를 읽기만 한다.
/// 수정·삭제·확정 등 모든 데이터 변경 후에는 [reload]를 호출하면
/// 두 뷰가 동시에 갱신된다.
class WorkforceController extends ChangeNotifier {
  /// [R7-4 §3C] 감사용 최소 seam.
  ///
  ///   `refreshGroup` 의 세대 토큰·stale 판정·목록 교체를 **실제 controller
  ///   에서** 돌려 보려면, 그 두 번의 서버 읽기만 갈아끼울 수 있으면 된다.
  ///   새 상태 엔진을 만들지 않는다 — 읽기 지점 두 개를 주입 가능하게 할 뿐이고,
  ///   주지 않으면 기존과 똑같이 [FirestoreService] 를 쓴다.
  WorkforceController({
    Future<({TOModel? to, bool failed})> Function(String toId)? loadTO,
    Future<TOLookup> Function(String toId)? loadTOLookup,
    Future<FlexSlotLoad> Function(String toId, {TOModel? masterTO})? loadSlots,
    Future<Map<String, dynamic>> Function(
      TOModel to, {
      String? slotId,
      List<WorkDetailData>? slotWorkDetails,
    })? loadWorkDetailStats,
  })  : _loadTOOverride = loadTO,
        _loadTOLookupOverride = loadTOLookup,
        _loadSlotsOverride = loadSlots,
        _loadWorkDetailStatsOverride = loadWorkDetailStats;

  final Future<({TOModel? to, bool failed})> Function(String toId)?
      _loadTOOverride;

  /// [bundle7] 이유까지 주는 읽기 대역(권한 거절 검증용). 주면 [_loadTOOverride] 보다 먼저 쓴다.
  final Future<TOLookup> Function(String toId)? _loadTOLookupOverride;
  final Future<FlexSlotLoad> Function(String toId, {TOModel? masterTO})?
      _loadSlotsOverride;

  /// [R7-6 §5] 날짜 타일을 고르면 이 읽기가 돈다 — 사용자 재현 경로의 owner 다.
  final Future<Map<String, dynamic>> Function(
    TOModel to, {
    String? slotId,
    List<WorkDetailData>? slotWorkDetails,
  })? _loadWorkDetailStatsOverride;

  // [R7-4 §3C] lazy — 주입된 경우 `FirebaseFirestore.instance` 를 건드리지 않는다.
  FirestoreService? _serviceOrNull;
  FirestoreService get _service => _serviceOrNull ??= FirestoreService();

  /// [bundle7] 못 읽은 이유(권한 거절 / 일시 실패)까지. 주입 대역(예전 모양)은 '못 읽음 = 일시 실패'.
  Future<TOLookup> _readTO(String toId) {
    final l = _loadTOLookupOverride;
    if (l != null) return l(toId);
    final o = _loadTOOverride;
    if (o != null) return o(toId).then(TOLookup.fromLegacy);
    return _service.getTOLookup(toId);
  }

  Future<FlexSlotLoad> _readSlots(String toId, {TOModel? masterTO}) =>
      _loadSlotsOverride?.call(toId, masterTO: masterTO) ??
      _service.loadFlexSlots(toId, masterTO: masterTO);

  /// [R7-4 §3C] 테스트에서 목록 초기 상태를 세운다. production 경로가 아니다.
  @visibleForTesting
  void seedItemsForTest(List<TOGroupItem> items) {
    _items = List<TOGroupItem>.of(items);
  }

  /// [U304b-D] 테스트에서 '한 번 성공적으로 읽은' 목록을 세운다(선택적으로 마지막 읽기 실패 표시).
  ///   production 경로가 아니다 — 홈 공고 현황의 성공·빈·실패·이전 값 상태를 위젯으로 검증한다.
  @visibleForTesting
  void seedLoadedForTest(List<TOGroupItem> items, {Object? loadError}) {
    _items = List<TOGroupItem>.of(items);
    _hasLoadedOnce = true;
    _loadError = loadError;
    notifyListeners();
  }

  List<TOGroupItem> _items = [];
  bool _isLoading = false;
  bool _disposed = false;
  final Set<String> _loadingGroupIds = {};

  // ── [POSTING-V2-01B] ERROR != EMPTY ─────────────────────────────────
  // 조회 실패를 '결과 0건'으로 커밋하지 않는다. 실패는 별도 상태로 남기고
  // items는 건드리지 않는다 — refresh 실패가 기존 목록을 지우면 그것도 empty다.
  //
  // 소비자 계약:
  //   isLoading == true                    → LOADING
  //   loadError != null && items.isEmpty   → ERROR (본문 전체)
  //   loadError != null && items.isNotEmpty→ 마지막 성공 데이터 + 실패 알림
  //   loadError == null && items.isEmpty   → 정상 EMPTY
  //   loadError == null && items.isNotEmpty→ SUCCESS
  Object? _loadError;
  final Set<String> _groupDetailErrorIds = {};

  /// 마지막 목록 조회 실패. 성공하면 반드시 null로 돌아간다.
  Object? get loadError => _loadError;

  // ── [POSTING-V2-03P.1] NOT LOADED != TRUE EMPTY ─────────────────────
  //
  // 생성 직후 상태(items=[] · isLoading=false · loadError=null)는 "성공적으로
  // 조회했는데 0건"과 글자 그대로 같았다. 그래서 첫 load가 시작되기 전 프레임이
  // ROOT_EMPTY로 그려졌고, 소비자는 "아직 안 불러왔다"를 말할 방법이 없었다.
  bool _hasLoadedOnce = false;
  bool _lastSuccessfulWasEmpty = false;

  /// canonical 공고 목록을 **한 번이라도 성공적으로** 받아본 적이 있는가.
  /// 실패만 한 첫 시도는 여기 포함되지 않는다.
  bool get hasLoadedOnce => _hasLoadedOnce;

  /// 마지막 **성공** 스냅샷이 0건이었는가.
  ///
  /// 이것이 필요한 이유: items가 0이라는 사실만으로는 "서버가 확인해 준 0건"과
  /// "회수 prune 직후 재조회 중이라 잠시 0"을 구분할 수 없다. 후자를
  /// ROOT_EMPTY로 확정하면 관리자에게 "공고가 없습니다"를 잘못 말하게 된다.
  bool get lastSuccessfulWasEmpty => _lastSuccessfulWasEmpty;

  // [POSTING-V2-03P.1] _loadError는 재시도 시작 시 지워진다(01B). 이전에는 그
  //   사이 본문이 통째로 LoadingWidget이었으므로 stale 데이터가 화면에 없었다.
  //   이제 새로고침 중에도 기존 카드를 유지하므로, 그 창 동안 실패로 낡아 있던
  //   데이터가 아무 표시 없이 최신인 것처럼 보인다. 재시도 결과가 나오기 전까지
  //   "아직 최신이 아니다"는 여전히 참이므로 그 사실을 따로 들고 있는다.
  bool _lastLoadFailed = false;

  /// 마지막으로 **끝난** 조회가 실패했는가. 재시도가 시작돼도 내려가지 않고,
  /// 다음 성공에서만 내려간다.
  bool get lastLoadFailed => _lastLoadFailed;

  /// 특정 공고의 슬롯/상세 조회가 실패한 상태인지 여부.
  bool hasGroupDetailError(String groupId) =>
      _groupDetailErrorIds.contains(groupId);

  // ── [POSTING-V2-02B.2] Cross-entry mutation invalidation ─────────────
  //
  // dataRevision은 **성공한 business mutation** 전용 신호다.
  //
  // 이전에는 reload()가 revision을 올렸는데, reload()는 FCM·앱 복귀·
  // 당겨서 새로고침·에러 재시도에서도 호출된다. 그래서 데이터가 바뀌지 않았는데도
  // 다른 탭이 로드됐고, FCM 1건이 Jobs·Workforce를 각각 두 번 로드시킬 수 있었다.
  // 세 화면 모두 자기 FCM 콜백과 자기 resume 옵저버를 이미 갖고 있어
  // 그 cross-sync는 처음부터 중복이었다.
  //
  // 이제 producer는 notifyDataChanged() 하나뿐이고, 서버 write 성공 이후에만 호출된다.
  // consumer는 load()로 갱신한다 — load()는 revision을 올리지 않으므로 루프가 없다.
  //
  // origin: mutation이 일어난 화면. 그 화면은 이미 자기 성공 콜백으로 갱신을
  // 끝냈으므로 자기 신호를 무시한다. Home full refresh는 2 callable + 약 4N query라
  // 자기 mutation마다 한 번 더 지불할 이유가 없다.
  static int _globalReloadCounter = 0;
  static final ValueNotifier<int> dataRevision = ValueNotifier<int>(0);
  static AdminMutationOrigin? _lastMutationOrigin;

  /// 가장 최근 [dataRevision] 증가를 유발한 화면.
  /// ValueNotifier는 동기 통지이므로 리스너는 자기 차례의 origin을 정확히 읽는다.
  static AdminMutationOrigin? get lastMutationOrigin => _lastMutationOrigin;

  /// 성공한 business mutation을 관련 화면에 알린다.
  ///
  /// 반드시 **서버 write 성공 이후**에만 호출한다.
  /// [origin] 화면은 이 신호를 무시하므로, 자기 local refresh는 따로 유지해야 한다.
  ///
  /// 모든 mutation에 호출하지 않는다 — 다른 화면의 truth가 실제로 바뀌는
  /// action에서만 호출한다. (예: 공고 탭 인력 초대는 Home staffing/summary를
  /// 바꾸지 않으므로 Posting local refresh만 하고 이 신호를 보내지 않는다)
  static void notifyDataChanged({required AdminMutationOrigin origin}) {
    _lastMutationOrigin = origin;
    // [F317-INVALIDATION] 변경 전에 출발한 관리자 읽기 묶음(명단 · 근태 · 회차 · 공고 · 급여 집계)은 쓰지 않는다 —
    //   아래 신호로 다시 읽는 화면이 변경 전 응답을 꺼내지 않게 **신호보다 먼저** 버린다.
    ReadBundleHub.instance.invalidate(adminMutationReadFns);
    dataRevision.value = ++_globalReloadCounter;
  }

  /// [F317-INVALIDATION] 관리자 business mutation 이 바꿀 수 있는 읽기 묶음 항목(이름 = 기존 callable).
  static const List<String> adminMutationReadFns = [
    'callableGetApplicationsByBiz', 'callableGetAdminAttendances', 'callableGetDayStaffingDetail',
    'callableGetAdminTOs', 'callableGetPayrollSummaries', 'callableGetPayrollMonthLedgerCounts',
  ];

  // 사업장 이름 캐시 — items가 0건이어도 마지막 성공 로드의 이름 유지 (scope chip용)
  /// 마지막 조회에서 볼 수 있는 사업장이 0개였는가.
  ///
  ///   `_scopeOf` 가 내린 판정을 그대로 보관한다. 화면이 "공고가 0개" 와
  ///   "아직 공고를 만들 수 있는 상태가 아님" 을 가르는 데 쓴다 —
  ///   같은 0건이라도 다음 행동이 다르다.
  bool _scopeEmpty = false;
  bool get scopeEmpty => _scopeEmpty;

  /// [SUBADMIN-SCOPE.40] 배정은 있는데 공고를 볼 권한이 확인된 사업장이 0개다.
  ///
  ///   `scopeEmpty`(사업장 자체가 없음 → 준비 안내)와 다르다. 이때는 조회하지
  ///   않고, 화면은 "공고 없음"이 아니라 권한 안내를 보인다.
  bool _scopeDenied = false;
  bool get scopeDenied => _scopeDenied;

  /// [SUBADMIN-SCOPE.40] 공고 권한을 **확인하지 못해** 요청에서 뺀 사업장.
  ///
  ///   거부가 아니다. 다른 사업장 목록이 보이더라도 화면은 이 사업장이
  ///   빠졌다는 사실과 다시 시도를 함께 보여야 한다.
  List<String> _unresolvedScopeIds = const [];
  List<String> get unresolvedScopeIds => _unresolvedScopeIds;

  /// [SUBADMIN-SCOPE.40] 마지막으로 서버에 요청한 사업장. null = 전체(SUPER_ADMIN)
  ///   또는 아직 요청 전. 사업장 범위 표기가 실제 목록 범위를 말하게 한다.
  List<String>? _requestedScope;
  List<String>? get requestedScope => _requestedScope;

  List<String> _knownBusinessNames = [];

  /// 마지막 성공 로드에서 확보한 사업장 이름 목록.
  /// items가 비어 있어도 scope label 표시에 사용할 수 있다.
  List<String> get knownBusinessNames => List.unmodifiable(_knownBusinessNames);

  List<TOGroupItem> get items => _items;
  bool get isLoading => _isLoading;
  bool isGroupLoading(String groupId) => _loadingGroupIds.contains(groupId);

  // ── [POSTING-V2-02A.1] 공고 한도는 controller가 들고 있지 않는다 ──────
  // 이전에는 maxActiveTOs(+ activeToCount)를 load()에서 읽어 공고 탭이
  // '진행중 (N/max)'와 한도 초과 경고색을 그렸다. 그 두 값은 서버 quota와
  // 다른 모집단이었다 — 서버는 owner 전체 scope에서 ACTIVE+FULL을 세고
  // DRAFT/SCHEDULED를 빼는데, 클라이언트는 FULL을 빼고 DRAFT/SCHEDULED를
  // 포함하며 한도는 오너가 아닌 호출자 문서에서 읽었다.
  //
  // 한도의 canonical source는 서버 하나뿐이고, 실제로 작동하는 순간
  // (callableCreateTO / callablePublishTO / reopen)에 MAX_ACTIVE_TO_LIMIT로
  // 정확한 값을 돌려준다. 클라이언트가 미리 추정하지 않는다.
  // 탭 숫자는 WorkforceListView가 렌더 목록에서 직접 센다.

  // ── 필터 상태 ─────────────────────────────────────────────────
  DateTimeRange? _selectedDateRange;
  // business filter semantic = businessId (not businessName).
  // 동명 사업장 충돌 방지: businessId로 비교해야 canonical identity 보장.
  String? _selectedBusinessId;
  String? _selectedTOType;
  String? _selectedPublishStatus;

  DateTimeRange? get selectedDateRange => _selectedDateRange;
  String? get selectedBusinessId => _selectedBusinessId;
  String? get selectedTOType => _selectedTOType;
  String? get selectedPublishStatus => _selectedPublishStatus;

  bool get hasActiveFilters =>
      _selectedBusinessId != null ||
      _selectedDateRange != null ||
      _selectedTOType != null ||
      _selectedPublishStatus != null;

  int get activeFilterCount {
    int count = 0;
    if (_selectedBusinessId != null) count++;
    if (_selectedDateRange != null) count++;
    if (_selectedTOType != null) count++;
    if (_selectedPublishStatus != null) count++;
    return count;
  }

  /// [BUNDLE1 · 다중 사업장] 적용 중인 필터를 사람이 읽는 말로 — 필터 버튼 배지 숫자만으로는 무엇이 걸렸는지 몰랐다.
  ///   이름은 필터 시트와 같은 말(공개중·미공개·예약공개 · 단기·장기). 사업장은 이미 읽은 목록의 이름(모르면 '선택한 사업장').
  List<String> activeFilterLabels() {
    final out = <String>[];
    final biz = _selectedBusinessId;
    if (biz != null) {
      final hit = _items.where((g) => g.businessId == biz);
      out.add(hit.isNotEmpty && hit.first.businessName.isNotEmpty ? hit.first.businessName : '선택한 사업장');
    }
    switch (_selectedPublishStatus) {
      case 'published':
        out.add('공개중');
      case 'unpublished':
        out.add('미공개');
      case 'pending':
        out.add('예약공개');
    }
    if (_selectedTOType == TOType.flex) out.add('단기');
    if (_selectedTOType == TOType.contract) out.add('장기');
    final r = _selectedDateRange;
    if (r != null) {
      String d(DateTime x) => '${x.month}/${x.day}';
      out.add(r.start == r.end ? d(r.start) : '${d(r.start)}~${d(r.end)}');
    }
    return out;
  }

  /// business filter setter — value는 businessId (businessName 아님).
  void setBusinessIdFilter(String? businessId) {
    _selectedBusinessId = businessId;
    notifyListeners();
  }

  void setDateRangeFilter(DateTimeRange? value) {
    _selectedDateRange = value;
    notifyListeners();
  }

  void setTOTypeFilter(String? value) {
    _selectedTOType = value;
    notifyListeners();
  }

  void setPublishStatusFilter(String? value) {
    _selectedPublishStatus = value;
    notifyListeners();
  }

  /// [POSTING-V2-02E.1] 네 필터를 한 번에 해제한다 — 순수 편의 helper.
  ///
  /// setter를 연달아 호출하면 notifyListeners가 네 번 돌아 목록이 네 번
  /// 다시 그려진다. 같은 field를 null로 되돌린 뒤 한 번만 알린다.
  /// 새 filter model도, persisted state도, Firestore 접근도 없다 —
  /// 이미 로드된 items를 다시 거를 뿐이다.
  void clearFilters() {
    if (!hasActiveFilters) return;
    _selectedBusinessId = null;
    _selectedDateRange = null;
    _selectedTOType = null;
    _selectedPublishStatus = null;
    notifyListeners();
  }

  /// [U304b-D] 관리자 홈 `공고 현황` → 공고 탭 착지 의도.
  ///
  ///   홈이 센 집합과 같은 목록이 보이도록 네 필터를 **명시적으로** 덮어쓴다:
  ///   날짜·유형은 지우고(이전 방문 필터 잔존 0), 사업장은 [businessId] 그대로(null = 전체 —
  ///   기존 날짜 intent 처럼 '유지'로 읽지 않는다), 게시 상태는 [publishStatus]
  ///   (`published` | `pending` | `unpublished`). 알림 한 번으로 묶는다.
  ///   진행중 탭으로 맞추는 것은 목록이 등록한 콜백이 한다(아직 그려지기 전이면 목록의
  ///   첫 탭이 진행중이다). 세대 값은 시험·진단용으로 올린다.
  int _homePostingIntentGeneration = 0;
  int get homePostingIntentGeneration => _homePostingIntentGeneration;

  void applyHomePostingIntent({String? businessId, required String publishStatus}) {
    _selectedDateRange = null;
    _selectedTOType = null;
    _selectedBusinessId = businessId;
    _selectedPublishStatus = publishStatus;
    _homePostingIntentGeneration++;
    notifyListeners();
    _showActiveTabCallback?.call();
  }

  // ── 필터 다이얼로그 콜백 (WorkforceListView에서 등록) ──────────
  VoidCallback? _showFilterCallback;

  void registerShowFilterCallback(VoidCallback cb) => _showFilterCallback = cb;
  void unregisterShowFilterCallback() => _showFilterCallback = null;
  void requestShowFilter() => _showFilterCallback?.call();

  // ── [POSTING-QUOTA-45] 한도 요약의 '진행 중 공고 보기' — WorkforceListView 가 탭을 맞춘다 ──
  VoidCallback? _showActiveTabCallback;

  void registerShowActiveTabCallback(VoidCallback cb) => _showActiveTabCallback = cb;
  void unregisterShowActiveTabCallback() => _showActiveTabCallback = null;
  void requestShowActiveTab() => _showActiveTabCallback?.call();

  // ── 외부 reload 콜백 — FCM/lifecycle reload 시 WorkforceListView 확장 상태 초기화 ──
  VoidCallback? _onExternalReloadCallback;

  void registerOnExternalReload(VoidCallback cb) => _onExternalReloadCallback = cb;
  void unregisterOnExternalReload() => _onExternalReloadCallback = null;

  // ── 초기 로드 / 재로드 ────────────────────────────────────

  /// [POSTING-V2-03N.1] scope가 줄었을 때 서버가 돌려줄 수 있는 코드.
  ///
  /// 서버는 요청한 businessId마다 `assertBizAdmin`을 부르고, 두 가지로 거절한다.
  ///   · `permission-denied` — 사업장은 있는데 더 이상 내 것이 아니다(배정 회수,
  ///     SUPER_ADMIN의 adminIds 변경)
  ///   · `not-found` — 사업장 문서 자체가 없다(사업장 삭제).
  ///     `onBusinessDeleted` 트리거가 `managedBusinessIds`·`subAdminBusinessIds`
  ///     에서 그 id를 빼지만, 문서 삭제가 먼저이고 정리는 뒤따르므로
  ///     그 사이 stale scope가 삭제된 id를 계속 보낸다.
  ///
  /// **코드만으로 회수를 단정하지 않는다.** 아래 복구는 canonical scope를 다시
  /// 읽어 실제로 줄어든 것이 확인됐을 때만 캐시를 건드린다.
  static const _scopeShrinkCandidates = {'permission-denied', 'not-found'};

  /// Posting 목록 READ scope — 02G canonical.
  ///
  /// [SUBADMIN-SCOPE.40] SUB_ADMIN은 배정 전체가 아니라 **공고 권한이 확인된**
  ///   배정 사업장이다. 서버(`srvAssertToAuthority`)는 요청한 사업장마다
  ///   canManageTo를 보고 하나라도 어긋나면 전부 거절한다 — 배정 전체를 보내면
  ///   A=허용·B=불허인 순간 A 공고까지 못 본다. 서버 규칙은 그대로 두고,
  ///   서버가 허용할 사업장만 묻는다. 확인하지 못한 사업장은 [unresolved]로
  ///   따로 돌려준다(거부로 읽어 조용히 빼지 않는다).
  /// [BUNDLE1] 공고 목록 READ scope 의 id 목록 — [_scopeOf] 와 같은 값(관리자 홈 묶음이 같은 범위로 미리 읽는다).
  static List<String>? postingReadScopeIds(UserModel user, UserProvider up) =>
      _scopeOfStatic(user, up).ids;

  ({List<String>? ids, List<String> unresolved}) _scopeOf(
          UserModel user, UserProvider up) =>
      _scopeOfStatic(user, up);

  static ({List<String>? ids, List<String> unresolved}) _scopeOfStatic(
      UserModel user, UserProvider up) {
    // [R6 J24] 판정은 AdminPermissions.scope 하나 — 슈퍼관리자 = 전체(null · 서버가 전체를 조회) ·
    //   사장 = 관리 목록(앱 힌트) · 서브관리자 = 공고 권한이 확인된 배정 + 확인하지 못한 배정(unresolved · 거부 아님).
    final s = AdminPermissions.fromUserProvider(up).scope(Perm.manageTo);
    return (ids: s.ids, unresolved: s.unresolved);
  }

  /// [SUBADMIN-SCOPE.40] 범위가 0곳일 때 그 이유를 기록한다.
  ///   SUB_ADMIN 배정이 있는데 0곳 = 권한 거부, 그 밖 = 아직 사업장이 없음.
  void _markEmptyScope(UserModel user) {
    final denied = user.isSubAdmin && user.subAdminBusinessIds.isNotEmpty;
    _scopeDenied = denied;
    _scopeEmpty = !denied;
  }

  /// 범위 밖이 된 사업장의 결과를 지운다 — 권한을 잃은 데이터는 network stale이 아니다.
  void _pruneOutsideScope(Set<String> visible) {
    final outside = _items
        .map((g) => g.businessId)
        .where((id) => !visible.contains(id))
        .toSet();
    _pruneRevokedItems(outside);
  }

  /// [POSTING-V2-03N.1] 권한 회수로 stale해진 scope에서 빠져나온다.
  ///
  /// 서버는 요청한 businessId를 **전부** 검증하고 하나라도 어긋나면 요청 전체를
  /// 거부한다(MODEL A). 그래서 배정이 회수된 사업장 하나가 목록에 남아 있으면
  /// 멀쩡한 사업장 공고까지 갱신되지 않는다. 선택하지 않은 사업장에는 realtime
  /// listener가 없어, 당겨서 새로고침이나 앱 복귀 전에는 그 사실을 알 수 없었다.
  ///
  /// 여기서 닫는다 — 모든 load 진입점이 이 한 곳을 지나므로 initState·FCM·
  /// cross-tab revision 어디서 들어와도 같은 계약이 적용된다.
  ///
  /// **정상 경로 비용은 0이다.** 성공하면 아무것도 더 하지 않고, 아래 복구는
  /// [_scopeShrinkCandidates]에서만 돈다. 네트워크·타임아웃 등 일시적 실패는
  /// 01B/03F의 기존 stale 계약 그대로 예외를 다시 던진다.
  Future<List<TOGroupItem>> _loadWithScopeRecovery({
    required UserProvider userProvider,
    required List<String>? requestedScope,
  }) async {
    try {
      _requestedScope = requestedScope;
      return await _service.getTOGroupItemsLight(
        activeOnly: false,
        closedOnly: false,
        businessIds: requestedScope,
      );
    } on FirebaseFunctionsException catch (e) {
      if (!_scopeShrinkCandidates.contains(e.code) || requestedScope == null) {
        rethrow;
      }

      // canonical scope를 다시 읽는다. 실패하면 회수를 **확인하지 못한** 것이므로
      //   기존 데이터를 임의로 지우지 않고 원래 실패로 끝낸다.
      // [SUBADMIN-SCOPE.40] SUB_ADMIN은 이 refresh가 사업장별 권한도 다시 읽는다 —
      //   배정은 그대로인데 canManageTo만 회수된 경우도 여기서 범위가 줄어든다.
      await userProvider.refreshAdminScopeState();
      final refreshed = userProvider.currentUser;
      if (refreshed == null) rethrow;
      final next = _scopeOf(refreshed, userProvider);
      _unresolvedScopeIds = next.unresolved;
      final newScope = next.ids;
      if (newScope == null) rethrow; // SUPER_ADMIN으로 바뀌는 경우는 없다

      final revoked =
          requestedScope.where((id) => !newScope.contains(id)).toSet();
      if (revoked.isEmpty) {
        // scope가 그대로다 — membership 회수라고 단정하지 않는다.
        //   다른 이유(전파 지연 등)일 수 있으므로 캐시를 건드리지 않는다.
        rethrow;
      }

      // 회수가 확인됐다. 재시도 성공 여부와 무관하게, 접근 권한이 사라진
      //   사업장의 데이터는 더 보여주지 않는다 — 이것은 network stale이 아니다.
      _pruneRevokedItems(revoked);

      if (newScope.isEmpty) {
        // 남은 scope가 없다 — 같은 실패를 다시 만들지 않는다.
        // [SUBADMIN-SCOPE.40] 모르는 사업장이 남았으면 0건이 아니라 미확인이다.
        if (next.unresolved.isNotEmpty) {
          throw PostingScopeUnresolved(next.unresolved);
        }
        _markEmptyScope(refreshed);
        _requestedScope = newScope;
        return [];
      }
      // 새 scope로 **정확히 한 번** 재시도한다. 여기서 또 실패하면 그대로 던진다.
      _requestedScope = newScope;
      return _service.getTOGroupItemsLight(
        activeOnly: false,
        closedOnly: false,
        businessIds: newScope,
      );
    }
  }

  /// 접근 권한이 사라진 사업장의 캐시를 즉시 비운다.
  void _pruneRevokedItems(Set<String> revokedBusinessIds) {
    if (revokedBusinessIds.isEmpty) return;
    _items = _items
        .where((g) => !revokedBusinessIds.contains(g.businessId))
        .toList();
    _knownBusinessNames = _items
        .map((g) => g.businessName)
        .where((n) => n.isNotEmpty)
        .toSet()
        .toList();
    // 사라진 사업장을 가리키던 필터는 목록을 영원히 비워 둔다.
    if (_selectedBusinessId != null &&
        revokedBusinessIds.contains(_selectedBusinessId)) {
      _selectedBusinessId = null;
    }
  }

  // ── [POSTING-V2-03O.1] load coalescing ──────────────────────────────
  //
  // 이전에는 `if (_isLoading) return;`으로 두 번째 요청을 **버렸다**. 그래서
  // 진행 중인 load가 mutation보다 앞선 데이터를 들고 있어도, 그 mutation이
  // 유발한 reload가 사라지고 화면이 낡은 채로 고착될 수 있었다.
  // (같은 origin이면 revision self-skip 때문에 재시도도 오지 않는다)
  //
  // 이제 요청은 버리지 않는다. 진행 중이면 pending으로 접고, 현재 사이클이
  // 끝난 뒤 **한 번 더** 돈다. 여러 요청이 겹쳐도 follow-up은 하나로 합쳐진다.
  // 불변식: 요청이 들어왔는데 아무 fetch도 예정되지 않은 상태는 없다.
  Future<void>? _loadCycle;
  bool _pendingLoad = false;

  /// [J17 · R6-C2] 마지막 회차가 세션 변경([ReadBundleSessionChanged])으로 끝났는가 — 마감 쓰기 차단용.
  bool _sessionDropped = false;

  /// [context]는 동기적으로 UserProvider를 꺼내는 데만 쓴다.
  /// pending follow-up은 async gap 뒤에 돌므로 context를 들고 가지 않는다.
  ///
  /// [U304b-D] [cascadeClose] = false 는 **읽기만** 하는 요청이다(관리자 홈의 공고 현황).
  ///   만료 공고 자동 마감(write)은 공고·근무 탭이 읽을 때만 돈다 — 홈 진입이 새 쓰기를
  ///   만들지 않게. 같은 사이클에 하나라도 true 요청이 섞이면 그 사이클 끝에 돈다.
  Future<void> load(BuildContext context, {bool cascadeClose = true}) {
    final userProvider = Provider.of<UserProvider>(context, listen: false);
    return _requestLoad(userProvider, cascadeClose: cascadeClose);
  }

  /// 이번 사이클에 마감 후처리(write)를 원한 요청이 있었는가.
  bool _cascadeRequested = false;

  Future<void> _requestLoad(UserProvider userProvider, {bool cascadeClose = true}) {
    if (cascadeClose) _cascadeRequested = true;
    final cycle = _loadCycle;
    if (cycle != null) {
      // 버리지 않는다 — 현재 사이클이 끝나면 최신 상태로 한 번 더 돈다.
      _pendingLoad = true;
      // caller가 await하면 follow-up까지 끝난 뒤 완료된다.
      return cycle;
    }
    final started = _runLoadCycle(userProvider);
    _loadCycle = started;
    return started;
  }

  /// pending이 남아 있는 한 순차로 반복한다.
  /// 순차이므로 오래된 결과가 최신 결과를 덮을 수 없다.
  Future<void> _runLoadCycle(UserProvider userProvider) async {
    try {
      do {
        _pendingLoad = false;
        // scope는 매 회차에 다시 계산된다 — pending 사이에 배정이 바뀌었어도
        //   첫 요청의 낡은 scope를 재사용하지 않는다(03N).
        await _runOneLoad(userProvider);
      } while (_pendingLoad);
    } finally {
      _loadCycle = null;
      // 회차가 예기치 않게 던져도 로딩 상태가 갇히지 않게 한다.
      if (_isLoading) {
        _isLoading = false;
        if (!_disposed) notifyListeners();
      }
    }

    // [U304b-D] 읽기만 원한 사이클(홈 공고 현황)이면 마감 write 를 하지 않는다.
    final wantCascade = _cascadeRequested;
    _cascadeRequested = false;
    if (!wantCascade) return;

    // [POSTING-V2-01B] 실패한 로드의 stale items로 후처리를 돌리지 않는다.
    // 특히 cascade close는 write이므로 신뢰할 수 없는 상태에서 실행하지 않는다.
    if (_loadError != null) return;
    // [J17 · R6-C2] 세션이 바뀌어 끝난 회차의 목록으로 마감 쓰기를 하지 않는다.
    if (_sessionDropped) return;

    // [POSTING-V2-02D.1] 모든 슬롯이 만료됐는데 TO가 ACTIVE면 Firestore cascade close.
    //   write이므로 load 전체가 성공한 뒤에만 실행한다(01B: 신뢰할 수 없는
    //   상태에서 write 금지). 슬롯 로드에 실패한 그룹은 isGroupDetailLoaded가
    //   false로 남아 대상에서 빠진다 — '슬롯 없음'으로 오인해 마감하지 않는다.
    for (final group in _items.where(
        (g) => g.masterTO.isFlexType && g.isGroupDetailLoaded)) {
      _maybeCascadeCloseExpiredTO(group, group.groupTOs);
    }

    // contract TO 게시 만료 자동 마감
    _maybeCascadeCloseExpiredContractTOs();
  }

  /// 한 회차. 실패해도 던지지 않는다 — [_loadError]로 표현하고 pending을 살린다.
  Future<void> _runOneLoad(UserProvider userProvider) async {
    _service.invalidateListCache();
    _isLoading = true;
    // [POSTING-V2-01B] 새 시도 시작 — 이전 실패 상태를 먼저 지운다.
    // 성공으로 끝나면 그대로 null, 실패하면 catch에서 다시 채워진다.
    _loadError = null;
    _sessionDropped = false;
    notifyListeners();

    try {
      final user = userProvider.currentUser;
      if (user == null) {
        _items = [];
        // [POSTING-V2-03P.1] 사용자를 모르는 상태는 canonical 결과가 아니다 —
        //   hasLoadedOnce를 세우지 않는다.
        return;
      }

      // businessIds를 먼저 동기적으로 결정 (await 불필요)
      final scope = _scopeOf(user, userProvider);
      final List<String>? businessIds = scope.ids;
      _unresolvedScopeIds = scope.unresolved;
      // [SUBADMIN-SCOPE.40] 확인된 거부가 된 사업장의 이전 결과는 조회가 실패해도
      //   남기지 않는다. 미확인 사업장은 지우지 않는다 — 모르는 것이지 잃은 것이 아니다.
      if (businessIds != null) {
        _pruneOutsideScope({...businessIds, ...scope.unresolved});
      }

      if (businessIds != null && businessIds.isEmpty) {
        // [SUBADMIN-SCOPE.40] 물을 사업장이 없다 — 모르는 사업장이 있으면
        //   "0건"으로 확정하지 않고 실패(다시 시도)로 남긴다.
        if (scope.unresolved.isNotEmpty) {
          throw PostingScopeUnresolved(scope.unresolved);
        }
        _items = [];
        _requestedScope = businessIds;
        // 볼 수 있는 사업장이 **하나도 없다.**
        //   이미 `_scopeOf` 가 내린 판정을 그대로 들고 갈 뿐이다 —
        //   새 파생 상태를 만들어 canonical 을 복제하지 않는다.
        //   화면은 이걸로 "공고 0개" 와 "아직 공고를 만들 수 없음" 을 가른다.
        // [SUBADMIN-SCOPE.40] 배정은 있는데 권한이 0곳이면 "권한 없음"이다.
        _markEmptyScope(user);
        // early return 하지 않고 finally + 후처리(_preload 등)가 실행되도록 통과
      } else {
        _scopeEmpty = false;
        _scopeDenied = false;
      // [POSTING-V2-02A.1] 한도 조회 제거 — 탭 표시 외에 소비자가 없었다
      _items = await _loadWithScopeRecovery(
        userProvider: userProvider,
        requestedScope: businessIds,
      );
      // [SUBADMIN-SCOPE.40] 읽는 동안 권한이 바뀌었을 수 있다(구독 snapshot).
      //   회수된 사업장 결과는 커밋하지 않고, 새로 허용된 사업장이 있으면
      //   한 번 더 읽는다 — 늦게 온 응답이 지금 권한을 덮지 않는다.
      final asked = _requestedScope;
      final nowUser = userProvider.currentUser;
      if (asked != null && nowUser != null) {
        final after = _scopeOf(nowUser, userProvider);
        final allowedNow = after.ids;
        if (allowedNow != null) {
          final allowedSet = allowedNow.toSet();
          _items = _items
              .where((g) => allowedSet.contains(g.businessId))
              .toList();
          _unresolvedScopeIds = after.unresolved;
          final askedSet = asked.toSet();
          if (allowedSet.length != askedSet.length ||
              !allowedSet.containsAll(askedSet)) {
            _pendingLoad = true;
          }
        }
      }
      // [POSTING-V2-01B] items가 새 인스턴스로 교체되므로 이전 detail 실패도 무효.
      // 남겨두면 복구된 공고가 계속 error로 보인다.
      _groupDetailErrorIds.clear();
      // 사업장 이름 캐시 업데이트 — items 0건이어도 이전 캐시 유지
      final loadedNames = _items
          .map((g) => g.businessName)
          .where((n) => n.isNotEmpty)
          .toSet()
          .toList();
      if (loadedNames.isNotEmpty) _knownBusinessNames = loadedNames;
      // [POSTING-V2-02D.1] flex 슬롯을 TO당 정확히 한 번 읽는다.
      //
      // 이전에는 날짜용 query(getFlexTOSlotDates)와 전체 모델용 preload가
      // 같은 slots 컬렉션을 각각 읽어 TO당 2회였다. Dart SDK에 projection이
      // 없어 날짜용 query도 문서 전량을 받았으므로 절반이 순수 낭비였다.
      //
      // 첫 렌더 전에 await한다 — slotDates가 비어 있으면 모든 슬롯이 지난
      // flex 공고가 진행중 탭에 잘못 남는다(TOGroupItem.isClosed 폴백).
      // [R8-P9F] 전체 수동 종료된 공고는 슬롯을 읽지 않는다.
      //
      //   DEV 실측에서 flex 64건 중 52건이 수동 종료였다. 진행중 2건을
      //   보여주려고 종료된 52건의 슬롯까지 매번 읽고 있었다.
      //
      //   건너뛰어도 되는 근거는 탭 분류가 같기 때문이다.
      //     슬롯 로드됨  → isToItemClosed 첫 줄이 masterTO.isManualClosed → 종료
      //     슬롯 미로드  → singleTO.isClosed 가 isManualClosed 를 포함 → 종료
      //   두 경로가 같은 답을 낸다. P9B 에서 확인한 Model C 의 절반이다 —
      //   명시적 전체 종료는 슬롯보다 우선하고, 서버도 그 공고의 슬롯
      //   재오픈을 거부한다.
      //
      //   masterTO.isClosed 로 거르면 안 된다. 그건 isFull 과 자동 EXPIRED 를
      //   포함하는데, 그 둘은 살아 있는 슬롯에 우선하지 못한다(Model C).
      //   isManualClosed 만이 안전한 부분집합이다.
      //
      //   펼치면 loadGroupDetails 가 그때 읽는다 — 정보가 사라지지 않는다.
      final flexGroups = _items
          .where((g) => g.masterTO.isFlexType && !g.masterTO.isManualClosed)
          .toList();
      if (flexGroups.isNotEmpty) {
        // [J10 · R6-C2] 공고별 직접 읽기 전에 사업장별 flexSlotsView 를 읽기 묶음 1회로 미리 받는다.
        //   서버가 ok 로 읽은 공고만 담긴다 — 빠진 공고(공고별 실패 · 구 서버 · 묶음 실패)는 아래가 기존 직접 읽기로.
        //   주입 대역(loadSlots)이 있으면 묶음을 부르지 않는다(시험 경로 불변).
        var prefetchedSlots = const <String, List<({String id, Map<String, dynamic> data})>>{};
        if (_loadSlotsOverride == null) {
          final byBiz = <String, List<String>>{};
          for (final g in flexGroups) {
            (byBiz[g.businessId] ??= <String>[]).add(g.id);
          }
          prefetchedSlots = await _service.prefetchFlexSlotsView(byBiz);
        }
        await Future.wait(flexGroups.map((group) async {
          try {
            // [SIM-ADJ-3] 테스트가 주입한 슬롯 읽기(loadSlots)가 있으면 그것을 쓴다 —
            //   refreshGroup 과 같은 주입점이다. 운영(주입 없음)은 그대로 아래 한 줄이다.
            final override = _loadSlotsOverride;
            final loaded = override != null
                ? await override(group.id, masterTO: group.masterTO)
                : await _service.loadFlexSlots(group.id,
                    masterTO: group.masterTO, prefetched: prefetchedSlots[group.id]);
            group.setGroupTOs(loaded.groupTOs);
            // setGroupTOs 뒤에 둔다 — 최종 _slotDates는 raw snapshot 기준이어야
            // 모델 파싱에 실패한 슬롯의 날짜도 살아남는다.
            // ([POSTING-V2-03D.1 TC2] createdAt 결측은 더 이상 파싱 실패가 아니다)
            group.setSlotDates(loaded.slotDates);
          } catch (e) {
            // [POSTING-V2-01B] TO 하나의 실패가 목록 전체를 ERROR로 만들지 않는다.
            //   해당 그룹만 detail error로 표시하고 펼침 시 재시도 경로를 쓴다.
            debugPrint('❌ flex 슬롯 로드 실패 ${group.id}: $e');
            _groupDetailErrorIds.add(group.id);
          }
        }));
      }
      } // else 블록 닫힘
      // [POSTING-V2-03Q.1] slot preload가 끝난 지금이 정렬 가능한 유일한 시점이다.
      //   회차당 한 번만 돈다 — build마다 FLEX 슬롯을 다시 훑지 않는다.
      _sortItemsForOperations();
      // [POSTING-V2-03P.1] 여기 도달 = canonical 결과를 확보했다.
      //   (scope가 비어 0건인 경우도 "서버 기준 0건"이라는 확정된 답이다)
      _hasLoadedOnce = true;
      _lastSuccessfulWasEmpty = _items.isEmpty;
      _lastLoadFailed = false;
    } on ReadBundleSessionChanged catch (e) {
      // [J17 · R6-C2] 읽는 사이 세션이 바뀌었다(계정 전환 · 로그아웃 · 같은 계정 새 세션) — 옛 회차는 여기서 끝난다.
      //   실패 화면·토스트 0(_loadError 를 세우지 않는다) · 이 회차 뒤 마감 쓰기 0 · 새 세션은 새로 읽는다.
      debugPrint('ℹ️ WorkforceController.load — 세션 바뀜, 옛 회차 종료: $e');
      _sessionDropped = true;
    } catch (e) {
      debugPrint('❌ WorkforceController.load 실패: $e');
      // [POSTING-V2-01B] _items = [] 금지.
      // 실패를 빈 결과로 커밋하면 '공고 0건'과 구분할 수 없고,
      // refresh 실패에서는 멀쩡하던 목록까지 사라진다.
      _loadError = e;
      _lastLoadFailed = true;
    } finally {
      // pending follow-up이 남아 있으면 곧바로 다음 회차가 이어지므로
      //   그 사이에 idle로 보이게 만들지 않는다.
      if (!_pendingLoad) _isLoading = false;
      if (!_disposed) notifyListeners();
    }
  }

  // ── [POSTING-V2-03Q.1] 근무 날짜 중심 정렬 ────────────────────────────
  //
  // 이전 유일한 키는 createdAt DESC였다. 문서를 만든 시각은 일의 시각도
  // 사람의 시각도 아니다 — FLEX에서는 근무일과 아무 상관관계가 없어서,
  // 한 달 치를 미리 만든 공고와 전날 급히 만든 공고의 순서가 뒤집혔다.
  // 관리자가 이 목록에서 묻는 것은 "무엇을 최근에 올렸나"가 아니라
  // "어느 근무를 아직 못 채웠나"이고, 진행중 탭은 이미 isFull을 제외해
  // 모집이 필요한 것만 담고 있으므로 남은 질문은 **언제**뿐이다.
  //
  // urgency bucket은 만들지 않는다. 오늘·D+1~D+7 부족 발견은 Home의 몫이고,
  // 여기는 "실제 근무 날짜 순서로 예측 가능하게 찾는" 목록이다.
  // shortage/pending/confirmed 수치도 정렬에 넣지 않는다 — 카드의 미충원과
  // Home canonical shortage의 의미가 달라서, 어느 쪽을 쓰든 정렬이 아직
  // 결정되지 않은 semantic을 확정해 버린다.

  /// 아직 실제 모집 운영에 투입되지 않은 준비 상태인가.
  ///
  /// 숨기지 않는다 — 가까운 실제 근무 공고보다 앞을 차지하지 않을 뿐이다.
  @visibleForTesting
  static bool isPreOperational(TOGroupItem group) =>
      group.masterTO.status == TOStatus.draft || group.isPendingPublish;

  /// 이 공고가 **다음에 운영되는 날**. 모르면 null.
  ///
  /// FLEX의 canonical source는 preload된 slot 문서뿐이다. masterTO의
  /// rangeStart/rangeEnd는 생성 시점 min/max로 한 번 기록된 뒤 슬롯 추가·삭제에서
  /// 갱신되지 않으므로(= drift) 정상 경로로 쓰지 않는다.
  ///
  /// [detailErrorIds]는 slot 조회가 실패했거나 상한을 넘긴 공고들이다.
  @visibleForTesting
  static DateTime? priorityDateOf(
    TOGroupItem group,
    DateTime now, {
    required Set<String> detailErrorIds,
  }) {
    final to = group.masterTO;
    final today = FormatHelper.toKstDate(now);

    if (to.isFlexType) {
      // slot 정보를 신뢰할 수 없는 상태다. 오류를 정상 날짜로 위장하지 않는다.
      if (detailErrorIds.contains(group.id)) return null;

      // 1. 아직 열려 있는 슬롯의 가장 이른 날짜.
      //    지난 슬롯과 미래 슬롯이 섞여 있어도 여기서 지난 쪽이 걸러진다.
      DateTime? openMin;
      for (final item in group.groupTOs) {
        final date = item.slot?.date;
        if (date == null) continue;
        if (CloseStateUtils.isToItemClosed(item, to, now)) continue;
        final day = FormatHelper.toKstDate(date);
        if (openMin == null || day.isBefore(openMin)) openMin = day;
      }
      if (openMin != null) return openMin;

      // 2. 모델 파싱에 실패한 슬롯도 날짜는 살아남는다(02D 계약).
      //    오늘 이후만 본다 — 지난 날짜로 미래 공고를 앞지르게 하지 않는다.
      DateTime? rawMin;
      for (final date in group.slotDates) {
        final day = FormatHelper.toKstDate(date);
        if (day.isBefore(today)) continue;
        if (rawMin == null || day.isBefore(rawMin)) rawMin = day;
      }
      if (rawMin != null) return rawMin;

      // 3. 최후 fallback. drift 가능한 값이므로 여기까지 온 경우에만 쓴다.
      //
      // FLEX의 rangeStart/rangeEnd는 생성 시점에
      //   min/max(dates)로 한 번 기록되고(to_firestore.createTO) 이후 슬롯
      //   추가(totalSlots increment)·삭제(totalSlots 재계산) 어디에서도
      //   갱신되지 않는다. 즉 이미 없는 날짜를 가리킬 수 있다. 이 Phase는
      //   정렬만 다루므로 backfill/보정을 하지 않고 최후 fallback으로만 쓴다.
      final fallback = to.rangeEnd ?? to.rangeStart;
      return fallback == null ? null : FormatHelper.toKstDate(fallback);
    }

    // CONTRACT — 기간 자체가 canonical이다. lifecycle은 건드리지 않는다.
    final start = to.rangeStart;
    if (start == null) return null;
    final startDay = FormatHelper.toKstDate(start);
    if (!startDay.isBefore(today)) return startDay; // 아직 시작 전
    // 이미 시작했다 — 진행중 탭에 남아 있다는 것은 아직 끝나지 않았다는 뜻이다.
    //   지난 시작일로 목록 맨 앞에 고정되지 않도록 오늘로 올린다.
    return today;
  }

  /// 회차당 1회. 키를 미리 뽑아 두므로 비교 중에 슬롯을 다시 훑지 않는다.
  void _sortItemsForOperations() {
    _items = sortForOperations(
      _items,
      detailErrorIds: _groupDetailErrorIds,
      now: AppClock.now(),
    );
  }

  /// 진행중 목록의 canonical 순서. 부수효과 없는 순수 함수다.
  @visibleForTesting
  static List<TOGroupItem> sortForOperations(
    List<TOGroupItem> items, {
    required Set<String> detailErrorIds,
    required DateTime now,
  }) {
    final keyed = items.map((g) {
      final date = priorityDateOf(g, now, detailErrorIds: detailErrorIds);
      // [POSTING-V2-03R.1] 정렬 키를 그대로 카드에 넘긴다 — 목록 순서와
      //   카드가 말하는 날짜는 같은 계산에서 나와야 한다.
      g.setOperationalDate(date);
      return (group: g, preOperational: isPreOperational(g), date: date);
    }).toList();
    if (keyed.length < 2) return items;

    keyed.sort((a, b) {
      // 1. 공개 운영 중인 공고가 먼저
      if (a.preOperational != b.preOperational) {
        return a.preOperational ? 1 : -1;
      }
      // 2. 날짜를 아는 공고가 먼저 — createdAt이 최근이라는 이유로
      //    날짜 미상이 운영 공고를 앞지르지 않는다.
      final ad = a.date;
      final bd = b.date;
      if (ad == null && bd != null) return 1;
      if (ad != null && bd == null) return -1;
      if (ad != null && bd != null) {
        // 3. 가까운 근무일 먼저
        final byDate = ad.compareTo(bd);
        if (byDate != 0) return byDate;
      }
      // 4. 같은 날짜 안에서만 최근 생성순
      final byCreated = b.group.createdAt.compareTo(a.group.createdAt);
      if (byCreated != 0) return byCreated;
      // 5. Dart의 List.sort는 stable하지 않다 — 동일 timestamp가 rebuild마다
      //    뒤집히지 않도록 확정적인 최종 tie-break를 둔다.
      return a.group.id.compareTo(b.group.id);
    });

    return keyed.map((e) => e.group).toList();
  }

  /// 모든 슬롯이 시간만료 + TO가 ACTIVE 상태인 경우 자동 cascade close
  ///
  /// ⚠️ F-074: markTOAsExpired 실패 시 Firestore 미갱신 — 낙관적 갱신 설계 (fire-and-forget).
  /// UI는 로컬 isClosed 기준으로 이미 닫힘 처리하므로 사용자 체감 영향 없음. 다음 reload 시 재시도됨.
  void _maybeCascadeCloseExpiredTO(TOGroupItem group, List<TOItem> toItems) {
    final to = group.masterTO;
    if (to.isClosed) return; // 이미 닫힘
    if (to.status == TOStatus.scheduled) return; // 미공개 예약 TO — 건드리지 않음
    if (toItems.isEmpty) return;

    final now = AppClock.now();
    final allExpired = toItems.every(
      (toItem) => CloseStateUtils.isToItemClosed(toItem, to, now),
    );

    if (!allExpired) return;

    // 모두 만료 → Firestore TO 상태를 CLOSED로 업데이트 (cascade)
    // [POSTING-V2-03E.1] 화면이 만료로 판단한 그 시점의 revision을 넘긴다.
    //   그 사이 다른 관리자가 공고를 수정했다면 이 자동 마감은 실패해야 한다.
    _service
        .markTOAsExpired(to.id, expectedEditRevision: to.editRevision)
        .then((_) {
      if (_disposed) return;
      debugPrint('✅ 시간만료 TO 자동 마감: ${to.id}');
      // 다음 reload 시 CLOSED 탭으로 이동됨
    }).catchError((e) {
      debugPrint('❌ 시간만료 TO 자동마감 실패: $e');
    });
  }

  /// contract TO 게시 만료 → Firestore status 동기화
  /// TOModel.isClosed가 이미 런타임 마감으로 판단하지만,
  /// Firestore status가 ACTIVE인 채로 남으면 다른 클라이언트(유저 앱)에 노출되므로
  /// Firestore도 명시적으로 CLOSED로 업데이트한다.
  void _maybeCascadeCloseExpiredContractTOs() {
    for (final group in _items) {
      final to = group.masterTO;
      if (!to.isContractType) continue;
      // Firestore status 기준으로 체크 — isClosed는 이미 isPostingExpired를 포함하므로
      // 'status가 아직 ACTIVE인 것'만 대상으로 Firestore 업데이트
      if (TOStatus.closedStates.contains(to.status)) continue;
      if (to.status == TOStatus.scheduled) continue;
      if (to.status == TOStatus.draft) continue; // 미공개 TO는 만료 처리 대상 아님
      if (!to.isPostingExpired && !to.isDeadlinePassed) continue;

      // [POSTING-V2-03E.1] 위와 동일 — stale revision이면 덮어쓰지 않는다.
      _service
          .markTOAsExpired(to.id, expectedEditRevision: to.editRevision)
          .then((_) {
        if (_disposed) return;
        debugPrint('✅ 게시만료 고정TO Firestore 동기화: ${to.id}');
      }).catchError((e) {
        debugPrint('❌ 게시만료 고정TO Firestore 동기화 실패: $e');
      });
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  /// 이 controller만 다시 로드한다 — [POSTING-V2-02B.2] local only.
  ///
  /// 더 이상 dataRevision을 올리지 않는다. reload()는 mutation뿐 아니라
  /// FCM·앱 복귀·당겨서 새로고침·에러 재시도에서도 호출되므로,
  /// 여기서 전역 신호를 내보내면 데이터가 안 바뀐 경우까지 다른 탭을 로드시킨다.
  /// 다른 화면에 알려야 하는 mutation은 호출부가
  /// [notifyDataChanged]를 명시적으로 호출한다.
  Future<void> reload(BuildContext context) {
    _onExternalReloadCallback?.call();
    return load(context);
  }

  /// [R8-P4.1] 공고 하나만 canonical state로 다시 읽는다.
  ///
  /// 일괄수정은 편집한 공고의 슬롯과 그 공고의 totalRequired만 바꾼다.
  /// 그런데 저장 후에는 [reload]가 돌면서 사업장의 **모든** 공고를 다시 읽고
  /// (callableGetAdminTOs) 모든 flex 공고의 슬롯을 다시 읽었다.
  /// DEV 실측으로 전체 재조회는 서버 기준 ~890ms, 공고 하나는 ~60ms다.
  ///
  /// 값을 클라이언트에서 지어내지 않는다(§10) — 공고 문서와 슬롯을
  /// 서버에서 다시 읽어 교체한다. 읽는 경로는 기존 것 그대로다
  /// (getTOOrFailure / loadFlexSlots).
  ///
  /// 반환값으로 호출부가 "저장 성공 + 갱신 실패"를 구분할 수 있게 한다(§22).
  Future<TOGroupRefreshOutcome> refreshGroup(String toId) async {
    final seq = (_groupRefreshSeq[toId] ?? 0) + 1;
    _groupRefreshSeq[toId] = seq;
    bool stale() => (_groupRefreshSeq[toId] ?? 0) != seq;

    final index = _items.indexWhere((g) => g.id == toId);
    if (index < 0) {
      // 목록에 없는 공고 — 필터 때문일 수도, 방금 사라진 것일 수도 있다.
      // 어느 쪽인지 여기서 단정하지 않는다.
      return TOGroupRefreshOutcome.notInList;
    }

    try {
      final result = await _readTO(toId);
      if (_disposed || stale()) return TOGroupRefreshOutcome.superseded;
      if (result.kind == TOLookupKind.denied) return TOGroupRefreshOutcome.denied;
      if (result.failed) return TOGroupRefreshOutcome.failed;

      final fresh = result.to;
      if (fresh == null) {
        // 문서가 없다 = 삭제됨. 읽기 실패(failed)와 구분된 뒤에만 여기 온다.
        final at = _items.indexWhere((g) => g.id == toId);
        if (at < 0) return TOGroupRefreshOutcome.superseded;
        _items = List<TOGroupItem>.of(_items)..removeAt(at);
        _groupDetailErrorIds.remove(toId);
        _sortItemsForOperations();
        if (!_disposed) notifyListeners();
        return TOGroupRefreshOutcome.removed;
      }

      final rebuilt = TOGroupItem(singleTO: fresh);
      if (fresh.isFlexType) {
        final loaded = await _readSlots(toId, masterTO: fresh);
        if (_disposed || stale()) return TOGroupRefreshOutcome.superseded;
        rebuilt.setGroupTOs(loaded.groupTOs);
        rebuilt.setSlotDates(loaded.slotDates);
        rebuilt.setOperationalDate(priorityDateOf(rebuilt, AppClock.now(),
            detailErrorIds: _groupDetailErrorIds));
      }

      // 같은 자리에 같은 key(toId)로 넣는다 — 펼침 상태는 view가 key로 들고 있다.
      final at = _items.indexWhere((g) => g.id == toId);
      if (at < 0) return TOGroupRefreshOutcome.superseded;
      // 새 list 인스턴스로 교체한다 — 뷰의 필터 캐시가 identical(items) 로
      // 무효화를 판단하므로, 제자리 수정만 하면 낡은 결과가 그대로 그려진다.
      final next = List<TOGroupItem>.of(_items);
      next[at] = rebuilt;
      _items = next;
      _groupDetailErrorIds.remove(toId);
      // 정렬 기준(운영일 등)이 바뀔 수 있으므로 목록만 다시 세운다 — 네트워크 없음.
      _sortItemsForOperations();
      if (!_disposed) notifyListeners();
      return TOGroupRefreshOutcome.refreshed;
    } catch (e) {
      debugPrint('❌ WorkforceController.refreshGroup 실패 ($toId): $e');
      // [POSTING-V2-01B] 실패를 빈 목록·슬롯 없음으로 커밋하지 않는다.
      return TOGroupRefreshOutcome.failed;
    }
  }

  /// [R8-P4.1] 공고별 refresh 세대 토큰 — 빠른 연속 저장에서 늦게 온 응답이
  /// 최신 결과를 덮지 않게 한다(P1C/P1D와 같은 방식).
  final Map<String, int> _groupRefreshSeq = {};

  // ── Lazy Loading ─────────────────────────────────────────

  /// flex TO의 슬롯 목록을 lazy load
  Future<void> loadGroupDetails(BuildContext context, TOGroupItem group) async {
    if (group.isGroupDetailLoaded || _loadingGroupIds.contains(group.id)) return;

    _loadingGroupIds.add(group.id);
    // [POSTING-V2-01B] 재시도 시작 — 이전 실패 표시를 먼저 지운다
    _groupDetailErrorIds.remove(group.id);
    notifyListeners();

    try {
      // [POSTING-V2-02D.1] root load와 같은 single-snapshot loader를 쓴다.
      //   이전에는 slotDates를 toItems에서 파생했는데, 모델 파싱에 실패한
      //   슬롯의 날짜가 여기서 함께 사라졌다.
      //   ([POSTING-V2-03D.1 TC2] 그 원인이던 createdAt 필수 요구는 해소됐다)
      final loaded =
          await _service.loadFlexSlots(group.id, masterTO: group.masterTO);
      group.setGroupTOs(loaded.groupTOs);
      group.setSlotDates(loaded.slotDates);
      // [POSTING-V2-03R.1] 슬롯이 새로 들어왔으니 날짜도 다시 확정한다.
      //   목록 순서는 다음 load에서 맞춰지지만, 카드는 지금 이 값을 보여준다.
      group.setOperationalDate(priorityDateOf(group, AppClock.now(),
          detailErrorIds: _groupDetailErrorIds));
    } catch (e) {
      debugPrint('❌ WorkforceController.loadGroupDetails 실패: $e');
      // [POSTING-V2-01B] 실패를 '슬롯 없음'으로 커밋하지 않는다.
      // setGroupTOs([])를 호출하지 않으므로 isGroupDetailLoaded도 false로 남는다.
      _groupDetailErrorIds.add(group.id);
    } finally {
      _loadingGroupIds.remove(group.id);
      if (!_disposed) notifyListeners();
    }
  }

  /// 슬롯의 업무 상세를 lazy load
  /// [R7-7] 단건/장기 공고의 업무 통계 — 통계가 [TOGroupItem] 에 저장되는 경우.
  ///
  ///   카드가 같은 로딩을 자기 안에 갖고 있었다. 슬롯 단위와 **같은 의미의
  ///   로딩**이므로 owner 를 하나로 모은다. 읽는 함수도 같은 것을 쓴다.
  Future<void> loadGroupWorkDetailStats(TOGroupItem group) async {
    group.resetWorkDetailStats();
    if (!_disposed) notifyListeners();
    try {
      final result = await (_loadWorkDetailStatsOverride?.call(group.masterTO) ??
          _service.loadTOWorkDetails(group.masterTO));
      group.setWorkDetailStats(
        result['workStats'] as Map<String, Map<String, int>>,
        statsFailed: result['statsFailed'] == true,
      );
    } catch (e) {
      debugPrint('❌ WorkforceController.loadGroupWorkDetailStats 실패: $e');
      // [POSTING-V2-01B] 실패를 '확정 0 / 대기 0'으로 커밋하지 않는다
      group.markWorkDetailStatsFailed();
    }
    if (!_disposed) notifyListeners();
  }

  Future<void> loadWorkDetails(TOItem slot) async {
    // [R7-6 §5] 실패한 로드는 다시 읽을 수 있어야 한다.
    //
    //   `markWorkDetailStatsFailed()` 는 `isWorkDetailLoaded = true` 로 만든다
    //   (실패를 '아직 안 읽음'과 구분하기 위해서다). 그래서
    //   `needsWorkDetailLoad` 만 보면 **실패 뒤 재시도가 통째로 막혔다** —
    //   화면은 `확인 필요` 를 보여 주면서 다시 읽지는 않는 상태가 된다.
    //   카드의 자체 재시도 경로는 `resetWorkDetailLoad()` 를 먼저 불러
    //   이 문제를 피하고 있었다. 같은 일을 이쪽에서도 한다.
    if (!slot.needsWorkDetailLoad && !slot.workDetailStatsFailed) return;
    if (slot.workDetailStatsFailed) {
      slot.resetWorkDetailLoad();
      // 실패한 조회가 남긴 seed 0 은 **집계가 아니다.**
      //   실패 flag 만 지우면 다시 읽는 동안 `hasLoadedStats` 가 그 seed 를 성공 집계로
      //   승격해 resolveStats 가 counter(예: 충원 1) 대신 0 을 말했다. 다시 읽는 동안은
      //   모름이므로 seed 를 버려 counter 폴백으로 둔다. 성공 응답이 오면 setWorkDetails 가 채운다.
      slot.workDetailStats = null;
    }
    try {
      final result = await (_loadWorkDetailStatsOverride?.call(
            slot.to,
            slotId: slot.slot?.id,
            slotWorkDetails: slot.slot?.workDetails,
          ) ??
          _service.loadTOWorkDetails(
            slot.to,
            slotId: slot.slot?.id,
            slotWorkDetails: slot.slot?.workDetails,
          ));
      // 데이터 초기화 후 applicationDeadline은 항상 저장되어 있으므로 backfill 불필요
      final workDetails = result['workDetails'] as List<WorkDetailData>;

      slot.setWorkDetails(
        workDetails,
        result['workStats'] as Map<String, Map<String, int>>,
        // [POSTING-V2-01B] 통계 조회 실패를 0으로 표시하지 않도록 전달
        statsFailed: result['statsFailed'] == true,
      );
      if (!_disposed) notifyListeners();
    } catch (e) {
      debugPrint('❌ WorkforceController.loadWorkDetails 실패: $e');
      // [POSTING-V2-01B] 실패를 '확정 0 / 대기 0'으로 커밋하지 않는다
      slot.markWorkDetailStatsFailed();
      if (!_disposed) notifyListeners();
    }
  }
}
