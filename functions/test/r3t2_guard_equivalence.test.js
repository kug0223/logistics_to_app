'use strict';
/**
 * [R3-T2 · 2026-12-04] attendance·wage 손 인가·KST → 장치 옮김의 같은-답 시험.
 *
 * 옛 식은 옮기기 전 원문을 그대로 옮겨 적은 사본이다. 런타임 지역 시각 식(getFullYear 등)은 Cloud Functions
 * 런타임(UTC)에서만 맞았으므로 UTC 판(getUTC…)으로 적는다(R1·R2 와 같은 전제 · 보고서에 적음).
 * 숫자 입력은 NaN·Infinity·Date 범위 밖 큰 수까지 넣는다(문서 id·로그 글자가 옛 식과 글자까지 같아야 한다).
 *
 *   K1 kstYmdCompact / kstYearMonthLoose = 옛 `${(+9h).getUTCFullYear()}${MM}${DD}` · `${연}-${MM}`(checkin rid·dateStr·
 *      replayId · noshow ds·dateStr·yearMonth·serverYearMonth · checkin yearMonth 안전망 · wage_confirm yearMonth)
 *   K2 kstEpochDay = 옛 Math.floor((ms + 9h) / 86400000)(checkin 날짜 범위 검사)
 *   K3 kstWallIso = 옛 new Date(ms + 9h).toISOString()(noshow 로그) — 잘못된 시각은 둘 다 RangeError
 *   K4 kstDayStartMs(now) = 옛 IIFE(+9h · setUTCHours(0) · −9h)(admin_batch · checkin 5곳 · noshow 3곳) · tax_identity
 *      srvKstMidnightMsOf · staffing srvHomeKSTMidnight
 *   K5 attendance/shared 근무일 같음 = 옛 Date.UTC(KST 연·월·일) 같음
 *   K6 reads 월 범위 = 옛 Date.UTC(y, m−1|m, 1) − 9h · wage_confirm srvReadPayrollMonthInTx 범위
 *   K7 parseKstMonthKey = 옛 'YYYY-MM' 검사 3꼴(reads isValidYearMonth · payroll 원장 · wage_confirm 확정 입력 — String 변환 포함)
 *   K8 staffing srvHomeDateStr = 옛 String(연)+MM+DD · checkin srvKstHhmm · 영구 제한 연도 = 옛 식
 *   K9 noshow srvNsDayParts.startMs = 옛 Date.UTC(y,m−1,d) − 9h(잘못된 키 포함)
 *   K10 wage_confirm 연·월(kstWall) = 옛 (+9h).getUTCFullYear/Month+1 · srvCalculatePaymentDueDate 기준일 = 옛 식(UTC 런타임)
 *   K11 payroll 효력 시작일 검사: typeof + 정규식 + srvIsRealCalendarDate = typeof + srvIsRealCalendarDate
 *   S1 requireSuperAdmin = noshow·payroll 손 코드 3꼴(role ?? '' · data()?.["role"] · !exists || get("role"))
 *   R1 관계 블록(assertBizAdmin → 역할 SUPER_ADMIN · adminIds · ownerId 면제 → members 플래그 1개) = authorizeBusiness(perm)
 *      (interim 4곳 임금 문구 · checkin·noshow 근로자 · staffing 충원 TO) — 사람 × 사업장 매트릭스
 *   R2 srvHasWageAuthorityInTx(거래 안 · 참/거짓) = 옮기기 전 본문
 *   R3 `adminIds.includes(u) || ownerId === u`(reads·checkin·wage_confirm·payroll) ·
 *      `ownerId === u || (Array.isArray(adminIds) && adminIds.includes(u))`(tax_identity) = srvBizRelationOf(u, undefined, biz) !== null
 *      (adminIds 가 배열이거나 없을 때 — 규칙이 보장하는 모양. 배열 아닌 값은 범위 밖 · 보고서에 전제로 적음)
 */
