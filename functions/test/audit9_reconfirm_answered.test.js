/**
 * [12-06 감사9 A9-03] callableRespondToReconfirm — 이미 응답된 근무의 재응답은 **기록된** 응답을 돌려준다.
 *   예전: action = 요청값 → '출근 확인' 뒤 '출근 불가'를 누르면 취소 없이 앱이 '근무가 취소되었습니다'.
 *   A index.ts 원문 폐포 실행(재구현 0) · 가짜 저장소 · 네트워크 0.
 */
'use strict';
const test = require('node:test');
const assert = require('assert');
const {createFakeFirestore} = require('./consent_r4d_fakestore');
const {loadIndexClosure} = require('./auth_kakao_index_harness');

class HttpsError extends Error {
  constructor(code, message, details) { super(message); this.code = code; this.details = details; }
}
const NOW = Date.UTC(2026, 11, 6, 3, 0);
const F = createFakeFirestore({now: () => NOW});
const QCON = {log() {}, info() {}, warn() {}, error() {}, debug() {}};
const {exports: X} = loadIndexClosure(['callableRespondToReconfirm'], F, {HttpsError, console: QCON});
const call = (fn, data, uid) => fn({data, auth: uid ? {uid, token: {}} : undefined});

test('RC-1 출근 확인 뒤 출근 불가 = 취소 0 · action=confirmed(기록값)', async () => {
  F.put('users/w1', {role: 'USER', accountStatus: 'active', name: 'W'});
  F.put('applications/a1', {uid: 'w1', status: 'CONFIRMED', reconfirmStatus: 'confirmed', businessId: 'b1', toId: 't1',
    workDate: new F.Ts(NOW + 24 * 3600 * 1000)});
  const out = await call(X.callableRespondToReconfirm, {applicationId: 'a1', response: 'declined'}, 'w1');
  assert.strictEqual(out.alreadyProcessed, true);
  assert.strictEqual(out.action, 'confirmed', '기록된 응답');
  assert.strictEqual(F.get('applications/a1').status, 'CONFIRMED', '취소 0');
});

test('RC-2 같은 응답 재전송 = action 같음', async () => {
  F.put('applications/a2', {uid: 'w1', status: 'CONFIRMED', reconfirmStatus: 'confirmed', businessId: 'b1', toId: 't1',
    workDate: new F.Ts(NOW + 24 * 3600 * 1000)});
  const out = await call(X.callableRespondToReconfirm, {applicationId: 'a2', response: 'confirmed'}, 'w1');
  assert.deepStrictEqual({a: out.action, p: out.alreadyProcessed}, {a: 'confirmed', p: true});
});
