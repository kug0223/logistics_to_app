/**
 * [12-05 급여·세금 공통화] 공제 골든 — 서버 원문 결과가 test/fixtures/wage_deduction_golden.json 과 같다.
 *   앱(Dart)은 test/wage_deduction_parity_guard_test.dart 가 같은 파일을 읽는다 → 서버 ↔ 앱 식 일치.
 *   서버 식을 바꾸면 이 시험이 먼저 깨진다 — 골든을 다시 만들고 앱 계산도 같이 바꾼다.
 */
'use strict';
const assert = require('assert');
const path = require('path');
const {test} = require('node:test');
const W = require(path.join(__dirname, '..', 'lib', 'wage', 'wage_calculate.js'));
const G = require(path.join(__dirname, '..', '..', 'test', 'fixtures', 'wage_deduction_golden.json'));

const F = ['nationalPensionDeduction', 'healthInsuranceDeduction', 'ltcInsuranceDeduction',
  'employmentInsuranceDeduction', 'incomeTaxDeduction', 'retroactiveDeduction', 'netWage'];
const pick = (o) => Object.fromEntries(F.map((k) => [k, o[k] ?? 0]));

test('WDG-01 서버 공제 == 골든(앱과 공유)', () => {
  assert.ok(G.cases.length > 100);
  for (const c of G.cases) {
    const r = W.SRV_INSURANCE_RATES_BY_YEAR[c.year];
    assert.ok(r, `${c.year} 요율 없음`);
    const base = {totalAmount: c.gross};
    const got = c.kind === 'apply' ? W.srvApplyDeduction(base, c.type, r)
      : c.kind === 'day9plus' ? W.srvApplyDay9Plus(base, r)
        : W.srvApplyDay8Retroactive(base, c.prevGross, r);
    assert.deepStrictEqual(pick(got), c.expected, `${c.kind} ${c.type} ${c.year} ${c.gross}`);
  }
});

test('WDG-02 골든은 내장 요율 연도를 모두 덮는다', () => {
  const years = new Set(G.cases.map((c) => c.year));
  for (const y of Object.keys(W.SRV_INSURANCE_RATES_BY_YEAR)) assert.ok(years.has(Number(y)), `${y} 골든 없음`);
});
