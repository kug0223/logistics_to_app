// posting/slot_close.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {HttpsError} from "firebase-functions/v2/https";
import {type Timestamp} from "firebase-admin/firestore";
import * as admin from "firebase-admin";
import {srvAssertBizOpenInTx} from "../common/business";
import {onCall} from "../common/callable";
import {srvNormalizeIdList} from "../common/errors";
import {db} from "../common/firebase";
import {srvPersistNotification} from "../common/notify";
import {srvMinWageSlotViolations52} from "../common/payroll";
import {CONFIRMED_STATUSES} from "../common/statuses";
import {srvWorkDateParts, kstDayKey, kstWall} from "../common/kst";
import {
  ARCHIVE_REOPEN_MESSAGE,
  SRV_APP_GROUP_MAX_WRITES,
  assertNoPostingRelations,
  getEffectiveActivePostingCountTx,
  postingRelationBlockMessage,
  resolvePostingCapacityContextTx,
  srvFlexToFullFromSlots,
  srvPostingCleanupAll,
  srvRethrowPartialDenied,
  srvSlotEntries52,
  srvSyncToStatusSafely,
  srvThrowMinWage52,
} from "./shared";
import type {RelationCheck} from "./shared";
import {authorizeBusiness, authorizeBusinessInTx, requireAuth} from "../common/guard";

/**
 * [POSTING-V2-01C.1] 선택한 슬롯들에 연결된 관계가 있는지 확인한다.
 * 하나라도 걸리면 요청 전체를 차단한다 — 부분 삭제는 하지 않는다.
 *
 * application은 slotId로 정확히 연결한다. workDate만으로 질의하면 같은 날짜의
 * 다른 슬롯·다른 공고 지원서까지 섞이므로 쓰지 않는다.
 * contract는 slotId가 없어 toId로 모아 슬롯 날짜(KST)와 대조한다.
 * @param {string} toId 대상 공고 id
 * @param {string} businessId 교차검증된 사업장 id
 * @param {string[]} slotIds 삭제 요청된 슬롯 id 목록
 * @param {admin.firestore.DocumentSnapshot[]} slotSnaps 호출자가 이미 읽은 슬롯 문서
 * @return {Promise<RelationCheck>} blocked=true면 삭제 불가
 */
async function assertNoSlotRelations(
  toId: string,
  businessId: string,
  slotIds: string[],
  slotSnaps: admin.firestore.DocumentSnapshot[],
): Promise<RelationCheck> {
  try {
    // 1. 선택 슬롯의 지원서 — status 필터 없음, 문서 존재 자체가 관계
    const appSnaps = await Promise.all(
      slotIds.map((slotId) =>
        db.collection("applications")
          .where("toId", "==", toId)
          .where("businessId", "==", businessId)
          .where("slotId", "==", slotId)
          .limit(1)
          .get()
      )
    );
    if (appSnaps.some((s) => !s.empty)) {
      return {blocked: true, reason: "APPLICATION_EXISTS"};
    }

    // 2. 계약 — slotId가 없으므로 toId로 모아 슬롯 날짜와 대조
    const CONTRACT_SCAN_LIMIT = 300;
    const contractSnap = await db.collection("employment_contracts")
      .where("toId", "==", toId)
      .limit(CONTRACT_SCAN_LIMIT)
      .get();
    if (contractSnap.size >= CONTRACT_SCAN_LIMIT) {
      // 전수 확인 불가 — 이만큼 계약이 있는 공고의 날짜를 지우게 두지 않는다
      return {blocked: true, reason: "CONTRACT_SCAN_TRUNCATED"};
    }
    if (!contractSnap.empty) {
      const targetDates = new Set<string>();
      // [POSTING-V2-03M.1] 날짜를 읽을 수 없는 슬롯은 어떤 계약과도 대조할 수
      //   없다. 이전에는 그런 슬롯이 targetDates에 들어가지 않아 계약 검사에서
      //   조용히 빠졌다 — 그 날짜의 계약이 있어도 삭제가 통과했다.
      //   지원서는 slotId로 정확히 보므로 영향이 없지만, 계약은 slotId가 없어
      //   날짜로만 잇는다. 그래서 계약이 하나라도 있으면 그 슬롯의 날짜일
      //   가능성을 배제할 근거가 없고, 보수적으로 막는다.
      //   계약이 아예 없으면 이 분기에 오지 않으므로 정리는 계속 가능하다.
      let hasUndatedTarget = false;
      for (const snap of slotSnaps) {
        if (!snap.exists) continue;
        const d = snap.data()?.date as admin.firestore.Timestamp | undefined;
        // employment_contracts.workDate 포맷(KST YYYY-MM-DD)
        if (d?.toMillis) targetDates.add(kstDayKey(d));
        else hasUndatedTarget = true;
      }
      if (hasUndatedTarget) {
        return {blocked: true, reason: "CONTRACT_EXISTS"};
      }
      for (const doc of contractSnap.docs) {
        const wd = doc.data().workDate as string | undefined;
        if (wd && targetDates.has(wd)) {
          return {blocked: true, reason: "CONTRACT_EXISTS"};
        }
      }
    }

    return {blocked: false, reason: ""};
  } catch (e) {
    console.error(`[deleteGuard] 슬롯 관계 확인 실패 (toId=${toId}):`, e);
    return {blocked: true, reason: "RELATION_CHECK_FAILED"};
  }
}

/**
 * 슬롯 삭제 차단 메시지 — 다음 행동(날짜 종료)을 함께 안내한다.
 * @param {string} reason assertNoSlotRelations가 반환한 사유
 * @return {string} 사용자에게 보여줄 메시지
 */
function slotRelationBlockMessage(reason: string): string {
  if (reason === "RELATION_CHECK_FAILED") {
    return "지원·근무 기록을 확인하지 못해 삭제할 수 없습니다. 잠시 후 다시 시도해주세요.";
  }
  return "선택한 날짜에 지원 또는 근무 기록이 있어 삭제할 수 없습니다. " +
    "해당 날짜의 모집을 중단하려면 날짜 종료를 이용해주세요.";
}

