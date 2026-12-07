// application/apply_to.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-04 S2-분할 · application/apply.ts 에서 나눔).
import {HttpsError} from "firebase-functions/v2/https";
import {ENDED_APPLICATION_STATUSES} from "../common/statuses";
import * as admin from "firebase-admin";
import {allowsNewCommitment as lrAllowsNewCommitment} from "../legal_readiness";
import {
  buildCompensationSnapshot,
  srvBuildAttendancePolicySnapshot,
  srvFindRelationApplications,
  srvIssuePersonNoBestEffort,
  srvLoadMinimumWage,
  srvMissingApplicantPayoutRegistration,
  srvNextActivationGeneration,
  srvPayoutRegistrationMessage,
  srvResolveCanonicalWageType,
  srvResolveCommitmentConsentVersion,
  srvTaxIdentityGateMessage,
} from "./shared";
import {_shiftOverlapDayOffsets, srvLongTermCommitmentOnDay, srvLongTermConflictDay} from "../common/application";
import {addDaysToDayNum, shiftCommitmentDays, weekdayOfDayNum} from "../commitment_dates";
import {getSubAdminsWithPermission, requireAuth} from "../common/guard";
import {srvBizClosedForNewCommitment} from "../common/business";
import {onCall, srvAssertAccountNotFrozenInTx} from "../common/callable";
import {SRV_RESIGN_DERIVED_RESET} from "../common/contract";
import {SRV_TERMINATION_DERIVED_RESET} from "../termination_agg";
import {DOC_MANUAL_REJECTED, DOC_REUPLOAD_REQUIRED} from "../common/documents";
import {srvQueryAllDocs} from "../common/errors";
import {db} from "../common/firebase";
import {srvLegalReadiness} from "../common/legal";
import {NOTIF_JOB_COL, srvNotificationJobDoc} from "../common/notify";
import {srvValidateMinimumWagePromise} from "../common/payroll";
import {srvIsForeignIdentity} from "../common/tax_identity";
import {srvKstDateNum, srvKstDayStartMs, kstDayKey, kstWall, kstYmdStartMs, parseStrictHhmmInput,
  srvIsScheduledShiftEqual, SRV_SHIFT_TIME_INVALID} from "../common/kst";
import {getWorkDetailCount, srvMatchWorkDetail} from "../common/to_counters";
import {
  srvTaxIdentityOnboardingBlock,
  srvReadTimestampOrThrow,
  assertBusinessCanAcceptApplications,
  srvHasCanonicalAttendancePolicy,
  srvAttendancePolicyFingerprint,
} from "./apply";

