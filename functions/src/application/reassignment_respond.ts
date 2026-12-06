// application/reassignment_respond.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-04 S2-분할 · application/reassignment.ts 에서 나눔).
import {HttpsError} from "firebase-functions/v2/https";
import {ENDED_OR_EXPIRED_APPLICATION_STATUSES} from "../common/statuses";
import * as admin from "firebase-admin";
import {cr4ConsentInheritance, cr4LineageBlock} from "../consent_r4";
import {
  srvFindRelationApplications,
  srvNextActivationGeneration,
  srvResolveApplicantName,
  srvResolveCommitmentConsentVersion,
} from "./shared";
import {srvApplySeatCommitOverlap, srvCollectSeatCommitOverlap} from "../common/application";
import {
  srvActualWorkAttendanceRefs,
  srvActualWorkReasonOf,
} from "../common/attendance";
import {requireAuth, authorizeBusiness} from "../common/guard";
import {ARCHIVE_NEW_WORK_MESSAGE, srvAssertBizOpenInTx} from "../common/business";
import {onCall} from "../common/callable";
import {SUPPORTED_DOCUMENT_ACCESS_CONSENT_VERSIONS} from "../common/consent";
import {db} from "../common/firebase";
import {BASE_HOURLY_AUTO} from "../common/payroll";
import {srvIsForeignIdentity} from "../common/tax_identity";
import {getWorkDetailCount} from "../common/to_counters";
import {
  CR_PROPOSAL_COL,
  CR_LOCK_COL,
  CR_TYPE,
  CR_PROPOSED,
  CR_ACCEPTED,
  CR_DECLINED,
  CR_CANCELED_BY_MANAGER,
  CR_SUPERSEDED,
  CR_EXPIRED,
  CR_LIVE_CONTRACT_STATUSES,
  srvLiveContractRefsFor,
  srvConfirmedReassignSourceBlock,
  srvCrProposalView,
  srvWriteCrNotification,
  srvHandleGetMyConfirmedReassignmentProposals,
} from "./reassignment";

/**
 * 제안을 terminal로 정리하고 lock을 푼다.
 * 모든 종료 경로(수락·거절·철회·무효)가 같은 모양을 쓴다.
 *
 * @param {FirebaseFirestore.Transaction} tx 실행 중인 transaction
 * @param {FirebaseFirestore.DocumentReference} proposalRef 제안 문서
 * @param {FirebaseFirestore.DocumentReference} lockRef 유일성 lock 문서
 * @param {object} args 종료 상태·주체·사유
 * @return {void}
 */
function srvCloseCrProposal(
  tx: FirebaseFirestore.Transaction,
  proposalRef: FirebaseFirestore.DocumentReference,
  lockRef: FirebaseFirestore.DocumentReference,
  args: {
    status: string; by: string; action: string; at: admin.firestore.Timestamp;
    reason?: string; resultApplicationId?: string;
  }
): void {
  const patch: Record<string, unknown> = {
    status: args.status,
    decidedAt: args.at,
    history: admin.firestore.FieldValue.arrayUnion({
      status: args.status, at: args.at, by: args.by, action: args.action,
      ...(args.reason ? {reason: args.reason} : {}),
    }),
  };
  if (args.reason) patch.supersededReason = args.reason;
  if (args.resultApplicationId) {
    patch.resultApplicationId = args.resultApplicationId;
  }
  tx.update(proposalRef, patch);
  tx.set(lockRef, {activeProposalId: null, updatedAt: args.at}, {merge: true});
}

