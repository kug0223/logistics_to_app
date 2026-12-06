// application/reassignment.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {HttpsError, type CallableRequest} from "firebase-functions/v2/https";
import {ENDED_OR_EXPIRED_APPLICATION_STATUSES} from "../common/statuses";
import * as admin from "firebase-admin";
import {
  buildCompensationSnapshot,
  srvAssertAttendancePolicyConfirmed,
  srvBuildAttendancePolicySnapshot,
  srvBuildPolicyAcknowledgement,
  srvFindRelationApplications,
  srvLoadMinimumWage,
  srvNextActivationGeneration,
  srvResolveApplicantName,
  srvResolveCanonicalWageType,
} from "./shared";
import {srvHasActualWorkStarted} from "../common/attendance";
import {requireAuth, authorizeBusiness, srvBizHasPerm} from "../common/guard";
import {ARCHIVE_NEW_WORK_MESSAGE, srvAssertBizOpenInTx} from "../common/business";
import {onCall, srvAssertAccountNotFrozenInTx} from "../common/callable";
import {srvQueryAllDocs} from "../common/errors";
import {db} from "../common/firebase";
import {srvPersistNotificationWithId} from "../common/notify";
import {
  BASE_HOURLY_AUTO,
  srvResolveBaseHourlyWageMode,
  srvValidateMinimumWagePromise,
} from "../common/payroll";
import {getWorkDetailCount} from "../common/to_counters";
import {kstWall} from "../common/kst";

