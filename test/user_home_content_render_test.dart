import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:firebase_core/firebase_core.dart';
// ignore: depend_on_referenced_packages
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
// ignore: depend_on_referenced_packages
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ALfit/models/core/slot_model.dart';
import 'package:ALfit/models/core/application_model.dart';
import 'package:ALfit/models/core/attendance_model.dart';
import 'package:ALfit/models/core/business_model.dart';
import 'package:ALfit/models/core/id_card_access_request_model.dart';
import 'package:ALfit/models/core/renewal_proposal_model.dart';
import 'package:ALfit/models/core/to_model.dart';
import 'package:ALfit/models/core/user_model.dart';
import 'package:ALfit/models/core/user_region.dart';
import 'package:ALfit/providers/notification_provider.dart';
import 'package:ALfit/providers/user_provider.dart';
import 'package:ALfit/utils/format_helper.dart';
import 'package:ALfit/screens/user/user_home_reads.dart';
import 'support/checkin_contract_fixture.dart';
import 'support/visible_text.dart';
import 'package:ALfit/screens/user/attendance_check_screen.dart';
import 'package:ALfit/screens/user/user_home_screen.dart';
import 'package:ALfit/screens/user/my_applications_screen.dart';
import 'package:ALfit/screens/user/renewal_proposal_screen.dart';
import 'package:ALfit/screens/user/user_tab_scope.dart';
import 'package:ALfit/screens/user/dialogs/my_requests_dialog.dart';
import 'package:ALfit/screens/common/job_posting_screen.dart';
import 'package:ALfit/services/payroll_correction_service.dart';
import 'support/app_source.dart';

/// [R7-P2-1 P21-H/E] **실제 지원자 홈 위젯**을 콘텐츠와 함께 그린다.
///
///   `UserHomeReads` 경계 한 칸만 갈아끼우고 Priority Hero 판정·주간 7일·
///   지원현황 집계·수입·실패 문구는 production 경로를 그대로 지난다.
///   테스트용 카드·계산식·라벨을 복제하지 않는다.
///
///   시계 의존을 만들지 않으려고 모든 fixture 날짜를 **오늘에서 파생**한다.

class _FakeApp extends Fake
    with MockPlatformInterfaceMixin
    implements FirebaseAppPlatform {
  @override
  String get name => defaultFirebaseAppName;
  @override
  FirebaseOptions get options => const FirebaseOptions(
      apiKey: 'k', appId: 'a', messagingSenderId: 's', projectId: 'p');
}

class _FakeCore extends FirebasePlatform with MockPlatformInterfaceMixin {
  @override
  FirebaseAppPlatform app([String name = defaultFirebaseAppName]) => _FakeApp();
  @override
  Future<FirebaseAppPlatform> initializeApp({
    String? name,
    FirebaseOptions? options,
  }) async =>
      _FakeApp();
  @override
  List<FirebaseAppPlatform> get apps => [_FakeApp()];
}

/// 지원자 provider — 역할은 USER 고정. 관리자 capability 를 덧씌우지 않는다.
class _UserProviderDouble extends UserProvider {
  _UserProviderDouble({this.uid = 'u1', this.totalWorkDays = 0});

  String uid;

  /// [R7-P2 잔여] 경력이 0 이면 홈은 '첫 근무부터…' 안내를 띄우고
  ///   '근무 기록 보기' 링크를 만들지 않는다. 기본값은 기존과 같다.
  final int totalWorkDays;
  static const homeRegion =
      UserRegion(province: '서울특별시', city: '강남구', district: '역삼동');

  @override
  UserModel? get currentUser => UserModel(
        uid: uid,
        username: uid,
        name: '김근로',
        email: '$uid@alfit.local',
        role: UserRole.USER,
        homeRegion: homeRegion,
        accountStatus: 'active',
        passVerifiedAt: DateTime.now().subtract(const Duration(days: 30)),
        totalWorkDays: totalWorkDays,
      );

  @override
  bool get isSubAdmin => false;
  @override
  bool get isBusinessAdmin => false;
  @override
  bool get isSuperAdmin => false;
  @override
  bool get isAdminMode => false;
  @override
  bool get permissionsLoaded => true;

  /// 계정 전환을 흉내 낸다 — 늦은 응답 가드가 uid 를 보는지 확인용.
  void switchAccount(String next) {
    uid = next;
    notifyListeners();
  }
}

// ── 오늘에서 파생한 날짜 ────────────────────────────────────────
final DateTime _today = FormatHelper.toKstDate(DateTime.now());
DateTime _day(int offset) => _today.add(Duration(days: offset));

/// [DEVICE-MISMATCH-FIX] 화면 시계를 **오늘 KST 10:00** 으로 고정한다.
///   예전에는 시계를 주입하지 않아 화면이 실제 시각을 썼다. 홈 Hero 가
///   예정 시간이 끝난 미출근 근무에 `출근하기`를 권하지 않게 바뀐 뒤로,
///   기본 단기 근무(09:00~18:00)가 **18시 이후 실행**에서는 끝난 근무가 되어
///   이 파일의 `출근하기`·제목 기대가 실행 시각에 따라 갈렸다(10-20 18:02 실측 9건).
///   이 파일이 뜻하는 상황은 '오늘 근무가 진행 중인 시간'이다.
final DateTime _clock = () {
  final k = DateTime.now().toUtc().add(const Duration(hours: 9));
  return DateTime.utc(k.year, k.month, k.day, 10)
      .subtract(const Duration(hours: 9));
}();

const _biz = 'biz1';

/// 단기(슬롯) 지원 — `workDate` 가 실제 근무일이다.
ApplicationModel _shortTerm({
  String id = 'short1',
  required DateTime workDate,
  String status = AppStatus.confirmed,
  String businessName = '강남 물류센터',
  String workType = '피킹',
  String start = '09:00',
  String end = '18:00',
  int wage = 12000,
  DateTime? confirmedAt,
  String? terminationStatus,
}) =>
    ApplicationModel(
      id: id,
      toId: 'to_$id',
      uid: 'u1',
      businessId: _biz,
      businessName: businessName,
      toTitle: '단기 공고',
      status: status,
      selectedWorkType: workType,
      startTime: start,
      endTime: end,
      wage: wage,
      workDate: workDate,
      confirmedAt: confirmedAt,
      terminationStatus: terminationStatus,
      appliedAt: _day(-3),
    );

/// 장기 지원 — `workDate` 는 **계약 시작일(고정값)** 이고 실제 근무는
/// `workDays` 요일이 정한다. Hero 가 이 구분을 지키는지가 P21-H 의 핵심이다.
ApplicationModel _longTerm({
  String id = 'long1',
  required DateTime contractStart,
  required DateTime workEnd,
  String businessName = '역삼 편의점',
  String workType = '매장관리',
  String start = '10:00',
  String end = '19:00',
  List<String>? workDays,
  List<DateTime> leaveDates = const [],
}) =>
    ApplicationModel(
      id: id,
      toId: 'to_$id',
      uid: 'u1',
      businessId: _biz,
      businessName: businessName,
      toTitle: '장기 공고',
      status: AppStatus.confirmed,
      applicationType: AppType.longTerm,
      selectedWorkType: workType,
      startTime: start,
      endTime: end,
      wage: 12000,
      workDate: contractStart,
      workEndDate: workEnd,
      workDays: workDays ?? const ['월', '화', '수', '목', '금', '토', '일'],
      leaveDates: leaveDates,
      appliedAt: _day(-20),
    );

/// 지금 응답할 수 있는 연장 제안 — 효력 시작은 내일(시계 의존 없음).
RenewalProposalModel _proposal() => RenewalProposalModel(
      id: 'rp1',
      businessId: _biz,
      businessName: '강남 물류센터',
      workerUid: 'u1',
      oldApplicationId: 'long1',
      status: RenewalProposalStatus.pending,
      effectiveStart: _day(1),
      effectiveEnd: _day(60),
    );

/// 근태 기록 — 자정 넘긴 근무 판정용. `workDate` 는 **출근한 날**이다.
AttendanceModel _att({
  String id = 'att1',
  String applicationId = 'night1',
  String userId = 'u1',
  required DateTime workDate,
  DateTime? checkInAt,
  DateTime? checkOutAt,
  String status = AttendanceModel.statusPresent,
}) =>
    AttendanceModel(
      id: id,
      applicationId: applicationId,
      userId: userId,
      businessId: _biz,
      businessName: '강남 물류센터',
      workDate: workDate,
      workType: '상하차',
      status: status,
      wageStatus: AttendanceModel.wagePending,
      adminConfirmed: false,
      checkInAt: checkInAt,
      checkOutAt: checkOutAt,
      createdAt: workDate,
    );

BusinessModel _business() => BusinessModel(
      id: _biz,
      name: '강남 물류센터',
      ownerId: 'admin1',
      businessNumber: '000-00-00000',
      address: '서울특별시 강남구 테헤란로 1',
      category: '물류',
      subCategory: '창고',
      isApproved: true,
      createdAt: _day(-200),
    );