// ─── 12. callableCloseSlots ───────────────────────────────────────────────────
export const callableCloseSlots = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {toId, slotIds, businessId, cleanupOnly} = request.data as {
      toId: string;
      slotIds: string[];
      businessId: string;
      // [판정295 F295-CLOSE-01] 이미 닫은 날짜의 남은 대기만 정리(닫기 다시 쓰기 0 · 최초 closedAt/closedBy 보존)
      cleanupOnly?: boolean;
    };
    if (cleanupOnly !== undefined && typeof cleanupOnly !== "boolean") {
      throw new HttpsError("invalid-argument", "cleanupOnly 는 true/false 입니다.");
    }
    if (!toId) throw new HttpsError("invalid-argument", "toId 필수");
    if (!Array.isArray(slotIds) || slotIds.length === 0)
      throw new HttpsError("invalid-argument", "slotIds 필수");
    if (slotIds.length > 100) throw new HttpsError("invalid-argument", "slotIds는 최대 100개");
    // [판정293] 입력 고유화 — 같은 id 두 번이면 응답 수치(처리 수 등)가 틀렸다.
    const csIds = srvNormalizeIdList(slotIds as unknown[], "slotIds");
    if (!businessId) throw new HttpsError("invalid-argument", "businessId 필수");

    // [PERM-TO-03] 서브어드민 canManageTo 세부 권한 검증 — callablePublishTO와 대칭
    await authorizeBusiness(callerUid, businessId, {perm: "canManageTo"}); // [POSTING-AUTH-43]

    // [S4-FIX] toId ↔ businessId 교차검증 — 다른 사업장 TO 슬롯 조작 차단
    const toDocSnap = await db.collection("tos").doc(toId).get();
    if (!toDocSnap.exists) throw new HttpsError("not-found", "TO를 찾을 수 없습니다.");
    if ((toDocSnap.data()?.businessId as string) !== businessId) {
      throw new HttpsError("permission-denied", "해당 TO가 요청한 사업장에 속하지 않습니다.");
    }

    const now = admin.firestore.FieldValue.serverTimestamp();

    // [POSTING-AUTH-44] 단계마다 권한 판정과 같은 커밋으로 쓴다. 앞 단계가 커밋된 뒤 막히면 반영 범위를 알리고 거절한다.
    const closeDone = {slotsClosed: 0, applicationsRejected: 0};
    let tokens = new Map<string, string>();
    const notClosedSlotIds: string[] = [];
    if (!cleanupOnly) {
      // 1. 슬롯 closed + [판정295] 진행 표식(서버 전용 컬렉션 · 같은 닫기 사건 token)을 **같은 권한 커밋**으로.
      //    슬롯 100개 × (슬롯 1 + 표식 1) = 200 쓰기 ≤ 500 — 한 커밋.
      const token = srvCloseCleanupNewToken();
      const batch = new SrvAuthorityBatch(callerUid, businessId);
      for (const slotId of csIds) {
        batch.update(
          db.collection("tos").doc(toId).collection("slots").doc(slotId),
          {isManualClosed: true, status: "closed", closedAt: now, closedBy: callerUid, closeCleanupToken: token}
        );
        batch.set(srvCloseCleanupRef(toId, slotId), {
          toId, slotId, businessId, token, closedAt: now, closedBy: callerUid,
          createdAt: now, nextAttemptAt: now, attempts: 0, lastError: null,
        });
        tokens.set(slotId, token);
      }
      try {
        await batch.commit();
        closeDone.slotsClosed = csIds.length;
      } catch (e) {
        srvRethrowPartialDenied(e, closeDone);
      }
    } else {
      // [판정295] cleanupOnly: 닫힌 날짜만 · 닫기 필드(closedAt/closedBy)는 쓰지 않는다. 권한은 정리 커밋마다 fresh 로 다시 본다.
      // [판정296 C296-CLOSE-R2] 표식 없는 기존 잔여(legacy)도 **먼저 같은 권한 거래에서 사건 표식을 등록**한다 — 그 거래가 본 닫기
      //   (closedAt)에 token 으로 묶인다. 그래서 (1) 멈춘 옛 요청이 재오픈→새 닫기 뒤 새 사건의 대기를 거절하지 않고(token 불일치 = 끝난 사건),
      //   (2) 중간 실패해도 표식이 남아 매시가 이어 처리한다(resumable 약속의 근거).
      let adopted: {tokens: Map<string, string>; notClosed: string[]};
      try {
        adopted = await srvCloseAdoptCleanupMarkers(callerUid, businessId, toId, csIds);
      } catch (e) {
        srvRethrowPartialDenied(e, closeDone);
      }
      tokens = adopted!.tokens;
      notClosedSlotIds.push(...adopted!.notClosed);
    }

    // 2–4. 대기 정리 → 공고 상태 → 표식 삭제 — 매시 재개와 같은 helper. 조회 실패까지 미완료로 잡는다.
    let flow: {outcomes: SrvCloseSlotOutcome[]; toStatusFailed: boolean; markersLeft: Set<string>};
    try {
      flow = await srvCloseSlotsCleanupFlow(callerUid, businessId, toId, tokens, closeDone);
    } catch (e) {
      srvRethrowPartialDenied(e, closeDone);
    }
    const failedSlotIds = flow!.outcomes.filter((o) => o.state === "failed").map((o) => o.slotId);
    if (failedSlotIds.length > 0 || flow!.toStatusFailed) {
      // 닫기는 커밋됐고 일부 대기 정리·공고 상태 갱신이 남았다.
      // [판정296 C296-CLOSE-R2] resumable 은 **남은 표식이 그 일을 맡을 때만** true — 실패한 슬롯마다 사건 표식이 남아 있고,
      //   공고 상태 실패면 표식이 하나 이상 남아 있어야 한다(매시가 그 표식으로 공고 상태를 다시 본다). 아니면 false(같은 요청 재호출 필요).
      const left = flow!.markersLeft;
      const resumable = failedSlotIds.every((id) => left.has(id)) && (!flow!.toStatusFailed || left.size > 0);
      throw new HttpsError("aborted", "일부 슬롯 정리를 마치지 못했습니다. 다시 시도해 주세요.",
        {code: "CLOSE_SLOTS_INCOMPLETE", mode: cleanupOnly ? "cleanupOnly" : "close", ...closeDone,
          failedSlotIds, toStatusFailed: flow!.toStatusFailed, resumable});
    }

    return {success: true, canceledCount: closeDone.applicationsRejected,
      // [판정295] additive
      mode: cleanupOnly ? "cleanupOnly" : "close", notClosedSlotIds};
  }
);

