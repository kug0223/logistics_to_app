'use strict';
/**
 * [12-06 L55 · 판정 FSM_retro_audit_5 §8] 대기 취소 · 초대 거절 후속의 서버 인수 — 가짜 저장소 + 원문 폐포.
 *   L1 대기 본인 취소 → 연관 문서 정리 + 운영진(adminIds · canManageTo 하위관리자) 알림 작업 · 지원자 본인 제외.
 *   L2 같은 이벤트 재전달 → 작업 수 그대로(결정적 id · 멱등) · 재지원 뒤 다시 취소(세대 2) → 새 작업.
 *   L3 대상 아닌 전이(관리자 취소 · 확정→취소 · 대기→거절) → 작업 0 · 정리 0.
 *   L4 초대 거절 → 초대한 관리자 작업 1 · 재전달 1 · 초대자가 지금 운영진이 아니면 0 · after 의 수신자 변조 무시.
 *   L5 두 trigger 모두 retry:true · 일시 오류 재전파 · 영구 오류 trigger_failures 기록 후 ACK.
 *   L6 createNotification — applicationCanceled · memberInvitationRejected 는 쓰지 않고 {id:null}(옛 앱 중복 0).
 *   L7 작업 실행기(onNotificationJobCreated)가 작업을 알림 1개로 만든다 · 두 번 돌려도 1개.
 */
const {readServerSource} = require('./support/server_source');
const {test} = require('node:test');
const assert = require('assert');
const {createFakeFirestore} = require('./consent_r4d_fakestore');
const {loadIndexClosure} = require('./auth_kakao_index_harness');

const RealDate = Date;
const NOW = RealDate.UTC(2026, 11, 6, 12, 0);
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
const {exports: X} = loadIndexClosure(['onApplicationPendingCanceledFollowup', 'onMemberInvitationRejectedFollowup',
  'createNotification', 'onNotificationJobCreated'], F, {HttpsError, console: QCON, Date: FakeDate});
const Ts = F.Ts;
const SRC = readServerSource();
const optsOf = (name) => {
  const i = SRC.indexOf(`export const ${name} = `);
  return SRC.slice(i, SRC.indexOf('async (event)', i));
};
const keys = (pre) => [...F.STORE.keys()].filter((k) => k.startsWith(pre)).sort();
const jobs = () => keys('notification_jobs/');
const failures = () => keys('trigger_failures/');
const TIME = new RealDate(NOW - 1000).toISOString();

const APP = 'a1';
const appDoc = (o = {}) => Object.assign({uid: 'w1', businessId: 'b1', toId: 't1', workDetailId: 'wd1',
  selectedWorkType: '피킹', workDate: Ts.fromMillis(RealDate.UTC(2026, 11, 9, 15, 0)), activationGeneration: 1}, o);
const appEv = (before, after, id = 'e1', time = TIME) => ({id, time, params: {applicationId: APP}, data: {
  before: {data: () => before}, after: {data: () => after}}});
const cancelEv = (gen = 1, id = 'e1', time = TIME) => appEv(appDoc({status: 'PENDING', activationGeneration: gen}),
  appDoc({status: 'CANCELED', cancelReason: 'USER_CANCELED', activationGeneration: gen}), id, time);

function base() {
  F.reset();
  F.put('users/w1', {role: 'USER', name: '김근로'});
  F.put('users/own1', {role: 'BUSINESS_ADMIN', name: '사장'});
  F.put('users/ad2', {role: 'BUSINESS_ADMIN', name: '공동'});
  F.put('users/s1', {role: 'USER', subAdminBusinessIds: ['b1']});
  F.put('users/s2', {role: 'USER', subAdminBusinessIds: ['b1']});
  F.put('businesses/b1', {name: '평택센터', ownerId: 'own1', adminIds: ['own1', 'ad2']});
  F.put('businesses/b1/members/s1', {uid: 's1', permissions: {canManageTo: true}});
  F.put('businesses/b1/members/s2', {uid: 's2', permissions: {canManageTo: false}});
  F.put(`applications/${APP}`, appDoc({status: 'CANCELED', cancelReason: 'USER_CANCELED'}));
  F.put('idCardAccessRequests/r1', {applicationId: APP, status: 'pending'});
  F.put(`idCardAccessRequests/auto_${APP}`, {applicationId: APP, status: 'approved'});
  F.put('schedule_change_requests/q1', {applicationId: APP, status: 'PENDING'});
  F.put('attendance/t1', {applicationId: APP, wageStatus: 'pending'});
}