/// 홈이 읽는 원시 호출만 채운 경계.
UserHomeReads _reads({
  List<ApplicationModel>? applications,
  List<AttendanceModel> attendances = const [],
  List<TOModel> tos = const [],
  Object? applicationsError,
  Object? tosError,
  Object? attendancesError,
  /// n 번째 호출의 지원 목록을 직접 준다(순서 역전 재현용).
  List<Future<List<ApplicationModel>>>? applicationsByCall,
  /// n 번째 호출의 연장 제안 응답 — unawaited 꼬리의 순서 역전 재현용.
  List<Future<List<RenewalProposalModel>>>? renewalByCall,
  Map<String, int>? calls,
  /// [R7-P2 잔여] 신분증 열람 요청 — 기본값(빈 목록)은 기존과 같다.
  List<IdCardAccessRequestModel> idRequests = const [],
  /// [R7-P2 잔여] n 번째 publishedTOs 응답 — 탭 직후 원장이 바뀌는 경우용.
  List<List<TOModel>>? tosByCall,
  /// [H6] 서류 보완 surface — 기본값은 '요청 없음'(기존과 같다).
  DocumentCorrectionSurface? corrections,
  /// [H6-E] n 번째 보완 응답 — 실패 → 재시도 전이를 재현한다.
  List<DocumentCorrectionSurface>? correctionsByCall,
}) {
  var appCall = 0;
  var renewalCall = 0;
  var tosCall = 0;
  var corrCall = 0;
  // [CONTRACT-DISPATCH-B4] 홈 CTA 는 계약 동의 판정을 함께 본다 — 이 시험의 전제: 오늘 근무 계약은 양측 서명 완료.
  //   홈은 같은 Future.wait 에서 지원서를 계약보다 먼저 부른다 — 그 응답을 기다려 같은 근무의 계약을 만든다.
  Future<List<ApplicationModel>>? lastApps;
  Future<List<ApplicationModel>> appsFor() {
    final i = appCall++;
    if (applicationsByCall != null && i < applicationsByCall.length) {
      return applicationsByCall[i];
    }
    if (applicationsError != null) {
      return Future<List<ApplicationModel>>.error(applicationsError);
    }
    return Future<List<ApplicationModel>>.value(
        applications ?? const <ApplicationModel>[]);
  }
  return UserHomeReads(
    slotsForTO: (toId) async => const <SlotModel>[],
    myContracts: (uid) async {
      try {
        return completedContractsFor(
            await (lastApps ?? Future.value(const <ApplicationModel>[])));
      } catch (_) {
        return const [];
      }
    },
    myApplications: (uid) {
      if (calls != null) calls['apps'] = (calls['apps'] ?? 0) + 1;
      return lastApps = appsFor();
    },
    myMonthlyAttendances: (
        {required String userId, required int year, required int month}) async {
      if (attendancesError != null) throw attendancesError;
      return attendances;
    },
    publishedTOs: () async {
      if (tosError != null) throw tosError;
      final i = tosCall++;
      if (tosByCall != null && i < tosByCall.length) return tosByCall[i];
      return tos;
    },
    pendingIdCardRequests: (uid) async => idRequests,
    myRenewalProposals: () {
      final i = renewalCall++;
      if (renewalByCall != null && i < renewalByCall.length) {
        return renewalByCall[i];
      }
      return Future<List<RenewalProposalModel>>.value(
          const <RenewalProposalModel>[]);
    },
    businessById: (id) async => _business(),
    invalidatePublishedTOsCache: () {},
    // [H6] 서류 보완은 홈이 `unawaited` 로 따로 띄우는 **독립 읽기**다 —
    //   다른 여섯 읽기의 실패·지연에 종속시키지 않는다.
    documentCorrections: () async {
      if (calls != null) calls['corr'] = (calls['corr'] ?? 0) + 1;
      final i = corrCall++;
      if (correctionsByCall != null && i < correctionsByCall.length) {
        return correctionsByCall[i];
      }
      return corrections ?? DocumentCorrectionSurface.empty;
    },
  );
}

Future<void> _pump(
  WidgetTester tester, {
  required UserHomeReads reads,
  Size size = const Size(390, 2200),
  double textScale = 1.0,
  _UserProviderDouble? provider,
  NavigatorObserver? observer,
}) async {
  final isolationKey = UniqueKey();
  // 같은 테스트에서 두 번째 화면을 그리기 전에 앞 화면을 **내린다** —
  //   남은 State·타이머가 다음 시나리오의 로드와 섞이지 않게 한다.
  if (tester.binding.rootElement != null) {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
  }
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<UserProvider>.value(
            value: provider ?? _UserProviderDouble()),
        ChangeNotifierProvider<NotificationProvider>(
            create: (_) => NotificationProvider()),
      ],
      child: MaterialApp(
        navigatorObservers: observer == null ? const [] : [observer],
        builder: (ctx, child) => MediaQuery(
          data: MediaQuery.of(ctx)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          // 같은 타입 화면을 연달아 pump 하면 State 가 재사용돼 시나리오가
          // 섞인다 — 매 pump 를 새 State 로 격리한다.
          //   키는 **pump 당 하나**다. builder 안에서 만들면 매 rebuild 마다
          //   State 가 버려져 로드가 처음부터 다시 돈다.
          child: KeyedSubtree(key: isolationKey, child: child!),
        ),
        home: UserHomeScreen(reads: reads, clock: () => _clock),
      ),
    ),
  );
  // pumpAndSettle 은 쓰지 않는다 — 홈에 멈추지 않는 애니메이션이 있다.
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}


/// [R7-P2 잔여] 신분증 열람 요청 한 건 — 홈 카드가 보이려면 count > 0 이어야 한다.
IdCardAccessRequestModel _idRequest() => IdCardAccessRequestModel(
      id: 'req1',
      requesterId: 'admin1',
      requesterName: '박사장',
      requesterBusinessId: _biz,
      requesterBusinessName: '강남 물류센터',
      targetUserId: 'u1',
      targetUserName: '김근로',
      reason: IdCardAccessReason.incomeTax,
      status: IdCardAccessStatus.pending,
      requestedAt: _day(-1),
    );

/// 탭 전환 CTA 는 route 를 밀지 않고 root 의 탭 스코프를 부른다.
/// 무엇을 불렀는지만 적어 둔다 — 탭 쪽 소비는 P2-2 가 이미 쟀다.
class _ScopeLog {
  final List<String> calls = [];
}

Future<void> _pumpWithScope(
  WidgetTester tester, {
  required UserHomeReads reads,
  required _ScopeLog log,
  Size size = const Size(390, 2200),
  int totalWorkDays = 0,
}) async {
  if (tester.binding.rootElement != null) {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
  }
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<UserProvider>.value(
            value: _UserProviderDouble(totalWorkDays: totalWorkDays)),
        ChangeNotifierProvider<NotificationProvider>(
            create: (_) => NotificationProvider()),
      ],
      child: MaterialApp(
        home: UserTabScope(
          switchToTab: (i) => log.calls.add('switchToTab:$i'),
          switchToTabWithDate: (i, d) => log.calls
              .add('switchToTabWithDate:$i/${d.year}-${d.month}-${d.day}'),
          pendingJobDate: null,
          clearPendingJobDate: () => log.calls.add('clearPendingJobDate'),
          pendingScheduleMonth: null,
          clearPendingScheduleMonth: () => log.calls.add('clearPendingScheduleMonth'),
          switchToScheduleNow: () => log.calls.add('switchToScheduleNow'),
          // [판정285] 홈 선택일 → 일정 탭 그 날짜(root 와 같은 함수 모양).
          switchToScheduleDate: (d) => log.calls.add('switchToScheduleDate:${d.year}-${d.month}-${d.day}'),
          child: UserHomeScreen(reads: reads, clock: () => _clock),
        ),
      ),
    ),
  );
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// [R7-P2 잔여] 추천 카드용 TO — 내 city 이고 60일 안에 슬롯 날짜가 있어야
///   추천 목록에 들어간다(`_getRecommendedTos`).
TOModel _recTo({String id = 'toRec', String title = '물류센터 상하차'}) {
  final d = _day(4);
  final key = '${d.year}-${d.month.toString().padLeft(2, "0")}-${d.day.toString().padLeft(2, "0")}';
  return TOModel(
    id: id,
    businessId: _biz,
    businessName: '강남 물류센터',
    businessCity: _UserProviderDouble.homeRegion.city,
    type: 'flex',
    title: title,
    creatorUID: 'admin1',
    status: TOStatus.active,
    deadlineType: 'NONE',
    hoursBeforeStart: 0,
    workDetails: const [],
    slotDateKeys: [key],
    totalRequired: 4,
    totalConfirmed: 0,
    totalPending: 0,
    isPublished: true,
    publishMode: 'immediate',
    createdAt: _day(-2),
    statusUpdatedAt: _day(-2),
  );
}

/// [H6] 서류 재등록 보완 요청 한 건 — 급여가 아닌 서류 축을 쓴다.
DocumentCorrectionTask _correction({
  String requestId = 'cr1',
  String businessName = '강남 물류센터',
  String documentType = 'ID_CARD',
}) =>
    DocumentCorrectionTask(
      requestId: requestId,
      businessId: _biz,
      businessName: businessName,
      documentType: documentType,
      sourceDomain: 'DOCUMENT',
    );
/// [H6] 목적지가 격리에서 빌드되지 않을 수 있다(내 서류 화면은 Storage 버킷을
/// 찾는다). 그때도 **무엇이 푸시됐는지**는 사실이므로 observer 로 적는다.
class _RouteLog extends NavigatorObserver {
  final List<String> pushed = [];
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previous) {
    final w = route is MaterialPageRoute ? route.builder : null;
    pushed.add(w == null ? route.runtimeType.toString() : 'page');
    super.didPush(route, previous);
  }
}

