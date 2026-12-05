// contract/void.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {HttpsError} from "firebase-functions/v2/https";
import * as admin from "firebase-admin";
import {srvPrepareSeatReturnInTx} from "../common/application";
import {
  ACTUAL_WORK_BLOCK_MESSAGE,
  srvActualWorkAttendanceRefs,
  srvAssertNoActualWorkInTx,
  srvHasActualWorkStarted,
} from "../common/attendance";
import {assertBizAdmin, authorizeBusinessInTx, requireAuth, authorizeBusiness} from "../common/guard";
import {onCall} from "../common/callable";
import {srvContractLinkedAppIds} from "../common/contract";
import {db} from "../common/firebase";
import {srvPersistNotificationWithId} from "../common/notify";
import {CONFIRMED_STATUSES} from "../common/statuses";

// ── voidContractAtomicLifecycle (internal canonical helper) ──────────────────
// 계약서 void lifecycle canonical implementation.
// callableVoidContract · callableVoidContractWithApplications 두 public callable의 공통 구현.
// caller-side permission 검증(assertBizAdmin + canManageContract)과 pre-read는 각 callable에서
// 수행 후 이 함수를 호출한다.
//
// lifecycle:
//   1. ID-CONSENT grant refs 사전 준비 (auto: 명명 규칙, personal: pre-fetch)
//   2. Firestore TX (atomic):
//      a. Contract fresh read — completed guard / already-voided 멱등
//      b. per-Application businessId·workerId 교차검증 (ANY MISMATCH → 전체 TX abort)
//      c. Contract void
//      d. per-Application CONFIRMED_STATUSES guard → CANCELED + statusHistory
//      e. ID-CONSENT auto grant + personal grant revoke
//   3. Post-TX (best-effort): attendance.canceledWithApplication=true
//      [DEFERRED-P2] 실패 시 missed_checkout 관리자 확인 가능 (noShowCount/패널티 없음)

interface VoidContractAtomicInput {
  contractId: string;
  callerUid: string;
  businessId: string;   // assertBizAdmin 이전 pre-read에서 추출한 불변 필드
  businessName: string; // assertBizAdmin bizData에서 추출
  workerId: string;     // pre-read에서 추출
  applicationIds: string[];
  voidReason?: string;
}

interface VoidContractAtomicResult {
  alreadyVoided: boolean;
  applicationIds: string[];
  workerId: string;
  businessName: string;
  businessId: string;
}

