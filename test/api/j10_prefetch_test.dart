// [R6-C2 · J10 · 2026-12-05] 첫 진입 읽기 묶음 1회(계약 탭 · 미발송 · 공고 탭 flex 슬롯 · 업무 유형) — 판정 §A J10 확인 조건.
//   · J10-1 개별=묶음: 계약서 목록 한 페이지 · 미발송 · 업무 유형이 묶음으로 받아도 개별 호출과 같은 값(같은 인자 맵 한 곳).
//   · J10-2 부분 실패: flexSlotsView 공고별 실패(not-found · unavailable · resource-exhausted)는 빈 목록이 아니다 —
//           그 공고만 빠져 기존 직접 읽기로 간다 · ok 공고는 Timestamp 복원된 원자료 그대로.
//   · J10-3 구 서버: 새 항목을 묶음 전체 invalid-argument 로 거절해도 앱은 정상 — 계약·미발송은 기존 개별 호출,
//           flex · 업무 유형은 '미리 받지 않음'(개별로 부르지 않음 · 직접 읽기로).
//   · J10-4 항목 실패: 업무 유형 permission-denied(서버 인가가 규칙보다 좁다) · truncated = 직접 읽기(null) — 빈 목록 0.
//   · J10-5 S1/세션 폐기: 기다리는 사이 세션이 바뀌면 옛 loader 는 ReadBundleSessionChanged 로 끝나고
//           새 계정으로 원래 호출을 대신 보내지 않는다(개별 호출 0).
import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'package:ALfit/api/alfit_api.dart';
import 'package:ALfit/models/core/to_model.dart';
import 'package:ALfit/services/contract_service.dart';
import 'package:ALfit/services/firestore_service.dart';
import 'package:ALfit/services/read_bundle_hub.dart';
import 'package:ALfit/services/session_epoch.dart';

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

Map<String, dynamic> _ts(int sec) => {'_seconds': sec, '_nanoseconds': 0};

