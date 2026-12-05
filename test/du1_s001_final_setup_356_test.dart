// [DU356] 약관 준비 판정(termsSubmitBlockReason) — 새 가입(signup_flow_controller)이 쓰는 공용 판정.
//   [L1 · 12-04] 옛 외국인 가입 화면(ForeignRegisterScreen · 서버 callableFinalizeForeignIdentity = LEGACY_SIGNUP_CLOSED)을
//   지우면서 그 화면 하네스 · 화면 정적 시험(G-2) · 화면 위젯 시험을 지웠다. 공용 판정 시험 G-1 은 그대로 둔다.
import 'package:flutter_test/flutter_test.dart';

import 'package:ALfit/models/core/legal_terms_model.dart';
import 'package:ALfit/utils/terms_submit_guard.dart';

Map<String, Object?> _termItem(String id, String title, bool req, int order) => <String, Object?>{
      'itemId': id,
      'version': 'v1',
      'title': title,
      'content': '$title 본문입니다. 시험용 짧은 글입니다.',
      'isRequired': req,
      'isActive': true,
      'order': order,
    };

Map<String, Object?> _termsResp(List<Map<String, Object?>> items) => <String, Object?>{
      'effectiveItems': items,
      'serverNowMs': DateTime.utc(2026, 11, 15).millisecondsSinceEpoch,
      'requiredIntegrity': <String, Object?>{'ok': true},
      'upcomingItems': <Object?>[],
    };

final _fullTerms = _termsResp([
  _termItem('service', '서비스 이용약관', true, 1),
  _termItem('privacy', '개인정보 수집 및 이용 동의', true, 2),
  _termItem('marketing', '마케팅 정보 수신 동의', false, 3),
]);
final _optionalOnly = _termsResp([_termItem('marketing', '마케팅 정보 수신 동의', false, 1)]);

void main() {
  group('DU356 약관 준비 판정', () {
    test('G-1 termsSubmitBlockReason — 로딩·실패·없음·필수 0·필수 미동의는 막고, 필수 모두 동의만 통과', () {
      final ok = EffectiveLegalTerms.fromServer(_fullTerms);
      final optOnly = EffectiveLegalTerms.fromServer(_optionalOnly);
      final cases = <({bool loading, String? error, EffectiveLegalTerms? terms, Map<String, bool> consent})>[
        (loading: true, error: null, terms: ok, consent: const {}),
        (loading: false, error: '약관을 불러오지 못했어요', terms: null, consent: const {}),
        (loading: false, error: null, terms: null, consent: const {}),
        (loading: false, error: null, terms: optOnly, consent: const {'marketing': true}),
        (loading: false, error: null, terms: ok, consent: const {'service': true}),
        (loading: false, error: null, terms: ok, consent: const {'service': true, 'privacy': true}),
        (loading: false, error: null, terms: ok, consent: const {'service': true, 'privacy': true, 'marketing': false}),
        (loading: false, error: null, terms: ok, consent: const {'service': true, 'privacy': true, 'marketing': true}),
      ];
      for (var i = 0; i < cases.length; i++) {
        final c = cases[i];
        final a = termsSubmitBlockReason(loading: c.loading, error: c.error, terms: c.terms, consent: c.consent);
        // 앞 5개(로딩·실패·없음·필수 0·필수 일부)는 막고, 필수 모두 동의(선택 무관) 3개는 통과.
        expect(a == null, i >= 5, reason: '$c');
      }
      expect(termsSubmitBlockReason(loading: false, error: null, terms: ok, consent: const {'service': true, 'privacy': true}), isNull);
      expect(termsSubmitBlockReason(loading: false, error: null, terms: optOnly, consent: const {'marketing': true}), isNotNull);
    });
  });
}
