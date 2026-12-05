// common/consent.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).

/**
 * [CONSENT-R4] 은퇴 판본 — 새 요청·저장 이력 읽기 어느 쪽 근거도 아니다(아래 판본 집합 참조).
 *   상수는 지우지 않는다: 은퇴 판본 요청을 '모르는 값'과 구분해 명시 거절하기 위해서다.
 */
const DOCUMENT_ACCESS_CONSENT_V3 = "2026-09-18-v3";
/** [CONSENT-R4] 은퇴 — 초대 v1(구 초대 문구). */
const DOCUMENT_ACCESS_CONSENT_INVITE_V1 = "2026-10-15-invite-v1";
/**
 * [CONSENT-R4] 새 세대 일반 판본(DRAFT · 발급 금지). 2문단 카드 + 동의 전 '자세히' 상세가 한 판본.
 *   클라이언트 `DocumentAccessConsent.version` 과 같은 문자열이어야 한다.
 */
const DOCUMENT_ACCESS_CONSENT_V4 = "2026-11-18-v4";
/**
 * [CONSENT-R4] 새 세대 초대·제안 판본(DRAFT · 발급 금지). 초대 화면 세 곳 공용.
 *   확정 후 범위·기간은 v4 와 같다 → 신분증 접근창 기준점도 같다(마지막 근무일 + 7일).
 */
const DOCUMENT_ACCESS_CONSENT_INVITE_V2 = "2026-11-18-invite-v2";
/** 채용 검토 목적 열람을 담은 판본 — 이 집합만 지원자 서류 검토를 연다. */
const REVIEW_PURPOSE_CONSENT_VERSIONS = [
  DOCUMENT_ACCESS_CONSENT_V4,
  DOCUMENT_ACCESS_CONSENT_INVITE_V2,
];
/**
 * [INVITE-PREACCEPT] 이 지원서의 동의가 채용 검토 목적 열람을 담는가.
 *
 * @param {FirebaseFirestore.DocumentData} a 지원서
 * @return {boolean} 담으면 true
 */
function srvConsentCoversApplicantReview(
  a: FirebaseFirestore.DocumentData
): boolean {
  return a["documentAccessConsentGiven"] === true &&
    REVIEW_PURPOSE_CONSENT_VERSIONS.includes(
      a["documentAccessConsentVersion"] as string);
}

// ═══════════════════════════════════════════════════════════
// 🪪 신분증 pre-consent auto-grant 접근 창 계산
// ═══════════════════════════════════════════════════════════
// [DS-08B.4] 접근 창은 "사용자가 실제로 본 동의 문구"의 범위를 따른다.
//   v2 "2026-09-12-v2": 확정 시 활성화 → 마지막 근무일 + 7일
//   v1 "2026-08-21-v1" / 버전 없음(legacy): 고지한 대로 확정일 + 7일
// 버전을 올려주지 않는다. 사용자가 보지 않은 문구의 범위를 적용하면
// 고지 없이 접근 기간을 늘리는 것이 된다.
// 7일이라는 duration 자체는 두 버전 공통 — 이번에 바뀐 것은 기준점뿐이다.
const ID_CARD_ACCESS_WINDOW_MS = 7 * 24 * 60 * 60 * 1000;
const DOCUMENT_ACCESS_CONSENT_V1 = "2026-08-21-v1";
const DOCUMENT_ACCESS_CONSENT_V2 = "2026-09-12-v2";
/**
 * [CONSENT-R4] 판본 집합을 **둘로 나눈다**(r4 범위 판정 §5.3·§6).
 *
 *   (1) 새 요청 허용 — 새 명시 동의로 받을 수 있는 판본. 화면마다 하나다:
 *         일반(지원·재지원·확정 후 재동의·재배치 명시 동의) = v4
 *         초대·제안(사전 동의·초대 수락)                     = invite-v2
 *   (2) 저장 이력 읽기 — 이미 저장된 동의를 접근·승계·보존 근거로 인정하는 판본.
 *
 *   출시 전·실사용자 0 전제(사용자 제공 사실)의 단일 전환이므로 구판본은 두 집합 모두에서
 *   뺀다. 구판본 기록은 지우지도 새 판본으로 승격하지도 않는다 — 근거로 쓰지 않을 뿐이다.
 *   은퇴 판본 요청은 '모르는 값'과 구분해 명시 거절한다. 최신 토큰 치환·버전 추론은 0이다.
 */
