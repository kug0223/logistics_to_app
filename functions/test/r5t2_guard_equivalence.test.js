'use strict';
/**
 * [R5-T2 · 2026-12-04] 서버 공용 마감 — 루트 순수 모듈 KST 손 식 → kst_core · common 손 식 → common/kst ·
 * common/authz·time 흡수(guard·kst) 의 같은-답 시험.
 *
 * 옛 식은 옮기기 전 원문을 그대로 옮겨 적은 사본이다(타입 표기만 뺌 · 원문 사본 D:/AlFit-evidence/refactor/r5t2/pre/).
 *
 *   K1 kst_core.kstDateNum · kstWeekdayKo = 옛 commitment_dates 정본(+9h getUTC…) — commitment_dates 가 같은 함수를 다시 내보낸다
 *      · kst_core.KST_OFFSET_MS = common/kst SRV_KST_MS · 옛 srvKstDateNumNs(지운 사본) = srvKstDateNum
 *   K2 kst_core.utcDayNum = 옛 commitment_dates.utcMsToDayNum 본문 · utcYmdParts = 옛 contract_period UTC 성분 조립
 *   K3 contract_period.kstDayOfMs · kstDayToMs · contractPeriodEndKstDay = 옛 원문 사본(기간 유형 전부 × 시작일 표본)
 *   K4 legal_publication.kstMidnightMs = 옛 floor 식 · consent_r4.cr4KstMidnightMs(import 0 · 표식) = kst_core.kstFloorMidnightMs ·
 *      consent_r4.cr4KstYmdMs(실재 날짜) = kst_core.kstYmdToMs
 *   K5 resign_agg.resignKstDayNumber · resignCeilKstMidnightSeconds = 옛 초 단위 식(경계·음수·나노초)
 *   K6 wage_day_projection.isKstDayWindow = 옛 (start + 9h) % 하루 식 · kstEpochDayNum = 옛 kstDayKey(epoch 일)
 *   K7 signup_core.ageKst = 옛 new Date(now + 9h).getUTC… 식
 *   K8 auth_kakao 가입 월 = 옛 new Date(since + 9 * 3600e3).toISOString().slice(0, 7)(잘못된 시각이면 둘 다 RangeError)
 *   K9 common: attendance kstDateStr = kstYmdCompact · noshow 영구 제한 경계 = kstYmdStartMs(9999, 1, 1) ·
 *      payroll 최저임금 연도 = kstWall(t).year
 *   K10 cancel.ts 지운 사본 srvKstWeekdayKoNs(KST_WEEKDAY_KO[kstWall(t).weekday]) = srvKstWeekdayKo(정본 kstWeekdayKo)
 *   R1 지운 srvAssertPostingAuthorityInTx(호출 0 · 원문 사본) = authorizeBusinessInTx(canManageTo) — 사람 × 사업장 매트릭스
 */
const {test} = require('node:test');
const assert = require('assert');
const path = require('path');
const {createFakeFirestore} = require('./consent_r4d_fakestore');
const {loadIndexClosure} = require('./auth_kakao_index_harness');

const LIB = path.join(__dirname, '..', 'lib');
const core = require(path.join(LIB, 'kst_core.js'));
const cd = require(path.join(LIB, 'commitment_dates.js'));
const cp = require(path.join(LIB, 'contract_period.js'));
const lp = require(path.join(LIB, 'legal_publication.js'));
const cr4 = require(path.join(LIB, 'consent_r4.js'));
const ra = require(path.join(LIB, 'resign_agg.js'));
const wdp = require(path.join(LIB, 'wage_day_projection.js'));
const sc = require(path.join(LIB, 'auth', 'signup_core.js'));

const RealDate = Date;
let NOW = RealDate.UTC(2026, 11, 4, 3, 0);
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
const {exports: X} = loadIndexClosure(
  ['SRV_KST_MS', 'srvKstDateNum', 'srvKstWeekdayKo', 'kstYmdCompact', 'kstYmdStartMs', 'kstWall', 'authorizeBusinessInTx'],
  F, {HttpsError, console: QCON, Date: FakeDate});

