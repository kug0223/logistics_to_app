// common/application.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {HttpsError} from "firebase-functions/v2/https";
import * as admin from "firebase-admin";
import {
  isLongTermCommitment,
  longTermCommitmentOnDay,
  longTermConflictDay,
  longTermEligibleOnDay,
  OPEN_ENDED_DAY_NUM,
  addDaysToDayNum,
  shiftCommitmentDays,
  weekdayOfDayNum,
} from "../commitment_dates";
import {
  srvActualWorkAttendanceRefs,
  srvActualWorkReasonOf,
  srvResolveGuardShiftStart,
  srvShiftStartMsFrom,
} from "./attendance";
import {srvDeletionBarrierExistsInTx} from "./callable";
import {srvConsentCoversApplicantReview} from "./consent";
import {srvCancelContractVoidInTx, srvPrepareCancelContractVoid} from "./contract";
import {db} from "./firebase";
import {
  NOTIF_JOB_COL,
  srvActivationGeneration,
  srvNotificationJobDoc,
  srvPersistNotificationInTx,
  srvScheduleConflictNotificationId,
} from "./notify";
import {APPLICANT_REVIEW_STATUSES, CONFIRMED_STATUSES} from "./statuses";
import {_timeToMinutes, srvKstDateNum, srvKstDayStartMs} from "./kst";
import {getWorkDetailCount} from "./to_counters";

// [R7-APPLICATION-LIFECYCLE.1C.1] 아래 다섯 자리는 `commitment_dates` 모듈로
//   위임한다. 식을 여기에 다시 적지 않는다 — 같은 약속의 날짜를 네 코드가
//   다르게 읽던 것이 이번 결함의 뿌리였다. 이름은 기존 호출자를 위해 둔다.

/** 종료일을 모르는 약속의 방어적 상한. */
const SRV_OPEN_ENDED_DAY_NUM = OPEN_ENDED_DAY_NUM;

/** 이 지원서가 장기 약속인가. */
const srvIsLongTermCommitment = isLongTermCommitment;

/** 이 장기 약속이 그 KST 날짜를 차지하는가 — 겹침 판정용. */
const srvLongTermCommitmentOnDay = longTermCommitmentOnDay;

/** 두 장기 약속이 실제로 같은 날 겹치는가(추가근무·휴무 반영). */
const srvLongTermConflictDay = longTermConflictDay;

/** 이 장기 지원서의 근로자가 그 KST 날짜에 근무 대상인가. */
const srvLongTermEligibleOnDay = longTermEligibleOnDay;

// ═══════════════════════════════════════════════════════════
// [LIFECYCLE-ACTUAL-WORK-INTEGRITY-R0] 일괄 취소에서 실근무를 건너뛴다
//
//   확정을 되돌리는 **단건** writer들은 R5.3E.1 경계를 지킨다. 그런데
//   lifecycle writer는 그 경계를 몰랐다 — 계정 탈퇴·사업장 비활성화·
//   사업장 삭제·공고 삭제가 businessId/uid/toId로 CONFIRMED를 통째로
//   긁어 CANCELED로 덮고 좌석까지 반납했다. 이미 출근한 사람, 급여가
//   확정된 사람이 그 안에 섞여 있었다.
//
//   ── 고용관계의 끝 ≠ 일한 적 없음 ──────────────────────────
//
//   사업장이 문을 닫는 것과 그 사람이 그날 일했다는 사실은 다른 층이다.
//   앞의 것은 바뀌지만 뒤의 것은 바뀌지 않는다. 미래 약속은 접어도
//   지나간 근무는 접을 수 없다.
//
//   ── 왜 차단이 아니라 건너뛰기인가 ─────────────────────────
//
//   단건 취소는 사람이 버튼을 누르는 행위라 거절하면 된다. 일괄 처리는
//   수백 건을 한 번에 도는 작업이고, 한 건 때문에 전체를 세우면 나머지
//   정상 건까지 정리되지 않는다. 그래서 그 건만 **그대로 둔다** —
//   상태도, 좌석도 건드리지 않는다.
//
//   ── 모르면 건너뛴다 ───────────────────────────────────────
//
//   attendance를 읽지 못한 것은 "근무가 없다"가 아니다. 읽기 실패를
//   근무 없음으로 읽으면 장애가 곧 기록 파괴가 된다. UNKNOWN은 보존
//   쪽으로 넘긴다.
// ═══════════════════════════════════════════════════════════

/** 일괄 lifecycle 취소에서 제외된 지원서. */
type SrvPreservedApp = {id: string; reason: string};

// ── [R0.1] pre-read 와 commit 사이의 창을 없앤다 ───────────────
//
//   R0 는 "먼저 판정하고 나중에 batch 로 쓴다" 였다. 그 사이에 체크인이
//   commit 되면 낡은 판정이 그대로 쓰인다 — 출근했는데 취소된 상태가
//   남는다.
//
//   그래서 판정과 쓰기를 **같은 트랜잭션 안**에 둔다. 읽는 ref 에는
//   `{applicationId}_{오늘}` 결정적 id 가 포함되므로, 체크인이 쓰는 바로
//   그 문서를 이 트랜잭션도 읽는다. 둘은 같은 문서를 두고 직렬화되고,
//   "출근 + 취소" 가 동시에 성립하는 경로가 사라진다.
//
//   단건 writer 가 쓰는 srvAssertNoActualWorkInTx 와 같은 원리다 —
//   다른 점은 거절 대신 **그 건만 건너뛴다**는 것뿐이다(§8).

/** 한 건의 lifecycle 취소 결과. */
type SrvLifecycleCancelOutcome = "canceled" | "preserved" | "skipped";

/**
 * 지원서 한 건을 commit 시점 재검증과 함께 취소한다.
 *
 * @param {FirebaseFirestore.QueryDocumentSnapshot} doc 취소 후보
 * @param {Record<string, unknown>} cancelData 적용할 필드
 * @param {string[]} allowedStatuses 이 상태일 때만 취소한다
 * @return {Promise<SrvLifecycleCancelOutcome>} 결과
 */
type SrvLifecycleCancelExt = {
  // [판정296 §2-5 K-1c · P2(b)] 이 취소가 끊는 미서명 계약 무효 + 사업주 영속 알림(같은 거래)
  voidContracts?: {reason: string};
  // [판정296 정책 P3] 취소와 같은 거래에서 그 지원서의 열람권(auto_ · 개인 approved) 영속 회수
  revokeGrants?: boolean;
  // [판정296 §2-6 C1 · P4] 실제 좌석 기여 반납(같은 거래 · srvPrepareSeatReturnInTx)
  returnSeat?: boolean;
};
async function srvAppGrantRefs(appId: string, workerUid: unknown): Promise<FirebaseFirestore.DocumentReference[]> {
  const out = [db.collection("idCardAccessRequests").doc(`auto_${appId}`)];
  if (typeof workerUid === "string" && workerUid.length > 0) {
    const pg = await db.collection("idCardAccessRequests").where("applicationId", "==", appId)
      .where("targetUserId", "==", workerUid).where("status", "==", "approved").get();
    for (const d of pg.docs) if (d.id !== `auto_${appId}`) out.push(d.ref);
  }
  return out;
}
async function srvLifecycleCancelOne(
  doc: FirebaseFirestore.QueryDocumentSnapshot,
  cancelData: Record<string, unknown>,
  allowedStatuses: string[],
  ext: SrvLifecycleCancelExt = {},
): Promise<SrvLifecycleCancelOutcome> {
  // 쿼리는 트랜잭션 안에서 쓸 수 없다 — ref 확보만 밖에서 한다.
  // 결정적 id(오늘·근무일)가 포함되므로 "아직 없는" 체크인 문서도 읽는다.
  const refs = await srvActualWorkAttendanceRefs(doc.id, doc.data());
  // [판정296 §2-5 K-1c · P2(b)] 이 취소가 끊는 미서명 계약 후보(ref 만 밖에서 — 판정은 거래 안).
  const cPrep = ext.voidContracts ? await srvPrepareCancelContractVoid(doc.id) : null;
  const grantRefs = ext.revokeGrants ? await srvAppGrantRefs(doc.id, doc.get("uid")) : [];
  return db.runTransaction(async (tx) => {
    const fresh = await tx.get(doc.ref);
    if (!fresh.exists) return "skipped";
    const st = (fresh.get("status") as string | undefined) ?? "";
    if (!allowedStatuses.includes(st)) return "skipped";
    const snaps = await Promise.all(refs.map((r) => tx.get(r)));
    for (const s of snaps) {
      if (!s.exists) continue;
      if (srvActualWorkReasonOf(s.data())) return "preserved";
    }
    const cWrite = cPrep && ext.voidContracts ? await srvCancelContractVoidInTx(tx, fresh, cPrep, ext.voidContracts.reason) : null;
    const grants = grantRefs.length > 0 ? await tx.getAll(...grantRefs) : [];
    const seat = ext.returnSeat ? await srvPrepareSeatReturnInTx(tx, [fresh]) : null;
    tx.update(doc.ref, cancelData);
    if (seat && seat.seatAppIds.has(doc.id)) {
      tx.update(doc.ref, {confirmedDecrementedAt: admin.firestore.FieldValue.serverTimestamp()}); // [C1] 좌석 반납 멱등 표식
    }
    if (cWrite) cWrite();
    for (const g of grants) {
      if (g.exists && g.get("status") === "approved") {
        tx.update(g.ref, {status: "revoked", revokedAt: admin.firestore.FieldValue.serverTimestamp(),
          revokeReason: "APPLICATION_CANCELED"});
      }
    }
    if (seat) seat.apply();
    return "canceled";
  });
}

/** 일괄 lifecycle 취소 결과 집계. */
type SrvLifecycleCancelReport = {
  canceled: FirebaseFirestore.QueryDocumentSnapshot[];
  preserved: SrvPreservedApp[];
  skipped: string[];
  /**
   * [R7-P4.4E.11A.3 §17] 트랜잭션이 **실패해서** 판정하지 못한 건의 id.
   *
   *   이 건들은 `preserved` 에도 **그대로 남는다** — 분류를 바꾸지 않는다.
   *   `preserved` 를 "손대지 않을 건"으로 읽는 호출자(TO 삭제)가 있고,
   *   실패를 그 보호에서 빼면 실근무 여부를 모르는 건을 강제 취소하게 된다.
   *   그건 이 helper 가 애초에 막으려던 것이다(ERROR ≠ ZERO).
   *
   *   그래서 이 배열은 **추가 신호**일 뿐이다: 읽고 싶은 호출자만 읽는다.
   *   사업장 삭제는 이것을 재시도 사유로 쓴다 — 지원서가 확정 상태로
   *   남았는데 사업장이 사라지면 business truth 가 갈라지기 때문이다.
   */
  failed: string[];
};

