// common/attendance.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {HttpsError} from "firebase-functions/v2/https";
import * as admin from "firebase-admin";
import {srvQueryAllDocs} from "./errors";
import {db} from "./firebase";
import {ATTENDANCE_NON_WORK_STATUSES, WAGE_SETTLEMENT_STARTED_STATUSES} from "./statuses";
import {kstYmdCompact, srvKstDateNum, srvKstDayStartMs} from "./kst";

/**
 * [R7-7] 이 확정 지원서가 **오늘** 좌석을 차지하는가.
 *
 *   `_syncTOCounters` 안에만 있던 판정을 꺼냈다 — 슬롯 카운터를 쓰는 곳이
 *   둘이 되었으므로(트리거·재집계) 규칙이 한 벌이어야 한다.
 *   `ApplicationModel.occupiesSeatOn` · `srvLongTermEligibleOnDay` 와 같은 식이고
 *   새 규칙을 만들지 않는다. 기간을 모르면 좌석을 빼앗지 않는다.
 *
 * @param {FirebaseFirestore.DocumentSnapshot} d 지원서 문서
 * @return {boolean} 오늘 좌석 점유 여부
 */
function srvOccupiesSeatToday(d: FirebaseFirestore.DocumentSnapshot): boolean {
  if (d.get("type") !== "long_term") return true;
  const end = (d.get("actualResignDate") ??
    d.get("workEndDate")) as admin.firestore.Timestamp | undefined;
  if (!end || typeof end.toDate !== "function") return true;
  return srvKstDateNum(end.toDate()) >= srvKstDateNum(new Date());
}

type SrvActualWorkVerdict = {
  started: boolean;
  /** CHECKED_IN | WAGE_SETTLED | null */
  reason: string | null;
  attendanceId: string | null;
};

const SRV_NO_ACTUAL_WORK: SrvActualWorkVerdict =
  {started: false, reason: null, attendanceId: null};

/**
 * attendance 문서 하나가 실근무 개시를 뜻하는지 판정한다 (순수 함수).
 *
 * @param {admin.firestore.DocumentData | undefined} attData attendance 데이터
 * @return {string | null} 실근무면 사유 코드, 아니면 null
 */
function srvActualWorkReasonOf(
  attData: admin.firestore.DocumentData | undefined
): string | null {
  if (!attData) return null;
  const st = (attData["status"] as string | undefined) ?? "";
  // (1) 비근무 terminal 기록이 최우선 — NO_SHOW의 wageStatus:"confirmed"보다 먼저.
  if (ATTENDANCE_NON_WORK_STATUSES.includes(st)) return null;
  // (2) 출근 시각이 있으면 실근무 개시.
  if (attData["checkIn"] != null) return "CHECKED_IN";
  // (3) 정산이 시작됐으면 실근무로 본다.
  const ws = (attData["wageStatus"] as string | undefined) ?? "";
  if (WAGE_SETTLEMENT_STARTED_STATUSES.includes(ws)) return "WAGE_SETTLED";
  return null;
}

async function srvActualWorkAttendanceRefs(
  applicationId: string,
  appData: admin.firestore.DocumentData
): Promise<FirebaseFirestore.DocumentReference[]> {
  const kstDateStr = (ms: number) => kstYmdCompact(ms);

  const byId = new Map<string, FirebaseFirestore.DocumentReference>();

  // 결정적 id — 근무일 + 오늘(장기 근무의 당일 체크인).
  const wd = appData["workDate"] as admin.firestore.Timestamp | undefined;
  const deterministic = [
    ...(wd ? [`${applicationId}_${kstDateStr(wd.toMillis())}`] : []),
    `${applicationId}_${kstDateStr(Date.now())}`,
  ];
  for (const id of deterministic) {
    byId.set(id, db.collection("attendance").doc(id));
  }

  // 이미 존재하는 row — legacy docId·수동 생성 건을 포함한다.
  // [server_297 · H3 같은 꼴] 예전: limit(20) 한 페이지(문서 id 순) — 장기 근무처럼 근태가 20건을 넘으면 실근무 기록이
  //   그 밖에 있을 수 있어 '실근무 없음'으로 취소될 수 있었다. 끝까지 읽고, 실근무 흔적이 있는 row 와 처음 20건을 넘긴다
  //   (거래 read-set 크기 유지). 2000건을 넘으면 판정하지 않는다(던짐 → 호출자는 보존으로 처리).
  const all = await srvQueryAllDocs(db.collection("attendance").where("applicationId", "==", applicationId), 200, 2000);
  if (all.truncated) throw new Error(`[actualWork] ${applicationId} 근태가 너무 많아 판정 불가`);
  all.docs.forEach((doc, i) => {
    if (i < 20 || srvActualWorkReasonOf(doc.data())) byId.set(doc.id, doc.ref);
  });

  return [...byId.values()];
}

