// ignore_for_file: depend_on_referenced_packages, avoid_print
// [F318 · 2026-12-03 감사318 §4 · §5] 다음 일반 앱 교정 묶음 — 국소 시험.
//
//   F318-A  공고 단건 조회 결과 종류(권한 거절 / 일시 실패 / 없음) · 세션 단위 권한 거절 기억
//   F318-M  내 지원: 권한 거절은 사실만('현재 이 공고를 볼 수 없어요') · 새로고침 약속 0(두 카드 경로) ·
//           지원서 snapshot 이력(제목·근무일·시간·사업장·상태) · 확정 약속 행동 유지 · 일시 실패 재시도 안내 유지 ·
//           권한 거절 id 매 진입 재조회 0(세션 변경 · 명시적 새로고침이면 다시 확인)
//   F318-D  장기 확정 배지: '종료 D-N' / '오늘 종료'(숫자 · 분기 그대로)
//   F318-H  홈 날짜: 다가오는 근무 라벨 · 홈→일자별 명단 날짜 = civil 연월일 키 + canonical KST 자정
//           (같은 파일을 TZ 기본(KST) · UTC0 · AEST-10(UTC+10) · PST8PDT 로 실행)
//   F318-B  관리자 홈 묶음(bundle1) 세션 세대: 출발 uid/epoch 결속 · 도착 · 꺼냄 · 기다림 끝 재검사 · end 뒤 소비
//   F318-R  읽기 묶음 허브 파생 결과(onDerived)의 도메인 세대(fnEpoch) 검사
import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart' show FirebaseException;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:firebase_core/firebase_core.dart' hide FirebaseException;
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart' hide FirebaseException;
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ALfit/models/core/application_model.dart';
import 'package:ALfit/models/core/employment_contract_model.dart';
import 'package:ALfit/models/core/to_model.dart';
import 'package:ALfit/models/core/user_model.dart';
import 'package:ALfit/models/core/user_region.dart';
import 'package:ALfit/models/ui/admin_home_board.dart';
import 'package:ALfit/providers/notification_provider.dart';
import 'package:ALfit/providers/user_provider.dart';
import 'package:ALfit/screens/user/my_applications_reads.dart';
import 'package:ALfit/screens/user/my_applications_screen.dart';
import 'package:ALfit/services/firestore_service.dart';
import 'package:ALfit/services/read_bundle_hub.dart';
import 'package:ALfit/services/session_epoch.dart';
import 'package:ALfit/services/tax_identity_service.dart';
import 'package:ALfit/services/to_lookup.dart';
import 'package:ALfit/utils/format_helper.dart';
import 'package:ALfit/utils/week_helper.dart';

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

final DateTime _clock = DateTime(2026, 10, 13, 21, 30);
DateTime _todayKst() => FormatHelper.toKstDate(_clock);
DateTime _dayOffset(int d) => _todayKst().add(Duration(days: d));

ApplicationModel _app({
  required String id,
  required String status,
  required DateTime workDate,
  String toId = 'to1',
  String? applicationType,
  DateTime? workEndDate,
}) =>
    ApplicationModel(
      id: id,
      toId: toId,
      uid: _kUid,
      businessId: 'biz1',
      businessName: 'QA 사업장',
      toTitle: 'QA 공고',
      status: status,
      selectedWorkType: 'QA 분류',
      startTime: '10:00',
      endTime: '11:00',
      wage: 53000,
      workDate: workDate,
      workEndDate: workEndDate,
      applicationType: applicationType,
      appliedAt: _dayOffset(-5),
    );

