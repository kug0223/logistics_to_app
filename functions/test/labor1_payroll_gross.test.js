'use strict';
/**
 * [LABOR1 · 대표 12-08 '총인건비는 세전 세후 둘 다'] payroll_summaries 세전 합 writer.
 *   세전 = wageDetail.totalAmount(숫자로 있을 때만) · 모름(옛 finalWage-only)은 grossMissingCount 로 센다(0 으로 숨기지 않음).
 *   기존 필드(totalPayout·confirmedCount·notTransferredCount·workerCount·workDays)는 그대로.
 *   L1 트리거 — 섞인 상태(세전 있음 + 모름 + 노쇼 0원 제외) · root·근무자 행
 *   L2 트리거 — 세전 0원은 알려진 0(모름 아님)
 *   L3 트리거 — 취소로 지급 대상 0 → root 세전 0 · 모름 0
 *   L4 재계산 callable — 같은 식 · userId 없는 행은 root 에서도 빠진다(totalPayout 과 같은 모집단)
 */
const {test} = require('node:test');
const assert = require('assert');
const {createFakeFirestore} = require('./consent_r4d_fakestore');
const {loadIndexClosure} = require('./auth_kakao_index_harness');

const RealDate = Date;
const NOW = RealDate.UTC(2026, 10, 27, 3, 0);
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
const {exports: X} = loadIndexClosure(['onAttendanceWageChanged', 'callableRepairPayrollSummaries'], F,
  {HttpsError, console: QCON, Date: FakeDate});
const Ts = F.Ts;
const NOV = new Ts(NOW - 2 * 86400000);
const att = (o) => Object.assign({businessId: 'b1', userId: 'w1', workDate: NOV, yearMonth: '2026-11', status: 'present',
  wageStatus: 'confirmed', finalWage: 90000, wageDetail: {totalAmount: 100000}}, o);
const ev = (id, b, a, aid) => ({id, params: {attendanceId: aid}, data: {before: {data: () => b}, after: {data: () => a}}});
const root = () => F.get('payroll_summaries/b1_2026-11');
const worker = (u) => F.get(`payroll_summaries/b1_2026-11/workers/${u}`);
const pick = (r, ks) => r && Object.fromEntries(ks.map((k) => [k, r[k]]));
function base() {
  F.reset();
  F.put('users/w1', {name: '근로자'}); F.put('users/w2', {name: '근로자2'});
  F.put('businesses/b1', {name: 'b1', ownerId: 'own', adminIds: ['own']});
  F.put('users/own', {role: 'BUSINESS_ADMIN', accountStatus: 'active'});
}
function seedMixed() {
  F.put('attendance/a1', att({}));                                             // 세전 100,000 · 실수령 90,000
  F.put('attendance/a2', att({wageStatus: 'transferred', finalWage: 45000, wageDetail: {totalAmount: 50000}}));
  F.put('attendance/a3', att({userId: 'w2', finalWage: 30000, wageDetail: undefined})); // 옛 기록 — 세전 모름
  F.put('attendance/a4', att({userId: 'w2', status: 'NO_SHOW', finalWage: 0, wageDetail: undefined})); // 노쇼 0원 — 제외
  F.put('attendance/a5', att({wageStatus: 'calculated', finalWage: 70000, wageDetail: {totalAmount: 80000}})); // 마감 전 — 제외
}