// ─── 12.5. callableReopenSlots ───────────────────────────────────────────────
// 슬롯 일괄 재오픈 — reopenedBy 서버 강제, open/full 서버 원자적 판단
// TOCTOU 방지: 각 슬롯 confirmedCount/requiredCount를 트랜잭션 내에서 읽어 status 결정
// [CF-ONLY] batchReopenSlots 클라이언트 직접 쓰기에서 전환 (reopenedBy 위조 차단)
// [4I.0C] 서버 lifecycle guard 추가:
//   TO-level : isManualClosed(전체 수동종료) / FULL TO → 즉시 거절
//   Slot-level: status="closed" / isManualClosed=true / 과거날짜 / 당일 근무시간 경과 → 거절
// Input : { toId, slotIds, businessId }
// Output: { success, reopenedCount }
export const callableReopenSlots = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);

    const {toId, slotIds, businessId} = request.data as {
      toId?: string;
      slotIds?: string[];
      businessId?: string;
    };
    if (!toId) throw new HttpsError("invalid-argument", "toId 필수");
    if (!Array.isArray(slotIds) || slotIds.length === 0)
      throw new HttpsError("invalid-argument", "slotIds 필수");
    if (slotIds.length > 100) throw new HttpsError("invalid-argument", "slotIds는 최대 100개");
    // [판정293] 입력 고유화 — 같은 id 두 번이면 응답 수치(처리 수 등)가 틀렸다.
    const roIds = srvNormalizeIdList(slotIds as unknown[], "slotIds");
    if (!businessId) throw new HttpsError("invalid-argument", "businessId 필수");

    // [PERM-TO-04] 서브어드민 canManageTo 세부 권한 검증 — callablePublishTO와 대칭
    await authorizeBusiness(callerUid, businessId, {perm: "canManageTo"}); // [POSTING-AUTH-43]

    // toId ↔ businessId 교차검증 — 다른 사업장 TO 슬롯 조작 차단
    const toDocSnap = await db.collection("tos").doc(toId).get();
    if (!toDocSnap.exists) throw new HttpsError("not-found", "TO를 찾을 수 없습니다.");
    const toData = toDocSnap.data()!;
    if ((toData.businessId as string) !== businessId) {
      throw new HttpsError("permission-denied", "해당 TO가 요청한 사업장에 속하지 않습니다.");
    }

    // [4I.0C] TO-level lifecycle guard ─────────────────────────────────────────
    // Guard A: 전체 공고 수동종료(callableCloseTOManually) → slot reopen 우회 차단
    //   복구 경로: callableUpdateTO (FLEX에 4I.1에서 UI 추가 예정)
    if (toData.isManualClosed === true) {
      throw new HttpsError(
        "failed-precondition",
        "종료된 전체 공고는 먼저 공고를 재오픈해야 합니다."
      );
    }
    // Guard B: FULL TO — 정원 충족은 syncTOStats canonical. 확정 취소 → ACTIVE가 올바른 경로
    // [INVITE-CAPACITY] 슬롯 공고의 FULL 은 "열린 슬롯이 모두 찼다"(srvFlexToFullFromSlots)라
    //   수동 마감한 **미충원 날짜**는 그 판정에 들어가지 않는다. 이 가드를 그대로 두면
    //   다른 날짜가 모두 찼을 때 그 날짜를 영영 되살릴 수 없다. 재오픈은 아래에서
    //   슬롯마다 자기 정원으로 open/full 을 정하므로(Guard 4) 초과 모집은 생기지 않는다.
    //   슬롯 없는 공고에는 이 경로가 없다(가드는 남겨 둔다).
    const reopenIsFlex = toData.type === "flex" || toData.toType === "flex";
    if (!reopenIsFlex && (toData.status as string) === "FULL") {
      throw new HttpsError(
        "failed-precondition",
        "정원이 충족된 공고는 확정 취소를 통해서만 모집 상태로 변경됩니다."
      );
    }
    // Note: TIME_EXPIRED / POSTING_EXPIRED 차단은 slot Guard 2(isManualClosed=false)로 충분.
    //   processTOExpiry: slot.isManualClosed write 없음 → false 유지 → Guard 2에서 거절.
    //   별도 TO.closedReason 체크 불필요 (defense-in-depth 중복 guard 생략).
    // ─────────────────────────────────────────────────────────────────────────

    const now = admin.firestore.FieldValue.serverTimestamp();

    // [CAPACITY-STAGE3B] pre-TX actor-based limit 제거 — owner scope-total TX resolver로 전환
    // [FLEX-REOPEN-LIMIT] capacity 검증은 아래 TX 내 resolvePostingCapacityContextTx로 처리

    // [FLEX-REOPEN-ATOMICITY] 슬롯 재오픈 + TO cascade + active-limit 검증을 단일 트랜잭션으로 통합
    //   이전: 슬롯별 독립 트랜잭션 N개 병렬 → TO cascade 별도 write (비원자, active-limit 미검증)
    //   이후: 하나의 runTransaction에서 모든 슬롯 + TO + limit 처리 → 완전 원자 보장
    //
    //   동시성 보장:
    //   - 두 다른 FLEX TO 동시 재오픈: 둘 다 tx.get(active query) → Firestore serializable 격리
    //     → 하나 commit 후 나머지 retry → 재카운트 → 한도 초과 시 reject. 최대 1개만 신규 ACTIVE.
    //   - 같은 TO 내 다중 호출: toRef 충돌 → Firestore retry → cascade 중복 없음.
    const toRef = db.collection("tos").doc(toId);
    const slotRefs = roIds.map((id) => toRef.collection("slots").doc(id));

    type SlotEligibleUpdate = {
      ref: admin.firestore.DocumentReference;
      payload: Record<string, unknown>;
      slotDate: admin.firestore.Timestamp | undefined;
    };
    type SlotRejection = {success: false; reason: string; message: string};

    const {reopenedCount, failures} = await db.runTransaction(async (tx) => {
      await authorizeBusinessInTx(tx, callerUid, businessId, {perm: "canManageTo"}); // [POSTING-AUTH-43] 회수가 먼저 커밋되면 거절
      // (A) TO + 모든 슬롯 동시 read (동일 트랜잭션 스냅샷 — TOCTOU 차단)
      const [toTxSnap, ...slotSnaps] = await Promise.all([
        tx.get(toRef),
        ...slotRefs.map((ref) => tx.get(ref)),
      ]);

      // [ARCHIVE-CASCADE-PAGINATION] 슬롯 재오픈은 사업장을 보지 않았다 — 운영 종료 뒤에도 수동
      //   마감 슬롯을 다시 열고, 부모 공고를 ACTIVE 로 바꾸며 closedReason(BUSINESS_DEACTIVATED)을
      //   지웠다. 종료 트랜잭션과 같은 사업장 문서를 여기서 읽는다.
      await srvAssertBizOpenInTx(tx, businessId, ARCHIVE_REOPEN_MESSAGE);

      // (B) TO-level lifecycle 재검증 (트랜잭션 스냅샷 기준)
      const toTxData = toTxSnap.data() ?? {};
      if (toTxData.isManualClosed === true) {
        throw new HttpsError("failed-precondition", "종료된 전체 공고는 먼저 공고를 재오픈해야 합니다.");
      }
      if (!reopenIsFlex && (toTxData.status as string) === "FULL") {
        throw new HttpsError("failed-precondition", "정원이 충족된 공고는 확정 취소를 통해서만 모집 상태로 변경됩니다.");
      }

      // (C) 슬롯 eligibility 판단 (기존 Guard 1~4 동일 — 의미 변경 없음)
      const nowMs = Date.now();
      const nowKst = kstWall(nowMs);
      const todayKstStr = kstDayKey(nowMs);
      const kstHHMM =
        String(nowKst.hour).padStart(2, "0") +
        ":" +
        String(nowKst.minute).padStart(2, "0");

      const eligibleUpdates: SlotEligibleUpdate[] = [];
      const txRejections: SlotRejection[] = [];

      for (let i = 0; i < slotSnaps.length; i++) {
        const slotSnap = slotSnaps[i];
        const slotRef = slotRefs[i];

        if (!slotSnap.exists) {
          txRejections.push({success: false, reason: "NOT_FOUND", message: "슬롯을 찾을 수 없습니다."});
          continue;
        }

        const d = slotSnap.data()!;

        // Guard 1: 이미 열린 슬롯 (open/full)
        if ((d.status as string) !== "closed") {
          txRejections.push({success: false, reason: "NOT_CLOSED", message: "이미 열려 있는 슬롯입니다."});
          continue;
        }

        // Guard 2: 수동 종료(isManualClosed=true)가 아닌 슬롯 차단
        //   TIME_EXPIRED(processTOExpiry): isManualClosed write 없음 → false → 거절
        //   PARENT_TO_EXPIRED(processTOExpiry slots): isManualClosed write 없음 → false → 거절
        if (!(d.isManualClosed as boolean | undefined)) {
          txRejections.push({success: false, reason: "NOT_MANUAL_CLOSED", message: "수동으로 종료한 날짜만 다시 열 수 있습니다."});
          continue;
        }

        const slotDateTs = d.date as admin.firestore.Timestamp | undefined;
        if (slotDateTs) {
          const slotDateStr = kstDayKey(slotDateTs);

          // Guard 3: 과거 날짜 차단 (client: date.isBefore(today) 와 동일 정책)
          if (slotDateStr < todayKstStr) {
            txRejections.push({success: false, reason: "PAST_DATE", message: "지난 근무 날짜는 다시 열 수 없습니다."});
            continue;
          }

          // Guard 4: 당일 — 모든 workDetail endTime 경과 시 차단
          //   (client: workDetails.every((d) => d.isTimeExpired) 와 동일 정책)
          if (slotDateStr === todayKstStr) {
            const wds = (d.workDetails as Array<{endTime?: string}> | undefined) ?? [];
            if (wds.length > 0) {
              const allExpired = wds.every((wd) => {
                const end = (wd.endTime as string | undefined) ?? "23:59";
                return end <= kstHHMM;
              });
              if (allExpired) {
                txRejections.push({success: false, reason: "WORK_TIME_EXPIRED", message: "근무 시간이 이미 종료된 날짜는 다시 열 수 없습니다."});
                continue;
              }
            }
          }
        }

        const confirmed = (d.confirmedCount as number | undefined) ?? 0;
        const rawWDs = (d.workDetails as Record<string, unknown>[] | undefined) ?? [];
        const required = rawWDs.reduce(
          (acc, wd) => acc + ((wd.requiredCount as number | undefined) ?? 0), 0
        );
        // 정원이 찬 슬롯은 full 유지 — open으로 강제 시 초과 지원 허용됨
        const newStatus = required > 0 && confirmed >= required ? "full" : "open";

        eligibleUpdates.push({
          ref: slotRef,
          payload: {
            isManualClosed: false,
            status: newStatus,
            reopenedAt: now,
            reopenedBy: callerUid, // 서버 강제 — 클라이언트 위조 불가
            closedAt: admin.firestore.FieldValue.delete(),
            closedBy: admin.firestore.FieldValue.delete(),
            // [판정295 F295-CLOSE-01] 다시 열면 그 닫기 사건의 대기 정리 약속도 끝난다(옛 표식이 새 지원을 거절하지 않게).
            closeCleanupToken: admin.firestore.FieldValue.delete(),
          },
          slotDate: slotDateTs,
        });
      }

      // (D) 재오픈 가능한 슬롯이 없으면 전체 실패 (커밋 없음 — rollback)
      if (eligibleUpdates.length === 0) {
        if (txRejections.length > 0) {
          throw new HttpsError("failed-precondition", txRejections[0].message);
        }
        throw new HttpsError("failed-precondition", "재오픈 가능한 슬롯이 없습니다.");
      }

      // (E) 부모 TO 활성화 필요 여부 — CLOSED/EXPIRED → ACTIVE 전환 시에만 count 증가
      const currentTOStatus = toTxData.status as string | undefined;
      const parentNeedsActivation =
        !toTxData.isManualClosed &&
        (currentTOStatus === "CLOSED" || currentTOStatus === "EXPIRED");

      // (F) [CAPACITY-STAGE3B] CLOSED/EXPIRED → ACTIVE 전환 시 owner scope-total TX capacity check
      //   부모 이미 ACTIVE: count 증가 없으므로 limit 검증 불필요 (§5 준수)
      let rsActiveScopeKey: string | undefined;
      if (parentNeedsActivation) {
        const nowMsRS = Date.now();
        const rsCtx = await resolvePostingCapacityContextTx(tx, businessId);
        const effectiveCountRS = await getEffectiveActivePostingCountTx(tx, rsCtx.scopeKey, nowMsRS);
        if (effectiveCountRS >= rsCtx.activePostingCapacity) {
          throw new HttpsError("resource-exhausted", `MAX_ACTIVE_TO_LIMIT:${rsCtx.activePostingCapacity}`);
        }
        rsActiveScopeKey = rsCtx.scopeKey;
      }

      // [MW-52] 재오픈은 모집을 다시 여는 쓰기 — 다시 열 슬롯의 날짜·업무 임금으로 본다(원자적 트랜잭션: 하나라도 미달이면 전체 거절).
      //   [SERVER-MERGE-1] DEV .75 REOPEN(6e4d0671) 호출 자리.
      if (toTxData.isPublished === true && eligibleUpdates.length > 0) {
        const mwIds = new Set(eligibleUpdates.map((u) => u.ref.id));
        const mwCfg = (await tx.get(db.collection("settings").doc("wage_config"))).data() ?? {};
        srvThrowMinWage52(srvMinWageSlotViolations52(mwCfg,
          srvSlotEntries52(slotSnaps.filter((s) => mwIds.has(s.id)), true)), " 업무 임금을 고친 뒤 다시 열어 주세요.");
      }

      // (G) 슬롯 업데이트 기록 (모든 eligible 슬롯)
      for (const {ref, payload} of eligibleUpdates) {
        tx.update(ref, payload);
        tx.delete(srvCloseCleanupRef(toId, ref.id)); // [판정295] 표식 제거(없으면 no-op)
      }

      // (H) 부모 TO cascade — 기존 필드 동일, EXPIRED 경우 applicationDeadline 갱신
      //   [MEDIUM-2 수정 2026-07-17] EXPIRED 상태도 ACTIVE로 복구 (기존 동작 유지)
      //   [MEDIUM-2 FIX-B] closedReason 잔존 + applicationDeadline 미갱신 버그 수정 (기존 동작 유지)
      if (parentNeedsActivation) {
        // [CAPACITY-STAGE3B] TX resolver 확정 scopeKey (owner-scope 보장)
        // rsActiveScopeKey は parentNeedsActivation==true 時 resolvePostingCapacityContextTx で確定済み
        const toUpdatePayload: Record<string, unknown> = {
          status: "ACTIVE",
          closedAt: admin.firestore.FieldValue.delete(),
          closedReason: admin.firestore.FieldValue.delete(),
          isManualClosed: false,
          statusUpdatedAt: admin.firestore.FieldValue.serverTimestamp(),
          postingCapacityScopeKey: rsActiveScopeKey!,
        };
        if (currentTOStatus === "EXPIRED") {
          // 가장 이른 eligible 슬롯 workDate를 applicationDeadline으로 갱신 — 재만료 방지
          const eligibleDates = eligibleUpdates
            .map((u) => u.slotDate)
            .filter((t): t is admin.firestore.Timestamp => t != null);
          if (eligibleDates.length > 0) {
            const earliest = eligibleDates.reduce((min, t) =>
              t.toMillis() < min.toMillis() ? t : min
            );
            toUpdatePayload.applicationDeadline = earliest;
          }
        }
        tx.update(toRef, toUpdatePayload);
      }

      return {reopenedCount: eligibleUpdates.length, failures: txRejections};
    });

    if (failures.length > 0) {
      console.warn(
        `[ReopenSlots] TO(${toId}): ${failures.length}개 슬롯 eligibility 거절:`,
        failures.map((f) => f.reason).join(", ")
      );
    }

    // [INVITE-CAPACITY] FULL 공고에서 미충원 날짜를 되살렸으면 FULL 이 아니다 —
    //   슬롯 status 에서 다시 정한다(지원서 변화가 없어 syncTOStats 가 깨지 않는다).
    if (reopenIsFlex && reopenedCount > 0) {
      try {
        const reopenToRef = db.collection("tos").doc(toId);
        await srvSyncToStatusSafely(reopenToRef, 0, 0,
          await srvFlexToFullFromSlots(reopenToRef));
      } catch (e) {
        console.warn(`[ReopenSlots] TO(${toId}) FULL 재판정 실패:`, e);
      }
    }

    return {success: true, reopenedCount};
  }
);

