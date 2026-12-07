'use strict';
// 서버 런타임(Cloud Functions) = UTC 가정 — 이 프로세스만 UTC 로 고정(파일마다 별도 프로세스).
process.env.TZ = 'UTC';
/**
 * [12-07 PARITY1] 돈·날짜 parity 사례표 생성기 — test/fixtures/money_date_parity.json 을 만든다.
 *
 *   공제 골든(wage_deduction_golden)과 같은 방식: 사례 JSON 하나를 node 시험(functions/test/money_date_parity.test.js)과
 *   Dart 시험(test/money_date_parity_test.dart)이 함께 읽는다.
 *
 *   쓰는 법(functions 폴더에서 · 서버 런타임 = UTC 가정):
 *     1) npx tsc
 *     2) TZ=UTC node test/support/money_date_parity_gen.js                 → 서버 값 + 독립 기대값으로 사례표
 *     3) PARITY_DUMP=<경로> flutter test test/money_date_parity_test.dart   → 앱 값 덤프(시험은 실패해도 덤프는 남는다)
 *     4) TZ=UTC node test/support/money_date_parity_gen.js <덤프 경로>      → 앱≠서버(또는 ≠기대) 사례에 knownMismatch·app·server 를 적는다
 *
 *   기대값(expected):
 *     G1·G4·G9 = 이 파일의 독립 참조식(서버·앱 원문을 부르지 않는다) — 두 구현이 같이 틀리는 공동 오류도 잡는다.
 *     G3      = 서버 원문 결과(골든) · handChecked 사례만 손 계산 값.
 *   knownMismatch 사례는 expected 를 비우지 않는다(참조식 값) — 어느 쪽이 맞는지 추정의 근거로 남긴다.
 *
 *   이 파일은 측정 도구다. 서버·앱 로직을 바꾸지 않는다.
 */
const fs = require('fs');
const path = require('path');
const assert = require('assert');

const LIB = path.join(__dirname, '..', '..', 'lib');
const OUT = path.join(__dirname, '..', '..', '..', 'test', 'fixtures', 'money_date_parity.json');

if (new Date(2026, 0, 1).getTimezoneOffset() !== 0) {
  throw new Error('TZ=UTC 로 실행하세요 — 서버 지급 예정일 식은 UTC 런타임을 가정한다(DR-5 보류③).');
}

const FIN = require(path.join(LIB, 'wage', 'wage_finalize.js'));
const CS = require(path.join(LIB, 'attendance', 'checkin_self.js'));
const CI = require(path.join(LIB, 'attendance', 'checkin.js'));
const WC = require(path.join(LIB, 'wage', 'wage_calculate.js'));
const RN = require(path.join(LIB, 'contract', 'renewal.js'));
const K = require(path.join(LIB, 'common', 'kst.js'));

const MIN = 60000;
const HOUR = 60 * MIN;
const DAY = 24 * HOUR;
const KST = 9 * HOUR;
const pad = (n, w = 2) => String(n).padStart(w, '0');
/** KST 달력일 자정 instant(ms) — Firestore 근무일 저장 꼴. */
const kstMidnight = (y, m, d) => Date.UTC(y, m - 1, d) - KST;
/** KST 벽시계 → instant(ms). */
const kstAt = (y, m, d, hh, mm, ss = 0, ms = 0) => Date.UTC(y, m - 1, d, hh, mm, ss, ms) - KST;
/** instant → KST 'YYYY-MM-DD'. */
const kstYmd = (ms) => new Date(ms + KST).toISOString().slice(0, 10);
const ymdOfUtc = (ms) => new Date(ms).toISOString().slice(0, 10);
const hm = (min) => `${pad(Math.floor((((min % 1440) + 1440) % 1440) / 60))}:${pad((((min % 1440) + 1440) % 1440) % 60)}`;
const parseHm = (s) => { const [h, m] = s.split(':').map(Number); return h * 60 + m; };

// ─────────────────────────────────────────────────────────────────
// G1 출퇴근 반올림
// ─────────────────────────────────────────────────────────────────
// 앱 AttendanceRules.fromMap 하한·상한(독립 참조 · lib/models/core/business_model.dart:81-87)
const APP_RANGE = {earlyWindow: [0, 120], earlyArrivalUnit: [5, 60], lateGrace: [0, 30], lateUnit: [5, 60],
  lateWindow: [0, 60], overtimeUnit: [5, 30], earlyLeaveUnit: [5, 60]};
