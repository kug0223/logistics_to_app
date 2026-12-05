// [U304b] 관리자 홈 재설계 — 실제 홈 위젯 시험.
//
//   AdminHomeReads 경계(업무 회차 dayStaffing 포함)와 Shell 공유 공고 controller 만 갈아끼우고
//   production 로드·권한 판정·파생·문구를 그대로 돌린다.
//   판정304b §4(순서·역할·중복0) · §8 K(헤더 관리 제거) · home_contract §4–§8 원문.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/visible_text.dart';
import 'package:ALfit/controllers/workforce_controller.dart';
import 'package:ALfit/models/core/application_model.dart';
import 'package:ALfit/models/core/business_member_model.dart';
import 'package:ALfit/models/core/business_model.dart';
import 'package:ALfit/models/core/contract_template_model.dart';
import 'package:ALfit/models/core/legal_readiness.dart';
import 'package:ALfit/models/core/to_model.dart';
import 'package:ALfit/models/core/user_model.dart';
import 'package:ALfit/models/ui/admin_home_summary_model.dart';
import 'package:ALfit/models/ui/admin_to_list_ui_models.dart';
import 'package:ALfit/models/ui/day_staffing_row.dart';
import 'package:ALfit/models/ui/staffing_readiness_model.dart';
import 'package:ALfit/providers/notification_provider.dart';
import 'package:ALfit/providers/user_provider.dart';
import 'package:ALfit/screens/business_admin/admin_home_reads.dart';
import 'package:ALfit/screens/business_admin/business_admin_home_screen.dart';
import 'package:ALfit/services/business_posting_readiness.dart';
import 'package:ALfit/utils/admin_tab_switcher.dart';
import 'package:ALfit/utils/format_helper.dart';

class _FakeApp extends Fake with MockPlatformInterfaceMixin implements FirebaseAppPlatform {
  @override
  String get name => defaultFirebaseAppName;
  @override
  FirebaseOptions get options =>
      const FirebaseOptions(apiKey: 'k', appId: 'a', messagingSenderId: 's', projectId: 'p');
}

class _FakeCore extends FirebasePlatform with MockPlatformInterfaceMixin {
  @override
  FirebaseAppPlatform app([String name = defaultFirebaseAppName]) => _FakeApp();
  @override
  Future<FirebaseAppPlatform> initializeApp({String? name, FirebaseOptions? options}) async => _FakeApp();
  @override
  List<FirebaseAppPlatform> get apps => [_FakeApp()];
}

class _Owner extends UserProvider {
  _Owner(this.bizIds);
  final List<String> bizIds;
  @override
  UserModel? get currentUser => UserModel(
        uid: 'admin1',
        username: 'admin1',
        name: '김관리',
        email: 'admin1@alfit.local',
        role: UserRole.BUSINESS_ADMIN,
        managedBusinessIds: bizIds,
        sealBase64: 'seal',
      );
  @override
  bool get isSubAdmin => false;
  @override
  String? get effectiveBusinessId => null;
  @override
  bool get subAdminPermissionsLoaded => true;
  @override
  PermissionWatchState get currentBusinessPermissionHealth => PermissionWatchState.verified;
}

/// 급여 권한만 있는 하위관리자 — 오늘·공고·다가오는 섹션을 건너뛰고 처리할 일이 첫 섹션.
class _WageOnlySub extends _Owner {
  _WageOnlySub() : super(const ['biz1']);
  static const _p = MemberPermissions(canManageWage: true);
  @override
  UserModel? get currentUser => UserModel(
        uid: 'sub1',
        username: 'sub1',
        name: '급여담당',
        email: 'sub1@alfit.local',
        role: UserRole.USER,
        subAdminBusinessIds: const ['biz1'],
      );
  @override
  bool get isSubAdmin => true;
  @override
  String? get effectiveBusinessId => 'biz1';
}

class _Template extends Fake implements ContractTemplateModel {
  @override
  bool get isSupportedForNewUse => true;
}

