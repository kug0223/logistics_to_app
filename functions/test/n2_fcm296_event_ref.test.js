'use strict';
/**
 * [N2 · D296-FCM-01] 다섯 trigger 가 문서 경로·id 를 event.params 가 아니라 이벤트 본문의 **값이 있는** snapshot ref 에서 얻는다.
 *   운영 근거(firebase-functions 7.3.2): params = makeParams(event.document) — CloudEvent 헤더 속성.
 *   snapshot = snapshot_(본문 value || getPath(event)) — 값이 없는 쪽(삭제의 after · 생성의 before)은 헤더 경로로 만든다.
 *   여기서는 params·값 없는 쪽 ref 를 'UTF-8 바이트의 latin1 해석'(헤더 꼴)으로 흉내 낸다.
 *   N2_EXPECT_OLD=1 이면 이전 원문(params 로 경로 재조립)의 결함을 재현하는 쪽으로 기대를 뒤집는다(새 셀은 skip).
 */
const {test} = require('node:test');
const assert = require('assert');
const {createFakeFirestore} = require('./consent_r4d_fakestore');
const {loadIndexClosure} = require('./auth_kakao_index_harness');

const RealDate = Date;
const NOW = RealDate.UTC(2026, 10, 27, 23, 0);
class FakeDate extends RealDate {
  constructor(...a) { if (a.length === 0) super(NOW); else super(...a); }
  static now() { return NOW; }
}
class HttpsError extends Error { constructor(c, m, d) { super(m); this.code = c; this.details = d; } }
const LOGS = [];
const Q = {};
for (const k of ['log', 'info', 'warn', 'error', 'debug']) Q[k] = (...a) => LOGS.push(a.map(String).join(' '));
const F = createFakeFirestore({now: () => NOW});
const {exports: X} = loadIndexClosure(['onNotificationCreated', 'onWageConfirmed', 'onAttendanceNoShowReconcile',
  'onApplicationNoShowScheduleChanged', 'onAttendanceWageStatusChanged'], F, {HttpsError, console: Q, Date: FakeDate});
const Ts = F.Ts;
const OLD = process.env.N2_EXPECT_OLD === '1';
const SENT = [];
F.admin.messaging = () => ({
  sendEachForMulticast: async (m) => { SENT.push(JSON.parse(JSON.stringify(m))); return {successCount: m.tokens.length, failureCount: 0, responses: m.tokens.map(() => ({success: true}))}; },
});
const mangle = (s) => Buffer.from(s, 'utf8').toString('latin1'); // 헤더로 온 UTF-8 을 latin1 로 읽은 꼴
const APP = 'AXnR8toId_QA 분류_17:00_17:30_w1'; // 신규 장기 지원 docId 꼴(한글·공백·콜론)
const NID = `newApplication_${APP}_job1`;
const ATT = `${APP}_20261127`;
const APP_ASCII = 'TOascii_wd1_w1';
const ATT_ASCII = `${APP_ASCII}_20261127`;
const reads = () => F.W.reads.filter((r) => r.kind === 'doc').map((r) => r.path);
const queryStr = () => F.W.reads.filter((x) => x.kind === 'query').map((x) => x.path + JSON.stringify(x.filters));
const ev = (o) => Object.assign({time: new RealDate(NOW).toISOString(), id: 'ev-' + Math.random().toString(36).slice(2)}, o);
// 값이 없는 쪽 snapshot — firebase-functions 가 헤더 경로로 만든 꼴
const ghost = (path) => ({exists: false, ref: F.db.doc(path), data: () => undefined});
const snap = (path) => F.db.doc(path).get();

// [SRVFIX1] 발송은 소유 색인(열린 주인)이 있는 토큰만 — 지금 앱처럼 등록된 상태로 둔다(색인 없는 토큰은 발송 0 · srvfix1_fcm_unowned_token 시험).
const srvfix1Own = (uid, ts) => { for (const t of ts) F.put('fcm_token_owners/' + require('crypto').createHash('sha256').update(t, 'utf8').digest('hex'), {uid, closed: false, sessionId: 'sess_' + uid, sessionSeq: 1}); };
function base() {
  F.reset(); LOGS.length = 0; SENT.length = 0; F.EXT_TOUCHED.length = 0;
  F.put('users/w1', {role: 'USER', fcmTokens: ['tok1']});
  srvfix1Own('w1', ['tok1']);
}
async function notif(path, params) {
  const s = await snap(path);
  F.clearLog && F.clearLog();
  try { await X.onNotificationCreated(ev({params, data: s})); return null; } catch (e) { return e; }
}

