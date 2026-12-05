// profile/idcard_access.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {HttpsError, type CallableRequest} from "firebase-functions/v2/https";
import {Timestamp} from "firebase-admin/firestore";
import * as admin from "firebase-admin";
import {onCall, srvDeletionBarrierExistsInTx} from "../common/callable";
import {srvIsOwnedIdCardObjectPath} from "../common/documents";
import {serializeFirestoreData} from "../common/errors";
import {db} from "../common/firebase";
import {NOTIF_JOB_COL, srvNotificationJobDoc, srvPersistNotificationWithId} from "../common/notify";
import {CONFIRMED_STATUSES} from "../common/statuses";
import {authorizeBusiness, isSuperAdmin as isSuperAdminData, requireAuth, srvBizRelationOf, srvDecideBizAuthz} from "../common/guard";

// ═══════════════════════════════════════════════════════════
// 🪪 신분증 서명 URL 발급 (ID-1 보안: Firestore 평문 URL 직접 노출 차단)
// ═══════════════════════════════════════════════════════════
// [PRODUCT-POLICY] 신분증 열람 authority 기준
//   사업장 관리자의 신분증 열람 권한은 "SUPER_ADMIN의 신분증 승인 여부"가 아니라
//   다음 조건의 조합으로 판단한다:
//     1. Application 존재
//     2. idCardConsentGiven = true (근로자가 신분증 제공에 동의)
//     3. Application 확정(CONFIRMED) 상태
//     4. 사업장 관계 (businessId 일치)
//     5. 관리자 permission (canManageContracts 등)
//     6. idCardAccessRequests Grant의 expiresAt > now
//   "신분증 진위를 누가 확인했는가"는 열람 권한 기준이 아니다.
//
/**
 * 승인된 idCardAccessRequests를 확인 후 1시간 만료 Storage Signed URL 반환.
 * - SUPER_ADMIN: 항상 허용
 * - BUSINESS_ADMIN / SUB_ADMIN: 유효한(approved + expiresAt > now) 요청 필수
 * - idCardImageUrl에서 Storage 경로 파싱 (기존 데이터 호환)
 * - 응답: { signedUrl: string } (1시간 만료)
 */
