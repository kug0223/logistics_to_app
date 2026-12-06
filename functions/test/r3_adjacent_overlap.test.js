// [12-06 R3 · 판정 CORE_FLOW_WAGE_final_audit_1 §4.1] 근무일 = KST 근무 시작일 · 충돌 = 날짜가 붙은 실제 구간 — **행동** 시험.
//
//   실행:  cd functions && npx tsc -p . && node test/r3_adjacent_overlap.test.js
//
//   고정하는 것
//     · 같은 근무일 반례 2개: 06:00~22:01 ↔ 22:00~06:00 = 충돌 · 22:00~06:00 ↔ 01:00~03:00 = 충돌 아님
//     · 전날 야간(D 22:00~06:00) ↔ 다음 날 새벽(D+1 01:00~03:00) = 충돌 — 단기·장기 네 조합 모두
//     · 장기는 휴무·추가근무·시작/종료일이 반영된 날별 구간(전날이 휴무면 충돌 아님 · 추가근무면 충돌)
//     · 이틀 떨어진 근무는 충돌 아님 · 끝과 시작이 딱 붙으면 충돌 아님(반열린 구간)
'use strict';
const assert = require('assert');
const A = require('../lib/common/application');
const M = require('../lib/commitment_dates');

let pass = 0;
const fails = [];
function t(id, fn) {
  try {
    fn();
    pass++;
    console.log(`  ok   ${id}`);
  } catch (e) {
    fails.push(`${id}: ${e.message.split('\n')[0]}`);
    console.log(`  FAIL ${id} — ${e.message.split('\n')[0]}`);
  }
}

/** KST 자정 Timestamp 흉내(toDate · toMillis). */
const kst = (y, m, d) => {
  const ms = Date.UTC(y, m - 1, d) - 9 * 3600 * 1000;
  return {toDate: () => new Date(ms), toMillis: () => ms};
};
const WKD = ['일', '월', '화', '수', '목', '금', '토'];
const wkd = (y, m, d) => WKD[new Date(Date.UTC(y, m - 1, d)).getUTCDay()];

const short = (y, m, d, s, e) => ({workDate: kst(y, m, d), startTime: s, endTime: e, status: 'CONFIRMED'});
const long = (days, s, e, over = {}) => ({
  type: 'long_term', workDays: days, startTime: s, endTime: e, status: 'CONFIRMED',
  workDate: kst(2026, 12, 1), workEndDate: kst(2026, 12, 31), ...over,
});
const clash = (cand, other) => A.srvCommitmentConflictsWith(cand, other);

console.log('\n[R3] 날짜가 붙은 근무 겹침');

t('R3-01 같은 근무일 반례 2개', () => {
  assert.strictEqual(A._hasTimeOverlap('06:00', '22:01', '22:00', '06:00'), true);
  assert.strictEqual(A._hasTimeOverlap('22:00', '06:00', '01:00', '03:00'), false);
  assert.strictEqual(clash(short(2026, 12, 10, '06:00', '22:01'), short(2026, 12, 10, '22:00', '06:00')), true);
  assert.strictEqual(clash(short(2026, 12, 10, '22:00', '06:00'), short(2026, 12, 10, '01:00', '03:00')), false);
});

t('R3-02 근무일 차이 목록(k = 둘째 근무일 − 첫째)', () => {
  assert.deepStrictEqual(A._shiftOverlapDayOffsets('22:00', '06:00', '01:00', '03:00'), [1]);
  assert.deepStrictEqual(A._shiftOverlapDayOffsets('01:00', '03:00', '22:00', '06:00'), [-1]);
  assert.deepStrictEqual(A._shiftOverlapDayOffsets('09:00', '18:00', '10:00', '11:00'), [0]);
  assert.deepStrictEqual(A._shiftOverlapDayOffsets('22:00', '06:00', '22:00', '06:00'), [0]);
  assert.deepStrictEqual(A._shiftOverlapDayOffsets('22:00', '06:00', '06:00', '07:00'), [], '딱 붙음 = 겹침 아님');
  assert.deepStrictEqual(A._shiftOverlapDayOffsets('', '06:00', '06:00', '07:00'), []);
  assert.deepStrictEqual(A._shiftOverlapDayOffsets('ab:cd', '06:00', '06:00', '07:00'), []);
});

t('R3-03 단기 ↔ 단기 인접일', () => {
  const night = short(2026, 12, 10, '22:00', '06:00');
  assert.strictEqual(clash(short(2026, 12, 11, '01:00', '03:00'), night), true, '다음 날 새벽 후보');
  assert.strictEqual(clash(night, short(2026, 12, 11, '01:00', '03:00')), true, '전날 야간 후보');
  assert.strictEqual(clash(short(2026, 12, 12, '01:00', '03:00'), night), false, '이틀 뒤');
  assert.strictEqual(clash(short(2026, 12, 9, '23:00', '02:00'), night), false, '전날 야간끼리는 안 겹친다');
  assert.strictEqual(clash(short(2026, 12, 11, '06:00', '10:00'), night), false, '끝 = 시작');
});

