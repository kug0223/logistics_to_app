'use strict';
/**
 * [B6 · 개념 지도 판정 §2 · 2026-12-07] 계약해지 자동 승인 경계 terminationAutoApproveAt = ceilKSTMidnight(r + 72h).
 *
 *   실행: cd functions && npm run build && node test/b6_termination_auto_approve_at.test.js
 *
 *   B6-01 ceil 예: 12/7 10:00 KST → 12/11 00:00 · 12/7 00:00 정각 → 12/10 00:00 · 정각+1ns → 12/11 · 23:59:59.999 → 12/11
 *         (하루 앞당기지 않는다 · 나노초 정밀도 보존)
 *   B6-02 fresh 재검증(terminationAutoApproveCheck) — 같은 요청(주기·접수시각)·기한·저장값 일치일 때만 ok.
 *         취소→새 요청(주기/접수시각 변경)·NOT_DUE·저장값 불일치·접수시각 불명 = skip · 필드 없는 옛 요청 = 같은 r 로 계산.
 *   B6-03 원문 폐포 — 요청 거래가 접수시각 r 과 경계를 같은 r 로 함께 저장 · 거절/취소가 null · 재요청이 새 r 로 다시 묶음.
 *   B6-04 구조 — 승인·자동 승인·재지원·연장 새 문서 writer 도 초기화 · 스케줄러 후보 쿼리는 그대로 · fresh 거래가 검사를 부른다.
 */
const {test} = require('node:test');
const assert = require('assert');
const fs = require('fs');
const path = require('path');
const T = require('../lib/termination_agg');
const {createFakeFirestore} = require('./consent_r4d_fakestore');
const {loadIndexClosure} = require('./auth_kakao_index_harness');

const KST_S = 9 * 3600;
const kstS = (y, mo, d, h = 0, mi = 0, s = 0) => Date.UTC(y, mo - 1, d, h, mi, s) / 1000 - KST_S;
const ts = (seconds, nanoseconds = 0) => ({seconds, nanoseconds});

test('B6-01 ceilKSTMidnight(r + 72h) 예', () => {
  assert.strictEqual(T.terminationAutoApproveAtSeconds(ts(kstS(2026, 12, 7, 10))), kstS(2026, 12, 11), '12/7 10:00 → 12/11 00:00');
  assert.strictEqual(T.terminationAutoApproveAtSeconds(ts(kstS(2026, 12, 7))), kstS(2026, 12, 10), '12/7 00:00 정각 → 12/10 00:00');
  assert.strictEqual(T.terminationAutoApproveAtSeconds(ts(kstS(2026, 12, 7), 1)), kstS(2026, 12, 11), '정각+1ns → 다음 자정');
  assert.strictEqual(T.terminationAutoApproveAtSeconds(ts(kstS(2026, 12, 7, 23, 59, 59), 999000000)), kstS(2026, 12, 11));
  assert.strictEqual(T.terminationAutoApproveAtSeconds(ts(kstS(2026, 12, 31, 15))), kstS(2027, 1, 4), '연 넘김');
  assert.deepStrictEqual(T.SRV_TERMINATION_DERIVED_RESET, {terminationAutoApproveAt: null});
});

