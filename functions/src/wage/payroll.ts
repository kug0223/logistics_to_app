// wage/payroll.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {HttpsError, type CallableRequest} from "firebase-functions/v2/https";
import * as admin from "firebase-admin";
import {
  srvAssertWageAuthority,
  authorizeBusinessInTx,
  requireAuth,
  authorizeBusiness,
} from "../common/guard";
import {onCall} from "../common/callable";
import {
  DOC_TYPE_BANKBOOK,
  MATCH_ASSURANCE_CLIENT_EVIDENCE,
  MATCH_SOURCE_CLIENT_OCR,
  srvComputeDocumentState,
  srvEvaluateMatchStatus,
  srvIsOwnedBankbookStoragePath,
  srvMarkCorrectionsResubmitted,
  srvResolveOwnedBankbookStoragePath,
} from "../common/documents";
import type {SrvDocSelfCheck} from "../common/documents";
import {serializeFirestoreData} from "../common/errors";
import {db} from "../common/firebase";
import {
  PR_BANK_MISMATCH,
  PR_MISSING_BANKBOOK,
  PR_MISSING_BANK_ACCOUNT,
  PR_READY_AUTO,
  PR_READY_MANUAL,
  srvIsNonPayableZero,
} from "../common/payroll";
import {
  XFER_SNAPSHOT_PROVENANCE_UNKNOWN,
  XFER_STALE_PAYMENT_SNAPSHOT,
} from "./shared";
import {parseKstMonthKey} from "../common/kst";

// [DOC-S1A] srvHasBusinessWorkerRelationship 제거.
//
//   "이 사업장에 이 사람의 지원서나 근태가 하나라도 있는가"만 묻던 술어다.
//   세무 door 4곳이 유일한 소비자였는데, 그 자리를 목적 술어가 대신한다:
//     신분증 원본 → srvHasActiveIdentityDocumentPurpose (고지된 창)
//     세무 identity → srvHasCurrentTaxIdentityPurpose   (실근무 또는 남은 약속)
//   기한 없는 관계를 접근 근거로 쓰던 경로가 이것뿐이었으므로 함께 지운다.

// ═══════════════════════════════════════════════════════════
// [PII-DOC-R1.6.1] 누가 이 문제를 풀 수 있는가
//
//   지급이 막힌 이유가 다르면 풀 사람도 다르다. 모두를 "확인 필요"로
//   묶으면 관리자는 자기가 못 푸는 일에 버튼을 받고, 근로자는 자기가
//   풀어야 하는 일을 모른 채 기다린다.
// ═══════════════════════════════════════════════════════════

/** 근로자가 서류를 고쳐야 풀린다. */
const PAY_ACTOR_WORKER = "WORKER";
/** 근로자 보완 또는 권한자 수동 확인 둘 다 가능하다. */
const PAY_ACTOR_WORKER_OR_REVIEW = "WORKER_OR_REVIEW";
/** 지급정보는 멀쩡하다 — 관리자가 스냅샷만 갱신하면 된다. */
const PAY_ACTOR_MANAGER_REFRESH = "MANAGER_REFRESH";
/** 풀 것이 없다. */
const PAY_ACTOR_NONE = "NONE";

/**
 * 지급 준비 사유 → 행동 주체.
 *
 * @param {string} state srvResolvePayrollReadiness 의 state
 * @return {string} PAY_ACTOR_*
 */
function srvPayrollActorFor(state: string): string {
  if (state === PR_READY_AUTO || state === PR_READY_MANUAL) {
    return PAY_ACTOR_NONE;
  }
  if (state === PR_MISSING_BANK_ACCOUNT ||
      state === PR_MISSING_BANKBOOK ||
      state === PR_BANK_MISMATCH) {
    return PAY_ACTOR_WORKER;
  }
  // 나머지(판정 불가·낡음)는 자동이 판단하지 못한 경우다. 그것이 곧
  //   근로자 잘못은 아니므로, 근로자가 다시 올려도 되고 권한자가 원본을
  //   봐도 된다.
  return PAY_ACTOR_WORKER_OR_REVIEW;
}

/**
 * 이체 차단 사유 → 행동 주체.
 *
 *   스냅샷이 낡았거나 근거가 없는 것은 지급정보의 문제가 아니라
 *   **기록의 문제**다. 근로자에게 시킬 일이 없다 — 관리자가 갱신하면 된다.
 *   단 갱신이 되려면 현재 판정이 READY여야 하므로, 화면은 이 값과
 *   srvPayrollActorFor 를 함께 본다.
 *
 * @param {string} blockCode XFER_* 토큰
 * @return {string} PAY_ACTOR_*
 */
function srvPayrollActorForBlock(blockCode: string): string {
  if (blockCode === XFER_STALE_PAYMENT_SNAPSHOT ||
      blockCode === XFER_SNAPSHOT_PROVENANCE_UNKNOWN) {
    return PAY_ACTOR_MANAGER_REFRESH;
  }
  return PAY_ACTOR_WORKER_OR_REVIEW;
}

/**
 * [R7-P4.4E.11B.1 §5·§7·§19·§20·§21] 이 사용자의 **유효한 통장사본 경로**를 모은다.
 *
 *   `bankbookImagePath` 와 `bankbookImageUrl` 을 각각 독립적으로 본다 —
 *   `path ?? url` 로 우선순위를 두면 invalid path 가 valid legacy URL 검사를
 *   막는다. 둘이 다른 object 를 가리키면 둘 다 대상이고(legacy migration
 *   중간 상태), 같은 object 를 가리키면 `Set` 이 한 번으로 줄인다.
 *
 *   통장사본이 아닌 포인터는 **건너뛴다**(skip). 그건 실패가 아니다 —
 *   신분증·사업자등록증·프로필·타인 경로를 지우지 않는 것이 정답이고,
 *   그것 때문에 계좌 mutation 을 영구히 막지도 않는다(§9).
 *
 * @param {string} uid 소유자
 * @param {FirebaseFirestore.DocumentData | undefined} data users 문서
 * @return {object} paths(지워도 되는 경로) / skipped(통장사본 아닌 포인터 수)
 */
function srvCollectOwnedBankbookPaths(
  uid: string, data: FirebaseFirestore.DocumentData | undefined
): {paths: Set<string>; skipped: number} {
  const paths = new Set<string>();
  let skipped = 0;
  for (const raw of [data?.["bankbookImagePath"], data?.["bankbookImageUrl"]]) {
    if (typeof raw !== "string" || raw.length === 0) continue;
    const ok = srvResolveOwnedBankbookStoragePath(uid, raw);
    if (ok === null) {
      skipped++;
      continue;
    }
    paths.add(ok);
  }
  return {paths, skipped};
}

