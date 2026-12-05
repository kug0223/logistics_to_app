// [bundle7 · 2026-12-03] 감사317 §5 후보③(신분증 상태 판정 묶음 · 만료 정리 분리) · 감사318 §4 같은 꼴(공고 상세·근무 탭 TOLookup)
//   · B7-H  허브: 이미 미리 받은 항목은 viaBundle 이 새 묶음 없이 꺼낸다 · 구서버면 판정 전용 이름을 기존 개별 함수로 대체.
//   · B7-I  신분증: 묶음 판정 결과 = 같은 상태 문자열 · 만료가 있으면 개별 함수 비동기 1회(같은 실행 중복 0 · 실패면 다시) ·
//           개별 경로(직접 호출)면 정리 호출 0.
//   · B7-P  공고 상세: 권한 거절 = '현재 이 공고를 볼 수 없어요' + 돌아가기(네트워크·다시 시도 약속 0) · 일시 실패는 그대로.
//   · B7-W  근무 탭 컨트롤러: 권한 거절 = denied(목록 그대로) · 일시 실패 = failed · 예전 모양 대역 = 예전 그대로.
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ALfit/controllers/workforce_controller.dart';
import 'package:ALfit/models/core/to_model.dart';
import 'package:ALfit/models/core/user_model.dart';
import 'package:ALfit/models/ui/admin_to_list_ui_models.dart';
import 'package:ALfit/providers/notification_provider.dart';
import 'package:ALfit/providers/user_provider.dart';
import 'package:ALfit/screens/common/job_posting_reads.dart';
import 'package:ALfit/screens/common/job_posting_screen.dart';
import 'package:ALfit/services/firestore_service.dart';
import 'package:ALfit/services/read_bundle_hub.dart';
import 'package:ALfit/services/to_lookup.dart';
import 'package:ALfit/services/work_type_guide_resolver.dart';
import 'package:ALfit/screens/business_admin/dialogs/day_applicants_dialog.dart';
import 'package:ALfit/utils/format_helper.dart';
import 'package:ALfit/utils/id_card_helper.dart';
import 'package:ALfit/utils/week_helper.dart';
import 'support/visible_text.dart'; // [F2]

/// 묶음 항목의 빈 정상 응답(기존 endpoint 모양).
Map<String, dynamic> _emptyReplyOf(String fn) => switch (fn) {
      'callableGetApplicationsByBiz' => {'applications': <Object>[], 'hasMore': false},
      'callableGetAdminAttendances' => {'items': <Object>[], 'limitReached': false},
      'callableGetDayStaffingDetail' => {'rows': <Object>[]},
      _ => {'echo': fn},
    };

class _FakeApp extends Fake with MockPlatformInterfaceMixin implements FirebaseAppPlatform {
  @override
  String get name => defaultFirebaseAppName;
  @override
  FirebaseOptions get options => const FirebaseOptions(
      apiKey: 'k', appId: 'a', messagingSenderId: 's', projectId: 'p', storageBucket: 'b');
}

class _FakeCore extends FirebasePlatform with MockPlatformInterfaceMixin {
  @override
  FirebaseAppPlatform app([String name = defaultFirebaseAppName]) => _FakeApp();
  @override
  Future<FirebaseAppPlatform> initializeApp({String? name, FirebaseOptions? options}) async => _FakeApp();
  @override
  List<FirebaseAppPlatform> get apps => [_FakeApp()];
}

class _Applicant extends UserProvider {
  @override
  UserModel? get currentUser => UserModel(
        uid: 'u1',
        username: 'u1',
        name: '김근로',
        email: 'u1@alfit.local',
        role: UserRole.USER,
        accountStatus: 'active',
        createdAt: DateTime(2026, 1, 1),
      );
  @override
  bool get isSubAdmin => false;
  @override
  bool get isBusinessAdmin => false;
}

