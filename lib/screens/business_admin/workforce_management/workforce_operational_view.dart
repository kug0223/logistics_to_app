// lib/screens/business_admin/workforce_management/workforce_operational_view.dart
//
// 근무 탭 운영 화면 — 선택 날짜의 근무 예정 근로자를 보여 주고 근태 처리로 바로 들어간다.
//
// 구성: WeekStrip → DateHeader(일괄 근태) → DailySummaryFilter → WorkGroupSection × N
//   (그리는 부분은 part 파일 workforce_operational_view_sections.dart · 자료 구조는 _types.dart)
//
// 데이터:
//   applications: getConfirmedWorkersByDateAndBusiness (CF)
//   attendances : getAttendanceByDate (CF)
//   summary     : 위 두 결과를 메모리에서 집계 — 따로 조회하지 않는다


import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../business_scope/business_scope.dart';
import '../../../controllers/workforce_controller.dart';
import '../../../models/core/application_model.dart';
import '../../../models/core/attendance_model.dart';
import '../../../models/core/business_model.dart';
import '../../../models/core/user_model.dart';
import '../../../permissions/admin_permissions.dart';
import '../../../providers/user_provider.dart';
import '../../../services/firestore_service.dart';
import '../../../presentation/presentation.dart';
import '../../../services/read_bundle_hub.dart';
import '../../../theme/app_colors.dart';
import '../../../time/time.dart';
import '../../../time/boundary_ticker.dart';
import '../../../utils/dialog_helper.dart';
import '../../../utils/format_helper.dart';
import '../../../utils/perf_log.dart';
import '../../../utils/responsive_helper.dart';
import '../../../utils/text_layout.dart';
import '../../../utils/admin_tab_switcher.dart';
import '../../../utils/toast_helper.dart';
import '../../../widgets/calendar/app_calendar.dart';
import '../../../widgets/common/app_empty_state.dart';
import '../../../widgets/common/loading_widget.dart';
import '../../../presentation/admin_copy_text.dart';
import '../../../presentation/worker_copy_text.dart';

part 'workforce_operational_view_types.dart';
part 'workforce_operational_view_sections.dart';

// ══════════════════════════════════════════════════════════════════
// WorkforceOperationalView
// ══════════════════════════════════════════════════════════════════

class WorkforceOperationalView extends StatefulWidget {
  const WorkforceOperationalView({super.key, this.onBusinessesResolved});

  /// 이 화면이 읽은 사업장 목록(`_ensureBusinesses` 성공 결과)을 머리말에 알려 준다.
  ///   머리말의 사업장 이름 때문에 공고 controller 전체 로드를 기다리지 않게 하기 위해서다.
  final ValueChanged<List<BusinessModel>>? onBusinessesResolved;

  @override
  State<WorkforceOperationalView> createState() =>
      _WorkforceOperationalViewState();
}

