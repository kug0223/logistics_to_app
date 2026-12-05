// application/invitation_respond.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-04 S2-분할 · application/invitation.ts 에서 나눔).
import {HttpsError} from "firebase-functions/v2/https";
import * as admin from "firebase-admin";
import {
  ONB_MISSING_TAX_IDENTITY,
  ONB_TAX_DOCUMENT_MISMATCH,
  srvApplicationPolicyOwnership,
  srvAssertAppPromiseMinWageInTx52,
  srvBuildAttendancePolicySnapshot,
  srvBuildMatchingProvenance,
  srvInviteAcceptReadiness,
  srvInviteUnitProjection,
  srvMissingApplicantPayoutRegistration,
  srvPayoutRegistrationMessage,
  srvProbeLegacyIdCardObject,
  srvResolveApplicantName,
  srvResolveCommitmentConsentVersion,
  srvResolveMatchingReadiness,
  srvTaxIdentityGateMessage,
  srvWithLegacyIdCardObject,
  txReadinessReader,
} from "./shared";
import {
  _hasTimeOverlap,
  srvApplySeatCommitOverlap,
  srvCollectSeatCommitOverlap,
  srvInviteRecruitClosureBlock,
  srvIsLongTermInvite,
  srvTerminateWaitingApplicationInTx,
} from "../common/application";
import {srvResolveGuardShiftStart} from "../common/attendance";
import {evaluateContractCapability} from "../common/business";
import {onCall, srvAssertNotDeletingAccount} from "../common/callable";
import {srvPrevConsentEvidence} from "../common/consent";
import {BIZ_DOC_REVIEW_COL, srvBizReviewId} from "../common/documents";
import {srvQueryAllDocs} from "../common/errors";
import {db} from "../common/firebase";
import {NOTIF_JOB_COL, srvNotificationJobDoc} from "../common/notify";
import {
  TAX_ID_COL,
  srvHasCurrentTaxDocumentMismatch,
  srvIsForeignIdentity,
  srvIsTaxIdentityCollectionEnabled,
} from "../common/tax_identity";
import {getWorkDetailCount} from "../common/to_counters";
import {authorizeBusiness, requireAuth} from "../common/guard";
import {kstDayNum, kstWall} from "../common/kst";
import {SRV_INVITE_READINESS_WORKER_MESSAGE, srvInviteAcceptConsentPlan} from "./invitation";

