// [A2 CALL · 2026-12-03] 서버 호출 창구 단위 시험 — 호출 경로 1개 · 묶음 경유 · 세션 폐기 · 계측 이름 · 응답 꼴 · 무효화.
import 'dart:io';

import 'package:ALfit/api/alfit_api.dart';
import 'package:ALfit/services/read_bundle_hub.dart';
import 'package:ALfit/services/session_epoch.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final t = ApiTransport.instance;
  final hub = ReadBundleHub.instance;
  final api = AlfitApi.instance;
  late List<String> invoked; // 창구 직접 호출 (이름|시간초)
  late List<String> hubCalls; // 허브 호출 이름
  late List<String> perf;
  late List<Map<String, dynamic>> bundleItems;
  Object? Function(String fn, Object? data)? reply;
  bool bundleMissing = false;
  void Function()? duringBundle;

  setUp(() {
    hub.debugReset();
    t.debugReset();
    invoked = [];
    hubCalls = [];
    perf = [];
    bundleItems = [];
    reply = null;
    bundleMissing = false;
    duringBundle = null;
    hub.debugUid = () => 'u1';
    t.debugPerfSink = (e, c) => perf.add('$e|$c');
    t.debugInvoker = (fn, data, timeout) async {
      invoked.add('$fn|${timeout.inSeconds}');
      final r = reply;
      return r == null ? {'fn': fn, 'data': data} : r(fn, data);
    };
    hub.debugCall = (fn, payload) async {
      hubCalls.add(fn);
      if (fn == 'callableGetReadBundle') {
        if (bundleMissing) throw FirebaseFunctionsException(code: 'not-found', message: 'x');
        final items = (payload['items'] as List).cast<Map>();
        bundleItems.addAll(items.map((m) => Map<String, dynamic>.from(m)));
        await Future<void>.delayed(Duration.zero); // 응답 대기 중(takeOr 가 슬롯을 집은 뒤)에 세션이 바뀌게
        duringBundle?.call();
        return {
          'version': 1,
          'uid': 'u1',
          'generation': payload['generation'],
          'results': {
            for (final it in items) it['k']: {'ok': true, 'data': {'bundled': it['fn']}},
          },
        };
      }
      return {'individual': fn};
    };
  });

  tearDown(() {
    hub.debugReset();
    t.debugReset();
  });

  group('[A2-T1] 호출 경로 1개', () {
    test('lib/api 안의 httpsCallable 은 api_transport.dart 한 곳뿐', () {
      final hits = <String>[];
      for (final e in Directory('lib/api').listSync(recursive: true)) {
        if (e is! File || !e.path.endsWith('.dart')) continue;
        final code = e.readAsLinesSync().map((l) => l.contains('//') ? l.substring(0, l.indexOf('//')) : l).join('\n');
        final n = RegExp(r'httpsCallable\s*\(').allMatches(code).length;
        if (n > 0) hits.add('${e.path.replaceAll('\\', '/')}:$n');
      }
      expect(hits, ['lib/api/api_transport.dart:1']);
    });

    test('모든 명세 함수가 같은 경로로 — 이름 · 명세 시간 한도(직접 호출)', () async {
      for (final f in ApiFns.all) {
        invoked.clear();
        await t.call(f, {'k': 1}, viaBundle: false);
        expect(invoked, ['${f.directName}|${f.timeoutSec}'], reason: f.name);
      }
    });

    test('영역 메서드 → 같은 경로 · 인자 그대로 · 호출부 시간 한도 우선', () async {
      final r = await api.attendance.checkIn({'a': 1});
      expect(invoked, ['callableCheckIn|${ApiFns.callableCheckIn.timeoutSec}']);
      expect(r, {'fn': 'callableCheckIn', 'data': {'a': 1}});
      invoked.clear();
      // [12-06 FSM B3] 쓰기는 호출부가 더 짧게 줘도 명세(서버 처리 창) 아래로 줄지 않는다 — 더 길게는 그대로 우선.
      await api.wage.markTransferredBatch(null, const ApiCallOptions(timeout: Duration(seconds: 7)));
      expect(invoked, ['callableMarkTransferredBatch|${ApiFns.callableMarkTransferredBatch.timeoutSec}']);
      invoked.clear();
      await api.wage.markTransferredBatch(null, const ApiCallOptions(timeout: Duration(seconds: 300)));
      expect(invoked, ['callableMarkTransferredBatch|300']);
      invoked.clear();
      // [R6-T1b J10 · 같은 뜻] callableCheckUsername 은 서버 export 삭제로 명세에서 빠졌다 — 같은 꼴(인자 없음 · 읽기 · 묶음 아님) 함수로.
      await api.auth.findUsername();
      expect(invoked, ['callableFindUsername|${ApiFns.callableFindUsername.timeoutSec}']);
    });
  });

  group('[A2-T2] 묶음 자동 경유', () {
    test('묶음 대상 읽기 → callableGetReadBundle 한 항목(같은 이름·인자) · 창구 직접 호출 0', () async {
      final r = await api.attendance.getAdminAttendances({'businessId': 'b1'});
      expect(r, {'bundled': 'callableGetAdminAttendances'});
      expect(hubCalls, ['callableGetReadBundle']);
      expect(bundleItems.single['fn'], 'callableGetAdminAttendances');
      expect(bundleItems.single['data'], {'businessId': 'b1'});
      expect(invoked, isEmpty);
    });

    test('미리 받은 같은 항목을 꺼낸다(새 묶음 0)', () async {
      final h = api.readBundle.prefetch([api.application.getMyApplicationsItem({'limit': 20})]);
      await h.arrived;
      hubCalls.clear();
      final r = await api.application.getMyApplications({'limit': 20});
      expect(r, {'bundled': 'callableGetMyApplications'});
      expect(hubCalls, isEmpty);
      expect(invoked, isEmpty);
    });

    test('viaBundle:false · 인자 한도 초과 → 직접 호출', () async {
      await api.attendance.getAdminAttendances({'b': 1}, const ApiCallOptions(viaBundle: false));
      expect(invoked, ['callableGetAdminAttendances|30']);
      invoked.clear();
      final big = {'uids': List.generate(600, (i) => 'uid_$i')};
      expect(ApiTransport.bundleFits(big), isFalse);
      await api.profile.getUsersBatch(big);
      expect(hubCalls, isEmpty);
      expect(invoked, ['callableGetUsersBatch|${ApiFns.callableGetUsersBatch.timeoutSec}']);
    });

    test('묶음 전용 이름(신분증 판정) — 묶음 항목 이름 idCardAccessBatchView · 구서버면 개별 대체 함수', () async {
      final r = await api.profile.idCardAccessBatchView({'ids': ['a']});
      expect(bundleItems.single['fn'], 'idCardAccessBatchView');
      expect(r, {'bundled': 'idCardAccessBatchView'});
      hub.debugReset();
      hub.debugUid = () => 'u1';
      hub.debugCall = (fn, payload) async {
        hubCalls.add(fn);
        if (fn == 'callableGetReadBundle') throw FirebaseFunctionsException(code: 'not-found', message: 'x');
        return {'individual': fn};
      };
      hubCalls.clear();
      final r2 = await api.profile.idCardAccessBatchView({'ids': ['b']});
      expect(hubCalls, ['callableGetReadBundle', 'callableCheckIdCardAccessBatch']);
      expect(r2, {'individual': 'callableCheckIdCardAccessBatch'});
    });

    test('묶음 대상이 아닌 이름은 prefetch 가 받지 않는다', () {
      expect(() => api.readBundle.prefetch([const ReadBundleItem('callableCheckIn', {})]), throwsArgumentError);
    });
  });

  group('[A2-T3] 세션이 바뀌면 결과 폐기', () {
    test('묶음 경유 읽기 — 응답 도착 전에 세션이 바뀌면 ReadBundleSessionChanged(새 계정으로 대신 호출 0)', () async {
      duringBundle = () => SessionEpoch.bump(uid: 'u1', reason: 'test');
      await expectLater(api.business.getMyBusiness(), throwsA(isA<ReadBundleSessionChanged>()));
      expect(invoked, isEmpty);
    });

    test('직접 읽기 — 도착 때 세션이 바뀌었으면 응답을 버린다', () async {
      reply = (fn, data) {
        SessionEpoch.bump(uid: 'u2', reason: 'test');
        return {'v': 1};
      };
      // [R6-T1b J10 · 같은 뜻] getContractsByBiz 는 이제 묶음 대상 — 직접 읽기(묶음 아님) 함수로 바꿔 같은 계약을 본다.
      await expectLater(api.contract.getEmployerSealReadiness({'businessId': 'b'}), throwsA(isA<ReadBundleSessionChanged>()));
    });

    test('쓰기 — 서버에 이미 반영됐으니 결과를 그대로 돌려준다', () async {
      reply = (fn, data) {
        SessionEpoch.bump(uid: 'u2', reason: 'test');
        return {'ok': true};
      };
      expect(await api.attendance.checkOut({'x': 1}), {'ok': true});
    });
  });

  group('[A2-T4] 계측 이름', () {
    test('직접 = PERF_API.call|<서버 이름> · 묶음 = PERF_TAB.call|<이름>/readBundle', () async {
      await api.attendance.checkIn({});
      await api.attendance.getAdminAttendances({'b': 2});
      expect(perf, ['PERF_API.call|callableCheckIn', 'PERF_TAB.call|callableGetAdminAttendances/readBundle']);
      expect(ApiTransport.perfEvent, 'PERF_API.call');
      expect(ApiTransport.bundlePerfCall('x'), 'x/readBundle');
    });
  });

  group('[A2-T5] 응답 꼴 · 오류 통과 · 무효화', () {
    test('null → 빈 맵 · Map → 얕은 변환 · 그 밖 → ApiUnexpectedShape(빈 값으로 바꾸지 않음)', () async {
      reply = (fn, data) => null;
      expect(await api.attendance.checkIn({}), <String, dynamic>{});
      reply = (fn, data) => {'n': {'x': 1}};
      expect((await api.attendance.checkIn({}))['n'], {'x': 1});
      reply = (fn, data) => [1, 2];
      await expectLater(api.attendance.checkIn({}), throwsA(isA<ApiUnexpectedShape>()));
    });

    test('서버 오류는 같은 예외 그대로', () async {
      final e = FirebaseFunctionsException(code: 'permission-denied', message: 'no');
      reply = (fn, data) => throw e;
      await expectLater(api.attendance.checkIn({}), throwsA(same(e)));
    });

    test('명세 invalidates — 성공 뒤 그 묶음 이름의 세대가 오른다 · 실패면 그대로', () async {
      final before = hub.debugFnEpoch('getMyMonthlyAttendances');
      await api.attendance.checkIn({});
      expect(hub.debugFnEpoch('getMyMonthlyAttendances'), before + 1);
      reply = (fn, data) => throw FirebaseFunctionsException(code: 'internal', message: 'x');
      await expectLater(api.attendance.checkIn({}), throwsA(isA<FirebaseFunctionsException>()));
      expect(hub.debugFnEpoch('getMyMonthlyAttendances'), before + 1);
    });
  });
}
