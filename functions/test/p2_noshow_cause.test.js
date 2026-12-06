/**
 * [P2-귀책 · 판정302 §2-2 · 12-05] 사업주 원인 출근 차단 → 근로자 자동 노쇼에서 분리.
 *   NC-01 원인 판정(순수) — 사업주 원인 5종 양성 · 근로자 원인 음성 · 사업장 없음 UNKNOWN
 *   NC-02 원문 배선 — 단기/장기 자동 노쇼 writer · 장기 reconcile 생성/복원 · 비근무/형제/보관 목록 · rules
 *   원문 폐포 실행(재구현 0) · 네트워크·실제 Firestore 0.
 */
'use strict';
const test = require('node:test');
const assert = require('assert');
const fs = require('fs');
const path = require('path');
const {createFakeFirestore} = require('./consent_r4d_fakestore');
const {loadIndexClosure} = require('./auth_kakao_index_harness');

class HttpsError extends Error {
  constructor(code, message, details) { super(message); this.code = code; this.details = details; }
}
const F = createFakeFirestore({now: () => Date.UTC(2026, 11, 5, 3)});
const {exports: X} = loadIndexClosure(['srvNoShowEmployerCause'], F, {HttpsError});
const SRC = (rel) => fs.readFileSync(path.join(__dirname, '..', 'src', rel), 'utf8');
const D = (y, m, d) => ({toDate: () => new Date(Date.UTC(y, m - 1, d) - 9 * 3600e3)}); // KST 자정
const BIZ = {attendanceType: 'gps', latitude: 37.5, longitude: 127.0};
const C = (o) => X.srvNoShowEmployerCause(Object.assign({kind: 'short', dayNum: 20261204, biz: BIZ, contractReason: 'CONTRACT_COMPLETED'}, o));

test('NC-01 원인 판정 — 사업주 원인 5종 · 근로자 원인 null · 사업장 없음 UNKNOWN', () => {
  assert.strictEqual(C({}), null, '정상(계약 완료 · 좌표 있음) = 근로자 노쇼');
  assert.strictEqual(C({contractReason: 'CONTRACT_WORKER_PENDING'}), null, '근로자 서명 대기 = 근로자 원인');
  assert.strictEqual(C({contractReason: 'CONTRACT_MISSING'}), 'CONTRACT_MISSING');
  assert.strictEqual(C({contractReason: 'CONTRACT_EMPLOYER_PENDING'}), 'CONTRACT_EMPLOYER_PENDING');
  assert.strictEqual(C({biz: {attendanceType: 'gps'}}), 'BIZ_NO_COORDS');
  assert.strictEqual(C({biz: {}}), 'BIZ_NO_COORDS', 'attendanceType 없음 = gps(출근 관문과 같다)');
  assert.strictEqual(C({biz: {attendanceType: 'both', latitude: NaN, longitude: 1}}), 'BIZ_NO_COORDS');
  assert.strictEqual(C({biz: {attendanceType: 'manual'}}), 'MANUAL_UNRECORDED');
  assert.strictEqual(C({biz: {...BIZ, deactivatedAt: D(2026, 12, 4)}}), 'BIZ_CLOSED', '종료일 당일');
  assert.strictEqual(C({biz: {...BIZ, deactivatedAt: D(2026, 12, 5)}}), null, '종료 전날 근무');
  assert.strictEqual(C({kind: 'long_term', biz: {...BIZ, deactivatedAt: D(2026, 12, 1)}}), null, '장기 종료는 기존 면제 경로');
  assert.strictEqual(C({biz: null}), 'UNKNOWN');
  assert.strictEqual(C({biz: {attendanceType: 'manual'}, contractReason: 'CONTRACT_MISSING'}), 'CONTRACT_MISSING', '계약이 먼저');
});

test('NC-02 원문 배선 — writer · 목록 · rules', () => {
  const sa = SRC('notification/scheduler_attendance.ts');
  assert.ok(sa.includes('const cause = await srvLoadNoShowEmployerCause(appRef.id, preData, kind, srvKstDateNum(day.startUTC));'));
  assert.ok(sa.includes('if (cause === "UNKNOWN") return bump("CAUSE_UNKNOWN");'), '모름 → 쓰기 0');
  assert.ok(/status: ATTENDANCE_STATUS_NO_SHOW_REVIEW,\s*noShowReviewCause: cause,/.test(sa));
  // 확인 필요 갈래에는 wageStatus/finalWage 가 없다
  const rv = sa.slice(sa.indexOf('const nsFields: Record<string, unknown> = cause ? {'), sa.indexOf('} : {', sa.indexOf('const nsFields: Record<string, unknown> = cause ? {')));
  assert.ok(!/(wageStatus|finalWage):/.test(rv), '확인 필요에 급여 확정 0');
  assert.ok(/SRV_NS_OUTCOME_STATUSES = new Set\(\[[^\]]*ATTENDANCE_STATUS_NO_SHOW_REVIEW\]/.test(sa));
  const ns = SRC('attendance/noshow.ts');
  assert.ok(ns.includes('created.set(id, reviewOf(doc));'), '보관 복원');
  assert.ok(ns.includes('created.set(detId, reviewOf({'), '지난 날 생성');
  assert.ok(ns.includes('if (dayCause === "UNKNOWN") throw new Error("NS_CAUSE_UNKNOWN");'));
  assert.ok(/SRV_NS_EXEMPTABLE_STATUSES = \[[^\]]*"NO_SHOW_REVIEW"\]/.test(ns));
  assert.ok(/ATTENDANCE_NON_WORK_STATUSES = \["absent", "NO_SHOW", "NO_SHOW_REVIEW"\]/.test(SRC('common/statuses.ts')));
  const rules = fs.readFileSync(path.join(__dirname, '..', '..', 'firestore.rules'), 'utf8');
  assert.ok(rules.includes("resource.data.get('status', '') in ['NO_SHOW', 'NO_SHOW_REVIEW']"));
  // 판정 재료 = 출근 관문과 같은 계약 판정 함수
  assert.ok(SRC('attendance/noshow_cause.ts').includes('srvContractConsentState((q) => q.get(), applicationId, uid, bizId)'));
});
