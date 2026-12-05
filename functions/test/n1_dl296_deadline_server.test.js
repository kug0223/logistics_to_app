'use strict';
/**
 * [N1 · D296-DL-01 서버] HOURS_BEFORE 슬롯 마감은 서버가 슬롯 날짜(KST)·업무 시작시각·공고 hoursBeforeStart 로 정한다.
 *   준비 시험(d296_dl01/tests/dl296_deadline_tz.test.js)을 넓혔다: 잘못된 입력 거절 정책 · 구앱 payload · 앱이 넣은 applicationDeadline 키 ·
 *   fresh 공고(단건 거래 안 재읽기) · 일괄 호출 시작 스냅샷 계약 · 월말/연말 handler 경로.
 *   N1_EXPECT_OLD=1 이면 이전 원문(2b9a24b0)이 앱 값을 그대로 저장하는 결함을 재현하는 쪽으로 기대를 뒤집는다(새 셀은 skip).
 */
const {test} = require('node:test');
const assert = require('assert');
const {createFakeFirestore} = require('./consent_r4d_fakestore');
const {loadIndexClosure} = require('./auth_kakao_index_harness');

const RealDate = Date;
const NOW = RealDate.UTC(2026, 10, 27, 21, 0);
class FakeDate extends RealDate {
  constructor(...a) { if (a.length === 0) super(NOW); else super(...a); }
  static now() { return NOW; }
}
class HttpsError extends Error { constructor(c, m, d) { super(m); this.code = c; this.details = d; } }
const Q = {}; for (const k of ['log', 'info', 'warn', 'error', 'debug']) Q[k] = () => {};
const F = createFakeFirestore({now: () => NOW});
const OLD = process.env.N1_EXPECT_OLD === '1';
let X;
try {
  X = loadIndexClosure(['callableUpdateSlotWorkDetails', 'srvHoursBeforeDeadlineMs', 'kstDayKey'], F,
    {HttpsError, console: Q, Date: FakeDate}).exports;
} catch (_) {
  X = loadIndexClosure(['callableUpdateSlotWorkDetails'], F, {HttpsError, console: Q, Date: FakeDate}).exports;
}
const Ts = F.Ts;
const H = 3600000;
const iso = (ms) => (ms == null ? null : new RealDate(ms).toISOString());
const D29 = RealDate.UTC(2026, 10, 28, 15, 0); // 11-29 KST 자정
const D30 = RealDate.UTC(2026, 10, 29, 15, 0); // 11-30 KST 자정
const D1201 = RealDate.UTC(2026, 10, 30, 15, 0); // 12-01 KST 자정(월말 넘김)
const D0101 = RealDate.UTC(2026, 11, 31, 15, 0); // 2027-01-01 KST 자정(연말 넘김)
const RIGHT = {A29: RealDate.UTC(2026, 10, 28, 23, 0), B29: RealDate.UTC(2026, 10, 29, 2, 0),
  A30: RealDate.UTC(2026, 10, 29, 23, 0), B30: RealDate.UTC(2026, 10, 30, 2, 0)};
