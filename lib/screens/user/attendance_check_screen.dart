import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../presentation/money_format.dart';
import '../../presentation/status_tables.dart' show StatusPresentations;
import '../../models/core/application_model.dart';
import '../../models/core/attendance_model.dart';
import '../../models/core/business_model.dart';
import '../../models/core/employment_contract_model.dart';
import '../../widgets/common/loading_button.dart';
import '../../services/firestore_service.dart';
import '../../services/analytics_service.dart';
import '../../utils/format_helper.dart';
import 'attendance_check_reads.dart';
import 'checkin_contract_gate.dart';
import '../../providers/user_provider.dart';
import '../../utils/beacon_helper.dart';
import '../../utils/location_helper.dart';
import '../../utils/toast_helper.dart';
import '../../utils/network_checker.dart' show NetworkOfflineException;
import '../../utils/dialog_helper.dart';
import '../../widgets/dialogs/schedule_detail_dialog.dart';
import '../../utils/responsive_helper.dart';
import '../../theme/app_colors.dart';
import '../../widgets/common/loading_widget.dart';
import '../../widgets/common/app_page_actions.dart';
import '../../widgets/common/app_page_scaffold.dart';
import '../../widgets/user/pending_contract_bar.dart';
import '../../services/device_integrity_service.dart';
import '../../widgets/common/app_empty_state.dart';
import '../../widgets/dialogs/apply/confirm_cancel_dialog.dart';
import '../../widgets/common/privacy_inline_notice.dart';
import '../../screens/contract/contract_sign_screen.dart';
import '../../utils/text_layout.dart';
import 'user_tab_scope.dart';
import '../../time/time.dart';
import '../../api/api_result.dart';
import '../../widgets/common/api_error_view.dart' show ApiErrorCopy;

part 'attendance_check_screen_actions.dart';
part 'attendance_check_screen_view.dart';

/// 출퇴근 체크 화면
class AttendanceCheckScreen extends StatefulWidget {
  /// [BUSINESS-ARCHIVE] 운영을 종료한 사업장에서는 종료일부터 새로 출근하지 않는다(서버 callableCheckIn 과 같은 판정 —
  /// 서버가 최종 권위다). [12-06] 서버 [ARCHIVE-FUTURE-WORK-FENCE] 와 맞춰 **단기 근무도** 막는다 — 장기는 오늘(KST),
  /// 단기는 저장된 근무일(KST)을 종료일과 비교한다(예전: 장기만 막아 단기는 버튼·위치 확인 뒤 서버가 거절했다).
  /// 이미 출근한 날의 퇴근은 이 판정을 거치지 않는다.
  @visibleForTesting
  static bool closedForNewCheckIn(
      BusinessModel business, ApplicationModel work, DateTime kstToday) {
    final closedAt = business.deactivatedAt;
    if (closedAt == null) return false;
    final day = work.isLongTermApplication ? kstToday : FormatHelper.toKstDate(work.workDate);
    return !day.isBefore(FormatHelper.toKstDate(closedAt));
  }

  /// [SIM-CHECKIN-EARLY] 이 근무의 본인 출근을 서버가 **받기 시작하는 시각**.
  ///
  ///   서버 callableCheckIn 과 같은 식이다(srvCheckInAdmitFromMs) — 근무일(단기: 저장된 KST 근무일,
  ///   장기: 오늘 KST)의 **0시**와 '예정 시작 − earlyWindow(0~120 clamp)' 중 **이른 쪽**.
  ///   [N8 · 대표 11-18 · 판정302] 근무일 당일의 이른 출근은 막지 않는다(찍은 시각에 기준을 적용 —
  ///   earlyWindow 안은 정시, 밖은 조출 단위 인정). 예전 하한(시작 − earlyWindow)은 당일 이른 출근까지 막았다.
  ///   전날로 넘어오는 출근(자정 직후 시작 근무의 유예)만 예전 경계를 쓴다.
  ///   earlyWindow 는 확정 때 고정된 정책 스냅샷에서 읽는다. 스냅샷이 없으면
  ///   서버는 사업장 설정을 보는데 이 화면은 그 값을 갖고 있지 않으므로 null —
  ///   모르는 기준으로 막지 않고 서버 판정에 맡긴다. 시작 시각을 못 읽어도 null.
  @visibleForTesting
  static DateTime? checkInOpensAt(ApplicationModel work, DateTime now) {
    final snap = work.attendancePolicySnapshot;
    if (snap == null) return null;
    final day = work.isLongTermApplication
        ? FormatHelper.toKstDate(now)
        : FormatHelper.toKstDate(work.workDate);
    final start = FormatHelper.kstWallClockInstant(day, work.startTime);
    if (start == null) return null;
    final early = snap.earlyWindow.clamp(0, 120);
    final windowFrom = start.subtract(Duration(minutes: early));
    final dayStart = FormatHelper.kstWallClockInstant(day, '00:00');
    if (dayStart == null) return windowFrom;
    return dayStart.isBefore(windowFrom) ? dayStart : windowFrom;
  }

