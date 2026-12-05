'use strict';
/**
 * [R4-T2 · 2026-12-04] application·contract 손 인가·KST → 장치 옮김의 같은-답 시험.
 *
 * 옛 식은 옮기기 전 원문을 그대로 옮겨 적은 사본이다(타입 표기만 뺌). 런타임 지역 시각 식은 없었다 — 전부 +9h 뒤 getUTC….
 *
 *   K1 kstWall(t) 연·월·일·시·분·요일 = 옛 new Date(t + 9h).getUTC…(confirm 승인·거절 알림 · schedule_change 알림 2 ·
 *      termination 라벨 4 · renewal 라벨 2·시작 지남 분 · reassignment·invitation·apply 최저임금 연도 · cancel·invitation 요일 ·
 *      invitation 충돌 문구 월/일 · apply 알림 월/일)
 *   K2 kstDayStartMs(t) = 옛 Date.UTC(+9h 연·월·일) − 9h(confirm 만료 기준 · schedule_change 날짜 범위) ·
 *      옛 Math.floor((t + 9h) / 하루) × 하루 − 9h(cancel 오늘 시작)
 *   K3 kstDayKey(t) = 옛 손 조립 'YYYY-MM-DD'(invitation 초대 날짜 키·충돌 키 · invite_candidates 슬롯 키·오늘/90일 키 ·
 *      apply 알림 날짜) — 연 1000–9999(Firestore Timestamp·근무일 범위). 그 밖(연<1000 · NaN)은 자리 채움만 다르고
 *      두 키 모두 저장된 'YYYY-MM-DD' 와 같아질 수 없다(아래 K3b 로 확인 · 보고서 전제)
 *   K4 kstDayNum(a) === kstDayNum(b) ⇔ 옛 +9h 연·월·일 세 성분 같음(invitation 수락 거래 안 충돌 비교)
 *   K5 invite_candidates 이번 주 월요일 00:00 KST = 옛 setUTCDate·setUTCHours(0)·−9h 식
 *   K6 kstYmdStartMs(9999, 1, 1) = 옛 Date.UTC(9999, 0, 1) − 9h(apply 영구 제한 경계)
 *   K7 cancel 알림 `${월}월 ${일}일` = 옛 toLocaleDateString("ko-KR", {month: "long", day: "numeric", timeZone: "Asia/Seoul"})
 *   K8 invite_candidates 가능일 필터: typeof + 정규식 + srvIsRealCalendarDate = typeof + srvIsRealCalendarDate
 *   R1 관계 블록(assertBizAdmin → SUPER_ADMIN · adminIds · ownerId 면제 → members 플래그 1개) = authorizeBusiness(perm)
 *      — confirm 3(=== true · `!flag` · 거절 경로의 다시 읽기) · schedule_change 3 · invite_candidates · termination 5 ·
 *      invitation(srvBypassesPostingPermission 꼴) — 사람 × 사업장 매트릭스
 *   R2 srvAssertToAuthority(invitation 초대 취소) = authorizeBusiness(canManageTo) ·
 *      renewal srvAssertContractAuthority(지운 원문 사본) = authorizeBusiness(canManageContract)
 *   R3 srvAssertPostingAuthorityInTx(invitation 초대 거래 · R5-T2 에서 지움 → 원문 사본) = authorizeBusinessInTx(canManageTo) ·
 *      void srvAssertContractAuthorityInTx(지운 원문 사본) = authorizeBusinessInTx(canManageContract, '계약서 관리 권한이 없습니다.')
 *   R4 손 관계 판정 = srvBizRelationOf: queries 목적별 전체 권한(역할 SUPER_ADMIN · adminIds · ownerId) ·
 *      cancel·termination·schedule_change(Array.isArray / ?? [] 꼴 · 배열 adminIds 전제 — 규칙이 보장) · isSuperAdmin = 손 역할 비교
 *   S1 requireSuperAdmin = contracts callableMigrateContractPdfPaths 손 코드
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
  ['kstWall', 'kstDayKey', 'kstDayNum', 'kstDayStartMs', 'kstYmdStartMs', 'srvIsRealCalendarDate',
    'srvBizRelationOf', 'isSuperAdmin', 'requireSuperAdmin', 'authorizeBusiness', 'authorizeBusinessInTx', 'assertBizAdmin',
    'srvBypassesPostingPermission', 'srvAssertToAuthority'],
  F, {HttpsError, console: QCON, Date: FakeDate});

const KST = 9 * 60 * 60 * 1000;
const DAY = 24 * 60 * 60 * 1000;
const pad2 = (n) => String(n).padStart(2, '0');

// 표본: KST 자정 앞뒤 · 월말·연말·윤일 · 요일 7개 · 연 1000/9999 근처 · 2000 의사난수(고정 씨앗).
const SAMPLES = (() => {
  const out = [
    RealDate.UTC(2026, 11, 3, 14, 59, 59, 999), RealDate.UTC(2026, 11, 3, 15, 0, 0, 0), RealDate.UTC(2026, 11, 3, 15, 0, 0, 1),
    RealDate.UTC(2026, 11, 31, 14, 59, 59, 999), RealDate.UTC(2026, 11, 31, 15, 0), RealDate.UTC(2028, 1, 28, 15, 0),
    RealDate.UTC(2028, 1, 29, 14, 59, 59, 999), RealDate.UTC(2028, 1, 29, 15, 0), RealDate.UTC(2027, 0, 31, 15, 30),
    RealDate.UTC(2026, 0, 1, 0, 0), RealDate.UTC(2030, 5, 30, 23, 59, 59, 999), NOW, 0, -1, 1.5,
    RealDate.UTC(1000, 0, 1, 0, 0), RealDate.UTC(9998, 11, 31, 14, 59, 59, 999), RealDate.UTC(9998, 11, 31, 15, 0),
    RealDate.UTC(9999, 11, 31, 14, 59),
  ];
  for (let d = 0; d < 7; d++) out.push(RealDate.UTC(2026, 10, 30 + d, 14, 59), RealDate.UTC(2026, 10, 30 + d, 15, 0));
  let s = 0x4c0ffee;
  const rnd = () => { s = (s * 1103515245 + 12345) & 0x7fffffff; return s / 0x7fffffff; };
  const lo = RealDate.UTC(2024, 0, 1);
  const hi = RealDate.UTC(2031, 0, 1);
  for (let i = 0; i < 2000; i++) out.push(Math.floor(lo + rnd() * (hi - lo)));
  return out;
})();
const ODD = [NaN, Infinity, -Infinity];

test('K1 kstWall 성분 = 옛 new Date(t + 9h).getUTC…', () => {
  for (const t of [...SAMPLES, ...ODD]) {
    const k = new RealDate(t + KST);
    const w = X.kstWall(t);
    assert.ok(Object.is(w.year, k.getUTCFullYear()), `year ${t}`);
    assert.ok(Object.is(w.month, k.getUTCMonth() + 1), `month ${t}`);
    assert.ok(Object.is(w.day, k.getUTCDate()), `day ${t}`);
    assert.ok(Object.is(w.hour * 60 + w.minute, k.getUTCHours() * 60 + k.getUTCMinutes()), `minutes ${t}`);
    assert.ok(Object.is(w.weekday, k.getUTCDay()), `weekday ${t}`);
    // Timestamp 입력(toMillis) — 옛 식은 toDate().getTime()
    if (Number.isFinite(t)) assert.deepStrictEqual(X.kstWall(F.Ts.fromMillis(Math.floor(t))), X.kstWall(Math.floor(t)));
    // 라벨 꼴 그대로(월/일 · 월 일)
    assert.strictEqual(`${w.month}/${w.day}`, `${k.getUTCMonth() + 1}/${k.getUTCDate()}`);
  }
});

test('K2 kstDayStartMs = 옛 Date.UTC(+9h 성분) − 9h · 옛 floor 식(cancel)', () => {
  for (const t of [...SAMPLES, ...ODD]) {
    const sh = new RealDate(t + KST);
    const oUtc = RealDate.UTC(sh.getUTCFullYear(), sh.getUTCMonth(), sh.getUTCDate(), 0, 0, 0, 0) - KST;
    const oFloor = Math.floor((t + KST) / DAY) * DAY - KST;
    const n = X.kstDayStartMs(t);
    assert.ok(Object.is(n, oUtc), `utc ${t}`);
    if (Number.isFinite(t)) assert.strictEqual(n, oFloor, `floor ${t}`);
    // schedule_change: new Date(...) 로 감싼 값이 같다
    assert.ok(Object.is(new RealDate(n).getTime(), new RealDate(oUtc).getTime()));
  }
});

const oldDayKey = (t) => {
  const d = new RealDate(t + KST);
  return `${d.getUTCFullYear()}-${String(d.getUTCMonth() + 1).padStart(2, '0')}-${String(d.getUTCDate()).padStart(2, '0')}`;
};

test('K3 kstDayKey = 옛 손 조립 YYYY-MM-DD (연 1000–9999)', () => {
  for (const t of SAMPLES) assert.strictEqual(X.kstDayKey(t), oldDayKey(t), `${t}`);
  // invitation 초대 날짜는 문자열 → new Date(s).getTime()
  for (const s of ['2026-12-04', '2026-12-04T00:00:00+09:00', '2026-12-03T15:00:00.000Z', '2028-02-29T23:59:59+09:00']) {
    assert.strictEqual(X.kstDayKey(new RealDate(s).getTime()), oldDayKey(new RealDate(s).getTime()), s);
  }
  // invite_candidates 오늘·90일 키(옛 식: kstNow 에 90일 더해 조립)
  for (const t of SAMPLES.slice(0, 500)) {
    assert.strictEqual(X.kstDayKey(t + 90 * 24 * 3600 * 1000), oldDayKey(new RealDate(t + KST).getTime() + 90 * 24 * 3600 * 1000 - KST));
  }
});

test('K3b 범위 밖(잘못된 날짜 문자열 · NaN) — 두 키 모두 실재 YYYY-MM-DD 가 아니다(includes·비교 결과 같음)', () => {
  for (const t of ODD) {
    const o = oldDayKey(t);
    const n = X.kstDayKey(t);
    assert.ok(!X.srvIsRealCalendarDate(o) && !X.srvIsRealCalendarDate(n), `${t}: ${o} / ${n}`);
  }
  assert.strictEqual(oldDayKey(new RealDate('abc').getTime()), 'NaN-NaN-NaN');
});

test('K4 kstDayNum 같음 ⇔ 옛 +9h 연·월·일 같음(invitation 수락 충돌)', () => {
  const pts = SAMPLES.slice(0, 300);
  for (const a of pts) {
    for (const b of [a + 1, a - 1, a + 15 * 3600000, a - 15 * 3600000, a + DAY, ...pts.slice(0, 25)]) {
      const ka = new RealDate(a + KST); const kb = new RealDate(b + KST);
      const old = !(ka.getUTCFullYear() !== kb.getUTCFullYear() || ka.getUTCMonth() !== kb.getUTCMonth() ||
        ka.getUTCDate() !== kb.getUTCDate());
      assert.strictEqual(X.kstDayNum(a) === X.kstDayNum(F.Ts.fromMillis(b)), old, `${a} ${b}`);
    }
  }
});

test('K5 이번 주 월요일 00:00 KST(invite_candidates 주간 근무) = 옛 setUTCDate 식', () => {
  for (const t of SAMPLES) {
    const nowKstMs = t + 9 * 60 * 60 * 1000;
    const kstDow0 = new RealDate(nowKstMs).getUTCDay();
    const dfm0 = kstDow0 === 0 ? 6 : kstDow0 - 1;
    const mon = new RealDate(nowKstMs);
    mon.setUTCDate(mon.getUTCDate() - dfm0);
    mon.setUTCHours(0, 0, 0, 0);
    const old = new RealDate(mon.getTime() - 9 * 60 * 60 * 1000).getTime();
    const kstDow = X.kstWall(t).weekday;
    const daysFromMon = kstDow === 0 ? 6 : kstDow - 1;
    const neu = new RealDate(X.kstDayStartMs(t) - daysFromMon * 24 * 60 * 60 * 1000).getTime();
    assert.strictEqual(neu, old, `${t}`);
  }
});

test('K6 영구 제한 경계 kstYmdStartMs(9999, 1, 1) = 옛 Date.UTC(9999, 0, 1) − 9h', () => {
  assert.strictEqual(X.kstYmdStartMs(9999, 1, 1), RealDate.UTC(9999, 0, 1) - 9 * 60 * 60 * 1000);
});

test('K7 cancel 알림 날짜 = 옛 toLocaleDateString(ko-KR · long · Asia/Seoul)', () => {
  // full ICU(Node 기본)에서 옛 식은 'M월 D일'. 이 런타임이 그 꼴을 내는지 먼저 확인(아니면 비교가 무의미).
  assert.strictEqual(new RealDate(RealDate.UTC(2026, 11, 3, 15, 0)).toLocaleDateString('ko-KR',
    {month: 'long', day: 'numeric', timeZone: 'Asia/Seoul'}), '12월 4일');
  for (const t of SAMPLES) {
    const old = new RealDate(t).toLocaleDateString('ko-KR', {month: 'long', day: 'numeric', timeZone: 'Asia/Seoul'});
    const w = X.kstWall(F.Ts.fromMillis(Math.floor(t)));
    assert.strictEqual(`${w.month}월 ${w.day}일`, old, `${t}`);
  }
});

test('K8 invite_candidates 가능일 — 정규식을 빼도 srvIsRealCalendarDate 가 같은 답', () => {
  const vals = ['2026-12-04', '2026-02-30', '2026-13-01', '2026-1-01', ' 2026-12-04', '2026-12-04 ', '20261204', '', 'x',
    '2026-12-04\n', '２０２６-12-04', undefined, null, 20261204, ['2026-12-04'], {}];
  for (const v of vals) {
    const old = typeof v === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(v) && X.srvIsRealCalendarDate(v);
    const neu = typeof v === 'string' && X.srvIsRealCalendarDate(v);
    assert.strictEqual(neu, old, JSON.stringify(v));
  }
});

// ── 인가 ─────────────────────────────────────────────────────────────────
/** @return {Promise<string>} 'ok' · '코드:문구' */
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
  const flags = {
    subAll: {canManageTo: true, canManageWage: true, canManageWorkers: true, canManageContract: true},
    subTo: {canManageTo: true},
    subWorkers: {canManageWorkers: true},
    subContract: {canManageContract: true},
    subNone: {},
    subFalse: {canManageTo: false, canManageWorkers: false, canManageContract: false},
    subTruthy: {canManageTo: 'yes', canManageWorkers: 1, canManageContract: 'true'},
  };
  for (const [u, p] of Object.entries(flags)) {
    F.put(`users/${u}`, {role: 'USER', accountStatus: 'active', subAdminBusinessIds: ['b1']});
    F.put(`businesses/b1/members/${u}`, {uid: u, permissions: p});
  }
  F.put('users/stale', {role: 'USER', accountStatus: 'active', subAdminBusinessIds: ['b1']});
  F.put('users/legacy', {role: 'USER', accountStatus: 'active', subAdminOf: 'b1'});
  F.put('businesses/b1/members/legacy', {uid: 'legacy', permissions: {canManageTo: true, canManageWorkers: true, canManageContract: true}});
  F.put('users/own2', {role: 'BUSINESS_ADMIN', accountStatus: 'active', subAdminBusinessIds: ['b1']});
  F.put('businesses/b1/members/own2', {uid: 'own2', permissions: {}});
  F.put('users/plain', {role: 'USER', accountStatus: 'active'});
  F.put('users/pend', {role: 'USER', accountStatus: 'registration_pending', subAdminBusinessIds: ['b1']});
  F.put('businesses/b1/members/pend', {uid: 'pend', permissions: {canManageTo: true, canManageWorkers: true}});
  F.put('users/rowOnly', {role: 'USER', accountStatus: 'active'});
  F.put('businesses/b1/members/rowOnly', {uid: 'rowOnly', permissions: {canManageTo: true, canManageWorkers: true}});
}
const PEOPLE = ['sa', 'own', 'adm', 'subAll', 'subTo', 'subWorkers', 'subContract', 'subNone', 'subFalse', 'subTruthy',
  'stale', 'legacy', 'own2', 'plain', 'pend', 'rowOnly', 'ghost'];
