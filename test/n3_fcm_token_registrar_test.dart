// [N3 · AUD-11 · 판정302] 기기 FCM 토큰 등록·해제를 서버 callable 단일 writer 로 옮겼다.
//   앱은 users 문서의 fcmTokens/fcmToken/fcmTokenUpdatedAt 을 직접 쓰지 않는다.
//   이 파일은 ① 등록·해제 순서·세션 가드·탈퇴 진행 중 처리(동작) ② 앱 원문에서 직접 토큰 쓰기 0 ·
//   임시 세션 정리 순서 ③ 서버 후보 index 의 callable 이름·인자 짝(원문)을 고정한다.
//   서버 거래(소유 색인 이동 · 최대 5 · 지연 해제 보존)는 functions 시험 n3_aud11_fcm_token_owner.test.js 가 본다.
import 'dart:async';
import 'dart:io';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/services/fcm_token_registrar.dart';
import 'support/server_source.dart';

String _code(String p) => readRepoSource(p)
    .replaceAll('\r\n', '\n')
    .split('\n')
    .where((l) => !l.trimLeft().startsWith('//') && !l.trimLeft().startsWith('///'))
    .join('\n');

String _flat(String s) => s.replaceAll(RegExp(r'\s+'), ' ');

String _bodyOf(String src, String sig) {
  final a = src.indexOf(sig);
  if (a < 0) throw StateError('없음: $sig');
  // 이름 붙은 인자 `({…})` 를 본문으로 오인하지 않게 `) async {` / `) {` 뒤를 본문 시작으로 본다.
  final m = RegExp(r'\)\s*(async\s*)?\{').firstMatch(src.substring(a));
  if (m == null) throw StateError('본문 없음: $sig');
  final open = a + m.end - 1;
  var depth = 0;
  for (var i = open; i < src.length; i++) {
    if (src[i] == '{') depth++;
    if (src[i] == '}') {
      depth--;
      if (depth == 0) return src.substring(a, i + 1);
    }
  }
  throw StateError('끝 없음: $sig');
}

class _Fake {
  final calls = <String>[];
  final args = <Map<String, dynamic>>[];
  String? uid = 'W';
  final pending = <String, Completer<Object?>>{};
  Object? failWith;
  Future<Object?> call(String name, Map<String, dynamic> data) {
    calls.add(name);
    args.add(data);
    if (failWith != null) return Future.error(failWith!);
    final c = pending[name];
    if (c != null) return c.future;
    return Future.value({'success': true});
  }
}

// [N3R] 서버 계약 {token, sessionId, sessionSeq} 에 맞춘 세션(아래 n3r_fcm_session_test 가 세션 규칙을 본다).
const _s = FcmSession('sessA-0123456789', 1764500000000);