/**
 * 여러 지원서를 lifecycle 사유로 취소한다 — 건마다 commit 시점 재검증.
 *
 * 한 건이 보존된다고 전체를 세우지 않는다(§8). 취소 가능한 건은 취소하고,
 * 실근무 건만 그대로 둔다.
 *
 * @param {FirebaseFirestore.QueryDocumentSnapshot[]} docs 후보들
 * @param {Record<string, unknown>} cancelData 적용할 필드
 * @param {string[]} allowedStatuses 이 상태일 때만 취소
 * @return {Promise<SrvLifecycleCancelReport>} 결과 집계
 */
async function srvLifecycleCancelBulk(
  docs: FirebaseFirestore.QueryDocumentSnapshot[],
  cancelData: Record<string, unknown>,
  allowedStatuses: string[] = CONFIRMED_STATUSES,
  ext: SrvLifecycleCancelExt = {},
): Promise<SrvLifecycleCancelReport> {
  const canceled: FirebaseFirestore.QueryDocumentSnapshot[] = [];
  const preserved: SrvPreservedApp[] = [];
  const skipped: string[] = [];
  const failed: string[] = [];
  // 건마다 트랜잭션이므로 동시성을 제한한다.
  const CHUNK = 10;
  for (let i = 0; i < docs.length; i += CHUNK) {
    const slice = docs.slice(i, i + CHUNK);
    const outcomes = await Promise.all(slice.map(async (d) => {
      try {
        return await srvLifecycleCancelOne(d, cancelData, allowedStatuses, ext);
      } catch (e) {
        // [§7] ERROR ≠ ZERO. 모르는 것을 "근무 없음"으로 읽지 않는다.
        //   트랜잭션이 실패하면 아무것도 쓰이지 않았다 — 보존으로 센다.
        //
        // [R7-P4.4E.11A.3 §17] 그런데 "보존"으로만 세면 **실패가 보이지 않는다.**
        //   정상 보존(실근무 있음)과 구별이 안 되므로, 호출자는 지원서가
        //   확정 상태로 남은 것을 알 수 없었다. 분류는 그대로 두고
        //   id 를 따로 기록한다 — 읽고 싶은 호출자만 읽는다.
        console.error(`[lifecycle] 취소 트랜잭션 실패 (${d.id}) — 보존:`, e);
        failed.push(d.id);
        return "preserved" as SrvLifecycleCancelOutcome;
      }
    }));
    slice.forEach((d, idx) => {
      const o = outcomes[idx];
      if (o === "canceled") canceled.push(d);
      else if (o === "preserved") preserved.push({id: d.id, reason: "ACTUAL_WORK_OR_UNKNOWN"});
      else skipped.push(d.id);
    });
  }
  if (preserved.length > 0) {
    console.info(
      `[lifecycle] 실근무 보존 ${preserved.length}건: ` +
      preserved.map((p) => p.id).join(", ").slice(0, 500));
  }
  if (failed.length > 0) {
    console.error(`[lifecycle] 판정 실패 ${failed.length}건 — 상태 미변경`);
  }
  return {canceled, preserved, skipped, failed};
}

/**
 * [INVITE-PREACCEPT] 이 초대의 수락 가능 기간이 **닫혔는가** — 읽기 없는 순수 판정.
 *
 *   기준은 `inviteExpiresAt`(writer 가 `min(초대+24h, 근무 시작)` 으로 저장)과
 *   지원서 snapshot 의 근무 시작이다. 둘 중 하나라도 지났으면 닫힘.
 *   **모르면 닫힘**이다(fail-closed):
 *     - `inviteExpiresAt` 이 없다 → 기한을 확인할 수 없다
 *     - 단기 초대인데 workDate 가 KST 자정이 아니다 → 오염 snapshot 이라
 *       근무 시작을 믿을 수 없다(DEV 오염 4건과 같은 형태)
 *   시작시간 문자열만 해석되지 않는 경우는 `inviteExpiresAt` 하나로 본다 —
 *   그 값이 이미 근무 시작을 담고 있다.
 *
 *   수락 callable 은 이것과 별개로 트랜잭션 안에서 slot 을 다시 읽어
 *   판정한다(`srvResolveGuardShiftStart`). 이 함수는 slot 을 읽을 수 없는
 *   열람·동의 경로의 문지기다.
 *
 * @param {FirebaseFirestore.DocumentData} appData 초대 지원서
 * @param {number} nowMs 판정 시각
 * @return {boolean} 닫혔으면 true
 */
function srvInviteWindowClosed(
  appData: FirebaseFirestore.DocumentData,
  nowMs: number
): boolean {
  const exp = appData["inviteExpiresAt"] as admin.firestore.Timestamp | undefined;
  if (!exp || typeof exp.toMillis !== "function") return true;
  if (exp.toMillis() <= nowMs) return true;
  if (srvIsLongTermInvite(appData)) return false;
  const wd = appData["workDate"] as admin.firestore.Timestamp | undefined;
  if (!wd || typeof wd.toMillis !== "function") return true;
  const wdMs = wd.toMillis();
  if (srvKstDayStartMs(wdMs) !== wdMs) return true;
  const start = srvShiftStartMsFrom(wdMs, appData["startTime"]);
  return start != null && nowMs >= start;
}

// [INVITE-LIFECYCLE] 공개 지원 접수의 **자동** 마감 사유.
//   스케줄러가 지원 마감 시각에 업무 closedAt·슬롯 closed 를 쓰고
//   (processWorkDetailExpiry · TIME_EXPIRED), 모든 슬롯이 닫히면 공고를
//   CLOSED 로 바꾼다(syncTOStatusFromSlots · ALL_SLOTS_EXPIRED 계열).
//   이것들은 "공개 지원을 그만 받는다"이지 "이 근무를 없앤다"가 아니다.
const SRV_INTAKE_AUTO_UNIT_REASON = "TIME_EXPIRED";
const SRV_INTAKE_AUTO_TO_REASONS = new Set([
  "ALL_SLOTS_EXPIRED", "ALL_WORKDETAILS_CLOSED", "ALL_CHILDREN_CLOSED",
]);
const SRV_INVITE_RECRUIT_ENDED_MESSAGE =
  "모집이 종료되어 이 초대는 더 이상 진행할 수 없습니다.";

/**
 * [INVITE-LIFECYCLE] 이미 발송된 초대를 막는 **모집 종료**인가 — 순수 판정.
 *
 *   초대는 관리자가 특정 사람에게 한 약속 제안이라, 공개 지원 접수의 자동
 *   마감(위 사유, `closedBy` 없음)으로는 끝나지 않는다 — 유효 기한
 *   (`srvInviteWindowClosed` · 근무 시작)까지 동의·검토·수락할 수 있다.
 *   그 밖의 종료는 전부 막는다: 관리자 수동 마감(isManualClosed/closedBy),
 *   사유 없는 closed(fail-closed), 부모 공고 만료(PARENT_TO_*), 게시 만료,
 *   사업장 비활성(BUSINESS_DEACTIVATED), 삭제(isDeleted/DELETED).
 *   정원(FULL)은 기한이 아니라 수락 단계의 정원 guard 가 본다.
 *
 *   수락 tx · 동의 tx · 검토 열람이 **같은 함수**를 쓴다 — 한 단계만 열려
 *   있는 창(동의는 되는데 수락은 거절)을 만들지 않는다.
 *
 * @param {Record<string, unknown>|undefined} toData 공고(없으면 삭제됨)
 * @param {Record<string, unknown>|undefined} slotData 슬롯(장기·미조회면 undefined)
 * @param {string|undefined} wdId 이 초대의 업무
 * @return {string|null} 막는 사유, 진행 가능하면 null
 */
function srvInviteRecruitClosureBlock(
  toData: Record<string, unknown> | undefined,
  slotData: Record<string, unknown> | undefined,
  wdId: string | undefined
): string | null {
  if (!toData || toData["isDeleted"] === true) {
    return "공고가 삭제되어 이 초대는 더 이상 진행할 수 없습니다.";
  }
  if (toData["isManualClosed"] === true) return SRV_INVITE_RECRUIT_ENDED_MESSAGE;
  const toStatus = toData["status"] as string | undefined;
  if (toStatus === "POSTING_EXPIRED" || toStatus === "DELETED") {
    return SRV_INVITE_RECRUIT_ENDED_MESSAGE;
  }
  // [INVITE-TERMINAL] 공고 단위 지원 마감(applicationDeadline)도 공개 접수의
  //   자동 종료다 — 단, processTOExpiry 가 **그 이유로** 쓴 조합일 때만.
  const toDeadlineClosed = srvToClosedByApplicationDeadline(toData);
  if (toStatus === "CLOSED") {
    const auto = toData["closedBy"] == null &&
      (SRV_INTAKE_AUTO_TO_REASONS.has(toData["closedReason"] as string) ||
        toDeadlineClosed);
    if (!auto) return SRV_INVITE_RECRUIT_ENDED_MESSAGE;
  }
  if (slotData) {
    if (slotData["isManualClosed"] === true) return SRV_INVITE_RECRUIT_ENDED_MESSAGE;
    if (slotData["status"] === "closed") {
      const auto = slotData["closedBy"] == null &&
        (slotData["closedReason"] === SRV_INTAKE_AUTO_UNIT_REASON ||
          (slotData["closedReason"] === "PARENT_TO_EXPIRED" && toDeadlineClosed));
      if (!auto) return SRV_INVITE_RECRUIT_ENDED_MESSAGE;
    }
    if (wdId) {
      const wds = (slotData["workDetails"] as Record<string, unknown>[] | undefined) ?? [];
      const wd = wds.find((w) => w["wdId"] === wdId);
      if (wd) {
        if (wd["isManualClosed"] === true) return SRV_INVITE_RECRUIT_ENDED_MESSAGE;
        if (wd["closedAt"] != null &&
            wd["closedReason"] !== SRV_INTAKE_AUTO_UNIT_REASON &&
            !(wd["closedReason"] === "PARENT_TO_CLOSED" && toDeadlineClosed)) {
          return SRV_INVITE_RECRUIT_ENDED_MESSAGE;
        }
      }
    }
  }
  return null;
}