async function voidContractAtomicLifecycle(
  params: VoidContractAtomicInput
): Promise<VoidContractAtomicResult> {
  const {contractId, callerUid, businessId, businessName, workerId, applicationIds, voidReason} = params;

  const contractRef = db.collection("employment_contracts").doc(contractId);
  const autoGrantRefs = applicationIds.map((appId) =>
    db.collection("idCardAccessRequests").doc(`auto_${appId}`)
  );
  const appRefs = applicationIds.map((appId) => db.collection("applications").doc(appId));

  // personal grants pre-fetch (TX 내 쿼리 불가 → ref 목록 사전 확보, TX 내 tx.get으로 fresh 재확인)
  const personalGrantRefsByApp = new Map<string, FirebaseFirestore.DocumentReference[]>();
  if (workerId) {
    await Promise.all(
      applicationIds.map(async (appId) => {
        const pgSnap = await db.collection("idCardAccessRequests")
          .where("applicationId", "==", appId)
          .where("targetUserId", "==", workerId)
          .where("status", "==", "approved")
          .get();
        const refs = pgSnap.docs
          .filter((doc) => doc.id !== `auto_${appId}`) // auto grant 중복 방지
          .map((doc) => doc.ref);
        personalGrantRefsByApp.set(appId, refs);
      })
    );
  }
  const allPersonalGrantRefs: FirebaseFirestore.DocumentReference[] = [];
  for (const refs of personalGrantRefsByApp.values()) {
    allPersonalGrantRefs.push(...refs);
  }

  // [R5.3E.1] 계약 무효화가 실근무 사실을 뒤집지 못하게 한다.
  //
  //   이 helper는 계약만 voided로 바꾸는 것이 아니라 연결된 CONFIRMED
  //   Application까지 CANCELED로 만든다. 그런데 attendance를 한 번도 읽지
  //   않았다 — 이미 출근했거나 급여가 확정된 사람도 pending_* 계약 하나를
  //   무효화하면 확정이 사라졌다. 계약 권한(canManageContract)이 근태 사실을
  //   되돌리는 셈이다.
  //
  //   completed 계약은 애초에 void 불가이므로(아래 TX), 여기서 닫히는 것은
  //   pending_employer / pending_worker 경로다. 부분 처리(계약만 void,
  //   Application 유지)를 고르지 않는다 — 근무 기록은 있는데 계약이 무효인
  //   상태를 새로 만들게 된다. 되돌리는 길은 근태·급여 정정 flow다.
  const voidWorkRefs: FirebaseFirestore.DocumentReference[] = [];
  if (appRefs.length > 0) {
    const preAppSnaps = await db.getAll(...appRefs);
    for (const appSnap of preAppSnaps) {
      if (!appSnap.exists) continue;
      const appData = appSnap.data()!;
      if (!CONFIRMED_STATUSES.includes((appData["status"] as string | undefined) ?? "")) continue;
      const verdict = await srvHasActualWorkStarted(appSnap.id, appData);
      if (verdict.started) {
        throw new HttpsError(
          "failed-precondition",
          "이미 근무가 시작된 근로자의 계약서는 무효화할 수 없습니다. " +
          "근태 수정 또는 급여 처리 화면에서 처리해주세요."
        );
      }
      voidWorkRefs.push(...await srvActualWorkAttendanceRefs(appSnap.id, appData));
    }
  }

  // Firestore TX — reads 먼저, writes 나중
  type TxResult = {alreadyVoided: true} | {alreadyVoided: false};
  const txResult: TxResult = await db.runTransaction(async (tx) => {
    // ── READS ──
    const freshContract = await tx.get(contractRef);
    const freshApps = appRefs.length > 0 ? await Promise.all(appRefs.map((r) => tx.get(r))) : [];
    const freshAutoGrants = autoGrantRefs.length > 0 ? await Promise.all(autoGrantRefs.map((r) => tx.get(r))) : [];
    const freshPersonalGrants = allPersonalGrantRefs.length > 0
      ? await Promise.all(allPersonalGrantRefs.map((r) => tx.get(r)))
      : [];

    // ── CONTRACT 상태 검증 ──
    if (!freshContract.exists) throw new HttpsError("not-found", "계약서를 찾을 수 없습니다.");
    const contractStatus = (freshContract.data()!["status"] as string | undefined) ?? "";
    if (contractStatus === "voided") return {alreadyVoided: true as const}; // 멱등
    if (contractStatus === "completed") {
      throw new HttpsError("failed-precondition", "쌍방 서명이 완료된 계약서는 무효화할 수 없습니다.");
    }

    // [R5.3E.1] contract void ‖ check-in canonical winner — cancel과 동일 규칙.
    await srvAssertNoActualWorkInTx(
      tx, voidWorkRefs,
      "이미 근무가 시작된 근로자의 계약서는 무효화할 수 없습니다. " +
      "근태 수정 또는 급여 처리 화면에서 처리해주세요."
    );

    // ── APPLICATION 교차검증 (ANY INVALID → 전체 TX abort) ──
    for (const appSnap of freshApps) {
      if (!appSnap.exists) continue;
      const appData = appSnap.data()!;
      if (appData["businessId"] !== businessId) {
        throw new HttpsError("permission-denied", "계약서와 사업장이 일치하지 않는 지원서가 포함되어 있습니다.");
      }
      if (appData["uid"] !== workerId) {
        throw new HttpsError("permission-denied", "계약서와 근로자가 일치하지 않는 지원서가 포함되어 있습니다.");
      }
    }

    // [판정296 §2-6 C1 · P4] 취소하는 확정 지원서의 **실제 좌석 기여**를 같은 거래에서 반납한다(읽기는 쓰기 전).
    //   예전: 상태만 CANCELED 로 바꾸고 좌석은 syncTOStats 재집계에만 맡겼다 — 트리거가 일시 실패하면(retry 없음)
    //   확정 정원이 찬 채로 남아 새 확정을 막았다.
    const voidSeat = await srvPrepareSeatReturnInTx(tx,
      freshApps.filter((s) => s.exists && CONFIRMED_STATUSES.includes((s.get("status") as string | undefined) ?? "")));

    const now = admin.firestore.Timestamp.now();

    // ── WRITES ──

    // Contract void
    tx.update(contractRef, {
      status: "voided",
      voidedBy: callerUid,
      contractVoidedAt: admin.firestore.FieldValue.serverTimestamp(),
      ...(voidReason ? {voidReason} : {}),
      updatedAt: admin.firestore.FieldValue.serverTimestamp(),
    });

    // Application cancel (CONFIRMED_STATUSES만 — 이미 취소된 경우 스킵)
    for (let i = 0; i < freshApps.length; i++) {
      const appSnap = freshApps[i];
      if (!appSnap.exists) continue;
      const appStatus = (appSnap.data()!["status"] as string | undefined) ?? "";
      if (!CONFIRMED_STATUSES.includes(appStatus)) continue;

      const updateFields: Record<string, unknown> = {
        status: "CANCELED",
        canceledAt: admin.firestore.FieldValue.serverTimestamp(),
        cancelReason: "ADMIN_CANCELED",
        canceledBy: callerUid, // 서버 강제 — 클라이언트 UID 위조 차단
        statusHistory: admin.firestore.FieldValue.arrayUnion({
          status: "CANCELED",
          at: now,
          by: callerUid,
          action: "ADMIN_CANCEL_CONFIRMED",
          reason: voidReason ?? "ADMIN_CANCELED",
        }),
      };
      if (voidReason) updateFields.cancelMessage = voidReason;
      if (voidSeat.seatAppIds.has(appSnap.id)) {
        updateFields.confirmedDecrementedAt = admin.firestore.FieldValue.serverTimestamp(); // [C1] 좌석 반납 멱등 표식
      }
      tx.update(appSnap.ref, updateFields);

      // ID-CONSENT auto grant revoke
      const autoGrantSnap = freshAutoGrants[i];
      if (autoGrantSnap?.exists && autoGrantSnap.data()?.["status"] === "approved") {
        tx.update(autoGrantSnap.ref, {
          status: "revoked",
          revokedAt: admin.firestore.FieldValue.serverTimestamp(),
          revokeReason: "APPLICATION_CANCELED",
        });
        console.info(`[voidContractAtomicLifecycle] ID-CONSENT auto-grant revoked: app=${applicationIds[i]}`);
      }
    }

    voidSeat.apply(); // [C1] 좌석 카운터 반납(같은 거래)

    // ID-CONSENT personal grant revoke (전체 apps)
    let personalRevokedCount = 0;
    for (const pgSnap of freshPersonalGrants) {
      if (pgSnap.exists && pgSnap.data()?.["status"] === "approved") {
        tx.update(pgSnap.ref, {
          status: "revoked",
          revokedAt: admin.firestore.FieldValue.serverTimestamp(),
          revokeReason: "APPLICATION_CANCELED",
        });
        personalRevokedCount++;
      }
    }
    if (personalRevokedCount > 0) {
      console.info(`[voidContractAtomicLifecycle] ID-CONSENT personal-grant ${personalRevokedCount}개 revoked: contract=${contractId}`);
    }

    return {alreadyVoided: false as const};
  });

  if (txResult.alreadyVoided) {
    return {alreadyVoided: true, applicationIds: [], workerId: "", businessName, businessId};
  }

  // Post-TX: attendance.canceledWithApplication=true (best-effort, [DEFERRED-P2])
  try {
    await Promise.all(
      applicationIds.map(async (appId) => {
        const attSnap = await db.collection("attendance")
          .where("applicationId", "==", appId)
          .limit(5)
          .get();
        if (!attSnap.empty) {
          const attBatch = db.batch();
          let hasUpdate = false;
          for (const attDoc of attSnap.docs) {
            const attData = attDoc.data();
            if (attData.checkIn != null && attData.checkOut == null) {
              attBatch.update(attDoc.ref, {canceledWithApplication: true});
              hasUpdate = true;
            }
          }
          if (hasUpdate) await attBatch.commit();
        }
      })
    );
  } catch (e) {
    console.warn("[voidContractAtomicLifecycle] 출근기록 canceledWithApplication 설정 실패 (무시):", e);
  }

  console.info(`[voidContractAtomicLifecycle] 완료: contract=${contractId}, apps=${applicationIds.length}건`);
  return {alreadyVoided: false, applicationIds, workerId, businessName, businessId};
}