// 앱(edit_to_screen 단건·C7) 식을 기기 시간대로 흉내: DateTime.utc(local.y, local.m, local.d, h, m) - 9h - n h
function appDeadline(slotDateMs, hh, mm, hours, tzOffsetH) {
  const local = new RealDate(slotDateMs + tzOffsetH * H);
  return RealDate.UTC(local.getUTCFullYear(), local.getUTCMonth(), local.getUTCDate(), hh, mm) - 9 * H - hours * H;
}
const WD = (o) => Object.assign({workType: '포장', endTime: '18:00', requiredCount: 2, wage: 12000, wageType: 'hourly'}, o);
const SLOTS = [['d20261129', D29], ['d20261130', D30], ['d20261201', D1201], ['d20270101', D0101]];
function base(deadlineType = 'HOURS_BEFORE', extra = {}, slotOver = {}) {
  F.reset();
  F.hooks.afterGet = null;
  F.put('users/own1', {role: 'BUSINESS_ADMIN', accountStatus: 'active'});
  F.put('businesses/b1', {name: 'b', ownerId: 'own1', adminIds: ['own1'], isApproved: true});
  F.put('businesses/b1/workTypes/wt1', {name: '포장', isActive: true});
  F.put('businesses/b1/workTypes/wt2', {name: '분류', isActive: true});
  F.put('tos/t1', Object.assign({businessId: 'b1', status: 'ACTIVE', type: 'short', deadlineType, hoursBeforeStart: 2, totalRequired: 4, title: 'x'}, extra));
  for (const [id, dms] of SLOTS) {
    F.put(`tos/t1/slots/${id}`, Object.assign({status: 'open', editRevision: 1, date: new Ts(dms), confirmedCount: 0, pendingCount: 0,
      workDetails: [WD({wdId: 'wa', startTime: '10:00'}), WD({wdId: 'wb', workType: '분류', startTime: '13:00'})],
      workDetailCounts: {wa: {confirmedCount: 0, pendingCount: 0}, wb: {confirmedCount: 0, pendingCount: 0}}}, slotOver[id] || {}));
  }
}
const payload = (dms, tz, times = [[10, 0], [13, 0]]) => {
  const a = appDeadline(dms, times[0][0], times[0][1], 2, tz); const b = appDeadline(dms, times[1][0], times[1][1], 2, tz);
  const hhmm = (t) => `${String(t[0]).padStart(2, '0')}:${String(t[1]).padStart(2, '0')}`;
  return {wds: [WD({wdId: 'wa', startTime: hhmm(times[0]), applicationDeadlineMs: a}), WD({wdId: 'wb', workType: '분류', startTime: hhmm(times[1]), applicationDeadlineMs: b})],
    slot: Math.min(a, b)};
};
const call = (data) => X.callableUpdateSlotWorkDetails({auth: {uid: 'own1', token: {}}, data: Object.assign({toId: 't1', businessId: 'b1'}, data)});
const stored = (id, ta = '10:00', tb = '13:00') => {
  const s = F.get(`tos/t1/slots/${id}`);
  const dl = (w) => (w && w.applicationDeadline ? w.applicationDeadline.toMillis() : null);
  return {slot: s.applicationDeadline && s.applicationDeadline.toMillis ? s.applicationDeadline.toMillis() : null,
    a: dl(s.workDetails.find((w) => w.startTime === ta)), b: dl(s.workDetails.find((w) => w.startTime === tb)), rev: s.editRevision};
};
async function rejects(p) { try { await p; return null; } catch (e) { return e; } }

for (const [name, tz] of [['UTC 기기', 0], ['미국 UTC-8 기기', -8], ['KST 기기', 9]]) {
  test(`T1 단건 ${name} — 서버 값(28T23:00Z/29T02:00Z) · 슬롯 마감 = 가장 이른 업무`, async () => {
    base();
    const p = payload(D29, tz);
    await call({slotId: 'd20261129', expectedEditRevision: 1, workDetails: p.wds, applicationDeadlineMs: p.slot});
    const s = stored('d20261129');
    if (OLD) {
      assert.deepStrictEqual([iso(s.a), iso(s.b)], [iso(p.wds[0].applicationDeadlineMs), iso(p.wds[1].applicationDeadlineMs)], '재현: 앱 값 그대로');
      return;
    }
    assert.deepStrictEqual([iso(s.a), iso(s.b), iso(s.slot)], [iso(RIGHT.A29), iso(RIGHT.B29), iso(RIGHT.A29)]);
  });
}

test('T2 입력 전제 — UTC 기기 값은 정확히 하루 이르다', () => {
  const p = payload(D29, 0);
  assert.strictEqual(p.wds[0].applicationDeadlineMs, RIGHT.A29 - 24 * H);
});

test('T3 일괄(C7 꼴) UTC 기기 — 슬롯마다 자기 날짜', async () => {
  base();
  const p29 = payload(D29, 0); const p30 = payload(D30, 0);
  await call({batchUpdates: [
    {slotId: 'd20261129', expectedEditRevision: 1, workDetails: p29.wds, applicationDeadlineMs: p29.slot},
    {slotId: 'd20261130', expectedEditRevision: 1, workDetails: p30.wds, applicationDeadlineMs: p30.slot}]});
  const s29 = stored('d20261129'); const s30 = stored('d20261130');
  if (OLD) { assert.strictEqual(s29.a, p29.wds[0].applicationDeadlineMs, '재현'); return; }
  assert.deepStrictEqual([iso(s29.a), iso(s29.b), iso(s29.slot)], [iso(RIGHT.A29), iso(RIGHT.B29), iso(RIGHT.A29)]);
  assert.deepStrictEqual([iso(s30.a), iso(s30.b), iso(s30.slot)], [iso(RIGHT.A30), iso(RIGHT.B30), iso(RIGHT.A30)]);
});

test('T4 FIXED_TIME 공고 — 앱 값 유지(이 수리 범위 밖 · 음성)', async () => {
  base('FIXED_TIME');
  const fixed = RealDate.UTC(2026, 10, 28, 12, 0);
  await call({slotId: 'd20261129', expectedEditRevision: 1, applicationDeadlineMs: fixed,
    workDetails: [WD({wdId: 'wa', startTime: '10:00', applicationDeadlineMs: fixed}), WD({wdId: 'wb', workType: '분류', startTime: '13:00', applicationDeadlineMs: fixed})]});
  const s = stored('d20261129');
  assert.deepStrictEqual([s.a, s.b, s.slot], [fixed, fixed, fixed]);
});

