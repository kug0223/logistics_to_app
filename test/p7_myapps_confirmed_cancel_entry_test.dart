// ignore_for_file: depend_on_referenced_packages
// [12-07 P7 · DEVICE5 판정 §3] 앞날 확정 근무의 본인 취소 진입 — 내 지원 확정 카드에서 기존 확정 취소 확인창에 닿는다.
//   새 정책·새 callable 0: 확인창 = ConfirmCancelDialog(일자리 상세 ApplyWorkDialog 와 같은 것) ·
//   서버 호출 = cancelConfirmedApplicationWithResult(callableCancelConfirmedApplication). 서버 쓰기는 시험하지 않는다.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ALfit/models/core/application_model.dart';
import 'package:ALfit/models/core/attendance_model.dart';
import 'package:ALfit/models/core/employment_contract_model.dart';
import 'package:ALfit/models/core/to_model.dart';
import 'package:ALfit/models/core/user_model.dart';
import 'package:ALfit/models/core/user_region.dart';
import 'package:ALfit/providers/notification_provider.dart';
import 'package:ALfit/providers/user_provider.dart';
import 'package:ALfit/screens/user/my_applications_reads.dart';
import 'package:ALfit/screens/user/my_applications_screen.dart';
import 'package:ALfit/services/tax_identity_service.dart';
import 'package:ALfit/utils/format_helper.dart';
import 'package:ALfit/widgets/dialogs/apply/confirm_cancel_dialog.dart';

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

const _kUid = 'u1';

class _P extends UserProvider {
  @override
  UserModel? get currentUser => UserModel(
        uid: _kUid,
        username: _kUid,
        name: 'QA 지원자',
        email: '$_kUid@alfit.local',
        role: UserRole.USER,
        homeRegion: const UserRegion(province: '경기도', city: '평택시'),
        accountStatus: 'active',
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
}

final DateTime _clock = DateTime.utc(2026, 12, 7, 3, 0); // KST 12:00
DateTime _day(int d) => FormatHelper.toKstDate(_clock).add(Duration(days: d));

ApplicationModel _app(String id, String status, DateTime workDate, {String? type}) => ApplicationModel(
      id: id,
      toId: 'to1',
      uid: _kUid,
      businessId: 'biz1',
      businessName: 'QA 사업장',
      toTitle: 'QA 공고',
      status: status,
      selectedWorkType: 'QA 분류',
      startTime: '10:00',
      endTime: '11:00',
      wage: 12000,
      workDate: workDate,
      appliedAt: _day(-5),
      applicationType: type,
    );

TOModel _to() => TOModel(
      id: 'to1',
      businessId: 'biz1',
      businessName: 'QA 사업장',
      type: 'flex',
      title: 'QA 공고',
      creatorUID: 'admin1',
      status: TOStatus.active,
      deadlineType: 'NONE',
      hoursBeforeStart: 0,
      workDetails: const [],
      totalRequired: 3,
      totalConfirmed: 0,
      totalPending: 0,
      isPublished: true,
      publishMode: 'immediate',
      createdAt: _day(-10),
      statusUpdatedAt: _day(-10),
    );

MyApplicationsReads _reads(List<ApplicationModel> apps) => MyApplicationsReads(
      myApplicationsPaged: ({required String uid, required int pageSize, String? startAfterDocId}) async =>
          {'items': apps, 'lastDocId': null, 'hasMore': false},
      toOrFailure: (id) async => (to: _to(), failed: false),
      contractsByWorker: (uid) async => const <EmploymentContractModel>[],
      autoExpirePending: (uid) async {},
      monthlyAttendances: ({required String userId, required int year, required int month}) async =>
          const <AttendanceModel>[],
      reviewById: (key) async => null,
      taxStatus: () async => const TaxIdentityStatus.unknown(),
    );

Future<void> _pump(WidgetTester t, List<ApplicationModel> apps) async {
  t.view.physicalSize = const Size(390, 2400);
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<UserProvider>(create: (_) => _P()),
        ChangeNotifierProvider<NotificationProvider>(create: (_) => NotificationProvider()),
      ],
      child: MaterialApp(home: MyApplicationsScreen(reads: _reads(apps), clock: () => _clock)),
    ),
  );
  for (var i = 0; i < 25; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

Finder _cancelBtn() => find.text('확정 취소');

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  setUpAll(() async {
    initializeDateFormatting('ko');
    FirebasePlatform.instance = _FakeCore();
    await Firebase.initializeApp();
  });

  testWidgets('P7-1 앞날 단기 확정 근무 → 확정 취소 진입 → 기존 확인창 · 돌아가기면 아무것도 바꾸지 않는다', (t) async {
    await _pump(t, [_app('a1', AppStatus.confirmed, _day(2), type: AppType.shortTerm)]);
    expect(find.textContaining('출근 예정이에요'), findsOneWidget, reason: '맥락 문장은 그대로');
    expect(_cancelBtn(), findsOneWidget);

    await t.tap(_cancelBtn());
    for (var i = 0; i < 5; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(ConfirmCancelDialog), findsOneWidget, reason: '기존 확정 취소 확인창(ApplyWorkDialog 와 같은 것)');

    await t.tap(find.text('돌아가기'));
    for (var i = 0; i < 5; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(ConfirmCancelDialog), findsNothing);
    expect(_cancelBtn(), findsOneWidget, reason: '돌아가면 진행 중 표시 없이 원래대로');
    expect(find.text('취소 중'), findsNothing);
  });

  testWidgets('P7-2 장기 확정 근무에는 열지 않는다(퇴사 절차)', (t) async {
    await _pump(t, [_app('a1', AppStatus.confirmed, _day(2), type: AppType.longTerm)]);
    expect(_cancelBtn(), findsNothing);
  });

  testWidgets('P7-3 대기 중 지원은 기존 "취소" 그대로 · 확정 취소 없음', (t) async {
    await _pump(t, [_app('a1', AppStatus.pending, _day(2), type: AppType.shortTerm)]);
    expect(find.text('취소'), findsOneWidget);
    expect(_cancelBtn(), findsNothing);
  });

  test('P7-4 소스 가드 — 기존 확인창·기존 서버 호출만 쓴다(새 callable 0)', () {
    final src = File('lib/screens/user/my_applications_screen_actions.dart').readAsStringSync();
    final i = src.indexOf('Future<void> _cancelConfirmedApplication(');
    expect(i, greaterThan(0));
    final body = src.substring(i, src.indexOf('Future<void> _openContractSign(', i));
    expect(body.contains('ConfirmCancelDialog.show('), isTrue);
    expect(body.contains('_firestoreService.cancelConfirmedApplicationWithResult(app.id)'), isTrue);
    expect(body.contains('httpsCallable'), isFalse);
    expect(body.contains('applyNoShowPenalty'), isFalse, reason: '벌점은 서버 판정 — 앱이 보내지 않는다');
  });
}
