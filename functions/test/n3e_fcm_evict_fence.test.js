'use strict';
/**
 * [N3E · 판정307 F307-N3-EVICT-FENCE] 최대 5 축출 뒤에도 그 토큰의 세션 세대 장벽(닫힘)이 남는가.
 *   Codex 정적 반례: T 의 새 세션 seq2 등록 → 같은 계정 다른 토큰 5개 등록으로 T 축출(색인 삭제) →
 *   이미 송신돼 지연된 옛 세션 seq1 등록 도착 → '색인 없음' 분기로 다시 수락 → 필터가 열린 주인으로 보고 발송 후보에 넣는다.
 *   셀: E1 축출 뒤 옛 세션 거절 · E2 같은(닫힌) 세션 재부착 거절 · E3 새 세션 정상 등록 · E4 다른 계정 전환 ·
 *       E5 현재 토큰 재등록 뒤 stale 정리 무변경 · E6 최대 5 유지·장벽 누적 · E7 축출 대상 범위(다른 계정 소유·색인 없음 불변) ·
 *       E8 축출 뒤 늦은 해제 · 토큰 원문 로그 0.
 *   N3E_EXPECT_OLD=1 이면 수리 전 후보(5b4b7fac)에서 반례(E1: 옛 세션 재수락 → 발송)를 재현한다(나머지 skip).
 */
process.env.TZ = 'UTC';
const {test} = require('node:test');
const assert = require('assert');
const crypto = require('crypto');
const {createFakeFirestore} = require('./consent_r4d_fakestore');
const {loadIndexClosure} = require('./auth_kakao_index_harness');

const RealDate = Date;
const NOW = RealDate.UTC(2026, 11, 2, 3, 0);
class FakeDate extends RealDate {
  constructor(...a) { if (a.length === 0) super(NOW); else super(...a); }
  static now() { return NOW; }
}
class HttpsError extends Error { constructor(c, m, d) { super(m); this.code = c; this.details = d; } }
const LOGS = [];
const Q = {}; for (const k of ['log', 'info', 'warn', 'error', 'debug']) Q[k] = (...a) => LOGS.push(a.map(String).join(' '));
const F = createFakeFirestore({now: () => NOW});
const OLD = process.env.N3E_EXPECT_OLD === '1';
const {exports: X} = loadIndexClosure(
  ['callableRegisterFcmToken', 'callableUnregisterFcmToken', 'srvDropForeignFcmTokens', 'onNotificationCreated'], F,
  {HttpsError, console: Q, Date: FakeDate});
const SENT = [];
F.admin.messaging = () => ({
  sendEachForMulticast: async (m) => {
    SENT.push(JSON.parse(JSON.stringify(m)));
    const responses = m.tokens.map(() => ({success: true}));
    return {successCount: responses.length, failureCount: 0, responses};
  },
});
const tok = (s) => `tok_${s}_${'e'.repeat(24)}`;
const T = tok('EVICT_T');
const OTH = [1, 2, 3, 4, 5, 6, 7].map((i) => tok('OTHER' + i));
const key = (t) => crypto.createHash('sha256').update(t, 'utf8').digest('hex');
const owner = (t) => F.get(`fcm_token_owners/${key(t)}`);
const arr = (u) => (F.get(`users/${u}`).fcmTokens || []);
const S = (id, seq) => ({sessionId: id, sessionSeq: seq});
const reg = (uid, t, s) => X.callableRegisterFcmToken({auth: {uid, token: {}}, data: Object.assign({token: t}, s)});
const unreg = (uid, t, s) => X.callableUnregisterFcmToken({auth: {uid, token: {}}, data: Object.assign({token: t}, s)});
const W1 = S('sessW_T_0001', 1); // T 기기의 옛 세션(요청이 지연돼 있다)
const W2 = S('sessW_T_0002', 2); // T 기기의 현재 세션
function base() {
  F.reset(); LOGS.length = 0; SENT.length = 0;
  F.put('users/W', {role: 'USER', name: 'w'});
  F.put('users/O', {role: 'BUSINESS_ADMIN', name: 'o'});
}
let NID = 0;
async function notify(uid) {
  const nid = 'n' + (++NID);
  F.put(`users/${uid}/notifications/${nid}`, {title: '알림', body: 'x', type: 'confirmationCanceled'});
  const s = await F.db.doc(`users/${uid}/notifications/${nid}`).get();
  const n0 = SENT.length;
  await X.onNotificationCreated({time: new RealDate(NOW).toISOString(), id: 'e' + nid, params: {userId: uid, notificationId: nid}, data: s});
  return SENT.slice(n0).flatMap((m) => m.tokens); // 이번 알림으로 보낸 토큰만
}
/** T 를 W 의 현재 세션(seq2)으로 등록한 뒤 다른 기기 토큰 5개(각자 더 큰 세대)로 T 를 축출한다. */
async function evictT() {
  await reg('W', T, W2);
  let ev = 0;
  for (let i = 0; i < 5; i++) ev += (await reg('W', OTH[i], S('sessOther_' + i + '_x', 1000 + i))).evicted;
  return ev;
}

