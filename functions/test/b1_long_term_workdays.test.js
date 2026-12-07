'use strict';
/**
 * [B1 · 개념 지도 판정 §2 · 2026-12-07] 서버 홈 미마감 집계·Queue 날짜 펼치기 = longTermEligibleOnDay 하나.
 *
 *   실행: cd functions && npm run build && node test/b1_long_term_workdays.test.js
 *
 *   B1-01 공유 사례 표(test/fixtures/long_term_day_cases.json) — longTermEligibleOnDay 가 표의 이유 코드와 같다
 *         (같은 표를 앱 LongTermDay.verdict 가 test/long_term_day_shared_cases_test.dart 에서 읽는다).
 *   B1-02 longTermWorkDayNumsThrough — 표의 각 사례 날짜가 펼친 목록에 있는가 = ELIGIBLE 인가(전 사례).
 *   B1-03 펼치기 경계 — NO_END 빈 목록 · 빈 요일은 명시 추가근무만 · 추가 > 휴무 · 상한(어제) · 3650일 초과 throw.
 *   B1-04 srvHomeUnclosed·srvUnclosedQueueForBiz(원문 폐포 + 가짜 저장소) — NO_END/빈 요일/추가+휴무 같은 날이
 *         두 집계에서 같은 날짜 집합으로 나온다(예전 사본: 열린 계약은 어제까지 · 휴무 우선).
 *   B1-05 구조 — admin_home.ts 에 옛 사본(휴무 우선 식 · 요일 표 · srvLongTermEffectiveStart)이 없다.
 */
process.env.TZ = 'UTC';
const {test} = require('node:test');
const assert = require('assert');
const fs = require('fs');
const path = require('path');
const M = require('../lib/commitment_dates');
const W = require('../lib/long_term_workdays');
const {createFakeFirestore} = require('./consent_r4d_fakestore');
const {loadIndexClosure} = require('./auth_kakao_index_harness');

const TABLE = JSON.parse(fs.readFileSync(
  path.join(__dirname, '..', '..', 'test', 'fixtures', 'long_term_day_cases.json'), 'utf8'));

const H = 3600 * 1000; const DAY = 24 * H; const KST = 9 * H;
/** 'YYYY-MM-DD' 또는 'YYYY-MM-DDTHH:MM'(KST 벽시계) → epoch ms */
function kstMs(s) {
  const m = /^(\d{4})-(\d{2})-(\d{2})(?:T(\d{2}):(\d{2}))?$/.exec(s);
  assert.ok(m, 'bad date ' + s);
  return Date.UTC(+m[1], +m[2] - 1, +m[3], +(m[4] || 0), +(m[5] || 0)) - KST;
}
const dayNum = (s) => Number(s.slice(0, 10).replace(/-/g, ''));
const DATE_KEYS = ['workDate', 'workEndDate', 'desiredStartDate', 'confirmedAt', 'actualResignDate'];

/** 표의 app(+base) → 지원서 데이터(Ts 생성기 주입). */
function appOf(c, mkTs) {
  const raw = Object.assign({}, TABLE.base, c.app);
  const out = {type: 'long_term'};
  for (const [k, v] of Object.entries(raw)) {
    if (v === null) continue;
    if (DATE_KEYS.includes(k)) out[k] = mkTs(kstMs(v));
    else if (k === 'extraWorkDates' || k === 'leaveDates') out[k] = v.map((x) => mkTs(kstMs(x)));
    else out[k] = v;
  }
  return out;
}
const plainTs = (ms) => ({toDate: () => new Date(ms), toMillis: () => ms});

test('B1-01 공유 사례 표 = longTermEligibleOnDay 이유 코드', () => {
  assert.ok(TABLE.cases.length >= 20, '사례 수 ' + TABLE.cases.length);
  for (const c of TABLE.cases) {
    const r = M.longTermEligibleOnDay(appOf(c, plainTs), dayNum(c.day), M.weekdayOfDayNum(dayNum(c.day)));
    assert.strictEqual(r.reason, c.reason, c.id);
    assert.strictEqual(r.eligible, c.reason === 'ELIGIBLE', c.id);
  }
});

test('B1-02 펼친 목록의 포함 여부 = 표의 ELIGIBLE(전 사례)', () => {
  for (const c of TABLE.cases) {
    const days = W.longTermWorkDayNumsThrough(appOf(c, plainTs), 20991231, 'case');
    assert.strictEqual(days.includes(dayNum(c.day)), c.reason === 'ELIGIBLE', c.id);
  }
});

