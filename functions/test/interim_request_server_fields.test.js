'use strict';
const {test} = require('node:test');
const assert = require('assert');
const {createFakeFirestore} = require('./consent_r4d_fakestore');
const {loadIndexClosure} = require('./auth_kakao_index_harness');
// [12-06 감사2 F1·F2] 중간정산 요청 — 서버가 정하는 값.
//   ISR-1 앱은 사업장명·근무자명을 보내지 않는다 → 서버가 지원서·사업장 문서에서 채운다(예전: 빈 문자열 저장·알림 "[] 님이")
//   ISR-2 이름 폴백: 지원서에 이름이 없으면 users.name
//   ISR-3 기간 = 검증한 근태 근무일 최소~최대 · 알림 기간 글자는 KST 달력일(예전: UTC 로 하루 앞당김)
//   ISR-4 다른 중간정산이 잡고 있는 근무일 → 요청 단계 거절(INTERIM_ALREADY_LOCKED) · 요청 문서 0
//   ISR_EXPECT_OLD=1 이면 교정 전 원문에서 결함을 재현한다.
const OLD = process.env.ISR_EXPECT_OLD === '1';
const RealDate = Date;
const NOW = RealDate.UTC(2026, 11, 6, 3, 0);
const KST = 9 * 3600000;
const kstMidnight = (y, m, d) => RealDate.UTC(y, m - 1, d) - KST;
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
const {exports: X} = loadIndexClosure(['callableRequestInterimSettlement'],
  F, {HttpsError, console: QCON, Date: FakeDate});
const Ts = F.Ts;
const go = async (data, uid = 'w1') => {
  try { return {ok: true, r: await X.callableRequestInterimSettlement({data, auth: {uid, token: {}}})}; } catch (e) { return {ok: false, e}; }
};
const code = (o) => o.e && ((o.e.details && o.e.details.code) || o.e.code);
const docsOf = (col) => Object.entries(F.dump()).filter(([k]) => k.startsWith(col + '/') && k.split('/').length === 2);

function seed({applicantName = '김근무', userName = '김사용', lockOn = null} = {}) {
  F.reset(); F.hooks.afterGet = null; F.hooks.beforeCommit = null;
  F.put('users/w1', {role: 'USER', accountStatus: 'active', name: userName});
  F.put('users/own1', {role: 'BUSINESS_ADMIN', accountStatus: 'active', name: '사장', businessId: 'b1'});
  F.put('businesses/b1', {name: '평택물류', ownerId: 'own1', adminIds: ['own1'], isApproved: true});
  const app = {uid: 'w1', businessId: 'b1', status: 'CONFIRMED', businessName: '옛이름'};
  if (applicantName) app.applicantName = applicantName;
  F.put('applications/a1', app);
  const att = (id, d) => F.put('attendance/' + id, {userId: 'w1', businessId: 'b1', wageStatus: 'confirmed',
    workDate: new Ts(kstMidnight(2026, 12, d)), finalWage: 100000, wageDetail: {netWage: 96700},
    ...(lockOn === id ? {activeInterimSettlementId: 'isrOther'} : {})});
  att('t3', 3); att('t5', 5); att('t4', 4);
}
// 앱(payroll_payment_service.requestInterimSettlement)이 실제로 보내는 꼴 — 이름 없음 · 기간은 시간대 없는 ISO.
const req = (ids = ['t5', 't3', 't4']) => ({businessId: 'b1', applicationId: 'a1',
  periodStart: '2026-12-01T00:00:00.000', periodEnd: '2026-12-30T00:00:00.000',
  attendanceIds: ids, requestedAmount: 1, netAmount: 1});
const reqDoc = () => { const d = docsOf('interim_settlement_requests'); assert.strictEqual(d.length, 1); return d[0][1]; };
const jobBody = () => {
  const j = docsOf('notification_jobs');
  assert.ok(j.length >= 1, '관리자 알림 작업');
  return JSON.stringify(j[0][1]);
};

test('ISR-1 사업장명·근무자명은 서버가 채운다', async () => {
  seed();
  const o = await go(req());
  assert.ok(o.ok, o.e && o.e.message);
  const r = reqDoc();
  if (OLD) { assert.strictEqual(r.workerName, '', '음성 대조: 이전 원문은 빈 이름 저장'); return; }
  assert.strictEqual(r.workerName, '김근무');
  assert.strictEqual(r.businessName, '평택물류');
  assert.ok(jobBody().includes('김근무님이 ') && jobBody().includes('사업장: 평택물류'), jobBody());
});

test('ISR-2 지원서 이름 없으면 users.name', async () => {
  seed({applicantName: null});
  const o = await go(req());
  assert.ok(o.ok, o.e && o.e.message);
  if (OLD) return;
  assert.strictEqual(reqDoc().workerName, '김사용');
});

test('ISR-3 기간 = 근무일 최소~최대 · 알림은 KST 달력일', async () => {
  seed();
  const o = await go(req());
  assert.ok(o.ok, o.e && o.e.message);
  const r = reqDoc();
  if (OLD) { assert.ok(!jobBody().includes('12/3~12/5'), '음성 대조: 이전 원문은 클라이언트 기간·UTC'); return; }
  assert.deepStrictEqual(r.periodStart, {__ts: kstMidnight(2026, 12, 3)});
  assert.deepStrictEqual(r.periodEnd, {__ts: kstMidnight(2026, 12, 5)});
  assert.ok(jobBody().includes('12/3~12/5'), jobBody());
});

test('ISR-4 다른 정산이 잡은 근무일 → 요청 단계 거절', async () => {
  seed({lockOn: 't4'});
  const o = await go(req());
  if (OLD) { assert.ok(o.ok, '음성 대조: 이전 원문은 요청을 받는다'); return; }
  assert.ok(!o.ok);
  assert.strictEqual(o.e.code, 'failed-precondition');
  assert.strictEqual(code(o), 'INTERIM_ALREADY_LOCKED');
  assert.strictEqual(docsOf('interim_settlement_requests').length, 0);
  assert.strictEqual(docsOf('notification_jobs').length, 0);
});