test('E1 [반례] T 현재 세션 seq2 → 다른 토큰 5개로 T 축출 → 지연된 옛 세션 seq1 등록 — 거절 · 발송 0', async () => {
  base();
  const ev = await evictT();
  assert.strictEqual(ev, 1, 'T 하나가 축출됐다');
  assert.ok(!arr('W').includes(T));
  const r = await reg('W', T, W1); // 이미 송신돼 지연된 옛 세션 등록이 이제 도착
  if (OLD) {
    assert.strictEqual(r.accepted, true, '재현: 색인이 지워져 옛 세션이 다시 수락된다');
    assert.ok(arr('W').includes(T));
    assert.ok((await notify('W')).includes(T), '재현: 필터가 되살아난 주인을 열린 주인으로 보고 발송');
    return;
  }
  assert.strictEqual(r.accepted, false, '축출 뒤에도 옛 세대 거절');
  assert.ok(!arr('W').includes(T), '재부착 0');
  // 장벽 = T 자신의 마지막 세션(seq2 · s2) 보존 · 닫힘 — 다른 기기 토큰의 세대(1000+)를 대입하지 않는다
  assert.deepStrictEqual([owner(T).uid, owner(T).closed, owner(T).sessionSeq, owner(T).sessionId], [null, true, 2, W2.sessionId]);
  const sent = await notify('W');
  assert.ok(!sent.includes(T), '발송 필터가 닫힌 장벽을 계속 제외');
  assert.strictEqual(sent.length, 5, '남은 5개 토큰은 정상 발송');
});

test('E2 축출 뒤 같은(닫힌) 현재 세션 s2 의 재부착 — 거절 · 배열·다른 토큰 색인 불변', async (t) => {
  if (OLD) { t.skip(); return; }
  base();
  await evictT();
  const before = JSON.stringify(arr('W'));
  const ownersBefore = OTH.slice(0, 5).map((x) => JSON.stringify(owner(x)));
  const r = await reg('W', T, W2);
  assert.strictEqual(r.accepted, false, '닫힌 세션은 같은 세션·같은 세대여도 다시 열지 않는다(해제와 같은 장벽)');
  assert.strictEqual(r.evicted, 0, '추가 축출 0');
  assert.strictEqual(JSON.stringify(arr('W')), before);
  assert.deepStrictEqual(OTH.slice(0, 5).map((x) => JSON.stringify(owner(x))), ownersBefore);
  assert.deepStrictEqual([owner(T).closed, owner(T).sessionSeq], [true, 2]);
});

