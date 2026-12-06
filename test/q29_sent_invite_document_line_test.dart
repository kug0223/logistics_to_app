// [#4 / Q29 · 판정302 §3 · 12-05] 보낸 초대 관리 — 이름·만료만 보여 수락 전 '서류 확인' 단계가 숨어 있었다.
//   SID-01 판정: 서버 JSON 행 그대로 · 명단 배지와 같은 동의 판정식(reviewPurposeConsentOf) · INVITED 아니면 말하지 않음
//   SID-02 모델 getter 와 같은 식 하나(판정 복제 0)
//   SID-03 보낸 초대 시트 행이 그 한 줄을 그린다 · 추가 조회 0(applicantReview 는 전체 문서를 준다 — projection 은 capacity 만)
import 'dart:io';

import 'package:ALfit/widgets/admin/invite_state_label.dart';
import 'package:ALfit/widgets/dialogs/apply/document_access_consent.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('SID-01 판정', () {
    final v = DocumentAccessConsent.reviewPurposeVersions.first;
    expect(sentInviteDocumentLine({'status': 'INVITED', 'documentAccessConsentGiven': true, 'documentAccessConsentVersion': v}),
        '서류 열람 동의함 · 서류 확인이 끝나야 근로자가 수락할 수 있어요');
    expect(sentInviteDocumentLine({'status': 'INVITED', 'documentAccessConsentGiven': false}),
        '서류 열람 동의 전 · 근로자가 동의하면 서류를 확인할 수 있어요');
    // 검토 목적이 아닌 옛 버전 동의는 '동의함'이 아니다
    expect(sentInviteDocumentLine({'status': 'INVITED', 'documentAccessConsentGiven': true, 'documentAccessConsentVersion': 'old-v0'}),
        '서류 열람 동의 전 · 근로자가 동의하면 서류를 확인할 수 있어요');
    expect(sentInviteDocumentLine({'status': 'CONFIRMED', 'documentAccessConsentGiven': true, 'documentAccessConsentVersion': v}), isNull);
  });

  test('SID-02 판정식 하나', () {
    final m = File('lib/models/core/application_model.dart').readAsStringSync();
    expect(m.contains('reviewPurposeConsentOf(documentAccessConsentGiven, documentAccessConsentVersion);'), isTrue);
    expect(m.contains('static bool reviewPurposeConsentOf(bool given, String? version) =>'), isTrue);
  });

  test('SID-03 시트 행 · projection', () {
    final s = File('lib/widgets/admin/cards/admin_to_group_card_invites.dart').readAsStringSync();
    expect(s.contains('final docLine = sentInviteDocumentLine(inv);'), isTrue);
    expect(s.contains('if (docLine != null) ...['), isTrue);
    expect(s.contains("'purpose': 'applicantReview',"), isTrue);
    final q = File('functions/src/application/queries.ts').readAsStringSync();
    expect(q.contains('const isCapacityRead = purpose === "capacity";'), isTrue);
  });
}