/**
 * [R5.3E.1] 이미 실제 근무가 시작된 지원서인가 — 서버 권위 판정.
 *
 * transaction 밖의 pre-check용이다. 실제 차단은 이 판정을 transaction
 * 안에서 다시 확인하는 곳(srvAssertNoActualWorkInTx)이 담당한다.
 *
 * @param {string} applicationId 지원서 문서 ID
 * @param {admin.firestore.DocumentData} appData 지원서 데이터
 * @return {Promise<SrvActualWorkVerdict>} 판정 결과
 */
async function srvHasActualWorkStarted(
  applicationId: string,
  appData: admin.firestore.DocumentData
): Promise<SrvActualWorkVerdict> {
  const refs = await srvActualWorkAttendanceRefs(applicationId, appData);
  if (refs.length === 0) return SRV_NO_ACTUAL_WORK;
  const snaps = await db.getAll(...refs);
  for (const snap of snaps) {
    if (!snap.exists) continue;
    const reason = srvActualWorkReasonOf(snap.data());
    if (reason) return {started: true, reason, attendanceId: snap.id};
  }
  return SRV_NO_ACTUAL_WORK;
}

/**
 * transaction 안에서 실근무 개시 여부를 재확인하고, 시작됐으면 throw한다.
 *
 * refs를 transaction이 읽으므로 cancel ‖ check-in은 같은 문서를 두고
 * 직렬화된다 — checked-in + canceled 동시 성립이 불가능해진다.
 *
 * @param {FirebaseFirestore.Transaction} tx 실행 중인 transaction
 * @param {FirebaseFirestore.DocumentReference[]} refs 읽을 attendance ref들
 * @param {string} message 차단 시 사용자에게 보일 문구
 * @return {Promise<void>}
 */
async function srvAssertNoActualWorkInTx(
  tx: FirebaseFirestore.Transaction,
  refs: FirebaseFirestore.DocumentReference[],
  message: string
): Promise<void> {
  if (refs.length === 0) return;
  const snaps = await Promise.all(refs.map((r) => tx.get(r)));
  for (const snap of snaps) {
    if (!snap.exists) continue;
    const reason = srvActualWorkReasonOf(snap.data());
    if (reason) {
      throw new HttpsError("failed-precondition", message);
    }
  }
}

/** 실근무 개시 이후 일반 확정취소를 막을 때 쓰는 단일 문구. */
const ACTUAL_WORK_BLOCK_MESSAGE =
  "이미 근무가 시작된 건은 확정을 취소할 수 없습니다. " +
  "근태 수정 또는 급여 처리 화면에서 처리해주세요.";

/**
 * "HH:MM" + 근무일(KST 자정 기준 ms) → 예정 시작 절대시각(ms).
 *
 * @param {number} workDateMs 근무일 KST 자정의 epoch ms
 * @param {unknown} startTime "HH:MM" 문자열로 기대되는 값
 * @return {number | null} 해석 실패 시 null
 */
function srvShiftStartMsFrom(workDateMs: number, startTime: unknown): number | null {
  if (typeof startTime !== "string" || !/^\d{1,2}:\d{2}$/.test(startTime)) return null;
  const [hh, mm] = startTime.split(":").map(Number);
  if (!Number.isFinite(hh) || !Number.isFinite(mm)) return null;
  return workDateMs + (hh * 60 + mm) * 60000;
}