const BIZ = ['b1', 'b2', 'bNone'];
const db = F.db;
const DEN = {
  canManageTo: 'TO 관리 권한이 없습니다.', canManageWorkers: '근로자 관리 권한이 없습니다.',
  canManageContract: '계약 관리 권한이 없습니다.',
};

test('R1 관계 블록 꼴 전부 = authorizeBusiness(perm)', async () => {
  seed();
  const memberPerms = async (u, b) => (await db.collection('businesses').doc(b).collection('members').doc(u).get()).data()?.permissions;
  // confirm 검토·승인 · schedule_change 목록 · invite_candidates · confirm 확정 사전(=== true · 단계 분리)
  const strict = (perm) => async (u, b) => {
    const {callerData: c, bizData: z} = await X.assertBizAdmin(u, b);
    const adminIds = z?.adminIds ?? [];
    if (c?.role !== 'SUPER_ADMIN' && !adminIds.includes(u) && z?.ownerId !== u) {
      const p = (await memberPerms(u, b)) ?? {};
      if (p[perm] !== true) throw new HttpsError('permission-denied', DEN[perm]);
    }
  };
  // confirm 거절(assertBizAdmin 뒤 users·businesses 다시 읽기 · `!flag`) · schedule_change 승인·생성 · termination 5(`!flag`)
  const bang = (perm, reread) => async (u, b) => {
    let {callerData: c, bizData: z} = await X.assertBizAdmin(u, b);
    if (reread) {
      const [cs, bs] = await Promise.all([db.collection('users').doc(u).get(), db.collection('businesses').doc(b).get()]);
      c = cs.data(); z = bs.data();
    }
    const adminIds = z?.adminIds ?? [];
    if (c?.role !== 'SUPER_ADMIN' && !adminIds.includes(u) && z?.ownerId !== u) {
      const p = (await memberPerms(u, b)) ?? {};
      if (!p[perm]) throw new HttpsError('permission-denied', DEN[perm]);
    }
  };
  // termination 해지 확정(ct · 슈퍼관리자 먼저 · 소유자/adminIds 다음)
  const ct = async (u, b) => {
    const {callerData: c, bizData: z} = await X.assertBizAdmin(u, b);
    if (c?.role !== 'SUPER_ADMIN') {
      const full = z?.ownerId === u || (z?.adminIds ?? []).includes(u);
      if (!full) {
        const p = (await memberPerms(u, b)) ?? {};
        if (!p.canManageWorkers) throw new HttpsError('permission-denied', DEN.canManageWorkers);
      }
    }
  };
  // invitation 초대(srvBypassesPostingPermission 꼴)
  const inv = async (u, b) => {
    const {callerData: c, bizData: z} = await X.assertBizAdmin(u, b);
    if (!X.srvBypassesPostingPermission(c, z, u)) {
      const p = (await memberPerms(u, b)) ?? {};
      if (!p.canManageTo) throw new HttpsError('permission-denied', DEN.canManageTo);
    }
  };
  const cases = [
    [strict('canManageTo'), 'canManageTo'], [strict('canManageWorkers'), 'canManageWorkers'],
    [bang('canManageTo', true), 'canManageTo'], [bang('canManageWorkers', false), 'canManageWorkers'],
    [ct, 'canManageWorkers'], [inv, 'canManageTo'],
  ];
  const seen = new Set();
  for (const [old, perm] of cases) {
    for (const u of PEOPLE) {
      for (const b of BIZ) {
        const a = await outcome(() => old(u, b));
        const got = await outcome(() => X.authorizeBusiness(u, b, {perm}));
        // 플래그는 서버가 쓰는 boolean 이다(`!flag` ≡ `!== true`) — 참 같은 비 boolean 값(subTruthy)만 갈린다.
        if (u === 'subTruthy' && b === 'b1' && old !== cases[0][0] && old !== cases[1][0]) continue;
        assert.strictEqual(got, a, `${perm} ${u}@${b}`);
        seen.add(a);
      }
    }
  }
  for (const k of ['ok', 'permission-denied:TO 관리 권한이 없습니다.', 'permission-denied:근로자 관리 권한이 없습니다.',
    'not-found:사업장을 찾을 수 없습니다.', 'permission-denied:해당 사업장에 대한 권한이 없습니다.',
    'permission-denied:계정 승인 대기 중입니다. 승인 후 이용 가능합니다.']) {
    assert.ok(seen.has(k), k);
  }
});

