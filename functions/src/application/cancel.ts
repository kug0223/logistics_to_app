// application/cancel.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {HttpsError} from "firebase-functions/v2/https";
import * as admin from "firebase-admin";
import {srvResolveApplicantName} from "./shared";
import {srvIsLongTermApplication, srvLongTermEligibleOnDay} from "../common/application";
import {
  ACTUAL_WORK_BLOCK_MESSAGE,
  srvActualWorkAttendanceRefs,
  srvAssertNoActualWorkInTx,
  srvCommittedStartTime,
  srvHasActualWorkStarted,
} from "../common/attendance";
import {onCall} from "../common/callable";
import {db} from "../common/firebase";
import {
  srvAlreadyNoShowPenalizedForDay,
  srvLedgerKey,
  srvLedgerUserUpdates,
  srvNsLedgerForWrite,
  srvNsRecordLedgerPending,
} from "../common/noshow";
import type {NsLedgerEntry} from "../common/noshow";
import {srvPersistNotificationWithId} from "../common/notify";
import {CONFIRMED_STATUSES} from "../common/statuses";
import {srvCleanupInactiveApplicationData} from "../profile/account_cleanup";
import {isSuperAdmin, requireAuth, authorizeBusiness} from "../common/guard";
import {kstDayStartMs, kstWall, srvKstDateNum, srvKstMonthDay, srvKstWeekdayKo, srvNoShowDayKey} from "../common/kst";
// 장기 취소가 '어느 근무일'을 취소하는가. 후보:
//   오늘 — 근무일이고 지금 ≥ 그날 시작 5분 전
//   어제 — 자정을 넘는 근무(endTime < startTime)가 근무일이고 아직 끝나지 않았다(지금 < 오늘 endTime)
//   후보가 정확히 하나일 때만 그 날짜. 시작 시각 미확정·종료 시각 미확정(어제 후보)·후보 둘 이상이면 부과하지 않는다.
async function srvLongTermCancelPenaltyDay(
  applicationId: string, appData: FirebaseFirestore.DocumentData, nowMs: number
): Promise<{resolved: boolean; dayKey: string | null; reason: string}> {
  let startTime: string;
  try {
    startTime = await srvCommittedStartTime(applicationId, appData);
  } catch (_e) {
    return {resolved: false, dayKey: null, reason: "START_TIME_UNKNOWN"};
  }
  const HHMM = /^([01]\d|2[0-3]):[0-5]\d$/;
  const startMin = Number(startTime.slice(0, 2)) * 60 + Number(startTime.slice(3, 5));
  const endRaw = appData["endTime"];
  const endMin = typeof endRaw === "string" && HHMM.test(endRaw) ?
    Number(endRaw.slice(0, 2)) * 60 + Number(endRaw.slice(3, 5)) : null;
  const DAY = 24 * 60 * 60 * 1000;
  const todayStart = kstDayStartMs(nowMs);
  const cands: string[] = [];
  const today = new Date(todayStart);
  if (srvLongTermEligibleOnDay(appData, srvKstDateNum(today), srvKstWeekdayKo(today)).eligible &&
      nowMs >= todayStart + startMin * 60000 - 5 * 60000) {
    cands.push(String(srvKstDateNum(today)));
  }
  if (endMin != null && endMin < startMin) {
    const yStart = todayStart - DAY; const y = new Date(yStart);
    if (srvLongTermEligibleOnDay(appData, srvKstDateNum(y), srvKstWeekdayKo(y)).eligible &&
        nowMs >= yStart + startMin * 60000 - 5 * 60000 && nowMs < todayStart + endMin * 60000) {
      cands.push(String(srvKstDateNum(y)));
    }
  }
  if (cands.length === 1) return {resolved: true, dayKey: cands[0], reason: "WORKDAY"};
  if (cands.length === 0) return {resolved: true, dayKey: null, reason: "NO_WORKDAY_IN_WINDOW"};
  return {resolved: false, dayKey: null, reason: "AMBIGUOUS"};
}

/**
 * [R8-P3B.1] 확정 취소 알림 — 누가 취소했느냐에 따라 받는 사람이 다르다.
 *
 *   예전에는 CF 가 값을 돌려주면 **클라이언트가** 알림 callable 을 한 번 더
 *   불렀다. 관리자 취소면 1회, 근로자 자기 취소면 사업장·근로자 문서를 읽고
 *   관리자 수만큼 불렀다. 왕복 하나가 DEV 실측 600ms대다 — 취소를 누른
 *   사람이 그만큼 더 기다렸고, 응답 직후 앱이 죽으면 알림은 사라졌다.
 *
 *   수신자 범위는 그대로다. 관리자 취소 → 근로자 본인. 근로자 취소 →
 *   businesses.adminIds(비었으면 ownerId). 서브어드민 팬아웃은 원래 없다 —
 *   confirmationCanceled 는 근무자용 문구가 섞일 수 있어 팬아웃 제외 대상이다.
 *
 *   문서 id 를 지원서·수신자로 고정해 재시도에도 두 번 쌓이지 않는다.
 *   FCM 은 onNotificationCreated 트리거가 보낸다 — 여기서는 문서만 쓴다.
 *
 * @param {object} a 취소된 지원서의 사실들
 * @return {Promise<void>} 실패해도 취소 자체에는 영향이 없다
 */
