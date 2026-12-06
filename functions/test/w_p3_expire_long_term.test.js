/**
 * [W-P3 · 판정302 §3 · 12-05] '내 지원' 열람 만료 정리(callableExpireApplications)는 장기 대기 지원을 지우지 않는다.
 *
 *   장기 지원서의 workDate = 기간 시작일. 시작일이 지난 진행 중 장기 공고의 대기 지원이
 *   근로자가 '내 지원'을 열 때마다 AUTO_CANCELED(AUTO_EXPIRED) 로 사라졌다.
 *   장기 대기의 만료 주인은 스케줄러(업무 마감/공고 마감)다.
 *
 *   EX-01 단기 지난 대기 → 만료 · 자리 대기 수 -1
 *   EX-02 장기 3 꼴(type · workDays · 종료일≠시작일) → 그대로 PENDING · 자리 대기 수 변화 0
 *   EX-03 오늘 이후 단기 · 다른 사람 지원 · 확정 지원 → 손대지 않음
 *   EX-04 배선: 같은 분류 함수(srvIsLongTermApplication) 사용 · 쓰기 전에 건너뜀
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
const NOW = Date.UTC(2026, 11, 5, 3); // KST 12-05 12:00
const RealDate = Date;
class FakeDate extends RealDate {
  constructor(...a) { if (a.length === 0) super(NOW); else super(...a); }
  static now() { return NOW; }
}
const QCON = {};
for (const k of ['log', 'info', 'warn', 'error', 'debug']) QCON[k] = () => {};
const F = createFakeFirestore({now: () => NOW});
const {exports: X} = loadIndexClosure(['callableExpireApplications'], F, {HttpsError, Date: FakeDate, console: QCON});
const DAY = 86400e3;
const ts = (ms) => new F.Ts(ms);
const PAST = NOW - 3 * DAY;
const call = (uid) => X.callableExpireApplications({data: {uid}, auth: {uid}, app: {}});

function app(id, o) {
  F.put('applications/' + id, {uid: 'w1', status: 'PENDING', toId: 'T1', slotId: 'S1', wdId: 'D1',
    workDate: ts(PAST), ...o});
}
const pend = () => (F.get('tos/T1/slots/S1').workDetailCounts || {}).D1?.pendingCount;

test('EX-01..03 단기 지난 대기만 만료 · 장기·미래·타인·확정은 그대로', async () => {
  F.reset();
  F.put('tos/T1/slots/S1', {workDetailCounts: {D1: {pendingCount: 10}}});
  app('short', {});
  app('lt_type', {type: 'long_term'});
  app('lt_days', {workDays: [1, 3, 5]});
  app('lt_range', {workEndDate: ts(NOW + 30 * DAY)});
  app('future', {workDate: ts(NOW + 2 * DAY)});
  app('other', {uid: 'w2'});
  app('conf', {status: 'CONFIRMED'});
  const r = await call('w1');
  assert.strictEqual(r.expired, 1);
  assert.strictEqual(F.get('applications/short').status, 'AUTO_CANCELED');
  assert.strictEqual(F.get('applications/short').cancelReason, 'AUTO_EXPIRED');
  for (const id of ['lt_type', 'lt_days', 'lt_range', 'future', 'other']) {
    assert.strictEqual(F.get('applications/' + id).status, 'PENDING', id);
  }
  assert.strictEqual(F.get('applications/conf').status, 'CONFIRMED');
  assert.strictEqual(pend(), 9, '단기 1건만 자리 대기 수 반환');
  // 다시 불러도 장기는 그대로(반복 열람 안전)
  assert.strictEqual((await call('w1')).expired, 0);
  assert.strictEqual(pend(), 9);
});

test('EX-04 배선 — 공통 분류 함수 · 쓰기 전에 건너뜀', () => {
  const SRC = readServerSource();
  const i = SRC.indexOf('export const callableExpireApplications');
  assert.ok(i >= 0);
  const body = SRC.slice(i, SRC.indexOf('\nexport const ', i + 10));
  const skip = body.indexOf('if (srvIsLongTermApplication(doc.data())) continue;');
  assert.ok(skip > 0, '장기 건너뜀');
  assert.ok(skip < body.indexOf('status: "AUTO_CANCELED"'), '쓰기 전에 건너뜀');
});
