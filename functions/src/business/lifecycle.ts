// business/lifecycle.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {onDocumentDeleted} from "firebase-functions/v2/firestore";
import {type CallableRequest} from "firebase-functions/v2/https";
import {Timestamp} from "firebase-admin/firestore";
import * as admin from "firebase-admin";
import {
  isLongTermCommitment,
  kstDateNum,
  longTermEffectiveStartNum,
} from "../commitment_dates";
import {srvIsOwnedBusinessStoragePath} from "./shared";
import {srvLifecycleCancelBulk} from "../common/application";
import {srvShiftStartMsFrom} from "../common/attendance";
import {db} from "../common/firebase";
import {srvKstDayStartMs} from "../common/kst";
import {requireAuth} from "../common/guard";

/**
 * [BUSINESS-ARCHIVE] 이 확정 건의 예정 시작이 **아직 오지 않았는가** (순수 함수).
 *
 *   사업장 운영 종료는 **앞으로의** 운영을 마친다. 예정 시작이 지난 건은 근태
 *   기록이 없더라도 "일하지 않았다"가 아니다 — 출근 기록 누락일 수도, 노쇼일
 *   수도 있다. 그 판정은 관리자가 근태·노쇼 경로로 한다. 여기서 취소하면 급여를
 *   줄 근거(확정)가 사라진다.
 *
 *   근무일은 KST 날짜로 정규화한다(UTC 자정으로 저장된 오염 건도 같은 날로 읽는다).
 *   시작 시각을 못 읽으면 그날 0시를 시작으로 본다. 근무일을 모르면 false
 *   (모름 ≠ 미래 — 보존 쪽).
 *
 * @param {FirebaseFirestore.DocumentData} app 지원서 데이터
 * @param {number} nowMs 기준 시각
 * @return {boolean} 예정 시작 전이면 true
 */
function srvScheduleNotStarted(app: FirebaseFirestore.DocumentData, nowMs: number): boolean {
  // 장기 근무의 시작은 workDate 가 아니라 canonical 시작일(desiredStartDate → workDate,
  //   확정이 더 늦으면 확정일)이다 — 근태·좌석·충돌이 모두 이 식을 쓴다.
  if (isLongTermCommitment(app as Record<string, unknown>)) {
    const startNum = longTermEffectiveStartNum(app as Record<string, unknown>);
    if (startNum <= 0) return false; // 모름 → 보존
    return startNum > kstDateNum(new Date(nowMs));
  }
  const wd = app["workDate"] as admin.firestore.Timestamp | undefined;
  if (!wd || typeof wd.toMillis !== "function") return false;
  const dayStart = srvKstDayStartMs(wd.toMillis());
  const startMs = srvShiftStartMsFrom(dayStart, app["startTime"]) ?? dayStart;
  return startMs > nowMs;
}

/**
 * [BUSINESS-ARCHIVE] 예정 시작 전인 지원서만 남긴다(나머지는 손대지 않음 = 보존).
 *
 * @param {FirebaseFirestore.QueryDocumentSnapshot[]} docs 후보
 * @return {FirebaseFirestore.QueryDocumentSnapshot[]} 시작 전인 것
 */
function srvNotStartedOnly(
  docs: FirebaseFirestore.QueryDocumentSnapshot[]
): FirebaseFirestore.QueryDocumentSnapshot[] {
  const now = Date.now();
  const kept = docs.filter((d) => !srvScheduleNotStarted(d.data(), now));
  if (kept.length > 0) {
    console.info(`[사업장 비활성화] 예정 시작이 지난 확정 ${kept.length}건 보존: ` +
      kept.map((d) => d.id).join(", ").slice(0, 300));
  }
  return docs.filter((d) => srvScheduleNotStarted(d.data(), now));
}

/**
 * [ARCHIVE-CASCADE-PAGINATION] 사전 조회가 끝까지 세는 상한. 연쇄는 페이지로 끝까지 처리하므로
 *   건수 상한이 아니라 **판정 상한**이다 — 넘으면 truncated(종료 불가)로 말한다.
 *   예전 ARCHIVE_CASCADE_LIMIT(500, 연쇄의 한 번 읽기 상한)을 대체한다.
 */
const ARCHIVE_PREVIEW_MAX = 5000;
/** 사전 조회 시간 예산 — callable 제한(300초) 안에서 판정을 끝내지 못하면 truncated. */
const ARCHIVE_PREVIEW_BUDGET_MS = 200000;

/** [ARCHIVE-CLOSED-TO-PREFLIGHT] 확정 계열 한 건의 운영 종료 분류. */
type SrvArchiveCommitClass = "FUTURE_CANCEL" | "WORKED_CONTRACT_PENDING" | "KEPT";

/**
 * [ARCHIVE-CLOSED-TO-PREFLIGHT] 사전 조회와 종료 연쇄가 쓰는 **한 벌의** 분류 (순수 함수).
 *
 *   연쇄는 srvNotStartedOnly(예정 시작 전) → 건별 lifecycle 취소 트랜잭션(실근무 재확인)
 *   순서로 거른다. 그 결과를 그대로 옮기면:
 *     실근무 없음 · 시작 전                 → FUTURE_CANCEL (취소 + 알림)
 *     CONTRACT_PENDING · 실근무 있음        → WORKED_CONTRACT_PENDING (보존 — 단 종료 전 해결 필수)
 *     그 밖(시작 지남, 또는 확정의 실근무)  → KEPT (보존)
 *   실근무가 있는 계약 대기는 종료 뒤 확정·취소·서명 어느 경로도 없으므로(취소·무효화는
 *   실근무로 거절, 서명은 종료 펜스로 거절) 종료 전에 계약 서명으로 확정해야 한다.
 *
 * @param {FirebaseFirestore.DocumentData} app 지원서
 * @param {boolean} actualWork 실근무(출근·정산) 기록 여부
 * @param {number} nowMs 기준 시각
 * @return {SrvArchiveCommitClass} 분류
 */
function srvArchiveCommitClass(
  app: FirebaseFirestore.DocumentData, actualWork: boolean, nowMs: number
): SrvArchiveCommitClass {
  if (app["status"] === "CONTRACT_PENDING" && actualWork) return "WORKED_CONTRACT_PENDING";
  if (!actualWork && srvScheduleNotStarted(app, nowMs)) return "FUTURE_CANCEL";
  return "KEPT";
}

/**
 * [ARCHIVE-CLOSED-TO-PREFLIGHT] 사업장 종료로 대기 지원을 마감한다 — 건마다 트랜잭션.
 *   읽은 뒤 다른 writer 가 상태를 바꿨으면(승인·철회) 덮어쓰지 않는다.
 *
 * @param {FirebaseFirestore.QueryDocumentSnapshot[]} docs PENDING 후보
 * @return {Promise<{done: FirebaseFirestore.QueryDocumentSnapshot[], failed: number}>} 마감한 건 · 실패 건수
 */
