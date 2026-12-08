// [DOCUMENT-VERIFICATION-INTEGRITY-R0] 제출 문서 무결성
//
// 이 파일이 고정하는 것:
//
//   1. 검증 판단은 기기 안에서 끝나지 않는다. 기기가 본 것은 **근거**로
//      서버에 건너가고, 상태는 서버가 정한다. 예전에는 OCR 결과가 경계를
//      넘지 않아서 무엇을 올렸든 결과가 같았다.
//
//   2. 기기 확인 통과는 '검증됨'이 아니다. 이름을 SELF_CHECK_PASSED로 둔다 —
//      AUTO_VERIFIED라고 부르면 지금 고치는 conflation을 이름만 바꿔 되만든다.
//      권위 있는 통과는 사람이 확인한 MANUAL_APPROVED 하나다.
//
//   3. OCR 실패·불일치 강행은 통과로 올라가지 않는다. 막지는 않는다 —
//      정상 사용자가 조명·카드 세대 차이로 걸리기 때문이다. 대신 기록한다.
//
//   4. 문서 경로는 그 사람의 것이어야 서명된다. rules로 막는 것만으로는
//      이미 심어진 값이 남는다 — 읽는 쪽에서 매번 본다.
//
//   5. 재업로드는 이전 판정을 물려받지 않는다.
//
//   6. 화면은 '업로드됨'을 '확인 완료'로 말하지 않는다.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'support/users_create_rule.dart';
import 'support/server_source.dart';

String _src(String p) {
  final f = File(p);
  if (!f.existsSync()) throw StateError('$p 를 찾지 못함');
  return readRepoSource(p);
}

String _codeOf(String b) =>
    b.split('\n').where((l) => !l.trimLeft().startsWith('//')).join('\n');

String _flat(String b) => b.replaceAll(RegExp(r'\s+'), ' ');

String _callableBody(String raw, String name) {
  final start = raw.indexOf('export const $name = onCall(');
  if (start < 0) throw StateError('$name 을 찾지 못함');
  final end = raw.indexOf('\n);', start);
  if (end < 0) throw StateError('$name 본문 끝을 찾지 못함');
  return raw.substring(start, end);
}

/// 선언 [from]부터 다음 선언 [to] 직전까지.
///
/// 중괄호 매칭을 쓰지 않는다 — 반환 타입이 객체 리터럴(`: {state: string; ...}`)
/// 이면 시그니처 안의 `{}`에서 먼저 닫혀 본문을 하나도 보지 못한다.
String _sliceOf(String raw, String from, String to) {
  final a = raw.indexOf(from);
  if (a < 0) throw StateError('$from 를 찾지 못함');
  final b = raw.indexOf(to, a + from.length);
  if (b < 0) throw StateError('$to 를 찾지 못함');
  return raw.substring(a, b);
}

const _cf = 'functions/src/index.ts';
const _rules = 'firestore.rules';
const _pickHelper = 'lib/utils/document_upload_helper.dart';
const _docScreen = 'lib/screens/common/document_management_screen.dart';
const _userModel = 'lib/models/core/user_model.dart';

