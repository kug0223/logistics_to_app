// notification/fcm.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {onDocumentCreated} from "firebase-functions/v2/firestore";
import {HttpsError} from "firebase-functions/v2/https";
import * as admin from "firebase-admin";
import {onCall} from "../common/callable";
import {srvEventDocRef} from "../common/errors";
import {db} from "../common/firebase";
import {
  FCM_TOKEN_OWNER_COL,
  srvDropForeignFcmTokens,
  srvFcmTokenKey,
  srvFilterOwnedFcmTokens,
} from "./shared";
import {requireAuth} from "../common/guard";
const FCM_TOKENS_MAX = 5;
function srvAssertFcmTokenShape(token: unknown): string {
  if (typeof token !== "string" || token.length < 16 || token.length > 4096 || !/^[\x21-\x7e]+$/.test(token)) {
    throw new HttpsError("invalid-argument", "알림 토큰 형식이 올바르지 않습니다.", {code: "FCM_TOKEN_INVALID"});
  }
  return token;
}

/** [N3R] 등록·해제 요청의 기기 세션 — 세션 id(로그인마다 새로) · 세대(그 기기에서 단조 증가). 형식이 틀리면 거절. */
function srvAssertFcmSession(data: Record<string, unknown> | undefined): {sessionId: string; seq: number} {
  const sessionId = data?.["sessionId"];
  const seq = data?.["sessionSeq"];
  if (typeof sessionId !== "string" || !/^[A-Za-z0-9_-]{8,128}$/.test(sessionId) ||
      typeof seq !== "number" || !Number.isSafeInteger(seq) || seq < 0) {
    throw new HttpsError("invalid-argument", "알림 등록 세션 정보가 올바르지 않습니다.", {code: "FCM_SESSION_INVALID"});
  }
  return {sessionId, seq};
}
/** [N3R] 색인의 세대(1차 색인·옛 문서는 -1 = 어떤 요청보다 옛 것). */
function srvFcmOwnerSeq(s: FirebaseFirestore.DocumentSnapshot): number {
  const v = s.exists ? s.get("sessionSeq") : undefined;
  return typeof v === "number" && Number.isFinite(v) ? v : -1;
}