export const callableGetIdCardSignedUrl = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const authUid = requireAuth(request);

    const {targetUserId} = request.data as {targetUserId?: string};
    if (!targetUserId) {
      throw new HttpsError("invalid-argument", "targetUserId가 필요합니다.");
    }

    const callerDoc = await db.collection("users").doc(authUid).get();
    const isSuperAdmin = isSuperAdminData(callerDoc.data());

    if (!isSuperAdmin) {
      // 유효한 신분증 접근 승인 확인
      const now = Timestamp.now();
      // 경로 1: 개인 수동 요청 (requesterId == callerUid)
      // [AUD-2 G-1c] 후보 = 본인 개인 열람권 + 호출자가 **지금** 권한을 가진 사업장의 business 열람권.
      //   예전: business 후보를 legacy hint(users.businessId)로 찾고, 소속 재검증은 requesterBusinessId 가 있을 때만 해서
      //   그 필드 없는 옛 `business:` 열람권이면 adminIds 밖 전 관리자에게도 URL 이 나갔다.
      const authBiz = await srvIdCardAuthorizedBusinesses(authUid, callerDoc.data());
      const candDocs: FirebaseFirestore.QueryDocumentSnapshot[] = [];
      const personalSnap = await db
        .collection("idCardAccessRequests")
        .where("requesterId", "==", authUid)
        .where("targetUserId", "==", targetUserId)
        .where("status", "==", "approved")
        .where("expiresAt", ">", now)
        .limit(10)
        .get();
      candDocs.push(...personalSnap.docs);
      for (const bizId of authBiz) {
        const bizSnap = await db
          .collection("idCardAccessRequests")
          .where("requesterId", "==", `business:${bizId}`)
          .where("targetUserId", "==", targetUserId)
          .where("status", "==", "approved")
          .where("expiresAt", ">", now)
          .limit(10)
          .get();
        candDocs.push(...bizSnap.docs);
      }
      if (candDocs.length === 0) {
        throw new HttpsError(
          "permission-denied",
          "신분증 열람 권한이 없거나 만료되었습니다."
        );
      }
      // 열람권 사업장 확정 + 현재 소속 + 지원서 확정 계열(판정294 fence) + [판정296] 자동 열람권 아님 · 수동 7일 상한 —
      //   모두 통과한 열람권을 쓴다(후보 순서에 따라 유효 열람권을 놓치지 않는다). 거절 사유 우선순위는 예전 그대로
      //   (지원서 비확정 > 자동 열람권 > 7일 만료 > 소속 아님).
      let accessDoc: FirebaseFirestore.QueryDocumentSnapshot | null = null;
      const seen = new Set<SrvIdCardIssuable>();
      for (const gd of candDocs) {
        const u = await srvIdCardGrantIssuable(gd.data(), targetUserId, authBiz);
        if (u === "OK") { accessDoc = gd; break; }
        seen.add(u);
      }
      if (!accessDoc) {
        if (seen.has("GRANT_APPLICATION_INACTIVE")) {
          throw new HttpsError(
            "permission-denied",
            "신분증 열람 권한이 없거나 만료되었습니다.",
            {code: "GRANT_APPLICATION_INACTIVE"}
          );
        }
        if (seen.has("LEGACY_AUTO_GRANT")) {
          throw new HttpsError("permission-denied", "신분증 열람 권한이 없거나 만료되었습니다.");
        }
        if (seen.has("MANUAL_GRANT_EXPIRED")) {
          throw new HttpsError("permission-denied", "신분증 열람 권한이 만료되었습니다.");
        }
        throw new HttpsError("permission-denied", "현재 해당 사업장 소속이 아닙니다.", {code: "NOT_CURRENT_MEMBER"});
      }

      // [PII-B4-R1 §14] 확정이 자동으로 만들던 generic grant는 더 이상
      //   열람 근거가 아니다. 남아 있는 legacy 문서를 현재 권한으로
      //   인정하지 않는다 — 대규모 migration 없이 읽는 쪽에서 닫는다.
      //
      //   근로자가 직접 승인한 수동 요청(grantSource 없음)과
      //   SUPER_ADMIN 경로는 그대로 유효하다.
      const legacySource =
        accessDoc.data().grantSource as string | undefined;
      if (typeof legacySource === "string" &&
          legacySource.startsWith("pre_consent")) {
        throw new HttpsError(
          "permission-denied",
          "신분증 열람 권한이 없거나 만료되었습니다."
        );
      }

      // 클라이언트 시계 조작으로 expiresAt이 7일보다 길게 설정된 경우 차단
      // respondedAt(serverTimestamp) + 7일을 서버에서 직접 계산하여 재검증
      //
      // [DS-08B.4] 이 상한은 '수동 요청 승인' grant 전용이다.
      // pre_consent 계열 auto-grant는 서버가 직접 계산해 쓴 값이라
      // 클라이언트 위조 경로가 없고, canonical 만료는 expiresAt 하나뿐이다.
      // 여기서 respondedAt+7일로 다시 자르면 v2 접근 창
      // (마지막 근무일 + 7일)이 확정일+7일에서 무효가 된다.
      const capGrantSource =
        accessDoc.data().grantSource as string | undefined;
      const isPreConsentGrant =
        typeof capGrantSource === "string" &&
        capGrantSource.startsWith("pre_consent");
      const respondedAt = accessDoc.data().respondedAt as Timestamp | undefined;
      if (!isPreConsentGrant && respondedAt) {
        const maxExpiry = new Date(respondedAt.toMillis() + 7 * 24 * 60 * 60 * 1000);
        if (new Date() > maxExpiry) {
          throw new HttpsError("permission-denied", "신분증 열람 권한이 만료되었습니다.");
        }
      }

      // [MEDIUM] 퇴직 관리자 stale access 방어 — 승인 당시 사업장에 여전히 소속인지 재검증
      // [H-1 원칙] managedBusinessIds는 client-tainted → businesses.adminIds/ownerId(ground truth)로 검증
      // [BUG-ID-02] SubAdmin 체크 추가: businesses.adminIds에 없어도 subAdminBusinessIds/subAdminOf 확인
      // [판정296 §2-2] 문자열일 때만(타입 오류 값으로 doc() 내부 오류 0 — 사업장 확정은 위 공통 판정이 이미 했다).
      const approvedForBizRaw = accessDoc.data().requesterBusinessId;
      const approvedForBiz = typeof approvedForBizRaw === "string" && approvedForBizRaw.length > 0 &&
        !approvedForBizRaw.includes("/") ? approvedForBizRaw : undefined;
      if (approvedForBiz) {
        const bizDoc = await db.collection("businesses").doc(approvedForBiz).get();
        let stillMember = false;
        if (bizDoc.exists) {
          const bizData = bizDoc.data()!;
          // callerDoc 은 위에서 이미 읽음 — 재사용
          const callerSubAdminBizIds =
            (callerDoc.data()?.subAdminBusinessIds as string[] | undefined) ?? [];
          const callerSubAdminOf =
            (callerDoc.data()?.subAdminOf as string | undefined) ?? "";
          stillMember =
            srvBizRelationOf(authUid, undefined, bizData) !== null ||
            callerSubAdminBizIds.includes(approvedForBiz) ||
            (callerSubAdminOf.length > 0 && callerSubAdminOf === approvedForBiz);
        }
        if (!stillMember) {
          throw new HttpsError("permission-denied", "현재 해당 사업장 소속이 아닙니다.");
        }
      }
    }

    // 대상자 문서에서 Storage 경로 조회
    const targetDoc = await db.collection("users").doc(targetUserId).get();
    if (!targetDoc.exists) {
      throw new HttpsError("not-found", "사용자를 찾을 수 없습니다.");
    }
    const targetData = targetDoc.data()!;

    // idCardImagePath 우선, 없으면 idCardImageUrl에서 경로 파싱 (기존 데이터 호환)
    // eslint-disable-next-line prefer-const
    let storagePath = targetData.idCardImagePath as string | undefined;
    if (!storagePath) {
      const downloadUrl = targetData.idCardImageUrl as string | undefined;
      if (!downloadUrl) {
        throw new HttpsError("not-found", "신분증 이미지가 등록되지 않았습니다.");
      }
      try {
        const url = new URL(downloadUrl);
        const match = url.pathname.match(/\/o\/(.+)$/);
        if (!match) throw new Error("경로 파싱 실패");
        storagePath = decodeURIComponent(match[1]);
      } catch {
        throw new HttpsError("internal", "신분증 Storage 경로를 파싱할 수 없습니다.");
      }
    }

    // [DOCUMENT-VERIFICATION-INTEGRITY-R0] 저장된 경로가 그 사람의 것인지
    //   서명 **직전에** 확인한다. 이 필드는 rules로도 막혀 있지만, 읽는 쪽에서
    //   보지 않으면 과거에 심어진 값이 그대로 서명된다.
    // [DOC-LATE-DELETE.7 · C] 접두만이 아니라 신분증 모양까지.
    if (!srvIsOwnedIdCardObjectPath(targetUserId, storagePath)) {
      console.error(
        `[callableGetIdCardSignedUrl] 경로 소유자 불일치 — target=${targetUserId}`);
      throw new HttpsError(
        "failed-precondition", "신분증 파일 경로가 올바르지 않습니다. 다시 등록해주세요.");
    }

    // 1시간 만료 Signed URL 생성
    const bucket = admin.storage().bucket();
    const file = bucket.file(storagePath);
    const [exists] = await file.exists();
    if (!exists) {
      throw new HttpsError("not-found", "신분증 파일이 Storage에 존재하지 않습니다.");
    }

    let signedUrl: string;
    try {
      const [url] = await file.getSignedUrl({
        action: "read",
        expires: Date.now() + 60 * 60 * 1000, // 1시간
      });
      signedUrl = url;
    } catch (e: unknown) {
      const msg = e instanceof Error ? e.message : String(e);
      console.error(`[callableGetIdCardSignedUrl] getSignedUrl 실패: ${msg}`);
      throw new HttpsError("internal", `Signed URL 생성 실패: ${msg}`);
    }

    // 감사 로그 CF 내부 기록 — 클라이언트 직접 쓰기 제거(일관성: Signed URL 성공 시에만 기록)
    await db.collection("id_card_copy_logs").add({
      viewerId: authUid,
      targetUserId,
      businessId: (callerDoc.data()?.businessId as string | undefined) ?? "",
      action: "view_id_card_image",
      createdAt: admin.firestore.FieldValue.serverTimestamp(),
    });

    console.log(
      `[callableGetIdCardSignedUrl] ${authUid} → ${targetUserId}` +
      ` (superAdmin=${isSuperAdmin})`
    );
    return {signedUrl};
  }
);

