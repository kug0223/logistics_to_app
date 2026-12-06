// 고정근무자 관리 다이얼로그 — 장기 공고 확정자 명단 · 계약 연장/종료 · 일정 요청 · 계약해지 요청.
//   역할별 part: date_mode(날짜 모드 머리 띠·요청 줄) · cards(명단·카드·띠 위젯) · requests(근무자별 요청 · 사유 창).

import 'dart:math' show min;
import 'package:cloud_firestore/cloud_firestore.dart' show FieldValue;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../../models/core/application_model.dart';
import '../../../models/core/business_model.dart';
import '../../../models/core/notification_model.dart';
import '../../../models/core/schedule_change_request_model.dart';
import '../../../models/core/user_model.dart';
import '../../../models/core/work_detail_data.dart';
import '../../../services/contract_service.dart';
import '../../../services/firestore_service.dart';
import '../../../providers/user_provider.dart';
import '../../../permissions/admin_permissions.dart';
import '../../../utils/toast_helper.dart';
import '../../../utils/request_relation_error.dart';
import '../../../utils/responsive_helper.dart';
import '../../../utils/format_helper.dart';
import '../../../utils/renewal_decision_state.dart';
import '../../../utils/renewal_effective_date.dart';
import '../../../utils/resign_auto_approval.dart';
import '../../../utils/dialog_helper.dart';
import '../../../utils/loading_state_mixin.dart';
import '../../../utils/text_layout.dart';
import '../../../widgets/common/loading_widget.dart';
import '../../../widgets/dialogs/contract_template_selector_dialog.dart';
import '../../../widgets/dialogs/worker_detail_dialog.dart';
import '../../../theme/app_colors.dart';
import '../../../time/time.dart';
import '../../../widgets/work_type_icon.dart';
import '../../../widgets/dialogs/styled_dialog.dart';
import '../../../widgets/pickers/date_picker_bottom_sheet.dart';
import '../../../widgets/app_select_field.dart';
import '../../../widgets/common/app_search_bar.dart';
import '../../../widgets/common/app_empty_state.dart';
import '../../../widgets/common/adaptive_action_row.dart';
import '../../contract/contract_sign_screen.dart';
import '../../../utils/server_reject_codes.dart';
import '../../../business_scope/admin_business_context.dart';

part 'fixed_worker_management_date_mode.dart';
part 'fixed_worker_management_cards.dart';
part 'fixed_worker_management_requests.dart';

/// 근무자의 특정 날짜 근무 상태
enum _WorkerDayStatus {
  normalWork,        // 정상 출근 예정 (정규 요일, 예외 없음)
  leaveApproved,     // 휴무 승인됨
  leavePending,      // 휴무/미출근 대기중
  extraWorkApproved, // 추가근무 승인됨 (비정규 요일)
  extraWorkPending,  // 추가근무 대기중
  notWorkingDay,     // 해당일 근무 없음 (정규 아님 + 예외도 없음)
  notInPeriod,       // 계약 기간 외
}

/// 고정근무자 관리 다이얼로그
/// 일정변경 요청 영역의 네 상태.
///
/// 권한 없음 / 불러오기 실패 / 데이터(0건 포함)를 구분한다.
/// 셋을 빈 목록 하나로 합치면 화면이 서로 다른 사실을 같은 말로 하게 된다.
/// (로딩은 화면 전체 `_isLoading`이 이미 담당한다 — 여기에 겹쳐 두지 않는다.)
enum _ScheduleReqState { notPermitted, error, loaded }

class FixedWorkerManagementDialog extends StatefulWidget {
  final List<String>? businessIds;  // 여러 사업장 (캘린더에서 호출 시)
  final List<BusinessModel>? businesses;
  final String? initialBusinessId;  // 초기 선택 사업장
  final VoidCallback onChanged;
  final DateTime? focusDate;        // 날짜 모드 (캘린더에서 날짜 선택 후 열 때)
  // 특정 근무자 uid → 로드 후 해당 근무자로 자동 검색 포커스
  final String? initialWorkerUid;
  // applicationId 우선 포커스 — uid보다 정확. 동명이인·uid매칭 실패 방지.
  final String? initialApplicationId;

  const FixedWorkerManagementDialog({
    super.key,
    this.businessIds,
    this.businesses,
    this.initialBusinessId,
    required this.onChanged,
    this.focusDate,
    this.initialWorkerUid,
    this.initialApplicationId,
  });

  @override
  State<FixedWorkerManagementDialog> createState() => _FixedWorkerManagementDialogState();
}