// ── callableVoidContract ─────────────────────────────────
// 계약서 수동 무효화 — Trust Boundary Charter "계약 효력 상태 = CF 필수"
// [CF-MIGRATED 2026-07-17] contract_service.dart voidContract() 클라이언트 트랜잭션 이전.
// [CONTRACT-VOID-ATOMIC 2026-09-07] contract-only void 제거 — voidContractAtomicLifecycle로
//   위임. callableVoidContractWithApplications와 완전히 동일한 canonical atomic lifecycle 사용.
//   legacy response shape({ applicationIds, workerId, businessName, businessId }) 유지.
// Input:  { contractId: string }
// Output: { applicationIds: string[], workerId: string, businessName: string, businessId: string }
export const callableVoidContract = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {contractId} = request.data as {contractId?: string};
    if (!contractId) throw new HttpsError("invalid-argument", "contractId가 필요합니다.");

    // 1단계: 사전 읽기 — businessId(불변 필드) 추출 + 권한 검증
    const contractRef = db.collection("employment_contracts").doc(contractId);
    const preSnap = await contractRef.get();
    if (!preSnap.exists) throw new HttpsError("not-found", "계약서를 찾을 수 없습니다.");
    const preData = preSnap.data()!;
    const businessId = preData["businessId"] as string | undefined;
    const workerId = (preData["workerId"] as string | undefined) ?? "";
    if (!businessId) throw new HttpsError("internal", "계약서 businessId 누락");

    // [PERM-CONTRACT-02 · J01] 대상 계약 사업장 관계 + canManageContract — 반환한 bizData 재사용(사업장 중복 read 제거).
    const {bizData: assertedBizData} = await authorizeBusiness(callerUid, businessId,
      {perm: "canManageContract"});
    const businessName = (assertedBizData?.["name"] as string | undefined) ?? "";

    // 2단계: applicationIds 수집 (applicationIds[] 우선, 레거시 applicationId 단건 폴백)
    const applicationIds: string[] = Array.isArray(preData["applicationIds"])
      ? (preData["applicationIds"] as string[])
      : (preData["applicationId"] ? [preData["applicationId"] as string] : []);

    // 3단계: canonical atomic lifecycle (callableVoidContractWithApplications와 동일 경로)
    const result = await voidContractAtomicLifecycle({
      contractId, callerUid, businessId, businessName, workerId, applicationIds,
    });

    // legacy response shape — 기존 client 호환
    return {
      applicationIds: result.alreadyVoided ? [] : result.applicationIds,
      workerId: result.alreadyVoided ? "" : result.workerId,
      businessName: result.businessName,
      businessId: result.businessId,
    };
  }
);
export const callableRetryVoidFailedApplications = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {contractId} = (request.data ?? {}) as {contractId?: unknown};
    if (typeof contractId !== "string" || contractId.length === 0 || contractId.includes("/")) {
      throw new HttpsError("invalid-argument", "contractId가 필요합니다.");
    }
    const contractRef = db.collection("employment_contracts").doc(contractId);
    const pre = await contractRef.get();
    if (!pre.exists) throw new HttpsError("not-found", "계약서를 찾을 수 없습니다.");
    const preData = pre.data()!;
    const businessId = preData.businessId;
    const workerId = preData.workerId;
    if (typeof businessId !== "string" || businessId.length === 0) throw new HttpsError("failed-precondition", "계약서 사업장 정보가 없습니다.");
    await assertBizAdmin(callerUid, businessId);
    await db.runTransaction(async (tx) => { await authorizeBusinessInTx(tx, callerUid, businessId, {perm: "canManageContract"}); });
    if (preData.status !== "voided") {
      throw new HttpsError("failed-precondition", "무효화된 계약서만 재처리할 수 있습니다.", {code: "CONTRACT_NOT_VOIDED"});
    }
    const failedRaw = Array.isArray(preData.voidFailedAppIds) ? preData.voidFailedAppIds as unknown[] : [];
    const failed = [...new Set(failedRaw.filter((x): x is string => typeof x === "string" && x.length > 0 && !x.includes("/")))];
    if (failed.length > 50) throw new HttpsError("failed-precondition", "재처리 대상이 너무 많습니다. 관리자에게 문의해 주세요.");
    const canceled: string[] = [];
    const cleared: string[] = [];
    const kept: Array<{applicationId: string; reason: string}> = [];
    const linked0 = srvContractLinkedAppIds(preData);
    for (const appId of failed) {
      if (!linked0.has(appId)) { kept.push({applicationId: appId, reason: "NOT_LINKED"}); continue; }
      try {
        const appRef = db.collection("applications").doc(appId);
        const appPre = await appRef.get();
        let workRefs: FirebaseFirestore.DocumentReference[] = [];
        if (appPre.exists && CONFIRMED_STATUSES.includes((appPre.get("status") as string | undefined) ?? "")) {
          const verdict = await srvHasActualWorkStarted(appId, appPre.data()!);
          if (verdict.started) { kept.push({applicationId: appId, reason: "ACTUAL_WORK"}); continue; }
          workRefs = await srvActualWorkAttendanceRefs(appId, appPre.data()!);
        }
        const pgSnap = typeof workerId === "string" && workerId.length > 0 ? await db.collection("idCardAccessRequests")
          .where("applicationId", "==", appId).where("targetUserId", "==", workerId).where("status", "==", "approved").get() : null;
        const grantRefs = [db.collection("idCardAccessRequests").doc(`auto_${appId}`),
          ...(pgSnap ? pgSnap.docs.filter((d) => d.id !== `auto_${appId}`).map((d) => d.ref) : [])];
        const outcome = await db.runTransaction(async (tx) => {
          await authorizeBusinessInTx(tx, callerUid, businessId, {perm: "canManageContract"});
          const c = await tx.get(contractRef);
          const a = await tx.get(appRef);
          const grants = await tx.getAll(...grantRefs);
          if (!c.exists || c.get("status") !== "voided") return "CHANGED";
          const cd = c.data()!;
          const nowFailed = Array.isArray(cd.voidFailedAppIds) ? cd.voidFailedAppIds as unknown[] : [];
          if (!nowFailed.includes(appId)) return "CHANGED";
          if (!srvContractLinkedAppIds(cd).has(appId)) return "NOT_LINKED";
          if (cd.businessId !== businessId) return "CHANGED";
          if (!a.exists) return "NOT_FOUND";
          if (a.get("businessId") !== businessId) return "BUSINESS_MISMATCH";
          if (typeof cd.workerId !== "string" || cd.workerId.length === 0 || a.get("uid") !== cd.workerId) return "WORKER_MISMATCH";
          const active = CONFIRMED_STATUSES.includes((a.get("status") as string | undefined) ?? "");
          if (!active) {
            tx.update(contractRef, {voidFailedAppIds: admin.firestore.FieldValue.arrayRemove(appId),
              updatedAt: admin.firestore.FieldValue.serverTimestamp()});
            return "CLEARED";
          }
          await srvAssertNoActualWorkInTx(tx, workRefs, ACTUAL_WORK_BLOCK_MESSAGE);
          const seat = await srvPrepareSeatReturnInTx(tx, [a]);
          const now = admin.firestore.Timestamp.now();
          const voidReason = (cd.voidReason as string | undefined) ?? "계약서가 무효화되었습니다";
          const upd: Record<string, unknown> = {
            status: "CANCELED",
            canceledAt: admin.firestore.FieldValue.serverTimestamp(),
            cancelReason: "ADMIN_CANCELED",
            canceledBy: callerUid,
            cancelMessage: voidReason,
            statusHistory: admin.firestore.FieldValue.arrayUnion({
              status: "CANCELED", at: now, by: callerUid, action: "ADMIN_CANCEL_CONFIRMED", reason: "VOID_RETRY",
            }),
          };
          if (seat.seatAppIds.has(appId)) upd.confirmedDecrementedAt = admin.firestore.FieldValue.serverTimestamp();
          tx.update(appRef, upd);
          seat.apply();
          for (const g of grants) {
            if (g.exists && g.get("status") === "approved") {
              tx.update(g.ref, {status: "revoked", revokedAt: admin.firestore.FieldValue.serverTimestamp(),
                revokeReason: "APPLICATION_CANCELED"});
            }
          }
          tx.update(contractRef, {voidFailedAppIds: admin.firestore.FieldValue.arrayRemove(appId),
            updatedAt: admin.firestore.FieldValue.serverTimestamp()});
          return "CANCELED";
        });
        if (outcome === "CANCELED") canceled.push(appId);
        else if (outcome === "CLEARED") cleared.push(appId);
        else kept.push({applicationId: appId, reason: outcome});
      } catch (e) {
        if (e instanceof HttpsError && e.code === "permission-denied") throw e;
        if (e instanceof HttpsError && e.message === ACTUAL_WORK_BLOCK_MESSAGE) {
          kept.push({applicationId: appId, reason: "ACTUAL_WORK"}); continue;
        }
        console.error(`[retryVoidFailed] ${contractId}/${appId} 실패:`, e);
        kept.push({applicationId: appId, reason: "FAILED"});
      }
    }
    // 취소된 지원서의 진행 중 출근 기록 표시(무효화와 같은 best-effort)
    for (const appId of canceled) {
      try {
        const attSnap = await db.collection("attendance").where("applicationId", "==", appId).limit(5).get();
        for (const d of attSnap.docs) {
          if (d.get("checkIn") != null && d.get("checkOut") == null) await d.ref.update({canceledWithApplication: true});
        }
      } catch (e) { console.warn("[retryVoidFailed] 출근기록 표시 실패(무시):", e); }
    }
    return {success: true, canceled, cleared, kept};
  }
);