/**
 * [INVITE-TERMINAL] 이 공고의 CLOSED 가 **공고 단위 지원 마감(applicationDeadline)
 * 경과**로 processTOExpiry 가 쓴 것인가 — 출처까지 본다.
 *
 *   processTOExpiry 는 `status ACTIVE && applicationDeadline <= now` 인 공고를
 *   사유 TIME_EXPIRED 와 closedAt(now)로 닫고(closedBy 없음), 그
 *   슬롯은 `PARENT_TO_EXPIRED`, 열린 업무는 `PARENT_TO_CLOSED` 로 닫는다. 공고
 *   단위 `TIME_EXPIRED` 를 쓰는 writer 는 그 하나다.
 *   같은 조건을 보는 runIntegrityCheck(`INTEGRITY_CHECK`)와 사유 없는 CLOSED 는
 *   출처가 다르거나 모르므로 여기서 받지 않는다(fail-closed 유지).
 *   그래서 사유·수동 흔적 없음·applicationDeadline 존재·closedAt ≥ deadline
 *   **네 가지가 모두** 맞을 때만 true.
 *
 * @param {Record<string, unknown>} toData 공고
 * @return {boolean} 공고 단위 지원 마감에 의한 자동 종료면 true
 */
function srvToClosedByApplicationDeadline(toData: Record<string, unknown>): boolean {
  if (toData["status"] !== "CLOSED") return false;
  if (toData["closedBy"] != null || toData["isManualClosed"] === true) return false;
  if (toData["closedReason"] !== "TIME_EXPIRED") return false;
  const dl = toData["applicationDeadline"] as admin.firestore.Timestamp | undefined;
  const at = toData["closedAt"] as admin.firestore.Timestamp | undefined;
  if (!dl || typeof dl.toMillis !== "function") return false;
  if (!at || typeof at.toMillis !== "function") return false;
  return at.toMillis() >= dl.toMillis();
}

/**
 * [INVITE-TERMINAL] 사업장 쪽 종료로 효력이 끝난 INVITED 를 **철회**한다.
 *
 *   이전에는 화면만 `종료` 로 말하고 원장은 INVITED 로 남았다 — 대기 인원이
 *   초대 만료 시각까지 잡혀 있다가 스케줄러가 EXPIRED(시간 경과)로 바꿨다.
 *   사업장이 끝낸 사건을 시간 경과로 기록하는 셈이다.
 *
 *   모양은 관리자 철회(callableCancelTOInvitation)와 같다: INVITED → CANCELED,
 *   canceledBy(마감한 사람, 없으면 SYSTEM) + cancelReason + statusHistory, 업무별
 *   대기(workDetailCounts) -1. 슬롯·공고 대기 합계는 syncTOStats 가 이 쓰기로
 *   다시 센다(관리자 철회와 같은 이유로 여기서 건드리지 않는다).
 *
 *   한 건씩 트랜잭션: 지원서가 아직 INVITED 이고 **지금 원장도 종료**일 때만
 *   쓴다(그 사이 수락됐거나 다시 열렸으면 손대지 않는다). 재시도·중복 실행에
 *   멱등이다. 정원 소진(FULL)은 종료가 아니므로 여기 오지 않는다.
 *
 * @param {object} o 대상 범위와 사유
 * @return {Promise<number>} 철회한 건수
 */
async function srvWithdrawInvitesByBusinessEnd(o: {
  toId?: string;
  /** 사업장 비활성: 그 사업장의 모든 INVITED(이미 자동 마감된 공고 포함) */
  businessId?: string;
  slotId?: string;
  wdIds?: string[];
  reason: string;
  actor: string | null;
}): Promise<number> {
  if (!o.toId && !o.businessId) return 0;
  const snap = await (o.toId ?
    db.collection("applications").where("toId", "==", o.toId) :
    db.collection("applications").where("businessId", "==", o.businessId))
    .where("status", "==", "INVITED")
    .limit(500)
    .get();
  const targets = snap.docs.filter((d) => {
    if (o.slotId && d.get("slotId") !== o.slotId) return false;
    if (o.wdIds && !o.wdIds.includes(d.get("wdId") as string)) return false;
    return true;
  });
  let withdrawn = 0;
  for (const d of targets) {
    try {
      const done = await db.runTransaction(async (tx) => {
        const fresh = await tx.get(d.ref);
        const fd = fresh.data();
        if (!fd || fd["status"] !== "INVITED") return null;
        const appToId = (fd["toId"] as string | undefined) ?? o.toId;
        if (!appToId) return null;
        const toSnap = await tx.get(db.collection("tos").doc(appToId));
        const sId = fd["slotId"] as string | undefined;
        const wdId = fd["wdId"] as string | undefined;
        const slotSnap = sId ?
          await tx.get(db.collection("tos").doc(appToId).collection("slots").doc(sId)) :
          null;
        if (o.businessId) {
          // 사업장 비활성 — 공고가 자동 마감 상태라도 초대는 끝났다(수락은 이미
          //   계약 능력 검사에서 막힌다). 지금도 비활성인지 이 트랜잭션에서 본다.
          const bizSnap = await tx.get(db.collection("businesses").doc(o.businessId));
          if (bizSnap.data()?.["deactivatedAt"] == null) return null;
        } else {
          const ended = srvInviteRecruitClosureBlock(
            toSnap.exists ? toSnap.data() : undefined,
            slotSnap?.exists ? slotSnap.data() : undefined, wdId);
          if (!ended) return null;
        }
        const at = admin.firestore.Timestamp.now();
        const by = o.actor ?? "SYSTEM";
        tx.update(d.ref, {
          status: "CANCELED",
          canceledAt: at,
          canceledBy: by,
          cancelReason: o.reason,
          statusHistory: admin.firestore.FieldValue.arrayUnion({
            status: "CANCELED", at, by, action: "INVITE_WITHDRAWN_BY_CLOSURE",
            reason: o.reason,
          }),
        });
        if (sId && wdId && slotSnap?.exists) {
          tx.update(slotSnap.ref, {
            [`workDetailCounts.${wdId}.pendingCount`]:
              admin.firestore.FieldValue.increment(-1),
          });
        }
        // [L56 r6] 근로자 초대 취소 알림 — 철회와 같은 거래의 작업(예전: 커밋 뒤 .catch 로 삼킴).
        {
          const uid = fd["uid"] as string | undefined;
          if (uid) {
            const title = (fd["toTitle"] as string | undefined) ?? "근무";
            const body = o.reason === "BUSINESS_DEACTIVATED" ?
              `사업장 운영이 중단되어 '${title}' 근무 초대가 취소되었습니다.` :
              o.reason === "TO_DELETED" ?
                `공고가 삭제되어 '${title}' 근무 초대가 취소되었습니다.` :
                `사업장이 모집을 마감해 '${title}' 근무 초대가 취소되었습니다.`;
            const wiJobRef = db.collection(NOTIF_JOB_COL).doc();
            tx.create(wiJobRef, srvNotificationJobDoc("direct", {
              sourceKind: "toInviteCanceled",
              sourceId: d.id,
              recipientUid: uid,
              notificationId: `toInviteWithdrawn_${d.id}_${wiJobRef.id}`,
              payload: {
                userId: uid,
                type: "toInviteCanceled",
                title: "초대가 취소되었습니다",
                body,
                data: {businessId: fd["businessId"], action: "myApplications",
                  reason: o.reason},
                isRead: false,
                createdAt: admin.firestore.FieldValue.serverTimestamp(),
                readAt: null,
              },
            }));
          }
        }
        return fd;
      });
      if (!done) continue;
      withdrawn++;
      // [L56 r6] 근로자 알림은 위 거래의 작업이 만든다 — 커밋 뒤 알림 쓰기 0.
    } catch (e) {
      console.error(`[inviteWithdraw] ${d.id} 철회 실패 — 다음 건 계속:`, e);
    }
  }
  return withdrawn;
}

/**
 * [INVITE-TERMINAL] 새 초대가 들어갈 **업무 자리**를 막는 사유 — 순수 판정.
 *
 *   종료(srvInviteRecruitClosureBlock, 업무 단위까지)와 단위 정원(업무 정원 +
 *   슬롯 합계)을 본다. 수락 tx 와 같은 판정이라 "보낼 수는 있는데 수락은 안 되는"
 *   초대를 만들지 않는다. 카운터가 없으면(DATA INVARIANT) 막는다.
 *
 * @param {Record<string, unknown>} toData 공고
 * @param {Record<string, unknown>} slotData 슬롯
 * @param {string|undefined} wdId 업무
 * @return {string|null} 막는 사유, 보낼 수 있으면 null
 */
function srvInviteUnitBlock(
  toData: Record<string, unknown>,
  slotData: Record<string, unknown>,
  wdId: string | undefined
): string | null {
  if (srvInviteRecruitClosureBlock(toData, slotData, wdId) != null) {
    return "모집이 종료되어 초대를 보낼 수 없습니다.";
  }
  if (!wdId) return null; // 업무를 특정하지 못한 legacy 초대 — 슬롯 합계만 본다
  const wds = (slotData["workDetails"] as Record<string, unknown>[] | undefined) ?? [];
  const wd = wds.find((w) => w["wdId"] === wdId);
  if (!wd) return "초대할 업무를 찾을 수 없습니다.";
  let conf: number;
  try {
    conf = getWorkDetailCount(slotData, wd).confirmedCount;
  } catch (_) {
    return "업무 모집 인원 정보를 확인할 수 없어 초대를 보낼 수 없습니다.";
  }
  const req = (wd["requiredCount"] as number | undefined) ?? 0;
  const slotReq = wds.reduce(
    (a, w) => a + ((w["requiredCount"] as number | undefined) ?? 0), 0);
  const slotConf = (slotData["confirmedCount"] as number | undefined) ?? 0;
  if ((req > 0 && conf >= req) || (slotReq > 0 && slotConf >= slotReq)) {
    return "정원이 찬 업무에는 초대를 보낼 수 없습니다.";
  }
  return null;
}

