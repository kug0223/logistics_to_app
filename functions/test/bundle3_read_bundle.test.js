'use strict';
/**
 * [bundle3 · 2026-12-02] 읽기 묶음 callable(callableGetReadBundle) — 탭·화면 첫 진입의 흩어진 읽기 callable 을 한 왕복으로.
 *
 *   A index.ts 원문 폐포(auth_kakao_index_harness.loadIndexClosure) + 가짜 저장소 — 네트워크·실제 Firestore 0.
 *   RB-01 관리자 항목 parity — 각 항목 = 같은 auth·같은 인자의 기존 endpoint 응답(성공 data 동일 · 실패 같은 code) · 세대 echo.
 *   RB-02 하위 관리자 — 급여 항목은 기존 endpoint 처럼 거절(항목 단위) · 인력 항목은 성공.
 *   RB-03 근로자 항목 parity — 내 지원 첫 쪽 · 계약 · 월 근태 · 변경 제안.
 *   RB-04 파생 workforceUsers = 확정·계약 대기 근무자 uid 의 callableGetUsersBatch(workerDirectory) 응답과 같다.
 *   RB-05 입력 검증 — 미인증 · 형식 · 허용 목록 밖 · 중복 키 · 상한 · 파생 인자.
 *   RB-06 fence 1회 · 쓰기 0 · 부분 실패는 그 항목만.
 */
process.env.TZ = 'UTC';
const {test} = require('node:test');
const assert = require('assert');
const {createFakeFirestore} = require('./consent_r4d_fakestore');
const {loadIndexClosure} = require('./auth_kakao_index_harness');

const RealDate = Date;
const H = 3600 * 1000; const DAY = 24 * H; const KST = 9 * H;
const kstMid = (y, m, d) => RealDate.UTC(y, m - 1, d) - KST;
const NOW = kstMid(2026, 12, 2) + 10 * H;
class FakeDate extends RealDate {
  constructor(...a) { if (a.length === 0) super(NOW); else super(...a); }
  static now() { return NOW; }
}
class HttpsError extends Error {
  constructor(code, message, details) { super(message); this.code = code; this.details = details; }
}
const LOGS = [];
const QCON = {};
for (const k of ['log', 'info', 'warn', 'error', 'debug']) QCON[k] = (...a) => LOGS.push(a.map(String).join(' '));
const F = createFakeFirestore({now: () => NOW});
const Ts = F.Ts;
const ROOTS = [
  'callableGetReadBundle', 'callableGetMyBusiness', 'callableGetApplicationsByBiz', 'callableGetAdminAttendances',
  'callableGetUsersBatch', 'callableGetPayrollSummaries', 'callableGetPayrollMonthLedgerCounts',
  'callableGetMyApplications', 'getMyContracts', 'getMyMonthlyAttendances', 'callableGetMyConfirmedReassignmentProposals',
  'callableGetPublishedTOsPaged',
];
const {exports: X, info} = loadIndexClosure(ROOTS, F, {HttpsError, console: QCON, Date: FakeDate});
console.log('[폐포] ' + info);
const call = (fn, data, uid) => fn({data, auth: uid ? {uid, token: {}} : undefined});
const D0 = kstMid(2026, 12, 2);
const D1 = D0 + DAY;