void main() {
  final rawCf = _codeOf(_src(_cf));
  final cf = _flat(rawCf);
  final computeState = _flat(_sliceOf(rawCf,
      'function srvComputeDocumentState(', 'function srvIsOwnedStoragePath('));
  final ownedPath = _flat(_sliceOf(rawCf,
      'function srvIsOwnedStoragePath(', 'export const sendPasswordResetCode'));
  final markId = _flat(_callableBody(rawCf, 'callableMarkIdCardVerified'));
  final markBank = _flat(_callableBody(rawCf, 'callableMarkBankbookVerified'));
  final idUrl = _flat(_callableBody(rawCf, 'callableGetIdCardSignedUrl'));
  final bankUrl = _flat(_callableBody(rawCf, 'callableGetBankbookSignedUrl'));
  final review = _flat(_callableBody(rawCf, 'callableReviewUserDocument'));
  final apply = _flat(_callableBody(rawCf, 'callableApplyToTO'));
  final rules = _flat(_src(_rules));
  final pick = _flat(_codeOf(_src(_pickHelper)));
  final screen = _flat(_codeOf(_src(_docScreen)));
  final model = _flat(_codeOf(_src(_userModel)));

  group('R0 — 상태는 서버가 정한다', () {
    test('상태 집합이 상수로 고정돼 있다', () {
      for (final s in [
        'DOC_SUBMITTED = "SUBMITTED"',
        'DOC_SELF_CHECK_PASSED = "SELF_CHECK_PASSED"',
        'DOC_SELF_CHECK_OVERRIDDEN = "SELF_CHECK_OVERRIDDEN"',
        'DOC_MANUAL_REVIEW_REQUIRED = "MANUAL_REVIEW_REQUIRED"',
        'DOC_MANUAL_APPROVED = "MANUAL_APPROVED"',
        'DOC_MANUAL_REJECTED = "MANUAL_REJECTED"',
        'DOC_REUPLOAD_REQUIRED = "REUPLOAD_REQUIRED"',
      ]) {
        expect(cf, contains(s), reason: s);
      }
    });

    test("AUTO_VERIFIED라는 상태를 만들지 않는다", () {
      expect(cf.contains('"AUTO_VERIFIED"'), isFalse,
          reason: '기기 OCR은 서버가 확인할 수 없다 — 그 값에 검증이라는 이름을 붙이면 '
              '고치려는 conflation을 이름만 바꿔 되만든다');
    });

    test('매핑 지점이 하나다', () {
      // [R7-P4.4E.10A 갱신] 매핑 함수는 여전히 하나다.
      //   신분증만 입력이 달라졌다 — 식별번호 판정을 **서버가** 하고
      //   클라이언트가 올린 값을 덮어쓴 뒤 그 함수에 넘긴다. 앞 7자리로
      //   MATCHED 를 만들던 클라이언트 판정을 더 믿지 않기 때문이다(E10-B).
      //   통장사본은 종전대로 클라이언트 evidence 를 그대로 넘긴다.
      expect(cf, contains('function srvComputeDocumentState('));
      expect(markId, contains('srvComputeDocumentState(idSelfCheckForState)'));
      expect(markId, contains('identifier: srvIdentifierOutcome,'),
          reason: '식별번호 판정은 서버가 canonical 지문과 대조한다');
      expect(markBank, contains('srvComputeDocumentState(selfCheck)'));
    });

    test('근거가 없으면 SUBMITTED — 없음을 통과로 읽지 않는다', () {
      expect(computeState,
          contains('return {state: DOC_SUBMITTED, evidence: null};'));
    });

    test('OCR 실패·override는 통과로 올라가지 않는다', () {
      // [PII-DOC-R1.2] evidence가 bool 네 개에서 항목별 결과로 바뀌었다.
      //   고정하려던 불변식("강행·인식실패는 통과가 아니다")은 그대로다.
      expect(
        computeState,
        contains('if (overridden || ocrFailed) { '
            'return {state: DOC_SELF_CHECK_OVERRIDDEN, evidence}; }'),
      );
    });

    test('부분 일치도 통과가 아니다', () {
      // [PII-DOC-R1.2] "부분 일치"가 두 갈래로 나뉘었다:
      //   실제로 비교해서 다른 것 → OVERRIDDEN
      //   비교 자체를 못 한 것     → SUBMITTED (불일치가 아니다)
      //   어느 쪽도 PASSED가 아니라는 것이 원래 불변식이고, 그건 그대로다.
      expect(
          computeState,
          contains('if (nameOutcome === DOC_FIELD_MISMATCH || '
              'identifierOutcome === DOC_FIELD_MISMATCH) { '
              'return {state: DOC_SELF_CHECK_OVERRIDDEN, evidence}; }'));
      expect(
          computeState,
          contains('if (nameOutcome === DOC_FIELD_MATCHED && '
              'identifierOutcome === DOC_FIELD_MATCHED)'),
          reason: '둘 다 MATCHED일 때만 통과');
      final iPassed = computeState.indexOf('DOC_SELF_CHECK_PASSED');
      final iTail = computeState.lastIndexOf('DOC_SUBMITTED');
      expect(iPassed, greaterThan(0));
      expect(iTail, greaterThan(iPassed),
          reason: '마지막 분기가 SUBMITTED여야 미판정이 통과로 새지 않는다');
    });

    test('클라이언트가 보낸 상태 문자열을 쓰지 않는다', () {
      // request.data 구조분해에 state 계열 필드가 없어야 한다.
      for (final body in [markId, markBank]) {
        final d = body.substring(body.indexOf('request.data as {'),
            body.indexOf('};', body.indexOf('request.data as {')));
        expect(d.toLowerCase().contains('documentstate'), isFalse);
        expect(d.toLowerCase().contains('verified'), isFalse);
      }
    });
  });

  group('R0 — 기기는 판정하지 않고 근거만 만든다', () {
    test('선택 결과가 경로가 아니라 근거를 담는다', () {
      expect(pick, contains('class DocumentPickResult'));
      // [PII-DOC-R1.2] bool 두 개로는 "안 맞음"과 "안 봄"이 구분되지 않아
      //   항목별 결과(DocFieldOutcome)로 바뀌었다. 담는 것이 판정이 아니라
      //   근거라는 원래 계약은 그대로다.
      expect(pick, contains('final DocFieldOutcome nameOutcome;'));
      expect(pick, contains('final DocFieldOutcome identifierOutcome;'));
      expect(pick, contains('final bool ocrFailed;'));
      expect(pick, contains('final bool overridden;'));
      expect(pick, contains('Future<DocumentPickResult?> pickAndVerifyIdCard('));
      expect(pick, contains('Future<DocumentPickResult?> pickAndVerifyBankbook('));
    });

    test('OCR 실패 경로가 ocrFailed를 들고 간다', () {
      expect(pick, contains('path: image.path, ocrFailed: true, overridden: true'));
    });

    test('불일치 강행 경로가 overridden을 들고 간다', () {
      // [PII-DOC-R1.2] 신분증은 "무시한 불일치가 있을 때만" 강행으로 기록한다.
      // [PII-DOC-R1.3] 통장도 같은 규칙이 됐다 — 못 읽었거나 대조 기준이 없던
      //   제출에 없는 잘못을 붙이지 않는다. 고정하려던 것("사용자가 무시하고
      //   진행한 사실이 서버에 남는다")은 그대로다.
      expect(pick, contains('overridden: idHasMismatch'));
      expect(pick, contains('overridden: bkHadMismatch'));
      // OCR 자체가 실패한 제출은 여전히 무조건 강행으로 남는다.
      expect('overridden: true'.allMatches(pick).length,
          greaterThanOrEqualTo(2),
          reason: '신분증·통장 OCR 실패 분기');
    });

    test('예금주 검증을 skip한 경우를 일치로 부풀리지 않는다', () {
      // [PII-DOC-R1.2] 확인한 것이 없으면 '불일치'도 아니고 UNASSESSED다.
      // [PII-DOC-R1.3] 그 판정이 화면에서 OCR helper로 옮겨갔다 —
      //   화면과 서버가 같은 값을 보게 하기 위해서다. 불변식은 그대로.
      final ocr = _flat(_codeOf(_src('lib/utils/ocr_verification_helper.dart')));
      expect(ocr, contains('if (expectedName == null || expectedName.isEmpty) {'));
      expect(ocr, contains('holderOutcome = DocFieldOutcome.unassessed;'));
      // 화면은 그 결과를 읽기만 한다.
      expect(pick, contains("result['holderOutcome'] as DocFieldOutcome?"));
      expect(pick, contains("result['accountOutcome'] as DocFieldOutcome?"));
    });

    test('호출부가 근거를 CF로 보낸다', () {
      expect(screen, contains("'selfCheck': picked.selfCheck"));
      expect('picked.selfCheck'.allMatches(screen).length, 2,
          reason: '신분증·통장사본 두 경로');
    });
  });

  group('R0 — 경로 소유권', () {
    test('소유 판정이 한 곳에 있다', () {
      expect(cf, contains('function srvIsOwnedStoragePath('));
      expect(ownedPath, contains(r'return path.startsWith(`users/${ownerUid}/`);'));
      expect(ownedPath, contains('if (path.includes("..")) return false;'),
          reason: '경로 상위 탈출 차단');
    });

    test('두 Signed URL 모두 서명 직전에 확인한다', () {
      // [R7-P4.4E.11B §12 갱신] 통장사본 쪽 판정이 **artifact 종류까지**
      //   보도록 좁혀졌다. 소유자만 보던 술어로는 같은 사용자의 신분증이
      //   통장사본으로 서명됐다(급여 권한만으로 ID-CONSENT 경계 우회).
      //   "서명 직전에 확인한다"는 계약은 그대로이고 더 강해졌다.
      // [DOC-LATE-DELETE.7 · C 갱신] 예전 단언: srvIsOwnedStoragePath(storagePath, targetUserId). 서명 직전 확인은 그대로, 신분증 모양까지.
      expect(idUrl, contains('srvIsOwnedIdCardObjectPath(targetUserId, storagePath)'));
      expect(bankUrl,
          contains('srvResolveOwnedBankbookStoragePath(appUid, bbPointer)'));
      expect(bankUrl, isNot(contains('srvIsOwnedStoragePath(storagePath, appUid)')),
          reason: '넓은 술어가 남아 있으면 poisoned 포인터가 통과한다');
    });

    test('제출 경로도 같은 판정을 쓴다', () {
      // [R7-P4.4E.11B §29 갱신] writer·reader·delete 가 같은 통장사본 술어
      //   하나를 쓴다 — 세 곳이 다른 접두 규칙을 갖지 않는다.
      expect(markBank,
          contains('srvResolveOwnedBankbookStoragePath(callerUid, rawBbInput)'));
      expect(cf, contains('function srvIsOwnedBankbookStoragePath('));
      expect(cf, contains('function srvResolveOwnedBankbookStoragePath('));
    });

    test('rules가 통장사본 경로 필드를 클라이언트에서 막는다', () {
      expect(rules, contains("'bankbookImagePath', 'bankbookImageUrl',"));
      // [ALFIT-AUTH-KAKAO-ONBOARDING.1 · 판정278 C278-3] users create 가 전면 거부(if false)가 됐다 — 같은 결론(주입 불가)을 더 강하게 확인한다. 다시 열리면 옛 null 조건을 요구한다(support/users_create_rule.dart).
      expect(usersCreateDeniesField(rules, 'bankbookImagePath'), isTrue);
    });

    test('rules가 문서 상태 필드도 막는다', () {
      expect(rules, contains("'idCardDocumentState', 'idCardSelfCheck'"));
      expect(rules, contains("'bankbookDocumentState', 'bankbookSelfCheck',"));
    });
  });

  group('R0 — 재업로드는 이전 판정을 버린다', () {
    test('신분증 재업로드가 검토 결과를 지운다', () {
      expect(markId, contains('idCardReviewedBy: admin.firestore.FieldValue.delete()'));
      expect(markId, contains('idCardReviewedAt: admin.firestore.FieldValue.delete()'));
      expect(markId, contains('idCardReviewNote: admin.firestore.FieldValue.delete()'));
    });

    test('통장사본 재업로드도 동일', () {
      expect(markBank,
          contains('bankbookReviewedBy: admin.firestore.FieldValue.delete()'));
      expect(markBank,
          contains('bankbookReviewedAt: admin.firestore.FieldValue.delete()'));
    });

    test('상태는 늘 새로 계산된 값이 들어간다', () {
      expect(markId, contains('idCardDocumentState: idDoc.state'));
      expect(markBank, contains('bankbookDocumentState: bbDoc.state'));
    });
  });

  group('R0 — 사람의 판정', () {
    test('검토는 SUPER_ADMIN만', () {
      // [R2-T2] 공용 장치 requireSuperAdmin(uid, 거절 문구) — 장치 본문이 role === "SUPER_ADMIN" 아니면 permission-denied.
      expect(review, contains('await requireSuperAdmin(reviewerUid, "문서 검토 권한이 없습니다.");'));
      final guard = File('functions/src/common/guard.ts').readAsStringSync();
      expect(guard, contains('return callerData?.role === "SUPER_ADMIN";'));
      expect(guard, contains('if (!isSuperAdmin(data)) throw new HttpsError("permission-denied", deniedMessage);'));
    });

    test('반려·재등록 요구는 지원 자격도 내린다', () {
      expect(review, contains('patch["isIdVerified"] = false;'),
          reason: '상태만 바꾸고 지원이 계속 가능하면 반려가 아무 뜻도 갖지 못한다');
    });

    test('제출된 문서가 있어야 검토한다', () {
      expect(review, contains('제출된 문서가 없습니다'));
    });

    test('근로자에게 다음에 할 일을 알린다', () {
      expect(review, contains('다시 등록해 주세요'));
      expect(review, contains('type: "documentReviewed"'));
    });
  });

  group('R0 — 막힌 이유를 말한다', () {
    test('지원 차단 문구가 상태별로 갈린다', () {
      expect(apply, contains('신분증 확인이 반려되었습니다'));
      expect(apply, contains('신분증을 다시 등록해야 지원할 수 있습니다'));
      expect(apply.contains('신분증 인증 후 지원할 수 있습니다'), isFalse,
          reason: '이 값은 인증이 아니라 업로드를 뜻했다');
    });
  });

  group('R0 — 화면', () {
    test("'확인 완료'는 사람이 확인한 상태에만 쓴다", () {
      final i = screen.indexOf("case 'MANUAL_APPROVED':");
      expect(i, greaterThan(0));
      final approvedArm = screen.substring(i, i + 160);
      expect(approvedArm, contains("label: '확인 완료'"));
      // 기본 분기는 '제출 완료'다.
      expect(screen, contains("label: '제출 완료'"));
    });

    test('관리자 확인 중 / 다시 등록 필요 상태가 표현된다', () {
      expect(screen, contains("label: '관리자 확인 중'"));
      expect(screen, contains("label: '다시 등록 필요'"));
    });

    test("업로드만으로 '등록완료' 초록 체크를 띄우지 않는다", () {
      expect(screen.contains("Text('등록완료',"), isFalse);
    });

    test('모델이 서버 상태를 그대로 읽는다 — 다시 계산하지 않는다', () {
      expect(model, contains('String? get idCardDocumentState =>'));
      expect(model, contains('String? get bankbookDocumentState =>'));
      expect(model, contains('bool get idCardNeedsReupload =>'));
      expect(model, contains('bool get idCardAwaitsReview =>'));
    });
  });

  group('R0 — 민감정보', () {
    test('selfCheck 원문을 로그에 남기지 않는다', () {
      expect(
        RegExp(r'console\.(info|log|warn|error)\([^)]*selfCheck\b').hasMatch(markId),
        isFalse,
      );
      expect(markId, contains('evidence=\${idDoc.evidence ? "present" : "none"}'));
    });
  });
}
