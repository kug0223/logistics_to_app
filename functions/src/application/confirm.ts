// application/confirm.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {HttpsError} from "firebase-functions/v2/https";
import {Timestamp} from "firebase-admin/firestore";
import * as admin from "firebase-admin";
import {
  srvAssertAppPromiseMinWageInTx52,
  srvBuildMatchingProvenance,
  srvProbeLegacyIdCardObject,
  srvResolveMatchingReadiness,
  srvWithLegacyIdCardObject,
} from "./shared";
import {srvApplySeatCommitOverlap, srvCollectSeatCommitOverlap, srvIsLongTermApplication} from "../common/application";
import {
  ARCHIVE_FENCE_MESSAGE,
  srvBizClosedForNewCommitment,
} from "../common/business";
import {
  onCall,
  srvAssertAccountNotFrozenInTx,
  srvAssertNoRestrictionForNewCommitment,
} from "../common/callable";
import {BIZ_DOC_REVIEW_COL, srvBizReviewId} from "../common/documents";
import {serializeFirestoreData} from "../common/errors";
import {db} from "../common/firebase";
import {
  srvAssertCommitmentContractReadyInTx,
  srvAssertCommitmentSeatOpen,
  srvCommitmentPolicySnapshotFields,
} from "./commitment_gates";
import {NOTIF_JOB_COL, srvNotificationJobDoc} from "../common/notify";
import {CONFIRMED_STATUSES, CONFIRMABLE_APPLICATION_STATUSES, CONFIRM_FINALIZE_PENDING_FIELD, REJECTABLE_APPLICATION_STATUSES} from "../common/statuses";
import {getWorkDetailCount, srvResolveAppWdId} from "../common/to_counters";
import {authorizeBusiness, requireAuth} from "../common/guard";
import {kstDayStartMs, kstWall} from "../common/kst";

/**
 * [GATE-IN-TX] 신분증 문턱을 **좌석 트랜잭션 안에서** 다시 본다(승인·확정 공용).
 *
 *   트랜잭션 밖의 문턱만으로는 원자적이지 않다 — 밖에서 본 뒤 근로자가 신분증을
 *   다시 올리면(idDocumentVersion 증가, 검토는 옛 버전) 낡은 검토로 약속이 커밋됐다
 *   (배포본 00013-bat 실핸들러 LOCAL 반례, doc-closeout-20261023/race).
 *   users·검토 문서를 tx 읽기 집합에 넣으므로 커밋 전에 바뀌면 재시도되어 다시 판정한다.
 *   읽기 구역(쓰기 전)에서만 부른다. 반환값은 이 트랜잭션이 본 문서의 근거다.
 */
async function srvReassertMatchingReadinessInTx(
  tx: FirebaseFirestore.Transaction,
  businessId: string,
  workerUid: string
): Promise<Record<string, unknown>> {
  const workerSnap = await tx.get(db.collection("users").doc(workerUid));
  const reviewSnap = await tx.get(
    db.collection(BIZ_DOC_REVIEW_COL).doc(srvBizReviewId(businessId, workerUid)));
  // [DOC-LATE-DELETE.7 · B3] 상태 필드 없는 예전 문서는 지금 객체를 직접 본다.
  const legacy = await srvProbeLegacyIdCardObject(workerSnap.data(), workerUid);
  const readiness = srvResolveMatchingReadiness(
    srvWithLegacyIdCardObject(workerSnap.data(), legacy), reviewSnap.data());
  if (!readiness.ready) {
    throw new HttpsError("failed-precondition",
      readiness.reason ?? "지원자 신분증 확인이 필요합니다.");
  }
  return srvBuildMatchingProvenance(businessId, workerSnap.data(), reviewSnap.data(), readiness);
}

/**
 * [INVITE-WD-1] 정원 검사 대상 업무 — 같은 업무명의 다른 시간대를 고르지 않는다.
 *
 *   확정·승인의 정원 검사는 `wd.workType === selectedWorkType` 첫 일치를 썼다.
 *   같은 슬롯에 같은 업무명의 시간대가 둘이면 다른 시간대의 정원을 보고 통과시켰다
 *   (LOCAL 재현: 초대로 1/1 이 찬 B 를 A 기준 0/1 로 보고 확정 → B 2/1).
 *   정본 `srvResolveAppWdId` 로 대상을 정한다. 옛 스키마 슬롯(wdId 없음)은 예전 그대로.
 *   새 스키마에서 특정하지 못하면 strict 면 거절(첫 일치로 대체하지 않음), 아니면 대상 없음.
 *
 * @param {object} app 지원서 데이터
 * @param {Record<string, unknown>[]} rawWDs 슬롯 workDetails
 * @param {string} selectedWorkType 업무명
 * @param {boolean} strict 특정 못 하면 거절할지
 * @return {Record<string, unknown>[]} 검사 대상(0개 또는 1개)
 */