/**
 * [R7-P4.4E.11B.1A §10·§11·§12·§21·§22] canonical bank state 변경과
 * cleanup owner 등록을 **같은 atomic 경계**에서 수행한다.
 *
 *   트랜잭션 안에서 현재 포인터를 읽어 검증된 통장사본 경로만 뽑고,
 *   호출자가 준 canonical 패치와 함께 `arrayUnion` 으로 등록한다. 그래서
 *   다음 상태는 **관측될 수 없다**:
 *
 *     current pointer 제거 완료 + cleanup 등록 실패
 *     cleanup 등록 완료 + current pointer 그대로
 *
 *   [§12] 통장사본이 아닌 포인터(신분증·사업자등록증·프로필·타인)는
 *   목록에 넣지 않는다 — 그건 실패도 cleanup 대상도 아니다.
 *   그래도 canonical reset 은 그대로 진행한다.
 *
 *   [§21] 이미 대기 중인 경로는 `arrayUnion` 이 보존한다 — 새 경로로
 *   덮어쓰지 않는다. [§22] 같은 object 가 path·URL·기존 목록에 겹쳐도
 *   집합 의미로 한 항목이다.
 *
 * @param {string} uid 소유자
 * @param {string} label 로그 라벨
 * @param {Record<string, unknown>} patch canonical bank 패치
 * @return {Promise<number>} 통장사본이 아니라 건너뛴 포인터 수
 */
async function srvResetBankStateWithCleanupOwner(
  uid: string, label: string, patch: Record<string, unknown>
): Promise<number> {
  const ref = db.collection("users").doc(uid);
  return db.runTransaction(async (tx) => {
    const cur = (await tx.get(ref)).data() ?? {};
    const found = srvCollectOwnedBankbookPaths(uid, cur);
    const write: Record<string, unknown> = {...patch};
    if (found.paths.size > 0) {
      write[BANKBOOK_CLEANUP_FIELD] =
        admin.firestore.FieldValue.arrayUnion(...found.paths);
    }
    tx.update(ref, write);
    if (found.skipped > 0) {
      console.warn(
        `[${label}] 통장사본이 아닌 포인터 ${found.skipped}건 건너뜀 (삭제 안 함)`);
    }
    return found.skipped;
  });
}

/**
 * [R7-P4.4E.11B.1A §5·§6] 통장사본 cleanup 추적 필드.
 *
 *   canonical bankbook state 에서 **이미 분리됐지만** physical delete 가
 *   아직 확정되지 않은, 검증된 통장사본 Storage 경로들.
 *
 *   이 필드는 readiness 가 아니다. 문서 존재 표시도, UI state 도,
 *   review/match state 도 아니다. **오직 cleanup ownership** 이다.
 */
const BANKBOOK_CLEANUP_FIELD = "bankbookCleanupPendingPaths";

/** 한 mutation 에서 비울 최대 개수 — 긴 목록이 한 호출을 붙잡지 않는다. */
const BANKBOOK_CLEANUP_DRAIN_CAP = 20;

/** [§13] drain 결과 집계. 로그·ACK 판정에 쓴다. */
type SrvBankbookDrainResult = {
  pendingBefore: number;
  deleted: number;
  /** 실제 Storage 오류 또는 목록 제거 실패 — 항목을 남긴다. */
  failed: number;
  /** 통장사본이 아닌 항목 — 지우지 않고 남긴다(defense-in-depth). */
  skippedInvalid: number;
  /** 현재 current 와 같은 경로 — 절대 지우지 않는다(§14). */
  skippedCurrent: number;
  pendingAfter: number;
};

/**
 * [R7-P4.4E.11B.1A §13·§14·§15·§23] 추적된 통장사본 cleanup 을 비운다.
 *
 *   왜 이 구조인가: 이전 구현은 "Storage 먼저 지우고 Firestore 를 바꾼다"
 *   였다. 그건 영구 고아를 막았지만 반대 실패를 만들었다 —
 *
 *     Storage 삭제 성공 → Firestore update 실패
 *       → `bankbookImagePath` 는 그대로 → readiness 는 true
 *       → 실제 object 는 없음 = **canonical dangling pointer**
 *
 *   "사용자가 다시 호출하면 수렴한다"는 durable recovery 가 아니다.
 *   사용자가 재시도하지 않아도 시스템에 **정확한 경로 + 대기 여부 +
 *   재시도 주인**이 남아 있어야 한다. 그래서 canonical mutation 과 같은
 *   atomic 경계에서 경로를 이 목록에 등록하고, 물리 삭제는 그 뒤에 한다.
 *
 *   [§23] 범위는 **이 사용자의 추적된 경로뿐**이다. `users/{uid}/` 전체를
 *   훑지 않고, 포인터 없는 `bankbook_*` 을 스스로 찾아내지도 않는다.
 *
 *   [§14] 현재 `bankbookImagePath` 와 같은 경로는 지우지 않는다 — 대기
 *   등록 후 새 통장사본이 올라오는 경합에서 살아 있는 bytes 를 파괴하면
 *   안 된다. 그래서 drain 직전에 **fresh** 사용자 상태를 읽는다.
 *
 *   [§15] 삭제는 성공했는데 목록 제거가 실패하면 항목이 남는다. 그 상태는
 *   안전하다 — 다음 drain 에서 not-found(성공 동치)로 지나가고 제거만
 *   다시 시도해 수렴한다.
 *
 * @param {string} uid 소유자
 * @param {string} label 로그 라벨
 * @return {Promise<SrvBankbookDrainResult>} 집계
 */
