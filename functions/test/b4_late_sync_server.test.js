'use strict';
/**
 * [B4 판정 (b) · 12-07] 지각 횟수 서버 정합화 — 원문 폐포 + 가짜 저장소.
 *   관리자 일괄 출근(새 근태·기존 id) · 일괄 시간 정정 · 초기화 · 삭제 · 중복/지연 이벤트 · 구 callable(mode 무시) ·
 *   지각+조퇴 · 밤샘 · 범위 밖(근로자 직접 출근 · 지각→다른 지각 정정) · 부분 실패.
 *   트리거는 가짜 저장소가 자동으로 부르지 않는다 — 쓰기 전후 스냅샷으로 직접 부른다(실제 전달 순서·중복을 흉내).
 */
const {test} = require('node:test');
const assert = require('assert');
const {createFakeFirestore} = require('./consent_r4d_fakestore');
const {loadIndexClosure} = require('./auth_kakao_index_harness');

const RealDate = Date;
const NOW = RealDate.UTC(2026, 10, 27, 3, 0); // KST 2026-11-27 12:00
const KST = 9 * 3600000;
const KST_MID = (d) => RealDate.UTC(2026, 10, d) - KST;
const H = 3600000;
const M = 60000;
class FakeDate extends RealDate {
  constructor(...a) { if (a.length === 0) super(NOW); else super(...a); }
  static now() { return NOW; }
}
class HttpsError extends Error { constructor(code, message, details) { super(message); this.code = code; this.details = details; } }
const LOGS = [];
const QCON = {}; for (const k of ['log', 'info', 'warn', 'error', 'debug']) QCON[k] = (...a) => LOGS.push(a.map(String).join(' '));
const F = createFakeFirestore({now: () => NOW});
const {exports: X} = loadIndexClosure(['onAttendanceLateSync', 'callableReportLate', 'callableBatchCheckIn',
  'callableBatchAdjustAttendanceTime', 'callableBatchResetAttendance'], F, {HttpsError, console: QCON, Date: FakeDate});
const Ts = F.Ts;
const go = async (fn, data, uid = 'own1') => { try { return {ok: true, r: await fn({data, auth: {uid, token: {}}})}; } catch (e) { return {ok: false, e}; } };
const ATT = 'a1_20261125';
const P = `attendance/${ATT}`;

function fixture(appOver = {}, att) {
  F.reset(); LOGS.length = 0;
  F.put('users/own1', {role: 'BUSINESS_ADMIN', accountStatus: 'active', name: '사장', businessId: 'b1'});
  F.put('users/w1', {role: 'USER', accountStatus: 'active', name: '근로자'});
  F.put('businesses/b1', {name: '평택', ownerId: 'own1', adminIds: ['own1'], isApproved: true});
  F.put('tos/t1', {businessId: 'b1', status: 'ACTIVE'});
  F.put('tos/t1/slots/s1', {date: new Ts(KST_MID(25)), status: 'open'});
  F.put('applications/a1', Object.assign({uid: 'w1', businessId: 'b1', status: 'CONFIRMED', type: 'short', toId: 't1', slotId: 's1',
    startTime: '09:00', endTime: '18:00', selectedWorkType: '분류', wage: 10000, wageType: 'hourly'}, appOver));
  if (att) F.put(P, Object.assign({applicationId: 'a1', userId: 'w1', businessId: 'b1', workDate: new Ts(KST_MID(25)), wageStatus: 'pending'}, att));
}
const snapOf = async (p) => F.db.doc(p).get();
const ghost = (p) => ({exists: false, ref: F.db.doc(p), data: () => undefined});
const ev = (before, after) => ({time: new RealDate(NOW).toISOString(), id: 'ev-' + Math.random().toString(36).slice(2),
  params: {attendanceId: ATT}, data: {before, after}});
/** 쓰기 하나를 하고 그 쓰기의 트리거 이벤트(전후 스냅샷)를 돌려준다. */
async function writeAndEvent(doWrite) {
  const b = F.has(P) ? await snapOf(P) : ghost(P);
  const r = await doWrite();
  const a = F.has(P) ? await snapOf(P) : ghost(P);
  return {r, e: ev(b, a)};
}
const fire = (e) => X.onAttendanceLateSync(e);
const user = () => F.get('users/w1');
const led = () => F.get(`late_sync_ledger/${ATT}`);
const count = () => user().lateCount ?? 0;
const ci = (o = {}) => go(X.callableBatchCheckIn, {businessId: 'b1', entries: [Object.assign({applicationId: 'a1', workDateMs: KST_MID(25),
  userId: 'w1', businessName: '평택', workType: '분류', status: 'present', checkInMs: KST_MID(25) + 9 * H}, o)]});
