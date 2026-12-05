import 'dart:async' show Timer, unawaited;

import '../../services/fcm_service.dart';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;
import 'package:provider/provider.dart';

// Providers
import '../../providers/user_provider.dart';
import '../../permissions/admin_permissions.dart';

// Utils
import '../../utils/format_helper.dart';
import '../../utils/text_layout.dart';
import '../../utils/toast_helper.dart';

// Services
import '../../controllers/workforce_controller.dart';
import '../../services/firestore_service.dart';
import '../../services/read_bundle_hub.dart' show ReadBundleSessionChanged;
import '../../utils/perf_log.dart';
import '../../utils/attendance_review_helper.dart';
import '../../utils/responsive_helper.dart';
import '../../utils/work_detail_helper.dart';

// Screens
import '../common/settings_screen.dart';
import '../common/notification_screen.dart';
import '../../widgets/common/legal_task_card.dart';
import '../../widgets/common/notification_badge.dart';
import '../../widgets/common/alfit_wordmark.dart';
import 'admin_contract_management_screen.dart';
import 'payroll/payroll_payment_dashboard_screen.dart';
import '../../theme/app_colors.dart';
import '../../theme/concept_tokens.dart';
import '../../theme/app_text_styles.dart';
import '../../time/time.dart';
import '../../models/core/business_model.dart';
import 'support_review_queue_screen.dart';
import 'expiring_contracts_screen.dart';
import 'unclosed_action_queue_screen.dart';
import 'business_form_screen.dart';
import 'work_type_management_screen.dart';
import '../../services/business_posting_readiness.dart';
import '../../models/core/contract_template_model.dart';
import 'contract_template_list_screen.dart';
import '../../models/ui/admin_home_summary_model.dart';
import 'widgets/business_action_drill_down_sheet.dart';
import '../../widgets/common/business_selector_sheet.dart';
import '../../utils/dialog_helper.dart';
import '../../utils/admin_tab_switcher.dart';
import '../../utils/navigation_helper.dart';
import 'to_management/create_to_screen.dart';
import 'admin_home_reads.dart';
import 'to_management/edit_to_screen.dart' show AdminEditTOScreen, publishSlotBlockNotice;
import 'widgets/home_target_pick_sheet.dart';
import 'widgets/today_scope_sheet.dart';
import '../../models/ui/admin_home_board.dart';
import '../../models/ui/admin_to_list_ui_models.dart';
import '../../utils/posting_readiness_reason.dart';
import '../../widgets/common/common_widgets.dart';
import '../../widgets/work_type_icon.dart'; // [D316] 아이콘 행 그림(catalog codePoint)
import '../../models/ui/staffing_readiness_model.dart';
import '../../models/core/attendance_model.dart'; // AttendanceModel 타입 어노테이션 직접 사용;
import 'dialogs/resign_request_management_dialog.dart'; // [AH-V2-02B] 퇴사 요청 → 기존 처리 UI
import 'dialogs/schedule_request_management_dialog.dart'; // [AH-V2-02C] 스케줄 변경 요청 → 기존 처리 UI
import '../../business_scope/business_scope.dart';

part 'business_admin_home_top.dart';
part 'business_admin_home_boards.dart';
part 'business_admin_home_tasks.dart';

// Selector용 record — 필요한 필드만 추출해 불필요한 rebuild 방지
// [U304b-B] Adaptive Hero 의 상태 열거(_HeroState)는 없앴다 — Hero 는 첫 공고 준비 카드 하나만 남고
//   (`_showSetupCard`), 정상·문제·오류·빈 상태는 각 섹션이 자기 자리에서 말한다(판정304b §4).

/// [CROSS-DOMAIN-R5.1E] Home이 다시 그려져야 하는 이유들.
///
/// 이 화면은 권한을 `context.read`로 읽어 섹션마다 내려준다 — 구독이 아니다.
/// 그래서 Selector가 이름만 보고 있던 동안에는 권한이 회수돼도 화면이 그대로
/// 남아, 누를 수 없는 CTA와 처리할 수 없는 Task가 계속 보였다(서버는 막는다).
/// 권한 자체를 지켜본다 — 바뀔 때만 다시 그린다.
typedef _AdminHomeData = ({
  String userName,
  PermissionCheck canManageTo,
  PermissionCheck canManageWorkers,
  PermissionCheck canManageContract,
  PermissionCheck canManageWage,
  bool subAdminPermissionsLoaded,
  PermissionCheck canManageToAnywhere,
  PermissionWatchState permissionHealth,
});

class BusinessAdminHomeScreen extends StatefulWidget {
  const BusinessAdminHomeScreen({super.key, this.reads, this.postingController});

  /// [R7-P1-4 H4] 원시 외부 읽기 경계. production 은 null → `AdminHomeReads.of`.
  ///   테스트가 실제 홈 위젯을 띄워 내용을 렌더할 수 있게 하기 위한 것이며,
  ///   화면의 파생·수치·문구·권한 판정은 이 경계 **바깥이 아니라 안**에 있다.
  final AdminHomeReads? reads;

  /// [U304b-D] Shell 이 공고·근무 탭과 함께 쓰는 공고 목록 controller.
  ///   `공고 현황` 은 이 목록(진행중 탭 집합)을 그대로 센다 — 같은 공고 단위·마감 판정·범위.
  ///   null 이면(Shell 밖 단독 진입) 홈이 자기 인스턴스를 만들고 직접 정리한다.
  final WorkforceController? postingController;

  @override
  State<BusinessAdminHomeScreen> createState() => _BusinessAdminHomeScreenState();
}

