// auth/foreign.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {HttpsError} from "firebase-functions/v2/https";
import * as admin from "firebase-admin";
import {isNewCohortUser as skIsNewCohortUser} from "./signup_core";
import {ACCOUNT_DELETION_TOMBSTONE_COL, onCall} from "../common/callable";
import {srvDeleteOrQueueOrphan} from "../common/documents";
import {srvLegacyClosed} from "../common/errors";
import {db} from "../common/firebase";
import {authKakaoSvc} from "./kakao_service";
import {requireAuth} from "../common/guard";

// ── callableCheckForeignIdExists ─────────────────────────────
// [DEPRECATED] AES random IV로 equality 쿼리가 broken — 항상 exists:false 반환.
//   신규 코드: callablePrecheckForeignIdentity + callableFinalizeForeignIdentity 사용.
//   레거시 클라이언트 호환용으로만 유지.
// Input:  { foreignIdNumber: string (암호화됨), role: "USER" | "BUSINESS_ADMIN" }
// Output: { exists: boolean }
export const callableCheckForeignIdExists = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const {foreignIdNumber, role} = request.data as {
      foreignIdNumber?: string;
      role?: string;
    };
    if (!foreignIdNumber || typeof foreignIdNumber !== "string") {
      throw new HttpsError("invalid-argument", "foreignIdNumber가 필요합니다.");
    }
    if (!role || !["USER", "BUSINESS_ADMIN"].includes(role)) {
      throw new HttpsError("invalid-argument", "유효하지 않은 role입니다.");
    }
    // [DEPRECATED] AES random IV → equality 쿼리 결과는 항상 empty (비기능).
    // 하위 호환용으로 exists:false 반환.
    return {exists: false};
  }
);

// ── callablePrecheckForeignIdentity · callableFinalizeForeignIdentity — 닫힘 ──
// [ALFIT-AUTH-KAKAO-ONBOARDING.1 · 판정278 §2] 옛 외국인 Document-First **가입**은
//   등록번호 HMAC sentinel(foreignIdFingerprints)로 가입 identity 를 만들었다.
//   새 흐름은 KG CI 가 가입 identity 이고 등록증은 가입 **후** 서류다(C277-02).
//   그래서 옛 가입 writer 는 서버에서 닫고, 새 계정의 등록증은 아래
//   `callableRegisterForeignIdDocument`(sentinel·중복판정·pending→active 없음)가 받는다.
//   옛 sentinel·deleted_accounts 문서는 보존한다(삭제·초기화·병합 0).
export const callablePrecheckForeignIdentity = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async () => {
    throw srvLegacyClosed("LEGACY_SIGNUP_CLOSED");
  }
);

export const callableFinalizeForeignIdentity = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async () => {
    throw srvLegacyClosed("LEGACY_SIGNUP_CLOSED");
  }
);