TOModel _to(String id) => TOModel(
      id: id,
      businessId: 'biz1',
      businessName: '테스트 사업장',
      type: 'contract',
      title: '공고 $id',
      creatorUID: 'uid1',
      status: 'ACTIVE',
      workDetails: const [],
      totalRequired: 1,
      totalConfirmed: 0,
      totalPending: 0,
      isPublished: true,
      publishMode: 'immediate',
      createdAt: DateTime(2026, 9, 1),
      statusUpdatedAt: DateTime(2026, 9, 1),
    );

Map<String, dynamic> _grant(String uid, String status, {String? reason}) => {
      'id': 'g_$uid',
      'requesterId': 'admin1',
      'targetUserId': uid,
      'status': status,
      'requestedAt': {'_seconds': 1764720000, '_nanoseconds': 0},
      'expiresAt': {'_seconds': 1900000000, '_nanoseconds': 0}, // 먼 미래(실제 시계 기준 유효)
      if (reason != null) 'unusableReason': reason,
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final hub = ReadBundleHub.instance;
  late List<String> calls;
  late List<List<String>> cleanups;
  late bool bundleMissing;
  late Map<String, dynamic> viewReply;

  setUpAll(() {
    FirebasePlatform.instance = _FakeCore();
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    hub.debugReset();
    IdCardExpiryCleanup.debugReset();
    calls = [];
    cleanups = [];
    bundleMissing = false;
    viewReply = {
      'requests': {
        'w1': _grant('w1', 'approved'),
        'w2': _grant('w2', 'expired'),
        'w3': _grant('w3', 'pending'),
        'w4': null,
      },
    };
    hub.debugUid = () => 'admin1';
    hub.debugCall = (fn, payload) async {
      calls.add(fn);
      if (fn == 'callableGetReadBundle') {
        if (bundleMissing) throw FirebaseFunctionsException(code: 'not-found', message: 'x');
        final items = (payload['items'] as List).cast<Map>();
        return {
          'version': 1,
          'uid': 'admin1',
          'generation': payload['generation'],
          'results': {
            for (final it in items)
              it['k']: it['fn'] == ReadBundleHub.idCardViewFn
                  ? {'ok': true, 'data': viewReply}
                  : {'ok': true, 'data': _emptyReplyOf('${it['fn']}')},
          },
        };
      }
      // 구서버 개별 대체 — 기존 개별 함수 이름으로 온다.
      return {...viewReply, 'individual': fn};
    };
    IdCardExpiryCleanup.debugCall = (req, uids) async => cleanups.add([req, ...uids]);
  });

  group('B7-H 허브', () {
    test('B7-H1 같은 이름·인자를 이미 미리 받고 있으면 viaBundle 은 새 묶음 없이 꺼낸다', () async {
      final data = {'requesterId': 'admin1', 'targetUserIds': ['w1', 'w2']};
      final h = hub.prefetch([
        const ReadBundleItem('callableGetDayStaffingDetail', {'businessId': 'b1', 'dateMs': 1}),
        ReadBundleItem(ReadBundleHub.idCardViewFn, data),
      ]);
      var directCalls = 0;
      final r = await hub.viaBundle(ReadBundleHub.idCardViewFn, {'targetUserIds': ['w1', 'w2'], 'requesterId': 'admin1'},
          () async {
        directCalls++;
        return {};
      });
      await h.arrived;
      h.release();
      expect(r, viewReply);
      expect(directCalls, 0);
      expect(calls, ['callableGetReadBundle'], reason: '묶음 1왕복 — viaBundle 이 두 번째 묶음을 보내지 않는다');
    });

    test('B7-H2 미리 받은 것이 없으면 예전처럼 단건 묶음(데워진 인스턴스)', () async {
      final r = await hub.viaBundle(ReadBundleHub.idCardViewFn, {'requesterId': 'admin1', 'targetUserIds': ['w1']},
          () async => {'direct': true});
      expect(r, viewReply);
      expect(calls, ['callableGetReadBundle']);
    });

    test('B7-H3 구서버(묶음 없음) — 판정 전용 이름은 기존 개별 callableCheckIdCardAccessBatch 로 대체', () async {
      bundleMissing = true;
      final h = hub.prefetch([ReadBundleItem(ReadBundleHub.idCardViewFn, const {'requesterId': 'admin1'})]);
      final r = await hub.takeOr(ReadBundleHub.idCardViewFn, const {'requesterId': 'admin1'}, () async => {'direct': true});
      await h.arrived;
      expect(calls, ['callableGetReadBundle', 'callableCheckIdCardAccessBatch']);
      expect(r['individual'], 'callableCheckIdCardAccessBatch');
      expect(ReadBundleHub.individualFnOf[ReadBundleHub.idCardViewFn], 'callableCheckIdCardAccessBatch');
    });
  });

  group('B7-I 신분증 판정 묶음 · 만료 정리', () {
    test('B7-I1 viaBundle — 상태 문자열 같음 · 만료(w2)만 개별 함수 1회 · 같은 실행 다시 열어도 0', () async {
      final svc = FirestoreService();
      final s1 = await IdCardHelper.loadStatusBatch(
          firestoreService: svc, requesterId: 'admin1', targetUserIds: ['w1', 'w2', 'w3', 'w4'], viaBundle: true);
      await Future<void>.delayed(Duration.zero);
      expect(s1, {'w1': 'approved', 'w2': 'expired', 'w3': 'pending', 'w4': 'none'});
      expect(cleanups, [
        ['admin1', 'w2']
      ]);
      expect(calls, ['callableGetReadBundle'], reason: '판정은 묶음으로만');
      final s2 = await IdCardHelper.loadStatusBatch(
          firestoreService: svc, requesterId: 'admin1', targetUserIds: ['w1', 'w2', 'w3', 'w4'], viaBundle: true);
      await Future<void>.delayed(Duration.zero);
      expect(s2, s1);
      expect(cleanups.length, 1, reason: '이미 보낸 (요청자, 대상)은 다시 보내지 않는다');
    });

    test('B7-I2 정리 실패 — 보낸 표시를 거둬 다음 열기에서 다시 보낸다', () async {
      var fail = true;
      IdCardExpiryCleanup.debugCall = (req, uids) async {
        cleanups.add([req, ...uids]);
        if (fail) throw StateError('x');
      };
      IdCardExpiryCleanup.afterView('admin1', viewReply['requests'] as Map<String, dynamic>);
      await Future<void>.delayed(Duration.zero);
      expect(IdCardExpiryCleanup.debugSentCount, 0);
      fail = false;
      IdCardExpiryCleanup.afterView('admin1', viewReply['requests'] as Map<String, dynamic>);
      await Future<void>.delayed(Duration.zero);
      expect(cleanups.length, 2);
      expect(IdCardExpiryCleanup.debugSentCount, 1);
      // 다른 요청자는 따로
      IdCardExpiryCleanup.afterView('admin2', viewReply['requests'] as Map<String, dynamic>);
      await Future<void>.delayed(Duration.zero);
      expect(cleanups.last, ['admin2', 'w2']);
    });

    test('B7-I3 구서버 개별 대체로 받은 결과도 같은 상태 문자열(개별 함수가 이미 정리했어도 중복 1회는 무해)', () async {
      bundleMissing = true;
      final s = await IdCardHelper.loadStatusBatch(
          firestoreService: FirestoreService(), requesterId: 'admin1', targetUserIds: ['w1', 'w2'], viaBundle: true);
      expect(s, {'w1': 'approved', 'w2': 'expired'});
      expect(calls, ['callableGetReadBundle', 'callableCheckIdCardAccessBatch']);
    });

    test('B7-I5 [R6 J14] 판정 읽기 실패 — 대상 모두 확인 불가(unknown) · 미요청(none)·요청 가능으로 접지 않음', () async {
      bundleMissing = true;
      final base = hub.debugCall!;
      hub.debugCall = (fn, payload) async {
        if (fn == 'callableCheckIdCardAccessBatch') {
          calls.add(fn);
          throw FirebaseFunctionsException(code: 'unavailable', message: 'x');
        }
        return base(fn, payload);
      };
      final s = await IdCardHelper.loadStatusBatch(
          firestoreService: FirestoreService(), requesterId: 'admin1', targetUserIds: ['w1', 'w2'], viaBundle: true);
      expect(s, {'w1': 'unknown', 'w2': 'unknown'});
      expect(s.values.where(IdCardHelper.isRequestable), isEmpty);
      expect(IdCardHelper.getStatusInfo('unknown').label, '신분증 확인 불가');
    });

    test('B7-I4 만료 없으면 정리 호출 0', () async {
      IdCardExpiryCleanup.afterView('admin1', {'w1': _grant('w1', 'approved'), 'w3': null});
      await Future<void>.delayed(Duration.zero);
      expect(cleanups, isEmpty);
    });
  });

  group('B7-D 업무별 현황 첫 병렬군 미리 받기', () {
    test('B7-D1 묶음 항목 6개 = 실제 읽기 경계가 보내는 이름·인자 — 경계 5종이 모두 묶음 1왕복에서 꺼낸다(개별 호출 0)', () async {
      for (final date in [DateTime(2026, 12, 3), DateTime(2026, 12, 6, 23, 30), DateTime.utc(2026, 12, 31, 15)]) {
        hub.debugReset();
        hub.debugUid = () => 'admin1';
        calls.clear();
        hub.debugCall = (fn, payload) async {
          calls.add(fn);
          final items = (payload['items'] as List).cast<Map>();
          return {
            'version': 1,
            'uid': 'admin1',
            'generation': payload['generation'],
            'results': {for (final it in items) it['k']: {'ok': true, 'data': _emptyReplyOf('${it['fn']}')}},
          };
        };
        final items = DayApplicantsDialog.firstEntryBundleItems('biz1', date);
        expect(items.length, 6);
        final h = hub.prefetch(items, perfCall: 'day/readBundle');
        final svc = FirestoreService();
        final (dayStart, _) = FormatHelper.kstDayRange(date);
        final r = await Future.wait<Object?>([
          svc.getDayStaffingDetail(businessId: 'biz1', dayStartMs: dayStart.millisecondsSinceEpoch),
          svc.fetchDayApplicantReviewRaw(date: date, businessId: 'biz1'),
          svc.getConfirmedWorkersByDateAndBusinessOrThrow(date: date, businessId: 'biz1'),
          svc.getAttendanceByDateWithLimit(businessId: 'biz1', date: date),
          svc.getWeeklyAttendanceByBusiness(
              businessId: 'biz1', weekStart: WeekHelper.weekStart(date), weekEnd: WeekHelper.weekEnd(date)),
        ]);
        await h.arrived;
        h.release();
        expect(calls, ['callableGetReadBundle'], reason: '$date — 개별 호출이 나가면 이름·인자가 어긋난 것');
        expect(hub.debugSlotCount, 0, reason: '$date — 6항목 모두 꺼냄(남은 슬롯 0)');
        expect(r.length, 5);
      }
    });
  });

  group('B7-W 근무 탭 컨트롤러 공고 단건', () {
    WorkforceController ctl(Future<TOLookup> Function(String) f) {
      final c = WorkforceController(
        loadTOLookup: f,
        loadSlots: (toId, {TOModel? masterTO}) async => (groupTOs: <TOItem>[], slotDates: <DateTime>[]),
      );
      c.seedItemsForTest([TOGroupItem(singleTO: _to('t1'))]);
      return c;
    }

    test('B7-W1 권한 거절 = denied · 목록 그대로', () async {
      final c = ctl((_) async => const TOLookup.denied());
      expect(await c.refreshGroup('t1'), TOGroupRefreshOutcome.denied);
      expect(c.items.single.id, 't1');
      c.dispose();
    });

    test('B7-W2 일시 실패 = failed · 문서 없음 = removed · 찾음 = refreshed', () async {
      final f = ctl((_) async => const TOLookup.failed());
      expect(await f.refreshGroup('t1'), TOGroupRefreshOutcome.failed);
      expect(f.items.length, 1);
      f.dispose();
      final m = ctl((_) async => const TOLookup.missing());
      expect(await m.refreshGroup('t1'), TOGroupRefreshOutcome.removed);
      m.dispose();
      final ok = ctl((_) async => TOLookup.found(_to('t1')));
      expect(await ok.refreshGroup('t1'), TOGroupRefreshOutcome.refreshed);
      ok.dispose();
    });

    test('B7-W3 예전 모양 대역(loadTO) — 못 읽음은 예전처럼 failed', () async {
      final c = WorkforceController(
        loadTO: (_) async => (to: null, failed: true),
        loadSlots: (toId, {TOModel? masterTO}) async => (groupTOs: <TOItem>[], slotDates: <DateTime>[]),
      );
      c.seedItemsForTest([TOGroupItem(singleTO: _to('t1'))]);
      expect(await c.refreshGroup('t1'), TOGroupRefreshOutcome.failed);
      c.dispose();
    });
  });

  group('B7-P 공고 상세 단건', () {
    Future<void> pump(WidgetTester tester, JobPostingReads reads) async {
      tester.view.physicalSize = const Size(390, 1600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MultiProvider(
        providers: [
          ChangeNotifierProvider<UserProvider>(create: (_) => _Applicant()),
          ChangeNotifierProvider<NotificationProvider>(create: (_) => NotificationProvider()),
        ],
        child: MaterialApp(home: JobPostingScreen(toId: 't1', reads: reads)),
      ));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    JobPostingReads reads({Future<TOLookup> Function(String)? lookup, bool legacyFailed = true}) => JobPostingReads(
          toOrFailure: (id) async => (to: null, failed: legacyFailed),
          toLookup: lookup,
          workDetails: (id) async => const [],
          businessById: (id) async => null,
          slots: (id, {bool visibleOnly = true}) async => const [],
          myApplications: (uid) async => const [],
          workTypeCatalog: (id) async => WorkTypeCatalog.empty,
          applicationOnce: (id) async => null,
        );

    testWidgets('B7-P1 권한 거절 — 사실만 · 네트워크/다시 시도 약속 0 · 돌아가기', (tester) async {
      await pump(tester, reads(lookup: (_) async => const TOLookup.denied()));
      expect(find.text('현재 이 공고를 볼 수 없어요'), findsOneWidget);
      expect(find.text('공고를 불러오지 못했습니다'), findsNothing);
      // [F2 · TLF-3 — 이 문구들은 TextLayout(U+2060)으로 그려질 수 있어 정확 finder 의 findsNothing 이 늘 참이 된다. 보이는 글자로]
      expect(findVisibleTextContaining('네트워크'), findsNothing);
      expect(find.text('다시 시도'), findsNothing);
      expect(findVisibleTextContaining('새로고침'), findsNothing);
      expect(find.text('돌아가기'), findsOneWidget);
      expect(findVisibleTextContaining('삭제'), findsNothing);
    });

    testWidgets('B7-P2 일시 실패 — 예전 그대로(불러오지 못함 · 네트워크 확인 · 다시 시도)', (tester) async {
      await pump(tester, reads(lookup: (_) async => const TOLookup.failed()));
      expect(find.text('공고를 불러오지 못했습니다'), findsOneWidget);
      expect(find.text('네트워크 상태를 확인한 뒤 다시 시도해주세요'), findsOneWidget);
      expect(find.text('다시 시도'), findsOneWidget);
      expect(find.text('현재 이 공고를 볼 수 없어요'), findsNothing);
    });

    testWidgets('B7-P3 이유 없는 예전 대역(toLookup null) — 못 읽음 = 예전 실패 화면', (tester) async {
      await pump(tester, reads());
      expect(find.text('공고를 불러오지 못했습니다'), findsOneWidget);
      expect(find.text('다시 시도'), findsOneWidget);
    });

    testWidgets('B7-P4 문서 없음 — 예전 그대로(찾을 수 없음 · 돌아가기)', (tester) async {
      await pump(tester, reads(lookup: (_) async => const TOLookup.missing(), legacyFailed: false));
      expect(find.text('공고를 찾을 수 없습니다'), findsOneWidget);
      expect(find.text('돌아가기'), findsOneWidget);
    });
  });
}