const {test} = require('node:test');
const assert = require('assert');
const {createFakeFirestore} = require('./consent_r4d_fakestore');
const {loadIndexClosure} = require('./auth_kakao_index_harness');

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
  ['kstYmdCompact', 'kstYearMonthLoose', 'kstEpochDay', 'kstWallIso', 'kstDayStartMs', 'kstMonthRangeMs', 'kstWall',
    'parseKstMonthKey', 'srvIsRealCalendarDate', 'srvBizRelationOf', 'isSuperAdmin', 'requireSuperAdmin',
    'authorizeBusiness', 'assertBizAdmin', 'srvHasWageAuthorityInTx', 'srvHomeDateStr', 'srvHomeKSTMidnight',
    'srvKstHhmm', 'srvNsDayParts', 'srvKstMidnightMsOf', 'srvCalculatePaymentDueDate', 'srvReviewRequestKeyOf',
    'srvPayrollMonthKeyOf'],
  F, {HttpsError, console: QCON, Date: FakeDate});

const KST = 9 * 60 * 60 * 1000;
const DAY = 24 * 60 * 60 * 1000;
const pad2 = (n) => String(n).padStart(2, '0');

// 표본: KST 자정 앞뒤 · 월말·연말·윤일 · 연 1000 미만/9999 넘김 · NaN·Infinity·Date 범위 밖 · 2000 의사난수(고정 씨앗).
const SAMPLES = (() => {
  const out = [
    RealDate.UTC(2026, 11, 3, 14, 59, 59, 999), RealDate.UTC(2026, 11, 3, 15, 0, 0, 0), RealDate.UTC(2026, 11, 3, 15, 0, 0, 1),
    RealDate.UTC(2026, 11, 31, 14, 59, 59, 999), RealDate.UTC(2026, 11, 31, 15, 0), RealDate.UTC(2028, 1, 28, 15, 0),
    RealDate.UTC(2028, 1, 29, 14, 59, 59, 999), RealDate.UTC(2028, 1, 29, 15, 0), RealDate.UTC(2027, 0, 31, 15, 30),
    RealDate.UTC(2026, 0, 1, 0, 0), RealDate.UTC(2030, 5, 30, 23, 59, 59, 999), NOW, 0, -1, -KST, 1.5,
    RealDate.UTC(999, 11, 31, 15, 0), RealDate.UTC(9999, 11, 31, 14, 59), RealDate.UTC(9999, 11, 31, 15, 0),
    8.64e15 - KST, 8.64e15, -8.64e15, 1e17, -1e17,
  ];
  let s = 0x3c0ffee;
  const rnd = () => { s = (s * 1103515245 + 12345) & 0x7fffffff; return s / 0x7fffffff; };
  const lo = RealDate.UTC(2024, 0, 1);
  const hi = RealDate.UTC(2031, 0, 1);
  for (let i = 0; i < 2000; i++) out.push(Math.floor(lo + rnd() * (hi - lo)));
  return out;
})();
const ODD = [NaN, Infinity, -Infinity];

test('K1 kstYmdCompact · kstYearMonthLoose = 옛 손 조립(글자까지 · NaN 포함)', () => {
  for (const t of [...SAMPLES, ...ODD]) {
    const d = new RealDate(t + KST);
    const oYmd = `${d.getUTCFullYear()}${String(d.getUTCMonth() + 1).padStart(2, '0')}${String(d.getUTCDate()).padStart(2, '0')}`;
    const oYm = `${d.getUTCFullYear()}-${String(d.getUTCMonth() + 1).padStart(2, '0')}`;
    assert.strictEqual(X.kstYmdCompact(t), oYmd, `ymd ${t}`);
    assert.strictEqual(X.kstYearMonthLoose(t), oYm, `ym ${t}`);
    // Date 입력(checkin 안전망 · workDate.toDate())
    assert.strictEqual(X.kstYearMonthLoose(new FakeDate(t)), oYm, `ym Date ${t}`);
  }
  assert.strictEqual(X.kstYmdCompact(NaN), 'NaNNaNNaN');
});