async function srvNotifyConfirmationCanceled(a: {
  applicationId: string;
  businessId: string;
  businessName: string;
  workerUid: string;
  workType: string;
  workDateMs: number | null;
  toId: string;
  workDetailId: string;
  isAdminCancel: boolean;
  cancelReason?: string | null;
}): Promise<void> {
  const when = a.workDateMs ? srvKstMonthDay(a.workDateMs) : "";
  const dateLine = when ? `\n근무일: ${when}` : "";

  if (a.isAdminCancel) {
    // 관리자가 취소했다 → 근로자 본인에게
    const reasonLine = a.cancelReason ? `\n사유: ${a.cancelReason}` : "";
    try {
      const canceledId =
        `confirmation_canceled_${a.applicationId}_${a.workerUid}`;
      await srvPersistNotificationWithId(a.workerUid, canceledId, {
        userId: a.workerUid,
        type: "confirmationCanceled",
        title: "확정 근무 취소",
        body: `${a.businessName}의 ${a.workType} 근무 확정이 취소됐어요.` +
          `${reasonLine}${dateLine}`,
        data: {
          applicationId: a.applicationId,
          businessId: a.businessId,
          action: "applicationDetail",
        },
        category: "personal",
        isRead: false,
        createdAt: admin.firestore.Timestamp.now(),
      });
    } catch (e) {
      if ((e as {code?: number})?.code === 6) return; // 재시도 — 이미 보냈다
      console.error(
        `⚠️ [confirmationCanceled] 알림 저장 실패 uid=${a.workerUid} ` +
        `application=${a.applicationId}:`, e);
    }
    return;
  }

  // 근로자가 스스로 취소했다 → 그 사업장 관리자들에게
  if (!a.businessId) {
    console.error(
      "⚠️ [confirmationCanceled] businessId 없음 — application=" +
      a.applicationId);
    return;
  }
  const [bizSnap, workerSnap] = await Promise.all([
    db.collection("businesses").doc(a.businessId).get(),
    db.collection("users").doc(a.workerUid).get(),
  ]);
  const bizData = bizSnap.data();
  let adminIds: string[] = (bizData?.adminIds as string[] | undefined) ?? [];
  if (adminIds.length === 0) {
    const owner = bizData?.ownerId as string | undefined;
    if (owner) adminIds = [owner];
  }
  if (adminIds.length === 0) {
    console.error(
      `⚠️ [confirmationCanceled] 수신자 없음 — businessId=${a.businessId}`);
    return;
  }
  const workerName = (workerSnap.data()?.name as string | undefined) ?? "근무자";
  const payload = {
    type: "confirmationCanceled",
    title: "확정 근무 취소",
    body: `${workerName}님이 ${a.workType} 확정 근무를 취소했어요.${dateLine}`,
    data: {
      applicationId: a.applicationId,
      businessId: a.businessId,
      toId: a.toId,
      workDetailId: a.workDetailId,
      workType: a.workType,
      workDate: a.workDateMs ? new Date(a.workDateMs).toISOString() : "",
      action: "applicantDetail",
    },
    category: "admin",
    isRead: false,
    createdAt: admin.firestore.Timestamp.now(),
  };
  const results = await Promise.allSettled(adminIds.map((adminUid) =>
    srvPersistNotificationWithId(adminUid, `confirmation_canceled_by_worker_${a.applicationId}_${adminUid}`, {...payload, userId: adminUid})));
  results.forEach((r, i) => {
    if (r.status !== "rejected") return;
    if ((r.reason as {code?: number})?.code === 6) return;
    console.error(
      `⚠️ [confirmationCanceled] 관리자 알림 실패 uid=${adminIds[i]} ` +
      `application=${a.applicationId}:`, r.reason);
  });
}

export const callableCancelConfirmedApplication = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {applicationId, cancelReason} = request.data as {
      applicationId: string;
      cancelReason?: string;
      applyNoShowPenalty?: boolean; // [SERVER-AUTH] 클라이언트 호환성용 — 서버 결정에 사용하지 않음
    };
    if (!applicationId) throw new HttpsError("invalid-argument", "applicationId 필수");
    // [CANCEL-REASON-LEN-FIX] cancelReason 길이 제한 — Firestore 문서 오염 방지
    if (cancelReason !== undefined && cancelReason.length > 500) {
      throw new HttpsError("invalid-argument", "취소 사유는 500자 이하여야 합니다.");
    }

    // 1. 지원서 + 호출자 정보 병렬 조회 (서로 독립)
    const appRef = db.collection("applications").doc(applicationId);
    const [appSnap, callerSnap] = await Promise.all([
      appRef.get(),
      db.collection("users").doc(callerUid).get(),
    ]);
    if (!appSnap.exists) throw new HttpsError("not-found", "지원서를 찾을 수 없습니다.");
    const appData = appSnap.data()!;

    // 2. 확정 상태 검증
    const currentStatus = appData.status as string;
    if (!CONFIRMED_STATUSES.includes(currentStatus)) {
      throw new HttpsError("failed-precondition", "확정된 지원만 취소할 수 있습니다.");
    }

    // 3. 호출자 권한 검증 — 지원자 본인 또는 사업장 관리자/서브관리자/SUPER_ADMIN
    const workerUid = appData.uid as string;
    const appBusinessId = appData.businessId as string | undefined;
    const isOwner = workerUid === callerUid;
    // 본인 가지는 관리자 인가로 바꾸지 않는다. 관리자 가지 = [J02 · SUBADMIN-PERM-02] 지원서 사업장과의 관계
    //   (소유자·adminIds·슈퍼관리자) 또는 하위 관리자(두 배정 필드 + 현재 멤버 행 + canManageTo) · 계정 상태.
    if (!isOwner) {
      if (!appBusinessId) {
        if (!isSuperAdmin(callerSnap.data())) {
          throw new HttpsError("permission-denied", "해당 지원서에 대한 취소 권한이 없습니다.");
        }
      } else {
        await authorizeBusiness(callerUid, appBusinessId, {perm: "canManageTo"});
      }
    }

    // 4~6-B. [SIM-RECONFIRM-DECLINE-ALIGN] 판정·트랜잭션·후속 정리는 공용 core 한 벌이다
    //   (리컨펌 '출근 불가'도 같은 core 를 쓴다).
    const isAdminCancel = !isOwner;
    const {noShowEquivalent, cancelReasonCode} = await srvCancelConfirmedApplicationCore({
      applicationId, appRef, appData, callerUid, workerUid, isAdminCancel,
      cancelReason, source: "CONFIRM_CANCEL",
    });

    // 6. 클라이언트 후속 처리(slot decrement, 알림)에 필요한 값 반환
    // [R3-B.3.2] 노쇼 패널티는 위 cancellation tx와 SAME_TX — SERVER_AUTHORITATIVE_PERSISTENCE = YES
    // [FIX-4] ID-CONSENT Grant revoke는 위 transaction 내부에서 처리 완료 (atomic 보장)

    // [R8-P3B.1 §7] 도메인 커밋이 끝난 뒤에만 보낸다. 실패해도 취소는 성공이다.
    try {
      await srvNotifyConfirmationCanceled({
        applicationId,
        businessId: (appData.businessId as string | undefined) ?? "",
        businessName: (appData.businessName as string | undefined) ?? "",
        workerUid,
        workType: (appData.selectedWorkType as string | undefined) ?? "",
        workDateMs:
          (appData.workDate as admin.firestore.Timestamp | undefined)
            ?.toMillis() ?? null,
        toId: (appData.toId as string | undefined) ?? "",
        workDetailId: (appData.workDetailId as string | undefined) ?? "",
        isAdminCancel,
        cancelReason,
      });
    } catch (e) {
      console.error(
        "⚠️ [cancelConfirmedApplication] 확정취소 알림 실패 (취소는 완료됨):", e);
    }

    return {
      success: true,
      workerUid,
      toId: (appData.toId as string | undefined) ?? null,
      slotId: (appData.slotId as string | undefined) ?? null,
      selectedWorkType: (appData.selectedWorkType as string | undefined) ?? null,
      businessId: (appData.businessId as string | undefined) ?? null,
      businessName: (appData.businessName as string | undefined) ?? null,
      workDateMs: (appData.workDate as admin.firestore.Timestamp | undefined)?.toMillis() ?? null,
      workDetailId: (appData.workDetailId as string | undefined) ?? null,
      isAdminCancel,
      cancelReasonCode,
      shouldApplyNoShowPenalty: noShowEquivalent, // [SERVER-AUTH] 서버 권위 판정값 (이미 서버에서 처리됨)
    };
  },
);