class _BusinessAdminHomeScreenState extends State<BusinessAdminHomeScreen>
    with WidgetsBindingObserver {
  final _firestoreService = FirestoreService();
  late final AdminHomeReads _reads =
      widget.reads ?? AdminHomeReads.of(_firestoreService);

  // 늦은 응답 가드 — loader 별 단조 증가 seq.
  //
  //   같은 loader 를 동시에 깨우는 경로가 여러 개다: initState · FCM
  //   (`_onFcmRefresh`) · 앱 복귀(`didChangeAppLifecycleState`) · 당겨서
  //   새로고침 · 사업장 전환(`_onBusinessSwitchCheck`) · 각 목적지에서 돌아올 때.
  //   `_isRefreshing` 은 **전체 refresh 끼리만** 막고 개별 loader 는 막지 않는다.
  //
  //   가드가 없으면 먼저 보낸 요청이 늦게 도착해 **방금 처리한 결과를 덮는다**
  //   (처리한 할 일이 다시 대기로 보이고, 눌러도 `count == 0` 으로 조용히 닫힌다).
  //   사업장 전환에서는 더 나쁘다 — 이전 사업장의 수치가 새 사업장 화면에 앉는다.
  //   그래서 **가장 마지막에 시작한 호출만** state 를 쓴다. 로딩 플래그도 그
  //   호출이 소유하므로, 밀려난 호출은 spinner 도 끄지 않는다.
  int _summarySeq = 0;
  int _staffingSeq = 0;
  int _attendanceSeq = 0;
  // [SUBADMIN-SCOPE.40] 준비 상태도 사업장 전환·권한 변경으로 겹쳐 돈다 — 같은 가드.
  int _readinessSeq = 0;

  // [SUBADMIN-SCOPE.40] 권한이 필요한 두 loader 가 **마지막으로 출발할 때 본 권한.**
  //   null = 아직 한 번도 출발하지 않았다. 권한 상태가 이 값과 달라지면 그 loader
  //   하나만 다시 돈다(허용이 되면 읽고, 거부가 되면 이전 값을 지운다).
  PermissionCheck? _attendanceGateRun;
  PermissionCheck? _readinessGateRun;
  bool? _hasApprovedBusiness;
  List<BusinessModel> _businesses = [];
  bool _isNavigating = false;

  // [5D.2A] 공고 등록 준비 — 사업장별 readiness (서버 5D.1A 정책과 동일)
  // isApproved + (canonical license OR owner legacy) + active workTypes >= 1
  bool _readinessLoaded = false;

  /// [impl_21 · Q18 · 2026-11-26] 준비 상태 계산이 **현재 세대에서 실패했다.**
  ///   예전에는 실패 갈래가 store 에만 failed 를 남기고 `_readinessLoaded` 를 false 로 두어,
  ///   Hero 가 다음 재조회 전까지 계속 '로딩'(뼈대)으로 보였다 — 인력·근태가 멀쩡해도.
  ///   이제 실패도 '끝난 상태'로 친다(`_readinessLoaded = true`). 준비 값은 비우고(모름 ≠ 이전 값),
  ///   Hero 는 준비 판단 없이 운영 상태를 말하며, 준비 칸만 '확인하지 못했어요 · 다시 시도' 한 줄을 보인다
  ///   (HOME-V2-08D.5 의 데이터 상태 줄과 같은 공용 표시 `_todayOpsErrorRow`).
  bool _readinessFailed = false;

  /// [FP-01] 첫 공고까지 남은 준비 — CreateTO와 같은 canonical fact에서 derive.
  FirstPostingReadiness? _firstPosting;

  /// [POSTING-V2-02C.1] 사업장별 readiness — 4개 task로 접기 전의 원본.
  ///   task bool만 남기면 "어느 사업장이 무엇이 없는지"가 사라져
  ///   CTA가 결핍과 무관한 사업장으로 이동한다. 추가 조회 없이
  ///   _loadPostingReadiness가 이미 받아온 값을 그대로 보관한다.
  Map<String, BusinessPostingReadiness> _readinessMap = const {};

  // [AH-V2-05A] activeTO 카운트와 posting revision listener 제거.
  //   Phase 2C 이후 화면에 표시되지 않는 값이었고, Home 진입·새로고침마다
  //   사업장 수만큼 callableGetTOsByBiz를 호출한 뒤 결과를 버리고 있었다.
  //   revision listener도 이 값만 갱신했으므로 함께 정리한다.
  //   Home의 신선도는 FCM·앱 복귀(_autoRefresh)와 당겨서 새로고침이 담당한다.

  // Canonical Action Summary — 4개 Action 셀의 정규 source
  // unsentContract / unpaidWage / wageChangeRequest / settlementRequest
  AdminHomeSummaryModel? _canonicalSummary;
  bool _canonicalSummaryLoading = true;

  // 오늘 운영 — Staffing D0 (StaffingReadinessModel 전체를 보관, Phase 2D에서 D+1~D+7 재사용)
  // null = 쿼리 실패 (ERROR≠ZERO 원칙), available:false = CF 부분 실패
  StaffingReadinessModel? _staffingReadiness;
  bool _staffingLoading = true;

  // 오늘 운영 — 출근/확인 필요
  // null = 쿼리 실패 (ERROR≠ZERO 원칙, 0과 구분)
  // [U304b-A] I — 같은 D 로스터에서 유효 출근 기록이 확인된 배정 건수(건). 고유 사람 수·현재 재실 아님.
  int? _todayCheckedIn;
  // [U304b-A] O — 그중 유효 퇴근 기록까지 확인된 배정 건수(건). null = 조회 실패.
  int? _todayCheckedOut;
  int? _todayNeedsAttention;
  bool _attendanceLoading = true;

  /// [U304b-B] 징후 — 예정 시간상 진행 중인 배정 중 출근 기록이 없고 검토가 필요한 건이 있다.
  bool _todayNowNoCheckIn = false;

  /// [U304b-B] 징후 — 예정 종료된 배정 중 퇴근 기록이 없고 검토가 필요한 건이 있다.
  bool _todayEndedNoCheckOut = false;

  /// 오늘 확정 로스터 건수(배정 건, 명단 원천). null = 조회 실패.
  int? _todayRosterCount;

  /// [BUNDLE1 · 다중 사업장] 같은 로스터를 사업장별로 나눈 배정·출근·퇴근 건수(합 = 위 세 숫자).
  ///   '근무자 명단' 범위 시트가 카드와 같은 숫자를 사업장별로 보인다. 조회 실패면 비운다.
  Map<String, ({int roster, int checkedIn, int checkedOut})> _todayAttByBiz = const {};

  /// 오늘 확정 로스터가 비어 있지 않은가. null = 조회 실패(ERROR ≠ ZERO).
  bool? _hasTodayRoster;

  // ── [U304b-A] 오늘의 업무 회차 — `업무별 현황` 과 같은 원천(callableGetDayStaffingDetail) ──
  int _todayUnitsSeq = 0;
  bool _todayUnitsLoading = true;

  /// 업무 현황 조회 권한이 없다(공고 관리 권한 없음) — 실패·로딩과 구별한다.
  bool _todayUnitsDenied = false;

  /// 성공한 사업장의 회차. null = 아직 없음 또는 전체 실패.
  List<HomeDayUnit>? _todayUnits;
  int _todayUnitsOkBiz = 0;
  int _todayUnitsFailedBiz = 0;

  /// [BUNDLE1 · 다중 사업장] 업무 회차를 못 읽은 사업장 — 범위 시트가 그 사업장을 0 으로 말하지 않게.
  Set<String> _todayUnitsFailedIds = const {};

  /// 이 홈 숫자들이 말하는 근무일 D 와 마지막 조회 시각.
  DateTime? _todayLoadedDay;
  DateTime? _todayLoadedAt;

  /// 시간 경계(회차 시작·종료)·자정에 화면만 다시 나누는 타이머 — 서버 polling 아님.
  Timer? _boundaryTimer;

  // ── 홈 진입 계측(ALFIT_PERF 빌드에서만 · 꺼지면 전부 null/빈 값) ──
  //   구간 = initState(또는 새로고침 시작) → 각 섹션 데이터 도착 → 전체 완료.
  //   섹션 이름·소요·성공 여부·건수만 남긴다(개인정보 0).
  Stopwatch? _perfSw;
  final Set<String> _perfPending = <String>{};
  bool _perfFirst = true;

  void _perfBegin(Iterable<String> sections, {required String trigger}) {
    if (!PerfLog.enabled) return;
    _perfSw = Stopwatch()..start();
    _perfPending
      ..clear()
      ..addAll(sections);
    PerfLog.mark('PERF_HOME.begin', () => {'trigger': trigger, 'first': _perfFirst});
  }

  void _perfDone(String section, {bool ok = true, int? n}) {
    if (!PerfLog.enabled) return;
    final sw = _perfSw;
    PerfLog.mark('PERF_HOME.section', () => {
          's': section,
          'sinceMs': sw?.elapsedMilliseconds ?? -1,
          'ok': ok,
          if (n != null) 'n': n,
        });
    if (_perfPending.remove(section) && _perfPending.isEmpty) {
      PerfLog.mark('PERF_HOME.all_done',
          () => {'sinceMs': sw?.elapsedMilliseconds ?? -1, 'first': _perfFirst});
      _perfFirst = false;
    }
  }

  // ── [U304b-D] 공고 현황 — Shell 공유 목록 ──
  late final WorkforceController _postingController =
      widget.postingController ?? WorkforceController();
  bool get _ownsPostingController => widget.postingController == null;
  DateTime? _postingsLoadedAt;
  bool _postingWasLoading = false;

  // 새로고침 동시 실행 방어 + 자동 쿨다운
  bool _isRefreshing = false;
  DateTime? _lastAutoRefreshAt;

  late final VoidCallback _onFcmRefresh;

  // [POSTING-V2-02B.2] 다른 탭에서 성공한 mutation 수신
  int _lastSeenMutationRevision = 0;

  // [PH1C] SUB_ADMIN 사업장 전환 감지 — provider listener 패턴
  // nullable: addPostFrameCallback 실행 전 dispose 엣지케이스 방어
  UserProvider? _cachedUp;
  String? _renderedEffectiveBizId;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _onFcmRefresh = () { if (mounted) _autoRefresh(); };
    FCMService().addAdminRefreshListener(_onFcmRefresh);
    // [POSTING-V2-02B.2] 공고·근무 탭에서 성공한 mutation을 받는다.
    //   관리자 자신의 action은 FCM으로 회수되지 않고, Shell이 IndexedStack이라
    //   탭 재진입으로도 loader가 다시 돌지 않는다. 이 신호가 유일한 회수 경로다.
    //   Home 자신이 낸 mutation은 origin으로 걸러 중복 full refresh를 막는다.
    _lastSeenMutationRevision = WorkforceController.dataRevision.value;
    WorkforceController.dataRevision.addListener(_onAdminMutation);
    // 관리 탭에서 돌아왔을 때 준비 상태를 다시 읽는다.
    AdminTabSwitcher.instance.registerHomeReactivation(_onHomeReactivated);
    // [U304b-D] 공고 목록이 바뀌면(공고 탭 변경·새로고침) 공고 현황을 다시 센다.
    _postingController.addListener(_onPostingsChanged);
    // 출근부 PDF 한글 폰트 미리 읽기를 뺐다 — 근로자 홈 .23 과 같은 판정.
    //   NotoSansKR 두 개(각 약 6.2MB)를 홈 진입마다 메인 isolate 에서 해석해 첫 화면 직후를 막았다.
    //   PDF 를 실제로 만들 때 `AttendanceListPdf.generatePdf` 가 `_loadFonts` 로 스스로 읽는다.
    _perfBegin(const ['summary', 'staffing', 'businesses', 'attendance', 'units', 'readiness'],
        trigger: 'init');
    // [BUNDLE1] 첫 프레임 전에 묶음 하나를 출발시킨다 — 아래 loader 들과 약관 카드·공고 목록이 그 회차를 꺼내 쓴다.
    _beginBundleRound(includePostings: !(_postingController.hasLoadedOnce || _postingController.isLoading));
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      PerfLog.mark('PERF_HOME.first_frame',
          () => {'sinceMs': _perfSw?.elapsedMilliseconds ?? -1});
      // [PH1C] 사업장 전환 감지 초기화 — 최초 렌더 전 기준값 확정
      _cachedUp = context.read<UserProvider>();
      _renderedEffectiveBizId = _cachedUp!.effectiveBusinessId;
      _cachedUp!.addListener(_onBusinessSwitchCheck);

      // [R7-P1-4 후속 H2] 투어는 **데이터의 전제가 아니다.**
      //
      //   이전에는 `Future.wait([사업장 조회, 투어 완료 여부])` 를 기다린 뒤에야
      //   네 loader 를 시작했다. 투어 여부는 로컬 저장소(SharedPreferences) 한 줄이고
      //   권한·사업장·수치 어디에도 쓰이지 않는데, 그 future 가 늦거나 던지면
      //   `await` 가 거기서 멈춰 **네 loader 가 시작조차 하지 않았다** — 화면 전체가
      //   끝나지 않는 spinner 로 남고 재시도 버튼도 나오지 않는다(각 재시도는
      //   loader 가 한 번은 돌아 error 상태가 돼야 그려진다).
      //
      //   그래서 순서를 데이터 의존만으로 정한다.
      //   [PERF-L7] 요약(GetAdminHomeSummary)·인력(GetStaffingReadiness)은 `_businesses` 를
      //   읽지 않는다 — 서버가 uid·선택 사업장으로 집계한다. 그래서 사업장 읽기와 **동시에**
      //   출발한다(예전에는 사업장 왕복 1회를 기다린 뒤 출발했다). 늦은 응답·사업장 전환은
      //   각 loader 의 seq 가드가 그대로 막는다.
      //   사업장 → 두 loader 순서는 유지한다: `_loadPostingReadiness` 는 `_businesses` 를
      //   읽고, `_loadTodayAttendance` 는 `_getBusinesses()` 캐시를 쓴다(먼저 돌면 사업장을
      //   한 번 더 읽는다).
      //   투어는 그 뒤에 **독립적으로** 확인하고, 실패는 삼켜서 데이터·화면을
      //   막지 않는다. 실패·timeout 을 완료로 저장하지 않는다 —
      //   `markCompleted` 는 투어를 실제로 끝낸 뒤에만 호출된다(아래 그대로).
      unawaited(_loadCanonicalSummary());   // canonical actions
      unawaited(_loadStaffingReadiness()); // D0~D+7 인력 현황
      // [U304b perf1] 공고 현황(공유 목록)은 `_businesses` 를 읽지 않는다 — controller 가 스스로
      //   사업장 범위를 정한다. 예전에는 사업장 문서 왕복 1회를 기다린 뒤 출발했다. 이제 요약·인력과
      //   **동시에** 출발한다(권한 판정은 그대로 `_canSeePostings`).
      _loadPostings(initial: true);         // [U304b-D] 공고 현황(공유 목록)
      await _loadApprovedBusinessStatus();
      if (mounted) {
        unawaited(_loadTodayAttendance());   // 오늘 출근 현황
        unawaited(_loadTodayUnits());        // [U304b-A] 오늘 업무 회차(업무별 현황과 같은 원천)
        unawaited(_loadPostingReadiness());   // [5D.2] compact setup checklist
      }
      // [R7-ONBOARDING.1] 자동 기능 투어를 띄우지 않는다.
      //
      //   이 투어는 가입 직후 보는 온보딩과 **같은 자산**이었다(관리자
      //   5페이지의 제목이 글자까지 같았다). 그래서 온보딩을 끝내면
      //   투어 플래그까지 완료로 찍어 중복을 막고 있었는데, 그건 한쪽이
      //   불필요하다는 뜻이다.
      //
      //   지금 관리자가 홈에서 알아야 하는 것은 기능 목록이 아니라
      //   **다음에 할 일**이고, 그건 바로 아래 준비 체크리스트가 말한다.
      //   기능 설명은 설정의 '가이드 다시 보기' 에서 원할 때 본다.
      //
      //   TourScreen 자체는 지우지 않았다 — 자동으로 밀어 넣지 않을 뿐이다.
    });
  }

  /// [BUNDLE1] 관리자 홈 회차 — 지금 홈이 그릴 범위·권한 그대로 묶음 하나를 출발시킨다.
  ///   섹션은 각 loader 의 출발 판정과 **같은 gate** 로 고른다(거절될 섹션은 묻지 않는다 · 서버도 같은 판정을 한다).
  ///   [includePostings] = 이번 회차에 공고 목록을 실제로 읽는가(이미 읽은 공유 목록이면 묻지 않는다).
  void _beginBundleRound({required bool includePostings}) {
    final begin = _reads.beginRound;
    if (begin == null) return;
    final up = context.read<UserProvider>();
    final user = up.currentUser;
    if (user == null) return;
    final ids = AdminPermissions.fromUserProvider(up).focusScopeIds; // [R6 J24] 서브관리자 = 선택 사업장 · 사장 = 관리 목록
    final sections = <String>{'summary', 'staffing', 'businesses', 'legalReadiness'};
    if (_todayUnitsConnected && _todayUnitsGate(up) == PermissionCheck.allowed) sections.add('units');
    if (_attendanceGate(up) == PermissionCheck.allowed) sections.add('attendance');
    if (_readinessGate(up) == PermissionCheck.allowed) sections.add('readiness');
    List<String>? postingScope;
    if (includePostings && _canSeePostings(up)) {
      final s = WorkforceController.postingReadScopeIds(user, up);
      if (s != null && s.isNotEmpty && s.length <= 30) {
        postingScope = s;
        sections.add('adminTOs');
      }
    }
    if (ids.length > 30) return; // 서버 상한 밖이면 개별 경로 그대로
    begin(AdminHomeRoundRequest(
      uid: user.uid,
      day: FormatHelper.toKstDate((_reads.clock ?? AppClock.now)()),
      businessIds: ids,
      sections: sections,
      selectedBusinessId: user.isSubAdmin ? up.effectiveBusinessId : null,
      postingScopeIds: postingScope,
    ));
  }

  @override
  void dispose() {
    _reads.endRound?.call();
    WidgetsBinding.instance.removeObserver(this);
    FCMService().removeAdminRefreshListener(_onFcmRefresh);
    WorkforceController.dataRevision.removeListener(_onAdminMutation);
    AdminTabSwitcher.instance.unregisterHomeReactivation(_onHomeReactivated);
    // [PH1C] 사업장 전환 감지 리스너 해제 (postFrameCallback 실행 전 dispose 방어)
    _cachedUp?.removeListener(_onBusinessSwitchCheck);
    _boundaryTimer?.cancel();
    _postingController.removeListener(_onPostingsChanged);
    if (_ownsPostingController) _postingController.dispose();
    super.dispose();
  }

  // ── [U304b-D] 공고 현황 — Shell 공유 목록 읽기 ─────────────────────────

  /// 공고 목록 원천이 연결돼 있는가. production 은 언제나 true 다(Shell 공유 controller, 또는
  ///   Shell 밖 단독 진입이면 홈 자신의 controller). 읽기 경계를 주입한 실행(시험)이 공고 목록
  ///   원천을 따로 주지 않았으면 false — 그 실행은 공고 현황을 그리지도, 미확인으로 세지도 않는다.
  bool get _postingSourceConnected => widget.postingController != null || widget.reads == null;

  /// 공고 현황을 볼 수 있는가 — 소유자, 또는 선택 사업장 공고 권한이 **확인된** 하위관리자.
  bool _canSeePostings(UserProvider up) => _postingSourceConnected && _canCreatePosting(up);

  /// 목록을 읽는다(읽기만 — 마감 write 는 공고·근무 탭 몫). [initial] 이면 이미 읽었거나
  ///   읽는 중인 목록을 다시 읽지 않는다(공고 탭이 먼저 읽은 경우 중복 0).
  void _loadPostings({bool initial = false}) {
    if (!mounted) return;
    final up = context.read<UserProvider>();
    if (!_canSeePostings(up)) return;
    final c = _postingController;
    if (initial && (c.hasLoadedOnce || c.isLoading)) return;
    unawaited(c.load(context, cascadeClose: false));
  }

  void _onPostingsChanged() {
    if (!mounted) return;
    final c = _postingController;
    // 실패 없이 읽기를 마친 순간 = 공고 현황의 기준 시각.
    if (_postingWasLoading && !c.isLoading && c.loadError == null) {
      _postingsLoadedAt = (_reads.clock ?? AppClock.now)();
    }
    if (_postingWasLoading && !c.isLoading) {
      PerfLog.mark('PERF_HOME.section', () => {
            's': 'postings',
            'sinceMs': _perfSw?.elapsedMilliseconds ?? -1,
            'ok': c.loadError == null,
          });
    }
    _postingWasLoading = c.isLoading;
    // 공유 목록은 다른 탭의 build 도중에도 알릴 수 있다 — 그때는 프레임 뒤로 미룬다.
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
      return;
    }
    setState(() {});
  }

  /// 다른 탭에 있다가 Home이 다시 앞으로 나왔다.
  ///
  ///   예전에는 헤더 버튼이 `SettingsScreen` 을 push 하고 **복귀할 때**
  ///   `_reloadReadiness()` 를 불렀다. 그 화면은 하단 '관리' 탭의 root 와
  ///   같은 위젯인데, **탭으로 들어간 경우에는 아무도 갱신하지 않았다** —
  ///   갱신 owner 가 화면이 아니라 한쪽 입구에 붙어 있었던 것이다.
  ///   owner 를 입구에서 **Home 재활성화**로 옮기면 두 입구가 같아진다.
  ///
  ///   관리 탭에서 온 경우만 본다. 공고·근무 탭의 변경은 이미
  ///   `WorkforceController.dataRevision` 이 나르고 `_onAdminMutation` 이
  ///   받는다. 모든 탭 전환마다 Home을 다시 읽지 않는다.
  ///
  ///   시간 쿨다운은 두지 않았다. "방금 읽었으니 건너뛴다"는 관리 탭에서
  ///   막 인감을 저장하고 돌아온 바로 그 순간을 건너뛸 수 있다 — 이 수정이
  ///   고치려는 상태다. 대신 진행 중인 재조회가 있으면 겹쳐 돌리지 않는다.
  void _onHomeReactivated(int fromTab) {
    if (!mounted) return;
    if (fromTab != AdminTabSwitcher.settingsTab) return;
    if (_isReloadingReadiness) return;
    unawaited(_reloadReadinessGuarded());
  }

  bool _isReloadingReadiness = false;

  Future<void> _reloadReadinessGuarded() async {
    _isReloadingReadiness = true;
    try {
      await _reloadReadiness();
    } finally {
      _isReloadingReadiness = false;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // 자정을 넘겨 돌아왔으면 쿨다운 없이 새 근무일로 다시 읽는다 —
      //   전날 값을 오늘로 재명명하지 않는다.
      if (_dayChangedSinceLoad) {
        unawaited(_refresh());
      } else {
        _autoRefresh();
      }
    }
  }

  /// 화면 숫자가 말하는 근무일 D 가 지금의 KST 근무일과 다른가.
  bool get _dayChangedSinceLoad {
    final d = _todayLoadedDay;
    if (d == null) return false;
    final now = FormatHelper.toKstDate((_reads.clock ?? AppClock.now)());
    return now.year != d.year || now.month != d.month || now.day != d.day;
  }

  /// 다음 시간 경계(회차 시작·종료) 또는 자정에 한 번 깨어난다.
  ///   경계에서는 서버를 다시 읽지 않고 이미 받은 회차를 새 시각으로 다시 나눈다(setState).
  ///   자정이면 새 근무일로 전체를 다시 읽는다. 매분 polling·새 cron·FCM 0.
  void _armBoundaryTimer() {
    _boundaryTimer?.cancel();
    _boundaryTimer = null;
    if (!mounted) return;
    final now = (_reads.clock ?? AppClock.now)();
    // [F317-HOME-KST] 다음 **KST** 자정(기기 local 자정이 아니다) — 근무일 D 가 바뀌는 순간.
    DateTime next = homeNextKstMidnight(now);
    final units = _todayUnits;
    final day = _todayLoadedDay;
    if (units != null && day != null) {
      final b = HomeTodayBoard.build(units: units, day: day, now: now).nextBoundaryAfter(now);
      if (b != null && b.isBefore(next)) next = b;
    }
    final delay = next.difference(now) + const Duration(seconds: 1);
    if (delay <= Duration.zero) return;
    _boundaryTimer = Timer(delay, () {
      if (!mounted) return;
      if (_dayChangedSinceLoad) {
        unawaited(_refresh());
      } else {
        setState(() {});
        _armBoundaryTimer();
      }
    });
  }

  // [PH1C] SUB_ADMIN 사업장 전환 감지 — effectiveBusinessId 변경 시 갱신
  // OWNER는 effectiveBusinessId가 항상 null → 오작동 없음
  // CF canonical summary는 전체 aggregate → 사업장 전환과 무관하지만 권한 변경 등
  // 연관 상태 변화가 동반될 수 있으므로 함께 갱신
  void _onBusinessSwitchCheck() {
    if (!mounted) return;
    final newBizId = _cachedUp?.effectiveBusinessId;
    if (newBizId == _renderedEffectiveBizId) {
      _rerunIfPermissionChanged();
      return;
    }
    _renderedEffectiveBizId = newBizId;
    // [BUNDLE1] 새 범위로 회차를 다시 연다(이전 범위 섹션은 인자 불일치로 쓰이지 않는다).
    _beginBundleRound(includePostings: true);
    // _businesses 캐시 초기화 → 새 사업장 기준 재조회
    setState(() => _businesses = []);
    _loadApprovedBusinessStatus();
    unawaited(_loadStaffingReadiness());
    unawaited(_loadTodayAttendance());
    unawaited(_loadTodayUnits());
    unawaited(_loadPostingReadiness());
    unawaited(_loadCanonicalSummary());
    // 범위가 바뀌면 공고 현황도 새 범위로 다시 센다(이전 사업장 값 커밋 0 — controller 순차 사이클).
    _loadPostings();
  }

  // ── [SUBADMIN-SCOPE.40] 선택 사업장 권한으로 출발 여부가 갈리는 loader ──────
  //
  // 서버는 오늘 출근의 확정 명단(`workerOperation`)에 canManageWorkers 를,
  // 준비 상태의 날인 조회에 canManageTo 또는 canManageContract 를 요구한다.
  // 권한이 없는 사업장(예: 급여만 허용)에서 이 loader 들이 그대로 출발해
  // 거절될 조회 4건을 보냈다. 화면은 이미 그 구역을 그리지 않는다
  // (`_buildTodayOps` 의 canSeeAttendance, 서브관리자 준비 카드 없음) —
  // 조회만 화면과 같은 판정을 따르게 한다. 판정은 `checkCurrentBusiness` 하나다.

  /// 오늘 출근 — 확정 명단이 없으면 근태 기록(급여 권한으로도 읽힘)만으로는
  /// 출근 수를 셀 수 없다. 그래서 명단 권한이 이 loader 의 권한이다.
  ///
  /// 서브관리자만 판정한다 — 소유자는 사업장별 권한이 없다(`_canCreatePosting` 과
  /// 같은 모양).
  PermissionCheck _attendanceGate(UserProvider up) =>
      _focusCheck(up, Perm.manageWorkers); // [R6 J22] 사용자 불러오기 전 = 모름(출발 안 함 · 바뀌면 _rerunIfPermissionChanged)

  /// 준비 상태 — 서브관리자에게 이 값의 소비자는 공고 탭과 공고 등록뿐이다
  /// (홈 준비 카드는 서브관리자에게 그리지 않는다). 둘 다 canManageTo 다.
  PermissionCheck _readinessGate(UserProvider up) =>
      _focusCheck(up, Perm.manageTo); // [R6 J22] 사용자 불러오기 전 = 모름(출발 안 함 · 바뀌면 _rerunIfPermissionChanged)

  /// 권한이 바뀌었으면 그 권한이 막던 loader 만 다시 돈다. 같은 사업장 안의
  /// 변화다 — 사업장 전환은 위에서 전부 다시 읽는다.
  void _rerunIfPermissionChanged() {
    final up = _cachedUp;
    if (up == null) return;
    final a = _attendanceGateRun;
    if (a != null && _attendanceGate(up) != a) unawaited(_loadTodayAttendance());
    final r = _readinessGateRun;
    if (r != null && _readinessGate(up) != r) unawaited(_loadPostingReadiness());
    // 업무 현황(공고 관리 권한)도 같은 방식 — 권한이 바뀌면 그 loader 만 다시 돈다.
    final u = _todayUnitsGateRun;
    if (u != null && _todayUnitsGate(up) != u) {
      unawaited(_loadTodayUnits());
      _loadPostings();
    }
  }

  PermissionCheck? _todayUnitsGateRun;

  /// 오늘 업무 회차 원천이 연결돼 있는가 — production(`AdminHomeReads.of`)은 언제나 true.
  bool get _todayUnitsConnected => _reads.dayStaffing != null;

  /// 오늘 카드의 D·T 기준을 업무 회차 loader 가 소유하는가(마지막 출발 때 허용 + 원천 연결).
  bool get _unitsOwnBasis => _todayUnitsConnected && _todayUnitsGateRun == PermissionCheck.allowed;

  /// 업무 회차를 보여줄 수 있는 사용자·실행인가(공고 관리 권한 + 원천 연결).
  bool _canSeeUnits(UserProvider up) => _todayUnitsConnected && _verified(up, Perm.manageTo);

  /// [U304b-A] 오늘 업무 회차 — 서버(`callableGetDayStaffingDetail`)가 공고 관리 권한을 요구한다.
  ///   소유자는 언제나 허용(사업장별 권한 없음).
  PermissionCheck _todayUnitsGate(UserProvider up) =>
      _focusCheck(up, Perm.manageTo); // [R6 J22] 사용자 불러오기 전 = 모름(출발 안 함 · 바뀌면 _rerunIfPermissionChanged)

  /// [U304b-A] 오늘(D)의 업무 회차를 사업장마다 읽는다 — `업무별 현황` 과 같은 응답·같은 거름.
  ///
  ///   사업장별로 실패를 따로 받는다: 성공한 곳의 회차로 숫자를 만들고, 실패한 곳 수는
  ///   부분 조회로 말한다(전체·전원·없음 단정 0). 모두 실패하면 숫자를 만들지 않는다.
  ///   가장 마지막에 출발한 호출만 커밋한다(세대 가드) — 늦은 응답이 새 범위·새 날을 덮지 않는다.
  Future<void> _loadTodayUnits() async {
    if (!mounted) return;
    final seq = ++_todayUnitsSeq;
    final up = context.read<UserProvider>();
    final gate = _todayUnitsGate(up);
    _todayUnitsGateRun = gate;
    // [U304b-A] 원천이 연결되지 않은 실행(시험 경계 — production 은 언제나 연결)은 읽지도,
    //   미확인으로 세지도 않는다. 권한 거부와 같은 '보여줄 것 없음'으로 둔다.
    if (!_todayUnitsConnected) {
      _perfDone('units', n: 0);
      setState(() {
        _todayUnits = null;
        _todayUnitsOkBiz = 0;
        _todayUnitsFailedBiz = 0;
        _todayUnitsDenied = false;
        _todayUnitsLoading = false;
      });
      return;
    }
    if (gate != PermissionCheck.allowed) {
      _perfDone('units', n: 0);
      setState(() {
        _todayUnits = null;
        _todayUnitsOkBiz = 0;
        _todayUnitsFailedBiz = 0;
        _todayUnitsDenied = gate == PermissionCheck.denied;
        _todayUnitsLoading = gate == PermissionCheck.unknown;
      });
      return;
    }
    setState(() {
      _todayUnitsLoading = true;
      _todayUnitsDenied = false;
    });
    final now = (_reads.clock ?? AppClock.now)();
    final today = FormatHelper.toKstDate(now);
    try {
      final businesses = await _getBusinesses();
      final read = _reads.dayStaffing;
      final (dayStart, _) = FormatHelper.kstDayRange(today);
      var ok = 0, failed = 0;
      final failedIds = <String>{};
      final units = <HomeDayUnit>[];
      if (read == null) {
        failed = businesses.length;
      } else {
        final results = await Future.wait(businesses.map((b) async {
          try {
            final rows = await read(
                businessId: b.id, dayStartMs: dayStart.millisecondsSinceEpoch);
            return (b, rows);
          } catch (e) {
            if (e is ReadBundleSessionChanged) rethrow; // [J17 · R6-C2] 사업장 하나의 실패로 접지 않는다 — 바깥이 옛 회차를 끝낸다
            debugPrint('⚠️ [home] 오늘 업무 현황 조회 실패 ${b.id}: $e');
            return (b, null);
          }
        }));
        for (final (b, rows) in results) {
          if (rows == null) {
            failed++;
            failedIds.add(b.id);
            continue;
          }
          ok++;
          for (final r in rows) {
            if (!r.countsAsDayUnit) continue;
            units.add(HomeDayUnit(businessId: b.id, businessName: b.name, row: r));
          }
        }
      }
      if (!mounted || seq != _todayUnitsSeq) return;
      _perfDone('units', ok: failed == 0, n: units.length);
      setState(() {
        _todayUnits = (ok == 0 && failed > 0) ? null : units;
        _todayUnitsOkBiz = ok;
        _todayUnitsFailedBiz = failed;
        _todayUnitsFailedIds = failedIds;
        _todayUnitsLoading = false;
        _todayLoadedDay = today;
        _todayLoadedAt = now;
      });
      _armBoundaryTimer();
    } catch (e) {
      if (e is ReadBundleSessionChanged) return; // [J17 · R6-C2] 세션 바뀐 옛 응답 — 옛 loader 종료(상태·토스트·저장소 기록 0)
      debugPrint('❌ _loadTodayUnits 실패: $e');
      if (!mounted || seq != _todayUnitsSeq) return;
      _perfDone('units', ok: false);
      setState(() {
        _todayUnits = null;
        _todayUnitsOkBiz = 0;
        _todayUnitsFailedBiz = 0;
        _todayUnitsLoading = false;
        _todayLoadedDay = today;
        _todayLoadedAt = now;
      });
    }
  }

  // 자동 트리거(FCM·앱 복귀)용 — 30초 쿨다운 + 동시 실행 방어
  // [POSTING-V2-02B.2] 공고·근무 탭 mutation 수신.
  // Home이 낸 mutation은 이미 해당 성공 콜백이 필요한 loader만 돌렸으므로 건너뛴다.
  // _autoRefresh를 재사용하므로 기존 30초 쿨다운이 연속 mutation을 흡수한다.
  void _onAdminMutation() {
    final rev = WorkforceController.dataRevision.value;
    if (rev <= _lastSeenMutationRevision) return;
    _lastSeenMutationRevision = rev;
    if (WorkforceController.lastMutationOrigin == AdminMutationOrigin.home) {
      return;
    }
    if (mounted) _autoRefresh();
  }

  void _autoRefresh() {
    final now = DateTime.now(); // clock-ok: 경과 측정(자동 새로고침 30초 쿨다운)
    if (_lastAutoRefreshAt != null &&
        now.difference(_lastAutoRefreshAt!) < const Duration(seconds: 30)) { return; }
    _lastAutoRefreshAt = now;
    _refresh();
  }

  // pull-to-refresh용 — 쿨다운 없이 항상 실행, 동시 실행만 방어
  Future<void> _refresh() async {
    if (_isRefreshing) return;
    _isRefreshing = true;
    _perfBegin(const ['summary', 'staffing', 'businesses', 'attendance', 'units', 'readiness'],
        trigger: 'refresh');
    _beginBundleRound(includePostings: true);
    try {
      _loadPostings();
      await Future.wait([
        _loadCanonicalSummary(),
        _loadStaffingReadiness(),
        _loadTodayAttendance(),
        _loadTodayUnits(),
        // [P2-01] 당겨서 새로고침으로도 첫 공고 준비 상태가 갱신돼야 한다.
        //   _reloadReadiness()는 내부에서 사업장 조회를 먼저 await하므로
        //   이 목록에 넣어도 순서가 보장된다.
        _reloadReadiness(),
      ]);
    } finally {
      _isRefreshing = false;
    }
  }

  // Canonical Action Summary 로드 (4개 Action 셀: unsentContract/unpaidWage/wageChangeRequest/settlementRequest)
  // 실패 시 _canonicalSummary = null 유지 — false zero 방지
  Future<void> _loadCanonicalSummary() async {
    if (!mounted) return;
    final seq = ++_summarySeq;
    setState(() => _canonicalSummaryLoading = true);
    try {
      // [PH1D] SUB_ADMIN: effectiveBusinessId scope → 서버가 membership 검증 후 단일 사업장 집계
      // OWNER: null → 기존 전체 aggregate 유지
      final up = context.read<UserProvider>();
      final selectedBizId = up.currentUser?.isSubAdmin == true
          ? up.effectiveBusinessId
          : null;
      final summary = await _reads.summary(
        selectedBusinessId: selectedBizId,
      );
      PerfLog.mark('admin.summary.done', () => {'ok': true});
      if (!mounted || seq != _summarySeq) return;
      _perfDone('summary');
      setState(() {
        _canonicalSummary = summary;
        _canonicalSummaryLoading = false;
      });
    } catch (e) {
      if (e is ReadBundleSessionChanged) return; // [J17 · R6-C2] 세션 바뀐 옛 응답 — 옛 loader 종료(상태·토스트·저장소 기록 0)
      debugPrint('❌ _loadCanonicalSummary 실패: $e');
      if (!mounted || seq != _summarySeq) return;
      _perfDone('summary', ok: false);
      setState(() {
        _canonicalSummary = null; // 에러 상태 유지 — 0건으로 표시 금지
        _canonicalSummaryLoading = false;
      });
    }
  }

  // canonical summary 준비 여부 확인.
  // 미준비(로딩 중 / 실패)이면 에러 UX 표시 후 false 반환.
  bool _ensureCanonicalSummary(BuildContext ctx) {
    if (_canonicalSummaryLoading) {
      ToastHelper.showInfo('업무 정보를 불러오고 있어요');
      return false;
    }
    if (_canonicalSummary != null) return true;
    // null + loading=false → 로드 실패
    _showCanonicalError(ctx);
    return false;
  }

  // canonical summary 로드 실패 시 Snackbar + 재시도
  void _showCanonicalError(BuildContext ctx) {
    ScaffoldMessenger.of(ctx).showSnackBar(
      SnackBar(
        content: const Text('업무 정보를 불러오지 못했어요'),
        action: SnackBarAction(
          label: '다시 시도',
          onPressed: () => unawaited(_loadCanonicalSummary()),
        ),
        duration: const Duration(seconds: 4),
      ),
    );
  }

  Future<void> _loadApprovedBusinessStatus() async {
    final up = context.read<UserProvider>();
    if (up.currentUser?.uid == null) return;
    try {
      // SubAdmin: effectiveBusinessId 단일 ID 기준
      // BUSINESS_ADMIN: managedBusinessIds 전체
      final ids = AdminPermissions.fromUserProvider(up).focusScopeIds; // [R6 J24]
      // [AH-V2-01] 실패를 빈 목록으로 받지 않는다.
      //   []로 받으면 _hasApprovedBusiness=false + _businesses=[] 가 되어
      //   사업장이 있는 관리자에게 '사업장을 등록하세요' 배너가 뜬다.
      //   throw하면 아래 catch가 _hasApprovedBusiness를 null로 유지 → 배너 미표시.
      final businesses = await _reads.businessesByIds(ids);
      PerfLog.mark('admin.businesses.done', () => {'n': businesses.length});
      _perfDone('businesses', n: businesses.length);
      if (mounted) {
        setState(() {
          _hasApprovedBusiness = businesses.any((b) => b.isApproved);
          _businesses = businesses;
        });
      }
    } catch (e) {
      if (e is ReadBundleSessionChanged) return; // [J17 · R6-C2] 세션 바뀐 옛 응답 — 옛 loader 종료(상태·토스트·저장소 기록 0)
      debugPrint('❌ 사업장 조회 실패: $e');
      _perfDone('businesses', ok: false);
      if (mounted) ToastHelper.showError('사업장 정보를 불러오지 못했어요. 잠시 후 다시 시도해 주세요');
    }
  }

  // [5D.2A] 승인 사업장별 readiness 로드 — 서버 5D.1A와 동일 정책
  // isApproved + (canonical license OR ownerId legacy) + active workTypes >= 1
  // 호출자(SubAdmin/co-admin) license는 fallback으로 사용하지 않음
  //
  // [FP-01] 사업장이 0개이거나 전부 미승인이어도 중단하지 않는다.
  //   신규 관리자에게야말로 "첫 공고까지 무엇이 남았는지"가 필요하다.
  //   이전에는 여기서 early return 해 _readinessLoaded가 false로 남았고,
  //   그 결과 준비 카드가 아예 렌더되지 않았다.
  Future<void> _loadPostingReadiness() async {
    // [R7-P4.4E.2A] 판정은 **화면 밖**에서 한다.
    //
    //   예전에는 이 계산이 Home State 안에만 있었다. 그래서 Home 을 한 번도
    //   그리지 않고 공고 탭으로 바로 들어가면 아무도 답을 갖고 있지 않았고,
    //   공고 탭은 그 모름을 '정상 · 공고 0건' 으로 그렸다.
    //   Home 은 여전히 setup UX 의 owner 다 — 전체 체크리스트와 각 단계로
    //   가는 길은 여기에만 있다. 바뀐 것은 **사실을 누가 계산하는가** 뿐이다.
    final up = context.read<UserProvider>();
    final uid = up.currentUser?.uid;
    final scopeKey =
        FirstPostingReadinessStore.scopeKeyOf(_businesses.map((b) => b.id));

    // [SUBADMIN-SCOPE.40] 공고 권한이 확인된 경우에만 계산한다(소유자는 언제나 허용).
    //   허용이 아니면 날인·사업주 문서를 묻지 않는다. 준비 값은 비워 둔다 —
    //   이전 사업장의 값이 남지 않게. 모름이면 아직 끝난 것이 아니다.
    final seq = ++_readinessSeq;
    final gate = _readinessGate(up);
    _readinessGateRun = gate;
    if (gate != PermissionCheck.allowed) {
      if (!mounted) return;
      _perfDone('readiness', n: 0);
      setState(() {
        _readinessMap = const {};
        _firstPosting = null;
        _readinessLoaded = gate != PermissionCheck.unknown;
        _readinessFailed = false;
      });
      return;
    }

    late final FirstPostingReadinessResult result;
    try {
      result = await FirstPostingReadinessResolver.resolve(
        businesses: _businesses,
        postingReadiness: _reads.postingReadiness,
        contractTemplates: _reads.contractTemplates,
        selectableForNewContract: (list) =>
            ContractTemplateModel.selectableForNewContract(
                    list.cast<ContractTemplateModel>())
                .isNotEmpty,
        callerHasSeal: up.currentUser?.sealBase64?.isNotEmpty ?? false,
      );
    } catch (e) {
      if (e is ReadBundleSessionChanged) return; // [J17 · R6-C2] 세션 바뀐 옛 응답 — 옛 loader 종료(상태·토스트·저장소 기록 0)
      debugPrint('❌ [readiness] 준비 상태 계산 실패: ');
      if (seq != _readinessSeq) return;
      _perfDone('readiness', ok: false);
      FirstPostingReadinessStore.markFailed(uid: uid, scopeKey: scopeKey);
      // [impl_21 · Q18] 실패도 끝난 상태다 — Hero 를 로딩에 묶어 두지 않는다. 준비 값은 모름이라 비운다.
      if (!mounted) return;
      setState(() {
        _readinessMap = const {};
        _firstPosting = null;
        _readinessLoaded = true;
        _readinessFailed = true;
      });
      return;
    }

    if (!mounted || seq != _readinessSeq) return;
    _perfDone('readiness');
    setState(() {
      _readinessMap = result.readinessMap;
      _firstPosting = result.readiness;
      _readinessLoaded = true;
      _readinessFailed = false;
    });

    // 공고 root·CreateTO 가 같은 값을 본다. 누구의·어느 사업장 집합에 대한
    // 판정인지까지 함께 남긴다 — 계정이 바뀌면 남의 값을 이어 쓰지 않는다.
    FirstPostingReadinessStore.publish(result.readiness,
        uid: uid, scopeKey: scopeKey);
  }

  // ── [POSTING-V2-02C.1] readiness CTA 대상 사업장 ────────────────
  // 이전에는 세 CTA가 모두 `_businesses.first`로 갔다. 업무가 없는 쪽이 A인데
  // 이미 업무가 있는 B의 화면이 열리면, 관리자는 "업무가 있는데 왜 미완료인가"를
  // 보게 된다. 아래 선택은 모두 _readinessMap 위의 순수 계산이다 — 추가 조회 없음.
  //
  // _businesses의 기존 순서를 그대로 쓴다. 새 정렬 정책을 만들지 않는다.

  BusinessModel? _firstBusinessWhere(
    bool Function(BusinessPostingReadiness? r) test,
  ) {
    for (final b in _businesses) {
      if (test(_readinessMap[b.id])) return b;
    }
    return null;
  }

  /// 업무 등록 CTA 대상.
  ///   1순위 — 업무만 추가하면 바로 공고를 만들 수 있는 사업장
  ///   2순위 — 승인됐지만 업무가 없는 사업장 (등록증 결핍은 사업장 task 몫)
  ///   3순위 — 아직 승인 전이라 readiness를 알 수 없는 사업장
  ///           (승인 전에도 업무를 준비할 수 있다는 기존 계약 유지)
  /// 셋 다 없으면 null — 이동시키지 않고 '선행 필요'로 남긴다.
  /// [R8-P7.4] 업무 상태를 못 읽은 사업장은 대상이 아니다 — 업무가 이미 있는
  ///   사업장으로 보내면 "등록하라는데 이미 있다"가 된다.
  BusinessModel? get _workTypeCtaBusiness =>
      _firstBusinessWhere((r) =>
          r != null && r.isApproved && r.hasLicense && r.isMissingWorkTypes) ??
      _firstBusinessWhere(
          (r) => r != null && r.isApproved && r.isMissingWorkTypes) ??
      _firstBusinessWhere((r) => r == null);

  /// 사업장 task CTA 대상 — 승인이나 등록증이 빠진 사업장.
  /// readinessMap은 승인 사업장만 담으므로 r == null은 미승인을 뜻한다.
  BusinessModel? get _businessCtaBusiness =>
      _firstBusinessWhere((r) => r == null || !r.isApproved || !r.hasLicense);

  /// 계약서 템플릿 CTA 대상. 템플릿은 관리자 전체 합산이라 사업장별 결핍이
  /// 없다 — 실제로 공고를 낼 사업장을 우선하고, 없으면 준비 중인 사업장.
  BusinessModel? get _templateCtaBusiness =>
      _firstBusinessWhere((r) => r != null && r.isReady) ??
      _firstBusinessWhere((r) => r != null && r.isApproved && r.hasLicense) ??
      _firstBusinessWhere((r) => r != null && r.isApproved) ??
      _firstBusinessWhere((r) => r == null);

  Future<void> _safeNavigate(Future<void> Function() action) async {
    if (_isNavigating) return;
    _isNavigating = true;
    try {
      await action();
    } catch (e) {
      debugPrint('❌ 탐색 오류: $e');
      if (mounted) ToastHelper.showError('처리 중 오류가 발생했어요');
    } finally {
      _isNavigating = false;
    }
  }