function seed() {
  F.reset();
  F.put('users/o1', {role: 'BUSINESS_ADMIN', accountStatus: 'active', name: '사장', managedBusinessIds: ['b1', 'b2']});
  F.put('users/s1', {role: 'USER', accountStatus: 'active', name: '부관리', subAdminBusinessIds: ['b1']});
  F.put('users/w1', {role: 'USER', accountStatus: 'active', name: '근로자', phone: '01000000000', gender: 'M',
    accountNumber: '123', bankName: '은행', accountHolder: '근로자'});
  F.put('users/w2', {role: 'USER', accountStatus: 'active', name: '대기자'});
  F.put('users/w3', {role: 'USER', accountStatus: 'active', name: '장기'});
  F.put('businesses/b1', {ownerId: 'o1', adminIds: ['o1'], name: '가게1', isApproved: true, createdAt: new Ts(NOW - 30 * DAY)});
  F.put('businesses/b2', {ownerId: 'o1', adminIds: ['o1'], name: '가게2', isApproved: true, createdAt: new Ts(NOW - 20 * DAY)});
  F.put('businesses/b1/members/s1', {permissions: {canManageWorkers: true, canManageTo: false, canManageWage: false}});
  F.put('applications/a1', {uid: 'w1', businessId: 'b1', toId: 't1', slotId: 's1', status: 'CONFIRMED', type: 'flex',
    workDate: new Ts(D0), startTime: '09:00', endTime: '18:00', appliedAt: new Ts(NOW - 2 * DAY)});
  F.put('applications/a2', {uid: 'w2', businessId: 'b1', toId: 't1', slotId: 's1', status: 'PENDING', type: 'flex',
    workDate: new Ts(D0), appliedAt: new Ts(NOW - DAY)});
  F.put('applications/a3', {uid: 'w3', businessId: 'b1', toId: 't3', status: 'CONTRACT_PENDING', type: 'long_term',
    workDate: new Ts(D0 - 10 * DAY), workEndDate: new Ts(D0 + 30 * DAY), workDays: ['월', '화', '수'],
    appliedAt: new Ts(NOW - 12 * DAY)});
  F.put('applications/a4', {uid: 'w1', businessId: 'b2', toId: 't2', status: 'CONFIRMED', type: 'short',
    workDate: new Ts(D0 + 5 * H), appliedAt: new Ts(NOW - DAY)});
  F.put('attendance/a1_20261202', {applicationId: 'a1', userId: 'w1', businessId: 'b1', workDate: new Ts(D0),
    checkInAt: new Ts(D0 + 9 * H), status: 'present', yearMonth: '2026-12', wageStatus: 'pending'});
  F.put('attendance/a4_20261103', {applicationId: 'a4', userId: 'w1', businessId: 'b2', workDate: new Ts(D0 - 29 * DAY),
    status: 'present', yearMonth: '2026-11', wageStatus: 'confirmed', finalWage: 50000});
  F.put('payroll_summaries/b1_2026-11', {businessId: 'b1', year: 2026, month: 11, yearMonth: '2026-11', totalPayout: 1000});
  F.put('tos/t1', {businessId: 'b1', type: 'flex', status: 'ACTIVE', isPublished: true, title: '공고1',
    createdAt: new Ts(NOW - 3 * DAY), city: '서울', district: '강남구', workDetails: []});
  F.put('tos/t2', {businessId: 'b2', type: 'short', status: 'ACTIVE', isPublished: true, title: '공고2',
    createdAt: new Ts(NOW - DAY), city: '서울', district: '서초구', workDetails: []});
  F.put('employment_contracts/c1', {workerId: 'w1', status: 'pending_worker', createdAt: new Ts(NOW - H)});
}

/** 항목 r 이 기존 endpoint 호출 f 와 같은가 — 성공이면 data 동일, 실패면 같은 code. @return {boolean} 성공 여부 */
async function same(r, f, label) {
  let v; let err;
  try { v = await f(); } catch (e) { err = e; }
  if (err) {
    assert.strictEqual(r.ok, false, `${label}: 개별 호출은 실패(${err.code}) — 묶음도 실패여야`);
    assert.strictEqual(r.code, err.code || 'internal', label);
    assert.ok(!('data' in r), label);
    return false;
  }
  assert.strictEqual(r.ok, true, `${label}: 개별 호출 성공 — 묶음도 성공이어야 (${r.code})`);
  assert.deepStrictEqual(r.data, v, label);
  return true;
}