test('E3 축출 뒤 새 세션(더 큰 세대 · 다음 로그인/앱 시작) — 정상 수락 · 최대 5 유지 · 다음 축출 토큰도 자기 세대로 닫힘', async (t) => {
  if (OLD) { t.skip(); return; }
  base();
  await evictT();
  const r = await reg('W', T, S('sessW_T_0003', 3000));
  assert.strictEqual(r.accepted, true);
  assert.strictEqual(r.evicted, 1);
  assert.deepStrictEqual([owner(T).uid, owner(T).closed, owner(T).sessionSeq], ['W', false, 3000]);
  assert.strictEqual(arr('W').length, 5);
  assert.deepStrictEqual(arr('W'), [OTH[1], OTH[2], OTH[3], OTH[4], T]);
  // 이번에 축출된 OTH[0] 은 자기 세대(1000)·세션으로 닫힌다 — 등록 기기(T)의 세대 3000 을 대입하지 않는다
  assert.ok(owner(OTH[0]) !== undefined, '축출 토큰의 색인(장벽)이 남아 있다');
  assert.deepStrictEqual([owner(OTH[0]).uid, owner(OTH[0]).closed, owner(OTH[0]).sessionSeq, owner(OTH[0]).sessionId],
    [null, true, 1000, 'sessOther_0_x']);
  assert.ok((await notify('W')).includes(T), '새 세션 등록 뒤 정상 발송');
});

test('E4 다른 계정 전환 — 축출 뒤 O 가 새 세대로 T 등록 → W 의 옛·닫힌 세션 지연 등록 거절 · W 알림은 T 로 0', async (t) => {
  if (OLD) { t.skip(); return; }
  base();
  await evictT();
  const ro = await reg('O', T, S('sessO_T_0004', 4));
  assert.strictEqual(ro.accepted, true, '다른 계정의 새 세대 등록은 닫힌 장벽 위에서 정상 수락');
  assert.deepStrictEqual([owner(T).uid, owner(T).closed, owner(T).sessionSeq], ['O', false, 4]);
  assert.strictEqual((await reg('W', T, W1)).accepted, false);
  assert.strictEqual((await reg('W', T, W2)).accepted, false);
  assert.strictEqual(owner(T).uid, 'O');
  assert.deepStrictEqual([arr('W').includes(T), arr('O').includes(T)], [false, true]);
  assert.ok(!(await notify('W')).includes(T), 'W 알림이 O 기기로 가지 않는다');
  assert.deepStrictEqual(await notify('O'), [T]);
  // W 의 늦은 해제(옛 세대)는 O 를 건드리지 않는다
  assert.strictEqual((await unreg('W', T, W2)).ownerRemoved, false);
  assert.deepStrictEqual([owner(T).uid, owner(T).closed], ['O', false]);
});

test('E5 현재 토큰 재등록 뒤 stale 정리 — 필터가 본 옛 foreign(닫힌 장벽)으로 늦게 정리해도 재등록된 T 는 남는다', async (t) => {
  if (OLD) { t.skip(); return; }
  base();
  await evictT();
  // 옛 APK 직접 쓰기 잔여처럼 배열에 T 가 남아 있던 순간 필터가 T 를 foreign(닫힘)으로 본 상황
  const staleForeign = [T];
  const r = await reg('W', T, S('sessW_T_0005', 5000)); // 정리 전에 T 기기가 새 세션으로 다시 등록
  assert.strictEqual(r.accepted, true);
  const snapArr = JSON.stringify(arr('W'));
  const snapOwner = JSON.stringify(owner(T));
  await X.srvDropForeignFcmTokens('W', staleForeign, T);
  assert.strictEqual(JSON.stringify(arr('W')), snapArr, '배열 무변경');
  assert.strictEqual(F.get('users/W').fcmToken, T, 'legacy 단일 필드 무변경');
  assert.strictEqual(JSON.stringify(owner(T)), snapOwner, '색인 무변경');
  // 대조: 재등록 없이 닫힌 장벽만 있으면 정리는 남은 사본을 지운다
  base();
  await evictT();
  F.put('users/W', Object.assign(F.get('users/W'), {fcmTokens: [...arr('W'), T], fcmToken: T}));
  await X.srvDropForeignFcmTokens('W', [T], T);
  assert.ok(!arr('W').includes(T));
  assert.strictEqual(F.get('users/W').fcmToken, undefined);
  assert.deepStrictEqual([owner(T).closed, owner(T).sessionSeq], [true, 2], '정리는 장벽을 지우지 않는다');
});