// ── callableOfferAlternativeWork ─────────────────────────────────────────────
// [CROSS-DOMAIN-R5.3B] 다른 업무 제안 — A에 지원한 사람에게 B를 권한다.
//
//   A 업무는 다 찼는데 B가 부족할 때, A에 지원한 PENDING 근로자에게 B를
//   제안한다. 예전 '파트변경'은 관리자가 A를 B로 덮어썼다(R5.3A에서 동결).
//   업무를 옮기는 것은 **제안**이고 근로자가 수락해야 성립한다.
//
//   그래서 A는 손대지 않는다. B는 자기 자연키로 **새 Application(INVITED)**
//   가 되고, 수락한 순간에만 A가 종료된다. Application identity는 불변이다 —
//   A의 wdId를 B로 바꾸지 않는다.
//
//   `worker_availability`는 요구하지 않는다. 일반 초대는 불특정 근로자를
//   찾는 일이라 가용일이 필요하지만, 이 제안은 **같은 근무일에 이미 지원한
//   사람**에게 보내는 재매칭이다. 나머지 안전장치(계정 상태·제재·대상 검증·
//   중복 관계·대상 마감/정원)는 그대로 둔다.
//
// Input : { sourceApplicationId, targetWdId, compensationOption }
// Output: { success, offerId, targetApplicationId }
export const callableOfferAlternativeWork = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {sourceApplicationId, targetWdId, compensationOption} =
      request.data as {
        sourceApplicationId?: string;
        targetWdId?: string;
        compensationOption?: string;
      };

    if (!sourceApplicationId || typeof sourceApplicationId !== "string") {
      throw new HttpsError("invalid-argument", "sourceApplicationId가 필요합니다.");
    }
    if (!targetWdId || typeof targetWdId !== "string") {
      throw new HttpsError("invalid-argument", "targetWdId가 필요합니다.");
    }
    // [CROSS-DOMAIN-R5.3C.1] 금액은 클라이언트가 보내지 않는다 —
    //   **옵션만** 받고 값은 서버가 문서에서 읽는다. 임의 숫자 입력 경로는 없다.
    //
    //   TARGET_BASE        제안 업무 B의 공고 조건 그대로
    //   MATCH_SOURCE_WAGE  B의 근로조건을 유지하되 금액만 원 지원 A와 같게
    //
    //   legacy "SOURCE_WAGE"는 받지 않는다 — 이름이 "원 지원의 wage"만 뜻해
    //   긴급충원 프리미엄·협의급여로 넓힐 수 없고, 값 의미도 여기서 확정된다.
    const OFFER_COMPENSATION_OPTIONS = ["TARGET_BASE", "MATCH_SOURCE_WAGE"];
    if (typeof compensationOption !== "string" ||
        !OFFER_COMPENSATION_OPTIONS.includes(compensationOption)) {
      throw new HttpsError(
        "invalid-argument",
        "지원하지 않는 급여 조건 옵션입니다."
      );
    }
    const offerIsMatch = compensationOption === "MATCH_SOURCE_WAGE";

    // ── 1. source Application ──────────────────────────────────────────────
    const srcRef = db.collection("applications").doc(sourceApplicationId);
    const srcSnap = await srcRef.get();
    if (!srcSnap.exists) throw new HttpsError("not-found", "지원서를 찾을 수 없습니다.");
    const srcData = srcSnap.data()!;
    const offerBizId = srcData.businessId as string | undefined;
    const offerToId = srcData.toId as string | undefined;
    const offerSlotId = srcData.slotId as string | undefined;
    const offerUid = srcData.uid as string | undefined;
    const srcWdId = srcData.wdId as string | undefined;
    const srcWorkType = srcData.selectedWorkType as string | undefined;
    if (!offerBizId || !offerToId || !offerSlotId || !offerUid) {
      throw new HttpsError(
        "failed-precondition",
        "이 지원서는 다른 업무 제안을 보낼 수 없습니다. (공고·근무일 정보 없음)"
      );
    }

    // ── 2. 권한 — 공고 관리와 같은 권한이다 ───────────────────────────────
    //   [CROSS-DOMAIN-R5.3C.1] 다만 **개별 급여 제안은 다른 종류의 권한**이다.
    //   공고 임금은 지원하는 누구에게나 적용되고 공개돼 스스로 감사된다.
    //   worker-specific 급여는 당사자와 제안자만 아는 개별 지급 약속이라
    //   견제가 없다 — canManageWage가 지키는 것과 같은 위험이다.
    //   TARGET_BASE(공고 조건 그대로)는 금액 결정이 아니므로 canManageTo만 본다.
    //   [J01] 대상 사업장 관계로 판정 — 역할 이름으로 플래그를 건너뛰지 않는다.
    const offerAuthz = await authorizeBusiness(callerUid, offerBizId, {perm: "canManageTo"});
    const offerBizData = offerAuthz.bizData;
    if (offerIsMatch && !srvBizHasPerm(offerAuthz, "canManageWage")) {
      throw new HttpsError(
        "permission-denied", "개별 급여 제안 권한이 필요합니다.");
    }

    // [R7-PAYROLL-POLICY.4A] 다른 업무 제안은 **관리자가 능동적으로 새 근로
    //   조건을 제시하는** writer 다. 지원과 다르다 — 미확인 기준으로 조건을
    //   제시할 이유가 없으므로 보내는 쪽에서 막는다.
    //   사업장 문서는 위 권한 검증에서 이미 읽었다(추가 읽기 0).
    srvAssertAttendancePolicyConfirmed(offerBizData);

    // ── 3. source 상태 — PENDING만 ────────────────────────────────────────
    //   확정·계약대기는 이미 약속이 선 관계다. 그 조건을 바꾸는 일은
    //   근로자 재동의와 계약 처리가 따로 필요하므로 이 경로 대상이 아니다.
    if ((srcData.status as string | undefined) !== "PENDING") {
      throw new HttpsError(
        "failed-precondition",
        "지원 대기 중인 지원자에게만 다른 업무를 제안할 수 있습니다."
      );
    }
    if (srcWdId && srcWdId === targetWdId) {
      throw new HttpsError("failed-precondition", "이미 지원한 업무입니다.");
    }

    // ── 4. target workDetail — 같은 공고·같은 근무일의 다른 업무 ──────────
    const offerToRef = db.collection("tos").doc(offerToId);
    const offerSlotRef = offerToRef.collection("slots").doc(offerSlotId);
    const [offerToSnap, offerSlotSnap] = await Promise.all([
      offerToRef.get(), offerSlotRef.get(),
    ]);
    if (!offerToSnap.exists) throw new HttpsError("not-found", "공고를 찾을 수 없습니다.");
    if (!offerSlotSnap.exists) throw new HttpsError("not-found", "근무일을 찾을 수 없습니다.");
    const offerToData = offerToSnap.data()!;
    const offerSlotData = offerSlotSnap.data()!;
    if (offerToData.businessId !== offerBizId) {
      throw new HttpsError("permission-denied", "공고가 해당 사업장에 속하지 않습니다.");
    }
    if (offerToData.isDeleted === true) {
      throw new HttpsError("failed-precondition", "삭제된 공고입니다.");
    }
    if ((offerToData.status as string | undefined) === "CLOSED") {
      throw new HttpsError("failed-precondition", "마감된 공고에는 제안할 수 없습니다.");
    }
    if ((offerSlotData.status as string | undefined) === "closed") {
      throw new HttpsError("failed-precondition", "마감된 근무일에는 제안할 수 없습니다.");
    }

    const offerWdList =
      (offerSlotData.workDetails as Record<string, unknown>[] | undefined) ?? [];
    const targetWD = offerWdList.find((w) => w["wdId"] === targetWdId);
    if (!targetWD) {
      throw new HttpsError("not-found", "제안할 업무를 찾을 수 없습니다.");
    }

    // 대상 업무 정원 — 지금 값으로 본다.
    const targetCounts = getWorkDetailCount(
      offerSlotData as Record<string, unknown>, targetWD);
    const targetRequired = (targetWD["requiredCount"] as number | undefined) ?? 0;
    if (targetRequired > 0 && targetCounts.confirmedCount >= targetRequired) {
      throw new HttpsError(
        "failed-precondition", "제안할 업무의 정원이 이미 찼습니다.");
    }

    // ── 5. 대상 근로자 상태 — 초대와 같은 안전장치 ────────────────────────
    const offerTargetSnap = await db.collection("users").doc(offerUid).get();
    if (!offerTargetSnap.exists) {
      throw new HttpsError("not-found", "대상 사용자를 찾을 수 없습니다.");
    }
    const offerTargetData = offerTargetSnap.data()!;
    if (offerTargetData.isBlacklisted === true) {
      throw new HttpsError(
        "failed-precondition", "제재 중인 근로자에게는 제안할 수 없습니다.");
    }
    if (((offerTargetData.accountStatus as string | undefined) ?? "active") !== "active") {
      throw new HttpsError(
        "failed-precondition", "비활성 계정의 근로자에게는 제안할 수 없습니다.");
    }
    const offerRestricted =
      offerTargetData.restrictedUntil as admin.firestore.Timestamp | undefined;
    if (offerRestricted && offerRestricted.toDate() > new Date()) {
      throw new HttpsError(
        "failed-precondition", "현재 제재 중인 근로자에게는 제안할 수 없습니다.");
    }

    // ── 6. 대상 자연키와 기존 관계 ────────────────────────────────────────
    const targetAppId = `${offerToId}_${offerSlotId}_${targetWdId}_${offerUid}`;
    const targetRef = db.collection("applications").doc(targetAppId);

    /**
     * [CROSS-DOMAIN-R5.3B.1] 근로자 알림 쓰기 — **커밋된** offerId로만 쓴다.
     *
     *   retry-stable identity는 Application 자연키
     *   `{toId}_{slotId}_{wdId}_{uid}`다. offerId는 그 문서에 한 번 적히고
     *   다시 계산되지 않는 값이라 알림 문서 id도 재시도에서 같아진다.
     *   (offerId 안의 timestamp 자체가 결정적인 것이 아니다 — 재시도 때는
     *    새로 만들지 않고 저장된 값을 읽어 쓰기 때문에 같아지는 것이다.)
     *
     *   `.create()`이므로 같은 id로 두 번 만들어지지 않고, 이미 있으면
     *   ALREADY_EXISTS(code 6)로 조용히 끝난다.
     */
    const writeOfferedNotification = async (
      committedOfferId: string
    ): Promise<"created" | "exists" | "failed"> => {
      try {
        await srvPersistNotificationWithId(offerUid, `work_reassignment_offered_${committedOfferId}`, {
          userId: offerUid,
          type: "workReassignmentOffered",
          title: "다른 업무 제안이 도착했어요",
          body: `${(srcData.businessName as string | undefined) ?? ""}에서 ` +
            `'${targetWD["workType"] as string}' 업무를 제안했습니다. ` +
            "조건을 확인하고 수락해주세요.",
          data: {
            offerId: committedOfferId,
            applicationId: targetAppId,
            targetApplicationId: targetAppId,
            sourceApplicationId,
            businessId: offerBizId,
            toId: offerToId,
            slotId: offerSlotId,
            targetWdId,
            action: "alternativeWorkOffer",
          },
          isRead: false,
          createdAt: admin.firestore.FieldValue.serverTimestamp(),
          readAt: null,
        });
        return "created";
      } catch (err) {
        if ((err as {code?: number})?.code === 6) return "exists";
        console.error("[callableOfferAlternativeWork] 알림 실패:", err);
        return "failed";
      }
    };

    // [CROSS-DOMAIN-R5.3C.1] 같은 업무에 대한 기존 관계는 **문서 id 하나로
    //   찾을 수 없다.** 자연키의 discriminator가 경로마다 다르기 때문이다:
    //     직접 지원  → workDetailId(= workType_start_end, 클라이언트가 보낸 값)
    //     초대·제안  → wdId
    //   그래서 targetRef만 보면 "이미 직접 지원한 근로자" 가드가 지나간다 —
    //   같은 사람이 같은 업무에 두 줄로 남고 대기 카운터도 두 번 센다.
    //   id가 아니라 **관계**(uid+toId+slotId+wdId)로 찾는다.
    const offerRelated = await srvFindRelationApplications(
      offerUid, offerToId, offerSlotId, targetWdId, targetAppId);
    const offerAltKeyed = offerRelated.length > 0 ? offerRelated[0] : undefined;

    const targetSelf = await targetRef.get();
    const targetExisting = targetSelf.exists ? targetSelf : offerAltKeyed;
    if (targetExisting && targetExisting.exists) {
      const tStatus = (targetExisting.data()?.status as string | undefined) ?? "";
      if (tStatus === "PENDING") {
        throw new HttpsError(
          "already-exists", "이미 이 업무에 직접 지원한 근로자입니다.");
      }
      if (tStatus === "INVITED") {
        // [CROSS-DOMAIN-R5.3B.1] 같은 제안을 다시 보내는 것은 **재시도**다.
        //
        //   알림 쓰기는 좌석 트랜잭션 밖이라 실패할 수 있다(POST_COMMIT).
        //   그런데 이전에는 두 번째 호출이 전부 already-exists로 막혀서,
        //   알림이 한 번 유실되면 근로자는 제안을 영영 알 수 없는데
        //   Application과 대기 카운터는 그대로 잡혀 있었다.
        //   R5.2A의 신분증 grant와 같은 분류로 다룬다:
        //   POST_COMMIT_IDEMPOTENT_RECONCILABLE — 재시도가 곧 복구다.
        //
        //   상태는 아무것도 바꾸지 않는다. 카운터도 건드리지 않는다.
        //   저장된 offerId를 그대로 쓰므로 알림 identity도 같다.
        const tExisting = targetExisting.data() ?? {};
        const tOfferId = tExisting["offerId"] as string | undefined;
        const sameLiveOffer =
          tExisting["offerKind"] === "ALTERNATIVE_WORK" &&
          tExisting["sourceApplicationId"] === sourceApplicationId &&
          !!tOfferId;
        if (!sameLiveOffer) {
          // 일반 초대이거나 다른 지원서에서 나온 제안 — 재시도가 아니다.
          throw new HttpsError(
            "already-exists", "이미 이 업무를 제안했습니다.");
        }
        // [CROSS-DOMAIN-R5.3C.1] 조건이 다르면 재시도가 아니라 **다른 제안**이다.
        //   여기서 조용히 기존 제안을 돌려주면, 관리자는 120,000원을 보냈다고
        //   믿는데 근로자에게는 100,000원이 가 있는 상태가 된다.
        const tOption =
          (tExisting["compensationOption"] as string | undefined) ??
          "TARGET_BASE";
        if (tOption !== compensationOption) {
          throw new HttpsError(
            "already-exists",
            "이미 다른 급여 조건으로 제안했습니다. " +
            "기존 제안을 취소한 뒤 다시 보내주세요."
          );
        }
        const repaired = await writeOfferedNotification(tOfferId);
        console.info(
          `[offerAlternativeWork] 멱등 재호출 — 알림 ${repaired}: ` +
          `target=${targetAppId}, offerId=${tOfferId}`
        );
        return {
          success: true,
          offerId: tOfferId,
          targetApplicationId: targetAppId,
          alreadyOffered: true,
          notificationRepaired: repaired === "created",
        };
      }
      if (tStatus === "CONFIRMED" || tStatus === "CONTRACT_PENDING") {
        throw new HttpsError(
          "already-exists", "이미 이 업무에 확정된 근로자입니다.");
      }
      if (tStatus === "EXPIRED") {
        throw new HttpsError(
          "already-exists", "이 업무의 이전 제안이 만료되었습니다.");
      }
      if (tStatus === "REJECTED") {
        // 초대 경로와 같은 구분을 유지한다:
        //   invitedAt 있음 = 근로자가 제안을 거절했다 → 다시 보내지 않는다.
        //   invitedAt 없음 = 관리자가 지원을 거절했다 → 다시 제안할 수 있다.
        if (targetExisting.data()?.invitedAt != null) {
          throw new HttpsError(
            "already-exists", "이 업무의 제안을 이미 거절한 근로자입니다.");
        }
      }
      // REJECTED(관리자 거절) / CANCELED / AUTO_CANCELED → 재제안 허용
    }

    // ── 7. 제안 조건 — B의 지금 조건 그대로 ───────────────────────────────
    //   근로자 이름은 여기서 확정한다. source에 없을 수 있고(지원 경로가 늘
    //   쓰지는 않는다), 빈 값을 그대로 옮기면 알림 문장에서 이름이 빠진다.
    const offerApplicantName =
      await srvResolveApplicantName(srcData, offerUid);
    // 근로조건은 **언제나 B**다. 실제로 하는 일이 B이기 때문이다 —
    //   근무시간·휴게·야간 규칙·공제는 A에서 가져오면 안 된다
    //   (A 8시간 휴게 60분을 B 5시간에 옮기면 근로자가 1시간을 잃는다).
    const targetBaseWage = targetWD["wage"] as number | undefined;
    const offeredWageType = targetWD["wageType"] as string | undefined;
    const offeredSnapshot = buildCompensationSnapshot(targetWD);
    const targetBaseSnapshot = {...offeredSnapshot};

    // [CROSS-DOMAIN-R5.3C.1] MATCH_SOURCE_WAGE — **금액 하나만** 옮긴다.
    let offeredWage = targetBaseWage;
    if (offerIsMatch) {
      const srcWageType = srcData.wageType as string | undefined;
      // 단위가 다르면 "기존 급여 유지"가 무슨 뜻인지 정해지지 않는다.
      //   일급 120,000을 시급제 업무에 넣으려면 어떤 시간으로 나눌지 골라야
      //   하고, 그 선택은 새로운 임금 약속이다 — 서버가 대신 정하지 않는다.
      if (!srcWageType || !offeredWageType || srcWageType !== offeredWageType) {
        throw new HttpsError(
          "failed-precondition",
          "기존 지원과 제안 업무의 급여 기준(시급/일급)이 달라 " +
          "기존 급여를 그대로 승계할 수 없습니다."
        );
      }
      const srcWage = srcData.wage;
      if (typeof srcWage !== "number" || srcWage <= 0) {
        throw new HttpsError(
          "failed-precondition", "기존 지원의 급여 정보를 확인할 수 없습니다.");
      }
      offeredWage = srcWage;

      // 통상시급은 **누가 정했는지**에 따라 갈린다.
      //   MANUAL — 관리자가 직접 정한 정책값이다. 금액이 달라져도 유지한다.
      //   AUTO   — 금액에서 파생되던 값이라 새 금액에서는 낡았다.
      //            숫자를 얼리지 않고 mode만 남긴다: 급여 확정이 약속된
      //            금액과 그때의 근무시간으로 파생한다(같은 공식, 시간 정합).
      if (srvResolveBaseHourlyWageMode(targetWD) === BASE_HOURLY_AUTO) {
        delete offeredSnapshot.baseHourlyWage;
        offeredSnapshot.baseHourlyWageMode = BASE_HOURLY_AUTO;
      }
    }

    // [CROSS-DOMAIN-R5.3C.1] 법정 최저임금은 **제안 전에** 본다.
    //   이전에는 급여 확정에만 있어서, 수락·계약·출근까지 끝난 뒤 처음
    //   거부될 수 있었다. 그때는 이미 그 조건으로 일한 뒤다.
    {
      const offerWorkDateTs =
        srcData.workDate as admin.firestore.Timestamp | undefined;
      const offerKstYear = kstWall(offerWorkDateTs?.toMillis() ?? Date.now()).year;
      const offerMinWage = await srvLoadMinimumWage(offerKstYear);
      const violation = srvValidateMinimumWagePromise({
        // [R5-R0.1] 최저임금 판정은 실제 보상 모델 위에서 해야 한다.
        //   시급으로 가정하고 일급을 검사하면 그 판정은 아무 뜻이 없다.
        wageType: srvResolveCanonicalWageType(targetWD),
        wage: offeredWage ?? 0,
        minimumWage: offerMinWage,
        startTime: (targetWD["startTime"] as string | undefined) ?? "09:00",
        endTime: (targetWD["endTime"] as string | undefined) ?? "18:00",
        breakMinutes: (offeredSnapshot.breakMinutes as number | undefined) ?? 0,
      });
      if (violation) {
        throw new HttpsError("failed-precondition", violation);
      }
    }

    const offerTime = admin.firestore.Timestamp.now();
    const offerExpiresAt = admin.firestore.Timestamp.fromMillis(
      offerTime.toMillis() + 24 * 60 * 60 * 1000);
    // 재시도와 재제안을 구분하는 불변 id — 알림 identity로도 쓴다.
    const offerId = `${targetAppId}_${offerTime.toMillis()}`;

    const offerAppData: Record<string, unknown> = {
      toId: offerToId,
      businessId: offerBizId,
      businessName: (srcData.businessName as string | undefined) ?? "",
      toTitle: (offerToData.title as string | undefined) ?? "",
      uid: offerUid,
      // 빈 문자열을 넣지 않는다 — 나중에 `?? "근로자"`가 걸러내지 못한다.
      applicantName: offerApplicantName,
      status: "INVITED",
      type: "short",
      slotId: offerSlotId,
      wdId: targetWdId,
      workDetailId: targetWdId,
      selectedWorkType: targetWD["workType"] as string | undefined,
      startTime: targetWD["startTime"] as string | undefined,
      endTime: targetWD["endTime"] as string | undefined,
      workDate: srcData.workDate,
      ...(offeredWage !== undefined && {wage: offeredWage}),
      ...(offeredWageType !== undefined && {wageType: offeredWageType}),
      ...offeredSnapshot,
      // [R7-PAYROLL-POLICY.4A] 근태 기준도 **제안 시점**에 고정한다.
      //
      //   이전에는 여기서 적지 않아 수락 시점에 채워졌다. 그러면 제안 뒤
      //   사업장이 기준을 바꾸면 근로자가 제안받은 조건과 실제 확정 조건이
      //   달라진다 — 임금·휴게·야간을 제안 시점에 고정하는 원칙과 어긋난다.
      //   확인 기록도 같이 남긴다: 이 조건을 제시한 것이 관리자의 채택이다.
      ...(() => {
        const s = srvBuildAttendancePolicySnapshot(offerBizData);
        if (s == null) return {};
        return {
          attendancePolicySnapshot: s,
          attendancePolicyAcknowledgement:
            srvBuildPolicyAcknowledgement(s, callerUid),
        };
      })(),
      invitedBy: callerUid,
      invitedAt: offerTime,
      inviteExpiresAt: offerExpiresAt,
      appliedAt: offerTime,
      // [R5.3B] 이 관계가 어디서 왔는지는 서버가 정하고 서버만 읽는다.
      //   수락 때 클라이언트가 보내는 sourceApplicationId를 믿지 않는다.
      offerKind: "ALTERNATIVE_WORK",
      offerId,
      sourceApplicationId,
      sourceWdId: srcWdId ?? null,
      sourceWorkType: srcWorkType ?? null,
      // [CROSS-DOMAIN-R5.3C.1] 감사 chain — "왜 B 업무인데 이 금액인가"를
      //   한 줄로 복원할 수 있어야 한다. 제안 당시 공고 B의 기본급을
      //   **숫자로** 남긴다(이전에는 어디에도 기록되지 않았다).
      compensationOption,
      baseCompensationSnapshotAtOffer: {
        ...targetBaseSnapshot,
        wage: targetBaseWage ?? null,
        wageType: offeredWageType ?? null,
      },
      offeredCompensationSnapshot: {
        ...offeredSnapshot,
        wage: offeredWage ?? null,
        wageType: offeredWageType ?? null,
      },
      compensationSource: offerIsMatch ?
        "ALTERNATIVE_WORK_OFFER_MATCH_SOURCE" : "ALTERNATIVE_WORK_OFFER",
      offeredBy: callerUid,
      offeredAt: offerTime,
      statusHistory: [{
        status: "INVITED",
        at: offerTime,
        by: callerUid,
        action: "ALTERNATIVE_WORK_OFFERED",
      }],
    };

    // ── 8. 생성 + 카운터 — 초대와 같은 트랜잭션 모양 ──────────────────────
    await db.runTransaction(async (offerTx) => {
      // [R7-P4.4E.11C.0C.0b §3-A·§10] 초대와 같은 freeze fence — 이 경로도
      //   INVITED Application 을 만든다. 5단계 검사는 TX 밖이다.
      await srvAssertAccountNotFrozenInTx(offerTx, offerUid, "근로자");
      // [ARCHIVE-WRITER-FENCE] 대체 업무 제안도 새 INVITED 를 만든다 — 초대와 같은 경계.
      await srvAssertBizOpenInTx(offerTx, offerBizId ?? "",
        "운영을 종료한 사업장에서는 초대를 보낼 수 없습니다.");
      const REOFFERABLE = ["REJECTED", "CANCELED", "AUTO_CANCELED"];
      const fresh = await offerTx.get(targetRef);
      if (fresh.exists) {
        const fStatus = (fresh.data()?.status as string | undefined) ?? "";
        if (!REOFFERABLE.includes(fStatus)) {
          throw new HttpsError(
            "already-exists", "이미 이 업무에 대한 관계가 있는 근로자입니다.");
        }
      }
      // [R5.3C.1] 다른 discriminator로 저장된 같은 업무의 관계도 본다.
      //   읽기 집합에 넣어야 그 사이 상태가 바뀌면 재시도된다.
      if (offerAltKeyed) {
        const freshAlt = await offerTx.get(offerAltKeyed.ref);
        if (freshAlt.exists) {
          const aStatus = (freshAlt.data()?.status as string | undefined) ?? "";
          if (!REOFFERABLE.includes(aStatus)) {
            throw new HttpsError(
              "already-exists", "이미 이 업무에 대한 관계가 있는 근로자입니다.");
          }
        }
      }
      // source가 그 사이 PENDING을 벗어났으면 만들지 않는다.
      const freshSrc = await offerTx.get(srcRef);
      if (!freshSrc.exists ||
          (freshSrc.data()?.status as string | undefined) !== "PENDING") {
        throw new HttpsError(
          "failed-precondition", "지원 상태가 바뀌어 제안할 수 없습니다.");
      }
      // [R7-APPLICATION-LIFECYCLE.1E.1] 재제안도 새 활성화 — 재초대와 같은 규칙.
      offerTx.set(targetRef, {
        ...offerAppData,
        activationGeneration: srvNextActivationGeneration(fresh),
      });
      offerTx.update(offerSlotRef, {
        pendingCount: admin.firestore.FieldValue.increment(1),
        [`workDetailCounts.${targetWdId}.pendingCount`]:
          admin.firestore.FieldValue.increment(1),
      });
      offerTx.update(offerToRef, {
        totalPending: admin.firestore.FieldValue.increment(1),
      });
    });

    // ── 9. 근로자 알림 — 커밋된 offerId가 곧 알림 identity다 ──────────────
    //   정당한 재제안은 새 offerId를 받아 별도 알림이 된다.
    //   실패해도 제안은 되돌리지 않는다(POST_COMMIT) — 같은 호출을 다시
    //   보내면 위의 멱등 분기가 같은 identity로 알림을 복구한다.
    const notifResult = await writeOfferedNotification(offerId);

    return {
      success: true,
      offerId,
      targetApplicationId: targetAppId,
      notificationDelivered: notifResult !== "failed",
    };
  }
);

