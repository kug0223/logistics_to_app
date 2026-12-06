// [CROSS-DOMAIN-R5.2A] grant 복구 / 통장사본 인가 / FULL·CLOSED 수락
//
// 세 가지를 닫는다.
//
//   1. [BLOCKER-ID-GRANT-POSTCOMMIT-RECOVERY]
//      grant 쓰기는 좌석 트랜잭션 밖이라(POST_COMMIT), 좌석은 커밋됐는데
//      grant만 실패한 상태가 남을 수 있다. 그런데 두 경로의 멱등 early return이
//      **헬퍼보다 앞에** 있어서, 다시 눌러도 만들 기회가 없었다 — 근로자가
//      신분증을 다시 올리기 전까지 영영 비어 있었다.
//      이제 멱등 재호출이 복구 경로다. 이미 있으면 skip이고, 좌석·카운터·
//      상태는 건드리지 않는다.
//      DEV 실측: grant 삭제 → 재호출 → 0→1 복구(approved/pre_consent,
//      올바른 사업장·지원서·근로자·만료), 좌석 diff 0, 2차 재시도 중복 0.
//
//   2. [BLOCKER-BANKBOOK-URL-OWNER-BIZ-RESOLUTION]
//      통장사본 Signed URL이 호출자 사업장을 `users/{uid}.businessId` 하나로
//      해석했다. 소유자는 그 필드가 비어 있고 managedBusinessIds/ownerId로
//      관리하는 경우가 있어, 자기 사업장 지원서인데도 403이 났다(실측).
//      대상 사업장을 payload로 명시받고, canonical source(businesses 문서 +
//      users의 배정 필드)로 인가한 **뒤에** 지원서를 읽는다.
//      DEV 실측 A~H 전원 PASS.
//
//   3. FULL / manually CLOSED 수락 — 같은 근로자 중복이 아니라 **다른 근로자**로.
//      DEV 실측: 정원 1/1에서 B 수락 400, INVITED 유지, 확정 1 유지,
//      대기 변화 0, 계약·grant 0, 수락 알림 0. 수동 마감도 동일.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'support/server_source.dart';

String _src(String p) {
  final f = File(p);
  if (!f.existsSync()) throw StateError('$p 를 찾지 못함');
  return readRepoSource(p);
}

String _codeOf(String b) =>
    b.split('\n').where((l) => !l.trimLeft().startsWith('//')).join('\n');

String _flat(String b) => b.replaceAll(RegExp(r'\s+'), ' ');

String _load(String p) => _flat(_codeOf(_src(p)));

String _callableBody(String raw, String name) {
  final start = raw.indexOf('export const $name = onCall(');
  if (start < 0) throw StateError('$name 을 찾지 못함');
  final end = raw.indexOf('\n);', start);
  if (end < 0) throw StateError('$name 본문 끝을 찾지 못함');
  return raw.substring(start, end);
}

const _cf = 'functions/src/index.ts';
final _guard = File('functions/src/common/guard.ts').readAsStringSync();
const _workerDlg = 'lib/widgets/dialogs/worker_detail_dialog.dart';

