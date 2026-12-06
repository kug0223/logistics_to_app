// lib/widgets/dialogs/apply/apply_work_dialog.dart

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:table_calendar/table_calendar.dart';

import '../../../models/core/to_model.dart';
import '../../../models/core/work_detail_model.dart';
import '../../../models/core/application_model.dart';
import '../../../providers/user_provider.dart';
import '../../../services/firestore_service.dart';
import '../../../services/schedule_conflict_service.dart';
import '../../../services/tax_identity_service.dart';
import '../../../utils/responsive_helper.dart';
import '../../calendar/app_calendar.dart';
import '../../../utils/toast_helper.dart';
import '../../../api/alfit_api.dart' show ApiResult, ApiOk, ApiFailure;
import '../../../utils/format_helper.dart';
import '../../../utils/text_layout.dart';
import '../../../utils/dialog_helper.dart';
import '../../../theme/app_colors.dart';
import 'application_relation.dart';
import 'work_selection_card.dart';

import 'confirm_cancel_dialog.dart';
import 'apply_confirm_dialog.dart';
import '../../../models/core/business_model.dart' show AttendanceRules;
import '../../../utils/attendance_policy_disclosure.dart';
import 'apply_work_reads.dart';
import 'apply_work_submit.dart';
import '../../../utils/navigation_helper.dart';
import '../../../utils/network_checker.dart';
import '../../../screens/common/job_posting_screen.dart';
import '../../../screens/user/apply_prerequisites_screen.dart';
import '../../../services/tooltip_service.dart';
import '../../../services/analytics_service.dart';
import '../../../widgets/common/loading_widget.dart';
import '../../../widgets/common/first_line_icon.dart';
import '../styled_dialog.dart';
import '../../../time/time.dart';

part 'apply_work_dialog_content.dart';
part 'apply_work_dialog_calendar.dart';
part 'apply_work_dialog_actions.dart';

/// 지원 다이얼로그 결과
class ApplyDialogResult {
  final bool hasChanges;
  final int appliedCount;
  final int canceledCount;

  /// [R7-PAYROLL-POLICY.4C] 보는 동안 기준이 바뀌어 막힌 건이 있었는가.
  ///   호출자가 최신 기준을 다시 읽어 보여줘야 한다 — 자동 재지원은 없다.
  final bool policyChanged;

  const ApplyDialogResult({
    this.hasChanges = false,
    this.appliedCount = 0,
    this.canceledCount = 0,
    this.policyChanged = false,
  });
}

/// 통합 지원 다이얼로그
/// 
/// 모든 TO 타입(단일단기, 장기, 그룹단기)에서 사용 가능
class ApplyWorkDialog extends StatefulWidget {
  /// 메인 TO (단일/장기) 또는 그룹 마스터 TO
  final TOModel mainTO;
  
  /// 업무 상세 목록
  final List<WorkDetailModel> workDetails;
  
  /// 그룹 TO인 경우 날짜별 TO 맵
  final Map<DateTime, TOModel>? groupTOsByDate;
  
  /// 그룹 TO인 경우 날짜별 업무 상세 맵
  final Map<DateTime, List<WorkDetailModel>>? groupWorkDetailsByDate;

  /// 단일 슬롯 지원 시 슬롯 ID (flex TO)
  final String? slotId;

  /// 다중 슬롯 지원 시 날짜별 슬롯 ID 맵
  final Map<DateTime, String>? groupSlotIdsByDate;

  /// 사업장명
  final String businessName;

  /// 사전 로드된 내 전체 지원 목록 (없으면 다이얼로그 내에서 로드)
  final List<ApplicationModel>? myApplications;

  /// [R7-P2-2 A1 후속] 초기 로딩 세 읽기의 경계. production 은 null.
  final ApplyWorkReads? reads;

  /// [R7-P2-2 A1-U] 지원 호출 한 곳만 받는 주입점. production 은 null.
  final ApplyWorkSubmit? submit;

  const ApplyWorkDialog({
    super.key,
    required this.mainTO,
    required this.workDetails,
    this.groupTOsByDate,
    this.groupWorkDetailsByDate,
    this.slotId,
    this.groupSlotIdsByDate,
    required this.businessName,
    this.myApplications,
    this.reads,
    this.submit,
  });

  /// 다이얼로그 표시 (간편 호출)
  static Future<ApplyDialogResult?> show({
    required BuildContext context,
    required TOModel to,
    required List<WorkDetailModel> workDetails,
    Map<DateTime, TOModel>? groupTOsByDate,
    Map<DateTime, List<WorkDetailModel>>? groupWorkDetailsByDate,
    String? slotId,
    Map<DateTime, String>? groupSlotIdsByDate,
    required String businessName,
    List<ApplicationModel>? myApplications,
  }) {
    return DialogHelper.showSheet<ApplyDialogResult>(
      context,
      isScrollControlled: true,
      builder: (context) => ApplyWorkDialog(
        mainTO: to,
        workDetails: workDetails,
        groupTOsByDate: groupTOsByDate,
        groupWorkDetailsByDate: groupWorkDetailsByDate,
        slotId: slotId,
        groupSlotIdsByDate: groupSlotIdsByDate,
        businessName: businessName,
        myApplications: myApplications,
      ),
    );
  }