test('F1 한글·공백·콜론 알림 id + 깨진 params — 본문 ref 로 읽어 발송 · data.notificationId 원래 id · 진단 경고', async () => {
  base();
  F.put(`users/w1/notifications/${NID}`, {title: '새 지원', body: 'x', type: 'newApplication', isRead: false});
  assert.notStrictEqual(mangle(NID), NID, '시험 전제: 헤더 꼴에서 id 가 달라진다');
  const err = await notif(`users/w1/notifications/${NID}`, {userId: 'w1', notificationId: mangle(NID)});
  if (OLD) {
    assert.ok(LOGS.some((l) => l.includes('이미 발송됨')), '재현: 문서를 못 찾아 이미 발송으로 오판');
    assert.strictEqual(SENT.length, 0, '재현: 푸시 0');
    return;
  }
  assert.strictEqual(err, null, String(err));
  assert.strictEqual(SENT.length, 1);
  assert.strictEqual(SENT[0].data.notificationId, NID, 'FCM data 의 알림 id 가 원래 id');
  assert.strictEqual(SENT[0].data.recipientUid, 'w1');
  assert.ok(LOGS.some((l) => l.includes('본문 ref 와 다르다')), 'params 불일치 진단 로그');
  assert.ok(!reads().includes(`users/w1/notifications/${mangle(NID)}`), '깨진 경로 읽기 0');
  assert.strictEqual(F.get(`users/w1/notifications/${NID}`).fcmSent, true, '원래 문서에 발송 표시');
});

test('F2 ASCII 알림 id — 예전과 같이 발송 · 진단 경고 0(음성)', async () => {
  base();
  F.put('users/w1/notifications/plain1', {title: 't', type: 'x'});
  const err = await notif('users/w1/notifications/plain1', {userId: 'w1', notificationId: 'plain1'});
  assert.strictEqual(err, null);
  assert.strictEqual(SENT.length, 1);
  assert.ok(!LOGS.some((l) => l.includes('본문 ref 와 다르다')));
});

test('F3 삭제된 알림 · 이미 발송 · 다른 실행 점유 — 발송 0 · 서로 다른 로그', async (t) => {
  if (OLD) { t.skip('예전 원문은 셋을 구분하지 않는다'); return; }
  base();
  F.put('users/w1/notifications/n_del', {title: 't', type: 'x'});
  const s = await snap('users/w1/notifications/n_del');
  F.del('users/w1/notifications/n_del');
  await X.onNotificationCreated(ev({params: {userId: 'w1', notificationId: 'n_del'}, data: s}));
  assert.ok(LOGS.some((l) => l.includes('알림 문서 없음')));
  assert.ok(!LOGS.some((l) => l.includes('이미 발송됨')));
  LOGS.length = 0;
  F.put('users/w1/notifications/n_sent', {title: 't', type: 'x', fcmSent: true});
  await notif('users/w1/notifications/n_sent', {userId: 'w1', notificationId: 'n_sent'});
  assert.ok(LOGS.some((l) => l.includes('이미 발송됨')));
  LOGS.length = 0;
  F.put('users/w1/notifications/n_busy', {title: 't', type: 'x', fcmClaimUntil: new Ts(NOW + 60000)});
  await notif('users/w1/notifications/n_busy', {userId: 'w1', notificationId: 'n_busy'});
  assert.ok(LOGS.some((l) => l.includes('다른 실행이 발송 중')));
  assert.strictEqual(SENT.length, 0);
});

test('F4 중복 전달 — 같은 알림 이벤트 2회 → 발송 1회(두 번째는 이미 발송)', async () => {
  base();
  F.put(`users/w1/notifications/${NID}`, {title: '새 지원', body: 'x', type: 'newApplication'});
  await notif(`users/w1/notifications/${NID}`, {userId: 'w1', notificationId: mangle(NID)});
  await notif(`users/w1/notifications/${NID}`, {userId: 'w1', notificationId: mangle(NID)});
  if (OLD) { assert.strictEqual(SENT.length, 0, '재현: 둘 다 못 보냄'); return; }
  assert.strictEqual(SENT.length, 1);
});

