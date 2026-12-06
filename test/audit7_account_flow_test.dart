// [12-06 감사7] 가입·탈퇴·제한 — 화면이 서버 계약과 같은 말을 하는가.
//   AF-1 F7-03 앱 호출 시간 한도 ≥ 서버 timeoutSeconds(명시한 callable 전부) — 먼저 포기하면 '실패'로 보이는데 서버는 계속 처리한다
//   AF-2 F7-02 아이디 로그인도 LoginGate 한 벌 — 탈퇴 진행 중을 이용 차단보다 먼저 본다
//   AF-3 F7-01 탈퇴 마지막 단계 결과 모름 → Auth 계정이 실제로 지워졌을 때만 세션 정리(아니면 세션 유지 → 재개 화면에서 재시도)
//   AF-4 F7-05 어떤 호출이든 '탈퇴 진행 중' 거절 → 공용 창구에서 재개 화면으로(이 기기 파이프라인 중엔 그대로)
//   AF-5 F7-04 탈퇴 시작 차단 사유 = 서버 문장(머리 코드 제거) · 서버는 details.code 를 싣는다
//   AF-6 F7-06 SESSION_STATE → 서버 세션을 다시 읽는다
//   AF-7 F7-07 탈퇴 본인확인 문구에 가입 흐름 말 0
//   AF-8 F7-10·11 탈퇴 차단·경고 문구표 한 벌 · 서버 유형 전부 · 영문 유형 이름 표시 0
//   AF-9 F7-09 제한 거절 문구가 출처(노쇼)를 단정하지 않는다
import 'dart:io';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/api/api_reason.dart';
import 'package:ALfit/api/api_transport.dart';
import 'package:ALfit/api/generated/api_fns.dart';
import 'package:ALfit/services/auth/login_gate.dart';
import 'package:ALfit/services/auth/signup_api.dart';
import 'package:ALfit/screens/common/deletion_reauth_screen.dart' show deletionReauthMessageOf;
import 'package:ALfit/utils/server_reject_codes.dart';
import 'package:ALfit/utils/withdraw_preview.dart';

String _read(String p) => File(p).readAsStringSync();

Iterable<File> _ts(String dir) => Directory(dir)
    .listSync(recursive: true)
    .whereType<File>()
    .where((f) => f.path.endsWith('.ts'));