class _FixedWorkerManagementDialogState extends State<FixedWorkerManagementDialog>
    with LoadingStateMixin {
  final FirestoreService _firestoreService = FirestoreService();

  // 고정근무자 목록 (사용자 정보 포함)
  List<_FixedWorkerItem> _fixedWorkers = [];

  /// 가장 최근 조회가 실패했는가 — 읽지 못한 것을 빈 목록으로 말하지 않는다.
  bool _loadFailed = false;

  /// 조회 세대 — 응답은 요청한 사업장과 이 번호가 지금도 최신일 때만 화면에 반영한다
  ///   (늦게 온 옛 성공 · 옛 실패 · 옛 로딩 해제가 새 화면을 덮지 않게).
  int _loadGen = 0;

  /// 마지막으로 성공해 앉은 명단의 사업장 — 같은 사업장의 다시 읽기(처리 뒤)는 명단을 지우지 않는다.
  String? _rowsBizId;

  /// 이번 읽기는 보이는 명단을 유지한다 — 로딩 화면 대신 얇은 진행 표시 + 누르기 잠금.
  ///   행동 버튼은 예전처럼 `isLoading` 으로 잠긴다(읽는 동안 처리 전 명단으로 쓰기 0).
  bool _keepRowsWhileLoading = false;

  /// 이전 명단을 보여 주는 채 같은 사업장 재조회가 실패했다 — 다시 불러오기 성공까지 상태변경 행동 · 일괄처리 · 상세 진입을 막는다(버튼 null + 기존 비활성 짝 · 시트 행 · 열린 창은 실행 진입과 첫 writer 직전 재확인).
  bool get _showingStale => _loadFailed && _fixedWorkers.isNotEmpty;

  /// 첫 진입 대상(initialApplicationId · initialWorkerUid)의 자동 검색은 한 번만 — 수동 사업장 전환 · 다시 시도 뒤에는 다시 넣지 않는다.
  bool _initialFocusDone = false;

  /// 원본 지원서 id → 그것을 연장해 만들어진 신규 지원서.
  ///
  /// 연장으로 만들어진 계약의 **실제** 기간을 읽기 위한 것이다 —
  /// 다시 계산하지 않는다.
  Map<String, ApplicationModel> _renewedApps = const {};

  /// 근로자의 응답을 기다리는 원본 지원서.
  ///
  ///   관리자는 이미 제안을 보냈다 — 이 건들은 "결정 필요"가 아니라
  ///   "응답 대기"다. Waiting ≠ Manager Action Required.
  Set<String> _waitingProposalOldAppIds = const {};
  
  // 사업장 선택
  String? _selectedBusinessId;
  Map<String, String> _businessNameMap = {};
  /// [R6 J14] 사업장 이름을 읽지 못한 칸의 말(통계 화면 BusinessOption.unknownName 과 같은 말).
  static const String _kBusinessNameUnknown = '이름 확인 불가 사업장';
  List<String> _businessIds = [];
  bool _showBusinessSelector = false;

  // 날짜 모드 (focusDate != null 일 때)
  List<ScheduleChangeRequestModel> _pendingRequestsForDate = [];

  /// 일정변경 요청 영역의 상태 — 네 가지를 섞지 않는다.
  ///
  /// 이 영역은 근로자 관리 권한이 있어야 보고 처리할 수 있다. 그런데 이 화면은
  /// 계약 맥락에서도 열린다. 권한이 없을 때 서버 거절을 받아 빈 목록으로
  /// 바꾸면 `요청 없음`이 되어, 볼 수 없는 것과 없는 것이 같은 화면이 된다.
  /// 권한이 없으면 **호출하지 않는다**.
  _ScheduleReqState _scheduleReqState = _ScheduleReqState.notPermitted;
  bool get _isDateMode => widget.focusDate != null;

  // 승인/거절 중복 클릭 방지
  bool _isProcessing = false;

  // 검색
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';

  List<_FixedWorkerItem> get _filteredFixedWorkers {
    if (_searchQuery.isEmpty) return _fixedWorkers;
    final q = _searchQuery.toLowerCase();
    return _fixedWorkers.where((item) {
      final name = (item.user?.name ?? '').toLowerCase();
      return name.contains(q);
    }).toList();
  }

  /// 경고 배너·일괄 연장이 대상으로 삼는 사람들.
  ///
  ///   예전에는 `diff >= 0` 이라 종료일이 지난 사람이 여기서 빠졌다.
  ///   일괄 연장 버튼은 그대로 있는데 정작 가장 늦은 사람이 대상에서
  ///   빠져 있었다. 이제 홈·계약 확인 필요 화면과 같은 판정식을 쓴다.
  List<_FixedWorkerItem> get _expiringWorkers {
    final today = FormatHelper.toKstDate(AppClock.now());
    return _fixedWorkers
        .where((item) => needsManagerRenewalAction(
            item.application, today, _waitingProposalOldAppIds))
        .toList();
  }

  @override
  void initState() {
    super.initState();
    _initBusinessData();
    _searchController.addListener(() {
      setState(() => _searchQuery = _searchController.text.trim());
    });
  }

  @override
  void dispose() {
    _releasePermsWatch?.call();
    _searchController.dispose();
    super.dispose();
  }

  // 보고 있는 사업장 하나만, 열려 있는 동안만 구독한다.
  String? _watchedBizId;
  VoidCallback? _releasePermsWatch;

  /// 이 다이얼로그는 selected 사업장이 아니라
  ///   **보고 있는** 사업장(`_selectedBusinessId`)의 일을 한다. 서버 guard도
  ///   그 사업장 기준이므로 클라이언트도 같은 단위로 판정한다.
  ///   `can()`(선택 사업장)을 쓰면 A의 권한으로 B의 action이 열린다.
  /// [R6 J20] 이 창이 고른 사업장에서 [perm] 이 **검증된 허용**인가 — 구독 오류·읽기 실패·사장 목록 밖은 열지 않는다.
  bool _canForThisBiz(Perm perm) =>
      AdminPermissions.of(context, listen: false).check(perm, _selectedBusinessId) == PermissionCheck.allowed;

  void _watchPermsFor(String? bizId) {
    if (_watchedBizId == bizId) return;
    _releasePermsWatch?.call();
    _releasePermsWatch = null;
    _watchedBizId = bizId;
    if (bizId == null || !mounted) return;
    _releasePermsWatch =
        context.read<UserProvider>().watchBusinessPermissions(bizId);
  }

  /// 사업장 선택을 바꾼다 — 사업장에 묶인 이 창의 표시자료를 함께 비운다(드롭다운에서 부른다).
  void _selectBusiness(String value) {
    setState(() {
      _selectedBusinessId = value;
      // 사업장에 묶인 표시자료는 선택을 바꾸는 순간 비운다 — 새 사업장 조회가 끝나기 전이나
      //   실패한 뒤에 이전 사업장의 명단 · 통계 · 행동이 남지 않게(이 창의 표시자료만 · 원자료는 그대로).
      _fixedWorkers = [];
      _loadFailed = false;
      _renewedApps = const {};
      _waitingProposalOldAppIds = const {};
      _pendingRequestsForDate = const [];
      _scheduleReqState = _ScheduleReqState.notPermitted;
      // 검색어도 이 사업장 명단에 대한 것이다 — 비우고, 첫 진입 대상 자동 검색은 다시 넣지 않는다.
      _initialFocusDone = true;
    });
  }

  /// 사업장 데이터 초기화
  Future<void> _initBusinessData() async {
    if (widget.businessIds != null && widget.businessIds!.isNotEmpty) {
      // 여러 사업장 모드 (캘린더에서 호출)
      _businessIds = widget.businessIds!;
      _selectedBusinessId = widget.initialBusinessId ?? _businessIds.first;
      // [R6 J11 · K5] 호출부가 정한 사업장(initialBusinessId)을 저장값이 덮지 않는다.
      //   정하지 않고 열었을 때만 계정별 공용 focus(A1 · 읽기 끝난 뒤 지금 계정·범위 확인)를 쓴다.
      if (_businessIds.length > 1 && widget.initialBusinessId == null) {
        final saved = await AdminBusinessContext.maybeOf(context)?.settledFocusIn(_businessIds);
        if (saved != null) _selectedBusinessId = saved;
      }
      // 사업장 2개 이상일 때만 드롭다운 표시 (지원명단·당일명단과 동일 기준)
      _showBusinessSelector = _businessIds.length > 1;
      if (widget.businesses != null) {
        _businessNameMap = {for (final b in widget.businesses!) b.id: b.name};
      } else {
        await _loadBusinessNames();
      }
    } else if (widget.initialBusinessId != null) {
      // 단일 사업장 모드 (기존 호출) — 드롭다운 없음, 저장값 무시
      _businessIds = [widget.initialBusinessId!];
      _selectedBusinessId = widget.initialBusinessId;
      _showBusinessSelector = false;
      if (widget.businesses != null) {
        _businessNameMap = {for (final b in widget.businesses!) b.id: b.name};
      } else {
        await _loadBusinessNames();
      }
    }

    _loadFixedWorkers();
  }

  /// 사업장명 조회
  Future<void> _loadBusinessNames() async {
    try {
      final nameMap = await _firestoreService.getBusinessNames(_businessIds);
      if (mounted) {
        setState(() {
          _businessNameMap = nameMap;
        });
      }
    } catch (e) { // err-ok: J14 선택 필드(사업장 이름)만 '이름 확인 불가 사업장' — 명단·선택은 그대로(id 노출 0)
      debugPrint('❌ 사업장명 조회 실패: $e');
      if (mounted) {
        setState(() {
          _businessNameMap = {
            for (final id in _businessIds) id: _businessNameMap[id] ?? _kBusinessNameUnknown,
          };
        });
      }
    }
  }

  /// 고정근무자 로드
  /// 로딩 표시 · 로그 · 토스트 · 로딩 해제를 이 창에서 직접 한다(순서는 이전 runWithLoading 과 같다 · 공용 mixin 은 그대로).
  ///   요청한 사업장과 조회 세대가 지금도 최신일 때만 실패 표시 · 토스트 · 로딩 해제를 한다 —
  ///   사업장을 바꾼 뒤 늦게 끝난 옛 조회는 로그만 남기고 화면을 건드리지 않는다.
  ///   이 읽기의 실패 토스트는 띄우지 않는다 — 본문(첫 조회 실패 안내 · 이전 명단 앞 안내)이 다시 시도와 함께 계속 말한다.
  Future<void> _loadFixedWorkers() async {
    final gen = ++_loadGen;
    final businessId = _selectedBusinessId;
    bool isCurrent() =>
        mounted && gen == _loadGen && businessId == _selectedBusinessId;
    _keepRowsWhileLoading =
        _rowsBizId != null && _rowsBizId == businessId && !_loadFailed;
    setLoading(true);
    try {
      await _readFixedWorkers(businessId, isCurrent);
    } catch (e) {
      debugPrint('❌ 고정근무자 로드: $e');
      if (isCurrent()) _loadFailed = true;
    } finally {
      if (isCurrent()) {
        _keepRowsWhileLoading = false;
        setLoading(false);
      }
    }
  }

  Future<void> _readFixedWorkers(
      String? businessId, bool Function() isCurrent) async {
    // 사업장이 정해지는 길목 — 구독 대상을 여기서 맞춘다.
    _watchPermsFor(businessId);
    if (businessId == null) return;

    // 독립적인 3개 Future 동시 시작 — 순차 await 제거
    final appsFuture = _firestoreService.getApplicationsByBusinessId(businessId);
    final workTypesFuture = _firestoreService.getBusinessWorkTypes(businessId);
    // 이 사업장에 대한 현재 권한으로 판단한다.
    //   권한이 없으면 호출 자체를 하지 않는다 — 거절을 받아 빈 목록으로
    //   바꾸면 `요청 없음`과 구분되지 않는다.
    final canSeeScheduleReq = (AdminPermissions.fromUserProvider(context
        .read<UserProvider>()).check(Perm.manageWorkers, businessId) == PermissionCheck.allowed);
    final scheduleRequestsFuture = (_isDateMode && canSeeScheduleReq)
        ? _firestoreService.getScheduleChangeRequestsForDate(
            date: widget.focusDate!,
            businessIds: [businessId],
          )
        : null;

    // 갱신 제안 조회(②)는 지원서(①)의 결과를 쓰지 않는다 — 함께 출발시킨다
    //   (예전엔 사업장 지원서 전체(≤50쪽 직렬)가 끝난 뒤에야 출발했다). 실패 의미는 그대로(던진다).
    final proposalsFuture = _firestoreService.getPendingRenewalProposals(businessId);
    // 함께 출발시켜 나중에 await 하는 future — 앞의 await 중 먼저 실패해도 '처리되지 않은
    //   오류'(Crashlytics fatal)로 새지 않게 한다. await 하는 곳은 그대로 같은 오류를 받는다.
    proposalsFuture.ignore();
    workTypesFuture.ignore();
    scheduleRequestsFuture?.ignore();

    final allApps = await appsFuture;

    // 근로자의 응답을 기다리는 건.
    //   읽지 못한 것을 "제안 없음"으로 말하면 관리자가 같은 제안을
    //   또 보내게 된다 — 실패하면 던진다.
    final waitingProposals =
        (await proposalsFuture)
            .where((p) => p.isActionableAt(AppClock.now()))
            .map((p) => p.oldApplicationId)
            .toSet();

      // 기본 필터: 장기 확정자 중 **종료가 발효된** 사람만 제외
      //
      //   퇴사·해지가 승인됐다는 것과 그 사람이 지금 없다는 것은 다르다.
      //   효력일 D 까지는 출근하고 좌석을 차지하고 근태 의무가 있는
      //   현재 근무자다 — 관리자가 D 전에 명단에서 찾지 못하면 그 기간의
      //   근태·급여·연락을 아무도 처리할 수 없다.
      //   날짜 모드에서는 보고 있는 그 날짜 기준으로 판정한다.
      final allFiltered = allApps.where((app) {
        if (!(app.status == AppStatus.confirmed || app.status == AppStatus.contractPending)) return false;
        if (!app.isLongTermApplication) return false;
        final exitAsOf = _isDateMode ? widget.focusDate! : AppClock.now();
        if (app.isExitEffectiveOn(exitAsOf)) return false;

        // EXTEND(연장된 구 계약):
        // - 일반 목록: 항상 제외 (신규 계약이 대체)
        // - 날짜 모드: focusDate가 구 계약 기간 내이면 포함
        if (app.renewalDecision == AppStatus.renewalExtend) {
          if (!_isDateMode) return false;
          final focus = widget.focusDate!;
          final start = app.desiredStartDate ?? app.workDate;
          final end = app.actualResignDate ?? app.workEndDate;
          final focusOnly = DateTime.utc(focus.year, focus.month, focus.day);
          final startOnly = FormatHelper.toKstDate(start);
          if (focusOnly.isBefore(startOnly)) return false;
          if (end != null) {
            final endOnly = FormatHelper.toKstDate(end);
            if (focusOnly.isAfter(endOnly)) return false;
          }
          return true;
        }
        return true;
      }).toList();

      // 날짜 모드: 구 계약(EXTEND)이 오늘을 커버하는 uid는 신규 계약 숨김 (중복 방지)
      final Set<String> uidsWithActiveLegacy = _isDateMode
          ? allFiltered
              .where((app) => app.renewalDecision == AppStatus.renewalExtend)
              .map((app) => app.uid)
              .toSet()
          : {};

      final filtered = allFiltered.where((app) {
        if (uidsWithActiveLegacy.contains(app.uid) &&
            app.renewalDecision != AppStatus.renewalExtend) {
          return false;
        }
        return true;
      }).toList();

      // ✅ 1. 업무유형 정보 (appsFuture와 병렬로 이미 실행 중)
      final businessWorkTypes = await workTypesFuture;
      final workTypeMap = { for (var w in businessWorkTypes) w.name: w };

      // ✅ 2. 중복 제거된 UID 목록
      final uniqueUids = filtered.map((app) => app.uid).toSet().toList();

      // ✅ 3. 사용자 정보 일괄 조회 (캐시 포함)
      // 고정 근무자 운영 목록 — 이름·나이·성별만 쓴다.
      final userMap = await _firestoreService.getUsersBatch(
        uniqueUids, businessId: businessId,
        purpose: FirestoreService.purposeWorkerDirectory);
      
      // ✅ 4. 결과 매핑 (추가 조회 없음)
      final results = filtered.map((app) {
        final matched = workTypeMap[app.selectedWorkType];
        
        return _FixedWorkerItem(
          application: app, 
          user: userMap[app.uid],
          workTypeIcon: matched?.icon,
          workTypeColor: matched?.color,
          workTypeBackgroundColor: matched?.backgroundColor,
        );
      }).toList();

      // 최신 확정순 정렬 (confirmedAt null-safe)
      results.sort((a, b) => (b.application.confirmedAt ?? b.application.appliedAt)
          .compareTo(a.application.confirmedAt ?? a.application.appliedAt));

      // 날짜 모드: 해당 날짜의 대기 요청 로드 (appsFuture와 병렬로 이미 실행 중)
      // 먼저 지역 값으로 받는다 — 화면 자료에는 아래 귀속 확인 뒤에만 넣는다.
      List<ScheduleChangeRequestModel>? pendingForDate;
      var scheduleReadFailed = false;
      if (scheduleRequestsFuture != null) {
        try {
          pendingForDate = await scheduleRequestsFuture;
        } catch (e) {
          // 불러오기 실패는 `요청 없음`이 아니다.
          debugPrint('⚠️ [고정근무] 일정변경 요청 조회 실패: $e');
          scheduleReadFailed = true;
        }
      }

      // 응답 귀속 — 닫혔거나, 사업장을 바꿨거나, 더 새 조회가 시작됐으면 이 응답은 버린다.
      if (!isCurrent()) return;
      if (scheduleRequestsFuture == null) {
        // 권한 없음(또는 날짜 모드 아님) — 호출하지 않았다.
        _pendingRequestsForDate = const [];
        _scheduleReqState = _ScheduleReqState.notPermitted;
      } else if (scheduleReadFailed || pendingForDate == null) {
        _pendingRequestsForDate = const [];
        _scheduleReqState = _ScheduleReqState.error;
      } else {
        _pendingRequestsForDate = pendingForDate;
        _scheduleReqState = _ScheduleReqState.loaded;
      }
      setState(() {
        _fixedWorkers = results;
        _loadFailed = false;
        _rowsBizId = businessId; // 이 사업장의 정상 명단이 앉았다
        //   "다음 계약" 배너가 기간을 **다시 계산**하고 있었다. 만료 뒤
        //   연장은 시작일이 오늘이라 그 계산이 틀린 날짜를 말한다.
        //   추측하지 않고 실제로 만들어진 지원서를 읽는다.
        _renewedApps = {
          for (final a in allApps)
            if (a.renewedFromApplicationId != null)
              a.renewedFromApplicationId!: a,
        };
        _waitingProposalOldAppIds = waitingProposals;
      });

      // applicationId 우선 포커스 → uid fallback
      // applicationId가 있으면 정확한 매칭, 동명이인 문제 없음
      if (results.isNotEmpty && mounted && !_initialFocusDone) {
        _FixedWorkerItem? focusTarget;
        if (widget.initialApplicationId != null) {
          // applicationId 우선 — notification 등에서 직접 전달 시
          final matches = results.where(
            (item) => item.application.id == widget.initialApplicationId,
          ).toList();
          if (matches.isNotEmpty) focusTarget = matches.first;
        }
        if (focusTarget == null && widget.initialWorkerUid != null) {
          // uid fallback — 기존 호출자 호환
          final matches = results.where(
            (item) => item.application.uid == widget.initialWorkerUid,
          ).toList();
          if (matches.isNotEmpty) focusTarget = matches.first;
        }
        if (focusTarget != null) {
          final name = focusTarget.user?.name ?? '';
          if (name.isNotEmpty) {
            _searchController.text = name;
            // TextEditingController.text setter는 addListener 콜백을 트리거하지 않음.
            // _filteredFixedWorkers가 _searchQuery를 기준으로 필터링하므로 setState로 동기화 필수.
            setState(() => _searchQuery = name);
            _initialFocusDone = true;
          }
        }
      }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // [R6 J20] 권한 네 상태 구독 — 값은 같고 신선도만 바뀌어도(허용 → 확인 실패) 버튼을 다시 판정한다.
    AdminPermissions.of(context);
    // 큰 글자(배율 1.3 초과 — 같은 창 조회 실패 배치 DU537 · 지원자 창 DU517 과 같은 기준)에서는 목록 위 내용이 목록 칸을 거의 다
    //   차지해 카드가 극소 띠로만 보였다(320×640 · 2.0). 명단이 있으면 그 내용을 목록과 한 스크롤로 둔다 — 제목 · 닫기(머리) · 하단 닫기는 고정 그대로.
    final bigList = MediaQuery.textScalerOf(context).scale(1) > 1.3 &&
        (!isLoading || _keepRowsWhileLoading) &&
        _fixedWorkers.isNotEmpty;

    return AppModalShell(
      children: [
        // 헤더
        _buildHeader(context, theme),

        // 목록 위 내용 — 큰 글자 명단이면 아래 목록 스크롤의 첫 칸으로 간다.
        if (!bigList) ..._buildTopArea(context),

        // 처리 뒤 다시 읽는 중 — 명단은 그대로, 얇은 진행 표시.
        if (isLoading && _keepRowsWhileLoading)
          const LinearProgressIndicator(key: ValueKey('fixed-worker-refresh-after-mutation'), minHeight: 2),
        // 목록
        Expanded(
          // 큰 글자 명단 = 목록 위 내용 + 목록 한 스크롤. 그 밖(기본 글자 · 로딩 · 조회 실패 · 빈 상태)은 이전 그대로.
          child: AbsorbPointer(
            absorbing: isLoading && _keepRowsWhileLoading,
            child: bigList
              ? _scrollWithTop(_buildTopArea(context), _buildWorkerList(context))
              : isLoading && !_keepRowsWhileLoading
              ? const LoadingWidget(message: '고정근무자 로딩 중...')
              : _fixedWorkers.isEmpty
                  // 읽지 못한 것과 없는 것은 다르다 — 빈 상태 문구는 조회에 성공한 0명에만 쓴다.
                  ? (_loadFailed ? _buildLoadErrorState(context) : _buildEmptyState(context))
                  : _buildWorkerList(context),
          ),
        ),

        // 하단 버튼
        _buildBottomBar(context),
      ],
    );
  }

  // ============================================================
  // 📅 날짜 모드 전용 위젯 & 헬퍼
  // ============================================================

  /// 대기 요청 승인 처리
  Future<void> _approvePendingRequest(
      ScheduleChangeRequestModel request) async {
    // 스케줄 변경 요청 승인 권한 확인
    if (!_canForThisBiz(Perm.manageWorkers)) {
      ToastHelper.showWarning('인력 관리 권한이 없습니다.');
      return;
    }
    if (_isProcessing || _showingStale) return;
    setState(() => _isProcessing = true);
    try {
      final ok = await _firestoreService.approveScheduleChangeRequest(
        requestId: request.id,
      );
      if (ok && mounted) {
        ToastHelper.showSuccess('요청을 승인했습니다');
        widget.onChanged();
        _loadFixedWorkers();
      }
    } catch (e) {
      debugPrint('❌ 요청 승인 오류: $e');
      // 요청-지원서 불일치 보류 안내 · [12-06 감사2 F4] 그 밖은 공용 안내 + 상태가 바뀌었으면 다시 읽기
      final held = requestHeldMessageOf(e);
      if (mounted) {
        held != null ? ToastHelper.showWarning(held) : ToastHelper.showError(requestActionErrorMessage(e, action: '요청 승인'));
        if (requestActionNeedsReload(e)) _loadFixedWorkers();
      }
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  /// 대기 요청 거절 처리
  Future<void> _rejectPendingRequest(
      ScheduleChangeRequestModel request) async {
    // _approvePendingRequest와 대칭 — 거절도 canManageWorkers 필요
    if (!_canForThisBiz(Perm.manageWorkers)) {
      ToastHelper.showWarning('인력 관리 권한이 없습니다.');
      return;
    }
    if (_isProcessing || _showingStale) return;
    setState(() => _isProcessing = true);
    try {
      final ok = await _firestoreService.rejectScheduleChangeRequest(
        requestId: request.id,
      );
      if (ok && mounted) {
        ToastHelper.showSuccess('요청을 거절했습니다');
        widget.onChanged();
        _loadFixedWorkers();
      }
    } catch (e) {
      debugPrint('❌ 요청 거절 오류: $e');
      final held = requestHeldMessageOf(e);
      if (mounted) {
        held != null ? ToastHelper.showWarning(held) : ToastHelper.showError(requestActionErrorMessage(e, action: '요청 거절'));
        if (requestActionNeedsReload(e)) _loadFixedWorkers();
      }
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  // ============================================================
  // 📊 통계 바
  // ============================================================

  /// 통계 바
  Widget _buildStatsBar(BuildContext context) {
    if (_isDateMode) return const SizedBox.shrink();

    //   계약이 끝났는데 아무도 결정하지 않은 사람을 `정상`으로 세고 있었다.
    //   자동 연장이 종료일마다 결정을 대신 내려 주던 동안에는 이런 상태가
    //   오래 남지 않았는데, 그것을 걷어낸 뒤로는([AUTO-RENEW-POLICY])
    //   남는다. 만료된 사람은 **현재 근무자가 아니다** — 다만 처리해야 할
    //   일이다. 목록에서 빼지는 않는다(빼면 연장 진입점이 사라진다).
    final today = FormatHelper.toKstDate(AppClock.now());
    bool isExpiredUndecided(_FixedWorkerItem w) =>
        renewalDecisionStateOf(w.application, today) ==
        RenewalDecisionState.expired;

    final expiredDecisionCount = _fixedWorkers.where(isExpiredUndecided).length;

    // 기간이 끝난 관계는 `근무중`이 아니다.
    //
    //   이 집계는 `resignStatus == null && !expired` 만 봤다. 그래서
    //   9/22 에 종료된 TERMINATE 근무자가 9/27 에도 `정상 1` 로 잡혔다 —
    //   관리자는 사람이 없는데 한 명이 일하고 있다고 읽는다.
    //
    //   판정식은 공고 좌석과 같은 `occupiesSeatOn` 하나다. 이력은 그대로
    //   두고 현재 인원에서만 뺀다.
    final now = AppClock.now();
    bool isEnded(_FixedWorkerItem w) => !w.application.occupiesSeatOn(now);

    final activeCount = _fixedWorkers
        .where((w) =>
            w.application.resignStatus == null &&
            !isExpiredUndecided(w) &&
            !isEnded(w))
        .length;
    final endedCount = _fixedWorkers.where(isEnded).length;
    final pendingResignCount = _fixedWorkers.where((w) => w.application.resignStatus == AppStatus.pending).length;
    final terminationPendingCount = _fixedWorkers.where((w) => w.application.terminationStatus == AppStatus.pending).length;

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 16),
        vertical: ResponsiveHelper.spacing(context, 12),
      ),
      decoration: BoxDecoration(
        color: AppColors.grey50,
        border: Border(bottom: BorderSide(color: AppColors.border)),
      ),
      // 칩이 한 줄에 다 안 들어가면 칩 단위로 다음 줄에 둔다(이전 Row 는 오른쪽으로 넘쳤다). 줄 폭은 이전처럼 창 가득 · 칩 간격 같음.
      width: double.infinity,
      child: Wrap(
        spacing: ResponsiveHelper.spacing(context, 8),
        runSpacing: ResponsiveHelper.spacing(context, 8),
        children: [
          _buildStatChip(context, '전체', _fixedWorkers.length, AppColors.textPrimary),
          // `정상`은 지금 일하고 있는 사람 수다.
          //   `근무중`이 그 뜻을 더 바로 말한다 — 같은 화면의 `계약 종료`와
          //   같은 축(현재 관계 상태)으로 읽힌다.
          _buildStatChip(context, '근무중', activeCount, AppColors.textPrimary),
          // 끝난 관계도 세어 둔다. 현재 목록에서 빠지더라도 이 공고에
          //   누가 있었는지 찾을 수 있어야 한다.
          if (endedCount > 0) ...[
            _buildStatChip(context, '계약 종료', endedCount, AppColors.textPrimary),
          ],
          if (expiredDecisionCount > 0) ...[
            _buildStatChip(
                context, '계약 확인', expiredDecisionCount, AppColors.errorDark),
          ],
          if (pendingResignCount > 0) ...[
            _buildStatChip(context, '퇴사대기', pendingResignCount, AppColors.warningDark),
          ],
          if (terminationPendingCount > 0) ...[
            _buildStatChip(context, '해지대기', terminationPendingCount, AppColors.errorDark),
          ],
        ],
      ),
    );
  }

  /// 단일 연장 실행 (setLoading 미포함 — 일괄 처리에서 호출)
  ///
  ///   시작일을 `workEndDate + 1일` 로 고정하고 있었다. 이미 만료된
  ///   근무자가 일괄 연장에 섞여 들어오면 그 하나가 과거 날짜로
  ///   시작하는 계약이 된다 — 개별 연장과 같은 결함이 batch 에도
  ///   있었다. 이제 같은 정책 helper 에서 기간을 받는다.
  Future<bool> _executeExtend(ApplicationModel app) async {
    if (app.workEndDate == null) return false;
    try {
      final period =
          defaultRenewalPeriod(app, FormatHelper.toKstDate(AppClock.now()));
      // 일괄 연장도 **제안**이다.
      //   한 사람이 수락했다고 다른 사람까지 약속이 생기지 않는다.
      await _firestoreService.createRenewalProposal(
        oldApplicationId: app.id,
        effectiveStart: period.start,
        effectiveEnd: period.end,
      );
      return true;
    } catch (e) {
      debugPrint('❌ 계약 연장 실패 (${app.uid}): $e');
      return false;
    }
  }

  /// 계약 연장은 canManageContract 액션 —
  /// callableCreateRenewalProposal이 서버에서 동일 권한을 강제한다.
  /// BUSINESS_ADMIN은 UserProvider.can()이 항상 true.
  bool _canManageContract() =>
      _canForThisBiz(Perm.manageContract);

  /// 만료 임박자 일괄 연장
  Future<void> _batchExtendExpiringWorkers() async {
    if (_showingStale) return;
    // 계약 일괄 연장 권한 확인
    if (!_canForThisBiz(Perm.manageWorkers)) {
      ToastHelper.showWarning('인력 관리 권한이 없습니다.');
      return;
    }
    // 개별 연장과 동일 기준 — 서버 거부 전 사전 차단
    if (!_canManageContract()) {
      ToastHelper.showWarning(
          '계약 연장 권한이 없습니다.\n계약 관리 권한이 있는 관리자에게 요청해주세요.');
      return;
    }
    final expiring = _expiringWorkers;
    if (expiring.isEmpty) return;
    // [12-06 감사2 C5] 제안은 서명이 끝난 근무자에게만(서명 대기도 결정 대상) — 서버가 거절할 사람은 빼고 몇 명 빠졌는지 말한다.
    final excludedCount = expiring.length - (expiring..removeWhere((i) => renewalOfferBlockReason(i.application) != null)).length;
    if (expiring.isEmpty) return ToastHelper.showWarning('지금 연장을 제안할 수 있는 근무자가 없어요 · 계약서 서명이 끝난 뒤 제안할 수 있어요');

    //   "동일 기간"이라고만 말하면 안 된다. 이미 만료된 근무자는 오늘부터
    //   시작하고 아직 만료 전인 근무자는 종료일 다음 날부터 시작한다.
    //   사람마다 시작일이 다르다는 사실을 숨기지 않는다.
    final todayKstForBatch = FormatHelper.toKstDate(AppClock.now());
    final lateCount = expiring
        .where((item) => isLateRenewal(item.application, todayKstForBatch))
        .length;
    final confirm = await DialogHelper.showConfirm(
      context,
      title: '계약 일괄 연장',
      message: '${expiring.length}명의 계약을 기존 계약기간만큼 연장합니다.\n\n'
          '${lateCount > 0 ? '· 기간이 이미 종료된 $lateCount명은 오늘부터 시작합니다.\n'
              '· 나머지는 기존 종료일 다음 날부터 시작합니다.\n\n' : ''}'
          '${excludedCount > 0 ? '· 계약서 서명 전 등 지금 제안할 수 없는 $excludedCount명은 제외합니다.\n\n' : ''}'
          '각 근무자에게 연장 알림이 발송됩니다.\n'
          '(계약서는 각 근무자 카드에서 개별 작성 가능)',
      confirmText: '일괄 연장',
      // 연장 = 일반 진행 → 버튼 brand(기본값). 의미색은 머리 아이콘(success)에만.
      icon: Icons.autorenew,
      iconColor: AppColors.success,
    );
    if (confirm != true || !mounted || _showingStale) return;

    setLoading(true);
    int successCount = 0;
    try {
      const batchSize = 5;
      for (var i = 0; i < expiring.length; i += batchSize) {
        final batch = expiring.sublist(i, min(i + batchSize, expiring.length));
        final results = await Future.wait(batch.map((item) => _executeExtend(item.application)));
        successCount += results.where((r) => r).length;
      }
    } finally {
      // mounted 체크 — 배치 처리 도중 다이얼로그 닫힘 시 setState 크래시 방지
      if (mounted) setLoading(false);
    }
    if (!mounted) return;
    if (successCount == expiring.length) {
      ToastHelper.showSuccess('$successCount명 계약 연장 완료');
    } else {
      ToastHelper.showError(
        '${expiring.length - successCount}명 연장 실패 ($successCount명 성공)',
      );
    }
    _loadFixedWorkers();
    widget.onChanged();
  }

  /// 관리자는 이미 제안을 보냈다.
  ///
  ///   할 일이 아니라 **상태**다. 정보로만 말한다.
  Widget _buildWaitingProposalBanner(BuildContext context) {
    // 낱말 사이에서만 줄을 바꾼다(W 마지막 '다' 홀로 줄 · 세 보기 낱말 안 끊김) — 읽는 이름은 원문. 글 · 크기 · 문장 · 말줄임 그대로.
    const label = '연장 응답 대기 — 근무자가 제안을 확인하고 있습니다';
    return Container(
      margin: EdgeInsets.only(bottom: ResponsiveHelper.spacing(context, 10)),
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 10),
        vertical: ResponsiveHelper.spacing(context, 6),
      ),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.hourglass_empty,
              size: ResponsiveHelper.iconSize(context, 13),
              color: AppColors.grey600),
          SizedBox(width: ResponsiveHelper.spacing(context, 5)),
          Flexible(
            child: Text(TextLayout.keepWords(label),
                semanticsLabel: label,
                style: ResponsiveHelper.tinyStyle(context,
                    color: AppColors.textPrimary)),
          ),
        ],
      ),
    );
  }

  /// 계약 갱신 결정 완료 배너 (연장됨 / 종료 예정)
  Widget _buildRenewalDecisionBanner(BuildContext context, ApplicationModel app) {
    final isExtend = app.renewalDecision == AppStatus.renewalExtend;
    final color = isExtend ? AppColors.textPrimary : AppColors.textSecondary;
    final bgColor = isExtend ? AppColors.surface : AppColors.grey100;
    final icon = isExtend ? Icons.autorenew : Icons.stop_circle_outlined;

    //   여기는 다음 계약 기간을 `workEndDate + 1일` 부터 다시 계산했다.
    //   만료 뒤 연장은 시작일이 오늘이므로 그 계산은 **없는 기간**을
    //   말한다. 실제로 만들어진 지원서를 읽고, 못 읽으면 날짜를 말하지
    //   않는다 — 틀린 날짜보다 없는 날짜가 낫다.
    String label;
    final renewed = _renewedApps[app.id];
    if (isExtend && renewed != null) {
      final s = renewed.desiredStartDate ?? renewed.workDate;
      final e = renewed.workEndDate;
      label = e != null
          // 계약 기간은 KST 달력이다 — UTC 기기에서
          //   `9/9~9/22` 가 `9/8~9/21` 로 보였다(실기기 제보와 일치).
          ? '다음 계약 ${FormatHelper.formatDateShort(s)} ~ ${FormatHelper.formatDateShort(e)}'
          : '다음 계약 ${FormatHelper.formatDateShort(s)}~';
    } else if (isExtend) {
      label = '다음 계약 연장됨';
    } else {
      // `종료 예정`은 아직 오지 않은 일이다.
      //   D 가 지났으면 이미 끝난 관계이므로 그렇게 말한다.
      //   결정(TERMINATE)과 효력(D+1)을 구분한다 — 결정만으로 종료라고
      //   말하지 않고, 시간이 지났다는 이유로 결정을 추측하지도 않는다.
      label = app.occupiesSeatOn(AppClock.now()) ? '계약 종료 예정' : '계약 종료';
    }

    return Container(
      margin: EdgeInsets.only(bottom: ResponsiveHelper.spacing(context, 8)),
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 10),
        vertical: ResponsiveHelper.spacing(context, 6),
      ),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: ResponsiveHelper.iconSize(context, 13), color: AppColors.grey600),
          SizedBox(width: ResponsiveHelper.spacing(context, 5)),
          Text(
            label,
            style: ResponsiveHelper.tinyStyle(context, color: color)
                .copyWith(fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }

  Future<void> _showRenewalDecisionDialog(
    ApplicationModel app,
    UserModel? user, {
    required bool extend,
  }) async {
    if (app.workEndDate == null || _showingStale) return;
    if (extend) {
      // 연장만 계약 권한 액션 — 종료(canManageWorkers)는 그대로 허용.
      // 확인 다이얼로그를 띄우기 전에 차단해 불필요한 진행을 막는다.
      if (!_canManageContract()) {
        ToastHelper.showWarning(
            '계약 연장 권한이 없습니다.\n계약 관리 권한이 있는 관리자에게 요청해주세요.');
        return;
      }
      // [12-06 감사2 C5] 서버가 거절할 제안(서명 대기·퇴사/해지 승인 등)은 보내지 않고 이유를 말한다.
      if (renewalOfferBlockReason(app) case final blocked?) return ToastHelper.showWarning(blocked);
      // 기존 계약 기간과 동일한 개월수를 승계한다 — 기간 정책은 그대로다.
      //
      //   시작일만 달라진다. 만료 전이면 D+1(아직 미래)로 기존 흐름
      //   그대로, 만료 뒤라면 관리자가 시작일을 **명시적으로** 고른다.
      final todayKst = FormatHelper.toKstDate(AppClock.now());
      var period = defaultRenewalPeriod(app, todayKst);

      if (period.isLate) {
        final picked = await _pickLateRenewalStart(app, todayKst, period);
        if (picked == null || !mounted) return;
        period = picked;
      }

      final newStart = period.start;
      final newEnd = period.end;
      // 이 버튼은 **제안**을 보낸다.
      //   근로자가 수락해야 새 계약 절차가 시작된다. 그때까지 좌석도
      //   근무 일정도 생기지 않는다.
      final days = (app.workDays ?? const <String>[]).join(' · ');
      final wageText =
          FormatHelper.formatWageWithType(app.wage, app.wageType ?? 'hourly');
      final confirmMessage = [
        '${user?.nameWithPersonNo ?? ''}님에게 계약 연장을 제안합니다.',
        if (period.isLate) '기존 계약기간이 종료되었습니다.',
        '',
        '새 계약 기간  ${FormatHelper.formatDateShort(newStart)} ~ '
            '${FormatHelper.formatDateShort(newEnd)} (${period.months}개월)',
        '업무          ${app.selectedWorkType}',
        if (days.isNotEmpty) '근무요일      $days',
        '근무시간      ${app.startTime} ~ ${app.endTime}',
        '임금          $wageText',
        '',
        '근무자가 연장 제안을 수락하면 새 계약 절차가 시작됩니다.',
      ].join('\n');

      final confirm = await DialogHelper.showConfirm(
        context,
        title: '계약 연장 제안',
        message: confirmMessage,
        confirmText: '연장 제안 보내기',
        // 제안 보내기 = 일반 진행 → 버튼 brand(기본값). 의미색은 머리 아이콘에만.
        icon: Icons.autorenew,
        iconColor: AppColors.success,
      );
      if (confirm != true || !mounted) return;

      await _sendRenewalProposal(app, newStart, newEnd);
    } else {
      // 종료: 확인 후 처리
      final confirm = await DialogHelper.showConfirm(
        context,
        title: '계약 종료',
        message: '${user?.nameWithPersonNo ?? ''}님의 계약을 ${FormatHelper.formatDateShort(app.workEndDate!)}에 종료하시겠습니까?\n근무자에게 종료 통보 알림이 발송됩니다.',
        confirmText: '종료',
        confirmColor: AppColors.error,
        icon: Icons.stop_circle_outlined,
        iconColor: AppColors.error,
      );
      if (confirm != true || !mounted) return;

      await _processTermination(app, user);
    }
  }

  /// 만료 뒤 연장에서 새 계약 시작일을 고른다.
  ///
  ///   기본값은 KST 오늘. 오늘·미래만 고를 수 있고 과거는 고를 수 없다.
  ///   과거를 막는 것은 법적 판단이 아니라, V1 에 과거 근무·근태·임금을
  ///   되짚는 기능이 없기 때문이다.
  Future<RenewalPeriod?> _pickLateRenewalStart(
    ApplicationModel app,
    DateTime todayKst,
    RenewalPeriod current,
  ) async {
    final minStart = earliestRenewalStart(app, todayKst);
    final picked = await DatePickerBottomSheet.show(
      context: context,
      initialDate: current.start,
      title: '새 계약 시작일',
      subtitle: '기존 계약기간이 종료되었습니다.\n'
          '계약 시작일부터 새로운 근무 일정이 적용됩니다.',
      minDate: minStart,
      maxDate: minStart.add(const Duration(days: 365)),
      enabledDayPredicate: (date) =>
          !FormatHelper.toKstDate(date).isBefore(minStart),
    );
    if (picked == null) return null;
    return renewalPeriodFrom(app, picked, isLate: true);
  }

  /// 연장 **제안**을 보낸다.
  ///
  ///   예전에는 여기서 새 계약(CONTRACT_PENDING)을 바로 만들고 계약서
  ///   작성 화면까지 열었다. 근로자는 아직 아무 말도 하지 않았는데
  ///   좌석과 출근 의무가 생겼다.
  ///
  ///   이제 보내는 것은 제안 하나뿐이다. 계약서는 근로자가 수락한 뒤
  ///   기존 계약 파이프라인에서 만든다 — 그 흐름은 바꾸지 않았다.
  Future<void> _sendRenewalProposal(
    ApplicationModel app,
    DateTime effectiveStart,
    DateTime effectiveEnd,
  ) async {
    if (!_canForThisBiz(Perm.manageWorkers)) {
      ToastHelper.showWarning('인력 관리 권한이 없습니다.');
      return;
    }
    if (!_canManageContract()) {
      ToastHelper.showWarning(
          '계약 연장 권한이 없습니다.\n계약 관리 권한이 있는 관리자에게 요청해주세요.');
      return;
    }
    if (!mounted || isLoading || _showingStale) return;
    setLoading(true);
    try {
      await _firestoreService.createRenewalProposal(
        oldApplicationId: app.id,
        effectiveStart: effectiveStart,
        effectiveEnd: effectiveEnd,
      );
      if (!mounted) return;
      ToastHelper.showSuccess('연장 제안을 보냈습니다. 근무자의 응답을 기다립니다');
      _loadFixedWorkers();
      widget.onChanged();
    } catch (e) {
      debugPrint('❌ 연장 제안 실패: $e');
      if (!mounted) return; // [12-06 감사9 A9-07] 결과 모름 = 단정 0 + 다시 읽기
      ToastHelper.showError(adminActionFailureMessage(e, fallback: '연장 제안을 보내지 못했어요'));
      if (actionOutcomeUnknown(e)) _loadFixedWorkers();
    } finally {
      if (mounted) setLoading(false);
    }
  }

  Future<void> _processTermination(ApplicationModel app, UserModel? user) async {
    if (!mounted || isLoading || _showingStale) return;
    // async gap 이전에 미리 추출 — BuildContext across async gaps 오류 방지
    // 계약 해지 권한 확인
    if (!_canForThisBiz(Perm.manageWorkers)) {
      ToastHelper.showWarning('인력 관리 권한이 없습니다.');
      return;
    }
    final adminUID = context.read<UserProvider>().currentUser?.uid;
    setLoading(true);
    try {
      // 1. renewalDecision = 'TERMINATE'
      await _firestoreService.updateApplicationFields(
        app.id,
        {'renewalDecision': AppStatus.renewalTerminate},
      );

      // 2. 근무자에게 종료 통보 알림
      await _firestoreService.createNotification(
        NotificationModel.createContractTerminating(
          userId: app.uid,
          businessName: app.businessName,
          businessId: app.businessId,
          endDate: app.workEndDate!,
          applicationId: app.id,
        ),
      );

      // workEndDate가 오늘이거나 이미 지난 경우 즉시 CANCELED로 전환.
      // 미래 종료일인 경우 Cloud Functions D-0 처리에 위임(현재 설계 유지).
      // cancelConfirmedApplication 내부에서 _decrementTOConfirmed도 함께 처리됨.
      final endDate = app.workEndDate;
      // 즉시 취소가 실패한 사유 — 아래 성공 토스트가 서비스 사유를 덮지 않게 따로 받는다.
      ConfirmCancelResult? immediateCancel;
      if (endDate != null) {
        final today = AppClock.now();
        final endDateOnly = FormatHelper.toKstDate(endDate);
        final todayOnly = FormatHelper.toKstDate(today);
        if (!endDateOnly.isAfter(todayOnly)) {
          // 이미 만료됐거나 오늘이 종료일인 경우 — 즉시 CANCELED 처리
          // 반환값 체크 — false 반환 시(이미 취소됨·찾을 수 없음) 후속 처리 스킵
          final cancel = await _firestoreService.cancelConfirmedApplicationWithResult(
            app.id,
            canceledBy: adminUID,
            cancelReason: '계약 종료 (만료일 도달)',
          );
          immediateCancel = cancel;
          if (cancel.success) {
            // 만료일 당일 즉시 처리 시 terminationCompletionNotifiedAt 설정
            // Flutter에서 이미 "계약 종료 통보" 알림을 발송했으므로, Functions D-0 처리에서
            // 이 필드가 없으면 "계약 종료 완료" 알림을 이중 발송하는 버그 방지
            await _firestoreService.updateApplicationFields(
              app.id,
              {'terminationCompletionNotifiedAt': FieldValue.serverTimestamp()},
            );
          }
        }
        // 미래 종료일이면 Cloud Functions가 D-0에 자동 처리 — 별도 조치 불필요
      }

      if (mounted) {
        // 통보는 됐고 즉시 종료만 안 됐다 — 성공 한 줄로 덮지 않고 사유를 함께 말한다(토스트 1개).
        if (immediateCancel != null && !immediateCancel.success) {
          ToastHelper.showWarning('계약 종료는 통보했지만 바로 종료하지 못했어요 · ${immediateCancel.message}');
        } else {
          ToastHelper.showSuccess('계약 종료가 통보되었습니다');
        }
        _loadFixedWorkers();
        widget.onChanged();
      }
    } catch (e) {
      debugPrint('❌ 계약 종료 처리 실패: $e');
      if (mounted) ToastHelper.showError('계약 종료 처리에 실패했습니다');
    } finally {
      setLoading(false);
    }
  }

  // ============================================================
  // 📋 액션 메서드
  // ============================================================

  /// 근무자 액션 선택 바텀시트
  void _showWorkerActions(_FixedWorkerItem item) {
    final app = item.application;
    final user = item.user;
    // 동명이인이 있으면 이름만으로는 어느 근무자인지 알 수 없다.
    final name = user?.nameWithPersonNo ?? '이름 없음';

    DialogHelper.showSheet(
      context,
      isScrollControlled: true,
      builder: (context) {
        return Container(
          decoration: const BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
          ),
          child: SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(height: 12),
                Container(
                  width: 40, height: 4,
                  decoration: BoxDecoration(
                    color: AppColors.grey300,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                Flexible(
                  child: SingleChildScrollView(
                    child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      ResponsiveHelper.spacing(context, 16),
                      ResponsiveHelper.spacing(context, 12),
                      ResponsiveHelper.spacing(context, 16),
                      ResponsiveHelper.spacing(context, 16),
                    ),
                    child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // 헤더
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            name,
                            style: ResponsiveHelper.subtitleStyle(context).copyWith(
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          Text(
                            '${app.selectedWorkType} · ${_formatWorkDays(app.workDays)}',
                            style: ResponsiveHelper.smallStyle(context, color: AppColors.grey600),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),

                SizedBox(height: ResponsiveHelper.spacing(context, 20)),
                const Divider(height: 1, color: AppColors.border),
                SizedBox(height: ResponsiveHelper.spacing(context, 8)),

                // ── 상세 정보 (neutral row) ─────────────────────────────
                _buildActionItem(
                  context,
                  icon: Icons.person_outline,
                  title: '상세 정보 보기',
                  subtitle: '근무자의 상세 정보 확인',
                  color: AppColors.textSecondary,
                  onTap: () {
                    Navigator.pop(context);
                    WidgetsBinding.instance.addPostFrameCallback((_) => _showWorkerDetail(item));
                  },
                ),

                // ── 그룹: 근무 일정 ──────────────────────────────────────
                Padding(
                  padding: EdgeInsets.only(
                    top: ResponsiveHelper.spacing(context, 12),
                    bottom: ResponsiveHelper.spacing(context, 4),
                  ),
                  child: Text('근무 일정',
                    style: ResponsiveHelper.tinyStyle(context, color: AppColors.textSecondary)
                        .copyWith(fontWeight: FontWeight.w600, letterSpacing: 0.5),
                  ),
                ),
                const Divider(height: 1, color: AppColors.border),
                SizedBox(height: ResponsiveHelper.spacing(context, 4)),

                _buildActionItem(
                  context,
                  icon: Icons.add_circle_outline,
                  title: '추가근무 요청',
                  subtitle: '휴무일에 추가 근무 요청',
                  color: AppColors.textSecondary,
                  onTap: () {
                    Navigator.pop(context);
                    WidgetsBinding.instance.addPostFrameCallback((_) => _showExtraWorkRequestDialog(app));
                  },
                ),

                _buildActionItem(
                  context,
                  icon: Icons.remove_circle_outline,
                  title: '휴무 요청',
                  subtitle: '특정 날짜 근무 제외 요청',
                  color: AppColors.textSecondary,
                  onTap: () {
                    Navigator.pop(context);
                    WidgetsBinding.instance.addPostFrameCallback((_) => _showNoWorkRequestDialog(app));
                  },
                ),

                // ── 그룹: 계약 ───────────────────────────────────────────
                if (app.workEndDate != null &&
                    app.renewalDecision == null &&
                    !app.isTerminationApproved) ...[
                  Padding(
                    padding: EdgeInsets.only(
                      top: ResponsiveHelper.spacing(context, 12),
                      bottom: ResponsiveHelper.spacing(context, 4),
                    ),
                    child: Text('계약',
                      style: ResponsiveHelper.tinyStyle(context, color: AppColors.textSecondary)
                          .copyWith(fontWeight: FontWeight.w600, letterSpacing: 0.5),
                    ),
                  ),
                  const Divider(height: 1, color: AppColors.border),
                  SizedBox(height: ResponsiveHelper.spacing(context, 4)),

                  // 계약 연장 제안
                  // 버튼 이름이 하는 일과
                  //   같아야 한다 — 이것은 제안이고, 약속은 근무자가
                  //   수락할 때 성립한다.
                  _buildActionItem(
                    context,
                    icon: Icons.autorenew,
                    title: '계약 연장 제안',
                    subtitle: '근무자가 수락하면 새 계약 절차가 시작됩니다',
                    color: AppColors.textSecondary,
                    onTap: () {
                      Navigator.pop(context);
                      WidgetsBinding.instance.addPostFrameCallback((_) => _showRenewalDecisionDialog(app, user, extend: true));
                    },
                  ),

                  // 수락된 연장 계약의 계약서 작성 — 기존 파이프라인 그대로.
                  if (app.status == AppStatus.contractPending) // presentation-ok: 행동 메뉴 노출 조건(상태 표시 아님)
                    _buildActionItem(
                      context,
                      icon: Icons.draw_outlined,
                      title: '근로계약서 작성',
                      subtitle: '서명 후 근무자에게 발송됩니다',
                      color: AppColors.textSecondary,
                      onTap: () {
                        Navigator.pop(context);
                        WidgetsBinding.instance.addPostFrameCallback(
                            (_) => _createContractForRenewal(app, user));
                      },
                    ),

                  // 계약 만료 후 종료
                  // terminationStatus==PENDING 시 숨김 — 두 종료 경로 동시 진행 차단
                  if (app.terminationStatus != AppStatus.pending) // presentation-ok: 행동 메뉴 노출 조건(상태 표시 아님)
                    _buildActionItem(
                      context,
                      icon: Icons.stop_circle_outlined,
                      title: '계약 만료 후 종료',
                      subtitle: '현재 계약 종료일에 근무를 종료합니다.',
                      color: AppColors.grey700,
                      onTap: () {
                        Navigator.pop(context);
                        WidgetsBinding.instance.addPostFrameCallback((_) => _showRenewalDecisionDialog(app, user, extend: false));
                      },
                    ),
                ],

                // ── 그룹: 중도 해지 (destructive) ───────────────────────
                if (app.resignStatus != AppStatus.pending || app.terminationStatus == AppStatus.pending) ...[
                  Padding(
                    padding: EdgeInsets.only(
                      top: ResponsiveHelper.spacing(context, 12),
                      bottom: ResponsiveHelper.spacing(context, 4),
                    ),
                    child: Text('기타',
                      style: ResponsiveHelper.tinyStyle(context, color: AppColors.textSecondary)
                          .copyWith(fontWeight: FontWeight.w600, letterSpacing: 0.5),
                    ),
                  ),
                  const Divider(height: 1, color: AppColors.border),
                  SizedBox(height: ResponsiveHelper.spacing(context, 4)),

                  // 중도 계약 해지 요청 (퇴사·해지 요청 없을 때만)
                  if (app.resignStatus != AppStatus.pending && app.terminationStatus != AppStatus.pending) // presentation-ok: 행동 메뉴 노출 조건(상태 표시 아님)
                    _buildActionItem(
                      context,
                      icon: Icons.cancel_outlined,
                      title: '중도 계약 해지 요청',
                      subtitle: '계약 종료일 전 해지를 요청합니다. 근로자 응답이 없으면 3일 후 자동 처리됩니다.',
                      color: AppColors.errorDark,
                      onTap: () {
                        Navigator.pop(context);
                        WidgetsBinding.instance.addPostFrameCallback((_) => _showTerminationRequestDialog(item));
                      },
                    ),

                  // 해지 요청 취소 (요청 중일 때만)
                  if (app.terminationStatus == AppStatus.pending) // presentation-ok: 행동 메뉴 노출 조건(상태 표시 아님)
                    _buildActionItem(
                      context,
                      icon: Icons.undo,
                      title: '해지 요청 취소',
                      subtitle: '중도 계약 해지 요청을 철회합니다',
                      color: AppColors.grey600,
                      onTap: () {
                        Navigator.pop(context);
                        WidgetsBinding.instance.addPostFrameCallback((_) => _cancelTerminationRequest(app));
                      },
                    ),
                ],

                SizedBox(height: ResponsiveHelper.spacing(context, 8)),
              ],
            ),         // 내부 Column 끝
            ),         // Padding 끝
          ),           // SingleChildScrollView 끝
          ),           // Flexible 끝
          ],           // 외부 Column children 끝
        ),             // 외부 Column 끝
      ),               // SafeArea 끝
      );               // Container 끝
      },
    );
  }

  // ============================================================
  // 계약해지 요청 취소
  // ============================================================

  /// 해지 요청 취소
  Future<void> _cancelTerminationRequest(ApplicationModel app) async {
    if (_showingStale) return;
    // canManageWorkers guard — CF 호출 전 UX 오류 방지 (CF callableCancelTermination 내부 검증)
    if (!_canForThisBiz(Perm.manageWorkers)) {
      ToastHelper.showWarning('인력 관리 권한이 없습니다.');
      return;
    }
    final confirmed = await DialogHelper.showConfirm(
      context,
      title: '해지 요청 취소',
      message: '계약해지 요청을 취소하시겠습니까?',
      confirmText: '취소하기',
      // 해지 요청을 거두는 것(고용 유지) = 손실 아님 → 버튼·아이콘 brand(기본값). 이전 warning.
    );

    if (confirmed != true || !mounted || _showingStale) return;

    try {
      final success = await _firestoreService.cancelTerminationRequest(app.id);

      if (success && mounted) {
        ToastHelper.showSuccess('해지 요청이 취소되었습니다');
        widget.onChanged();
        _loadFixedWorkers();
      }
    } catch (e) {
      debugPrint('❌ 해지 요청 취소 실패: $e');
      if (mounted) {
        // [12-06 감사2 F4] 서버 사유·결과 모름을 구분해 말하고, 상태가 바뀌었으면 목록을 다시 읽는다.
        ToastHelper.showError(requestActionErrorMessage(e, action: '해지 요청 취소'));
        if (requestActionNeedsReload(e)) _loadFixedWorkers();
      }
    }
  }

  /// 추가 근무 요청 제출
  Future<void> _submitExtraWorkRequest(ApplicationModel app, DateTime date, String reason) async {
    final userProvider = context.read<UserProvider>();
    final adminUid = userProvider.currentUser?.uid;

    if (adminUid == null) {
      ToastHelper.showError('관리자 정보를 찾을 수 없습니다');
      return;
    }

    try {
      // 타 사업장 사용자 문서를 읽지 않고 지원서의 applicantName 을 쓴다.
      final workerName = (app.applicantName?.isNotEmpty == true)
          ? app.applicantName!
          : '이름 없음';

      final request = ScheduleChangeRequestModel(
        id: '',
        businessId: _selectedBusinessId!,
        applicationId: app.id,
        applicantUid: app.uid,
        applicantName: workerName,
        targetDate: DateTime.utc(date.year, date.month, date.day),
        requestType: RequestType.EXTRA_WORK,
        requestedBy: RequesterType.ADMIN,
        requestedByUid: adminUid,
        requestedAt: AppClock.now(),
        reason: reason.isEmpty ? null : reason,
        wageAmount: app.wage,
      );

      final requestId = await _firestoreService.createScheduleChangeRequest(request);

      if (!mounted) return;
      if (requestId != null) {
        ToastHelper.showSuccess('추가 근무 요청이 전송되었습니다');
        widget.onChanged();
        _loadFixedWorkers();
      } else {
        ToastHelper.showError('추가 근무 요청 실패');
      }
    } catch (e) {
      debugPrint('❌ 추가 근무 요청 오류: $e');
      if (mounted) ToastHelper.showError(actionErrorMessage(e, fallback: '추가 근무 요청 중 오류가 발생했습니다'));
    }
  }

  /// 미출근 요청 제출
  Future<void> _submitNoWorkRequest(ApplicationModel app, DateTime date, String reason) async {
    final userProvider = context.read<UserProvider>();
    final adminUid = userProvider.currentUser?.uid;

    if (adminUid == null) {
      ToastHelper.showError('관리자 정보를 찾을 수 없습니다');
      return;
    }

    try {
      // 타 사업장 사용자 문서를 읽지 않고 지원서의 applicantName 을 쓴다.
      final workerName = (app.applicantName?.isNotEmpty == true)
          ? app.applicantName!
          : '이름 없음';

      final request = ScheduleChangeRequestModel(
        id: '',
        businessId: _selectedBusinessId!,
        applicationId: app.id,
        applicantUid: app.uid,
        applicantName: workerName,
        targetDate: DateTime.utc(date.year, date.month, date.day),
        requestType: RequestType.NO_WORK,
        requestedBy: RequesterType.ADMIN,
        requestedByUid: adminUid,
        requestedAt: AppClock.now(),
        reason: reason.isEmpty ? null : reason,
        wageAmount: app.wage,
      );

      final requestId = await _firestoreService.createScheduleChangeRequest(request);

      if (!mounted) return;
      if (requestId != null) {
        ToastHelper.showSuccess('미출근 요청이 전송되었습니다');
        widget.onChanged();
        _loadFixedWorkers();
      } else {
        ToastHelper.showError('미출근 요청 실패');
      }
    } catch (e) {
      debugPrint('❌ 미출근 요청 오류: $e');
      if (mounted) ToastHelper.showError(actionErrorMessage(e, fallback: '미출근 요청 중 오류가 발생했습니다'));
    }
  }
}