test('L1 대기 본인 취소 — 정리 + 운영진 알림 작업', async () => {
  base();
  await X.onApplicationPendingCanceledFollowup(cancelEv());
  assert.strictEqual(F.get('idCardAccessRequests/r1').status, 'canceled');
  assert.strictEqual(F.get(`idCardAccessRequests/auto_${APP}`).status, 'revoked');
  assert.strictEqual(F.get('schedule_change_requests/q1').status, 'CANCELED');
  assert.strictEqual(F.get('attendance/t1').canceledWithApplication, true);
  const js = jobs();
  assert.deepStrictEqual(js.map((k) => F.get(k).recipientUid).sort(), ['ad2', 'own1', 's1'], '하위관리자는 canManageTo 만');
  const j = F.get(js[0]);
  assert.strictEqual(j.kind, 'direct');
  assert.strictEqual(j.notificationId, `applicationCanceled_${APP}_g1`);
  assert.strictEqual(j.payload.type, 'applicationCanceled');
  assert.strictEqual(j.payload.title, '지원 취소');
  assert.strictEqual(j.payload.body, '김근로님이 피킹 지원을 취소했습니다.\n근무일: 12/10');
  assert.strictEqual(j.payload.data.applicationId, APP);
  assert.strictEqual(j.payload.data.action, 'applicantDetail');
  assert.strictEqual(j.payload.data.toId, 't1');
  assert.ok(!js.some((k) => F.get(k).recipientUid === 'w1'), '지원자 본인 제외');
});

test('L2 재전달 멱등 · 재지원 뒤 다시 취소는 새 사건', async () => {
  base();
  await X.onApplicationPendingCanceledFollowup(cancelEv());
  await X.onApplicationPendingCanceledFollowup(cancelEv(1, 'e1'));
  await X.onApplicationPendingCanceledFollowup(cancelEv(1, 'e1b'));
  assert.strictEqual(jobs().length, 3);
  F.put(`applications/${APP}`, appDoc({status: 'CANCELED', cancelReason: 'USER_CANCELED', activationGeneration: 2}));
  await X.onApplicationPendingCanceledFollowup(cancelEv(2, 'e2'));
  assert.strictEqual(jobs().length, 6);
  assert.ok(jobs().some((k) => F.get(k).notificationId === `applicationCanceled_${APP}_g2`));
});

test('L3 대상 아닌 전이 — 작업 0 · 정리 0', async () => {
  const cases = [
    [appDoc({status: 'PENDING'}), appDoc({status: 'CANCELED', cancelReason: 'ADMIN_CANCELED'})],
    [appDoc({status: 'CONFIRMED'}), appDoc({status: 'CANCELED', cancelReason: 'USER_CANCELED'})],
    [appDoc({status: 'PENDING'}), appDoc({status: 'REJECTED'})],
    [appDoc({status: 'CANCELED', cancelReason: 'USER_CANCELED'}), appDoc({status: 'CANCELED', cancelReason: 'USER_CANCELED'})],
  ];
  for (const [b, a] of cases) {
    base();
    await X.onApplicationPendingCanceledFollowup(appEv(b, a));
    assert.strictEqual(jobs().length, 0, JSON.stringify([b.status, a.status, a.cancelReason]));
    assert.strictEqual(F.get('idCardAccessRequests/r1').status, 'pending');
  }
});

test('L3b 그 사이 재지원(지금 PENDING)이면 정리 0 · 알림은 취소 사건대로 1회', async () => {
  base();
  F.put(`applications/${APP}`, appDoc({status: 'PENDING', activationGeneration: 2}));
  await X.onApplicationPendingCanceledFollowup(cancelEv());
  assert.strictEqual(F.get('idCardAccessRequests/r1').status, 'pending', '되살아난 지원은 정리하지 않는다');
  assert.strictEqual(jobs().length, 3);
});

const invEv = (beforeO = {}, afterO = {}, id = 'v1', time = TIME) => ({id, time, params: {invitationId: 'i1'}, data: {
  before: {data: () => Object.assign({status: 'pending', invitedBy: 'own1', businessId: 'b1', targetUid: 'w1'}, beforeO)},
  after: {data: () => Object.assign({status: 'rejected', invitedBy: 'own1', businessId: 'b1', targetUid: 'w1'}, afterO)}}});