// D0~D+7 인력 현황 로드
  // D0는 오늘 운영 Block에서 사용, D+1~D+7은 Phase 2D(Future Staffing Block)에서 재사용.
  // 실패 시 _staffingReadiness = null 유지 — false zero 방지 (ERROR≠ZERO)
  Future<void> _loadStaffingReadiness() async {
    if (!mounted) return;
    final seq = ++_staffingSeq;
    setState(() => _staffingLoading = true);
    try {
      final up = context.read<UserProvider>();
      final selectedBizId = up.currentUser?.isSubAdmin == true
          ? up.effectiveBusinessId
          : null;
      final result = await _reads.staffingReadiness(
        selectedBusinessId: selectedBizId,
      );
      PerfLog.mark('admin.staffing.done', () => {'ok': true});
      if (!mounted || seq != _staffingSeq) return;
      _perfDone('staffing');
      setState(() {
        _staffingReadiness = result;
        _staffingLoading = false;
      });
    } catch (e) {
      if (e is ReadBundleSessionChanged) return; // [J17 · R6-C2] 세션 바뀐 옛 응답 — 옛 loader 종료(상태·토스트·저장소 기록 0)
      debugPrint('❌ _loadStaffingReadiness 실패: $e');
      if (!mounted || seq != _staffingSeq) return;
      _perfDone('staffing', ok: false);
      setState(() {
        _staffingReadiness = null; // 에러 상태 — 0 표시 금지
        _staffingLoading = false;
      });
    }
  }

  // 오늘 출근 현황 로드 — attendance + confirmed roster 결합
  //
  // 출근 (checkedIn):
  //   - attendance record where checkInAt != null (Case C/D)
  //
  // 확인 필요 (needsAttention):
  //   (1) attendance record where status == NO_SHOW || absent  [Case E]
  //   (2) confirmed app where no att record + now >= scheduledStart  [Case B]
  //
  // 그레이스 피리어드: 없음 (코드베이스 전체에 미정의, isLate()도 0분 이상이 기준)
  //
  // [AH-V2-06] roster는 OrThrow variant를 쓴다. 이전에는 내부 try-catch가 []를
  // 반환해 조회 실패가 '확인 필요 0'·'출근 0'으로 새어나갔다 (ERROR != ZERO 위반).
  // 이제 roster·attendance 중 하나라도 실패하면 세 숫자가 함께 null이 된다.
  //
  // 실패 시 _todayCheckedIn = null 유지 — false zero 방지 (ERROR≠ZERO)
  Future<void> _loadTodayAttendance() async {
    if (!mounted) return;
    final seq = ++_attendanceSeq;
    // [SUBADMIN-SCOPE.40] 인력 권한이 확인된 경우에만 읽는다(소유자는 언제나 허용).
    //   거부·확인 실패면 묻지 않고 값을 비운다 — 숫자를 0으로 주장하지 않고
    //   (ERROR≠ZERO), 이전 사업장 값도 남기지 않는다. 화면은 이미 이 구역을
    //   그리지 않는다. 모름이면 확인될 때까지 기다린다(spinner 유지).
    final gate = _attendanceGate(context.read<UserProvider>());
    _attendanceGateRun = gate;
    if (gate != PermissionCheck.allowed) {
      _perfDone('attendance', n: 0);
      setState(() {
        _todayCheckedIn       = null;
        _todayCheckedOut      = null;
        _todayNeedsAttention  = null;
        _hasTodayRoster       = null;
        _todayRosterCount     = null;
        _todayNowNoCheckIn    = false;
        _todayEndedNoCheckOut = false;
        _attendanceLoading    = gate == PermissionCheck.unknown;
      });
      return;
    }
    setState(() => _attendanceLoading = true);
    try {
      // [AH-V2-01] 여기 도달했다는 것은 사업장 조회가 성공했다는 뜻이다.
      //   실패는 _getBusinesses()가 throw → 아래 catch에서 ERROR 상태로 간다.
      //   따라서 이 isEmpty는 "접근 가능한 사업장이 실제로 0개"만 의미한다
      //   (SubAdmin 권한 0개 포함) → 정상 0 표시.
      final businesses = await _getBusinesses();
      if (businesses.isEmpty) {
        if (mounted && seq == _attendanceSeq) {
          _perfDone('attendance', n: 0);
          setState(() {
            _todayCheckedIn       = 0;
            _todayCheckedOut      = 0;
            _todayNeedsAttention  = 0;
            _hasTodayRoster       = false;
            _todayRosterCount     = 0;
            _todayNowNoCheckIn    = false;
            _todayEndedNoCheckOut = false;
            _attendanceLoading    = false;
          });
        }
        return;
      }

      // [DU1 VQ] 주입 clock(LOCAL 렌더 전용) 우선, 없으면 실제 now — production 동작 동일
      final today    = FormatHelper.toKstDate((_reads.clock ?? AppClock.now)());
      final nowLocal = (_reads.clock ?? AppClock.now)(); // 한국 디바이스에서 local = KST

      // 병렬 로드 — 두 Future를 미리 생성해 동시에 실행
      final attFuture = Future.wait(
        businesses.map((b) => _reads.attendanceByDate(
          businessId: b.id, date: today)),
      );
      final rosterFuture = Future.wait(
        businesses.map((b) => _reads.confirmedWorkers(
          date: today, businessId: b.id)),
      );

      // [U304b perf1] 실제 근무시간(WorkDetail)은 **명단만** 있으면 된다 — 근태 응답을 기다리지 않고
      //   명단이 오는 즉시 출발한다(예전: 근태 → 명단 → 근무시간 차례로 기다림 · 근태가 늦으면 그만큼 직렬).
      //   읽는 것·건수·실패 의미는 같다(어느 하나라도 실패하면 아래 catch 가 세 숫자를 함께 비운다).
      final confirmedFuture =
          rosterFuture.then((r) => r.expand((l) => l).toList());
      final timeFuture = confirmedFuture.then((allConfirmed) =>
          PerfLog.timed('PERF_HOME.call', 'workDetailTimes',
              () => _reads.workDetailTimes(allConfirmed), count: (r) => r.length));
      // [ROOT-FUTURE] 나중에 await 하는(또는 앞에서 return 하면 아예 await 하지 않는) future — 먼저 실패해도 '처리되지 않은 오류'(Crashlytics fatal)로 새지 않게. await 하는 곳은 그대로 같은 오류를 받는다.
      rosterFuture.ignore();
      confirmedFuture.ignore();
      timeFuture.ignore();
      final allAttendance = (await attFuture).expand((l) => l).toList();
      final allConfirmed  = await confirmedFuture;

      // applicationId → AttendanceModel (중복 집계 방지용)
      final attMap = <String, AttendanceModel>{};
      for (final a in allAttendance) {
        if (a.applicationId.isNotEmpty) attMap[a.applicationId] = a;
      }

      // [AH-V2-04A.1] 실제 적용 근무시간 — AttendanceStatusDialog·급여 확정과
      //   같은 소스. 지원서 원본 시각만 쓰면 workDetail override가 걸린 근무에서
      //   Home과 Dialog의 시간 경계가 갈린다.
      //   비용은 근로자 수가 아니라 고유 (toId, slotId) 쌍 수에 비례한다.
      final timeMap = await timeFuture;

      // [U304b-A] I/O — 같은 D 로스터(근무자 명단 원천) 하나의 모집단에서 센다.
      //   I = 유효 출근 기록이 확인된 배정 건수, O = 그중 퇴근 기록까지 확인된 건수.
      //   applicationId 로 한 번만 센다(근태 문서 중복 무시). 단위는 **건**이며 고유 사람 수·
      //   현재 현장 인원이 아니다(누적 기록). 퇴근만 있고 출근이 없는 역전 기록은 O 에 넣지 않는다.
      final seen = <String>{};
      var checkedIn = 0;
      var checkedOut = 0;
      final byBiz = <String, ({int roster, int checkedIn, int checkedOut})>{};
      for (final app in allConfirmed) {
        if (!seen.add(app.id)) continue;
        final att = attMap[app.id];
        final cur = byBiz[app.businessId] ?? (roster: 0, checkedIn: 0, checkedOut: 0);
        final inn = att?.checkInAt != null;
        final out = inn && att!.checkOutAt != null;
        byBiz[app.businessId] = (
          roster: cur.roster + 1,
          checkedIn: cur.checkedIn + (inn ? 1 : 0),
          checkedOut: cur.checkedOut + (out ? 1 : 0),
        );
        if (!inn) continue;
        checkedIn++;
        if (out) checkedOut++;
      }

      // [AH-V2-04A] 근태 확인 — canonical actionability 판정.
      //   AttendanceReviewHelper가 Home과 AttendanceStatusDialog 검토 탭의
      //   단일 기준이다. 처리를 끝낸 건(NO_SHOW·결근·정산 진입·관리자 확인)은
      //   빠지므로, 처리하면 이 숫자가 실제로 줄어든다.
      //
      //   모수는 오늘 확정 로스터 — dialog와 동일하다. Set 의 원소는
      //   **applicationId** 라 근태 문서가 중복돼도 한 근무는 1로 센다.
      //   [R7-P1-4 H1] uid Set 이 아니므로 인원수 보장이 아니다 — 한 사람이
      //   같은 날 겹치지 않는 두 근무를 확정받으면 2 가 된다. 그래서 이 값의
      //   단위는 **건**이고 표시도 `근태 확인 N건` 이다.
      //
      // [U304b-B] 같은 판정에서 오늘 카드의 **징후**만 뽑는다(숫자·행동은 처리할 일 소유).
      //   진행 중(예정 시간) 배정의 출근 기록 없음 / 예정 종료 배정의 퇴근 기록 없음.
      final reviewAppIds = <String>{};
      var nowNoCheckIn = false;
      var endedNoCheckOut = false;
      for (final app in allConfirmed) {
        final start = WorkDetailHelper.effectiveStart(app, timeMap);
        final end = WorkDetailHelper.effectiveEnd(app, timeMap);
        final att = attMap[app.id];
        if (!AttendanceReviewHelper.requiresReviewNow(
          now: nowLocal,
          workDate: today,
          scheduledStart: start,
          scheduledEnd: end,
          attendance: att,
        )) {
          continue;
        }
        reviewAppIds.add(app.id);
        // [F317-HOME-KST · R6 J29] 회차 구간은 공통 Kst.shiftSpan(시작 00:00–23:59 · 종료 24:00 까지 · 종료≤시작 = 익일) —
        //   레거시 HH:mm:ss 만 호환층에서 정규화하고, 시·분 초과(24:59 · 분 60)는 확인 불가로 건너뛴다.
        final span = Kst.shiftSpan(today, FormatHelper.legacyHm(start), FormatHelper.legacyHm(end));
        if (span == null) continue;
        final startAt = span.start;
        final endAt = span.end;
        if (att?.checkInAt == null && !nowLocal.isBefore(startAt) && nowLocal.isBefore(endAt)) {
          nowNoCheckIn = true;
        }
        if (att?.checkInAt != null && att?.checkOutAt == null && !nowLocal.isBefore(endAt)) {
          endedNoCheckOut = true;
        }
      }
      final needsAttention = reviewAppIds.length;

      if (!mounted || seq != _attendanceSeq) return;
      _perfDone('attendance', n: seen.length);
      setState(() {
        _todayCheckedIn       = checkedIn;
        _todayCheckedOut      = checkedOut;
        _todayNeedsAttention  = needsAttention;
        _hasTodayRoster       = allConfirmed.isNotEmpty;
        _todayRosterCount     = seen.length;
        _todayAttByBiz        = byBiz;
        _todayNowNoCheckIn    = nowNoCheckIn;
        _todayEndedNoCheckOut = endedNoCheckOut;
        _attendanceLoading    = false;
        // 업무 회차를 읽지 않는 사용자(인력 권한만)·실행에서는 이 조회가 오늘 카드의 D·T 기준이다.
        //   회차를 읽는 경우에는 그 loader 가 기준을 소유한다(두 기준을 섞지 않는다).
        if (!_unitsOwnBasis) {
          _todayLoadedDay = today;
          _todayLoadedAt = nowLocal;
        }
      });
      _armBoundaryTimer();
    } catch (e) {
      if (e is ReadBundleSessionChanged) return; // [J17 · R6-C2] 세션 바뀐 옛 응답 — 옛 loader 종료(상태·토스트·저장소 기록 0)
      debugPrint('❌ _loadTodayAttendance 실패: $e');
      if (!mounted || seq != _attendanceSeq) return;
      _perfDone('attendance', ok: false);
      setState(() {
        _todayCheckedIn       = null; // 에러 상태 — 0 표시 금지 (ERROR≠ZERO)
        _todayCheckedOut      = null;
        _todayNeedsAttention  = null;
        // 실패를 '로스터 없음'으로 커밋하지 않는다.
        _hasTodayRoster       = null;
        _todayRosterCount     = null;
        _todayNowNoCheckIn    = false;
        _todayEndedNoCheckOut = false;
        _attendanceLoading    = false;
      });
    }
  }

  /// 관리 사업장 목록 (최초 1회 조회 후 캐시).
  ///
  /// [AH-V2-01] 조회 실패를 빈 목록으로 변환하지 않는다 — throw한다.
  ///   실패를 []로 바꾸면 호출부가 "사업장 0개"와 구분할 수 없고,
  ///   오늘 출근이 실패를 '0명'으로, 상태 배너가 '사업장을 등록하세요'로
  ///   표시하게 된다. 둘 다 관리자에게 거짓 운영 신호다.
  /// 호출부 계약:
  ///   · 데이터 로더 — 자체 try/catch에서 error 상태로 전환 (수치 표시 금지)
  ///   · 네비게이션 — _safeNavigate가 잡아 오류 토스트 표시
  Future<List<BusinessModel>> _getBusinesses() async {
    if (_businesses.isNotEmpty) return _businesses;
    final up = context.read<UserProvider>();
    // SubAdmin: effectiveBusinessId 단일 ID, BUSINESS_ADMIN: managedBusinessIds 전체
    final ids = AdminPermissions.fromUserProvider(up).focusScopeIds; // [R6 J24]
    final businesses = await _reads.businessesByIds(ids);
    _businesses = businesses; // 캐시만 갱신 — UI에 직접 영향 없으므로 setState 불필요
    return businesses;
  }

  /// [BUSINESS-ARCHIVE] 관리 사업장이 모두 운영 종료·중지 상태인가.
  ///   `isApproved:false` 만 보면 승인 대기와 구별되지 않는다.
  bool get _allBusinessesClosed =>
      _businesses.isNotEmpty && _businesses.every((b) => b.isDeactivated);

  /// [BUSINESS-ARCHIVE] 종료 뒤에도 남는 일 — 지나간 근무의 기록·급여 처리 위치.
  static const String _closedBusinessGuide =
      '새 공고와 모집은 할 수 없어요. 지난 근무의 급여·정산은 급여 탭에서, '
      '계약은 관리 탭의 계약 관리에서 계속 처리할 수 있어요';

  /// STATE P/A/B/C 체크 — 모든 기능 진입 전 공통 게이트
  Future<void> _requireApprovedBusiness(
      BuildContext context, Future<void> Function() proceed) async {
    final up = context.read<UserProvider>();
    // STATE P: 계정 확인 대기 (외국인)
    if (up.currentUser?.accountStatus == 'pending') {
      ToastHelper.showWarning('계정 확인이 완료되면 이용할 수 있어요');
      return;
    }
    // 사업장 정보 로딩 중
    if (_hasApprovedBusiness == null) {
      ToastHelper.showWarning('사업장 정보를 불러오고 있어요. 잠시 후 다시 시도해 주세요');
      return;
    }
    // STATE A: 사업장 없음
    if (_businesses.isEmpty) {
      // SUB_ADMIN은 사업장을 직접 등록하지 않음 — 배정 정보 확인 안내
      ToastHelper.showWarning(
        up.currentUser?.isSubAdmin == true
            ? '사업장 정보를 확인할 수 없어요. 사업장 관리자에게 문의해 주세요'
            : '먼저 사업장을 등록해 주세요',
      );
      return;
    }
    // [BUSINESS-ARCHIVE] STATE D: 모든 사업장이 운영 종료·중지 — 승인 대기가 아니다.
    if (!_hasApprovedBusiness! && _allBusinessesClosed) {
      ToastHelper.showWarning(_closedBusinessGuide);
      return;
    }
    // STATE B: 사업장 승인 대기
    if (!_hasApprovedBusiness!) {
      ToastHelper.showWarning('사업장이 승인되면 이용할 수 있어요');
      return;
    }
    // STATE C: 정상
    await proceed();
  }

  // ── 반응형 스케일 ──────────────────────────────────────────────
  /// 레이아웃 배율 — 공용 owner 에 위임한다.
  ///
  ///   이 화면에는 사설 사본이 있었다(`0.82/0.92/1.0/1.08`). 책임은
  ///   `ResponsiveHelper.getScale` 과 **같다** — 둘 다 화면 폭으로 정하는
  ///   **레이아웃 치수 전용** 배율이고, 폰트는 [TYPO-01] 에 따라 어느 쪽도
  ///   건드리지 않는다(글자 크기는 base × OS TextScaler 뿐이다).
  ///   같은 책임이 두 벌 있으면 한쪽만 조정돼 화면마다 간격 체계가 갈린다.
  ///
  ///   위임으로 값이 바뀌는 구간: `<360` 0.82→0.85, `<400` 0.92→0.90,
  ///   `>=480` 1.08→1.0(태블릿 여백 확대 없어짐). 정보가 숨거나 줄지 않는다 —
  ///   320·360·390·480·600dp 렌더로 확인했다(`admin_home_content_render_test`).
  ///
  ///   남은 사설 사본 3벌(`user_home_screen`·`income_detail_screen`·
  ///   `wage_detail_screen`)은 같은 곡선이지만 **이 Phase 소유가 아니다.**
  double _s(BuildContext context) => ResponsiveHelper.getScale(context);

  @override
  Widget build(BuildContext context) {
    final s = _s(context);
    return Selector<UserProvider, _AdminHomeData>(
      selector: (_, p) => (
        userName: p.currentUser?.name ?? '관리자',
        // 권한이 바뀌면 값이 바뀌고, 값이 바뀌면 Home이 다시 그려진다.
        // [R6 J20] 네 상태 그대로 구독 — 값은 같고 신선도만 바뀌는 전이(allowed → error)도 다시 그린다.
        canManageTo: _focusCheck(p, Perm.manageTo),
        canManageWorkers: _focusCheck(p, Perm.manageWorkers),
        canManageContract: _focusCheck(p, Perm.manageContract),
        canManageWage: _focusCheck(p, Perm.manageWage),
        // [CROSS-DOMAIN-R5.1F.1] Hero는 선택 사업장이 아니라 배정 전체의
        //   scope를 본다 — 그 판정에 쓰는 값도 같이 구독해야 한다.
        subAdminPermissionsLoaded: p.subAdminPermissionsLoaded,
        canManageToAnywhere: AdminPermissions.fromUserProvider(p).checkAny(Perm.manageTo), // [R6 J22] 하이드레이션 전 = 모름
        // [CROSS-DOMAIN-R5.1F.5] 권한 bool은 그대로인데 전송 상태만 바뀌는
        //   전이가 있다(verified → error). bool만 구독하면 true→true라
        //   다시 그리지 않아, 검증되지 않은 값으로 Task와 CTA가 남는다.
        permissionHealth: p.currentBusinessPermissionHealth,
      ),
      builder: (context, data, _) {
        final theme = Theme.of(context);
        final up = context.read<UserProvider>();
        return Scaffold(
          // [CP04] 정밀 §6 — 두 홈 배경은 white 로 정돈(전역 Scaffold 기본값은 그대로). 최상위 그룹은 raised 한 겹.
          backgroundColor: AppColors.surface,
          body: SafeArea(
            bottom: false,
            child: RefreshIndicator(
              onRefresh: _refresh,
              child: SingleChildScrollView(
                physics: const AlwaysScrollableScrollPhysics(
                    parent: BouncingScrollPhysics()),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildHeader(context, s, data.userName, up),
                    // [CP04] 정밀 §9 — 머리/사업장 scope → 큰 운영 머리·KST 날짜·(허용 시) 등록 → 법적·준비 상태 → Hero → 섹션.
                    _buildOpsHead(context, up),
                    const SizedBox(height: 16),
                    _buildStateBanner(context, s, theme, up),
                    // [R7-LEGAL.1B.1] 약관 재동의 할 일.
                    //   약관 동의는 **개인 계정의 법적 상태**다 — 사업장
                    //   소유 설정(등록증·인감)과 성격이 다르므로 하위관리자
                    //   에게도 그대로 보인다. 해당 없으면 스스로 사라진다.
                    // [CP04] 법적·준비 상태는 Hero(운영 상태) 앞에 둔다(정밀 §9 순서).
                    LegalTaskCard(scale: s, loadReadiness: _reads.legalReadiness),
                    // [impl_21 · Q18] 준비 상태를 확인하지 못했을 때만 — 준비 칸의 자리(Hero 앞)에 한 줄.
                    _buildReadinessFailedRow(s, up),
                    // [HOME-V2-08D.2] Adaptive Hero — 지금 가장 먼저 알아야
                    //   하는 상태 하나를 해석한다. 준비 미완료 카드도 여기로
                    //   들어왔다(state = setup).
                    _buildAdaptiveHero(context, s, theme, up),
                    // [AH-V2-05B] TODAY → TASK → NEXT.
                    //   오늘 상황을 본 다음 바로 지금 처리할 일이 오고,
                    //   다음 운영 준비(향후 인력 부족)가 마지막이다.
                    //   처리할 일이 0건이어도 이 순서는 고정한다 — Home 위치가
                    //   매번 달라지면 관리자가 화면을 학습할 수 없다.
                    //
                    // [HOME-V2-08D.2] 각 섹션은 자기 truth로 렌더 여부를
                    //   정한다. "없다"는 말은 Hero가 한 번만 하고, 섹션은
                    //   보여줄 것이 있을 때만 나온다. 순서는 그대로다.
                    ..._buildSections(context, s, theme, up),
                    SizedBox(height: 32 * s), // Bottom Nav가 gesture bar padding 내부 처리
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
