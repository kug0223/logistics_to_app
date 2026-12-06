'use strict';
const {test} = require('node:test');
const assert = require('assert');
const {createFakeFirestore} = require('./consent_r4d_fakestore');
const {loadIndexClosure} = require('./auth_kakao_index_harness');
// [12-06 Codex 최종 감사 F2] 급여 정정 저장 계약 — 이월 메타·정상 0원·초과근무 설명.
//   WCC-1 같은 금액 정정에도 이월 메타 4필드(carriedIn/deferred/firstMonthExempt/dailyCap)가 저장본 그대로 남는다
//   WCC-2 이월로 실수령 0원인 급여 — 정정해도 finalWage 0(예전: 이월을 뺀 옛 폴백식으로 양수 저장)
//   WCC-3 앱이 보낸 이월 값은 무시하고 저장본 값을 쓴다
//   WCC-4 초과근무 설명: 근무·예정 분이 같으면 저장본 유지 · 바뀌면 삭제
//   CARRY_EXPECT_OLD=1 이면 교정 전 원문에서 결함을 재현한다.
const OLD = process.env.CARRY_EXPECT_OLD === '1';
const RealDate = Date;
const NOW = RealDate.UTC(2026, 10, 27, 3, 0);
const DAY = 86400000;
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
const {exports: X} = loadIndexClosure(['callableUpdateWageDetail'],
  F, {HttpsError, console: QCON, Date: FakeDate});
const Ts = F.Ts;
const go = async (fn, data, uid = 'own1') => {
  try { return {ok: true, r: await fn({data, auth: {uid, token: {}}})}; } catch (e) { return {ok: false, e}; }
};
const code = (o) => o.e && ((o.e.details && o.e.details.code) || o.e.code);

function base() {
  F.reset(); F.hooks.afterGet = null; F.hooks.beforeCommit = null;
  F.put('users/own1', {role: 'BUSINESS_ADMIN', accountStatus: 'active', name: '사장', businessId: 'b1'});
  F.put('businesses/b1', {name: '평택', ownerId: 'own1', adminIds: ['own1'], isApproved: true});
}


const items = {wageType: 'hourly', baseWage: 12500, overtimeAmount: 0, nightAmount: 0, additionalAmount: 0,
  deductionAmount: 0, weeklyHolidayAmount: 0, taxDeductionType: 'freelancer_3_3', employmentInsuranceDeduction: 0,
  nationalPensionDeduction: 0, healthInsuranceDeduction: 0, ltcInsuranceDeduction: 0, retroactiveDeduction: 0,
  workMinutes: 480, scheduledMinutes: 540, scheduledBreakMinutes: 60, breakMinutes: 60};
function put(stored) {
  base();
  F.put('attendance/w1', {userId: 'w1', businessId: 'b1', wageStatus: 'calculated', workDate: new Ts(NOW - 5 * DAY),
    finalWage: stored.netWage, wageDetail: Object.assign({}, items, stored)});
}
const upd = (map) => go(X.callableUpdateWageDetail, {attendanceId: 'w1', wageDetailMap: Object.assign({}, items, map)});
const w1 = () => F.get('attendance/w1');
const CARRY = {deferredDeduction: 1000, carriedInDeduction: 0, firstMonthExempt: true, dailyDeductionCap: 60000};

test('WCC-1 같은 금액 정정 — 이월 메타 4필드 보존', async () => {
  put(Object.assign({baseAmount: 100000, totalAmount: 100000, incomeTaxDeduction: 3300, netWage: 97700}, CARRY));
  const o = await upd(Object.assign({baseAmount: 100000, totalAmount: 100000, incomeTaxDeduction: 3300, netWage: 97700, memo: '메모만'}, CARRY)); // 앱 toMap 처럼 이월 값을 돌려보낸다
  assert.ok(o.ok, o.e && o.e.message);
  const wd = w1().wageDetail;
  if (OLD) { assert.strictEqual(wd.deferredDeduction, undefined, '음성 대조: 이전 원문은 이월 메타를 지운다'); return; }
  for (const [k, v] of Object.entries(CARRY)) assert.strictEqual(wd[k], v, k);
  assert.strictEqual(wd.memo, '메모만');
  assert.strictEqual(w1().finalWage, 97700);
});

test('WCC-2 이월로 실수령 0원 — 정정 뒤에도 finalWage 0', async () => {
  put({baseAmount: 40000, totalAmount: 40000, incomeTaxDeduction: 1320, netWage: 0, carriedInDeduction: 38680, deferredDeduction: 0});
  const o = await upd({baseAmount: 40000, totalAmount: 40000, incomeTaxDeduction: 1320, netWage: 0, carriedInDeduction: 38680, memo: 'x'});
  assert.ok(o.ok, o.e && o.e.message);
  if (OLD) { assert.strictEqual(w1().finalWage, 38680, '음성 대조: 이전 원문은 0원을 양수로 바꾼다'); return; }
  assert.strictEqual(w1().finalWage, 0);
  assert.strictEqual(w1().wageDetail.carriedInDeduction, 38680);
});

test('WCC-3 앱이 보낸 이월 값은 쓰지 않는다', async () => {
  put(Object.assign({baseAmount: 100000, totalAmount: 100000, incomeTaxDeduction: 3300, netWage: 97700}, CARRY));
  const o = await upd({baseAmount: 100000, totalAmount: 100000, incomeTaxDeduction: 3300, netWage: 97700,
    deferredDeduction: 1000, firstMonthExempt: false, dailyDeductionCap: 1});
  assert.ok(o.ok, o.e && o.e.message);
  if (OLD) return;
  assert.strictEqual(w1().wageDetail.deferredDeduction, 1000);
  assert.strictEqual(w1().wageDetail.firstMonthExempt, true);
  assert.strictEqual(w1().wageDetail.dailyDeductionCap, 60000);
});

test('WCC-4 초과근무 설명 — 같은 분이면 저장본 유지 · 바뀌면 삭제', async () => {
  const st = {baseAmount: 100000, totalAmount: 100000, incomeTaxDeduction: 3300, netWage: 96700, contractExcessMinutes: 30, premiumOvertimeMinutes: 10};
  put(st);
  let o = await upd({baseAmount: 100000, totalAmount: 100000, incomeTaxDeduction: 3300, netWage: 96700, contractExcessMinutes: 999});
  assert.ok(o.ok, o.e && o.e.message);
  if (OLD) { assert.strictEqual(w1().wageDetail.contractExcessMinutes, undefined, '음성 대조: 이전 원문은 설명을 지운다'); return; }
  assert.strictEqual(w1().wageDetail.contractExcessMinutes, 30);
  assert.strictEqual(w1().wageDetail.premiumOvertimeMinutes, 10);
  put(st);
  o = await upd({baseAmount: 100000, totalAmount: 100000, incomeTaxDeduction: 3300, netWage: 96700, workMinutes: 420, contractExcessMinutes: 0});
  assert.ok(o.ok, o.e && o.e.message);
  assert.ok(!('contractExcessMinutes' in w1().wageDetail));
  assert.ok(!('premiumOvertimeMinutes' in w1().wageDetail));
});