// ═══════════════════════════════════════════════════════════
// [SIM-RECONFIRM-DECLINE-ALIGN] 확정취소 core — 판정·트랜잭션·후속 정리 한 벌
//
//   근로자 확정취소·관리자 확정취소(callableCancelConfirmedApplication)와 리컨펌
//   '출근 불가'(callableRespondToReconfirm)가 같은 처리를 쓴다:
//     · 시작 5분 전부터의 SAME_DAY_CANCEL·노쇼 제재(근로자 취소만, 같은 TX)
//     · 신분증 열람 권한(auto·개인) 회수(같은 TX)
//     · 좌석 카운터 감소(같은 TX) · 실근무 개시 뒤 차단(pre-check + TX 재확인)
//     · 출근 중 기록 canceledWithApplication · 미완료 계약(pending/draft) 무효화
//       (completed 계약은 건드리지 않는다 — 공통 정책 그대로)
//   리컨펌 출처는 이력(action RECONFIRM_CANCEL · reason RECONFIRM_CANCELED)과
//   reconfirmStatus=declined 로 구별한다. 알림은 호출자가 보낸다.
//   `transitioned` = 이 호출이 실제로 취소를 커밋했는가(이미 취소됐으면 false).
// ═══════════════════════════════════════════════════════════
async function srvCancelConfirmedApplicationCore(p: {
  applicationId: string;
  appRef: FirebaseFirestore.DocumentReference;
  appData: FirebaseFirestore.DocumentData;
  callerUid: string;
  workerUid: string;
  isAdminCancel: boolean;
  cancelReason?: string;
  source: "CONFIRM_CANCEL" | "RECONFIRM";
}): Promise<{transitioned: boolean; noShowEquivalent: boolean; cancelReasonCode: string}> {
  const {applicationId, appRef, appData, callerUid, workerUid, isAdminCancel, cancelReason} = p;
  const isReconfirm = p.source === "RECONFIRM";
  const appBusinessId = appData.businessId as string | undefined;
  // 4. 취소 유형 결정
  // [SERVER-AUTH] server-authoritative scheduledStartAt 기반 canonical 5-minute policy
  // [R3-B.3.2] wdId/workDetailId exact match만 허용
  //   ARBITRARY_FIRST_WD_FALLBACK = REMOVED
  //   SAME_DAY_PENALTY_FALLBACK   = REMOVED
  //   resolve 실패 시 penalty 미적용 (불확실한 근거의 false positive 방지)
  const workDateTs = appData.workDate as admin.firestore.Timestamp | undefined;

  // scheduled start resolution:
  //   Priority 1: wdId exact match (Phase 8.1E canonical identity)
  //   Priority 2: workDetailId composite exact match (workType_startTime_endTime)
  //   Unresolved: penalty 미적용 + diagnostic log
  let noShowEquivalent = false;
  let cancelPenaltyResolved = false;
  // [LONGTERM-CANCEL-PENALTY] 장기 취소가 취소하는 그 근무일(KST YYYYMMDD). 단기는 null(지원서 workDate 기준 그대로).
  //   [SERVER-MERGE-1] DEV 10-23 묶음(23176cb1)의 callableCancelConfirmedApplication 변경을 공용 core 로 옮겼다.
  let cxlLongTermDayKey: string | null = null;
  if (!isAdminCancel && workDateTs != null) {
    const cancelAppToId = appData.toId as string | undefined;
    const cancelAppSlotId = appData.slotId as string | undefined;
    const cancelAppWdId = appData.wdId as string | undefined;
    const cancelAppWorkDetailId = appData.workDetailId as string | undefined;

    if (cancelAppToId && cancelAppSlotId) {
      try {
        const cancelSlotSnap = await db.collection("tos").doc(cancelAppToId)
          .collection("slots").doc(cancelAppSlotId).get();
        if (cancelSlotSnap.exists) {
          const cancelWds = cancelSlotSnap.data()?.workDetails as
            Array<{wdId?: string; startTime?: string; workType?: string; endTime?: string}> | undefined;
          const cancelWdCount = cancelWds?.length ?? 0;
          let matchedStartTime: string | undefined;

          // Priority 1: wdId exact match
          if (!matchedStartTime && cancelAppWdId && cancelWds) {
            const byWdId = cancelWds.find((wd) => wd.wdId === cancelAppWdId);
            matchedStartTime = byWdId?.startTime;
          }
          // Priority 2: workDetailId composite exact match
          if (!matchedStartTime && cancelAppWorkDetailId && cancelWds) {
            const byComposite = cancelWds.find(
              (wd) => `${wd["workType"]}_${wd["startTime"]}_${wd["endTime"]}` === cancelAppWorkDetailId
            );
            matchedStartTime = byComposite?.startTime;
          }
          // NO arbitrary first-WD fallback
          // NO same-day KST fallback

          if (matchedStartTime && /^\d{1,2}:\d{2}$/.test(matchedStartTime)) {
            const [hh, mm] = matchedStartTime.split(":").map(Number);
            // workDate.toMillis() = KST 자정 기준 (onAttendanceCreated L13229 동일 공식)
            const scheduledStartMs = workDateTs.toMillis() + (hh * 60 + mm) * 60000;
            noShowEquivalent = Date.now() >= scheduledStartMs - 5 * 60 * 1000; // 5분 전 cutoff
            cancelPenaltyResolved = true;
          } else {
            // WD identity 미매칭 → scheduledStart 미확정 → penalty 미적용
            console.warn("[cancelPenalty] scheduledStart 미확정, penalty 미적용:", JSON.stringify({
              event: "cancelPenaltyResolutionFailed",
              hasWdId: !!cancelAppWdId,
              hasWorkDetailId: !!cancelAppWorkDetailId,
              slotWorkDetailCount: cancelWdCount,
            }));
          }
        } else {
          console.warn("[cancelPenalty] slot 미존재, penalty 미적용:", JSON.stringify({
            event: "cancelPenaltyResolutionFailed",
            reason: "slot_not_found",
            hasWdId: !!cancelAppWdId,
            hasWorkDetailId: !!cancelAppWorkDetailId,
          }));
        }
      } catch (cancelWdErr) {
        console.warn("[cancelPenalty] workDetail 조회 오류, penalty 미적용:", cancelWdErr);
      }
    } else if (srvIsLongTermApplication(appData)) {
      // [LONGTERM-CANCEL-PENALTY] 장기 지원서: 실제로 예정된 근무일의 시작 5분 전 이후 취소면 그 날짜에 1회.
      //   근무일은 자동 노쇼와 같은 식, 시작 시각은 출근과 같은 출처. 날짜를 특정할 수 없으면 부과하지 않는다.
      //   관계 전체의 취소를 지원서 시작일 벌점으로 바꾸지 않는다.
      const lt = await srvLongTermCancelPenaltyDay(applicationId, appData, Date.now());
      cancelPenaltyResolved = lt.resolved;
      noShowEquivalent = lt.dayKey != null;
      cxlLongTermDayKey = lt.dayKey;
      console.info("[cancelPenalty] long-term:", JSON.stringify({event: "longTermCancelPenaltyResolution", ...lt}));
    } else {
      // toId/slotId 없음 — scheduledStart resolve 불가, penalty 미적용
      console.warn("[cancelPenalty] slot ref 없음, penalty 미적용:", JSON.stringify({
        event: "cancelPenaltyResolutionFailed",
        reason: "no_slot_ref",
        hasWdId: !!(appData.wdId),
        hasWorkDetailId: !!(appData.workDetailId),
      }));
    }
  }

  const cancelReasonCode = isAdminCancel
    ? "ADMIN_CANCELED"
    : (noShowEquivalent ? "SAME_DAY_CANCEL" : "USER_CANCELED");
  const action = isAdminCancel ? "ADMIN_CANCEL_CONFIRMED" : "CONFIRM_CANCEL";

  // 5. application 상태 업데이트 (Admin SDK — canceledBy 서버 강제)
  const updateData: Record<string, unknown> = {
    status: "CANCELED",
    canceledAt: admin.firestore.FieldValue.serverTimestamp(),
    cancelReason: cancelReasonCode,
    statusHistory: admin.firestore.FieldValue.arrayUnion({
      status: "CANCELED",
      at: admin.firestore.Timestamp.now(), // CF 서버 시간 — 클라이언트 위조 불가
      by: callerUid,                        // 서버 강제 — 다른 관리자 UID 위조 차단
      action: isReconfirm ? "RECONFIRM_CANCEL" : action,
      reason: isReconfirm ? "RECONFIRM_CANCELED" : (cancelReason ?? cancelReasonCode),
    }),
  };
  if (isAdminCancel && cancelReason) updateData.cancelMessage = cancelReason;
  if (isAdminCancel) updateData.canceledBy = callerUid; // 서버 강제
  // [SIM-RECONFIRM-DECLINE-ALIGN] 리컨펌 '출근 불가'는 같은 취소 전이에 응답 기록만 더한다.
  if (isReconfirm) {
    updateData.reconfirmStatus = "declined";
    updateData.reconfirmRespondedAt = admin.firestore.FieldValue.serverTimestamp();
  }

  // [TOCTOU-FIX + FIX-4 + FIX-5 + R3-B.3.2] Application 취소 + grant revoke + no-show penalty를
  // 단일 transaction에서 atomic 처리 (CANCELLATION_AND_PENALTY_TRANSACTION = SAME_TX)
  // reads 먼저 → writes 순서 준수 (Firestore transaction 규칙)
  const grantRefForCancel = db.collection("idCardAccessRequests").doc(`auto_${applicationId}`);

  // [FIX-5] personal grant pre-fetch (transaction 이전) — tx 내에서 fresh 재확인 후 atomic revoke
  // 이 applicationId + targetUserId 스코프에만 한정 (다른 Application Grant 절대 건드리지 않음)
  const prePersonalGrantSnap = await db.collection("idCardAccessRequests")
    .where("applicationId", "==", applicationId)
    .where("targetUserId", "==", workerUid)
    .where("status", "==", "approved")
    .get();
  const prePersonalGrantRefs = prePersonalGrantSnap.docs
    .filter((doc) => doc.id !== `auto_${applicationId}`)
    .map((doc) => doc.ref);

  // [R3-B.3.2 GAP-B] noShowEquivalent 이면 user read를 같은 tx에 포함 → SAME_TX atomic commit
  const userRefForCancelTx = (noShowEquivalent && cancelPenaltyResolved)
    ? db.collection("users").doc(workerUid) : null;

  // [R5.3E.1] 실근무 개시 이후 일반 확정취소 차단 — 서버 권위 판정.
  //   화면(loadHasWorkedMap)만 막고 있던 경계를 여기로 옮긴다. pre-check는
  //   빠른 거절용이고, 진짜 차단은 아래 transaction 안의 재확인이다.
  const cancelWorkRefs = await srvActualWorkAttendanceRefs(applicationId, appData);
  {
    const preVerdict = await srvHasActualWorkStarted(applicationId, appData);
    if (preVerdict.started) {
      throw new HttpsError("failed-precondition", ACTUAL_WORK_BLOCK_MESSAGE);
    }
  }

  // [Fix-A] capacity decrement refs — cancel TX 내에서 서버 원자적 감소 (client 후속 callableDecrementSlotConfirmed 불필요)
  const cancelCapToId = appData.toId as string | undefined;
  const cancelCapSlotId = (appData.slotId as string | undefined) ?? null;
  const cancelCapWdId = appData.wdId as string | undefined;
  const cancelCapToRef = cancelCapToId ? db.collection("tos").doc(cancelCapToId) : null;
  const cancelCapSlotRef = (cancelCapToId && cancelCapSlotId)
    ? db.collection("tos").doc(cancelCapToId).collection("slots").doc(cancelCapSlotId) : null;

  let transitioned = false;
  await db.runTransaction(async (tx) => {
    transitioned = false; // 재시도마다 다시 판정한다
    // reads 먼저 (Firestore tx 규칙) — 조건부 userRef 포함
    const baseReads: Promise<admin.firestore.DocumentSnapshot>[] = [
      tx.get(appRef),
      tx.get(grantRefForCancel),
      ...prePersonalGrantRefs.map((ref) => tx.get(ref)),
    ];
    if (userRefForCancelTx) baseReads.push(tx.get(userRefForCancelTx));
    const [allSnaps, cancelCapToSnap, cancelCapSlotSnap] = await Promise.all([
      Promise.all(baseReads),
      cancelCapToRef ? tx.get(cancelCapToRef) : Promise.resolve(null as admin.firestore.DocumentSnapshot | null),
      cancelCapSlotRef ? tx.get(cancelCapSlotRef) : Promise.resolve(null as admin.firestore.DocumentSnapshot | null),
    ]);
    const freshSnap = allSnaps[0];
    const grantSnapForCancel = allSnaps[1];
    const freshPersonalGrants = allSnaps.slice(2, 2 + prePersonalGrantRefs.length);
    const userSnapForPenalty = userRefForCancelTx ? allSnaps[allSnaps.length - 1] : null;
    // [NS-LEDGER-MIGRATION] 이관·흡수는 쓰기 전에(이 TX 는 아래에서 지원서를 먼저 쓴다)
    const cxlMig = userSnapForPenalty && userSnapForPenalty.exists ?
      await srvNsLedgerForWrite(tx, workerUid, userSnapForPenalty.data()!) : null;

    const freshStatus = (freshSnap.data()?.status as string | undefined) ?? "";
    if (!CONFIRMED_STATUSES.includes(freshStatus)) return; // 이미 취소됨 — 멱등

    // [R5.3E.1] cancel ‖ check-in canonical winner.
    //   attendance ref를 이 transaction이 읽으므로, check-in이 먼저 commit되면
    //   이 transaction은 재시도되고 여기서 차단된다. 반대로 이쪽이 먼저
    //   commit되면 check-in은 CANCELED를 보고 거절된다. 두 결과가 동시에
    //   성립하는 경로가 없다.
    await srvAssertNoActualWorkInTx(tx, cancelWorkRefs, ACTUAL_WORK_BLOCK_MESSAGE);

    // penalty 적용 여부 결정 (idempotency: noShowPenaltyAppliedAt fresh 재확인)
    const cancelDayKey = cxlLongTermDayKey ?? srvNoShowDayKey(workDateTs); // [LONGTERM-CANCEL-PENALTY]
    const alreadyPenalized = srvAlreadyNoShowPenalizedForDay(freshSnap.data(), cancelDayKey);
    // [NOSHOW-REVERSAL-OWNER] 이 취소가 '벌점 대상'인가(시작시각 기준). count 중복 추가는 !alreadyPenalized 일 때만,
    //   그러나 '마커 소유'는 벌점 대상이면 이미-부과된 날에도 가져간다(아래) — 트리거가 올린 벌점을 NO_SHOW 정정이
    //   되돌려도 유효한 취소 벌점이 그 날에 남도록.
    const cancelPenaltyWorthy = noShowEquivalent && cancelPenaltyResolved
      && userSnapForPenalty != null && userSnapForPenalty.exists;
    const applyPenaltyInTx = cancelPenaltyWorthy && !alreadyPenalized;

    // application 취소 write — penalty marker + confirmedDecrementedAt 포함 (단일 appRef write)
    // confirmedDecrementedAt: 구 callableDecrementSlotConfirmed 멱등성 마커를 여기서 설정 →
    //   구버전 클라이언트가 후속 CF를 호출해도 no-op 처리됨
    // [NOSHOW-OWNER] 일별 마커 ts == noShowDates 엔트리 ts 로 통일 — 서버가 (지원서·근무일)에서 되돌릴
    //   정확한 날짜 엔트리를 마커로 역참조할 수 있게 한다(요청자 지정 ts 불필요). 첫 벌점은 이 ts 를 양쪽에 쓴다.
    const cancelPenaltyTs = admin.firestore.Timestamp.now();
    const appTxData: Record<string, unknown> = {...updateData};
    // [NOSHOW-OWNER] 벌점 대상 취소는 그 날 벌점의 '소유자'가 된다(명시 기록 noShowPenaltyDayOwner={k:'cancel'}).
    //   이미 다른 경로(트리거 등)가 부과한 날이면 count 는 중복 추가하지 않되 소유자만 cancel 로 이전한다
    //   (기존 마커 ts = 그 경로의 noShowDates 엔트리, 유지). 이후 trigger noshowOff 는 소유자 기록을 보고 유지.
    if (cancelPenaltyWorthy && cancelDayKey) {
      appTxData.noShowPenaltyAppliedAt = admin.firestore.FieldValue.serverTimestamp();
      appTxData["noShowPenaltyDayOwner." + cancelDayKey] = {k: "cancel"};
      if (!alreadyPenalized) {
        appTxData["noShowPenaltyDays." + cancelDayKey] = cancelPenaltyTs;
      }
    }
    appTxData.confirmedDecrementedAt = admin.firestore.FieldValue.serverTimestamp();
    tx.update(appRef, appTxData);
    transitioned = true;

    // auto grant revoke (applicationId 전용 자동 grant)
    if (grantSnapForCancel.exists && grantSnapForCancel.data()?.status === "approved") {
      tx.update(grantRefForCancel, {
        status: "revoked",
        revokedAt: admin.firestore.FieldValue.serverTimestamp(),
        revokeReason: "APPLICATION_CANCELED",
      });
      console.info(`[cancelConfirmedApplication] ID-CONSENT auto-grant transaction-revoked: app=${applicationId}`);
    }
    // [FIX-5] personal grant revoke — auto와 동일 transaction, 에러 삼킴 없음
    let personalRevokedCount = 0;
    for (const freshPersonalGrant of freshPersonalGrants) {
      if (freshPersonalGrant.exists && freshPersonalGrant.data()?.status === "approved") {
        tx.update(freshPersonalGrant.ref, {
          status: "revoked",
          revokedAt: admin.firestore.FieldValue.serverTimestamp(),
          revokeReason: "APPLICATION_CANCELED",
        });
        personalRevokedCount++;
      }
    }
    if (personalRevokedCount > 0) {
      console.info(`[cancelConfirmedApplication] ID-CONSENT personal-grant ${personalRevokedCount}개 transaction-revoked: app=${applicationId}`);
    }

    // [R3-B.3.2 GAP-B] no-show penalty SAME_TX — cancellation과 atomic commit
    // marker(noShowPenaltyAppliedAt) + history(noShowDates) 가 동일 tx에서 commit되어
    // marker=YES/penalty=NO 또는 penalty=YES/marker=NO 상태 불가
    if (applyPenaltyInTx && userSnapForPenalty && userRefForCancelTx) {
      // [NS-LEDGER] 첫 벌점(해당 day 미부과)일 때만 원장에 (지원서·근무일) 엔트리 추가 → count·recent·dates·자동제한 파생.
      //   transfer(이미-부과)는 원장 불변·소유자만 cancel 로(위 appTxData) — 중복 count 없음.
      const userData = userSnapForPenalty.data()!;
      const cxlLedgerKey = cancelDayKey ? srvLedgerKey(applicationId, cancelDayKey) : null;
      const curLedgerCxl = cxlMig && cxlMig.ok ? cxlMig.ledger : ((userData.noShowPenaltyLedger as Record<string, NsLedgerEntry> | undefined) ?? {});
      const cxlEntry: NsLedgerEntry = {at: cancelPenaltyTs, source: "cancel", day: cancelDayKey ?? undefined, applicationId};
      const newLedgerCxl: Record<string, NsLedgerEntry> = cxlLedgerKey ? {...curLedgerCxl, [cxlLedgerKey]: cxlEntry} : curLedgerCxl;
      if (cxlMig && !cxlMig.ok) {
        // [NS-LEDGER-MIGRATION] 원장 이관이 불명확하면 원장을 바꾸지 않고 보류(noshow_ledger_pending)로 남긴다.
        srvNsRecordLedgerPending(tx, workerUid, cxlMig.reason ?? "UNKNOWN", {cause: "cancel", applicationId, day: cancelDayKey ?? null, key: cxlLedgerKey, entry: cxlEntry});
      } else {
        const penaltyUpdates = srvLedgerUserUpdates(userData, newLedgerCxl, "add");
        if (cxlLedgerKey) penaltyUpdates["noShowPenaltyLedger." + cxlLedgerKey] = cxlEntry;
        tx.update(userRefForCancelTx, penaltyUpdates);
      }
      console.info(`[cancelConfirmed] no-show penalty SAME_TX 적용 (uid=${workerUid}, app=${applicationId})`);
    }

    // [Fix-A] 서버 인라인 용량 감소 — cancel TX와 동일 원자 커밋
    // phase 8.1E 패턴 그대로: TO→slot→workDetailCounts 순서, 음수 방지 floor
    // [SEAT-IDEMPOTENT] 노쇼 좌석 반납 등으로 이미 돌려준 좌석이면 다시 줄이지 않는다(교차 감사 X12).
    //   [SERVER-MERGE-1] DEV 10-23 묶음의 취소·리컨펌 거절 두 경로 가드를 공용 core 한 곳에 둔다.
    const cxlSeatAlreadyReleased = freshSnap.data()?.staffingReleasedAt != null ||
      freshSnap.data()?.confirmedDecrementedAt != null;
    if (!cxlSeatAlreadyReleased && cancelCapToRef && cancelCapToSnap && cancelCapToSnap.exists) {
      const currentTotalConfirmed = (cancelCapToSnap.data()?.totalConfirmed as number) ?? 0;
      if (currentTotalConfirmed > 0) {
        tx.update(cancelCapToRef, {
          totalConfirmed: admin.firestore.FieldValue.increment(-1),
        });
      }
      if (cancelCapSlotRef && cancelCapSlotSnap && cancelCapSlotSnap.exists) {
        const slotConfirmedCount = (cancelCapSlotSnap.data()?.confirmedCount as number) ?? 0;
        if (slotConfirmedCount > 0) {
          // [Phase 8.1E.2D] new-schema guard: wdId 없으면 aggregate-only mutation 금지
          const decWds = (cancelCapSlotSnap.data()!.workDetails as Record<string, unknown>[] | undefined) ?? [];
          const decIsNewSchema = decWds.some(
            (wd) => typeof wd["wdId"] === "string" && (wd["wdId"] as string).length > 0
          );
          if (decIsNewSchema && !cancelCapWdId) {
            throw new HttpsError(
              "failed-precondition",
              `[Fix-A] new-schema slot에서 wdId resolve 실패 — aggregate-only mutation 금지 (app=${applicationId})`
            );
          }
          const slotUpdate: Record<string, admin.firestore.FieldValue> = {
            confirmedCount: admin.firestore.FieldValue.increment(-1),
          };
          if (cancelCapWdId) {
            const wdcEntry = (cancelCapSlotSnap.data()?.workDetailCounts as
              Record<string, {confirmedCount?: number}> | undefined)?.[cancelCapWdId];
            if ((wdcEntry?.confirmedCount ?? 0) > 0) {
              slotUpdate[`workDetailCounts.${cancelCapWdId}.confirmedCount`] =
                admin.firestore.FieldValue.increment(-1);
            }
          }
          tx.update(cancelCapSlotRef, slotUpdate);
        }
      }
    }
  });
  // [FIX-5] post-transaction 에러 삼킴 personal grant revoke 제거 완료 — 위 transaction에서 atomic 처리됨

  // 6-A. 취소된 지원서의 출근 기록 canceledWithApplication=true 설정
  //     → 자정 processMissedCheckouts가 missed_checkout으로 잘못 마킹하지 않도록 방지
  try {
    const attSnap = await db.collection("attendance")
      .where("applicationId", "==", applicationId)
      .limit(5)  // 단기 1건, 장기도 당일 활성 체크인은 소수
      .get();
    if (!attSnap.empty) {
      const attBatch = db.batch();
      let hasAttUpdate = false;
      for (const attDoc of attSnap.docs) {
        const attData = attDoc.data();
        if (attData.checkIn != null && attData.checkOut == null) {
          attBatch.update(attDoc.ref, {canceledWithApplication: true});
          hasAttUpdate = true;
        }
      }
      if (hasAttUpdate) await attBatch.commit();
    }
  } catch (e) {
    console.warn("[cancelConfirmedApplication] 출근기록 canceledWithApplication 설정 실패 (무시):", e);
  }

  // 6-B. [SM-02 FIX] 확정취소 후 pending 계약서 orphan 방지
  //      callableVoidApplicationContracts는 assertBizAdmin 필요 → CF 내에서 직접 처리
  //      VOID_TARGET = {pending_employer, pending_worker, draft} — completed 보호
  if (appBusinessId) {
    try {
      const VOID_TARGET = new Set(["pending_employer", "pending_worker", "draft"]);
      const [cQ1, cQ2] = await Promise.all([
        db.collection("employment_contracts")
          .where("applicationId", "==", applicationId)
          .where("businessId", "==", appBusinessId)
          .get(),
        db.collection("employment_contracts")
          .where("applicationIds", "array-contains", applicationId)
          .where("businessId", "==", appBusinessId)
          .get(),
      ]);
      const toVoid = new Map<string, FirebaseFirestore.DocumentReference>();
      for (const doc of cQ1.docs) {
        if (VOID_TARGET.has(doc.data()["status"] as string)) toVoid.set(doc.id, doc.ref);
      }
      for (const doc of cQ2.docs) {
        if (!toVoid.has(doc.id) && VOID_TARGET.has(doc.data()["status"] as string)) {
          toVoid.set(doc.id, doc.ref);
        }
      }
      if (toVoid.size > 0) {
        const contractBatch = db.batch();
        for (const ref of toVoid.values()) {
          contractBatch.update(ref, {
            status: "voided",
            contractVoidedAt: admin.firestore.FieldValue.serverTimestamp(),
            voidReason: "CONFIRMATION_CANCELED",
          });
        }
        await contractBatch.commit();
        console.info(`[cancelConfirmedApplication] ${toVoid.size}개 pending 계약 voided (appId=${applicationId})`);
      }
    } catch (e) {
      // 계약 void 실패는 취소 자체를 롤백하지 않음 (이미 application CANCELED 확정)
      console.warn("[cancelConfirmedApplication] pending 계약 void 실패 (무시):", e);
    }
  }

  // 6-C. [12-07 U3 · 장부 C3] 연관 문서 정리(대기 신분증 요청 · 자동 열람권 회수 · 대기 일정 변경 요청 · 미계산 근태 표식)를
  //   서버가 이 자리에서 한다. 예전에는 앱이 이 응답을 받은 뒤 callableCleanupApplicationData 를 따로 불러,
  //   응답 직후 앱이 꺼지면 정리가 빠졌다. transitioned 와 무관하게 부른다 — 취소는 커밋됐는데 정리 전에 끊긴 호출을
  //   다시 보내면(transitioned=false) 그때 마저 정리한다. 정리 함수는 거래 fence · 멱등(재활성이면 쓰기 0).
  //   정리 실패는 취소를 되돌리지 않는다(이미 CANCELED 커밋) — 기록만 남기고 callableCleanupApplicationData 로 복구 가능.
  try {
    const fresh = await db.collection("applications").doc(applicationId).get();
    if (fresh.exists) {
      const r = await srvCleanupInactiveApplicationData(fresh);
      console.info(`[cancelConfirmedApplication] 연관 정리 cleaned=${r.cleaned}${r.skipped ? " skip=" + r.skipped : ""}`);
    }
  } catch (e) {
    console.warn("[cancelConfirmedApplication] 연관 정리 실패 (취소는 유지 · callableCleanupApplicationData 로 복구):", e);
  }
  return {transitioned, noShowEquivalent, cancelReasonCode};
}