  @override
  State<ApplyWorkDialog> createState() => _ApplyWorkDialogState();
}

class _ApplyWorkDialogState extends State<ApplyWorkDialog> {
  // part 파일의 extension 이 setState 를 부를 수 있게 한다(동작 그대로 · protected 경고 회피).
  @override
  void setState(VoidCallback fn) => super.setState(fn);

  // ─── 포맷터 캐싱 (build 헬퍼마다 재생성 방지) ────────────────
  // [R1.2] 근무 날짜 표기는 FormatHelper(KST)를 쓴다 — intl DateFormat은 기기
  //   timezone으로 찍히므로 KST 자정 Timestamp가 UTC 기기에서 하루 전이 된다.
  //   _isoFmt는 화면 내부 매칭 키 전용(양쪽 모두 같은 기준이라 표시에 쓰이지 않음).
  static final _isoFmt  = DateFormat('yyyy-MM-dd');          // ISO 날짜 파싱용

  final FirestoreService _firestoreService = FirestoreService();
  final ScheduleConflictService _conflictService = ScheduleConflictService();
  late final ApplyWorkReads _reads = widget.reads ??
      ApplyWorkReads.of(_firestoreService, _conflictService);
  late final ApplyWorkSubmit _submit =
      widget.submit ?? ApplyWorkSubmit.of(_firestoreService);

  // ═══════════════════════════════════════════════════════════
  // 상태 변수
  // ═══════════════════════════════════════════════════════════
  
  bool _isLoading = true;
  bool _hasChanges = false;
  String? _currentUserId;
  int _userNoShowCount = 0;

  // 그룹 TO용 - 단일 날짜 선택 (캘린더)
  DateTime? _selectedDate;
  DateTime _focusedDay = AppClock.now();

  // 날짜별 지원 상태 캐시
  // key: DateTime, value: Map<workKey, ApplicationModel>
  final Map<DateTime, Map<String, ApplicationModel>> _applicationsByDate = {};

  /// 그 날짜/슬롯 범위의 **거르지 않은** 지원서.
  ///
  ///   `_applicationsByDate` 는 `workType_start_end` 를 키로 쓰는 **렌더 캐시**다.
  ///   그 키는 wdId 를 보지 않아서 같은 업무명·같은 시간의 서로 다른 wdId 가
  ///   한 칸에서 덮어쓰이고, INVITED 는 애초에 걸러져 "미지원" 으로 보였다
  ///   (지원 버튼이 뜨고 서버가 "이미 초대를 받은 근무입니다" 로 거부).
  ///
  ///   관계 판정은 공고 상세·확인 시트와 **같은** `ApplicationRelationResolver`
  ///   에 맡기고, 그 입력으로 이 원본 목록을 쓴다. 캐시는 장기공고의 다른
  ///   소비처(지원 구간 표시 등)가 계속 쓰므로 그대로 둔다.
  final Map<DateTime, List<ApplicationModel>> _scopedAppsByDate = {};

  // 충돌 정보 캐시: Map<날짜키, Map<workDetailId, ConflictInfo>>
  final Map<String, Map<String, ConflictInfo>> _conflictCache = {};
  
  // ✅ 장기공고용: 확정된 근무가 있는 날짜 Set
  Set<DateTime> _confirmedDatesInRange = {};
  Map<DateTime, ApplicationModel> _conflictInfoByDate = {};  // 날짜별 충돌 스케줄
  DateTime? _firstSelectableDate;  // 첫 선택 가능 날짜

  // 로딩 중인 업무 ID 목록
  final Set<String> _loadingWorkIds = {};

  // 지원 요청이 처리 중인지 여부 (중복 동시 지원 방지)
  bool _isSubmitting = false;

  // 내 확정 스케줄 (해당 날짜)
  List<ApplicationModel> _myConfirmedSchedules = [];

  // ✅ 이미 알림 표시한 날짜 (중복 표시 방지)
  final Set<DateTime> _shownAlertDates = {};

  // ✅ 출퇴근 기록이 있는 application ID (장기공고용)
  final Set<String> _hasAttendanceIds = {};
  /// [R6 J15] 출근 기록 확인 실패 — 기록 없음으로 접지 않는다. 이 id 의 확정취소는 보류(쓰기 0)하고 누르면 다시 확인한다.
  final Set<String> _attendanceCheckFailedIds = {};
  // ✅ 장기공고 희망 시작일
  DateTime? _desiredStartDate;
  // 장기공고 캘린더 달 이동 스냅백 방지 — onPageChanged에서 업데이트
  DateTime? _longTermFocusedDay;

  // ═══════════════════════════════════════════════════════════
  // Getter
  // ═══════════════════════════════════════════════════════════
  
