/**
 * [H-M3 · 판정302 §3 · 12-05] 새 약속 공통 관문 — 승인(callableApproveApplicationForReview)과
 * 확정(callableConfirmApplication)이 같은 관문을 지난다.
 *
 *   CG-01..05 원문 관문 함수를 가짜 저장소 거래로 실행(재구현 0):
 *     계약 준비 미완(사업장 미승인 · 템플릿 없음 · 날인 없음) · 급여 기준 미확인 → POSTING_NOT_READY · 준비 완료 → 통과
 *   CG-06 마감 슬롯 · 만료 공고(수동 마감 제외) → 거절
 *   CG-07 급여 기준 고정 — 없을 때만 채움 · 규칙 없으면 만들지 않음
 *   CG-08 배선 — 두 writer 모두 거래 안 · 멱등 분기 뒤 · 첫 쓰기 전에 같은 함수를 부르고, 옛 인라인 사본이 남지 않음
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
const NOW = Date.UTC(2026, 11, 5, 0);
const F = createFakeFirestore({now: () => NOW});
const {exports: X} = loadIndexClosure(
  ['srvAssertCommitmentContractReadyInTx', 'srvAssertCommitmentSeatOpen', 'srvCommitmentPolicySnapshotFields',
    'ATTENDANCE_POLICY_MATERIAL_FIELDS', 'POLICY_ACTOR_BUSINESS_ADMIN'],
  F, {HttpsError});

// 확인된 근태·급여 기준 한 벌(7개 숫자는 원문 목록에서 가져온다 — 값 자체는 임의).
const RULES = {};
X.ATTENDANCE_POLICY_MATERIAL_FIELDS.forEach((k, i) => { RULES[k] = i + 1; });
const CONFIRMED = {...RULES, confirmedAt: new F.Ts(NOW - 86400e3), confirmedBy: 'owner', actorRole: X.POLICY_ACTOR_BUSINESS_ADMIN};

function seedBiz(id, {approved = true, template = true, seal = true, policy = true} = {}) {
  const biz = {isApproved: approved, ownerId: 'owner-' + id};
  if (policy) { biz.attendanceRules = RULES; biz.attendancePolicyConfirmation = CONFIRMED; }
  F.put('businesses/' + id, biz);
  F.put('users/owner-' + id, seal ? {sealBase64: 'AAAA'} : {});
  if (template) F.put('businesses/' + id + '/contract_templates/t1', {templateType: 'daily'});
  return biz;
}
async function gate(bizId, app = {status: 'PENDING'}, verb = '승인') {
  return F.db.runTransaction(async (tx) => {
    const snap = await tx.get(F.db.collection('businesses').doc(bizId));
    await X.srvAssertCommitmentContractReadyInTx(tx, bizId, snap.data(), app, verb);
    return 'OK';
  });
}
async function reason(p) {
  try { await p; return 'OK'; } catch (e) { return e.details?.reason ?? e.message; }
}

test('CG-01 준비 완료 사업장 → 통과', async () => {
  seedBiz('ok');
  assert.strictEqual(await reason(gate('ok')), 'OK');
});
test('CG-02 미승인 사업장 → BUSINESS_NOT_APPROVED (문구에 행위 이름)', async () => {
  seedBiz('na', {approved: false});
  await assert.rejects(gate('na'), (e) => e.code === 'failed-precondition' &&
    e.details.reason === 'BUSINESS_NOT_APPROVED' && e.message.startsWith('POSTING_NOT_READY:') && e.message.includes('승인할 수 없습니다'));
});
test('CG-03 계약서 템플릿 없음 → NO_CONTRACT_TEMPLATE', async () => {
  seedBiz('nt', {template: false});
  assert.strictEqual(await reason(gate('nt')), 'NO_CONTRACT_TEMPLATE');
});
test('CG-04 사업주 날인 없음 → NO_EMPLOYER_SEAL', async () => {
  seedBiz('ns', {seal: false});
  assert.strictEqual(await reason(gate('ns')), 'NO_EMPLOYER_SEAL');
});
test('CG-05 급여 기준 미확인 → 정책 사유로 거절 · 확정 문구도 같은 함수', async () => {
  seedBiz('np', {policy: false});
  assert.strictEqual(await reason(gate('np')), 'NO_ATTENDANCE_POLICY');
  seedBiz('np2');
  // 지원서에 다른 기준이 고정돼 있고 그 기준의 확인이 없으면 거절(사업장 현재 확인을 빌려 쓰지 않음).
  const other = {...RULES, [X.ATTENDANCE_POLICY_MATERIAL_FIELDS[0]]: 999};
  assert.strictEqual(await reason(gate('np2', {status: 'PENDING', attendancePolicySnapshot: other}, '확정')),
    'APPLICATION_POLICY_NOT_ACKNOWLEDGED');
});

const snap = (data) => ({exists: data != null, data: () => data});
test('CG-06 마감 슬롯 · 만료 공고 거절 · 수동 마감 공고/열린 슬롯 허용', () => {
  assert.throws(() => X.srvAssertCommitmentSeatOpen(null, snap({status: 'closed'}), '승인'), /마감된 슬롯에는 승인할 수 없습니다/);
  assert.throws(() => X.srvAssertCommitmentSeatOpen(snap({status: 'EXPIRED'}), null, '승인'), /만료된 공고에는 승인할 수 없습니다/);
  assert.throws(() => X.srvAssertCommitmentSeatOpen(snap({status: 'CLOSED'}), null, '확정'), /만료된 공고에는 확정할 수 없습니다/);
  assert.doesNotThrow(() => X.srvAssertCommitmentSeatOpen(snap({status: 'CLOSED', isManualClosed: true}), null, '승인'));
  assert.doesNotThrow(() => X.srvAssertCommitmentSeatOpen(null, snap({status: 'open'}), '승인'));
  assert.doesNotThrow(() => X.srvAssertCommitmentSeatOpen(null, snap(null), '승인'));
});
test('CG-07 급여 기준 고정 — 없을 때만 · 규칙 없으면 0', () => {
  const f = X.srvCommitmentPolicySnapshotFields({}, {attendanceRules: RULES});
  assert.ok(f.attendancePolicySnapshot && typeof f.attendancePolicySnapshot === 'object');
  assert.deepStrictEqual(X.srvCommitmentPolicySnapshotFields({attendancePolicySnapshot: {a: 1}}, {attendanceRules: RULES}), {});
  assert.deepStrictEqual(X.srvCommitmentPolicySnapshotFields({}, {}), {});
});

test('CG-08 배선 — 승인·확정 모두 같은 관문을 거래 안 · 멱등 뒤 · 첫 쓰기 전에', () => {
  const SRC = readServerSource();
  const body = (name) => {
    const i = SRC.indexOf(`export const ${name} = onCall(`); assert.ok(i >= 0, name);
    const j = SRC.indexOf('\nexport const ', i + 10); return SRC.slice(i, j < 0 ? SRC.length : j);
  };
  for (const [name, verb] of [['callableApproveApplicationForReview', '승인'], ['callableConfirmApplication', '확정']]) {
    const fn = body(name);
    const tx = fn.indexOf('db.runTransaction(');
    const ready = fn.indexOf('await srvAssertCommitmentContractReadyInTx(');
    const seat = fn.indexOf('srvAssertCommitmentSeatOpen(');
    const pin = fn.indexOf('srvCommitmentPolicySnapshotFields(');
    const firstWrite = fn.indexOf('tx.update(', tx);
    assert.ok(tx > 0 && ready > tx && seat > tx, `${name}: 관문이 거래 안에 없다`);
    assert.ok(fn.slice(tx, ready).includes('"CONTRACT_PENDING"'), `${name}: 멱등 분기보다 앞`);
    assert.ok(firstWrite > ready && firstWrite > seat, `${name}: 첫 쓰기보다 뒤`);
    assert.ok(pin > ready, `${name}: 기준 고정 없음`);
    assert.ok(fn.includes(`"${verb}")`), `${name}: 행위 이름`);
    // 옛 인라인 사본이 남으면 규칙이 두 벌이 된다.
    assert.ok(!fn.includes('evaluateContractCapability('), `${name}: 인라인 계약 준비 사본`);
    assert.ok(!fn.includes('srvApplicationPolicyOwnership('), `${name}: 인라인 정책 사본`);
  }
});
