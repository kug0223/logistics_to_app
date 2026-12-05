'use strict';
/**
 * [bundle7 · 2026-12-03 · 감사317 §5 후보③] 신분증 상태 일괄 판정 — 읽기(판정)와 만료 정리(쓰기) 분리.
 *   callableCheckIdCardAccessBatch = 판정(srvIdCardAccessBatchRead) + 만료 승인 문서 update(예전 그대로).
 *   읽기 묶음 항목 idCardAccessBatchView = 같은 판정만(쓰기 0).
 *
 *   A index.ts 원문 폐포(auth_kakao_index_harness.loadIndexClosure) + 가짜 저장소 — 네트워크·실제 Firestore 0.
 *   RB7-01 parity — 묶음 항목 data = 같은 auth·같은 인자의 개별 endpoint 응답(deepEqual) · 상태 7종(승인·만료·대기·거절·
 *          business 열람권·지원 비확정 revoked·요청 없음 null) 실제 포함(빈 parity 방지) · 50명 경계.
 *   RB7-02 쓰기 — 묶음 = 쓰기 0 · fence 1회 / 개별 = 만료 승인 문서만 update {status:'expired'}(예전과 같은 쓰기) ·
 *          개별을 다시 불러도 응답 같음(저장 상태가 expired 가 되어도 표시 동일).
 *   RB7-03 거절 — 남의 requesterId(permission-denied) · requesterId 없음 · 51명(invalid-argument) · 빈 목록 = 개별과 같다.
 *          미인증은 묶음 자체가 unauthenticated. 개별 callableCheckIdCardAccessBatch 는 여전히 묶음 허용 목록 밖.
 */
process.env.TZ = 'UTC';
const {test} = require('node:test');
const assert = require('assert');
const {createFakeFirestore} = require('./consent_r4d_fakestore');
const {loadIndexClosure} = require('./auth_kakao_index_harness');

const RealDate = Date;
const H = 3600 * 1000; const DAY = 24 * H;
const NOW = RealDate.UTC(2026, 11, 3, 1, 0);
class FakeDate extends RealDate {
  constructor(...a) { if (a.length === 0) super(NOW); else super(...a); }
  static now() { return NOW; }
}
class HttpsError extends Error {
  constructor(code, message, details) { super(message); this.code = code; this.details = details; }
}
const QCON = {};
for (const k of ['log', 'info', 'warn', 'error', 'debug']) QCON[k] = () => {};
const F = createFakeFirestore({now: () => NOW});
const Ts = F.Ts;
const {exports: X, info} = loadIndexClosure(['callableGetReadBundle', 'callableCheckIdCardAccessBatch'],
  F, {HttpsError, console: QCON, Date: FakeDate});
console.log('[폐포] ' + info);
const call = (fn, data, uid) => fn({data, auth: uid ? {uid, token: {}} : undefined});

function seed() {
  F.reset();
  F.put('businesses/b1', {name: '평택', ownerId: 'own1', adminIds: ['own1']});
  F.put('businesses/b2', {name: '다른', ownerId: 'own9', adminIds: ['own9']});
  F.put('users/own1', {role: 'BUSINESS_ADMIN', name: '사장', businessId: 'b1'});
  F.put('users/own9', {role: 'BUSINESS_ADMIN', name: '남', businessId: 'b2'});
  for (const w of ['w1', 'w2', 'w3', 'w4', 'w5', 'w6', 'w7']) {
    F.put(`users/${w}`, {role: 'USER', name: w});
    F.put(`applications/a_${w}`, {uid: w, businessId: 'b1', status: w === 'w6' ? 'CANCELED' : 'CONFIRMED'});
  }
  const g = (id, o) => F.put(`idCardAccessRequests/${id}`, Object.assign({requesterId: 'own1', requesterBusinessId: 'b1',
    status: 'approved', expiresAt: new Ts(NOW + DAY), respondedAt: new Ts(NOW - H), requestedAt: new Ts(NOW - 2 * H)}, o));
  g('g1', {targetUserId: 'w1', applicationId: 'a_w1'}); // 승인 · 유효
  g('g2', {targetUserId: 'w2', applicationId: 'a_w2', expiresAt: new Ts(NOW - H)}); // 승인 · 만료(저장 상태 approved)
  g('g3', {targetUserId: 'w3', applicationId: 'a_w3', status: 'pending', expiresAt: null}); // 대기
  g('g4', {targetUserId: 'w4', applicationId: 'a_w4', status: 'rejected'}); // 거절
  g('g5', {targetUserId: 'w5', applicationId: 'a_w5', requesterId: 'business:b1'}); // business 열람권(개인 없음)
  g('g6', {targetUserId: 'w6', applicationId: 'a_w6'}); // 승인이지만 지원 비확정 → revoked
  // w7: 요청 없음 → null
}
const ALL = ['w1', 'w2', 'w3', 'w4', 'w5', 'w6', 'w7'];
const view = (data) => ({k: 'i', fn: 'idCardAccessBatchView', data});

async function individual(data, uid) {
  try { return {ok: true, data: await call(X.callableCheckIdCardAccessBatch, data, uid)}; } catch (e) { return {ok: false, code: e.code}; }
}