async function srvRejectPendingByBusinessEnd(
  docs: FirebaseFirestore.QueryDocumentSnapshot[]
): Promise<{done: FirebaseFirestore.QueryDocumentSnapshot[]; failed: number}> {
  const done: FirebaseFirestore.QueryDocumentSnapshot[] = [];
  let failed = 0;
  for (let i = 0; i < docs.length; i += 10) {
    const slice = docs.slice(i, i + 10);
    const ok = await Promise.all(slice.map(async (d) => {
      try {
        return await db.runTransaction(async (tx) => {
          const fresh = await tx.get(d.ref);
          if (!fresh.exists || fresh.get("status") !== "PENDING") return false;
          tx.update(d.ref, {
            status: "REJECTED",
            cancelReason: "BUSINESS_DEACTIVATED",
            rejectedAt: admin.firestore.FieldValue.serverTimestamp(),
          });
          return true;
        });
      } catch (e) {
        console.error(`[사업장 비활성화] 대기 지원 마감 실패 ${d.id}:`, e);
        failed++;
        return false;
      }
    }));
    slice.forEach((d, k) => { if (ok[k]) done.push(d); });
  }
  return {done, failed};
}

/**
 * [R7-P4.4E.11A §5·§6] download URL 또는 경로를 **이 사업장 소유 경로**로 환원한다.
 *
 *   callsite 마다 `/o/` 파싱과 접두 검사를 따로 쓰면 한 곳만 빠뜨려도
 *   구멍이 된다 — 실제로 cascade 두 곳이 그렇게 빠져 있었다. 환원과 검증을
 *   한 함수에 묶어, 삭제하는 쪽은 `null` 이면 건너뛰기만 하면 되게 한다.
 *
 * @param {string} businessId 소유 사업장
 * @param {unknown} urlOrPath Firestore 에 적힌 값(URL 또는 경로)
 * @return {string | null} 삭제해도 되는 경로, 아니면 null
 */
