// [F317 · 2026-12-03 감사317 ①] 읽기 묶음 허브 · 이름 조회 캐시 — 세션 · 사업장 범위 · 도메인 무효화 국소 시험.
//
//   감사 프로브(audits/audit317-20261203/hub_session_probe.dart · cache_scope_invalidation_probe.dart)의 반례 순서를
//   실제 lib 소스 그대로(가짜 전송만) 옮겼다. Firebase 네트워크 0.
//
//   F317-SESSION   S1 A→B · S2 A→로그아웃 · S3 같은 uid 새 세션 · S4 release 중 지연 응답 · S5 묶음 실패 뒤 세션 전환 ·
//                  S6 일반 direct getUsersBatch 지연 저장 · S7 꺼낼 때 이미 바뀐 세션은 지금 세션 호출(기존 RBH-5 유지)
//   F317-USERS-SCOPE  U1 같은 U 의 B1 번호11 / B2 번호22 각각 유지(seed) · U2 다른 목적/세션/호출자 hit 0 ·
//                  U3 direct 저장도 사업장별
//   F317-INVALIDATION I1 월근태 선발송→invalidate→옛 응답→새 조회: 옛 값 반환·저장 0 · I2 기다리던 소비 중 무효화 ·
//                  I3 지원/계약/제안 · 관리자 변경 무효화가 허브 세대를 올린다
import 'dart:async';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'package:ALfit/controllers/workforce_controller.dart';
import 'package:ALfit/services/firestore_service.dart';
import 'package:ALfit/services/read_bundle_hub.dart';
import 'package:ALfit/services/session_epoch.dart';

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