function srvCapacityTargetWds(
  app: Parameters<typeof srvResolveAppWdId>[0] | undefined,
  rawWDs: Record<string, unknown>[],
  selectedWorkType: string,
  strict: boolean,
): Record<string, unknown>[] {
  const isNew = rawWDs.some(
    (wd) => typeof wd["wdId"] === "string" && (wd["wdId"] as string).length > 0);
  if (!isNew) {
    const legacy = rawWDs.find((wd) => wd["workType"] === selectedWorkType);
    return legacy ? [legacy] : [];
  }
  const r = srvResolveAppWdId(app ?? {}, {wds: rawWDs, isNewSchema: true});
  const t = r.wdId ? rawWDs.find((wd) => wd["wdId"] === r.wdId) : undefined;
  if (t) return [t];
  if (strict) {
    throw new HttpsError(
      "failed-precondition",
      "지원한 업무를 이 날짜 공고에서 특정할 수 없어 정원을 확인하지 못했습니다.",
      {code: "WORK_DETAIL_UNRESOLVED"},
    );
  }
  return [];
}

// ─── 3c. callableGetPendingApplicationsForReview ─────────────────────────────
// 지원 검토 전용 — PENDING application READ (canManageTo 권한 검증 포함)
//
// 설계 원칙:
//   - callableGetApplicationsByBiz(generic, membership-only)와 분리된 dedicated endpoint.
//     generic callable에 canManageTo를 전역 강제하면 attendance/workforce callers REGRESSION.
//   - status는 서버에서 "PENDING"으로 고정 — client가 임의 변경 불가.
//   - BUSINESS_ADMIN / SUPER_ADMIN: member doc 조회 없이 허용.
//   - SUB_ADMIN: businesses/{businessId}/members/{uid}.permissions.canManageTo === true 필수.
//   - 권한 검증 실패는 HttpsError("permission-denied") throw — catch→[] 금지.
//     (CR-01: direct Firestore list → PERMISSION_DENIED silently swallowed → empty state 재발 방지)
//   - 응답 0건은 정상 빈 배열 — 오류가 아님.
//
// Input  : { businessId: string }
// Output : { applications: Array<{id, ...ApplicationModel fields}> }
// Auth   : authorizeBusiness(canManageTo) — 사업장 관계 + 하위 관리자 플래그
//
// [SUBADMIN-PERM-REVIEW] callableRejectApplication의 canManageTo 검증과 동일 정책.
export const callableGetPendingApplicationsForReview = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);

    const rawBusinessId = (request.data as {businessId?: unknown} | undefined)?.businessId;
    if (typeof rawBusinessId !== "string" || rawBusinessId.trim().length === 0) {
      throw new HttpsError("invalid-argument", "businessId가 필요합니다.");
    }
    const businessId = rawBusinessId.trim(); // validated + normalized — 이후 모든 사용은 이 값

    // 사업장 관계 + 하위 관리자는 canManageTo — 슈퍼관리자·소유자·adminIds 는 플래그 없이 통과.
    await authorizeBusiness(callerUid, businessId, {perm: "canManageTo"});

    // Step 3: PENDING applications 조회 — businessId + status 서버 고정 필터
    // sort: client(SupportReviewQueueService)가 workDate asc 정렬 처리 — 서버 orderBy 불필요
    const snap = await db
      .collection("applications")
      .where("businessId", "==", businessId)
      .where("status", "==", "PENDING")
      .get();

    return {
      applications: snap.docs.map(d => ({id: d.id, ...serializeFirestoreData(d.data())})),
    };
  },
);

