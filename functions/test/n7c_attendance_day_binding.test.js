'use strict';
/**
 * [N7C · 판정303r C 분리] 근태 id 경로의 문서·요청·실제 punch ↔ 근무일 결속만(날짜 · 야간 단기 예외 보존). (n7s 시험의 후속 — 정책 확장 셀 교체)
 * [N7S · D296-ATT-01 서버] 근태 id 로 고르는 관리자 경로를 그 문서의 근무일·지원서·근로자에 묶는다.
 *   DEV 재현 꼴: 장기 P4(매일 17:00–17:30) · 11/30 자동 노쇼 근태 · 12-01 17:00 일괄 출근이 11/30 문서로 들어감.
 *   N7S_EXPECT_OLD=1 이면 이전 원문(23972905 이전 = 결속 없음)의 결함을 재현하는 쪽으로 기대를 뒤집는다.
 */
const {test} = require('node:test');
const assert = require('assert');
const {createFakeFirestore} = require('./consent_r4d_fakestore');
const {loadIndexClosure} = require('./auth_kakao_index_harness');

const OLD = process.env.N7S_EXPECT_OLD === '1';
const RealDate = Date;
const NOW = RealDate.UTC(2026, 11, 1, 9, 0); // KST 2026-12-01 18:00
const KST = 9 * 3600000;
const H = 3600000;
const MID = (m, d) => RealDate.UTC(2026, m - 1, d) - KST; // KST 자정
class FakeDate extends RealDate {
  constructor(...a) { if (a.length === 0) super(NOW); else super(...a); }
  static now() { return NOW; }
  // [시험 도구] 주입 Date 가 FakeDate 라 local 모듈(commitment_dates.asDate)의 `instanceof Date` 가 Ts.toDate() 의 실제 Date 를 거부한다 — 실제 Date 도 인정.
  static [Symbol.hasInstance](v) { return v instanceof RealDate; }
}
class HttpsError extends Error { constructor(code, message, details) { super(message); this.code = code; this.details = details; } }
const QCON = {}; for (const k of ['log', 'info', 'warn', 'error', 'debug']) QCON[k] = () => {};
const F = createFakeFirestore({now: () => NOW});
const {exports: X} = loadIndexClosure(['callableBatchCheckIn', 'callableBatchCheckOut', 'callableBatchAdjustAttendanceTime',
  'callableBatchSetNoShow'], F, {HttpsError, console: QCON, Date: FakeDate});
const Ts = F.Ts;
const go = async (fn, data) => { try { return {ok: true, r: await fn({data, auth: {uid: 'own1', token: {}}})}; } catch (e) { return {ok: false, e}; } };
const res = (o) => JSON.stringify(o.ok ? o.r : {err: o.e && o.e.message});
const P4 = 'AXnRcYAUw9EUze0VpOWu';
const A30 = `attendance/${P4}_20261130`;
const A01 = `attendance/${P4}_20261201`;
function base() {
  F.reset();
  F.put('users/own1', {role: 'BUSINESS_ADMIN', accountStatus: 'active', name: '사장', businessId: 'b1'});
  F.put('users/w1', {role: 'USER', accountStatus: 'active', name: '근로자'});
  F.put('users/w2', {role: 'USER', accountStatus: 'active', name: '다른'});
  F.put('businesses/b1', {name: '평택', ownerId: 'own1', adminIds: ['own1'], isApproved: true});
  F.put(`applications/${P4}`, {uid: 'w1', businessId: 'b1', status: 'CONFIRMED', type: 'long_term', toId: 'tL',
    startTime: '17:00', endTime: '17:30', selectedWorkType: '분류', wage: 12000, wageType: 'hourly',
    workDays: ['월', '화', '수', '목', '금', '토', '일'], workDate: new Ts(MID(11, 1)),
    desiredStartDate: new Ts(MID(11, 1)), workEndDate: new Ts(MID(12, 31))});
  F.put('applications/OTHER', {uid: 'w2', businessId: 'b1', status: 'CONFIRMED', type: 'short', startTime: '17:00', endTime: '17:30',
    selectedWorkType: '분류', wage: 12000, wageType: 'hourly', workDate: new Ts(MID(11, 30))});
}
const nsDoc = (o = {}) => Object.assign({applicationId: P4, userId: 'w1', businessId: 'b1', workDate: new Ts(MID(11, 30)),
  status: 'NO_SHOW', checkIn: null}, o);