// ── callableVoidContractWithApplications ─────────────────────────────────────
// 계약서 무효화 + 연결 지원서 취소를 단일 TX에서 원자 처리 (canonical Dart path).
// [CONTRACT-VOID-ATOMIC 2026-09-07] voidContractAtomicLifecycle helper로 위임.
//   callableVoidContract와 완전히 동일한 canonical lifecycle을 공유.
//
// Input:  { contractId: string, voidReason?: string }
// Output: { success: true, workerId, businessName, businessId, applicationIds }
//       | { alreadyVoided: true }
export const callableVoidContractWithApplications = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);

    const {contractId, voidReason} = request.data as {contractId?: string; voidReason?: string};
    if (!contractId || typeof contractId !== "string") {
      throw new HttpsError("invalid-argument", "contractId가 필요합니다.");
    }
    if (voidReason && voidReason.length > 500) {
      throw new HttpsError("invalid-argument", "voidReason은 500자 이하여야 합니다.");
    }

    // 1. 사전 읽기 — businessId(불변 필드) 추출 + 권한 검증
    const contractRef = db.collection("employment_contracts").doc(contractId);
    const preSnap = await contractRef.get();
    if (!preSnap.exists) throw new HttpsError("not-found", "계약서를 찾을 수 없습니다.");
    const preData = preSnap.data()!;
    const businessId = preData["businessId"] as string | undefined;
    const workerId = (preData["workerId"] as string | undefined) ?? "";
    if (!businessId) throw new HttpsError("internal", "계약서 businessId 누락");

    // [PERM-CONTRACT-02 · J01] 대상 계약 사업장 관계 + canManageContract.
    const {bizData: assertedBizData} = await authorizeBusiness(callerUid, businessId,
      {perm: "canManageContract"});
    const businessName = (assertedBizData?.["name"] as string | undefined) ?? "";

    // 2. applicationIds 수집 (applicationIds[] 우선, 레거시 applicationId 단건 폴백)
    const applicationIds: string[] = Array.isArray(preData["applicationIds"])
      ? (preData["applicationIds"] as string[])
      : (preData["applicationId"] ? [preData["applicationId"] as string] : []);

    // 3. canonical atomic lifecycle — callableVoidContract와 동일 helper
    const result = await voidContractAtomicLifecycle({
      contractId, callerUid, businessId, businessName, workerId, applicationIds, voidReason,
    });

    if (result.alreadyVoided) return {alreadyVoided: true};

    // [R8-P3B.1 §13] 무효화가 실제로 커밋된 경우에만 알린다.
    try {
      await srvNotifyContractVoided({
        contractId,
        businessId: result.businessId ?? businessId,
        businessName: result.businessName ?? businessName,
        workerId: result.workerId ?? workerId,
      });
    } catch (e) {
      console.error(
        "⚠️ [voidContractWithApplications] 무효화 알림 실패 (무효화는 완료됨):", e);
    }

    return {success: true, workerId: result.workerId, businessName: result.businessName, businessId: result.businessId, applicationIds: result.applicationIds};
  }
);

