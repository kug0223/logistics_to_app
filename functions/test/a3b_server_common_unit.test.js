'use strict';
/**
 * [A3b · 2026-12-03] 서버 공통 검사 장치 단위 시험 + 현재 동작 고정(옛 도우미와 같은 답).
 *
 *   G 인증·사업장 인가(common/guard.ts)
 *     G1 requireAuth = 지금 손으로 쓴 `if (!request.auth) throw …("로그인이 필요합니다.")` 와 같은 답
 *     G2 authorizeBusiness = assertBizAdmin · srvAssertWageAuthority · srvAssertToAuthority · srvAssertContractAuthority 와
 *        같은 답(역할·관계 매트릭스 — 슈퍼관리자/소유자/adminIds/하위 관리자(플래그 참·거짓)/배정만(멤버 행 없음)/옛 subAdminOf/
 *        무관 사용자/승인 대기 계정/사업장 없음/다른 사업장 소유자(BUSINESS_ADMIN)가 하위 관리자인 경우)
 *     G3 authorizeBusinessInTx = srvAssertPostingAuthorityInTx(R5-T2 에서 지움 · 원문 사본) · srvAssertContractAuthorityInTx · srvHasWageAuthorityInTx 와 같은 답
 *     G4 여러 플래그 순서(급여 → 이체 취소) · 문구 덮어쓰기 · 관계 값 · 거래 안 perm 비면 프로그램 오류
 *   K KST 달력(common/kst.ts)
 *     K1 자정 직전/직후 · 월말 · 연말 · 윤년 2/29 경계 값
 *     K2 엄격 파싱(없는 날짜·형식 어긋남·공백)
 *     K3 월 범위(넘침 · 윤년) · HH:MM · 회차(야간 · 24:00)
 *     K4 옛 도우미와 같은 값(결정적 표본 3,000 + 경계): srvWorkDateParts · srvKstDateKey52 · srvKstDateStrOfMs ·
 *        slot_close kstDateKey · srvKstDateNum · srvKstDateKey · srvKstDayStartMs · legal_publication.kstMidnightMs ·
 *        contract_period kstDayOfMs/kstDayToMs · srvHomeKSTMidnight
 */
const {test} = require('node:test');
const assert = require('assert');
const path = require('path');
const {createFakeFirestore} = require('./consent_r4d_fakestore');
const {loadIndexClosure} = require('./auth_kakao_index_harness');

const RealDate = Date;
let NOW = RealDate.UTC(2026, 11, 3, 3, 0);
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
const ROOTS = [
  'requireAuth', 'authorizeBusiness', 'authorizeBusinessInTx', 'SRV_BIZ_PERM_DENIED',
  'assertBizAdmin', 'srvAssertWageAuthority', 'srvAssertToAuthority',
  'srvHasWageAuthorityInTx',
  'kstWall', 'kstDayKey', 'kstDayNum', 'kstMonthKey', 'kstDayStartMs', 'kstDayRangeMs', 'kstNextMidnightMs',
  'kstYmdStartMs', 'parseKstDayKey', 'kstDayKeyStartMs', 'kstMonthRangeMs', 'parseKstMinutes', 'kstAtMs', 'kstShiftSpanMs',
  'srvWorkDateParts', 'srvKstDateKey52', 'srvKstDateNum', 'srvKstDateKey',
  'srvKstDayStartMs', 'srvIsRealCalendarDate', 'srvHomeKSTMidnight',
];
const {exports: X} = loadIndexClosure(ROOTS, F, {HttpsError, console: QCON, Date: FakeDate});
const LIB = path.join(__dirname, '..', 'lib');
const legalPub = require(path.join(LIB, 'legal_publication.js'));
const contractPeriod = require(path.join(LIB, 'contract_period.js'));

