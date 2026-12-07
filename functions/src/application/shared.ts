// application/shared.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {HttpsError} from "firebase-functions/v2/https";
import * as admin from "firebase-admin";
import {nextActivationGeneration as agNextActivationGeneration} from "../activation_generation";
import {srvInviteRecruitClosureBlock, srvPersonRef} from "../common/application";
import {
  ATTENDANCE_POLICY_MATERIAL_FIELDS,
  POLICY_ACTOR_BUSINESS_ADMIN,
  srvAttendancePolicyBlock,
  srvAttendancePolicyValue,
  srvPolicyEvidenceCovers,
} from "../common/attendance";
import {postingNotReadyMessage} from "../common/business";
import type {PostingReadinessReader} from "../common/business";
import {
  NEW_REQUEST_CONSENT_VERSION_GENERAL,
  NEW_REQUEST_CONSENT_VERSION_INVITE,
  srvConsentCoversApplicantReview,
  srvConsentVersionReject,
} from "../common/consent";
import {
  DOC_MATCH_MATCHED,
  DOC_MATCH_MISMATCH,
  DOC_MATCH_MISSING,
  DOC_MATCH_OCR_UNCERTAIN,
  DOC_MATCH_UNASSESSED,
  REVIEW_NOT_REVIEWED,
  REVIEW_OK,
  SRV_DOC_MATCH_MISSING,
  srvDocumentVersionsOf,
  srvIsOwnedIdCardObjectPath,
  srvProbeIdObject,
} from "../common/documents";
import type {SrvDocMatchSnapshot, SrvIdObjectProbe} from "../common/documents";
import {db} from "../common/firebase";
import {srvIsScheduledShiftEqual, SRV_SHIFT_TIME_INVALID} from "../common/kst";
import {
  srvMinWageFromCfg52,
  srvMinWageSlotViolations52,
  srvMinWageUnavailableError52,
  srvReadPaySchedule,
  srvResolveBaseHourlyWageMode,
} from "../common/payroll";
import {getWorkDetailCount} from "../common/to_counters";

// ═══════════════════════════════════════════════════════════
// [R5-ERROR-PARTIAL-R0.1] 보상 모델의 출처는 공고 하나다
//
//   금액(`wage`)은 이미 서버가 공고에서 읽고, 못 찾으면 거절한다.
//   그런데 그 옆의 `wageType` 은 못 찾으면 클라이언트 값을 쓰고,
//   그것도 없으면 "hourly" 를 적어 넣었다.
//
//   시급과 일급은 같은 숫자에 대해 전혀 다른 약속이다. 90,000 이
//   하루치인지 한 시간치인지를 서버가 지어내면, 근로자에게 가는
//   약속이 공고와 다른 값이 된다. 형제 필드 하나는 fail-closed 인데
//   다른 하나만 fail-open 일 이유가 없다.
//
//   ── 왜 UNKNOWN 을 새로 만들지 않는가 ──────────────────────
//
//   공고 작성기(`WorkDetailData.wageType`)는 non-nullable 이고 항상
//   쓴다. 즉 값이 없는 공고는 정상 경로에서 만들어지지 않는다.
//   없는 것은 legacy 이거나 잘못 만들어진 공고이고, 그 위에 약속을
//   세우는 것 자체가 틀렸다 — 새 상태를 만드는 대신 거절한다.
// ═══════════════════════════════════════════════════════════

/** 서버가 약속으로 인정하는 보상 모델. */
const CANONICAL_WAGE_TYPES = ["hourly", "daily"];

/**
 * 공고(workDetail)에서 보상 모델을 읽는다. 없거나 모르는 값이면 거절한다.
 *
 * @param {Record<string, unknown> | undefined} wd canonical workDetail
 * @return {string} hourly | daily
 */
function srvResolveCanonicalWageType(
  wd: Record<string, unknown> | undefined
): string {
  const v = wd?.["wageType"];
  if (typeof v === "string" && CANONICAL_WAGE_TYPES.includes(v)) return v;
  throw new HttpsError(
    "failed-precondition",
    "공고의 급여 형태(시급/일급)를 서버에서 확인할 수 없습니다. " +
    "공고를 수정한 뒤 다시 시도해주세요."
  );
}

/**
 * 신분증 자동 정합성 — **읽는 시점에** 버전을 비교한다.
 *
 * 저장된 MATCHED를 그대로 믿지 않는다. 문서가 바뀌면 그 판정은 다른 문서에
 * 대한 것이 된다. fan-out으로 기존 평가를 지우고 다니지 않고, 읽을 때
 * 비교한다 — `srvResolveReviewReadiness`와 같은 원칙이다.
 *
 * @param {FirebaseFirestore.DocumentData | undefined} u users 문서
 * @return {SrvDocMatchSnapshot} 판정 결과
 */
function srvResolveIdCardMatch(
  u: FirebaseFirestore.DocumentData | undefined
): SrvDocMatchSnapshot {
  if (!u) return SRV_DOC_MATCH_MISSING;
  // 문서가 없으면 다른 필드가 뭐라 하든 MISSING이다. 삭제 후 잔존 필드가
  // MATCHED로 읽히는 경로를 여기서 끊는다.
  const hasDoc = !!(u["idCardImagePath"] ?? u["idCardImageUrl"]);
  if (!hasDoc) return SRV_DOC_MATCH_MISSING;

  const stored = (u["idCardMatchStatus"] as string | undefined) ?? null;
  if (!stored) {
    // 문서는 있는데 평가 기록이 없다 — 기존 사용자가 여기 해당한다.
    return {
      status: DOC_MATCH_UNASSESSED, storedStatus: null,
      evidenceSource: null, assurance: null, isStale: false,
    };
  }
  const evaluatedAt = (u["idCardMatchDocumentVersion"] as number | undefined) ?? -1;
  const current = (u["idDocumentVersion"] as number | undefined) ?? 0;
  const isStale = evaluatedAt !== current;
  return {
    status: isStale ? DOC_MATCH_UNASSESSED : stored,
    storedStatus: stored,
    evidenceSource: (u["idCardMatchEvidenceSource"] as string | undefined) ?? null,
    assurance: (u["idCardMatchAssurance"] as string | undefined) ?? null,
    isStale,
  };
}

// ═══════════════════════════════════════════════════════════
// [PII-DOC-R1.5.4] APPLICANT ONBOARDING READINESS
//
//   "지원하기 전에 기본자료 준비가 됐는가"에 답한다.
//
//   ALfit은 가입을 가볍게 두는 대신, 실제로 공고에 손을 들기 전에
//   운영에 필요한 자료를 갖추게 한다. 근태에서 급여까지 플랫폼이
//   이어지므로, 관리자가 채용을 결정한 뒤에 서류를 다시 요청하며
//   시간을 쓰는 상황을 만들지 않기 위해서다.
//
//   ── 이 판정이 아닌 것 ──────────────────────────────────────
//
//   MATCHING READINESS   — 이 사람을 이 근무에 확정해도 되는가
//   PAYROLL READINESS    — 지금 이 급여를 지급해도 되는 최신 상태인가
//
//   셋은 서로 다른 질문이고 합치지 않는다. 지원 전에 한 번 등록했다는
//   사실은 지급 시점에 그 정보가 유효하다는 뜻이 아니다 (R1.6).
//
//   ── 등록 ≠ 검수 ────────────────────────────────────────────
//
//   묻는 것은 **등록 여부**뿐이다. 관리자가 사람 눈으로 확인했는지,
//   OCR 판정이 MATCHED인지는 묻지 않는다. 정상 사용자를 지원 전에
//   관리자 수동검수 큐에 세우지 않는다.
//   MISMATCH / OCR_UNCERTAIN으로 지원을 막는 것은 별도 정책 판단과
//   legacy 영향 조사가 필요한 일이므로 여기서 하지 않는다.
// ═══════════════════════════════════════════════════════════

const ONB_MISSING_BANK_ACCOUNT = "MISSING_BANK_ACCOUNT";
const ONB_MISSING_BANKBOOK = "MISSING_BANKBOOK";

/**
 * 지원자 기본자료(급여계좌·통장사본) 등록 여부.
 *
 * 신원 축(PASS·외국인 신원·신분증)은 호출자가 각자의 문구로 이미 검사한다.
 * 이 helper는 R1.5.2에서 빠졌던 지급자료 등록 축만 canonical하게 판정한다.
 *
 * @return 누락 사유 코드. 모두 등록돼 있으면 null.
 */
function srvMissingApplicantPayoutRegistration(
  u: FirebaseFirestore.DocumentData | undefined
): string | null {
  const d = u ?? {};
  if (!d["bankName"] || !d["accountNumber"] || !d["accountHolder"]) {
    return ONB_MISSING_BANK_ACCOUNT;
  }
  if (!d["bankbookImagePath"] && !d["bankbookImageUrl"]) {
    return ONB_MISSING_BANKBOOK;
  }
  return null;
}

