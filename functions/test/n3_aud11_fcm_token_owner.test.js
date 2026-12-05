'use strict';
/**
 * [N3 · AUD-11 서버] FCM 토큰 소유 단일화 + 두 발송점(일반 알림 · 근무 리마인더) 발송 직전 소유 검증.
 *   등록·해제 callable(거래 하나) · 계정 전환 이전 · 지연 로그아웃 · 최대 5 축출 · legacy 단일 필드 · 형식/인증/탈퇴 음성 ·
 *   발송 필터(색인 주인 · 색인 없는 옛 토큰의 중복 보유 · legacy 단일 필드) · 리마인더 동일 필터.
 *   N3_EXPECT_OLD=1 이면 이전 원문에서 누수(AUD-11 재현: 같은 토큰을 가진 다른 계정 기기로 발송)를 확인한다(새 callable 셀 skip).
 */
process.env.TZ = 'UTC'; // sendWorkReminders 는 Date#setHours(호스트 시간대)를 쓴다 — 운영(UTC)과 같게 고정
const {test} = require('node:test');
const assert = require('assert');
const crypto = require('crypto');
const {createFakeFirestore} = require('./consent_r4d_fakestore');
const {loadIndexClosure} = require('./auth_kakao_index_harness');

const RealDate = Date;
const NOW = RealDate.UTC(2026, 10, 27, 23, 0); // KST 11-28 08:00
class FakeDate extends RealDate {
  constructor(...a) { if (a.length === 0) super(NOW); else super(...a); }
  static now() { return NOW; }
}
class HttpsError extends Error { constructor(c, m, d) { super(m); this.code = c; this.details = d; } }
const LOGS = [];
const Q = {};
for (const k of ['log', 'info', 'warn', 'error', 'debug']) Q[k] = (...a) => LOGS.push(a.map(String).join(' '));
const F = createFakeFirestore({now: () => NOW});
const OLD = process.env.N3_EXPECT_OLD === '1';
const roots = OLD ? ['onNotificationCreated', 'sendWorkReminders'] :
  ['onNotificationCreated', 'sendWorkReminders', 'callableRegisterFcmToken', 'callableUnregisterFcmToken'];
const {exports: X} = loadIndexClosure(roots, F, {HttpsError, console: Q, Date: FakeDate});
const Ts = F.Ts;
const SENT = [];
let FAIL_CODES = {};
F.admin.messaging = () => ({
  sendEachForMulticast: async (m) => {
    SENT.push(JSON.parse(JSON.stringify(m)));
    const responses = m.tokens.map((t) => (FAIL_CODES[t] ? {success: false, error: {code: FAIL_CODES[t]}} : {success: true}));
    return {successCount: responses.filter((r) => r.success).length, failureCount: responses.filter((r) => !r.success).length, responses};
  },
});
const tok = (s) => `tok_${s}_${'x'.repeat(24)}`; // 형식 검사(16자 이상·ASCII)를 통과하는 가짜 토큰
const key = (t) => crypto.createHash('sha256').update(t, 'utf8').digest('hex');
const owner = (t) => F.get(`fcm_token_owners/${key(t)}`);
const user = (u) => F.get(`users/${u}`);
// [N3R] 등록·해제는 기기 세션(sessionId · sessionSeq)을 싣는다. 기본: 등록마다 새 세대(그 uid 의 마지막 세션으로 기억) · 해제는 그 uid 의 마지막 세션.
let SEQ = 0; const LAST = {};
const reg = (uid, token, s) => { const ss = s || {sessionId: 'sess_' + uid + '_' + (++SEQ), sessionSeq: SEQ}; LAST[uid] = ss;
  return X.callableRegisterFcmToken({auth: {uid, token: {}}, data: Object.assign({token}, ss)}); };
const unreg = (uid, token, s) => X.callableUnregisterFcmToken({auth: {uid, token: {}}, data: Object.assign({token}, s || LAST[uid] || {sessionId: 'sess_' + uid + '_none', sessionSeq: 0})});
async function rejects(p) { try { await p; return null; } catch (e) { return e; } }
const EMU = tok('EMU'); const REP = tok('REP'); const T = tok('T');
function base() {
  F.reset(); LOGS.length = 0; SENT.length = 0; FAIL_CODES = {};
  F.put('users/W', {role: 'USER', name: 'w'});
  F.put('users/O', {role: 'BUSINESS_ADMIN', name: 'o'});
}
async function notify(uid, nid) {
  F.put(`users/${uid}/notifications/${nid}`, {title: '지원 자동 취소', body: 'x', type: 'confirmationCanceled'});
  const s = await F.db.doc(`users/${uid}/notifications/${nid}`).get();
  try { await X.onNotificationCreated({time: new RealDate(NOW).toISOString(), id: 'e' + nid, params: {userId: uid, notificationId: nid}, data: s}); return null; } catch (e) { return e; }
}

