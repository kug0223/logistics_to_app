// [CONSENT-R4d 후보 사본] 원본 A/test/renewal_consent_inheritance_test.dart sha256=471b919517785b7228b4ada01c34333a091816f893ee742bf2e336a981058946 · 바뀐 자리는 R/work/consent-copy-preparation-r4d-20261119/manifests/test_change_map.tsv
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'support/server_source.dart';

// ═══════════════════════════════════════════════════════════════
// DS-08B.3 RENEWAL-CONSENT-INHERITANCE-ALIGNMENT
//
// [DOCUMENT-ACCESS-CONSENT-RENEWAL-POLICY]
// 동일 고용관계의 계약 갱신은 원 application의 서류 접근 사전동의를
// 그대로 승계한다. 갱신마다 재동의를 받지 않는다.
//
// 감사에서 두 갱신 경로가 상반된 구현을 갖고 있었다.
//   자동 갱신(processContractRenewalChecks) — 화이트리스트 누락 → 승계 안 됨
//   수동 갱신(callableCreateContractRenewal) — ...freshData 스프레드 → 승계됨
// 이 테스트는 두 경로가 같은 승계 계약을 갖는 상태를 고정한다.
//
// 서버 동작은 emulator 없이 실행할 수 없으므로 구조 수준 고정이다.
// ═══════════════════════════════════════════════════════════════

const _indexPath = 'functions/src/index.ts';

/// 승계 대상 3개 필드. given과 version이 함께 움직여야 한다.
const _consentFields = [
  'documentAccessConsentGiven',
  'idCardConsentGiven',
  'documentAccessConsentVersion',
];

String _source() => readRepoSource(_indexPath);

/// 주석 줄을 제거한 사본. 설명 주석이 배선 스캔에 잡히는 것을 막는다.
String _codeOf(String body) => body
    .split('\n')
    .where((l) => !l.trimLeft().startsWith('//'))
    .join('\n');

/// 시작 마커부터 종료 마커까지 잘라낸다.
String _between(String source, String startMarker, String endMarker) {
  final start = source.indexOf(startMarker);
  expect(start, isNot(-1), reason: '$startMarker 를 찾지 못함');
  final end = source.indexOf(endMarker, start);
  expect(end, isNot(-1), reason: '$startMarker 이후 $endMarker 를 찾지 못함');
  return source.substring(start, end);
}

/// `export const <name> = onCall(` 부터 괄호 짝을 맞춰 callable 전체를 잘라낸다.
String _callableBody(String source, String name) {
  final start = source.indexOf('export const $name = onCall(');
  expect(start, isNot(-1), reason: '$name 을 찾지 못함');
  var depth = 0;
  for (var i = source.indexOf('(', start); i < source.length; i++) {
    final c = source[i];
    if (c == '(') depth++;
    if (c == ')') {
      depth--;
      if (depth == 0) return source.substring(start, i + 1);
    }
  }
  fail('$name 본문의 끝을 찾지 못함');
}

/// "원본에 있으면 복사, 없으면 만들지 않음" 형태.
String _inheritGuard(String field) => '$field !== undefined';

/// `field: freshData.field` — 줄바꿈·들여쓰기에 무관하게 매칭한다.
bool _inheritsFromOriginal(String body, String field) =>
    RegExp('$field:\\s*freshData\\.$field').hasMatch(body);

