// wage/tax_identity.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {HttpsError} from "firebase-functions/v2/https";
import * as admin from "firebase-admin";
import * as crypto from "crypto";
import {srvInviteReviewWindowOpen} from "../common/application";
import {
  srvAssertWageAuthority,
  srvIsCurrentSubAdminOf,
  requireAuth,
  isSuperAdmin as srvIsSuperAdmin,
  srvBizRelationOf,
} from "../common/guard";
import {onCall} from "../common/callable";
import {
  DOCUMENT_ACCESS_CONSENT_INVITE_V2,
  DOCUMENT_ACCESS_CONSENT_V4,
  ID_CARD_ACCESS_WINDOW_MS,
  SUPPORTED_DOCUMENT_ACCESS_CONSENT_VERSIONS,
  srvConsentCoversApplicantReview,
} from "../common/consent";
import {
  BIZ_DOC_REVIEW_COL,
  srvBizReviewId,
  srvDocumentVersionsOf,
} from "../common/documents";
import {db} from "../common/firebase";
import {ACTUAL_WORK_STATUSES, APPLICANT_REVIEW_STATUSES} from "../common/statuses";
import {
  IDENTITY_BASIS_FOREIGN,
  TAX_ID_COL,
  TAX_ID_UNAVAILABLE_MSG,
  srvIsForeignIdentity,
  srvIsTaxIdentityCollectionEnabled,
  srvTaxSecretsOrThrow,
} from "../common/tax_identity";
import {srvKstDateNum, kstDayStartMs} from "../common/kst";
const TAX_ID_AUDIT_COL = "taxIdentityAuditLogs";

const TAX_ID_TYPE_KOREAN = "KOREAN_RRN";

const TAX_ID_SOURCE_ONBOARDING = "WORKER_DOCUMENT_ONBOARDING";
// [ALFIT-AUTH-KAKAO-ONBOARDING.1] 옛 "FOREIGN_SIGNUP" 출처 writer(callableFinalizeForeignIdentity)는
//   닫혔다. 저장된 옛 값은 그대로 읽힌다(이 상수로 비교하는 reader 0).
/**
 * [PII-B4-R1.4.1 §15] 수집이 꺼져 있던 때 가입한 외국인이 뒤늦게 등록한 경우.
 *
 *   가입 경로와 구분해 둔다 — 같은 값이라도 "언제 확보했는가"가 다르고,
 *   나중에 이 모집단만 따로 봐야 할 일이 생긴다.
 */
const TAX_ID_SOURCE_FOREIGN_RECOVERY = "FOREIGN_RECOVERY";

/**
 * 저장된 식별번호를 복호화한다. 서버 전용 — 응답에 담을 때는 호출부가
 * 권한·목적·현재 버전을 모두 확인한 뒤여야 한다(§39·§48).
 *
 * @param {string} stored `iv:tag:ciphertext`
 * @return {string} 평문 13자리
 */
function srvDecryptTaxIdentifier(stored: string): string {
  const {key} = srvTaxSecretsOrThrow();
  const parts = (stored ?? "").split(":");
  if (parts.length !== 3) {
    throw new HttpsError("failed-precondition", TAX_ID_UNAVAILABLE_MSG);
  }
  try {
    const d = crypto.createDecipheriv(
      "aes-256-gcm", key, Buffer.from(parts[0], "base64"));
    d.setAuthTag(Buffer.from(parts[1], "base64"));
    return Buffer.concat([
      d.update(Buffer.from(parts[2], "base64")), d.final(),
    ]).toString("utf8");
  } catch (e) {
    // 태그 불일치 = 변조되었거나 키가 다르다. 추측해서 돌려주지 않는다.
    console.error("[taxIdentity] 복호화 실패 (태그 불일치 또는 키 불일치)");
    throw new HttpsError("failed-precondition", TAX_ID_UNAVAILABLE_MSG);
  }
}

/**
 * [§17] 숫자만 남기고 13자리인지 본다. 하이픈·공백·전각 무관.
 *
 * @param {unknown} raw 클라이언트 입력
 * @return {string | null} 정규화 13자리, 아니면 null
 */
function srvNormalizeTaxIdentifier(raw: unknown): string | null {
  if (typeof raw !== "string") return null;
  const digits = raw.replace(/\D/g, "");
  return /^\d{13}$/.test(digits) ? digits : null;
}

/**
 * [PII-B4-R1.4.1 §2·§3·§5] 구 주민등록번호 검증부호 — **진단용이다.**
 *
 *   앞 12자리에 가중치 2,3,4,5,6,7,8,9,2,3,4,5를 곱해 더하고
 *   `(11 - (합 % 11)) % 10` 이 13번째 자리와 같은지 본다.
 *
 *   ── 왜 더 이상 막지 않는가 ────────────────────────────────
 *
 *   2020년 10월 부여체계 개편 이후의 번호는 뒤 6자리가 **임의번호**다.
 *   생년월일 6 + 성별·세기 1 + 무작위 6. 그러므로 이 검증부호는 현재
 *   유효한 모든 번호에 성립하는 규칙이 **아니다**.
 *
 *   R1.4는 이것을 hard gate로 썼다. 그러면 번호 변경제도로 새 번호를 받은
 *   사람이나 개편 이후 부여자가 **정상 번호를 들고 와도 거부당한다.**
 *   본인인증과 앞 7자리가 일치하는 사람을 "번호가 틀렸다"고 돌려보내는
 *   것은 검증이 아니라 고장이다.
 *
 *   그래서 결과는 기록만 하고 판정에 쓰지 않는다. 참이면 구 규칙과
 *   맞아떨어진다는 사실 하나이고, 거짓은 아무 뜻도 아니다.
 *
 * @param {string} n 정규화 13자리
 * @return {boolean} 구 규칙 검증부호 일치 여부 (등록 가부와 무관)
 */