const KST = 9 * 60 * 60 * 1000;
const DAY = 24 * 60 * 60 * 1000;

// 표본: KST 자정 앞뒤 · 월말·연말·윤일 · 요일 7개 · 연 1000/9999 근처 · 음수 · 2000 의사난수(고정 씨앗).
const SAMPLES = (() => {
  const out = [
    RealDate.UTC(2026, 11, 3, 14, 59, 59, 999), RealDate.UTC(2026, 11, 3, 15, 0, 0, 0), RealDate.UTC(2026, 11, 3, 15, 0, 0, 1),
    RealDate.UTC(2026, 11, 31, 14, 59, 59, 999), RealDate.UTC(2026, 11, 31, 15, 0), RealDate.UTC(2028, 1, 28, 15, 0),
    RealDate.UTC(2028, 1, 29, 14, 59, 59, 999), RealDate.UTC(2028, 1, 29, 15, 0), RealDate.UTC(2027, 0, 31, 15, 30),
    RealDate.UTC(2026, 0, 1, 0, 0), RealDate.UTC(2030, 5, 30, 23, 59, 59, 999), NOW, 0, -1, 1.5, -DAY - 1,
    RealDate.UTC(1000, 0, 1, 0, 0), RealDate.UTC(9998, 11, 31, 14, 59, 59, 999), RealDate.UTC(9998, 11, 31, 15, 0),
    RealDate.UTC(9999, 11, 31, 14, 59), RealDate.UTC(1969, 11, 31, 15, 0), RealDate.UTC(1960, 1, 29, 14, 59, 59, 999),
  ];
  for (let d = 0; d < 7; d++) out.push(RealDate.UTC(2026, 10, 30 + d, 14, 59), RealDate.UTC(2026, 10, 30 + d, 15, 0));
  let s = 0x5c0ffee;
  const rnd = () => { s = (s * 1103515245 + 12345) & 0x7fffffff; return s / 0x7fffffff; };
  const lo = RealDate.UTC(1990, 0, 1);
  const hi = RealDate.UTC(2040, 0, 1);
  for (let i = 0; i < 2000; i++) out.push(Math.floor(lo + rnd() * (hi - lo)));
  return out;
})();
const ODD = [NaN, Infinity, -Infinity, 8.64e15 + 1];
const same = (a, b, m) => assert.ok(Object.is(a, b), `${m}: ${a} !== ${b}`);