const dayShort = (b) => ({businessId: b, workDateGteMs: D0, workDateLtMs: D1, purpose: 'workerOperation', limit: 2000});
const dayLong = (b) => ({businessId: b, workEndDateGteMs: D0, purpose: 'workerOperation', limit: 2000});
const att = (b) => ({businessId: b, startMs: D0, endMs: D1});
const ADMIN_ITEMS = [
  {k: 'mb', fn: 'callableGetMyBusiness', data: {}},
  {k: 'r1s', fn: 'callableGetApplicationsByBiz', data: dayShort('b1')},
  {k: 'r1l', fn: 'callableGetApplicationsByBiz', data: dayLong('b1')},
  {k: 'a1', fn: 'callableGetAdminAttendances', data: att('b1')},
  {k: 'r2s', fn: 'callableGetApplicationsByBiz', data: dayShort('b2')},
  {k: 'a2', fn: 'callableGetAdminAttendances', data: att('b2')},
  {k: 'ps', fn: 'callableGetPayrollSummaries', data: {businessId: 'b1', year: 2026}},
  {k: 'pc11', fn: 'callableGetPayrollMonthLedgerCounts', data: {businessId: 'b2', yearMonth: '2026-11'}},
  {k: 'pc12', fn: 'callableGetPayrollMonthLedgerCounts', data: {businessId: 'b1', yearMonth: '2026-12'}},
];
const FN = {
  callableGetMyBusiness: () => X.callableGetMyBusiness,
  callableGetApplicationsByBiz: () => X.callableGetApplicationsByBiz,
  callableGetAdminAttendances: () => X.callableGetAdminAttendances,
  callableGetPayrollSummaries: () => X.callableGetPayrollSummaries,
  callableGetPayrollMonthLedgerCounts: () => X.callableGetPayrollMonthLedgerCounts,
  callableGetMyApplications: () => X.callableGetMyApplications,
  getMyContracts: () => X.getMyContracts,
  getMyMonthlyAttendances: () => X.getMyMonthlyAttendances,
  callableGetMyConfirmedReassignmentProposals: () => X.callableGetMyConfirmedReassignmentProposals,
  callableGetPublishedTOsPaged: () => X.callableGetPublishedTOsPaged,
};
/** 시각 필드(읽기 시작·끝 등 Date.now 기반)는 가짜 시계라 같다 — 그대로 비교한다. */
async function parityAll(items, uid) {
  const b = await call(X.callableGetReadBundle, {generation: 'g1', items}, uid);
  assert.strictEqual(b.version, 1);
  assert.strictEqual(b.uid, uid);
  assert.strictEqual(b.generation, 'g1');
  assert.deepStrictEqual(Object.keys(b.results).sort(), items.map((i) => i.k).sort());
  const ok = {};
  for (const it of items) {
    ok[it.k] = await same(b.results[it.k], () => call(FN[it.fn](), it.data, uid), `${it.fn}:${it.k}`);
  }
  return {b, ok};
}

test('RB-01 소유자 — 각 항목이 기존 endpoint 응답과 같다(parity) · 세대 echo', async () => {
  seed();
  const {b, ok} = await parityAll(ADMIN_ITEMS, 'o1');
  assert.ok(Object.values(ok).every(Boolean), '소유자 항목은 모두 실제 성공(빈 parity 방지)');
  assert.ok(b.results.r1s.data.applications.some((a) => a.id === 'a1'), '오늘 확정자가 명단 원자료에 있다');
  assert.ok(b.results.a1.data.items.some((x) => x.id === 'a1_20261202'));
  assert.deepStrictEqual(b.results.mb.data.businesses.map((x) => x.id).sort(), ['b1', 'b2']);
  assert.strictEqual(b.results.pc11.data.notTransferred, 1);
  assert.strictEqual(b.results.pc11.data.complete, true);
});

