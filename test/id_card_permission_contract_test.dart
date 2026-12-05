import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'support/server_source.dart';

// ═══════════════════════════════════════════════════════════════
// DS-08A SUBADMIN-ID-CARD-GRANT-VISIBILITY-FIX
//
// 신분증 열람 권한 축은 canManageWage 하나다.
// 권한은 businesses/{bizId}/members/{uid}.permissions 하위에 저장된다.
//
// 세 callable이 같은 권한을 서로 다른 경로로 읽고 있었다.
//   callableGetIdCardSignedUrl      permissions.canManageWage   정상
//   callableCheckIdCardAccess       top-level canManageWage     오판
//   callableCheckIdCardAccessBatch  SubAdmin 분기 없음          누락
// 그 결과 canManageWage를 가진 SubAdmin이 유효한 auto-grant를 두고도
// UI에서 권한 없음으로 표시됐다.
//
// 이 테스트는 세 callable의 권한 판정 경로가 한 곳으로 정렬된 상태를 고정한다.
// 서버 동작 자체는 emulator 없이 실행할 수 없으므로 구조 수준 고정이다.
// ═══════════════════════════════════════════════════════════════

const _indexPath = 'functions/src/index.ts';

// [R6-T2 J04] 옛 canonical 문자열 `permissions?.canManageWage` 는 공용 판정표(guard · docs.memberData?.permissions)로 옮겨져
//   _helperReadsCanonical 가 그 줄을 직접 확인한다(쓰이지 않던 상수 삭제).

/// [R6-T2 J04] helper 가 후보마다 공용 판정표(srvDecideBizAuthz · perm canManageWage)로 확인한다 — 판정표가
///   현재 members 행의 `permissions` 맵에서 플래그를 읽는다(top-level 아님). 통과한 사업장만 결과에 넣는다.
const _helperDecide = '}, {perm: "canManageWage"}, "해당 사업장에 대한 권한이 없습니다."); out.add(bid);';
final _guardSrc = File('functions/src/common/guard.ts').readAsStringSync();
String _fl(String s) => s.replaceAll(RegExp(r'\s+'), ' ');
bool _helperReadsCanonical(String helper) =>
    _fl(helper).contains(_helperDecide) &&
    _guardSrc.contains('const flags = (docs.memberData?.permissions as Record<string, boolean> | undefined) ?? {};');

/// 잘못된 top-level 조회 형태 (DS-08A 이전 callableCheckIdCardAccess).
const _topLevelRead = 'memberSnap.data()?.canManageWage';

String _source() => readRepoSource(_indexPath);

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

/// 주석 줄을 제거한 사본. 설명 주석이 배선 스캔에 잡히는 것을 막는다.
String _codeOf(String body) => body
    .split('\n')
    .where((l) => !l.trimLeft().startsWith('//'))
    .join('\n');