// [R4-T2 · 2026-12-04] contract/renewal.ts srvAssertContractAuthority · contract/void.ts srvAssertContractAuthorityInTx 는
//   호출부를 장치(authorizeBusiness · authorizeBusinessInTx)로 옮기며 지웠다. G2·G3 이 옛 답과 계속 대조하도록
//   지우기 전 원문을 그대로 옮겨 적은 사본을 둔다(타입 표기만 뺌).
async function oldSrvAssertContractAuthority(callerUid, businessId) {
  const db = F.db;
  const {callerData} = await X.assertBizAdmin(callerUid, businessId);
  const role = callerData?.role;
  if (role === 'SUPER_ADMIN') return;
  const bizSnap = await db.collection('businesses').doc(businessId).get();
  const biz = bizSnap.data() ?? {};
  const ownerId = biz['ownerId'];
  const adminIds = biz['adminIds'] ?? [];
  if (ownerId === callerUid || adminIds.includes(callerUid)) return;
  const m = await db.collection('businesses').doc(businessId)
    .collection('members').doc(callerUid).get();
  const perms = m.data()?.permissions ?? {};
  if (perms.canManageContract !== true) {
    throw new HttpsError('permission-denied', '계약 관리 권한이 없습니다.');
  }
}
// [R5-T2] srvAssertPostingAuthorityInTx 는 호출 0 이라 지웠다 — 옛 common/authz.ts 원문 사본(타입 표기만 뺌).
async function oldSrvAssertPostingAuthorityInTx(tx, callerUid, businessId) {
  const db = F.db;
  const bizRef = db.collection('businesses').doc(businessId);
  const [callerSnap, bizSnap, memberSnap] = await Promise.all([
    tx.get(db.collection('users').doc(callerUid)),
    tx.get(bizRef),
    tx.get(bizRef.collection('members').doc(callerUid)),
  ]);
  const caller = callerSnap.data();
  if (caller?.role === 'SUPER_ADMIN') return;
  const biz = bizSnap.data();
  const adminIds = biz?.adminIds ?? [];
  if (biz?.ownerId === callerUid || adminIds.includes(callerUid)) return;
  const assigned = (caller?.subAdminBusinessIds ?? []).includes(businessId) ||
    caller?.subAdminOf === businessId;
  const perms = memberSnap.data()?.permissions ?? {};
  if (!assigned || perms.canManageTo !== true) {
    throw new HttpsError('permission-denied', 'TO 관리 권한이 없습니다.');
  }
}

async function oldSrvAssertContractAuthorityInTx(tx, callerUid, businessId) {
  const db = F.db;
  const bizRef = db.collection('businesses').doc(businessId);
  const [callerSnap, bizSnap, memberSnap] = await Promise.all([
    tx.get(db.collection('users').doc(callerUid)),
    tx.get(bizRef),
    tx.get(bizRef.collection('members').doc(callerUid)),
  ]);
  const caller = callerSnap.data();
  if (caller?.role === 'SUPER_ADMIN') return;
  const biz = bizSnap.data();
  const adminIds = biz?.adminIds ?? [];
  if (biz?.ownerId === callerUid || adminIds.includes(callerUid)) return;
  const assigned = (caller?.subAdminBusinessIds ?? []).includes(businessId) ||
    caller?.subAdminOf === businessId;
  const perms = memberSnap.data()?.permissions ?? {};
  if (!assigned || perms.canManageContract !== true) {
    throw new HttpsError('permission-denied', '계약서 관리 권한이 없습니다.');
  }
}

/** @return {Promise<string>} 'ok' 또는 '코드:문구' */
async function outcome(fn) {
  try {
    const r = await fn();
    return r === false ? 'false' : 'ok';
  } catch (e) {
    return `${e.code || 'Error'}:${e.message}`;
  }
}

// ── G ────────────────────────────────────────────────────────────────────
test('G1 requireAuth = 손으로 쓴 인증 확인(A1 꼴)과 같은 답', async () => {
  // 지금 대다수 호출부의 원문 그대로(A3b_inventory §1 A1·A2).
  const inline = (request) => {
    if (!request.auth) throw new HttpsError('unauthenticated', '로그인이 필요합니다.');
    return request.auth.uid;
  };
  for (const req of [{}, {auth: undefined}, {auth: null}, {auth: {uid: 'u1', token: {}}}, {auth: {uid: ''}}]) {
    const a = await outcome(async () => inline(req));
    const b = await outcome(async () => X.requireAuth(req));
    assert.strictEqual(b, a, JSON.stringify(req));
  }
  assert.strictEqual(X.requireAuth({auth: {uid: 'u1'}}), 'u1');
  assert.strictEqual(await outcome(async () => X.requireAuth({})), 'unauthenticated:로그인이 필요합니다.');
});