// ═══════════════════════════════════════════════════════════════════════════
// [CROSS-DOMAIN-R5.3E.2] 확정 근로자 업무 변경 제안 (A→B) — V1
//
//   R5.3A에서 '파트변경'을 동결한 이유는 관리자가 확정된 약속을 덮어썼기
//   때문이다. R5.3B는 **대기 중**인 지원자에게 다른 업무를 제안하는 길을
//   열었고, 여기서는 **이미 확정된** 근로자에게 같은 일을 한다.
//
//   확정은 대기와 무게가 다르다. 그래서 규칙 하나가 더 있다:
//   제안을 보냈다고 아무것도 바뀌지 않는다. A는 CONFIRMED 그대로, 좌석도
//   그대로, 일정도 그대로다. 근로자가 수락한 그 순간에만, 한 커밋 안에서
//   A의 자리가 풀리고 B의 자리가 잡힌다. 거절·무시·관리자 취소는 전부
//   "아무 일도 없었다"로 끝난다.
//
//   그래서 제안은 Application이 아니다. Application으로 만들면 그 순간
//   목록·카운터·알림에 활성 관계로 섞이고, "제안했을 뿐인데 B로 확정된 것처럼
//   보인다". 별도 entity(confirmedReassignmentProposals)에 담고, B의
//   Application은 수락 트랜잭션에서 처음 만들어진다.
//
//   V1이 다루지 않는 것: 같은 wdId의 시간·급여 변경, 날짜 변경, 계약이 이미
//   발행된 관계, 근무가 시작된 관계. 앞의 둘은 자연키가 같아 두 번째
//   Application으로 표현할 수 없고(R5.3C.2A 관계 유일성), 뒤의 둘은 되돌릴
//   길이 없는 사실을 건드린다(R5.3E READ / R5.3E.1).
// ═══════════════════════════════════════════════════════════════════════════

