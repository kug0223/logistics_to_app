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
  test('AF-1 앱 시간 한도 ≥ 서버 timeoutSeconds', () {
    final def = RegExp(r'export const (\w+)\s*=\s*onCall\(([\s\S]{0,600}?)async \(request');
    final bad = <String>[];
    var checked = 0;
    for (final f in _ts('functions/src')) {
      for (final m in def.allMatches(f.readAsStringSync())) {
        final t = RegExp(r'timeoutSeconds:\s*(\d+)').firstMatch(m[2]!);
        if (t == null) continue;
        final fn = ApiFns.all.where((a) => a.name == m[1]).firstOrNull;
        if (fn == null) continue; // 앱이 부르지 않는 관리 도구
        checked++;
        if (fn.timeoutSec < int.parse(t[1]!)) bad.add('${m[1]} 앱 ${fn.timeoutSec} < 서버 ${t[1]}');
      }
    }
    expect(checked, greaterThanOrEqualTo(6), reason: '탐지기가 서버 정의를 읽는다');
    expect(bad, isEmpty);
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