// ─── 13. callableDeleteSlots ──────────────────────────────────────────────────
export const callableDeleteSlots = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {toId, slotIds, businessId} = request.data as {
      toId: string;
      slotIds: string[];
      businessId: string;
    };
    if (!toId) throw new HttpsError("invalid-argument", "toId 필수");
    if (!Array.isArray(slotIds) || slotIds.length === 0)
      throw new HttpsError("invalid-argument", "slotIds 필수");
    if (slotIds.length > 100) throw new HttpsError("invalid-argument", "slotIds는 최대 100개");
    if (!businessId) throw new HttpsError("invalid-argument", "businessId 필수");

    // [POSTING-V2-03L.1] 같은 slotId가 두 번 실리면 카운터가 두 번 깎이고
    //   삭제 개수·남은 개수도 왜곡된다. 이후 로직은 전부 이 집합만 쓴다.
    const uniqueSlotIds = [...new Set(slotIds)];
    const uniqueSlotIdSet = new Set(uniqueSlotIds);

    // [PERM-TO-05] 서브어드민 canManageTo 세부 권한 검증 — callablePublishTO와 대칭
    await authorizeBusiness(callerUid, businessId, {perm: "canManageTo"}); // [POSTING-AUTH-43]

    const now = admin.firestore.FieldValue.serverTimestamp();

    // TO 정보 조회 (알림용)
    const toDoc = await db.collection("tos").doc(toId).get();
    // [MEDIUM-3 수정 2026-07-17] TO 비존재 시 교차검증 우회 차단
    //   미존재 TO는 toData.businessId=undefined → ?? businessId 폴백으로 검증 통과하던 버그
    if (!toDoc.exists) throw new HttpsError("not-found", "해당 TO를 찾을 수 없습니다.");
    const toData = toDoc.data()!;
    const toBusinessName = (toData.businessName as string) ?? "";
    const toBusinessId = toData.businessId as string;
    const toTitle = (toData.title as string) ?? "";

    // [S4-FIX] toId ↔ businessId 교차검증 — 다른 사업장 TO 슬롯 삭제 차단
    if (toBusinessId !== businessId) {
      throw new HttpsError("permission-denied", "해당 TO가 요청한 사업장에 속하지 않습니다.");
    }

    // 슬롯 카운터 직접 읽기
    const slotSnaps = await Promise.all(
      uniqueSlotIds.map((id) =>
        db.collection("tos").doc(toId).collection("slots").doc(id).get()
      )
    );
    let removedRequired = 0;
    let removedConfirmed = 0;
    let removedPending = 0;
    for (const snap of slotSnaps) {
      if (!snap.exists) continue;
      const d = snap.data()!;
      const wds = Array.isArray(d.workDetails) ? (d.workDetails as Record<string, unknown>[]) : [];
      removedRequired += wds.reduce(
        (acc, wd) => acc + (Number(wd?.requiredCount) || 0),
        0
      );
      removedConfirmed += Number(d.confirmedCount) || 0;
      // [SLOT-002] removedPending은 stale pendingCount 대신 실제 쿼리 결과에서 계산 (아래에서 설정)
    }

    // [POSTING-V2-01C.1] 관계 guard — 여기까지는 전부 read이고, 아래부터 write가 시작된다.
    // 이전에는 guard가 아예 없어 확정 근로자까지 REJECTED 처리하고 슬롯 문서를
    // 물리 삭제했다. 슬롯 문서는 workDetails(업무·시간·급여·휴게·세금유형)를 담은
    // 근로조건 원본이고 wage_confirm_dialog / WorkDetailTimeService /
    // loadTOWorkDetails가 조회하므로, 지우면 급여 산정 근거가 사라진다.
    // 선택 슬롯 중 하나라도 관계가 있으면 요청 전체를 차단한다 — 부분 삭제 없음.
    const slotRelation = await assertNoSlotRelations(
      toId, toBusinessId, uniqueSlotIds, slotSnaps
    );
    if (slotRelation.blocked) {
      throw new HttpsError(
        "failed-precondition",
        slotRelationBlockMessage(slotRelation.reason)
      );
    }

    // [판정294 F294-DEL-01] 고른 슬롯의 지원서 전부(상태 무관)를 지원서별 한 거래로 정리한다 — 지금 상태로
    //   거절/실근무 보존/비활성 정리 + 열람권 회수 + 미서명 계약 무효. 예전에는 조회 당시 상태로 ops(열람권 포함 여부)와
    //   계약 무효 대상을 정하고 커밋 때는 '지금도 활성' 만 봤다 — 조회 뒤 PENDING→확정+열람권이면 열람권·계약을 놓친 채 거절했다.
    //   실근무가 있는 확정은 거절하지 않는다(아래 마지막 거래가 활성 지원서를 보고 삭제를 막는다).
    const activeStatuses = new Set(["PENDING", "CONFIRMED", "CONTRACT_PENDING"]);
    const dsQuerySnaps = await Promise.all(
      uniqueSlotIds.map((slotId) =>
        db.collection("applications")
          .where("toId", "==", toId)
          .where("businessId", "==", toBusinessId)
          .where("slotId", "==", slotId)
          .get()
      )
    );
    const dsRefs = new Map<string, FirebaseFirestore.DocumentReference>();
    for (const qs of dsQuerySnaps) for (const doc of qs.docs) dsRefs.set(doc.id, doc.ref);
    // [POSTING-AUTH-44] 단계별 반영 범위 — 앞 단계가 커밋된 뒤 막히면 이 값과 함께 거절한다.
    const deleteSlotsDone: Record<string, number> = {lateApplicationsRejected: 0, contractsVoided: 0};
    const dsOutcomes = await srvPostingCleanupAll(callerUid, [...dsRefs.values()], {
      toId, businessId: toBusinessId, slotIds: uniqueSlotIdSet,
      cancel: {status: "REJECTED", rejectedAt: now, rejectMessage: "공고 슬롯이 삭제되었습니다"},
      revokeReason: "APPLICATION_SLOT_DELETED", voidReason: "SLOT_DELETED", stamp: now, preserveActualWork: true,
      // [판정296 정책 P5 같은 꼴] 거절과 같은 거래의 영속 알림(예전: 커밋 뒤 fire-and-forget · 문구 그대로)
      notify: {event: "slotDeletedCancel", payload: (d, appId, status) => {
        if (typeof d.uid !== "string") return null;
        const workDate = (d.workDate as Timestamp | undefined)?.toDate() ?? new Date();
        const wk = kstWall(workDate.getTime());
        const md = `${wk.month}/${wk.day}`;
        if (CONFIRMED_STATUSES.includes(status)) {
          return {userId: d.uid, type: "workCanceled", title: "공고 취소",
            body: `${toBusinessName}의 "${toTitle}" 공고 날짜가 삭제되어 확정된 근무이(가) 취소되었습니다.\n근무일: ${md}`,
            data: {businessId: toBusinessId, applicationId: appId, action: "toList", reason: "SLOT_DELETED"},
            isRead: false, createdAt: admin.firestore.FieldValue.serverTimestamp()};
        }
        if (status === "PENDING") {
          return {userId: d.uid, type: "applicationRejected", title: "지원 거절",
            body: `${(d.businessName as string) ?? toBusinessName}의 ${(d.selectedWorkType as string) ?? ""} 지원이 거절되었습니다.\n` +
              `사유: 공고 슬롯이 삭제되었습니다\n근무일: ${md}`,
            data: {applicationId: appId, businessId: (d.businessId as string) ?? toBusinessId, action: "applicationDetail"},
            isRead: false, createdAt: admin.firestore.FieldValue.serverTimestamp()};
        }
        return null;
      }},
    }, deleteSlotsDone, {canceled: "lateApplicationsRejected", contracts: "contractsVoided"});
    const dsCanceled = dsOutcomes.filter((o) => o.outcome === "canceled");
    // 공고 대기 감소(마지막 거래)는 이번에 실제로 거절한 PENDING 수로 — 그 사이 취소·확정된 지원을 두 번 빼거나 잘못 빼지 않는다.
    removedPending = dsCanceled.filter((o) => o.priorStatus === "PENDING").length;
    const slotRevokedCount = dsOutcomes.reduce((n, o) => n + o.grantsRevoked, 0);
    if (slotRevokedCount > 0) {
      console.info(`[deleteSlots] ID-CONSENT grant ${slotRevokedCount}개 revoked`);
    }

    // 알림: [판정296 P5 같은 꼴] 거절 거래가 만든 영속 작업이 보낸다(실제로 거절한 지원서에만 · 상태별 문구는 위 notify).

    // [POSTING-V2-03L.1] 슬롯 삭제와 공고 lifecycle 판정을 한 mutation 안에서 끝낸다.
    //
    //   이전에는 클라이언트가 "선택 개수 >= 전체 개수"로 전부 삭제를 추론해
    //   이 호출 뒤에 따로 callableDeleteTO를 불렀다. 그 boolean은 확인
    //   다이얼로그를 사이에 두고 낡을 수 있었고, callableDeleteTO는 남은
    //   슬롯을 보지 않았다 — 그 사이 날짜가 추가돼도 공고가 지워졌다.
    //
    //   그리고 여기서 쓰던 `toData.totalSlots - slotIds.length`도 판정 근거가
    //   될 수 없다. denormalized 카운터라 동시 삭제 두 건이 같은 값을 읽으면
    //   둘 다 "아직 남았다"고 보고 슬롯 0개짜리 공고가 남는다.
    //
    //   그래서 슬롯 **문서**를 트랜잭션 안에서 직접 세고, 그 결과로 판정한다.
    //   toRef도 함께 읽는다 — 날짜 생성(callableCreateFlexSlots)이 toRef의
    //   totalSlots를 쓰므로, 동시에 추가되면 충돌해 재시도된다.
    const toRefForDelete = db.collection("tos").doc(toId);
    const slotsRefForDelete = toRefForDelete.collection("slots");
    const closableStatuses = ["ACTIVE", "FULL", "EXPIRED", "SCHEDULED"];
    let remainingSlotCount = 0;
    let deletedSlotCount = 0;
    let postingDeleted = false;
    let postingClosed = false;

    try {
    await db.runTransaction(async (txDel) => {
      // 재시도마다 처음부터 다시 판정한다
      remainingSlotCount = 0;
      deletedSlotCount = 0;
      postingDeleted = false;
      postingClosed = false;

      // [POSTING-AUTH-44] 삭제 결정은 권한 판정과 같은 커밋이다(재시도마다 다시 읽는다).
      await authorizeBusinessInTx(txDel, callerUid, businessId, {perm: "canManageTo"});
      const freshToSnap = await txDel.get(toRefForDelete);
      if (!freshToSnap.exists) {
        throw new HttpsError("not-found", "해당 TO를 찾을 수 없습니다.");
      }
      const freshToData = freshToSnap.data()!;
      // canonical slot 집합 — 카운터가 아니라 문서다.
      const allSlotSnap = await txDel.get(slotsRefForDelete);
      // [POSTING-RACE-46 · SERVER-MERGE-1] 공고 문서는 위에서 이미 읽었다 — 지원 writer 도 같은 문서·근무일 문서를 쓰므로
      //   두 트랜잭션이 직렬화된다. 정리 조회 이후에 커밋된 활성 지원서가 고른 날짜에 있으면 삭제하지 않는다.
      //   DEV 11-01 배포(c47/deploy/P3race · lib acbf71c3)의 변경을 옮겼다.
      for (const slotId of uniqueSlotIds) {
        const lateInTx = await txDel.get(db.collection("applications")
          .where("toId", "==", toId)
          .where("businessId", "==", toBusinessId)
          .where("slotId", "==", slotId));
        if (lateInTx.docs.some((d) => activeStatuses.has((d.get("status") as string) ?? ""))) {
          throw new HttpsError("failed-precondition", slotRelationBlockMessage("APPLICATION_EXISTS"),
            {code: "RELATION_AFTER_CHECK"});
        }
      }
      remainingSlotCount =
        allSlotSnap.docs.filter((d) => !uniqueSlotIdSet.has(d.id)).length;
      // 이미 지워졌거나 존재하지 않는 slotId가 실려 와도 개수를 부풀리지 않는다.
      deletedSlotCount =
        allSlotSnap.docs.filter((d) => uniqueSlotIdSet.has(d.id)).length;

      // [R7-P4.4D §10] 날짜 목록도 같은 근거로 맞춘다 — 남은 슬롯 문서다.
      //   카운터만 줄이고 `dates`를 두면 지운 날짜가 목록에 남아, 지원자
      //   화면이 없는 날짜를 보고 공고를 계속 띄운다. 남은 문서에서 다시
      //   센다(추가 읽기 없음 — 위 allSlotSnap 재사용).
      const remainingDateKeys = Array.from(new Set(
        allSlotSnap.docs
          .filter((d) => !uniqueSlotIdSet.has(d.id))
          .map((d) => d.get("date") as admin.firestore.Timestamp | undefined)
          .filter((t): t is admin.firestore.Timestamp => !!t)
          .map((t) => srvWorkDateParts(t).date)
      )).sort();

      const toUpdate: Record<string, unknown> = {
        // [POSTING-V2-03L.1] increment가 아니라 방금 센 값으로 맞춘다(§12).
        totalSlots: remainingSlotCount,
        dates: remainingDateKeys,
      };
      if (removedRequired > 0)
        toUpdate.totalRequired = admin.firestore.FieldValue.increment(-removedRequired);
      if (removedConfirmed > 0)
        toUpdate.totalConfirmed = admin.firestore.FieldValue.increment(-removedConfirmed);
      if (removedPending > 0)
        toUpdate.totalPending = admin.firestore.FieldValue.increment(-removedPending);

      const freshStatus = freshToData.status as string | undefined;
      const alreadyDeleted = freshToData.isDeleted === true;
      if (remainingSlotCount === 0 && !alreadyDeleted) {
        if (freshStatus === "DRAFT") {
          // [POSTING-V2-03L.1] 마지막 날짜를 지우는 요청은 사실상
          //   "마지막 일정 삭제 + 미공개 공고 삭제" **하나의 action**이다.
          //   그래서 공고 관계 guard가 막으면 날짜 삭제도 함께 되돌린다.
          //   부분 성공을 허용하면 날짜가 0개인데 공고는 남는 상태 —
          //   아무도 의도하지 않은 빈 공고 — 가 만들어진다.
          //
          //   선택 슬롯 관계는 위에서 이미 막았지만, slotId 없는 지원서나
          //   이미 지운 과거 날짜의 계약은 그 검사에 걸리지 않는다.
          //   이 throw는 아래 txDel.delete/update보다 앞이므로
          //   트랜잭션에 쌓인 write가 하나도 커밋되지 않는다.
          const postingRelation =
            await assertNoPostingRelations(toId, toBusinessId);
          if (postingRelation.blocked) {
            throw new HttpsError(
              "failed-precondition",
              postingRelationBlockMessage(postingRelation.reason)
            );
          }
          // callableDeleteTO와 같은 소프트 삭제 — 기록은 보존한다.
          toUpdate.isDeleted = true;
          toUpdate.deletedAt = now;
          toUpdate.isPublished = false;
          toUpdate.postingCapacityScopeKey =
            admin.firestore.FieldValue.delete();
          postingDeleted = true;
        } else if (closableStatuses.includes(freshStatus ?? "")) {
          // 공개된 공고는 이번에도 삭제하지 않는다 — 기존 CLOSED 전이 유지.
          toUpdate.status = "CLOSED";
          toUpdate.closedAt = now;
          toUpdate.closedReason = "ALL_SLOTS_DELETED";
          toUpdate.statusUpdatedAt = now;
          postingClosed = true;
        }
      }

      for (const slotId of uniqueSlotIds) {
        txDel.delete(slotsRefForDelete.doc(slotId));
      }
      txDel.update(toRefForDelete, toUpdate);
    });
    } catch (e) {
      srvRethrowPartialDenied(e, deleteSlotsDone);
    }

    // [POSTING-V2-03L.1] DRAFT에서 `remainingSlotCount === 0 &&
    //   postingDeleted === false`는 성공 결과가 될 수 없다 — 그 조합은
    //   위에서 throw로 걸러진다.
    return {
      success: true,
      deletedSlotCount,
      remainingSlotCount,
      postingDeleted,
      postingClosed,
    };
  }
);