void main() {
  group('N3-R 등록·해제 순서(동작)', () {
    late _Fake f;
    late FcmTokenRegistrar r;
    setUp(() {
      f = _Fake();
      r = FcmTokenRegistrar(call: f.call, authUid: () => f.uid);
    });

    test('N3-R1 등록은 callableRegisterFcmToken({token}) 하나만 부른다', () async {
      expect(await r.register('tokA', expectUid: 'W', session: _s, stillValid: () => true), isTrue);
      expect(f.calls, ['callableRegisterFcmToken']);
      expect(f.args.single, {'token': 'tokA', 'sessionId': _s.id, 'sessionSeq': _s.seq});
    });

    test('N3-R2 로그아웃·계정 전환 뒤 늦은 등록은 보내지 않는다(세션 무효 · Auth 다른 계정 · 빈 토큰)', () async {
      expect(await r.register('tokA', expectUid: 'W', session: _s, stillValid: () => false), isFalse);
      f.uid = 'O';
      expect(await r.register('tokA', expectUid: 'W', session: _s, stillValid: () => true), isFalse);
      f.uid = null;
      expect(await r.register('tokA', expectUid: 'W', session: _s, stillValid: () => true), isFalse);
      f.uid = 'W';
      expect(await r.register('', expectUid: 'W', session: _s, stillValid: () => true), isFalse);
      expect(f.calls, isEmpty);
    });

    test('N3-R3 해제는 진행 중 등록이 끝난 뒤에 간다(늦은 등록이 해제 뒤에 토큰을 다시 붙이지 않음)', () async {
      final reg = Completer<Object?>();
      f.pending['callableRegisterFcmToken'] = reg;
      final regF = r.register('tokA', expectUid: 'W', session: _s, stillValid: () => true);
      final unF = r.unregister('tokA', expectUid: 'W', session: _s);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(f.calls, ['callableRegisterFcmToken'], reason: '등록 응답 전에는 해제를 보내지 않는다');
      reg.complete({'success': true});
      expect(await regF, isTrue);
      expect(await unF, isTrue);
      expect(f.calls, ['callableRegisterFcmToken', 'callableUnregisterFcmToken']);
      expect(f.args.last, {'token': 'tokA', 'sessionId': _s.id, 'sessionSeq': _s.seq});
    });

    test('N3-R4 해제 상한 — 멈춘 등록은 절반까지만 기다리고 해제를 시도한다 · 해제도 상한 안에서 끝난다', () async {
      f.pending['callableRegisterFcmToken'] = Completer<Object?>(); // 끝나지 않음
      unawaited(r.register('tokA', expectUid: 'W', session: _s, stillValid: () => true));
      final sw = Stopwatch()..start();
      f.pending['callableUnregisterFcmToken'] = Completer<Object?>(); // 해제도 끝나지 않음
      expect(await r.unregister('tokA', expectUid: 'W', session: _s, timeout: const Duration(milliseconds: 200)), isFalse);
      expect(sw.elapsedMilliseconds, lessThan(1500));
      expect(f.calls, ['callableRegisterFcmToken', 'callableUnregisterFcmToken']);
    });

    test('N3-R5 Auth 가 다른 계정으로 바뀌었으면 해제를 보내지 않는다(그 계정 토큰을 건드리지 않음)', () async {
      f.uid = 'O';
      expect(await r.unregister('tokA', expectUid: 'W', session: _s), isFalse);
      expect(f.calls, isEmpty);
    });

    test('N3-R6 탈퇴 진행 중 거절은 조용히 false · 다른 실패도 throw 없이 false(best-effort)', () async {
      f.failWith = FirebaseFunctionsException(
          code: 'failed-precondition',
          message: 'ACCOUNT_DELETION_IN_PROGRESS 탈퇴 처리 중인 계정은 탈퇴 마무리만 할 수 있습니다.',
          details: {'reason': 'ACCOUNT_DELETION_IN_PROGRESS'});
      expect(isFcmDeletionInProgress(f.failWith!), isTrue);
      expect(await r.register('tokA', expectUid: 'W', session: _s, stillValid: () => true), isFalse);
      expect(await r.unregister('tokA', expectUid: 'W', session: _s), isFalse);
      f.failWith = FirebaseFunctionsException(code: 'invalid-argument', message: 'x', details: {'code': 'FCM_TOKEN_INVALID'});
      expect(isFcmDeletionInProgress(f.failWith!), isFalse);
      expect(await r.register('tokA', expectUid: 'W', session: _s, stillValid: () => true), isFalse);
    });
  });

  group('N3-S 앱 원문 — 직접 토큰 쓰기 0 · 순서', () {
    final fcm = _code('lib/services/fcm_service.dart');

    test('N3-S1 fcm_service 에 users 문서 직접 토큰 쓰기가 없다', () {
      for (final bad in [
        'FieldValue.arrayRemove',
        'FieldValue.serverTimestamp',
        "'fcmTokenUpdatedAt'",
        "collection('users')",
        'runTransaction(',
        "'fcmTokens':",
        "'fcmToken':",
      ]) {
        expect(fcm.contains(bad), isFalse, reason: '$bad 가 남아 있다 — 토큰 writer 는 서버 callable 하나다');
      }
      expect(fcm.contains("import 'package:cloud_firestore/cloud_firestore.dart';"), isFalse);
    });

    test('N3-S2 등록 = registrar.register(세션·uid 결속) · 해제 = registrar.unregister(상한 유지)', () {
      final upd = _bodyOf(fcm, 'Future<void> _updateToken(String token)');
      expect(upd, contains('_tokenRegistrar.register('));
      expect(upd, contains('session: fcmSession,'));
      expect(upd, contains('stillValid: () => session == _session && _currentUserId == uid && identical(_fcmSession, fcmSession)'));
      final clear = _bodyOf(fcm, 'Future<bool> clearToken(');
      final rm = _bodyOf(clear, 'Future<bool> removeToken()');
      expect(_flat(rm), contains('_tokenRegistrar.unregister(token, expectUid: uid, session: fcmSession, timeout: networkTimeout)'));
      // 세션 무효화·구독 해제가 네트워크(해제)보다 먼저(.68 순서 유지)
      expect(clear.indexOf('_session++;'), lessThan(clear.indexOf('removeToken(),')));
      // 기기 폐기 병행 유지(.69)
      expect(clear, contains('if (revokeDevice) _revoker.revoke('));
      // 토큰 갱신 구독도 같은 등록 경로
      expect(fcm, contains('(newToken) async { await _updateToken(newToken); }'));
    });

    test('N3-S3 임시 세션·직접 signOut 은 FCM 정리를 Auth 종료보다 먼저 한다(login 2곳 · 외국인 가입 1곳)', () {
      const clear = 'try { await FCMService().clearToken(networkTimeout: const Duration(seconds: 4), revokeDevice: true); } catch (_) {}';
      final login = _code('lib/screens/auth/login_screen.dart');
      final a = login.indexOf('await cred.user!.updatePassword(pw);');
      expect(a, greaterThan(-1));
      final seg = login.substring(a, login.indexOf('Widget build(', a));
      final outs = RegExp(r'await _auth\.signOut\(\);').allMatches(seg).toList();
      expect(outs.length, 2);
      for (final m in outs) {
        final before = seg.substring(0, m.start);
        final k = before.lastIndexOf(clear);
        expect(k, greaterThan(-1), reason: 'signOut 앞에 FCM 정리가 없다');
        expect(before.substring(k + clear.length).trim(), anyOf('', startsWith('// [N3]')),
            reason: 'FCM 정리 바로 뒤가 signOut 이어야 한다');
      }
      // [L1 · 12-04] 옛 외국인 가입 화면의 직접 signOut 자리는 그 화면과 함께 지웠다.
    });
  });

  group('N3-P 서버 후보 index 와 짝', () {
    final idx = readRepoSource('functions/src/index.ts');
    test('N3-P1 두 callable 이 있고 인자는 {token, sessionId, sessionSeq} 다(서버 3차 5b4b7fac)', () {
      for (final name in [FcmTokenRegistrar.registerCallable, FcmTokenRegistrar.unregisterCallable]) {
        final a = idx.indexOf('export const $name = onCall(');
        expect(a, greaterThan(-1), reason: '$name 없음');
        final head = idx.substring(a, a + 600);
        expect(head, contains('const token = srvAssertFcmTokenShape(reqData?.["token"]);'));
        expect(head, contains('const {sessionId, seq} = srvAssertFcmSession(reqData);'));
      }
    });
  });
}
