// notification/shared.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import * as admin from "firebase-admin";
import * as crypto from "crypto";
import {db} from "../common/firebase";

// ═══════════════════════════════════════════════════════════
// 🔔 알림 생성 시 FCM 푸시 자동 발송 (onCreate 트리거)
// ═══════════════════════════════════════════════════════════

// ═══════════════════════════════════════════════════════════
// [N3 · AUD-11] FCM 토큰 소유 단일화 — 한 기기 토큰 = 한 계정
// ═══════════════════════════════════════════════════════════
//   예전: 앱이 users/{uid}.fcmTokens 에 직접 추가했고(최대 5) 다른 계정에 같은 토큰이 있는지 아무도 보지 않았다.
//     같은 토큰이 두 계정 배열에 있으면 두 계정 알림이 모두 그 기기에 OS 표시로 떴다(notification 블록).
//   이제: 등록·해제는 서버 callable 하나로, 소유 색인 fcm_token_owners/{sha256(token)} 과 users 배열을 **한 거래**로 맞춘다.
//     · 등록: 같은 토큰을 가진 다른 계정 배열·legacy fcmToken 에서 지우고 → 색인 주인 = 호출자 → 호출자 배열 끝에 추가(최대 5 · 오래된 것부터 축출,
//       축출 토큰의 색인도 주인이 호출자면 지운다).
//       [N3E · 판정307] 지금은 지우지 않고 해제와 같은 '닫힘'으로 남긴다(그 토큰의 세대 장벽 보존) — 아래 등록 callable 주석.
//     · 해제: 호출자 배열·legacy 에서만 지우고, 색인은 **주인이 호출자일 때만** 지운다(늦게 온 옛 세션 로그아웃이 새 주인을 지우지 않는다).
//     · [N3R · 판정303r A1] 위 두 줄은 1차 설명이다. 지금은 기기 세션 세대(sessionSeq)·세션 id 로 서버 수락 순서를 정한다 — 아래 callable 주석.
//     · 발송(일반 알림 · 근무 리마인더 둘 다): 색인이 있으면 주인 == 수신자만, 색인이 없는 옛 토큰은 다른 계정 보유가 0 일 때만 보낸다
//       (여러 계정이 가진 옛 토큰은 주인을 모른다 — 보내지 않는다. 다음 등록 때 정리된다).
//       [SRVFIX1 · defect1 §7 · 2026-12-02] 색인이 없는 토큰은 **보내지 않는다**(다른 계정 보유 0 이어도) — 소유를 증명하지 못한
//       토큰에 개인정보 알림을 보내던 fail-open 제거. 수신자 문서에서도 지운다(거래 재확인 정리). 옛 APK 호환 기간 0(DEV 시험 데이터뿐 ·
//       새 앱은 로그인·토큰 갱신마다 callableRegisterFcmToken 으로 색인을 만든다 → 다음 로그인에서 다시 붙는다).
const FCM_TOKEN_OWNER_COL = "fcm_token_owners";
function srvFcmTokenKey(token: string): string {
  return crypto.createHash("sha256").update(token, "utf8").digest("hex");
}

/**
 * 발송 직전 토큰 소유 검증 — 수신자 소유로 확인된 토큰만 돌려준다(읽기만 · 실패는 호출자에게 던진다).
 * @param {string} uid 수신자 uid
 * @param {string[]} tokens 수신자 문서의 후보 토큰(중복 제거된 것)
 * @param {string} label 로그 이름
 * @return {Promise<{send: string[], foreign: string[], ambiguous: number}>} 보낼 것 · 정리할 것(다른 계정 소유 · 닫힘 · 색인 없음) · 색인 없음 수
 */