  /// 위치를 얻지 못한 이유별 안내. 예전 문구는 모든 실패를
  ///   "가짜 GPS 앱을 사용 중이거나 위치 서비스에 문제" 로 말했다.
  @visibleForTesting
  static String fixFailureMessageFor(LocationFixFailure? failure) {
    switch (failure) {
      case LocationFixFailure.timeout:
        return 'GPS 위치를 10초 안에 찾지 못했습니다.\n'
            '창가나 바깥으로 이동해 다시 시도해주세요.';
      case LocationFixFailure.mocked:
        return '가짜 위치(모의 위치) 앱이 켜져 있어\n'
            '출퇴근 위치로 쓸 수 없습니다. 앱을 끄고 다시 시도해주세요.';
      case LocationFixFailure.permission:
        return '위치 권한이 없거나 위치 서비스가 꺼져 있습니다.\n'
            '설정에서 위치를 켜고 다시 시도해주세요.';
      case LocationFixFailure.unavailable:
      case null:
        return 'GPS 위치를 가져올 수 없습니다.\n'
            '위치 서비스 상태를 확인하고 다시 시도해주세요.';
    }
  }

  const AttendanceCheckScreen(
      {super.key, this.reads, this.clock, this.reconfirmResponder});

  /// [SIM-RECONFIRM-ACCESS] 리컨펌 응답의 쓰기 경계. production 은 null →
  ///   `FirestoreService.respondToReconfirm`(callableRespondToReconfirm).
  ///   응답 뒤 카드가 다시 읽힌 원장대로 바뀌는지를 렌더로 확인하기 위한 자리다.
  final Future<bool> Function(String applicationId, String response)?
      reconfirmResponder;

  /// [R7-P2-1 잔여] 목록을 만들 때의 읽기 경계. production 은 null.
  final AttendanceCheckReads? reads;

  /// [R7-P2-1 잔여] "지금"의 출처. production 은 null → `DateTime.now`.
  ///
  ///   시간대 경계를 **기기 조작 없이** 검증하기 위한 자리다. 비-KST 기기를
  ///   흉내 낼 때는 그 기기의 로컬 필드를 가진 시각을 넣는다.
  final DateTime Function()? clock;

  @override
  State<AttendanceCheckScreen> createState() => _AttendanceCheckScreenState();
}

class _AttendanceCheckScreenState extends State<AttendanceCheckScreen> {
  // part 파일의 extension 이 setState 를 부를 수 있게 한다(동작 그대로 · protected 경고 회피).
  @override
  void setState(VoidCallback fn) => super.setState(fn);

  final FirestoreService _firestoreService = FirestoreService();
  late final AttendanceCheckReads _reads =
      widget.reads ?? AttendanceCheckReads.of(_firestoreService);
  DateTime _now() => (widget.clock ?? AppClock.now)();

  List<ApplicationModel> _todayWorks = [];

  /// [SIM-RECONFIRM-ACCESS] **내일** 근무 중 리컨펌 응답을 기다리는 것.
  ///
  ///   서버는 리컨펌 요청을 workDate(KST 자정) 기준 창으로 보낸다 — 10/20 근무면
  ///   10/19 21:00 이다. 그런데 이 화면은 오늘·어제 근무만 실어서, 요청을 받은
  ///   그날 밤에는 응답 버튼이 어디에도 없었다(22:00 관리자 '미응답' 경고가 사실상
  ///   항상 나갔다). 응답 카드만 따로 보여 준다 — 출근 요청 영역(위치·GPS)은
  ///   이 목록에 붙이지 않는다. 내일 근무의 출근은 그날 오늘 근무로 열린다.
  List<ApplicationModel> _upcomingReconfirmWorks = [];
  final Map<String, AttendanceModel?> _attendanceMap = {};

