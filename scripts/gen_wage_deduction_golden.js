// [12-05 급여·세금 공통화] 공제 골든 생성기 — 서버 원문(functions/lib) 계산 결과를 test/fixtures/wage_deduction_golden.json 로 적는다.
//   새해 요율을 넣거나 서버 공제 식을 바꾼 뒤:
//     (functions) npx tsc -p .   →   (repo 루트) node scripts/gen_wage_deduction_golden.js
//   그다음 앱 시험(test/wage_deduction_parity_guard_test.dart WDP-01)이 앱 계산도 같은지 본다.
//   연도는 서버 내장 표(SRV_INSURANCE_RATES_BY_YEAR)의 모든 연도.
'use strict';
const path = require('path');
const fs = require('fs');
const W = require(path.join(__dirname, '..', 'functions', 'lib', 'wage', 'wage_calculate.js'));

const grosses = [0, 41280, 100000, 150000, 150001, 187654, 250000, 1234567];
const types = ['none', 'freelancer_3_3', 'daily_worker', 'daily_auto_8', 'four_insurance_fixed'];
const F = ['nationalPensionDeduction', 'healthInsuranceDeduction', 'ltcInsuranceDeduction',
  'employmentInsuranceDeduction', 'incomeTaxDeduction', 'retroactiveDeduction', 'netWage'];
const pick = (o) => Object.fromEntries(F.map((k) => [k, o[k] ?? 0]));

const cases = [];
for (const year of Object.keys(W.SRV_INSURANCE_RATES_BY_YEAR).map(Number).sort()) {
  const r = W.SRV_INSURANCE_RATES_BY_YEAR[year];
  for (const g of grosses) {
    const base = {totalAmount: g};
    for (const t of types) cases.push({kind: 'apply', year, type: t, gross: g, expected: pick(W.srvApplyDeduction(base, t, r))});
    cases.push({kind: 'day9plus', year, type: 'daily_auto_8', gross: g, expected: pick(W.srvApplyDay9Plus(base, r))});
    for (const prev of [0, 700000, 1300000]) {
      cases.push({kind: 'day8retro', year, type: 'daily_auto_8', gross: g, prevGross: prev,
        expected: pick(W.srvApplyDay8Retroactive(base, prev, r))});
    }
  }
}
const out = path.join(__dirname, '..', 'test', 'fixtures', 'wage_deduction_golden.json');
fs.writeFileSync(out, JSON.stringify({
  _about: '[12-05] 공제 계산 골든 — 서버(functions/src/wage/wage_calculate.ts)와 앱(lib/services/tax_deduction_service.dart)이 같은 값을 내는지 양쪽 시험이 이 파일을 읽는다. 다시 만들기: node scripts/gen_wage_deduction_golden.js',
  cases,
}, null, 1) + '\n');
console.log(`cases=${cases.length} years=${[...new Set(cases.map((c) => c.year))].join(',')}`);
