'use strict';
/**
 * [N5S · D296-PUB-01 서버 몫] 공개 → 비공개 명시 전환 — 상태 묶음 · 게시 만료 연장 0 · 재공개 · 미공개 상태 재계산 · 기존 관계 유지.
 *   N5S_EXPECT_OLD=1 이면 이전 원문(N7S 판 76b2e2e8)의 결함을 재현하는 쪽으로 기대를 뒤집는다(새 셀 skip).
 */
const {test} = require('node:test');
const assert = require('assert');
const {createFakeFirestore} = require('./consent_r4d_fakestore');
const {loadIndexClosure} = require('./auth_kakao_index_harness');

const RealDate = Date;
let NOW = RealDate.UTC(2026, 10, 27, 3, 0);
class FakeDate extends RealDate {
  constructor(...a) { if (a.length === 0) super(NOW); else super(...a); }
  static now() { return NOW; }
  static [Symbol.hasInstance](v) { return v instanceof RealDate; } // [시험 도구] local 모듈의 instanceof Date
}
class HttpsError extends Error { constructor(c, m, d) { super(m); this.code = c; this.details = d; } }
const Q = {}; for (const k of ['log', 'info', 'warn', 'error', 'debug']) Q[k] = () => {};
const F = createFakeFirestore({now: () => NOW});
const OLD = process.env.N5S_EXPECT_OLD === '1';
const {exports: X} = loadIndexClosure(['callableUpdateTO', 'callablePublishTO', 'syncTOStatusFromSlots', 'onTOStatusChanged',
  'srvCountsTowardPostingQuota'], F, {HttpsError, console: Q, Date: FakeDate});
// [시험 도구 shim · n6 시험과 같음] 가짜 FieldValue 는 객체라 원문 'v instanceof admin.firestore.FieldValue' 가 TypeError 다.
{
  const fvFn = function FieldValue() {};
  for (const k of Object.keys(F.FieldValue)) fvFn[k] = F.FieldValue[k];
  Object.defineProperty(fvFn, Symbol.hasInstance, {value: (v) => F.isFV(v)});
  F.FV.prototype.isEqual = function(o) { return F.isFV(o) && o.kind === this.kind && JSON.stringify(this.args) === JSON.stringify(o.args); };
  F.admin.firestore.FieldValue = fvFn;
}
const Ts = F.Ts;
const DAY = 86400000;
const P0 = RealDate.UTC(2026, 10, 25, 0, 0); // [N5R · 303r] E = 12-02 > NOW(11-27) — 정상 재공개 fixture 는 미래 E(예전 11-27 00:00 은 이미 만료된 E 를 성공으로 고정했다)
const E7 = P0 + 7 * DAY;
const iso = (ms) => (ms == null ? null : new RealDate(ms).toISOString());
function base(over = {}) {
  F.reset(); NOW = RealDate.UTC(2026, 10, 27, 3, 0);
  F.put('users/own1', {role: 'BUSINESS_ADMIN', accountStatus: 'active'});
  F.put('users/sa1', {role: 'SUPER_ADMIN', accountStatus: 'active'});
  F.put('businesses/b1', {name: 'b', ownerId: 'own1', adminIds: ['own1'], isApproved: true, city: '서울'});
  F.put('tos/t1', Object.assign({businessId: 'b1', creatorUID: 'own1', type: 'contract', status: 'ACTIVE', isPublished: true, publishMode: 'immediate',
    publishAt: new Ts(P0), postingDurationDays: 7, postingExpiryDate: new Ts(E7), createdAt: new Ts(P0 - DAY), postingCapacityScopeKey: 'ADMIN:own1',
    title: '장기', description: 'a', editRevision: 1, totalConfirmed: 1, totalPending: 1,
    workDetails: [{workType: '포장', startTime: '09:00', endTime: '18:00', requiredCount: 2, wage: 12000, wageType: 'hourly'}]}, over));
  F.put('applications/appC', {toId: 't1', uid: 'w1', businessId: 'b1', status: 'CONFIRMED', type: 'long_term'});
  F.put('applications/appP', {toId: 't1', uid: 'w2', businessId: 'b1', status: 'PENDING', type: 'long_term'});
  F.put('applications/appI', {toId: 't1', uid: 'w3', businessId: 'b1', status: 'INVITED', type: 'long_term'});
  F.put('employment_contracts/c1', {toId: 't1', applicationId: 'appC', status: 'completed'});
  F.put('attendance/appC_20261126', {applicationId: 'appC', userId: 'w1', businessId: 'b1', status: 'present', wageStatus: 'confirmed', finalWage: 90000});
}
const upd = (updates, rev = 1, uid = 'own1') => X.callableUpdateTO({auth: {uid, token: {}}, data: {toId: 't1', updates, expectedEditRevision: rev}});
const pub = (uid = 'sa1') => X.callablePublishTO({auth: {uid, token: {}}, data: {toId: 't1'}});
const exp = () => { const v = F.get('tos/t1').postingExpiryDate; return v && v.toMillis ? v.toMillis() : null; };
// 앱 비공개 저장 payload(edit_to_screen 미공개 분기 · 확인창 뒤)
const unpublishPayload = {title: '장기', description: 'a', publishMode: 'draft', isPublished: false, status: 'DRAFT', publishAt: null,
  publishDaysBefore: null, publishTime: null, postingDurationDays: 7};
const relSnapshot = () => ['applications/appC', 'applications/appP', 'applications/appI', 'employment_contracts/c1', 'attendance/appC_20261126']
  .map((p) => JSON.stringify(F.get(p)));