final DateTime _today = FormatHelper.toKstDate(DateTime.now());
String _ymd(DateTime d) =>
    '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
DateTime _clockAt(int h, int m) => DateTime(_today.year, _today.month, _today.day, h, m);

BusinessModel _biz(String id, String name) => BusinessModel(
      id: id,
      name: name,
      ownerId: 'admin1',
      businessNumber: '000-00-00000',
      address: '서울',
      category: '물류',
      subCategory: '창고',
      isApproved: true,
      createdAt: DateTime(2026, 1, 1),
    );

DayStaffingRow _row(String wd, String start, String end,
        {int req = 1, int conf = 0, bool closed = false, String workType = '피킹'}) =>
    DayStaffingRow(
      toId: 'to1',
      toTitle: '단기 공고',
      slotId: 's1',
      wdId: wd,
      workType: workType,
      startTime: start,
      endTime: end,
      requiredCount: req,
      confirmedCount: conf,
      pendingCount: 0,
      isClosed: closed,
    );

ApplicationModel _app(String id, String start, String end) => ApplicationModel(
      id: id,
      uid: 'w$id',
      toId: 'to1',
      slotId: 's1',
      businessId: 'biz1',
      businessName: '강남 물류센터',
      toTitle: '단기 공고',
      selectedWorkType: '피킹',
      startTime: start,
      endTime: end,
      wage: 12000,
      wageType: 'hourly',
      status: 'CONFIRMED',
      workDate: _today,
      appliedAt: _today.subtract(const Duration(days: 2)),
    );

Map<String, dynamic> _simple(int count) => {
      'available': true,
      'count': count,
      'byBusiness': [
        {'businessId': 'biz1', 'count': count},
      ],
    };

AdminHomeSummaryModel _summary() => AdminHomeSummaryModel.fromMap({
      'actions': {
        'resignRequest': {..._simple(0), 'soonCount': 0},
        'approval': {..._simple(0), 'overdueCount': 0},
        'scheduleChangeRequest': _simple(0),
        'unsentContract': _simple(0),
        'unclosed': {..._simple(0), 'oldestDate': null},
        'settlementRequest': _simple(0),
        'wageChangeRequest': _simple(0),
        'unpaidWage': {..._simple(0), 'overdueCount': 0, 'missingDueDateCount': 0},
      },
      'upcoming': {
        'expiringContract': {..._simple(0), 'upcomingCount': 0, 'expiredCount': 0},
      },
    });

StaffingReadinessModel _staffing() {
  final tomorrow = _today.add(const Duration(days: 1));
  Map<String, dynamic> day(DateTime d, int r, int c, int s) => {
        'date': _ymd(d),
        'requiredCount': r,
        'confirmedCount': c,
        'shortageCount': s,
        'pendingCount': 4,
        'byBusiness': [
          {'businessId': 'biz1', 'businessName': '강남 물류센터', 'requiredCount': r, 'confirmedCount': c, 'shortageCount': s, 'pendingCount': 4},
        ],
      };
  return StaffingReadinessModel(
    available: true,
   
    days: [
      StaffingDayData.fromMap(day(_today, 4, 2, 2)),
      StaffingDayData.fromMap(day(tomorrow, 3, 1, 2)),
    ],
  );
}