test('T5 hoursBeforeStart 3 · 없는 값(기본 2)', async (t) => {
  if (OLD) { t.skip(); return; }
  base('HOURS_BEFORE', {hoursBeforeStart: 3});
  const p = payload(D29, 0);
  await call({slotId: 'd20261129', expectedEditRevision: 1, workDetails: p.wds, applicationDeadlineMs: p.slot});
  assert.strictEqual(iso(stored('d20261129').a), iso(RealDate.UTC(2026, 10, 28, 22, 0)));
  base('HOURS_BEFORE', {hoursBeforeStart: null});
  await call({slotId: 'd20261129', expectedEditRevision: 1, workDetails: p.wds, applicationDeadlineMs: p.slot});
  assert.strictEqual(iso(stored('d20261129').a), iso(RIGHT.A29));
});

test('T6 공용 식 경계 — 자정 넘김 · 월말 · 연말 · 잘못된 시각 null', (t) => {
  if (OLD) { t.skip(); return; }
  assert.strictEqual(iso(X.srvHoursBeforeDeadlineMs('2026-11-29', '00:30', 2)), '2026-11-28T13:30:00.000Z');
  assert.strictEqual(iso(X.srvHoursBeforeDeadlineMs('2026-12-01', '01:00', 3)), '2026-11-30T13:00:00.000Z');
  assert.strictEqual(X.kstDayKey(D0101), '2027-01-01');
  for (const bad of ['24:00', '9:60', 'x', '', null, 900, '09:00:00']) {
    assert.strictEqual(X.srvHoursBeforeDeadlineMs('2026-11-29', bad, 2), null, String(bad));
  }
});

test('T7 업무 순서가 늦은 것부터여도 슬롯 마감 = 가장 이른 업무', async (t) => {
  if (OLD) { t.skip(); return; }
  base();
  const p = payload(D29, 0);
  await call({slotId: 'd20261129', expectedEditRevision: 1, workDetails: [p.wds[1], p.wds[0]], applicationDeadlineMs: p.slot});
  assert.strictEqual(iso(stored('d20261129').slot), iso(RIGHT.A29));
});

test('T8 handler 월말·연말 — 12-01 01:00(3h) · 2027-01-01 00:30(2h), UTC 기기 값 무시', async (t) => {
  if (OLD) { t.skip(); return; }
  base('HOURS_BEFORE', {hoursBeforeStart: 3});
  const p = payload(D1201, 0, [[1, 0], [13, 0]]);
  await call({slotId: 'd20261201', expectedEditRevision: 1, workDetails: p.wds, applicationDeadlineMs: p.slot});
  assert.strictEqual(iso(stored('d20261201', '01:00').a), '2026-11-30T13:00:00.000Z');
  base();
  const q = payload(D0101, 0, [[0, 30], [13, 0]]);
  await call({slotId: 'd20270101', expectedEditRevision: 1, workDetails: q.wds, applicationDeadlineMs: q.slot});
  const s = stored('d20270101', '00:30');
  assert.deepStrictEqual([iso(s.a), iso(s.slot)], ['2026-12-31T13:30:00.000Z', '2026-12-31T13:30:00.000Z']);
});

test('T9 구앱 payload — 마감 ms 없음 / 앱이 업무에 applicationDeadline 을 직접 넣음 → 서버 값', async (t) => {
  if (OLD) { t.skip(); return; }
  base();
  const p = payload(D29, 0);
  const noMs = p.wds.map((w) => { const c = Object.assign({}, w); delete c.applicationDeadlineMs; return c; });
  await call({slotId: 'd20261129', expectedEditRevision: 1, workDetails: noMs});
  let s = stored('d20261129');
  assert.deepStrictEqual([iso(s.a), iso(s.b), iso(s.slot)], [iso(RIGHT.A29), iso(RIGHT.B29), iso(RIGHT.A29)]);
  const forged = p.wds.map((w) => Object.assign({}, w, {applicationDeadline: new Ts(RealDate.UTC(2027, 0, 1))}));
  await call({slotId: 'd20261129', expectedEditRevision: 2, workDetails: forged, applicationDeadlineMs: RealDate.UTC(2027, 0, 1)});
  s = stored('d20261129');
  assert.deepStrictEqual([iso(s.a), iso(s.b), iso(s.slot)], [iso(RIGHT.A29), iso(RIGHT.B29), iso(RIGHT.A29)]);
});