async function srvDrainBankbookCleanup(
  uid: string, label: string
): Promise<SrvBankbookDrainResult> {
  const ref = db.collection("users").doc(uid);
  const out: SrvBankbookDrainResult = {
    pendingBefore: 0, deleted: 0, failed: 0,
    skippedInvalid: 0, skippedCurrent: 0, pendingAfter: 0,
  };
  let raw: unknown;
  let protectPath: string | null = null;
  try {
    const snap = await ref.get();
    raw = snap.data()?.[BANKBOOK_CLEANUP_FIELD];
    protectPath =
      (snap.data()?.["bankbookImagePath"] as string | undefined) ?? null;
  } catch (e) {
    console.warn(`[${label}] cleanup 목록 읽기 실패 uid=${uid} — ${e}`);
    out.failed++;
    return out;
  }
  if (!Array.isArray(raw) || raw.length === 0) return out;
  const all = raw.filter((p): p is string => typeof p === "string");
  out.pendingBefore = all.length;
  out.pendingAfter = all.length;

  for (const p of all.slice(0, BANKBOOK_CLEANUP_DRAIN_CAP)) {
    // [§9·§35] defense-in-depth — 목록에는 검증된 경로만 들어가지만,
    //   읽는 쪽에서도 본다. 통장사본이 아니면 지우지 않고 남긴다.
    if (!srvIsOwnedBankbookStoragePath(uid, p)) {
      out.skippedInvalid++;
      continue;
    }
    // [§14] 현재 것은 절대 지우지 않는다.
    if (protectPath !== null && p === protectPath) {
      out.skippedCurrent++;
      continue;
    }
    try {
      // [§12] 이미 없는 object 는 성공과 같다.
      await admin.storage().bucket().file(p).delete({ignoreNotFound: true});
    } catch (e) {
      out.failed++;
      console.warn(`[${label}] 통장사본 물리 삭제 실패 uid=${uid} — ${e}`);
      continue; // 항목을 남긴다 — 다음 drain 이 다시 시도한다
    }
    try {
      await ref.update({
        [BANKBOOK_CLEANUP_FIELD]: admin.firestore.FieldValue.arrayRemove(p),
      });
      out.deleted++;
      out.pendingAfter--;
    } catch (e) {
      // [§15] bytes 는 사라졌고 항목만 남았다 — 안전한 상태다.
      out.failed++;
      console.warn(`[${label}] cleanup 목록 제거 실패 uid=${uid} — ${e}`);
    }
  }
  return out;
}

/**
 * [.6-P1] 이체 대상인가 — Home·이체목록·배지·카운트가 같이 쓰는 하나의 식.
 *
 * @param {string|undefined} wageStatus attendance.wageStatus
 * @param {string|undefined} status attendance.status
 * @param {number|undefined} finalWage attendance.finalWage
 * @return {boolean} 확정됐고 지급할 금액이 있으면 true
 */
function srvPayableForTransfer(
  wageStatus: string | undefined,
  status: string | undefined,
  finalWage: number | undefined
): boolean {
  return wageStatus === "confirmed" && !srvIsNonPayableZero(status, finalWage);
}

// ── [판정297 §2 기존 오염 retry] callableRetryVoidFailedApplications ─────────────────────────────
//   레거시 voidFailedAppIds 재처리 전용. 앱은 **contractId 만** 보낸다 — 대상은 서버가 계약에서 파생한다.
//   예전 앱 경로: 계약 문서의 voidFailedAppIds(클라 쓰기 가능 필드)를 그대로 callableCancelConfirmedApplication 에 넘겼다 →
//   권한 없는 서브관리자가 넣은 다른 근로자 지원서를 소유자 권한으로 취소시키는 혼동된 대리인(F296-56 CH3).
//   대상 = voidFailedAppIds ∩ 계약 연결(applicationIds · applicationId · slots[].applicationId) 이고, 지원서마다 **한 거래**에서
//     계약 fresh(status voided · 아직 그 id 를 실패 목록에 가짐 · 연결) · 지원서 fresh(uid == 계약 workerId · businessId == 계약 사업장) ·
//     호출자 계약 권한(canManageContract) fresh · 실근무 없음(근태 ref 같은 거래)을 다시 본다.
//   확정 계열이면 무효화와 같은 필드로 CANCELED + 좌석 반납(C1 helper) + 열람권 회수, 그리고 그 id 를 실패 목록에서 뺀다.
//   이미 비활성인 지원서는 취소 없이 목록에서만 뺀다. 연결 아님·근로자/사업장 불일치·실근무는 **건드리지 않고** 남긴다(확인 필요).
//   일반 취소(callableCancelConfirmedApplication)는 계약에 묶지 않는다 — 이 경로만 계약에서 대상을 만든다.
// Input : {contractId}
// Output: {success:true, canceled: string[], cleared: string[], kept: Array<{applicationId, reason}>}
//   reason ∈ NOT_LINKED | WORKER_MISMATCH | BUSINESS_MISMATCH | NOT_FOUND | ACTUAL_WORK | CHANGED | FAILED
/**
 * [server_297 §12-4] 급여 권한(거래 안) — owner/adminIds/SA 또는 배정 SubAdmin + members.canManageWage.
 *   callableRefreshWagePaymentSnapshot 진입 판정(BUSINESS_ADMIN/SA 면 통과 · 그 밖은 canManageWage)과 같은 축을
 *   **이 사업장과의 관계**로 다시 본다(역할 이름만으로 통과시키지 않는다).
 */
async function srvHasWageAuthorityInTx(
  tx: FirebaseFirestore.Transaction, callerUid: string, businessId: string,
): Promise<boolean> {
  // 거래 안 장치와 같은 판정표(같은 세 문서를 같은 거래에서 읽는다 · J03 — 계정 상태·사업장 없음·현재 멤버 행).
  //   인가 거절(permission-denied · not-found)은 throw 대신 false, 운영 오류는 그대로 던진다.
  try {
    await authorizeBusinessInTx(tx, callerUid, businessId, {perm: "canManageWage"});
    return true;
  } catch (e) {
    if (e instanceof HttpsError && (e.code === "permission-denied" || e.code === "not-found")) return false;
    throw e;
  }
}

