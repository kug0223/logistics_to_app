import '../../utils/server_reject_codes.dart' show actionErrorMessage, adminActionErrorMessage;
import 'package:flutter/material.dart';
import 'my_applications_reads.dart';
import 'tab_revisit_watch.dart';
import '../../presentation/worker_copy_text.dart';
import 'dart:async' show unawaited;
import 'package:provider/provider.dart';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';

import '../../models/core/application_model.dart';
import '../../models/core/business_model.dart' show AttendanceRules;
import '../../utils/attendance_policy_disclosure.dart';
import '../../utils/text_layout.dart';
import '../../utils/perf_log.dart';
import '../../utils/worker_reject_messages.dart';
import '../../models/core/attendance_model.dart';
import '../../models/core/employment_contract_model.dart';
import '../../models/core/monthly_review_model.dart';
import '../../models/core/review_request_model.dart';
import '../../models/core/to_model.dart';
import '../../models/ui/invite_capacity_state.dart';
import '../../models/ui/invite_accept_readiness.dart';
import '../../screens/contract/contract_sign_screen.dart';
import '../../screens/user/interim_settlement_request_screen.dart';
import '../../widgets/dialogs/long_term_work_management_dialog.dart';
import '../../screens/common/job_posting_screen.dart';
import '../../services/contract_service.dart';
import '../../services/firestore_service.dart';
import '../../services/read_bundle_hub.dart';
import '../../services/to_lookup.dart'; // [F318-MYAPP-HIDDEN]
import '../../services/monthly_review_service.dart';
import '../../services/tax_identity_service.dart' show TaxIdentityStatus;
import '../../widgets/dialogs/business_review_dialog.dart';
import '../../providers/user_provider.dart';
import '../../widgets/common/attendance_rule_guide_view.dart';
import '../../widgets/common/loading_widget.dart';
import '../../widgets/common/skeleton_widget.dart';
import '../../widgets/common/app_empty_state.dart';
import '../../widgets/common/keep_words_text.dart';
import '../../widgets/common/adaptive_action_row.dart';
import '../../utils/toast_helper.dart';
import '../../utils/dialog_helper.dart';
import '../../utils/action_guard.dart';
import '../../widgets/dialogs/apply/document_access_consent.dart';
import '../../widgets/dialogs/apply/confirm_cancel_dialog.dart' show ConfirmCancelDialog, ConfirmCancelResult; // [12-07 P7]
import 'apply_prerequisites_screen.dart';
import '../../utils/period_revision_disclosure.dart';
import '../../widgets/user/period_revision_notice_card.dart';
import '../../utils/format_helper.dart';
import '../../utils/expected_daily_wage.dart';
import '../../theme/app_colors.dart';
import '../../theme/light_app_bar_style.dart';
import '../../theme/app_text_styles.dart';
import '../../utils/responsive_helper.dart';
import '../../models/core/confirmed_reassignment_proposal.dart';
import '../../services/confirmed_reassignment_service.dart';
import '../../widgets/dialogs/confirmed_reassignment_sheet.dart';
import '../../time/time.dart';
import '../../presentation/presentation.dart';
import '../../presentation/dday_text.dart';
import '../../api/alfit_api.dart';
import 'user_tab_scope.dart';
import '../../utils/resign_auto_approval.dart';

import '../../utils/renewal_decision_state.dart' show RenewalDecisionState, renewalDecisionStateOf;

part 'my_applications_screen_cards.dart';
part 'my_applications_screen_context.dart';
part 'my_applications_screen_status.dart';
part 'my_applications_screen_actions.dart';
part 'my_applications_screen_states.dart';

// ═══════════════════════════════════════════════════════════════════════════════
// Presentation-layer enums — DB status / ApplicationModel 변경 없음
// ═══════════════════════════════════════════════════════════════════════════════

/// UI 필터 그룹 (DB status와 독립적인 화면 전용 분류)
enum _UiGroup { all, inProgress, confirmed, ended, invited }

extension _UiGroupLabel on _UiGroup {
  String get label {
    switch (this) {
      case _UiGroup.all:        return '전체';
      case _UiGroup.inProgress: return '진행중';
      case _UiGroup.confirmed:  return '확정';
      case _UiGroup.ended:      return '종료';
      case _UiGroup.invited:    return '초대';
    }
  }
}

/// DB status → UI 그룹 매핑 (순수 함수 — 비즈니스 로직 변경 없음)
_UiGroup _statusToGroup(String status) {
  switch (status) {
    case AppStatus.pending:
    case AppStatus.contractPending:
      return _UiGroup.inProgress;
    case AppStatus.confirmed:
      return _UiGroup.confirmed;
    case AppStatus.invited:
    case AppStatus.expired:
      return _UiGroup.invited;
    default: // rejected, canceled, autoCanceled
      return _UiGroup.ended;
  }
}

// ═══════════════════════════════════════════════════════════════════════════════
// 내 지원 화면
// ═══════════════════════════════════════════════════════════════════════════════

/// 내 지원 내역 화면 (재디자인 버전)
class MyApplicationsScreen extends StatefulWidget {
  /// 초기 탭 인덱스 — 홈화면 초대 배너 탭 이동 시 구 인덱스 6('초대') 전달 가능.
  /// .clamp(0, 4)로 새 그룹 인덱스에 자동 대응.
  final int initialTabIndex;

  /// 뒤로가기 버튼 콜백.
  /// - null(기본): Navigator.pop() — 독립 화면으로 push됐을 때
  /// - 함수 전달: TabBarView 임베드 시 상위 탭으로 전환하는 용도
  final VoidCallback? onBack;

  /// [CROSS-DOMAIN-R5.1G.1] 알림이 지목한 지원서.
  ///
  /// `applicationConfirmed` / `applicationRejected` 알림은 특정 지원서 하나에
  /// 대한 소식인데, 여태 목록만 열어 어느 건인지 말하지 않았다(N3 미충족).
  /// 여기에 id를 주면 **현재 데이터로** 그 건을 찾아 카드 탭과 같은 화면을
  /// 연다. payload에 담긴 과거 상태는 쓰지 않는다 — 열리는 것은 지금 읽은
  /// Application이다. null이면 예전처럼 목록만 연다(legacy payload).
  final String? focusApplicationId;

  /// [R7-P2-2 후속 P22-M] 목록을 만들 때의 읽기 경계. production 은 null.
  final MyApplicationsReads? reads;

  /// [E1-MYA] 상태 판정이 보는 시계. production 은 null().
  ///   확정 근무가 '지났는가' 는 이 한 값으로 갈리므로 테스트가 쥘 수 있어야 한다.
  final DateTime Function()? clock;

  const MyApplicationsScreen({
    super.key,
    this.initialTabIndex = 0,
    this.onBack,
    this.focusApplicationId,
    this.reads,
    this.clock,
  });

  @override
  State<MyApplicationsScreen> createState() => _MyApplicationsScreenState();
}