test('U1 앱 비공개 payload — 묶음(DRAFT·false·draft·publishAt 삭제) · 만료 E 유지(지금 + 기간으로 밀지 않음) · 전환 기록', async () => {
  base();
  await upd(unpublishPayload);
  const t = F.get('tos/t1');
  assert.deepStrictEqual([t.isPublished, t.status, t.publishMode, t.publishAt], [false, 'DRAFT', 'draft', undefined]);
  if (OLD) { assert.strictEqual(iso(exp()), iso(NOW + 7 * DAY), '재현: 비공개 저장이 만료를 지금 + 7일로 민다'); return; }
  assert.strictEqual(iso(exp()), iso(E7));
  assert.ok(t.unpublishedAt != null, '전환 기록');
});

test('U2 부분 payload {isPublished:false} — 서버가 status DRAFT 로 맞춰 한도에서 빠진다', async () => {
  base();
  await upd({isPublished: false});
  const t = F.get('tos/t1');
  if (OLD) { assert.strictEqual(t.status, 'ACTIVE', '재현: 비공개인데 ACTIVE(한도 차지)'); return; }
  assert.deepStrictEqual([t.isPublished, t.status, t.publishMode], [false, 'DRAFT', 'draft']);
  assert.strictEqual(X.srvCountsTowardPostingQuota(t, NOW), false, '활성 한도에서 빠짐');
});

test('U3 기존 관계 유지 — 비공개 전환 + 상태 트리거 뒤 지원(확정·대기·초대)·계약·근태 문서 무변경', async () => {
  base();
  const before = relSnapshot();
  const b = F.get('tos/t1');
  await upd(unpublishPayload);
  const a = F.get('tos/t1');
  await X.onTOStatusChanged({params: {toId: 't1'}, data: {before: {data: () => b}, after: {data: () => a}}});
  assert.deepStrictEqual(relSnapshot(), before);
});

test('U4 재공개(callablePublishTO) — 비공개 전환 이력이 있으면 기존 만료 유지(숨김/재공개 연장 0)', async (t) => {
  if (OLD) { t.skip('이전 원문은 전환 기록이 없다 — U5 대조'); return; }
  base();
  await upd(unpublishPayload);
  NOW += 2 * DAY;
  await pub();
  const d = F.get('tos/t1');
  assert.deepStrictEqual([d.isPublished, d.status], [true, 'ACTIVE']);
  assert.strictEqual(iso(exp()), iso(E7));
});

test('U5 숨김 → 재공개 반복(3회) — 만료가 늘지 않는다', async () => {
  base();
  let rev = 1;
  for (let i = 0; i < 3; i++) {
    NOW += DAY;
    await upd(unpublishPayload, rev); rev++;
    await pub();
  }
  if (OLD) { assert.strictEqual(iso(exp()), iso(NOW + 7 * DAY), '재현: 재공개마다 지금 + 7일'); return; }
  assert.strictEqual(iso(exp()), iso(E7));
});

test('U6 최초 공개(전환 이력 없는 초안) — 지금 + 기간(기존 동작 유지)', async () => {
  base({isPublished: false, status: 'DRAFT', publishMode: 'draft', publishAt: null, postingExpiryDate: new Ts(P0)}); // 초안에 남은 옛 만료일이 있어도 최초 공개는 새 기간
  await pub();
  assert.strictEqual(iso(exp()), iso(NOW + 7 * DAY));
});

test('U7 공개 중 설명만 편집 — 공개 유지 · 전환 기록 없음(비간섭)', async () => {
  base();
  await upd({description: 'b', postingDurationDays: 7});
  const t = F.get('tos/t1');
  assert.deepStrictEqual([t.isPublished, t.status, t.unpublishedAt], [true, 'ACTIVE', undefined]);
  assert.strictEqual(iso(exp()), iso(E7));
});

function flexWithSlots(status, isPublished, slotStatuses) {
  F.reset();
  F.put('tos/f1', {businessId: 'b1', type: 'flex', status, isPublished, publishMode: isPublished ? 'immediate' : (status === 'SCHEDULED' ? 'scheduled' : 'draft')});
  slotStatuses.forEach((s, i) => F.put(`tos/f1/slots/s${i}`, {status: s, date: new Ts(NOW + i * DAY)}));
}
test('U8 슬롯 만료 뒤 상태 재계산 — DRAFT·SCHEDULED 는 열린 슬롯이 남아도 ACTIVE 로 올리지 않는다', async () => {
  for (const st of ['DRAFT', 'SCHEDULED']) {
    flexWithSlots(st, false, ['closed', 'open']);
    await X.syncTOStatusFromSlots(F.db, 'f1', new Ts(NOW));
    const s = F.get('tos/f1').status;
    if (OLD) { assert.strictEqual(s, 'ACTIVE', `재현: ${st} → ACTIVE`); continue; }
    assert.strictEqual(s, st);
  }
});

test('U9 유지 — 미공개라도 전부 만료면 CLOSED · 공개 중 CLOSED(자동) → 열린 슬롯이면 ACTIVE', async () => {
  flexWithSlots('DRAFT', false, ['closed', 'closed']);
  await X.syncTOStatusFromSlots(F.db, 'f1', new Ts(NOW));
  assert.strictEqual(F.get('tos/f1').status, 'CLOSED');
  flexWithSlots('CLOSED', true, ['closed', 'open']);
  await X.syncTOStatusFromSlots(F.db, 'f1', new Ts(NOW));
  assert.strictEqual(F.get('tos/f1').status, 'ACTIVE');
});

test('U10 동시 편집 — 다른 관리자가 먼저 저장(revision 2)하면 비공개 전환 거절 · 쓰기 0', async () => {
  base({editRevision: 2});
  let e = null;
  try { await upd(unpublishPayload, 1); } catch (x) { e = x; }
  assert.ok(e && e.code === 'failed-precondition', e && e.message);
  assert.strictEqual(F.get('tos/t1').isPublished, true);
});
