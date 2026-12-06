/**
 * [H-M7 · 판정302 §3 C05 · 12-05] 업무 재오픈 뒤 공고 자동 재개 — 서버 판정(srvServerEvaluatedAutoReopen).
 *   AR-01 사람이 닫은 공고(closedBy · isManualClosed) → 손대지 않음(MANUAL)
 *   AR-02 게시 만료(EXPIRED) · 다른 사유 CLOSED → 손대지 않음(NOT_AUTO_CLOSED)
 *   AR-03 열린 슬롯 없음 → 손대지 않음(NO_OPEN_SLOT)
 *   AR-04 배선 — {status: ACTIVE} 단독 요청만 이 판정으로 · 수동 재개(isManualClosed)와 분리 · expectedEditRevision 필수 검사보다 뒤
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
const F = createFakeFirestore({now: () => NOW});
const {exports: X} = loadIndexClosure(['srvServerEvaluatedAutoReopen'], F, {HttpsError});

async function run(id, to, slots) {
  F.put('tos/' + id, {businessId: 'B', type: 'flex', ...to});
  (slots || []).forEach((s, i) => F.put(`tos/${id}/slots/s${i}`, s));
  const r = await X.srvServerEvaluatedAutoReopen(F.db.collection('tos').doc(id), 'admin');
  return {r, to: F.get('tos/' + id)};
}
const OPEN = [{status: 'open'}];

test('AR-01 사람이 닫은 공고는 건드리지 않는다', async () => {
  let {r, to} = await run('t1', {status: 'CLOSED', closedBy: 'adm'}, OPEN);
  assert.strictEqual(r.reason, 'MANUAL'); assert.strictEqual(to.status, 'CLOSED');
  ({r, to} = await run('t1b', {status: 'CLOSED', isManualClosed: true}, OPEN));
  assert.strictEqual(r.reason, 'MANUAL'); assert.strictEqual(r.reopened, false);
});
test('AR-02 게시 만료·다른 사유 마감은 되살리지 않는다', async () => {
  let {r} = await run('t2', {status: 'EXPIRED'}, OPEN);
  assert.strictEqual(r.reason, 'NOT_AUTO_CLOSED');
  ({r} = await run('t2b', {status: 'CLOSED', closedReason: 'POSTING_EXPIRED'}, OPEN));
  assert.strictEqual(r.reason, 'NOT_AUTO_CLOSED');
  ({r} = await run('t2c', {status: 'DRAFT'}, OPEN));
  assert.strictEqual(r.reason, 'NOT_AUTO_CLOSED');
});
test('AR-03 열린 슬롯이 없으면 그대로', async () => {
  const {r, to} = await run('t3', {status: 'CLOSED', closedReason: 'ALL_SLOTS_EXPIRED'},
    [{status: 'closed'}, {status: 'open', isManualClosed: true}]);
  assert.strictEqual(r.reason, 'NO_OPEN_SLOT'); assert.strictEqual(to.status, 'CLOSED');
});
test('AR-04 배선', () => {
  const SRC = readServerSource();
  const i = SRC.indexOf('export const callableUpdateTO'); assert.ok(i >= 0);
  const fn = SRC.slice(i, SRC.indexOf('\nexport const ', i + 10));
  const rev = fn.indexOf('typeof expectedEditRevision !== "number"');
  const close = fn.indexOf('return await srvServerEvaluatedAutoClose(toRef)');
  const reopen = fn.indexOf('return await srvServerEvaluatedAutoReopen(toRef, callerUid)');
  assert.ok(rev > 0 && close > rev && reopen > close, '필수 revision 검사 → 자동 마감 → 자동 재개 순');
  assert.ok(/updates\["status"\] === "ACTIVE" && Object\.keys\(updates\)\.length === 1/.test(fn), '단독 ACTIVE 만');
  const body = SRC.slice(SRC.indexOf('async function srvServerEvaluatedAutoReopen('));
  const b = body.slice(0, body.indexOf('\n}\n'));
  for (const k of ['srvAssertBizOpenInTx(', 'authorizeBusinessInTx(', 'getEffectiveActivePostingCountTx(',
    'closedReason: admin.firestore.FieldValue.delete()', 'syncGroupMasterStatus(']) {
    assert.ok(b.includes(k), k);
  }
});
