// ignore_for_file: depend_on_referenced_packages, unused_element, unused_import
// [N5 reader · 판정303r D] 내 지원 — 확정·계약 진행 중 행은 공고를 못 읽어도(비공개·삭제·실패) 본인 약속 카드로 남는다.
//   예전: 공고 null/실패면 삭제 카드('공고 정보를 불러오지 못했어요')만 남아 약속·계약 행동이 사라졌다.
//   하네스는 my_applications_attendance_status_test.dart 와 같다(공고 결과·계약만 주입).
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
  required String applicationId,
  required DateTime workDate,
  String status = AttendanceModel.statusPresent,
  DateTime? checkIn,
  DateTime? checkOut,
  String wageStatus = 'pending',
  String userId = _kUid,
}) =>
    AttendanceModel(
      id: 'att-$applicationId',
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
  ({TOModel? to, bool failed})? toResult,
  List<EmploymentContractModel> contracts = const [],
}) =>
    MyApplicationsReads(
      myApplicationsPaged: (
              {required String uid,
              required int pageSize,
              String? startAfterDocId}) async =>
          {'items': apps, 'lastDocId': null, 'hasMore': false},
      toOrFailure: (id) async => toResult ?? (to: _to(), failed: false),
      contractsByWorker: (uid) async => contracts,
      autoExpirePending: (uid) async {},
      monthlyAttendances: (
          {required String userId, required int year, required int month}) async {
        log?.months.add('$year-$month');
        if (attendanceError != null) throw attendanceError;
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


// 화면 글은 낱말 결합 문자(U+2060)를 품는다 — 비교 전에 뺀다.
bool _hasPart(WidgetTester t, String part) => _texts(t).any((s) => s.replaceAll('⁠', '').contains(part));

EmploymentContractModel _pendingWorkerContract(ApplicationModel app) => EmploymentContractModel(
      id: 'c_${app.id}',
      applicationId: app.id,
      applicationIds: [app.id],
      businessId: 'biz1',
      workerId: _kUid,
      isLongTerm: false,
      toId: 'to1',
      workDetailId: '',
      status: ContractStatus.pendingWorker,
      employerSignedAt: _dayOffset(-3),
      snapshot: const ContractSnapshot(
        businessName: 'QA 사업장',
        businessNumber: '000-00-00000',
        businessAddress: '주소',
        ownerName: '대표',
        workerName: 'QA 지원자',
        workType: 'QA 분류',
        workPlace: '주소',
        isLongTerm: false,
        startTime: '10:00',
        endTime: '11:00',
        breakMinutes: 0,
        wage: 53000,
        wageType: 'daily',
      ),
      createdAt: _dayOffset(-3),
    );

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  setUpAll(() async {
    initializeDateFormatting('ko');
    FirebasePlatform.instance = _FakeCore();
    await Firebase.initializeApp();
  });

  testWidgets('MC-1 확정 · 공고 읽기 실패(비공개·연결) — 본인 약속 카드(지원서 제목·시간·결말) + 실패 안내', (t) async {
    final wd = _dayOffset(2);
    await _pump(t, _reads([_app(id: 'a1', status: AppStatus.confirmed, workDate: wd)],
        toResult: (to: null, failed: true)));
    expect(_has(t, 'QA 공고'), isTrue, reason: '지원서에 저장된 공고 제목');
    expect(_hasPart(t, '10:00~11:00'), isTrue, reason: '지원서 약속 시간');
    // [F318-MYAPP-HIDDEN] 권한 거절(비공개 등)은 따로 가른다 — 종류 없는 '못 읽음'은 일시 실패(연결 문제 등)다.
    expect(_hasPart(t, '공고 정보를 불러오지 못했어요(연결 문제 등)'), isTrue);
    expect(_hasPart(t, '내 근무 약속은 그대로예요'), isTrue);
    expect(_hasPart(t, '출근 예정이에요'), isTrue, reason: '맥락 행(약속)이 남는다');
  });

  testWidgets('MC-2 확정 · 공고 삭제(없음) — 본인 약속 카드 + 삭제 안내', (t) async {
    final wd = _dayOffset(2);
    await _pump(t, _reads([_app(id: 'a1', status: AppStatus.confirmed, workDate: wd)],
        toResult: (to: null, failed: false)));
    expect(_has(t, 'QA 공고'), isTrue);
    expect(_hasPart(t, '공고가 삭제되어 공고 상세는 볼 수 없어요'), isTrue);
    expect(_has(t, '삭제된 공고'), isFalse, reason: '확정 행은 삭제 카드로 접지 않는다');
  });

  testWidgets('MC-3 대기 · 공고 읽기 실패 — 예전 삭제/실패 카드 그대로(확대 0)', (t) async {
    await _pump(t, _reads([_app(id: 'a1', status: AppStatus.pending, workDate: _dayOffset(2))],
        toResult: (to: null, failed: true)));
    expect(_hasPart(t, '공고 정보를 불러오지 못했어요'), isTrue);
    expect(_has(t, 'QA 공고'), isFalse);
  });

  testWidgets('MC-4 계약 진행 중 · 공고 비공개 — 서명 행동이 남는다(정확히 연결된 본인 계약)', (t) async {
    final app = _app(id: 'a1', status: AppStatus.contractPending, workDate: _dayOffset(3));
    await _pump(t, _reads([app], toResult: (to: null, failed: true), contracts: [_pendingWorkerContract(app)]));
    expect(_hasPart(t, '계약서를 확인하고 서명해주세요'), isTrue);
    expect(_has(t, 'QA 공고'), isTrue);
  });

  testWidgets('MC-5 공고를 못 읽은 카드는 공고 상세로 이동하지 않는다', (t) async {
    await _pump(t, _reads([_app(id: 'a1', status: AppStatus.confirmed, workDate: _dayOffset(2))],
        toResult: (to: null, failed: true)));
    await t.tap(find.text('QA 공고'));
    for (var i = 0; i < 5; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(MyApplicationsScreen), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('MC-6 공고 정상 — 예전 카드(공고 제목 · 안내 줄 없음)', (t) async {
    await _pump(t, _reads([_app(id: 'a1', status: AppStatus.confirmed, workDate: _dayOffset(2))]));
    expect(_hasPart(t, '공고 정보를 불러오지 못했어요'), isFalse);
    expect(_hasPart(t, '내 근무 약속은 그대로예요'), isFalse);
  });
}
