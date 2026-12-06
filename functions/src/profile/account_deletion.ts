// profile/account_deletion.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {HttpsError} from "firebase-functions/v2/https";
import * as admin from "firebase-admin";
import * as crypto from "crypto";
import {srvHasActualWorkStarted, srvOccupiesSeatToday} from "../common/attendance";
import {
  ACCOUNT_DELETION_TOMBSTONE_COL,
  ACCOUNT_STATUS_DELETING,
  allowDuringAccountDeletion,
  onCall,
} from "../common/callable";
import {srvLegacyClosed, srvQueryAllDocs} from "../common/errors";
import {db} from "../common/firebase";
import {authKakaoSvc} from "../auth/kakao_service";
import {CONFIRMED_STATUSES} from "../common/statuses";
import {TAX_ID_COL} from "../common/tax_identity";
import {srvKstDateNum} from "../common/kst";
import {
  srvCountOrphanMoneyObligations,
  srvCountStaleOwnerBusinesses,
  srvCountWorkerUnpaidPayableWages,
} from "./shared";
import type {SrvStaleOwnerBusinesses} from "./shared";
import {requireAuth} from "../common/guard";

// ── recordDeletedAccount — 닫힘(판정278 §2 · B277-03) ────────────────
//   예전 독립 callable 은 탈퇴 freeze·최근 재인증 없이 deleted_accounts 를 추가하고
//   옛 native sentinel 을 지웠다. 탈퇴 이력 기록은 callableDeleteAccountPreData(BEGIN)
//   하나가 소유한다 — 이 경로는 lib 호출 0(READ-1 §7)이며 새 계정 제한도 건드리지 않는다.
export const recordDeletedAccount = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async () => {
    throw srvLegacyClosed("LEGACY_SIGNUP_CLOSED");
  }
);

// ─── callableGetAccountDeletionRecoveryState ─────────────────────────────────
// [R7-P4.4E.11C.0C §2·§16·§17·§48] 삭제가 끝나지 않은 계정에게 **재개 경로**를
// 돌려준다.
//
//   마지막 Auth 삭제가 실패하면 이 상태가 남는다.
//
//     Auth identity 존재 · users/{uid} 없음 · tombstone 존재
//
//   그런데 클라이언트는 user 문서가 없으면 조건 없이 signOut 했다. 다시
//   로그인해도 같은 구조라 로그인 → 로그아웃 루프가 되고, **삭제를 끝낼
//   경로에 도달할 수 없었다.**
//
//   [§16] 판정을 클라이언트가 추측하지 않는다. canonical 조건은
//   `account_deletion_tombstones/{uid}` 존재이고, 그 컬렉션의 클라이언트
//   read 는 전면 차단이다(§17 — rules 를 넓히지 않는다). 그래서 서버가
//   읽어 **최소 사실만** 돌려준다.
//
//   [§48·§50] self-only 다. 입력 uid 를 받지 않으므로 타 계정 상태를 물을
//   방법이 없다. tombstone 에 새 필드를 만들지 않고 존재 여부만 본다.
//
//   [§49] user 문서를 되살리지 않는다 — 읽기 전용이다.
export const callableGetAccountDeletionRecoveryState = onCall(
  allowDuringAccountDeletion({region: "asia-northeast3", enforceAppCheck: true}),
  async (request) => {
    const uid = requireAuth(request);
    const [tombSnap, userSnap] = await Promise.all([
      db.collection(ACCOUNT_DELETION_TOMBSTONE_COL).doc(uid).get(),
      db.collection("users").doc(uid).get(),
    ]);
    const accountStatus = userSnap.exists ?
      ((userSnap.data()?.["accountStatus"] as string | undefined) ?? null) :
      null;
    return {
      // canonical deletion truth — user 문서보다 오래 산다.
      deletionInProgress: tombSnap.exists,
      userDocExists: userSnap.exists,
      // user 문서가 있을 때만 의미가 있는 보조 projection.
      accountStatus,
      // [ALFIT-AUTH-KAKAO-ONBOARDING.1 §2.9] 재확인 방법 — 문서가 없어도 링크로 판별한다.
      reauthMethod: (await authKakaoSvc.isProviderAccount(uid)) ? "kakao_kg" : "password",
    };
  }
);

