// [12-06 핵심 흐름 점검] 서버 거절 문구 표시 — 공통 거르기 한 곳(server_reject_codes.dart)을 지나게 하는 구조 시험.
//
//   SMD-01 userFacingServerMessage — 앞 사유 코드 꼬리표는 떼고, 개발 문장(영문 필드·식별자)은 버린다
//   SMD-02 wageActionErrorMessage — 이미 처리됨 · 결과 모름은 '실패'로 단정하지 않는다 · 영문 섞인 서버 문구는 공통 안내
//   SMD-03 화면·서비스가 서버 문구를 직접 띄우지 않는다(`e.message ??` · `${e.message}` 를 토스트·대화상자에 넣기 금지)
//   SMD-04 예외 문자열 벗기기(`toString().replace…('Exception: ')`) 는 기존 상한 목록만 — 새 곳 금지
import 'dart:io';

import 'package:ALfit/utils/server_reject_codes.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter_test/flutter_test.dart';

FirebaseFunctionsException _fx(String code, String? message, [Object? details]) =>
    FirebaseFunctionsException(code: code, message: message ?? '', details: details);

void main() {
  test('SMD-01 서버 문구 거르기', () {
    expect(userFacingServerMessage('NATIONALITY_UNCONFIRMED 신분증 또는 외국인등록증을 먼저 등록해 주세요.'),
        '신분증 또는 외국인등록증을 먼저 등록해 주세요.');
    expect(userFacingServerMessage('LEGAL_RECONSENT_REQUIRED 변경된 약관에 동의한 뒤 지원할 수 있어요.'),
        '변경된 약관에 동의한 뒤 지원할 수 있어요.');
    expect(userFacingServerMessage('업무 모집 인원 정보가 누락되어 지원할 수 없습니다. (wdId=abc)'), isNull);
    expect(userFacingServerMessage('appliedScheduledBreakMinutes는 0 이상이어야 합니다.'), isNull);
    expect(userFacingServerMessage('[Fix-A] 슬롯 오류'), isNull);
    expect(userFacingServerMessage('방금 마감된 업무입니다.'), '방금 마감된 업무입니다.');
    expect(userFacingServerMessage('휴게시간(90분)이 실제 근무 시간(60분)보다 길어요 · 휴게시간을 확인해 주세요'),
        '휴게시간(90분)이 실제 근무 시간(60분)보다 길어요 · 휴게시간을 확인해 주세요');
    expect(userFacingServerMessage(null), isNull);
    expect(userFacingServerMessage('   '), isNull);
  });

  test('SMD-02 급여 처리 실패 안내', () {
    final already = _fx('failed-precondition', '이미 처리된 급여입니다.', {'code': 'WAGE_ALREADY_PROCESSED'});
    expect(wageActionErrorMessage(already, action: '급여 확정'), contains('이미 처리된 급여'));
    expect(wageActionMayHaveApplied(already), isTrue);

    final timeout = _fx('deadline-exceeded', 'DEADLINE_EXCEEDED');
    expect(wageActionErrorMessage(timeout, action: '급여 확정'), contains('결과를 확인하지 못했어요'));
    expect(wageActionMayHaveApplied(timeout), isTrue);

    final english = _fx('invalid-argument', 'breakMinutes(90) = appliedScheduledBreakMinutes(30) …');
    final m = wageActionErrorMessage(english, action: '급여 수정');
    expect(m, '급여 수정하지 못했어요 · 잠시 뒤 다시 시도해 주세요');
    expect(wageActionMayHaveApplied(english), isFalse);

    final korean = _fx('invalid-argument', '휴게시간 합계가 맞지 않아요 · 다시 계산해 주세요', {'code': 'BREAK_BREAKDOWN_INVALID'});
    expect(wageActionErrorMessage(korean, action: '급여 확정'), '휴게시간 합계가 맞지 않아요 · 다시 계산해 주세요');
  });

  test('SMD-05 actionErrorMessage — 서버 예외·감싼 예외 모두 같은 거르기', () {
    expect(actionErrorMessage(_fx('failed-precondition', '서명할 수 없는 계약서 상태입니다: void'), fallback: 'F'), 'F');
    expect(actionErrorMessage(_fx('failed-precondition', '초대가 만료됐어요.'), fallback: 'F'), '초대가 만료됐어요.');
    expect(actionErrorMessage(Exception('연장 제안이 이미 처리됐어요.'), fallback: 'F'), '연장 제안이 이미 처리됐어요.');
    expect(actionErrorMessage(Exception('DEADLINE_EXCEEDED'), fallback: 'F'), 'F');
    expect(actionErrorMessage(StateError('x'), fallback: 'F'), 'F');
  });

  List<File> dartFiles() => Directory('lib')
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('.dart'))
      .toList();

  test('SMD-03 서버 문구를 토스트·대화상자에 직접 넣지 않는다', () {
    final pat = RegExp(r'show(Error|Warning|Info)\([^;]*(e\.message\s*\?\?|\$\{e\.message\}|\(e\.message\))');
    final offenders = <String>[];
    for (final f in dartFiles()) {
      final lines = f.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        if (pat.hasMatch(lines[i])) offenders.add('${f.path.replaceAll('\\', '/')}:${i + 1}');
      }
    }
    expect(offenders, isEmpty,
        reason: '서버 문구는 adminActionErrorMessage · wageActionErrorMessage · ApiErrorCopy 로 거른 뒤 보인다');
  });

  test('SMD-04 예외 문자열 벗기기는 기존 상한 목록만', () {
    // [12-06 같은 유형 점검] 계약 서명·중간정산·멤버 초대·계약 연장 6곳은 actionErrorMessage 로 옮겼다 — 로그인 2곳만 남음.
    const ceiling = {
      'lib/providers/user_provider_session.dart': 2,
      'lib/utils/server_reject_codes.dart': 1, // actionErrorMessage 공통 거르기 자체
    };
    final pat = RegExp(r"toString\(\)\.replace(All|First)\('Exception: '");
    final over = <String>[];
    for (final f in dartFiles()) {
      final p = f.path.replaceAll('\\', '/');
      final n = pat.allMatches(f.readAsStringSync()).length;
      if (n > (ceiling[p] ?? 0)) over.add('$p $n');
    }
    expect(over, isEmpty, reason: '새 화면은 ApiErrorCopy.toast(ApiError.from(e), action: …) 를 쓴다');
  });
}
