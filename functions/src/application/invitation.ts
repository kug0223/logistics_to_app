// application/invitation.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {HttpsError} from "firebase-functions/v2/https";
import * as admin from "firebase-admin";
import {
  buildCompensationSnapshot,
  srvAssertAttendancePolicyConfirmed,
  srvBuildAttendancePolicySnapshot,
  srvBuildPolicyAcknowledgement,
  srvFindRelationApplications,
  srvIssuePersonNoBestEffort,
  srvLoadMinimumWage,
  srvNextActivationGeneration,
  srvWorkRegionKeyOfBusiness,
} from "./shared";
import {
  _shiftOverlapDayOffsets,
  srvInviteRecruitClosureBlock,
  srvInviteUnitBlock,
} from "../common/application";
import {srvShiftStartMsFrom} from "../common/attendance";
import {srvAssertBizOpenInTx} from "../common/business";
import {onCall, srvAssertAccountNotFrozenInTx} from "../common/callable";
import {srvConsentValidSameGeneration} from "../common/consent";
import {db} from "../common/firebase";
import {NOTIF_JOB_COL, srvNotificationJobDoc} from "../common/notify";
import {srvValidateMinimumWagePromise} from "../common/payroll";
import {srvKstDayStartMs, kstDayKey, kstWall, srvIsScheduledShiftEqual, SRV_SHIFT_TIME_INVALID} from "../common/kst";
import {authorizeBusiness, authorizeBusinessInTx, requireAuth} from "../common/guard";

/** [INVITE-PREACCEPT] 위 상태별 근로자용 거절 문구 — 다음 행동을 말한다. */
const SRV_INVITE_READINESS_WORKER_MESSAGE: Record<string, string> = {
  DOCUMENT_REQUIRED:
    "신분증이 등록되어 있지 않아요. 내 서류 관리에서 신분증을 등록한 뒤 다시 수락해 주세요.",
  CONSENT_REQUIRED:
    "사업장이 서류를 확인할 수 있도록 먼저 서류 열람에 동의해 주세요. " +
    "확인이 끝나면 수락할 수 있어요.",
  REVIEW_PENDING:
    "사업장이 서류를 확인하고 있어요. 확인이 끝나면 수락할 수 있어요.",
};

/**
 * [CONSENT-R4b] 초대 수락 시 기존 동의 보존 여부(O3 새 세대) — 위 판정 그대로.
 *
 * @param {FirebaseFirestore.DocumentData} fresh 트랜잭션이 읽은 초대 지원서
 * @param {number} nowMs 수락 시각
 * @return {{preserve: boolean, reason: string}} 보존 여부
 */
function srvInviteAcceptConsentPlan(
  fresh: FirebaseFirestore.DocumentData, nowMs: number
): {preserve: boolean; reason: string} {
  const r = srvConsentValidSameGeneration(fresh, nowMs);
  return {preserve: r.valid, reason: r.reason};
}