function srvKoreanRrnLegacyChecksumOk(n: string): boolean {
  const w = [2, 3, 4, 5, 6, 7, 8, 9, 2, 3, 4, 5];
  let sum = 0;
  for (let i = 0; i < 12; i++) sum += Number(n[i]) * w[i];
  return ((11 - (sum % 11)) % 10) === Number(n[12]);
}

// ═══════════════════════════════════════════════════════════
// [PII-B4-R1.4.3] IDENTITY BASIS — 생년월일·성별의 출처
//
//   세무 identity의 hard gate는 "앞 7자리가 본인인증 생년월일·성별과
//   맞는가"다. 그런데 그 둘이 users 문서의 평범한 필드였고, 클라이언트가
//   고칠 수 있었다. 기준을 고칠 수 있으면 기준이 아니다 — 타인 번호를
//   등록할 수 있었다(R1.4.2 실측).
//
//   ── 왜 새 컬렉션이 아닌가 ──────────────────────────────────
//
//   필드를 옮기면 birthDate를 읽는 모든 곳(계약서·명세서·연령·대조)이
//   따라 움직여야 한다. 값이 틀린 게 아니라 **출처가 불분명한 것**이
//   문제이므로, 값은 그대로 두고 출처를 명시하고 쓰기를 닫는다.
//
//   ── 기록이 없으면 추정하지 않는다 ─────────────────────────
//
//   passVerifiedAt이 있다고 birthDate가 PASS에서 왔다는 뜻은 아니다.
//   가입 시점에 그 값을 쓴 것은 클라이언트였다. 그래서 서버가 직접
//   확정한 경우에만 표시를 남기고, 표시가 없으면 신뢰하지 않는다.
const IDENTITY_BASIS_PASS = "PASS";

/**
 * [§4] 구조 검증 — 실재하는 날짜인가, 내국인 성별·세기 코드인가.
 *
 *   아래 PASS 대조가 사실상 같은 것을 확인하지만, 기준(birthDate·gender)이
 *   없는 계정에서도 "형식이 틀렸다"와 "대조할 수 없다"를 구분해 말하기
 *   위해 여기서 먼저 본다.
 *
 * @param {string} n 정규화 13자리
 * @return {string | null} 오류 문구. 형식이 맞으면 null.
 */
function srvKoreanRrnStructureError(n: string): string | null {
  const mm = Number(n.slice(2, 4));
  const dd = Number(n.slice(4, 6));
  const code = Number(n[6]);
  // 내국인: 1·2 = 1900년대, 3·4 = 2000년대.
  if (code < 1 || code > 4) {
    return "주민등록번호 뒷자리 첫 숫자가 올바르지 않습니다.";
  }
  if (mm < 1 || mm > 12 || dd < 1 || dd > 31) {
    return "주민등록번호 앞자리의 생년월일이 올바르지 않습니다.";
  }
  // 2월 30일 같은 값을 통과시키지 않는다 — 실재하는 날짜여야 한다.
  const year = (code === 3 || code === 4) ?
    2000 + Number(n.slice(0, 2)) : 1900 + Number(n.slice(0, 2));
  const d = new Date(Date.UTC(year, mm - 1, dd));
  if (d.getUTCMonth() + 1 !== mm || d.getUTCDate() !== dd) { // srv-common-ok: 주민등록번호 생년월일 실재 검사(달력 값 — 시각 아님)
    return "주민등록번호 앞자리의 생년월일이 올바르지 않습니다.";
  }
  return null;
}

/**
 * [§18] 앞 7자리는 생년월일·성별로 완전히 결정된다 — 그리고 그 둘은
 * PASS가 준 값이다. 그래서 OCR 없이도 **객관적으로** 대조할 수 있다.
 *
 *   내국인 성별코드: 1900년대 남1 여2 / 2000년대 남3 여4.
 *   클라이언트 `identity_identifier.dart`와 같은 표다.
 *
 *   birthDate는 서버가 UTC 자정으로 저장한다(PASS·외국인 경로 모두).
 *   그래서 UTC getter로 읽는다 — 로컬 getter를 쓰면 하루가 밀린다.
 *
 * @param {string} n 정규화 13자리
 * @param {FirebaseFirestore.DocumentData} u users 문서
 * @return {string | null} 불일치 사유. 일치하면 null.
 */
