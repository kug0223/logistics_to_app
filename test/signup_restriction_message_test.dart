// [DOC-DEV-ROLLOUT.9] 외국인 가입 확정의 재가입 제한 안내 — 서버 문장으로 기간 제한/재가입 불가만 가르고,
//   날짜·기간은 만들지 않는다. 서버 문장은 functions/src/index.ts callableFinalizeForeignIdentity 의 것.
import 'dart:io';

import 'package:ALfit/services/auth/signup_api.dart';
import 'package:ALfit/services/auth_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'support/server_source.dart';

void main() {
  final m = AuthService.signupRestrictionMessage;

  test('SR-1 서버가 영구 제한이라고 말하면 재가입 불가', () {
    expect(m('이용 정책 위반으로 재가입이 영구 제한된 계정입니다.'), '현재 이 계정은 재가입할 수 없어요.');
  });

  test('SR-2 탈퇴 후 기간 제한 — 날짜·일수를 만들지 않는다', () {
    final t = m('탈퇴 후 1개월이 지난 후 재가입 가능합니다.');
    expect(t, contains('재가입 제한 기간'));
    expect(RegExp(r'\d').hasMatch(t), isFalse, reason: '종료 시각을 받지 않았으므로 숫자(날짜·일수)가 없다');
    expect(t.contains('재가입할 수 없어요'), isFalse, reason: '기한 있는 제한을 영구처럼 말하지 않는다');
  });

  test('SR-3 그 밖·문장 없음 → 사실만 말하는 일반 문구(영구·기간 추정 없음 · 원문 노출 없음)', () {
    for (final s in [null, '', 'permission-denied', '내부 오류 at srvX: uid=abc']) {
      final t = m(s);
      expect(t, '가입이 제한된 계정이에요.');
      expect(t.contains('uid'), isFalse);
    }
  });

  test('SR-4 서버 문장이 바뀌면 이 시험이 알려 준다 — 두 문장은 지금 서버 원문에 있다', () {
    // [ALFIT-AUTH-KAKAO-ONBOARDING.1 갱신] 이 두 문장을 내던 옛 외국인 가입 finalize 는 닫혔다(LEGACY_SIGNUP_CLOSED · 판정278 §2).
    //   서버가 더는 이 문장을 보내지 않으므로, 문장 대신 **새 가입의 같은 사실**이 구조화 reason 으로
    //   오는지와 앱이 그것을 같은 뜻으로 말하는지를 고정한다(문장 파싱 0 — server_api_1 공통 규칙).
    final src = readRepoSource('functions/src/index.ts');
    expect(src, isNot(contains('"이용 정책 위반으로 재가입이 영구 제한된 계정입니다."')));
    final core = readRepoSource('functions/src/auth/signup_core.ts') +
        readRepoSource('functions/src/auth/auth_kakao.ts');
    expect(core, contains('REREGISTER_BLACKLISTED'));
    expect(core, contains('REREGISTER_COOLDOWN'));
    expect(SignupCopy.reasonMessage('REREGISTER_BLACKLISTED'), m('…영구 제한된 계정입니다.'));
    expect(SignupCopy.reasonMessage('REREGISTER_COOLDOWN'), startsWith('탈퇴 후 재가입 제한 기간이라'));
  });

  // [DOC-APP-CLOSEOUT.10] failed-precondition — 같은 코드의 두 사유를 나눈다.
  //   [L1 · 12-04] 이 매핑(AuthService.finalizePreconditionMessage)은 닫힌 옛 외국인 가입 finalize 전용이라
  //   그 함수와 FP-1~3 을 지웠다. 새 가입의 같은 사실(구조화 reason)은 FP-4 가 본다.
  test('FP-4 두 문장은 서버 원문에 있고, 새 가입은 구조화 reason 으로 같은 안내를 한다', () {
    // [ALFIT-AUTH-KAKAO-ONBOARDING.1 갱신] 나이 문장을 내던 옛 finalize 는 닫혔다. 새 가입은 KG 확인(verifyPassAuth signup)에서
    //   구조화 reason UNDER_AGE 로 거절한다 — 앱은 같은 나이 안내를 말한다. 탈퇴 동결 문장은 서버에 그대로 있다.
    final src = readRepoSource('functions/src/index.ts');
    expect(src, contains('"탈퇴 처리 중인 계정입니다."'));
    expect(readRepoSource('functions/src/auth/auth_kakao.ts') +
        readRepoSource('functions/src/auth/signup_core.ts'), contains('UNDER_AGE'));
    expect(SignupCopy.reasonMessage('UNDER_AGE'), contains('만 19세 이상만 가입할 수 있어요'));
    expect(readRepoSource('lib/services/auth_service.dart').contains('finalizePreconditionMessage'), isFalse);
  });

  test('SR-5 재가입 제한 안내는 이 함수 한 곳을 쓴다(새 가입 signup_api · L1 뒤 옛 finalize 매핑 삭제)', () {
    expect(readRepoSource('lib/services/auth/signup_api.dart'),
        contains("AuthService.signupRestrictionMessage('영구 제한')"));
    final src = readRepoSource('lib/services/auth_service.dart');
    expect(src.contains("'가입이 제한된 계정입니다. 고객센터에 문의해주세요.'"), isFalse);
  });
}
