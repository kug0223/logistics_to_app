'use strict';
/**
 * [BUNDLE1 · 2026-12-02] 관리자 홈 묶음 callable(callableGetAdminHomeBundle) + 근로자 묶음 pendingContracts 섹션.
 *
 *   A index.ts 원문 폐포(auth_kakao_index_harness.loadIndexClosure) + 가짜 저장소 — 네트워크·실제 Firestore 0.
 *   AHB-01 섹션 parity: 각 섹션 = 같은 auth·같은 인자의 기존 endpoint 응답(성공이면 data 동일 · 실패면 같은 code).
 *   AHB-02 하위 관리자 권한별 섹션 — 기존 endpoint 와 같은 거절(섹션 단위) · 허용 섹션은 성공.
 *   AHB-03 부분 실패 — 실패 섹션만 ok:false(data 없음) · 나머지 성공 · 사업장별 독립.
 *   AHB-04 인가·입력 검증 — 미인증 · 남의 사업장 id · 형식 오류 · 날짜 창.
 *   AHB-05 fence 1회 · 읽기 전용(쓰기 0) · 요청 섹션만.
 *   AHB-06 원자료 섹션(사업장 · 준비 · 템플릿 · 근무시간 · flex 슬롯)이 앱이 직접 읽던 문서와 같다.
 *   WHB-P1 근로자 묶음 pendingContracts = getMyContracts{pending_worker, 50} 응답 그대로.
 */
process.env.TZ = 'UTC';
const {test} = require('node:test');
const assert = require('assert');
const {createFakeFirestore} = require('./consent_r4d_fakestore');
const {loadIndexClosure} = require('./auth_kakao_index_harness');

const RealDate = Date;
const H = 3600 * 1000; const DAY = 24 * H; const KST = 9 * H;
const kstMid = (y, m, d) => RealDate.UTC(y, m - 1, d) - KST;
const NOW = kstMid(2026, 12, 2) + 10 * H;
class FakeDate extends RealDate {
  constructor(...a) { if (a.length === 0) super(NOW); else super(...a); }
  static now() { return NOW; }
}
class HttpsError extends Error {
  constructor(code, message, details) { super(message); this.code = code; this.details = details; }
}
const LOGS = [];
const QCON = {};
for (const k of ['log', 'info', 'warn', 'error', 'debug']) QCON[k] = (...a) => LOGS.push(a.map(String).join(' '));
const F = createFakeFirestore({now: () => NOW});
const Ts = F.Ts;
const ROOTS = [
  'callableGetAdminHomeBundle', 'callableGetAdminHomeSummary', 'callableGetStaffingReadiness',
  'callableGetDayStaffingDetail', 'callableGetAdminAttendances', 'callableGetApplicationsByBiz',
  'callableGetAdminTOs', 'callableGetEmployerSealReadiness', 'callableGetLegalReadiness',
  'callableGetWorkerHomeBundle', 'getMyContracts',
];
const {exports: X, info} = loadIndexClosure(ROOTS, F, {HttpsError, console: QCON, Date: FakeDate});
console.log('[폐포] ' + info);
const call = (fn, data, uid) => fn({data, auth: uid ? {uid, token: {}} : undefined});
const D0 = kstMid(2026, 12, 2);
const D1 = D0 + DAY;

