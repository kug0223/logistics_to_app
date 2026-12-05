// common/tax_identity.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {HttpsError} from "firebase-functions/v2/https";
import * as crypto from "crypto";
import {DOC_FIELD_MISMATCH, srvDocumentVersionsOf} from "./documents";
import {db} from "./firebase";

/**
 * [§35·§37] 등록한 세무 번호와 신분증 사이에 **명시적 불일치**가 있는가.
 *
 *   ── 이 판정이 왜 taxIdentities에 붙는가 ────────────────────
 *
 *   `idCardSelfCheck.identifier`는 신분증 업로드 시점에 **앞 7자리**(생년월일
 *   +성별에서 역산한 값)와 대조한 결과다. 전체 13자리 대조가 아니다.
 *   그리고 클라이언트는 등록된 번호를 되받을 수 없으므로(§27), 전체 대조가
 *   가능한 순간은 근로자가 번호를 **입력하는 그때**뿐이다.
 *
 *   그래서 그 시점의 판정을 세무 레코드에 함께 남기고, 어느 신분증 버전에
 *   대한 판정인지를 같이 적는다. 신분증이 바뀌면 그 판정은 현재에 대한
 *   진술이 아니므로 막지 않는다.
 *
 *   MISMATCH만 막는다. UNREADABLE·UNASSESSED·OCR 실패는 "다르다"가 아니라
 *   "모른다"이므로 지원을 막지 않는다 — 그건 나중에 사람이 본다(§37).
 *
 * @param {FirebaseFirestore.DocumentData | undefined} u users 문서
 * @param {FirebaseFirestore.DocumentData | undefined} tax taxIdentities 문서
 * @return {boolean} 현재 신분증 버전에 대한 명시적 불일치 여부
 */
function srvHasCurrentTaxDocumentMismatch(
  u: FirebaseFirestore.DocumentData | undefined,
  tax: FirebaseFirestore.DocumentData | undefined
): boolean {
  if (!tax) return false;
  if (tax["documentMatchOutcome"] !== DOC_FIELD_MISMATCH) return false;
  const evaluatedV = tax["documentMatchIdDocumentVersion"];
  if (typeof evaluatedV !== "number") return false;
  return evaluatedV === srvDocumentVersionsOf(u ?? {}).id;
}

// ═══════════════════════════════════════════════════════════
// [PII-B4-R1] 세무 identity 육안 확인
//
//   관리자가 신분증 원본을 보는 유일한 실제 이유는 이것이다:
//   소득신고·원천징수에 쓸 **등록된 성명·생년월일 등 세무 identity**가
//   지금 제출된 신분증과 맞는지 눈으로 대조하는 것.
//
//   ── 확정은 그 이유가 아니다 ────────────────────────────────
//
//   근무가 확정됐다는 사실은 "앞으로 확인이 필요해질 수 있는 관계"를
//   뜻할 뿐, "지금 원본을 볼 이유"가 아니다. 그래서 확정이
//   무조건 열람 권한을 만들던 구조를 없앴다.
//
//   ── 이것은 진위 인증이 아니다 ──────────────────────────────
//
//   사람이 두 값을 비교했다는 기록이다. 정부기관이 신분증의 진위를
//   확인했다는 뜻이 아니므로 "인증 완료"라고 부르지 않는다.
//
//   ── 왜 시간 만료가 아닌가 ──────────────────────────────────
//
//   신분증과 세무 identity가 그대로인데 30일이 지났다는 이유로 같은
//   사람을 다시 들여다보게 하는 것은 확인이 아니라 반복이다.
//   다시 볼 이유는 **내용이 바뀌었을 때** 생긴다.
// ═══════════════════════════════════════════════════════════

// ═══════════════════════════════════════════════════════════
// [PII-B4-R1.4] CANONICAL TAX IDENTITY
//
//   신고에 쓸 식별번호가 어디에 있는가에 대한 유일한 답.
//
//   ── 왜 users가 아니라 별도 컬렉션인가 ──────────────────────
//
//   users는 읽는 곳이 수십 군데다. 민감 필드를 거기 두면 allowlist를
//   영원히 관리해야 하고, 한 번만 빠뜨려도 새어 나간다(SENSITIVE_FIELDS를
//   두 벌 유지해 온 이력이 그 증거다). 별도 컬렉션이면 rules 한 줄로 끝난다.
//
//   그리고 보존기간이 다르다. users는 탈퇴 시 즉시 파기 대상이고 세무
//   자료는 법정 보존 의무가 있다. 같은 문서에 두면 둘 중 하나를 반드시
//   어긴다.
//
//   ── 왜 서버 암호화인가 ────────────────────────────────────
//
//   legacy users.residentNumber는 클라이언트 AES-CBC라 서버가 복호화할 수
//   없다. 그래서 R1.1은 **암호문 자체**를 지문에 넣는 우회를 했다. 신규
//   수집은 그 우회를 물려받지 않는다 — 서버가 키를 쥐고, 지문은 평문
//   HMAC이라 같은 값이면 언제나 같은 지문이 된다.
//
//   기존 클라이언트 ENCRYPT_KEY는 서버로 옮기지 않는다. 별도 키다.
// ═══════════════════════════════════════════════════════════