/** 사업장 b1 + 사람들. */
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
    subNone: {},
    subFalse: {canManageTo: false, canManageWage: false, canManageContract: false},
  };
  for (const [u, p] of Object.entries(flags)) {
    F.put(`users/${u}`, {role: 'USER', accountStatus: 'active', subAdminBusinessIds: ['b1']});
    F.put(`businesses/b1/members/${u}`, {uid: u, permissions: p});
  }
  // 배정만 있고 멤버 행 없음(해제와 경합한 옛 배정)
  F.put('users/stale', {role: 'USER', accountStatus: 'active', subAdminBusinessIds: ['b1']});
  // 옛 단수 필드
  F.put('users/legacy', {role: 'USER', accountStatus: 'active', subAdminOf: 'b1'});
  F.put('businesses/b1/members/legacy', {uid: 'legacy', permissions: {canManageTo: true, canManageWage: true}});
  // 다른 사업장 소유자(BUSINESS_ADMIN)가 b1 의 하위 관리자 — 플래그 없음
  F.put('users/own2', {role: 'BUSINESS_ADMIN', accountStatus: 'active', subAdminBusinessIds: ['b1']});
  F.put('businesses/b1/members/own2', {uid: 'own2', permissions: {}});
  // 무관 · 승인 대기 · 탈퇴 중 소유자
  F.put('users/plain', {role: 'USER', accountStatus: 'active'});
  F.put('users/pend', {role: 'USER', accountStatus: 'registration_pending', subAdminBusinessIds: ['b1']});
  F.put('businesses/b1/members/pend', {uid: 'pend', permissions: {canManageTo: true, canManageWage: true}});
  // 멤버 행만 있고 배정 없음
  F.put('users/rowOnly', {role: 'USER', accountStatus: 'active'});
  F.put('businesses/b1/members/rowOnly', {uid: 'rowOnly', permissions: {canManageTo: true, canManageWage: true, canManageContract: true}});
}
const PEOPLE = ['sa', 'own', 'adm', 'subAll', 'subTo', 'subWage', 'subNone', 'subFalse', 'stale', 'legacy', 'own2',
  'plain', 'pend', 'rowOnly', 'ghost'];
const BIZ = ['b1', 'b2', 'bNone'];

test('G2 authorizeBusiness = 거래 밖 옛 도우미 4종과 같은 답(관계 × 플래그 매트릭스)', async () => {
  seed();
  const pairs = [
    [undefined, (u, b) => X.assertBizAdmin(u, b)],
    ['canManageWage', (u, b) => X.srvAssertWageAuthority(u, b)],
    ['canManageTo', (u, b) => X.srvAssertToAuthority(u, b)],
    ['canManageContract', (u, b) => oldSrvAssertContractAuthority(u, b)],
  ];
  let n = 0;
  const seen = new Set();
  for (const [perm, old] of pairs) {
    for (const u of PEOPLE) {
      for (const b of BIZ) {
        const a = await outcome(() => old(u, b));
        const got = await outcome(() => X.authorizeBusiness(u, b, perm ? {perm} : {}));
        assert.strictEqual(got, a, `${perm || '(관계만)'} ${u}@${b}`);
        seen.add(a); n++;
      }
    }
  }
  assert.strictEqual(n, 4 * PEOPLE.length * BIZ.length);
  // 매트릭스가 모든 결과 종류를 실제로 지났다(허용 · 거절 4종 · 사업장 없음 · 승인 대기)
  for (const k of ['ok', 'permission-denied:해당 사업장에 대한 권한이 없습니다.', 'not-found:사업장을 찾을 수 없습니다.',
    'permission-denied:계정 승인 대기 중입니다. 승인 후 이용 가능합니다.', 'permission-denied:급여 관리 권한이 없습니다.',
    'permission-denied:TO 관리 권한이 없습니다.', 'permission-denied:계약 관리 권한이 없습니다.']) {
    assert.ok(seen.has(k), `매트릭스가 ${k} 를 지나지 않았다`);
  }
});

