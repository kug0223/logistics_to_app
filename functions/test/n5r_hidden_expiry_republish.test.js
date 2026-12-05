'use strict';
/**
 * [N5R · 판정303r A2 + E1] 숨김 상태 추가 저장의 만료 연장 0 · 만료된 공개 이력 공고 재공개 즉시 거절.
 *   A2 반례(Codex n5_expiry_repro): 숨김 → 숨김 중 설명 재저장(publishAt:null) → E 연장 → 재공개도 연장된 E.
 *   E1 반례: 보존 E 가 지났는데 재공개 성공(ACTIVE · 알림 작업 접수).
 *   N5R_EXPECT_OLD=1 이면 직전 후보(3c0e79f2)의 결함을 재현하는 쪽으로 기대를 뒤집는다(새 셀 skip).
 */
const {test} = require('node:test');
const assert = require('assert');
const {createFakeFirestore} = require('./consent_r4d_fakestore');
const {loadIndexClosure} = require('./auth_kakao_index_harness');

const RealDate = Date;
let NOW = RealDate.UTC(2026, 10, 21, 3, 0);
class FakeDate extends RealDate {
  constructor(...a) { if (a.length === 0) super(NOW); else super(...a); }
  static now() { return NOW; }
  static [Symbol.hasInstance](v) { return v instanceof RealDate; } // [시험 도구] local 모듈의 instanceof Date
}
class HttpsError extends Error { constructor(c, m, d) { super(m); this.code = c; this.details = d; } }
const Q = {}; for (const k of ['log', 'info', 'warn', 'error', 'debug']) Q[k] = () => {};
const F = createFakeFirestore({now: () => NOW});
const OLD = process.env.N5R_EXPECT_OLD === '1';
const {exports: X} = loadIndexClosure(['callableUpdateTO', 'callablePublishTO', 'processScheduledPublish'], F,
  {HttpsError, console: Q, Date: FakeDate});
// [시험 도구 shim · n6/n5s 와 같음] 가짜 FieldValue 는 객체라 원문 'v instanceof admin.firestore.FieldValue' 가 TypeError 다.
{
  const fvFn = function FieldValue() {};
  for (const k of Object.keys(F.FieldValue)) fvFn[k] = F.FieldValue[k];
  Object.defineProperty(fvFn, Symbol.hasInstance, {value: (v) => F.isFV(v)});
  F.FV.prototype.isEqual = function(o) { return F.isFV(o) && o.kind === this.kind && JSON.stringify(this.args) === JSON.stringify(o.args); };
  F.admin.firestore.FieldValue = fvFn;
}
const Ts = F.Ts;
const DAY = 86400000;
const P0 = RealDate.UTC(2026, 10, 20, 0, 0);
const E7 = P0 + 7 * DAY; // 11-27 00:00Z
const iso = (ms) => (ms == null ? null : new RealDate(ms).toISOString());
function base(over = {}) {
  F.reset(); NOW = RealDate.UTC(2026, 10, 21, 3, 0);
  F.put('users/own1', {role: 'BUSINESS_ADMIN', accountStatus: 'active'});
  F.put('users/sa1', {role: 'SUPER_ADMIN', accountStatus: 'active'});
  F.put('businesses/b1', {name: 'b', ownerId: 'own1', adminIds: ['own1'], isApproved: true, city: '서울'});
  F.put('tos/t1', Object.assign({businessId: 'b1', creatorUID: 'own1', type: 'contract', status: 'ACTIVE', isPublished: true, publishMode: 'immediate',
    publishAt: new Ts(P0), postingDurationDays: 7, postingExpiryDate: new Ts(E7), createdAt: new Ts(P0 - DAY), postingCapacityScopeKey: 'ADMIN:own1',
    title: '장기', description: 'a', editRevision: 1, totalConfirmed: 0, totalPending: 0,
    workDetails: [{workType: '포장', startTime: '09:00', endTime: '18:00', requiredCount: 2, wage: 12000, wageType: 'hourly'}]}, over));
}
const rev = () => F.get('tos/t1').editRevision ?? 0;
const upd = (updates) => X.callableUpdateTO({auth: {uid: 'own1', token: {}}, data: {toId: 't1', updates, expectedEditRevision: rev()}});
const pub = () => X.callablePublishTO({auth: {uid: 'sa1', token: {}}, data: {toId: 't1'}});
const exp = () => { const v = F.get('tos/t1').postingExpiryDate; return v && v.toMillis ? v.toMillis() : null; };
const draftSave = (o = {}) => Object.assign({title: '장기', description: 'd' + Math.random(), publishMode: 'draft', isPublished: false, status: 'DRAFT',
  publishAt: null, publishDaysBefore: null, publishTime: null, postingDurationDays: 7}, o);
async function rejects(p) { try { await p; return null; } catch (e) { return e; } }