// ── callableAbortForeignRegistration ─────────────────────────
// [B.2/B.2.1/B.2.2] 외국인 가입 중단 — registration_pending 계정의 server-authoritative 정리.
//
// 사용 시나리오:
//   callableFinalizeForeignIdentity가 'already-exists'를 throw한 경우:
//   → 해당 외국인등록번호가 다른 계정에 이미 등록되어 있어 현재 pending 가입을 완료 불가.
//   → 이 callable로 자신의 pending 계정을 서버 측에서 완전 정리.
//
// 보안 요건:
//   - 자기 자신의 UID만 정리 가능 (request.auth.uid == 대상 uid)
//   - accountStatus == 'registration_pending'인 계정만 허용 (Firestore doc이 남아있는 경우)
//   - 다른 사용자의 foreignIdFingerprints sentinel: 절대 삭제 금지 (uid 일치 확인 필수)
//   - 자신이 생성한 sentinel만 조건부 삭제
//
// [B.2.1] Idempotent cleanup — 각 단계 독립적으로 이미 삭제된 리소스를 허용:
//   - Storage 404 (not-found) → idempotent success
//   - Auth "user-not-found" → idempotent success
//   - Firestore doc missing → Storage → Auth cleanup 계속 진행 (early return 금지)
//
// [B.2.2] Storage = HARD GATE (sensitive resource principle):
//   - Storage 실패 → Firestore/Auth 삭제 금지 → retry context(Auth) 보존
//   - Firestore 실패 → Auth 삭제 금지 → exception 대신 partial JSON 반환
//   - 신분증 이미지가 남아있는 한 Auth/User를 먼저 삭제하지 않는다
//
// [B.2.2] 정리 순서 (partial failure retry 안전성 최적화):
//   A. Firestore users/{uid} 읽기 — 권한 검증 + fingerprint 정보 수집
//   B. own transient fingerprint sentinel 삭제 (uid 일치 확인)
//   C. Storage idCard_* 삭제 — HARD GATE:
//      실패 시 D/E 금지 → {success:false, partial:true, reason:"STORAGE_RETRYABLE"}
//   D. Firestore users/{uid} 삭제
//      실패 시 E 금지 → {success:false, partial:true, reason:"FIRESTORE_RETRYABLE"}
//   E. Auth user 삭제 — 반드시 마지막 (cleanup capability 유지)
//      실패 시 → {success:false, partial:true, reason:"AUTH_RETRYABLE"}
//      (Firestore/Storage 이미 정리됐으나 Auth user 살아있어 재시도 가능)
export const callableAbortForeignRegistration = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const uid = requireAuth(request);

    // A. Firestore 문서 읽기 — 권한 검증 + cleanup metadata 수집
    const userRef = db.collection("users").doc(uid);
    const userSnap = await userRef.get();

    // user doc 없는 경우: Firestore는 이미 정리됐거나 signUp()이 실패한 케이스.
    // Storage path는 deterministic(uid 기반)이므로 doc 없이도 cleanup 가능.
    // early return 금지 — Storage → Auth cleanup 계속 진행.
    // [ALFIT-AUTH-KAKAO-ONBOARDING.1 · 판정278 §2] 옛 QA pending 전용으로 좁힌다.
    //   · 탈퇴 freeze(tombstone)가 선 UID 는 Final 이 정리 주인이다 — 여기서 Storage·Auth 를
    //     지우면 삭제 gate 를 거치지 않은 Auth-tail 이 생긴다.
    //   · 새 흐름 계정(카카오 링크 보유)은 pending 이 없다 — 중단 대상이 아니다.
    const [abortTomb, abortIsProvider] = await Promise.all([
      db.collection(ACCOUNT_DELETION_TOMBSTONE_COL).doc(uid).get(),
      authKakaoSvc.isProviderAccount(uid),
    ]);
    if (abortTomb.exists || abortIsProvider ||
        (userSnap.exists && skIsNewCohortUser(userSnap.data()))) {
      throw new HttpsError("failed-precondition",
        "가입 대기 중인 계정에만 중단 요청이 허용됩니다.");
    }
    if (!userSnap.exists) {
      console.info(`[callableAbortForeignRegistration] user doc 없음, Storage→Auth cleanup 시도 (uid=${uid})`);
    } else {
      const data = userSnap.data()!;
      const status = data.accountStatus as string | undefined;
      if (status !== "registration_pending") {
        // ACTIVE 계정 등 완료된 계정은 삭제 거부 — user doc이 살아있어 확인 가능
        throw new HttpsError(
          "failed-precondition",
          "가입 대기 중인 계정에만 중단 요청이 허용됩니다."
        );
      }
    }

    // B. 자신이 생성한 fingerprint sentinel 삭제는 D 의 users 삭제 거래 안으로 옮겼다.
    //    [DOC-PRODUCT-DELETE.8] 예전에는 여기(거래 밖)서 먼저 지웠다. 그 뒤 같은 계정의
    //    가입이 끝나 active 가 되면 중단은 D 에서 거절되지만 sentinel 은 이미 없다 —
    //    완료된 계정의 외국인 중복 가입 차단이 사라진다.

    // C. Storage ID 카드 파일 삭제 — HARD GATE
    //    [B.2.2] Storage 실패 시 Firestore/Auth 삭제 금지: retry context(Auth) 보존.
    //    신분증 이미지가 남아있는데 Auth부터 삭제하면 cleanup capability를 잃는다.
    //    404 (object-not-found) = 이미 삭제됨 → idempotent success.
    //    transient/internal/network 오류 = real failure → STORAGE_RETRYABLE 반환.
    //
    // [DOC-PRODUCT-DELETE.8] 사진마다 정리 대기 거래를 거친다(업로드 판정과 같은 규약).
    //   그 사이 같은 계정의 가입이 진행돼 그 사진이 현재가 됐으면 지우지 않는다 —
    //   지금 현재인 사진은 users 문서를 지운 뒤(E 앞)에 지운다.
    let storageFail = false;
    const abortDeferred: string[] = [];
    try {
      const bucket = admin.storage().bucket();
      const [files] = await bucket.getFiles({prefix: `users/${uid}/idCard_`});
      for (const f of files) {
        const r = await srvDeleteOrQueueOrphan(uid, f.name, null, true);
        if (r === "CURRENT") abortDeferred.push(f.name);
        else if (r === "QUEUED" || r === "SKIPPED") storageFail = true;
      }
      if (storageFail) {
        console.warn(`[callableAbortForeignRegistration] Storage 정리 미완료 (uid=${uid})`);
      }
    } catch (storErr) {
      storageFail = true;
      console.warn(`[callableAbortForeignRegistration] Storage 접근 실패 (uid=${uid}): ${storErr}`);
    }

    // [B.2.2] Storage HARD GATE: 실패 시 즉시 반환 — Firestore/Auth 삭제 금지.
    // user doc + Auth 보존 → 동일 인증 컨텍스트로 재시도 가능.
    if (storageFail) {
      return {success: false, partial: true, reason: "STORAGE_RETRYABLE"};
    }

    // D. Firestore users/{uid} 삭제 — doc이 이미 없으면 no-op
    //    [B.2.2] 실패 시 exception 대신 partial JSON 반환: Auth 삭제 금지.
    //    user doc 존재 → Auth 살아있어 재시도 가능.
    //
    // [R7-P4.4E.11C.0C.1.1 §2·§6·§9·§21] **판정과 삭제를 같은 경계로.**
    //
    //   예전에는 A 단계에서 읽은 snapshot(`userSnap`)으로 여기까지 와서
    //   지웠다. 그 사이에 계정삭제 freeze 가 commit 되면 이 순서가 성립한다.
    //
    //     Abort: registration_pending 읽음 (transaction 밖)
    //     Freeze: tombstone + accountStatus="deleting" commit
    //     Abort: stale read 를 들고 user 문서 삭제
    //
    //   결과는 `tombstone 있음 + user 문서 없음` 이다. 그런데 Final 의
    //   어떤 gate 도 통과하지 않았다 — `.0C.1` 의 Auth-tail 증거를 가짜로
    //   만들어 버린다.
    //
    //   그래서 fresh read 와 delete 를 한 transaction 에 둔다. freeze 가
    //   같은 `users/{uid}` 를 쓰므로 경합하면 이 transaction 이 재시도되고,
    //   재시도에서 `deleting` 을 관측해 거부된다.
    //
    //   [§21] tombstone 도 같은 read-set 에 넣는다. 그래야 비정상 상태
    //   (`tombstone 있음 + registration_pending`)에서도 거부된다 —
    //   freeze projection 이 수렴하기를 기다리지 않는다.
    //
    //   [§24] transaction 안에는 Firestore read/delete 만 둔다. Storage·
    //   Auth·알림은 들어가지 않는다(B·C 단계는 이미 밖에서 끝났다).
    {
      const tombRefForAbort = db
        .collection(ACCOUNT_DELETION_TOMBSTONE_COL).doc(uid);
      let fsFail = false;
      try {
        await db.runTransaction(async (tx) => {
          const [freshUser, freshTomb] = await Promise.all([
            tx.get(userRef), tx.get(tombRefForAbort),
          ]);
          if (freshTomb.exists) {
            // 계정삭제 journey 가 시작된 계정이다 — 가입중단이 아니다.
            throw new HttpsError(
              "failed-precondition",
              "탈퇴 처리 중인 계정입니다."
            );
          }
          if (!freshUser.exists) return; // 이미 없음 — 멱등 no-op
          const freshStatus =
            freshUser.data()?.accountStatus as string | undefined;
          if (freshStatus !== "registration_pending") {
            throw new HttpsError(
              "failed-precondition",
              "가입 대기 중인 계정에만 중단 요청이 허용됩니다."
            );
          }
          // [DOC-PRODUCT-DELETE.8] 자신이 만든 fingerprint sentinel 은 users 문서와 같은
          //   거래에서 지운다 — 다른 UID 소유면 건드리지 않는다(멱등).
          const fp = freshUser.data()?.foreignIdentityFingerprint as string | undefined;
          const fpRole = freshUser.data()?.role as string | undefined;
          if (fp && fpRole) {
            const fpRef = db.collection("foreignIdFingerprints").doc(`${fp}_${fpRole}`);
            const fpSnap = await tx.get(fpRef);
            if (fpSnap.exists && (fpSnap.data()?.uid as string | undefined) === uid) {
              tx.delete(fpRef);
            }
          }
          tx.delete(userRef);
        });
      } catch (fsErr) {
        if (fsErr instanceof HttpsError) throw fsErr; // 정책 거부는 그대로
        console.error(
          "[callableAbortForeignRegistration] Firestore 삭제 실패 — " +
          `code=${(fsErr as {code?: unknown})?.code ?? "unknown"}`);
        fsFail = true;
      }
      if (fsFail) {
        return {success: false, partial: true, reason: "FIRESTORE_RETRYABLE"};
      }
    }

    // E. Auth 계정 삭제 — Storage + Firestore 성공 후에만 실행 (반드시 마지막)
    //    [B.2.2] 실패 시: Firestore/Storage 이미 정리됨 + Auth user 살아있음 → 재시도 가능.
    //    "auth/user-not-found" → 이미 삭제됨 → idempotent success.
    // [DOC-PRODUCT-DELETE.8] 지금 현재였던 사진 — users 문서가 지워진 뒤라 더는 참조되지
    //   않는다(그 사이 문서가 다시 생겨 현재가 됐으면 정리 함수가 CURRENT 로 남긴다).
    for (const p of abortDeferred) {
      const r = await srvDeleteOrQueueOrphan(uid, p, null, true);
      if (r !== "DELETED" && r !== "OTHER_GENERATION") {
        return {success: false, partial: true, reason: "STORAGE_RETRYABLE"};
      }
    }
    let authFail = false;
    try {
      await admin.auth().deleteUser(uid);
    } catch (authErr: unknown) {
      const code = (authErr as {code?: string}).code;
      if (code === "auth/user-not-found") {
        // 이미 삭제됨 → idempotent success
      } else {
        authFail = true;
        console.error(`[callableAbortForeignRegistration] Auth 삭제 실패 (uid=${uid}): ${authErr}`);
      }
    }

    if (authFail) {
      // Firestore/Storage는 정리됐으나 Auth user 남음. Auth 살아있어 재시도 가능.
      return {success: false, partial: true, reason: "AUTH_RETRYABLE"};
    }

    return {success: true, partial: false};
  }
);