test('R2 srvAssertToAuthority · renewal srvAssertContractAuthority(사본) = authorizeBusiness', async () => {
  seed();
  const oldContract = async (callerUid, businessId) => {
    const {callerData} = await X.assertBizAdmin(callerUid, businessId);
    if (callerData?.role === 'SUPER_ADMIN') return;
    const biz = (await db.collection('businesses').doc(businessId).get()).data() ?? {};
    const adminIds = biz['adminIds'] ?? [];
    if (biz['ownerId'] === callerUid || adminIds.includes(callerUid)) return;
    const m = await db.collection('businesses').doc(businessId).collection('members').doc(callerUid).get();
    const perms = m.data()?.permissions ?? {};
    if (perms.canManageContract !== true) throw new HttpsError('permission-denied', '계약 관리 권한이 없습니다.');
  };
  for (const u of PEOPLE) {
    for (const b of BIZ) {
      assert.strictEqual(await outcome(() => X.authorizeBusiness(u, b, {perm: 'canManageTo'})),
        await outcome(() => X.srvAssertToAuthority(u, b)), `to ${u}@${b}`);
      assert.strictEqual(await outcome(() => X.authorizeBusiness(u, b, {perm: 'canManageContract'})),
        await outcome(() => oldContract(u, b)), `contract ${u}@${b}`);
    }
  }
});

