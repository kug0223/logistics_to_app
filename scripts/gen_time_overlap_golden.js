// [12-06 핵심 흐름 점검 · 12-06 R3] 근무 시간 겹침 골든 — 서버 원문(functions/lib/common/application.js)으로 만든다.
//   R3(판정 CORE_FLOW_WAGE_final_audit_1 §4.1): 근무일 = KST 근무 시작일 · 두 근무의 근무일 차이 k(둘째 − 첫째)를 붙여 실제 구간으로 비교.
//   행 = [s1, e1, s2, e2, k, 겹침] · k ∈ {-1, 0, 1} — 서버 _shiftOverlapsAtDayOffset.
//   앱 ApplicationModel.hasTimeOverlap(dayOffset:) 은 test/time_overlap_parity_guard_test.dart 가 이 파일과 대조한다.
//   서버 규칙을 바꾸면: cd functions && npx tsc -p . && cd .. && node scripts/gen_time_overlap_golden.js
const fs = require("fs");
const path = require("path");
const {_shiftOverlapsAtDayOffset} = require(path.join(__dirname, "..", "functions", "lib", "common", "application.js"));
const hm = (m) => {
  const x = ((m % 1440) + 1440) % 1440;
  return `${String(Math.floor(x / 60)).padStart(2, "0")}:${String(x % 60).padStart(2, "0")}`;
};
const shifts = [];
for (let s = 0; s < 1440; s += 90) for (const d of [60, 240, 480, 720, 780, 1380, 1440]) shifts.push([hm(s), hm(s + d)]);
const cases = [];
for (const k of [-1, 0, 1]) {
  for (const [s1, e1] of shifts) for (const [s2, e2] of shifts) cases.push([s1, e1, s2, e2, k, _shiftOverlapsAtDayOffset(s1, e1, s2, e2, k)]);
}
// 판정 반례·인접일 표본(§4.1) + 이상 입력 — 서버는 이상 입력에 거짓(겹침 아님)으로 답한다
const odd = [["06:00", "22:01", "22:00", "06:00", 0], ["22:00", "06:00", "01:00", "03:00", 0], ["22:00", "06:00", "01:00", "03:00", 1],
  ["01:00", "03:00", "22:00", "06:00", -1], ["22:00", "06:00", "06:00", "07:00", 1], ["22:00", "06:00", "01:00", "03:00", -1],
  ["", "10:00", "09:00", "11:00", 0], ["9:00", "10:00", "09:30", "11:00", 0], ["09:00:00", "10:00", "09:30", "11:00", 0],
  ["ab:cd", "10:00", "09:00", "11:00", 0], ["09:00", "09:00", "09:00", "10:00", 0], ["00:00", "23:00", "22:00", "23:30", 0],
  ["22:00", "06:00", "05:00", "07:00", 0]];
for (const [a, b, c, d, k] of odd) cases.push([a, b, c, d, k, _shiftOverlapsAtDayOffset(a, b, c, d, k)]);
const out = path.join(__dirname, "..", "test", "fixtures", "time_overlap_golden.json");
fs.writeFileSync(out, JSON.stringify({source: "functions/src/common/application.ts _shiftOverlapsAtDayOffset", cases}) + "\n");
console.log(`wrote ${cases.length} cases → ${out}`);
