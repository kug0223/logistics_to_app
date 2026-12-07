import 'package:cached_network_image/cached_network_image.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:provider/provider.dart';
import '../../presentation/worker_copy_text.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../services/fcm_service.dart';
import '../../services/session_epoch.dart';

import '../../models/core/application_model.dart';
import '../../models/core/attendance_model.dart';
import '../../models/core/business_model.dart';
import '../../models/core/employment_contract_model.dart';
import '../../models/core/id_card_access_request_model.dart';
import '../../models/core/legal_readiness.dart';
import '../../models/core/slot_model.dart';
import '../../models/core/to_model.dart';
import '../../models/core/work_detail_data.dart';
import '../../models/core/user_model.dart';
import '../../models/core/user_region.dart';
import '../../models/ui/pending_id_request_surface.dart';
import '../../models/ui/pending_termination_surface.dart';
import '../../utils/format_helper.dart';
import '../../utils/expected_daily_wage.dart';
import '../../utils/text_layout.dart';
import '../../providers/user_provider.dart';
import '../../presentation/status_presentation.dart' show StatusAudience;
import '../../presentation/status_tables.dart';
import '../../theme/app_colors.dart';
import '../../time/time.dart';
import '../../time/boundary_ticker.dart';
import '../../theme/app_text_styles.dart';
import '../../theme/concept_tokens.dart';
import '../../utils/dialog_helper.dart';
import '../../utils/toast_helper.dart';
import '../../utils/tour_helper.dart';
import '../../widgets/auth/account_status_banner.dart';
import '../../widgets/home/restriction_notice_card.dart';
import '../../widgets/common/legal_task_card.dart';
import '../../widgets/common/business_selector_sheet.dart';
import '../../widgets/common/notification_badge.dart';
import '../../widgets/common/alfit_wordmark.dart';
import '../../widgets/user/cards/job_image_placeholder.dart';
import '../common/notification_screen.dart';
import '../common/document_management_screen.dart';
import '../../widgets/home/start_readiness_card.dart';
import '../../main.dart' show openHomeRegionSetup;
import '../common/job_posting_screen.dart';
import '../../utils/navigation_helper.dart';
import '../common/tour_screen.dart';
import 'attendance_check_screen.dart';
import 'checkin_contract_gate.dart';
import '../contract/contract_sign_screen.dart';
import 'dialogs/my_requests_dialog.dart';
import 'my_applications_screen.dart';
import 'user_tab_scope.dart';
import '../../widgets/calendar/app_calendar.dart';
import 'package:table_calendar/table_calendar.dart' show AvailableGestures;
import '../../utils/worker_earnings.dart';
import 'income_detail_screen.dart';
import '../../services/payroll_correction_service.dart';
import '../../services/home_recommend_cache.dart';
import '../../services/firestore_service.dart' show HomeBundleOutcome, WorkerHomeBundle;
import '../legal/legal_consent_reads.dart';
import 'package:firebase_core/firebase_core.dart';
import '../../models/core/renewal_proposal_model.dart';
import '../../utils/perf_log.dart';
import 'renewal_proposal_screen.dart';
import 'home_recruitable_projection.dart';
import 'home_recommend_overlap.dart';
import 'user_home_reads.dart';
import 'tab_revisit_watch.dart';

part 'user_home_header.dart';
part 'user_home_hero.dart';
part 'user_home_cards.dart';
part 'user_home_recommend.dart';
part 'user_home_layout.dart';

// ── 지원자 홈 화면 ────────────────────────────────────────────────
class UserHomeScreen extends StatefulWidget {
  const UserHomeScreen({super.key, this.reads, this.clock, this.tourCompleted, this.recommendCache});

  /// [impl_12 · P2] 추천 표시 캐시(RAM). production 은 null → [HomeRecommendCache.shared].
  final HomeRecommendCache? recommendCache;

  /// [R7-P2-1 P21-E] 홈이 나가서 읽는 **원시 외부 호출**만 모은 경계.
  ///   production 은 null — 기존 `FirestoreService` 인스턴스를 그대로 쓴다.
  ///   파싱·Hero 판정·주간 7일·집계·문구는 전부 이 화면에 남는다.
  final UserHomeReads? reads;

  /// [R7-P2-1 잔여] "지금"의 출처. production 은 null → `AppClock.now`.
  ///   출퇴근 화면과 **같은 시각**으로 두 화면의 날짜 판정을 맞대 보기 위한
  ///   자리다. 화면 로직은 그대로 지난다.
  final DateTime Function()? clock;

  /// [PERF-L3] 홈 투어를 이미 봤는지(로컬 저장소 한 줄). production 은 null → `TourHelper`.
  ///   **데이터의 전제가 아니다** — 이 future 가 늦거나 던져도 홈 읽기는 이미 출발해 있다.
  final Future<bool> Function()? tourCompleted;

  /// [판정290 D290-02 · 시험 전용] 위쪽 변화 보정 계수 — scheduled(예약) · applied(실행) · discarded(실행 직전 재검사 실패) ·
  ///   noop(순변화 없음/이미 그 위치). 운영 동작에 쓰지 않는다(시험이 비운다).
  @visibleForTesting
  static final Map<String, int> debugZoneAnchorStats = <String, int>{};
  static void _stat(String k) => debugZoneAnchorStats[k] = (debugZoneAnchorStats[k] ?? 0) + 1;

  @override
  State<UserHomeScreen> createState() => _UserHomeScreenState();
}