/**
 * [INVITE-PREACCEPT] 초대의 채용 검토 창이 **canonical 기준으로** 열려 있는가.
 *
 *   수락 guard·동의 writer 와 같은 기준을 쓴다: 저장 만료 + snapshot 근무 시작
 *   (`srvInviteWindowClosed`) 위에, slot 의 canonical 날짜·그 업무 시작시간
 *   (`srvResolveGuardShiftStart`). 하나라도 지났거나 확인하지 못하면 닫힘.
 *   INVITED 가 아니면 이 판정의 대상이 아니다(true). 장기 초대는 저장 만료만.
 *
 * @param {FirebaseFirestore.DocumentData} appData 지원서
 * @param {number} nowMs 판정 시각
 * @return {Promise<boolean>} 열려 있으면 true
 */
async function srvInviteReviewWindowOpen(
  appData: FirebaseFirestore.DocumentData,
  nowMs: number
): Promise<boolean> {
  if ((appData["status"] as string | undefined) !== "INVITED") return true;
  if (srvInviteWindowClosed(appData, nowMs)) return false;
  const toId = appData["toId"] as string | undefined;
  // [INVITE-LIFECYCLE] 수락·동의와 같은 모집 종료 판정 — 수동 마감·삭제 등은
  //   검토 창도 닫는다(자동 접수 마감은 닫지 않는다).
  const toSnap = toId ? await db.collection("tos").doc(toId).get() : null;
  const toData = toSnap?.exists ? toSnap.data() : undefined;
  if (srvIsLongTermInvite(appData)) {
    return srvInviteRecruitClosureBlock(toData, undefined, undefined) == null;
  }
  const slotId = appData["slotId"] as string | undefined;
  let exists = false;
  let data: Record<string, unknown> | undefined;
  if (toId && slotId) {
    const s = await db.collection("tos").doc(toId)
      .collection("slots").doc(slotId).get();
    exists = s.exists;
    if (s.exists) data = s.data();
  }
  if (srvInviteRecruitClosureBlock(
    toData, data, appData["wdId"] as string | undefined) != null) {
    return false;
  }
  const r = srvResolveGuardShiftStart(appData, exists, data);
  return r.ok && nowMs < r.startMs;
}

/**
 * [INVITE-PREACCEPT] `srvApplicantReviewAccessBlock` + 초대 canonical 창.
 *
 *   열람·검토·보완요청·검토현황 네 callable 이 쓴다. 동기 판정(사업장·대상·
 *   상태·동의·저장 기한)을 먼저 하고, 초대면 slot 기준 창을 한 번 더 본다.
 *
 * @param {FirebaseFirestore.DocumentData} appData 지원서
 * @param {string} businessId 요청한 사업장
 * @param {string} targetUid 대상 근로자
 * @param {number} nowMs 판정 시각
 * @return {Promise<string|null>} 불가 사유, 가능하면 null
 */
async function srvApplicantReviewAccessBlockAsync(
  appData: FirebaseFirestore.DocumentData,
  businessId: string,
  targetUid: string,
  nowMs: number = Date.now()
): Promise<string | null> {
  const b = srvApplicantReviewAccessBlock(appData, businessId, targetUid, nowMs);
  if (b) return b;
  if (!(await srvInviteReviewWindowOpen(appData, nowMs))) {
    return "초대 수락 기한이 지나 서류를 열람할 수 없습니다.";
  }
  return null;
}

/**
 * 지원 검토 목적 열람이 지금 이 지원서에서 허용되는가.
 *
 * 동의는 **지원서 단위**다. 같은 사업장에 다른 동의된 지원서가 있어도
 * 이 지원서의 동의를 대신하지 못한다 — 검토 재사용(business×worker)과
 * 동의(application scope)는 다른 축이다.
 *
 * [INVITE-PREACCEPT] 초대(INVITED)는 **수락 가능 기간 안에서만** 검토 목적
 *   열람이 열린다. 스케줄러가 status 를 EXPIRED 로 바꾸기 전(최대 1시간)에도
 *   기한이 지난 초대로 서류를 열람·검토할 수 없어야 한다 — 동의 문구가
 *   "지원이 … 만료되면 채용 검토 목적의 열람 권한은 종료된다"고 약속한다.
 *
 * @param {FirebaseFirestore.DocumentData} appData 지원서
 * @param {string} businessId 요청한 사업장
 * @param {string} targetUid 대상 근로자
 * @param {number} nowMs 판정 시각(테스트 주입용)
 * @return {string | null} 불가 사유, 가능하면 null
 */
function srvApplicantReviewAccessBlock(
  appData: FirebaseFirestore.DocumentData,
  businessId: string,
  targetUid: string,
  nowMs: number = Date.now()
): string | null {
  if (appData["businessId"] !== businessId) return "지원서를 찾을 수 없습니다.";
  if (appData["uid"] !== targetUid) return "지원서를 찾을 수 없습니다.";
  const st = (appData["status"] as string | undefined) ?? "";
  if (!APPLICANT_REVIEW_STATUSES.includes(st)) {
    return "검토 중인 지원서가 아닙니다.";
  }
  if (st === "INVITED" && srvInviteWindowClosed(appData, nowMs)) {
    return "초대 수락 기한이 지나 서류를 열람할 수 없습니다.";
  }
  if (appData["documentAccessConsentGiven"] !== true) {
    return "근로자가 서류 접근에 동의하지 않았습니다.";
  }
  // v2 이하는 "근무 확정 시 소득신고·급여처리 목적"만 동의했다.
  // 검토 목적 열람은 그 문구 밖이므로 조용히 승격하지 않는다.
  // [INVITE-PREACCEPT] 검토 목적을 담은 버전은 V3 와 초대 v1 둘이다.
  if (!srvConsentCoversApplicantReview(appData)) {
    return "근로자의 서류 열람 동의(최신 버전)가 필요합니다.";
  }
  return null;
}

/**
 * [판정296 §2-6 C1 · P4] 확정 지원서 취소의 좌석 반납 — 취소 callable(callableCancelConfirmedApplication [Fix-A])과 같은 식.
 *   좌석을 **지금 차지한** 지원서만(staffingReleasedAt·confirmedDecrementedAt 없음) 센다 — 이미 반납한 좌석은 다시 줄이지 않는다.
 *   공고 totalConfirmed · 슬롯 confirmedCount · workDetailCounts.{wdId}.confirmedCount 를 같은 거래에서 줄인다(현재 값 아래로 안 내려감).
 *   새 스키마 슬롯(wdId 있는 업무)인데 지원서에 wdId 가 없으면 집계만 줄이지 않고 거절한다(취소 경로와 같은 규칙).
 *   읽기는 이 함수 안에서 끝낸다 — 호출자는 쓰기 전에 부르고, 쓰기 단계에서 apply() 를 부른다.
 *   절대 재집계(syncTOStats)는 그대로 뒤따라 수렴시킨다(이 반납은 그 사이 정원 과대를 없앤다).
 */
async function srvPrepareSeatReturnInTx(
  tx: FirebaseFirestore.Transaction, apps: FirebaseFirestore.DocumentSnapshot[],
): Promise<{seatAppIds: Set<string>; apply: () => void}> {
  const seatAppIds = new Set<string>();
  const toN = new Map<string, number>();
  const slotN = new Map<string, {toId: string; slotId: string; n: number; byWd: Map<string, number>; noWd: number}>();
  for (const s of apps) {
    if (!s.exists) continue;
    if (!CONFIRMED_STATUSES.includes((s.get("status") as string | undefined) ?? "")) continue;
    if (s.get("staffingReleasedAt") != null || s.get("confirmedDecrementedAt") != null) continue;
    const toId = s.get("toId");
    if (typeof toId !== "string" || toId.length === 0 || toId.includes("/")) continue;
    seatAppIds.add(s.id);
    toN.set(toId, (toN.get(toId) ?? 0) + 1);
    const slotId = s.get("slotId");
    if (typeof slotId === "string" && slotId.length > 0 && !slotId.includes("/")) {
      const k = `${toId}/${slotId}`;
      const e = slotN.get(k) ?? {toId, slotId, n: 0, byWd: new Map<string, number>(), noWd: 0};
      e.n++;
      const wd = s.get("wdId");
      if (typeof wd === "string" && wd.length > 0) e.byWd.set(wd, (e.byWd.get(wd) ?? 0) + 1);
      else e.noWd++;
      slotN.set(k, e);
    }
  }
  const toIds = [...toN.keys()];
  const slotKeys = [...slotN.keys()];
  const toSnaps = toIds.length > 0 ? await tx.getAll(...toIds.map((id) => db.collection("tos").doc(id))) : [];
  const slotSnaps = slotKeys.length > 0 ? await tx.getAll(...slotKeys.map((k) => {
    const e = slotN.get(k)!;
    return db.collection("tos").doc(e.toId).collection("slots").doc(e.slotId);
  })) : [];
  const writes: Array<[FirebaseFirestore.DocumentReference, Record<string, unknown>]> = [];
  toIds.forEach((id, i) => {
    const t = toSnaps[i];
    if (!t || !t.exists) return;
    const cur = typeof t.get("totalConfirmed") === "number" ? t.get("totalConfirmed") as number : 0;
    const k = Math.min(toN.get(id)!, Math.max(0, cur));
    if (k > 0) writes.push([t.ref, {totalConfirmed: admin.firestore.FieldValue.increment(-k)}]);
  });
  slotKeys.forEach((key, i) => {
    const sl = slotSnaps[i];
    const e = slotN.get(key)!;
    if (!sl || !sl.exists) return;
    const cur = typeof sl.get("confirmedCount") === "number" ? sl.get("confirmedCount") as number : 0;
    const k = Math.min(e.n, Math.max(0, cur));
    if (k <= 0) return;
    const wds = (sl.get("workDetails") as Array<Record<string, unknown>> | undefined) ?? [];
    const isNewSchema = wds.some((wd) => typeof wd["wdId"] === "string" && (wd["wdId"] as string).length > 0);
    if (isNewSchema && e.noWd > 0) {
      throw new HttpsError("failed-precondition",
        `[C1] new-schema slot에서 wdId 없는 확정 지원서 — 집계만 줄이지 않는다 (slot=${key})`);
    }
    const upd: Record<string, unknown> = {confirmedCount: admin.firestore.FieldValue.increment(-k)};
    const wdc = (sl.get("workDetailCounts") as Record<string, {confirmedCount?: number}> | undefined) ?? {};
    for (const [wd, n] of e.byWd) {
      const kw = Math.min(n, Math.max(0, wdc[wd]?.confirmedCount ?? 0));
      if (kw > 0) upd[`workDetailCounts.${wd}.confirmedCount`] = admin.firestore.FieldValue.increment(-kw);
    }
    writes.push([sl.ref, upd]);
  });
  return {
    seatAppIds,
    apply: () => { for (const [ref, data] of writes) tx.update(ref, data); },
  };
}
// 단기가 아닌 지원서 — 리컨펌(callableRespondToReconfirm)의 판정과 같은 식.
function srvIsLongTermApplication(appData: FirebaseFirestore.DocumentData): boolean {
  const workDays = appData["workDays"] as unknown[] | undefined;
  const end = appData["workEndDate"] as admin.firestore.Timestamp | undefined;
  const start = appData["workDate"] as admin.firestore.Timestamp | undefined;
  return appData["type"] === "long_term" || (Array.isArray(workDays) && workDays.length > 0) ||
    (end != null && start != null && end.toMillis() !== start.toMillis());
}