test('B6-02 fresh 재검증 — 같은 요청·기한·저장값', () => {
  const isTs = (v) => !!v && typeof v === 'object' && Number.isInteger(v.seconds) && Number.isInteger(v.nanoseconds);
  const r = ts(kstS(2026, 12, 7, 10));
  const auto = ts(kstS(2026, 12, 11));
  const cand = {terminationStatus: 'PENDING', terminationDecisionCycle: 2, terminationRequestedAt: r, terminationAutoApproveAt: auto};
  const T11 = kstS(2026, 12, 11); const T10 = kstS(2026, 12, 10);
  assert.deepStrictEqual(T.terminationAutoApproveCheck(cand, {...cand}, T11, isTs), {ok: true, autoAtSeconds: T11});
  assert.strictEqual(T.terminationAutoApproveCheck(cand, {...cand}, T10, isTs).reason, 'NOT_DUE', '하루 앞당기지 않는다');
  assert.strictEqual(T.terminationAutoApproveCheck(cand, {...cand, terminationStatus: 'REJECTED'}, T11, isTs).reason, 'NOT_PENDING');
  // 취소 → 새 요청 B(주기 +1 · 새 r) — A 후보로 B 를 승인하지 않는다
  const B = {...cand, terminationDecisionCycle: 3, terminationRequestedAt: ts(kstS(2026, 12, 10, 9)), terminationAutoApproveAt: ts(kstS(2026, 12, 14))};
  assert.strictEqual(T.terminationAutoApproveCheck(cand, B, T11, isTs).reason, 'CYCLE_CHANGED');
  assert.strictEqual(T.terminationAutoApproveCheck(cand, {...B, terminationDecisionCycle: 2}, T11, isTs).reason, 'REQUEST_CHANGED');
  assert.strictEqual(T.terminationAutoApproveCheck(cand, {...cand, terminationRequestedAt: ts(r.seconds, 5)}, T11, isTs).reason,
    'REQUEST_CHANGED', '나노초까지 같은 접수시각');
  assert.strictEqual(T.terminationAutoApproveCheck(cand, {...cand, terminationAutoApproveAt: ts(kstS(2026, 12, 10))}, T11, isTs).reason,
    'AUTO_AT_MISMATCH');
  assert.strictEqual(T.terminationAutoApproveCheck(cand, {...cand, terminationAutoApproveAt: 'x'}, T11, isTs).reason, 'AUTO_AT_MISMATCH');
  assert.strictEqual(T.terminationAutoApproveCheck({...cand, terminationRequestedAt: null}, cand, T11, isTs).reason, 'REQUESTED_AT_UNKNOWN');
  assert.strictEqual(T.terminationAutoApproveCheck(cand, {...cand, terminationDecisionCycle: 1.5}, T11, isTs).reason, 'CYCLE_CHANGED');
  // 필드 없는 옛 요청(주기 필드도 없음 = 0) — 같은 r 로 서버 공용식을 계산
  const legacy = {terminationStatus: 'PENDING', terminationRequestedAt: r};
  assert.deepStrictEqual(T.terminationAutoApproveCheck(legacy, {...legacy}, T11, isTs), {ok: true, autoAtSeconds: T11});
  assert.strictEqual(T.terminationAutoApproveCheck(legacy, {...legacy}, T10, isTs).reason, 'NOT_DUE');
});

// ── B6-03 원문 폐포 ─────────────────────────────────────────────────────────
const RealDate = Date;
const NOW = Date.UTC(2026, 11, 7, 1, 0); // 12/7 10:00 KST
class FakeDate extends RealDate {
  constructor(...a) { if (a.length === 0) super(NOW); else super(...a); }
  static now() { return NOW; }
  static [Symbol.hasInstance](x) { return x instanceof RealDate; }
}
class HttpsError extends Error {
  constructor(code, message, details) { super(message); this.code = code; this.details = details; }
}
const QCON = {};
for (const k of ['log', 'info', 'warn', 'error', 'debug']) QCON[k] = () => {};
let clock = NOW;
const F = createFakeFirestore({now: () => clock});
const {exports: X} = loadIndexClosure(
  ['callableRequestTermination', 'callableCancelTermination', 'callableRejectTermination'], F,
  {HttpsError, console: QCON, Date: FakeDate});
const call = (fn, data, uid) => fn({data, auth: {uid, token: {}}});
const ms = (v) => (v == null ? v : v.toMillis());

function seed() {
  F.reset(); clock = NOW;
  F.put('users/own1', {role: 'BUSINESS_ADMIN', accountStatus: 'active', name: '사장'});
  F.put('users/w1', {role: 'USER', accountStatus: 'active', name: '근로자'});
  F.put('businesses/b1', {name: '평택', ownerId: 'own1', adminIds: ['own1']});
  F.put('applications/a1', {uid: 'w1', businessId: 'b1', businessName: '평택', status: 'CONFIRMED',
    type: 'long_term', workEndDate: new F.Ts(NOW + 20 * 86400000)});
}

