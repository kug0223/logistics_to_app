// [W1·W2 12-07] 급여 화면 — 달을 걸치는 주급 주차 · 지급 예정일 표시.
//
//   W1 주차는 월~일 전체(월요일이 속한 달)인데 데이터를 달력 월로만 읽어, 달을 걸치는 주차에서
//      다음 달 근무가 빠졌다(주 칩·주간 명세서·주차 내보내기). 이제 주급 보기·주간 명세서는
//      '그 달 첫 주 월요일 ~ 마지막 주 일요일'을 읽고, 월 보기·월 합계는 달력 월 그대로다.
//   W2 묶음 키('YYYY-MM-DD')를 기기 local 자정으로 파싱해 오늘 키(UTC)와 비교했다 — KST 기기에서
//      지급일 당일이 '초과', D-n 이 하루 어긋났고 '오늘 지급'은 나올 수 없었다.
//
//   화면은 실제 위젯이고 callable 채널만 가짜 서버(startMs/endMs·wageStatus 로 거른다)로 바꾼다.
import 'package:cloud_firestore/cloud_firestore.dart' show Timestamp;
import 'package:firebase_core/firebase_core.dart';
// ignore: depend_on_referenced_packages
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:provider/provider.dart';

import 'package:ALfit/models/core/user_model.dart';
import 'package:ALfit/providers/notification_provider.dart';
import 'package:ALfit/providers/user_provider.dart';
import 'package:ALfit/screens/business_admin/payroll/payroll_payment_dashboard_screen.dart';
import 'package:ALfit/screens/business_admin/payroll/payroll_worker_detail_screen.dart';
import 'package:ALfit/time/app_clock.dart';
import 'package:ALfit/time/kst.dart';

import 'support/visible_text.dart';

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

const _biz = 'biz1';

class _WageAdmin extends UserProvider {
  @override
  UserModel? get currentUser => UserModel(
      uid: 'admin1', username: 'admin1', name: '김관리', email: 'admin1@alfit.local',
      role: UserRole.BUSINESS_ADMIN, managedBusinessIds: const [_biz]);
  @override
  bool get isBusinessAdmin => true;
  @override
  bool get isSubAdmin => false;
  @override
  String? get effectiveBusinessId => null;
}

const _ch = 'dev.flutter.pigeon.cloud_functions_platform_interface.CloudFunctionsHostApi.call';
int _ms(int y, int m, int d) => Kst.midnightOf(y, m, d).millisecondsSinceEpoch;
Map<String, Object?> _ts(int ms) => {'_seconds': ms ~/ 1000, '_nanoseconds': 0};

/// 근태 한 건(wire). 근무일·지급 예정일 = KST 자정 instant.
Map<String, Object?> _row(String id, String uid, (int, int, int) work, (int, int, int) due,
        {String sched = 'weekly', String ws = 'confirmed', int net = 100000}) =>
    {
      'id': id, 'userId': uid, 'businessId': _biz, 'businessName': '합성 사업장',
      'applicationId': 'app_$id',
      'workDate': _ts(_ms(work.$1, work.$2, work.$3)), 'workType': '분류', 'status': 'present',
      'wageStatus': ws, 'adminConfirmed': true, 'createdAt': _ts(_ms(work.$1, work.$2, work.$3)),
      'paymentDueDate': _ts(_ms(due.$1, due.$2, due.$3)),
      'wageDetail': {'totalAmount': net, 'netWage': net, 'wageType': 'daily', 'payScheduleType': sched},
      'wageAccountSourceBankAccountVersion': 1, 'wageAccountSourceBankbookDocumentVersion': 1,
    };

const _names = {'u1': '주급새해', 'u2': '월급새해', 'u3': '주급월초', 'u4': '주급연말', 't0': '오늘지급자', 't2': '모레지급자', 'ty': '어제지급자'};