// ── [N3 · AUD-11] callableRegisterFcmToken — 이 기기 토큰을 호출자 계정 소유로 등록 ──
//   입력 {token, sessionId, sessionSeq}. 출력 {success, accepted, movedFrom, evicted} — 토큰 원문은 돌려주지 않는다.
//   [N3R] 수락 = 색인 없음 · 더 새 세대 · (같은 세대 && 같은 세션 && 닫히지 않음). 아니면 쓰기 0 · accepted false(옛 세션의 늦은 등록).
//   [N3E · 판정307 F307-N3-EVICT-FENCE] 최대 5 축출은 축출 토큰의 색인을 **지우지 않고 닫는다**(해제와 같은 장벽 · 그 토큰 자신의 세대 유지).
//     색인을 지우면 '색인 없음' 분기가 그 토큰의 옛 세대 지연 등록을 다시 받아들인다. 장벽을 지우는 정리(GC) 경로는 없다(누적 = 토큰당 문서 1).
//   탈퇴 진행 중(tombstone) 계정은 공통 진입 판정이 막는다(허용 목록 변경 0).
export const callableRegisterFcmToken = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const uid = requireAuth(request);
    const reqData = request.data as Record<string, unknown> | undefined;
    const token = srvAssertFcmTokenShape(reqData?.["token"]);
    const {sessionId, seq} = srvAssertFcmSession(reqData);
    const ownerRef = db.collection(FCM_TOKEN_OWNER_COL).doc(srvFcmTokenKey(token));
    const userRef = db.collection("users").doc(uid);
    const r = await db.runTransaction(async (tx) => {
      const [ownerSnap, userSnap] = await Promise.all([tx.get(ownerRef), tx.get(userRef)]);
      if (!userSnap.exists) {
        throw new HttpsError("failed-precondition", "사용자 정보를 찾을 수 없습니다.", {code: "USER_NOT_FOUND"});
      }
      const ownerSeq = srvFcmOwnerSeq(ownerSnap);
      const accept = !ownerSnap.exists || seq > ownerSeq ||
        (seq === ownerSeq && ownerSnap.get("sessionId") === sessionId && ownerSnap.get("closed") !== true);
      if (!accept) return {accepted: false, movedFrom: 0, evicted: 0, capped: false};
      // 같은 토큰을 가진 다른 계정 — 색인 주인뿐 아니라 옛 직접 쓰기로 남은 계정(legacy 단일 필드 포함)까지 거래 안에서 본다.
      const [byArr, byLegacy] = await Promise.all([
        tx.get(db.collection("users").where("fcmTokens", "array-contains", token).limit(20)),
        tx.get(db.collection("users").where("fcmToken", "==", token).limit(20)),
      ]);
      const others = new Map<string, FirebaseFirestore.DocumentData>();
      for (const d of [...byArr.docs, ...byLegacy.docs]) if (d.id !== uid) others.set(d.id, d.data());
      const cur = userSnap.data()!;
      const curTokens = (Array.isArray(cur.fcmTokens) ? cur.fcmTokens : [])
        .filter((t: unknown): t is string => typeof t === "string" && t.length > 0 && t !== token);
      const next = [...new Set(curTokens), token];
      const cut = Math.max(0, next.length - FCM_TOKENS_MAX);
      const evicted = next.slice(0, cut);
      const kept = next.slice(cut);
      const evictedRefs = evicted.map((t) => db.collection(FCM_TOKEN_OWNER_COL).doc(srvFcmTokenKey(t)));
      const evictedSnaps = evictedRefs.length > 0 ? await tx.getAll(...evictedRefs) : [];
      // ── 쓰기(읽기 모두 끝난 뒤) ──
      for (const [ouid, od] of others) {
        const upd: Record<string, unknown> = {fcmTokens: admin.firestore.FieldValue.arrayRemove(token)};
        if (od.fcmToken === token) upd.fcmToken = admin.firestore.FieldValue.delete();
        tx.update(db.collection("users").doc(ouid), upd);
      }
      // [N3E] 축출 = 닫힘(uid null · closed true). sessionId·sessionSeq 는 merge 로 남긴다 — 등록 기기(다른 토큰)의 세대를 대입하지 않는다.
      //   주인이 호출자인 열린 색인만 닫는다(다른 계정 주인 · 이미 닫힘 · 색인 없는 옛 토큰은 무변경).
      evictedSnaps.forEach((s, i) => {
        if (s.exists && s.get("uid") === uid) {
          tx.set(evictedRefs[i], {uid: null, closed: true, updatedAt: admin.firestore.FieldValue.serverTimestamp()}, {merge: true});
        }
      });
      const ownerDoc: Record<string, unknown> = {uid, sessionId, sessionSeq: seq, closed: false,
        updatedAt: admin.firestore.FieldValue.serverTimestamp()};
      if (!ownerSnap.exists) ownerDoc.createdAt = admin.firestore.FieldValue.serverTimestamp();
      tx.set(ownerRef, ownerDoc, {merge: true});
      tx.update(userRef, {
        fcmTokens: kept,
        fcmToken: token, // 하위 호환 — 마지막 토큰 단일 필드(옛 앱 동작과 같다)
        fcmTokenUpdatedAt: admin.firestore.FieldValue.serverTimestamp(),
      });
      return {accepted: true, movedFrom: others.size, evicted: evicted.length, capped: byArr.size >= 20 || byLegacy.size >= 20};
    });
    if (!r.accepted) console.log(`[FCM 등록] 옛 세션의 늦은 등록 — 수락 0 uid=${uid}`);
    if (r.capped) console.warn(`[FCM 등록] 같은 토큰 보유 계정이 20 이상 — 일부만 정리됐을 수 있다 uid=${uid}`);
    if (r.movedFrom > 0) console.log(`[FCM 등록] 다른 계정 ${r.movedFrom}곳에서 토큰 소유를 옮겼다 uid=${uid}`);
    return {success: true, accepted: r.accepted, movedFrom: r.movedFrom, evicted: r.evicted};
  }
);