async function srvFilterOwnedFcmTokens(
  uid: string, tokens: string[], label: string
): Promise<{send: string[]; foreign: string[]; ambiguous: number}> {
  const send: string[] = [];
  const foreign: string[] = [];
  let ambiguous = 0;
  if (tokens.length === 0) return {send, foreign, ambiguous};
  const snaps = await db.getAll(...tokens.map((t) => db.collection(FCM_TOKEN_OWNER_COL).doc(srvFcmTokenKey(t))));
  let owned = 0;
  snaps.forEach((s, i) => {
    // [SRVFIX1] 색인 없음 = 소유 미증명 → 발송 0 · 정리 대상(foreign 과 같은 경로 · 정리 거래가 '지금도 색인 없음'을 다시 본다).
    if (!s.exists) { ambiguous++; foreign.push(tokens[i]); }
    else if (s.get("uid") === uid && s.get("closed") !== true) send.push(tokens[i]); // [N3R] 닫힌 색인(uid null)은 남의 것으로 본다
    else { owned++; foreign.push(tokens[i]); }
  });
  if (foreign.length > 0) {
    console.warn(`[${label}] 발송 제외 — 다른 계정 소유·닫힌 토큰 ${owned} · 소유 미증명(색인 없음) ${ambiguous} (uid=${uid})`);
  }
  return {send, foreign, ambiguous};
}

/**
 * 다른 계정 소유로 확인된 토큰을 수신자 문서에서 지운다(best-effort · 실패는 로그만).
 *   [N3R · 판정303r A1] 필터가 본 목록을 그대로 믿지 않는다 — 거래 안에서 색인·수신자 문서를 다시 읽어
 *   **지금도** 수신자 소유가 아닌(다른 uid · 닫힘) 토큰만 지운다. 그 사이 재등록된 현재 토큰은 남는다.
 *   [SRVFIX1] 색인이 지금도 없는 토큰(소유 미증명)도 지운다 — 그 사이 수신자 등록으로 색인이 생겼으면(주인 = 수신자 · 열림) 남는다.
 * @param {string} uid 수신자 uid
 * @param {string[]} foreign 필터가 다른 계정 소유로 본 토큰
 * @param {string | undefined} legacyToken (호환 인자 · 거래 안에서 다시 읽는다)
 * @return {Promise<void>} 끝
 */
async function srvDropForeignFcmTokens(uid: string, foreign: string[], legacyToken: string | undefined): Promise<void> {
  if (foreign.length === 0) return;
  void legacyToken;
  const userRef = db.collection("users").doc(uid);
  const refs = foreign.map((t) => db.collection(FCM_TOKEN_OWNER_COL).doc(srvFcmTokenKey(t)));
  await db.runTransaction(async (tx) => {
    const [userSnap, ...ownerSnaps] = await Promise.all([tx.get(userRef), ...refs.map((r) => tx.get(r))]);
    if (!userSnap.exists) return;
    const stillForeign = foreign.filter((_, i) => {
      const s = ownerSnaps[i];
      return !s.exists || s.get("uid") !== uid || s.get("closed") === true; // [SRVFIX1] 색인 없음도 정리
    });
    if (stillForeign.length === 0) return;
    const upd: Record<string, unknown> = {fcmTokens: admin.firestore.FieldValue.arrayRemove(...stillForeign)};
    const curLegacy = userSnap.get("fcmToken");
    if (typeof curLegacy === "string" && stillForeign.includes(curLegacy)) upd.fcmToken = admin.firestore.FieldValue.delete();
    tx.update(userRef, upd);
  }).catch((e) => console.error(`[FCM 소유] 다른 계정 토큰 정리 실패 uid=${uid}:`, e));
}

// [RETRY-OVERLAP 2026-10-27] 스케줄러 사건 알림 id — 종류 + 대상 문서 + 그 사건을 가르는 키.
//   같은 사건의 재실행·겹친 실행은 같은 문서로 수렴하고(덮어써도 onDocumentCreated 는 다시 보내지 않는다),
//   다른 사건(재지원 뒤 다시 취소, 새 게시 기간, 새 리컨펌 회차, 새 퇴사·해지 요청)은 다른 문서가 된다.
function srvSchedulerEventNotificationId(kind: string, docId: string, eventKey: string): string {
  return `${kind}_${docId}_${eventKey}`;
}

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  FCM_TOKEN_OWNER_COL,
  srvFcmTokenKey,
  srvFilterOwnedFcmTokens,
  srvDropForeignFcmTokens,
  srvSchedulerEventNotificationId,
};