class _Srv {
  _Srv(this.rows);
  final List<Map<String, Object?>> rows;
  final attendanceCalls = <Map<Object?, Object?>>[];

  Future<ByteData?> handle(ByteData? data) async {
    final args = (const StandardMessageCodec().decodeMessage(data) as List).first as Map;
    final fn = args['functionName'] as String;
    final p = Map<Object?, Object?>.from(args['parameters'] as Map? ?? const {});
    Object? body;
    switch (fn) {
      case 'callableGetAdminAttendances':
        attendanceCalls.add(p);
        final s = p['startMs'] as int?, e = p['endMs'] as int?;
        final ws = p['wageStatus'] as String?;
        int wd(Map<String, Object?> r) => ((r['workDate'] as Map)['_seconds'] as int) * 1000;
        body = {
          'items': [
            for (final r in rows)
              if ((s == null || wd(r) >= s) && (e == null || wd(r) < e) && (ws == null || r['wageStatus'] == ws)) r
          ],
          'limitReached': false,
        };
      case 'callableGetUsersBatch':
        body = {
          'users': {
            for (final u in (p['uids'] as List).cast<String>())
              u: {'name': _names[u] ?? u, 'username': u, 'role': 'USER'},
          }
        };
      case 'callableGetPayrollReadinessBatch':
        body = {
          'readiness': {
            for (final u in (p['workerUids'] as List).cast<String>())
              u: {'ready': true, 'state': 'READY_AUTO', 'actor': 'NONE', 'accountVersion': 1, 'bankbookVersion': 1}
          },
          'failed': <String>[],
        };
      default:
        body = {'requests': <Object?>[], 'items': <Object?>[]};
    }
    return const StandardMessageCodec().encodeMessage(<Object?>[body]);
  }
}