AdminHomeReads _reads({
  List<BusinessModel>? businesses,
  Map<String, Object> dayRows = const {}, // bizId → List<DayStaffingRow> | Object(error)
  List<ApplicationModel> roster = const [],
  DateTime Function()? clock,
  Object? rosterError,
  /// 호출 순서대로 쓰는 업무 회차 응답(있으면 dayRows 보다 먼저). 늦은 응답 재현용.
  List<Future<List<DayStaffingRow>>>? dayByCall,
  List<int>? dayStartCalls,
}) {
  var dayCall = 0;
  return AdminHomeReads(
      summary: ({String? selectedBusinessId}) async => _summary(),
      businessesByIds: (ids) async => businesses ?? [_biz('biz1', '강남 물류센터')],
      staffingReadiness: ({String? selectedBusinessId}) async => _staffing(),
      attendanceByDate: ({required String businessId, required DateTime date}) async => const [],
      confirmedWorkers: ({required DateTime date, required String businessId}) async {
        if (rosterError != null) throw rosterError;
        return roster.where((a) => a.businessId == businessId).toList();
      },
      workDetailTimes: (_) async => <String, dynamic>{},
      postingReadiness: (bizs) async => {
        for (final b in bizs)
          b.id: BusinessPostingReadiness(
            bizId: b.id,
            isApproved: true,
            hasCanonicalLicense: true,
            hasOwnerLegacyLicense: false,
            hasActiveWorkTypes: true,
            hasEmployerSeal: true,
          ),
      },
      contractTemplates: (_) async => <ContractTemplateModel>[_Template()],
      tourCompleted: () async => true,
      clock: clock ?? () => _clockAt(12, 0),
      legalReadiness: () async => const LegalReadiness(status: LegalReadinessStatus.current),
      dayStaffing: ({required String businessId, required int dayStartMs}) async {
        dayStartCalls?.add(dayStartMs);
        final i = dayCall++;
        if (dayByCall != null && i < dayByCall.length) return dayByCall[i];
        final v = dayRows[businessId];
        if (v == null) return const <DayStaffingRow>[];
        if (v is List<DayStaffingRow>) return v;
        throw v;
      },
    );
}

TOGroupItem _post(String id,
    {bool published = true, String mode = 'immediate', DateTime? at, String? blocked}) {
  return TOGroupItem(
    singleTO: TOModel(
      id: id,
      businessId: 'biz1',
      businessName: '강남 물류센터',
      title: '공고 $id',
      creatorUID: 'admin1',
      createdAt: DateTime(2026, 11, 1),
      isPublished: published,
      publishMode: mode,
      publishAt: at,
      publishBlockedReason: blocked,
      rangeEnd: DateTime.now().add(const Duration(days: 30)),
      type: 'contract',
    ),
  );
}

WorkforceController _postings({Object? error, List<TOGroupItem>? items}) {
  final c = WorkforceController();
  c.seedLoadedForTest(
    items ??
        [
          _post('p1'),
          _post('r1', published: false, mode: 'scheduled', at: DateTime.now().add(const Duration(days: 2))),
          _post('h1', published: false),
          _post('b1',
              published: false,
              mode: 'scheduled',
              at: DateTime.now().subtract(const Duration(days: 1)),
              blocked: 'NO_EMPLOYER_SEAL'),
        ],
    loadError: error,
  );
  return c;
}

final _defaultRows = <String, Object>{
  'biz1': [
    _row('a', '06:00', '09:00', req: 1, conf: 1),
    _row('b', '09:00', '18:00', req: 2, conf: 1),
    _row('c', '14:00', '18:00', req: 1, conf: 0, workType: '상차'),
    _row('x', '10:00', '11:00', req: 1, conf: 0, closed: true), // 종료·사람 없음 → 업무로 세지 않음
  ],
};