// ── callableAcceptConfirmedReassignment ─────────────────────────────────────
// 근로자가 업무 변경을 수락한다. 이 호출이 성공한 순간에만 A가 풀리고 B가 선다.
//
// Input : { proposalId, documentAccessConsentGiven,
//           documentAccessConsentVersion }
// Output: { success, targetApplicationId }
export const callableAcceptConfirmedReassignment = onCall(
  {region: "asia-northeast3", enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const callerUid = requireAuth(request);
    const {
      proposalId,
      documentAccessConsentGiven: crDocConsentRaw,
      documentAccessConsentVersion: crDocVersionRaw,
    } = request.data as {
      proposalId?: string;
      documentAccessConsentGiven?: boolean;
      documentAccessConsentVersion?: string;
    };
    if (!proposalId || typeof proposalId !== "string") {
      throw new HttpsError("invalid-argument", "proposalId가 필요합니다.");
    }
    const crDocConsent = crDocConsentRaw === true;
    // [CONSENT-R4] 두 방식을 나눈다 — 같은 payload 로 승계와 새 명시 동의를 섞지 않는다.
    //   INHERIT : 첫 호출. 원 근무(A)의 저장 동의를 승계할 수 있으면 승계, 아니면
    //             CONSENT_REQUIRED(트랜잭션 쓰기 0 · 알림 0 · 제안/lock 그대로).
    //   EXPLICIT: CONSENT_REQUIRED 를 받은 시트가 v4 카드를 보여준 뒤의 재호출 — 새 명시 동의.
    //   방식이 없으면(구 앱·변조) 판본과 무관하게 거절한다. consentShown 은 UI 경로 표시일 뿐
    //   고지 증거가 아니다 — 서버는 프로토콜 정합으로만 본다.
    const crExtra = request.data as {consentMode?: unknown; consentShown?: unknown};
    const crConsentMode = crExtra.consentMode;
    if (crConsentMode !== "INHERIT" && crConsentMode !== "EXPLICIT") {
      throw new HttpsError("invalid-argument",
        "서류 열람 동의 방식이 확인되지 않았습니다. 앱을 최신 버전으로 업데이트해주세요.",
        {code: "CONSENT_MODE_MISSING"});
    }
    // [r4c · PP-R4B-INHERIT] INHERIT 에는 명시 동의 전용 키가 **존재하는 것 자체**를 혼합 요청으로 본다
    //   (값이 true/false/null/undefined 이든) — 읽기 전 거절 · 쓰기 0 · 알림 0. 정상 UI/service 는 키를 생략한다.
    const crHasKey = (k: string) =>
      request.data !== null && typeof request.data === "object" &&
      Object.prototype.hasOwnProperty.call(request.data, k);
    if (crConsentMode === "INHERIT" &&
        (crHasKey("documentAccessConsentGiven") || crHasKey("documentAccessConsentVersion") ||
         crHasKey("consentShown"))) {
      throw new HttpsError("invalid-argument",
        "변경 수락 요청 형식이 올바르지 않습니다.",
        {code: "CONSENT_MODE_PAYLOAD_MISMATCH"});
    }
    if (crConsentMode === "EXPLICIT" && crExtra.consentShown !== true) {
      throw new HttpsError("invalid-argument",
        "변경 수락 요청 형식이 올바르지 않습니다.",
        {code: "CONSENT_NOT_SHOWN"});
    }
    // [DOC-S1A.3] 재배치 명시 동의도 확정 관계를 만든다 — 같은 규칙(일반 판본 v4 만).
    const crConsentVersion = crConsentMode === "EXPLICIT" ?
      srvResolveCommitmentConsentVersion(crDocVersionRaw, crDocConsent) : null;

    const acProposalRef = db.collection(CR_PROPOSAL_COL).doc(proposalId);
    const acProposalSnap = await acProposalRef.get();
    if (!acProposalSnap.exists) {
      throw new HttpsError("not-found", "변경 제안을 찾을 수 없습니다.");
    }
    const acP = acProposalSnap.data()!;
    if ((acP.uid as string | undefined) !== callerUid) {
      throw new HttpsError("permission-denied", "본인의 제안만 수락할 수 있습니다.");
    }
    if ((acP.type as string | undefined) !== CR_TYPE) {
      throw new HttpsError("failed-precondition", "지원하지 않는 제안 유형입니다.");
    }
    const acStatus = (acP.status as string | undefined) ?? "";
    if (acStatus === CR_ACCEPTED) {
      return {
        success: true, alreadyAccepted: true,
        targetApplicationId:
          (acP.resultApplicationId as string | undefined) ?? null,
      };
    }
    if (acStatus !== CR_PROPOSED) {
      throw new HttpsError(
        "failed-precondition", "이미 종료된 제안입니다.");
    }

    const acSourceId = acP.sourceApplicationId as string;
    const acToId = acP.targetToId as string;
    const acSlotId = acP.targetSlotId as string;
    const acWdId = acP.targetWdId as string;
    const acBizId = acP.businessId as string;
    const acTargetAppId = acP.targetApplicationId as string;
    const acTargetPromise =
      (acP.targetPromiseSnapshot ?? {}) as Record<string, unknown>;

    const acSrcRef = db.collection("applications").doc(acSourceId);
    const acTargetRef = db.collection("applications").doc(acTargetAppId);
    const acLockRef = db.collection(CR_LOCK_COL).doc(acSourceId);
    const acToRef = db.collection("tos").doc(acToId);
    const acSlotRef = acToRef.collection("slots").doc(acSlotId);

    // 트랜잭션 안에서는 쿼리를 쓸 수 없다 — 읽을 문서 ref를 미리 모은다.
    const acSrcPre = await acSrcRef.get();
    const acSrcPreData = acSrcPre.data();
    if (!acSrcPre.exists || !acSrcPreData) {
      throw new HttpsError("failed-precondition", "기존 근무를 찾을 수 없습니다.");
    }
    const acWorkRefs =
      await srvActualWorkAttendanceRefs(acSourceId, acSrcPreData);
    const acContractRefs = await srvLiveContractRefsFor(acSourceId, acBizId);
    // 같은 업무에 다른 discriminator로 저장된 관계 (R5.3C.1과 같은 이유)
    const acAltRelated = await srvFindRelationApplications(
      callerUid, acToId, acSlotId, acWdId, acTargetAppId);
    const acAltRef = acAltRelated.length > 0 ? acAltRelated[0].ref : null;

    const acNow = admin.firestore.Timestamp.now();
    const CR_REUSABLE_TARGET = ENDED_OR_EXPIRED_APPLICATION_STATUSES;

    /**
     * 트랜잭션 결과. 수락이 성립하지 못한 경우에도 **제안은 정리한다** —
     * PROPOSED로 남겨 두면 근로자에게 계속 누를 수 있는 버튼으로 보인다.
     * 정리 write가 커밋돼야 하므로 throw하지 않고 결과로 돌려준 뒤
     * 트랜잭션 밖에서 판단한다.
     */
    type AcOutcome =
      | {ok: true}
      | {ok: false; code: string; message: string; consentReason?: string};

    const acResult: AcOutcome = await db.runTransaction(async (tx) => {
      // ── READS ─────────────────────────────────────────────────────────
      // [ARCHIVE-WRITER-FENCE] 재배치 수락은 새 업무 단위에 CONFIRMED 를 만든다 — 같은 사업장 문서로 막는다.
      await srvAssertBizOpenInTx(tx, acBizId, ARCHIVE_NEW_WORK_MESSAGE);
      const [freshP, freshSrc, freshTarget, freshTo, freshSlot, freshUser] =
        await Promise.all([
          tx.get(acProposalRef), tx.get(acSrcRef), tx.get(acTargetRef),
          tx.get(acToRef), tx.get(acSlotRef),
          tx.get(db.collection("users").doc(callerUid)),
        ]);
      const freshAlt = acAltRef ? await tx.get(acAltRef) : null;
      const freshContracts = acContractRefs.length > 0 ?
        await Promise.all(acContractRefs.map((r) => tx.get(r))) : [];

      // 제안 자체 — accept ‖ cancel/decline은 여기서 갈린다.
      if (!freshP.exists) {
        throw new HttpsError("not-found", "변경 제안을 찾을 수 없습니다.");
      }
      const p = freshP.data()!;
      if ((p.status as string | undefined) !== CR_PROPOSED) {
        throw new HttpsError("failed-precondition", "이미 종료된 제안입니다.");
      }
      // 유효기간 — 시간 경과를 여기서 **명시적으로** 상태로 바꾼다.
      const pExpires = p.expiresAt as admin.firestore.Timestamp | undefined;
      if (pExpires && pExpires.toMillis() <= acNow.toMillis()) {
        srvCloseCrProposal(tx, acProposalRef, acLockRef, {
          status: CR_EXPIRED, by: callerUid,
          action: "EXPIRED_AT_ACCEPT", at: acNow,
        });
        return {ok: false, code: "EXPIRED",
          message: "변경 가능 시간이 지나 기존 근무가 유지됩니다."};
      }

      // ── source A ──────────────────────────────────────────────────────
      if (!freshSrc.exists) {
        srvCloseCrProposal(tx, acProposalRef, acLockRef, {
          status: CR_SUPERSEDED, by: callerUid, action: "SOURCE_GONE",
          at: acNow, reason: "SOURCE_GONE"});
        return {ok: false, code: "SOURCE_GONE",
          message: "기존 근무 정보를 찾을 수 없습니다."};
      }
      const srcData = freshSrc.data()!;
      const srcBlock = srvConfirmedReassignSourceBlock(srcData);
      if (srcBlock) {
        // [PART P] source가 다른 경로로 끝났다 — 두 terminal 사유를 섞지 않는다.
        srvCloseCrProposal(tx, acProposalRef, acLockRef, {
          status: CR_SUPERSEDED, by: callerUid, action: "SOURCE_CHANGED",
          at: acNow, reason: "SOURCE_NOT_ELIGIBLE"});
        return {ok: false, code: "SOURCE_CHANGED", message: srcBlock};
      }

      // [PART Q] 근무가 시작됐으면 check-in이 이긴다 — R5.3E.1과 같은 판정.
      for (const wr of acWorkRefs) {
        const ws = await tx.get(wr);
        if (!ws.exists) continue;
        if (srvActualWorkReasonOf(ws.data())) {
          srvCloseCrProposal(tx, acProposalRef, acLockRef, {
            status: CR_SUPERSEDED, by: callerUid, action: "WORK_STARTED",
            at: acNow, reason: "ACTUAL_WORK_STARTED"});
          return {ok: false, code: "WORK_STARTED",
            message: "이미 근무가 시작되어 기존 근무가 유지됩니다."};
        }
      }

      // [PART B/V7] 계약이 생겼으면 V1 범위를 벗어난다.
      for (const cs of freshContracts) {
        if (!cs.exists) continue;
        if (CR_LIVE_CONTRACT_STATUSES.includes(
          (cs.data()?.["status"] as string | undefined) ?? "")) {
          srvCloseCrProposal(tx, acProposalRef, acLockRef, {
            status: CR_SUPERSEDED, by: callerUid, action: "CONTRACT_ISSUED",
            at: acNow, reason: "CONTRACT_ISSUED"});
          return {ok: false, code: "CONTRACT_ISSUED",
            message: "근로계약서가 발행되어 기존 근무가 유지됩니다."};
        }
      }

      // ── 근로자 자격 — 확정과 같은 문턱을 다시 넘는다 ───────────────────
      if (!freshUser.exists) {
        throw new HttpsError("not-found", "사용자 정보를 찾을 수 없습니다.");
      }
      const u = freshUser.data() ?? {};
      if ((u.accountStatus as string | undefined) !== "active") {
        throw new HttpsError("failed-precondition", "비활성 계정으로는 수락할 수 없습니다.");
      }
      if (u.isBlacklisted === true) {
        throw new HttpsError("permission-denied", "계정이 제한되어 수락할 수 없습니다.");
      }
      const uRestricted =
        u.restrictedUntil as admin.firestore.Timestamp | undefined;
      if (uRestricted && uRestricted.toDate() > new Date()) {
        throw new HttpsError("failed-precondition", "현재 제재 중에는 수락할 수 없습니다.");
      }
      // [PII-DOC-R1.1] 지원·초대 수락과 같은 canonical predicate.
      if (!srvIsForeignIdentity(u) && !u.passVerifiedAt) {
        throw new HttpsError("failed-precondition", "본인인증 후 수락할 수 있습니다.");
      }
      if (u.isIdVerified !== true) {
        throw new HttpsError("failed-precondition", "신분증 인증 후 수락할 수 있습니다.");
      }
      // [ALFIT-AUTH-KAKAO-ONBOARDING.1 · 판정278 §3] 서류 분류 전(unknown) 방어선 — 정상 흐름에서는
      //   신분증 등록이 분류를 정하므로 도달 0. 새 국적 업무 gate 가 아니라 미분류를 내국인으로 접지 않는 장치.
      if (u["nationalityStatus"] === "unknown") {
        throw new HttpsError("failed-precondition",
          "NATIONALITY_UNCONFIRMED 신분증 또는 외국인등록증을 먼저 등록해 주세요.",
          {reason: "NATIONALITY_UNCONFIRMED"});
      }
      // [PII-DOC-R1.5.3] 계좌·통장사본 요구를 여기서 제거했다.
      //   (bankName / accountNumber / accountHolder / bankbookImagePath)
      //
      //   재배치 수락은 이미 성립한 약속을 옮기는 일이다. 지원·확정·초대
      //   수락이 모두 지급과 무관해진 뒤에도 이 문턱만 남아 있어서, 계좌
      //   없이 확정된 근로자가 관리자의 변경 제안에 응할 수 없었다.
      //   되돌릴 수 없는 것은 A 좌석을 내놓는 일이지 지급 준비가 아니다.
      //   지급 준비는 R1.6이 지급 직전에 본다.
      // [CONSENT-R4] 계보 — 서버가 저장한 제안 값과 지금 원 근무(A)가 같은 관계인가
      //   (sourceApplicationId·uid·businessId·toId·slotId·sourceWdId·workDate).
      //   불일치는 동의 문제가 아니다. 쓰기 0 오류로 끝낸다(제안·lock 그대로, 알림 없음).
      {
        const crLineage = cr4LineageBlock(p, srcData, callerUid, acSourceId);
        if (crLineage) {
          throw new HttpsError("failed-precondition",
            "변경 제안과 기존 근무 정보가 맞지 않습니다.",
            {code: "REASSIGN_LINEAGE_MISMATCH", reason: crLineage});
        }
      }
      // EXPLICIT 의 미동의는 위 resolver 가 이미 거절했다 — 이중 방어로 남긴다.
      if (crConsentMode === "EXPLICIT" && !crDocConsent) {
        throw new HttpsError(
          "invalid-argument",
          "소득신고·급여처리 목적 서류 접근에 동의해야 변경을 수락할 수 있습니다."
        );
      }

      // ── target B — 공고·슬롯·업무·정원 fresh recheck ───────────────────
      const unavailable = (action: string, reason: string) => {
        srvCloseCrProposal(tx, acProposalRef, acLockRef, {
          status: CR_SUPERSEDED, by: callerUid, action, at: acNow, reason});
        return {ok: false as const, code: "TARGET_UNAVAILABLE",
          message: "현재 변경할 자리가 없어 기존 근무가 유지됩니다."};
      };
      if (!freshTo.exists) {
        return unavailable("TARGET_TO_GONE", "TARGET_TO_GONE");
      }
      const toData = freshTo.data() ?? {};
      if (toData.isDeleted === true ||
          ["CLOSED", "POSTING_EXPIRED", "DELETED"]
            .includes((toData.status as string | undefined) ?? "")) {
        return unavailable("TARGET_TO_CLOSED", "TARGET_TO_CLOSED");
      }
      if (!freshSlot.exists) {
        return unavailable("TARGET_SLOT_GONE", "TARGET_SLOT_GONE");
      }
      const slotData = freshSlot.data() ?? {};
      if (slotData.isManualClosed === true || slotData.status === "closed") {
        return unavailable("TARGET_SLOT_CLOSED", "TARGET_SLOT_CLOSED");
      }
      const wdList =
        (slotData.workDetails as Record<string, unknown>[] | undefined) ?? [];
      const targetWd = wdList.find((w) => w["wdId"] === acWdId);
      if (!targetWd) return unavailable("TARGET_WD_GONE", "TARGET_WD_GONE");
      if (targetWd["isManualClosed"] === true || targetWd["closedAt"] != null) {
        return unavailable("TARGET_WD_CLOSED", "TARGET_WD_CLOSED");
      }
      // [PART O] 정원은 지금 값으로 다시 본다.
      //   A는 다른 wdId의 자리를 들고 있으므로 B의 정원에는 포함되지 않는다.
      const wdCount = getWorkDetailCount(
        slotData as Record<string, unknown>, targetWd);
      const wdRequired = (targetWd["requiredCount"] as number | undefined) ?? 0;
      if (wdRequired > 0 && wdCount.confirmedCount >= wdRequired) {
        return unavailable("TARGET_FULL", "TARGET_FULL");
      }

      // 관계 유일성 — B 자리에 살아 있는 관계가 생겼으면 만들지 않는다.
      for (const snap of [freshTarget, freshAlt]) {
        if (!snap || !snap.exists) continue;
        const s = (snap.data()?.status as string | undefined) ?? "";
        if (!CR_REUSABLE_TARGET.includes(s)) {
          return unavailable(
            "TARGET_RELATION_EXISTS", "TARGET_RELATION_EXISTS");
        }
      }

      // ── 겹침 — A만 제외한다 ────────────────────────────────────────────
      //   제외 대상은 서버가 읽은 proposal의 sourceApplicationId 하나다.
      const targetFd: FirebaseFirestore.DocumentData = {
        startTime: acTargetPromise["startTime"],
        endTime: acTargetPromise["endTime"],
        businessName: (p.businessName as string | undefined) ?? "",
        workDate: srcData.workDate,
      };
      const overlapPlan = await srvCollectSeatCommitOverlap(tx, {
        applicantUid: callerUid,
        applicationId: acTargetAppId,
        fd: targetFd,
        excludeCommittedId: acSourceId,
      });

      // ── [CONSENT-R4] 동의 — 모든 대상·정원·관계·겹침 판정 **뒤**, 첫 쓰기 **앞** ──
      //   대상 불가를 동의 결손으로 잘못 분류하지 않는다(그 경우는 위에서 terminal 로 끝났다).
      //   CONSENT_REQUIRED 는 쓰기 0 으로 돌아간다 — proposal·lock(activeProposalId)·A·B·
      //   좌석·카운터·동의가 모두 그대로이고, 트랜잭션 밖에서 알림도 보내지 않는다.
      let crConsentFields: Record<string, unknown>;
      if (crConsentMode === "INHERIT") {
        const inh = cr4ConsentInheritance(srcData, acNow.toMillis(),
          SUPPORTED_DOCUMENT_ACCESS_CONSENT_VERSIONS, CR_TYPE);
        if (!inh.ok) {
          return {ok: false as const, code: "CONSENT_REQUIRED",
            message: "변경을 수락하려면 서류 열람 동의가 필요합니다.",
            consentReason: inh.detail ? `${inh.reason}:${inh.detail}` : inh.reason};
        }
        // 원 동의 Given/Version/At 을 그대로 — 재배치 수락 시각은 confirmedAt·history 에만.
        crConsentFields = {
          ...inh.fields,
          documentAccessConsentInheritedFrom: acSourceId,
          documentAccessConsentSource: "REASSIGN_INHERITED",
        };
      } else {
        crConsentFields = {
          documentAccessConsentGiven: true,
          documentAccessConsentAt: acNow,
          idCardConsentGiven: true,
          idCardConsentAt: acNow,
          ...(crConsentVersion !== null ?
            {documentAccessConsentVersion: crConsentVersion} : {}),
          documentAccessConsentSource: "REASSIGN_EXPLICIT",
        };
      }

      // ── WRITES ────────────────────────────────────────────────────────
      srvApplySeatCommitOverlap(tx, overlapPlan,
        {applicationId: acTargetAppId, nowTs: acNow});

      // A 종료 — 근로자가 마음을 바꾼 것이 아니다.
      //   reliability 패널티 없음. 화면 문구는 '다른 업무로 변경 확정'이고,
      //   그 판정 근거가 cancelReason 하나다(R5.3B와 같은 계열, 다른 값).
      tx.update(acSrcRef, {
        status: "AUTO_CANCELED",
        canceledAt: acNow,
        cancelReason: "CONFIRMED_REASSIGNMENT_ACCEPTED",
        staffingReleasedAt: acNow,
        staffingReleaseReason: "CONFIRMED_REASSIGNMENT",
        reassignedToApplicationId: acTargetAppId,
        reassignedAt: acNow,
        reassignmentProposalId: proposalId,
        confirmedDecrementedAt: acNow,
        statusHistory: admin.firestore.FieldValue.arrayUnion({
          status: "AUTO_CANCELED", at: acNow, by: "SYSTEM",
          action: "CONFIRMED_REASSIGNMENT_ACCEPTED",
          reason: "CONFIRMED_REASSIGNMENT_ACCEPTED",
          reassignedToApplicationId: acTargetAppId,
          proposalId,
        }),
      });

      // B 생성 — 약속은 proposal에 얼려둔 것 그대로다.
      //   근로자가 본 조건과 저장되는 조건이 같아야 한다. 여기서 공고를
      //   다시 읽어 값을 만들면 그 사이 공고가 바뀐 만큼 약속이 달라진다.
      const bDoc: Record<string, unknown> = {
        toId: acToId,
        businessId: acBizId,
        businessName: (p.businessName as string | undefined) ?? "",
        toTitle: (p.toTitle as string | undefined) ?? "",
        uid: callerUid,
        applicantName: (srcData.applicantName as string | undefined) ??
          await srvResolveApplicantName(srcData, callerUid),
        status: "CONFIRMED",
        type: "short",
        slotId: acSlotId,
        wdId: acWdId,
        workDetailId: acWdId,
        selectedWorkType: acTargetPromise["workType"],
        startTime: acTargetPromise["startTime"],
        endTime: acTargetPromise["endTime"],
        workDate: srcData.workDate,
        ...(acTargetPromise["wage"] != null ?
          {wage: acTargetPromise["wage"]} : {}),
        ...(acTargetPromise["wageType"] != null ?
          {wageType: acTargetPromise["wageType"]} : {}),
        ...(acTargetPromise["baseHourlyWage"] != null ?
          {baseHourlyWage: acTargetPromise["baseHourlyWage"]} : {}),
        baseHourlyWageMode:
          acTargetPromise["baseHourlyWageMode"] ?? BASE_HOURLY_AUTO,
        breakMinutes: acTargetPromise["breakMinutes"] ?? 0,
        nightAllowanceApplied: acTargetPromise["nightAllowanceApplied"] ?? true,
        nightIncluded: acTargetPromise["nightIncluded"] ?? false,
        ...(acTargetPromise["taxDeductionType"] != null ?
          {taxDeductionType: acTargetPromise["taxDeductionType"]} : {}),
        // [R7-PAYROLL-POLICY.4] 근태 기준은 **원래 약속(A)의 것을 그대로**
        //   물려받는다. 재배치는 업무를 바꾸는 것이고 급여 계산 기준을
        //   다시 정하는 일이 아니다. 여기서 사업장 현재 설정을 읽으면 이미
        //   성립한 약속의 계산 기준이 재배치를 계기로 바뀐다.
        //   A 에 없으면(이 배포 이전 약속) B 에도 없다 — A 와 같은 상태를
        //   유지한다. 없는 것을 새로 만들어 조건을 바꾸지 않는다.
        ...(srcData["attendancePolicySnapshot"] != null ?
          {attendancePolicySnapshot: srcData["attendancePolicySnapshot"]} : {}),
        // [R7-PAYROLL-POLICY.4A] 확인 기록도 함께 물려받는다.
        //
        //   근로자에게 제시한 변경은 **업무·시간·임금**이다(제안 시트가 그
        //   세 항목만 변경으로 표시하고 나머지는 그대로라고 말한다). 근태
        //   기준은 바뀌지 않으므로, A 를 확인한 그 기록이 B 의 확인이다.
        //   여기서 새로 확인 기록을 만들면 바뀌지도 않은 조건에 대해 새
        //   채택 행위가 있었던 것처럼 된다.
        ...(srcData["attendancePolicyAcknowledgement"] != null ? {
          attendancePolicyAcknowledgement:
            srcData["attendancePolicyAcknowledgement"],
        } : {}),
        appliedAt: acNow,
        confirmedAt: acNow,
        invitedBy: p.createdBy,
        // 이 관계가 어디서 왔는지 — 서버가 적고 서버만 읽는다.
        offerKind: CR_TYPE,
        reassignmentProposalId: proposalId,
        sourceApplicationId: acSourceId,
        sourceWdId: (p.sourceWdId as string | undefined) ?? null,
        sourceWorkType: (p.sourceWorkType as string | undefined) ?? null,
        compensationOption: p.compensationOption,
        compensationSource: p.compensationSource,
        baseCompensationSnapshotAtOffer: p.baseCompensationSnapshotAtProposal,
        offeredCompensationSnapshot: acTargetPromise,
        // [CONSENT-R4] 승계(A 원값 + 계보) 또는 새 명시 동의(v4 · 이번 시각) — 위에서 정했다.
        ...crConsentFields,
        statusHistory: [{
          status: "CONFIRMED", at: acNow, by: callerUid,
          action: "CONFIRMED_REASSIGNMENT_ACCEPTED",
          proposalId, sourceApplicationId: acSourceId,
        }],
      };
      // [R7-APPLICATION-LIFECYCLE.1E.1] B 자리도 재사용 가능한 관계 문서를
      //   덮어쓴다(`CR_REUSABLE_TARGET`). 세대를 이어 올려야 그 뒤의 자동취소
      //   사건 id 가 과거 것과 겹치지 않는다.
      bDoc["activationGeneration"] = srvNextActivationGeneration(freshTarget);
      tx.set(acTargetRef, bDoc);

      // 카운터 — A의 자리가 B로 옮겨간다.
      //   집계(totalConfirmed / slot.confirmedCount)는 -1 +1로 순증 0이라
      //   쓰지 않는다. workDetailCounts는 어디서도 재계산되지 않는
      //   canonical counter이므로 여기서 직접 옮긴다.
      const srcWdIdForCount = srcData.wdId as string | undefined;
      const slotUpdate: Record<string, unknown> = {
        [`workDetailCounts.${acWdId}.confirmedCount`]:
          admin.firestore.FieldValue.increment(1),
      };
      if (srcWdIdForCount && srcWdIdForCount !== acWdId) {
        slotUpdate[`workDetailCounts.${srcWdIdForCount}.confirmedCount`] =
          admin.firestore.FieldValue.increment(-1);
      }
      tx.update(acSlotRef, slotUpdate);

      srvCloseCrProposal(tx, acProposalRef, acLockRef, {
        status: CR_ACCEPTED, by: callerUid, action: "ACCEPTED",
        at: acNow, resultApplicationId: acTargetAppId,
      });
      return {ok: true};
    });

    if (!acResult.ok) {
      // [CONSENT-R4] 동의 결손은 terminal 이 아니다 — 트랜잭션은 아무것도 쓰지 않았다.
      //   제안은 열린 채로 남고(lock 그대로) 제안자 알림도 없다. 근로자 시트는
      //   details.code 로 이 경우를 알아보고 v4 카드를 보인 뒤 EXPLICIT 로 다시 부른다.
      if (acResult.code === "CONSENT_REQUIRED") {
        throw new HttpsError("failed-precondition", acResult.message,
          {code: "CONSENT_REQUIRED", reason: acResult.consentReason ?? null});
      }
      // 제안 정리는 위에서 이미 커밋됐다 — 여기서는 결과만 알린다.
      await srvWriteCrNotification(
        (acP.createdBy as string | undefined) ?? "",
        `cr_superseded_${proposalId}`,
        {
          type: "confirmedReassignmentSuperseded",
          title: "업무 변경 제안이 진행되지 못했습니다",
          body: "조건이 변경되어 기존 근무가 그대로 유지됩니다.",
          data: {
            proposalId, sourceApplicationId: acSourceId,
            businessId: acBizId, reasonCode: acResult.code,
            action: "applicationDetail",
          },
        }
      ).catch(() => undefined);
      throw new HttpsError("failed-precondition", acResult.message);
    }

    // ── POST_COMMIT_IDEMPOTENT_RECONCILABLE ─────────────────────────────
    //   A에 남아 있을 수 있는 미완 계약서를 정리한다. 커밋 직전에 생긴
    //   계약은 트랜잭션 읽기 집합에 없을 수 있다 — 여기서 수렴시킨다.
    //   계약서만 무효화한다(voidContractAtomicLifecycle을 쓰지 않는다 —
    //   그 경로는 Application까지 CANCELED로 만든다).
    try {
      const residual = await srvLiveContractRefsFor(acSourceId, acBizId);
      if (residual.length > 0) {
        const cBatch = db.batch();
        for (const ref of residual) {
          cBatch.update(ref, {
            status: "voided",
            contractVoidedAt: admin.firestore.FieldValue.serverTimestamp(),
            voidReason: "CONFIRMED_REASSIGNMENT_ACCEPTED",
          });
        }
        await cBatch.commit();
        console.info(
          "[confirmedReassignment] 잔여 계약 " +
          `${residual.length}건 voided: src=${acSourceId}`);
      }
    } catch (e) {
      console.warn("[confirmedReassignment] 잔여 계약 정리 실패 (수락은 완료됨):", e);
    }

    // 관리자 알림
    const acAcceptorName =
      await srvResolveApplicantName(acSrcPreData, callerUid);
    await srvWriteCrNotification(
      (acP.createdBy as string | undefined) ?? "",
      `cr_accepted_${proposalId}`,
      {
        type: "confirmedReassignmentAccepted",
        title: "업무 변경을 수락했습니다",
        body: `${acAcceptorName}님이 ` +
          "제안한 업무로 변경을 수락했습니다.",
        data: {
          proposalId, applicationId: acTargetAppId,
          sourceApplicationId: acSourceId, businessId: acBizId,
          toId: acToId, slotId: acSlotId, wdId: acWdId,
          action: "applicationDetail",
        },
      }
    ).catch(() => undefined);

    // [PII-B4-R1] 신분증 grant 제거 — 재배치도 확정과 같다.
    //   기존 약속을 옮기는 일이 신분증 열람 사유가 되지 않는다.

    return {success: true, targetApplicationId: acTargetAppId};
  }
);