// ── 옛 원문 사본 ───────────────────────────────────────────────────────────
const OLD_KST_OFFSET_MS = 9 * 3600 * 1000; // commitment_dates
const OLD_WEEKDAY = ['일', '월', '화', '수', '목', '금', '토'];
function oldKstDateNum(d) {
  const kst = new RealDate(d.getTime() + OLD_KST_OFFSET_MS);
  return kst.getUTCFullYear() * 10000 + (kst.getUTCMonth() + 1) * 100 + kst.getUTCDate();
}
function oldKstWeekdayKo(d) {
  const kst = new RealDate(d.getTime() + OLD_KST_OFFSET_MS);
  return OLD_WEEKDAY[kst.getUTCDay()];
}
function oldSrvKstDateNumNs(d) { // common/time.ts 사본(지움)
  const k = new RealDate(d.getTime() + 9 * 60 * 60 * 1000);
  return k.getUTCFullYear() * 10000 + (k.getUTCMonth() + 1) * 100 + k.getUTCDate();
}
function oldUtcMsToDayNum(ms) {
  const d = new RealDate(ms);
  return d.getUTCFullYear() * 10000 + (d.getUTCMonth() + 1) * 100 + d.getUTCDate();
}
// contract_period 옛 원문
const CP_KST = 9 * 60 * 60 * 1000;
const CP_MONTHS = {'1month': 1, '3months': 3, '6months': 6, '1year': 12};
const CP_DAYS = {'15days': 15};
function oldKstDayOfMs(ms) {
  const shifted = new RealDate(ms + CP_KST);
  return {year: shifted.getUTCFullYear(), month: shifted.getUTCMonth() + 1, day: shifted.getUTCDate()};
}
function oldKstDayToMs(d) { return RealDate.UTC(d.year, d.month - 1, d.day) - CP_KST; }
function oldLastDayOfMonth(year, month) { return new RealDate(RealDate.UTC(year, month, 0)).getUTCDate(); }
function oldContractPeriodEndKstDay(start, periodType) {
  if (!periodType) return null;
  const days = CP_DAYS[periodType];
  if (days !== undefined) {
    const ms = RealDate.UTC(start.year, start.month - 1, start.day + days - 1);
    const d = new RealDate(ms);
    return {year: d.getUTCFullYear(), month: d.getUTCMonth() + 1, day: d.getUTCDate()};
  }
  const months = CP_MONTHS[periodType];
  if (months === undefined) return null;
  const rawMonth = start.month + months;
  const targetYear = start.year + Math.floor((rawMonth - 1) / 12);
  const targetMonth = ((rawMonth - 1) % 12) + 1;
  const lastDay = oldLastDayOfMonth(targetYear, targetMonth);
  if (start.day > lastDay) return {year: targetYear, month: targetMonth, day: lastDay};
  const prev = new RealDate(RealDate.UTC(targetYear, targetMonth - 1, start.day) - 24 * 60 * 60 * 1000);
  return {year: prev.getUTCFullYear(), month: prev.getUTCMonth() + 1, day: prev.getUTCDate()};
}
const oldLegalKstMidnight = (ms) => Math.floor((ms + 9 * 60 * 60 * 1000) / DAY) * DAY - 9 * 60 * 60 * 1000;
// resign_agg 옛 원문(초)
const RS_DAY = 86400; const RS_KST = 9 * 3600;
const oldResignDay = (t) => Math.floor((t.seconds + RS_KST) / RS_DAY);
function oldResignCeil(seconds, nanoseconds) {
  const k = seconds + RS_KST;
  const rem = ((k % RS_DAY) + RS_DAY) % RS_DAY;
  const midK = rem === 0 && nanoseconds === 0 ? k : k - rem + RS_DAY;
  return midK - RS_KST;
}
// wage_day_projection 옛 원문
const WD_KST = 9 * 3600 * 1000; const WD_DAY = 24 * 3600 * 1000;
const oldIsKstDayWindow = (startMs, endMs) => typeof startMs === 'number' && typeof endMs === 'number' &&
  Number.isInteger(startMs) && (startMs + WD_KST) % WD_DAY === 0 && endMs - startMs === WD_DAY;
const oldWdKstDayKey = (ms) => Math.floor((ms + WD_KST) / WD_DAY);
// signup_core 옛 원문
const HOUR = 60 * 60 * 1000;
function oldAgeKst(yyyymmdd, nowMs) {
  if (!/^\d{8}$/.test(yyyymmdd)) return -1;
  const today = new RealDate(nowMs + 9 * HOUR);
  const by = parseInt(yyyymmdd.substring(0, 4), 10);
  const bm = parseInt(yyyymmdd.substring(4, 6), 10);
  const bd = parseInt(yyyymmdd.substring(6, 8), 10);
  return today.getUTCFullYear() - by -
    (today.getUTCMonth() + 1 < bm || (today.getUTCMonth() + 1 === bm && today.getUTCDate() < bd) ? 1 : 0);
}
const outOf = (fn) => { try { return 'v:' + fn(); } catch (e) { return 'e:' + e.constructor.name; } };