Future<void> _pump(
  WidgetTester tester, {
  required AdminHomeReads reads,
  WorkforceController? postings,
  UserProvider? provider,
  Size size = const Size(390, 2600),
  double textScale = 1.0,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final c = postings ?? _postings();
  addTearDown(c.dispose);
  await tester.pumpWidget(MultiProvider(
    providers: [
      ChangeNotifierProvider<UserProvider>(create: (_) => provider ?? _Owner(const ['biz1'])),
      ChangeNotifierProvider<NotificationProvider>(create: (_) => NotificationProvider()),
    ],
    child: MaterialApp(
      builder: (ctx, child) => MediaQuery(
        data: MediaQuery.of(ctx).copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: BusinessAdminHomeScreen(reads: reads, postingController: c),
    ),
  ));
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

double _y(WidgetTester t, String text) => t.getTopLeft(findVisibleText(text).first).dy;

void main() {
  final switched = <int>[];
  setUp(() {
    SharedPreferences.setMockInitialValues({'tour_completed_admin_home': true});
    switched.clear();
    // Shell 대역 — 탭 전환 요청만 기록한다(공고 탭 실제 빌드 없음).
    AdminTabSwitcher.instance.register((i) {
      switched.add(i);
      return true;
    });
  });
  tearDown(() => AdminTabSwitcher.instance.unregister());

  setUpAll(() async {
    FirebasePlatform.instance = _FakeCore();
    await Firebase.initializeApp();
    await initializeDateFormatting('ko_KR', null);
  });

  testWidgets('B-01 순서 고정 — 오늘의 근무 → 처리할 일 → 공고 현황 → 다가오는 근무', (tester) async {
    await _pump(tester, reads: _reads(dayRows: _defaultRows, roster: [_app('c1', '09:00', '18:00')]));
    final t = _y(tester, '오늘의 근무');
    final q = _y(tester, '처리할 일');
    final p = _y(tester, '공고 현황');
    final u = _y(tester, '다가오는 근무');
    expect(t < q && q < p && p < u, isTrue, reason: 'y: 오늘 $t · 할 일 $q · 공고 $p · 다가오는 $u');
  });

  testWidgets('K-01 헤더 관리(settings_outlined) 제거 — 알림은 그대로', (tester) async {
    await _pump(tester, reads: _reads(dayRows: _defaultRows));
    expect(find.byIcon(Icons.settings_outlined), findsNothing);
    expect(find.bySemanticsLabel('관리'), findsNothing);
    expect(find.byIcon(Icons.notifications_outlined), findsOneWidget);
    expect(find.bySemanticsLabel('알림'), findsWidgets);
  });

  testWidgets('A-01 오늘의 근무 줄 원문 — 업무별 현황 원천(J3·C2)과 시간 분할(12:00)', (tester) async {
    await _pump(tester, reads: _reads(dayRows: _defaultRows, roster: [_app('c1', '09:00', '18:00')]));
    expect(findVisibleText('업무 3건 · 배정 2건'), findsOneWidget);
    expect(findVisibleText('예정 시간 기준'), findsOneWidget);
    expect(findVisibleText('예정 종료 1건'), findsOneWidget);
    expect(findVisibleText('현재 시간대 1건'), findsOneWidget);
    expect(findVisibleText('14:00 시작 · 업무 1건 · 배정 0건'), findsOneWidget);
    expect(findVisibleText('누적 출퇴근 기록 · 출근 0건 · 퇴근 0건'), findsOneWidget);
    // 징후는 글자로(숫자·행동 없음)
    expect(findVisibleText('배정 공백 있음'), findsWidgets);
    expect(findVisibleText('출근 미기록 있음'), findsOneWidget);
    // 현재·다음 맥락 — 업무명 · 시작~종료
    expect(findVisibleText('피킹 · 09:00~18:00'), findsOneWidget);
    expect(findVisibleText('상차 · 14:00~18:00'), findsOneWidget);
    // 일반 탐색 두 버튼
    expect(find.text('업무별 현황'), findsOneWidget);
    expect(find.text('근무자 명단'), findsOneWidget);
    // 폐기 문구 — 카드에 행동 숫자 반복 0
    expect(findVisibleTextContaining('추가 필요'), findsNothing);
    expect(findVisibleTextContaining('명 중'), findsNothing);
    expect(findVisibleTextContaining('출근 0/'), findsNothing);
  });

  testWidgets('B-02 행동 숫자는 처리할 일에만 — 진행 중 공백·근태·충원·예약 공개', (tester) async {
    await _pump(tester, reads: _reads(dayRows: _defaultRows, roster: [_app('c1', '09:00', '18:00')]));
    expect(findVisibleText('진행 중 배정 공백'), findsOneWidget);
    expect(find.text('1자리'), findsOneWidget); // Vnow = 2-1
    expect(findVisibleText('근태 확인'), findsOneWidget);
    expect(findVisibleText('시작 전 충원 확인'), findsOneWidget);
    expect(find.text('3자리'), findsOneWidget); // F = 오늘 1 + 내일 2
    expect(findVisibleText('예약 공개 확인'), findsOneWidget);
    // 다가오는 근무 — 지원 대기·추가 필요 알약 제거
    expect(findVisibleTextContaining('지원 대기'), findsNothing);
    expect(findVisibleText('필요 3자리 · 배정 1건'), findsOneWidget);
    // 처리할 일 순서 — 진행 중 공백 → 근태 → 시작 전 충원 → 예약 공개
    final a = _y(tester, '진행 중 배정 공백');
    final b = _y(tester, '근태 확인');
    final c = _y(tester, '시작 전 충원 확인');
    final d = _y(tester, '예약 공개 확인');
    expect(a < b && b < c && c < d, isTrue);
  });

  testWidgets('D-01 공고 현황 3분류 · 미공개 줄 징후 · 탭하면 공고 탭 진행중+필터+범위', (tester) async {
    final c = _postings();
    c.setDateRangeFilter(DateTimeRange(start: DateTime(2026, 1, 1), end: DateTime(2026, 1, 2)));
    c.setTOTypeFilter('flex');
    c.setBusinessIdFilter('old');
    await _pump(tester, reads: _reads(dayRows: _defaultRows), postings: c);
    expect(findVisibleText('진행 중 공고 기준'), findsOneWidget);
    expect(findVisibleText('공개 1건'), findsOneWidget);
    expect(findVisibleText('공개 예약 1건'), findsOneWidget);
    expect(findVisibleText('미공개 2건'), findsOneWidget);
    expect(findVisibleText('예약 공개 확인 필요'), findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey('admin-home-postings-unpublished')));
    await tester.tap(find.byKey(const ValueKey('admin-home-postings-unpublished')));
    await tester.pump();
    expect(switched, [AdminTabSwitcher.jobsTab]);
    expect(c.selectedPublishStatus, 'unpublished');
    expect(c.selectedDateRange, isNull, reason: '이전 날짜 필터 잔존 0');
    expect(c.selectedTOType, isNull, reason: '이전 유형 필터 잔존 0');
    expect(c.selectedBusinessId, isNull, reason: '소유자 = 전체 범위를 명시');
    expect(c.homePostingIntentGeneration, 1);
  });

  testWidgets('C-01 업무 현황 전체 실패 — 0건으로 꾸미지 않고 처리할 일에 미확인 안내', (tester) async {
    await _pump(tester, reads: _reads(dayRows: {'biz1': StateError('boom')}));
    expect(findVisibleText('오늘 업무 현황을 불러오지 못했어요'), findsOneWidget);
    expect(findVisibleTextContaining('업무 0건'), findsNothing);
    expect(findVisibleText('진행 중 배정 공백'), findsNothing);
    expect(findVisibleText('일부 업무 상태를 확인하지 못했어요'), findsOneWidget);
    expect(findVisibleText('지금 처리할 일이 없어요'), findsNothing);
  });

  testWidgets('C-02 부분 실패 — 조회된 곳 기준과 실패 수를 말한다', (tester) async {
    await _pump(tester,
        provider: _Owner(const ['biz1', 'biz2']),
        reads: _reads(
          businesses: [_biz('biz1', '강남 물류센터'), _biz('biz2', '역삼 센터')],
          dayRows: {'biz1': _defaultRows['biz1']!, 'biz2': StateError('down')},
        ));
    expect(findVisibleText('조회된 1곳 기준 · 1곳은 확인하지 못했어요'), findsOneWidget);
    // [BUNDLE1] 다른 섹션 부제의 범위 표시는 그 섹션 원천 기준이다 — 오늘 범위 줄(`기준 · 전체 n개`)만 단정 0.
    expect(findVisibleTextContaining('기준 · 전체 2개 사업장'), findsNothing, reason: '부분 조회에 전체 범위 단정 0');
  });

  testWidgets('C-03 진짜 0 — 오늘 예정된 근무가 없어요 한 줄', (tester) async {
    await _pump(tester, reads: _reads(dayRows: const {}));
    expect(findVisibleText('오늘 예정된 근무가 없어요'), findsOneWidget);
    expect(find.text('업무별 현황'), findsNothing);
  });

  testWidgets('C-04 공고 목록 읽기 실패(이전 값 없음) — 불러오지 못했어요 + 처리할 일 미확인', (tester) async {
    await _pump(tester,
        reads: _reads(dayRows: _defaultRows),
        postings: _postings(items: const [], error: StateError('x')));
    expect(findVisibleText('공고 현황을 불러오지 못했어요'), findsNothing,
        reason: '이전 성공(빈 목록)이 있으면 이전 값 기준으로 말한다');
    expect(findVisibleTextContaining('공고 현황을 새로 불러오지 못했어요'), findsOneWidget);
    expect(findVisibleText('예약 공개 확인'), findsNothing);
    expect(findVisibleText('일부 업무 상태를 확인하지 못했어요'), findsOneWidget);
  });

  testWidgets('P-01 급여 권한만 — 처리할 일이 첫 섹션, 오늘·공고·다가오는 근무 건너뜀', (tester) async {
    await _pump(tester, provider: _WageOnlySub(), reads: _reads(dayRows: _defaultRows));
    expect(findVisibleText('처리할 일'), findsOneWidget);
    expect(find.byKey(const ValueKey('admin-home-today-section')), findsNothing);
    expect(find.byKey(const ValueKey('admin-home-postings-section')), findsNothing);
    expect(find.byKey(const ValueKey('admin-home-upcoming-section')), findsNothing);
  });

  testWidgets('X4-01 320dp · 글자 2.0 — 넘침 없음, 핵심 줄·버튼 도달', (tester) async {
    await _pump(tester,
        size: const Size(320, 6000),
        textScale: 2.0,
        reads: _reads(dayRows: _defaultRows, roster: [_app('c1', '09:00', '18:00')]));
    expect(tester.takeException(), isNull);
    expect(findVisibleText('업무 3건 · 배정 2건'), findsOneWidget);
    expect(find.text('업무별 현황'), findsOneWidget);
    expect(find.text('근무자 명단'), findsOneWidget);
    expect(findVisibleText('미공개 2건'), findsOneWidget);
  });

  testWidgets('X4-02 화면 읽기 — 숫자 줄과 징후를 한 이름으로 읽는다', (tester) async {
    final h = tester.ensureSemantics();
    await _pump(tester, reads: _reads(dayRows: _defaultRows, roster: [_app('c1', '09:00', '18:00')]));
    // [D316 §2.1] 현재·다음 행은 문장 → 징후 → 표시된 업무 맥락까지 한 번에 읽는다(사양 변경 · 맥락 제외 0).
    expect(find.bySemanticsLabel(RegExp(r'^현재 시간대 1건, 배정 공백 있음, 출근 미기록 있음, 피킹 · 09:00~18:00$')), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp(r'^누적 출퇴근 기록, 배정 건수 기준, 출근 기록 0건, 퇴근 기록 0건$')),
        findsOneWidget);
    expect(find.bySemanticsLabel(RegExp(r'^미공개 2건, 예약 공개 확인 필요, 공고 탭에서 보기$')), findsOneWidget);
    h.dispose();
  });

  testWidgets('C-05 근태만 실패 — 업무 흐름은 보존, 출퇴근 기록 실패 문구 · 근태 행 대신 미확인 안내', (tester) async {
    await _pump(tester, reads: _reads(dayRows: _defaultRows, rosterError: StateError('roster down')));
    expect(findVisibleText('업무 3건 · 배정 2건'), findsOneWidget, reason: '근태 실패가 업무 흐름을 지우지 않는다');
    expect(findVisibleText('출퇴근 기록을 불러오지 못했어요'), findsOneWidget);
    expect(findVisibleTextContaining('누적 출퇴근 기록 · 출근 0건'), findsNothing, reason: '실패를 0건으로 합성 0');
    expect(findVisibleText('근태 확인'), findsNothing);
    expect(findVisibleText('일부 업무 상태를 확인하지 못했어요'), findsOneWidget);
  });

  testWidgets('C-06 자정을 넘겨 복귀 — 쿨다운 없이 새 근무일(D+1)로 다시 읽는다', (tester) async {
    var now = _clockAt(23, 50);
    final starts = <int>[];
    await _pump(tester, reads: _reads(dayRows: _defaultRows, clock: () => now, dayStartCalls: starts));
    expect(starts, hasLength(1));
    final (d0, _) = FormatHelper.kstDayRange(_today);
    expect(starts.single, d0.millisecondsSinceEpoch);
    now = _clockAt(23, 50).add(const Duration(minutes: 40)); // 다음 날 00:30
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    final (d1, _) = FormatHelper.kstDayRange(_today.add(const Duration(days: 1)));
    expect(starts.last, d1.millisecondsSinceEpoch, reason: '전날 값을 오늘로 재명명하지 않고 새 D 로 읽는다');
    expect(tester.takeException(), isNull);
  });

  testWidgets('C-07 늦은 응답 — 먼저 보낸 업무 현황이 늦게 와도 최신 값을 덮지 않는다', (tester) async {
    final late_ = Completer<List<DayStaffingRow>>();
    await _pump(tester,
        reads: _reads(dayByCall: [
          late_.future,
          Future.value(_defaultRows['biz1']! as List<DayStaffingRow>),
        ]));
    // 두 번째 읽기 — 다른 탭 변경 회수(실제 production 신호)
    WorkforceController.notifyDataChanged(origin: AdminMutationOrigin.jobs);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(findVisibleText('업무 3건 · 배정 2건'), findsOneWidget);
    late_.complete([_row('old', '09:00', '10:00', req: 9, conf: 0)]);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(findVisibleText('업무 3건 · 배정 2건'), findsOneWidget);
    expect(findVisibleText('업무 1건 · 배정 0건'), findsNothing, reason: '옛 응답이 현재 값을 덮었다');
    expect(tester.takeException(), isNull);
  });

  testWidgets('K-02 관리 탭에서 홈으로 복귀 — 준비 상태 재조회 owner 유지(헤더와 무관)', (tester) async {
    var readinessCalls = 0;
    final base = _reads(dayRows: _defaultRows);
    final reads = AdminHomeReads(
      summary: base.summary,
      businessesByIds: base.businessesByIds,
      staffingReadiness: base.staffingReadiness,
      attendanceByDate: base.attendanceByDate,
      confirmedWorkers: base.confirmedWorkers,
      workDetailTimes: base.workDetailTimes,
      postingReadiness: (b) {
        readinessCalls++;
        return base.postingReadiness(b);
      },
      contractTemplates: base.contractTemplates,
      tourCompleted: base.tourCompleted,
      clock: base.clock,
      legalReadiness: base.legalReadiness,
      dayStaffing: base.dayStaffing,
    );
    await _pump(tester, reads: reads);
    final before = readinessCalls;
    AdminTabSwitcher.instance.notifyHomeReactivated(AdminTabSwitcher.settingsTab);
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(readinessCalls, before + 1);
    AdminTabSwitcher.instance.notifyHomeReactivated(AdminTabSwitcher.payrollTab);
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(readinessCalls, before + 1, reason: '관리 탭에서 온 경우만');
  });
}