function srvKoreanRrnMatchesPassIdentity(
  n: string, u: FirebaseFirestore.DocumentData
): string | null {
  // [PII-B4-R1.4.3 §7] 출처가 서버로 확정된 값만 기준으로 쓴다.
  //
  //   값이 들어 있다는 사실은 근거가 아니다. 가입 시점에 그 값을 쓴 것은
  //   클라이언트였고, R1.4.2 실측에서 그 경로로 타인 번호가 등록됐다.
  //   표시가 없으면 "모른다"로 보고 대조하지 않는다.
  const basis = u["identityBasisSource"] as string | undefined;
  if (basis !== IDENTITY_BASIS_PASS && basis !== IDENTITY_BASIS_FOREIGN) {
    return "본인인증으로 확인된 생년월일·성별이 없습니다. " +
      "설정에서 본인인증을 다시 진행한 뒤 등록해주세요.";
  }
  const birth = u["birthDate"] as admin.firestore.Timestamp | undefined;
  const gender = (u["gender"] as string | undefined) ?? "";
  if (!birth?.toDate || !gender) {
    // 기준이 없으면 대조할 수 없다. 통과시키지 않는다 — 검증 없는 저장은
    // 나중에 "확인했다"고 말할 수 없는 값을 만든다.
    return "본인인증 정보가 없어 주민등록번호를 확인할 수 없습니다.";
  }
  const d = birth.toDate();
  const yy = String(d.getUTCFullYear() % 100).padStart(2, "0");
  // srv-common-ok: 생년월일은 UTC 자정 저장 계약 — UTC 달력 그대로(KST 로 바꾸면 값이 달라짐)
  const mm = String(d.getUTCMonth() + 1).padStart(2, "0");
  const dd = String(d.getUTCDate()).padStart(2, "0");
  if (n.slice(0, 6) !== `${yy}${mm}${dd}`) {
    return "주민등록번호 앞자리가 본인인증 생년월일과 다릅니다.";
  }
  const isMale = gender === "남성";
  const expected = d.getUTCFullYear() >= 2000 ?
    (isMale ? "3" : "4") : (isMale ? "1" : "2");
  if (n[6] !== expected) {
    return "주민등록번호 뒷자리 첫 숫자가 본인인증 정보와 다릅니다.";
  }
  return null;
}
const TAX_COLLECTION_OFF_MSG = "세무정보 등록은 아직 제공되지 않습니다.";

/**
 * [§12] 민감정보 writer 앞에 세우는 관문.
 *
 * @return {Promise<void>} 꺼져 있으면 던진다
 */
async function srvAssertTaxIdentityCollectionEnabled(): Promise<void> {
  if (!await srvIsTaxIdentityCollectionEnabled()) {
    throw new HttpsError("failed-precondition", TAX_COLLECTION_OFF_MSG);
  }
}

/**
 * [§56] 세무 identity 변경 감사 기록. 식별번호 원문·암호문 모두 담지 않는다.
 *
 * [DOC-S1A] 같은 helper 를 두 성격이 함께 쓴다 — 그래서 실패 처리를 하나로
 *   둘 수 없다.
 *
 *     REGISTER / UPDATE / RECOVER  쓰기가 **이미 끝난 뒤**의 기록이다.
 *                                  여기서 던지면 성공한 작업이 실패로 보고된다.
 *                                  → 삼킨다(기존 동작 유지).
 *     VIEW(번호 열람)               기록이 곧 열람의 조건이다.
 *                                  → failClosed 로 호출해 실패 시 던진다.
 *
 * @param {object} e 기록할 사건
 * @param {object} [opts] failClosed=true 면 기록 실패를 throw 한다
 * @return {Promise<void>} failClosed 가 아니면 실패해도 본작업을 막지 않는다
 */
async function srvLogTaxIdentityAudit(e: {
  actorUid: string; targetUid: string; action: string;
  identifierType: string;
  oldFingerprint?: string | null; newFingerprint?: string | null;
}, opts?: {failClosed?: boolean}): Promise<void> {
  try {
    await db.collection(TAX_ID_AUDIT_COL).add({
      actorUid: e.actorUid, targetUid: e.targetUid, action: e.action,
      identifierType: e.identifierType,
      oldFingerprint: e.oldFingerprint ?? null,
      newFingerprint: e.newFingerprint ?? null,
      createdAt: admin.firestore.FieldValue.serverTimestamp(),
    });
  } catch (err) {
    console.error("[taxIdentity] 감사 기록 실패:", err);
    if (opts?.failClosed) {
      // [DOC-S1A] 감사 없이 민감정보를 내보내지 않는다.
      //   내부 사정을 응답으로 흘리지 않기 위해 원문 오류를 싣지 않는다.
      throw new HttpsError(
        "internal", "세무정보를 열지 못했습니다. 잠시 후 다시 시도해주세요.");
    }
  }
}

const TAX_REVIEW_PURPOSE = "TAX_IDENTITY_REVIEW";

/**
 * [DOC-S1A] 권한·관계·목적 실패를 같은 문장으로 답한다.
 *
 *   문구가 갈리면 "이 사람이 이 사업장에서 실제로 일했는가"를 응답 차이로
 *   알아낼 수 있다. 자격 없는 호출자에게는 어느 쪽이든 같은 답을 준다.
 */
const TAX_PURPOSE_DENY_MSG = "세무정보를 열람할 권한이 없습니다.";

/** [DOC-S1A] 신분증 원본 door 공통 거부 문구. 존재 여부를 누설하지 않는다. */
const ID_DOC_DENY_MSG = "신분증을 열람할 권한이 없거나 열람 기간이 종료되었습니다.";

const TAX_REVIEW_UNREVIEWED = "UNREVIEWED";
const TAX_REVIEW_OK = "REVIEWED_OK";
const TAX_REVIEW_REUPLOAD = "REUPLOAD_REQUIRED";
const TAX_REVIEW_STALE = "STALE";