function seedWage(attId, appId) {
  const att = {businessId: 'b1', userId: 'w1', applicationId: appId, toId: 'AXnR8toId', workDate: new Ts(NOW - 86400000),
    status: 'present', wageStatus: 'confirmed', finalWage: 90000};
  F.put(`attendance/${attId}`, att);
  F.put('tos/AXnR8toId', {businessId: 'b1', type: 'long'});
  F.put('businesses/b1', {name: 'b', ownerId: 'o1'});
  F.put(`applications/${appId}`, {status: 'CONFIRMED', uid: 'w1', businessId: 'b1', applicantName: '근로자', type: 'long_term'});
  return att;
}
async function wageEvent(attId, params) {
  const after = await snap(`attendance/${attId}`);
  const before = {exists: true, ref: after.ref, data: () => Object.assign(after.data(), {wageStatus: 'calculated'})};
  try { await X.onWageConfirmed(ev({params, data: {before, after}})); } catch (_) { /* 읽은 경로·결과만 본다 */ }
}

test('F5 onWageConfirmed 한글 근태 id + 깨진 params — 원래 id 로 재확인하고 리뷰 요청 생성', async () => {
  base(); seedWage(ATT, APP);
  await wageEvent(ATT, {attendanceId: mangle(ATT)});
  const rr = F.has('review_requests/b1_w1_2026_11');
  if (OLD) {
    assert.ok(reads().includes(`attendance/${mangle(ATT)}`), '재현: 깨진 id 경로를 읽었다');
    assert.strictEqual(rr, false, '재현: 리뷰 요청 생성 0');
    return;
  }
  assert.ok(!reads().includes(`attendance/${mangle(ATT)}`), '깨진 경로 읽기 0');
  assert.ok(reads().includes(`attendance/${ATT}`));
  assert.strictEqual(rr, true);
});

test('F6 onWageConfirmed ASCII 대조 + 중복 이벤트 — 리뷰 요청 1건(멱등)', async () => {
  base(); seedWage(ATT_ASCII, APP_ASCII);
  await wageEvent(ATT_ASCII, {attendanceId: ATT_ASCII});
  await wageEvent(ATT_ASCII, {attendanceId: ATT_ASCII});
  assert.strictEqual(F.has('review_requests/b1_w1_2026_11'), true);
  assert.strictEqual(F.W.commits.filter((c) => c.writes.some((w) => w.path === 'review_requests/b1_w1_2026_11' && w.op === 'create')).length, 1);
});

test('F7 onWageConfirmed 리뷰 자격 복구 — 보류된 요청을 원래 근태 id 로 복구', async (t) => {
  if (OLD) { t.skip(); return; }
  base(); seedWage(ATT, APP);
  F.put('review_requests/b1_w1_2026_11', {requestKey: 'b1_w1_2026_11', businessId: 'b1', workerId: 'w1', reviewYear: 2026, reviewMonth: 11,
    status: 'pending', eligibilitySuspendedAt: new Ts(NOW - 1000)});
  await wageEvent(ATT, {attendanceId: mangle(ATT)});
  const bad = reads().filter((p) => p.includes(mangle('분류')));
  assert.deepStrictEqual(bad, [], '복구 경로도 깨진 id 를 읽지 않는다');
  assert.strictEqual(F.get('review_requests/b1_w1_2026_11').eligibilitySuspendedAt, undefined, '원래 근태 id 로 근거를 다시 읽어 보류가 풀린다');
});

test('F8 onAttendanceNoShowReconcile — 생성(after 값)·삭제(before 값 · after 는 헤더 경로) 모두 원래 id', async () => {
  base();
  const att = {businessId: 'b1', userId: 'w1', applicationId: APP, workDate: new Ts(NOW - 86400000), status: 'NO_SHOW'};
  F.put(`applications/${APP}`, {toId: 'AXnR8toId', uid: 'w1', businessId: 'b1', status: 'CONFIRMED', type: 'long_term'});
  F.put(`attendance/${ATT}`, att);
  const s = await snap(`attendance/${ATT}`);
  try {
    await X.onAttendanceNoShowReconcile(ev({params: {attendanceId: mangle(ATT)}, data: {before: ghost(`attendance/${mangle(ATT)}`), after: s}}));
  } catch (_) { /* 경로만 본다 */ }
  let bad = reads().concat(queryStr()).filter((p) => p.includes(mangle('분류')));
  if (OLD) { assert.ok(bad.length > 0, '재현: 깨진 id 로 읽었다'); return; }
  assert.deepStrictEqual(bad, [], '생성: 깨진 경로·조건 0');
  // 삭제 이벤트: 값이 있는 쪽은 before
  F.clearLog && F.clearLog(); F.W.reads.length = 0;
  const beforeSnap = await snap(`attendance/${ATT}`);
  F.del(`attendance/${ATT}`);
  try {
    await X.onAttendanceNoShowReconcile(ev({params: {attendanceId: mangle(ATT)}, data: {before: beforeSnap, after: ghost(`attendance/${mangle(ATT)}`)}}));
  } catch (_) { /* 경로만 본다 */ }
  bad = reads().concat(queryStr()).filter((p) => p.includes(mangle('분류')));
  assert.deepStrictEqual(bad, [], '삭제: before.ref 사용 — 깨진 after.ref 를 고르지 않는다');
});

