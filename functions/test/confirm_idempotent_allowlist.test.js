// [12-06 핵심 흐름 점검] 확정 재호출 멱등 · 확정 허용 목록 구조 시험.
//   CIA-01 확정·승인 두 경로가 같은 허용 목록(CONFIRMABLE_APPLICATION_STATUSES = PENDING 만)을 쓴다 — 초대·만료 확정 불가
//   CIA-02 CONTRACT_PENDING 재호출은 표지(confirmFinalizePending)가 있을 때만 batch2 재시도 · 없으면 멱등 성공
//   CIA-03 표지 쓰기(W4) · 지우기(batch2) · 되돌리기 조건(rbTx) 세 곳이 같은 상수를 쓴다
const test = require("node:test");
const assert = require("node:assert");
const fs = require("fs");
const path = require("path");
const src = (p) => fs.readFileSync(path.join(__dirname, "..", "src", p), "utf8");
const statuses = require("../lib/common/statuses");

test("CIA-01 확정 허용 목록 = PENDING 만 · 두 경로 공유", () => {
  assert.deepStrictEqual(statuses.CONFIRMABLE_APPLICATION_STATUSES, ["PENDING"]);
  const ca = src("application/confirm_application.ts");
  const ap = src("application/confirm.ts");
  assert.match(ca, /!CONFIRMABLE_APPLICATION_STATUSES\.includes\(status\)/);
  assert.match(ap, /!CONFIRMABLE_APPLICATION_STATUSES\.includes\(freshStatus/);
  assert.match(ca, /APPLICATION_NOT_CONFIRMABLE/);
});

test("CIA-02 CONTRACT_PENDING 재호출 — 표지 있을 때만 재시도", () => {
  const ca = src("application/confirm_application.ts");
  const i = ca.indexOf('if (status === "CONTRACT_PENDING") {');
  assert.ok(i > 0);
  const block = ca.slice(i, i + 900);
  assert.match(block, /fd\[CONFIRM_FINALIZE_PENDING_FIELD\] === true[\s\S]*isContractPendingRetry = true[\s\S]*else[\s\S]*alreadyConfirmed = true/);
});

test("CIA-03 표지 쓰기·지우기·되돌리기 조건이 같은 상수", () => {
  assert.strictEqual(statuses.CONFIRM_FINALIZE_PENDING_FIELD, "confirmFinalizePending");
  const ca = src("application/confirm_application.ts");
  assert.match(ca, /\[CONFIRM_FINALIZE_PENDING_FIELD\]: true/);
  assert.match(ca, /\[CONFIRM_FINALIZE_PENDING_FIELD\]: admin\.firestore\.FieldValue\.delete\(\)/);
  assert.match(ca, /freshA\.data\(\)!\[CONFIRM_FINALIZE_PENDING_FIELD\] !== true/);
  // 다른 파일에서 문자열로 직접 쓰지 않는다
  assert.ok(!/"confirmFinalizePending"/.test(ca));
});
