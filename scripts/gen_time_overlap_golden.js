// [12-06 핵심 흐름 점검] 근무 시간 겹침 골든 — 서버 원문(functions/lib/common/application.js _hasTimeOverlap)으로 만든다.
//   앱 ApplicationModel.hasTimeOverlap 은 test/time_overlap_parity_guard_test.dart 가 이 파일과 대조한다.
//   서버 규칙을 바꾸면: cd functions && npx tsc -p . && cd .. && node scripts/gen_time_overlap_golden.js
const fs = require("fs");
const path = require("path");
const {_hasTimeOverlap} = require(path.join(__dirname, "..", "functions", "lib", "common", "application.js"));
const hm = (m) => {
  const x = ((m % 1440) + 1440) % 1440;
  return `${String(Math.floor(x / 60)).padStart(2, "0")}:${String(x % 60).padStart(2, "0")}`;
};
const shifts = [];
for (let s = 0; s < 1440; s += 90) for (const d of [60, 240, 480, 720, 780, 1380]) shifts.push([hm(s), hm(s + d)]);
const cases = [];
for (const [s1, e1] of shifts) for (const [s2, e2] of shifts) cases.push([s1, e1, s2, e2, _hasTimeOverlap(s1, e1, s2, e2)]);
// 이상 입력 — 서버는 거짓(겹침 아님)으로 답한다
const odd = [["", "10:00", "09:00", "11:00"], ["9:00", "10:00", "09:30", "11:00"], ["09:00:00", "10:00", "09:30", "11:00"],
  ["ab:cd", "10:00", "09:00", "11:00"], ["09:00", "09:00", "09:00", "10:00"], ["00:00", "23:00", "22:00", "23:30"],
  ["22:00", "06:00", "05:00", "07:00"]];
for (const [a, b, c, d] of odd) cases.push([a, b, c, d, _hasTimeOverlap(a, b, c, d)]);
const out = path.join(__dirname, "..", "test", "fixtures", "time_overlap_golden.json");
fs.writeFileSync(out, JSON.stringify({source: "functions/src/common/application.ts _hasTimeOverlap", cases}) + "\n");
console.log(`wrote ${cases.length} cases → ${out}`);
