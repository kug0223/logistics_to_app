'use strict';
/**
 * [R6-T2 · 2026-12-04] 판정 적용 시험 — CLEANUP_4a_judgment_1 §A "확인 조건".
 *
 *   G  사업장 인가(J01–J05 · common/guard.ts)
 *     G1 다른 사업장 소유자(BUSINESS_ADMIN)가 이 사업장 하위 관리자 — 플래그 없음/false/true (역할 이름으로 건너뛰지 않음 · J01)
 *     G2 A 사업장 소유자 + B 사업장 하위 관리자 — A 에서는 관계로 전부 통과 · B 에서는 플래그
 *     G3 OR(anyPerm) 4칸 — 둘 다 없음/앞만/뒤만/둘 다 (기존 OR 보존)
 *     G4 이체 취소 4칸 — perm [canManageWage, canCancelTransfer] AND · 거절 문구는 먼저 빠진 플래그
 *     G5 멤버 관리 ownerOrAdminOnly — 플래그 전부 true 인 하위 관리자도 거절(J04) · 소유자/adminIds/슈퍼 통과
 *     G6 거래 안(J03) — 승인 대기 거절 · 사업장 없음 not-found · 멤버 행 없음 거절 · srvHasWageAuthorityInTx 는 false
 *     G7 checkBusiness 인가 거절만 null · srvAuthorizeBusinesses/srvAdminScope 는 사업장마다 같은 판정표
 *   A  J06 revokeUserSession — 인증 없음/null → unauthenticated '로그인이 필요합니다.'(문구 통일 · code 그대로)
 *   T  J08 새 입력 엄격 HH:MM(parseStrictHhmmInput · srvAssertWorkDetailTimesStrict) · 저장값 호환 reader 답 유지
 *   D  J09 없는 날짜·달 — 급여 정정(callableCalculateAndConfirmWage)·급여 요약 재계산(callableRepairPayrollSummaries)이 쓰기 0 으로 거절
 */
const {test} = require('node:test');
const assert = require('assert');
const {createFakeFirestore} = require('./consent_r4d_fakestore');
const {loadIndexClosure} = require('./auth_kakao_index_harness');

const RealDate = Date;
const NOW = RealDate.UTC(2026, 11, 4, 3, 0);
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
const {exports: X} = loadIndexClosure([
  'authorizeBusiness', 'authorizeBusinessInTx', 'checkBusiness', 'srvAuthorizeBusinesses', 'srvAdminScope', 'srvBizHasPerm',
  'SRV_BIZ_PERM_DENIED', 'srvHasWageAuthorityInTx',
  'revokeUserSession',
  'parseStrictHhmmInput', 'srvAssertWorkDetailTimesStrict', 'srvParseTime', '_timeToMinutes',
  'callableCalculateAndConfirmWage', 'callableRepairPayrollSummaries',
], F, {HttpsError, console: QCON, Date: FakeDate});

/** @return {Promise<string>} 'ok' 또는 '코드:문구' */
async function outcome(fn) {
  try {
    await fn();
    return 'ok';
  } catch (e) {
    return `${e.code || 'Error'}:${e.message}`;
  }
}
const inTx = (fn) => outcome(() => F.db.runTransaction((tx) => fn(tx)));
const DENY = (m) => `permission-denied:${m}`;
const NOT_MEMBER = DENY('해당 사업장에 대한 권한이 없습니다.');

function seed() {
  F.reset();
  F.put('businesses/b1', {name: 'b1', ownerId: 'own', adminIds: ['own', 'adm']});
  F.put('users/sa', {role: 'SUPER_ADMIN'});
  F.put('users/own', {role: 'BUSINESS_ADMIN', accountStatus: 'active'});
  F.put('users/adm', {role: 'BUSINESS_ADMIN', accountStatus: 'active'});
  // 다른 사업장 소유자(BUSINESS_ADMIN)가 b1 하위 관리자 — 급여 플래그 없음/false/true
  for (const [u, p] of [['baNone', {}], ['baFalse', {canManageWage: false}], ['baTrue', {canManageWage: true}]]) {
    F.put(`businesses/biz_${u}`, {name: u, ownerId: u, adminIds: [u]});
    F.put(`users/${u}`, {role: 'BUSINESS_ADMIN', accountStatus: 'active', subAdminBusinessIds: ['b1']});
    F.put(`businesses/b1/members/${u}`, {uid: u, permissions: p});
  }
  // 하위 관리자(USER) 플래그 조합
  const flags = {
    sNone: {}, sTo: {canManageTo: true}, sContr: {canManageContract: true}, sBoth: {canManageTo: true, canManageContract: true},
    xFF: {canManageWage: false, canCancelTransfer: false}, xTF: {canManageWage: true, canCancelTransfer: false},
    xFT: {canManageWage: false, canCancelTransfer: true}, xTT: {canManageWage: true, canCancelTransfer: true},
    sAll: {canManageTo: true, canManageWage: true, canManageWorkers: true, canManageContract: true, canCancelTransfer: true},
  };
  for (const [u, p] of Object.entries(flags)) {
    F.put(`users/${u}`, {role: 'USER', accountStatus: 'active', subAdminBusinessIds: ['b1']});
    F.put(`businesses/b1/members/${u}`, {uid: u, permissions: p});
  }
  F.put('users/stale', {role: 'USER', accountStatus: 'active', subAdminBusinessIds: ['b1']}); // 멤버 행 없음
  F.put('users/pend', {role: 'USER', accountStatus: 'registration_pending', subAdminBusinessIds: ['b1']});
  F.put('businesses/b1/members/pend', {uid: 'pend', permissions: flags.sAll});
}