  /// [CONTRACT-BEFORE-CHECKIN] 이번 읽기의 내 계약 목록. null = 읽지 못함(또는 아직 안 읽음)
  ///   — 그때 출근 버튼은 닫힌다. 목록을 다시 읽을 때마다 함께 새로 받는다.
  List<EmploymentContractModel>? _contracts;

  /// [_contracts] 를 읽을 때의 오늘 근무 후보 id. 출근·퇴근 직후 계약 목록을 다시 받지 않는 것은
  ///   후보가 **그때와 같을 때만**이다 — 새 근무가 끼면(그 계약 근거가 이 목록에 없을 수 있다) 기존처럼 새로 읽는다.
  Set<String>? _contractsForWorkIds;
  bool _isLoading = false; // 초기값 false — initState에서 _loadTodayWorks() 첫 호출 시 재진입 방어에 걸리지 않도록

  /// 오늘 근무를 **읽지 못했다**.
  ///
  ///   예전에는 catch 에서 로딩만 끄고 토스트를 띄웠다. `_todayWorks` 는 빈
  ///   채로 남으니 화면이 `오늘 확정된 근무가 없습니다` 를 그렸고, 토스트가
  ///   사라진 뒤에는 **확정된 근무가 있는 사람이 없다고 믿는다** — 그날 출근을
  ///   놓치고 노쇼가 된다. 일정 탭은 이미 같은 구분을 한다(`_loadError`).
  Object? _loadError;

  /// 내 지원서 조회는 200 건 상한(callableGetMyApplications limit 200 · 서버 정렬 없음)이다.
  ///   상한에 닿았으면 오늘 근무가 빠졌을 수 있다 — '오늘 확정된 근무가 없습니다' 로 단정하지 않는다(홈 C287-01 과 같은 판정).
  static const int _kApplicationsReadLimit = 200;
  bool _appsMaybePartial = false;
  bool _isProcessing = false;
  bool _isReconfirming = false;

  /// 출근·퇴근 중 지금 어느 단계인지 — 버튼 글자로 보여 준다.
  ///   예전에는 시간 확인·사업장 읽기 동안 버튼 스피너만 돌아 멈춘 것처럼 보였다.
  String? _stage;

  /// 화면을 비우지 않는 다시 읽기가 진행 중이다(출근·퇴근 직후).
  bool _isQuietRefreshing = false;

  /// 오늘 근무 사업장 문서를 목록 읽기와 함께 **기다리지 않고** 미리 받아 둔다.
  ///   출근·퇴근을 누르면 이 결과를 쓴다(오래됐거나 실패·없음이면 그때 새로 읽는다).
  final Map<String, ({DateTime at, Future<BusinessModel?> future})>
      _businessPrefetch = {};
  final Map<String, ({DateTime at, BusinessModel business})> _businessResolved =
      {};
  static const Duration _businessPrefetchMaxAge = Duration(minutes: 5);

  /// 출근 전 기기 시간 확인용 **서버 시각 표본** — 오늘 출근할 근무가 있을 때 목록을 읽으며
  ///   미리 받아 둔다(누른 뒤 getServerTime 왕복 1 을 줄인다). 쓰는 조건(하나라도 아니면 누를 때 예전 확인을 그대로 한다):
  ///   · 같은 계정(uid) · 이 화면 수명 안 · 앱이 한 번도 화면을 떠나지 않았다(떠나면 버린다 — 시계 설정은 앱을 떠나야 바뀐다)
  ///   · 표본을 받은 지 [_timeSampleMaxAge] 안
  ///   · **서버 시각 + 그 뒤 흐른 시간(monotonic)** 과 지금 기기 시각의 차이가 기존 허용차(5분) 안 — 그 사이 기기 시계를
  ///     바꿨으면 여기서 걸러져 예전 확인으로 간다.
  ///   표본 실패(네트워크·형식)는 '정상' 근거가 아니다(null → 예전 확인 · 그 확인의 '확인 불가 = 허용' 정책은 바꾸지 않는다).
  ///   이 표본으로 '비정상' 판정은 하지 않는다 — 막는 판정은 언제나 누를 때의 서버 확인이다. 서버 시각 기록·근무일 판정은 서버 그대로.
  Future<({int serverMs, Stopwatch since})?>? _timeSample;
  String? _timeSampleUid;
  Stopwatch? _timeSampleAsked;
  static const Duration _timeSampleMaxAge = Duration(minutes: 2);
  AppLifecycleListener? _lifecycle;