// ─── callableGetMyIdCardRequests ─────────────────────────────────────────────
// USER 본인에게 온 신분증 열람 요청 목록 — targetUserId 서버 검증 강제
export const callableGetMyIdCardRequests = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    return srvReadMyIdCardRequests(callerUid, request.data);
  }
);
// [L9 · 판정289] callableGetMyIdCardRequests 의 handler 본문 — 로직은 옮기기만 했다(들여쓰기·request.data → data 외 동일).
//   기존 endpoint 와 근로자 홈 묶음(callableGetWorkerHomeBundle)이 같은 helper 를 쓴다.
async function srvReadMyIdCardRequests(uid: string, data: unknown) {
  const { status } = (data ?? {}) as { status?: string };
  let q: admin.firestore.Query = db.collection("idCardAccessRequests")
    .where("targetUserId", "==", uid);
  if (status && typeof status === "string") q = q.where("status", "==", status);
  const snap = await q.limit(50).get();
  return {
    requests: snap.docs.map((d) => ({id: d.id, ...serializeFirestoreData(d.data())})),
  };
}

// ─── callableCheckIdCardAccess ────────────────────────────────────────────────
// 관리자용: requesterId + targetUserId 복합쿼리로 최신 신분증 열람 권한 확인
// Admin SDK → idCardAccessRequests LIST 규칙 우회. 만료 시 'expired' 자동 업데이트.
export const callableCheckIdCardAccess = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {requesterId, targetUserId} =
      (request.data ?? {}) as {requesterId?: string; targetUserId?: string};
    if (!requesterId || typeof requesterId !== "string")
      throw new HttpsError("invalid-argument", "requesterId가 필요합니다.");
    if (!targetUserId || typeof targetUserId !== "string")
      throw new HttpsError("invalid-argument", "targetUserId가 필요합니다.");
    if (callerUid !== requesterId)
      throw new HttpsError("permission-denied", "본인 요청만 조회 가능합니다.");

    let snap = await db.collection("idCardAccessRequests")
      .where("requesterId", "==", requesterId)
      .where("targetUserId", "==", targetUserId)
      .get();

    // [FIX-5] "문서 존재 여부"가 아닌 "유효한 active personal Grant 존재 여부"로 business sentinel 폴백 결정
    // → personal Grant가 rejected/expired여도 active auto-grant가 있으면 접근 허용 (Signed URL 발급 로직과 일치)
    // [AUD-2 G-1b] business 열람권 후보는 호출자가 **지금** 권한을 가진 사업장만(legacy users.businessId 힌트로 찾지 않는다).
    const checkCallerDoc = await db.collection("users").doc(callerUid).get();
    const checkAuthBiz = await srvIdCardAuthorizedBusinesses(callerUid, checkCallerDoc.data());
    // [판정296 §2-2] 개인 열람권은 '승인·미만료' 에 더해 **URL 발급 판정을 통과**할 때만 business 폴백을 막는다 —
    //   예전: 전 관리자 시절의 개인 approved 가 남아 있으면 지금 소속 사업장의 유효 business 열람권을 가리고 '회수'로 보였다(URL 은 성공).
    const nowSecCheck5 = Math.floor(Date.now() / 1000);
    let hasActivePersonalGrant = false;
    for (const doc of snap.docs) {
      const d = doc.data();
      const expiresSeconds = (d.expiresAt as admin.firestore.Timestamp | null)?.seconds ?? 0;
      if (d.status === "approved" && expiresSeconds > nowSecCheck5 &&
          (await srvIdCardGrantIssuable(d, targetUserId, checkAuthBiz)) === "OK") {
        hasActivePersonalGrant = true;
        break;
      }
    }
    if (!hasActivePersonalGrant) {
      for (const bizId of checkAuthBiz) {
        const bizSnap = await db.collection("idCardAccessRequests")
          .where("requesterId", "==", `business:${bizId}`)
          .where("targetUserId", "==", targetUserId)
          .get();
        if (!bizSnap.empty) {
          snap = bizSnap;
          break;
        }
      }
    }

    if (snap.empty) return {request: null};

    const docs: Record<string, unknown>[] = snap.docs
      .map((d) => ({id: d.id, ...serializeFirestoreData(d.data())} as Record<string, unknown>))
      .sort((a, b) => {
        const at = (a.requestedAt as Record<string, number> | null)?._seconds ?? 0;
        const bt = (b.requestedAt as Record<string, number> | null)?._seconds ?? 0;
        return bt - at;
      });
    const latest = {...docs[0]} as Record<string, unknown>;

    // 만료 처리
    const status = latest.status as string;
    const expiresAt = latest.expiresAt as Record<string, number> | null;
    const nowSec = Math.floor(Date.now() / 1000);
    if (status === "approved" && expiresAt && (expiresAt._seconds ?? 0) < nowSec) {
      try {
        await db.collection("idCardAccessRequests").doc(latest.id as string).update({status: "expired"});
        latest.status = "expired";
      } catch (_) { /* expired 업데이트 실패해도 UI는 expired 반환 */ }
    }
    // [AUD-2 G-1a] approved 라도 지금 쓸 수 없으면(지원서 비확정 · 소속 아님 · 사업장 모름) 열람 가능으로 보이지 않게 한다 — 표시만(저장 0).
    if (latest.status === "approved") {
      const raw = snap.docs.find((d) => d.id === latest.id)?.data();
      const u = raw ? await srvIdCardGrantIssuable(raw, targetUserId, checkAuthBiz) : "NOT_CURRENT_MEMBER";
      if (u !== "OK") {
        latest.status = "revoked";
        latest.unusableReason = u;
      }
    }
    return {request: latest};
  }
);

// ─── callableCheckIdCardAccessBatch ──────────────────────────────────────────
// 관리자용: N명 신분증 상태 단일 쿼리 조회 — N × callableCheckIdCardAccess 대체
// 단일 Firestore 쿼리(requesterId == me, targetUserId in [...])로 전체 처리
// [bundle7 · 2026-12-03 · 감사317 §5 후보③] 판정(읽기)과 만료 정리(쓰기)를 나눴다.
//   · 판정 본문은 srvIdCardAccessBatchRead 로 **옮기기만** 했다(규칙·순서·응답 그대로). 예전 루프 안의
//     `update({status:"expired"})` 는 대상 id 를 모으는 것으로 바꾸고, 이 endpoint 가 응답 직전에 예전과 같은
//     update 를 보낸다(실패 무시 · 응답 'expired' 는 쓰기 성공과 무관 — 예전과 같다).
//   · 읽기 묶음에는 쓰기 없는 판정만 `idCardAccessBatchView` 로 넣는다(응답 = 이 endpoint 응답과 같다).
//   · 신분증 열람 정책(열람권 기준 · 만료 · 소속 · URL 발급 판정)은 바꾸지 않았다.
export const callableCheckIdCardAccessBatch = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  srvHandleCheckIdCardAccessBatch
);

