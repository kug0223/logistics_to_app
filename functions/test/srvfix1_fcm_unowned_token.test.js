'use strict';
/**
 * [SRVFIX1 · defect1 §7] 소유 색인(fcm_token_owners) 없는 토큰 = 소유 미증명 → 발송 0 · 수신자 문서에서 정리.
 *   예전(55baf6be): 색인 없는 토큰은 다른 계정 보유가 0 이면 보냈다(옛 APK 호환 fail-open).
 *   두 발송점(onNotificationCreated · sendWorkReminders) 모두 · 열린 주인 발송 유지 · 닫힘 제외(기존) · 정리 거래 재확인(경합).
 */
process.env.TZ = 'UTC';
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
const {exports: X} = loadIndexClosure(
  ['onNotificationCreated', 'sendWorkReminders', 'callableRegisterFcmToken', 'callableUnregisterFcmToken'], F,
  {HttpsError, console: Q, Date: FakeDate});
const Ts = F.Ts;
const SENT = [];
F.admin.messaging = () => ({
  sendEachForMulticast: async (m) => {
    SENT.push(JSON.parse(JSON.stringify(m)));
    const responses = m.tokens.map(() => ({success: true}));
    return {successCount: responses.length, failureCount: 0, responses};
  },
});
const tok = (s) => `tok_${s}_${'x'.repeat(24)}`;
const key = (t) => crypto.createHash('sha256').update(t, 'utf8').digest('hex');
const owner = (t) => F.get(`fcm_token_owners/${key(t)}`);
const user = (u) => F.get(`users/${u}`);
let SEQ = 0; const LAST = {};
const reg = (uid, token) => { const ss = {sessionId: 'sess_' + uid + '_' + (++SEQ), sessionSeq: SEQ}; LAST[uid] = ss;
  return X.callableRegisterFcmToken({auth: {uid, token: {}}, data: Object.assign({token}, ss)}); };
const unreg = (uid, token) => X.callableUnregisterFcmToken({auth: {uid, token: {}}, data: Object.assign({token}, LAST[uid])});
const OWN = tok('OWN'); const LEG = tok('LEG'); const LEG2 = tok('LEG2'); const REP = tok('REP');
function base() {
  F.reset(); LOGS.length = 0; SENT.length = 0;
  F.put('users/W', {role: 'USER', name: 'w'});
  F.put('users/O', {role: 'BUSINESS_ADMIN', name: 'o'});
}
async function notify(uid, nid) {
  F.put(`users/${uid}/notifications/${nid}`, {title: '지원 자동 취소', body: 'x', type: 'confirmationCanceled'});
  const s = await F.db.doc(`users/${uid}/notifications/${nid}`).get();
  try { await X.onNotificationCreated({time: new RealDate(NOW).toISOString(), id: 'e' + nid, params: {userId: uid, notificationId: nid}, data: s}); return null; } catch (e) { return e; }
}
function seedReminder(uid, fields) {
  F.put(`users/${uid}`, Object.assign({role: 'USER'}, fields));
  F.put(`applications/app_${uid}`, {uid, status: 'CONFIRMED', businessId: 'b1', businessName: '가게', selectedWorkType: '포장',
    startTime: '09:00', endTime: '18:00', workDate: new Ts(RealDate.UTC(2026, 10, 28, 15, 0))}); // 11-29 KST(내일)
}
async function remind() {
  await X.sendWorkReminders(new Ts(NOW));
  await new Promise((r) => setImmediate(r));
}
const noRawToken = () => LOGS.every((l) => ![OWN, LEG, LEG2, REP].some((t) => l.includes(t)));

test('U1 [결함] 알림 — 색인 없는 토큰 단독 보유(배열) → 발송 0 · 배열에서 제거 · 점유 해제', async () => {
  base();
  F.put('users/W', {role: 'USER', fcmTokens: [LEG]});
  const e = await notify('W', 'u1');
  assert.strictEqual(e, null, String(e && e.message));
  assert.strictEqual(SENT.length, 0, '소유 미증명 토큰으로 발송하지 않는다');
  assert.deepStrictEqual(user('W').fcmTokens, [], '수신자 문서에서 정리');
  const n = F.get('users/W/notifications/u1');
  assert.strictEqual(n.fcmSent, undefined);
  assert.strictEqual(n.fcmClaimUntil, undefined);
  assert.strictEqual(owner(LEG), undefined, '색인 새로 만들지 않음');
  assert.ok(LOGS.some((l) => l.includes('소유 미증명(색인 없음) 1')));
  assert.ok(noRawToken(), '토큰 원문 로그 0');
});

test('U2 [결함] 알림 — legacy 단일 필드(fcmToken)만 · 색인 없음 → 발송 0 · 단일 필드 삭제', async () => {
  base();
  F.put('users/W', {role: 'USER', fcmToken: LEG});
  await notify('W', 'u2');
  assert.strictEqual(SENT.length, 0);
  assert.strictEqual(user('W').fcmToken, undefined);
});