t('R3-04 단기 후보 ↔ 장기 약속(전날 근무요일 · 휴무 · 추가근무)', () => {
  // 12/10 = 목. 장기 매주 목 22:00~06:00 → 금 01:00~03:00 단기는 충돌.
  assert.strictEqual(wkd(2026, 12, 10), '목');
  const lt = long(['목'], '22:00', '06:00');
  assert.strictEqual(clash(short(2026, 12, 11, '01:00', '03:00'), lt), true);
  assert.strictEqual(clash(short(2026, 12, 10, '01:00', '03:00'), lt), false, '같은 목 새벽은 그 목 야간 전');
  assert.strictEqual(clash(short(2026, 12, 11, '01:00', '03:00'), long(['목'], '22:00', '06:00', {leaveDates: [kst(2026, 12, 10)]})), false, '전날 휴무');
  assert.strictEqual(clash(short(2026, 12, 12, '01:00', '03:00'), long(['목'], '22:00', '06:00', {extraWorkDates: [kst(2026, 12, 11)]})), true, '전날 추가근무');
  assert.strictEqual(clash(short(2026, 12, 1, '01:00', '03:00'), long(['월'], '22:00', '06:00', {workDate: kst(2026, 11, 30), desiredStartDate: kst(2026, 12, 1)})), false, '시작 전날은 약속 아님');
});

t('R3-05 장기 후보 ↔ 단기 약속', () => {
  // 후보 매주 목 22:00~06:00 · 기존 단기 금 01:00~03:00 → 충돌
  const cand = long(['목'], '22:00', '06:00');
  assert.strictEqual(clash(cand, short(2026, 12, 11, '01:00', '03:00')), true);
  assert.strictEqual(clash(cand, short(2026, 12, 10, '01:00', '03:00')), false);
  assert.strictEqual(clash(long(['금'], '01:00', '03:00'), short(2026, 12, 10, '22:00', '06:00')), true, '후보 새벽 ↔ 전날 단기 야간');
  assert.strictEqual(clash(long(['금'], '01:00', '03:00', {workDate: kst(2026, 12, 12)}), short(2026, 12, 10, '22:00', '06:00')), false, '후보 시작 전');
});

t('R3-06 장기 ↔ 장기 인접일(휴무·추가근무 반영)', () => {
  const nightThu = long(['목'], '22:00', '06:00');
  assert.strictEqual(clash(long(['금'], '01:00', '03:00'), nightThu), true);
  assert.strictEqual(clash(nightThu, long(['금'], '01:00', '03:00')), true);
  assert.strictEqual(clash(long(['목'], '01:00', '03:00'), nightThu), false, '같은 요일 새벽');
  assert.strictEqual(clash(long(['토'], '01:00', '03:00'), nightThu), false);
  assert.strictEqual(clash(long(['토'], '01:00', '03:00'), long(['목'], '22:00', '06:00', {extraWorkDates: [kst(2026, 12, 18)]})), true, '금 추가근무 야간 → 토 새벽');
  const allLeave = {leaveDates: [3, 10, 17, 24, 31].map((d) => kst(2026, 12, d))};
  assert.strictEqual(clash(long(['금'], '01:00', '03:00'), long(['목'], '22:00', '06:00', allLeave)), false, '목 전부 휴무');
});

t('R3-07 shiftCommitmentDays 보기 = 원본을 k 일 당김', () => {
  const app = long(['목'], '22:00', '06:00', {leaveDates: [kst(2026, 12, 10)], extraWorkDates: [kst(2026, 12, 12)]});
  for (const k of [-1, 1]) {
    const v = M.shiftCommitmentDays(app, k);
    for (let d = 1; d <= 30; d++) {
      const n = 20261200 + d;
      const orig = M.addDaysToDayNum(n, k);
      assert.strictEqual(
        M.longTermCommitmentOnDay(v, n, M.weekdayOfDayNum(n)),
        M.longTermCommitmentOnDay(app, orig, M.weekdayOfDayNum(orig)), `k=${k} d=${d}`);
    }
  }
  assert.strictEqual(M.addDaysToDayNum(20261231, 1), 20270101);
  assert.strictEqual(M.addDaysToDayNum(20270101, -1), 20261231);
});

console.log(`\n  ${pass} passed, ${fails.length} failed`);
if (fails.length) {
  for (const f of fails) console.log(`  - ${f}`);
  process.exit(1);
}