const CR_PROPOSAL_COL = "confirmedReassignmentProposals";
/** 같은 source에 PROPOSED가 둘 생기지 않게 하는 결정적 문서. */
const CR_LOCK_COL = "confirmedReassignmentLocks";
const CR_TYPE = "CONFIRMED_WORK_REASSIGNMENT";

const CR_PROPOSED = "PROPOSED";
const CR_ACCEPTED = "ACCEPTED";
const CR_DECLINED = "DECLINED";
const CR_CANCELED_BY_MANAGER = "CANCELED_BY_MANAGER";
const CR_SUPERSEDED = "SUPERSEDED";
const CR_EXPIRED = "EXPIRED";
/**
 * 아직 효력이 있는(= 재배치를 막는) 계약 상태.
 * voided만 "없는 것과 같다" — 초안·서명대기·완료는 전부 관계를 묶는다.
 */
const CR_LIVE_CONTRACT_STATUSES = [
  "draft", "pending_employer", "pending_worker", "completed",
];

/** V1이 허용하는 급여 조건 옵션 — R5.3C.1 allowlist 그대로. */
const CR_COMPENSATION_OPTIONS = ["TARGET_BASE", "MATCH_SOURCE_WAGE"];

/**
 * 한 Application에 걸린 **살아 있는** 계약서 ref 목록.
 *
 * 트랜잭션 안에서는 쿼리를 쓸 수 없으므로 ref를 밖에서 모아 두고
 * 트랜잭션이 `tx.get`으로 다시 읽는다. 상태 판정은 늘 fresh read 쪽이다.
 *
 * @param {string} applicationId 지원서 문서 ID
 * @param {string} businessId 사업장 ID
 * @return {Promise<FirebaseFirestore.DocumentReference[]>} 계약서 ref들
 */