// ─── 3d. callableApproveApplicationForReview ─────────────────────────────────
// 지원 검토 전용 — PENDING → CONTRACT_PENDING 승인 (canManageTo 권한 검증 포함)
//
// 설계 원칙:
//   - Support Review 전용 dedicated approve endpoint.
//     callableConfirmApplication(PENDING→CONFIRMED)과 별개 — 계약서 대기 전환만.
//   - targetBusinessId는 applications/{applicationId}.businessId 서버 결정 — client 입력 무시.
//     (TARGET BINDING: 선택된 사업장이 아닌 지원서 소속 사업장 기준)
//   - BUSINESS_ADMIN / SUPER_ADMIN: member permission doc 없이 허용.
//   - SUB_ADMIN: businesses/{targetBusinessId}/members/{uid}.permissions.canManageTo === true 필수.
//   - 트랜잭션 내 PENDING 선결조건 강제 — TOCTOU 방지.
//   - 작성 필드: status="CONTRACT_PENDING" + canonical pending counters (callableRejectApplication 동일 패턴).
//     (rejectedBy/rejectedAt/statusHistory 등 추가 audit field 없음 — 현재 경로에 없는 확장 금지)
//   - [RELIABILITY-01] 승인 알림: deterministic doc ID 기반 create-only ensure (서버 직접 처리).
//     alreadyApproved=true여도 notification ensure 반드시 실행 (missing notification 복구).
//   - CONTRACT_PENDING 멱등 케이스: 이미 승인된 경우 성공 응답 (alreadyApproved: true).
//
// Input  : { applicationId: string }
// Output : { success: true, alreadyApproved?: true }
// Auth   : authorizeBusiness(canManageTo) — 사업장 관계 + 하위 관리자 플래그
//
// [APPROVE-AUTH-01] callableRejectApplication의 canManageTo 검증과 동일 정책.
export const callableApproveApplicationForReview = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);

    // Input validation — applicationId only (no client-supplied businessId)
    const rawApplicationId = (request.data as {applicationId?: unknown} | undefined)?.applicationId;
    if (typeof rawApplicationId !== "string" || rawApplicationId.trim().length === 0) {
      throw new HttpsError("invalid-argument", "applicationId가 필요합니다.");
    }
    const applicationId = rawApplicationId.trim(); // validated + normalized

    // Step 1: Application 조회 — businessId 서버 결정 (client 입력 불신)
    const appRef = db.collection("applications").doc(applicationId);
    const appSnap = await appRef.get();
    if (!appSnap.exists) throw new HttpsError("not-found", "지원서를 찾을 수 없습니다.");
    const appData = appSnap.data()!;

    const targetBusinessId = appData.businessId as string | undefined;
    if (!targetBusinessId || typeof targetBusinessId !== "string" || targetBusinessId.trim().length === 0) {
      throw new HttpsError("internal", "지원서에 businessId가 없습니다.");
    }

    // 지원서의 사업장으로 인가 — 거절·검토 목록과 같은 판정(하위 관리자는 canManageTo).
    await authorizeBusiness(callerUid, targetBusinessId, {perm: "canManageTo"});

    // Step 4: side-effect 식별자 추출 — appData(Step 1 read) 기준.
    // callableRejectApplication과 동일 field source.
    const approveToId = appData.toId as string | undefined;
    const approveSlotId = appData.slotId as string | undefined;
    const approveWdId = appData.wdId as string | undefined;   // [Phase 8.1E.2] canonical wdId
    const approveApplicantUid = appData.uid as string | undefined;
    const approveBusinessName = appData.businessName as string | undefined;
    const approveWorkType = appData.selectedWorkType as string | undefined;
    const approveWorkDateTs = appData.workDate as admin.firestore.Timestamp | undefined;

    // Step 4.5: [APPROVE-REVIEW-GATE] 지원 검토 목록의 승인도 **확정과 같은 서류 문턱**을 지난다.
    //   callableConfirmApplication 은 PENDING 확정 전에 srvResolveMatchingReadiness 를 hard gate 로 두는데,
    //   이 경로(PENDING → CONTRACT_PENDING, 좌석 확보)는 그 검사 없이 통과했다 — 홈 "지원 검토" 의
    //   승인 버튼으로 신분증 확인 없이 좌석을 잡을 수 있었다(DEV 10-23 대조). 같은 판정·같은 근거 함수.
    //   이미 CONTRACT_PENDING 인 재시도는 다시 막지 않는다(확정 경로와 같은 이유 — 좌석이 이미 잡혔다).
    let approveReviewProvenance: Record<string, unknown> | null = null;
    if ((appData.status as string | undefined) === "PENDING" && approveApplicantUid) {
      const [workerSnap, reviewSnap] = await Promise.all([
        db.collection("users").doc(approveApplicantUid).get(),
        db.collection(BIZ_DOC_REVIEW_COL).doc(srvBizReviewId(targetBusinessId, approveApplicantUid)).get(),
      ]);
      // [DOC-LATE-DELETE.7 · B3] 상태 필드 없는 예전 문서는 지금 객체를 직접 본다.
      const approveLegacy =
        await srvProbeLegacyIdCardObject(workerSnap.data(), approveApplicantUid);
      const readiness = srvResolveMatchingReadiness(
        srvWithLegacyIdCardObject(workerSnap.data(), approveLegacy), reviewSnap.data());
      if (!readiness.ready) {
        throw new HttpsError("failed-precondition", readiness.reason ?? "지원자 신분증 확인이 필요합니다.");
      }
      approveReviewProvenance = srvBuildMatchingProvenance(
        targetBusinessId, workerSnap.data(), reviewSnap.data(), readiness);
    }

    // Step 5: 원자적 상태 전이 + capacity reservation — TOCTOU 방지
    // [CAPACITY-ALIGN] callableConfirmApplication과 동일한 canonical capacity contract.
    //   alreadyApproved=true(CONTRACT_PENDING) → TX 쓰기 없음 → counter 재증가 없음
    //   (ONE Application → capacity reservation exactly once 불변식 유지)
    // [L56 r5] 승인 알림을 승인 거래의 작업으로 — 결정적 id(application_confirmed_{app})라 몇 번 접수돼도 알림 하나.
    //   [RELIABILITY-01] 멱등 재호출(이미 CONTRACT_PENDING)도 작업을 접수해 빠진 알림을 되살린다(실행기가 이미 있으면 skip).
    const queueApproveNotice = (tx: FirebaseFirestore.Transaction): void => {
      if (!approveApplicantUid) return;
      const notifDocId = `application_confirmed_${applicationId}`;
      // body: NotificationModel.createApplicationConfirmed 동일 문구 (callableRejectApplication KST 변환 패턴 재사용)
      const approveWorkDateKST = approveWorkDateTs ? kstWall(approveWorkDateTs) : null;
      const approveMonth = approveWorkDateKST ? approveWorkDateKST.month : 0;
      const approveDay   = approveWorkDateKST ? approveWorkDateKST.day   : 0;
      const approveDateSuffix = approveWorkDateTs ? `\n근무일: ${approveMonth}/${approveDay}` : "";
      const approveBody =
        `${approveBusinessName ?? ""}의 ${approveWorkType ?? ""} 지원이 승인되었습니다.` +
        ` 관리자가 곧 계약서를 발송할 예정입니다.${approveDateSuffix}`;
      {
        const aprJobRef = db.collection(NOTIF_JOB_COL).doc();
        tx.create(aprJobRef, srvNotificationJobDoc("direct", {
          sourceKind: "applicationApproved",
          sourceId: applicationId,
          recipientUid: approveApplicantUid,
          notificationId: notifDocId,
          payload: {
          userId: approveApplicantUid,
          type: "applicationConfirmed",
          title: "지원 승인",
          body: approveBody,
          data: {
            applicationId,
            businessId: targetBusinessId,
            action: "applicationDetail",
          },
          category: "personal",
          isRead: false,
          createdAt: admin.firestore.FieldValue.serverTimestamp(),
        },
        }));
      }
    };
    let alreadyApproved = false;
    await db.runTransaction(async (tx) => {
      // ── PHASE 1: 읽기 (모든 tx.get은 tx.update 이전) ──

      // R1: Application fresh read — TOCTOU / [TARGET-BINDING]
      const freshSnap = await tx.get(appRef);
      if (!freshSnap.exists) throw new HttpsError("not-found", "지원서를 찾을 수 없습니다.");
      const freshData = freshSnap.data()!;

      const freshBusinessId = freshData.businessId as string | undefined;
      if (freshBusinessId !== targetBusinessId) {
        throw new HttpsError("failed-precondition", "지원서의 사업장 정보가 변경되었습니다.");
      }

      const freshStatus = freshData.status as string | undefined;

      // R1.2: [ARCHIVE-SEQ-FENCE] 운영 종료 사업장에서는 승인하지 않는다.
      //   이미 마감된 공고에 남은 PENDING 을 순서대로 승인하면 CONTRACT_PENDING 이 되고,
      //   이어지는 서명이 새 확정을 만들었다. 사업장 문서를 이 트랜잭션에서 읽어
      //   종료 쓰기와 직렬화한다. 멱등 분기보다 앞에 둔다 — 닫힌 뒤의 재호출이
      //   "곧 계약서를 발송합니다" 알림을 새로 만들지 않게 한다.
      const approveBizFresh = await tx.get(db.collection("businesses").doc(targetBusinessId));
      if (srvBizClosedForNewCommitment(approveBizFresh)) {
        throw new HttpsError("failed-precondition", ARCHIVE_FENCE_MESSAGE,
          {reason: "BUSINESS_DEACTIVATED"});
      }

      // 멱등 케이스: CONTRACT_PENDING → reservation 없이 종료 (exactly-once 보장)
      if (freshStatus === "CONTRACT_PENDING") {
        alreadyApproved = true;
        queueApproveNotice(tx);
        return;
      }

      // PENDING 선결조건
      if (!CONFIRMABLE_APPLICATION_STATUSES.includes(freshStatus ?? "")) { // [12-06] 확정과 같은 허용 목록
        throw new HttpsError(
          "failed-precondition",
          `PENDING 상태의 지원서만 승인할 수 있습니다. 현재 상태: ${freshStatus ?? "UNKNOWN"}`,
        );
      }
      // [MW-52] 승인(→ 계약 대기)부터 좌석이 잡힌다 — 근무일 연도 기준으로 다시 본다(이미 CONTRACT_PENDING 재호출은 위에서 돌아갔다).
      //   [SERVER-MERGE-1] DEV .75 APPROVE(ca3e2bae) 호출 자리.
      await srvAssertAppPromiseMinWageInTx52(tx, freshData, "APPROVE");
      // [H-M3 · 판정302 §3] 승인도 좌석을 잡는 새 약속이다 — 확정과 같은 공통 관문(계약 준비 · 이 지원서의 급여 기준 확인).
      //   빠져 있으면 계약을 만들 수 없는 약속이 생겨 근로자가 출근하지 못한다. 위 멱등(CONTRACT_PENDING) 재호출은 이 관문 앞에서 돌아갔다.
      await srvAssertCommitmentContractReadyInTx(tx, targetBusinessId, approveBizFresh.data(), freshData, "승인");

      // R1.3: [GATE-IN-TX] 밖에서 본 문턱을 이 트랜잭션 안에서 다시 본다 — 근거도 여기서 본 문서로 남긴다.
      if (approveApplicantUid) {
        // [DOC-PRODUCT-DELETE.8] 탈퇴 동결 — 확정·초대 수락과 같은 판정(users 를 이 거래에서 읽는다).
        // [RESTRICTION-COMMITMENT-GUARD · SERVER-MERGE-1] 노쇼 제재 중인 근로자 승인 차단(DEV 10-21 00012 이후).
        srvAssertNoRestrictionForNewCommitment(await srvAssertAccountNotFrozenInTx(tx, approveApplicantUid, "근로자"), "admin");
        approveReviewProvenance =
          await srvReassertMatchingReadinessInTx(tx, targetBusinessId, approveApplicantUid);
      }

      // R1.5: [SYSTEM-INTEGRATION-R2.1] Seat Commit 겹침 계약.
      //
      //   이 경로에는 겹침 계약이 아예 없었다. 지원 검토에서 승인하면 그
      //   근로자의 같은 시간대 다른 지원·초대가 그대로 살아남아, 다른 사업장이
      //   같은 경로로 승인하면 한 사람이 두 곳과 약속하게 됐다.
      //   callableConfirmApplication이 쓰는 것과 **같은 helper**를 쓴다 —
      //   같은 사건에 규칙이 두 벌이면 언젠가 다시 갈라진다.
      const approveOverlapPlan = approveApplicantUid
        ? await srvCollectSeatCommitOverlap(tx, {
          applicantUid: approveApplicantUid,
          applicationId,
          fd: freshData,
        })
        : null;

      // R2: Slot/TO fresh read — CAPACITY-GUARD (callableConfirmApplication R5 동일 패턴)
      let approveSlotRef: admin.firestore.DocumentReference | null = null;
      let approveSlotFresh: admin.firestore.DocumentSnapshot | null = null;
      let approveToRef: admin.firestore.DocumentReference | null = null;
      let approveToFresh: admin.firestore.DocumentSnapshot | null = null;
      if (approveToId && approveWorkType) {
        if (approveSlotId) {
          approveSlotRef = db.collection("tos").doc(approveToId).collection("slots").doc(approveSlotId);
          approveSlotFresh = await tx.get(approveSlotRef);
        } else {
          approveToRef = db.collection("tos").doc(approveToId);
          approveToFresh = await tx.get(approveToRef);
        }
      }

      // ── PHASE 2: 검증 ──

      // [H-M3] 만료 공고(수동 마감 제외) · 마감 슬롯 승인 불가 — 확정과 같은 공통 관문.
      srvAssertCommitmentSeatOpen(approveToFresh, approveSlotFresh, "승인");

      // V4: [CAPACITY-GUARD] 정원 서버 검증 — callableConfirmApplication V4 exact semantics
      // wdId canonical guard: slot.workDetailCounts.{wdId}.confirmedCount vs workDetail.requiredCount
      // slot aggregate(confirmedCount) / TO aggregate(totalConfirmed) 는 guard 기준으로 사용하지 않음.
      if (approveToId && approveWorkType) {
        if (approveSlotId && approveSlotFresh?.exists) {
          const rawWDs = (approveSlotFresh.data()!.workDetails as Record<string, unknown>[] | undefined) ?? [];
          for (const wd of srvCapacityTargetWds(freshData, rawWDs, approveWorkType, true)) {
            if (wd.workType === approveWorkType) {
              const req = (wd.requiredCount as number | undefined) ?? 0;
              const {confirmedCount: conf} = getWorkDetailCount(
                approveSlotFresh.data()!,
                wd as Record<string, unknown>,
              );
              if (req > 0 && conf >= req) {
                throw new HttpsError(
                  "failed-precondition",
                  `정원이 초과되었습니다. (필요: ${req}명, 현재: ${conf}명 확정)`,
                );
              }
              break;
            }
          }
        } else if (approveToFresh?.exists) {
          // 비-슬롯 TO capacity
          const confCounts = approveToFresh.data()!.workTypeConfirmedCounts as Record<string, number> | undefined;
          const conf = (confCounts?.[approveWorkType]) ?? 0;
          const rawWDs = (approveToFresh.data()!.workDetails as Record<string, unknown>[] | undefined) ?? [];
          for (const wd of rawWDs) {
            if (wd.workType === approveWorkType) {
              const req = (wd.requiredCount as number | undefined) ?? 0;
              if (req > 0 && conf >= req) {
                throw new HttpsError(
                  "failed-precondition",
                  `정원이 초과되었습니다. (필요: ${req}명, 현재: ${conf}명 확정)`,
                );
              }
              break;
            }
          }
        }
      }

      // ── PHASE 3: 쓰기 (읽기 완료 후) ──

      // W0: [R2.1] 겹치는 관심 상태 정리 — AUTO_CANCELED + pending counter 반환.
      if (approveOverlapPlan) {
        srvApplySeatCommitOverlap(tx, approveOverlapPlan, {
          applicationId,
          nowTs: admin.firestore.Timestamp.now(),
        });
      }

      // W1: Application → CONTRACT_PENDING
      tx.update(appRef, {
        status: "CONTRACT_PENDING",
        // [F1] 승인은 확정 batch2 미완료 표지의 주인이 아니다 — 지난 확정 실패의 표지를 이어받지 않는다.
        [CONFIRM_FINALIZE_PENDING_FIELD]: admin.firestore.FieldValue.delete(),
        // [H-M3] 약속 시점 근태·급여 기준 고정 — 확정과 같은 공통 함수(이미 있으면 덮지 않음).
        ...srvCommitmentPolicySnapshotFields(freshData, approveBizFresh.data()),
        ...(approveReviewProvenance ?? {}), // [APPROVE-REVIEW-GATE] 어떤 서류 근거로 승인됐는지
      });

      // W2: capacity reservation (pending → confirmed) — callableConfirmApplication W3 exact semantics
      // 슬롯 경로: slot.pendingCount -1 + confirmedCount +1 + wdId both + TO total both
      // 비슬롯 경로: TO.workTypeConfirmedCounts +1 + totalPending -1 + totalConfirmed +1
      if (approveToId && approveWorkType) {
        if (approveSlotId && approveSlotRef && approveSlotFresh?.exists) {
          const w2SlotUpdate: Record<string, unknown> = {
            pendingCount: admin.firestore.FieldValue.increment(-1),
            confirmedCount: admin.firestore.FieldValue.increment(1),
          };
          if (approveWdId) {
            w2SlotUpdate[`workDetailCounts.${approveWdId}.pendingCount`] =
              admin.firestore.FieldValue.increment(-1);
            w2SlotUpdate[`workDetailCounts.${approveWdId}.confirmedCount`] =
              admin.firestore.FieldValue.increment(1);
          }
          tx.update(approveSlotRef, w2SlotUpdate);
          tx.update(db.collection("tos").doc(approveToId), {
            totalPending: admin.firestore.FieldValue.increment(-1),
            totalConfirmed: admin.firestore.FieldValue.increment(1),
          });
        } else if (approveToRef && approveToFresh?.exists) {
          tx.update(approveToRef, {
            [`workTypeConfirmedCounts.${approveWorkType}`]: admin.firestore.FieldValue.increment(1),
            totalPending: admin.firestore.FieldValue.increment(-1),
            totalConfirmed: admin.firestore.FieldValue.increment(1),
          });
        } else {
          // Slot/TO 문서 부재 — pending decrement만 (aggregate 음수 방지)
          tx.update(db.collection("tos").doc(approveToId), {
            totalPending: admin.firestore.FieldValue.increment(-1),
          });
        }
      } else if (approveToId) {
        // approveWorkType 없는 레거시 데이터 — pending decrement 유지
        tx.update(db.collection("tos").doc(approveToId), {
          totalPending: admin.firestore.FieldValue.increment(-1),
        });
      }
      queueApproveNotice(tx);
    });

    // [L56 r5] 승인 알림은 위 거래의 작업이 만든다(멱등 재호출 포함 · 결정적 id) — 커밋 뒤 알림 쓰기 0.

    return alreadyApproved ? {success: true, alreadyApproved: true} : {success: true};
  },
);