const DEF = {earlyWindow: 30, earlyArrivalUnit: 30, lateGrace: 5, lateUnit: 30, lateWindow: 30, overtimeUnit: 10, earlyLeaveUnit: 30};
/** 참조 규칙 — 저장 값이 앱 범위 안이면 그대로(서버 범위 ⊃ 앱 범위). 밖이면 정답이 정의되지 않는다(null). */
function refRules(raw) {
  const r = {};
  for (const k of Object.keys(DEF)) {
    const v = raw[k] === undefined ? DEF[k] : raw[k];
    const [lo, hi] = APP_RANGE[k];
    if (v < lo || v > hi) return null;
    r[k] = v;
  }
  return r;
}
/** 독립 참조: 정수 분 단위 반올림을 반복 덧셈으로(나눗셈 부호 규칙과 무관하게) 계산. */
function refRoundUp(x, u) { let r = 0; while (r < x) r += u; return r; } // x ≥ 0 → 가장 작은 u 배수 ≥ x
function refRoundDown(x, u) { let r = 0; while (r + u <= x) r += u; return r; } // x ≥ 0 → 가장 큰 u 배수 ≤ x
function refCheckin(offset, r) {
  if (offset < -r.earlyWindow) return {off: -refRoundDown(-offset, r.earlyArrivalUnit), flag: false};
  if (offset <= r.lateGrace) return {off: 0, flag: false};
  return {off: refRoundUp(offset, r.lateUnit), flag: true};
}
function refCheckout(offset, r) {
  if (offset > r.lateWindow) return {off: refRoundDown(offset, r.overtimeUnit), flag: false};
  if (offset >= 0) return {off: 0, flag: false};
  return {off: -refRoundUp(-offset, r.earlyLeaveUnit), flag: true};
}
/** 초 단위 차이 → 0 방향 절삭 분(앱 Duration.inMinutes · 서버 Math.trunc 와 같은 정의를 독립으로). */
const truncMin = (deltaMs) => (deltaMs < 0 ? -Math.floor(-deltaMs / MIN) : Math.floor(deltaMs / MIN));

function g1Cases() {
  const ruleSets = [];
  for (const u of [1, 5, 10, 15, 30]) {
    for (const g of [0, 5, 10]) {
      ruleSets.push({name: `u${u}g${g}`, raw: {earlyWindow: 30, earlyArrivalUnit: u, lateGrace: g, lateUnit: u,
        lateWindow: 30, overtimeUnit: Math.min(u, 30), earlyLeaveUnit: u}});
    }
  }
  ruleSets.push({name: 'empty', raw: {}});
  ruleSets.push({name: 'w0', raw: {earlyWindow: 0, lateWindow: 0, lateGrace: 0, earlyArrivalUnit: 10, lateUnit: 10, overtimeUnit: 10, earlyLeaveUnit: 10}});
  ruleSets.push({name: 'unit0', raw: {earlyArrivalUnit: 0, lateUnit: 0, overtimeUnit: 0, earlyLeaveUnit: 0}});
  ruleSets.push({name: 'big', raw: {earlyWindow: 90, earlyArrivalUnit: 90, lateGrace: 45, lateUnit: 90, lateWindow: 90, overtimeUnit: 45, earlyLeaveUnit: 45}});
  const shifts = [
    {name: 'day', y: 2026, m: 12, d: 7, start: '09:00', end: '18:00'},
    {name: 'night', y: 2026, m: 12, d: 31, start: '22:00', end: '06:00'},
    {name: 'mid', y: 2028, m: 2, d: 28, start: '18:00', end: '00:00'},
  ];
  // [분, 초]
  const inOff = [[-95, 0], [-61, -30], [-31, 0], [-30, -59], [-30, 0], [-1, 0], [0, 0], [0, 30], [5, 0], [5, 59], [6, 0],
    [10, 0], [11, 0], [17, 0], [31, 0], [59, 59], [125, 0]];
  const outOff = [[-125, 0], [-31, 0], [-1, 0], [0, -30], [0, 0], [29, 0], [30, 0], [31, 0], [47, 0], [61, 30], [200, 0]];
  const out = [];
  for (const rs of ruleSets) {
    for (const sh of shifts) {
      const wd = kstMidnight(sh.y, sh.m, sh.d);
      const cStart = wd + parseHm(sh.start) * MIN;
      let cEnd = wd + parseHm(sh.end) * MIN;
      if (cEnd < cStart) cEnd += DAY;
      for (const [kind, offs, ref] of [['in', inOff, cStart], ['out', outOff, cEnd]]) {
        for (const [mm, ss] of offs) {
          const punchMs = ref + mm * MIN + ss * 1000;
          const id = `g1-${rs.name}-${sh.name}-${kind}-${mm}m${ss}s`;
          // 서버 원문: callableCheckIn/CheckOut 의 계약 시각 조립(checkin_self.ts:924-925 · 1098-1105 옮겨 적음) + 실제 함수
          let server;
          const rules = CI._clampAttendanceRules(rs.raw);
          if (kind === 'in') {
            const [h, m] = sh.start.split(':').map(Number);
            const cS = new Date(wd + (h * 60 + m) * 60000);
            const r = CS._processCheckin(new Date(punchMs), cS, rules);
            server = {atMs: r.effectiveCheckIn.getTime(), flag: r.isLate};
          } else {
            const [h, m] = sh.start.split(':').map(Number);
            const [eh, em] = sh.end.split(':').map(Number);
            const coDayMs = K.srvKstDayStartMs(wd);
            const cStartMs = coDayMs + (h * 60 + m) * 60000;
            let cEndMs = coDayMs + (eh * 60 + em) * 60000;
            if (cEndMs < cStartMs) cEndMs += 24 * 60 * 60 * 1000;
            const r = CS._processCheckout(new Date(punchMs), new Date(cEndMs), rules);
            server = {atMs: r.effectiveCheckOut.getTime(), flag: r.isEarlyLeave};
          }
          const rr = refRules(rs.raw);
          let expected = null;
          if (rr) {
            const off = truncMin(punchMs - ref);
            const x = kind === 'in' ? refCheckin(off, rr) : refCheckout(off, rr);
            expected = {atMs: ref + x.off * MIN, flag: x.flag};
          }
          out.push({id, kind, workDateMs: wd, start: sh.start, end: sh.end, punchMs, rules: rs.raw, expected, server});
        }
      }
    }
  }
  return out;
}

