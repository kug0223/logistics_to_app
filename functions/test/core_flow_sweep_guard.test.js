// [12-06 같은 유형 점검] 핵심 흐름 같은 꼴 결함 고정 — 구조 시험(되돌아가면 실패).
//   CFS-01 거절도 허용 목록(PENDING 만) · 사전 읽기와 거래 안 두 번
//   CFS-02 급여 수정은 계산됨(calculated)만 — 미계산 근태에 급여 쓰기 금지
//   CFS-03 퇴근 계약 시각의 근무일 = 근태 문서 workDate(요청 값은 문서 없을 때만)
//   CFS-04 초대 수락 겹침 = 좌석 확정 엔진과 같은 술어(srvCommitmentConflictsWith) · 사본 0
//   CFS-05 종료·퇴사 요청은 확정 상태에서만 · 중복 요청은 사유 코드
//   CFS-06 지원 게시 만료 = postingExpiryDate(스케줄러와 같은 필드) · 죽은 publishEndDate 읽기 0
const test = require("node:test");
const assert = require("node:assert");
const fs = require("fs");
const path = require("path");
const src = (p) => fs.readFileSync(path.join(__dirname, "..", "src", p), "utf8");
const code = (p) => src(p).split(/\r?\n/).filter((l) => !/^\s*\/\//.test(l)).join("\n");
const statuses = require("../lib/common/statuses");

test("CFS-01 거절 허용 목록", () => {
  assert.deepStrictEqual(statuses.REJECTABLE_APPLICATION_STATUSES, ["PENDING"]);
  const c = code("application/confirm.ts");
  assert.ok((c.match(/!REJECTABLE_APPLICATION_STATUSES\.includes\(/g) || []).length >= 2);
  assert.ok((c.match(/APPLICATION_NOT_REJECTABLE/g) || []).length >= 2);
});

test("CFS-02 급여 수정은 calculated 만", () => {
  const c = code("wage/wage_finalize.ts");
  assert.match(c, /if \(wageStatus !== "calculated"\) \{\s*throw new HttpsError\([\s\S]{0,160}?\{code: "WAGE_NOT_EDITABLE"/);
});

test("CFS-03 퇴근 근무일은 근태 문서 값", () => {
  const c = code("attendance/checkin_self.ts");
  assert.match(c, /const coDayMs = attWd && typeof attWd\.toMillis === "function" \?\s*srvKstDayStartMs\(attWd\.toMillis\(\)\) : srvKstDayStartMs\(workDateMs\)/);
  assert.match(c, /const cStartMs = coDayMs \+/);
  assert.match(c, /let cEndMs = coDayMs \+/);
});

test("CFS-04 초대 수락 겹침 = 공통 술어", () => {
  const c = code("application/invitation_respond.ts");
  assert.ok((c.match(/srvCommitmentConflictsWith\(/g) || []).length >= 2);
  assert.doesNotMatch(c, /_hasTimeOverlap\(/, "초대 수락에 겹침 식 사본 금지");
  const common = code("common/application.ts");
  assert.match(common, /^function srvCommitmentConflictsWith\(/m);
  assert.strictEqual(typeof require("../lib/common/application").srvCommitmentConflictsWith, "function");
  assert.match(common, /conflictsWith = \(other[^)]*\)[^=]*=>\s*srvCommitmentConflictsWith\(fd, other\)/);
});

test("CFS-05 종료·퇴사 요청 상태 관문", () => {
  const c = code("contract/termination.ts");
  assert.match(c, /TERMINATION_ALREADY_REQUESTED/);
  assert.ok((c.match(/APPLICATION_NOT_ACTIVE/g) || []).length >= 2);
  assert.match(c, /RESIGN_ALREADY_DECIDED/);
  assert.match(c, /RESIGN_ALREADY_REQUESTED/);
});

test("CFS-06 게시 만료 필드", () => {
  const c = code("application/apply_to.ts");
  assert.match(c, /toData\["postingExpiryDate"\]/);
  assert.doesNotMatch(c, /\["publishEndDate"\]|\.publishEndDate\b/);
});