export const callableMarkBankbookVerified = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    // [DOCUMENT-VERIFICATION-INTEGRITY-R0] 신분증 경로와 같은 입력을 받는다.
    //   storagePath 직통이 canonical이고 imageUrl은 legacy 호환이다 —
    //   permanent download URL을 새로 만들지 않기 위해서다.
    const {imageUrl, storagePath: bbDirectPath, selfCheck} = request.data as {
      imageUrl?: string; storagePath?: string; selfCheck?: SrvDocSelfCheck;
    };

    // [R7-P4.4E.11B §9] 두 분기 **모두** 같은 exact validator 를 거친다.
    //   예전에는 `srvIsOwnedStoragePath`(소유자 접두만)였고, 그래서
    //   자기 신분증·사업자등록증 경로를 통장사본으로 등록할 수 있었다.
    //   같은 사용자 소유라는 것은 "이게 통장사본이다"의 근거가 아니다.
    const rawBbInput =
      (bbDirectPath && typeof bbDirectPath === "string" &&
        bbDirectPath.length > 0 && bbDirectPath.length <= 500) ? bbDirectPath :
        (imageUrl && typeof imageUrl === "string" && imageUrl.length <= 2048) ?
          imageUrl : null;
    if (rawBbInput === null) {
      throw new HttpsError(
        "invalid-argument", "storagePath 또는 imageUrl이 필요합니다.");
    }
    const resolvedBb =
      srvResolveOwnedBankbookStoragePath(callerUid, rawBbInput);
    if (resolvedBb === null) {
      throw new HttpsError(
        "permission-denied", "본인 통장사본 이미지만 등록 가능합니다.");
    }
    const storagePath: string = resolvedBb;
    // Storage 파일 실제 존재 검증 — 존재하지 않는 URL로 isBankbookVerified 설정 차단
    const [fileExists] =
      await admin.storage().bucket().file(storagePath).exists();
    if (!fileExists) {
      throw new HttpsError("not-found", "Storage에 해당 통장사본 파일이 존재하지 않습니다.");
    }

    // [BLOCKER-DOCUMENT-REUPLOAD-VERIFICATION-STALENESS] 신분증과 같은 규칙.
    const bbDoc = srvComputeDocumentState(selfCheck);
    // [PII-DOC-R1.4] 통장은 축이 둘이다 — 통장사본 버전과 **등록 계좌 버전**.
    //   계좌만 바뀌어도 이 통장사본과의 대조는 유효하지 않게 되므로
    //   두 값을 함께 묶는다. 같은 트랜잭션에서 읽고 쓴다.
    const bbMatchStatus =
      srvEvaluateMatchStatus(bbDoc.evidence, {requireName: false});
    const bbUserRef = db.collection("users").doc(callerUid);
    /** [§16] 클라이언트가 지워도 되는 이전 통장사본 경로. 없으면 null. */
    let safePrevPath: string | null = null;
    const bbVersions = await db.runTransaction(async (tx) => {
      const cur = (await tx.get(bbUserRef)).data() ?? {};
      const nextBb =
        ((cur["bankbookDocumentVersion"] as number | undefined) ?? 0) + 1;
      const curAcc = (cur["bankAccountVersion"] as number | undefined) ?? 0;
      // [R7-P4.4E.11B §16] 교체 시 지워도 되는 **이전 통장사본 경로**를
      //   서버가 정한다. 예전에는 클라이언트가 자기 로컬 모델의
      //   `bankbookImagePath` 를 그대로 믿고 지웠다. 그 값이 (패치 전에
      //   심어진) 신분증 경로라면 신분증 object 가 삭제됐다.
      //
      //   서버가 트랜잭션에서 읽은 값을 같은 통장사본 술어로 검증해 주고,
      //   클라이언트는 **그 값만** 지운다(§17 — 경로 문법을 양쪽에 복제하지
      //   않는다). 새 경로와 같으면 null 이다 — 현재 것을 지우지 않는다.
      const prevRaw = (cur["bankbookImagePath"] as string | undefined) ??
        (cur["bankbookImageUrl"] as string | undefined);
      const prevSafe = srvResolveOwnedBankbookStoragePath(callerUid, prevRaw);
      safePrevPath = (prevSafe !== null && prevSafe !== storagePath) ?
        prevSafe : null;
      // [R7-P4.4E.11B.1A §1·§26·§27] 교체도 같은 invariant 를 지켜야 한다.
      //   예전에는 서버가 안전한 옛 경로를 **알려주기만** 했고 실제 삭제는
      //   클라이언트가 했다. 그 호출이 실패하거나 앱이 죽으면
      //   "pointer 없음 + object 있음 + cleanup owner 없음" 이 된다 —
      //   §1 이 금지한 상태다. 그래서 포인터 교체와 같은 트랜잭션에서
      //   cleanup owner 를 등록한다. 클라이언트가 먼저 지워도 안전하다:
      //   drain 이 not-found 를 성공 동치로 보고 목록에서 뺀다.
      tx.update(bbUserRef, {
        // [R8-P5] 영구 download URL을 남기지 않는다 — 신분증([BUG-ID-01])과 같은 규칙.
        //
        //   canonical 접근 경로는 callableGetBankbookSignedUrl(1시간 Signed URL) 하나다.
        //   화면도 이 필드를 읽지 않고(worker_detail_dialog: 직접 노출 금지),
        //   callableGetUsersBatch는 응답에서 이 필드를 지워서 보낸다.
        //   남는 쓸모는 "제출했는가"의 legacy 폴백(path ?? url)뿐인데
        //   bankbookImagePath를 바로 아래에서 항상 쓰므로 그것도 필요 없다.
        //
        //   지우는 이유가 하나 더 있다: 재업로드하면 클라이언트가 **옛 파일을 삭제**한다.
        //   옛 URL을 그대로 두면 없는 파일을 가리키는 토큰이 남는다.
        bankbookImageUrl: admin.firestore.FieldValue.delete(),
        // [V3] Storage 경로 저장 — callableGetBankbookSignedUrl Signed URL 발급 기반
        bankbookImagePath: storagePath,
        // [Phase 6] bankVerificationStatus / isBankbookVerified 제거 — V3에서 불필요
        bankbookUploadedAt: admin.firestore.FieldValue.serverTimestamp(),
        bankbookDocumentState: bbDoc.state,
        bankbookSelfCheck: bbDoc.evidence,
        // [R1.2] 통장사본 버전 — 재업로드가 곧 재확인 사유다.
        bankbookDocumentVersion: nextBb,
        // [R1.4] 자동 정합성 — 이 통장사본 + 이 계좌에 대한 판정이다.
        bankbookMatchStatus: bbMatchStatus,
        bankbookMatchEvidenceSource: MATCH_SOURCE_CLIENT_OCR,
        bankbookMatchAssurance: MATCH_ASSURANCE_CLIENT_EVIDENCE,
        bankbookMatchDocumentVersion: nextBb,
        bankbookMatchAccountVersion: curAcc,
        bankbookMatchEvaluatedAt: admin.firestore.FieldValue.serverTimestamp(),
        bankbookReviewedBy: admin.firestore.FieldValue.delete(),
        bankbookReviewedAt: admin.firestore.FieldValue.delete(),
        bankbookReviewNote: admin.firestore.FieldValue.delete(),
        ...(safePrevPath !== null ? {
          [BANKBOOK_CLEANUP_FIELD]:
            admin.firestore.FieldValue.arrayUnion(safePrevPath),
        } : {}),
      });
      return {bb: nextBb, acc: curAcc};
    });
    console.info(
      `[markBankbookVerified] uid=${callerUid} state=${bbDoc.state} ` +
      `match=${bbMatchStatus} bbV=${bbVersions.bb} accV=${bbVersions.acc} ` +
      `evidence=${bbDoc.evidence ? "present" : "none"}` +
      ` prevSafe=${safePrevPath !== null}`);
    await srvMarkCorrectionsResubmitted(callerUid, DOC_TYPE_BANKBOOK);

    // [§26·§27] 새 current 가 확정된 뒤 대기 목록을 비운다.
    //   **새 제출 성공을 옛 cleanup 실패 때문에 되돌리지 않는다.**
    //   drain 은 fresh current 를 읽어 새 object 를 보호한다(§14·§42).
    const bbDrain =
      await srvDrainBankbookCleanup(callerUid, "callableMarkBankbookVerified");
    console.info(
      `[markBankbookVerified] uid=${callerUid} cleanup ` +
      `pending=${bbDrain.pendingBefore}→${bbDrain.pendingAfter} ` +
      `deleted=${bbDrain.deleted} failed=${bbDrain.failed} ` +
      `skippedCurrent=${bbDrain.skippedCurrent}`);

    // [§16·§17] 이전 통장사본 경로를 계속 돌려준다 — 구버전·신버전
    //   클라이언트 모두 안전하다. 클라이언트가 지우면 drain 이 not-found
    //   로 받고, 지우지 않아도 drain 이 책임진다.
    return {
      success: true,
      previousBankbookPath: safePrevPath,
      cleanupPending: bbDrain.pendingAfter > 0,
    };
  }
);

