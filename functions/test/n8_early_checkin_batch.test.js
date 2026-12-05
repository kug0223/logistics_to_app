'use strict';
/**
 * [N8 · 조기 출근 차단 제거 — 관리자 일괄 출근] srvBatchCheckInTimeGate 의 beforeCommittedWindow 하한을 지웠다(대표 11-18).
 *   유지 음성: 미래 시각 · 약속 시각 모름 · 근로자/사업장 불일치 · 운영 종료 · 기존 calculated 근태 보호.
 *   근로자 self 경로는 checkin_end_guard.test.js CE-19·19b–e(빌드 핸들러)가 본다.
 *   N8_EXPECT_OLD=1 이면 이전 원문의 조기 거절(beforeCommittedWindow)을 재현한다.
 */
const {test} = require('node:test');
const assert = require('assert');
const {createFakeFirestore} = require('./consent_r4d_fakestore');
const {loadIndexClosure} = require('./auth_kakao_index_harness');

const OLD = process.env.N8_EXPECT_OLD === '1';
const RealDate = Date;
const NOW = RealDate.UTC(2026, 10, 27, 3, 0); // KST 2026-11-27 12:00
const KST = 9 * 3600000;
const KST_MID = (d) => RealDate.UTC(2026, 10, d) - KST;
const H = 3600000;
class FakeDate extends RealDate {
  constructor(...a) { if (a.length === 0) super(NOW); else super(...a); }
  static now() { return NOW; }
}
class HttpsError extends Error { constructor(code, message, details) { super(message); this.code = code; this.details = details; } }
const QCON = {}; for (const k of ['log', 'info', 'warn', 'error', 'debug']) QCON[k] = () => {};
const F = createFakeFirestore({now: () => NOW});
const {exports: X} = loadIndexClosure(['callableBatchCheckIn'], F, {HttpsError, console: QCON, Date: FakeDate});
const Ts = F.Ts;
const go = async (fn, data, uid = 'own1') => { try { return {ok: true, r: await fn({data, auth: {uid, token: {}}})}; } catch (e) { return {ok: false, e}; } };

function fixture(appOver = {}, att) {
  F.reset();
  F.put('users/own1', {role: 'BUSINESS_ADMIN', accountStatus: 'active', name: '사장', businessId: 'b1'});
  F.put('users/w1', {role: 'USER', accountStatus: 'active', name: '근로자'});
  F.put('businesses/b1', {name: '평택', ownerId: 'own1', adminIds: ['own1'], isApproved: true});
  F.put('tos/t1', {businessId: 'b1', status: 'ACTIVE'});
  F.put('tos/t1/slots/s1', {date: new Ts(KST_MID(25)), status: 'open'});
  F.put('applications/a1', Object.assign({uid: 'w1', businessId: 'b1', status: 'CONFIRMED', type: 'short', toId: 't1', slotId: 's1',
    startTime: '09:00', endTime: '18:00', selectedWorkType: '분류', wage: 10000, wageType: 'hourly'}, appOver));
  if (att) F.put('attendance/a1_20261125', Object.assign({applicationId: 'a1', userId: 'w1', businessId: 'b1', workDate: new Ts(KST_MID(25))}, att));
}
const ci = (entries) => go(X.callableBatchCheckIn, {businessId: 'b1', entries});
const ent = (o = {}) => Object.assign({applicationId: 'a1', workDateMs: KST_MID(25), userId: 'w1', businessName: '평택',
  workType: '분류', status: 'present', checkInMs: KST_MID(25) + 9 * H}, o);
const att = () => F.get('attendance/a1_20261125');
const resultOf = (o) => JSON.stringify(o.ok ? o.r : {err: o.e && o.e.message});