/**
 * [ISG2] 초대 수락 guard 전용 — 근무 시작시각 해석 **결과와 이유**.
 *
 *   `srvShiftStartFromSlotData` 는 "모르면 null" 이다. 취소 cutoff·노쇼
 *   판정처럼 **모름을 위반으로 삼지 않아야 하는** 자리에서는 그게 맞다.
 *   그러나 수락 guard 는 반대다 — 모르면 근무 시작 판정을 통째로 건너뛰고
 *   **근무가 끝난 뒤에도 CONFIRMED 가 만들어진다**. 그래서 guard 는
 *   `ok:false` + 이유를 받아 **거절**한다(fail-closed).
 */
type GuardShiftReason =
  | "SLOT_REF_BROKEN"      // slotId 는 있는데 toId 가 없다
  | "SLOT_MISSING"         // 가리키는 slot 문서가 없다
  | "SLOT_DATE_MISSING"    // slot 에 canonical 날짜가 없다
  | "WD_MISMATCH"          // slot 에 업무가 있는데 이 지원서의 것이 없다
  | "START_TIME_INVALID"   // "HH:MM" 로 해석되지 않는다
  | "WORKDATE_MISSING"     // slot 도 없고 workDate 도 없다
  | "WORKDATE_NONCANONICAL"; // workDate 가 KST 자정이 아니다(오염 snapshot)

type GuardShiftStart =
  | {ok: true; startMs: number; source: "SLOT_WD" | "SLOT_LEGACY" | "APP_LEGACY"}
  | {ok: false; reason: GuardShiftReason};

/**
 * [ISG2] 신뢰 순서는 **slot → 지원서 snapshot** 이다.
 *
 *   근거(DEV 실측): `applications` 38건 중 workDate 가 KST 자정이 아닌
 *   오염 문서가 4건 있었고, 그 4건 모두 대응하는 `slot.date` 는 정확히
 *   KST 자정이었다(오차 +9h 는 지원서 쪽에만 있었다). 즉 오염된 적이
 *   있는 쪽은 지원서 snapshot 이고, slot 은 한 번도 오염되지 않았다.
 *   게다가 `callableInviteWorker` 는 생성 시점에 `WD-SLOT-PARITY` 로
 *   두 날짜의 일치를 강제한다 — slot 이 canonical 이다.
 *
 *   그래서 slotId 가 있으면 **지원서 workDate 로 되돌아가지 않는다.**
 *   되돌아가는 순간 오염 4건과 같은 문서가 9시간 늦게 닫히는 문을 얻는다.
 *
 * @param {FirebaseFirestore.DocumentData} appData 초대 지원서 데이터
 * @param {boolean} slotExists 슬롯 문서 존재 여부(호출자가 읽어 전달)
 * @param {Record<string, unknown>|undefined} slotData 슬롯 문서 데이터
 * @return {GuardShiftStart} 해석 결과 또는 거절 이유
 */