test('RB7-01 parity — 묶음 판정 = 개별 endpoint 응답(deepEqual) · 상태 7종 실제 포함', async () => {
  seed();
  const data = {requesterId: 'own1', targetUserIds: ALL};
  const b = await call(X.callableGetReadBundle, {generation: 'g7', items: [view(data)]}, 'own1');
  assert.strictEqual(b.version, 1);
  assert.strictEqual(b.results.i.ok, true, JSON.stringify(b.results.i));
  // 묶음 먼저(쓰기 0) → 개별(판정 뒤 만료 정리 쓰기) — 개별 응답은 쓰기 전 판정이다.
  const ind = await individual(data, 'own1');
  assert.strictEqual(ind.ok, true);
  assert.deepStrictEqual(b.results.i.data, ind.data);
  const r = ind.data.requests;
  assert.strictEqual(r.w1.status, 'approved');
  assert.strictEqual(r.w2.status, 'expired', '만료는 읽는 시점 계산으로 expired');
  assert.strictEqual(r.w3.status, 'pending');
  assert.strictEqual(r.w4.status, 'rejected');
  assert.strictEqual(r.w5.status, 'approved');
  assert.strictEqual(r.w5.id, 'g5', 'business 열람권 대체 — 개별과 같은 규칙');
  assert.strictEqual(r.w6.status, 'revoked');
  assert.strictEqual(r.w6.unusableReason, 'GRANT_APPLICATION_INACTIVE');
  assert.strictEqual(r.w7, null);
  // 50명 경계 — 둘 다 성공 · 같은 응답
  seed();
  const many = {requesterId: 'own1', targetUserIds: [...ALL, ...Array.from({length: 43}, (_, i) => `x${i}`)]};
  assert.strictEqual(many.targetUserIds.length, 50);
  const b50 = await call(X.callableGetReadBundle, {items: [view(many)]}, 'own1');
  const i50 = await individual(many, 'own1');
  assert.strictEqual(b50.results.i.ok, true);
  assert.deepStrictEqual(b50.results.i.data, i50.data);
});

test('RB7-02 쓰기 — 묶음 판정은 쓰기 0 · 개별은 만료 승인 문서만 예전처럼 expired 로 정리', async () => {
  seed();
  const data = {requesterId: 'own1', targetUserIds: ALL};
  F.clearLog();
  await call(X.callableGetReadBundle, {items: [view(data)]}, 'own1');
  assert.strictEqual(F.W.commits.length + F.W.direct.length, 0, '묶음 = 읽기 전용');
  assert.strictEqual(F.W.reads.filter((x) => x.path && x.path.startsWith('account_deletion_tombstones/')).length, 1, 'fence 1회');
  assert.strictEqual(F.get('idCardAccessRequests/g2').status, 'approved', '묶음 뒤 저장 상태 그대로');
  F.clearLog();
  const first = await individual(data, 'own1');
  assert.strictEqual(F.W.commits.length, 0);
  assert.deepStrictEqual(F.W.direct.map((w) => [w.op, w.path, w.data]),
    [['update', 'idCardAccessRequests/g2', {status: 'expired'}]], '개별 = 만료 문서 1건 update(예전과 같은 쓰기)');
  assert.strictEqual(F.get('idCardAccessRequests/g2').status, 'expired');
  // 저장 상태가 expired 가 된 뒤에도 표시는 같다(묶음·개별 모두)
  F.clearLog();
  const again = await individual(data, 'own1');
  assert.deepStrictEqual(again.data, first.data);
  assert.strictEqual(F.W.direct.length, 0, '이미 expired — 다시 쓰지 않는다');
  const b2 = await call(X.callableGetReadBundle, {items: [view(data)]}, 'own1');
  assert.deepStrictEqual(b2.results.i.data, first.data);
});

test('RB7-03 거절·입력 — 개별 endpoint 와 같은 code(항목 단위) · 미인증 · 개별 이름은 여전히 목록 밖', async () => {
  seed();
  const cases = [
    {k: 'other', data: {requesterId: 'own9', targetUserIds: ['w1']}}, // 남의 requesterId
    {k: 'noreq', data: {targetUserIds: ['w1']}},
    {k: 'over', data: {requesterId: 'own1', targetUserIds: Array.from({length: 51}, (_, i) => `y${i}`)}},
    {k: 'empty', data: {requesterId: 'own1', targetUserIds: []}},
  ];
  F.clearLog();
  const b = await call(X.callableGetReadBundle, {items: cases.map((c) => ({k: c.k, fn: 'idCardAccessBatchView', data: c.data}))}, 'own1');
  for (const c of cases) {
    const ind = await individual(c.data, 'own1');
    const r = b.results[c.k];
    if (ind.ok) {
      assert.strictEqual(r.ok, true, c.k);
      assert.deepStrictEqual(r.data, ind.data, c.k);
    } else {
      assert.strictEqual(r.ok, false, c.k);
      assert.strictEqual(r.code, ind.code, c.k);
    }
  }
  assert.strictEqual(b.results.other.code, 'permission-denied');
  assert.strictEqual(b.results.noreq.code, 'invalid-argument');
  assert.strictEqual(b.results.over.code, 'invalid-argument');
  assert.deepStrictEqual(b.results.empty.data, {requests: {}});
  // 남의 사업장 관리자(own9)가 자기 이름으로 w1 을 물어도 own1 열람권은 보이지 않는다(개별과 같다)
  const o9 = {requesterId: 'own9', targetUserIds: ['w1']};
  const b9 = await call(X.callableGetReadBundle, {items: [view(o9)]}, 'own9');
  assert.deepStrictEqual(b9.results.i.data, (await individual(o9, 'own9')).data);
  assert.strictEqual(b9.results.i.data.requests.w1, null);
  await assert.rejects(call(X.callableGetReadBundle, {items: [view({requesterId: 'own1', targetUserIds: ['w1']})]}, null),
    (e) => e.code === 'unauthenticated');
  await assert.rejects(call(X.callableGetReadBundle, {items: [
    {k: 'i', fn: 'callableCheckIdCardAccessBatch', data: {requesterId: 'own1', targetUserIds: ['w1']}},
  ]}, 'own1'), (e) => e.code === 'invalid-argument', '쓰기 포함 개별 이름은 묶지 않는다');
});
