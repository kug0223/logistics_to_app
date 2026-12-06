'use strict';
const {test} = require('node:test');
const assert = require('assert');
const fs = require('fs');
const path = require('path');
const {createFakeFirestore} = require('./consent_r4d_fakestore');
const {loadIndexClosure} = require('./auth_kakao_index_harness');
// [12-06 감사6] 알림 문서 모양 — 앱 알림함·푸시가 읽는 필드를 서버가 채운다.
//   NP-1 중간정산 반려 알림: title·body·userId·data.screen(예전: 없음 → 푸시 0건 · 빈 카드) · 기간 KST · 사유 포함
//   NP-2 알림 저장 공용 함수 2개가 isRead·userId 기본값을 채운다('모두 읽음' 질의가 isRead==false 로 찾음)
//   NP-3 받는 쪽 분류: 근로자에게 가는 스케줄 변경 요청 = personal · 연장 결과(관리자) = admin · 서버 전체 분류 값 ⊂ 앱이 아는 값
//   NP_EXPECT_OLD=1 이면 교정 전 원문에서 결함을 재현한다.
const OLD = process.env.NP_EXPECT_OLD === '1';
const RealDate = Date;
const NOW = RealDate.UTC(2026, 11, 6, 3, 0);
const KST = 9 * 3600000;
const kstMidnight = (y, m, d) => RealDate.UTC(y, m - 1, d) - KST;
class FakeDate extends RealDate {
  constructor(...a) { if (a.length === 0) super(NOW); else super(...a); }
  static now() { return NOW; }
}
class HttpsError extends Error {
  constructor(code, message, details) { super(message); this.code = code; this.details = details; }
}
const QCON = {};
for (const k of ['log', 'info', 'warn', 'error', 'debug']) QCON[k] = () => {};
const F = createFakeFirestore({now: () => NOW});
const {exports: X} = loadIndexClosure(['callableRejectInterimSettlement'],
  F, {HttpsError, console: QCON, Date: FakeDate});
const Ts = F.Ts;
const src = (p) => fs.readFileSync(path.join(__dirname, '..', 'src', p), 'utf8');
const docsOf = (col) => Object.entries(F.dump()).filter(([k]) => k.startsWith(col + '/') && k.split('/').length === 2);

test('NP-1 중간정산 반려 알림 본문', async () => {
  F.reset(); F.hooks.afterGet = null; F.hooks.beforeCommit = null;
  F.put('users/own1', {role: 'BUSINESS_ADMIN', accountStatus: 'active', name: '사장', businessId: 'b1'});
  F.put('businesses/b1', {name: '평택물류', ownerId: 'own1', adminIds: ['own1'], isApproved: true});
  F.put('interim_settlement_requests/r1', {businessId: 'b1', workerId: 'w1', businessName: '평택물류', status: 'PENDING',
    periodStart: new Ts(kstMidnight(2026, 12, 3)), periodEnd: new Ts(kstMidnight(2026, 12, 5))});
  await X.callableRejectInterimSettlement({data: {businessId: 'b1', requestId: 'r1', rejectReason: '근태 확인 필요'},
    auth: {uid: 'own1', token: {}}});
  const jobs = docsOf('notification_jobs');
  assert.strictEqual(jobs.length, 1);
  const p = jobs[0][1].payload;
  if (OLD) { assert.strictEqual(p.title, undefined, '음성 대조: 이전 원문은 title 없음'); return; }
  assert.strictEqual(p.userId, 'w1');
  assert.strictEqual(p.title, '중간정산 반려됨');
  assert.ok(p.body.includes('[평택물류] 12/3~12/5 '), p.body);
  assert.ok(p.body.includes('사유: 근태 확인 필요'), p.body);
  assert.strictEqual(p.data.screen, 'interimSettlement');
  assert.strictEqual(p.data.settlementRequestId, 'r1');
  assert.strictEqual(p.isRead, false);
});

test('NP-2 알림 저장 공용 함수가 기본값을 채운다', () => {
  const s = src('common/notify.ts');
  if (OLD) { assert.ok(!s.includes('srvNotificationWithDefaults'), '음성 대조'); return; }
  assert.ok(/return \{isRead: false, userId: recipientUid, \.\.\.payload\};/.test(s));
  assert.strictEqual((s.match(/ {2}payload = srvNotificationWithDefaults\(recipientUid, payload\);/g) || []).length, 2, 'WithId·InTx 둘 다');
  // 쓰기 직전에 채운다 — 기본값 대입이 tx.create / tx.set 보다 앞.
  const a = s.indexOf('async function srvPersistNotificationWithId(');
  assert.ok(s.indexOf('payload = srvNotificationWithDefaults', a) < s.indexOf('tx.create(ref, payload);', a));
  const b = s.indexOf('function srvPersistNotificationInTx(');
  assert.ok(s.indexOf('payload = srvNotificationWithDefaults', b) < s.indexOf('tx.set(', b));
});

test('NP-3 받는 쪽 분류', () => {
  const sc = src('application/schedule_change.ts');
  const rn = src('contract/renewal.ts');
  if (OLD) { assert.ok(rn.includes('category: "business"'), '음성 대조: 앱이 모르는 분류 값'); return; }
  const i = sc.indexOf('type: "scheduleChangeRequest",');
  assert.ok(i > 0 && sc.slice(i, i + 200).includes('category: "personal"'));
  assert.ok(rn.includes('category: "admin"'));
  // 서버 전체 — 앱 NotificationCategory 가 아는 값만.
  const walk = (d) => fs.readdirSync(d, {withFileTypes: true}).flatMap((e) =>
    e.isDirectory() ? walk(path.join(d, e.name)) : (e.name.endsWith('.ts') ? [path.join(d, e.name)] : []));
  const bad = [];
  for (const f of walk(path.join(__dirname, '..', 'src'))) {
    for (const m of fs.readFileSync(f, 'utf8').matchAll(/\bcategory: "([a-zA-Z]+)"/g)) {
      if (!['personal', 'admin', 'system'].includes(m[1])) bad.push(`${path.basename(f)}:${m[1]}`);
    }
  }
  assert.deepStrictEqual(bad, []);
});