TOModel _to() => TOModel(
      id: 'to1',
      businessId: 'biz1',
      businessName: 'QA 사업장',
      type: 'flex',
      title: 'QA 공고(현재)',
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

MyApplicationsReads _reads(
  List<ApplicationModel> apps, {
  Future<TOLookup> Function(String id)? lookup,
  List<EmploymentContractModel> contracts = const [],
}) =>
    MyApplicationsReads(
      myApplicationsPaged: ({required String uid, required int pageSize, String? startAfterDocId}) async =>
          {'items': apps, 'lastDocId': null, 'hasMore': false},
      // 예전 모양 — toLookup 이 있으면 쓰이지 않는다(쓰이면 시험이 잡도록 정상 공고를 준다).
      toOrFailure: (id) async => (to: _to(), failed: false),
      toLookup: lookup,
      contractsByWorker: (uid) async => contracts,
      autoExpirePending: (uid) async {},
      monthlyAttendances: ({required String userId, required int year, required int month}) async => const [],
      reviewById: (key) async => null,
      taxStatus: () async => const TaxIdentityStatus.unknown(),
    );

Future<void> _frames(WidgetTester t, [int n = 25]) async {
  for (var i = 0; i < n; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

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
        ChangeNotifierProvider<NotificationProvider>(create: (_) => NotificationProvider()),
      ],
      child: MaterialApp(home: MyApplicationsScreen(reads: reads, clock: () => _clock)),
    ),
  );
  await _frames(t);
}

List<String> _texts(WidgetTester t) => t
    .widgetList<Text>(find.byWidgetPredicate((w) => w is Text))
    // 화면 글은 줄바꿈 제어 문자(WORD JOINER · ZWSP · NBSP)를 품는다 — TextLayout.plain 과 같은 규칙으로 원문 비교.
    .map((w) => (w.data ?? w.textSpan?.toPlainText() ?? '')
        .replaceAll('⁠', '')
        .replaceAll('​', '')
        .replaceAll(' ', ' '))
    .where((s) => s.isNotEmpty)
    .toList();

bool _hasPart(WidgetTester t, String part) => _texts(t).any((s) => s.contains(part));
bool _has(WidgetTester t, String s) => _texts(t).contains(s);

