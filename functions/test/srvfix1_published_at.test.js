'use strict';
/**
 * [SRVFIX1 · defect1 §5b] 공고 공개 시각 publishedAt — 즉시 공개(callablePublishTO) · 재공개 · 예약 공개(processScheduledPublish).
 *   예전(55baf6be): 즉시 공개는 publishedAt 을 적지 않았다(앱 'N분 전' 이 createdAt 으로 떨어짐). 스케줄러는 이미 적었다.
 *   결정: 매 공개 시점으로 갱신(숨김 → 재공개면 다시 공개된 시각). 게시 만료(D296-PUB-01)는 무관 — 그대로 유지.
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
  static [Symbol.hasInstance](v) { return v instanceof RealDate; }
}
class HttpsError extends Error { constructor(c, m, d) { super(m); this.code = c; this.details = d; } }
const LOGS = [];
const Q = {}; for (const k of ['log', 'info', 'warn', 'error', 'debug']) Q[k] = (...a) => LOGS.push(a.map(String).join(' '));
const F = createFakeFirestore({now: () => NOW});
const {exports: X} = loadIndexClosure(['callableUpdateTO', 'callablePublishTO', 'processScheduledPublish'], F,
  {HttpsError, console: Q, Date: FakeDate});
// [시험 도구 shim · n5r/n6/n5s 와 같음] 가짜 FieldValue 를 instanceof 가능하게.
{
  const fvFn = function FieldValue() {};
  for (const k of Object.keys(F.FieldValue)) fvFn[k] = F.FieldValue[k];
  Object.defineProperty(fvFn, Symbol.hasInstance, {value: (v) => F.isFV(v)});
  F.FV.prototype.isEqual = function(o) { return F.isFV(o) && o.kind === this.kind && JSON.stringify(this.args) === JSON.stringify(o.args); };
  F.admin.firestore.FieldValue = fvFn;
}
// 예약 공개 readiness — 사업자등록증 Storage 객체 존재(가짜 버킷 · 경로 접두 검사는 원문 그대로)
F.admin.storage = () => ({bucket: () => ({file: (p) => ({exists: async () => [String(p).startsWith('businesses/b1/license/')]})})});
const Ts = F.Ts;
const DAY = 86400000;
const P0 = RealDate.UTC(2026, 10, 20, 0, 0);
const iso = (ms) => (ms == null ? null : new RealDate(ms).toISOString());
const ms = (v) => (v && typeof v.toMillis === 'function' ? v.toMillis() : null);
const POL = {earlyWindow: 30, earlyArrivalUnit: 30, lateGrace: 5, lateUnit: 30, lateWindow: 30, overtimeUnit: 10, earlyLeaveUnit: 30};
function base(over = {}) {
  F.reset(); LOGS.length = 0; NOW = RealDate.UTC(2026, 10, 21, 3, 0);
  F.put('users/own1', {role: 'BUSINESS_ADMIN', accountStatus: 'active', sealBase64: 'U0VBTA=='});
  F.put('users/sa1', {role: 'SUPER_ADMIN', accountStatus: 'active'});
  F.put('businesses/b1', {name: 'b', ownerId: 'own1', adminIds: ['own1'], isApproved: true, city: '서울',
    businessLicenseImageUrl: 'https://firebasestorage.googleapis.com/v0/b/x/o/' + encodeURIComponent('businesses/b1/license/a.jpg') + '?alt=media',
    attendanceRules: Object.assign({policySource: 'ALFIT_DEFAULT'}, POL),
    attendancePolicyConfirmation: Object.assign({confirmedAt: new Ts(RealDate.UTC(2026, 9, 1)), confirmedBy: 'own1', actorRole: 'business_admin'}, POL)});
  F.put('businesses/b1/contract_templates/k1', {templateType: 'daily'});
  F.put('tos/t1', Object.assign({businessId: 'b1', creatorUID: 'own1', type: 'contract', status: 'DRAFT', isPublished: false, publishMode: 'draft',
    postingDurationDays: 7, createdAt: new Ts(P0 - DAY), title: '장기', description: 'a', editRevision: 1, totalConfirmed: 0, totalPending: 0,
    workDetails: [{workType: '포장', startTime: '09:00', endTime: '18:00', requiredCount: 2, wage: 12000, wageType: 'hourly'}]}, over));
}
const rev = () => F.get('tos/t1').editRevision ?? 0;
const upd = (updates) => X.callableUpdateTO({auth: {uid: 'own1', token: {}}, data: {toId: 't1', updates, expectedEditRevision: rev()}});
const pub = (uid = 'sa1') => X.callablePublishTO({auth: {uid, token: {}}, data: {toId: 't1'}});
const doc = () => F.get('tos/t1');
const draftSave = (o = {}) => Object.assign({title: '장기', description: 'd' + Math.random(), publishMode: 'draft', isPublished: false, status: 'DRAFT',
  publishAt: null, publishDaysBefore: null, publishTime: null, postingDurationDays: 7}, o);
async function rejects(p) { try { await p; return null; } catch (e) { return e; } }

test('P1 [결함] 즉시 공개(초안 → 공개) — publishedAt = 공개 시각 · 게시 만료 = 공개 + 기간', async () => {
  base();
  const r = await pub();
  assert.deepStrictEqual(r, {success: true});
  const d = doc();
  assert.deepStrictEqual([d.isPublished, d.status, iso(ms(d.publishedAt))], [true, 'ACTIVE', iso(NOW)]);
  assert.strictEqual(iso(ms(d.postingExpiryDate)), iso(NOW + 7 * DAY));
});

test('P1b 사업장 관리자 호출(준비 완료 사업장 · 준비 판정 통과 경로)도 같은 기록', async () => {
  base();
  const e = await rejects(pub('own1'));
  assert.strictEqual(e, null, String(e && e.message));
  assert.strictEqual(iso(ms(doc().publishedAt)), iso(NOW));
});

test('P2 [결함] 숨김 → 재공개 — publishedAt 은 다시 공개된 시각 · 게시 만료는 첫 공개 기준 유지(D296-PUB-01)', async () => {
  base();
  await pub();
  const T0 = NOW; const E = ms(doc().postingExpiryDate);
  NOW += DAY; await upd(draftSave()); // 숨김
  assert.strictEqual(doc().isPublished, false);
  assert.strictEqual(iso(ms(doc().publishedAt)), iso(T0), '숨김은 공개 시각을 지우지 않는다');
  NOW += DAY;
  await pub();
  const d = doc();
  assert.deepStrictEqual([d.isPublished, iso(ms(d.publishedAt)), iso(ms(d.postingExpiryDate))], [true, iso(NOW), iso(E)]);
});

test('P3 이미 공개된 공고 다시 공개(멱등) — 쓰기 0 · publishedAt 그대로', async () => {
  base();
  await pub();
  const T0 = NOW;
  NOW += 3600000;
  const r = await pub();
  assert.deepStrictEqual(r, {success: true, alreadyPublished: true});
  assert.strictEqual(iso(ms(doc().publishedAt)), iso(T0));
});

test('P4 거절된 재공개(게시 기간 끝남) — publishedAt 무변경', async () => {
  base();
  await pub();
  const T0 = NOW; const E = ms(doc().postingExpiryDate);
  await upd(draftSave());
  NOW = E + 1;
  const e = await rejects(pub());
  assert.ok(e && e.details && e.details.code === 'POSTING_PERIOD_ENDED', String(e && e.message));
  assert.strictEqual(iso(ms(doc().publishedAt)), iso(T0));
});

test('S1 예약 공개 스케줄러 — 예약 시각이 지나 공개되면 publishedAt = 스케줄러 시각(기존 기록 유지 확인)', async () => {
  base(); // base 가 NOW 를 되돌린 뒤 예약 시각을 정한다(앞 시험의 NOW 이동과 무관)
  F.put('tos/t1', Object.assign(doc(), {status: 'SCHEDULED', publishMode: 'scheduled', publishAt: new Ts(NOW - 60000),
    postingExpiryDate: new Ts(NOW - 60000 + 7 * DAY)}));
  await X.processScheduledPublish(new Ts(NOW));
  const d = doc();
  assert.strictEqual(d.publishBlockedReason, undefined, '준비 판정 통과(시험 사업장)');
  assert.deepStrictEqual([d.isPublished, d.status, iso(ms(d.publishedAt))], [true, 'ACTIVE', iso(NOW)]);
});

test('S2 숨김 → 예약 재공개 → 스케줄러 — publishedAt 은 예약 재공개 시각으로 갱신 · 게시 만료 유지', async () => {
  base();
  await pub();
  const E = ms(doc().postingExpiryDate);
  NOW += DAY; await upd(draftSave());
  await upd(draftSave({publishMode: 'scheduled', status: 'SCHEDULED', publishAt: NOW + DAY}));
  NOW += DAY + 60000;
  await X.processScheduledPublish(new Ts(NOW));
  const d = doc();
  assert.deepStrictEqual([d.isPublished, iso(ms(d.publishedAt)), iso(ms(d.postingExpiryDate))], [true, iso(NOW), iso(E)]);
});

// ── [SRVFIX1] 나머지 공개 전환 경로 — 생성 즉시 공개 · 마감 공고 재개(비공개 → 공개) · 클라 값 무시 ──
const {exports: XC} = loadIndexClosure(['callableCreateTO'], F, {HttpsError, console: Q, Date: FakeDate});
const createTO = (toData) => XC.callableCreateTO({auth: {uid: 'sa1', token: {}}, data: {toData}});
const CONTRACT = (o = {}) => Object.assign({businessId: 'b1', creatorUID: 'sa1', type: 'contract', title: '장기', description: 'a',
  postingDurationDays: 7, publishedAt: new Ts(P0 - 30 * DAY), // 클라가 보낸 위조 공개 시각
  workDetails: [{workType: '포장', startTime: '09:00', endTime: '18:00', requiredCount: 2, wage: 12000, wageType: 'hourly',
    payScheduleType: 'monthly', payScheduleDay: 10}]}, o);

test('C1 생성 즉시 공개(immediate) — publishedAt = 서버 시각(클라 값 무시)', async () => {
  base();
  const r = await createTO(CONTRACT({publishMode: 'immediate'}));
  const d = F.get(`tos/${r.toId}`);
  assert.deepStrictEqual([d.isPublished, d.status, iso(ms(d.publishedAt))], [true, 'ACTIVE', iso(NOW)]);
});

test('C2 초안 생성 — 클라가 보낸 publishedAt 은 저장되지 않는다 · 뒤의 공개가 적는다', async () => {
  base();
  const r = await createTO(CONTRACT({publishMode: 'draft'}));
  const d = F.get(`tos/${r.toId}`);
  assert.deepStrictEqual([d.isPublished, d.publishedAt], [false, undefined]);
});

const reopenEdit = (o = {}) => Object.assign({title: '장기', description: 'b', publishAt: null, publishDaysBefore: null, publishTime: null,
  postingDurationDays: 7, isManualClosed: false}, o);
test('R1 수동 마감(비공개) 공고 재개 → 공개 — publishedAt = 재개 시각', async () => {
  base();
  await pub();
  const T0 = NOW;
  F.put('tos/t1', Object.assign(doc(), {status: 'CLOSED', isManualClosed: true, isPublished: false, closedAt: new Ts(NOW), closedBy: 'own1'}));
  NOW += DAY;
  await X.callableUpdateTO({auth: {uid: 'sa1', token: {}}, data: {toId: 't1', updates: reopenEdit(), expectedEditRevision: rev()}});
  const d = doc();
  assert.deepStrictEqual([d.isManualClosed, d.isPublished, d.status], [false, true, 'ACTIVE']);
  assert.notStrictEqual(iso(ms(d.publishedAt)), iso(T0));
  assert.strictEqual(iso(ms(d.publishedAt)), iso(NOW));
});

test('R2 공개 중인 채 마감 표시만 된 옛 문서의 재개 — 공개 전환이 아니므로 publishedAt 그대로', async () => {
  base();
  await pub();
  const T0 = NOW;
  F.put('tos/t1', Object.assign(doc(), {status: 'CLOSED', isManualClosed: true, isPublished: true, closedAt: new Ts(NOW), closedBy: 'own1'}));
  NOW += DAY;
  await X.callableUpdateTO({auth: {uid: 'sa1', token: {}}, data: {toId: 't1', updates: reopenEdit(), expectedEditRevision: rev()}});
  const d = doc();
  assert.deepStrictEqual([d.isManualClosed, d.isPublished], [false, true]);
  assert.strictEqual(iso(ms(d.publishedAt)), iso(T0));
});