test('RB-02 하위 관리자(인력 권한만) — 급여 항목은 기존처럼 거절(항목 단위) · 인력 항목은 성공', async () => {
  seed();
  const items = [
    {k: 'r1s', fn: 'callableGetApplicationsByBiz', data: dayShort('b1')},
    {k: 'a1', fn: 'callableGetAdminAttendances', data: att('b1')},
    {k: 'ps', fn: 'callableGetPayrollSummaries', data: {businessId: 'b1', year: 2026}},
    {k: 'pc', fn: 'callableGetPayrollMonthLedgerCounts', data: {businessId: 'b1', yearMonth: '2026-12'}},
    {k: 'r2s', fn: 'callableGetApplicationsByBiz', data: dayShort('b2')},
  ];
  const {b, ok} = await parityAll(items, 's1');
  assert.strictEqual(ok.r1s, true, '확정 명단(workerOperation)은 허용');
  assert.strictEqual(ok.ps, false);
  assert.strictEqual(b.results.ps.code, 'permission-denied');
  assert.strictEqual(b.results.pc.code, 'permission-denied');
  assert.strictEqual(ok.r2s, false, '남의(배정 밖) 사업장은 기존처럼 거절');
});

test('RB-03 근로자 항목 parity — 내 지원 첫 쪽 · 계약 · 월 근태 · 변경 제안', async () => {
  seed();
  const items = [
    {k: 'p', fn: 'callableGetMyApplications', data: {limit: 20}},
    {k: 'c', fn: 'getMyContracts', data: {pageSize: 200}},
    {k: 'm12', fn: 'getMyMonthlyAttendances', data: {year: 2026, month: 12}},
    {k: 'm11', fn: 'getMyMonthlyAttendances', data: {year: 2026, month: 11}},
    {k: 'rp', fn: 'callableGetMyConfirmedReassignmentProposals', data: {}},
    {k: 'pt', fn: 'callableGetPublishedTOsPaged', data: {pageSize: 30}},
    {k: 'pt2', fn: 'callableGetPublishedTOsPaged', data: {pageSize: 30, type: 'short', city: '서울'}},
  ];
  const {b, ok} = await parityAll(items, 'w1');
  assert.strictEqual(ok.pt, true, '공개 공고 첫 쪽(일자리 탭)도 같은 응답');
  assert.strictEqual(ok.p, true);
  assert.ok(b.results.p.data.applications.length >= 2);
  assert.strictEqual(ok.c, true);
  assert.strictEqual(ok.m12, true);
  // 근로자가 관리자 항목을 넣으면 기존 endpoint 처럼 거절된다(항목 단위)
  const x = await call(X.callableGetReadBundle, {items: [{k: 'a', fn: 'callableGetAdminAttendances', data: att('b1')}]}, 'w1');
  await assert.rejects(call(X.callableGetAdminAttendances, att('b1'), 'w1'), (e) => e.code === x.results.a.code);
  assert.strictEqual(x.results.a.ok, false);
});

test('RB-04 파생 workforceUsers = 확정·계약 대기 uid 의 이름 조회(workerDirectory) 응답과 같다', async () => {
  seed();
  const items = [
    {k: 's', fn: 'callableGetApplicationsByBiz', data: dayShort('b1')},
    {k: 'l', fn: 'callableGetApplicationsByBiz', data: dayLong('b1')},
    {k: 'u', fn: 'workforceUsers', data: {businessId: 'b1', from: ['s', 'l']}},
  ];
  const b = await call(X.callableGetReadBundle, {items}, 'o1');
  assert.strictEqual(b.results.u.ok, true, b.results.u.code);
  assert.deepStrictEqual(b.results.u.data.uids.sort(), ['w1', 'w3'], '확정(w1)·계약 대기(w3)만 — 대기(w2) 제외');
  const direct = await call(X.callableGetUsersBatch, {uids: ['w1', 'w3'], businessId: 'b1', purpose: 'workerDirectory'}, 'o1');
  assert.deepStrictEqual(b.results.u.data.users, direct.users);
  assert.ok(!('accountNumber' in b.results.u.data.users.w1), '목록 목적 — 계좌는 나가지 않는다');
  // 하위 관리자도 같은 권한 경계(이름 조회는 membership)
  const s = await call(X.callableGetReadBundle, {items}, 's1');
  const ds = await call(X.callableGetUsersBatch, {uids: ['w1', 'w3'], businessId: 'b1', purpose: 'workerDirectory'}, 's1');
  assert.deepStrictEqual(s.results.u.data.users, ds.users);
  // 원천 항목이 실패하면 파생도 같은 code 로 실패(빈 이름표 0)
  const t = await call(X.callableGetReadBundle, {items: [
    {k: 's', fn: 'callableGetApplicationsByBiz', data: dayShort('b2')},
    {k: 'u', fn: 'workforceUsers', data: {businessId: 'b2', from: ['s']}},
  ]}, 's1');
  assert.strictEqual(t.results.s.ok, false);
  assert.deepStrictEqual({ok: t.results.u.ok, code: t.results.u.code}, {ok: false, code: t.results.s.code});
  // 다른 사업장의 명단을 원천으로 쓰면 거절
  const z = await call(X.callableGetReadBundle, {items: [
    {k: 's', fn: 'callableGetApplicationsByBiz', data: dayShort('b1')},
    {k: 'u', fn: 'workforceUsers', data: {businessId: 'b2', from: ['s']}},
  ]}, 'o1');
  assert.strictEqual(z.results.u.code, 'invalid-argument');
});