const RETIRED_DOCUMENT_ACCESS_CONSENT_VERSIONS = [
  DOCUMENT_ACCESS_CONSENT_V1,
  DOCUMENT_ACCESS_CONSENT_V2,
  DOCUMENT_ACCESS_CONSENT_V3,
  DOCUMENT_ACCESS_CONSENT_INVITE_V1,
];
/** (1) 새 요청 — 일반 화면. */
const NEW_REQUEST_CONSENT_VERSION_GENERAL = DOCUMENT_ACCESS_CONSENT_V4;
/** (1) 새 요청 — 초대·제안 화면. */
const NEW_REQUEST_CONSENT_VERSION_INVITE = DOCUMENT_ACCESS_CONSENT_INVITE_V2;
/**
 * (2) 저장 이력 읽기. 원본 신분증 목적 · 확정자 통장사본 · 재배치 승계 · 초대 수락 보존이
 *   이 집합 하나를 본다. 이름은 기존 소비자를 위해 그대로 둔다 — 새 요청 허용 (1)과 다른 집합이다.
 */
const SUPPORTED_DOCUMENT_ACCESS_CONSENT_VERSIONS = [
  DOCUMENT_ACCESS_CONSENT_V4,
  DOCUMENT_ACCESS_CONSENT_INVITE_V2,
];

type SrvConsentRejection = {
  httpCode: "invalid-argument" | "failed-precondition";
  code: string;
  message: string;
};

/**
 * [CONSENT-R4] 새 요청의 판본 판정 — 거절이면 정확한 code 를, 받으면 null.
 *
 *   CONSENT_VERSION_MISSING        판본 없음(구 앱·변조) — 추론하지 않는다
 *   CONSENT_VERSION_UNSUPPORTED    문자열 아님·모르는 값
 *   CONSENT_VERSION_RETIRED        v1·v2·v3·invite-v1
 *   CONSENT_VERSION_SCREEN_MISMATCH 새 세대 판본이지만 이 화면의 판본이 아니다
 *
 * @param {unknown} raw 클라이언트가 보낸 판본
 * @param {string|null} expected 이 화면의 판본. null 이면 새 세대 둘 중 하나인지만 본다.
 * @return {SrvConsentRejection|null} 거절 사유
 */
function srvConsentVersionReject(
  raw: unknown, expected: string | null
): SrvConsentRejection | null {
  const update = "앱을 최신 버전으로 업데이트해주세요.";
  if (raw === undefined || raw === null) {
    return {httpCode: "failed-precondition", code: "CONSENT_VERSION_MISSING",
      message: "서류 접근 동의 문구의 버전이 확인되지 않았습니다. " + update};
  }
  if (typeof raw !== "string") {
    return {httpCode: "invalid-argument", code: "CONSENT_VERSION_UNSUPPORTED",
      message: "지원하지 않는 서류 접근 동의 버전입니다. " + update};
  }
  if (RETIRED_DOCUMENT_ACCESS_CONSENT_VERSIONS.includes(raw)) {
    return {httpCode: "invalid-argument", code: "CONSENT_VERSION_RETIRED",
      message: "지원하지 않는 서류 접근 동의 버전입니다. " + update};
  }
  if (raw !== NEW_REQUEST_CONSENT_VERSION_GENERAL &&
      raw !== NEW_REQUEST_CONSENT_VERSION_INVITE) {
    return {httpCode: "invalid-argument", code: "CONSENT_VERSION_UNSUPPORTED",
      message: "지원하지 않는 서류 접근 동의 버전입니다. " + update};
  }
  if (expected !== null && raw !== expected) {
    return {httpCode: "invalid-argument", code: "CONSENT_VERSION_SCREEN_MISMATCH",
      message: "이 화면의 동의 문구 버전과 맞지 않습니다. " + update};
  }
  return null;
}

/**
 * [CONSENT-R4b] 저장 동의 시각의 유효 ms — `toMillis()` 가 유한 숫자를 줄 때만.
 *
 * @param {unknown} at documentAccessConsentAt
 * @return {number | null} ms
 */
