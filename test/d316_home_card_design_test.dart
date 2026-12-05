// [D316 · 디자인 협업316] 관리자 홈 '오늘의 근무' 아이콘 행형(A) · 공고 현황/다가오는 근무 아이콘(B) ·
//   근로자 compact 공고 카드 썸네일·placeholder·상단형·상태축·찜 48(C) — 실제 위젯 시험.
//
//   사양: records/reports/ALFIT_VISUAL_design_316_2026-12-02.md §2–§5.
//   글꼴 = 번들 NotoSansKR(+ MaterialIcons) 를 불러 실제 폭으로 잰다.
//   D316_PNG_OUT 환경변수가 있으면 그 폴더에 확인용 PNG 를 쓴다(LOCAL 렌더 · 기기 캡처 아님).
import 'dart:io';
import 'dart:ui' as ui;

import 'package:firebase_core/firebase_core.dart';
// ignore: depend_on_referenced_packages
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
// ignore: depend_on_referenced_packages
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/du1_vq_capture.dart' show vqLoadFonts;
import 'support/visible_text.dart';
import 'package:ALfit/controllers/workforce_controller.dart';
import 'package:ALfit/models/core/application_model.dart';
import 'package:ALfit/models/core/business_member_model.dart';
import 'package:ALfit/models/core/business_model.dart';
import 'package:ALfit/models/core/contract_template_model.dart';
import 'package:ALfit/models/core/legal_readiness.dart';
import 'package:ALfit/models/core/to_model.dart';
import 'package:ALfit/models/core/user_model.dart';
import 'package:ALfit/models/core/work_detail_data.dart';
import 'package:ALfit/models/ui/admin_home_summary_model.dart';
import 'package:ALfit/models/ui/admin_to_list_ui_models.dart';
import 'package:ALfit/models/ui/day_staffing_row.dart';
import 'package:ALfit/models/ui/staffing_readiness_model.dart';
import 'package:ALfit/providers/notification_provider.dart';
import 'package:ALfit/providers/user_provider.dart';
import 'package:ALfit/screens/business_admin/admin_home_reads.dart';
import 'package:ALfit/screens/business_admin/business_admin_home_screen.dart';
import 'package:ALfit/services/business_posting_readiness.dart';
import 'package:ALfit/theme/app_colors.dart';
import 'package:ALfit/theme/role_theme.dart';
import 'package:ALfit/utils/admin_tab_switcher.dart';
import 'package:ALfit/utils/format_helper.dart';
import 'package:ALfit/utils/responsive_helper.dart';
import 'package:ALfit/utils/text_layout.dart';
import 'package:ALfit/widgets/common/skeleton_widget.dart';
import 'package:ALfit/widgets/user/cards/job_image_placeholder.dart';
import 'package:ALfit/widgets/user/cards/user_to_card.dart';

// ── 공용 ─────────────────────────────────────────────────────────────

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

final String _pngOut = Platform.environment['D316_PNG_OUT'] ?? '';

Future<void> _png(WidgetTester t, GlobalKey key, String name) async {
  if (_pngOut.isEmpty) return;
  final dir = Directory(_pngOut)..createSync(recursive: true);
  final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  await t.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2.0);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    File('${dir.path}/$name.png').writeAsBytesSync(bytes!.buffer.asUint8List());
  });
}

/// 넘침 메시지 수집(다른 오류는 그대로 올린다).
List<String> _catchOverflow() {
  final overflows = <String>[];
  final prev = FlutterError.onError;
  FlutterError.onError = (d) {
    final m = d.exceptionAsString();
    if (m.contains('overflowed')) {
      overflows.add(m.split('\n').first);
    } else {
      prev?.call(d);
    }
  };
  addTearDown(() => FlutterError.onError = prev);
  return overflows;
}

Iterable<Icon> _iconsIn(WidgetTester t, Finder scope) =>
    t.widgetList<Icon>(find.descendant(of: scope, matching: find.byType(Icon)));