test('K2 kstEpochDay = 옛 Math.floor((ms + 9h) / 86400000) · 범위 밖 큰 수도 같다', () => {
  for (const t of [...SAMPLES, ...ODD]) {
    assert.ok(Object.is(X.kstEpochDay(t), Math.floor((t + KST) / 86400000)), `${t}`);
  }
  // checkin 날짜 범위 검사 두 줄이 같은 답(미래 +1 · 7일 전)
  for (const now of SAMPLES.slice(0, 200)) {
    for (const w of [...SAMPLES.slice(0, 200), ...ODD]) {
      const oN = Math.floor((now + KST) / 86400000);
      const oW = Math.floor((w + KST) / 86400000);
      const nN = X.kstEpochDay(now);
      const nW = X.kstEpochDay(w);
      assert.strictEqual(nW > nN + 1, oW > oN + 1);
      assert.strictEqual(nW < nN - 7, oW < oN - 7);
    }
  }
});

test('K3 kstWallIso = 옛 new Date(ms + 9h).toISOString() · 잘못된 시각은 둘 다 RangeError', () => {
  for (const t of SAMPLES) {
    let o; let oe = null;
    try { o = new RealDate(t + KST).toISOString(); } catch (e) { oe = e.constructor.name; }
    let n; let ne = null;
    try { n = X.kstWallIso(t); } catch (e) { ne = e.constructor.name; }
    assert.strictEqual(ne, oe, `${t}`);
    assert.strictEqual(n, o, `${t}`);
  }
  assert.throws(() => X.kstWallIso(NaN), RangeError);
});

test('K4 오늘 KST 자정 = 옛 IIFE · tax_identity srvKstMidnightMsOf · staffing srvHomeKSTMidnight', () => {
  for (const t of SAMPLES) {
    const old = (() => { const d = new RealDate(t + KST); d.setUTCHours(0, 0, 0, 0); return d.getTime() - KST; })();
    assert.ok(Object.is(X.kstDayStartMs(t), old), `iife ${t}`);
    if (Number.isFinite(old)) {
      assert.strictEqual(X.srvKstMidnightMsOf(F.Ts.fromMillis(t)), old, `tax ${t}`);
      NOW = t;
      const kst = new RealDate(t + KST);
      const oHome = RealDate.UTC(kst.getUTCFullYear(), kst.getUTCMonth(), kst.getUTCDate()) - KST;
      assert.ok(Object.is(X.srvHomeKSTMidnight().getTime(), new RealDate(oHome).getTime()), `home ${t}`);
    }
  }
  NOW = RealDate.UTC(2026, 11, 4, 3, 0);
});

test('K5 attendance/shared 근무일 같음 = 옛 Date.UTC(KST 연·월·일) 같음', () => {
  const day = (ms) => { const k = new RealDate(ms + KST); return RealDate.UTC(k.getUTCFullYear(), k.getUTCMonth(), k.getUTCDate()); };
  const pts = SAMPLES.slice(0, 400);
  for (const a of pts) {
    for (const b of [a + 1, a - 1, a + 15 * 3600000, a - 15 * 3600000, a + DAY, ...pts.slice(0, 20)]) {
      assert.strictEqual(X.kstDayStartMs(a) === X.kstDayStartMs(b), day(a) === day(b), `${a} ${b}`);
    }
  }
});

test('K6 월 범위 = 옛 Date.UTC(y, m−1, 1) − 9h · Date.UTC(y, m, 1) − 9h', () => {
  for (let y = 2018; y <= 2102; y++) {
    for (let m = 0; m <= 13; m++) {
      const r = X.kstMonthRangeMs(y, m);
      assert.strictEqual(r.startMs, RealDate.UTC(y, m - 1, 1) - KST);
      assert.strictEqual(r.endMs, RealDate.UTC(y, m, 1) - KST);
    }
  }
});