// ── [N3 · AUD-11] callableUnregisterFcmToken — 로그아웃 등에서 이 기기 토큰을 호출자 계정에서 뗀다 ──
//   입력 {token, sessionId, sessionSeq}. [N3R] 그 세대가 색인 이상(또는 색인 없음)이면 색인을 '닫힘'(uid null · 그 세션·세대 유지)으로 쓰고
//   호출자 배열에서 지운다 → 같은 세션의 늦은 등록·옛 세대 등록은 이후 모두 거절된다.
//   옛 세대의 늦은 해제는 새 주인(같은 계정의 새 세션 · 다른 계정)을 건드리지 않고, 다른 계정이 주인이면 호출자 배열의 남은 사본만 정리한다.
export const callableUnregisterFcmToken = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const uid = requireAuth(request);
    const reqData = request.data as Record<string, unknown> | undefined;
    const token = srvAssertFcmTokenShape(reqData?.["token"]);
    const {sessionId, seq} = srvAssertFcmSession(reqData);
    const ownerRef = db.collection(FCM_TOKEN_OWNER_COL).doc(srvFcmTokenKey(token));
    const userRef = db.collection("users").doc(uid);
    const closed = await db.runTransaction(async (tx) => {
      const [ownerSnap, userSnap] = await Promise.all([tx.get(ownerRef), tx.get(userRef)]);
      const newer = !ownerSnap.exists || seq >= srvFcmOwnerSeq(ownerSnap);
      const removeOwn = newer || (ownerSnap.exists && ownerSnap.get("uid") !== uid);
      if (userSnap.exists && removeOwn) {
        const upd: Record<string, unknown> = {fcmTokens: admin.firestore.FieldValue.arrayRemove(token)};
        if (userSnap.get("fcmToken") === token) upd.fcmToken = admin.firestore.FieldValue.delete();
        tx.update(userRef, upd);
      }
      if (newer) {
        tx.set(ownerRef, {uid: null, sessionId, sessionSeq: seq, closed: true,
          updatedAt: admin.firestore.FieldValue.serverTimestamp()}, {merge: true});
      }
      return newer;
    });
    return {success: true, ownerRemoved: closed};
  }
);

