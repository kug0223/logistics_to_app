// ignore_for_file: depend_on_referenced_packages
// [P1 · 12-07 기기 점검4] 근무 탭 — 근무 종료 시각이 지나도 앱을 켜 둔 채로는 '근무 중'이 남았다
//   (02:30~03:00 근무 · 03:01–03:02 관측 · 당겨서 새로 고침·탭 재진입도 그대로 · 앱 재시작 뒤에만 '퇴근 미확인').
//
//   상태 판정(_WorkerEntry.attStatus)은 그릴 때마다 AppClock.now() 를 읽는다 — 틀린 것은 판정이 아니라
//   **다시 그릴 계기가 없었던 것**이다:
//     · 시간 경계(근무 시작·종료)에 깨어나는 타이머가 없었다.
//     · 화면에 RefreshIndicator 가 없어 당기기가 아무 일도 하지 않았다.
//     · 셸이 IndexedStack 이라 탭 재진입은 이 화면을 다시 그리지 않는다.
//
//   TB-1 시계만 경계를 넘기고 타이머가 돌 시간만큼 프레임을 진행 → '퇴근 미확인'.
//   TB-2 경계를 넘긴 뒤(타이머 전) 당겨서 새로 고침 → 다시 읽고 '퇴근 미확인'.
//   Firestore·Functions 는 메시지 채널 대역이다(서버·DEV 검증 아님).
import 'package:cloud_firestore_platform_interface/cloud_firestore_platform_interface.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ALfit/models/core/application_model.dart';
import 'package:ALfit/models/core/attendance_model.dart';
import 'package:ALfit/models/core/user_model.dart';
import 'package:ALfit/providers/user_provider.dart';
import 'package:ALfit/screens/business_admin/workforce_management/workforce_operational_view.dart';
import 'package:ALfit/services/firestore_service.dart';
import 'package:ALfit/theme/role_theme.dart';
import 'package:ALfit/time/time.dart';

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

const kBiz = 'biz-p1';
const kOwner = 'owner-p1';
const kWorker = 'worker-p1';

class _Owner extends UserProvider {
  @override
  UserModel? get currentUser => UserModel(uid: kOwner, username: 'owner', name: 'QA 사장', email: 'o@test.local',
      role: UserRole.BUSINESS_ADMIN, businessId: kBiz, managedBusinessIds: const [kBiz], createdAt: DateTime(2026, 1, 1));
  @override
  bool get isBusinessAdmin => true;
  @override
  bool get isSubAdmin => false;
  @override
  bool get isAdminMode => true;
  @override
  bool get permissionsLoaded => true;
}

Object? _wire(Object? v) {
  if (v is Timestamp) return {'_seconds': v.seconds, '_nanoseconds': v.nanoseconds};
  if (v is DateTime) {
    final ms = v.millisecondsSinceEpoch;
    return {'_seconds': ms ~/ 1000, '_nanoseconds': (ms % 1000) * 1000000};
  }
  if (v is Map) return v.map((k, x) => MapEntry(k, _wire(x)));
  if (v is List) return v.map(_wire).toList();
  return v;
}

