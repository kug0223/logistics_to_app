/**
 * [H-M1 · 판정302 §3 · 12-05] 탈퇴 판정의 '미지급 급여'는 지급 대상만 센다 — 근로자·관리자 · preview·Final 한 술어.
 *
 *   노쇼·결근 0원(status NO_SHOW/absent · finalWage 0 · confirmed)은 이체 writer 가 notPayable 로 거절한다.
 *   관리자 판정이 count() 로 그 건을 세어 단독 관리자 탈퇴가 영구히 막혔다.
 *
 *   UP-01 공통 함수: 0원 노쇼·결근 제외 · 정상 근무 0원/금액 있음 포함 · calculated 포함
 *   UP-02 Final(srvCountOrphanMoneyObligations): 단독 관리자 + 0원 노쇼만 → 차단 0 · 지급 대상 1 → 차단 1
 *   UP-03 근로자 판정도 같은 결과(0원 노쇼 제외 · 과거 미계산 실근무는 계속 셈)
 *   UP-04 배선: 관리자 preview·Final·근로자 모두 공통 함수 · 급여 count() 사본 0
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
const NOW = Date.UTC(2026, 11, 5, 3);
const RealDate = Date;
class FakeDate extends RealDate {
  constructor(...a) { if (a.length === 0) super(NOW); else super(...a); }
  static now() { return NOW; }
}
const F = createFakeFirestore({now: () => NOW});
const {exports: X} = loadIndexClosure(
  ['srvCountPayableUnpaidWages', 'srvCountOrphanMoneyObligations', 'srvCountWorkerUnpaidPayableWages'],
  F, {HttpsError, Date: FakeDate});
const PAST = new F.Ts(NOW - 3 * 86400e3);

function att(id, o) {
  F.put('attendance/' + id, {workDate: PAST, ...o});
}
function soloBiz(id, admin) {
  F.put('businesses/' + id, {adminIds: [admin], ownerId: admin});
  F.put('users/' + admin, {accountStatus: 'active'});
}

test('UP-01 공통 함수 — 0원 노쇼·결근 제외 · 지급 대상 포함', async () => {
  att('u1a', {businessId: 'B1', userId: 'w1', status: 'NO_SHOW', finalWage: 0, wageStatus: 'confirmed'});
  att('u1b', {businessId: 'B1', userId: 'w1', status: 'absent', finalWage: 0, wageStatus: 'confirmed'});
  assert.strictEqual(await X.srvCountPayableUnpaidWages('businessId', 'B1'), 0);
  att('u1c', {businessId: 'B1', userId: 'w1', status: 'checked_out', finalWage: 0, wageStatus: 'confirmed', checkIn: PAST});
  att('u1d', {businessId: 'B1', userId: 'w1', status: 'checked_out', finalWage: 80000, wageStatus: 'calculated', checkIn: PAST});
  assert.strictEqual(await X.srvCountPayableUnpaidWages('businessId', 'B1'), 2, '정상 근무 0원 · calculated 는 센다');
  assert.strictEqual(await X.srvCountPayableUnpaidWages('userId', 'w1'), 2);
  // 이체 완료는 세지 않는다
  att('u1e', {businessId: 'B1', userId: 'w1', status: 'checked_out', finalWage: 50000, wageStatus: 'transferred', checkIn: PAST});
  assert.strictEqual(await X.srvCountPayableUnpaidWages('businessId', 'B1'), 2);
});

test('UP-02 Final — 단독 관리자 + 0원 노쇼만 → 막지 않음 · 지급 대상 생기면 막음', async () => {
  soloBiz('B2', 'adm2');
  att('u2a', {businessId: 'B2', userId: 'w2', status: 'NO_SHOW', finalWage: 0, wageStatus: 'confirmed'});
  let r = await X.srvCountOrphanMoneyObligations('adm2');
  assert.strictEqual(r.orphanUnpaidWages, 0);
  assert.strictEqual(r.orphanBusinesses, 0, '0원 노쇼 하나로 사업장이 주인 잃은 돈으로 잡히지 않는다');
  att('u2b', {businessId: 'B2', userId: 'w2', status: 'checked_out', finalWage: 70000, wageStatus: 'confirmed', checkIn: PAST});
  r = await X.srvCountOrphanMoneyObligations('adm2');
  assert.strictEqual(r.orphanUnpaidWages, 1);
  assert.strictEqual(r.orphanBusinesses, 1);
});

test('UP-03 근로자 판정 — 0원 노쇼 제외 · 과거 미계산 실근무는 셈', async () => {
  att('u3a', {businessId: 'B3', userId: 'w3', status: 'NO_SHOW', finalWage: 0, wageStatus: 'confirmed'});
  assert.strictEqual(await X.srvCountWorkerUnpaidPayableWages('w3'), 0);
  att('u3b', {businessId: 'B3', userId: 'w3', status: 'checked_out', wageStatus: 'pending', checkIn: PAST});
  assert.strictEqual(await X.srvCountWorkerUnpaidPayableWages('w3'), 1);
});

test('UP-04 배선 — preview·Final·근로자가 공통 함수 · 급여 count() 사본 0', () => {
  const SRC = readServerSource();
  const fnBody = (sig) => {
    const i = SRC.indexOf(sig); assert.ok(i >= 0, sig);
    const j = SRC.indexOf('\n}\n', i); return SRC.slice(i, j);
  };
  const orphan = fnBody('async function srvCountOrphanMoneyObligations(');
  assert.ok(orphan.includes('srvCountPayableUnpaidWages("businessId", biz.id)'));
  assert.ok(!/wageStatus", "==", "(calculated|confirmed)"\)\s*\.count\(\)/.test(orphan), 'Final 급여 count() 사본');
  const worker = fnBody('async function srvCountWorkerUnpaidPayableWages(');
  assert.ok(worker.includes('srvCountPayableUnpaidWages("userId", uid)'));
  const i = SRC.indexOf('export const callableGetWithdrawBlockers');
  const preview = SRC.slice(i, SRC.indexOf('\nexport const ', i + 10));
  assert.ok(preview.includes('srvCountPayableUnpaidWages("businessId", b)'), '관리자 preview 공통 함수');
  assert.ok(!/\.where\("wageStatus", "==", ws\)\s*\.count\(\)/.test(preview), 'preview 급여 count() 사본');
});