// ── callableDeleteBankInfo ────────────────────────────────
// 급여정보(통장사본 + 계좌 정보) 삭제 — Firestore 먼저 업데이트(Admin SDK), 이후 Storage best-effort 삭제
// 클라이언트에서 직접 쓸 수 없는 isBankbookVerified/bankbookVerifiedAt을 포함하여 초기화
// Input:  {}
// Output: { success: true }
export const callableDeleteBankInfo = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);

    // [R7-P4.4E.11B.1A §11·§19·§20] **Phase 1 — canonical mutation + cleanup
    //   owner 등록을 같은 atomic 경계에서.**
    //
    //   두 번의 설계를 거쳐 여기 왔다.
    //     ① Firestore 먼저 → Storage 실패 = 포인터·소유자 동시 소멸
    //        → 영구 untracked orphan
    //     ② Storage 먼저 → Firestore 실패 = 포인터는 남고 bytes 는 없음
    //        → canonical dangling pointer (readiness true, 파일 없음)
    //   둘 다 "사용자가 다시 호출하면 수렴"에 기댔다. 그건 durable
    //   recovery 가 아니다 — 사용자가 재시도하지 않으면 아무도 모른다.
    //
    //   그래서 **같은 mutation 에서** "더 이상 current 가 아니다"와
    //   "이 bytes 에게 cleanup 주인이 있다"가 동시에 성립하게 한다.
    //   물리 삭제는 그 뒤(Phase 2)이고, 실패해도 추적된 상태로 남는다.
    //
    //   [§19·§20] 그리고 재호출이 안전해야 한다. 이미 비어 있는 상태에서
    //   canonical mutation 을 다시 적용하면 version 이 또 올라가 사업장
    //   검토가 이유 없이 낡는다. 지울 것이 없으면 **drain 만** 한다.
    const userSnap = await db.collection("users").doc(callerUid).get();
    const bankDelPre = userSnap.data() ?? {};
    const bankDelAlreadyClean = [
      "bankName", "accountNumber", "accountHolder",
      "bankbookImagePath", "bankbookImageUrl",
    ].every((f) => bankDelPre[f] === undefined);
    let bankDelSkipped = 0;

    if (!bankDelAlreadyClean) {
      bankDelSkipped = await srvResetBankStateWithCleanupOwner(
        callerUid, "callableDeleteBankInfo", {
          // [BATCH-1B Policy 5] 계좌 삭제 시 BATCH-1A/1B 신규 인증 필드도 함께 초기화
          //
          // [PII-DOC-R1.5.5] 삭제는 계좌와 통장사본 **둘 다** 바꾸는 mutation이다.
          //
          //   그런데 이 경로만 버전을 올리지 않았다. 사업장의 검토 기록은
          //   버전 비교로 낡음을 판정하므로, 계좌가 사라졌는데도 예전
          //   REVIEWED_OK가 최신으로 남았다. 그 결과 급여 확정이 "검토 통과"
          //   경로를 타고 wageAccountReviewRequired를 **지워** 버렸다 —
          //   지급할 계좌가 없다는 사실이 아무 데도 남지 않는 침묵이었다.
          //
          //   callableUpdateBankAccount와 같은 semantics로 맞춘다: 두 버전을
          //   함께 올리고, 그 계좌·그 통장사본에 매달린 상태를 같이 정리한다.
          //   단일 update()는 문서 단위 원자 쓰기다.
          bankName: admin.firestore.FieldValue.delete(),
          accountNumber: admin.firestore.FieldValue.delete(),
          accountHolder: admin.firestore.FieldValue.delete(),
          bankbookImageUrl: admin.firestore.FieldValue.delete(),
          bankbookImagePath: admin.firestore.FieldValue.delete(), // [V3]
          // [Phase 6] legacy data 정리용으로만 유지
          bankVerificationStatus: admin.firestore.FieldValue.delete(),
          bankbookUploadedAt: admin.firestore.FieldValue.delete(),
          bankVerifiedAt: admin.firestore.FieldValue.delete(),
          bankVerifiedBy: admin.firestore.FieldValue.delete(),
          // [R1.5.5] 두 canonical state가 모두 바뀌었다 — 검토는 낡았다.
          bankAccountVersion: admin.firestore.FieldValue.increment(1),
          bankbookDocumentVersion: admin.firestore.FieldValue.increment(1),
          // [R1.5.5] 없는 문서에 대한 검토 상태를 남기지 않는다.
          //   남겨 두면 SUPER_ADMIN 검토 큐에 열 수 없는 행이 생긴다.
          bankbookDocumentState: admin.firestore.FieldValue.delete(),
          bankbookSelfCheck: admin.firestore.FieldValue.delete(),
          bankbookReviewedBy: admin.firestore.FieldValue.delete(),
          bankbookReviewedAt: admin.firestore.FieldValue.delete(),
          bankbookReviewNote: admin.firestore.FieldValue.delete(),
          bankReviewedAt: admin.firestore.FieldValue.delete(),
          bankReviewedBy: admin.firestore.FieldValue.delete(),
          // [PII-DOC-R1.4] 문서·계좌가 사라졌으면 그에 대한 판정도 사라진다.
          bankbookMatchStatus: admin.firestore.FieldValue.delete(),
          bankbookMatchEvidenceSource: admin.firestore.FieldValue.delete(),
          bankbookMatchAssurance: admin.firestore.FieldValue.delete(),
          bankbookMatchDocumentVersion: admin.firestore.FieldValue.delete(),
          bankbookMatchAccountVersion: admin.firestore.FieldValue.delete(),
          bankbookMatchEvaluatedAt: admin.firestore.FieldValue.delete(),
          updatedAt: admin.firestore.FieldValue.serverTimestamp(),
        });
    }

    // [§13] Phase 2 — 추적된 bytes 를 비운다. 실패는 목록에 남는다.
    const bankDelDrain =
      await srvDrainBankbookCleanup(callerUid, "callableDeleteBankInfo");
    console.info(
      `[deleteBankInfo] uid=${callerUid} alreadyClean=${bankDelAlreadyClean} ` +
      `skippedInvalidPointer=${bankDelSkipped} ` +
      `pending=${bankDelDrain.pendingBefore}→${bankDelDrain.pendingAfter} ` +
      `deleted=${bankDelDrain.deleted} failed=${bankDelDrain.failed} ` +
      `skippedCurrent=${bankDelDrain.skippedCurrent} ` +
      `skippedInvalidQueue=${bankDelDrain.skippedInvalid}`);

    // [§4·§19] 사용자가 **삭제**를 요청한 mutation 이다. 민감 bytes 가 아직
    //   남아 있는데 `{success:true}` 로 "완전히 삭제됐다"고 보이게 하지
    //   않는다. 현재 클라이언트는 결과를 읽지 않고 성공/실패 토스트만
    //   띄우므로, 남아 있으면 **재시도 가능한 오류**로 말한다.
    //
    //   재호출은 안전하다 — 위 `bankDelAlreadyClean` 분기가 canonical
    //   mutation 을 다시 적용하지 않으므로 version 이 두 번 오르지 않고,
    //   drain 만 다시 돈다(§19).
    if (bankDelDrain.pendingAfter > 0) {
      throw new HttpsError(
        "unavailable",
        "통장사본 파일 정리가 끝나지 않았습니다. 잠시 후 다시 시도해주세요.");
    }
    return {success: true};
  }
);

