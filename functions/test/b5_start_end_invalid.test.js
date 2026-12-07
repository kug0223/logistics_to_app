'use strict';
/**
 * [B5 invalid · 2026-12-07] 예정 회차 시작 == 종료 = 유효하지 않은 회차 — 서버 사례표(판정 B3B5_time_boundary_audit_1 §2·§5).
 *
 *   실행: cd functions && node --test test/b5_start_end_invalid.test.js   (빌드 불필요 — index 원문 폐포 로더)
 *
 *   S1 공용 판정 srvIsScheduledShiftEqual · kstShiftSpanMs(같은 분 = null) — 정상 야간·00:00~24:00·못 읽음은 invalid 아님(음성)
 *   S2 공고·슬롯 공용 입력 경계 srvAssertWorkDetailTimesStrict — TO 생성/수정·슬롯 단건/일괄·flex 가 지나는 한 곳
 *   S3 새 확정 약속 공통 관문(승인·확정·초대 수락) — 저장 약속(직접 필드 · 없으면 보상 snapshot)이 같으면 거절 · 쓰기 0
 *   S4 지원(callableApplyToTO) — 같은 시각 입력은 어떤 읽기·쓰기 전에 SHIFT_TIME_INVALID
 *   S5 장기 연장 제안/수락 판정 srvAssertRenewalShiftValid + 두 핸들러 배선(거래 전)
 *   S6 초대(callableInviteWorker) 배선 — 최종 시각이 정해진 뒤 · 충돌 검사·쓰기 전
 *   S7 보존 — 일반 차이 srvMinutesBetween(정시퇴근 추가 0분) · 출근 SHIFT_TIME_INVALID 판정 원문 · 일급 소정 0 거절
 */
const {test} = require('node:test');
const assert = require('assert');
const {createFakeFirestore} = require('./consent_r4d_fakestore');
const {loadIndexClosure} = require('./auth_kakao_index_harness');
const {readServerSource} = require('./support/server_source');

const RealDate = Date;
const NOW = RealDate.UTC(2026, 11, 7, 3, 0);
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
const {exports: X} = loadIndexClosure([
  'srvIsScheduledShiftEqual', 'SRV_SHIFT_TIME_INVALID', 'kstShiftSpanMs', 'srvAssertWorkDetailTimesStrict',
  'srvAssertAppPromiseMinWageInTx52', 'srvAssertRenewalShiftValid', 'srvMinutesBetween',
  'srvValidateMinimumWagePromise', 'callableApplyToTO', 'NEW_REQUEST_CONSENT_VERSION_GENERAL',
], F, {HttpsError, console: QCON, Date: FakeDate});

const SRC = readServerSource();
const isShiftInvalid = (code) => (e) => e && e.code === code && e.details && e.details.code === 'SHIFT_TIME_INVALID';

test('S1 공용 판정 — 같은 분만 invalid(음성 대조 포함) · 예정 span 은 null', () => {
  assert.strictEqual(X.SRV_SHIFT_TIME_INVALID, 'SHIFT_TIME_INVALID');
  for (const [s, e] of [['09:00', '09:00'], ['00:00', '00:00'], ['9:00', '09:00'], ['23:59', '23:59']]) {
    assert.strictEqual(X.srvIsScheduledShiftEqual(s, e), true, `${s}~${e}`);
  }
  for (const [s, e] of [['09:00', '09:01'], ['22:00', '06:00'], ['00:00', '24:00'], ['', ''], [null, '09:00'],
    ['24:00', '24:00'], ['x', 'x'], ['09:00:00', '09:00']]) {
    assert.strictEqual(X.srvIsScheduledShiftEqual(s, e), false, `음성 ${s}~${e}`);
  }
  assert.strictEqual(X.kstShiftSpanMs('2026-12-04', '09:00', '09:00'), null, '같은 분 = invalid(옛 24시간)');
  const night = X.kstShiftSpanMs('2026-12-04', '22:00', '06:00');
  assert.strictEqual(night.endMs - night.startMs, 8 * 3600000, '정상 야간 통과');
  const full = X.kstShiftSpanMs('2026-12-04', '00:00', '24:00');
  assert.strictEqual(full.endMs - full.startMs, 24 * 3600000, '00:00~24:00 계약 보존');
});