/**
 * 세무 identity의 현재 지문.
 *
 *   `taxIdentityVersion`이라는 canonical counter는 존재하지 않고,
 *   이름·생년월일은 근로자가 직접 고칠 수 있다(rules 미차단). 그래서
 *   카운터를 서버 writer로만 유지하면 그 변경을 놓친다.
 *   대신 **값 자체에서 파생한 지문**을 쓴다 — 누가 바꾸든 값이 달라지면
 *   지문이 달라진다. 가짜 버전을 만들지 않는다.
 *
 *   ── 주민등록번호 [PII-B4-R1.1] ──────────────────────────────
 *
 *   R1에서는 **존재 여부**만 담았다. 그래서 값이 A에서 B로 바뀌어도
 *   이전 확인이 현재로 남았다 — 확인한 것과 신고할 것이 달라지는데
 *   아무도 몰랐다.
 *
 *   서버에는 ENCRYPT_KEY가 없어 복호화할 수 없다(설계상 이동 금지).
 *   평문을 HMAC할 수 없으므로 **저장된 암호문 자체**를 넣는다.
 *   AES-CBC + 랜덤 IV라 같은 평문을 다시 암호화하면 암호문이 달라지지만,
 *   이 필드는 가입 시 한 번만 쓰이고 그 뒤 클라이언트가 쓸 수 없도록
 *   막아 두었다(rules + user_firestore 차단). 재암호화가 일어나지 않으므로
 *   저장된 암호문은 그 사용자의 값에 대해 안정적이다.
 *
 *   외국인은 foreignIdentityFingerprint가 이미 서버 HMAC(결정적)이라
 *   같은 역할을 한다.
 *
 *   ── canonical 전환 [PII-B4-R1.4 §41·§42] ───────────────────
 *
 *   신규 수집은 `taxIdentities/{uid}`에 들어가고 그 지문은 서버 HMAC이라
 *   결정적이다. 그 레코드가 있으면 **그것만** 본다 — legacy 암호문을 함께
 *   섞으면 두 출처가 같은 질문에 다른 답을 하게 된다.
 *
 *   레코드가 없을 때만 legacy로 물러난다. migration은 하지 않는다
 *   (서버가 legacy를 복호화할 수 없으므로 애초에 불가능하다).
 *
 * @param {FirebaseFirestore.DocumentData | undefined} u users 문서
 * @param {FirebaseFirestore.DocumentData | undefined} tax taxIdentities 문서
 * @return {string} sha256 hex
 */
function srvTaxIdentityFingerprint(
  u: FirebaseFirestore.DocumentData | undefined,
  tax?: FirebaseFirestore.DocumentData | undefined
): string {
  const d = u ?? {};
  const canonicalFp = (tax?.["identifierFingerprint"] as string | undefined) ?? "";
  const legal = (d["legalName"] as string | undefined) ?? "";
  const name = (d["name"] as string | undefined) ?? "";
  const official = legal.length > 0 ? legal : name;
  const birth = d["birthDate"] as admin.firestore.Timestamp | undefined;
  const parts = [
    official.trim(),
    ((d["koreanName"] as string | undefined) ?? "").trim(),
    String(birth?.toMillis?.() ?? ""),
    (d["gender"] as string | undefined) ?? "",
    (d["foreignIdentityFingerprint"] as string | undefined) ?? "",
    // 값이 바뀌면 지문이 바뀐다. 없으면 없음으로 구분된다 — 값 A와 값 B가
    // 같은 지문이 되는 일도, 있음과 없음이 섞이는 일도 없다.
    canonicalFp.length > 0 ?
      "T:" + canonicalFp :
      (typeof d["residentNumber"] === "string" &&
        (d["residentNumber"] as string).length > 0 ?
        "R:" + (d["residentNumber"] as string) : "R:ABSENT"),
  ];
  // [SERVER-MERGE-1 §2차 2026-11-26] 새 가입 코호트(signupSource kakao_v1) 외국인의 신원 근거는 옛 지문
  //   (foreignIdentityFingerprint)이 아니라 등록증 서류 지문(foreignIdDocumentFingerprint)이다. 이 값이 빠져 있으면
  //   등록증을 다시 등록해도 세무 검토가 STALE 로 바뀌지 않았다. 값이 있을 때만 덧붙인다 — 옛 계정 지문은 그대로다
  //   (기존 검토가 한꺼번에 STALE 로 바뀌지 않게).
  const docFp = (d["foreignIdDocumentFingerprint"] as string | undefined) ?? "";
  if (docFp.length > 0) parts.push("D:" + docFp);
  return crypto.createHash("sha256")
    .update(parts.join("\u0000")).digest("hex");
}

/** 세무 identity 검토 판정 결과. */
type SrvTaxIdentityReview = {
  /** UNREVIEWED | REVIEWED_OK | REUPLOAD_REQUIRED | STALE */
  state: string;
  /** 현재 기준 유효한 확인인가. */
  valid: boolean;
  reviewedAt: number | null;
  reviewedBy: string | null;
  /** 지금 검토 대상이 되는 값들 — 제출 시 그대로 돌려받아 대조한다. */
  currentIdDocumentVersion: number;
  currentTaxFingerprint: string;
};

/**
 * 이 사업장이 이 근로자의 세무 identity를 확인했는가.
 *
 *   Application이 아니라 **사업장 × 근로자 × 현재 신분증 × 현재 세무
 *   identity**에 대한 사실이다. 같은 사업장에 다시 지원하거나 다른 날짜에
 *   또 일해도, 값이 그대로면 다시 보지 않는다.
 *
 * @param {FirebaseFirestore.DocumentData | undefined} userData 근로자 문서
 * @param {FirebaseFirestore.DocumentData | undefined} review 이 사업장의 검토 문서
 * @param {FirebaseFirestore.DocumentData | undefined} tax taxIdentities 문서
 * @return {SrvTaxIdentityReview} 판정
 */