function srvResolveGuardShiftStart(
  appData: FirebaseFirestore.DocumentData,
  slotExists: boolean,
  slotData: Record<string, unknown> | undefined
): GuardShiftStart {
  const slotId = appData["slotId"] as string | undefined;
  if (slotId) {
    if (!appData["toId"]) return {ok: false, reason: "SLOT_REF_BROKEN"};
    if (!slotExists) return {ok: false, reason: "SLOT_MISSING"};
    const slotDate =
      slotData?.["date"] as admin.firestore.Timestamp | undefined;
    if (!slotDate || typeof slotDate.toMillis !== "function") {
      return {ok: false, reason: "SLOT_DATE_MISSING"};
    }
    const dayMs = slotDate.toMillis();
    const wds = (slotData?.["workDetails"] as Array<Record<string, unknown>>
      | undefined) ?? [];
    if (wds.length === 0) {
      // workDetails 자체가 없는 슬롯은 그 모델 이전의 **정상 legacy** 다.
      //   불일치가 아니라 부재다 — 날짜는 canonical slot.date 를 쓰고
      //   시각만 근로자에게 제시된 snapshot 에서 읽는다.
      const legacyMs = srvShiftStartMsFrom(dayMs, appData["startTime"]);
      if (legacyMs == null) return {ok: false, reason: "START_TIME_INVALID"};
      return {ok: true, startMs: legacyMs, source: "SLOT_LEGACY"};
    }
    const appWdId = appData["wdId"] as string | undefined;
    const appWorkDetailId = appData["workDetailId"] as string | undefined;
    let matched: Record<string, unknown> | undefined;
    if (appWdId) matched = wds.find((wd) => wd["wdId"] === appWdId);
    if (!matched && appWorkDetailId) {
      matched = wds.find((wd) =>
        `${wd["workType"]}_${wd["startTime"]}_${wd["endTime"]}` ===
          appWorkDetailId);
    }
    // 업무 목록이 있는데 이 초대의 업무를 못 찾는다 = 관계 불일치.
    //   "첫 번째 업무"로 추측하지 않고, snapshot 으로도 되돌아가지 않는다.
    if (!matched) return {ok: false, reason: "WD_MISMATCH"};
    const ms = srvShiftStartMsFrom(dayMs, matched["startTime"]);
    if (ms == null) return {ok: false, reason: "START_TIME_INVALID"};
    return {ok: true, startMs: ms, source: "SLOT_WD"};
  }

  // slot 없는 단기 초대 — 지원서 snapshot 이 유일한 기록이다.
  //   다만 **정상 legacy 로 입증된 경우에만** 쓴다: canonical workDate 는
  //   KST 자정이다. 아니면 오염 snapshot 이므로 판정 근거로 쓰지 않는다.
  const wd = appData["workDate"] as admin.firestore.Timestamp | undefined;
  if (!wd || typeof wd.toMillis !== "function") {
    return {ok: false, reason: "WORKDATE_MISSING"};
  }
  const wdMs = wd.toMillis();
  if (srvKstDayStartMs(wdMs) !== wdMs) {
    return {ok: false, reason: "WORKDATE_NONCANONICAL"};
  }
  const ms = srvShiftStartMsFrom(wdMs, appData["startTime"]);
  if (ms == null) return {ok: false, reason: "START_TIME_INVALID"};
  return {ok: true, startMs: ms, source: "APP_LEGACY"};
}

/**
 * 약속된 근무 시작 시각(HH:MM).
 *
 * [R6.0A] 인가의 기준은 **약속**이지 클라이언트가 보낸 값이 아니다.
 *   우선순위: Application snapshot → Contract snapshot.
 *   공고(TO/slot)의 현재 값은 읽지 않는다 — 확정 뒤 공고를 고쳐도
 *   이미 성립한 약속의 시간 권위는 바뀌지 않아야 한다.
 *   둘 다 없으면 "모른다"이고, 모르는 경계로 유급근로를 열어주지 않는다.
 *
 * @param {string} applicationId 지원서 ID
 * @param {FirebaseFirestore.DocumentData} appData 지원서 데이터
 * @return {Promise<string>} "HH:MM"
 */
async function srvCommittedStartTime(
  applicationId: string,
  appData: FirebaseFirestore.DocumentData
): Promise<string> {
  const HHMM = /^([01]\d|2[0-3]):[0-5]\d$/;
  const fromApp = appData["startTime"];
  if (typeof fromApp === "string" && HHMM.test(fromApp)) return fromApp;
  const con = await db.collection("employment_contracts")
    .where("applicationId", "==", applicationId).limit(1).get();
  if (!con.empty) {
    const snapObj = con.docs[0].data()["snapshot"];
    const fromCon = (snapObj as Record<string, unknown> | undefined)?.["startTime"];
    if (typeof fromCon === "string" && HHMM.test(fromCon)) return fromCon;
  }
  throw new HttpsError(
    "failed-precondition",
    "이 근무의 시작 시간이 확인되지 않아 출근을 처리할 수 없습니다. " +
    "관리자에게 문의해주세요."
  );
}

