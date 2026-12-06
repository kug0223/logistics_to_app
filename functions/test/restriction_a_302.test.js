/**
 * [P-제한A · 판정302 §2-1 · 12-05] 이용 제한 A — 서버 쪽 시험.
 *
 *   · SubAdmin(멤버) 초대 수락: 기간형(유한) 제한은 거절하지 않는다(명시 정책 정정) · 영구/블랙은 거절 유지 ·
 *     freeze(deleting) 는 호출부 srvAssertNotDeletingAccount 가 먼저 본다(원문 배선).
 *   · 새 근무 약속 gate(지원 · 초대 수락 · 확정 · 승인 · 근무 변경 수락 · 연장 수락)는 원문에 그대로 있다.
 *   원문 폐포 실행(재구현 0) · 네트워크·실제 Firestore 0.
 */
'use strict';
const test = require('node:test');
const assert = require('assert');
const {createFakeFirestore} = require('./consent_r4d_fakestore');
const {loadIndexClosure} = require('./auth_kakao_index_harness');
const {readServerSource} = require('./support/server_source');

class HttpsError extends Error {
  constructor(code, message, details) { super(message); this.code = code; this.details = details; }
}
const NOW = Date.UTC(2026, 11, 5, 3, 0);
const F = createFakeFirestore({now: () => NOW});
const {exports: X} = loadIndexClosure(['srvAssertMemberInvitationGrantAllowed'], F, {HttpsError});
const Ts = F.Ts;
const PERM = Date.UTC(9999, 0, 1) - 9 * 3600e3;
const SRC = readServerSource();

function code(fn) {
  try { fn(); return 'OK'; } catch (e) { return (e.details && e.details.code) || e.code; }
}

test('RA-01 멤버 초대 수락 — 유한 제한 허용 · 영구/블랙 거절 · 정각 해제', () => {
  const g = (d) => code(() => X.srvAssertMemberInvitationGrantAllowed(d, NOW));
  assert.strictEqual(g({restrictedUntil: new Ts(NOW + 24 * 3600e3), restrictionSource: 'auto'}), 'OK', '유한 auto');
  assert.strictEqual(g({restrictedUntil: new Ts(NOW + 24 * 3600e3), restrictionSource: 'manual'}), 'OK', '유한 manual');
  assert.strictEqual(g({restrictedUntil: new Ts(PERM)}), 'ACCOUNT_PERMANENTLY_RESTRICTED', '영구');
  assert.strictEqual(g({isBlacklisted: true}), 'ACCOUNT_BLACKLISTED', '블랙');
  assert.strictEqual(g({restrictedUntil: new Ts(NOW)}), 'OK', '정각');
  assert.strictEqual(g({}), 'OK');
});

test('RA-02 원문 배선 — 멤버 수락은 freeze 판정 뒤 권한 판정 · 새 근무 약속 gate 6곳 유지', () => {
  const i = SRC.indexOf('srvAssertNotDeletingAccount(userSnap.data());\n      // [INVITE-ROLE-GRANT]');
  assert.ok(i > 0, '멤버 수락 freeze 판정');
  assert.ok(SRC.indexOf('srvAssertMemberInvitationGrantAllowed(userSnap.data(), Date.now());', i) > i);
  const gates = [
    'srvAssertNoRestrictionForNewCommitment(await srvAssertAccountNotFrozenInTx(tx, applicantUid, "근로자"), "admin");',
    'srvAssertNoRestrictionForNewCommitment(await srvAssertAccountNotFrozenInTx(tx, approveApplicantUid, "근로자"), "admin");',
    'srvAssertNoRestrictionForNewCommitment(await srvAssertAccountNotFrozenInTx(tx, callerUid, "사용자"), "worker");',
  ];
  for (const g of gates) assert.ok(SRC.includes(g), g.slice(0, 80));
  // 지원 · 초대 수락 · 근무 변경 수락은 각자 restrictedUntil 판정을 그대로 둔다.
  assert.ok(/restrictedUntilTs && restrictedUntilTs\.toDate\(\) > new Date\(\)/.test(SRC), '지원');
  assert.ok(SRC.includes('const freshRestrictedUntil = freshUserData.restrictedUntil'), '초대 수락');
  assert.ok(SRC.includes('u.restrictedUntil as admin.firestore.Timestamp | undefined'), '근무 변경 수락');
});