test('E6 최대 5 유지 · 장벽 누적 = 토큰당 문서 1(축출은 문서 수를 늘리지 않는다) · 매 단계 열린 주인 ≤ 5', async (t) => {
  if (OLD) { t.skip(); return; }
  base();
  const all = [T, ...OTH];
  let seq = 10;
  for (let round = 0; round < 3; round++) {
    for (const x of all) {
      const r = await reg('W', x, S('sessCyc_' + round + '_' + x.slice(4, 14).replace(/[^A-Za-z0-9_-]/g, '_'), ++seq));
      assert.strictEqual(r.accepted, true);
      assert.ok(arr('W').length <= 5, '배열 최대 5');
      const open = all.filter((y) => owner(y) && owner(y).uid === 'W' && owner(y).closed === false);
      assert.deepStrictEqual(open.sort(), [...arr('W')].sort(), '열린 주인 = 배열(≤5) · 축출분은 모두 닫힘');
    }
  }
  const docs = all.filter((y) => owner(y) !== undefined).length;
  assert.strictEqual(docs, all.length, '문서 수 = 등록된 서로 다른 토큰 수(8) — 반복 축출로 늘지 않는다');
  for (const y of all.filter((z) => !arr('W').includes(z))) {
    assert.deepStrictEqual([owner(y).uid, owner(y).closed], [null, true]);
    assert.ok(owner(y).sessionSeq > 10, '자기 마지막 세대 보존');
  }
});

test('E7 축출 대상 범위 — 다른 계정 소유 색인·색인 없는 옛 토큰은 축출 때 건드리지 않는다(문서 생성 0)', async (t) => {
  if (OLD) { t.skip(); return; }
  base();
  const LEG = tok('LEGACY0');
  const FOR = tok('FOREIGN0');
  await reg('O', FOR, S('sessO_FOR_01', 7));
  F.put('users/W', Object.assign(F.get('users/W'), {fcmTokens: [LEG, FOR]})); // 옛 직접 쓰기 잔여
  for (let i = 0; i < 4; i++) await reg('W', OTH[i], S('sessOther_' + i + '_y', 100 + i)); // 6개 → LEG 축출
  assert.ok(!arr('W').includes(LEG));
  assert.strictEqual(owner(LEG), undefined, '색인 없는 옛 토큰은 세대를 모르므로 장벽을 만들지 않는다');
  await reg('W', OTH[4], S('sessOther_4_y', 104)); // → FOR 축출
  assert.ok(!arr('W').includes(FOR));
  assert.deepStrictEqual([owner(FOR).uid, owner(FOR).closed, owner(FOR).sessionSeq], ['O', false, 7], '다른 계정 주인은 그대로');
  assert.ok(arr('O').includes(FOR));
});

test('E8 축출 뒤 늦은 해제 — 옛 세대 해제는 무변경 · 같은 세대 해제는 닫힘 유지 · 토큰 원문 로그 0', async (t) => {
  if (OLD) { t.skip(); return; }
  base();
  await evictT();
  const r1 = await unreg('W', T, W1);
  assert.strictEqual(r1.ownerRemoved, false);
  assert.deepStrictEqual([owner(T).uid, owner(T).closed, owner(T).sessionSeq], [null, true, 2]);
  const r2 = await unreg('W', T, W2);
  assert.strictEqual(r2.ownerRemoved, true);
  assert.deepStrictEqual([owner(T).uid, owner(T).closed, owner(T).sessionSeq, owner(T).sessionId], [null, true, 2, W2.sessionId]);
  assert.strictEqual((await reg('W', T, W2)).accepted, false);
  assert.strictEqual(arr('W').length, 5);
  await reg('W', T, W1);
  assert.ok(LOGS.length > 0, '로그가 있었다');
  assert.ok(!LOGS.some((l) => l.includes(T) || l.includes(key(T)) || OTH.some((o) => l.includes(o))), '토큰·해시 원문 0');
});