// ─────────────────────────────────────────────────────────────────
// G4 지급 예정일
// ─────────────────────────────────────────────────────────────────
function refDue(type, day, workDateMs) {
  const ymd = kstYmd(workDateMs);
  const [y, m, d] = ymd.split('-').map(Number);
  const base = Date.UTC(y, m - 1, d);
  const lastOf = (yy, mm) => new Date(Date.UTC(yy, mm, 0)).getUTCDate(); // mm = 1..12
  switch (type) {
    case 'same_day': return base;
    case 'next_day': return base + DAY;
    case 'weekly': {
      const t = day == null ? 5 : Math.max(1, Math.min(7, day));
      const wd = ((new Date(base).getUTCDay() + 6) % 7) + 1; // 1=월..7=일
      let diff = 1;
      while (((wd - 1 + diff) % 7) + 1 !== t) diff++;
      return base + diff * DAY; // 같은 요일이면 +7(1..7 범위에서 처음 맞는 날)
    }
    case 'monthly': {
      const t = day == null ? 25 : Math.max(1, Math.min(31, day));
      const thisDue = Date.UTC(y, m - 1, Math.min(t, lastOf(y, m)));
      if (thisDue >= base) return thisDue;
      const ny = m === 12 ? y + 1 : y;
      const nm = m === 12 ? 1 : m + 1;
      return Date.UTC(ny, nm - 1, Math.min(t, lastOf(ny, nm)));
    }
    default: return null;
  }
}
function g4Cases() {
  const out = [];
  const seen = new Set();
  const push = (type, day, workDateMs, tag) => {
    const id = `g4-${type}-${day}-${kstYmd(workDateMs)}-${tag}`;
    if (seen.has(id)) return; // 같은 입력은 한 번만
    seen.add(id);
    const r =FIN.srvCalculatePaymentDueDate(type === null ? undefined : type, day === null ? undefined : day, new Date(workDateMs));
    const server = r === null ? {ymd: null, ms: null} : {ymd: ymdOfUtc(r.getTime()), ms: r.getTime()};
    const e = refDue(type, day, workDateMs);
    const expected = e === null ? {ymd: null, ms: null} : {ymd: ymdOfUtc(e), ms: e};
    out.push({id, type, day, workDateMs, expected, server});
  };
  // 주급: 지급요일 1..7 × 근무요일 7(2026-12-07 월 ~ 12-13 일) + 연말 주(2026-12-28 월 ~ 2027-01-03 일)
  for (const startDay of [[2026, 12, 7], [2026, 12, 28], [2028, 2, 26]]) {
    for (let i = 0; i < 7; i++) {
      const dt = new Date(Date.UTC(startDay[0], startDay[1] - 1, startDay[2] + i));
      const wd = kstMidnight(dt.getUTCFullYear(), dt.getUTCMonth() + 1, dt.getUTCDate());
      for (let p = 1; p <= 7; p++) push('weekly', p, wd, 'k0');
    }
  }
  for (const d of [null, 0, 8, -3]) push('weekly', d, kstMidnight(2026, 12, 9), 'k0');
  // 월급
  const mDates = [[2026, 1, 31], [2026, 2, 1], [2026, 2, 14], [2026, 2, 28], [2027, 2, 28], [2028, 2, 28], [2028, 2, 29],
    [2026, 3, 1], [2026, 4, 30], [2026, 6, 14], [2026, 6, 15], [2026, 6, 16], [2026, 6, 24], [2026, 6, 25], [2026, 6, 26],
    [2026, 6, 28], [2026, 6, 29], [2026, 6, 30], [2026, 7, 1], [2026, 7, 31], [2026, 12, 25], [2026, 12, 31], [2028, 1, 31]];
  for (const [y, m, d] of mDates) for (const p of [1, 15, 25, 28, 29, 30, 31]) push('monthly', p, kstMidnight(y, m, d), 'k0');
  for (const p of [null, 0, 32, -1]) push('monthly', p, kstMidnight(2026, 6, 26), 'k0');
  // 당일·익일
  for (const [y, m, d] of [[2026, 12, 7], [2026, 12, 31], [2028, 2, 28], [2028, 2, 29], [2027, 2, 28], [2026, 1, 31]]) {
    push('same_day', null, kstMidnight(y, m, d), 'k0');
    push('next_day', null, kstMidnight(y, m, d), 'k0');
  }
  // KST 자정 전후 · 저장 꼴(UTC 자정) · 하루 끝
  for (const [type, day] of [['same_day', null], ['next_day', null], ['weekly', 1], ['weekly', 4], ['monthly', 31], ['monthly', 1]]) {
    push(type, day, kstMidnight(2026, 12, 31) - 1, 'kstprev1ms');
    push(type, day, kstMidnight(2026, 12, 31), 'k0');
    push(type, day, kstAt(2026, 12, 31, 23, 59, 59, 999), 'k2359');
    push(type, day, Date.UTC(2026, 11, 31), 'utc0');
    push(type, day, kstMidnight(2028, 2, 29) - 1, 'kstprev1ms');
    push(type, day, kstAt(2028, 2, 29, 12, 0), 'k1200');
  }
  // 미설정·알 수 없는 유형
  for (const t of [null, '', 'biweekly', 'MONTHLY']) push(t, 5, kstMidnight(2026, 12, 7), 'k0');
  return out;
}

