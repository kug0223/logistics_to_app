'use strict';
/**
 * [R2-T2 · 2026-12-04] posting·profile·notification 손 KST·관계 판정 → 장치 옮김의 같은-답 시험.
 *
 * 옛 식은 옮기기 전 원문을 그대로 옮겨 적은 사본이다. `setHours`/`getHours`/`setDate`/`getDay` 같은
 * 런타임 지역 시각 식은 Cloud Functions 런타임(UTC)에서만 맞았으므로 UTC 판(setUTC…/getUTC…)으로 적는다
 * (R1 T1 과 같은 전제 · 보고서에 적음).
 *
 *   K1 scheduler_attendance 날짜 라벨: toLocaleDateString("ko-KR", {month:"long", day:"numeric", timeZone:"Asia/Seoul"})
 *      = srvKstMonthDayKo
 *   K2 sendWorkReminders 내일 창: tomorrow / tomorrowEnd / 요일 / todayStr = kstNextMidnightMs · kstWall · kstDayKey
 *   K3 processAutoNoShow 지난 날: todayStartUTC · 날마다 startUTC · dateStr · yearMonth = kstDayStartMs · kstDayNum · kstMonthKey
 *      srvNsYmdOf(옛 YYYYMMDD 문자열) = String(kstDayNum)
 *   K4 scheduler_contract: todayKstMidnight(setUTCHours) · D-15 · D0 · D-1 · D-2 · 3일 전 · D3 cutoff · retroToday
 *      = todayStartMs(kstDayStartMs) 와 DAY_MS 산술 · kstDayKey
 *   K5 M/D 라벨(notifications srvKstMd · scheduler_contract srvKstMd · slot_close · to_write dKST) = kstWall
 *   K6 scheduler 시·분(getHours/getMinutes on +9h, UTC 런타임) = kstWall
 *   K7 'YYYY-MM-DD' 키(jobs dateKey · slot_close kstDateKey · reopen toISOString.slice · slots kstDate · to_write ·
 *      flex_slots todayStr) = kstDayKey · reopen HH:MM = kstWall
 *   K8 slots srvHoursBeforeDeadlineMs: Date.UTC(y, m−1, d, h−9, mi) − n시간 = kstYmdStartMs(y,m,d) + 분 − n시간
 *      (없는 날짜 넘침까지 같다 — J09)
 *   R1 notifications 호출자(비슈퍼 분기): `adminIds.includes(c) || ownerId === c` = srvBizRelationOf(c, 비슈퍼 data, biz) !== null
 *      수신자: `adminIds.includes(u) || ownerId === u` = srvBizRelationOf(u, undefined, biz) !== null(역할을 보지 않는다)
 *   R2 idcard stillMember·authorizedBusinesses: `ownerId === u || (Array.isArray(adminIds) && adminIds.includes(u))`
 *      = srvBizRelationOf(u, undefined, biz) !== null — adminIds 가 배열이거나 없을 때(규칙이 보장하는 모양).
 *      배열이 아닌 값(문자열 등)은 규칙상 쓸 수 없어 범위 밖이며 보고서에 전제로 적는다.
 */
const {test} = require('node:test');
const assert = require('assert');
const {createFakeFirestore} = require('./consent_r4d_fakestore');
const {loadIndexClosure} = require('./auth_kakao_index_harness');

const NOW = Date.UTC(2026, 11, 4, 3, 0);
class HttpsError extends Error {
  constructor(code, message, details) { super(message); this.code = code; this.details = details; }
}
const QCON = {};
for (const k of ['log', 'info', 'warn', 'error', 'debug']) QCON[k] = () => {};
const F = createFakeFirestore({now: () => NOW});
const {exports: X} = loadIndexClosure(
  ['srvBizRelationOf', 'kstWall', 'kstDayKey', 'kstDayNum', 'kstMonthKey', 'kstDayStartMs', 'kstNextMidnightMs',
    'kstYmdStartMs', 'srvKstMonthDayKo', 'srvHoursBeforeDeadlineMs'],
  F, {HttpsError, console: QCON});

const KST = 9 * 60 * 60 * 1000;
const DAY = 24 * 60 * 60 * 1000;
const pad2 = (n) => String(n).padStart(2, '0');