function srvResolveTaxIdentityReview(
  userData: FirebaseFirestore.DocumentData | undefined,
  review: FirebaseFirestore.DocumentData | undefined,
  tax?: FirebaseFirestore.DocumentData | undefined
): SrvTaxIdentityReview {
  const curIdV = srvDocumentVersionsOf(userData ?? {}).id;
  const curFp = srvTaxIdentityFingerprint(userData, tax);
  const base = {
    currentIdDocumentVersion: curIdV,
    currentTaxFingerprint: curFp,
    reviewedAt:
      (review?.["taxIdentityReviewedAt"] as admin.firestore.Timestamp |
        undefined)?.toMillis?.() ?? null,
    reviewedBy: (review?.["taxIdentityReviewedBy"] as string | undefined) ?? null,
  };
  const decision =
    (review?.["taxIdentityDecision"] as string | undefined) ?? null;
  if (!decision) {
    // [§6·§42] 과거에 일했다는 사실은 확인했다는 뜻이 아니다.
    //   근무 이력으로 REVIEWED_OK를 추정하지 않는다.
    return {...base, state: TAX_REVIEW_UNREVIEWED, valid: false};
  }
  const rIdV =
    (review?.["reviewedTaxIdDocumentVersion"] as number | undefined) ?? -1;
  const rFp =
    (review?.["reviewedTaxIdentityFingerprint"] as string | undefined) ?? "";
  if (rIdV !== curIdV || rFp !== curFp) {
    // 신분증이 바뀌었거나 세무 identity가 바뀌었다 — 그때 본 것은 지금 것이 아니다.
    return {...base, state: TAX_REVIEW_STALE, valid: false};
  }
  if (decision === TAX_REVIEW_REUPLOAD) {
    return {...base, state: TAX_REVIEW_REUPLOAD, valid: false};
  }
  if (decision === TAX_REVIEW_OK) {
    return {...base, state: TAX_REVIEW_OK, valid: true};
  }
  return {...base, state: TAX_REVIEW_UNREVIEWED, valid: false};
}
/** [PII-B4-R1] 세무 identity 대조에서 불일치가 나온 경우. */
const CORRECTION_DOMAIN_TAX = "TAX_IDENTITY";

// ═══════════════════════════════════════════════════════════
// [DOC-S1A] 민감문서 접근의 **목적** 판정
//
//   권한(누가)과 목적(지금 왜)을 분리한다. 권한만으로는 열리지 않고,
//   관계가 있었다는 사실만으로도 열리지 않는다.
//
//   authority 는 새로 만들지 않는다 — srvCanReviewApplicantDocuments 가
//   이미 `BUSINESS_ADMIN owner/admin | SUPER_ADMIN |
//   (canManageTo ∧ canManageWage)` 이고 status/consent 를 보지 않는
//   순수 권한 판정이다. 그대로 쓴다.
// ═══════════════════════════════════════════════════════════

/** Application.type 어휘 — 장기. (TO 어휘 flex/contract 와 다른 축) */
const ID_LONG_TERM_TYPES = new Set(["long_term", "contract"]);
/** Application.type 어휘 — 단기. */
const ID_SHORT_TERM_TYPES = new Set(["short", "flex"]);

/**
 * 이 지원서가 신분증 접근창에 기여하는 **마지막 근무일**.
 *
 *   단기와 장기를 같은 fallback 공식으로 처리하지 않는다. 장기에서
 *   `workDate`는 **시작일**이라, 첫 non-null 규칙을 쓰면 무기한 계약이
 *   "시작 7일 뒤 종료"로 해석된다.
 *
 *   조기 종료(actualResignDate)는 최우선이다 — 단축 방향만 허용한다.
 *
 * @param {FirebaseFirestore.DocumentData} app 지원서 문서
 * @return {admin.firestore.Timestamp | null} 마지막 근무일. 모르면 null(=창 없음).
 */
function srvIdWindowLastWorkDay(
  app: FirebaseFirestore.DocumentData
): admin.firestore.Timestamp | null {
  const ts = (k: string) =>
    (app[k] as admin.firestore.Timestamp | undefined) ?? null;

  // 조기 종료가 확정됐으면 그것이 마지막 근무 가능일이다(.5 semantics: D).
  const resign = ts("actualResignDate");
  if (resign) return resign;

  const t = app["type"] as string | undefined;
  if (t && ID_SHORT_TERM_TYPES.has(t)) return ts("workDate");
  // 장기: 종료일이 없으면 NO_END — 판정 불가이므로 창을 주지 않는다.
  //   srvLongTermEligibleOnDay 가 NO_END 를 "근무 대상 아님"으로 보는 것과 같다.
  if (t && ID_LONG_TERM_TYPES.has(t)) return ts("workEndDate");

  // type 이 없는 legacy 만 구조 추론을 쓴다. 애매하면 가장 좁게.
  const wd = app["workDays"];
  const we = ts("workEndDate");
  const w = ts("workDate");
  const looksLong = Array.isArray(wd) && wd.length > 0 && we && w &&
    srvKstDateNum(we.toDate()) !== srvKstDateNum(w.toDate());
  return looksLong ? we : w;
}

/**
 * 그 Timestamp 가 속한 KST 날짜의 자정(ms).
 *
 * @param {admin.firestore.Timestamp} t 기준 시각
 * @return {number} 그 날 KST 00:00 의 epoch ms
 */
function srvKstMidnightMsOf(t: admin.firestore.Timestamp): number {
  return kstDayStartMs(t.toDate().getTime());
}

/**
 * 그 지원서의 신분증 접근창이 지금 열려 있는가.
 *
 *   [DS-08B.4] 창의 **기준점은 동의 버전마다 다르다.** 사용자가 보지 않은
 *   문구의 범위를 적용하면 고지 없이 접근 기간을 늘리는 것이 된다.
 *
 *     v2 "2026-09-12-v2" / v3 "2026-09-18-v3"
 *        "해당 근무관계의 마지막 근무일로부터 7일 후 자동 종료"
 *        → 마지막 근무일 + 7일
 *
 *     v1 "2026-08-21-v1" / 버전 없음(legacy)
 *        "· 신분증: 확정일로부터 7일간"
 *        → 확정일 + 7일. 장기 근무라도 늘어나지 않는다.
 *
 *   7일이라는 길이는 세 버전 공통이고, 다른 것은 기준점뿐이다.
 *
 * @param {FirebaseFirestore.DocumentData} app 지원서 문서
 * @param {number} nowMs 현재 시각(ms)
 * @return {boolean} 열려 있으면 true
 */