// ── callableAcceptTOInvitation ────────────────────────────────────────────────
// 근로자가 TO 초대를 수락한다. INVITED → CONFIRMED (스케줄 충돌 검증 포함)
// Input : { applicationId }
// Output: { success, alreadyConfirmed? }
export const callableAcceptTOInvitation = onCall(
  {region: "asia-northeast3", enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const callerUid = requireAuth(request);

    // [CROSS-DOMAIN-R5.2] 초대 수락도 "근무 확정"이다 — 직접 지원과 같은
    //   서류 준비·서류 접근 동의를 요구한다. 초대 **발송** 시점에는 아무것도
    //   요구하지 않는다(초대는 관리자의 제안일 뿐이다).
    const {
      applicationId,
      documentAccessConsentGiven: acceptDocConsentRaw,
      documentAccessConsentVersion: acceptDocConsentVersionRaw,
    } = request.data as {
      applicationId: string;
      documentAccessConsentGiven?: boolean;
      documentAccessConsentVersion?: string;
    };
    if (!applicationId || typeof applicationId !== "string") {
      throw new HttpsError("invalid-argument", "applicationId가 필요합니다.");
    }
    const acceptDocConsentGiven = acceptDocConsentRaw === true;
    // 미지원·변조 버전을 조용히 최신으로 치환하지 않는다(지원 경로와 같은 규칙).
    // [DOC-S1A.3] 초대 수락은 확정이다 — 버전 없는 동의로 좌석을 만들지 않는다.
    //   여기서 던지면 초대는 INVITED 로 남고 카운터도 움직이지 않는다.
    // [INVITE-PREACCEPT] 초대 수락은 초대 문구(초대 v1)를 받는다. 구 앱은 V3 를
    //   보낸다 — 그 사람이 본 문장이 V3 이므로 그대로 기록한다(호환).
    const acceptConsentVersion = srvResolveCommitmentConsentVersion(
      acceptDocConsentVersionRaw, acceptDocConsentGiven, true);

    const appRef  = db.collection("applications").doc(applicationId);
    const appSnap = await appRef.get();
    if (!appSnap.exists) throw new HttpsError("not-found", "초대를 찾을 수 없습니다.");
    const appData = appSnap.data()!;

    // ── 1. 초대 대상 본인 검증 ───────────────────────────────────────────────
    if ((appData.uid as string | undefined) !== callerUid) {
      throw new HttpsError("permission-denied", "본인의 초대만 수락할 수 있습니다.");
    }

    // ── 2. 상태 검증 ─────────────────────────────────────────────────────────
    const currentStatus = appData.status as string | undefined;
    if (currentStatus === "CONFIRMED") {
      // [PII-B4-R1] 신분증 grant 복구 호출 제거 — 확정은 열람 권한이 아니다.
      return {success: true, alreadyConfirmed: true};
    }
    if (currentStatus === "EXPIRED") {
      throw new HttpsError("failed-precondition", "만료된 초대는 수락할 수 없습니다.");
    }
    if (currentStatus === "REJECTED") {
      throw new HttpsError("failed-precondition", "이미 거절한 초대입니다.");
    }
    if (currentStatus !== "INVITED") {
      throw new HttpsError("failed-precondition", `수락할 수 없는 상태입니다: ${currentStatus}`);
    }

    // ── 3. 만료 시각 서버 재검증 ─────────────────────────────────────────────
    const inviteExpiresAt = appData.inviteExpiresAt as admin.firestore.Timestamp | undefined;
    if (inviteExpiresAt && inviteExpiresAt.toMillis() <= admin.firestore.Timestamp.now().toMillis()) {
      const nowTs = admin.firestore.Timestamp.now(); // [WARN-01 수정] 단일 Timestamp로 일관성 보장
      // [Phase 8.1E.2A] INVITED → EXPIRED: pendingCount -1 (INVITED 생성 시 +1 했으므로 대칭 감소)
      // [E1-EXPIRED-ACCEPT-RACE] 그 전이는 **스케줄러와 같은 헬퍼**로, 트랜잭션 안에서
      //   상태를 다시 읽은 뒤에만 한다.
      //
      //   이전에는 위의 트랜잭션 밖 읽기(INVITED)만 믿고 batch 로 EXPIRED + 대기 −1 을
      //   썼다. 그 사이 masterScheduler(processExpiredTOInvitations)가 먼저 만료하면
      //   대기가 **두 번** 내려가 −1 이 되고 AUTO_EXPIRE 이력도 두 줄이 됐다(로컬 결정적
      //   하네스 A1 실측). 두 번째 쓰기는 status 가 그대로라 syncTOStats 가 깨지 않는다.
      //
      //   헬퍼는 fresh read 가 INVITED 가 아니면 아무것도 쓰지 않는다(skipped). 슬롯이
      //   없는 문서는 지원서만 바꾼다(이전 else 분기와 같다). 카운터 guard 가 막으면
      //   (이미 0 등) 상태를 바꾸지 않고 로그만 남긴다 — 스케줄러와 같은 fail-closed 다.
      //   어느 쪽이든 근로자에게 주는 응답은 그대로다.
      try {
        await db.runTransaction((tx) =>
          srvTerminateWaitingApplicationInTx(tx, appRef, {
            expectStatus: "INVITED",
            status: "EXPIRED",
            action: "AUTO_EXPIRE",
            at: nowTs,
            fields: {expiredAt: nowTs},
          }));
      } catch (e) {
        console.error(`[acceptTOInvitation] 만료 전이 보류 (appId=${applicationId}):`, e);
      }
      throw new HttpsError("failed-precondition", "초대 수락 가능 시간이 지났습니다.");
    }

    // ── 4. 스케줄 충돌 검증 ──────────────────────────────────────────────────
    const startTime     = (appData.startTime  as string | undefined) ?? "";
    const endTime       = (appData.endTime    as string | undefined) ?? "";
    const workDateTs    = appData.workDate    as admin.firestore.Timestamp | undefined;
    const workEndDateTs = appData.workEndDate as admin.firestore.Timestamp | undefined;
    const workDays      = (appData.workDays   as string[] | undefined) ?? [];
    // [BUG-12 수정] type 필드 우선 — workDays 빈 배열 장기 TO도 정확하게 판별
    const appType       = (appData.type as string | undefined) ?? "";
    const isLong        = appType === "long_term" || workDays.length > 0;
    const weekdayNames  = ["일", "월", "화", "수", "목", "금", "토"];

    if (startTime && endTime && workDateTs) {
      const [confirmedSnap, contractSnap] = await Promise.all([
        // [server_297 · H3 같은 꼴] 확정 이력 전체(예전 limit 200 한 페이지)
        srvQueryAllDocs(db.collection("applications").where("uid", "==", callerUid).where("status", "==", "CONFIRMED"), 200, 5000),
        srvQueryAllDocs(db.collection("applications").where("uid", "==", callerUid).where("status", "==", "CONTRACT_PENDING"), 200, 5000),
      ]);
      const confirmedApps: Array<Record<string, unknown>> = [...confirmedSnap.docs, ...contractSnap.docs]
        .map((d) => ({id: d.id, ...(d.data() as Record<string, unknown>)}));

      const workDateDate = workDateTs.toDate();
      const toDateOnly   = (d: Date) => new Date(d.getFullYear(), d.getMonth(), d.getDate());

      for (const app of confirmedApps) {
        const appStart = (app["startTime"] as string | undefined) ?? "";
        const appEnd   = (app["endTime"]   as string | undefined) ?? "";
        if (!_hasTimeOverlap(startTime, endTime, appStart, appEnd)) continue;

        const appWorkDateTs = app["workDate"] as admin.firestore.Timestamp | undefined;
        if (!appWorkDateTs) continue;
        const appWorkDate = appWorkDateTs.toDate();
        const appIsLong   = Array.isArray(app["workDays"]) && (app["workDays"] as string[]).length > 0;
        const appWorkDays = (app["workDays"] as string[] | undefined) ?? [];

        if (isLong) {
          const newStart = toDateOnly(workDateDate);
          const newEnd   = workEndDateTs ? toDateOnly(workEndDateTs.toDate()) : new Date(9999, 11, 31);
          if (appIsLong) {
            const appEndTs = app["workEndDate"] as admin.firestore.Timestamp | undefined;
            const sStart   = toDateOnly(appWorkDate);
            const sEnd     = toDateOnly(appEndTs?.toDate() ?? new Date(9999, 11, 31));
            if (newEnd < sStart || newStart > sEnd) continue;
            const conflictDay = workDays.find((d) => appWorkDays.includes(d));
            if (!conflictDay) continue;
            throw new HttpsError("permission-denied", `매주 ${conflictDay}에 ${appStart}~${appEnd} 확정된 근무가 있어 수락할 수 없습니다.`);
          } else {
            const sDate = toDateOnly(appWorkDate);
            if (sDate < newStart || sDate > newEnd) continue;
            const kst     = kstWall(appWorkDate.getTime());
            const weekday = weekdayNames[kst.weekday];
            if (!workDays.includes(weekday)) continue;
            throw new HttpsError("permission-denied", `${kst.month}/${kst.day}에 ${appStart}~${appEnd} 확정된 근무가 있어 수락할 수 없습니다.`);
          }
        } else {
          const workDateOnly = toDateOnly(workDateDate);
          if (appIsLong) {
            const appEndTs = app["workEndDate"] as admin.firestore.Timestamp | undefined;
            const sStart   = toDateOnly(appWorkDate);
            const sEnd     = toDateOnly(appEndTs?.toDate() ?? new Date(9999, 11, 31));
            if (workDateOnly < sStart || workDateOnly > sEnd) continue;
            const weekday = weekdayNames[kstWall(workDateDate.getTime()).weekday];
            if (!appWorkDays.includes(weekday)) continue;
            throw new HttpsError("permission-denied", `이미 ${appStart}~${appEnd}에 확정된 근무가 있습니다.`);
          } else {
            if (toDateOnly(appWorkDate).getTime() !== workDateOnly.getTime()) continue;
            throw new HttpsError("permission-denied", `해당 날짜 ${appStart}~${appEnd}에 이미 확정된 근무가 있습니다.`);
          }
        }
      }
    }

    // ── 5. INVITED → CONFIRMED 트랜잭션 ─────────────────────────────────────
    const toId        = appData.toId   as string | undefined;
    const slotId      = appData.slotId as string | undefined;
    const confirmedAt = admin.firestore.Timestamp.now();

    // [PII-B4-R1.4 §39] 세무 축 입력은 **트랜잭션 밖에서** 읽는다.
    //   트랜잭션 콜백 안에서 tx를 거치지 않고 읽으면 그 값은 트랜잭션의
    //   일관성 밖에 있고, 재시도마다 다시 읽힌다. 등록 여부는 이 초대와
    //   무관한 별도 문서이므로 여기서 한 번 읽어 들고 들어간다.
    //   신분증 불일치 판정만 트랜잭션이 읽은 fresh user 문서로 한다.
    const acceptTaxEnabled = await srvIsTaxIdentityCollectionEnabled();
    let acceptTaxRegistered = true;
    let acceptTaxData: FirebaseFirestore.DocumentData | undefined;
    if (acceptTaxEnabled) {
      try {
        const s = await db.collection(TAX_ID_COL).doc(callerUid).get();
        acceptTaxRegistered = s.exists;
        acceptTaxData = s.data();
      } catch (e) {
        // 읽지 못한 것은 "없다"가 아니다 — 수락을 막을 근거로 쓰지 않는다.
        console.error(`[taxIdentity] 초대수락 등록 조회 실패 (${callerUid}):`, e);
        acceptTaxRegistered = true;
        acceptTaxData = undefined;
      }
    }

    // [L56 r5] 관리자 수락 알림 작업을 수락 거래에 싣기 위해 근로자 이름을 거래 직전에 정한다(예전: 커밋 뒤 · 같은 helper).
    const acceptWorkerName = await srvResolveApplicantName(appData, appData.uid as string | undefined);
    await db.runTransaction(async (tx) => {
      const fresh = await tx.get(appRef);
      if (!fresh.exists) throw new HttpsError("not-found", "초대를 찾을 수 없습니다.");
      const freshData = fresh.data()!;
      const freshStatus = freshData.status as string;
      if (freshStatus === "CONFIRMED") return;
      if (freshStatus !== "INVITED") throw new HttpsError("failed-precondition", "수락 가능한 상태가 아닙니다.");

      // [INVITE-PREACCEPT] 저장된 수락 기한도 **트랜잭션 안에서** 다시 본다.
      //   위 3단계(트랜잭션 밖)와 이 사이에 기한이 지날 수 있다. 여기서는
      //   상태를 바꾸지 않고 거절만 한다 — 만료 전이는 3단계와 스케줄러가 한다.
      const freshExp =
        freshData.inviteExpiresAt as admin.firestore.Timestamp | undefined;
      if (freshExp && freshExp.toMillis() <= Date.now()) {
        throw new HttpsError("failed-precondition", "초대 수락 가능 시간이 지났습니다.");
      }

      // [MW-52] 수락은 새 확정 약속이다 — 초대 발송 때 통과했어도 근무일 연도 기준으로 다시 본다. 이미 CONFIRMED 인 재전달은 위에서 그대로 돌아갔다.
      await srvAssertAppPromiseMinWageInTx52(tx, freshData, "INVITE_ACCEPT");

      // [INVITE-START-GUARD] 근무가 시작된 뒤에는 수락할 수 없다.
      //
      //   저장된 `inviteExpiresAt` 만 믿지 않는다 — 이 가드 이전에 만들어진
      //   초대는 만료가 근무 다음 날인 기록이 실제로 있다(DEV 1건). 그래서
      //   **canonical 출처**(slot.date + 그 slot 의 workDetail.startTime)를
      //   트랜잭션 안에서 다시 읽는다. 지원서에 저장된 workDate 는 과거에
      //   오염된 적이 있으므로 slot 이 있으면 slot 을 우선한다.
      //
      //   만료 스케줄러가 늦게 돌아도 이 문은 닫혀 있어야 한다.
      //   장기 근무는 시작의 의미가 다르므로(여러 날) 막지 않는다.
      // [ISG2] **fail-closed**. 시작시각을 확인하지 못하면 거절한다.
      //   이전 판은 모르면 통과였다 — slot 이 사라졌거나 wdId 가 맞지
      //   않으면 근무가 끝난 뒤에도 좌석이 잡혔다. 좌석·계약 쓰기보다
      //   먼저 선다.
      // [ISG2-BLOCK-START]
      if (!srvIsLongTermInvite(freshData)) {
        const guardToId   = freshData.toId   as string | undefined;
        const guardSlotId = freshData.slotId as string | undefined;
        let guardSlotExists = false;
        let guardSlotData: Record<string, unknown> | undefined;
        if (guardSlotId && guardToId) {
          const guardSlotSnap = await tx.get(
            db.collection("tos").doc(guardToId)
              .collection("slots").doc(guardSlotId));
          guardSlotExists = guardSlotSnap.exists;
          if (guardSlotSnap.exists) guardSlotData = guardSlotSnap.data();
        }
        const guardResolved = srvResolveGuardShiftStart(
          freshData, guardSlotExists, guardSlotData);
        if (!guardResolved.ok) {
          // 운영자가 원인을 볼 수 있게 이유를 남긴다. 사용자에게는
          //   내부 구조를 말하지 않는다 — 할 수 있는 행동만 알려준다.
          console.error(
            "[ISG2] 초대 수락 거절 — 근무 시작시각 미확인 " +
            `reason=${guardResolved.reason} app=${appRef.id}`);
          throw new HttpsError(
            "failed-precondition",
            "근무 일정을 확인할 수 없어 수락할 수 없습니다. " +
            "담당자에게 문의해 주세요.");
        }
        if (Date.now() >= guardResolved.startMs) {
          throw new HttpsError(
            "failed-precondition",
            "근무가 이미 시작되어 수락할 수 없습니다.");
        }
      }
      // [ISG2-BLOCK-END]

      // [P4.4C.2A] 초대 수락도 **새 약속**을 만든다(INVITED → CONFIRMED).
      //   확정 경로와 같은 계약 능력 검사를 지난다 — 초대라는 이유로
      //   우회로를 만들지 않는다. 근로자가 수락 버튼을 누르는 순간이므로
      //   문구는 근로자 쪽이다(고용주 설정 내부를 알려주지 않는다).
      const invBizId = freshData.businessId as string | undefined;
      if (!invBizId) {
        throw new HttpsError("not-found", "사업장 정보를 찾을 수 없습니다.");
      }
      const invBizSnap =
        await tx.get(db.collection("businesses").doc(invBizId));
      const invBlocked = await evaluateContractCapability(
        invBizId, invBizSnap.data(), txReadinessReader(tx)
      );
      // [R7-PAYROLL-POLICY.4] 근태·급여 기준 확인도 같은 자리에서 본다 —
      //   초대 수락이 새 약속을 만드는 두 번째 canonical writer 이기 때문이다.
      //   문구는 근로자 쪽이다(고용주 설정 내부를 알려주지 않는다).
      //
      // [R7-PAYROLL-POLICY.4A] 보는 것은 사업장의 **현재** 기준이 아니라
      //   **이 초대에 고정된 기준**이 확인됐는가다. 초대·제안을 보낸 행위가
      //   그 기준의 확인이므로, 사업장이 그 뒤 기준을 바꿔도 근로자의 수락이
      //   막히지 않는다 — 그리고 수락이 live 기준으로 조건을 덮지도 않는다.
      const invPolicyBlocked = invBlocked ??
        srvApplicationPolicyOwnership(freshData, invBizSnap.data());
      if (invPolicyBlocked) {
        console.warn(
          "[acceptInvitation] 수락 차단 biz=" + invBizId +
            " reason=" + invPolicyBlocked
        );
        throw new HttpsError(
          "failed-precondition",
          "지금은 수락할 수 없는 초대예요.\n잠시 후 다시 확인해주세요."
        );
      }
      // [R1.1-PATCH-1] 수락 시점 fresh 근로자 자격 검증 — accountStatus + restrictedUntil
      // invite 발송 후 상태 변경이 있을 수 있으므로 transaction 내부에서 fresh read
      const freshUserSnap = await tx.get(db.collection("users").doc(callerUid));
      if (!freshUserSnap.exists) {
        throw new HttpsError("not-found", "사용자 정보를 찾을 수 없습니다.");
      }
      const freshUserData = freshUserSnap.data()!;
      // [INVITE-PARITY] 관리자 확정과 **같은 동결 판정**(srvAssertNotDeletingAccount).
      //   이 users 문서는 이미 같은 트랜잭션의 read-set 이라, 탈퇴 freeze 가 먼저
      //   commit 되면 재시도에서 관측된다(확정의 srvAssertAccountNotFrozenInTx 와
      //   같은 fence). 아래 active 검사가 deleting 도 막았지만, 규칙을 한 벌로
      //   두고 이유를 정확히 말하기 위해 공용 판정을 먼저 부른다.
      srvAssertNotDeletingAccount(freshUserData);
      if ((freshUserData.accountStatus as string | undefined) !== "active") {
        throw new HttpsError("failed-precondition", "비활성 계정으로는 초대를 수락할 수 없습니다.");
      }
      const freshRestrictedUntil = freshUserData.restrictedUntil as admin.firestore.Timestamp | undefined;
      if (freshRestrictedUntil && freshRestrictedUntil.toDate() > new Date()) {
        throw new HttpsError("failed-precondition", "현재 플랫폼 제재 중에는 초대를 수락할 수 없습니다.");
      }

      // [CROSS-DOMAIN-R5.2] 신원 확인과 동의는 좌석을 잡기 **전에** 본다.
      //
      //   초대 수락은 직접 확정과 똑같이 CONFIRMED·좌석·계약 의무를 만든다.
      //   그런데 이 경로에는 계정 상태 검사만 있었다. 그 결과 신분증이 없어도
      //   좌석이 잡히고, 동의가 없어 서류 열람은 거부되는데 관리자 Home에는
      //   "계약 미발송" 할 일이 생겼다.
      //
      //   [PII-DOC-R1.5.4] 지원자 기본자료도 여기서 본다.
      //   관리자가 만든 초대는 지원 경로를 거치지 않으므로, 이 문을 열어
      //   두면 onboarding을 통과한 적 없는 사람이 CONFIRMED가 된다.
      //   지원과 같은 contract를 쓴다 — 우회로를 만들지 않는다.
      //   이것은 Payroll Readiness가 아니라 Applicant Onboarding Readiness다.
      //
      //   실패하면 여기서 끝난다: INVITED 그대로, 좌석·카운터·계약·grant 변화 0.
      //   서류를 채우고 **같은 초대로 다시 수락**할 수 있다(마이그레이션 불필요).
      if (freshUserData.isBlacklisted === true) {
        const blReason =
          (freshUserData.blacklistReason as string | undefined) ?? "이용 정책 위반";
        throw new HttpsError(
          "permission-denied", `계정이 제한되어 초대를 수락할 수 없습니다. (사유: ${blReason})`);
      }
      // [PII-DOC-R1.1] writer 없는 users.isForeign 대신 신원 증거에서 파생한다.
      //   지원(callableApplyToTO)과 같은 판정을 써야 "지원은 되는데 초대는
      //   안 되는" 비대칭이 생기지 않는다.
      const acceptIsForeign = srvIsForeignIdentity(freshUserData);
      if (!acceptIsForeign && !freshUserData.passVerifiedAt) {
        throw new HttpsError("failed-precondition", "본인인증 후 초대를 수락할 수 있습니다.");
      }
      if (!freshUserData.idCardImagePath && !freshUserData.idCardImageUrl) {
        throw new HttpsError("failed-precondition", "신분증 등록이 필요합니다.");
      }
      // [ALFIT-AUTH-KAKAO-ONBOARDING.1 · 판정278 §3] 서류 분류 전(unknown) 방어선 — 정상 흐름에서는
      //   신분증 등록이 분류를 정하므로 도달 0. 새 국적 업무 gate 가 아니라 미분류를 내국인으로 접지 않는 장치.
      if (freshUserData["nationalityStatus"] === "unknown") {
        throw new HttpsError("failed-precondition",
          "NATIONALITY_UNCONFIRMED 신분증 또는 외국인등록증을 먼저 등록해 주세요.",
          {reason: "NATIONALITY_UNCONFIRMED"});
      }
      // 단기(슬롯) 근무는 지원 경로와 동일하게 업로드 완료 상태를 요구한다.
      if (appData.slotId && freshUserData.isIdVerified !== true) {
        throw new HttpsError("failed-precondition", "신분증 인증 후 초대를 수락할 수 있습니다.");
      }
      // [PII-DOC-R1.5.4] 지원과 같은 canonical onboarding contract.
      //   실패하면 여기서 끝난다: INVITED 그대로, 좌석·카운터·계약·grant 변화 0.
      //   서류를 채우고 **같은 초대로 다시 수락**할 수 있다.
      const acceptOnbMissing =
        srvMissingApplicantPayoutRegistration(freshUserData);
      if (acceptOnbMissing) {
        throw new HttpsError(
          "failed-precondition",
          srvPayoutRegistrationMessage(acceptOnbMissing));
      }
      // [PII-B4-R1.4 §39] 지원과 같은 세무 축을 같은 자리에서 본다.
      //   한쪽만 막히면 초대 수락이 우회로가 된다.
      if (acceptTaxEnabled) {
        if (!acceptTaxRegistered) {
          throw new HttpsError("failed-precondition",
            srvTaxIdentityGateMessage(ONB_MISSING_TAX_IDENTITY));
        }
        if (srvHasCurrentTaxDocumentMismatch(freshUserData, acceptTaxData)) {
          throw new HttpsError("failed-precondition",
            srvTaxIdentityGateMessage(ONB_TAX_DOCUMENT_MISMATCH));
        }
      }
      //
      // 이 Application에 대한 동의를 지금 받는다 —
      // 다른 Application의 동의를 가져다 쓰지 않는다.
      if (!acceptDocConsentGiven) {
        throw new HttpsError(
          "invalid-argument",
          "소득신고·급여처리 목적 서류 접근에 동의해야 초대를 수락할 수 있습니다."
        );
      }

      // [PII-DOC-R1.5] 초대 수락도 **확정**이다 — 직접 확정과 같은 판정을 쓴다.
      //
      //   R1.2가 확정 경로에 서류 게이트를 세웠을 때 이 경로는 제외됐다
      //   (`[FOLLOWUP-INVITE-DOCUMENT-REVIEW-PARITY]`). 그 결과 관리자가
      //   초대하면 같은 사람이 같은 근무에 같은 약속으로 확정되는데도 서류
      //   판정을 지나지 않았다. entry point가 게이트를 우회하면 게이트가
      //   아니라 권고가 된다.
      //
      //   읽기는 쓰기보다 앞서야 하므로 좌석·카운터를 건드리기 전에 본다.
      //   실패하면 INVITED 그대로다 — 좌석·카운터·계약·grant 변화 0.
      const acceptReviewSnap = await tx.get(
        db.collection(BIZ_DOC_REVIEW_COL)
          .doc(srvBizReviewId(
            (appData.businessId as string | undefined) ?? "", callerUid)));
      // [DOC-LATE-DELETE.7 · B3] 상태 필드 없는 예전 문서는 지금 객체를 직접 본다.
      const acceptUserForReadiness = srvWithLegacyIdCardObject(freshUserData,
        await srvProbeLegacyIdCardObject(freshUserData, callerUid));
      const acceptReadiness = srvResolveMatchingReadiness(
        acceptUserForReadiness, acceptReviewSnap.data());
      if (!acceptReadiness.ready) {
        // [INVITE-PREACCEPT] `reason` 은 관리자용 문구다("지원자 상세에서
        //   확인해주세요"). 수락하는 사람은 근로자다 — 근로자가 할 수 있는
        //   다음 행동으로 말하고, 화면이 분기할 수 있게 코드를 싣는다.
        //   판정은 위 readiness 그대로다(새 기준을 만들지 않는다).
        const acceptReadinessCode = srvInviteAcceptReadiness(
          freshData, acceptUserForReadiness, acceptReviewSnap.data());
        throw new HttpsError(
          "failed-precondition",
          SRV_INVITE_READINESS_WORKER_MESSAGE[acceptReadinessCode] ??
            "사업장이 서류를 확인하고 있어요. 확인이 끝나면 수락할 수 있어요.",
          {inviteAcceptReadiness: acceptReadinessCode});
      }

      // [6.1 INV-03] 트랜잭션 fresh read에서 selectedWorkType 추출 — 카운터 업데이트용
      const freshSelectedWorkType = freshData.selectedWorkType as string | undefined;

      // [SYSTEM-INTEGRATION-R2.1] Seat Commit 겹침 계약.
      //
      //   이 경로에는 겹치는 CONFIRMED 차단만 있었고(아래 별도 루프),
      //   겹치는 PENDING/INVITED를 접는 정리가 없었다. 지원 경로에서는
      //   자동취소되는 관계가 초대 경로에서는 그대로 살아남아, 근로자에게
      //   수락할 수 없는 초대가 계속 보이고 그 자리의 pending 카운터도 남았다.
      //   지원 승인·확정과 **같은 helper**를 쓴다.
      const acceptOverlapPlan = await srvCollectSeatCommitOverlap(tx, {
        applicantUid: callerUid,
        applicationId,
        fd: freshData,
      });

      // [CROSS-DOMAIN-R5.3B] 다른 업무 제안(B) 수락 — 원 지원(A)을 같은 commit에서 끝낸다.
      //
      //   A와 B가 모두 살아 있으면 같은 날 같은 슬롯에 같은 사람이 두 줄로
      //   남는다. 관리자 화면의 대기 인원도 그 사람을 두 번 센다.
      //   그래서 B의 좌석과 A의 종료는 하나의 commit boundary 안에 있다:
      //   B CONFIRMED + A PENDING ❌ / A AUTO_CANCELED + B INVITED ❌
      //
      //   sourceApplicationId는 제안 시점에 **서버가** 적어둔 값만 읽는다 —
      //   수락 요청 payload는 이 관계를 바꾸지 못한다.
      const reassignOfferKind = freshData.offerKind as string | undefined;
      const reassignSourceId  = freshData.sourceApplicationId as string | undefined;
      let reassignSourceRef: FirebaseFirestore.DocumentReference | null = null;
      let reassignSourceData: FirebaseFirestore.DocumentData | null = null;
      let reassignSourceActive = false;
      if (reassignOfferKind === "ALTERNATIVE_WORK") {
        if (!reassignSourceId || !freshData.toId || !freshData.slotId) {
          throw new HttpsError(
            "failed-precondition", "제안 정보가 손상되어 수락할 수 없습니다.");
        }
        const reassignSrcRef = db.collection("applications").doc(reassignSourceId);
        const reassignSrcSnap = await tx.get(reassignSrcRef);
        if (!reassignSrcSnap.exists) {
          throw new HttpsError(
            "failed-precondition", "원 지원서를 찾을 수 없어 제안을 수락할 수 없습니다.");
        }
        const reassignSrcData = reassignSrcSnap.data()!;
        // 서버가 적은 관계라도 같은 사람·같은 근무 단위인지 여기서 다시 본다.
        const reassignSameParty =
          (reassignSrcData.uid as string | undefined) === callerUid &&
          (reassignSrcData.businessId as string | undefined) ===
            (freshData.businessId as string | undefined) &&
          (reassignSrcData.toId as string | undefined) ===
            (freshData.toId as string | undefined) &&
          (reassignSrcData.slotId as string | undefined) ===
            (freshData.slotId as string | undefined) &&
          (reassignSrcData.workDate as admin.firestore.Timestamp | undefined)
            ?.toMillis() ===
            (freshData.workDate as admin.firestore.Timestamp | undefined)
              ?.toMillis();
        if (!reassignSameParty) {
          throw new HttpsError(
            "failed-precondition", "제안 정보가 일치하지 않아 수락할 수 없습니다.");
        }
        const reassignSrcStatus = (reassignSrcData.status as string | undefined) ?? "";
        if (reassignSrcStatus === "PENDING") {
          reassignSourceActive = true;
        } else if (!["AUTO_CANCELED", "CANCELED", "REJECTED", "EXPIRED"]
          .includes(reassignSrcStatus)) {
          // 이미 확정/계약 단계면 이 수락은 그 약속과 충돌한다 — 조용히 접지 않는다.
          throw new HttpsError(
            "failed-precondition", "원 지원이 이미 확정되어 제안을 수락할 수 없습니다.");
        }
        reassignSourceRef  = reassignSrcRef;
        reassignSourceData = reassignSrcData;
        // A는 한 가지 규칙으로만 끝난다 — 일반 겹침 정리 대상에서 뺀다.
        //   (같은 슬롯이라 시간이 겹치면 SCHEDULE_CONFLICT로도 잡힌다.
        //    그러면 근로자 이력에 사유가 두 벌 생기고 표현도 달라진다.)
        acceptOverlapPlan.toCancel =
          acceptOverlapPlan.toCancel.filter((d) => d.id !== reassignSourceId);
      }

      // [BUG-10 수정] 수락 시점에 TO 상태 재검증 — 초대 발송 후 TO가 삭제/마감된 경우 차단
      // [BUG-11 수정] FULL 상태도 차단 — callableInviteWorker(BUG-09)와 동일 정책 적용
      if (toId) {
        const freshTo = await tx.get(db.collection("tos").doc(toId));
        if (!freshTo.exists) {
          throw new HttpsError("failed-precondition", "공고가 삭제되어 초대를 수락할 수 없습니다.");
        }
        const freshToStatus = (freshTo.data()!.status as string | undefined) ?? "";
        // [INVITE-CAPACITY] 정원을 보는 단위는 **모집 단위**다(지원 경로
        //   [SYSTEM-INTEGRATION-R2.2] 와 같은 규칙).
        //   슬롯 공고: 아래 슬롯 합계·업무 정원 가드가 트랜잭션 안에서 이 초대가
        //     들어갈 자리를 직접 본다. 공고 FULL·공고 합계는 **열린 날짜들의
        //     파생 신호**라(만료 날짜의 필요 인원은 TO-M-06 이 빼고, 확정 수는
        //     모든 날짜를 센다) 다른 날짜의 사정으로 이 날짜 초대를 막는다.
        //     불변식: 모든 좌석 writer 가 단위 정원(업무·슬롯)을 tx 안에서 지키면
        //     공고 확정 합 ≤ 단위 필요 합이 따라 나온다 — 합계 가드는 중복이다.
        //   슬롯 없는 공고: 공고 자체가 모집 단위다 — FULL·합계 가드를 그대로 쓴다.
        const acceptIsSlotBased = typeof slotId === "string" && slotId.length > 0;
        if (freshToStatus === "FULL" && !acceptIsSlotBased) {
          throw new HttpsError("failed-precondition", "마감 또는 정원 초과된 공고의 초대는 수락할 수 없습니다.");
        }
        // [INVITE-LIFECYCLE] 모집 종료는 동의·검토와 같은 함수로 본다. 공개
        //   지원 접수의 자동 마감(ALL_SLOTS_EXPIRED 등, closedBy 없음)은
        //   이미 발송된 초대를 끝내지 않는다 — 유효 기한까지 수락할 수 있다.
        const toEnded = srvInviteRecruitClosureBlock(
          freshTo.data()!, undefined, undefined);
        if (toEnded) throw new HttpsError("failed-precondition", toEnded);
        // [CAPACITY-FIX §22] numeric guard — status 문자열 race condition 보완
        const freshToData = freshTo.data()!;
        const toRequired  = (freshToData.totalRequired  as number | undefined) ?? 0;
        const toConfirmed = (freshToData.totalConfirmed as number | undefined) ?? 0;
        if (!acceptIsSlotBased && toRequired > 0 && toConfirmed >= toRequired) {
          throw new HttpsError("failed-precondition", "정원이 초과되어 초대를 수락할 수 없습니다.");
        }
        // [CAPACITY-FIX §22] 슬롯 레벨 numeric guard + [§8.1B.1] workType 정원 재검증
        if (slotId) {
          const freshSlot = await tx.get(
            db.collection("tos").doc(toId).collection("slots").doc(slotId)
          );
          if (freshSlot.exists) {
            const freshSlotData = freshSlot.data()!;
            const rawWDs = (freshSlotData.workDetails as unknown[] | undefined) ?? [];
            // [R2 FINAL SEMANTIC] 슬롯/업무 단위 **모집 종료** 재검증.
            //
            //   TO 레벨 마감(CLOSED)만 막고 있었다. 관리자가 특정 날짜 슬롯만
            //   마감(callableCloseSlots)하거나 한 업무만 마감한 경우, 그 초대가
            //   그대로 수락돼 종료된 모집 단위에 확정자가 생겼다.
            //   DEV 실측으로 확인된 구멍이다 — 정원과 무관하므로 정원 guard가
            //   잡지 못한다(필요 2 / 확정 0 / 마감이면 정원은 남아 있다).
            //   [INVITE-LIFECYCLE] 수동 마감·사유 없는 closed 는 계속 막는다.
            //   지원 마감 시각의 자동 마감(TIME_EXPIRED)만은 이미 발송된 초대를
            //   끝내지 않는다 — 동의·검토와 같은 판정(srvInviteRecruitClosureBlock).
            const acceptWdId = freshData.wdId as string | undefined;
            const unitEnded = srvInviteRecruitClosureBlock(
              freshToData, freshSlotData as Record<string, unknown>, acceptWdId);
            if (unitEnded) throw new HttpsError("failed-precondition", unitEnded);
            const slotTotalReq = rawWDs.reduce((sum: number, wd: unknown) => {
              const wdMap = wd as Record<string, unknown>;
              return sum + ((wdMap.requiredCount as number | undefined) ?? 0);
            }, 0);
            const slotConfirmed = (freshSlotData.confirmedCount as number | undefined) ?? 0;
            if (slotTotalReq > 0 && slotConfirmed >= slotTotalReq) {
              throw new HttpsError("failed-precondition", "슬롯 정원이 초과되어 초대를 수락할 수 없습니다.");
            }
            // [§8.1B.1] workType별 정원 재검증 — 같은 슬롯 내 특정 업무 FULL 차단
            // [Phase 8.1E.5] getWorkDetailCount() 사용 — workTypeCounts 제거
            // [CROSS-DOMAIN-R5.3B] 정원을 보는 단위는 **이 수락이 들어가는
            //   WorkDetail**이다. 이전에는 workType 이름으로 찾아 첫 항목만 보고
            //   break했다. 한 슬롯에 같은 이름의 업무가 둘 있으면(오전 파트 /
            //   오후 파트 — 다른 업무 제안이 정확히 그 모양이다) 수락하는 자리가
            //   아니라 엉뚱한 자리의 정원을 본다.
            //   wdId가 있으면 그것으로 찾고, 없을 때만 legacy workType 폴백.
            if (acceptWdId || freshSelectedWorkType) {
              const acceptTargetWd = acceptWdId ?
                (rawWDs as Record<string, unknown>[])
                  .find((w) => w["wdId"] === acceptWdId) :
                (rawWDs as Record<string, unknown>[])
                  .find((w) => w["workType"] === freshSelectedWorkType);
              if (acceptTargetWd) {
                const wtReq = (acceptTargetWd["requiredCount"] as number | undefined) ?? 0;
                const {confirmedCount: wtConf} = getWorkDetailCount(
                  freshSlotData as Record<string, unknown>, acceptTargetWd);
                if (wtReq > 0 && wtConf >= wtReq) {
                  const wtName =
                    (acceptTargetWd["workType"] as string | undefined) ??
                    freshSelectedWorkType ?? "해당";
                  throw new HttpsError(
                    "failed-precondition",
                    `${wtName} 업무 정원이 초과되었습니다. (${wtConf}/${wtReq}명)`
                  );
                }
              }
            }
          }
        } else if (freshSelectedWorkType) {
          // [§8.1B.1] non-slot TO: workType별 정원 재검증
          const confCounts = freshToData.workTypeConfirmedCounts as Record<string, number> | undefined;
          const wtConf = (confCounts?.[freshSelectedWorkType]) ?? 0;
          const toWDs = (freshToData.workDetails as Record<string, unknown>[] | undefined) ?? [];
          for (const wd of toWDs) {
            if (wd.workType !== freshSelectedWorkType) continue;
            const wtReq = (wd.requiredCount as number | undefined) ?? 0;
            if (wtReq > 0 && wtConf >= wtReq) {
              throw new HttpsError(
                "failed-precondition",
                `${freshSelectedWorkType} 업무 정원이 초과되었습니다. (${wtConf}/${wtReq}명)`
              );
            }
            break;
          }
        }
      }

      // [§8.1B.1 OVERLAP-GUARD] 트랜잭션 내 시간 겹침 최종 재검증 — race condition 차단
      // 사전 검사(step 4)와 트랜잭션 사이에 다른 수락이 커밋되는 경우 감지.
      // tx.get(query)를 트랜잭션 읽기 집합에 포함 → 문서 변경 시 트랜잭션 재시도 보장.
      const txFreshStart = (freshData.startTime as string | undefined) ?? "";
      const txFreshEnd   = (freshData.endTime   as string | undefined) ?? "";
      const txFreshWorkDateTs = freshData.workDate as admin.firestore.Timestamp | undefined;
      if (txFreshStart && txFreshEnd && txFreshWorkDateTs) {
        // [server_297 · H3 같은 꼴] 같은 거래에서 끝까지(예전 limit 200 한 페이지 — 이력이 많으면 겹침을 놓쳤다)
        const txConflictAll = await srvQueryAllDocs(db.collection("applications")
          .where("uid", "==", callerUid)
          .where("status", "in", ["CONFIRMED", "CONTRACT_PENDING"]), 200, 2000, (qq) => tx.get(qq));
        if (txConflictAll.truncated) {
          throw new HttpsError("failed-precondition", "근무 일정 겹침을 확인하지 못했습니다. 관리자에게 문의해 주세요.",
            {code: "OVERLAP_CHECK_INCOMPLETE"});
        }
        const txConflictSnap = {docs: txConflictAll.docs};
        const txWorkDateMs = txFreshWorkDateTs.toMillis();
        const txDayNum = kstDayNum(txWorkDateMs);
        for (const doc of txConflictSnap.docs) {
          if (doc.id === applicationId) continue;
          const cData = doc.data();
          const cStart = (cData.startTime as string | undefined) ?? "";
          const cEnd   = (cData.endTime   as string | undefined) ?? "";
          if (!_hasTimeOverlap(txFreshStart, txFreshEnd, cStart, cEnd)) continue;
          const cWorkDateTs = cData.workDate as admin.firestore.Timestamp | undefined;
          if (!cWorkDateTs) continue;
          if (kstDayNum(cWorkDateTs) !== txDayNum) continue;
          throw new HttpsError(
            "failed-precondition",
            `해당 시간대(${txFreshStart}~${txFreshEnd})에 이미 확정된 근무가 있어 수락할 수 없습니다.`
          );
        }
      }

      // [R2.1] 겹치는 관심 상태 정리 — 지원 경로와 같은 계약.
      srvApplySeatCommitOverlap(tx, acceptOverlapPlan, {
        applicationId,
        nowTs: confirmedAt,
      });

      // [R5.3B] A 종료 — 근로자가 마음을 바꾼 게 아니라 제안을 받아들인 결과다.
      //   reliability 패널티 없음 / noShow 없음 / 취소 횟수 누적 없음.
      //   worker-facing 표현은 '지원 취소'가 아니라 '다른 업무로 확정됨'이며,
      //   그 판정 근거가 cancelReason = REASSIGNMENT_ACCEPTED 하나다.
      if (reassignSourceActive && reassignSourceRef) {
        tx.update(reassignSourceRef, {
          status: "AUTO_CANCELED",
          canceledAt: confirmedAt,
          cancelReason: "REASSIGNMENT_ACCEPTED",
          reassignedToApplicationId: applicationId,
          reassignedAt: confirmedAt,
          statusHistory: admin.firestore.FieldValue.arrayUnion({
            status: "AUTO_CANCELED",
            at: confirmedAt,
            by: "SYSTEM",
            action: "REASSIGNMENT_ACCEPTED",
            reason: "REASSIGNMENT_ACCEPTED",
            reassignedToApplicationId: applicationId,
          }),
        });
      }

      // [CROSS-DOMAIN-R5.2] 동의는 commitment와 **같은 트랜잭션**에 쓴다.
      //   좌석은 잡혔는데 동의 기록만 없는 상태가 생기지 않게 한다.
      // [CONSENT-R4 · O3 새 세대] 같은 세대(v4 · invite-v2)의 유효한 동의가 이미 있으면
      //   (초대 사전 동의 t0 등) Given/Version/At 을 **바꾸지 않는다** — 최초 동의 시각 보존.
      //   수락 사건은 confirmedAt·statusHistory 에만 두고, 이번 수락 화면에서 본 판본은
      //   이력의 consentShownVersion 으로 남긴다. 동의가 없거나 은퇴 판본·결손·미래 시각이면
      //   이번에 본 판본으로 새로 기록하고, 덮어쓰는 기존 값은 같은 이력 줄에 원시 증거로 남긴다.
      // [CONSENT-R4b] 동의 전용 writer 와 같은 '같은 세대 유효' 판정(At 유효·비미래 포함).
      //   판정 시각 = max(confirmedAt, 트랜잭션 안 지금) — confirmedAt 은 트랜잭션 **앞**에서 정해져
      //   그 사이 동의 전용 writer 가 쓴 정상 At 을 '미래'로 보고 덮지 않게 한다(r4b 하위 시험 관찰).
      const acceptConsentPlan = srvInviteAcceptConsentPlan(
        freshData, Math.max(confirmedAt.toMillis(), Date.now()));
      const acceptUpdate: Record<string, unknown> = {
        status:      "CONFIRMED",
        confirmedAt,
        statusHistory: admin.firestore.FieldValue.arrayUnion({
          status: "CONFIRMED", at: confirmedAt, by: callerUid, action: "INVITE_ACCEPTED",
          consentPreserved: acceptConsentPlan.preserve,
          consentPlanReason: acceptConsentPlan.reason,
          ...(acceptConsentVersion !== null ?
            {consentShownVersion: acceptConsentVersion} : {}),
          ...(acceptConsentPlan.preserve ? {} : srvPrevConsentEvidence(freshData)),
        }),
        // [INVITE-PARITY] 관리자 확정과 같은 근거를 남긴다(AUDIT-X11). 판정은
        //   위에서 **이 트랜잭션이 읽은** 근로자·검토 문서로 냈다 — 그 둘로
        //   만든 근거라서 commit 시점의 사실과 어긋나지 않는다.
        ...srvBuildMatchingProvenance(
          (freshData.businessId as string | undefined) ?? "",
          freshUserData, acceptReviewSnap.data(), acceptReadiness),
      };
      const acceptNewConsent: Record<string, unknown> = {
        documentAccessConsentGiven: true,
        documentAccessConsentAt: confirmedAt,
        // legacy 필드도 함께 세운다 — 기존 소비자(grant 조건)가 둘 다 본다.
        //   canonical은 documentAccessConsentGiven이고, 그 문구가 신분증
        //   접근을 포함하므로 여기서 파생시킨다.
        idCardConsentGiven: true,
        idCardConsentAt: confirmedAt,
        documentAccessConsentSource: "INVITE_ACCEPT",
        // [CONSENT-R4b · C-R4-2] 새 명시 동의 — 낡은 승계 parent 는 canonical 에서 지운다
        //   (이전 값은 위 이력 줄의 prevConsentInheritedFrom 으로 남는다).
        ...(freshData["documentAccessConsentInheritedFrom"] !== undefined ?
          {documentAccessConsentInheritedFrom: admin.firestore.FieldValue.delete()} : {}),
      };
      if (!acceptConsentPlan.preserve) {
        Object.assign(acceptUpdate, acceptNewConsent);
        //사용자가 실제로 본 문구의 버전만 기록한다(없으면 쓰지 않는다).
        if (acceptConsentVersion !== null) {
          acceptUpdate["documentAccessConsentVersion"] = acceptConsentVersion;
        }
      }
      // [R7-PAYROLL-POLICY.4] 초대 시점에 이미 찍혀 있으면 **그대로 둔다.**
      //   근로자가 보고 수락한 조건이 그것이기 때문이다. 없는 경우(이 배포
      //   이전에 보낸 초대)만 지금 찍는다 — 신규 약속에 snapshot 이 없는
      //   상태로 남겨 두지 않는다.
      //
      // [R7-PAYROLL-POLICY.4A] 이 경로에서는 **확인 기록을 쓰지 않는다.**
      //   호출자가 근로자이므로 `acknowledgedBy` 에 적을 사업장 측 행위자가
      //   없다. 대신 위 gate 가 "이 기준 == 사업장이 지금 확인한 기준" 을
      //   이미 검증했다 — 그것이 이 약속의 ownership 근거다.
      if (freshData["attendancePolicySnapshot"] == null) {
        const acceptPolicySnap =
          srvBuildAttendancePolicySnapshot(invBizSnap.data());
        if (acceptPolicySnap != null) {
          acceptUpdate["attendancePolicySnapshot"] = acceptPolicySnap;
        }
      }
      tx.update(appRef, acceptUpdate);

      // [R5.3B] A가 잡고 있던 대기 자리도 이 commit에서 돌려준다.
      //   A와 B는 같은 TO·같은 슬롯이므로(위에서 동일성 확인) 같은 문서를
      //   두 번 쓰지 않고 B의 감소와 합쳐서 한 번에 반영한다.
      const reassignPendingBack = reassignSourceActive ? 1 : 0;
      const reassignSourceWdId = reassignSourceActive ?
        (reassignSourceData?.wdId as string | undefined) : undefined;

      if (toId) {
        // [6.1 INV-03] TO 카운터: totalConfirmed +1 + totalPending -1 + (slot 없을 때) workTypeConfirmedCounts +1
        // [Phase 8.1E.2A] INVITED → CONFIRMED: totalPending -1 (INVITED 생성 시 +1 했으므로 대칭 감소)
        const toUpdate: Record<string, unknown> = {
          totalConfirmed: admin.firestore.FieldValue.increment(1),
          totalPending:   admin.firestore.FieldValue.increment(
            -1 - reassignPendingBack), // [Phase 8.1E.2A] + [R5.3B] A분
        };
        if (!slotId && freshSelectedWorkType) {
          toUpdate[`workTypeConfirmedCounts.${freshSelectedWorkType}`] = admin.firestore.FieldValue.increment(1);
        }
        tx.update(db.collection("tos").doc(toId), toUpdate);

        if (slotId) {
          // [6.1 INV-03] 슬롯 카운터: confirmedCount +1
          // [Phase 8.1E.5] workTypeCounts 제거 — workDetailCounts canonical
          // [Phase 8.1E.2A] INVITED → CONFIRMED: pendingCount -1 (대칭 감소)
          const slotUpdate: Record<string, unknown> = {
            confirmedCount: admin.firestore.FieldValue.increment(1),
            pendingCount:   admin.firestore.FieldValue.increment(
              -1 - reassignPendingBack), // [Phase 8.1E.2A] + [R5.3B] A분
          };
          // [Phase 8.1E.2] wdId canonical counter dual-write
          const inviteAcceptWdId = freshData.wdId as string | undefined;
          if (inviteAcceptWdId) {
            slotUpdate[`workDetailCounts.${inviteAcceptWdId}.confirmedCount`] =
              admin.firestore.FieldValue.increment(1);
            slotUpdate[`workDetailCounts.${inviteAcceptWdId}.pendingCount`] =
              admin.firestore.FieldValue.increment(-1); // [Phase 8.1E.2A]
          }
          // [R5.3B] A의 업무(wdId)는 B와 다른 자리다 — 그 자리의 대기도 내린다.
          if (reassignSourceWdId && reassignSourceWdId !== inviteAcceptWdId) {
            slotUpdate[`workDetailCounts.${reassignSourceWdId}.pendingCount`] =
              admin.firestore.FieldValue.increment(-1);
          }
          tx.update(db.collection("tos").doc(toId).collection("slots").doc(slotId), slotUpdate);
        }
      }
      // [L56 r5] 관리자에게 수락 알림 — 수락과 같은 거래의 작업(예전: 커밋 뒤 .catch 로 삼킴).
      {
        const invitedBy  = appData.invitedBy  as string | undefined;
        const toTitle    = (appData.toTitle   as string | undefined) ?? (toId ?? "업무");
        const workerName = acceptWorkerName;
        // [CALLER1-PATCH] 딥링크 navigation 식별자 — wdId 우선(Phase 8.1E canonical), legacy composite 보완
        const navWdId    = appData.wdId              as string | undefined;
        const navWt      = appData.selectedWorkType  as string | undefined;
        const navSt      = appData.startTime         as string | undefined;
        const navEt      = appData.endTime           as string | undefined;
        const navWdKey   = (navWt && navSt && navEt) ? `${navWt}_${navSt}_${navEt}` : undefined;
        const acceptIsReassign =
          (appData.offerKind as string | undefined) === "ALTERNATIVE_WORK";
        const acceptOfferId = appData.offerId as string | undefined;
        const acceptSourceAppId = appData.sourceApplicationId as string | undefined;
        const acceptOfferedWorkType =
          (appData.selectedWorkType as string | undefined) ?? "업무";
        if (invitedBy) {
          {
            const accJobRef = db.collection(NOTIF_JOB_COL).doc();
            tx.create(accJobRef, srvNotificationJobDoc("direct", {
              sourceKind: "toInviteAccepted",
              sourceId: applicationId,
              recipientUid: invitedBy,
              notificationId: `toInviteAccepted_${applicationId}_${accJobRef.id}`,
              payload: {
          userId:    invitedBy,
          type:      acceptIsReassign ? "workReassignmentAccepted" : "toInviteAccepted",
          title:     acceptIsReassign ?
            "제안한 업무로 확정됐습니다" : "초대를 수락했습니다 ✅",
          body:      acceptIsReassign ?
            `${workerName}님이 '${acceptOfferedWorkType}' 업무 제안을 수락했습니다. ` +
              "기존 지원은 자동으로 정리됐습니다." :
            `${workerName}님이 '${toTitle}' 근무 초대를 수락했습니다.`,
          data: {
            applicationId,
            businessId: appData.businessId,
            ...(toId     ? {toId}                   : {}),
            ...(navWdId  ? {wdId: navWdId}          : {}),
            ...(navWdKey ? {workDetailId: navWdKey}  : {}),
            ...(acceptIsReassign && acceptOfferId ? {offerId: acceptOfferId} : {}),
            ...(acceptIsReassign && acceptSourceAppId ?
              {sourceApplicationId: acceptSourceAppId} : {}),
            action: "applicationDetail",
          },
          isRead:    false,
          createdAt: admin.firestore.FieldValue.serverTimestamp(),
          readAt:    null,
        },
            }));
          }
        }
      }
    });

    // [L56 r5] 관리자 수락 알림은 위 거래의 작업이 만든다 — 커밋 뒤 알림 쓰기 0.

    // [PII-B4-R1] 신분증 pre-consent grant 제거 — 확정 경로와 같다.
    //   수락은 근무 약속이지 신분증 열람 사유가 아니다.

    return {success: true};
  }
);