const adj = (o) => go(X.callableBatchAdjustAttendanceTime, {businessId: 'b1', entries: [Object.assign({attendanceId: ATT,
  status: 'present', resetWageDetail: false, reason: '실제 시각 확인'}, o)]});
const res = (o) => JSON.stringify(o.ok ? o.r : {err: o.e && o.e.message});

test('L1 새 근태 일괄 출근 09:30(앱이 present 라고 보내도) — 같은 거래 추적 표시 · 트리거가 +1 · 날짜·최근 90일 · 원장 반영', async () => {
  fixture();
  const {r, e} = await writeAndEvent(() => ci({checkInMs: KST_MID(25) + 9.5 * H, status: 'present'}));
  assert.ok(r.ok && r.r.processed === 1, res(r));
  assert.strictEqual(led().tracked, true, '새 근태도 추적 대상(앱이 id 를 몰라도)');
  assert.strictEqual(count(), 0, '쓰기 거래에서는 세지 않는다(트리거 몫)');
  await fire(e);
  assert.strictEqual(count(), 1);
  assert.strictEqual(user().lateDates.length, 1);
  assert.strictEqual(user().recentLateCount, 1);
  assert.strictEqual(led().applied, true);
  assert.strictEqual(F.get(P).latePenaltyApplied, true, '근태 표식 거울');
  assert.strictEqual(user().trustScore, undefined, 'trustScore 쓰기 0');
});

test('L2 같은 이벤트 중복·지연 전달 · 자기 표식 쓰기 이벤트 — 재증감 0', async () => {
  fixture();
  const {e} = await writeAndEvent(() => ci({checkInMs: KST_MID(25) + 9.5 * H}));
  await fire(e); await fire(e); await fire(e);
  assert.strictEqual(count(), 1);
  // 표식 거울 쓰기만 있는 이벤트(latePenaltyApplied 변화) — 관련 없음
  const b = await snapOf(P);
  F.put(P, Object.assign(F.get(P), {latePenaltyApplied: true}));
  await fire(ev(b, await snapOf(P)));
  assert.strictEqual(count(), 1);
});

test('L3 정시 09:00 일괄 출근(앱이 late 라고 보내도) — 증가 0(앱 status 를 믿지 않는다 · 음성)', async () => {
  fixture();
  const {e} = await writeAndEvent(() => ci({checkInMs: KST_MID(25) + 9 * H, status: 'late'}));
  await fire(e);
  assert.strictEqual(count(), 0);
  assert.strictEqual(led().tracked, true);
  assert.notStrictEqual(led().applied, true);
});

test('L4 정정: 지각→정시 = 적용 1건 취소(날짜 제거) · 정시→지각 = 다시 +1 · 지각→다른 지각 = 유지', async () => {
  fixture();
  let w = await writeAndEvent(() => ci({checkInMs: KST_MID(25) + 9.5 * H}));
  await fire(w.e);
  assert.strictEqual(count(), 1);
  w = await writeAndEvent(() => adj({checkInMs: KST_MID(25) + 8 * H + 55 * M}));
  assert.ok(w.r.ok && w.r.r.processed === 1, res(w.r));
  await fire(w.e);
  assert.strictEqual(count(), 0);
  assert.strictEqual(user().lateDates.length, 0);
  assert.strictEqual(user().recentLateCount, 0);
  w = await writeAndEvent(() => adj({checkInMs: KST_MID(25) + 10 * H, status: 'late'}));
  await fire(w.e);
  assert.strictEqual(count(), 1);
  w = await writeAndEvent(() => adj({checkInMs: KST_MID(25) + 10.5 * H, status: 'late'}));
  await fire(w.e);
  assert.strictEqual(count(), 1, '지각 시각만 바뀜 = 유지');
});

test('L5 지각+조퇴 — status early_leave 여도 지각으로 센다 · 조퇴만 바뀌어도 유지', async () => {
  fixture();
  const w = await writeAndEvent(() => ci({checkInMs: KST_MID(25) + 9.5 * H, status: 'early_leave'}));
  await fire(w.e);
  assert.strictEqual(count(), 1);
  const w2 = await writeAndEvent(() => adj({checkOutMs: KST_MID(25) + 15 * H, workHours: 5, status: 'early_leave'}));
  assert.ok(w2.r.ok, res(w2.r));
  await fire(w2.e);
  assert.strictEqual(count(), 1);
});