export const onNotificationCreated = onDocumentCreated(
  {
    document: "users/{userId}/notifications/{notificationId}",
    region: "asia-northeast3",
    // [L56 · I7] 전량 transient 실패·예외는 throw → platform 재시도. 1시간 넘은 이벤트는 재시도하지 않는다(아래).
    retry: true,
  },
  async (event) => {
    const fcmEventAgeMs = Date.now() - Date.parse(event.time ?? "");
    if (Number.isFinite(fcmEventAgeMs) && fcmEventAgeMs > 60 * 60 * 1000) {
      console.warn(`⚠️ [알림 트리거] 이벤트 1시간 초과 — 재시도 중단: ${event.params.notificationId}`);
      return;
    }
    const snapshot = event.data;
    if (!snapshot) {
      console.log("⚠️ [알림 트리거] 데이터 없음");
      return;
    }

    const notificationData = snapshot.data();
    // [N2 · D296-FCM-01] 경로는 이벤트 본문의 문서 ref — params 는 비 ASCII 알림 id 에서 원래 id 와 달라진다.
    const notifRef = srvEventDocRef([snapshot],
      `users/${event.params.userId}/notifications/${event.params.notificationId}`, "알림 트리거", event.params.notificationId);
    const notificationId = notifRef.id;
    // userId 는 경로(문서 ref 의 부모 문서)에서 — 문서 내 필드보다 신뢰성 높음
    const userId = notifRef.parent.parent?.id ?? (event.params.userId as string);
    const title = notificationData.title as string | undefined;
    const body = notificationData.body as string | undefined;
    const type = notificationData.type as string | undefined;

    if (!title) {
      console.log("⚠️ [알림 트리거] 필수 필드 누락");
      return;
    }

    // 근무 리마인더는 masterScheduler에서 이미 FCM 발송하므로 스킵
    if (type === "workReminder") {
      console.log("ℹ️ [알림 트리거] workReminder는 스킵 (이미 발송됨)");
      return;
    }

    // [FCM-BUG-A] 멱등성: fcmSent 여부 확인만 트랜잭션으로 처리, 플래그 저장은 발송 성공 후로 이동
    // (이전 패턴: 플래그 선저장 → FCM 실패 시 재시도 불가 → 알림 영구 누락)
    // (새 패턴: 발송 성공 후 플래그 저장 → 극히 드문 중복 발송 가능하나 누락 방지가 더 중요)
    // [L56 · I7] 발송 점유(claim) — 동시 실행(trigger 중복 전달·재시도 겹침)이 같은 알림을 둘 다 보내지 않게.
    //   claim 은 2분 뒤 만료된다(발송 중 죽은 실행이 영구히 막지 않게). 정확히 1회 전달을 주장하지 않는다.
    const fcmClaimNowMs = Date.now();
    // [N2 · D296-FCM-01] '문서 없음'·'이미 발송'·'다른 실행 점유'를 나눈다(예전: 셋 다 '이미 발송됨' 로그 — 경로 오류가 숨었다).
    const fcmClaim = await db.runTransaction(async (tx): Promise<"MISSING" | "SENT" | "BUSY" | "CLAIMED"> => {
      const doc = await tx.get(notifRef);
      if (!doc.exists) return "MISSING";  // 계정 삭제 등으로 문서 삭제됨 — FCM 발송 불필요
      if (doc.data()?.fcmSent === true) return "SENT";
      const claim = doc.data()?.fcmClaimUntil as admin.firestore.Timestamp | undefined;
      if (claim && typeof claim.toMillis === "function" && claim.toMillis() > fcmClaimNowMs) return "BUSY";
      tx.update(notifRef, {fcmClaimUntil: admin.firestore.Timestamp.fromMillis(fcmClaimNowMs + 2 * 60 * 1000)});
      return "CLAIMED";
    });
    if (fcmClaim === "MISSING") {
      console.warn(`⚠️ [알림 트리거] 알림 문서 없음 — 발송 0(삭제됨): ${notificationId}`);
      return;
    }
    if (fcmClaim === "SENT") {
      console.log(`ℹ️ [알림 트리거] 이미 발송됨 (스킵): ${notificationId}`);
      return;
    }
    if (fcmClaim === "BUSY") {
      console.log(`ℹ️ [알림 트리거] 다른 실행이 발송 중 (스킵): ${notificationId}`);
      return;
    }

    // FCM 푸시 발송
    try {
      const userDoc = await db.collection("users").doc(userId).get();
      if (!userDoc.exists) {
        console.log(`⚠️ [알림 트리거] 사용자 없음: ${userId}`);
        return;
      }

      const userData = userDoc.data();

      // 알림 카테고리별 수신 설정 체크
      const notifPrefs = userData?.notifPrefs as Record<string, boolean> | undefined;
      if (notifPrefs) {
        const category = _getNotifCategory(type ?? "");
        if (category && notifPrefs[category] === false) {
          console.log(`ℹ️ [알림 트리거] FCM 스킵 (수신 차단): ${userId}, type=${type}, category=${category}`);
          return;
        }
      }

      // fcmTokens 배열 우선, 없으면 단일 fcmToken으로 폴백 (하위 호환)
      const tokenArray = userData?.fcmTokens as string[] | undefined;
      const singleToken = userData?.fcmToken as string | undefined;
      // [F004] 중복 토큰 제거 — 동일 기기 재등록 등으로 배열에 중복 항목이 있을 경우 전송 실패 방지
      const fcmTokens: string[] = [...new Set(tokenArray && tokenArray.length > 0
        ? tokenArray
        : (singleToken ? [singleToken] : []))];

      if (fcmTokens.length === 0) {
        console.log(`⚠️ [알림 트리거] FCM 토큰 없음: ${userId}`);
        return;
      }
      // [N3 · AUD-11] 발송 직전 소유 검증 — 다른 계정이 쓰는 기기(같은 토큰)로 이 계정 알림이 OS 표시되지 않게.
      //   검증 읽기 실패는 아래 catch → 점유 해제 + throw(재시도). 다른 계정 소유 토큰은 이 계정 문서에서 지운다.
      //   [SRVFIX1] 색인 없는 토큰(소유 미증명)도 발송 0 · 같은 정리 경로로 지운다.
      const fcmOwned = await srvFilterOwnedFcmTokens(userId, fcmTokens, "알림 트리거");
      await srvDropForeignFcmTokens(userId, fcmOwned.foreign, singleToken);
      const sendTokens = fcmOwned.send;
      if (sendTokens.length === 0) {
        console.log(`⚠️ [알림 트리거] 이 계정 소유로 확인된 FCM 토큰 없음 — 발송 0: ${userId}`);
        await notifRef.update({fcmClaimUntil: admin.firestore.FieldValue.delete()}).catch(() => undefined);
        return;
      }

      // data 필드 준비 (문자열만 허용)
      const fcmData: Record<string, string> = {
        notificationId: notificationId,
        type: type || "general",
      };

      // 추가 data 필드가 있으면 병합 — FCM data payload 4KB 한계 초과 방지
      if (notificationData.data) {
        const extraData = notificationData.data as Record<string, unknown>;
        for (const [key, value] of Object.entries(extraData)) {
          if (typeof value === "string") {
            fcmData[key] = value;
          } else if (value !== null && value !== undefined) {
            fcmData[key] = String(value);
          }
        }
        // FCM data payload 직렬화 크기가 3KB 초과 시 로그 (4KB 한계 접근 경고)
        const payloadSize = Buffer.byteLength(JSON.stringify(fcmData), "utf8");
        if (payloadSize > 3000) {
          console.error(`⚠️ [FCM] data payload 크기 초과 위험: ${payloadSize}B (userId=${userId}, type=${type})`);
        }
      }

      // [12-06 FSM P7 N09] 알림 문서의 분류(category)를 푸시에도 싣는다 — 앱이 푸시로 열 때도 알림함과 같은 맥락 판정
      //   (category > type > 사업장 관계). 문서 값이 이긴다(data 안의 같은 키보다).
      if (typeof notificationData.category === "string" && notificationData.category.length > 0) {
        fcmData.category = notificationData.category;
      }

      // [AUD-5 ①-1 · server_298] 받는 사람 uid — 계정 전환 뒤 이전 계정 알림을 탭하면 앱이 이동을 막는 근거.
      //   알림 문서 경로의 uid(서버 값)로 마지막에 덮는다(알림 data 에 같은 키가 있어도 서버 값이 이긴다 · 기존 키 의미 변경 0).
      fcmData.recipientUid = userId;

      // 멀티 디바이스: sendEachForMulticast로 한 번의 HTTP 요청에 일괄 발송
      const multicastResponse = await admin.messaging().sendEachForMulticast({
        tokens: sendTokens, // [N3 · AUD-11] 소유 확인된 토큰만
        notification: {title, body: body || ""},
        data: fcmData,
        android: {
          priority: "high",
          notification: {channelId: "alfit_notifications", sound: "default"},
        },
        apns: {payload: {aps: {sound: "default", badge: 1}}},
      });

      const successCount = multicastResponse.successCount;

      // 실패 토큰 중 만료 토큰만 추려서 정리
      const expiredTokens = sendTokens.filter((_, i) => {
        const errCode = multicastResponse.responses[i].error?.code ?? "";
        return (
          errCode === "messaging/invalid-registration-token" ||
          errCode === "messaging/registration-token-not-registered"
        );
      });
      if (expiredTokens.length > 0) {
        console.log(`⚠️ [알림 트리거] 만료 토큰 ${expiredTokens.length}개 정리: ${userId}`);
        const updates: Record<string, unknown> = {
          fcmTokens: admin.firestore.FieldValue.arrayRemove(...expiredTokens),
        };
        // [L-1 수정 2026-07-17] fcmTokens[0] → singleToken 비교
        //   fcmTokens 배열과 singleToken 단일 필드가 다를 수 있으므로 singleToken 기준으로 비교
        if (singleToken && expiredTokens.some((t) => t === singleToken)) {
          updates.fcmToken = admin.firestore.FieldValue.delete();
        }
        await db.collection("users").doc(userId).update(updates);
      }

      if (successCount > 0) {
        console.log(`✅ [알림 트리거] FCM 발송 완료: ${userId} (${successCount}/${sendTokens.length}디바이스)`);
        // [FCM-BUG-A] 발송 성공 후 fcmSent 플래그 저장
        await notifRef.update({
          fcmSent: true,
          fcmSentAt: admin.firestore.Timestamp.now(),
          fcmClaimUntil: admin.firestore.FieldValue.delete(),
        });
      } else if (expiredTokens.length === sendTokens.length) {
        // [L56 · I7] 전량 영구 실패(만료 토큰뿐) — 재시도해도 같다. '발송됨'으로 적지 않고 사유를 남긴다.
        console.warn(`⚠️ [알림 트리거] 유효 토큰 없음(전량 만료): ${userId} ${notificationId}`);
        await notifRef.update({
          fcmSent: false,
          fcmFailure: "NO_VALID_TOKEN",
          fcmClaimUntil: admin.firestore.FieldValue.delete(),
        });
      } else {
        // [L56 · I7] 전량 실패 중 일시 오류가 있다 — 예전에는 successCount 0 이어도 fcmSent=true 로 끝냈다.
        //   claim 을 풀고 throw → 재시도. 앱 내 알림 문서는 이미 있다(알림함에는 보인다).
        throw new Error(`[알림 트리거] FCM 전량 실패(일시) ${userId} ${notificationId}`);
      }
    } catch (error: unknown) {
      console.error(`❌ [알림 트리거] 예외 (${userId}):`, error);
      // [FCM-BUG-A] 발송 실패 시 re-throw → CF 재시도 허용 (플래그 미저장 상태이므로 안전)
      // [L56] 점유를 풀어 재시도가 바로 다시 보낼 수 있게 한다(풀기 실패는 2분 만료로 회복).
      await notifRef.update({fcmClaimUntil: admin.firestore.FieldValue.delete()}).catch(() => undefined);
      throw error;
    }
  }
);