// ─────────────────────────────────────────────────────────────────
// G3 세전 계산
// ─────────────────────────────────────────────────────────────────
const G3_FIELDS = ['scheduledMinutes', 'actualMinutes', 'workMinutes', 'overtimeMinutes', 'earlyArrivalMinutes',
  'nightMinutes', 'baseAmount', 'overtimeAmount', 'earlyArrivalAmount', 'nightAmount', 'totalAmount',
  'appliedMinimumWage', 'appliedSupplementWage', 'contractExcessMinutes', 'premiumOvertimeMinutes'];
const pickG3 = (o) => Object.fromEntries(G3_FIELDS.map((k) => [k, o[k]]));
function serverG3(inp) {
  const p = {
    wageType: inp.wageType, baseWage: inp.baseWage, minimumWage: inp.minimumWage,
    scheduledStart: inp.scheduledStart, scheduledEnd: inp.scheduledEnd, actualStart: inp.actualStart, actualEnd: inp.actualEnd,
    breakMinutes: inp.breakMinutes, scheduledBreakMinutes: inp.scheduledBreakMinutes,
    nightAllowanceApplied: inp.nightAllowanceApplied, nightIncluded: inp.nightIncluded, additionalAmount: inp.additionalAmount,
  };
  if (inp.baseHourlyWage != null) p.baseHourlyWage = inp.baseHourlyWage;
  return pickG3(WC.srvWageCalculate(p));
}
function g3Cases() {
  const out = [];
  const scheds = [
    {n: 'S1', s: '09:00', e: '18:00', b: 60},
    {n: 'S2', s: '22:00', e: '06:00', b: 60},
    {n: 'S3', s: '14:00', e: '23:00', b: 60},
    {n: 'S4', s: '18:00', e: '00:00', b: 30},
    {n: 'S5', s: '00:30', e: '08:30', b: 60},
    {n: 'S6', s: '09:00', e: '13:00', b: 0},
    {n: 'S7', s: '06:00', e: '20:00', b: 60},
    {n: 'S8', s: '12:00', e: '21:00', b: 60},
  ];
  // [시작 차이, 종료 차이, 추가 휴게]
  const acts = [[0, 0, 0], [0, 0, 30], [60, 180, 60], [-90, 0, 0], [-90, 0, 30], [0, -60, 0], [-60, -60, 30],
    [0, 240, 0], [0, 240, 30], [-120, 120, 60], [30, 0, 0], [60, 240, 60], [60, 240, 90], [-120, -30, 30], [-180, -60, 60]];
  const modes = [
    {w: 'hourly', base: 12345, na: true, ni: false},
    {w: 'hourly', base: 12345, na: false, ni: false},
    {w: 'daily', base: 130000, na: false, ni: false},
    {w: 'daily', base: 130000, na: true, ni: false},
    {w: 'daily', base: 130000, na: true, ni: true},
  ];
  for (const sc of scheds) {
    for (const [ds, de, xb] of acts) {
      for (const md of modes) {
        const inp = {wageType: md.w, baseWage: md.base, year: 2026, minimumWage: 10320,
          scheduledStart: sc.s, scheduledEnd: sc.e, actualStart: hm(parseHm(sc.s) + ds), actualEnd: hm(parseHm(sc.e) + de),
          breakMinutes: sc.b + xb, scheduledBreakMinutes: sc.b, nightAllowanceApplied: md.na, nightIncluded: md.ni,
          additionalAmount: 0, baseHourlyWage: null};
        const id = `g3-${sc.n}-${ds}_${de}_${xb}-${md.w}-na${md.na ? 1 : 0}ni${md.ni ? 1 : 0}`;
        const server = serverG3(inp);
        out.push({id, input: inp, expected: server, server});
      }
    }
  }
  // 일급 기초시급 지정 · 추가수당 · 2027 최저시급 · 2025
  for (const [y, mw] of [[2025, 10030], [2027, 10700]]) {
    for (const bh of [null, 15000]) {
      const inp = {wageType: 'daily', baseWage: 80000, year: y, minimumWage: mw, scheduledStart: '09:00', scheduledEnd: '18:00',
        actualStart: '07:30', actualEnd: '23:00', breakMinutes: 90, scheduledBreakMinutes: 60,
        nightAllowanceApplied: true, nightIncluded: false, additionalAmount: 5000, baseHourlyWage: bh};
      const server = serverG3(inp);
      out.push({id: `g3-extra-${y}-bh${bh}`, input: inp, expected: server, server});
    }
  }
  // 손 계산 사례(독립 기대값)
  const hand = [
    // 시급 10000 · 09-18 휴게60 → 근무 480 · 기본 80000
    {id: 'g3-hand-1', input: {wageType: 'hourly', baseWage: 10000, year: 2026, minimumWage: 10320, scheduledStart: '09:00', scheduledEnd: '18:00',
      actualStart: '09:00', actualEnd: '18:00', breakMinutes: 60, scheduledBreakMinutes: 60, nightAllowanceApplied: true, nightIncluded: false, additionalAmount: 0, baseHourlyWage: null},
    exp: {scheduledMinutes: 540, actualMinutes: 540, workMinutes: 480, overtimeMinutes: 0, earlyArrivalMinutes: 0, nightMinutes: 0,
      baseAmount: 80000, overtimeAmount: 0, earlyArrivalAmount: 0, nightAmount: 0, totalAmount: 80000, appliedMinimumWage: 10320,
      appliedSupplementWage: 10000, contractExcessMinutes: 0, premiumOvertimeMinutes: 0}},
    // 시급 10000 · 09-20 휴게60 → 근무 600 · 연장 120 → 80000 + 120×10000×1.5/60=30000
    {id: 'g3-hand-2', input: {wageType: 'hourly', baseWage: 10000, year: 2026, minimumWage: 10320, scheduledStart: '09:00', scheduledEnd: '18:00',
      actualStart: '09:00', actualEnd: '20:00', breakMinutes: 60, scheduledBreakMinutes: 60, nightAllowanceApplied: true, nightIncluded: false, additionalAmount: 0, baseHourlyWage: null},
    exp: {scheduledMinutes: 540, actualMinutes: 660, workMinutes: 600, overtimeMinutes: 120, earlyArrivalMinutes: 0, nightMinutes: 0,
      baseAmount: 80000, overtimeAmount: 30000, earlyArrivalAmount: 0, nightAmount: 0, totalAmount: 110000, appliedMinimumWage: 10320,
      appliedSupplementWage: 10000, contractExcessMinutes: 120, premiumOvertimeMinutes: 120}},
    // 시급 10000 · 22-06 휴게60 → 실제 480 · 야간 원 480 · 주간 0 → 휴게 60 전부 야간에서 → 야간 420 → 35000 · 기본 420분 = 70000
    {id: 'g3-hand-3', input: {wageType: 'hourly', baseWage: 10000, year: 2026, minimumWage: 10320, scheduledStart: '22:00', scheduledEnd: '06:00',
      actualStart: '22:00', actualEnd: '06:00', breakMinutes: 60, scheduledBreakMinutes: 60, nightAllowanceApplied: true, nightIncluded: false, additionalAmount: 0, baseHourlyWage: null},
    exp: {scheduledMinutes: 480, actualMinutes: 480, workMinutes: 420, overtimeMinutes: 0, earlyArrivalMinutes: 0, nightMinutes: 420,
      baseAmount: 70000, overtimeAmount: 0, earlyArrivalAmount: 0, nightAmount: 35000, totalAmount: 105000, appliedMinimumWage: 10320,
      appliedSupplementWage: 10000, contractExcessMinutes: 0, premiumOvertimeMinutes: 0}},
    // 일급 100000 · 09-18 휴게60(소정 480) · 실제 09-20 → 근무 600 · 연장 120(전부 8h 초과 → 1.5배) · 기초시급 max(12500, 10320)
    {id: 'g3-hand-4', input: {wageType: 'daily', baseWage: 100000, year: 2026, minimumWage: 10320, scheduledStart: '09:00', scheduledEnd: '18:00',
      actualStart: '09:00', actualEnd: '20:00', breakMinutes: 60, scheduledBreakMinutes: 60, nightAllowanceApplied: true, nightIncluded: false, additionalAmount: 0, baseHourlyWage: null},
    exp: {scheduledMinutes: 540, actualMinutes: 660, workMinutes: 600, overtimeMinutes: 120, earlyArrivalMinutes: 0, nightMinutes: 0,
      baseAmount: 100000, overtimeAmount: 37500, earlyArrivalAmount: 0, nightAmount: 0, totalAmount: 137500, appliedMinimumWage: 10320,
      appliedSupplementWage: 12500, contractExcessMinutes: 120, premiumOvertimeMinutes: 120}},
    // 일급 100000 · 09-18 휴게60 · 실제 10-18(지각 60) → 근무 420 · 기본 round(100000×420/480)=87500
    {id: 'g3-hand-5', input: {wageType: 'daily', baseWage: 100000, year: 2026, minimumWage: 10320, scheduledStart: '09:00', scheduledEnd: '18:00',
      actualStart: '10:00', actualEnd: '18:00', breakMinutes: 60, scheduledBreakMinutes: 60, nightAllowanceApplied: true, nightIncluded: false, additionalAmount: 0, baseHourlyWage: null},
    exp: {scheduledMinutes: 540, actualMinutes: 480, workMinutes: 420, overtimeMinutes: 0, earlyArrivalMinutes: 0, nightMinutes: 0,
      baseAmount: 87500, overtimeAmount: 0, earlyArrivalAmount: 0, nightAmount: 0, totalAmount: 87500, appliedMinimumWage: 10320,
      appliedSupplementWage: 12500, contractExcessMinutes: 0, premiumOvertimeMinutes: 0}},
  ];
  for (const h of hand) out.push({id: h.id, handChecked: true, input: h.input, expected: h.exp, server: serverG3(h.input)});
  return out;
}