test('K7 parseKstMonthKey = 옛 YYYY-MM 검사 3꼴', () => {
  const reads = (ym) => {
    if (!/^\d{4}-\d{2}$/.test(ym)) return false;
    const month = parseInt(ym.slice(5, 7), 10);
    return month >= 1 && month <= 12;
  };
  const ledger = (ym) => !(typeof ym !== 'string' || !/^\d{4}-(0[1-9]|1[0-2])$/.test(ym));
  const confirm = (ym) => /^\d{4}-(?:0[1-9]|1[0-2])$/.test(ym);
  const strs = ['2026-01', '2026-12', '2026-00', '2026-13', '2026-1', '2026-001', '26-01', '0000-01', '9999-09', ' 2026-01',
    '2026-01 ', '2026-01\n', '2026/01', '２０２６-01', '2026-0a', '', 'abcd-ef', '2026-10-01', '2026-1x'];
  for (const s of strs) {
    assert.strictEqual(X.parseKstMonthKey(s) !== null, reads(s), `reads ${JSON.stringify(s)}`);
    assert.strictEqual(X.parseKstMonthKey(s) !== null, ledger(s), `ledger ${JSON.stringify(s)}`);
  }
  // 확정 입력은 JSON 값이 그대로 온다 — 정규식 test 의 문자열 변환과 같게 String() 을 씌웠다.
  for (const v of [...strs, undefined, null, 202601, ['2026-01'], {}, true]) {
    assert.strictEqual(X.parseKstMonthKey(String(v)) !== null, confirm(v), `confirm ${JSON.stringify(v)}`);
  }
  for (const v of [undefined, null, 202601, ['2026-01'], {}]) assert.strictEqual(X.parseKstMonthKey(v) !== null, ledger(v));
});

test('K8 staffing srvHomeDateStr · checkin srvKstHhmm · 영구 제한 연도 = 옛 식', () => {
  for (const t of [...SAMPLES, ...ODD]) {
    const k = new RealDate(t + KST);
    {
      const oStr = String(k.getUTCFullYear()) + String(k.getUTCMonth() + 1).padStart(2, '0') + String(k.getUTCDate()).padStart(2, '0');
      assert.strictEqual(X.srvHomeDateStr(new FakeDate(t)), oStr, `home ${t}`);
    }
    const oHm = `${String(k.getUTCHours()).padStart(2, '0')}:` + `${String(k.getUTCMinutes()).padStart(2, '0')}`;
    assert.strictEqual(X.srvKstHhmm(t), oHm, `hhmm ${t}`);
    assert.strictEqual(X.kstWall(t).year >= 9999, k.getUTCFullYear() >= 9999, `perm ${t}`);
  }
});

test('K9 noshow srvNsDayParts.startMs = 옛 Date.UTC(y, m−1, d) − 9h', () => {
  for (const key of ['20261204', '20261231', '20270101', '20280229', '20260230', '20261301', '2026120', 'abcdefgh', '', '99991231']) {
    const y = Number(key.slice(0, 4)); const m = Number(key.slice(4, 6)); const d = Number(key.slice(6, 8));
    const old = RealDate.UTC(y, m - 1, d) - 9 * 60 * 60 * 1000;
    assert.ok(Object.is(X.srvNsDayParts(key).startMs, old), key);
  }
});

test('K10 wage_confirm 연·월 · 리뷰 요청 키 · 원장 월 키 · 지급 기준일 = 옛 식(UTC 런타임)', () => {
  for (const t of [...SAMPLES, ...ODD]) {
    const k = new RealDate(t + KST);
    const w = X.kstWall(t);
    assert.ok(Object.is(w.year, k.getUTCFullYear()) && Object.is(w.month, k.getUTCMonth() + 1), `${t}`);
    const rk = X.srvReviewRequestKeyOf('b', 'u', new FakeDate(t));
    assert.strictEqual(rk.requestKey, `b_u_${k.getUTCFullYear()}_${k.getUTCMonth() + 1}`, `rk ${t}`);
    if (Number.isFinite(k.getTime())) {
      const mk = X.srvPayrollMonthKeyOf({businessId: 'b', workDate: F.Ts.fromMillis(t)});
      const ym = `${k.getUTCFullYear()}-${String(k.getUTCMonth() + 1).padStart(2, '0')}`;
      assert.deepStrictEqual([mk.year, mk.month, mk.yearMonth], [k.getUTCFullYear(), k.getUTCMonth() + 1, ym]);
      // 지급 기준일(same_day): 옛 new Date(kst.getFullYear(), getMonth(), getDate()) — UTC 런타임에서 지역 성분 = UTC 성분
      const due = X.srvCalculatePaymentDueDate('same_day', undefined, new FakeDate(t));
      assert.strictEqual(due.getTime(), new RealDate(k.getUTCFullYear(), k.getUTCMonth(), k.getUTCDate()).getTime(), `due ${t}`);
    }
  }
});