/**
 * [R8-P3B.1] 계약서 무효 처리 알림 — 근로자 본인에게.
 *
 *   여기도 클라이언트가 CF 응답을 받은 뒤 알림 callable 을 한 번 더 불렀다.
 *   무효화는 근로자가 반드시 알아야 하는 사실인데, 그 통지가 호출자 앱의
 *   생존에 달려 있었다.
 *
 * @param {object} a 무효화된 계약의 사실들
 * @return {Promise<void>} 실패해도 무효화 자체에는 영향이 없다
 */
async function srvNotifyContractVoided(a: {
  contractId: string;
  businessId: string;
  businessName: string;
  workerId: string;
}): Promise<void> {
  if (!a.workerId) {
    console.error(
      `⚠️ [contractVoided] workerId 없음 — contract=${a.contractId}`);
    return;
  }
  try {
    await srvPersistNotificationWithId(a.workerId, `contract_voided_${a.contractId}_${a.workerId}`, {
      userId: a.workerId,
      type: "contractVoided",
      title: "계약서 무효 처리",
      body: `${a.businessName}의 근로계약서가 무효 처리되었습니다. ` +
        "계약서 목록을 확인해 주세요.",
      data: {
        contractId: a.contractId,
        businessId: a.businessId,
        screen: "userContracts",
      },
      category: "personal",
      isRead: false,
      createdAt: admin.firestore.Timestamp.now(),
    });
  } catch (e) {
    if ((e as {code?: number})?.code === 6) return; // 재시도 — 이미 보냈다
    console.error(
      `⚠️ [contractVoided] 알림 저장 실패 uid=${a.workerId} ` +
      `contract=${a.contractId}:`, e);
  }
}