void main() {
  // [12-06 FSM B3 · 판정 FSM_policy_bundle_decision_1 B-3] 예전 AF-1 은 timeoutSeconds 를 **명시한** 함수만 봤다(미명시 = 서버 기본 60초인데
  //   앱은 10–30초 → 103개 사각). 이제 onCall 옵션 객체를 직접 읽고(이름 붙은 handler 포함), 없으면 60으로 본다.
  //   쓰기는 앱 한도 ≥ 서버 처리 창(결과 모름 줄이기) · 읽기는 의도한 짧은 한도 허용(명시 timeout 만 대조).
  test('AF-1 앱 시간 한도 ≥ 서버 처리 창(쓰기 = 기본 60 포함)', () {
    // [12-06 FSM 소급 C6] 옵션 해석기 — 주석·wrapper 호출(allowDuringAccountDeletion(...))·같은 파일 옵션 상수
    //   (`const X = {..}` · `const X = () => wrapper({..})`)까지 따라간다. 못 읽으면 조용히 기본 60으로 보지 않고 실패로 모은다.
    int skip(String t, int i) {
      while (i < t.length) {
        if (t.startsWith('//', i)) {
          final e = t.indexOf('\n', i);
          i = e < 0 ? t.length : e + 1;
        } else if (t.startsWith('/*', i)) {
          final e = t.indexOf('*/', i);
          i = e < 0 ? t.length : e + 2;
        } else if (t[i].trim().isEmpty) {
          i++;
        } else {
          break;
        }
      }
      return i;
    }
    String? obj(String t, int j) {
      var d = 0;
      for (var k = j; k < t.length; k++) {
        if (t[k] == '{') d++;
        if (t[k] == '}' && --d == 0) return t.substring(j, k + 1);
      }
      return null;
    }
    final ident = RegExp(r'[A-Za-z_$][\w$]*');
    String? resolve(String t, int i, [int depth = 0]) {
      if (depth > 6) return null;
      i = skip(t, i);
      if (i >= t.length) return null;
      if (t[i] == '{') return obj(t, i);
      final m = ident.matchAsPrefix(t, i);
      if (m == null) return null;
      final name = m[0]!;
      final k = skip(t, m.end);
      final def = RegExp('const ${RegExp.escape(name)}' r'(?:\s*:[^=]+)?\s*=\s*').firstMatch(t);
      if (def != null) {
        var p = skip(t, def.end);
        final arrow = RegExp(r'\(\s*\)\s*=>').matchAsPrefix(t, p);
        if (arrow != null) p = arrow.end;
        return resolve(t, p, depth + 1);
      }
      if (k < t.length && t[k] == '(') return resolve(t, k + 1, depth + 1); // wrapper(opts)
      return null;
    }
    final server = <String, int?>{};
    final unparsed = <String>[];
    for (final f in _ts('functions/src')) {
      final t = f.readAsStringSync();
      for (final m in RegExp(r'export const (\w+)\s*=\s*onCall\(').allMatches(t)) {
        final o = resolve(t, m.end);
        if (o == null) {
          unparsed.add(m[1]!);
          continue;
        }
        final ts = RegExp(r'timeoutSeconds:\s*(\d+)').firstMatch(o);
        server[m[1]!] = ts == null ? null : int.parse(ts[1]!);
      }
    }
    expect(unparsed, isEmpty, reason: '옵션을 못 읽은 onCall — 해석기를 넓힐 것(기본 60 으로 접지 않는다)');
    final bad = <String>[];
    final writesNotOnServer = <String>[];
    var checked = 0;
    for (final fn in ApiFns.all) {
      if (!server.containsKey(fn.name)) {
        if (!fn.isRead) writesNotOnServer.add(fn.name);
        continue; // 읽기 묶음 전용 이름(서버 export 아님)
      }
      final explicit = server[fn.name];
      if (fn.isRead && explicit == null) continue;
      final eff = explicit ?? 60;
      checked++;
      if (fn.timeoutSec < eff) bad.add('${fn.name}(${fn.isRead ? 'read' : 'write'}) 앱 ${fn.timeoutSec} < 서버 $eff');
    }
    expect(writesNotOnServer, isEmpty, reason: '명세 쓰기가 서버 onCall 에 없다 — 조용히 건너뛰지 않는다');
    expect(checked, greaterThanOrEqualTo(130), reason: '탐지기가 서버 정의를 읽는다(이름 붙은 handler 포함)');
    expect(bad, isEmpty);
    expect(server.containsKey('callableCheckIdCardAccessBatch'), isTrue, reason: '이름 붙은 handler 도 읽는다');
    expect(server['callableManageBusiness'], 60);
    // 판정 FSM_retro_audit_5 §3 에서 놓쳤던 정의들 — 이제 실제 값으로 읽는다.
    expect(server['callableDeleteAccountApplications'], 120, reason: 'wrapper 안 옵션');
    expect(server['callableDeleteAccountFinal'], 300);
    expect(server['callableArchiveOwnBusiness'], 300, reason: '옵션 앞 주석');
    expect(server['callableGetWithdrawBlockers'], 120, reason: '주석 + wrapper');
    expect(server.containsKey('callableAuthKakao'), isTrue, reason: '옵션 상수(arrow) 해석');
  });

  test('AF-1b 호출부가 쓰기 한도를 줄여도 전송 창구가 명세 값을 쓴다', () {
    const w = ApiFns.callableReportLate;
    expect(w.isRead, isFalse);
    expect(ApiTransport.effectiveTimeout(w, const Duration(seconds: 5)), w.timeout);
    expect(ApiTransport.effectiveTimeout(w, const Duration(seconds: 120)), const Duration(seconds: 120));
    expect(ApiTransport.effectiveTimeout(w, null), w.timeout);
    final r = ApiFns.all.firstWhere((f) => f.isRead);
    expect(ApiTransport.effectiveTimeout(r, const Duration(seconds: 5)), const Duration(seconds: 5), reason: '읽기는 짧은 한도 존중');
    final src = _read('lib/api/api_transport.dart');
    expect(src, contains('_invokeGuarded(name, data, effectiveTimeout(f, timeout))'));
  });

  test('AF-2 아이디 로그인 = LoginGate 한 벌 · 탈퇴 진행 중이 차단보다 먼저', () {
    final v = LoginGate.evaluate(isBlacklisted: true, accountStatus: 'deleting');
    expect(v.kind, LoginGateKind.deleting);
    expect(v.signsOut, isFalse);
    final a = _read('lib/services/auth_service.dart');
    final i = a.indexOf('Future<UserModel?> signIn(');
    final body = a.substring(i, a.indexOf('Future<UserModel?> signInWithCustomToken(', i));
    expect(body, contains('LoginGate.fromMap(data)'));
    expect(body, isNot(contains("data['isBlacklisted'] == true")));
  });

  test('AF-3 탈퇴 마지막 단계 결과 모름 — 계정이 지워졌을 때만 세션 정리', () {
    final a = _read('lib/services/auth_service.dart');
    final i = a.indexOf('final finalData = await AlfitApi.instance.profile.deleteAccountFinal');
    final c = a.substring(a.indexOf('} on FirebaseFunctionsException catch (e) {', i), a.indexOf('rethrow;', i));
    expect(c, contains('if (await _authAccountGone()) {'));
    expect(c.indexOf('_authAccountGone()'), lessThan(c.indexOf('_auth.signOut()')));
    final g = a.substring(a.indexOf('Future<bool> _authAccountGone()'));
    expect(g.substring(0, 600), contains('ApiCode.userNotFound'));
  });

  test('AF-4 탈퇴 진행 중 거절 → 공용 창구', () {
    FirebaseFunctionsException fx(Object? d) =>
        FirebaseFunctionsException(code: 'failed-precondition', message: 'x', details: d);
    expect(ApiTransport.isAccountDeletionInProgress(fx({'reason': ApiReason.accountDeletionInProgress})), isTrue);
    expect(ApiTransport.isAccountDeletionInProgress(fx({'reason': 'OTHER'})), isFalse);
    expect(ApiTransport.isAccountDeletionInProgress(Exception('x')), isFalse);
    final srv = _read('functions/src/common/callable.ts');
    expect(srv, contains('{reason: "${ApiReason.accountDeletionInProgress}"}'), reason: '서버가 싣는 필드 이름·값');
    final t = _read('lib/api/api_transport.dart');
    expect(t, contains('if (isAccountDeletionInProgress(e)) onAccountDeletionInProgress?.call();'));
    final p = _read('lib/providers/user_provider.dart');
    expect(p, contains('if (!AuthService.deletionPipelineRunning) enterDeletionRecovery(DeletionRecoveryState.required);'));
  });

  test('AF-5 탈퇴 시작 차단 사유', () {
    FirebaseFunctionsException fx(String msg, [Object? d]) =>
        FirebaseFunctionsException(code: 'failed-precondition', message: msg, details: d);
    expect(deletionBlockMessageOf(fx('[PENDING_WAGES] 아직 받지 못한 급여 2건이 있습니다.')), '아직 받지 못한 급여 2건이 있습니다.');
    expect(deletionBlockMessageOf(fx('서브관리자로 등록된 사업장(1곳)에서 직책 해제 후 탈퇴해주세요.', {'code': 'SUBADMIN_MEMBERSHIP'})),
        '서브관리자로 등록된 사업장(1곳)에서 직책 해제 후 탈퇴해주세요.');
    expect(deletionBlockMessageOf(fx('재인증 후 10분이 초과되었습니다.')), isNull, reason: '사유 코드 없는 거절은 기존 안내');
    expect(deletionBlockMessageOf(FirebaseFunctionsException(code: 'internal', message: '[X] y')), isNull);
    // 서버 — 머리 코드가 있는 차단은 모두 details.code 를 싣는다.
    final s = _read('functions/src/profile/account_deletion.ts');
    final heads = RegExp(r'throw new HttpsError\(\s*"failed-precondition",\s*[`"]\[([A-Z_]+)\][^;]*?\);').allMatches(s).toList();
    expect(heads.length, greaterThanOrEqualTo(7));
    for (final m in heads) {
      expect(m[0], contains('{code: "${m[1]}"}'), reason: m[1]);
    }
    final a = _read('lib/services/auth_service.dart');
    expect(a, contains('if (deletionBlockMessageOf(e) case final block?) return block;'));
  });

  test('AF-6 SESSION_STATE → 세션 다시 읽기', () {
    final c = _read('lib/screens/auth/signup/signup_flow_controller.dart');
    final i = c.indexOf("case 'SESSION_STATE':");
    expect(i, greaterThan(0));
    expect(c.substring(i, c.indexOf('break;', i)), contains('unawaited(_resyncSession());'));
    expect(c, contains('final next = await _api.getSession(_session);'));
  });

  test('AF-7 탈퇴 본인확인 문구', () {
    for (final r in ['CERT_ATTEMPTS_EXCEEDED', 'SESSION_INVALID', 'SESSION_EXPIRED', 'SESSION_RESPONSE_INVALID', 'IMP_UID_BOUND_ELSEWHERE']) {
      final m = deletionReauthMessageOf(SignupApiException(code: 'failed-precondition', reason: r));
      expect(m, isNot(contains('카카오로 다시 시작')), reason: r);
      expect(m, isNot(contains('가입')), reason: r);
    }
  });

  test('AF-8 탈퇴 차단·경고 문구표 한 벌', () {
    final srv = _read('functions/src/profile/account_cleanup.ts');
    final types = RegExp(r'type: "([A-Z_]+)"').allMatches(srv).map((m) => m[1]!).toSet();
    expect(types, contains('BUSINESS_OWNER_SUCCESSION_REQUIRED'));
    final blockDefault = withdrawBlockLabel({'type': 'ZZZ_UNKNOWN', 'count': 1});
    final warnDefault = withdrawWarningLabel({'type': 'ZZZ_UNKNOWN', 'count': 1});
    expect(blockDefault, isNot(contains('ZZZ')));
    expect(warnDefault, isNot(contains('ZZZ')));
    for (final t in types) {
      final b = {'type': t, 'count': 2};
      final known = withdrawBlockLabel(b) != withdrawBlockLabel({'type': 'ZZZ_UNKNOWN', 'count': 2}) ||
          withdrawWarningLabel(b) != withdrawWarningLabel({'type': 'ZZZ_UNKNOWN', 'count': 2});
      expect(known, isTrue, reason: '$t 전용 문구 없음');
    }
    // 근로자 토스트도 대표 사업장 사유를 말한다(공용 표).
    expect(withdrawHardBlockMessage({'type': 'BUSINESS_OWNER_SUCCESSION_REQUIRED', 'count': 1}), contains('대표자로 지정된 사업장'));
    final settings = _read('lib/screens/common/settings_screen_account.dart');
    expect(settings, contains('String blockLabel(Map<String, dynamic> b) => withdrawBlockLabel(b);'));
    expect(settings, isNot(contains('final t => t,')));
    final a = _read('lib/services/auth_service.dart');
    expect(a, isNot(contains(r"'계정 삭제에 실패했습니다 (${e.code})'")));
  });

  test('AF-9 제한 거절 문구가 출처를 단정하지 않는다', () {
    final s = _read('functions/src/common/callable.ts');
    final i = s.indexOf('function srvAssertNoRestrictionForNewCommitment(');
    final body = s.substring(i, s.indexOf('\n}\n', i));
    final strings = RegExp(r'"([^"]*)"').allMatches(body.replaceAll(RegExp(r'//[^\n]*'), '')).map((m) => m[1]!);
    expect(strings.where((x) => x.contains('노쇼')), isEmpty);
    expect(body, contains('{code: "WORKER_RESTRICTED", restrictedUntilMs: untilMs}'));
  });
}
