// [12-06 사본 정리] 확정 상태 목록 ["CONFIRMED","CONTRACT_PENDING"] 인라인 사본 고정.
//   정본 = common/statuses.ts CONFIRMED_STATUSES. 기존 사본은 값이 같고, 앱·서버 원문 시험 23 파일이
//   그 줄을 고정하고 있어 일괄 치환(동작 변화 0 · 재배포 ~100 함수) 대신 이 장치로 묶는다.
//   CSG-01 정본 값이 바뀌면 실패 → 아래 사본 전부를 같이 고칠 것(목록이 출력된다)
//   CSG-02 파일별 사본 수는 상한 이하 — 새 코드는 CONFIRMED_STATUSES 를 import 한다
const test = require("node:test");
const assert = require("node:assert");
const fs = require("fs");
const path = require("path");
const statuses = require("../lib/common/statuses");

const SRC = path.join(__dirname, "..", "src");
const PAT = /\[\s*"(CONFIRMED|CONTRACT_PENDING)",\s*"(CONFIRMED|CONTRACT_PENDING)"\s*\]/g;
const CEILING = {
  "application/apply_to.ts": 1, "application/cancel.ts": 1, "application/invitation.ts": 1,
  "application/invitation_respond.ts": 1, "application/invite_candidates.ts": 1,
  "attendance/checkin.ts": 1, "attendance/checkin_self.ts": 1, "business/closure.ts": 2,
  "business/lifecycle.ts": 1, "common/application.ts": 1, "contract/contract_sign.ts": 3,
  "notification/scheduler_attendance.ts": 7, "posting/slots.ts": 1, "posting/to_update.ts": 1,
  "profile/idcard_access.ts": 2, "read_bundle/admin_home.ts": 3, "wage/tax_identity.ts": 2,
};

function scan() {
  const out = {};
  const walk = (d) => {
    for (const e of fs.readdirSync(d, {withFileTypes: true})) {
      const p = path.join(d, e.name);
      if (e.isDirectory()) walk(p);
      else if (p.endsWith(".ts")) {
        const rel = path.relative(SRC, p).split(path.sep).join("/");
        if (rel === "common/statuses.ts") continue;
        const n = (fs.readFileSync(p, "utf8").match(PAT) || []).length;
        if (n) out[rel] = n;
      }
    }
  };
  walk(SRC);
  return out;
}

test("CSG-01 정본 값 = 사본 값", () => {
  assert.deepStrictEqual([...statuses.CONFIRMED_STATUSES].sort(), ["CONFIRMED", "CONTRACT_PENDING"],
    "CONFIRMED_STATUSES 가 바뀌었다 — 인라인 사본도 같이 고쳐야 한다: " + JSON.stringify(scan()));
});

test("CSG-02 새 인라인 사본 금지", () => {
  const found = scan();
  const over = Object.entries(found).filter(([f, n]) => n > (CEILING[f] ?? 0)).map(([f, n]) => `${f} ${n}`);
  assert.deepStrictEqual(over, [], "새 코드는 common/statuses 의 CONFIRMED_STATUSES 를 쓴다");
});

// [12-06 상태 목록 공통화 2] 확정 외 상태 묶음도 이름 하나로 — 같은 값으로 여러 파일에 적혀 있던 9곳을 옮겼다.
//   CSG-03 이름 붙은 묶음의 값(바뀌면 사용처 전부가 같이 바뀐다)
//   CSG-04 남은 인라인 상태 목록은 파일별 상한 이하 — 한 곳에서만 뜻이 있는 목록 · 원문 시험이 줄을 고정한 목록. 새로 적지 말고 statuses.ts 에 이름을 붙인다.
const PAT_ANY = /\[\s*"(PENDING|CONFIRMED|CONTRACT_PENDING|CANCELED|AUTO_CANCELED|REJECTED|INVITED|EXPIRED|APPROVED|AUTO_APPROVED)"(,\s*"[A-Z_]+")+\s*\]/g;
const CEILING_ANY = {
  "application/apply_to.ts": 2, "application/invitation.ts": 2, "application/invite_candidates.ts": 1,
  "application/queries.ts": 1, "application/reassignment.ts": 1, "attendance/noshow_scan.ts": 1,
  "common/application.ts": 1, "consent_r4.ts": 1, "contract/renewal.ts": 2, "contract/termination.ts": 1,
  "notification/scheduler_contract.ts": 4, "posting/shared.ts": 2, "posting/slots.ts": 1, "posting/slot_close.ts": 1,
  "posting/to_update.ts": 3, "profile/account_cleanup.ts": 2, "wage/payroll_transfer.ts": 1, "wage/tax_identity.ts": 1,
};

test("CSG-03 이름 붙은 상태 묶음", () => {
  assert.deepStrictEqual(statuses.ENDED_APPLICATION_STATUSES, ["CANCELED", "AUTO_CANCELED", "REJECTED"]);
  assert.deepStrictEqual(statuses.ENDED_OR_EXPIRED_APPLICATION_STATUSES, ["CANCELED", "AUTO_CANCELED", "REJECTED", "EXPIRED"]);
  assert.deepStrictEqual([...statuses.ALL_APPLICATION_STATUSES].sort(),
    ["AUTO_CANCELED", "CANCELED", "CONFIRMED", "CONTRACT_PENDING", "EXPIRED", "INVITED", "PENDING", "REJECTED"]);
  assert.deepStrictEqual(statuses.RESIGN_REQUEST_STATUSES, ["PENDING", "APPROVED", "REJECTED", "AUTO_APPROVED"]);
});

test("CSG-04 남은 인라인 상태 목록 상한", () => {
  const over = [];
  const walk = (d) => {
    for (const e of fs.readdirSync(d, {withFileTypes: true})) {
      const p = path.join(d, e.name);
      if (e.isDirectory()) walk(p);
      else if (p.endsWith(".ts")) {
        const rel = path.relative(SRC, p).split(path.sep).join("/");
        if (rel === "common/statuses.ts") continue;
        const n = (fs.readFileSync(p, "utf8").match(PAT_ANY) || []).filter((x) => !new RegExp(PAT.source).test(x)).length;
        if (n > (CEILING_ANY[rel] ?? 0)) over.push(`${rel} ${n}`);
      }
    }
  };
  walk(SRC);
  assert.deepStrictEqual(over, [], "새 상태 목록은 common/statuses.ts 에 이름을 붙여 쓴다");
});