/**
 * 개별 endpoint — 판정(읽기) + 만료 승인 문서 정리(쓰기). 응답은 판정 결과 그대로.
 * @param {CallableRequest} request 원 요청
 * @return {Promise<object>} {requests}
 */
// eslint-disable-next-line @typescript-eslint/no-explicit-any
async function srvHandleCheckIdCardAccessBatch(request: CallableRequest<any>) {
  const r = await srvIdCardAccessBatchRead(request);
  const expireUpdates: Promise<unknown>[] = r.expiredIds.map((id) =>
    db.collection("idCardAccessRequests").doc(id)
      .update({status: "expired"}).catch(() => { /* 무시 */ }));
  await Promise.allSettled(expireUpdates);
  return {requests: r.requests};
}

/**
 * [bundle7] callableCheckIdCardAccessBatch 의 판정 본문(옮기기만) — Firestore 읽기만 한다.
 *   만료(approved · expiresAt < now)로 'expired' 를 보인 문서 id 는 [expiredIds] 로 돌려준다(쓰기는 호출자 몫).
 * @param {CallableRequest} request 원 요청
 * @return {Promise<object>} {requests, expiredIds}
 */
// eslint-disable-next-line @typescript-eslint/no-explicit-any
async function srvIdCardAccessBatchRead(request: CallableRequest<any>):
    Promise<{requests: Record<string, Record<string, unknown> | null>; expiredIds: string[]}> {
    const callerUid = requireAuth(request);
    const {requesterId, targetUserIds} =
      (request.data ?? {}) as {requesterId?: string; targetUserIds?: string[]};

    if (!requesterId || typeof requesterId !== "string")
      throw new HttpsError("invalid-argument", "requesterId가 필요합니다.");
    if (!Array.isArray(targetUserIds) || targetUserIds.length === 0)
      return {requests: {}, expiredIds: []};
    if (callerUid !== requesterId)
      throw new HttpsError("permission-denied", "본인 요청만 조회 가능합니다.");
    if (targetUserIds.length > 50)
      throw new HttpsError("invalid-argument", "targetUserIds는 최대 50개까지 요청 가능합니다.");

    // Firestore `in` 최대 30 → 청크 분할
    const chunks: string[][] = [];
    for (let i = 0; i < targetUserIds.length; i += 30) chunks.push(targetUserIds.slice(i, i + 30));

    const allDocs: FirebaseFirestore.QueryDocumentSnapshot[] = [];
    await Promise.all(
      chunks.map(async (chunk) => {
        const snap = await db.collection("idCardAccessRequests")
          .where("requesterId", "==", requesterId)
          .where("targetUserId", "in", chunk)
          .get();
        allDocs.push(...snap.docs);
      })
    );

    // targetUserId별 최신 요청 추출
    const latestByTarget: Record<string, {id: string} & Record<string, unknown>> = {};
    for (const doc of allDocs) {
      const data = serializeFirestoreData(doc.data()) as Record<string, unknown>;
      const tid = data.targetUserId as string;
      const requestedAt = (data.requestedAt as Record<string, number> | null)?._seconds ?? 0;
      const existing = latestByTarget[tid];
      const existingAt = existing
        ? ((existing.requestedAt as Record<string, number> | null)?._seconds ?? 0)
        : -1;
      if (!existing || requestedAt > existingAt) {
        latestByTarget[tid] = {id: doc.id, ...data} as {id: string} & Record<string, unknown>;
      }
    }

    // [FIX-5] "개인 Grant 없음"이 아닌 "active personal Grant 없음"으로 판단 — Signed URL 발급 로직과 일치
    // personal Grant가 rejected/expired인 경우에도 business sentinel(auto-grant) 확인
    // [AUD-2 G-1a] 같은 판정 — 표시용 소속 집합(business 후보 조회와 표시 판정이 같은 집합 · 한 번만 계산)
    const batchAuthBiz = await srvIdCardAuthorizedBusinesses(callerUid,
      (await db.collection("users").doc(callerUid).get()).data());
    const rawById = new Map<string, FirebaseFirestore.DocumentData>();
    for (const d of allDocs) rawById.set(d.id, d.data());
    // [판정296 §2-2] 개인 최신 열람권이 승인·미만료라도 URL 발급 판정을 통과하지 못하면 business 후보를 본다(단건과 같은 규칙).
    const nowSecBatch5 = Math.floor(Date.now() / 1000);
    const missingUids: string[] = [];
    for (const uid of targetUserIds) {
      const g = latestByTarget[uid];
      if (!g) { missingUids.push(uid); continue; } // personal Grant 자체 없음
      const expiresSeconds = ((g.expiresAt as Record<string, number> | null)?._seconds ?? 0);
      const raw = rawById.get(g.id);
      const usable = g.status === "approved" && expiresSeconds > nowSecBatch5 && !!raw &&
        (await srvIdCardGrantIssuable(raw, uid, batchAuthBiz)) === "OK";
      if (!usable) missingUids.push(uid); // inactive personal Grant
    }
    if (missingUids.length > 0) {
      // [AUD-2 G-1b] business 열람권 후보는 호출자가 지금 권한을 가진 사업장만(legacy 힌트 인가 0).
      const sentinelBizIds: string[] = [...batchAuthBiz];
      const fromBiz = new Set<string>();
      for (const sentinelBizId of sentinelBizIds) {
        const bizChunks: string[][] = [];
        for (let i = 0; i < missingUids.length; i += 30) bizChunks.push(missingUids.slice(i, i + 30));
        const bizDocs: FirebaseFirestore.QueryDocumentSnapshot[] = [];
        await Promise.all(
          bizChunks.map(async (chunk) => {
            const bizSnap = await db.collection("idCardAccessRequests")
              .where("requesterId", "==", `business:${sentinelBizId}`)
              .where("targetUserId", "in", chunk)
              .get();
            bizDocs.push(...bizSnap.docs);
          })
        );
        for (const doc of bizDocs) {
          rawById.set(doc.id, doc.data());
          const data = serializeFirestoreData(doc.data()) as Record<string, unknown>;
          const tid = data.targetUserId as string;
          const requestedAt = (data.requestedAt as Record<string, number> | null)?._seconds ?? 0;
          const existing = latestByTarget[tid];
          const existingAt = existing
            ? ((existing.requestedAt as Record<string, number> | null)?._seconds ?? 0)
            : -1;
          // [판정296 §2-2] 단건과 같은 규칙 — 쓸 수 있는 개인 열람권이 없으면 business 열람권이 개인 최신을 대신한다
          //   (예전: 더 최근의 쓸 수 없는 개인 문서가 남아 유효 business 열람권을 가렸다 · 단건은 대신했다).
          if (!fromBiz.has(tid) || !existing || requestedAt > existingAt) {
            latestByTarget[tid] = {id: doc.id, ...data} as {id: string} & Record<string, unknown>;
            fromBiz.add(tid);
          }
        }
      }
    }

    // 만료 처리 + 결과 구성 — [bundle7] 만료 문서는 id 만 모은다(쓰기는 개별 endpoint 가 응답 직전에)
    const nowSec = Math.floor(Date.now() / 1000);
    const expiredIds: string[] = [];
    const results: Record<string, Record<string, unknown> | null> = {};

    for (const uid of targetUserIds) {
      const latest = latestByTarget[uid];
      if (!latest) { results[uid] = null; continue; }
      if (latest.status === "approved" &&
          ((latest.expiresAt as Record<string, number> | null)?._seconds ?? 0) >= nowSec) {
        const raw = rawById.get(latest.id) ??
          (await db.collection("idCardAccessRequests").doc(latest.id).get()).data();
        const u = raw ? await srvIdCardGrantIssuable(raw, uid, batchAuthBiz) : "NOT_CURRENT_MEMBER";
        if (u !== "OK") { results[uid] = {...latest, status: "revoked", unusableReason: u}; continue; }
      }

      const status = latest.status as string;
      const expiresAt = latest.expiresAt as Record<string, number> | null;
      if (status === "approved" && expiresAt && (expiresAt._seconds ?? 0) < nowSec) {
        expiredIds.push(latest.id);
        results[uid] = {...latest, status: "expired"};
      } else {
        results[uid] = latest;
      }
    }

    return {requests: results, expiredIds};
}