test('B6-03 요청·거절·재요청·취소 — 같은 r 로 경계 저장 · 결정되면 null', async () => {
  seed();
  await call(X.callableRequestTermination, {applicationId: 'a1', reason: '사유'}, 'own1');
  let a = F.get('applications/a1');
  assert.strictEqual(a.terminationStatus, 'PENDING');
  assert.strictEqual(ms(a.terminationRequestedAt), NOW, '접수시각 = 이 attempt 의 서버 r');
  assert.strictEqual(ms(a.terminationAutoApproveAt), kstS(2026, 12, 11) * 1000, '12/7 10:00 → 12/11 00:00');
  assert.strictEqual(ms(a.terminationEffectiveDate), NOW + 20 * 86400000, '종료효력일은 별개(덮어쓰기 0)');

  await call(X.callableRejectTermination, {applicationId: 'a1', rejectReason: '안 됨'}, 'w1');
  a = F.get('applications/a1');
  assert.strictEqual(a.terminationStatus, 'REJECTED');
  assert.strictEqual(a.terminationAutoApproveAt, null);

  clock = Date.UTC(2026, 11, 8, 15, 0); // 12/9 00:00 KST 정각 재요청
  await call(X.callableRequestTermination, {applicationId: 'a1'}, 'own1');
  a = F.get('applications/a1');
  assert.strictEqual(ms(a.terminationRequestedAt), clock);
  assert.strictEqual(ms(a.terminationAutoApproveAt), kstS(2026, 12, 12) * 1000, '정각 요청 = r+72h 그대로');

  await call(X.callableCancelTermination, {applicationId: 'a1'}, 'own1');
  a = F.get('applications/a1');
  assert.strictEqual(a.terminationStatus, null);
  assert.strictEqual(a.terminationRequestedAt, null);
  assert.strictEqual(a.terminationAutoApproveAt, null);
});

test('B6-04 구조 — 모든 종료 writer 초기화 · 후보 쿼리 유지 · fresh 검사', () => {
  const src = (p) => fs.readFileSync(path.join(__dirname, '..', 'src', p), 'utf8');
  const term = src('contract/termination.ts');
  const body = (s, start, endMark) => { const i = s.indexOf(start); assert.ok(i >= 0, start); return s.slice(i, s.indexOf(endMark, i)); };
  const appr = body(term, 'const taUpd = {', '};');
  assert.ok(appr.includes('...SRV_TERMINATION_DERIVED_RESET'), '승인');
  assert.ok(body(term, 'const tjUpd = {', '};').includes('...SRV_TERMINATION_DERIVED_RESET'), '거절');
  assert.ok(body(term, 'const tcUpd = {', '};').includes('...SRV_TERMINATION_DERIVED_RESET'), '취소');
  const req = body(term, 'const trUpd = {', '};');
  assert.ok(/terminationRequestedAt: trRequestedAt,/.test(req) && /terminationAutoApproveAt: Timestamp\.fromMillis\(terminationAutoApproveAtSeconds\(trRequestedAt\)/.test(req),
    '요청: 같은 r');
  assert.ok(!req.includes('serverTimestamp()'), '요청시각 serverTimestamp 사본 0');
  assert.ok(src('application/apply_to.ts').includes('...SRV_TERMINATION_DERIVED_RESET'), '재지원');
  assert.ok(src('contract/renewal.ts').includes('...SRV_TERMINATION_DERIVED_RESET'), '연장 새 문서');
  const sch = src('notification/scheduler_contract.ts');
  assert.ok(/\.where\("terminationStatus", "==", "PENDING"\)\s*\n\s*\.where\("terminationRequestedAt", "<=", threeDaysAgoUTC\)/.test(sch),
    '후보 쿼리 그대로(새 필드만 거르지 않는다)');
  const tx = body(sch, 'const freshD3 = snap.data();', 'tx.update(doc.ref, tAutoUpd);');
  assert.ok(tx.includes('terminationAutoApproveCheck(app, freshD3, Math.floor(todayStartMs / 1000)'), 'fresh 재검증');
  assert.ok(body(sch, 'const tAutoUpd = {', '};').includes('...SRV_TERMINATION_DERIVED_RESET'), '자동 승인');
});
