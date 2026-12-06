/**
 * [Q44 · 판정302 §3 · 12-05] 전화번호 근로자 검색 — 같은 번호 USER 여럿이면 '미가입'과 구분되는 최소 사유.
 *   PL-01 0명 → {uid:null}(사유 없음 · 기존 그대로)
 *   PL-02 1명 → 그 계정
 *   PL-03 2명 → {uid:null, reason:"AMBIGUOUS"} · 이름·uid·수 노출 0
 */
'use strict';
const test = require('node:test');
const assert = require('assert');
const {createFakeFirestore} = require('./consent_r4d_fakestore');
const {loadIndexClosure} = require('./auth_kakao_index_harness');

class HttpsError extends Error {
  constructor(code, message, details) { super(message); this.code = code; this.details = details; }
}
const QCON = {};
for (const k of ['log', 'info', 'warn', 'error', 'debug']) QCON[k] = () => {};
const F = createFakeFirestore({now: () => Date.UTC(2026, 11, 5, 3)});
const {exports: X} = loadIndexClosure(['callableGetUserByPhone'], F, {HttpsError, console: QCON});
const call = (phone) => X.callableGetUserByPhone({data: {phone}, auth: {uid: 'adm'}, app: {}});

function seed() {
  F.reset();
  F.put('users/adm', {role: 'BUSINESS_ADMIN', accountStatus: 'active'});
}

test('PL-01 0명 → uid null · 사유 없음', async () => {
  seed();
  assert.deepStrictEqual(await call('01011112222'), {uid: null});
});

test('PL-02 1명 → 그 계정', async () => {
  seed();
  F.put('users/w1', {role: 'USER', name: '김근로', authPhone: '01011112222'});
  const r = await call('010-1111-2222');
  assert.strictEqual(r.uid, 'w1');
});

test('PL-03 2명 → AMBIGUOUS · 후보 정보 0', async () => {
  seed();
  F.put('users/w1', {role: 'USER', name: '김근로', authPhone: '01011112222'});
  F.put('users/w2', {role: 'USER', name: '이근로', contactPhone: '010-1111-2222'});
  F.put('users/b1', {role: 'BUSINESS_ADMIN', name: '사장', authPhone: '01011112222'});
  const r = await call('01011112222');
  assert.deepStrictEqual(r, {uid: null, reason: 'AMBIGUOUS'});
});
