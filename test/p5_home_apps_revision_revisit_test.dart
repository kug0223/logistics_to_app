// [12-07 P5 · DEVICE5 판정 §3] 지원 뒤 홈으로 돌아오면 지원 의존 영역을 다시 읽는다 — 기존 지원 mutation 세대를 홈도 소비.
//   공용 감시(TabRevisitWatch · TickerMode 재노출) 그대로: 세대가 같으면 읽기 0 · 숨은 동안 읽기 0 · polling 없음.
//   셸(IndexedStack + TickerMode)을 TickerMode 하나로 흉내낸다. 서버 쓰기 없음.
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
import 'package:ALfit/models/core/id_card_access_request_model.dart';
import 'package:ALfit/models/core/renewal_proposal_model.dart';
import 'package:ALfit/models/core/slot_model.dart';
import 'package:ALfit/models/core/to_model.dart';
import 'package:ALfit/models/core/user_model.dart';
import 'package:ALfit/models/core/user_region.dart';
import 'package:ALfit/providers/notification_provider.dart';
import 'package:ALfit/providers/user_provider.dart';
import 'package:ALfit/screens/user/user_home_reads.dart';
import 'package:ALfit/screens/user/user_home_screen.dart';
import 'package:ALfit/screens/user/user_tab_scope.dart';
import 'package:ALfit/services/payroll_correction_service.dart';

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

class _Worker extends UserProvider {
  @override
  UserModel? get currentUser => UserModel(
        uid: _kUid,
        username: _kUid,
        name: 'QA 지원자',
        email: '$_kUid@alfit.local',
        role: UserRole.USER,
        homeRegion: const UserRegion(province: '경기도', city: '평택시'),
        accountStatus: 'active',
        createdAt: DateTime(2026, 1, 1),
      );
}

final DateTime _clock = DateTime.utc(2026, 12, 7, 2, 0); // KST 11:00

class _Server {
  int generation = 0;
  int appReads = 0;
  UserHomeReads reads({bool withRevision = true}) => UserHomeReads(
        myContracts: (uid) async => const <EmploymentContractModel>[],
        myApplications: (uid) async {
          appReads++;
          return const <ApplicationModel>[];
        },
        myMonthlyAttendances: ({required String userId, required int year, required int month}) async =>
            const <AttendanceModel>[],
        publishedTOs: () async => const <TOModel>[],
        pendingIdCardRequests: (uid) async => const <IdCardAccessRequestModel>[],
        myRenewalProposals: () async => const <RenewalProposalModel>[],
        businessById: (id) async => null,
        slotsForTO: (toId) async => const <SlotModel>[],
        invalidatePublishedTOsCache: () {},
        documentCorrections: () async => DocumentCorrectionSurface.empty,
        applicationsRevision: withRevision ? (uid) => generation : null,
      );
}

final _visible = ValueNotifier<bool>(true);

Future<void> _pumpHome(WidgetTester t, UserHomeReads reads) async {
  t.view.physicalSize = const Size(390, 2400);
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.reset);
  _visible.value = true;
  await t.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<UserProvider>(create: (_) => _Worker()),
        ChangeNotifierProvider<NotificationProvider>(create: (_) => NotificationProvider()),
      ],
      child: MaterialApp(
        home: UserTabScope(
          switchToTab: (_) {},
          switchToTabWithDate: (_, __) {},
          pendingJobDate: null,
          clearPendingJobDate: () {},
          pendingScheduleMonth: null,
          clearPendingScheduleMonth: () {},
          switchToScheduleNow: () {},
          child: ValueListenableBuilder<bool>(
            valueListenable: _visible,
            builder: (_, v, child) => TickerMode(enabled: v, child: child!),
            child: UserHomeScreen(reads: reads, clock: () => _clock),
          ),
        ),
      ),
    ),
  );
  await t.pumpAndSettle(const Duration(seconds: 3));
}

Future<void> _setVisible(WidgetTester t, bool v) async {
  _visible.value = v;
  await t.pumpAndSettle(const Duration(seconds: 3));
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({'tour_completed_user_home': true}));
  setUpAll(() async {
    initializeDateFormatting('ko');
    FirebasePlatform.instance = _FakeCore();
    await Firebase.initializeApp();
  });

  testWidgets('P5-1 다른 탭에서 지원(세대 증가) 뒤 홈이 다시 보이면 1회 다시 읽는다', (t) async {
    final s = _Server();
    await _pumpHome(t, s.reads());
    expect(s.appReads, 1, reason: '첫 진입 1회');

    await _setVisible(t, false);
    s.generation++; // 일자리 탭에서 지원 성공 → invalidateMyApplicationsCache
    await t.pumpAndSettle(const Duration(seconds: 3));
    expect(s.appReads, 1, reason: '숨은 동안 읽기 0');

    await _setVisible(t, true);
    expect(s.appReads, 2, reason: '재노출 + 세대 변경 → 다시 읽기 1회');
  });

  testWidgets('P5-2 세대가 같으면 재노출해도 읽기 0(매 탭 진입 전체 재조회 금지)', (t) async {
    final s = _Server();
    await _pumpHome(t, s.reads());
    for (var i = 0; i < 3; i++) {
      await _setVisible(t, false);
      await _setVisible(t, true);
    }
    expect(s.appReads, 1);
  });

  testWidgets('P5-3 세대 한 번 소비 뒤 다시 같으면 더 읽지 않는다', (t) async {
    final s = _Server();
    await _pumpHome(t, s.reads());
    await _setVisible(t, false);
    s.generation++;
    await _setVisible(t, true);
    expect(s.appReads, 2);
    await _setVisible(t, false);
    await _setVisible(t, true);
    expect(s.appReads, 2);
  });

  testWidgets('P5-4 세대 신호가 없는 구성(시험 대역 null)은 예전 동작 그대로', (t) async {
    final s = _Server();
    await _pumpHome(t, s.reads(withRevision: false));
    await _setVisible(t, false);
    s.generation++;
    await _setVisible(t, true);
    expect(s.appReads, 1);
  });

  test('P5-5 운영 구성은 기존 지원 mutation 세대를 그대로 넘긴다', () {
    final src = File('lib/screens/user/user_home_reads.dart').readAsStringSync();
    expect(src.contains('applicationsRevision: svc.myApplicationsGenerationOf'), isTrue);
  });
}