// ── G ────────────────────────────────────────────────────────────────────
test('G1 다른 사업장 소유자(BUSINESS_ADMIN)인 하위 관리자 — 플래그 없음/false/true', async () => {
  seed();
  const W = DENY('급여 관리 권한이 없습니다.');
  assert.strictEqual(await outcome(() => X.authorizeBusiness('baNone', 'b1', {perm: 'canManageWage'})), W);
  assert.strictEqual(await outcome(() => X.authorizeBusiness('baFalse', 'b1', {perm: 'canManageWage'})), W);
  assert.strictEqual(await outcome(() => X.authorizeBusiness('baTrue', 'b1', {perm: 'canManageWage'})), 'ok');
  // 거래 안도 같다(J03)
  assert.strictEqual(await inTx((tx) => X.authorizeBusinessInTx(tx, 'baNone', 'b1', {perm: 'canManageWage'})), W);
  assert.strictEqual(await inTx((tx) => X.authorizeBusinessInTx(tx, 'baTrue', 'b1', {perm: 'canManageWage'})), 'ok');
  // 관계 값 — 역할 이름이 BUSINESS_ADMIN 이어도 b1 에서는 하위 관리자
  assert.strictEqual((await X.authorizeBusiness('baTrue', 'b1', {perm: 'canManageWage'})).relation, 'subAdmin');
});

test('G2 A 소유자 + B 하위 관리자 — A 는 관계로 전부 · B 는 플래그', async () => {
  seed();
  for (const perm of ['canManageTo', 'canManageWage', 'canManageWorkers', 'canManageContract', 'canCancelTransfer']) {
    const r = await X.authorizeBusiness('baTrue', 'biz_baTrue', {perm});
    assert.strictEqual(r.relation, 'owner', perm);
    assert.strictEqual(X.srvBizHasPerm(r, perm), true, perm);
  }
  assert.strictEqual(await outcome(() => X.authorizeBusiness('baTrue', 'b1', {perm: 'canCancelTransfer'})),
    DENY('이체 취소 권한이 없습니다.'));
  const sub = await X.authorizeBusiness('baTrue', 'b1');
  assert.strictEqual(X.srvBizHasPerm(sub, 'canManageWage'), true);
  assert.strictEqual(X.srvBizHasPerm(sub, 'canManageTo'), false);
});

test('G3 OR(anyPerm) 4칸 — 기존 OR 보존', async () => {
  seed();
  const opts = {anyPerm: ['canManageTo', 'canManageContract'], deniedMessage: '공고 또는 계약 관리 권한이 필요합니다.'};
  assert.strictEqual(await outcome(() => X.authorizeBusiness('sNone', 'b1', opts)), DENY('공고 또는 계약 관리 권한이 필요합니다.'));
  assert.strictEqual(await outcome(() => X.authorizeBusiness('sTo', 'b1', opts)), 'ok');
  assert.strictEqual(await outcome(() => X.authorizeBusiness('sContr', 'b1', opts)), 'ok');
  assert.strictEqual(await outcome(() => X.authorizeBusiness('sBoth', 'b1', opts)), 'ok');
  // 문구 덮어쓰기 없으면 첫 플래그 문구
  assert.strictEqual(await outcome(() => X.authorizeBusiness('sNone', 'b1', {anyPerm: ['canManageTo', 'canManageContract']})),
    DENY('TO 관리 권한이 없습니다.'));
});

test('G4 이체 취소 4칸 — perm [급여, 이체 취소] AND', async () => {
  seed();
  const both = {perm: ['canManageWage', 'canCancelTransfer']};
  assert.strictEqual(await outcome(() => X.authorizeBusiness('xFF', 'b1', both)), DENY('급여 관리 권한이 없습니다.'));
  assert.strictEqual(await outcome(() => X.authorizeBusiness('xTF', 'b1', both)), DENY('이체 취소 권한이 없습니다.'));
  assert.strictEqual(await outcome(() => X.authorizeBusiness('xFT', 'b1', both)), DENY('급여 관리 권한이 없습니다.'));
  assert.strictEqual(await outcome(() => X.authorizeBusiness('xTT', 'b1', both)), 'ok');
  for (const u of ['own', 'adm', 'sa']) assert.strictEqual(await outcome(() => X.authorizeBusiness(u, 'b1', both)), 'ok', u);
});

