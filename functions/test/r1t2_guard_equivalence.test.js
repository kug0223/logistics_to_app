'use strict';
/**
 * [R1-T2 · 2026-12-04] auth·business·read_bundle·stats 손 인가·KST → 장치 옮김의 같은-답 시험.
 *
 *   S1 requireSuperAdmin(uid, msg[, {missingMessage}]) = 옮기기 전 손 코드 3꼴과 같은 답
 *      (a) `snap.data()?.role !== "SUPER_ADMIN"` → permission-denied(msg)
 *      (b) `if (!snap.exists) throw not-found(M)` 다음 (a) — business/lifecycle 2곳
 *      돌려주는 값 = snap.data()(뒤에서 쓰던 값과 같다)
 *   S2 isSuperAdmin(data) = `data?.role === "SUPER_ADMIN"`
 *   R1 소유자만 확인 `bizData.ownerId !== uid` = `srvBizRelationOf(uid, 비슈퍼 callerData | undefined, bizData) !== "owner"`
 *      (슈퍼관리자 분기 안쪽 · callerData 없이 부르는 곳)
 *   R2 `isSuper || ownerId === uid` = rel ∈ {superAdmin, owner}
 *   R3 `adminIds.includes(uid) || ownerId === uid`(비슈퍼 분기 안) = rel !== null
 *   T1 stats/reviews 대기 리뷰 창(어제 23:59:59.999 · 14일 전 00:00 KST) = 옛 식(UTC 런타임) — kstDayStartMs 로
 *   T2 kstWall(t).{year,month,hour,weekday} = 옛 `new Date(t + 9h).getUTC…()`
 *   T3 kstYmdStartMs(y, 월(1부터) − 1 | 월, 1) = 옛 `Date.UTC(y, getUTCMonth() − 1 | getUTCMonth(), 1) - 9h`(지난달·이번 달 1일)
 *   T4 kstDayStartMs(t) = 옛 `Date.UTC(KST 연·월·일) - 9h`(read_bundle/admin_home 자정)
 */
const {test} = require('node:test');
const assert = require('assert');
const {createFakeFirestore} = require('./consent_r4d_fakestore');
const {loadIndexClosure} = require('./auth_kakao_index_harness');

const NOW = Date.UTC(2026, 11, 4, 3, 0);
class HttpsError extends Error {
  constructor(code, message, details) { super(message); this.code = code; this.details = details; }
}
const QCON = {};
for (const k of ['log', 'info', 'warn', 'error', 'debug']) QCON[k] = () => {};
const F = createFakeFirestore({now: () => NOW});
const {exports: X} = loadIndexClosure(
  ['isSuperAdmin', 'requireSuperAdmin', 'srvBizRelationOf', 'kstDayStartMs', 'kstWall', 'kstYmdStartMs'],
  F, {HttpsError, console: QCON});

const KST = 9 * 60 * 60 * 1000;
const DAY = 24 * 60 * 60 * 1000;

/** @return {Promise<string>} '값 JSON' 또는 '코드:문구' */
async function outcome(fn) {
  try {
    return 'ok:' + JSON.stringify((await fn()) ?? null);
  } catch (e) {
    return `${e.code || 'Error'}:${e.message}`;
  }
}

const USERS = {
  sa: {role: 'SUPER_ADMIN', name: 's'},
  biz: {role: 'BUSINESS_ADMIN'},
  user: {role: 'USER'},
  lower: {role: 'super_admin'},
  noRole: {name: 'x'},
  empty: {},
};
function seed() {
  F.reset();
  for (const [u, d] of Object.entries(USERS)) F.put(`users/${u}`, d);
}
const UIDS = [...Object.keys(USERS), 'ghost'];

test('S1 requireSuperAdmin = 손 코드 두 꼴과 같은 답(값 포함)', async () => {
  seed();
  const db = F.db;
  const oldA = async (uid, msg) => {
    const snap = await db.collection('users').doc(uid).get();
    if (snap.data()?.role !== 'SUPER_ADMIN') throw new HttpsError('permission-denied', msg);
    return snap.data();
  };
  const oldB = async (uid, msg, missing) => {
    const snap = await db.collection('users').doc(uid).get();
    if (!snap.exists) throw new HttpsError('not-found', missing);
    if (snap.data()?.role !== 'SUPER_ADMIN') throw new HttpsError('permission-denied', msg);
    return snap.data();
  };
  let n = 0;
  for (const uid of UIDS) {
    const a = await outcome(() => oldA(uid, '슈퍼관리자만 실행할 수 있습니다.'));
    const b = await outcome(() => X.requireSuperAdmin(uid, '슈퍼관리자만 실행할 수 있습니다.'));
    assert.strictEqual(b, a, uid);
    const c = await outcome(() => oldB(uid, '권한 없음', '호출자 정보를 찾을 수 없습니다.'));
    const d = await outcome(() => X.requireSuperAdmin(uid, '권한 없음', {missingMessage: '호출자 정보를 찾을 수 없습니다.'}));
    assert.strictEqual(d, c, uid);
    n += 2;
  }
  assert.strictEqual(n, UIDS.length * 2);
  assert.strictEqual(await outcome(() => X.requireSuperAdmin('ghost', 'm', {missingMessage: 'M'})), 'not-found:M');
  assert.strictEqual(await outcome(() => X.requireSuperAdmin('ghost', 'm')), 'permission-denied:m');
});