  void _discardTimeSample() {
    _timeSample = null;
    _timeSampleUid = null;
    _timeSampleAsked = null;
  }

  void _prefetchServerTime(String uid, List<ApplicationModel> works,
      Map<String, AttendanceModel?> attendance) {
    final sample = _reads.serverTimeMs;
    if (sample == null) return;
    // 출근할 근무가 없으면 묻지 않는다(퇴근·리컨펌은 시간 확인을 쓰지 않는다).
    if (!works.any((w) => !(attendance[w.id]?.hasCheckedIn ?? false))) return;
    final asked = _timeSampleAsked;
    if (_timeSample != null &&
        _timeSampleUid == uid &&
        asked != null &&
        asked.elapsed < _timeSampleMaxAge) {
      return; // 받는 중이거나 아직 쓸 수 있다
    }
    _timeSampleUid = uid;
    _timeSampleAsked = Stopwatch()..start();
    _timeSample = sample().then<({int serverMs, Stopwatch since})?>(
        (ms) => ms == null ? null : (serverMs: ms, since: Stopwatch()..start()),
        onError: (Object e) { // err-ok: J14 null = 미리 받은 표본 없음 — 누를 때 기존 기기 시간 확인(서버 시각 재조회)으로 간다(통과로 접지 않음)
      debugPrint('⚠️ [L38] 서버 시각 미리 받기 실패: $e');
      return null;
    });
  }

  /// 누를 때의 기기 시간 확인 — 미리 받은 표본이 위 조건을 모두 맞으면 그것으로 '정상' 을 확인하고, 아니면 예전 확인.
  ///   받는 중이면 같은 요청을 기다린다(중복 getServerTime 0).
  Future<bool> _deviceTimeValidForTap(String uid) async {
    final pending = _timeSampleUid == uid ? _timeSample : null;
    if (pending != null) {
      final s = await pending;
      if (s != null &&
          mounted &&
          identical(pending, _timeSample) && // 기다리는 사이 앱을 떠나 버려지지 않았다
          s.since.elapsed <= _timeSampleMaxAge &&
          DeviceIntegrityService.withinAllowedDiff(
              s.serverMs + s.since.elapsedMilliseconds, _now().millisecondsSinceEpoch)) {
        return true;
      }
    }
    return DeviceIntegrityService().isDeviceTimeValid();
  }

  void _setStage(String? stage) {
    if (!mounted || _stage == stage) return;
    setState(() => _stage = stage);
  }

  /// [SIM-CHECKIN-EARLY] 아직 열리지 않은 출근 버튼을 그 시각에 다시 그린다.
  Timer? _opensAtTimer;

  /// [DEVICE-MISMATCH-FIX] 화면을 연 채 근무 종료 시각이 지나면 버튼을 닫으러
  ///   그 시각에 한 번 다시 그린다.
  Timer? _shiftEndTimer;

  @override
  void dispose() {
    _opensAtTimer?.cancel();
    _shiftEndTimer?.cancel();
    _lifecycle?.dispose();
    super.dispose();
  }

  void _scheduleShiftEndRebuild(DateTime endsAt) {
    if (_shiftEndTimer?.isActive ?? false) return;
    final wait = endsAt.difference(_now());
    if (wait.isNegative) return;
    _shiftEndTimer = Timer(wait + const Duration(milliseconds: 50), () {
      _shiftEndTimer = null;
      if (mounted) setState(() {});
    });
  }

  /// 가장 먼저 열릴 시각에 한 번 다시 그린다 — 주기 polling 은 두지 않는다.
  void _scheduleOpensAtRebuild(DateTime opensAt) {
    if (_opensAtTimer?.isActive ?? false) return;
    final wait = opensAt.difference(_now());
    _opensAtTimer = Timer(
      wait.isNegative ? Duration.zero : wait + const Duration(milliseconds: 50),
      () {
        _opensAtTimer = null;
        if (mounted) setState(() {});
      },
    );
  }