// ── 관리자 홈 fixture(u304b 시험과 같은 경계) ─────────────────────────────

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
  Map<String, Object> dayRows = const {},
  List<ApplicationModel> roster = const [],
  DateTime Function()? clock,
}) {
  return AdminHomeReads(
    summary: ({String? selectedBusinessId}) async => _summary(),
    businessesByIds: (ids) async => [_biz('biz1', '강남 물류센터')],
    staffingReadiness: ({String? selectedBusinessId}) async => _staffing(),
    attendanceByDate: ({required String businessId, required DateTime date}) async => const [],
    confirmedWorkers: ({required DateTime date, required String businessId}) async =>
        roster.where((a) => a.businessId == businessId).toList(),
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
      final v = dayRows[businessId];
      if (v == null) return const <DayStaffingRow>[];
      if (v is List<DayStaffingRow>) return v;
      throw v;
    },
  );
}

TOGroupItem _post(String id, {bool published = true, String mode = 'immediate', DateTime? at}) => TOGroupItem(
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
        rangeEnd: DateTime.now().add(const Duration(days: 30)),
        type: 'contract',
      ),
    );

WorkforceController _postings() {
  final c = WorkforceController();
  c.seedLoadedForTest([
    _post('p1'),
    _post('r1', published: false, mode: 'scheduled', at: DateTime.now().add(const Duration(days: 2))),
    _post('h1', published: false),
  ]);
  return c;
}

final _rows = <String, Object>{
  'biz1': [
    _row('a', '06:00', '09:00', req: 1, conf: 1),
    _row('b', '09:00', '18:00', req: 2, conf: 1),
    _row('c', '14:00', '18:00', req: 1, conf: 0, workType: '상차'),
  ],
};

final _homeShot = GlobalKey();

Future<void> _pumpHome(WidgetTester t, {
  required AdminHomeReads reads,
  double w = 390,
  double h = 2600,
  double scale = 1.0,
}) async {
  t.view.physicalSize = Size(w, h);
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.reset);
  final c = _postings();
  addTearDown(c.dispose);
  await t.pumpWidget(RepaintBoundary(
    key: _homeShot,
    child: MultiProvider(
      providers: [
        ChangeNotifierProvider<UserProvider>(create: (_) => _Owner(const ['biz1'])),
        ChangeNotifierProvider<NotificationProvider>(create: (_) => NotificationProvider()),
      ],
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        builder: (ctx, child) => MediaQuery(
          data: MediaQuery.of(ctx).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: BusinessAdminHomeScreen(reads: reads, postingController: c),
      ),
    ),
  ));
  for (var i = 0; i < 20; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

final _today_ = find.byKey(const ValueKey('admin-home-today-section'));

bool _hasWash(WidgetTester t, String key) => find
    .descendant(
        of: find.byKey(ValueKey(key)),
        matching: find.byWidgetPredicate(
            (w) => w is CustomPaint && w.painter?.runtimeType.toString() == '_D316WashPainter'))
    .evaluate()
    .isNotEmpty;

Text _sentence(WidgetTester t, String key) => t
    .widgetList<Text>(find.descendant(of: find.byKey(ValueKey(key)), matching: find.byType(Text)))
    .first;

// ── 근로자 카드 fixture ──────────────────────────────────────────────

class _UserDouble extends UserProvider {
  @override
  UserModel? get currentUser =>
      UserModel(uid: 'u1', username: 'u1', name: '김근로', email: 'u1@alfit.local', role: UserRole.USER, accountStatus: 'active');
}

DateTime _day(int offset) {
  final n = DateTime.now();
  return DateTime(n.year, n.month, n.day).add(Duration(days: offset));
}

const _wd = WorkDetailData(wdId: 'wdA', workType: '분류', workTypeIcon: 'inventory', wage: 12000, requiredCount: 3,
    startTime: '09:00', endTime: '13:00');

TOModel _to({String title = '물류센터 분류 공고', int confirmed = 1, String business = '골든패스 테스트 사업장'}) => TOModel(
      id: 'T1', businessId: 'biz1', businessName: business, businessCity: '평택시', type: 'contract',
      title: title, creatorUID: 'admin1', status: TOStatus.active, deadlineType: 'NONE', hoursBeforeStart: 0,
      workDetails: const [_wd], totalRequired: 3, totalConfirmed: confirmed, totalPending: 0, isPublished: true,
      publishMode: 'immediate', rangeStart: _day(2), rangeEnd: _day(30), createdAt: _day(-3), statusUpdatedAt: _day(-3),
    );

ApplicationModel _myApp() => ApplicationModel(
      id: 'A1',
      uid: 'u1',
      toId: 'T1',
      businessId: 'biz1',
      businessName: '골든패스 테스트 사업장',
      toTitle: '물류센터 분류 공고',
      selectedWorkType: '분류',
      startTime: '09:00',
      endTime: '13:00',
      wage: 12000,
      wageType: 'hourly',
      status: 'PENDING',
      workDate: _day(2),
      appliedAt: _day(-1),
    );

final _cardShot = GlobalKey();

Future<List<String>> _pumpCard(WidgetTester t, TOModel to,
    {required double w, required double scale, List<ApplicationModel> apps = const []}) async {
  final ovf = _catchOverflow();
  t.view.physicalSize = Size(w, 900);
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.reset);
  await t.pumpWidget(ChangeNotifierProvider<UserProvider>.value(
    value: _UserDouble(),
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: RoleTheme.workerTheme,
      builder: (ctx, child) =>
          MediaQuery(data: MediaQuery.of(ctx).copyWith(textScaler: TextScaler.linear(scale)), child: child!),
      home: Scaffold(
        backgroundColor: AppColors.background,
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: RepaintBoundary(
            key: _cardShot,
            child: ColoredBox(
              color: AppColors.background,
              child: UserTOCard(to: to, myApplications: apps, onApplySuccess: () {}, compact: true, showBusinessImage: true),
            ),
          ),
        ),
      ),
    ),
  ));
  for (var i = 0; i < 6; i++) {
    await t.pump(const Duration(milliseconds: 50));
  }
  return ovf;
}