// ── [POSTING-AUTH-44] 권한 판정과 같은 커밋으로 쓰는 batch 대체 ─────────────────────────
// db.batch() 와 같은 모양(update/set/commit). commit 은 트랜잭션 하나에서 authorizeBusinessInTx(canManageTo) 를
//   먼저 판정하고 쌓인 쓰기를 적용한다 — 권한 회수가 먼저 커밋되면 이 묶음은 쓰지 않는다.
//   트랜잭션이 재시도되면 권한도 다시 읽는다(옛 허용값을 재사용하지 않음). 크기 한도는 batch 와 같다(500 쓰기).
class SrvAuthorityBatch {
  private readonly ops: Array<(tx: admin.firestore.Transaction) => void> = [];
  constructor(private readonly callerUid: string, private readonly businessId: string) {}
  update(ref: FirebaseFirestore.DocumentReference, data: Record<string, unknown>): this {
    this.ops.push((tx) => tx.update(ref, data as FirebaseFirestore.UpdateData<FirebaseFirestore.DocumentData>));
    return this;
  }
  set(ref: FirebaseFirestore.DocumentReference, data: FirebaseFirestore.DocumentData): this {
    this.ops.push((tx) => tx.set(ref, data));
    return this;
  }
  async commit(): Promise<void> {
    if (this.ops.length === 0) return;
    await db.runTransaction(async (tx) => {
      await authorizeBusinessInTx(tx, this.callerUid, this.businessId, {perm: "canManageTo"});
      for (const op of this.ops) op(tx);
    });
  }
}
type SrvAppWriteGroup = {
  appRef: FirebaseFirestore.DocumentReference;
  ops: Array<[FirebaseFirestore.DocumentReference, Record<string, unknown>]>;
};
async function srvCommitAppGroups(
  callerUid: string,
  businessId: string,
  groups: SrvAppWriteGroup[],
  opts: {
    freshCheck?: (fresh: FirebaseFirestore.DocumentSnapshot) => boolean;
    extra?: (applied: FirebaseFirestore.DocumentSnapshot[]) => Array<[FirebaseFirestore.DocumentReference, Record<string, unknown>]>;
    extraBudget?: number;
    onCommitted?: (appliedIds: string[]) => void;
    // [판정295 F295-CLOSE-01] 같은 거래에서 부모(슬롯·진행 표식)를 다시 읽고 ok 가 거짓이면 그 커밋은 쓰지 않고 멈춘다(fenced).
    fence?: {refs: FirebaseFirestore.DocumentReference[]; ok: (snaps: FirebaseFirestore.DocumentSnapshot[]) => boolean};
    // [판정295] 매시 재개(호출자 없음) — 권한 판정 대신 같은 커밋에 기록된 닫기 사건(진행 표식)을 fence 로 확인한다.
    system?: boolean;
  } = {},
): Promise<{applied: FirebaseFirestore.DocumentSnapshot[]; commits: number; fenced: boolean}> {
  const budget = SRV_APP_GROUP_MAX_WRITES - (opts.extraBudget ?? 0);
  for (const g of groups) {
    if (g.ops.length > budget) {
      throw new HttpsError("failed-precondition",
        "한 지원서에 정리할 기록이 너무 많아 처리할 수 없습니다. 관리자에게 문의해 주세요.",
        {code: "WRITE_GROUP_TOO_LARGE", applicationId: g.appRef.id, writes: g.ops.length, budget});
    }
  }
  const chunks: SrvAppWriteGroup[][] = [];
  let cur: SrvAppWriteGroup[] = []; let n = 0;
  for (const g of groups) {
    if (cur.length > 0 && n + g.ops.length > budget) { chunks.push(cur); cur = []; n = 0; }
    cur.push(g); n += g.ops.length;
  }
  if (cur.length > 0) chunks.push(cur);
  const appliedAll: FirebaseFirestore.DocumentSnapshot[] = [];
  let commits = 0;
  let fenced = false;
  for (const chunk of chunks) {
    let applied: FirebaseFirestore.DocumentSnapshot[] = [];
    let chunkFenced = false;
    await db.runTransaction(async (tx) => {
      applied = [];
      chunkFenced = false;
      if (!opts.system) await authorizeBusinessInTx(tx, callerUid, businessId, {perm: "canManageTo"});
      if (opts.fence) {
        const fs = opts.fence.refs.length > 0 ? await tx.getAll(...opts.fence.refs) : [];
        if (!opts.fence.ok(fs)) { chunkFenced = true; return; }
      }
      let pass: SrvAppWriteGroup[] = chunk;
      if (opts.freshCheck) {
        const fresh = await tx.getAll(...chunk.map((g) => g.appRef));
        pass = [];
        chunk.forEach((g, i) => { if (opts.freshCheck!(fresh[i])) { pass.push(g); applied.push(fresh[i]); } });
      } else {
        applied = chunk.map((g) => ({id: g.appRef.id, ref: g.appRef} as unknown as FirebaseFirestore.DocumentSnapshot));
      }
      const extraOps = opts.extra && applied.length > 0 ? opts.extra(applied) : [];
      if (extraOps.length > (opts.extraBudget ?? 0)) throw new Error("srvCommitAppGroups: extra 예산 초과");
      for (const g of pass) for (const [ref, data] of g.ops) tx.update(ref, data as FirebaseFirestore.UpdateData<FirebaseFirestore.DocumentData>);
      for (const [ref, data] of extraOps) tx.update(ref, data as FirebaseFirestore.UpdateData<FirebaseFirestore.DocumentData>);
    });
    if (chunkFenced) { fenced = true; break; }
    commits++;
    appliedAll.push(...applied);
    opts.onCommitted?.(applied.map((d) => d.id));
  }
  return {applied: appliedAll, commits, fenced};
}