/**
 * [BLOCKER-R63-PAYMENT-CHANGE-APPROVAL-NO-EFFECT] 승인은 효력이어야 한다.
 *
 *   payment_change_requests 는 applicationId 단위로 지급일정 변경을 담고,
 *   관리자가 승인하면 status 가 APPROVED 가 됐다. 그런데 그 승인을 읽는
 *   곳이 아무 데도 없었다 — 승인 버튼은 눌리는데 근로자에게 달라지는
 *   것은 없었다.
 *
 *   원래 약속은 덮지 않는다. Application·Contract 스냅샷은 수락 당시의
 *   사실 그대로 남고, 승인된 요청이 그 위에 얹히는 수정(amendment)이다.
 *
 *     원래 약속  +  승인된 변경  =  실효 지급일정
 *
 *   요청 문서 자체가 effect source 다. 별도 collection 을 만들면 승인과
 *   효력이 두 번 쓰여 반쪽 성공이 생긴다 — APPROVED 하나가 곧 효력이다.
 *
 *   effectiveFrom 비교 기준은 **근무일**이다. 지급일 계산
 *   (srvCalculatePaymentDueDate)이 workDate 를 입력으로 받으므로,
 *   "이 날의 근무에 어떤 지급 규칙이 적용되는가" 가 자연스러운 질문이다.
 *
 * @param {SrvPromisedPaySchedule} promise 원래 약속
 * @param {string | undefined} applicationId 지원서 ID
 * @param {string} workDateKst 근무일 "yyyy-MM-dd" (KST)
 * @return {Promise<SrvEffectivePaySchedule>} 실효 지급일정
 */
/**
 * [F296-56b CH5 · 판정297] 지급방식 변경 요청 ↔ 대상 지원서 소속 대조(승인·거절 거래 안).
 *   지원서가 있어야 하고 · 지원서 사업장 == 요청 businessId == 처리 사업장 · 지원서 uid == 요청 workerId.
 *   어긋나면 처리하지 않는다(PENDING 보류 · 코드 PCR_RELATION_MISMATCH · 알림 0).
 */
async function srvAssertPaymentChangeRelationInTx(
  tx: FirebaseFirestore.Transaction, reqData: FirebaseFirestore.DocumentData, businessId: string,
): Promise<void> {
  const appId = reqData.applicationId;
  const bad = (reason: string) => new HttpsError("failed-precondition",
    "변경 요청과 대상 근무의 사업장·근로자가 맞지 않습니다. 확인이 필요합니다.", {code: "PCR_RELATION_MISMATCH", reason});
  if (typeof appId !== "string" || appId.length === 0 || appId.includes("/")) throw bad("APPLICATION_ID");
  const app = await tx.get(db.collection("applications").doc(appId));
  if (!app.exists) throw bad("APPLICATION_MISSING");
  if (app.get("businessId") !== businessId || reqData.businessId !== businessId) throw bad("BUSINESS");
  if (typeof reqData.workerId !== "string" || reqData.workerId.length === 0 || app.get("uid") !== reqData.workerId) {
    throw bad("WORKER");
  }
}