Finder _plain(String needle) => find.byWidgetPredicate(
    (w) => w is RichText && TextLayout.plain(w.text.toPlainText(includeSemanticsLabels: false)).contains(needle));

/// 사양 §4.2 전환식 — W(사진+제목 묶음 폭) · s · t=scale(16)/16.
String _specMode(double avail, double s, double t) {
  if (avail - 72 * s - 10 * s >= 160 * t) return 'left72';
  if (avail - 56 * s - 10 * s >= 160 * t) return 'left56';
  return 'top72';
}

void main() {
  final switched = <int>[];
  setUp(() {
    SharedPreferences.setMockInitialValues({'tour_completed_admin_home': true});
    switched.clear();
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
    await vqLoadFonts();
  });

  // ═══ A · 오늘의 근무 ═══════════════════════════════════════════════

  testWidgets('A1 현재 시간대>0 — 이 행만 brandSurface 옅은 바탕 · brand 그림 · 700 / 원문·순서 유지', (t) async {
    await _pumpHome(t, reads: _reads(dayRows: _rows, roster: [_app('c1', '09:00', '18:00')]));
    expect(findVisibleText('업무 3건 · 배정 2건'), findsOneWidget);
    expect(findVisibleText('예정 시간 기준'), findsOneWidget);
    expect(findVisibleText('예정 종료 1건'), findsOneWidget);
    expect(findVisibleText('현재 시간대 1건'), findsOneWidget);
    expect(findVisibleText('14:00 시작 · 업무 1건 · 배정 0건'), findsOneWidget);
    expect(findVisibleText('누적 출퇴근 기록 · 출근 0건 · 퇴근 0건'), findsOneWidget);
    expect(_hasWash(t, 'admin-home-today-now'), isTrue);
    expect(_hasWash(t, 'admin-home-today-ended'), isFalse);
    expect(_hasWash(t, 'admin-home-today-next'), isFalse);
    final nowIcon = _iconsIn(t, find.byKey(const ValueKey('admin-home-today-now'))).first;
    expect(nowIcon.icon, Icons.schedule);
    expect(nowIcon.color, AppColors.brand);
    expect(_sentence(t, 'admin-home-today-now').style?.fontWeight, FontWeight.w700);
    // 순서: 규모 → 종료 → 현재 → 다음 → 기록
    double y(String k) => t.getTopLeft(find.byKey(ValueKey(k))).dy;
    expect(y('admin-home-today-scale') < y('admin-home-today-ended'), isTrue);
    expect(y('admin-home-today-ended') < y('admin-home-today-now'), isTrue);
    expect(y('admin-home-today-now') < y('admin-home-today-next'), isTrue);
    expect(y('admin-home-today-next') < y('admin-home-today-records'), isTrue);
    // 규모 = 하나의 Text.rich · 수+단위 18/700
    final scale = t.widget<Text>(find.byKey(const ValueKey('admin-home-today-scale')));
    final spans = (scale.textSpan! as TextSpan).children!.cast<TextSpan>();
    final strong = spans.where((s) => s.style?.fontSize == 18 && s.style?.fontWeight == FontWeight.w700)
        .map((s) => visibleText(s.text!)).toList();
    expect(strong, ['3건', '2건']);
    // 구분선 1개 · 시간행 InkWell 0(누를 수 있는 것은 두 일반 탐색 버튼뿐)
    expect(find.descendant(of: _today_, matching: find.byKey(const ValueKey('admin-home-today-divider'))), findsOneWidget);
    expect(find.descendant(of: _today_, matching: find.byType(InkWell)), findsNWidgets(2));
    expect(find.descendant(of: _today_, matching: find.byIcon(Icons.chevron_right)), findsNothing);
    await _png(t, _homeShot, 'A_home_390_s1.0_now1');
  });

  testWidgets('A2 현재 시간대 0 — 강조면 제거 · textSecondary 그림 · 400', (t) async {
    await _pumpHome(t, reads: _reads(dayRows: _rows, clock: () => _clockAt(5, 0)));
    expect(findVisibleText('현재 시간대 0건'), findsOneWidget);
    expect(_hasWash(t, 'admin-home-today-now'), isFalse);
    final nowIcon = _iconsIn(t, find.byKey(const ValueKey('admin-home-today-now'))).first;
    expect(nowIcon.color, AppColors.textSecondary);
    expect(_sentence(t, 'admin-home-today-now').style?.fontWeight, FontWeight.w400);
    expect(findVisibleText('06:00 시작 · 업무 1건 · 배정 1건'), findsOneWidget);
    await _png(t, _homeShot, 'A_home_390_s1.0_now0');
  });

  testWidgets('A3 모두 예정 종료 — 문구·history 그림 textSecondary · 녹색 완료 0 · 기록/버튼 유지', (t) async {
    await _pumpHome(t, reads: _reads(dayRows: _rows, clock: () => _clockAt(23, 0)));
    expect(findVisibleText('예정된 근무시간이 모두 지났어요'), findsOneWidget);
    final ic = _iconsIn(t, find.byKey(const ValueKey('admin-home-today-all-passed'))).first;
    expect(ic.icon, Icons.history);
    expect(ic.color, AppColors.textSecondary);
    expect(find.descendant(of: _today_, matching: find.byIcon(Icons.check_circle)), findsNothing);
    expect(findVisibleTextContaining('근무 완료'), findsNothing);
    expect(find.text('업무별 현황'), findsOneWidget);
    expect(find.text('근무자 명단'), findsOneWidget);
    await _png(t, _homeShot, 'A_home_390_s1.0_allpassed');
  });

  testWidgets('A4 정상 빈 상태 — event 그림 textSecondary · 버튼 0', (t) async {
    await _pumpHome(t, reads: _reads(dayRows: const {}));
    expect(findVisibleText('오늘 예정된 근무가 없어요'), findsOneWidget);
    final ic = _iconsIn(t, _today_).firstWhere((i) => i.icon == Icons.event);
    expect(ic.color, AppColors.textSecondary);
    expect(find.text('업무별 현황'), findsNothing);
    await _png(t, _homeShot, 'A_home_390_s1.0_empty');
  });

  testWidgets('A5 전체 실패 — 숫자 숨김(규모 줄 0) · 다시 시도 유지', (t) async {
    await _pumpHome(t, reads: _reads(dayRows: {'biz1': StateError('boom')}));
    expect(findVisibleText('오늘 업무 현황을 불러오지 못했어요'), findsOneWidget);
    expect(find.byKey(const ValueKey('admin-home-today-scale')), findsNothing);
    expect(findVisibleTextContaining('업무 0건'), findsNothing);
    expect(find.descendant(of: _today_, matching: find.text('다시 시도')), findsWidgets);
    await _png(t, _homeShot, 'A_home_390_s1.0_failed');
  });

  testWidgets('A6 시각 미상 + 확인된 다음 시작 — info 그림 warningDark · 분기 원문 유지', (t) async {
    await _pumpHome(t, reads: _reads(dayRows: {
      'biz1': [_row('a', '06:00', '09:00', req: 1, conf: 1), _row('u', '??', '??'), _row('c', '14:00', '18:00')],
    }, clock: () => _clockAt(10, 0)));
    expect(findVisibleText('확인된 다음 시작 14:00 시작 · 업무 1건 · 배정 0건'), findsOneWidget);
    expect(findVisibleText('시간 확인 필요 1건'), findsOneWidget);
    final ic = _iconsIn(t, find.byKey(const ValueKey('admin-home-today-time-unknown'))).first;
    expect(ic.icon, Icons.info);
    expect(ic.color, AppColors.warningDark);
  });

  testWidgets('A7 아이콘 catalog 해석 — work fallback 0(사양 §3 아이콘 구현 주의)', (t) async {
    await _pumpHome(t, reads: _reads(dayRows: _rows, roster: [_app('c1', '09:00', '18:00')]));
    final all = t.widgetList<Icon>(find.byType(Icon)).map((i) => i.icon).toSet();
    for (final want in [Icons.assignment, Icons.history, Icons.schedule, Icons.event, Icons.list_alt,
        Icons.visibility, Icons.visibility_off, Icons.calendar_today]) {
      expect(all.contains(want), isTrue, reason: '$want');
    }
    // 오늘 카드·공고 현황·다가오는 근무 안에 work(fallback) 그림 0
    for (final k in ['admin-home-today-section', 'admin-home-postings-section', 'admin-home-upcoming-section']) {
      expect(find.descendant(of: find.byKey(ValueKey(k)), matching: find.byIcon(Icons.work)), findsNothing, reason: k);
    }
  });

  testWidgets('A8 화면 읽기 — 현재 행 = 문장 → 징후 → 업무 맥락(한 번)', (t) async {
    final h = t.ensureSemantics();
    await _pumpHome(t, reads: _reads(dayRows: _rows, roster: [_app('c1', '09:00', '18:00')]));
    expect(find.bySemanticsLabel(RegExp(r'^현재 시간대 1건, 배정 공백 있음, 출근 미기록 있음, 피킹 · 09:00~18:00$')),
        findsOneWidget);
    expect(find.bySemanticsLabel(RegExp(r'^14:00 시작 · 업무 1건 · 배정 0건, 배정 공백 있음, 상차 · 14:00~18:00$')),
        findsOneWidget);
    expect(find.bySemanticsLabel(RegExp(r'^누적 출퇴근 기록, 배정 건수 기준, 출근 기록 0건, 퇴근 기록 0건$')), findsOneWidget);
    h.dispose();
  });

  testWidgets('A9 버튼 색 — 업무별 현황 brand · 근무자 명단 textPrimary · 높이 ≥52', (t) async {
    await _pumpHome(t, reads: _reads(dayRows: _rows, roster: [_app('c1', '09:00', '18:00')]));
    Color? colorOf(String s) => t.widget<Text>(find.text(s)).style?.color;
    expect(colorOf('업무별 현황'), AppColors.brand);
    expect(colorOf('근무자 명단'), AppColors.textPrimary);
  });

  // 320dp · 1.0/1.3/2.0 + 390/1.0 — 넘침 0 · 원문 보존 · 버튼 가로/세로 실측 전환
  for (final c in const [
    (w: 390.0, s: 1.0),
    (w: 320.0, s: 1.0),
    (w: 320.0, s: 1.3),
    (w: 320.0, s: 2.0),
  ]) {
    testWidgets('A10-${c.w.toInt()}-${c.s} 넘침 0 · 원문 · 버튼 전환', (t) async {
      final ovf = _catchOverflow();
      await _pumpHome(t, w: c.w, h: 6000, scale: c.s,
          reads: _reads(dayRows: _rows, roster: [_app('c1', '09:00', '18:00')]));
      expect(t.takeException(), isNull);
      expect(ovf, isEmpty, reason: ovf.join(' | '));
      for (final s in ['업무 3건 · 배정 2건', '예정 종료 1건', '현재 시간대 1건', '14:00 시작 · 업무 1건 · 배정 0건',
          '누적 출퇴근 기록 · 출근 0건 · 퇴근 0건']) {
        expect(findVisibleText(s), findsOneWidget, reason: s);
      }
      final a = t.getRect(find.ancestor(of: find.text('업무별 현황'), matching: find.byType(InkWell)).first);
      final b = t.getRect(find.ancestor(of: find.text('근무자 명단'), matching: find.byType(InkWell)).first);
      expect(a.height, greaterThanOrEqualTo(48));
      expect(b.height, greaterThanOrEqualTo(48));
      // 실측 조건 재계산: max(라벨)+32 <= (폭−8)/2
      final ctx = t.element(find.text('업무별 현황'));
      final style = ResponsiveHelper.bodyStyle(ctx).copyWith(fontWeight: FontWeight.bold);
      double wOf(String s) {
        final tp = TextPainter(
            text: TextSpan(text: s, style: DefaultTextStyle.of(ctx).style.merge(style)),
            textDirection: TextDirection.ltr,
            textScaler: MediaQuery.textScalerOf(ctx),
            maxLines: 1)
          ..layout();
        return tp.width;
      }
      final widest = [wOf('업무별 현황'), wOf('근무자 명단')].reduce((x, y) => x > y ? x : y);
      final content = b.right - a.left;
      final horizontal = (a.top - b.top).abs() < 0.5;
      final expectH = widest + 32 <= ((horizontal ? content : a.width) - 8) / 2;
      expect(horizontal, expectH, reason: 'widest=$widest content=${horizontal ? content : a.width}');
      if (!horizontal) expect(a.top < b.top, isTrue, reason: '세로 = 업무별 현황 → 근무자 명단');
      if (c.w == 390 && c.s == 1.0) expect(horizontal, isTrue);
      if (c.s == 2.0) expect(horizontal, isFalse);
      await _png(t, _homeShot, 'A_home_${c.w.toInt()}_s${c.s}');
    });
  }

  // ═══ B · 공고 현황 · 다가오는 근무 ═══════════════════════════════════

  testWidgets('B1 공고 현황 — 세 줄 아이콘 conceptNavy · {n}건 18/700 textPrimary · 경고색 0 · 탭 유지', (t) async {
    await _pumpHome(t, reads: _reads(dayRows: _rows));
    for (final (k, icon, text) in [
      ('admin-home-postings-published', Icons.visibility, '공개 1건'),
      ('admin-home-postings-scheduled', Icons.schedule, '공개 예약 1건'),
      ('admin-home-postings-unpublished', Icons.visibility_off, '미공개 1건'),
    ]) {
      final row = find.byKey(ValueKey(k));
      final icons = _iconsIn(t, row).toList();
      expect(icons.first.icon, icon);
      expect(icons.first.color, AppColors.conceptNavy);
      expect(icons.any((i) => i.color == AppColors.warningDark || i.color == AppColors.errorDark), isFalse);
      expect(find.descendant(of: row, matching: findVisibleText(text)), findsOneWidget);
    }
    await t.ensureVisible(find.byKey(const ValueKey('admin-home-postings-published')));
    await t.tap(find.byKey(const ValueKey('admin-home-postings-published')));
    await t.pump();
    expect(switched, [AdminTabSwitcher.jobsTab]);
  });

  testWidgets('B2 다가오는 근무 — calendar_today conceptNavy · 필요/배정 수+단위 18/700 · 원문 유지', (t) async {
    await _pumpHome(t, reads: _reads(dayRows: _rows));
    final sec = find.byKey(const ValueKey('admin-home-upcoming-section'));
    final cal = _iconsIn(t, sec).firstWhere((i) => i.icon == Icons.calendar_today);
    expect(cal.color, AppColors.conceptNavy);
    final line = t.widget<Text>(find.descendant(of: sec, matching: findVisibleText('필요 3자리 · 배정 1건')));
    final strong = (line.textSpan! as TextSpan).children!.cast<TextSpan>()
        .where((s) => s.style?.fontWeight == FontWeight.w700 && s.style?.fontSize == 18)
        .map((s) => visibleText(s.text!)).toList();
    expect(strong, ['3자리', '1건']);
  });

  // ═══ C · 근로자 compact 카드 ═══════════════════════════════════════

  for (final c in const [
    (w: 390.0, s: 1.0, mode: 'left72'),
    (w: 320.0, s: 1.0, mode: 'left72'),
    (w: 320.0, s: 1.3, mode: 'left56'),
    (w: 320.0, s: 2.0, mode: 'top72'),
  ]) {
    testWidgets('C1-${c.w.toInt()}-${c.s} 세 분기(${c.mode}) · 선명 placeholder · 넘침 0 · 정보 보존', (t) async {
      final ovf = await _pumpCard(t, _to(), w: c.w, scale: c.s);
      final ctx = t.element(find.byType(UserTOCard));
      final rs = ResponsiveHelper.spacing(ctx, 1);
      final tt = MediaQuery.textScalerOf(ctx).scale(16) / 16;
      final lb = find.descendant(of: find.byType(UserTOCard), matching: find.byType(LayoutBuilder)).first;
      final avail = t.getRect(lb).width;
      expect(_specMode(avail, rs, tt), c.mode, reason: 'avail=$avail s=$rs t=$tt');
      final img = find.byType(CompactJobImage);
      expect(img, findsOneWidget, reason: '세 분기 모두 사진 칸 보존(숨김 0)');
      final r = t.getRect(img);
      final want = c.mode == 'left56' ? 56 * rs : 72 * rs;
      expect(r.width, closeTo(want, 0.01));
      expect(r.height, closeTo(want, 0.01));
      final title = t.getRect(find.text('물류센터 분류 공고'));
      if (c.mode == 'top72') {
        expect(find.byKey(const ValueKey('compact-card-image-top')), findsOneWidget);
        expect(title.top, greaterThanOrEqualTo(r.bottom - 0.01), reason: '상단형 — 제목은 사진 아래 전폭');
      } else {
        expect(find.byKey(const ValueKey('compact-card-image-left')), findsOneWidget);
        expect(title.left, greaterThan(r.right), reason: '왼쪽형 — 제목은 사진 오른쪽');
        expect((title.top - r.top).abs() < 8, isTrue, reason: '사진 = 본문 첫 줄 상단 정렬');
      }
      // placeholder = brandSurface 바탕 · conceptNavy 그림 · opacity 1 · 72s=28 / 56s=24
      final ph = t.widget<JobImagePlaceholder>(find.byType(JobImagePlaceholder));
      expect(ph.clearIconSize, c.mode == 'left56' ? 24 : 28);
      expect(find.descendant(of: img, matching: find.byType(Opacity)), findsNothing);
      final icon = t.widget<Icon>(find.descendant(of: img, matching: find.byType(Icon)));
      expect(icon.color, AppColors.conceptNavy);
      expect(icon.size, c.mode == 'left56' ? 24 : 28);
      expect(icon.icon, Icons.inventory, reason: '전달받은 업무유형 아이콘');
      final boxes = t.widgetList<Container>(find.descendant(of: img, matching: find.byType(Container)));
      expect(boxes.any((b) => b.color == AppColors.brandSurface), isTrue);
      // 정보 보존
      expect(_plain('12,000'), findsWidgets, reason: '급여');
      expect(_plain('골든패스'), findsWidgets, reason: '위치·사업장명');
      expect(_plain('09:00'), findsWidgets, reason: '시간');
      expect(_plain('잔여 2명'), findsOneWidget, reason: '모집 현황');
      expect(find.text('물류센터 분류 공고'), findsOneWidget);
      // 찜 48×48
      final fav = t.getSize(find.byKey(const ValueKey('compact-card-favorite')));
      expect(fav.width, greaterThanOrEqualTo(48));
      expect(fav.height, greaterThanOrEqualTo(48));
      expect(ovf, isEmpty, reason: ovf.join(' | '));
      await _png(t, _cardShot, 'C_card_${c.w.toInt()}_s${c.s}_${c.mode}');
      await t.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final c in const [(w: 390.0, s: 1.0), (w: 320.0, s: 2.0)]) {
    testWidgets('C2-${c.w.toInt()}-${c.s} 지원완료 × 모집 마감 동시 · 상태행 · overlay 0 · 흐림 0', (t) async {
      final ovf = await _pumpCard(t, _to(confirmed: 3, business: '골든패스 테스트 사업장 평택 제2물류센터 야간동'),
          w: c.w, scale: c.s, apps: [_myApp()]);
      expect(find.text('지원완료'), findsOneWidget);
      expect(find.byKey(const ValueKey('compact-card-recruit-closed')), findsOneWidget);
      expect(find.text('모집 마감'), findsOneWidget);
      final closed = t.widget<Container>(find.byKey(const ValueKey('compact-card-recruit-closed')));
      expect((closed.decoration! as BoxDecoration).color, AppColors.grey100);
      expect(t.widget<Text>(find.text('모집 마감')).style?.color, AppColors.textSecondary);
      // 지원완료 = 위치 줄 아래 · 사진 위 overlay 0
      final applied = t.getRect(find.text('지원완료'));
      final locTop = t.getRect(_plain('골든패스').first).top;
      expect(applied.top, greaterThan(locTop));
      final img = t.getRect(find.byType(CompactJobImage));
      expect(applied.overlaps(img), isFalse, reason: '사진 위 배지 overlay 0');
      // 모집 마감 = 급여 아래 독립 줄
      expect(t.getRect(find.text('모집 마감')).top, greaterThan(t.getRect(_plain('12,000').first).bottom - 0.5));
      // 전체 카드 흐림 0
      expect(find.descendant(of: find.byType(UserTOCard), matching: find.byType(Opacity)), findsNothing);
      // 상세 탭 receiver(InkWell) 유지 · 찜 48
      expect(find.descendant(of: find.byType(UserTOCard), matching: find.byType(InkWell)), findsWidgets);
      expect(t.getSize(find.byKey(const ValueKey('compact-card-favorite'))).width, greaterThanOrEqualTo(48));
      expect(ovf, isEmpty, reason: ovf.join(' | '));
      await _png(t, _cardShot, 'C_card_${c.w.toInt()}_s${c.s}_applied_closed');
      await t.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('C3 찜 탭 — 48 영역 안 가장자리 탭도 찜 토글(상세 이동 아님)', (t) async {
    final provider = _FavUser();
    t.view.physicalSize = const Size(390, 900);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    await t.pumpWidget(ChangeNotifierProvider<UserProvider>.value(
      value: provider,
      child: MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: UserTOCard(to: _to(), myApplications: const [], onApplySuccess: () {}, compact: true, showBusinessImage: true),
          ),
        ),
      ),
    ));
    await t.pump(const Duration(milliseconds: 100));
    final r = t.getRect(find.byKey(const ValueKey('compact-card-favorite')));
    await t.tapAt(r.topLeft + const Offset(3, 3));
    await t.pump();
    expect(provider.toggled, ['T1']);
    await t.pumpWidget(const SizedBox.shrink());
  });

  for (final c in const [(w: 390.0, s: 1.0, top: false), (w: 320.0, s: 2.0, top: true)]) {
    testWidgets('C4-SKEL-${c.w.toInt()}-${c.s} 스켈레톤 같은 분기 · 넘침 0', (t) async {
      final ovf = _catchOverflow();
      t.view.physicalSize = Size(c.w, 900);
      t.view.devicePixelRatio = 1.0;
      addTearDown(t.view.reset);
      await t.pumpWidget(MaterialApp(
        builder: (ctx, child) =>
            MediaQuery(data: MediaQuery.of(ctx).copyWith(textScaler: TextScaler.linear(c.s)), child: child!),
        home: const Scaffold(body: TOListSkeleton(compact: true)),
      ));
      await t.pump(const Duration(milliseconds: 50));
      final ctx = t.element(find.byType(TOListSkeleton));
      final rs = ResponsiveHelper.spacing(ctx, 1);
      final squares = find.byWidgetPredicate((w) => w is Container && w.constraints != null &&
          w.constraints!.maxWidth.isFinite && (w.constraints!.maxWidth - 72 * rs).abs() < 0.01 &&
          (w.constraints!.maxWidth - w.constraints!.maxHeight).abs() < 0.01);
      expect(squares, findsWidgets, reason: '72·s 사진 칸(숨김 0)');
      expect(ovf, isEmpty, reason: ovf.join(' | '));
      await t.pumpWidget(const SizedBox.shrink());
    });
  }
}

class _FavUser extends _UserDouble {
  final toggled = <String>[];
  @override
  bool isFavoriteTo(String toId) => false;
  @override
  Future<void> toggleFavoriteTo(String toId) async => toggled.add(toId);
}
