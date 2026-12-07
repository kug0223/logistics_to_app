/**
 * [12-07 PARITY1] 돈·날짜 계산 서버 ↔ 앱 parity — 서버 쪽 측정 시험.
 *   사례표 test/fixtures/money_date_parity.json 을 앱 test/money_date_parity_test.dart 와 함께 읽는다.
 *   일치 사례: 서버 값 == expected(엄격). knownMismatch 사례: 서버 값 == 기록된 server 값 · 기록된 app 과 달라야 한다.
 *   서버 지급 예정일 식은 UTC 런타임 가정(DR-5 보류③) → 이 파일은 TZ=UTC 일 때만 G4 를 돈다(아니면 실패).
 *   측정 시험이다 — 불일치를 고치지 않는다.
 */
'use strict';
// 서버 런타임(Cloud Functions) = UTC 가정 — 이 프로세스만 UTC 로 고정(파일마다 별도 프로세스).
process.env.TZ = 'UTC';
const assert = require('assert');
const path = require('path');
const {test} = require('node:test');

const LIB = path.join(__dirname, '..', 'lib');
const FIN = require(path.join(LIB, 'wage', 'wage_finalize.js'));
const CS = require(path.join(LIB, 'attendance', 'checkin_self.js'));
const CI = require(path.join(LIB, 'attendance', 'checkin.js'));
const WC = require(path.join(LIB, 'wage', 'wage_calculate.js'));
const RN = require(path.join(LIB, 'contract', 'renewal.js'));
const K = require(path.join(LIB, 'common', 'kst.js'));
const D = require(path.join(__dirname, '..', '..', 'test', 'fixtures', 'money_date_parity.json'));

const DAY = 86400000;
const KST = 9 * 3600000;
const kstYmd = (ms) => new Date(ms + KST).toISOString().slice(0, 10);
const js = (o) => JSON.stringify(o);

function g1(c) {
  const rules = CI._clampAttendanceRules(c.rules);
  const [h, m] = c.start.split(':').map(Number);
  if (c.kind === 'in') {
    // callableCheckIn 계약 시작 조립(checkin_self.ts 의 workDateMs + h:m) 을 옮겨 적음
    const r = CS._processCheckin(new Date(c.punchMs), new Date(c.workDateMs + (h * 60 + m) * 60000), rules);
    return {atMs: r.effectiveCheckIn.getTime(), flag: r.isLate};
  }
  const [eh, em] = c.end.split(':').map(Number);
  const day = K.srvKstDayStartMs(c.workDateMs);
  const s = day + (h * 60 + m) * 60000;
  let e = day + (eh * 60 + em) * 60000;
  if (e < s) e += DAY;
  const r = CS._processCheckout(new Date(c.punchMs), new Date(e), rules);
  return {atMs: r.effectiveCheckOut.getTime(), flag: r.isEarlyLeave};
}
function g4(c) {
  const r = FIN.srvCalculatePaymentDueDate(c.type === null ? undefined : c.type, c.day === null ? undefined : c.day,
    new Date(c.workDateMs));
  return r === null ? {ymd: null, ms: null} : {ymd: new Date(r.getTime()).toISOString().slice(0, 10), ms: r.getTime()};
}
const G3F = ['scheduledMinutes', 'actualMinutes', 'workMinutes', 'overtimeMinutes', 'earlyArrivalMinutes',
  'nightMinutes', 'baseAmount', 'overtimeAmount', 'earlyArrivalAmount', 'nightAmount', 'totalAmount',
  'appliedMinimumWage', 'appliedSupplementWage', 'contractExcessMinutes', 'premiumOvertimeMinutes'];