  bool get _isGroupTO =>
      widget.groupTOsByDate != null && widget.groupTOsByDate!.isNotEmpty;

  bool get _isLongTerm => widget.mainTO.isLongTerm;

  /// preset 기간이면 desiredStartDate 기준으로 종료일 계산, 아니면 rangeEnd 사용
  DateTime get _effectiveEndDate {
    final to = widget.mainTO;
    if (to.hasPresetPeriod && _desiredStartDate != null) {
      return to.computeContractEndDate(_desiredStartDate!);
    }
    return to.endDate ?? to.date;
  }

  /// 캘린더 표시 범위 최대일 (preset이면 1년 후, 아니면 rangeEnd) — initState에서 1회 계산
  late final DateTime _calendarLastDay;
  
  // 🔥 이미 지원 완료 상태인지 체크
  bool get _hasActiveApplication {
    final dateKey = FormatHelper.toKstDate(widget.mainTO.date);
    final apps = _applicationsByDate[dateKey];
    if (apps == null) return false;
    return apps.values.any((app) => app.status == AppStatus.pending || AppStatus.confirmedStatuses.contains(app.status));
  }

  // 🔥 지원된 희망시작일 가져오기
  DateTime? get _appliedDesiredStartDate {
    final dateKey = FormatHelper.toKstDate(widget.mainTO.date);
    final apps = _applicationsByDate[dateKey];
    if (apps == null) return null;
    final activeApp = apps.values.cast<ApplicationModel?>().firstWhere(
      (app) => app?.status == AppStatus.pending || AppStatus.confirmedStatuses.contains(app?.status),
      orElse: () => null,
    );
    return activeApp?.desiredStartDate ?? activeApp?.workDate;
  }

  // ═══════════════════════════════════════════════════════════
  // 라이프사이클
  // ═══════════════════════════════════════════════════════════

  /// [impl_27b · L48 같은 꼴] 날짜별 지원 상태 새로고침 차례 — 같은 날짜의 두 새로고침 중 늦게 끝난 옛 것이 새 상태를 덮지 않게.
  final Map<DateTime, int> _refreshStatusGen = {};

  /// [R6 J14] 못 읽은 보조 정보(종류:날짜) — 비어 있지 않으면 본문 위에 '확인 불가 · 다시 시도' 띠를 보인다.
  ///   예전엔 실패를 빈 값으로 두어 '지원 없음 · 일정 없음 · 겹침 없음'처럼 보였다.
  final Set<String> _sideReadFailed = {};

  static String _sideKey(String kind, DateTime d) => '$kind:${d.year}-${d.month}-${d.day}';

  void _markSide(String kind, DateTime d, {required bool failed}) {
    final k = _sideKey(kind, d);
    if (failed ? _sideReadFailed.contains(k) : !_sideReadFailed.contains(k)) return;
    if (!mounted) return;
    setState(() => failed ? _sideReadFailed.add(k) : _sideReadFailed.remove(k));
  }

  /// 띠의 다시 시도 — 지금 보이는 날짜의 보조 읽기를 다시 한다(실패한 것은 다시 띠에 남는다).
  Future<void> _retrySideReads() async {
    setState(() => _sideReadFailed.clear());
    final d = _selectedDate ?? widget.mainTO.date;
    if (_isGroupTO) {
      await Future.wait(widget.groupTOsByDate!.keys.map(_loadDateApplications));
    } else {
      await _loadDateApplications(widget.mainTO.date);
    }
    await Future.wait([_loadMyConfirmedSchedules(d), _loadConflictsForDate(d)]);
    if (_isLongTerm) await _loadConfirmedDatesInRange();
  }

  Widget _buildSideReadNotice(BuildContext context) {
    return Container(
      width: double.infinity,
      color: AppColors.warningBg,
      padding: EdgeInsets.symmetric(
        horizontal: ResponsiveHelper.spacing(context, 16),
        vertical: ResponsiveHelper.spacing(context, 6),
      ),
      child: Row(
        children: [
          Icon(Icons.info_outline,
              color: AppColors.warningDark, size: ResponsiveHelper.iconSize(context, 18)),
          SizedBox(width: ResponsiveHelper.spacing(context, 8)),
          Expanded(
            child: Text(
              '내 지원·일정 정보를 확인하지 못했어요. 지원할 때 다시 확인해요.',
              style: ResponsiveHelper.smallStyle(context, color: AppColors.warningDark),
            ),
          ),
          TextButton(
            onPressed: _retrySideReads,
            child: Text('다시 시도', style: ResponsiveHelper.smallStyle(context)),
          ),
        ],
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    final to = widget.mainTO;
    // 신규 preset: workStartAvailableUntil / legacy preset: 1년 후 fallback / custom·flex: endDate(=rangeEnd)
    _calendarLastDay = to.hasPresetPeriod
        ? (to.workStartAvailableUntil ?? AppClock.now().add(const Duration(days: 365)))
        : to.endDate ?? to.date;
    // postFrameCallback: context 완전히 준비된 후 실행 (initState 내 직접 context 사용 방지)
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _initializeData();
    });
  }

