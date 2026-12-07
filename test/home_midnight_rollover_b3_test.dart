// [B3 · 12-07] 근로자 홈 — 켜 둔 채 KST 자정을 넘기면 '오늘' 카드와 7일 띠가 새 날로 넘어간다(앱 재시작 · 새로고침 없이).
//
//   예전: `_stripStart` 는 initState 1회 · Hero 캐시는 앱 복귀(30초 쿨다운)·FCM·당겨 새로고침 때만 다시 계산 —
//         자정을 지나도 띠가 어제부터 보이고, 오늘 근무 카드가 뜨지 않았다(개념 지도 C3 · user_home_screen.dart:573).
//   지금: 공용 BoundaryTicker 가 다음 KST 자정 +1초에 깨어나 띠(오늘부터였으면)와 Hero 를 새 오늘로 넘긴다. 서버 다시 읽기 0.
//   H-MID-1 자정 넘김 · H-MID-2 근무 시작 경계(출근까지 → 출근 기록이 없어요) · H-MID-3 읽기 횟수 그대로.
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
import 'support/checkin_contract_fixture.dart';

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

/// KST 벽시계 → 절대 시각.
DateTime _kst(int y, int m, int d, int h, [int mi = 0, int s = 0]) =>
    DateTime.utc(y, m, d, h, mi, s).subtract(const Duration(hours: 9));

ApplicationModel _app(DateTime workDay, String start, String end) => ApplicationModel(
      id: 'app-1',
      uid: _kUid,
      businessId: 'biz1',
      businessName: 'QA 사업장',
      toId: 'to1',
      toTitle: 'QA 공고',
      selectedWorkType: 'QA 분류',
      startTime: start,
      endTime: end,
      workDate: workDay,
      status: AppStatus.confirmed,
      appliedAt: workDay.subtract(const Duration(days: 2)),
      wage: 53000,
      wageType: 'daily',
    );

int _appReads = 0;

UserHomeReads _reads(List<ApplicationModel> apps) => UserHomeReads(
      myContracts: (uid) async => completedContractsFor(apps),
      myApplications: (uid) async {
        _appReads++;
        return apps;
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
    );

late DateTime _clock;

Future<void> _pump(WidgetTester t, UserHomeReads reads) async {
  t.view.physicalSize = const Size(390, 2400);
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.reset);
  await t.pumpWidget(MultiProvider(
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
        child: UserHomeScreen(reads: reads, clock: () => _clock),
      ),
    ),
  ));
  await t.pumpAndSettle(const Duration(seconds: 1));
}

String _shown(WidgetTester t) => t
    .widgetList<Text>(find.byType(Text))
    .map((w) => w.data ?? '')
    .where((s) => s.isNotEmpty)
    .join('\n');

/// 7일 띠 첫 칸의 의미 이름(예: '12월 7일 …').
String _firstStripCell(WidgetTester t) {
  final group = find.byWidgetPredicate((w) => w is Semantics && w.properties.label == '날짜별 일정과 일자리',
      skipOffstage: false);
  final re = RegExp(r'^\d{1,2}월 \d{1,2}일 ');
  final cells = find
      .descendant(
          of: group,
          matching: find.byWidgetPredicate(
              (w) => w is Semantics && w.properties.button == true && re.hasMatch(w.properties.label ?? ''),
              skipOffstage: false),
          skipOffstage: false)
      .evaluate()
      .map((e) => (e.widget as Semantics).properties.label!)
      .toList();
  expect(cells, isNotEmpty, reason: '띠 칸을 찾지 못했다');
  return cells.first;
}

/// 시계를 [to] 로 옮기고 가짜 타이머를 [by] 만큼 민다.
Future<void> _advanceTo(WidgetTester t, DateTime to, Duration by) async {
  _clock = to;
  await t.pump(by);
  await t.pump();
}

void main() {
  setUp(() {
    _appReads = 0;
    SharedPreferences.setMockInitialValues({'tour_completed_user_home': true});
  });
  setUpAll(() async {
    initializeDateFormatting('ko');
    FirebasePlatform.instance = _FakeCore();
    await Firebase.initializeApp();
  });

  testWidgets('H-MID-1 자정을 넘기면 오늘 카드·7일 띠가 새 날로 — 재시작·새로고침 없이', (t) async {
    // 내일(12-08) 09:00~10:00 근무 · 지금 12-07 KST 23:59:30.
    _clock = _kst(2026, 12, 7, 23, 59, 30);
    await _pump(t, _reads([_app(DateTime.utc(2026, 12, 8), '09:00', '10:00')]));
    expect(_firstStripCell(t), startsWith('12월 7일 '));
    expect(_shown(t).contains('출근까지'), isFalse, reason: '자정 전 — 내일 근무는 오늘 카드가 아니다');
    final readsBefore = _appReads;

    await _advanceTo(t, _kst(2026, 12, 8, 0, 0, 1), const Duration(seconds: 32));

    expect(_firstStripCell(t), startsWith('12월 8일 '), reason: '띠가 새 오늘부터');
    expect(_shown(t).contains('출근까지 8시간 59분'), isTrue, reason: '오늘 근무 카드가 새 날에 뜬다');
    expect(_appReads, readsBefore, reason: 'H-MID-3 경계 재그리기는 서버를 다시 읽지 않는다');
  });

  testWidgets('H-MID-2 근무 시작 경계 +1초에 Hero 가 출근까지 → 출근 기록 없음으로', (t) async {
    _clock = _kst(2026, 12, 8, 8, 59);
    await _pump(t, _reads([_app(DateTime.utc(2026, 12, 8), '09:00', '10:00')]));
    expect(_shown(t).contains('출근까지 1분'), isTrue);

    await _advanceTo(t, _kst(2026, 12, 8, 9, 0, 1), const Duration(seconds: 62));

    expect(_shown(t).contains('출근 기록이 없어요'), isTrue, reason: '시작이 지나면 다시 그린다');
    expect(_shown(t).contains('출근까지'), isFalse);
  });

  testWidgets('H-B5 저장된 시작 == 종료 약속 — 근무시간 확인 필요(출근까지·출근 기록 없음·퇴근까지·출근하기 0)', (t) async {
    // [B5 invalid · 12-07] 옛 규칙은 24시간 근무로 읽어 '출근 기록이 없어요'(시작 뒤)·'퇴근까지 N시간'을 말했다.
    _clock = _kst(2026, 12, 8, 11, 0);
    await _pump(t, _reads([_app(DateTime.utc(2026, 12, 8), '10:00', '10:00')]));
    final shown = _shown(t);
    expect(shown.contains('근무시간 확인 필요'), isTrue);
    for (final bad in ['출근까지', '출근 기록이 없어요', '퇴근까지', '근무 시간 지남']) {
      expect(shown.contains(bad), isFalse, reason: bad);
    }
    expect(find.text('출근하기'), findsNothing, reason: '서버가 SHIFT_TIME_INVALID 로 거절하는 출근을 권하지 않는다');
  });
}