// ═══════════════════════════════════════════════════════════
// ✅ 리컨펌(재확인) 알림 응답 처리 — 단기 근무 전용
//
// confirmed: reconfirmStatus = 'confirmed' 저장 (출근 의사 확인)
// declined:  기존 근로자 확정취소와 **같은 core**(srvCancelConfirmedApplicationCore) + 관리자 알림
//
// [SIM-RECONFIRM-DECLINE-ALIGN] 이전에는 자체 트랜잭션으로 상태·좌석만 바꿨다 —
//   신분증 열람 권한이 남았고, 시작 직전 취소에도 제재가 없어 일반 취소의 제재를
//   비켜 가는 통로가 됐다. 이제 같은 기준이다:
//   · 시작 5분 전 **밖**의 '출근 불가'는 지금처럼 제재 없음(조기 통보는 계속 장려)
//   · 시작 5분 전부터는 SAME_DAY_CANCEL + 노쇼 제재(같은 TX)
//   리컨펌 출처는 이력(RECONFIRM_CANCEL / RECONFIRM_CANCELED)과 reconfirmStatus=declined.
// ═══════════════════════════════════════════════════════════
export const callableRespondToReconfirm = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {applicationId, response} = request.data as {
      applicationId?: unknown;
      response?: unknown;
    };

    if (!applicationId || typeof applicationId !== "string") {
      throw new HttpsError("invalid-argument", "applicationId 필수");
    }
    if (response !== "confirmed" && response !== "declined") {
      throw new HttpsError("invalid-argument", "response는 'confirmed' 또는 'declined'이어야 합니다");
    }

    const appRef = db.collection("applications").doc(applicationId);
    const appSnap = await appRef.get();
    if (!appSnap.exists) throw new HttpsError("not-found", "지원 정보를 찾을 수 없습니다.");
    const appData = appSnap.data()!;

    // 본인 확인
    const workerUid = appData.uid as string;
    if (workerUid !== callerUid) {
      throw new HttpsError("permission-denied", "본인 지원만 처리할 수 있습니다.");
    }

    // 상태 확인 — CONFIRMED / CONTRACT_PENDING 상태만 허용
    const appStatus = appData.status as string;
    // [SIM-RECONFIRM-DECLINE-ALIGN] '출근 불가' 재응답 — 이미 취소된 근무다.
    //   원장을 쓰지 않고 처리된 결과로 돌려준다(두 번 눌러도 오류 토스트가 나지 않게).
    //   '출근 가능'으로 바꾸려는 시도는 그대로 막는다.
    if (response === "declined" && appStatus === "CANCELED") {
      return {success: true, action: "declined", alreadyProcessed: true};
    }
    if (!["CONFIRMED", "CONTRACT_PENDING"].includes(appStatus)) {
      throw new HttpsError(
        "failed-precondition",
        `리컨펌 응답 불가한 상태입니다 (현재: ${appStatus})`
      );
    }

    // 단기 근무 확인 (isLongTermApplication getter와 동일 로직)
    const applicationType = appData.type as string | undefined;
    const workDays = appData.workDays as unknown[] | undefined;
    const workEndDate = appData.workEndDate as admin.firestore.Timestamp | undefined;
    const workDateTs = appData.workDate as admin.firestore.Timestamp | undefined;
    const isLongTerm =
      applicationType === "long_term" ||
      (workDays && workDays.length > 0) ||
      (workEndDate &&
        workDateTs &&
        workEndDate.toMillis() !== workDateTs.toMillis());
    if (isLongTerm) {
      throw new HttpsError("failed-precondition", "리컨펌은 단기 근무에만 적용됩니다.");
    }

    // 멱등성 가드 — 이미 응답된 경우 재처리 방지
    const currentReconfirmStatus = appData.reconfirmStatus as string | undefined;
    // [12-06 감사9 A9-03] action = **기록된** 응답 — 예전엔 요청값(response)을 그대로 돌려줘, '출근 확인' 뒤 '출근 불가'를
    //   누르면 취소 없이도 앱이 '근무가 취소되었습니다'라고 말했다.
    if (currentReconfirmStatus === "confirmed" || currentReconfirmStatus === "declined") {
      return {success: true, action: currentReconfirmStatus, alreadyProcessed: true};
    }

    const businessId = (appData.businessId as string | undefined) ?? "";
    const businessName = (appData.businessName as string | undefined) ?? "";
    const toId = (appData.toId as string | undefined) ?? null;
    const slotId = (appData.slotId as string | undefined) ?? null;
    const workDetailId = (appData.workDetailId as string | undefined) ?? null;
    const now = admin.firestore.FieldValue.serverTimestamp();

    // ─── confirmed: 출근 의사 기록 ──────────────────────────────────
    if (response === "confirmed") {
      await appRef.update({
        reconfirmStatus: "confirmed",
        reconfirmRespondedAt: now,
      });
      return {success: true, action: "confirmed"};
    }

    // ─── declined: 취소 처리 ───────────────────────
    // [SIM-RECONFIRM-DECLINE-ALIGN] 기존 근로자 확정취소와 같은 core —
    //   실근무 경계(pre-check + TX 재확인) · 5분 전 SAME_DAY_CANCEL 제재 · 신분증 열람 회수 ·
    //   좌석 감소 · 미완료 계약 무효화. completed 계약은 공통 정책대로 그대로 둔다.
    const core = await srvCancelConfirmedApplicationCore({
      applicationId, appRef, appData, callerUid, workerUid,
      isAdminCancel: false, source: "RECONFIRM",
    });

    // 관리자 알림 — **이 호출이 실제로 취소를 커밋했을 때만**, 고정 id 로(공용 writer).
    //   동시 요청에서 진 쪽은 transitioned=false 라 보내지 않고, 같은 id 의 두 번째 create 는
    //   이미 있음(code 6)으로 끝난다 — 관리자당 한 건.
    if (core.transitioned) {
      try {
        const toTitle = (appData.toTitle as string | undefined) ?? "근무";
        const workerName = await srvResolveApplicantName(appData, appData.uid as string | undefined);
        // 알림 날짜는 KST 달력(서버 런타임 시간대와 무관)
        const workDateKst = workDateTs ? kstWall(workDateTs) : null;
        const dateStr = workDateKst ? `${workDateKst.month}월 ${workDateKst.day}일` : "";
        const bizSnap = await db.collection("businesses").doc(businessId).get();
        if (bizSnap.exists) {
          const bizData = bizSnap.data()!;
          const adminUids: string[] = [];
          if (bizData.ownerId) adminUids.push(bizData.ownerId as string);
          if (Array.isArray(bizData.adminIds)) {
            adminUids.push(...(bizData.adminIds as string[]));
          }
          const results = await Promise.allSettled(
            [...new Set(adminUids)].map((adminUid) =>
              srvPersistNotificationWithId(adminUid, `reconfirm_declined_${applicationId}_${adminUid}`, {
                title: "근무 취소",
                body: `${workerName}님이 ${dateStr} ${toTitle} 근무를 취소했어요.`,
                type: "reconfirmDeclined",
                data: {screen: "fixedWorker", applicationId, businessId},
                createdAt: now,
              })
            )
          );
          results.forEach((r) => {
            if (r.status !== "rejected") return;
            if ((r.reason as {code?: number})?.code === 6) return; // 이미 보냈다
            console.error("⚠️ [reconfirm] 관리자 알림 실패:", r.reason);
          });
        }
      } catch (e) {
        console.error("⚠️ [reconfirm] 관리자 알림 실패:", e);
      }
    }

    return {
      success: true,
      action: "declined",
      alreadyProcessed: !core.transitioned,
      cancelReasonCode: core.cancelReasonCode,
      shouldApplyNoShowPenalty: core.noShowEquivalent,
      toId,
      slotId,
      workDetailId,
      businessId,
      businessName,
      workerUid,
    };
  },
);