/** 누락 사유 → 사용자 문구. `action`은 지원/수락 등 문맥. */
function srvPayoutRegistrationMessage(code: string): string {
  return code === ONB_MISSING_BANKBOOK ?
    "통장사본 등록이 필요합니다." : "통장 정보 등록이 필요합니다.";
}

// ── [PII-B4-R1.4 §34·§35·§38] 세무 identity 축 ────────────────
//
//   지급자료 helper와 **합치지 않는다**. 묻는 것이 다르다:
//   하나는 "돈 보낼 곳이 등록됐는가", 하나는 "신고할 번호가 등록됐는가".
//   합치면 한쪽 사유가 다른 쪽 문구로 나가고, 근로자는 엉뚱한 화면으로 간다.
const ONB_MISSING_TAX_IDENTITY = "MISSING_TAX_IDENTITY";
const ONB_TAX_DOCUMENT_MISMATCH = "TAX_DOCUMENT_MISMATCH";

/** 세무 축 누락 사유 → 사용자 문구. */
function srvTaxIdentityGateMessage(code: string): string {
  return code === ONB_TAX_DOCUMENT_MISMATCH ?
    "등록한 세무정보와 신분증 정보가 일치하지 않습니다. " +
      "세무정보를 수정하거나 신분증을 다시 등록해주세요." :
    "세무정보 등록이 필요합니다.";
}

// ═══════════════════════════════════════════════════════════
// [PII-DOC-R1.5] 근무 확정 readiness — MATCHING READINESS
//
//   확정은 "이 지원자를 이 근무에 확정해도 되는가"에 답한다.
//   급여계좌는 그 질문의 일부가 아니다 — 돈은 근무가 끝난 뒤에 나간다.
//
//   그래서 이 helper는 **신분 확인만** 읽는다. 통장사본이 없거나 불일치여도
//   근무 확정을 막지 않는다. 급여 쪽 준비는 R1.6의 Payroll Readiness가
//   별도로 판단한다. (PD-3)
//
//   ── 자동 통과가 뜻하는 것 ──────────────────────────────────
//
//   `idCardMatchStatus == MATCHED`는 근거가 `CLIENT_OCR` / `CLIENT_EVIDENCE`다.
//   즉 "현재 등록된 신분정보와 제출 서류의 기기 추출값 사이에 알려진 불일치가
//   없다"는 뜻이지 **정부기관이 신분증 진위를 검증했다**는 뜻이 아니다.
//   이 게이트는 진위 인증기가 아니라 운영 판단이다 — 정상 사용자를 매번
//   관리자 육안검토로 보내지 않기 위한 것이고, 내국인에게는 PASS 본인인증이
//   별도로 존재한다. 그렇다고 assurance를 SERVER_VERIFIED로 올리지 않는다.
//
//   ── 사람 fallback을 남기는 이유 ────────────────────────────
//
//   OCR이 못 읽는 정상 서류, 외국인·희귀 서류, 예외 지원이 있다. 자동 판정이
//   안 되는 사람을 확정 불가로 만들면 자동화가 오히려 길을 막는다.
// ═══════════════════════════════════════════════════════════

const MR_READY_AUTO = "READY_AUTO";
const MR_READY_MANUAL = "READY_MANUAL";
const MR_ID_MISSING = "ID_MISSING";
const MR_ID_MISMATCH = "ID_MISMATCH";
const MR_ID_OCR_UNCERTAIN = "ID_OCR_UNCERTAIN";
const MR_ID_UNASSESSED = "ID_UNASSESSED";

/** 근무 확정 readiness 판정 결과 — `ready=false` 하나로 원인을 뭉개지 않는다. */
type SrvMatchingReadiness = {
  ready: boolean;
  /** READY_AUTO | READY_MANUAL | ID_* */
  state: string;
  /** 사용자에게 보여줄 사유. ready면 null. */
  reason: string | null;
  /** 감사용 — 어떤 근거로 통과/차단했는가. */
  autoMatchStatus: string;
  autoMatchStale: boolean;
  manualDecision: string;
  manualStale: boolean;
};

/** 상태 필드 없는 예전 문서의 이 호출 시점 객체 확인 결과. */
type SrvLegacyIdObject = {path: string; version: number; probe: SrvIdObjectProbe};

/**
 * [DOC-LATE-DELETE.7 · B3] 객체 상태 필드가 없는 예전 업로드의 경로.
 *
 * @param {FirebaseFirestore.DocumentData|undefined} u users 문서
 * @return {string|null} 상태 필드가 있거나 신분증이 없으면 null,
 *   URL 을 읽지 못하면 빈 문자열
 */