// ─── callableDeleteAccountPreData ────────────────────────────────────────────
// 탈퇴 처리: 탈퇴기록 저장 + 개인정보 익명화 & 연관 문서 삭제 (병렬)
// [CF-MERGED] recordDeletedAccount 통합 — CF 호출 1건 절약 (클라이언트 4→3 CF 호출)
// Admin SDK → 각 컬렉션 LIST 규칙 isSuperAdmin only 제한 우회
export const callableDeleteAccountPreData = onCall(
  allowDuringAccountDeletion({region: "asia-northeast3", enforceAppCheck: true, timeoutSeconds: 120}),
  async (request) => {
    const uid = requireAuth(request);

    // ═══════════════════════════════════════════════════════════
    // BEGIN DELETION — [R7-P4.4E.11C.0C.0a §0·§4·§8·§9]
    //
    //   .0B 는 barrier 를 Final 안에서 세웠다. 그런데 클라이언트의 실제
    //   순서는 PreData → Applications → Final 이다. 그래서 Applications
    //   cleanup 이 끝난 뒤 Final 에 들어가기까지 창이 열려 있었다 —
    //   그 사이 다른 기기가 새 지원·초대수락·확정을 만들면 cleanup 은
    //   이미 지나갔고 Final 은 그것을 보지 않는다.
    //
    //   그래서 freeze 를 **cleanup 보다 앞으로** 옮긴다. freeze 가 commit
    //   된 뒤에는 새 사실이 생기지 않으므로, 뒤따르는 cleanup 은 **더 이상
    //   자라지 않는 유한한 집합**을 정리하게 된다.
    //
    //   PreData 를 BEGIN owner 로 승격한 이유: 구버전 client 를 포함해
    //   모든 정상 탈퇴가 이미 이 함수를 첫 번째로 호출한다. 새 Begin
    //   callable 을 만들면 구버전 client 는 그것을 부르지 않는다.
    //
    //   [§5] precondition 은 Final 과 **같은 helper** 를 쓴다 — 두 곳에
    //   복제하면 한쪽만 고쳐질 때 조용히 갈라진다.
    //   [§9] freeze 가 실패하면 아래 destructive cleanup 을 하나도 하지
    //   않는다. 그래서 freeze 가 이 함수의 **첫 번째** 작업이다.
    // ═══════════════════════════════════════════════════════════
    await srvAssertAccountDeletionAllowed(
      uid, request.auth!.token as unknown as Record<string, unknown>);
    const frozen = await srvEnsureAccountDeletionTombstone(uid);
    if (!frozen) {
      throw new HttpsError(
        "internal",
        "탈퇴 처리를 시작할 수 없습니다. 잠시 후 다시 시도해주세요."
      );
    }

    // [CF-MERGED] recordDeletedAccount 로직 — users 문서가 아직 존재할 때 선행 실행
    // users 문서는 callableDeleteAccountFinal에서 삭제 → 이 단계에서 ciHash/phone 읽기 가능
    // [AUTH-H2] Admin SDK → deleted_accounts if false 규칙 우회 (클라이언트 직접 쓰기 차단 유지)
    // [BUG-H023 FIX] 블랙리스트 사용자 기록 실패 시 throw (영구 차단 보장)
    //   일반 사용자: best-effort(30일 제한 실패 허용)
    //   블랙리스트: 기록 실패 시 탈퇴 자체를 차단 → 재가입 허점 원천 차단
    {
      let isBlacklisted = false;
      let userDocFetched = false; // [H-2 FIX] DB 조회 성공 여부 추적 (fail-closed용)
      try {
        const userSnapForRecord = await db.collection("users").doc(uid).get();
        userDocFetched = true;
        if (userSnapForRecord.exists) {
          const userData = userSnapForRecord.data() ?? {};
          const ciHash = userData["ciHash"] as string | undefined;
          const phone = userData["phone"] as string | undefined;
          const phoneHash = phone
            ? crypto.createHash("sha256").update(phone).digest("hex")
            : undefined;
          // [RC-03A] 외국인 fingerprint — foreignIdFingerprints sentinel 삭제 + deleted_accounts 기록에 포함
          const foreignFingerprint = userData["foreignIdentityFingerprint"] as string | undefined;
          isBlacklisted = userData["isBlacklisted"] === true;
          if (ciHash || phoneHash || foreignFingerprint) {
            // [E-015/H-019 FIX] 멱등 체크 — 재시도 시 deleted_accounts 중복 생성 방지
            //   PreData CF 재시도 시 동일 uid로 add()가 두 번 실행되어 레코드가 복수 생성됨
            //   → uid 기준 기존 레코드 확인 후 없을 때만 생성
            const existingSnap = await db.collection("deleted_accounts")
              .where("uid", "==", uid)
              .limit(1)
              .get();
            if (!existingSnap.empty) {
              console.info(`callableDeleteAccountPreData: deleted_accounts already exists (${uid}), skip`);
            } else {
              const recordDocData: Record<string, unknown> = {
                uid,
                deletedAt: admin.firestore.FieldValue.serverTimestamp(),
                isBlacklisted,
                noShowCount: userData["noShowCount"] ?? 0,
                role: userData["role"] ?? "USER",
              };
              if (ciHash) recordDocData["ciHash"] = ciHash;
              if (phoneHash) recordDocData["phoneHash"] = phoneHash;
              // [RC-03A] 외국인 fingerprint를 deleted_accounts에 기록
              //   → callableFinalizeForeignIdentity의 30일 게이트가 이 값으로 중복 탈퇴 계정 조회
              if (foreignFingerprint) recordDocData["foreignIdentityFingerprint"] = foreignFingerprint;
              if (!isBlacklisted) {
                recordDocData["canReregisterAt"] = admin.firestore.Timestamp.fromDate(
                  new Date(Date.now() + 30 * 24 * 60 * 60 * 1000)
                );
              }
              await db.collection("deleted_accounts").add(recordDocData);

              // [NATIVE-IDENTITY-03] sentinel 삭제 — 탈퇴 후 30일 재가입 허용
              // blacklisted 계정도 sentinel은 삭제: 영구 차단은 deleted_accounts.isBlacklisted 가 담당
              const recordRole = recordDocData["role"] as string | undefined;
              if (ciHash && (recordRole === "USER" || recordRole === "BUSINESS_ADMIN")) { // srv-common-ok: 가입 슬롯 역할 구분(sentinel id) — 인가 아님
                const sentinelId = `${ciHash}_${recordRole}`;
                try {
                  await db.collection("nativeIdentityFingerprints").doc(sentinelId).delete();
                } catch (e) {
                  console.warn(`callableDeleteAccountPreData: nativeIdentityFingerprints 삭제 실패 (${sentinelId}):`, e);
                }
              }

              // [RC-03A] foreignIdFingerprints sentinel 삭제 — 탈퇴 후 30일 경과 시 재가입 가능
              // nativeIdentityFingerprints와 대칭: blacklisted도 sentinel 삭제 (영구 차단은 deleted_accounts.isBlacklisted 담당)
              // 삭제 전 deleted_accounts.add() 완료 보장 → 30일 게이트 활성화 후 sentinel 해제 순서 유지
              if (foreignFingerprint && (recordRole === "USER" || recordRole === "BUSINESS_ADMIN")) { // srv-common-ok: 가입 슬롯 역할 구분(sentinel id) — 인가 아님
                const foreignSentinelId = `${foreignFingerprint}_${recordRole}`;
                try {
                  await db.collection("foreignIdFingerprints").doc(foreignSentinelId).delete();
                  console.info(`callableDeleteAccountPreData: foreignIdFingerprints sentinel 삭제 완료 (${foreignSentinelId})`);
                } catch (e) {
                  console.warn(`callableDeleteAccountPreData: foreignIdFingerprints 삭제 실패 (${foreignSentinelId}):`, e);
                }
              }
            }
          }
        }
        // [PII-B4-R1.4 §57] 세무 identity도 계정 생명주기에 붙는다.
        //   탈퇴한 계정의 식별번호가 고아로 남지 않게 한다.
        //
        //   ⚠️ 법정 보존 의무(국세기본법 §85의3 등)와의 관계는 아직 확정되지
        //   않았다. 지금은 신고 기능 자체가 없어 보존할 제출물이 없으므로
        //   삭제한다. 신고가 도입되면 이 자리에서 다시 판단해야 한다
        //   (docs/tax_identity_cutover_checklist.md §3-4).
        try {
          await db.collection(TAX_ID_COL).doc(uid).delete();
        } catch (e) {
          console.warn(`callableDeleteAccountPreData: taxIdentities 삭제 실패 (${uid}):`, e);
        }
      } catch (e) {
        console.error(`callableDeleteAccountPreData: recordDeletedAccount failed (${uid}):`, e);
        if (!userDocFetched || isBlacklisted) {
          // [H-2 FIX] fail-closed: users.get() 실패 → 블랙리스트 여부 판별 불가 → 탈퇴 차단
          // isBlacklisted가 true인 경우도 동일: 재가입 영구 차단 레코드 미생성 → 탈퇴 차단
          throw new HttpsError(
            "internal",
            "탈퇴 처리 중 오류가 발생했습니다. 잠시 후 다시 시도해주세요."
          );
        }
        // 일반 사용자: best-effort — 30일 재가입 제한 실패는 허용
      }
    }

    // [R7-P4.4E.11C.0C.0a.4 §9] 술어를 복붙하지 않는다.
    //   PreData 와 Final 이 **같은 목록**(srvDeletionOwnedQueryTargets)을
    //   돌린다. 한쪽만 고쳐질 때 "치웠다"와 "남았다"가 서로 다른 것을 세는
    //   것을 구조적으로 막는다. op 번호는 기존 failedOps 와 같은 순서다.
    const paginateUpdate = async (col: string, field: string, data: Record<string, unknown>) => {
      let hasMore = true;
      while (hasMore) {
        const snap = await db.collection(col).where(field, "==", uid).limit(100).get();
        if (snap.empty) break;
        hasMore = snap.docs.length === 100;
        const batch = db.batch();
        for (const doc of snap.docs) batch.update(doc.ref, data);
        await batch.commit();
      }
    };
    const paginateDelete = async (col: string, field: string) => {
      let hasMore = true;
      while (hasMore) {
        const snap = await db.collection(col).where(field, "==", uid).limit(100).get();
        if (snap.empty) break;
        hasMore = snap.docs.length === 100;
        const batch = db.batch();
        for (const doc of snap.docs) batch.delete(doc.ref);
        await batch.commit();
      }
    };

    //   op0 review_requests(익명화) · op1·op2 monthly_reviews(익명화) ·
    //   op3·op4 idCardAccessRequests(삭제) · op5 trust_score_history(익명화) ·
    //   op6 member_invitations(삭제) · op7 member_invitations(익명화)
    const results = await Promise.allSettled(
      srvDeletionOwnedQueryTargets().map((t) =>
        t.patch === null ?
          paginateDelete(t.col, t.field) :
          paginateUpdate(t.col, t.field, t.patch)
      )
    );
    const failed: string[] = [];
    results.forEach((r, i) => {
      if (r.status === "rejected") {
        console.error(`callableDeleteAccountPreData op${i}:`, (r as PromiseRejectedResult).reason);
        failed.push(`op${i}`);
      }
    });
    return {success: true, failedOps: failed};
  }
);