// 표본: KST 자정 앞뒤 · 월말·연말·윤일 · 2000개 의사난수(고정 씨앗).
const SAMPLES = (() => {
  const out = [];
  const edges = [
    Date.UTC(2026, 11, 3, 14, 59, 59, 999), Date.UTC(2026, 11, 3, 15, 0, 0, 0), Date.UTC(2026, 11, 3, 15, 0, 0, 1),
    Date.UTC(2026, 11, 31, 14, 59, 59, 999), Date.UTC(2026, 11, 31, 15, 0), Date.UTC(2028, 1, 28, 15, 0),
    Date.UTC(2028, 1, 29, 14, 59, 59, 999), Date.UTC(2028, 1, 29, 15, 0), Date.UTC(2027, 0, 31, 15, 30),
    Date.UTC(2026, 0, 1, 0, 0), Date.UTC(2030, 5, 30, 23, 59, 59, 999), NOW,
  ];
  out.push(...edges);
  let s = 0x2c0ffee;
  const rnd = () => { s = (s * 1103515245 + 12345) & 0x7fffffff; return s / 0x7fffffff; };
  const lo = Date.UTC(2024, 0, 1);
  const hi = Date.UTC(2031, 0, 1);
  for (let i = 0; i < 2000; i++) out.push(Math.floor(lo + rnd() * (hi - lo)));
  return out;
})();

test('K1 날짜 라벨 = toLocaleDateString(ko-KR, Asia/Seoul)', () => {
  for (const t of SAMPLES) {
    const old = new Date(t).toLocaleDateString('ko-KR', {month: 'long', day: 'numeric', timeZone: 'Asia/Seoul'});
    assert.strictEqual(X.srvKstMonthDayKo(t), old, `t=${t}`);
  }
});

test('K2 내일 창·요일·오늘 키 = 옛 setDate/setHours 식(UTC 런타임)', () => {
  const KR_WEEKDAYS = ['일', '월', '화', '수', '목', '금', '토'];
  for (const t of SAMPLES) {
    const nowKST = new Date(t + KST);
    const tomorrowKST = new Date(nowKST);
    tomorrowKST.setUTCDate(tomorrowKST.getUTCDate() + 1);
    tomorrowKST.setUTCHours(0, 0, 0, 0);
    const tomorrowKSTEnd = new Date(tomorrowKST);
    tomorrowKSTEnd.setUTCHours(23, 59, 59, 999);
    const oTomorrow = tomorrowKST.getTime() - KST;
    const oTomorrowEnd = tomorrowKSTEnd.getTime() - KST;
    const oWeekday = KR_WEEKDAYS[tomorrowKST.getUTCDay()];
    const oToday = `${nowKST.getUTCFullYear()}-${pad2(nowKST.getUTCMonth() + 1)}-${pad2(nowKST.getUTCDate())}`;

    const tomorrow = X.kstNextMidnightMs(t);
    const tomorrowEnd = X.kstNextMidnightMs(tomorrow) - 1;
    assert.strictEqual(tomorrow, oTomorrow, `tomorrow t=${t}`);
    assert.strictEqual(tomorrowEnd, oTomorrowEnd, `tomorrowEnd t=${t}`);
    assert.strictEqual(KR_WEEKDAYS[X.kstWall(tomorrow).weekday], oWeekday, `weekday t=${t}`);
    assert.strictEqual(X.kstDayKey(t), oToday, `todayStr t=${t}`);
  }
});

test('K3 자동 노쇼 지난 날 · srvNsYmdOf = 옛 식', () => {
  for (const t of SAMPLES) {
    const nowKST = new Date(t + KST);
    const todayKSTMidnight = new Date(Date.UTC(nowKST.getUTCFullYear(), nowKST.getUTCMonth(), nowKST.getUTCDate()));
    const oTodayStart = todayKSTMidnight.getTime() - KST;
    const todayStart = X.kstDayStartMs(t);
    assert.strictEqual(todayStart, oTodayStart, `todayStart t=${t}`);
    for (let k = 1; k <= 3; k++) {
      const kstMid = new Date(todayKSTMidnight.getTime() - k * DAY);
      const oStart = kstMid.getTime() - KST;
      const oDateStr = `${kstMid.getUTCFullYear()}${pad2(kstMid.getUTCMonth() + 1)}${pad2(kstMid.getUTCDate())}`;
      const oYm = `${kstMid.getUTCFullYear()}-${pad2(kstMid.getUTCMonth() + 1)}`;
      const start = todayStart - k * DAY;
      assert.strictEqual(start, oStart);
      assert.strictEqual(String(X.kstDayNum(start)), oDateStr, `dateStr t=${t} k=${k}`);
      assert.strictEqual(X.kstMonthKey(start), oYm, `ym t=${t} k=${k}`);
    }
    // srvNsYmdOf: 옛 `new Date(ms + 9h)` 의 YYYYMMDD 문자열
    const d = new Date(t + KST);
    const oYmd = `${d.getUTCFullYear()}${pad2(d.getUTCMonth() + 1)}${pad2(d.getUTCDate())}`;
    assert.strictEqual(String(X.kstDayNum(t)), oYmd, `ymd t=${t}`);
  }
});