class _MyApplicationsScreenState extends State<MyApplicationsScreen>
    with AutomaticKeepAliveClientMixin {
  // [R4-T1 분할] part 파일의 extension 이 setState 를 부를 수 있게 한다(동작 그대로 · protected 경고 회피).
  @override
  void setState(VoidCallback fn) => super.setState(fn);

  // 일자리 탭의 '내 지원'(TabBarView 안 · onBack 있음)으로 들어 있을 때는 탭을 오가도 상태를 버리지 않는다.
  //   예전에는 탭을 바꿀 때마다 화면이 버려져 돌아오면 첫 로드(목록·공고·계약·후기·근태)를 처음부터 다시 했다.
  //   새로고침·재시도·다시 지원 뒤 갱신은 그대로 다시 읽는다. 단독 화면(route)에는 영향이 없다.
  @override
  bool get wantKeepAlive => widget.onBack != null;

  DateTime _now() => (widget.clock ?? AppClock.now)();
  /// [R5.3E.2] 나에게 온 진행 중인 근무 변경 제안.
  List<ConfirmedReassignmentProposal> _reassignProposals = const [];
  // ─── 포맷터 캐싱 ──────────────────────────────────────────────────────────
  // [R1.2] 근무 날짜(workDate)는 FormatHelper의 KST 변환을 쓴다 — 여기에
  //   DateFormat을 다시 만들지 않는다.
  // [ISG2] 초대 만료 '시각' 포맷터(`MM.dd HH:mm`)도 지웠다. 이 화면이
  //   직접 가지고 있으면 기기 시간대 성분이 찍힌다 —
  //   `FormatHelper.formatKstMonthDayTime` 한 곳이 KST 로 고정한다.

  // ─── 서비스 ───────────────────────────────────────────────────────────────
  final FirestoreService    _firestoreService = FirestoreService();
  final ContractService     _contractService  = ContractService();
  late final MyApplicationsReads _reads =
      widget.reads ?? MyApplicationsReads.of(_firestoreService, _contractService);
  final MonthlyReviewService _reviewService   = MonthlyReviewService();
  final ScrollController    _scrollController = ScrollController();

  // ─── 데이터 상태 (변경 없음) ───────────────────────────────────────────────
  List<_ApplicationWithTO>              _applications  = [];
  Map<String, EmploymentContractModel>  _contractMap   = {};
  Map<String, MonthlyReviewModel?>      _reviewMap     = {};
  final Map<String, TOModel>            _toCache       = {};

  /// 조회에 실패한 공고 id — 삭제된 공고와 다르다.
  final Set<String>                     _toLoadFailedIds = {};

  /// 읽기 권한 거절(permission-denied)을 받은 공고 id — 일시 실패([_toLoadFailedIds])와 다르다.
  ///   '새로고침하면 다시 보여요' 같은 복구 약속을 하지 않고, 지금 볼 수 없다는 사실만 말한다.
  final Set<String>                     _toDeniedIds = {};
  final Map<String, MonthlyReviewModel?> _reviewKeyCache = {};
  /// [R6 J14] 리뷰 작성 여부를 못 읽은 지원서 id — '리뷰 없음'(작성 권유)과 다르다. 다음 읽기가 성공하면 빠진다.
  final Set<String> _reviewUnknownAppIds = {};
  bool _contractsLoaded = false;

  /// [E1-MYA] 확정 근무가 실제로 어떻게 끝났는지 — applicationId 로 건다.
  ///
  ///   키는 출퇴근 화면·홈과 **같은 것**(`attendance.applicationId`)이다.
  ///   새 식별자를 만들지 않는다.
  final Map<String, AttendanceModel> _attendanceByApp = {};

  /// 이미 읽은 (year, month) — 같은 달을 두 번 읽지 않는다.
  final Set<String> _attendanceMonths = {};

  /// [ERROR ≠ ZERO] 근태를 **못 읽었다**. "근무 기록이 없다"와 다르다.
  ///   못 읽었으면 완료도 노쇼도 말하지 않는다.
  bool _attendanceFailed = false;

  /// [R8-P7.3] 계약 조회가 실패했다 — "계약이 아직 없다"와 다른 상태다.
  ///   실패를 빈 맵으로 두면 화면이 "관리자가 계약서를 준비 중"이라고
  ///   단정하고 서명 버튼을 숨긴다. 그 둘을 갈라 놓는다.
  bool _contractsFailed = false;

  /// [DU547] 가장 최근 목록 조회(_loadApplications)가 실패했다 — "지원이 없다"와 다르다.
  bool _loadFailed = false;

  /// [DU553] 다음 페이지(_loadMore) 목록 읽기가 실패했다 — 받은 목록 · 더 있음은 그대로 두고 목록 끝에서 그 페이지만 다시 읽는다.
  bool _moreFailed = false;

  /// [DU554] 받은 목록이 있던 채 다시 읽기(_loadApplications)가 실패했다 — 직전 목록을 되돌려 두고 칩 아래에 안내 + 다시 시도.
  bool _stale = false;

  bool   _isLoading      = true;
  bool   _fetchInProgress = false;
  bool   _isLoadingMore  = false;
  bool   _hasMore        = true;
  String? _lastDocId;

  // ─── UI 상태 ──────────────────────────────────────────────────────────────
  /// 현재 선택된 그룹 인덱스 (0: 전체 … 4: 초대)
  int _selectedGroupIdx = 0;

  // M-2: 필터 결과 캐시
  List<_ApplicationWithTO>? _cachedFiltered;
  int _cachedGroupIdx = -1;

  int _autoLoadCount = 0;
  static const int _maxAutoLoad = 5;
  static const int _pageSize    = 20;

  // ── 고른 묶음이 비면 다음 페이지를 이어 읽는 자동 연쇄의 예산 ─────
  //   예전에는 페이지 상한(5)만 있었고, 상한에 닿으면 `_hasMore = false` 로 **끝이라고 단정**해
  //   '이 묶음에 해당하는 지원이 없다'를 말했다(서버는 끝이라고 하지 않았다). 이제 페이지·시간 두 상한 중
  //   먼저 닿으면 자동 요청만 멈추고 hasMore 는 서버 값 그대로 — 목록 끝에서 "여기까지 확인했어요 · 더 찾아보기".
  static const Duration _maxAutoLoadElapsed = Duration(seconds: 8);
  DateTime? _autoLoadStartedAt;
  bool _autoLoadStopped = false;

  void _resetAutoLoad() {
    _autoLoadCount = 0;
    _autoLoadStartedAt = null;
    _autoLoadStopped = false;
  }

  /// 사용자가 고른 "더 찾아보기" — 같은 묶음·커서의 다음 페이지를 새 예산으로.
  void _loadMoreByUser() {
    setState(_resetAutoLoad);
    _loadMore();
  }

  /// 당겨서 새로고침·다시 시도 — 공고 정보까지 새로 읽는다(변경 뒤 자동 재조회는 공고 캐시를 둔다).
  Future<void> _refreshByUser() => _loadApplications(refreshTOs: true);

  // ── 초대 수락의 세무 축 미리 읽기(공고 상세 `_takeTaxStatus` 와 같은 규칙) ─────
  //   목록에 초대가 있으면 목록을 받은 직후 출발시킨다. 60초 안·성공일 때만 쓰고 아니면 누를 때 다시 읽는다.
  //   판정은 그대로 — 최종 판단은 callableAcceptTOInvitation 이다.
  static const Duration _taxPrefetchMaxAge = Duration(seconds: 60);
  Future<TaxIdentityStatus>? _taxPrefetch;
  DateTime? _taxPrefetchAt;

  void _maybePrefetchTax() {
    if (_taxPrefetch != null) return;
    final hasInvite =
        _applications.any((e) => e.application.status == AppStatus.invited);
    if (!hasInvite) return;
    _taxPrefetchAt = _now();
    _taxPrefetch = _reads
        .taxStatus()
        .catchError((Object _) => const TaxIdentityStatus.unknown());
  }

  Future<TaxIdentityStatus> _takeTaxStatus() async {
    final pending = _taxPrefetch;
    final at = _taxPrefetchAt;
    _taxPrefetch = null;
    _taxPrefetchAt = null;
    if (pending != null &&
        at != null &&
        _now().difference(at) < _taxPrefetchMaxAge) {
      final status = await pending;
      if (!status.loadFailed) return status;
    }
    return _reads.taxStatus();
  }

  // ─── 진행 중 action 상태 ──────────────────────────────────────────────────
  final Set<String> _cancellingIds        = {};
  final Set<String> _acceptingIds         = {};
  // [INVITE-PREACCEPT] 서류 열람 동의 진행 중인 초대.
  final Set<String> _consentingIds        = {};
  final Set<String> _decliningIds         = {};
  final Set<String> _reviewDialogOpenIds  = {};
  bool _isContractSignOpening             = false;

  // ─── 생명주기 ─────────────────────────────────────────────────────────────

  /// [impl_27b · L48 같은 꼴] 변경 제안 읽기 차례 — 늦게 끝난 옛 목록이 응답 뒤 새 목록을 덮지 않게.
  int _proposalsGen = 0;

  // [12-06 FSM 실기기 O1] 다른 탭·상세에서 지원·취소·재지원하면 이 목록이 낡은 채 남았다(당겨서 새로고침해야 맞음).
  //   일자리 탭과 같은 공용 감시(TabRevisitWatch) — 다시 보일 때 내 지원 캐시 세대가 읽은 뒤 바뀌었으면 다시 읽는다.
  //   숨은 동안 network 0 · 세대가 같으면 읽기 0.
  late final TabRevisitWatch _revisit = TabRevisitWatch(onRevisit: _onRevisit);
  int? _appsRevAtLoad;

  void _onRevisit() {
    if (!mounted || _fetchInProgress) return;
    final uid = Provider.of<UserProvider>(context, listen: false).currentUser?.uid;
    if (uid == null) return;
    if (_firestoreService.myApplicationsGenerationOf(uid) != _appsRevAtLoad) unawaited(_loadApplications());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _revisit.updateFrom(context);
  }

  @override
  void initState() {
    super.initState();
    _revisit.attach();
    // 구 initialTabIndex(최대 6) → 새 그룹 인덱스(최대 4)로 clamp
    _selectedGroupIdx = widget.initialTabIndex.clamp(0, _UiGroup.values.length - 1);
    _scrollController.addListener(_onScroll);
    // 내 지원 첫 진입 — 첫 내용 = 지원 목록(공고·계약·후기·근태 합류) · 완료 = + 재배치 제안.
    final perf = PerfScreen.begin('PERF_SCREEN', 'myApplications');
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // [bundle3] 첫 진입 읽기(지원 목록 첫 쪽 · 변경 제안 · 계약 · 근태 달)를 한 왕복으로 미리 받는다 — loader 는 그대로.
      final prefetch = _prefetchFirstEntry();
      final a = _loadApplications().whenComplete(() => perf?.first(n: _applications.length));
      // [R5.3E.2] 지원서 목록과 독립이다 — 제안은 별도 entity이고,
      //   Application 목록에는 나타나지 않는다(아직 좌석을 잡지 않았다).
      final b = _loadReassignProposals();
      Future.wait([a, b]).whenComplete(() {
        perf?.done();
        prefetch?.release();
      }).ignore();
    });
  }

  /// [bundle3] 내 지원 첫 진입 읽기 묶음 — `_loadApplications`·`_loadReassignProposals` 가 부를 호출과 같은 이름·인자.
  ///   계약·근태 달은 홈이 받아 둔 내 지원 내역(캐시)으로 짐작한다 — 확정 근무가 없으면 계약을 받지 않고,
  ///   근태는 첫 쪽에 들 지원서의 지난 확정 근무 달만(이미 받아 둔 달 제외). 짐작이 틀린 항목은 쓰이지 않는다.
  ///   시험 대역(widget.reads)이 있으면 하지 않는다.
  ReadBundleHandle? _prefetchFirstEntry() {
    if (widget.reads != null) return null;
    final uid = Provider.of<UserProvider>(context, listen: false).currentUser?.uid;
    if (uid == null) return null;
    final svc = FirestoreService();
    final cached = svc.peekMyApplications(uid);
    final items = <ReadBundleItem>[
      const ReadBundleItem('callableGetMyApplications', {'limit': _pageSize}),
      const ReadBundleItem('callableGetMyConfirmedReassignmentProposals', {}),
    ];
    if (cached != null) {
      final page = [...cached]..sort((a, b) => b.appliedAt.compareTo(a.appliedAt));
      final first = page.take(_pageSize).toList();
      if (first.any((a) => a.status == AppStatus.confirmed || a.status == AppStatus.contractPending)) {
        items.add(const ReadBundleItem('getMyContracts', {'pageSize': 200}));
      }
      final today = FormatHelper.toKstDate(_now());
      final months = <String, DateTime>{};
      for (final app in first) {
        if (!AppStatus.confirmedStatuses.contains(app.status)) continue;
        final rd = _reviewDate(app);
        if (rd == null) continue;
        final d = FormatHelper.toKstDate(rd);
        if (d.isAfter(today)) continue;
        months['${d.year}-${d.month}'] = d;
      }
      for (final d in months.values.take(6)) {
        if (svc.hasMyMonthlyAttendancesReady(userId: uid, year: d.year, month: d.month)) continue;
        items.add(ReadBundleItem('getMyMonthlyAttendances', {'year': d.year, 'month': d.month}));
      }
    }
    // [F317-INVALIDATION] 손잡이를 남겨 첫 로드 전에 화면을 떠나면 dispose 에서 버린다.
    return _firstEntryPrefetch = ReadBundleHub.instance.prefetch(items, perfCall: 'myApplications/readBundle');
  }

  /// [F317-INVALIDATION] 첫 진입 읽기 묶음 손잡이 — 첫 로드가 끝나거나 화면이 닫히면 release.
  ReadBundleHandle? _firstEntryPrefetch;

  @override
  void dispose() {
    // [F317-INVALIDATION] 떠난 화면이 미리 받아 둔(받는 중인) 지원·근태 응답을 남기지 않는다 —
    //   첫 페이지를 기다리던 loader 가 늦게 깨어나 옛 슬롯을 소비·캐시 저장하는 경로를 끊는다.
    _firstEntryPrefetch?.release();
    _revisit.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  // ─── 스크롤 무한 로딩 ─────────────────────────────────────────────────────

  void _onScroll() {
    if (_scrollController.position.pixels >=
            _scrollController.position.maxScrollExtent - 200 &&
        !_isLoading &&
        !_isLoadingMore &&
        !_moreFailed && // [DU553] 못 읽은 페이지는 목록 끝 다시 시도로만 다시 읽는다(스크롤 자동 재호출 0)
        _hasMore) {
      _loadMore();
    }
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // 데이터 로딩 — 기존 로직 그대로 유지
  // ═══════════════════════════════════════════════════════════════════════════

  /// [refreshTOs] — 사용자가 직접 새로고침했다(공고 정보도 새로 읽는다).
  Future<void> _loadApplications({bool refreshTOs = false}) async {
    if (!mounted) return;
    if (_fetchInProgress) return;
    _fetchInProgress = true;
    final uid = Provider.of<UserProvider>(context, listen: false).currentUser?.uid;
    if (uid == null) {
      // 잠금을 켠 채 돌아가면 스켈레톤이 끝나지 않고 새로고침 · 다시 시도도 영구히 막혔다(finally 를 거치지 않음).
      //   잠금을 풀고 실패 본문(다시 시도)으로 간다 — 다시 로그인한 뒤 다시 시도하면 읽는다.
      _fetchInProgress = false;
      ToastHelper.showError('로그인이 필요합니다.');
      setState(() {
        _isLoading = false;
        _loadFailed = _applications.isEmpty;
      });
      return;
    }
    // [12-06 FSM 소급 C5] 시작 때 세대를 기록하되, 읽기가 실패하면 이전 값으로 되돌린다 — 실패한 자동 재조회가
    //   세대를 소비해 다음 재방문의 자동 재시도가 사라지지 않게(성공 경로 변경 0).
    final revBeforeLoad = _appsRevAtLoad;
    _appsRevAtLoad = _firestoreService.myApplicationsGenerationOf(uid);

    // [DU554] 받은 목록이 있으면 비우기 전에 떠 둔다(비우는 Map/Set 은 사본) — 다시 읽기가 실패하면 되돌린다.
    //   최초 · 이전 0건 · 이전 실패(목록 빈 채)면 떠 두지 않는다 → DU547 실패 본문(지원 없음 · 성공 0건으로 보이지 않게).
    final prev = _applications.isEmpty
        ? null
        : (apps: _applications, lastDocId: _lastDocId, hasMore: _hasMore, moreFailed: _moreFailed,
            contractsLoaded: _contractsLoaded, contractsFailed: _contractsFailed, attFailed: _attendanceFailed,
            toCache: Map.of(_toCache), toFailed: Set.of(_toLoadFailedIds), toDenied: Set.of(_toDeniedIds),
            reviewKeys: Map.of(_reviewKeyCache),
            attMonths: Set.of(_attendanceMonths), attByApp: Map.of(_attendanceByApp));
    // 사용자가 직접 새로고침했다 — 이 계정의 '권한 거절' 세션 기억을 버리고 다시 확인한다.
    if (refreshTOs) TODeniedSessionCache.clearFor(uid);
    // 받은 목록이 있으면 **비우지 않고**(뼈대·깜빡임 0) 다시 읽어 성공하면 바꾼다(SWR).
    //   공고 정보 캐시는 둔다(사용자 새로고침이면 비운다). 근태는 다시 읽는다(달 표시만 비운다 — 보이는 값은 성공 때 바뀐다).
    //   실패는 위 DU554 그대로 — 직전 목록 + 안내. 최초·이전 0건·이전 실패는 예전 경로(뼈대 → 결과/실패 본문)다.
    final swr = prev != null;
    if (swr) {
      setState(() {
        _resetAutoLoad();
        _moreFailed = false;
        _stale      = false;
        if (refreshTOs) _toCache.clear();
        _reviewKeyCache.clear();
        _attendanceMonths.clear();
      });
      // 이 회차의 근태 실패만 남게 한다(화면에는 성공·실패 때 함께 반영된다).
      _attendanceFailed = false;
    } else {
    setState(() {
      _resetAutoLoad();
      _isLoading = true;
      _applications  = [];
      _lastDocId     = null;
      _hasMore       = true;
      _moreFailed    = false; // [DU553] 다시 읽기는 첫 페이지부터 — 앞 페이지 실패 표시도 내린다
      _stale         = false; // [DU554] 읽는 동안은 스켈레톤 — 안내도 내린다(실패하면 catch 가 다시 세운다 · 성공이면 내린 채)
      _contractsLoaded = false;
      _contractsFailed = false;
      _toCache.clear();
      _reviewKeyCache.clear();
      _cachedFiltered = null;
      // [ATTENDANCE-SCREEN-REFRESH] 전체 다시 읽기(새로고침·재시도·복귀)는 근태도 다시
      //   읽는다. 월 키를 한 번 넣으면 비우지 않아, 출근한 뒤 새로고침해도 '오늘 근무
      //   예정이에요'가 남았다(DEVICE 10/20 12:38, 근태 조회 0). 실패 표시도 함께
      //   되돌린다 — 예전에는 한 번 실패하면 '다시 시도' 뒤에도 영구히 실패였다.
      //   다음 페이지 로드(_loadMore)는 이 집합을 그대로 써서 같은 달을 다시 읽지 않는다.
      _attendanceMonths.clear();
      _attendanceByApp.clear();
      _attendanceFailed = false;
    });
    }

    try {
      unawaited(_reads.autoExpirePending(uid).catchError((e) {
        debugPrint('⚠️ autoExpirePendingApplications 실패 (무시): $e');
      }));

      final page = await PerfLog.timed('PERF_SCREEN.call', 'myApplications/page', () => _reads.myApplicationsPaged(
        uid: uid, pageSize: _pageSize,
      ));
      // [F317-INVALIDATION] 첫 페이지를 기다리는 사이 화면을 떠났으면(또는 로그아웃으로 계정이 바뀌었으면)
      //   계약·근태 등 뒤따르는 읽기를 출발시키지 않는다 — 폐기된 loader 가 옛 미리 받기를 소비하거나
      //   새 세션 계정으로 다시 읽지 않게. (finally 가 잠금을 푼다)
      if (!mounted) return;
      if (Provider.of<UserProvider>(context, listen: false).currentUser?.uid != uid) {
        // 이 회차는 옛 계정 것이다 — 그 목록을 새 계정 화면에 남기지 않고 다시 시도 본문으로.
        setState(() {
          _applications = [];
          _isLoading = false;
          _loadFailed = true;
          _stale = false;
          _cachedFiltered = null;
        });
        return;
      }
      final items      = page['items'] as List<ApplicationModel>;
      // [L21] 계약·후기·근태는 지원서 필드만 본다(공고 불필요) — 공고 읽기(R2)와 **동시에** 출발한다.
      //   예전에는 공고를 다 읽은 뒤에야 출발해 한 왕복이 더 걸렸다. 실패 처리·판정은 그대로다.
      final bare = _withoutTO(items);

      final initResults = await Future.wait([
        PerfLog.timed('PERF_SCREEN.call', 'myApplications/tos', () => _attachTOInfo(items)),
        // 계약 조회가 실패해도 지원 목록 자체는 유효하다 — 전체를 ERROR 로
        // 만들지 않는다. 대신 실패했다는 사실을 남겨 "계약 없음"과 구분한다.
        _loadContracts(uid, bare).catchError((e) {
          debugPrint('⚠️ 계약 조회 실패 (목록은 유지): $e');
          _contractsFailed = true;
          return <String, EmploymentContractModel>{};
        }),
        _loadWrittenReviews(uid, bare).catchError((_) => <String, MonthlyReviewModel?>{}),
        // [E1-MYA] 근태는 목록과 **같은 왕복**에 합류한다. 실패해도 목록은
        //   그대로 그리고, 실패했다는 사실만 남겨 완료 단정을 막는다.
        _loadAttendances(uid, bare),
      ]);
      final appWithTOs  = initResults[0] as List<_ApplicationWithTO>;
      final contractMap = initResults[1] as Map<String, EmploymentContractModel>;
      final reviewMap   = initResults[2] as Map<String, MonthlyReviewModel?>;

      if (mounted) {
        setState(() {
          _applications  = appWithTOs;
          _contractMap   = contractMap;
          _reviewMap     = reviewMap;
          _lastDocId     = page['lastDocId'] as String?;
          _hasMore       = page['hasMore'] as bool;
          _isLoading     = false;
          _loadFailed    = false;
          _cachedFiltered = null;
        });
        _maybePrefetchTax(); //
        // [발견·수정] 처음 연 묶음(예: 홈 초대 배너 → '초대')이 첫 페이지에 없으면 화면이 빈 채 멈췄다 —
        //   이어읽기는 묶음을 바꿀 때·다음 페이지 뒤에만 걸렸고, 빈 목록에서는 스크롤도 생기지 않는다.
        //   묶음 전환과 같은 방식으로 이어 읽는다(자동 예산 안 · 서버 hasMore 그대로).
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _filteredApplications.isEmpty && _hasMore && !_isLoadingMore) {
            _loadMore();
          }
        });
        // [CROSS-DOMAIN-R5.1G.1] 지목된 지원서가 있으면 지금 읽은 데이터로 연다.
        unawaited(_focusRequestedApplication());
      }
    } catch (e) {
      debugPrint('❌ 지원 내역 로드 실패: $e');
      _appsRevAtLoad = revBeforeLoad;
      if (mounted) {
        // [DU547] 실패는 본문 안내(지원 내역을 불러오지 못했어요 + 다시 시도)가 남아서 말한다 — 같은 뜻의 토스트는 띄우지 않고
        //   원인 안내(네트워크 · 권한 · 시간 초과 등)만 이전처럼 토스트로 둔다.
        final reason = _firestoreErrMsg(e, '');
        if (reason.isNotEmpty) ToastHelper.showError(reason);
        setState(() {
          _isLoading  = false;
          // [DU554] 떠 둔 목록이 있으면 실패 전 그대로(비운 근태를 두면 옛 카드가 '근무 기록이 없어요'로 거짓 단정) + 안내. 없으면 DU547 실패 본문.
          _loadFailed = prev == null;
          _stale      = prev != null;
          if (prev != null) {
            _applications     = prev.apps;
            _lastDocId        = prev.lastDocId;
            _hasMore          = prev.hasMore;
            _moreFailed       = prev.moreFailed;
            _contractsLoaded  = prev.contractsLoaded;
            _contractsFailed  = prev.contractsFailed;
            _attendanceFailed = prev.attFailed;
            _toCache..clear()..addAll(prev.toCache);
            _toLoadFailedIds..clear()..addAll(prev.toFailed);
            _toDeniedIds..clear()..addAll(prev.toDenied);
            _reviewKeyCache..clear()..addAll(prev.reviewKeys);
            _attendanceMonths..clear()..addAll(prev.attMonths);
            _attendanceByApp..clear()..addAll(prev.attByApp);
            _cachedFiltered   = null;
          }
        });
      }
    } finally {
      _fetchInProgress = false;
    }
  }

  /// [CROSS-DOMAIN-R5.1G.1] 알림이 지목한 지원서를 **현재 상태로** 연다.
  ///
  ///   · 첫 로드 한 번만 동작한다(뒤로 돌아온 뒤 다시 열리지 않는다).
  ///   · 방금 읽은 목록에서 id로 찾는다 — payload의 과거 상태를 쓰지 않는다.
  ///   · 목록은 페이지 단위라 첫 페이지에 없을 수 있다. 그때는 그 문서 하나만
  ///     읽고, **본인 소유인지 확인한 뒤** 연다. 남의 지원서 id를 들고 와도
  ///     열리지 않는다(서버 규칙과 이중 방어).
  ///   · 찾지 못하면 조용히 목록만 두지 않고 이유를 말한다.
  bool _focusHandled = false;

  Future<void> _focusRequestedApplication() async {
    final wanted = widget.focusApplicationId;
    if (wanted == null || wanted.isEmpty || _focusHandled) return;
    _focusHandled = true;

    _ApplicationWithTO? hit;
    for (final e in _applications) {
      if (e.application.id == wanted) { hit = e; break; }
    }

    if (hit == null) {
      // 첫 페이지 밖일 수 있다 — 그 한 건만 확인한다.
      final uid = context.read<UserProvider>().currentUser?.uid;
      try {
        final one = await _firestoreService.getApplicationOnce(wanted);
        if (!mounted) return;
        if (one == null || uid == null || one.uid != uid) {
          ToastHelper.showWarning('지원 정보를 찾을 수 없습니다.');
          return;
        }
        final withTO = await _attachTOInfo([one]);
        if (!mounted || withTO.isEmpty) {
          if (mounted) ToastHelper.showWarning('지원 정보를 찾을 수 없습니다.');
          return;
        }
        hit = withTO.first;
      } catch (e) {
        debugPrint('⚠️ [R5.1G.1] 지목된 지원서 조회 실패: $e');
        if (mounted) ToastHelper.showError('지원 정보를 불러오지 못했습니다.');
        return;
      }
    }

    if (!mounted) return;
    final to = hit.to;
    final app = hit.application;
    // [CROSS-DOMAIN-R5.3D] 공고가 사라졌다고 **초대까지** 없어지지 않는다.
    //   약속은 Application에 남아 있고 근로자는 그 조건을 보고 답할 수 있어야
    //   한다. 상세 화면이 공고 없이도 초대 조건을 보여주는 fallback을 갖는다.
    //   초대가 아닌 건은 지금처럼 목록의 삭제 카드가 canonical 표현이다.
    if (to == null || to.isSoftDeleted) {
      if (app.status != 'INVITED') {
        // 공고를 못 읽는 이유는 삭제만이 아니다(비공개·권한·연결) — 약속은 목록 카드에 남아 있다.
        ToastHelper.showWarning('공고 상세를 열 수 없어요');
        return;
      }
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => JobPostingScreen(
            toId: app.toId,
            myApplication: app,
            myContract: _contractMap[app.id],
          ),
        ),
      ).then((changed) {
        if (changed == true && mounted) _loadApplications();
      });
      return;
    }
    // 카드 탭과 **같은** 목적지 — 새 상세 화면을 만들지 않는다.
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => JobPostingScreen(
          to: to,
          workDetails: to.workDetails,
          myApplication: app,
          myContract: _contractMap[app.id],
        ),
      ),
    ).then((changed) {
      if (changed == true && mounted) _loadApplications();
    });
  }

  String _firestoreErrMsg(dynamic e, String fallback) {
    if (e is FirebaseException) {
      return switch (e.code) {
        ApiCode.unavailable || ApiCode.networkRequestFailed => '네트워크 연결을 확인해 주세요.',
        ApiCode.permissionDenied => '권한이 없습니다. 관리자에게 문의하세요.',
        ApiCode.notFound => '데이터를 찾을 수 없습니다.',
        ApiCode.deadlineExceeded || ApiCode.cancelled => '요청 시간이 초과되었습니다.',
        _ => fallback,
      };
    }
    return fallback;
  }

  Future<void> _loadMore() async {
    if (_isLoadingMore || !_hasMore || _lastDocId == null) return;
    if (_fetchInProgress) return;
    if (!mounted) return;
    final uid = Provider.of<UserProvider>(context, listen: false).currentUser?.uid;
    if (uid == null) return;

    setState(() {
      _isLoadingMore = true;
      _moreFailed    = false;
    });
    try {
      final page = await _reads.myApplicationsPaged(
        uid: uid, pageSize: _pageSize, startAfterDocId: _lastDocId,
      );
      final items      = page['items'] as List<ApplicationModel>;
      final bare       = _withoutTO(items); // [L21] 공고 읽기와 동시 출발
      final moreResults = await Future.wait([
        _attachTOInfo(items),
        // [R8-P7.3] 계약 조회 실패가 다음 페이지 전체를 날리지 않게 한다.
        //   실패 사실만 남기고 목록은 이어 붙인다.
        _contractsLoaded
            ? Future.value(<String, EmploymentContractModel>{})
            : _loadContracts(uid, bare).catchError((e) {
                debugPrint('⚠️ 계약 조회 실패 (목록은 유지): $e');
                _contractsFailed = true;
                return <String, EmploymentContractModel>{};
              }),
        _loadWrittenReviews(uid, bare),
        // [E1-MYA] 다음 페이지의 지난 근무도 근태를 보고 말해야 한다.
        //   이미 읽은 달은 건너뛰므로 보통 추가 왕복이 없다.
        _loadAttendances(uid, bare),
      ]);
      final appWithTOs   = moreResults[0] as List<_ApplicationWithTO>;
      final newContracts = moreResults[1] as Map<String, EmploymentContractModel>;
      final newReviews   = moreResults[2] as Map<String, MonthlyReviewModel?>;

      if (mounted) {
        setState(() {
          _applications  = [..._applications, ...appWithTOs];
          _contractMap   = {..._contractMap,   ...newContracts};
          _reviewMap     = {..._reviewMap,     ...newReviews};
          _lastDocId     = page['lastDocId'] as String?;
          _hasMore       = page['hasMore'] as bool;
          _isLoadingMore = false;
          _cachedFiltered = null;
        });
        final filtered = _filteredApplications;
        if (filtered.isEmpty && _hasMore && !_isLoadingMore) {
          // 페이지·시간 두 상한 안에서만 자동으로 잇는다. 닿으면 멈추기만 한다 —
          //   hasMore 를 false 로 바꿔 '없다'고 단정하지 않는다(서버가 끝이라고 한 때만 끝).
          final started = _autoLoadStartedAt ??= _now();
          if (_autoLoadCount < _maxAutoLoad &&
              _now().difference(started) < _maxAutoLoadElapsed) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted && _filteredApplications.isEmpty && _hasMore && !_isLoadingMore) {
                _autoLoadCount++;
                _loadMore();
              }
            });
          } else {
            setState(() => _autoLoadStopped = true);
          }
        }
      }
    } catch (e) {
      debugPrint('❌ 추가 로드 실패: $e');
      if (mounted) {
        // [DU553] 목록 끝 안내(지원 내역을 더 불러오지 못했어요 + 다시 시도)가 남아서 말한다 — 같은 뜻 토스트는 띄우지 않고
        //   원인 안내(네트워크 · 권한 · 시간 초과 등)만 이전처럼 토스트로 둔다(DU547 첫 조회와 같은 처리).
        final reason = _firestoreErrMsg(e, '');
        if (reason.isNotEmpty) ToastHelper.showError(reason);
        setState(() {
          _isLoadingMore = false;
          _moreFailed    = true;
        });
      }
    }
  }

  /// [L21] 공고 없이 지원서만 — 계약·후기·근태 읽기는 `application` 필드만 쓴다.
  List<_ApplicationWithTO> _withoutTO(List<ApplicationModel> apps) =>
      [for (final a in apps) _ApplicationWithTO(application: a)];

  /// 공고 한 건 — 못 읽은 이유까지. 예전 모양만 준 읽기 경계는 '못 읽음 = 일시 실패'.
  Future<TOLookup> _lookupTO(String toId) {
    final f = _reads.toLookup;
    if (f != null) return f(toId);
    return _reads.toOrFailure(toId).then(TOLookup.fromLegacy);
  }

  /// 지금 로그인한 계정 — 권한 거절 세션 기억의 칸. 모르면 null(기억을 쓰지 않고 읽는다).
  String? _sessionUidOrNull() {
    if (!mounted) return null;
    try {
      return Provider.of<UserProvider>(context, listen: false).currentUser?.uid;
    } catch (_) {
      return null;
    }
  }

  Future<List<_ApplicationWithTO>> _attachTOInfo(List<ApplicationModel> apps) async {
    final toIds = apps.map((a) => a.toId).whereType<String>().toSet().toList();
    if (toIds.isEmpty) {
      return apps.map((a) => _ApplicationWithTO(application: a, to: null)).toList();
    }
    final uncachedIds = toIds.where((id) => !_toCache.containsKey(id)).toList();
    if (uncachedIds.isNotEmpty) {
      // 이 세션 · 이 계정에서 이미 권한 거절을 받은 공고는 진입할 때마다 다시 묻지 않는다
      //   (세션이 바뀌거나 사용자가 직접 새로고침하면 다시 확인 — 영구 저장 0).
      final uid = _sessionUidOrNull();
      final fetchIds = <String>[];
      for (final id in uncachedIds) {
        if (uid != null && TODeniedSessionCache.isDenied(uid, id)) {
          _toDeniedIds.add(id);
          _toLoadFailedIds.remove(id);
        } else {
          fetchIds.add(id);
        }
      }
      // 못 읽은 공고를 '삭제된 공고'로 말하지 않는다.
      //   근로자에게는 자기 약속이 사라진 것처럼 읽힌다.
      final fetched = await Future.wait(fetchIds.map(_lookupTO));
      for (var i = 0; i < fetchIds.length; i++) {
        final id = fetchIds[i];
        final r = fetched[i];
        switch (r.kind) {
          case TOLookupKind.found:
            _toCache[r.to!.id] = r.to!;
            _toLoadFailedIds.remove(id);
            _toDeniedIds.remove(id);
            if (uid != null) TODeniedSessionCache.forget(uid, id);
          case TOLookupKind.denied:
            _toDeniedIds.add(id);
            _toLoadFailedIds.remove(id);
            if (uid != null) TODeniedSessionCache.markDenied(uid, id);
          // [J18] 인증 실패는 권한 거절 기억에 넣지 않는다 — 재인증·새로고침 때 다시 읽는다(일시 실패와 같은 표시).
          case TOLookupKind.failed || TOLookupKind.unauthenticated:
            _toLoadFailedIds.add(id);
            _toDeniedIds.remove(id);
          case TOLookupKind.missing:
            _toLoadFailedIds.remove(id);
            _toDeniedIds.remove(id);
        }
      }
    }
    return apps
        .map((a) => _ApplicationWithTO(
              application: a,
              to: a.toId != null ? _toCache[a.toId!] : null,
            ))
        .toList();
  }

  Future<Map<String, EmploymentContractModel>> _loadContracts(
    String uid,
    List<_ApplicationWithTO> items,
  ) async {
    final hasConfirmed = items.any((a) =>
        a.application.status == AppStatus.confirmed ||
        a.application.status == AppStatus.contractPending);
    if (!hasConfirmed) return {};
    final contracts = await PerfLog.timed('PERF_SCREEN.call', 'myApplications/contracts', () => _reads.contractsByWorker(uid));
    final result = <String, EmploymentContractModel>{};
    for (final c in contracts) {
      final ids = c.applicationIds.isNotEmpty ? c.applicationIds : [c.applicationId];
      for (final id in ids) {
        if (id.isNotEmpty) result[id] = c;
      }
    }
    _contractsLoaded = true;
    _contractsFailed = false;
    return result;
  }

  /// [E1-MYA] 확정 근무의 **실제 결말**을 읽는다.
  ///
  ///   읽는 달은 "판정이 필요한 지원서"의 달뿐이다 — 미래 근무는 완료를
  ///   주장할 일이 없으므로 제외한다. QA 목록 8건 기준 달은 하나였다.
  ///   목록 전체에 대한 지원서별 개별 조회(N+1)는 하지 않는다.
  ///
  ///   한 달이라도 실패하면 `_attendanceFailed` 를 세운다 — 부분 결과로
  ///   "이 근무는 기록이 없다"고 말하면 안 되기 때문이다.
  Future<void> _loadAttendances(
      String uid, List<_ApplicationWithTO> items) async {
    final today = FormatHelper.toKstDate(_now());
    final months = <String, DateTime>{};
    for (final e in items) {
      final app = e.application;
      if (!AppStatus.confirmedStatuses.contains(app.status)) continue;
      final rd = _reviewDate(app);
      if (rd == null) continue;
      final d = FormatHelper.toKstDate(rd);
      if (d.isAfter(today)) continue; // 아직 오지 않은 근무는 판정 대상이 아니다
      months['${d.year}-${d.month}'] = d;
    }
    if (months.isEmpty) return;

    // [L21] 달마다 따로 기다리지 않고 **동시에** 읽는다(예전: 달 수만큼 직렬 왕복).
    //   달마다 결과·실패 처리는 그대로 — 한 달이라도 실패하면 `_attendanceFailed`.
    await Future.wait(months.entries
        .where((entry) => !_attendanceMonths.contains(entry.key))
        .map((entry) async {
      try {
        final list = await PerfLog.timed('PERF_SCREEN.call', 'myApplications/monthAttendances', () => _reads.monthlyAttendances(
          userId: uid, year: entry.value.year, month: entry.value.month,
        ));
        for (final att in list) {
          if (att.userId != uid) continue;      // self-uid 계약을 화면에서도 지킨다
          if (att.applicationId.isEmpty) continue;
          // [N7] (지원서, KST 근무일) 로 둔다 — 장기 지원서의 여러 날 근태가 한 칸을 덮어쓰지 않는다
          //   (예전: 달 안 마지막 문서·여러 달 동시 조회의 완료 순서가 이겼다).
          _attendanceByApp[_attKey(att.applicationId, att.workDate)] = att;
        }
        _attendanceMonths.add(entry.key);
      } catch (e) {
        debugPrint('⚠️ 근태 조회 실패(${entry.key}): $e');
        _attendanceFailed = true;
      }
    }));
  }

  /// [N7] 근태 칸 키 = (applicationId, KST 근무일 'YYYY-MM-DD').
  static String _attKey(String appId, DateTime workDate) =>
      '$appId|${FormatHelper.toKstDateKey(workDate)}';

  /// [E1-MYA] 그 지원서의 근태. 못 읽었으면 **null 이 아니라 UNKNOWN** 이므로
  ///   호출부가 `_attendanceFailed` 를 먼저 본다.
  ///
  ///   행이 말하는 **정확한 날짜 하나**의 근태만 고른다.
  ///   · 단기 = 그 근무일의 근태.
  ///   · 장기 = 이 행이 말하는 날(계약 마지막 날 `_reviewDate`)의 근태. 그 이전 날짜 중 '읽힌 날의 가장 늦은 것'을 쓰지 않는다 —
  ///     어느 달이 읽혔는지는 다른 지원서가 정해 같은 행의 결말이 목록 구성에 따라 달라졌다(303r 반례).
  ///     그 근태가 노쇼·결근이어도 계약 전체를 노쇼로 바꾸지 않는다: 배지는 계약 상태 그대로([_attendanceStatusInfo]),
  ///     문장은 날짜를 붙인 하루의 사실로 말한다([_dayFactPrefix]).
  AttendanceModel? _attendanceOf(ApplicationModel app) {
    if (!app.isLongTermApplication) {
      return _attendanceByApp[_attKey(app.id, app.workDate)];
    }
    final rd = _reviewDate(app);
    if (rd == null) return null;
    return _attendanceByApp[_attKey(app.id, rd)];
  }

  /// 이 행의 달(행이 말하는 날의 KST 월) 근태를 읽지 못했는가 — 그 달이 읽히지 않았으면 UNKNOWN.
  ///   다른 달의 성공·실패는 이 행의 판정에 쓰지 않는다(예전: 한 달이라도 실패하면 모든 행이 같은 표식을 봤다).
  bool _attendanceUnknownFor(ApplicationModel app) {
    final rd = _reviewDate(app);
    if (rd == null) return false;
    final d = FormatHelper.toKstDate(rd);
    return !_attendanceMonths.contains('${d.year}-${d.month}');
  }

  /// [N7] 장기 행의 하루 사실 문장(노쇼·결근·출근 기록 없음·근무 중·정산 중) 앞에 붙이는 날짜('11/30 ') — 계약 전체가 아니라
  ///   그 날의 사실임을 밝힌다. 단기는 ''(행 자체가 그 근무일).
  String _dayFactPrefix(ApplicationModel app, AttendanceModel att) {
    if (!app.isLongTermApplication) return '';
    final d = FormatHelper.toKstDate(att.workDate);
    return '${d.month}/${d.day} ';
  }

  // ── [DEVICE-MISMATCH-FIX] 근태 결말이 지원서 상태보다 먼저다 ────────────
  // 문맥 행 상태 문장 = 판단 본문 16/1.5/400 · 의미색 그대로 · 중립 textPrimary(R-6) · 낱말 사이에서만 줄바꿈(KeepWordsText — data 원문 그대로).
  static final _missedShiftText = KeepWordsText(
    WorkerCopyText.shiftEndedNoCheckIn,
    style: AppTextStyles.roleBody(color: AppColors.warningDark),
  );
  // [DU544] 행동 없는 상태 문장에는 상태 색을 주지 않는다 — 상태 색은 위 배지 하나가 말한다.
  // 판단 본문 16/1.5/400 · 중립 = 판단 글 textPrimary(감사148 R-6) · [DU557] 수집 도우미 이관(w is Text) 뒤 KeepWordsText(낱말 구조 보장).
  static final _settlingText = KeepWordsText('근무가 끝났어요 · 정산 중', style: AppTextStyles.roleBody());

  /// [B2 · 2026-12-02] 출근만 있고 퇴근이 없는 근무. 그 날 예정 종료 전이면 `근무 중`,
  ///   지났으면 `퇴근 기록이 없어요`(출근 기록 없음과 같은 warning 문장) — 끝난 근무를 진행 중이라고 말하지 않는다.
  ///   근태를 바꾸지 않는다(퇴근 처리는 출퇴근 화면·서버 몫).
  Widget _checkedInNoCheckoutText(ApplicationModel app, AttendanceModel att, DateTime now) {
    final prefix = _dayFactPrefix(app, att);
    if (app.hasShiftEndedOn(att.workDate, now)) {
      return KeepWordsText('$prefix퇴근 기록이 없어요',
          style: AppTextStyles.roleBody(color: AppColors.warningDark));
    }
    return KeepWordsText('$prefix근무 중이에요', style: AppTextStyles.roleBody());
  }

  /// [B2 · 2026-12-02] 근무일이 지난 계약 미완료(CONTRACT_PENDING) — 근태 결말이 없을 때의 문장.
  ///   `관리자가 계약서를 준비 중이에요`·`계약 진행 중이에요` 처럼 앞으로의 일로 말하지 않는다. 서버 상태는 그대로다.
  static String _contractIncompletePastText(ApplicationModel app) =>
      app.isLongTermApplication
          ? '시작일이 지났어요 · 계약이 완료되지 않았어요'
          : '근무일이 지났어요 · 계약이 완료되지 않았어요';

  /// 노쇼·결근으로 마감된 근무의 상태 배지. 그 외에는 null(지원서 상태를 쓴다).
  _StatusInfo? _attendanceStatusInfo(ApplicationModel app) {
    if (!AppStatus.confirmedStatuses.contains(app.status)) return null;
    // [N7 · 판정302] 장기 계약 행의 배지는 계약 상태다 — 어느 하루의 노쇼·결근으로 계약 전체 배지를 바꾸지 않는다
    //   (날짜별 사실은 상태 문장이 날짜와 함께 말한다).
    if (app.isLongTermApplication) return null;
    final att = _attendanceOf(app);
    if (att == null) return null;
    if (att.isNoShow) {
      return const _StatusInfo(
          label: '노쇼', color: AppColors.errorDark, bgColor: AppColors.errorBg);
    }
    if (att.isNoShowReview) {
      // [P2-귀책] 사업주 원인 의심 · 확인 중 — 노쇼로 말하지 않는다(문구·색 = 근태 표).
      final p = StatusPresentations.ofAttendance(AttendanceModel.statusNoShowReview);
      return _StatusInfo(label: p.short, color: p.fg, bgColor: p.bg);
    }
    if (att.isAbsent) {
      return const _StatusInfo(
          label: '결근',
          // [DU610b] 명시 결근 결과 = errorBg/errorDark(판정139 :44 PP-STATUS-PAIR · 노쇼 배지와 같은 짝) — 미출근 · 정산 전 갈래는 warning 그대로.
          color: AppColors.errorDark,
          bgColor: AppColors.errorBg);
    }
    return null;
  }

  /// 오늘이거나 지난 근무의 **근태 결말**. 결말을 말할 근거가 없으면 null —
  ///   호출부(계약 진행 중)가 원래 문구로 이어간다.
  ///
  ///   근태를 못 읽었으면(ERROR) 결말을 지어내지 않고 null 을 돌려준다.
  Widget? _pastShiftOutcome(ApplicationModel app, {required DateTime now}) {
    final rd = _reviewDate(app);
    if (rd == null) return null;
    if (FormatHelper.toKstDate(rd).isAfter(FormatHelper.toKstDate(now))) {
      return null;
    }
    final att = _attendanceOf(app);
    if (att == null) {
      if (_attendanceUnknownFor(app)) return null;
      return app.hasShiftEndedAt(now) ? _missedShiftText : null;
    }
    if (att.isNoShow) {
      return KeepWordsText('${_dayFactPrefix(app, att)}노쇼 처리됐어요', style: AppTextStyles.roleBody(color: AppColors.errorDark));
    }
    if (att.isNoShowReview) {
      // [P2-귀책] 출근 관문이 사업주 쪽 이유로 막혔을 수 있는 근무 — 벌점 없음 · 사업장 정리 대기.
      return KeepWordsText('${_dayFactPrefix(app, att)}사업장이 출근 확인 중 · 노쇼 아님',
          style: AppTextStyles.roleBody(color: AppColors.textSecondary));
    }
    if (att.isAbsent) {
      // [DU610b] 결근 결과 문장 = errorDark(판정139 :44 · 배지와 같은 짝) — 위 미출근 문장(_missedShiftText)은 warning 그대로.
      return KeepWordsText('${_dayFactPrefix(app, att)}결근 처리됐어요', style: AppTextStyles.roleBody(color: AppColors.errorDark));
    }
    if (!att.hasCheckedIn) {
      return app.hasShiftEndedAt(now) ? _missedShiftText : null;
    }
    if (!att.hasCheckedOut) {
      return _checkedInNoCheckoutText(app, att, now);
    }
    if (att.isWageConfirmed || att.isWageTransferred) {
      return KeepWordsText('근무 완료', style: AppTextStyles.roleBody());
    }
    return _settlingText;
  }

  Future<Map<String, MonthlyReviewModel?>> _loadWrittenReviews(
    String uid,
    List<_ApplicationWithTO> items,
  ) async {
    final relevant = items.where((item) {
      final app = item.application;
      if (app.status != AppStatus.confirmed) return false;
      final rd = _reviewDate(app);
      return rd != null && rd.isBefore(AppClock.now());
    }).toList();
    if (relevant.isEmpty) return {};

    final keyToAppIds = <String, List<String>>{};
    for (final item in relevant) {
      final app = item.application;
      final rd  = _reviewDate(app)!;
      final key = MonthlyReviewModel.generateKeyForBusiness(
        businessId: app.businessId,
        reviewerId: uid,
        year: rd.year,
        month: rd.month,
      );
      keyToAppIds.putIfAbsent(key, () => []).add(app.id);
    }

    final uncachedKeys = keyToAppIds.keys
        .where((k) => !_reviewKeyCache.containsKey(k))
        .toList();
    final failedKeys = <String>{};
    if (uncachedKeys.isNotEmpty) {
      // [R6 J14] 키마다 따로 — 한 건 실패가 다른 행의 리뷰 사실을 지우지 않는다. 실패 키는 캐시하지 않아 다음에 다시 읽는다.
      final fetched = await Future.wait(
        uncachedKeys.map((key) => _reads.reviewById(key).then<({bool ok, MonthlyReviewModel? r})>(
            (r) => (ok: true, r: r),
            onError: (Object e) { // err-ok: J14 선택 필드(리뷰 작성 여부)만 '확인 불가 · 다시 시도' 행 — 근무·지원 본문은 그대로
              debugPrint('⚠️ 리뷰 작성 여부 조회 실패($key): $e');
              return (ok: false, r: null);
            })),
      );
      for (var i = 0; i < uncachedKeys.length; i++) {
        if (fetched[i].ok) {
          _reviewKeyCache[uncachedKeys[i]] = fetched[i].r;
        } else {
          failedKeys.add(uncachedKeys[i]);
        }
      }
    }

    final result = <String, MonthlyReviewModel?>{};
    for (final entry in keyToAppIds.entries) {
      for (final appId in entry.value) {
        if (failedKeys.contains(entry.key)) {
          _reviewUnknownAppIds.add(appId);
          continue;
        }
        _reviewUnknownAppIds.remove(appId);
        result[appId] = _reviewKeyCache[entry.key];
      }
    }
    return result;
  }

  DateTime? _reviewDate(ApplicationModel app) {
    if (app.isLongTermApplication) {
      return app.actualResignDate ?? app.workEndDate;
    }
    return app.workDate;
  }

  // ─── 필터 로직 ─────────────────────────────────────────────────────────────

  List<_ApplicationWithTO> get _filteredApplications {
    if (_cachedFiltered != null && _cachedGroupIdx == _selectedGroupIdx) {
      return _cachedFiltered!;
    }
    _cachedGroupIdx = _selectedGroupIdx;
    _cachedFiltered = _computeFiltered();
    return _cachedFiltered!;
  }

  List<_ApplicationWithTO> _computeFiltered() {
    if (_selectedGroupIdx == 0) return _applications;
    final target = _UiGroup.values[_selectedGroupIdx];
    return _applications
        .where((item) => _statusToGroup(item.application.status) == target)
        .toList();
  }

  /// 그룹별 카운트 (칩에 숫자 표시용)
  Map<_UiGroup, int> get _groupCounts {
    final counts = <_UiGroup, int>{for (final g in _UiGroup.values) g: 0};
    counts[_UiGroup.all] = _applications.length;
    for (final item in _applications) {
      final g = _statusToGroup(item.application.status);
      counts[g] = (counts[g] ?? 0) + 1;
    }
    return counts;
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // build
  // ═══════════════════════════════════════════════════════════════════════════

  @override
  Widget build(BuildContext context) {
    super.build(context); // [L21] AutomaticKeepAliveClientMixin
    final isEmbedded = widget.onBack != null;

    // 로딩 완료 + 전체 지원 0건 → 필터 숨김 (CASE A)
    final totalIsZero = !_isLoading && _applications.isEmpty && !_hasMore;

    return Scaffold(
      backgroundColor: AppColors.surface,
      appBar: isEmbedded
          ? null
          : AppBar(
              title: const Text('내 지원'),
              backgroundColor: AppColors.surface,
              foregroundColor: AppColors.textPrimary,
              // foregroundColor 만으로는 테마의 흰
              //   titleTextStyle·iconTheme 를 못 이긴다 — 제목·뒤로가기가 사라졌다.
              titleTextStyle: LightAppBarStyle.title(context),
              iconTheme: LightAppBarStyle.iconTheme,
              elevation: 0,
              leading: BackButton(
                onPressed: () => Navigator.of(context).pop(),
              ),
            ),
      body: SafeArea(
        top: !isEmbedded, // 임베드 시 상위 SafeArea 이미 처리됨
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // ── 필터 칩 (전체 지원 0건이면 숨김) ─────────────────
            if (!totalIsZero) ...[
              const SizedBox(height: 16),
              _buildFilterChips(),
            ],
            // ── 구분선 ─────────────────────────────────────────────
            Container(height: 1, color: AppColors.grey200),
            // ── [DU554] 다시 읽기 실패 안내(이전 목록 · 필터 빈 문구 위 같은 자리) ──
            if (_stale) _buildStaleNotice(),
            // ── 목록 ───────────────────────────────────────────────
            Expanded(child: _buildBody()),
          ],
        ),
      ),
    );
  }

  // ─── 필터 칩 행 ─────────────────────────────────────────────────────────────

  Widget _buildFilterChips() {
    final counts = _isLoading ? null : _groupCounts;
    // [DU610b] 칩 글 = 조작 16 · 선택 700 / 미선택 400(판정149 :46 T2-d ⑥) — 높이 48 고정 안에 글만 키우지 않는다:
    //   줄 높이 = 글자 배율 반영 16×1.3 + 위아래 여백 24(목록 6 · 칩 6), 48 아래로 줄이지 않는다(배율 1.0 은 지금 48 그대로).
    final chipTextH = MediaQuery.textScalerOf(context).scale(16) * 1.3 + 24;
    final chipRowH = chipTextH > 48 ? chipTextH : 48.0;
    return SizedBox(
      height: chipRowH,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 6),
        itemCount: _UiGroup.values.length,
        separatorBuilder: (_, __) => const SizedBox(width: 8),
        itemBuilder: (_, i) {
          final group    = _UiGroup.values[i];
          final selected = _selectedGroupIdx == i;
          final count    = counts?[group] ?? 0;
          final label    = counts != null
              ? '${group.label} $count'
              : group.label;

          return GestureDetector(
            onTap: () {
              if (_selectedGroupIdx == i) return;
              setState(() {
                _selectedGroupIdx = i;
                _resetAutoLoad(); // 새 묶음 = 새 예산
                _cachedFiltered   = null;
              });
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted &&
                    _filteredApplications.isEmpty &&
                    _hasMore &&
                    !_isLoadingMore) {
                  _loadMore();
                }
              });
            },
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeInOut,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 0),
              decoration: BoxDecoration(
                color: selected ? AppColors.brand : AppColors.grey100,
                borderRadius: BorderRadius.circular(20),
              ),
              alignment: Alignment.center,
              child: Text(
                label,
                style: AppTextStyles.roleAction(color: selected ? AppColors.textOnDark : AppColors.grey700)
                    .copyWith(fontWeight: selected ? FontWeight.w700 : FontWeight.w400),
              ),
            ),
          );
        },
      ),
    );
  }

  // ─── body ───────────────────────────────────────────────────────────────────

  Widget _buildBody() {
    if (_isLoading) return const ApplicationListSkeleton();

    // [DU547] 읽지 못한 것과 없는 것은 다르다 — 목록 조회가 실패하면 빈 상태 문구 대신 실패 안내 + 다시 시도.
    //   [DU554] 받은 목록이 있던 재조회 실패는 목록을 되돌리고 칩 아래 안내(_stale) — 여기는 최초 · 이전 0건 · 이전 실패일 때만.
    if (_loadFailed) return _buildLoadErrorState();

    // CASE A: 전체 지원 0건 → No-Application Empty State
    if (_applications.isEmpty && !_hasMore) {
      return _buildNoApplicationEmptyState();
    }

    // CASE B / C: 전체 > 0
    final filtered = _filteredApplications;
    if (filtered.isEmpty && !_hasMore) {
      // CASE C: 필터 결과 0건 (전체는 있음) → 경량 Filter Empty State
      return _buildFilterEmptyState();
    }

    return RefreshIndicator(
      onRefresh: _refreshByUser,
      color: AppColors.brand,
      child: ListView.builder(
        controller: _scrollController,
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
        itemCount: filtered.length + (_hasMore ? 1 : 0),
        itemBuilder: (context, index) {
          if (index == filtered.length) {
            return _isLoadingMore
                ? const Padding(
                    padding: EdgeInsets.symmetric(vertical: 16),
                    child: LoadingWidget(),
                  )
                // [DU553] 다음 페이지를 못 읽었으면 빈 칸 대신 목록 끝 안내 + 그 페이지 다시 시도(받은 목록은 위에 그대로).
                : _moreFailed
                    ? _buildLoadMoreErrorRow()
                    : (_autoLoadStopped && filtered.isEmpty)
                        ? _buildAutoLoadStoppedRow()
                        : const SizedBox.shrink();
          }
          return _buildApplicationCard(filtered[index]);
        },
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // 지원서 카드
  // ═══════════════════════════════════════════════════════════════════════════

}

// ═══════════════════════════════════════════════════════════════════════════════
// 데이터 클래스 (변경 없음)
// ═══════════════════════════════════════════════════════════════════════════════

class _ApplicationWithTO {
  final ApplicationModel application;
  final TOModel? to;
  const _ApplicationWithTO({required this.application, this.to});
}

class _StatusInfo {
  final String label;
  final Color  color;
  final Color  bgColor;
  const _StatusInfo({
    required this.label,
    required this.color,
    required this.bgColor,
  });
}