// ── callableDeclineConfirmedReassignment ────────────────────────────────────
// 근로자가 '기존 조건 유지'를 고른다. A는 아무것도 바뀌지 않는다.
export const callableDeclineConfirmedReassignment = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {proposalId} = request.data as {proposalId?: string};
    if (!proposalId || typeof proposalId !== "string") {
      throw new HttpsError("invalid-argument", "proposalId가 필요합니다.");
    }
    const dcRef = db.collection(CR_PROPOSAL_COL).doc(proposalId);
    const dcSnap = await dcRef.get();
    if (!dcSnap.exists) throw new HttpsError("not-found", "변경 제안을 찾을 수 없습니다.");
    const dcP = dcSnap.data()!;
    if ((dcP.uid as string | undefined) !== callerUid) {
      throw new HttpsError("permission-denied", "본인의 제안만 처리할 수 있습니다.");
    }
    const dcSourceId = dcP.sourceApplicationId as string;
    const dcLockRef = db.collection(CR_LOCK_COL).doc(dcSourceId);
    const dcNow = admin.firestore.Timestamp.now();

    const dcDone = await db.runTransaction(async (tx) => {
      const fresh = await tx.get(dcRef);
      const st = (fresh.data()?.status as string | undefined) ?? "";
      if (st === CR_DECLINED) return false; // 멱등
      if (st !== CR_PROPOSED) {
        throw new HttpsError("failed-precondition", "이미 종료된 제안입니다.");
      }
      srvCloseCrProposal(tx, dcRef, dcLockRef, {
        status: CR_DECLINED, by: callerUid, action: "DECLINED", at: dcNow,
      });
      return true;
    });

    // A는 손대지 않는다 — 확인용으로 다시 읽지도 않는다. 쓴 것이 없기 때문이다.
    if (dcDone) {
      await srvWriteCrNotification(
        (dcP.createdBy as string | undefined) ?? "",
        `cr_declined_${proposalId}`,
        {
          type: "confirmedReassignmentDeclined",
          title: "업무 변경 제안이 거절됐습니다",
          body: "근로자가 기존 근무 조건을 유지하기로 했습니다.",
          data: {
            proposalId, applicationId: dcSourceId,
            sourceApplicationId: dcSourceId,
            businessId: dcP.businessId, action: "applicationDetail",
          },
        }
      ).catch(() => undefined);
    }
    return {success: true};
  }
);