test('L6 초기화(BatchReset) — 출근 제거 = 적용 1건 취소', async () => {
  fixture();
  const w = await writeAndEvent(() => ci({checkInMs: KST_MID(25) + 9.5 * H}));
  await fire(w.e);
  const w2 = await writeAndEvent(() => go(X.callableBatchResetAttendance, {businessId: 'b1', attendanceIds: [ATT]}));
  assert.ok(w2.r.ok, res(w2.r));
  await fire(w2.e);
  assert.strictEqual(count(), 0);
  assert.strictEqual(led().applied, false);
});

test('L7 물리 삭제 — 원장으로 취소 1회만(삭제 이벤트 중복 전달에도)', async () => {
  fixture();
  const w = await writeAndEvent(() => ci({checkInMs: KST_MID(25) + 9.5 * H}));
  await fire(w.e);
  const w2 = await writeAndEvent(async () => F.del(P));
  await fire(w2.e); await fire(w2.e);
  assert.strictEqual(count(), 0);
  assert.strictEqual(led().applied, false);
  // 정시→지각 증가 전 사용자 횟수가 이미 있으면 그 값에서 1만 줄었는지(과감소 0)
  fixture();
  F.put('users/w1', {role: 'USER', accountStatus: 'active', lateCount: 3, recentLateCount: 3, lateDates: []});
  const w3 = await writeAndEvent(() => ci({checkInMs: KST_MID(25) + 9.5 * H}));
  await fire(w3.e);
  assert.strictEqual(count(), 4);
  const w4 = await writeAndEvent(async () => F.del(P));
  await fire(w4.e); await fire(w4.e);
  assert.strictEqual(count(), 3);
});

test('L8 범위 밖 — 근로자 직접 출근(추적 표시 없음) 지각 근태는 세지 않는다', async () => {
  fixture();
  const b = ghost(P);
  F.put(P, {applicationId: 'a1', userId: 'w1', businessId: 'b1', workDate: new Ts(KST_MID(25)), checkIn: new Ts(KST_MID(25) + 9.5 * H),
    status: 'late', checkInMethod: 'gps', wageStatus: 'pending'});
  await fire(ev(b, await snapOf(P)));
  assert.strictEqual(count(), 0);
  assert.strictEqual(led(), undefined, '원장도 만들지 않는다');
});

test('L9 범위 밖 — 직접 출근 지각 근태를 관리자가 다른 지각/정시로 정정해도 새로 세지 않는다(예전 앱 동작과 같음)', async () => {
  fixture({}, {checkIn: new Ts(KST_MID(25) + 9.5 * H), status: 'late', checkInMethod: 'gps'});
  let w = await writeAndEvent(() => adj({checkInMs: KST_MID(25) + 10 * H, status: 'late'}));
  assert.ok(w.r.ok, res(w.r));
  await fire(w.e);
  assert.strictEqual(count(), 0);
  w = await writeAndEvent(() => adj({checkInMs: KST_MID(25) + 9 * H}));
  await fire(w.e);
  assert.strictEqual(count(), 0, '적용된 적 없는 지각은 취소하지 않는다(음수 0)');
  // 반대로 정시 직접 출근을 지각으로 정정하면 그때부터 센다
  fixture({}, {checkIn: new Ts(KST_MID(25) + 9 * H), status: 'present', checkInMethod: 'gps'});
  w = await writeAndEvent(() => adj({checkInMs: KST_MID(25) + 9.5 * H, status: 'late'}));
  await fire(w.e);
  assert.strictEqual(count(), 1);
});

