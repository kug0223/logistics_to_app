// ignore_for_file: depend_on_referenced_packages
// [12-07 P5P6P7 후속 · 감사 P5P6P7_worker_flow_audit_1 §3·§4] 의미 시험 — 문자열 핀이 아니라 실제 경로를 돈다.
//   P57-1 확정 취소 성공 → 그 근무자 지원 mutation 세대 +1(거절·결과 모름은 0) · 내 지원 화면 실제 취소 흐름.
//   P5-2  홈 지원 조회 실패는 세대를 소비하지 않는다(다음 재노출이 다시 읽는다 · 성공 뒤엔 읽기 0).
//   P5-3  읽는 중 세대가 바뀌면 끝난 뒤 한 번만 다시 읽는다(보일 때만 · 연쇄 0 · polling 0).
//   P6-1  계약 화면 조회는 계정에 묶인다(옛 계정 응답·탭 캐시를 새 계정 화면에 쓰지 않는다).
//   P7-1  KST 앞날 단기 CONTRACT_PENDING 에도 '확정 취소'(계약 안내·다시 시도 보존 · 계약 조회 실패여도 열림).
//   P7-2  결과 모름 안내는 '다시 불러왔으니'(읽기 성공)를 단정하지 않는다.
//   서버 호출은 ApiTransport.debugInvoker 대역 — 실제 서버 쓰기 0.
import 'dart:async';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ALfit/api/alfit_api.dart';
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
import 'package:ALfit/screens/user/my_applications_reads.dart';
import 'package:ALfit/screens/user/my_applications_screen.dart';
import 'package:ALfit/screens/user/user_contracts_screen.dart';
import 'package:ALfit/screens/user/user_home_reads.dart';
import 'package:ALfit/screens/user/user_home_screen.dart';
import 'package:ALfit/screens/user/user_tab_scope.dart';
import 'package:ALfit/services/firestore_service.dart';
import 'package:ALfit/services/payroll_correction_service.dart';
import 'package:ALfit/services/tax_identity_service.dart';
import 'package:ALfit/utils/format_helper.dart';
import 'package:ALfit/utils/navigation_key.dart';
import 'package:ALfit/utils/server_reject_codes.dart' as rc;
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

/// 계정을 바꿀 수 있는 근로자 provider.
class _Worker extends UserProvider {
  _Worker(this.uid);
  String? uid;
  void switchTo(String? next) {
    uid = next;
    notifyListeners();
  }