test('S2 공고·슬롯 입력 경계 — 같은 시각 거절 · 형식 사유·24:00·한쪽만 보존', () => {
  for (const wd of [{startTime: '10:00', endTime: '10:00'}, {startTime: '00:00', endTime: '00:00', workType: 'x'}]) {
    assert.throws(() => X.srvAssertWorkDetailTimesStrict([{startTime: '09:00', endTime: '18:00'}, wd]),
      (e) => isShiftInvalid('invalid-argument')(e) && e.details.field === 'endTime', JSON.stringify(wd));
  }
  // 음성 — 정상 야간 · 24:00 · 한쪽만 온 수정 · 시각 없는 업무
  X.srvAssertWorkDetailTimesStrict([{startTime: '22:00', endTime: '06:00'}, {startTime: '00:00', endTime: '24:00'},
    {startTime: '10:00'}, {endTime: '10:00'}, {workType: 'x'}]);
  // 형식 사유는 그대로(같은 시각 판정보다 먼저)
  assert.throws(() => X.srvAssertWorkDetailTimesStrict([{startTime: '9:00', endTime: '9:00'}]),
    (e) => e.details?.code === 'WORK_START_TIME_INVALID');
  // 다섯 입력 경로가 모두 이 경계를 지난다(TO 생성·TO 수정·슬롯 단건·슬롯 일괄·flex)
  const calls = SRC.split('srvAssertWorkDetailTimesStrict(').length - 1;
  assert.ok(calls >= 6, `정의 1 + 호출 5 이상: ${calls}`);
});

test('S3 승인·확정·초대 수락 공통 관문 — 저장 약속 같은 시각 거절(금액 없는 옛 기록도) · 쓰기 0', async () => {
  F.reset();
  const wd = {toMillis: () => RealDate.UTC(2026, 11, 10)};
  for (const kind of ['APPROVE', 'CONFIRM', 'INVITE_ACCEPT']) {
    for (const app of [
      {startTime: '10:00', endTime: '10:00', workDate: wd, wage: 100000, wageType: 'daily'},
      {startTime: '10:00', endTime: '10:00'}, // 금액·근무일 없는 옛 기록 — 그래도 새 확정은 아니다
      {compensationSnapshot: {startTime: '08:00', endTime: '08:00'}, workDate: wd},
    ]) {
      await assert.rejects(F.db.runTransaction((tx) => X.srvAssertAppPromiseMinWageInTx52(tx, app, kind)),
        (e) => isShiftInvalid('failed-precondition')(e) && e.details.kind === kind, `${kind} ${JSON.stringify(app)}`);
    }
  }
  assert.strictEqual((F.W.commits.length + F.W.direct.length), 0, '거절 전 쓰기 0');
  // 음성 — 정상 야간 · 금액 없는 기록은 이 관문 뒤 기존 동작(통과)
  await F.db.runTransaction((tx) => X.srvAssertAppPromiseMinWageInTx52(tx, {startTime: '22:00', endTime: '06:00'}, 'CONFIRM'));
  // 배선 — 세 호출 자리가 그대로 이 관문을 부른다
  for (const kind of ['"APPROVE"', '"CONFIRM"', '"INVITE_ACCEPT"']) {
    assert.ok(SRC.includes(`srvAssertAppPromiseMinWageInTx52(tx, `) && new RegExp(`srvAssertAppPromiseMinWageInTx52\\(tx, \\w+, ${kind}\\)`).test(SRC), kind);
  }
});