void main() {
  final rawCf = _codeOf(_src(_cf));
  final cf = _flat(rawCf);
  final accept = _flat(_callableBody(rawCf, 'callableAcceptTOInvitation'));
  final confirm = _flat(_callableBody(rawCf, 'callableConfirmApplication'));
  final bankbook = _flat(_callableBody(rawCf, 'callableGetBankbookSignedUrl'));

  // ── PART A. grant 복구 ─────────────────────────────────────────────

  group('멱등 재호출이 grant 복구 경로다', () {
    test('수락 경로 — 멱등 반환 전에 헬퍼를 부른다', () {
      // [PII-B4-R1] 멱등 복구 대상인 grant가 없다.
      //   확정·초대수락·재배치·계약서명·자동갱신이 만들던 신분증
      //   auto-grant를 전부 제거했다. 확정은 근무 약속이지 신분증
      //   열람 사유가 아니다. 지금의 계약은
      //   test/tax_identity_review_contract_test.dart.
      expect(accept.contains('idCardAccessRequests'), false);
    });

    test('확정 경로 — 멱등 반환 전에 헬퍼를 부른다', () {
      // [PII-B4-R1] 멱등 복구 대상인 grant가 없다.
      //   확정·초대수락·재배치·계약서명·자동갱신이 만들던 신분증
      //   auto-grant를 전부 제거했다. 확정은 근무 약속이지 신분증
      //   열람 사유가 아니다. 지금의 계약은
      //   test/tax_identity_review_contract_test.dart.
      expect(confirm.contains('idCardAccessRequests'), false);
    });

    test('복구 호출이 좌석·상태를 건드리지 않는다', () {
      final at = accept.indexOf('if (currentStatus === "CONFIRMED") {');
      final ret = accept.indexOf('return {success: true, alreadyConfirmed: true};', at);
      final seg = accept.substring(at, ret);
      for (final forbidden in [
        'tx.update(', 'runTransaction', 'totalConfirmed', 'pendingCount',
        'status: "CONFIRMED"',
      ]) {
        expect(seg.contains(forbidden), false, reason: forbidden);
      }
    });

    test('복구 실패가 멱등 응답을 막지 않는다', () {
      // [PII-B4-R1] 복구할 것이 없다. 멱등 응답은 그대로다.
      //   확정·초대수락·재배치·계약서명·자동갱신이 만들던 신분증
      //   auto-grant를 전부 제거했다. 확정은 근무 약속이지 신분증
      //   열람 사유가 아니다. 지금의 계약은
      //   test/tax_identity_review_contract_test.dart.
      expect(confirm.contains('alreadyConfirmed: true'), true);
      expect(accept.contains('alreadyConfirmed: true'), true);
    });

    test('헬퍼가 이미 있는 grant를 덮어쓰지 않는다', () {
      // [PII-B4-R1] 공용 grant 헬퍼가 제거됐다.
      //   확정 auto-grant 와 그 만료 공식(calcPreConsentIdCardExpiryMs,
      //   isDocumentAccessConsentV2)이 함께 제거됐다. 계산할 접근 창이
      //   없다. 지금의 계약은 test/tax_identity_review_contract_test.dart.
      expect(cf.contains('ensureIdCardGrantForConfirmedApplication'),
          isFalse);
    });

    test('polling·scheduler를 새로 만들지 않았다', () {
      // 복구는 사용자가 만든 재호출 경로뿐이다.
      final at = accept.indexOf('if (currentStatus === "CONFIRMED") {');
      final ret = accept.indexOf('return {success: true, alreadyConfirmed: true};', at);
      final seg = accept.substring(at, ret);
      expect(seg.contains('onSchedule'), false);
      expect(seg.contains('setInterval'), false);
    });
  });

  // ── PART B. 통장사본 인가 ──────────────────────────────────────────

  group('통장사본은 대상 사업장 기준으로 인가한다', () {
    test('businessId를 명시적으로 받는다', () {
      expect(
          bankbook.contains('const {applicationId, businessId: claimedBizId} = '
              'request.data as {applicationId?: string; businessId?: string};'),
          true);
      expect(
          bankbook.contains('if (!claimedBizId || typeof claimedBizId !== "string") { '
              'throw new HttpsError("invalid-argument", "businessId가 필요합니다."); }'),
          true);
    });

    test('users.businessId 단독 판정을 쓰지 않는다', () {
      expect(
          bankbook.contains('if (isBusinessAdmin && callerBusinessId) { '
              'if (callerBusinessId === appBusinessId) {'),
          false,
          reason: '소유자는 businessId가 비어 있을 수 있다');
    });

    // [R8-P3B.3B] 기대값 반전 — managedBusinessIds는 인가 근거가 아니다.
    //
    //   이 배열은 클라이언트가 직접 쓰는 값이다(사업장 생성 시 +1).
    //   이 파일의 다른 CF들은 이미 [H-1]/[HIGH-04-FIX]로 "client-tainted"라 적고
    //   businesses.adminIds를 ground truth로 쓰고 있었는데, 통장사본 경로 한 곳만
    //   배정 source로 남아 있었다.
    //
    //   빼도 소유자가 막히지 않는다 — stillMember의 첫 줄이 bizOwnerId === callerUid다.
    //   businessId가 비어 있는 소유자를 구제하는 것은 그 조건이지 이 배열이 아니었다.
    test('managedBusinessIds를 인가 근거로 쓰지 않는다', () {
      expect(
          bankbook.contains('const callerManagedBizIds = '
              '(callerData.managedBusinessIds as string[] | undefined) ?? [];'),
          false,
          reason: '클라이언트가 쓰는 값이라 배정 근거가 될 수 없다');
      expect(
          bankbook.contains('callerManagedBizIds.includes(callerBizId)'),
          false);
      // [R6-T2 J05] 대상 사업장 인가가 공용 authorizeBusiness 로 — 남는 배정 source 는 하위 관리자 배정 두 필드
      //   (subAdminBusinessIds · 옛 subAdminOf) + 그 사업장의 현재 members 행. users.businessId 는 legacy hint 라 인가 근거에서 빠졌다
      //   (CLAUDE.md 정책4 — authorization truth 아님). managedBusinessIds 는 여전히 쓰지 않는다.
      expect(bankbook.contains('await authorizeBusiness(callerUid, callerBizId, {perm: "canManageWage"});'), true);
      expect(bankbook.contains('managedBusinessIds'), false);
      expect(_guard.contains('if (!srvAssignedSubAdminBusinessIds(callerData).includes(businessId) || !docs.memberExists) {'), true,
          reason: '남는 배정 source는 subAdmin 배정(+현재 멤버 행)뿐이다');
    });

    test('businesses 문서의 owner/adminIds가 판정에 들어간다', () {
      expect(_guard.contains('if (bizData?.ownerId === callerUid) return "owner";'), true);
      expect(_guard.contains('if (adminIds.includes(callerUid)) return "admin";'), true);
      expect(_guard.contains('bizExists: bizSnap.exists, bizData: bizSnap.data(),'), true);
    });

    test('canManageWage를 여전히 요구한다', () {
      expect(bankbook.contains('{perm: "canManageWage"}'), true);
      expect(_guard.contains('if (flags[p] !== true) throw new HttpsError("permission-denied", opts.deniedMessage ?? SRV_BIZ_PERM_DENIED[p]);'), true);
      expect(_guard.contains('canManageWage: "급여 관리 권한이 없습니다.",'), true);
    });

    test('인가가 지원서 읽기보다 먼저다 (existence oracle 차단)', () {
      final wage = bankbook.indexOf('await authorizeBusiness(callerUid, callerBizId, {perm: "canManageWage"});');
      final fetch = bankbook.indexOf(
          'const appDoc = await db.collection("applications").doc(applicationId).get();');
      expect(wage, greaterThan(-1));
      expect(fetch, greaterThan(-1));
      expect(wage < fetch, true,
          reason: '문서를 먼저 읽으면 없는 id와 있는 id의 응답이 갈린다');
    });

    test('주장한 사업장과 다르면 없는 것과 같이 답한다', () {
      expect(
          bankbook.contains('if (appBusinessId !== callerBizId) { '
              'throw new HttpsError("not-found", "지원서를 찾을 수 없습니다."); }'),
          true);
    });

    test('상태·동의 게이트는 그대로다', () {
      expect(
          bankbook.contains('if (appStatus !== "CONFIRMED") { throw new HttpsError('
              '"permission-denied", "확정된 지원서의 통장사본만 열람 가능합니다."); }'),
          true);
      expect(
          bankbook.contains('if (!docConsentGiven) { throw new HttpsError('
              '"permission-denied", "근로자가 서류 접근에 동의하지 않았습니다."); }'),
          true);
    });

    test('클라이언트가 대상 사업장을 보낸다', () {
      final w = _load(_workerDlg);
      expect(
          w.contains(".call({'applicationId': appId, 'businessId': bizId});") ||
              // [R3-T2] 창구(AlfitApi.wage.getBankbookSignedUrl = callableGetBankbookSignedUrl)로 같은 두 값을 보낸다.
              w.contains("AlfitApi.instance.wage .getBankbookSignedUrl({'applicationId': appId, 'businessId': bizId});"),
          true);
      expect(w.contains("final bizId = widget.application?.businessId;"), true);
    });
  });

  group('신분증 Signed URL은 같은 결함이 없다', () {
    test('caller 사업장을 users.businessId로 해석하지 않는다', () {
      final idurl = _flat(_callableBody(rawCf, 'callableGetIdCardSignedUrl'));
      // 이 엔드포인트는 targetUserId + grant 문서로 판정한다 —
      // caller business 해석 자체가 없으므로 건드리지 않는다.
      expect(idurl.contains('const {targetUserId} = request.data'), true);
      expect(idurl.contains('callerData.businessId as string | undefined'), false);
    });
  });

  // ── PART C/D. FULL · CLOSED 수락 ───────────────────────────────────

  group('정원이 찼거나 마감된 근무는 수락되지 않는다', () {
    test('정원 재검증이 트랜잭션 안에 있다', () {
      final txAt = accept.indexOf('await db.runTransaction(async (tx)');
      final cap = accept.indexOf('슬롯 정원이 초과되어 초대를 수락할 수 없습니다', txAt);
      expect(txAt, greaterThan(-1));
      expect(cap, greaterThan(txAt), reason: '실측 문구와 같은 자리');
    });

    test('마감 상태를 현재 값으로 다시 읽는다', () {
      // [INVITE-LIFECYCLE] 마감 판정은 동의·검토와 같은 함수다(수동 마감·사유 없는
      //   closed 는 막고 자동 접수 마감만 통과). tx 안에서 읽은 슬롯으로 부른다.
      expect(accept.contains('srvInviteRecruitClosureBlock('), true);
      expect(accept.contains('freshToData, freshSlotData as Record<string, unknown>, acceptWdId)'), true);
    });

    test('거부는 좌석을 잡기 전에 일어난다', () {
      final cap = accept.indexOf('슬롯 정원이 초과되어 초대를 수락할 수 없습니다');
      final seat = accept.indexOf('totalConfirmed: admin.firestore.FieldValue.increment(1)');
      expect(cap < seat, true);
    });

    test('서류 readiness 게이트가 정원·마감 판정보다 먼저다', () {
      // [PII-DOC-R1.5.1] 기준점을 통장사본에서 신분증으로 옮겼다.
      //   통장 요구 자체가 수락 경로에서 제거됐고, 이 테스트가 지키는 것은
      //   "서류를 안 본 채 정원을 계산하지 않는다"는 순서다.
      final doc = accept.indexOf('"신분증 등록이 필요합니다."');
      final cap = accept.indexOf('슬롯 정원이 초과되어 초대를 수락할 수 없습니다');
      expect(doc, greaterThan(-1));
      expect(cap, greaterThan(-1));
      expect(doc < cap, true);
    });
  });

  // ── PART E. overlap guard 무변경 ───────────────────────────────────

  group('겹침 guard는 그대로다', () {
    test('수락 트랜잭션의 KST 달력일 비교가 유지된다', () {
      // [R4-T2] 같은 KST 달력일 비교 = KST 장치 kstDayNum(YYYYMMDD 정수) 대조(옛 +9h 연·월·일 셋 비교와 같은 판정).
      // [12-06] 같은 날 판정은 좌석 확정 엔진과 같은 술어로 옮겼다(KST 날짜 + 장기 요일·휴무·추가근무까지 같은 답).
      expect(accept.contains('if (!srvCommitmentConflictsWith(freshData, doc.data())) continue;'), true);
      expect(accept.contains('이미 확정된 근무가 있어 수락할 수 없습니다'), true);
    });

    test('초대 사전검사의 KST 창도 유지된다', () {
      // [12-06 R3] 같은 날만 보던 창을 근무일 ±1(전날 야간·다음 날 새벽)로 넓히고 좌석 엔진과 같은 식으로 판정한다.
      expect(cf.contains('if (Math.abs(dayDiff) > 1) continue;'), true);
      expect(cf.contains('if (_shiftOverlapDayOffsets(startTime, endTime, cStart, cEnd).includes(dayDiff)) {'), true);
    });
  });

  // ── 회귀. R5.2 본체는 그대로 ───────────────────────────────────────

  group('R5.2 parity 패치는 유지된다', () {
    test('수락 시 서류·동의 게이트가 그대로다', () {
      // [PII-DOC-R1.5.1] 지급 축(통장·계좌) 두 줄은 여기서 제거됐다.
      //   R5.2가 세운 parity 자체는 유지된다 — 초대 수락이 확정과 같은
      //   신분 게이트와 같은 동의 게이트를 지난다는 것.
      for (final m in [
        '"신분증 등록이 필요합니다."',
        '소득신고·급여처리 목적 서류 접근에 동의해야',
      ]) {
        expect(accept.contains(m), true, reason: m);
      }
      for (final gone in [
        '"통장사본 등록이 필요합니다."',
        '"통장 정보 등록이 필요합니다."',
      ]) {
        expect(accept.contains(gone), false, reason: gone);
      }
    });

    test('동의는 여전히 CONFIRMED와 같은 트랜잭션에 쓴다', () {
      expect(accept.contains('tx.update(appRef, acceptUpdate);'), true);
      expect(accept.contains('documentAccessConsentGiven: true, '
          'documentAccessConsentAt: confirmedAt,'), true);
    });

    // [CROSS-DOMAIN-R5.3E.2] 호출 수 대신 경로 이름으로 확인한다.
    //   확정을 만드는 경로가 늘어도(확정 재배치 수락) 계약은 같다.
    test('확정을 만드는 모든 경로가 같은 grant 헬퍼를 쓴다', () {
      // [PII-B4-R1] 공용 grant 헬퍼가 제거됐다.
      //   확정 auto-grant 와 그 만료 공식(calcPreConsentIdCardExpiryMs,
      //   isDocumentAccessConsentV2)이 함께 제거됐다. 계산할 접근 창이
      //   없다. 지금의 계약은 test/tax_identity_review_contract_test.dart.
      expect(cf.contains('ensureIdCardGrantForConfirmedApplication'),
          isFalse);
    });
  });
}