/**
 * [R7-P4.4E.11C.0B §5·§12·§13·§14·§15·§53] barrier 를 세운다(멱등).
 *
 *   [§5] **존재 자체가 barrier 다.** status·phase·completed 같은 값을
 *   Storage Rules 가 해석하게 만들지 않는다. 삭제 중이든, partial 이든,
 *   user 문서가 사라졌든, Auth 삭제가 실패했든, 완전히 끝났든 —
 *   그 UID 에 새 Storage write 를 다시 열어 줄 단계는 없다.
 *
 *   [§6] 필드는 최소다. UID 는 document key 에 이미 있으므로 중복 저장하지
 *   않고, 이름·연락처·CI·계좌·경로 목록 같은 것은 담지 않는다.
 *
 *   [§13·§53] 재호출은 성공 동치다. 이미 있으면 `barrierAt` 을 그대로
 *   둔다 — 재시도마다 시각을 되돌리면 "언제부터 막혔는가"를 잃는다.
 *   Final 호출 전에 이미 존재하는 경우도 fail-safe 로 그대로 쓴다.
 *
 *   [§14·§15] key 는 `request.auth.uid` 하나다. `.add()` 나 클라이언트가
 *   보낸 uid 를 쓰지 않는다 — Storage Rules 가 조회할 수 있어야 하고,
 *   남의 계정을 봉쇄할 수 있으면 안 된다.
 *
 *   [§72] 로그에 전체 uid·경로를 남기지 않는다.
 *
 * @param {string} uid 계정 소유자 (canonical caller uid)
 * @return {Promise<boolean>} barrier 가 확실히 서 있는가
 */
async function srvEnsureAccountDeletionTombstone(
  uid: string
): Promise<boolean> {
  if (typeof uid !== "string" || uid.length === 0 ||
      uid.includes("/") || uid.includes("..")) {
    console.error("[accountDeletionTombstone] uid 형식이 안전하지 않다");
    return false;
  }
  const tombRef = db.collection(ACCOUNT_DELETION_TOMBSTONE_COL).doc(uid);
  const userRef = db.collection("users").doc(uid);
  try {
    // [R7-P4.4E.11C.0C.0a §6·§7·§14] tombstone 과 domain freeze projection 을
    //   **같은 트랜잭션**에서 맞춘다. 둘이 어긋난 상태를 중간에 관측할 수
    //   없어야 하고, 어긋나 있으면 frozen 쪽으로 수렴시킨다.
    const out = await db.runTransaction(async (tx) => {
      const [tombSnap, userSnap] = await Promise.all([
        tx.get(tombRef), tx.get(userRef),
      ]);
      // [ALFIT-AUTH-KAKAO-ONBOARDING.1 §2.9] 새 계정은 freeze 와 **같은 거래**에서
      //   identities 역할 슬롯을 'deleting' 으로 — 가입 거래가 이 슬롯을 점유로 본다
      //   (탈퇴↔같은 역할 재가입 경합 차단). 읽기는 쓰기 전에 끝낸다.
      const identityFreeze = await authKakaoSvc.freezeIdentityReadInTx(
        tx, uid, userSnap.exists ? userSnap.data() : undefined);
      const hadTomb = tombSnap.exists;
      const status = userSnap.exists ?
        (userSnap.data()?.["accountStatus"] as string | undefined) :
        undefined;

      // [§8] 기존 tombstone 의 barrierAt 은 건드리지 않는다 — 재시도마다
      //   시각을 되돌리면 "언제부터 막혔는가"를 잃는다.
      //
      // [R7-P4.4E.11C.0C.1 §3·§5·§25] user 문서가 **없는 상태에서 새로**
      //   만들지 않는다.
      //
      //   Auth-tail 재개는 "tombstone 있음 + user 문서 없음" 을 "Final 이
      //   모든 pre-Auth gate 를 통과했다" 는 증거로 쓴다. 그 추론이
      //   성립하려면 tombstone 이 **user 문서가 살아 있을 때** 세워졌어야
      //   한다 — 그래야 그 뒤의 user 문서 삭제 주인이 Final 뿐이라는 말이
      //   성립한다(클라이언트 삭제·재생성은 rules 가 막는다).
      //
      //   user 문서가 이미 없는데 tombstone 도 없다면 그것은 재개할 삭제가
      //   아니다(§32). 거부하면 호출부가 `FIRESTORE_RETRYABLE` 로 멈추고
      //   Auth 는 건드리지 않는다.
      if (!hadTomb && !userSnap.exists) {
        return {hadTomb, projected: false, userExists: false, refused: true};
      }
      if (!hadTomb) {
        tx.set(tombRef, {
          barrierAt: admin.firestore.FieldValue.serverTimestamp(),
          schemaVersion: 1,
        });
      }
      // [§7] user 문서가 남아 있는 동안만 projection 을 맞춘다. 이미 지워진
      //   뒤(Final retry)에는 되살리지 않는다 — 그건 삭제를 되돌리는 일이다.
      let projected = false;
      if (userSnap.exists && status !== ACCOUNT_STATUS_DELETING) {
        tx.update(userRef, {accountStatus: ACCOUNT_STATUS_DELETING});
        projected = true;
      }
      if (identityFreeze) identityFreeze(tx);
      return {
        hadTomb, projected, userExists: userSnap.exists, refused: false,
      };
    });
    const tombState = out.hadTomb ?
      "existed" : (out.refused ? "refused" : "created");
    console.info(
      "[accountDeletionTombstone] " +
      `tombstone=${tombState}` +
      ` projection=${out.projected ? "set" : "unchanged"}` +
      ` userDoc=${out.userExists ? "present" : "absent"}`);
    if (out.refused) {
      // [§32] 재개할 삭제가 아니다 — 호출부가 fail-closed 로 멈춘다.
      return false;
    }
    return true;
  } catch (e) {
    console.error(
      "[accountDeletionTombstone] freeze failed — " +
      `code=${(e as {code?: unknown})?.code ?? "unknown"}`);
    return false;
  }
}