// ── [PAYROLL-ANNUAL-READ.48] 급여 개요 — 한 달 원장 숫자(읽기 전용) ──────────────
// callableGetAdminAttendances 는 한 응답을 10,000건에서 자른다(limitReached). 한 달이 그보다 많으면
//   급여 개요는 그 달 미이체를 '확인 못함'으로 둔다. 이 함수는 같은 달을 **문서 id 순서로 끝까지**
//   순회해 숫자만 돌려준다 — 문서를 내려보내지 않는다.
//   식은 앱 MonthLedgerCounts · 서버 srvPayrollContribution 과 같다:
//     미확정 = pending+calculated, 미이체 = confirmed, 이체 완료 = transferred,
//     노쇼·결근 0원(status NO_SHOW|absent && finalWage 0)은 확정·이체 쪽에서 뺀다. 정상 근무 0원은 남는다.
//     근무자 = 확정·이체 대상의 userId 중복 제거.
//   권한은 급여(계좌) 열람과 같다: SUPER_ADMIN · 소유자 · adminIds · canManageWage 서브관리자.
//   페이지 사이의 변경은 원자적 스냅샷이 아니다 — 읽은 시각 범위를 함께 돌려준다.
//   예산(문서 수·시간)을 넘으면 complete=false — 앱은 그 달을 '확인 못함'으로 둔다.
//   [SERVER-MERGE-1] DEV 11-04 .81 신규 배포(c48/cand/LEDGER 7b4ee544) 그대로 옮겼다 — 앱 payroll_overview_reads 가 부른다.
const LEDGER_COUNTS_PAGE = 1000;
const LEDGER_COUNTS_MAX_DOCS = 100000;
const LEDGER_COUNTS_TIME_BUDGET_MS = 45000;
/**
 * [bundle3 · 읽기 묶음] callableGetPayrollMonthLedgerCounts 의 handler 본문 — **옮기기만 했다**(본문 한 글자도 바꾸지 않음).
 *   개별 endpoint 와 callableGetReadBundle 이 같은 함수를 부른다(권한·검증·응답이 갈라지지 않게).
 * @param {CallableRequest} request 요청(auth · data 만 쓴다)
 * @return {Promise<unknown>} 기존 endpoint 응답 그대로
 */
// eslint-disable-next-line @typescript-eslint/no-explicit-any
async function srvHandleGetPayrollMonthLedgerCounts(request: CallableRequest<any>) {
    const callerUid = requireAuth(request);
    const {businessId, yearMonth} = (request.data ?? {}) as {businessId?: unknown; yearMonth?: unknown};
    if (typeof businessId !== "string" || businessId.trim().length === 0 || businessId.includes("/")) {
      throw new HttpsError("invalid-argument", "businessId가 필요합니다.");
    }
    if (parseKstMonthKey(yearMonth) === null) {
      throw new HttpsError("invalid-argument", "yearMonth는 YYYY-MM 이어야 합니다.");
    }
    // [J02] 관계 먼저, 하위 관리자는 두 배정 필드 + 현재 멤버 행 + canManageWage · 계정 상태.
    await authorizeBusiness(callerUid, businessId, {perm: "canManageWage", deniedMessage: "급여 정보를 볼 권한이 없습니다."});
    const startedAt = Date.now();
    let pending = 0; let notTransferred = 0; let transferred = 0; let payout = 0;
    const workers = new Set<string>();
    let scanned = 0; let pages = 0; let complete = false;
    let last: admin.firestore.QueryDocumentSnapshot | undefined;
    for (;;) {
      if (scanned >= LEDGER_COUNTS_MAX_DOCS || Date.now() - startedAt > LEDGER_COUNTS_TIME_BUDGET_MS) break;
      let q = db.collection("attendance")
        .where("businessId", "==", businessId)
        .where("yearMonth", "==", yearMonth)
        .orderBy(admin.firestore.FieldPath.documentId())
        .limit(LEDGER_COUNTS_PAGE);
      if (last) q = q.startAfter(last);
      const snap = await q.get();
      pages++;
      for (const d of snap.docs) {
        const x = d.data();
        const ws = x.wageStatus as string | undefined;
        if (ws === "pending" || ws === "calculated") {
          pending++;
        } else if (ws === "confirmed" || ws === "transferred") {
          const st = x.status as string | undefined;
          const fw = typeof x.finalWage === "number" ? x.finalWage : undefined;
          if ((st === "NO_SHOW" || st === "absent") && (fw ?? 0) === 0) continue;
          if (ws === "confirmed") notTransferred++; else transferred++;
          payout += Math.trunc(fw ?? 0);
          if (typeof x.userId === "string") workers.add(x.userId);
        }
      }
      scanned += snap.size;
      if (snap.size < LEDGER_COUNTS_PAGE) { complete = true; break; }
      last = snap.docs[snap.docs.length - 1];
    }
    return {pending, notTransferred, transferred, payout, workerCount: workers.size,
      scanned, pages, complete, readStartedAtMs: startedAt, readEndedAtMs: Date.now()};
}

// ═══════════════════════════════════════════════════════════
// 💸 급여 이체 완료 배치 처리 — confirmed→transferred 법적 상태 전이
// Trust Boundary Charter: 법적 상태 전이 → CF Admin SDK 필수
// 단건/복수 모두 이 CF로 처리 (attendanceIds에 단건만 전달 시 단건 처리)
// ═══════════════════════════════════════════════════════════

interface TransferNotificationPayload {
  userId: string;
  workerName: string;
  businessName: string;
  businessId: string;
  finalWage: number;
  applicationId?: string;
  // [MEDIUM-3] 실제 처리된 attendanceId에만 알림 발송 — 미전달 시 하위호환(전체 발송)
  attendanceId?: string;
}
// 계좌와 무관한 제외 사유 — 사유를 하나로 뭉뚱그리지 않기 위해 함께 둔다.
const XFER_NOT_FOUND = "notFound";
const XFER_OTHER_BUSINESS = "otherBusiness";
const XFER_NOT_PAYABLE = "notPayable";
const XFER_NOT_CONFIRMED = "notConfirmed";
const XFER_SETTLEMENT_LOCKED = "settlementLocked";

// ═══════════════════════════════════════════════════════════
// [PII-DOC-R1.6.1A] 지급 문맥의 통장사본 수동 확인
//
//   BANK_OCR_UNCERTAIN / BANK_UNASSESSED 는 R1.6 정책상 권한자가 원본을
//   보고 통과시킬 수 있는 상태다. 그런데 기존 수동 검토 경로는 전부
//   **지원서(applicationId)** 를 요구한다. 근무가 끝나 지원서가 과거가 된
//   뒤에는 그 문을 열 수 없어서, 정상 fallback이 있는데도 급여가 멈췄다.
//
//   그래서 지급 문맥 전용 입구를 좁게 낸다. 검토 truth 자체는 기존
//   businessApplicantDocumentReviews 를 그대로 쓴다 — 같은 사실을 두
//   군데에 적지 않는다.
//
//   인가는 지원서 상태가 아니라 **실제 급여 관계**로 한다:
//   이 사업장에 이 근로자의 근태 기록이 있는가.
// ═══════════════════════════════════════════════════════════

/**
 * 이 호출자가 이 사업장에서 지급 서류를 다룰 수 있는가 — canManageWage.
 *
 * @param {string} callerUid 호출자
 * @param {string} businessId 사업장
 * @return {Promise<void>} 권한 없으면 throw
 */