// ── [DU371] CP03(11-11) 문구 · 조판 추종 locator(소급 14 §2-1, 홈 lib 변경 0).
//   행동 · 목적지 · 복귀 · 오류 ≠ 0 · 음성 단언은 그대로 두고, 찾는 대상만 현재 표면으로 바꾼다.
//   UH079 '오늘의 근무' → '오늘의 약속'. 이 제목은 오늘 근무 Hero(State B)와 약속 0 카드(Q7)가 함께 쓴다(_buildPriorityCard).
//     오늘 근무 Hero = 제목 '오늘의 약속' 1개 + 약속 0 문구 없음 · 없음 = 그 조합이 아님(다른 Hero · 약속 0 · 실패).
//   카드 글(_taskCardRow 제목 · 부제)은 낱말 조판(WJ) 표시 + 원문 semanticsLabel(CP03 후속 C1).
//     보이는 글자(정규화)가 원문 낭독과 같은 Text 만 찾는다 — 같은 문구의 다른 표면(오늘 Hero 진행 라벨 등)과 섞지 않는다.
//   UH086 '언제 일하고 싶으세요?' 시각 삭제 → 날짜 띠 그룹 의미 '일할 날짜 선택'.
Finder _promiseTitle() => findVisibleText('오늘의 약속');
Finder _promiseEmpty() => findVisibleText('오늘 확정된 근무가 없어요');
bool _todayHeroShown() =>
    _promiseTitle().evaluate().length == 1 && _promiseEmpty().evaluate().isEmpty;
void _expectTodayHero(bool shown, {String? reason}) {
  if (shown) {
    expect(_promiseTitle(), findsOneWidget, reason: reason);
    expect(_promiseEmpty(), findsNothing, reason: reason);
  } else {
    expect(_todayHeroShown(), isFalse, reason: reason);
  }
}

Finder _cardLine(bool Function(String label) match) => find.byWidgetPredicate((w) =>
    w is Text &&
    w.semanticsLabel != null &&
    match(w.semanticsLabel!) &&
    visibleText(w.data ?? '') == w.semanticsLabel);
Finder _checkoutCardTitle() => _cardLine((l) => l == '퇴근 기록이 필요해요');
Finder _idRequestCardTitle() => _cardLine((l) => l.contains('신분증 열람을 요청했어요'));
/// [DU595c] 서류 보완 카드도 같은 공용 배치(_taskCardRow) — 낱말 조판 표시 + 원문 semanticsLabel(판정114 §6 :99 'UHR-43/46 원문 대조 동등 갱신' · 판정177 §6).
Finder _correctionCardTitle() => _cardLine((l) => l == '신분증을 다시 등록해주세요.');
// [판정285 갱신 2026-11-26] 날짜 그룹 의미 이름 '일할 날짜 선택' → '날짜별 일정과 일자리'(띠가 일정 점도 함께 말한다).
//   같은 그룹 노드 하나를 찾는다는 뜻은 그대로다.
Finder _dateExplorerGroup() =>
    find.byWidgetPredicate((w) => w is Semantics && w.properties.label == '날짜별 일정과 일자리');

/// UH148 '$totalCount개 모두보기 ›' → 머리 행동 '전체 보기'. 같은 글자가 '내 지원 현황' 머리에도 있어,
///   추천 섹션 제목('추천 일자리' · '둘러볼 일자리')을 품은 가장 가까운 조상 묶음 안의 것만 찾는다.
Finder _recSectionAllAction() => find.byElementPredicate((e) {
      final w = e.widget;
      if (w is! Text || w.data != '전체 보기') return false;
      bool? ok;
      e.visitAncestorElements((a) {
        final titles = <String>{};
        void walk(Element x) {
          final xw = x.widget;
          if (xw is Text) titles.add(visibleText(xw.data ?? ''));
          x.visitChildren(walk);
        }

        a.visitChildren(walk);
        final hasRec = titles.contains('추천 일자리') || titles.contains('둘러볼 일자리');
        final hasOther = titles.contains('내 지원 현황');
        if (hasRec || hasOther) {
          ok = hasRec && !hasOther;
          return false;
        }
        return true;
      });
      return ok ?? false;
    });