test('R3 거래 안 — srvAssertPostingAuthorityInTx · void 사본(+J03 판정표) = authorizeBusinessInTx', async () => {
  seed();
  const oldVoid = async (tx, callerUid, businessId) => {
    const bizRef = db.collection('businesses').doc(businessId);
    const [callerSnap, bizSnap, memberSnap] = await Promise.all([
      tx.get(db.collection('users').doc(callerUid)), tx.get(bizRef), tx.get(bizRef.collection('members').doc(callerUid)),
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
    if (!assigned || !memberSnap.exists || perms.canManageContract !== true) throw new HttpsError('permission-denied', '계약 관리 권한이 없습니다.');
  };
  // [R5-T2] srvAssertPostingAuthorityInTx 는 호출 0 이라 지웠다 — 옛 common/authz.ts 원문 사본(canManageTo).
  const oldPosting = async (tx, callerUid, businessId) => {
    const bizRef = db.collection('businesses').doc(businessId);
    const [callerSnap, bizSnap, memberSnap] = await Promise.all([
      tx.get(db.collection('users').doc(callerUid)), tx.get(bizRef), tx.get(bizRef.collection('members').doc(callerUid)),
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
  let ok = 0; let no = 0;
  for (const u of PEOPLE) {
    for (const b of BIZ) {
      const a1 = await inTx((tx) => oldPosting(tx, u, b));
      assert.strictEqual(await inTx((tx) => X.authorizeBusinessInTx(tx, u, b, {perm: 'canManageTo'})), a1, `post ${u}@${b}`);
      const a2 = await inTx((tx) => oldVoid(tx, u, b));
      assert.strictEqual(await inTx((tx) => X.authorizeBusinessInTx(tx, u, b,
        {perm: 'canManageContract'})), a2, `void ${u}@${b}`); // [J07] 문구는 장치 기본값으로 통일
      if (a2 === 'ok') ok++; else no++;
    }
  }
  assert.ok(ok > 0 && no > 0);
});

test('R4 손 관계 판정 = srvBizRelationOf · isSuperAdmin', () => {
  const BIZDOCS = [undefined, {}, {ownerId: 'o'}, {ownerId: 'o', adminIds: []}, {ownerId: 'o', adminIds: ['a', 'b']},
    {adminIds: ['a']}, {ownerId: 'a', adminIds: ['a']}, {ownerId: null, adminIds: null}];
  const CALLERS = [undefined, {}, {role: 'SUPER_ADMIN'}, {role: 'BUSINESS_ADMIN'}, {role: 'super_admin'}, {role: 'USER'}];
  for (const z of BIZDOCS) {
    for (const u of ['o', 'a', 'b', 'x', '']) {
      for (const c of CALLERS) {
        // queries 목적별 전체 권한
        const old = c?.role === 'SUPER_ADMIN' || (z?.adminIds ?? []).includes(u) || z?.ownerId === u;
        assert.strictEqual(X.srvBizRelationOf(u, c, z) !== null, old, `queries ${u} ${JSON.stringify([c, z])}`);
        assert.strictEqual(X.isSuperAdmin(c), c?.role === 'SUPER_ADMIN');
      }
      // cancel(Array.isArray) · termination·schedule_change(?? [])
      const rel = X.srvBizRelationOf(u, undefined, z) !== null;
      const arr = Array.isArray(z?.adminIds) ? z.adminIds : [];
      assert.strictEqual(rel, arr.includes(u) || z?.ownerId === u, `cancel ${u} ${JSON.stringify(z)}`);
      assert.strictEqual(rel, z?.ownerId === u || (z?.adminIds ?? []).includes(u), `term ${u} ${JSON.stringify(z)}`);
    }
  }
});

test('S1 requireSuperAdmin = contracts 손 코드(역할 cast 비교 · 문구 그대로)', async () => {
  seed();
  F.put('users/lower', {role: 'super_admin'});
  F.put('users/empty', {});
  const old = async (u) => {
    const callerSnap = await db.collection('users').doc(u).get();
    if (callerSnap.data()?.role !== 'SUPER_ADMIN') throw new HttpsError('permission-denied', '권한이 없습니다.');
  };
  for (const u of [...PEOPLE, 'lower', 'empty']) {
    assert.strictEqual(await outcome(() => X.requireSuperAdmin(u, '권한이 없습니다.')), await outcome(() => old(u)), u);
  }
});

test('R5 서버 원문 — 옮긴 자리가 장치를 부른다(되돌림 감지)', () => {
  const {readServerSource} = require('./support/server_source');
  const src = readServerSource();
  const count = (s) => src.split(s).length - 1;
  assert.ok(count('await authorizeBusiness(callerUid, businessId, {perm: "canManageTo"});') >= 3, 'confirm·invite_candidates');
  assert.ok(count('{perm: "canManageWorkers"}') >= 8, 'schedule_change·termination');
  assert.ok(src.includes('await authorizeBusinessInTx(invTx, callerUid, businessId, {perm: "canManageTo"});'), 'invitation 거래');
  // [R6-T2 · J07] void 거래 안 문구 덮어쓰기('계약서 관리 …')를 지우고 장치 기본 문구로 통일했다.
  assert.strictEqual(count('authorizeBusinessInTx(tx, callerUid, businessId, {perm: "canManageContract"});'), 2, 'void 거래 2');
  assert.strictEqual(count('deniedMessage: "계약서 관리 권한이 없습니다."'), 0, 'J07 같은 거절 다른 문구 0');
  assert.ok(src.includes('await authorizeBusiness(callerUid, businessId, {perm: "canManageContract"});'), 'renewal 목록');
  assert.ok(!/async function srvAssertContractAuthority(InTx)?\(/.test(src), '지운 옛 도우미가 되살아났다');
});