// [R7-PAYROLL-POLICY.4] 급여에 실제로 영향하는 근태 기준 — 이 7개가 전부다.
//
//   조출·지각·연장·조퇴 반올림은 모두 **인정 근로시간**을 바꾸고 그대로
//   금액이 된다. 그래서 이 숫자들은 운영 설정이 아니라 **임금 산정 조건**이다
//   (`buildCompensationSnapshot` 의 휴게·야간·통상시급과 같은 분류).
//
//   목록과 기본값을 한 곳에만 둔다 — snapshot 을 만드는 쪽과 확인 여부를
//   판정하는 쪽이 다른 집합을 보면 "확인된 정책" 과 "적용된 정책" 이 갈라진다.
const ATTENDANCE_POLICY_MATERIAL_FIELDS = [
  "earlyWindow",
  "earlyArrivalUnit",
  "lateGrace",
  "lateUnit",
  "lateWindow",
  "overtimeUnit",
  "earlyLeaveUnit",
] as const;

/**
 * [R7-PAYROLL-POLICY.4B] 정책 확인 기록의 **행위자 종류**.
 *
 *   사업장 소유자/공동관리자(`businesses.ownerId` · `adminIds`)만 사업장의
 *   정책 채택을 결정할 수 있다. 값이 하나뿐인 enum 인 이유는, 지금
 *   **인정되는 종류가 하나**라는 사실 자체가 계약이기 때문이다. 다른 종류를
 *   추가하려면 gate 를 함께 고쳐야 하고, 그때 이 상수가 그 자리를 보여준다.
 */
const POLICY_ACTOR_BUSINESS_ADMIN = "business_admin";

/** Dart `AttendanceRules` 와 같은 기본값. 두 벌이 되면 정책이 갈라진다. */
const ATTENDANCE_POLICY_DEFAULTS: Record<string, number> = {
  earlyWindow: 30,
  earlyArrivalUnit: 30,
  lateGrace: 5,
  lateUnit: 30,
  lateWindow: 30,
  overtimeUnit: 10,
  earlyLeaveUnit: 30,
};

/**
 * 저장된 규칙에서 한 항목의 **유효값**을 읽는다(없으면 ALfit 기본값).
 * @param {Record<string, unknown>} rules 사업장 `attendanceRules`
 * @param {string} key 항목 이름
 * @return {number} 유효값
 */
function srvAttendancePolicyValue(
  rules: Record<string, unknown>,
  key: string
): number {
  const v = rules[key];
  return typeof v === "number" ? v : ATTENDANCE_POLICY_DEFAULTS[key];
}

/**
 * [R7-PAYROLL-POLICY.4] 사업장이 이 기준을 **자기 기준으로 확인했는가.**
 *
 *   `policySource` 는 값의 **출처**일 뿐 확인 행위가 아니다. ALfit 기본값을
 *   그대로 쓰기로 한 것도 사업장의 결정이므로, 출처와 별개로 확인 증거가
 *   있어야 그 정책의 책임이 사업장에 귀속된다.
 *
 *   확인 기록은 **확인한 7개 숫자를 함께 담는다.** 그래서 나중에 값이
 *   바뀌면(어떤 경로로 바뀌든) 기록이 저절로 낡아 미확인으로 떨어진다 —
 *   과거의 확인을 새 정책의 확인으로 재사용하지 않는다. 별도 revision
 *   시스템을 만들지 않고도 같은 보장을 얻는다.
 *
 *   `null` 은 통과다. 두 이유를 구별해 돌려준다:
 *     `NO_ATTENDANCE_POLICY`            — 기준 자체가 없다
 *     `ATTENDANCE_POLICY_NOT_CONFIRMED` — 기준은 있으나 확인되지 않았거나
 *                                          확인 이후 값이 바뀌었다
 *
 * @param {FirebaseFirestore.DocumentData | undefined} bizData 사업장 문서
 * @return {string | null} 막힌 이유 코드, 통과면 null
 */
