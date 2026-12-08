// lib/screens/business_admin/payroll/payroll_payment_dashboard_screen.dart
// ignore_for_file: unused_import
import 'dart:async';
//
// 급여 지급(송금) 현황 대시보드 — 연/월 자유 탐색, 통합 이체현황 탭
// - 헤더: ← 년 → | ← 월 →
// - 필터: [월 지급] [주 지급] [일 지급] + 서브필터(주차/날짜)
// - 통합 이체현황 탭: 미이체(🔴) + 이체완료(🟢) 한 목록
// - 변경요청 / 중간정산 탭

import 'package:flutter/foundation.dart' show setEquals, visibleForTesting;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../../models/core/attendance_model.dart';
import '../../../models/core/wage_detail_model.dart';
import '../../../models/core/payment_change_request_model.dart';
import '../../../models/core/interim_settlement_request_model.dart';
import '../../../providers/user_provider.dart';
import '../../../services/payroll_payment_service.dart';
import '../../../services/firestore_service.dart';
import '../../../theme/app_colors.dart';
import '../../../utils/person_label.dart';
import '../../../utils/format_helper.dart';
import '../../../utils/request_relation_error.dart';
import '../../../utils/payroll_due_scope.dart';
import '../../../utils/responsive_helper.dart';
import '../../../utils/text_layout.dart';
import '../../../widgets/common/amount_text.dart';
import '../../../utils/toast_helper.dart';
import '../../../utils/payroll_excel_helper.dart';
import '../../../utils/transfer_export_plan.dart';
import '../../../utils/settled_net_sum.dart';
import '../../../utils/settled_pay_sum.dart';
import '../../../widgets/admin/gross_net_total.dart';
import '../../../utils/encryption_helper.dart';
import '../../../utils/dialog_helper.dart';
import '../../../widgets/calendar/carrot_style_calendar.dart';
import '../../../utils/payment_due_date_calculator.dart';
import '../../../widgets/dialogs/styled_dialog.dart' show StyledDialog;
import '../../../widgets/common/loading_widget.dart';
import '../../../widgets/common/app_page_scaffold.dart';
import '../../../utils/navigation_helper.dart';
import '../../../screens/common/notification_screen.dart';
import '../../../widgets/common/notification_badge.dart';
import '../../../widgets/common/app_empty_state.dart';
import '../../../widgets/common/app_search_bar.dart';
import '../../../widgets/common/app_tab_label.dart';
import '../../../widgets/common/app_batch_action_bar.dart';
import '../../../widgets/common/app_filter_chip.dart';
import '../../payroll/payslip_period_helper.dart';
import '../../../permissions/admin_permissions.dart';
import 'payroll_payment_dashboard_reads.dart';
import '../../../models/core/business_member_model.dart';  // MemberPermissions
import '../../../services/payroll_readiness_service.dart'; // [PII-DOC-R1.6.1]
import 'package:cloud_functions/cloud_functions.dart';      // [PII-DOC-R1.6.1A]
import '../../../utils/server_reject_codes.dart';
import '../../../time/time.dart';
import '../../../api/api_code.dart';
import '../../../presentation/pay_schedule_group_text.dart';
import '../unclosed_action_queue_screen.dart';
import '../../../presentation/admin_copy_text.dart';


part 'payroll_payment_dashboard_detail.dart';
part 'payroll_payment_dashboard_cards.dart';
part 'payroll_payment_dashboard_actions.dart';
part 'payroll_payment_dashboard_tabs.dart';

/// [Q10 / A301-04 · 판정302 §3 · 12-05] 이체 목록이 빈 첫 사용자 — '급여 확정은 어디서?'의 답이 없었다.
///   급여 확정 = 근무일 마감(홈 할 일 '마감 필요' 와 같은 화면 · 같은 canManageWage — 이 대시보드 진입 게이트와 같은 권한).
///   빈 상태 두 곳(미이체 전체 · 날짜별)이 같은 문장 · 같은 버튼을 쓴다. 추가 조회 0.
const String kPayrollEmptyConfirmHint = "미확정 급여는 '마감 필요'에서 확정해요";

Widget payrollOpenUnclosedQueueAction(BuildContext context, {required VoidCallback onChanged}) => TextButton(
      onPressed: () async {
        final changed = await Navigator.push<bool>(context, UnclosedActionQueueScreen.route());
        if (changed == true) onChanged();
      },
      child: const Text('마감 필요 보기'),
    );

/// [SIM-XFER-COUNT] 근로자 카드의 이체 완료 처리 뒤 화면이 말할 건수.
///
///   [requested] 는 보낸 근태 수, [result] 는 서버 응답에서 만든 결과다.
///   `processed` = 이번에 새로 이체 완료로 바뀐 건, `already` = 이미 이체돼 있던 건.
///
///   예전에는 `requested − skipped` 로 셌다. 이미 이체된 건은 skipped 가 아니라
///   그렇게 세면 아무것도 바뀌지 않았는데 "N건 이체 완료"가 떴다.
///   일괄 경로(_markBatch)와 같게 **서버가 말한 건수**를 쓴다.
@visibleForTesting
({int processed, int already}) workerTransferOutcome({
  required int requested,
  required MarkTransferResult result,
}) =>
    (processed: result.transferredNow, already: result.alreadyTransferred.length);

class PayrollPaymentDashboardScreen extends StatefulWidget {
  final String businessId;
  final String? businessName;
  final int year;
  final int month;
  final int initialTab;

  /// 홈 "급여 미이체" 진입 시 true.
  /// 미이체 탭(tab 0)을 전체 기간 outstanding으로 로드.
  /// 기존 월별 UX는 변경 없음.
  final bool showAllOutstanding;

  /// 홈 "중간정산 요청" 진입 시 true.
  /// 중간정산 탭(tab 3)을 PENDING 전용으로 필터링.
  /// 기존 일반 탭3 진입(PENDING+APPROVED)은 변경 없음.
  final bool showPendingSettlementOnly;

  /// [PAYROLL-BANNER-DUE-SCOPE] 급여 탭 배너(`오늘 처리할 송금`) 진입 시 true.
  ///   전체 미이체 뷰에서 **오늘(KST)까지 지급 예정**인 건만 보인다 — 배너 숫자와
  ///   같은 조건(`PayrollDueScope`). [showAllOutstanding] 과 함께 쓴다.
  ///   홈 `이체 대기` 진입(false)은 미래 예정까지 보이는 지금 의미 그대로다.
  final bool outstandingDueByToday;

  /// [.81 MONTH-PENDING-SCOPE] 월 상세 `지급 현황` 진입 시 true.
  ///   미이체 탭이 날짜(지급 예정일 == 선택일) 대신 **이 달 근무의 미이체 전체**를 보인다 —
  ///   월 상세의 `미이체 N건`·탭 배지와 같은 집합이다. 예전에는 오늘 날짜 보기로 열려
  ///   지난 지급 예정일의 미이체가 빠지고 `미이체 2` 배지 아래 `0명`이 떴다(.48 관찰·.81 DEV 재현).
  ///   다른 탭·다른 진입(홈·배너·알림)은 그대로다.
  final bool pendingWholeMonth;

  /// 배너가 이미 읽은 전 기간 미이체 목록(배너를 센 바로 그 목록). [showAllOutstanding] 일 때
  ///   첫 화면은 이것으로 그린다(이름·지급 준비는 평소처럼 읽는다). 새로고침·처리 뒤 갱신은 서버에서 다시 읽는다.
  final List<AttendanceModel>? initialOutstanding;

  /// 이 화면에서 급여를 바꿨다(처리·취소·정산·변경요청 등 — 처리 뒤 갱신 경로 전부).
  ///   여는 쪽이 돌아와서 다시 읽을지를 이것으로 정한다.
  final VoidCallback? onMutated;

  /// 진입 권한 읽기 경계(PB-V7). production 은 null → [PayrollPaymentDashboardReads.of].
  final PayrollPaymentDashboardReads? reads;

  const PayrollPaymentDashboardScreen({
    super.key,
    required this.businessId,
    this.businessName,
    required this.year,
    required this.month,
    this.initialTab = 0,
    this.showAllOutstanding = false,
    this.showPendingSettlementOnly = false, //
    this.outstandingDueByToday = false,
    this.pendingWholeMonth = false,
    this.initialOutstanding,
    this.onMutated,
    this.reads,
  });

  @override
  State<PayrollPaymentDashboardScreen> createState() =>
      _PayrollPaymentDashboardScreenState();
}