/** [R7-P4.4E.11C.0C.0a.6.2] 탈퇴가 **취소·무효화해 버릴** 약속의 범위. */
type SrvWithdrawPromiseScope = {
  /** 이 탈퇴로 비활성화될 사업장 수. */
  soleBusinesses: number;
  /** 그 사업장들에서 **취소될** 살아 있는 확정 약속 수. */
  liveConfirmed: number;
  /** 그 사업장들에서 **무효화될** 서명 대기 계약 수. */
  pendingContracts: number;
};

/**
 * [R7-P4.4E.11C.0C.0a.6.2 §2·§3·§4·§5] 확정은 약속이다.
 *
 *   `callableGetWithdrawBlockers` 는 확정 근무자·고정계약이 있으면 탈퇴를
 *   막는다. 그런데 서버 삭제 경계에는 그 정책이 없었다. 그래서 직접
 *   호출하면 통과하고, Final 이 사업장을 비활성화하면
 *   `onBusinessDeactivated` 가 확정 지원서를 `CANCELED` 로, 서명 대기
 *   계약을 `voided` 로 바꾼다. **계정 탈퇴가 남의 근무 약속을 취소하는
 *   business mutation 이 되는 것이다.**
 *
 *   [§5] teardown 이 모순 없이 종결한다는 사실은 그 사건을 **허용할지**에
 *   대한 답이 아니다. safety mechanism 과 authorization 은 다르다.
 *   repo 와 CLAUDE.md 에 "관리자 탈퇴 시 미래 확정 약속 자동취소를
 *   허용한다"는 명시적 product decision 은 없다 — 유일한 자동취소 정책은
 *   확정 시 겹치는 **PENDING** 자동취소다. 그래서 더 강한 명시적 계약인
 *   현재 hardBlock 을 서버에서도 집행한다.
 *
 *   [§3·§16-C5] 범위는 **비활성화될 사업장**이다. 공동 관리자가 남으면
 *   Final 은 `adminIds` 에서 uid 만 빼고 사업장은 그대로 산다 — 약속이
 *   하나도 취소되지 않으므로 막을 이유가 없다. 판정 술어는 Final 의
 *   business cleanup 과 **같다**(`adminIds.length === 1`).
 *   `canManageWage` 서브관리자는 사업장을 살려 두지 못한다 — 급여
 *   continuity(§9)와 약속 continuity 의 술어가 다른 이유다.
 *
 *   [§16-C3·C4] 세는 것은 **취소될 약속**뿐이다.
 *     · PENDING 은 약속이 아니다(기존에도 warning) — 세지 않는다
 *     · 좌석을 반납한 건·기간이 끝난 장기 약속 — 세지 않는다
 *     · 단기 과거 근무일 — 미래 약속이 아니다, 세지 않는다
 *     · 실근무가 시작된 건 — teardown 이 `preserved` 로 **보존**한다.
 *       취소되지 않으므로 이 blocker 가 아니다(돈은 §6 gate 소관)
 *
 * @param {string} uid 탈퇴하려는 관리자
 * @return {Promise<SrvWithdrawPromiseScope>} 취소·무효화될 약속 범위
 */
async function srvCountWithdrawPromiseScope(
  uid: string
): Promise<SrvWithdrawPromiseScope> {
  const out: SrvWithdrawPromiseScope = {
    soleBusinesses: 0, liveConfirmed: 0, pendingContracts: 0,
  };
  if (typeof uid !== "string" || uid.length === 0) return out;

  const bizSnap = await db.collection("businesses")
    .where("adminIds", "array-contains", uid)
    .get();
  const sole = bizSnap.docs.filter((d) => {
    if (d.data()["deactivatedAt"]) return false;
    const adminIds = (d.data()["adminIds"] as string[] | undefined) ?? [];
    return adminIds.length === 1 && adminIds.includes(uid); // srv-common-ok: 유일 관리자 사업장 찾기(탈퇴 차단 조건) — 인가 아님
  });
  out.soleBusinesses = sole.length;
  if (sole.length === 0) return out;

  const todayNum = srvKstDateNum(new Date());
  /** 단기 약속의 근무일이 오늘 이후인가 — 과거 약속은 미래 약속이 아니다. */
  const futureShortTerm = (d: FirebaseFirestore.DocumentSnapshot): boolean => {
    if (d.get("type") === "long_term") return true;
    const wd = d.get("workDate") as admin.firestore.Timestamp | undefined;
    if (!wd || typeof wd.toDate !== "function") return true; // 모르면 산 것으로
    return srvKstDateNum(wd.toDate()) >= todayNum;
  };

  for (const biz of sole) {
    const [appSnaps, contracts] = await Promise.all([
      // [server_297 · H3 같은 꼴] 끝까지 읽는다(예전 limit 200 한 페이지 — 지난 확정 이력이 많으면 뒤의 살아 있는 약속을 놓쳤다).
      Promise.all(CONFIRMED_STATUSES.map((st) => srvQueryAllDocs(
        db.collection("applications")
          .where("businessId", "==", biz.id)
          .where("status", "==", st)
          .select("status", "type", "workDate", "workEndDate",
            "actualResignDate", "staffingReleasedAt"), 200, 10000))),
      db.collection("employment_contracts")
        .where("businessId", "==", biz.id)
        .where("status", "in", ["pending_employer", "pending_worker"])
        .count()
        .get(),
    ]);
    out.pendingContracts += contracts.data().count;

    const candidates: FirebaseFirestore.QueryDocumentSnapshot[] = [];
    if (appSnaps.some((p) => p.truncated)) out.liveConfirmed += 1; // [server_297] 너무 많아 다 못 읽음 = 모름 → 막는다
    for (const snap of appSnaps) {
      for (const d of snap.docs) {
        if (d.get("staffingReleasedAt") != null) continue; // 반납된 자리
        if (!srvOccupiesSeatToday(d)) continue; // 기간이 끝난 약속
        if (!futureShortTerm(d)) continue; // 지나간 단기 근무일
        candidates.push(d);
      }
    }
    if (candidates.length === 0) continue;

    // [§5] 실근무가 시작된 건은 teardown 이 보존한다 — 취소될 약속이
    //   아니다. 판정은 canonical helper 로 하고, 읽을 양이 많으면
    //   **모르는 쪽을 막는다**(fail closed) — 보존될 것이라고 추정하지
    //   않는다.
    const CHECK_CAP = 50;
    if (candidates.length > CHECK_CAP) {
      out.liveConfirmed += candidates.length;
      continue;
    }
    for (const d of candidates) {
      const verdict = await srvHasActualWorkStarted(d.id, d.data());
      if (!verdict.started) out.liveConfirmed++;
    }
  }
  return out;
}

/**
 * [R7-P4.4E.11C.1.2 §18·§19] 위 집계를 blocker 로 바꾼다.
 *
 *   preview 와 서버 precondition 이 **같은 문장**을 쓰게 하려고 뽑았다.
 *
 * @param {SrvStaleOwnerBusinesses} s 집계
 * @return {void} 막아야 하면 throw
 */
