// ignore_for_file: depend_on_referenced_packages
// [BUNDLE1 · 다중 사업장] 관리자 홈 — 사업장 2곳 모두 오늘 근무가 있을 때의 표현(u304b 위젯 시험 harness 복사).
//
//   M-01 오늘의 근무 머리 `전체 2개 사업장` · 현재/다음 회차 맥락에 사업장명 · 카드 숫자 = 두 사업장 합
//   M-02 `업무별 현황` → 범위 시트: 합계 = 카드 · 사업장별 줄(이름·숫자) · 합 = 합계
//   M-03 `근무자 명단` → 범위 시트: 합계 = 카드 누적 기록 · 사업장별 배정/출근/퇴근 · 합 = 합계
//   M-04 처리할 일 · 공고 현황 · 다가오는 근무 부제에 범위 표시
//   M-05 한 사업장 실패 — 시트가 그 사업장을 0 으로 말하지 않는다(확인하지 못했어요)
//   M-06 320dp · 글자 2.0 — 홈과 시트 모두 넘침 0
//   M-07 한 사업장 — 사업장명 반복 0 · 범위 줄 없음
//
// (아래 harness 머리는 u304b 시험 그대로)
// [U304b] 관리자 홈 재설계 — 실제 홈 위젯 시험.
//
//   AdminHomeReads 경계(업무 회차 dayStaffing 포함)와 Shell 공유 공고 controller 만 갈아끼우고
//   production 로드·권한 판정·파생·문구를 그대로 돌린다.
//   판정304b §4(순서·역할·중복0) · §8 K(헤더 관리 제거) · home_contract §4–§8 원문.
import 'package:cloud_firestore/cloud_firestore.dart' show Timestamp;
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
import 'package:ALfit/models/core/attendance_model.dart';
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

