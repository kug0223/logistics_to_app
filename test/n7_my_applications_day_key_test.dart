// ignore_for_file: depend_on_referenced_packages, unused_element, unused_import
// [N7 · 판정302 내 지원 노쇼 배지] 근태 = (applicationId, KST 근무일). 장기 계약 전체를 임의 하루 노쇼로 바꾸지 않는다.
//   예전: 월 근태를 돌며 `_attendanceByApp[applicationId] = att` 한 칸을 덮어써, 장기 지원서는 그 달 마지막 문서
//   (또는 여러 달 동시 조회의 완료 순서)가 계약 행 배지('노쇼')·상태 문장을 정했다.
//   하네스는 my_applications_attendance_status_test.dart 와 같다(가짜 reads · 고정 시계 2026-10-13).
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

class _FakeApp extends Fake
    with MockPlatformInterfaceMixin
    implements FirebaseAppPlatform {
  @override
  String get name => defaultFirebaseAppName;
  @override
  FirebaseOptions get options => const FirebaseOptions(
      apiKey: 'k', appId: 'a', messagingSenderId: 's', projectId: 'p');
}

class _FakeCore extends FirebasePlatform with MockPlatformInterfaceMixin {
  @override
  FirebaseAppPlatform app([String name = defaultFirebaseAppName]) => _FakeApp();
  @override
  Future<FirebaseAppPlatform> initializeApp(
          {String? name, FirebaseOptions? options}) async =>
      _FakeApp();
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

// ── 고정 시계 ───────────────────────────────────────────────────────────
//   확정 근무가 '지났는가' 는 이 한 값으로 갈린다. TZ 가정을 하지 않도록
//   근무일은 이 시계에서 `toKstDate` 로 역산한다.
final DateTime _clock = DateTime(2026, 10, 13, 21, 30);
DateTime _todayKst() => FormatHelper.toKstDate(_clock);
DateTime _dayOffset(int d) => _todayKst().add(Duration(days: d));

ApplicationModel _app({
  required String id,
  required String status,
  required DateTime workDate,
  String startTime = '10:00',
  String endTime = '11:00',
}) =>
    ApplicationModel(
      id: id,
      toId: 'to1',
      uid: _kUid,
      businessId: 'biz1',
      businessName: 'QA 사업장',
      toTitle: 'QA 공고',
      status: status,
      selectedWorkType: 'QA 분류',
      startTime: startTime,
      endTime: endTime,
      wage: 53000,
      workDate: workDate,
      appliedAt: _dayOffset(-5),
    );

AttendanceModel _att({
  String? id,
  required String applicationId,
  required DateTime workDate,
  String status = AttendanceModel.statusPresent,
  DateTime? checkIn,
  DateTime? checkOut,
  String wageStatus = 'pending',
  String userId = _kUid,
}) =>
    AttendanceModel(
      id: id ?? 'att-$applicationId',
      applicationId: applicationId,
      userId: userId,
      businessId: 'biz1',
      businessName: 'QA 사업장',
      workDate: workDate,
      workType: 'QA 분류',
      checkInAt: checkIn,
      checkOutAt: checkOut,
      status: status,
      wageStatus: wageStatus,
      createdAt: workDate,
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
      createdAt: _dayOffset(-10),
      statusUpdatedAt: _dayOffset(-10),
    );

/// 읽은 (year, month) 를 기록해 **몇 번 나갔는지** 셀 수 있게 한다.
class _ReadLog {
  final List<String> months = [];
}

MyApplicationsReads _reads(
  List<ApplicationModel> apps, {
  List<AttendanceModel> attendances = const [],
  Object? attendanceError,
  _ReadLog? log,
  Map<int, int> monthDelayMs = const {},
  Set<int> failMonths = const {},
}) =>
    MyApplicationsReads(
      myApplicationsPaged: (
              {required String uid,
              required int pageSize,
              String? startAfterDocId}) async =>
          {'items': apps, 'lastDocId': null, 'hasMore': false},
      toOrFailure: (id) async => (to: _to(), failed: false),
      contractsByWorker: (uid) async => const <EmploymentContractModel>[],
      autoExpirePending: (uid) async {},
      monthlyAttendances: (
          {required String userId, required int year, required int month}) async {
        log?.months.add('$year-$month');
        final delay = monthDelayMs[month];
        if (delay != null) await Future<void>.delayed(Duration(milliseconds: delay));
        if (attendanceError != null) throw attendanceError;
        if (failMonths.contains(month)) throw StateError('달 근태 조회 실패(시험)');
        return attendances
            .where((a) =>
                a.workDate.toUtc().year == year &&
                a.workDate.toUtc().month == month)
            .toList();
      },
      reviewById: (key) async => null,
      taxStatus: () async => const TaxIdentityStatus.unknown(),
    );

Future<void> _pump(WidgetTester t, MyApplicationsReads reads) async {
  t.view.physicalSize = const Size(390, 2400);
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.reset);
  await t.pumpWidget(const SizedBox.shrink());
  await t.pump(const Duration(milliseconds: 50));
  await t.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<UserProvider>(create: (_) => _P()),
        ChangeNotifierProvider<NotificationProvider>(
            create: (_) => NotificationProvider()),
      ],
      child: MaterialApp(
        home: MyApplicationsScreen(reads: reads, clock: () => _clock),
      ),
    ),
  );
  // 이 화면은 멈추지 않는 애니메이션이 있어 pumpAndSettle 이 끝나지 않는다
  //   (기존 my_applications 테스트들과 같은 방식으로 프레임을 전진시킨다).
  for (var i = 0; i < 25; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

List<String> _texts(WidgetTester t) => t
    .widgetList<Text>(find.byWidgetPredicate((w) => w is Text))
    .map((w) => w.data ?? '')
    .where((s) => s.isNotEmpty)
    .toList();

bool _has(WidgetTester t, String s) => _texts(t).contains(s);
// [12-06 N3 · 실기기2] 장기 계약 끝 = 배너('계약 기간이 끝났어요 · 연장 …') 또는 맥락 줄('계약 기간이 끝났어요') 중 **정확히 한 곳**.
bool _contractEndedOnce(WidgetTester t) => _texts(t).where((s) => s.startsWith('계약 기간이 끝났어요')).length == 1;

const _kReview = '리뷰를 작성해 주세요';
const _kDone = '근무 완료';
const _kNoShow = '노쇼 처리됐어요';
const _kAbsent = '결근 처리됐어요';
const _kNoRecord = '근무 기록이 없어요';
const _kNoCheckIn = '출근 기록이 없어요';
const _kWorking = '근무 중이에요';
// [DEVICE-MISMATCH-FIX] 홈·수입의 `정산 중`과 같은 이름으로 바뀌었다.
const _kEnded = '근무가 끝났어요 · 정산 중';
const _kMissed = '근무 시간이 지났어요 · 출근 기록이 없어요';
const _kContractPreparing = '관리자가 계약서를 준비 중이에요';
const _kUnknown = '근무 상태를 확인하지 못했어요';
const _kTodayPlanned = '오늘 근무 예정이에요';


ApplicationModel _long({required DateTime start, required DateTime end}) => ApplicationModel(
      id: 'L1',
      toId: 'to1',
      uid: _kUid,
      businessId: 'biz1',
      businessName: 'QA 사업장',
      toTitle: 'QA 장기',
      status: AppStatus.confirmed,
      selectedWorkType: 'QA 분류',
      startTime: '10:00',
      endTime: '11:00',
      wage: 53000,
      workDate: start,
      workEndDate: end,
      applicationType: AppType.longTerm,
      workDays: const ['월', '화', '수', '목', '금'],
      appliedAt: _dayOffset(-30),
    );

String _md(DateTime d) {
  final k = FormatHelper.toKstDate(d);
  return '${k.month}/${k.day}';
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  setUpAll(() async {
    initializeDateFormatting('ko');
    FirebasePlatform.instance = _FakeCore();
    await Firebase.initializeApp();
  });

  testWidgets('MY-1 장기 · 중간 날 NO_SHOW + 마지막 근무일 완료 → 계약 배지·문장에 노쇼 0 (순서 뒤집어도 같다)', (t) async {
    final start = _dayOffset(-20), end = _dayOffset(-2), mid = _dayOffset(-5);
    final noShow = _att(id: 'L1-mid', applicationId: 'L1', workDate: mid, status: AttendanceModel.statusNoShow);
    final done = _att(
        id: 'L1-end', applicationId: 'L1', workDate: end,
        checkIn: end.add(const Duration(hours: 1)), checkOut: end.add(const Duration(hours: 2)), wageStatus: 'confirmed');
    for (final atts in [
      [noShow, done],
      [done, noShow],
    ]) {
      await _pump(t, _reads([_long(start: start, end: end)], attendances: atts));
      expect(_has(t, '노쇼'), isFalse, reason: '계약 배지를 하루 노쇼로 바꾸지 않는다');
      expect(_texts(t).any((s) => s.contains('노쇼 처리됐어요')), isFalse);
      expect(_has(t, _kReview), isTrue, reason: '마지막 근무일 근태(확정)로 말한다');
    }
  });

  testWidgets('MY-2 장기 · 마지막 근무일 NO_SHOW → 날짜를 붙인 하루의 사실 · 배지는 계약 상태', (t) async {
    final start = _dayOffset(-20), end = _dayOffset(-2);
    await _pump(
        t,
        _reads([_long(start: start, end: end)],
            attendances: [_att(applicationId: 'L1', workDate: end, status: AttendanceModel.statusNoShow)]));
    expect(_has(t, '${_md(end)} 노쇼 처리됐어요'), isTrue);
    expect(_has(t, _kNoShow), isFalse, reason: '날짜 없는 계약 전체 노쇼 문장 0');
    expect(_has(t, '노쇼'), isFalse, reason: '배지 0');
    expect(_has(t, _kReview), isFalse);
  });

  // [303r A303R-APP-02] 예전 MY-3 기대('그 이전 가장 늦은 근무일 근태로 리뷰')는 반례 그 자체였다 —
  //   이제 마지막 날 근태가 없으면 계약 전체 사실만 말하고, 다른 날 근태로 완료·리뷰를 정하지 않는다.
  testWidgets('MY-3 장기 · 마지막 날 근태 없음 → 계약 기간이 끝났어요(이전 날 완료 근태로 리뷰 0 · 순서 무관)', (t) async {
    final start = _dayOffset(-20), end = _dayOffset(-2);
    final early = _att(id: 'L1-e', applicationId: 'L1', workDate: _dayOffset(-8), status: AttendanceModel.statusNoShow);
    final later = _att(
        id: 'L1-l', applicationId: 'L1', workDate: _dayOffset(-4),
        checkIn: _dayOffset(-4).add(const Duration(hours: 1)), checkOut: _dayOffset(-4).add(const Duration(hours: 2)),
        wageStatus: 'confirmed');
    for (final atts in [
      [early, later],
      [later, early],
    ]) {
      await _pump(t, _reads([_long(start: start, end: end)], attendances: atts));
      expect(_contractEndedOnce(t), isTrue); // [12-06 N3] 배너 또는 맥락 줄 — 한 번만
      expect(_has(t, _kReview), isFalse, reason: '다른 날 근태로 리뷰를 권하지 않는다');
      expect(_has(t, _kDone), isFalse);
      expect(_texts(t).any((s) => s.contains('노쇼')), isFalse);
    }
  });

  testWidgets('MY-7 장기 · 월 경계(마지막 날 10/1 · 근태는 9/30 만) — 무관한 9월 단기 지원서 유무와 상관없이 같은 결말', (t) async {
    final start = _dayOffset(-40), end = _dayOffset(-12); // 2026-10-01
    final sep30 = _att(id: 'L1-0930', applicationId: 'L1', workDate: _dayOffset(-13), status: AttendanceModel.statusNoShow);
    final sepShort = _app(id: 's9', status: AppStatus.pending, workDate: _dayOffset(-20)); // 9월 — 확정 아님(행 결말 없음)
    final sepShortConfirmed = _app(id: 's9c', status: AppStatus.confirmed, workDate: _dayOffset(-20)); // 9월을 읽게 함
    final results = <String>[];
    for (final apps in [
      [_long(start: start, end: end)],
      [_long(start: start, end: end), sepShort],
      [_long(start: start, end: end), sepShortConfirmed],
    ]) {
      await _pump(t, _reads(apps, attendances: [sep30]));
      expect(_contractEndedOnce(t), isTrue, reason: '${apps.length}'); // [12-06 N3]
      expect(_has(t, '${_md(_dayOffset(-13))} 노쇼 처리됐어요'), isFalse, reason: '다른 날(9/30) 사실을 이 행 결말로 쓰지 않는다');
      expect(_has(t, _kReview), isFalse);
      results.add(_texts(t).where((s) => s.contains('계약 기간')).join('|'));
    }
    expect(results.toSet().length, 1);
  });

  testWidgets('MY-8 행의 달 조회 실패 → UNKNOWN(다른 달 성공 근태가 가리지 않음) · 성공한 달의 행은 자기 결과', (t) async {
    final start = _dayOffset(-40), end = _dayOffset(-12); // 10/1 · 10월 실패
    final sep30 = _att(id: 'L1-0930', applicationId: 'L1', workDate: _dayOffset(-13),
        checkIn: _dayOffset(-13).add(const Duration(hours: 10)), checkOut: _dayOffset(-13).add(const Duration(hours: 11)),
        wageStatus: 'confirmed');
    final sepApp = _app(id: 's9c', status: AppStatus.confirmed, workDate: _dayOffset(-20));
    final sepAtt = _att(applicationId: 's9c', workDate: _dayOffset(-20), status: AttendanceModel.statusNoShow);
    await _pump(t, _reads([_long(start: start, end: end), sepApp], attendances: [sep30, sepAtt], failMonths: {10}));
    expect(_has(t, _kUnknown), isTrue, reason: '장기 행(10월)은 확인 못 함');
    expect(_has(t, _kReview), isFalse);
    expect(_has(t, _kNoShow), isTrue, reason: '9월 단기 행은 자기 달을 읽었다');
  });

  testWidgets('MY-10 다른 달 조회 실패가 자기 달을 읽은 행(근태 없음)을 UNKNOWN 으로 바꾸지 않는다', (t) async {
    final start = _dayOffset(-40), end = _dayOffset(-12); // 장기 10/1 — 10월 실패
    final sepApp = _app(id: 's9c', status: AppStatus.confirmed, workDate: _dayOffset(-20)); // 9월 성공 · 근태 없음
    await _pump(t, _reads([_long(start: start, end: end), sepApp], failMonths: {10}));
    expect(_texts(t).where((s) => s == _kUnknown).length, 1, reason: '10월 장기 행만 UNKNOWN');
    expect(_has(t, _kNoRecord), isTrue, reason: '9월 단기 행은 자기 달을 읽었다 — 근태 없음');
  });

  testWidgets('MY-9 장기 · 마지막 날 근태가 출근 없음 → 날짜를 붙인 하루 사실', (t) async {
    final start = _dayOffset(-20), end = _dayOffset(-2);
    await _pump(t, _reads([_long(start: start, end: end)], attendances: [_att(applicationId: 'L1', workDate: end)]));
    expect(_has(t, '${_md(end)} 출근 기록이 없어요'), isTrue);
    expect(_has(t, _kNoCheckIn), isFalse);
  });

  testWidgets('MY-4 단기 · 다른 날 근태(같은 지원서 id)는 이 근무의 결말이 아니다', (t) async {
    final wd = _dayOffset(-2);
    await _pump(
        t,
        _reads([_app(id: 'a1', status: AppStatus.confirmed, workDate: wd)],
            attendances: [_att(applicationId: 'a1', workDate: _dayOffset(-3), status: AttendanceModel.statusNoShow)]));
    expect(_has(t, _kNoShow), isFalse);
    expect(_has(t, '노쇼'), isFalse);
    expect(_has(t, _kNoRecord), isTrue);
  });

  testWidgets('MY-5 단기 · 두 달 근태를 동시에 읽고 완료 순서가 뒤집혀도 각 근무는 자기 날짜 근태', (t) async {
    final sep = _dayOffset(-20); // 2026-09-23
    final oct = _dayOffset(-2); // 2026-10-11
    final apps = [
      _app(id: 'a1', status: AppStatus.confirmed, workDate: sep),
      _app(id: 'a2', status: AppStatus.confirmed, workDate: oct),
    ];
    final atts = [
      _att(applicationId: 'a1', workDate: sep, status: AttendanceModel.statusNoShow),
      _att(
          applicationId: 'a2', workDate: oct,
          checkIn: oct.add(const Duration(hours: 10)), checkOut: oct.add(const Duration(hours: 11)), wageStatus: 'confirmed'),
    ];
    for (final delays in [
      {9: 300},
      {10: 300},
    ]) {
      await _pump(t, _reads(apps, attendances: atts, monthDelayMs: delays));
      expect(_has(t, _kNoShow), isTrue, reason: '$delays');
      expect(_has(t, _kReview), isTrue, reason: '$delays');
    }
  });

  testWidgets('MY-6 근태 조회 실패 → 장기·단기 모두 노쇼를 지어내지 않는다', (t) async {
    final start = _dayOffset(-20), end = _dayOffset(-2);
    await _pump(
        t,
        _reads([_long(start: start, end: end), _app(id: 'a1', status: AppStatus.confirmed, workDate: end)],
            attendanceError: StateError('x')));
    expect(_texts(t).any((s) => s.contains('노쇼')), isFalse);
    expect(_has(t, _kUnknown), isTrue);
  });
}