// ── callableInviteWorker ──────────────────────────────────────────────────────
// 관리자가 특정 근로자에게 TO 근무 초대를 발송한다.
// Input:
//   toId         string   — 공고 ID
//   businessId   string   — 사업장 ID
//   targetUid    string   — 초대 대상 근로자 UID
//   slotId?      string   — 단기 TO 슬롯 ID
//   workDate     string   — 단기: 근무일 ISO / 장기: 첫 출근일 ISO
//   workEndDate? string   — 장기 TO 종료일 ISO
//   workDays?    string[] — 장기 TO 근무 요일 (TO.workDays 그대로)
// Output: { success, applicationId }
export const callableInviteWorker = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);

    // [6.1 INV-01/02] selectedWorkType 추가 — 서버에서 wage/wageType 파생용
    // [Phase 8.1B.4] workDetailStartTime/workDetailEndTime — 동일 workType 복수 시 정확한 WorkDetail 식별
    const {toId, businessId, targetUid, slotId, workDate, workEndDate, workDays, selectedWorkType: rawSelectedWorkType,
      workDetailStartTime: rawWorkDetailStartTime, workDetailEndTime: rawWorkDetailEndTime} =
      request.data as {
        toId: string;
        businessId: string;
        targetUid: string;
        slotId?: string;
        workDate: string;
        workEndDate?: string;
        workDays?: string[];
        selectedWorkType?: unknown;
        workDetailStartTime?: unknown;
        workDetailEndTime?: unknown;
      };

    if (!toId || typeof toId !== "string") throw new HttpsError("invalid-argument", "toId가 필요합니다.");
    if (!businessId || typeof businessId !== "string") throw new HttpsError("invalid-argument", "businessId가 필요합니다.");
    if (!targetUid || typeof targetUid !== "string") throw new HttpsError("invalid-argument", "targetUid가 필요합니다.");
    if (!workDate || typeof workDate !== "string") throw new HttpsError("invalid-argument", "workDate가 필요합니다.");

    // [INVITE-WD-3] 업무 식별 입력은 형식부터 본다. 빈 문자열·공백·문자열 아닌 값은 "안 보냄"이 아니다.
    //   예전에는 업무명·시간을 모두 빼면 업무를 특정하지 않은 채 임금 없는 INVITED 를 만들었다(LOCAL 재현, CLOSEOUT.2 D-3).
    for (const [k, v] of [["selectedWorkType", rawSelectedWorkType], ["workDetailStartTime", rawWorkDetailStartTime], ["workDetailEndTime", rawWorkDetailEndTime]] as const) {
      if (v !== undefined && v !== null && (typeof v !== "string" || v.trim().length === 0)) {
        throw new HttpsError("invalid-argument", `${k} 형식이 올바르지 않습니다.`);
      }
    }
    let selectedWorkType = typeof rawSelectedWorkType === "string" ? rawSelectedWorkType : undefined;
    const workDetailStartTime = typeof rawWorkDetailStartTime === "string" ? rawWorkDetailStartTime : undefined;
    const workDetailEndTime = typeof rawWorkDetailEndTime === "string" ? rawWorkDetailEndTime : undefined;

    // [Phase 8.1B.4 FC] workDetail 시간 context 유효성 — fail-closed validation
    // start/end는 반드시 쌍으로 제공 (한쪽만 있으면 malformed request)
    const hasDetailStart = typeof workDetailStartTime === "string" && workDetailStartTime.length > 0;
    const hasDetailEnd   = typeof workDetailEndTime   === "string" && workDetailEndTime.length   > 0;
    if (hasDetailStart !== hasDetailEnd) {
      throw new HttpsError(
        "invalid-argument",
        "workDetailStartTime과 workDetailEndTime은 함께 제공되어야 합니다."
      );
    }
    // 시간 context가 있는데 selectedWorkType이 없으면 ambiguous — 차단
    if ((hasDetailStart || hasDetailEnd) && !selectedWorkType) {
      throw new HttpsError(
        "invalid-argument",
        "workDetailStartTime/End 사용 시 selectedWorkType이 필요합니다."
      );
    }

    // ── 1. 관리자 권한 검증 ──────────────────────────────────────────────────
    // 초대는 TO 관리 범주 — 하위 관리자는 canManageTo(사업장 관계로 판정 · POSTING-AUTH-43).
    const {bizData: invBizData} = await authorizeBusiness(callerUid, businessId, {perm: "canManageTo"});

    // [R7-PAYROLL-POLICY.4] 초대도 근로자에게 가는 **조건 제시**다.
    //   근태·급여 기준이 확인되지 않은 상태로 초대를 보내면, 근로자는 수락
    //   단계에서 이유를 알 수 없는 거부를 만난다(그 경로는 고용주 설정
    //   내부를 알려주지 않는다). 보내는 쪽에서 막고 관리자에게 말한다.
    srvAssertAttendancePolicyConfirmed(invBizData);

    // ── 2. 자기 자신 초대 차단 (서버 재검증) ────────────────────────────────
    if (targetUid === callerUid) {
      throw new HttpsError("invalid-argument", "자기 자신에게는 초대를 보낼 수 없습니다.");
    }

    // [L57 r3 · 판정291 B7] 관리자 인가·자기 초대 판정을 통과한 뒤, 요청 값만으로 정해지는 읽기를 **함께** 출발한다
    //   (대상 사용자 · 공고 · 슬롯 · 초대 설정 · 중복 초대). 판정은 아래에서 예전 순서 그대로 하나씩 기다린다.
    //   앞 판정에서 끝나면 출발한 읽기 몇 건이 결과 없이 버려진다(쓰기 0 · 처리되지 않은 거부 0).
    //   경로 오류(잘못된 id)는 async 로 감싸 예전과 같은 자리(그 읽기를 기다리는 곳)에서 던진다.
    const invQuiet = <T>(p: Promise<T>): Promise<T> => { p.catch(() => undefined); return p; };
    const invTargetP = invQuiet((async () => db.collection("users").doc(targetUid).get())());
    const invToP = invQuiet((async () => db.collection("tos").doc(toId).get())());
    const invSlotP = slotId ?
      invQuiet((async () => db.collection("tos").doc(toId).collection("slots").doc(slotId).get())()) : null;
    const invAvP = invQuiet((async () => db.collection("worker_availability")
      .doc(targetUid).get())());
    const invDupP = invQuiet((async () => db.collection("applications")
      .where("toId", "==", toId)
      .where("uid", "==", targetUid)
      .where("status", "in", ["INVITED", "CONFIRMED", "CONTRACT_PENDING", "REJECTED", "EXPIRED"])
      .limit(10)
      .get())());

    // ── 3. 대상 근로자 존재 및 역할 확인 ─────────────────────────────────────
    const targetSnap = await invTargetP;
    if (!targetSnap.exists) throw new HttpsError("not-found", "대상 사용자를 찾을 수 없습니다.");
    const targetData = targetSnap.data()!;
    const targetName = (targetData.name as string | undefined) ?? "근로자";

    // [M-3 수정] 관리자·슈퍼어드민에게 초대 발송 차단 — USER 역할만 허용
    const targetRole = (targetData.role as string | undefined) ?? "";
    if (targetRole !== "USER") { // srv-common-ok: 초대 대상 근로자의 역할 확인(호출자 인가 아님)
      throw new HttpsError("invalid-argument", "근로자(USER) 역할의 사용자에게만 초대를 보낼 수 있습니다.");
    }
    // [R1-PATCH-4] 비활성 계정 초대 차단 — accountStatus drift 방지
    const targetAccountStatus = (targetData.accountStatus as string | undefined) ?? "active";
    if (targetAccountStatus !== "active") {
      throw new HttpsError("failed-precondition", "비활성 계정의 근로자에게는 초대를 보낼 수 없습니다.");
    }
    // [R1-PATCH-4] 플랫폼 제재 중 근로자 초대 차단 — restrictedUntil drift 방지
    const targetRestrictedUntil = targetData.restrictedUntil as admin.firestore.Timestamp | undefined;
    if (targetRestrictedUntil && targetRestrictedUntil.toDate() > new Date()) {
      throw new HttpsError("failed-precondition", "현재 플랫폼 제재 중인 근로자에게는 초대를 보낼 수 없습니다.");
    }

    // ── 4. TO 존재 및 상태 확인 ─────────────────────────────────────────────
    const toRef = db.collection("tos").doc(toId);
    const toSnap = await invToP;
    if (!toSnap.exists) throw new HttpsError("not-found", "공고를 찾을 수 없습니다.");
    const toData = toSnap.data()!;

    // businessId 교차검증
    if ((toData.businessId as string | undefined) !== businessId) {
      throw new HttpsError("permission-denied", "공고가 해당 사업장에 속하지 않습니다.");
    }

    const toStatus = (toData.status as string | undefined) ?? "";
    // [INVITE-TERMINAL] 공개 지원이 **자동으로** 마감된 뒤에도 근무 시작 전까지는
    //   관리자가 비공개 인력 제안(초대)을 보낼 수 있다 — 공개 지원을 다시 열지 않는다.
    //   그래서 종료 판정은 수락·동의·검토와 **같은 함수**를 쓴다: 수동 마감·사업장
    //   비활성·삭제·게시 만료·사유 없는 CLOSED 는 계속 막고, 자동 접수 마감
    //   (ALL_SLOTS_EXPIRED 계열, 공고 applicationDeadline 경과)만 통과시킨다.
    //   이전에는 status CLOSED 를 이유 없이 막아 슬롯 구성에 따라 결과가 갈렸다.
    if (srvInviteRecruitClosureBlock(toData, undefined, undefined) != null) {
      throw new HttpsError("failed-precondition", "마감된 공고에는 초대를 보낼 수 없습니다.");
    }
    // [BUG-09 수정] FULL 상태에서도 초대 차단 — 수락 시 totalConfirmed 오버부킹 방지
    // [INVITE-CAPACITY] 슬롯 공고는 공고 FULL 이 아니라 **이 업무·슬롯 정원**을 본다
    //   (아래 단위 가드 + 트랜잭션 재검증). 슬롯 없는 공고만 공고가 모집 단위다.
    const inviteIsSlotBased = typeof slotId === "string" && slotId.length > 0;
    if (toStatus === "FULL" && !inviteIsSlotBased) {
      throw new HttpsError("failed-precondition", "정원이 마감된 공고에는 초대를 보낼 수 없습니다.");
    }

    // ── 5. 슬롯 정보 조회 (단기 TO — 시간 정보 추출) ────────────────────────
    let startTime = (toData.startTime as string | undefined) ?? "";
    let endTime   = (toData.endTime   as string | undefined) ?? "";
    // [6.1 INV-01/02] 슬롯 workDetails — wage/wageType 파생에 사용 (slotId 없으면 빈 배열)
    let slotWorkDetails: Record<string, unknown>[] = [];
    // [WD-SLOT-PARITY] slot 이 있으면 그 날짜가 authoritative 다.
    //   아래에서 정규화한 workDate 와 대조한다.
    let invSlotDayMs: number | null = null;
    let inviteSlotData: Record<string, unknown> | undefined;

    if (slotId) {
      const slotSnap = await invSlotP!;
      // [WD-SLOT-PARITY] slotId 를 받았는데 그 슬롯이 없는 것은 **장기공고가
      //   아니다**. 예전에는 `if (exists)` 로 감싸 둬서, 없는 slotId·다른
      //   TO 의 slotId(경로상 not-exists)가 조용히 통과하고 날짜 일치
      //   검사까지 건너뛰었다 — 형식만 정상인 엉뚱한 초대가 만들어진다.
      //   `callableApplyToTO` 는 이미 같은 자리에서 not-found 를 던진다.
      if (!slotSnap.exists) {
        throw new HttpsError(
          "not-found", "선택한 근무 일정을 찾을 수 없습니다. 새로고침 후 다시 시도해 주세요.");
      }
      startTime = (slotSnap.data()!.startTime as string | undefined) ?? startTime;
      endTime   = (slotSnap.data()!.endTime   as string | undefined) ?? endTime;
      // [INVITE-TERMINAL] 날짜 단위 종료도 같은 판정이다(자동 접수 마감은 통과).
      inviteSlotData = slotSnap.data() as Record<string, unknown>;
      if (srvInviteRecruitClosureBlock(toData, inviteSlotData, undefined) != null) {
        throw new HttpsError("failed-precondition", "마감된 슬롯에는 초대를 보낼 수 없습니다.");
      }
      slotWorkDetails = (slotSnap.data()!.workDetails as Record<string, unknown>[] | undefined) ?? [];
      const invSlotDateTs =
        slotSnap.data()!.date as admin.firestore.Timestamp | undefined;
      if (!invSlotDateTs) {
        throw new HttpsError(
          "failed-precondition", "근무 일정의 날짜 정보를 확인할 수 없습니다.");
      }
      invSlotDayMs = srvKstDayStartMs(invSlotDateTs.toMillis());
    }

    // ── 5.5. [6.1 INV-01/02] selectedWorkType 기준 wage/wageType 서버 파생 ──
    // canonical authority: slot.workDetails 우선, 없으면 TO.workDetails
    // 클라이언트 전달 wage 직접 신뢰 금지 — TO/slot 원본에서 파생
    let derivedWage: number | undefined;
    let derivedWageType: string | undefined;

    let inviteResolvedWdId: string | undefined; // [Phase 8.1E.2]
    // [POSTING-V2-03I.3] 초대도 지원과 같은 약속을 만든다.
    //   경로에 따라 조건 출처가 달라지면 안 된다.
    let inviteMatchedWD: Record<string, unknown> | undefined;
    // [INVITE-WD-3] 업무명 없이 온 옛 payload 는 이 근무일(없으면 공고)의 업무 정의가 **하나뿐일 때만** 그 업무로 본다.
    //   여럿이거나 없으면 저장·알림 전에 거절한다 — 첫 업무로 채우지 않는다.
    if (!selectedWorkType) {
      const wdsAll = slotWorkDetails.length > 0
        ? slotWorkDetails
        : (toData.workDetails as Record<string, unknown>[] | undefined) ?? [];
      const only = wdsAll.length === 1 ? wdsAll[0]["workType"] : undefined;
      if (typeof only === "string" && only.length > 0) {
        selectedWorkType = only;
      } else {
        throw new HttpsError("failed-precondition",
          "초대할 업무를 특정할 수 없습니다. 업무와 근무 시간을 함께 지정해주세요.", {code: "INVITE_WORK_UNRESOLVED"});
      }
    }
    if (selectedWorkType) {
      const wds = slotWorkDetails.length > 0
        ? slotWorkDetails
        : (toData.workDetails as Record<string, unknown>[] | undefined) ?? [];
      // [Phase 8.1B.4] 동일 workType 복수 WorkDetail 대응 — workType + startTime + endTime 3중 매칭
      // workDetailStartTime/workDetailEndTime이 제공된 경우 정확히 일치하는 WorkDetail만 선택
      // 미제공 시 workType 첫 매칭으로 폴백 (단일 WorkDetail 공고 하위 호환)
      // [Phase 8.1E.2A] 일반 초대 ambiguity guard
      // 시간 context 없이 동일 workType workDetail이 2개 이상이면 silent first-match 금지
      if (!hasDetailStart && !hasDetailEnd) {
        const sameTypeWDs = wds.filter((wd) => (wd.workType as string | undefined) === selectedWorkType);
        if (sameTypeWDs.length > 1) {
          throw new HttpsError(
            "failed-precondition",
            `동일 업무 유형(${selectedWorkType})의 근무 시간대가 여러 개입니다. workDetailStartTime/workDetailEndTime을 함께 지정해주세요.`
          );
        }
      }
      const matchedWD = wds.find((wd) => {
        const typeMatch = (wd.workType as string | undefined) === selectedWorkType;
        if (!typeMatch) return false;
        if (workDetailStartTime && workDetailEndTime) {
          return (wd.startTime as string | undefined) === workDetailStartTime &&
                 (wd.endTime   as string | undefined) === workDetailEndTime;
        }
        return true;
      });
      if (matchedWD) {
        if (typeof matchedWD.wage === "number")    derivedWage     = matchedWD.wage as number;
        if (typeof matchedWD.wageType === "string") derivedWageType = matchedWD.wageType as string;
        inviteResolvedWdId = matchedWD.wdId as string | undefined; // [Phase 8.1E.2]
        inviteMatchedWD = matchedWD;
        // [Phase 8.1B.4] matchedWD의 startTime/endTime으로 보정 — 슬롯 레벨 시간보다 정확
        if (typeof matchedWD.startTime === "string" && matchedWD.startTime) startTime = matchedWD.startTime as string;
        if (typeof matchedWD.endTime   === "string" && matchedWD.endTime)   endTime   = matchedWD.endTime   as string;
      } else if (hasDetailStart && hasDetailEnd) {
        // [Phase 8.1B.4 FC] 시간 exact context 제공 → exact match 실패 → fail-closed
        // wage 없는 Application 생성 금지. 다른 workDetail 임의 사용 금지.
        throw new HttpsError(
          "failed-precondition",
          `초대 대상 업무를 찾을 수 없습니다: ${selectedWorkType} ${workDetailStartTime}~${workDetailEndTime}`
        );
      }
    }
    // [INVITE-WD-3] 시간 없이 온 업무명이 공고에 없으면 예전에는 조용히 통과했다(업무·임금 없는 초대).
    if (!inviteMatchedWD) {
      throw new HttpsError("failed-precondition",
        `초대 대상 업무를 찾을 수 없습니다: ${selectedWorkType}`, {code: "INVITE_WORK_UNRESOLVED"});
    }

    // ── 5-R2.3. 초대 지역 동의 재검증 (mutation-time) ─────────────────────────
    //
    // [SYSTEM-INTEGRATION-R2.3 §15] BLOCKER 조건.
    //
    //   후보 reader에서만 확인하면 다음이 통과한다:
    //     관리자가 후보 목록을 연다
    //     → 근로자가 `초대 받기 OFF` 또는 그 지역을 제거
    //     → 관리자가 화면에 남아 있던 오래된 행에서 초대를 보낸다
    //   목록은 스냅샷이고 초대는 지금 일어나는 사건이다.
    //
    // [§16] 근무 지역도 지금 다시 읽는다. 클라이언트가 보낸 지역 값은 쓰지
    //   않는다 — 애초에 받지도 않는다.
    //
    //   실패하면 여기서 끝난다: Application도, 카운터도, 알림도 만들지 않는다(§26).
    // [INVITE-TERMINAL] 업무 단위 종료·정원 — 초대가 들어갈 **그 자리**를 본다.
    //   (근무 시작 경과는 아래 inviteShiftStartMs 가드, 트랜잭션 안에서 한 번 더.)
    if (inviteSlotData) {
      const unitBlock = srvInviteUnitBlock(toData, inviteSlotData, inviteResolvedWdId);
      if (unitBlock) throw new HttpsError("failed-precondition", unitBlock);
    }

    // [L57 r3] 사업장 문서는 위 관리자 인가(authorizeBusiness)가 이 요청에서 읽은 것을 쓴다(같은 문서 재읽기 0 · 지역은 여전히 입력이 아니라 사업장 문서에서).
    const inviteBizSnap = invBizData;
    if (inviteBizSnap === undefined) {
      throw new HttpsError("not-found", "사업장을 찾을 수 없습니다.");
    }
    const inviteWorkRegionKey =
      srvWorkRegionKeyOfBusiness(inviteBizSnap);
    if (!inviteWorkRegionKey) {
      throw new HttpsError(
        "failed-precondition",
        "[R2.3] WORK_REGION_UNRESOLVED: 근무 지역을 특정하지 못해 초대할 수 없습니다."
      );
    }
    const inviteAvSnap = await invAvP;
    const inviteAvData = inviteAvSnap.data();
    if (!inviteAvSnap.exists || inviteAvData?.["inviteEnabled"] !== true) {
      throw new HttpsError(
        "failed-precondition", "이 근로자는 현재 근무 초대를 받지 않습니다.");
    }
    const inviteAllowedKeys =
      (inviteAvData?.["inviteRegionKeys"] as string[] | undefined) ?? [];
    if (!inviteAllowedKeys.includes(inviteWorkRegionKey)) {
      throw new HttpsError(
        "failed-precondition",
        "이 근로자가 초대 받을 지역으로 선택하지 않은 근무입니다."
      );
    }
    // [R2.3 CLOSURE §5] 그 날짜의 근무 가능 여부도 지금 다시 읽는다.
    //
    //   지역만 확인하면 다음이 통과한다:
    //     관리자가 후보 목록을 연다 (A: 9/22 가능)
    //     → A가 9/22 가능일을 제거
    //     → 관리자가 화면에 남아 있던 행에서 초대
    //   후보 목록은 스냅샷이고, 스냅샷을 authoritative하게 믿지 않는다.
    //   canonical `dates`로 본다 — 파생 인덱스(inviteKeys)가 아니다.
    // [CROSS-DOMAIN-R5.1G.2] 이 날짜 라벨을 아래 충돌 검사도 같이 쓴다.
    const invDateKey = kstDayKey(new Date(workDate).getTime());
    if (slotId) {
      const invAvDates =
        (inviteAvData?.["dates"] as string[] | undefined) ?? [];
      if (!invAvDates.includes(invDateKey)) {
        throw new HttpsError(
          "failed-precondition",
          "이 근로자가 해당 날짜의 근무 가능일을 등록하지 않았습니다."
        );
      }
    }

    // ── 6. 중복 초대 방지 + 동일 recruiting unit 거절/만료 재초대 차단 ─────────
    // INVITED/CONFIRMED/CONTRACT_PENDING: TO 레벨 중복 차단 (totalConfirmed 이중 증가 위험)
    // [R1.1-PATCH-2] REJECTED/EXPIRED: wdId 레벨 precision — 다른 wdId는 별도 unit, 통과
    //   - EXPIRED: 항상 INVITED 흐름 → wdId 동일 시 차단
    //   - REJECTED + invitedAt 존재: 근로자 스스로 거절 → wdId 동일 시 차단
    //   - REJECTED + invitedAt 없음: 관리자가 PENDING 거절 → 재초대 허용
    const dupSnap = await invDupP;
    for (const dupDoc of dupSnap.docs) {
      const dupData = dupDoc.data();
      const dupStatus = dupData.status as string;
      if (dupStatus === "INVITED") {
        throw new HttpsError("already-exists", "이미 이 공고에 초대가 발송된 근로자입니다.");
      }
      if (dupStatus === "CONFIRMED" || dupStatus === "CONTRACT_PENDING") {
        throw new HttpsError("already-exists", "이미 이 공고에 확정된 근로자입니다.");
      }
      // [R1.1-PATCH-2] REJECTED/EXPIRED: wdId 레벨 precision + REJECTED origin 구분
      if (dupStatus === "REJECTED" || dupStatus === "EXPIRED") {
        const dupSlotId = dupData.slotId as string | undefined;
        if (slotId && dupSlotId === slotId) {
          const dupWdId = dupData.wdId as string | undefined;
          // wdId 양쪽 모두 있을 때 정밀 비교 — 어느 한쪽 없으면 슬롯 레벨 fallback
          const isWdMatch = (!inviteResolvedWdId || !dupWdId) ? true : (inviteResolvedWdId === dupWdId);
          if (isWdMatch) {
            if (dupStatus === "EXPIRED") {
              throw new HttpsError("already-exists", "해당 근로자의 동일 모집 초대가 이미 만료되었습니다.");
            }
            // REJECTED: 근로자 스스로 거절한 경우(invitedAt 존재)만 차단
            // 관리자가 PENDING 거절한 경우(invitedAt 없음)는 재초대 허용
            const dupInvitedAt = dupData.invitedAt;
            if (dupInvitedAt !== undefined && dupInvitedAt !== null) {
              throw new HttpsError("already-exists", "해당 근로자가 동일 모집의 초대를 이미 거절했습니다.");
            }
            // invitedAt 없음 → 관리자 PENDING 거절 → 재초대 허용 (이 문서 통과)
          }
        }
      }
    }

    // [B5 · 12-07 invalid] 시작 == 종료 약속으로는 초대하지 않는다(업무·슬롯에서 최종으로 정해진 시각 · 출근 거절과 같은 판정).
    if (srvIsScheduledShiftEqual(startTime, endTime)) {
      throw new HttpsError("failed-precondition",
        "이 업무의 시작·종료 시간이 같아 초대할 수 없습니다. 업무 시간을 고친 뒤 초대해 주세요.",
        {code: SRV_SHIFT_TIME_INVALID});
    }

    // ── 6.5. [R1-PATCH-6] 스케줄 충돌 사전 검증 (early safety) ──────────────
    // callableAcceptTOInvitation transaction에서도 재검증 (ACCEPT_REVALIDATION = final authority)
    // 충돌 중 근로자에게 불필요한 초대 알림 발송 방지
    if (startTime && endTime) {
      // [CROSS-DOMAIN-R5.1G.2] 창을 UTC 자정으로 잡으면 같은 날을 놓친다.
      //
      //   workDate는 **KST 자정** 타임스탬프로 저장된다(2026-09-18 → 09-17T15:00Z).
      //   그런데 여기서는 `new Date("2026-09-18")`(= UTC 자정)부터 24시간을
      //   창으로 썼다. 그 창은 같은 KST 날짜의 확정 근무를 통째로 건너뛴다.
      //   실측(R5.1G.2): 09-18 13:00~19:00 확정이 있는 근로자에게 09-18
      //   09:00~18:00 초대가 **생성됐고**, 수락 단계에서야 거부됐다 —
      //   받을 수 없는 초대와 알림, 그리고 풀리지 않는 대기 1건이 남는다.
      //
      //   수락 경로(ACCEPT_REVALIDATION)는 KST 달력일로 비교해 제대로 막는다.
      //   두 자리가 같은 규칙을 쓰게 맞춘다 — 창은 넉넉히 잡고 날짜는 KST로 본다.
      const invWdObj  = new Date(workDate);
      const invQryFrom = new Date(invWdObj.getTime() - 24 * 60 * 60 * 1000);
      // [12-06 R3] 다음 날 새벽 근무도 전날(=초대일) 야간과 겹칠 수 있다 — 창은 초대일 전날 ~ 다음 날까지.
      const invQryTo   = new Date(invWdObj.getTime() + 2 * 24 * 60 * 60 * 1000);
      const invConflictSnap = await db.collection("applications")
        .where("uid", "==", targetUid)
        .where("status", "in", ["CONFIRMED", "CONTRACT_PENDING"])
        .where("workDate", ">=", admin.firestore.Timestamp.fromDate(invQryFrom))
        .where("workDate", "<",  admin.firestore.Timestamp.fromDate(invQryTo))
        .limit(200)
        .get();
      for (const conflictDoc of invConflictSnap.docs) {
        const cd     = conflictDoc.data();
        const cStart = cd.startTime as string | undefined;
        const cEnd   = cd.endTime   as string | undefined;
        if (!cStart || !cEnd) continue;
        // 넓힌 창에서 KST 근무일 차이 k(초대일 D ↔ 확정 근무일 D+k)를 붙여 실제 구간으로 본다(좌석 엔진과 같은 판정).
        const cWdTs = cd.workDate as admin.firestore.Timestamp | undefined;
        if (!cWdTs) continue;
        const cKey = kstDayKey(cWdTs);
        const dayDiff = Math.round((Date.parse(`${cKey}T00:00:00Z`) - Date.parse(`${invDateKey}T00:00:00Z`)) / 86400000);
        if (Math.abs(dayDiff) > 1) continue;
        if (_shiftOverlapDayOffsets(startTime, endTime, cStart, cEnd).includes(dayDiff)) {
          throw new HttpsError(
            "failed-precondition",
            "해당 근로자는 동일 시간대에 이미 확정된 일정이 있습니다."
          );
        }
      }
    }

    // [CROSS-DOMAIN-R5.3C.2] 초대도 근로자에게 가는 약속이다 — 같은 문턱을 둔다.
    //   판정식·최저임금 출처는 지원·제안·급여확정과 모두 같다.
    if (derivedWage !== undefined && derivedWageType !== undefined) {
      const invSnapshot = buildCompensationSnapshot(inviteMatchedWD);
      const invMinWage = await srvLoadMinimumWage(kstWall(new Date(workDate).getTime()).year);
      const invViolation = srvValidateMinimumWagePromise({
        wageType: derivedWageType,
        wage: derivedWage,
        minimumWage: invMinWage,
        startTime: (inviteMatchedWD?.["startTime"] as string | undefined) ??
          workDetailStartTime ?? "09:00",
        endTime: (inviteMatchedWD?.["endTime"] as string | undefined) ??
          workDetailEndTime ?? "18:00",
        breakMinutes: (invSnapshot.breakMinutes as number | undefined) ?? 0,
      });
      if (invViolation) {
        throw new HttpsError("failed-precondition", invViolation);
      }
    }

    // ── 7. INVITED 지원서 생성 ───────────────────────────────────────────────
    const inviteTime = admin.firestore.Timestamp.now();
    const expiresAt  = admin.firestore.Timestamp.fromMillis(
      inviteTime.toMillis() + 24 * 60 * 60 * 1000  // +24시간
    );

    // [WD-CANON] 근무일은 **그 날 KST 자정 instant** 로 저장한다.
    //
    //   `workDate` 는 문자열이고, JS 는 `'2026-10-15'` 같은 날짜-only ISO 를
    //   **UTC 자정**으로 파싱한다. 그대로 저장하면 `KST 09:00` 이 되어,
    //   `srvShiftStartMsFrom(workDateMs + 벽시계)` 를 쓰는 취소 5분 cutoff·
    //   노쇼 확정 guard 가 그 지원서에서만 9시간 늦게 열린다
    //   (DEV 실측: 36건 중 4건이 이렇게 오염됐고 전부 초대 경로였다).
    //
    //   `srvKstDayStartMs` 는 idempotent 다 — 이미 KST 자정인 입력은 그대로
    //   두고, 같은 KST 날짜의 자정으로만 보낸다(날짜를 바꾸지 않는다).
    const invWorkDateMs = new Date(workDate).getTime();
    if (!Number.isFinite(invWorkDateMs)) {
      throw new HttpsError("invalid-argument", "workDate 형식이 올바르지 않습니다.");
    }
    const workDateTs = admin.firestore.Timestamp.fromMillis(
      srvKstDayStartMs(invWorkDateMs));
    // [WD-SLOT-PARITY] 정규화해도 **잘못 고른 날**은 걸러지지 않는다.
    //   slot 이 있으면 그 날짜와 같아야 한다 — 다르면 형식만 정상인 엉뚱한
    //   초대가 된다. 기존 DEV 36건은 전부 일치하므로 정상 흐름을 막지 않는다.
    if (invSlotDayMs !== null && invSlotDayMs !== workDateTs.toMillis()) {
      throw new HttpsError(
        "failed-precondition",
        "초대 날짜가 공고 일정과 일치하지 않습니다. 새로고침 후 다시 시도해 주세요.");
    }
    let workEndDateTs: admin.firestore.Timestamp | null = null;
    if (workEndDate) {
      const invEndMs = new Date(workEndDate).getTime();
      if (!Number.isFinite(invEndMs)) {
        throw new HttpsError(
          "invalid-argument", "workEndDate 형식이 올바르지 않습니다.");
      }
      workEndDateTs = admin.firestore.Timestamp.fromMillis(
        srvKstDayStartMs(invEndMs));
    }
    // [BUG-12 수정] workDays 빈 배열 장기 TO 오분류 방지
    // workEndDate가 있거나 workDays 요일이 있으면 장기 TO로 판별
    const isLong = !slotId && (
      (typeof workEndDate === "string" && workEndDate.length > 0) ||
      (Array.isArray(workDays) && workDays.length > 0)
    );

    // [INVITE-START-GUARD] 수락 마감은 **초대+24시간과 근무 시작 중 더 이른 쪽**이다.
    //
    //   24시간만 보면 근무가 끝난 뒤에도 수락이 열려 있다. DEV 실측:
    //   10-15 10:09 초대 → 만료 10-16 10:09 인데 근무는 10-15 20:00~22:00 이라
    //   **근무 종료 후 12.2시간** 동안 CONFIRMED 를 만들 수 있었다.
    //
    //   저장값을 좁혀 두면 UI 만료 표시·만료 스케줄러·대기 인원 해제가 모두
    //   같은 계약을 따른다(각 소비자를 따로 고치지 않는다). 수락 callable 은
    //   저장값을 믿지 않고 트랜잭션 안에서 canonical 날짜·시작시간을 다시 본다.
    //
    //   장기 근무는 시작 시각의 의미가 다르므로(여러 날) 좁히지 않는다.
    const inviteShiftStartMs = isLong ?
      null : srvShiftStartMsFrom(workDateTs.toMillis(), startTime);
    // [INVITE-LIFECYCLE] 근무가 이미 시작됐으면 초대를 만들지 않는다.
    //   아래 만료식은 min(+24h, 근무 시작)이라, 시작이 지난 뒤 만들면
    //   **이미 만료된** INVITED 가 생긴다 — 근로자는 수락할 수 없는데 대기
    //   집계(pendingCount)는 스케줄러가 EXPIRED 로 바꿀 때까지 +1 로 남는다.
    //   모든 쓰기(아래 트랜잭션) 이전이다.
    if (inviteShiftStartMs != null && Date.now() >= inviteShiftStartMs) {
      throw new HttpsError(
        "failed-precondition", "근무가 이미 시작되어 초대할 수 없습니다.");
    }
    const inviteExpiresAtTs =
      (inviteShiftStartMs != null && inviteShiftStartMs < expiresAt.toMillis()) ?
        admin.firestore.Timestamp.fromMillis(inviteShiftStartMs) : expiresAt;

    const appData: Record<string, unknown> = {
      toId,
      businessId,
      businessName: (invBizData?.name as string | undefined) ?? "",
      toTitle:      (toData.title     as string | undefined) ?? "",
      uid:          targetUid,
      applicantName: targetName,
      status:        "INVITED",
      type: isLong ? "long_term" : "short",  // [BUG-01 수정] applicationType(X)→type(O), "longTerm"→"long_term", "shortTerm"→"short"
      startTime,
      endTime,
      workDate: workDateTs,
      ...(workEndDateTs && {workEndDate: workEndDateTs}),
      ...(Array.isArray(workDays) && workDays.length > 0 && {workDays}),
      ...(slotId && {slotId}),
      // [6.1 INV-01] selectedWorkType — workType 그룹핑 및 출퇴근 workType 매핑용
      ...(selectedWorkType && {selectedWorkType}),
      // [6.1 INV-02] wage/wageType — TO/slot canonical 원본에서 파생 (snapshotWage 보장)
      ...(derivedWage !== undefined  && {wage: derivedWage}),
      ...(derivedWageType !== undefined && {wageType: derivedWageType}),
      // [POSTING-V2-03I.3] 금액과 같은 정의의 산정 조건
      ...buildCompensationSnapshot(inviteMatchedWD),
      // [R7-PAYROLL-POLICY.4] 근태 반올림 기준도 같은 약속의 일부다 —
      //   직접 지원과 초대가 같은 시점에 같은 것을 고정한다.
      // [R7-PAYROLL-POLICY.4A] 초대는 관리자가 **이 조건을 제시하는 행위**다.
      //   그래서 확인 기록도 지금 남긴다 — 근로자가 나중에 수락할 때 사업장이
      //   그 사이 기준을 바꿨더라도 이 약속의 책임 chain 이 끊기지 않는다.
      ...(() => {
        const s = srvBuildAttendancePolicySnapshot(invBizData);
        if (s == null) return {};
        return {
          attendancePolicySnapshot: s,
          attendancePolicyAcknowledgement:
            srvBuildPolicyAcknowledgement(s, callerUid),
        };
      })(),
      // [Phase 8.1E.2] wdId — immutable workDetail canonical identity
      ...(inviteResolvedWdId && {wdId: inviteResolvedWdId}),
      invitedBy:       callerUid,
      invitedAt:       inviteTime,
      inviteExpiresAt: inviteExpiresAtTs,
      appliedAt:       inviteTime,
      statusHistory: [{
        status: "INVITED",
        at: inviteTime,
        by: callerUid,
        action: "INVITE_SENT",
      }],
    };

    // [SYSTEM-INTEGRATION-R2] 초대 Application의 식별자 = 자연키.
    //
    //   이전에는 auto-id였다. 그래서 위 6번의 중복 검사(비-트랜잭션 read)와
    //   여기의 batch 사이에 두 번째 호출이 끼어들면 둘 다 검사를 통과하고
    //   Application 2건 · pendingCount +2 · 알림 2건이 만들어졌다.
    //   버튼 중복 탭, 네트워크 재시도, 두 관리자의 동시 초대가 모두 그 경로다.
    //
    //   callableApplyToTO는 같은 근무 단위에 대해 이미
    //   `toId_slotId_{wdId|workType}_uid` 결정적 id를 쓴다. 초대도 같은 키를
    //   쓰면 (a) 한 근무 단위에 한 사람당 Application 하나라는 불변식이
    //   지원·초대 양쪽에 똑같이 서고, (b) 동시 호출은 트랜잭션 경합으로
    //   한쪽만 성공한다.
    const inviteDiscriminator =
      (inviteResolvedWdId && inviteResolvedWdId.length > 0) ?
        inviteResolvedWdId :
        (selectedWorkType ?? "unknown");
    const inviteComplexId = slotId
      ? `${toId}_${slotId}_${inviteDiscriminator}_${targetUid}`
      : `${toId}_${inviteDiscriminator}_${targetUid}`;
    // [CROSS-DOMAIN-R5.3C.2] 위 6번 중복 검사는 PENDING을 보지 않는다 —
    //   다른 업무에 지원 중인 사람에게 초대를 보내는 것은 정상이기 때문이다.
    //   그런데 **같은 업무**에 직접 지원(PENDING)한 사람은 문서 id가 달라
    //   (composite) 이 자리에서도 걸리지 않았다. 결과는 한 사람 / 한 업무에
    //   문서 2건, pendingCount 2 — DEV 실측으로 확인했다.
    //   관계로 찾아 이미 있는 문서에 수렴한다. id는 바꾸지 않는다.
    const inviteRelated = await srvFindRelationApplications(
      targetUid, toId, slotId, inviteResolvedWdId, inviteComplexId);
    const inviteRelation = inviteRelated.length > 0 ? inviteRelated[0] : null;
    const newAppRef = db.collection("applications")
      .doc(inviteRelation ? inviteRelation.id : inviteComplexId);

    // [Phase 8.1E.2A] INVITED는 pendingCount에 포함 — Application 생성과 카운터를 atomic하게 커밋
    // [R2] batch → transaction: 같은 문서를 동시에 만들려는 두 호출 중 하나만 통과한다.
    await db.runTransaction(async (invTx) => {
      // 권한 회수가 먼저 커밋되면 거절 — 거래 안에서 다시 본다(POSTING-AUTH-43).
      await authorizeBusinessInTx(invTx, callerUid, businessId, {perm: "canManageTo"});
      // [R7-P4.4E.11C.0C.0b §3-A·§10] 초대도 **새 Application** 을 만든다.
      //   3단계의 대상 계정 검사는 TX 밖이라, 그 사이 탈퇴 freeze 가
      //   commit 되면 INVITED 행이 그대로 생겼다. 그 상태값은 삭제
      //   cleanup 의 대상 집합(PENDING·CONTRACT_PENDING·CONFIRMED)에도
      //   없어서 주인 없는 행으로 남는다.
      await srvAssertAccountNotFrozenInTx(invTx, targetUid, "근로자");
      // [ARCHIVE-CASCADE-PAGINATION] 초대는 사업장을 보지 않았다 — 운영 종료 뒤에도 자동 마감
      //   (ALL_SLOTS_EXPIRED 등)으로 닫힌 공고나 다시 열린 공고에 INVITED·카운터·알림이 생겼고,
      //   수락은 막혀 주인 없는 초대로 남았다. 종료 트랜잭션과 같은 사업장 문서를 읽는다.
      await srvAssertBizOpenInTx(invTx, businessId,
        "운영을 종료한 사업장에서는 초대를 보낼 수 없습니다.");
      // [INVITE-TERMINAL] 공고·슬롯을 **이 트랜잭션에서** 다시 읽는다 — 사전 검사와
      //   쓰기 사이에 수동 마감·정원 소진이 commit 될 수 있다(그러면 재시도에서 본다).
      if (slotId && toId) {
        const [txTo, txSlot] = await Promise.all([
          invTx.get(toRef),
          invTx.get(db.collection("tos").doc(toId).collection("slots").doc(slotId)),
        ]);
        const txBlock = !txTo.exists || !txSlot.exists ?
          "모집이 종료되어 초대를 보낼 수 없습니다." :
          srvInviteUnitBlock(txTo.data()!, txSlot.data()!, inviteResolvedWdId);
        if (txBlock) throw new HttpsError("failed-precondition", txBlock);
      }
      const existing = await invTx.get(newAppRef);
      if (existing.exists) {
        // 6번 검사가 INVITED/CONFIRMED/CONTRACT_PENDING/EXPIRED/초대거절을 이미
        // 막았으므로, 여기까지 온 기존 문서는 관리자 거절(PENDING→REJECTED)이나
        // 취소처럼 재초대가 허용된 상태뿐이다. 그 외는 경합으로 생긴 것이다.
        const exStatus = (existing.data()?.status as string | undefined) ?? "";
        const REINVITABLE = ["REJECTED", "CANCELED", "AUTO_CANCELED"];
        if (!REINVITABLE.includes(exStatus)) {
          throw new HttpsError(
            "already-exists", "이미 이 근무에 초대·지원 기록이 있는 근로자입니다.");
        }
        // 재초대 — 그 시점 조건으로 다시 약속한다(기존 snapshot을 이어쓰지 않는다).
      }
      // [R7-APPLICATION-LIFECYCLE.1E.1] 재초대도 **새 활성화**다. `set` 이
      //   문서를 통째로 덮으므로 세대를 여기서 이어 올린다 — 안 하면 필드가
      //   사라져 다음 사건 id 가 과거 것과 겹친다.
      invTx.set(newAppRef, {
        ...appData,
        activationGeneration: srvNextActivationGeneration(existing),
      });
      if (slotId && toId) {
        const inviteSlotRef = db.collection("tos").doc(toId).collection("slots").doc(slotId);
        const inviteSlotUpdate: Record<string, unknown> = {
          pendingCount: admin.firestore.FieldValue.increment(1),
        };
        // [Phase 8.1E.5] workTypeCounts.pendingCount 제거 — workDetailCounts canonical
        if (inviteResolvedWdId) {
          inviteSlotUpdate[`workDetailCounts.${inviteResolvedWdId}.pendingCount`] =
            admin.firestore.FieldValue.increment(1);
        }
        invTx.update(inviteSlotRef, inviteSlotUpdate);
        invTx.update(toRef,
          {totalPending: admin.firestore.FieldValue.increment(1)});
      }
      // [L56 r5] 근로자 초대 알림 — 초대 생성과 같은 거래의 작업(예전: 커밋 뒤 .catch 로 삼킴).
      //   [R2] 결정적 문서 id 그대로(to_invite_{app}_{invitedAt}) — 같은 초대에 알림 하나.
      {
        const bizName = (invBizData?.name as string | undefined) ?? "";
        const toTitle = (toData.title     as string | undefined) ?? "업무";
        {
          const invJobRef = db.collection(NOTIF_JOB_COL).doc();
          invTx.create(invJobRef, srvNotificationJobDoc("direct", {
            sourceKind: "toInvite",
            sourceId: newAppRef.id,
            recipientUid: targetUid,
            notificationId: `to_invite_${newAppRef.id}_${inviteTime.toMillis()}`,
            payload: {
            userId:    targetUid,
            type:      "toInvite",
            title:     "업무 초대가 도착했어요! 🎉",
            body:      `${bizName}에서 '${toTitle}' 근무에 초대했습니다. 24시간 내 수락해주세요.`,
            data:      {applicationId: newAppRef.id, businessId,
              action: "inviteDetail"},
            isRead:    false,
            createdAt: admin.firestore.FieldValue.serverTimestamp(),
            readAt:    null,
          },
          }));
        }
      }
    });

    // [L56 r5] 근로자 초대 알림은 위 거래의 작업이 만든다(결정적 id 그대로) — 커밋 뒤 알림 쓰기 0.

    // [R7-PRE1A.1] 초대도 이 사업장과의 첫 관계가 될 수 있다 — 지원과 같게 준다.
    await srvIssuePersonNoBestEffort(businessId, targetUid);

    return {success: true, applicationId: newAppRef.id};
  }
);

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  SRV_INVITE_READINESS_WORKER_MESSAGE,
  srvInviteAcceptConsentPlan,
};
