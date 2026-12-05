'use strict';
/**
 * [bundle5 · 2026-12-03 · 감사317 §5 Q4 수용] 읽기 묶음 허용 목록 추가 2건 — 공고 탭 첫 진입(callableGetAdminTOs) ·
 *   업무별 현황 회차(callableGetDayStaffingDetail). 기존 handler 를 같은 auth 로 위임한다(본문 변경 0).
 *
 *   A index.ts 원문 폐포(auth_kakao_index_harness.loadIndexClosure) + 가짜 저장소 — 네트워크·실제 Firestore 0.
 *   RB5-01 소유자 parity — 각 항목 = 같은 auth·같은 인자의 개별 endpoint 응답(deepEqual) · 실제 성공(빈 parity 방지).
 *   RB5-02 하위 관리자(canManageTo 없음) · 남의 사업장 — 개별 endpoint 와 같은 code 로 항목 단위 거절 · 입력 오류도 같은 code.
 *   RB5-03 쓰기 0 · fence 1회 · callableCheckIdCardAccessBatch(읽기 중 쓰기)는 여전히 허용 목록 밖.
 */
process.env.TZ = 'UTC';
const {test} = require('node:test');
const assert = require('assert');
const {createFakeFirestore} = require('./consent_r4d_fakestore');
const {loadIndexClosure} = require('./auth_kakao_index_harness');

const RealDate = Date;
const H = 3600 * 1000; const DAY = 24 * H; const KST = 9 * H;
const kstMid = (y, m, d) => RealDate.UTC(y, m - 1, d) - KST;
const NOW = kstMid(2026, 12, 3) + 10 * H;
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
const ROOTS = ['callableGetReadBundle', 'callableGetAdminTOs', 'callableGetDayStaffingDetail'];
const {exports: X, info} = loadIndexClosure(ROOTS, F, {HttpsError, console: QCON, Date: FakeDate});
console.log('[폐포] ' + info);
const call = (fn, data, uid) => fn({data, auth: uid ? {uid, token: {}} : undefined});
const D0 = kstMid(2026, 12, 3);

function seed() {
  F.reset();
  F.put('users/o1', {role: 'BUSINESS_ADMIN', accountStatus: 'active', name: '사장', managedBusinessIds: ['b1', 'b2']});
  F.put('users/s1', {role: 'USER', accountStatus: 'active', name: '부관리', subAdminBusinessIds: ['b1']});
  F.put('users/x1', {role: 'BUSINESS_ADMIN', accountStatus: 'active', name: '남', managedBusinessIds: ['b9']});
  F.put('users/w1', {role: 'USER', accountStatus: 'active', name: '근로자'});
  F.put('businesses/b1', {ownerId: 'o1', adminIds: [], name: '가게1', isApproved: true, createdAt: new Ts(NOW - 30 * DAY)});
  F.put('businesses/b2', {ownerId: 'o1', adminIds: [], name: '가게2', isApproved: true, createdAt: new Ts(NOW - 20 * DAY)});
  F.put('businesses/b9', {ownerId: 'x1', adminIds: [], name: '남의가게', isApproved: true});
  F.put('businesses/b1/members/s1', {permissions: {canManageWorkers: true, canManageTo: false, canManageWage: false}});
  F.put('tos/t1', {businessId: 'b1', type: 'flex', status: 'ACTIVE', isPublished: true, title: '공고1',
    createdAt: new Ts(NOW - 3 * DAY), workDetails: [{workType: '포장', startTime: '09:00', endTime: '18:00', wage: 10030}]});
  F.put('tos/t1/slots/s1', {date: new Ts(D0), workDetails: [{wdId: 'wd1', workType: '포장', startTime: '09:00:00',
    endTime: '18:00:00', wage: 11000, requiredCount: 3}], workDetailCounts: {wd1: {requiredCount: 3, confirmedCount: 1}}});
  F.put('tos/t1/slots/s2', {date: new Ts(D0 + DAY)});
  F.put('tos/t2', {businessId: 'b2', type: 'short', status: 'ACTIVE', createdAt: new Ts(NOW - DAY), workDetails: []});
  F.put('tos/t3', {businessId: 'b1', type: 'short', status: 'CLOSED', createdAt: new Ts(NOW - 9 * DAY), workDetails: []});
  F.put('tos/t4', {businessId: 'b1', type: 'short', status: 'DRAFT', isPublished: false, isDeleted: true,
    createdAt: new Ts(NOW - 2 * DAY), workDetails: []});
  F.put('applications/a1', {uid: 'w1', businessId: 'b1', toId: 't1', slotId: 's1', status: 'CONFIRMED', type: 'flex',
    workDate: new Ts(D0), startTime: '09:00', endTime: '18:00', workType: '포장', appliedAt: new Ts(NOW - 2 * DAY)});
}

/** 항목 r 이 기존 endpoint 호출 f 와 같은가 — 성공이면 data deepEqual, 실패면 같은 code. @return {boolean} 성공 여부 */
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