const _kDeniedFact = '이 공고를 볼 수 없어요';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  setUpAll(() async {
    initializeDateFormatting('ko');
    FirebasePlatform.instance = _FakeCore();
    await Firebase.initializeApp();
    print('F318 TZ offset=${DateTime.now().timeZoneOffset} name=${DateTime.now().timeZoneName}');
  });

  // ═════════════════════════════════════════════════════════════════════
  group('F318-A 공고 조회 결과 종류 · 세션 기억', () {
    setUp(() {
      SessionEpoch.debugReset();
      TODeniedSessionCache.debugReset();
    });

    test('A1 permission-denied 만 권한 거절 · 나머지는 일시 실패', () {
      expect(classifyTOReadError(FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied')),
          TOLookupKind.denied);
      expect(classifyTOReadError(FirebaseException(plugin: 'cloud_firestore', code: 'unavailable')),
          TOLookupKind.failed);
      expect(classifyTOReadError(FirebaseException(plugin: 'cloud_firestore', code: 'deadline-exceeded')),
          TOLookupKind.failed);
      expect(classifyTOReadError(Exception('x')), TOLookupKind.failed);
    });

    test('A2 예전 모양 → 종류(못 읽음 = 일시 실패 · 없음 · 있음) · failed 뜻 보존', () {
      final to = _to();
      expect(TOLookup.fromLegacy((to: to, failed: false)).kind, TOLookupKind.found);
      expect(TOLookup.fromLegacy((to: null, failed: false)).kind, TOLookupKind.missing);
      expect(TOLookup.fromLegacy((to: null, failed: true)).kind, TOLookupKind.failed);
      expect(const TOLookup.denied().failed, isTrue);
      expect(const TOLookup.failed().failed, isTrue);
      expect(const TOLookup.missing().failed, isFalse);
    });

    test('A3 세션 기억 — 같은 세션 · 같은 계정만 · 세션 변경/명시 새로고침/다시 읽힘이면 지움 · 메모리 전용', () {
      TODeniedSessionCache.markDenied('u1', 'to1');
      expect(TODeniedSessionCache.isDenied('u1', 'to1'), isTrue);
      expect(TODeniedSessionCache.isDenied('u2', 'to1'), isFalse, reason: '다른 계정 칸');
      expect(TODeniedSessionCache.isDenied('u1', 'to2'), isFalse);
      TODeniedSessionCache.forget('u1', 'to1');
      expect(TODeniedSessionCache.isDenied('u1', 'to1'), isFalse, reason: '다시 읽히면 지움');
      TODeniedSessionCache.markDenied('u1', 'to1');
      TODeniedSessionCache.markDenied('u2', 'to1');
      TODeniedSessionCache.clearFor('u1');
      expect(TODeniedSessionCache.isDenied('u1', 'to1'), isFalse, reason: '명시 새로고침');
      expect(TODeniedSessionCache.isDenied('u2', 'to1'), isTrue, reason: '다른 계정은 그대로');
      SessionEpoch.bump(reason: 'test logout');
      expect(TODeniedSessionCache.isDenied('u2', 'to1'), isFalse, reason: '세션 세대가 바뀌면 다시 확인');
      expect(TODeniedSessionCache.debugCount, 0, reason: '세대 변경 리스너가 동기로 비운다');
    });
  });

  // ═════════════════════════════════════════════════════════════════════
  group('F318-M 내 지원 권한 거절 카드', () {
    setUp(() {
      SessionEpoch.debugReset();
      TODeniedSessionCache.debugReset();
    });

    testWidgets('M1 확정 · 권한 거절 — 사실만 + 약속 카드(지원서 제목·시간·맥락) · 새로고침 약속 0', (t) async {
      await _pump(t, _reads([_app(id: 'a1', status: AppStatus.confirmed, workDate: _dayOffset(2))],
          lookup: (_) async => const TOLookup.denied()));
      expect(_hasPart(t, '$_kDeniedFact · 내 지원은 그대로예요'), isTrue);
      expect(_has(t, 'QA 공고'), isTrue, reason: '지원서 snapshot 제목');
      expect(_hasPart(t, '10:00~11:00'), isTrue, reason: '지원서 약속 시간');
      expect(_hasPart(t, '출근 예정이에요'), isTrue, reason: '맥락 행(약속) 유지');
      expect(_hasPart(t, '새로고침'), isFalse, reason: '권한 거절에는 복구 약속 0');
      expect(_hasPart(t, '공고 정보를 불러오지 못했어요'), isFalse);
      expect(_hasPart(t, '삭제'), isFalse, reason: '삭제라고 단정 0');
    });

    testWidgets('M2 계약 진행 중 · 권한 거절 — 서명 행동 유지', (t) async {
      final app = _app(id: 'a1', status: AppStatus.contractPending, workDate: _dayOffset(3));
      await _pump(t, _reads([app], lookup: (_) async => const TOLookup.denied(), contracts: [_pendingWorkerContract(app)]));
      expect(_hasPart(t, '계약서를 확인하고 서명해주세요'), isTrue);
      expect(_hasPart(t, _kDeniedFact), isTrue);
      expect(_hasPart(t, '새로고침'), isFalse);
    });

    testWidgets('M3 대기 · 권한 거절 — 간소 카드에 snapshot 이력(제목·근무일·시간·사업장·상태) + 사실만', (t) async {
      final wd = _dayOffset(2);
      await _pump(t, _reads([_app(id: 'a1', status: AppStatus.pending, workDate: wd)],
          lookup: (_) async => const TOLookup.denied()));
      expect(_has(t, 'QA 공고'), isTrue, reason: '제목 = 지원서 snapshot');
      expect(_hasPart(t, '${FormatHelper.formatDateKorean(wd)} · 10:00~11:00'), isTrue, reason: '근무일·시간 snapshot');
      final sub = _texts(t).firstWhere((s) => s.startsWith('QA 사업장 · '), orElse: () => '');
      expect(sub, endsWith(' · $_kDeniedFact'), reason: '사업장 · 상태 · 사실');
      expect(_hasPart(t, '새로고침'), isFalse, reason: '간소 카드 경로도 복구 약속 0');
      expect(_hasPart(t, '공고 정보를 불러오지 못했어요'), isFalse);
      expect(_has(t, '삭제된 공고'), isFalse);
    });

    testWidgets('M4 일시 실패 — 재시도 안내 유지(간소 · 확정 두 경로)', (t) async {
      await _pump(t, _reads([
        _app(id: 'a1', status: AppStatus.pending, workDate: _dayOffset(2), toId: 'toP'),
        _app(id: 'a2', status: AppStatus.confirmed, workDate: _dayOffset(3), toId: 'toC'),
      ], lookup: (_) async => const TOLookup.failed()));
      expect(_hasPart(t, ' · 새로고침하면 다시 보여요'), isTrue);
      expect(_hasPart(t, '공고를 불러오지 못했어요 · 내 지원은 그대로예요'), isTrue);
      expect(_hasPart(t, _kDeniedFact), isFalse);
    });

    testWidgets('M5 권한 거절 id — 같은 세션 재진입 재조회 0 · 세션 변경/명시 새로고침이면 다시 확인 · 다시 읽히면 정상 카드', (t) async {
      final calls = <String>[];
      var answer = const TOLookup.denied();
      Future<TOLookup> lookup(String id) async {
        calls.add(id);
        return answer;
      }

      final apps = [_app(id: 'a1', status: AppStatus.pending, workDate: _dayOffset(2))];
      await _pump(t, _reads(apps, lookup: lookup));
      expect(calls, ['to1']);
      expect(_hasPart(t, _kDeniedFact), isTrue);

      // 같은 세션 — 화면을 새로 연다(새 State).
      await _pump(t, _reads(apps, lookup: lookup));
      expect(calls, ['to1'], reason: '세션 기억 — 매 진입 재조회 0');
      expect(_hasPart(t, _kDeniedFact), isTrue, reason: '기억으로도 같은 사실 안내');

      // 세션 세대 변경(로그아웃→재로그인 등) — 다시 확인한다.
      SessionEpoch.bump(uid: _kUid, reason: 'test new session');
      await _pump(t, _reads(apps, lookup: lookup));
      expect(calls, ['to1', 'to1']);

      // 명시적 새로고침 — 다시 확인한다. 이번에는 권한이 돌아왔다(정상 공고).
      answer = TOLookup.found(_to());
      final rf = t.widget<RefreshIndicator>(find.byType(RefreshIndicator).first);
      await rf.onRefresh();
      await _frames(t, 10);
      expect(calls, ['to1', 'to1', 'to1']);
      expect(_hasPart(t, _kDeniedFact), isFalse);
      expect(_has(t, 'QA 공고(현재)'), isTrue, reason: '권한이 돌아오면 지금 공고로 그린다');
      expect(TODeniedSessionCache.isDenied(_kUid, 'to1'), isFalse);
    });
  });

  // ═════════════════════════════════════════════════════════════════════
  group('F318-D 장기 확정 종료 배지', () {
    for (final c in const [
      (n: 2, label: '종료 D-2'),
      (n: 0, label: '종료 D-Day'), // [B6 · 2026-12-07] '오늘 종료' 사본 → DdayText
      (n: 10, label: '종료 D-10'),
      (n: 30, label: '종료 D-30'),
      (n: -1, label: '만료'),
    ]) {
      testWidgets('D${c.n} 종료일까지 ${c.n}일 → "${c.label}"(숫자 · 분기 그대로)', (t) async {
        await _pump(t, _reads([
          _app(
              id: 'L1',
              status: AppStatus.confirmed,
              workDate: _dayOffset(-10),
              applicationType: AppType.longTerm,
              workEndDate: _dayOffset(c.n)),
        ], lookup: (_) async => TOLookup.found(_to())));
        expect(find.text(c.label), findsOneWidget);
        expect(find.text('D-${c.n}'), findsNothing, reason: '뜻 없는 D-N 단독 표기 0');
        expect(find.text('D-Day'), findsNothing);
      });
    }
  });

  // ═════════════════════════════════════════════════════════════════════
  group('F318-H 홈 날짜 — 라벨 = 일자별 명단 reader 날짜 = D', () {
    const days = ['2026-12-03', '2026-03-08', '2026-11-01', '2026-01-01', '2026-12-31', '2027-02-28'];
    const wd = ['월', '화', '수', '목', '금', '토', '일'];

    for (final ymd in days) {
      test('H1 $ymd — 선택 D 가 D 로 조회 · 표시', () {
        final civil = homeCivilDayOfYmd(ymd)!;
        final y = civil.year, m = civil.month, d = civil.day;
        final kstMidnight = DateTime.utc(y, m, d).subtract(const Duration(hours: 9));
        final dialogDay = homeDialogDay(civil);
        // 일자별 명단(DayApplicantsDialog) 이 받는 값 — canonical KST 자정.
        expect(dialogDay.toUtc(), kstMidnight);
        expect(dialogDay.isUtc, isFalse, reason: '저장 DATE_ONLY(Timestamp.toDate)와 같은 local 표현');
        // reader: day-range 조회(회차·지원·확정·초대·근태 창)
        final (s, e) = FormatHelper.kstDayRange(dialogDay);
        expect(s.toUtc(), kstMidnight);
        expect(e.toUtc(), kstMidnight.add(const Duration(days: 1)));
        // reader: 당일 판정 · 날짜 키 · 제목 날짜 · 주 범위
        expect(FormatHelper.toKstDate(dialogDay), DateTime.utc(y, m, d));
        expect(FormatHelper.toKstDateKey(dialogDay), ymd);
        expect(FormatHelper.formatDateLong(dialogDay), startsWith('$y년 $m월 $d일'));
        final civilWd = DateTime.utc(y, m, d).weekday;
        expect(WeekHelper.weekStart(dialogDay), DateTime.utc(y, m, d).subtract(Duration(days: civilWd - 1)));
        // 다가오는 근무 라벨 — 같은 instant 를 포맷(내일이 아닌 날)
        final now = DateTime.utc(2025, 6, 1); // 어느 날짜와도 '내일' 이 아니다
        expect(homeFutureDateLabel(ymd, now), '$m/$d (${wd[civilWd - 1]})');
        expect(homeFutureDateLabel(ymd, now), FormatHelper.formatDate(dialogDay), reason: '라벨 = 명단이 여는 날');
      });
    }

    test('H2 내일 · 형식 오류', () {
      // KST 2026-12-02 23:30 = 14:30Z
      final now = DateTime.utc(2026, 12, 2, 14, 30);
      expect(homeFutureDateLabel('2026-12-03', now), '내일');
      expect(homeFutureDateLabel('2026-12-04', now), '12/4 (금)');
      expect(homeFutureDateLabel('bad', now), 'bad');
      expect(homeCivilDayOfYmd('2026-1x-03'), isNull);
    });

    test('H3 오늘 경로 — 오늘 근무일 키(toKstDate) → 명단 날짜 = KST 오늘(자정 직후 · 직전)', () {
      for (final now in [
        DateTime.utc(2026, 12, 2, 15, 10), // KST 12/3 00:10
        DateTime.utc(2026, 12, 3, 14, 50), // KST 12/3 23:50
      ]) {
        final todayKey = FormatHelper.toKstDate(now);
        final dialogDay = homeDialogDay(todayKey);
        expect(FormatHelper.toKstDateKey(dialogDay), '2026-12-03');
        expect(FormatHelper.kstDayRange(dialogDay).$1, FormatHelper.kstDayRange(now).$1);
      }
    });

    test('H4 예전 식 반례 기록 — local 자정 DateTime(y,m,d) 은 UTC+10 이상에서 D−1', () {
      final off = DateTime.now().timeZoneOffset;
      final oldLabel = FormatHelper.formatDate(DateTime(2026, 12, 3));
      final oldRangeKey = FormatHelper.toKstDateKey(FormatHelper.kstDayRange(DateTime(2026, 12, 3)).$1);
      print('F318-H4 offset=$off oldLabel=$oldLabel oldRangeDay=$oldRangeKey '
          'newLabel=${homeFutureDateLabel('2026-12-03', DateTime.utc(2025))} '
          'newRangeDay=${FormatHelper.toKstDateKey(FormatHelper.kstDayRange(homeDialogDay(homeCivilDayOfYmd('2026-12-03')!)).$1)}');
      if (off >= const Duration(hours: 10)) {
        expect(oldLabel, '12/2 (수)', reason: '감사318 반례 재현');
        expect(oldRangeKey, '2026-12-02');
      } else {
        expect(oldLabel, '12/3 (목)');
      }
    });
  });

  // ═════════════════════════════════════════════════════════════════════
  group('F318-B 관리자 홈 묶음 세션 세대', () {
    final hub = AdminHomeBundleHub.instance;
    late String? authUid;
    late Completer<Map<String, dynamic>> bundle;
    late Map<String, dynamic> lastPayload;
    late int calls;

    setUp(() {
      hub.debugReset();
      SessionEpoch.debugReset();
      SessionEpoch.observeAuthUid('o1');
      authUid = 'o1';
      calls = 0;
      bundle = Completer<Map<String, dynamic>>();
      hub.debugUid = () => authUid;
      hub.debugCall = (p) {
        calls++;
        lastPayload = p;
        return bundle.future;
      };
    });
    tearDown(() => hub.debugReset());

    AdminHomeRoundRequest req({String uid = 'o1'}) => AdminHomeRoundRequest(
          uid: uid,
          day: DateTime.utc(2026, 12, 3),
          businessIds: const ['b1'],
          sections: const {'summary'},
        );
    Map<String, dynamic> reply({String forUid = 'o1'}) => {
          'version': 1,
          'uid': forUid,
          'generation': lastPayload['generation'],
          'sections': {'summary': {'ok': true, 'data': 'S-o1'}},
        };

    Future<({Object? value, Object? error})> take(List<String> log) async {
      try {
        final v = await hub.takeOr<String>('summary',
            path: const ['summary'],
            matches: (r) => true,
            parse: (d) => d as String,
            direct: () async {
              log.add('direct:$authUid');
              return 'direct';
            });
        return (value: v, error: null);
      } catch (e) {
        return (value: null, error: e);
      }
    }

    test('B0 같은 세션 — 묶음 값(회귀 0)', () async {
      hub.begin(req());
      final log = <String>[];
      final f = take(log);
      bundle.complete(reply());
      final r = await f;
      expect(r.value, 'S-o1');
      expect(log, isEmpty);
    });

    test('B1 기다리는 중 로그아웃(세대↑) → 옛 응답 반환 0 · 새 계정 direct 0', () async {
      hub.begin(req());
      final log = <String>[];
      final f = take(log);
      SessionEpoch.bump(reason: 'logout start');
      authUid = null;
      expect(hub.debugHasRound, isFalse, reason: '세대가 오르는 순간 회차를 버린다');
      bundle.complete(reply());
      final r = await f;
      expect(r.error, isA<ReadBundleSessionChanged>());
      expect(log, isEmpty);
    });

    test('B2 같은 uid 새 세션(로그아웃→같은 계정 재로그인) → 옛 응답 반환 0', () async {
      hub.begin(req());
      final log = <String>[];
      final f = take(log);
      SessionEpoch.bump(reason: 'logout start');
      SessionEpoch.observeAuthUid('o1');
      bundle.complete(reply());
      final r = await f;
      expect(r.error, isA<ReadBundleSessionChanged>());
      expect(log, isEmpty);
    });

    test('B3 세대 그대로 uid 만 바뀜(방어) → 도착 응답 버림 · 반환 0', () async {
      hub.begin(req());
      final log = <String>[];
      final f = take(log);
      authUid = 'o2';
      bundle.complete(reply());
      final r = await f;
      expect(r.error, isA<ReadBundleSessionChanged>());
      expect(log, isEmpty);
    });

    test('B4 end(홈 dispose) 뒤 기다리던 소비 → 닫힌 회차 값 0 · 같은 세션 원래 호출', () async {
      hub.begin(req());
      final log = <String>[];
      final f = take(log);
      hub.end();
      bundle.complete(reply());
      final r = await f;
      expect(r.value, 'direct');
      expect(log, ['direct:o1']);
    });

    test('B5 세션 변경 뒤 꺼냄 → 회차 없음 · 지금 세션 원래 호출', () async {
      hub.begin(req());
      SessionEpoch.bump(uid: 'o2', reason: 'switch');
      authUid = 'o2';
      final log = <String>[];
      final r = await take(log);
      expect(r.value, 'direct');
      expect(log, ['direct:o2']);
    });

    test('B6 요청 uid ≠ 지금 인증 uid → 회차를 열지 않는다(호출 0 · 원래 경로)', () async {
      authUid = 'o2';
      hub.begin(req(uid: 'o1'));
      expect(calls, 0);
      expect(hub.debugHasRound, isFalse);
      final log = <String>[];
      final r = await take(log);
      expect(r.value, 'direct');
    });
  });

  // ═════════════════════════════════════════════════════════════════════
  group('F318-R 읽기 묶음 파생 결과 fnEpoch', () {
    final hub = ReadBundleHub.instance;
    late Completer<Map<String, dynamic>> bundle;
    late Map<String, dynamic> lastPayload;

    setUp(() {
      hub.debugReset();
      SessionEpoch.debugReset();
      SessionEpoch.observeAuthUid('A');
      bundle = Completer<Map<String, dynamic>>();
      hub.debugUid = () => 'A';
      hub.debugCall = (fn, p) {
        if (fn == 'callableGetReadBundle') {
          lastPayload = p;
          return bundle.future;
        }
        return Future.value({'individual': fn});
      };
    });
    tearDown(() => hub.debugReset());

    const item = ReadBundleItem('callableGetApplicationsByBiz', {'businessId': 'b1'});
    const derived = [ReadBundleDerived('users:b1', 'workforceUsers', {'businessId': 'b1'}, fromItems: [item])];
    Map<String, dynamic> reply() => {
          'version': 1,
          'uid': 'A',
          'generation': lastPayload['generation'],
          'results': {
            'i0': {'ok': true, 'data': {'rows': 'old'}},
            'd0': {'ok': true, 'data': {'users': {'w1': {'name': 'n'}}}},
          },
        };

    Future<({List<String> injected, Map<String, Map<String, dynamic>> arrived})> run(
        void Function() between) async {
      final injected = <String>[];
      final h = hub.prefetch([item], derived: derived, onDerived: (m) => injected.addAll(m.keys));
      between();
      bundle.complete(reply());
      final arrived = await h.arrived;
      h.release();
      return (injected: injected, arrived: arrived);
    }

    test('R1 무효화 없음 → 파생 주입(회귀 0)', () async {
      final r = await run(() {});
      expect(r.injected, ['users:b1']);
      expect(r.arrived.keys, ['users:b1']);
    });

    test('R2 출발 뒤 원천(명단) 무효화 → 파생 주입 0 · arrived 에도 없음', () async {
      final r = await run(() => hub.invalidate(['callableGetApplicationsByBiz']));
      expect(r.injected, isEmpty);
      expect(r.arrived, isEmpty);
    });

    test('R3 출발 뒤 파생 fn 자체 무효화 → 주입 0', () async {
      final r = await run(() => hub.invalidate(['workforceUsers']));
      expect(r.injected, isEmpty);
    });

    test('R4 상관없는 이름 무효화 → 주입 그대로', () async {
      final r = await run(() => hub.invalidate(['getMyMonthlyAttendances']));
      expect(r.injected, ['users:b1']);
    });
  });
}
