/**
 * [12-05 일용 8일 규칙] 첫 달 규칙 · 하루 상한 · 이월 — 명세 records/reports/WAGE_D8_carry_spec_2026-12-05.md §2 숫자 그대로.
 *   실행:  npm --prefix functions run build:tsc && node --test test/deduction_carry_pure.test.js
 *   원문(lib/wage/deduction_carry.js · lib/wage/wage_calculate.js 의 요율 표)을 그대로 돌린다. 네트워크·Firestore 0.
 */
'use strict';
const assert = require('assert');
const path = require('path');
const {test} = require('node:test');

const C = require(path.join(__dirname, '..', 'lib', 'wage', 'deduction_carry.js'));
const W = require(path.join(__dirname, '..', 'lib', 'wage', 'wage_calculate.js'));
const R = W.SRV_INSURANCE_RATES_BY_YEAR[2026];

// 2026 고시값(4insure 모의계산 · 쿠팡 안내와 같은 값)
test('DC-00 2026 요율 = 국민연금 4.75 · 건강 3.595 · 장기요양 13.14 · 고용 0.9', () => {
  assert.deepStrictEqual(
    [R.nationalPensionRate, R.healthInsuranceRate, R.ltcInsuranceRate, R.employmentInsuranceRate],
    [4.75, 3.595, 13.14, 0.9]);
});

test('DC-01 첫 달 규칙 — 전월 입사자 또는 당월 1일 입사자만 적용', () => {
  assert.strictEqual(C.srvFourInsuranceAppliesThisMonth(true, false), true);   // 전월 입사자
  assert.strictEqual(C.srvFourInsuranceAppliesThisMonth(false, true), true);   // 3/1 시작
  assert.strictEqual(C.srvFourInsuranceAppliesThisMonth(false, false), false); // 3/10 시작 → 3월 미적용
});

test('DC-02 상한 안쪽이면 그대로 — 9일째 일급 10만 · 공제 9,717', () => {
  const r = C.srvApplyCarryAndCap(100000, 9717, 0, 60000);
  assert.deepStrictEqual(r, {collected: 9717, carriedIn: 0, deferred: 0, net: 90283});
});

test('DC-03 8일째 일급 10만 · 소급 포함 71,439 → 상한 60,000 · 11,439 이월', () => {
  const r = C.srvApplyCarryAndCap(100000, 71439, 0, 60000);
  assert.deepStrictEqual(r, {collected: 60000, carriedIn: 0, deferred: 11439, net: 40000});
  const next = C.srvApplyCarryAndCap(100000, 9717, r.deferred, 60000);
  assert.deepStrictEqual(next, {collected: 21156, carriedIn: 11439, deferred: 0, net: 78844});
});

test('DC-04 8일째 4시간(41,280) · 65,734 → 일급 한도 41,280 · 24,454 이월 → 9일째 34,171', () => {
  const r = C.srvApplyCarryAndCap(41280, 65734, 0, 60000);
  assert.deepStrictEqual(r, {collected: 41280, carriedIn: 0, deferred: 24454, net: 0});
  const next = C.srvApplyCarryAndCap(100000, 9717, r.deferred, 60000);
  assert.deepStrictEqual(next, {collected: 34171, carriedIn: 24454, deferred: 0, net: 65829});
});

test('DC-05 음수 이월(앞서 더 뗀 금액)은 돌려준다', () => {
  const r = C.srvApplyCarryAndCap(100000, 900, -5000, 60000);
  assert.deepStrictEqual(r, {collected: -4100, carriedIn: -5000, deferred: 0, net: 104100});
});

test('DC-06 하루 상한 설정값 — 양의 정수만 · 아니면 60,000', () => {
  assert.strictEqual(C.srvDailyDeductionCap({}), 60000);
  assert.strictEqual(C.srvDailyDeductionCap({dailyDeductionCap: 50000}), 50000);
  assert.strictEqual(C.srvDailyDeductionCap({dailyDeductionCap: '50000'}), 60000);
  assert.strictEqual(C.srvDailyDeductionCap({dailyDeductionCap: -1}), 60000);
});

test('DC-07 연도 기준값 — 없는 연도는 대체하지 않는다(null)', () => {
  assert.strictEqual(W.srvRatesFromCfg(2031, {}), null);
  assert.ok(W.srvRatesFromCfg(2026, {}));
  // 설정의 깨진 값은 그 연도 내장 값으로 채운다 · 내장도 없으면 null
  assert.strictEqual(W.srvRatesFromCfg(2026, {insuranceRates: {2026: {nationalPensionRate: 'x'}}}).nationalPensionRate, 4.75);
  assert.strictEqual(W.srvRatesFromCfg(2031, {insuranceRates: {2031: {nationalPensionRate: 5}}}), null);
});

test('DC-08 정정 기대 공제 — 세전 그대로면 저장값 · 9일째(연금 있음)는 4대보험+소득세', () => {
  const stored = {taxDeductionType: 'daily_auto_8', totalAmount: 100000, nationalPensionDeduction: 4750,
    healthInsuranceDeduction: 3595, ltcInsuranceDeduction: 472, employmentInsuranceDeduction: 900, incomeTaxDeduction: 0};
  const same = W.srvExpectedAdjustmentDeductions(stored, 100000, R);
  assert.strictEqual(same.nationalPensionDeduction, 4750);
  const up = W.srvExpectedAdjustmentDeductions(stored, 200000, R);
  assert.deepStrictEqual([up.nationalPensionDeduction, up.healthInsuranceDeduction, up.ltcInsuranceDeduction,
    up.employmentInsuranceDeduction, up.incomeTaxDeduction], [9500, 7190, 945, 1800, 1350 + 135]);
});