// ═══════════════════════════════════════════════════════════
// 📦 FCM 푸시 알림
// ═══════════════════════════════════════════════════════════

// 알림 type → notifPrefs 카테고리 키 매핑
// 매핑되지 않은 type(null 반환)은 항상 발송
// [Phase 9B] MANDATORY PUSH 타입 (map에서 제거 → null 반환 → onNotificationCreated가 무조건 FCM 발송):
//   applicationConfirmed  — 확정 통보: 근로자가 반드시 받아야 함
//   confirmationCanceled  — 확정 취소: 근로자가 반드시 받아야 함
//   workCanceled          — 근무 취소: 근로자가 반드시 받아야 함
//   contractVoided        — 계약 무효화: 법적 고지 성격
//   retroactiveDeductionAlert — 소급 공제: 임금 변경 고지 성격
function _getNotifCategory(type: string): string | null {
  const map: Record<string, string> = {
    workReminder:              "workReminder",
    newApplication:            "applicationUpdate",
    // applicationConfirmed → mandatory push (Phase 9B: map에서 제거)
    applicationRejected:       "applicationUpdate",
    applicationCanceled:       "applicationUpdate",
    // confirmationCanceled → mandatory push (Phase 9B: map에서 제거)
    applicationCanceledAdmin:  "applicationUpdate",
    autoApplicationCanceled:   "applicationUpdate",
    REVIEW_REQUEST:            "reviewAlert",  // 레거시 — 기존 알림 발송 경로 호환 유지
    reviewRequest:             "reviewAlert",  // 신규 camelCase (CF 통일 후)
    reviewAvailable:           "reviewAlert",
    reviewReceived:            "reviewAlert",
    contractSignRequested:     "contractAlert",
    contractExpiringReminder:  "contractAlert",
    contractVoidedAdmin:       "contractAlert", // [12-06 FSM P7 N07] 예전 applicationCanceled(applicationUpdate)에서 계약 사건으로
    contractRenewed:           "contractAlert",
    contractTerminating:       "contractAlert",
    renewalProposal: "contractAlert",
    renewalAccepted: "contractAlert",
    renewalDeclined: "contractAlert",
    workerContractExpiring: "contractAlert",
    workerContractEnded: "contractAlert",
    terminationRequested:      "contractAlert",
    terminationApproved:       "contractAlert",
    resignRequested:           "contractAlert",
    resignApproved:            "contractAlert",
    resignRejected:            "contractAlert",
    wageConfirmed:             "wageAlert",
    wageCancelConfirmed:       "wageAlert",
    attendanceWageChanged:     "wageAlert",
    wageTransferred:           "wageAlert",
    // retroactiveDeductionAlert → mandatory push (Phase 9B: map에서 제거)
    terminationRejected:       "contractAlert",
    resignReminder:            "contractAlert",
    // workCanceled → mandatory push (Phase 9B: map에서 제거)
    workTypeChanged:           "applicationUpdate",
    scheduleChangeApproved:    "applicationUpdate",
    scheduleChangeRejected:    "applicationUpdate",
    contractSigned:            "contractAlert",
    // contractVoided → mandatory push (Phase 9B: map에서 제거)
    scheduleChangeRequested:   "applicationUpdate",
    interimSettlementRequested: "wageAlert",
    interimSettlementApproved:  "wageAlert",
    interimSettlementRejected:  "wageAlert",
    // [Phase 8.1C / Phase 9B] JOB→WORKER 매칭 알림
    toMatch:                    "toMatchAlert",
  };
  return map[type] ?? null;
}