test('G2b 관계 값 · 지금 동작 고정(다른 사업장 소유자가 하위 관리자면 플래그를 본다)', async () => {
  seed();
  const rel = async (u, b, o) => (await X.authorizeBusiness(u, b, o)).relation;
  assert.strictEqual(await rel('sa', 'bNone', {perm: 'canManageWage'}), 'superAdmin');
  assert.strictEqual(await rel('own', 'b1', {perm: 'canManageWage'}), 'owner');
  assert.strictEqual(await rel('adm', 'b1', {perm: 'canManageWage'}), 'admin');
  assert.strictEqual(await rel('subAll', 'b1', {perm: 'canManageWage'}), 'subAdmin');
  assert.strictEqual(await rel('subNone', 'b1', {}), 'subAdmin');
  // 역할 이름(BUSINESS_ADMIN)으로 건너뛰지 않는다 — 관계(소유자·adminIds)로 본다
  assert.strictEqual(await outcome(() => X.authorizeBusiness('own2', 'b1', {perm: 'canManageTo'})),
    'permission-denied:TO 관리 권한이 없습니다.');
  // 배정만(멤버 행 없음)은 관계 단계에서 거절
  assert.strictEqual(await outcome(() => X.authorizeBusiness('stale', 'b1')),
    'permission-denied:해당 사업장에 대한 권한이 없습니다.');
});

test('G3 authorizeBusinessInTx = 거래 밖 authorizeBusiness 와 같은 판정표(J03 · 계정 상태·사업장 없음·멤버 행)', async () => {
  // [R6-T2 · J03] 예전 G3 는 거래 안 옛 도우미 3종(계정 상태·사업장 없음을 안 봄)과 같은 답을 고정했다. 판정 J03 으로
  //   거래 안도 거래 밖과 같은 판정표를 쓴다 — 기대를 "거래 밖과 같은 답"으로 바꾼다. 차이는 하나:
  //   배정·멤버 행이 없을 때 거래 안 문구는 그 플래그 문구(deniedMessage)다(호출부 문구 유지).
  seed();
  const inTx = (fn) => outcome(() => F.db.runTransaction((tx) => fn(tx)));
  const NOT_MEMBER = 'permission-denied:해당 사업장에 대한 권한이 없습니다.';
  const optsList = [
    {perm: 'canManageTo'},
    {perm: 'canManageContract', deniedMessage: '계약 관리 권한이 없습니다.'},
    {perm: 'canManageWage'},
    {perm: ['canManageWage', 'canCancelTransfer']},
    {anyPerm: ['canManageTo', 'canManageContract']},
  ];
  const seen = new Set();
  for (const opts of optsList) {
    const first = Array.isArray(opts.perm) ? opts.perm[0] : (opts.perm ?? opts.anyPerm[0]);
    const permMsg = 'permission-denied:' + (opts.deniedMessage ?? X.SRV_BIZ_PERM_DENIED[first]);
    for (const u of PEOPLE) {
      for (const b of BIZ) {
        const out = await outcome(() => X.authorizeBusiness(u, b, opts));
        const got = await inTx((tx) => X.authorizeBusinessInTx(tx, u, b, opts));
        assert.strictEqual(got, out === NOT_MEMBER ? permMsg : out, `${JSON.stringify(opts)} ${u}@${b}`);
        seen.add(got);
      }
    }
  }
  for (const k of ['ok', 'not-found:사업장을 찾을 수 없습니다.', 'permission-denied:계정 승인 대기 중입니다. 승인 후 이용 가능합니다.',
    'permission-denied:TO 관리 권한이 없습니다.', 'permission-denied:이체 취소 권한이 없습니다.']) {
    assert.ok(seen.has(k), `매트릭스가 ${k} 를 지나지 않았다`);
  }
  // 급여(참/거짓 도우미) — 인가 거절(권한 없음·승인 대기·사업장 없음)은 false, 통과는 true
  for (const u of PEOPLE) {
    for (const b of BIZ) {
      const got = await inTx((tx) => X.authorizeBusinessInTx(tx, u, b, {perm: 'canManageWage'}));
      // 도우미는 인가 거절을 던지지 않고 false 로 답한다
      const v = await F.db.runTransaction((tx) => X.srvHasWageAuthorityInTx(tx, u, b));
      assert.strictEqual(v, got === 'ok', `wage bool ${u}@${b}`);
    }
  }
  // [J03] 명시: 승인 대기 계정은 거래 안에서도 거절 · 없는 사업장은 not-found
  assert.strictEqual(await inTx((tx) => X.authorizeBusinessInTx(tx, 'pend', 'b1', {perm: 'canManageTo'})),
    'permission-denied:계정 승인 대기 중입니다. 승인 후 이용 가능합니다.');
  assert.strictEqual(await inTx((tx) => X.authorizeBusinessInTx(tx, 'own', 'bNone', {perm: 'canManageTo'})),
    'not-found:사업장을 찾을 수 없습니다.');
  assert.strictEqual(await outcome(() => X.authorizeBusiness('pend', 'b1', {perm: 'canManageTo'})),
    'permission-denied:계정 승인 대기 중입니다. 승인 후 이용 가능합니다.');
});