// ─────────────────────────────────────────────────────────────────
// G9 갱신 효력일
// ─────────────────────────────────────────────────────────────────
function g9StatusCases() {
  const out = [];
  const today = [2026, 12, 7]; // 월요일
  const starts = {yday: kstMidnight(2026, 12, 6), today: kstMidnight(2026, 12, 7), tmrw: kstMidnight(2026, 12, 8),
    todayUtc0: Date.UTC(2026, 11, 7)};
  const nows = {'0000': kstAt(...today, 0, 0), '0859': kstAt(...today, 8, 59), '0900': kstAt(...today, 9, 0, 30),
    '0901': kstAt(...today, 9, 1), '2359': kstAt(...today, 23, 59, 59)};
  const wds = {none: null, empty: [], weekday: ['월', '화', '수', '목', '금'], sat: ['토']};
  const sts = {t0900: '09:00', t900: '9:00', tnull: null, tsec: '09:00:00'};
  for (const [sk, sMs] of Object.entries(starts)) {
    for (const [nk, nMs] of Object.entries(nows)) {
      for (const [wk, wv] of Object.entries(wds)) {
        for (const [tk, tv] of Object.entries(sts)) {
          const p = {status: 'PENDING', effectiveStart: {toDate: () => new Date(sMs)}};
          if (wv !== null) p.workDays = wv;
          if (tv !== null) p.startTime = tv;
          const server = {status: RN.srvRenewalProposalEffectiveStatus(p, new Date(nMs))};
          // 참조: 시작일<오늘 STALE · >오늘 PENDING · 같은 날은 근무일·시작 시각 비교
          const sd = kstYmd(sMs); const td = kstYmd(nMs);
          let e;
          if (sd < td) e = 'STALE';
          else if (sd > td) e = 'PENDING';
          else if (Array.isArray(wv) && wv.length > 0 && !wv.includes('월')) e = 'PENDING';
          else if (tv === null || !/^\d{1,2}:\d{2}$/.test(tv)) e = 'PENDING';
          else {
            const w = new Date(nMs + KST);
            e = w.getUTCHours() * 60 + w.getUTCMinutes() > parseHm(tv) ? 'STALE' : 'PENDING';
          }
          out.push({id: `g9s-${sk}-${nk}-${wk}-${tk}`, statusPersisted: 'PENDING', effectiveStartMs: sMs, nowMs: nMs,
            workDays: wv, startTime: tv, expected: {status: e}, server});
        }
      }
    }
  }
  // 저장 상태가 PENDING 이 아니면 그대로
  for (const st of ['ACCEPTED', 'DECLINED', 'STALE']) {
    const p = {status: st, effectiveStart: {toDate: () => new Date(starts.tmrw)}};
    out.push({id: `g9s-persisted-${st}`, statusPersisted: st, effectiveStartMs: starts.tmrw, nowMs: nows['0000'],
      workDays: null, startTime: null, expected: {status: st}, server: {status: RN.srvRenewalProposalEffectiveStatus(p, new Date(nows['0000']))}});
  }
  return out;
}