// ── 재현(이전 원문 · 새 원문 공통 시나리오) ──
test('L0 AUD-11 재현 시나리오 — W=[EMU,REP] · O=[REP] · W 알림 → REP(O 기기)로 가는가', async () => {
  base();
  if (!OLD) await reg('W', EMU); // [SRVFIX1] 새 원문: EMU 는 W 가 등록한 토큰(색인 주인) → 보낸다.
  F.put('users/W', {role: 'USER', fcmTokens: [EMU, REP]});
  F.put('users/O', {role: 'BUSINESS_ADMIN', fcmTokens: [REP]});
  if (!OLD) {
    // 새 원문: 색인 없는 옛 토큰 REP 는 보내지 않는다(SRVFIX1 이후 보유 계정 수와 무관 · 소유 미증명) · W 문서에서 정리.
  }
  await notify('W', 'n1');
  assert.strictEqual(SENT.length, 1);
  if (OLD) {
    assert.deepStrictEqual(SENT[0].tokens.sort(), [EMU, REP].sort(), '재현: O 가 쓰는 기기(REP)로 W 알림 발송');
    assert.ok(SENT[0].notification, 'notification 블록(OS 표시)');
    return;
  }
  assert.deepStrictEqual(SENT[0].tokens, [EMU], 'REP 제외');
  assert.ok(LOGS.some((l) => l.includes('소유 미증명(색인 없음) 1'))); // [SRVFIX1] 로그 문구 변경
  assert.deepStrictEqual(user('W').fcmTokens, [EMU], '[SRVFIX1] 소유 미증명 REP 는 W 문서에서 정리');
  assert.deepStrictEqual(user('O').fcmTokens, [REP], 'O 문서는 W 알림에서 건드리지 않는다');
});

test('R1 계정 전환 W→O 같은 기기 토큰 — 소유가 O 로 옮겨지고 W 배열·legacy 에서 빠진다', async (t) => {
  if (OLD) { t.skip(); return; }
  base();
  await reg('W', EMU); await reg('W', REP);
  assert.strictEqual(owner(REP).uid, 'W');
  assert.strictEqual(user('W').fcmToken, REP);
  const r = await reg('O', REP);
  assert.strictEqual(r.movedFrom, 1);
  assert.strictEqual(owner(REP).uid, 'O');
  assert.deepStrictEqual(user('W').fcmTokens, [EMU]);
  assert.strictEqual(user('W').fcmToken, undefined, 'W legacy 단일 필드도 정리');
  assert.deepStrictEqual(user('O').fcmTokens, [REP]);
  assert.strictEqual(user('O').fcmToken, REP);
  // 발송: W 알림은 EMU 로만, O 알림은 REP 로
  await notify('W', 'nw'); await notify('O', 'no');
  assert.deepStrictEqual(SENT.map((m) => m.tokens), [[EMU], [REP]]);
  assert.deepStrictEqual(SENT.map((m) => m.data.recipientUid), ['W', 'O']);
});

test('R2 같은 토큰 동시 등록 A/B — 끝 상태: 한 계정만 보유 · 색인 주인 = 그 계정', async (t) => {
  if (OLD) { t.skip(); return; }
  base();
  F.occ.enabled = true;
  try {
    await Promise.all([reg('W', T), reg('O', T)]);
  } finally { F.occ.enabled = false; }
  const holders = ['W', 'O'].filter((u) => (user(u).fcmTokens || []).includes(T));
  assert.strictEqual(holders.length, 1, JSON.stringify(holders));
  assert.strictEqual(owner(T).uid, holders[0]);
});

test('R3 지연 로그아웃 — W 의 늦은 해제가 새 주인 O 의 소유·배열을 지우지 않는다', async (t) => {
  if (OLD) { t.skip(); return; }
  base();
  await reg('W', T);
  await reg('O', T);
  const r = await unreg('W', T);
  assert.strictEqual(r.ownerRemoved, false);
  assert.strictEqual(owner(T).uid, 'O');
  assert.deepStrictEqual(user('O').fcmTokens, [T]);
  assert.strictEqual(user('O').fcmToken, T);
  await notify('O', 'n3');
  assert.deepStrictEqual(SENT[0].tokens, [T]);
});

