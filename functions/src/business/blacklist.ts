// business/blacklist.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {HttpsError} from "firebase-functions/v2/https";
import {type Timestamp} from "firebase-admin/firestore";
import * as admin from "firebase-admin";
import {srvTerminateWaitingApplicationInTx} from "../common/application";
import type {SrvWaitingTerminal} from "../common/application";
import {onCall} from "../common/callable";
import {db} from "../common/firebase";
import {authKakaoSvc} from "../auth/kakao_service";
import {NOTIF_JOB_COL, srvActivationGeneration, srvNotificationJobDoc} from "../common/notify";
import {CONFIRMED_STATUSES} from "../common/statuses";
import {isSuperAdmin, requireAuth, requireSuperAdmin} from "../common/guard";

// ═══════════════════════════════════════════════════════════
// 🔐 PASS 본인인증 (다날)
// ═══════════════════════════════════════════════════════════
//
// DANAL_MOCK_MODE=true 환경변수 설정 시 mock 데이터 반환 (다날 계약 전 테스트용).
// 배포 후 Firebase Functions 환경변수: firebase functions:secrets:set DANAL_MOCK_MODE

// ── initiatePassAuth — 포트원 전환으로 제거됨 ──────────────
// 포트원 SDK(iamport_flutter)가 클라이언트에서 직접 인증 URL을 처리하므로
// 이 CF는 더 이상 필요하지 않습니다.

// ── callableBlacklistUser ────────────────────────────────
// 블랙리스트 등록 + Firebase Auth 세션 즉시 무효화 (슈퍼어드민 전용)
// revokeRefreshTokens는 Admin SDK 필요 → CF 경유 필수
// Input:  { targetUid: string, blacklistReason: string }
// Output: { success: true }
export const callableBlacklistUser = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    await requireSuperAdmin(callerUid, "슈퍼관리자 권한이 필요합니다.");
    const {targetUid, blacklistReason} = request.data as {targetUid: string; blacklistReason: string};
    if (!targetUid || typeof targetUid !== "string") {
      throw new HttpsError("invalid-argument", "targetUid가 올바르지 않습니다.");
    }
    // [BL-4-FIX] 자기 자신 블랙리스트 등록 차단 — 단일 관리자 환경 시스템 잠금 방지
    if (callerUid === targetUid) {
      throw new HttpsError("permission-denied", "자기 자신을 블랙리스트에 등록할 수 없습니다.");
    }
    // [BL-3-FIX] 공백 문자열 사유 차단
    if (!blacklistReason || typeof blacklistReason !== "string" ||
        blacklistReason.trim().length === 0 || blacklistReason.length > 500) {
      throw new HttpsError("invalid-argument", "사유가 올바르지 않습니다 (1자 이상 500자 이하).");
    }
    // 중복 체크 + update를 트랜잭션으로 원자화 — 두 SUPER_ADMIN 동시 등록 시 감사 로그 중복 방지
    let targetDataForAudit: FirebaseFirestore.DocumentData = {};
    await db.runTransaction(async (tx) => {
      const targetRef = db.collection("users").doc(targetUid);
      const targetSnap = await tx.get(targetRef);
      if (!targetSnap.exists) {
        throw new HttpsError("not-found", "대상 사용자를 찾을 수 없습니다.");
      }
      // [BL-5-FIX] 다른 SUPER_ADMIN 블랙리스트 등록 차단 — 관리자 간 권한 탈취 방지
      if (isSuperAdmin(targetSnap.data())) {
        throw new HttpsError("permission-denied", "다른 슈퍼어드민을 블랙리스트에 등록할 수 없습니다.");
      }
      // [BL-2-FIX] 이중 등록 차단 — 원래 등록 이력 덮어쓰기 방지
      if (targetSnap.data()?.isBlacklisted === true) {
        throw new HttpsError("already-exists", "이미 블랙리스트 처리된 사용자입니다.");
      }
      targetDataForAudit = targetSnap.data() ?? {};
      // [ALFIT-AUTH-KAKAO-ONBOARDING.1 · 판정278 §2] 새 계정이면 identity 제한에도 **같은 거래**로
      //   반영한다 — 역할 추가·새 가입·탈퇴 뒤 재가입이 이 기록을 본다.
      const identityBlacklist = await authKakaoSvc.blacklistReadInTx(
        tx, targetUid, targetSnap.data(), "add");
      if (identityBlacklist) identityBlacklist(tx);
      tx.update(targetRef, {
        isBlacklisted: true,
        blacklistReason,
        blacklistedBy: callerUid,
        blacklistedAt: admin.firestore.FieldValue.serverTimestamp(),
      });
    });
    // [BL-1-FIX] Trust Boundary Charter 감사 로그 — 블랙리스트 등록 이력 영구 보존
    // best-effort: 감사 로그 실패가 블랙리스트 처리 자체를 롤백하지 않도록 catch 처리
    await db.collection("blacklist_audit_log").add({
      action: "BLACKLIST",
      targetUid,
      callerUid,
      blacklistReason,
      prevIsBlacklisted: targetDataForAudit.isBlacklisted ?? false,
      createdAt: admin.firestore.FieldValue.serverTimestamp(),
    }).catch((e: unknown) => console.error("[블랙리스트] 감사 로그 기록 실패 — 블랙리스트 처리는 완료됨:", e));
    try {
      await admin.auth().revokeRefreshTokens(targetUid);
    } catch (err) {
      console.error(`[블랙리스트] revokeRefreshTokens 실패: ${targetUid}`, err);
      await db.collection("pending_token_revocations").add({
        uid: targetUid,
        reason: "blacklist",
        failedAt: admin.firestore.FieldValue.serverTimestamp(),
        callerUid,
      });
    }
    // [판정296 정책 P1 · B] 제재 뒤 관계 정리 — 대기(PENDING)·초대(INVITED)는 종료(대기 카운터 같은 거래), 확정 계열은
    //   건드리지 않고 사업장 소유자에게 확인 알림. 기존 근무·급여·완료 계약 보존 · 해제 시 자동 복원 0.
    const sanctionCleanup = await srvSanctionRelationCleanup(targetUid);
    return {success: true, sanctionCleanup};
  }
);

