// auth/signup.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {HttpsError} from "firebase-functions/v2/https";
import {allowDuringAccountDeletion, onCall} from "../common/callable";
import {srvLegacyClosed} from "../common/errors";
import {authKakaoSvc} from "./kakao_service";

// ── verifyPassAuth ───────────────────────────────────────
// [ALFIT-AUTH-KAKAO-ONBOARDING.1 §2.3] KG(PortOne V1) 결과 확인 — 새 목적 두 가지.
//   signup           : {sessionId, secret, imp_uid} → 가입 세션에 결합(서버 requestId·세대·역할)
//   account_deletion : {imp_uid} + 로그인 → deletionReauthProofs/{uid} (10분)
//   register · reauth · resetPassword(옛 목적) → 닫힘.
// Secrets: PORTONE_IMP_KEY, PORTONE_IMP_SECRET, CI_HMAC_KEY_V1 — 이 함수에만 주입한다.
//   키는 **핸들러 안에서** 읽어 넘긴다(Secret 주입 시점 · cold start).
//   이 함수는 users 를 쓰지 않는다 — 인증 결과가 곧 계정 상태가 되지 않는다.
//   CI 원문은 메모리에서만 쓰고, 저장되는 것은 용도 구분 HMAC(`ci1_…`)뿐이다.
export const verifyPassAuth = onCall(
  allowDuringAccountDeletion({
    region: "asia-northeast3",
    enforceAppCheck: false,
    secrets: ["PORTONE_IMP_KEY", "PORTONE_IMP_SECRET", "CI_HMAC_KEY_V1"],
  }),
  async (request) => {
    const {purpose} = (request.data ?? {}) as {purpose?: string};
    if (purpose === "register") throw srvLegacyClosed("LEGACY_SIGNUP_CLOSED");
    if (purpose === "reauth" || purpose === "resetPassword") {
      throw srvLegacyClosed("LEGACY_PASS_FLOW_CLOSED");
    }
    if (purpose !== "signup" && purpose !== "account_deletion") {
      throw new HttpsError("invalid-argument", "purpose가 올바르지 않습니다.");
    }
    const isMock = process.env.AUTH_MOCK_MODE === "true";
    // [X1 실기기 2026-11-26] Secret 등록 때 붙여넣기 줄바꿈(CR/LF)이 값에 섞여 PortOne 토큰이 401 로 거부됐다
    //   (PORTONE_UNAVAILABLE). 세 Secret 모두 앞뒤 공백을 지워 쓴다 — 키 안쪽 공백은 없다(확인). 빈 값은 미설정과 같다.
    const impKey = process.env.PORTONE_IMP_KEY?.trim() || undefined;
    const impSecret = process.env.PORTONE_IMP_SECRET?.trim() || undefined;
    if (!isMock && (!impKey || !impSecret)) {
      throw new HttpsError("internal",
        "PORTONE_NOT_CONFIGURED PortOne 인증 설정이 없습니다. 환경 변수를 확인하세요.",
        {reason: "PORTONE_NOT_CONFIGURED"});
    }
    const keys = {impKey, impSecret, ciHmacKey: process.env.CI_HMAC_KEY_V1?.trim() || undefined};
    return purpose === "signup" ?
      authKakaoSvc.verifyPassSignup(request, keys) :
      authKakaoSvc.verifyPassDeletion(request, keys);
  }
);

// ── finalizeRegistration — 닫힘(옛 클라 가입 완료 · K2 종결) ─────────
export const finalizeRegistration = onCall(
  {region: "asia-northeast3", enforceAppCheck: false},
  async () => {
    throw srvLegacyClosed("LEGACY_SIGNUP_CLOSED");
  }
);

// ── finalizePassReauth — 닫힘(옛 SHA ciHash 재인증 · K1 종결) ────────
//   옛 QA 의 홈 PASS 복구 배너는 이 거절을 받는다. 새 계정은 가입 때 KG 로
//   passVerifiedAt 을 가지므로 배너 조건(UM.needsPassAuthRecovery)이 성립하지 않는다.
export const finalizePassReauth = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async () => {
    throw srvLegacyClosed("LEGACY_PASS_FLOW_CLOSED");
  }
);

// ── 새 가입·로그인 callable(§2.1~2.5) ─────────────────────
// 계약: records/work/auth-kakao-1/server_api_1.md
const AK_OPTS = {region: "asia-northeast3", enforceAppCheck: true} as const;
// [판정281] caller uid 를 쓰지 않는 bearer-secret 가입 callable · 탈퇴 재확인 — 탈퇴 중에도 허용.
//   StartAddRole(로그인 uid 로 역할 추가)은 AK_OPTS 그대로 — 공통 판정 대상.
const AK_DELETION_SAFE_OPTS = () =>
  allowDuringAccountDeletion({region: "asia-northeast3", enforceAppCheck: true});
export const callableAuthKakao = onCall(AK_DELETION_SAFE_OPTS(),
  async (request) => authKakaoSvc.authKakao(request));
export const callableSignupSessionGet = onCall(AK_DELETION_SAFE_OPTS(),
  async (request) => authKakaoSvc.sessionGet(request));
export const callableSignupSessionSetPurpose = onCall(AK_DELETION_SAFE_OPTS(),
  async (request) => authKakaoSvc.sessionSetPurpose(request));
export const callableSignupSessionConsent = onCall(AK_DELETION_SAFE_OPTS(),
  async (request) => authKakaoSvc.sessionConsent(request));
export const callableSignupSessionPrepareCertification = onCall(AK_DELETION_SAFE_OPTS(),
  async (request) => authKakaoSvc.sessionPrepareCertification(request));
export const callableSignupSessionCancel = onCall(AK_DELETION_SAFE_OPTS(),
  async (request) => authKakaoSvc.sessionCancel(request));
export const callableSignupSessionStartAddRole = onCall(AK_OPTS,
  async (request) => authKakaoSvc.sessionStartAddRole(request));
export const callableCompleteSignup = onCall(AK_DELETION_SAFE_OPTS(),
  async (request) => authKakaoSvc.completeSignup(request));
export const callableSignupFinalizeAuth = onCall(AK_DELETION_SAFE_OPTS(),
  async (request) => authKakaoSvc.finalizeAuth(request));
export const callableDeletionReauthStart = onCall(AK_DELETION_SAFE_OPTS(),
  async (request) => authKakaoSvc.deletionReauthStart(request));