// ── [판정295 F295-CLOSE-01] 날짜 닫기(CloseSlots)의 대기 정리 — 영속 진행 표식 + 같은 fresh helper 로 재개 ─────────────
//   닫기 커밋과 **같은 커밋**에 서버 전용 진행 표식 `slot_close_cleanup/{toId}__{slotId}`(클라 rules 규칙 없음 = 거부)를 남긴다.
//   표식 = 이 닫기 사건(token · closedAt · closedBy · 사업장). 슬롯에도 같은 token 을 남긴다.
//   정리는 callable(닫기 직후 · cleanupOnly 재진입)과 masterScheduler 매시 단계가 이 helper 하나로 한다:
//     · 각 거래가 슬롯·표식을 다시 읽어 **같은 닫기 사건**(슬롯 closed + 수동 + token·closedAt 일치 + 표식 token 일치)일 때만 쓴다 —
//       재오픈·삭제·다시 닫기 뒤에는 옛 표식이 새 지원을 거절하지 않는다(fence 실패 = 사건 끝 · 표식 삭제).
//     · 대기는 500씩 전부 읽고(조회 실패도 미완료로 잡는다) 지금도 이 슬롯 PENDING 인 것만 거절 · 실제 적용분만 대기 감소·알림.
//     · 모든 슬롯 정리 + 공고 상태 재계산이 끝난 뒤에만 표식을 지운다(실패면 남겨 다음 재개).
//   모든 closed PENDING 을 일괄 자동거절하지 않는다 — 이 CloseSlots 가 정리를 약속한 사건만(표식) · 표식 없는 기존 잔여는
//   관리자가 cleanupOnly 로 그 날짜를 명시할 때만(legacy).
const SRV_CLOSE_CLEANUP_COL = "slot_close_cleanup";
const SRV_CLOSE_CLEANUP_PAGE = 500;
function srvCloseCleanupNewToken(): string {
  return `${Date.now()}_${Math.random().toString(36).slice(2, 10)}`;
}
function srvCloseCleanupRef(toId: string, slotId: string): FirebaseFirestore.DocumentReference {
  return db.collection(SRV_CLOSE_CLEANUP_COL).doc(`${toId}__${slotId}`);
}
function srvTsEq(a: unknown, b: unknown): boolean {
  const ms = (x: unknown) => (x && typeof (x as {toMillis?: unknown}).toMillis === "function") ?
    (x as {toMillis: () => number}).toMillis() : null;
  const ma = ms(a); const mb = ms(b);
  return ma != null && mb != null && ma === mb;
}
type SrvCloseSlotOutcome = {slotId: string; state: "done" | "obsolete" | "failed"; applied: number; error?: string};