function srvIdWindowOpen(
  app: FirebaseFirestore.DocumentData, nowMs: number
): boolean {
  const v = app["documentAccessConsentVersion"] as string | undefined;

  let base: admin.firestore.Timestamp | null;
  // [CONSENT-R4] 저장 이력 읽기 집합(v4 · invite-v2)만 기준점을 갖는다 — 둘 다
  //   "마지막 근무일부터 7일"이다. 은퇴 판본(v1·v2·v3·invite-v1)은 기준점을 고르지 않는다.
  if (v === DOCUMENT_ACCESS_CONSENT_V4 || v === DOCUMENT_ACCESS_CONSENT_INVITE_V2) {
    base = srvIdWindowLastWorkDay(app);
  } else {
    // [DOC-S1A.2] 버전 없음·미지원·은퇴 버전 → 어떤 문구를 보았는지 근거가 없다.
    //   기본 기준점을 고르지 않는다. 호출부가 이미 걸러내지만 여기서도 닫는다.
    return false;
  }

  if (!base) return false; // NO_END / 미확정 / malformed → fail closed
  return nowMs < srvKstMidnightMsOf(base) + ID_CARD_ACCESS_WINDOW_MS;
}

/**
 * [DOC-S1A] 지금 이 사업장이 이 근로자의 **신분증 원본**을 볼 이유가 있는가.
 *
 *   두 갈래뿐이다:
 *     A. 검토 중인 지원이 살아 있다 (채용 판단)
 *     B. 고지된 접근창 안이다   (재직 중 또는 마지막 근무일 + 7일)
 *
 *   correction / mismatch / RESUBMITTED 는 **창을 연장하지도 재개하지도
 *   않는다.** 동의 문구에 연장 조항이 없고, 보완 요청은 관리자가 확인할
 *   때까지 무기한 남으므로 접근 수명을 맡길 수 없다. 창이 닫힌 뒤의
 *   해결 경로는 근로자 측 재등록이다.
 *
 * @param {string} businessId 사업장
 * @param {string} targetUid 근로자
 * @param {number} nowMs 현재 시각(ms)
 * @return {Promise<boolean>} 목적이 있으면 true
 */
async function srvHasActiveIdentityDocumentPurpose(
  businessId: string, targetUid: string, nowMs: number
): Promise<boolean> {
  // 동의는 **목적을 만든 그 지원서**에서 본다. 다른 지원서의 동의를
  //   가져다 쓰지 않는다(srvApplicantReviewAccessBlock 과 같은 축).
  // [DOC-S1A.2] 원본 신분증 문에서는 **명시적으로 기록된 버전**만 근거가 된다.
  //   `given=true` + 버전 없음을 v1 으로 읽는 것은 추론이다. 그 행이
  //   정말 v1 문구를 보고 만들어졌다는 증거가 데이터에 없다.
  //   민감 원본은 추론으로 열지 않는다 — 모르면 닫는다.
  //   (resolveDocumentAccessConsentVersion 의 기록 규칙은 그대로 둔다.
  //    다른 legacy 호환 경로가 쓰고, 여기서 바꿀 범위가 아니다.)
  const consented = (a: FirebaseFirestore.DocumentData) => {
    if (a["documentAccessConsentGiven"] !== true) return false;
    const v = a["documentAccessConsentVersion"];
    return typeof v === "string" &&
      SUPPORTED_DOCUMENT_ACCESS_CONSENT_VERSIONS.includes(v);
  };

  // A. 활성 지원 검토 — 채용 검토 목적 열람은 v3 문구에만 있다.
  const active = await db.collection("applications")
    .where("businessId", "==", businessId)
    .where("status", "in", APPLICANT_REVIEW_STATUSES)
    .where("uid", "==", targetUid)
    .limit(20).get();
  // [INVITE-PREACCEPT] 검토 목적을 담은 버전(V3·초대 v1)만, 그리고 초대는
  //   **canonical 수락 창이 열려 있을 때만** 목적이 된다. 스케줄러가 아직
  //   EXPIRED 로 바꾸지 않은 초대(최대 1시간)로 원본이 열리면 안 된다 —
  //   문구가 "초대가 만료되면 채용 검토 목적의 열람 권한은 종료"라고 약속한다.
  for (const d of active.docs) {
    const a = d.data();
    if (!consented(a) || !srvConsentCoversApplicantReview(a)) continue;
    if (await srvInviteReviewWindowOpen(a, nowMs)) return true;
  }

  // B. 고지된 창. 재직·종료 모두 같은 식으로 판정된다.
  //   v1·v2 도 인정한다 — 확정 후 신분증 접근창은 그 문구들이 이미
  //   고지한 범위다. 다만 각자의 기준점을 쓴다(srvIdWindowOpen).
  for (const st of [
    ["CONFIRMED", "CONTRACT_PENDING"],
    ["CANCELED", "AUTO_CANCELED"],
  ]) {
    const snap = await db.collection("applications")
      .where("businessId", "==", businessId)
      .where("status", "in", st)
      .where("uid", "==", targetUid)
      .orderBy("workDate", "desc")
      .limit(20).get();
    if (snap.docs.some((d) =>
      consented(d.data()) && srvIdWindowOpen(d.data(), nowMs))) return true;
  }
  return false;
}

