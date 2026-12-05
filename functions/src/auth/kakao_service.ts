// auth/kakao_service.ts — index.ts 에서 기계적으로 옮긴 파일(J46 · common/legal 에서).
import {HttpsError} from "firebase-functions/v2/https";
import * as admin from "firebase-admin";
import {createAuthKakao} from "./auth_kakao";
import {kakaoTokenVerifierHttp, portOneCertReaderHttp} from "./auth_adapters";
import {db} from "../common/firebase";
import {srvPersistNotification} from "../common/notify";

// ═══════════════════════════════════════════════════════════
// [ALFIT-AUTH-KAKAO-ONBOARDING.1] 카카오 1차 가입 — 서버 세대 경계(판정278 clean cutover)
//
//   새 흐름 계정 = users.signupSource == "kakao_v1"(CF writer 전용 · rules 로 클라 쓰기 0).
//   옛 QA 계정은 아이디 로그인만 유지한다. 옛 가입·PASS 재인증·PASS 비밀번호찾기·
//   외국인 가입 finalize·pending→active 는 **서버에서 닫는다**(UI 숨김이 근거가 아님).
//   핸들러 본문은 ./auth_kakao(주입형) — 시험이 같은 원문을 가짜 저장소로 실행한다.
// ═══════════════════════════════════════════════════════════
const authKakaoSvc = createAuthKakao({
  db,
  FieldValue: admin.firestore.FieldValue,
  Timestamp: admin.firestore.Timestamp,
  HttpsError,
  auth: () => admin.auth(),
  kakao: kakaoTokenVerifierHttp,
  portone: portOneCertReaderHttp,
  env: () => process.env,
  now: () => Date.now(),
  notify: (uid, payload) => srvPersistNotification(uid, payload),
});

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  authKakaoSvc,
};
