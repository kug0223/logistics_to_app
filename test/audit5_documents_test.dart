// [12-06 감사5] 서류·지원 준비 영역 — 서버 계약과 화면 안내를 맞춘다.
//   DOC-1 신분증 등록 callable 이 예외 없이 "받지 않음"을 돌려주면 성공이 아니다(서버 사유 전부에 전용 안내)
//   DOC-2 서류 동작 실패: 결과 모름은 실패로 단정하지 않음 · 서버 사유 꼬리표는 떼고 문구만
//   DOC-3 계좌 대화상자 결과가 지금 값과 같으면 서버를 부르지 않는다(서버는 호출마다 통장사본을 지움)
//   DOC-4 생년월일 = 달력일(UTC 자정 저장 · 옛 KST 자정 저장 모두 같은 날)
//   DOC-5 화면 연결 구조(성공 토스트 전 결과 확인 · 실패 문구 공용 · 세무 상태 전달 · 진입 시 다시 읽기)
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/models/core/user_model.dart';
import 'package:ALfit/utils/bank_edit_change.dart';
import 'package:ALfit/utils/server_reject_codes.dart';

FirebaseFunctionsException _fx(String code, {String message = ''}) =>
    FirebaseFunctionsException(code: code, message: message);

void main() {
  test('DOC-1 받지 않은 제출 = 성공 아님 · 서버 사유마다 전용 안내', () {
    expect(documentSubmitNotAcceptedMessage(null), isNull);
    expect(documentSubmitNotAcceptedMessage({'success': true}), isNull);
    final fallback = documentSubmitNotAcceptedMessage({'success': false, 'stale': true, 'reason': '__x__'});
    expect(fallback, isNotNull);
    // 서버가 돌려주는 사유 원문을 읽어 하나도 기본 안내로 떨어지지 않는지 본다.
    final src = File('functions/src/profile/documents.ts').readAsStringSync();
    final reasons = RegExp(r'return \{version: null, curPath, reason: "([a-z-]+)"\}')
        .allMatches(src).map((m) => m.group(1)!).toSet();
    expect(reasons, containsAll(['stale-seq', 'missing-seq', 'retiring-path', 'account-deleting', 'nationality-changed']));
    for (final r in reasons) {
      final m = documentSubmitNotAcceptedMessage({'success': false, 'stale': true, 'reason': r});
      expect(m, isNot(fallback), reason: r);
    }
  });

  test('DOC-2 서류 동작 실패 문구', () {
    for (final c in ['deadline-exceeded', 'unavailable', 'internal', 'aborted']) {
      expect(documentActionErrorMessage(_fx(c), action: '신분증 삭제'), contains('결과를 확인하지 못했어요'), reason: c);
    }
    expect(
        documentActionErrorMessage(
            _fx('failed-precondition', message: 'NATIONALITY_UNCONFIRMED 신분증 또는 외국인등록증을 먼저 등록해 주세요.'),
            action: '급여정보 저장'),
        '신분증 또는 외국인등록증을 먼저 등록해 주세요.');
    expect(documentActionErrorMessage(_fx('failed-precondition', message: '사용자 이름이 등록되지 않았습니다.'), action: '급여정보 저장'),
        '사용자 이름이 등록되지 않았습니다.');
    expect(documentActionErrorMessage(Exception('x'), action: '신분증 등록'), '신분증 등록하지 못했어요 · 잠시 뒤 다시 시도해 주세요');
  });

  test('DOC-3 계좌 값이 같으면 부르지 않는다', () {
    final u = UserModel.fromMap({'bankName': '국민', 'accountNumber': '123-45-678', 'accountHolder': 'KIM'}, 'u');
    expect(bankEditUnchanged(u, '국민', '12345678', null), isTrue);
    expect(bankEditUnchanged(u, '국민', '12345678', 'KIM'), isTrue);
    expect(bankEditUnchanged(u, '국민', '12345679', null), isFalse);
    expect(bankEditUnchanged(u, '신한', '12345678', null), isFalse);
    expect(bankEditUnchanged(u, '국민', '12345678', 'LEE'), isFalse);
    expect(bankEditUnchanged(UserModel.fromMap({}, 'u'), '국민', '1', null), isFalse);
    expect(bankEditUnchanged(null, '국민', '1', null), isFalse);
  });

  test('DOC-4 생년월일 달력일', () {
    final utcMidnight = Timestamp.fromDate(DateTime.utc(1990, 3, 5));
    final kstMidnight = Timestamp.fromDate(DateTime.utc(1990, 3, 4, 15)); // 1990-03-05 00:00 KST
    for (final t in [utcMidnight, kstMidnight]) {
      final d = UserModel.birthCalendarDayOf(t)!;
      expect([d.year, d.month, d.day], [1990, 3, 5]);
    }
    expect(UserModel.fromMap({'birthDate': utcMidnight}, 'u').birthDate!.day, 5);
  });

  test('DOC-5 화면 연결 구조', () {
    final doc = File('lib/screens/common/document_management_screen.dart').readAsStringSync();
    final sec = File('lib/screens/common/document_management_screen_sections.dart').readAsStringSync();
    expect(doc, contains('documentSubmitNotAcceptedMessage(markResult)'));
    expect(doc.indexOf('documentSubmitNotAcceptedMessage(markResult)'), lessThan(doc.indexOf("showSuccess('신분증이 등록되었습니다')")));
    expect(doc, isNot(contains("'신분증 등록에 실패했습니다'")));
    expect(doc, isNot(contains("'신분증 삭제에 실패했습니다'")));
    expect(doc, isNot(contains("'계정 정보가 완전하지 않습니다. 이름을 먼저 등록해 주세요.'")));
    expect(doc, contains('_refreshOnEntry();'));
    expect(sec, contains('bankEditUnchanged('));
    expect(sec, contains('final saved = await _saveBankInfo('));
    // 세무 상태로 판정한 뒤 지원 준비 화면을 여는 곳은 같은 세무 상태를 넘긴다.
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      final s = f.readAsStringSync();
      if (f.path.endsWith('apply_prerequisites_screen.dart')) continue; // 사용법 주석
      if (!s.contains('ApplyPrerequisitesScreen.show(') || !s.contains('taxStatus: ')) continue;
      for (final m in RegExp(r'ApplyPrerequisitesScreen\.show\(([^;]*)\);').allMatches(s)) {
        expect(m.group(1), contains('taxStatus:'), reason: f.path);
      }
    }
  });
}