/**
 * [DOC-S1A] 지금 이 사업장이 이 근로자의 **세무 identity**를 다룰 이유가 있는가.
 *
 *   신분증 원본과 다른 축이다. 세무는 소득에서 나오고, 소득은 근무에서
 *   나온다. 그래서 묻는 것은 "관계가 있었나"가 아니라 두 가지다:
 *
 *     A. 실제로 근무했다            → 소득이 발생했다
 *     B. 아직 수행되지 않은 근무 약속이 남아 있다 → 소득이 예정돼 있다
 *
 *   A 에 wageStatus 를 요구하지 않는다. 급여 확정은 사업장 내부 처리
 *   단계이지 세무 의무 발생 요건이 아니고, 요구하면 **첫 급여를 확정하기
 *   전까지 대조 자체가 불가능**해 불일치를 지급 전에 잡을 수 없다.
 *
 *   B 는 srvIdWindowLastWorkDay 로 종료일을 구한다. NO_END/malformed 면
 *   약속의 끝을 모르므로 목적을 인정하지 않는다.
 *
 * @param {string} businessId 사업장
 * @param {string} targetUid 근로자
 * @return {Promise<boolean>} 목적이 있으면 true
 */
async function srvHasCurrentTaxIdentityPurpose(
  businessId: string, targetUid: string
): Promise<boolean> {
  // A. 실제 근무 이력. NO_SHOW·absent 는 이 집합에 없다.
  //
  //   [DOC-S1A.4] 여기서 토큰을 직접 적었다가 조퇴를 "earlyLeave" 로 썼다.
  //   저장되는 값은 "early_leave" 다(writer·DEV 데이터·클라이언트 enum 모두).
  //   존재하지 않는 값이므로 조퇴로만 일한 근로자는 실근무가 없는 것으로
  //   읽혔고, 관리자가 그 사람의 세무 정보를 열지 못했다.
  //   토큰을 다시 적지 않고 canonical 상수를 쓴다.
  const worked = await db.collection("attendance")
    .where("businessId", "==", businessId)
    .where("userId", "==", targetUid)
    .where("status", "in", ACTUAL_WORK_STATUSES)
    .limit(1).get();
  if (!worked.empty) return true;

  // B. 아직 남아 있는 근무 약속.
  const todayNum = srvKstDateNum(new Date());
  const promised = await db.collection("applications")
    .where("businessId", "==", businessId)
    .where("status", "in", ["CONFIRMED", "CONTRACT_PENDING"])
    .where("uid", "==", targetUid)
    .orderBy("workDate", "desc")
    .limit(20).get();
  return promised.docs.some((d) => {
    const end = srvIdWindowLastWorkDay(d.data());
    if (!end) return false; // NO_END → 약속의 끝을 모른다 → 목적 없음
    return srvKstDateNum(end.toDate()) >= todayNum;
  });
}

// ── callableLogResidentNumberCopy ────────────────────────
// [GAP-ID-02] 주민번호 복사 감사 로그 서버 사이드 기록 — 클라이언트 직접 write 제거
// 클라이언트가 로그를 의도적으로 생략할 수 없도록 CF Admin SDK로 기록.
// 주민번호 원문은 로그에 저장하지 않음 — WHO/WHOSE/WHEN/WHERE만 기록.
// Input:  { targetUserId: string, businessId: string }
// Output: { success: true }
export const callableLogResidentNumberCopy = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {targetUserId, businessId} = request.data as {
      targetUserId?: string;
      businessId?: string;
    };
    if (!targetUserId || !businessId) {
      throw new HttpsError("invalid-argument", "targetUserId, businessId가 필요합니다.");
    }

    // 호출자 권한 검증: SUPER_ADMIN이거나 해당 사업장 관리자/서브어드민만 허용
    const callerDoc = await db.collection("users").doc(callerUid).get();
    const isSuperAdmin = srvIsSuperAdmin(callerDoc.data());

    if (!isSuperAdmin) {
      const bizDoc = await db.collection("businesses").doc(businessId).get();
      if (!bizDoc.exists) {
        throw new HttpsError("not-found", "사업장 정보를 찾을 수 없습니다.");
      }
      const bizData = bizDoc.data()!;
      // 하위 관리자는 배정 필드만이 아니라 현재 멤버 행이 있어야 한다(공용 판정).
      const isMember =
        srvBizRelationOf(callerUid, undefined, bizData) !== null ||
        await srvIsCurrentSubAdminOf(callerUid, businessId, callerDoc.data());
      if (!isMember) {
        throw new HttpsError("permission-denied", "해당 사업장 관리자만 열람 기록을 남길 수 있습니다.");
      }
    }

    // 감사 로그 기록 — 주민번호 원문 미포함 (WHO/WHOSE/WHERE/WHEN만)
    await db.collection("id_card_copy_logs").add({
      viewerId: callerUid,
      targetUserId,
      businessId: isSuperAdmin ? "" : businessId,
      action: "resident_number_copy",
      createdAt: admin.firestore.FieldValue.serverTimestamp(),
    });

    return {success: true};
  }
);

/**
 * 세무 신원 열람 권한 — 급여 도메인 권한과 같다.
 *
 *   이름을 남겨 둔다. 부르는 쪽이 "왜 이 문이 급여 권한을 요구하는가"를
 *   읽을 수 있어야 하기 때문이다. 판정 자체는 한 곳에만 있다.
 *
 * @param {string} callerUid 호출자
 * @param {string} businessId 대상 사업장
 * @return {Promise<void>} 권한이 없으면 throw
 */
async function srvAssertTaxIdentityAuthority(
  callerUid: string, businessId: string
): Promise<void> {
  await srvAssertWageAuthority(callerUid, businessId);
}