function srvAssertNoStaleOwnerBusiness(s: SrvStaleOwnerBusinesses): void {
  if (s.queryFailed) {
    throw new HttpsError(
      "failed-precondition",
      "사업장 소유 정보를 확인할 수 없어 탈퇴를 진행할 수 없습니다. " +
      "잠시 후 다시 시도해주세요."
    );
  }
  if (s.count > 0) {
    throw new HttpsError(
      "failed-precondition",
      `[BUSINESS_OWNER_SUCCESSION_REQUIRED] 대표자로 지정된 사업장 ${s.count}곳이 ` +
      "탈퇴 후에도 활성 상태로 남습니다. 그 사업장은 공고 등록·지원·확정·계약을 " +
      "더 이상 진행할 수 없게 됩니다. 사업장 비활성화 처리가 필요하므로 " +
      "고객센터로 문의해주세요.",
      {code: "BUSINESS_OWNER_SUCCESSION_REQUIRED"}, // [12-06 감사7 F7-04] 사유 코드 구조화(문구 접두어만 있던 것)
    );
  }
}

/**
 * [R7-P4.4E.11C.0C.0a §5] 계정 삭제가 허용되는 상태인가 — 공용 precondition.
 *
 *   Final 이 들고 있던 hard precondition 을 PreData(BEGIN)와 공유한다.
 *   정책을 두 곳에 복제하면 한쪽만 고쳐질 때 조용히 갈라진다.
 *
 *   [§5] 세 검사 모두 **user 문서에 의존하지 않는다** — 그래서 user 문서가
 *   이미 지워진 Final 재시도에서도 그대로 통과한다.
 *     · auth_time: 토큰 claim
 *     · role: 토큰 claim
 *     · subAdminBusinessIds: optional chaining (문서 없으면 빈 배열)
 *     · 미서명 계약: employment_contracts 쿼리
 *
 * @param {string} uid 계정 소유자
 * @param {Record<string, unknown>} token request.auth!.token
 * @return {Promise<void>} 허용되지 않으면 throw
 */