test('G4 여러 플래그 순서 · 문구 덮어쓰기 · 거래 안 perm 필수', async () => {
  seed();
  const both = ['canManageWage', 'canCancelTransfer'];
  assert.strictEqual(await outcome(() => X.authorizeBusiness('subTo', 'b1', {perm: both})), 'permission-denied:급여 관리 권한이 없습니다.');
  assert.strictEqual(await outcome(() => X.authorizeBusiness('subWage', 'b1', {perm: both})), 'permission-denied:이체 취소 권한이 없습니다.');
  assert.strictEqual(await outcome(() => X.authorizeBusiness('subAll', 'b1', {perm: both})), 'ok');
  assert.strictEqual(await outcome(() => X.authorizeBusiness('subFalse', 'b1', {perm: 'canManageWage', deniedMessage: '임금 관리 권한이 없습니다.'})),
    'permission-denied:임금 관리 권한이 없습니다.');
  assert.strictEqual(await outcome(() => X.authorizeBusiness('subNone', 'b1', {perm: 'canManageWorkers'})), 'permission-denied:근로자 관리 권한이 없습니다.');
  assert.deepStrictEqual(Object.keys(X.SRV_BIZ_PERM_DENIED).sort(),
    ['canCancelTransfer', 'canManageContract', 'canManageTo', 'canManageWage', 'canManageWorkers']);
  const r = await outcome(() => F.db.runTransaction((tx) => X.authorizeBusinessInTx(tx, 'subAll', 'b1', {perm: []})));
  assert.match(r, /^Error:authorizeBusinessInTx: perm 이 필요합니다/);
});

// ── K ────────────────────────────────────────────────────────────────────
const U = (y, mo, d, h = 0, mi = 0, s = 0, ms = 0) => RealDate.UTC(y, mo - 1, d, h, mi, s, ms);
/** KST 벽시계 → epoch ms */
const K = (y, mo, d, h = 0, mi = 0, s = 0, ms = 0) => U(y, mo, d, h, mi, s, ms) - 9 * 3600000;

test('K1 경계 값 — 자정 직전/직후 · 월말 · 연말 · 윤년 2/29', () => {
  const cases = [
    [K(2026, 12, 3, 23, 59, 59, 999), '2026-12-03', 20261203, '2026-12', K(2026, 12, 3)],
    [K(2026, 12, 4), '2026-12-04', 20261204, '2026-12', K(2026, 12, 4)],
    [U(2026, 12, 3, 0, 0), '2026-12-03', 20261203, '2026-12', K(2026, 12, 3)], // UTC 자정 = KST 09:00
    [K(2026, 1, 31, 23, 59), '2026-01-31', 20260131, '2026-01', K(2026, 1, 31)],
    [K(2026, 2, 1), '2026-02-01', 20260201, '2026-02', K(2026, 2, 1)],
    [K(2026, 12, 31, 23, 59, 59, 999), '2026-12-31', 20261231, '2026-12', K(2026, 12, 31)],
    [K(2027, 1, 1), '2027-01-01', 20270101, '2027-01', K(2027, 1, 1)],
    [K(2028, 2, 29, 12), '2028-02-29', 20280229, '2028-02', K(2028, 2, 29)],
    [K(2028, 2, 29, 23, 59, 59, 999), '2028-02-29', 20280229, '2028-02', K(2028, 2, 29)],
    [K(2028, 3, 1), '2028-03-01', 20280301, '2028-03', K(2028, 3, 1)],
  ];
  for (const [t, key, num, mk, start] of cases) {
    // 폐포 안 Date = FakeDate(주입) — Date 입력은 같은 생성자로 만든다.
    for (const v of [t, new FakeDate(t), F.Ts.fromMillis(t)]) {
      assert.strictEqual(X.kstDayKey(v), key, `${t}`);
      assert.strictEqual(X.kstDayNum(v), num);
      assert.strictEqual(X.kstMonthKey(v), mk);
      assert.strictEqual(X.kstDayStartMs(v), start);
      assert.deepStrictEqual(X.kstDayRangeMs(v), {startMs: start, endMs: start + 86400000});
      assert.strictEqual(X.kstNextMidnightMs(v), start + 86400000);
    }
  }
  // 자정 그 자체 → 다음 자정은 하루 뒤
  assert.strictEqual(X.kstNextMidnightMs(K(2026, 12, 4)), K(2026, 12, 5));
  const w = X.kstWall(K(2026, 12, 3, 23, 59));
  assert.deepStrictEqual(w, {year: 2026, month: 12, day: 3, hour: 23, minute: 59, weekday: 4}); // 목
  assert.strictEqual(X.kstWall(K(2026, 12, 4)).weekday, 5);
});