// 야간 근무(자정 넘김) 포함 시간 충돌 감지.
// 단순 문자열 비교("22:00" < "03:00" → false)로는 야간 교대 충돌 미감지 —
// 분 단위 + 자정 정규화로 Dart _checkTimeConflict와 동일 로직 적용.
//
// [12-06 R3 · 판정 CORE_FLOW_WAGE_final_audit_1 §4.1] 근무일 = KST 근무 **시작**일. 충돌은 실제 날짜가 붙은 구간으로 본다.
//   근무일 D 의 근무 = [D+시작, D+종료(종료<=시작이면 다음 날)] 반열린 구간. 두 근무의 근무일 차이 k(= 둘째 − 첫째)를
//   알아야 답이 정해진다 — 예전 식(한쪽이 12시간 넘게 늦으면 전날로 당김)은 날짜를 추측해
//   같은 날 06:00~22:01 ↔ 22:00~06:00 을 놓치고(false) 같은 날 22:00~06:00 ↔ 01:00~03:00 을 막았다(true).
//   전날 야간 ↔ 다음 날 새벽은 k=±1 로 본다 — 날짜가 붙은 판정은 아래 _shiftOverlapDayOffsets 를 쓴다.
function _shiftOverlapsAtDayOffset(
  s1: string, e1: string, s2: string, e2: string, dayOffset: number,
): boolean {
  if (!s1 || !e1 || !s2 || !e2) return false;
  const start1 = _timeToMinutes(s1);
  let end1 = _timeToMinutes(e1);
  const start2Raw = _timeToMinutes(s2), end2Raw = _timeToMinutes(e2);
  if (start1 < 0 || end1 < 0 || start2Raw < 0 || end2Raw < 0) return false;
  if (end1 <= start1) end1 += 1440;
  const start2 = start2Raw + 1440 * dayOffset;
  let end2 = end2Raw + 1440 * dayOffset;
  if (end2Raw <= start2Raw) end2 += 1440;
  return start1 < end2 && start2 < end1;
}

/** 같은 근무일(k=0)의 두 근무가 겹치는가. 날짜를 모르는 곳(시간만 비교)은 이 답을 쓴다. */
function _hasTimeOverlap(s1: string, e1: string, s2: string, e2: string): boolean {
  return _shiftOverlapsAtDayOffset(s1, e1, s2, e2, 0);
}

/**
 * 첫 근무(근무일 D)와 겹치는 둘째 근무의 근무일 차이 목록 — k ∈ {-1, 0, 1}(둘째가 D+k 에 시작).
 * 근무는 24시간 미만이므로 |k| ≥ 2 는 겹칠 수 없다. 호출자는 k 마다 "둘째 약속이 D+k 에 있는가"를 본다.
 */
function _shiftOverlapDayOffsets(s1: string, e1: string, s2: string, e2: string): number[] {
  return [-1, 0, 1].filter((k) => _shiftOverlapsAtDayOffset(s1, e1, s2, e2, k));
}

// [H-1 수정 2026-07-15] Firestore workDays는 한글 저장 (callableApplyToTO weekdayNames 기준)
// 이전: _WEEKDAY 영문 배열 사용 → includes() 항상 false → 장단기 혼합 충돌 미감지
//
// [R7-APPLICATION-LIFECYCLE.1C.1] 이 자리의 요일 사전을 지웠다 — 같은 표가
//   `SRV_KST_WEEKDAY_KO` 로 이미 있고, 요일은 `srvKstWeekdayKo` 가 뽑는다.
//   사전이 두 벌이면 한쪽만 고쳐지는 날이 온다.

function _isConflictShortTerm(
  app: FirebaseFirestore.DocumentData,
  workDateMs: number,
  startTime: string,
  endTime: string,
): boolean {
  // [12-06 R3] 후보(근무일 D)와 기존 약속이 D−1·D·D+1 어느 근무일에 시작하든 실제 구간이 겹치면 충돌.
  //   [R7-APPLICATION-LIFECYCLE.1C.1] 날짜 축은 KST 달력일 하나다(서버 로컬 달력 성분 금지).
  const offsets = _shiftOverlapDayOffsets(startTime, endTime, app.startTime ?? "", app.endTime ?? "");
  if (offsets.length === 0) return false;
  const candDay = srvKstDateNum(new Date(workDateMs));
  if (srvIsLongTermCommitment(app)) {
    return offsets.some((k) => {
      const day = addDaysToDayNum(candDay, k);
      return srvLongTermCommitmentOnDay(app as Record<string, unknown>, day, weekdayOfDayNum(day));
    });
  }
  const aTs = app.workDate as FirebaseFirestore.Timestamp | undefined;
  if (!aTs || typeof aTs.toDate !== "function") return false;
  const aDay = srvKstDateNum(aTs.toDate());
  return offsets.some((k) => aDay === addDaysToDayNum(candDay, k));
}

function _isConflictLongTerm(
  app: FirebaseFirestore.DocumentData,
  cand: Record<string, unknown>,
  startDateMs: number,
  endDateMs: number,
  workDays: string[],
  startTime: string,
  endTime: string,
): boolean {
  // [12-06 R3] 후보 근무일 D ↔ 기존 약속 근무일 D+k (k = −1·0·1).
  const offsets = _shiftOverlapDayOffsets(startTime, endTime, app.startTime ?? "", app.endTime ?? "");
  if (offsets.length === 0) return false;
  // [R7-APPLICATION-LIFECYCLE.1C.1] KST 달력일 하나로 비교한다.
  const candStartNum = srvKstDateNum(new Date(startDateMs));
  const candEndNum = endDateMs >= 0 ?
    srvKstDateNum(new Date(endDateMs)) : SRV_OPEN_ENDED_DAY_NUM;
  if (srvIsLongTermCommitment(app)) {
    // [R7-APPLICATION-LIFECYCLE.1C.1A] 승인된 추가근무·휴무까지 반영한
    //   per-day 진실로 본다 — Apply 와 **같은** 술어다. 한쪽만 고치면
    //   지원은 통과하고 확정에서 막히는(또는 그 반대) 상태가 생긴다.
    //   근무일이 다른 쌍은 기존 약속을 k 일 당긴 보기로 같은 술어에 묻는다.
    return offsets.some((k) =>
      srvLongTermConflictDay(shiftCommitmentDays(app as Record<string, unknown>, k), cand) !== null);
  }
  const aTs = app.workDate as FirebaseFirestore.Timestamp | undefined;
  if (!aTs || typeof aTs.toDate !== "function") return false;
  const aNum = srvKstDateNum(aTs.toDate());
  return offsets.some((k) => {
    // 기존 단기 약속이 X 에 시작 → 후보 근무일 X−k 가 내 구간·근무요일인가.
    const day = addDaysToDayNum(aNum, -k);
    if (day < candStartNum || day > candEndNum) return false;
    return workDays.includes(weekdayOfDayNum(day));
  });
}

/**
 * [12-06 같은 유형 점검] 후보 약속(cand · 지원서 문서)이 이미 선 약속(other)과 겹치는가 — 좌석 확정 엔진과 **같은 술어**.
 *   KST 달력일 · 장기는 승인된 휴무·추가근무·퇴사일까지 반영(srvLongTermConflictDay). 초대 수락 사전검사처럼
 *   거래 밖에서 미리 거르는 곳도 이 함수를 쓴다(사본 금지 — 사본이 휴무·퇴사일을 몰라 정상 수락을 막았다).
 */
function srvCommitmentConflictsWith(
  cand: FirebaseFirestore.DocumentData, other: FirebaseFirestore.DocumentData,
): boolean {
  const startTime = (cand.startTime as string | undefined) ?? "";
  const endTime = (cand.endTime as string | undefined) ?? "";
  if (!startTime || !endTime) return false;
  // [R7-APPLICATION-LIFECYCLE.1C.1A] 후보 분류도 같은 함수로 본다 —
  //   예전 조건(옛 유형 필드 이름으로 "longTerm" 비교)은 Firestore 필드가
  //   `type` 이라 실제 문서에서 맞지 않았고 `workDays` 폴백에만 의존했다.
  const isLongTerm = srvIsLongTermCommitment(cand);
  const workDateMs = (cand.workDate as FirebaseFirestore.Timestamp | undefined)?.toMillis?.();
  const startDateMs =
    (cand.desiredStartDate as FirebaseFirestore.Timestamp | undefined)?.toMillis?.() ?? workDateMs;
  const workEndDateMs = (cand.workEndDate as FirebaseFirestore.Timestamp | undefined)?.toMillis?.();
  const workDays = (cand.workDays as string[] | undefined) ?? [];
  if (isLongTerm && startDateMs !== undefined) {
    return _isConflictLongTerm(other, cand, startDateMs, workEndDateMs ?? -1, workDays, startTime, endTime);
  }
  if (workDateMs !== undefined) return _isConflictShortTerm(other, workDateMs, startTime, endTime);
  return false;
}