/** 서버 수락 술어 — callableCreateRenewalProposal(renewal.ts:332-342)·callableAcceptRenewalProposal(:710-736) 인라인 식을 옮겨 적음. */
function serverAccepts(newStartMs, oldEndMs, nowMs) {
  const newStartNum = K.srvKstDateNum(new Date(newStartMs));
  if (oldEndMs != null) {
    const originalEndNum = K.srvKstDateNum(new Date(oldEndMs));
    if (newStartNum <= originalEndNum) return false;
    const todayNum = K.srvKstDateNum(new Date(nowMs));
    if (todayNum > originalEndNum && newStartNum < todayNum) return false;
  }
  return true;
}
function g9StartCases() {
  const out = [];
  const ends = {
    kst0: kstMidnight(2026, 9, 20), utc0: Date.UTC(2026, 8, 20), kst2359: kstAt(2026, 9, 20, 23, 59),
    yearEnd: kstMidnight(2026, 12, 31), leap: kstMidnight(2028, 2, 28),
  };
  for (const [ek, eMs] of Object.entries(ends)) {
    for (const rel of [-5, -1, 0, 1, 6]) {
      for (const [tk, tm] of [['0000', 0], ['0900', 9 * 60], ['2359', 23 * 60 + 59]]) {
        const endYmd = kstYmd(eMs);
        const [y, m, d] = endYmd.split('-').map(Number);
        const nowMs = kstMidnight(y, m, d) + rel * DAY + tm * MIN;
        for (const via of ['workEndDate', 'actualResignDate']) {
          // 서버 최소 허용 시작일 — 종료 −3 ~ 오늘 +3 을 KST 자정 instant 로 훑는다.
          let minOk = null;
          for (let k = -3; k <= Math.max(rel, 0) + 4; k++) {
            const cand = kstMidnight(y, m, d) + k * DAY;
            if (serverAccepts(cand, eMs, nowMs)) { minOk = kstYmd(cand); break; }
          }
          const server = {late: K.srvKstDateNum(new Date(nowMs)) > K.srvKstDateNum(new Date(eMs)), earliest: minOk};
          const todayYmd = kstYmd(nowMs);
          const late = todayYmd > endYmd;
          const dayAfter = ymdOfUtc(Date.UTC(y, m - 1, d) + DAY);
          const expected = {late, earliest: late ? todayYmd : dayAfter};
          out.push({id: `g9a-${ek}-${via}-rel${rel}-${tk}`, endMs: eMs, via, nowMs, expected, server});
        }
      }
    }
  }
  return out;
}