// ── callableGetTaxIdentityReview ──────────────────────────────
// [§32] 지원서마다 새 검토 상태를 만들지 않는다 — 사업장×근로자 하나를 읽는다.
export const callableGetTaxIdentityReview = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {businessId, targetUid} = request.data as {
      businessId?: string; targetUid?: string;
    };
    if (!businessId || !targetUid) {
      throw new HttpsError("invalid-argument", "businessId와 targetUid가 필요합니다.");
    }
    await srvAssertTaxIdentityAuthority(callerUid, businessId);
    // [DOC-S1A] 관계가 있었다는 사실이 아니라 **지금 세무 처리 사유**가 있어야 한다.
    if (!await srvHasCurrentTaxIdentityPurpose(businessId, targetUid)) {
      throw new HttpsError("permission-denied", TAX_PURPOSE_DENY_MSG);
    }
    const [u, r, t] = await Promise.all([
      db.collection("users").doc(targetUid).get(),
      db.collection(BIZ_DOC_REVIEW_COL)
        .doc(srvBizReviewId(businessId, targetUid)).get(),
      // [R1.4 §41] 지문의 canonical 출처.
      db.collection(TAX_ID_COL).doc(targetUid).get(),
    ]);
    if (!u.exists) throw new HttpsError("not-found", "근로자 정보를 찾을 수 없습니다.");
    const ud = u.data()!;
    const tr = srvResolveTaxIdentityReview(ud, r.data(), t.data());
    return {
      // [§26·§48] 번호 자체는 여기서 주지 않는다 — 관리자가 명시적으로
      //   확인을 누를 때 callableGetTaxIdentityNumber가 연다.
      hasTaxIdentity: t.exists,
      taxIdentifierType: (t.data()?.["identifierType"] as string | null) ?? null,
      state: tr.state,
      valid: tr.valid,
      reviewedAtMs: tr.reviewedAt,
      idDocumentVersion: tr.currentIdDocumentVersion,
      taxIdentityFingerprint: tr.currentTaxFingerprint,
      hasIdDocument:
        (ud["idCardImagePath"] ?? ud["idCardImageUrl"] ?? null) !== null,
      // 대조 대상 — 원본 이미지는 여기서 주지 않는다(§22).
      officialName:
        ((ud["legalName"] as string | undefined) ?? "").length > 0 ?
          ud["legalName"] : (ud["name"] ?? null),
      koreanName: ud["koreanName"] ?? null,
      birthDateMs:
        (ud["birthDate"] as admin.firestore.Timestamp | undefined)
          ?.toMillis?.() ?? null,
    };
  }
);

// ══════════════════════════════════════════════════════════════
// [PII-B4-R1.4] 근로자 본인이 쓰는 세무 identity writer/reader
// ══════════════════════════════════════════════════════════════

/** 등록·수정이 공통으로 하는 검증. 통과하면 정규화된 13자리를 돌려준다. */
async function srvValidateKoreanTaxIdentifierOrThrow(
  rawIdentifier: unknown, userData: FirebaseFirestore.DocumentData
): Promise<string> {
  // [ALFIT-AUTH-KAKAO-ONBOARDING.1 · 판정278 §3] 서류 분류 전(unknown)에는 국내 번호 등록을
  //   기본값으로 택하지 않는다.
  if (userData["nationalityStatus"] === "unknown") {
    throw new HttpsError("failed-precondition",
      "NATIONALITY_UNCONFIRMED 신분증 또는 외국인등록증을 먼저 등록해 주세요.",
      {reason: "NATIONALITY_UNCONFIRMED"});
  }
  // [§22·§66] 외국인은 가입 시 한 번 등록된다. 이 경로로 번호만 바꾸면
  //   외국인 신원 재확인 없이 uniqueness sentinel과 세무 번호가 갈라진다.
  if (srvIsForeignIdentity(userData)) {
    throw new HttpsError("failed-precondition",
      "외국인등록번호는 가입 시 등록됩니다. 변경이 필요하면 고객센터로 문의해주세요.");
  }
  const normalized = srvNormalizeTaxIdentifier(rawIdentifier);
  if (!normalized) {
    throw new HttpsError("invalid-argument", "주민등록번호 13자리를 입력해주세요.");
  }
  // [§4] hard gate는 여기까지다 — 구조, 그리고 본인인증 정보와의 일치.
  //   [§2·§5] 구 검증부호는 더 이상 막지 않는다. 개편 이후 번호에는
  //   성립하지 않는 규칙이라, 그것으로 거부하면 정상 번호가 거부된다.
  const structural = srvKoreanRrnStructureError(normalized);
  if (structural) throw new HttpsError("invalid-argument", structural);
  const mismatch = srvKoreanRrnMatchesPassIdentity(normalized, userData);
  if (mismatch) throw new HttpsError("failed-precondition", mismatch);
  return normalized;
}

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  TAX_ID_TYPE_KOREAN,
  TAX_ID_SOURCE_ONBOARDING,
  TAX_ID_SOURCE_FOREIGN_RECOVERY,
  srvDecryptTaxIdentifier,
  srvKoreanRrnLegacyChecksumOk,
  srvAssertTaxIdentityCollectionEnabled,
  srvLogTaxIdentityAudit,
  TAX_REVIEW_PURPOSE,
  TAX_PURPOSE_DENY_MSG,
  ID_DOC_DENY_MSG,
  TAX_REVIEW_OK,
  TAX_REVIEW_REUPLOAD,
  srvTaxIdentityFingerprint,
  CORRECTION_DOMAIN_TAX,
  srvHasActiveIdentityDocumentPurpose,
  srvHasCurrentTaxIdentityPurpose,
  srvAssertTaxIdentityAuthority,
  srvValidateKoreanTaxIdentifierOrThrow,
};