async function srvLiveContractRefsFor(
  applicationId: string,
  businessId: string
): Promise<FirebaseFirestore.DocumentReference[]> {
  // [server_298 · limit 2차] 끝까지 읽고 상태로 거른다(예전 limit 20 한 페이지 — 지난 계약이 많으면 살아 있는 계약을 놓쳤다).
  const [q1, q2] = await Promise.all([
    srvQueryAllDocs(db.collection("employment_contracts")
      .where("applicationId", "==", applicationId)
      .where("businessId", "==", businessId), 50, 1000),
    srvQueryAllDocs(db.collection("employment_contracts")
      .where("applicationIds", "array-contains", applicationId)
      .where("businessId", "==", businessId), 50, 1000),
  ]);
  if (q1.truncated || q2.truncated) throw new Error(`[liveContracts] ${applicationId} 계약이 너무 많아 판정 불가`);
  const byId = new Map<string, FirebaseFirestore.DocumentReference>();
  for (const doc of [...q1.docs, ...q2.docs]) {
    if (CR_LIVE_CONTRACT_STATUSES.includes(
      (doc.data()["status"] as string | undefined) ?? "")) {
      byId.set(doc.id, doc.ref);
    }
  }
  return [...byId.values()];
}

/**
 * 제안 대상이 될 수 있는 확정인가 — 순수 판정.
 *
 * 계약·근태는 문서를 더 읽어야 하므로 여기서 보지 않는다. 이 함수는
 * Application 문서 하나만으로 답할 수 있는 것을 답한다.
 *
 * @param {FirebaseFirestore.DocumentData} a Application 데이터
 * @return {string | null} 불가 사유, 가능하면 null
 */
function srvConfirmedReassignSourceBlock(
  a: FirebaseFirestore.DocumentData
): string | null {
  const st = (a["status"] as string | undefined) ?? "";
  // CONTRACT_PENDING은 V1 대상이 아니다 — 계약 발행이 이미 시작된 관계다.
  if (st !== "CONFIRMED") {
    return "확정된 근무만 업무 변경을 제안할 수 있습니다.";
  }
  if (a["staffingReleasedAt"] != null) {
    return "이미 자리가 반납된 근무입니다.";
  }
  if ((a["type"] as string | undefined) === "long_term" ||
      (Array.isArray(a["workDays"]) &&
        (a["workDays"] as string[]).length > 0)) {
    return "장기 근무는 이 경로의 대상이 아닙니다.";
  }
  if (!a["toId"] || !a["slotId"] || !a["wdId"] || !a["workDate"]) {
    return "이 근무는 업무 변경을 제안할 수 없습니다. (근무 단위 정보 없음)";
  }
  return null;
}

/**
 * 근로자 화면·관리자 화면이 함께 읽는 제안 요약.
 * payload에 금액·상태를 truth로 싣지 않는다 — 화면은 늘 fresh read한다.
 *
 * @param {string} id proposal 문서 ID
 * @param {FirebaseFirestore.DocumentData} p proposal 데이터
 * @return {Record<string, unknown>} 화면이 읽는 요약
 */