// ─── callableVoidApplicationContracts ────────────────────────────────────────
// 확정취소 시 연결된 계약서 voided 전환 — assertBizAdmin 서버 교차검증
// [H-CF-2] employment_contracts list rules 미교차검증 보완
// Input:  { applicationId, businessId }
// Output: { voidedCount: number }
export const callableVoidApplicationContracts = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {applicationId, businessId} = request.data as {
      applicationId?: string;
      businessId?: string;
    };
    if (!applicationId || !businessId) {
      throw new HttpsError("invalid-argument", "applicationId와 businessId가 필요합니다.");
    }
    await authorizeBusiness(callerUid, businessId, {perm: "canManageContract"});
    // [PERM-CONTRACT-02] 서브어드민 canManageContract 세부 권한 검증
    // callableFinalizeEmployerSignature [PERM-CONTRACT-01]과 동일 패턴

    const VOID_TARGET = new Set(["pending_employer", "pending_worker", "draft"]);
    const [contractQ1, contractQ2] = await Promise.all([
      db.collection("employment_contracts")
        .where("applicationId", "==", applicationId)
        .where("businessId", "==", businessId)
        .get(),
      db.collection("employment_contracts")
        .where("applicationIds", "array-contains", applicationId)
        .where("businessId", "==", businessId)
        .get(),
    ]);

    const toVoid = new Map<string, FirebaseFirestore.DocumentReference>();
    for (const doc of contractQ1.docs) {
      if (VOID_TARGET.has(doc.data()["status"] as string)) toVoid.set(doc.id, doc.ref);
    }
    for (const doc of contractQ2.docs) {
      if (!toVoid.has(doc.id) && VOID_TARGET.has(doc.data()["status"] as string)) {
        toVoid.set(doc.id, doc.ref);
      }
    }

    if (toVoid.size === 0) return {voidedCount: 0};

    const batch = db.batch();
    for (const ref of toVoid.values()) {
      batch.update(ref, {
        status: "voided",
        contractVoidedAt: admin.firestore.FieldValue.serverTimestamp(),
        voidReason: "CONFIRMATION_CANCELED",
      });
    }
    await batch.commit();
    return {voidedCount: toVoid.size};
  }
);