test('B1 09:00 근무에 07:00 출근 기록(2시간 이른) — 처리된다 · 원본 시각 기록', async () => {
  fixture();
  const o = await ci([ent({checkInMs: KST_MID(25) + 7 * H})]);
  if (OLD) {
    assert.strictEqual(att(), undefined, '재현: beforeCommittedWindow 로 건너뜀 · 근태 0 ' + resultOf(o));
    assert.ok(resultOf(o).includes('beforeCommittedWindow') || resultOf(o).includes('fail') || resultOf(o).includes('skip'), resultOf(o));
    return;
  }
  assert.ok(o.ok, resultOf(o));
  const a = att();
  assert.ok(a, '근태가 생겼다 ' + resultOf(o));
  const raw = (a.originalCheckIn || a.checkIn);
  assert.strictEqual(raw.toMillis(), KST_MID(25) + 7 * H, '원본 punch 07:00');
  assert.ok(!resultOf(o).includes('beforeCommittedWindow'));
});

test('B2 08:45(유예 안) — 예전과 같이 처리(대조)', async () => {
  fixture();
  const o = await ci([ent({checkInMs: KST_MID(25) + 8.75 * H})]);
  assert.ok(o.ok, resultOf(o));
  assert.ok(att(), resultOf(o));
});

test('B3 유지 음성 — 미래 시각(지금 + 1시간) 거절(futureCheckInTime) · 근태 0', async () => {
  fixture({}, undefined);
  F.put('tos/t1/slots/s1', {date: new Ts(KST_MID(27)), status: 'open'});
  const o = await ci([ent({workDateMs: KST_MID(27), checkInMs: NOW + H})]);
  assert.ok(resultOf(o).includes('futureCheckInTime'), resultOf(o));
  assert.strictEqual(F.get('attendance/a1_20261127'), undefined);
});

test('B4 유지 음성 — 약속 시작 시각을 모르면 거절(unknownCommittedTime) · 근태 0', async () => {
  fixture({startTime: null});
  const o = await ci([ent({checkInMs: KST_MID(25) + 7 * H})]);
  assert.ok(resultOf(o).includes('unknownCommittedTime'), resultOf(o));
  assert.strictEqual(att(), undefined);
});

test('B5 유지 음성 — 다른 근로자 uid 로 기록 시도(ownerMismatch) · 근태 0', async () => {
  fixture();
  const o = await ci([ent({userId: 'other', checkInMs: KST_MID(25) + 7 * H})]);
  assert.ok(resultOf(o).includes('ownerMismatch'), resultOf(o));
  assert.strictEqual(att(), undefined);
});

test('B7 유지 음성 — 근무일 전날 저녁(22:00) 기록은 예전 경계로 거절(beforeCommittedWindow) · 근태 0', async () => {
  fixture();
  const o = await ci([ent({checkInMs: KST_MID(25) - 2 * H})]);
  assert.ok(resultOf(o).includes('beforeCommittedWindow'), resultOf(o));
  assert.strictEqual(att(), undefined);
});

test('B8 근무일 0시 직후(00:05) 기록 → 처리 · 자정 넘김 야간(00:20 시작) 전날 23:55 기록 → 처리', async () => {
  fixture();
  const o = await ci([ent({checkInMs: KST_MID(25) + 5 * 60000})]);
  if (OLD) { assert.strictEqual(att(), undefined, '재현: 이른 기록 거절'); return; }
  assert.ok(att(), resultOf(o));
  fixture({startTime: '00:20', endTime: '02:00'});
  const o2 = await ci([ent({checkInMs: KST_MID(25) - 5 * 60000})]);
  assert.ok(att(), resultOf(o2));
});

test('B6 유지 음성 — 이미 급여 계산된 근태는 이른 시각으로 덮지 않는다', async () => {
  fixture({}, {checkIn: new Ts(KST_MID(25) + 9 * H), checkOut: new Ts(KST_MID(25) + 18 * H), status: 'present',
    wageStatus: 'calculated', finalWage: 80000, wageDetail: {netWage: 80000, totalAmount: 80000}});
  await ci([ent({checkInMs: KST_MID(25) + 7 * H})]);
  const a = att();
  assert.strictEqual(a.wageStatus, 'calculated');
  assert.strictEqual(a.checkIn.toMillis(), KST_MID(25) + 9 * H);
});