  @override
  void initState() {
    super.initState();
    // 앱이 화면을 떠나면(백그라운드·잠금·다른 앱) 미리 받은 서버 시각 표본을 버린다.
    _lifecycle = AppLifecycleListener(onStateChange: (s) {
      if (s != AppLifecycleState.resumed) _discardTimeSample();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _loadTodayWorks();
    });
  }

  /// 오늘 확정된 근무 조회
  // finally 블록 없음 — 정상 경로(149행)와 catch(160행) 양쪽에서 _isLoading=false 처리되어 실질 고착 없음
  ///
  /// [quiet] — 출근·퇴근 직후처럼 **이미 보이는 목록을 비우지 않고** 다시 읽는다
  ///   (본문 전체를 로딩 화면으로 바꾸지 않는다). [keepContracts] — 이번 행동이 계약을 바꾸지 않을 때
  ///   이미 읽어 둔 계약 목록을 그대로 쓴다(없으면 기존처럼 새로 읽는다).
  Future<void> _loadTodayWorks({bool quiet = false, bool keepContracts = false}) async {
    if (!mounted) return;
    if (_isLoading || _isQuietRefreshing) return; // [M-2] pull-to-refresh + 체크인 완료 후 자동 재조회 동시 재진입 방어
    if (quiet) {
      _isQuietRefreshing = true;
    } else {
      setState(() => _isLoading = true);
    }
    try {
      await _loadTodayWorksBody(keepContracts: keepContracts);
    } finally {
      if (quiet) _isQuietRefreshing = false;
    }
  }

