/**
 * [H-M32 · 판정302 §3 · 12-05] 사업장 관리자 입구는 '관계 + 목적 capability' 하나로 판정한다.
 *
 *   assertBizAdmin 은 같은 사업장 SubAdmin 배정·멤버 행만 보고 권한 플래그(perm)는 보지 않았다.
 *   권한 플래그가 하나도 없는 SubAdmin 도 재배치 제안·근태 존재·월별 평가 원문·서류 상태를 읽고
 *   사업장 이미지(사업자등록증 경로 포함)를 올릴 수 있었다.
 *
 *   PG-01 재배치 제안 목록: 플래그 0 SubAdmin 거절 · canManageTo 통과 · 소유자 통과 · 다른 사업장 SubAdmin 거절
 *   PG-02 근태 존재 여부: canManageTo 단독 거절 · canManageWage 통과
 *   PG-03 월별 평가 원문: 급여 전용 거절 · canManageWorkers 통과
 *   PG-04 배선: 6 입구가 authorizeBusiness + 목적 capability · assertBizAdmin 사본 0
 *   PG-05 assertBizAdmin 남은 호출처 = 명시 목록(각각 바로 뒤 perm 판정이 있거나 정책 결정 대기) — 새 호출처 금지
 */
'use strict';
const test = require('node:test');
const assert = require('assert');
const {createFakeFirestore} = require('./consent_r4d_fakestore');
const {loadIndexClosure} = require('./auth_kakao_index_harness');
const {readServerSource} = require('./support/server_source');
const fs = require('fs');
const path = require('path');

class HttpsError extends Error {
  constructor(code, message, details) { super(message); this.code = code; this.details = details; }
}
const NOW = Date.UTC(2026, 11, 5, 3);
const QCON = {};
for (const k of ['log', 'info', 'warn', 'error', 'debug']) QCON[k] = () => {};
const F = createFakeFirestore({now: () => NOW});
const {exports: X} = loadIndexClosure(
  ['callableGetConfirmedReassignmentProposalsByBiz', 'callableAdminHasAttendanceRecord', 'callableGetMonthlyReviewsForUser'],
  F, {HttpsError, console: QCON});
const call = async (fn, uid, data) => {
  try { return {ok: await fn({data, auth: {uid}, app: {}})}; } catch (e) { return {code: e.code}; }
};

function seed() {
  F.reset();
  F.put('businesses/B1', {ownerId: 'own', adminIds: []});
  F.put('businesses/B2', {ownerId: 'own2', adminIds: []});
  F.put('users/own', {role: 'BUSINESS_ADMIN', accountStatus: 'active'});
  const sub = (uid, biz, perms) => {
    F.put('users/' + uid, {role: 'USER', accountStatus: 'active', subAdminBusinessIds: [biz]});
    F.put(`businesses/${biz}/members/${uid}`, {permissions: perms});
  };
  sub('none', 'B1', {});
  sub('to', 'B1', {canManageTo: true});
  sub('wage', 'B1', {canManageWage: true});
  sub('workers', 'B1', {canManageWorkers: true});
  sub('other', 'B2', {canManageTo: true, canManageWorkers: true, canManageWage: true});
}

test('PG-01 재배치 제안 목록 — 플래그 0 거절 · canManageTo/소유자 통과 · 다른 사업장 거절', async () => {
  seed();
  const fn = X.callableGetConfirmedReassignmentProposalsByBiz;
  assert.strictEqual((await call(fn, 'none', {businessId: 'B1'})).code, 'permission-denied');
  assert.strictEqual((await call(fn, 'wage', {businessId: 'B1'})).code, 'permission-denied');
  assert.strictEqual((await call(fn, 'other', {businessId: 'B1'})).code, 'permission-denied');
  assert.ok((await call(fn, 'to', {businessId: 'B1'})).ok);
  assert.ok((await call(fn, 'own', {businessId: 'B1'})).ok);
});