test('K2 엄격 파싱 — 없는 날짜·형식 어긋남은 null', () => {
  const ok = {'2028-02-29': [2028, 2, 29], ' 2026-01-05 ': [2026, 1, 5], '2026-12-31': [2026, 12, 31]};
  for (const [s, [y, m, d]] of Object.entries(ok)) {
    assert.deepStrictEqual(X.parseKstDayKey(s), {year: y, month: m, day: d});
    assert.strictEqual(X.kstDayKeyStartMs(s), K(y, m, d));
  }
  for (const s of ['2026-02-29', '2026-02-30', '2026-11-31', '2026-1-5', '2026-13-01', '2026-00-10', '20260105',
    '2026/01/05', '', 'x', null, undefined, 20260105, {}]) {
    assert.strictEqual(X.parseKstDayKey(s), null, String(s));
    assert.strictEqual(X.kstDayKeyStartMs(s), null);
  }
  // 옛 srvIsRealCalendarDate 와 공백 없는 입력에서 같은 판정
  for (const s of ['2028-02-29', '2026-02-29', '2026-02-30', '2026-1-5', '2026-12-31', '2026-13-01']) {
    assert.strictEqual(X.parseKstDayKey(s) !== null, X.srvIsRealCalendarDate(s), s);
  }
});

test('K3 월 범위 · 자정 생성 · HH:MM · 회차', () => {
  assert.deepStrictEqual(X.kstMonthRangeMs(2026, 12), {startMs: K(2026, 12, 1), endMs: K(2027, 1, 1)});
  assert.deepStrictEqual(X.kstMonthRangeMs(2026, 13), X.kstMonthRangeMs(2027, 1));
  assert.deepStrictEqual(X.kstMonthRangeMs(2028, 2), {startMs: K(2028, 2, 1), endMs: K(2028, 3, 1)});
  assert.strictEqual(X.kstMonthRangeMs(2028, 2).endMs - X.kstMonthRangeMs(2028, 2).startMs, 29 * 86400000);
  assert.strictEqual(X.kstMonthRangeMs(2026, 2).endMs - X.kstMonthRangeMs(2026, 2).startMs, 28 * 86400000);
  assert.strictEqual(X.kstYmdStartMs(2026, 12, 32), K(2027, 1, 1));
  const mins = {'09:00': 540, '9:05': 545, ' 08:30 ': 510, '00:00': 0, '23:59': 1439};
  for (const [s, v] of Object.entries(mins)) assert.strictEqual(X.parseKstMinutes(s), v, s);
  for (const s of ['24:00', '24:01', '12:60', '9:5', '09:00:00', '', '25:00', 'ab:cd', null, 540]) {
    assert.strictEqual(X.parseKstMinutes(s), null, String(s));
  }
  assert.strictEqual(X.parseKstMinutes('24:00', true), 1440);
  assert.strictEqual(X.parseKstMinutes('24:01', true), null);
  assert.strictEqual(X.kstAtMs('2026-12-04', '09:00'), U(2026, 12, 4, 0, 0));
  assert.strictEqual(X.kstAtMs(K(2026, 12, 4, 17), '00:30'), K(2026, 12, 4, 0, 30));
  assert.strictEqual(X.kstAtMs('2026-12-04', '24:00'), null);
  assert.strictEqual(X.kstAtMs('2026-02-30', '09:00'), null);
  assert.deepStrictEqual(X.kstShiftSpanMs('2026-12-31', '22:00', '06:00'), {startMs: K(2026, 12, 31, 22), endMs: K(2027, 1, 1, 6)});
  assert.deepStrictEqual(X.kstShiftSpanMs('2026-12-04', '09:00', '24:00'), {startMs: K(2026, 12, 4, 9), endMs: K(2026, 12, 5)});
  // [B5 invalid · 12-07] 같은 분 = 유효하지 않은 회차(옛: 24시간) — 판정 B3B5_time_boundary_audit_1 §2.
  assert.strictEqual(X.kstShiftSpanMs('2026-12-04', '09:00', '09:00'), null);
  assert.strictEqual(X.kstShiftSpanMs('2026-12-04', '24:00', '09:00'), null);
});

