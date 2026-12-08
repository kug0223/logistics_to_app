// [LABOR1 · 대표 12-08 "총인건비는 세전 세후 둘다 보이는게 좋겠음"] 관리자 급여 합계 = 세전·실수령 두 줄.
//   H. 공용 합(SettledPaySum) 수학 — 섞인 상태 · 0원 · 누락(세전/실수령) · 확정 전 제외 · 옛 서버 요약(세전 없음)
//   S. 표면 — 연간 통계 · 월 상세 · 급여 현황(월 카드·월 화면·사람 행) · 지급 현황 근무자 상세 · 근로자 급여 상세에
//      '세전'·'실수령' 두 라벨이 보인다 · 읽기 실패는 '확인 불가' 그대로
//   N. 320×640 · 글자 2.0(관리자 테마 · 번들 NotoSansKR) — 넘침 0 · 피할 수 있는 낱말 안 줄바꿈 0
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:provider/provider.dart';

import 'package:ALfit/models/core/attendance_model.dart';
import 'package:ALfit/models/core/business_model.dart';
import 'package:ALfit/models/core/payroll_summary_model.dart';
import 'package:ALfit/models/core/user_model.dart';
import 'package:ALfit/models/core/wage_detail_model.dart';
import 'package:ALfit/providers/notification_provider.dart';
import 'package:ALfit/providers/user_provider.dart';
import 'package:ALfit/screens/business_admin/admin_month_detail_screen.dart';
import 'package:ALfit/screens/business_admin/admin_stats_screen.dart';
import 'package:ALfit/screens/business_admin/payroll/payroll_overview_reads.dart';
import 'package:ALfit/screens/business_admin/payroll/payroll_overview_screen.dart';
import 'package:ALfit/screens/business_admin/payroll/payroll_payment_dashboard_screen.dart';
import 'package:ALfit/screens/business_admin/payroll/payroll_worker_detail_screen.dart';
import 'package:ALfit/services/admin_stats_service.dart';
import 'package:ALfit/theme/role_theme.dart';
import 'package:ALfit/utils/format_helper.dart';
import 'package:ALfit/utils/settled_pay_sum.dart';
import 'package:ALfit/widgets/admin/gross_net_total.dart';

import 'support/du_word_break.dart';
import 'support/perm_facts_double.dart';
import 'support/visible_text.dart';

class _FakeApp extends Fake with MockPlatformInterfaceMixin implements FirebaseAppPlatform {
  @override
  String get name => defaultFirebaseAppName;
  @override
  FirebaseOptions get options => const FirebaseOptions(apiKey: 'k', appId: 'a', messagingSenderId: 's', projectId: 'p');
}

class _FakeCore extends FirebasePlatform with MockPlatformInterfaceMixin {
  @override
  FirebaseAppPlatform app([String name = defaultFirebaseAppName]) => _FakeApp();
  @override
  Future<FirebaseAppPlatform> initializeApp({String? name, FirebaseOptions? options}) async => _FakeApp();
  @override
  List<FirebaseAppPlatform> get apps => [_FakeApp()];
}

class _Admin extends UserProvider with PermFactsDouble {
  @override
  UserModel? get factUser => _user;
  @override
  UserModel? get currentUser => _user;
  static final _user = UserModel(uid: 'admin1', username: 'admin1', name: '김관리', email: 'a@alfit.local',
      role: UserRole.BUSINESS_ADMIN, managedBusinessIds: const ['biz1', 'b1']);
  @override
  bool get isBusinessAdmin => true;
  @override
  bool get isSubAdmin => false;
  @override
  String? get effectiveBusinessId => null;
  @override
  VoidCallback watchBusinessPermissions(String businessId) => () {};
}

// ── 레코드 ────────────────────────────────────────────────────────
WageDetailModel _wd(int gross, int net, {bool known = true}) => WageDetailModel(
    wageType: 'hourly', baseWage: 10320, totalAmount: gross, netWage: net, calculatedAt: DateTime(2026, 9, 30), totalAmountKnown: known);

AttendanceModel _att(String id,
        {String ws = 'confirmed', String status = AttendanceModel.statusPresent, int? finalWage, WageDetailModel? wd}) =>
    AttendanceModel(
      id: id, applicationId: 'app', userId: 'u1', businessId: 'b1', businessName: 'B',
      workDate: DateTime.utc(2026, 9, 1), workType: '사무', status: status,
      createdAt: DateTime.utc(2026, 9, 1), wageStatus: ws, finalWage: finalWage, wageDetail: wd,
    );