class _PayrollPaymentDashboardScreenState
    extends State<PayrollPaymentDashboardScreen>
    with SingleTickerProviderStateMixin {
  // part 파일의 extension 이 setState 를 부를 수 있게 한다(동작 그대로 · protected 경고 회피).
  @override
  void setState(VoidCallback fn) => super.setState(fn);

  late final PayrollPaymentDashboardReads _reads = widget.reads ?? PayrollPaymentDashboardReads.of();


  final _payService = PayrollPaymentService();
  final _fsService  = FirestoreService();

  late final TabController _tabCtrl;

  // ── 연/월 탐색
  late int _selectedYear;
  late int _selectedMonth;

  // ── 데이터
  bool _isLoading = true;

  /// 조회 실패 사유.
  ///
  ///   이전에는 실패해도 로딩만 끄고 토스트를 띄웠다. 목록은 비어 있는
  ///   채로 남아 화면이 '미지급 0건 · 0원'을 정상처럼 말했다 — 돈이
  ///   걸린 자리에서 모르는 것을 없다고 말한 셈이다.
  String? _loadError;
  bool _fetchInProgress = false;
  bool _pendingReload = false;
  bool _isExporting = false;
  List<AttendanceModel> _allRecords = [];      // confirmed + transferred 합산 · 달력 월(KST)만

  /// [W1 12-07] 주급 보기 전용 — 그 달 주차 구간(첫 주 월요일 ~ 마지막 주 일요일 · 다음 달로 넘어갈 수 있다)의
  ///   confirmed + transferred. 월 보기·미이체 탭·배지·월 합계는 [_allRecords](달력 월)만 쓴다 — 섞지 않는다.
  List<AttendanceModel> _weekWindowRecords = [];
  List<PaymentChangeRequestModel>     _changeRequests    = [];
  List<InterimSettlementRequestModel> _settlementRequests = [];

  /// [R8-P1B] 요청 탭 두 개는 첫 화면을 막지 않는다.
  ///   받기 전에는 "없음"이 아니라 "모름"이다 — 배지도 목록도 그렇게 말한다.
  // [R8-P1D] 두 요청 목록은 서로 다른 mutation 이 건드린다 — 진행 상태도 따로 둔다.
  //   변경요청 승인이 중간정산 목록을 다시 읽게 하지 않기 위해서다.
  bool _changeRequestsInFlight = false;
  bool _settlementsInFlight = false;
  // [R8-P1D] 밀린 재로드가 무엇을 원했는지 — 좁히다가 빠뜨리지 않도록 합집합으로 둔다.
  bool _pendingWithRequests = false;
  bool _pendingAfterMutation = false;
  bool _changeRequestsLoaded = false;
  bool _settlementsLoaded = false;
  String? _changeRequestsError;
  String? _settlementRequestsError;

  /// showAllOutstanding 모드용 — 전 기간 미이체 기록
  List<AttendanceModel> _outstandingAll = [];
  bool _outstandingLoading = false;
  // true = CF/network 오류. false = 미조회 또는 성공.
  // _outstandingAll.isNotEmpty && _outstandingLoadError = refresh 실패 (기존 데이터 유지)
  // _outstandingAll.isEmpty  && _outstandingLoadError = 초기 진입 실패
  bool _outstandingLoadError = false;
  /// 실패 중에서도 "끝까지 읽지 못했다"(상한·읽기 실패).
  bool _outstandingIncomplete = false;

  /// 읽지 못한 급여 기록 수와 참조 코드(진단용, 개인정보 없음).
  int _outstandingUnreadable = 0;
  String? _outstandingRef;

  /// 새로고침이 실패해 **이전 조회 결과**를 보이는 중.
  ///   그 목록으로는 이체·스냅샷 갱신·통장사본 검토(쓰기)를 하지 않는다 — 이미 처리됐거나
  ///   바뀐 급여를 다시 처리할 수 있다. 완전한 재조회가 성공해야 풀린다(재조회 중에도 유지).
  bool _outstandingStale = false;

  /// 전체 미이체 뷰에서 쓰기 동작을 해도 되는가.
  bool get _outstandingWritable => !(widget.showAllOutstanding && _outstandingStale);

  /// [PAYROLL-V3-CONNECTED] 이 목록을 만든 조회의 기준 시각(KST 날짜 판정). 그리기 시각이 아니다 —
  ///   화면을 연 채 자정이 지나도 새 조회 없이 대상이 바뀌지 않는다. 다음 완전한 조회가 바꾼다.
  DateTime? _outstandingCutoff;

  /// [PAYROLL-V3-CONNECTED] 통장사본 검토 진행 중 — 연타로 열람·결정이 두 번 나가지 않는다.
  bool _reviewingBank = false;

  /// 쓰기 직전 판정. 각 행동은 **입구와 쓰기 직전** 두 번 부른다 — 확인 창을 기다리는 사이
  ///   새로고침이 실패해 이 목록이 이전 조회가 될 수 있다.
  /// 기준 날짜 표시(KST) — 예: `10월 20일`.
  String _dueCutoffLabel() {
    final d = FormatHelper.toKstDate(_outstandingCutoff ?? PayrollDueScope.now());
    return '${d.month}월 ${d.day}일';
  }

  bool _blockStaleWrite() {
    if (_outstandingWritable) return false;
    ToastHelper.showWarning('이전 조회 결과예요 · 다시 조회한 뒤 처리해 주세요');
    return true;
  }

  // ── 미이체 탭 날짜 (기본: 오늘)
  late DateTime _selectedTransferDate;

  // ── 급여형태 필터 (null=전체)
  String? _selectedPayType;  // 'monthly' | 'weekly' | 'daily' | null
  int?    _selectedWeek;     // 1‒N (주급 서브필터)
  DateTime? _selectedDay;    // 일급 서브필터

  // ── 일괄 선택
  final Set<String> _selectedIds = {};
  bool _batchMode = false;
  bool _isTransferring = false;

  /// [F291-C11] 월 목록(`_allRecords`)이 서버 결과로 교체될 때마다 올라간다 — 일괄 처리가 확인 창을 보는 사이
  ///   목록이 바뀌었으면(선택도 초기화된다) 옛 선택으로 쓰지 않는다.
  int _recordsGen = 0;

  /// 처리(이체·정산·스냅샷 등) **뒤** 갱신 중 — 목록을 지우지 않고(스피너 화면 0) 그대로 둔 채
  ///   화면 조작만 잠근다. 보이는 목록은 처리 **전** 조회라서, 방금 처리한 행이 아직 '이체처리' 를 달고 있다 —
  ///   그 목록으로 다시 쓰지 않게 갱신이 끝날 때까지 누르기를 막는다(얇은 진행 표시). 금액·건수·완료를 미리
  ///   바꾸지 않는다(서버 결과를 받은 새 목록만 앉힌다). 실패는 예전처럼 실패 화면(목록 없음)이다.
  ///   월 목록(_load)과 전체 미이체 목록(_loadAllOutstanding)을 따로 들고, 그 목록의 **마지막 조회가 앉을 때** 내린다.
  bool _baseRefreshAfterMutation = false;
  bool _outstandingRefreshAfterMutation = false;
  // 변경요청·중간정산 목록의 처리 뒤 갱신도 같은 잠금을 쓴다.
  bool _changeRequestsRefreshAfterMutation = false;
  bool _settlementsRefreshAfterMutation = false;
  bool _changeRequestsAgainAfterMutation = false;
  bool _settlementsAgainAfterMutation = false;
  bool get _refreshingAfterMutation =>
      _baseRefreshAfterMutation ||
      _outstandingRefreshAfterMutation ||
      _changeRequestsRefreshAfterMutation ||
      _settlementsRefreshAfterMutation;

  // ── 검색
  final _searchCtrl = TextEditingController();
  String _searchQuery = '';
  Timer? _searchDebounce;                        // H2: 검색 debounce

  // ── H1: build()마다 탭 재계산 방지 — 파생 상태 캐시
  List<MapEntry<String, List<AttendanceModel>>> _pendingGroups  = [];
  List<MapEntry<String, List<AttendanceModel>>> _filteredGroups = [];
  int  _pendingBadgeCount = 0;
  bool _pendingIsUrgent   = false;
  // [PERF-2] 급여형태별 인원 수 — build()마다 3회 순회 방지
  int _cMonthly = 0;
  int _cWeekly  = 0;
  int _cDaily   = 0;
  /// [W1 12-07] '전체' 칩 인원 — 달력 월 기준(주급 칩만 주차 구간을 센다 · 전체에 다음 달 사람을 더하지 않는다).
  int _cTotal   = 0;
  // [PERF-3] 이체현황 탭 요약헤더 금액 — build()마다 4회 순회 방지
  //   [B7 표시 합계] 알려진 실수령 합 + 금액 누락 건수(SettledNetSum) — 이체 실행값이 아니다.
  SettledNetSum _cachedConfirmedNet   = SettledNetSum.of(const []);
  SettledNetSum _cachedTransferredNet = SettledNetSum.of(const []);

  // ── 계좌 정보 캐시
  final Map<String, Map<String, String>> _userBankCache = {};

  /// [PII-DOC-R1.6.1] 근로자별 **현재** 지급 준비 상태.
  final Map<String, PayrollReadinessInfo> _readiness = {};

  /// 조회하지 못한 근로자 — "확인 필요"와 섞지 않는다.
  Set<String> _readinessUnknown = <String>{};
  String _lastTransferNote = '';

  // [CROSS-DOMAIN-R5.1F.3] 이 화면이 열려 있는 동안만 대상 사업장을 구독한다.
  VoidCallback? _releasePermsWatch;

  // ─────────────────────────────────────────────────
  @override
  void initState() {
    super.initState();
    _selectedYear  = widget.year;
    _selectedMonth = widget.month;
    final now = AppClock.now();
    _selectedTransferDate = FormatHelper.toKstDate(now);
    _tabCtrl = TabController(length: 4, vsync: this, initialIndex: widget.initialTab.clamp(0, 3));
    _tabCtrl.addListener(() {
      if (!_tabCtrl.indexIsChanging) {
        setState(() {
          _batchMode = false;
          _selectedIds.clear();
        });
      }
    });
    _searchCtrl.addListener(_onSearchChanged);
    // target business permission gate — widget.businessId 기준
    // BUSINESS_ADMIN: 즉시 허용 (member document 불필요)
    // SUB_ADMIN: target business permission 비동기 확인 후 data load
    // 기타 USER: pop (아래 _startDashboard 가 isSubAdmin == false 로 분기)
    final up = context.read<UserProvider>();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _releasePermsWatch = context
          .read<UserProvider>()
          .watchBusinessPermissions(widget.businessId);
    });
    final role = AdminPermissions.fromUserProvider(up);
    if (role.isOwner) {
      // BUSINESS_ADMIN — fast path: target permission load 없이 기존 load 실행
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _load();
        if (widget.showAllOutstanding) _loadAllOutstanding();
      });
    } else if (role.isSubAdmin) {
      // SUB_ADMIN — target business permission async check 후 load
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _loadTargetPermissionsAndStart();
      });
    } else {
      // USER (non-admin, non-subadmin) — access denied
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        Navigator.of(context).pop();
      });
    }
  }

  void _onSearchChanged() {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 300), () {
      final q = _searchCtrl.text.trim();
      if (q == _searchQuery) return;
      setState(() { _searchQuery = q; _recomputeDerived(); });
    });
  }

  // SUB_ADMIN target business permission 비동기 확인 후 data load.
  // FAIL CLOSED: error / null / canManageWage=false 모두 pop으로 처리.
  // global selected business(A) 변경 없음 — widget.businessId(B) one-shot 조회만.
  Future<void> _loadTargetPermissionsAndStart() async {
    final up = context.read<UserProvider>();
    final uid = up.currentUser?.uid;
    if (uid == null || uid.isEmpty) {
      if (mounted) Navigator.of(context).pop();
      return;
    }
    try {
      final perms = await _reads.memberPermissions(widget.businessId, uid);
      if (!mounted) return;
      if (perms == null || !Perm.manageWage.allowedBy(perms)) {
        Navigator.of(context).pop();
        return;
      }
      // target permission 확정 — data load 허용.
      // [CROSS-DOMAIN-R5.1F.3] 값을 화면 state로 들고 있지 않는다. 이후 판정은
      //   구독이 갱신하는 provider의 사업장별 권한이 canonical이다.
      _load();
      if (widget.showAllOutstanding) _loadAllOutstanding();
    } catch (e) {
      debugPrint('❌ [BIZCTX-01A] target permission 로드 실패: $e');
      if (mounted) Navigator.of(context).pop();
    }
  }

  // target business 기준 cancel 권한이 여기 있었다.
  // [CROSS-DOMAIN-R5.1F.3] 진입 시점 snapshot(_targetPermissions)으로 bool을
  //   만들어 상세 화면에 넘기던 구조를 없앴다 — 그 bool은 화면에 머무는 동안
  //   갱신되지 않고, "검증된 허용"과 "예전에 허용이었음"을 구분하지 못한다.
  //   이제 상세 화면이 UserProvider.checkForBusiness로 직접 본다.

  // H1: 파생 상태(필터링 결과·배지) 일괄 재계산 — setState 콜백 내에서 호출
  void _recomputeDerived() {
    _pendingGroups    = _getPendingGroups();
    _filteredGroups   = _getFilteredGroups();
    // [.6-P1] 배지는 목록과 같은 population 을 센다 — 노쇼·결근 0원은 제외.
    _pendingBadgeCount = _allRecords
        .where((r) => r.isPayableForTransfer)
        .map((r) => r.userId).toSet().length;
    _pendingIsUrgent  = _pendingBadgeCount > 0;

    // [PERF-2] 급여형태별 인원 수 캐시 — _buildPayTypeChips() build()마다 3회 순회 방지
    _cMonthly = _allRecords
        .where((r) => r.wageDetail?.payScheduleType == 'monthly')
        .map((r) => r.userId).toSet().length;
    // [W1 12-07] 주급 칩 인원 = 주급 보기가 보이는 목록(주차 구간)과 같은 모집단.
    _cWeekly = _weekWindowRecords
        .where((r) => r.wageDetail?.payScheduleType == 'weekly')
        .map((r) => r.userId).toSet().length;
    _cDaily = _allRecords.where((r) {
      final t = r.wageDetail?.payScheduleType;
      return t == 'same_day' || t == 'next_day';
    }).map((r) => r.userId).toSet().length;
    _cTotal = _cMonthly + _cDaily + _allRecords
        .where((r) => r.wageDetail?.payScheduleType == 'weekly')
        .map((r) => r.userId).toSet().length;

    // [PERF-3] 이체현황 탭 요약헤더 금액 캐시 — build()마다 4회 순회 방지
    final allFiltered = _filteredGroups.expand((e) => e.value).toList();
    _cachedConfirmedNet   = SettledNetSum.of(allFiltered
        .where((r) => r.wageStatus == AttendanceModel.wageConfirmed));
    _cachedTransferredNet = SettledNetSum.of(allFiltered
        .where((r) => r.wageStatus == AttendanceModel.wageTransferred));
  }

  @override
  void dispose() {
    _releasePermsWatch?.call();
    _searchDebounce?.cancel();
    _tabCtrl.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  // ══════════════════════════════════════════════════════════
  // 데이터 로드
  // ══════════════════════════════════════════════════════════

  /// [R8-P1D] [withRequestTabs] = 요청 목록까지 다시 읽을 것인가.
  ///
  ///   이체·이체취소처럼 서버가 attendance 만 바꾼 mutation 뒤에는 false 다.
  ///   변경요청·중간정산 목록은 그 mutation 으로 바뀌지 않는다 — 다시 읽을
  ///   이유가 없다.
  ///
  ///   [afterMutation] = 이 갱신이 이미 성공한 처리의 뒤끝인가.
  ///   갱신이 실패해도 처리가 실패한 것은 아니다. 그 둘을 같은 문장으로
  ///   말하지 않기 위해 구분한다.
  Future<void> _load({bool withRequestTabs = true, bool afterMutation = false}) async {
    if (!mounted) return;
    // 처리 뒤 갱신(요청 탭 제외 재조회 · afterMutation)은 모두 "이 화면에서 바꿨다" 는 뜻이다.
    if (!withRequestTabs || afterMutation) _markMutated();
    // 처리 뒤 갱신이고 지금 정상 목록을 보이는 중이면 목록을 유지한 채 잠근다(밀린 재조회여도 먼저 잠근다 —
    //   진행 중이던 조회는 `_pendingReload` 때문에 앉지 않고, 처리 뒤 조회가 앉을 때 풀린다).
    if (afterMutation && !_isLoading && _loadError == null && !_baseRefreshAfterMutation) {
      setState(() => _baseRefreshAfterMutation = true);
    }
    if (_fetchInProgress) {
      _pendingReload = true;
      _pendingWithRequests = _pendingWithRequests || withRequestTabs;
      _pendingAfterMutation = _pendingAfterMutation || afterMutation;
      return;
    }
    _pendingReload = false;
    _pendingWithRequests = false;
    _pendingAfterMutation = false;
    // 재시도 시작 — 이전 실패 표시를 지운다.
    if (_loadError != null) setState(() => _loadError = null);
    _fetchInProgress = true;
    if (!_isLoading && !_baseRefreshAfterMutation) setState(() => _isLoading = true);
    try {
      // [R8-P1B] 첫 화면을 가로막는 것은 급여 자체뿐이다.
      //   변경요청·중간정산 두 CF가 각각 500ms 넘게 걸리는데, 급여 조회는
      //   50ms대다. 넷을 함께 기다리는 동안 화면 전체가 스피너였고, 그 시간을
      //   정한 것은 정작 지금 보고 있지 않은 탭의 데이터였다.
      // [W1 12-07] 달력 월 ∪ 그 달 주차 구간을 한 번 읽고 나눈다 — 주차는 월~일 전체라 마지막 주가
      //   다음 달로 넘어간다(예: 12월 4주차 = 12/28~1/3). 달력 월로만 읽으면 그 날짜가 주차·주간 명세·엑셀에서 빠졌다.
      final fetchRange = PayslipPeriodHelper.weeklyFetchRangeOf(_selectedYear, _selectedMonth);
      final results = await Future.wait([
        _payService.getPayrollRecords(
            businessId: widget.businessId,
            year: _selectedYear, month: _selectedMonth,
            wageStatus: AttendanceModel.wageConfirmed, range: fetchRange),
        _payService.getPayrollRecords(
            businessId: widget.businessId,
            year: _selectedYear, month: _selectedMonth,
            wageStatus: AttendanceModel.wageTransferred, range: fetchRange),
      ]);

      final confirmedPage   = results[0] as PayrollPage<AttendanceModel>;
      final transferredPage = results[1] as PayrollPage<AttendanceModel>;
      final split = PayslipPeriodHelper.splitMonthAndWeekWindow(
          [...confirmedPage.records, ...transferredPage.records], _selectedYear, _selectedMonth);
      final allRecs = split.month;

      final uids = {...allRecs.map((r) => r.userId), ...split.weekWindow.map((r) => r.userId)};
      await _loadBankInfo(uids);

      if (!mounted) return;
      // [R7-P1-5 PAY-2] 이 결과는 요청을 보낼 때의 연·월 것이다. 그 사이에 월을
      //   바꾸거나 mutation 갱신이 걸리면 `_pendingReload` 가 서 있고, 아래
      //   `finally` 가 새 범위로 다시 읽는다. 그때 낡은 목록을 먼저 앉히면
      //   **다른 달의 기록이 현재 달 제목 아래에 로딩이 끝난 모습으로** 보인다.
      //   적용하지 않고 로딩을 유지한 채 새 결과를 기다린다.
      if (_pendingReload) return;
      setState(() {
        _allRecords         = allRecs;
        _recordsGen++; // [F291-C11] 목록이 바뀌었다 — 진행 중 일괄 처리가 옛 선택으로 쓰지 않게
        _weekWindowRecords  = split.weekWindow; // [W1] 주급 보기 전용
        _selectedIds.clear();
        _batchMode = false;
        _recomputeDerived(); // H1: 파생 캐시 갱신
        _isLoading = false;  // M3: finally setState와 병합
        _baseRefreshAfterMutation = false; // 처리 뒤 목록이 앉았다 — 잠금 해제
      });
    } catch (e) {
      debugPrint('❌ 급여 대시보드 로드 실패: $e');
      if (mounted) {
        // 처리는 이미 서버에서 끝났다 — 갱신 실패를 처리 실패처럼
        //   말하지 않는다.
        ToastHelper.showError(afterMutation
            ? '처리는 완료됐어요. 최신 급여 현황을 불러오지 못했습니다'
            : '데이터를 불러오지 못했습니다');
        // [§22] 실패를 화면 상태로 남긴다 — 0건·0원으로 위장하지 않는다.
        setState(() {
          _isLoading = false;
          _baseRefreshAfterMutation = false; // 실패 화면이 목록을 대신한다(예전과 같다)
          _loadError = '급여 현황을 불러오지 못했습니다.';
        });
      }
    } finally {
      _fetchInProgress = false;
      // 연/월 변경으로 새 로드 요청이 밀린 경우 최신 상태로 재실행
      if (_pendingReload) {
        _load(withRequestTabs: _pendingWithRequests,
              afterMutation: _pendingAfterMutation);
      }
    }
    // [R8-P1B] 화면이 그려진 뒤에 요청 목록을 받는다.
    //   탭 배지가 이 값을 쓰므로 아예 안 부르지는 않는다 — 다만 급여 화면이
    //   나오는 것을 이 둘이 기다리게 하지 않는다.
    if (withRequestTabs) unawaited(_loadRequestTabs());
  }

  /// [PAYROLL-V3-RECOVERY] 화면 전체 오류의 '다시 시도' — **지금 실패한 조회만** 다시 읽는다.
  ///   이 오류는 월 조회 실패(_loadError)라 늘 월을 다시 읽는다. 전체 미이체 모드에서는 그 오류가
  ///   목록을 가리므로, 전체 미이체 조회도 실패해 있으면(_outstandingLoadError) 함께 다시 읽는다.
  ///   예전에는 월만 다시 읽어, 화면이 돌아온 뒤 '이전 조회' 안내의 '다시 조회'를 또 눌러야 풀렸다.
  ///   진행 중인 전체 미이체 조회는 다시 보내지 않는다. 이전 조회 표시는 완전한 재조회 성공 때만 풀린다.
  void _retryFailedReads() {
    _load();
    if (widget.showAllOutstanding && _outstandingLoadError && !_outstandingLoading) {
      _loadAllOutstanding();
    }
  }

  /// mutation 직후의 갱신.
  ///
  ///   무엇을 다시 읽을지는 **서버가 무엇을 썼는지**로 정한다. UI 버튼 이름이
  ///   아니라 writer 의 write-set 이 기준이다.
  ///   갱신이 실패해도 mutation 은 이미 끝났다 — 각 경로가 그렇게 말한다.
  bool _mutatedNotified = false;

  /// 여는 쪽에 "바뀌었다" 를 한 번 알린다.
  void _markMutated() {
    if (_mutatedNotified) return;
    _mutatedNotified = true;
    widget.onMutated?.call();
  }

  void _refreshAfterMutation({
    bool base = false,
    bool changeRequests = false,
    bool settlements = false,
  }) {
    _markMutated();
    if (base) unawaited(_load(withRequestTabs: false, afterMutation: true));
    // [PAYROLL-V3-CONNECTED] 전체 미이체 목록도 같은 attendance 를 보여 준다 — 예전에는 월 목록만 다시 읽어
    //   방금 이체 처리한 근로자가 이 목록에 남았다(10-19 OPEN). 실패하면 이전 조회로 표시돼 쓰기가 막힌다.
    if (base && widget.showAllOutstanding) {
      // 보이는 전체 미이체 목록은 처리 전 조회다 — 새 조회가 앉을 때까지 누르기를 막는다.
      if (_outstandingAll.isNotEmpty && !_outstandingRefreshAfterMutation) {
        setState(() => _outstandingRefreshAfterMutation = true);
      }
      unawaited(_loadAllOutstanding());
    }
    if (changeRequests) unawaited(_reloadChangeRequests(afterMutation: true));
    if (settlements) unawaited(_reloadSettlements(afterMutation: true));
  }

  /// [R8-P1B] 변경요청·중간정산 — 두 요청 탭의 데이터.
  ///
  ///   급여 목록과 달리 첫 화면을 막지 않는다. 둘은 서로도 독립이라
  ///   한쪽이 실패해도 다른 쪽 목록과 배지는 그대로 온다.
  ///   받기 전에는 배지를 그리지 않는다 — 모르는 것을 0건이라고 하지 않는다.
  Future<void> _loadRequestTabs() =>
      Future.wait([_reloadChangeRequests(), _reloadSettlements()]);

  /// [R8-P1D] 지급방식 변경 요청 목록만 다시 읽는다.
  ///
  ///   callableApprove/RejectPaymentChangeRequest 는 payment_change_requests
  ///   문서만 쓴다. 이미 확정된 급여 row 의 지급방식을 그 자리에서 고치지
  ///   않는다 — R6.4 가 정한 대로 효력은 서버 resolver 가 다음 계산 때 적용한다.
  ///   그러니 이 목록만 새로 읽으면 된다.
  Future<void> _reloadChangeRequests({bool afterMutation = false}) async {
    // 처리 뒤 갱신이면 보이는 목록(처리 전 조회)을 유지한 채 화면 누르기를 잠근다(§2-3 과 같은 방식).
    //   이미 다른 조회가 진행 중이면 그 조회는 처리 **전에** 출발했다 — 버리지 않고 끝난 뒤 한 번 더 읽는다
    //   (예전: 진행 중이면 처리 뒤 갱신을 그냥 버려, 처리 전 목록이 앉고 방금 처리한 요청에 승인 버튼이 남았다).
    if (mounted && afterMutation) {
      if (_changeRequestsLoaded && !_changeRequestsRefreshAfterMutation) setState(() => _changeRequestsRefreshAfterMutation = true);
      if (_changeRequestsInFlight) _changeRequestsAgainAfterMutation = true;
    }
    if (!mounted || _changeRequestsInFlight) return;
    setState(() {
      _changeRequestsInFlight = true;
      _changeRequestsError = null;
    });
    try {
      final v = await _payService.getPendingChangeRequests(widget.businessId);
      if (!mounted) return;
      setState(() {
        _changeRequests = v;
        _changeRequestsLoaded = true;
      });
    } catch (e) {
      debugPrint('❌ 지급방식 변경요청 로드 실패: $e');
      if (!mounted) return;
      setState(() => _changeRequestsError = afterMutation
          ? '처리는 완료됐어요. 목록을 새로 불러오지 못했습니다.'
          : '변경 요청을 불러오지 못했습니다.');
    } finally {
      if (mounted) setState(() => _changeRequestsInFlight = false);
    }
    // 처리 전에 출발한 조회가 막 끝났다 → 처리 뒤 상태로 한 번 더(잠금 유지).
    if (!mounted) return;
    if (_changeRequestsAgainAfterMutation) {
      _changeRequestsAgainAfterMutation = false;
      unawaited(_reloadChangeRequests(afterMutation: true));
      return;
    }
    if (_changeRequestsRefreshAfterMutation) {
      setState(() => _changeRequestsRefreshAfterMutation = false);
      // 처리 뒤 갱신이 실패했는데 목록은 보이는 중이면 그 사실을 말한다(예전엔 오류가 목록 뒤에 숨어 처리 전 목록이 정상처럼 남았다).
      if (_changeRequestsError != null && _changeRequestsLoaded) ToastHelper.showError(_changeRequestsError!);
    }
  }

  /// [R8-P1D] 중간정산 요청 목록만 다시 읽는다.
  ///
  ///   거절(callableRejectInterimSettlement)은 이 목록만 바꾼다.
  ///   승인·이체처리·승인취소는 attendance 도 함께 쓰므로 base 도 같이 읽는다.
  Future<void> _reloadSettlements({bool afterMutation = false}) async {
    // 처리 뒤 갱신이면 보이는 목록(처리 전 조회)을 유지한 채 화면 누르기를 잠근다(§2-3 과 같은 방식).
    //   이미 다른 조회가 진행 중이면 그 조회는 처리 **전에** 출발했다 — 버리지 않고 끝난 뒤 한 번 더 읽는다
    //   (예전: 진행 중이면 처리 뒤 갱신을 그냥 버려, 처리 전 목록이 앉고 방금 처리한 요청에 승인 버튼이 남았다).
    if (mounted && afterMutation) {
      if (_settlementsLoaded && !_settlementsRefreshAfterMutation) setState(() => _settlementsRefreshAfterMutation = true);
      if (_settlementsInFlight) _settlementsAgainAfterMutation = true;
    }
    if (!mounted || _settlementsInFlight) return;
    setState(() {
      _settlementsInFlight = true;
      _settlementRequestsError = null;
    });
    try {
      final v = await _payService.getPendingSettlementRequests(widget.businessId);
      if (!mounted) return;
      setState(() {
        _settlementRequests = v;
        _settlementsLoaded = true;
      });
    } catch (e) {
      debugPrint('❌ 중간정산 요청 로드 실패: $e');
      if (!mounted) return;
      setState(() => _settlementRequestsError = afterMutation
          ? '처리는 완료됐어요. 목록을 새로 불러오지 못했습니다.'
          : '중간정산 요청을 불러오지 못했습니다.');
    } finally {
      if (mounted) setState(() => _settlementsInFlight = false);
    }
    // 처리 전에 출발한 조회가 막 끝났다 → 처리 뒤 상태로 한 번 더(잠금 유지).
    if (!mounted) return;
    if (_settlementsAgainAfterMutation) {
      _settlementsAgainAfterMutation = false;
      unawaited(_reloadSettlements(afterMutation: true));
      return;
    }
    if (_settlementsRefreshAfterMutation) {
      setState(() => _settlementsRefreshAfterMutation = false);
      // 처리 뒤 갱신이 실패했는데 목록은 보이는 중이면 그 사실을 말한다(예전엔 오류가 목록 뒤에 숨어 처리 전 목록이 정상처럼 남았다).
      if (_settlementRequestsError != null && _settlementsLoaded) ToastHelper.showError(_settlementRequestsError!);
    }
  }

  // ─── 전체 미이체 로드 ─────────────────────────────────────────────

  /// [PAYROLL-ALL-UNTRANSFERRED] 전체 미이체 조회의 세대 — 새로고침·상세 복귀·당겨서
  ///   새로고침이 겹치면 **마지막에 시작한** 조회만 화면에 앉는다.
  int _outstandingGen = 0;

  /// 배너가 넘긴 목록 — **첫** 전체 미이체 조회 한 번만 쓰고 비운다(새로고침·처리 뒤는 서버).
  late List<AttendanceModel>? _outstandingSeed = widget.initialOutstanding;

  Future<void> _loadAllOutstanding() async {
    if (!mounted) return;
    final gen = ++_outstandingGen;
    final seed = _outstandingSeed;
    _outstandingSeed = null;
    // retry 진입 시 error flag 초기화. _outstandingAll은 유지
    // (refresh 중 기존 데이터가 화면에서 사라지지 않도록 함)
    setState(() {
      _outstandingLoading = true;
      _outstandingLoadError = false;
    });
    try {
      // 배너가 막 읽은 목록이 있으면 첫 화면은 그것으로 — 같은 전 기간 조회를 두 번 하지 않는다.
      final records = seed ??
          await _payService.getAllOutstandingWages(
            businessId: widget.businessId,
          );
      if (!mounted || gen != _outstandingGen) return; // 더 새 조회가 있다
      // [PAYROLL-ALL-UNTRANSFERRED] 이름과 지급 준비는 서로의 결과를 쓰지 않는다 —
      //   함께 받고, 목록·지급 준비를 **한 번에** 앉힌다(지급 준비 없는 목록을 먼저
      //   보이면 그 사이 카드가 '이체처리'를 단다).
      //   지급 준비는 이름 캐시와 무관하게 항상 이 목록의 근로자 전부를 묻는다 —
      //   예전에는 이름이 다 캐시돼 있으면 지급 준비 조회까지 건너뛰었다.
      final uids = records.map((r) => r.userId).toSet();
      final seq = _issueReadiness(uids);
      final uncached =
          uids.where((u) => !_userBankCache.containsKey(u)).toList();
      final readiness = _fetchReadinessAll(uids);
      await Future.wait([_loadWorkerNames(uncached), readiness]);
      final r = await readiness;
      if (!mounted || gen != _outstandingGen) return;
      setState(() {
        _outstandingAll = records;
        _outstandingCutoff = PayrollDueScope.now();
        _applyReadinessScoped(seq, uids, r);
        _outstandingLoading = false;
        _outstandingLoadError = false;
        _outstandingIncomplete = false;
        _outstandingStale = false;
        _outstandingUnreadable = 0;
        _outstandingRef = null;
        _outstandingRefreshAfterMutation = false; //
      });
    } catch (e) {
      debugPrint('[Payroll] _loadAllOutstanding 실패: $e');
      if (!mounted || gen != _outstandingGen) return; // 옛 실패가 새 결과를 지우지 않는다
      // 기존 data가 있는 refresh 실패 → 데이터 유지 + Toast 안내
      // 초기 진입 실패 → _outstandingLoadError=true → inline error UI 표시
      final hadData = _outstandingAll.isNotEmpty;
      final incomplete = e is PayrollQueryIncomplete;
      setState(() {
        _outstandingLoading = false;
        _outstandingLoadError = true;
        _outstandingIncomplete = incomplete;
        _outstandingStale = hadData;
        _outstandingUnreadable =
            e is PayrollQueryIncomplete ? e.unreadable.length : 0;
        _outstandingRef = e is PayrollQueryIncomplete ? e.reference : null;
        // 잠금은 푼다 — 남은 목록은 위 _outstandingStale(이전 조회)로 쓰기가 막힌다.
        _outstandingRefreshAfterMutation = false;
        // _outstandingAll: 변경하지 않음 — 기존 성공 데이터 보존
        //   (잘린 새 결과는 앉히지 않는다 — 이전의 완전한 목록이 남는다)
      });
      if (hadData) {
        ToastHelper.showError(incomplete
            ? '급여 정보를 끝까지 새로고침하지 못했습니다'
            : '급여 정보를 새로고침하지 못했습니다');
      }
    }
  }

  /// 전체 미이체 그룹 — 날짜 필터 없음, userId × paymentDueDate grouping
  List<MapEntry<String, List<AttendanceModel>>> _getPendingGroupsAll() {
    // [.6-P1] 서버 srvHomeUnpaidWage 와 같은 population.
    // [PAYROLL-BANNER-DUE-SCOPE] 배너 진입이면 배너가 센 것과 같은 조건으로 좁힌다.
    final recs = widget.outstandingDueByToday
        ? PayrollDueScope.dueByToday(
            _outstandingAll, _outstandingCutoff ?? PayrollDueScope.now())
        : _outstandingAll.where((r) => r.isPayableForTransfer).toList();

    final map = <String, List<AttendanceModel>>{};
    for (final r in recs) {
      // [W2 12-07] 묶음 키 = 지급 예정일의 KST 달력일(기기 시간대 성분 X) — 공용 _dueKeyPart.
      final duePart = _PayDashActions._dueKeyPart(r.paymentDueDate);
      (map['${r.userId}::$duePart'] ??= []).add(r);
    }

    if (_searchQuery.isNotEmpty) {
      final q = _searchQuery.toLowerCase();
      map.removeWhere((key, _) {
        final uid  = key.split('::').first;
        final name = (_userBankCache[uid]?['name'] ?? uid).toLowerCase();
        return !name.contains(q);
      });
    }

    // oldest paymentDueDate 먼저
    final entries = map.entries.toList()
      ..sort((a, b) {
        final da = _dueDateFromKey(a.key);
        final db = _dueDateFromKey(b.key);
        if (da == null && db == null) return 0;
        if (da == null) return 1;
        if (db == null) return -1;
        return da.compareTo(db);
      });
    return entries;
  }

  /// 이 화면이 users 문서에서 가져오는 것은 **이름뿐**이다.
  ///
  ///   예전에는 여기서 현재 프로필 계좌까지 받아 카드에 `은행 계좌번호`로 그렸다.
  ///   그런데 그 옆의 [이체 완료] 버튼은 Attendance 스냅샷 계좌로 처리한다.
  ///   화면이 보여주는 계좌와 실제로 돈이 가는 계좌가 다를 수 있었다는 뜻이다.
  ///   이제 카드도 스냅샷을 읽는다(_bankLineFor).
  ///
  /// [R8-P2.1] 이름 캐시와 지급 준비 상태는 **무효화 조건이 다르다.**
  ///
  ///   예전에는 이름 캐시가 다 차 있으면 여기서 곧장 반환했고, 그 바람에
  ///   지급 준비 조회까지 함께 건너뛰었다. 이름은 안 바뀌지만 지급 준비는
  ///   통장사본 검토 한 번으로 바뀐다 — 둘을 같은 조건으로 묶을 수 없다.
  ///   준비 상태만 다시 읽어야 하는 쪽은 [_reloadReadiness] 를 쓴다.
  Future<void> _loadBankInfo(Set<String> uids) async {
    final uncached = uids.where((u) => !_userBankCache.containsKey(u)).toList();
    // 여기서 '이름이 다 캐시됨'으로 곧장 돌아가면 지급 준비까지 건너뛴다 —
    //   위 R8-P2.1 이 말한 결함이 이 줄에 남아 있었다. 월을 갔다 돌아오면 지급 준비가 **떠나온 달**
    //   근로자의 것으로 남아 이 달 카드가 판정 없이 '이체처리'를 달았고, 조회 실패('모름')도
    //   새로고침으로 풀리지 않았다. 이름만 캐시로 건너뛴다(_loadWorkerNames 가 빈 목록을 거른다).
    // [R8-P1A] 이름 조회와 지급 준비 조회는 서로의 결과를 쓰지 않는다.
    //   둘 다 uids + businessId 만 있으면 되는데 직렬로 붙어 있어서
    //   왕복 한 번이 그냥 더 들었다.
    //   각자 자기 실패를 자기 안에서 끝낸다 — 한쪽이 실패해도 다른 쪽 결과가
    //   사라지지 않고, 급여 목록 자체도 영향받지 않는다.
    // [PAYROLL-ALL-UNTRANSFERRED] 전체 미이체 모드는 월 목록을 보여주지 않는다.
    //   여기서 월 근로자만으로 지급 준비를 통째로 갈아끼우면 전 기간 경로가 받은
    //   다른 달 근로자의 판정이 지워졌다(F4). 이 모드의 지급 준비는
    //   _loadAllOutstanding 하나가 쓴다.
    await Future.wait([
      _loadWorkerNames(uncached),
      if (!widget.showAllOutstanding) _loadPayrollReadiness(uids),
    ]);
  }

  /// 근로자 이름 배치 조회. 실패해도 이 함수 밖으로 던지지 않는다.
  Future<void> _loadWorkerNames(List<String> uncached) async {
    if (uncached.isEmpty) return;
    final failed = <String>{};
    try {
      final userMap = await _fsService.getUsersBatch(uncached,
          businessId: widget.businessId,
          purpose: FirestoreService.purposeWorkerDirectory,
          failedUids: failed);
      // [PAYROLL-V3-NAME · O2] 이름을 못 받은 이유를 안에서만 구분한다(화면 문구는 같다).
      //   실패한 사람은 캐시하지 않아 다음 조회 때 다시 묻는다.
      _nameLookupFailed
        ..removeAll(uncached)
        ..addAll(failed);
      for (final uid in uncached) {
        final user = userMap[uid];
        if (user == null) continue;
        // [R7-PRE1A.1] 표시 이름과 사람 번호를 함께 둔다.
        //   급여는 돈이 오가는 자리다 — 동명이인 두 줄이 이름만 같으면
        //   어느 쪽에 이체하는지 화면이 말해 주지 못한다.
        //   검색(name)은 이름만 쓰고, 표시는 번호가 붙은 쪽을 쓴다.
        _userBankCache[uid] = {
          'name': user.name,
          // [PAYROLL-V3-NAME · O2] 카드·확인 창이 같은 표시 이름을 쓴다(예전: 카드 name, 창 displayName).
          'display': user.displayName,
          if (user.personLabel != null) 'personNo': user.personLabel!,
        };
      }
    } catch (e) {
      _nameLookupFailed.addAll(uncached);
      debugPrint('❌ 근로자 이름 배치 로드 실패: $e');
    }
    final missing = uncached.where((u) => _knownDisplayName(u) == null).length;
    if (missing > 0) {
      debugPrint('[Payroll] 이름 확인 불가 $missing명 (조회 실패 ${failed.length}명)');
    }
  }

  // ── [PAYROLL-V3-NAME] 이름·인력번호 표시 ─────────────────────────────────────
  //
  //   이름은 대상을 정하지 않는다 — 대상은 언제나 카드가 쥔 근태(uid·id)다.
  //   이름을 모를 때 화면은 카드·확인 창 모두 '이름 확인 불가'라고 말하고, uid 를 이름 자리에
  //   쓰지 않는다. 서버(알림 문구)에는 아는 이름만 보낸다. 인력번호(P-014)는 서버가 이 사업장
  //   안에서 발급한 비민감 표시 번호다 — 이름과 따로 보이고, 동명이인을 가른다.
  //   상태: 캐시에 이름 있음 / 응답에 없음·이름 빈 값(_userBankCache 에 없거나 빈 값) /
  //   조회 호출 실패(_nameLookupFailed). 화면 문구는 같고, 실패만 다음 조회 때 다시 묻는다.

  static const String _nameUnknownLabel = '이름 확인 불가';
  final Set<String> _nameLookupFailed = {};

  String? _nonBlank(String? s) {
    final t = s?.trim();
    return (t == null || t.isEmpty) ? null : t;
  }

  /// 화면에 보일 이름. 모르면 null.
  String? _knownDisplayName(String uid) =>
      _nonBlank(_userBankCache[uid]?['display']) ??
      _nonBlank(_userBankCache[uid]?['name']);

  /// 알림 문구에 넣을 이름(사람 이름 그대로). 모르면 null — 대체 문구를 넣지 않는다.
  String? _knownNotifyName(String uid) => _nonBlank(_userBankCache[uid]?['name']);

  String? _personLabelOf(String uid) => _userBankCache[uid]?['personNo'];

  String _displayNameOf(String uid) => _knownDisplayName(uid) ?? _nameUnknownLabel;

  /// 확인 창 호칭 — `김지현(P-014)`. 번호가 없으면 이름만.
  String _confirmLabelOf(String uid) {
    final n = _displayNameOf(uid);
    final p = _personLabelOf(uid);
    return p == null ? n : '$n($p)';
  }

  /// 확인 문구의 받는 사람 — `김지현(P-014)님께` / `이름 확인 불가(P-014) 근무자에게`.
  ///   '이름 확인 불가님께'처럼 상태 문구에 호칭을 붙이지 않는다.
  String _addresseeOf(String uid, {bool possessive = false}) {
    final known = _knownDisplayName(uid) != null;
    final l = _confirmLabelOf(uid);
    if (known) return possessive ? '$l님의' : '$l님께';
    // 이름 미확인 받는 사람 = 번호 · 미확인 표현 그대로 + 확정 뒤 호칭 '근무자'(확인 문구 · 알림 payload 아님).
    return possessive ? '$l 근무자의' : '$l 근무자에게';
  }

  /// 알림용 이름 표 — 아는 이름만 담는다(예전: `name ?? uid`).
  Map<String, String> get _notifyNameByUid => {
        for (final u in _userBankCache.keys)
          if (_knownNotifyName(u) != null) u: _knownNotifyName(u)!,
      };

  /// [R8-P2.1] 지금 화면이 보여주고 있는 근로자 전부.
  ///
  ///   지급 준비 조회는 받은 목록으로 통째로 갈아끼우므로(아래 clear),
  ///   일부만 넘기면 나머지 근로자의 판정이 사라진다. 두 탭의 합집합을 쓴다.
  ///   [W1 12-07] 주급 보기(주차 구간 · 다음 달로 넘어간 날)의 근로자도 포함한다.
  Set<String> get _visibleWorkerUids => {
        ..._allRecords.map((r) => r.userId),
        ..._weekWindowRecords.map((r) => r.userId),
        ..._outstandingAll.map((r) => r.userId),
      };

  /// [R8-P2.1] 지급 준비 상태만 다시 읽는다.
  ///
  ///   canonical readiness 는 users 문서와 businessApplicantDocumentReviews
  ///   두 곳에서 나온다. 통장사본 검토는 두 번째를 쓴다 — 그러면 판정이
  ///   `STALE_MANUAL_REVIEW(ready=false)` 에서 `READY_MANUAL(ready=true)` 로
  ///   바뀐다. 그런데 화면은 검토 직후 "지급정보를 갱신하면 이체할 수 있어요"
  ///   라고 안내해 놓고 정작 그 버튼을 띄우지 못했다. 버튼 조건이 옛 판정을
  ///   보고 있었기 때문이다.
  ///
  ///   급여 목록은 건드리지 않는다 — 이 mutation 은 attendance 를 쓰지 않는다.
  ///   전체 스피너도 띄우지 않는다. 기존 행은 그대로 둔다.
  int _readinessSeq = 0;
  Future<void> _reloadReadiness() async {
    if (!mounted) return;
    final uids = _visibleWorkerUids;
    if (uids.isEmpty) return;
    if (widget.showAllOutstanding) {
      // [PAYROLL-ALL-UNTRANSFERRED] 이 모드는 근로자별 최신 요청 규칙을 쓴다.
      final s = _issueReadiness(uids);
      final r = await _fetchReadinessAll(uids);
      if (!mounted) return;
      setState(() => _applyReadinessScoped(s, uids, r));
      return;
    }
    // 겹쳐 들어온 갱신 중 오래된 응답이 최신 판정을 덮지 않게 한다 — 그 순번은
    //   [_loadPayrollReadiness] 안에서 매긴다(바깥에서 한 번 더 올리면 안쪽 결과가 늘 버려진다).
    await _loadPayrollReadiness(uids);
  }

  /// [PII-DOC-R1.6.1] 이 근로자들의 **현재** 지급 준비 상태.
  ///
  ///   급여 기록은 확정 당시만 안다. 근로자가 그 뒤 계좌를 고쳤는지는
  ///   여기서만 알 수 있고, 그것을 알아야 "지급정보 갱신"을 실행 가능한
  ///   버튼으로 보여줄지 판단할 수 있다.
  /// [R8-P2.1] 늦게 도착한 옛 조회가 최신 판정을 덮지 않게 한다 — 부를 때마다 순번을 매기고
  ///   마지막 순번의 답만 반영한다(월 이동·통장사본 검토 뒤 재조회가 겹쳐도).
  Future<void> _loadPayrollReadiness(Set<String> uids) async {
    if (uids.isEmpty) return;
    // [R8-P1A] 이름 조회와 나란히 돈다. 여기서 던지면 옆의 결과까지 같이
    //   버려지므로, 예기치 못한 실패도 이 안에서 "모름"으로 끝낸다.
    //   (loadBatch 자체는 이미 실패를 삼켜 failed 배치를 돌려준다)
    // 예전에는 근로자 전부를 한 번에 넘겼고, loadBatch 가 take(200) 으로
    //   조용히 잘랐다(서버도 한 요청 200명 초과를 거절한다). 201번째부터는 판정도 '모름'도 없어
    //   판정 없는 카드가 '이체처리'를 달았다. 전체 미이체 경로와 같은 분할 조회를 쓴다 —
    //   200명씩 나눠 묻고 근로자 id 로 합치며, 답에 없는 사람·실패한 배치는 '모름'으로 둔다.
    //   월 이동으로 겹친 조회는 마지막 것만 반영한다.
    final seq = ++_readinessSeq;
    final r = await _fetchReadinessAll(uids);
    if (!mounted) return;
    if (seq != _readinessSeq) return;
    setState(() {
      _readiness
        ..clear()
        ..addAll(r.byUid);
      // 조회하지 못한 사람을 "확인 필요"로 바꾸지 않는다 — 모른다고 둔다.
      _readinessUnknown = r.unknown;
    });
  }

  // ── [PAYROLL-ALL-UNTRANSFERRED] 전체 미이체 모드의 지급 준비 ─────────────────
  //
  //   이 모드에서 지급 준비를 쓰는 경로는 둘이다(전 기간 조회, 통장사본 검토 뒤 재조회).
  //   예전처럼 받은 목록으로 통째로 갈아끼우면 늦게 온 쪽이 이긴다 — 그 쪽이 묻지
  //   않은 근로자는 판정이 사라지고, 판정이 없는 카드는 '이체처리' 버튼을 단다.
  //   그래서 **근로자마다** 마지막으로 보낸 요청의 답만 반영하고, 묻지 않은 근로자는
  //   건드리지 않는다.

  /// 근로자 → 그 근로자를 물은 가장 최근 요청 번호.
  final Map<String, int> _readinessIssued = {};

  int _issueReadiness(Set<String> uids) {
    final seq = ++_readinessSeq;
    for (final u in uids) {
      _readinessIssued[u] = seq;
    }
    return seq;
  }

  /// 200명 단위로 나눠 함께 묻는다(서버 한도 200 — 예전에는 201번째부터 묻지
  ///   않았다). 답에 없는 근로자는 "모름"이다 — 지급 가능으로 두지 않는다.
  Future<({Map<String, PayrollReadinessInfo> byUid, Set<String> unknown})>
      _fetchReadinessAll(Set<String> uids) async {
    final list = uids.toList();
    final chunks = <List<String>>[
      for (var i = 0; i < list.length; i += 200)
        list.sublist(i, i + 200 > list.length ? list.length : i + 200),
    ];
    final batches = await Future.wait(chunks.map((c) async {
      try {
        return await PayrollReadinessService.loadBatch(
            businessId: widget.businessId, workerUids: c);
      } catch (e) {
        debugPrint('❌ 지급 준비 배치 로드 실패: $e');
        return PayrollReadinessBatch.failed;
      }
    }));
    final byUid = <String, PayrollReadinessInfo>{};
    final unknown = <String>{};
    for (var i = 0; i < chunks.length; i++) {
      final b = batches[i];
      if (b.loadFailed) {
        unknown.addAll(chunks[i]);
        continue;
      }
      final failed = b.failedUids.toSet();
      for (final u in chunks[i]) {
        final info = b.byUid[u];
        if (failed.contains(u) || info == null) {
          unknown.add(u);
        } else {
          byUid[u] = info;
        }
      }
    }
    return (byUid: byUid, unknown: unknown);
  }

  /// setState 안에서 부른다. 더 새 요청이 물은 근로자는 건너뛴다.
  void _applyReadinessScoped(int seq, Set<String> uids,
      ({Map<String, PayrollReadinessInfo> byUid, Set<String> unknown}) r) {
    final unknown = {..._readinessUnknown};
    for (final u in uids) {
      if (_readinessIssued[u] != seq) continue;
      final info = r.byUid[u];
      if (info != null && !r.unknown.contains(u)) {
        _readiness[u] = info;
        unknown.remove(u);
      } else {
        _readiness.remove(u);
        unknown.add(u);
      }
    }
    _readinessUnknown = unknown;
  }

  /// 이 근로자의 급여들이 스냅샷 갱신만 하면 이체 가능한 상태인가.
  ///
  ///   판정이 READY가 아니면 관리자가 할 수 있는 일이 없다 — 버튼을
  ///   주지 않는다(§7·§16).
  bool _needsSnapshotRefresh(List<AttendanceModel> recs) {
    if (recs.isEmpty) return false;
    final uid = recs.first.userId;
    if (_readinessUnknown.contains(uid)) return false;
    final info = _readiness[uid];
    if (info == null || !info.ready) return false;
    return recs.any(info.snapshotNeedsRefresh);
  }

  /// 갱신 CTA를 못 쓰는 경우 대신 보여줄 상태 문구. 없으면 null.
  ///
  ///   [PII-DOC-R1.6.1A] 권한자가 원본을 보고 풀 수 있는 상태는 여기서
  ///   빠진다 — 그쪽은 문구가 아니라 실행 가능한 CTA를 받는다.
  String? _payrollWaitLabel(List<AttendanceModel> recs) {
    if (recs.isEmpty) return null;
    final uid = recs.first.userId;
    if (_readinessUnknown.contains(uid)) return '지급 준비 상태 조회 실패';
    final info = _readiness[uid];
    if (info == null || info.ready) return null;
    if (_needsManualReview(recs)) return null;
    return switch (info.actor) {
      // 상태 문구 호칭 = '근무자'(화면 안내 · 분기 그대로).
      PayrollActor.worker => '근무자 보완 대기',
      PayrollActor.workerOrReview => '통장사본 확인 필요',
      _ => null,
    };
  }

  /// 권한자가 원본을 보고 판단할 수 있는가.
  ///
  ///   자동 판정이 못 읽었거나 사람 검토가 낡은 경우다. 이 화면에
  ///   들어온 이상 canManageWage는 이미 확인됐다(진입 게이트).
  bool _needsManualReview(List<AttendanceModel> recs) {
    if (recs.isEmpty) return false;
    if (recs.every((r) => r.wageStatus == AttendanceModel.wageTransferred)) {
      return false; // [§20] 이미 보낸 돈은 다시 열지 않는다
    }
    final uid = recs.first.userId;
    if (_readinessUnknown.contains(uid)) return false;
    final info = _readiness[uid];
    return info != null && !info.ready && info.needsManualReview;
  }

  /// [DOC-P2] 지금 지급해야 할 건 — 통장사본을 열 이유가 되는 행.
  ///
  ///   예전에는 `wageStatus == confirmed` 중 첫 건을 집었다. 노쇼·결근으로
  ///   0원 마감된 건도 confirmed 이므로, 보낼 돈이 없는 행이 목적으로
  ///   지목될 수 있었다. 서버가 쓰는 판정과 같은 식으로 고른다.
  AttendanceModel? _payablePurposeRow(List<AttendanceModel> recs) {
    for (final r in recs) {
      if (r.isPayableForTransfer) return r;
    }
    return null;
  }

  void _toggleBatchMode() {
    setState(() {
      _batchMode = !_batchMode;
      if (!_batchMode) _selectedIds.clear();
    });
  }

  // ══════════════════════════════════════════════════════════
  // UI
  // ══════════════════════════════════════════════════════════

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // [CROSS-DOMAIN-R5.1F.3] 진입 gate 한 번이 아니라 머무는 동안에도 본다.
    //   denied(확인된 거부)일 때만 잠근다 — unknown/error는 화면을 빼앗지 않고,
    //   금전 mutation CTA 쪽이 fail-closed로 막는다.
    final wageAccess = AdminPermissions.fromUserProvider(context.watch<UserProvider>()).check(Perm.manageWage, widget.businessId); // [R6 J25·J23]
    return AppPageScaffold(
      title: '급여 지급 현황',
      actions: [
        IconButton(
          icon: const Icon(Icons.refresh_rounded),
          onPressed: () {
            _load();
            if (widget.showAllOutstanding) _loadAllOutstanding();
          },
          color: AppColors.textSecondary,
        ),
        IconButton(
          icon: const Icon(Icons.home_outlined),
          onPressed: () => NavigationHelper.goHome(context),
          color: AppColors.textSecondary,
        ),
        NotificationBadge(
          child: IconButton(
            icon: const Icon(Icons.notifications_outlined),
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const NotificationScreen()),
            ),
            color: AppColors.textSecondary,
          ),
        ),
      ],
      body: wageAccess == PermissionCheck.denied
          // [CROSS-DOMAIN-R5.1F.3] 권한 회수/멤버십 상실 — "0건"이 아니다.
          ? const AppEmptyState(
              icon: Icons.lock_outline,
              title: '접근 권한이 없습니다',
              subtitle: '급여 관리 권한이 있는 관리자에게 문의하세요.',
            )
          // 전체 미이체 모드는 월 목록을 그리지 않는다(아래 _buildAllOutstandingView 가 자기 로딩을
          //   그린다) — 월 조회(급여 2종 + 계좌)가 끝날 때까지 화면 전체를 스피너로 막지 않는다.
          : (_isLoading && !widget.showAllOutstanding)
          ? const LoadingWidget(message: '급여 현황 불러오는 중...')
          // [§14·§22·§30] 실패는 "없음"과 다른 화면이다. 금액을 보여주지
          //   않고, 다시 시도할 길을 준다. 자동 폴링은 두지 않는다.
          : _loadError != null
          ? AppEmptyState(
              icon: Icons.cloud_off_outlined,
              iconColor: AppColors.grey500,
              title: _loadError!,
              subtitle: '다시 시도해 주세요',
              action: TextButton.icon(
                onPressed: _retryFailedReads,
                icon: const Icon(Icons.refresh, size: 18),
                label: const Text('다시 시도'),
              ),
            )
          // 처리 뒤 갱신 중에는 목록을 그대로 두고 누르기만 막는다(스크롤 위치·필터·탭 유지).
          : AbsorbPointer(
              absorbing: _refreshingAfterMutation,
              child: Column(children: [
              // [P12] 처리(이체·정산·변경요청·스냅샷) 중 — 화면 위 얇은 진행 표시. 버튼은 위에서 함께 잠긴다.
              if (_isTransferring) const LinearProgressIndicator(minHeight: 2),
              if (!_isTransferring && _refreshingAfterMutation)
                const LinearProgressIndicator(
                    key: ValueKey('payroll-refresh-after-mutation'), minHeight: 2),
              // ── 검색바
              AppSearchBar(controller: _searchCtrl, hintText: '근무자 이름으로 검색'),
              // ── 탭바
              // showAllOutstanding=true: task-focused 전체 미이체 모드.
              // 일반 월별 TabBar(미이체 badge = 현재 월 scope)를 숨겨 scope 혼란 제거.
              // showAllOutstanding=false: 기존 TabBar + TabBarView 완전 유지.
              if (!widget.showAllOutstanding)
                Container(
                  color: AppColors.surface,
                  // [UI-INTEGRATION.33] 탭 4개 + 네 자리 건수('미이체 8,230')는 392·2.0 에서 잘렸다 —
                  //   한 줄에 안 들어가면 가로 스크롤로(글자는 줄이지 않는다).
                  child: TabBar(
                    controller: _tabCtrl,
                    isScrollable: !TextLayout.tabsFit(
                        context, MediaQuery.sizeOf(context).width, 4, perTab: 92),
                    tabAlignment: TextLayout.tabsFit(
                            context, MediaQuery.sizeOf(context).width, 4, perTab: 92)
                        ? null
                        : TabAlignment.start,
                    labelColor: theme.primaryColor,
                    unselectedLabelColor: AppColors.grey500,
                    indicatorColor: theme.primaryColor,
                    indicatorWeight: 2.5,
                    dividerColor: AppColors.grey100,
                    labelPadding: const EdgeInsets.symmetric(horizontal: 14),
                    labelStyle: ResponsiveHelper.smallStyle(context, fontWeight: FontWeight.w600),
                    unselectedLabelStyle: ResponsiveHelper.smallStyle(context),
                    tabs: [
                      Tab(child: AppTabLabel(
                          label: '미이체',
                          count: _pendingBadgeCount,   // H1: 캐시
                          badgeColor: AppColors.brand,
                          urgent: _pendingIsUrgent)),   // H1: 캐시
                      Tab(child: AppTabLabel(label: '이체현황')),
                      // [R8-P1B] 아직 못 받았으면 배지를 그리지 않는다.
                      //   count: null 은 배지 자체를 숨긴다 — 0건이라고
                      //   말하지 않는 것과 말하는 것은 다르다.
                      Tab(child: AppTabLabel(
                          label: '변경요청',
                          count: _changeRequestsLoaded
                              ? _changeRequests.length : null,
                          badgeColor: AppColors.brand)),
                      Tab(child: AppTabLabel(
                          label: '중간정산',
                          count: _settlementsLoaded
                              ? _settlementRequests.length : null,
                          badgeColor: AppColors.grey500)),
                    ],
                  ),
                ),
              Expanded(
                child: widget.showAllOutstanding
                    ? _buildAllOutstandingView()
                    : TabBarView(
                        controller: _tabCtrl,
                        children: [
                          _buildPendingTransferTab(),
                          _buildTransferTab(),
                          _buildChangeRequestTab(),
                          _buildSettlementTab(),
                        ],
                      ),
              ),
            ])),
    );
  }

}
