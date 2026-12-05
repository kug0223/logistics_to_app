'use strict';
/**
 * [N6 · D296-PUB-02 서버] 공개 중 장기 공고의 일반 편집이 게시 만료일을 '지금 + 기간'으로 밀지 않는다(구앱 publishAt:null 방어).
 *   만료 E 유지 · 기간 명시 변경(원래 기준 + 새 기간) · 공개 전 예약→즉시(지금 + 기간 · 기존) · 공개 기록 보존 · 반복 편집 무제한 연장 0 ·
 *   fresh 문서 기준(거래 안) · 명시 재개(지금 + 기간 · 기존 정책) · 동시 편집 거절 · 명시 비공개 전환 비간섭.
 *   N6_EXPECT_OLD=1 이면 이전 원문의 결함(설명만 고쳐도 지금 + 기간)을 재현하는 쪽으로 기대를 뒤집는다(새 셀 skip).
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
}
class HttpsError extends Error { constructor(c, m, d) { super(m); this.code = c; this.details = d; } }
const LOGS = [];
const Q = {}; for (const k of ['log', 'info', 'warn', 'error', 'debug']) Q[k] = (...a) => LOGS.push(a.map(String).join(' '));
const F = createFakeFirestore({now: () => NOW});
const OLD = process.env.N6_EXPECT_OLD === '1';
const {exports: X} = loadIndexClosure(['callableUpdateTO'], F, {HttpsError, console: Q, Date: FakeDate});
// [시험 도구 shim · 이 파일 한정] 가짜 FieldValue 는 객체라 원문의 'v instanceof admin.firestore.FieldValue'(srvPreviewTOUpdate)가 TypeError 다.
//   함수 껍데기 + Symbol.hasInstance + isEqual 만 더한다(값 의미 불변 · 원문 수정 0).
{
  const fvFn = function FieldValue() {};
  for (const k of Object.keys(F.FieldValue)) fvFn[k] = F.FieldValue[k];
  Object.defineProperty(fvFn, Symbol.hasInstance, {value: (v) => F.isFV(v)});
  F.FV.prototype.isEqual = function(o) { return F.isFV(o) && o.kind === this.kind && JSON.stringify(this.args) === JSON.stringify(o.args); };
  F.admin.firestore.FieldValue = fvFn;
}
const Ts = F.Ts;
const DAY = 86400000;
const P0 = RealDate.UTC(2026, 10, 20, 0, 0); // 원래 공개 시각
const E7 = P0 + 7 * DAY; // 원래 만료(기간 7)
const iso = (ms) => (ms == null ? null : new RealDate(ms).toISOString());
function base(over = {}) {
  F.reset(); LOGS.length = 0; F.hooks.afterGet = null;
  NOW = RealDate.UTC(2026, 10, 27, 3, 0);
  F.put('users/own1', {role: 'BUSINESS_ADMIN', accountStatus: 'active'});
  F.put('businesses/b1', {name: 'b', ownerId: 'own1', adminIds: ['own1'], isApproved: true, city: '서울'});
  F.put('tos/t1', Object.assign({businessId: 'b1', creatorUID: 'own1', type: 'contract', status: 'ACTIVE', isPublished: true, publishMode: 'immediate',
    publishAt: new Ts(P0), postingDurationDays: 7, postingExpiryDate: new Ts(E7), createdAt: new Ts(P0 - DAY),
    title: '장기 공고', description: 'a', editRevision: 1, totalConfirmed: 0, totalPending: 0,
    workDetails: [{workType: '포장', startTime: '09:00', endTime: '18:00', requiredCount: 2, wage: 12000, wageType: 'hourly'}]}, over));
}
const call = (updates, rev = 1) => X.callableUpdateTO({auth: {uid: 'own1', token: {}}, data: {toId: 't1', updates, expectedEditRevision: rev}});
async function rejects(p) { try { await p; return null; } catch (e) { return e; } }
const exp = () => { const v = F.get('tos/t1').postingExpiryDate; return v && v.toMillis ? v.toMillis() : null; };
const pub = () => { const v = F.get('tos/t1').publishAt; return v && v.toMillis ? v.toMillis() : null; };
// 구앱 공개 중 일반 편집 payload(edit_to_screen:449/455): publishAt null · publishDaysBefore/Time null · 기간 그대로
const oldAppEdit = (o = {}) => Object.assign({title: '장기 공고', description: 'b', publishAt: null, publishDaysBefore: null, publishTime: null, postingDurationDays: 7}, o);

test('P1 공개 중 기간7 · 설명만(구앱 publishAt:null) → 만료 E 유지 · 공개 기록 보존', async () => {
  base();
  await call(oldAppEdit());
  if (OLD) {
    assert.strictEqual(iso(exp()), iso(NOW + 7 * DAY), '재현: 지금 + 7일로 밀림');
    assert.strictEqual(pub(), null, '재현: 공개 기록 삭제');
    return;
  }
  assert.strictEqual(iso(exp()), iso(E7));
  assert.strictEqual(iso(pub()), iso(P0));
  assert.strictEqual(F.get('tos/t1').description, 'b', '편집 자체는 저장');
  assert.strictEqual(F.get('tos/t1').editRevision, 2);
});

test('P2 기간 명시 변경 7→10 → 원래 기준 + 10일', async (t) => {
  if (OLD) { t.skip(); return; }
  base();
  await call(oldAppEdit({postingDurationDays: 10}));
  assert.strictEqual(iso(exp()), iso(P0 + 10 * DAY));
  assert.strictEqual(iso(pub()), iso(P0));
});

test('P3 새 앱 payload(publishAt 키 없음) 설명만 → E 유지', async () => {
  base();
  await call({description: 'c', postingDurationDays: 7});
  assert.strictEqual(iso(exp()), iso(E7));
  assert.strictEqual(iso(pub()), iso(P0));
});

test('P4 반복 편집 5회(매일) → 만료 E 그대로(무제한 연장 0)', async () => {
  base();
  for (let i = 0; i < 5; i++) {
    NOW += DAY;
    await call(oldAppEdit({description: 'd' + i}), 1 + i);
  }
  if (OLD) { assert.strictEqual(iso(exp()), iso(NOW + 7 * DAY), '재현: 마지막 편집 + 7일'); return; }
  assert.strictEqual(iso(exp()), iso(E7));
});

test('P5 공개 중인데 앱이 publishAt 에 미래 시각을 보냄 → 무시(연장 0 · 기록 보존)', async (t) => {
  if (OLD) { t.skip(); return; }
  base();
  await call(oldAppEdit({publishAt: RealDate.UTC(2026, 11, 30)}));
  assert.strictEqual(iso(exp()), iso(E7));
  assert.strictEqual(iso(pub()), iso(P0));
});

test('P6 공개 전 예약 공고 — publishAt null(예약→즉시) → 지금 + 기간(기존 동작 유지)', async () => {
  base({isPublished: false, status: 'SCHEDULED', publishMode: 'scheduled', publishAt: new Ts(NOW + 3 * DAY), postingExpiryDate: new Ts(NOW + 10 * DAY)});
  await call(oldAppEdit({publishMode: 'immediate'}));
  assert.strictEqual(iso(exp()), iso(NOW + 7 * DAY));
  assert.strictEqual(pub(), null, '공개 전 문서의 publishAt 삭제는 기존 동작');
});

test('P7 공개 전 예약 공고 — 예약 시각 변경 → 새 예약 + 기간(기존 동작 유지)', async () => {
  const NEWP = RealDate.UTC(2026, 11, 5, 0, 0);
  base({isPublished: false, status: 'SCHEDULED', publishMode: 'scheduled', publishAt: new Ts(NOW + 3 * DAY), postingExpiryDate: new Ts(NOW + 10 * DAY)});
  await call(oldAppEdit({publishAt: NEWP, publishMode: 'scheduled'}));
  assert.strictEqual(iso(exp()), iso(NEWP + 7 * DAY));
  assert.strictEqual(iso(pub()), iso(NEWP));
});

test('P8 fresh — 바깥 읽기 뒤 다른 writer 가 만료를 바꾸면 거래가 읽은 값 기준', async (t) => {
  if (OLD) { t.skip(); return; }
  base();
  const E2 = E7 + 2 * DAY;
  let changed = false;
  F.hooks.afterGet = (p, txId) => {
    if (!changed && p === 'tos/t1' && !txId) { changed = true; F.put('tos/t1', Object.assign(F.get('tos/t1'), {postingExpiryDate: new Ts(E2)})); }
  };
  await call(oldAppEdit());
  F.hooks.afterGet = null;
  assert.ok(changed);
  assert.strictEqual(iso(exp()), iso(E2), 'stale toData(E7) 가 아니라 fresh(E2)');
});

test('P9 동시 편집 — 다른 관리자가 먼저 저장(revision 2) → 거절 · 만료·기록 무변경', async () => {
  base({editRevision: 2});
  const e = await rejects(call(oldAppEdit(), 1));
  assert.ok(e && e.code === 'failed-precondition', e && e.message);
  assert.strictEqual(iso(exp()), iso(E7));
  assert.strictEqual(iso(pub()), iso(P0));
});

test('P10 명시 재개(수동 마감 → 재개) — 지금 + 기간(기존 재개 정책 · 이 수리에서 안 바꿈)', async () => {
  base({status: 'CLOSED', isManualClosed: true, isPublished: false, closedAt: new Ts(NOW - DAY)});
  F.put('users/sa1', {role: 'SUPER_ADMIN', accountStatus: 'active'}); // 재개 readiness(사업자등록증 등)는 SA 면제 — 만료 계산만 본다
  await X.callableUpdateTO({auth: {uid: 'sa1', token: {}}, data: {toId: 't1', updates: oldAppEdit({isManualClosed: false}), expectedEditRevision: 1}});
  assert.strictEqual(F.get('tos/t1').isManualClosed, false);
  assert.strictEqual(iso(exp()), iso(NOW + 7 * DAY));
});

test('P11 명시 비공개 전환(isPublished:false · DRAFT) — 이 수리는 간섭하지 않는다(PUB-01 몫 · 기존 동작)', async () => {
  base();
  await call(oldAppEdit({isPublished: false, publishMode: 'draft', status: 'DRAFT'}));
  const d = F.get('tos/t1');
  assert.strictEqual(d.isPublished, false);
  assert.strictEqual(pub(), null, '기존 동작: publishAt 삭제');
});
