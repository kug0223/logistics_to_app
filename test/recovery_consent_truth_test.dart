// [R7-LEGAL.1A] 저장된 동의는 사용자가 실제로 보고 고른 것이어야 한다 — 동의 판정(TermsConsentPlan · StoredConsent).
//
// [L1 · 12-04] 옛 가입 복구 화면(RegistrationRecoveryScreen)은 서버에서 닫힌 길(옛 외국인 가입 재개 ·
//   recordTermsConsent 의 pending→active 닫힘)만 이어 앱에서 지웠다. 그 화면 위젯 시험(A1–A6 · C0-RRB · C0-LCK-Q)은
//   함께 지우고, 화면과 무관한 순수 판정 시험(A5-1 · A2-1 · A5-2 · A5-3 · A3-1)은 그대로 둔다.
//   같은 판정을 쓰는 재동의 화면은 legal_reconsent_consumer_test 가 본다.
import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/models/core/legal_terms_model.dart';
import 'package:ALfit/utils/terms_consent_plan.dart';

const _v = '2026.08';

LegalTermsItem _item(String id, String title, bool required_,
        {String version = _v}) =>
    LegalTermsItem(
      id: id,
      title: title,
      content: '$title 본문입니다.\n' * 3,
      isRequired: required_,
      version: version,
      order: 1,
    );

// [R7-PAYROLL-POLICY.5B] 서버가 판정한 시행 중 약관을 흉내낸다.
EffectiveLegalTerms _terms({String marketingVersion = _v}) =>
    EffectiveLegalTerms(
      serverNow: DateTime.utc(2026, 10, 8),
      upcoming: const [],
      items: [
      _item('service_terms', '서비스 이용약관', true),
      _item('privacy_policy', '개인정보 처리방침', true),
      _item('marketing_consent', '마케팅 정보 수신 동의 (선택)', false,
          version: marketingVersion),
      ],
    );

void main() {
  // ── 순수 판정 ──────────────────────────────────────────────────────

  test('A5-1 버전이 다른 과거 동의는 "받아 둔 동의"가 아니다', () {
    final items = _terms().activeItems;
    final stored = StoredConsent.parseMap({
      'service_terms': {'agreed': true, 'version': '2025.01'},
    });
    expect(TermsConsentPlan.isSatisfied(items.first, stored), isFalse);
    expect(
        // [R6-B J42] itemsNeedingChoice 삭제(앱 호출 0) — 같은 뜻: isSatisfied 가 아닌 항목
        items.where((i) => !TermsConsentPlan.isSatisfied(i, stored))
            .map((i) => i.id),
        containsAll(<String>['service_terms']));
  });

  test('A2-1 초기값은 받아 둔 동의만 true — 나머지는 전부 false', () {
    final items = _terms().activeItems;
    final stored = StoredConsent.parseMap({
      'service_terms': {'agreed': true, 'version': _v},
      'marketing_consent': {'agreed': false, 'version': _v},
    });
    final init = TermsConsentPlan.initialChoices(
        activeItems: items, stored: stored);
    expect(init['service_terms'], isTrue);
    expect(init['privacy_policy'], isFalse);
    expect(init['marketing_consent'], isFalse,
        reason: '거부했던 선택 항목이 다시 켜지면 안 된다');
  });

  // [R7-LEGAL.DEPLOY §14] DEV 최초 발행 직후 실제로 터진 경우.
  //
  //   발행 전에는 항목에 발행본 id 가 없어서 version 만 맞으면 "이미 받아 둔
  //   동의" 로 잡혔다. 발행 뒤에도 같은 규칙이면, 1B 이전 기록을 가진
  //   사용자가 재동의 화면에서 체크가 잠긴 채 payload 가 비어 아무것도
  //   보내지 못한다 — 할 일이 영원히 남는다.
  test('A5-2 발행본이 생긴 뒤, 발행본 id 없는 옛 기록은 다시 받아야 한다', () {
    final item = _item('service_terms', '서비스 이용약관', true)
        .copyWith(revisionId: 'service_terms__$_v');
    final stored = StoredConsent.parseMap({
      // 1B 이전 기록 — version 은 같지만 어떤 글인지 모른다.
      'service_terms': {'agreed': true, 'version': _v},
    });

    expect(TermsConsentPlan.isLocked(item, stored), isFalse,
        reason: '증명할 수 없는 기록으로 체크를 잠그면 안 된다');
    expect(
        // [R6-B J42] itemsNeedingChoice 삭제(앱 호출 0) — 같은 뜻: isSatisfied 가 아닌 항목
        [item].where((i) => !TermsConsentPlan.isSatisfied(i, stored))
            .map((i) => i.id),
        contains('service_terms'));
    final payload = TermsConsentPlan.buildPayload(
        activeItems: [item], stored: stored,
        choices: {'service_terms': true});
    expect(payload.containsKey('service_terms'), isTrue,
        reason: '보낼 것이 없으면 재동의가 끝나지 않는다');
  });

  test('A5-3 같은 발행본을 가리키는 기록은 다시 보내지 않는다', () {
    final item = _item('service_terms', '서비스 이용약관', true)
        .copyWith(revisionId: 'service_terms__$_v');
    final stored = StoredConsent.parseMap({
      'service_terms': {
        'agreed': true, 'version': _v, 'revisionId': 'service_terms__$_v',
      },
    });
    expect(TermsConsentPlan.isLocked(item, stored), isTrue);
    expect(
        TermsConsentPlan.buildPayload(
            activeItems: [item], stored: stored,
            choices: {'service_terms': true}),
        isEmpty,
        reason: '같은 값을 다시 보내면 최초 동의 시각이 밀린다');
  });

  test('A3-1 모양이 깨진 기록은 "동의함"으로 읽지 않는다', () {
    final stored = StoredConsent.parseMap({
      'service_terms': {'agreed': 'true', 'version': _v}, // bool 아님
      'privacy_policy': 'yes',
      'marketing_consent': {'version': _v}, // agreed 없음
    });
    expect(stored, isEmpty);
  });
}