// ── 화면 공용 ──────────────────────────────────────────────────────
const _narrow = Size(320, 640);
const _scale = 2.0;

Future<void> _loadFont() async {
  final loader = FontLoader('NotoSansKR');
  for (final f in const ['Regular', 'Bold']) {
    loader.addFont(rootBundle.load('assets/fonts/NotoSansKR-$f.ttf').then((b) => ByteData.sublistView(b.buffer.asUint8List())));
  }
  await loader.load();
}

Future<void> _mount(WidgetTester t, Widget home, {Size size = const Size(392, 1600), double scale = 1.0}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.reset);
  await t.pumpWidget(MultiProvider(
    providers: [
      ChangeNotifierProvider<UserProvider>(create: (_) => _Admin()),
      ChangeNotifierProvider<NotificationProvider>(create: (_) => NotificationProvider()),
    ],
    child: MaterialApp(
      theme: RoleTheme.businessAdminTheme,
      builder: (ctx, child) => MediaQuery(
          data: MediaQuery.of(ctx).copyWith(textScaler: TextScaler.linear(scale)), child: child!),
      home: KeyedSubtree(key: UniqueKey(), child: home),
    ),
  ));
  for (var i = 0; i < 20; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

/// 세전·실수령 두 줄이 보이고 각 금액이 [gross]/[net] 이다(Wrap 안 · 보이는 글자).
void _expectBoth(WidgetTester t, String gross, String net, {int n = 1}) {
  final g = find.byKey(const ValueKey('gross-net-세전'));
  final r = find.byKey(const ValueKey('gross-net-실수령'));
  expect(g, findsNWidgets(n), reason: '세전 줄');
  expect(r, findsNWidgets(n), reason: '실수령 줄');
  expect(find.descendant(of: g.first, matching: findVisibleText('세전')), findsOneWidget);
  expect(find.descendant(of: r.first, matching: findVisibleText('실수령')), findsOneWidget);
  expect(find.descendant(of: g.first, matching: findVisibleText(gross)), findsOneWidget, reason: '세전 $gross');
  expect(find.descendant(of: r.first, matching: findVisibleText(net)), findsOneWidget, reason: '실수령 $net');
}

/// 두 줄 위젯 안 문단 — 넘침 0 · 피할 수 있는 낱말 안 줄바꿈 0.
void _expectNoAvoidableBreak(WidgetTester t) {
  final paras = t.renderObjectList<RenderParagraph>(find.descendant(
      of: find.byType(GrossNetTotal), matching: find.byType(RichText)));
  expect(paras, isNotEmpty);
  final bad = <String>[];
  for (final rp in paras) {
    bad.addAll(wordBreaks(rp).where((b) => !b.forced).map((b) => b.toString()));
  }
  expect(bad, isEmpty, reason: '낱말 안 줄바꿈');
}

List<String> _exceptions(WidgetTester t) {
  final out = <String>[];
  Object? e;
  while ((e = t.takeException()) != null) {
    out.add(e.toString().split('\n').first);
  }
  return out;
}

// ── 통계 대역 ──────────────────────────────────────────────────────
final _yearPay = SettledPaySum.of([
  _att('a', wd: _wd(1000000, 900000)),
  _att('b', ws: 'transferred', wd: _wd(500000, 450000)),
]);

AnnualStatsData _annual({AttendanceStatsState st = AttendanceStatsState.available}) => AnnualStatsData(
      year: 2026, totalWage: _yearPay.netKnown, totalWorkCount: 2, totalWorkerCount: 1,
      prevYearTotalWage: 0, prevYearTotalWorkCount: 0, attendanceRecordCount: 2, attendanceRate: 100,
      prevYearAttendanceRate: 0, rehireRate: 0, avgRating: 0, noShowCount: 0, noShowRate: 0, prevYearNoShowRate: 0,
      wageByWorkType: const {}, monthlyTrends: const [], exceptions: const [], exceptionMonth: 0,
      attendanceStatsState: st, prevAttendanceStatsState: st, paySum: _yearPay,
    );

MonthDetailData _month() => MonthDetailData(
      year: 2026, month: 9, presentCount: 2, lateCount: 0, absentCount: 0, totalWage: _yearPay.netKnown,
      settledCount: 2, workers: const [], avgRating: 0, rehireCount: 0, noRehireCount: 0, posTagFreq: const {},
      impTagFreq: const {}, rawAttendance: const [], userInfoMap: const {}, paySum: _yearPay,
    );

class _Stats extends AdminStatsService {
  _Stats({this.annualError = false});
  final bool annualError;
  @override
  Future<List<BusinessOption>> getBusinessOptions(List<String> ids) async => const [BusinessOption(id: 'biz1', name: '강남 센터')];
  @override
  Future<AnnualStatsData> getAnnualStats({required List<String> businessIds, String? filterBusinessId, required int year}) async =>
      _annual(st: annualError ? AttendanceStatsState.unavailable : AttendanceStatsState.available);
  @override
  Future<MonthDetailData> getMonthDetail(
          {required List<String> businessIds, String? filterBusinessId, required int year, required int month}) async =>
      _month();
}

// ── 급여 현황 대역 ─────────────────────────────────────────────────
final int _y = DateTime.now().year;
final int _m = DateTime.now().month;
String get _ym => '$_y-${_m.toString().padLeft(2, '0')}';

PayrollOverviewReads _reads({bool withGross = true}) => PayrollOverviewReads(
      businesses: ({required bool isSubAdmin, required String? effectiveBusinessId, required List<String> managedIds}) async => [
        BusinessModel(id: 'biz1', name: '강남 센터', ownerId: 'admin1', businessNumber: '000-00-00000',
            address: '서울', category: '물류', subCategory: '창고', isApproved: true, createdAt: DateTime(2026, 1, 1)),
      ],
      payrollSummaries: ({required String businessId, required int year}) async => [
        {
          'id': 'biz1_$_ym', 'businessId': 'biz1', 'yearMonth': _ym, 'year': _y, 'month': _m,
          'totalPayout': 1350000, 'confirmedCount': 2, 'workerCount': 1, 'notTransferredCount': 1,
          if (withGross) 'totalGross': 1500000, if (withGross) 'grossMissingCount': 0,
          'updatedAt': DateTime.now().toIso8601String(),
        }
      ],
      adminAttendances: ({required String businessId, required String yearMonthGte, required String yearMonthLte}) async => (
        items: [
          {'id': 'r1', 'yearMonth': _ym, 'status': 'present', 'userId': 'u1', 'wageStatus': 'confirmed', 'finalWage': 900000},
          {'id': 'r2', 'yearMonth': _ym, 'status': 'present', 'userId': 'u1', 'wageStatus': 'transferred', 'finalWage': 450000},
        ],
        limitReached: false,
      ),
      workerSummaries: (summaryId) async => [
        (id: 'u1', data: {
          'name': '합성 근로자', 'totalPayout': 1350000, 'workDays': 2,
          if (withGross) 'totalGross': 1500000, if (withGross) 'grossMissingCount': 0,
        }),
      ],
      repairSummary: ({required String businessId, required String yearMonth}) async {},
      todayPaymentCount: (_) async => 0,
    );

// ── 근로자 급여 상세 대역(원천 map) ────────────────────────────────
Timestamp _kstMid(int d) => Timestamp.fromMillisecondsSinceEpoch(DateTime.utc(2026, 9, d).millisecondsSinceEpoch - 9 * 3600 * 1000);
Map<String, dynamic> _raw(String id, int d, String ws, int gross, int net) => {
      'id': id, 'userId': 'w1', 'applicationId': 'app_$id', 'businessId': 'b1', 'businessName': '[합성] 사업장',
      'workDate': _kstMid(d), 'workType': '분류', 'createdAt': Timestamp.fromDate(DateTime(2026, 9, 1)),
      'status': 'present', 'wageStatus': ws, 'finalWage': net,
      'wageDetail': {
        'wageType': 'hourly', 'workMinutes': 480, 'totalAmount': gross, 'netWage': net,
        'calculatedAt': Timestamp.fromDate(DateTime(2026, 9, 30)), 'confirmedAt': Timestamp.fromDate(DateTime(2026, 9, 30)),
      },
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    FirebasePlatform.instance = _FakeCore();
    await Firebase.initializeApp();
    await _loadFont();
  });
  tearDown(PayrollWorkerDetailScreenTestHooks.reset);

  group('H 공용 합(SettledPaySum)', () {
    test('H1 섞인 상태 — 확정·이체만 · 세전/실수령 각각 알려진 합과 누락', () {
      final s = SettledPaySum.of([
        _att('a', wd: _wd(100000, 90000)),
        _att('b', ws: 'transferred', wd: _wd(50000, 45000)),
        _att('c', finalWage: 30000), // 옛 finalWage-only — 실수령은 알고 세전은 모름
        _att('d', wd: _wd(0, 0, known: false), finalWage: 20000), // 세전 필드 원천 누락
        _att('e', ws: 'calculated', wd: _wd(80000, 70000)), // 마감 전 — 세지 않는다
        _att('f', ws: 'pending'),
        _att('g'), // 확정인데 금액 없음 — 둘 다 누락
      ]);
      expect(s.count, 5);
      expect((s.grossKnown, s.grossMissing), (150000, 3));
      expect((s.netKnown, s.netMissing), (90000 + 45000 + 30000 + 0, 1),
          reason: 'd 는 wageDetail 실수령(effectiveNetWage) 이 먼저');
      expect(s.grossNote, '세전 부분합 · 확인 필요 3건');
      expect(s.netNote, '실수령 부분합 · 확인 필요 1건');
      expect(s.grossText(FormatHelper.formatWage), '150,000원');
    });

    test('H2 0원 — 알려진 0 은 0원 · 노쇼/결근 0원 마감은 세전도 0 · 확정 0건은 -', () {
      final z = SettledPaySum.of([_att('z', wd: _wd(0, 0))]);
      expect((z.grossText(FormatHelper.formatWage), z.netText(FormatHelper.formatWage)), ('0원', '0원'));
      final ns = SettledPaySum.of([_att('n', status: AttendanceModel.statusNoShow, finalWage: 0)]);
      expect((ns.grossKnown, ns.grossMissing, ns.netKnown), (0, 0, 0));
      expect(ns.grossText(FormatHelper.formatWage), '0원');
      expect(SettledPaySum.of(const []).grossText(FormatHelper.formatWage), '-');
      expect(SettledPaySum.of([_att('p', ws: 'pending')]).netText(FormatHelper.formatWage), '-');
    });

    test('H3 모름 보존 — 전부 누락은 확인 필요(0원 아님) · 옛 서버 요약(세전 필드 없음)도 확인 필요', () {
      final all = SettledPaySum.of([_att('c', finalWage: 30000)]);
      expect(all.grossText(FormatHelper.formatWage), '확인 필요');
      expect(all.grossNote, isNull, reason: '전부 모르면 금액 칸이 이미 확인 필요');
      final old = PayrollSummaryModel.fromMap(
          {'totalPayout': 1350000, 'confirmedCount': 2, 'workerCount': 1}, 'x').pay;
      expect(old.grossText(FormatHelper.formatWage), '확인 필요');
      expect(old.netText(FormatHelper.formatWage), '1,350,000원');
      final fresh = PayrollSummaryModel.fromMap(
          {'totalPayout': 1350000, 'confirmedCount': 2, 'totalGross': 1500000, 'grossMissingCount': 1}, 'x').pay;
      expect((fresh.grossText(FormatHelper.formatWage), fresh.grossNote), ('1,500,000원', '세전 부분합 · 확인 필요 1건'));
      final w = PayrollWorkerSummary.fromMap('u', {'totalPayout': 100, 'workDays': 1});
      expect(w.pay.grossText(FormatHelper.formatWage), '확인 필요');
      expect(PayrollSummaryModel.empty(businessId: 'b', year: 2026, month: 1).pay.grossText(FormatHelper.formatWage), '-');
    });

    test('H4 settledGross — 확정 전 null · wageDetail 세전 · 노쇼 0 · 옛 기록 null', () {
      expect(_att('e', ws: 'calculated', wd: _wd(1, 1)).settledGross, isNull);
      expect(_att('a', wd: _wd(100000, 90000)).settledGross, 100000);
      expect(_att('n', status: AttendanceModel.statusAbsent, finalWage: 0).settledGross, 0);
      expect(_att('c', finalWage: 30000).settledGross, isNull);
    });
  });

  group('S 표면 — 세전·실수령 두 줄', () {
    testWidgets('S1 연간 통계 · 월 상세', (t) async {
      await _mount(t, AdminStatsScreen(businessIds: const ['biz1'], service: _Stats()));
      expect(findVisibleText('확정 급여'), findsOneWidget);
      _expectBoth(t, '150만', '135만');
      await _mount(t, AdminMonthDetailScreen(businessIds: const ['biz1'], filterBusinessId: 'biz1', year: 2026, month: 9,
          businesses: const [BusinessOption(id: 'biz1', name: '강남 센터')], service: _Stats()));
      _expectBoth(t, '1,500,000원', '1,350,000원');
      expect(_exceptions(t), isEmpty);
    });

    testWidgets('S2 연간 통계 읽기 실패 — 두 줄 모두 확인 불가', (t) async {
      await _mount(t, AdminStatsScreen(businessIds: const ['biz1'], service: _Stats(annualError: true)));
      _expectBoth(t, '확인 불가', '확인 불가');
    });

    testWidgets('S3 급여 현황 월 카드 · 월 화면 머리 · 사람 행', (t) async {
      await _mount(t, PayrollOverviewScreen(reads: _reads()));
      _expectBoth(t, '1,500,000원', '1,350,000원');
      await t.tap(findVisibleTextContaining('1명 · 2건').first);
      for (var i = 0; i < 15; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(findVisibleText('급여 합계'), findsOneWidget);
      _expectBoth(t, '1,500,000원', '1,350,000원', n: 2); // 머리 + 사람 행
      expect(_exceptions(t), isEmpty);
    });

    testWidgets('S4 옛 요약(세전 필드 없음) — 세전 확인 필요 · 0원 아님', (t) async {
      await _mount(t, PayrollOverviewScreen(reads: _reads(withGross: false)));
      _expectBoth(t, '확인 필요', '1,350,000원');
      expect(find.descendant(of: find.byKey(const ValueKey('gross-net-세전')), matching: findVisibleText('0원')), findsNothing);
    });

    testWidgets('S5 근로자 급여 상세 · 지급 현황 근무자 상세', (t) async {
      PayrollWorkerDetailScreenTestHooks.attendance = (_) async =>
          [_raw('a', 10, 'confirmed', 100000, 90000), _raw('b', 11, 'transferred', 50000, 45000)];
      await _mount(t, const PayrollWorkerDetailScreen(businessId: 'b1', workerId: 'w1', workerName: '합성', year: 2026, month: 9));
      expect(findVisibleText('급여 합계'), findsOneWidget);
      _expectBoth(t, '150,000원', '135,000원');
      final recs = [
        for (final m in [_raw('a', 10, 'confirmed', 100000, 90000), _raw('b', 11, 'transferred', 50000, 45000)])
          AttendanceModel.fromMap(m, m['id'] as String),
      ];
      await _mount(t, debugWorkerPayDetailScreen(workerName: '합성', records: recs, businessId: 'b1'));
      expect(findVisibleText('급여 합계 (중간정산 포함)'), findsOneWidget);
      _expectBoth(t, '150,000원', '135,000원');
      expect(_exceptions(t), isEmpty);
    });
  });

  group('N 320×640 · 글자 2.0', () {
    testWidgets('N1 연간 통계 · 월 상세', (t) async {
      await _mount(t, AdminStatsScreen(businessIds: const ['biz1'], service: _Stats()), size: _narrow, scale: _scale);
      expect(_exceptions(t), isEmpty);
      _expectBoth(t, '150만', '135만');
      _expectNoAvoidableBreak(t);
      await _mount(t, AdminMonthDetailScreen(businessIds: const ['biz1'], filterBusinessId: 'biz1', year: 2026, month: 9,
          businesses: const [BusinessOption(id: 'biz1', name: '강남 센터')], service: _Stats()), size: _narrow, scale: _scale);
      expect(_exceptions(t), isEmpty);
      _expectNoAvoidableBreak(t);
    });

    testWidgets('N2 급여 현황 월 카드', (t) async {
      await _mount(t, PayrollOverviewScreen(reads: _reads()), size: _narrow, scale: _scale);
      expect(_exceptions(t), isEmpty);
      // 640 높이·2.0 배율에서는 월 카드가 첫 화면 아래 — 내려서 본다.
      await t.scrollUntilVisible(find.byKey(const ValueKey('gross-net-실수령')), 120,
          scrollable: find.byType(Scrollable).first);
      await t.pump();
      expect(_exceptions(t), isEmpty);
      _expectBoth(t, '1,500,000원', '1,350,000원');
      _expectNoAvoidableBreak(t);
    });

    testWidgets('N3 근로자 급여 상세 · 지급 현황 근무자 상세', (t) async {
      PayrollWorkerDetailScreenTestHooks.attendance = (_) async =>
          [_raw('a', 10, 'confirmed', 1234567, 1100000), _raw('b', 11, 'transferred', 50000, 45000)];
      await _mount(t, const PayrollWorkerDetailScreen(businessId: 'b1', workerId: 'w1', workerName: '합성', year: 2026, month: 9),
          size: const Size(320, 1600), scale: _scale);
      expect(_exceptions(t), isEmpty);
      _expectNoAvoidableBreak(t);
      final recs = [AttendanceModel.fromMap(_raw('a', 10, 'confirmed', 1234567, 1100000), 'a')];
      await _mount(t, debugWorkerPayDetailScreen(workerName: '합성', records: recs, businessId: 'b1'),
          size: const Size(320, 1600), scale: _scale);
      expect(_exceptions(t), isEmpty);
      _expectNoAvoidableBreak(t);
    });
  });
}