class _UserHomeScreenState extends State<UserHomeScreen>
    with WidgetsBindingObserver, BoundaryTicker<UserHomeScreen> {
  late final UserHomeReads _reads = widget.reads ?? UserHomeReads.of();
  DateTime _now() => (widget.clock ?? AppClock.now)();
  List<ApplicationModel> _applications = [];
  List<AttendanceModel> _attendances = [];
  List<TOModel> _publishedTos = [];

  /// [R8-P7.4] 공고 목록을 **읽지 못했다**.
  ///
  /// `_publishedTos`가 비어 있는 이유가 "공고가 없어서"인지 "못 읽어서"인지
  /// 구분한다. 구분하지 않으면 조회 실패가 "지원 가능한 일자리가 없어요"로
  /// 보이고, 사용자는 앱이 정상이라고 믿은 채 공고를 놓친다.
  bool _postingsFailed = false;

  /// [R7-P2-1 후속 P21-E] 이번 달 근태를 **읽지 못했다**.
  ///
  ///   수입의 `근무 완료`·`정산 중`·`예상 수입` 은 근태에서 나온다.
  ///   조회가 실패해도 지금까지는 빈 목록으로 계산돼 `0원` 과
  ///   "아직 이번 달 수입이 없어요" 가 나왔다 — **못 읽은 것을 번 돈이
  ///   없다고 말한 것**이다. 근로자는 앱이 정상이라 믿고 미지급을 놓친다.
  ///   (지원 내역은 `_homeLoadFailed` 가 이미 같은 구분을 한다.)
  bool _attendancesFailed = false;

  /// [R7-P2-1 잔여] **어제 달**의 근태 꼬리.
  ///
  ///   자정을 넘겨 계속되는 근무의 기록은 `workDate` 가 **어제**다. 달의
  ///   1일에는 그 어제가 지난달이라 이번 달 조회에 들어오지 않는다 —
  ///   그날만 같은 조회를 한 번 더 한다(같은 CF·같은 self-uid 계약).
  ///   polling 도 listener 도 아니고, 1일이 아니면 호출 자체가 없다.
  List<AttendanceModel> _prevMonthTail = const [];

  /// 어제 근무의 퇴근 여부를 **판단할 수 없다**.
  ///
  ///   근태를 못 읽으면 "퇴근이 남지 않았다"고 말할 수 없다. 침묵하면
  ///   미퇴근이 `missed_checkout` 으로 자동 처리돼 임금 분쟁이 된다.
  bool _overnightUnknown = false;

  /// [CONTRACT-DISPATCH-B4] 이번 로드의 내 계약 목록. null = 못 읽음(동의로 치지 않는다).
  List<EmploymentContractModel>? _contracts;
  /// businessId → BusinessModel 캐시 — 사업장 이미지·혜택 정보 표시용
  Map<String, BusinessModel> _businessCache = {};
  /// [E1-HOME-FIRST-ENTRY] **읽기 전부터 LOADING 이다.**
  ///
  ///   false 로 시작하면 `initState` 와 첫 `_loadHomeData()` 사이의 창이
  ///   통째로 `SUCCESS_ZERO` 로 보인다 — 지원서 8건·오늘 출근 근무가 있는
  ///   사용자에게 `아직 지원한 일자리가 없어요` 라고 말한 그 창이다.
  ///   로드는 `initState` 의 postFrame 콜백에서, 그것도
  ///   `await TourHelper.isCompleted(...)` 뒤에야 시작한다(DEV 에뮬레이터
  ///   실측 969ms, 저장소가 느리면 더 길다). 그 사이를 빈 결과로 단정하지
  ///   않는다.
  ///
  ///   영원히 로딩에 갇히지 않는 근거: 이 화면은 `AuthWrapper` 가
  ///   `currentUser != null` 일 때만 그리므로 `_loadHomeData()` 의
  ///   `uid == null` 조기 반환 경로는 도달하지 않는다. 그 경로가 실제로
  ///   관측되면 그때 트리거를 복구한다(추정으로 넣지 않는다).
  bool _isLoadingData = true;

  // ── [PERF-P1 · 판정289 §4 · 판정290] 「필수응답 + 약속」 구역의 첫 표시 조정 ─────────────────
  //   출처 7(자정 퇴근 · 신분증 요청 · 계약해지 · 연장 제안 · 서류 보완 · 약관 · 약속)이 모두 terminal
  //   (성공 0/비0 · ERROR · PARTIAL)이 되면 구역을 **한 번에** 보인다. 그 전에는 약속 자리 뼈대 하나만 둔다.
  //   600ms 는 첫 뼈대 프레임 기준 **최초 표시 잠정 상한**이다 — 최소 대기·조회 timeout·정상0 기한이 아니다.
  //   상한이 지나면 끝난 것은 보이고 끝나지 않은 것은 '확인 중'으로 남는다(원 조회는 계속 · 늦은 응답 반영).
  //   긴급 행동(자정 퇴근 · 계약해지 응답 · 오늘 약속)이 확정되면 다른 출처를 기다리지 않는다.
  //   최초 1회 조정이다 — 재조회에는 다시 걸지 않는다.
  static const Duration _kRevealCap = Duration(milliseconds: 600);
  bool _zoneRevealed = false;
  bool _revealCapPassed = false;
  Timer? _revealTimer;

  /// 1라운드(지원·근태·신분증·계약)가 **이 uid 로** 한 번이라도 끝났다(성공·실패 모두 terminal).
  ///   재조회 중에도 true 로 남아 마지막 성공 값을 내리지 않는다 — 같은 데이터에 구역이 접혔다 펼쳐지지 않는다.
  bool _mainRoundDone = false;
  String? _mainRoundUid;

  /// `_initSeenIds`(SharedPreferences)가 끝났다 — 새 확정(A)이 보였다 사라지지 않게 약속 출처는 이것도 본다.
  bool _seenIdsLoaded = false;

  /// [판정290 D290-01] **현재 조회**가 실패한 출처. 실재 카드는 성공해 읽은 근거가 있을 때만 그대로 그리고,
  ///   실패는 출처·건수를 말하지 않는 일반 한 줄(「일부 정보를 확인하지 못했어요 · 다시 시도」)만 말한다.
  bool _idRequestsFailed = false;
  bool _renewalProposalsFailed = false;
  bool _retryingFailedSources = false;

  /// 약관 카드가 알려 온 마지막 상태(null = 아직). error 도 terminal 이다(R7-LEGAL 숨김 유지 · 일반 행 대상 아님).
  LegalReadiness? _legalReadiness;

  // ── [판정290 D290-02] 위쪽 구역 변화 때 보던 내용 유지(조건부) ─────────────────────────────
  //   구역 전체가 이미 화면 위로 지나갔고 사용자가 조작하지 않을 때만, 구역 아래끝 표지의 **실제 순변화량**만큼
  //   다음 프레임에 한 번 offset 을 옮긴다. 새 카드를 찾아가지 않는다(animateTo·ensureVisible·초점 이동 0).
  final ScrollController _homeScroll = ScrollController();
  final GlobalKey _zoneEndKey = GlobalKey(debugLabel: 'worker-home-zone-end');
  /// 보정 기준(anchor) = 구역 **아래의 첫 상시 블록**(통합 날짜 영역). 구역 끝 표지는 '구역이 화면 위로 지나갔나'만 본다 —
  ///   표지 자체를 기준으로 쓰면 구역 마지막 칸의 종류에 따라 바뀌는 다음 블록 간격(12/24)이 빠진다.
  final GlobalKey _anchorKey = GlobalKey(debugLabel: 'worker-home-zone-anchor');
  int _pointersDown = 0;
  int _inputEpoch = 0;
  bool _userScrolling = false;
  bool _selfCorrecting = false;
  _ZoneAnchor? _zoneAnchor;

  // ── [impl_12 · P2 · 판정289 §6 C289-05 · 판정291 D291-02/C291-P2] 추천 '마지막 성공' 표시 ─────────────────
  //   첫 1라운드 전(= 아직 live 결과 없음)·날짜 미선택일 때만, 같은 uid·범위의 마지막 성공 추천(최대 2장 · 표시 문구 +
  //   공개 대표사진)을 '마지막 확인 HH:MM · 확인 중'과 함께 보인다. live 결과가 오면 그것으로 바뀐다 —
  //   live 가 0장·실패·부분이면 캐시는 보이지 않는다(정상0·오류를 캐시로 가리지 않는다). 누르면 아무 일도 없다(live 확인 전).
  //   홈 원천 목록(_applications·_publishedTos 등)에 넣지 않는다 — 표시 전용 경로.
  late final HomeRecommendCache _recCache = widget.recommendCache ?? HomeRecommendCache.shared;

  // ── [PERF-L9 · impl_15] 묶음 경로의 약관 준비 — 첫 1라운드 묶음이 함께 읽어 약관 카드에 넘긴다 ─────────────
  //   약관 카드는 자기 첫 조회를 이 future 로 받는다(같은 값 · 따로 호출 0). 그 뒤의 조회(앱 복귀·동의 뒤)는 원래 경로다.
  Completer<LegalReadiness>? _bundleLegal;
  bool _bundleLegalHandedOut = false;

  Future<LegalReadiness> _legalLoader() {
    final c = _bundleLegal;
    if (c != null && !_bundleLegalHandedOut) {
      _bundleLegalHandedOut = true;
      return c.future;
    }
    return (_reads.legalReadiness ?? LegalConsentReads.of().readiness)();
  }

  /// 묶음의 약관 결과를 카드에 넘긴다. null(구서버 폴백 · 묶음 전체 실패) = 카드가 원래 경로로 직접 읽는다.
  void _resolveBundleLegal(HomeBundleOutcome<LegalReadiness>? o) {
    final c = _bundleLegal;
    if (c == null || c.isCompleted) return;
    if (o == null) {
      c.complete((_reads.legalReadiness ?? LegalConsentReads.of().readiness)());
    } else if (o.ok) {
      c.complete(o.value!);
    } else {
      c.completeError(o.error!); // 개별 호출 실패와 같다 — 카드는 error(숨김 · R7-LEGAL)
    }
  }
  HomeRecommendSnapshot? _recSnapshot;

  HomeRecommendScope _recScope(UserModel user) {
    String env = '';
    try {
      env = Firebase.app().options.projectId;
    } catch (_) {}
    final r = user.homeRegion;
    return HomeRecommendScope(
      env: env,
      role: 'USER',
      regionKey: r == null ? '' : '${r.city}|${r.district ?? ''}',
      queryKey: 'home-recommend-v1:unselected',
    );
  }

  // ── 초대 카운트 (INVITED 상태 지원서 수) ────────────────────────
  int get _invitedCount =>
      _applications.where((a) => a.status == AppStatus.invited).length;

  // ── 캐시 필드 — _applications/_attendances 변경 시에만 재계산 ────────
  // [판정285 C285-03] 옛 `이번 주 일정`(오늘~+6 확정·지원 중 Set)과 날짜띠 확정 Set(workDate 만)은 지웠다 —
  //   표시 날짜마다 [_scheduleOn] 하나가 점과 인라인 본문을 함께 계산한다(다른 범위의 캐시 재사용 0).
  List<ApplicationModel> _cachedRecentApplications = [];
  int _cachedPendingCount = 0;
  int _cachedConfirmedCount = 0;
  int _cachedContractPendingCount = 0;
  Map<String, int> _cachedWorkTypeStats = {};
  // [판정286] 날짜띠·날짜 시트·선택일 요약의 공고 수 표시를 없앴다 — 날짜 영역은 내 일정만 말한다.
  //   날짜별 공고 수 캐시(_toDateCounts)도 읽는 곳이 없어 지웠다. 추천 후보 projection(_recruitable)은 그대로다.

  /// [R7-P4.4E.8A] 날짜별 모집 가능한 공고 — **날짜칩과 추천 목록의 공용 결과**.
  ///   두 곳이 각각 판단하면 "칩은 1인데 목록은 0" 같은 어긋남이 생긴다.
  HomeRecruitableProjection? _recruitable;

  /// [BL287-01] 같은 입력으로 **약속 충돌만 판정하지 않은** projection(`commitmentsKnown: false`).
  ///   두 projection 의 차이 = 확정 근무와 시간이 겹쳐 빠진 공고다 — 다른 제외 사유(마감·관계·슬롯)는 양쪽이 같다.
  ///   새 조회 0(이미 읽은 공고·지원·슬롯만). 지원 목록을 못 읽었으면 만들지 않는다(겹침을 말할 근거 없음).
  HomeRecruitableProjection? _recruitableIgnoringCommitments;

  /// 내가 **활성 지원을 가진 flex 공고**의 슬롯만 담는다.
  ///   그 날짜에 형제 근무가 남아 있는지는 슬롯을 봐야 정확히 알 수 있고,
  ///   관계가 없는 날짜는 애초에 지울 이유가 없어 읽지 않는다 —
  ///   후보 공고 수만큼 읽기가 늘어나는 구조(N+1)를 만들지 않는다.
  final Map<String, List<SlotModel>> _slotsByToId = {};

  /// 이미 슬롯을 시도한 공고 id — 같은 로드에서 두 번 읽지 않는다.
  final Set<String> _slotFetchAttempted = {};
  // STATE C — Hero 7일 스트립의 시작일 (기본: 오늘)
  // 날짜 더보기 캘린더에서 범위 외 날짜 선택 시 해당 날짜로 이동
  late DateTime _stripStart;
  // STATE C — 선택된 날짜 (null = 미선택, 선택일 요약·CTA 숨김)
  // [판정285 §4] 같은 날 재탭은 선택 유지 — 해제는 `날짜 해제` 한 곳뿐이다.
  DateTime? _selectedDateChip;

  /// [판정285 §3 · C285-03] 한 날짜의 내 일정 — 날짜띠 점과 선택일 인라인 본문이 **같은 결과**를 읽는다.
  ///
  ///   확정 근무 = `CONFIRMED`·`CONTRACT_PENDING`(AppStatus.confirmedStatuses) 중 그날 **실제 근무일**
  ///     (`isWorkingOnDate` — 장기의 휴무일 제외·추가근무/효력일 포함). 종료가 그날 이미 발효된 장기는 뺀다.
  ///   지원 중 = `PENDING` 만(INVITED 는 초대 배너 · 합치지 않는다). 장기는 `isScheduledOnDate` 의
  ///     `desiredStartDate ?? workDate` 당일만 — 매주 반복시키지 않는다. 근무 약속으로 부르지 않는다.
  ///   정렬 = 상태 안에서 시작 시각 순(확정이 먼저 — 인라인이 이어 붙인다).
  ///   표시 범위를 미리 정하지 않는다 — 띠가 어느 주·달로 옮겨 가도 그 날짜로 다시 계산한다.
  ({List<ApplicationModel> confirmed, List<ApplicationModel> pending}) _scheduleOn(DateTime dayKey) {
    final confirmed = <ApplicationModel>[];
    final pending = <ApplicationModel>[];
    for (final a in _applications) {
      if (AppStatus.confirmedStatuses.contains(a.status)) {
        if (a.isLongTermApplication && a.isExitEffectiveOn(dayKey)) continue;
        if (a.isWorkingOnDate(dayKey)) confirmed.add(a);
      } else if (a.status == AppStatus.pending) {
        if (a.isScheduledOnDate(dayKey)) pending.add(a);
      }
    }
    int byStart(ApplicationModel x, ApplicationModel y) => x.startTime.compareTo(y.startTime);
    confirmed.sort(byStart);
    pending.sort(byStart);
    return (confirmed: confirmed, pending: pending);
  }

  /// [판정285 §4] 지원 목록 읽기는 한 번에 최대 200 건이다(application_firestore `limit:200`).
  ///   그만큼 받았으면 더 있을 수 있다 — 날짜 요약을 완전한 목록이라고 말하지 않는다.
  static const int _kApplicationsReadLimit = 200;
  bool get _applicationsMaybePartial => _applications.length >= _kApplicationsReadLimit;

  // ── Priority Hero 캐시 ─────────────────────────────────────────
  // STATE B: 오늘 확정 근무 (출퇴근 CTA 표시)
  ApplicationModel? _heroTodayApp;
  // STATE A: 72시간 이내 미확인 신규 확정
  ApplicationModel? _heroNewConfirmApp;

  // STATE A "미확인" 추적 — SharedPreferences에 persist (앱 재시작 후에도 유지)
  Set<String> _seenConfirmIds = {};
  static const _kSeenKey = 'seen_confirm_ids_v1';

  /// [R7-P4.4E.8A] 내가 활성 지원을 가진 **flex 공고의 슬롯만** 읽는다.
  ///
  ///   왜 전부 읽지 않는가 — 관계가 없는 날짜는 지울 이유가 없으므로 슬롯을
  ///   볼 필요가 없다. 후보 공고마다 읽으면 공고 수만큼 읽기가 늘어난다.
  ///   여기서 늘어나는 읽기는 **내가 지원한 flex 공고 수**(보통 0~2)다.
  ///
  ///   실패는 삼키고 남긴다 — 못 읽은 것을 "모집 없음" 으로 바꾸지 않는다.
  ///
  ///   [SIM-FULL-FLEX-HOME] 서버가 **FULL 로 적은** flex 공고도 읽는다.
  ///   관계가 없으면 슬롯을 모르고, 모르는 공고는 남기므로 정원이 찬 공고가
  ///   "모집중" 카드로 보였다(DEVICE 10-18, 상세는 "인원 마감"). status 를
  ///   정답으로 쓰지는 않는다 — 읽은 슬롯으로 projection 이 판정하고, status 가
  ///   낡았으면(취소 직후 등) 그대로 남는다. 늘어나는 읽기는 FULL 로 표시된
  ///   flex 후보 수(회차당 1회)이고, ACTIVE 공고는 여전히 읽지 않는다.
  Future<void> _loadRelationSlots(bool Function() superseded) async {
    final flexIds = <String>{};
    for (final to in _publishedTos) {
      if (!to.isFlexType) continue;
      if (_slotFetchAttempted.contains(to.id)) continue;
      final hasActive = _applications.any((a) {
        if (a.toId != to.id) return false;
        if (a.isExitDecided) return false;
        final s = a.status;
        return s == AppStatus.pending ||
            s == AppStatus.contractPending ||
            s == AppStatus.confirmed ||
            s == AppStatus.invited;
      });
      if (hasActive || to.status == TOStatus.full) flexIds.add(to.id);
    }
    if (flexIds.isEmpty) return;

    // [R8-PERFORMANCE.2] 공고마다 한 라운드씩 줄 서 있었다.
    //
    //   각 조회의 입력은 toId 하나뿐이고 서로의 결과를 보지 않는다. 결과도
    //   전부 모인 뒤에 한 번 `_rebuildCaches()` 로 들어가므로 중간 결과를
    //   화면에 먼저 반영하는 것도 아니었다 — 순서대로 기다릴 이유가 없었다.
    //   읽기 수는 그대로다(같은 N 개). 바뀌는 것은 라운드 수뿐이다.
    //   N 은 후보 공고 수가 아니라 **내가 활성 지원을 가진 flex 공고 수**다
    //   (DEV 실측 최대 2). 그래서 동시 요청을 따로 제한하지 않는다.
    //
    //   결과는 **지역 맵에 모은 뒤** 한 번에 반영한다. 화면 필드에 바로 쓰면
    //   낡은 회차의 응답이 새 회차가 시작된 뒤에 도착해 그 자리에 끼어든다 —
    //   Firestore `get` 은 취소할 수 없으므로 guard 는 **적용만** 막는다.
    //   (직렬 루프는 그 사이에 멈출 수 있었지만, 멈추기 전까지 쓴 값은
    //    그대로 남겼다. 모아서 반영하면 그 잔재도 사라진다.)
    //
    //   실패는 공고별로 끊는다. 실패한 공고는 맵에 들어가지 않고, 그것은
    //   `모집 없음`이 아니라 `모른다`로 남는다 —
    //   `HomeRecruitableProjection._flexRecruitableOn` 이 슬롯을 모를 때
    //   후보를 지우지 않는다. 한 공고의 실패로 다른 공고가 사라지지 않는다.
    final loaded = <String, List<SlotModel>>{};
    for (final id in flexIds) {
      _slotFetchAttempted.add(id);
    }
    await Future.wait(flexIds.map((id) async {
      try {
        loaded[id] = await _reads.slotsForTO(id);
      } catch (e) {
        debugPrint('⚠️ 홈 슬롯 로드 실패($id): $e');
      }
    }));
    if (!mounted || superseded()) return;
    setState(() {
      _slotsByToId.addAll(loaded);
      _rebuildCaches();
    });
  }

  void _rebuildCaches() {
    final sorted = [..._applications]
      ..sort((a, b) => b.workDate.compareTo(a.workDate));
    _cachedRecentApplications = sorted.take(3).toList();

    final now = _now();
    final today = FormatHelper.toKstDate(now);

    // ── Priority Hero 캐시 계산 ──────────────────────────────────
    // STATE B: 오늘 확정 근무 존재 여부 (출퇴근 CTA 최우선)
    //
    // [R7-P2-1 P21-H] 예전에는 `toKstDate(workDate) == today` 만 봤다.
    //   장기 근무의 `workDate` 는 **계약 시작일(고정값)** 이라, 시작일 하루를
    //   빼면 오늘 실제로 일하는 장기 근무자에게 Hero 가 비어 버렸다 —
    //   출퇴근 CTA 를 홈에서 잃는다. 같은 화면의 날짜띠 점([_scheduleOn])
    //   과 출근 화면(`attendance_check_screen`)은 이미 `isWorkingOnDate` 를 쓴다
    //   (그 화면 주석이 같은 이유를 적고 있다). 한 화면이 두 가지로 말하지 않게
    //   **같은 canonical 술어**로 맞춘다 — 휴무일·추가근무·퇴사일이 함께 반영된다.
    final todayList = _applications.where((a) {
      if (!AppStatus.confirmedStatuses.contains(a.status)) return false;
      return a.isWorkingOnDate(today);
    }).toList();
    // [DEVICE-MISMATCH-FIX] 오늘 근무가 여럿이면 **아직 끝나지 않은** 근무가
    //   현재 할 일이다(가장 이른 것부터). 모두 끝났으면 가장 최근 근무를
    //   보인다 — 오전에 놓친 근무가 오후에 마친 근무를 가리지 않게 한다.
    //   예전에는 목록 순서 그대로 first 였다.
    todayList.sort((a, b) {
      final ea = a.hasShiftEndedAt(now);
      final eb = b.hasShiftEndedAt(now);
      if (ea != eb) return ea ? 1 : -1;
      return ea
          ? b.startTime.compareTo(a.startTime)
          : a.startTime.compareTo(b.startTime);
    });
    _heroTodayApp = todayList.isEmpty ? null : todayList.first;

    // STATE A: STATE B가 없을 때만 평가 — 72시간 이내 미확인 신규 확정
    if (_heroTodayApp == null) {
      final threshold = now.subtract(const Duration(hours: 72));
      final newList = _applications.where((a) =>
        a.status == AppStatus.confirmed &&
        a.confirmedAt != null &&
        a.confirmedAt!.isAfter(threshold) &&
        !_seenConfirmIds.contains(a.id),
      ).toList();
      _heroNewConfirmApp = newList.isEmpty ? null : newList.first;
    } else {
      _heroNewConfirmApp = null; // STATE B 우선이므로 A 캐시 클리어
    }

    // ── 추가 캐시 계산 ──────────────────────────────────────────────
    // 지원현황 카운트
    _cachedPendingCount = _applications.where((a) => a.status == AppStatus.pending).length;
    // [12-06 실기기3] '확정' 칸 = CONFIRMED 만 — 옆 '계약 대기' 칸과 겹쳐 세지 않는다(예전: 확정 계열 = 계약 대기 포함 → 두 번 셈).
    //   내 지원 '확정' 필터(_statusToGroup)와 같은 기준.
    _cachedConfirmedCount = _applications.where((a) => a.status == AppStatus.confirmed).length;
    _cachedContractPendingCount = _applications.where((a) => a.status == AppStatus.contractPending).length;

    // 업무 경험 집계 (AttendanceModel.workType)
    _cachedWorkTypeStats = {};
    for (final att in _attendances) {
      // AttendanceModel은 applicationId 통해 workType 접근 — app 목록에서 찾음
      final app = _applications.where((a) => a.id == att.applicationId).firstOrNull;
      final wt = app?.selectedWorkType ?? '';
      if (wt.isNotEmpty) {
        _cachedWorkTypeStats[wt] = (_cachedWorkTypeStats[wt] ?? 0) + 1;
      }
    }

    // ── STATE C: 오늘 이후 60일 날짜별 지원 가능한 공고 수 ────────────
    //
    // [R7-P4.4E.8A] 날짜칩과 추천 목록이 **같은 projection 하나**를 본다.
    //   예전에는 두 곳이 각각 판단했고, 둘 다 지원서가 있으면 `to.id` 로
    //   **공고 전체를 버렸다**. 그래서 flex 공고의 10/05 에 지원하면
    //   10/06~10/11 의 다른 날짜 모집까지 홈에서 사라졌다(DEV 실측: 6일 ×
    //   2업무 = 12건). 이제 관계가 있는 **그 wdId 만** 빠지고 형제는 산다.
    final cutoff = today.add(const Duration(days: 60));
    //
    // [R7-APPLICATION-LIFECYCLE.1C] 이미 확정된 근무와 시간이 겹치는 관계는
    //   서버가 지원을 거부한다. 그래서 `지원 가능한 일자리` 수치에서도
    //   빠져야 한다 — 추가 쿼리는 없다(`_applications` 를 그대로 쓴다).
    //   지원 목록을 못 읽었으면(`_homeLoadFailed`) 겹침을 판정할 수 없으므로
    //   후보를 지우지 않고, 그 사실은 기존 ERROR/PARTIAL 배너가 말한다.
    _recruitable = HomeRecruitableProjection.build(
      publishedTos: _publishedTos,
      myApplications: _applications,
      today: today,
      cutoff: cutoff,
      slotsByToId: _slotsByToId,
      commitmentsKnown: !_homeLoadFailed,
    );
    _recruitableIgnoringCommitments = _homeLoadFailed
        ? null
        : HomeRecruitableProjection.build(
            publishedTos: _publishedTos,
            myApplications: _applications,
            today: today,
            cutoff: cutoff,
            slotsByToId: _slotsByToId,
            commitmentsKnown: false,
          );
    armBoundaryTicker(); // [B3] 오늘 근무의 다음 시작·종료(또는 자정)에 다시 나눈다
  }

  // ── [B3 · 12-07] 시간 경계 재그리기 — 공용 BoundaryTicker(+1초 · KST 자정 포함 · dispose 취소) ──
  //   예전에는 Hero(출근까지·근무 중·퇴근 기록) 캐시와 7일 띠 시작일이 앱 복귀·FCM·당겨 새로고침 때만 바뀌어,
  //   켜 둔 채 근무 시작·종료·자정을 지나면 낡은 상태가 남았다. 경계에서는 서버를 다시 읽지 않고 캐시만 다시 만든다.
  @override
  DateTime boundaryNow() => _now();

  @override
  DateTime? nextBoundaryAfter(DateTime now) {
    final today = FormatHelper.toKstDate(now);
    DateTime? best;
    for (final a in _applications) {
      if (!AppStatus.confirmedStatuses.contains(a.status) || !a.isWorkingOnDate(today)) continue;
      final span = a.shiftSpanOn(now);
      if (span == null) continue;
      for (final t in [span.start, span.end]) {
        if (t.isAfter(now) && (best == null || t.isBefore(best))) best = t;
      }
    }
    return best;
  }

  @override
  void onBoundary() => _zoneSetState(_rebuildCaches);

  /// 자정: 띠가 '오늘부터'였으면 새 오늘부터(사용자가 옮긴 띠·고른 날짜는 그대로) · Hero·추천 날짜도 새 오늘로.
  @override
  void onDayChanged(DateTime previousDay) {
    final today = FormatHelper.toKstDate(_now());
    _zoneSetState(() {
      if (_stripStart == previousDay) _stripStart = today;
      _rebuildCaches();
    });
  }

  /// [BL287-01] 선택일에 **확정 근무와 시간이 겹쳐서** 빠진 공고 수 — 확인된 사유일 때만 센다.
  ///   = 겹침을 보지 않았다면 그날 후보였는데 실제 후보에는 없는 공고(같은 후보 필터 · 같은 날짜 필터).
  ///   로딩·공고 조회 실패·지원 조회 실패/잔존·200 건 상한(일부만 읽음)이면 0 — 사유를 말하지 않는다.
  int _conflictExcludedOn(UserModel user) {
    if (_selectedDateChip == null) return 0;
    if (_isLoadingData || _postingsFailed || _homeLoadFailed || _applicationsMaybePartial) return 0;
    final free = _recruitableIgnoringCommitments;
    if (free == null || _recruitable == null) return 0;
    final shown = _getRecommendedTos(user).map((t) => t.id).toSet();
    return _getRecommendedTos(user, projection: free).where((t) => !shown.contains(t.id)).length;
  }

  // ── [DS-03] 신분증 열람 요청 진입점 ────────────────────────────
  // 노출 판단은 요청 컬렉션 조회 결과만 사용한다.
  // notification 존재 여부·개수는 판단에 쓰지 않는다 — 알림을 지워도
  // 처리하지 않은 요청은 홈에서 계속 발견할 수 있어야 한다.
  PendingIdRequestSurface _idRequestSurface = PendingIdRequestSurface.empty;

  /// [PII-DOC-R1.6.1] 근로자가 해결해야 할 서류 보완 — 지급이 막힌 것 포함.
  ///
  ///   source는 알림이 아니라 서버의 OPEN correction이다. 알림을 읽거나
  ///   지워도, 앱을 다시 켜도 할 일은 남는다.
  DocumentCorrectionSurface _correctionSurface =
      DocumentCorrectionSurface.empty;
  bool _correctionsLoaded = false;
  /// [H6-E] 재시도 중 — 같은 탭을 두 번 눌러 원격 호출을 겹치지 않게 한다.
  bool _isReloadingCorrections = false;

  /// [RENEWAL-PROPOSAL-COMMITMENT] 지금 응답할 수 있는 연장 제안.
  ///
  ///   출처는 제안 문서다 — 알림을 읽거나 지워도 할 일은 남는다.
  List<RenewalProposalModel> _renewalProposals = const [];
  bool _renewalProposalsLoaded = false;
  // 첫 조회 완료 전(LOADING)에는 아무것도 그리지 않는다.
  // 대부분의 사용자는 요청이 0건이라 skeleton을 두면 빈 자리만 깜빡인다.
  bool _idRequestsLoaded = false;

  late final VoidCallback _onFcmRefresh;
  bool _isLoadingHomeData = false;

  /// [PREDEVICE-WORKER-ERROR-NOT-ZERO] 마지막 홈 조회가 실패했는가.
  ///
  /// 이 화면은 지금까지 조회 실패를 빈 목록으로 받아 "검토중 0 · 확정 0"으로
  /// 그렸다. 0건과 못 불러온 것은 근로자에게 전혀 다른 뜻이다 —
  /// 앞은 지원하러 가라는 말이고, 뒤는 다시 시도하라는 말이다.
  ///   LOADING          _isLoadingData          ← **읽기 전 포함**(초기값 true)
  ///   ERROR            _homeLoadFailed && _applications.isEmpty && !_isLoadingData
  ///   PARTIAL(stale)   _homeLoadFailed && _applications.isNotEmpty
  ///   SUCCESS_ZERO     !_homeLoadFailed && _applications.isEmpty && !_isLoadingData
  ///   SUCCESS_NONZERO  !_homeLoadFailed && _applications.isNotEmpty
  ///
  /// [E1-HOME-FIRST-ENTRY] 예전에는 "아직 읽지 않음" 이 이 표에 없었고,
  ///   그래서 첫 프레임이 SUCCESS_ZERO 로 떨어졌다. UNKNOWN != EMPTY.
  bool _homeLoadFailed = false;
  DateTime? _lastAutoRefreshAt;

  // [12-07 P5 · DEVICE5 판정 §3] 일자리 탭에서 지원한 뒤 홈으로 돌아오면 추천·'검토 중'이 낡은 채 남았다.
  //   일자리·내 지원 탭과 같은 공용 감시(TabRevisitWatch) — 다시 보일 때 내 지원 캐시 세대가 마지막 홈 읽기 뒤
  //   바뀌었을 때만 홈을 다시 읽는다. 세대가 같으면 읽기 0 · 숨은 동안 network 0 · polling 없음.
  late final TabRevisitWatch _appsRevisit = TabRevisitWatch(onRevisit: _onAppsRevisit);
  int? _appsRevAtLoad;
  // [12-07 P5 후속 · P6-1 같은 결] 세대는 계정마다 따로 센다 — 다른 계정에서 기록한 세대와 비교하지 않는다.
  String? _appsRevUid;
  // [12-07 P5-3] 읽는 중 세대가 바뀐 경우의 뒤이은 1회 재조회 표시 — 그 재조회는 다시 뒤이은 재조회를 걸지 않는다(연쇄 0).
  bool _nextLoadIsFollowUp = false;

  void _onAppsRevisit() {
    // [12-07 P5-3] 읽는 중 재노출은 여기서 건너뛰고, 그 읽기가 끝날 때 세대를 다시 본다(_loadHomeData finally).
    if (!mounted || _isLoadingHomeData) return;
    final rev = _reads.applicationsRevision;
    if (rev == null) return;
    final uid = context.read<UserProvider>().currentUser?.uid;
    if (uid == null) return;
    if (uid != _appsRevUid || rev(uid) != _appsRevAtLoad) _loadHomeData();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _appsRevisit.updateFrom(context);
  }

  @override
  void initState() {
    super.initState();
    _appsRevisit.attach();
    // Hero 7일 스트립: 오늘부터 시작 (과거 없음)
    final now = _now();
    _stripStart = FormatHelper.toKstDate(now);
    armBoundaryTicker(); // [B3] 데이터 전에도 KST 자정에 띠·오늘 판정을 넘긴다
    WidgetsBinding.instance.addObserver(this);
    _onFcmRefresh = () { if (mounted) _autoRefresh(); };
    FCMService().addUserDataRefreshListener(_onFcmRefresh);
    // [WORKER-HOME-STARTUP.23] 출근부 PDF 한글 폰트 미리 읽기를 뺐다 — 근로자 화면은 출근부 PDF 를
    //   만들지 않는다(쓰는 곳은 관리자 화면뿐이고, 쓸 때 _loadFonts 가 스스로 읽는다).
    //   여기서는 큰 TTF 두 개를 메인 스레드에서 해석해 첫 화면 직후 홈 로드 시작을 ~1.2초 밀었다(LOCAL 디버그 로그).
    _initSeenIds(); // STATE A "미확인" 목록 복원 (SharedPreferences)
    // [PERF-L9 · impl_15] 묶음 경로면 첫 약관 준비도 묶음이 읽는다(카드가 첫 프레임에 이 future 를 받는다).
    if (_reads.homeBundle != null) {
      _bundleLegal = Completer<LegalReadiness>();
      _bundleLegal!.future.ignore();
    }
    // [impl_12 · P2] 첫 프레임 전에 동기로 본다(기다리지 않음 · RAM 거울).
    final recUser = context.read<UserProvider>().currentUser;
    if (recUser != null) _recSnapshot = _recCache.peek(uid: recUser.uid, scope: _recScope(recUser));
    // [PERF-L3] 홈 읽기는 투어 확인(SharedPreferences)을 기다리지 않는다.
    //   예전에는 투어 완료 여부를 await 한 뒤에야 `_loadHomeData()` 를 불렀다 — 기기에서
    //   initState → 첫 읽기 사이 969ms 가 이 대기였다(user_home_first_entry_state_test 머리 주석).
    //   그 future 가 던지면 홈 읽기가 아예 시작하지 않았다. 관리자 홈 H2 와 같은 순서다:
    //   데이터 먼저 출발 → 투어는 따로 확인 · 실패는 삼키고 완료로 저장하지 않는다.
    //   홈 읽기의 오류 안내(토스트)는 투어 판정·투어가 끝난 뒤에 보인다(`_toastAfterTour`).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final tourSettled = Completer<void>();
      _tourSettled = tourSettled.future;
      // [PERF-P1] t0 = 첫 뼈대 프레임. 상한은 한 번만 건다(권한창·투어로 늘리지 않는다).
      _revealTimer = Timer(_kRevealCap, () => _zoneSetState(() => _revealCapPassed = true));
      PerfLog.mark('PERF_WHOME.first_frame', () => {'sinceMs': _wPerfSw?.elapsedMilliseconds ?? -1});
      _loadHomeData();
      unawaited(() async {
        try {
          final tourDone = await (widget.tourCompleted ??
              () => TourHelper.isCompleted(TourHelper.userHome))();
          if (!tourDone && mounted) await _showTourDialog();
        } catch (e) {
          debugPrint('⚠️ 홈 투어 확인 실패(투어 생략 · 완료 저장 안 함): $e');
        } finally {
          tourSettled.complete();
          if (identical(_tourSettled, tourSettled.future)) _tourSettled = null;
        }
      }());
    });
  }

  /// [PERF-L3] 투어 판정·투어 화면이 끝나면 완료되는 future. null = 기다릴 투어가 없다.
  Future<void>? _tourSettled;

  /// [PERF-L3] 홈 읽기 오류 안내 — 투어가 떠 있는 동안 생긴 오류는 투어가 닫힌 뒤에 보인다.
  ///   오류 **상태**(`_homeLoadFailed`)는 호출부가 즉시 기록한다. 늦추는 것은 토스트뿐이다.
  void _toastAfterTour(String message) {
    final gate = _tourSettled;
    if (gate == null) {
      ToastHelper.showError(message);
      return;
    }
    unawaited(gate.then((_) {
      if (mounted) ToastHelper.showError(message);
    }));
  }

  @override
  void dispose() {
    _appsRevisit.dispose();
    WidgetsBinding.instance.removeObserver(this);
    FCMService().removeUserDataRefreshListener(_onFcmRefresh);
    _revealTimer?.cancel();
    _zoneAnchor = null;
    _homeScroll.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _autoRefresh();
  }

  void _autoRefresh() {
    // [R7-P4.4B] 여기만 실제 시계다 — 30초 쿨다운은 **경과 시간** 측정이라
    //   주입 시계를 쓰면 테스트에서 시간이 흐르지 않아 영원히 막힌다.
    final now = DateTime.now(); // clock-ok: 30초 쿨다운 = 경과 시간 측정(실제 시계)
    if (_lastAutoRefreshAt != null &&
        now.difference(_lastAutoRefreshAt!) < const Duration(seconds: 30)) { return; }
    _lastAutoRefreshAt = now;
    _loadHomeData();
  }

  // ── STATE A "미확인" 추적 (SharedPreferences) ─────────────────
  Future<void> _initSeenIds() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final ids = prefs.getStringList(_kSeenKey) ?? [];
      if (!mounted) return;
      _zoneSetState(() {
        _seenConfirmIds = ids.toSet();
        // seenIds 로드 후 Hero 캐시 재계산 — STATE A 노출 여부 갱신
        _rebuildCaches();
        _seenIdsLoaded = true;
      });
    } catch (_) {
      // SharedPreferences 실패 시 빈 set 유지 (STATE A가 과도 표시될 수 있으나 치명적이지 않음)
      // [PERF-P1] 실패도 terminal — 약속 출처를 영원히 '확인 중'으로 두지 않는다.
      if (mounted) _zoneSetState(() => _seenIdsLoaded = true);
    }
  }

  Future<void> _markConfirmSeen(String appId) async {
    if (_seenConfirmIds.contains(appId)) return;
    setState(() => _seenConfirmIds.add(appId));
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_kSeenKey, _seenConfirmIds.toList());
    } catch (_) {}
  }

  Future<void> _showTourDialog() async {
    await pushTourScreen(context, role: 'USER');
    if (!mounted) return;
    await TourHelper.markCompleted(TourHelper.userHome);
  }

  /// [R7-P2-1 P21-E] 홈 로드의 늦은 응답 가드.
  ///
  ///   `_loadHomeData` 를 깨우는 경로가 여럿이다: initState · FCM · 앱 복귀 ·
  ///   당겨서 새로고침 · 각 목적지에서 돌아올 때 · 재시도 버튼.
  ///   가드가 없으면 먼저 보낸 응답이 늦게 도착해 **방금 읽은 값을 덮는다.**
  ///   더 나쁜 경우는 계정이 바뀐 뒤다 — uid 를 await 이전에 잡아 두므로
  ///   이전 사용자의 지원·근태가 새 사용자의 홈에 앉을 수 있다.
  ///   그래서 **가장 마지막에 시작한 호출만**, 그리고 **그 사이 uid 가 바뀌지
  ///   않았을 때만** state 를 쓴다.
  int _homeLoadSeq = 0;

  // ── [PERF_WHOME · BUNDLE1] 근로자 홈 진입 계측(ALFIT_PERF 빌드에서만 · 꺼지면 계산 0) ──
  //   구간 = 홈 로드 시작 → 각 구역 데이터 도착 → 전체 완료. 구역 이름·소요·성공·건수만(개인정보 0).
  Stopwatch? _wPerfSw;
  final Set<String> _wPerfPending = <String>{};
  bool _wPerfFirst = true;

  void _wPerfBegin(Iterable<String> sections, {required String trigger}) {
    if (!PerfLog.enabled) return;
    _wPerfSw = Stopwatch()..start();
    _wPerfPending
      ..clear()
      ..addAll(sections);
    PerfLog.mark('PERF_WHOME.begin', () => {'trigger': trigger, 'first': _wPerfFirst});
  }

  void _wPerfDone(String section, {bool ok = true, int? n}) {
    if (!PerfLog.enabled) return;
    final sw = _wPerfSw;
    PerfLog.mark('PERF_WHOME.section', () => {
          's': section,
          'sinceMs': sw?.elapsedMilliseconds ?? -1,
          'ok': ok,
          if (n != null) 'n': n,
        });
    if (_wPerfPending.remove(section) && _wPerfPending.isEmpty) {
      PerfLog.mark('PERF_WHOME.all_done',
          () => {'sinceMs': sw?.elapsedMilliseconds ?? -1, 'first': _wPerfFirst});
      _wPerfFirst = false;
    }
  }

  Future<void> _loadHomeData() async {
    final isFollowUp = _nextLoadIsFollowUp;
    _nextLoadIsFollowUp = false;
    if (_isLoadingHomeData) {
      return; // 동시 실행 방어
    }
    final uid = context.read<UserProvider>().currentUser?.uid;
    // 추천 점수 계산에 사용 — await 이전에 동기 캡처 (갱신 주기와 무관하게 안전)
    final user = context.read<UserProvider>().currentUser;
    if (uid == null || !mounted) {
      return;
    }
    final seq = ++_homeLoadSeq;
    // [12-07 P5] 읽기 **시작 전** 세대 — 읽는 중에 지원·취소가 생기면 다음 재노출 때 다시 읽는다.
    // [12-07 P5-2] 지원 내역을 못 읽고 끝나면(실패·중단) 이전 값으로 되돌린다 — 실패한 갱신이 세대를 소비해
    //   다음 재노출의 자동 재시도가 사라지지 않게(내 지원 화면 C5 와 같은 방식 · 성공 경로 변경 0).
    final revBeforeLoad = _appsRevAtLoad;
    final revUidBeforeLoad = _appsRevUid;
    final revAtStart = _reads.applicationsRevision?.call(uid);
    _appsRevAtLoad = revAtStart;
    _appsRevUid = uid;
    var appsOk = false;
    _wPerfBegin([
      'main', 'renewal', 'corrections',
      if (_wPerfFirst && _bundleLegal != null && !_bundleLegal!.isCompleted) 'legal',
    ], trigger: _wPerfFirst ? 'init' : 'refresh');
    final epoch = SessionEpoch.current; // [R6 닫기 · J17] 같은 uid 로 새 세션이 열려도 옛 응답은 버린다
    bool superseded() {
      if (seq != _homeLoadSeq) return true;
      if (SessionEpoch.current != epoch) return true;
      // 계정이 바뀌었으면 이 응답은 다른 사람의 것이다.
      return context.read<UserProvider>().currentUser?.uid != uid;
    }
    _isLoadingHomeData = true;
    setState(() {
      _isLoadingData = true;
      // [PERF-P1] 다른 계정의 마지막 성공 값을 '재조회 중 유지'로 보이지 않는다.
      if (_mainRoundUid != null && _mainRoundUid != uid) {
        _mainRoundDone = false;
        _idRequestsFailed = false;
        _renewalProposalsFailed = false;
      }
    });
    // [R7-P4.4E.8A] 새로고침마다 슬롯을 다시 본다 — 정원·마감이 바뀐다.
    //   읽기 수는 "내가 활성 지원을 가진 flex 공고 수"(보통 0~2)이고
    //   후보 공고 수와 무관하다.
    _slotFetchAttempted.clear();
    final now = _now();
    try {
      // [PREDEVICE-CONTRACT-CONTEXT] 미서명 계약 목록도 홈 로드에 합류시킨다.
      //   지금까지는 로그인 시점과 FCM 수신 시에만 갱신됐다. push를 놓치면
      //   앱을 다시 켤 때까지 계약 배너가 나타나지 않았고, 배너를 읽는
      //   일정 카드·출근 카드도 같이 낡은 상태로 남았다.
      //   실패해도 홈 로드를 깨뜨리지 않는다 — 배너는 부가 정보다.
      unawaited(context
          .read<UserProvider>()
          .refreshPendingContracts(joinInFlight: true) // 로그인 직후 같은 조회가 날아가 있으면 합류
          .catchError((Object e) => debugPrint('⚠️ 미서명 계약 갱신 실패: $e')));

      // [PREDEVICE-WORKER-ERROR-NOT-ZERO] 도메인별로 실패를 따로 받는다.
      //   Future.wait는 하나가 실패하면 나머지가 성공했어도 결과를 통째로
      //   버린다. 지원 내역만 못 불러왔을 뿐인데 오늘 근무·추천 공고·신분증
      //   요청까지 같이 사라지면, 화면 전체가 빈 것처럼 보인다.
      //   실패한 칸만 모른다고 두고 나머지는 그대로 그린다.
      Object? appsErr;
      Object? attsErr;
      Object? tosErr;
      Object? idErr;
      Object? tailErr;
      Object? contractsErr;
      // [R7-P2-1 최종] 월별 원장의 연·월도 **KST 달력월**이다 — 서버가 그
      //   자로 자른다(`getMyMonthlyAttendances`).
      final kstNow = FormatHelper.toKstDate(now);
      // [R7-P2-1 잔여] 어제가 지난달인 날(=1일)에만 꼬리를 함께 읽는다.
      //   기준은 **KST 달력일**이다 — 기기 로컬 1일로 재면 비-KST 기기에서
      //   하루 어긋나 정작 필요한 날 꼬리를 안 읽거나 필요 없는 날 읽는다.
      final needsTail = kstNow.day == 1;
      final prevMonthDay =
          DateTime.utc(kstNow.year, kstNow.month, 0); // 지난달 말일(KST)
      // [PII-DOC-R1.6.1] 보완 요청은 홈의 숫자를 만들지 않으므로 별도로
      //   가져오고, 실패해도 다른 영역을 오류 상태로 만들지 않는다.
      //   단 실패를 "할 일 없음"으로 바꾸지는 않는다 — 카드를 숨길 뿐이다.
      // [PERF-P1 H] 보완·연장은 1라운드 결과를 쓰지 않는다 — 1라운드와 **같이** 출발시켜 구역이 한 번에 정해질
      //   가능성을 높인다(호출 수 변화 0 · 순서만). 같은 `superseded()` 가드로 늦은 응답을 버린다.
      unawaited(_reads.documentCorrections().then((s) {
        _wPerfDone('corrections');
        if (!mounted || superseded()) return;
        _zoneSetState(() {
          _correctionSurface = s;
          _correctionsLoaded = true;
        });
      }, onError: (Object e) {
        // 운영 읽기(loadMine)는 스스로 failed 를 돌려준다. 그래도 던지면 같은 '확인 못 함' 카드로 — 영원히 LOADING 에 두지 않는다.
        debugPrint('⚠️ 보완 요청 조회 실패: $e');
        _wPerfDone('corrections', ok: false);
        if (!mounted || superseded()) return;
        _zoneSetState(() {
          _correctionSurface = DocumentCorrectionSurface.failed;
          _correctionsLoaded = true;
        });
      }));

      // [RENEWAL-PROPOSAL-COMMITMENT] 연장 제안은 **근로자가 할 일**이다.
      //
      //   관리자가 제안을 보내면 근로자가 수락하거나 거절해야 새 기간이
      //   정해진다. 알림을 읽거나 지워도 그 일은 사라지지 않는다 —
      //   출처는 알림이 아니라 제안 문서다.
      //
      //   실패를 "제안 없음"으로 바꾸지 않는다: 못 읽었으면 카드를
      //   숨기고 다음 조회를 기다린다. 없는 할 일을 지어내지도 않는다.
      //   [판정290 D290-01] 실패는 일반 한 줄이 말한다(카드 숨김은 그대로).
      //   [BUNDLE1] 묶음 경로면 같은 호출의 renewalProposals 섹션으로 받는다(따로 부르는 callable 0) — 반영 규칙은 같다.
      void applyRenewal(Future<List<RenewalProposalModel>> f) {
        unawaited(f.then((list) {
          _wPerfDone('renewal', n: list.length);
          if (!mounted || superseded()) return;
          final now = _now();
          _zoneSetState(() {
            _renewalProposals =
                list.where((p) => p.isActionableAt(now)).toList();
            _renewalProposalsLoaded = true;
            _renewalProposalsFailed = false;
          });
        }).catchError((Object e) {
          debugPrint('⚠️ [연장제안] 홈 조회 실패: $e');
          _wPerfDone('renewal', ok: false);
          if (!mounted || superseded()) return;
          _zoneSetState(() => _renewalProposalsFailed = true);
        }));
      }

      // [PERF-L9 · impl_15] 묶음 경로 — 같은 6 섹션을 한 번에(실패 섹션 의미는 아래 개별 경로와 같다).
      final bundleFn = _reads.homeBundle;
      if (bundleFn == null) applyRenewal(_reads.myRenewalProposals());
      final List<Object?> results;
      if (bundleFn != null) {
        final includeLegal = _bundleLegal != null && !_bundleLegal!.isCompleted;
        final WorkerHomeBundle b;
        try {
          b = await bundleFn(
            uid: uid,
            generation: '$uid#$seq',
            months: [
              (year: kstNow.year, month: kstNow.month),
              if (needsTail) (year: prevMonthDay.year, month: prevMonthDay.month),
            ],
            includeLegal: includeLegal,
            includeRenewal: true,
          );
        } catch (e) {
          // 묶음 클라이언트는 섹션별로 돌려주며 던지지 않는다 — 던졌다면 예상 밖(전부 실패로 본다 · 약관은 원래 경로).
          if (includeLegal) _resolveBundleLegal(null);
          applyRenewal(_reads.myRenewalProposals());
          rethrow;
        }
        if (includeLegal) _resolveBundleLegal(b.legalReadiness);
        final rp = b.renewalProposals;
        applyRenewal(rp == null
            ? _reads.myRenewalProposals()
            : (rp.ok
                ? Future<List<RenewalProposalModel>>.value(rp.value!)
                : Future<List<RenewalProposalModel>>.error(rp.error!)));
        T v<T>(HomeBundleOutcome<T> o, T empty) => o.ok ? o.value as T : empty;
        appsErr = b.applications.error;
        final cur = b.monthlyAttendances[WorkerHomeBundle.monthKey(kstNow.year, kstNow.month)] ??
            HomeBundleOutcome<List<AttendanceModel>>.fail(StateError('month missing'));
        attsErr = cur.error;
        tosErr = b.publishedTOs.error;
        idErr = b.idCardRequests.error;
        HomeBundleOutcome<List<AttendanceModel>>? tail;
        if (needsTail) {
          tail = b.monthlyAttendances[WorkerHomeBundle.monthKey(prevMonthDay.year, prevMonthDay.month)] ??
              HomeBundleOutcome<List<AttendanceModel>>.fail(StateError('month missing'));
          tailErr = tail.error;
        }
        contractsErr = b.contracts.error;
        results = [
          v(b.applications, <ApplicationModel>[]),
          v(cur, <AttendanceModel>[]),
          v(b.publishedTOs, <TOModel>[]),
          v(b.idCardRequests, <IdCardAccessRequestModel>[]),
          tail == null ? const <AttendanceModel>[] : v(tail, <AttendanceModel>[]),
          v(b.contracts, <EmploymentContractModel>[]),
        ];
      } else {
      results = await Future.wait([
        _reads.myApplications(uid).catchError((Object e) {
          appsErr = e;
          return <ApplicationModel>[];
        }),
        _reads
            .myMonthlyAttendances(
                userId: uid, year: kstNow.year, month: kstNow.month)
            .catchError((Object e) {
          attsErr = e;
          return <AttendanceModel>[];
        }),
        _reads.publishedTOs().catchError((Object e) {
          tosErr = e;
          return <TOModel>[];
        }),
        // [DS-03] 홈 요청 진입점 — 기존 홈 로드 1회에 합류시킨다 (중복 호출 없음)
        _reads.pendingIdCardRequests(uid).catchError((Object e) {
          idErr = e;
          return <IdCardAccessRequestModel>[];
        }),
        if (needsTail)
          _reads
              .myMonthlyAttendances(
                  userId: uid,
                  year: prevMonthDay.year,
                  month: prevMonthDay.month)
              .catchError((Object e) {
            tailErr = e;
            return <AttendanceModel>[];
          })
        else
          Future<List<AttendanceModel>>.value(const <AttendanceModel>[]),
        // [CONTRACT-DISPATCH-B4] 오늘 근무 CTA 의 계약 판정 근거(출퇴근 화면과 같은 읽기)
        _reads.myContracts(uid).catchError((Object e) {
          contractsErr = e;
          return <EmploymentContractModel>[];
        }),
      ]);
      }
      _wPerfDone('main', ok: appsErr == null && tosErr == null, n: (results[0] as List).length);
      if (!mounted || superseded()) return;

      // 지원 내역이 실패했으면 이전 값을 유지한다 — 0으로 덮어쓰지 않는다.
      if (appsErr == null) {
        _applications = results[0] as List<ApplicationModel>;
      } else {
        debugPrint('⚠️ 지원 내역 로드 실패: $appsErr');
      }
      if (attsErr == null) {
        _attendances = results[1] as List<AttendanceModel>;
        _attendancesFailed = false;
      } else {
        debugPrint('⚠️ 이번 달 근태 로드 실패: $attsErr');
        _attendancesFailed = true;
      }
      // [R8-P7.4] 실패했으면 이전 값을 유지하고, 비어 있는 이유를 기록해 둔다.
      if (tosErr == null) {
        _publishedTos = results[2] as List<TOModel>;
        _postingsFailed = false;
      } else {
        debugPrint('⚠️ 공개 공고 로드 실패: $tosErr');
        _postingsFailed = _publishedTos.isEmpty;
      }
      if (idErr == null) {
        _idRequestSurface =
            PendingIdRequestSurface.from(results[3] as List<IdCardAccessRequestModel>);
        _idRequestsLoaded = true;
        _idRequestsFailed = false;
      } else {
        // [판정290 D290-01] ERROR 는 terminal 이지만 정상 0 이 아니다 — loaded 를 세우지 않고 실패만 적는다.
        debugPrint('⚠️ 신분증 요청 조회 실패: $idErr');
        _idRequestsFailed = true;
      }
      if (tailErr == null) {
        _prevMonthTail = results[4] as List<AttendanceModel>;
      } else {
        debugPrint('⚠️ 지난달 근태 꼬리 로드 실패: $tailErr');
        _prevMonthTail = const [];
      }
      // 어느 쪽이든 못 읽었으면 어제의 퇴근 여부를 말할 수 없다.
      _overnightUnknown = attsErr != null || tailErr != null;
      // 못 읽었으면 null(=모름) — 이전 값으로 동의를 추정하지 않는다.
      if (contractsErr != null) debugPrint('⚠️ 홈 계약 조회 실패: $contractsErr');
      _contracts = contractsErr == null
          ? results[5] as List<EmploymentContractModel>
          : null;
      _rebuildCaches();

      // [R7-P4.4E.8A] 관계가 있는 flex 공고의 슬롯만 뒤이어 읽는다.
      //   1차 계산은 슬롯 없이도 **거짓 0 을 만들지 않는다**(모르면 남긴다).
      //   슬롯이 오면 그 날짜만 정확해진다. 읽기 수는 "내가 지원한 공고 수"
      //   이고 후보 공고 수와 무관하다.
      unawaited(_loadRelationSlots(superseded));

      // 지원 내역은 홈의 숫자를 만드는 축이다 — 그것만 오류 상태로 올린다.
      if (appsErr != null) {
        if (superseded()) return; // [R6 닫기 · J17] 세션·회차가 바뀐 응답 — 상태·토스트 0(새 회차가 다시 읽는다)
        _zoneSetState(() {
          _isLoadingData = false;
          _homeLoadFailed = true;
          _mainRoundDone = true;
          _mainRoundUid = uid;
        });
        _toastAfterTour('지원 현황을 불러오지 못했어요.');
        return;
      }

      // [WORKER-HOME-CRITICAL-PATH] 홈의 숫자·일정·추천 목록은 위 1라운드로 이미 정해졌다.
      //   아래 사업장 문서는 추천 카드 **이미지**(mainImageUrl)에만 쓰인다 — 그것 때문에
      //   지원·근태·수입까지 스켈레톤으로 붙잡아 두지 않는다(LOCAL 추적: 주요 정보가
      //   1라운드 + 사업장 문서 왕복을 다 기다렸다). 값은 모두 이번 회차의 새 응답이다.
      _zoneSetState(() {
        _isLoadingData = false;
        _homeLoadFailed = false;
        _mainRoundDone = true;
        _mainRoundUid = uid;
      });
      appsOk = true; // [12-07 P5-2] 이번 회차가 지원 내역을 실제로 반영했다 — 이때만 세대를 소비한 것으로 둔다

      // ── BusinessModel 캐시 로드 — 추천 카드에 사업장 이미지·혜택 표시용
      // _getRecommendedTos 점수 기준 상위 8개 TO의 businessId만 로드한다.
      // · _getRecommendedTos는 _businessCache를 사용하지 않으므로 여기서 안전하게 호출 가능
      // · 홈에 표시되는 카드는 최대 2개이므로 상위 8개면 충분한 버퍼
      // · user가 null인 엣지케이스(로그인 직후 경쟁)에서는 전체 고유 ID 최대 8개로 폴백
      final List<String> targetBizIds;
      if (user != null) {
        final topTos = _getRecommendedTos(user);
        targetBizIds = topTos
            .map((t) => t.businessId)
            .toSet()
            .take(8)
            .toList();
      } else {
        targetBizIds =
            _publishedTos.map((t) => t.businessId).toSet().take(8).toList();
      }
      if (targetBizIds.isNotEmpty) {
        final bizResults = await Future.wait(
          targetBizIds.map((id) => _reads.businessById(id).then<BusinessModel?>((b) => b,
              onError: (Object e) { // err-ok: J14 선택 정보(추천 카드의 사업장 사진·이름)만 생략 — 공고·지원 목록은 그대로(한 사업장 실패가 홈 전체 실패가 되지 않게)
            debugPrint('⚠️ 홈 사업장 정보 조회 실패($id): $e');
            return null;
          })),
        );
        if (!mounted || superseded()) return;
        final cache = <String, BusinessModel>{};
        for (var i = 0; i < targetBizIds.length; i++) {
          final biz = bizResults[i];
          if (biz != null) cache[targetBizIds[i]] = biz;
        }
        // [PERF-P6] 보이는 두 장의 사진 받기를 카드가 그려지기 전에 출발시킨다(기다리지 않음).
        if (user != null) _precacheRecommendImages(user, cache);
        setState(() => _businessCache = cache);
      }
      // [impl_12 · P2] 이번 진입의 **완전한 성공**만 저장한다 — 공고·지원 조회 성공 · 지원 200 상한(일부) 아님 · 날짜 미선택.
      //   0장이면 옛 추천을 지운다(0장 스냅샷 저장 0). 같은 회차·같은 계정일 때만.
      if (user != null && !superseded()) {
        _saveRecommendCache(user,
            complete: tosErr == null && !_postingsFailed && !_applicationsMaybePartial && _selectedDateChip == null);
      }
    } catch (e) {
      debugPrint('❌ 홈 데이터 로드 실패: $e');
      appsOk = false; // [12-07 P5-2] 실패로 끝난 회차는 세대를 소비하지 않는다
      _wPerfDone('main', ok: false);
      if (mounted && !superseded()) { // [R6 닫기 · J17] 세션·회차가 바뀐 응답은 실패 표시·토스트 0
        // 실패를 화면 상태로 남긴다 — 토스트는 사라지고 숫자는 남는다.
        _zoneSetState(() {
          _isLoadingData = false;
          _homeLoadFailed = true;
          if (!superseded()) {
            _mainRoundDone = true;
            _mainRoundUid = uid;
          }
        });
        _toastAfterTour('홈 정보를 불러오지 못했어요. 다시 시도해 주세요');
      }
    } finally {
      _isLoadingHomeData = false;
      // 더 새 회차가 이미 출발했으면 세대 기록은 그 회차의 것이다 — 건드리지 않는다.
      if (seq == _homeLoadSeq) {
        if (!appsOk) {
          // [12-07 P5-2] 실패·중단 — 시작 때 기록한 세대를 되돌린다(다음 재노출이 다시 읽는다 · 자동 재시도 루프 0).
          _appsRevAtLoad = revBeforeLoad;
          _appsRevUid = revUidBeforeLoad;
        } else if (!isFollowUp && revAtStart != null && mounted && _appsRevisit.visible) {
          // [12-07 P5-3] 읽는 중에 지원·취소(세대 변경)가 있었고 홈이 보이는 채다 — 끝난 뒤 한 번만 다시 읽는다.
          //   숨어 있으면 읽지 않는다(다음 재노출이 세대 차이로 읽는다). 뒤이은 재조회는 또 뒤이은 재조회를 걸지 않는다.
          final rev = _reads.applicationsRevision;
          if (rev != null &&
              context.read<UserProvider>().currentUser?.uid == uid &&
              rev(uid) != revAtStart) {
            _nextLoadIsFollowUp = true;
            unawaited(_loadHomeData());
          }
        }
      }
    }
  }

  // ── [PERF-P1 · 판정289 §4 · 판정290] 구역 조정 · 일반 실패 행 · 위쪽 변화 보정 ─────────────────

  bool get _legalTerminal =>
      _legalReadiness != null && _legalReadiness!.status != LegalReadinessStatus.loading;
  bool get _renewalTerminal => _renewalProposalsLoaded || _renewalProposalsFailed;

  /// 모든 필수 출처가 terminal 인가(새 읽기 0 · 기존 필드에서 계산). ERROR 도 terminal 이다(≠ 정상 0).
  bool get _allRequiredTerminal =>
      _mainRoundDone && _seenIdsLoaded && _correctionsLoaded && _renewalTerminal && _legalTerminal;

  /// 약속 자리가 구역 '확인 중' 뼈대인가.
  bool get _promisePlaceholder =>
      !_zoneRevealed || !_mainRoundDone || (!_seenIdsLoaded && _heroTodayApp == null);

  /// 긴급 행동이 확정됐다 — 자정 퇴근(필요/모름) · 계약해지 응답(요청/모름) · 오늘 약속.
  bool get _urgentConfirmed {
    if (!_mainRoundDone) return false;
    if (_overnightUnknown || _openOvernightAttendance() != null) return true;
    if (_heroTodayApp != null) return true;
    final term = PendingTerminationSurface.from(_applications, available: !_homeLoadFailed);
    return term.isVisible || term.isUnavailable;
  }

  void _updateReveal() {
    if (_zoneRevealed) return;
    if (_revealCapPassed || _allRequiredTerminal || _urgentConfirmed) {
      _zoneRevealed = true;
      _revealTimer?.cancel();
    }
  }

  /// 구역에 영향을 주는 상태 변경은 모두 여기로 — (1) 바뀌기 **전** 기하로 보정 조건을 잡고 (2) 첫 표시 판정을 같이 한다.
  void _zoneSetState(VoidCallback fn) {
    if (!mounted) return;
    _captureZoneAnchor();
    setState(() {
      fn();
      _updateReveal();
    });
  }

  void _onLegalReadiness(LegalReadiness r) {
    _wPerfDone('legal', ok: r.status != LegalReadinessStatus.error);
    if (!mounted) return;
    _zoneSetState(() => _legalReadiness = r);
  }

  /// [판정290 D290-01] 실패한 출처만 실제로 다시 읽는다. 진행 중이면 겹쳐 부르지 않는다(홈 재조회 중에도 행은 잠긴다).
  ///   같은 uid · 같은 홈 회차의 응답만 반영한다 — 그 사이 새 홈 조회가 출발했거나 계정이 바뀌면 버린다.
  ///   성공(정상 0 포함)만 실패를 지운다. 이미 읽어 둔 성공 카드는 건드리지 않는다.
  Future<void> _retryFailedSources() async {
    if (_retryingFailedSources || _isLoadingHomeData) return;
    final uid = context.read<UserProvider>().currentUser?.uid;
    if (uid == null) return;
    final seq = _homeLoadSeq;
    bool stale() => !mounted || seq != _homeLoadSeq || context.read<UserProvider>().currentUser?.uid != uid;
    final wantId = _idRequestsFailed;
    final wantRenewal = _renewalProposalsFailed;
    if (!wantId && !wantRenewal) return;
    _zoneSetState(() => _retryingFailedSources = true);
    try {
      await Future.wait<void>([
        if (wantId)
          _reads.pendingIdCardRequests(uid).then((reqs) {
            if (stale()) return;
            _zoneSetState(() {
              _idRequestSurface = PendingIdRequestSurface.from(reqs);
              _idRequestsLoaded = true;
              _idRequestsFailed = false;
            });
          }, onError: (Object e) => debugPrint('⚠️ 신분증 요청 다시 확인 실패: $e')),
        if (wantRenewal)
          _reads.myRenewalProposals().then((list) {
            if (stale()) return;
            final now = _now();
            _zoneSetState(() {
              _renewalProposals = list.where((p) => p.isActionableAt(now)).toList();
              _renewalProposalsLoaded = true;
              _renewalProposalsFailed = false;
            });
          }, onError: (Object e) => debugPrint('⚠️ 연장 제안 다시 확인 실패: $e')),
      ]);
    } finally {
      if (mounted) _zoneSetState(() => _retryingFailedSources = false);
    }
  }


  bool _onHomeScrollNotification(ScrollNotification n) {
    if (n.depth != 0 || _selfCorrecting) return false;
    if (n is ScrollStartNotification) {
      _userScrolling = true;
      _inputEpoch++;
    } else if (n is UserScrollNotification) {
      if (n.direction != ScrollDirection.idle) {
        _userScrolling = true;
        _inputEpoch++;
      }
    } else if (n is ScrollEndNotification) {
      _userScrolling = false;
    }
    return false;
  }

  /// 표지([_zoneEndKey]) 또는 기준 블록([_anchorKey])의 **내용 좌표**(스크롤 0 기준 y). 없거나 아직 배치 전이면 null.
  double? _contentY(GlobalKey key) {
    final ro = key.currentContext?.findRenderObject();
    if (ro is! RenderBox || !ro.attached || !ro.hasSize) return null;
    final viewport = RenderAbstractViewport.maybeOf(ro);
    if (viewport == null) return null;
    return viewport.getOffsetToReveal(ro, 0.0).offset;
  }

  bool get _homeScrollIdle {
    if (!_homeScroll.hasClients) return false;
    final pos = _homeScroll.position;
    return _pointersDown == 0 && !_userScrolling && !pos.isScrollingNotifier.value;
  }

  /// 바뀌기 전 기하로 보정 조건을 잡는다 — 프레임당 1회(같은 프레임의 여러 변경은 다음 프레임 한 번의 순변화로 묶는다).
  void _captureZoneAnchor() {
    if (_zoneAnchor != null) return;
    if (!_homeScroll.hasClients) return;
    final pos = _homeScroll.position;
    if (!pos.hasContentDimensions || !pos.hasPixels) return;
    if (pos.pixels <= 0) return; // 최상단 — 자연 삽입
    if (!_homeScrollIdle) return; // 끌기·관성·hold·프로그램 스크롤 중 보정 0
    final endY = _contentY(_zoneEndKey);
    if (endY == null || endY > pos.pixels) return; // 구역 일부라도 보이면 자연 삽입
    final anchorY = _contentY(_anchorKey);
    if (anchorY == null) return;
    final anchor = _ZoneAnchor(
      position: pos,
      pixels: pos.pixels,
      viewport: pos.viewportDimension,
      endY: anchorY,
      epoch: _inputEpoch,
      seq: _homeLoadSeq,
      uid: context.read<UserProvider>().currentUser?.uid,
    );
    _zoneAnchor = anchor;
    UserHomeScreen._stat('scheduled');
    WidgetsBinding.instance.addPostFrameCallback((_) => _applyZoneAnchor(anchor));
  }

  /// 실행 직전 재검사 — 하나라도 달라졌으면 버린다(조작 뒤 누적 보정 0 · 자기 보정 재귀 0).
  void _applyZoneAnchor(_ZoneAnchor a) {
    if (!identical(_zoneAnchor, a)) return;
    _zoneAnchor = null;
    void discard() => UserHomeScreen._stat('discarded');
    if (!mounted) return discard();
    if (a.seq != _homeLoadSeq || a.uid != context.read<UserProvider>().currentUser?.uid) return discard();
    if (!_homeScroll.hasClients || !identical(_homeScroll.position, a.position)) return discard();
    final pos = _homeScroll.position;
    if (!pos.hasContentDimensions || !pos.hasPixels) return discard();
    if (_inputEpoch != a.epoch || !_homeScrollIdle) return discard();
    if ((pos.viewportDimension - a.viewport).abs() > 0.5) return discard();
    final anchorY = _contentY(_anchorKey);
    if (anchorY == null) return discard();
    final delta = anchorY - a.endY; // 카드·간격·확인 중/실패 행의 삽입·제거를 모두 담은 실제 순변화(기준 블록의 이동)
    final target = (a.pixels + delta).clamp(pos.minScrollExtent, pos.maxScrollExtent).toDouble();
    if (delta.abs() <= 0.5 || (target - pos.pixels).abs() <= 0.5) {
      UserHomeScreen._stat('noop');
      return;
    }
    _selfCorrecting = true;
    try {
      pos.jumpTo(target);
      UserHomeScreen._stat('applied');
    } finally {
      _selfCorrecting = false;
    }
  }

  // ── [DS-03] 요청 처리 후 진입점만 갱신 ─────────────────────────
  /// 홈 전체를 다시 불러오지 않는다 — 바뀐 것은 요청 목록뿐이다.
  ///
  /// [PREDEVICE-WORKER-ERROR-NOT-ZERO] 조회가 실패하면 진입점을 지우지 않고
  /// 직전 상태를 그대로 둔다. 예전에는 서비스가 빈 목록을 돌려줘 카드가 조용히
  /// 사라졌는데, 그러면 아직 남아 있는 요청을 근로자가 볼 방법이 없어진다.
  Future<void> _reloadPendingIdRequests() async {
    final uid = context.read<UserProvider>().currentUser?.uid;
    if (uid == null) return;
    try {
      final reqs = await _reads.pendingIdCardRequests(uid);
      if (!mounted) return;
      _zoneSetState(() {
        _idRequestSurface = PendingIdRequestSurface.from(reqs);
        _idRequestsLoaded = true;
        _idRequestsFailed = false;
      });
    } catch (e) {
      debugPrint('❌ 신분증 요청 갱신 실패: $e');
      if (mounted) ToastHelper.showError('요청 목록을 새로 불러오지 못했어요');
    }
  }

  /// 홈 → 기존 요청 다이얼로그. 닫힌 뒤 남은 건수를 다시 조회한다.
  /// 마지막 1건까지 처리하면 홈 진입점이 즉시 사라진다.
  Future<void> _openMyRequests(String uid) async {
    await MyRequestsDialog.show(context, applicantUid: uid);
    if (!mounted) return;
    await _reloadPendingIdRequests();
  }

  // ── 반응형 스케일: 화면 너비 기준 ──────────────────────────────
  double _s(BuildContext context) {
    final w = MediaQuery.sizeOf(context).width;
    if (w < 360) return 0.82;
    if (w < 400) return 0.92;
    if (w < 480) return 1.0;
    return 1.08;
  }


  @override
  Widget build(BuildContext context) {
    final s = _s(context);

    return Selector<UserProvider,
        ({UserModel? user, bool isAdminMode, bool isSubAdmin, bool permissionsLoaded})>(
      selector: (_, p) => (
        user: p.currentUser,
        isAdminMode: p.isAdminMode,
        isSubAdmin: p.isSubAdmin,
        permissionsLoaded: p.permissionsLoaded,
      ),
      builder: (context, data, _) {
        final up = context.read<UserProvider>();
        final user = data.user;

        return Scaffold(
          backgroundColor: AppColors.surface,
          body: SafeArea(
            bottom: false,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (user != null)
                  AccountStatusBanner(
                    accountStatus: user.accountStatus,
                    rejectedReason: user.rejectionReason,
                  ),
                // 흰 앱바 헤더 (시안 .ah)
                _buildHeader(context, s, user, up),
                Expanded(
                  child: RefreshIndicator(
                    // pull-to-refresh: 공개 공고 TTL 캐시 무효화 후 재로드
                    onRefresh: () {
                      _reads.invalidatePublishedTOsCache();
                      return _loadHomeData();
                    },
                    // [판정290 D290-02] 손가락 접촉·끌기/관성·프로그램 스크롤을 각각 본다(하나의 notifier 로 대신하지 않는다).
                    child: Listener(
                      onPointerDown: (_) {
                        _pointersDown++;
                        _inputEpoch++;
                      },
                      onPointerUp: (_) {
                        if (_pointersDown > 0) _pointersDown--;
                      },
                      onPointerCancel: (_) {
                        if (_pointersDown > 0) _pointersDown--;
                      },
                      child: NotificationListener<ScrollNotification>(
                        onNotification: _onHomeScrollNotification,
                        child: SingleChildScrollView(
                          controller: _homeScroll,
                          physics: const AlwaysScrollableScrollPhysics(
                              parent: BouncingScrollPhysics()),
                          child: _buildUserBody(context, s, up),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// 재시도 — **탭으로만** 다시 읽는다. polling·listener 를 만들지 않는다.
  Future<void> _reloadCorrections() async {
    if (_isReloadingCorrections) return;
    final uid = context.read<UserProvider>().currentUser?.uid;
    setState(() => _isReloadingCorrections = true);
    try {
      final s = await _reads.documentCorrections();
      if (!mounted) return;
      // 계정이 바뀐 뒤 늦게 온 응답을 새 화면에 얹지 않는다.
      if (context.read<UserProvider>().currentUser?.uid != uid) return;
      setState(() {
        _correctionSurface = s;
        _correctionsLoaded = true;
      });
    } finally {
      if (mounted) setState(() => _isReloadingCorrections = false);
    }
  }

  /// [PERF-P6] 추천 카드 사진 칸의 **실제 표시 폭**(dp) — 카드 LayoutBuilder 가 마지막으로 잰 값.
  ///   null = 아직 그린 적 없음(미리 불러오기를 건너뛴다) · 0 = 큰 글자로 사진 칸을 숨김(건너뛴다).
  double? _recommendImageW;

  /// 부분 파일(extension) 쪽 화면 갱신 — `setState` 는 State 하위 클래스 본문에서만 부를 수 있다.
  void _partSetState(VoidCallback fn) => setState(fn);

}