ApplicationModel _app(String id, String start, String end, {String biz = 'biz1'}) => ApplicationModel(
      id: id,
      uid: 'w$id',
      toId: 'to1',
      slotId: 's1',
      businessId: biz,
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
  List<AttendanceModel> attendance = const [],
}) {
  var dayCall = 0;
  return AdminHomeReads(
      summary: ({String? selectedBusinessId}) async => _summary(),
      businessesByIds: (ids) async => businesses ?? [_biz('biz1', '강남 물류센터')],
      staffingReadiness: ({String? selectedBusinessId}) async => _staffing(),
      attendanceByDate: ({required String businessId, required DateTime date}) async =>
          attendance.where((x) => x.businessId == businessId).toList(),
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


AttendanceModel _att(String appId, String biz, {required int inH, int? outH}) => AttendanceModel.tryFromMap({
      'applicationId': appId,
      'userId': 'w$appId',
      'businessId': biz,
      'workDate': Timestamp.fromDate(_today),
      'checkIn': Timestamp.fromDate(_clockAt(inH, 0)),
      if (outH != null) 'checkOut': Timestamp.fromDate(_clockAt(outH, 0)),
      'status': outH != null ? 'checked_out' : 'checked_in',
      'createdAt': Timestamp.fromDate(_clockAt(inH, 0)),
    }, 'att_$appId')!;

final _twoBiz = [_biz('biz1', '강남 물류센터'), _biz('biz2', '송파 허브')];

DayStaffingRow _row2(String wd, String start, String end, {int req = 1, int conf = 0, String workType = '분류'}) =>
    DayStaffingRow(
      toId: 'to2',
      toTitle: '송파 공고',
      slotId: 's2',
      wdId: wd,
      workType: workType,
      startTime: start,
      endTime: end,
      requiredCount: req,
      confirmedCount: conf,
      pendingCount: 0,
      isClosed: false,
    );

final _twoRows = <String, Object>{
  'biz1': [
    _row('a', '06:00', '09:00', req: 1, conf: 1),
    _row('b', '09:00', '18:00', req: 2, conf: 1),
    _row('c', '14:00', '18:00', req: 1, conf: 0, workType: '상차'),
  ],
  'biz2': [
    _row2('d', '10:00', '15:00', req: 2, conf: 2),
    _row2('e', '14:00', '20:00', req: 1, conf: 1, workType: '포장'),
  ],
};

List<ApplicationModel> _twoRoster() => [
      _app('c1', '09:00', '18:00'),
      _app('c2', '06:00', '09:00'),
      _app('d1', '10:00', '15:00', biz: 'biz2'),
      _app('d2', '10:00', '15:00', biz: 'biz2'),
      _app('e1', '14:00', '20:00', biz: 'biz2'),
    ];

List<AttendanceModel> _twoAtt() => [
      _att('c1', 'biz1', inH: 9),
      _att('c2', 'biz1', inH: 6, outH: 9),
      _att('d1', 'biz2', inH: 10),
    ];

AdminHomeReads _twoReads({Map<String, Object>? rows}) => _reads(
      businesses: _twoBiz,
      dayRows: rows ?? _twoRows,
      roster: _twoRoster(),
      attendance: _twoAtt(),
    );

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({'tour_completed_admin_home': true});
    AdminTabSwitcher.instance.register((i) => true);
  });
  tearDown(() => AdminTabSwitcher.instance.unregister());

  setUpAll(() async {
    FirebasePlatform.instance = _FakeCore();
    await Firebase.initializeApp();
    await initializeDateFormatting('ko_KR', null);
  });

  Future<void> openSheet(WidgetTester tester, String button) async {
    await tester.ensureVisible(find.text(button));
    await tester.tap(find.text(button));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  testWidgets('M-01 머리 범위 · 회차 맥락 사업장명 · 카드 = 두 사업장 합', (tester) async {
    await _pump(tester, provider: _Owner(const ['biz1', 'biz2']), reads: _twoReads());
    expect(findVisibleTextContaining('전체 2개 사업장'), findsWidgets);
    // biz1 J3 C2 + biz2 J2 C3 = J5 C5
    expect(findVisibleText('업무 5건 · 배정 5건'), findsOneWidget);
    // 현재(12:00) — 피킹 09~18(강남) · 분류 10~15(송파) — 두 사업장 이름이 맥락에
    expect(findVisibleText('피킹 · 09:00~18:00 · 강남 물류센터'), findsOneWidget);
    expect(findVisibleText('분류 · 10:00~15:00 · 송파 허브'), findsOneWidget);
    // 다음 시작 14:00 — 상차(강남) · 포장(송파)
    expect(findVisibleText('14:00 시작 · 업무 2건 · 배정 1건'), findsOneWidget);
    expect(findVisibleText('상차 · 14:00~18:00 · 강남 물류센터'), findsOneWidget);
    expect(findVisibleText('포장 · 14:00~20:00 · 송파 허브'), findsOneWidget);
    expect(findVisibleText('누적 출퇴근 기록 · 출근 3건 · 퇴근 1건'), findsOneWidget);
  });

  testWidgets('M-02 업무별 현황 → 범위 시트: 합계 = 카드 · 사업장별 줄 · 합 = 합계', (tester) async {
    await _pump(tester, provider: _Owner(const ['biz1', 'biz2']), reads: _twoReads());
    await openSheet(tester, '업무별 현황');
    expect(find.byKey(const ValueKey('today-scope-sheet')), findsOneWidget);
    expect(find.bySemanticsLabel('합계 · 업무 5건 · 배정 5건'), findsOneWidget, reason: '합계 = 카드 숫자');
    expect(find.bySemanticsLabel('강남 물류센터, 업무 3건 · 배정 2건'), findsOneWidget);
    expect(find.bySemanticsLabel('송파 허브, 업무 2건 · 배정 3건'), findsOneWidget);
    expect(findVisibleTextContaining('전체 2개 사업장'), findsWidgets);
  });

  testWidgets('M-03 근무자 명단 → 범위 시트: 합계 = 카드 누적 기록 · 사업장별 배정/출근/퇴근', (tester) async {
    await _pump(tester, provider: _Owner(const ['biz1', 'biz2']), reads: _twoReads());
    await openSheet(tester, '근무자 명단');
    expect(find.bySemanticsLabel('합계 · 배정 5건 · 출근 3건 · 퇴근 1건'), findsOneWidget);
    expect(find.bySemanticsLabel('강남 물류센터, 배정 2건 · 출근 2건 · 퇴근 1건'), findsOneWidget);
    expect(find.bySemanticsLabel('송파 허브, 배정 3건 · 출근 1건 · 퇴근 0건'), findsOneWidget);
  });

  testWidgets('M-04 처리할 일 · 공고 현황 · 다가오는 근무 부제에 범위', (tester) async {
    await _pump(tester, provider: _Owner(const ['biz1', 'biz2']), reads: _twoReads());
    expect(find.bySemanticsLabel('전체 2개 사업장'), findsNWidgets(2), reason: '처리할 일 · 공고 현황 부제');
    expect(find.bySemanticsLabel('앞으로 7일 · 전체 2개 사업장'), findsOneWidget);
  });

  testWidgets('M-05 한 사업장 업무 회차 실패 — 시트는 그 사업장을 0 으로 말하지 않는다', (tester) async {
    await _pump(tester,
        provider: _Owner(const ['biz1', 'biz2']),
        reads: _twoReads(rows: {..._twoRows, 'biz2': StateError('synthetic')}));
    expect(findVisibleTextContaining('조회된 1곳 기준'), findsOneWidget);
    await openSheet(tester, '업무별 현황');
    expect(find.bySemanticsLabel('조회된 사업장 합계 · 업무 3건 · 배정 2건'), findsOneWidget);
    expect(find.bySemanticsLabel('송파 허브, 확인하지 못했어요'), findsOneWidget);
    expect(find.bySemanticsLabel('강남 물류센터, 업무 3건 · 배정 2건'), findsOneWidget);
  });

  testWidgets('M-06 320dp · 글자 2.0 — 홈·시트 넘침 0', (tester) async {
    await _pump(tester,
        size: const Size(320, 7000),
        textScale: 2.0,
        provider: _Owner(const ['biz1', 'biz2']),
        reads: _twoReads());
    expect(tester.takeException(), isNull);
    expect(findVisibleText('업무 5건 · 배정 5건'), findsOneWidget);
    await openSheet(tester, '업무별 현황');
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('today-scope-sheet')), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await openSheet(tester, '근무자 명단');
    expect(tester.takeException(), isNull);
  });

  testWidgets('M-07 한 사업장 — 사업장명 반복 0 · 범위 줄 없음', (tester) async {
    await _pump(tester, reads: _reads(dayRows: _defaultRows, roster: [_app('c1', '09:00', '18:00')]));
    expect(findVisibleTextContaining('개 사업장'), findsNothing);
    expect(findVisibleText('피킹 · 09:00~18:00'), findsOneWidget);
  });
}