// ─── callableExpireApplications ────────────────────────────────────────────
// workDate가 지난 PENDING 지원서를 AUTO_CANCELED로 일괄 처리
// 클라이언트 직접 쓰기는 Firestore rules가 AUTO_CANCELED 전환을 차단 → CF 필수
export const callableExpireApplications = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);

    // [TZ-FIX] KST 자정 기준 — setHours(0,0,0,0)은 CF UTC 서버 자정(= KST 09:00)이므로 잘못된 컷오프임
    const cutoffMs = kstDayStartMs(Date.now());
    const todayTimestamp = Timestamp.fromMillis(cutoffMs);

    // [M-11 수정 2026-07-15] limit() 추가 — 무제한 .get() 방어
    // 사용자 1명의 과거 PENDING 지원서가 500건 이상일 가능성은 낮지만, CF 타임아웃 방어
    const EXPIRE_LIMIT = 500;
    const snapshot = await db.collection("applications")
      .where("uid", "==", callerUid)
      .where("status", "==", "PENDING")
      .where("workDate", "<", todayTimestamp)
      .limit(EXPIRE_LIMIT)
      .get();

    if (snapshot.empty) return {expired: 0};
    if (snapshot.size >= EXPIRE_LIMIT) {
      console.warn(`[callableExpireApplications] uid=${callerUid} — ${EXPIRE_LIMIT}건 limit 도달, 잔여 건 다음 호출에서 처리`);
    }

    let batch = db.batch();
    let count = 0;
    let total = 0;
    for (const doc of snapshot.docs) {
      // [W-P3 · 판정302 §3 · 12-05] 장기 지원서는 workDate = 기간 시작일이다.
      //   시작일이 지났다는 이유로 대기 지원을 지우면 근로자가 '내 지원'만 열어도
      //   진행 중인 장기 공고 지원이 사라진다. 장기 대기의 만료 주인은
      //   스케줄러(srvCancelPendingForExpiredTypes · 업무 마감/공고 마감)다.
      if (srvIsLongTermApplication(doc.data())) continue;
      batch.update(doc.ref, {
        status: "AUTO_CANCELED",
        canceledAt: admin.firestore.FieldValue.serverTimestamp(),
        cancelReason: "AUTO_EXPIRED",
      });
      count++;
      // [SYSTEM-INTEGRATION-R2.1] workDetailCounts 반환.
      //   지원·초대가 만들어질 때 그 자리의 pendingCount가 +1 됐다.
      //   slot.pendingCount / TO.totalPending은 syncTOStats가 절대값으로 다시
      //   쓰지만 workDetailCounts는 어디서도 재계산되지 않는다 — 여기서
      //   돌려주지 않으면 지난 날짜의 '지원 대기'가 영구히 남는다.
      const exData = doc.data();
      const exToId = exData.toId as string | undefined;
      const exSlotId = exData.slotId as string | undefined;
      const exWdId = exData.wdId as string | undefined;
      if (exToId && exSlotId && exWdId) {
        batch.update(
          db.collection("tos").doc(exToId).collection("slots").doc(exSlotId),
          {
            [`workDetailCounts.${exWdId}.pendingCount`]:
              admin.firestore.FieldValue.increment(-1),
          });
        count++;
      }
      total++;
      if (count >= 498) {
        await batch.commit();
        batch = db.batch();
        count = 0;
      }
    }
    if (count > 0) await batch.commit();

    console.info(`[callableExpireApplications] uid=${callerUid} 만료=${total}건`);
    return {expired: total};
  }
);