  Future<void> _initializeData() async {
    final userProvider = context.read<UserProvider>();
    _currentUserId = userProvider.currentUser?.uid;
    _userNoShowCount = userProvider.currentUser?.recentNoShowCount ?? 0;

    if (_currentUserId == null) {
      ToastHelper.showError('로그인이 필요합니다');
      Navigator.pop(context);
      return;
    }
    // 지원 버튼에서 기다리던 세무 축 조회를 시트를 여는 동안 미리 출발시킨다.
    //   판정은 그대로 — 60초가 지났거나 실패했으면 누를 때 다시 읽고, 최종 판단은 callableApplyToTO 다.
    _startTaxPrefetch();

    // ✅ 장기공고: 희망 시작일 기본값 = null (사용자가 직접 선택해야 함)
    // 🔥 기본값 설정 제거 - 사용자가 캘린더에서 선택 가능한 날짜를 직접 선택해야 함
    if (_isLongTerm) {
      _desiredStartDate = null;  // 사용자가 선택해야 함
    }

    // 그룹 TO인 경우 첫 날짜 자동 선택
    if (_isGroupTO) {
      final sortedDates = widget.groupTOsByDate!.keys.toList()..sort();
      final today = AppClock.now();
      final todayOnly = FormatHelper.toKstDate(today);

      // 오늘 이후 가장 가까운 날짜 선택
      final futureDate = sortedDates.cast<DateTime?>().firstWhere(
        (d) => !d!.isBefore(todayOnly),
        orElse: () => null,
      );
      
      _selectedDate = futureDate ?? sortedDates.last;
      _focusedDay = _selectedDate!;
    } else if (!_isLongTerm) {
      // ✅ 단일 단기공고: 날짜 자동 선택 (하나뿐이니까)
      _selectedDate = widget.mainTO.date;
      _focusedDay = _selectedDate!;
    }

    await _loadInitialData();
  }

  /// [R7-PAYROLL-POLICY.4C] 이 사업장의 근태·급여 처리 기준.
  ///
  ///   이 경로는 공고 상세를 거치지 않을 수 있다. 그래서 여기서 한 번 읽어
  ///   확인 화면에 보여주고(`.4B` 와 같은 7항목), 그 값에서 만든 토큰을
  ///   submit 에 함께 보낸다 — 근로자가 본 기준과 저장되는 기준이 같아진다.
  ///   읽지 못하면 null 로 둔다(모름 ≠ 기본값).
  AttendanceRules? _policyRules;

  /// 기준을 **읽어 봤는가**. 읽기 실패와 "기준 없는 사업장"을 구별한다.
  bool _policyLoaded = false;

  /// 이 시트에서 기준 변경으로 막힌 지원이 있었는가 — 닫을 때 호출자가
  /// 공고 화면을 새로 읽게 한다(기존 reader 재사용, 새 seam 없음).
  bool _policyChangedDuringSubmit = false;

  // ── 세무 축 미리 읽기(공고 상세 `_takeTaxStatus` 와 같은 규칙) ─────────
  static const Duration _taxPrefetchMaxAge = Duration(seconds: 60);
  Future<TaxIdentityStatus>? _taxPrefetch;
  DateTime? _taxPrefetchAt;

  void _startTaxPrefetch() {
    // 읽기 경계에 세무 축이 없으면(시험 대역) 미리 읽지 않는다 — 누를 때 예전처럼 직접 읽는다.
    final read = _reads.taxStatus;
    if (read == null) return;
    _taxPrefetchAt = AppClock.now();
    _taxPrefetch = read()
        .catchError((Object _) => const TaxIdentityStatus.unknown());
  }

  Future<TaxIdentityStatus> _takeTaxStatus() async {
    final pending = _taxPrefetch;
    final at = _taxPrefetchAt;
    _taxPrefetch = null;
    _taxPrefetchAt = null;
    if (pending != null &&
        at != null &&
        DateTime.now().difference(at) < _taxPrefetchMaxAge) {
      final status = await pending;
      if (!status.loadFailed) return status;
    }
    return TaxIdentityService.loadStatus();
  }

  Future<void> _loadPolicyRules() async {
    try {
      final biz = await _reads.businessForPolicy(widget.mainTO.businessId);
      if (!mounted) return;
      setState(() {
        _policyRules = biz?.attendanceRules;
        _policyLoaded = true;
      });
    } catch (e) { // err-ok: J14 실패 = 기준 ERROR 로 구별(기준 없음 ABSENT 아님) — 지원 전 사전 안내가 다른 말을 내고 서버 gate 가 최종(판정 A unknown 보존)
      // 읽지 못한 것은 "기준 없음"이 아니다 — 토큰을 만들지 않아 지원이
      //   fail-closed 된다. 확인하지 못한 조건으로 보내지 않는다.
      debugPrint('⚠️ 근태·급여 기준 로드 실패: $e');
    }
  }

