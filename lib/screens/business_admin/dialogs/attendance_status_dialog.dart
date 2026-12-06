// lib/screens/business_admin/dialogs/attendance_status_dialog.dart
// 당일명단 다이얼로그 - 출퇴근 관리 기능 포함
// 
// 주요 기능:
// - 사업장별 확정 인원 조회
// - 업무별 그룹화 + 성별/나이순 정렬
// - 전체/개별 체크박스 선택
// - 일괄/개별 출근/퇴근 시간 입력
// - 노쇼 처리 및 해제
// - 지각 자동 감지
// - (추후) 명단 출력

import 'dart:async' show unawaited;
import 'dart:typed_data';
import 'package:flutter/material.dart';
// [DU305] 선택 직후 맞춤의 최소 이동 계산(getOffsetToReveal) — material/widgets 는 이 이름을 다시 내보내지 않는다.
import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:provider/provider.dart';
import '../../../api/alfit_api.dart';
import 'package:intl/intl.dart';
import '../../../providers/user_provider.dart';
import '../../../permissions/admin_permissions.dart';
// Models
import '../../../models/core/application_model.dart';
import '../../../models/core/attendance_model.dart';
import 'attendance_day_select.dart';
import '../../../models/core/business_model.dart';
import '../../../models/core/user_model.dart';
import '../../../models/core/business_work_type_model.dart';

// Services
import '../../../services/firestore_service.dart';

// Utils
import '../../../utils/person_label.dart';
import '../../../utils/toast_helper.dart';
import '../../../utils/text_layout.dart';
import '../../../utils/responsive_helper.dart';
import '../../../utils/dialog_helper.dart';
import '../../../utils/dialog_snapshot_cache.dart';
import '../../../utils/format_helper.dart';
import '../../../utils/perf_log.dart';
import '../../../utils/attendance_badge_helper.dart';
import '../../../utils/attendance_status_helper.dart';
import '../../../utils/attendance_review_helper.dart';
import '../../../utils/work_detail_helper.dart';
import '../../../theme/app_colors.dart';
import '../../../presentation/status_tables.dart';
import '../../../models/core/employment_contract_model.dart' show ContractStatus, ContractStatusX;
import '../../../widgets/common/app_checkbox.dart';
import '../../../widgets/common/app_tab_label.dart';

// Widgets
import '../../../widgets/common/app_empty_state.dart';
import '../../../widgets/common/loading_widget.dart';
import '../../../widgets/dialogs/worker_detail_dialog.dart';
import '../../../widgets/work_type_icon.dart';
import '../../../widgets/pickers/time_picker_bottom_sheet.dart';
import '../../../widgets/pickers/attendance_quick_time_sheet.dart';

// PDF
import '../../../utils/attendance_list_pdf.dart';
import '../../../utils/attendance_rounding_helper.dart';
// Dialogs
import 'wage_confirm_dialog.dart';
import '../../../widgets/dialogs/styled_dialog.dart';
import '../../../widgets/app_select_field.dart';
// [R5.2] NO_SHOW 대체 인력 충원 recovery dialog
// [ISG2-REFRESH] 좌석 반납 후 연 지원자 명단에서의 변경도 다른 화면에 알린다.
import '../../../controllers/workforce_controller.dart';
import 'attendance_reads.dart';
import '../../../business_scope/admin_scoped_dialogs.dart';
// [REISSUE-RECOVERY] 계약 상태 조회 결과(모름/없음 구별) 타입.
import '../../../services/contract_service.dart';
import '../../../utils/action_guard.dart';
import '../../../utils/server_reject_codes.dart';
import '../../../utils/batch_skip_reasons.dart';
import '../../../time/time.dart';
import '../../../business_scope/admin_business_context.dart';

part 'attendance_status_dialog_view.dart';
part 'attendance_status_dialog_rows.dart';
part 'attendance_status_dialog_actions.dart';
part 'attendance_status_dialog_batch_time.dart';
part 'attendance_status_dialog_batch_process.dart';

/// [ROUNDING-PREVIEW.27] 근태 기준 적용 확인 창의 한 줄 — 근로자 · 근무 시간대 · 입력 시각 · 적용 시 시각.
///   같은 사람이 같은 날 두 근무를 하면 이름만으로는 줄이 갈리지 않아 시간대를 함께 둔다.
typedef RoundingPreviewRow = ({String name, String shift, String raw, String applied});

/// 당일명단 다이얼로그 - 출퇴근 관리 기능 포함
class AttendanceStatusDialog extends StatefulWidget {
  /// 서버가 출근 기록이 없어 건너뛴 행(notCheckedIn)을 결과 문구에 붙인다.
  @visibleForTesting
  ///   근무일 불일치(attendanceDayMismatch)도 따로 말한다 — 퇴근에서도 나온다.
  static String checkoutFailureNote(Object? data) {
    final n = batchReasonCount(data, BatchRowReason.notCheckedIn);
    return (n > 0 ? '\n출근 기록이 없어 건너뛴 근무 $n건' : '') + attendanceDayMismatchNote(data);
  }

  final DateTime date;
  final List<String> businessIds;
  final String? initialBusinessId;
  final List<BusinessModel>? businesses;
  /// [5B.2A] focused individual mode — WorkerRow에서 진입 시 해당 ApplicationModel.id를 전달.
  /// null이면 기존 batch mode. userId가 아닌 applicationId 기준 (동일 uid 복수 application 대응).
  final String? initialApplicationId;

  /// [R7-P1-3 P13-R] 바깥에서 읽어오는 것들의 경계. 주지 않으면 기존 구현이다.
  ///   분류·병합·그룹·수치는 이 화면이 그대로 한다 — 여기로 옮기지 않는다.
  final AttendanceReads? reads;

  const AttendanceStatusDialog({
    super.key,
    required this.date,
    required this.businessIds,
    this.initialBusinessId,
    this.businesses,
    this.initialApplicationId,
    this.reads,
  });

  @override
  State<AttendanceStatusDialog> createState() => _AttendanceStatusDialogState();
}