test('K4 계약 갱신·퇴사 창 = 옛 todayKST(setHours) − 9h 식(UTC 런타임)', () => {
  for (const t of SAMPLES) {
    // processLegacyResign: todayKstMidnight(setUTCHours)
    const k = new Date(t + KST);
    k.setUTCHours(0, 0, 0, 0);
    const oMidnight = k.getTime() - KST;
    const todayStartMs = X.kstDayStartMs(t);
    assert.strictEqual(todayStartMs, oMidnight, `midnight t=${t}`);

    const nowKST = new Date(t + KST);
    const todayKST = new Date(nowKST);
    todayKST.setUTCHours(0, 0, 0, 0);
    const d15StartKST = new Date(todayKST);
    d15StartKST.setUTCDate(d15StartKST.getUTCDate() + 15);
    const d15EndKST = new Date(d15StartKST);
    d15EndKST.setUTCHours(23, 59, 59, 999);
    const d0StartKST = new Date(todayKST);
    d0StartKST.setUTCDate(d0StartKST.getUTCDate() - 1);
    const old = {
      d15Start: d15StartKST.getTime() - KST,
      d15End: d15EndKST.getTime() - KST,
      d0Start: d0StartKST.getTime() - KST,
      d0End: todayKST.getTime() - KST,
      d1Start: todayKST.getTime() - 1 * DAY - KST,
      d1End: todayKST.getTime() - KST,
      d2Start: todayKST.getTime() - 2 * DAY - KST,
      d2End: todayKST.getTime() - 1 * DAY - KST,
      threeDaysAgo: todayKST.getTime() - 3 * DAY - KST,
      cutoff: todayKST.getTime() - KST,
      retroToday: `${todayKST.getUTCFullYear()}-${pad2(todayKST.getUTCMonth() + 1)}-${pad2(todayKST.getUTCDate())}`,
    };
    const neu = {
      d15Start: todayStartMs + 15 * DAY,
      d15End: todayStartMs + 16 * DAY - 1,
      d0Start: todayStartMs - DAY,
      d0End: todayStartMs,
      d1Start: todayStartMs - 1 * DAY,
      d1End: todayStartMs,
      d2Start: todayStartMs - 2 * DAY,
      d2End: todayStartMs - 1 * DAY,
      threeDaysAgo: todayStartMs - 3 * DAY,
      cutoff: todayStartMs,
      retroToday: X.kstDayKey(todayStartMs),
    };
    assert.deepStrictEqual(neu, old, `t=${t}`);
  }
});

test('K5 M/D 라벨 = 옛 (+9h).getUTCMonth()+1 / getUTCDate()', () => {
  for (const t of SAMPLES) {
    const k = new Date(t + KST);
    const oMd = `${k.getUTCMonth() + 1}/${k.getUTCDate()}`;
    const w = X.kstWall(t);
    assert.strictEqual(`${w.month}/${w.day}`, oMd, `t=${t}`);
  }
});

test('K6 스케줄러 시·분 = 옛 (+9h).getHours/getMinutes(UTC 런타임)', () => {
  for (const t of SAMPLES) {
    const nowKST = new Date(t + KST);
    const w = X.kstWall(t);
    assert.strictEqual(w.hour, nowKST.getUTCHours());
    assert.strictEqual(w.minute, nowKST.getUTCMinutes());
  }
});

test('K7 YYYY-MM-DD 키 · 다시 열기 HH:MM = 옛 식', () => {
  for (const t of SAMPLES) {
    const kst = new Date(t + KST);
    const oPad = `${kst.getUTCFullYear()}-${pad2(kst.getUTCMonth() + 1)}-${pad2(kst.getUTCDate())}`;
    const oIso = kst.toISOString().slice(0, 10);
    const key = X.kstDayKey(t);
    assert.strictEqual(key, oPad, `pad t=${t}`);
    assert.strictEqual(key, oIso, `iso t=${t}`);
    const w = X.kstWall(t);
    assert.strictEqual(`${pad2(w.hour)}${pad2(w.minute)}`, pad2(kst.getUTCHours()) + pad2(kst.getUTCMinutes()));
  }
});