// ═══════════════════════════════════════════════════════════
// 🪑 CANONICAL SEAT COMMIT — 겹침 계약
// ═══════════════════════════════════════════════════════════
//
// [SYSTEM-INTEGRATION-R2.1]
//
// 한 사람의 자리를 확보하는 사건(Seat Commit)은 세 곳에서 일어난다.
//
//   callableApproveApplicationForReview   PENDING → CONTRACT_PENDING
//   callableConfirmApplication            PENDING → CONTRACT_PENDING
//   callableAcceptTOInvitation            INVITED → CONFIRMED
//
// 진입 화면이 다를 뿐 같은 사건이므로 계약이 갈리면 안 된다. 실제로는
// callableConfirmApplication에만 겹침 계약이 있었고 나머지 둘에는 없었다.
// 그래서 지원 검토에서 승인하거나 초대를 수락하면 그 근로자의 **겹치는 다른
// 관심 상태가 그대로 살아남아** 같은 시간에 두 곳과 약속이 성립할 수 있었다.
//
// 이 파일에서 그 계약을 한 벌로 만든다. 아래 두 함수는 항상 짝으로,
// **호출자의 트랜잭션 안에서** 쓴다 — Firestore는 모든 읽기가 모든 쓰기보다
// 앞서야 하므로 수집(읽기)과 적용(쓰기)이 분리돼 있다.
//
//   const plan = await srvCollectSeatCommitOverlap(tx, {...});  // 읽기 구간
//   ...다른 읽기·검증...
//   srvApplySeatCommitOverlap(tx, plan, {...});                 // 쓰기 구간
//
// 정책:
//   · 겹치는 CONFIRMED / CONTRACT_PENDING → **차단**. 이미 약속이 있다.
//   · 겹치는 PENDING / INVITED → **AUTO_CANCELED**. 지원·초대는 관심이지
//     약속이 아니므로, 약속 하나가 서면 같은 시간의 다른 관심은 접는다.
//   · 자기 자신은 제외한다 (identity = 문서 id = toId_slotId_wdId_uid).
//   · AUTO_CANCELED는 reliability 패널티 대상이 아니다 — 근로자의 선택이 아니다.
//   · 시간 겹침 판정은 _isConflictShortTerm / _isConflictLongTerm 하나만 쓴다
//     (callableApplyToTO의 지원 시점 차단과 같은 규칙).

// ─── personNo — 사업장 안에서 사람을 가리키는 번호 ────────────────────────
//
// [R7-PRE1A.1] 이름은 사람을 가리키는 열쇠가 아니다. 시스템은 uid 로 사람을
//   정확히 다루고 있지만(감사 결과 mutation 경로 전부 canonical), **화면과
//   운영 파일을 읽는 사람**에게는 이름밖에 없다. 동명이인이 한 명단에 있으면
//   관리자는 "김지현님을 확정하시겠습니까?"를 보고도 어느 쪽인지 모른다.
//
//   번호는 사업장 안에서만 뜻을 가진다(business-local). 전역 번호를 주면
//   두 사업장이 같은 번호를 보고 동일인임을 대조할 수 있게 되는데,
//   그건 지금 없는 노출이다.
//
//   이름이 workerNo 가 아니라 personNo 인 이유: 번호는 **지원한 순간**
//   생긴다. 아직 근무자가 아닌 지원자에게도 붙어야 동명이인을 지원 검토
//   단계에서 구분할 수 있다. 번호를 아끼려고 확정까지 미루면 정작 필요한
//   자리에서 없다.
//
//   번호 공백은 허용한다 — 지원만 하고 사라진 사람의 번호는 비워 둔다.

/**
 * `businesses/{bizId}/persons/{uid}` — 이 사업장에서 이 사람의 번호.
 *
 * @param {string} businessId 사업장
 * @param {string} uid 사람
 * @return {FirebaseFirestore.DocumentReference} 번호 문서
 */
function srvPersonRef(businessId: string, uid: string) {
  return db.collection("businesses").doc(businessId)
    .collection("persons").doc(uid);
}

/** [R2.1] Seat Commit 겹침 계약 — 수집 결과. */
type SeatCommitOverlapPlan = {
  /** AUTO_CANCELED 대상 (겹치는 PENDING/INVITED) */
  toCancel: FirebaseFirestore.QueryDocumentSnapshot[];
  /** 자리를 확보하는 쪽의 시간·사업장 — 취소 문서에 남길 맥락 */
  startTime: string;
  endTime: string;
  businessName: string;
  /**
   * [R7-APPLICATION-LIFECYCLE.1E] 접힌 지원을 **알리지 않는다**는 판정.
   *
   *   `toCancel` 의 주인은 지금 확정되는 그 근로자 본인이다(위 두 쿼리가
   *   `uid == applicantUid`). 그래서 수신자는 한 명이고, 탈퇴 barrier 도
   *   한 번만 읽으면 된다.
   *
   *   barrier 를 **읽기 단계에서** 읽는 이유: 쓰기 단계는 동기이고, 트랜잭션은
   *   쓰기 뒤의 읽기를 허용하지 않는다. 여기서 읽으면 그 tombstone 이 read
   *   set 에 들어가므로, 탈퇴 freeze 가 동시에 커밋되면 이 트랜잭션이 재시도되고
   *   재시도에서는 barrier 를 보게 된다 — `srvPersistNotificationWithId` 가
   *   자기 트랜잭션에서 하는 것과 같은 보장이다.
   *
   *   suppress 는 **알림에만** 적용한다. 확정·취소·카운터는 그대로 간다 —
   *   canonical helper 의 의미(`suppressed` = 알림을 쓰지 않았다)와 같다.
   */
  notifySuppressed: boolean;
};

/**
 * [R2.1] Seat Commit 겹침 계약 — **읽기 단계**.
 *
 * 겹치는 CONFIRMED/CONTRACT_PENDING이 있으면 여기서 throw한다.
 * 겹치는 PENDING/INVITED는 모아서 돌려준다.
 *
 * `tx.get(query)`로 읽으므로 이 문서들이 트랜잭션 읽기 집합에 들어간다 —
 * 읽은 뒤 누군가 커밋하면 이 트랜잭션은 재시도되고 최신 상태로 다시 판정한다.
 *
 * [DESIGN-LIMIT] limit(200)/limit(100) — callableConfirmApplication이 쓰던
 * 값을 그대로 유지한다. 한 사람이 동시에 들고 있는 활성 관계가 그 수를 넘는
 * 일은 실제로 없고, 트랜잭션 쓰기 한도(500)를 고려한 값이다.
 */
async function srvCollectSeatCommitOverlap(
  tx: FirebaseFirestore.Transaction,
  args: {
    applicantUid: string;
    applicationId: string;
    fd: FirebaseFirestore.DocumentData;
    /**
     * [CROSS-DOMAIN-R5.3E.2] 이 자리를 **비우면서** 잡는 경우의 원 약속.
     *
     *   확정 재배치(A→B)는 같은 사람의 확정 하나를 끝내고 다른 하나를
     *   세우는 단일 사건이다. A와 B는 같은 날 같은 슬롯이라 시간이 겹치는
     *   것이 정상인데, V1 규칙은 "겹치는 CONFIRMED가 있으면 자리를 만들지
     *   않는다"이므로 A가 B를 막는다 — 자기 자신을 막는 셈이다.
     *
     *   그래서 **한 건**만 제외할 수 있게 한다. 이 값은 절대 클라이언트
     *   payload에서 오지 않는다. 호출자는 서버가 만든 proposal을 fresh
     *   read해서 (PROPOSED · 같은 uid · 같은 source · 같은 target)을 확인한
     *   뒤에만 넘긴다. 임의 excludeApplicationId를 받는 경로를 만들면
     *   "겹치는 확정 금지"가 호출자 선언 하나로 무력화된다.
     */
    excludeCommittedId?: string;
  },
): Promise<SeatCommitOverlapPlan> {
  const {applicantUid, applicationId, fd, excludeCommittedId} = args;

  const startTime = (fd.startTime as string | undefined) ?? "";
  const endTime = (fd.endTime as string | undefined) ?? "";
  const businessName = (fd.businessName as string | undefined) ?? "";
  const empty: SeatCommitOverlapPlan = {
    toCancel: [], startTime, endTime, businessName, notifySuppressed: false,
  };

  // R1. 이미 성립한 약속 (차단 대상)
  // [server_297] 예전 limit(200) 한 페이지 → 같은 거래에서 끝까지(2000 넘으면 거절 · 이중 확정 0)
  const cq = db.collection("applications").where("uid", "==", applicantUid).where("status", "in", ["CONFIRMED", "CONTRACT_PENDING"]);
  const committedSnap = {docs: [] as FirebaseFirestore.QueryDocumentSnapshot[]};
  for (let pg: FirebaseFirestore.QuerySnapshot | null = null; ;) {
    const last: FirebaseFirestore.QueryDocumentSnapshot | undefined = pg ? pg.docs[pg.docs.length - 1] : undefined;
    pg = await tx.get((last ? cq.startAfter(last) : cq).limit(200));
    committedSnap.docs.push(...pg.docs);
    if (pg.docs.length < 200) break;
    if (committedSnap.docs.length >= 2000) {
      throw new HttpsError("failed-precondition", "근무 일정 겹침을 확인하지 못했습니다. 관리자에게 문의해 주세요.",
        {code: "OVERLAP_CHECK_INCOMPLETE"});
    }
  }

  // R2. 아직 약속이 아닌 관계 (정리 대상)
  //   INVITED를 포함하는 이유: 약속이 선 뒤에도 겹치는 초대가 살아 있으면
  //   근로자에게 수락할 수 없는 action이 계속 보이고, 그 자리의 pending
  //   카운터도 남는다.
  const tq = db.collection("applications").where("uid", "==", applicantUid).where("status", "in", ["PENDING", "INVITED"]);
  const tentativeSnap = {docs: [] as FirebaseFirestore.QueryDocumentSnapshot[]};
  for (let pg: FirebaseFirestore.QuerySnapshot | null = null; ;) {
    const last: FirebaseFirestore.QueryDocumentSnapshot | undefined = pg ? pg.docs[pg.docs.length - 1] : undefined;
    pg = await tx.get((last ? tq.startAfter(last) : tq).limit(100));
    tentativeSnap.docs.push(...pg.docs);
    if (pg.docs.length < 100 || tentativeSnap.docs.length >= 2000) break;
  }

  if (!startTime || !endTime) return empty;

  const conflictsWith = (other: FirebaseFirestore.DocumentData): boolean =>
    srvCommitmentConflictsWith(fd, other);

  // V1. 겹치는 약속이 있으면 자리를 만들지 않는다.
  for (const existing of committedSnap.docs) {
    if (existing.id === applicationId) continue;
    // [R5.3E.2] 이 commit이 끝내는 약속은 자기 자신과 같이 취급한다.
    if (excludeCommittedId && existing.id === excludeCommittedId) continue;
    if (!conflictsWith(existing.data())) continue;
    const eStart = (existing.data().startTime as string | undefined) ?? "";
    const eEnd = (existing.data().endTime as string | undefined) ?? "";
    throw new HttpsError(
      "failed-precondition",
      "해당 근로자는 같은 시간대에 이미 확정된 근무가 있습니다." +
      (eStart && eEnd ? ` (${eStart}~${eEnd})` : ""),
    );
  }

  // V2. 겹치는 관심 상태 수집
  const toCancel: FirebaseFirestore.QueryDocumentSnapshot[] = [];
  for (const tentative of tentativeSnap.docs) {
    if (tentative.id === applicationId) continue;
    if (conflictsWith(tentative.data())) toCancel.push(tentative);
  }

  // [R7-APPLICATION-LIFECYCLE.1E] 접힐 관계가 있을 때만 barrier 를 읽는다 —
  //   loser 가 없으면 알림도 없으므로 읽을 이유가 없고, 확정 트랜잭션마다
  //   문서 하나를 더 읽게 만들지 않는다.
  const notifySuppressed = toCancel.length > 0 ?
    await srvDeletionBarrierExistsInTx(tx, applicantUid) : false;

  return {toCancel, startTime, endTime, businessName, notifySuppressed};
}

