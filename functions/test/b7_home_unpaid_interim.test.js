'use strict';
/**
 * [B7 · 개념 지도 판정 §2 · 2026-12-07] 홈 미이체 집계(srvHomeUnpaidWage)는 중간정산 잠금 건을 **지급일 분기 전에** 뺀다.
 *
 *   실행: cd functions && npm run build && node test/b7_home_unpaid_interim.test.js
 *
 *   B7-01 지급일 있는 잠금 건 제외 · 같은 사람 같은 지급일의 잠금 없는 건은 그룹 1 로 남는다(businessId×userId×paymentDueDate)
 *   B7-02 지급일 없는 잠금 건 제외(missingDueDate 에 들어가지 않음) · 잠금 없는 건은 userId 단위
 *   B7-03 빈 문자열/null 은 잠금 아님(앱 `?.isNotEmpty` 와 같다) · 0원 노쇼 종결은 그대로 제외 · 연체 계산 그대로
 *   B7-04 구조 — select 에 activeInterimSettlementId · 잠금 판정이 지급일 분기(pdTs) 앞
 */
const {test} = require('node:test');
const assert = require('assert');
const fs = require('fs');
const path = require('path');
const {createFakeFirestore} = require('./consent_r4d_fakestore');
const {loadIndexClosure} = require('./auth_kakao_index_harness');

class HttpsError extends Error {
  constructor(code, message, details) { super(message); this.code = code; this.details = details; }
}
const KST = 9 * 3600e3; const DAY = 86400e3;
const kstMid = (y, m, d) => Date.UTC(y, m - 1, d) - KST;
const TODAY = kstMid(2026, 12, 7);
const F = createFakeFirestore({now: () => TODAY});
const {exports: X} = loadIndexClosure(['srvHomeUnpaidWage'], F,
  {HttpsError, console: {log() {}, info() {}, warn() {}, error() {}, debug() {}}});
let n = 0;
const att = (o) => F.put('attendance/t' + (++n), Object.assign({businessId: 'bU', wageStatus: 'confirmed',
  status: 'checked_out', finalWage: 50000}, o));

test('B7-01 지급일 있는 중간정산 잠금 건 제외 · 그룹 단위 유지', async () => {
  F.reset();
  const due = new F.Ts(kstMid(2026, 12, 10));
  att({userId: 'w1', paymentDueDate: due, activeInterimSettlementId: 'isr1'});
  att({userId: 'w1', paymentDueDate: due});
  att({userId: 'w1', paymentDueDate: due}); // 같은 그룹
  att({userId: 'w2', paymentDueDate: due, activeInterimSettlementId: 'isr2'}); // w2 는 잠금뿐 → 그룹 0
  assert.deepStrictEqual(await X.srvHomeUnpaidWage('bU', TODAY), {count: 1, overdue: 0, missingDueDate: 0});
});

test('B7-02 지급일 없는 잠금 건 제외 · 잠금 없는 건은 userId 단위', async () => {
  F.reset();
  att({userId: 'w1', activeInterimSettlementId: 'isr1'});
  att({userId: 'w2'});
  att({userId: 'w2'});
  assert.deepStrictEqual(await X.srvHomeUnpaidWage('bU', TODAY), {count: 0, overdue: 0, missingDueDate: 1});
});

test('B7-03 빈 문자열/null 은 잠금 아님 · 0원 노쇼 종결 제외 · 연체 유지', async () => {
  F.reset();
  att({userId: 'w1', paymentDueDate: new F.Ts(TODAY - DAY), activeInterimSettlementId: ''});
  att({userId: 'w2', paymentDueDate: new F.Ts(TODAY + DAY), activeInterimSettlementId: null});
  att({userId: 'w3', status: 'NO_SHOW', finalWage: 0});
  att({userId: 'w4', wageStatus: 'transferred', paymentDueDate: new F.Ts(TODAY - DAY)});
  assert.deepStrictEqual(await X.srvHomeUnpaidWage('bU', TODAY), {count: 2, overdue: 1, missingDueDate: 0});
});

test('B7-04 구조 — select·분기 순서', () => {
  const src = fs.readFileSync(path.join(__dirname, '..', 'src', 'read_bundle', 'admin_home.ts'), 'utf8');
  const i = src.indexOf('async function srvHomeUnpaidWage(');
  const body = src.slice(i, src.indexOf('\n}\n', i));
  assert.ok(/\.select\([^)]*"activeInterimSettlementId"/.test(body), 'select');
  const lock = body.indexOf('if (srvInterimSettlementLocked(d["activeInterimSettlementId"])) continue;');
  const pd = body.indexOf('const pdTs = d["paymentDueDate"]');
  const pay = body.indexOf('if (!srvPayableForTransfer(');
  assert.ok(pay > 0 && lock > pay && pd > lock, '지급 대상 → 잠금 제외 → 지급일 분기 순서');
});