function srvCrProposalView(
  id: string, p: FirebaseFirestore.DocumentData
): Record<string, unknown> {
  const tsMs = (v: unknown) =>
    (v as admin.firestore.Timestamp | undefined)?.toMillis() ?? null;
  return {
    proposalId: id,
    type: p["type"],
    status: p["status"],
    uid: p["uid"],
    businessId: p["businessId"],
    businessName: p["businessName"] ?? "",
    sourceApplicationId: p["sourceApplicationId"],
    sourcePromise: p["sourcePromiseSnapshot"] ?? null,
    targetToId: p["targetToId"],
    targetSlotId: p["targetSlotId"],
    targetWdId: p["targetWdId"],
    targetPromise: p["targetPromiseSnapshot"] ?? null,
    compensationOption: p["compensationOption"],
    createdBy: p["createdBy"],
    createdAtMs: tsMs(p["createdAt"]),
    expiresAtMs: tsMs(p["expiresAt"]),
    decidedAtMs: tsMs(p["decidedAt"]),
    supersededReason: p["supersededReason"] ?? null,
    resultApplicationId: p["resultApplicationId"] ?? null,
  };
}

/**
 * 제안 관련 알림 — 결정적 id로 한 번만 쓴다.
 *
 * payload에는 identity와 이동에 필요한 맥락만 넣는다. 금액·상태는 싣지
 * 않는다 — 알림은 오래 남고, 남은 값은 곧 낡은 truth가 된다(R5.3D.1).
 *
 * @param {string} toUid 수신자
 * @param {string} docId 결정적 알림 문서 id
 * @param {Record<string, unknown>} body 알림 본문
 * @return {Promise<"created"|"exists"|"failed">} 결과
 */
async function srvWriteCrNotification(
  toUid: string, docId: string, body: Record<string, unknown>
): Promise<"created" | "exists" | "failed"> {
  try {
    await srvPersistNotificationWithId(toUid, docId, {
      userId: toUid,
      isRead: false,
      createdAt: admin.firestore.FieldValue.serverTimestamp(),
      readAt: null,
      ...body,
    });
    return "created";
  } catch (err) {
    if ((err as {code?: number})?.code === 6) return "exists";
    console.error("[confirmedReassignment] 알림 실패:", err);
    return "failed";
  }
}