/**
 * [R2.1] Seat Commit 겹침 계약 — **쓰기 단계**.
 *
 * 겹치는 관심 상태를 AUTO_CANCELED로 접고 그 자리의 pending 카운터를 돌려준다.
 *
 * `workDetailCounts[wdId].pendingCount`만 직접 줄인다.
 * slot.pendingCount / TO.totalPending은 syncTOStats가 count()로 절대값을 다시
 * 쓰므로 여기서 또 줄이면 이중 감소로 음수가 스친다.
 * workDetailCounts는 어디서도 재계산되지 않는 canonical counter라
 * 여기서 돌려주지 않으면 그 오차가 영구히 남는다.
 */
function srvApplySeatCommitOverlap(
  tx: FirebaseFirestore.Transaction,
  plan: SeatCommitOverlapPlan,
  args: {applicationId: string; nowTs: FirebaseFirestore.Timestamp},
): void {
  const {applicationId, nowTs} = args;
  for (const doc of plan.toCancel) {
    const d = doc.data();
    tx.update(doc.ref, {
      status: "AUTO_CANCELED",
      canceledAt: nowTs,
      cancelReason: "SCHEDULE_CONFLICT",
      conflictingAppId: applicationId,
      conflictingBusiness: plan.businessName,
      conflictingTime: `${plan.startTime}~${plan.endTime}`,
      statusHistory: admin.firestore.FieldValue.arrayUnion({
        status: "AUTO_CANCELED",
        at: nowTs,
        by: "SYSTEM",
        action: "AUTO_CANCEL",
        reason: "SCHEDULE_CONFLICT",
      }),
    });

    const cToId = d.toId as string | undefined;
    const cSlotId = d.slotId as string | undefined;
    const cWdId = d.wdId as string | undefined;
    if (cToId && cSlotId && cWdId) {
      tx.update(
        db.collection("tos").doc(cToId).collection("slots").doc(cSlotId),
        {
          [`workDetailCounts.${cWdId}.pendingCount`]:
            admin.firestore.FieldValue.increment(-1),
        });
    }

    // ── [R7-APPLICATION-LIFECYCLE.1E] 접힌 관계를 **근로자에게 알린다** ──
    //
    //   예전에는 이 알림의 주인이 **확정한 관리자의 기기**였다.
    //   `callableConfirmApplication` 이 `autoCanceledDetails` 를 돌려주고,
    //   관리자 클라이언트가 그 목록을 돌며 `createNotification` 을 호출했다.
    //   그래서 같은 사건이 입구에 따라 다르게 끝났다.
    //
    //     · 지원 검토 승인 · 초대 수락 · 재배치 수락 · 연장 수락 에서는
    //       loser 가 생겨도 알림을 보내는 코드가 **아무 곳에도 없었다**.
    //     · 직접 확정에서도, 다른 사업장의 지원이 접힌 경우에는
    //       `createNotification` 이 "해당 사업장 관리자와 근무자 간 알림만
    //       허용됩니다" 로 거부된다 — 1D 가 실측한 cross-business race 가
    //       바로 그 경우다.
    //     · 관리자 앱이 응답 전에 죽으면 알림 계약도 함께 사라졌다.
    //
    //   그래서 좌석 계약의 **쓰기 단계**에서 한 번만 만든다. 다섯 writer 가
    //   모두 이 함수를 지나므로 입구에 관계없이 같은 결과가 된다.
    //
    //   같은 트랜잭션에 넣는 이유 — 약속과 취소가 커밋되면 알림도 커밋된다.
    //   푸시는 기존 `onNotificationCreated` 트리거가 담당한다(네트워크 호출을
    //   트랜잭션 안에서 하지 않는다 — 재시도 시 중복 푸시가 된다).
    //
    //   쓰기는 canonical in-tx writer 를 지난다. 탈퇴 barrier 는 읽기 단계에서
    //   같은 트랜잭션으로 읽어 `plan.notifySuppressed` 로 넘어온다 —
    //   `srvPersistNotificationWithId` 가 자기 트랜잭션에서 하는 것과 같은
    //   보장이다(쓰기 단계는 동기라 여기서 읽을 수 없다).
    //
    //   수신자는 접힌 지원서의 주인이고, 그는 이 커밋의 당사자다 — 위 두
    //   쿼리가 `uid == applicantUid` 이므로 loser 는 언제나 본인이다.
    const loserUid = d.uid as string | undefined;
    if (loserUid && !plan.notifySuppressed) {
      const whenBiz = plan.businessName ? `[${plan.businessName}] ` : "";
      const whenTime = plan.startTime && plan.endTime ?
        ` (${plan.startTime}~${plan.endTime})` : "";
      // [R7-APPLICATION-LIFECYCLE.1E.1] 사건 id — 문서 identity + 활성화 세대.
      //   세대는 **읽기 단계에서 읽은 그 snapshot** 에서 온다(`d`). 추가 조회
      //   없고, transaction 재실행에서도 같은 값이 나온다.
      srvPersistNotificationInTx(
        tx, loserUid,
        srvScheduleConflictNotificationId(
          doc.id, srvActivationGeneration(d)), {
          userId: loserUid,
          // 기존 타입을 재사용한다 — 클라이언트 파서·목록 렌더가 그대로 받는다.
          type: "confirmationCanceled",
          category: "personal",
          title: "지원 자동 취소",
          body: "확정된 일정과 시간이 겹쳐 다른 지원이 자동 취소됐어요." +
            (whenBiz || whenTime ?
              `\n확정된 근무: ${whenBiz.trim()}${whenTime}`.trimEnd() : ""),
          data: {
            applicationId: doc.id,
            action: "applicationDetail",
            screen: "applicationDetail",
            reason: "SCHEDULE_CONFLICT",
            ...(d.businessId ? {businessId: d.businessId as string} : {}),
          },
          isRead: false,
          createdAt: nowTs,
        });
    }
  }
}

/**
 * [ISG2] 이 초대가 **장기**인가 — writer(`callableInviteWorker`)와 같은 식.
 *
 *   writer: `isLong = !slotId && (workEndDate || workDays.length > 0)`.
 *   그런데 writer 는 `workDays` 를 `isLong` 과 **무관하게** 그대로
 *   저장한다. 그래서 `slotId` 가 있는 단기 초대에 `workDays` 가 실려오면
 *   문서는 `type:"short"` + `workDays:[...]` 가 된다. 수락 쪽이
 *   `type==="long_term" || workDays.length>0` 로만 보면 그 단기 초대가
 *   **장기로 분류돼 guard 를 통째로 건너뛴다.**
 *
 *   slot 은 하루치 좌석이다 — slotId 가 있으면 언제나 단기다.
 *
 * @param {FirebaseFirestore.DocumentData} appData 초대 지원서 데이터
 * @return {boolean} 장기 초대면 true
 */
function srvIsLongTermInvite(appData: FirebaseFirestore.DocumentData): boolean {
  if (appData["slotId"]) return false;
  const workDays = (appData["workDays"] as string[] | undefined) ?? [];
  return appData["type"] === "long_term" ||
    appData["workEndDate"] != null ||
    workDays.length > 0;
}

// ════════════════════════════════════════════════════════════════════════════
// 🎫 근로자 TO 초대 시스템
//    processExpiredTOInvitations  — 시간별 스케줄러: INVITED → EXPIRED 자동 만료
//    callableInviteWorker         — 관리자가 근로자에게 특정 TO 초대 발송
//    callableAcceptTOInvitation   — 근로자가 초대 수락 (INVITED → CONFIRMED)
//    callableDeclineTOInvitation  — 근로자가 초대 거절 (INVITED → REJECTED)
// ════════════════════════════════════════════════════════════════════════════

