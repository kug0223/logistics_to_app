// auth/session.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import * as admin from "firebase-admin";
import {allowDuringAccountDeletion, onCall} from "../common/callable";
import {requireAuth} from "../common/guard";

// ── revokeUserSession ───────────────────────────────────
// 본인 세션 무효화 — 비밀번호 변경 후 다른 기기 강제 로그아웃
// [AUTH-M1] 클라이언트 updatePassword()는 다른 기기 리프레시 토큰을 무효화하지 않음.
//   Admin SDK를 통해 revokeRefreshTokens를 호출해야 다른 기기 세션이 만료됨.
export const revokeUserSession = onCall(
  allowDuringAccountDeletion({region: "asia-northeast3", enforceAppCheck: true}),
  async (request) => {
    // [J06] 공용 인증 확인 — 거절 code unauthenticated 그대로, 문구만 '로그인이 필요합니다.'로 통일.
    const uid = requireAuth(request);
    await admin.auth().revokeRefreshTokens(uid);
    return {success: true};
  }
);