const ci = (e) => go(X.callableBatchCheckIn, {businessId: 'b1', entries: [Object.assign({applicationId: P4, userId: 'w1',
  businessName: '평택', workType: '분류', status: 'present'}, e)]});

test('C1 [DEV 재현] 12-01 출근(17:00)을 11/30 근태 id 로 — attendanceDayMismatch · 11/30 문서 그대로', async () => {
  base(); F.put(A30, nsDoc());
  const o = await ci({attendanceId: `${P4}_20261130`, workDateMs: MID(12, 1), checkInMs: MID(12, 1) + 17 * H});
  const d = F.get(A30);
  if (OLD) { assert.ok(d.checkIn && d.checkIn.toMillis() === MID(12, 1) + 17 * H, '재현: 11/30 문서에 12-01 출근 ' + res(o)); return; }
  assert.ok(res(o).includes('attendanceDayMismatch'), res(o));
  assert.strictEqual(d.checkIn, null);
  assert.strictEqual(d.status, 'NO_SHOW');
});

test('C2 요청 근무일을 11/30 으로 맞춰도 출근 punch 가 다음날(12-01 · 자정 넘지 않는 근무)이면 attendanceDayMismatch', async () => {
  base(); F.put(A30, nsDoc());
  const o = await ci({attendanceId: `${P4}_20261130`, workDateMs: MID(11, 30), checkInMs: MID(12, 1) + 17 * H});
  if (OLD) { assert.ok(F.get(A30).checkIn, '재현: 기록됨 ' + res(o)); return; }
  assert.ok(res(o).includes('attendanceDayMismatch'), res(o));
  assert.strictEqual(F.get(A30).checkIn, null);
});

test('C3 다른 지원서의 근태 id — ownerMismatch', async () => {
  base(); F.put('attendance/OTHER_20261201', {applicationId: 'OTHER', userId: 'w2', businessId: 'b1', workDate: new Ts(MID(12, 1)), status: 'scheduled', checkIn: null});
  const o = await ci({attendanceId: 'OTHER_20261201', workDateMs: MID(12, 1), checkInMs: MID(12, 1) + 17 * H});
  if (OLD) { assert.ok(F.get('attendance/OTHER_20261201').checkIn, '재현: 남의 근태에 기록 ' + res(o)); return; }
  assert.ok(res(o).includes('ownerMismatch'), res(o));
  assert.strictEqual(F.get('attendance/OTHER_20261201').checkIn, null);
});

test('C4 양성 — 오늘(12-01) 근태 id + 같은 근무일 · 17:00 → 기록', async () => {
  base(); F.put(A01, nsDoc({workDate: new Ts(MID(12, 1)), status: 'scheduled'}));
  const o = await ci({attendanceId: `${P4}_20261201`, workDateMs: MID(12, 1), checkInMs: MID(12, 1) + 17 * H});
  assert.ok(o.ok && o.r.processed === 1, res(o));
  assert.strictEqual(F.get(A01).checkIn.toMillis(), MID(12, 1) + 17 * H);
});

test('C5 양성 — 근태 id 없이(신규 경로) 12-01 출근 → 12-01 문서 생성 · 11/30 문서 무변경', async () => {
  base(); F.put(A30, nsDoc());
  const o = await ci({workDateMs: MID(12, 1), checkInMs: MID(12, 1) + 17 * H});
  assert.ok(o.ok && o.r.processed === 1, res(o));
  assert.ok(F.get(A01) && F.get(A01).checkIn.toMillis() === MID(12, 1) + 17 * H);
  assert.strictEqual(F.get(A30).status, 'NO_SHOW');
});