test('K11 효력 시작일 검사 — 정규식을 빼도 srvIsRealCalendarDate 가 같은 답', () => {
  const vals = ['2026-12-04', '2026-02-30', '2026-13-01', '2026-1-01', ' 2026-12-04', '2026-12-04 ', '20261204', '', 'x',
    undefined, null, 20261204, ['2026-12-04']];
  for (const v of vals) {
    const old = typeof v !== 'string' || !/^\d{4}-\d{2}-\d{2}$/.test(v) || !X.srvIsRealCalendarDate(v);
    const neu = typeof v !== 'string' || !X.srvIsRealCalendarDate(v);
    assert.strictEqual(neu, old, JSON.stringify(v));
  }
});

// ── 인가 ─────────────────────────────────────────────────────────────────
/** @return {Promise<string>} 'ok' · 'false' · '코드:문구' */
async function outcome(fn) {
  try {
    const r = await fn();
    return r === false ? 'false' : 'ok';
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
  const flags = {
    subAll: {canManageTo: true, canManageWage: true, canManageWorkers: true, canManageContract: true, canCancelTransfer: true},
    subTo: {canManageTo: true},
    subWage: {canManageWage: true},
    subWorkers: {canManageWorkers: true},
    subNone: {},
    subFalse: {canManageTo: false, canManageWage: false, canManageWorkers: false},
  };
  for (const [u, p] of Object.entries(flags)) {
    F.put(`users/${u}`, {role: 'USER', accountStatus: 'active', subAdminBusinessIds: ['b1']});
    F.put(`businesses/b1/members/${u}`, {uid: u, permissions: p});
  }
  F.put('users/stale', {role: 'USER', accountStatus: 'active', subAdminBusinessIds: ['b1']});
  F.put('users/legacy', {role: 'USER', accountStatus: 'active', subAdminOf: 'b1'});
  F.put('businesses/b1/members/legacy', {uid: 'legacy', permissions: {canManageTo: true, canManageWage: true, canManageWorkers: true}});
  F.put('users/own2', {role: 'BUSINESS_ADMIN', accountStatus: 'active', subAdminBusinessIds: ['b1']});
  F.put('businesses/b1/members/own2', {uid: 'own2', permissions: {}});
  F.put('users/plain', {role: 'USER', accountStatus: 'active'});
  F.put('users/pend', {role: 'USER', accountStatus: 'registration_pending', subAdminBusinessIds: ['b1']});
  F.put('businesses/b1/members/pend', {uid: 'pend', permissions: {canManageTo: true, canManageWage: true}});
  F.put('users/rowOnly', {role: 'USER', accountStatus: 'active'});
  F.put('businesses/b1/members/rowOnly', {uid: 'rowOnly', permissions: {canManageTo: true, canManageWage: true}});
}
const PEOPLE = ['sa', 'own', 'adm', 'subAll', 'subTo', 'subWage', 'subWorkers', 'subNone', 'subFalse', 'stale', 'legacy', 'own2',
  'plain', 'pend', 'rowOnly', 'ghost'];
const BIZ = ['b1', 'b2', 'bNone'];
const db = F.db;

test('S1 requireSuperAdmin = noshow·payroll 손 코드 3꼴', async () => {
  seed();
  const MSG = '슈퍼어드민만 사용 가능합니다.';
  const olds = [
    async (u) => { // noshow callableResetPenalty · srvAssertSuperAdminCallerNs
      const callerSnap = await db.collection('users').doc(u).get();
      if (callerSnap.data()?.role !== 'SUPER_ADMIN') throw new HttpsError('permission-denied', MSG);
    },
    async (u) => { // noshow callableMigrateNoShowLedger
      const caller = await db.collection('users').doc(u).get();
      if (caller.data()?.['role'] !== 'SUPER_ADMIN') throw new HttpsError('permission-denied', MSG);
    },
    async (u) => { // payroll callableBackfillBankbookImagePath
      const callerDoc = await db.collection('users').doc(u).get();
      const callerRole = (callerDoc.data()?.role) ?? '';
      if (callerRole !== 'SUPER_ADMIN') throw new HttpsError('permission-denied', MSG);
    },
    async (u) => { // payroll callableSetMinimumWages
      const caller = await db.collection('users').doc(u).get();
      if (!caller.exists || caller.get('role') !== 'SUPER_ADMIN') throw new HttpsError('permission-denied', MSG);
    },
  ];
  F.put('users/lower', {role: 'super_admin'});
  F.put('users/empty', {});
  for (const u of [...PEOPLE, 'lower', 'empty']) {
    const got = await outcome(() => X.requireSuperAdmin(u, MSG));
    for (const old of olds) assert.strictEqual(got, await outcome(() => old(u)), u);
  }
});

test('R1 관계 블록(역할 SUPER_ADMIN · adminIds · ownerId 면제 → 플래그) = authorizeBusiness(perm)', async () => {
  seed();
  // 옮기기 전 원문 꼴(interim 4 · checkin 1 · noshow 1 · staffing 1).
  const oldBlock = (perm, msg) => async (u, b) => {
    const {callerData: c, bizData: z} = await X.assertBizAdmin(u, b);
    const adminIds = (z?.adminIds) ?? [];
    if ((c?.role) !== 'SUPER_ADMIN' && !adminIds.includes(u) && (z?.ownerId) !== u) {
      const m = await db.collection('businesses').doc(b).collection('members').doc(u).get();
      const p = (m.data()?.permissions) ?? {};
      if (p[perm] !== true) throw new HttpsError('permission-denied', msg);
    }
  };
  // `!flag` 꼴(checkin·noshow) — 플래그는 서버가 쓰는 boolean 이라 `!== true` 와 같다(R2 선례).
  const oldBang = (perm, msg) => async (u, b) => {
    const {callerData: c, bizData: z} = await X.assertBizAdmin(u, b);
    const adminIds = (z?.adminIds) ?? [];
    if ((c?.role) !== 'SUPER_ADMIN' && !adminIds.includes(u) && (z?.ownerId) !== u) {
      const m = await db.collection('businesses').doc(b).collection('members').doc(u).get();
      const p = (m.data()?.permissions) ?? {};
      if (!p[perm]) throw new HttpsError('permission-denied', msg);
    }
  };
  // staffing 충원(dsIsFullAccess · 순서 SUPER_ADMIN → adminIds → ownerId)
  const oldStaff = async (u, b) => {
    const {callerData: c, bizData: z} = await X.assertBizAdmin(u, b);
    const ids = (z?.adminIds) ?? [];
    const full = (c?.role) === 'SUPER_ADMIN' || ids.includes(u) || (z?.ownerId) === u;
    if (!full) {
      const m = await db.collection('businesses').doc(b).collection('members').doc(u).get();
      const p = m.data()?.permissions;
      if (p?.canManageTo !== true) throw new HttpsError('permission-denied', 'TO 관리 권한이 없습니다.');
    }
  };
  const cases = [
    [oldBlock('canManageWage', '임금 관리 권한이 없습니다.'), {perm: 'canManageWage', deniedMessage: '임금 관리 권한이 없습니다.'}],
    [oldBang('canManageWorkers', '근로자 관리 권한이 없습니다.'), {perm: 'canManageWorkers'}],
    [oldStaff, {perm: 'canManageTo'}],
  ];
  const seen = new Set();
  for (const [old, opts] of cases) {
    for (const u of PEOPLE) {
      for (const b of BIZ) {
        const a = await outcome(() => old(u, b));
        const got = await outcome(() => X.authorizeBusiness(u, b, opts));
        assert.strictEqual(got, a, `${opts.perm} ${u}@${b}`);
        seen.add(a);
      }
    }
  }
  // 매트릭스가 통과·거절·없음·승인 대기를 모두 지난다(빈 시험 아님).
  for (const k of ['ok', 'permission-denied:임금 관리 권한이 없습니다.', 'permission-denied:근로자 관리 권한이 없습니다.',
    'permission-denied:TO 관리 권한이 없습니다.', 'not-found:사업장을 찾을 수 없습니다.']) {
    assert.ok([...seen].includes(k), k);
  }
});

test('R2 srvHasWageAuthorityInTx(거래 안 참/거짓) = 옮기기 전 본문 + [J03] 승인 대기·사업장 없음은 거짓', async () => {
  // [R6-T2 · J03] 옮기기 전 본문은 거래 안에서 계정 상태·사업장 없음을 보지 않았다. 판정 J03 으로 거래 안도 거래 밖과
  //   같은 판정표 → 승인 대기 계정은 거짓 · 없는 사업장은 거짓(인가 거절 = false). 그 밖 칸은 옛 본문과 같다.
  seed();
  const old = async (tx, callerUid, businessId) => {
    const bizRef = db.collection('businesses').doc(businessId);
    const [callerSnap, bizSnap, memberSnap] = await Promise.all([
      tx.get(db.collection('users').doc(callerUid)),
      tx.get(bizRef),
      tx.get(bizRef.collection('members').doc(callerUid)),
    ]);
    const caller = callerSnap.data();
    if (caller?.role === 'SUPER_ADMIN') return true;
    if (caller?.accountStatus !== undefined && caller.accountStatus !== 'active') return false; // [J03]
    if (!bizSnap.exists) return false; // [J03]
    const biz = bizSnap.data();
    const adminIds = (biz?.adminIds) ?? [];
    if (biz?.ownerId === callerUid || adminIds.includes(callerUid)) return true;
    const assigned = ((caller?.subAdminBusinessIds ?? [])).includes(businessId) || caller?.subAdminOf === businessId;
    return assigned && memberSnap.exists && ((memberSnap.data()?.permissions) ?? {}).canManageWage === true;
  };
  const inTx = (fn) => db.runTransaction((tx) => fn(tx));
  let t = 0; let f = 0;
  for (const u of PEOPLE) {
    for (const b of BIZ) {
      const a = await inTx((tx) => old(tx, u, b));
      const got = await inTx((tx) => X.srvHasWageAuthorityInTx(tx, u, b));
      assert.strictEqual(got, a, `${u}@${b}`);
      if (a) t++; else f++;
    }
  }
  assert.ok(t > 0 && f > 0);
});

test('R3 손 관계 판정 = srvBizRelationOf(u, undefined, biz) !== null', () => {
  const BIZDOCS = [
    undefined, {}, {ownerId: 'o'}, {ownerId: 'o', adminIds: []}, {ownerId: 'o', adminIds: ['a', 'b']},
    {adminIds: ['a']}, {ownerId: 'a', adminIds: ['a']}, {ownerId: null, adminIds: null},
  ];
  for (const z of BIZDOCS) {
    for (const u of ['o', 'a', 'b', 'x', '']) {
      const rel = X.srvBizRelationOf(u, undefined, z) !== null;
      const adminIds = (z?.adminIds) ?? [];
      assert.strictEqual(rel, adminIds.includes(u) || z?.ownerId === u, `includes ${u} ${JSON.stringify(z)}`);
      if (z) assert.strictEqual(rel, z.ownerId === u || (Array.isArray(z.adminIds) && z.adminIds.includes(u)), `tax ${u}`);
      // 슈퍼관리자 판정(reads · checkin · payroll · tax_identity · wage_confirm): role ?? '' === SUPER_ADMIN
      for (const cd of [undefined, {}, {role: 'SUPER_ADMIN'}, {role: 'BUSINESS_ADMIN'}, {role: 'super_admin'}]) {
        assert.strictEqual(X.isSuperAdmin(cd), ((cd?.role) ?? '') === 'SUPER_ADMIN');
      }
    }
  }
});