test('U3 알림 — 열린 주인(수신자) 토큰은 발송 유지 · 같은 배열의 색인 없는 토큰만 빠지고 정리', async () => {
  base();
  await reg('W', OWN);
  F.put('users/W', Object.assign(user('W'), {fcmTokens: [LEG, OWN, LEG2], fcmToken: LEG}));
  await notify('W', 'u3');
  assert.strictEqual(SENT.length, 1);
  assert.deepStrictEqual(SENT[0].tokens, [OWN]);
  assert.ok(SENT[0].notification, 'OS 표시 블록 그대로');
  assert.deepStrictEqual(user('W').fcmTokens, [OWN], '열린 주인 토큰 유지 · 색인 없는 2개 정리');
  assert.strictEqual(user('W').fcmToken, undefined, 'legacy 단일 필드가 색인 없는 토큰이면 함께 정리');
  assert.strictEqual(F.get('users/W/notifications/u3').fcmSent, true);
  assert.deepStrictEqual([owner(OWN).uid, owner(OWN).closed], ['W', false], '열린 주인 색인 무변경');
});

test('U4 알림 — 닫힌 색인(로그아웃 해제) 토큰은 기존대로 제외 · 다른 계정 주인 토큰도 제외(회귀)', async () => {
  base();
  await reg('W', OWN);
  await reg('W', LEG2); await unreg('W', LEG2); // LEG2 닫힘
  await reg('O', REP);
  F.put('users/W', Object.assign(user('W'), {fcmTokens: [OWN, LEG2, REP]}));
  await notify('W', 'u4');
  assert.deepStrictEqual(SENT[0].tokens, [OWN]);
  assert.deepStrictEqual(user('W').fcmTokens, [OWN]);
  assert.deepStrictEqual(user('O').fcmTokens, [REP], '주인 쪽 무변경');
  assert.strictEqual(owner(LEG2).closed, true, '닫힘 장벽 유지');
});

test('U5 [결함] 리마인더 — 색인 없는 토큰만 → 푸시 0 · 정리 · 앱 내 알림은 저장', async () => {
  base();
  seedReminder('W', {fcmTokens: [LEG]});
  await remind();
  assert.strictEqual(SENT.length, 0);
  assert.deepStrictEqual(user('W').fcmTokens, []);
  const notifs = [...F.STORE.keys()].filter((k) => k.startsWith('users/W/notifications/'));
  assert.strictEqual(notifs.length, 1, '앱 내 알림은 남는다');
});

test('U6 리마인더 — 열린 주인 발송 유지 · 색인 없는 토큰·닫힌 토큰 제외 · legacy 단일 필드 폴백도 같은 판정', async () => {
  base();
  await reg('W', OWN);
  await reg('W', LEG2); await unreg('W', LEG2);
  seedReminder('W', Object.assign({}, user('W'), {fcmTokens: [LEG, OWN, LEG2]}));
  await remind();
  assert.strictEqual(SENT.length, 1);
  assert.strictEqual(SENT[0].data.type, 'workReminder');
  assert.deepStrictEqual(SENT[0].tokens, [OWN]);
  assert.deepStrictEqual(user('W').fcmTokens, [OWN]);
  // 배열 없이 legacy 단일 필드만(색인 없음) — 폴백 경로도 발송 0 · 삭제
  base();
  seedReminder('W', {fcmToken: LEG});
  await remind();
  assert.strictEqual(SENT.length, 0);
  assert.strictEqual(user('W').fcmToken, undefined);
});

test('U7 정리 거래 재확인 — 필터가 색인 없음으로 본 뒤 수신자가 그 토큰을 등록하면(경합) 지우지 않는다', async () => {
  base();
  F.put('users/W', {role: 'USER', fcmTokens: [LEG]});
  const origGetAll = F.db.getAll;
  let hooked = false;
  F.db.getAll = async (...refs) => {
    const snaps = await origGetAll.apply(F.db, refs);
    if (!hooked) { hooked = true; F.db.getAll = origGetAll; await reg('W', LEG); } // 필터 읽기 직후 등록이 끼어든다
    return snaps;
  };
  try { await notify('W', 'u7'); } finally { F.db.getAll = origGetAll; }
  assert.ok(hooked, '경합 주입이 실제로 일어났다');
  assert.strictEqual(SENT.length, 0, '이번 알림은 필터 판정(소유 미증명)대로 발송 0');
  assert.deepStrictEqual(user('W').fcmTokens, [LEG], '지금은 수신자 소유(열림) — 정리하지 않는다');
  assert.deepStrictEqual([owner(LEG).uid, owner(LEG).closed], ['W', false]);
  await notify('W', 'u7b');
  assert.deepStrictEqual(SENT[0].tokens, [LEG], '다음 알림부터 정상 발송');
});

test('U8 색인 없는 옛 토큰이 다른 계정에도 있어도 같은 판정(발송 0 · 수신자 문서만 정리 · 다른 계정 문서 무변경)', async () => {
  base();
  F.put('users/W', {role: 'USER', fcmTokens: [LEG]});
  F.put('users/O', {role: 'BUSINESS_ADMIN', fcmToken: LEG});
  await notify('W', 'u8');
  assert.strictEqual(SENT.length, 0);
  assert.deepStrictEqual(user('W').fcmTokens, []);
  assert.strictEqual(user('O').fcmToken, LEG, '다른 계정 문서는 그 계정 알림 때 정리(여기서 쓰기 0)');
});