test('C6 신규 경로도 다음날 punch 는 attendanceDayMismatch(11/30 근무일 · 12-01 시각)', async () => {
  base();
  const o = await ci({workDateMs: MID(11, 30), checkInMs: MID(12, 1) + 17 * H});
  if (OLD) { assert.ok(F.get(A30) && F.get(A30).checkIn, '재현: 11/30 근태 생성 ' + res(o)); return; }
  assert.ok(res(o).includes('attendanceDayMismatch'), res(o));
  assert.strictEqual(F.get(A30), undefined);
});

function nightShort() {
  F.put('applications/NGT', {uid: 'w1', businessId: 'b1', status: 'CONFIRMED', type: 'short', startTime: '23:00', endTime: '06:00',
    selectedWorkType: '분류', wage: 12000, wageType: 'hourly', workDate: new Ts(MID(11, 30))});
}
test('C7 야간 단기(11/30 23:00–06:00) — 23:05 출근(id 경로) · 다음날 06:10 퇴근 유지', async () => {
  base(); nightShort();
  F.put('attendance/NGT_20261130', {applicationId: 'NGT', userId: 'w1', businessId: 'b1', workDate: new Ts(MID(11, 30)), status: 'scheduled', checkIn: null});
  const o = await go(X.callableBatchCheckIn, {businessId: 'b1', entries: [{applicationId: 'NGT', userId: 'w1', businessName: '평택',
    workType: '분류', status: 'present', attendanceId: 'NGT_20261130', workDateMs: MID(11, 30), checkInMs: MID(11, 30) + 23 * H + 5 * 60000}]});
  assert.ok(o.ok && o.r.processed === 1, res(o));
  const out = await go(X.callableBatchCheckOut, {businessId: 'b1', entries: [{attendanceId: 'NGT_20261130',
    checkOutMs: MID(12, 1) + 6 * H + 10 * 60000, workHours: 7, status: 'present', resetWageDetail: false}]});
  assert.ok(out.ok && out.r.processed === 1, res(out));
  assert.strictEqual(F.get('attendance/NGT_20261130').checkOut.toMillis(), MID(12, 1) + 6 * H + 10 * 60000);
});

test('C8 퇴근 — 11/30 근태에 12-02 퇴근(근무일+2) → attendanceDayMismatch(두 갈래) · 12-01 17:30(경과 24.5h)은 처리(경과 상한 없음 · C 분리)', async () => {
  for (const reset of [false, true]) {
    base(); F.put(A30, nsDoc({status: 'present', checkIn: new Ts(MID(11, 30) + 17 * H), wageStatus: 'pending'}));
    const o = await go(X.callableBatchCheckOut, {businessId: 'b1', entries: [{attendanceId: `${P4}_20261130`,
      checkOutMs: MID(12, 2) + 9 * H, workHours: 0.5, status: 'present', resetWageDetail: reset}]});
    if (OLD) { assert.ok(F.get(A30).checkOut, '재현: 이틀 뒤 퇴근 기록 ' + res(o)); continue; }
    assert.ok(res(o).includes('attendanceDayMismatch'), res(o));
    assert.strictEqual(F.get(A30).checkOut, undefined);
    const o2 = await go(X.callableBatchCheckOut, {businessId: 'b1', entries: [{attendanceId: `${P4}_20261130`,
      checkOutMs: MID(12, 1) + 17.5 * H, workHours: 0.5, status: 'present', resetWageDetail: reset}]});
    assert.ok(o2.ok && o2.r.processed === 1, res(o2));
  }
});