const FN = {callableGetAdminTOs: () => X.callableGetAdminTOs, callableGetDayStaffingDetail: () => X.callableGetDayStaffingDetail};
async function parity(items, uid) {
  const b = await call(X.callableGetReadBundle, {generation: 'g5', items}, uid);
  assert.strictEqual(b.version, 1);
  assert.strictEqual(b.uid, uid);
  assert.strictEqual(b.generation, 'g5');
  assert.deepStrictEqual(Object.keys(b.results).sort(), items.map((i) => i.k).sort());
  const ok = {};
  for (const it of items) ok[it.k] = await same(b.results[it.k], () => call(FN[it.fn](), it.data, uid), `${it.fn}:${it.k}`);
  return {b, ok};
}

const tos = (ids, o = {}) => Object.assign({activeOnly: false, closedOnly: false, businessIds: ids}, o);
const staff = (b) => ({businessId: b, dateMs: D0});

test('RB5-01 소유자 — 공고 목록 · 업무별 현황 회차가 개별 endpoint 응답과 같다(deepEqual)', async () => {
  seed();
  const items = [
    {k: 't', fn: 'callableGetAdminTOs', data: tos(['b1', 'b2'])},
    {k: 'ta', fn: 'callableGetAdminTOs', data: tos(['b1'], {activeOnly: true})},
    {k: 'tc', fn: 'callableGetAdminTOs', data: tos(['b1'], {activeOnly: false, closedOnly: true})},
    {k: 'u1', fn: 'callableGetDayStaffingDetail', data: staff('b1')},
    {k: 'u2', fn: 'callableGetDayStaffingDetail', data: staff('b2')},
  ];
  const {b, ok} = await parity(items, 'o1');
  assert.ok(Object.values(ok).every(Boolean), '소유자 항목은 모두 실제 성공(빈 parity 방지)');
  assert.deepStrictEqual(b.results.t.data.items.map((x) => x.id).sort(), ['t1', 't2', 't3'], '소프트삭제 t4 제외 — 기존과 같다');
  assert.deepStrictEqual(b.results.tc.data.items.map((x) => x.id), ['t3']);
  assert.ok(b.results.u1.data.rows.length >= 1, '그 날 FLEX 회차가 실제로 있다');
  assert.strictEqual(b.results.u1.data.rows[0].wdId, 'wd1');
});

test('RB5-02 하위 관리자(canManageTo 없음) · 남의 사업장 · 입력 오류 — 개별 endpoint 와 같은 code 로 항목 단위 거절', async () => {
  seed();
  const items = [
    {k: 't', fn: 'callableGetAdminTOs', data: tos(['b1'])},
    {k: 'u', fn: 'callableGetDayStaffingDetail', data: staff('b1')},
    {k: 'u9', fn: 'callableGetDayStaffingDetail', data: staff('b9')},
    {k: 'bad', fn: 'callableGetDayStaffingDetail', data: {businessId: 'b1'}},
    {k: 't0', fn: 'callableGetAdminTOs', data: {activeOnly: false, closedOnly: false}},
  ];
  const {b, ok} = await parity(items, 's1');
  assert.strictEqual(ok.t, false, '공고 목록 = canManageTo — 기존처럼 거절');
  assert.strictEqual(b.results.t.code, 'permission-denied');
  assert.strictEqual(ok.u9, false, '배정 밖 사업장');
  assert.strictEqual(ok.bad, false);
  assert.strictEqual(b.results.bad.code, 'invalid-argument');
  assert.strictEqual(b.results.t0.code, 'invalid-argument', '사업장 미지정(비슈퍼) = 기존 입력 오류');
  // 남의 사업장 관리자(x1)도 같은 경계
  const x = await parity([{k: 't', fn: 'callableGetAdminTOs', data: tos(['b1'])},
    {k: 'u', fn: 'callableGetDayStaffingDetail', data: staff('b1')}], 'x1');
  assert.ok(Object.values(x.ok).every((v) => v === false));
  // 미인증은 묶음 자체가 거절(기존 RB-05 와 같다)
  await assert.rejects(call(X.callableGetReadBundle, {items}, null), (e) => e.code === 'unauthenticated');
});

test('RB5-03 쓰기 0 · fence 1회 · 신분증 일괄 확인(읽기 중 쓰기)은 여전히 허용 목록 밖', async () => {
  seed();
  F.clearLog();
  await call(X.callableGetReadBundle, {items: [
    {k: 't', fn: 'callableGetAdminTOs', data: tos(['b1', 'b2'])},
    {k: 'u', fn: 'callableGetDayStaffingDetail', data: staff('b1')},
  ]}, 'o1');
  assert.strictEqual(F.W.commits.length + F.W.direct.length, 0, '읽기 전용');
  assert.strictEqual(F.W.reads.filter((r) => r.path && r.path.startsWith('account_deletion_tombstones/')).length, 1, 'fence 1회');
  await assert.rejects(call(X.callableGetReadBundle, {items: [
    {k: 'i', fn: 'callableCheckIdCardAccessBatch', data: {businessId: 'b1', uids: ['w1']}},
  ]}, 'o1'), (e) => e.code === 'invalid-argument', '판정317: 만료 쓰기 분리 전에는 묶지 않는다');
});
