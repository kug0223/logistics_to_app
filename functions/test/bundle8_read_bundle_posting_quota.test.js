'use strict';
/**
 * [12-06 속도] 읽기 묶음 허용 목록 추가 — 공고 탭 한도 요약(callableGetPostingQuotaSummary).
 *   공고 탭 첫 진입에서 이 함수만 따로 깨어나 2.5초를 기다렸다(에뮬레이터 측정) → 데워진 묶음 인스턴스로.
 *   RB8-01 소유자 parity — 개별 endpoint 응답과 deepEqual · 실제 범위 1개 이상(빈 parity 방지)
 *   RB8-02 하위 관리자(canManageTo 없음) · 남의 사업장 = 개별과 같은 응답(denied) · 입력 오류 = 같은 code
 *   RB8-03 쓰기 0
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
const ROOTS = ['callableGetReadBundle', 'callableGetPostingQuotaSummary'];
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
const Q = (ids) => ({businessIds: ids});
async function parity(items, uid) {
  const b = await call(X.callableGetReadBundle, {generation: 'g8', items}, uid);
  assert.deepStrictEqual(Object.keys(b.results).sort(), items.map((i) => i.k).sort());
  const ok = {};
  for (const it of items) ok[it.k] = await same(b.results[it.k], () => call(X.callableGetPostingQuotaSummary, it.data, uid), it.k);
  return {b, ok};
}

test('RB8-01 소유자 — 한도 요약이 개별 endpoint 응답과 같다', async () => {
  seed();
  const {b, ok} = await parity([{k: 'q', fn: 'callableGetPostingQuotaSummary', data: Q(['b1', 'b2'])}], 'o1');
  assert.ok(ok.q, '실제 성공');
  assert.ok(b.results.q.data.scopes.length >= 1, '범위가 실제로 있다');
  assert.deepStrictEqual(b.results.q.data.scopes[0].businessIds, ['b1', 'b2'], '같은 소유자 = 한 범위');
});

test('RB8-02 하위 관리자 · 남의 사업장 · 입력 오류 — 개별과 같은 결과', async () => {
  seed();
  const s = await parity([{k: 'q', fn: 'callableGetPostingQuotaSummary', data: Q(['b1'])}], 's1');
  assert.ok(s.ok.q);
  assert.deepStrictEqual(s.b.results.q.data.denied, ['b1'], 'canManageTo 없음 = denied');
  const x = await parity([{k: 'q', fn: 'callableGetPostingQuotaSummary', data: Q(['b1'])}], 'x1');
  assert.deepStrictEqual(x.b.results.q.data.denied, ['b1']);
  const bad = await parity([{k: 'q', fn: 'callableGetPostingQuotaSummary', data: Q([])}], 'o1');
  assert.strictEqual(bad.b.results.q.code, 'invalid-argument');
});

test('RB8-03 쓰기 0', async () => {
  seed();
  F.clearLog();
  await call(X.callableGetReadBundle, {items: [{k: 'q', fn: 'callableGetPostingQuotaSummary', data: Q(['b1', 'b2'])}]}, 'o1');
  // 읽기 전용 거래도 가짜 저장소에 빈 커밋으로 남는다 — 실제 쓰기 내용이 0 인지 본다.
  assert.strictEqual(F.W.commits.reduce((a, c) => a + c.writes.length, 0) + F.W.direct.length, 0, '읽기 전용');
});