test('T10 잘못된 시작시각 — 거절(WORK_START_TIME_INVALID) · 슬롯 무변경 (단건·일괄)', async (t) => {
  if (OLD) { t.skip(); return; }
  for (const bad of ['25:00', '9시', '10:60']) {
    base();
    const p = payload(D29, 0);
    p.wds[1] = Object.assign({}, p.wds[1], {startTime: bad});
    const e = await rejects(call({slotId: 'd20261129', expectedEditRevision: 1, workDetails: p.wds, applicationDeadlineMs: p.slot}));
    assert.ok(e && e.code === 'invalid-argument' && e.details && e.details.code === 'WORK_START_TIME_INVALID', `${bad}: ${e && e.message}`);
    assert.strictEqual(stored('d20261129').rev, 1, '쓰기 0');
    const e2 = await rejects(call({batchUpdates: [{slotId: 'd20261129', expectedEditRevision: 1, workDetails: p.wds, applicationDeadlineMs: p.slot}]}));
    assert.ok(e2 && e2.details && e2.details.code === 'WORK_START_TIME_INVALID');
    assert.strictEqual(stored('d20261129').rev, 1);
  }
});

test('T11 공고 hoursBeforeStart 범위 밖·숫자 아님 — 거절(DEADLINE_HOURS_INVALID) · 앱 값으로 되돌아가지 않음', async (t) => {
  if (OLD) { t.skip(); return; }
  for (const hb of [0, -1, 169, '2', NaN]) {
    base('HOURS_BEFORE', {hoursBeforeStart: hb});
    const p = payload(D29, 0);
    const e = await rejects(call({slotId: 'd20261129', expectedEditRevision: 1, workDetails: p.wds, applicationDeadlineMs: p.slot}));
    assert.ok(e && e.code === 'failed-precondition' && e.details && e.details.code === 'DEADLINE_HOURS_INVALID', `${String(hb)}: ${e && e.message}`);
    assert.strictEqual(stored('d20261129').rev, 1);
  }
});

test('T12 날짜 없는 슬롯 — 거절(SLOT_DATE_MISSING)', async (t) => {
  if (OLD) { t.skip(); return; }
  base('HOURS_BEFORE', {}, {d20261129: {date: null}});
  const p = payload(D29, 0);
  const e = await rejects(call({slotId: 'd20261129', expectedEditRevision: 1, workDetails: p.wds, applicationDeadlineMs: p.slot}));
  assert.ok(e && e.details && e.details.code === 'SLOT_DATE_MISSING', e && e.message);
});

test('T13 fresh 공고 — 단건: 호출 시작 뒤 공고 hoursBeforeStart 가 2→3 으로 바뀌면 거래가 읽은 3 으로 계산', async (t) => {
  if (OLD) { t.skip(); return; }
  base();
  let changed = false;
  F.hooks.afterGet = (p, txId) => {
    if (!changed && p === 'tos/t1' && !txId) { changed = true; F.put('tos/t1', Object.assign(F.get('tos/t1'), {hoursBeforeStart: 3})); }
  };
  const p = payload(D29, 0);
  await call({slotId: 'd20261129', expectedEditRevision: 1, workDetails: p.wds, applicationDeadlineMs: p.slot});
  F.hooks.afterGet = null;
  assert.ok(changed, '시험 전제: 바깥 읽기 뒤 변경');
  assert.strictEqual(iso(stored('d20261129').a), iso(RealDate.UTC(2026, 10, 28, 22, 0)), 'fresh 3시간 기준');
});

test('T14 일괄 계약 — 공고 설정은 호출 시작 스냅샷(슬롯 거래가 공고를 읽지 않음 · 경합 보장 범위 밖 명시)', async (t) => {
  if (OLD) { t.skip(); return; }
  base();
  let changed = false;
  F.hooks.afterGet = (p, txId) => {
    if (!changed && p === 'tos/t1' && !txId) { changed = true; F.put('tos/t1', Object.assign(F.get('tos/t1'), {hoursBeforeStart: 3})); }
  };
  const p = payload(D29, 0);
  await call({batchUpdates: [{slotId: 'd20261129', expectedEditRevision: 1, workDetails: p.wds, applicationDeadlineMs: p.slot}]});
  F.hooks.afterGet = null;
  assert.strictEqual(iso(stored('d20261129').a), iso(RIGHT.A29), '호출 시작 스냅샷(2시간)');
  const txToReads = F.W.reads.filter((r) => r.tx && r.kind === 'doc' && r.path === 'tos/t1');
  assert.strictEqual(txToReads.length, 0, '일괄 슬롯 거래는 공고를 읽지 않는다(기존 계약)');
});
