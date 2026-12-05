// ignore_for_file: depend_on_referenced_packages
// [B2 · 2026-12-02] 근로자 결함 — 끝난 근무를 `근무 중` 으로, 근무일이 지난 계약 미완료를 `계약 진행 중` 으로 말했다.
//
//   · 출근만 있고 퇴근이 없는 근무가 그 날 예정 종료를 지나도 내 지원·일정 카드·홈이 `근무 중` 이라고 했다.
//   · 근무일이 지난 CONTRACT_PENDING 카드는 `계약 진행 중` 배지만 보였다.
//
//   이 파일 = 모델 술어(ApplicationModel.hasShiftEndedOn · isContractPendingPastWorkAt) + 일정 카드(ScheduleCard) 배지.
//   내 지원 화면은 my_applications_attendance_status_test.dart(MA-B2-*) · 홈은 user_home_attendance_cta_test.dart(HC-B2-*).
//   서버 상태는 바꾸지 않는다 — 표시 판정만 본다.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'package:ALfit/models/core/application_model.dart';
import 'package:ALfit/models/core/attendance_model.dart';
import 'package:ALfit/models/core/user_model.dart';
import 'package:ALfit/providers/user_provider.dart';
import 'package:ALfit/utils/format_helper.dart';
import 'package:ALfit/widgets/calendar/schedule_card.dart';

/// KST 벽시계 → 절대 시각(기기 시간대 무관).
DateTime _kst(int y, int mo, int d, [int h = 0, int mi = 0]) =>
    DateTime.utc(y, mo, d, h, mi).subtract(const Duration(hours: 9));

String _hhmm(DateTime instant) {
  final k = instant.toUtc().add(const Duration(hours: 9));
  return '${k.hour.toString().padLeft(2, '0')}:${k.minute.toString().padLeft(2, '0')}';
}

ApplicationModel _app(
  String id, {
  required DateTime workDate,
  String status = AppStatus.confirmed,
  String start = '10:00',
  String end = '11:00',
  bool longTerm = false,
  DateTime? workEndDate,
  DateTime? desiredStartDate,
}) =>
    ApplicationModel(
      id: id,
      toId: 'to_$id',
      uid: 'u1',
      businessId: 'biz1',
      businessName: 'QA 사업장',
      toTitle: 'QA',
      status: status,
      selectedWorkType: 'QA 분류',
      startTime: start,
      endTime: end,
      wage: 12000,
      wageType: 'hourly',
      workDate: workDate,
      workEndDate: workEndDate,
      desiredStartDate: desiredStartDate,
      applicationType: longTerm ? AppType.longTerm : AppType.shortTerm,
      workDays: longTerm ? const ['월', '화', '수', '목', '금', '토', '일'] : null,
      appliedAt: workDate.subtract(const Duration(days: 3)),
    );

AttendanceModel _att(
  String appId, {
  required DateTime workDate,
  DateTime? checkIn,
  DateTime? checkOut,
  String status = AttendanceModel.statusPresent,
}) =>
    AttendanceModel(
      id: 'att-$appId',
      applicationId: appId,
      userId: 'u1',
      businessId: 'biz1',
      businessName: 'QA 사업장',
      workDate: workDate,
      workType: 'QA 분류',
      checkInAt: checkIn,
      checkOutAt: checkOut,
      status: status,
      wageStatus: 'pending',
      createdAt: workDate,
    );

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

class _P extends UserProvider {
  @override
  UserModel? get currentUser => UserModel(
      uid: 'u1',
      username: 'u1',
      name: '김근로',
      email: 'u1@alfit.local',
      role: UserRole.USER);
}

Future<String> _cardStatus(WidgetTester t, ApplicationModel app,
    {AttendanceModel? att}) async {
  t.view.physicalSize = const Size(411, 900);
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.reset);
  await t.pumpWidget(ChangeNotifierProvider<UserProvider>(
    create: (_) => _P(),
    child: MaterialApp(
        home: Scaffold(body: ScheduleCard(application: app, attendance: att))),
  ));
  await t.pump();
  return t
      .widgetList<Text>(find.byType(Text))
      .map((w) => w.data ?? '')
      .join(' | ');
}