test('S2 isSuperAdmin = role === "SUPER_ADMIN"', () => {
  for (const d of [undefined, null, {}, ...Object.values(USERS), {role: ['SUPER_ADMIN']}]) {
    assert.strictEqual(X.isSuperAdmin(d), d?.role === 'SUPER_ADMIN', JSON.stringify(d));
  }
});

// 사업장 × 호출자 매트릭스
const BIZS = [
  undefined, {}, {ownerId: 'u1'}, {ownerId: 'u2'}, {ownerId: 'u1', adminIds: ['u1']}, {ownerId: 'u2', adminIds: ['u1']},
  {adminIds: ['u1']}, {ownerId: 'u2', adminIds: []}, {ownerId: null, adminIds: ['u2']},
];
const CALLERS = [undefined, {}, {role: 'USER'}, {role: 'BUSINESS_ADMIN'}, {role: 'SUPER_ADMIN'}];

test('R1·R2·R3 소유자/관계 확인 = srvBizRelationOf 비교(매트릭스)', () => {
  let cells = 0;
  for (const uid of ['u1', 'u2', 'u3']) {
    for (const biz of BIZS) {
      for (const caller of CALLERS) {
        const isSuper = caller?.role === 'SUPER_ADMIN';
        const rel = X.srvBizRelationOf(uid, caller, biz);
        // R2 (어디서든)
        assert.strictEqual(rel === 'superAdmin' || rel === 'owner', isSuper || biz?.ownerId === uid);
        if (!isSuper) {
          // R1 — 슈퍼관리자 분기 안쪽
          assert.strictEqual(rel !== 'owner', biz?.ownerId !== uid);
          // R3
          const adminIds = biz?.adminIds ?? [];
          assert.strictEqual(rel !== null, adminIds.includes(uid) || biz?.ownerId === uid);
        }
        cells++;
      }
      // R1 — callerData 없이 부르는 곳(lifecycle 운영 종료)
      assert.strictEqual(X.srvBizRelationOf(uid, undefined, biz) !== 'owner', biz?.ownerId !== uid);
    }
  }
  assert.strictEqual(cells, 3 * BIZS.length * CALLERS.length);
});

/** 결정적 표본 시각(2000–2040 · 경계 포함). */
function samples() {
  const out = [];
  let x = 12345;
  for (let i = 0; i < 3000; i++) {
    x = (x * 1103515245 + 12345) % 2147483648;
    out.push(Date.UTC(2000, 0, 1) + (x / 2147483648) * 40 * 365 * DAY);
  }
  for (const [y, m, d] of [[2026, 0, 1], [2026, 11, 31], [2024, 1, 29], [2025, 2, 1], [2026, 5, 30]]) {
    const mid = Date.UTC(y, m, d) - KST;
    out.push(mid - 1, mid, mid + 1);
  }
  return out.map(Math.floor);
}

test('T1 대기 리뷰 창 = 옛 식(UTC 런타임 · setDate/setHours = UTC 성분)', () => {
  for (const t of samples()) {
    const nowKST = new Date(t + KST);
    const endK = new Date(nowKST); endK.setUTCDate(endK.getUTCDate() - 1); endK.setUTCHours(23, 59, 59, 999);
    const startK = new Date(nowKST); startK.setUTCDate(startK.getUTCDate() - 14); startK.setUTCHours(0, 0, 0, 0);
    const today = X.kstDayStartMs(t);
    assert.strictEqual(today - 1, endK.getTime() - KST, String(t));
    assert.strictEqual(today - 14 * DAY, startK.getTime() - KST, String(t));
  }
});

test('T2·T3 kstWall · kstYmdStartMs = 옛 +9h getUTC… · Date.UTC − 9h', () => {
  for (const t of samples()) {
    const k = new Date(t + KST);
    const w = X.kstWall(t);
    assert.deepStrictEqual([w.year, w.month, w.hour, w.weekday],
      [k.getUTCFullYear(), k.getUTCMonth() + 1, k.getUTCHours(), k.getUTCDay()], String(t));
    assert.strictEqual(X.kstWall(new Date(t)).year, w.year);
    // stats/reviews 배지: 옛 kstMonth = getUTCMonth()(0부터) · 새 month = 1부터
    const kstYear = k.getUTCFullYear(); const kstMonth = k.getUTCMonth();
    assert.strictEqual(X.kstYmdStartMs(w.year, w.month - 1, 1), Date.UTC(kstYear, kstMonth - 1, 1) - KST); // 지난달 1일
    assert.strictEqual(X.kstYmdStartMs(w.year, w.month, 1), Date.UTC(kstYear, kstMonth, 1) - KST); // 이번 달 1일
  }
});

test('T4 read_bundle 자정 = 옛 Date.UTC(KST 연·월·일) − 9h', () => {
  for (const t of samples()) {
    const k = new Date(t + KST);
    assert.strictEqual(X.kstDayStartMs(t), Date.UTC(k.getUTCFullYear(), k.getUTCMonth(), k.getUTCDate()) - KST, String(t));
    assert.strictEqual(X.kstDayStartMs({toMillis: () => t}), X.kstDayStartMs(t));
  }
});