const TAX_ID_COL = "taxIdentities";
const TAX_ID_TYPE_FOREIGN = "FOREIGN_REGISTRATION_NUMBER";

// [§7·§10] 서버 전용 secret. 클라이언트 ENCRYPT_KEY / FOREIGN_HMAC_SECRET과
//   **모두 다른 값**이어야 한다. 같으면 외국인 uniqueness 지문과 세무 지문이
//   같아져 두 컬렉션이 서로를 조회하는 수단이 된다.
const TAX_ID_ENCRYPT_KEY = process.env.TAX_ID_ENCRYPT_KEY ?? "";
const TAX_ID_HMAC_SECRET = process.env.TAX_ID_HMAC_SECRET ?? "";

/** 사용자에게 보여줄 공통 실패 문구 — 내부 사정을 말하지 않는다. */
const TAX_ID_UNAVAILABLE_MSG = "세무정보 등록을 지금 처리할 수 없습니다. 잠시 후 다시 시도해주세요.";

/**
 * [§8] secret을 검사하고 돌려준다. 하나라도 없거나 형식이 틀리면 **던진다**.
 *
 *   `?? ""` 로 받아 놓고 그대로 진행하면 빈 키로 암호화한 값이 저장된다.
 *   그건 저장 실패보다 나쁘다 — 복호화되지 않는 쓰레기가 신고 자료 자리에
 *   앉는다. 여기서 끊으면 식별번호는 **하나도 저장되지 않는다**.
 *
 * @return {{key: Buffer, hmac: string}} 검증된 키 재료
 */
function srvTaxSecretsOrThrow(): {key: Buffer; hmac: string} {
  if (!TAX_ID_ENCRYPT_KEY || !TAX_ID_HMAC_SECRET) {
    console.error("[taxIdentity] secret 미설정 — fail closed", {
      hasEncryptKey: !!TAX_ID_ENCRYPT_KEY, hasHmac: !!TAX_ID_HMAC_SECRET,
    });
    throw new HttpsError("failed-precondition", TAX_ID_UNAVAILABLE_MSG);
  }
  // [§10] 도메인 분리 — 같은 값이면 지문이 서로를 대체할 수 있게 된다.
  if (TAX_ID_HMAC_SECRET === FOREIGN_HMAC_SECRET) {
    console.error("[taxIdentity] TAX_ID_HMAC_SECRET이 FOREIGN_HMAC_SECRET과 같다 — fail closed");
    throw new HttpsError("failed-precondition", TAX_ID_UNAVAILABLE_MSG);
  }
  let key: Buffer;
  try {
    key = Buffer.from(TAX_ID_ENCRYPT_KEY, "base64");
  } catch (e) {
    console.error("[taxIdentity] ENCRYPT_KEY base64 디코딩 실패 — fail closed");
    throw new HttpsError("failed-precondition", TAX_ID_UNAVAILABLE_MSG);
  }
  if (key.length !== 32) {
    console.error(`[taxIdentity] ENCRYPT_KEY 길이 오류 (${key.length}B, 32B 필요) — fail closed`);
    throw new HttpsError("failed-precondition", TAX_ID_UNAVAILABLE_MSG);
  }
  if (TAX_ID_HMAC_SECRET.length < 32) {
    console.error("[taxIdentity] HMAC_SECRET이 너무 짧다 — fail closed");
    throw new HttpsError("failed-precondition", TAX_ID_UNAVAILABLE_MSG);
  }
  return {key, hmac: TAX_ID_HMAC_SECRET};
}

/**
 * [§7] AES-256-GCM 암호화. 저장 형식 `iv:tag:ciphertext` (각 base64).
 *
 *   GCM을 쓰는 이유: 인증 태그가 있어 변조된 암호문이 복호화 단계에서
 *   조용히 다른 평문이 되지 않는다. legacy CBC에는 그 보장이 없다.
 *
 * @param {string} normalized 정규화된 13자리
 * @return {string} 저장 문자열
 */
