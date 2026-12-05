// [CONSENT-R4d 후보 사본] 원본 A/test/consent_version_contract_test.dart sha256=9b114218b65c2b77454f9c2a17b4abb7f12a55236d07fcf764f0a0d70b3ebb7b · 바뀐 자리는 R/work/consent-copy-preparation-r4d-20261119/manifests/test_change_map.tsv
import 'dart:io';

import 'package:ALfit/widgets/dialogs/apply/document_access_consent.dart';
import 'package:flutter_test/flutter_test.dart';
import 'support/server_source.dart';

// ═══════════════════════════════════════════════════════════════
// DS-08B.5 CONSENT-VERSION-CONTRACT-ALIGNMENT
//
// invariant:
//   documentAccessConsentVersion == 사용자가 실제로 본 고지 문구의 버전
//
// 서버가 배포 시점의 최신 버전을 무조건 기록하면, Functions가 앱보다
// 먼저 배포된 구간에서 v1 문구를 본 사용자에게 v2 범위가 적용된다.
//
// cohort 판별 (코드로 확인 가능한 사실 기준):
//   버전 전송              → 그 버전 (allowlist)
//   버전 없음 + given=true → 2026-08-21(75075a5) 이후 앱 = v1 문구 cohort
//   버전 없음 + given 없음 → 그 이전 앱 = 서류 접근 고지 미표시 → 기록 없음
// ═══════════════════════════════════════════════════════════════

const _indexPath = 'functions/src/index.ts';
const _v1 = '2026-08-21-v1';
const _v2 = '2026-09-12-v2';
// [CONSENT-R4 후보 사본] 현재 세대 판본.
const _v4 = '2026-11-18-v4';
const _inv2 = '2026-11-18-invite-v2';

/// 지원 요청을 서버로 보내는 모든 UI 경로.
/// 각 경로는 고지 카드를 표시해야 한다 — 표시 없이 버전만 기록되면 안 된다.
const _applyEntryPoints = [
  'lib/widgets/dialogs/apply/apply_confirm_dialog.dart',
  'lib/widgets/dialogs/apply/multi_apply_confirm_sheet.dart',
  'lib/widgets/dialogs/apply/longterm_apply_sheet.dart',
];

String _src(String path) => readRepoSource(path);

String _codeOf(String body) => body
    .split('\n')
    .where((l) => !l.trimLeft().startsWith('//'))
    .join('\n');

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

String _between(String source, String startMarker, String endMarker) {
  final start = source.indexOf(startMarker);
  expect(start, isNot(-1), reason: '$startMarker 를 찾지 못함');
  final end = source.indexOf(endMarker, start + startMarker.length);
  expect(end, isNot(-1), reason: '$startMarker 이후 $endMarker 를 찾지 못함');
  return source.substring(start, end);
}

// ── 서버 resolveDocumentAccessConsentVersion 의 Dart 복제 ─────────
// 값 자체를 검증한다. 배선은 아래 소스 단정이 확인한다.

class UnsupportedConsentVersion implements Exception {}

// [CONSENT-R4 후보 사본] 새 세대 단일 전환 — 추론 0 · 새 요청은 v4 / invite-v2 만(서버 srvConsentVersionReject).
String? resolveVersion(String? raw, {required bool clientSentDocConsent}) {
  if (raw == null) throw UnsupportedConsentVersion();
  if (raw != _v4 && raw != _inv2) throw UnsupportedConsentVersion();
  return raw;
}