function seed() {
  F.reset();
  F.put('app_settings/legal_terms', {items: []});
  F.put('users/o1', {role: 'BUSINESS_ADMIN', accountStatus: 'active', name: '사장', managedBusinessIds: ['b1', 'b2'],
    sealBase64: 'SEAL', businessLicenseImagePath: 'users/o1/license.png'});
  F.put('users/s1', {role: 'USER', accountStatus: 'active', name: '부관리', subAdminBusinessIds: ['b1']});
  F.put('users/x1', {role: 'BUSINESS_ADMIN', accountStatus: 'active', name: '남', managedBusinessIds: ['b9']});
  F.put('users/w1', {role: 'USER', accountStatus: 'active', name: '근로자'});
  F.put('businesses/b1', {ownerId: 'o1', adminIds: [], name: '가게1', isApproved: true, approvalStatus: 'approved',
    businessLicenseImageUrl: '', createdAt: new Ts(NOW - 30 * DAY)});
  F.put('businesses/b2', {ownerId: 'o1', adminIds: [], name: '가게2', isApproved: true, createdAt: new Ts(NOW - 20 * DAY)});
  F.put('businesses/b9', {ownerId: 'x1', adminIds: [], name: '남의가게', isApproved: true});
  F.put('businesses/b1/members/s1', {permissions: {canManageWorkers: true, canManageTo: false, canManageWage: false}});
  F.put('businesses/b1/workTypes/wt1', {name: '포장', isActive: true, displayOrder: 1});
  F.put('businesses/b1/workTypes/wt2', {name: '꺼짐', isActive: false, displayOrder: 2});
  F.put('businesses/b1/contract_templates/ct1', {templateType: 'daily', createdAt: new Ts(NOW - DAY), name: 'A', articles: []});
  F.put('businesses/b1/contract_templates/ct2', {templateType: 'outsource', createdAt: new Ts(NOW - 2 * DAY)});
  F.put('businesses/b1/contract_templates/ct3', {templateType: 'period'}); // createdAt 결측 → 앱 해석이 버린다
  F.put('tos/t1', {businessId: 'b1', type: 'flex', status: 'ACTIVE', isPublished: true, title: '공고1',
    createdAt: new Ts(NOW - 3 * DAY), workDetails: [{workType: '포장', startTime: '09:00', endTime: '18:00', wage: 10030}]});
  F.put('tos/t1/slots/s1', {date: new Ts(D0), workDetails: [{wdId: 'wd1', workType: '포장', startTime: '09:00:00', endTime: '18:00:00', wage: 11000, requiredCount: 3}],
    workDetailCounts: {wd1: {requiredCount: 3, confirmedCount: 1}}});
  F.put('tos/t1/slots/s2', {date: new Ts(D0 + DAY)});
  F.put('tos/t2', {businessId: 'b2', type: 'short', status: 'ACTIVE', createdAt: new Ts(NOW - DAY), workDetails: []});
  F.put('applications/a1', {uid: 'w1', businessId: 'b1', toId: 't1', slotId: 's1', status: 'CONFIRMED', type: 'flex',
    workDate: new Ts(D0), startTime: '09:00', endTime: '18:00', workType: '포장', appliedAt: new Ts(NOW - 2 * DAY)});
  F.put('applications/a2', {uid: 'w1', businessId: 'b1', toId: 't1', slotId: 's1', status: 'PENDING', type: 'flex',
    workDate: new Ts(D0), appliedAt: new Ts(NOW - DAY)});
  F.put('applications/a3', {uid: 'w1', businessId: 'b2', toId: 't2', status: 'CONFIRMED', type: 'short',
    workDate: new Ts(D0 + 5 * H), appliedAt: new Ts(NOW - DAY)});
  F.put('attendance/a1_20261202', {applicationId: 'a1', userId: 'w1', businessId: 'b1', workDate: new Ts(D0),
    checkInAt: new Ts(D0 + 9 * H), status: 'present'});
  F.put('employment_contracts/c1', {workerId: 'w1', status: 'pending_worker', createdAt: new Ts(NOW - H)});
  F.put('employment_contracts/c2', {workerId: 'w1', status: 'active', createdAt: new Ts(NOW - 2 * H)});
}

const ALL = ['summary', 'staffing', 'businesses', 'units', 'attendance', 'readiness', 'adminTOs', 'legalReadiness'];
const req = (o = {}) => Object.assign({generation: 'g1', sections: ALL, businessIds: ['b1', 'b2'],
  adminTOsBusinessIds: ['b1', 'b2'], dayStartMs: D0, dayEndMs: D1}, o);

/** 섹션 r 이 기존 endpoint 호출 f 와 같은가 — 성공이면 data 동일, 실패면 같은 code. @return {boolean} 성공 여부 */
async function same(r, f, label) {
  let v; let err;
  try { v = await f(); } catch (e) { err = e; }
  if (err) {
    assert.strictEqual(r.ok, false, `${label}: 개별 호출은 실패(${err.code}) — 묶음도 실패여야`);
    assert.strictEqual(r.code, err.code || 'internal', label);
    assert.ok(!('data' in r), label);
    return false;
  }
  assert.strictEqual(r.ok, true, `${label}: 개별 호출 성공 — 묶음도 성공이어야 (${r.code})`);
  assert.deepStrictEqual(r.data, v, label);
  return true;
}

async function pagedApps(uid, params) {
  const out = [];
  let cursor;
  for (;;) {
    const r = await call(X.callableGetApplicationsByBiz, Object.assign({}, params, cursor ? {startAfterDocId: cursor} : {}), uid);
    out.push(...(r.applications || []));
    if (r.hasMore !== true || !r.lastDocId) return out;
    cursor = r.lastDocId;
  }
}