async function srvAssertAccountDeletionAllowed(
  uid: string, token: Record<string, unknown>
): Promise<void> {
  // [ALFIT-AUTH-KAKAO-ONBOARDING.1 §2.9 · B277-06] 카카오(비밀번호 없는) 계정은 auth_time 으로
  //   통과시키지 않는다 — custom token 재발급이 갱신하는 값이라 본인 재확인이 아니다.
  //   대신 이 UID·이 작업에 결합된 KG 재확인 증명(deletionReauthProofs/{uid}, 10분)을 요구한다.
  //   판정은 user 문서에 의존하지 않는다(링크·proof 는 uid 키 문서).
  const providerProven = await authKakaoSvc.assertDeletionProofIfProvider(uid);
  const authTime = token["auth_time"] as number | undefined;
  if (!providerProven && (authTime === undefined ||
      Math.floor(Date.now() / 1000) - authTime > 600)) {
    throw new HttpsError(
      "failed-precondition",
      "재인증 후 10분이 초과되었습니다. 다시 시도해주세요."
    );
  }

  const userDocForBlock = await db.collection("users").doc(uid).get();
  const subAdminBizIds =
    (userDocForBlock.data()?.subAdminBusinessIds ?? []) as string[];
  if (subAdminBizIds.length > 0) {
    throw new HttpsError(
      "failed-precondition",
      `서브관리자로 등록된 사업장(${subAdminBizIds.length}곳)에서 직책 해제 후 탈퇴해주세요.`,
        {code: "SUBADMIN_MEMBERSHIP"} // [12-06 감사7 F7-04]
    );
  }

  const role = (token["role"] as string) || "";
  if (role !== "BUSINESS_ADMIN" && role !== "SUPER_ADMIN") { // srv-common-ok: 자기 계정 종류로 탈퇴 차단 항목을 고른다 — 인가 아님
    // [AUD-2 K-1a/b] 현행 계약은 workerSignedAt 키가 없다(서명 대기 = status pending_*) — `workerSignedAt == null` 질의로는
    //   0건이었다. 그리고 제외 목록이 "VOID" 였는데 실제 값은 소문자 "voided" 라 서명 불가 계약이 탈퇴를 영구히 막았다.
    //   근로자의 계약 전체를 읽어 **끝나지 않았고(완료·무효·만료 아님) 근로자 서명이 없는** 것만 센다.
    // [판정296 §2-5 · 정책 P2] 서명 강제 관문 제거 — 미서명 계약은 탈퇴 취소 거래가 무효 + 사업주 알림으로 정리한다
    //   (callableDeleteAccountApplications → srvCancelContractVoidInTx · 연결 지원서가 이미 비활성인 계약은 하루 sweep).
    //   예전: '먼저 서명해주세요' — 근로자가 원치 않는 계약에 서명해야 탈퇴할 수 있었다. 금전·역할 blocker 는 아래 그대로.

    // [R7-P4.4E.11C.0C.0a.6.2 §10~§15 Option A] 확정된 임금은 끝까지
    //   지급 가능해야 한다.
    //
    //   계정이 사라지면 그 돈은 **영구히 이체 불가**가 된다(stale 판정과
    //   회복 경로가 함께 닫힌다 — `srvCountWorkerUnpaidPayableWages`).
    //   그러므로 freshness 안전장치를 깎는 대신 지급이 끝나기 전에는
    //   탈퇴를 완료하지 않는다. 사용자가 직접 해소할 수 없는 조건이지만
    //   근로기준법 36조(금품청산 14일)가 상한을 준다 — 그리고 대안은
    //   "받을 돈이 영구히 사라지는" 것이다.
    const unpaidPayable = await srvCountWorkerUnpaidPayableWages(uid);
    if (unpaidPayable > 0) {
      throw new HttpsError(
        "failed-precondition",
        `[PENDING_WAGES] 아직 받지 못한 급여 ${unpaidPayable}건이 있습니다. ` +
        "지급이 완료된 뒤 탈퇴할 수 있습니다. " +
        "관리자에게 급여 이체를 요청해주세요.",
      {code: "PENDING_WAGES"}, // [12-06 감사7 F7-04] 사유 코드 구조화(문구 접두어만 있던 것)
      );
    }
  }

  // [R7-P4.4E.11C.0C.0a.6 §1·§6·§13·§19] **승인된 돈에는 주인이 남아야 한다.**
  //
  //   `callableGetWithdrawBlockers` 는 **클라이언트 preview 전용**이다. 그래서
  //   여태 금전 blocker 는 서버 삭제 경계에 하나도 없었다 — 직접 호출이든
  //   구버전 client 든 그대로 통과했다. 돈 의무의 gate 는 preview 가 아니라
  //   여기여야 한다(§13).
  //
  //   이 precondition 은 PreData(BEGIN)와 Final 이 **공유**한다. 그래서
  //   파괴가 시작되기 전에 막히고, Final 단독 호출도 같은 답을 받는다.
  //
  //   [§15 R2] freeze 이후 새 APPROVED 가 생겨 판정이 낡을 수 있는가 —
  //   아니다. 승인은 `assertBizAdmin` 을 거치고 그것은 `accountStatus` 가
  //   active 가 아닌 호출자를 거부한다. 즉 탈퇴 중인 본인은 승인할 수 없고,
  //   다른 누군가가 승인할 수 있다면 그 사람이 곧 successor 다 — 어느 쪽도
  //   "주인 없는 APPROVED" 를 만들지 못한다.
  //
  //   [§10] 막기만 한다. 삭제를 통과시키려고 APPROVED 를 PROCESSED·CANCELED
  //   로 바꾸거나 금액을 0 으로 만들지 않는다.
  // srv-common-ok: 자기 계정 종류로 탈퇴 차단 항목을 고른다 — 인가 아님
  if (role === "BUSINESS_ADMIN" || role === "SUPER_ADMIN") {
    const money = await srvCountOrphanMoneyObligations(uid);
    if (money.orphanApproved > 0) {
      throw new HttpsError(
        "failed-precondition",
        "[INTERIM_SETTLEMENT_UNPROCESSED] 승인된 중간정산 " +
        `${money.orphanApproved}건이 아직 이체 처리되지 않았습니다. ` +
        "이체를 완료하거나 승인을 취소한 뒤 탈퇴해주세요.",
      {code: "INTERIM_SETTLEMENT_UNPROCESSED"}, // [12-06 감사7 F7-04] 사유 코드 구조화(문구 접두어만 있던 것)
      );
    }
    // [R7-P4.4E.11C.0C.0a.6.1 §2·§5A] `UNPAID_WAGES` 도 같은 성질이다.
    //
    //   `calculated` 는 확정할 사람이 필요하고 `confirmed` 는 이체할 사람이
    //   필요하다 — 둘 다 조회가 아니라 operation 이다. 그리고 그 돈은
    //   사업장 비활성화에서 **의도적으로 보존된다**:
    //   `srvActualWorkReasonOf` 가 wageStatus ∈ {calculated, confirmed,
    //   transferred} 를 실근무로 보고 그 지원서를 `preserved` 로 남긴다.
    //   그러므로 자동 teardown 이 이 의무를 끝내 주지 않는다.
    //
    //   돈 도메인이라서가 아니라, **끝낼 actor 가 사라지기 때문에** 막는다.
    //   successor 가 남아 있으면 통과한다(§5A·§7).
    if (money.orphanUnpaidWages > 0) {
      throw new HttpsError(
        "failed-precondition",
        "[UNPAID_WAGES] 미확정·미이체 급여 " +
        `${money.orphanUnpaidWages}건이 남아 있습니다. ` +
        "급여 확정과 이체를 완료한 뒤 탈퇴해주세요.",
      {code: "UNPAID_WAGES"}, // [12-06 감사7 F7-04] 사유 코드 구조화(문구 접두어만 있던 것)
      );
    }
    // [R7-P4.4E.11C.0C.0a.6.2 §6·§7] 출근은 했는데 아직 계산되지 않은 건.
    //   정산 개시 **이전** 단계라 `UNPAID_WAGES` 보다 먼저 주인을 잃는다.
    if (money.orphanWorkedUncalculated > 0) {
      throw new HttpsError(
        "failed-precondition",
        "[WORKED_WAGE_UNCALCULATED] 근무는 완료됐지만 급여가 계산되지 않은 " +
        `기록 ${money.orphanWorkedUncalculated}건이 남아 있습니다. ` +
        "급여를 계산·확정한 뒤 탈퇴해주세요.",
      {code: "WORKED_WAGE_UNCALCULATED"}, // [12-06 감사7 F7-04] 사유 코드 구조화(문구 접두어만 있던 것)
      );
    }

    // [R7-P4.4E.11C.0C.0a.6.2 §2~§5] 확정은 약속이다.
    //
    //   preview 는 확정 근무자·고정계약이 있으면 탈퇴를 막는다. 서버에는
    //   그 정책이 없어서, 직접 호출하면 통과하고 Final 의 비활성화가
    //   남의 확정 약속을 `CANCELED` 로, 서명 대기 계약을 `voided` 로
    //   바꿨다. teardown 이 모순 없이 종결한다는 것은 그 사건을
    //   **허용할지**에 대한 답이 아니다(§5).
    const promise = await srvCountWithdrawPromiseScope(uid);
    if (promise.liveConfirmed > 0) {
      throw new HttpsError(
        "failed-precondition",
        `[CONFIRMED_WORKERS] 확정된 근무 약속 ${promise.liveConfirmed}건이 ` +
        "남아 있습니다. 탈퇴하면 이 약속들이 취소됩니다 — " +
        "먼저 정리한 뒤 탈퇴해주세요.",
      {code: "CONFIRMED_WORKERS"}, // [12-06 감사7 F7-04] 사유 코드 구조화(문구 접두어만 있던 것)
      );
    }
    if (promise.pendingContracts > 0) {
      throw new HttpsError(
        "failed-precondition",
        `[ACTIVE_CONTRACTS] 서명 대기 계약 ${promise.pendingContracts}건이 ` +
        "남아 있습니다. 탈퇴하면 이 계약들이 무효 처리됩니다 — " +
        "먼저 정리한 뒤 탈퇴해주세요.",
      {code: "ACTIVE_CONTRACTS"}, // [12-06 감사7 F7-04] 사유 코드 구조화(문구 접두어만 있던 것)
      );
    }
  }

  // [R7-P4.4E.11C.1.2 §2·§18·§36] **사업장이 살아 있으면 유효한 owner 도
  //   살아 있어야 한다.**
  //
  //   role 블록 밖에 둔다. 사업장 정리는 `BUSINESS_ADMIN`/`SUPER_ADMIN`
  //   에서만 돌지만, 그 role 이 아닌 계정이 `ownerId` 로 남아 있으면 정리가
  //   아예 지나가므로 사업장이 활성으로 남는다 — 그 경우가 더 위험하다.
  //
  //   [§36] 이 검사는 freeze(`srvEnsureAccountDeletionTombstone`) 앞에
  //   있다. 그래서 막혔을 때 tombstone 도 `accountStatus: "deleting"` 도
  //   생기지 않고, 사용자는 정상 계정 상태에서 문제를 해소할 수 있다.
  //
  //   [§4·§24·§25] 남은 관리자를 자동으로 owner 로 올리지 않는다. 관리
  //   권한은 법적 고용주·서명 authority 가 아니고, 날인은
  //   `callableSaveSeal` 이 **본인 문서에만** 쓰는 개인 identity 다.
  srvAssertNoStaleOwnerBusiness(
    await srvCountStaleOwnerBusinesses(uid, role));
}

/** [§15·§16] 삭제 대상 중 아직 살아 있는 관계가 있는가. */
type SrvDeletionResidual = {
  applications: number;
  attendance: number;
  /**
   * [R7-P4.4E.11C.0C.0a.1] 아직 **실행 가능한** 일정변경 요청 수.
   *
   *   "Application 을 다 취소했다"와 "계정 삭제에 딸린 업무 요청까지 다
   *   정리했다"는 같은 사실이 아니다. 승인 writer 는 Application 의
   *   `status` 를 보지 않고 존재만 확인하므로, Application 이 CANCELED 여도
   *   PENDING 요청은 승인되어 `leaveDates`/`extraWorkDates` 를 바꾼다.
   */
  scheduleRequests: number;
  /**
   * 아직 실행 가능한 지급방식 변경 요청 수.
   *
   *   승인 writer 는 트랜잭션에서 요청 문서만 fresh-read 하고 Application
   *   상태도 `accountStatus` 도 보지 않는다. 그리고 APPROVED 결과는
   *   `srvResolveEffectivePaySchedule` 가 읽는 지급일의 source 다 — 돈이다.
   */
  paymentRequests: number;
  /** 쿼리 실패 — 0 으로 해석하면 안 된다. */
  queryFailed: boolean;
};