async function srvAssertPayrollDocumentAccess(
  callerUid: string, businessId: string
): Promise<void> {
  await authorizeBusiness(callerUid, businessId, {perm: "canManageWage"});
}

/**
 * [PII-DOC-R1.6.1B] 지금 이 근로자의 지급 서류를 볼 **이유**가 있는가.
 *
 *   R1.6.1A는 "이 사업장에 이 근로자의 근태가 하나라도 있는가"만 물었다.
 *   그러면 작년에 하루 일하고 급여도 이미 받아 간 사람의 **현재** 통장사본을
 *   그 사업장 급여 담당자가 언제든 열 수 있다. 권한은 맞지만 이유가 없다.
 *
 *   민감문서 접근은 권한만으로 서지 않는다 — 목적이 함께 있어야 한다.
 *   여기서 목적은 하나다: **지금 지급해야 할 임금이 남아 있다.**
 *
 *   이미 이체된 급여는 과거 사실이고, 그 사실은 attendance의 지급 스냅샷이
 *   이미 갖고 있다. 과거를 확인하려고 현재 문서를 열 이유가 없다.
 *
 * @param {string} businessId 사업장
 * @param {string} workerUid 근로자
 * @param {string | undefined} attendanceId 호출자가 지목한 급여 건.
 *   주어지면 **그 건**이 목적을 만족하는지 본다. 화면이 보고 있는 행과
 *   서버가 허용하는 이유가 같은 것을 가리키게 하기 위해서다.
 * @return {Promise<string | null>} 목적을 만든 급여 건 id. 없으면 throw.
 */
async function srvAssertCurrentPayrollPurpose(
  businessId: string, workerUid: string, attendanceId?: string
): Promise<string | null> {
  const deny = () => new HttpsError(
    "permission-denied",
    "지금 지급할 급여가 없어 지급 서류를 확인할 수 없습니다.");

  if (attendanceId) {
    const s = await db.collection("attendance").doc(attendanceId).get();
    const d = s.data();
    // 존재 여부가 응답으로 새지 않게 같은 답을 준다.
    if (!s.exists || !d) throw deny();
    if (d.businessId !== businessId || d.userId !== workerUid) throw deny();
    // [§6·§7] 이미 보낸 급여는 목적이 되지 않는다.
    // [DOC-P2] wageStatus 만으로는 부족하다. 노쇼·결근으로 0원 마감된 건도
    //   confirmed 가 된다(callableBatchSetNoShow 가 그렇게 쓴다). 그 건은
    //   보낼 돈이 없으므로 통장사본을 열 이유도 없다. .6-P1 이 정한 지급
    //   대상 판정과 같은 식을 쓴다 — 돈의 진실과 문서 접근 이유가 어긋나면
    //   한쪽을 고칠 때마다 다른 쪽이 낡는다.
    if (!srvPayableForTransfer(
      d.wageStatus as string | undefined,
      d.status as string | undefined,
      d.finalWage as number | undefined
    )) throw deny();
    return s.id;
  }

  // [DOC-P2] 지급 대상 판정은 status·finalWage 를 함께 보므로 where 절로
  //   표현할 수 없다. 세 필드만 select 해 서버에서 고른다.
  const q = await db.collection("attendance")
    .where("businessId", "==", businessId)
    .where("userId", "==", workerUid)
    .where("wageStatus", "==", "confirmed")
    .select("wageStatus", "status", "finalWage")
    .get();
  for (const doc of q.docs) {
    const d = doc.data();
    if (srvPayableForTransfer(
      d["wageStatus"] as string | undefined,
      d["status"] as string | undefined,
      d["finalWage"] as number | undefined
    )) {
      return doc.id;
    }
  }
  throw deny();
}
/**
 * [bundle3 · 읽기 묶음] callableGetPayrollSummaries 의 handler 본문 — **옮기기만 했다**(본문 한 글자도 바꾸지 않음).
 *   개별 endpoint 와 callableGetReadBundle 이 같은 함수를 부른다(권한·검증·응답이 갈라지지 않게).
 * @param {CallableRequest} request 요청(auth · data 만 쓴다)
 * @return {Promise<unknown>} 기존 endpoint 응답 그대로
 */
// eslint-disable-next-line @typescript-eslint/no-explicit-any
async function srvHandleGetPayrollSummaries(request: CallableRequest<any>) {
    const callerUid = requireAuth(request);
    const {businessId, year} =
      (request.data ?? {}) as {businessId?: string; year?: number};

    if (!businessId || typeof businessId !== "string" || businessId.trim().length === 0) {
      throw new HttpsError("invalid-argument", "businessId가 필요합니다.");
    }

    // [R5-D1] payroll summary 는 통째로 급여 데이터다. direct read 를 막는
    //   firestore.rules 와 같은 자격을 여기서도 요구한다 — CF 가 우회로가
    //   되면 rule 을 조인 의미가 없다.
    await srvAssertWageAuthority(callerUid, businessId);

    let q: admin.firestore.Query = db
      .collection("payroll_summaries")
      .where("businessId", "==", businessId);

    if (typeof year === "number" && Number.isInteger(year)) {
      // [L-1 수정 2026-07-15] year 범위 검증 — 극단값(1900, 9999) 전달 시 Firestore 읽기 낭비 방지
      if (year < 2000 || year > 2100) {
        throw new HttpsError("invalid-argument", "year는 2000~2100 범위여야 합니다.");
      }
      q = q.where("year", "==", year);
    }

    // [LOW-01-FIX] limit 120(10년 분) 상한 — year 미지정 시 무제한 조회 방어
    const snap = await q.limit(120).get();
    const items = snap.docs.map(d => ({id: d.id, ...serializeFirestoreData(d.data())}));
    return {items};
}

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  srvPayableForTransfer,
  srvHandleGetPayrollMonthLedgerCounts,
  srvHandleGetPayrollSummaries,
  srvPayrollActorFor,
  srvPayrollActorForBlock,
  srvResetBankStateWithCleanupOwner,
  srvDrainBankbookCleanup,
  srvHasWageAuthorityInTx,
  srvAssertPaymentChangeRelationInTx,
  TransferNotificationPayload,
  XFER_NOT_FOUND,
  XFER_OTHER_BUSINESS,
  XFER_NOT_PAYABLE,
  XFER_NOT_CONFIRMED,
  XFER_SETTLEMENT_LOCKED,
  srvAssertPayrollDocumentAccess,
  srvAssertCurrentPayrollPurpose,
};