test('PG-02 근태 존재 여부 — canManageTo 단독 거절 · canManageWage 통과', async () => {
  seed();
  const fn = X.callableAdminHasAttendanceRecord;
  const d = {businessId: 'B1', applicationId: 'A1'};
  assert.strictEqual((await call(fn, 'none', d)).code, 'permission-denied');
  assert.strictEqual((await call(fn, 'to', d)).code, 'permission-denied');
  assert.deepStrictEqual((await call(fn, 'wage', d)).ok, {hasRecord: false});
});

test('PG-03 월별 평가 원문 — 급여 전용 거절 · canManageWorkers 통과', async () => {
  seed();
  const fn = X.callableGetMonthlyReviewsForUser;
  const d = {businessId: 'B1', targetUserId: 'w1'};
  assert.strictEqual((await call(fn, 'none', d)).code, 'permission-denied');
  assert.strictEqual((await call(fn, 'wage', d)).code, 'permission-denied');
  assert.ok((await call(fn, 'workers', d)).ok);
});

const SRC = readServerSource();
const body = (name) => {
  const i = SRC.indexOf('export const ' + name + ' ');
  assert.ok(i >= 0, name);
  return SRC.slice(i, SRC.indexOf('\nexport const ', i + 10));
};

test('PG-04 배선 — 6 입구 authorizeBusiness + capability · assertBizAdmin 0', () => {
  const want = {
    callableUploadBusinessImage: ['ownerOrAdminOnly: true', 'perm: "canManageTo"'],
    callableGetMonthlyReviewsForUser: ['anyPerm: ["canManageTo", "canManageWorkers", "canManageContract"]'],
    callableAdminHasAttendanceRecord: ['anyPerm: ["canManageWorkers", "canManageWage"]'],
    callableGetAttendanceForClosing: ['anyPerm: ["canManageWorkers", "canManageWage"]'],
    callableGetConfirmedReassignmentProposalsByBiz: ['anyPerm: ["canManageTo", "canManageWorkers"]'],
    callableGetApplicantDocumentReview: ['anyPerm: ["canManageTo", "canManageWorkers", "canManageContract"]'],
  };
  for (const [fn, needles] of Object.entries(want)) {
    const b = body(fn);
    assert.ok(!b.includes('assertBizAdmin('), fn + ': assertBizAdmin 사본');
    assert.ok(b.includes('authorizeBusiness(callerUid, businessId'), fn);
    for (const n of needles) assert.ok(b.includes(n), fn + ' ' + n);
  }
});

test('PG-05 assertBizAdmin 남은 호출처 = 명시 목록', () => {
  // 각 항목: 같은 입구 안 바로 뒤에 perm 판정이 있거나(괄호) 정책 결정 대기.
  const ALLOW = {
    'application/applicant_documents.ts': 2, // 서류 원본 URL·검토 결정 — srvCanReviewApplicantDocuments
    'application/queries.ts': 1, // 목적별 capability(APPLICATION_READ_PURPOSES)
    'common/guard.ts': 2, // srvAssertWageAuthority · srvAssertToAuthority 본체
    'contract/void.ts': 1, // 바로 뒤 authorizeBusinessInTx(canManageContract)
    'profile/documents.ts': 1, // srvCanReviewApplicantDocuments
    'profile/users.ts': 1, // callableGetWorkerBasicProfile — workerDirectory 정책과 같음 · 좁힐지 판정 대기
    'wage/tax_identity_write.ts': 1, // srvCanReviewApplicantDocuments
  };
  const root = path.join(__dirname, '..', 'src');
  const got = {};
  const walk = (d) => {
    for (const e of fs.readdirSync(d, {withFileTypes: true})) {
      const p = path.join(d, e.name);
      if (e.isDirectory()) walk(p);
      else if (e.name.endsWith('.ts')) {
        const n = (fs.readFileSync(p, 'utf8').match(/await assertBizAdmin\(|= await assertBizAdmin\(/g) || []).length;
        if (n) got[path.relative(root, p).split(path.sep).join('/')] = n;
      }
    }
  };
  walk(root);
  assert.deepStrictEqual(got, ALLOW, '새 assertBizAdmin 호출처 — authorizeBusiness + 목적 capability 를 쓴다');
});