/// 서버 handler 응답(개별 endpoint 와 묶음 항목이 **같은 함수**를 부른다 — T2 계약).
Map<String, dynamic> _server(String fn, Map data) => switch (fn) {
      'callableGetContractsByBiz' => {
          'contracts': [
            for (final id in ['c1', 'c2', 'c3'].take((data['limit'] as int?) ?? 3))
              {'id': id, 'businessId': data['businessId'], 'status': data['status'] ?? 'pending_employer'},
          ],
        },
      'callableGetUnsentApplicationsByBiz' => {'applications': <Object>[]},
      'workTypesView' => {
          'workTypes': [
            {'id': 'wt1', 'name': '피킹', 'icon': 'box', 'displayOrder': 0, 'isActive': true, 'createdAt': _ts(1780000000)},
            {'id': 'wt2', 'name': '포장', 'icon': 'box', 'displayOrder': 1, 'isActive': true, 'createdAt': _ts(1780000000)},
          ],
          'truncated': false,
        },
      'flexSlotsView' => {
          'results': {
            for (final t in (data['toIds'] as List).cast<String>())
              t: switch (t) {
                't-ok' => {
                    'ok': true,
                    'slots': [
                      {'id': 's1', 'date': _ts(1790000000), 'status': 'OPEN'},
                      {'id': 's2', 'date': _ts(1790086400), 'status': 'OPEN'},
                    ],
                    'probeFull': false,
                  },
                't-down' => {'ok': false, 'code': 'unavailable'},
                't-many' => {'ok': false, 'code': 'resource-exhausted'},
                _ => {'ok': false, 'code': 'not-found'}, // 없는 공고 · 다른 사업장 공고(존재 노출 0)
              },
          },
        },
      _ => throw FirebaseFunctionsException(code: 'not-found', message: 'no such fn $fn'),
    };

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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final hub = ReadBundleHub.instance;
  late List<String> bundleCalls; // 묶음 함수 왕복(항목 이름 목록)
  late List<String> directCalls; // 개별 호출(허브 개별 대체 + 창구 직접)
  late String serverMode; // new · old(새 항목 거절) · missing(묶음 함수 없음)
  late Map<String, Map<String, dynamic>> itemOverride; // 항목별 응답 바꾸기
  Completer<void>? gate; // 묶음 응답을 붙잡아 두기(세션 폐기 시험)

  setUpAll(() {
    FirebasePlatform.instance = _FakeCore();
  });

  setUp(() {
    hub.debugReset();
    ApiTransport.instance.debugReset();
    bundleCalls = [];
    directCalls = [];
    serverMode = 'new';
    itemOverride = {};
    gate = null;
    hub.debugUid = () => 'admin1';
    hub.debugCall = (fn, payload) async {
      if (fn != 'callableGetReadBundle') {
        directCalls.add(fn);
        return _server(fn, payload);
      }
      final items = (payload['items'] as List).cast<Map>();
      bundleCalls.addAll(items.map((it) => '${it['fn']}'));
      if (serverMode == 'missing') throw FirebaseFunctionsException(code: 'not-found', message: 'x');
      if (serverMode == 'old' &&
          items.any((it) => const {
                'callableGetContractsByBiz',
                'callableGetUnsentApplicationsByBiz',
                'flexSlotsView',
                'workTypesView',
              }.contains(it['fn']))) {
        // 구 서버 srvReadBundle: 허용 목록 밖 항목 → 요청 전체 거절.
        throw FirebaseFunctionsException(code: 'invalid-argument', message: '묶을 수 없는 항목입니다.');
      }
      final g = gate;
      if (g != null) await g.future;
      return {
        'version': 1,
        'uid': 'admin1',
        'generation': payload['generation'],
        'results': {
          for (final it in items)
            it['k']: itemOverride['${it['fn']}'] ??
                {'ok': true, 'data': _server('${it['fn']}', Map.from(it['data'] as Map))},
        },
      };
    };
    ApiTransport.instance.debugInvoker = (fn, data, timeout) async {
      directCalls.add(fn);
      return _server(fn, Map.from(data as Map? ?? const {}));
    };
  });

  group('J10-1 개별=묶음', () {
    test('계약서 목록 한 페이지 — 첫 진입 묶음 값 = 개별 호출 값 · 묶음 1왕복 · 개별 0', () async {
      final svc = ContractService();
      final req = ContractService.contractsPageParams('biz1', pageSize: 2);
      expect(req, {'businessId': 'biz1', 'limit': 3}, reason: '화면 첫 페이지와 같은 인자 맵(pageSize+1)');
      final h = AlfitApi.instance.readBundle.prefetch([
        AlfitApi.instance.contract.getContractsByBizItem(req),
        AlfitApi.instance.application.getUnsentApplicationsByBizItem({'businessId': 'biz1'}),
      ]);
      final viaBundle = await svc.getByBusinessPaged('biz1', pageSize: 2);
      final unsentViaBundle = await FirestoreService().getUnsentApplicationsByBusiness('biz1');
      await h.arrived;
      h.release();
      expect(bundleCalls, ['callableGetContractsByBiz', 'callableGetUnsentApplicationsByBiz']);
      expect(directCalls, isEmpty, reason: '미리 받은 값을 꺼냈으면 개별 호출 0');

      final direct = await svc.getByBusinessPaged('biz1', pageSize: 2);
      expect(directCalls, ['callableGetContractsByBiz']);
      expect((viaBundle.hasMore, viaBundle.lastDocId, viaBundle.items.length),
          (direct.hasMore, direct.lastDocId, direct.items.length));
      expect(viaBundle.hasMore, isTrue);
      expect(viaBundle.lastDocId, 'c2');
      expect(unsentViaBundle, isEmpty);
    });

    test('업무 유형 — 묶음 값이 활성 · 순서 그대로 모델로', () async {
      final h = AlfitApi.instance.readBundle
          .prefetch([AlfitApi.instance.posting.workTypesViewItem(BusinessFirestore.workTypesViewParams('biz1'))]);
      final wts = await FirestoreService().workTypesFromPrefetch('biz1');
      h.release();
      expect(wts?.map((w) => w.id).toList(), ['wt1', 'wt2']);
      expect(directCalls, isEmpty);
    });

    test('미리 받지 않았으면 업무 유형 꺼내기 = null(직접 읽기) · 서버 호출 0', () async {
      expect(await FirestoreService().workTypesFromPrefetch('biz1'), isNull);
      expect(bundleCalls, isEmpty);
      expect(directCalls, isEmpty);
    });
  });

  group('J10-2 flex 부분 실패', () {
    test('공고별 실패는 빠진다(빈 목록 아님) · ok 공고는 Timestamp 복원 원자료 · 묶음 1왕복', () async {
      final pre = await FirestoreService().prefetchFlexSlotsView({
        'biz1': ['t-ok', 't-down', 't-many', 't-other-biz'],
      });
      expect(bundleCalls, ['flexSlotsView']);
      expect(directCalls, isEmpty);
      expect(pre.keys, ['t-ok'], reason: 'unavailable · resource-exhausted · not-found 공고는 직접 읽기로');
      expect(pre['t-ok']!.map((d) => d.id).toList(), ['s1', 's2']);
      expect(pre['t-ok']!.first.data['date'], isA<Timestamp>());

      // 소비: loadFlexSlots 는 미리 받은 원자료를 직접 읽기 대신 쓴다(Firestore 접근 0 — 대역 없이 통과).
      final loaded = await FirestoreService().loadFlexSlots('t-ok', masterTO: _to('t-ok'), prefetched: pre['t-ok']);
      expect(loaded.slotDates.length, 2);
    });

    test('사업장 둘 · 공고 41 → 항목 3(공고 40 상한) · 한 묶음', () async {
      final many = [for (var i = 0; i < 41; i++) 't$i'];
      await FirestoreService().prefetchFlexSlotsView({'biz1': many, 'biz2': ['t-ok']});
      expect(bundleCalls, ['flexSlotsView', 'flexSlotsView', 'flexSlotsView']);
    });

    test('항목 전체 실패(permission-denied) = 빈 맵(전부 직접 읽기) · 오류를 빈 목록으로 접지 않음', () async {
      itemOverride['flexSlotsView'] = {'ok': false, 'code': 'permission-denied'};
      final pre = await FirestoreService().prefetchFlexSlotsView({'biz1': ['t-ok']});
      expect(pre, isEmpty);
    });

    test('상한 도달(probeFull · 501 건)은 그대로 넘겨 loadFlexSlots 가 기존처럼 초과로 거절한다', () async {
      itemOverride['flexSlotsView'] = {
        'ok': true,
        'data': {
          'results': {
            't-ok': {
              'ok': true,
              'slots': [for (var i = 0; i < kMaxFlexSlotsPerTO + 1; i++) {'id': 's$i', 'date': _ts(1790000000 + i)}],
              'probeFull': true,
            },
          },
        },
      };
      final pre = await FirestoreService().prefetchFlexSlotsView({'biz1': ['t-ok']});
      expect(pre['t-ok']!.length, kMaxFlexSlotsPerTO + 1);
      await expectLater(FirestoreService().loadFlexSlots('t-ok', masterTO: _to('t-ok'), prefetched: pre['t-ok']),
          throwsA(isA<FlexSlotOverflowException>()));
    });
  });

  group('J10-3 구 서버가 새 항목을 거절', () {
    test('계약·미발송 = 기존 개별 호출로 정상 · flex/업무 유형 = 미리 받지 않음(개별로 부르지 않음)', () async {
      serverMode = 'old';
      final h = AlfitApi.instance.readBundle.prefetch([
        AlfitApi.instance.contract.getContractsByBizItem(ContractService.contractsPageParams('biz1')),
        AlfitApi.instance.application.getUnsentApplicationsByBizItem({'businessId': 'biz1'}),
        AlfitApi.instance.posting.workTypesViewItem(BusinessFirestore.workTypesViewParams('biz1')),
      ]);
      final page = await ContractService().getByBusinessPaged('biz1');
      final wts = await FirestoreService().workTypesFromPrefetch('biz1');
      await h.arrived;
      h.release();
      expect(page.lastDocId, 'c3');
      expect(wts, isNull, reason: '직접 읽기로 — 빈 목록(업무 0)으로 말하지 않는다');
      expect(directCalls.toSet(), {'callableGetContractsByBiz', 'callableGetUnsentApplicationsByBiz'});
      expect(directCalls, isNot(contains('workTypesView')));

      final pre = await FirestoreService().prefetchFlexSlotsView({'biz1': ['t-ok']});
      expect(pre, isEmpty);
      expect(directCalls, isNot(contains('flexSlotsView')));
    });

    test('묶음 함수 자체가 없는 서버 — 같은 결과(개별 대체 · flex/업무 유형은 직접 읽기)', () async {
      serverMode = 'missing';
      final pre = await FirestoreService().prefetchFlexSlotsView({'biz1': ['t-ok']});
      expect(pre, isEmpty);
      final page = await ContractService().getByBusinessPaged('biz1');
      expect(page.lastDocId, 'c3');
    });
  });

  group('J10-4 업무 유형 항목 실패', () {
    for (final c in [
      ('permission-denied', {'ok': false, 'code': 'permission-denied'}),
      ('unavailable', {'ok': false, 'code': 'unavailable'}),
      ('truncated', {
        'ok': true,
        'data': {'workTypes': <Object>[], 'truncated': true},
      }),
      ('모양 어긋남', {
        'ok': true,
        'data': {'workTypes': 'x'},
      }),
    ]) {
      test('${c.$1} → null(직접 읽기) · 빈 목록 0', () async {
        itemOverride['workTypesView'] = Map<String, dynamic>.from(c.$2);
        final h = AlfitApi.instance.readBundle
            .prefetch([AlfitApi.instance.posting.workTypesViewItem(BusinessFirestore.workTypesViewParams('biz1'))]);
        expect(await FirestoreService().workTypesFromPrefetch('biz1'), isNull);
        h.release();
        expect(directCalls, isNot(contains('workTypesView')));
      });
    }
  });

  group('J10-5 세션 폐기', () {
    test('flex 묶음을 기다리는 사이 세션이 바뀌면 옛 loader 종료 · 개별/직접 대체 0', () async {
      gate = Completer<void>();
      final f = FirestoreService().prefetchFlexSlotsView({'biz1': ['t-ok']});
      await Future<void>.delayed(Duration.zero);
      SessionEpoch.bump(reason: 'J10 시험 — 계정 전환');
      gate!.complete();
      await expectLater(f, throwsA(isA<ReadBundleSessionChanged>()));
      expect(directCalls, isEmpty);
    });

    test('계약서 목록을 기다리는 사이 세션이 바뀌면 ReadBundleSessionChanged · 새 계정으로 다시 부르지 않음', () async {
      gate = Completer<void>();
      final h = AlfitApi.instance.readBundle
          .prefetch([AlfitApi.instance.contract.getContractsByBizItem(ContractService.contractsPageParams('biz1'))]);
      final f = ContractService().getByBusinessPaged('biz1');
      await Future<void>.delayed(Duration.zero);
      SessionEpoch.bump(reason: 'J10 시험 — 로그아웃');
      gate!.complete();
      await expectLater(f, throwsA(isA<ReadBundleSessionChanged>()));
      h.release();
      expect(directCalls, isEmpty);
    });

    test('업무 유형을 기다리는 사이 세션이 바뀌면 그대로 던진다(직접 읽기로 접지 않음)', () async {
      gate = Completer<void>();
      final h = AlfitApi.instance.readBundle
          .prefetch([AlfitApi.instance.posting.workTypesViewItem(BusinessFirestore.workTypesViewParams('biz1'))]);
      final f = FirestoreService().workTypesFromPrefetch('biz1');
      await Future<void>.delayed(Duration.zero);
      SessionEpoch.bump(reason: 'J10 시험 — 같은 UID 새 세션');
      gate!.complete();
      await expectLater(f, throwsA(isA<ReadBundleSessionChanged>()));
      h.release();
    });
  });
}