void main() {
  setUp(() {
    // 투어를 완료로 둔다 — 아니면 첫 프레임에 투어 화면이 덮는다.
    SharedPreferences.setMockInitialValues({'tour_completed_user_home': true});
  });

  setUpAll(() async {
    FirebasePlatform.instance = _FakeCore();
    await Firebase.initializeApp();
    await initializeDateFormatting('ko_KR', null);
  });

  // ══════════════════════════════════════════════════════════
  // P21-H — Priority Hero 가 오늘 일하는 사람을 빠뜨리지 않는다
  // ══════════════════════════════════════════════════════════

  testWidgets('UHR-1 오늘 근무하는 **장기** 근무자에게 출퇴근 Hero 가 뜬다',
      (tester) async {
    // 계약 시작일은 10일 전 — 오늘이 아니다. 오늘은 근무 요일에 들어 있다.
    await _pump(
      tester,
      reads: _reads(applications: [
        _longTerm(contractStart: _day(-10), workEnd: _day(20)),
      ]),
    );

    expect(tester.takeException(), isNull);
    _expectTodayHero(true,
        reason: '장기 근무의 workDate 는 계약 시작일이라 '
            'toKstDate(workDate)==today 로는 오늘 일하는 사람이 누락됐다');
    expect(findVisibleText('오늘 10:00 출근이에요'), findsOneWidget); // [DU371] CP03 C1 Hero 제목 낱말 조판
    expect(findVisibleText('출근하기'), findsOneWidget);
    // 날짜 탐색은 Priority Hero 와 **독립된 상시 섹션**이다(설계 주석 명시).
    // 둘이 동시에 보이는 것이 정상이므로 배타 조건으로 쓰지 않는다.
    expect(_dateExplorerGroup(), findsOneWidget); // [DU371] UH086 질문 시각 삭제 → 그룹 의미 '일할 날짜 선택'
  });

  testWidgets('UHR-2 수정 전 술어(workDate==today)는 같은 fixture 에서 Hero 를 잃는다',
      (tester) async {
    // 수정 전 코드가 무엇을 했는지 **같은 production 모델**로 보여 준다.
    final app = _longTerm(contractStart: _day(-10), workEnd: _day(20));

    // 수정 전: 계약 시작일만 봤다 → 오늘이 아니다 → Hero 없음
    expect(FormatHelper.toKstDate(app.workDate) == _today, isFalse);
    // 수정 후: canonical 술어는 오늘 근무라고 답한다
    expect(app.isWorkingOnDate(_today), isTrue);

    // 그리고 화면은 수정 후 술어를 따른다.
    await _pump(tester, reads: _reads(applications: [app]));
    _expectTodayHero(true);
  });

  testWidgets('UHR-3 휴무일은 오늘 근무가 아니다 — 술어를 통째로 느슨하게 만들지 않았다',
      (tester) async {
    await _pump(
      tester,
      reads: _reads(applications: [
        _longTerm(
          contractStart: _day(-10),
          workEnd: _day(20),
          leaveDates: [_today],
        ),
      ]),
    );

    expect(tester.takeException(), isNull);
    _expectTodayHero(false,
        reason: '휴무일에 출근 CTA 를 띄우면 없는 근무를 만들어낸다');
  });

  testWidgets('UHR-4 단기 오늘 근무는 그대로 Hero 를 유지한다(회귀)', (tester) async {
    await _pump(
      tester,
      reads: _reads(applications: [_shortTerm(workDate: _today)]),
    );

    _expectTodayHero(true);
    expect(findVisibleText('오늘 09:00 출근이에요'), findsOneWidget); // [DU371] CP03 C1 Hero 제목 낱말 조판
  });

  testWidgets('UHR-5 오늘 근무가 없고 새 확정이 있으면 새 확정 Hero', (tester) async {
    await _pump(
      tester,
      reads: _reads(applications: [
        _shortTerm(
          id: 'new1',
          workDate: _day(3),
          confirmedAt: DateTime.now().subtract(const Duration(hours: 2)),
        ),
      ]),
    );

    expect(findVisibleText('새로 확정된 근무'), findsOneWidget);
    _expectTodayHero(false);
  });

  testWidgets('UHR-6 아무것도 없으면 날짜 탐색 Hero', (tester) async {
    await _pump(tester, reads: _reads(applications: const []));

    expect(_dateExplorerGroup(), findsOneWidget); // [DU371] UH086 질문 시각 삭제 → 그룹 의미 '일할 날짜 선택'
    _expectTodayHero(false);
    expect(findVisibleText('새로 확정된 근무'), findsNothing);
  });

  // ══════════════════════════════════════════════════════════
  // P21-E — 실패·0건·부분, 그리고 늦은 응답
  // ══════════════════════════════════════════════════════════

  testWidgets('UHR-7 지원 조회 실패는 `0건`이 아니라 모른다고 말한다', (tester) async {
    await _pump(
      tester,
      reads: _reads(applicationsError: Exception('network')),
    );

    expect(find.text('지원 현황을 불러오지 못했어요'), findsOneWidget);
    // 실패한 섹션마다 재시도를 준다 — 한 곳만 있으면 나머지는 막힌 채로 남는다.
    expect(findVisibleText('다시 시도'), findsWidgets);
    expect(findVisibleText('아직 지원한 일자리가 없어요'), findsNothing,
        reason: '못 읽은 것을 "없다"로 바꾸면 사용자가 지원 기록을 잃었다고 믿는다');
  });

  testWidgets('UHR-8 정상 0건은 실패와 다른 화면이다', (tester) async {
    await _pump(tester, reads: _reads(applications: const []));

    expect(findVisibleText('아직 지원한 일자리가 없어요'), findsOneWidget);
    expect(find.text('지원 현황을 불러오지 못했어요'), findsNothing);
  });

  testWidgets('UHR-9 공고만 실패하면 지원 현황은 살아 있다(부분 실패)', (tester) async {
    await _pump(
      tester,
      reads: _reads(
        applications: [_shortTerm(workDate: _today)],
        tosError: Exception('to read failed'),
      ),
    );

    expect(tester.takeException(), isNull);
    // 한 칸이 실패해도 나머지 칸은 그대로 그린다
    _expectTodayHero(true);
    expect(find.text('지원 현황을 불러오지 못했어요'), findsNothing);
  });

  testWidgets('UHR-10 홈 로드 **본문**은 같은 계정에서 겹치지 않는다', (tester) async {
    // 측정해서 남긴다: `_isLoadingHomeData` 가 진행 중 재진입을 막으므로
    //   같은 uid 의 두 로드 **본문**은 겹치지 않는다. 겹치는 것은
    //   `unawaited` 꼬리(연장 제안·보완 요청)뿐이고 그쪽이 seq 가드의
    //   실제 대상이다(UHR-15). 이 구분을 적어 두지 않으면 다음 사람이
    //   "본문에도 순서 역전이 있었다"고 읽는다.
    final slow = Completer<List<ApplicationModel>>();
    final calls = <String, int>{};

    await _pump(
      tester,
      reads: _reads(calls: calls, applicationsByCall: [slow.future]),
    );

    // 1번째가 미완인 채로 **실제 경로**(앱 복귀)로 재로드를 시도한다.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(calls['apps'], 1,
        reason: '진행 중 로드가 있으면 두 번째 로드가 아예 시작되지 않는다');

    slow.complete([_shortTerm(id: 'fresh', workDate: _today)]);
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    _expectTodayHero(true);
  });

  testWidgets('UHR-11 계정이 바뀌면 이전 사용자의 응답을 앉히지 않는다', (tester) async {
    final slow = Completer<List<ApplicationModel>>();
    final provider = _UserProviderDouble();

    await _pump(
      tester,
      provider: provider,
      reads: _reads(applicationsByCall: [slow.future]),
    );

    // 로드가 떠 있는 사이 계정이 바뀐다.
    provider.switchAccount('u2');
    await tester.pump();

    // 이전 사용자의 지원 내역이 뒤늦게 도착한다.
    slow.complete([_shortTerm(id: 'other', workDate: _today)]);
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    _expectTodayHero(false,
        reason: '다른 사람의 확정 근무가 새 계정 홈에 앉으면 안 된다');
  });

  // ══════════════════════════════════════════════════════════
  // P21-E 후속 — 돈·약속이 조회 실패로 0/없음이 되지 않는가
  // ══════════════════════════════════════════════════════════

  testWidgets('UHR-12 근태 조회 실패를 "수입이 없다"로 말하지 않는다', (tester) async {
    await _pump(
      tester,
      reads: _reads(
        applications: const [],
        attendancesError: Exception('attendance read failed'),
      ),
    );

    expect(tester.takeException(), isNull);
    // [DU254] 홈은 이 문구를 keepWords 로 그린다(DU203) — 원문 find.text 는 늘 0개라 이 단언이 거짓 통과했다.
    expect(findVisibleText('아직 표시할 수입 금액이 없어요'), findsNothing,
        reason: '못 읽은 달을 "번 돈이 없다"로 말하면 미지급을 놓친다');
    expect(find.text('확인 못함'), findsWidgets,
        reason: '근무 완료·예상 수입은 근태에서 나온다 — 모르면 모른다고 말한다');
    expect(find.text('이번 달 근무 기록을 불러오지 못했어요 · 다시 시도'), findsOneWidget);
  });

  testWidgets('UHR-13 정상 0원은 실패와 다른 화면이다', (tester) async {
    await _pump(tester, reads: _reads(applications: const []));

    expect(findVisibleText('아직 표시할 수입 금액이 없어요'), findsOneWidget); // [DU254] 보이는 글자 기준(DU203 keepWords)
    expect(find.text('확인 못함'), findsNothing);
  });

  testWidgets('UHR-14 계약해지 요청은 확인 못하면 "없음"으로 접지 않는다', (tester) async {
    // 지원 조회 실패 → 계약해지 표면이 UNKNOWN. D+3 자동 승인되는 일이라
    // 침묵이 가장 위험하다.
    await _pump(
      tester,
      reads: _reads(applicationsError: Exception('network')),
    );

    expect(find.text('계약해지 요청을 확인하지 못했어요'), findsOneWidget);
  });

  testWidgets('UHR-15 늦게 온 이전 로드의 연장 제안이 현재 화면을 덮지 않는다',
      (tester) async {
    // 연장 제안은 `unawaited` 꼬리라 `_isLoadingHomeData` 직렬화 밖이다 —
    //   같은 uid 에서도 **실제로** 순서 역전이 가능한 경로다(seq 가드의 대상).
    final slowRenewal = Completer<List<RenewalProposalModel>>();
    final calls = <String, int>{};

    await _pump(
      tester,
      reads: _reads(
        calls: calls,
        applications: const [],
        renewalByCall: [
          slowRenewal.future, // 1번째 로드의 꼬리 — 아주 늦게 온다
          Future.value(const <RenewalProposalModel>[]), // 2번째 로드 — 제안 없음
        ],
      ),
    );

    // 1번째 로드는 이미 끝났다(꼬리만 떠 있다) → 2번째 로드를 **실제 경로**로
    //   깨운다: 앱 복귀(didChangeAppLifecycleState → _autoRefresh).
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(calls['apps'], greaterThanOrEqualTo(2),
        reason: '두 번째 로드가 시작돼야 순서 역전을 볼 수 있다');

    // 이제 1번째 로드의 꼬리가 낡은 제안을 들고 도착한다.
    slowRenewal.complete([_proposal()]);
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(findVisibleText('계약 연장 제안'), findsNothing,
        reason: '이미 사라진 제안이 낡은 응답으로 되살아나면 안 된다');
  });

  testWidgets('UHR-16 살아 있는 연장 제안은 그대로 보인다(회귀)', (tester) async {
    await _pump(
      tester,
      reads: _reads(
        applications: const [],
        renewalByCall: [Future.value([_proposal()])],
      ),
    );

    expect(findVisibleText('계약 연장 제안'), findsOneWidget);
    expect(find.text('확인하기'), findsOneWidget);
  });

  // ══════════════════════════════════════════════════════════
  // P21-R 후속 — CTA 가 같은 대상을 여는가 (production navigation)
  // ══════════════════════════════════════════════════════════

  testWidgets('UHR-17 `출근하기` 는 실제로 출퇴근 화면을 연다', (tester) async {
    await _pump(
      tester,
      reads: _reads(applications: [_shortTerm(workDate: _today)]),
    );

    _expectTodayHero(true);
    await tester.tap(findVisibleText('출근하기'));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(find.byType(AttendanceCheckScreen), findsOneWidget,
        reason: 'Hero 의 출근 CTA 가 출퇴근 화면으로 가야 한다');
    // 목적지는 인자를 받지 않는다 — 대상 동일성은 **같은 canonical 술어**가
    //   보장한다(두 화면 모두 isWorkingOnDate). 그 계약을 소스로 고정한다.
    final home = readAppSource('lib/screens/user/user_home_screen.dart');
    final dest =
        File('lib/screens/user/attendance_check_screen.dart').readAsStringSync();
    expect(home.contains('isWorkingOnDate(today)'), isTrue);
    expect(dest.contains('isWorkingOnDate(todayStart)'), isTrue);
  });

  // ══════════════════════════════════════════════════════════
  // P21-R 잔여 — 자정 넘긴 근무의 퇴근 진입점
  // ══════════════════════════════════════════════════════════

  /// (A) 23시 출근 → 익일 미퇴근. 어제 기록이 진행 중이다.
  List<AttendanceModel> ongoingYesterday() =>
      [_att(workDate: _day(-1), checkInAt: _day(-1).add(const Duration(hours: 23)))];

  testWidgets('UHR-18 (A) 자정 넘긴 근무는 Home 에서 퇴근으로 갈 수 있다',
      (tester) async {
    await _pump(
      tester,
      reads: _reads(
        applications: [
          _shortTerm(id: 'night1', workDate: _day(-1), start: '23:00', end: '06:00'),
        ],
        attendances: ongoingYesterday(),
      ),
    );

    expect(tester.takeException(), isNull);
    expect(_checkoutCardTitle(), findsOneWidget,
        reason: '출근했고 퇴근이 남은 근무에 Home 진입점이 있어야 한다');
    expect(findVisibleText('퇴근하기'), findsOneWidget);
    // 어제 근무를 "오늘 출근"으로 둔갑시키지 않는다.
    _expectTodayHero(false);
  });

  testWidgets('UHR-19 (A) 퇴근 CTA 는 실제로 출퇴근 화면을 연다', (tester) async {
    await _pump(
      tester,
      reads: _reads(
        applications: [
          _shortTerm(id: 'night1', workDate: _day(-1), start: '23:00', end: '06:00'),
        ],
        attendances: ongoingYesterday(),
      ),
    );

    await tester.tap(findVisibleText('퇴근하기'));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(AttendanceCheckScreen), findsOneWidget);

    // 목적지는 인자를 받지 않는다 — 대상 동일성은 **같은 제외 술어**가 만든다.
    final dest =
        File('lib/screens/user/attendance_check_screen.dart').readAsStringSync();
    final home =
        readAppSource('lib/screens/user/user_home_screen.dart');
    for (final token in [
      "att.status == 'missed_checkout'",
      "AttendanceModel.statusNoShow",
      "AttendanceModel.statusAbsent",
    ]) {
      expect(dest.contains(token), isTrue, reason: token);
      expect(home.contains(token), isTrue, reason: token);
    }
  });

  testWidgets('UHR-20 (B) 자정 전 정상 퇴근한 근무는 카드가 없다', (tester) async {
    await _pump(
      tester,
      reads: _reads(
        applications: [_shortTerm(id: 'night1', workDate: _day(-1))],
        attendances: [
          _att(
            workDate: _day(-1),
            checkInAt: _day(-1).add(const Duration(hours: 9)),
            checkOutAt: _day(-1).add(const Duration(hours: 18)),
          ),
        ],
      ),
    );

    expect(_checkoutCardTitle(), findsNothing);
  });

  testWidgets('UHR-21 (C) 미출근·NO_SHOW·자동처리에는 퇴근 CTA 를 만들지 않는다',
      (tester) async {
    // 마지막 항목은 **양성 대조**다 — 같은 반복 장치에서 카드가 실제로
    //   나타나는 것을 보여 주지 않으면 findsNothing 들이 공허할 수 있다.
    final cases = <({AttendanceModel att, bool shows, String why})>[
      (att: _att(workDate: _day(-1)), shows: false, why: '출근 기록 없음'),
      (
        att: _att(workDate: _day(-1), status: AttendanceModel.statusNoShow),
        shows: false,
        why: 'NO_SHOW'
      ),
      (
        att: _att(
            workDate: _day(-1),
            checkInAt: _day(-1).add(const Duration(hours: 23)),
            status: 'missed_checkout'),
        shows: false,
        why: '자동 처리됨'
      ),
      (
        att: _att(
            workDate: _day(-1),
            checkInAt: _day(-1).add(const Duration(hours: 23)),
            status: AttendanceModel.statusAbsent),
        shows: false,
        why: 'absent'
      ),
      (
        att: _att(
            workDate: _day(-1),
            checkInAt: _day(-1).add(const Duration(hours: 23))),
        shows: true,
        why: '양성 대조 — 출근했고 퇴근이 남았다'
      ),
    ];

    for (final c in cases) {
      await _pump(
        tester,
        reads: _reads(
          applications: [_shortTerm(id: 'night1', workDate: _day(-1))],
          attendances: [c.att],
        ),
      );
      expect(_checkoutCardTitle(),
          c.shows ? findsOneWidget : findsNothing,
          reason: c.why);
    }
  });

  testWidgets('UHR-22 (C2) 취소된 지원서의 어제 기록은 제외한다', (tester) async {
    await _pump(
      tester,
      reads: _reads(
        applications: [
          _shortTerm(id: 'night1', workDate: _day(-1), status: AppStatus.canceled),
        ],
        attendances: ongoingYesterday(),
      ),
    );

    expect(_checkoutCardTitle(), findsNothing);
  });

  testWidgets('UHR-23 (D) 어제 퇴근 + 오늘 근무는 **둘 다** 보인다', (tester) async {
    await _pump(
      tester,
      reads: _reads(
        applications: [
          _shortTerm(id: 'night1', workDate: _day(-1), start: '23:00', end: '06:00'),
          _shortTerm(id: 'today1', workDate: _today),
        ],
        attendances: ongoingYesterday(),
      ),
    );

    expect(_checkoutCardTitle(), findsOneWidget);
    expect(findVisibleText('퇴근하기'), findsOneWidget);
    _expectTodayHero(true,
        reason: '퇴근 카드가 오늘 근무를 가리면 안 된다');
    expect(findVisibleText('출근하기'), findsOneWidget);
  });

  testWidgets('UHR-24 (E) 근태를 못 읽으면 "퇴근 남지 않음"으로 말하지 않는다',
      (tester) async {
    await _pump(
      tester,
      reads: _reads(
        applications: [_shortTerm(id: 'night1', workDate: _day(-1))],
        attendancesError: Exception('attendance read failed'),
      ),
    );

    expect(find.text('어제 근무의 퇴근 여부를 확인하지 못했어요'), findsOneWidget);
    expect(_checkoutCardTitle(), findsNothing,
        reason: '모르는 상태에서 퇴근 CTA 를 지어내지 않는다');
  });

  testWidgets('UHR-25 (E2) 지원 내역을 못 읽으면 퇴근 CTA 를 만들지 않는다',
      (tester) async {
    await _pump(
      tester,
      reads: _reads(
        applicationsError: Exception('network'),
        attendances: ongoingYesterday(),
      ),
    );

    expect(_checkoutCardTitle(), findsNothing,
        reason: '확정 여부를 확인할 수 없으면 거짓 CTA 를 만들지 않는다');
    expect(find.text('지원 현황을 불러오지 못했어요'), findsOneWidget);
  });

  testWidgets('UHR-26 (F) 자정 전에는 Hero, 자정 후에는 퇴근 카드 — 빈틈이 없다',
      (tester) async {
    // 자정 **전**: 같은 근무가 오늘이라 Hero 가 받는다.
    await _pump(
      tester,
      reads: _reads(
        applications: [_shortTerm(id: 'night1', workDate: _today, start: '23:00', end: '06:00')],
        attendances: [
          _att(workDate: _today, checkInAt: DateTime.now()),
        ],
      ),
    );
    _expectTodayHero(true);
    expect(_checkoutCardTitle(), findsNothing,
        reason: '오늘 진행 중인 근무는 Hero 의 몫이다 — 두 번 말하지 않는다');

    // 자정 **후**: 같은 근무가 어제가 되면 퇴근 카드가 받는다.
    await _pump(
      tester,
      reads: _reads(
        applications: [_shortTerm(id: 'night1', workDate: _day(-1), start: '23:00', end: '06:00')],
        attendances: ongoingYesterday(),
      ),
    );
    expect(_checkoutCardTitle(), findsOneWidget);
  });

  testWidgets('UHR-27 다른 사람의 근태 기록은 내 홈에 CTA 를 만들지 않는다',
      (tester) async {
    await _pump(
      tester,
      reads: _reads(
        applications: [_shortTerm(id: 'night1', workDate: _day(-1))],
        attendances: [
          _att(
              userId: 'someone-else',
              workDate: _day(-1),
              checkInAt: _day(-1).add(const Duration(hours: 23))),
        ],
      ),
    );

    expect(_checkoutCardTitle(), findsNothing);
  });

  test('UHR-28 퇴근 술어의 어제는 **KST 근무일**이다 — 기기 시간대가 바꾸지 못한다', () {
    // DATE_ONLY canonical 은 KST 자정 instant 다(P1-3 temporal owner).
    //   홈은 비교 양쪽을 모두 FormatHelper.toKstDate 로 정규화한다.
    final home =
        readAppSource('lib/screens/user/user_home_screen.dart');
    final body = home.substring(home.indexOf('AttendanceModel? _openOvernightAttendance('));
    final until = body.substring(0, body.indexOf('Widget _buildOvernightCheckoutCard('));
    expect(until.contains('FormatHelper.toKstDate(_now())'), isTrue);
    // 시계 주입은 production 에서 앱 시계(AppClock.now · 시험 고정 외에는 DateTime.now 와 같음)로 떨어진다.
    expect(home.contains('DateTime _now() => (widget.clock ?? AppClock.now)();'),
        isTrue);
    expect(until.contains('FormatHelper.toKstDate(att.workDate) != yesterday'), isTrue);
    // 기기 로컬 자정으로 어제를 만들지 않는다.
    expect(until.contains('DateTime(now.year'), isFalse);

    // [R7-P2-1 잔여] 목적지도 같은 기준이어야 홈이 보낸 근무를 찾는다.
    final dest =
        File('lib/screens/user/attendance_check_screen.dart').readAsStringSync();
    expect(dest.contains('FormatHelper.toKstDate(today)'), isTrue);
    // 주석에 남은 설명이 아니라 **코드**를 본다.
    expect(dest.contains('final todayStart = DateTime('), isFalse,
        reason: '기기 로컬 자정으로 오늘/어제를 만들면 비-KST 기기에서 하루 어긋난다');
  });

  // ══════════════════════════════════════════════════════════
  // P21-N/H — 좁은 화면·큰 배율에서 내용이 살아 있는지
  // ══════════════════════════════════════════════════════════

  for (final size in const [Size(320, 2400), Size(360, 2400), Size(412, 2400)]) {
    for (final scale in const [1.3, 2.0]) {
      testWidgets(
          'UHR-R ${size.width.toInt()}dp × $scale 배율 — 예외 없이 Hero·지원현황을 그린다',
          (tester) async {
        await _pump(
          tester,
          size: size,
          textScale: scale,
          reads: _reads(
            attendances: ongoingYesterday(),
            applications: [
            _shortTerm(
              workDate: _today,
              businessName: '서울특별시 강남구 테헤란로 물류센터 제2창고',
              workType: '상하차 및 분류 보조 업무',
              wage: 1250000,
            ),
            // 어제 진행 중인 근무도 함께 — 퇴근 카드까지 같은 조합에서 잰다.
            _shortTerm(
                id: 'night1',
                workDate: _day(-1),
                businessName: '서울특별시 강남구 테헤란로 물류센터 제2창고',
                start: '23:00',
                end: '06:00'),
          ]),
        );

        expect(tester.takeException(), isNull);
        _expectTodayHero(true);
        expect(findVisibleText('출근하기'), findsOneWidget);
        expect(_checkoutCardTitle(), findsOneWidget);
        expect(findVisibleText('퇴근하기'), findsOneWidget);
        expect(findVisibleText('내 지원 현황'), findsOneWidget); // [DU254] 섹션 제목 keepWords(DU194 C3) · [DU371] UH098
      });
    }
  }

  // ══════════════════════════════════════════════════════════
  // [R7-P2 잔여] P21-R — 남은 Home CTA 의 실제 탭
  //
  //   기존 실행은 #1(UHR-17) 과 #9(IMK-4) 뿐이다. 후속 보고의 "잔여 9" 는
  //   #10 을 URN-2 로 세었기 때문인데, URN-2 는 **하단 탭바**를 누른 것이고
  //   홈의 `일정 ›` CTA 가 아니다 → 실제 잔여는 **10경로**였다.
  //   상태 변경 확정 버튼은 누르지 않는다.
  // ══════════════════════════════════════════════════════════

  testWidgets('UHR-31 (#3) 확인하기 는 그 제안 id 로 연장 제안 화면을 연다',
      (tester) async {
    await _pump(
      tester,
      reads: _reads(
        applications: const [],
        renewalByCall: [Future.value([_proposal()])],
      ),
    );

    await tester.tap(find.text('확인하기'));
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    final pushed = tester.widget<RenewalProposalScreen>(
        find.byType(RenewalProposalScreen, skipOffstage: false));
    expect(pushed.focusProposalId, _proposal().id,
        reason: '홈이 가리킨 제안과 다른 제안을 열면 다른 약속을 만진다');
  });

  testWidgets('UHR-32 (#2) 새 확정 카드는 내 지원 목록을 연다 — 대상 인자는 없다',
      (tester) async {
    await _pump(
      tester,
      reads: _reads(applications: [
        _shortTerm(
            id: 'newly',
            workDate: _day(3),
            confirmedAt: DateTime.now().subtract(const Duration(hours: 5))),
      ]),
    );
    expect(findVisibleText('새로 확정된 근무'), findsOneWidget);

    await tester.tap(find.text('근무 확인하기')); // [DU371] CP03 Q4 제목은 카드 밖 — 카드 전체 탭 대상의 주 행동 글자
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    final pushed = tester.widget<MyApplicationsScreen>(
        find.byType(MyApplicationsScreen, skipOffstage: false));
    // 목적지는 focus 인자를 받지 않는다 — 목록이 스스로 다시 읽는다.
    //   초대 배너(UHR-33 아래)와 달리 특정 탭을 지정하지 않는다.
    expect(pushed.initialTabIndex, 0);
  });

  testWidgets('UHR-33 (#4/#5) 신분증 요청과 계약해지 응답은 홈에서 각각의 카드다',
      (tester) async {
    await _pump(
      tester,
      reads: _reads(
        applications: [
          _shortTerm(
              id: 'term1', workDate: _day(6), terminationStatus: 'PENDING'),
        ],
        idRequests: [_idRequest()],
      ),
    );

    // 의미가 다른 두 요청을 한 카드로 합치지 않는다.
    expect(_idRequestCardTitle(), findsOneWidget);
    expect(find.textContaining('계약해지를 요청했어요'), findsOneWidget);
    expect(_cardLine((l) => l == '확인하고 승인 또는 거절해 주세요'), findsOneWidget); // [DU371] C1 부제 조판
    expect(find.text('확인하고 동의 또는 거절해 주세요'), findsOneWidget);
  });

  // [판정285 갱신 2026-11-26] `이번 주 일정 › 일정 보기` 섹션은 지웠다. 같은 계약(route 를 밀지 않고 일정 탭으로 전환)을
  //   새 경로 — 날짜띠에서 고른 날의 「내 일정에서 보기」(그 날짜를 넘긴다) — 로 확인한다.
  testWidgets('UHR-34 (#10) 일정 › 는 route 를 밀지 않고 일정 탭으로 전환한다',
      (tester) async {
    final log = _ScopeLog();
    final day = _day(1);
    await _pumpWithScope(tester,
        reads: _reads(applications: [_shortTerm(workDate: day)]), log: log);

    const wd = ['월', '화', '수', '목', '금', '토', '일'];
    final cell = find.byWidgetPredicate((w) =>
        w is Semantics &&
        w.properties.button == true &&
        (w.properties.label ?? '').startsWith('${day.month}월 ${day.day}일 ${wd[day.weekday - 1]}요일'));
    expect(cell, findsOneWidget);
    await tester.ensureVisible(cell);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(cell);
    // 선택일 요약은 AnimatedSize(220ms)로 펼쳐진다 — 프레임을 여러 번 흘려 펼침이 끝난 뒤 누른다(한 번의 pump 는 한 프레임).
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    final cta = find.bySemanticsLabel('내 일정에서 보기');
    expect(cta, findsOneWidget);
    await tester.ensureVisible(cta);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(cta);
    await tester.pump(const Duration(milliseconds: 300));

    expect(log.calls, contains('switchToScheduleDate:${day.year}-${day.month}-${day.day}'));
    expect(log.calls.where((c) => c.startsWith('switchToTab:')), isEmpty);
  });

  testWidgets('UHR-35 (#11) 근무 기록 보기 는 현재 달 리셋을 요청한다',
      (tester) async {
    final log = _ScopeLog();
    // 경력 섹션은 홈 아래쪽이다 — 화면을 길게 잡아 실제로 빌드시킨다.
    await _pumpWithScope(tester,
        reads: _reads(applications: const []),
        log: log,
        size: const Size(390, 5200),
        totalWorkDays: 12);

    final cta = find.text('근무 기록 보기');
    expect(cta, findsOneWidget);
    await tester.tap(cta);
    await tester.pump(const Duration(milliseconds: 300));

    // 일반 탭 전환이 아니라 **월 리셋까지 포함한** 전용 경로다.
    expect(log.calls, contains('switchToScheduleNow'));
    expect(log.calls, isNot(contains('switchToTab:2')));
  });


  testWidgets('UHR-36 (#8) 초대 배너는 초대 탭(6)으로 연다', (tester) async {
    await _pump(
      tester,
      reads: _reads(applications: [
        _shortTerm(id: 'inv1', workDate: _day(4), status: AppStatus.invited),
      ]),
    );

    final banner = find.text('업무 초대가 1건 있어요'); // [DU371] UH039
    expect(banner, findsOneWidget);
    await tester.tap(banner);
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    final pushed = tester.widget<MyApplicationsScreen>(
        find.byType(MyApplicationsScreen, skipOffstage: false));
    // 목록 전체가 아니라 **초대 탭**으로 간다 — UHR-32 와 다른 대상이다.
    expect(pushed.initialTabIndex, 6);
  });

  // [정정] 아래는 **추천 섹션의 `N개 모두보기 ›`** 이고, 표 A 의 #12 가 아니다.
  //   #12 의 문구는 날짜 칩 아래 서는 `N월 N일 일자리 N개 보기` 다.
  testWidgets('UHR-37 추천 섹션 모두보기는 일자리 탭으로 간다', (tester) async {
    final log = _ScopeLog();
    await _pumpWithScope(
      tester,
      reads: _reads(
        applications: const [],
        tos: [
          _recTo(id: 'r1', title: '추천1'),
          _recTo(id: 'r2', title: '추천2'),
          _recTo(id: 'r3', title: '추천3'),
        ],
      ),
      log: log,
      size: const Size(390, 5200),
    );

    // [판정286 갱신 2026-11-26] 추천 머리 `전체 보기`(3건 이상일 때만)는 대체됐다 — 일자리 섹션 맨 아래 탐색 행동 하나
    //   `일자리 더 보기`(공고 수와 무관하게 항상)다. 같은 목적지(날짜 없는 일자리 탭) 계약을 확인한다.
    expect(_recSectionAllAction(), findsNothing, reason: '머리 전체 보기 0');
    final all = find.ancestor(of: findVisibleText('일자리 더 보기'), matching: find.byType(OutlinedButton));
    expect(all, findsOneWidget);
    await tester.ensureVisible(all);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(all.first);
    await tester.pump(const Duration(milliseconds: 300));

    // 날짜를 고르지 않았으므로 날짜를 넘기지 않는다.
    expect(log.calls, contains('switchToTab:1'));
    expect(
        log.calls.where((c) => c.startsWith("switchToTabWithDate")), isEmpty);

    // ── 표 A #12(`N월 N일 일자리 N개 보기` → switchToTabWithDate)는 NOT SEEN.
    //    그 CTA 는 날짜 칩이 선택돼야 서고, 칩은 날짜 숫자 Text 로만 식별되며
    //    그 날의 공고/확정 유무로 탭이 막혀 있다. 격리에서 칩 선택을 재현하지
    //    못했고 억지로 맞추지 않았다. 소스 계약은 홈 한 곳에 있다:
    //      _selectedDateChip != null
    //        ? switchToTabWithDate(1, 그 날짜) : switchToTab(1)
  });


  testWidgets('UHR-38 (#4/#5) 두 카드는 같은 요청 인박스를 열고, 닫으면 홈으로 온다',
      (tester) async {
    await _pump(
      tester,
      reads: _reads(
        applications: [
          _shortTerm(
              id: 'term2', workDate: _day(6), terminationStatus: 'PENDING'),
        ],
        idRequests: [_idRequest()],
      ),
    );

    // 신분증 카드 → 인박스
    await tester.tap(_idRequestCardTitle());
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(MyRequestsDialog), findsOneWidget);

    // 닫기까지만 — 승인·거절·동의 버튼은 누르지 않는다.
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(MyRequestsDialog), findsNothing);
    expect(find.textContaining('계약해지를 요청했어요'), findsOneWidget,
        reason: '닫으면 홈의 두 카드가 그대로 있어야 한다');

    // 해지 카드 → **같은** 인박스
    await tester.tap(find.textContaining('계약해지를 요청했어요'));
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(MyRequestsDialog), findsOneWidget);
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    // ── 인박스 **안의** 카드 내용은 여기서 보지 않는다.
    //    `MyRequestsDialog` 는 읽기 경계가 없고 싱글턴 4읽기를 Future.wait 한다
    //    (스케줄 변경·신분증·해지·중간정산). 가짜 시계에서 그 future 는 끝나지
    //    않으므로 인박스 내부는 **NOT SEEN** 으로 남긴다.
  });


  testWidgets('UHR-40 (#7) 추천 카드는 그 TO 를 스냅샷으로 연다', (tester) async {
    final to = _recTo();
    await _pump(tester, reads: _reads(applications: const [], tos: [to]));

    final card = find.text(to.title);
    expect(card, findsWidgets, reason: '추천 카드가 보여야 탭할 수 있다');
    await tester.tap(card.first);
    for (var i = 0; i < 14; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    final pushed = tester.widget<JobPostingScreen>(
        find.byType(JobPostingScreen, skipOffstage: false));
    // 12경로 중 **이 하나만** 모델 스냅샷을 넘긴다.
    expect(pushed.to?.id, to.id);
  });



  testWidgets('UHR-41 (#12) 날짜 칩을 고르면 그 날짜 CTA 가 서고, 날짜를 함께 넘긴다',
      (tester) async {
    final log = _ScopeLog();
    final pick = _day(3);
    await _pumpWithScope(
      tester,
      // 그 날 확정 근무가 있으면 칩이 눌린다(`_confirmedDateSet`).
      reads: _reads(applications: [_shortTerm(id: 'c1', workDate: pick)]),
      log: log,
      size: const Size(390, 5200),
    );

    // 날짜 CTA 는 칩을 고르기 전에는 없다.
    // [DU254] CTA 글은 keepWords(DU194 C2) — 원문 textContaining 은 섹션 제목만 잡아 버튼 조상을 못 찾았다.
    final dateCta = findVisibleTextContaining('${pick.month}월 ${pick.day}일 일자리');
    expect(dateCta, findsNothing);

    // 같은 숫자 Text 가 여러 개일 수 있다 — CTA 가 설 때까지 후보를 눌러 본다.
    final candidates = find.text('${pick.day}');
    expect(candidates, findsWidgets,
        reason: '날짜 띠에 그 날 칩이 있어야 한다');
    for (var k = 0; k < candidates.evaluate().length; k++) {
      await tester.tap(candidates.at(k), warnIfMissed: false);
      await tester.pump(const Duration(milliseconds: 400));
      if (dateCta.evaluate().isNotEmpty) break;
    }
    // 섹션 제목도 같은 날짜를 말할 수 있다 — 여러 개일 수 있다.
    expect(dateCta, findsWidgets,
        reason: '칩을 고르면 그 날짜의 일자리 보기 CTA 가 서야 한다');

    // 섹션 제목이 아니라 **버튼**을 누른다 — 조상으로 좁힌다.
    // [판정286 갱신 2026-11-26] 날짜 CTA 는 날짜 영역의 채움 버튼이 아니라 일자리 섹션 맨 아래 보조(아웃라인) 버튼이다.
    final button = find.ancestor(of: dateCta, matching: find.byType(OutlinedButton));
    expect(button, findsOneWidget, reason: '날짜 CTA 는 버튼이다');
    await tester.ensureVisible(button);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(button);
    await tester.pump(const Duration(milliseconds: 300));

    // 같은 CTA 가 **고른 날짜를 함께** 넘긴다(UHR-37 의 다른 갈래).
    expect(
        log.calls,
        contains(
            'switchToTabWithDate:1/${pick.year}-${pick.month}-${pick.day}'));
  });

  testWidgets('UHR-42 (#7) 탭 뒤 홈 목록이 바뀌어도 열린 대상은 그 TO 다',
      (tester) async {
    final opened = _recTo(id: 'toOpen', title: '열린공고');
    final other = _recTo(id: 'toOther', title: '나중공고');
    await _pump(
      tester,
      // 첫 조회는 열 대상을, 두 번째 조회는 **다른 목록**을 준다.
      reads: _reads(applications: const [], tosByCall: [
        [opened],
        [other],
      ]),
    );

    await tester.tap(find.text(opened.title).first);
    for (var i = 0; i < 14; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    final pushed = tester.widget<JobPostingScreen>(
        find.byType(JobPostingScreen, skipOffstage: false));
    // 스냅샷을 넘기는 유일한 경로이므로, 목록이 낡아도 **연 대상은 그 TO** 다.
    expect(pushed.to?.id, opened.id);
    expect(pushed.to?.id, isNot(other.id));
  });



  // ══════════════════════════════════════════════════════════
  // [R7-P2 잔여 H6] 서류 보완 Home CTA
  //
  //   이 읽기는 다른 여섯과 다르다: `unawaited` 로 따로 띄우고, 실패를
  //   throw 하지 않고 `loadFailed` surface 로 돌려준다. 그래서 다른 읽기의
  //   실패·지연이 이 카드를 막지 않는다.
  // ══════════════════════════════════════════════════════════

  testWidgets('UHR-43 (#6) 진행 중인 보완 요청은 카드로 서고 내 서류로 연다',
      (tester) async {
    final routes = _RouteLog();
    await _pump(
      tester,
      reads: _reads(
        applications: const [],
        corrections:
            DocumentCorrectionSurface.loaded([_correction()]),
      ),
      observer: routes,
    );

    // 무엇을 해야 하는지 · 왜 필요한지(사업장 문맥) · 행동
    expect(_correctionCardTitle(), findsOneWidget);
    expect(_cardLine((l) => l == '강남 물류센터에서 서류 재등록을 요청했어요'), findsOneWidget);
    expect(find.text('등록하기'), findsOneWidget);

    final card = _correctionCardTitle();
    await tester.ensureVisible(card);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(card);
    for (var i = 0; i < 14; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    // 목적지는 계정 스코프다 — 요청 키를 넘기지 않고 내 서류가 다시 읽는다.
    //   그 화면은 **이 하네스에서만** Storage 버킷을 못 찾아 빌드가 깨진다
    //   (아래 fake `FirebaseOptions` 에 `storageBucket` 이 없다). 그래도
    //   **route 가 푸시됐다는 사실**은 남으므로 그것을 센다.
    //   목적지 본문·대상 일치는 버킷을 채운 별도 하네스에서 실제로 렌더해
    //   확인했다 — `test/document_destination_target_test.dart` (H6-D).
    expect(routes.pushed.length, greaterThan(1),
        reason: '카드를 눌렀으면 새 화면이 푸시돼야 한다');
    expect(tester.takeException().toString(), contains('no-bucket'),
        reason: '깨진 곳은 목적지 빌드이고, 이동 자체는 일어났다');
  });

  testWidgets('UHR-44 (#6) 요청이 없으면 카드가 없다 (정상 대조)', (tester) async {
    await _pump(tester,
        reads: _reads(
            applications: const [],
            corrections: DocumentCorrectionSurface.empty));

    expect(find.text('등록하기'), findsNothing);
    expect(findVisibleTextContaining('다시 등록해주세요'), findsNothing);
  });

  testWidgets('UHR-45 (#6→H6-E) 조회 실패는 실패라고 말한다 — 없음과 다르다',
      (tester) async {
    await _pump(tester,
        reads: _reads(
            applications: const [],
            corrections: DocumentCorrectionSurface.failed));

    // ── [R7-P2-1 후속 H6-E] 갱신. 이전 기대값은 "실패도 카드가 없다" 였다.
    //    그때 남긴 관찰: 없음(UHR-44)과 실패가 화면에서 **구별되지 않는다.**
    //    owner 로 지목했던 내 서류 화면이 이 읽기를 **아예 하지 않아서**
    //    (grep 0건) 사용자는 어디서도 단서를 못 받았다 → 고쳤다.
    expect(find.text('서류 요청을 확인하지 못했어요'), findsOneWidget);

    // 여전히 없는 할 일을 지어내지 않는다.
    expect(find.text('등록하기'), findsNothing);
    expect(find.textContaining('보완할 서류가 없'), findsNothing);
  });

  testWidgets('UHR-46 (#6) 다른 읽기가 실패해도 보완 카드는 살아 있다',
      (tester) async {
    await _pump(
      tester,
      reads: _reads(
        applicationsError: StateError('apps down'),
        corrections:
            DocumentCorrectionSurface.loaded([_correction()]),
      ),
    );

    // 지원 현황은 오류를 말하고,
    expect(findVisibleTextContaining('불러오지 못했어요'), findsWidgets);
    // 보완 카드는 그 실패에 종속되지 않는다.
    expect(_correctionCardTitle(), findsOneWidget);
  });



  // ══════════════════════════════════════════════════════════
  // [R7-P2-1 후속 H6-E] 확인 실패 · 정상 없음 · 재시도
  //   UHR-45 가 수정 전 반례(실패 시 아무것도 서지 않음)를 대체했다.
  // ══════════════════════════════════════════════════════════

  testWidgets('UHR-47 (H6-E) 이 읽기만 실패해도 다른 섹션은 정상이다',
      (tester) async {
    await _pump(tester,
        reads: _reads(
            applications: [_shortTerm(id: 'ok1', workDate: _day(2))],
            corrections: DocumentCorrectionSurface.failed));

    expect(find.text('서류 요청을 확인하지 못했어요'), findsOneWidget);
    expect(find.text('요청이 없다는 뜻은 아니에요'), findsOneWidget);
    expect(findVisibleText('다시 시도'), findsWidgets);

    // 홈 전체를 오류 페이지로 바꾸지 않는다 — 지원 현황은 멀쩡하다.
    expect(find.textContaining('지원 현황을 불러오지 못했어요'), findsNothing);
  });

  testWidgets('UHR-48 (H6-E) 정상 없음에는 그 문구가 없다 (양성 대조)',
      (tester) async {
    await _pump(tester,
        reads: _reads(
            applications: const [],
            corrections: DocumentCorrectionSurface.empty));

    expect(find.text('서류 요청을 확인하지 못했어요'), findsNothing);
    expect(findVisibleText('다시 시도'), findsNothing);
    expect(find.text('등록하기'), findsNothing);
  });

  testWidgets('UHR-49 (H6-E) 실패 → 다시 시도 → 진행 요청. 그 읽기만 다시 부른다',
      (tester) async {
    final calls = <String, int>{};
    await _pump(
      tester,
      reads: _reads(
        applications: const [],
        calls: calls,
        correctionsByCall: [
          DocumentCorrectionSurface.failed,
          DocumentCorrectionSurface.loaded([_correction()]),
        ],
      ),
    );
    expect(find.text('서류 요청을 확인하지 못했어요'), findsOneWidget);
    expect(calls['corr'], 1);
    final appsBefore = calls['apps'];

    final retry = findVisibleText('다시 시도');
    await tester.ensureVisible(retry.first);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(retry.first);
    for (var i = 0; i < 14; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(find.text('서류 요청을 확인하지 못했어요'), findsNothing);
    expect(_correctionCardTitle(), findsOneWidget);

    // 재시도는 **이 읽기 하나**만 다시 부른다 — 홈 전체 재조회가 아니다.
    expect(calls['corr'], 2);
    expect(calls['apps'], appsBefore);
  });

  testWidgets('UHR-50 (H6-E) 실패 → 다시 시도 → 정상 없음이면 조용해진다',
      (tester) async {
    await _pump(
      tester,
      reads: _reads(applications: const [], correctionsByCall: [
        DocumentCorrectionSurface.failed,
        DocumentCorrectionSurface.empty,
      ]),
    );
    expect(find.text('서류 요청을 확인하지 못했어요'), findsOneWidget);

    final retry = findVisibleText('다시 시도');
    await tester.ensureVisible(retry.first);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(retry.first);
    for (var i = 0; i < 14; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    // 실패 배너가 남지 않고, 없는 할 일도 지어내지 않는다.
    expect(find.text('서류 요청을 확인하지 못했어요'), findsNothing);
    expect(find.text('등록하기'), findsNothing);
  });

  testWidgets('UHR-51 (H6-E) 재시도를 두 번 눌러도 원격 호출이 겹치지 않는다',
      (tester) async {
    final calls = <String, int>{};
    final gate = Completer<DocumentCorrectionSurface>();
    var corr = 0;
    final reads = UserHomeReads(
    slotsForTO: (toId) async => const <SlotModel>[],
      myContracts: (uid) async => const [],
      myApplications: (uid) async => const <ApplicationModel>[],
      myMonthlyAttendances: (
              {required String userId,
              required int year,
              required int month}) async =>
          const <AttendanceModel>[],
      publishedTOs: () async => const <TOModel>[],
      pendingIdCardRequests: (uid) async =>
          const <IdCardAccessRequestModel>[],
      myRenewalProposals: () async => const <RenewalProposalModel>[],
      businessById: (id) async => _business(),
      invalidatePublishedTOsCache: () {},
      documentCorrections: () {
        calls['corr'] = (calls['corr'] ?? 0) + 1;
        if (corr++ == 0) {
          return Future<DocumentCorrectionSurface>.value(
              DocumentCorrectionSurface.failed);
        }
        return gate.future; // 두 번째 호출을 매달아 둔다
      },
    );
    await _pump(tester, reads: reads);
    expect(calls['corr'], 1);

    final retry = findVisibleText('다시 시도');
    await tester.ensureVisible(retry.first);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(retry.first);
    await tester.pump(const Duration(milliseconds: 100));

    // 진행 중임을 말하고, 두 번째 탭은 새 호출을 만들지 않는다.
    expect(find.text('확인 중'), findsOneWidget);
    await tester.tap(find.text('확인 중'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(calls['corr'], 2);

    gate.complete(DocumentCorrectionSurface.loaded([_correction()]));
    for (var i = 0; i < 14; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(_correctionCardTitle(), findsOneWidget);
    expect(calls['corr'], 2);
  });

  testWidgets('UHR-52 (H6-E) 320dp × 2.0 — 오류 문구와 재시도가 잘리지 않는다',
      (tester) async {
    await _pump(tester,
        reads: _reads(
            applications: const [],
            corrections: DocumentCorrectionSurface.failed),
        size: const Size(320, 3200),
        textScale: 2.0);

    expect(tester.takeException(), isNull);
    expect(find.text('서류 요청을 확인하지 못했어요'), findsOneWidget);
    expect(findVisibleText('다시 시도'), findsWidgets);

    // 두 문구와 버튼이 모두 실제로 그려졌는지 — 폭 안에 들어왔는지 본다.
    for (final f in ['서류 요청을 확인하지 못했어요', '요청이 없다는 뜻은 아니에요', '다시 시도']) {
      final box = tester.getRect(find.text(f).first);
      expect(box.width, lessThanOrEqualTo(320),
          reason: '"$f" 가 320dp 밖으로 나갔다');
    }
  });



  testWidgets('UHR-53 (H6-E) 재시도 중 계정이 바뀌면 늦은 응답을 얹지 않는다',
      (tester) async {
    final gate = Completer<DocumentCorrectionSurface>();
    var corr = 0;
    final provider = _UserProviderDouble(uid: 'u1');
    await _pump(
      tester,
      provider: provider,
      reads: _correctionOnlyReads(() {
        if (corr++ == 0) {
          return Future<DocumentCorrectionSurface>.value(
              DocumentCorrectionSurface.failed);
        }
        return gate.future;
      }),
    );

    final retry = findVisibleText('다시 시도');
    await tester.ensureVisible(retry.first);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(retry.first);
    await tester.pump(const Duration(milliseconds: 100));

    // 응답이 오기 전에 계정이 바뀐다.
    provider.switchAccount('u2');
    await tester.pump(const Duration(milliseconds: 100));
    gate.complete(DocumentCorrectionSurface.loaded([_correction()]));
    for (var i = 0; i < 14; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    // u1 의 응답이 u2 의 화면에 할 일로 서지 않는다.
    expect(_correctionCardTitle(), findsNothing);
    expect(find.text('등록하기'), findsNothing);
  });

  testWidgets('UHR-54 (H6-E) 첫 조회가 늦게 실패해도 계정이 바뀌면 얹히지 않는다',
      (tester) async {
    final gate = Completer<DocumentCorrectionSurface>();
    final provider = _UserProviderDouble(uid: 'u1');
    await _pump(tester,
        provider: provider, reads: _correctionOnlyReads(() => gate.future));

    // 아직 아무 말도 하지 않는다 — 모르는 동안은 침묵이 맞다.
    expect(find.text('서류 요청을 확인하지 못했어요'), findsNothing);

    provider.switchAccount('u2');
    await tester.pump(const Duration(milliseconds: 100));
    gate.complete(DocumentCorrectionSurface.failed);
    for (var i = 0; i < 14; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    // u1 의 실패를 u2 의 화면에 옮겨 적지 않는다.
    expect(find.text('서류 요청을 확인하지 못했어요'), findsNothing);

    // ── 대조: 계정이 그대로면 **같은 늦은 실패가 화면에 선다.**
    //    위 findsNothing 이 "늦은 응답은 원래 안 보인다" 때문이 아니라
    //    uid 가드 때문임을 가른다.
    final gate2 = Completer<DocumentCorrectionSurface>();
    await _pump(tester,
        provider: _UserProviderDouble(uid: 'u1'),
        reads: _correctionOnlyReads(() => gate2.future));
    gate2.complete(DocumentCorrectionSurface.failed);
    for (var i = 0; i < 14; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('서류 요청을 확인하지 못했어요'), findsOneWidget);
  });

}

/// [H6-E] 보완 읽기 하나만 제어하고 나머지 여섯은 조용히 비운다 —
///   pending·늦은 응답 시나리오에서 다른 읽기의 타이밍이 섞이지 않게 한다.
UserHomeReads _correctionOnlyReads(
        Future<DocumentCorrectionSurface> Function() corrections) =>
    UserHomeReads(
    slotsForTO: (toId) async => const <SlotModel>[],
      myContracts: (uid) async => const [],
      myApplications: (uid) async => const <ApplicationModel>[],
      myMonthlyAttendances: (
              {required String userId,
              required int year,
              required int month}) async =>
          const <AttendanceModel>[],
      publishedTOs: () async => const <TOModel>[],
      pendingIdCardRequests: (uid) async =>
          const <IdCardAccessRequestModel>[],
      myRenewalProposals: () async => const <RenewalProposalModel>[],
      businessById: (id) async => _business(),
      invalidatePublishedTOsCache: () {},
      documentCorrections: corrections,
    );