function srvEncryptTaxIdentifier(normalized: string): string {
  const {key} = srvTaxSecretsOrThrow();
  const iv = crypto.randomBytes(12);
  const cipher = crypto.createCipheriv("aes-256-gcm", key, iv);
  const ct = Buffer.concat([cipher.update(normalized, "utf8"), cipher.final()]);
  return [
    iv.toString("base64"),
    cipher.getAuthTag().toString("base64"),
    ct.toString("base64"),
  ].join(":");
}

/**
 * [§9] 값 동일성 지문. 같은 번호 → 같은 지문, 다른 번호 → 다른 지문.
 *
 *   이것은 "정부가 인증했다"는 뜻이 **아니다**. 값이 그대로인지만 말한다.
 *
 * @param {string} normalized 정규화된 13자리
 * @return {string} hex
 */
function srvTaxIdentifierFingerprint(normalized: string): string {
  const {hmac} = srvTaxSecretsOrThrow();
  return crypto.createHmac("sha256", hmac)
    .update(normalized, "utf8").digest("hex");
}
const IDENTITY_BASIS_FOREIGN = "FOREIGN_IDENTITY";

// ── [§11·§12] 서버 활성화 게이트 ──────────────────────────────
//
//   클라이언트 Remote Config는 UI를 감출 뿐 보안 경계가 아니다.
//   callable을 직접 부르면 그만이다. 그래서 서버에도 같은 스위치를 둔다.
const TAX_COLLECTION_DOC = "tax_identity_collection";

/**
 * 수집이 켜져 있는가. **읽기 실패도 꺼짐으로 본다.**
 *
 *   장애가 곧 무단 수집이 되지 않게 한다. 모르면 하지 않는다.
 *
 * @return {Promise<boolean>} 활성 여부
 */
async function srvIsTaxIdentityCollectionEnabled(): Promise<boolean> {
  try {
    const snap = await db.collection("app_settings")
      .doc(TAX_COLLECTION_DOC).get();
    return snap.exists && snap.get("enabled") === true;
  } catch (e) {
    console.error("[taxIdentity] 활성화 설정 읽기 실패 — fail closed:", e);
    return false;
  }
}

// ═══════════════════════════════════════════════════════════
// [PII-DOC-R1.1] 외국인 신원 판별 — canonical predicate
//
//   같은 사람의 국적 판정이 mutation마다 달라서는 안 된다. 그런데 실제로
//   달랐다: 지원은 identity evidence로 파생해 정상이었고, 초대 수락과
//   근무 변경 수락은 `users.isForeign`을 읽었다.
//
//   `users.isForeign`은 **writer가 존재하지 않는 필드다.** lib/ 에도
//   functions/ 에도 쓰는 곳이 없다. 항상 undefined이므로 저 두 게이트에서
//   외국인은 늘 내국인으로 분류됐고, 외국인에게는 없는 passVerifiedAt을
//   요구받아 초대를 수락할 수 없었다. 지원은 되는데 초대는 안 되는 비대칭이
//   여기서 나왔다.
//
//   고치는 방법은 그 필드를 채우는 것이 아니라 **읽지 않는 것**이다.
//   국적은 별도로 선언되는 사실이 아니라 이미 가진 신원 증거의 결과다:
//
//     foreignIdentityFingerprint  V3 외국인 (callableFinalizeForeignIdentity)
//     foreignIdNumber             레거시 외국인 (signUp sentinel)
//
//   빈 문자열은 "있음"이 아니다 — 기존 `??` 형태는 빈 fingerprint를 외국인으로
//   읽었다. 길이를 함께 본다.
//
//   ※ `callableRecordTermsConsent`의 active 전환은 이 helper를 쓰지 않는다.
//     거기서 묻는 것은 "외국인인가"가 아니라 "V3 가입이 끝났는가"이고,
//     그건 fingerprint 하나로만 답할 수 있는 다른 질문이다.
// ═══════════════════════════════════════════════════════════
/**
 * 이 사용자가 외국인 신원으로 가입했는가.
 *
 * @param {FirebaseFirestore.DocumentData | undefined} userData users 문서
 * @return {boolean} 외국인이면 true
 */
function srvIsForeignIdentity(
  userData: FirebaseFirestore.DocumentData | undefined
): boolean {
  if (!userData) return false;
  // [ALFIT-AUTH-KAKAO-ONBOARDING.1 · 판정278 §3] 새 흐름 계정(signupSource=kakao_v1)은
  //   **서버가 쓴 서류 분류만** 본다. 'unknown' 은 외국인이 아니지만 내국인 확정도 아니다 —
  //   그 구분이 필요한 reader 는 nationalityStatus 를 직접 읽어 NATIONALITY_UNCONFIRMED 로 막는다.
  //   옛 fingerprint/foreignIdNumber 필드는 새 계정에서 근거로 쓰지 않는다(클라가 심은
  //   foreignIdNumber 로 외국인 분기에 들어가는 경로 차단).
  if (userData["signupSource"] === "kakao_v1") {
    return userData["nationalityStatus"] === "foreign";
  }
  const fp = userData["foreignIdentityFingerprint"];
  const legacy = userData["foreignIdNumber"];
  return (typeof fp === "string" && fp.length > 0) ||
    (typeof legacy === "string" && legacy.length > 0);
}