/**
 * [R7-P4.4E.11C.0C.0a §15~§21] identity 파괴 전 live domain residual 검사.
 *
 *   "Applications cleanup 이 성공했다고 클라이언트가 말했다"를 믿지 않는다.
 *   서버가 직접 **아직 살아 있는 삭제 대상 관계**를 센다.
 *
 *   쿼리 shape 는 `callableDeleteAccountApplications` 가 이미 실행하는 것과
 *   **같다**(equality 조합) — 그래서 신규 인덱스가 필요 없다는 것이 코드로
 *   증명된다. `in` 으로 바꾸지 않은 이유도 그것이다.
 *
 *   [§19] 쿼리 실패는 0 이 아니다. `queryFailed` 로 분리한다.
 *
 * @param {string} uid 계정 소유자
 * @return {Promise<SrvDeletionResidual>} 집계
 */
async function srvCountDeletionDomainResidual(
  uid: string
): Promise<SrvDeletionResidual> {
  const out: SrvDeletionResidual = {
    applications: 0, attendance: 0,
    scheduleRequests: 0, paymentRequests: 0, queryFailed: false,
  };
  try {
    const [pending, contractPending, confirmed, scheduled,
      schedReq, payReq, invited] = await Promise.all([
      db.collection("applications")
        .where("uid", "==", uid).where("status", "==", "PENDING").get(),
      db.collection("applications")
        .where("uid", "==", uid).where("status", "==", "CONTRACT_PENDING").get(),
      db.collection("applications")
        .where("uid", "==", uid).where("status", "==", "CONFIRMED").get(),
      db.collection("attendance")
        .where("userId", "==", uid).where("status", "==", "scheduled").get(),
      // [§13] cleanup predicate 와 **같은 shape**. 다른 field/key 를 쓰면
      //   "치웠다"와 "남았다"가 서로 다른 것을 세게 된다.
      db.collection("schedule_change_requests")
        .where("applicantUid", "==", uid).where("status", "==", "PENDING").get(),
      db.collection("payment_change_requests")
        .where("workerId", "==", uid).where("status", "==", "PENDING").get(),
      // [R7-P4.4E.11C.0C.0b.1 §7] INVITED 도 **살아 있는 관계**다.
      //   관리자가 응답을 기다리는 상태이므로, 이것이 남은 채로 계정을
      //   지우면 없는 사람을 계속 기다린다. cleanup 이 종료 상태로
      //   전이한 뒤에는 이 쿼리가 0 이 된다.
      db.collection("applications")
        .where("uid", "==", uid).where("status", "==", "INVITED").get(),
    ]);
    out.applications =
      pending.size + contractPending.size + confirmed.size + invited.size;
    out.attendance = scheduled.size;
    // [§6·§12] 과거 기록(APPROVED·REJECTED·CANCELED)은 세지 않는다.
    //   막아야 하는 것은 "지금도 실행 가능한" 요청뿐이다.
    out.scheduleRequests = schedReq.size;
    out.paymentRequests = payReq.size;
  } catch (e) {
    out.queryFailed = true;
    console.error(
      "[deletionResidual] query failed — " +
      `code=${(e as {code?: unknown})?.code ?? "unknown"}`);
  }
  return out;
}

/**
 * [§20·§21] identity 를 파괴해도 되는가 — residual 기준.
 *
 * @param {SrvDeletionResidual} r 집계
 * @return {boolean} 살아 있는 삭제 대상이 0 임이 확인됐는가
 */
function srvDeletionDomainCleared(r: SrvDeletionResidual): boolean {
  return !r.queryFailed && r.applications === 0 && r.attendance === 0 &&
    r.scheduleRequests === 0 && r.paymentRequests === 0;
}

/**
 * [R7-P4.4E.11C.0C.0a.3 §5·§33] identity 파괴 전에 **반드시 사라져야 하는**
 * 계정 귀속 개인 데이터 정리 집계.
 *
 *   여기 든 다섯은 모두 같은 성질이다 — 계정에만 귀속되고, 계정이 사라지면
 *   목적도 끝나고, 보존 근거가 없다. 그런데 Auth 를 지운 뒤에는 **본인이
 *   CF 를 호출할 수 없으므로** 재시도 주인이 사라진다. 그래서 하나라도
 *   실패하면 identity 를 파괴하지 않는다.
 *
 *   이 범주에 **넣지 않은** 것(의도적): 실제 근무·확정 근태·급여·이체·계약·
 *   정산·audit·익명화된 리뷰/신뢰이력. 그것들은 retention class 가 다르다.
 */
type SrvPersonalCleanup = {
  /** 위치 기록 삭제 수. */
  locations: number;
  /** 사업장 구성원 행 삭제 수(name·phone 포함). */
  members: number;
  /** 근무가능일/초대지역 문서 삭제 수(0 또는 1). */
  availability: number;
  /** 알림 삭제 수. */
  notifications: number;
  /** 신뢰설정 문서 삭제 수(0 또는 1). */
  trustSettings: number;
  /** 실패한 cleanup **종류** 수. 0 이 아니면 파괴 금지. */
  failed: number;
  /** 열거/쿼리 자체가 실패했는가 — "0건"과 구별한다(§37). */
  queryFailed: boolean;
};

/**
 * [§5·§33·§35·§36·§37] 계정 귀속 개인 Firestore 데이터를 비운다.
 *
 *   다섯 cleanup 을 **각자의 try** 로 감싼다. 한 종류가 실패해도 나머지는
 *   계속 지운다 — 성공한 것을 되돌리지 않고(§35), 이미 없는 문서는 성공
 *   동치다(§36). 실패는 종류 단위로 센다.
 *
 *   범용 컬렉션 삭제기가 아니다(§57). 지우는 대상 다섯이 코드에 고정되어
 *   있고, 각 술어는 그 컬렉션의 소유 key 그대로다.
 *
 * @param {string} uid 계정 소유자
 * @return {Promise<SrvPersonalCleanup>} 집계
 */
