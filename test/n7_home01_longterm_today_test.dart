// [N7 · D296-HOME-01] (제출 재현 시험 H01-1–4 + 판정302 필수 셀 H01-5–8)
// [D296-HOME-01 재현] 근로자 홈 '오늘의 약속' — 장기 근무의 오늘 근무를 **계약 시작일(app.workDate)** 기준 시각으로 계산해
//   시작 전인데 '근무 시간이 지났어요 · 출근 기록이 없어요'를 보이는가.
//   실측 조건: 장기 P4 월–토 17:00–17:30 · 11-30 시작 · 오늘 12-01(화) 12:56 KST · 11-30 근태 NO_SHOW · 기기 TZ Asia/Seoul.
//   기대(수리 뒤): '출근까지 4시간 4분' · '지났어요' 0 · 11-30 노쇼를 오늘로 보지 않음.
//   records/work/perf-first-load-1/d296_home01/ 원본 · D: 사본(test/)에서 실행 · A 편집 0.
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
import 'package:ALfit/utils/format_helper.dart';
import 'support/checkin_contract_fixture.dart';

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
        uid: _kUid, username: _kUid, name: 'QA 지원자', email: '$_kUid@alfit.local', role: UserRole.USER,
        homeRegion: const UserRegion(province: '경기도', city: '평택시'), accountStatus: 'active', createdAt: DateTime(2026, 1, 1));
}

DateTime _kstDay(int y, int m, int d) => DateTime.utc(y, m, d);

// 실측 P4 꼴: 장기 · 월–토 · 17:00–17:30 · 11-30 시작
ApplicationModel _longApp() => ApplicationModel(
      id: 'app-p4', uid: _kUid, businessId: 'biz1', businessName: 'QA 사업장', toId: 'AXnRcYAUw9EUze0VpOWu', toTitle: 'P4',
      selectedWorkType: 'QA 분류', startTime: '17:00', endTime: '17:30',
      workDate: _kstDay(2026, 11, 30), workEndDate: _kstDay(2027, 2, 28),
      workDays: const ['월', '화', '수', '목', '금', '토'], applicationType: AppType.longTerm,
      status: AppStatus.confirmed, appliedAt: _kstDay(2026, 11, 28), wage: 10320, wageType: 'hourly');

AttendanceModel _noShowNov30() => AttendanceModel(
      id: 'att-1130', applicationId: 'app-p4', userId: _kUid, businessId: 'biz1', businessName: 'QA 사업장',
      workDate: _kstDay(2026, 11, 30), workType: 'QA 분류', status: AttendanceModel.statusNoShow, createdAt: _kstDay(2026, 11, 30));

UserHomeReads _reads(List<ApplicationModel> apps, List<AttendanceModel> atts, {bool attFail = false}) => UserHomeReads(
      myContracts: (uid) async => completedContractsFor(apps),
      myApplications: (uid) async => apps,
      myMonthlyAttendances: ({required String userId, required int year, required int month}) async {
        if (attFail) throw StateError('근태 조회 실패(시험)');
        return atts.where((a) => FormatHelper.toKstDate(a.workDate).month == month).toList();
      },
      publishedTOs: () async => const <TOModel>[],
      pendingIdCardRequests: (uid) async => const <IdCardAccessRequestModel>[],
      myRenewalProposals: () async => const <RenewalProposalModel>[],
      businessById: (id) async => null,
      slotsForTO: (toId) async => const <SlotModel>[],
      invalidatePublishedTOsCache: () {},
      documentCorrections: () async => DocumentCorrectionSurface.empty,
    );

Future<void> _pump(WidgetTester t, DateTime clock, UserHomeReads reads) async {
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
        switchToTab: (_) {}, switchToTabWithDate: (_, __) {}, pendingJobDate: null, clearPendingJobDate: () {},
        pendingScheduleMonth: null, clearPendingScheduleMonth: () {}, switchToScheduleNow: () {},
        child: UserHomeScreen(reads: reads, clock: () => clock),
      ),
    ),
  ));
  await t.pumpAndSettle(const Duration(seconds: 3));
}

String _shown(WidgetTester t) =>
    t.widgetList<Text>(find.byType(Text)).map((w) => (w.data ?? '').replaceAll('\u2060', '')).where((s) => s.isNotEmpty).join('\n');