/**
 * [판정296 C296-CLOSE-R2] 슬롯의 closedAt 이 표식이 기록한 닫기 사건과 같은가.
 *   표식 closedAtMissing=true(closedAt 없이 닫힌 옛 슬롯을 cleanupOnly 가 사건으로 등록) 이면 슬롯에도 closedAt 이 없어야 같다.
 */
function srvCloseMarkerClosedAtMatches(slotClosedAt: unknown, marker: FirebaseFirestore.DocumentSnapshot): boolean {
  if (marker.get("closedAtMissing") === true) {
    return !(slotClosedAt && typeof (slotClosedAt as {toMillis?: unknown}).toMillis === "function");
  }
  return srvTsEq(slotClosedAt, marker.get("closedAt"));
}

/**
 * 한 슬롯의 대기 정리 — 항상 표식(token)이 있는 닫기 사건 하나만 정리한다.
 *   [판정296 C296-CLOSE-R2] 예전 token=null(legacy · 표식 없음) 경로는 현재 '수동 closed' 만 fence 해 그 사이 재오픈→새 닫기의
 *   새 사건 대기를 옛 요청이 거절할 수 있었고, 실패해도 표식이 없어 재개되지 않았다. 이제 cleanupOnly 가 먼저 표식을 등록한다
 *   (srvCloseAdoptLegacyMarkers) — 모든 정리는 token·closedAt 으로 사건에 묶인다.
 * actorUid=null 이면 매시 재개(system) — 권한 판정 대신 표식(같은 커밋의 닫기 사건)으로 fence.
 */
async function srvCloseSlotCleanupOne(
  actorUid: string | null, businessId: string, toId: string, slotId: string, token: string,
  notify: (f: FirebaseFirestore.DocumentSnapshot) => void
): Promise<SrvCloseSlotOutcome> {
  const slotRef = db.collection("tos").doc(toId).collection("slots").doc(slotId);
  const mRef = srvCloseCleanupRef(toId, slotId);
  let applied = 0;
  try {
    if (!token) return {slotId, state: "obsolete", applied};
    const m0 = await mRef.get();
    if (!m0.exists || m0.get("token") !== token) return {slotId, state: "obsolete", applied};
    const fenceOk = (snaps: FirebaseFirestore.DocumentSnapshot[]) => {
      const sl = snaps[0];
      if (!sl || !sl.exists || sl.get("status") !== "closed" || sl.get("isManualClosed") !== true) return false;
      const mk = snaps[1];
      return !!mk && mk.exists && mk.get("token") === token && sl.get("closeCleanupToken") === token &&
        srvCloseMarkerClosedAtMatches(sl.get("closedAt"), mk);
    };
    let last: FirebaseFirestore.QueryDocumentSnapshot | undefined;
    for (;;) {
      let q: FirebaseFirestore.Query = db.collection("applications")
        .where("toId", "==", toId)
        .where("businessId", "==", businessId)
        .where("slotId", "==", slotId)
        .where("status", "==", "PENDING")
        .limit(SRV_CLOSE_CLEANUP_PAGE);
      if (last) q = q.startAfter(last);
      const pg = await q.get();
      if (pg.docs.length > 0) {
        const res = await srvCommitAppGroups(actorUid ?? "", businessId,
          pg.docs.map((doc) => ({appRef: doc.ref, ops: [[doc.ref, {
            status: "REJECTED",
            rejectedAt: admin.firestore.FieldValue.serverTimestamp(),
            rejectMessage: "공고 슬롯이 마감되었습니다",
          }]]})),
          {
            system: actorUid == null,
            fence: {refs: [slotRef, mRef], ok: fenceOk},
            freshCheck: (f) => f.exists && f.get("status") === "PENDING" &&
              f.get("slotId") === slotId && f.get("toId") === toId && f.get("businessId") === businessId,
            extraBudget: 2,
            extra: (ap) => {
              const slotUpdate: Record<string, unknown> = {
                pendingCount: admin.firestore.FieldValue.increment(-ap.length),
              };
              const byWd = new Map<string, number>();
              for (const f of ap) {
                const w = f.get("wdId") as string | undefined;
                if (w) byWd.set(w, (byWd.get(w) ?? 0) + 1);
              }
              for (const [w, n] of byWd) {
                slotUpdate[`workDetailCounts.${w}.pendingCount`] = admin.firestore.FieldValue.increment(-n);
              }
              return [
                [slotRef, slotUpdate],
                [db.collection("tos").doc(toId), {totalPending: admin.firestore.FieldValue.increment(-ap.length)}],
              ];
            },
          });
        applied += res.applied.length;
        for (const f of res.applied) notify(f);
        if (res.fenced) return {slotId, state: "obsolete", applied};
      }
      if (pg.docs.length < SRV_CLOSE_CLEANUP_PAGE) break;
      last = pg.docs[pg.docs.length - 1];
    }
    return {slotId, state: "done", applied};
  } catch (e) {
    // [POSTING-AUTH-44] 권한 거절은 호출자가 반영 범위와 함께 다시 던진다(의미 보존).
    if (e instanceof HttpsError && e.code === "permission-denied") throw e;
    console.error(`[closeCleanup] ${toId}/${slotId} 정리 실패:`, e);
    return {slotId, state: "failed", applied, error: String((e as Error)?.message ?? e).slice(0, 300)};
  }
}

/**
 * 공고 상태 재계산(열린 슬롯 0 이면 CLOSED) — CloseSlots 기존 식 그대로 · actorUid=null 이면 system.
 * [판정296 C296-CLOSE-R1] 공고와 **모든 슬롯을 같은 거래**에서 읽고 그 거래에서 CLOSED 를 쓴다(예전: 거래 밖 조회 뒤 batch/직접 update —
 *   조회와 쓰기 사이에 재오픈(ReopenSlots 는 같은 공고·슬롯 문서를 거래로 쓴다)·새 모집이 커밋되면 옛 스냅샷으로 다시 CLOSED 를 덮었다).
 *   이제 재오픈이 먼저 커밋되면 이 거래가 그 열린 슬롯을 보고 쓰지 않고, 이 거래가 먼저면 재오픈이 CLOSED 를 보고 공고를 다시 연다.
 *   권한(actorUid 있음)도 같은 거래에서 판정한다. 공고가 없거나 사업장이 다르면 쓰지 않는다.
 */
async function srvCloseSlotsRecomputeTo(actorUid: string | null, businessId: string, toId: string): Promise<void> {
  const toRef = db.collection("tos").doc(toId);
  await db.runTransaction(async (tx) => {
    if (actorUid) await authorizeBusinessInTx(tx, actorUid, businessId, {perm: "canManageTo"}); // [POSTING-AUTH-44]
    const toSnap2 = await tx.get(toRef);
    const allSlotsSnap = await tx.get(toRef.collection("slots"));
    if (!toSnap2.exists || toSnap2.get("businessId") !== businessId) return;
    const hasOpenSlot = allSlotsSnap.docs.some((d) => {
      const sd = d.data();
      return !sd.isManualClosed && (sd.status === "open" || sd.status === "full");
    });
    const currentTOStatus = toSnap2.data()?.status as string | undefined;
    if (!hasOpenSlot && ["ACTIVE", "FULL", "SCHEDULED"].includes(currentTOStatus ?? "")) {
      tx.update(toRef, {status: "CLOSED", closedAt: admin.firestore.FieldValue.serverTimestamp()});
    }
  });
}