test('S4 지원 — 같은 시각 입력은 읽기·쓰기 전에 SHIFT_TIME_INVALID · 형식 오류 문구 그대로', async () => {
  F.reset();
  const data = {toId: 't1', businessId: 'b1', workDateMs: RealDate.UTC(2026, 11, 10), selectedWorkType: 'W',
    startTime: '10:00', endTime: '10:00', wage: 10030,
    documentAccessConsentVersion: X.NEW_REQUEST_CONSENT_VERSION_GENERAL, documentAccessConsentGiven: true};
  await assert.rejects(X.callableApplyToTO({data, auth: {uid: 'w1', token: {}}}), isShiftInvalid('failed-precondition'));
  assert.strictEqual((F.W.commits.length + F.W.direct.length), 0);
  await assert.rejects(X.callableApplyToTO({data: {...data, startTime: '9:00'}, auth: {uid: 'w1', token: {}}}),
    (e) => e.code === 'invalid-argument' && /HH:MM/.test(e.message), '형식 거절이 먼저(옛 계약)');
});

test('S5 장기 연장 — 승계 약속 같은 시각 거절(제안 snapshot 우선 · 없으면 원본) + 두 핸들러 배선', () => {
  assert.throws(() => X.srvAssertRenewalShiftValid({startTime: '09:00', endTime: '09:00'}, {}, false),
    isShiftInvalid('failed-precondition'));
  assert.throws(() => X.srvAssertRenewalShiftValid({}, {startTime: '09:00', endTime: '09:00'}, true),
    (e) => isShiftInvalid('failed-precondition')(e) && /수락/.test(e.message));
  // 음성 — 제안이 고친 시각이면 원본의 같은 시각을 잇지 않는다 · 정상 야간
  X.srvAssertRenewalShiftValid({startTime: '09:00', endTime: '18:00'}, {startTime: '09:00', endTime: '09:00'}, true);
  X.srvAssertRenewalShiftValid({startTime: '22:00', endTime: '06:00'}, {}, false);
  for (const [fn, call] of [
    ['callableCreateRenewalProposal', 'srvAssertRenewalShiftValid(srvRenewalPromiseSnapshot(oldData), oldData, false);'],
    ['callableAcceptRenewalProposal', 'srvAssertRenewalShiftValid(srvRenewalPromiseSnapshot(proposal), originalData, true);'],
  ]) {
    const start = SRC.indexOf(`export const ${fn} = onCall(`);
    assert.ok(start > 0, fn);
    const at = SRC.indexOf(call, start);
    const tx = SRC.indexOf('db.runTransaction(', start);
    assert.ok(at > start && at < tx, `${fn}: 거래(쓰기) 전에 판정`);
  }
});

test('S6 초대 — 최종 시각(업무 보정 뒤) 판정이 충돌 검사·쓰기 전에 있다', () => {
  const start = SRC.indexOf('export const callableInviteWorker = onCall(');
  const fix = SRC.indexOf('if (typeof matchedWD.endTime   === "string" && matchedWD.endTime)   endTime', start);
  const at = SRC.indexOf('if (srvIsScheduledShiftEqual(startTime, endTime)) {', start);
  const conflict = SRC.indexOf('6.5. [R1-PATCH-6] 스케줄 충돌 사전 검증', start);
  const write = SRC.indexOf('.set(', start);
  assert.ok(start > 0 && fix > start && at > fix && at < conflict && at < write, `${start} ${fix} ${at} ${conflict} ${write}`);
});

test('S7 보존 — 정시퇴근 추가 0분 · 출근 같은 시각 거절 원문 · 일급 소정 0 판정 불가', () => {
  assert.strictEqual(X.srvMinutesBetween('18:00', '18:00'), 0, '예정 퇴근 = 실제 퇴근 → 추가 0분(24시간 아님)');
  assert.strictEqual(X.srvMinutesBetween('18:00', '18:30'), 30);
  assert.ok(SRC.includes('if (endMin === startMin) return {ok: false, reason: "SHIFT_TIME_INVALID"};'), '출근 거절 유지');
  const v = X.srvValidateMinimumWagePromise({wageType: 'daily', wage: 100000, minimumWage: 10030,
    startTime: '10:00', endTime: '10:00', breakMinutes: 0});
  assert.ok(typeof v === 'string' && v.length > 0, `일급 소정 0 거절 유지: ${v}`);
});