function g3(c) {
  const i = c.input;
  const p = {wageType: i.wageType, baseWage: i.baseWage, minimumWage: i.minimumWage,
    scheduledStart: i.scheduledStart, scheduledEnd: i.scheduledEnd, actualStart: i.actualStart, actualEnd: i.actualEnd,
    breakMinutes: i.breakMinutes, scheduledBreakMinutes: i.scheduledBreakMinutes,
    nightAllowanceApplied: i.nightAllowanceApplied, nightIncluded: i.nightIncluded, additionalAmount: i.additionalAmount};
  if (i.baseHourlyWage != null) p.baseHourlyWage = i.baseHourlyWage;
  const r = WC.srvWageCalculate(p);
  return Object.fromEntries(G3F.map((k) => [k, r[k]]));
}
function g9s(c) {
  const p = {status: c.statusPersisted, effectiveStart: {toDate: () => new Date(c.effectiveStartMs)}};
  if (c.workDays !== null) p.workDays = c.workDays;
  if (c.startTime !== null) p.startTime = c.startTime;
  return {status: RN.srvRenewalProposalEffectiveStatus(p, new Date(c.nowMs))};
}
/** renewal.ts 제안 생성·수락의 인라인 시작일 술어를 옮겨 적음(서버에 함수로 없음). */
function accepts(startMs, endMs, nowMs) {
  const s = K.srvKstDateNum(new Date(startMs));
  const e = K.srvKstDateNum(new Date(endMs));
  if (s <= e) return false;
  const t = K.srvKstDateNum(new Date(nowMs));
  return !(t > e && s < t);
}
function g9a(c) {
  const [y, m, d] = kstYmd(c.endMs).split('-').map(Number);
  const base = Date.UTC(y, m - 1, d) - KST;
  let earliest = null;
  for (let k = -3; k <= 12; k++) if (accepts(base + k * DAY, c.endMs, c.nowMs)) { earliest = kstYmd(base + k * DAY); break; }
  return {late: K.srvKstDateNum(new Date(c.nowMs)) > K.srvKstDateNum(new Date(c.endMs)), earliest};
}

function run(sec, f, min) {
  const cases = D[sec];
  assert.ok(cases.length >= min, `${sec} 사례 수 ${cases.length}`);
  const fails = [];
  let known = 0;
  for (const c of cases) {
    const got = f(c);
    if (c.knownMismatch) {
      known++;
      if (js(got) !== js(c.server)) fails.push(`${c.id} [알려진 ${c.knownMismatch} · 서버 값 변함] 서버=${js(got)} 기록=${js(c.server)}`);
      if (js(c.app) === js(c.server) && js(c.server) === js(c.expected)) fails.push(`${c.id} knownMismatch 인데 앱=서버=기대 — 표식 낡음`);
    } else if (js(got) !== js(c.expected)) {
      fails.push(`${c.id} 서버=${js(got)} 기대=${js(c.expected)}`);
    }
  }
  console.log(`MDP ${sec}: ${cases.length}건 · 알려진 불일치 ${known} · 실패 ${fails.length}`);
  assert.deepStrictEqual(fails.slice(0, 15), [], fails.slice(0, 15).join('\n'));
}

test('MDP-G1 출퇴근 반올림 서버 == 사례표', () => run('g1', g1, 1000));
test('MDP-G4 지급 예정일 서버 == 사례표(TZ=UTC)', () => {
  assert.strictEqual(new Date(2026, 0, 1).getTimezoneOffset(), 0, 'TZ=UTC 로 실행해야 한다(서버 런타임 가정)');
  run('g4', g4, 300);
});
test('MDP-G3 세전 계산 서버 == 사례표', () => run('g3', g3, 400));
test('MDP-G9s 갱신 제안 유효 상태 서버 == 사례표', () => run('g9s', g9s, 300));
test('MDP-G9a 갱신 시작일 서버 술어 == 사례표', () => run('g9a', g9a, 100));
test('MDP-00 사례 id 유일 · 손 계산 사례 존재', () => {
  for (const sec of ['g1', 'g4', 'g3', 'g9s', 'g9a']) {
    const ids = D[sec].map((c) => c.id);
    assert.strictEqual(new Set(ids).size, ids.length, `${sec} id 중복`);
  }
  assert.ok(D.g3.filter((c) => c.handChecked).length >= 5);
});