void main() {
  final hub = ReadBundleHub.instance;
  late String? uid;
  late List<String> calls;
  late Completer<Map<String, dynamic>> bundle;
  late Map<String, dynamic> lastPayload;

  setUpAll(() async {
    FirebasePlatform.instance = _FakeCore();
    await Firebase.initializeApp();
  });

  setUp(() {
    hub.debugReset();
    SessionEpoch.debugReset();
    SessionEpoch.observeAuthUid('A'); // 앱 시작 자동 복원 = 첫 관측(세대 그대로)
    uid = 'A';
    calls = [];
    bundle = Completer<Map<String, dynamic>>();
    hub.debugUid = () => uid;
    hub.debugCall = (fn, p) {
      calls.add(fn);
      if (fn == 'callableGetReadBundle') {
        lastPayload = p;
        return bundle.future;
      }
      return Future.value({'individual': fn});
    };
    FirestoreService.debugCallerUid = () => uid;
    FirestoreService.debugUsersBatchCall = null;
    FirestoreService.debugMyMonthlyAttendancesCall = null;
    FirestoreService().clearCache();
  });

  tearDown(() {
    FirestoreService.debugCallerUid = null;
    FirestoreService.debugUsersBatchCall = null;
    FirestoreService.debugMyMonthlyAttendancesCall = null;
  });

  Map<String, dynamic> reply({String forUid = 'A', Map<String, dynamic>? results}) => {
        'version': 1,
        'uid': forUid,
        'generation': lastPayload['generation'],
        'results': results ??
            {
              'i0': {'ok': true, 'data': {'source': 'A-private'}},
              'd0': {'ok': true, 'data': {'users': {'w1': {'name': 'synthetic-A'}}}},
            },
      };

  const item = ReadBundleItem('callableGetApplicationsByBiz', {'businessId': 'b1'});
  const derived = [ReadBundleDerived('users:b1', 'workforceUsers', {'businessId': 'b1'}, fromItems: [item])];

  Future<Map<String, dynamic>> direct(String tag) async {
    calls.add('direct:$tag:$uid');
    return {'direct': tag, 'uid': uid};
  }

  /// 묶음 출발 → 소비 대기 → [switchSession] → 지연 응답 도착. 결과/예외 · 파생 callback 시점 uid 를 돌려준다.
  Future<({Object? result, Object? error, List<String?> derivedAt})> runDelayed(
      void Function(ReadBundleHandle h) switchSession,
      {String replyUid = 'A'}) async {
    final derivedAt = <String?>[];
    final h = hub.prefetch([item], derived: derived, onDerived: (_) => derivedAt.add(uid));
    final taken = hub.takeOr(item.fn, item.data, () => direct('apps'));
    switchSession(h);
    bundle.complete(reply(forUid: replyUid));
    Object? result;
    Object? error;
    try {
      result = await taken;
    } catch (e) {
      error = e;
    }
    await h.arrived;
    return (result: result, error: error, derivedAt: derivedAt);
  }

  group('F317-SESSION', () {
    test('S1 A→B — A 응답이 B 시점에 반환·파생 주입되지 않고, B 계정으로 원래 호출을 재생하지 않는다', () async {
      final r = await runDelayed((_) {
        uid = 'B';
        SessionEpoch.observeAuthUid('B');
      });
      expect(r.error, isA<ReadBundleSessionChanged>());
      expect(r.result, isNull);
      expect(r.derivedAt, isEmpty, reason: '파생(이름 캐시) 주입 0');
      expect(calls.where((c) => c.startsWith('direct')), isEmpty, reason: '새 계정 direct 재생 0');
    });

    test('S2 A→로그아웃 시작(동기 세대 증가) — 반환·주입 0 · 슬롯 즉시 비움', () async {
      final r = await runDelayed((_) {
        SessionEpoch.bump(reason: 'signOut'); // UserProvider.signOut 첫 줄과 같은 호출
        expect(hub.debugSlotCount, 0, reason: '세대가 오르는 순간 남은 슬롯 버림');
        uid = null;
        SessionEpoch.observeAuthUid(null); // 뒤이어 오는 auth null 이벤트는 추가 증가 0
      });
      expect(r.error, isA<ReadBundleSessionChanged>());
      expect(r.derivedAt, isEmpty);
      expect(calls.where((c) => c.startsWith('direct')), isEmpty);
    });

    test('S3 같은 uid 새 세션(로그아웃 → A 재로그인) — 옛 세션 응답 반환·주입 0', () async {
      final before = SessionEpoch.current;
      final r = await runDelayed((_) {
        SessionEpoch.bump(reason: 'signOut');
        uid = null;
        SessionEpoch.observeAuthUid(null);
        uid = 'A';
        SessionEpoch.observeAuthUid('A');
      });
      expect(SessionEpoch.current, before + 2, reason: '로그아웃 시작 1 + 재로그인 관측 1');
      expect(r.error, isA<ReadBundleSessionChanged>());
      expect(r.derivedAt, isEmpty);
      expect(calls.where((c) => c.startsWith('direct')), isEmpty);
    });

    test('S4 release(dispose) 중 지연 응답 — 파생 callback 0 · 기다리던 소비는 미리 받은 값 대신 원래 호출(같은 세션)', () async {
      final r = await runDelayed((h) => h.release());
      expect(r.derivedAt, isEmpty, reason: 'release 된 owner 의 callback 차단');
      expect(r.result, {'direct': 'apps', 'uid': 'A'});
      expect((r.result as Map).containsKey('source'), isFalse);
    });

    test('S5 묶음이 일시 실패한 사이 세션이 바뀌면 개별 대체 호출을 새 계정으로 보내지 않는다', () async {
      final h = hub.prefetch([item]);
      final taken = hub.takeOr(item.fn, item.data, () => direct('apps'));
      uid = 'B';
      SessionEpoch.observeAuthUid('B');
      bundle.completeError(FirebaseFunctionsException(code: 'unavailable', message: 'x'));
      await expectLater(taken, throwsA(isA<ReadBundleSessionChanged>()));
      await h.arrived;
      expect(calls, ['callableGetReadBundle'], reason: '개별 대체(callableGetApplicationsByBiz) 0 · direct 0');
    });

    test('S6 일반 direct getUsersBatch — 기다리는 사이 세션이 바뀌면 캐시에 저장하지 않는다(로그아웃 비우기 뒤 재충전 0)', () async {
      final svc = FirestoreService();
      final gate = Completer<Map<String, dynamic>>();
      var serverCalls = 0;
      FirestoreService.debugUsersBatchCall = (p) {
        serverCalls++;
        return serverCalls == 1 ? gate.future : Future.value({'users': {'w1': {'name': 'fresh', 'personNo': 1}}});
      };
      final pending = svc.getUsersBatch(['w1'], businessId: 'b1', purpose: FirestoreService.purposeWorkerDirectory);
      SessionEpoch.bump(reason: 'signOut');
      svc.clearCache(); // 로그아웃 정리
      SessionEpoch.observeAuthUid(null);
      SessionEpoch.observeAuthUid('A'); // 같은 계정 새 세션
      gate.complete({'users': {'w1': {'name': 'old-session', 'personNo': 9}}});
      await pending;
      final again = await svc.getUsersBatch(['w1'], businessId: 'b1', purpose: FirestoreService.purposeWorkerDirectory);
      expect(serverCalls, 2, reason: '옛 세션 응답은 캐시에 없다 → 새 세션은 다시 읽는다');
      expect(again['w1']!.name, 'fresh');
      // 같은 세션 안에서는 그대로 캐시(1시간) — 정상 경로 비용 증가 0
      await svc.getUsersBatch(['w1'], businessId: 'b1', purpose: FirestoreService.purposeWorkerDirectory);
      expect(serverCalls, 2);
    });

    test('S7 꺼낼 때 이미 바뀐 세션의 슬롯은 버리고 지금 세션의 원래 호출(기존 RBH-5 계약)', () async {
      final h = hub.prefetch([item]);
      bundle.complete(reply(results: {'i0': {'ok': true, 'data': {'source': 'A-private'}}}));
      await h.arrived;
      SessionEpoch.bump(reason: 'signOut');
      SessionEpoch.observeAuthUid(null);
      SessionEpoch.observeAuthUid('A');
      expect(await hub.takeOr(item.fn, item.data, () => direct('apps')), {'direct': 'apps', 'uid': 'A'});
    });

    test('S8 정상 경로 — 같은 세션이면 파생이 먼저 · 미리 받은 값 그대로(회귀 0)', () async {
      final r = await runDelayed((_) {});
      expect(r.derivedAt, ['A']);
      expect(r.result, {'source': 'A-private'});
      expect(calls, ['callableGetReadBundle']);
    });
  });

  group('F317-USERS-SCOPE', () {
    test('U1 같은 근로자 U 의 B1 번호11 · B2 번호22 — 다사업장 파생 선채움 뒤 각각 유지 · 서버 호출 0', () async {
      final svc = FirestoreService();
      var serverCalls = 0;
      FirestoreService.debugUsersBatchCall = (p) async {
        serverCalls++;
        return {'users': {}};
      };
      svc.seedUsersBatch({'U': {'name': 'u', 'personNo': 11}},
          businessId: 'B1', purpose: FirestoreService.purposeWorkerDirectory);
      svc.seedUsersBatch({'U': {'name': 'u', 'personNo': 22}},
          businessId: 'B2', purpose: FirestoreService.purposeWorkerDirectory);
      final b1 = await svc.getUsersBatch(['U'], businessId: 'B1', purpose: FirestoreService.purposeWorkerDirectory);
      final b2 = await svc.getUsersBatch(['U'], businessId: 'B2', purpose: FirestoreService.purposeWorkerDirectory);
      expect(b1['U']!.personNo, 11, reason: '감사 반례: 예전엔 마지막 B2 번호가 B1 도 덮었다');
      expect(b2['U']!.personNo, 22);
      expect(serverCalls, 0);
    });

    test('U2 다른 목적 · 다른 세션 · 다른 호출자 — hit 0(서버로 간다)', () async {
      final svc = FirestoreService();
      final asked = <String>[];
      FirestoreService.debugUsersBatchCall = (p) async {
        asked.add('${p['businessId']}|${p['purpose']}');
        return {'users': {'U': {'name': 'srv', 'personNo': 5}}};
      };
      svc.seedUsersBatch({'U': {'name': 'seed', 'personNo': 11}},
          businessId: 'B1', purpose: FirestoreService.purposeWorkerDirectory);
      // 다른 목적(applicantReview)
      final r1 = await svc.getUsersBatch(['U'], businessId: 'B1', purpose: FirestoreService.purposeApplicantReview);
      expect(r1['U']!.name, 'srv');
      // 전체본(목적 null)
      final r2 = await svc.getUsersBatch(['U'], businessId: 'B1');
      expect(r2['U']!.name, 'srv');
      // 다른 호출자(같은 세션 세대라도)
      uid = 'X';
      final r3 = await svc.getUsersBatch(['U'], businessId: 'B1', purpose: FirestoreService.purposeWorkerDirectory);
      expect(r3['U']!.name, 'srv');
      // 다른 세션(같은 호출자 A 재로그인)
      uid = 'A';
      SessionEpoch.bump(reason: 'signOut');
      SessionEpoch.observeAuthUid(null);
      SessionEpoch.observeAuthUid('A');
      final r4 = await svc.getUsersBatch(['U'], businessId: 'B1', purpose: FirestoreService.purposeWorkerDirectory);
      expect(r4['U']!.name, 'srv');
      expect(asked.length, 4, reason: '네 경우 모두 seed 칸을 쓰지 않았다');
    });

    test('U3 원래 호출 저장도 사업장별 — B1 응답(11)과 B2 응답(22)이 서로를 덮지 않는다', () async {
      final svc = FirestoreService();
      var serverCalls = 0;
      FirestoreService.debugUsersBatchCall = (p) async {
        serverCalls++;
        return {'users': {'U': {'name': 'u', 'personNo': p['businessId'] == 'B1' ? 11 : 22}}};
      };
      await svc.getUsersBatch(['U'], businessId: 'B1', purpose: FirestoreService.purposeWorkerDirectory);
      await svc.getUsersBatch(['U'], businessId: 'B2', purpose: FirestoreService.purposeWorkerDirectory);
      final b1 = await svc.getUsersBatch(['U'], businessId: 'B1', purpose: FirestoreService.purposeWorkerDirectory);
      final b2 = await svc.getUsersBatch(['U'], businessId: 'B2', purpose: FirestoreService.purposeWorkerDirectory);
      expect(b1['U']!.personNo, 11);
      expect(b2['U']!.personNo, 22);
      expect(serverCalls, 2, reason: '세 번째·네 번째는 각자 칸의 캐시');
    });
  });

  group('F317-INVALIDATION', () {
    Map<String, dynamic> attItems(String tag) => {
          'items': [
            {'id': tag, 'applicationId': 'app1', 'userId': 'A', 'businessId': 'b1', 'status': 'present',
             'workDate': {'_seconds': 1764687600, '_nanoseconds': 0},
             'createdAt': {'_seconds': 1764687600, '_nanoseconds': 0}},
          ],
        };

    test('I1 월근태 선발송 → 출퇴근 invalidate → 옛 응답 도착 → 새 조회: 옛 값 반환 0 · 캐시 저장 0', () async {
      final svc = FirestoreService();
      var serverCalls = 0;
      FirestoreService.debugMyMonthlyAttendancesCall = (req) async {
        serverCalls++;
        return attItems('AFTER_INVALIDATION');
      };
      final h = hub.prefetch([const ReadBundleItem('getMyMonthlyAttendances', {'year': 2026, 'month': 12})]);
      expect(hub.debugSlotCount, 1);
      svc.invalidateMyAttendanceCache('A'); // 출근 성공 경로(attendance_firestore checkIn)와 같은 호출
      expect(hub.debugSlotCount, 0, reason: '변경 전 슬롯을 같은 순간 버린다');
      final pending = svc.getMyMonthlyAttendances(userId: 'A', year: 2026, month: 12);
      bundle.complete(reply(results: {'i0': {'ok': true, 'data': attItems('BEFORE_INVALIDATION')}}));
      final first = await pending;
      await h.arrived;
      final second = await svc.getMyMonthlyAttendances(userId: 'A', year: 2026, month: 12);
      expect(first.single.id, 'AFTER_INVALIDATION', reason: '감사 반례: 예전엔 BEFORE_INVALIDATION 반환');
      expect(second.single.id, 'AFTER_INVALIDATION', reason: '캐시에도 변경 전 값 0');
      expect(serverCalls, 1, reason: '두 번째는 새 값 캐시');
    });

    test('I2 이미 슬롯을 꺼내 기다리던 조회 중 무효화 — 도착한 옛 값 대신 새로 읽고, 캐시에 두지 않는다', () async {
      final svc = FirestoreService();
      var serverCalls = 0;
      FirestoreService.debugMyMonthlyAttendancesCall = (req) async {
        serverCalls++;
        return attItems('FRESH_$serverCalls');
      };
      final h = hub.prefetch([const ReadBundleItem('getMyMonthlyAttendances', {'year': 2026, 'month': 11})]);
      final pending = svc.getMyMonthlyAttendances(userId: 'A', year: 2026, month: 11); // 슬롯을 꺼내 기다림
      svc.invalidateMyAttendanceCache('A');
      bundle.complete(reply(results: {'i0': {'ok': true, 'data': attItems('BEFORE_INVALIDATION')}}));
      final first = await pending;
      await h.arrived;
      expect(first.single.id, 'FRESH_1');
      final second = await svc.getMyMonthlyAttendances(userId: 'A', year: 2026, month: 11);
      expect(second.single.id, 'FRESH_2', reason: '출발 뒤 무효화된 응답은 캐시에 남지 않는다(기존 세대 검사)');
    });

    test('I3 지원/계약/제안 · 관리자 변경 무효화가 같은 허브 경계를 올린다(대조표 근거)', () {
      final svc = FirestoreService();
      const worker = ['callableGetMyApplications', 'getMyContracts', 'callableGetMyConfirmedReassignmentProposals'];
      final before = {for (final f in worker) f: hub.debugFnEpoch(f)};
      svc.invalidateMyApplicationsCache('A');
      for (final f in worker) {
        expect(hub.debugFnEpoch(f), before[f]! + 1, reason: f);
      }
      final adminBefore = {for (final f in WorkforceController.adminMutationReadFns) f: hub.debugFnEpoch(f)};
      WorkforceController.notifyDataChanged(origin: AdminMutationOrigin.values.first);
      for (final f in WorkforceController.adminMutationReadFns) {
        expect(hub.debugFnEpoch(f), adminBefore[f]! + 1, reason: f);
      }
      expect(hub.debugFnEpoch('getMyMonthlyAttendances'), 0, reason: '무관한 이름은 그대로');
    });

    test('I4 무효화 뒤 새로 출발한 미리 받기는 정상 사용(세대가 출발 때 묶인다)', () async {
      hub.invalidate(const ['getMyContracts']);
      const c = ReadBundleItem('getMyContracts', {'pageSize': 200});
      final h = hub.prefetch([c]);
      bundle.complete(reply(results: {'i0': {'ok': true, 'data': {'items': []}}}));
      await h.arrived;
      expect(await hub.takeOr(c.fn, c.data, () => direct('c')), {'items': []});
    });
  });
}
