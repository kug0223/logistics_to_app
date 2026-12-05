// [N3R · 판정303r A1] 앱 토큰 등록/해제 — 기기 세션(sessionId · 단조 sessionSeq)을 싣고, 서버가 수락 순서를 정한다.
//
//   303r 앱 반례(A303R-APP-01): 해제가 '한 칸' 진행 등록만 기다려 (1) 상한 뒤 늦게 끝난 등록 (2) 복수 등록 중 미완료 하나가
//   해제 뒤에 토큰을 다시 붙였다. 서버 3차(5b4b7fac)는 등록/해제에 세션을 받아 해제가 그 세션을 **닫고**, 같은 세션의
//   늦은 등록·옛 세대 등록을 거절한다. 이 파일은
//     ① FcmSession 세대 규칙(max(저장+1, 지금 ms) · 시계 역행 · 형식)
//     ② registrar 가 세션을 정확히 싣고, 진행 중 **모든** 등록을 기다리며, accepted:false/FCM_SESSION_INVALID 를 오류로 띄우지 않음
//     ③ 서버 수락 규칙 모형(N_server_impl_3 §2-1 의 규칙 그대로)과 결합한 최종 소유 — 지연 logout · 같은 계정 재로그인 ·
//        다른 계정 전환(로그아웃 유실) · 복원(시계 역행) · 강제 logout(Auth 먼저 끊김) · revoke 실패 뒤 늦은 옛 등록
//     ④ 앱 원문(세션 생성·결속·해제)과 서버 후보 원문(세션 검증) 짝 을 고정한다.
//   서버 실제 거래는 functions n3r_fcm_session_order(X1–X9)가 본다. 여기 모형은 앱 호출 순서의 결과를 보기 위한 것이다.
import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/services/fcm_token_registrar.dart';
import 'support/server_source.dart';

/// 서버 3차 수락 규칙 모형(한 토큰의 소유 색인).
class _ServerModel {
  String? ownerUid;
  String? sid;
  int seq = -1;
  bool closed = false;
  bool exists = false;
  final log = <String>[];

  Map<String, Object?> register(String uid, Map<String, dynamic> d) {
    final s = d['sessionId'] as String, q = d['sessionSeq'] as int;
    final accept = !exists || q > seq || (q == seq && s == sid && !closed);
    log.add('R $uid $q ${accept ? 'ok' : 'no'}');
    if (accept) {
      exists = true;
      ownerUid = uid;
      sid = s;
      seq = q;
      closed = false;
    }
    return {'success': true, 'accepted': accept};
  }

  Map<String, Object?> unregister(String uid, Map<String, dynamic> d) {
    final s = d['sessionId'] as String, q = d['sessionSeq'] as int;
    final close = !exists || q >= seq;
    log.add('U $uid $q ${close ? 'close' : 'keep'}');
    if (close) {
      exists = true;
      ownerUid = null;
      sid = s;
      seq = q;
      closed = true;
    }
    return {'success': true};
  }
}

/// 앱 registrar 한 대(=한 기기) + 서버 모형. 호출은 [gate] 가 풀릴 때 서버에 **도착**한다(도착 시점에 규칙 적용).
class _Device {
  _Device(this.server);
  final _ServerModel server;
  String? auth = 'W';
  final gates = <Completer<void>>[];
  bool holdNext = false;
  late final FcmTokenRegistrar r = FcmTokenRegistrar(
    authUid: () => auth,
    call: (name, data) async {
      final caller = auth!;
      if (holdNext) {
        holdNext = false;
        final g = Completer<void>();
        gates.add(g);
        await g.future;
      }
      return name == FcmTokenRegistrar.registerCallable
          ? server.register(caller, data)
          : server.unregister(caller, data);
    },
  );
}