test('L1 트리거 — 세전 합(알려진 것만) + 모름 건수 · 기존 필드 그대로', async () => {
  base(); seedMixed();
  await X.onAttendanceWageChanged(ev('e1', att({wageStatus: 'calculated'}), att({}), 'a1'));
  assert.deepStrictEqual(pick(root(), ['totalPayout', 'confirmedCount', 'notTransferredCount', 'workerCount', 'totalGross', 'grossMissingCount']),
    {totalPayout: 165000, confirmedCount: 3, notTransferredCount: 2, workerCount: 2, totalGross: 150000, grossMissingCount: 1});
  assert.deepStrictEqual(pick(worker('w1'), ['totalPayout', 'workDays', 'totalGross', 'grossMissingCount']),
    {totalPayout: 135000, workDays: 2, totalGross: 150000, grossMissingCount: 0});
  // w2 는 이번 사건의 근무자가 아니라 행을 쓰지 않는다(기존 계약) — 그 사람 사건에서 쓴다.
  await X.onAttendanceWageChanged(ev('e2', att({userId: 'w2', wageStatus: 'calculated', wageDetail: undefined}),
    att({userId: 'w2', finalWage: 30000, wageDetail: undefined}), 'a3'));
  assert.deepStrictEqual(pick(worker('w2'), ['totalPayout', 'workDays', 'totalGross', 'grossMissingCount']),
    {totalPayout: 30000, workDays: 1, totalGross: 0, grossMissingCount: 1});
});

test('L2 트리거 — 세전 0원은 알려진 0(모름 아님)', async () => {
  base();
  F.put('attendance/a1', att({finalWage: 0, wageDetail: {totalAmount: 0}}));
  await X.onAttendanceWageChanged(ev('e1', att({wageStatus: 'calculated'}), att({finalWage: 0, wageDetail: {totalAmount: 0}}), 'a1'));
  assert.deepStrictEqual(pick(root(), ['totalPayout', 'confirmedCount', 'totalGross', 'grossMissingCount']),
    {totalPayout: 0, confirmedCount: 1, totalGross: 0, grossMissingCount: 0});
  // 문자열 등 숫자가 아닌 totalAmount 는 모름
  F.put('attendance/a1', att({wageDetail: {totalAmount: '100000'}}));
  await X.onAttendanceWageChanged(ev('e2', att({wageStatus: 'calculated'}), att({}), 'a1'));
  assert.deepStrictEqual(pick(root(), ['totalGross', 'grossMissingCount']), {totalGross: 0, grossMissingCount: 1});
});

test('L3 트리거 — 취소로 지급 대상 0 → 세전 0 · 모름 0 · 근무자 행 삭제', async () => {
  base();
  F.put('attendance/a1', att({}));
  await X.onAttendanceWageChanged(ev('e1', att({wageStatus: 'calculated'}), att({}), 'a1'));
  assert.strictEqual(root().totalGross, 100000);
  F.put('attendance/a1', att({wageStatus: 'calculated'}));
  await X.onAttendanceWageChanged(ev('e2', att({}), att({wageStatus: 'calculated'}), 'a1'));
  assert.deepStrictEqual(pick(root(), ['totalPayout', 'confirmedCount', 'totalGross', 'grossMissingCount']),
    {totalPayout: 0, confirmedCount: 0, totalGross: 0, grossMissingCount: 0});
  assert.strictEqual(worker('w1'), undefined);
});

test('L4 재계산 callable — 트리거와 같은 세전 식 · root 와 근무자 행', async () => {
  base(); seedMixed();
  F.put('attendance/a6', att({userId: undefined, finalWage: 10000, wageDetail: {totalAmount: 11000}})); // userId 없음 — 둘 다 빠짐
  const r = await X.callableRepairPayrollSummaries({data: {businessId: 'b1', yearMonth: '2026-11'}, auth: {uid: 'own', token: {}}});
  assert.deepStrictEqual(r, {totalPayout: 165000, confirmedCount: 4, workerCount: 2}, '응답 모양 그대로');
  assert.deepStrictEqual(pick(root(), ['totalPayout', 'totalGross', 'grossMissingCount']),
    {totalPayout: 165000, totalGross: 150000, grossMissingCount: 1});
  assert.deepStrictEqual(pick(worker('w1'), ['totalPayout', 'workDays', 'totalGross', 'grossMissingCount']),
    {totalPayout: 135000, workDays: 2, totalGross: 150000, grossMissingCount: 0});
  assert.deepStrictEqual(pick(worker('w2'), ['totalPayout', 'workDays', 'totalGross', 'grossMissingCount']),
    {totalPayout: 30000, workDays: 1, totalGross: 0, grossMissingCount: 1});
});