/**
 * [판정296 정책 P1 · B] 블랙리스트 제재 뒤 관계 정리.
 *   · PENDING → CANCELED(cancelReason BLACKLISTED) · INVITED → AUTO_CANCELED(BLACKLISTED) — 대기 카운터 3종은 초대 만료/탈퇴와
 *     같은 종료 helper 가 같은 거래에서 내린다.
 *   · 각 거래는 **제재 사건**(users.isBlacklisted == true · blacklistedAt 이 처음 읽은 값과 같음)과 **관계 세대**
 *     (지원서 activationGeneration 이 조회 때와 같음)를 fence 한다 — 그 사이 해제·재등록·재지원이면 쓰기 0.
 *   · CONFIRMED/CONTRACT_PENDING 은 상태를 바꾸지 않는다. 사업장마다 소유자에게 확인 알림 1건(같은 제재 사건 id 로 멱등).
 *   · 실패 건은 sanction_cleanup_failures/{uid} 에 남긴다(재실행 = 같은 callable 이 아닌 이 helper 재호출 · 결과는 응답에도).
 */
async function srvSanctionRelationCleanup(uid: string): Promise<{terminated: number; skipped: number; failed: number; notifiedBusinesses: number}> {
  const userRef = db.collection("users").doc(uid);
  const u0 = await userRef.get();
  const sanctionAt = u0.get("blacklistedAt");
  const sanctionMs = sanctionAt && typeof (sanctionAt as {toMillis?: unknown}).toMillis === "function" ?
    (sanctionAt as Timestamp).toMillis() : null;
  const out = {terminated: 0, skipped: 0, failed: 0, notifiedBusinesses: 0};
  if (u0.get("isBlacklisted") !== true || sanctionMs == null) return out;
  const sameSanction = (s: FirebaseFirestore.DocumentSnapshot) => {
    const t = s.get("blacklistedAt");
    return s.get("isBlacklisted") === true && !!t && typeof (t as {toMillis?: unknown}).toMillis === "function" &&
      (t as Timestamp).toMillis() === sanctionMs;
  };
  const [pend, inv, conf] = await Promise.all([
    db.collection("applications").where("uid", "==", uid).where("status", "==", "PENDING").get(),
    db.collection("applications").where("uid", "==", uid).where("status", "==", "INVITED").get(),
    db.collection("applications").where("uid", "==", uid).where("status", "in", CONFIRMED_STATUSES).get(),
  ]);
  const at = admin.firestore.Timestamp.now();
  const terminals: Array<[FirebaseFirestore.QueryDocumentSnapshot, SrvWaitingTerminal]> = [
    ...pend.docs.map((d) => [d, {expectStatus: "PENDING", status: "CANCELED", action: "BLACKLISTED", at,
      fields: {canceledAt: at, cancelReason: "BLACKLISTED"}}] as [FirebaseFirestore.QueryDocumentSnapshot, SrvWaitingTerminal]),
    ...inv.docs.map((d) => [d, {expectStatus: "INVITED", status: "AUTO_CANCELED", action: "BLACKLISTED", at,
      fields: {canceledAt: at, cancelReason: "BLACKLISTED"}}] as [FirebaseFirestore.QueryDocumentSnapshot, SrvWaitingTerminal]),
  ];
  const failedIds: string[] = [];
  for (const [d, term] of terminals) {
    const gen0 = srvActivationGeneration(d.data());
    try {
      const r = await db.runTransaction(async (tx) => {
        const u = await tx.get(userRef);
        const a = await tx.get(d.ref);
        if (!sameSanction(u)) return "skipped";
        if (!a.exists || srvActivationGeneration(a.data()) !== gen0) return "skipped";
        return srvTerminateWaitingApplicationInTx(tx, d.ref, term);
      });
      if (r === "done") out.terminated++; else out.skipped++;
    } catch (e) {
      out.failed++; failedIds.push(d.id);
      console.error(`[sanctionCleanup] ${uid}/${d.id} 종료 실패:`, e);
    }
  }
  // 확정 계열 — 사업장 소유자 확인 알림(상태 불변)
  const byBiz = new Map<string, string[]>();
  for (const d of conf.docs) {
    const b = d.get("businessId");
    if (typeof b === "string" && b.length > 0 && !b.includes("/")) byBiz.set(b, [...(byBiz.get(b) ?? []), d.id]);
  }
  const wName = (u0.get("name") as string | undefined) ?? "근로자";
  for (const [bid, appIds] of byBiz) {
    try {
      const made = await db.runTransaction(async (tx) => {
        const u = await tx.get(userRef);
        if (!sameSanction(u)) return false;
        const biz = await tx.get(db.collection("businesses").doc(bid));
        const ownerId = biz.exists ? biz.get("ownerId") : undefined;
        // srv-common-ok: 알림 받을 소유자 uid 확인(인가 아님)
        if (typeof ownerId !== "string" || ownerId.length === 0) return false;
        const jobRef = db.collection(NOTIF_JOB_COL).doc(`sanction_${uid}_${sanctionMs}_${bid}`);
        const job = await tx.get(jobRef);
        if (job.exists) return false; // 같은 제재 사건 · 같은 사업장 = 한 번
        tx.create(jobRef, srvNotificationJobDoc("direct", {
          sourceKind: "workerSanctionedConfirmedReview",
          sourceId: `${uid}_${sanctionMs}`,
          recipientUid: ownerId,
          notificationId: `sanction_${uid}_${sanctionMs}_${bid}`,
          payload: {
            userId: ownerId,
            // 관리자 알림 유형 중 '확정 근무자 확인 필요' — 새 유형을 만들지 않는다.
            type: "reconfirmAdminWarning",
            title: "확정 근무 확인 필요",
            body: `${wName}님이 이용 제한되었습니다. 확정된 근무 ${appIds.length}건을 확인해 주세요. (근무·급여 기록은 그대로입니다)`,
            // [12-06 FSM P7 · A-2 ⑤] applicationIds(배열)는 푸시에서 문자열로 바뀌어 역추적이 안 된다 — 단일 focus applicationId 를 함께 싣는다.
            data: {businessId: bid, applicationId: appIds[0], applicationIds: appIds.slice(0, 20), reason: "WORKER_SANCTIONED"},
            category: "admin",
            isRead: false,
            createdAt: admin.firestore.FieldValue.serverTimestamp(),
          },
        }));
        return true;
      });
      if (made) out.notifiedBusinesses++;
    } catch (e) {
      out.failed++;
      console.error(`[sanctionCleanup] ${uid} 사업장 ${bid} 알림 실패:`, e);
    }
  }
  if (out.failed > 0) {
    await db.collection("sanction_cleanup_failures").doc(uid).set({
      uid, sanctionAt, failedAppIds: failedIds.slice(0, 100), failed: out.failed,
      at: admin.firestore.FieldValue.serverTimestamp(),
    }).catch((e) => console.error("[sanctionCleanup] 실패 기록 실패:", e));
  }
  return out;
}