class _WorkforceOperationalViewState extends State<WorkforceOperationalView>
    with BoundaryTicker<WorkforceOperationalView> {
  final FirestoreService _firestoreService = FirestoreService();

  // ── 날짜 상태 ──────────────────────────────────────────────────
  DateTime _selectedDay = _today();

  // ── 데이터 상태 ────────────────────────────────────────────────
  List<ApplicationModel> _applications = [];
  /// 근태 ↔ 지원서 연결 — 행과 집계가 같은 결과를 쓴다.
  static const WorkforceAttendanceLink _noLink =
      (byApplicationId: <String, AttendanceModel>{}, unresolvedApplicationIds: <String>{});
  WorkforceAttendanceLink _attLink = _noLink;
  bool _isLoadingData = false;
  String? _loadError;

  /// 관리 중인 사업장이 **하나도 없다.**
  ///
  ///   조회 실패(`_loadError`)도, 오늘 확정자가 0명인 것도 아니다 —
  ///   근무 관리 자체가 아직 시작되지 않은 상태다. 이 둘을 합치면
  ///   신규 관리자에게 `확정 0 / 출근 0 / 미출근 0 / 노쇼 0` 대시보드와
  ///   "오늘 확정된 인력이 없습니다" 가 뜬다 — 운영이 돌아가는데 아무도
  ///   오지 않은 것처럼 읽힌다. NOT_APPLICABLE 을 SUCCESS_ZERO 로 말하지 않는다.
  bool _noBusiness = false;

  // request generation counter — 최신 요청만 state 반영 (AdminStats 동일 패턴)
  // 날짜 A 로드 중 날짜 B 선택 시 늦은 A 응답이 B 화면을 덮는 race 방지
  int _loadDayDataRequestId = 0;

  // ── 필터 상태 (load 시 리셋 안 함 — 날짜 변경 시 all로 초기화) ──
  _SummaryFilter _activeFilter = _SummaryFilter.all;

  // ── 사업장 캐시 ────────────────────────────────────────────────
  //
  // 이 필드 하나가 네 가지 상태를 나눠 가진다. 값의 의미를 흐리면
  //   조회 실패가 "사업장 0개"가 되어 그 아래 모든 화면이 거짓말을 한다.
  //
  //     null + !_businessesStale : NOT_LOADED   (아직 안 읽었다)
  //     비어 있지 않은 목록       : LOADED_NONEMPTY
  //     빈 목록                  : LOADED_EMPTY (성공했고 정말 0개다)
  //     throw                    : ERROR        (캐시에 아무것도 쓰지 않는다)
  //
  //   ERROR 를 LOADED_EMPTY 로 적으면 그 구분이 사라진다.
  List<BusinessModel>? _cachedBusinesses;

  /// 다음 조회에서 캐시를 다시 읽어야 하는가.
  ///
  /// _reload 가 캐시를 즉시 null 로 지우면, 그 직후의 갱신이
  /// 실패했을 때 멀쩡히 갖고 있던 사업장 목록까지 함께 사라진다.
  /// 지우는 대신 stale 로 표시하고, **성공했을 때만** 교체한다.
  bool _businessesStale = false;

  /// 캐시가 어떤 사용자·사업장 범위에서 채워졌는가.
  ///
  /// 갱신 실패 시 이전 캐시를 살려 두기로 했으므로, 그 캐시가
  /// **지금과 같은 범위**의 것인지 확인해야 한다. SubAdmin 이 사업장을 바꾼
  /// 직후 갱신이 실패하면, 키가 없을 때는 이전 사업장 목록이 그대로 남는다.
  String? _cachedBusinessesScope;

  // ── 스크롤 ─────────────────────────────────────────────────────
  final ScrollController _scrollController = ScrollController();

  // ── 사용자 이름 캐시 (P0: UID 직접 노출 방지) ─────────────────
  Map<String, UserModel> _userMap = {};

  // ── 정렬 고정 ─────────────────────────────────────────────────
  // 로드 완료 시 1회 정렬. 실시간 재정렬 금지 (처리 중 row 이동 방지).
  List<_WorkGroup>? _sortedGroups;

  // ── 달력 marker ────────────────────────────────────────────────
  //
  // 어느 날짜에 볼 일이 있는지 날짜를 하나씩
  //   눌러보지 않고도 알 수 있게 한다.
  //
  //   marker의 뜻은 하나다 — "이 날짜에 운영할 근무자가 있다".
  //   판정은 선택 날짜 명단과 **같은 규칙**을 쓴다(getSeatedWorkDatesInRange가
  //   당일 조회와 같은 isLongTermSeatedOnDate를 부른다). 모집 상태(OPEN/FULL/
  //   CLOSED)는 보지 않는다 — 이 탭은 운영 화면이고, FULL은 모집 충족이지
  //   근무 삭제가 아니다.
  //
  //   null = 아직 모름(로딩 전/실패). 빈 Set = 그 범위에 일이 없음.
  //   둘을 구분한다 — dot이 없는 달력은 "일이 없다"로 읽히기 때문이다.
  Set<DateTime>? _workDates;

  /// marker 조회가 실패했는가 — 실패를 "일 없음"으로 그리지 않기 위한 상태.
  bool _markerFailed = false;

  /// 현재 _workDates가 담고 있는 범위의 기준 달(1일). 중복 조회 방지.
  DateTime? _markerRangeAnchor;

  /// marker 요청 세대 — 늦게 온 응답이 최신 범위를 덮지 않도록.
  int _markerRequestId = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        final perf = PerfScreen.begin('PERF_TAB', 'workforce');
        final prefetch = _prefetchFirstEntry(); // 읽기 묶음 — 아래 loader 는 그대로
        final day = _loadDayData(_selectedDay);
        final marker = _loadMarkerRange(_selectedDay);
        // 첫 내용 = 당일 명단 · 완료 = 명단 + 달력 표시 → 남은 미리 받기 버림
        day.whenComplete(() => perf?.first()).ignore();
        Future.wait([day, marker]).whenComplete(() {
          perf?.done();
          prefetch?.release();
        }).ignore();
      }
    });
    // 다른 탭의 mutation을 받는다 — Shell 이 IndexedStack 이라 이 화면은 mount 된 채 남는다.
    //   받지 않으면 Home 에서 확정해도 근무 탭 명단이 그대로다. Home·Jobs 와 같은 dataRevision 구독이다.
    WorkforceController.dataRevision.addListener(_onAdminMutation);
  }

  /// 근무 탭 첫 진입 읽기 묶음 — 첫 loader 들이 부를 호출과 **같은 이름·같은 인자**만 넣는다.
  ///   사업장 목록은 callableGetMyBusiness 결과를 기다리지 않고 계정의 관리 사업장 목록으로 미리 짐작한다 —
  ///   짐작이 틀리면 그 항목은 쓰이지 않고(첫 읽기 뒤 release) 원래 개별 호출로 간다(결과 차이 0).
  ReadBundleHandle? _prefetchFirstEntry() {
    final up = context.read<UserProvider>();
    final user = up.currentUser;
    if (user == null) return null;
    final eff = up.effectiveBusinessId;
    final viaDoc = up.isSubAdmin && eff != null;
    if (up.isSubAdmin && eff == null) return null;
    // 관리자 셸은 사장·서브관리자만 연다 — 사장 범위 = 관리 사업장 목록(A1 범위 출처).
    final ids = (viaDoc ? <String>[eff] : AdminScopeSnapshot.fromUserProvider(up).scopeIds).take(5).toList();
    if (ids.isEmpty) return null;
    final dayKey = FormatHelper.kstDayKeyOfCivil(_selectedDay);
    final anchor = DateTime.utc(_selectedDay.year, _selectedDay.month, 1); // [R6 J27 D14] 월 앵커 = 근무일 키
    final start = FormatHelper.kstDayKeyOfCivil(anchor.subtract(const Duration(days: 7)));
    final end = FormatHelper.kstDayKeyOfCivil(
        DateTime.utc(anchor.year, anchor.month + 1, 1).add(const Duration(days: 7)));
    final items = <ReadBundleItem>[
      if (!viaDoc) const ReadBundleItem('callableGetMyBusiness', {}),
    ];
    final derived = <ReadBundleDerived>[];
    for (final id in ids) {
      final roster = ApplicationFirestore.confirmedWorkersParams(date: dayKey, businessId: id)
          .map((p) => ReadBundleItem('callableGetApplicationsByBiz', p))
          .toList();
      items
        ..addAll(roster)
        ..add(ReadBundleItem('callableGetAdminAttendances',
            AttendanceFirestore.adminDayParams(businessId: id, date: dayKey)))
        ..addAll(ApplicationFirestore.seatedRangeParams(start: start, end: end, businessId: id)
            .map((p) => ReadBundleItem('callableGetApplicationsByBiz', p)));
      derived.add(ReadBundleDerived('users:$id', 'workforceUsers', {'businessId': id}, fromItems: roster));
    }
    // 손잡이를 남겨 화면이 먼저 닫히면 dispose 에서 버린다(파생 주입 0).
    return _firstEntryPrefetch = ReadBundleHub.instance.prefetch(items,
        derived: derived,
        perfCall: 'workforce/readBundle',
        onDerived: (d) {
          // 파생 이름은 사업장별 응답이다(personNo 등) — 그 사업장 칸에만 넣는다.
          //   파생 이름 'users:<businessId>' 의 사업장 = 서버 workforceUsers 의 businessId(같은 사업장 명단 원천만 허용).
          for (final e in d.entries) {
            final users = e.value['users'];
            if (users is Map && e.key.startsWith('users:')) {
              _firestoreService.seedUsersBatch(users,
                  businessId: e.key.substring('users:'.length),
                  purpose: FirestoreService.purposeWorkerDirectory);
            }
          }
        });
  }

  /// 첫 진입 읽기 묶음 손잡이 — 첫 읽기가 끝나거나 화면이 닫히면 release.
  ReadBundleHandle? _firstEntryPrefetch;

  /// 자기 화면이 낸 mutation은 이미 자기 성공 콜백이 `_reload()`를 돌렸다.
  void _onAdminMutation() {
    final rev = WorkforceController.dataRevision.value;
    if (rev <= _lastSeenMutationRevision) return;
    _lastSeenMutationRevision = rev;
    if (WorkforceController.lastMutationOrigin ==
        AdminMutationOrigin.workforce) {
      return;
    }
    if (mounted) _reload();
  }

  int _lastSeenMutationRevision = 0;

  @override
  void dispose() {
    WorkforceController.dataRevision.removeListener(_onAdminMutation);
    _firstEntryPrefetch?.release(); // 떠난 화면의 미리 받기·파생 이름 주입을 끝낸다
    _scrollController.dispose();
    super.dispose();
  }

  // ── 시간 경계 재그림 ────────────────────────────────────────────

  /// [P1 · 12-07 기기 점검4] 다음 시간 경계(근무 시작·종료)에 한 번 깨어나는 타이머.
  ///
  ///   행 상태(`_WorkerEntry.attStatus` 의 '근무 중' → '퇴근 미확인')와 출근 전 판정(`_isBeforeStart`)은
  ///   그릴 때마다 지금 시각을 읽는다. 다시 그릴 계기가 없으면 앱을 켜 둔 채 종료 시각을 지나도
  ///   '근무 중'이 남는다(셸은 IndexedStack 이라 탭 재진입도 이 화면을 다시 그리지 않는다).
  ///   경계에서는 서버를 다시 읽지 않고 이미 받은 명단을 새 시각으로 다시 그린다 — 관리자 홈
  ///   `_armBoundaryTimer` 와 같은 방식(매분 polling 0). 정렬은 로드 때 1회 그대로(행 이동 0).
  ///   [B3 · 12-07] 손 타이머 → 공용 [BoundaryTicker](경계 +1초 · 재무장 · dispose 취소 그대로) — 이제 **KST 자정**에도
  ///   깨어나 '어제'/'n일 후' 꼬리처럼 날짜에 기대는 표시를 다시 그린다(서버 다시 읽기 0).
  @override
  DateTime? nextBoundaryAfter(DateTime now) =>
      workforceNextBoundaryAfter(_applications, FormatHelper.kstDayKeyOfCivil(_selectedDay), now);

  // ── 날짜 유틸 ──────────────────────────────────────────────────

  /// 이 화면의 '오늘'은 **KST 날짜**다.
  ///
  ///   기기 날짜를 쓰면 KST 자정 근처에서 `_isToday`/`_isFuture` 가 하루
  ///   어긋나, 시각 비교를 바로잡아도 분기 자체가 틀린 날을 가리킨다.
  ///   [R6 J27 D14] `_selectedDay` 와 같은 **근무일 키 축**(`DateTime.utc(y, m, d)` · 성분 = KST 달력일)으로 돌려준다.
  ///   달력 셀(TableCalendar · 주간 strip)과는 성분(isSameDay)으로 비교하고, 대화상자에 넘기면 그 날 KST 09:00 시각이라
  ///   kstDayRange 해석도 같은 날이다(예전 local 자정은 UTC+13 기기에서 전날로 읽혔다).
  static DateTime _today() => Kst.today();

  bool get _isToday => DateUtils.isSameDay(_selectedDay, _today());
  bool get _isFuture => _selectedDay.isAfter(_today());

  /// 선택 날짜를 포함하는 주의 월요일
  DateTime get _weekMonday {
    return Kst.weekStart(_selectedDay); // [R6 J27 D14] _selectedDay = 근무일 키(Kst.today · Kst.dayOfCivil) → 월요일 키
  }

  // ── 이름 해결 helpers (P0) ────────────────────────────────────

  /// 근로자 표시 이름 — UID 직접 노출 절대 금지
  /// 우선순위: UserModel.displayName → Application.applicantName → '이름 없음'
  String _workerDisplayName(_WorkerEntry worker) {
    final user = _userMap[worker.uid];
    if (user != null) return user.displayName;
    final snapshot = worker.application.applicantName;
    if (snapshot != null && snapshot.isNotEmpty) return snapshot;
    return '이름 없음';
  }

  // ── 근무 시간 display helpers ──────────────────────────────────

  /// 출퇴근 기록 표시 문자열
  /// 출근 있음: "HH:mm 출근" 또는 "HH:mm 출근 · HH:mm 퇴근"
  /// 출근 없음: "HH:mm 출근 예정"
  String _workerTimeText(_WorkerEntry worker) {
    final att = worker.attendance;
    if (att?.checkIn != null) {
      final ci = _hhmmOf(att!.checkIn!);
      if (att.checkOut != null) {
        return '$ci 출근 · ${_hhmmOf(att.checkOut!)} 퇴근';
      }
      return '$ci 출근';
    }
    if (worker.application.startTime.isNotEmpty) {
      return '${_hhmmOf(worker.application.startTime)} 출근 예정';
    }
    return '';
  }

  /// "HH:mm:ss" → "HH:mm" (초 제거)
  String _hhmmOf(String t) {
    final s = t.trim();
    return s.length >= 5 ? s.substring(0, 5) : s;
  }

  // ── 출근 시간 기준 helpers (오늘 날짜 시간 의미론) ────────────

  /// "출근 전/예정" 판단 — 미출근 집계·필터·상태 칩에서 제외해야 하는 경우
  ///
  /// • 미래 날짜 → 항상 true (모든 근로자가 출근 전/예정)
  /// • 오늘 날짜 + scheduled startTime 미경과 → true
  /// • 과거 날짜 → false (미체크인 = 미출근)
  bool _isBeforeStart(ApplicationModel app) {
    if (_isFuture) return true;      // 미래 날짜: 전체 "출근 전/예정"
    if (!_isToday) return false;     // 과거 날짜: 미출근으로 집계
    // 근무 시작은 **KST 벽시계**다 — 서버(`srvShiftStartMsFrom`)와 같이 그 날 KST 자정 + 벽시계로 본다.
    //   `_selectedDay` 는 달력 civil 값이라 성분으로 키를 만든다(`kstDayKeyOfCivil`).
    //
    //   시각을 못 읽으면 false — 시작 전이라고 단정하지 않는다.
    final start = FormatHelper.kstWallClockInstant(
        FormatHelper.kstDayKeyOfCivil(_selectedDay), app.startTime);
    if (start == null) return false;
    return AppClock.now().isBefore(start);
  }

  // ── 데이터 로드 ────────────────────────────────────────────────

  /// 달력에 보이는 범위의 "일 있는 날짜"를 한 번에 가져온다.
  ///
  /// 날짜마다 조회하지 않는다 — 사업장당 두 번만
  /// 읽고 판정은 메모리에서 한다. 주간 strip이 달 경계를 넘나들고 월 달력이
  /// 앞뒤 달 날짜까지 그리므로, 기준 달 앞뒤로 7일씩 넉넉히 덮는다.
  /// [force]는 mutation 후처럼 같은 범위를 다시 받아야 할 때 쓴다.
  Future<void> _loadMarkerRange(DateTime anchorDay, {bool force = false}) async {
    final anchor = DateTime.utc(anchorDay.year, anchorDay.month, 1); // [R6 J27 D14] 월 앵커 = 근무일 키(캐시 키 == 비교도 UTC 끼리)
    if (!force && _markerRangeAnchor == anchor && _workDates != null) return;

    final requestId = ++_markerRequestId;
    // 범위 양 끝은 KST 근무일 키로 넘긴다(`getSeatedWorkDatesInRange` → `kstDayRange`).
    //   `anchor` 는 캐시 키로만 쓴다(내부 비교).
    final start = FormatHelper.kstDayKeyOfCivil(
        anchor.subtract(const Duration(days: 7)));
    final end = FormatHelper.kstDayKeyOfCivil(
        DateTime.utc(anchor.year, anchor.month + 1, 1)
            .add(const Duration(days: 7)));

    try {
      // 사업장 조회도 try 안 — 실패가 빈 목록으로 내려와 아래 "일 없음" 분기를 타지 않게.
      final businesses = await _ensureBusinesses();
      if (!mounted || requestId != _markerRequestId) return;
      if (businesses.isEmpty) {
        // 여기 도달했으면 조회는 성공했고 사업장이 정말 0개다.
        // 달력 마커 쪽에서도 같은 사실을 세운다 —
        //   두 로더 중 무엇이 먼저 끝나든 화면이 같은 말을 하게 한다.
        setState(() {
          _workDates = const <DateTime>{};
          _markerFailed = false;
          _markerRangeAnchor = anchor;
          _noBusiness = true;
        });
        return;
      }

      final sets = await Future.wait(businesses.map((b) =>
          PerfLog.timed('PERF_TAB.call', 'workforce/marker', () => _firestoreService.getSeatedWorkDatesInRange(
            start: start,
            end: end,
            businessId: b.id,
          ))));
      if (!mounted || requestId != _markerRequestId) return;
      setState(() {
        // 현재 사업장 scope 안에서만 합친다 — 다른 사업장 날짜가 섞이지 않는다.
        _workDates = sets.expand((s) => s).toSet();
        _markerFailed = false;
        _markerRangeAnchor = anchor;
        // 사업장이 있다 — SETUP 표면을 내린다.
        _noBusiness = false;
      });
    } catch (e) {
      debugPrint('❌ 근무 날짜 marker 조회 실패: $e');
      if (!mounted || requestId != _markerRequestId) return;
      // 실패를 "일 없음"으로 그리지 않는다 — marker를 숨기고 모른다고 둔다.
      setState(() {
        _workDates = null;
        _markerFailed = true;
        _markerRangeAnchor = null;
      });
    }
  }

  /// 그 날짜에 운영할 근무가 있는가 — 모르면 null.
  bool? _hasWorkOn(DateTime day) {
    final dates = _workDates;
    if (dates == null) return null;
    return dates.contains(FormatHelper.kstDayKeyOfCivil(day));
  }

  Future<void> _loadDayData(DateTime day) async {
    if (!mounted) return;
    // 이 화면의 날짜는 **달력에서 고른 날**(civil day)이다. 조회는 KST 근무일 창을 쓰므로
    //   경계에서 canonical 키로 바꿔 넘긴다.
    final dayKey = FormatHelper.kstDayKeyOfCivil(day);
    // 요청 번호 발급 — 이 함수가 반환하기 전 새 요청이 오면 현재 요청은 stale
    final requestId = ++_loadDayDataRequestId;

    setState(() {
      _isLoadingData = true;
      _loadError = null;
      _activeFilter = _SummaryFilter.all; // 날짜 변경 시 필터 초기화
    });

    try {
      // 사업장 조회도 try 안 — 실패가 빈 목록으로 내려와 _loadError 를 우회하지 않게.
      final businesses = await _ensureBusinesses();
      if (!mounted || requestId != _loadDayDataRequestId) return;
      if (businesses.isEmpty) {
        // 여기 도달했으면 조회는 성공했고 사업장이 정말 0개다.
        // 그 사실을 그대로 들고 간다 — 빈 목록으로만 두면
        //   화면이 이것을 "오늘 확정자 0명"으로 그린다.
        setState(() {
          _applications = [];
          _attLink = _noLink;
          _sortedGroups = [];
          _isLoadingData = false;
          _loadError = null;
          _noBusiness = true;
        });
        armBoundaryTicker();
        return;
      }

      // 사업장이 여러 개인 경우 병렬 조회, 결과 합산. 실패를 올리는 OrThrow 읽기 —
      //   조회 실패와 "근무자 없음"을 다른 화면으로 그린다.
      // 사업장이 생겼다 — SETUP 표면을 반드시 내린다.
      //   여기서 풀지 않으면 첫 사업장 등록 후에도 운영 화면이 돌아오지 않는다.
      if (_noBusiness) _noBusiness = false;

      final appFutures = businesses.map((b) =>
          _firestoreService.getConfirmedWorkersByDateAndBusinessOrThrow(
            date: dayKey,
            businessId: b.id,
          ));
      final attFutures = businesses.map((b) =>
          _firestoreService.getAttendanceByDate(
            businessId: b.id,
            date: dayKey,
          ));

      final results = await Future.wait([
        Future.wait(appFutures),
        Future.wait(attFutures),
      ]);

      // 1차 stale guard — application/attendance fetch 이후
      if (!mounted || requestId != _loadDayDataRequestId) return;

      final apps = (results[0] as List<List<ApplicationModel>>)
          .expand((l) => l)
          .toList();
      final atts = (results[1] as List<List<AttendanceModel>>)
          .expand((l) => l)
          .toList();

      // 근태는 uid 가 아니라 **지원서**에 붙인다 —
      //   행·집계·버튼이 모두 이 한 결과를 쓴다(linkWorkforceAttendances).
      final link = linkWorkforceAttendances(apps, atts);

      // WorkerEntry 생성
      final entries = apps.map((app) => _WorkerEntry(
            application: app,
            attendance: link.byApplicationId[app.id],
            attendanceUnresolved:
                link.unresolvedApplicationIds.contains(app.id),
          ));

      // 업무 그룹 빌드 canonical identity
      // key = businessId|toId|slotId|workDetailId
      // — cross-business / cross-TO / cross-slot / cross-workDetail merge 방지
      final groupMap = <String, _WorkGroup>{};
      for (final entry in entries) {
        final app = entry.application;
        final group = _WorkGroup(
          workType: app.selectedWorkType,
          startTime: app.startTime,
          endTime: app.endTime,
          toTitle: app.toTitle,
          businessName: app.businessName,
          businessId: app.businessId,
          toId: app.toId,
          slotId: app.slotId,
          workDetailId: app.workDetailId,
          isClosedTO: false, // 현재 API 응답에 TO 상태 미포함 → 표시 안 함
          workers: [],
        );
        final gKey = group.key;
        if (groupMap.containsKey(gKey)) {
          groupMap[gKey]!.workers.add(entry);
        } else {
          groupMap[gKey] = group..workers.add(entry);
        }
      }

      // 그룹 내 workers 정렬 (1회) — 첫 로드 시만, 실시간 재정렬 금지
      final groups = groupMap.values.toList()
        ..sort((a, b) => a.startTime.compareTo(b.startTime));
      for (final g in groups) {
        g.workers.sort((a, b) => a.sortPriority.compareTo(b.sortPriority));
      }

      // 사용자 이름 batch 조회 — UID 직접 노출 방지
      // businessId별로 UID를 그룹화하여 CF 권한 검증 통과
      final byBusiness = <String, List<String>>{};
      for (final app in apps) {
        byBusiness.putIfAbsent(app.businessId, () => []).add(app.uid);
      }
      final userMapResults = await Future.wait(
        // 인력 운영 뷰 — displayName만 쓴다.
        byBusiness.entries.map((e) => PerfLog.timed('PERF_TAB.call', 'workforce/users', () => _firestoreService.getUsersBatch(
          e.value.toSet().toList(),
          businessId: e.key,
          purpose: FirestoreService.purposeWorkerDirectory,
        ))),
      );
      final resolvedUsers = <String, UserModel>{};
      for (final m in userMapResults) {
        resolvedUsers.addAll(m);
      }

      // 2차 stale guard — getUsersBatch 이후, setState 직전
      if (!mounted || requestId != _loadDayDataRequestId) return;
      setState(() {
        _applications = apps;
        _attLink = link;
        _sortedGroups = groups;
        _userMap = resolvedUsers;
        _isLoadingData = false;
      });
      armBoundaryTicker();
    } catch (e) {
      debugPrint('❌ [WorkforceOperationalView] 데이터 로드 실패: $e');
      // stale error가 최신 날짜 화면을 덮지 않도록 guard
      if (!mounted || requestId != _loadDayDataRequestId) return;
      setState(() {
        _isLoadingData = false;
        _loadError = '데이터를 불러오지 못했습니다. 다시 시도해 주세요.';
      });
    }
  }

  Future<void> _reload() async {
    // 지우지 않고 stale 로 표시한다 — 갱신이 실패해도 이전에
    //   정상으로 읽어 둔 사업장 목록은 남아야 한다.
    _businessesStale = true;
    // marker도 같은 mutation에서 갱신한다 —
    //   확정 한 건으로 그 날짜에 일이 생겼는데 달력만 예전 그대로면
    //   marker와 목록이 서로 다른 현실이 된다. 새 listener는 만들지 않고
    //   기존 refresh 경로에 얹는다.
    await Future.wait([
      _loadDayData(_selectedDay),
      _loadMarkerRange(_selectedDay, force: true),
    ]);
  }

  /// 사업장 목록을 확보한다. **조회 실패는 throw 한다.**
  ///
  /// 이 화면의 모든 조회가 이 목록을 전제로 돈다. 실패를 빈 목록으로
  /// 바꿔 돌려주면 그 아래 전부가 "근무자 0 / 근무 없음 / 오늘 일정 없음"이 되고,
  /// 이 화면이 이미 갖고 있는 _loadError·_markerFailed 는 한 번도 서지 않는다.
  /// 호출부는 자기 자리에 맞는 오류 표현을 쓴다 — 삼키지 않는다.
  Future<List<BusinessModel>> _ensureBusinesses() async {
    final up = context.read<UserProvider>();
    final uid = up.currentUser?.uid;
    // 로그인 정보가 없는 것은 조회 실패가 아니다 — 읽을 대상 자체가 없다.
    if (uid == null) return const [];

    final effectiveBizId = up.effectiveBusinessId;
    // 캐시가 지금과 같은 범위의 것일 때만 쓸 수 있다.
    final scope = '$uid|${up.isSubAdmin}|$effectiveBizId';
    final cached =
        _cachedBusinessesScope == scope ? _cachedBusinesses : null;
    if (cached != null && !_businessesStale) return cached;

    // 진행 중인 같은 조회에 올라탄다 — initState 의 두 로더(`_loadDayData` · `_loadMarkerRange`)가
    //   같은 프레임에 들어와도 `getMyBusinessOrThrow` 는 한 번만 나간다(캐시는 await 뒤에야 채워진다).
    //   두 호출자가 같은 성공·같은 실패를 본다.
    final inFlight =
        _inFlightScope == scope ? _inFlightBusinesses : null;
    if (inFlight != null) return inFlight;

    final future = PerfLog.timed('PERF_TAB.call', 'workforce/businesses', () => _fetchBusinesses(scope, cached));
    _inFlightScope = scope;
    _inFlightBusinesses = future;
    try {
      return await future;
    } finally {
      // 같은 scope 의 내 요청일 때만 치운다 — 늦게 끝난 옛 요청이 새 요청을
      // 지우지 않게.
      if (identical(_inFlightBusinesses, future)) {
        _inFlightBusinesses = null;
        _inFlightScope = null;
      }
    }
  }

  /// 같은 scope 로 이미 나가 있는 조회. 두 로더가 같은
  /// 프레임에서 깨어날 때 하나로 접는다.
  Future<List<BusinessModel>>? _inFlightBusinesses;
  String? _inFlightScope;

  Future<List<BusinessModel>> _fetchBusinesses(
      String scope, List<BusinessModel>? cached) async {
    final up = context.read<UserProvider>();
    final uid = up.currentUser?.uid;
    if (uid == null) return const [];
    final effectiveBizId = up.effectiveBusinessId;

    List<BusinessModel> result;
    try {
      if (up.isSubAdmin && effectiveBizId != null) {
        final biz =
            await _firestoreService.getBusinessByIdOrThrow(effectiveBizId);
        // null 은 "그 사업장이 없다"는 뜻이다 — 읽기 실패는 위에서 throw 됐다.
        result = biz != null ? [biz] : const [];
      } else {
        result = await _firestoreService.getMyBusinessOrThrow(uid);
      }
    } catch (e) {
      debugPrint('❌ [Workforce] 사업장 조회 실패: $e');
      // 이전에 정상으로 읽어 둔 목록이 있으면 그것을 지키고
      //   계속 쓴다. 갱신에 실패했다고 실재하는 사업장을 없애지 않는다.
      if (cached != null) {
        if (mounted) {
          ToastHelper.showWarning('사업장 ${WorkerCopyText.staleShown}');
        }
        return cached;
      }
      // 첫 로드에서 실패했으면 아무것도 캐시하지 않고 그대로 올린다.
      rethrow;
    }

    // 성공했을 때만 캐시를 교체한다. 빈 목록도 여기서는 정상 결과다.
    _cachedBusinesses = result;
    _cachedBusinessesScope = scope;
    _businessesStale = false;
    if (mounted) widget.onBusinessesResolved?.call(result);
    return result;
  }

  // ── Summary 집계 (in-memory, 신규 query ZERO) ──────────────────

  int get _totalScheduled => _applications.length;

  // 집계도 행과 **같은 연결**(지원서 기준)을 쓴다.
  //   근태를 특정할 수 없는 근무(unresolved)는 출근·미출근 어느 쪽에도 세지
  //   않는다 — 모르는 것을 미출근으로 말하지 않는다.
  bool _isUnresolved(ApplicationModel app) =>
      _attLink.unresolvedApplicationIds.contains(app.id);

  int get _checkedInCount => _applications.where((app) {
        if (_isUnresolved(app)) return false;
        final att = _attLink.byApplicationId[app.id];
        if (att == null) return false;
        return att.checkInAt != null &&
            att.status != AttendanceModel.statusNoShow;
      }).length;

  int get _notCheckedInCount => _applications.where((app) {
        if (_isUnresolved(app)) return false;
        final att = _attLink.byApplicationId[app.id];
        // 이미 출근한 경우 제외
        if (att?.checkInAt != null) return false;
        // 노쇼 제외
        if (att?.status == AttendanceModel.statusNoShow) return false;
        // 출근 전/예정인 경우 → 미출근 집계 제외 (_isBeforeStart가 미래/오늘 모두 처리)
        if (_isBeforeStart(app)) return false;
        return true;
      }).length;

  // 그 날 명단의 근무 중 노쇼로 마감된 것 — 명단에 없는 근태는 세지 않는다.
  int get _noShowCount => _applications.where((app) {
        if (_isUnresolved(app)) return false;
        return _attLink.byApplicationId[app.id]?.status ==
            AttendanceModel.statusNoShow;
      }).length;

  // ── 필터 적용 ──────────────────────────────────────────────────

  List<_WorkGroup> get _filteredGroups {
    final groups = _sortedGroups ?? [];
    if (_activeFilter == _SummaryFilter.all) return groups;
    return groups
        .map((g) {
          final filtered = g.workers.where((w) {
            switch (_activeFilter) {
              case _SummaryFilter.checkedIn:
                return w.attStatus == _AttStatus.present ||
                    w.attStatus == _AttStatus.late ||
                    w.attStatus == _AttStatus.missedCheckout ||
                    w.attStatus == _AttStatus.checkedOut;
              case _SummaryFilter.notCheckedIn:
                // 출근 전/예정 근로자 (오늘 미경과·미래 날짜)는 미출근 필터 제외
                if (w.attStatus == _AttStatus.notCheckedIn &&
                    _isBeforeStart(w.application)) {
                  return false;
                }
                return w.attStatus == _AttStatus.notCheckedIn ||
                    w.attStatus == _AttStatus.absent ||
                    w.attStatus == _AttStatus.review;
              case _SummaryFilter.noShow:
                return w.attStatus == _AttStatus.noShow;
              case _SummaryFilter.all:
                return true;
            }
          }).toList();
          if (filtered.isEmpty) return null;
          return _WorkGroup(
            workType: g.workType,
            startTime: g.startTime,
            endTime: g.endTime,
            toTitle: g.toTitle,
            businessName: g.businessName,
            businessId: g.businessId,
            toId: g.toId,
            slotId: g.slotId,
            workDetailId: g.workDetailId,
            isClosedTO: g.isClosedTO,
            workers: filtered,
          );
        })
        .whereType<_WorkGroup>()
        .toList();
  }

  // ══════════════════════════════════════════════════════════════
  // BUILD
  // ══════════════════════════════════════════════════════════════

  @override
  Widget build(BuildContext context) {
    // 공고 controller 를 기다리지도 구독하지도 않는다 — 근무 명단·달력은 자기 조회
    //   (_ensureBusinesses → 날짜 명단)로 그리고, 머리말 사업장 이름도 그 결과로 넘긴다(onBusinessesResolved).

    final bottom = MediaQuery.paddingOf(context).bottom;

    // 사업장이 0개면 **운영 화면을 그리지 않는다.**
    //   날짜 스트립·확정/출근/미출근/노쇼 칩은 "운영이 돌아가는 중"을 전제한
    //   표면이다. 그 위에 0을 얹으면 아무도 오지 않은 날처럼 읽힌다.
    //   여기서 말해야 할 것은 수치가 아니라 **아직 시작되지 않았다**는 사실이다.
    if (_noBusiness) {
      return _buildNoBusinessState();
    }

    // [P1] 당겨서 새로 고침 — 그 날 명단·근태·달력 표시를 다시 읽고 지금 시각으로 다시 그린다(_reload).
    //   자기 controller 를 가진 목록이라 AlwaysScrollable 을 직접 붙인다 — 내용이 짧아도 당기기가 발동한다.
    return RefreshIndicator(
      onRefresh: _reload,
      child: CustomScrollView(
      controller: _scrollController,
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        SliverToBoxAdapter(child: _buildWeekStrip()),
        SliverToBoxAdapter(child: _buildDateHeader()),
        SliverToBoxAdapter(child: _buildSummaryFilter()),
        const SliverToBoxAdapter(
          child: Divider(height: 1, color: AppColors.grey100),
        ),
        // hasScrollBody:false — 남은 높이가 내용보다 작아도 내용 높이까지 늘어나 스크롤로 닿는다(넘침 방지).
        if (_isLoadingData)
          const SliverFillRemaining(
            hasScrollBody: false,
            child: Center(child: LoadingWidget(message: '근무 인력을 불러오는 중...')),
          )
        else if (_loadError != null)
          SliverFillRemaining(hasScrollBody: false, child: _buildErrorState())
        else
          _buildSliverWorkerList(),
        if (bottom > 0)
          SliverPadding(padding: EdgeInsets.only(bottom: bottom)),
      ],
      ),
    );
  }

  /// part 파일의 그리는 부분(extension)이 상태를 바꿀 때 쓴다 — setState 는 State 안에서만 부를 수 있다.
  void _rebuild(VoidCallback fn) => setState(fn);

  void _selectDay(DateTime day) {
    final normalized = Kst.dayOfCivil(day); // [R6 J27 D14] 달력 칸(성분) → 근무일 키
    if (DateUtils.isSameDay(normalized, _selectedDay)) return;
    setState(() => _selectedDay = normalized);
    _loadDayData(normalized);
  }

  Future<void> _openMonthCalendar() async {
    await DialogHelper.showSheet<DateTime>(
      context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) => _MonthCalendarSheet(
          initialDay: _selectedDay,
          // 주간 strip과 같은 집합을 넘긴다 — 시트가 따로 조회하지 않는다.
          workDates: _workDates,
          onMonthChanged: (anchor) async {
            await _loadMarkerRange(anchor);
            if (ctx.mounted) setSheetState(() {});
          },
          onDaySelected: (day) {
            Navigator.of(ctx).pop();
            // 다른 주면 WeekStrip 주간도 이동
            _selectDay(day);
          },
        ),
      ),
    );
  }

  // ── Date Header ────────────────────────────────────────────────

  Widget _buildDateHeader() {
    final theme = Theme.of(context);
    final month = _selectedDay.month;
    final day = _selectedDay.day;
    final weekday = FormatHelper.weekday(_selectedDay);

    String dateLabel;
    String? suffixLabel;
    if (_isToday) {
      dateLabel = '오늘 · $month월 $day일 $weekday요일';
    } else {
      dateLabel = '$month월 $day일 $weekday요일';
      final diff = _selectedDay.difference(_today()).inDays;
      if (diff == 1) {
        suffixLabel = '내일';
      } else if (diff == -1) {
        suffixLabel = '어제';
      } else if (diff > 0) {
        suffixLabel = '$diff일 후';
      }
    }

    final padL = ResponsiveHelper.spacing(context, 16);
    final padR = ResponsiveHelper.spacing(context, 12);
    final date = Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 6,
              children: [
                // 큰 글자에서 숫자·단위가 끊기지 않게 구분점 뒤·낱말 사이에서만 줄바꿈.
                Text(
                  TextLayout.phrases(dateLabel),
                  semanticsLabel: dateLabel,
                  style: TextStyle(
                    fontSize: ResponsiveHelper.getFontSize(context, 14),
                    fontWeight: _isToday ? FontWeight.w700 : FontWeight.w500,
                    color: _isToday ? theme.primaryColor : AppColors.textPrimary,
                  ),
                ),
                if (suffixLabel != null)
                  Text(
                    suffixLabel,
                    style: TextStyle(
                      fontSize: ResponsiveHelper.getFontSize(context, 12),
                      color: AppColors.grey500,
                    ),
                  ),
              ],
            );
    final actions = <Widget>[
          // 일괄 근태 처리 — 미래 날짜: 숨김
          if (!_isFuture)
            _buildBatchButton(theme),
          // 지원자 보기 버튼
          const SizedBox(width: 6),
          _buildIconButton(
            icon: Icons.people_outline,
            tooltip: '지원자 명단',
            onTap: _openApplicantsDialog,
          ),
          // 고정 근로자 관리
          // read가 아니라 구독이다 — 권한이 회수되면
          //   누를 수 없는 버튼을 남기지 않는다.
          // 4상태를 구독한다 — 전송 상태만 바뀌는
          //   전이도 선택값을 바꿔 여기까지 닿는다.
          // [R6 J11·J20] 진입 버튼 = 지금 보는 사업장(focus) 기준 · 실제 열 사업장의 권한은 연 뒤 대상으로 다시 확인한다.
          if (context.select<UserProvider, PermissionCheck>(
                  (p) => AdminPermissions.fromUserProvider(p).checkFocus(Perm.manageWorkers)) ==
              PermissionCheck.allowed)
            _buildIconButton(
              icon: Icons.settings_outlined,
              tooltip: '고정 근로자',
              onTap: _openFixedWorkerManagement,
            ),
    ];
    // 한 줄에 다 들어가지 않으면(큰 글자) 날짜를 첫 줄 전체 폭에, 행동을 둘째 줄 오른쪽에 둔다 —
    //   날짜가 행동에 밀려 여러 줄로 갇히지 않게.
    //   320 = 배율 1.0 에서 날짜(약 150)·일괄 근태·두 아이콘(각 48)·간격을 한 줄에 두는 폭.
    final oneRow = TextLayout.fits(
        context, MediaQuery.sizeOf(context).width - padL - padR, 320);

    return Container(
      color: AppColors.surface,
      padding: EdgeInsets.fromLTRB(
        padL,
        ResponsiveHelper.spacing(context, 10),
        padR,
        ResponsiveHelper.spacing(context, 10),
      ),
      child: oneRow
          ? Row(
              children: [
                Expanded(child: date),
                const SizedBox(width: 8),
                ...actions,
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                date,
                SizedBox(height: ResponsiveHelper.spacing(context, 6)),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: actions,
                ),
              ],
            ),
    );
  }

  Widget _buildBatchButton(ThemeData theme) {
    // 누르는 자리 48×48 이상 — 둘레의 빈 곳도 같은 동작을 받는다(opaque).
    return GestureDetector(
      onTap: _openAttendanceDialog,
      behavior: HitTestBehavior.opaque,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
        child: Center(
          widthFactor: 1,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: theme.primaryColor,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              '일괄 근태',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: AppColors.textOnDark,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildIconButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    // 누르는 자리 48×48 이상.
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(6),
              child: Icon(icon, size: 20, color: AppColors.grey500),
            ),
          ),
        ),
      ),
    );
  }

  // ── Dialog 진입 ────────────────────────────────────────────────

  Future<void> _openAttendanceDialog() async {
    // 조회 실패를 '등록된 사업장이 없습니다'로 말하지 않는다.
    final List<BusinessModel> businesses;
    try {
      businesses = await _ensureBusinesses();
    } catch (e) {
      debugPrint('❌ 사업장 조회 실패: $e');
      if (mounted) ToastHelper.showError('사업장 정보를 불러올 수 없습니다');
      return;
    }
    if (!mounted) return;
    if (businesses.isEmpty) {
      ToastHelper.showWarning('등록된 사업장이 없습니다');
      return;
    }
    // [R6 J11 D8] 대상 없는 일괄 근태 — 공통 규칙(지금 보는 사업장 → 단일 → 선택 시트 · 취소면 열지 않음).
    final changed = await AdminScopedDialogs.openAttendance(
      context,
      date: _selectedDay,
      businesses: businesses,
    );
    if (changed == true && mounted) _reload();
  }

  Future<void> _openAttendanceDialogForWorker(_WorkerEntry worker) async {
    // focused individual mode — worker의 applicationId를 전달해 해당 탭으로 자동 이동 + 행 강조
    // 조회 실패를 '등록된 사업장이 없습니다'로 말하지 않는다.
    final List<BusinessModel> businesses;
    try {
      businesses = await _ensureBusinesses();
    } catch (e) {
      debugPrint('❌ 사업장 조회 실패: $e');
      if (mounted) ToastHelper.showError('사업장 정보를 불러올 수 없습니다');
      return;
    }
    if (!mounted) return;
    if (businesses.isEmpty) {
      ToastHelper.showWarning('등록된 사업장이 없습니다');
      return;
    }
    // [R6 J11 D9] 대상 = 근무자 지원서의 사업장 + 그 지원서 — 지금 보는 사업장(focus)과 무관 · 여는 것만으로 focus 변경 0.
    final changed = await AdminScopedDialogs.openAttendance(
      context,
      date: _selectedDay,
      targetBusinessId: worker.application.businessId,
      applicationId: worker.application.id,
      businesses: businesses,
    );
    if (changed == true && mounted) _reload();
  }

  Future<void> _openApplicantsDialog() async {
    try {
      final businesses = await _ensureBusinesses();
      if (businesses.isEmpty) {
        if (mounted) ToastHelper.showWarning('등록된 사업장이 없습니다');
        return;
      }
      if (!mounted) return;
      // [R6 J11 D10] 대상 없는 지원 명단 — 공통 규칙(focus → 단일 → 선택 시트 · 취소면 열지 않음).
      final changed = await AdminScopedDialogs.openDayApplicants(
        context,
        date: _selectedDay,
        businesses: businesses,
      );
      if (changed == true && mounted) {
        _reload();
        // 이 _reload는 자기 day data만 갱신한다.
        //   확정·거절·초대는 공고 탭 카운터와 Home staffing에도 영향을 주므로 알린다.
        WorkforceController.notifyDataChanged(
          origin: AdminMutationOrigin.workforce,
        );
      }
    } catch (e) {
      debugPrint('❌ 지원명단 조회 실패: $e');
      if (mounted) ToastHelper.showError('사업장 정보를 불러올 수 없습니다');
    }
  }

  Future<void> _openFixedWorkerManagement() async {
    try {
      final businesses = await _ensureBusinesses();
      if (businesses.isEmpty) {
        if (mounted) ToastHelper.showWarning('등록된 사업장이 없습니다');
        return;
      }
      if (!mounted) return;
      // [R6 J11 D11] 여는 사업장을 공통 규칙(focus → 단일 → 선택 시트)으로 먼저 정하고, **그 사업장**의 권한으로 연다.
      //   확인된 허용에서만 연다 — 모름·오류를 "권한 없음"으로 말하지 않는다(취소면 열지 않음).
      final s = await AdminScopedDialogs.resolveBusiness(context, businesses: businesses);
      if (s == null || !mounted) return;
      final check = AdminPermissions.of(context, listen: false).check(Perm.manageWorkers, s.businessId);
      if (check != PermissionCheck.allowed) {
        ToastHelper.showWarning(check == PermissionCheck.denied
            ? '근로자 관리 권한이 없습니다'
            : '권한 정보를 확인하지 못했습니다. 잠시 후 다시 시도해주세요.');
        return;
      }
      await AdminScopedDialogs.openFixedWorkers(
        context,
        onChanged: _reload,
        targetBusinessId: s.businessId,
        businessIds: s.businessIds,
        businesses: businesses,
        focusDate: _selectedDay,
      );
    } catch (e) {
      debugPrint('❌ 사업장 조회 실패: $e');
      if (mounted) ToastHelper.showError('사업장 정보를 불러올 수 없습니다');
    }
  }
}