async function srvCleanupDeletionOwnedPersonal(
  uid: string
): Promise<SrvPersonalCleanup> {
  const out: SrvPersonalCleanup = {
    locations: 0, members: 0, availability: 0,
    notifications: 0, trustSettings: 0, failed: 0, queryFailed: false,
  };
  if (!uid || uid.includes("/")) {
    out.failed = 1;
    return out;
  }

  // [AUD-7 M-2 · server_298] 서버 전용 비밀번호 이력도 탈퇴 정리 대상(개인 정보 · 없으면 no-op).
  try {
    await db.collection("password_history").doc(uid).delete();
  } catch (e) {
    out.failed++;
    console.error("[personalCleanup] password_history failed — " +
      `code=${(e as {code?: unknown})?.code ?? "unknown"}`);
  }

  // 1. worker_locations — GPS 위치 기록. 보존 근거 없음(개인정보보호법 §21).
  try {
    let more = true;
    while (more) {
      const snap = await db.collection("worker_locations")
        .where("userId", "==", uid).limit(100).get();
      if (snap.empty) break;
      more = snap.docs.length === 100;
      const batch = db.batch();
      for (const doc of snap.docs) batch.delete(doc.ref);
      await batch.commit();
      out.locations += snap.docs.length;
    }
  } catch (e) {
    out.failed++;
    out.queryFailed = true;
    console.error(
      "[personalCleanup] worker_locations failed — " +
      `code=${(e as {code?: unknown})?.code ?? "unknown"}`);
  }

  // 2. businesses/*/members/{uid} — **name·phone 이 들어 있다.**
  //    예전 주석은 "인증 불가라 보안 위험 없음 → 데이터 위생"이라고 적었다.
  //    권한 측면에서는 맞다. 그러나 그 판단은 이 행이 들고 있는 이름과
  //    전화번호를 보지 않았다. 개인정보가 남는 것은 위생 문제가 아니다.
  try {
    const snap = await db.collectionGroup("members")
      .where("uid", "==", uid).get();
    const CHUNK = 499;
    for (let i = 0; i < snap.docs.length; i += CHUNK) {
      const batch = db.batch();
      for (const doc of snap.docs.slice(i, i + CHUNK)) batch.delete(doc.ref);
      await batch.commit();
    }
    out.members = snap.docs.length;
  } catch (e) {
    out.failed++;
    out.queryFailed = true;
    console.error(
      "[personalCleanup] members failed — " +
      `code=${(e as {code?: unknown})?.code ?? "unknown"}`);
  }

  // 3. worker_availability/{uid} — 거주 시/군 + 근무가능일 + 초대 지역.
  //    [§4 발견] 이 문서는 탈퇴 경로 **어디에서도** 지워지지 않았다.
  //    PreData·Applications·Final 전부 참조 0건이었다.
  try {
    await db.collection("worker_availability").doc(uid).delete();
    out.availability = 1;
  } catch (e) {
    out.failed++;
    console.error(
      "[personalCleanup] worker_availability failed — " +
      `code=${(e as {code?: unknown})?.code ?? "unknown"}`);
  }

  // 4. users/{uid}/notifications — 개인 수신 메시지.
  //    상위 문서를 지워도 서브컬렉션은 남는다. 그래서 여기서 비운다.
  try {
    const notifRef = db.collection("users").doc(uid)
      .collection("notifications");
    let more = true;
    while (more) {
      const snap = await notifRef.limit(200).get();
      if (snap.empty) break;
      more = snap.docs.length === 200;
      const batch = db.batch();
      for (const doc of snap.docs) batch.delete(doc.ref);
      await batch.commit();
      out.notifications += snap.docs.length;
    }
  } catch (e) {
    out.failed++;
    out.queryFailed = true;
    console.error(
      "[personalCleanup] notifications failed — " +
      `code=${(e as {code?: unknown})?.code ?? "unknown"}`);
  }

  // 5. trust_settings/{uid} — uid 가 문서 ID 인 계정 귀속 설정.
  try {
    await db.collection("trust_settings").doc(uid).delete();
    out.trustSettings = 1;
  } catch (e) {
    out.failed++;
    console.error(
      "[personalCleanup] trust_settings failed — " +
      `code=${(e as {code?: unknown})?.code ?? "unknown"}`);
  }

  return out;
}

/**
 * [R7-P4.4E.11C.0C.0a.4 §9] 계정 삭제가 책임지는 **쿼리 기반** 대상 한 벌.
 *
 *   `patch === null` 이면 문서 삭제(MUST_DELETE), 객체면 익명화 후 보존
 *   (DEIDENTIFY_AND_RETAIN)이다. 두 경우 모두 **같은 불변식**으로 수렴한다 —
 *   `where(field, "==", uid)` 결과가 0 이 된다. 삭제는 문서가 사라져서,
 *   익명화는 그 field 가 사라지거나 바뀌어서다.
 *
 *   그래서 Final 은 "삭제했는가"와 "익명화했는가"를 따로 묻지 않고
 *   **하나의 잔존 술어**로 둘 다 확인할 수 있다.
 */
type SrvDeletionOwnedQueryTarget = {
  /** 대상 컬렉션. */
  col: string;
  /** uid 를 담고 있는 field — 소유 key. */
  field: string;
  /** null = 문서 삭제 / 객체 = 익명화 patch. */
  patch: Record<string, unknown> | null;
};

/**
 * [§1·§3·§9·§55·§57] 목록을 **한 곳에서만** 정의한다.
 *
 *   PreData(early cleanup)와 Final(canonical cleanup + residual)이 같은
 *   배열을 돌린다. 순서는 PreData 의 기존 `failedOps` op 번호와 같다 —
 *   운영 로그 해석이 어긋나지 않게 한다.
 *
 *   [§57] 익명화 대상을 삭제로 승격하지 않는다. 그 세 컬렉션은
 *   historical record 이고, 이 Phase 가 바꾸는 것은 "누가 그것을
 *   보증하는가"뿐이다.
 *
 * @return {SrvDeletionOwnedQueryTarget[]} 대상 목록
 */
function srvDeletionOwnedQueryTargets(): SrvDeletionOwnedQueryTarget[] {
  const fvDel = admin.firestore.FieldValue.delete;
  return [
    // op0 — review_requests 작성 대상 익명화 (SEC-88).
    //   [BUG-E007] workerId: fvDel() 없으면 같은 문서가 계속 조회돼 무한루프.
    {col: "review_requests", field: "workerId",
      patch: {workerName: "탈퇴한 회원", workerId: fvDel()}},
    // op1 — monthly_reviews 대상자 익명화 (SEC-92).
    {col: "monthly_reviews", field: "targetUserId",
      patch: {targetUserName: "탈퇴한 회원", targetUserId: fvDel(),
        comment: fvDel()}},
    // op2 — monthly_reviews 작성자 익명화 (SEC-92).
    {col: "monthly_reviews", field: "reviewerId",
      patch: {reviewerName: "탈퇴한 회원", reviewerId: fvDel()}},
    // op3·op4 — 신분증 열람 요청/승인 **삭제** (SEC-93).
    //   계정이 사라지면 열람할 신분증도 없다 — grant 의 목적이 끝난다.
    //   [§12] 열람 **감사**(taxIdentityAuditLogs 등)와 혼동하지 않는다.
    {col: "idCardAccessRequests", field: "targetUserId", patch: null},
    {col: "idCardAccessRequests", field: "requesterId", patch: null},
    // op5 — 신뢰점수 이력 익명화 (WARN-AUTH-01).
    {col: "trust_score_history", field: "userId",
      patch: {userId: "탈퇴한 회원"}},
    // op6 — 나에게 온 초대 **삭제** (WARN-AUTH-02).
    //   targetName·targetPhone 을 들고 있다. 수락할 주체가 사라지므로 보존
    //   목적이 없다.
    {col: "member_invitations", field: "targetUid", patch: null},
    // op7 — 내가 보낸 초대는 **보존 + 발신자 익명화**.
    //   [§21] 받는 사람에게는 아직 의미가 있는 기록이다. blanket delete 금지.
    {col: "member_invitations", field: "invitedBy",
      patch: {invitedByName: "탈퇴한 회원", invitedBy: fvDel()}},
  ];
}

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  srvEnsureAccountDeletionTombstone,
  srvAssertNoStaleOwnerBusiness,
  srvAssertAccountDeletionAllowed,
  srvCountDeletionDomainResidual,
  srvDeletionDomainCleared,
  srvCleanupDeletionOwnedPersonal,
  srvDeletionOwnedQueryTargets,
};