test('R4 정상 로그아웃 — 자기 소유 해제: 색인 닫힘(uid null · [N3R]) · 배열·legacy 제거 · 이후 발송 0', async (t) => {
  if (OLD) { t.skip(); return; }
  base();
  await reg('W', T);
  const r = await unreg('W', T);
  assert.strictEqual(r.ownerRemoved, true);
  assert.deepStrictEqual([owner(T).uid, owner(T).closed], [null, true]); // [N3R] 1차: 색인 삭제 → 닫힘 기록(늦은 등록 거절 근거)
  assert.deepStrictEqual(user('W').fcmTokens, []);
  assert.strictEqual(user('W').fcmToken, undefined);
  await notify('W', 'n4');
  assert.strictEqual(SENT.length, 0);
});

test('R5 최대 5 — 6번째 등록에서 가장 오래된 토큰 축출 · 축출 토큰의 색인은 닫힘(자기 세대 유지 · [N3E]) · 재등록은 끝으로 이동', async (t) => {
  if (OLD) { t.skip(); return; }
  base();
  const ts = [1, 2, 3, 4, 5, 6].map((i) => tok('D' + i));
  for (const x of ts.slice(0, 5)) await reg('W', x);
  await reg('W', ts[1]); // 재등록 → 끝으로
  assert.deepStrictEqual(user('W').fcmTokens, [ts[0], ts[2], ts[3], ts[4], ts[1]]);
  const r = await reg('W', ts[5]);
  assert.strictEqual(r.evicted, 1);
  assert.deepStrictEqual(user('W').fcmTokens, [ts[2], ts[3], ts[4], ts[1], ts[5]]);
  // [N3E · 판정307] 1차·3차: 색인 삭제 → 이제 닫힘(uid null · closed) · ts[0] 자신의 세대(첫 등록 세대) 유지 — 6번째 등록의 세대를 대입하지 않는다
  assert.deepStrictEqual([owner(ts[0]).uid, owner(ts[0]).closed, owner(ts[0]).sessionSeq], [null, true, SEQ - 6]);
  assert.strictEqual(owner(ts[5]).uid, 'W');
});

test('R6 legacy — 다른 계정의 단일 fcmToken(배열 없음)도 등록 때 정리 · 색인 없는 옛 토큰', async (t) => {
  if (OLD) { t.skip(); return; }
  base();
  F.put('users/W', {role: 'USER', fcmToken: T}); // 옛 APK 직접 쓰기 · 색인 없음
  await reg('O', T);
  assert.strictEqual(user('W').fcmToken, undefined);
  assert.strictEqual(owner(T).uid, 'O');
});

test('R7 음성 — 형식 오류 · 미인증 · 탈퇴 진행 중 · 사용자 문서 없음 · 쓰기 0', async (t) => {
  if (OLD) { t.skip(); return; }
  base();
  for (const bad of [undefined, '', 'short', 'has space ' + 'x'.repeat(20), 'x'.repeat(5000), 12345, '한글토큰' + 'x'.repeat(20)]) {
    const e = await rejects(reg('W', bad));
    assert.ok(e && e.code === 'invalid-argument' && e.details.code === 'FCM_TOKEN_INVALID', String(bad));
  }
  const e1 = await rejects(X.callableRegisterFcmToken({data: {token: T}}));
  assert.strictEqual(e1 && e1.code, 'unauthenticated');
  const e2 = await rejects(reg('NOUSER', T));
  assert.ok(e2 && e2.details && e2.details.code === 'USER_NOT_FOUND');
  F.put('account_deletion_tombstones/W', {at: new Ts(NOW)});
  const e3 = await rejects(reg('W', T));
  assert.ok(e3 && e3.code === 'failed-precondition' && /ACCOUNT_DELETION_IN_PROGRESS/.test(e3.message), e3 && e3.message);
  assert.strictEqual(owner(T), undefined);
  assert.strictEqual(user('W').fcmTokens, undefined);
});

test('S1 발송 필터 — 색인 주인이 다른 계정인 토큰은 보내지 않고 수신자 문서에서 지운다', async (t) => {
  if (OLD) { t.skip(); return; }
  base();
  await reg('W', EMU);
  await reg('O', REP);
  F.put('users/W', Object.assign(user('W'), {fcmTokens: [EMU, REP], fcmToken: REP})); // 옛 APK 직접 추가(규칙 차단 전) 꼴
  await notify('W', 's1');
  assert.deepStrictEqual(SENT[0].tokens, [EMU]);
  assert.deepStrictEqual(user('W').fcmTokens, [EMU], '다른 계정 소유 토큰 정리');
  assert.strictEqual(user('W').fcmToken, undefined);
  assert.deepStrictEqual(user('O').fcmTokens, [REP], '주인 쪽은 그대로');
});