  Future<void> _loadTodayWorksBody({required bool keepContracts}) async {
    try {
      final userProvider = Provider.of<UserProvider>(context, listen: false);
      final uid = userProvider.currentUser?.uid;

      if (uid == null) {
        ToastHelper.showError('로그인이 필요합니다.');
        if (mounted) setState(() => _isLoading = false);
        return;
      }

      final allApplications = await _reads.myApplications(uid);

      // [R7-P2-1 잔여 · VERIFY-ATTENDANCE-LOCAL-MIDNIGHT]
      //   여기는 `DateTime(today.year, today.month, today.day)` 였다 —
      //   **기기 로컬 자정**이다. 저장된 근무일은 KST 자정 instant 이고
      //   `Timestamp.toDate().toLocal()` 로 읽히므로, 비-KST 기기에서는
      //   그 필드가 KST 날짜와 하루 어긋난다. 그러면 홈이 "퇴근이 남았다"고
      //   보낸 바로 그 근무가 이 목록에서 빠져 **퇴근할 방법이 사라진다.**
      //   날짜 owner(P1-3)의 KST 기준으로 맞춘다 — 같은 날을 두 화면이
      //   같은 이름으로 부른다.
      final today = _now();
      final todayStart = FormatHelper.toKstDate(today);
      // [C-001] yesterday를 루프 밖으로 — 퇴근 완료 필터에서도 사용
      final yesterday = todayStart.subtract(const Duration(days: 1));
      final tomorrow = todayStart.add(const Duration(days: 1));
      final todayWorks = <ApplicationModel>[];
      final upcomingReconfirm = <ApplicationModel>[];

      for (final app in allApplications) {
        if (!AppStatus.confirmedStatuses.contains(app.status)) continue;

        // [SIM-RECONFIRM-ACCESS] 내일 단기 근무 + 응답 대기 리컨펌 → 응답 카드만.
        //   서버 응답 함수가 받는 조건(확정 상태·단기)과 같은 범위다.
        if (!app.isLongTermApplication &&
            app.reconfirmStatus == 'pending' &&
            FormatHelper.toKstDate(app.workDate) == tomorrow) {
          upcomingReconfirm.add(app);
          continue;
        }

        // isLongTermApplication 게터 사용 — applicationType·workDays·workEndDate 3조건 모두 반영
      final isReallyLongTerm = app.isLongTermApplication;

        if (!isReallyLongTerm) {
          // 어제 시작한 야간 근무(자정 이후 퇴근 대기)도 포함
          final wd = FormatHelper.toKstDate(app.workDate);
          if (wd == todayStart || wd == yesterday) {
            todayWorks.add(app);
          }
          continue;
        }

        // isWorkingOnDate: actualResignDate·leaveDates·extraWorkDates·workDays 모두 반영
        if (app.isWorkingOnDate(todayStart)) {
          todayWorks.add(app);
        }
      }

      // 각 근무의 출근 기록 병렬 조회 — 로컬 맵으로 수집 후 한번에 반영
      // (클로저 내 직접 변이 시 부분 실패 때 stale/new 데이터 혼재 방지)
      final tempMap = <String, AttendanceModel?>{};
      // [CONTRACT-BEFORE-CHECKIN] 출근 gate 근거. 실패는 목록 실패로 키우지 않고 null(=모름)로 둔다
      //   — 퇴근·리컨펌은 계약과 무관하게 계속 보여야 한다. 모름이면 출근 버튼만 닫힌다.
      final workIds = {for (final w in todayWorks) w.id};
      final prevIds = _contractsForWorkIds;
      final keptContracts = (keepContracts &&
              prevIds != null &&
              prevIds.length == workIds.length &&
              prevIds.containsAll(workIds))
          ? _contracts
          : null;
      final contractsFuture = todayWorks.isEmpty
          ? Future<List<EmploymentContractModel>?>.value(null)
          : keptContracts != null
              ? Future<List<EmploymentContractModel>?>.value(keptContracts)
              : _reads.myContracts(uid).then<List<EmploymentContractModel>?>(
              (v) => v,
              onError: (Object e) { // err-ok: J14 null = 계약 모름 — CheckInContractGate.unknown 으로 출근 버튼 닫힘 · 안내(빈 목록=계약 없음과 다름)
                debugPrint('❌ 출근 화면 계약 조회 실패: $e');
                return null;
              });
      _prefetchBusinesses(todayWorks);
      await Future.wait(
        todayWorks.map((work) async {
          final attendance = await _reads.todayAttendance(
            userId: uid,
            applicationId: work.id,
          );
          tempMap[work.id] = attendance;
        }),
      );
      // [FIX] addAll은 기존 키를 삭제하지 않음 — 재로드 시 이전 근무의 stale 데이터가 남아
      // _showRoundingFeedback에서 잘못된 시간을 읽을 수 있으므로 clear() 후 교체.
      // setState 내부로 이동해 _todayWorks와 원자적으로 반영.

      // [C-001] 어제 날짜 출근 기록이 퇴근 완료인 항목은 오늘 화면에서 제외 (stale 방지)
      // work.workDate 대신 att.workDate 기준으로 어제를 판단:
      //   - 단기: att.workDate = work.workDate (실제 근무일) → 동일하게 동작
      //   - 장기: work.workDate = 계약 시작일(고정값)이라 isSameDay(work.workDate, yesterday) 항상 false
      //           → att.workDate = checkIn 시점 오늘 날짜로 기록 → 어제 기록을 정확히 식별 가능
      // tempMap 사용 — _attendanceMap은 아직 setState 전이라 이전 값(stale)을 가리킴
      //   최초 로드 시 _attendanceMap={} → att=null → 어제 완료 기록이 필터 통과 → 오늘 목록에 표시됨
      final visibleWorks = todayWorks.where((work) {
        final att = tempMap[work.id];
        if (att == null) return true;
        if (FormatHelper.toKstDate(att.workDate) == yesterday) {
          // 어제 기록은 퇴근 완료 또는 missed_checkout 상태 모두 오늘 화면에서 숨김
          // NO_SHOW/absent 상태도 어제 기록이면 숨김
          // — 배치 자동처리 후 어제 카드가 "출근하기" 버튼과 함께 오늘 화면에 남는 UX 버그 방지
          if (att.checkOut != null ||
              att.status == 'missed_checkout' ||
              att.status == AttendanceModel.statusNoShow ||
              att.status == AttendanceModel.statusAbsent) {
            return false;
          }
        }
        return true;
      }).toList();
      final contracts = await contractsFuture;

      if (mounted) {
        setState(() {
          _attendanceMap.clear();       // stale 키 제거
          _attendanceMap.addAll(tempMap);
          _contracts = contracts;
          _contractsForWorkIds = contracts == null ? null : workIds;
          _todayWorks = visibleWorks;
          _upcomingReconfirmWorks = upcomingReconfirm;
          _isLoading = false;
          _loadError = null;
          // [서버296 H3 · impl_60] 새 서버는 상한에서 잘려도 진행 중 관계(확정 포함)를 덧붙이고 `activeIncluded` 로 알린다 —
          //   그 표식이 있으면 오늘 확정 근무는 빠지지 않았다(경고 불필요). 표식이 없으면(구서버) 기존 방어 그대로.
          _appsMaybePartial = allApplications.length >= _kApplicationsReadLimit &&
              !(_reads.myApplicationsLiveComplete?.call(uid) ?? false);
        });
        _prefetchServerTime(uid, visibleWorks, tempMap); //
      }

      debugPrint('✅ 오늘 근무: ${visibleWorks.length}개 (전체 후보: ${todayWorks.length}개)');
    } catch (e) {
      debugPrint('❌ 오늘 근무 조회 실패: $e');
      if (mounted) {
        // 실패를 **화면에 남는 상태**로 둔다 — 토스트는 사라진다.
        setState(() {
          _isLoading = false;
          _loadError = e;
        });
        ToastHelper.showError('근무 정보를 불러오는데 실패했습니다.');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    // [R7-P3-4] 홈(flat)에서 들어오는데 이 화면만 파란 헤더였다.
    //   기능은 그대로 옮긴다 — 우상단 새로고침 버튼·홈·알림(배지 포함)과
    //   미서명 계약 바. 본문 SafeArea(top:false) 도 같은 자리에 둔다.
    return AppPageScaffold(
      title: '출퇴근 체크',
      actions: appPageActions(context, onRefresh: _loadTodayWorks),
      bottomNavigationBar: const PendingContractBar(useSafeArea: true),
      body: SafeArea(
        top: false,
        left: false,
        right: false,
        child: _isLoading
            ? const LoadingWidget(message: '근무 정보를 불러오는 중...')
            : (_todayWorks.isEmpty && _upcomingReconfirmWorks.isEmpty)
                ? (_loadError != null
                    ? _buildErrorState()
                    : (_appsMaybePartial ? _buildPartialState() : _buildEmptyState()))
                : RefreshIndicator(
                    onRefresh: _loadTodayWorks,
                    child: ListView.builder(
                      padding: ResponsiveHelper.listPadding(context),
                      // 오늘 근무(출근·퇴근)가 먼저, 내일 근무 리컨펌 응답은 그 뒤.
                      itemCount:
                          _todayWorks.length + _upcomingReconfirmWorks.length,
                      itemBuilder: (context, index) {
                        if (index >= _todayWorks.length) {
                          return _buildUpcomingReconfirmCard(
                              _upcomingReconfirmWorks[index - _todayWorks.length]);
                        }
                        final work = _todayWorks[index];
                        final attendance = _attendanceMap[work.id];
                        return _buildWorkCard(work, attendance);
                      },
                    ),
                  ),
      ),
    );
  }

}

// [DU581c] 근로자 서명 필요 출근 안내(_buildCheckInArea 의 signable 갈래)가 **보이는 화면에** 붙어 있는 동안 PendingContractBar.bodyNoticeCount 를 하나 올린다.
//   보임 = TickerMode 켜짐 — 불투명 화면에 덮인 route 와 셸의 숨은 탭(user_root_screen 이 탭마다 TickerMode 로 감싼다)에서는 내린다.
//   ContractSignScreen.openCount 와 같은 꼴 — 빌드 · 폐기 도중 띠를 다시 그리게 하지 않도록 한 박자 뒤(microtask)에 바꾼다.
//   표시만: 글 · 분기 · 진입 · 쓰기 0. 셸 띠(UserRootScreen) · 화면 띠(셸 밖) 둘 다 같은 값을 본다(판정171 §4 DU581b).
class _SignNoticeHold extends StatefulWidget {
  const _SignNoticeHold();

  @override
  State<_SignNoticeHold> createState() => _SignNoticeHoldState();
}

class _SignNoticeHoldState extends State<_SignNoticeHold> {
  bool _held = false;

  void _hold(bool on) {
    if (on == _held) return;
    _held = on;
    Future.microtask(() => PendingContractBar.bodyNoticeCount.value += on ? 1 : -1);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _hold(TickerMode.of(context));
  }

  @override
  void dispose() {
    _hold(false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}