void main() {
  setUpAll(() async {
    await initializeDateFormatting('ko');
    FirebasePlatform.instance = _FakeCore();
    await Firebase.initializeApp();
  });

  group('[B2-M] 모델 술어', () {
    final d20 = _kst(2026, 10, 20);

    test('B2-M1 단기는 hasShiftEndedAt 그대로(day 무시)', () {
      final a = _app('s', workDate: d20);
      expect(a.hasShiftEndedOn(_kst(2026, 1, 1), _kst(2026, 10, 20, 10, 59)), isFalse);
      expect(a.hasShiftEndedOn(_kst(2026, 1, 1), _kst(2026, 10, 20, 11)), isTrue);
    });

    test('B2-M2 장기는 그 날(day)의 시각으로 끝을 본다 — 시작일 고정값이 아니다', () {
      final a = _app('L', workDate: _kst(2026, 10, 1), longTerm: true,
          workEndDate: _kst(2026, 10, 31));
      final d25 = _kst(2026, 10, 25);
      expect(a.hasShiftEndedOn(d25, _kst(2026, 10, 25, 10, 30)), isFalse,
          reason: '시작일(10/1) 시각으로 보면 이미 끝났다고 잘못 말한다');
      expect(a.hasShiftEndedOn(d25, _kst(2026, 10, 25, 11)), isTrue);
    });

    test('B2-M3 장기 자정 넘김(22:00~06:00)은 다음 날 06:00 에 끝난다', () {
      final a = _app('N', workDate: _kst(2026, 10, 1), longTerm: true,
          workEndDate: _kst(2026, 10, 31), start: '22:00', end: '06:00');
      final d25 = _kst(2026, 10, 25);
      expect(a.hasShiftEndedOn(d25, _kst(2026, 10, 26, 5, 59)), isFalse);
      expect(a.hasShiftEndedOn(d25, _kst(2026, 10, 26, 6)), isTrue);
    });

    test('B2-M4 장기 시각을 못 읽으면 다음 날이 지난 뒤에만 끝났다고 본다', () {
      final a = _app('X', workDate: _kst(2026, 10, 1), longTerm: true,
          workEndDate: _kst(2026, 10, 31), start: '', end: '');
      final d25 = _kst(2026, 10, 25);
      expect(a.hasShiftEndedOn(d25, _kst(2026, 10, 26, 23, 59)), isFalse);
      expect(a.hasShiftEndedOn(d25, _kst(2026, 10, 27, 0, 1)), isTrue);
    });

    test('B2-M5 계약 미완료 판정 — CONTRACT_PENDING 만 · 단기 = 그 근무 종료 뒤', () {
      final cp = _app('c', workDate: d20, status: AppStatus.contractPending);
      expect(cp.isContractPendingPastWorkAt(_kst(2026, 10, 20, 10, 59)), isFalse);
      expect(cp.isContractPendingPastWorkAt(_kst(2026, 10, 20, 11)), isTrue);
      final confirmed = _app('k', workDate: d20);
      expect(confirmed.isContractPendingPastWorkAt(_kst(2026, 10, 25)), isFalse,
          reason: '확정 근무는 이 이름을 받지 않는다');
      final pending = _app('p', workDate: d20, status: AppStatus.pending);
      expect(pending.isContractPendingPastWorkAt(_kst(2026, 10, 25)), isFalse);
    });

    test('B2-M6 장기 계약 미완료 = 시작일 하루 근무가 끝난 뒤', () {
      final cp = _app('cl', workDate: _kst(2026, 10, 1), longTerm: true,
          status: AppStatus.contractPending,
          desiredStartDate: _kst(2026, 10, 10), workEndDate: _kst(2026, 10, 31));
      expect(cp.isContractPendingPastWorkAt(_kst(2026, 10, 9, 12)), isFalse);
      expect(cp.isContractPendingPastWorkAt(_kst(2026, 10, 10, 10, 30)), isFalse);
      expect(cp.isContractPendingPastWorkAt(_kst(2026, 10, 10, 11)), isTrue);
    });
  });

  group('[B2-S] 일정 카드 배지', () {
    final now = DateTime.now();
    final today = FormatHelper.toKstDate(now);
    final past = today.subtract(const Duration(days: 3));

    testWidgets('B2-S1 확정 · 출근 O · 퇴근 X · 예정 종료 지남 → 퇴근 기록 없음(근무 중 아님)',
        (t) async {
      final a = _app('s1', workDate: past);
      final s = await _cardStatus(t, a,
          att: _att('s1', workDate: past,
              checkIn: FormatHelper.kstWallClockInstant(past, '10:02')));
      expect(s, contains('퇴근 기록 없음'));
      expect(s, isNot(contains('근무 중')));
    });

    testWidgets('B2-S2 확정 · 출근 O · 퇴근 X · 아직 예정 시간 안 → 근무 중 그대로', (t) async {
      final a = _app('s2',
          workDate: today,
          start: _hhmm(now.subtract(const Duration(hours: 1))),
          end: _hhmm(now.add(const Duration(hours: 2))));
      final s = await _cardStatus(t, a,
          att: _att('s2', workDate: today,
              checkIn: now.subtract(const Duration(minutes: 50))));
      expect(s, contains('근무 중'));
      expect(s, isNot(contains('퇴근 기록 없음')));
    });

    testWidgets('B2-S3 근무일이 지난 CONTRACT_PENDING → 계약 미완료(계약 진행 중 아님)', (t) async {
      final s = await _cardStatus(
          t, _app('s3', workDate: past, status: AppStatus.contractPending));
      expect(s, contains('계약 미완료'));
      expect(s, isNot(contains('계약 진행 중')));
    });

    testWidgets('B2-S4 아직 오지 않은 CONTRACT_PENDING → 계약 진행 중 그대로', (t) async {
      final s = await _cardStatus(t,
          _app('s4', workDate: _kst(2099, 1, 5), status: AppStatus.contractPending));
      expect(s, contains('계약 진행 중'));
      expect(s, isNot(contains('계약 미완료')));
    });

    testWidgets('B2-S5 지난 CONTRACT_PENDING + NO_SHOW → 노쇼가 먼저(기존 규칙 유지)', (t) async {
      final s = await _cardStatus(
          t, _app('s5', workDate: past, status: AppStatus.contractPending),
          att: _att('s5', workDate: past, status: AttendanceModel.statusNoShow));
      expect(s, contains('노쇼'));
      expect(s, isNot(contains('계약 미완료')));
    });

    testWidgets('B2-S6 장기 확정 · 그 날 출근 O · 퇴근 X · 그 날 종료 지남 → 퇴근 기록 없음', (t) async {
      final a = _app('s6',
          workDate: today.subtract(const Duration(days: 20)),
          longTerm: true,
          workEndDate: today.add(const Duration(days: 20)));
      final s = await _cardStatus(t, a,
          att: _att('s6', workDate: past,
              checkIn: FormatHelper.kstWallClockInstant(past, '10:02')));
      expect(s, contains('퇴근 기록 없음'));
      expect(s, isNot(contains('근무 중')));
    });
  });
}