test('H1 [반례 A2] 숨김 → 숨김 중 설명 저장 3회(매일) → 재공개 — E 그대로', async () => {
  base();
  await upd(draftSave()); // 숨김(E 유지)
  for (let i = 0; i < 3; i++) { NOW += DAY; await upd(draftSave()); }
  if (OLD) { assert.strictEqual(iso(exp()), iso(NOW + 7 * DAY), '재현: 숨김 중 재저장이 지금 + 7일로 민다'); return; }
  assert.strictEqual(iso(exp()), iso(E7));
  await pub();
  assert.deepStrictEqual([F.get('tos/t1').isPublished, iso(exp())], [true, iso(E7)]);
});

test('H2 숨김 중 예약 공개 시각 저장(publishAt 미래 · SCHEDULED) — E 그대로(예약 시각으로 기준 이동 0)', async () => {
  base();
  await upd(draftSave());
  NOW += DAY;
  const at = NOW + 2 * DAY;
  await upd(draftSave({publishMode: 'scheduled', status: 'SCHEDULED', publishAt: at}));
  if (OLD) { assert.strictEqual(iso(exp()), iso(at + 7 * DAY), '재현: 예약 시각 + 7일'); return; }
  assert.strictEqual(iso(exp()), iso(E7));
});

test('H3 숨김 중 명시 기간 변경 7→10 — 원래 공개 기준 + 10일', async (t) => {
  if (OLD) { t.skip(); return; }
  base();
  await upd(draftSave());
  NOW += DAY;
  await upd(draftSave({postingDurationDays: 10}));
  assert.strictEqual(iso(exp()), iso(P0 + 10 * DAY));
});

test('H4 최초 공개 전 초안 — publishAt null 저장은 지금 기준 · 예약 저장은 예약 기준(기존 계약 유지)', async () => {
  base({isPublished: false, status: 'DRAFT', publishMode: 'draft', publishAt: null, postingExpiryDate: null});
  await upd(draftSave());
  assert.strictEqual(iso(exp()), iso(NOW + 7 * DAY));
  const at = NOW + 3 * DAY;
  await upd(draftSave({publishMode: 'scheduled', status: 'SCHEDULED', publishAt: at}));
  assert.strictEqual(iso(exp()), iso(at + 7 * DAY));
});

test('E1 [반례] 숨김 공고의 보존 E 경계 — E-1ms 재공개 성공 · E·E+1ms 즉시 거절(상태·한도·알림 작업 쓰기 0)', async () => {
  for (const [dt, ok] of [[-1, true], [0, false], [1, false]]) {
    base();
    await upd(draftSave());
    NOW = E7 + dt;
    const before = JSON.stringify(F.get('tos/t1'));
    const e = await rejects(pub());
    const d = F.get('tos/t1');
    if (OLD) { if (!ok) assert.ok(!e && d.isPublished === true, `재현(dt=${dt}): 만료 뒤 재공개 성공`); continue; }
    if (ok) {
      assert.strictEqual(e, null, String(e && e.message));
      assert.deepStrictEqual([d.isPublished, d.status, iso(exp())], [true, 'ACTIVE', iso(E7)]);
      continue;
    }
    assert.ok(e && e.code === 'failed-precondition' && e.details && e.details.code === 'POSTING_PERIOD_ENDED', `dt=${dt} ${e && e.message}`);
    assert.strictEqual(JSON.stringify(F.get('tos/t1')), before, '공고 문서 쓰기 0');
    assert.strictEqual(F.has('notification_jobs/toMatch__t1'), false, '알림 작업 0');
  }
});

test('E2 최초 공개(이력 없음) — 초안에 지난 만료가 남아 있어도 지금 + 기간(기존 계약)', async () => {
  base({isPublished: false, status: 'DRAFT', publishMode: 'draft', publishAt: null, postingExpiryDate: new Ts(P0)});
  NOW = E7 + DAY;
  await pub();
  assert.deepStrictEqual([F.get('tos/t1').isPublished, iso(exp())], [true, iso(NOW + 7 * DAY)]);
});

test('E3 예약 공개 스케줄러 — 숨김 뒤 예약된 공고의 보존 E 가 지났으면 공개하지 않고 사유 기록', async (t) => {
  if (OLD) { t.skip('직전 후보는 예약 공개 경로에 이 판정이 없다'); return; }
  base();
  await upd(draftSave());
  await upd(draftSave({publishMode: 'scheduled', status: 'SCHEDULED', publishAt: NOW + DAY}));
  NOW = E7 + DAY;
  await X.processScheduledPublish(new Ts(NOW));
  const d = F.get('tos/t1');
  assert.deepStrictEqual([d.isPublished, d.status, d.publishBlockedReason], [false, 'SCHEDULED', 'POSTING_PERIOD_ENDED']);
});