// ─── callableGetMyIdCardRequestsAsAdmin ──────────────────────────────────────
// 관리자용: 내가 보낸 신분증 열람 요청 목록 (requesterId == callerUid)
// Admin SDK → idCardAccessRequests LIST 규칙 우회
export const callableGetMyIdCardRequestsAsAdmin = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {limit: rawLimit} = (request.data ?? {}) as {limit?: number};
    const cap = Math.min(typeof rawLimit === "number" ? rawLimit : 50, 200);

    const snap = await db.collection("idCardAccessRequests")
      .where("requesterId", "==", callerUid)
      .limit(cap)
      .get();
    return {
      requests: snap.docs.map((d) => ({id: d.id, ...serializeFirestoreData(d.data())})),
    };
  }
);

// ─── callableCreateIdCardAccessRequest ───────────────────────────────────────
// 관리자용: 신분증 열람 요청 생성 (중복 체크 서버 포함) — 알림은 클라이언트에서 별도 처리
// Admin SDK → idCardAccessRequests LIST 규칙 우회
// 반환: {requestId, reason: 'CREATED'|'ALREADY_PENDING'|'ALREADY_APPROVED'}
/**
 * [R8-P3B.2] 신분증 열람 요청 사유의 사람이 읽는 문구.
 *   클라이언트 _getReasonText 와 같은 표를 서버에 둔다 — 요청을 만든 곳이
 *   문구도 같이 책임진다.
 */
const ID_ACCESS_REASON_TEXT: Record<string, string> = {
  incomeTax: "소득세 신고",
  laborContract: "근로계약서 작성",
  insurance: "4대보험 신고",
  identityVerify: "본인 확인",
  other: "기타",
};

/**
 * [R8-P3B.2] 신분증 열람 요청 알림 — 요청 대상 근로자 본인에게.
 *
 *   요청 문서를 만든 뒤 **클라이언트가** 알림 callable 을 다시 불렀다.
 *   근로자 동의가 필요한 요청인데, 그 통지가 요청자 앱의 생존에 달려 있었다.
 *
 *   [§13] 본문·데이터에 민감정보를 넣지 않는다 — 기존과 같이
 *   사업장명·사유 문구·requestId 만 담는다. 신분증 이미지 URL 이나
 *   주민번호는 들어가지 않는다.
 *
 * @param {object} a 요청의 사실들
 * @return {Promise<void>} 실패해도 요청 생성에는 영향이 없다
 */
async function srvNotifyIdCardAccessRequested(a: {
  requestId: string;
  targetUserId: string;
  businessId: string;
  businessName: string;
  reason: string;
  customReason?: string;
}): Promise<void> {
  const reasonText = a.reason === "other" ?
    (a.customReason && a.customReason.length > 0 ? a.customReason : "기타") :
    (ID_ACCESS_REASON_TEXT[a.reason] ?? a.reason);
  try {
    await srvPersistNotificationWithId(a.targetUserId, `id_access_requested_${a.requestId}_${a.targetUserId}`, {
      userId: a.targetUserId,
      type: "idCardAccessRequested",
      title: "신분증 열람 요청",
      body: `${a.businessName}에서 신분증 열람을 요청했습니다.\n사유: ${reasonText}`,
      data: {
        requestId: a.requestId,
        businessId: a.businessId,
        action: "idCardAccessRequest",
      },
      category: "personal",
      isRead: false,
      createdAt: admin.firestore.Timestamp.now(),
    });
  } catch (e) {
    if ((e as {code?: number})?.code === 6) return; // 재시도 — 이미 보냈다
    console.error(
      `⚠️ [idCardAccessRequested] 알림 저장 실패 uid=${a.targetUserId} ` +
      `request=${a.requestId}:`, e);
  }
}