// ── FOREIGN IDENTITY HMAC 헬퍼 ────────────────────────────────
// FOREIGN_HMAC_SECRET: Firebase Functions 환경변수로 설정 필요.
//   $ firebase functions:secrets:set FOREIGN_HMAC_SECRET
// 배포 전 미설정 시 fingerprint 계산 불가 → callableFinalizeForeignIdentity throw.
const FOREIGN_HMAC_SECRET: string = process.env.FOREIGN_HMAC_SECRET ?? "";

/**
 * 외국인등록번호 HMAC-SHA256 지문 계산.
 * normalized = 하이픈 제거 13자리 숫자 문자열.
 */
function computeForeignIdFingerprint(rawForeignId: string): string {
  if (!FOREIGN_HMAC_SECRET) {
    throw new HttpsError("internal", "FOREIGN_HMAC_SECRET 환경변수가 설정되지 않았습니다.");
  }
  const normalized = rawForeignId.replace(/-/g, "").trim();
  return crypto.createHmac("sha256", FOREIGN_HMAC_SECRET)
    .update(normalized, "utf8")
    .digest("hex");
}

/**
 * [PII-B4-R1.3A] 외국인등록번호 7번째 자리(성별·세기 코드).
 *
 *   5·6 = 1900년대생, 7·8 = 2000년대생. 아래 파생 로직이 쓰는 표와 같다.
 */
const FOREIGN_GENDER_CODES = new Set(["5", "6", "7", "8"]);

/**
 * 외국인등록번호 13자리 형식 검증 (정규화 후).
 * 정규화: 하이픈 제거 + 앞뒤 공백 제거.
 * 반환: 정규화된 13자리 문자열, 또는 null (형식 불일치)
 *
 * [PII-B4-R1.3A] 7번째 자리를 외국인 범위로 좁힌다.
 *
 *   이전 규칙은 "0이 아니면 통과"였다. 그래서 내국인 주민등록번호(1~4)가
 *   외국인 경로를 그대로 지나갔다. 중복 차단 sentinel은 어쨌든 만들어지므로
 *   눈에 띄지 않지만, finalize가 이 자리를 **외국인 규칙으로** 읽어
 *   birthDate·gender를 파생한다. 1~4가 들어오면 생년월일과 성별이
 *   조용히 틀린 값으로 users 문서에 저장된다.
 *
 *   이 함수에서 막는 이유: precheck와 finalize가 둘 다 여기를 첫 관문으로
 *   쓴다. 여기서 끊으면 잘못된 번호가 users에 닿기 전에 끝난다. (§7)
 *
 *   9는 열지 않는다. 구 규칙 코드가 실제로 유통되는지 확인되지 않았고,
 *   파생 표에도 9에 대한 행이 없다. 추측으로 열면 틀린 생년월일이
 *   만들어진다 — 모르는 것은 열지 않는다. (§6)
 */
function normalizeForeignId(rawForeignId: string): string | null {
  if (!rawForeignId || typeof rawForeignId !== "string") return null;
  const normalized = rawForeignId.replace(/-/g, "").trim();
  if (!/^\d{13}$/.test(normalized)) return null;
  if (!FOREIGN_GENDER_CODES.has(normalized[6])) return null;
  return normalized;
}

/** 형식 거부 사유를 사용자에게 설명하는 문구 — 두 호출부가 같은 말을 한다. */
const FOREIGN_ID_FORMAT_MESSAGE =
  "외국인등록번호 형식이 올바르지 않습니다. " +
  "13자리 숫자인지, 뒷자리 첫 숫자가 5~8인지 확인해주세요.";

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  srvHasCurrentTaxDocumentMismatch,
  TAX_ID_COL,
  TAX_ID_TYPE_FOREIGN,
  TAX_ID_UNAVAILABLE_MSG,
  srvTaxSecretsOrThrow,
  srvEncryptTaxIdentifier,
  srvTaxIdentifierFingerprint,
  IDENTITY_BASIS_FOREIGN,
  srvIsTaxIdentityCollectionEnabled,
  srvIsForeignIdentity,
  computeForeignIdFingerprint,
  normalizeForeignId,
  FOREIGN_ID_FORMAT_MESSAGE,
};