  Future<void> _loadInitialData() async {
    setState(() => _isLoading = true);

    try {
      // [R7-PAYROLL-POLICY.4C] 기존 읽기들과 **병렬**이다 — 지연을 더하지 않는다.
      final policyLoad = _loadPolicyRules();
      if (_isGroupTO) {
        // 그룹 TO: ✅ 모든 날짜의 지원 상태 로드 (마커 표시용)
        final allDates = widget.groupTOsByDate!.keys.toList();
        await Future.wait(allDates.map((date) => _loadDateApplications(date)));

        // 선택된 날짜의 충돌/스케줄 로드 — 두 쿼리는 독립적이므로 병렬 실행
        if (_selectedDate != null) {
          await Future.wait([
            _loadMyConfirmedSchedules(_selectedDate!),
            _loadConflictsForDate(_selectedDate!),
          ]);
        }
      } else {
        // 단일/장기 TO: 세 쿼리가 독립적이므로 병렬 실행
        await Future.wait([
          _loadDateApplications(widget.mainTO.date),
          _loadMyConfirmedSchedules(widget.mainTO.date),
          _loadConflictsForDate(widget.mainTO.date),
        ]);

        // ✅ 장기공고: _applicationsByDate 확인이 필요하므로 위 Future.wait 완료 후 실행
        if (_isLongTerm) {
          await _loadConfirmedDatesInRange();
        }
      }
      await policyLoad;
    } catch (e) {
      debugPrint('❌ 초기 데이터 로드 실패: $e');
      if (mounted) ToastHelper.showError('데이터를 불러오는데 실패했습니다');
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
        
        // ✅ 초기 로드 완료 후 알림 표시 (UI 빌드 완료 후)
        Future.delayed(const Duration(milliseconds: 300), () {
          if (mounted) {
            _showInitialAlert();
          }
        });
      }
    }
  }

  /// ✅ 초기 알림 표시 (TO 타입별 분기)
  Future<void> _showInitialAlert() async {
    if (_isGroupTO && _selectedDate != null) {
      // 그룹 TO: 선택된 날짜 알림
      await _checkAndShowDateAlert(_selectedDate!);
    } else if (_isLongTerm) {
      // 장기공고: 충돌 날짜 알림
      await _checkAndShowLongTermAlert();
    } else {
      // 단일 단기공고: 메인 날짜 알림
      await _checkAndShowSingleTOAlert();
    }
  }

  /// 특정 날짜의 지원 상태 로드
  Future<void> _loadDateApplications(DateTime date) async {
    if (_currentUserId == null) return;

    TOModel? to;
    if (_isGroupTO) {
      final dateKey = DateTime.utc(date.year, date.month, date.day);
      to = widget.groupTOsByDate?[dateKey];
    } else {
      to = widget.mainTO;
    }

    if (to == null) return;

    try {
      final applications = await _reads.applicationsForTO(
        toId: to.id,
        uid: _currentUserId!,
      );

      // 🔥 FIX: 장기공고는 TO 시작일을 고정 키로 사용 (desiredStartDate와 무관하게)
      final dateKey = _isLongTerm
          ? FormatHelper.toKstDate(widget.mainTO.date)
          : DateTime.utc(date.year, date.month, date.day);

      // 날짜/슬롯 필터 + 활성 상태 필터를 통합 처리해 캐시에 저장
      _applicationsByDate[dateKey] = _buildActiveDateCache(applications, dateKey);
      _scopedAppsByDate[_appsDateKey(date)] = _scopeApps(applications, dateKey);

      // ✅ 장기공고: 확정된 application의 출퇴근 기록 확인
      // attendance list USER 직접 차단 → workerHasAttendanceRecord CF 경유
      if (_isLongTerm) {
        final confirmedApps = applications.where((a) => AppStatus.confirmedStatuses.contains(a.status)).toList();
        if (confirmedApps.isNotEmpty) {
          final checks = await Future.wait(
            confirmedApps.map((app) async {
              final r = await _firestoreService.workerHasAttendanceRecord(app.id);
              return (app.id, r);
            }),
          );
          for (final (id, r) in checks) {
            _applyAttendanceCheck(id, r);
          }
        }

        final activeApp = _applicationsByDate[dateKey]?.values
            .where((a) => a.status == AppStatus.pending || AppStatus.confirmedStatuses.contains(a.status))
            .firstOrNull;

        if (activeApp != null && mounted) {
          setState(() {
            _desiredStartDate = activeApp.desiredStartDate ?? activeApp.workDate;
          });
        }
      }
      _markSide('apps', date, failed: false);
    } catch (e) { // err-ok: J14 선택 정보(내 지원·확정 일정·겹침)만 '확인 불가 · 다시 시도' 띠 — 공고 본문·지원 버튼 그대로 · 지원 가능 여부는 서버가 다시 판정
      debugPrint('❌ 지원 상태 로드 실패: $e');
      _markSide('apps', date, failed: true);
    }
  }

  /// [R6 J15] 출근 기록 확인 결과 반영 — 성공 true = 기록 있음 · 성공 false = 기록 없음 · 실패 = 보류.
  void _applyAttendanceCheck(String id, ApiResult<bool> r) {
    switch (r) {
      case ApiOk<bool>(:final value):
        _attendanceCheckFailedIds.remove(id);
        if (value) {
          _hasAttendanceIds.add(id);
        } else {
          _hasAttendanceIds.remove(id);
        }
      case ApiFailure<bool>():
        _attendanceCheckFailedIds.add(id);
    }
  }

  /// [R6 J15] 확인 실패한 확정 지원서 — 취소 대신 그 자리에서 다시 확인한다(쓰기 0).
  Future<void> _recheckAttendance(String id) async {
    final r = await _firestoreService.workerHasAttendanceRecord(id);
    if (!mounted) return;
    setState(() => _applyAttendanceCheck(id, r));
    if (_attendanceCheckFailedIds.contains(id)) {
      ToastHelper.showWarning('출근 기록을 확인하지 못했어요. 잠시 뒤 다시 확인해 주세요');
    } else if (_hasAttendanceIds.contains(id)) {
      ToastHelper.showInfo('출퇴근 기록이 있어 단순 취소가 불가합니다');
    } else {
      ToastHelper.showInfo('확인했어요. 다시 눌러 확정을 취소할 수 있어요');
    }
  }

  /// 특정 날짜의 내 확정 스케줄 로드
  /// ✅ 현재 보고 있는 TO의 확정 근무는 제외 (이미 표시되니까)
  Future<void> _loadMyConfirmedSchedules(DateTime date) async {
    if (_currentUserId == null) return;

    try {
      final schedules = await _reads.confirmedSchedules(
        uid: _currentUserId!,
        workDate: date,
      );
      
      if (mounted) {
        setState(() {
          // ✅ 해당 날짜의 모든 확정 근무 표시 (같은 TO 포함)
          _myConfirmedSchedules = schedules;
        });
      }
      _markSide('schedules', date, failed: false);
    } catch (e) { // err-ok: J14 선택 정보(내 지원·확정 일정·겹침)만 '확인 불가 · 다시 시도' 띠 — 공고 본문·지원 버튼 그대로 · 지원 가능 여부는 서버가 다시 판정
      debugPrint('❌ 확정 스케줄 로드 실패: $e');
      _markSide('schedules', date, failed: true);
    }
  }
  /// ✅ 장기공고용: 전체 기간 내 확정된 근무가 있는 날짜 조회 (성능 최적화)
  Future<void> _loadConfirmedDatesInRange() async {
    if (_currentUserId == null) return;
    
    // 🔥 성능 최적화: 이미 지원한 상태면 충돌 체크 스킵
    // _hasActiveApplication은 Provider 캐시 기반 스냅샷 — 다중 기기 동시 지원 시
    // 미세한 레이스 컨디션으로 최신 상태를 반영 못할 수 있음. 실제 중복 지원은 Firestore
    // 트랜잭션으로 차단되므로 여기서는 UI 중복 조회 방지 목적으로만 사용 (안전 설계)
    if (_hasActiveApplication) {
      debugPrint('🔍 [장기충돌] 이미 지원 완료 - 충돌 체크 스킵');
      return;
    }
    
    final startDate = widget.mainTO.date;
    final endDate = _calendarLastDay;
    final workDays = widget.mainTO.workDays;
    final workStartTime = widget.workDetails.isNotEmpty ? widget.workDetails.first.startTime : '';
    final workEndTime = widget.workDetails.isNotEmpty ? widget.workDetails.first.endTime : '';
    
    try {
      // applications list isSuperAdmin only
      // → getMyConfirmedApplicationsForConflictCheck() CF 경유 (uid 서버 검증)
      // 읽기 경계를 지난다 — 주입이 없으면 지금처럼 서비스를 직접 부른다.
      final allConfirmed = await (_reads.confirmedForConflictCheck ??
          _firestoreService.getMyConfirmedApplicationsForConflictCheck)();
      
      debugPrint('📅 [장기충돌] 전체 CONFIRMED: ${allConfirmed.length}개');
      
      final confirmedDates = <DateTime>{};
      final conflictInfoByDate = <DateTime, ApplicationModel>{};
      
      // ✅ 2. 기간 내 모든 근무 요일에 대해 충돌 체크 (메모리에서!)
      var currentDate = startDate;
      while (!currentDate.isAfter(endDate)) {
        final dayOfWeek = FormatHelper.weekday(currentDate);
        
        // 근무 요일인 경우만 체크
        if (workDays.isEmpty || workDays.contains(dayOfWeek)) {
          // 해당 날짜에 근무하는 확정 스케줄 찾기
          for (final app in allConfirmed) {
            // [12-06 R3] 이 날(D) ↔ 확정 근무일 D+k(전날 야간·다음 날 새벽 포함) — 서버 판정과 같은 공용 식.
            final hit = ApplicationModel.overlapDayOffsets(workStartTime, workEndTime, app.startTime, app.endTime)
                .any((k) => app.isWorkingOnDate(Kst.addDays(currentDate, k)));
            if (hit) {
              final dateKey = Kst.dayOf(currentDate); // [R6-B J27] 저장 시각 → KST 근무일 키(캐시·충돌 키 = toKstDate 와 같은 공간)
              confirmedDates.add(dateKey);
              conflictInfoByDate[dateKey] = app;
              break;
            }
          }
        }
        
        currentDate = currentDate.add(const Duration(days: 1));
      }
      
      // ✅ 3. 첫 선택 가능 날짜 계산 (충돌 이후 첫 근무일)
      DateTime? firstSelectable;
      final today = AppClock.now();
      final todayOnly = Kst.startOf(today); // [R6-B J27] 오늘 KST 00:00 시각(startDate 저장 시각과 같은 공간)
      final selectableStart = todayOnly.isAfter(startDate) ? todayOnly : startDate;
      
      var checkDate = selectableStart;
      while (!checkDate.isAfter(endDate)) {
        final dayOfWeek = FormatHelper.weekday(checkDate);
        final dateKey = Kst.dayOf(checkDate); // [R6-B J27] 시각 → KST 근무일 키
        
        // 근무 요일이고 충돌 없으면 → 첫 선택 가능일!
        if ((workDays.isEmpty || workDays.contains(dayOfWeek)) && !confirmedDates.contains(dateKey)) {
          // 이 날짜부터 끝까지 충돌 없는지 확인
          bool hasConflictAfter = false;
          var futureDate = checkDate;
          while (!futureDate.isAfter(endDate)) {
            final futureDayOfWeek = FormatHelper.weekday(futureDate);
            final futureDateKey = Kst.dayOf(futureDate); // [R6-B J27] 시각 → KST 근무일 키
            if ((workDays.isEmpty || workDays.contains(futureDayOfWeek)) && confirmedDates.contains(futureDateKey)) {
              hasConflictAfter = true;
              break;
            }
            futureDate = futureDate.add(const Duration(days: 1));
          }
          
          if (!hasConflictAfter) {
            firstSelectable = checkDate;
            break;
          }
        }
        
        checkDate = checkDate.add(const Duration(days: 1));
      }
      
      if (mounted) {
        setState(() {
          _confirmedDatesInRange = confirmedDates;
          _conflictInfoByDate = conflictInfoByDate;
          _firstSelectableDate = firstSelectable;
        });
      }
      
      debugPrint('✅ [장기충돌] 충돌 날짜: ${confirmedDates.length}개, 첫 선택 가능: ${firstSelectable?.toString() ?? "없음"}');
      _markSide('range', widget.mainTO.date, failed: false);
    } catch (e) { // err-ok: J14 선택 정보(내 지원·확정 일정·겹침)만 '확인 불가 · 다시 시도' 띠 — 공고 본문·지원 버튼 그대로 · 지원 가능 여부는 서버가 다시 판정
      debugPrint('❌ 확정 날짜 로드 실패: $e');
      _markSide('range', widget.mainTO.date, failed: true);
    }
  }
  