// ── callableDeclineTOInvitation ───────────────────────────────────────────────
// 근로자가 TO 초대를 거절한다. INVITED → REJECTED
// Input : { applicationId }
// Output: { success }
export const callableDeclineTOInvitation = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);

    const {applicationId} = request.data as {applicationId: string};
    if (!applicationId || typeof applicationId !== "string") {
      throw new HttpsError("invalid-argument", "applicationId가 필요합니다.");
    }

    const appRef  = db.collection("applications").doc(applicationId);
    const appSnap = await appRef.get();
    if (!appSnap.exists) throw new HttpsError("not-found", "초대를 찾을 수 없습니다.");
    const appData = appSnap.data()!;

    // ── 1. 초대 대상 본인 검증 ───────────────────────────────────────────────
    if ((appData.uid as string | undefined) !== callerUid) {
      throw new HttpsError("permission-denied", "본인의 초대만 거절할 수 있습니다.");
    }

    // ── 2. 상태 검증 ─────────────────────────────────────────────────────────
    const currentStatus = appData.status as string | undefined;
    if (currentStatus === "REJECTED") return {success: true};
    if (currentStatus === "CONFIRMED") {
      throw new HttpsError("failed-precondition", "이미 수락된 초대는 거절할 수 없습니다.");
    }
    // [INVITE-DECLINE-INTENT] 사업장이 이미 철회한 초대는 거절로 덮지 않는다. 구 앱은
    //   e.message 를 그대로 띄우므로 상태 코드(CANCELED)를 문구에 넣지 않는다.
    if (currentStatus === "CANCELED") {
      throw new HttpsError("failed-precondition",
        "사업장이 이미 정리한 초대예요. 목록을 새로고침해 주세요.",
        {code: "INVITE_ALREADY_WITHDRAWN"});
    }
    if (currentStatus !== "INVITED" && currentStatus !== "EXPIRED") {
      throw new HttpsError("failed-precondition", `처리할 수 없는 상태입니다: ${currentStatus}`);
    }

    // ── 2b·3. [INVITE-DECLINE-INTENT] 판정과 쓰기를 **한 트랜잭션**에서 ─────────
    //
    //   이전에는 상태를 맨 위에서 한 번 읽고 batch 로 썼다. 그 사이 사업장이 초대를
    //   철회(CANCELED)하거나 근로자가 수락하면 그 결과를 근로자 거절(REJECTED)로 덮고
    //   대기 집계를 한 번 더 뺐다. 이제 지원서·공고·슬롯을 트랜잭션 안에서 다시 읽고
    //   판정한 뒤에만 쓴다. 읽기가 실패하면 throw — 쓰기 0.
    //
    //   의도 표시(declineIntent):
    //     · 없음(1.0.21 이하 구 앱) — 구 앱은 정원이 찼거나 끝난·모르는 초대에 "초대 정리"를
    //       띄우고 이 callable 로 보냈다. 서버 기록은 근로자의 명시 거절과 같아
    //       (INVITE_DECLINED) 그 근로자는 같은 업무의 재초대 후보에서 빠진다. 그래서
    //       **열린 초대만** 거절로 기록하고(그때 구 앱도 "거절"이라고 말했다), 나머지는
    //       쓰지 않고 업데이트를 안내한다. 문구는 구 앱이 e.message 를 그대로 띄우므로
    //       접두어 없이 쓴다.
    //     · "EXPLICIT"(새 앱) — 상태를 정확히 보여 준 뒤의 근로자 결정이다. 정원 찬·
    //       확인 불가 초대의 거절은 정당하다. 다만 사업장 쪽에서 이미 **끝난** 초대
    //       (closed)는 근로자 거절로 기록하지 않는다(새 앱은 그 카드에 거절 버튼이 없다 —
    //       오래된 화면에서 온 요청이다).
    const declineIntent = (request.data as {declineIntent?: unknown}).declineIntent;
    const explicit = declineIntent === "EXPLICIT";
    const rejectedAt = admin.firestore.Timestamp.now();
    // [Phase 8.1E.2A] INVITED → REJECTED: pendingCount -1 (INVITED 생성 시 +1 했으므로 대칭 감소)
    // EXPIRED → REJECTED: auto-expire 시 이미 -1 했으므로 추가 감소 없음
    const declineToId   = appData.toId   as string | undefined;
    const declineSlotId = appData.slotId as string | undefined;
    // [Phase 8.1E.5] declineWorkType 제거 (workTypeCounts 삭제로 불필요)
    const declineWdId   = appData.wdId   as string | undefined;
    // [L56 r5] 관리자 거절 알림을 거절 거래의 작업으로 — 이름은 거래 직전(예전: 커밋 뒤 · 같은 helper).
    const declineWorkerName = await srvResolveApplicantName(appData, appData.uid as string | undefined);
    const queueDeclineNotice = (tx: FirebaseFirestore.Transaction): void => {
      const invitedBy  = appData.invitedBy     as string | undefined;
      const toId       = appData.toId          as string | undefined;
      const toTitle    = (appData.toTitle      as string | undefined) ?? (toId ?? "업무");
      const workerName = declineWorkerName;
      // [CALLER1-PATCH] 딥링크 navigation 식별자 — wdId 우선(Phase 8.1E canonical), legacy composite 보완
      const navWdId    = appData.wdId              as string | undefined;
      const navWt      = appData.selectedWorkType  as string | undefined;
      const navSt      = appData.startTime         as string | undefined;
      const navEt      = appData.endTime           as string | undefined;
      const navWdKey   = (navWt && navSt && navEt) ? `${navWt}_${navSt}_${navEt}` : undefined;
      const declineIsReassign =
        (appData.offerKind as string | undefined) === "ALTERNATIVE_WORK";
      const declineOfferId = appData.offerId as string | undefined;
      const declineSourceAppId = appData.sourceApplicationId as string | undefined;
      const declineOfferedWorkType =
        (appData.selectedWorkType as string | undefined) ?? "업무";
      if (!invitedBy) return;
      {
        const decJobRef = db.collection(NOTIF_JOB_COL).doc();
        tx.create(decJobRef, srvNotificationJobDoc("direct", {
          sourceKind: "toInviteDeclined",
          sourceId: applicationId,
          recipientUid: invitedBy,
          notificationId: `toInviteDeclined_${applicationId}_${decJobRef.id}`,
          payload: {
          userId:    invitedBy,
          type:      declineIsReassign ? "workReassignmentDeclined" : "toInviteDeclined",
          title:     declineIsReassign ?
            "제안한 업무를 거절했습니다" : "초대를 거절했습니다",
          body:      declineIsReassign ?
            `${workerName}님이 '${declineOfferedWorkType}' 업무 제안을 거절했습니다. ` +
              "기존 지원은 그대로 대기 중입니다." :
            `${workerName}님이 '${toTitle}' 근무 초대를 거절했습니다.`,
          data: {
            applicationId,
            businessId: appData.businessId,
            ...(toId     ? {toId}                   : {}),
            ...(navWdId  ? {wdId: navWdId}          : {}),
            ...(navWdKey ? {workDetailId: navWdKey}  : {}),
            ...(declineIsReassign && declineOfferId ? {offerId: declineOfferId} : {}),
            ...(declineIsReassign && declineSourceAppId ?
              {sourceApplicationId: declineSourceAppId} : {}),
            action: "applicationDetail",
          },
          isRead:    false,
          createdAt: admin.firestore.FieldValue.serverTimestamp(),
          readAt:    null,
        },
        }));
      }
    };
    const outcome = await db.runTransaction(async (tx): Promise<"REJECTED" | "ALREADY" | "EXPIRED"> => {
      const fresh = await tx.get(appRef);
      if (!fresh.exists) throw new HttpsError("not-found", "초대를 찾을 수 없습니다.");
      const f = fresh.data()!;
      if ((f.uid as string | undefined) !== callerUid) {
        throw new HttpsError("permission-denied", "본인의 초대만 거절할 수 있습니다.");
      }
      const st = f.status as string | undefined;
      if (st === "REJECTED") return "ALREADY";
      if (st === "CANCELED") {
        throw new HttpsError("failed-precondition",
          "사업장이 이미 정리한 초대예요. 목록을 새로고침해 주세요.",
          {code: "INVITE_ALREADY_WITHDRAWN"});
      }
      if (st === "CONFIRMED" || st === "CONTRACT_PENDING") {
        throw new HttpsError("failed-precondition", "이미 수락된 초대는 거절할 수 없습니다.");
      }
      if (st !== "INVITED" && st !== "EXPIRED") {
        throw new HttpsError("failed-precondition", "지금은 이 초대를 처리할 수 없어요. 목록을 새로고침해 주세요.");
      }
      // [INVITE-DECLINE-TERMINAL] 만료는 근로자 거절이 아니다. 이전에는 EXPIRED → REJECTED
      //   (INVITE_DECLINED)로 덮었다 — 끝난 초대가 근로자 결정으로 바뀌었다. 쓰지 않는다.
      if (st === "EXPIRED") {
        throw new HttpsError("failed-precondition",
          "이미 기한이 지나 만료된 초대예요. 목록을 새로고침해 주세요.",
          {code: "INVITE_ALREADY_EXPIRED"});
      }
      // INVITED 인데 기한이 지났다 — 스케줄러가 아직 정리하지 않은 만료다. 거절로 쓰지 않고,
      //   **기존 만료 writer**(processExpiredTOInvitations 와 같은 helper·같은 기준 inviteExpiresAt)로
      //   만료를 기록한다. helper 는 INVITED 일 때만 전이한다(멱등 — 대기 반납 정확히 한 번).
      const exp = f.inviteExpiresAt as admin.firestore.Timestamp | undefined;
      if (exp && typeof exp.toMillis === "function" && exp.toMillis() <= Date.now()) {
        await srvTerminateWaitingApplicationInTx(tx, appRef, {
          expectStatus: "INVITED",
          status: "EXPIRED",
          action: "AUTO_EXPIRE",
          at: rejectedAt,
          fields: {expiredAt: rejectedAt},
        });
        return "EXPIRED";
      }
      // INVITED
      if (declineSlotId && declineToId) {
        const toRef = db.collection("tos").doc(declineToId);
        const slotRef = toRef.collection("slots").doc(declineSlotId);
        const [toS, slotS] = await Promise.all([tx.get(toRef), tx.get(slotRef)]);
        const proj = srvInviteUnitProjection(
          toS.exists ? toS.data() : undefined,
          slotS.exists ? slotS.data() : undefined,
          declineWdId ?? "");
        // [INVITE-DECLINE-PARTIAL-ROLLOUT] 공개 지원만 자동 마감된 유효한 초대(available +
        //   publicIntakeClosed)도 의도 표시 없는 요청이면 쓰지 않는다. 목록 함수가 구 revision
        //   이면 구 앱은 이 초대를 "종료"로 보고 "초대 정리"를 띄운다 — 그 요청을 근로자 거절로
        //   기록하면 안 된다. 목록이 새 revision 이어도 유지한다(구 앱은 이 초대를 거절할 수
        //   없고 업데이트 안내를 받는다 — 수락은 된다).
        if (!explicit && (proj.state !== "available" || proj.publicIntakeClosed)) {
          throw new HttpsError("failed-precondition",
            "앱을 최신 버전으로 업데이트한 뒤 다시 확인해 주세요. " +
            "이 초대는 지금 정원이 찼거나 상태를 확인할 수 없어, 업데이트하면 정확한 상태를 보고 정리할 수 있어요.",
            {code: "INVITE_DECLINE_UPDATE_REQUIRED", state: proj.state});
        }
        if (explicit && proj.state === "closed") {
          throw new HttpsError("failed-precondition",
            "이미 마감된 초대예요. 목록을 새로고침해 주세요.",
            {code: "INVITE_ALREADY_ENDED", state: proj.state});
        }
        // [INVITE-DECLINE-INTENT] 초대의 업무(wdId)가 슬롯에 없으면 그 업무 집계를 만들지
        //   않는다 — 이전에는 없는 키에 -1 을 써서 workDetailCounts 에 유령 업무가 생겼다
        //   (8.1E.2D 와 같은 원칙: 업무를 특정하지 못하면 집계를 건드리지 않는다). 쓰기 0.
        if (declineWdId) {
          const wds = (slotS.data()?.workDetails as Record<string, unknown>[] | undefined) ?? [];
          if (!wds.some((wd) => wd["wdId"] === declineWdId)) {
            throw new HttpsError("failed-precondition",
              "초대한 업무 정보를 확인할 수 없어 지금은 처리할 수 없어요. 사업장에 문의해 주세요.",
              {code: "INVITE_UNIT_MISSING"});
          }
        }
        // [Phase 8.1E.2D] new-schema slot + wdId resolve 실패 → aggregate-only mutation 금지
        if (!declineWdId) {
          const decWds = (slotS.data()?.workDetails as Record<string, unknown>[] | undefined) ?? [];
          const decIsNewSchema = decWds.some(
            (wd) => typeof wd["wdId"] === "string" && (wd["wdId"] as string).length > 0
          );
          if (decIsNewSchema) {
            throw new HttpsError(
              "failed-precondition",
              `[Phase 8.1E.2D] new-schema slot에서 wdId resolve 실패 ` +
              `— aggregate-only mutation 금지 (app=${applicationId})`
            );
          }
        }
        tx.update(appRef, {
          status:     "REJECTED",
          rejectedAt,
          statusHistory: admin.firestore.FieldValue.arrayUnion({
            status: "REJECTED", at: rejectedAt, by: callerUid, action: "INVITE_DECLINED",
          }),
        });
        const declineSlotUpd: Record<string, unknown> = {
          pendingCount: admin.firestore.FieldValue.increment(-1),
        };
        // [Phase 8.1E.5] workTypeCounts.pendingCount 제거 — workDetailCounts canonical
        if (declineWdId) {
          declineSlotUpd[`workDetailCounts.${declineWdId}.pendingCount`] =
            admin.firestore.FieldValue.increment(-1);
        }
        tx.update(slotRef, declineSlotUpd);
        tx.update(toRef, {totalPending: admin.firestore.FieldValue.increment(-1)});
        queueDeclineNotice(tx);
        return "REJECTED";
      }
      // 슬롯 없는 초대(장기 등) — 이전과 같다: 지원서만 거절로 바꾼다
      tx.update(appRef, {
        status:     "REJECTED",
        rejectedAt,
        statusHistory: admin.firestore.FieldValue.arrayUnion({
          status: "REJECTED", at: rejectedAt, by: callerUid, action: "INVITE_DECLINED",
        }),
      });
      queueDeclineNotice(tx);
      return "REJECTED";
    });
    if (outcome === "ALREADY") return {success: true};
    if (outcome === "EXPIRED") {
      throw new HttpsError("failed-precondition",
        "초대 기한이 지나 만료로 정리했어요. 목록을 새로고침해 주세요.",
        {code: "INVITE_EXPIRED"});
    }

    // [L56 r5] 관리자 거절 알림은 위 거래의 작업이 만든다(거절로 바꾼 두 갈래 모두) — 커밋 뒤 알림 쓰기 0.

    return {success: true};
  }
);