// ─────────────────────────────────────────────────────────
// callableApplyToTO — 공고 지원 (신규/재지원 통합, 서버 원자화)
//
// 이전 이유:
//   1. TOCTOU: 클라이언트에서 runTransaction(검증)과 batch(쓰기)가 분리되어 레이스 가능
//   2. 서류/블랙리스트/제재 검증이 클라이언트에서만 이루어져 위조 가능
//   3. 시간 충돌 체크가 클라이언트에서만 이루어져 동시 지원 시 무력화 가능
//
// 트랜잭션 내에서 최종 재검증 + 지원서 set/update + pendingCount 증감을 원자화.
// 알림 전송은 클라이언트에서 applicationId를 받아 별도 처리.
//
// 반환값: { success: true, applicationId: string, isReactivation: boolean }
// ─────────────────────────────────────────────────────────
export const callableApplyToTO = onCall(
  {region: "asia-northeast3", enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const uid = requireAuth(request);

    const data = request.data as {
      toId?: string;
      slotId?: string | null;
      businessId?: string;
      businessName?: string;
      toTitle?: string;
      workDateMs?: number;
      selectedWorkType?: string;
      workDetailId?: string | null;
      startTime?: string;
      endTime?: string;
      wage?: number;
      wageType?: string;
      workTypeIcon?: string | null;
      workTypeColor?: string | null;
      workTypeBackgroundColor?: string | null;
      workEndDateMs?: number | null;
      workDays?: string[] | null;
      desiredStartDateMs?: number | null;
      idCardConsentGiven?: boolean; // [ID-CONSENT] 신분증 열람 사전동의
      // [DS-08B.5] 클라이언트가 실제로 표시한 서류 접근 고지 문구의 버전.
      // 서버 최신 버전을 무조건 쓰지 않는다 — 아래 resolveDocumentAccessConsentVersion 참조.
      documentAccessConsentVersion?: string;
      documentAccessConsentGiven?: boolean;
      // [R7-PAYROLL-POLICY.4C] 근로자가 **본** 근태·급여 기준의 식별 토큰.
      //   stale 탐지 입력일 뿐이고 저장되는 값의 출처가 아니다.
      //   `srvAttendancePolicyFingerprint` 와 같은 형식이어야 한다.
      expectedAttendancePolicy?: string;
    };

    // ── 1. 입력값 검증 ──
    const toId = data.toId;
    const expectedAttendancePolicy = data.expectedAttendancePolicy;
    const slotId = data.slotId ?? null;
    const businessId = data.businessId;
    const businessName = data.businessName ?? "";
    const toTitle = data.toTitle ?? "";
    const workDateMs = data.workDateMs;
    const selectedWorkType = data.selectedWorkType;
    const workDetailId = data.workDetailId ?? null;
    const startTime = data.startTime ?? "";
    const endTime = data.endTime ?? "";
    const wage = data.wage;
    // [R5-R0.1 §4] 클라이언트의 wageType 은 받지 않는다 — 아래에서 공고를
    //   읽어 정한다. payload 에 남아 있어도 약속의 출처가 되지 않는다.
    const workTypeIcon = data.workTypeIcon ?? null;
    const workTypeColor = data.workTypeColor ?? null;
    const workTypeBackgroundColor = data.workTypeBackgroundColor ?? null;
    const workEndDateMs = data.workEndDateMs ?? null;
    const workDays = Array.isArray(data.workDays) ? data.workDays : null;
    const desiredStartDateMs = data.desiredStartDateMs ?? null;
    const idCardConsentGiven = data.idCardConsentGiven === true; // [ID-CONSENT]
    // [DS-08B.5] 기록할 동의 버전 = 사용자가 실제로 본 문구의 버전.
    // [DOC-S1A.3] 이 경로는 좌석·동의 자격을 만든다 — 버전을 추론하지 않는다.
    // [CONSENT-R4] 동의 값도 payload 그대로 본다 — 고정 true 로 넘기지 않는다.
    //   false·결손이면 resolver 가 어떤 읽기·쓰기보다 먼저 거절한다(CONSENT_NOT_GIVEN).
    //   판본은 일반 v4 만(은퇴·초대 판본·없음은 각각의 code 로 거절).
    const resolvedConsentVersion = srvResolveCommitmentConsentVersion(
      data.documentAccessConsentVersion,
      data.documentAccessConsentGiven === true
    );

    if (!toId || typeof toId !== "string" || toId.trim() === "") {
      throw new HttpsError("invalid-argument", "toId가 필요합니다.");
    }
    if (!businessId || typeof businessId !== "string") {
      throw new HttpsError("invalid-argument", "businessId가 필요합니다.");
    }
    if (!workDateMs || typeof workDateMs !== "number") {
      throw new HttpsError("invalid-argument", "workDateMs가 필요합니다.");
    }
    if (!selectedWorkType || typeof selectedWorkType !== "string") {
      throw new HttpsError("invalid-argument", "selectedWorkType이 필요합니다.");
    }
    if (!startTime || !endTime) {
      throw new HttpsError("invalid-argument", "startTime/endTime이 필요합니다.");
    }
    // [M-2 수정 2026-07-15] startTime/endTime HH:MM 포맷 검증 — 임의 시간 제출 시 충돌 체크 오작동 방지
    // [J08] 새 입력 엄격 HH:MM — 형식(두 자리)만 보던 것을 범위까지(시작 00:00–23:59 · 종료는 '24:00' 도 · 예전 형식 허용과 같다).
    if (parseStrictHhmmInput(startTime) === null || parseStrictHhmmInput(endTime, true) === null) {
      throw new HttpsError("invalid-argument", "startTime/endTime은 HH:MM 형식이어야 합니다.");
    }
    // [B5 · 12-07 invalid] 시작 == 종료 약속은 새로 만들지 않는다(출근이 같은 사유로 거절하는 약속 · 공용 판정).
    if (srvIsScheduledShiftEqual(startTime, endTime)) {
      throw new HttpsError("failed-precondition",
        "이 업무의 시작·종료 시간이 같아 지원할 수 없습니다. 사업장에 근무 시간 확인을 요청해 주세요.",
        {code: SRV_SHIFT_TIME_INVALID});
    }
    // [M-2 수정 2026-07-15] workDays 배열 요소 한글 요일 검증 (L-3 병합)
    const VALID_KO_WEEKDAYS = new Set(["일", "월", "화", "수", "목", "금", "토"]);
    // [AUD-1 A7] 슬롯(단기) 지원은 근무 요일을 받지 않는다 — 예전: 단기 지원에 workDays 7개를 실으면 type long_term 으로 저장돼
    //   슬롯 없는 날에도 출근 판정이 열렸다. 장기/단기는 slotId(=서버 슬롯 공고 구조)로만 정한다.
    const validatedWorkDays = slotId ? null :
      (workDays ? workDays.filter((d: unknown) => typeof d === "string" && VALID_KO_WEEKDAYS.has(d)) : null);
    if (wage === undefined || typeof wage !== "number") {
      throw new HttpsError("invalid-argument", "wage가 필요합니다.");
    }

    // [WD-CANON] 지원 경로도 같은 자를 쓴다 — 서버에서 KST 자정으로 정규화.
    //   현재 클라이언트는 올바른 값을 보내지만, 다른 호출자나 구버전 앱이
    //   UTC 자정을 보내면 그대로 저장돼 취소·노쇼 판정이 9시간 밀린다.
    //   `srvKstDayStartMs` 는 idempotent 라 정상 입력은 그대로 통과한다.
    const workDate = admin.firestore.Timestamp.fromMillis(
      srvKstDayStartMs(workDateMs));
    const workEndDate = workEndDateMs ?
      admin.firestore.Timestamp.fromMillis(srvKstDayStartMs(workEndDateMs)) :
      null;
    const desiredStartDate = desiredStartDateMs ?
      admin.firestore.Timestamp.fromMillis(
        srvKstDayStartMs(desiredStartDateMs)) :
      null;
    // isContract: slotId 없거나 workDays 있으면 장기계약 (validatedWorkDays 사용 — L-3/M-2)
    const isContract = !slotId || (validatedWorkDays !== null && validatedWorkDays.length > 0);

    // [ID-CONSENT] 신분증 열람 사전동의 필수 — 미동의 시 지원 차단
    // businessId는 TO 소속 서버검증으로 보호 (아래 ── 3. TO 체크 ── 단계에서 검증됨)
    if (!idCardConsentGiven) {
      throw new HttpsError(
        "invalid-argument",
        "소득신고 목적 신분증 열람에 동의해야 지원할 수 있습니다."
      );
    }

    // ── 2. 사용자 서류/블랙리스트/PASS/신분증/제재 체크 ──
    // [L57 · 판정291 B7] 사업장 문서는 **한 번만** 읽는다(아래 관리자 충돌 검사와 접수 가능 검사가 공유).
    //   지원자 판정(서류·약관·세무 등)을 통과하기 **전에는** 공고·사업장을 미리 읽지 않는다(선행 인가 전 읽기 증가 0).
    //   async 함수로 감싸 잘못된 id 의 동기 예외도 그 문서를 기다리는 자리에서 드러난다.
    let applyBizP: Promise<FirebaseFirestore.DocumentSnapshot> | null = null;
    const getApplyBiz = () => (applyBizP ??= (async () => db.collection("businesses").doc(businessId).get())());
    const userSnap = await db.collection("users").doc(uid).get();
    if (!userSnap.exists) throw new HttpsError("not-found", "사용자 정보를 찾을 수 없습니다.");
    const userData = userSnap.data()!;

    // [ID-SECURITY + ID-CONSENT] idCardImagePath(신규 flow) 또는 idCardImageUrl(레거시) 중 하나 필수
    if (!userData["idCardImagePath"] && !userData["idCardImageUrl"]) {
      throw new HttpsError("failed-precondition", "신분증 등록이 필요합니다.");
    }
    // [PII-DOC-R1.5.4] 지원자 기본자료 등록 — APPLICANT ONBOARDING READINESS.
    //
    //   R1.5.2에서 "지원 = 관심"이라는 이유로 이 요구를 뺐지만, 그것은
    //   제품정책을 잘못 읽은 것이었다. ALfit은 가입을 가볍게 두는 대신
    //   지원 전에 기본자료를 갖추게 하고, 그래서 관리자가 채용을 정한 뒤
    //   서류를 다시 요청하지 않는다.
    //
    //   묻는 것은 등록 여부뿐이다 — 관리자 검수도, OCR MATCHED도 아니다.
    const applyOnbMissing = srvMissingApplicantPayoutRegistration(userData);
    if (applyOnbMissing) {
      throw new HttpsError(
        "failed-precondition", srvPayoutRegistrationMessage(applyOnbMissing));
    }
    // [R7-LEGAL.1B.1] 새 법적 약속 직전의 경계.
    //
    //   지원은 "관심" 이지만 확정되면 계약으로 이어진다. 그 사슬의 입구에서
    //   **새로 발행된 필수 약관**에 아직 동의하지 않았다면 먼저 받는다.
    //
    //   막는 것은 `RECONSENT_REQUIRED` 하나다. 발행본이 실재하므로 무엇에
    //   동의해야 하는지 정확히 보여 줄 수 있다. 증명할 수 없는 옛 기록
    //   (`LEGACY_CONSENT_UNKNOWN`)은 막지 않는다 — 사용자가 만든 상태가
    //   아니고, 발행이 새 경로를 아직 거치지 않았다면 모든 사용자가 그
    //   상태라 앱이 멈춘다. 그쪽은 할 일로 남겨 다음에 받는다.
    //
    //   조회가 실패하면 **통과시킨다.** 모르는 것을 미동의로 바꾸면, 서버
    //   장애가 곧 전원 지원 차단이 된다(ERROR ≠ RECONSENT_REQUIRED).
    try {
      // [L57] users 는 방금 읽은 snapshot 을 쓴다(요청 단위 재사용 · 예전엔 같은 문서를 한 번 더 읽었다).
      const applyLegal = await srvLegalReadiness(uid, async () => userSnap);
      if (!lrAllowsNewCommitment(applyLegal.status)) {
        throw new HttpsError(
          "failed-precondition",
          "LEGAL_RECONSENT_REQUIRED 변경된 약관에 동의한 뒤 지원할 수 있어요.",
          {code: "LEGAL_RECONSENT_REQUIRED"}); // [12-06] 앱은 details.code 로 판정(문구 앞 꼬리표는 옛 앱 호환)
      }
    } catch (e) {
      if (e instanceof HttpsError) throw e;
      console.warn(`[legal] 지원 전 약관 상태 조회 실패 — 통과시킨다: ${e}`);
    }

    // [PII-B4-R1.4 §34·§39] 세무 identity 축. 수집이 꺼져 있으면 null이라
    //   기존 동작 그대로다 — 켜지는 순간부터 지원 전제로 살아난다.
    const applyTaxBlock = await srvTaxIdentityOnboardingBlock(uid, userData);
    if (applyTaxBlock) {
      throw new HttpsError(
        "failed-precondition", srvTaxIdentityGateMessage(applyTaxBlock));
    }
    if (userData["isBlacklisted"] === true) {
      const reason = (userData["blacklistReason"] as string | undefined) ?? "이용 정책 위반";
      throw new HttpsError("permission-denied", `이용 제한된 계정입니다.\n사유: ${reason}`);
    }
    // [V3 REGISTRATION-GATE] 기술적 가입 미완료 차단. SUPER_ADMIN 승인 게이트 아님.
    // registration_pending / pending / 기타 미완료 상태 모두 차단. active만 허용.
    if (userData["accountStatus"] !== "active") {
      throw new HttpsError(
        "failed-precondition",
        "회원가입 절차를 완료해주세요."
      );
    }
    // [PII-DOC-R1.1] 외국인 여부 판별 — 초대 수락·재배치 수락과 같은 helper.
    const isForeignApplicant = srvIsForeignIdentity(userData);
    // 내국인: passVerifiedAt 없으면 지원 불가 (Restricted State)
    if (!isForeignApplicant && !userData["passVerifiedAt"]) {
      throw new HttpsError(
        "failed-precondition",
        "본인인증 기록이 없는 계정이라 지원할 수 없습니다."
      );
    }
    // [ALFIT-AUTH-KAKAO-ONBOARDING.1 · 판정278 §3] 서류 분류 전(unknown) 방어선 — 정상 흐름에서는
    //   신분증 등록이 분류를 정하므로 도달 0. 새 국적 업무 gate 가 아니라 미분류를 내국인으로 접지 않는 장치.
    if (userData["nationalityStatus"] === "unknown") {
      throw new HttpsError("failed-precondition",
        "NATIONALITY_UNCONFIRMED 신분증 또는 외국인등록증을 먼저 등록해 주세요.",
        {reason: "NATIONALITY_UNCONFIRMED"});
    }
    // [PRODUCT-POLICY] 단기(슬롯 있는) 공고는 신분증 업로드 완료(isIdVerified=true)가 필수.
    // isIdVerified = SUPER_ADMIN 심사 결과가 아닌, USER 본인의 신분증 업로드 완료 상태.
    // 장기(슬롯 없는) 공고에는 이 gate가 적용되지 않는다.
    //
    // [DOCUMENT-VERIFICATION-INTEGRITY-R0] 문구가 사실과 달랐다.
    //   '신분증 인증 후'라고 말했지만 이 값이 뜻한 것은 업로드였고, 실제로
    //   막힌 이유(반려·재등록 요구)도 같은 문장으로 나왔다. 무엇을 해야
    //   하는지 말하지 않는 차단 문구는 사용자를 같은 자리에 세워 둔다.
    if (slotId && userData["isIdVerified"] !== true) {
      const idState = userData["idCardDocumentState"] as string | undefined;
      throw new HttpsError(
        "failed-precondition",
        idState === DOC_MANUAL_REJECTED ?
          "신분증 확인이 반려되었습니다. 서류 관리에서 다시 등록해주세요." :
          (idState === DOC_REUPLOAD_REQUIRED ?
            "신분증을 다시 등록해야 지원할 수 있습니다." :
            "신분증을 등록해야 지원할 수 있습니다.")
      );
    }
    const restrictedUntilTs = userData["restrictedUntil"] as admin.firestore.Timestamp | undefined;
    if (restrictedUntilTs && restrictedUntilTs.toDate() > new Date()) {
      const remainDays = Math.ceil(
        (restrictedUntilTs.toDate().getTime() - Date.now()) / (1000 * 60 * 60 * 24)
      );
      // [.58] 문구만 제한 출처별로 — 판정·기간 계산은 그대로. 출처를 모르면 노쇼라고 단정하지 않는다.
      const restrictionSource = userData["restrictionSource"];
      const isPermanentRestriction = restrictionSource === "permanent" ||
        restrictedUntilTs.toDate().getTime() >= kstYmdStartMs(9999, 1, 1);
      throw new HttpsError("permission-denied", isPermanentRestriction ?
        "지원이 영구 제한된 계정입니다. 고객센터에 문의해 주세요." :
        (restrictionSource === "auto" ?
          `무단 결근 페널티로 ${remainDays}일 동안 지원이 제한됩니다.` :
          (restrictionSource === "manual" ?
            `관리자 조치로 ${remainDays}일 동안 지원이 제한됩니다.` :
            `${remainDays}일 동안 지원이 제한됩니다.`)));
    }

    // [CONFLICT-OF-INTEREST] 서브어드민이 자신이 관리하는 사업장 공고에 지원 차단
    // 서브어드민은 지원 확정 권한도 보유 → 자기 지원서를 직접 확정하는 이해충돌 방지
    const callerSubAdminBizIds =
      (userData["subAdminBusinessIds"] as string[] | undefined) ?? [];
    if (callerSubAdminBizIds.includes(businessId)) {
      throw new HttpsError(
        "permission-denied",
        "관리자로 등록된 사업장의 공고에는 지원할 수 없습니다."
      );
    }
    // [D8-06] BUSINESS_ADMIN이 자신이 adminIds/ownerId로 등록된 사업장 공고에 지원 차단
    // srv-common-ok: 지원자 본인의 역할로 이해충돌 검사 여부를 정함(호출자 인가 아님)
    if (userData["role"] === "BUSINESS_ADMIN") {
      const bizForConflictSnap = await getApplyBiz(); // [L57] 사업장 문서 1회 읽기 공유
      // [CF-SEC-01] 삭제된 사업장 TO 잔존 시 이해충돌 차단 우회 방지 — 명시적 not-found 반환
      if (!bizForConflictSnap.exists) {
        throw new HttpsError("not-found", "사업장 정보를 찾을 수 없습니다.");
      }
      const bizAdminIds = (bizForConflictSnap.data()?.adminIds as string[] | undefined) ?? [];
      const bizOwnerId = bizForConflictSnap.data()?.ownerId as string | undefined;
      if (bizAdminIds.includes(uid) || bizOwnerId === uid) {
        throw new HttpsError(
          "permission-denied",
          "관리자로 등록된 사업장의 공고에는 지원할 수 없습니다."
        );
      }
    }

    // ── 3. TO 상태 체크 ──
    // [L57] 지원자 판정을 다 통과한 뒤 공고·사업장 문서를 **함께** 출발한다(판정은 예전 순서: 공고 → 사업장).
    //   공고 판정에서 끝나면 사업장 읽기 1건이 더 일어난 채로 끝난다(쓰지 않음 · 처리되지 않은 거부 0).
    getApplyBiz().catch(() => undefined);
    const toSnap = await db.collection("tos").doc(toId).get();
    if (!toSnap.exists) throw new HttpsError("not-found", "공고를 찾을 수 없습니다.");
    const toData = toSnap.data()!;

    if ((toData["businessId"] as string | undefined) !== businessId) {
      throw new HttpsError("invalid-argument", "businessId 불일치.");
    }
    // [SYSTEM-INTEGRATION-POSTING-1] 삭제된 공고를 명시적으로 막는다.
    //   삭제는 isPublished=false로도 걸리지만 status는 그대로 남는다.
    //   딥링크로 들어온 사람에게 "아직 공개되지 않은 공고"라고 말하면 기다리게
    //   된다 — 없어진 공고라고 말해야 한다.
    if (toData["isDeleted"] === true) {
      throw new HttpsError("not-found", "삭제된 공고입니다.");
    }
    if (toData["status"] === "DRAFT") {
      throw new HttpsError("permission-denied", "비공개 공고에는 지원할 수 없습니다.");
    }
    if (toData["status"] === "EXPIRED") {
      throw new HttpsError("permission-denied", "만료된 공고입니다.");
    }
    // [B1-FIX] isPublished=false 미게시 공고(SCHEDULED 포함) 차단 — 구 rules의 isPublished 조건 CF 재확립
    if (!toData["isPublished"]) {
      throw new HttpsError("permission-denied", "아직 공개되지 않은 공고입니다.");
    }

    // [P4.4C.2] 이 사업장이 지금 **새 지원을 받아도 되는 상태**인가.
    //
    //   공고를 만들 때만 readiness 를 봤다. 만든 뒤 계약서 템플릿이나
    //   사업주 날인이 지워지면 공고는 그대로 모집을 계속했고, 지원자는
    //   확정(=약속)까지 받은 다음 계약 단계에서 막혔다 — 확정 이후에
    //   계약 준비를 다시 요구하지 않는다는 정책이 금지한 상태다.
    //
    //   TO 상태 검사를 모두 통과한 뒤에 본다 — 어차피 거부될 지원에
    //   조회를 쓰지 않기 위해서다.
    const applyBizSnap = await getApplyBiz(); // [L57] 사업장 문서 1회 읽기 공유
    if (!applyBizSnap.exists) {
      throw new HttpsError("not-found", "사업장 정보를 찾을 수 없습니다.");
    }
    await assertBusinessCanAcceptApplications(
      businessId, applyBizSnap.data()
    );
    // [SYSTEM-INTEGRATION-R2.2] FULL은 **모집 단위**의 상태다.
    //
    //   FLEX 공고는 날짜마다 슬롯이 따로 있고 자리도 날짜마다 따로 센다.
    //   그런데 syncTOStats는 공고 전체 합계(totalConfirmed >= totalRequired)로
    //   TO.status를 FULL로 올린다. 그 값을 지원 관문으로 쓰면
    //
    //     9/21 필요3 확정3   → 마감
    //     9/22 필요3 확정1   → 아직 2명 필요
    //
    //   인 공고에서 **9/22 지원까지 `마감된 공고입니다`로 막힌다.**
    //   공고 목록에는 계속 보이는데(callableGetPublishedTOs는 FULL도 노출)
    //   들어가서 지원하면 거부되는, 사용자가 이유를 알 수 없는 상태였다.
    //
    //   슬롯 지원은 아래 4절이 슬롯 마감·해당 wdId 정원을 직접 본다 —
    //   그쪽이 정확한 단위다. 그래서 슬롯 지원에서는 공고 전체 FULL을
    //   관문으로 쓰지 않는다. 슬롯이 없는 CONTRACT 공고는 공고 자체가
    //   모집 단위이므로 기존대로 막는다.
    //
    //   isManualClosed / CLOSED / SCHEDULED는 날짜와 무관하게 공고 전체를
    //   닫는 사건이므로 그대로 둔다.
    const applyIsSlotBased = typeof slotId === "string" && slotId.length > 0;
    if (
      toData["isManualClosed"] === true ||
      toData["status"] === "CLOSED" ||
      (toData["status"] === "FULL" && !applyIsSlotBased) ||
      toData["status"] === "SCHEDULED"  // [APPLY-A-01] 미게시 예약 공고 지원 차단
    ) {
      throw new HttpsError("permission-denied", "마감된 공고입니다.");
    }
    // [12-06 같은 유형 점검] 게시 만료 = postingExpiryDate(스케줄러·할당량 판정과 같은 필드). 예전에는 아무도 쓰지 않는
    //   publishEndDate 를 봐서, 만료 뒤 스케줄러가 닫기 전(최대 1시간) 지원이 들어왔다.
    const publishEndDateTs = toData["postingExpiryDate"] as admin.firestore.Timestamp | undefined;
    if (publishEndDateTs && typeof publishEndDateTs.toDate === "function" && publishEndDateTs.toDate() < new Date()) {
      throw new HttpsError("permission-denied", "게시 기간이 만료된 공고입니다.");
    }
    const toDeadlineTs =
      srvReadTimestampOrThrow(toData["applicationDeadline"], "지원 마감 시간");
    if (toDeadlineTs && toDeadlineTs.toDate() < new Date()) {
      throw new HttpsError("permission-denied", "지원 마감된 공고입니다.");
    }

    // ── 4. 슬롯 또는 TO 단위 정원 사전 체크 + 서버 임금 추출 ──
    // [V7-FIX] wage/wageType을 클라이언트 값 대신 서버 TO/슬롯 문서에서 추출 (임금 위조 차단)
    // [POSTING-V2-03I.3] 조건 스냅샷의 출처가 되는 workDetail.
    //   슬롯·계약 어느 경로든 서버가 매칭한 그 정의를 쓴다.
    let promisedWD: Record<string, unknown> | undefined;
    let serverWage: number | undefined;
    let serverWageType: string | undefined;
    let resolvedWdId: string | undefined; // [Phase 8.1E.2] 매칭된 workDetail의 immutable wdId
    if (slotId) {
      const slotSnap = await db
        .collection("tos").doc(toId).collection("slots").doc(slotId).get();
      if (!slotSnap.exists) throw new HttpsError("not-found", "해당 날짜 정보를 찾을 수 없습니다.");
      const sd = slotSnap.data()!;
      if (sd["isManualClosed"] === true || sd["status"] === "closed") {
        throw new HttpsError("permission-denied", "해당 날짜는 마감되었습니다.");
      }
      // SLOT-003: workDate가 지난 슬롯은 applicationDeadline 유무 관계없이 차단
      // [TZ-FIX] SlotModel은 'date' 필드 사용 (slot_model.dart toMap() 참고) — 'workDate' 오탈자 수정
      //
      // [SYSTEM-INTEGRATION-CROSS-SLICE-1A] 비교 단위는 **날짜**다.
      //
      //   슬롯의 date는 그 날 KST 자정이다. 시각으로 비교하면 오늘 00:00을
      //   지나는 순간부터 오늘 슬롯이 전부 "지난 날짜"가 되어, 09:00 근무의
      //   07:00 마감(= 시작 2시간 전)이 한 번도 열리지 않는다. 당일 지원
      //   창이 서버에서 통째로 사라진 것이다.
      //   클라이언트의 canonical 판정(WorkDetailData.isEffectivelyClosed)은
      //   `toKstDate(slotDate).isBefore(toKstDate(today))` — 오늘은 포함하지
      //   않는다. 같은 action의 판정이 화면과 서버에서 갈려 있었다.
      //   오늘 슬롯의 마감은 바로 아래 applicationDeadline 검사가 판단한다.
      const slotWorkDateTs = sd["date"] as admin.firestore.Timestamp | undefined;
      // [WD-SLOT-PARITY] 슬롯에 날짜가 없으면 근무일을 확인할 길이 없다 —
      //   조용히 넘기면 아래 날짜 일치 검사도 함께 건너뛴다.
      if (!slotWorkDateTs) {
        throw new HttpsError(
          "failed-precondition", "근무 일정의 날짜 정보를 확인할 수 없습니다.");
      }
      {
        // [R8] 하루 경계 계산은 `srvKstDayStartMs` 하나다.
        //   여기에 같은 식이 따로 있었다. 둘이면 한쪽만 고쳐지는 날이 온다 —
        //   실제로 후보 조회 쪽에서 그 계산이 런타임 TZ 로 새는 결함이 있었다.
        if (srvKstDayStartMs(slotWorkDateTs.toMillis()) <
            srvKstDayStartMs(Date.now())) {
          throw new HttpsError(
            "permission-denied", "이미 지난 날짜의 슬롯에는 지원할 수 없습니다.");
        }
        // [WD-SLOT-PARITY] 날짜를 KST 자정으로 정규화해도 **잘못 고른 날**은
        //   걸러지지 않는다. slot 이 있으면 그 날짜가 authoritative 다 —
        //   입력이 다른 날을 가리키면 형식만 정상인 엉뚱한 지원서가 된다.
        //   기존 DEV 36건은 전부 일치하므로 정상 흐름을 막지 않는다.
        if (srvKstDayStartMs(slotWorkDateTs.toMillis()) !==
            workDate.toMillis()) {
          throw new HttpsError(
            "failed-precondition",
            "선택한 근무일이 공고 일정과 일치하지 않습니다. 새로고침 후 다시 시도해 주세요.");
        }
      }
      const rawWD = (sd["workDetails"] as unknown[]) ?? [];
      // [4H.0C-REF-01] workDetailId 매칭 정책
      // composite(workType_startTime_endTime): exact match 필수 — 실패 시 REJECT (silent fallback 금지)
      // legacy(workType 단독) or 미전달: selectedWorkType fallback 허용
      const wd: Record<string, unknown> =
        srvMatchWorkDetail(rawWD, workDetailId ?? undefined, selectedWorkType ?? undefined);
      promisedWD = wd;
      serverWage = wd["wage"] as number | undefined;
      serverWageType = wd["wageType"] as string | undefined;
      resolvedWdId = wd["wdId"] as string | undefined; // [Phase 8.1E.2]
      // [R6.5] 손상된 값을 "마감 없음" 으로 넘기지 않는다.
      const wdDeadlineTs =
        srvReadTimestampOrThrow(wd["applicationDeadline"], "업무 마감 시간");
      if (wdDeadlineTs && wdDeadlineTs.toDate() < new Date()) {
        throw new HttpsError("permission-denied", "해당 업무의 지원 마감 시간이 지났습니다.");
      }
      const req = (wd["requiredCount"] as number | undefined) ?? 0;
      // [Phase 8.1E.5] getWorkDetailCount() 사용 — workTypeCounts 제거
      const {confirmedCount: cnt} = getWorkDetailCount(sd, wd);
      if (req > 0 && cnt >= req) {
        throw new HttpsError("permission-denied", "해당 업무의 모집 인원이 마감되었습니다.");
      }
    } else {
      const confirmedCount = (toData["totalConfirmed"] as number | undefined) ?? 0;
      const totalRequired = (toData["totalRequired"] as number | undefined) ?? 0;
      if (totalRequired > 0 && confirmedCount >= totalRequired) {
        throw new HttpsError("permission-denied", "모집 인원이 마감되었습니다.");
      }
      const rawWDList = (toData["workDetails"] as unknown[]) ?? [];
      const workTypeConfirmed =
        ((toData["workTypeConfirmedCounts"] as Record<string, number> | undefined)
          ?.[selectedWorkType]) ?? 0;
      // [4H.0C-REF-02] non-slot 경로도 composite workDetailId exact match 우선
      // composite: workDetailId가 "_"를 포함 → exact match 필수, 실패 시 REJECT
      // legacy or 미전달: selectedWorkType first-match fallback 허용
      const matchedRaw = srvMatchWorkDetail(rawWDList, workDetailId ?? undefined, selectedWorkType ?? undefined);
      const matchedWD: Record<string, unknown> | undefined =
        Object.keys(matchedRaw).length > 0 ? matchedRaw : undefined;
      if (matchedWD) {
        promisedWD = matchedWD;
        serverWage = matchedWD["wage"] as number | undefined;
        serverWageType = matchedWD["wageType"] as string | undefined;
        resolvedWdId = matchedWD["wdId"] as string | undefined; // [Phase 8.1E.2]
        const wtr = (matchedWD["requiredCount"] as number | undefined) ?? 0;
        if (wtr > 0 && workTypeConfirmed >= wtr) {
          throw new HttpsError("permission-denied", "해당 업무의 모집 인원이 마감되었습니다.");
        }
      }
    }
    // [SERVER-WAGE-FIX] 서버 임금 미발견 시 예외 — 클라이언트 wage 폴백 차단 (임금 위조 가능)
    if (serverWage === undefined || serverWage === null) {
      throw new HttpsError("failed-precondition", "해당 업무 유형의 임금 정보를 서버에서 찾을 수 없습니다.");
    }
    const effectiveWage = serverWage;
    // [POSTING-V2-03I.3] 금액과 함께 산정 조건도 지금 고정한다.
    const compensationSnapshot = buildCompensationSnapshot(promisedWD);
    // [R7-PAYROLL-POLICY.4] 근태 반올림 기준도 **임금 산정 조건**이다.
    //
    //   조출·지각·연장·조퇴 단위는 인정 근로시간을 바꾸고 그대로 금액이 된다.
    //   휴게·야간·통상시급을 지원 시점에 고정하면서 이 숫자만 확정 시점에
    //   읽으면, 지원자가 보고 지원한 조건과 실제 약속이 달라진다.
    //   그래서 같은 자리에서 같은 원칙으로 고정한다 — 사업장이 그 뒤에 기준을
    //   바꿔도 이 지원서의 계산 기준은 지원한 그날의 것이다.
    //
    // [R7-PAYROLL-POLICY.4C] snapshot 은 **트랜잭션 안에서** 다시 읽어 만든다.
    //   여기(트랜잭션 밖) 읽기로 만들면 비교를 통과한 뒤 commit 사이에 기준이
    //   바뀌어도 그대로 저장된다. 아래 트랜잭션의 `applyTxPolicy` 를 쓴다.
    // [R5-R0.1 §3] 금액과 같은 출처, 같은 엄격함.
    //   이전에는 서버 값이 없으면 클라이언트 값을, 그것도 없으면 "hourly"를
    //   적었다. 클라이언트는 무엇을 고를지 정하는 쪽이지 무엇이 약속인지
    //   정하는 쪽이 아니다.
    const effectiveWageType = srvResolveCanonicalWageType(promisedWD);
    void serverWageType;

    // [CROSS-DOMAIN-R5.3C.2] 법정 최저임금은 **약속을 만드는 자리**에서 본다.
    //   R5.3C.1에서는 개별 급여 제안에만 있었다. 그런데 근로자에게 가는 약속은
    //   직접 지원·초대에서도 똑같이 만들어지고, 최저임금은 해마다 바뀐다 —
    //   작년에 올린 공고가 올해 근무일에는 미달일 수 있다. 그래서 공고 작성
    //   시점이 아니라 **근무일 기준**으로 본다. 판정식은 급여 확정과 같다.
    {
      const applyKstYear = kstWall(workDate).year;
      const applyMinWage = await srvLoadMinimumWage(applyKstYear);
      const applyViolation = srvValidateMinimumWagePromise({
        wageType: effectiveWageType,
        wage: effectiveWage,
        minimumWage: applyMinWage,
        startTime, endTime,
        breakMinutes:
          (compensationSnapshot.breakMinutes as number | undefined) ?? 0,
      });
      if (applyViolation) {
        throw new HttpsError("failed-precondition", applyViolation);
      }
    }

    // ── 5. 복합 docId 계산 + 기존 지원서 중복/재활성화 판단 ──
    const discriminator = (workDetailId && workDetailId.length > 0) ? workDetailId : selectedWorkType;
    const complexId = slotId
      ? `${toId}_${slotId}_${discriminator}_${uid}`
      : `${toId}_${discriminator}_${uid}`;

    // [CROSS-DOMAIN-R5.3C.2] 문서 id가 아니라 **관계**로 먼저 찾는다.
    //   초대·제안이 만든 문서는 wdId를 discriminator로 쓰므로 이 complexId와
    //   다르다. id로만 보면 같은 사람이 같은 업무에 두 줄로 남는다(DEV 실측).
    //   이미 있는 문서를 찾으면 새로 만들지 않고 **그 문서에 수렴한다** —
    //   기존 알림·계약·근태가 참조하는 id를 깨지 않기 위해서다.
    const applyRelated = await srvFindRelationApplications(
      uid, toId, slotId ?? undefined, resolvedWdId ?? undefined, complexId);
    const applyRelation = applyRelated.length > 0 ? applyRelated[0] : null;
    // wdId가 없던 시절의 문서는 관계 조회로 잡히지 않는다 — id로 한 번 더 본다.
    const applyLegacySnap = applyRelation ? null :
      await db.collection("applications").doc(complexId).get();

    // [CROSS-DOMAIN-R5.3C.2A] **관계가 아직 없을 때**가 진짜 경합 지점이다.
    //
    //   관계 조회는 트랜잭션 밖이라 uniqueness lock이 아니다. 빈 관계에서
    //   지원과 초대가 동시에 들어오면 둘 다 "없음"을 보고 각자 문서를 만든다.
    //   그동안 지원은 composite id, 초대·제안은 wdId id를 써서 **서로 다른
    //   ref**였다 — 트랜잭션이 경합할 대상 자체가 없었다.
    //
    //   그래서 신규 short-term 관계는 세 writer가 **같은 canonical ref**를
    //   쓴다. 그러면 각 트랜잭션이 그 ref를 읽고 쓰므로 Firestore가 직렬화하고
    //   진 쪽은 재시도에서 이긴 문서를 보게 된다.
    //
    //   기존 문서의 id는 바꾸지 않는다 — 알림·계약·근태가 참조한다.
    //   (application docId를 파싱하는 소비자는 없다 — 전수 확인)
    const canonicalNewId = (slotId && resolvedWdId) ?
      `${toId}_${slotId}_${resolvedWdId}_${uid}` : complexId;
    const applyDocId = applyRelation ? applyRelation.id :
      ((applyLegacySnap && applyLegacySnap.exists) ? complexId : canonicalNewId);

    const existingSnap = applyRelation ?? applyLegacySnap!;
    let isReactivation = false;

    if (existingSnap.exists) {
      const exData = existingSnap.data()!;
      const exStatus = (exData["status"] as string | undefined) ?? "";
      const isResignDone =
        exData["resignStatus"] === "APPROVED" || exData["resignStatus"] === "AUTO_APPROVED";
      const isTermDone =
        exData["terminationStatus"] === "APPROVED" || exData["terminationStatus"] === "AUTO_APPROVED";
      if (!isResignDone && !isTermDone) {
        // [CROSS-DOMAIN-R5.3C.2] INVITED를 빠뜨리고 있었다.
        //   예전에는 초대 문서가 wdId id, 지원 문서가 composite id라 서로
        //   마주칠 일이 없었다. 이제 관계로 수렴하므로 여기서 만난다.
        //   막지 않으면 tx.set이 초대를 **덮어쓰고** 카운터가 한 번 더 오른다
        //   (DEV 실측: 초대 → 같은 업무 직접 지원 → 200, pendingCount +1).
        //   초대를 받은 근무는 수락/거절로 답하는 것이지 다시 지원하는 게 아니다.
        if (exStatus === "INVITED") {
          throw new HttpsError(
            "already-exists",
            "이미 초대를 받은 근무입니다. 내 지원에서 초대를 확인해주세요.");
        }
        const activeStates = ["CONFIRMED", "CONTRACT_PENDING", "PENDING"];
        if (activeStates.includes(exStatus)) {
          throw new HttpsError("already-exists", "이미 지원한 업무입니다.");
        }
        const inactiveStates = ENDED_APPLICATION_STATUSES;
        if (inactiveStates.includes(exStatus)) {
          isReactivation = true;
        }
      }
    }

    // ── 6. 시간 충돌 체크 (확정 지원서 조회) ──
    const confirmedStatuses = ["CONFIRMED", "CONTRACT_PENDING"];
    // [server_297 · H3 같은 꼴] 겹침 사전 검사도 확정 이력 전체를 본다(예전 limit 200 한 페이지).
    const confirmedSnaps = await Promise.all(
      confirmedStatuses.map((s) => srvQueryAllDocs(
        db.collection("applications")
          .where("uid", "==", uid)
          .where("status", "==", s), 200, 5000)
      )
    );
    const confirmedApps: Array<Record<string, unknown>> = confirmedSnaps.flatMap((snap) =>
      snap.docs.map((d) => ({id: d.id, ...(d.data() as Record<string, unknown>)}))
    );

    // [R7-APPLICATION-LIFECYCLE.1C.1] 날짜 판정을 canonical 하나로 모았다.
    //
    //   고친 것 둘.
    //   ① 기존 장기 약속의 **시작일**을 `workDate` 로 읽고 있었다. 그런데
    //      `workDate` 는 공고 시작일 anchor 이고, 실제 약속 시작은
    //      `desiredStartDate ?? workDate`(희망 시작일을 고르지 않았다면
    //      `confirmedAt` 으로 한 번 더 밀린다)다. 그래서 10/15 부터 시작하는
    //      약속을 10/01 부터라고 추측해 **10/10 의 정상 지원을 거부**했다 —
    //      근태·배치·좌석 확정은 같은 약속을 10/15 시작으로 읽는다.
    //   ② 날짜 비교가 `new Date(y, m, d)` = **서버 로컬 시간대** 달력일이었다.
    //      ALfit 의 business date 는 KST 다. 자정에 저장된 날짜끼리는 양쪽이
    //      같이 밀려 가려졌지만, `confirmedAt` 처럼 시각이 있는 값이 들어오면
    //      00:00~09:00 KST 구간에서 하루가 갈린다.
    //
    //   판정은 `srvLongTermEligibleOnDay`(근태·배치가 쓰는 canonical 근무일
    //   술어)에 위임한다 — 추가근무·휴무 예외까지 같은 답이 된다. 겹침
    //   판정만의 차이는 "종료일을 모르는 약속" 하나이고, 그것은
    //   `srvLongTermCommitmentOnDay` 가 열린 구간으로 방어한다.
    const newWorkDays = validatedWorkDays ?? [];
    const candDayNum = srvKstDateNum(workDate.toDate());
    const candStartNum = srvKstDateNum(
      (desiredStartDate ?? workDate).toDate());
    const candEndNum = workEndDate ?
      srvKstDateNum(workEndDate.toDate()) : null;
    const candIsLongTerm =
      isContract && candEndNum !== null && newWorkDays.length > 0;

    for (const app of confirmedApps) {
      const appStartTime = (app["startTime"] as string | undefined) ?? "";
      const appEndTime = (app["endTime"] as string | undefined) ?? "";
      // [12-06 R3] 후보 근무일 D ↔ 약속 근무일 D+k(k=−1·0·1)의 실제 구간 — 좌석 확정 엔진과 같은 공용 판정.
      const offsets = _shiftOverlapDayOffsets(startTime, endTime, appStartTime, appEndTime);
      if (offsets.length === 0) continue;

      const isLongTermApp =
        app["type"] === "long_term" ||
        (Array.isArray(app["workDays"]) && (app["workDays"] as string[]).length > 0);

      const appWorkDateTs = app["workDate"] as admin.firestore.Timestamp | undefined;
      if (!isLongTermApp && !appWorkDateTs) {
        // 단기 약속인데 근무일이 없다 — 어느 날짜인지 말할 수 없다.
        //   `callableApplyToTO` 는 `workDateMs` 를 요구하므로 정상 writer 로는
        //   도달하지 않는다. 조용히 넘기지 않고 남긴다.
        console.warn(
          "[apply] 단기 확정 지원서에 workDate 가 없다 — 겹침 판정 불가 " +
          `app=${String(app["id"] ?? "?")}`);
        continue;
      }

      if (candIsLongTerm) {
        if (isLongTermApp) {
          // 장기 ↔ 장기.
          //
          //   [R7-APPLICATION-LIFECYCLE.1C.1A] 예전에는 "구간 교집합 +
          //   근무요일 교집합" 으로만 봤다. 그런데 장기 근무의 실제 약속은
          //   원래 근무요일만으로 결정되지 않는다 — 승인된 **추가근무** 는
          //   비근무일을 근무일로 만들고 **휴무** 는 근무일을 지운다.
          //   그래서 추가근무 토요일에 겹치는 약속을 놓치고, 휴무로 비워진
          //   월요일의 정상 지원을 막았다. 근태·좌석은 이미 그 사실을
          //   반영한다 — 겹침 판정도 같은 술어를 쓴다.
          const candDoc = {
            type: "long_term",
            workDays: newWorkDays,
            workDate,
            desiredStartDate,
            workEndDate,
          };
          let hit: ReturnType<typeof srvLongTermConflictDay> = null;
          for (const k of offsets) {
            hit = srvLongTermConflictDay(shiftCommitmentDays(app, k), candDoc);
            if (hit) break;
          }
          if (!hit) continue;

          // 문구는 기존 두 형태를 그대로 쓴다 — 새 error code 를 만들지 않는다.
          //   반복 근무요일이 겹친 경우는 `매주 X요일`, 추가근무 하루 때문에
          //   겹친 경우는 그 날짜를 말하는 쪽이 정확하다.
          if (hit.viaOverride) {
            const hMonth = Math.floor(hit.dayNum / 100) % 100;
            const hDay = hit.dayNum % 100;
            throw new HttpsError(
              "permission-denied",
              `${hMonth}/${hDay}에 ${appStartTime}~${appEndTime} 확정된 근무가 있어 지원할 수 없습니다.`
            );
          }
          throw new HttpsError(
            "permission-denied",
            `매주 ${hit.wkd}에 ${appStartTime}~${appEndTime} 확정된 근무가 있어 지원할 수 없습니다.`
          );
        } else {
          // 기존 단기 vs 신규 장기 — 그 하루가 내 구간·근무요일인가.
          const appDayNum = srvKstDateNum(appWorkDateTs!.toDate());
          // 약속이 X 에 시작 → 내 근무일 X−k 가 내 구간·근무요일인가.
          const mine = offsets.some((k) => {
            const day = addDaysToDayNum(appDayNum, -k);
            return day >= candStartNum && day <= candEndNum! && newWorkDays.includes(weekdayOfDayNum(day));
          });
          if (!mine) continue;
          // KST YYYYMMDD → `M/D`. 문구는 기존과 같다.
          const appMonth = Math.floor(appDayNum / 100) % 100;
          const appDay = appDayNum % 100;
          throw new HttpsError(
            "permission-denied",
            `${appMonth}/${appDay}에 ${appStartTime}~${appEndTime} 확정된 근무가 있어 지원할 수 없습니다.`
          );
        }
      } else {
        // 신규 단기 지원 → 그 하루만 본다.
        if (isLongTermApp) {
          if (!offsets.some((k) => {
            const day = addDaysToDayNum(candDayNum, k);
            return srvLongTermCommitmentOnDay(app, day, weekdayOfDayNum(day));
          })) continue;
          throw new HttpsError(
            "permission-denied",
            `이미 ${appStartTime}~${appEndTime}에 확정된 근무가 있습니다.`
          );
        } else {
          const appDay = srvKstDateNum(appWorkDateTs!.toDate());
          if (!offsets.some((k) => appDay === addDaysToDayNum(candDayNum, k))) continue;
          throw new HttpsError(
            "permission-denied",
            `이미 ${appStartTime}~${appEndTime}에 확정된 근무가 있습니다.`
          );
        }
      }
    }

    // ── 7. 트랜잭션: 최종 재검증 + 지원서 set/update + 카운터 원자화 ──
    // [R5.3C.2] 관계가 이미 있으면 그 문서가 canonical이다.
    const appRef = db.collection("applications").doc(applyDocId);
    const toRef = db.collection("tos").doc(toId);
    const slotRef = slotId
      ? db.collection("tos").doc(toId).collection("slots").doc(slotId)
      : null;

    // [L56 r5] 새 지원 알림 수신자(관리자 · canManageTo 부관리자)와 지원자 이름을 거래 직전에 정한다 —
    //   지원 거래에서 수신자별 작업을 접수하려면 쓰기 전에 알아야 한다(예전: 커밋 뒤 같은 규칙).
    //   사업장 문서는 이 요청이 이미 읽은 것(getApplyBiz · L57) · 부관리자 조회 실패는 예전처럼 알림만 빠진다.
    let applyNoticeRecipients: string[] = [];
    let applyNoticeApplicantName = "지원자";
    try {
      const bizData = (await getApplyBiz()).data();
      let adminIds: string[] = (bizData?.adminIds as string[] | undefined) ?? [];
      if (adminIds.length === 0) {
        const fallback = bizData?.ownerId as string | undefined;
        if (fallback) adminIds = [fallback];
      }
      const subAdminIds = await getSubAdminsWithPermission(businessId, "canManageTo");
      applyNoticeRecipients = [...new Set([...adminIds, ...subAdminIds])];
      applyNoticeApplicantName = (userSnap.data()?.name as string | undefined) ?? "지원자";
    } catch (notifErr) {
      console.error("⚠️ [applyToTO] newApplication 수신자 조회 실패 (지원은 계속):", notifErr);
      applyNoticeRecipients = [];
    }
    await db.runTransaction(async (tx) => {
      // [R7-P4.4E.11C.0C.0b §5·§6] 지원자 계정 freeze 를 **commit 시점**에 본다.
      //
      //   위 2단계의 `accountStatus !== "active"` 검사는 transaction 밖이다.
      //   그 사이에 탈퇴 freeze 가 commit 되면 지원서가 그대로 만들어졌다.
      //   이 read 는 freeze transaction 이 쓰는 문서를 read-set 에 넣으므로
      //   경합 시 재시도되고, 재시도에서 `deleting` 을 관측해 거부된다.
      //
      //   추가하는 것은 freeze 권위 하나다 — TO/슬롯 snapshot·임금·정원·
      //   중복 guard·docId·알림은 바꾸지 않는다.
      await srvAssertAccountNotFrozenInTx(tx, uid, "사용자");
      // [V3-FIX] TOCTOU: appRef 트랜잭션 내 재확인 — 동시 이중 제출 시 pendingCount +2 방지
      const existingInTx = await tx.get(appRef);
      let txIsReactivation = false;
      if (existingInTx.exists) {
        const exD = existingInTx.data()!;
        const exS = (exD["status"] as string | undefined) ?? "";
        const isResignDone = exD["resignStatus"] === "APPROVED" || exD["resignStatus"] === "AUTO_APPROVED";
        const isTermDone = exD["terminationStatus"] === "APPROVED" || exD["terminationStatus"] === "AUTO_APPROVED";
        if (!isResignDone && !isTermDone) {
          // [R5.3C.2A] 트랜잭션 **안**에서도 INVITED를 막는다.
          //   경합에서 초대가 먼저 커밋한 경우가 여기로 온다. 막지 않으면
          //   진 쪽이 초대를 PENDING으로 덮어쓴다 — silent overwrite다.
          if (exS === "INVITED") {
            throw new HttpsError(
              "already-exists",
              "이미 초대를 받은 근무입니다. 내 지원에서 초대를 확인해주세요.");
          }
          if (["CONFIRMED", "CONTRACT_PENDING", "PENDING"].includes(exS)) {
            throw new HttpsError("already-exists", "이미 지원한 업무입니다.");
          }
          if (ENDED_APPLICATION_STATUSES.includes(exS)) {
            txIsReactivation = true;
          }
        }
      }
      isReactivation = txIsReactivation; // 트랜잭션 성공 후 반환값에 반영

      // [R7-PAYROLL-POLICY.4C] 근로자가 **본 기준**과 지금 기준이 같은가.
      //
      //   위치가 계약이다. 위 중복 guard **뒤**에 둔다 — 첫 요청이 성공하고
      //   응답만 유실된 뒤 사업장이 기준을 바꿨다면, 재시도는 "이미 지원함"
      //   으로 끝나야 한다. 비교를 먼저 하면 실제로는 지원된 상태인데
      //   기준 변경이라고 말하게 된다.
      //
      //   읽기는 **이 트랜잭션 안**이다. 그래서 사업장 문서가 read-set 에
      //   들어가고, 비교와 commit 사이에 기준이 바뀌면 Firestore 가 재시도해
      //   fresh 값으로 다시 평가한다. 저장되는 snapshot 도 이 읽기에서 만든다 —
      //   비교한 값과 저장한 값이 같은 읽기에서 나온다.
      //
      //   클라이언트가 보낸 토큰은 **stale 탐지 입력일 뿐**이다. 그 값으로
      //   snapshot 을 만들지 않는다.
      const applyTxBizSnap =
        await tx.get(db.collection("businesses").doc(businessId));
      // [ARCHIVE-CASCADE-PAGINATION] 종료 판정은 트랜잭션 밖(assertBusinessCanAcceptApplications)뿐이었다.
      //   사전 검사 뒤 운영 종료가 커밋되면 이 트랜잭션은 재시도되지만, 재시도에서도 사업장의
      //   종료를 보지 않아 종료 뒤 PENDING 이 생겼다. 이미 읽고 있는 같은 문서로 판정한다.
      if (srvBizClosedForNewCommitment(applyTxBizSnap)) {
        throw new HttpsError("failed-precondition",
          "운영을 종료한 사업장에는 지원할 수 없습니다.", {code: "BUSINESS_CLOSED"});
      }
      const applyTxRules = applyTxBizSnap.data()?.["attendanceRules"];

      // [R7-PAYROLL-POLICY.4D] 기준 **자체가 없으면** 새 지원을 만들지 않는다.
      //
      //   `.4C` 는 "근로자가 본 것" 과 "지금 값" 이 같은지만 봤다. 그래서
      //   둘 다 없는 경우(`absent == absent`)가 통과했다 — 근로자가 확인한
      //   임금조건이 **없는 상태로** 지원서가 생겼다. 그 지원서를 나중에
      //   확정하면, 지원 당시 볼 수 없었던 숫자가 약속에 들어간다.
      //
      //   정상 신규 사업장은 이 상태가 될 수 없다(사업장 폼이 언제나 7개를
      //   쓴다). 여기 걸리는 것은 legacy·손상 데이터이고, 공고를 새로 내는
      //   길은 이미 `NO_ATTENDANCE_POLICY` readiness 가 막고 있다. 이 gate 는
      //   **이미 열려 있는 공고**에 대한 마지막 방어선이다.
      //
      //   영구 거부가 아니다 — 사업장이 기준을 저장하면 다시 지원할 수 있다.
      if (!srvHasCanonicalAttendancePolicy(applyTxRules)) {
        throw new HttpsError(
          "failed-precondition",
          "사업장의 근태·급여 처리 기준이 아직 준비되지 않았습니다. " +
            "기준이 준비되면 지원할 수 있습니다.",
          {reason: "ATTENDANCE_POLICY_UNAVAILABLE"}
        );
      }

      const applyFreshFp = srvAttendancePolicyFingerprint(applyTxRules);
      if (expectedAttendancePolicy == null ||
          typeof expectedAttendancePolicy !== "string" ||
          expectedAttendancePolicy.length === 0) {
        // 이 경로가 기준을 보여주지 않았다는 뜻이다 — 확인하지 않은 조건으로
        //   약속의 씨앗을 만들지 않는다(fail closed).
        throw new HttpsError(
          "failed-precondition",
          "근태·급여 처리 기준을 확인한 뒤 지원할 수 있습니다. " +
            "앱을 최신 버전으로 업데이트해 주세요.",
          {reason: "ATTENDANCE_POLICY_NOT_DISCLOSED"}
        );
      }
      if (expectedAttendancePolicy !== applyFreshFp) {
        throw new HttpsError(
          "failed-precondition",
          "근태·급여 처리 기준이 변경되었습니다. " +
            "변경된 기준을 확인한 뒤 다시 지원해 주세요.",
          {reason: "ATTENDANCE_POLICY_CHANGED"}
        );
      }
      const applyTxPolicy =
        srvBuildAttendancePolicySnapshot(applyTxBizSnap.data());

      // [CONTRACT-DATE-GUARD FIX] contract TO 지원 시 서버 fresh rangeStart/rangeEnd를 canonical workDate로 사용
      // !slotRef(else) 분기에서 freshToData.rangeStart/rangeEnd로 재설정 — 클라이언트 stale 값 무시
      // DATE_FIRST_APPLY_USES_FRESH_TO_RANGE = YES 보장
      let effectiveContractWorkDate: admin.firestore.Timestamp = workDate;
      let effectiveContractWorkEndDate: admin.firestore.Timestamp | null = workEndDate;

      // [POSTING-RACE-46] 공고 삭제와 같은 문서로 직렬화한다. 사전 검사(트랜잭션 밖) 뒤 삭제가 커밋되면
      //   flex 지원은 공고 문서를 읽지 않아 삭제된 공고에 PENDING 이 남았다. 공고 문서를 읽어 삭제를 본다.
      const txToSnap = await tx.get(toRef);
      if (!txToSnap.exists || txToSnap.data()!["isDeleted"] === true) {
        throw new HttpsError("not-found", "삭제된 공고입니다.");
      }

      // TOCTOU 방지: 트랜잭션 내 최종 마감·정원 재검증
      if (slotRef) {
        const latestSlot = await tx.get(slotRef);
        if (!latestSlot.exists) throw new HttpsError("not-found", "해당 날짜 정보를 찾을 수 없습니다.");
        const ld = latestSlot.data()!;
        if (ld["isManualClosed"] === true || ld["status"] === "closed") {
          throw new HttpsError("permission-denied", "방금 마감된 날짜입니다.");
        }
        const rawWD = (ld["workDetails"] as unknown[]) ?? [];
        // [Phase 8.1E.2] resolvedWdId가 있으면 wdId 우선 매칭, 없으면 selectedWorkType fallback
        const wdTx = resolvedWdId
          ? ((rawWD as Record<string, unknown>[]).find((x) => (x["wdId"] as string | undefined) === resolvedWdId)
              ?? (rawWD as Record<string, unknown>[]).find((x) => x["workType"] === selectedWorkType)
              ?? {})
          : ((rawWD as Record<string, unknown>[]).find((x) => x["workType"] === selectedWorkType) ?? {});
        const dtTs =
          srvReadTimestampOrThrow(wdTx["applicationDeadline"], "업무 마감 시간");
        if (dtTs && dtTs.toDate() < new Date()) {
          throw new HttpsError("permission-denied", "방금 마감된 업무입니다.");
        }
        const req = (wdTx["requiredCount"] as number | undefined) ?? 0;
        const txWdId = wdTx["wdId"] as string | undefined;
        let cnt: number;
        if (txWdId) {
          const wdc = ld["workDetailCounts"] as Record<string, {confirmedCount?: number}> | undefined;
          const entry = wdc?.[txWdId];
          if (entry === undefined) {
            throw new HttpsError("failed-precondition", "업무 모집 인원 정보가 없어 지원할 수 없어요 · 관리자에게 문의해 주세요", {code: "WORK_DETAIL_COUNT_MISSING", wdId: txWdId});
          }
          cnt = entry.confirmedCount ?? 0;
        } else {
          // [Phase 8.1E.5] wdId 없는 슬롯 → fail-closed
          throw new HttpsError("failed-precondition", "업무 정보가 오래된 공고라 지원할 수 없어요 · 관리자에게 문의해 주세요", {code: "WORK_DETAIL_ID_MISSING"});
        }
        if (req > 0 && cnt >= req) {
          throw new HttpsError("permission-denied", "방금 마감된 업무입니다. (정원 초과)");
        }
      } else {
        const latestTO = await tx.get(toRef);
        if (!latestTO.exists) throw new HttpsError("not-found", "공고를 찾을 수 없습니다.");
        const ld = latestTO.data()!;
        // [CONTRACT-DATE-GUARD FIX] TX 내 fresh TO 날짜로 effectiveContractWorkDate 갱신
        // 관리자가 TO 날짜를 변경한 후 클라이언트가 stale workDateMs를 전송해도
        // Application에는 신선한 서버 rangeStart/rangeEnd가 저장됨
        if (isContract) {
          const freshRs = ld["rangeStart"] as admin.firestore.Timestamp | undefined;
          const freshRe = ld["rangeEnd"] as admin.firestore.Timestamp | undefined;
          if (freshRs) effectiveContractWorkDate = freshRs;
          if (freshRe) effectiveContractWorkEndDate = freshRe;
        }
        if (ld["isManualClosed"] === true || ld["status"] === "CLOSED") {
          throw new HttpsError("permission-denied", "방금 마감된 공고입니다.");
        }
        const dtTs =
          srvReadTimestampOrThrow(ld["applicationDeadline"], "지원 마감 시간");
        if (dtTs && dtTs.toDate() < new Date()) {
          throw new HttpsError("permission-denied", "지원 마감 시간이 지났습니다.");
        }
        const confirmedCount = (ld["totalConfirmed"] as number | undefined) ?? 0;
        const totalRequired = (ld["totalRequired"] as number | undefined) ?? 0;
        if (totalRequired > 0 && confirmedCount >= totalRequired) {
          throw new HttpsError("permission-denied", "방금 마감된 공고입니다. (정원 초과)");
        }
        const rawWDList = (ld["workDetails"] as unknown[]) ?? [];
        const workTypeConfirmed =
          ((ld["workTypeConfirmedCounts"] as Record<string, number> | undefined)
            ?.[selectedWorkType]) ?? 0;
        for (const wd of rawWDList as Record<string, unknown>[]) {
          if (wd["workType"] === selectedWorkType) {
            const wtr = (wd["requiredCount"] as number | undefined) ?? 0;
            if (wtr > 0 && workTypeConfirmed >= wtr) {
              throw new HttpsError("permission-denied", "방금 마감된 업무입니다. (정원 초과)");
            }
            break;
          }
        }
      }

      const now = admin.firestore.Timestamp.now();
      const historyEntry = {
        status: "PENDING",
        at: now,
        by: null,
        action: txIsReactivation ? "REAPPLY" : "APPLY",
      };

      if (txIsReactivation) {
        const reactivateData: Record<string, unknown> = {
          status: "PENDING",
          type: isContract ? "long_term" : "short",
          appliedAt: admin.firestore.FieldValue.serverTimestamp(),
          workDate: effectiveContractWorkDate,
          // [V5-FIX] 재지원 시 임금·시간 갱신 — TO 임금 변경 후 재지원 시 구버전 잔류 방지
          wage: effectiveWage, wageType: effectiveWageType,
          // [POSTING-V2-03I.3] 재지원도 그 시점 조건으로 약속
          ...compensationSnapshot,
          // [R7-PAYROLL-POLICY.4] 재지원은 **새 관심 표현**이므로 그 시점
          //   기준으로 다시 고정한다(임금·시간과 같은 규칙).
          ...(applyTxPolicy != null && {
            attendancePolicySnapshot: applyTxPolicy,
          }),
          startTime, endTime,
          statusHistory: admin.firestore.FieldValue.arrayUnion(historyEntry),
          canceledAt: null, cancelReason: null,
          rejectedAt: null, rejectedBy: null, rejectMessage: null,
          confirmedAt: null, confirmedBy: null,
          conflictingAppId: null, conflictingBusiness: null, conflictingTime: null,
          resignStatus: null, resignRequestedAt: null, resignRequestDate: null,
          ...SRV_RESIGN_DERIVED_RESET, // [BL284-01]
          actualResignDate: null,
          terminationStatus: null, terminationRequestedAt: null,
          terminationEffectiveDate: null, terminationRejectReason: null,
          ...SRV_TERMINATION_DERIVED_RESET, // [B6]
          // [APP-01] 재지원 시 멱등성 마커 초기화 — 2회차 취소 시 슬롯 카운터 감소 정상 동작 보장
          confirmedDecrementedAt: admin.firestore.FieldValue.delete(),
        };
        if (slotId) reactivateData["slotId"] = slotId;
        if (workDetailId && workDetailId.length > 0) reactivateData["workDetailId"] = workDetailId;
        if (resolvedWdId) reactivateData["wdId"] = resolvedWdId; // [Phase 8.1E.2]
        if (desiredStartDate) reactivateData["desiredStartDate"] = desiredStartDate;
        else reactivateData["desiredStartDate"] = admin.firestore.FieldValue.delete();
        if (effectiveContractWorkEndDate) reactivateData["workEndDate"] = effectiveContractWorkEndDate;
        else reactivateData["workEndDate"] = admin.firestore.FieldValue.delete();
        // [F-01] 단기 재지원 시 스테일 workDays 필드 명시적 삭제 — 충돌 판정 오분류 방지
        if (validatedWorkDays) reactivateData["workDays"] = validatedWorkDays;
        else reactivateData["workDays"] = admin.firestore.FieldValue.delete();
        // [ID-CONSENT] 재지원 시에도 사전동의 갱신 — serverTimestamp로 기록 (legacy)
        reactivateData["idCardConsentGiven"] = true;
        reactivateData["idCardConsentAt"] = admin.firestore.FieldValue.serverTimestamp();
        reactivateData["idCardConsentVersion"] = "2026-08-v1";
        // [DOCUMENT-CONSENT] 재지원 시 서류 통합 동의 갱신
        // 버전 이력: "2026-08-v1" = 신분증만 언급 (구 문구)
        //           "2026-08-21-v1" = 신분증(확정일+7일)+급여계좌·통장사본 명시
        //           "2026-09-12-v2" = 신분증 종료 기준을 마지막 근무일+7일로 변경
        //                             + 갱신 승계 명시 [DS-08B.4]
        reactivateData["documentAccessConsentGiven"] = true;
        reactivateData["documentAccessConsentAt"] = admin.firestore.FieldValue.serverTimestamp();
        // [DS-08B.5] 이번 재지원에서 사용자가 본 문구의 버전을 기록한다.
        // 이전 application의 버전을 복사하지 않는다.
        if (resolvedConsentVersion !== null) {
          reactivateData["documentAccessConsentVersion"] =
            resolvedConsentVersion;
        }
        // [CONSENT-R4] 출처 — 이번 지원 요청. 같은 문서가 예전에 재배치 승계로 생긴 관계였어도
        //   그 계보 표시는 남기지 않는다(이번 동의는 새 명시 동의다).
        reactivateData["documentAccessConsentSource"] = "APPLY";
        reactivateData["documentAccessConsentInheritedFrom"] =
          admin.firestore.FieldValue.delete();
        // [R7-5] 대기 카운터 멱등 플래그를 비운다.
        //
        //   `callableIncrementSlotPending` 은 지원서 문서의
        //   `pendingIncrementedAt` / `pendingDecrementedAt` 로 중복 호출을
        //   막는다. 그런데 그 플래그는 한 번 찍히면 지워지지 않았고,
        //   재지원은 **같은 문서를 되살린다**. 그래서 두 번째 취소부터는
        //   그 CF 가 플래그만 보고 곧바로 돌아가 아무 카운터도 내리지 않았다
        //   (Emulator 실측: 1회차 정상, 2회차부터 업무 카운터가 1 남고
        //   재지원하면 2로 벌어진다).
        //
        //   가드는 문서의 수명이 아니라 **이번 전이 한 번**에 걸려야 한다.
        //   되살릴 때 지우면 매 주기마다 새 가드가 생긴다. 지원 자체의
        //   +1 은 이 트랜잭션이 직접 하므로 여기서 플래그를 세우지 않는다.
        reactivateData["pendingIncrementedAt"] =
          admin.firestore.FieldValue.delete();
        reactivateData["pendingDecrementedAt"] =
          admin.firestore.FieldValue.delete();
        // [R7-APPLICATION-LIFECYCLE.1E.1] 되살리는 것은 **새 활성화**다.
        //   같은 문서를 쓰더라도 이 뒤에 생기는 자동취소는 이전 것과 다른
        //   사건이므로, 알림 identity 가 섞이지 않게 세대를 올린다.
        //   읽은 snapshot 에서 계산하므로 transaction 재실행이 두 번 올리지
        //   않고, 같은 호출을 다시 보내면 위 guard 가 `already-exists` 로
        //   막으므로 callable 재시도도 두 번 올리지 않는다.
        reactivateData["activationGeneration"] =
          srvNextActivationGeneration(existingInTx);
        tx.update(appRef, reactivateData);
      } else {
        // [L1-FIX] businessName/toTitle: 클라이언트 제출값 대신 서버 TO 문서값 우선 사용 (텍스트 주입 차단)
        const serverBusinessName = (toData["businessName"] as string | undefined) ?? businessName;
        const serverToTitle = (toData["title"] as string | undefined) ?? toTitle;
        const setData: Record<string, unknown> = {
          uid, businessId, businessName: serverBusinessName, toId, toTitle: serverToTitle,
          selectedWorkType,
          // [V7-FIX] 서버 TO 문서 임금 사용 (클라이언트 제공값 폴백)
          wage: effectiveWage, wageType: effectiveWageType,
          // [POSTING-V2-03I.3] 금액과 같은 정의의 산정 조건
          ...compensationSnapshot,
          // [R7-PAYROLL-POLICY.4] 근태 반올림 기준도 같은 약속의 일부다.
          ...(applyTxPolicy != null && {
            attendancePolicySnapshot: applyTxPolicy,
          }),
          startTime, endTime,
          status: "PENDING",
          type: isContract ? "long_term" : "short",
          appliedAt: admin.firestore.FieldValue.serverTimestamp(),
          workDate: effectiveContractWorkDate,
          statusHistory: [historyEntry],
          // [ID-CONSENT] 신분증 열람 사전동의 서버 기록 — legacy 호환 유지
          idCardConsentGiven: true,
          idCardConsentAt: admin.firestore.FieldValue.serverTimestamp(),
          idCardConsentVersion: "2026-08-v1",
          // [DOCUMENT-CONSENT] 소득신고·급여처리 목적 서류 통합 동의 (V3)
          // 신분증(마지막 근무일+7일) + 급여계좌·통장사본(고용관계 유효 기간) 접근에 동의
          // 버전 이력: "2026-08-v1" = 신분증만 언급 (구 문구)
          //           "2026-08-21-v1" = 신분증(확정일+7일)+급여계좌·통장사본 명시
          //           "2026-09-12-v2" = 신분증 종료 기준을 마지막 근무일+7일로 변경
          //                             + 갱신 승계 명시 [DS-08B.4]
          documentAccessConsentGiven: true,
          documentAccessConsentAt: admin.firestore.FieldValue.serverTimestamp(),
          // [DS-08B.5] 사용자가 실제로 본 문구의 버전. 미표시 cohort는 기록 없음.
          ...(resolvedConsentVersion !== null && {
            documentAccessConsentVersion: resolvedConsentVersion,
          }),
          // [CONSENT-R4] 출처 — 이번 지원 요청.
          documentAccessConsentSource: "APPLY",
        };
        if (slotId) setData["slotId"] = slotId;
        if (workDetailId && workDetailId.length > 0) setData["workDetailId"] = workDetailId;
        if (resolvedWdId) setData["wdId"] = resolvedWdId; // [Phase 8.1E.2]
        if (workTypeIcon) setData["workTypeIcon"] = workTypeIcon;
        if (workTypeColor) setData["workTypeColor"] = workTypeColor;
        if (workTypeBackgroundColor) setData["workTypeBackgroundColor"] = workTypeBackgroundColor;
        if (isContract) {
          if (effectiveContractWorkEndDate) setData["workEndDate"] = effectiveContractWorkEndDate;
          // [APP-02] 검증된 workDays 사용 — 재지원 경로와 통일 (원본 미검증값 저장 방지)
          if (validatedWorkDays) setData["workDays"] = validatedWorkDays;
          if (desiredStartDate) setData["desiredStartDate"] = desiredStartDate;
        }
        // [R7-APPLICATION-LIFECYCLE.1E.1] 첫 활성화는 0. 단 이 분기는 퇴사·
        //   해지가 끝난 관계 문서를 **전체 덮어쓰기**로 재사용할 수도 있다
        //   (위 guard 가 `isResignDone || isTermDone` 이면 통과시킨다).
        //   그때는 이전 세대를 이어 올린다 — 그러지 않으면 세대가 0 으로
        //   되돌아가 과거 사건 id 와 겹친다.
        setData["activationGeneration"] =
          srvNextActivationGeneration(existingInTx);
        tx.set(appRef, setData);
      }

      // totalPending / pendingCount 원자 증감 (기존 _incrementTOPending와 동일)
      tx.update(toRef, {totalPending: admin.firestore.FieldValue.increment(1)});
      if (slotRef) {
        const slotPendingUpdate: Record<string, unknown> = {
          pendingCount: admin.firestore.FieldValue.increment(1),
        };
        // [Phase 8.1E.2] 신규 schema: workDetailCounts canonical counter dual-write
        if (resolvedWdId) {
          slotPendingUpdate[`workDetailCounts.${resolvedWdId}.pendingCount`] =
            admin.firestore.FieldValue.increment(1);
        }
        tx.update(slotRef, slotPendingUpdate);
      }
      // [L56 r5] 사업장 관리자에게 newApplication 알림 — 지원과 같은 거래의 수신자별 작업(예전: 커밋 뒤 · 실패 삼킴).
      if (applyNoticeRecipients.length > 0) {
        console.log(`🔔 [applyToTO] 알림 발송 시작(작업 접수): businessId=${businessId}, uid=${uid}, 수신자 ${applyNoticeRecipients.length}명`);
        // workDateMs = KST 자정 UTC ms → KST 변환 후 날짜 파생
        const workDateKST = kstWall(workDateMs);
        const workDateStr = kstDayKey(workDateMs);
        const notifBody = `${applyNoticeApplicantName}님이 ${selectedWorkType}에 지원했습니다.\n근무일: ${workDateKST.month}/${workDateKST.day}`;
        for (const adminId of applyNoticeRecipients) {
          const naJobRef = db.collection(NOTIF_JOB_COL).doc();
          tx.create(naJobRef, srvNotificationJobDoc("direct", {
            sourceKind: "newApplication",
            sourceId: applyDocId,
            recipientUid: adminId,
            notificationId: `newApplication_${applyDocId}_${naJobRef.id}`,
            payload: {
              userId: adminId,
              type: "newApplication",
              title: "새 지원서 접수",
              body: notifBody,
              data: {
                // [L56 · C06 INT-APPLICATION-ID] 실제 저장 ref(applyDocId) — complexId 는 관계 재수렴·canonical
                //   신규 분기에서 다른 문서를 가리켰다(알림 탭이 없는 지원서를 열었다). 응답 applicationId 는 L60 계약 전 그대로.
                applicationId: applyDocId,
                toId,
                businessId,
                workDetailId: workDetailId ?? "",
                workType: selectedWorkType,
                workDate: workDateStr,
                action: "applicantDetail",
              },
              isRead: false,
              createdAt: admin.firestore.Timestamp.now(),
            },
          }));
        }
      }
    });

    // [R7-PRE1A.1] 이 사업장과의 첫 관계가 여기서 생긴다 — 번호도 여기서 준다.
    //   확정까지 미루지 않는다: 동명이인은 **지원 검토 단계에서** 구분돼야 한다.
    //   트랜잭션 밖이다. 번호는 사람이 읽기 위한 것이라 지원 성공을 되돌릴
    //   이유가 되지 못하고, 실패하면 조회 경로가 스스로 메운다.
    await srvIssuePersonNoBestEffort(businessId, uid);

    // [L56 r5] 새 지원 관리자 알림은 위 거래의 수신자별 작업이 만든다 — 커밋 뒤 알림 쓰기 0.
    console.log(`✅ [applyToTO] ${isReactivation ? "재지원" : "신규 지원"} 완료: ${complexId}`);
    return {success: true, applicationId: complexId, isReactivation};
  }
);