/**
 * [판정296 C296-CLOSE-R2] cleanupOnly — 지금 수동 closed 인 날짜마다 정리할 닫기 사건(token)을 **권한과 같은 거래**에서 정한다.
 *   · 이미 같은 사건 표식(표식 token == 슬롯 token · closedAt 일치)이 있으면 그 token 을 쓴다.
 *   · 없으면(표식 없는 기존 잔여 · 어긋난 표식) 새 token 으로 사건 표식을 등록하고 슬롯에 token 만 남긴다 —
 *     closedAt/closedBy 는 슬롯의 기존 값을 그대로 옮긴다(덮기 0). closedAt 없는 옛 슬롯은 closedAtMissing=true 로 묶는다.
 *   · 닫히지 않은(수동 closed 아님·없음) 날짜는 notClosed.
 *   거래가 재시도되면 처음부터 다시 정한다(옛 판정 재사용 0). 쓰기 ≤ 날짜 100 × 2.
 */
async function srvCloseAdoptCleanupMarkers(
  callerUid: string, businessId: string, toId: string, slotIds: string[],
): Promise<{tokens: Map<string, string>; notClosed: string[]}> {
  const slotsCol = db.collection("tos").doc(toId).collection("slots");
  return db.runTransaction(async (tx) => {
    const tokens = new Map<string, string>();
    const notClosed: string[] = [];
    await authorizeBusinessInTx(tx, callerUid, businessId, {perm: "canManageTo"});
    const slotSnaps = await tx.getAll(...slotIds.map((id) => slotsCol.doc(id)));
    const mSnaps = await tx.getAll(...slotIds.map((id) => srvCloseCleanupRef(toId, id)));
    const now = admin.firestore.FieldValue.serverTimestamp();
    slotIds.forEach((id, k) => {
      const sl = slotSnaps[k];
      const m = mSnaps[k];
      if (!sl.exists || sl.get("status") !== "closed" || sl.get("isManualClosed") !== true) {
        notClosed.push(id);
        return;
      }
      const cur = m.exists ? m.get("token") : undefined;
      if (typeof cur === "string" && cur.length > 0 && sl.get("closeCleanupToken") === cur &&
          srvCloseMarkerClosedAtMatches(sl.get("closedAt"), m)) {
        tokens.set(id, cur);
        return;
      }
      const token = srvCloseCleanupNewToken();
      const closedAt = sl.get("closedAt");
      const hasTs = !!closedAt && typeof (closedAt as {toMillis?: unknown}).toMillis === "function";
      tx.update(slotsCol.doc(id), {closeCleanupToken: token});
      tx.set(srvCloseCleanupRef(toId, id), {
        toId, slotId: id, businessId, token,
        closedAt: hasTs ? closedAt : null, closedAtMissing: !hasTs, closedBy: sl.get("closedBy") ?? null,
        origin: "cleanupOnly", registeredBy: callerUid,
        createdAt: now, nextAttemptAt: now, attempts: 0, lastError: null,
      });
      tokens.set(id, token);
    });
    return {tokens, notClosed};
  });
}

/** 정리·공고 상태가 끝난 슬롯의 표식을 지운다 — 같은 token 일 때만(그 사이 새 닫기면 그 표식은 남긴다). */
async function srvCloseCleanupClear(toId: string, slotId: string, token: string): Promise<void> {
  const mRef = srvCloseCleanupRef(toId, slotId);
  const slotRef = db.collection("tos").doc(toId).collection("slots").doc(slotId);
  await db.runTransaction(async (tx) => {
    const [m, sl] = await tx.getAll(mRef, slotRef);
    if (m.exists && m.get("token") === token) tx.delete(mRef);
    if (sl.exists && sl.get("closeCleanupToken") === token) {
      tx.update(slotRef, {closeCleanupToken: admin.firestore.FieldValue.delete()});
    }
  });
}

/**
 * [판정296 C296-CLOSE-R2/R3] 실패한 사건 표식에 시도 수·마지막 오류·다음 차례를 남긴다 — **같은 token 일 때만**(그 사이 새 닫기의
 *   표식을 건드리지 않는다). nextAttemptAt 을 지금으로 밀어 매시 순회의 맨 뒤로 보낸다(앞 100개가 계속 실패해도 뒤 표식이 차례를 얻는다).
 *   돌려주는 값 = 이 사건 표식이 남아 있는가(남아 있어야 재개를 약속할 수 있다).
 */
async function srvCloseCleanupMarkFailed(toId: string, slotId: string, token: string, lastError: string): Promise<boolean> {
  const mRef = srvCloseCleanupRef(toId, slotId);
  return db.runTransaction(async (tx) => {
    const m = await tx.get(mRef);
    if (!m.exists || m.get("token") !== token) return false;
    tx.update(mRef, {
      attempts: admin.firestore.FieldValue.increment(1),
      lastError,
      lastAttemptAt: admin.firestore.FieldValue.serverTimestamp(),
      nextAttemptAt: admin.firestore.FieldValue.serverTimestamp(),
    });
    return true;
  });
}

/**
 * 닫기 정리 흐름(callable·매시 공용): 슬롯별 정리 → 공고 상태 → 끝난 슬롯 표식 삭제.
 *   tokens: slotId → token(모든 정리는 표식이 있는 사건 · 판정296). 실패한 슬롯·공고 상태 실패는 표식을 남기고(시도 수·마지막 오류 기록)
 *   돌려준다. markersLeft = 흐름이 끝난 뒤에도 남아 있는(재개될) 사건 표식의 슬롯 — 호출자는 이것으로만 resumable 을 말한다.
 */
async function srvCloseSlotsCleanupFlow(
  actorUid: string | null, businessId: string, toId: string, tokens: Map<string, string>,
  done: {applicationsRejected: number}
): Promise<{outcomes: SrvCloseSlotOutcome[]; toStatusFailed: boolean; markersLeft: Set<string>}> {
  const outcomes: SrvCloseSlotOutcome[] = [];
  const notify = (f: FirebaseFirestore.DocumentSnapshot) => {
    done.applicationsRejected++;
    const d = f.data() ?? {};
    const applicantUid = d.uid as string | undefined;
    if (!applicantUid) return;
    const workDate = (d.workDate as Timestamp | undefined)?.toDate() ?? new Date();
    const workDateKST = kstWall(workDate.getTime());
    srvPersistNotification(applicantUid, {
      userId: applicantUid,
      type: "applicationRejected",
      title: "지원 거절",
      body:
        `${(d.businessName as string) ?? ""}의 ` +
        `${(d.selectedWorkType as string) ?? ""} 지원이 거절되었습니다.\n` +
        `사유: 공고 슬롯이 마감되었습니다\n근무일: ${workDateKST.month}/${workDateKST.day}`,
      data: {applicationId: f.id, businessId: (d.businessId as string) ?? businessId, action: "applicationDetail"},
      isRead: false,
      createdAt: admin.firestore.FieldValue.serverTimestamp(),
    }).catch(() => {});
  };
  for (const [slotId, token] of tokens) {
    outcomes.push(await srvCloseSlotCleanupOne(actorUid, businessId, toId, slotId, token, notify));
  }
  let toStatusFailed = false;
  try {
    await srvCloseSlotsRecomputeTo(actorUid, businessId, toId);
  } catch (e) {
    if (e instanceof HttpsError && e.code === "permission-denied") throw e;
    console.error(`[closeCleanup] 공고 상태 갱신 실패 (${toId}):`, e);
    toStatusFailed = true;
  }
  const markersLeft = new Set<string>();
  for (const o of outcomes) {
    const token = tokens.get(o.slotId);
    if (!token) continue;
    try {
      if (o.state === "obsolete" || (o.state === "done" && !toStatusFailed)) {
        await srvCloseCleanupClear(toId, o.slotId, token);
      } else if (await srvCloseCleanupMarkFailed(toId, o.slotId, token,
        o.state === "failed" ? (o.error ?? "ERROR") : "TO_STATUS_FAILED")) {
        markersLeft.add(o.slotId);
      }
    } catch (e) {
      // 지우기·기록 거래가 실패했으면 표식은 그대로 남아 있다(쓰기 0) — 다음 재개가 다시 본다.
      markersLeft.add(o.slotId);
      console.error(`[closeCleanup] 표식 정리 실패 (${toId}/${o.slotId}) — 다음 재개가 다시 본다:`, e);
    }
  }
  return {outcomes, toStatusFailed, markersLeft};
}

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  SRV_CLOSE_CLEANUP_COL,
  srvCloseCleanupClear,
  srvCloseSlotsCleanupFlow,
};