// ── callableCancelConfirmedReassignment ─────────────────────────────────────
// 관리자가 PROPOSED 상태의 제안을 철회한다.
export const callableCancelConfirmedReassignment = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {proposalId} = request.data as {proposalId?: string};
    if (!proposalId || typeof proposalId !== "string") {
      throw new HttpsError("invalid-argument", "proposalId가 필요합니다.");
    }
    const ccRef = db.collection(CR_PROPOSAL_COL).doc(proposalId);
    const ccSnap = await ccRef.get();
    if (!ccSnap.exists) throw new HttpsError("not-found", "변경 제안을 찾을 수 없습니다.");
    const ccP = ccSnap.data()!;
    const ccBizId = ccP.businessId as string;
    await authorizeBusiness(callerUid, ccBizId, {perm: "canManageTo", deniedMessage: "제안을 철회할 권한이 없습니다."});
    const ccSourceId = ccP.sourceApplicationId as string;
    const ccLockRef = db.collection(CR_LOCK_COL).doc(ccSourceId);
    const ccNow = admin.firestore.Timestamp.now();

    const ccDone = await db.runTransaction(async (tx) => {
      const fresh = await tx.get(ccRef);
      const st = (fresh.data()?.status as string | undefined) ?? "";
      if (st === CR_CANCELED_BY_MANAGER) return false; // 멱등
      if (st !== CR_PROPOSED) {
        // accept가 먼저 커밋됐다면 여기서 진다 — 되돌리지 않는다.
        throw new HttpsError("failed-precondition", "이미 종료된 제안입니다.");
      }
      srvCloseCrProposal(tx, ccRef, ccLockRef, {
        status: CR_CANCELED_BY_MANAGER, by: callerUid,
        action: "CANCELED_BY_MANAGER", at: ccNow,
      });
      return true;
    });

    if (ccDone) {
      await srvWriteCrNotification(
        (ccP.uid as string | undefined) ?? "",
        `cr_canceled_${proposalId}`,
        {
          type: "confirmedReassignmentCanceled",
          title: "업무 변경 제안이 철회됐습니다",
          body: "기존 근무가 그대로 유지됩니다.",
          data: {
            proposalId, applicationId: ccSourceId,
            sourceApplicationId: ccSourceId,
            businessId: ccBizId, action: "mySchedule",
          },
        }
      ).catch(() => undefined);
    }
    return {success: true};
  }
);