void main() {
  late String source;
  late String signedUrl;
  late String singleCheck;
  late String batchCheck;
  late String authHelper;

  setUpAll(() {
    source = _source();
    signedUrl = _codeOf(_callableBody(source, 'callableGetIdCardSignedUrl'));
    singleCheck = _codeOf(_callableBody(source, 'callableCheckIdCardAccess'));
    // [bundle7 · 감사317 §5 후보③] 일괄 endpoint 는 판정(srvIdCardAccessBatchRead · 읽기)과 만료 정리(endpoint)로 나뉘었다 —
    //   본문은 옮기기만 했다. endpoint 가 넘기는 두 함수 본문까지 이어 붙여 같은 셀을 그대로 본다(기대 변경 0).
    String fnBody(String sig) {
      final i = source.indexOf(sig);
      expect(i, isNot(-1), reason: '$sig 을 찾지 못함');
      return source.substring(i, source.indexOf('\n}\n', i));
    }
    final batchEndpoint = _callableBody(source, 'callableCheckIdCardAccessBatch');
    expect(batchEndpoint.contains('srvHandleCheckIdCardAccessBatch'), isTrue,
        reason: 'endpoint 는 판정 + 만료 정리 handler 로 위임한다');
    batchCheck = _codeOf([
      batchEndpoint,
      fnBody('async function srvHandleCheckIdCardAccessBatch('),
      fnBody('async function srvIdCardAccessBatchRead('),
    ].join('\n'));
    // [server_299 §9 갱신] AUD-2 G-1a/b/c 로 세 callable 의 열람 권한 판정이 공용 helper
    //   srvIdCardAuthorizedBusinesses 로 모였다(DS08B4·DS08B5 와 같은 원인). 판정 축(canManageWage ·
    //   permissions 하위 · SubAdmin 배정 후보 · 미통과 사업장 제외)은 그대로이고 위치만 옮겨졌다 —
    //   그래서 아래 셀은 "callable 이 helper 를 부른다" + "helper 가 그 축을 지킨다" 두 쪽으로 고정한다.
    final h = source.indexOf('async function srvIdCardAuthorizedBusinesses(');
    expect(h, isNot(-1), reason: '공용 열람 권한 helper 를 찾지 못함');
    authHelper = _codeOf(source.substring(h, source.indexOf('\n}\n', h)));
  });

  // ───────────────────────────────────────────────────────────
  // Case A — canManageWage 보유 SubAdmin은 sentinel 조회에 도달해야 한다
  // ───────────────────────────────────────────────────────────
  group('DS08A-01 SubAdmin + canManageWage → sentinel 조회 도달', () {
    test('단건 check가 canonical 권한 경로를 읽는다', () {
      expect(singleCheck.contains('srvIdCardAuthorizedBusinesses(callerUid'), isTrue);
      expect(_helperReadsCanonical(authHelper), isTrue);
    });

    test('단건 check에 top-level 오판 경로가 남아 있지 않다', () {
      expect(singleCheck.contains(_topLevelRead), isFalse,
          reason: 'members 문서에 top-level canManageWage는 존재하지 않는다');
    });

    test('단건 check가 SubAdmin 소속 목록에서 사업장을 모은다', () {
      expect(singleCheck.contains('srvIdCardAuthorizedBusinesses(callerUid'), isTrue);
      expect(authHelper.contains('subAdminBusinessIds'), isTrue);
      expect(authHelper.contains('subAdminOf'), isTrue);
    });

    test('단건 check가 business sentinel을 조회한다', () {
      expect(singleCheck.contains(r'`business:${bizId}`'), isTrue);
    });

    test('Signed URL 발급도 같은 권한 경로를 쓴다 — 기준점', () {
      // [R2-T2] 호출자 uid = requireAuth(request)(common/guard.ts · request.auth.uid).
      expect(signedUrl.contains('const authUid = requireAuth(request);'), isTrue);
      expect(signedUrl.contains('srvIdCardAuthorizedBusinesses(authUid'), isTrue);
      expect(signedUrl.contains(_topLevelRead), isFalse);
      expect(_helperReadsCanonical(authHelper), isTrue);
      // [R6-T2 J04] `=== true` 비교는 helper 가 부르는 공용 판정표(guard flags[p] !== true · permissions 맵)로 옮겨졌다.
      expect(_guardSrc.contains('if (flags[p] !== true) throw new HttpsError("permission-denied"') &&
          !authHelper.contains('m.data()?.canManageWage') && !authHelper.contains('.data()?.canManageWage'), isTrue,
          reason: 'top-level 오판 경로가 helper 에도 없다');
    });
  });

  // ───────────────────────────────────────────────────────────
  // Case B — canManageWage 없으면 유효 grant가 있어도 막혀야 한다
  // ───────────────────────────────────────────────────────────
  group('DS08A-02 SubAdmin + canManageWage 없음 → 차단', () {
    test('단건 check는 권한 미통과 사업장을 건너뛴다', () {
      // helper 는 권한 통과 사업장만 결과 집합에 넣고, 단건 check 는 그 집합만 sentinel 조회한다.
      expect(_helperReadsCanonical(authHelper), isTrue,
          reason: '권한 없는 사업장은 sentinel 조회 자체를 하지 않아야 한다');
      expect(singleCheck.contains('for (const bizId of checkAuthBiz)'), isTrue);
    });

    test('batch는 권한 통과 사업장만 조회 목록에 넣는다', () {
      expect(_helperReadsCanonical(authHelper), isTrue);
      expect(batchCheck.contains('const sentinelBizIds: string[] = [...batchAuthBiz];'), isTrue);
    });
  });

  // ───────────────────────────────────────────────────────────
  // Case C / D — 다른 권한으로 대체 불가
  // ───────────────────────────────────────────────────────────
  group('DS08A-03 canManageWorkers로 대체 금지', () {
    test('세 callable 어디에도 canManageWorkers 근거가 없다', () {
      expect(signedUrl.contains('canManageWorkers'), isFalse);
      expect(singleCheck.contains('canManageWorkers'), isFalse);
      expect(batchCheck.contains('canManageWorkers'), isFalse);
    });
  });

  group('DS08A-04 canManageTo로 대체 금지', () {
    test('세 callable 어디에도 canManageTo 근거가 없다', () {
      expect(signedUrl.contains('canManageTo'), isFalse);
      expect(singleCheck.contains('canManageTo'), isFalse);
      expect(batchCheck.contains('canManageTo'), isFalse);
    });

    test('신분증 권한 축은 canManageWage 하나뿐이다', () {
      for (final body in [signedUrl, singleCheck, batchCheck]) {
        final perms = RegExp(r'canManage[A-Za-z]+')
            .allMatches(body)
            .map((m) => m.group(0))
            .toSet();
        expect(perms.difference({'canManageWage'}), isEmpty);
      }
    });
  });

  // ───────────────────────────────────────────────────────────
  // Case E — grant 유효성 정의는 그대로
  // ───────────────────────────────────────────────────────────
  group('DS08A-05 grant 유효성 정의 무변경', () {
    test('Signed URL은 approved + 미만료 grant만 인정한다', () {
      expect(signedUrl.contains('"status", "==", "approved"'), isTrue);
      expect(signedUrl.contains('"expiresAt", ">", now'), isTrue);
    });

    test('Signed URL은 respondedAt + 7일을 서버에서 재검증한다', () {
      expect(signedUrl.contains('7 * 24 * 60 * 60 * 1000'), isTrue);
    });

    test('단건 check의 만료 자동 전환이 남아 있다', () {
      expect(singleCheck.contains('"expired"'), isTrue);
    });

    test('batch의 active personal grant 판정이 남아 있다', () {
      expect(batchCheck.contains('nowSecBatch5'), isTrue);
      expect(batchCheck.contains("g.status === \"approved\""), isTrue);
    });
  });

  // ───────────────────────────────────────────────────────────
  // Case F — batch가 단건과 같은 contract를 갖는다
  // ───────────────────────────────────────────────────────────
  group('DS08A-06 batch도 동일 permission contract', () {
    test('batch에 SubAdmin 분기가 존재한다', () {
      expect(batchCheck.contains('srvIdCardAuthorizedBusinesses(callerUid'), isTrue,
          reason: '단건과 같은 helper — SubAdmin 분기는 helper 안');
      expect(authHelper.contains('subAdminBusinessIds'), isTrue);
      expect(authHelper.contains('subAdminOf'), isTrue);
    });

    test('batch가 canonical 권한 경로를 읽는다', () {
      expect(batchCheck.contains('srvIdCardAuthorizedBusinesses(callerUid'), isTrue);
      expect(_helperReadsCanonical(authHelper), isTrue);
    });

    test('batch가 권한 통과 사업장의 sentinel을 조회한다', () {
      expect(batchCheck.contains(r'`business:${sentinelBizId}`'), isTrue);
    });

    test('batch의 scope 검증(본인 요청만)은 유지된다', () {
      expect(batchCheck.contains('callerUid !== requesterId'), isTrue);
    });

    test('batch의 30개 청크 분할이 유지된다', () {
      expect(batchCheck.contains('i += 30'), isTrue);
    });
  });

  // ───────────────────────────────────────────────────────────
  // Case G — BUSINESS_ADMIN 경로 무변경
  // ───────────────────────────────────────────────────────────
  group('DS08A-07 BUSINESS_ADMIN 기존 동작 유지', () {
    test('세 callable 모두 users.businessId 단일 경로를 먼저 본다', () {
      // [server_299 §9 갱신] AUD-2 G-1b — users.businessId 는 후보 힌트일 뿐 인가 근거가 아니다(정책 4).
      //   helper 가 그 값을 후보에 넣고, 사업장 문서의 ownerId/adminIds 로 다시 확인한다.
      expect(authHelper.contains('okId(callerData?.businessId)'), isTrue);
      // [R2-T2] 소유자·adminIds 확인 = 공용 srvBizRelationOf(callerData 없이 · 역할 안 봄) — 장치 본문이 같은 두 필드를 본다.
      final guard = File('functions/src/common/guard.ts').readAsStringSync();
      // [R6-T2 J04] 소유자·adminIds 확인 = 공용 판정표 안의 srvBizRelationOf(같은 두 필드).
      expect(authHelper.contains('srvDecideBizAuthz(callerUid, bid, {'), isTrue);
      expect(guard.contains('const rel = srvBizRelationOf(callerUid, callerData, bizData);'), isTrue);
      expect(guard.contains('if (bizData?.ownerId === callerUid) return "owner";'), isTrue);
      expect(guard.contains('const adminIds = (bizData?.adminIds as string[] | undefined) ?? [];'), isTrue);
    });

    test('BUSINESS_ADMIN sentinel 조회 형태가 유지된다', () {
      // 확인된 소속 사업장마다 business:{id} 열람권을 본다(세 callable 같은 꼴).
      expect(signedUrl.contains(r'`business:${bizId}`'), isTrue);
      expect(singleCheck.contains(r'`business:${bizId}`'), isTrue);
      expect(batchCheck.contains(r'`business:${sentinelBizId}`'), isTrue);
    });

    test('SUPER_ADMIN 우회가 유지된다', () {
      // [R2-T2] 장치 isSuperAdmin(별칭 isSuperAdminData · 지역 변수 이름은 옛 그대로) — 장치 본문 role === "SUPER_ADMIN".
      expect(signedUrl.contains('const isSuperAdmin = isSuperAdminData(callerDoc.data());'), isTrue);
      expect(signedUrl.contains('if (!isSuperAdmin) {'), isTrue);
      expect(File('functions/src/common/guard.ts').readAsStringSync().contains('return callerData?.role === "SUPER_ADMIN";'), isTrue);
    });
  });

  // ───────────────────────────────────────────────────────────
  // 범위 제한 — 이번 Phase에서 건드리지 않은 것들
  // ───────────────────────────────────────────────────────────
  group('DS08A 범위 제한', () {
    test('auto-grant 생성 로직이 그대로다', () {
      // [PII-B4-R1] 원래는 helper 존재·pre_consent 기록을 고정했다.
      //   확정이 만들던 신분증 auto-grant 자체가 제거됐다.
      //   확정은 근무 약속이지 신분증 열람 사유가 아니다.
      //   지금의 계약은 test/tax_identity_review_contract_test.dart.
      final all = _codeOf(source);
      expect(all.contains('ensureIdCardGrantForConfirmedApplication'), isFalse);
      expect(all.contains('grantSource: "pre_consent",'), isFalse);
    });

    test('7일 duration이 그대로다', () {
      // [PII-B4-R1] 7일 창은 확정 auto-grant의 것이었다.
      //   확정이 만들던 신분증 auto-grant 자체가 제거됐다.
      //   확정은 근무 약속이지 신분증 열람 사유가 아니다.
      //   지금의 계약은 test/tax_identity_review_contract_test.dart.
      final all = _codeOf(source);
      expect(all.contains('ensureIdCardGrantForConfirmedApplication'), isFalse);
    });

    test('통장사본 권한 로직은 건드리지 않았다', () {
      final bankbook =
          _codeOf(_callableBody(source, 'callableGetBankbookSignedUrl'));
      // [R6-T2 J05] 통장사본 인가는 공용 authorizeBusiness(perm canManageWage) — 판정표가 members.permissions 를 읽는다.
      expect(bankbook.contains('await authorizeBusiness(callerUid, callerBizId, {perm: "canManageWage"});'), isTrue);
      expect(_guardSrc.contains('const flags = (docs.memberData?.permissions as Record<string, boolean> | undefined) ?? {};'), isTrue);
      expect(bankbook.contains('appStatus !== "CONFIRMED"'), isTrue);
      expect(bankbook.contains('documentAccessConsentGiven'), isTrue);
    });

    test('수동 요청 경로가 살아 있다', () {
      expect(source.contains('export const callableCreateIdCardAccessRequest'),
          isTrue);
      expect(source.contains('export const callableRespondIdCardAccessRequest'),
          isTrue);
    });

    test('권한 확대가 없다 — SubAdmin 판정은 canManageWage 통과 시에만 참', () {
      // 무조건 통과시키는 형태가 들어오지 않았는지 고정
      expect(singleCheck.contains('canManageWage !== false'), isFalse);
      expect(batchCheck.contains('canManageWage !== false'), isFalse);
      expect(batchCheck.contains('sentinelBizIds.push(...allBizIds)'), isFalse);
    });
  });
}