// ── callableCancelTOInvitation ────────────────────────────────────────────────
// 관리자가 발송한 TO 초대를 철회한다. INVITED → CANCELED
// 초대를 보낸 관리자(invitedBy) 또는 사업장 관리자만 취소 가능.
// Input : { applicationId }
// Output: { success }
export const callableCancelTOInvitation = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);

    const {applicationId} = request.data as {applicationId: string};
    if (!applicationId || typeof applicationId !== "string") {
      throw new HttpsError("invalid-argument", "applicationId가 필요합니다.");
    }

    const appRef  = db.collection("applications").doc(applicationId);
    const appSnap = await appRef.get();
    if (!appSnap.exists) throw new HttpsError("not-found", "초대를 찾을 수 없습니다.");
    const appData = appSnap.data()!;

    // ── 1. 권한 검증 ────────────────────────────────────────────────────────
    //   businessId 는 **초대 문서**에서 온다 — 호출자가 고른 사업장이 아니다.
    const businessId = appData.businessId as string | undefined;
    const invitedBy  = appData.invitedBy  as string | undefined;
    if (!businessId) throw new HttpsError("internal", "초대 문서에 businessId가 없습니다.");

    // [R5-D1] 남의 초대를 취소하는 일이다 — 사업장 소속만으로는 부족하고
    //   TO 를 만들 때와 같은 자격(canManageTo)을 요구한다.
    await authorizeBusiness(callerUid, businessId, {perm: "canManageTo"});

    // ── 2. 상태 검증 ─────────────────────────────────────────────────────────
    const currentStatus = appData.status as string | undefined;
    if (currentStatus === "CANCELED") return {success: true};
    if (currentStatus === "CONFIRMED") {
      throw new HttpsError("failed-precondition", "이미 수락된 초대는 취소할 수 없습니다.");
    }
    if (currentStatus !== "INVITED" && currentStatus !== "EXPIRED") {
      throw new HttpsError("failed-precondition", `취소할 수 없는 상태입니다: ${currentStatus}`);
    }

    // ── 3. INVITED/EXPIRED → CANCELED ────────────────────────────────────────
    // [SYSTEM-INTEGRATION-R2] workDetailCounts 반환.
    //
    //   callableInviteWorker는 INVITED를 만들 때 세 자리를 +1 한다:
    //     slot.pendingCount · TO.totalPending · workDetailCounts[wdId].pendingCount
    //   앞의 둘은 syncTOStats(applications onDocumentWritten)가 count()로 절대값을
    //   다시 써 주므로 여기서 건드리면 이중 감소로 음수가 스쳐 지나간다.
    //   **workDetailCounts는 syncTOStats의 대상이 아니다** — 증감만으로 유지되는
    //   canonical per-wdId counter다. 철회가 이 자리를 되돌리지 않으면
    //   `지원 대기`가 영구히 부풀어 있고, 그 값은 부족 화면의 CTA 강도와
    //   Home의 지원 대기 신호에 그대로 쓰인다.
    //   거절(callableDeclineTOInvitation)은 이미 같은 자리를 -1 한다 —
    //   철회만 빠져 있었다.
    //
    //   EXPIRED는 INVITED를 거쳐서만 도달하므로 같은 카운터를 들고 있다.
    //   상태 전이와 카운터를 한 트랜잭션에 묶어 부분 성공을 막는다.
    const canceledAt = admin.firestore.Timestamp.now();
    const cancelToId = appData.toId as string | undefined;
    const cancelSlotId = appData.slotId as string | undefined;
    const cancelWdId = appData.wdId as string | undefined;
    await db.runTransaction(async (cTx) => {
      const fresh = await cTx.get(appRef);
      const freshStatus = fresh.data()?.status as string | undefined;
      // 그 사이 수락·거절됐다면 카운터는 그 경로가 이미 정리했다.
      if (freshStatus !== "INVITED" && freshStatus !== "EXPIRED") return;

      cTx.update(appRef, {
        status: "CANCELED",
        canceledAt,
        canceledBy: callerUid,
        statusHistory: admin.firestore.FieldValue.arrayUnion({
          status: "CANCELED", at: canceledAt,
          by: callerUid, action: "INVITE_CANCELED",
        }),
      });

      if (cancelToId && cancelSlotId && cancelWdId) {
        cTx.update(
          db.collection("tos").doc(cancelToId)
            .collection("slots").doc(cancelSlotId),
          {
            [`workDetailCounts.${cancelWdId}.pendingCount`]:
              admin.firestore.FieldValue.increment(-1),
          });
      }
      // [L56 r5] 근로자에게 취소 알림 — 취소와 같은 거래의 작업(예전: 커밋 뒤 .catch 로 삼킴 ·
      //   그 사이 수락·거절돼 취소하지 않은 경우에도 알렸다).
      {
        const targetUid = appData.uid          as string | undefined;
        const toTitle   = (appData.toTitle     as string | undefined) ?? "";
        const bizName   = (appData.businessName as string | undefined) ?? "";
        if (targetUid) {
          const body = bizName
            ? `${bizName}에서 '${toTitle}' 근무 초대를 취소했습니다.`
            : `'${toTitle}' 근무 초대가 취소되었습니다.`;
          {
            const canJobRef = db.collection(NOTIF_JOB_COL).doc();
            cTx.create(canJobRef, srvNotificationJobDoc("direct", {
              sourceKind: "toInviteCanceled",
              sourceId: applicationId,
              recipientUid: targetUid,
              notificationId: `toInviteCanceled_${applicationId}_${canJobRef.id}`,
              payload: {
            userId:    targetUid,
            type:      "toInviteCanceled",
            title:     "초대가 취소되었습니다",
            body,
            data:      {businessId, action: "myApplications"},
            isRead:    false,
            createdAt: admin.firestore.FieldValue.serverTimestamp(),
            readAt:    null,
          },
            }));
          }
        }
      }
    });

    // [L56 r5] 근로자 취소 알림은 위 거래의 작업이 만든다 — 커밋 뒤 알림 쓰기 0.

    // suppress unused-variable warning
    void invitedBy;
    return {success: true};
  }
);