test('K1 kstDateNum · kstWeekdayKo = 옛 commitment_dates 정본 · 오프셋 상수 · 지운 사본', () => {
  assert.strictEqual(cd.kstDateNum, core.kstDateNum);
  assert.strictEqual(cd.kstWeekdayKo, core.kstWeekdayKo);
  assert.strictEqual(cd.KST_OFFSET_MS, OLD_KST_OFFSET_MS);
  assert.deepStrictEqual(cd.KST_WEEKDAY_KO, OLD_WEEKDAY);
  assert.strictEqual(core.KST_OFFSET_MS, X.SRV_KST_MS);
  for (const t of [...SAMPLES, ...ODD]) {
    const d = new RealDate(t);
    same(core.kstDateNum(d), oldKstDateNum(d), `num ${t}`);
    same(core.kstWeekdayKo(d), oldKstWeekdayKo(d), `wkd ${t}`);
    same(X.srvKstDateNum(d), oldSrvKstDateNumNs(d), `ns ${t}`);
  }
});

test('K2 utcDayNum · utcYmdParts = 옛 UTC 성분 조립', () => {
  for (const t of [...SAMPLES, ...ODD]) {
    same(core.utcDayNum(t), oldUtcMsToDayNum(t), `daynum ${t}`);
    const d = new RealDate(t);
    const p = core.utcYmdParts(t);
    same(p.year, d.getUTCFullYear(), `y ${t}`); same(p.month, d.getUTCMonth() + 1, `m ${t}`); same(p.day, d.getUTCDate(), `d ${t}`);
    assert.deepStrictEqual(Object.keys(p), ['year', 'month', 'day']);
  }
});

test('K3 contract_period — kstDayOfMs · kstDayToMs · contractPeriodEndKstDay = 옛 원문', () => {
  for (const t of [...SAMPLES, ...ODD]) {
    const a = cp.kstDayOfMs(t); const b = oldKstDayOfMs(t);
    assert.deepStrictEqual(Object.keys(a), Object.keys(b));
    for (const k of Object.keys(b)) same(a[k], b[k], `${k} ${t}`);
  }
  const TYPES = ['1month', '3months', '6months', '1year', '15days', 'custom', '', null, undefined, 'x'];
  const starts = [];
  for (let y of [2024, 2025, 2026, 2027, 2028]) for (let m = 1; m <= 12; m++) for (const d of [1, 15, 28, 29, 30, 31]) starts.push({year: y, month: m, day: d});
  starts.push({year: 2026, month: 13, day: 1}, {year: 2026, month: 0, day: 0}, {year: NaN, month: 1, day: 1});
  for (const s of starts) {
    same(cp.kstDayToMs(s), oldKstDayToMs(s), `toMs ${JSON.stringify(s)}`);
    for (const ty of TYPES) {
      assert.deepStrictEqual(cp.contractPeriodEndKstDay(s, ty), oldContractPeriodEndKstDay(s, ty), `${JSON.stringify(s)} ${ty}`);
    }
  }
});

test('K4 legal_publication · consent_r4 KST 자정 · 날짜 → 0시', () => {
  for (const t of [...SAMPLES, ...ODD]) {
    same(lp.kstMidnightMs(t), oldLegalKstMidnight(t), `legal ${t}`);
    same(cr4.cr4KstMidnightMs(t), core.kstFloorMidnightMs(t), `cr4 ${t}`);
  }
  for (const t of SAMPLES) {
    const p = core.kstYmdParts(t);
    const s = `${String(p.year).padStart(4, '0')}-${String(p.month).padStart(2, '0')}-${String(p.day).padStart(2, '0')}`;
    if (p.year < 1000) continue;
    same(cr4.cr4KstYmdMs(s), core.kstYmdToMs(p.year, p.month, p.day), s);
  }
});

test('K5 resign_agg 초 단위 KST 일 번호 · 올림 자정 = 옛 식', () => {
  const secs = [];
  for (const t of SAMPLES) secs.push(Math.floor(t / 1000));
  secs.push(-62135596800, 253402300799, -32400, -32401, 54000, 54000 - 1, 0);
  for (const s of secs) {
    for (const ns of [0, 1, 999999999]) {
      same(ra.resignKstDayNumber({seconds: s, nanoseconds: ns}), oldResignDay({seconds: s, nanoseconds: ns}), `day ${s}`);
      same(ra.resignCeilKstMidnightSeconds(s, ns), oldResignCeil(s, ns), `ceil ${s}/${ns}`);
    }
  }
});