export const callableCreateIdCardAccessRequest = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {requesterId, requesterName, requesterBusinessId, requesterBusinessName,
           targetUserId, targetUserName, reason, customReason, applicationId} =
      (request.data ?? {}) as {
        requesterId?: string; requesterName?: string; requesterBusinessId?: string;
        requesterBusinessName?: string; targetUserId?: string; targetUserName?: string;
        reason?: string; customReason?: string; applicationId?: string;
      };

    if (!requesterId || callerUid !== requesterId)
      throw new HttpsError("permission-denied", "본인 명의 요청만 가능합니다.");
    if (!targetUserId || !requesterBusinessId || !reason)
      throw new HttpsError("invalid-argument", "필수 파라미터 누락");
    // [SEC-FIX 2026-07-16] requesterBusinessId 소속 검증 — 클라이언트 위조 방지
    //   타 사업장 ID를 주입해 해당 사업장 관리자로 위장하는 것을 차단
    // [SUBADMIN-PERM-ID-REQ] 서브어드민은 canManageWage 가 있어야 신분증을 요청한다(UI gate 와 같은 정책).
    const {callerData: idReqCallerData, bizData: idReqBizData} = await authorizeBusiness(callerUid, requesterBusinessId,
      {perm: "canManageWage", deniedMessage: "급여/신분증 관리 권한이 없습니다."});

    // [L-2-FIX] targetUserId가 requesterBusinessId 소속인지 검증 — 무관한 사용자에게 신분증 요청 스팸 차단
    const targetAppSnap = await db.collection("applications")
      .where("uid", "==", targetUserId)
      .where("businessId", "==", requesterBusinessId)
      .where("status", "in", ["CONFIRMED", "CONTRACT_PENDING"])
      .limit(1)
      .get();
    if (targetAppSnap.empty) {
      throw new HttpsError("permission-denied", "해당 사용자는 이 사업장의 소속 근무자가 아닙니다.");
    }
    // [AUD-1 A12] 클라 applicationId·이름·사유를 그대로 믿지 않는다.
    //   · applicationId 를 보내면 그 지원서가 이 근로자 · 이 사업장 · 확정 계열이어야 한다(가짜 id 는 회수 질의에 안 걸렸다).
    //     안 보내면 위 질의로 찾은 확정 지원서 id 를 서버가 쓴다.
    //   · 사업장명·요청자명은 서버 값(알림·화면에 위조 문구 0) · 사유는 문자열 길이 제한.
    let a12AppId: string = targetAppSnap.docs[0].id;
    if (applicationId !== undefined && applicationId !== null) {
      if (typeof applicationId !== "string" || applicationId.length === 0 || applicationId.includes("/")) {
        throw new HttpsError("invalid-argument", "applicationId 형식이 올바르지 않습니다.");
      }
      const a12 = await db.collection("applications").doc(applicationId).get();
      if (!a12.exists || a12.get("uid") !== targetUserId || a12.get("businessId") !== requesterBusinessId ||
          !["CONFIRMED", "CONTRACT_PENDING"].includes((a12.get("status") as string | undefined) ?? "")) {
        throw new HttpsError("permission-denied", "요청한 근무 정보가 이 근무자·사업장과 맞지 않습니다.",
          {code: "APPLICATION_MISMATCH"});
      }
      a12AppId = applicationId;
    }
    if (typeof reason !== "string" || reason.length > 200 ||
        (customReason !== undefined && customReason !== null && (typeof customReason !== "string" || customReason.length > 500))) {
      throw new HttpsError("invalid-argument", "요청 사유 형식이 올바르지 않습니다.");
    }
    const a12BizName = (idReqBizData?.name as string | undefined) ?? "";
    const a12ReqName = (idReqCallerData?.name as string | undefined) ?? "";
    void requesterName; void requesterBusinessName; // 클라 값은 받기만 하고 쓰지 않는다(하위 호환)

    const now = admin.firestore.Timestamp.now();
    const [pendingSnap, approvedSnap] = await Promise.all([
      db.collection("idCardAccessRequests")
        .where("requesterId", "==", requesterId)
        .where("targetUserId", "==", targetUserId)
        .where("status", "==", "pending")
        .limit(1)
        .get(),
      db.collection("idCardAccessRequests")
        .where("requesterId", "==", requesterId)
        .where("targetUserId", "==", targetUserId)
        .where("status", "==", "approved")
        .where("expiresAt", ">", now)
        .limit(1)
        .get(),
    ]);

    if (!pendingSnap.empty) return {requestId: null as string | null, reason: "ALREADY_PENDING"};
    if (!approvedSnap.empty) return {requestId: approvedSnap.docs[0].id, reason: "ALREADY_APPROVED"};

    // [R7-P4.4E.11C.0C.0a.4.2 §18·§22·§24·§25] 두 축 모두 barrier 로 막는다.
    //
    //   이 문서는 요청 관리자(`requesterId`)와 열람 대상(`targetUserId`)을
    //   함께 담고, 탈퇴 cleanup 은 **양쪽을** 삭제 대상으로 본다.
    //
    //   [§25] 대상 쪽이 "domain residual 때문에 우연히 막힌다"로 끝내지
    //   않는다. 위의 소속 근무자 검사는 `callable 시작 시점`의 상태를 본
    //   것이고, 그 뒤 freeze 가 commit 될 수 있다. [§22] 그 창을 닫으려면
    //   barrier read 가 create 와 **같은 transaction** 에 있어야 한다.
    //
    //   `.add()` 는 transaction 밖 write 이므로 문서 id 를 먼저 만들고
    //   transaction 안에서 `tx.create` 한다 — 같은 원자 경계다.
    const docRef = db.collection("idCardAccessRequests").doc();
    const idCardBarrierBlocked = await db.runTransaction(async (tx) => {
      if (await srvDeletionBarrierExistsInTx(tx, requesterId)) return true;
      if (await srvDeletionBarrierExistsInTx(tx, targetUserId)) return true;
      tx.create(docRef, {
        requesterId,
        requesterName: a12ReqName,
        requesterBusinessId,
        requesterBusinessName: a12BizName,
        targetUserId,
        targetUserName: typeof targetUserName === "string" ? targetUserName.slice(0, 100) : "",
        reason,
        customReason: customReason ?? null,
        status: "pending",
        requestedAt: admin.firestore.FieldValue.serverTimestamp(),
        applicationId: a12AppId,
      });
      return false;
    });
    if (idCardBarrierBlocked) {
      // [§27] 어느 쪽이 탈퇴 중인지 구체적으로 알려주지 않는다 — 계정 상태를
      //   외부에 더 노출하지 않고 기존 precondition 오류 계약을 재사용한다.
      throw new HttpsError(
        "failed-precondition", "지금은 신분증 열람을 요청할 수 없습니다.");
    }

    // [R8-P3B.2 §20] 요청 문서는 이미 생성됐다 — 알림 실패가 되돌리지 않는다.
    try {
      await srvNotifyIdCardAccessRequested({
        requestId: docRef.id,
        targetUserId,
        businessId: requesterBusinessId,
        businessName: a12BizName, // [AUD-1 A12] 서버 사업장명(클라 값 위조 알림 0)
        reason,
        customReason,
      });
    } catch (e) {
      console.error(
        "⚠️ [createIdCardAccessRequest] 알림 실패 (요청은 생성됨):", e);
    }

    return {requestId: docRef.id, reason: "CREATED"};
  }
);