Future<void> _settle(WidgetTester t, [int frames = 30]) async {
  for (var i = 0; i < frames; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

Future<_Srv> _mountDashboard(WidgetTester t, List<Map<String, Object?>> rows, int year, int month) async {
  t.view.physicalSize = const Size(1080, 4000);
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.reset);
  final s = _Srv(rows);
  t.binding.defaultBinaryMessenger.setMockMessageHandler(_ch, s.handle);
  addTearDown(() => t.binding.defaultBinaryMessenger.setMockMessageHandler(_ch, null));
  await t.pumpWidget(MultiProvider(
    providers: [
      ChangeNotifierProvider<UserProvider>(create: (_) => _WageAdmin()),
      ChangeNotifierProvider<NotificationProvider>(create: (_) => NotificationProvider()),
    ],
    child: MaterialApp(
      home: PayrollPaymentDashboardScreen(
          businessId: _biz, businessName: '합성 사업장', year: year, month: month, initialTab: 1),
    ),
  ));
  await _settle(t);
  return s;
}

Future<void> _tapText(WidgetTester t, String text) async {
  final f = findVisibleTextContaining(text);
  expect(f, findsWidgets, reason: '`$text` 없음');
  await t.ensureVisible(f.first);
  await t.tap(f.first);
  await _settle(t, 10);
}

bool _shown(String name) => findVisibleText(name).evaluate().isNotEmpty;

/// W1 공통 기록 — 12월을 걸치는 두 주차.
List<Map<String, Object?>> _w1Rows() => [
      // 주급 · 2027-01-01~03 만 (12월 4주차 = 12/28~1/3)
      for (final d in [1, 2, 3]) _row('u1_$d', 'u1', (2027, 1, d), (2027, 1, 5)),
      // 월급 · 2027-01-02 만 — 12월 월 보기에 섞이면 안 된다
      _row('u2_1', 'u2', (2027, 1, 2), (2027, 2, 10), sched: 'monthly'),
      // 주급 · 2026-12-03 (11월 5주차 = 11/30~12/6)
      _row('u3_1', 'u3', (2026, 12, 3), (2026, 12, 8)),
      // 주급 · 2026-12-28 (12월 4주차)
      _row('u4_1', 'u4', (2026, 12, 28), (2027, 1, 5)),
    ];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    FirebasePlatform.instance = _FakeCore();
    await Firebase.initializeApp();
  });
  tearDown(() {
    AppClock.resetForTest();
    PayrollWorkerDetailScreenTestHooks.reset();
  });

  group('W1 지급 현황 — 주급 보기는 주차 구간, 월 보기는 달력 월', () {
    testWidgets('W1-D1 12월: 조회 = 12/1 ~ 1/4(반열린) · 전체 보기에 다음 달 없음 · 4주차에 1/1~1/3', (t) async {
      AppClock.fixForTest(Kst.midnightOf(2026, 12, 7).add(const Duration(hours: 10)));
      final s = await _mountDashboard(t, _w1Rows(), 2026, 12);

      // 서비스가 넓힌 구간으로 묻는다 — confirmed·transferred 두 번, 같은 구간.
      final month = s.attendanceCalls.where((c) => c['userId'] == null).toList();
      expect(month.length, greaterThanOrEqualTo(2));
      for (final c in month) {
        expect(c['startMs'], _ms(2026, 12, 1));
        expect(c['endMs'], _ms(2027, 1, 4));
      }
      expect(month.map((c) => c['wageStatus']).toSet(), {'confirmed', 'transferred'});

      // 전체(달력 월) — 1월 근무만 있는 두 사람은 없다. 12/3·12/28 은 12월이다.
      expect(_shown('주급새해'), isFalse, reason: '1/1~1/3 이 12월 월 보기에 섞였다');
      expect(_shown('월급새해'), isFalse, reason: '1/2 월급이 12월 월 보기에 섞였다');
      expect(_shown('주급월초'), isTrue);
      expect(_shown('주급연말'), isTrue);

      // 주급 보기(주차 구간 12/7~1/3) — 12/3 은 11월 5주차 소속이라 없다, 1/1~1/3 은 있다.
      await _tapText(t, '주 지급');
      expect(_shown('주급월초'), isFalse, reason: '12/3 은 11월 5주차');
      expect(_shown('주급새해'), isTrue, reason: '12월 4주차(12/28~1/3)의 1월 근무가 빠졌다');
      expect(_shown('월급새해'), isFalse);

      // 4주차 칩 — 12/28~1/3: 12/28 + 1/1~1/3(3건).
      await _tapText(t, '4주 (28~1/3)');
      expect(_shown('주급새해'), isTrue);
      expect(_shown('주급연말'), isTrue);
      expect(findVisibleText('3건'), findsOneWidget, reason: '1/1~1/3 세 건이 한 카드');
      // 다른 탭으로 돌아가 월 보기(전체)를 다시 보면 1월은 다시 없다.
      await _tapText(t, '전체');
      expect(_shown('주급새해'), isFalse);
    });

    testWidgets('W1-D2 11월: 5주차(30~12/6)에 12/3 근무가 들어간다', (t) async {
      AppClock.fixForTest(Kst.midnightOf(2026, 12, 7).add(const Duration(hours: 10)));
      final s = await _mountDashboard(t, _w1Rows(), 2026, 11);
      for (final c in s.attendanceCalls.where((c) => c['userId'] == null)) {
        expect(c['startMs'], _ms(2026, 11, 1));
        expect(c['endMs'], _ms(2026, 12, 7));
      }
      // 11월 월 보기에는 12월 날짜가 없다.
      expect(_shown('주급월초'), isFalse);
      await _tapText(t, '주 지급');
      await _tapText(t, '5주 (30~12/6)');
      expect(_shown('주급월초'), isTrue, reason: '12/1~12/6 근무가 11월 5주차에서 빠졌다');
    });
  });

  group('W1 근무자 상세 · 주간 명세서', () {
    List<Map<String, dynamic>> detailRows() => [
          for (final r in [
            _row('a10', 'w1', (2026, 11, 10), (2026, 11, 17)),
            _row('a30', 'w1', (2026, 11, 30), (2026, 12, 8)),
            for (var d = 1; d <= 6; d++) _row('b$d', 'w1', (2026, 12, d), (2026, 12, 8)),
            _row('b7', 'w1', (2026, 12, 7), (2026, 12, 15)),
          ])
            {
              ...r,
              // 이 화면 경로는 Timestamp 로 받는다(callable hydrate 를 거치지 않는 시험 손잡이).
              'workDate': Timestamp.fromMillisecondsSinceEpoch(((r['workDate'] as Map)['_seconds'] as int) * 1000),
              'createdAt': Timestamp.fromMillisecondsSinceEpoch(((r['createdAt'] as Map)['_seconds'] as int) * 1000),
              'paymentDueDate': Timestamp.fromMillisecondsSinceEpoch(((r['paymentDueDate'] as Map)['_seconds'] as int) * 1000),
            }
        ];

    Future<List<Map<String, dynamic>>> mount(WidgetTester t, int year, int month) async {
      final calls = <Map<String, dynamic>>[];
      final rows = detailRows();
      PayrollWorkerDetailScreenTestHooks.attendance = (p) async {
        calls.add(p);
        final s = p['startMs'] as int, e = p['endMs'] as int;
        return [
          for (final r in rows)
            if ((r['workDate'] as Timestamp).millisecondsSinceEpoch >= s &&
                (r['workDate'] as Timestamp).millisecondsSinceEpoch < e)
              r
        ];
      };
      PayrollWorkerDetailScreenTestHooks.personNo = (b, w) async => 'P-1';
      t.view.physicalSize = const Size(392, 1600);
      t.view.devicePixelRatio = 1.0;
      addTearDown(t.view.reset);
      await t.pumpWidget(ChangeNotifierProvider<NotificationProvider>(
        create: (_) => NotificationProvider(),
        child: MaterialApp(
          home: PayrollWorkerDetailScreen(
              businessId: _biz, workerId: 'w1', workerName: '합성 주급', year: year, month: month),
        ),
      ));
      await _settle(t, 10);
      return calls;
    }

    testWidgets('W1-P1 11월: 조회 11/1~12/7 · 목록은 11월 2건 · 5주차 명세 7일', (t) async {
      final calls = await mount(t, 2026, 11);
      expect(calls.single['startMs'], _ms(2026, 11, 1));
      expect(calls.single['endMs'], _ms(2026, 12, 7));
      // 월 합계·목록 = 달력 11월(11/10·11/30) — 12월 날짜가 섞이지 않는다.
      expect(findVisibleText('2건'), findsOneWidget);
      await _tapText(t, '명세서');
      await _tapText(t, '주간');
      // 5주차(11/30~12/6) = 11/30 + 12/1~12/6 = 7일. 예전: 1일(11/30만).
      expect(findVisibleText('7일'), findsOneWidget, reason: '12/1~12/6 이 11월 5주차 명세서에서 빠졌다');
    });

    testWidgets('W1-P2 12월: 4주차(12/28~1/3)에 1월 근무가 들어간다 · 12/1~6 은 12월 주차에 없다', (t) async {
      final rows = [
        _row('c28', 'w1', (2026, 12, 28), (2027, 1, 5)),
        for (var d = 1; d <= 3; d++) _row('j$d', 'w1', (2027, 1, d), (2027, 1, 5)),
        for (var d = 1; d <= 6; d++) _row('b$d', 'w1', (2026, 12, d), (2026, 12, 8)),
      ];
      final ts = [
        for (final r in rows)
          {
            ...r,
            'workDate': Timestamp.fromMillisecondsSinceEpoch(((r['workDate'] as Map)['_seconds'] as int) * 1000),
            'createdAt': Timestamp.fromMillisecondsSinceEpoch(((r['createdAt'] as Map)['_seconds'] as int) * 1000),
            'paymentDueDate': Timestamp.fromMillisecondsSinceEpoch(((r['paymentDueDate'] as Map)['_seconds'] as int) * 1000),
          }
      ];
      final calls = <Map<String, dynamic>>[];
      PayrollWorkerDetailScreenTestHooks.attendance = (p) async {
        calls.add(p);
        final s = p['startMs'] as int, e = p['endMs'] as int;
        return [
          for (final r in ts)
            if ((r['workDate'] as Timestamp).millisecondsSinceEpoch >= s &&
                (r['workDate'] as Timestamp).millisecondsSinceEpoch < e)
              r
        ];
      };
      PayrollWorkerDetailScreenTestHooks.personNo = (b, w) async => 'P-1';
      t.view.physicalSize = const Size(392, 1600);
      t.view.devicePixelRatio = 1.0;
      addTearDown(t.view.reset);
      await t.pumpWidget(ChangeNotifierProvider<NotificationProvider>(
        create: (_) => NotificationProvider(),
        child: const MaterialApp(
          home: PayrollWorkerDetailScreen(
              businessId: _biz, workerId: 'w1', workerName: '합성 주급', year: 2026, month: 12),
        ),
      ));
      await _settle(t, 10);
      expect(calls.single['startMs'], _ms(2026, 12, 1));
      expect(calls.single['endMs'], _ms(2027, 1, 4));
      // 목록·월 합계 = 달력 12월 7건(12/1~6 + 12/28) — 1월은 없다.
      expect(findVisibleText('7건'), findsOneWidget);
      await _tapText(t, '명세서');
      await _tapText(t, '주간');
      // 1·2·3주차 = 없음, 4주차 = 12/28 + 1/1~1/3 = 4일. 12/1~6 은 어느 주차에도 없다.
      expect(findVisibleText('4일'), findsOneWidget, reason: '1/1~1/3 이 12월 4주차 명세서에서 빠졌다');
      expect(findVisibleText('없음'), findsNWidgets(3));
    });
  });

  group('W2 이체현황 — 지급 예정일 오늘·D-n·초과는 KST 달력일로', () {
    test('W2-U1 묶음 키 → 근무일 키(UTC 축)', () {
      final d = dueDateFromGroupKey('uid1::2026-12-07')!;
      expect(d.isUtc, isTrue);
      expect(d, DateTime.utc(2026, 12, 7));
      expect(d == Kst.today(now: Kst.midnightOf(2026, 12, 7).add(const Duration(hours: 23))), isTrue);
      expect(dueDateFromGroupKey('uid1::no_date'), isNull);
      expect(dueDateFromGroupKey('uid1::2026-13-01'), isNull);
    });

    testWidgets('W2-D1 오늘 = 예정일 → 오늘 지급(초과 아님) · +2일 → D-2 · 어제 → 초과', (t) async {
      // KST 2026-12-07 10:00
      AppClock.fixForTest(Kst.midnightOf(2026, 12, 7).add(const Duration(hours: 10)));
      await _mountDashboard(t, [
        _row('t0', 't0', (2026, 12, 6), (2026, 12, 7), sched: 'next_day'),
        _row('t2', 't2', (2026, 12, 8), (2026, 12, 9), sched: 'next_day'),
        _row('ty', 'ty', (2026, 12, 5), (2026, 12, 6), sched: 'next_day'),
      ], 2026, 12);
      expect(findVisibleTextContaining('오늘 지급'), findsOneWidget, reason: '지급일 당일이 오늘로 보이지 않는다');
      expect(findVisibleTextContaining('12.07 초과'), findsNothing, reason: '지급일 당일이 초과로 보인다');
      expect(findVisibleTextContaining('D-2  12.09'), findsOneWidget, reason: 'D-n 이 하루 어긋났다');
      expect(findVisibleTextContaining('12.06 초과'), findsOneWidget);
    });
  });
}
