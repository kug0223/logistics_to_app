'use strict';
/**
 * [N3R · 판정303r A1] FCM 토큰 등록·해제의 서버 수락 순서 + stale 정리 조건부 재확인.
 *   Codex 반례: ① 해제 뒤 지연 등록 완료 → 재부착 ② 등록a 미완료 → 등록b 완료 → 해제 → 등록a 완료 → 재부착
 *   ③ 발송 필터가 본 옛 foreign 목록으로 늦게 정리 → 그 사이 재등록된 현재 토큰 삭제.
 *   + 같은 계정 재로그인·다른 계정 전환(로그아웃 유실)·복원/강제 로그아웃·revoke 실패 뒤 로그아웃 기기 · 세션 형식 음성 · 토큰 원문 로그 0.
 *   N3R_EXPECT_OLD=1 이면 직전 후보(3c0e79f2 · 세션 없음)에서 ①②③ 결함을 재현한다(나머지 skip).
 */
const {test} = require('node:test');
const assert = require('assert');
const crypto = require('crypto');
const {createFakeFirestore} = require('./consent_r4d_fakestore');
const {loadIndexClosure} = require('./auth_kakao_index_harness');

const RealDate = Date;
const NOW = RealDate.UTC(2026, 11, 1, 3, 0);
class FakeDate extends RealDate {
  constructor(...a) { if (a.length === 0) super(NOW); else super(...a); }
  static now() { return NOW; }
}
class HttpsError extends Error { constructor(c, m, d) { super(m); this.code = c; this.details = d; } }
const LOGS = [];
const Q = {}; for (const k of ['log', 'info', 'warn', 'error', 'debug']) Q[k] = (...a) => LOGS.push(a.map(String).join(' '));
const F = createFakeFirestore({now: () => NOW});
const OLD = process.env.N3R_EXPECT_OLD === '1';
const {exports: X} = loadIndexClosure(['callableRegisterFcmToken', 'callableUnregisterFcmToken', 'srvDropForeignFcmTokens'], F,
  {HttpsError, console: Q, Date: FakeDate});
const T = 'tok_DEVICE_' + 'y'.repeat(30);
const key = (t) => crypto.createHash('sha256').update(t, 'utf8').digest('hex');
const owner = () => F.get(`fcm_token_owners/${key(T)}`);
const arr = (u) => (F.get(`users/${u}`).fcmTokens || []);
const S = (id, seq) => ({sessionId: id, sessionSeq: seq});
const reg = (uid, s) => X.callableRegisterFcmToken({auth: {uid, token: {}}, data: Object.assign({token: T}, s)});
const unreg = (uid, s) => X.callableUnregisterFcmToken({auth: {uid, token: {}}, data: Object.assign({token: T}, s)});
async function rejects(p) { try { await p; return null; } catch (e) { return e; } }
function base() {
  F.reset(); LOGS.length = 0;
  F.put('users/W', {role: 'USER'});
  F.put('users/O', {role: 'BUSINESS_ADMIN'});
}
const W1 = S('sessW_000001', 1);

test('X1 [반례①] 해제가 먼저 도착 → 같은 세션의 지연 등록 완료 — 재부착 0', async () => {
  base();
  await unreg('W', W1);
  const r = await reg('W', W1);
  if (OLD) { assert.ok(arr('W').includes(T), '재현: 해제 뒤 늦은 등록이 다시 붙는다'); return; }
  assert.strictEqual(r.accepted, false);
  assert.ok(!arr('W').includes(T));
  assert.deepStrictEqual([owner().uid, owner().closed], [null, true]);
});

test('X2 [반례②] 등록a 미완료 → 등록b 완료 → 해제 → 등록a 완료 — 재부착 0', async () => {
  base();
  await reg('W', W1); // b
  await unreg('W', W1);
  const r = await reg('W', W1); // a(늦게 도착 · 같은 세션)
  if (OLD) { assert.ok(arr('W').includes(T), '재현: 재부착'); return; }
  assert.strictEqual(r.accepted, false);
  assert.ok(!arr('W').includes(T));
});

test('X3 다른 계정 전환(W 로그아웃 유실) → O 등록 → W 의 늦은 등록 — O 유지', async (t) => {
  if (OLD) { t.skip(); return; }
  base();
  await reg('W', W1);
  await reg('O', S('sessO_000002', 2));
  const r = await reg('W', W1);
  assert.strictEqual(r.accepted, false);
  assert.strictEqual(owner().uid, 'O');
  assert.deepStrictEqual([arr('W').includes(T), arr('O').includes(T)], [false, true]);
});