// ─── callableRespondIdCardAccessRequest ──────────────────────────────────────
// 신분증 열람 요청 응답 (승인/거절) — 요청 대상자(targetUserId = 근로자 본인) 전용
// [F-10-3 FIX] 클라이언트 직접 Firestore 트랜잭션 → CF 이전
//   · expiresAt: DateTime.now() 클라이언트 위조 가능 → 서버 타임스탬프 기반으로 교체
//   · idCardAccessRequests 직접 쓰기는 Trust Boundary 위반 (타인 데이터 + 법적 타임스탬프)
// Input:  { requestId, action: 'approve'|'reject', rejectionReason?: string }
// Output: { success: boolean, alreadyHandled: boolean }
export const callableRespondIdCardAccessRequest = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {requestId, action, rejectionReason} = (request.data ?? {}) as {
      requestId?: string;
      action?: "approve" | "reject";
      rejectionReason?: string;
    };

    if (!requestId) throw new HttpsError("invalid-argument", "requestId가 필요합니다.");
    if (action !== "approve" && action !== "reject") {
      throw new HttpsError("invalid-argument", "action은 'approve' 또는 'reject'여야 합니다.");
    }
    if (rejectionReason !== undefined && rejectionReason.length > 200) {
      throw new HttpsError("invalid-argument", "거절 사유는 200자 이하여야 합니다.");
    }

    const docRef = db.collection("idCardAccessRequests").doc(requestId);
    let savedData: FirebaseFirestore.DocumentData | null = null;

    // pending → approved/rejected 상태 전환 (트랜잭션 — 중복 응답 방지)
    const wasHandled = await db.runTransaction(async (tx) => {
      const doc = await tx.get(docRef);
      if (!doc.exists) throw new HttpsError("not-found", "요청을 찾을 수 없습니다.");
      const data = doc.data()!;

      // targetUserId만 자신의 신분증 열람 요청에 응답 가능
      if (data["targetUserId"] !== callerUid) {
        throw new HttpsError("permission-denied", "본인의 신분증 열람 요청에만 응답할 수 있습니다.");
      }
      if (data["status"] !== "pending") return false; // 이미 처리됨 — 멱등

      const updateFields: Record<string, unknown> = {
        status: action === "approve" ? "approved" : "rejected",
        respondedAt: admin.firestore.FieldValue.serverTimestamp(),
      };
      if (action === "approve") {
        // [F-10-3 FIX] expiresAt: 서버 기준 7일 — 클라이언트 DateTime.now() 위조 제거
        const nowMs = admin.firestore.Timestamp.now().toMillis();
        updateFields["expiresAt"] = admin.firestore.Timestamp.fromMillis(
          nowMs + 7 * 24 * 60 * 60 * 1000
        );
      }
      if (action === "reject" && rejectionReason) {
        updateFields["rejectionReason"] = rejectionReason;
      }
      tx.update(docRef, updateFields);
      savedData = data;
      // [L56 r6] 요청자(관리자)에게 응답 알림 — 응답과 같은 거래의 작업(예전: 커밋 뒤 · 실패 삼킴). 문구 그대로.
      {
        const requesterId = data["requesterId"] as string;
        const targetUserName = (data["targetUserName"] as string | undefined) ?? "";
        const requesterBusinessId = (data["requesterBusinessId"] as string | undefined) ?? "";
        const workerId = data["targetUserId"] as string;
        const notifTitle = action === "approve" ? "신분증 열람 승인됨" : "신분증 열람 거절됨";
        const notifBody = action === "approve"
          ? `${targetUserName}님이 신분증 열람을 승인했습니다.\n7일간 열람 가능합니다.`
          : `${targetUserName}님이 신분증 열람을 거절했습니다.${rejectionReason ? `\n사유: ${rejectionReason}` : ""}`;
        const notifType = action === "approve" ? "idCardAccessApproved" : "idCardAccessRejected";
        const icJobRef = db.collection(NOTIF_JOB_COL).doc();
        tx.create(icJobRef, srvNotificationJobDoc("direct", {
          sourceKind: notifType,
          sourceId: requestId,
          recipientUid: requesterId,
          notificationId: `${notifType}_${requestId}_${icJobRef.id}`,
          payload: {
            userId: requesterId,
            title: notifTitle,
            body: notifBody,
            type: notifType,
            data: {
              requestId,
              businessId: requesterBusinessId,
              workerId,
              action: notifType,
            },
            category: "admin",
            isRead: false,
            createdAt: admin.firestore.FieldValue.serverTimestamp(),
          },
        }));
      }
      return true;
    });

    if (!wasHandled) return {success: false, alreadyHandled: true};

    // [L56 r6] 요청자 알림은 위 거래의 작업이 만든다 — 커밋 뒤 알림 쓰기 0.
    void savedData;

    return {success: true, alreadyHandled: false};
  }
);

// ── [AUD-2 G-1a/b/c] 신분증 열람권 — 사업장 확정 + 호출자 **현재** 소속 판정(공통) ─────────────────────────────
//   `users.businessId` 는 후보를 찾는 힌트일 뿐 인가 근거가 아니다(정책 4). 열람권의 사업장은 열람권 자체(requesterBusinessId ·
//   `business:{id}`)에서, 없으면 지원서에서 확정한다 — 확정하지 못하면 열지 않는다(옛 데이터 포함).
//   소속 = 그 사업장 문서의 ownerId/adminIds, 또는 배정된 SubAdmin(subAdminBusinessIds/subAdminOf) + members.canManageWage.
async function srvIdCardAuthorizedBusinesses(
  callerUid: string, callerData: FirebaseFirestore.DocumentData | undefined
): Promise<Set<string>> {
  const cands = new Set<string>();
  const okId = (x: unknown): x is string => typeof x === "string" && x.length > 0 && !x.includes("/");
  if (okId(callerData?.businessId)) cands.add(callerData!.businessId as string);
  const subIds = Array.isArray(callerData?.subAdminBusinessIds) ? (callerData!.subAdminBusinessIds as unknown[]) : [];
  for (const x of subIds) if (okId(x)) cands.add(x);
  if (okId(callerData?.subAdminOf)) cands.add(callerData!.subAdminOf as string);
  // [판정296 §2-2] 소속 후보를 끝까지 모은다(예전 limit(20) — 21번째 사업장의 정상 열람권이 '소속 아님'으로 잘렸다).
  //   후보는 다음 단계에서 사업장 문서로 다시 확인하므로 넓게 모아도 인가가 넓어지지 않는다.
  const pageAll = async (q: FirebaseFirestore.Query): Promise<FirebaseFirestore.QueryDocumentSnapshot[]> => {
    const out: FirebaseFirestore.QueryDocumentSnapshot[] = [];
    let last: FirebaseFirestore.QueryDocumentSnapshot | undefined;
    for (;;) {
      const pg = await (last ? q.startAfter(last) : q).limit(100).get();
      out.push(...pg.docs);
      if (pg.docs.length < 100) return out;
      last = pg.docs[pg.docs.length - 1];
    }
  };
  const [own, adm] = await Promise.all([
    pageAll(db.collection("businesses").where("ownerId", "==", callerUid)),
    pageAll(db.collection("businesses").where("adminIds", "array-contains", callerUid)),
  ]);
  for (const d of [...own, ...adm]) cands.add(d.id);
  // [J04] 후보마다 같은 판정표(srvDecideBizAuthz — 계정 상태 · 사업장 존재 · 관계 · 두 배정 필드 + 현재 멤버 행 +
  //   canManageWage)로 확인한다. 인가 거절(HttpsError)만 목록에서 빼고, 읽기 실패는 그대로 던진다(빈 목록으로 삼키지 않음).
  const out = new Set<string>();
  for (const bid of cands) {
    const bizRef = db.collection("businesses").doc(bid);
    const [b, m] = await Promise.all([bizRef.get(), bizRef.collection("members").doc(callerUid).get()]);
    if (!b.exists) continue;
    try {
      srvDecideBizAuthz(callerUid, bid, {
        callerData, bizExists: true, bizData: b.data(), memberExists: m.exists, memberData: m.data(),
      }, {perm: "canManageWage"}, "해당 사업장에 대한 권한이 없습니다.");
      out.add(bid);
    } catch (e) {
      if (!(e instanceof HttpsError)) throw e;
    }
  }
  return out;
}