test('B1-03 펼치기 경계 — NO_END · 빈 요일 · 추가>휴무 · 어제 상한 · 상한 초과', () => {
  const base = (o) => appOf({app: o}, plainTs);
  // 기본: 10/1~11/30 토요일
  assert.deepStrictEqual(W.longTermWorkDayNumsThrough(base({}), 20261031, 'x'),
    [20261003, 20261010, 20261017, 20261024, 20261031]);
  assert.deepStrictEqual(W.longTermWorkDayNumsThrough(base({}), 20261016, 'x'), [20261003, 20261010], '어제 상한 포함');
  assert.deepStrictEqual(W.longTermWorkDayNumsThrough(base({workEndDate: null}), 20261031, 'x'), [], 'NO_END = 펼치지 않음');
  assert.deepStrictEqual(W.longTermWorkDayNumsThrough(base({workDays: []}), 20261031, 'x'), [], '빈 요일');
  assert.deepStrictEqual(W.longTermWorkDayNumsThrough(base({workDays: [], extraWorkDates: ['2026-10-07']}), 20261031, 'x'),
    [20261007], '빈 요일 + 명시 추가근무');
  assert.deepStrictEqual(W.longTermWorkDayNumsThrough(
    base({extraWorkDates: ['2026-10-10'], leaveDates: ['2026-10-10', '2026-10-17']}), 20261020, 'x'),
  [20261003, 20261010], '같은 날 추가+휴무 = 근무 · 휴무만 = 제외');
  assert.deepStrictEqual(W.longTermWorkDayNumsThrough(base({workDate: null}), 20261031, 'x'), [], '시작 모름');
  assert.throws(() => W.longTermWorkDayNumsThrough(
    base({workDate: '2010-01-01', workEndDate: '2030-01-01', workDays: ['월']}), 20261130, '[unclosed] b/a'),
  /\[unclosed\] b\/a 날짜 범위가 3650일을 초과/);
  assert.strictEqual(W.kstMidnightMsOfDayNum(20261207), kstMs('2026-12-07'));
});

// ── B1-04 원문 폐포 ─────────────────────────────────────────────────────────
class HttpsError extends Error {
  constructor(code, message, details) { super(message); this.code = code; this.details = details; }
}
const TODAY = kstMs('2026-10-20');
const RealDate = Date;
const F = createFakeFirestore({now: () => TODAY + 10 * H});
const {exports: X} = loadIndexClosure(['srvHomeUnclosed', 'srvUnclosedQueueForBiz'], F,
  {HttpsError, console: {log() {}, info() {}, warn() {}, error() {}, debug() {}}});

test('B1-04 Home·Queue 가 같은 공용 판정 — NO_END/빈 요일/추가+휴무', async () => {
  F.reset();
  const put = (id, o) => F.put('applications/' + id,
    Object.assign({businessId: 'bB1', status: 'CONFIRMED'}, appOf({app: o}, (ms) => new F.Ts(ms))));
  put('A', {extraWorkDates: ['2026-10-10'], leaveDates: ['2026-10-10', '2026-10-17']}); // 10/3 · 10/10
  put('N', {workEndDate: null}); // NO_END → 0
  put('E', {workDays: []}); // 빈 요일 → 0
  put('X', {workDays: [], extraWorkDates: ['2026-10-07']}); // 10/7
  const home = await X.srvHomeUnclosed('bB1', new RealDate(TODAY));
  assert.deepStrictEqual(home, {count: 3, oldestDate: '2026-10-03'});
  const rows = await X.srvUnclosedQueueForBiz('bB1', new RealDate(TODAY), TODAY, '사업장');
  const byDate = Object.fromEntries(rows.map((r) => [r.workDateStr, r.totalConfirmed]));
  assert.deepStrictEqual(byDate, {'2026-10-03': 1, '2026-10-07': 1, '2026-10-10': 1});
  // 마감된 날은 빠진다(close 조건 그대로)
  F.put('attendance/A_20261003', {wageStatus: 'confirmed'});
  assert.deepStrictEqual(await X.srvHomeUnclosed('bB1', new RealDate(TODAY)), {count: 2, oldestDate: '2026-10-07'});
});

test('B1-05 구조 — admin_home.ts 옛 사본 0 · 공용 함수 두 곳', () => {
  const src = fs.readFileSync(path.join(__dirname, '..', 'src', 'read_bundle', 'admin_home.ts'), 'utf8');
  assert.ok(!/isLeave\s*&&\s*\(isWorkDay/.test(src), '휴무 우선 사본');
  assert.ok(!src.includes('KR_DAYS'), '요일 표 사본');
  assert.ok(!src.includes('function srvLongTermEffectiveStart('), '시작일 사본');
  assert.strictEqual((src.match(/longTermWorkDayNumsThrough\(d, yesterdayNum/g) || []).length, 2, 'Home + Queue');
});