test('C9 시간 조정 — 11/30 근태에 12-01 17:00 출근 시각 → 건너뜀 · 11/30 17:05 → 반영', async () => {
  base(); F.put(A30, nsDoc({status: 'present', checkIn: new Ts(MID(11, 30) + 17 * H), checkOut: new Ts(MID(11, 30) + 17.5 * H), wageStatus: 'pending'}));
  const adj = (ms) => go(X.callableBatchAdjustAttendanceTime, {businessId: 'b1', entries: [{attendanceId: `${P4}_20261130`,
    checkInMs: ms, status: 'present', resetWageDetail: false, reason: '정정'}]});
  const o = await adj(MID(12, 1) + 17 * H);
  if (OLD) { assert.strictEqual(F.get(A30).checkIn.toMillis(), MID(12, 1) + 17 * H, '재현: 다른 날 시각으로 정정 ' + res(o)); return; }
  assert.ok(o.ok && o.r.skipped.includes(`${P4}_20261130`), res(o));
  assert.strictEqual(F.get(A30).checkIn.toMillis(), MID(11, 30) + 17 * H);
  const o2 = await adj(MID(11, 30) + 17 * H + 5 * 60000);
  assert.ok(o2.ok && o2.r.processed === 1, res(o2));
  assert.strictEqual(F.get(A30).checkIn.toMillis(), MID(11, 30) + 17 * H + 5 * 60000);
});

test('C10 노쇼 확정 — 11/30 근태 id 에 요청 근무일 12-01 → 건너뜀(11/30 문서 무변경)', async () => {
  base(); F.put(A30, nsDoc({status: 'scheduled', wageStatus: 'pending'}));
  const o = await go(X.callableBatchSetNoShow, {businessId: 'b1', entries: [{attendanceId: `${P4}_20261130`, applicationId: P4,
    workDateMs: MID(12, 1), userId: 'w1', businessName: '평택', workType: '분류'}]});
  if (OLD) { assert.strictEqual(F.get(A30).status, 'NO_SHOW', '재현: 다른 날 근태를 노쇼로 ' + res(o)); return; }
  assert.strictEqual(F.get(A30).status, 'scheduled', res(o));
});

test('C11 노쇼 확정 양성 — 같은 근무일(11/30) → NO_SHOW', async () => {
  base(); F.put(A30, nsDoc({status: 'scheduled', wageStatus: 'pending'}));
  const o = await go(X.callableBatchSetNoShow, {businessId: 'b1', entries: [{attendanceId: `${P4}_20261130`, applicationId: P4,
    workDateMs: MID(11, 30), userId: 'w1', businessName: '평택', workType: '분류'}]});
  assert.strictEqual(F.get(A30).status, 'NO_SHOW', res(o));
});

// ── [N7C · 판정303r C] 정책 확장 분리 — 아래는 예전(N7S)에는 막혔고 이제는 다시 처리되는 사실 기록들 ──
test('C12 같은 날 약속 종료 뒤 출근 기록(17:31 · 종료 17:30) — 처리(afterShiftEnd 분리)', async () => {
  base(); F.put(A30, nsDoc({status: 'scheduled'}));
  const o = await ci({attendanceId: `${P4}_20261130`, workDateMs: MID(11, 30), checkInMs: MID(11, 30) + 17.5 * H + 60000});
  assert.ok(o.ok && o.r.processed === 1, res(o));
});