// ── callableProposeConfirmedReassignment ────────────────────────────────────
// 확정된 근로자에게 같은 날 다른 업무(B)를 제안한다.
//
// Input : { sourceApplicationId, targetWdId, compensationOption }
// Output: { success, proposalId, targetWdId }
export const callableProposeConfirmedReassignment = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {sourceApplicationId, targetWdId, compensationOption} =
      request.data as {
        sourceApplicationId?: string;
        targetWdId?: string;
        compensationOption?: string;
      };
    if (!sourceApplicationId || typeof sourceApplicationId !== "string") {
      throw new HttpsError("invalid-argument", "sourceApplicationId가 필요합니다.");
    }
    if (!targetWdId || typeof targetWdId !== "string") {
      throw new HttpsError("invalid-argument", "targetWdId가 필요합니다.");
    }
    if (typeof compensationOption !== "string" ||
        !CR_COMPENSATION_OPTIONS.includes(compensationOption)) {
      throw new HttpsError("invalid-argument", "지원하지 않는 급여 조건 옵션입니다.");
    }
    const crIsMatch = compensationOption === "MATCH_SOURCE_WAGE";

    // ── 1. source A ─────────────────────────────────────────────────────────
    const crSrcRef = db.collection("applications").doc(sourceApplicationId);
    const crSrcSnap = await crSrcRef.get();
    if (!crSrcSnap.exists) throw new HttpsError("not-found", "지원서를 찾을 수 없습니다.");
    const crSrcData = crSrcSnap.data()!;
    const crBizId = crSrcData.businessId as string | undefined;
    const crToId = crSrcData.toId as string | undefined;
    const crSlotId = crSrcData.slotId as string | undefined;
    const crUid = crSrcData.uid as string | undefined;
    const crSrcWdId = crSrcData.wdId as string | undefined;
    if (!crBizId || !crToId || !crSlotId || !crUid) {
      throw new HttpsError(
        "failed-precondition", "이 근무는 업무 변경을 제안할 수 없습니다.");
    }

    // ── 2. 권한 — 확정된 인력을 다루는 행위다 ───────────────────────────────
    //   canManageTo만으로는 부족하다. 공고를 만드는 일과 이미 확정된 사람의
    //   근무를 바꾸는 일은 다른 권한이고, 후자는 근태·급여로 이어진다.
    //   개별 급여 승계는 R5.3C.1과 같은 이유로 canManageWage를 더 요구한다.
    //   [J01] 대상 사업장 관계로 판정 — 역할 이름으로 플래그를 건너뛰지 않는다.
    const crAuthz = await authorizeBusiness(callerUid, crBizId, {perm: ["canManageTo", "canManageWorkers"]});
    if (crIsMatch && !srvBizHasPerm(crAuthz, "canManageWage")) {
      throw new HttpsError(
        "permission-denied", "개별 급여 제안 권한이 필요합니다.");
    }

    // ── 3. source eligibility ───────────────────────────────────────────────
    const crSrcBlock = srvConfirmedReassignSourceBlock(crSrcData);
    if (crSrcBlock) throw new HttpsError("failed-precondition", crSrcBlock);
    if (crSrcWdId === targetWdId) {
      throw new HttpsError("failed-precondition", "이미 확정된 업무입니다.");
    }

    // 계약이 있으면 V1 대상이 아니다 — 계약을 유지한 채 조건만 바꾸는 길이
    // 아직 없다(R5.3E READ의 H2/H3/H4). 계약이 없는 관계만 다룬다.
    const crSrcContracts =
      await srvLiveContractRefsFor(sourceApplicationId, crBizId);
    if (crSrcContracts.length > 0) {
      throw new HttpsError(
        "failed-precondition",
        "이미 근로계약서가 발행된 근무입니다. 계약을 먼저 정리해주세요."
      );
    }

    // 근무가 시작됐으면 변경이 아니라 근태·급여 정정의 영역이다(R5.3E.1).
    {
      const crWorkVerdict =
        await srvHasActualWorkStarted(sourceApplicationId, crSrcData);
      if (crWorkVerdict.started) {
        throw new HttpsError(
          "failed-precondition",
          "이미 근무가 시작된 건은 업무를 변경할 수 없습니다."
        );
      }
    }

    // ── 4. target B — 같은 공고·같은 근무일의 다른 wdId ─────────────────────
    const crToRef = db.collection("tos").doc(crToId);
    const crSlotRef = crToRef.collection("slots").doc(crSlotId);
    const [crToSnap, crSlotSnap] =
      await Promise.all([crToRef.get(), crSlotRef.get()]);
    if (!crToSnap.exists) throw new HttpsError("not-found", "공고를 찾을 수 없습니다.");
    if (!crSlotSnap.exists) {
      throw new HttpsError("not-found", "근무일을 찾을 수 없습니다.");
    }
    const crToData = crToSnap.data() ?? {};
    const crSlotData = crSlotSnap.data() ?? {};
    if (crToData.businessId !== crBizId) {
      throw new HttpsError("permission-denied", "공고가 해당 사업장에 속하지 않습니다.");
    }
    if (crToData.isDeleted === true) {
      throw new HttpsError("failed-precondition", "삭제된 공고입니다.");
    }
    if (["CLOSED", "POSTING_EXPIRED", "DELETED"]
      .includes((crToData.status as string | undefined) ?? "")) {
      throw new HttpsError("failed-precondition", "마감된 공고에는 제안할 수 없습니다.");
    }
    if (crSlotData.isManualClosed === true || crSlotData.status === "closed") {
      throw new HttpsError("failed-precondition", "마감된 근무일에는 제안할 수 없습니다.");
    }

    const crWdList =
      (crSlotData.workDetails as Record<string, unknown>[] | undefined) ?? [];
    // identity는 wdId 하나다 — 같은 workType 이름이 여럿일 수 있다.
    const crTargetWD = crWdList.find((w) => w["wdId"] === targetWdId);
    if (!crTargetWD) {
      throw new HttpsError("not-found", "제안할 업무를 찾을 수 없습니다.");
    }
    if (crTargetWD["isManualClosed"] === true ||
        crTargetWD["closedAt"] != null) {
      throw new HttpsError("failed-precondition", "모집이 종료된 업무입니다.");
    }
    const crTargetCounts = getWorkDetailCount(
      crSlotData as Record<string, unknown>, crTargetWD);
    const crTargetRequired =
      (crTargetWD["requiredCount"] as number | undefined) ?? 0;
    if (crTargetRequired > 0 &&
        crTargetCounts.confirmedCount >= crTargetRequired) {
      throw new HttpsError("failed-precondition", "제안할 업무의 정원이 이미 찼습니다.");
    }

    // ── 5. 대상 근로자 상태 ─────────────────────────────────────────────────
    const crTargetUserSnap = await db.collection("users").doc(crUid).get();
    if (!crTargetUserSnap.exists) {
      throw new HttpsError("not-found", "대상 사용자를 찾을 수 없습니다.");
    }
    const crTargetUser = crTargetUserSnap.data() ?? {};
    if (crTargetUser.isBlacklisted === true) {
      throw new HttpsError("failed-precondition", "제재 중인 근로자에게는 제안할 수 없습니다.");
    }
    const crAcctStatus =
      (crTargetUser.accountStatus as string | undefined) ?? "active";
    if (crAcctStatus !== "active") {
      throw new HttpsError("failed-precondition", "비활성 계정의 근로자에게는 제안할 수 없습니다.");
    }

    // ── 6. 관계 유일성 — B 자리에 이미 관계가 있으면 제안하지 않는다 ────────
    const crTargetAppId = `${crToId}_${crSlotId}_${targetWdId}_${crUid}`;
    const crRelated = await srvFindRelationApplications(
      crUid, crToId, crSlotId, targetWdId, crTargetAppId);
    const crTargetSelf =
      await db.collection("applications").doc(crTargetAppId).get();
    const crExisting = crTargetSelf.exists ? crTargetSelf :
      (crRelated.length > 0 ? crRelated[0] : null);
    const CR_REUSABLE = ENDED_OR_EXPIRED_APPLICATION_STATUSES;
    if (crExisting && crExisting.exists) {
      const eStatus = (crExisting.data()?.status as string | undefined) ?? "";
      if (!CR_REUSABLE.includes(eStatus)) {
        throw new HttpsError(
          "already-exists", "이미 이 업무에 대한 관계가 있는 근로자입니다.");
      }
    }

    // ── 7. 제안 조건 — 근로조건은 언제나 B다 ────────────────────────────────
    //   실제로 하는 일이 B이기 때문이다. 시간·휴게·야간·공제를 A에서 옮기면
    //   근로자가 잃는 것이 생긴다(R5.3C.1과 같은 규칙).
    const crTargetBaseWage = crTargetWD["wage"] as number | undefined;
    const crWageType = crTargetWD["wageType"] as string | undefined;
    const crOfferedSnapshot = buildCompensationSnapshot(crTargetWD);
    const crTargetBaseSnapshot = {...crOfferedSnapshot};
    let crOfferedWage = crTargetBaseWage;

    if (crIsMatch) {
      // 여기서 MATCH_SOURCE_WAGE는 "지금 확정된 A의 약정급여를 유지한다"는 뜻이다.
      const crSrcWageType = crSrcData.wageType as string | undefined;
      if (!crSrcWageType || !crWageType || crSrcWageType !== crWageType) {
        throw new HttpsError(
          "failed-precondition",
          "기존 근무와 제안 업무의 급여 기준(시급/일급)이 달라 " +
          "기존 급여를 그대로 승계할 수 없습니다."
        );
      }
      const crSrcWage = crSrcData.wage;
      if (typeof crSrcWage !== "number" || crSrcWage <= 0) {
        throw new HttpsError(
          "failed-precondition", "기존 근무의 급여 정보를 확인할 수 없습니다.");
      }
      crOfferedWage = crSrcWage;
      // 통상시급 provenance — MANUAL은 정책값이라 유지, AUTO는 새 금액에서 파생.
      if (srvResolveBaseHourlyWageMode(crTargetWD) === BASE_HOURLY_AUTO) {
        delete crOfferedSnapshot.baseHourlyWage;
        crOfferedSnapshot.baseHourlyWageMode = BASE_HOURLY_AUTO;
      }
    }

    // 최저임금은 제안 **전에** 본다 — 수락·근무 뒤에 처음 거부되지 않게.
    {
      const crWorkDateTs =
        crSrcData.workDate as admin.firestore.Timestamp | undefined;
      const crYear = kstWall(crWorkDateTs?.toMillis() ?? Date.now()).year;
      const crMinWage = await srvLoadMinimumWage(crYear);
      const crViolation = srvValidateMinimumWagePromise({
        // [R5-R0.1] 제안도 같은 규칙 — 가정한 모델로 법정 하한을 재지 않는다.
        wageType: srvResolveCanonicalWageType(crTargetWD),
        wage: crOfferedWage ?? 0,
        minimumWage: crMinWage,
        startTime: (crTargetWD["startTime"] as string | undefined) ?? "09:00",
        endTime: (crTargetWD["endTime"] as string | undefined) ?? "18:00",
        breakMinutes:
          (crOfferedSnapshot.breakMinutes as number | undefined) ?? 0,
      });
      if (crViolation) throw new HttpsError("failed-precondition", crViolation);
    }

    // ── 8. 유효기간 — 근무 시작 이후의 제안은 의미가 없다 ───────────────────
    //   시간이 지났다는 사실만으로 상태를 바꾸지 않는다. 저장해 두고
    //   수락 시점에 명시적으로 판정한다(스케줄러 없음).
    const crNow = admin.firestore.Timestamp.now();
    const crWorkDateMs =
      (crSrcData.workDate as admin.firestore.Timestamp).toMillis();
    const crSrcStart = (crSrcData.startTime as string | undefined) ?? "00:00";
    const [crSh, crSm] = crSrcStart.split(":").map(Number);
    const crWorkStartMs = crWorkDateMs +
      ((Number.isFinite(crSh) ? crSh : 0) * 60 +
        (Number.isFinite(crSm) ? crSm : 0)) * 60000;
    const crExpiresAt = admin.firestore.Timestamp.fromMillis(
      Math.min(crNow.toMillis() + 24 * 60 * 60 * 1000, crWorkStartMs));
    if (crExpiresAt.toMillis() <= crNow.toMillis()) {
      throw new HttpsError(
        "failed-precondition", "근무 시작 시각이 지나 업무를 변경할 수 없습니다.");
    }

    const crProposalId = `${sourceApplicationId}__${crNow.toMillis()}`;
    const crProposalRef = db.collection(CR_PROPOSAL_COL).doc(crProposalId);
    const crLockRef = db.collection(CR_LOCK_COL).doc(sourceApplicationId);

    const crSourcePromise = {
      applicationId: sourceApplicationId,
      wdId: crSrcWdId ?? null,
      workType: (crSrcData.selectedWorkType as string | undefined) ?? null,
      startTime: (crSrcData.startTime as string | undefined) ?? null,
      endTime: (crSrcData.endTime as string | undefined) ?? null,
      wage: (crSrcData.wage as number | undefined) ?? null,
      wageType: (crSrcData.wageType as string | undefined) ?? null,
      breakMinutes: (crSrcData.breakMinutes as number | undefined) ?? null,
      baseHourlyWage: (crSrcData.baseHourlyWage as number | undefined) ?? null,
      baseHourlyWageMode: srvResolveBaseHourlyWageMode(crSrcData),
    };
    const crTargetPromise = {
      wdId: targetWdId,
      workType: (crTargetWD["workType"] as string | undefined) ?? null,
      startTime: (crTargetWD["startTime"] as string | undefined) ?? null,
      endTime: (crTargetWD["endTime"] as string | undefined) ?? null,
      wage: crOfferedWage ?? null,
      wageType: crWageType ?? null,
      ...crOfferedSnapshot,
    };

    const crProposalData: Record<string, unknown> = {
      type: CR_TYPE,
      status: CR_PROPOSED,
      uid: crUid,
      businessId: crBizId,
      businessName: (crSrcData.businessName as string | undefined) ?? "",
      toTitle: (crToData.title as string | undefined) ?? "",
      sourceApplicationId,
      sourceWdId: crSrcWdId ?? null,
      sourceWorkType:
        (crSrcData.selectedWorkType as string | undefined) ?? null,
      sourcePromiseSnapshot: crSourcePromise,
      targetToId: crToId,
      targetSlotId: crSlotId,
      targetWdId,
      targetApplicationId: crTargetAppId,
      targetPromiseSnapshot: crTargetPromise,
      // [R5.3C.1] 감사 chain — "왜 B 업무인데 이 금액인가"를 복원할 수 있어야 한다.
      compensationOption,
      baseCompensationSnapshotAtProposal: {
        ...crTargetBaseSnapshot,
        wage: crTargetBaseWage ?? null,
        wageType: crWageType ?? null,
      },
      compensationSource: crIsMatch ?
        "CONFIRMED_REASSIGNMENT_MATCH_SOURCE" :
        "CONFIRMED_REASSIGNMENT_TARGET_BASE",
      workDate: crSrcData.workDate,
      createdBy: callerUid,
      createdAt: crNow,
      expiresAt: crExpiresAt,
      decidedAt: null,
      resultApplicationId: null,
      // append-only. 덮어쓰지 않는다.
      history: [{
        status: CR_PROPOSED, at: crNow, by: callerUid, action: "PROPOSED",
      }],
    };

    // ── 9. 생성 — lock으로 같은 source에 PROPOSED 하나만 ────────────────────
    //   쿼리로 "PROPOSED가 있나" 보는 것은 uniqueness가 아니다(R5.3C.2A).
    //   결정적 문서 하나를 두고 트랜잭션이 경합하게 한다.
    await db.runTransaction(async (crTx) => {
      // [ARCHIVE-WRITER-FENCE] 재배치 제안은 다른 업무 단위의 새 확정을 예약한다 — 사업장을 보지 않았다.
      await srvAssertBizOpenInTx(crTx, crBizId, ARCHIVE_NEW_WORK_MESSAGE);
      const [lockSnap, freshSrc] = await Promise.all([
        crTx.get(crLockRef), crTx.get(crSrcRef),
      ]);
      const activeId = lockSnap.exists ?
        (lockSnap.data()?.activeProposalId as string | undefined) : undefined;
      if (activeId) {
        const activeSnap = await crTx.get(
          db.collection(CR_PROPOSAL_COL).doc(activeId));
        const activeStatus = activeSnap.exists ?
          ((activeSnap.data()?.status as string | undefined) ?? "") : "";
        if (activeStatus === CR_PROPOSED) {
          throw new HttpsError(
            "already-exists",
            "이 근무에 이미 진행 중인 업무 변경 제안이 있습니다."
          );
        }
        // terminal이면 lock은 비어 있는 것과 같다 — 다음 제안이 가져간다.
      }
      // source가 그 사이 바뀌었으면 만들지 않는다.
      if (!freshSrc.exists) {
        throw new HttpsError("not-found", "지원서를 찾을 수 없습니다.");
      }
      const freshBlock =
        srvConfirmedReassignSourceBlock(freshSrc.data() ?? {});
      if (freshBlock) throw new HttpsError("failed-precondition", freshBlock);

      crTx.set(crProposalRef, crProposalData);
      crTx.set(crLockRef, {
        activeProposalId: crProposalId,
        uid: crUid,
        businessId: crBizId,
        sourceApplicationId,
        updatedAt: crNow,
      });
    });

    // ── 10. 근로자 알림 — POST_COMMIT_IDEMPOTENT_RECONCILABLE ───────────────
    await srvWriteCrNotification(crUid, `cr_proposed_${crProposalId}`, {
      type: "confirmedReassignmentProposed",
      title: "근무 변경 제안이 도착했어요",
      body: `${(crSrcData.businessName as string | undefined) ?? "사업장"}에서 ` +
        `'${(crTargetWD["workType"] as string | undefined) ?? "다른"}' 업무로 ` +
        "변경을 제안했습니다. 조건을 확인해주세요.",
      data: {
        proposalId: crProposalId,
        sourceApplicationId,
        businessId: crBizId,
        toId: crToId,
        slotId: crSlotId,
        targetWdId,
        action: "confirmedReassignmentDetail",
      },
    });

    return {success: true, proposalId: crProposalId, targetWdId};
  }
);
/**
 * [bundle3 · 읽기 묶음] callableGetMyConfirmedReassignmentProposals 의 handler 본문 — **옮기기만 했다**(본문 한 글자도 바꾸지 않음).
 *   개별 endpoint 와 callableGetReadBundle 이 같은 함수를 부른다(권한·검증·응답이 갈라지지 않게).
 * @param {CallableRequest} request 요청(auth · data 만 쓴다)
 * @return {Promise<unknown>} 기존 endpoint 응답 그대로
 */
// eslint-disable-next-line @typescript-eslint/no-explicit-any
async function srvHandleGetMyConfirmedReassignmentProposals(request: CallableRequest<any>) {
    const callerUid = requireAuth(request);
    const snap = await db.collection(CR_PROPOSAL_COL)
      .where("uid", "==", callerUid)
      .where("status", "==", CR_PROPOSED)
      .limit(50).get();
    return {proposals: snap.docs.map((d) => srvCrProposalView(d.id, d.data()))};
}

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  srvHandleGetMyConfirmedReassignmentProposals,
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
};
