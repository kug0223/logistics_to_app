// [bundle3 · 2026-12-02] 읽기 묶음 허브(ReadBundleHub) — 같은 이름·인자 한 번 꺼내기 · 구서버 대체 · 오류 의미 보존.
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ALfit/services/read_bundle_hub.dart';

void main() {
  final hub = ReadBundleHub.instance;
  late List<String> calls;
  late Map<String, dynamic> Function(Map<String, dynamic> payload) bundleReply;
  late bool bundleMissing;

  setUp(() {
    hub.debugReset();
    calls = [];
    bundleMissing = false;
    hub.debugUid = () => 'u1';
    bundleReply = (p) {
      final items = (p['items'] as List).cast<Map>();
      return {
        'version': 1,
        'uid': 'u1',
        'generation': p['generation'],
        'results': {
          for (final it in items)
            it['k']: it['fn'] == 'denied'
                ? {'ok': false, 'code': 'permission-denied', 'message': 'no'}
                : it['fn'] == 'flaky'
                    ? {'ok': false, 'code': 'internal'}
                    : it['fn'] == 'workforceUsers'
                        ? {'ok': true, 'data': {'users': {'w1': {'name': 'A'}}}}
                        : {'ok': true, 'data': {'echo': it['fn'], 'arg': it['data']}},
        },
      };
    };
    hub.debugCall = (fn, payload) async {
      calls.add(fn);
      if (fn == 'callableGetReadBundle') {
        if (bundleMissing) throw FirebaseFunctionsException(code: 'not-found', message: 'x');
        return bundleReply(payload);
      }
      return {'echo': fn, 'arg': payload, 'individual': true};
    };
  });

  Future<Map<String, dynamic>> direct(String fn) async {
    calls.add('direct:$fn');
    return {'direct': fn};
  }

  test('RBH-1 같은 이름·인자(키 순서 무관)면 묶음 결과를 한 번 꺼내고, 두 번째는 원래 호출', () async {
    final h = hub.prefetch([const ReadBundleItem('a', {'x': 1, 'y': 'z'})]);
    await h.arrived;
    final r1 = await hub.takeOr('a', {'y': 'z', 'x': 1}, () => direct('a'));
    expect(r1['echo'], 'a');
    final r2 = await hub.takeOr('a', {'x': 1, 'y': 'z'}, () => direct('a'));
    expect(r2['direct'], 'a');
    expect(calls, ['callableGetReadBundle', 'direct:a']);
  });

  test('RBH-2 인자가 다르면 원래 호출 · release 뒤에는 남은 항목을 쓰지 않는다', () async {
    final h = hub.prefetch([const ReadBundleItem('a', {'x': 1}), const ReadBundleItem('b', {})]);
    await h.arrived;
    expect((await hub.takeOr('a', {'x': 2}, () => direct('a')))['direct'], 'a');
    h.release();
    expect(hub.debugSlotCount, 0);
    expect((await hub.takeOr('b', {}, () => direct('b')))['direct'], 'b');
  });

  test('RBH-3 확정 오류(권한)는 같은 code 로 던지고, 일시 오류는 원래 호출로 다시', () async {
    final h = hub.prefetch([const ReadBundleItem('denied', {}), const ReadBundleItem('flaky', {})]);
    await h.arrived;
    await expectLater(hub.takeOr('denied', {}, () => direct('denied')),
        throwsA(isA<FirebaseFunctionsException>().having((e) => e.code, 'code', 'permission-denied')));
    expect((await hub.takeOr('flaky', {}, () => direct('flaky')))['direct'], 'flaky');
  });

  test('RBH-4 구서버(not-found) — 이 실행은 동시 개별 호출로 미리 받고 다음부터 묶음을 부르지 않는다', () async {
    bundleMissing = true;
    final h = hub.prefetch([const ReadBundleItem('a', {}), const ReadBundleItem('b', {'k': 1})]);
    await h.arrived;
    expect(hub.debugSupported, false);
    expect((await hub.takeOr('b', {'k': 1}, () => direct('b')))['individual'], true);
    calls.clear();
    final h2 = hub.prefetch([const ReadBundleItem('c', {})]);
    await h2.arrived;
    expect(calls, ['c'], reason: '묶음 재시도 0');
  });

  test('RBH-5 다른 계정 응답 · 계정 바뀐 뒤 꺼내기 → 원래 호출', () async {
    bundleReply = (p) => {'version': 1, 'uid': 'other', 'generation': p['generation'], 'results': {}};
    final h = hub.prefetch([const ReadBundleItem('a', {})]);
    await h.arrived;
    expect((await hub.takeOr('a', {}, () => direct('a')))['direct'], 'a');
    bundleReply = (p) => {
          'version': 1, 'uid': 'u1', 'generation': p['generation'],
          'results': {'i0': {'ok': true, 'data': {'v': 1}}},
        };
    final h2 = hub.prefetch([const ReadBundleItem('a', {})]);
    await h2.arrived;
    hub.debugUid = () => 'u2';
    expect((await hub.takeOr('a', {}, () => direct('a')))['direct'], 'a');
  });

  test('RBH-6 파생 결과는 항목을 꺼내는 쪽보다 먼저 onDerived 로 온다', () async {
    final order = <String>[];
    const src = ReadBundleItem('callableGetApplicationsByBiz', {'businessId': 'b1'});
    final h = hub.prefetch([src],
        derived: [const ReadBundleDerived('users:b1', 'workforceUsers', {'businessId': 'b1'}, fromItems: [src])],
        onDerived: (d) => order.add('derived:${d.keys.join(',')}'));
    final taken = hub.takeOr(src.fn, src.data, () => direct(src.fn)).then((_) => order.add('taken'));
    await h.arrived;
    await taken;
    expect(order, ['derived:users:b1', 'taken']);
  });

  test('RBH-7 미리 받기 없음 · 묶음 전체 실패 → 원래 호출(빈 값 합성 0)', () async {
    expect((await hub.takeOr('a', {}, () => direct('a')))['direct'], 'a');
    hub.debugCall = (fn, p) async {
      calls.add(fn);
      if (fn == 'callableGetReadBundle') throw FirebaseFunctionsException(code: 'unavailable', message: 'x');
      throw FirebaseFunctionsException(code: 'unavailable', message: 'x');
    };
    final h = hub.prefetch([const ReadBundleItem('a', {})]);
    await h.arrived;
    expect((await hub.takeOr('a', {}, () => direct('a')))['direct'], 'a');
    expect(hub.debugSupported, isNull, reason: '일시 실패는 구서버로 단정하지 않는다');
  });

  test('RBH-8 viaBundle — 묶음 함수로 단건을 보내 같은 응답 · 구서버 확인 뒤에는 바로 원래 호출', () async {
    final r = await hub.viaBundle('p', {'pageSize': 30}, () => direct('p'));
    expect(r['echo'], 'p');
    expect(r['arg'], {'pageSize': 30});
    expect(calls, ['callableGetReadBundle']);
    expect(hub.debugSlotCount, 0, reason: '남는 항목 0');
    bundleMissing = true;
    calls.clear();
    final r2 = await hub.viaBundle('p', {'pageSize': 30}, () => direct('p'));
    expect(r2['individual'], true, reason: '첫 구서버 확인 회차는 동시 개별 호출 결과');
    calls.clear();
    final r3 = await hub.viaBundle('p', {'pageSize': 30}, () => direct('p'));
    expect(r3['direct'], 'p');
    expect(calls, ['direct:p']);
  });

  test('RBH-9 individualFallback:false — 구서버면 미리 받지 않고 원래 호출(개별 선발송 0)', () async {
    bundleMissing = true;
    final h = hub.prefetch([const ReadBundleItem('a', {}), const ReadBundleItem('b', {})], individualFallback: false);
    await h.arrived;
    expect(calls, ['callableGetReadBundle']);
    expect((await hub.takeOr('a', {}, () => direct('a')))['direct'], 'a');
    calls.clear();
    final h2 = hub.prefetch([const ReadBundleItem('c', {})], individualFallback: false);
    await h2.arrived;
    expect(calls, isEmpty, reason: '구서버 확인 뒤 묶음·개별 선발송 0');
  });
}