test('X4 같은 계정 재로그인(새 세션) → 옛 세션의 늦은 해제 — 새 세션 소유·배열 유지', async (t) => {
  if (OLD) { t.skip(); return; }
  base();
  await reg('W', W1);
  await reg('W', S('sessW_000003', 3));
  const r = await unreg('W', W1);
  assert.strictEqual(r.ownerRemoved, false);
  assert.deepStrictEqual([owner().uid, owner().sessionSeq, owner().closed], ['W', 3, false]);
  assert.ok(arr('W').includes(T));
  const r2 = await reg('W', W1); // 옛 세션의 늦은 등록도 거절
  assert.strictEqual(r2.accepted, false);
  assert.strictEqual(owner().sessionSeq, 3);
});

test('X5 복원·강제 로그아웃(해제 없음) → 새 세션 등록 → 옛 세션 늦은 요청 거절', async (t) => {
  if (OLD) { t.skip(); return; }
  base();
  await reg('W', W1);
  await reg('O', S('sessO_000004', 4)); // 강제 로그아웃 뒤 같은 기기 다른 계정
  assert.strictEqual((await reg('W', W1)).accepted, false);
  assert.strictEqual((await unreg('W', W1)).ownerRemoved, false);
  assert.strictEqual(owner().uid, 'O');
});

test('X6 revoke 실패 + 로그아웃한 기기 — O 해제 뒤 W 의 더 옛 지연 등록 거절(로그아웃 기기에 W 알림 0)', async (t) => {
  if (OLD) { t.skip(); return; }
  base();
  await reg('O', S('sessO_000002', 2));
  await unreg('O', S('sessO_000002', 2));
  assert.strictEqual((await reg('W', W1)).accepted, false);
  assert.deepStrictEqual([owner().uid, owner().closed], [null, true]);
  assert.ok(!arr('W').includes(T));
  // 다음 로그인(새 세대)은 다시 받는다
  assert.strictEqual((await reg('W', S('sessW_000005', 5))).accepted, true);
  assert.strictEqual(owner().uid, 'W');
});

test('X7 [반례③] 필터가 본 옛 foreign → 그 사이 수신자 재등록 → 늦은 정리는 현재 토큰을 지우지 않는다 · 여전히 남의 것이면 지운다', async () => {
  base();
  await reg('O', S('sessO_000002', 2));
  F.put('users/W', Object.assign(F.get('users/W'), {fcmTokens: [T]}));
  const staleForeign = [T]; // 발송 필터가 이 시점에 본 결과
  await reg('W', S('sessW_000006', 6)); // 정리 전에 W 가 이 기기로 다시 로그인
  await X.srvDropForeignFcmTokens('W', staleForeign, T);
  if (OLD) { assert.ok(!arr('W').includes(T), '재현: 현재 W 소유 토큰을 지웠다'); return; }
  assert.ok(arr('W').includes(T), '현재 소유 토큰 유지');
  assert.strictEqual(F.get('users/W').fcmToken, T);
  // 대조: 여전히 O 소유면 지운다
  base();
  await reg('O', S('sessO_000007', 7));
  F.put('users/W', Object.assign(F.get('users/W'), {fcmTokens: [T], fcmToken: T}));
  await X.srvDropForeignFcmTokens('W', [T], T);
  assert.ok(!arr('W').includes(T));
  assert.strictEqual(F.get('users/W').fcmToken, undefined);
});

test('X8 세션 형식 음성 — 없음·짧음·문자·음수·소수·문자열 세대 → FCM_SESSION_INVALID · 쓰기 0', async (t) => {
  if (OLD) { t.skip(); return; }
  base();
  for (const bad of [{}, S('short', 1), S('bad id!!!!', 1), S('sessOK_0001', -1), S('sessOK_0001', 1.5), {sessionId: 'sessOK_0001', sessionSeq: '1'}]) {
    const e = await rejects(X.callableRegisterFcmToken({auth: {uid: 'W', token: {}}, data: Object.assign({token: T}, bad)}));
    assert.ok(e && e.details && e.details.code === 'FCM_SESSION_INVALID', JSON.stringify(bad));
    const e2 = await rejects(X.callableUnregisterFcmToken({auth: {uid: 'W', token: {}}, data: Object.assign({token: T}, bad)}));
    assert.ok(e2 && e2.details && e2.details.code === 'FCM_SESSION_INVALID');
  }
  assert.strictEqual(owner(), undefined);
});

test('X9 토큰 원문 로그 0 — 위 시나리오 전체를 한 번 더 돌린 로그에 토큰 문자열 없음', async (t) => {
  if (OLD) { t.skip(); return; }
  base();
  await reg('W', W1); await reg('O', S('sessO_000002', 2)); await reg('W', W1); await unreg('O', S('sessO_000002', 2));
  await X.srvDropForeignFcmTokens('W', [T], T);
  assert.ok(LOGS.length > 0, '로그가 있었다');
  assert.ok(!LOGS.some((l) => l.includes(T) || l.includes(key(T))), '토큰·해시 원문 0');
});