function srvConsentAtValidMs(at: unknown): number | null {
  if (at === undefined || at === null || typeof at !== "object") return null;
  const f = (at as {toMillis?: unknown}).toMillis;
  if (typeof f !== "function") return null;
  let ms: unknown = null;
  try {
    ms = (f as () => unknown).call(at);
  } catch {
    ms = null;
  }
  return typeof ms === "number" && Number.isFinite(ms) ? ms : null;
}

/**
 * [CONSENT-R4b · C-R4-2] 저장된 동의가 **같은 세대의 유효한 동의**인가 — 동의 전용 writer 의
 *   중복 판정과 초대 수락 보존 판정이 같은 함수를 쓴다(두 writer 의 '유효' 의미를 하나로).
 *   Given === true ∧ 판본 ∈ 저장 이력 읽기 집합 ∧ At 유효 ∧ At ≤ now.
 *
 * @param {FirebaseFirestore.DocumentData} a 지원서
 * @param {number} nowMs 판정 시각
 * @return {{valid: boolean, reason: string}} 판정
 */
function srvConsentValidSameGeneration(
  a: FirebaseFirestore.DocumentData, nowMs: number
): {valid: boolean; reason: string} {
  const g = a["documentAccessConsentGiven"];
  const v = a["documentAccessConsentVersion"];
  const at = a["documentAccessConsentAt"];
  if (g !== true) return {valid: false, reason: g === undefined ? "NONE" : "GIVEN_NOT_TRUE"};
  if (typeof v !== "string") return {valid: false, reason: "VERSION_MISSING"};
  if (!SUPPORTED_DOCUMENT_ACCESS_CONSENT_VERSIONS.includes(v)) {
    return {valid: false, reason: "VERSION_OTHER_GENERATION"};
  }
  if (at === undefined || at === null) return {valid: false, reason: "AT_MISSING"};
  const ms = srvConsentAtValidMs(at);
  if (ms === null) return {valid: false, reason: "AT_MALFORMED"};
  if (ms > nowMs) return {valid: false, reason: "AT_FUTURE"};
  return {valid: true, reason: "SAME_GENERATION_VALID"};
}

/**
 * [CONSENT-R4b] 덮어쓰기 전 기존 동의 값 — 이력 한 줄에 남길 증거(**형식이 맞는 값만**).
 *   Given · 판본(64자) · At ms(형식오류면 표시만) · 출처(64자) · 승계 parent(128자).
 *   모든 원시값의 보존이 아니다. 별도 사건 저장소는 만들지 않는다(r4 감사 C-R4-2).
 *
 * @param {FirebaseFirestore.DocumentData} fresh 트랜잭션이 읽은 지원서
 * @return {Record<string, unknown>} prev* 필드. 기존 값이 없으면 빈 객체.
 */
function srvPrevConsentEvidence(
  fresh: FirebaseFirestore.DocumentData
): Record<string, unknown> {
  const out: Record<string, unknown> = {};
  const g = fresh["documentAccessConsentGiven"];
  const v = fresh["documentAccessConsentVersion"];
  const at = fresh["documentAccessConsentAt"];
  const src = fresh["documentAccessConsentSource"];
  const from = fresh["documentAccessConsentInheritedFrom"];
  if (typeof g === "boolean") out["prevConsentGiven"] = g;
  if (typeof v === "string") out["prevConsentVersion"] = v.slice(0, 64);
  if (at !== undefined && at !== null) {
    const ms = srvConsentAtValidMs(at);
    if (ms !== null) out["prevConsentAtMs"] = ms;
    else out["prevConsentAtMalformed"] = true;
  }
  if (typeof src === "string") out["prevConsentSource"] = src.slice(0, 64);
  if (typeof from === "string") out["prevConsentInheritedFrom"] = from.slice(0, 128);
  return out;
}

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  DOCUMENT_ACCESS_CONSENT_V4,
  DOCUMENT_ACCESS_CONSENT_INVITE_V2,
  srvConsentCoversApplicantReview,
  ID_CARD_ACCESS_WINDOW_MS,
  NEW_REQUEST_CONSENT_VERSION_GENERAL,
  NEW_REQUEST_CONSENT_VERSION_INVITE,
  SUPPORTED_DOCUMENT_ACCESS_CONSENT_VERSIONS,
  srvConsentVersionReject,
  srvConsentValidSameGeneration,
  srvPrevConsentEvidence,
};