void main() {
  late String source;
  late String autoRenewal;

  /// D-0 '미결정' 블록만. [autoRenewal] 은 D-15 리마인더까지 포함하므로
  /// "아무것도 쓰지 않는다" 를 그 창으로 보면 리마인더의 알림 write 에 걸린다.
  late String d0NoDecision;
  late String manualRenewal;

  setUpAll(() {
    source = _source();
    // 갱신 스케줄러 전체 — D-15 리마인더 + D-0 미결정 조정
    autoRenewal = _codeOf(_between(
      source,
      'async function processContractRenewalChecks',
      '"renewalDecision", "==", "TERMINATE"',
    ));
    d0NoDecision = _codeOf(_between(
      source,
      '.where("workEndDate", ">=", d0Start)',
      '"renewalDecision", "==", "TERMINATE"',
    ));
    manualRenewal =
        _codeOf(_callableBody(source, 'callableAcceptRenewalProposal'));
  });

  // ───────────────────────────────────────────────────────────
  // ───────────────────────────────────────────────────────────
  // [AUTO-RENEW-POLICY] 자동 갱신 경로는 이제 아무것도 만들지 않는다.
  //
  //   무응답을 1개월 자동 연장으로 읽던 블록을 걷어냈다. 침묵은 합의가
  //   아니고, 확정은 약속이다. 그래서 **승계할 문서 자체가 없다** —
  //   승계 계약은 수동 갱신 하나에만 남는다.
  //
  //   이 그룹들은 "자동도 승계한다"가 아니라 "자동은 만들지 않는다"를
  //   고정한다. 자동 갱신이 되살아나면 여기가 먼저 깨진다.
  // ───────────────────────────────────────────────────────────
  group('DS08B3-01 자동 갱신 — 만들지 않으므로 승계도 없다', () {
    for (final field in _consentFields) {
      test('$field 을 자동 경로가 복사하지 않는다', () {
        expect(_inheritsFromOriginal(autoRenewal, field), isFalse,
            reason: '자동 갱신은 새 Application 을 만들지 않는다');
      });
    }

    test('자동 경로가 새 Application 을 쓰지 않는다', () {
      expect(d0NoDecision.contains('tx.set('), isFalse);
      expect(d0NoDecision.contains('newAppRef'), isFalse);
      expect(autoRenewal.contains('status: "CONFIRMED"'), isFalse);
    });

    test('정책이 코드에 적혀 있다', () {
      // 주석까지 포함해 읽는다 — 정책 문장은 주석이 맞는 자리다.
      expect(source.contains('[AUTO-RENEW-POLICY]'), isTrue);
      expect(
        source.contains('Core V1 does not infer renewal consent from inactivity.'),
        isTrue,
      );
    });
  });

  group('DS08B3-02 자동 갱신 — 동의를 만들어내지 않는다', () {
    test('true를 강제로 만들어내지 않는다', () {
      for (final field in _consentFields) {
        expect(autoRenewal.contains('$field: true'), isFalse,
            reason: '$field 에 리터럴 true를 쓰면 안 된다');
      }
    });

    test('기본값으로 true를 채우지 않는다', () {
      for (final field in _consentFields) {
        expect(autoRenewal.contains('$field ?? true'), isFalse);
      }
    });

    test('동의 필드를 아예 건드리지 않는다', () {
      for (final field in _consentFields) {
        expect(autoRenewal.contains(field), isFalse, reason: field);
      }
    });
  });

  group('DS08B3-03 자동 갱신 — 쓰지 않는다', () {
    test('어떤 write 도 하지 않는다', () {
      for (final write in ['tx.set(', 'tx.update(', '.add(', '.delete()']) {
        expect(d0NoDecision.contains(write), isFalse, reason: write);
      }
    });

    test('renewalDecision 을 추측해 기록하지 않는다', () {
      expect(autoRenewal.contains('renewalDecision: "EXTEND"'), isFalse);
      expect(autoRenewal.contains('renewalDecision: "TERMINATE"'), isFalse);
      expect(autoRenewal.contains('renewedToApplicationId'), isFalse);
    });

    test('거짓 연장 알림을 보내지 않는다', () {
      expect(d0NoDecision.contains('contractRenewed'), isFalse);
      expect(autoRenewal.contains('type: "contractRenewed"'), isFalse);
      expect(autoRenewal.contains('자동 연장되었습니다'), isFalse);
    });
  });

  group('DS08B3-04 수동 갱신 — 승계 계약 유지', () {
    for (final field in _consentFields) {
      test('$field 승계가 명시돼 있다', () {
        expect(_inheritsFromOriginal(manualRenewal, field), isTrue);
      });
    }

    test('원본 스프레드 기반 복사도 그대로 유지된다', () {
      expect(manualRenewal.contains('...freshData'), isTrue,
          reason: '수동 갱신 semantics를 바꾸지 않는다');
    });

    test('수동 갱신도 true를 만들어내지 않는다', () {
      for (final field in _consentFields) {
        expect(manualRenewal.contains('$field: true'), isFalse);
      }
    });
  });

  group('DS08B3-05 승계 경로는 수동 하나다', () {
    test('수동만 조건부 승계 형태를 쓴다', () {
      for (final field in _consentFields) {
        expect(manualRenewal.contains(_inheritGuard(field)), isTrue,
            reason: '$field — 수동 갱신은 승계한다');
        expect(autoRenewal.contains(_inheritGuard(field)), isFalse,
            reason: '$field — 자동 갱신은 만들지 않으므로 승계도 없다');
      }
    });

    test('수동이 freshData 를 source 로 쓴다', () {
      for (final field in _consentFields) {
        expect(manualRenewal.contains('freshData.$field'), isTrue);
      }
    });

    test('자동 경로가 다른 근거(users·신분증)로 동의를 추정하지 않는다', () {
      expect(autoRenewal.contains('isIdVerified'), isFalse);
      expect(autoRenewal.contains('idCardAccessRequests'), isFalse);
    });
  });

  group('DS08B3-06 version 동반 승계', () {
    test('given만 승계하고 version을 빠뜨리지 않는다', () {
      // [AUTO-RENEW-POLICY] 승계가 일어나는 경로는 수동 하나다.
      final hasGiven =
          _inheritsFromOriginal(manualRenewal, 'documentAccessConsentGiven');
      final hasVersion =
          _inheritsFromOriginal(manualRenewal, 'documentAccessConsentVersion');
      expect(hasGiven && hasVersion, isTrue,
          reason: 'given과 version은 같은 snapshot으로 함께 움직여야 한다');
    });

    test('새 consent version을 만들지 않는다', () {
      for (final body in [autoRenewal, manualRenewal]) {
        expect(body.contains('documentAccessConsentVersion: "'), isFalse,
            reason: '갱신 경로에서 버전 문자열을 새로 쓰면 안 된다');
      }
    });

    test('버전을 쓰는 곳은 지원 경로뿐이다', () {
      // [PII-B4-R1] 버전을 읽던 grant 분기가 사라졌다. 지원 경로 기록은 그대로다.
      //   확정 auto-grant 와 그 만료 공식(calcPreConsentIdCardExpiryMs,
      //   isDocumentAccessConsentV2)이 함께 제거됐다. 계산할 접근 창이
      //   없다. 지금의 계약은 test/tax_identity_review_contract_test.dart.
      expect(_codeOf(source).contains('documentAccessConsentVersion'), isTrue);
      expect(_codeOf(source).contains('isDocumentAccessConsentV2'), isFalse);
    });
  });

  group('DS08B3-07 접근권 생성 — DS-08B.4에서 v2 한정으로 열림', () {
    // DS-08B.3 시점에는 두 갱신 경로 모두 grant를 만들지 않았다.
    // DS-08B.4에서 v2 동의 승계 건에 한해 생성하도록 열었고,
    // v1/legacy cohort는 여전히 생성하지 않는다.
    test('자동 갱신은 v2 동의일 때만 grant를 만든다', () {
      // [PII-B4-R1] 자동 갱신도 grant 를 만들지 않는다.
      //   확정 auto-grant 와 그 만료 공식(calcPreConsentIdCardExpiryMs,
      //   isDocumentAccessConsentV2)이 함께 제거됐다. 계산할 접근 창이
      //   없다. 지금의 계약은 test/tax_identity_review_contract_test.dart.
      expect(autoRenewal.contains('idCardAccessRequests'), isFalse);
    });

    test('수동 갱신은 CONTRACT_PENDING 생성 시점에 grant를 만들지 않는다', () {
      expect(manualRenewal.contains('idCardAccessRequests'), isFalse);
      expect(manualRenewal.contains('grantSource'), isFalse);
      expect(manualRenewal.contains('expiresAt'), isFalse);
    });

    test('auto-grant 생성은 확정 callable에도 그대로 있다', () {
      // [PII-B4-R1] 갱신·확정 양쪽의 auto-grant가 모두 제거됐다.
      //   확정이 만들던 신분증 auto-grant 자체가 제거됐다.
      //   확정은 근무 약속이지 신분증 열람 사유가 아니다.
      //   지금의 계약은 test/tax_identity_review_contract_test.dart.
      final all = _codeOf(source);
      expect(all.contains('ensureIdCardGrantForConfirmedApplication'), isFalse);
      expect(all.contains('grantSource: "pre_consent",'), isFalse);
    });
  });

  group('DS08B3-08 사용자 노출 문구 무변경', () {
    test('지원 동의 문구가 v2 문안이다', () {
      // [DS-08B.4] 접근 종료 기준이 바뀌면서 문구도 함께 개정됐다.
      // [DS-08B.5] 문구와 버전이 drift하지 않도록 한 파일로 모았다.
      final consent = readRepoSource(
        'lib/widgets/dialogs/apply/document_access_consent.dart',
      );
      // [CONSENT-R4 후보 사본] 새 문안 v4 — 신분증 7일 · 계좌 30일(옛 '급여처리 관계가 유효한 동안' 대체) · 동일 고용관계 갱신.
      expect(consent.contains('신분증은 마지막 근무일부터 7일 동안'), isTrue);
      expect(consent.contains('마지막 급여 지급부터 30일 동안'), isTrue);
      expect(consent.contains('급여처리 관계가 유효한 동안'), isFalse);
      expect(consent.contains('같은 고용관계에서 근로계약이 갱신된 근무'), isTrue);
      expect(consent.contains('확정일로부터 7일간'), isFalse,
          reason: '구 문구가 남아 있으면 안 된다');

      for (final path in [
        'lib/widgets/dialogs/apply/apply_confirm_dialog.dart',
        'lib/widgets/dialogs/apply/multi_apply_confirm_sheet.dart',
      ]) {
        expect(readRepoSource(path).contains('DocumentAccessConsent.card('),
            isTrue);
      }
    });

    test('자동 갱신 알림 문구가 사라졌다', () {
      // [AUTO-RENEW-POLICY] 연장이 일어나지 않는데 "연장되었습니다" 라고
      //   말하면 그 자체가 거짓 통지다. 사건과 함께 문구도 없앴다.
      expect(source.contains('"계약 자동 연장"'), isFalse);
      expect(source.contains('까지 자동 연장되었습니다.'), isFalse);
    });

    test('갱신 경로에 재동의 UI가 추가되지 않았다', () {
      for (final body in [autoRenewal, manualRenewal]) {
        expect(body.contains('동의'), isFalse,
            reason: '갱신 경로는 사용자에게 동의를 다시 묻지 않는다');
      }
    });
  });

  group('DS08B3 회귀 — 갱신 lifecycle 무변경', () {
    test('연장 확정은 수동 경로의 CONTRACT_PENDING 하나뿐이다', () {
      // [AUTO-RENEW-POLICY] 자동 경로가 만들던 SYSTEM 확정이 사라졌다.
      expect(autoRenewal.contains('status: "CONFIRMED"'), isFalse);
      expect(autoRenewal.contains('confirmedBy: "SYSTEM"'), isFalse);
      expect(manualRenewal.contains('status: "CONTRACT_PENDING"'), isTrue);
    });

    test('갱신 링크 필드가 수동 경로에 유지된다', () {
      // 자동 경로에는 링크를 걸 대상 자체가 없다.
      expect(d0NoDecision.contains('renewedFromApplicationId'), isFalse);
      expect(d0NoDecision.contains('renewedToApplicationId'), isFalse);
      expect(manualRenewal.contains('renewedFromApplicationId'), isTrue);
      expect(manualRenewal.contains('renewedToApplicationId'), isTrue);
      expect(manualRenewal.contains('renewalDecision: "EXTEND"'), isTrue);
    });

    test('근무 기간·확정 시각 기록이 수동 경로에 유지된다', () {
      expect(manualRenewal.contains('workEndDate'), isTrue);
      expect(manualRenewal.contains('confirmedAt'), isTrue);
    });

    // [PREDEVICE-CONTRACT-OBLIGATION] 이 계약은 뒤집혔다.
    //   예전에는 자동 갱신이 employment_contracts 문서를 미리 하나 만들었다.
    //   그 문서에는 snapshot·toId·isLongTerm·articles가 없어
    //   EmploymentContractModel이 파싱을 거부했고(tryFromMap → null),
    //   근로자에게도 관리자에게도 보이지 않았다. 서명 흐름도 그것을 쓰지 않는다
    //   — 장기 계약의 findOrCreateContract는 항상 _createNew로 가고 저장은
    //   callableFinalizeEmployerSignature가 pending_worker로 새 문서에 한다.
    //   즉 아무도 쓰지 않는 고아였고, 남겨두면 srvContractIssuedFor가 그것을
    //   보고 "계약서 있음"으로 오판한다. 갱신된 근무관계의 계약 의무는
    //   문서를 미리 만드는 대신 srvNeedsContractIssue가 좌석으로 판정한다.
    test('자동 갱신은 계약서 문서를 미리 만들지 않는다', () {
      expect(autoRenewal.contains('employment_contracts'), isFalse,
          reason: 'parse 불가 고아 계약서를 다시 만들면 계약 의무 판정이 왜곡된다');
    });

    test('집계 필드 초기화가 수동 경로에 유지된다', () {
      expect(manualRenewal.contains('wageStatus: "pending"'), isTrue);
      expect(manualRenewal.contains('finalWage: null'), isTrue);
    });
  });

  group('DS08B3 범위 제한', () {
    test('신분증 권한 축이 canManageWage 그대로다', () {
      // [AUD-2 G-1c · server_295/296] 권한 판정은 공통 helper(srvIdCardAuthorizedBusinesses)로 옮겼다 — 축(canManageWage)은 그대로.
      final signed = _codeOf(_callableBody(source, 'callableGetIdCardSignedUrl'));
      // [R2-T2] 호출자 uid = requireAuth(request)(common/guard.ts · request.auth.uid).
      expect(signed.contains('const authUid = requireAuth(request);'), isTrue);
      expect(signed.contains('srvIdCardAuthorizedBusinesses(authUid'), isTrue);
      final a0 = source.indexOf('async function srvIdCardAuthorizedBusinesses(');
      final authz = source.substring(a0, source.indexOf('async function srvIdCardGrantBusinessOf(', a0));
      // [R6-T2 J04] 후보마다 공용 판정표(srvDecideBizAuthz · 현재 멤버 행 + perm canManageWage) — 축은 그대로.
      expect(authz.replaceAll(RegExp(r'\s+'), ' ').contains('memberExists: m.exists, memberData: m.data(), }, {perm: "canManageWage"}'), isTrue);
      expect(File('functions/src/common/guard.ts').readAsStringSync()
          .contains('const flags = (docs.memberData?.permissions as Record<string, boolean> | undefined) ?? {};'), isTrue);
      expect(signed.contains('canManageWorkers') || authz.contains('canManageWorkers'), isFalse);
    });

    test('통장사본 권한 축이 canManageWage 그대로다', () {
      final bank = _codeOf(_callableBody(source, 'callableGetBankbookSignedUrl'));
      // [R6-T2 J05] 공용 인가(perm canManageWage)가 members.permissions 를 읽는다.
      expect(bank.contains('await authorizeBusiness(callerUid, callerBizId, {perm: "canManageWage"});'), isTrue);
      expect(bank.contains('canManageWorkers'), isFalse);
    });

    test('7일 duration이 그대로다', () {
      // [PII-B4-R1] 7일 창은 확정 auto-grant의 것이었다.
      //   확정이 만들던 신분증 auto-grant 자체가 제거됐다.
      //   확정은 근무 약속이지 신분증 열람 사유가 아니다.
      //   지금의 계약은 test/tax_identity_review_contract_test.dart.
      expect(_codeOf(source).contains('ensureIdCardGrantForConfirmedApplication'),
          isFalse);
    });
  });
}