function srvAttendancePolicyBlock(
  bizData: FirebaseFirestore.DocumentData | undefined
): string | null {
  const raw = bizData?.["attendanceRules"];
  if (raw == null || typeof raw !== "object") return "NO_ATTENDANCE_POLICY";

  // 확인 기록이 **지금 저장된 7개 숫자**를 덮는가. 하나라도 다르면 그 확인은
  //   이 정책의 확인이 아니다.
  //   [R7-PAYROLL-POLICY.4A] 비교는 지원서별 확인과 **같은 함수**를 쓴다 —
  //   두 벌이 되면 gate 마다 다른 말을 하게 된다.
  if (srvPolicyEvidenceCovers(
    bizData?.["attendancePolicyConfirmation"],
    raw as Record<string, unknown>, "confirmedAt", "confirmedBy")) {
    return null;
  }
  return "ATTENDANCE_POLICY_NOT_CONFIRMED";
}

/**
 * [R7-PAYROLL-POLICY.4A] 어떤 확인 기록이 **이 7개 숫자**를 덮는가.
 *
 *   사업장 확인(`attendancePolicyConfirmation`)과 지원서별 확인
 *   (`attendancePolicyAcknowledgement`)이 같은 모양이라 같은 비교를 쓴다.
 *   actor/시각 키 이름만 다르다 — 담는 그릇이 다르므로 이름도 다른 쪽이
 *   읽기 쉽고, 비교 로직을 두 벌로 만들지 않는다.
 *
 * @param {unknown} evidence 확인 기록(7개 숫자 + actor + 시각)
 * @param {Record<string, unknown>} target 덮어야 할 7개 숫자의 출처
 * @param {string} atKey 시각 필드 이름
 * @param {string} byKey actor 필드 이름
 * @return {boolean} 이 기록이 target 을 덮으면 true
 */
function srvPolicyEvidenceCovers(
  evidence: unknown,
  target: Record<string, unknown>,
  atKey: string,
  byKey: string
): boolean {
  if (evidence == null || typeof evidence !== "object") return false;
  const e = evidence as Record<string, unknown>;
  const by = e[byKey];
  if (e[atKey] == null || typeof by !== "string" || by.length === 0) {
    return false;
  }
  // [R7-PAYROLL-POLICY.4B] **사업장 측 행위자**의 확인만 인정한다.
  //
  //   "이 기능을 실행할 수 있다" 와 "사업장이 이 정책을 채택했다" 는 다른
  //   사실이다. 플랫폼 운영자(SUPER_ADMIN)가 기술적으로 호출할 수 있다는
  //   이유로 그 행위를 사업장의 선택으로 읽으면 책임 귀속이 위조된다.
  //   계약서 날인이 **누가 발송했는지가 아니라 사업장 사업주의 것**이어야
  //   하는 것과 같은 규칙이다(P4.4C-SIGNER-01).
  //
  //   그래서 기록 자체가 행위자의 **종류**를 담고, gate 는 그것을 본다.
  //   이 필드가 없는 기록(이 Phase 이전에 쓰인 것)은 행위자가 사업장 측
  //   이었음을 증명할 수 없으므로 인정하지 않는다 — 다시 확인하면 된다.
  if (e["actorRole"] !== POLICY_ACTOR_BUSINESS_ADMIN) return false;
  for (const k of ATTENDANCE_POLICY_MATERIAL_FIELDS) {
    if (e[k] !== srvAttendancePolicyValue(target, k)) return false;
  }
  return true;
}

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  srvOccupiesSeatToday,
  srvActualWorkReasonOf,
  srvActualWorkAttendanceRefs,
  srvHasActualWorkStarted,
  srvAssertNoActualWorkInTx,
  ACTUAL_WORK_BLOCK_MESSAGE,
  srvShiftStartMsFrom,
  srvResolveGuardShiftStart,
  srvCommittedStartTime,
  ATTENDANCE_POLICY_MATERIAL_FIELDS,
  POLICY_ACTOR_BUSINESS_ADMIN,
  srvAttendancePolicyValue,
  srvAttendancePolicyBlock,
  srvPolicyEvidenceCovers,
};
