/**
 * [P2-귀책 · 12-05] 자동 노쇼 writer 동작 시험 — 원문 srvAutoNoShowJudge 를 가짜 저장소로 실행(재구현 0).
 *   NJ-01 계약 미발송 단기 근무 → NO_SHOW_REVIEW(cause CONTRACT_MISSING · 급여 필드 0)
 *   NJ-02 계약 완료 · 좌표 있음 → 기존 NO_SHOW(0원 · confirmed)
 *   NJ-03 manual 사업장 → MANUAL_UNRECORDED
 *   NJ-04 사업장 문서 없음 → BIZ_CLOSED(무한 보류 0)
 */
'use strict';
const test = require('node:test');
const assert = require('assert');
const {createFakeFirestore} = require('./consent_r4d_fakestore');
const {loadIndexClosure} = require('./auth_kakao_index_harness');

class HttpsError extends Error {
  constructor(code, message, details) { super(message); this.code = code; this.details = details; }
}
const NOW = Date.UTC(2026, 11, 5, 0); // KST 12-05 09:00
const RealDate = Date;
class FakeDate extends RealDate {
  constructor(...a) { if (a.length === 0) super(NOW); else super(...a); }
  static now() { return NOW; }
}
const F = createFakeFirestore({now: () => NOW});
const {exports: X} = loadIndexClosure(['srvAutoNoShowJudge'], F, {HttpsError, Date: FakeDate});
const Ts = F.Ts;
const DAY_START = Date.UTC(2026, 11, 4) - 9 * 3600e3; // KST 12-04 00:00
const day = {startUTC: new RealDate(DAY_START), dateStr: '20261204', yearMonth: '2026-12', workDateTs: new Ts(DAY_START)};

function seed(id, {biz, contract}) {
  F.put('applications/' + id, {uid: 'w-' + id, businessId: 'b-' + id, businessName: 'B', type: 'short', status: 'CONFIRMED',
    workDate: new Ts(DAY_START), startTime: '09:00', endTime: '18:00', selectedWorkType: 'x'});
  if (biz) F.put('businesses/b-' + id, biz);
  if (contract) F.put('employment_contracts/c-' + id, {applicationId: id, workerId: 'w-' + id, businessId: 'b-' + id, ...contract});
}
async function run(id) {
  const stats = {};
  const r = await X.srvAutoNoShowJudge(F.db.collection('applications').doc(id), day, 'short', new Ts(NOW), stats);
  return {r, att: F.get('attendance/' + id + '_20261204')};
}
const GPS = {attendanceType: 'gps', latitude: 37.5, longitude: 127};
const DONE = {status: 'completed', employerSignedAt: new Ts(DAY_START - 86400e3), workerSignedAt: new Ts(DAY_START - 86400e3)};

test('NJ-01 계약 미발송 → NO_SHOW_REVIEW · 급여 필드 0', async () => {
  seed('a1', {biz: GPS});
  const {r, att} = await run('a1');
  assert.strictEqual(r, 'REVIEW_CREATED');
  assert.strictEqual(att.status, 'NO_SHOW_REVIEW');
  assert.strictEqual(att.noShowReviewCause, 'CONTRACT_MISSING');
  assert.ok(!('wageStatus' in att) && !('finalWage' in att));
});
test('NJ-02 계약 완료 · 좌표 → 기존 NO_SHOW', async () => {
  seed('a2', {biz: GPS, contract: DONE});
  const {r, att} = await run('a2');
  assert.strictEqual(r, 'CREATED');
  assert.strictEqual(att.status, 'NO_SHOW');
  assert.strictEqual(att.finalWage, 0);
  assert.strictEqual(att.wageStatus, 'confirmed');
});
test('NJ-03 manual 사업장 → MANUAL_UNRECORDED', async () => {
  seed('a3', {biz: {attendanceType: 'manual'}, contract: DONE});
  const {att} = await run('a3');
  assert.strictEqual(att.noShowReviewCause, 'MANUAL_UNRECORDED');
});
test('NJ-04 사업장 없음 → BIZ_CLOSED', async () => {
  seed('a4', {contract: DONE});
  const {att} = await run('a4');
  assert.strictEqual(att.noShowReviewCause, 'BIZ_CLOSED');
});