test('K6 wage_day_projection — isKstDayWindow · KST epoch 일 = 옛 식', () => {
  const pairs = [];
  for (const t of SAMPLES) {
    const m = core.kstFloorMidnightMs(t);
    pairs.push([m, m + WD_DAY], [t, t + WD_DAY], [m, m + WD_DAY - 1], [m + 1, m + 1 + WD_DAY]);
  }
  pairs.push(['0', 1], [0.5, WD_DAY + 0.5], [NaN, NaN], [-WD_KST, WD_DAY - WD_KST], [-WD_KST - WD_DAY, -WD_KST]);
  for (const [a, b] of pairs) same(wdp.isKstDayWindow(a, b), oldIsKstDayWindow(a, b), `${a},${b}`);
  for (const t of [...SAMPLES, ...ODD]) same(core.kstEpochDayNum(t), oldWdKstDayKey(t), `epoch ${t}`);
});

test('K7 signup_core.ageKst = 옛 식', () => {
  const births = ['19900101', '20000229', '20081203', '20081204', '20081205', '19991231', '2000013', 'abcdefgh', '20261204'];
  for (const t of [...SAMPLES, NaN]) for (const b of births) same(sc.ageKst(b, t), oldAgeKst(b, t), `${b} ${t}`);
});

test('K8 auth_kakao 가입 월 = 옛 toISOString().slice(0, 7)', () => {
  for (const t of [...SAMPLES, ...ODD]) {
    assert.strictEqual(outOf(() => core.kstWallIsoOfMs(t).slice(0, 7)),
      outOf(() => new RealDate(t + 9 * 3600e3).toISOString().slice(0, 7)), `${t}`);
  }
});

test('K9 common 손 식 → kst 장치(attendance · noshow · payroll)', () => {
  for (const t of [...SAMPLES, ...ODD]) {
    const d = new RealDate(t + KST);
    const oldStr = `${d.getUTCFullYear()}${String(d.getUTCMonth() + 1).padStart(2, '0')}` +
      `${String(d.getUTCDate()).padStart(2, '0')}`;
    same(X.kstYmdCompact(t), oldStr, `compact ${t}`);
    same(X.kstWall(t).year, new RealDate(t + 9 * 60 * 60 * 1000).getUTCFullYear(), `year ${t}`);
  }
  same(X.kstYmdStartMs(9999, 1, 1), RealDate.UTC(9999, 0, 1) - 9 * 60 * 60 * 1000, 'permanent');
});

test('K10 cancel 요일 사본(지움) = srvKstWeekdayKo', () => {
  for (const t of [...SAMPLES, ...ODD]) {
    const d = new RealDate(t);
    assert.strictEqual(outOf(() => X.srvKstWeekdayKo(d)), outOf(() => OLD_WEEKDAY[X.kstWall(d.getTime()).weekday]), `${t}`);
  }
});