test('G5 멤버 관리 ownerOrAdminOnly — 플래그 전부 true 인 하위 관리자도 거절(J04)', async () => {
  seed();
  const opts = {ownerOrAdminOnly: true, ownerOrAdminOnlyMessage: '해당 사업장 관리자만 멤버를 관리할 수 있습니다.'};
  assert.strictEqual(await outcome(() => X.authorizeBusiness('sAll', 'b1', opts)), DENY('해당 사업장 관리자만 멤버를 관리할 수 있습니다.'));
  assert.strictEqual(await outcome(() => X.authorizeBusiness('baTrue', 'b1', opts)), DENY('해당 사업장 관리자만 멤버를 관리할 수 있습니다.'));
  for (const u of ['own', 'adm', 'sa']) assert.strictEqual(await outcome(() => X.authorizeBusiness(u, 'b1', opts)), 'ok', u);
  assert.strictEqual(await inTx((tx) => X.authorizeBusinessInTx(tx, 'sAll', 'b1', opts)),
    DENY('해당 사업장 관리자만 멤버를 관리할 수 있습니다.'));
});

test('G6 거래 안 판정표(J03) — 승인 대기 · 사업장 없음 · 멤버 행 없음', async () => {
  seed();
  assert.strictEqual(await inTx((tx) => X.authorizeBusinessInTx(tx, 'pend', 'b1', {perm: 'canManageTo'})),
    DENY('계정 승인 대기 중입니다. 승인 후 이용 가능합니다.'));
  assert.strictEqual(await inTx((tx) => X.authorizeBusinessInTx(tx, 'own', 'bNone', {perm: 'canManageTo'})),
    'not-found:사업장을 찾을 수 없습니다.');
  assert.strictEqual(await inTx((tx) => X.authorizeBusinessInTx(tx, 'stale', 'b1', {perm: 'canManageTo'})),
    DENY('TO 관리 권한이 없습니다.'));
  for (const [u, b] of [['pend', 'b1'], ['own', 'bNone'], ['stale', 'b1'], ['xFF', 'b1']]) {
    assert.strictEqual(await F.db.runTransaction((tx) => X.srvHasWageAuthorityInTx(tx, u, b)), false, `${u}@${b}`);
  }
  for (const [u, b] of [['own', 'b1'], ['xTT', 'b1'], ['sa', 'bNone']]) {
    assert.strictEqual(await F.db.runTransaction((tx) => X.srvHasWageAuthorityInTx(tx, u, b)), true, `${u}@${b}`);
  }
  // 거래 안은 capability 를 반드시 묻는다
  assert.match(await inTx((tx) => X.authorizeBusinessInTx(tx, 'own', 'b1', {})), /^Error:authorizeBusinessInTx: perm 이 필요합니다/);
});

test('G7 checkBusiness · srvAuthorizeBusinesses · srvAdminScope 같은 판정표', async () => {
  seed();
  assert.strictEqual(await X.checkBusiness('sNone', 'b1', {perm: 'canManageTo'}), null);
  assert.strictEqual(await X.checkBusiness('own', 'bNone', {perm: 'canManageTo'}), null);
  assert.strictEqual((await X.checkBusiness('sTo', 'b1', {perm: 'canManageTo'})).relation, 'subAdmin');
  const userOf = (u) => F.get(`users/${u}`);
  const m = await X.srvAuthorizeBusinesses('baTrue', userOf('baTrue'), ['b1', 'biz_baTrue', 'bNone'], {perm: 'canManageWage'});
  assert.strictEqual(m.get('b1').relation, 'subAdmin');
  assert.strictEqual(m.get('biz_baTrue').relation, 'owner');
  assert.strictEqual(m.get('bNone').code, 'not-found');
  const m2 = await X.srvAuthorizeBusinesses('baNone', userOf('baNone'), ['b1'], {perm: 'canManageWage'});
  assert.strictEqual(m2.get('b1').code, 'permission-denied');
  // 범위: 배정 사업장 중 capability 있는 곳만
  const s1 = await X.srvAdminScope('sTo', userOf('sTo'), undefined, {anyPerm: ['canManageTo', 'canManageWorkers']});
  assert.deepStrictEqual(s1.businessIds, ['b1']);
  const s2 = await X.srvAdminScope('sContr', userOf('sContr'), undefined, {anyPerm: ['canManageTo', 'canManageWorkers']});
  assert.deepStrictEqual(s2.businessIds, []);
  assert.strictEqual(await outcome(() => X.srvAdminScope('x', {role: 'USER'}, undefined, {})),
    DENY('관리자만 접근 가능합니다.'));
});