test('AHB-01 소유자 — 모든 섹션이 기존 endpoint 응답과 같다(parity) · 사업장별 · 세대 echo', async () => {
  seed();
  const b = await call(X.callableGetAdminHomeBundle, req(), 'o1');
  assert.strictEqual(b.version, 1);
  assert.strictEqual(b.uid, 'o1');
  assert.strictEqual(b.generation, 'g1');
  assert.strictEqual(b.dayStartMs, D0);
  const S = b.sections;
  const okSummary = await same(S.summary, () => call(X.callableGetAdminHomeSummary, {}, 'o1'), 'summary');
  const okStaff = await same(S.staffing, () => call(X.callableGetStaffingReadiness, {}, 'o1'), 'staffing');
  await same(S.legalReadiness, () => call(X.callableGetLegalReadiness, {}, 'o1'), 'legal');
  const okTos = await same({ok: S.adminTOs.ok, code: S.adminTOs.code,
    ...(S.adminTOs.ok ? {data: (({flexSlots, ...rest}) => rest)(S.adminTOs.data)} : {})},
  () => call(X.callableGetAdminTOs, {activeOnly: false, closedOnly: false, businessIds: ['b1', 'b2']}, 'o1'), 'adminTOs');
  assert.ok(okSummary && okStaff && okTos, '핵심 섹션은 실제 성공(빈 parity 방지)');
  assert.deepStrictEqual(Object.keys(b.sections.perBusiness).sort(), ['b1', 'b2']);
  let okUnits = 0; let okAtt = 0;
  for (const id of ['b1', 'b2']) {
    const P = b.sections.perBusiness[id];
    if (await same(P.units, () => call(X.callableGetDayStaffingDetail, {businessId: id, dateMs: D0}, 'o1'), `units:${id}`)) okUnits++;
    if (await same(P.attendance, () => call(X.callableGetAdminAttendances, {businessId: id, startMs: D0, endMs: D1}, 'o1'), `att:${id}`)) okAtt++;
    await same(P.roster, async () => ({
      short: await pagedApps('o1', {businessId: id, workDateGteMs: D0, workDateLtMs: D1, purpose: 'workerOperation', limit: 2000}),
      long: await pagedApps('o1', {businessId: id, workEndDateGteMs: D0, purpose: 'workerOperation', limit: 2000}),
    }), `roster:${id}`);
  }
  assert.strictEqual(okUnits, 2);
  assert.strictEqual(okAtt, 2);
  const r1 = b.sections.perBusiness.b1.roster.data.short.map((a) => a.id).sort();
  assert.ok(r1.includes('a1'), '오늘 확정자가 명단 원자료에 있다');
  assert.ok(b.sections.perBusiness.b1.attendance.data.items.some((x) => x.id === 'a1_20261202'));
});

test('AHB-02 하위 관리자(인력 권한만) — 섹션별 거절이 기존 endpoint 와 같다 · 허용 섹션은 성공', async () => {
  seed();
  const b = await call(X.callableGetAdminHomeBundle, req({businessIds: ['b1'], adminTOsBusinessIds: ['b1'],
    selectedBusinessId: 'b1'}), 's1');
  const S = b.sections;
  await same(S.summary, () => call(X.callableGetAdminHomeSummary, {selectedBusinessId: 'b1'}, 's1'), 'summary');
  await same(S.staffing, () => call(X.callableGetStaffingReadiness, {selectedBusinessId: 'b1'}, 's1'), 'staffing');
  const P = S.perBusiness.b1;
  await same(P.units, () => call(X.callableGetDayStaffingDetail, {businessId: 'b1', dateMs: D0}, 's1'), 'units');
  await same(P.attendance, () => call(X.callableGetAdminAttendances, {businessId: 'b1', startMs: D0, endMs: D1}, 's1'), 'att');
  assert.strictEqual(S.adminTOs.ok, false, '공고 목록은 canManageTo — 기존 endpoint 처럼 거절');
  await assert.rejects(call(X.callableGetAdminTOs, {activeOnly: false, closedOnly: false, businessIds: ['b1']}, 's1'),
    (e) => e.code === S.adminTOs.code);
  assert.strictEqual(P.readiness.ok, false);
  assert.strictEqual(P.readiness.code, 'permission-denied', '앱 gate 와 같은 경계(canManageTo)');
  assert.strictEqual(P.templates.code, 'permission-denied');
  assert.strictEqual(P.roster.ok, true, '확정 명단(workerOperation = canManageWorkers)은 허용');
  assert.strictEqual(b.partial, true);
  // 남의 사업장 id 는 사업장 섹션 거절 + 사업장별 0
  const b2 = await call(X.callableGetAdminHomeBundle, req({businessIds: ['b1', 'b2']}), 's1');
  assert.strictEqual(b2.sections.businesses.code, 'permission-denied');
  assert.deepStrictEqual(b2.sections.perBusiness, {});
});

