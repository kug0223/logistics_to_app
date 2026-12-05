'use strict';
/**
 * [R6-T2 · J10 · 2026-12-04] 읽기 묶음 새 항목 4 — 계약 목록 · 계약 미발송 · flexSlotsView · workTypesView.
 *   R1 개별 endpoint = 묶음 항목(같은 handler · 같은 응답 · 같은 오류 code) · 쓰기 0
 *   R2 flexSlotsView — 요청 사업장 canManageTo + 공고별 실제 소속 · 다른 사업장/없는 공고 = 같은 not-found · 빈 슬롯 = ok:true []
 *   R3 flexSlotsView 한도 — toIds 0·41·중복·'/' = invalid-argument · 문서 합계 4000 초과 공고 = resource-exhausted(빈 목록 아님)
 *   R4 workTypesView — 관계만(목적 플래그 없음) · 활성만 · displayOrder 순 · 100 초과 truncated · 남의 사업장 거절 · 쓰기 0
 *   R5 묶을 수 없는 이름 = 요청 전체 invalid-argument(구 서버가 새 항목을 거절하는 모양 · 앱 fallback 근거)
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
  'callableGetReadBundle', 'callableGetContractsByBiz', 'callableGetUnsentApplicationsByBiz',
  'srvHandleFlexSlotsView', 'srvHandleWorkTypesView',
], F, {HttpsError, console: QCON, Date: FakeDate});

const req = (uid, data) => ({data, auth: {uid, token: {}}});
async function outcome(fn) {
  try {
    return {ok: true, data: await fn()};
  } catch (e) {
    return {ok: false, code: e.code || 'Error', message: e.message};
  }
}
const snapshotStore = () => JSON.stringify([...F.STORE.entries()].sort());
const bundle = (uid, items) => X.callableGetReadBundle(req(uid, {items}));

function seed() {
  F.reset();
  F.put('businesses/b1', {name: 'b1', ownerId: 'own', adminIds: ['own']});
  F.put('businesses/b2', {name: 'b2', ownerId: 'own2', adminIds: ['own2']});
  F.put('users/own', {role: 'BUSINESS_ADMIN', accountStatus: 'active'});
  F.put('users/own2', {role: 'BUSINESS_ADMIN', accountStatus: 'active'});
  F.put('users/sTo', {role: 'USER', accountStatus: 'active', subAdminBusinessIds: ['b1']});
  F.put('businesses/b1/members/sTo', {uid: 'sTo', permissions: {canManageTo: true}});
  F.put('users/sWage', {role: 'USER', accountStatus: 'active', subAdminBusinessIds: ['b1']});
  F.put('businesses/b1/members/sWage', {uid: 'sWage', permissions: {canManageWage: true}});
  F.put('users/plain', {role: 'USER', accountStatus: 'active'});
  // 공고·슬롯
  F.put('tos/t1', {businessId: 'b1', type: 'flex'});
  F.put('tos/t1/slots/s2', {date: '2026-12-11', status: 'open'});
  F.put('tos/t1/slots/s1', {date: '2026-12-10', status: 'open'});
  F.put('tos/tEmpty', {businessId: 'b1', type: 'flex'});
  F.put('tos/tOther', {businessId: 'b2', type: 'flex'});
  F.put('tos/tOther/slots/x', {date: '2026-12-10'});
  // 업무 유형
  F.put('businesses/b1/workTypes/w2', {name: '포장', isActive: true, displayOrder: 2});
  F.put('businesses/b1/workTypes/w1', {name: '분류', isActive: true, displayOrder: 1});
  F.put('businesses/b1/workTypes/w0', {name: '옛', isActive: false, displayOrder: 0});
  // 계약·지원서
  F.put('employment_contracts/c1', {businessId: 'b1', status: 'active', applicationId: 'a1', workerId: 'w1'});
  F.put('employment_contracts/c2', {businessId: 'b2', status: 'active', applicationId: 'a9', workerId: 'w9'});
  F.put('applications/a2', {businessId: 'b1', status: 'CONTRACT_PENDING', uid: 'w2', applicantName: '근로자2', toId: 't1'});
}

test('R1 계약 목록·미발송 — 개별 endpoint = 묶음 항목 · 쓰기 0', async () => {
  seed();
  for (const [fn, call, data] of [
    ['callableGetContractsByBiz', X.callableGetContractsByBiz, {businessId: 'b1'}],
    ['callableGetUnsentApplicationsByBiz', X.callableGetUnsentApplicationsByBiz, {businessId: 'b1'}],
  ]) {
    for (const uid of ['own', 'sWage', 'plain', 'own2']) {
      const before = snapshotStore();
      const solo = await outcome(() => call(req(uid, data)));
      const b = await bundle(uid, [{k: 'x', fn, data}]);
      const item = b.results.x;
      assert.strictEqual(item.ok, solo.ok, `${fn} ${uid}`);
      if (solo.ok) assert.deepStrictEqual(item.data, solo.data, `${fn} ${uid}`);
      else assert.strictEqual(item.code, solo.code, `${fn} ${uid}`);
      assert.strictEqual(snapshotStore(), before, `쓰기 0 ${fn} ${uid}`);
    }
  }
  const unsentOwn = await X.callableGetUnsentApplicationsByBiz(req('own', {businessId: 'b1'}));
  assert.ok(Array.isArray(unsentOwn.applications), '소유자 미발송 조회 성공');
  const own = await X.callableGetContractsByBiz(req('own', {businessId: 'b1'}));
  assert.deepStrictEqual(own.contracts.map((c) => c.id), ['c1'], '다른 사업장 계약 0');
  const denied = await outcome(() => X.callableGetContractsByBiz(req('sWage', {businessId: 'b1'})));
  assert.strictEqual(denied.code, 'permission-denied');
});

test('R2 flexSlotsView — 요청 사업장 인가 + 공고별 실제 소속 · 빈 정상값과 실패 구별', async () => {
  seed();
  const before = snapshotStore();
  const r = await X.srvHandleFlexSlotsView(req('own', {businessId: 'b1', toIds: ['t1', 'tEmpty', 'tOther', 'tNone']}));
  assert.deepStrictEqual(r.results.t1.slots.map((s) => s.id), ['s1', 's2'], 'date 순');
  assert.strictEqual(r.results.t1.ok, true);
  assert.strictEqual(r.results.t1.probeFull, false);
  assert.deepStrictEqual(r.results.tEmpty, {ok: true, slots: [], probeFull: false});
  assert.deepStrictEqual(r.results.tOther, {ok: false, code: 'not-found'}, '다른 사업장 공고 = 없는 공고와 같은 답');
  assert.deepStrictEqual(r.results.tNone, {ok: false, code: 'not-found'});
  assert.strictEqual(snapshotStore(), before, '쓰기 0');
  // 인가 — 하위 관리자 canManageTo 만 · 남의 사업장 소유자 거절
  assert.strictEqual((await outcome(() => X.srvHandleFlexSlotsView(req('sTo', {businessId: 'b1', toIds: ['t1']})))).ok, true);
  assert.strictEqual((await outcome(() => X.srvHandleFlexSlotsView(req('sWage', {businessId: 'b1', toIds: ['t1']})))).code,
    'permission-denied');
  assert.strictEqual((await outcome(() => X.srvHandleFlexSlotsView(req('own2', {businessId: 'b1', toIds: ['t1']})))).code,
    'permission-denied');
  // 자기 사업장으로 요청해도 남의 공고는 not-found
  const o2 = await X.srvHandleFlexSlotsView(req('own2', {businessId: 'b2', toIds: ['t1', 'tOther']}));
  assert.deepStrictEqual(o2.results.t1, {ok: false, code: 'not-found'});
  assert.strictEqual(o2.results.tOther.ok, true);
  // 묶음 = 개별 handler
  const b = await bundle('own', [{k: 'f', fn: 'flexSlotsView', data: {businessId: 'b1', toIds: ['t1', 'tOther']}}]);
  assert.deepStrictEqual(b.results.f.data,
    await X.srvHandleFlexSlotsView(req('own', {businessId: 'b1', toIds: ['t1', 'tOther']})));
});

test('R3 flexSlotsView 한도 — 입력 상한 · 문서 합계 상한', async () => {
  seed();
  const bad = [[], Array.from({length: 41}, (_, i) => `t${i}`), ['t1', 't1'], ['a/b'], [''], [7]];
  for (const toIds of bad) {
    const r = await outcome(() => X.srvHandleFlexSlotsView(req('own', {businessId: 'b1', toIds})));
    assert.strictEqual(r.code, 'invalid-argument', JSON.stringify(toIds).slice(0, 40));
  }
  assert.strictEqual((await outcome(() => X.srvHandleFlexSlotsView(req('own', {businessId: 'b/1', toIds: ['t1']})))).code,
    'invalid-argument');
  assert.strictEqual((await outcome(() => X.srvHandleFlexSlotsView({data: {businessId: 'b1', toIds: ['t1']}}))).code,
    'unauthenticated');
  // 문서 합계 4000 — 공고 8개 × 501(상한+1) = 4008 → 마지막 공고는 resource-exhausted
  const ids = [];
  for (let t = 0; t < 8; t++) {
    const id = `big${t}`;
    ids.push(id);
    F.put(`tos/${id}`, {businessId: 'b1', type: 'flex'});
    for (let s = 0; s < 502; s++) F.put(`tos/${id}/slots/s${String(s).padStart(3, '0')}`, {date: `2027-01-${String(1 + (s % 28)).padStart(2, '0')}`});
  }
  const r = await X.srvHandleFlexSlotsView(req('own', {businessId: 'b1', toIds: ids}));
  for (let t = 0; t < 7; t++) {
    assert.strictEqual(r.results[ids[t]].ok, true, ids[t]);
    assert.strictEqual(r.results[ids[t]].slots.length, 501);
    assert.strictEqual(r.results[ids[t]].probeFull, true);
  }
  assert.deepStrictEqual(r.results[ids[7]], {ok: false, code: 'resource-exhausted'});
});

test('R4 workTypesView — 관계만 · 활성 · 순서 · truncated · 쓰기 0', async () => {
  seed();
  const before = snapshotStore();
  const r = await X.srvHandleWorkTypesView(req('sWage', {businessId: 'b1'}));
  assert.deepStrictEqual(r.workTypes.map((w) => w.id), ['w1', 'w2']);
  assert.strictEqual(r.truncated, false);
  assert.strictEqual(snapshotStore(), before, '쓰기 0');
  assert.strictEqual((await outcome(() => X.srvHandleWorkTypesView(req('own2', {businessId: 'b1'})))).code, 'permission-denied');
  assert.strictEqual((await outcome(() => X.srvHandleWorkTypesView(req('plain', {businessId: 'b1'})))).code, 'permission-denied');
  assert.strictEqual((await outcome(() => X.srvHandleWorkTypesView(req('own', {businessId: 'bNone'})))).code, 'not-found');
  assert.strictEqual((await outcome(() => X.srvHandleWorkTypesView(req('own', {})))).code, 'invalid-argument');
  for (let i = 0; i < 101; i++) F.put(`businesses/b1/workTypes/z${i}`, {name: `z${i}`, isActive: true, displayOrder: 10 + i});
  const t = await X.srvHandleWorkTypesView(req('own', {businessId: 'b1'}));
  assert.strictEqual(t.workTypes.length, 100);
  assert.strictEqual(t.truncated, true);
  const b = await bundle('own', [{k: 'w', fn: 'workTypesView', data: {businessId: 'b1'}}]);
  assert.deepStrictEqual(b.results.w.data, t);
});

test('R5 묶을 수 없는 이름은 요청 전체 거절(구 서버가 새 항목을 거절하는 모양 · 앱은 개별 경로로)', async () => {
  seed();
  const r = await outcome(() => bundle('own', [{k: 'a', fn: 'callableGetMyBusiness', data: {}}, {k: 'b', fn: 'noSuchView', data: {}}]));
  assert.strictEqual(r.code, 'invalid-argument');
  assert.strictEqual(r.message, '묶을 수 없는 항목입니다.');
});