test('RB-05 입력 검증 — 미인증 · 형식 · 허용 목록 밖 · 중복 키 · 상한', async () => {
  seed();
  await assert.rejects(call(X.callableGetReadBundle, {items: ADMIN_ITEMS}, null), (e) => e.code === 'unauthenticated');
  const it = {k: 'a', fn: 'callableGetMyBusiness', data: {}};
  const bad = [
    undefined, [], {items: []}, {items: 'x'}, {items: [it, it]}, {items: [{k: 'a', fn: 'callableCreateTO', data: {}}]},
    {items: [{k: '', fn: 'callableGetMyBusiness'}]}, {items: [{k: 'a', fn: 'callableGetMyBusiness', data: [1]}]},
    {items: Array.from({length: 41}, (_, i) => ({k: `k${i}`, fn: 'callableGetMyBusiness', data: {}}))},
    {items: [{k: 'a', fn: 'callableGetMyBusiness', data: {x: 'y'.repeat(5000)}}]},
    {generation: 'g'.repeat(65), items: [it]},
  ];
  for (const d of bad) {
    await assert.rejects(call(X.callableGetReadBundle, d, 'o1'), (e) => e.code === 'invalid-argument', String(JSON.stringify(d)).slice(0, 80));
  }
  const ok = await call(X.callableGetReadBundle, {items: [it]}, 'o1');
  assert.strictEqual(ok.generation, null);
  assert.strictEqual(ok.results.a.ok, true);
});

test('RB-06 fence 1회 · 쓰기 0 · 부분 실패는 그 항목만', async () => {
  seed();
  F.clearLog();
  await call(X.callableGetReadBundle, {items: ADMIN_ITEMS}, 'o1');
  assert.strictEqual(F.W.reads.filter((r) => r.path && r.path.startsWith('account_deletion_tombstones/')).length, 1, 'fence 1회');
  assert.strictEqual(F.W.commits.length + F.W.direct.length, 0, '읽기 전용');
  // 탈퇴 진행 중이면 묶음 전체가 공통 fence 에서 멈춘다(업무 읽기 0)
  F.put('account_deletion_tombstones/o1', {uid: 'o1'});
  F.clearLog();
  await assert.rejects(call(X.callableGetReadBundle, {items: ADMIN_ITEMS}, 'o1'));
  assert.deepStrictEqual(F.W.reads.map((r) => r.path), ['account_deletion_tombstones/o1']);
  // 한 항목의 저장소 실패 = 그 항목만 internal
  seed();
  F.hooks.afterQuery = (cp) => { if (cp === 'payroll_summaries') throw new Error('synthetic'); };
  const b = await call(X.callableGetReadBundle, {items: ADMIN_ITEMS}, 'o1');
  F.hooks.afterQuery = null;
  assert.deepStrictEqual(b.results.ps, {ok: false, code: 'internal'});
  assert.ok(['mb', 'r1s', 'a1', 'pc11'].every((k) => b.results[k].ok === true), '나머지는 끌려가지 않는다');
});