// ── 조회 ────────────────────────────────────────────────────────────────────
// 목록은 CF를 거친다 — list 쿼리를 클라이언트에 열지 않는다(Charter).

export const callableGetMyConfirmedReassignmentProposals = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  srvHandleGetMyConfirmedReassignmentProposals
);

export const callableGetConfirmedReassignmentProposalsByBiz = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {businessId, includeTerminal} = request.data as {
      businessId?: string; includeTerminal?: boolean;
    };
    if (!businessId) {
      throw new HttpsError("invalid-argument", "businessId가 필요합니다.");
    }
    // [M-32 · 판정302 §3 · 12-05] 관계 + 목적 capability(SubAdmin 은 권한 플래그까지) — assertBizAdmin 은 멤버십만 봤다.
    await authorizeBusiness(callerUid, businessId, {
      anyPerm: ["canManageTo", "canManageWorkers"],
      deniedMessage: "재배치 제안을 볼 권한이 없습니다.",
    });
    let q: admin.firestore.Query = db.collection(CR_PROPOSAL_COL)
      .where("businessId", "==", businessId);
    if (includeTerminal !== true) q = q.where("status", "==", CR_PROPOSED);
    const snap = await q.limit(200).get();
    return {proposals: snap.docs.map((d) => srvCrProposalView(d.id, d.data()))};
  }
);