test('K8 HOURS_BEFORE 마감 = 옛 Date.UTC(h−9) 식 · [J09] 없는 날짜는 넘기지 않고 null', () => {
  // [R6-T2 · J09] 예전 기대는 '2026-02-30' 처럼 없는 날짜를 Date.UTC 넘침(3/2)으로 받는 것까지 같았다. 판정 J09 —
  //   형식만 보는 날짜는 실제 달력 날짜(parseKstDayKey)로 엄격히 본다 → 없는 날짜는 null(마감 계산 0 · 쓰기 0).
  //   있는 날짜의 값은 옛 식과 그대로 같다.
  const realDay = (y, m, d) => { const t = new Date(Date.UTC(y, m - 1, d)); return t.getUTCFullYear() === y && t.getUTCMonth() === m - 1 && t.getUTCDate() === d; };
  const oldFn = (dateStr, startTime, hoursBefore) => {
    const dm0 = /^(\d{4})-(\d{2})-(\d{2})$/.exec(dateStr);
    const dm = dm0 && realDay(Number(dm0[1]), Number(dm0[2]), Number(dm0[3])) ? dm0 : null;
    const tm = typeof startTime === 'string' ? /^(\d{1,2}):(\d{2})$/.exec(startTime) : null;
    if (!dm || !tm || !Number.isFinite(hoursBefore)) return null;
    const h = Number(tm[1]);
    const mi = Number(tm[2]);
    if (h > 23 || mi > 59) return null;
    return Date.UTC(Number(dm[1]), Number(dm[2]) - 1, Number(dm[3]), h - 9, mi) - hoursBefore * 60 * 60 * 1000;
  };
  const dates = ['2026-12-04', '2026-12-31', '2027-01-01', '2028-02-29', '2026-02-30', '2026-13-01', '2026-00-10',
    '2026-1-01', 'x', ''];
  const times = ['00:00', '08:59', '09:00', '9:05', '23:59', '24:00', '12:60', '7', null, 900];
  const hbs = [0, 1, 2, 24, 48, 0.5, -3, NaN, Infinity];
  for (const d of dates) for (const st of times) for (const hb of hbs) {
    assert.strictEqual(X.srvHoursBeforeDeadlineMs(d, st, hb), oldFn(d, st, hb), `${d} ${st} ${hb}`);
  }
  assert.strictEqual(X.srvHoursBeforeDeadlineMs('2026-02-30', '09:00', 2), null, 'J09 없는 날짜');
  assert.strictEqual(X.srvHoursBeforeDeadlineMs('2027-02-29', '09:00', 2), null, 'J09 평년 2/29');
  assert.notStrictEqual(X.srvHoursBeforeDeadlineMs('2028-02-29', '09:00', 2), null, '윤년 2/29 는 있다');
});

const BIZ = [
  undefined, {}, {ownerId: 'o'}, {ownerId: 'o', adminIds: []}, {ownerId: 'o', adminIds: ['a', 'b']},
  {adminIds: ['a']}, {ownerId: 'a', adminIds: ['a']}, {ownerId: null, adminIds: null},
];
const CALLERS = ['o', 'a', 'b', 'x', ''];
const NON_SUPER = [undefined, {}, {role: 'USER'}, {role: 'BUSINESS_ADMIN'}, {role: 'super_admin'}];

test('R1 알림 호출자·수신자 관계 = 옛 adminIds/ownerId 손 판정', () => {
  for (const biz of BIZ) {
    const adminIds = (biz?.adminIds) ?? [];
    const ownerId = biz?.ownerId;
    for (const c of CALLERS) {
      const old = adminIds.includes(c) || ownerId === c;
      for (const cd of NON_SUPER) {
        assert.strictEqual(X.srvBizRelationOf(c, cd, biz) !== null, old, `caller ${c} ${JSON.stringify(cd)} ${JSON.stringify(biz)}`);
      }
      // 수신자: 역할을 보지 않는다(callerData 없이).
      assert.strictEqual(X.srvBizRelationOf(c, undefined, biz) !== null, old, `recipient ${c} ${JSON.stringify(biz)}`);
    }
  }
});

test('R2 신분증 열람 소속 판정 = 옛 ownerId || Array.isArray(adminIds) && includes', () => {
  for (const biz of BIZ.filter((b) => b !== undefined)) {
    for (const c of CALLERS) {
      const old = biz.ownerId === c || (Array.isArray(biz.adminIds) && biz.adminIds.includes(c));
      assert.strictEqual(X.srvBizRelationOf(c, undefined, biz) !== null, old, `${c} ${JSON.stringify(biz)}`);
    }
  }
});