void main() {
  late String source;
  late String code;
  late String applyToTO;

  setUpAll(() {
    source = _src(_indexPath);
    code = _codeOf(source);
    applyToTO = _codeOf(_callableBody(source, 'callableApplyToTO'));
  });

  // ───────────────────────────────────────────────────────────
  group('DS08B5-01 v2 클라이언트 → v2 기록', () {
    test('전송한 버전을 그대로 기록한다', () {
      expect(resolveVersion(_v4, clientSentDocConsent: true), _v4);
      expect(() => resolveVersion(_v2, clientSentDocConsent: true),
          throwsA(isA<UnsupportedConsentVersion>()), reason: '[CONSENT-R4] 은퇴 판본');
    });

    // [R1.2] 버전 문자열 자체를 고정하지 않는다. 고정할 것은
    //   '클라이언트가 보내는 버전과 서버 allowlist의 최신이 같다'이다.
    test('클라이언트 상수가 서버가 아는 최신 버전이다', () {
      expect(DocumentAccessConsent.version, _v4);
      final cf = _src(_indexPath);
      expect(cf.contains('DOCUMENT_ACCESS_CONSENT_V4 = "$_v4"'), isTrue);
    });

    test('표시 문구와 버전이 같은 파일에 있다 — drift 방지', () {
      final consent =
          _src('lib/widgets/dialogs/apply/document_access_consent.dart');
      expect(consent.contains("static const String version = '$_v4'"), isTrue);
      // [CONSENT-R4b] 새 문안 — 신분증 7일 · 계좌 = 근무 중 + 마지막 지급 30일(예외 L30) · 동일 고용관계 갱신 · 채용 검토 목적.
      expect(consent.contains('신분증은 마지막 근무일부터 7일 동안'), isTrue);
      expect(consent.contains('급여계좌·통장사본은 근무하는 동안과 마지막 급여 지급부터 30일 동안'), isTrue);
      expect(consent.contains('다음 경우에는 마지막 근무일(한국 시간) 0시부터 30일 동안 볼 수 있습니다.'), isTrue);
      expect(consent.contains('계약이 갱신되면 이 동의는 갱신된 근무에도 그대로 적용됩니다'), isTrue);
      // [R1.2] 새 목적이 문구에 실제로 적혀 있어야 버전이 의미를 갖는다.
      expect(consent.contains('· 채용 검토: 지원이 끝날 때까지'), isTrue);
    });

    test('클라이언트가 그 상수를 그대로 전송한다', () {
      final apply = _src('lib/services/firestore/application_firestore.dart');
      expect(
        apply.contains(
            "'documentAccessConsentVersion': DocumentAccessConsent.version"),
        isTrue,
      );
      expect(apply.contains("'documentAccessConsentVersion': '2026"), isFalse,
          reason: '리터럴을 따로 쓰면 문구와 어긋날 수 있다');
    });
  });

  group('DS08B5-02 구버전 클라이언트 호환', () {
    // [CONSENT-R4 후보 사본] 구버전 호환 수용 제외(출시 전 단일 전환) — 아래 셋은 **거절**이 기대다.
    test('버전 없음 + 서류동의 전송 → 거절(v1 추론 0)', () {
      expect(() => resolveVersion(null, clientSentDocConsent: true),
          throwsA(isA<UnsupportedConsentVersion>()));
    });

    test('버전 없음 + 서류동의 미전송 → 거절', () {
      expect(() => resolveVersion(null, clientSentDocConsent: false),
          throwsA(isA<UnsupportedConsentVersion>()),
          reason: '서류 접근 고지를 본 적 없는 요청에 버전을 붙이지 않는다');
    });

    test('v1을 승격하지 않는다 — 은퇴 판본은 거절', () {
      expect(() => resolveVersion(_v1, clientSentDocConsent: true),
          throwsA(isA<UnsupportedConsentVersion>()));
    });
  });

  group('DS08B5-03 unknown version 거부', () {
    test('미지원 버전은 예외', () {
      for (final bad in ['2026-09-12-v3', 'latest', 'v2', '', 'null']) {
        expect(() => resolveVersion(bad, clientSentDocConsent: true),
            throwsA(isA<UnsupportedConsentVersion>()),
            reason: '$bad 를 조용히 통과시키면 안 된다');
      }
    });

    test('unknown을 최신 버전으로 치환하지 않는다', () {
      try {
        resolveVersion('made-up', clientSentDocConsent: true);
        fail('예외가 발생해야 한다');
      } on UnsupportedConsentVersion {
        // 기대 동작
      }
    });

    test('서버가 invalid-argument로 실패한다', () {
      final resolver = _between(
        code,
        'function resolveDocumentAccessConsentVersion(',
        'export const callableGetIdCardSignedUrl',
      );
      expect(resolver.contains('"invalid-argument"'), isTrue);
      // [CONSENT-R4] 새 요청 판정은 저장 이력 읽기 집합이 아니라 새 요청/은퇴 판정 하나로 한다.
      expect(resolver.contains('srvConsentVersionReject('), isTrue);
      expect(resolver.contains('SUPPORTED_DOCUMENT_ACCESS_CONSENT_VERSIONS.includes'), isFalse);
    });
  });

  // ───────────────────────────────────────────────────────────
  group('DS08B5-04~05 access formula 무변경', () {
    test('v1은 confirmedAt + 7일 그대로', () {
      // [PII-B4-R1] 만료 공식 자체가 사라졌다.
      //   확정 auto-grant 와 그 만료 공식(calcPreConsentIdCardExpiryMs,
      //   isDocumentAccessConsentV2)이 함께 제거됐다. 계산할 접근 창이
      //   없다. 지금의 계약은 test/tax_identity_review_contract_test.dart.
      expect(_codeOf(source).contains('calcPreConsentIdCardExpiryMs'), isFalse);
      expect(_codeOf(source).contains('isDocumentAccessConsentV2'), isFalse);
    });

    test('v2는 max(confirmedAt, lastWorkDate) + 7일 그대로', () {
      // [PII-B4-R1] 만료 공식 자체가 사라졌다.
      //   확정 auto-grant 와 그 만료 공식(calcPreConsentIdCardExpiryMs,
      //   isDocumentAccessConsentV2)이 함께 제거됐다. 계산할 접근 창이
      //   없다. 지금의 계약은 test/tax_identity_review_contract_test.dart.
      expect(_codeOf(source).contains('calcPreConsentIdCardExpiryMs'), isFalse);
      expect(_codeOf(source).contains('isDocumentAccessConsentV2'), isFalse);
    });

    test('7일 duration 무변경', () {
      expect(
        code.contains('const ID_CARD_ACCESS_WINDOW_MS = 7 * 24 * 60 * 60 * 1000'),
        isTrue,
      );
    });
  });

  // ───────────────────────────────────────────────────────────
  group('DS08B5-06~08 표시 문구 == 전송 버전', () {
    test('DS08B5-06/07/08 모든 지원 UI가 동일 고지 카드를 쓴다', () {
      for (final path in _applyEntryPoints) {
        final ui = _src(path);
        expect(ui.contains('DocumentAccessConsent.card('), isTrue,
            reason: '$path 가 고지를 표시하지 않으면 기록된 버전이 거짓이 된다');
      }
    });

    test('문구를 인라인으로 복제한 곳이 없다', () {
      for (final path in _applyEntryPoints) {
        final ui = _src(path);
        expect(ui.contains('마지막 근무일로부터 7일 후'), isFalse,
            reason: '$path 에 문구 사본이 있으면 버전과 어긋날 수 있다');
      }
    });

    test('지원 요청은 단일 경로(applyToTO)를 통과한다', () {
      final svc = _src('lib/services/firestore/application_firestore.dart');
      // [R4-T2] 호출 창구 = AlfitApi(application.applyToTO = ApiFns.callableApplyToTO).
      final hits = 'AlfitApi.instance.application.applyToTO('.allMatches(svc).length;
      expect(hits, 1, reason: '전송 지점이 하나여야 버전 누락이 생기지 않는다');
    });

    test('DS08B5-08 재지원도 이번 요청의 버전을 쓴다', () {
      expect(applyToTO.contains('reactivateData["documentAccessConsentVersion"]'),
          isTrue);
      expect(applyToTO.contains('resolvedConsentVersion'), isTrue);
      expect(
        applyToTO.contains(
            'reactivateData["documentAccessConsentVersion"] = DOCUMENT_ACCESS'),
        isFalse,
        reason: '서버 최신 상수를 무조건 쓰면 안 된다',
      );
    });
  });

  group('DS08B5-09 갱신 승계 유지', () {
    test('갱신은 원본 버전을 승계한다', () {
      final inherits = RegExp(
        r'documentAccessConsentVersion:\s*\n?\s*freshData\.documentAccessConsentVersion',
      ).allMatches(code).length;
      // [AUTO-RENEW-POLICY] 자동 갱신이 Application 을 만들지 않으므로
      //   승계 경로는 수동 갱신 하나다.
      expect(inherits, greaterThanOrEqualTo(1));
    });

    test('갱신 경로가 버전을 새로 기록하지 않는다', () {
      final autoRenewal = _codeOf(_between(
        source,
        'async function processContractRenewalChecks',
        '"renewalDecision", "==", "TERMINATE"',
      ));
      expect(autoRenewal.contains('resolveDocumentAccessConsentVersion'), isFalse);
      expect(autoRenewal.contains('documentAccessConsentVersion: "'), isFalse);
    });
  });

  // ───────────────────────────────────────────────────────────
  group('DS08B5 서버 계약', () {
    test('서버가 클라이언트 payload를 source로 쓴다', () {
      // [DOC-S1A.3] source 는 여전히 클라이언트 payload 다. 달라진 것은
      //   payload 에 버전이 없을 때다 — v1 으로 짐작하지 않고 거절한다.
      expect(
        applyToTO.contains('srvResolveCommitmentConsentVersion(') &&
            applyToTO.contains('data.documentAccessConsentVersion'),
        isTrue,
      );
    });

    test('[DOC-S1A.3] 버전 없는 payload를 v1으로 짐작하지 않는다', () {
      expect(applyToTO.contains('resolveDocumentAccessConsentVersion( '
          'data.documentAccessConsentVersion'), isFalse,
          reason: '추론 resolver 직접 호출이 남아 있으면 안 된다');
      final w = _codeOf(_between(source,
          'function srvResolveCommitmentConsentVersion',
          'return resolveDocumentAccessConsentVersion(raw, given);'));
      expect(w.contains('throw new HttpsError('), isTrue,
          reason: '버전이 없으면 던져야 한다');
    });

    test('서버 최신 상수를 무조건 기록하지 않는다', () {
      expect(applyToTO.contains('documentAccessConsentVersion: DOCUMENT_ACCESS_CONSENT_V2'),
          isFalse);
    });

    test('allowlist가 두 버전뿐이다', () {
      final list = _between(
        code,
        'const SUPPORTED_DOCUMENT_ACCESS_CONSENT_VERSIONS',
        'function resolveDocumentAccessConsentVersion',
      );
      // [CONSENT-R4] 저장 이력 읽기 집합 = v4 · invite-v2. v1·v2 는 은퇴(상수는 은퇴 집합에만).
      expect(list.contains('DOCUMENT_ACCESS_CONSENT_V1'), isFalse);
      expect(list.contains('DOCUMENT_ACCESS_CONSENT_V2'), isFalse);
      expect(list.contains('DOCUMENT_ACCESS_CONSENT_V4'), isTrue);
      expect(list.contains('DOCUMENT_ACCESS_CONSENT_INVITE_V2'), isTrue);
      expect(code.contains('const DOCUMENT_ACCESS_CONSENT_V1 = "$_v1"'), isTrue);
      expect(code.contains('const DOCUMENT_ACCESS_CONSENT_V2 = "$_v2"'), isTrue);
    });

    test('기록 없음일 때 필드를 만들지 않는다', () {
      expect(applyToTO.contains('resolvedConsentVersion !== null'), isTrue);
    });

    test('기존 동의 gate는 그대로다 — 버전은 metadata일 뿐', () {
      expect(applyToTO.contains('if (!idCardConsentGiven)'), isTrue);
      expect(applyToTO.contains('documentAccessConsentGiven: true'), isTrue);
    });
  });

  group('DS08B5 범위 제한', () {
    test('auto-grant·조기퇴사·갱신 grant 로직 무변경', () {
      // [PII-B4-R1] auto-grant 축만 제거됐다. 동의 버전 계약 자체는 그대로다.
      //   확정이 만들던 신분증 auto-grant 자체가 제거됐다.
      //   확정은 근무 약속이지 신분증 열람 사유가 아니다.
      //   지금의 계약은 test/tax_identity_review_contract_test.dart.
      final all = _codeOf(source);
      expect(all.contains('ensureIdCardGrantForConfirmedApplication'), isFalse);
      expect(all.contains('grantSource: "pre_consent",'), isFalse);
      // 조기 종료 단축 helper 는 legacy grant 정리용으로 남는다.
      expect(all.contains('shortenedPreConsentExpiry'), isTrue);
    });

    test('권한 축 무변경', () {
      // [AUD-2 G-1c · server_295/296] 소속·권한 판정이 공통 helper(srvIdCardAuthorizedBusinesses)로 옮겨 갔다 —
      //   URL 발급은 helper 를 부르고, SubAdmin 은 helper 안에서 members.canManageWage 로 본다. 축(급여 권한)은 그대로다.
      final signed =
          _codeOf(_callableBody(source, 'callableGetIdCardSignedUrl'));
      // [R2-T2] 호출자 uid = requireAuth(request)(common/guard.ts · request.auth.uid 를 돌려준다).
      expect(signed.contains('const authUid = requireAuth(request);'), isTrue);
      expect(signed.contains('srvIdCardAuthorizedBusinesses(authUid'), isTrue);
      final a0 = source.indexOf('async function srvIdCardAuthorizedBusinesses(');
      expect(a0, isNot(-1));
      final authz = _codeOf(source.substring(a0, source.indexOf('async function srvIdCardGrantBusinessOf(', a0)));
      // [R6-T2 J04] 후보마다 공용 판정표(srvDecideBizAuthz · 현재 멤버 행 + canManageWage)로 — 축(급여 권한)은 그대로.
      final flat = authz.replaceAll(RegExp(r'\s+'), ' ');
      expect(flat.contains('memberExists: m.exists, memberData: m.data(), }, {perm: "canManageWage"}'), isTrue);
      expect(File('functions/src/common/guard.ts').readAsStringSync(),
          contains('if (flags[p] !== true) throw new HttpsError("permission-denied", opts.deniedMessage ?? SRV_BIZ_PERM_DENIED[p]);'));
      expect(signed.contains('canManageWorkers') || authz.contains('canManageWorkers'), isFalse);
    });

    test('통장사본 무변경', () {
      final bank =
          _codeOf(_callableBody(source, 'callableGetBankbookSignedUrl'));
      expect(bank.contains('appStatus !== "CONFIRMED"'), isTrue);
      expect(bank.contains('resolveDocumentAccessConsentVersion'), isFalse);
    });

    test('수동 요청 경로 유지', () {
      expect(code.contains('export const callableCreateIdCardAccessRequest'),
          isTrue);
    });
  });
}
