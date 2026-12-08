// [12-06 FSM P7 · 판정 FSM_policy_bundle_decision_1 P7 · A-2 ①④⑤] 서버 알림 생산자 계약.
const {test} = require("node:test");
const assert = require("node:assert/strict");
const fs = require("fs");
const path = require("path");
const rd = (p) => fs.readFileSync(path.join(__dirname, "..", "src", p), "utf8");

test("NP7S-1 미서명 계약 무효 관리자 알림 = contractVoidedAdmin + admin", () => {
  const s = rd("common/contract.ts");
  const i = s.indexOf('type: "contractVoidedAdmin",');
  assert.ok(i > 0);
  assert.match(s.slice(i, i + 200), /category: "admin",/);
  assert.ok(!/type: "applicationCanceled",\s*\n[^\n]*\n?\s*title: "[^"]*계약/.test(s), "applicationCanceled 재사용 0");
  assert.ok(!s.includes('type: "contractVoided",\n            category: "admin"'), "근로자 type 재사용 0");
});

test("NP7S-2 FCM data 에 문서 category 보존 · 알림 설정 분류", () => {
  const s = rd("notification/fcm.ts");
  const i = s.indexOf("fcmData.category = notificationData.category;");
  assert.ok(i > 0);
  assert.ok(i < s.indexOf("sendEachForMulticast("), "발송 전에 싣는다");
  assert.match(s, /contractVoidedAdmin:\s+"contractAlert"/);
});

test("NP7S-3 양방향 type 관리자 사본 category", () => {
  const t = rd("contract/termination.ts");
  assert.match(t, /category: t\.data\.screen === "fixedWorker" \? "admin" : "personal",/);
  assert.match(t, /type: "terminationRejected",\s*\n\s*category: adminRequested \? "admin" : "personal",/);
  assert.match(t, /type: "resignRequested",\s*\n\s*category: "admin",/);
  assert.match(t, /type: "resignApproved",\s*\n\s*category: "personal",/);
  const s = rd("notification/scheduler_contract.ts");
  assert.match(s, /category: "admin",[^\n]*\n\s*title: "계약해지 자동 승인",/);
  assert.match(s, /category: "personal",[^\n]*\n\s*title: "계약해지 자동 승인",/);
  assert.match(s, /category: "admin",[^\n]*\n\s*title: "퇴사 요청 자동 승인",/);
  assert.match(s, /category: "personal",[^\n]*\n\s*title: "퇴사 요청 자동 승인",/);
});

test("NP7S-4 블랙리스트 알림 단일 focus applicationId (배열 유지)", () => {
  const s = rd("business/blacklist.ts");
  assert.match(s, /applicationId: appIds\[0\], applicationIds: appIds\.slice\(0, 20\)/);
});