test('S2 legacy 단일 필드만 있는 계정(색인 없음 · 단독 보유) — [SRVFIX1] 소유 미증명 → 발송 0 · 단일 필드 정리(옛: 하위 호환 발송)', async () => {
  base();
  F.put('users/W', {role: 'USER', fcmToken: T});
  await notify('W', 's2');
  if (OLD) { assert.strictEqual(SENT.length, 1); assert.deepStrictEqual(SENT[0].tokens, [T]); return; }
  assert.strictEqual(SENT.length, 0);
  assert.strictEqual(user('W').fcmToken, undefined);
});

test('S3 보낼 토큰 0(전부 다른 계정 소유) — 발송 0 · fcmSent 없음 · 점유 해제', async (t) => {
  if (OLD) { t.skip(); return; }
  base();
  await reg('O', REP);
  F.put('users/W', {role: 'USER', fcmTokens: [REP]});
  await notify('W', 's3');
  assert.strictEqual(SENT.length, 0);
  const n = F.get('users/W/notifications/s3');
  assert.strictEqual(n.fcmSent, undefined);
  assert.strictEqual(n.fcmClaimUntil, undefined);
});

test('S4 만료 토큰 정리 — 보낸 목록 기준(필터 뒤 색인과 응답 위치가 맞는다)', async (t) => {
  if (OLD) { t.skip(); return; }
  base();
  await reg('W', EMU); await reg('W', T);
  await reg('O', REP);
  F.put('users/W', Object.assign(user('W'), {fcmTokens: [REP, EMU, T]}));
  FAIL_CODES = {[T]: 'messaging/registration-token-not-registered'};
  await notify('W', 's4');
  assert.deepStrictEqual(SENT[0].tokens, [EMU, T]);
  assert.deepStrictEqual(user('W').fcmTokens, [EMU], 'REP(다른 계정) · T(만료) 정리 · EMU 유지');
});

function seedReminder(uid, tokens, extra = {}) {
  F.put(`users/${uid}`, Object.assign({role: 'USER', fcmTokens: tokens}, extra));
  F.put(`applications/app_${uid}`, {uid, status: 'CONFIRMED', businessId: 'b1', businessName: '가게', selectedWorkType: '포장',
    startTime: '09:00', endTime: '18:00', workDate: new Ts(RealDate.UTC(2026, 10, 28, 15, 0))}); // 11-29 KST(내일)
}
test('M1 근무 리마인더 — 같은 소유 검증(다른 계정 소유·주인 불명 토큰 제외)', async () => {
  base();
  if (!OLD) await reg('W', EMU); // [SRVFIX1] 새 원문: EMU 는 W 가 등록한 토큰
  seedReminder('W', [EMU, REP]);
  F.put('users/O', {role: 'BUSINESS_ADMIN', fcmTokens: [REP]});
  await X.sendWorkReminders(new Ts(NOW));
  await new Promise((r) => setImmediate(r));
  assert.strictEqual(SENT.length, 1, LOGS.filter((l) => l.includes('리마인더')).slice(-5).join(' | '));
  assert.strictEqual(SENT[0].data.type, 'workReminder');
  if (OLD) { assert.deepStrictEqual(SENT[0].tokens.sort(), [EMU, REP].sort(), '재현: 리마인더도 REP 로'); return; }
  assert.deepStrictEqual(SENT[0].tokens, [EMU]);
});

test('M2 근무 리마인더 — 색인 주인 다른 계정 토큰 제외 · 전부 제외면 푸시 0(앱 내 알림은 저장)', async (t) => {
  if (OLD) { t.skip(); return; }
  base();
  await reg('O', REP);
  seedReminder('W', [REP]);
  await X.sendWorkReminders(new Ts(NOW));
  await new Promise((r) => setImmediate(r));
  assert.strictEqual(SENT.length, 0);
  const notifs = [...F.STORE.keys()].filter((k) => k.startsWith('users/W/notifications/'));
  assert.strictEqual(notifs.length, 1, '앱 내 알림은 남는다');
});

test('S5 색인 없는 옛 토큰을 다른 계정이 legacy 단일 필드로만 가짐 — 주인 불명 → 발송 제외', async (t) => {
  if (OLD) { t.skip(); return; }
  base();
  await reg('W', EMU); // [SRVFIX1] EMU 는 W 가 등록한 토큰(색인 주인) — 색인 없는 토큰은 이제 단독 보유여도 보내지 않는다
  F.put('users/W', {role: 'USER', fcmTokens: [T, EMU]});
  F.put('users/O', {role: 'BUSINESS_ADMIN', fcmToken: T});
  await notify('W', 's5');
  assert.deepStrictEqual(SENT[0].tokens, [EMU]);
  assert.deepStrictEqual(user('W').fcmTokens, [EMU], '[SRVFIX1] 소유 미증명 T 정리');
});