async function srvIdCardGrantBusinessOf(g: FirebaseFirestore.DocumentData): Promise<string | null> {
  const rid = typeof g.requesterId === "string" ? g.requesterId as string : "";
  const fromPrefix = rid.startsWith("business:") ? rid.slice("business:".length) : "";
  const rb = typeof g.requesterBusinessId === "string" ? g.requesterBusinessId as string : "";
  if (rb && fromPrefix && rb !== fromPrefix) return null; // 두 근거가 서로 다르면 모른다
  const biz = rb || fromPrefix;
  if (biz) return biz.includes("/") ? null : biz;
  const appId = typeof g.applicationId === "string" ? g.applicationId as string : "";
  if (!appId || appId.includes("/")) return null;
  const a = await db.collection("applications").doc(appId).get();
  const ab = a.exists ? a.get("businessId") : null;
  return typeof ab === "string" && ab.length > 0 ? ab : null;
}

/** OK | NOT_CURRENT_MEMBER(사업장 모름 포함) | GRANT_APPLICATION_INACTIVE */
async function srvIdCardGrantUsable(
  g: FirebaseFirestore.DocumentData, targetUserId: string, authBiz: Set<string>
): Promise<"OK" | "NOT_CURRENT_MEMBER" | "GRANT_APPLICATION_INACTIVE"> {
  const biz = await srvIdCardGrantBusinessOf(g);
  if (!biz || !authBiz.has(biz)) return "NOT_CURRENT_MEMBER";
  if (!(await srvIdCardGrantApplicationLive(g, targetUserId))) return "GRANT_APPLICATION_INACTIVE";
  return "OK";
}

/**
 * [판정296 §2-2] URL 발급과 표시(Check 단건/배치)가 **같은 판정**을 쓴다 — 소속·지원서(위) 다음에 발급 경로의 나머지 조건:
 *   · grantSource pre_consent* (확정 자동 열람권 · PII-B4-R1 §14 이후 열람 근거 아님) → LEGACY_AUTO_GRANT
 *   · 수동 승인 열람권은 respondedAt + 7일 상한(DS-08B.4) → MANUAL_GRANT_EXPIRED
 *   예전: URL 은 후보 중 소속·지원서를 통과한 **첫** 문서만 보고 그 문서가 자동/만료면 다른 유효 열람권이 있어도 거절했고,
 *   표시는 그 두 조건을 보지 않아 '열람 가능'으로 보였다.
 */
type SrvIdCardIssuable = "OK" | "NOT_CURRENT_MEMBER" | "GRANT_APPLICATION_INACTIVE" | "LEGACY_AUTO_GRANT" | "MANUAL_GRANT_EXPIRED";
async function srvIdCardGrantIssuable(
  g: FirebaseFirestore.DocumentData, targetUserId: string, authBiz: Set<string>
): Promise<SrvIdCardIssuable> {
  const u = await srvIdCardGrantUsable(g, targetUserId, authBiz);
  if (u !== "OK") return u;
  const src = g.grantSource;
  if (typeof src === "string" && src.startsWith("pre_consent")) return "LEGACY_AUTO_GRANT";
  const respondedAt = g.respondedAt as {toMillis?: () => number} | undefined;
  if (respondedAt && typeof respondedAt.toMillis === "function" &&
      Date.now() > respondedAt.toMillis() + 7 * 24 * 60 * 60 * 1000) return "MANUAL_GRANT_EXPIRED";
  return "OK";
}

/**
 * [판정294 F294-DEL-01] 신분증 열람 읽기 fence — 열람권이 가리키는 지원서가 **지금도** 확정 계열인가.
 *   지원서 id 가 있으면 그 지원서(같은 근로자 · 같은 사업장 · CONFIRMED/CONTRACT_PENDING),
 *   없으면 열람권 사업장에 그 근로자의 확정 계열 지원서가 하나라도 있는가(요청 생성 조건과 같은 식).
 *   사업장도 지원서도 모르면 열지 않는다(모름 ≠ 허용). 취소·거절·삭제 뒤 approved 로 남은 열람권으로 새 URL 을 만들지 않는다.
 */
async function srvIdCardGrantApplicationLive(
  g: FirebaseFirestore.DocumentData, targetUserId: string
): Promise<boolean> {
  const rid = typeof g.requesterId === "string" ? g.requesterId : "";
  const biz = (typeof g.requesterBusinessId === "string" && g.requesterBusinessId.length > 0) ?
    g.requesterBusinessId as string : (rid.startsWith("business:") ? rid.slice("business:".length) : "");
  const appId = typeof g.applicationId === "string" ? g.applicationId as string : "";
  if (appId.length > 0) {
    if (appId.includes("/")) return false;
    const a = await db.collection("applications").doc(appId).get();
    if (!a.exists) return false;
    const ad = a.data()!;
    return ad.uid === targetUserId && CONFIRMED_STATUSES.includes((ad.status as string | undefined) ?? "") &&
      (biz.length === 0 || ad.businessId === biz);
  }
  if (biz.length === 0 || biz.includes("/")) return false;
  const q = await db.collection("applications")
    .where("uid", "==", targetUserId)
    .where("businessId", "==", biz)
    .where("status", "in", CONFIRMED_STATUSES)
    .limit(1)
    .get();
  return !q.empty;
}

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  srvReadMyIdCardRequests,
  srvIdCardAccessBatchRead,
};