void main() {
  const fnChannel = 'dev.flutter.pigeon.cloud_functions_platform_interface.CloudFunctionsHostApi.call';

  // 근무일 2026-12-07(KST) · 근무 02:30~03:00 · 02:31 출근 · 퇴근 기록 없음.
  final dayStart = DateTime.utc(2026, 12, 6, 15); // KST 12-07 00:00
  DateTime kst(int h, int m, [int s = 0]) => dayStart.add(Duration(hours: h, minutes: m, seconds: s));
  late DateTime clockNow;
  var dayReads = 0;

  final app = ApplicationModel(
    id: 'app-p1', toId: 'to-p1', slotId: 'slot-p1', workDetailId: 'wd-p1', uid: kWorker, applicantName: 'QA 근로자',
    businessId: kBiz, businessName: 'QA 물류센터', toTitle: 'QA 분류 공고', status: AppStatus.confirmed,
    applicationType: AppType.shortTerm, selectedWorkType: '분류', startTime: '02:30', endTime: '03:00',
    wage: 12000, wageType: 'hourly', workDate: dayStart, appliedAt: dayStart.subtract(const Duration(days: 2)),
  );
  final att = AttendanceModel(
    id: 'app-p1_day', applicationId: app.id, userId: kWorker, businessId: kBiz, businessName: 'QA 물류센터',
    workDate: dayStart, workType: '분류', checkInAt: kst(2, 31),
    status: AttendanceModel.statusPresent, wageStatus: 'pending', createdAt: dayStart,
  );

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    clockNow = kst(2, 59);
    AppClock.sourceForTest(() => clockNow);
    dayReads = 0;
    FirestoreService().clearCache();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMessageHandler(fnChannel, (msg) async {
      const c = StandardMessageCodec();
      final args = (c.decodeMessage(msg) as List).first as Map;
      final name = args['functionName'] as String?;
      final p = Map<Object?, Object?>.from((args['parameters'] as Map?) ?? const {});
      ByteData? ok(Object? v) => c.encodeMessage(<Object?>[v]);
      switch (name) {
        case 'callableGetMyBusiness':
          return ok({
            'businesses': [
              {
                'id': kBiz, 'name': 'QA 물류센터', 'businessNumber': '000-00-00000', 'category': '물류',
                'subCategory': '분류', 'address': '서울시 QA구 1', 'ownerId': kOwner, 'isApproved': true,
                'createdAt': {'_seconds': DateTime(2026, 10, 1).millisecondsSinceEpoch ~/ 1000, '_nanoseconds': 0},
              }
            ]
          });
        case 'callableGetApplicationsByBiz':
          if (p.containsKey('workEndDateGteMs')) return ok({'applications': const <Object?>[], 'hasMore': false});
          return ok({
            'applications': [Map<String, Object?>.from(_wire(app.toMap()) as Map)..['id'] = app.id],
            'hasMore': false,
          });
        case 'callableGetAdminAttendances':
          dayReads++;
          return ok({
            'items': [Map<String, Object?>.from(_wire(att.toMap()) as Map)..['id'] = att.id],
            'limitReached': false,
          });
        case 'callableGetUsersBatch':
          return ok({
            'users': {kWorker: {'name': 'QA 근로자', 'role': 'USER', 'username': 'worker', 'email': 'w@test.local'}},
          });
        default:
          // 읽기 묶음(callableGetReadBundle) 등 — 실패하면 화면은 원래 개별 호출로 간다.
          return c.encodeMessage(<Object?>['unavailable', 'p1-test', <String, Object?>{'code': 'unavailable'}]);
      }
    });
  });
  tearDown(AppClock.resetForTest);
  setUpAll(() async {
    FirebasePlatform.instance = _FakeCore();
    await Firebase.initializeApp();
  });

  Future<void> pumpView(WidgetTester t) async {
    t.view.physicalSize = const Size(360, 780);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    await t.pumpWidget(MultiProvider(
      providers: [ChangeNotifierProvider<UserProvider>(create: (_) => _Owner())],
      child: MaterialApp(
        theme: RoleTheme.businessAdminTheme,
        home: const Scaffold(body: WorkforceOperationalView()),
      ),
    ));
    for (var i = 0; i < 20; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }
  }

  testWidgets('TB-1 화면을 켜 둔 채 근무 종료(03:00)를 지나면 다시 그려 퇴근 미확인', (t) async {
    await pumpView(t);
    expect(find.text('근무 중'), findsOneWidget, reason: '02:59 — 종료 전');
    expect(find.text('퇴근 미확인'), findsNothing);
    final readsBefore = dayReads;

    // 03:00:02 — 시계는 경계를 넘었다. 타이머가 깨어날 시간만큼 프레임을 진행한다(서버 다시 읽기 없음).
    clockNow = kst(3, 0, 2);
    await t.pump(const Duration(seconds: 62));
    await t.pump();
    expect(find.text('퇴근 미확인'), findsOneWidget, reason: '종료 경계에서 다시 그려야 한다');
    expect(find.text('근무 중'), findsNothing);
    expect(dayReads, readsBefore, reason: '경계 재그림은 서버를 다시 읽지 않는다');

    await t.pumpWidget(const SizedBox()); // dispose — 남은 타이머 0
  });

  testWidgets('TB-2 경계를 지난 뒤 당겨서 새로 고침 → 다시 읽고 퇴근 미확인', (t) async {
    await pumpView(t);
    expect(find.text('근무 중'), findsOneWidget);
    final readsBefore = dayReads;

    // 02:59 에 그렸고, 시계만 03:00:30 으로 — 경계 타이머(03:00:01)가 아직 안 돈 프레임 시점.
    clockNow = kst(3, 0, 30);
    await t.fling(find.byType(CustomScrollView), const Offset(0, 400), 1500);
    for (var i = 0; i < 30; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }
    expect(dayReads, greaterThan(readsBefore), reason: '당기기가 그 날 명단·근태를 다시 읽어야 한다');
    expect(find.text('퇴근 미확인'), findsOneWidget);
    expect(find.text('근무 중'), findsNothing);

    await t.pumpWidget(const SizedBox());
  });
}