class _AttendanceStatusDialogState extends State<AttendanceStatusDialog>
    with TickerProviderStateMixin {
  // part 파일의 extension 이 setState 를 부를 수 있게 한다(동작 그대로 · protected 경고 회피).
  @override
  void setState(VoidCallback fn) => super.setState(fn);

  // ═══════════════════════════════════════════════════════════
  // 상태 변수
  // ═══════════════════════════════════════════════════════════

  static final _parenRe = RegExp(r'\(.*?\)');

  final FirestoreService _firestoreService = FirestoreService();
  /// [R7-P1-3 P13-R] 바깥 읽기 경계 — 주지 않으면 기존 구현.
  late final AttendanceReads _reads =
      widget.reads ?? AttendanceReads.of(_firestoreService);

  // 데이터
  List<ApplicationModel> _confirmedWorkers = [];
  Map<String, AttendanceModel> _attendanceMap = {};
  /// [N7 · D296-ATT-01] 이 명단에서 여러 날을 같은 applicationId 로 쓰는 지원서(장기) — 근태는 그 날 것만 고른다.
  Set<String> _multiDayAppIds = const {};
  Map<String, UserModel> _userMap = {};
  Map<String, String> _businessNameMap = {};
  /// [R6 J14] 사업장 이름을 읽지 못한 칸의 말(통계 화면 BusinessOption.unknownName 과 같은 말).
  static const String _kBusinessNameUnknown = '이름 확인 불가 사업장';
  Map<String, BusinessWorkTypeModel> _workTypeMap = {};  // 업무유형 정보
  Map<String, dynamic> _workDetailTimeMap = {};  // 업무별 근무시간 (WorkDetail)
  // 계약서 서명 상태. [REISSUE-RECOVERY] 조회 실패는 `unresolved` 로 분리된다 —
  //   `계약미작성` 배지는 **없다고 확인된** 경우에만 띄운다.
  ContractStatusBatch _contractStatusMap = const ContractStatusBatch();

  /// [CROSS-SLICE-1A] wdId → 그 모집 단위가 종료됐는가.
  ///
  /// null = 아직 모른다(조회 실패). 모르는 것을 '종료됨'으로 바꾸지 않는다 —
  /// 대체충원 CTA는 그대로 두고, 서버가 사유와 함께 최종 판정한다.
  Map<String, bool>? _closedUnitByWdId;
  AttendanceRules? _attendanceRules;            // 현재 사업장 반올림 정책
  String? _rulesLoadedForBusinessId;           // 마지막으로 정책을 로드한 businessId (캐싱용)
  Map<String, ApplicationModel> _workerIdMap = {};   // id → worker (O(1) 조회용)
  Map<String, Map<String, dynamic>> _statusCache = {};  // _computeStatus 결과 캐시
  List<List<ApplicationModel>> _tabWorkers = List.generate(4, (_) => []); // 탭별 근로자 캐시
  String? _highlightedAppId; // [5B.2A] focused individual mode — 진입 시 해당 row 강조
  /// [5B.2B] focused row scroll — highlighted card에 부여, Scrollable.ensureVisible에 사용
  final GlobalKey _focusedCardKey = GlobalKey();

  /// [DU305] 선택 직후 맞춤 대상 — 일괄 버튼 첫 줄(출근·퇴근 또는 4열 한 줄)과, 현재 탭에서 화면 순서상 첫 선택 근무자 카드.
  final GlobalKey _batchStepRowKey = GlobalKey();
  final GlobalKey _firstSelectedCardKey = GlobalKey();

  /// [DU305] 현재 탭 목록을 만드는 동안에만 true — 그 탭에서 처음 만나는 선택 카드 하나에 [_firstSelectedCardKey] 를 준다.
  ///   선택은 현재 탭에만 생기고(탭 전환 시 초기화), 한 근무는 한 탭에만 있으므로 키는 한 곳에만 붙는다.
  bool _firstSelectedPending = false;

  // UI 상태
  bool _isLoading = true;

  // ── [U304b perf1] 첫 로딩 계측 · 직전 결과(L2) ──
  /// 다이얼로그 열림부터의 시계(ALFIT_PERF 빌드에서만).
  final Stopwatch? _perfSw = PerfLog.span();

  /// 전체 로드의 세대 — 늦게 끝난 옛 로드가 새 결과(또는 실패)를 덮지 않게.
  int _loadGen = 0;

  /// 직전 결과를 보여 주는 중이면 그 결과의 확인 시각. null = 직전 결과 표시 아님.
  ///   보여 주는 동안 `_isLoading` 은 true 그대로다 — 모든 처리·하단 바가 지금처럼 잠긴다.
  DateTime? _snapshotShownAt;

  /// 조회 실패 사유. null 이면 "실패하지 않았다"는 뜻이지
  /// "결과가 있다"는 뜻이 아니다 — 빈 결과와는 별개 축이다.
  String? _loadError;
  String? _selectedBusinessId;
  bool _hasChanges = false;  // ✅ 변경 여부 추적
  
  // 선택 상태
  final Set<String> _selectedIds = {};
  bool _selectAll = false;

  // 탭 / 검색
  int _currentTabIndex = 0;
  late TabController _tabController;
  String _nameFilter = '';
  bool _showSearch = false;
  final TextEditingController _searchController = TextEditingController();

  // 파트별 정렬 모드: 0=상태순, 1=배지순, 2=이름순
  final Map<String, int> _groupSortMode = {};
  // [R5.2] NO_SHOW 대체 인력 충원 진행 중 방어 (이중 탭 방지)
  bool _isSeatReleasing = false;

  // ═══════════════════════════════════════════════════════════
  // 처리현황 계산
  // ═══════════════════════════════════════════════════════════

  /// 처리 완료된 인원 수 (급여확정 또는 노쇼 - 마감 대기 상태)
  int get _processedCount {
    int count = 0;
    for (var app in _confirmedWorkers) {
      final attendance = _attendanceMap[app.id];
      if (attendance == null) continue;
      
      // 노쇼 처리됨
      if (attendance.status == AttendanceModel.statusNoShow) {
        count++;
      }
      // 급여확정 (calculated) - 마감 대기
      else if (attendance.wageStatus == AttendanceModel.wageCalculated) {
        count++;
      }
      // 최종확정 (confirmed) / 송금완료 (transferred) - 이미 마감됨
      else if (attendance.wageStatus == AttendanceModel.wageConfirmed ||
          attendance.wageStatus == AttendanceModel.wageTransferred) {
        count++;
      }
    }
    return count;
  }

  /// 선택된 최종확정 근무자 목록 (마감취소 대상)
  List<ApplicationModel> get _selectedFinalConfirmedApps {
    return _confirmedWorkers.where((app) {
      if (!_selectedIds.contains(app.id)) return false;
      final attendance = _attendanceMap[app.id];
      return attendance?.wageStatus == AttendanceModel.wageConfirmed;
    }).toList();
  }

  late final String _dateStr;

  /// [R7-P1-3] 이 화면이 다루는 **KST 달력일** 하나.
  ///
  ///   호출부가 넘기는 `date` 는 두 종류였다.
  ///     · 홈: `FormatHelper.toKstDate(DateTime.now())` → `DateTime.utc(y,m,d)`
  ///     · 미처리 큐 / 근무 탭: `DateTime(y,m,d)` — **기기 local 자정**
  ///
  ///   그런데 이 화면은 그 값을 **instant** 로 쓴다 — `FormatHelper.kstDayRange`,
  ///   `toKstDate`, 그리고 서버로 보내는 `workDateMs` 다. `kstDayRange` 문서가
  ///   그 경우를 직접 경고한다: "`DateTime(d.year, d.month, d.day)` 로 만든 기기
  ///   local 자정을 쓰면 KST가 아닌 기기에서 창이 통째로 어긋난다."
  ///   `workDateMs` 는 더 나아가 서버에서 **근태 문서 id** 를 정한다
  ///   (`callableBatchSetNoShow`: `${applicationId}_${KST(workDateMs)}`) —
  ///   즉 기기 시간대에 따라 다른 날짜의 기록을 만들 수 있었다.
  ///
  ///   그래서 들어온 값의 **달력 성분**을 KST 달력일로 못박아 한 번만 정규화하고,
  ///   그 뒤로는 이것만 쓴다. 시간 계산 helper 들은 모두 성분 기반
  ///   (`DateTime(workDate.year, …)`)이라 KST 기기에서의 동작은 그대로다.
  late final DateTime _kstDay =
      FormatHelper.kstDayKeyOfCivil(widget.date);

  /// [R7-P1-3] 과거/미래 판정의 기준 — `_kstDay` 와 **같은 달력**이어야 한다.
  ///   기기 local 자정과 섞으면 시간대 offset 만큼 어긋난 비교가 된다.
  ///   이쪽은 **실제 현재 시각**을 KST 달력일로 바꾸는 변환이다(`toKstDate`).
  ///   위 `_kstDay` 의 성분 추출과 방향이 다르다 — 섞어 쓰지 않는다.
  DateTime get _todayKst => FormatHelper.toKstDate(AppClock.now());

  /// [R7-P1-3] 서버로 보내는 `workDateMs` — 그 KST 하루의 **자정 instant**.
  ///
  ///   서버는 이 값으로 두 가지를 정한다.
  ///     · 근태 문서 id: `${applicationId}_${KST(workDateMs) 날짜}`
  ///     · 저장되는 `attendance.workDate`: `Timestamp.fromDate(new Date(workDateMs))`
  ///
  ///   두 번째가 이 프로젝트의 DATE_ONLY canonical(= **KST 자정 instant**)이다.
  ///   그래서 `_kstDay.millisecondsSinceEpoch`(= 00:00Z, KST 09:00)를 그대로 보내면
  ///   날짜는 맞아도 저장 형태가 canonical 을 벗어난다 — 홈에서 열었을 때가
  ///   그랬다(홈은 처음부터 `toKstDate` 값을 넘겼다).
  ///   조회 창을 만드는 `kstDayRange` 의 시작값을 그대로 쓴다 — 창과 저장값과
  ///   문서 id 가 **같은 하루**를 가리킨다.
  int get _kstDayStartMs =>
      FormatHelper.kstDayRange(_kstDay).$1.millisecondsSinceEpoch;

  @override
  void initState() {
    super.initState();
    _dateStr = DateFormat('MM월 dd일 (E)', 'ko_KR').format(_kstDay);
    _tabController = TabController(length: 4, vsync: this);
    _selectedBusinessId = widget.initialBusinessId ??
        (widget.businessIds.isNotEmpty ? widget.businessIds.first : null);
    _highlightedAppId = widget.initialApplicationId; // [5B.2A]
    PerfLog.mark('PERF_DLG.att.open', () => {'nBiz': widget.businessIds.length});
    if (widget.businesses != null) {
      _businessNameMap = {for (final b in widget.businesses!) b.id: b.name};
    }
    _applySavedBusinessThenLoad();
  }

  Future<void> _applySavedBusinessThenLoad() async {
    // [BUNDLE1 · 다중 사업장] 호출부가 사업장을 정해 열었으면(홈 '근무자 명단' 범위 시트 등) 직전 사용 사업장으로
    //   바꾸지 않는다 — 카드·시트와 다른 범위로 열리던 현상 제거.
    if (widget.businessIds.length > 1 && widget.initialBusinessId == null) {
      // [R6 J11] 기기 단위 옛 키 대신 계정별 공용 focus(A1) — 읽기가 끝난 뒤 지금 계정·범위로 확인한 값만.
      final saved = await AdminBusinessContext.maybeOf(context)?.settledFocusIn(widget.businessIds);
      if (saved != null && mounted) {
        setState(() => _selectedBusinessId = saved);
      }
    }
    // SharedPreferences await 이후 두 번째 mounted 체크 — initState에서 호출되므로
    //           다이얼로그가 빠르게 닫힐 경우 dispose 후 _initializeData()가 실행되는 것을 방지.
    if (!mounted) return;
    _applySnapshotIfAny();
    _initializeData();
  }

  // ── 직전 결과 먼저 보이기 ─────────────────────────────

  bool get _snapshotEnabled =>
      widget.reads == null || DialogSnapshotCache.debugForceEnabled;

  String? _snapshotKey() {
    final biz = _selectedBusinessId;
    if (!_snapshotEnabled || biz == null || biz.isEmpty) return null;
    String? uid;
    try {
      uid = Provider.of<UserProvider>(context, listen: false).currentUser?.uid;
    } catch (_) {
      uid = null;
    }
    if (uid == null || uid.isEmpty) return null;
    return DialogSnapshotCache.key('att', uid, biz, _kstDay);
  }

  /// 같은 계정·사업장·날짜의 직전 결과가 있으면 **잠근 채로** 먼저 보인다. 새로 읽기가 끝나면 바뀐다.
  void _applySnapshotIfAny() {
    final key = _snapshotKey();
    if (key == null) return;
    final snap = DialogSnapshotCache.read<_AttSnapshot>(key);
    if (snap == null) return;
    final v = snap.value;
    setState(() {
      _confirmedWorkers = v.workers;
      _workerIdMap = {for (final a in v.workers) a.id: a};
      _multiDayAppIds = v.multiDayAppIds;
      _attendanceMap = v.attendanceMap;
      _userMap = v.userMap;
      _workTypeMap = v.workTypeMap;
      _workDetailTimeMap = v.workDetailTimeMap;
      _contractStatusMap = v.contractStatusMap;
      _closedUnitByWdId = v.closedUnitByWdId;
      _snapshotShownAt = snap.savedAt;
      _rebuildStatusCache();
      _rebuildTabWorkers();
    });
    PerfLog.mark('PERF_DLG.att.first_content', () => {
          'src': 'snapshot',
          'sinceMs': _perfSw?.elapsedMilliseconds ?? -1,
          'n': v.workers.length,
        });
  }

  void _saveSnapshot() {
    final key = _snapshotKey();
    if (key == null) return;
    // 빈 명단·실패는 보관하지 않는다 — 보관하는 것은 '보여 줄 명단'뿐이다.
    if (_confirmedWorkers.isEmpty || _loadError != null) {
      DialogSnapshotCache.remove(key);
      return;
    }
    DialogSnapshotCache.write(key, _AttSnapshot(
      workers: _confirmedWorkers,
      multiDayAppIds: _multiDayAppIds,
      attendanceMap: _attendanceMap,
      userMap: _userMap,
      workTypeMap: _workTypeMap,
      workDetailTimeMap: _workDetailTimeMap,
      contractStatusMap: _contractStatusMap,
      closedUnitByWdId: _closedUnitByWdId,
    ));
  }

  @override
  void dispose() {
    _tabController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  /// 초기 데이터 로드 (병렬)
  Future<void> _initializeData() async {
    try {
      await Future.wait([
        // businesses가 생성자로 전달된 경우 Firestore 이름 조회 생략
        if (widget.businesses == null) _loadBusinessNames(),
        _loadData(),
      ]);
    } catch (e) {
      debugPrint('❌ [당일명단] 초기화 실패: $e');
    }
  }

  // ═══════════════════════════════════════════════════════════
  // 데이터 로드
  // ═══════════════════════════════════════════════════════════

  /// 사업장명 조회 (30개 초과 청크 처리)
  Future<void> _loadBusinessNames() async {
    try {
      final nameMap = await _reads.businessNames(widget.businessIds);
      if (!mounted) return;
      setState(() {
        _businessNameMap = nameMap;
      });
    } catch (e) { // err-ok: J14 선택 필드(사업장 이름)만 '이름 확인 불가 사업장' — 명단·근태는 그대로(id 노출 0)
      debugPrint('❌ 사업장명 조회 실패: $e');
      if (!mounted) return;
      setState(() {
        _businessNameMap = {
          for (final id in widget.businessIds) id: _businessNameMap[id] ?? _kBusinessNameUnknown,
        };
      });
    }
  }

  /// [R8-P1C] 근태만 다시 읽는 요청의 세대 번호.
  ///   빠르게 이어지는 mutation에서 늦게 도착한 옛 응답이 최신 화면을
  ///   덮지 않게 한다. 전체 로드도 이 번호를 올려 진행 중인 부분 갱신을
  ///   무효화한다.
  int _attRefreshSeq = 0;

  /// [R8-P1C] 근태 행만 서버에서 다시 읽는다.
  ///
  ///   출퇴근·시간수정·노쇼·리셋·마감취소는 서버에서 attendance 문서만
  ///   바꾼다. 그런데 지금까지는 그 뒤에 _loadData()를 통째로 다시 돌려
  ///   지원서·업무유형·근로자 프로필·계약 상태·모집단위 종료 여부까지 전부
  ///   다시 읽었다. 출근 한 번에 7개 쿼리가 나갔고, 그중 6개는 바뀐 것이
  ///   없는 데이터였다.
  ///
  ///   성공한 행만 골라 갱신하지 않고 그 날 근태를 통째로 다시 읽는다.
  ///   어차피 조회는 한 번이고, 그래야 같은 시간에 다른 관리자가 바꾼 행도
  ///   함께 최신이 된다. 서버 응답을 근거로 상태를 추측하지 않는다.
  /// [impl_58] 서버가 일괄 처리를 **거절**한 뒤(처리 0) 근태만 다시 읽는다. [_refreshAttendanceOnly] 와 달리
  ///   읽기 실패에 '처리는 완료됐어요'를 말하지 않는다(처리된 것이 없다) — 거절 안내는 이미 떠 있다.
  Future<void> _reloadAttendanceAfterReject() async {
    if (!mounted) return;
    final appIds = _confirmedWorkers.map((a) => a.id).toList();
    if (appIds.isEmpty) return;
    final seq = ++_attRefreshSeq;
    try {
      final map = await _getAttendanceRecords(appIds);
      if (!mounted || seq != _attRefreshSeq) return;
      setState(() {
        _attendanceMap = map;
        _rebuildStatusCache();
        _rebuildTabWorkers();
      });
    } catch (e) {
      // [R6 J14] 다시 읽기 실패 — 화면의 근태는 거절 전 값 그대로다. 최신이라고 말하지 않고 알린다(자료 덮기 0).
      debugPrint('⚠️ 거절 뒤 근태 재조회 실패: $e');
      if (mounted && seq == _attRefreshSeq) {
        ToastHelper.showWarning('근태를 다시 불러오지 못했어요. 새로고침해 주세요.');
      }
    }
  }

  Future<void> _refreshAttendanceOnly() async {
    if (!mounted) return;
    final appIds = _confirmedWorkers.map((a) => a.id).toList();
    if (appIds.isEmpty) return;
    final seq = ++_attRefreshSeq;
    try {
      final map = await _getAttendanceRecords(appIds);
      if (!mounted || seq != _attRefreshSeq) return;
      setState(() {
        _attendanceMap = map;
        _rebuildStatusCache();
        _rebuildTabWorkers();
      });
    } catch (e) {
      // [§26] 처리는 됐는데 새로 못 읽은 것이다 — mutation이 실패한 것처럼
      //   말하지 않는다. 그리고 낡은 화면을 그대로 두지 않고 전체를 다시 건다.
      debugPrint('❌ 근태 갱신 실패 (처리 자체는 완료): $e');
      if (!mounted || seq != _attRefreshSeq) return;
      ToastHelper.showWarning('처리는 완료됐어요. 최신 상태를 불러오지 못해 다시 불러옵니다.');
      await _loadData();
    }
  }

  /// 전체 데이터 로드 (병렬 처리로 최적화)
  // 데이터 새로고침 시 선택 상태(_selectedIds)를 초기화한다.
  // 의도된 동작: 새로고침 후 서버 데이터가 변경되면 이전 선택이 유효하지 않을 수 있으므로,
  // 잘못된 배치 처리를 방지하기 위해 항상 초기화한다.
  Future<void> _loadData() async {
    if (!mounted) return;
    // [R8-P1C] 진행 중인 부분 갱신을 무효화한다 — 옛 응답이 뒤늦게 덮지 않게.
    _attRefreshSeq++;
    final loadGen = ++_loadGen;
    setState(() {
      _isLoading = true;
      // 재시도 시작 — 이전 실패 표시를 지운다.
      _loadError = null;
      _selectedIds.clear();
      _selectAll = false;
      _nameFilter = '';
      _searchController.clear();
    });

    try {
      // ✅ 1단계: 근무자 목록과 업무유형 정보 병렬 로드
      //
      // 모집 단위 종료 여부와 반올림 정책도 이 라운드에서 함께 읽는다.
      //   둘 다 **이전 결과를 쓰지 않는다** — 필요한 입력은 사업장(과 날짜)뿐인데,
      //   예전에는 2단계가 끝난 뒤 각자 자기 라운드를 차지했다.
      //   DEV 실측에서 dayStaffing 은 웜 920ms 로 이 감사의 최장 읽기였고,
      //   콜드에서는 라운드마다 함수별 콜드스타트가 더해졌다.
      //
      //   실패는 합치지 않는다. 아래 두 클로저가 각자 try/catch 를 들고 있어
      //   자기 칸만 모름으로 내린다 — 근태 명단은 그대로 살아 있다.
      //
      // [U304b perf1 · L1] 근태 원천(GetAdminAttendances)도 **사업장·날짜만** 필요하다 — 1라운드에서 출발한다
      //   (예전: 확정자 응답 뒤 2라운드 · DEV 측정에서 인력 현황 도착 뒤 약 2.7초 뒤에 근태 요청이 도착).
      //   고르는 규칙(명단 행 ↔ 근태)은 그대로 확정자 명단이 온 뒤에 적용한다. 확정자가 0명이면 예전처럼
      //   근태를 쓰지 않는다(응답·실패 모두 무시 — 빈 명단의 의미가 바뀌지 않는다 · 읽기 1회는 낭비될 수 있다).
      // [U304b perf1] 2라운드(사용자·근무시간·계약)는 **확정자 명단만** 기다린다 — 업무유형·인력 현황·정책이
      //   늦어도 출발한다(파이프라인). 인력 현황(종료 여부)은 명단을 늦추지 않는다 — 명단을 먼저 앉히고
      //   도착하면 채운다(그 전까지는 지금의 '모름' 그대로 · 대체충원 CTA 는 숨기지 않고 서버가 최종 판정).
      final bizIdForLoad = _selectedBusinessId ?? '';
      // 반올림 정책은 사업장이 바뀐 회차에만 읽는다(기존 동작 유지).
      final needsRules = _rulesLoadedForBusinessId != bizIdForLoad;

      // [CROSS-SLICE-1A] 이 날짜 모집 단위의 종료 여부 — 지원자 화면이 쓰는
      //   것과 같은 canonical source(callableGetDayStaffingDetail)에서 읽는다.
      //   여기서 슬롯 상태를 따로 캐시하거나 추측하지 않는다.
      //   실패하면 null로 둔다 — 모르는 것을 '종료됨'으로 바꾸지 않는다.
      //   (서버가 최종 권위이고, 모르는 채로 눌러도 사유와 함께 거절된다.)
      final closedFuture = () async {
        try {
          final (dayStart, _) = FormatHelper.kstDayRange(_kstDay);
          final rows = await _reads.dayStaffing(
            businessId: bizIdForLoad,
            dayStartMs: dayStart.millisecondsSinceEpoch,
          );
          final closedByUnit = {for (final r in rows) r.wdId: r.isClosed};
          return closedByUnit;
        } catch (e) { // err-ok: J14 실패 = null(종료 여부 모름) 보존 — '종료됨'으로 접지 않고 서버가 최종 판정
          debugPrint('⚠️ [당일명단] 모집 단위 종료 여부 조회 실패: $e');
          return null;
        }
      }();
      var closedDone = false;
      Map<String, bool>? closedNow;
      unawaited(closedFuture.then((m) {
        closedDone = true;
        closedNow = m;
      }));

      final rulesFuture = () async {
        if (!needsRules) return null;
        // 여는 쪽이 이미 읽은 사업장 문서를 넘겼으면 그 반올림 정책을 쓴다 — 같은 문서를
        //   다시 읽지 않는다(예전엔 받은 목록이 있어도 businessById 를 한 번 더 불렀다).
        final given = widget.businesses?.where((b) => b.id == bizIdForLoad).firstOrNull;
        if (given != null) {
          _attendanceRules = given.attendanceRules;
          _rulesLoadedForBusinessId = bizIdForLoad;
          return null;
        }
        try {
          final business = await _reads.businessById(bizIdForLoad);
          _attendanceRules = business?.attendanceRules;
          // 읽은 사업장과 같은 id 로만 표식을 남긴다 — 실패하면 표식을
          //   남기지 않아 다음 회차가 다시 읽는다(기존 동작).
          _rulesLoadedForBusinessId = bizIdForLoad;
        } catch (e) { // err-ok: J14 실패 = 정책 모름(null) — 지원서의 계약 스냅샷 규칙으로 대체 · 반올림 미리보기 숨김 · 표식 미기록으로 다음 회차 재조회
          debugPrint('⚠️ 반올림 정책 로드 실패: $e');
          // [R6 J14] 다른 사업장의 옛 정책이 남아 이 사업장 값처럼 쓰이지 않게 비운다.
          _attendanceRules = null;
        }
        return null;
      }();

      final rosterFuture = _getConfirmedWorkersForDate();   // [0] 확정 근무자
      final workTypeFuture = _getWorkTypeInfo();             // [1] 업무유형 정보
      final attRawFuture = _fetchAttendanceItems();          // 근태 원천(1라운드 · L1)

      // ✅ 2단계: 근무자 기반 쿼리들 — 확정자 명단이 오는 즉시 출발(파이프라인)
      // _getWorkDetailTimes()는 confirmedWorkers의 toId/slotId가 필요하므로 명단 뒤에 실행
      // [1] 사용자 정보 — 근태 현황은 이름·나이·성별만 쓴다.
      final usersFuture = rosterFuture.then((w) => _reads.usersBatch(
          uids: w.map((app) => app.uid).toSet().toList(),
          businessId: _selectedBusinessId ?? ''));
      final workDetailFuture = rosterFuture.then(_getWorkDetailTimes); // [2] WorkDetail 시간 정보
      final contractFuture = rosterFuture.then((w) => _reads.contractStatus(
          appIds: w.map((app) => app.id).toList(),
          businessId: _selectedBusinessId ?? ''));                      // [3] 계약 서명 상태
      // [ROOT-FUTURE] 나중에 await 하는(또는 앞에서 throw 하면 아예 await 하지 않는) future —
      //   먼저 실패해도 '처리되지 않은 오류'로 새지 않게. await 하는 곳은 그대로 같은 오류를 받는다.
      attRawFuture.ignore();
      workTypeFuture.ignore();
      usersFuture.ignore();
      workDetailFuture.ignore();
      contractFuture.ignore();

      final confirmedWorkers = await rosterFuture;
      // [N7 · D296-ATT-01] 근태 고르기 전에 이 명단의 장기(여러 날 같은 applicationId) 지원서를 정한다.
      _multiDayAppIds = {for (final a in confirmedWorkers) if (a.isLongTermApplication) a.id};
      final appIds = confirmedWorkers.map((app) => app.id).toList();

      final step2Results = await Future.wait<Object?>([
        // [0] 출근 기록 — 확정자가 없으면 예전처럼 쓰지 않는다(빈 맵).
        appIds.isEmpty
            ? Future.value(<String, AttendanceModel>{})
            : attRawFuture.then((raw) => _selectAttendanceRecords(raw, appIds)),
        usersFuture,
        workDetailFuture,
        contractFuture,
        workTypeFuture,
        rulesFuture,
      ]);

      final attendanceMap = step2Results[0] as Map<String, AttendanceModel>;
      final userMap = step2Results[1] as Map<String, UserModel>;
      final workDetailTimeMap = step2Results[2] as Map<String, dynamic>;
      final contractStatusMap = step2Results[3] as ContractStatusBatch;
      final workTypeMap = step2Results[4] as Map<String, BusinessWorkTypeModel>;

      if (!mounted || loadGen != _loadGen) return;
      setState(() {
        _confirmedWorkers = confirmedWorkers;
        _workerIdMap = {for (final a in confirmedWorkers) a.id: a};
        _attendanceMap = attendanceMap;
        _userMap = userMap;
        _workTypeMap = workTypeMap;
        _workDetailTimeMap = workDetailTimeMap;
        _contractStatusMap = contractStatusMap;
        _closedUnitByWdId = closedDone ? closedNow : null;
        _isLoading = false;
        _snapshotShownAt = null;
        _rebuildStatusCache();
        _rebuildTabWorkers();
      });
      PerfLog.mark('PERF_DLG.att.loaded', () => {
            'sinceMs': _perfSw?.elapsedMilliseconds ?? -1,
            'n': confirmedWorkers.length,
            'closedPending': !closedDone,
          });
      _saveSnapshot();
      // [U304b perf1] 인력 현황(종료 여부)이 아직이면 도착할 때 채운다 — 같은 로드 세대일 때만.
      if (!closedDone) {
        unawaited(closedFuture.then((m) {
          if (!mounted || loadGen != _loadGen) return;
          PerfLog.mark('PERF_DLG.att.closed_units',
              () => {'sinceMs': _perfSw?.elapsedMilliseconds ?? -1, 'ok': m != null});
          if (m == null) return;
          setState(() => _closedUnitByWdId = m);
          _saveSnapshot();
        }));
      }

      // [5B.2A] focused individual mode: 데이터 로드 완료 후 해당 application의 탭으로 이동
      if (_highlightedAppId != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _jumpToFocusedApp());
      }

      debugPrint('✅ 당일명단 로드 완료: ${confirmedWorkers.length}명');
    } catch (e) {
      // 조회 실패를 "근무자 없음"으로 말하지 않는다.
      //
      //   이전에는 여기서 로딩만 끄고 끝냈다. _confirmedWorkers 가 빈
      //   채로 남으니 화면은 '확정된 근무자가 없습니다' 를 띄웠다. 토스트는
      //   사라지고, 그 뒤로는 "오늘 일하는 사람이 없다" 고 단언하는 화면만
      //   남는다 — 실제로는 모르는 상태였다.
      debugPrint('❌ 당일명단 데이터 로드 실패: $e');
      if (!mounted || loadGen != _loadGen) return;
      PerfLog.mark('PERF_DLG.att.failed', () => {'sinceMs': _perfSw?.elapsedMilliseconds ?? -1});
      // 직전 결과는 버린다 — 실패를 이전 값으로 덮지 않는다(기존 실패 화면).
      _snapshotShownAt = null;
      setState(() {
        _isLoading = false;
        _loadError = '근무자 명단을 불러오지 못했습니다.';
      });
      ToastHelper.showError('데이터 로드 실패');
    }
  }

  /// 확정 근무자 조회 (해당 날짜) - 최적화
  Future<List<ApplicationModel>> _getConfirmedWorkersForDate() async {
    // 영업일은 Asia/Seoul 달력 날짜다.
    //   이 쿼리 창만 기기 로컬 자정으로 만들고 아래 비교 키는 KST로 만들면
    //   두 달력이 섞인다 — 비KST 기기에서 창이 통째로 밀려 그 날 확정 근무자가
    //   0명으로 보이거나 하루 어긋난 사람이 잡힌다. 같은 날짜에 대해 창과
    //   비교 키는 반드시 같은 달력에서 나와야 한다.
    final (dateStart, dateEnd) = FormatHelper.kstDayRange(_kstDay);
    // 날짜 비교용 — startDateOnly/endDateOnly와 동일한 UTC-midnight(KST) 포맷
    final dateKeyKst = FormatHelper.toKstDate(_kstDay);
    
    final result = <ApplicationModel>[];
    final seenIds = <String>{};  // 단기/장기 중복 entry 방어

    // ✅ 1+2. 단기/장기 CF 동시 호출 (병렬화)
    // Firestore 보안규칙 PERMISSION_DENIED 근본 해결
    // [R8-P7.1] cap 에서 잘린 것을 전부로 오해하지 않도록 페이징 헬퍼 경유.
    final cfResults = await Future.wait([
      // [R7-P1-2.3] 근태 현황 — 이 화면의 조작 게이트와 같은 canManageWorkers.
      _reads.applicationsPaged({
        'businessId': _selectedBusinessId,
        'workDateGteMs': dateStart.millisecondsSinceEpoch,
        'workDateLtMs': dateEnd.millisecondsSinceEpoch,
        'purpose': FirestoreService.purposeWorkerOperation,
        'limit': 2000,
      }),
      _reads.applicationsPaged({
        'businessId': _selectedBusinessId,
        'type': AppType.longTerm,
        'purpose': FirestoreService.purposeWorkerOperation,
        'limit': 2000,
      }),
    ]);
    final shortTermCFResult = cfResults[0];
    final longTermCFResult = cfResults[1];

    const confirmedStatuses = {AppStatus.confirmed, AppStatus.contractPending};
    for (final e in (shortTermCFResult)) {
      final m = Map<String, dynamic>.from(e as Map);
      final docId = m.remove('id') as String? ?? '';
      final app = ApplicationModel.tryFromMap(m, docId);
      if (app == null) continue;
      if (!confirmedStatuses.contains(app.status)) continue;
      if (app.workDays == null || app.workDays!.isEmpty) {
        if (seenIds.add(app.id)) result.add(app);
      }
    }

    debugPrint('📋 [당일명단] 단기 확정자: ${result.length}명');
    final longTermRaw = List.from(
        longTermCFResult);

    int longTermCount = 0;
    for (final e in longTermRaw) {
      final m = Map<String, dynamic>.from(e as Map);
      final docId = m.remove('id') as String? ?? '';
      final app = ApplicationModel.tryFromMap(m, docId);
      if (app == null) continue;
      if (!confirmedStatuses.contains(app.status)) continue;
      
      // 🔥 퇴사일이 있으면 그 날짜까지만
      final endDate = app.actualResignDate ?? app.workEndDate;

      // 🔥 시작일 계산: desiredStartDate 우선 → confirmedAt → workDate
      DateTime effectiveStartDate = app.desiredStartDate ?? app.workDate;
      if (app.confirmedAt != null && app.desiredStartDate == null) {
        final confirmedDate = FormatHelper.toKstDate(app.confirmedAt!);
        if (confirmedDate.isAfter(FormatHelper.toKstDate(app.workDate))) {
          effectiveStartDate = confirmedDate;
        }
      }

      // 기간 체크 (시간 제거하고 날짜만 비교)
      final startDateOnly = FormatHelper.toKstDate(effectiveStartDate);

      if (endDate != null) {
        final endDateOnly = FormatHelper.toKstDate(endDate);
        if (dateKeyKst.isBefore(startDateOnly) || dateKeyKst.isAfter(endDateOnly)) {
          continue;
        }
      } else {
        // 퇴사일 없음 = 오픈 엔드 계약, 시작일 이후는 모두 포함
        if (dateKeyKst.isBefore(startDateOnly)) {
          continue;
        }
        // 퇴사/계약해지 승인 완료 근무자 제외
        if (app.isTerminationApproved) continue;
      }

      // 🔥 휴무일 체크 - 휴무일이면 제외
      if (app.isLeaveDateOn(dateKeyKst)) continue;

      // extraWorkDates 우선 확인 — 추가 근무 승인일은 정규 요일 외에도 포함
      final isExtraWorkDay = app.isExtraWorkDateOn(dateKeyKst);
      // 요일 체크 — workDays가 없으면 요일 불문 포함 (스케줄 미지정 고정근무자)
      final dayWeekday = FormatHelper.weekday(dateKeyKst);
      if (isExtraWorkDay || app.workDays == null || app.workDays!.isEmpty || app.workDays!.contains(dayWeekday)) {
        if (seenIds.add(app.id)) {
          result.add(app);
          longTermCount++;
        }
      }
    }
    
    debugPrint('📋 [당일명단] 장기 확정자: $longTermCount명');
    debugPrint('📋 [당일명단] 총 확정자: ${result.length}명');

    return result;
  }

  /// 출근 기록 조회
  ///
  /// applicationIds를 받지만 whereIn 필터로 사용하지 않는다.
  /// 대신 businessId + workDate 범위 쿼리로 당일 사업장 전체 출근 기록을 한 번에 가져온다.
  /// 이유: whereIn은 최대 30개 제한이 있어 N+1 문제를 유발할 수 있고,
  ///       당일 한 사업장의 출근 기록은 수십~수백 건 수준으로 단일 쿼리가 더 효율적이다.
  ///       applicationIds는 결과가 빈 경우 조기 반환을 위한 가드 조건으로만 사용된다.
  ///
  /// 야간 단기근무자 당일명단 미반영:
  ///   근무자 앱은 work.workDate(어제) 기준으로 attendance docId를 생성하므로,
  ///   오늘 자정 이후 퇴근하는 야간 단기근무자는 workDate가 전날로 저장됨.
  ///   쿼리 범위를 전날(dateStart - 1일)부터 오늘 자정까지로 확장하여 이를 포함함.
  Future<Map<String, AttendanceModel>> _getAttendanceRecords(
    List<String> applicationIds,
  ) async {
    if (applicationIds.isEmpty) return {};
    final cfItems = await _fetchAttendanceItems();
    return _selectAttendanceRecords(cfItems, applicationIds);
  }

  /// [U304b perf1] 근태 원천만 읽는다(명단과 무관 — 사업장·날짜 창만 필요). 고르기는 [_selectAttendanceRecords].
  Future<List<Map<String, dynamic>>> _fetchAttendanceItems() {
    // 근태 조회 창도 KST 영업일 기준으로 만든다.
    //   서버는 workDate를 KST 자정 instant로 저장하므로 기기 로컬 자정으로
    //   창을 만들면 비KST 기기에서 하루가 밀린다.
    final (dateStart, dateEnd) = FormatHelper.kstDayRange(_kstDay);
    // 전날 야간 단기근무자 포함: workDate 조회 범위를 전날부터 시작
    final queryRangeStart = dateStart.subtract(const Duration(days: 1));

    // CF 경유: callableGetAdminAttendances (Admin SDK 서버사이드 권한 검증)
    return _reads.adminAttendances(
      businessId: _selectedBusinessId ?? '',
      startMs: queryRangeStart.millisecondsSinceEpoch,
      endMs: dateEnd.millisecondsSinceEpoch,
    );
  }

  /// 근태 원천 → 이 명단 행의 근태(행 ↔ (applicationId, KST 근무일)).
  Map<String, AttendanceModel> _selectAttendanceRecords(
    List<Map<String, dynamic>> cfItems,
    List<String> applicationIds,
  ) {
    final attendances = <AttendanceModel>[];
    for (final e in cfItems) {
      final m = Map<String, dynamic>.from(e as Map);
      final id = m.remove('id') as String? ?? '';
      // [ATTENDANCE-UNKNOWN-DEST.28] status 가 없는 근태를 fromMap 기본값('absent')으로 읽어 결근 →
      //   '처리완료' 탭에 두었다. 통계는 같은 문서를 '근태 확인 필요'라 안내한다 — 같은 판정을 쓴다.
      m['status'] = AttendanceModel.displayStatusOfRaw(m['status']);
      final attendance = AttendanceModel.tryFromMap(m, id);
      if (attendance == null) continue;
      attendances.add(attendance);
    }

    // [N7 · D296-ATT-01] 명단 행 ↔ 근태 = (applicationId, KST 근무일). 장기(같은 applicationId 여러 날)는 그 날 근태만,
    //   전날 근태는 하루짜리(단기) 야간에만 — 예전 '전날 기록이 오늘 명단에 섞이지 않도록 필터'는 단기에만 성립했다
    //   (장기 전날 자동 노쇼가 오늘 행 '노쇼'로 보이고 노쇼취소가 어제 근태에 적용된 DEV 실측).
    return selectRosterDayAttendance(
      attendances: attendances,
      rosterAppIds: applicationIds.toSet(),
      multiDayAppIds: _multiDayAppIds,
      kstDay: _kstDay,
    );
  }

  /// 업무유형 정보 조회
  Future<Map<String, BusinessWorkTypeModel>> _getWorkTypeInfo() async {
    final Map<String, BusinessWorkTypeModel> workTypeMap = {};
    
    if (_selectedBusinessId == null) return workTypeMap;

    try {
      final docs = await _reads.workTypeDocs(_selectedBusinessId!);

      for (final e in docs.entries) {
        final workType = BusinessWorkTypeModel.tryFromMap(e.value, e.key);
        if (workType != null) workTypeMap[workType.name] = workType;
      }
    } catch (e) { // err-ok: J14 업무유형은 머리 아이콘 색(장식)만 — 실패 시 기본 색 대체 · 업무 이름·시간은 지원서에서 읽음
      debugPrint('업무유형 조회 실패: $e');
    }

    return workTypeMap;
  }

  // ═══════════════════════════════════════════════════════════
  // 유틸리티 메서드
  // ═══════════════════════════════════════════════════════════

  /// 사용자 표시명 (이름만)
  String _getDisplayName(String uid) {
    final user = _userMap[uid];
    return user?.name ?? '이름 없음';
  }

  /// 성별/나이 표시 문자열
  String _getGenderAge(String uid) {
    final user = _userMap[uid];
    if (user == null) return '';

    final parts = <String>[];
    if (user.age != null) parts.add('${user.age}');
    if (user.gender != null) {
      final genderShort = user.gender == '남성' ? '남' : '여';
      parts.add(genderShort);
    }
    
    // [R7-PRE1A.1] 번호를 이 보조 줄 맨 앞에 둔다 — `(W-014, 30대, 여)`.
    //   당일명단은 현장에서 사람을 호명하며 쓰는 화면이라, 동명이인이 있으면
    //   이름만으로는 누구에게 출근을 찍는지 알 수 없다.
    final withNo = PersonLabel.secondary(user.personNo, parts.join(', '));
    return withNo.isNotEmpty ? '($withNo)' : '';
  }

  /// 확인 문구용 — `김지현(W-014)`. 번호가 없으면 이름만.
  String _getIdentifiedName(String uid) =>
      _userMap[uid]?.nameWithPersonNo ?? '이름 없음';

  /// 캐시된 출퇴근 상태 반환 (build당 260회 호출 방지용)
  Map<String, dynamic> _getAttendanceStatus(ApplicationModel app) {
    return _statusCache[app.id] ?? _computeStatus(app);
  }

  /// 전체 statusCache 재빌드 — _confirmedWorkers/_attendanceMap/_workDetailTimeMap 변경 후 호출
  void _rebuildStatusCache() {
    _statusCache = {
      for (final app in _confirmedWorkers) app.id: _computeStatus(app),
    };
  }

  /// 탭별 근로자 캐시 재빌드 — _rebuildStatusCache() 직후 항상 호출
  void _rebuildTabWorkers() {
    _tabWorkers = List.generate(4, (i) => _workersByTab(i));
  }

  /// [5B.2A/5B.2B] focused mode — 해당 application의 탭으로 이동 + row ensureVisible
  /// initialApplicationId가 속한 탭을 찾아 animateTo.
  /// 탭 전환 완료 후 _scrollToFocusedCard()로 해당 row를 viewport에 표시.
  void _jumpToFocusedApp() {
    if (!mounted || _highlightedAppId == null) return;
    for (int i = 0; i < 4; i++) {
      if (_tabWorkers[i].any((a) => a.id == _highlightedAppId)) {
        if (_currentTabIndex != i) {
          _tabController.animateTo(i);
          setState(() => _currentTabIndex = i);
          // 탭 전환 애니메이션 완료 후 scroll (300ms 정도 여유)
          Future.delayed(const Duration(milliseconds: 350), _scrollToFocusedCard);
        } else {
          // 이미 올바른 탭 — 바로 scroll
          WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToFocusedCard());
        }
        return;
      }
    }
    // 탭에서 못 찾으면 — 이미 완료/제거된 상태. highlight만 유지.
    // [STATS-TO-ATTENDANCE.27] 다른 근무로 옮기지 않고 이유를 한 번 말한다(재조회마다 반복하지 않는다).
    if (!_focusMissReported) {
      _focusMissReported = true;
      ToastHelper.showWarning('선택한 근무를 이 날짜 명단에서 찾지 못했어요. 취소·삭제됐거나 명단에 없는 근무일 수 있어요');
    }
  }

  bool _focusMissReported = false;

  /// [5B.2B] _focusedCardKey를 통해 해당 row를 viewport에 보이게 scroll
  void _scrollToFocusedCard() {
    if (!mounted || _highlightedAppId == null) return;
    final ctx = _focusedCardKey.currentContext;
    if (ctx != null) {
      Scrollable.ensureVisible(
        ctx,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOut,
        alignment: 0.2, // 상단 20% 위치에 표시 (완전 상단보다 맥락 있게)
      );
    }
  }

  /// 출퇴근 상태 실제 계산 (UI 레벨 — DB status와 별개)
  Map<String, dynamic> _computeStatus(ApplicationModel app) {
    final attendance = _attendanceMap[app.id];
    final expectedStart = WorkDetailHelper.effectiveStart(app, _workDetailTimeMap);
    final expectedEnd   = WorkDetailHelper.effectiveEnd(app, _workDetailTimeMap);

    // 노쇼
    // presentation-ok: J31 문구·색 = 근태 표(노쇼) · 아이콘만 이 명단 행 전용
    if (attendance?.status == AttendanceModel.statusNoShow) {
      final p = StatusPresentations.ofAttendance(AttendanceModel.statusNoShow);
      return {
        'status': 'noshow',
        'color': p.solid,
        'icon': Icons.cancel,
        'text': p.label,
        'timeText': null,
        'isPast': false,
      };
    }

    // [P2-귀책] 출근 확인 필요 — 처리 대상(상태 키 'pending' 그대로: 출근 입력·노쇼 지정 행동이 같은 길로 열린다) ·
    //   문구·색은 근태 표(노쇼·미출근으로 단정하지 않는다).
    if (attendance?.status == AttendanceModel.statusNoShowReview) {
      final p = StatusPresentations.ofAttendance(AttendanceModel.statusNoShowReview);
      return {
        'status': 'pending',
        'color': p.solid,
        'icon': Icons.help_outline,
        'text': p.label,
        'timeText': null,
        'isPast': false,
      };
    }

    // 퇴근 완료
    if (attendance?.checkOut != null) {
      final checkInDisplay = attendance!.checkIn != null
          ? _trimSeconds(attendance.checkIn!)
          : '-';
      final timeText = '$checkInDisplay ~ ${_trimSeconds(attendance.checkOut!)}';

      // 조퇴 판단 — 출근 시간 기준으로 익일 자정 넘김 보정
      final isEarly = AttendanceStatusHelper.isEarlyLeave(
          attendance.checkOut!, expectedEnd, checkIn: attendance.checkIn);

      // 송금 완료 (transferred) — 최종확정보다 우선 표시
      // presentation-ok: J31/J32 문구·색 = 급여 표('이체 완료' · success) · 아이콘만 이 명단 행 전용
      if (attendance.wageStatus == AttendanceModel.wageTransferred) {
        final p = StatusPresentations.ofWage(AttendanceModel.wageTransferred);
        return {
          'status': 'transferred',
          'color': p.solid,
          'icon': Icons.check_circle_outline,
          'text': p.label,
          'timeText': timeText,
          'isPast': false,
        };
      }
      // 최종 확정
      // presentation-ok: J31 '최종확정'은 이 화면의 마감 단계 이름(급여확정→최종확정 두 단계 · A7 §5 목록 밖) · '(조퇴)' 원인 보존 · 색 = 급여 표
      if (attendance.wageStatus == AttendanceModel.wageConfirmed) {
        return {
          'status': 'final_confirmed',
          'color': StatusPresentations.ofWage(AttendanceModel.wageConfirmed).solid,
          'icon': Icons.verified,
          'text': isEarly ? '최종확정(조퇴)' : '최종확정',
          'timeText': timeText,
          'isPast': false,
        };
      }
      // 급여 확정
      // presentation-ok: J31 '급여확정'은 이 화면의 마감 단계 이름(마감 대기 · A7 §5 목록 밖) · '(조퇴)' 원인 보존 · 색 = 급여 표(J32 A7-23 정산 중 warning→neutral)
      if (attendance.wageStatus == AttendanceModel.wageCalculated) {
        return {
          'status': 'wage_confirmed',
          'color': StatusPresentations.ofWage(AttendanceModel.wageCalculated).solid,
          'icon': Icons.paid,
          'text': isEarly ? '급여확정(조퇴)' : '급여확정',
          'timeText': timeText,
          'isPast': false,
        };
      }
      // 조퇴
      if (isEarly) {
        return {
          'status': 'early_leave',
          'color': AppColors.warningDark,
          'icon': Icons.directions_run,
          'text': '조퇴',
          'timeText': timeText,
          'isPast': false,
        };
      }
      // 정상 퇴근 — [5B.2A] Root pill(grey600)과 동일한 neutral 색상으로 통일
      return {
        'status': 'checkout',
        'color': AppColors.grey600,
        'icon': Icons.home,
        'text': '퇴근',
        'timeText': timeText,
        'isPast': false,
      };
    }

    // 출근 완료 (퇴근 미체크)
    if (attendance?.checkIn != null) {
      final isLate = AttendanceStatusHelper.isLate(
        attendance!.checkIn!, expectedStart,
        isNextDay: AttendanceStatusHelper.isNextDayCheckIn(attendance.checkIn!, expectedStart),
      );
      // 과거 날짜이거나 당일 퇴근 예정 시간 초과 → 퇴근 미체크 경고
      final today = _todayKst;
      final isPastDay = _kstDay.isBefore(today);
      bool isOverdue = false;
      if (!isPastDay && expectedEnd.isNotEmpty) {
        final endParts = expectedEnd.split(':');
        if (endParts.length == 2) {
          final endH = int.tryParse(endParts[0]);
          final endM = int.tryParse(endParts[1]);
          if (endH != null && endM != null) {
            final workDay = _kstDay;
            var endAt = Kst.atMinutes(workDay, endH * 60 + endM); // [R6 J27 D5] KST 근무일 + 퇴근 예정(instant)
            final startParts = expectedStart.split(':');
            final startH = int.tryParse(startParts.first) ?? 0;
            final startM = startParts.length > 1 ? (int.tryParse(startParts[1]) ?? 0) : 0;
            if (endH < startH || (endH == startH && endM < startM)) endAt = endAt.add(const Duration(days: 1));
            isOverdue = AppClock.now().isAfter(endAt);
          }
        }
      }
      if (isPastDay || isOverdue) {
        return {
          'status': 'missed_checkout',
          'color': AppColors.error,
          'icon': Icons.logout,
          'text': isLate ? '지각·퇴근 미확인' : '퇴근 미확인', // [R6-B A7-11] 근태 표 이름 '퇴근 미확인'과 같은 말
          'timeText': _trimSeconds(attendance.checkIn!),
          'isPast': true,
        };
      }
      if (isLate) {
        return {
          'status': 'late',
          'color': AppColors.warning,
          'icon': Icons.warning_amber,
          'text': '지각',
          'timeText': _trimSeconds(attendance.checkIn!),
          'isPast': false,
        };
      }
      return {
        'status': 'checkin',
        'color': AppColors.success,
        'icon': Icons.check_circle,
        'text': '출근',
        'timeText': _trimSeconds(attendance.checkIn!),
        'isPast': false,
      };
    }

    // 미출근 — [DEFECT1-ROSTER] 시작 전이면 '출근 전'(근무 탭과 같은 말). 상태 키는 그대로 'pending'.
    final beforeStart = AttendanceStatusHelper.isBeforeShiftStart(
        kstDayKey: _kstDay, scheduledStart: expectedStart, now: AppClock.now());
    return {
      'status': 'pending',
      'color': AppColors.grey500,
      'icon': Icons.schedule,
      'text': beforeStart ? '출근 전' : '미출근',
      'timeText': null,
      'isPast': false,
    };
  }

  /// 상태 우선순위 (낮을수록 상단 — 처리 필요 순)
  int _workerSortPriority(ApplicationModel app) {
    final status = _getAttendanceStatus(app)['status'] as String;
    const p = {
      'pending':         0,  // 미출근
      'missed_checkout': 1,  // 퇴근미체크
      'late':            2,  // 지각
      'checkin':         3,  // 출근 중
      'early_leave':     4,  // 조퇴
      'checkout':        5,  // 퇴근
      'wage_confirmed':  6,  // 급여확정
      'final_confirmed': 7,  // 최종확정
      'transferred':     8,  // 송금완료
      'noshow':          9,  // 노쇼
    };
    return p[status] ?? 10;
  }

  /// 배지 개수/무게 기반 정렬 키 (배지순 모드)
  /// 지각(4) + 연장(3) + 심야(2) + 조퇴(1) 가중치 합산 — 높을수록 상단
  int _badgeWeight(ApplicationModel app) {
    final statusInfo = _getAttendanceStatus(app);
    final attendance = _attendanceMap[app.id];
    if (attendance == null) return 0;

    final effStart = WorkDetailHelper.effectiveStart(app, _workDetailTimeMap);
    final effEnd   = WorkDetailHelper.effectiveEnd(app, _workDetailTimeMap);
    final flags = AttendanceBadgeHelper.compute(
      checkIn:  attendance.checkIn,
      checkOut: attendance.checkOut,
      effStart: effStart,
      effEnd:   effEnd,
      wageDetail: attendance.wageDetail,
    );

    int weight = 0;
    if (flags.isLate)       weight += 4;
    if (flags.isOvertime)   weight += 3;
    if (flags.isNight)      weight += 2;
    if (flags.isEarlyLeave) weight += 1;
    // 처리 필요한 상태도 가중치에 반영
    final status = statusInfo['status'] as String;
    if (status == 'pending')         weight += 16;
    if (status == 'missed_checkout') weight += 12;
    return weight;
  }

  /// "HH:mm:ss" → "HH:mm"  (초 제거)
  String _trimSeconds(String timeStr) {
    final parts = timeStr.split(':');
    if (parts.length < 2) return timeStr;
    return '${parts[0]}:${parts[1]}';
  }

  /// 탭별 근로자 분류
  /// 0=검토(지금 처리 필요), 1=정상, 2=확인(adminConfirmed), 3=완료(급여확정·노쇼·결근)
  ///
  /// [AH-V2-04A] 검토 탭 = AttendanceReviewHelper.requiresReviewNow.
  ///   관리자 Home의 `근태 확인`과 동일한 canonical 판정을 쓴다.
  ///   이전 조건은 근무 시작 전 인원까지 '미출근'으로 검토 탭에 넣어,
  ///   아직 출근할 시간도 안 된 사람에게 노쇼 칩이 열려 있었다.
  ///   결근(absent)은 시스템 확정 결과이므로 검토가 아니라 완료 탭에 둔다.
  List<ApplicationModel> _workersByTab(int tabIndex) {
    const doneUiStatuses = {'transferred', 'final_confirmed', 'wage_confirmed', 'noshow'};
    final now = AppClock.now();
    return _confirmedWorkers.where((app) {
      final s = _getAttendanceStatus(app)['status'] as String;
      final attendance = _attendanceMap[app.id];
      final isDone = doneUiStatuses.contains(s) ||
                     attendance?.wageStatus == AttendanceModel.wageCalculated ||
                     attendance?.wageStatus == AttendanceModel.wageConfirmed ||
                     attendance?.wageStatus == AttendanceModel.wageTransferred ||
                     attendance?.status == AttendanceModel.statusNoShow ||
                     attendance?.status == AttendanceModel.statusAbsent;
      final isAdminConfirmed = attendance?.adminConfirmed == true;
      final needsReview = AttendanceReviewHelper.requiresReviewNow(
        now: now,
        workDate: _kstDay,
        scheduledStart: WorkDetailHelper.effectiveStart(app, _workDetailTimeMap),
        scheduledEnd:   WorkDetailHelper.effectiveEnd(app, _workDetailTimeMap),
        attendance: attendance,
      );
      switch (tabIndex) {
        case 0: return needsReview;
        case 1: return !needsReview && !isDone && !isAdminConfirmed;
        case 2: return isAdminConfirmed && !isDone;
        case 3: return isDone;
        default: return true;
      }
    }).toList();
  }

  /// 통계 계산 — [workers]를 지정하면 해당 목록만 집계 (탭별 통계)
  Map<String, int> _calculateStats({List<ApplicationModel>? workers}) {
    final list = workers ?? _confirmedWorkers;
    int total = list.length;
    int checkedIn = 0;
    int checkedOut = 0;
    int late = 0;
    int earlyArrival = 0;
    int earlyLeave = 0;
    int missedCheckout = 0;
    int noShow = 0;
    int beforeStart = 0; // [DEFECT1-ROSTER] 아직 시작 전 — 미출근으로 세지 않는다
    final now = AppClock.now();

    for (var app in list) {
      final statusMap = _getAttendanceStatus(app);
      final s = statusMap['status'] as String;
      if (s == 'pending' &&
          AttendanceStatusHelper.isBeforeShiftStart(
              kstDayKey: _kstDay,
              scheduledStart: WorkDetailHelper.effectiveStart(app, _workDetailTimeMap),
              now: now)) {
        beforeStart++;
      }
      final attendance = _attendanceMap[app.id];

      switch (s) {
        case 'checkout':
        case 'wage_confirmed':
        case 'final_confirmed':
        case 'transferred':
          checkedIn++;
          checkedOut++;
          break;
        case 'early_leave':
          checkedIn++;
          checkedOut++;
          earlyLeave++;
          break;
        case 'checkin':
          checkedIn++;
          break;
        case 'late':
          checkedIn++;
          late++;
          break;
        case 'missed_checkout':
          checkedIn++;
          missedCheckout++;
          break;
        case 'noshow':
          noShow++;
          break;
      }

      // 조출 카운트 (출근 기록 있고 30분 이상 일찍 찍힌 경우)
      if (attendance?.checkIn != null) {
        final effStart = WorkDetailHelper.effectiveStart(app, _workDetailTimeMap);
        if (AttendanceStatusHelper.isEarlyArrival(attendance!.checkIn!, effStart)) {
          earlyArrival++;
        }
      }
    }

    return {
      'total': total,
      'checkedIn': checkedIn,
      'checkedOut': checkedOut,
      'notCheckedIn': total - checkedIn - noShow - beforeStart,
      'beforeStart': beforeStart,
      'late': late,
      'earlyArrival': earlyArrival,
      'earlyLeave': earlyLeave,
      'missedCheckout': missedCheckout,
      'noShow': noShow,
    };
  }

  // ═══════════════════════════════════════════════════════════
  // BUILD 메서드
  // ═══════════════════════════════════════════════════════════

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dateStr = _dateStr;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        // TextField 포커스 해제 — 배리어 tap(didPop=true)·back(didPop=false) 모두 처리
        FocusScope.of(context).unfocus();
        if (!didPop) {
          Navigator.pop(context, _hasChanges);
        }
      },
      child: AppModalShell(
        children: [
          // 헤더
          _buildHeader(theme, dateStr),

          // 내용 (하단 버튼 포함 — 스크롤 영역 안에 위치)
          Flexible(
            child: _isLoading
                ? (_snapshotShownAt != null && _confirmedWorkers.isNotEmpty
                    ? _buildSnapshotBody(theme)
                    : const LoadingWidget(message: '당일명단 조회 중...'))
                : _loadError != null
                    ? _buildErrorState()
                    : _confirmedWorkers.isEmpty
                        ? _buildEmptyState()
                        : _buildContent(theme),
          ),

          // 선택 인원 확인/취소 고정 바 (선택 + 대상 있을 때만 표시)
          if (!_isLoading && _loadError == null && _selectedIds.isNotEmpty)
            _buildSelectionConfirmBar(theme),

          // 하단 고정 바 (명단 출력 / 급여관리 / 처리현황)
          //   명단을 모르는 상태에서는 그 명단을 전제로 한
          //   동작을 열지 않는다 — 빈 명단을 출력하거나 급여 화면으로
          //   보내면 "없음"을 사실처럼 굳힌다.
          if (!_isLoading && _loadError == null)
            _buildBottomBar(theme),
        ],
      ),
    );
  }

}

/// 컴팩트 통계 칩 데이터 클래스 (내부용)
/// [UI-3] 일괄 근태 행동의 역할 — 단계(출근·퇴근) / 보조(시간 조정) / 위험(리셋).
enum _BatchRole { step, secondary, destructive }

class _StatChip {
  final String label;
  final int count;
  final Color color;
  const _StatChip(this.label, this.count, this.color);
}

/// 당일 명단 직전 결과 — 메모리 보관용 값 묶음(로그아웃 때 지움).
class _AttSnapshot {
  const _AttSnapshot({
    required this.workers,
    required this.multiDayAppIds,
    required this.attendanceMap,
    required this.userMap,
    required this.workTypeMap,
    required this.workDetailTimeMap,
    required this.contractStatusMap,
    required this.closedUnitByWdId,
  });
  final List<ApplicationModel> workers;
  final Set<String> multiDayAppIds;
  final Map<String, AttendanceModel> attendanceMap;
  final Map<String, UserModel> userMap;
  final Map<String, BusinessWorkTypeModel> workTypeMap;
  final Map<String, dynamic> workDetailTimeMap;
  final ContractStatusBatch contractStatusMap;
  final Map<String, bool>? closedUnitByWdId;
}