test('AHB-03 부분 실패 — 실패 섹션만 ok:false(data 없음) · 나머지·다른 사업장은 성공', async () => {
  seed();
  F.hooks.afterGet = (p) => { if (p === 'app_settings/legal_terms') throw new Error('synthetic'); };
  const b = await call(X.callableGetAdminHomeBundle, req({sections: ['legalReadiness', 'businesses', 'units']}), 'o1');
  F.hooks.afterGet = null;
  assert.deepStrictEqual(b.sections.legalReadiness, {ok: false, code: 'internal'});
  assert.strictEqual(b.sections.businesses.ok, true);
  assert.strictEqual(b.partial, true);
  assert.ok(LOGS.some((l) => l.includes('[adminHomeBundle] legalReadiness 실패')));
  // 사업장 하나의 회차 조회만 실패
  seed();
  F.hooks.afterQuery = (cp) => {
    if (cp === 'businesses/b2/contract_templates' || cp === 'businesses/b2/workTypes') throw new Error('synthetic b2');
  };
  const c = await call(X.callableGetAdminHomeBundle, req({sections: ['businesses', 'units', 'attendance', 'readiness']}), 'o1');
  F.hooks.afterQuery = null;
  assert.deepStrictEqual(c.sections.perBusiness.b2.templates, {ok: false, code: 'internal'}, '템플릿 읽기 실패 = 그 사업장 섹션 실패');
  assert.deepStrictEqual(c.sections.perBusiness.b2.readiness.data.workTypes, {ok: false},
    '업무 읽기 실패 = 모름 표지(앱 workTypesUnknown) — 0개로 접지 않는다');
  assert.strictEqual(c.sections.perBusiness.b1.units.ok, true);
  assert.strictEqual(c.sections.perBusiness.b1.attendance.ok, true);
  assert.ok(Object.values(c.sections.perBusiness.b1).every((r) => r.ok), 'b1 은 b2 실패에 끌려가지 않는다');
  assert.ok(Object.values(c.sections.perBusiness.b2).some((r) => r.ok === false && !('data' in r)), 'b2 는 섹션 실패로 말한다');
});

test('AHB-04 인가·입력 검증 — 미인증 · 형식 · 날짜 창 · 섹션 허용 목록', async () => {
  seed();
  await assert.rejects(call(X.callableGetAdminHomeBundle, req(), null), (e) => e.code === 'unauthenticated');
  const bad = [
    {sections: []}, {sections: ['summary', 'summary']}, {sections: ['bogus']}, {sections: 'summary'},
    {businessIds: ['a/b']}, {businessIds: Array.from({length: 31}, (_, i) => 'b' + i)}, {businessIds: ['b1', 'b1']},
    {dayStartMs: D0, dayEndMs: D0}, {dayStartMs: D0 - 10 * DAY, dayEndMs: D0 - 9 * DAY}, {dayStartMs: 'x'},
    {dayEndMs: D0 + 30 * H}, {generation: 'x'.repeat(65)}, {selectedBusinessId: 5},
  ];
  for (const o of bad) {
    await assert.rejects(call(X.callableGetAdminHomeBundle, req(o), 'o1'), (e) => e.code === 'invalid-argument', JSON.stringify(o));
  }
  await assert.rejects(call(X.callableGetAdminHomeBundle, [1], 'o1'), (e) => e.code === 'invalid-argument');
  // 날짜가 필요 없는 섹션만이면 날짜 없이도 된다
  const b = await call(X.callableGetAdminHomeBundle, {sections: ['summary']}, 'o1');
  assert.deepStrictEqual(Object.keys(b.sections).sort(), ['perBusiness', 'summary']);
  // 남의 사업장
  const x = await call(X.callableGetAdminHomeBundle, req({businessIds: ['b9'], sections: ['businesses', 'units']}), 'o1');
  assert.strictEqual(x.sections.businesses.code, 'permission-denied');
});

