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
/** 참조 규칙 — [PARITY1 후속1 · G1-a] 판정: 계산 범위 = 앱·설정 UI 범위(서버 클램프도 같게 교정).
 *   없으면 기본값, 범위 밖이면 범위 끝으로(저장값은 그대로 · 계산만). 이전 측정은 범위 밖을 '정답 미정의(null)'로 두었다. */
function refRules(raw) {
  const r = {};
  for (const k of Object.keys(DEF)) {
    const v = raw[k] === undefined ? DEF[k] : raw[k];
    const [lo, hi] = APP_RANGE[k];
    r[k] = v < lo ? lo : (v > hi ? hi : v);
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
// [PARITY1 후속1 · G3-a/G3-b] 독립 참조식 — 서버·앱 원문을 부르지 않고 **분 단위로 구간을 훑어** 센다.
//   축: 예정 시작 = 0분. 예정 구간 [0, Ls) · 실제 구간 [d, d+La) — d 는 실제 출근의 예정 시작 대비 위치(12시간 넘으면
//   가까운 날로 = 자정 귀속 규칙). 조출 구간 = [d, min(0, 실제 끝)) · 연장 구간 = [max(Ls, d), 실제 끝) — 실제 끝이 예정 끝
//   뒤일 때만 생긴다. 야간 = 시계 22:00–06:00. 일급·야간포함: 추가 야간 = 조출·연장 구간의 야간분, 비야간 추가분 =
//   조출 + 연장 − 추가 야간, 추가휴게 = max(0, 실제휴게 − 예정휴게) 를 비야간에 먼저 배정하고 남는 만큼 야간에서 뺀다.
//   금액은 정책 식(시급: 8h 초과 1.5배 · 야간 0.5배 / 일급: 소정 미달 비례 · 연장 8h 안 1배·밖 1.5배 · 야간 0.5배 · 원 반올림).
const REF_NIGHT = (clockMin) => { const c = ((clockMin % 1440) + 1440) % 1440; return c < 360 || c >= 1320; };
function refCount(s0, a, b, pred) { let n = 0; for (let m = a; m < b; m++) if (pred(s0 + m)) n++; return n; }
function refG3(i) {
  const ss = parseHm(i.scheduledStart); const se = parseHm(i.scheduledEnd);
  const as = parseHm(i.actualStart); const ae = parseHm(i.actualEnd);
  const Ls = ((se - ss) % 1440 + 1440) % 1440;
  const La = ((ae - as) % 1440 + 1440) % 1440;
  let d = as - ss; if (d > 720) d -= 1440; else if (d < -720) d += 1440;
  const end = d + La;
  const sb = i.scheduledBreakMinutes; const br = i.breakMinutes;
  const work = Math.max(0, La - br);
  const schedWork = Math.max(0, Ls - sb);
  const ot = i.wageType === 'hourly' ? Math.max(0, work - 480) : Math.max(0, work - schedWork);
  const early = Math.max(0, -d);
  let night = 0;
  if (i.nightAllowanceApplied) {
    if (i.wageType === 'daily' && i.nightIncluded) {
      if (ot > 0) {
        const earlyNight = refCount(ss, d, Math.min(0, end), REF_NIGHT);
        const lateFrom = Math.max(Ls, d);
        const lateExtra = Math.max(0, end - lateFrom);
        const lateNight = refCount(ss, lateFrom, end, REF_NIGHT);
        const extraNight = earlyNight + lateNight;
        const nonNight = Math.max(0, early + lateExtra - extraNight);
        const addBreak = Math.max(0, br - sb);
        night = Math.max(0, extraNight - Math.max(0, addBreak - nonNight));
      }
    } else {
      const rawNight = refCount(ss, d, end, REF_NIGHT);
      const day = La - rawNight;
      night = Math.max(0, rawNight - Math.max(0, br - day));
    }
  }
  const r = {scheduledMinutes: Ls, actualMinutes: La, workMinutes: work, overtimeMinutes: ot, earlyArrivalMinutes: early,
    nightMinutes: night, baseAmount: 0, overtimeAmount: 0, earlyArrivalAmount: 0, nightAmount: 0, totalAmount: 0,
    appliedMinimumWage: i.minimumWage, appliedSupplementWage: 0,
    contractExcessMinutes: Math.max(0, work - schedWork), premiumOvertimeMinutes: Math.max(0, work - 480)};
  if (i.wageType === 'hourly') {
    const w = i.baseWage;
    r.appliedSupplementWage = w;
    r.baseAmount = Math.round((work - ot) * w / 60);
    r.overtimeAmount = ot > 0 ? Math.round(ot * w * 1.5 / 60) : 0;
    r.nightAmount = i.nightAllowanceApplied && night > 0 ? Math.round(night * w * 0.5 / 60) : 0;
  } else {
    const ord = schedWork > 0 ? Math.round(i.baseWage / schedWork * 60) : 0;
    const sw = i.baseHourlyWage != null ? i.baseHourlyWage : Math.max(ord, i.minimumWage);
    r.appliedSupplementWage = sw;
    r.baseAmount = (schedWork === 0 || work >= schedWork) ? i.baseWage : Math.round(i.baseWage * work / schedWork);
    const effEarly = Math.min(early, ot);
    if (ot > 0 && schedWork > 0) {
      const over8 = Math.max(0, work - 480);
      const in8 = Math.max(0, ot - over8);
      r.overtimeAmount = Math.round(in8 * sw / 60) + (over8 > 0 ? Math.round(Math.min(over8, ot) * sw * 1.5 / 60) : 0);
      const eIn8 = Math.min(effEarly, in8);
      const eOver8 = Math.max(0, effEarly - eIn8);
      r.earlyArrivalAmount = Math.round(eIn8 * sw / 60) + (eOver8 > 0 ? Math.round(eOver8 * sw * 1.5 / 60) : 0);
    }
    r.nightAmount = i.nightAllowanceApplied && night > 0 ? Math.round(night * sw * 0.5 / 60) : 0;
  }
  r.totalAmount = r.baseAmount + r.overtimeAmount + r.nightAmount + i.additionalAmount;
  return r;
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
        out.push({id, input: inp, expected: refG3(inp), server});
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
      out.push({id: `g3-extra-${y}-bh${bh}`, input: inp, expected: refG3(inp), server});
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
  for (const h of hand) {
    assert.deepStrictEqual(refG3(h.input), h.exp, `손 계산 ${h.id} ≠ 독립 참조식`);
    out.push({id: h.id, handChecked: true, input: h.input, expected: h.exp, server: serverG3(h.input)});
  }
  for (const c of g3NightIncludedHand()) out.push(c);
  return out;
}

/**
 * [PARITY1 후속1 · 3항] 일급 130,000 · 야간포함 · 야간수당 적용 · 2026(최저 10,320) 손 계산 사례.
 *   hand = 손으로 구간 산술한 핵심 값(야간분·야간액 등). 생성기는 hand ⊂ refG3(input) 를 단언하고 expected = refG3 전체.
 *   기초시급: 소정 480분 → round(130000/480×60)=16,250 · 소정 420분 → round(130000/420×60)=18,571 · 소정 780분 → max(10,000, 10,320)=10,320.
 *   야간액 = round(야간분 × 기초시급 × 0.5 / 60).
 */
function g3NightIncludedHand() {
  const H = [
    // G3-b 원 예 — 예정 09–18(540·휴게60) · 실제 07:00–17:30(630·휴게90): 실제 시작 −120 · 실제 끝 510 < 예정 끝 540 → 연장 구간 없음.
    //   조출 07–09 야간 0. 근무 540 − 소정 480 = 연장 60 > 0 이지만 추가 야간 0 → 0분/0원(이전 서버 480/65,000 · 앱 450/60,938 오답).
    //   연장 60 은 8h 초과분 → round(60×16250×1.5/60)=24,375 · 총액 130,000+24,375 = 154,375.
    ['b-early-earlyleave-1', '09:00', '18:00', 60, '07:00', '17:30', 90, {nightMinutes: 0, nightAmount: 0, overtimeMinutes: 60, totalAmount: 154375}],
    // 조출+조퇴 — 09–18 · 06:00–17:00 휴게120: 시작 −180 · 끝 480 < 540 · 조출 06–09 야간 0(06:00 은 주간) → 0.
    ['b-early-earlyleave-2', '09:00', '18:00', 60, '06:00', '17:00', 120, {nightMinutes: 0, nightAmount: 0, totalAmount: 154375}],
    // 4시간 근무 조출+조퇴 — 09–13 휴게0 · 07:00–12:30 휴게30: 시작 −120 · 끝 210 < 240 → 0(이전 서버 480/130,000).
    ['b-early-earlyleave-short', '09:00', '13:00', 0, '07:00', '12:30', 30, {nightMinutes: 0, nightAmount: 0}],
    // 조출+계약 끝과 같은 시각 퇴근 — 09–18 · 07:00–18:00 휴게60: 끝 540 = 예정 끝 → 연장 구간 0 · 조출 야간 0 → 0.
    ['b-early-ontime', '09:00', '18:00', 60, '07:00', '18:00', 60, {nightMinutes: 0, nightAmount: 0, overtimeMinutes: 120}],
    // 조출 구간에 실제 야간 — 09–18 · 05:00–18:00 휴게60: 조출 05–09 중 05–06 = 60 야간 · 비야간 추가 240−60=180 · 추가휴게 0 → 60분 · 8,125원.
    ['b-early-real-night', '09:00', '18:00', 60, '05:00', '18:00', 60, {nightMinutes: 60, nightAmount: 8125}],
    // 정상 연장(주간) — 09–18 · 09:00–20:00: 연장 18–20 야간 0 → 0.
    ['b-normal-ot', '09:00', '18:00', 60, '09:00', '20:00', 60, {nightMinutes: 0, nightAmount: 0}],
    // 지각+연장(주간) — 09–18 · 10:00–20:00 휴게60: 시작 +60 · 끝 660 · 연장 18–20 · 야간 0 → 0.
    ['b-late-ot-day', '09:00', '18:00', 60, '10:00', '20:00', 60, {nightMinutes: 0, nightAmount: 0, overtimeMinutes: 60}],
    // 실제 익일 연장 — 14–23 · 14:00–01:00 휴게60: 연장 23–01 = 120 전부 야간 · 추가휴게 0 → 120분 · round(120×16250×0.5/60)=16,250.
    ['b-nextday-ot-break0', '14:00', '23:00', 60, '14:00', '01:00', 60, {nightMinutes: 120, nightAmount: 16250}],
    // 같은 근무 · 추가휴게 일부(30) — 비야간 추가 0 → 30 전부 야간에서 → 90분 · 12,188원(12,187.5 반올림).
    ['b-nextday-ot-break30', '14:00', '23:00', 60, '14:00', '01:00', 90, {nightMinutes: 90, nightAmount: 12188}],
    // 같은 근무 · 추가휴게 90 — 근무 510 · 연장 30 > 0 · 야간 120 − 90 = 30분 · 4,063원(4,062.5 반올림).
    ['b-nextday-ot-break90', '14:00', '23:00', 60, '14:00', '01:00', 150, {nightMinutes: 30, nightAmount: 4063}],
    // 밤샘 연장 — 22–06 · 22:00–07:00 휴게60: 연장 06–07(주간) → 0.
    ['b-overnight-ot', '22:00', '06:00', 60, '22:00', '07:00', 60, {nightMinutes: 0, nightAmount: 0}],
    // 밤샘 조출+조퇴 — 22–06 · 20:00–05:30 휴게90: 시작 −120 · 끝 450 < 480 · 조출 20–22 야간 0 → 0(이전 서버 450 · 앱 420).
    ['b-overnight-earlyleave', '22:00', '06:00', 60, '20:00', '05:30', 90, {nightMinutes: 0, nightAmount: 0}],
    // Codex 지정 — 00:30–08:30 휴게60 · 전날 21:30–07:30 휴게120: 시작 −180(자정 귀속) · 끝 420 < 480 · 조출 21:30–00:30 중
    //   22:00–00:30 = 150 야간 · 비야간 추가 180−150=30 · 추가휴게 60 → 30 은 비야간, 30 은 야간에서 → 120분 · round(120×18571×0.5/60)=18,571.
    ['b-codex-0030', '00:30', '08:30', 60, '21:30', '07:30', 120, {nightMinutes: 120, nightAmount: 18571, earlyArrivalMinutes: 180}],
    // 자정 넘어 지각 — 23–07 · 01:00–09:30 휴게60: 시작 +120(지각 · 이전 식은 1320분 조출로 읽음) · 끝 630 · 연장 07–09:30 주간 → 0.
    ['b-late-past-midnight', '23:00', '07:00', 60, '01:00', '09:30', 60, {nightMinutes: 0, nightAmount: 0, earlyArrivalMinutes: 0}],
    // G3-a 원 보고 4행(정답 180/120/150/120 · 24,375/16,250/20,313/10,320):
    //   12–21 · 13:00–01:00 휴게120: 시작 +60 · 끝 780 · 연장 21–01 = 240 중 야간 22–01 = 180 · 비야간 60 · 추가휴게 60 → 0 야간 공제 → 180.
    ['a-row1', '12:00', '21:00', 60, '13:00', '01:00', 120, {nightMinutes: 180, nightAmount: 24375}],
    //   12–21 · 13:00–00:00 휴게120: 연장 21–24 = 180 · 야간 120 · 비야간 60 · 추가휴게 60 → 120.
    ['a-row2', '12:00', '21:00', 60, '13:00', '00:00', 120, {nightMinutes: 120, nightAmount: 16250}],
    //   12–21 · 13:00–01:00 휴게150: 야간 180 · 비야간 60 · 추가휴게 90 → 30 야간 공제 → 150 · 20,312.5 → 20,313.
    ['a-row3', '12:00', '21:00', 60, '13:00', '01:00', 150, {nightMinutes: 150, nightAmount: 20313}],
    //   06–20 · 07:00–00:00 휴게150: 연장 20–24 = 240 · 야간 120 · 비야간 120 · 추가휴게 90 → 0 → 120 · 기초시급 10,320 → 10,320.
    ['a-row4', '06:00', '20:00', 60, '07:00', '00:00', 150, {nightMinutes: 120, nightAmount: 10320}],
    //   추가휴게 0 · 지각+연장 — 12–21 · 13:00–01:00 휴게60: 야간 180 · 공제 0 → 180.
    ['a-late-ot-break0', '12:00', '21:00', 60, '13:00', '01:00', 60, {nightMinutes: 180, nightAmount: 24375}],
  ];
  return H.map(([id, s, e, sb, as, ae, br, hand]) => {
    const input = {wageType: 'daily', baseWage: 130000, year: 2026, minimumWage: 10320, scheduledStart: s, scheduledEnd: e,
      actualStart: as, actualEnd: ae, breakMinutes: br, scheduledBreakMinutes: sb, nightAllowanceApplied: true, nightIncluded: true,
      additionalAmount: 0, baseHourlyWage: null};
    const ref = refG3(input);
    for (const [k, v] of Object.entries(hand)) assert.strictEqual(ref[k], v, `손 계산 g3-ni-${id}.${k}: 손=${v} 참조식=${ref[k]}`);
    return {id: `g3-ni-${id}`, handChecked: true, hand, input, expected: ref, server: serverG3(input)};
  });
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
  // [PARITY1 후속1 · 5항] 이전 사례표에서 knownMismatch 였다가 이번에 해소된 사례는 이전 앱·서버 값을 resolvedFrom 으로 남긴다(오답 이력).
  const prevById = {};
  if (fs.existsSync(OUT)) {
    const prev = JSON.parse(fs.readFileSync(OUT, 'utf8'));
    for (const sec of ['g1', 'g4', 'g3', 'g9s', 'g9a']) for (const c of prev[sec] || []) prevById[`${sec}/${c.id}`] = c;
  }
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
  for (const sec of ['g1', 'g4', 'g3', 'g9s', 'g9a']) {
    for (const c of doc[sec]) {
      const p = prevById[`${sec}/${c.id}`];
      if (!p || c.knownMismatch) continue;
      if (p.resolvedFrom) c.resolvedFrom = p.resolvedFrom;
      else if (p.knownMismatch) {
        c.resolvedFrom = {knownMismatch: p.knownMismatch, at: '2026-12-07 PARITY1 후속1', app: p.app, server: p.server, expectedBefore: p.expected};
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