test('L4 초대 거절 — 초대자 알림 1 · 재전달 1 · 운영진 아니면 0 · after 변조 무시', async () => {
  base();
  await X.onMemberInvitationRejectedFollowup(invEv());
  await X.onMemberInvitationRejectedFollowup(invEv({}, {}, 'v2'));
  assert.deepStrictEqual(jobs(), ['notification_jobs/direct__memberInvitationRejected__i1']);
  const j = F.get(jobs()[0]);
  assert.strictEqual(j.recipientUid, 'own1');
  assert.strictEqual(j.payload.body, '김근로님이 평택센터 관리자 초대를 거절했습니다.');
  assert.strictEqual(j.payload.data.action, 'memberManagement');

  base();
  await X.onMemberInvitationRejectedFollowup(invEv({}, {invitedBy: 's2'}));
  assert.strictEqual(F.get(jobs()[0]).recipientUid, 'own1', 'before 값');

  base();
  await X.onMemberInvitationRejectedFollowup(invEv({invitedBy: 'gone'}, {invitedBy: 'gone'}));
  assert.strictEqual(jobs().length, 0);

  base();
  await X.onMemberInvitationRejectedFollowup(invEv({status: 'pending'}, {status: 'accepted'}));
  assert.strictEqual(jobs().length, 0);
});

test('L5 retry:true · 일시 오류 재전파 · 영구 오류 기록 후 ACK · 오래된 이벤트 기록', async () => {
  assert.ok(/retry:\s*true/.test(optsOf('onApplicationPendingCanceledFollowup')));
  assert.ok(/retry:\s*true/.test(optsOf('onMemberInvitationRejectedFollowup')));
  base();
  let fail = 'UNAVAILABLE';
  F.hooks.beforeCommit = () => { if (fail) { const m = fail; fail = null; throw new Error(m); } };
  await assert.rejects(X.onApplicationPendingCanceledFollowup(cancelEv()), /UNAVAILABLE/);
  assert.strictEqual(failures().length, 0);
  await X.onApplicationPendingCanceledFollowup(cancelEv());
  assert.strictEqual(jobs().length, 3, '재전달로 완료');
  base();
  fail = 'INVALID_ARGUMENT 모양';
  F.hooks.beforeCommit = () => { if (fail) { const m = fail; fail = null; throw new Error(m); } };
  await X.onApplicationPendingCanceledFollowup(cancelEv());
  assert.deepStrictEqual(failures(), [`trigger_failures/onApplicationPendingCanceledFollowup__${APP}`]);
  F.hooks.beforeCommit = null;
  base();
  await X.onApplicationPendingCanceledFollowup(cancelEv(1, 'old', new RealDate(NOW - 2 * 86400000).toISOString()));
  assert.strictEqual(jobs().length, 0);
  assert.strictEqual(failures().length, 1);
});

test('L6 createNotification — 서버 주인 유형은 쓰지 않는다', async () => {
  base();
  for (const type of ['applicationCanceled', 'memberInvitationRejected']) {
    const r = await X.createNotification({data: {userId: 'own1', type, title: '지원 취소', body: 'x',
      data: {businessId: 'b1', applicationId: APP}}, auth: {uid: 'w1', token: {}}});
    assert.deepStrictEqual(r, {id: null});
  }
  assert.strictEqual(keys('users/own1/notifications/').length, 0);
});

test('L7 작업 실행기 — 알림 1개 · 두 번 돌려도 1개', async () => {
  base();
  await X.onApplicationPendingCanceledFollowup(cancelEv());
  const jobId = jobs().find((k) => F.get(k).recipientUid === 'own1').split('/')[1];
  const ev = {id: 'j', time: TIME, params: {jobId}};
  await X.onNotificationJobCreated(ev);
  F.put(`notification_jobs/${jobId}`, Object.assign({}, F.get(`notification_jobs/${jobId}`), {status: 'pending'}));
  await X.onNotificationJobCreated(ev);
  assert.deepStrictEqual(keys('users/own1/notifications/'), [`users/own1/notifications/applicationCanceled_${APP}_g1`]);
  assert.strictEqual(F.get(`users/own1/notifications/applicationCanceled_${APP}_g1`).isRead, false);
});
