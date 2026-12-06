'use strict';
const {test} = require('node:test');
const assert = require('assert');
const {createFakeFirestore} = require('./consent_r4d_fakestore');
const {loadIndexClosure} = require('./auth_kakao_index_harness');
// [12-06 감사4] 사업장·멤버 서버 판정이 화면과 같게.
//   BMG-1 운영 종료 사업장의 서브관리자 초대 수락 거절(BUSINESS_CLOSED · 멤버 행·subAdminBusinessIds 0)
//   BMG-2 열린 사업장 초대 수락은 그대로 된다(대조)
//   BMG-3 옛 필드(subAdminOf)만 가진 서브관리자 탈퇴 — 멤버 행·옛 필드 정리
//   BMG-4 canManageTo 서브관리자의 일반 사업장 사진 삭제 허용 · 사업자등록증 경로는 거절 · 권한 없으면 거절
//   AUDIT4_EXPECT_OLD=1 이면 교정 전 원문에서 결함을 재현한다.
const OLD = process.env.AUDIT4_EXPECT_OLD === '1';
const RealDate = Date;
const NOW = RealDate.UTC(2026, 11, 6, 3, 0);
class FakeDate extends RealDate {
  constructor(...a) { if (a.length === 0) super(NOW); else super(...a); }
  static now() { return NOW; }
}
class HttpsError extends Error {
  constructor(code, message, details) { super(message); this.code = code; this.details = details; }
}
const Q = {}; for (const k of ['log', 'info', 'warn', 'error', 'debug']) Q[k] = () => {};
const F = createFakeFirestore({now: () => NOW});
const {exports: X} = loadIndexClosure(['callableAcceptInvitation', 'callableLeaveAsSubAdmin', 'callableDeleteBusinessImage'],
  F, {HttpsError, console: Q, Date: FakeDate});
const STORE_DEL = [];
F.admin.storage = () => ({bucket: () => ({name: 'bk', file: (p) => ({
  exists: async () => [true], delete: async () => { STORE_DEL.push(p); },
})})});
const Ts = F.Ts;
const go = async (fn, data, uid) => {
  try { return {ok: true, r: await fn({data, auth: {uid, token: {}}})}; } catch (e) { return {ok: false, e}; }
};
const url = (p) => `https://firebasestorage.googleapis.com/v0/b/bk/o/${encodeURIComponent(p)}?alt=media&token=t`;

function base(closed) {
  F.reset(); STORE_DEL.length = 0;
  F.put('users/own1', {role: 'BUSINESS_ADMIN', accountStatus: 'active', name: '사장'});
  F.put('users/s1', {role: 'USER', accountStatus: 'active', name: '서브', phone: '010'});
  F.put('businesses/b1', {name: '평택', ownerId: 'own1', adminIds: ['own1'], isApproved: true,
    ...(closed ? {deactivatedAt: new Ts(NOW - 3600000)} : {})});
  F.put('member_invitations/i1', {businessId: 'b1', businessName: '평택', targetUid: 's1', targetName: '서브', invitedBy: 'own1',
    status: 'pending', createdAt: new Ts(NOW - 3600000), permissions: {canManageTo: true}});
}

test('BMG-1 운영 종료 사업장 초대 수락 거절', async () => {
  base(true);
  const o = await go(X.callableAcceptInvitation, {invitationId: 'i1'}, 's1');
  if (OLD) { assert.ok(o.ok, '음성 대조: 이전 원문은 수락된다'); return; }
  assert.ok(!o.ok);
  assert.strictEqual(o.e.code, 'failed-precondition');
  assert.strictEqual(o.e.details && o.e.details.code, 'BUSINESS_CLOSED');
  assert.strictEqual(F.has('businesses/b1/members/s1'), false);
  assert.strictEqual(F.get('member_invitations/i1').status, 'pending');
});

test('BMG-2 열린 사업장 초대 수락은 그대로', async () => {
  base(false);
  const o = await go(X.callableAcceptInvitation, {invitationId: 'i1'}, 's1');
  assert.ok(o.ok, o.e && o.e.message);
  assert.strictEqual(F.has('businesses/b1/members/s1'), true);
});

test('BMG-3 옛 필드만 가진 서브관리자 탈퇴', async () => {
  base(false);
  F.put('users/s1', {role: 'USER', accountStatus: 'active', name: '서브', subAdminOf: 'b1'});
  F.put('businesses/b1/members/s1', {uid: 's1', permissions: {canManageTo: true}});
  const o = await go(X.callableLeaveAsSubAdmin, {businessId: 'b1'}, 's1');
  assert.ok(o.ok, o.e && o.e.message);
  if (OLD) { assert.strictEqual(F.get('users/s1').subAdminOf, 'b1', '음성 대조: 이전 원문은 그대로 둔다'); return; }
  assert.strictEqual(F.get('users/s1').subAdminOf, undefined);
  assert.strictEqual(F.has('businesses/b1/members/s1'), false);
});

test('BMG-4 서브관리자 사진 삭제 = 올리기 권한과 같은 경계', async () => {
  base(false);
  F.put('users/s1', {role: 'USER', accountStatus: 'active', name: '서브', subAdminBusinessIds: ['b1']});
  F.put('businesses/b1/members/s1', {uid: 's1', permissions: {canManageTo: true}});
  const o = await go(X.callableDeleteBusinessImage, {imageUrl: url('businesses/b1/wt_1.jpg')}, 's1');
  if (OLD) { assert.ok(!o.ok, '음성 대조: 이전 원문은 서브관리자를 거절'); return; }
  assert.ok(o.ok, o.e && o.e.message);
  assert.deepStrictEqual(STORE_DEL, ['businesses/b1/wt_1.jpg']);
  const lic = await go(X.callableDeleteBusinessImage, {imageUrl: url('businesses/b1/license/a.jpg')}, 's1');
  assert.ok(!lic.ok, '사업자등록증은 소유자·공동관리자만');
  F.put('businesses/b1/members/s1', {uid: 's1', permissions: {canManageTo: false}});
  const no = await go(X.callableDeleteBusinessImage, {imageUrl: url('businesses/b1/wt_2.jpg')}, 's1');
  assert.ok(!no.ok, '권한 없으면 거절');
  assert.strictEqual(STORE_DEL.length, 1);
});