function srvResolveBusinessStoragePath(
  businessId: string, urlOrPath: unknown
): string | null {
  if (typeof urlOrPath !== "string" || urlOrPath.length === 0) return null;
  let candidate = urlOrPath;
  const m = urlOrPath.match(/\/o\/([^?#]+)/);
  if (m) {
    try {
      candidate = decodeURIComponent(m[1]);
    } catch (e) {
      return null; // 깨진 인코딩 — 무엇을 지울지 모른다
    }
  }
  return srvIsOwnedBusinessStoragePath(businessId, candidate) ?
    candidate : null;
}

// ═══════════════════════════════════════════════════════════
// 🗑️ 사업장 삭제 시 연관 데이터 정리 (BUG-5)
// ═══════════════════════════════════════════════════════════

/** [R7-P4.4E.11A.2 §8·§24] 정리 단계별 집계. 최종 ACK 의 근거다. */
type SrvBizCleanupTally = {
  /**
   * [R7-P4.4E.11A.3 §7] REQUIRED 로 분류된 domain cleanup branch 실패 수.
   *
   *   Phase A 는 여러 branch 를 `Promise.allSettled` 로 끝까지 돌린다. 그건
   *   의도다 — 한 branch 실패가 다른 정리를 막으면 안 된다. 문제는 그
   *   결과를 **버렸다는** 것이다. 그러면 사업장은 지워졌는데 지원서·근태·
   *   계약·요청이 여전히 actionable 인 상태로 남고, 트리거는 성공으로
   *   ACK 해서 `retry: true` 가 아무 일도 하지 않았다.
   */
  domainRequiredFailed: number;
  /** 존재하지 않아 건너뛴 사용자 수 — 실패가 아니다(§5). */
  missingSkipped: number;
  /** 살아 있는 사용자 mirror 쓰기가 실패한 batch 수 — retryable(§6·§18). */
  mirrorFailed: number;
  /** 네임스페이스 열거 실패 수 — retryable(§11). */
  listFailed: number;
  /** object 삭제 실패 수 — retryable(§10). */
  deleteFailed: number;
  /** 이 사업장 소유가 아니라 건너뛴 경로 수 — **security skip, 실패 아님**(§13). */
  foreignSkipped: number;
};

/**
 * [R7-P4.4E.11A.2 §9·§13] 최종 ACK 를 정한다. **순수 함수**다.
 *
 *   `null` 이면 resolve(정리 완료 또는 success-equivalent),
 *   문자열이면 그 이유로 throw 해서 `retry: true` 가 다시 집도록 한다.
 *
 *   외부 경로 건너뛰기는 **절대 throw 사유가 아니다** — 지우지 않는 것이
 *   올바른 동작이고, 재시도해도 결과가 같다. 그걸 실패로 세면 사업장 삭제가
 *   영구히 retry loop 에 빠진다.
 *
 *   존재하지 않는 사용자도 실패가 아니다 — 되살릴 수 없고 되살려서도 안 된다.
 *
 * @param {SrvBizCleanupTally} t 단계별 집계
 * @return {string | null} throw 이유, 또는 null
 */
function srvBusinessCleanupVerdict(t: SrvBizCleanupTally): string | null {
  const parts: string[] = [];
  if (t.domainRequiredFailed > 0) {
    parts.push(`domain=${t.domainRequiredFailed}`);
  }
  if (t.mirrorFailed > 0) parts.push(`mirror=${t.mirrorFailed}`);
  if (t.listFailed > 0) parts.push(`list=${t.listFailed}`);
  if (t.deleteFailed > 0) parts.push(`delete=${t.deleteFailed}`);
  return parts.length > 0 ? parts.join(" ") : null;
}

/**
 * [R7-P4.4E.11A.2 §4·§5·§6·§7] 사용자 쪽 mirror 를 지운다 — **존재하는 것만.**
 *
 *   무엇이 잘못됐었나: `batch.update(users/{uid}, …)` 를 바로 commit 했다.
 *   Firestore batch 는 대상 문서가 없으면 **전체가** NOT_FOUND 로 실패한다.
 *   탈퇴한 관리자가 한 명이라도 끼면 batch 가 터지고, 그 뒤의 cascade —
 *   TO·계약·그리고 **Storage 이미지 정리** — 가 아예 실행되지 않았다.
 *   DEV 런타임에서 실제로 관찰됐다(11A.1 §26).
 *
 *   그렇다고 `try { commit } catch { 로그 }` 로 끝내면 안 된다(§6). 그러면
 *   없는 사용자 한 명 때문에 **살아 있는** SubAdmin 의 권한 mirror 가
 *   낡은 채로 남고, 그 사실이 성공으로 ACK 된다.
 *
 *   그래서: 먼저 존재를 확인해 없는 사용자는 **건너뛴다**(되살리지 않는다),
 *   존재하는 사용자만 chunk 로 쓴다. chunk 실패는 세어서 올려 보내고
 *   최종 ACK 가 throw 를 결정한다 — 다음 retry 가 살아 있는 쪽을 다시 고친다.
 *
 *   읽은 직후 그 사용자가 탈퇴하는 race 는 그 chunk 의 실패로 나타난다(§7).
 *   다음 retry 에서는 존재 확인이 그를 걸러내므로 영구 실패가 되지 않는다.
 *
 * @param {string[]} uids 대상 사용자
 * @param {object} patch 각 사용자에게 적용할 mirror 제거 패치
 * @param {string} label 로그 라벨
 * @return {Promise<object>} updated / missingSkipped / failed 집계
 */
async function srvRemoveUserBusinessMirrors(
  uids: string[],
  patch: Record<string, unknown>,
  label: string
): Promise<{updated: number; missingSkipped: number; failed: number}> {
  const unique = [...new Set(uids.filter(
    (u): u is string => typeof u === "string" && u.length > 0))];
  if (unique.length === 0) return {updated: 0, missingSkipped: 0, failed: 0};

  const existing: string[] = [];
  let missingSkipped = 0;
  let failed = 0;

  // 존재 확인 — getAll 은 없는 문서도 snapshot 으로 돌려준다(throw 하지 않는다).
  const READ_CHUNK = 100;
  for (let i = 0; i < unique.length; i += READ_CHUNK) {
    const slice = unique.slice(i, i + READ_CHUNK);
    try {
      const snaps = await db.getAll(
        ...slice.map((u) => db.collection("users").doc(u)));
      for (const s of snaps) {
        if (s.exists) existing.push(s.id);
        else missingSkipped++;
      }
    } catch (e) {
      // 읽기 자체가 실패했다 — 지웠는지 알 수 없으므로 retryable 로 센다.
      failed++;
      console.warn(`[onBusinessDeleted] ${label} 존재확인 실패 — ${e}`);
    }
  }

  // [§5] 없는 사용자는 **절대 set(...merge) 로 되살리지 않는다.** update 만 쓴다.
  const WRITE_CHUNK = 400;
  let updated = 0;
  for (let i = 0; i < existing.length; i += WRITE_CHUNK) {
    const slice = existing.slice(i, i + WRITE_CHUNK);
    const batch = db.batch();
    for (const u of slice) {
      batch.update(db.collection("users").doc(u), patch);
    }
    try {
      await batch.commit();
      updated += slice.length;
    } catch (e) {
      failed++;
      console.warn(
        `[onBusinessDeleted] ${label} mirror chunk ${slice.length}건 실패 — ${e}`);
    }
  }
  return {updated, missingSkipped, failed};
}

export const onBusinessDeleted = onDocumentDeleted(
  {
    document: "businesses/{businessId}",
    region: "asia-northeast3",
    // retry: true 필수 — cascade 중 실패 시 서브컬렉션이 부분 정리된 채로 남을 수 있음.
    // 재시도 시 이미 삭제된 문서는 delete()가 no-op이므로 멱등하게 처리됨.
    retry: true,
  },
  async (event) => {
    const businessId = event.params.businessId;
    console.log(`사업장 삭제 cascade 시작: ${businessId}`);
    // [R7-P4.4E.11A.2 §8·§9] 단계별 집계. 중간에 던지지 않고 여기에 모은 뒤,
    //   마지막에 `srvBusinessCleanupVerdict` 가 resolve/throw 를 정한다.
    //   user mirror 실패가 Storage 정리 실행 자체를 막지 않게 하는 장치다.
    const bizCleanup: SrvBizCleanupTally = {
      domainRequiredFailed: 0, missingSkipped: 0, mirrorFailed: 0,
      listFailed: 0, deleteFailed: 0, foreignSkipped: 0,
    };
    /**
     * [R7-P4.4E.11A.3 §6] branch identity 를 잃지 않게 이름과 함께 센다.
     *   배열 index 만 보고 운영 로그를 해석하는 구조를 만들지 않는다.
     *
     * @param {string} name branch 이름
     * @param {PromiseSettledResult<unknown>[]} results allSettled 결과
     * @return {void}
     */
    const countDomain = (
      name: string, results: PromiseSettledResult<unknown>[]
    ): void => {
      results.forEach((r, i) => {
        if (r.status !== "rejected") return;
        bizCleanup.domainRequiredFailed++;
        const at = results.length > 1 ? `#${i}` : "";
        console.error(
          `[onBusinessDeleted] domain cleanup 실패 branch=${name}${at} ` +
          `biz=${businessId} — ${r.reason}`);
      });
    };

    // [STRUCT-07] limit 없는 get()은 수만 건 문서 시 CF 메모리 초과 위험 — 500건 단위 페이지네이션으로 안전 삭제
    const PAGE = 499; // Firestore batch 500건 제한 안전 마진
    async function deleteSubcollection(collPath: string) {
      let last: FirebaseFirestore.DocumentSnapshot | undefined;
      while (true) {
        let q: FirebaseFirestore.Query = db.collection(collPath).limit(PAGE);
        if (last) q = q.startAfter(last);
        const snap = await q.get();
        if (snap.empty) break;
        const batch = db.batch();
        snap.docs.forEach((doc) => batch.delete(doc.ref));
        await batch.commit();
        if (snap.docs.length < PAGE) break;
        last = snap.docs[snap.docs.length - 1];
      }
    }
    // [M-3] businessId 필드 기준 페이지네이션 삭제 헬퍼
    async function deleteByBusinessId(collectionPath: string) {
      let last: FirebaseFirestore.DocumentSnapshot | undefined;
      while (true) {
        let q: FirebaseFirestore.Query = db.collection(collectionPath)
          .where("businessId", "==", businessId)
          .limit(PAGE);
        if (last) q = q.startAfter(last);
        const snap = await q.get();
        if (snap.empty) break;
        const batch = db.batch();
        snap.docs.forEach((doc) => batch.delete(doc.ref));
        await batch.commit();
        if (snap.docs.length < PAGE) break;
        last = snap.docs[snap.docs.length - 1];
      }
    }

    // 서브컬렉션 삭제 — businesses/${businessId}/workTypes는 URL 수집 후 삭제
    // [LOW-STORAGE] 서브컬렉션 workTypes 이미지 URL 수집 (deleteSubcollection 전에 먼저 읽어야 함)
    const subWorkTypeUrls: string[] = [];
    {
      let lastSub: FirebaseFirestore.DocumentSnapshot | undefined;
      while (true) {
        let q: FirebaseFirestore.Query = db.collection(`businesses/${businessId}/workTypes`).limit(PAGE);
        if (lastSub) q = q.startAfter(lastSub);
        const snap = await q.get();
        if (snap.empty) break;
        for (const doc of snap.docs) {
          const d = doc.data();
          if (typeof d["thumbnailUrl"] === "string") subWorkTypeUrls.push(d["thumbnailUrl"]);
          if (Array.isArray(d["images"])) {
            d["images"].forEach((u: unknown) => typeof u === "string" && subWorkTypeUrls.push(u));
          }
        }
        if (snap.size < PAGE) break;
        lastSub = snap.docs[snap.docs.length - 1];
      }
    }
    // [R7-P4.4E.11A.3 §1·§7] 세 서브컬렉션 전부 REQUIRED 다.
    //   members 는 `collectionGroup("members")` 가 전역으로 읽고 권한
    //   필드(canManageWage)를 들고 있다. workTypes·contract_templates 는
    //   부모가 사라진 뒤 이 트리거 말고 지울 주인이 없다 — 여기서 성공으로
    //   ACK 하면 영구히 남는다. delete 는 멱등이라 재시도가 안전하다.
    const subColBranches = ["workTypes", "members", "contract_templates"];
    countDomain("subcollection", await Promise.allSettled(
      subColBranches.map((c) =>
        deleteSubcollection(`businesses/${businessId}/${c}`))));

    // [BB-001] 수락된 멤버의 subAdminBusinessIds 초기화 — [M-9 수정 2026-07-15] limit(2000) → 페이지네이션
    {
      let lastAccepted: FirebaseFirestore.DocumentSnapshot | undefined;
      while (true) {
        let q: FirebaseFirestore.Query = db.collection("member_invitations")
          .where("businessId", "==", businessId)
          .where("status", "==", "accepted")
          .limit(499);
        if (lastAccepted) q = q.startAfter(lastAccepted);
        const snap2 = await q.get();
        if (snap2.empty) break;
        // [R7-P4.4E.11A.2 §4·§6] 예전엔 batch.update 를 바로 commit 했다.
        //   탈퇴한 SubAdmin 한 명이면 batch 전체가 NOT_FOUND 로 터지고,
        //   이 블록은 cascade 맨 앞이라 **그 뒤 전부**가 실행되지 않았다.
        //   subAdminBusinessIds 는 권한 mirror 이므로 포기할 수도 없다 —
        //   존재하는 사용자만 쓰고, 실패는 집계해 최종 ACK 에 맡긴다.
        const subRes = await srvRemoveUserBusinessMirrors(
          snap2.docs.map((d) => d.data().targetUid as string | undefined)
            .filter((u): u is string => typeof u === "string" && u.length > 0),
          {
            subAdminBusinessIds: admin.firestore.FieldValue.arrayRemove(businessId),
            subAdminOf: admin.firestore.FieldValue.delete(),
          },
          "subAdmin");
        bizCleanup.missingSkipped += subRes.missingSkipped;
        bizCleanup.mirrorFailed += subRes.failed;
        if (snap2.docs.length < 499) break;
        lastAccepted = snap2.docs[snap2.docs.length - 1];
      }
    }
    // [BB-002] member_invitations 전체 삭제 (pending 포함) — [M-9 수정 2026-07-15] limit(2000) → 페이지네이션
    {
      let lastInv: FirebaseFirestore.DocumentSnapshot | undefined;
      while (true) {
        let q: FirebaseFirestore.Query = db.collection("member_invitations")
          .where("businessId", "==", businessId).limit(499);
        if (lastInv) q = q.startAfter(lastInv);
        const snap2 = await q.get();
        if (snap2.empty) break;
        const batch = db.batch();
        snap2.docs.forEach((d) => batch.delete(d.ref));
        await batch.commit();
        if (snap2.docs.length < 499) break;
        lastInv = snap2.docs[snap2.docs.length - 1];
      }
    }

    // 해당 사업장의 TO 목록 — [STRUCT-07 FIX] 200건씩 페이지네이션으로 OOM 방지
    const TO_PAGE_SIZE = 200;
    let lastToDoc: FirebaseFirestore.QueryDocumentSnapshot | undefined;
    const allGroupIds = new Set<string>();

    while (true) {
      const baseToQuery = db
        .collection("tos")
        .where("businessId", "==", businessId)
        .limit(TO_PAGE_SIZE);
      const tosPage = await (lastToDoc ? baseToQuery.startAfter(lastToDoc) : baseToQuery).get();
      if (tosPage.empty) break;

      const toIds = tosPage.docs.map((d) => d.id);
      const chunkSize = 30;

      for (let i = 0; i < toIds.length; i += chunkSize) {
        const chunk = toIds.slice(i, i + chunkSize);

        // CONFIRMED/CONTRACT_PENDING 지원서 → CANCELED
        const appsSnap = await db
          .collection("applications")
          .where("toId", "in", chunk)
          .where("status", "in", ["CONFIRMED", "CONTRACT_PENDING"])
          .get();

        // [LIFECYCLE-R0.1 §4] 사업장을 지워도 그 사람이 일한 사실은 지워지지 않는다.
        //   건별 트랜잭션 — 판정과 쓰기가 같은 경계에 있다.
        const bizDelReport = await srvLifecycleCancelBulk(appsSnap.docs, {
          status: "CANCELED",
          cancelReason: "BUSINESS_DELETED",
          canceledAt: Timestamp.now(),
        });
        // [R7-P4.4E.11A.3 §17] 판정 트랜잭션이 실패한 건은 상태가 그대로다 —
        //   사업장은 사라졌는데 지원서는 확정 계열로 남는다. helper 는 그것을
        //   `preserved` 로도 세지만(그 보호는 그대로 둔다) 실패 id 를 따로
        //   준다. 그걸 재시도 사유로 올린다 — 다음 시도에서 다시 판정한다.
        bizCleanup.domainRequiredFailed += bizDelReport.failed.length;
        if (bizDelReport.canceled.length > 0) {
          const batchSize = 499;
          // scheduled attendance → absent
          //   보존한 건의 attendance는 손대지 않는다 — 취소한 건만 대상이다.
          const appIds = bizDelReport.canceled.map((d) => d.id);
          for (let j = 0; j < appIds.length; j += chunkSize) {
            const appChunk = appIds.slice(j, j + chunkSize);
            const attSnap = await db
              .collection("attendance")
              .where("applicationId", "in", appChunk)
              .where("status", "==", "scheduled")
              .get();
            if (!attSnap.empty) {
              // attSnap도 500건 초과 가능하면 같은 방식으로 분할
              for (let m = 0; m < attSnap.docs.length; m += batchSize) {
                const attBatch = db.batch();
                for (const doc of attSnap.docs.slice(m, m + batchSize)) {
                  attBatch.update(doc.ref, {status: "absent", updatedAt: Timestamp.now()});
                }
                await attBatch.commit();
              }
            }
          }
        }

        // [D-BIZ-01] PENDING 지원서 → AUTO_CANCELED (사업장 삭제로 인한 자동 취소)
        const pendingAppsSnap = await db
          .collection("applications")
          .where("toId", "in", chunk)
          .where("status", "==", "PENDING")
          .get();

        if (!pendingAppsSnap.empty) {
          const batchSize = 499;
          for (let k = 0; k < pendingAppsSnap.docs.length; k += batchSize) {
            const pendingBatch = db.batch();
            const slice = pendingAppsSnap.docs.slice(k, k + batchSize);
            for (const doc of slice) {
              pendingBatch.update(doc.ref, {
                status: "AUTO_CANCELED",
                cancelReason: "BUSINESS_DELETED",
                canceledAt: Timestamp.now(),
              });
            }
            await pendingBatch.commit();
          }
        }
      }

      // [D-BIZ-05] TO 삭제 전 slots 서브컬렉션 orphan 방지 — 각 TO의 slots를 먼저 정리
      // [PERF-2026-07-16] 순차 → Promise.allSettled 병렬 처리 (TO 간 독립적)
      // [R7-P4.4E.11A.3 §1·§7] REQUIRED — 근거가 구체적이다. 전역 스케줄러
      //   `processSlotWorkDetailExpiry` 가 `collectionGroup("slots")` 를
      //   `status in [open, full]` 로 읽는다. 삭제된 사업장의 slot 이 남으면
      //   그 스케줄러가 영원히 집는다 — "삭제된 Business 를 참조하는 live
      //   operational state" 그 자체다.
      countDomain("to-slots", await Promise.allSettled(
        tosPage.docs.map((toDoc) => deleteSubcollection(`tos/${toDoc.id}/slots`))
      ));

      // [NEW-06] groups 수집 (전체 페이지 완료 후 일괄 삭제)
      for (const toDoc of tosPage.docs) {
        const gid = toDoc.data().groupId as string | undefined;
        if (gid) allGroupIds.add(gid);
      }

      // TO 문서 삭제 (500건 분할)
      let tosBatch = db.batch();
      let tosCount = 0;
      for (const doc of tosPage.docs) {
        tosBatch.delete(doc.ref);
        tosCount++;
        if (tosCount % 500 === 0) {
          await tosBatch.commit();
          tosBatch = db.batch();
        }
      }
      if (tosCount % 500 !== 0) await tosBatch.commit();

      if (tosPage.size < TO_PAGE_SIZE) break;
      lastToDoc = tosPage.docs[tosPage.docs.length - 1];
    }

    // [NEW-06] groups 컬렉션 정리 — 모든 페이지에서 수집한 groupId 일괄 삭제
    if (allGroupIds.size > 0) {
      let groupBatch = db.batch();
      let groupCount = 0;
      for (const gid of allGroupIds) {
        groupBatch.delete(db.collection("groups").doc(gid));
        groupCount++;
        if (groupCount % 500 === 0) {
          await groupBatch.commit();
          groupBatch = db.batch();
        }
      }
      if (groupCount % 500 !== 0) await groupBatch.commit();
    }

    // [SEC-32] idCardAccessRequests 정리 — [M-9b 수정 2026-07-15] 무제한 .get() → deleteByBusinessId 헬퍼 교체
    // 주의: 필드명이 requesterBusinessId라 커스텀 쿼리 사용
    {
      let lastId: FirebaseFirestore.DocumentSnapshot | undefined;
      while (true) {
        let q: FirebaseFirestore.Query = db.collection("idCardAccessRequests")
          .where("requesterBusinessId", "==", businessId).limit(PAGE);
        if (lastId) q = q.startAfter(lastId);
        const snap = await q.get();
        if (snap.empty) break;
        const batch = db.batch();
        snap.docs.forEach((d) => batch.delete(d.ref));
        await batch.commit();
        if (snap.docs.length < PAGE) break;
        lastId = snap.docs[snap.docs.length - 1];
      }
    }

    // [M-3] 고아 데이터 cascade — 6개 컬렉션 병렬 삭제 (서로 독립)
    // [ACCESS-GAP-PATCH-01] P2: deleted business snapshot — historicalOwnerUid 사전 추출
    // event.data?.data()는 삭제 직전 문서 스냅샷. ownerId는 trusted server-side 출처.
    const deletedData = event.data?.data();
    const historicalOwnerUid: string | null =
      // srv-common-ok: 삭제된 사업장의 옛 소유자 uid 를 꺼낼 뿐(인가 아님)
      deletedData && typeof deletedData.ownerId === "string" &&
      (deletedData.ownerId as string).trim().length > 0
        ? (deletedData.ownerId as string)
        : null;
    if (!historicalOwnerUid) {
      console.error(
        `🚨 [EC-M-01][HIGH] deleted business ${businessId} ownerId 없음/빈값 — ` +
        `historicalOwnerUid 스탬핑 불가. 계약 보존은 유지됨.`,
      );
    }
    // [R7-P4.4E.11A.3 §6·§7] 이름 있는 branch 로 결과를 수집한다.
    //   전부 REQUIRED — 근무변경요청·월간리뷰·급여변경요청·중간정산요청·
    //   리뷰요청은 모두 사용자가 계속 해야 할 Task 이거나 정산 truth 다.
    //   사업장이 사라졌는데 이것들이 남으면 "삭제된 사업장이 아직 행동을
    //   요구하는" 상태가 된다. delete 는 멱등이라 재시도가 안전하다.
    const domainNamed: {name: string; p: Promise<unknown>}[] = [
      {
        name: "schedule_change_requests",
        p: deleteByBusinessId("schedule_change_requests"),
      },
      // [EC-M-01] employment_contracts: pending_employer만 삭제, 서명·완료·무효 계약 보존
      // [DATA-ARCH-CONTRACT-RETENTION] pending_worker/completed/voided/unknown → Firestore + Storage 보존
      // [ACCESS-GAP-PATCH-01] P1: pending_worker → voided(BUSINESS_DELETED) TX-atomic TOCTOU-safe
      //                        P2: 전체 retained에 historicalOwnerUid 스탬핑 (deleted business.ownerId)
      // 이유: 서명 artifact(signature_employer.png 등)는 분쟁·감사 증거 — 사업장 삭제로 파기 금지
      {name: "employment_contracts", p: (async () => {
        // [R7-P4.4E.11A.3 §17] 내부에서 삼키던 실패를 IIFE 밖으로 올린다.
        //   pending_worker 트랜잭션과 historicalOwnerUid 개별 fallback 은
        //   `Promise.allSettled` 로 돌면서 rejection 을 로그만 남겼다 —
        //   계약이 actionable(pending_worker) 로 남았는데 사업장은 사라진
        //   상태가 성공으로 ACK 됐다. 같은 값을 다시 쓰는 것은 멱등이고
        //   TOCTOU 가드가 completed 를 보호하므로 재시도가 안전하다.
        let contractInnerFailed = 0;
        try {
          let last: FirebaseFirestore.DocumentSnapshot | undefined;
          let retainedCount = 0;
          let malformedStatusCount = 0;

          while (true) {
            let q: FirebaseFirestore.Query = db.collection("employment_contracts")
              .where("businessId", "==", businessId).limit(PAGE);
            if (last) q = q.startAfter(last);
            const snap = await q.get();
            if (snap.empty) break;

            const deletableDocs: FirebaseFirestore.QueryDocumentSnapshot[] = [];
            const pendingWorkerDocs: FirebaseFirestore.QueryDocumentSnapshot[] = [];
            const stableRetainedDocs: FirebaseFirestore.QueryDocumentSnapshot[] = [];

            snap.docs.forEach((d) => {
              const status = d.data().status as string | undefined;
              if (status === "pending_employer") {
                deletableDocs.push(d);
              } else if (status === "pending_worker") {
                pendingWorkerDocs.push(d);
                retainedCount++;
              } else {
                // completed / voided / unknown / missing → fail-safe 보존
                stableRetainedDocs.push(d);
                retainedCount++;
                if (!["completed", "voided"].includes(status ?? "")) {
                  malformedStatusCount++;
                  console.warn(
                    `⚠️ [EC-M-01] employment_contract ${d.id} 알 수 없는 status="${status ?? "missing"}" → fail-safe 보존`,
                  );
                }
              }
            });

            // ── 1) pending_employer 삭제 + Storage 정리 ──────────────────────
            if (deletableDocs.length > 0) {
              const delBatch = db.batch();
              deletableDocs.forEach((d) => delBatch.delete(d.ref));
              await delBatch.commit();
              const deletableIds = deletableDocs.map((d) => d.id);
              await Promise.allSettled(deletableIds.map((id) => _cleanupContractFiles(id)));
              console.log(
                `🗑️ [EC-M-01] employment_contracts 삭제 ${deletableDocs.length}건 (pending_employer)`,
              );
            }

            // ── 2) pending_worker → voided (TX-atomic, TOCTOU-safe) + historicalOwnerUid ──
            // query 이후 worker 서명으로 completed 전환 가능 → fresh read 후 조건부 write 필수
            // [IMMUTABILITY] completed 계약을 voided로 다운그레이드 절대 금지
            const pendingWorkerResults = await Promise.allSettled(
              pendingWorkerDocs.map((d) =>
                db.runTransaction(async (tx) => {
                  const freshSnap = await tx.get(d.ref);
                  // [MISSING-DOC-GUARD] 외부 쿼리 이후 계약서가 삭제된 경우 (희소 race condition)
                  // tx.update()를 삭제된 문서에 호출하면 NOT_FOUND 에러 → TOCTOU skip 처리
                  if (!freshSnap.exists) {
                    return "TOCTOU_SKIPPED(deleted)";
                  }
                  const freshStatus = freshSnap.data()?.status as string | undefined;
                  const existingOwner = freshSnap.data()?.historicalOwnerUid as string | undefined;

                  // [C2-TRUST_DELETED_BUSINESS_OWNER] historicalOwnerUid 교정/스탬핑
                  // 재시도: existingOwner === historicalOwnerUid → 멱등 write
                  // 충돌: existingOwner !== historicalOwnerUid → deleted business.ownerId 우선(교정)
                  //   이유: SEC-GAP-HIST-CREATE-01(rules) 패치로 CREATE 주입 차단됨.
                  //         충돌값은 선행 오염 또는 버그 — 신뢰된 서버 스냅샷으로 교정.
                  let ownerToStamp: string | undefined;
                  if (historicalOwnerUid) {
                    if (!existingOwner) {
                      ownerToStamp = historicalOwnerUid;
                    } else if (existingOwner === historicalOwnerUid) {
                      ownerToStamp = historicalOwnerUid; // 멱등 — 동일값
                    } else {
                      // [C2] deleted business.ownerId > preexisting historicalOwnerUid
                      console.error(
                        `🚨 [EC-M-01][HIGH] contract ${d.id} historicalOwnerUid 충돌 — ` +
                        `existing="${existingOwner}", incoming="${historicalOwnerUid}" → 정규 ownerId로 교정 (C2)`,
                      );
                      ownerToStamp = historicalOwnerUid; // C2: deleted business.ownerId 우선
                    }
                  }

                  if (freshStatus === "pending_worker") {
                    // P1: voided 전환 (canonical 필드 — onBusinessDeactivated와 동일 구조)
                    // P2: historicalOwnerUid 동시 스탬핑
                    // [IMMUTABILITY] status/voidReason/contractVoidedAt 외 계약 내용 미접촉
                    const ownerField = ownerToStamp !== undefined
                      ? {historicalOwnerUid: ownerToStamp}
                      : {};
                    tx.update(d.ref, {
                      status: "voided",
                      voidReason: "BUSINESS_DELETED",
                      contractVoidedAt: admin.firestore.FieldValue.serverTimestamp(),
                      ...ownerField,
                    });
                    return "VOIDED";
                  } else {
                    // TOCTOU: 이미 다른 상태(completed/voided 등)로 전환됨 — status 변경 금지
                    // historicalOwnerUid만 C2 정책으로 스탬핑/교정 (conflict 포함)
                    if (ownerToStamp !== undefined) {
                      tx.update(d.ref, {historicalOwnerUid: ownerToStamp});
                    }
                    return `TOCTOU_SKIPPED(${freshStatus ?? "unknown"})`;
                  }
                })
              )
            );

            // pending_worker 결과 집계 + 실패 가시화
            let voidedCount = 0;
            let toctouCount = 0;
            pendingWorkerResults.forEach((r, i) => {
              if (r.status === "fulfilled") {
                if (r.value === "VOIDED") voidedCount++;
                else toctouCount++;
              } else {
                // TX 실패: 로그 + 집계 → IIFE 끝에서 reject 로 올린다.
                contractInnerFailed++;
                console.error(
                  `🚨 [EC-M-01] pending_worker contract ${pendingWorkerDocs[i].id} TX 실패:`,
                  r.reason,
                );
              }
            });
            if (pendingWorkerDocs.length > 0) {
              console.log(
                `✅ [EC-M-01] pending_worker ${pendingWorkerDocs.length}건: ` +
                `voided=${voidedCount}, TOCTOU-skipped=${toctouCount}`,
              );
            }

            // ── 3) stable retained (completed/voided/unknown): historicalOwnerUid 스탬핑 ──
            // [IMMUTABILITY] status·ContractSnapshot·articles·slots·pdfUrl·서명 미접촉
            // [IDEMPOTENCY] historicalOwnerUid는 이 패치에서 첫 도입 필드.
            //   재시도 시 동일 trigger → 동일 deleted business → 동일 ownerId.
            //   stableRetainedDocs.length ≤ PAGE(499) — Firestore batch 500건 제한 내 안전.
            if (stableRetainedDocs.length > 0 && historicalOwnerUid) {
              const ownerBatch = db.batch();
              stableRetainedDocs.forEach((d) => {
                ownerBatch.update(d.ref, {historicalOwnerUid});
              });
              try {
                await ownerBatch.commit();
              } catch (err) {
                console.error(
                  `🚨 [EC-M-01] stable retained historicalOwnerUid 스탬핑 배치 실패 ` +
                  `(${stableRetainedDocs.length}건) — 개별 fallback:`,
                  err,
                );
                const indiv = await Promise.allSettled(
                  stableRetainedDocs.map((d) => d.ref.update({historicalOwnerUid}))
                );
                contractInnerFailed +=
                  indiv.filter((r) => r.status === "rejected").length;
              }
            }

            if (snap.docs.length < PAGE) break;
            last = snap.docs[snap.docs.length - 1];
          }

          if (retainedCount > 0) {
            console.log(
              `✅ [EC-M-01] employment_contracts 보존 ${retainedCount}건` +
              (malformedStatusCount > 0 ? `, 알 수 없는 status ${malformedStatusCount}건` : ""),
            );
          }
          // [§17] 내부 실패가 있었으면 이 branch 를 실패로 끝낸다.
          if (contractInnerFailed > 0) {
            throw new Error(
              `employment_contracts 내부 처리 ${contractInnerFailed}건 실패`);
          }
        } catch (err) {
          // IIFE 전체 실패 — outer allSettled가 rejection을 swallow하기 전 명시적 로그
          console.error(
            `🚨 [EC-M-01] employment_contracts 처리 치명적 오류 — ` +
            `일부 pending_worker 종료 또는 historicalOwnerUid 스탬핑 미완료 가능:`,
            err,
          );
          throw err;
        }
      })()},
      {name: "monthly_reviews", p: deleteByBusinessId("monthly_reviews")},
      {
        name: "payment_change_requests",
        p: deleteByBusinessId("payment_change_requests"),
      },
      {
        name: "interim_settlement_requests",
        p: deleteByBusinessId("interim_settlement_requests"),
      },
      // [NEW-08] [M-9c 수정 2026-07-15]
      {name: "review_requests", p: deleteByBusinessId("review_requests")},
    ];
    {
      const settled = await Promise.allSettled(domainNamed.map((b) => b.p));
      settled.forEach((r, i) => {
        if (r.status !== "rejected") return;
        bizCleanup.domainRequiredFailed++;
        console.error(
          `[onBusinessDeleted] domain cleanup 실패 branch=${domainNamed[i].name}` +
          ` biz=${businessId} — ${r.reason}`);
      });
    }

    // [BB-003] 모든 관리자의 managedBusinessIds에서 삭제된 사업장 ID 제거 (adminIds 기준)
    // [ACCESS-GAP-PATCH-01] deletedData는 historicalOwnerUid 추출을 위해 위에서 미리 선언됨
    const allAdminIds: string[] = deletedData
      ? (Array.isArray(deletedData.adminIds) ? deletedData.adminIds
        : (deletedData.ownerId ? [deletedData.ownerId as string] : []))
      : [];
    // [R7-P4.4E.11A.2 §4·§5] 여기가 DEV 런타임에서 실제로 터진 지점이다.
    //   `adminBatch.commit()` 이 NOT_FOUND 로 던지면 바로 아래 Storage 정리
    //   블록에 **도달조차 하지 못했다.** 탈퇴 시 사업장은 비활성화만 되므로
    //   (`callableDeleteAccountFinal`) adminIds 에 없는 사용자가 남아 있는
    //   사업장이 실제로 존재하고, 그 사업장을 나중에 삭제하면 이미지와
    //   사업자등록증이 전부 추적 불가 고아가 됐다.
    const adminRes = await srvRemoveUserBusinessMirrors(
      allAdminIds,
      {managedBusinessIds: admin.firestore.FieldValue.arrayRemove(businessId)},
      "admin");
    bizCleanup.missingSkipped += adminRes.missingSkipped;
    bizCleanup.mirrorFailed += adminRes.failed;

    // [LOW-STORAGE] 사업장 이미지 + work_types 이미지 Storage 정리
    // work_types 루트 컬렉션 Firestore 삭제 + thumbnailUrl/images[] Storage 정리
    {
      const bucket = admin.storage().bucket();

      // 비즈니스 대표·추가·교통 이미지 URL 수집 (삭제된 문서 스냅샷에서)
      const bizImageUrls: string[] = [];
      if (deletedData) {
        if (typeof deletedData["mainImageUrl"] === "string") bizImageUrls.push(deletedData["mainImageUrl"]);
        const imgs = deletedData["imageUrls"];
        if (Array.isArray(imgs)) imgs.forEach((u: unknown) => typeof u === "string" && bizImageUrls.push(u));
        const transportImgs = deletedData["transportImageUrls"];
        if (Array.isArray(transportImgs)) transportImgs.forEach((u: unknown) => typeof u === "string" && bizImageUrls.push(u));
        // [R7-P4.4E.11A §10] 사업자등록증 — 수집 자체가 빠져 있었다.
        //   사업장 문서가 사라지면 이 포인터도 사라지므로, 그때 지우지 않으면
        //   민감 서류가 추적할 수 없는 상태로 영구히 남는다.
        //   [§13] 여기서 지우는 것은 **business-scoped** license 뿐이다.
        //   `users/{uid}/businessLicense_*`(owner-scoped)는 사업장 삭제를
        //   이유로 지우지 않는다 — validator 가 구조적으로 그것을 막는다.
        if (typeof deletedData["businessLicenseImageUrl"] === "string") {
          bizImageUrls.push(deletedData["businessLicenseImageUrl"]);
        }
      }

      // work_types 루트 컬렉션 URL 수집 + Firestore 삭제 (페이지네이션)
      const workTypeUrls: string[] = [];
      let lastWt: FirebaseFirestore.DocumentSnapshot | undefined;
      while (true) {
        let q: FirebaseFirestore.Query = db.collection("work_types")
          .where("businessId", "==", businessId).limit(PAGE);
        if (lastWt) q = q.startAfter(lastWt);
        const wtSnap = await q.get();
        if (wtSnap.empty) break;
        for (const doc of wtSnap.docs) {
          const d = doc.data();
          if (typeof d["thumbnailUrl"] === "string") workTypeUrls.push(d["thumbnailUrl"]);
          if (Array.isArray(d["images"])) {
            d["images"].forEach((u: unknown) => typeof u === "string" && workTypeUrls.push(u));
          }
        }
        const wtBatch = db.batch();
        wtSnap.docs.forEach((doc) => wtBatch.delete(doc.ref));
        await wtBatch.commit();
        if (wtSnap.size < PAGE) break;
        lastWt = wtSnap.docs[wtSnap.docs.length - 1];
      }

      // [R7-P4.4E.11A §4·§6] 영구 삭제에서만, 그리고 **이 사업장 소유 경로만**
      //   지운다. 모든 후보가 같은 validator 한 벌을 거친다 — callsite 마다
      //   접두 로직을 복제하지 않는다.
      //
      //   [§7] 남의 네임스페이스로 환원되는 값은 건너뛸 뿐 사업장 삭제를
      //   실패시키지 않는다. 정리 실패가 cascade 를 막으면 사업장이 지워지지
      //   않는 더 나쁜 결과가 된다.
      const allImageUrls = [...bizImageUrls, ...workTypeUrls, ...subWorkTypeUrls];
      const ownedPaths = new Set<string>(); // [§12] 중복 입력도 한 번만 지운다
      for (const url of allImageUrls) {
        const p = srvResolveBusinessStoragePath(businessId, url);
        if (p === null) {
          // [§13] 남의 네임스페이스다 — 지우지 않는 것이 정답이고, 재시도해도
          //   결과가 같다. **실패로 세지 않는다**(세면 영구 retry loop 다).
          bizCleanup.foreignSkipped++;
          continue;
        }
        ownedPaths.add(p);
      }
      if (bizCleanup.foreignSkipped > 0) {
        console.warn(
          "[onBusinessDeleted] 이 사업장 소유가 아닌 이미지 경로 " +
          `${bizCleanup.foreignSkipped}건 건너뜀: ${businessId}`
        );
      }

      // [R7-P4.4E.11A.2 §2] **재시도의 authoritative source 는 네임스페이스
      //   열거다.** 포인터 수집은 최적화·로그용으로 남긴다.
      //
      //   왜: 1차 실행이 workType·business 문서를 이미 지운 뒤 Storage 에서
      //   실패하면, 재시도 때 그 이미지 URL 을 다시 읽을 방법이 없다. 포인터에
      //   의존하는 recovery 는 그 순간 빈손이 된다. 반면 경로 자체는
      //   `businesses/{businessId}/` 아래에 그대로 있으므로 다시 찾을 수 있다.
      //
      //   §1 READ 로 이 네임스페이스에 보존 대상이 없음을 확인했다 —
      //   production writer 는 `callableUploadBusinessImage` 하나이고 shape 는
      //   표시 이미지와 `license/` 둘뿐이다(storage.rules 도 그 둘만 선언한다).
      //   그래서 root prefix 열거가 안전하다.
      //
      //   [§11] 열거 실패를 "지울 게 없었다"로 읽지 않는다 — retryable 이다.
      try {
        const [nsFiles] = await bucket.getFiles({
          prefix: `businesses/${businessId}/`,
        });
        for (const f of nsFiles) {
          // 열거 결과도 같은 술어를 거친다 — 접두가 같아도 모양이 이상하면 뺀다.
          if (srvIsOwnedBusinessStoragePath(businessId, f.name)) {
            ownedPaths.add(f.name);
          }
        }
      } catch (e) {
        bizCleanup.listFailed++;
        console.warn("[onBusinessDeleted] 네임스페이스 열거 실패: " +
          `${businessId} — ${e}`);
      }

      if (ownedPaths.size > 0) {
        // [§12] 멱등 — 이미 없는 파일은 성공과 같다.
        const results = await Promise.allSettled(
          [...ownedPaths].map((p) =>
            bucket.file(p).delete({ignoreNotFound: true}))
        );
        // [§10] 실제 삭제 실패는 로그로 끝내지 않는다 — 집계해서 최종 ACK 가
        //   던지게 한다. 성공한 삭제는 되돌리지 않는다(롤백 없음).
        const failed = results.filter((r) => r.status === "rejected").length;
        bizCleanup.deleteFailed += failed;
        console.log(
          `Storage 이미지 정리: ${ownedPaths.size - failed}/${ownedPaths.size}건 삭제` +
          `(실패 ${failed}건, 외부경로 건너뜀 ${bizCleanup.foreignSkipped}건): ${businessId}`
        );
      }
    }

    // [R7-P4.4E.11A.2 §9·§24] 최종 ACK.
    //
    //   required cleanup 이 전부 성공했거나 대상이 이미 없었으면 resolve 한다.
    //   하나라도 retryable 실패가 남았으면 **던진다** — `retry: true` 가
    //   이 트리거의 실제 retry owner 다. 실패를 로그만 남기고 성공으로
    //   ACK 하면 고아가 추적되지 않은 채 영구히 남는다(기존 residual).
    //
    //   외부 경로 건너뜀(foreignSkipped)과 없는 사용자(missingSkipped)는
    //   실패가 아니므로 여기에 들어오지 않는다.
    console.log(
      `사업장 삭제 cascade 완료: ${businessId} — ` +
      `domainRequiredFailed=${bizCleanup.domainRequiredFailed} ` +
      `missingSkipped=${bizCleanup.missingSkipped} ` +
      `mirrorFailed=${bizCleanup.mirrorFailed} ` +
      `listFailed=${bizCleanup.listFailed} ` +
      `deleteFailed=${bizCleanup.deleteFailed} ` +
      `foreignSkipped=${bizCleanup.foreignSkipped}`);
    const bizRetryReason = srvBusinessCleanupVerdict(bizCleanup);
    if (bizRetryReason !== null) {
      throw new Error(
        `[onBusinessDeleted] 정리 미완료 — 재시도 필요 (${bizRetryReason}): ${businessId}`);
    }
  }
);

// [SEC-CONTRACT-PDF-HASH] 계약서 Storage 파일 롤백 헬퍼
// storage.rules contracts/ 경로: allow delete: if false → 클라이언트 삭제 불가.
// CF 실패 시 Admin SDK로만 정리 가능. 파일별 실패는 경고만 — 전체 흐름 중단 않음.
async function _cleanupContractFiles(contractId: string): Promise<void> {
  const bkt = admin.storage().bucket();
  for (const p of [
    `contracts/${contractId}/signature_worker.png`,
    `contracts/${contractId}/contract.pdf`,
  ]) {
    try {
      await bkt.file(p).delete();
    } catch (err) {
      console.warn(`⚠️ [K-006] Storage 정리 실패 (고아 파일 주의) — ${p}:`, err);
    }
  }
}

// ═══════════════════════════════════════════════════════════
// [ARCHIVE-CASCADE-PAGINATION] 운영 종료 연쇄 — 끝까지, 다시 해도 같게
// ═══════════════════════════════════════════════════════════

/** 한 번에 읽는 문서 수. */
const ARCHIVE_PAGE = 300;
/**
 * [bundle3 · 읽기 묶음] callableGetMyBusiness 의 handler 본문 — **옮기기만 했다**(본문 한 글자도 바꾸지 않음).
 *   개별 endpoint 와 callableGetReadBundle 이 같은 함수를 부른다(권한·검증·응답이 갈라지지 않게).
 * @param {CallableRequest} request 요청(auth · data 만 쓴다)
 * @return {Promise<unknown>} 기존 endpoint 응답 그대로
 */
// eslint-disable-next-line @typescript-eslint/no-explicit-any
async function srvHandleGetMyBusiness(request: CallableRequest<any>) {
    const authUid = requireAuth(request);

    const callerUid = authUid;

    const snap = await db
      .collection("businesses")
      .where("adminIds", "array-contains", callerUid)
      .orderBy("createdAt", "desc")
      .limit(50)  // 한 관리자가 50개 초과 사업장을 보유하는 경우 없음 (RATE-01 정원제한)
      .get();

    // adminIds/ownerId 제거 — 다른 관리자 UID 노출 방지 (SEC-20)
    const SENSITIVE_FIELDS = new Set(["adminIds", "ownerId"]);

    const businesses: Array<Record<string, unknown>> = [];
    for (const doc of snap.docs) {
      const data = doc.data();
      const safeData: Record<string, unknown> = {id: doc.id};
      for (const [key, value] of Object.entries(data)) {
        if (!SENSITIVE_FIELDS.has(key)) safeData[key] = value;
      }
      businesses.push(safeData);
    }

    return {businesses};
}

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  srvHandleGetMyBusiness,
  srvScheduleNotStarted,
  srvNotStartedOnly,
  ARCHIVE_PREVIEW_MAX,
  ARCHIVE_PREVIEW_BUDGET_MS,
  srvArchiveCommitClass,
  srvRejectPendingByBusinessEnd,
  ARCHIVE_PAGE,
};