// ── A ────────────────────────────────────────────────────────────────────
test('A1 J06 revokeUserSession — 인증 없음/null 은 unauthenticated · 문구 통일', async () => {
  for (const auth of [undefined, null]) {
    assert.strictEqual(await outcome(() => X.revokeUserSession({data: {}, auth})), 'unauthenticated:로그인이 필요합니다.');
  }
});

// ── T ────────────────────────────────────────────────────────────────────
test('T1 J08 새 입력 엄격 HH:MM', () => {
  const ok = {'00:00': 0, '09:00': 540, '23:59': 1439};
  for (const [v, m] of Object.entries(ok)) assert.strictEqual(X.parseStrictHhmmInput(v), m, v);
  for (const v of ['9:5', '9:05', '09:00:00', ' 09:00', '09:00 ', '24:00', '12:60', '25:00', '', 'ab:cd', 900, null, undefined]) {
    assert.strictEqual(X.parseStrictHhmmInput(v), null, String(v));
  }
  // 종료 '24:00' 은 목적별 — 허용을 명시한 곳에서만
  assert.strictEqual(X.parseStrictHhmmInput('24:00', true), 1440);
  assert.strictEqual(X.parseStrictHhmmInput('24:01', true), null);
  // 공고·슬롯 입력 경계
  const wdOk = [{startTime: '09:00', endTime: '18:00'}, {startTime: '22:00', endTime: '24:00'}, {workType: 'x'}];
  X.srvAssertWorkDetailTimesStrict(wdOk);
  for (const bad of [{startTime: '9:00'}, {startTime: '24:00'}, {endTime: '18:00:00'}, {endTime: 1800}, {startTime: null}]) {
    assert.throws(() => X.srvAssertWorkDetailTimesStrict([bad]),
      (e) => e.code === 'invalid-argument' &&
        e.details?.code === ('startTime' in bad ? 'WORK_START_TIME_INVALID' : 'WORK_END_TIME_INVALID') &&
        e.details?.field === ('startTime' in bad ? 'startTime' : 'endTime'), JSON.stringify(bad));
  }
});

test('T2 J08 저장값 호환 reader — 지금 답 그대로(오류를 0분/충돌 없음으로 바꾸지 않음)', () => {
  assert.strictEqual(X.srvParseTime('9:5'), 545);
  assert.strictEqual(X.srvParseTime('09:00:00'), 540);
  assert.strictEqual(X.srvParseTime('24:00'), null);
  assert.strictEqual(X._timeToMinutes('9:05'), 545);
  assert.strictEqual(X._timeToMinutes('09:00:00'), -1);
  assert.strictEqual(X._timeToMinutes('x'), -1);
});

// ── D ────────────────────────────────────────────────────────────────────
const snapshotStore = () => JSON.stringify([...F.STORE.entries()].sort());

test('D1 J09 급여 정정 — 없는 근무일은 쓰기 전에 거절', async () => {
  seed();
  F.put('attendance/att1', {businessId: 'b1', userId: 'w1', workDate: '2026-02-27'});
  const base = {
    attendanceId: 'att1', wageType: 'hourly', baseWage: 10030, scheduledStart: '09:00', scheduledEnd: '18:00',
    actualStart: '09:00', actualEnd: '18:00', breakMinutes: 60, nightAllowanceApplied: false, nightIncluded: false,
    taxDeductionType: 'none', yearMonth: '2026-02',
  };
  for (const workDate of ['2026-02-30', '2026-02-29', '2026-11-31', '2026-13-01', ' 2026-02-27']) {
    const before = snapshotStore();
    const commits = F.W.commits.length;
    const r = await outcome(() => X.callableCalculateAndConfirmWage({data: {...base, workDate}, auth: {uid: 'own', token: {}}}));
    assert.strictEqual(r, 'invalid-argument:workDate는 YYYY-MM-DD 형식이어야 합니다.', workDate);
    assert.strictEqual(snapshotStore(), before, `쓰기 0 ${workDate}`);
    assert.strictEqual(F.W.commits.length, commits);
  }
});

test('D2 J09 급여 요약 재계산 — 00/13월은 쓰기 전에 거절', async () => {
  seed();
  for (const yearMonth of ['2026-13', '2026-00', '2026-1', '26-01']) {
    const before = snapshotStore();
    const r = await outcome(() => X.callableRepairPayrollSummaries({data: {businessId: 'b1', yearMonth}, auth: {uid: 'own', token: {}}}));
    assert.strictEqual(r, 'invalid-argument:businessId와 yearMonth(YYYY-MM)가 필요합니다.', yearMonth);
    assert.strictEqual(snapshotStore(), before, `쓰기 0 ${yearMonth}`);
  }
});
