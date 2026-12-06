'use strict';
const {test} = require('node:test');
const assert = require('assert');
const {createFakeFirestore} = require('./consent_r4d_fakestore');
const {loadIndexClosure} = require('./auth_kakao_index_harness');
// [12-06 감사8 F2·F3] 급여 마감 · 마감 취소 일괄 결과 — 화면이 건별 사유와 멱등 성공을 구분할 수 있게.
//   WC-1 마감: 이미 마감(재시도) = alreadyClosed(건너뜀 아님) · 다른 사업장·없음 = skippedReasons 에 사유
//   WC-2 마감 취소: 이미 취소(재시도) = alreadyReopened · 이체 완료·정산 잠금·다른 사업장·없음 = 사유별
//   WC_EXPECT_OLD=1 이면 교정 전 원문에서 결함(사유·멱등 구분 없음)을 재현한다.
const OLD = process.env.WC_EXPECT_OLD === '1';
const RealDate = Date;
const NOW = RealDate.UTC(2026, 11, 6, 3, 0);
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
const {exports: X} = loadIndexClosure(['callableConfirmFinalWage', 'callableCancelFinalConfirmation'],
  F, {HttpsError, console: QCON, Date: FakeDate});
const Ts = F.Ts;
const ACCT = {wageAccountSnapshotVersion: 1, wageAccountBankName: '국민', wageAccountNumberEncrypted: 'enc', wageAccountHolder: '근로자',
  wageAccountSnapshotAt: new Ts(NOW - 5 * DAY), wageAccountSourceBankAccountVersion: 1, wageAccountSourceBankbookDocumentVersion: 1};
function base() {
  F.reset(); F.hooks.afterGet = null; F.hooks.beforeCommit = null;
  F.put('users/own1', {role: 'BUSINESS_ADMIN', accountStatus: 'active', name: '사장'});
  F.put('businesses/b1', {name: '평택', ownerId: 'own1', adminIds: ['own1']});
  F.put('businesses/b2', {name: '안성', ownerId: 'own2', adminIds: ['own2']});
  F.put('users/w1', {role: 'USER', accountStatus: 'active', name: '근로자', bankAccountVersion: 1, bankbookDocumentVersion: 1});
  F.put('applications/a1', {uid: 'w1', businessId: 'b1', toId: 't1', slotId: 's1', wdId: 'wd1', status: 'CONFIRMED'});
}
const att = (id, o = {}) => F.put(`attendance/${id}`, Object.assign({userId: 'w1', businessId: 'b1', applicationId: 'a1',
  wageStatus: 'confirmed', finalWage: 100000, wageDetail: {netWage: 90000}, workDate: new Ts(NOW - 7 * DAY), status: 'completed'}, ACCT, o));
const call = (fn, ids) => fn({data: {businessId: 'b1', attendanceIds: ids}, auth: {uid: 'own1', token: {}}});

test('WC-1 마감 — 이미 마감은 멱등 성공 · 나머지는 사유', async () => {
  base();
  att('f1'); // 이미 마감(시간 초과 뒤 재시도 꼴)
  att('f2', {businessId: 'b2'});
  const r = await call(X.callableConfirmFinalWage, ['f1', 'f2', 'fX']);
  if (OLD) {
    assert.strictEqual(r.skippedReasons, undefined, '음성 대조: 이전 원문은 사유 없음');
    assert.ok(r.skipped.includes('f1'), '음성 대조: 이전 원문은 이미 마감을 실패로 셈');
    return;
  }
  assert.deepStrictEqual(r.alreadyClosed, ['f1']);
  assert.ok(!r.skipped.includes('f1'));
  assert.strictEqual(r.skippedReasons.f2, 'otherBusiness');
  assert.strictEqual(r.skippedReasons.fX, 'notFound');
  assert.strictEqual(r.processed, 0);
  assert.strictEqual(F.get('attendance/f1').wageStatus, 'confirmed');
});

test('WC-2 마감 취소 — 이미 취소는 멱등 성공 · 이체·잠금·다른 사업장·없음은 사유', async () => {
  base();
  att('c1');
  att('c2', {wageStatus: 'calculated'});
  att('c3', {wageStatus: 'transferred'});
  att('c4', {businessId: 'b2'});
  att('c5', {activeInterimSettlementId: 'isr1'});
  const r = await call(X.callableCancelFinalConfirmation, ['c1', 'c2', 'c3', 'c4', 'c5', 'cX']);
  if (OLD) {
    assert.strictEqual(r.skippedReasons, undefined, '음성 대조');
    assert.ok(r.skipped.includes('c2'), '음성 대조: 이전 원문은 이미 취소를 실패로 셈');
    return;
  }
  assert.strictEqual(r.processed, 1);
  assert.strictEqual(F.get('attendance/c1').wageStatus, 'calculated');
  assert.deepStrictEqual(r.alreadyReopened, ['c2']);
  assert.deepStrictEqual(r.skippedReasons, {c3: 'transferred', c4: 'otherBusiness', c5: 'settlementLocked', cX: 'notFound'});
  assert.deepStrictEqual([...r.skipped].sort(), ['c3', 'c4', 'c5', 'cX']);
});