// ── callableRejectApplication ─────────────────────────────────
// 지원서 거절 (PENDING → REJECTED) — rejectedBy 서버 강제, statusHistory.at 서버 타임스탬프
// 클라이언트가 rejectedBy에 다른 관리자 UID를 위조해 책임 전가하는 취약점 차단
// [CF-ONLY] PENDING → REJECTED 전이: callableRejectApplication(Admin SDK) 전용
// Input : { applicationId, message? }
// Output: { success, alreadyRejected? }
export const callableRejectApplication = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);

    const {applicationId, message} = request.data as {applicationId?: string; message?: string};
    if (!applicationId || typeof applicationId !== "string" || applicationId.trim() === "") {
      throw new HttpsError("invalid-argument", "applicationId가 필요합니다.");
    }
    // [L2-FIX] 거절 사유 길이 제한 — Firestore 1MB 문서 한도 방어, 관리자 입력이라도 제한 필요
    if (message !== undefined && (typeof message !== "string" || message.length > 500)) {
      throw new HttpsError("invalid-argument", "거절 사유는 500자 이내로 입력해주세요.");
    }

    const appRef = db.collection("applications").doc(applicationId);
    const appSnap = await appRef.get();
    if (!appSnap.exists) throw new HttpsError("not-found", "지원서를 찾을 수 없습니다.");
    const appData = appSnap.data()!;

    const businessId = appData.businessId as string | undefined;
    if (!businessId) throw new HttpsError("invalid-argument", "businessId가 없는 지원서입니다.");

    // [SUBADMIN-PERM-REJECT] 서브어드민 canManageTo 세부 권한 검증 — callableConfirmApplication과 동일 정책(공용 장치 authorizeBusiness).
    await authorizeBusiness(callerUid, businessId, {perm: "canManageTo"});

    const prevStatus = (appData.status as string | undefined) ?? "";

    // 확정 상태는 거절 불가 — 취소 처리 사용
    if (CONFIRMED_STATUSES.includes(prevStatus)) {
      throw new HttpsError("failed-precondition", "확정된 지원서는 거절할 수 없습니다. 취소 처리를 이용해주세요.");
    }
    // [REJECT-STATE-FIX] 취소/자동취소 상태 → REJECTED 전이 차단 (상태 이력 오염 방지)
    if (prevStatus === "CANCELED" || prevStatus === "AUTO_CANCELED") {
      throw new HttpsError("failed-precondition", "취소/자동취소된 지원서는 거절 상태로 변경할 수 없습니다.");
    }
    // 이미 거절된 경우 멱등 처리
    if (prevStatus === "REJECTED") {
      return {success: true, alreadyRejected: true};
    }
    // [12-06] 허용 목록 — 금지 목록이면 INVITED·EXPIRED 가 거절로 넘어가 대기 카운터가 남는다.
    if (!REJECTABLE_APPLICATION_STATUSES.includes(prevStatus)) {
      throw new HttpsError("failed-precondition",
        prevStatus === "INVITED" ? "초대는 거절이 아니라 초대 취소로 정리해 주세요." : "대기 중인 지원서만 거절할 수 있습니다.",
        {code: "APPLICATION_NOT_REJECTABLE", status: prevStatus});
    }

    const toId = appData.toId as string | undefined;
    const slotId = appData.slotId as string | undefined;
    const uid = appData.uid as string | undefined;
    const businessName = appData.businessName as string | undefined;
    const selectedWorkType = appData.selectedWorkType as string | undefined;
    const workDateTs = appData.workDate as admin.firestore.Timestamp | undefined;

    // 트랜잭션: TOCTOU 방지 + 원자적 상태 전이 + pendingCount 보정
    await db.runTransaction(async (tx) => {
      const freshSnap = await tx.get(appRef);
      if (!freshSnap.exists) throw new HttpsError("not-found", "지원서를 찾을 수 없습니다.");
      const freshStatus = (freshSnap.data()!.status as string | undefined) ?? "";

      if (CONFIRMED_STATUSES.includes(freshStatus)) {
        throw new HttpsError("failed-precondition", "확정된 지원서는 거절할 수 없습니다. 취소 처리를 이용해주세요.");
      }
      if (freshStatus === "REJECTED") return; // 이미 처리됨 — 멱등
      if (!REJECTABLE_APPLICATION_STATUSES.includes(freshStatus)) { // [12-06] 사전 읽기 뒤 바뀐 경우도 허용 목록
        throw new HttpsError("failed-precondition", "대기 중인 지원서만 거절할 수 있습니다.",
          {code: "APPLICATION_NOT_REJECTABLE", status: freshStatus});
      }

      // [Phase 8.1E.2D] new-schema slot check — tx.get() BEFORE any writes
      if (freshStatus === "PENDING" && slotId && toId) {
        const rejSlotRef = db.collection("tos").doc(toId).collection("slots").doc(slotId);
        const rejSlotSnap = await tx.get(rejSlotRef);
        const rejWds = (rejSlotSnap.data()?.workDetails as Record<string, unknown>[] | undefined) ?? [];
        const rejIsNewSchema = rejWds.some(
          (wd) => typeof wd["wdId"] === "string" && (wd["wdId"] as string).length > 0
        );
        const rejectWdId = appData.wdId as string | undefined;
        if (rejIsNewSchema && !rejectWdId) {
          throw new HttpsError(
            "failed-precondition",
            `[Phase 8.1E.2D] new-schema slot에서 wdId resolve 실패 ` +
            `— aggregate-only mutation 금지 (app=${applicationId})`
          );
        }
      }

      const historyEntry: Record<string, unknown> = {
        status: "REJECTED",
        at: Timestamp.now(), // CF 서버 시간 — 클라이언트 기기 시간 위조 불가
        by: callerUid,       // 서버 강제 — 위조 불가
        action: "REJECT",
        ...(message ? {reason: message} : {}),
      };

      const updates: Record<string, unknown> = {
        status: "REJECTED",
        rejectedAt: admin.firestore.FieldValue.serverTimestamp(),
        rejectedBy: callerUid, // 서버 강제 — 클라이언트 위조 불가
        statusHistory: admin.firestore.FieldValue.arrayUnion(historyEntry),
        ...(message ? {rejectMessage: message} : {}),
      };
      tx.update(appRef, updates);
      // [L56 r4] 거절 알림을 거절과 같은 거래의 작업으로(예전: 커밋 뒤 .catch 로 삼킴 · 멱등 재호출에도 다시 알림).
      if (uid) {
        const workDateKST = workDateTs ? kstWall(workDateTs) : null;
        const month = workDateKST ? workDateKST.month : 0;
        const day = workDateKST ? workDateKST.day : 0;
        const rejectReasonSuffix = message ? `\n사유: ${message}` : "";
        const dateSuffix = workDateTs ? `\n근무일: ${month}/${day}` : "";
        const rjBody = `${businessName ?? ""}의 ${selectedWorkType ?? ""} 지원이 거절되었습니다.${rejectReasonSuffix}${dateSuffix}`;
        const raJobRef = db.collection(NOTIF_JOB_COL).doc();
        tx.create(raJobRef, srvNotificationJobDoc("direct", {
          sourceKind: "applicationRejected",
          sourceId: applicationId,
          recipientUid: uid,
          notificationId: `applicationRejected_${applicationId}_${raJobRef.id}`,
          payload: {
            userId: uid,
            type: "applicationRejected",
            title: "지원 거절",
            body: rjBody,
            data: {
              applicationId,
              businessId,
              action: "applicationDetail",
            },
            isRead: false,
            createdAt: admin.firestore.FieldValue.serverTimestamp(),
          },
        }));
      }

      // PENDING → REJECTED: pendingCount 보정
      if (freshStatus === "PENDING" && toId) {
        tx.update(db.collection("tos").doc(toId), {
          totalPending: admin.firestore.FieldValue.increment(-1),
        });
        if (slotId) {
          const rejectSlotUpdate: Record<string, unknown> = {
            pendingCount: admin.firestore.FieldValue.increment(-1),
          };
          // [Phase 8.1E.2] wdId canonical counter dual-write
          const rejectWdId = appData.wdId as string | undefined;
          if (rejectWdId) {
            rejectSlotUpdate[`workDetailCounts.${rejectWdId}.pendingCount`] =
              admin.firestore.FieldValue.increment(-1);
          }
          tx.update(db.collection("tos").doc(toId).collection("slots").doc(slotId), rejectSlotUpdate);
        }
      }
    });

    // 알림 발송 (fire-and-forget — 알림 실패가 거절 처리를 막지 않음)
    // [L56 r4] 거절 알림은 위 거래의 작업이 만든다 — 커밋 뒤 알림 쓰기 0.

    return {success: true};
  }
);

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  srvReassertMatchingReadinessInTx,
  srvCapacityTargetWds,
};