/// 특정 날짜의 충돌 정보 로드
  Future<void> _loadConflictsForDate(DateTime date) async {
    if (_currentUserId == null) return;

    List<WorkDetailModel> workDetails;
    if (_isGroupTO) {
      final dateKey = DateTime.utc(date.year, date.month, date.day);
      workDetails = widget.groupWorkDetailsByDate?[dateKey] ?? [];
    } else {
      workDetails = widget.workDetails;
    }

    if (workDetails.isEmpty) return;

    try {
      final conflicts = await _reads.conflictsForWorkDetails(
        workDate: date,
        workDetails: workDetails,
      );

      if (mounted) {
        setState(() => _conflictCache[_dateKey(date)] = conflicts);
      }
      _markSide('conflicts', date, failed: false);
    } catch (e) { // err-ok: J14 선택 정보(내 지원·확정 일정·겹침)만 '확인 불가 · 다시 시도' 띠 — 공고 본문·지원 버튼 그대로 · 지원 가능 여부는 서버가 다시 판정
      debugPrint('❌ 충돌 정보 로드 실패: $e');
      _markSide('conflicts', date, failed: true);
    }
  }

  // ═══════════════════════════════════════════════════════════
  // UI 빌드
  // ═══════════════════════════════════════════════════════════

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final mediaQuery = MediaQuery.of(context);
    
    // 다이얼로그 높이 계산
    final dialogHeight = mediaQuery.size.height * AppDialogSize.maxHeightRatio;

    // ⭐ PopScope 추가: 외부 탭으로 닫아도 변경 여부 반환
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) {
          Navigator.pop(context, ApplyDialogResult(hasChanges: _hasChanges,
                  policyChanged: _policyChangedDuringSubmit));
        }
      },
      child: Container(
        constraints: BoxConstraints(maxHeight: dialogHeight),
        decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(ResponsiveHelper.spacing(context, 24)),
        ),
      ),
      child: Column(
        children: [
          // 핸들바
          _buildHandle(context),
          
          // 헤더
          _buildHeader(context, theme),
          
          // 구분선
          const Divider(height: 1, color: AppColors.divider),

          // [R6 J14] 보조 정보 읽기 실패 띠
          if (!_isLoading && _sideReadFailed.isNotEmpty) _buildSideReadNotice(context),
          
          // 내용
          Expanded(
            child: _isLoading
                ? const LoadingWidget()
                : _buildContent(context, theme),
          ),
          
          // 하단 버튼
          _buildBottomButton(context, theme),
        ],
      ),
    ),  // ⭐ PopScope child 닫기
    );  // ⭐ PopScope 닫기
  }

  Widget _buildHandle(BuildContext context) {
    return Container(
      margin: EdgeInsets.only(top: ResponsiveHelper.spacing(context, 12)),
      width: ResponsiveHelper.spacing(context, 40),
      height: ResponsiveHelper.spacing(context, 4),
      decoration: BoxDecoration(
        color: AppColors.grey300,
        borderRadius: BorderRadius.circular(2),
      ),
    );
  }

  Widget _buildHeader(BuildContext context, ThemeData theme) {
    const dateFormat = FormatHelper.formatDateCompact;

    return Padding(
      padding: EdgeInsets.all(ResponsiveHelper.spacing(context, 16)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 제목 + 공고명
          Text(
            '지원하기',
            style: ResponsiveHelper.titleStyle(context).copyWith(
              fontWeight: FontWeight.bold,
            ),
          ),
          SizedBox(height: ResponsiveHelper.spacing(context, 3)),
          // [DU273] 공고명 대표색·1줄 말줄임 → 본문색 w600, 줄바꿈(제목 말줄임 금지). 문구는 원문(시험 계약).
          Text(
            widget.mainTO.title,
            style: ResponsiveHelper.bodyStyle(context).copyWith(
              color: AppColors.textPrimary,
              fontWeight: FontWeight.w600,
            ),
          ),

          SizedBox(height: ResponsiveHelper.spacing(context, 10)),

          // 사업장 & 날짜 정보
          // 한 Row 에서 사업장(Expanded)과 기간(Flexible)이 폭을 나눠, 320·2.0 에서 사업장명이 '강남 물류/센터'
          //   로 낱말 안에서 끊기고 기간이 네 줄이 됐다(그룹·장기 공고). 사업장 줄, 그 아래 기간 줄로 나눈다.
          //   아이콘은 첫 줄 옆(위 1 여백).
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // [DU273] 아이콘 grey500·글자 grey600 → textSecondary, 사업장 말줄임 제거
              // [DU454] 위 여백 1 · 고정 크기라 큰 글자에서 아이콘이 첫 줄 가운데보다 위에 떴다 — 공용 FirstLineIcon(크기 그대로).
              FirstLineIcon(
                Icons.business,
                size: ResponsiveHelper.iconSize(context, 15),
                color: AppColors.textSecondary,
                textStyle: ResponsiveHelper.smallStyle(context),
              ),
              SizedBox(width: ResponsiveHelper.spacing(context, 4)),
              Expanded(
                // 식별 이름 — 낱말 단위(긴 붙은 이름은 가운데에서만). 읽기 이름은 원문.
                child: Text(
                  TextLayout.identity(widget.businessName),
                  semanticsLabel: widget.businessName,
                  style: ResponsiveHelper.smallStyle(context, color: AppColors.textSecondary),
                ),
              ),
            ],
          ),
          if (_isGroupTO || _isLongTerm) ...[
            SizedBox(height: ResponsiveHelper.spacing(context, 4)),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // [DU454] 사업장 줄과 같다 — 첫 줄 가운데(공용 FirstLineIcon · 크기 그대로).
                FirstLineIcon(
                  Icons.calendar_today,
                  size: ResponsiveHelper.iconSize(context, 15),
                  color: AppColors.textSecondary,
                  textStyle: ResponsiveHelper.smallStyle(context),
                ),
                SizedBox(width: ResponsiveHelper.spacing(context, 4)),
                Expanded(
                  child: Text(
                    _isGroupTO
                        ? () { final sortedDates = widget.groupTOsByDate!.keys.toList()..sort(); return '${dateFormat(sortedDates.first)} ~ ${dateFormat(sortedDates.last)} (${widget.groupTOsByDate!.length}일)'; }()
                        : widget.mainTO.hasPresetPeriod
                            ? widget.mainTO.contractPeriodLabel
                            : '${dateFormat(widget.mainTO.date)} ~ ${dateFormat(widget.mainTO.endDate ?? widget.mainTO.date)}',
                    style: ResponsiveHelper.smallStyle(context, color: AppColors.textSecondary),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

}