  @override
  UserModel? get currentUser => uid == null
      ? null
      : UserModel(
          uid: uid!,
          username: uid!,
          name: 'QA 지원자',
          email: '$uid@alfit.local',
          role: UserRole.USER,
          homeRegion: const UserRegion(province: '경기도', city: '평택시'),
          accountStatus: 'active',
          createdAt: DateTime(2026, 1, 1),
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

Future<void> _pumps(WidgetTester t, [int n = 25]) async {
  for (var i = 0; i < n; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

// ─── 홈 대역 ─────────────────────────────────────────────────────────────

class _HomeServer {
  int generation = 0;
  int appReads = 0;
  bool failApps = false;
  Completer<void>? gate; // 있으면 지원 조회가 이걸 기다린다(진행 중 재현)

  UserHomeReads reads() => UserHomeReads(
        myContracts: (uid) async => const <EmploymentContractModel>[],
        myApplications: (uid) async {
          appReads++;
          final g = gate;
          if (g != null) await g.future;
          if (failApps) throw Exception('지원 조회 실패(대역)');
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
        applicationsRevision: (uid) => generation,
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
        ChangeNotifierProvider<UserProvider>(create: (_) => _Worker('u1')),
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
  await _pumps(t, 40);
}

Future<void> _setVisible(WidgetTester t, bool v) async {
  _visible.value = v;
  await _pumps(t, 30);
}

// ─── 내 지원 대역 ─────────────────────────────────────────────────────────

ApplicationModel _app(String id, String status, DateTime workDate, {String type = AppType.shortTerm}) => ApplicationModel(
      id: id,
      toId: 'to1',
      uid: 'u1',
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

class _MyAppsServer {
  _MyAppsServer(this.apps);
  List<ApplicationModel> apps;
  int listReads = 0;
  bool contractsFail = false;
  List<EmploymentContractModel> contracts = const [];

  MyApplicationsReads reads() => MyApplicationsReads(
        myApplicationsPaged: ({required String uid, required int pageSize, String? startAfterDocId}) async {
          listReads++;
          return {'items': apps, 'lastDocId': null, 'hasMore': false};
        },
        toOrFailure: (id) async => (to: _to(), failed: false),
        contractsByWorker: (uid) async {
          if (contractsFail) throw Exception('계약 조회 실패(대역)');
          return contracts;
        },
        autoExpirePending: (uid) async {},
        monthlyAttendances: ({required String userId, required int year, required int month}) async =>
            const <AttendanceModel>[],
        reviewById: (key) async => null,
        taxStatus: () async => const TaxIdentityStatus.unknown(),
      );
}

Future<void> _pumpMyApps(WidgetTester t, _MyAppsServer s) async {
  t.view.physicalSize = const Size(390, 2400);
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<UserProvider>(create: (_) => _Worker('u1')),
        ChangeNotifierProvider<NotificationProvider>(create: (_) => NotificationProvider()),
      ],
      child: MaterialApp(
        navigatorKey: navigatorKey, // 토스트가 실제로 뜨게
        home: MyApplicationsScreen(reads: s.reads(), clock: () => _clock),
      ),
    ),
  );
  await _pumps(t);
}

EmploymentContractModel _contract(String id, ContractStatus status, {String worker = 'u1', String biz = 'QA 사업장', String appId = 'a1'}) =>
    EmploymentContractModel(
      id: id,
      applicationId: appId,
      businessId: 'biz1',
      workerId: worker,
      isLongTerm: false,
      toId: 'to1',
      workDetailId: 'wd1',
      status: status,
      snapshot: ContractSnapshot(
          businessName: biz, businessNumber: '000-00-00000', businessAddress: '서울',
          ownerName: '사업주', workerName: '지원자', workType: 'QA 분류', workPlace: '서울', isLongTerm: false,
          contractStart: '2026-12-09', contractEnd: '2026-12-09', workDays: const [], startTime: '10:00', endTime: '11:00',
          breakMinutes: 0, wage: 12000, wageType: 'hourly', paymentMethod: '계좌이체', wagePaymentDay: 10, taxDeductionType: 'none'),
      createdAt: DateTime(2026, 12, 1),
    );

Map<String, dynamic> _wire(EmploymentContractModel c) => {...c.toMap(), 'id': c.id};

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({'tour_completed_user_home': true}));
  tearDown(ApiTransport.instance.debugReset);
  setUpAll(() async {
    initializeDateFormatting('ko');
    FirebasePlatform.instance = _FakeCore();
    await Firebase.initializeApp();
  });

  // ═══ P57-1 확정 취소 writer → 지원 mutation 세대 ═══════════════════════════
  group('P57-1 확정 취소 성공은 그 근무자의 지원 세대를 넘긴다', () {
    FirestoreService svc() => FirestoreService(); // Firebase 준비(setUpAll) 뒤에 만든다
    void answer(FutureOr<Object?> Function(String fn) f) =>
        ApiTransport.instance.debugInvoker = (fn, data, timeout) async => await f(fn);

    test('성공(본인 취소) → workerUid 세대 +1 · 다른 계정 세대 그대로', () async {
      final w0 = svc().myApplicationsGenerationOf('w-self');
      final o0 = svc().myApplicationsGenerationOf('w-other');
      answer((_) => {'workerUid': 'w-self', 'toId': 'to1', 'shouldApplyNoShowPenalty': false});
      final r = await svc().cancelConfirmedApplicationWithResult('a1');
      expect(r.success, isTrue);
      expect(svc().myApplicationsGenerationOf('w-self'), w0 + 1, reason: '홈·일자리 재노출이 이 세대 변경으로 다시 읽는다');
      expect(svc().myApplicationsGenerationOf('w-other'), o0);
    });

    test('성공(관리자 취소 응답 · 다른 근무자) → 응답의 workerUid 세대만 +1', () async {
      final w0 = svc().myApplicationsGenerationOf('w-target');
      answer((_) => {'workerUid': 'w-target', 'toId': 'to1', 'isAdminCancel': true});
      final r = await svc().cancelConfirmedApplicationWithResult('a2');
      expect(r.success, isTrue);
      expect(svc().myApplicationsGenerationOf('w-target'), w0 + 1);
    });

    test('서버 거절(failed-precondition) · 결과 모름(deadline-exceeded) · workerUid 없는 응답 → 세대 그대로', () async {
      final w0 = svc().myApplicationsGenerationOf('w-self');
      answer((_) => throw FirebaseFunctionsException(code: 'failed-precondition', message: '이미 출근한 근무예요'));
      expect((await svc().cancelConfirmedApplicationWithResult('a1')).success, isFalse);
      answer((_) => throw FirebaseFunctionsException(code: 'deadline-exceeded', message: 't'));
      final unknown = await svc().cancelConfirmedApplicationWithResult('a1');
      expect(unknown.outcomeUnknown, isTrue);
      answer((_) => {'toId': 'to1'});
      expect((await svc().cancelConfirmedApplicationWithResult('a1')).outcomeUnknown, isTrue);
      expect(svc().myApplicationsGenerationOf('w-self'), w0, reason: '취소가 확인되지 않으면 세대를 건드리지 않는다');
    });
  });

  // ═══ P5-2 · P5-3 홈 ═══════════════════════════════════════════════════════
  group('P5-2 실패한 갱신은 세대를 소비하지 않는다', () {
    testWidgets('재노출 갱신이 실패 → 같은 세대로 다시 보이면 다시 읽는다 → 성공 뒤엔 읽기 0', (t) async {
      final s = _HomeServer();
      await _pumpHome(t, s.reads());
      expect(s.appReads, 1);

      await _setVisible(t, false);
      s.generation++;
      s.failApps = true;
      await _setVisible(t, true);
      expect(s.appReads, 2, reason: '세대 변경 → 다시 읽기(실패)');

      await _setVisible(t, false);
      await _setVisible(t, true);
      expect(s.appReads, 3, reason: '실패는 소비가 아니다 — 같은 세대여도 다시 읽는다');

      s.failApps = false;
      await _setVisible(t, false);
      await _setVisible(t, true);
      expect(s.appReads, 4, reason: '아직 성공 전 — 다시 읽어 성공');

      await _setVisible(t, false);
      await _setVisible(t, true);
      expect(s.appReads, 4, reason: '성공으로 소비 — 같은 세대면 읽기 0');
    });

    testWidgets('첫 진입 실패 → 재노출 시 다시 읽는다(자동 재시도 루프 없음)', (t) async {
      final s = _HomeServer()..failApps = true;
      await _pumpHome(t, s.reads());
      expect(s.appReads, 1);
      await _pumps(t, 30);
      expect(s.appReads, 1, reason: '실패 직후 스스로 다시 읽지 않는다(polling 0)');
      s.failApps = false;
      await _setVisible(t, false);
      await _setVisible(t, true);
      expect(s.appReads, 2);
    });
  });

  group('P5-3 읽는 중 세대 변경은 끝난 뒤 한 번만 다시 읽는다', () {
    testWidgets('보이는 채 진행 중 세대 변경(+재노출) → 완료 뒤 1회 · 그 뒤 또 바뀌어도 연쇄 0', (t) async {
      final s = _HomeServer();
      await _pumpHome(t, s.reads());
      expect(s.appReads, 1);

      s.gate = Completer<void>();
      await _setVisible(t, false);
      s.generation++;
      await _setVisible(t, true); // 세대 변경 → 읽기 시작(진행 중)
      expect(s.appReads, 2);
      s.generation++; // 진행 중 다른 변경(예: 확정 취소)
      await _setVisible(t, false);
      await _setVisible(t, true); // 진행 중 재노출 — 건너뜀
      expect(s.appReads, 2, reason: '진행 중 재노출은 겹쳐 읽지 않는다');

      // 뒤이은 재조회도 진행 중에 세대가 또 바뀐다.
      final first = s.gate!;
      s.gate = Completer<void>();
      first.complete();
      await _pumps(t, 10);
      expect(s.appReads, 3, reason: '완료 뒤 세대 재검사 → 한 번 다시 읽는다');
      s.generation++;
      s.gate!.complete();
      s.gate = null;
      await _pumps(t, 30);
      expect(s.appReads, 3, reason: '뒤이은 재조회는 또 뒤이은 재조회를 걸지 않는다(연쇄 0)');

      await _setVisible(t, false);
      await _setVisible(t, true);
      expect(s.appReads, 4, reason: '남은 세대 차이는 다음 재노출이 읽는다');
    });

    testWidgets('진행 중 숨김 + 세대 변경 → 숨은 동안 읽기 0 · 다시 보일 때 1회', (t) async {
      final s = _HomeServer();
      await _pumpHome(t, s.reads());
      s.gate = Completer<void>();
      await _setVisible(t, false);
      s.generation++;
      await _setVisible(t, true);
      expect(s.appReads, 2);
      await _setVisible(t, false);
      s.generation++;
      s.gate!.complete();
      s.gate = null;
      await _pumps(t, 30);
      expect(s.appReads, 2, reason: '숨은 동안 network 0');
      await _setVisible(t, true);
      expect(s.appReads, 3);
    });

    testWidgets('진행 중 세대 그대로 → 완료 뒤 추가 읽기 0', (t) async {
      final s = _HomeServer();
      await _pumpHome(t, s.reads());
      s.gate = Completer<void>();
      await _setVisible(t, false);
      s.generation++;
      await _setVisible(t, true);
      await _setVisible(t, false);
      await _setVisible(t, true);
      s.gate!.complete();
      s.gate = null;
      await _pumps(t, 30);
      expect(s.appReads, 2);
    });

    testWidgets('진행 중 세대 변경 + 그 읽기 실패 → 자동 재조회 0(실패 루프 없음) · 다음 재노출이 읽는다', (t) async {
      final s = _HomeServer();
      await _pumpHome(t, s.reads());
      s.gate = Completer<void>();
      s.failApps = true;
      await _setVisible(t, false);
      s.generation++;
      await _setVisible(t, true);
      s.generation++;
      s.gate!.complete();
      s.gate = null;
      await _pumps(t, 30);
      expect(s.appReads, 2);
      s.failApps = false;
      await _setVisible(t, false);
      await _setVisible(t, true);
      expect(s.appReads, 3);
    });
  });

  // ═══ P6-1 계약 화면 계정 결속 ════════════════════════════════════════════
  group('P6-1 계약 화면 조회는 계정에 묶인다', () {
    Future<_Worker> pumpContracts(WidgetTester t, {Future<ApplicationModel?> Function(String)? appOnce}) async {
      t.view.physicalSize = const Size(390, 1600);
      t.view.devicePixelRatio = 1.0;
      addTearDown(t.view.reset);
      final p = _Worker('u1');
      await t.pumpWidget(MultiProvider(
        providers: [
          ChangeNotifierProvider<UserProvider>.value(value: p),
          ChangeNotifierProvider<NotificationProvider>(create: (_) => NotificationProvider()),
        ],
        child: MaterialApp(home: UserContractsScreen(applicationOnce: appOnce ?? (id) async => null)),
      ));
      return p;
    }

    testWidgets('조회 중 계정 전환 → 옛 계정 목록 폐기 · 새 계정으로 한 번 다시 읽는다', (t) async {
      final calls = <String>[];
      final firstGate = Completer<void>();
      String who = 'u1';
      ApiTransport.instance.debugInvoker = (fn, data, timeout) async {
        if (fn != 'getMyContracts') throw FirebaseFunctionsException(code: 'unavailable', message: fn);
        final asked = who; // 이 요청을 보낸 계정(대역 서버 관점)
        calls.add(asked);
        if (calls.length == 1) await firstGate.future;
        final biz = asked == 'u1' ? 'U1 옛 계정 사업장' : 'U2 새 계정 사업장';
        return {'items': [_wire(_contract('c-$asked', ContractStatus.pendingWorker, worker: asked, biz: biz))], 'hasMore': false};
      };
      final p = await pumpContracts(t);
      await _pumps(t, 3);
      expect(calls, ['u1']);

      who = 'u2';
      p.switchTo('u2');
      firstGate.complete();
      await _pumps(t, 20);
      expect(find.text('U1 옛 계정 사업장'), findsNothing, reason: '옛 계정 응답은 새 계정 화면에 두지 않는다');
      expect(calls, ['u1', 'u2'], reason: '새 계정으로 한 번 다시 읽는다');
      expect(find.text('U2 새 계정 사업장'), findsOneWidget);
    });

    testWidgets('계정 전환 뒤 탭 재방문 → 옛 계정 탭 캐시를 쓰지 않고 다시 읽는다', (t) async {
      final calls = <String>[];
      String who = 'u1';
      ApiTransport.instance.debugInvoker = (fn, data, timeout) async {
        final asked = who;
        calls.add('$asked:${(data as Map?)?['statusFilter'] ?? 'all'}');
        final biz = asked == 'u1' ? 'U1 옛 계정 사업장' : 'U2 새 계정 사업장';
        return {'items': [_wire(_contract('c-$asked', ContractStatus.completed, worker: asked, biz: biz, appId: 'a-$asked'))], 'hasMore': false};
      };
      final appReads = <String>[];
      final p = await pumpContracts(t, appOnce: (id) async {
        appReads.add(id);
        return null;
      });
      await _pumps(t, 10);
      expect(find.text('U1 옛 계정 사업장'), findsOneWidget);

      who = 'u2';
      p.switchTo('u2');
      await t.tap(find.text('서명 완료'));
      await _pumps(t, 10);
      await t.tap(find.text('전체'));
      await _pumps(t, 10);
      expect(find.text('U1 옛 계정 사업장'), findsNothing, reason: '옛 계정 탭 캐시를 새 계정에 보이지 않는다');
      expect(find.text('U2 새 계정 사업장'), findsOneWidget);
      expect(calls.where((c) => c == 'u2:all').length, 1, reason: '전체 탭을 새 계정으로 다시 읽었다');
      expect(appReads, containsAll(['a-u1', 'a-u2']), reason: '연결 지원서도 새 계정 것으로 다시 읽는다');
    });

    testWidgets('연결 지원서 읽는 중 계정 전환 → 옛 결과는 버린다(새 계정의 같은 계약 읽기에 섞이지 않음)', (t) async {
      String who = 'u1';
      ApiTransport.instance.debugInvoker = (fn, data, timeout) async => {
            'items': [_wire(_contract('c1', ContractStatus.completed, worker: who, biz: '공용 사업장', appId: 'a1'))],
            'hasMore': false,
          };
      final gates = <Completer<ApplicationModel?>>[];
      final p = await pumpContracts(t, appOnce: (id) {
        final c = Completer<ApplicationModel?>();
        gates.add(c);
        return c.future;
      });
      await _pumps(t, 10);
      expect(gates.length, 1, reason: 'u1 의 연결 지원서 읽기 진행 중');

      who = 'u2';
      p.switchTo('u2');
      await t.tap(find.text('서명 완료'));
      await _pumps(t, 10);
      expect(gates.length, 2, reason: '계정이 바뀌면 진행 중 표시를 버리고 새 계정으로 다시 읽는다');
      // 옛 계정 읽기가 늦게 '전부 취소'로 도착 — 새 계정 화면에 반영하면 안 된다.
      gates[0].complete(_app('a1', AppStatus.canceled, _day(2)).copyWith(uid: 'u2'));
      await _pumps(t, 5);
      expect(find.text('근무 취소'), findsNothing, reason: '옛 세대 결과는 폐기');
      gates[1].complete(null);
      await _pumps(t, 5);
      expect(find.text('근무 취소'), findsNothing);
    });
  });

  // ═══ P7-1 · P7-2 내 지원 ══════════════════════════════════════════════════
  group('P7-1 앞날 단기 CONTRACT_PENDING 확정 취소 진입', () {
    testWidgets('서명할 계약 · 앞날 → 서명 CTA 와 확정 취소가 함께 · 확인창까지', (t) async {
      final s = _MyAppsServer([_app('a1', AppStatus.contractPending, _day(2))])
        ..contracts = [_contract('c1', ContractStatus.pendingWorker)];
      await _pumpMyApps(t, s);
      expect(find.text('계약서를 확인하고 서명해주세요'), findsOneWidget, reason: '서명 CTA 보존');
      expect(find.text('확정 취소'), findsOneWidget);
      await t.tap(find.text('확정 취소'));
      await _pumps(t, 5);
      expect(find.byType(ConfirmCancelDialog), findsOneWidget, reason: '기존 확인창');
      await t.tap(find.text('돌아가기'));
      await _pumps(t, 5);
      expect(find.byType(ConfirmCancelDialog), findsNothing);
    });

    testWidgets('계약 조회 실패여도 열린다 · 다시 시도 문장 보존', (t) async {
      final s = _MyAppsServer([_app('a1', AppStatus.contractPending, _day(2))])..contractsFail = true;
      await _pumpMyApps(t, s);
      expect(find.text('계약 정보를 불러오지 못했어요. 다시 시도해주세요'), findsOneWidget);
      expect(find.text('확정 취소'), findsOneWidget, reason: '계약 조회 성공은 취소의 선행조건이 아니다');
    });

    testWidgets('관리자 서명 대기 · 계약 준비 중 모두 열린다', (t) async {
      final s = _MyAppsServer([
        _app('a1', AppStatus.contractPending, _day(2)),
        _app('a2', AppStatus.contractPending, _day(3)),
      ])..contracts = [_contract('c1', ContractStatus.pendingEmployer)];
      await _pumpMyApps(t, s);
      expect(find.text('확정 취소'), findsNWidgets(2));
    });

    testWidgets('오늘 · 지난 · 장기 CONTRACT_PENDING 에는 열지 않는다', (t) async {
      for (final a in [
        _app('t0', AppStatus.contractPending, _day(0)),
        _app('t1', AppStatus.contractPending, _day(-1)),
        _app('t2', AppStatus.contractPending, _day(2), type: AppType.longTerm),
      ]) {
        await _pumpMyApps(t, _MyAppsServer([a]));
        expect(find.text('확정 취소'), findsNothing, reason: a.id);
      }
    });

    testWidgets('확인 → 서버 성공 → 목록 다시 읽기 · 지원 세대 +1 · 성공 안내', (t) async {
      final s = _MyAppsServer([_app('a1', AppStatus.contractPending, _day(2))])
        ..contracts = [_contract('c1', ContractStatus.pendingWorker)];
      final sent = <String>[];
      ApiTransport.instance.debugInvoker = (fn, data, timeout) async {
        sent.add(fn);
        if (fn != 'callableCancelConfirmedApplication') return <String, dynamic>{}; // 화면의 다른 읽기(변경 제안 등)
        return {'workerUid': 'u1', 'toId': 'to1', 'shouldApplyNoShowPenalty': false};
      };
      final gen0 = FirestoreService().myApplicationsGenerationOf('u1');
      await _pumpMyApps(t, s);
      final reads0 = s.listReads;
      s.apps = [_app('a1', AppStatus.canceled, _day(2))];
      await t.tap(find.text('확정 취소'));
      await _pumps(t, 5);
      await t.tap(find.text('취소 진행'));
      await _pumps(t, 15);
      expect(sent.where((f) => f == 'callableCancelConfirmedApplication').length, 1, reason: '기존 callable 1회');
      expect(FirestoreService().myApplicationsGenerationOf('u1'), gen0 + 1);
      expect(s.listReads, greaterThan(reads0), reason: '실제 상태를 다시 읽는다');
      expect(find.text('확정이 취소되었습니다'), findsOneWidget);
      await _pumps(t, 30); // 토스트 타이머 정리
    });

    testWidgets('P7-2 결과 모름 → 다시 읽기 성공을 단정하지 않는 한 줄', (t) async {
      final s = _MyAppsServer([_app('a1', AppStatus.confirmed, _day(2))]);
      ApiTransport.instance.debugInvoker = (fn, data, timeout) async {
        if (fn != 'callableCancelConfirmedApplication') return <String, dynamic>{};
        throw FirebaseFunctionsException(code: 'deadline-exceeded', message: 't');
      };
      await _pumpMyApps(t, s);
      await t.tap(find.text('확정 취소'));
      await _pumps(t, 5);
      await t.tap(find.text('취소 진행'));
      await _pumps(t, 15);
      expect(find.text(rc.confirmCancelUnknownMessage), findsOneWidget);
      expect(find.textContaining('다시 불러왔'), findsNothing);
      await _pumps(t, 30);
    });
  });

  test('P7-2 결과 모름 문구 — 다시 읽기 성공 단정 0 · 관리자 결과판도 같은 문구', () {
    for (final m in [rc.confirmCancelUnknownMessage, rc.confirmCancelUnknownReloadedMessage, const rc.ConfirmCancelResult.unknown().adminToast]) {
      expect(m.contains('다시 불러왔'), isFalse, reason: m);
      expect(m.contains('확인하지 못했어요'), isTrue, reason: '실패로 단정하지 않고 결과 모름을 말한다');
    }
  });
}