test('AHB-05 fence 1회 · 쓰기 0 · 요청 섹션만 · 탈퇴 중이면 업무 읽기 0', async () => {
  seed();
  F.clearLog();
  const b = await call(X.callableGetAdminHomeBundle, req(), 'o1');
  assert.strictEqual(F.W.reads.filter((r) => r.path && r.path.startsWith('account_deletion_tombstones/')).length, 1);
  assert.strictEqual(F.W.commits.length + F.W.direct.length, 0, '읽기 전용');
  assert.ok(b.sections.workDetailTimes.ok);
  F.clearLog();
  const s = await call(X.callableGetAdminHomeBundle, {sections: ['staffing']}, 'o1');
  assert.deepStrictEqual(Object.keys(s.sections).sort(), ['perBusiness', 'staffing']);
  F.put('account_deletion_tombstones/o1', {uid: 'o1'});
  F.clearLog();
  await assert.rejects(call(X.callableGetAdminHomeBundle, req(), 'o1'),
    (e) => e.details && e.details.reason === 'ACCOUNT_DELETION_IN_PROGRESS');
  assert.deepStrictEqual(F.W.reads.map((r) => r.path), ['account_deletion_tombstones/o1']);
});

test('AHB-06 원자료 섹션 — 사업장 문서 · 공고 준비 · 템플릿 · 근무시간 · flex 슬롯', async () => {
  seed();
  const b = await call(X.callableGetAdminHomeBundle, req(), 'o1');
  const biz = b.sections.businesses.data.businesses;
  assert.deepStrictEqual(biz.map((x) => x.id), ['b1', 'b2']);
  assert.strictEqual(biz[0].ownerId, 'o1');
  assert.deepStrictEqual(biz[0].createdAt, {_seconds: Math.floor((NOW - 30 * DAY) / 1000), _nanoseconds: 0}, 'Timestamp 직렬화(앱 _cfHydrate 형식)');
  const R = b.sections.perBusiness.b1.readiness.data;
  assert.strictEqual(R.ownerLegacyLicense, true, '사업주 본인 → users/{owner} 의 등록증 경로');
  assert.strictEqual(R.employerSeal, true);
  assert.strictEqual(R.workTypes.ok, true);
  assert.deepStrictEqual(R.workTypes.docs.map((d) => d.id), ['wt1'], '활성만(앱 getBusinessWorkTypes 와 같은 조건)');
  const T = b.sections.perBusiness.b1.templates.data.types;
  assert.deepStrictEqual(T, [{t: 'daily', ok: true}, {t: 'outsource', ok: true}, {t: 'period', ok: false}]);
  const W = b.sections.workDetailTimes.data;
  assert.deepStrictEqual(Object.keys(W.slots), ['t1/s1'], '확정 명단의 (toId, slotId) 만 — 대기 a2 는 같은 쌍이라 1개');
  assert.strictEqual(W.slots['t1/s1'].wd[0].startTime, '09:00:00', '원자료 그대로(정규화는 앱)');
  assert.ok('t1' in W.tos && 't2' in W.tos, '마스터 폴백·슬롯 없는 공고 문서');
  const fs = b.sections.adminTOs.data.flexSlots;
  assert.deepStrictEqual(Object.keys(fs), ['t1'], 'flex 공고만');
  assert.deepStrictEqual(fs.t1.map((x) => x.id), ['s1', 's2'], 'date 오름차순');
  // 하위 관리자(사업주 아님) → 사업주 문서를 읽지 않고 서버 날인 판정 · 등록증 legacy=false(앱 규칙과 같다)
  F.put('businesses/b1/members/s1', {permissions: {canManageWorkers: true, canManageTo: true}});
  F.clearLog();
  const s = await call(X.callableGetAdminHomeBundle, req({businessIds: ['b1'], sections: ['businesses', 'readiness']}), 's1');
  const RS = s.sections.perBusiness.b1.readiness.data;
  assert.strictEqual(RS.ownerLegacyLicense, false);
  assert.strictEqual(RS.employerSeal, await call(X.callableGetEmployerSealReadiness, {businessId: 'b1'}, 's1').then((r) => r.employerSealReady));
});

test('WHB-P1 근로자 묶음 pendingContracts = getMyContracts{pending_worker, 50} 그대로 · 기본 묶음 불변', async () => {
  seed();
  const b = await call(X.callableGetWorkerHomeBundle, {sections: ['pendingContracts', 'renewalProposals']}, 'w1');
  assert.deepStrictEqual(b.sections.pendingContracts.data,
    await call(X.getMyContracts, {statusFilter: 'pending_worker', pageSize: 50}, 'w1'));
  assert.deepStrictEqual(b.sections.pendingContracts.data.items.map((c) => c.id), ['c1']);
  const d = await call(X.callableGetWorkerHomeBundle, {}, 'w1');
  assert.ok(!('pendingContracts' in d.sections), '기본 6섹션 불변');
});