// [R2-T2] posting/slots.ts srvKstDateStrOfMs · posting/slot_close.ts kstDateKey 는 호출부를 kstDayKey 로 옮기며 지웠다 —
//   지운 원문을 그대로 두고 같은 값임을 계속 본다.
const oldSrvKstDateStrOfMs = (ms) => {
  const k = new RealDate(ms + 9 * 60 * 60 * 1000);
  return `${k.getUTCFullYear()}-${String(k.getUTCMonth() + 1).padStart(2, "0")}-${String(k.getUTCDate()).padStart(2, "0")}`;
};
const oldSlotCloseKstDateKey = (ts) => {
  const kst = new RealDate(ts.toMillis() + 9 * 60 * 60 * 1000);
  return `${kst.getUTCFullYear()}-` +
    `${String(kst.getUTCMonth() + 1).padStart(2, "0")}-` +
    `${String(kst.getUTCDate()).padStart(2, "0")}`;
};
test('K4 옛 KST 도우미와 같은 값(결정적 표본 + 경계)', () => {
  let seed = 20261203;
  const rnd = () => { seed = (seed * 1103515245 + 12345) % 2147483648; return seed / 2147483648; };
  const lo = U(2020, 1, 1); const hi = U(2031, 1, 1);
  const samples = [];
  for (let i = 0; i < 3000; i++) samples.push(Math.floor(lo + rnd() * (hi - lo)));
  for (const [y, m, d] of [[2026, 12, 3], [2026, 12, 4], [2026, 1, 31], [2026, 2, 1], [2026, 12, 31], [2027, 1, 1],
    [2028, 2, 29], [2028, 3, 1], [2024, 2, 29]]) {
    samples.push(K(y, m, d) - 1, K(y, m, d), K(y, m, d) + 1, U(y, m, d), U(y, m, d) - 1);
  }
  for (const t of samples) {
    const ts = F.Ts.fromMillis(t);
    const parts = X.srvWorkDateParts(ts);
    const key = X.kstDayKey(t);
    assert.strictEqual(key, parts.date, `${t}`);
    assert.strictEqual(key, X.srvKstDateKey52(t));
    assert.strictEqual(key, oldSrvKstDateStrOfMs(t));
    assert.strictEqual(key, oldSlotCloseKstDateKey(ts));
    assert.strictEqual(X.kstMonthKey(t), parts.yearMonth);
    assert.strictEqual(X.kstDayNum(t), X.srvKstDateNum(new RealDate(t)));
    assert.strictEqual(String(X.kstDayNum(t)), X.srvKstDateKey(new RealDate(t)));
    const start = X.kstDayStartMs(t);
    assert.strictEqual(start, X.srvKstDayStartMs(t));
    assert.strictEqual(start, legalPub.kstMidnightMs(t));
    assert.strictEqual(start, contractPeriod.kstDayToMs(contractPeriod.kstDayOfMs(t)));
    assert.deepStrictEqual(contractPeriod.kstDayOfMs(t), (({year, month, day}) => ({year, month, day}))(X.kstWall(t)));
    assert.strictEqual(X.kstDayKeyStartMs(key), start);
    NOW = t;
    assert.strictEqual(X.srvHomeKSTMidnight().getTime(), start);
  }
  NOW = RealDate.UTC(2026, 11, 3, 3, 0);
});