// ── callableUnblacklistUser ───────────────────────────────
// 블랙리스트 해제 — callableBlacklistUser의 대칭 역방향 CF (슈퍼어드민 전용)
// 등록은 revokeRefreshTokens 필요, 해제는 세션 유지 (재로그인 불필요)
// Firestore rules의 클라이언트 직접 isBlacklisted write 차단을 우회하기 위해 Admin SDK 사용
// Input:  { targetUid: string }
// Output: { success: true }
export const callableUnblacklistUser = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    await requireSuperAdmin(callerUid, "슈퍼관리자 권한이 필요합니다.");
    const {targetUid} = request.data as {targetUid: string};
    if (!targetUid || typeof targetUid !== "string") {
      throw new HttpsError("invalid-argument", "targetUid가 올바르지 않습니다.");
    }
    // [UBL-2-FIX] 자기 자신 블랙리스트 해제 차단 — revokeRefreshTokens 실패 시 자가 복원 방지
    if (callerUid === targetUid) {
      throw new HttpsError("permission-denied", "자기 자신의 블랙리스트를 해제할 수 없습니다.");
    }
    const targetSnap = await db.collection("users").doc(targetUid).get();
    if (!targetSnap.exists) {
      throw new HttpsError("not-found", "대상 사용자를 찾을 수 없습니다.");
    }
    if (!(targetSnap.data()?.isBlacklisted as boolean | undefined)) {
      throw new HttpsError("failed-precondition", "블랙리스트 상태가 아닙니다.");
    }
    const prevData = targetSnap.data() ?? {};
    // [UBL-ORD-FIX] 실제 업데이트 먼저, 감사 로그는 best-effort — 순서 반전 방지:
    //   로그 성공+업데이트 실패 → phantom 감사 로그 (해제 안 됐는데 기록됨)
    //   로그 실패 → throw로 업데이트 자체 미실행 (블랙리스트 해제 불가)
    // [ALFIT-AUTH-KAKAO-ONBOARDING.1] users 해제와 identity 제한 해제를 한 거래로.
    //   이 uid 만 목록에서 빠진다 — 탈퇴한 블랙 계정의 영구 제한·다른 계정의 블랙은 남는다.
    await db.runTransaction(async (tx) => {
      const tRef = db.collection("users").doc(targetUid);
      const tSnap = await tx.get(tRef);
      const identityUnblacklist = await authKakaoSvc.blacklistReadInTx(
        tx, targetUid, tSnap.data(), "remove");
      if (identityUnblacklist) identityUnblacklist(tx);
      tx.update(tRef, {
        isBlacklisted: false,
        blacklistReason: admin.firestore.FieldValue.delete(),
        unblacklistedBy: callerUid,
        unblacklistedAt: admin.firestore.FieldValue.serverTimestamp(),
      });
    });
    // 감사 로그는 업데이트 성공 후 best-effort 기록
    db.collection("blacklist_audit_log").add({
      action: "UNBLACKLIST",
      targetUid,
      callerUid,
      originalBlacklistReason: prevData.blacklistReason ?? null,
      originalBlacklistedBy: prevData.blacklistedBy ?? null,
      originalBlacklistedAt: prevData.blacklistedAt ?? null,
      createdAt: admin.firestore.FieldValue.serverTimestamp(),
    }).catch((err) => console.warn(`[callableUnblacklistUser] 감사 로그 실패 uid=${targetUid}: ${err}`));
    return {success: true};
  }
);