// ─────────────────────────────────────────────────────────────────
function build() {
  return {
    about: '12-07 PARITY1 돈·날짜 parity — 생성기 functions/test/support/money_date_parity_gen.js · ' +
      '읽는 시험 functions/test/money_date_parity.test.js(서버) · test/money_date_parity_test.dart(앱). ' +
      'knownMismatch 사례는 app/server 값을 고정해 분리 통과 — 새 불일치는 실패.',
    g1: g1Cases(), g4: g4Cases(), g3: g3Cases(), g9s: g9StatusCases(), g9a: g9StartCases(),
  };
}

const LABEL = {
  g1: (c) => {
    const r = c.rules; const outOfApp = Object.keys(DEF).some((k) => r[k] !== undefined && (r[k] < APP_RANGE[k][0] || r[k] > APP_RANGE[k][1]));
    return outOfApp ? 'G1-a' : 'G1-x';
  },
  // G3-a 일급·야간포함 지각 출근+연장(서버 비야간 추가분이 지각분만큼 큼) · G3-b 조출+조퇴(예정 종료 > 실제 종료 → 퇴근 쪽 자정 넘김 해석)
  g3: (c) => {
    if (!(c.input.wageType === 'daily' && c.input.nightIncluded)) return 'G3-x';
    const early = (parseHm(c.input.scheduledEnd) - parseHm(c.input.actualEnd) + 1440) % 1440;
    return early > 0 && early < 720 ? 'G3-b' : 'G3-a';
  },
  g4: () => 'G4-x', g9s: () => 'G9-s', g9a: () => 'G9-a',
};