/** [R7-P4.4E.11C.0C.0b.1] 대기 관계가 끝나는 방식 — 상태·사유·시각·이력. */
type SrvWaitingTerminal = {
  /**
   * [R7-P4.4E.11C.0C.0b.2 §5·§6] 이 전이가 전제하는 **현재** 상태.
   *
   *   `PENDING_STATUSES = [PENDING, INVITED]` 는 같은 대기 projection 을
   *   공유한다. 그래서 projection 감소는 한 주인이 갖고, 상태 semantics 는
   *   호출자가 갖는다 — 초대 만료는 INVITED→EXPIRED, 계정삭제는
   *   INVITED→AUTO_CANCELED 와 PENDING→CANCELED 다.
   */
  expectStatus: string;
  /** 전이할 종료 상태. 기존 enum 만 쓴다. */
  status: string;
  /** statusHistory 에 남길 action. */
  action: string;
  /** 전이 시각 — 같은 배치 안에서 같은 값을 쓴다. */
  at: admin.firestore.Timestamp;
  /** 그 상태에 딸린 필드(expiredAt / canceledAt + cancelReason). */
  fields: Record<string, unknown>;
};
/**
 * [R7-P4.4E.11C.0C.0b.1 §3·§4·§11] INVITED 를 **종료 상태로 전이**한다 —
 * canonical transition 한 벌.
 *
 *   이 전이에는 counter 계약이 딸려 있다. `PENDING_STATUSES` 는
 *   `[PENDING, INVITED]` 이므로, INVITED 가 끝나면 대기 counter 세 개가
 *   정확히 1 내려가야 한다 — `TO.totalPending` · `slot.pendingCount` ·
 *   `slot.workDetailCounts[wdId].pendingCount`.
 *
 *   그 식을 두 벌로 만들지 않는다. 예전에는 초대 만료 scheduler 안에만
 *   있었고(wdId 해석 체인·invariant·underflow guard·fail-closed 포함),
 *   계정삭제 cleanup 이 같은 일을 하려면 그것을 복제해야 했다. 복제하면
 *   한쪽만 고쳐질 때 counter 가 조용히 갈라진다. 그래서 **옮겼다** —
 *   호출자는 종료 상태와 사유만 정한다.
 *
 *   [§11] 멱등하다. fresh read 가 INVITED 가 아니면 "skipped" 를 돌려주고
 *   아무것도 쓰지 않는다 — 재시도가 counter 를 두 번 내리지 않는다.
 *
 *   [§5] 문서를 지우지 않는다. 초대 이력(누가 언제 어떤 조건으로)은
 *   그대로 남고 상태만 끝난다.
 *
 * @param {FirebaseFirestore.Transaction} tx 실행 중인 transaction
 * @param {FirebaseFirestore.DocumentReference} appRef 대상 지원서
 * @param {SrvWaitingTerminal} terminal 종료 상태·사유·시각·history action
 * @return {Promise<"done" | "skipped">} 전이했는가
 */
async function srvTerminateWaitingApplicationInTx(
  tx: FirebaseFirestore.Transaction,
  appRef: FirebaseFirestore.DocumentReference,
  terminal: SrvWaitingTerminal
): Promise<"done" | "skipped"> {
  // ── Phase 1: 모든 reads (writes 이전에 완료) ──────────────────────────

  // R1. Application fresh read
  const fresh = await tx.get(appRef);
  if (!fresh.exists || fresh.data()!.status !== terminal.expectStatus) {
    // 이미 다른 경로로 처리됨 (EXPIRED/CONFIRMED/REJECTED 등) — idempotent skip
    return "skipped";
  }
  const appData = fresh.data()!;
  const toId = appData.toId as string | undefined;
  const slotId = appData.slotId as string | undefined;
  const selectedWorkType = appData.selectedWorkType as string | undefined;
  const appWdId = appData.wdId as string | undefined;

  // R2. Slot read (toId/slotId 있을 때 — write 이전 완료 필수)
  let slotRef: FirebaseFirestore.DocumentReference | undefined;
  let slotSnap: FirebaseFirestore.DocumentSnapshot | undefined;
  if (slotId && toId) {
    slotRef = db.collection("tos").doc(toId).collection("slots").doc(slotId);
    slotSnap = await tx.get(slotRef); // ← 반드시 write 이전
  }

  // ── wdId resolution & validation (모든 reads 완료 후, writes 이전) ──

  // slot schema 판별
  let wds: Record<string, unknown>[] = [];
  let isNewSchemaSlot = false;
  if (slotSnap?.exists) {
    wds = (slotSnap.data()!.workDetails as Record<string, unknown>[] | undefined) ?? [];
    isNewSchemaSlot = wds.some(
      (wd) => typeof wd["wdId"] === "string" && (wd["wdId"] as string).length > 0
    );
  }

  // wdId resolution priority chain
  // Priority 1: app.wdId 직접 사용
  let resolvedWdId: string | undefined = appWdId;
  if (!resolvedWdId && isNewSchemaSlot && selectedWorkType) {
    // Priority 2: composite workDetailId (workType_startTime_endTime)
    const workDetailId = appData.workDetailId as string | undefined;
    if (workDetailId && workDetailId.split("_").length >= 3) {
      const m = wds.find(
        (wd) => `${wd["workType"]}_${wd["startTime"]}_${wd["endTime"]}` === workDetailId
      );
      if (m?.["wdId"]) resolvedWdId = m["wdId"] as string;
    }
    // Priority 3: triple exact match
    if (!resolvedWdId) {
      const startTime = appData.startTime as string | undefined;
      const endTime = appData.endTime as string | undefined;
      if (startTime && endTime) {
        const m = wds.find(
          (wd) => wd["workType"] === selectedWorkType &&
                  wd["startTime"] === startTime && wd["endTime"] === endTime
        );
        if (m?.["wdId"]) resolvedWdId = m["wdId"] as string;
      }
    }
    // Priority 4: unique workType
    if (!resolvedWdId) {
      const same = wds.filter((wd) => wd["workType"] === selectedWorkType);
      if (same.length === 1 && same[0]["wdId"]) {
        resolvedWdId = same[0]["wdId"] as string;
      }
    }
  }

  // [Phase 8.1E.2C] CANONICAL INVARIANT:
  // new-schema slot에서 resolvedWdId가 결정됐으면 workDetailCounts 엔트리가 반드시 존재해야 함
  // (app.wdId 원본 여부와 무관 — resolve 결과 기준)
  if (resolvedWdId && isNewSchemaSlot && slotSnap?.exists) {
    const wdc = slotSnap.data()!.workDetailCounts as
      Record<string, {pendingCount?: number}> | undefined;
    if (!wdc || wdc[resolvedWdId] === undefined) {
      throw new Error(
        `DATA INVARIANT: new-schema slot resolvedWdId=${resolvedWdId} but ` +
        `workDetailCounts entry missing — status EXPIRED 처리 금지 (app=${appRef.id})`
      );
    }
    // [Phase 8.1E.2C] UNDERFLOW CHECK:
    // pendingCount <= 0이면 -1 금지 (counter drift 생성 차단)
    const currentPending = wdc[resolvedWdId].pendingCount ?? 0;
    if (currentPending <= 0) {
      throw new Error(
        `UNDERFLOW GUARD: workDetailCounts[${resolvedWdId}].pendingCount=${currentPending}` +
        ` (<=0) — counter mutation 금지 (app=${appRef.id})`
      );
    }
  }

  // [Phase 8.1E.2D] FAIL-CLOSED: new-schema slot에서 wdId resolve 실패
  // → aggregate 포함 전체 mutation 금지 (recount dependency 금지)
  if (isNewSchemaSlot && !resolvedWdId) {
    throw new Error(
      `FAIL-CLOSED: new-schema slot에서 workDetail resolve 실패 ` +
      `(toId=${toId}, slotId=${slotId}, app=${appRef.id}) ` +
      `— aggregate-only mutation 금지`
    );
  }

  // [R7-P4.4E.11C.0C.0b.2 §14] slot 집계도 같은 기준으로 본다.
  //
  //   wd 단위 guard 만 있을 때는 slot 집계가 이미 0 인데 -1 을 더 내리는
  //   경로가 남았다. 읽은 문서가 그대로 있으므로 **추가 read 가 없다.**
  //   예전 계정삭제 cleanup 은 이것을 `Math.min` 으로 조용히 깎았다 —
  //   그러면 "0 인데 대기자가 있다"는 모순이 소리 없이 남는다(§15).
  if (slotSnap?.exists) {
    const slotPending = (slotSnap.data()!.pendingCount as number | undefined) ?? 0;
    if (slotPending <= 0) {
      throw new Error(
        `UNDERFLOW GUARD: slot.pendingCount=${slotPending}` +
        ` (<=0) — counter mutation 금지 (app=${appRef.id})`
      );
    }
  }

  // ── Phase 2: 모든 writes (모든 reads + validation 완료 후) ──────────

  // W1. Application → 종료 상태
  tx.update(appRef, {
    status: terminal.status,
    ...terminal.fields,
    statusHistory: admin.firestore.FieldValue.arrayUnion({
      status: terminal.status, at: terminal.at, by: null,
      action: terminal.action,
    }),
  });

  // W2. Slot + TO counter decrements
  if (slotRef && toId) {
    const slotUpdate: Record<string, unknown> = {
      pendingCount: admin.firestore.FieldValue.increment(-1),
    };
    // [Phase 8.1E.5] workTypeCounts.pendingCount 제거 — workDetailCounts canonical
    if (resolvedWdId) {
      // new-schema slot: canonical counter decrement (invariant 통과한 경우만 여기 도달)
      slotUpdate[`workDetailCounts.${resolvedWdId}.pendingCount`] =
        admin.firestore.FieldValue.increment(-1);
    }
    tx.update(slotRef, slotUpdate);
    tx.update(db.collection("tos").doc(toId), {
      totalPending: admin.firestore.FieldValue.increment(-1),
    });
  }
  return "done";
}

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  srvLongTermCommitmentOnDay,
  srvLongTermConflictDay,
  srvLongTermEligibleOnDay,
  srvAppGrantRefs,
  srvLifecycleCancelBulk,
  srvInviteWindowClosed,
  srvInviteRecruitClosureBlock,
  srvWithdrawInvitesByBusinessEnd,
  srvInviteUnitBlock,
  srvInviteReviewWindowOpen,
  srvApplicantReviewAccessBlockAsync,
  srvPrepareSeatReturnInTx,
  srvIsLongTermApplication,
  _hasTimeOverlap,
  _shiftOverlapDayOffsets,
  _shiftOverlapsAtDayOffset,
  _isConflictShortTerm,
  srvCommitmentConflictsWith,
  srvPersonRef,
  srvCollectSeatCommitOverlap,
  srvApplySeatCommitOverlap,
  srvIsLongTermInvite,
  SrvWaitingTerminal,
  srvTerminateWaitingApplicationInTx,
};