void main() {
  group('N3R-1 세션 세대 규칙', () {
    test('세대 = max(저장 + 1, 지금 ms) · 처음은 지금 ms · 시계 역행이면 저장 + 1', () {
      final rnd = Random(1);
      expect(FcmSession.next(storedSeq: null, nowMs: 1000, random: rnd).seq, 1000);
      expect(FcmSession.next(storedSeq: 999, nowMs: 1000, random: rnd).seq, 1000);
      expect(FcmSession.next(storedSeq: 1000, nowMs: 1000, random: rnd).seq, 1001, reason: '같은 ms 재로그인도 증가');
      expect(FcmSession.next(storedSeq: 5000, nowMs: 1000, random: rnd).seq, 5001, reason: '기기 시계가 되돌아가도 줄지 않는다');
    });

    test('세션 id 는 서버 형식([A-Za-z0-9_-]{8,128}) · 매번 새로', () {
      final ids = {for (var i = 0; i < 50; i++) FcmSession.next(storedSeq: i, nowMs: 0).id};
      expect(ids.length, 50);
      for (final id in ids) {
        expect(FcmSession.idShape.hasMatch(id), isTrue, reason: id);
      }
    });
  });

  group('N3R-2 registrar 세션 결속', () {
    test('등록·해제 모두 같은 세션 값을 싣는다', () async {
      final calls = <Map<String, dynamic>>[];
      final r = FcmTokenRegistrar(authUid: () => 'W', call: (n, d) async {
        calls.add({'n': n, ...d});
        return {'success': true, 'accepted': true};
      });
      const s = FcmSession('sess-ABCDEFGH', 42);
      expect(await r.register('t1', expectUid: 'W', session: s, stillValid: () => true), isTrue);
      expect(await r.unregister('t1', expectUid: 'W', session: s), isTrue);
      expect(calls.map((c) => [c['n'], c['token'], c['sessionId'], c['sessionSeq']]).toList(), [
        ['callableRegisterFcmToken', 't1', 'sess-ABCDEFGH', 42],
        ['callableUnregisterFcmToken', 't1', 'sess-ABCDEFGH', 42],
      ]);
    });

    test('accepted:false(옛 세션) · FCM_SESSION_INVALID 는 throw 없이 false', () async {
      const s = FcmSession('sess-ABCDEFGH', 1);
      final r1 = FcmTokenRegistrar(authUid: () => 'W', call: (n, d) async => {'success': true, 'accepted': false});
      expect(await r1.register('t1', expectUid: 'W', session: s, stillValid: () => true), isFalse);
      final r2 = FcmTokenRegistrar(
          authUid: () => 'W',
          call: (n, d) async => throw FirebaseFunctionsException(
              code: 'invalid-argument', message: '알림 등록 세션 정보가 올바르지 않습니다.', details: {'code': 'FCM_SESSION_INVALID'}));
      expect(await r2.register('t1', expectUid: 'W', session: s, stillValid: () => true), isFalse);
      expect(isFcmSessionInvalid(FirebaseFunctionsException(code: 'invalid-argument', message: 'x', details: {'code': 'FCM_SESSION_INVALID'})), isTrue);
    });

    test('해제는 진행 중 **모든** 등록을 기다린다(303r 반례: 한 칸만 기다리던 꼴)', () async {
      final order = <String>[];
      final g1 = Completer<void>();
      final r = FcmTokenRegistrar(authUid: () => 'W', call: (n, d) async {
        if (n == FcmTokenRegistrar.registerCallable && d['token'] == 'R1') await g1.future;
        order.add('${n == FcmTokenRegistrar.registerCallable ? 'R' : 'U'}:${d['token']}');
        return {'accepted': true};
      });
      const s = FcmSession('sess-ABCDEFGH', 7);
      final r1 = r.register('R1', expectUid: 'W', session: s, stillValid: () => true); // 미완료
      await r.register('R2', expectUid: 'W', session: s, stillValid: () => true); // 완료(한 칸 비움)
      expect(r.inflightCount, 1);
      final u = r.unregister('R2', expectUid: 'W', session: s);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(order, ['R:R2'], reason: 'R1 이 끝나기 전에는 해제를 보내지 않는다');
      g1.complete();
      await r1;
      await u;
      expect(order, ['R:R2', 'R:R1', 'U:R2']);
    });

    test('해제는 동시에 미완료인 등록 둘 다 기다린다(나중 것이 먼저 끝나도)', () async {
      final order = <String>[];
      final gates = {'R1': Completer<void>(), 'R2': Completer<void>()};
      final r = FcmTokenRegistrar(authUid: () => 'W', call: (n, d) async {
        if (n == FcmTokenRegistrar.registerCallable) await gates[d['token']]!.future;
        order.add('${n == FcmTokenRegistrar.registerCallable ? 'R' : 'U'}:${d['token']}');
        return {'accepted': true};
      });
      const s = FcmSession('sess-ABCDEFGH', 8);
      final r1 = r.register('R1', expectUid: 'W', session: s, stillValid: () => true);
      final r2 = r.register('R2', expectUid: 'W', session: s, stillValid: () => true);
      expect(r.inflightCount, 2);
      final u = r.unregister('R1', expectUid: 'W', session: s);
      gates['R2']!.complete();
      await r2;
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(order, ['R:R2'], reason: 'R1 이 남아 있으면 해제를 보내지 않는다');
      gates['R1']!.complete();
      await r1;
      await u;
      expect(order, ['R:R2', 'R:R1', 'U:R1']);
    });
  });

  group('N3R-3 서버 규칙 모형과 결합한 최종 소유(토큰 하나 · 기기 하나)', () {
    test('지연 logout: 등록이 상한 뒤 늦게 도착해도 해제가 닫은 세션이라 거절 → 주인 없음', () async {
      final srv = _ServerModel();
      final dev = _Device(srv);
      final a = FcmSession.next(storedSeq: null, nowMs: 1000);
      dev.holdNext = true;
      final reg = dev.r.register('T', expectUid: 'W', session: a, stillValid: () => true);
      await Future<void>.delayed(Duration.zero);
      final u = await dev.r.unregister('T', expectUid: 'W', session: a, timeout: const Duration(milliseconds: 60));
      expect(u, isTrue);
      dev.gates.single.complete(); // 늦은 등록 도착
      expect(await reg, isFalse);
      expect(srv.ownerUid, isNull);
      expect(srv.closed, isTrue);
    });

    test('같은 계정 재로그인: 옛 세션의 늦은 해제가 새 세션 소유를 지우지 않는다', () async {
      final srv = _ServerModel();
      final dev = _Device(srv);
      final a = FcmSession.next(storedSeq: null, nowMs: 1000);
      await dev.r.register('T', expectUid: 'W', session: a, stillValid: () => true);
      dev.holdNext = true;
      final lateU = dev.r.unregister('T', expectUid: 'W', session: a); // 로그아웃 해제 지연
      await Future<void>.delayed(Duration.zero);
      final b = FcmSession.next(storedSeq: a.seq, nowMs: 1000); // 재로그인(같은 ms)
      expect(b.seq, greaterThan(a.seq));
      expect(await dev.r.register('T', expectUid: 'W', session: b, stillValid: () => true), isTrue);
      dev.gates.single.complete();
      await lateU;
      expect(srv.ownerUid, 'W');
      expect(srv.sid, b.id);
      expect(srv.closed, isFalse);
    });

    test('다른 계정 전환(로그아웃 유실): 새 세대 등록이 소유를 옮긴다', () async {
      final srv = _ServerModel();
      final dev = _Device(srv);
      final a = FcmSession.next(storedSeq: null, nowMs: 1000);
      await dev.r.register('T', expectUid: 'W', session: a, stillValid: () => true);
      dev.auth = 'O'; // 해제 없이 계정 전환
      final b = FcmSession.next(storedSeq: a.seq, nowMs: 2000);
      expect(await dev.r.register('T', expectUid: 'O', session: b, stillValid: () => true), isTrue);
      expect(srv.ownerUid, 'O');
    });

    test('복원(앱 재시작 · 기기 시계 역행): 저장 세대 덕분에 새 세션 등록이 받아들여진다', () async {
      final srv = _ServerModel();
      final dev = _Device(srv);
      final a = FcmSession.next(storedSeq: null, nowMs: 5000);
      await dev.r.register('T', expectUid: 'W', session: a, stillValid: () => true);
      final b = FcmSession.next(storedSeq: a.seq, nowMs: 3000); // 시계가 2초 뒤로
      expect(await dev.r.register('T', expectUid: 'W', session: b, stillValid: () => true), isTrue);
      expect(srv.sid, b.id);
    });

    test('강제 logout(Auth 먼저 끊김): 해제 0 · 다음 로그인 새 세대가 소유', () async {
      final srv = _ServerModel();
      final dev = _Device(srv);
      final a = FcmSession.next(storedSeq: null, nowMs: 1000);
      await dev.r.register('T', expectUid: 'W', session: a, stillValid: () => true);
      dev.auth = null;
      expect(await dev.r.unregister('T', expectUid: 'W', session: a), isFalse);
      expect(srv.log.where((l) => l.startsWith('U')), isEmpty);
      dev.auth = 'O';
      final b = FcmSession.next(storedSeq: a.seq, nowMs: 1500);
      expect(await dev.r.register('T', expectUid: 'O', session: b, stillValid: () => true), isTrue);
      expect(srv.ownerUid, 'O');
    });

    test('revoke 실패(같은 토큰 유지) 뒤: 옛 세션의 늦은 등록은 새 세션 소유를 되돌리지 않는다', () async {
      final srv = _ServerModel();
      final dev = _Device(srv);
      final a = FcmSession.next(storedSeq: null, nowMs: 1000);
      dev.holdNext = true;
      final oldReg = dev.r.register('T', expectUid: 'W', session: a, stillValid: () => true); // 지연
      await Future<void>.delayed(Duration.zero);
      await dev.r.unregister('T', expectUid: 'W', session: a, timeout: const Duration(milliseconds: 40));
      dev.auth = 'O';
      final b = FcmSession.next(storedSeq: a.seq, nowMs: 1200);
      expect(await dev.r.register('T', expectUid: 'O', session: b, stillValid: () => true), isTrue);
      dev.gates.single.complete(); // W 의 옛 등록이 이제 도착
      expect(await oldReg, isFalse);
      expect(srv.ownerUid, 'O');
      expect(srv.sid, b.id);
    });
  });

  group('N3R-4 원문 짝', () {
    final fcm = readRepoSource('lib/services/fcm_service.dart');
    test('initialize 가 폐기 settle 전에 세션을 만들고, 낡은 초기화는 세션을 남기지 않는다', () {
      final a = fcm.indexOf('final fcmSession = await _nextFcmSession();');
      final b = fcm.indexOf('if (stale()) return;\n      _fcmSession = fcmSession;');
      final c = fcm.indexOf('final revokeSettled = await _revoker.settle(');
      expect(a, greaterThan(-1));
      expect(b, greaterThan(a));
      expect(c, greaterThan(b));
    });

    test('세대는 기기 저장 값으로 단조 · clearToken 은 세션을 비우고 그 세션으로 해제', () {
      expect(fcm, contains("static const String _kFcmSessionSeqKey = 'fcm_session_seq';"));
      expect(fcm, contains('final s = FcmSession.next(storedSeq: stored, nowMs: DateTime.now().millisecondsSinceEpoch);'));
      expect(fcm, contains('await prefs?.setInt(_kFcmSessionSeqKey, s.seq);'));
      final clear = fcm.substring(fcm.indexOf('Future<bool> clearToken('));
      expect(clear.indexOf('final fcmSession = _fcmSession;'), lessThan(clear.indexOf('removeToken(),')));
      expect(clear, contains('_fcmSession = null;'));
    });

    test('서버 후보 index 의 세션 계약(sessionId 형식 · 단조 세대 · FCM_SESSION_INVALID · accepted)', () {
      final idx = readRepoSource('functions/src/index.ts');
      expect(idx, contains('function srvAssertFcmSession('));
      expect(idx, contains(r'/^[A-Za-z0-9_-]{8,128}$/'));
      expect(idx, contains('{code: "FCM_SESSION_INVALID"}'));
      expect(idx, contains('return {success: true, accepted: r.accepted,'));
      expect(FcmSession.idShape.pattern, r'^[A-Za-z0-9_-]{8,128}$');
    });
  });
}