test('F9 onApplicationNoShowScheduleChanged — 휴무 취소 재판정을 원래 지원서 id 로 조회', async () => {
  base();
  const appBefore = {toId: 'AXnR8toId', uid: 'w1', businessId: 'b1', status: 'CONFIRMED', type: 'long_term', leaveDates: ['2026-11-27']};
  F.put(`applications/${APP}`, Object.assign({}, appBefore, {leaveDates: []}));
  const after = await snap(`applications/${APP}`);
  const before = {exists: true, ref: after.ref, data: () => appBefore};
  try { await X.onApplicationNoShowScheduleChanged(ev({params: {applicationId: mangle(APP)}, data: {before, after}})); } catch (_) { /* 경로만 */ }
  const all = reads().concat(queryStr());
  const bad = all.filter((p) => p.includes(mangle('분류')));
  if (OLD) { assert.ok(bad.length > 0, '재현'); return; }
  assert.deepStrictEqual(bad, []);
  assert.ok(all.some((p) => p.includes(APP)), '원래 id 로 조회했다');
});

test('F10 onAttendanceWageStatusChanged 단기 노쇼 — 벌점 소유자 att 가 원래 근태 id(되돌림 대조 성립)', async () => {
  base();
  const APPS = 'TOs1_slot1_분류 오전_w1'; // 단기 옛 docId 꼴(한글·공백)
  const ATTS = `${APPS}_20261127`;
  F.put('users/w1', {role: 'USER', fcmTokens: ['tok1'], noShowCount: 0});
  F.put(`applications/${APPS}`, {toId: 'TOs1', uid: 'w1', businessId: 'b1', status: 'CONFIRMED', type: 'short', workDate: new Ts(NOW - 86400000 - 32400000)});
  const att = {businessId: 'b1', userId: 'w1', applicationId: APPS, workDate: new Ts(NOW - 86400000 - 32400000), status: 'NO_SHOW', wageStatus: 'none'};
  F.put(`attendance/${ATTS}`, att);
  const after = await snap(`attendance/${ATTS}`);
  const before = {exists: true, ref: after.ref, data: () => Object.assign({}, att, {status: 'scheduled'})};
  try { await X.onAttendanceWageStatusChanged(ev({params: {attendanceId: mangle(ATTS)}, data: {before, after}})); } catch (e) { LOGS.push('ERR ' + e.message); }
  const app = F.get(`applications/${APPS}`);
  const owners = app.noShowPenaltyDayOwner || {};
  const vals = Object.values(owners);
  if (OLD) {
    assert.ok(vals.length === 1 && vals[0].att === mangle(ATTS), '재현: 소유자 att 가 깨진 id');
    return;
  }
  assert.strictEqual(vals.length, 1, '소유자 기록 1 ' + LOGS.slice(-3).join(' | '));
  assert.strictEqual(vals[0].att, ATTS, '소유자 att = 원래 근태 id');
  // 되돌림(NO_SHOW → present): 같은 근태가 소유자임을 확인해 원장에서 지운다
  F.put(`attendance/${ATTS}`, Object.assign({}, att, {status: 'present'}));
  const after2 = await snap(`attendance/${ATTS}`);
  const before2 = {exists: true, ref: after2.ref, data: () => att};
  await X.onAttendanceWageStatusChanged(ev({params: {attendanceId: mangle(ATTS)}, data: {before: before2, after: after2}}));
  const app2 = F.get(`applications/${APPS}`);
  assert.deepStrictEqual(Object.keys(app2.noShowPenaltyDayOwner || {}), [], '되돌림 성립');
});