function srvLegacyIdCardObjectPath(
  u: FirebaseFirestore.DocumentData | undefined,
): string | null {
  const d = u ?? {};
  if (d["idCardObjectState"] !== undefined) return null;
  const p = d["idCardImagePath"];
  if (typeof p === "string" && p.length > 0) return p;
  const url = d["idCardImageUrl"];
  if (typeof url === "string" && url.length > 0) {
    const m = url.match(/\/o\/([^?#]+)/);
    if (!m) return "";
    try {
      return decodeURIComponent(m[1]);
    } catch {
      return "";
    }
  }
  return null;
}

/**
 * [DOC-LATE-DELETE.7 · B3] 상태 필드 없는 예전 문서 — 지금 객체가 있는지
 * 이 호출에서 직접 본다. 결과는 저장하지 않는다(거짓 PRESENT 백필 없음).
 *
 * @param {FirebaseFirestore.DocumentData|undefined} u users 문서
 * @param {string} uid 문서 주인
 * @return {Promise<SrvLegacyIdObject|null>} 예전 문서가 아니면 null
 */
async function srvProbeLegacyIdCardObject(
  u: FirebaseFirestore.DocumentData | undefined, uid: string,
): Promise<SrvLegacyIdObject | null> {
  const p = srvLegacyIdCardObjectPath(u);
  if (p === null) return null;
  const version = ((u ?? {})["idDocumentVersion"] as number | undefined) ?? 0;
  if (!srvIsOwnedIdCardObjectPath(uid, p)) return {path: p, version, probe: "MISSING"};
  return {path: p, version,
    probe: await srvProbeIdObject(admin.storage().bucket().file(p))};
}

/**
 * 판정에 넘길 사본 — 상태 필드가 있는 문서는 그대로 둔다.
 * 확인 결과가 없거나 그 사이 경로·버전이 바뀌었으면 확인 중(PENDING)으로 본다.
 *
 * @param {FirebaseFirestore.DocumentData|undefined} u users 문서
 * @param {SrvLegacyIdObject|null} legacy 확인 결과
 * @return {FirebaseFirestore.DocumentData|undefined} 판정용 사본
 */
function srvWithLegacyIdCardObject(
  u: FirebaseFirestore.DocumentData | undefined,
  legacy: SrvLegacyIdObject | null,
): FirebaseFirestore.DocumentData | undefined {
  const p = srvLegacyIdCardObjectPath(u);
  if (p === null) return u;
  const v = ((u ?? {})["idDocumentVersion"] as number | undefined) ?? 0;
  const st = legacy && legacy.path === p && legacy.version === v ?
    (legacy.probe === "PRESENT" ? "PRESENT" :
      legacy.probe === "MISSING" ? "MISSING" : "PENDING") :
    "PENDING";
  return {...(u ?? {}), idCardObjectState: st, idCardObjectStateVersion: v};
}

/**
 * 근무 확정 가능 여부 — 신분 확인만 본다.
 *
 * @param {FirebaseFirestore.DocumentData | undefined} userData 근로자 users 문서
 * @param {FirebaseFirestore.DocumentData | undefined} review 이 사업장의 검토 문서
 * @return {SrvMatchingReadiness} 판정
 */
function srvResolveMatchingReadiness(
  userData: FirebaseFirestore.DocumentData | undefined,
  review: FirebaseFirestore.DocumentData | undefined
): SrvMatchingReadiness {
  const auto = srvResolveIdCardMatch(userData);

  const curIdV =
    ((userData ?? {})["idDocumentVersion"] as number | undefined) ?? 0;
  const manualDec =
    (review?.["idDecision"] as string | undefined) ?? REVIEW_NOT_REVIEWED;
  const rIdV =
    (review?.["reviewedIdDocumentVersion"] as number | undefined) ?? -1;
  const manualStale = manualDec !== REVIEW_NOT_REVIEWED && rIdV !== curIdV;
  const manualOk = manualDec === REVIEW_OK && !manualStale;

  const base = {
    autoMatchStatus: auto.status,
    autoMatchStale: auto.isStale,
    manualDecision: manualDec,
    manualStale,
  };

  // 신분증이 아예 없으면 볼 것도 없다 — 사람 검토가 남아 있어도 통과시키지
  // 않는다. 문서 삭제는 검토 버전을 바꾸지 않으므로 여기서 먼저 막는다.
  if (auto.status === DOC_MATCH_MISSING) {
    return {
      ...base, ready: false, state: MR_ID_MISSING,
      reason: "신분증이 등록되어 있지 않습니다.",
    };
  }

  // [DOC-RACE.6] 서버가 이 버전의 사진 객체를 아직 확인하지 못했거나(PENDING)
  //   없다고 확인했다(MISSING). 자동·수동 판정 모두 같은 객체를 근거로 하므로
  //   둘 다 막는다. 필드가 없는 예전 업로드는 예전과 같다.
  const objState = (userData ?? {})["idCardObjectState"];
  const objStateV = (userData ?? {})["idCardObjectStateVersion"];
  if ((objState === "PENDING" || objState === "MISSING") &&
      objStateV === curIdV) {
    return {
      ...base, ready: false, state: MR_ID_MISSING,
      reason: objState === "PENDING" ?
        "신분증 파일을 확인하고 있습니다. 잠시 후 다시 시도해주세요." :
        "신분증 파일을 찾을 수 없습니다. 신분증을 다시 등록해야 합니다.",
    };
  }

  // 자동 통과 — 판정이 현재 문서에 대한 것일 때만이다. 낡으면 resolver가
  // 이미 UNASSESSED로 돌려주므로 여기서 다시 버전을 보지 않는다.
  if (auto.status === DOC_MATCH_MATCHED) {
    return {...base, ready: true, state: MR_READY_AUTO, reason: null};
  }

  // 사람이 원본을 직접 본 결과는 자동 판정보다 강하다 — 불일치로 나왔더라도
  // 현재 문서를 확인한 REVIEWED_OK가 있으면 확정할 수 있다.
  if (manualOk) {
    return {...base, ready: true, state: MR_READY_MANUAL, reason: null};
  }

  if (auto.status === DOC_MATCH_MISMATCH) {
    return {
      ...base, ready: false, state: MR_ID_MISMATCH,
      reason: "등록된 신원정보와 신분증이 일치하지 않습니다. " +
        "지원자 상세에서 신분증을 확인해주세요.",
    };
  }
  if (auto.status === DOC_MATCH_OCR_UNCERTAIN) {
    return {
      ...base, ready: false, state: MR_ID_OCR_UNCERTAIN,
      reason: "신분증 정보를 자동으로 확인하지 못했습니다. " +
        "지원자 상세에서 신분증을 확인해주세요.",
    };
  }
  return {
    ...base, ready: false, state: MR_ID_UNASSESSED,
    reason: manualStale ?
      "신분증이 변경되어 다시 확인해야 합니다." :
      "신분증 확인이 필요합니다. 지원자 상세에서 확인해주세요.",
  };
}

/**
 * [INVITE-PARITY] 약속(확정·초대 수락)을 만들 때 남기는 **서류 판정 근거**.
 *
 *   관리자 확정과 초대 수락이 같은 함수로 만든다 — 두 경로가 다른 근거를
 *   남기면 "왜 통과됐나"를 물었을 때 답이 경로마다 달라진다.
 *
 *   자동 판정과 사람 검토를 **섞지 않는다**:
 *     AUTO   — 자동 정합성이 현재 문서에 MATCHED. 사람 검토자 필드는 null.
 *              (예전에는 검토 문서에 남아 있던 이전 사람 검토자를 함께
 *               기록했다 — 그 사람의 검토로 통과한 것이 아닌데도.)
 *     MANUAL — 사업장 검토가 현재 문서 버전에 OK. 자동 근거 필드는 null.
 *
 *   `reviewedBy` 는 검토 문서의 마지막 검토자다(신분증·통장 공용 필드).
 *   신분증 판정에 묶인 것은 `documentReviewedIdVersion` 이다.
 *
 * @param {string} businessId 사업장
 * @param {FirebaseFirestore.DocumentData|undefined} userData 근로자 문서(판정 시점)
 * @param {FirebaseFirestore.DocumentData|undefined} review 검토 문서(판정 시점)
 * @param {SrvMatchingReadiness} readiness 그 둘로 낸 판정(ready=true 여야 한다)
 * @return {Record<string, unknown>} 지원서에 기록할 필드
 */
function srvBuildMatchingProvenance(
  businessId: string,
  userData: FirebaseFirestore.DocumentData | undefined,
  review: FirebaseFirestore.DocumentData | undefined,
  readiness: SrvMatchingReadiness
): Record<string, unknown> {
  const u = userData ?? {};
  const r = review ?? {};
  const versions = srvDocumentVersionsOf(u);
  const manual = readiness.state === MR_READY_MANUAL;
  const auto = readiness.state === MR_READY_AUTO;
  return {
    documentReviewBusinessId: businessId,
    documentReviewIdVersion: versions.id,
    documentReviewBankbookVersion: versions.bankbook,
    documentReviewBankAccountVersion: versions.account,
    documentReviewBasis: manual ? "MANUAL" : auto ? "AUTO" : "NONE",
    documentReviewedBy: manual ? (r["reviewedBy"] ?? null) : null,
    documentReviewedAt: manual ? (r["reviewedAt"] ?? null) : null,
    documentReviewedIdVersion: manual ?
      (r["reviewedIdDocumentVersion"] ?? null) : null,
    matchingAutoEvidenceSource: auto ?
      (u["idCardMatchEvidenceSource"] ?? null) : null,
    matchingAutoEvaluatedIdVersion: auto ?
      (u["idCardMatchDocumentVersion"] ?? null) : null,
    matchingReadinessState: readiness.state,
    matchingAutoMatchStatus: readiness.autoMatchStatus,
  };
}

/**
 * [INVITE-PREACCEPT] 근로자 쪽에서 본 **초대 수락 준비 상태**.
 *
 *   판정은 새로 만들지 않는다 — `srvResolveMatchingReadiness` 가 답한다.
 *   여기서는 그 답을 **근로자가 할 수 있는 다음 행동**으로만 나눈다.
 *   (`reason` 문구는 관리자용이라 근로자에게 그대로 보여주면 안 된다:
 *    "지원자 상세에서 확인해주세요"는 근로자가 할 수 없는 일이다.)
 *
 *     READY             사업장 검토/자동 판정이 끝났다 → 수락할 수 있다
 *     DOCUMENT_REQUIRED 신분증이 등록되어 있지 않다 → 등록부터
 *     CONSENT_REQUIRED  이 초대에 V3 서류 열람 동의가 없다 → 동의하면
 *                       관리자가 검토할 수 있다(동의 전에는 검토 불가)
 *     REVIEW_PENDING    동의했다 → 사업장 확인을 기다린다
 *
 *   동의는 **이 지원서** 단위다(`srvApplicantReviewAccessBlock` 과 같은 축).
 *
 * @param {FirebaseFirestore.DocumentData} appData 초대 지원서
 * @param {FirebaseFirestore.DocumentData|undefined} userData 근로자 문서
 * @param {FirebaseFirestore.DocumentData|undefined} review 사업장 검토 문서
 * @return {string} 위 네 값 중 하나
 */
function srvInviteAcceptReadiness(
  appData: FirebaseFirestore.DocumentData,
  userData: FirebaseFirestore.DocumentData | undefined,
  review: FirebaseFirestore.DocumentData | undefined
): "READY" | "DOCUMENT_REQUIRED" | "CONSENT_REQUIRED" | "REVIEW_PENDING" {
  const r = srvResolveMatchingReadiness(userData, review);
  if (r.ready) return "READY";
  if (r.state === MR_ID_MISSING) return "DOCUMENT_REQUIRED";
  return srvConsentCoversApplicantReview(appData) ?
    "REVIEW_PENDING" : "CONSENT_REQUIRED";
}

/** 초대 단위 투영 결과 — 수락 tx 의 종료·정원 판정과 같은 기준이다. */
interface SrvInviteUnitProjection {
  /** available | full | closed(초대 효력 종료) | unknown */
  state: "available" | "full" | "closed" | "unknown";
  /** closed 일 때만: POSTING_DELETED | RECRUIT_ENDED */
  endedReason: string | null;
  /** 공개 지원 접수가 (자동으로) 끝났는가 — 초대 효력과 별개 사실 */
  publicIntakeClosed: boolean;
}

/**
 * [INVITE-CLOSURE-PROJECTION] 이미 발송된 초대 하나의 **지금** 상태 — 순수 판정.
 *
 *   근로자 목록(callableGetMyApplications)·관리자 날짜별 명단이 이 함수 하나로
 *   말한다. 판정은 수락 tx 와 같다:
 *     종료  = srvInviteRecruitClosureBlock (수동·삭제·비활성·사유 없음 …)
 *     정원  = 이 업무(wd) 정원 + 슬롯 합계 정원 (공고 합계·공고 FULL 아님)
 *   공개 지원 접수의 자동 마감은 `publicIntakeClosed` 로 **따로** 싣는다 —
 *   그것으로 초대를 `closed` 로 만들지 않는다.
 *
 * @param {Record<string, unknown>|undefined} toData 공고(없으면 삭제됨)
 * @param {Record<string, unknown>|undefined} slotData 슬롯
 * @param {string} wdId 이 초대의 업무
 * @return {SrvInviteUnitProjection} 투영
 */
function srvInviteUnitProjection(
  toData: Record<string, unknown> | undefined,
  slotData: Record<string, unknown> | undefined,
  wdId: string
): SrvInviteUnitProjection {
  const ended = srvInviteRecruitClosureBlock(toData, slotData, wdId);
  if (ended) {
    const deleted = !toData || toData["isDeleted"] === true;
    return {state: "closed", endedReason: deleted ? "POSTING_DELETED" : "RECRUIT_ENDED",
      publicIntakeClosed: true};
  }
  if (!slotData) return {state: "unknown", endedReason: null, publicIntakeClosed: false};
  const wds = (slotData["workDetails"] as Record<string, unknown>[] | undefined) ?? [];
  const wd = wds.find((x) => x["wdId"] === wdId);
  if (!wd) return {state: "unknown", endedReason: null, publicIntakeClosed: false};
  const publicIntakeClosed = toData?.["status"] === "CLOSED" ||
    slotData["status"] === "closed" || wd["closedAt"] != null;
  const req = (wd["requiredCount"] as number | undefined) ?? 0;
  // 카운터 누락은 getWorkDetailCount 가 던진다(DATA INVARIANT). 목록 전체를
  //   실패로 만들지 않고 이 초대만 UNKNOWN 으로 둔다 — 수락 tx 도 같은 자리에서 거절한다.
  let conf: number;
  try {
    conf = getWorkDetailCount(slotData, wd).confirmedCount;
  } catch (_) {
    return {state: "unknown", endedReason: null, publicIntakeClosed};
  }
  const slotReq = wds.reduce(
    (s, w) => s + ((w["requiredCount"] as number | undefined) ?? 0), 0);
  const slotConf = (slotData["confirmedCount"] as number | undefined) ?? 0;
  const full = (req > 0 && conf >= req) || (slotReq > 0 && slotConf >= slotReq);
  return {state: full ? "full" : "available", endedReason: null, publicIntakeClosed};
}

/**
 * [CROSS-DOMAIN-R5.3C.2] 한 근무 단위에 대한 **관계**를 찾는다.
 *
 * canonical business identity는 `{uid, toId, slotId, wdId}` tuple이다.
 * 문서 id는 저장 구현일 뿐이고, 실제로 writer마다 다르다:
 *
 *   직접 지원 → `{toId}_{slotId}_{workDetailId}_{uid}`  (composite: workType_start_end)
 *   초대·제안 → `{toId}_{slotId}_{wdId}_{uid}`
 *
 * 그래서 문서 id 하나로 중복을 보면 지나간다. DEV 실측으로 확인된 결함이다:
 * 같은 사람이 같은 업무에 Application 2건, `pendingCount 2` — 한 사람이
 * 두 번 세어졌다.
 *
 * id를 통일하는 migration은 하지 않는다. 기존 알림·계약·근태가 전부
 * 그 id를 참조하기 때문이다. 대신 **새 writer가 관계로 찾아** 이미 있는
 * 문서에 수렴하게 한다. legacy row도 이 조회로 잡힌다.
 *
 * @param {string} uid 근로자
 * @param {string} toId 공고
 * @param {string|undefined} slotId 근무일 슬롯(장기 공고는 없음)
 * @param {string|undefined} wdId 업무 canonical id
 * @param {string|undefined} excludeDocId 자기 자신으로 쓸 문서 id
 * @return {Promise<FirebaseFirestore.QueryDocumentSnapshot[]>} 같은 관계의 문서들
 */
async function srvFindRelationApplications(
  uid: string,
  toId: string,
  slotId: string | undefined,
  wdId: string | undefined,
  excludeDocId?: string
): Promise<FirebaseFirestore.QueryDocumentSnapshot[]> {
  // wdId가 없으면 근무 단위를 특정할 수 없다 — 관계로 묶지 않는다.
  //   같은 업무명(workType)만 보고 합치면 시간대가 다른 별개 근무가 하나로
  //   뭉쳐 정상 지원이 막힌다.
  if (!wdId) return [];
  let q: FirebaseFirestore.Query = db.collection("applications")
    .where("uid", "==", uid)
    .where("toId", "==", toId);
  if (slotId) q = q.where("slotId", "==", slotId);
  const snap = await q.limit(50).get();
  return snap.docs.filter(
    (d) => d.get("wdId") === wdId && d.id !== excludeDocId);
}

export function buildCompensationSnapshot(
  wd: Record<string, unknown> | undefined
): Record<string, unknown> {
  const out: Record<string, unknown> = {};
  if (!wd) return out;
  const bhw = wd["baseHourlyWage"];
  if (typeof bhw === "number" && bhw > 0) out.baseHourlyWage = bhw;
  // [CROSS-DOMAIN-R5.3C.1] 통상시급을 **누가 정했는지**까지 약속에 넣는다.
  //   값이 없는 것도 하나의 약속(자동계산에 맡김)이다. 이걸 적지 않으면
  //   나중에 공고에 추가된 수동값이 그 빈자리로 들어와 이미 확정된 사람의
  //   연장·야간 단가를 바꾼다.
  out.baseHourlyWageMode = srvResolveBaseHourlyWageMode(wd);
  const brk = wd["breakMinutes"];
  out.breakMinutes = typeof brk === "number" ? brk : 0;
  const nAp = wd["nightAllowanceApplied"];
  out.nightAllowanceApplied = typeof nAp === "boolean" ? nAp : true;
  const nIn = wd["nightIncluded"];
  out.nightIncluded = typeof nIn === "boolean" ? nIn : false;
  const tdt = wd["taxDeductionType"];
  if (typeof tdt === "string" && tdt.length > 0) out.taxDeductionType = tdt;
  // [R6.3] 지급일정도 근로자에게 가는 약속이다 — 수락 시점에 함께 얼린다.
  //   이 스냅샷을 쓰는 네 writer(지원·초대·대체근무 제안·확정 재배치)가
  //   모두 서버가 해상도한 workDetail 을 넘기므로 클라이언트 값은 끼지 않는다.
  const ps = srvReadPaySchedule(wd);
  if (ps) {
    out.payScheduleType = ps.t;
    if (ps.d !== undefined) out.payScheduleDay = ps.d;
    if (ps.tm !== undefined) out.payScheduleTime = ps.tm;
  }
  return out;
}

/**
 * 지원서에 기록할 서류 접근 동의 버전을 결정한다.
 *
 * [DS-08B.5] 기록 값은 "사용자가 실제로 본 고지 문구의 버전"이어야 한다.
 * [CONSENT-R4] 새 세대 단일 전환 — **추론 0**. 버전이 없으면 v1 으로 읽지 않고 거절한다.
 *   예전의 '버전 없음 + given=true → v1' 기록 규칙은 실사용자 0 전제에서 남길 cohort 가 없다.
 *   두 번째 인자는 호출 모양을 바꾸지 않으려고 남긴다(판정에 쓰지 않는다).
 *
 * @param {string | undefined} raw 클라이언트가 보낸 버전 문자열
 * @param {boolean} clientSentDocConsent 동의 전송 여부(판정에 쓰지 않음)
 * @return {string | null} 기록할 버전
 */
function resolveDocumentAccessConsentVersion(
  raw: string | undefined,
  clientSentDocConsent: boolean
): string | null {
  const rej = srvConsentVersionReject(raw, null);
  if (rej) {
    throw new HttpsError(rej.httpCode, rej.message,
      {code: rej.code, given: clientSentDocConsent === true});
  }
  return raw as string;
}

/**
 * [DOC-S1A.3] **약속을 만드는 writer** 전용 — 새 명시 동의만 받는다.
 *
 *   [CONSENT-R4]
 *   · given 이 true 가 아니면 판본을 보기 전에 거절한다(CONSENT_NOT_GIVEN). 동의 없는 요청이
 *     새 관계·동의를 만들지 않는다. 지원 경로도 이제 payload 의 given 을 그대로 넘긴다.
 *   · allowInviteCopy=true 는 '초대 화면'(초대 수락)이라는 뜻이다 — invite-v2 만 받는다.
 *     false(지원·재배치 명시 동의)는 v4 만 받는다. 은퇴·모르는·없는 판본은 정확한 code 로 거절.
 *   · 이 함수는 원동의 **승계**를 판정하지 않는다(재배치 INHERIT 는 별도 경로).
 *
 * @param {string|undefined} raw 클라이언트가 보낸 버전
 * @param {boolean} given 동의 여부
 * @param {boolean} allowInviteCopy 초대 화면이면 true
 * @return {string | null} 기록할 버전(거절이면 throw)
 */
function srvResolveCommitmentConsentVersion(
  raw: string | undefined, given: boolean, allowInviteCopy = false
): string | null {
  if (given !== true) {
    throw new HttpsError("invalid-argument",
      "서류 열람에 동의해야 진행할 수 있습니다.", {code: "CONSENT_NOT_GIVEN"});
  }
  const expected = allowInviteCopy ?
    NEW_REQUEST_CONSENT_VERSION_INVITE : NEW_REQUEST_CONSENT_VERSION_GENERAL;
  // 새 세대 판본인데 이 화면의 판본이 아니면 여기서 거절한다. 은퇴·모름·없음은
  //   아래 공용 resolver 가 정확한 code 로 거절한다(판정 순서: 동의 → 화면 → 판본).
  if (raw === NEW_REQUEST_CONSENT_VERSION_GENERAL ||
      raw === NEW_REQUEST_CONSENT_VERSION_INVITE) {
    const mis = srvConsentVersionReject(raw, expected);
    if (mis) throw new HttpsError(mis.httpCode, mis.message, {code: mis.code});
  }
  // 미지원·변조·은퇴·없는 버전 거절은 공용 규칙을 그대로 쓴다.
  return resolveDocumentAccessConsentVersion(raw, given);
}

// [PII-B4-R1] isDocumentAccessConsentV2 제거 — v2 한정 grant 분기가 없어졌다.

// [PII-B4-R1] calcPreConsentIdCardExpiryMs 제거 — 만들 grant가 없다.

/**
 * [CROSS-DOMAIN-R5.3B] 알림 문장에 쓸 근로자 이름.
 *
 * Application의 `applicantName`은 **일부 문서에 없다** — 지원 경로가 항상
 * 쓰지 않아서, 조회 경로들은 이미 users 배치 조회로 이 구멍을 메우고 있다.
 * 그런데 알림 문구는 `?? "근로자"` 하나로 끝냈다. `??`는 null만 걸러내므로
 * 빈 문자열이 그대로 통과했고, 실제로 이름이 통째로 빠진 문장이 나갔다:
 *
 *     "님이 '사무업무' 업무 제안을 거절했습니다"
 *
 * 없는 것은 없다고 다루고(빈 문자열도 없음이다), users에서 읽어 본 다음
 * 그것도 없을 때만 일반 명사로 떨어진다. 이름을 지어내지는 않는다.
 *
 * @param {FirebaseFirestore.DocumentData | null} appData 지원서 데이터
 * @param {string | undefined} uid 근로자 uid
 * @return {Promise<string>} 표시할 이름
 */
async function srvResolveApplicantName(
  appData: FirebaseFirestore.DocumentData | null,
  uid: string | undefined
): Promise<string> {
  const stored = (appData?.["applicantName"] as string | undefined)?.trim();
  if (stored) return stored;
  if (!uid) return "근로자";
  try {
    const u = await db.collection("users").doc(uid).get();
    const d = u.data() ?? {};
    // displayName 규칙과 같은 우선순위: koreanName → legalName → name
    const name = (
      (d["koreanName"] as string | undefined) ??
      (d["legalName"] as string | undefined) ??
      (d["name"] as string | undefined) ?? ""
    ).trim();
    if (name) return name;
  } catch (e) {
    console.warn("[applicantName] users 조회 실패:", e);
  }
  return "근로자";
}

/**
 * 이 사업장에서 이 사람의 personNo 를 보장한다. 있으면 그대로, 없으면 발급.
 *
 * 번호는 사업장 카운터를 트랜잭션으로 올려서 준다 — 동시에 두 명이 지원해도
 * 같은 번호가 나가지 않는다. 한 번 준 번호는 재사용하지 않는다:
 * 그 번호로 나간 급여·근태 파일이 이미 사업장 밖에 있다.
 *
 * @param {string} businessId 사업장
 * @param {string} uid 사람
 * @return {Promise<number>} 이 사업장에서의 번호
 */
async function srvEnsurePersonNo(
  businessId: string,
  uid: string,
): Promise<number> {
  const personRef = srvPersonRef(businessId, uid);
  const pre = await personRef.get();
  const preNo = pre.data()?.personNo as number | undefined;
  if (typeof preNo === "number") return preNo;

  const counterRef = db.collection("businesses").doc(businessId)
    .collection("counters").doc("personNo");
  return db.runTransaction(async (tx) => {
    const snap = await tx.get(personRef);
    const existing = snap.data()?.personNo as number | undefined;
    if (typeof existing === "number") return existing;
    const cSnap = await tx.get(counterRef);
    const next = ((cSnap.data()?.next as number | undefined) ?? 0) + 1;
    tx.set(counterRef, {next}, {merge: true});
    tx.set(personRef, {
      uid,
      businessId,
      personNo: next,
      assignedAt: admin.firestore.FieldValue.serverTimestamp(),
    });
    return next;
  });
}

/**
 * 관계가 생긴 직후 번호를 붙인다. 실패해도 관계 생성은 되돌리지 않는다 —
 * 번호는 사람이 읽기 위한 것이고, 조회 경로(callableGetUsersBatch)가
 * 없으면 그때 채운다.
 *
 * @param {string} businessId 사업장
 * @param {string} uid 사람
 * @return {Promise<void>} 없음
 */
async function srvIssuePersonNoBestEffort(
  businessId: string,
  uid: string,
): Promise<void> {
  try {
    await srvEnsurePersonNo(businessId, uid);
  } catch (e) {
    console.warn(`[personNo] 발급 실패 biz=${businessId}: ${String(e)}`);
  }
}

/**
 * [CROSS-DOMAIN-R5.3C.1] 그 해의 법정 최저임금을 읽는다 (Firestore 설정 우선).
 *
 * 급여 확정 경로가 쓰는 것과 **같은 출처·같은 우선순위**다. 제안 시점에
 * 다른 기준으로 검증하면 "제안은 통과했는데 급여는 거부"가 다시 생긴다.
 *
 * [MW-52] 기준 선택이 바뀌었다(아래 연도별 기준 선택 helper). 그 연도 문서 값(고시값보다
 *   낮으면 고시값) → 그 연도 내장 고시값 → 둘 다 없거나 문서 값이 손상이면 확인 불가로 거절한다.
 *   급여 확정 경로는 아직 옛 선택(가장 최근 내장 연도 대체)이라 위 '같은 우선순위' 문장은
 *   그 정합 전까지 사실이 아니다(.52 미포함 경로 · 별도 결정).
 *
 * @param {number} year 근무 연도(KST)
 * @return {Promise<number>} 시간당 최저임금
 */
async function srvLoadMinimumWage(year: number): Promise<number> {
  // [MW-52] 그 연도 값만 쓴다 — 없거나 손상되면 '확인 불가'로 거절한다(이전: 가장 최근 내장 연도로 조용히 통과).
  const cfgSnap = await db.collection("settings").doc("wage_config").get();
  const r = srvMinWageFromCfg52(year, cfgSnap.data() ?? {});
  if (r.wage === null) throw srvMinWageUnavailableError52(year, r.reason);
  return r.wage;
}
/**
 * [B5 · 12-07 invalid] 지원서에 저장된 약속(startTime/endTime · 없으면 보상 snapshot)이 시작 == 종료면 거절한다.
 *   승인(APPROVE)·확정(CONFIRM)·초대 수락(INVITE_ACCEPT)이 srvAssertAppPromiseMinWageInTx52 를 거쳐 함께 지난다.
 * @param {FirebaseFirestore.DocumentData} app 지원서 데이터
 * @param {string} kind APPROVE · CONFIRM · INVITE_ACCEPT
 */
function srvAssertAppPromiseShiftValid(app: FirebaseFirestore.DocumentData, kind: string): void {
  const snap = (app && app.compensationSnapshot) ?? {};
  if (!srvIsScheduledShiftEqual(app?.startTime ?? snap.startTime, app?.endTime ?? snap.endTime)) return;
  throw new HttpsError("failed-precondition",
    kind === "INVITE_ACCEPT" ?
      "이 근무의 시작·종료 시간이 같아 초대를 수락할 수 없습니다. 사업장에 근무 시간 확인을 요청해 주세요." :
      "이 지원의 시작·종료 시간이 같아 확정하지 않았습니다. 업무 시간을 고친 뒤 새로 지원·초대를 받아 주세요.",
    {code: SRV_SHIFT_TIME_INVALID, kind});
}
// 새 확정 약속(초대 수락·지원 승인·지원 확정) — 지원서에 저장된 약속 금액을 근무일 연도 기준으로 다시 본다.
//   [SRV75] 처음 옮길 때는 초대 수락 하나였다. [SERVER-MERGE-1] 승인(APPROVE)·확정(CONFIRM) 호출 자리도 DEV .75 배포판대로 넣었다.
async function srvAssertAppPromiseMinWageInTx52(
  tx: FirebaseFirestore.Transaction, app: FirebaseFirestore.DocumentData, kind: string
): Promise<void> {
  // [B5 · 12-07 invalid] 새 확정 약속(승인·확정·초대 수락)의 공통 관문 — 시작 == 종료 약속은 확정하지 않는다.
  //   옛 지원서·초대가 그 시각을 담고 있어도 다시 확정되지 않게 한다(역사 문서는 바꾸지 않는다 · 거절만). 금액·근무일 유무와 무관하게 먼저 본다.
  srvAssertAppPromiseShiftValid(app, kind);
  const wd = app && app.workDate;
  if (!wd || typeof wd.toMillis !== "function") return;
  const snap = app.compensationSnapshot ?? {};
  const w = {wageType: app.wageType ?? snap.wageType, wage: app.wage ?? snap.wage, workType: app.selectedWorkType ?? null,
    startTime: app.startTime ?? snap.startTime, endTime: app.endTime ?? snap.endTime, breakMinutes: snap.breakMinutes ?? app.breakMinutes ?? 0};
  if (w.wage === undefined || w.wage === null || !w.wageType) return; // 금액 없는 옛 기록 — 기존 동작(이 경로에서 새로 막지 않는다)
  const cfg = (await tx.get(db.collection("settings").doc("wage_config"))).data() ?? {};
  const v = srvMinWageSlotViolations52(cfg, [{dateMs: wd.toMillis(), wd: w}]);
  if (!v.length) return;
  const tail = kind === "INVITE_ACCEPT" ?
    " 근무일 기준 최저임금에 못 미치는 초대라 수락할 수 없습니다. 사업장에 조건 수정이나 새 초대를 요청해 주세요." :
    " 근무일 기준 최저임금에 못 미쳐 확정하지 않았습니다. 업무 임금을 고친 뒤 새로 지원·초대를 받아 주세요.";
  throw new HttpsError("failed-precondition", v[0].reason + tail, {code: "MIN_WAGE_BELOW", items: v, kind});
}

/**
 * transaction 안에서 쓰는 reader — 읽은 문서가 **read-set 에 들어간다.**
 * 그래서 commit 사이에 그 문서가 바뀌면 transaction 이 재시도된다.
 * @param {FirebaseFirestore.Transaction} tx 대상 transaction
 * @return {PostingReadinessReader} transaction 기반 reader
 */
function txReadinessReader(
  tx: FirebaseFirestore.Transaction
): PostingReadinessReader {
  return {
    getDoc: (ref) => tx.get(ref),
    getQuery: (q) => tx.get(q),
  };
}

/**
 * [R7-PAYROLL-POLICY.4] **새 약속을 만드는 writer** 가 쓰는 fail-closed gate.
 *
 *   관리자에게는 무엇을 해야 하는지 말한다 — generic internal error 로
 *   덮지 않는다. 근로자가 호출자인 경로(초대 수락 등)는 이 함수를 쓰지 않고
 *   고용주 설정 내부를 감춘 문구를 따로 쓴다.
 *
 * @param {FirebaseFirestore.DocumentData | undefined} bizData 사업장 문서
 * @return {void} 미확인이면 throw
 */
function srvAssertAttendancePolicyConfirmed(
  bizData: FirebaseFirestore.DocumentData | undefined
): void {
  const reason = srvAttendancePolicyBlock(bizData);
  if (!reason) return;
  throw new HttpsError(
    "failed-precondition",
    "POSTING_NOT_READY:" + reason + " " + postingNotReadyMessage(reason),
    {reason}
  );
}

/**
 * [R7-PAYROLL-POLICY.4A] 이 약속의 근태 기준이 **사업장이 확인한 기준**인가.
 *
 *   `.4` 는 두 가지를 각각 닫았다 — 지원서가 지원 시점 기준을 들고 있고,
 *   사업장이 **현재** 기준을 확인한다. 그런데 그 둘이 다를 수 있다:
 *
 *     T1 기준 A, 확인 없음 · 기존 열린 공고
 *     T2 근로자 지원 → snapshot A
 *     T3 사업장이 B 로 변경 · T4 B 를 확인
 *     T5 관리자가 확정  → 약속은 A 인데 확인 증거는 B 뿐이다
 *
 *   그러면 확정된 약속 A 의 책임 chain 이 끊긴다. A 를 B 로 덮는 것
 *   (지원조건 소급변경)도, B 의 확인을 A 의 확인으로 간주하는 것(증거 위조)도
 *   금지다. 필요한 것은 **A 자체가 확인됐다는 증명**이다.
 *
 *   두 경로로 증명된다:
 *     ① 지원서에 그 기준에 대한 사업장 확인 기록이 붙어 있다.
 *        초대·대체근무 제안은 **관리자가 능동적으로 그 조건을 제시한 행위**
 *        이므로 보내는 시점에 기록된다.
 *     ② 지원서의 기준이 사업장이 지금 확인한 기준과 같다.
 *        직접 지원의 정상 경로가 여기다 — 별도 기록을 또 요구하지 않는다.
 *
 *   둘 다 아니면 관리자가 그 지원서의 기준을 명시적으로 확인해야 한다
 *   (`callableAcknowledgeApplicationPolicy`).
 *
 * @param {FirebaseFirestore.DocumentData | undefined} appData 지원서 문서
 * @param {FirebaseFirestore.DocumentData | undefined} bizData 사업장 문서
 * @return {string | null} 막힌 이유 코드, 증명되면 null
 */
function srvApplicationPolicyOwnership(
  appData: FirebaseFirestore.DocumentData | undefined,
  bizData: FirebaseFirestore.DocumentData | undefined
): string | null {
  const snap = appData?.["attendancePolicySnapshot"];
  if (snap == null || typeof snap !== "object") {
    // 기준이 고정되지 않은 지원서(이 제도 이전)는 사업장 현재 기준으로
    //   돌아간다 — 그 기준이 확인됐는지를 본다. 호출자가 snapshot 을
    //   채우는 책임을 함께 가진다.
    return srvAttendancePolicyBlock(bizData);
  }
  const snapRules = snap as Record<string, unknown>;
  // ① 지원서별 확인 기록
  if (srvPolicyEvidenceCovers(
    appData?.["attendancePolicyAcknowledgement"],
    snapRules, "acknowledgedAt", "acknowledgedBy")) {
    return null;
  }
  // ② 사업장이 지금 확인한 기준과 같다
  if (srvPolicyEvidenceCovers(
    bizData?.["attendancePolicyConfirmation"],
    snapRules, "confirmedAt", "confirmedBy")) {
    return null;
  }
  return "APPLICATION_POLICY_NOT_ACKNOWLEDGED";
}

/**
 * [R7-PAYROLL-POLICY.4A] 관리자가 **그 조건을 제시하는 순간** 남기는 확인 기록.
 *
 *   초대·대체근무 제안은 관리자가 능동적으로 새 근로조건을 제시하는
 *   writer 다. 그 행위 자체가 "이 기준을 이 약속의 기준으로 채택한다" 이므로
 *   같은 트랜잭션에 기록한다. 그래야 근로자가 나중에 수락할 때 사업장이
 *   그 사이 기준을 바꿨더라도 약속의 책임 chain 이 끊기지 않는다.
 *
 *   snapshot 과 같은 숫자를 다시 적는다 — 중복이 아니라 **무엇을 확인했는지**
 *   가 기록의 내용이다. 값이 바뀌면 기록이 저절로 낡는다.
 *
 * @param {Record<string, unknown> | null} policySnapshot 같은 시점 snapshot
 * @param {string} actorUid 제시한 관리자
 * @return {Record<string, unknown> | null} 확인 기록. snapshot 이 없으면 null
 */
function srvBuildPolicyAcknowledgement(
  policySnapshot: Record<string, unknown> | null,
  actorUid: string
): Record<string, unknown> | null {
  if (policySnapshot == null) return null;
  const out: Record<string, unknown> = {};
  for (const k of ATTENDANCE_POLICY_MATERIAL_FIELDS) {
    out[k] = policySnapshot[k];
  }
  out["acknowledgedAt"] = admin.firestore.FieldValue.serverTimestamp();
  out["acknowledgedBy"] = actorUid;
  // [R7-PAYROLL-POLICY.4B] 이 기록을 만든 사람이 **사업장 측**이라는 사실.
  //   이 writer 들은 호출 전에 `srvAssertBusinessPolicyActor` 로 그것을
  //   검증한다 — 검증 없이 이 값을 적는 경로를 만들지 않는다.
  out["actorRole"] = POLICY_ACTOR_BUSINESS_ADMIN;
  return out;
}

/**
 * [R7-PAYROLL-POLICY.3] 확정 시점의 근태·급여 기준 snapshot.
 *
 *   사업장이 정책을 결정하고, ALfit 은 그 정책을 **확정 시점에 고정**한다.
 *   `지원 = 관심 / 확정 = 약속` 이므로 근태 기준도 약속의 일부다.
 *
 *   이전에는 출퇴근이 `businesses.attendanceRules` 를 **live** 로 읽었다.
 *   그래서 확정 뒤 사업장이 설정을 바꾸면 **이미 약속된 근무의 급여 계산
 *   기준이 소급해서 달라졌다.** 임금·시간·업무를 공고 수정으로 소급 변경하지
 *   않는 기존 원칙에서 근태 기준만 빠져 있었다.
 *
 *   snapshot 은 **서버가 사업장 문서를 읽어** 만든다 — 클라이언트가 보낸
 *   정책값을 쓰지 않는다. 확정 트랜잭션의 read-set 에 사업장 문서가 들어 있어
 *   그 사이 정책이 바뀌면 트랜잭션이 재시도되므로 어느 시점의 값인지가
 *   결정적이다.
 *
 *   이 함수는 **반올림 계산을 하지 않는다.** 숫자를 그대로 복사할 뿐이다.
 *
 * @param {FirebaseFirestore.DocumentData | undefined} bizData 사업장 문서
 * @return {Record<string, unknown> | null} snapshot. 규칙이 없으면 null
 */
function srvBuildAttendancePolicySnapshot(
  bizData: FirebaseFirestore.DocumentData | undefined
): Record<string, unknown> | null {
  const raw = bizData?.["attendanceRules"];
  if (raw == null || typeof raw !== "object") return null;
  const r = raw as Record<string, unknown>;
  const out: Record<string, unknown> = {};
  // [R7-PAYROLL-POLICY.4] 급여에 영향하는 숫자 목록·기본값은 **한 벌**이다.
  //   확인 판정(`srvAttendancePolicyBlock`)이 보는 것과 같은 것을 복사한다.
  for (const k of ATTENDANCE_POLICY_MATERIAL_FIELDS) {
    out[k] = srvAttendancePolicyValue(r, k);
  }
  // 이 정책이 사업장이 고른 것인지 ALfit 기본값인지 — 책임 귀속의 근거다.
  out["policySource"] = typeof r["policySource"] === "string" ?
    r["policySource"] : "legacy";
  out["capturedAt"] = admin.firestore.FieldValue.serverTimestamp();
  return out;
}

// ═══════════════════════════════════════════════════════════════════════════
// [SYSTEM-INTEGRATION-R2.3] 초대 받을 지역 — canonical region identity
//
//   lib/utils/region_key.dart와 **같은 규칙**을 구현한다.
//   region_key_contract_test.dart가 두 구현을 대조해 고정한다.
//
//   왜 city 문자열 비교를 쓰지 않는가:
//     lib/data/korean_regions.dart 상단이 이미 경고한다 —
//       중구 : 서울·부산·대구·인천·대전·울산 (6개)
//       동구 : 부산·대구·인천·전남광주·대전·울산 (6개)
//     기존 후보 조회는 `worker_availability.city == businesses.city`였으므로
//     서울 중구 사람이 부산 중구 근무의 후보가 됐다.
// ═══════════════════════════════════════════════════════════════════════════

/** key 구분자 — 시/도·시군구 이름에 등장할 수 없는 문자. */
const REGION_KEY_SEP = "|";

/** 축약형 시/도 → canonical. 모르면 입력 그대로. */
const PROVINCE_ALIASES: Record<string, string> = {
  "서울": "서울특별시", "서울시": "서울특별시",
  "부산": "부산광역시", "부산시": "부산광역시",
  "대구": "대구광역시", "대구시": "대구광역시",
  "인천": "인천광역시", "인천시": "인천광역시",
  "대전": "대전광역시", "대전시": "대전광역시",
  "울산": "울산광역시", "울산시": "울산광역시",
  "세종": "세종특별자치시", "세종시": "세종특별자치시",
  "경기": "경기도",
  "강원": "강원특별자치도", "강원도": "강원특별자치도",
  "충북": "충청북도", "충남": "충청남도",
  "전북": "전북특별자치도", "전라북도": "전북특별자치도",
  "경북": "경상북도", "경남": "경상남도",
  "제주": "제주특별자치도", "제주도": "제주특별자치도",
  "광주": "전남광주통합특별시", "광주광역시": "전남광주통합특별시",
  "전남": "전남광주통합특별시", "전라남도": "전남광주통합특별시",
};

/**
 * 시/도 → 시/군/구. lib/data/korean_regions.dart와 같은 데이터다.
 * (2026.7.1 전남광주통합특별시 반영 — 16개 시/도, 229개 시/군/구)
 */
const KOREAN_CITIES_BY_PROVINCE: Record<string, string[]> = {
  "서울특별시": [
    "강남구", "강동구", "강북구", "강서구", "관악구", "광진구", "구로구", "금천구", "노원구", "도봉구",
    "동대문구", "동작구", "마포구", "서대문구", "서초구", "성동구", "성북구", "송파구", "양천구", "영등포구",
    "용산구", "은평구", "종로구", "중구", "중랑구",
  ],
  "부산광역시": [
    "강서구", "금정구", "기장군", "남구", "동구", "동래구", "부산진구", "북구", "사상구", "사하구", "서구",
    "수영구", "연제구", "영도구", "중구", "해운대구",
  ],
  "대구광역시": [
    "군위군", "남구", "달서구", "달성군", "동구", "북구", "서구", "수성구", "중구",
  ],
  "인천광역시": [
    "강화군", "계양구", "남동구", "동구", "미추홀구", "부평구", "서구", "연수구", "옹진군", "중구",
  ],
  "전남광주통합특별시": [
    "강진군", "고흥군", "곡성군", "광산구", "광양시", "구례군", "나주시", "남구", "담양군", "동구", "목포시",
    "무안군", "보성군", "북구", "서구", "순천시", "신안군", "여수시", "영광군", "영암군", "완도군", "장성군",
    "장흥군", "진도군", "함평군", "해남군", "화순군",
  ],
  "대전광역시": [
    "대덕구", "동구", "서구", "유성구", "중구",
  ],
  "울산광역시": [
    "남구", "동구", "북구", "울주군", "중구",
  ],
  "세종특별자치시": [
    "세종특별자치시",
  ],
  "경기도": [
    "가평군", "고양시", "과천시", "광명시", "광주시", "구리시", "군포시", "김포시", "남양주시", "동두천시",
    "부천시", "성남시", "수원시", "시흥시", "안산시", "안성시", "안양시", "양주시", "양평군", "여주시",
    "연천군", "오산시", "용인시", "의왕시", "의정부시", "이천시", "파주시", "평택시", "포천시", "하남시",
    "화성시",
  ],
  "강원특별자치도": [
    "강릉시", "고성군", "동해시", "삼척시", "속초시", "양구군", "양양군", "영월군", "원주시", "인제군",
    "정선군", "철원군", "춘천시", "태백시", "평창군", "홍천군", "화천군", "횡성군",
  ],
  "충청북도": [
    "괴산군", "단양군", "보은군", "영동군", "옥천군", "음성군", "제천시", "증평군", "진천군", "청주시",
    "충주시",
  ],
  "충청남도": [
    "계룡시", "공주시", "금산군", "논산시", "당진시", "보령시", "부여군", "서산시", "서천군", "아산시",
    "예산군", "천안시", "청양군", "태안군", "홍성군",
  ],
  "전북특별자치도": [
    "고창군", "군산시", "김제시", "남원시", "무주군", "부안군", "순창군", "완주군", "익산시", "임실군",
    "장수군", "전주시", "정읍시", "진안군",
  ],
  "경상북도": [
    "경산시", "경주시", "고령군", "구미시", "김천시", "문경시", "봉화군", "상주시", "성주군", "안동시",
    "영덕군", "영양군", "영주시", "영천시", "예천군", "울릉군", "울진군", "의성군", "청도군", "청송군",
    "칠곡군", "포항시",
  ],
  "경상남도": [
    "거제시", "거창군", "고성군", "김해시", "남해군", "밀양시", "사천시", "산청군", "양산시", "의령군",
    "진주시", "창녕군", "창원시", "통영시", "하동군", "함안군", "함양군", "합천군",
  ],
  "제주특별자치도": [
    "서귀포시", "제주시",
  ],
};

/**
 * 축약형 시/도 표기를 canonical 이름으로 편다. 모르면 입력 그대로.
 * @param {string} raw 사용자/주소에서 온 시/도 표기
 * @return {string} canonical 시/도 이름
 */
function srvCanonicalProvince(raw: string): string {
  const t = (raw ?? "").trim();
  if (t.length === 0) return t;
  if (t in KOREAN_CITIES_BY_PROVINCE) return t;
  return PROVINCE_ALIASES[t] ?? t;
}

/**
 * 이 시/군/구가 속한 시/도 — **유일할 때만** 반환한다.
 * 중구·동구처럼 여러 시/도에 같은 이름이 있으면 null (특정 불가).
 * @param {string} city 시/군/구 이름
 * @return {string | null} 유일한 시/도, 없거나 모호하면 null
 */
function srvProvinceOfCity(city: string): string | null {
  const t = (city ?? "").trim();
  if (t.length === 0) return null;
  let found: string | null = null;
  for (const [p, cities] of Object.entries(KOREAN_CITIES_BY_PROVINCE)) {
    if (!cities.includes(t)) continue;
    if (found !== null) return null; // 동명 — 추측하지 않는다
    found = p;
  }
  if (found === null && t in KOREAN_CITIES_BY_PROVINCE) return t; // 세종
  return found;
}

/**
 * [R2.3 CLOSURE §8] 사업장이 저장한 시/군/구 표기를 canonical 단위로 맞춘다.
 *
 *   Daum 주소검색의 `sigungu`는 구가 있는 시에서 `"수원시 팔달구"`를 돌려주고,
 *   `parseAddressCity` 폴백은 `"수원시"`를 돌려준다. 같은 사업장이 저장 경로에
 *   따라 다른 값을 갖는다는 뜻이고, 지원자 피커는 항상 `"수원시"`만 만든다.
 *   정규화하지 않으면 `경기도|수원시 팔달구` 키가 만들어져 **영원히 매칭되지
 *   않는다**.
 *
 *   문자열을 추측해서 자르지 않는다. canonical 표(KOREAN_CITIES_BY_PROVINCE)에
 *   있는 값이 나올 때까지 뒤 토큰을 떼며, 끝내 없으면 null(UNKNOWN)이다.
 *
 * @param {string} province canonical 시/도
 * @param {string} rawCity 저장된 시/군/구 표기
 * @return {string | null} canonical 시/군/구, 특정 불가 시 null
 */
function srvNormalizeCity(province: string, rawCity: string): string | null {
  const c = (rawCity ?? "").trim().replace(/\s+/g, " ");
  const cities = KOREAN_CITIES_BY_PROVINCE[province];
  if (cities === undefined) return null; // 모르는 시/도
  // [R2.3 FINAL §5] 시/군/구 단계가 없는 시/도는 시/도 자체가 선택 단위다.
  //   이름으로 판단하지 않는다. 표에서 그 시/도의 시/군/구가 **자기 자신 하나뿐**
  //   이라는 사실로 판단한다 — 세종특별자치시가 그렇게 저장돼 있고,
  //   HomeRegionPickerSheet도 같은 지역을 같은 값으로 만든다.
  //   가짜 하위 지역을 만들지 않는다.
  if (cities.length === 1 && cities[0] === province) return province;
  if (c.length === 0) return null;
  if (cities.includes(c)) return c;
  const tokens = c.split(" ");
  for (let n = tokens.length - 1; n >= 1; n--) {
    const cand = tokens.slice(0, n).join(" ");
    if (cities.includes(cand)) return cand;
  }
  return null;
}

/**
 * canonical region key `"<시/도>|<시군구>"`.
 * 특정할 수 없으면 null — UNKNOWN은 매칭이 아니다.
 * @param {string | null} [province] 시/도 (없으면 city로 유추)
 * @param {string | null} [city] 시/군/구
 * @return {string | null} region key, 특정 불가 시 null
 */
function srvRegionKeyOf(
  province?: string | null, city?: string | null
): string | null {
  const raw = (city ?? "").trim().replace(/\s+/g, " ");
  if (raw.length === 0) return null;
  const p = srvCanonicalProvince((province ?? "").trim());
  if (p.length > 0) {
    const c = srvNormalizeCity(p, raw);
    if (c === null) return null;
    return `${p}${REGION_KEY_SEP}${c}`;
  }
  // province가 없으면 뒤 토큰을 떼며 유추한다 — 유일할 때만.
  const tokens = raw.split(" ");
  for (let n = tokens.length; n >= 1; n--) {
    const cand = tokens.slice(0, n).join(" ");
    const inferred = srvProvinceOfCity(cand);
    if (inferred !== null) return `${inferred}${REGION_KEY_SEP}${cand}`;
  }
  return null;
}


/**
 * [R2.3 §4] 이 근무의 **실제 근무 장소** region key.
 *
 *   §4가 요구한 대로 먼저 확인했다: TO / slot / workDetail 어디에도 근무 장소
 *   필드가 없다. 공고가 사업장과 다른 주소를 가질 수 있는 구조 자체가 없으므로,
 *   근무 장소의 source of truth는 `businesses/{id}`다.
 *   posting-level work location이 생기면 이 함수 한 곳만 바꾸면 된다.
 *
 *   `businesses`는 city/district만 저장하고 province는 저장하지 않으므로
 *   address 문자열에서 시/도를 읽고, 없으면 city로 유추한다(유일할 때만).
 *
 * @param {Record<string, unknown>} bizData businesses 문서 데이터
 * @return {string | null} 근무 지역 key, 특정 불가 시 null
 */
function srvWorkRegionKeyOfBusiness(
  bizData: Record<string, unknown>
): string | null {
  const city = (bizData["city"] as string | undefined)?.trim() ?? "";
  const address = (bizData["address"] as string | undefined) ?? "";
  // 주소 첫 토큰이 시/도면 그것을 쓴다 — 유추보다 정확하다.
  const head = address.trim().split(/\s+/)[0] ?? "";
  const fromAddress = head.length > 0 ? srvCanonicalProvince(head) : "";
  const province =
    (fromAddress in KOREAN_CITIES_BY_PROVINCE) ? fromAddress : "";

  // [R2.3 FINAL §6] 시/군/구 단계가 없는 시/도는 저장된 city를 쓸 수 없다.
  //
  //   세종 사업장 주소 "세종특별자치시 한누리대로 2130"에 대해
  //   Daum의 sigungu는 비어 있고, `parseAddressCity` 폴백은 시/도를 건너뛴 뒤
  //   `parts[1]` 즉 **"한누리대로"**(도로명)를 city로 저장한다. 실측 확인.
  //   그 값으로는 어떤 지역도 특정할 수 없어 세종 사업장은 후보 조회 자체가
  //   불가능했다(WORK_REGION_UNRESOLVED).
  //
  //   이 시/도의 선택 단위는 시/도 자신이므로 저장된 city를 무시하고 시/도로
  //   키를 만든다 — 지원자 피커가 만드는 값과 정확히 같아진다.
  const provCities = KOREAN_CITIES_BY_PROVINCE[province] ?? [];
  if (province.length > 0 &&
      provCities.length === 1 && provCities[0] === province) {
    return srvRegionKeyOf(province, province);
  }

  if (city.length === 0) return null;
  return srvRegionKeyOf(province, city);
}

/**
 * [R7-APPLICATION-LIFECYCLE.1E.1] 이 활성화가 쓸 세대.
 *
 *   문서가 없으면 0(첫 활성화), 있으면 이전 값 + 1. **읽은 snapshot 에서
 *   계산한다** — `increment(1)` 이 아니다. 그래야 contention 으로 transaction
 *   이 재실행돼도 같은 snapshot 에서 같은 값이 나오고, 알림 id 도 같다.
 *
 *   세대를 올리는 주인은 관계를 되살리는 네 writer 뿐이다(재지원·재초대·
 *   재제안·확정재배치). 클라이언트는 이 필드를 쓸 수 없다(rules 는 create 를
 *   막고, 본인 취소 경로는 `hasOnly` 로 필드 집합을 고정한다).
 *
 * @param {FirebaseFirestore.DocumentSnapshot | null | undefined} snap
 *   같은 transaction 에서 읽은 관계 문서
 * @return {number} 이번 활성화의 세대
 */
function srvNextActivationGeneration(
  snap: FirebaseFirestore.DocumentSnapshot | null | undefined
): number {
  return agNextActivationGeneration(snap as unknown as {
    exists: boolean; data(): {activationGeneration?: unknown} | undefined;
  } | null | undefined);
}

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  srvResolveCanonicalWageType,
  srvResolveIdCardMatch,
  srvMissingApplicantPayoutRegistration,
  srvPayoutRegistrationMessage,
  ONB_MISSING_TAX_IDENTITY,
  ONB_TAX_DOCUMENT_MISMATCH,
  srvTaxIdentityGateMessage,
  srvProbeLegacyIdCardObject,
  srvWithLegacyIdCardObject,
  srvResolveMatchingReadiness,
  srvBuildMatchingProvenance,
  srvInviteAcceptReadiness,
  srvInviteUnitProjection,
  srvFindRelationApplications,
  srvResolveCommitmentConsentVersion,
  srvResolveApplicantName,
  srvIssuePersonNoBestEffort,
  srvLoadMinimumWage,
  srvAssertAppPromiseMinWageInTx52,
  txReadinessReader,
  srvAssertAttendancePolicyConfirmed,
  srvApplicationPolicyOwnership,
  srvBuildPolicyAcknowledgement,
  srvBuildAttendancePolicySnapshot,
  REGION_KEY_SEP,
  srvRegionKeyOf,
  srvWorkRegionKeyOfBusiness,
  srvNextActivationGeneration,
};