// 화면 글은 줄바꿈 제어용 U+2060(WORD JOINER)을 끼워 그린다 — 비교 전에 뺀다.

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({'tour_completed_user_home': true}));
  setUpAll(() async {
    initializeDateFormatting('ko');
    FirebasePlatform.instance = _FakeCore();
    await Firebase.initializeApp();
  });

  testWidgets('H01-1 장기 근무 오늘 12:56(시작 17:00 전) — 지났다고 하지 않고 출근까지 남은 시간', (t) async {
    // 2026-12-01(화) 12:56 KST = 03:56 UTC
    await _pump(t, DateTime.utc(2026, 12, 1, 3, 56), _reads([_longApp()], [_noShowNov30()]));
    final s = _shown(t);
    expect(s.contains('오늘의 약속'), isTrue, reason: '전제: 오늘 근무 카드가 보인다');
    expect(s.contains('오늘 17:00 출근이에요'), isTrue, reason: '전제: 제목은 장기 근무를 끝났다고 보지 않는다(hasShiftEndedAt 장기=null)');
    expect(s.contains('근무 시간이 지났어요'), isFalse, reason: '17:00 전인데 지났다고 말했다(D296-HOME-01)');
    expect(s.contains('출근까지 4시간 4분'), isTrue, reason: '오늘 17:00 까지 4시간 4분');
    expect(s.contains('노쇼 처리됨'), isFalse, reason: '11-30 노쇼를 오늘 근태로 읽지 않는다');
  });

  testWidgets('H01-2 같은 장기 근무 오늘 17:10 — 근무 중 시각에 출근 기록 없음(지났다고 하지 않음)', (t) async {
    await _pump(t, DateTime.utc(2026, 12, 1, 8, 10), _reads([_longApp()], [_noShowNov30()]));
    final s = _shown(t);
    expect(s.contains('출근 기록이 없어요'), isTrue);
    expect(s.contains('근무 시간이 지났어요'), isFalse, reason: '17:30 전');
  });

  testWidgets('H01-3 같은 장기 근무 오늘 17:40 — 그때는 지났다고 말한다', (t) async {
    await _pump(t, DateTime.utc(2026, 12, 1, 8, 40), _reads([_longApp()], [_noShowNov30()]));
    expect(_shown(t).contains('근무 시간이 지났어요 · 출근 기록이 없어요'), isTrue);
  });

  testWidgets('H01-4 대조: 단기 근무(오늘 workDate) 12:56 — 출근까지 4시간 4분(기존 동작)', (t) async {
    final short = ApplicationModel(
        id: 'app-s', uid: _kUid, businessId: 'biz1', businessName: 'QA 사업장', toId: 'to-s', toTitle: 'S',
        selectedWorkType: 'QA 분류', startTime: '17:00', endTime: '17:30', workDate: _kstDay(2026, 12, 1),
        status: AppStatus.confirmed, appliedAt: _kstDay(2026, 11, 28), wage: 10320, wageType: 'hourly');
    await _pump(t, DateTime.utc(2026, 12, 1, 3, 56), _reads([short], const []));
    expect(_shown(t).contains('출근까지 4시간 4분'), isTrue);
  });

  AttendanceModel todayAtt({DateTime? checkIn, DateTime? checkOut}) => AttendanceModel(
      id: 'att-1201', applicationId: 'app-p4', userId: _kUid, businessId: 'biz1', businessName: 'QA 사업장',
      workDate: _kstDay(2026, 12, 1), workType: 'QA 분류', status: AttendanceModel.statusPresent,
      checkInAt: checkIn, checkOutAt: checkOut, createdAt: _kstDay(2026, 12, 1));

  testWidgets('H01-5 지난 노쇼(11-30) + 오늘 출근 기록 — 오늘 근태로 말한다(근무 중 · 노쇼/미출근 0)', (t) async {
    // 17:10 KST · 16:55 출근
    await _pump(t, DateTime.utc(2026, 12, 1, 8, 10),
        _reads([_longApp()], [_noShowNov30(), todayAtt(checkIn: DateTime.utc(2026, 12, 1, 7, 55))]));
    final s = _shown(t);
    expect(s.contains('출근 기록이 없어요'), isFalse);
    expect(s.contains('근무 시간이 지났어요'), isFalse);
    expect(s.contains('노쇼 처리됨'), isFalse, reason: '어제 노쇼를 오늘로 읽지 않는다');
  });

  testWidgets('H01-6 지난 노쇼 + 오늘 퇴근까지 — 출퇴근 완료(순서 뒤집어도 같다)', (t) async {
    for (final order in [0, 1]) {
      final today = todayAtt(checkIn: DateTime.utc(2026, 12, 1, 7, 59), checkOut: DateTime.utc(2026, 12, 1, 8, 31));
      final atts = order == 0 ? [_noShowNov30(), today] : [today, _noShowNov30()];
      await _pump(t, DateTime.utc(2026, 12, 1, 8, 40), _reads([_longApp()], atts));
      final s = _shown(t);
      expect(s.contains('출퇴근 완료'), isTrue, reason: 'order=$order');
      expect(s.contains('노쇼 처리됨'), isFalse, reason: 'order=$order');
    }
  });

  testWidgets('H01-7 근태 조회 실패 — 지났다·노쇼를 지어내지 않는다', (t) async {
    await _pump(t, DateTime.utc(2026, 12, 1, 3, 56), _reads([_longApp()], const [], attFail: true));
    final s = _shown(t);
    expect(s.contains('근무 시간이 지났어요'), isFalse);
    expect(s.contains('노쇼 처리됨'), isFalse);
    expect(s.contains('출근까지 4시간 4분'), isFalse, reason: '근태를 모르면 남은 시간도 말하지 않는다(기존 ERROR 분기)');
  });

  testWidgets('H01-8 장기 야간(23:00–01:00) · 다음 날 00:30 — 오늘 근무를 지났다고 하지 않는다', (t) async {
    final night = ApplicationModel(
        id: 'app-n', uid: _kUid, businessId: 'biz1', businessName: 'QA 사업장', toId: 'to-n', toTitle: 'N',
        selectedWorkType: 'QA 분류', startTime: '23:00', endTime: '01:00',
        workDate: _kstDay(2026, 11, 30), workEndDate: _kstDay(2027, 2, 28),
        workDays: const ['월', '화', '수', '목', '금', '토'], applicationType: AppType.longTerm,
        status: AppStatus.confirmed, appliedAt: _kstDay(2026, 11, 28), wage: 10320, wageType: 'hourly');
    // 2026-12-02(수) 00:30 KST = 12-01 15:30 UTC
    await _pump(t, DateTime.utc(2026, 12, 1, 15, 30), _reads([night], const []));
    expect(_shown(t).contains('근무 시간이 지났어요'), isFalse,
        reason: '오늘(12-02) 23:00 근무는 아직 — 시작일 날짜로 계산하면 지났다고 나온다');
  });
}