function main() {
  const doc = build();
  for (const c of doc.g3) if (c.handChecked) assert.deepStrictEqual(c.server, c.expected, `손 계산 ${c.id} ≠ 서버`);
  const dumpPath = process.argv[2];
  if (dumpPath) {
    const app = JSON.parse(fs.readFileSync(dumpPath, 'utf8'));
    for (const sec of ['g1', 'g4', 'g3', 'g9s', 'g9a']) {
      for (const c of doc[sec]) {
        const a = app[sec] && app[sec][c.id];
        if (a === undefined) throw new Error(`앱 덤프에 ${sec}/${c.id} 없음`);
        const js = (o) => JSON.stringify(o);
        // 참조식이 정의되지 않는 입력(앱 범위 밖 규칙 값)에서 두 구현이 같은 값이면 그 값을 기대값으로 둔다.
        if (c.expected === null && js(a) === js(c.server)) { c.expected = c.server; c.expectedSource = 'app==server(참조 미정의)'; }
        const same = js(a) === js(c.server) && c.expected !== null && js(a) === js(c.expected);
        if (!same) { c.knownMismatch = LABEL[sec](c); c.app = a; }
      }
    }
  }
  // 서버 값은 knownMismatch 사례에만 남긴다(일치 사례는 expected 하나로 엄격 비교).
  let n = 0; const stat = {};
  for (const sec of ['g1', 'g4', 'g3', 'g9s', 'g9a']) {
    stat[sec] = {total: doc[sec].length, mismatch: 0, serverVsExpected: 0};
    for (const c of doc[sec]) {
      if (c.expected !== null && JSON.stringify(c.server) !== JSON.stringify(c.expected)) stat[sec].serverVsExpected++;
      if (c.knownMismatch) stat[sec].mismatch++;
      else if (dumpPath) delete c.server;
      n++;
    }
  }
  // 한 사례 = 한 줄(차이 보기 쉽게 · 크기 줄임)
  const secs = ['g1', 'g4', 'g3', 'g9s', 'g9a'];
  const lines = ['{', `"about": ${JSON.stringify(doc.about)},`];
  secs.forEach((sec, si) => {
    lines.push(`"${sec}": [`);
    doc[sec].forEach((c, i) => lines.push(JSON.stringify(c) + (i < doc[sec].length - 1 ? ',' : '')));
    lines.push(']' + (si < secs.length - 1 ? ',' : ''));
  });
  lines.push('}');
  fs.writeFileSync(OUT, lines.join('\n') + '\n');
  console.log(JSON.stringify({out: OUT, cases: n, stat}, null, 1));
}
main();