test('C13 정정 — 같은 날 종료 뒤 17:40 출근 정정 처리 · 자정 넘는 00:20 근무의 전날 23:40 정정 처리(약속창 분리)', async () => {
  base(); F.put(A30, nsDoc({status: 'present', checkIn: new Ts(MID(11, 30) + 17 * H), checkOut: new Ts(MID(11, 30) + 18 * H), wageStatus: 'pending'}));
  const a1 = await go(X.callableBatchAdjustAttendanceTime, {businessId: 'b1', entries: [{attendanceId: `${P4}_20261130`,
    checkInMs: MID(11, 30) + 17 * H + 40 * 60000, status: 'present', resetWageDetail: false, reason: '정정'}]});
  assert.ok(a1.ok && a1.r.processed === 1, res(a1));
  F.put('applications/N20', {uid: 'w1', businessId: 'b1', status: 'CONFIRMED', type: 'short', startTime: '00:20', endTime: '04:00',
    selectedWorkType: '분류', wage: 12000, wageType: 'hourly', workDate: new Ts(MID(11, 30))});
  F.put('attendance/N20_20261130', {applicationId: 'N20', userId: 'w1', businessId: 'b1', workDate: new Ts(MID(11, 30)), status: 'present',
    checkIn: new Ts(MID(11, 30) + 20 * 60000), checkOut: new Ts(MID(11, 30) + 4 * H), wageStatus: 'pending'});
  const a2 = await go(X.callableBatchAdjustAttendanceTime, {businessId: 'b1', entries: [{attendanceId: 'N20_20261130',
    checkInMs: MID(11, 30) - 20 * 60000, status: 'present', resetWageDetail: false, reason: '정정'}]});
  assert.ok(a2.ok && a2.r.processed === 1, res(a2));
  assert.strictEqual(F.get('attendance/N20_20261130').checkIn.toMillis(), MID(11, 30) - 20 * 60000);
});

test('C14 야간 단기(11/30 23:00–06:00) — 다음날 00:10 늦은 출근 처리 · 다음날 07:00(종료 뒤) attendanceDayMismatch', async () => {
  base(); nightShort();
  F.put('attendance/NGT_20261130', {applicationId: 'NGT', userId: 'w1', businessId: 'b1', workDate: new Ts(MID(11, 30)), status: 'scheduled', checkIn: null});
  const late = (ms) => go(X.callableBatchCheckIn, {businessId: 'b1', entries: [{applicationId: 'NGT', userId: 'w1', businessName: '평택',
    workType: '분류', status: 'late', attendanceId: 'NGT_20261130', workDateMs: MID(11, 30), checkInMs: ms}]});
  const bad = await late(MID(12, 1) + 7 * H);
  assert.ok(res(bad).includes('attendanceDayMismatch'), res(bad));
  const ok = await late(MID(12, 1) + 10 * 60000);
  assert.ok(ok.ok && ok.r.processed === 1, res(ok));
});

test('C15 정정 — 야간 단기 다음날 00:10 출근 정정 처리 · 자정 넘지 않는 근무의 다음날 정정 건너뜀', async () => {
  base(); nightShort();
  F.put('attendance/NGT_20261130', {applicationId: 'NGT', userId: 'w1', businessId: 'b1', workDate: new Ts(MID(11, 30)), status: 'present',
    checkIn: new Ts(MID(11, 30) + 23 * H), checkOut: new Ts(MID(12, 1) + 6 * H), wageStatus: 'pending'});
  const o = await go(X.callableBatchAdjustAttendanceTime, {businessId: 'b1', entries: [{attendanceId: 'NGT_20261130',
    checkInMs: MID(12, 1) + 10 * 60000, status: 'late', resetWageDetail: false, reason: '정정'}]});
  assert.ok(o.ok && o.r.processed === 1, res(o));
  F.put(A30, nsDoc({status: 'present', checkIn: new Ts(MID(11, 30) + 17 * H), checkOut: new Ts(MID(11, 30) + 18 * H), wageStatus: 'pending'}));
  const o2 = await go(X.callableBatchAdjustAttendanceTime, {businessId: 'b1', entries: [{attendanceId: `${P4}_20261130`,
    checkInMs: MID(12, 1) + 10 * 60000, status: 'present', resetWageDetail: false, reason: '정정'}]});
  assert.ok(o2.ok && o2.r.skipped.includes(`${P4}_20261130`), res(o2));
});
