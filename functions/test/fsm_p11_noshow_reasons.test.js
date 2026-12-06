'use strict';
/**
 * [12-06 FSM P11 · 판정 FSM_policy_bundle_decision_1 P11] 일괄 노쇼 확정·취소 — 건너뛴 이유(skippedReasons)를 추가 필드로 돌려준다.
 *   예전: 보호·이미 처리·오류가 이유 없이 skipped 로 접혀 앱이 추측했다(취소는 모두 '이체 완료 건').
 *   기존 skipped 의미 그대로 · 건너뛰는 조건 그대로(쓰기 0) · 이유만 추가. A index.ts 원문 폐포 실행 · 가짜 저장소.
 */
const {test} = require('node:test');
const assert = require('assert');
const {createFakeFirestore} = require('./consent_r4d_fakestore');
const {loadIndexClosure} = require('./auth_kakao_index_harness');

const RealDate = Date;
const NOW = RealDate.UTC(2026, 11, 1, 9, 0); // KST 2026-12-01 18:00
const KST = 9 * 3600000;
const MID = (m, d) => RealDate.UTC(2026, m - 1, d) - KST;
class FakeDate extends RealDate {
  constructor(...a) { if (a.length === 0) super(NOW); else super(...a); }
  static now() { return NOW; }
  static [Symbol.hasInstance](v) { return v instanceof RealDate; }
}
class HttpsError extends Error { constructor(code, message, details) { super(message); this.code = code; this.details = details; } }
const QCON = {}; for (const k of ['log', 'info', 'warn', 'error', 'debug']) QCON[k] = () => {};
const F = createFakeFirestore({now: () => NOW});
const {exports: X} = loadIndexClosure(['callableBatchSetNoShow', 'callableBatchCancelNoShow'], F, {HttpsError, console: QCON, Date: FakeDate});
const Ts = F.Ts;
const go = async (fn, data) => fn({data, auth: {uid: 'own1', token: {}}});
const P = 'AXnRcYAUw9EUze0VpOWu';
const A30 = `attendance/${P}_20261130`;
function base() {
  F.reset();
  F.put('users/own1', {role: 'BUSINESS_ADMIN', accountStatus: 'active', name: '사장', businessId: 'b1'});
  F.put('users/w1', {role: 'USER', accountStatus: 'active', name: '근로자'});
  F.put('businesses/b1', {name: '평택', ownerId: 'own1', adminIds: ['own1'], isApproved: true});
  F.put(`applications/${P}`, {uid: 'w1', businessId: 'b1', status: 'CONFIRMED', type: 'long_term', toId: 'tL',
    startTime: '17:00', endTime: '17:30', selectedWorkType: '분류', wage: 12000, wageType: 'hourly',
    workDays: ['월', '화', '수', '목', '금', '토', '일'], workDate: new Ts(MID(11, 1)),
    desiredStartDate: new Ts(MID(11, 1)), workEndDate: new Ts(MID(12, 31))});
}
const entry = (o = {}) => Object.assign({attendanceId: `${P}_20261130`, applicationId: P, workDateMs: MID(11, 30),
  userId: 'w1', businessName: '평택', workType: '분류'}, o);
const att = (o = {}) => Object.assign({applicationId: P, userId: 'w1', businessId: 'b1', workDate: new Ts(MID(11, 30)), checkIn: null}, o);

test('NR-1 이미 노쇼(급여 0 확정) 재처리 = already_no_show · 쓰기 0 · skipped 의미 그대로', async () => {
  base(); F.put(A30, att({status: 'NO_SHOW', wageStatus: 'confirmed', finalWage: 0}));
  const r = await go(X.callableBatchSetNoShow, {businessId: 'b1', entries: [entry()]});
  assert.strictEqual(r.processed, 0);
  assert.deepStrictEqual(r.skipped, [`${P}_20261130`]);
  assert.deepStrictEqual(r.skippedReasons, {[`${P}_20261130`]: 'already_no_show'});
});

test('NR-2 급여 확정된 정상 근태 = wage_locked (노쇼 아님)', async () => {
  base(); F.put(A30, att({status: 'present', wageStatus: 'confirmed'}));
  const r = await go(X.callableBatchSetNoShow, {businessId: 'b1', entries: [entry()]});
  assert.strictEqual(r.skippedReasons[`${P}_20261130`], 'wage_locked');
  assert.strictEqual(F.get(A30).status, 'present');
});

test('NR-3 출근 기록 있음 = checked_in', async () => {
  base(); F.put(A30, att({status: 'present', wageStatus: 'pending', checkIn: new Ts(MID(11, 30) + 17 * 3600000)}));
  const r = await go(X.callableBatchSetNoShow, {businessId: 'b1', entries: [entry()]});
  assert.strictEqual(r.skippedReasons[`${P}_20261130`], 'checked_in');
});

test('NR-4 미래 근무일 = before_judgeable · 다른 날 근태 id = not_eligible', async () => {
  base();
  const r = await go(X.callableBatchSetNoShow, {businessId: 'b1', entries: [entry({attendanceId: undefined, workDateMs: MID(12, 3)})]});
  assert.strictEqual(Object.values(r.skippedReasons)[0], 'before_judgeable');
  F.put(A30, att({status: 'scheduled', wageStatus: 'pending'}));
  const r2 = await go(X.callableBatchSetNoShow, {businessId: 'b1', entries: [entry({workDateMs: MID(12, 1)})]});
  assert.strictEqual(r2.skippedReasons[`${P}_20261130`], 'not_eligible');
  assert.strictEqual(F.get(A30).status, 'scheduled');
});

test('NR-5 양성 — 처리된 건은 이유 목록에 없다', async () => {
  base(); F.put(A30, att({status: 'scheduled', wageStatus: 'pending'}));
  const r = await go(X.callableBatchSetNoShow, {businessId: 'b1', entries: [entry()]});
  assert.strictEqual(r.processed, 1);
  assert.deepStrictEqual(r.skippedReasons, {});
});

test('NR-6 노쇼 취소 — not_found · not_no_show · wage_locked · 다른 사업장 = not_eligible', async () => {
  base();
  F.put('attendance/n2', att({status: 'present', wageStatus: 'pending'}));
  F.put('attendance/n3', att({status: 'NO_SHOW', wageStatus: 'transferred'}));
  F.put('attendance/n4', att({status: 'NO_SHOW', wageStatus: 'confirmed', businessId: 'b9'}));
  const r = await go(X.callableBatchCancelNoShow, {businessId: 'b1', attendanceIds: ['n1', 'n2', 'n3', 'n4']});
  assert.strictEqual(r.processed, 0);
  assert.deepStrictEqual(r.skippedReasons, {n1: 'not_found', n2: 'not_no_show', n3: 'wage_locked', n4: 'not_eligible'});
  assert.deepStrictEqual([...r.skipped].sort(), ['n1', 'n2', 'n3', 'n4']);
});