// ── 인가 ─────────────────────────────────────────────────────────────────
async function outcome(fn) {
  try {
    await fn();
    return 'ok';
  } catch (e) {
    return `${e.code || 'Error'}:${e.message}`;
  }
}
function seed() {
  F.reset();
  F.put('businesses/b1', {name: 'b1', ownerId: 'own', adminIds: ['own', 'adm']});
  F.put('businesses/b2', {name: 'b2', ownerId: 'own2', adminIds: ['own2']});
  F.put('users/sa', {role: 'SUPER_ADMIN'});
  F.put('users/own', {role: 'BUSINESS_ADMIN', accountStatus: 'active'});
  F.put('users/adm', {role: 'BUSINESS_ADMIN'});
  const flags = {subTo: {canManageTo: true}, subNone: {}, subFalse: {canManageTo: false}, subWage: {canManageWage: true}};
  for (const [u, p] of Object.entries(flags)) {
    F.put(`users/${u}`, {role: 'USER', accountStatus: 'active', subAdminBusinessIds: ['b1']});
    F.put(`businesses/b1/members/${u}`, {uid: u, permissions: p});
  }
  F.put('users/stale', {role: 'USER', accountStatus: 'active', subAdminBusinessIds: ['b1']});
  F.put('users/legacy', {role: 'USER', accountStatus: 'active', subAdminOf: 'b1'});
  F.put('businesses/b1/members/legacy', {uid: 'legacy', permissions: {canManageTo: true}});
  F.put('users/own2', {role: 'BUSINESS_ADMIN', accountStatus: 'active', subAdminBusinessIds: ['b1']});
  F.put('businesses/b1/members/own2', {uid: 'own2', permissions: {}});
  F.put('users/plain', {role: 'USER', accountStatus: 'active'});
  F.put('users/pend', {role: 'USER', accountStatus: 'registration_pending', subAdminBusinessIds: ['b1']});
  F.put('businesses/b1/members/pend', {uid: 'pend', permissions: {canManageTo: true}});
  F.put('users/rowOnly', {role: 'USER', accountStatus: 'active'});
  F.put('businesses/b1/members/rowOnly', {uid: 'rowOnly', permissions: {canManageTo: true}});
}
const PEOPLE = ['sa', 'own', 'adm', 'subTo', 'subNone', 'subFalse', 'subWage', 'stale', 'legacy', 'own2', 'plain', 'pend',
  'rowOnly', 'ghost'];
const BIZ = ['b1', 'b2', 'bNone'];

test('R1 지운 srvAssertPostingAuthorityInTx(사본 · +J03 판정표) = authorizeBusinessInTx(canManageTo)', async () => {
  seed();
  const db = F.db;
  // common/authz.ts 원문 사본(호출 0 이라 R5 에서 지움)
  const oldPosting = async (tx, callerUid, businessId) => {
    const bizRef = db.collection('businesses').doc(businessId);
    const [callerSnap, bizSnap, memberSnap] = await Promise.all([
      tx.get(db.collection('users').doc(callerUid)),
      tx.get(bizRef),
      tx.get(bizRef.collection('members').doc(callerUid)),
    ]);
    const caller = callerSnap.data();
    if (caller?.role === 'SUPER_ADMIN') return;
    // [R6-T2 · J03] 거래 안도 거래 밖과 같은 판정표 — 승인 대기 거절 · 사업장 없음 not-found · 현재 멤버 행 필수.
    if (caller?.accountStatus !== undefined && caller.accountStatus !== 'active') {
      throw new HttpsError('permission-denied', '계정 승인 대기 중입니다. 승인 후 이용 가능합니다.');
    }
    if (!bizSnap.exists) throw new HttpsError('not-found', '사업장을 찾을 수 없습니다.');
    const biz = bizSnap.data();
    const adminIds = biz?.adminIds ?? [];
    if (biz?.ownerId === callerUid || adminIds.includes(callerUid)) return;
    const assigned = (caller?.subAdminBusinessIds ?? []).includes(businessId) || caller?.subAdminOf === businessId;
    const perms = memberSnap.data()?.permissions ?? {};
    if (!assigned || !memberSnap.exists || perms.canManageTo !== true) throw new HttpsError('permission-denied', 'TO 관리 권한이 없습니다.');
  };
  const inTx = (fn) => outcome(() => db.runTransaction((tx) => fn(tx)));
  const seen = new Set();
  for (const u of PEOPLE) {
    for (const b of BIZ) {
      const a = await inTx((tx) => oldPosting(tx, u, b));
      assert.strictEqual(await inTx((tx) => X.authorizeBusinessInTx(tx, u, b, {perm: 'canManageTo'})), a, `${u}@${b}`);
      seen.add(a);
    }
  }
  assert.ok(seen.has('ok') && seen.has('permission-denied:TO 관리 권한이 없습니다.'));
});