test('L10 구 앱 callable — mode 와 무관하게 저장 상태로(정시에 late → 0 · 지각 적용 뒤 late_canceled → 유지) · 트리거와 겹쳐도 1회', async () => {
  fixture();
  let w = await writeAndEvent(() => ci({checkInMs: KST_MID(25) + 9 * H}));
  await fire(w.e);
  let o = await go(X.callableReportLate, {userId: 'w1', businessId: 'b1', mode: 'late', attendanceId: ATT});
  assert.ok(o.ok, res(o));
  assert.strictEqual(count(), 0, '구 앱 late 가 정시 근태를 지각으로 뒤집지 않는다');
  fixture();
  w = await writeAndEvent(() => ci({checkInMs: KST_MID(25) + 9.5 * H}));
  o = await go(X.callableReportLate, {userId: 'w1', businessId: 'b1', mode: 'late', attendanceId: ATT}); // 트리거보다 먼저 도착
  assert.ok(o.ok && o.r.applied === true, res(o));
  await fire(w.e); // 늦게 온 트리거
  assert.strictEqual(count(), 1, '동시·역순 = 1회');
  o = await go(X.callableReportLate, {userId: 'w1', businessId: 'b1', mode: 'late_canceled', attendanceId: ATT});
  assert.ok(o.ok, res(o));
  assert.strictEqual(count(), 1, '늦은 late_canceled 가 지각 근태를 뒤집지 않는다');
  // 권한·소유권 검증 유지
  o = await go(X.callableReportLate, {userId: 'w2', businessId: 'b1', mode: 'late', attendanceId: ATT});
  assert.ok(!o.ok, '다른 근로자 id = 거절');
  o = await go(X.callableReportLate, {userId: 'w1', businessId: 'b1', mode: 'late'});
  assert.ok(!o.ok && o.e.code === 'invalid-argument', 'attendanceId 필수');
});

test('L11 부분 실패 — 서버가 건너뛴 건(근로자 불일치)은 추적·증감 0', async () => {
  fixture();
  const {r} = await writeAndEvent(() => ci({checkInMs: KST_MID(25) + 9.5 * H, userId: 'other'}));
  assert.ok(r.ok && r.r.failed === 1, res(r));
  assert.strictEqual(led(), undefined);
  assert.strictEqual(count(), 0);
  // 급여 확정 근태는 정정이 건너뛰어진다 — 저장이 그대로면 증감 0
  fixture({}, {checkIn: new Ts(KST_MID(25) + 9 * H), status: 'present', wageStatus: 'confirmed'});
  const w = await writeAndEvent(() => adj({checkInMs: KST_MID(25) + 10 * H, status: 'late'}));
  assert.ok(w.r.ok && w.r.r.processed === 0, res(w.r));
  await fire(w.e);
  assert.strictEqual(count(), 0);
  assert.strictEqual(led(), undefined);
});

test('L12 밤샘 — 22:00 시작 근무에 같은 근무일 00:30 으로 기록된 출근 = 다음 날 지각 · 21:55 = 정시', async () => {
  fixture({startTime: '22:00', endTime: '06:00'});
  let w = await writeAndEvent(() => ci({checkInMs: KST_MID(25) + 21 * H + 55 * M}));
  assert.ok(w.r.ok && w.r.r.processed === 1, res(w.r));
  await fire(w.e);
  assert.strictEqual(count(), 0);
  w = await writeAndEvent(() => adj({checkInMs: KST_MID(25) + 30 * M, status: 'late'}));
  assert.ok(w.r.ok && w.r.r.processed === 1, res(w.r));
  await fire(w.e);
  assert.strictEqual(count(), 1);
});

test('L13 옛 표식만 있는 근태(원장 없음 · latePenaltyApplied) — 초기화 때 1건 취소 · 날짜 제거', async () => {
  const lt = new Ts(KST_MID(25) + 10 * H);
  fixture({}, {checkIn: new Ts(KST_MID(25) + 9.5 * H), status: 'late', latePenaltyApplied: true, latePenaltyTimestamp: lt});
  F.put('users/w1', {role: 'USER', accountStatus: 'active', lateCount: 2, recentLateCount: 2, lateDates: [lt, new Ts(KST_MID(20))]});
  const w = await writeAndEvent(() => go(X.callableBatchResetAttendance, {businessId: 'b1', attendanceIds: [ATT]}));
  await fire(w.e);
  assert.strictEqual(count(), 1);
  assert.strictEqual(user().lateDates.length, 1);
  await fire(w.e);
  assert.strictEqual(count(), 1, '원장이 생겨 재전달에도 1회');
});

test('L14 약속 시작을 모르면 증감하지 않는다(모름을 지각으로 접지 않음)', async () => {
  fixture({}, {checkIn: new Ts(KST_MID(25) + 9.5 * H), status: 'late'});
  F.put(`late_sync_ledger/${ATT}`, {tracked: true, userId: 'w1', attendanceId: ATT});
  F.put('applications/a1', Object.assign(F.get('applications/a1'), {startTime: null}));
  const b = await snapOf(P);
  F.put(P, Object.assign(F.get(P), {checkIn: new Ts(KST_MID(25) + 10 * H)}));
  await fire(ev(b, await snapOf(P)));
  assert.strictEqual(count(), 0);
});
