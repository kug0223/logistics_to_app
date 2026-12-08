// wage/wage_confirm.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {onDocumentUpdated} from "firebase-functions/v2/firestore";
import {Timestamp} from "firebase-admin/firestore";
import * as admin from "firebase-admin";
import {srvDeletionBarrierExistsInTx} from "../common/callable";
import {
  CORRECTION_DOMAIN_PAYROLL,
  CORRECTION_LIVE,
  CORRECTION_OPEN,
  DOC_CORRECTION_COL,
  DOC_TYPE_BANKBOOK,
} from "../common/documents";
import {srvAckPermanentTriggerError, srvEventDocRef} from "../common/errors";
import {db} from "../common/firebase";
import {_sendReviewRequestNotification} from "../common/notify";
import {
  BASE_HOURLY_MANUAL,
  PR_BANK_MISMATCH,
  PR_MISSING_BANKBOOK,
  PR_MISSING_BANK_ACCOUNT,
  srvFindFinalizedWorkDocId,
  srvIsActualFinalizedWork,
  srvIsNonPayableZero,
  srvMinWageFromCfg52,
  srvMinWageUnavailableError52,
  srvReadPaySchedule,
  srvResolveBaseHourlyWageMode,
} from "../common/payroll";
import type {SrvPayrollReadiness} from "../common/payroll";
import {srvRestoreReviewEligibility} from "../common/reviews";
import {CONFIRMED_STATUSES} from "../common/statuses";
import {srvPayrollCorrectionId, srvSettledGrossOf} from "./shared";
import {authorizeBusiness} from "../common/guard";
import {kstMonthRangeMs, kstWall} from "../common/kst";

/** 감사에 남길 wageDetail 금액 필드 — 이 목록만 남긴다(스냅샷 복제 금지). */
const MONEY_AUDIT_WAGE_KEYS = [
  "totalAmount", "netWage", "additionalAmount", "deductionAmount",
  "nationalPensionDeduction", "healthInsuranceDeduction",
  "ltcInsuranceDeduction", "employmentInsuranceDeduction",
  "incomeTaxDeduction", "retroactiveDeduction",
];

/**
 * [R5-H] 두 wageDetail 사이에서 **금액에 영향을 주는** 변화만 골라낸다.
 *
 * @param {Record<string, unknown>} before 이전 wageDetail
 * @param {Record<string, unknown>} after 이후 wageDetail
 * @return {Record<string, {before: unknown, after: unknown}>} 달라진 항목
 */
function srvMoneyAuditWageDiff(
  before: Record<string, unknown>,
  after: Record<string, unknown>
): Record<string, {before: unknown; after: unknown}> {
  const out: Record<string, {before: unknown; after: unknown}> = {};
  for (const k of MONEY_AUDIT_WAGE_KEYS) {
    const b = before[k] ?? null;
    const a = after[k] ?? null;
    if (Number(b ?? 0) !== Number(a ?? 0)) out[k] = {before: b, after: a};
  }
  return out;
}

/** 근로자가 직접 고칠 수 있는 사유만 보완 요청을 만든다. (§10) */
const PAYROLL_CORRECTION_STATES = [
  PR_MISSING_BANK_ACCOUNT, PR_MISSING_BANKBOOK, PR_BANK_MISMATCH,
];

/**
 * 지급이 막혔고 근로자가 고칠 수 있으면 보완 요청을 연다.
 *
 *   급여 금액은 이미 확정됐다. 이 요청은 **지급을 풀기 위한 것**이지
 *   근무나 임금을 되돌리기 위한 것이 아니다.
 *
 * @param {string} businessId 사업장
 * @param {string} workerUid 근로자
 * @param {SrvPayrollReadiness} pr 판정
 * @param {string} attendanceId 출처 급여 기록
 * @return {Promise<boolean>} 새로 열었으면 true
 */
async function srvEnsurePayrollCorrection(
  businessId: string,
  workerUid: string,
  pr: SrvPayrollReadiness,
  attendanceId: string
): Promise<boolean> {
  if (!PAYROLL_CORRECTION_STATES.includes(pr.state)) return false;
  const reqId = srvPayrollCorrectionId(
    businessId, workerUid, pr.accountVersion, pr.bankbookVersion);
  const ref = db.collection(DOC_CORRECTION_COL).doc(reqId);
  const now = admin.firestore.Timestamp.now();
  return db.runTransaction(async (tx) => {
    const fresh = await tx.get(ref);
    if (fresh.exists) {
      const st = (fresh.get("status") as string | undefined) ?? "";
      if (CORRECTION_LIVE.includes(st)) return false; // 이미 열려 있다
      return false; // 이미 해결된 요청을 다시 열지 않는다
    }
    tx.set(ref, {
      businessId, workerUid,
      documentType: DOC_TYPE_BANKBOOK,
      sourceDomain: CORRECTION_DOMAIN_PAYROLL,
      status: CORRECTION_OPEN,
      // 근로자에게 보여줄 것은 "무엇을 해야 하는가"다.
      payrollReadinessState: pr.state,
      reasonCode: pr.state === PR_BANK_MISMATCH ? "MISMATCH" : "OTHER",
      reasonNote: pr.reason,
      requestedBy: null, // 사람이 아니라 지급 판정이 연 요청이다
      requestedAt: now,
      sourceAttendanceId: attendanceId,
      documentVersionAtRequest: pr.bankbookVersion,
      bankAccountVersionAtRequest: pr.accountVersion,
      resolvedAt: null,
    });
    return true;
  });
}

/**
 * [R7-RER.2 §3B·§4] 리뷰 자격 **보류** — 쓰기가 먼저다.
 *
 *   마감 취소보다 **먼저** 토큰을 보류한다. 순서가 반대면, 근무가 이미
 *   calculated 로 떨어진 뒤 토큰이 아직 살아 있는 구간이 생기고 그 구간의
 *   제출은 막을 근거가 없다. 먼저 보류하면 반대 방향으로만 틀린다 —
 *   아직 자격이 있는데 잠깐 막는 것이고, 그것은 같은 호출의 복구 단계가
 *   되돌린다.
 *
 *   이미 공개된 요청과 양쪽 제출이 끝난 요청은 건드리지 않는다. 제출된
 *   리뷰는 이 Phase 에서 삭제·수정 대상이 아니다(§3D).
 *
 * @param {Set<string>} requestKeys 보류할 review_requests 문서 id 집합
 * @return {Promise<string[]>} 실제로 보류된 문서 id 목록
 */
async function srvSuspendReviewEligibility(
  requestKeys: Set<string>
): Promise<string[]> {
  const suspended: string[] = [];
  for (const key of requestKeys) {
    const ref = db.collection("review_requests").doc(key);
    try {
      const didSuspend = await db.runTransaction(async (tx) => {
        const snap = await tx.get(ref);
        if (!snap.exists) return false;
        const d = snap.data()!;
        if (d.isPublished === true) return false;
        // 양쪽 모두 제출 완료 → 보류할 미제출 권한이 없다.
        if (d.adminStatus === "submitted" && d.workerStatus === "submitted") {
          return false;
        }
        if (d.eligibilitySuspendedAt) return false;
        tx.update(ref, {eligibilitySuspendedAt: Timestamp.now()});
        return true;
      });
      if (didSuspend) suspended.push(key);
    } catch (e) {
      // 보류 실패는 조용히 넘기지 않는다 — 막지 못한 창이 남는다.
      console.error(`[리뷰 자격 보류] 실패 (${key}):`, e);
      throw e;
    }
  }
  return suspended;
}

/**
 * [R7-RER.2A §2] 사후 **재집계** — 풀기만 하지 않고, 필요하면 세운다.
 *
 *   사전 보류는 **쓸 토큰이 있을 때만** 유효하다. 그 달에 리뷰 요청이 아직
 *   없으면 세울 곳이 없고, 그 틈에 지연된 `onWageConfirmed` 가 도착해 토큰을
 *   새로 만들면 보류 표시가 없는 **활성 토큰**이 남는다. 사후 단계가 보류를
 *   풀기만 하면 그 토큰은 영원히 활성이다 — 근거가 된 근무는 이미 취소됐는데도.
 *
 *   그래서 사후 단계는 "다시 센 결과를 상태에 맞춘다":
 *     확정 근무가 남아 있으면 → 보류 해제(근거 문서를 tx 안에서 재확인)
 *     하나도 없으면         → 보류
 *
 *   이것이 성립하는 이유는 **직렬화**다. 토큰을 만드는 transaction 은
 *   `attendance/{id}` 를 읽고, 마감 취소 transaction 은 같은 문서를 쓴다.
 *     · 생성이 먼저 커밋 → 취소 루프가 끝나기 전에 토큰이 존재하므로
 *       루프 **뒤**에 도는 이 재집계가 반드시 그것을 본다.
 *     · 취소가 먼저 커밋 → 생성 transaction 의 재확인이 calculated 를 보고
 *       토큰을 만들지 않는다.
 *   어느 순서든 근거 없는 활성 토큰은 남지 않는다.
 *
 * @param {string} requestKey review_requests 문서 id
 * @param {string} businessId 사업장 ID
 * @param {string} workerId 근로자 uid
 * @param {string} yearMonth "YYYY-MM"
 * @return {Promise<"restored"|"suspended"|"unchanged">} 수렴한 방향
 */
async function srvReconcileReviewEligibility(
  requestKey: string,
  businessId: string,
  workerId: string,
  yearMonth: string
): Promise<"restored" | "suspended" | "unchanged"> {
  const survivorId = await srvFindFinalizedWorkDocId(
    businessId, workerId, yearMonth);
  if (survivorId) {
    const restored = await srvRestoreReviewEligibility(
      requestKey, survivorId, workerId);
    return restored ? "restored" : "unchanged";
  }
  // 확정 근무가 하나도 없다 — 토큰이 살아 있으면 보류한다.
  const suspended = await srvSuspendReviewEligibility(new Set([requestKey]));
  return suspended.length > 0 ? "suspended" : "unchanged";
}

/**
 * [R7-RER.2 §3B] requestKey 계산 — 생성 쪽과 **같은 식**을 쓴다.
 *
 *   `onWageConfirmed`·`createPendingReviewRequests` 가 쓰는 식은
 *   `${businessId}_${workerId}_${year}_${month}` 이고 연·월은 workDate 의
 *   KST 성분이다. 보류 쪽이 다른 식을 쓰면 엉뚱한 토큰을 막는다.
 *
 * @param {string} businessId 사업장 ID
 * @param {string} workerId 근로자 uid
 * @param {Date} workDate 근무일
 * @return {{requestKey: string, yearMonth: string}} 토큰 id 와 "YYYY-MM"
 */
function srvReviewRequestKeyOf(
  businessId: string,
  workerId: string,
  workDate: Date
): {requestKey: string; yearMonth: string} {
  const {year, month} = kstWall(workDate.getTime());
  return {
    requestKey: `${businessId}_${workerId}_${year}_${month}`,
    yearMonth: `${year}-${String(month).padStart(2, "0")}`,
  };
}

// ═══════════════════════════════════════════════════════════
// 💰 임금 확정 시 리뷰 요청 자동 생성
// ═══════════════════════════════════════════════════════════

/**
 * attendance.wageStatus가 'confirmed'로 변경될 때 review_requests 자동 생성
 * 자정 CF를 기다리지 않고 마감 처리 즉시 미작성 탭에 노출
 */
export const onWageConfirmed = onDocumentUpdated(
  {document: "attendance/{attendanceId}", region: "asia-northeast3"},
  async (event) => {
    const before = event.data?.before.data();
    const after = event.data?.after.data();
    if (!before || !after) return;
    // [N2 · D296-FCM-01] 근태 ref·id 는 이벤트 본문에서(비 ASCII 근태 id 안전).
    const wcAttRef = srvEventDocRef([event.data?.after, event.data?.before],
      `attendance/${event.params.attendanceId}`, "임금 확정", event.params.attendanceId);

    // wageStatus가 confirmed로 최초 변경될 때만 처리
    if (
      before.wageStatus === "confirmed" ||
      after.wageStatus !== "confirmed"
    ) return;

    // [M2-FIX] absent/NO_SHOW는 실제 근무 없음 — 리뷰 요청 생성 불필요
    // processAutoAbsent·callableBatchSetNoShow 모두 wageStatus:"confirmed"를
    // 함께 설정하므로 이 트리거가 발화한다
    // [SYSTEM-INTEGRATION-R0.2] 제외 목록을 여기서 따로 세지 않는다 —
    //   scheduler와 **같은** canonical 판정을 쓴다. 이 시점의 wageStatus는
    //   위에서 confirmed로 확인됐으므로 status만 남는 변수다.
    if (!srvIsActualFinalizedWork(after.status, after.wageStatus)) return;

    const applicationId = after.applicationId as string | undefined;
    if (!applicationId) return;

    const appDoc = await db.collection("applications").doc(applicationId).get();
    if (!appDoc.exists) return;

    const app = appDoc.data()!;
    // [특이사항] 급여 확정 후 지원서가 취소/거절된 극히 드문 경쟁 조건에서
    // 무효한 review_request가 생성되지 않도록 상태 검증.
    if (!CONFIRMED_STATUSES.includes(app.status as string)) {
      console.log(
        `ℹ️ [임금 확정] 지원서 상태 불일치 — review_request 생성 스킵 (id=${applicationId}, status=${app.status})`
      );
      return;
    }
    const workerId = app.uid as string | undefined;
    const businessId = app.businessId as string | undefined;
    if (!workerId || !businessId) return;

    // [BUG-ATT-12 수정] workDate 누락 시 new Date() 폴백 → 서버 UTC 기준으로 잘못된 월에 review_request 생성.
    // 없으면 건너뛴다 — attendance에 workDate 없는 케이스는 데이터 무결성 문제이므로 스킵이 맞음.
    const workDate = (after.workDate as Timestamp | undefined)?.toDate();
    if (!workDate) {
      console.error(`[임금 확정] workDate 없음 → 리뷰 요청 생성 스킵: ${wcAttRef.id}`);
      return;
    }
    const {year, month} = kstWall(workDate.getTime());

    const requestKey = `${businessId}_${workerId}_${year}_${month}`;
    const requestRef = db.collection("review_requests").doc(requestKey);

    const deadline = new Date(workDate);
    deadline.setDate(deadline.getDate() + 14);

    // workerName 보완
    let workerName3 = (app.applicantName as string | undefined) ?? "";
    if (!workerName3 && workerId) {
      const userDoc3 = await db.collection("users").doc(workerId).get();
      workerName3 = userDoc3.exists ? ((userDoc3.data() as any)?.name ?? "근무자") : "근무자";
    }
    if (!workerName3) workerName3 = "근무자";

    try {
      // [R7-P4.4E.11C.0C.0a.4.2 §39·§42·§43·§44] **늦게 오는 급여 사건**이
      //   가장 위험한 경로다. 근로자는 미이체 급여를 남긴 채 탈퇴할 수 있고
      //   (탈퇴 blocker 에서 warning 이지 hardBlock 이 아니다), 그 뒤 관리자가
      //   급여를 확정하면 이 트리거가 돈다. 그때 `workerId` 를 그대로 담은
      //   리뷰 요청을 만들면 지울 주인이 없다 — `accountStatus` 는 user 문서와
      //   함께 사라졌으므로 **살아남는 tombstone** 이 canonical source 다.
      //
      //   barrier read 와 create 가 같은 transaction 안이다(§6·§44).
      const skippedByBarrier = await db.runTransaction(async (tx) => {
        if (await srvDeletionBarrierExistsInTx(tx, workerId)) return true;
        // [R7-RER.2 §4] 근거를 transaction 안에서 다시 읽는다.
        //
        //   이 트리거는 event 가 들고 온 "confirmed" 를 근거로 요청을
        //   만든다. 그런데 event 는 과거의 사실이고, 그 사이에 관리자가
        //   마감을 취소했을 수 있다. 마감 취소는 **먼저** 보류를 세우지만,
        //   아직 요청이 없던 달에는 세울 토큰이 없다 — 그래서 늦게 도착한
        //   이 트리거가 근거 없는 토큰을 새로 만들 수 있었다.
        //
        //   같은 attendance 문서를 transaction 안에서 읽으면 마감 취소의
        //   문서별 transaction 과 직렬화된다. 취소가 먼저 커밋됐으면
        //   여기서 보고 만들지 않는다. 자격이 돌아오면 scheduler 가 만든다.
        const attSnap = await tx.get(wcAttRef); // [N2 · D296-FCM-01] 본문 ref(비 ASCII id 안전)
        const attNow = attSnap.exists ? attSnap.data()! : null;
        if (!attNow ||
            !srvIsActualFinalizedWork(attNow.status, attNow.wageStatus)) {
          return true;
        }
        tx.create(requestRef, {
          requestKey,
          businessId,
          businessName: app.businessName ?? "",
          workerId,
          workerName: workerName3,
          reviewYear: year,
          reviewMonth: month,
          deadline: Timestamp.fromDate(deadline),
          adminStatus: "pending",
          workerStatus: "pending",
          adminReviewId: null,
          workerReviewId: null,
          isPublished: false,
          publishedAt: null,
          createdAt: Timestamp.now(),
        });
        return false;
      });
      if (skippedByBarrier) {
        // [§7] 삭제 중/삭제된 계정 — 재시도하지 않는다. trigger 는 no-op 성공.
        // [R7-RER.2 §4] 또는 그 사이 마감이 취소돼 근거가 사라진 경우.
        console.log(
          "[임금 확정] 탈퇴 barrier 또는 근거 소멸 — 리뷰 요청 생성 생략");
        return;
      }
      await Promise.all([
        _sendReviewRequestNotification(
          businessId, workerName3,
          requestKey, year, month, "admin", businessId
        ),
        _sendReviewRequestNotification(
          workerId, app.businessName ?? "사업장",
          requestKey, year, month, "worker", businessId
        ),
      ]);
      console.log(`✅ [임금 확정] 리뷰 요청 생성: ${requestKey}`);
    } catch (e: any) {
      // [WAGE-1-FIX] AlreadyExists(code 6) 외 오류는 재전파 → CF 런타임 재시도
      //   기존: catch {} 로 모든 오류 소거 → 네트워크 오류도 무시됨
      if ((e as any)?.code !== 6) throw e;
      // 이미 존재 (동일 월 중복 마감 처리 또는 CF 재시도)
      console.log(`  ℹ️ [임금 확정] 리뷰 요청 이미 존재: ${requestKey}`);
      // [R7-RER.2 §3C] 재확정이면 **기존 요청을 되살린다**.
      //
      //   월별 key 는 하나다. 마감 취소로 보류된 요청이 남아 있는데
      //   "이미 존재한다"는 이유로 지나가면, 급여를 다시 확정해도 그 달의
      //   리뷰 기회가 영구히 닫힌다. 새 요청을 만들지 않고 보류만 푼다 —
      //   deadline·제출 상태는 그대로다.
      //
      //   근거는 방금 confirmed 된 이 문서이고, 복구 transaction 이 그것을
      //   다시 읽어 판정한다.
      const restored = await srvRestoreReviewEligibility(
        requestKey, wcAttRef.id, workerId); // [N2 · D296-FCM-01]
      if (restored) {
        console.log(`  ↩️ [임금 확정] 리뷰 자격 보류 해제: ${requestKey}`);
      }
    }
  }
);

/** payroll_summaries 에 한 attendance 가 기여하는 몫. */
type SrvPayrollContribution = {
  count: number; workDays: number; payout: number; notTransferred: number;
  /** [LABOR1] 세전 = wageDetail.totalAmount(숫자로 있을 때만). null = 세전 모름(옛 finalWage-only 기록) — 0 으로 접지 않는다. */
  gross: number | null;
};

const SRV_ZERO_CONTRIBUTION: SrvPayrollContribution =
  {count: 0, workDays: 0, payout: 0, notTransferred: 0, gross: 0};

/**
 * [.6-P1] before/after 를 **같은 식**으로 계산한다.
 *
 *   예전에는 after 만 보고 `if (absent) return` 으로 빠져나갔다. 그래서
 *   지급 대상이던 기록이 결근으로 바뀌면 이전 기여가 summary 에 남았고,
 *   결근 기록이 pending 으로 돌아가면 넣은 적 없는 몫을 빼려 들었다.
 *   양쪽을 같은 식으로 계산해 빼면 두 경우 모두 저절로 맞는다.
 *
 * @param {Record<string, unknown>|undefined} d attendance 문서 데이터
 * @return {SrvPayrollContribution} 기여분. 대상이 아니면 전부 0.
 */
function srvPayrollContribution(
  d: Record<string, unknown> | undefined
): SrvPayrollContribution {
  if (!d) return SRV_ZERO_CONTRIBUTION;
  const ws = d["wageStatus"] as string | undefined;
  if (ws !== "confirmed" && ws !== "transferred") return SRV_ZERO_CONTRIBUTION;
  const status = d["status"] as string | undefined;
  const wage = d["finalWage"] as number | undefined;
  if (srvIsNonPayableZero(status, wage)) return SRV_ZERO_CONTRIBUTION;
  return {
    count: 1,
    workDays: 1,
    payout: wage ?? 0,
    notTransferred: ws === "confirmed" ? 1 : 0,
    gross: srvSettledGrossOf(d),
  };
}

/**
 * attendance.wageStatus 변경 시 payroll_summaries 집계를 트랜잭션으로 갱신.
 * - 루트 문서: totalPayout, confirmedCount, workerCount (집계 필드만)
 * - 서브컬렉션 workers/{userId}: 근무자별 상세 (1MB 문서 한계 회피)
 * - * → confirmed : finalWage 더하기, workDays +1
 * - confirmed → * : finalWage 빼기, workDays -1
 * - confirmed → confirmed (금액 수정) : delta 적용
 */
// [server_300 · 판정298 F298-01] 급여 집계는 **근태 원장의 현재 상태로 다시 센다**(order-independent).
//   예전(delta 모델): 이벤트의 before/after 차이를 summary 에 더했다. 서로 다른 이벤트가 뒤바뀌어 도착하면
//   (calculated→confirmed 인 E1 이 confirmed→transferred 인 E2 보다 늦게 · 또는 E1 일시 실패 뒤 retry) E2 가 summary 를
//   '처음 만드는' 분기에서 after 전체를 넣고, 늦은 E1 이 다른 event.id 라 같은 몫을 한 번 더 더해 90,000→180,000 이 됐다.
//   이제 같은 거래 안에서 그 사업장·그 달(KST)의 지급 대상 근태(wageStatus confirmed|transferred · 0원 노쇼/결근 제외 =
//   srvPayrollContribution)를 query 로 다시 읽어 root 합계와 그 근무자 행을 **절대값**으로 쓴다. 어떤 순서·중복·재시도로
//   와도 원장 상태로 수렴하고, 옛 delta 로 이미 틀어진 summary 도 그 달의 다음 사건에서 바로잡힌다(그 근무자 행 포함).
//   before 와 after 의 달이 다르면(근무일 정정) 두 달을 모두 다시 센다. event.id 표식은 같은 이벤트 재전달의 비용만 줄인다.
//   retry:true(server_299 T3) 유지 — 일시 오류는 재전파, 영구 오류는 trigger_failures 에 남기고 ACK.
//   비용: 사건 1건마다 그 달 지급 대상 근태 수만큼 읽는다(색인 businessId+wageStatus+workDate).
// [판정298 정정] 급여 집계 재계산 callable 은 있다 — callableRepairPayrollSummaries(관리자 화면 '복원' 분기).
type SrvPayrollMonthKey = {businessId: string; year: number; month: number; yearMonth: string; summaryId: string};
function srvPayrollMonthKeyOf(d: Record<string, unknown> | undefined): SrvPayrollMonthKey | null {
  const businessId = d?.["businessId"];
  const raw = d?.["workDate"] as Timestamp | undefined;
  if (typeof businessId !== "string" || businessId.length === 0 || businessId.includes("/")) return null;
  if (!raw || typeof (raw as {toMillis?: unknown}).toMillis !== "function") return null;
  const {year, month} = kstWall(raw.toMillis());
  const yearMonth = `${year}-${String(month).padStart(2, "0")}`;
  return {businessId, year, month, yearMonth, summaryId: `${businessId}_${yearMonth}`};
}
// 한 사업장·한 달 summary 를 원장에서 다시 센다(거래 읽기 단계). 돌려준 apply() 가 쓰기 단계다 — 거래는 읽기를 모두
//   마친 뒤에만 쓸 수 있어서, 여러 달을 다룰 때 모든 달을 먼저 읽고 나중에 쓴다.
//   focusUserIds 의 근무자 행도 절대값으로 쓴다(0 이면 삭제). root 가 없고 지급 대상도 0 이면 아무것도 만들지 않는다.
async function srvReadPayrollMonthInTx(
  tx: FirebaseFirestore.Transaction, k: SrvPayrollMonthKey, focusUserIds: string[],
  nameOf: (uid: string) => string, now: Timestamp
): Promise<{totalPayout: number; confirmedCount: number; apply: () => void}> {
  const {startMs, endMs} = kstMonthRangeMs(k.year, k.month);
  const summaryRef = db.collection("payroll_summaries").doc(k.summaryId);
  const ledger = await tx.get(db.collection("attendance")
    .where("businessId", "==", k.businessId)
    .where("wageStatus", "in", ["confirmed", "transferred"])
    .where("workDate", ">=", Timestamp.fromMillis(startMs))
    .where("workDate", "<", Timestamp.fromMillis(endMs)));
  const summarySnap = await tx.get(summaryRef);
  const workerSnaps = await Promise.all(focusUserIds.map((u) => tx.get(summaryRef.collection("workers").doc(u))));
  let totalPayout = 0; let confirmedCount = 0; let notTransferredCount = 0;
  // [LABOR1] 세전 합(알려진 것만) + 세전 모름 건수 — 모름을 0 으로 숨기지 않는다. totalPayout 등 기존 필드는 그대로.
  let totalGross = 0; let grossMissingCount = 0;
  const byWorker = new Map<string, {payout: number; days: number; gross: number; grossMissing: number}>();
  for (const d of ledger.docs) {
    const c = srvPayrollContribution(d.data());
    if (c.count === 0) continue;
    totalPayout += c.payout; confirmedCount += c.count; notTransferredCount += c.notTransferred;
    if (c.gross === null) grossMissingCount += c.count; else totalGross += c.gross;
    const uid = d.get("userId");
    if (typeof uid !== "string" || uid.length === 0) continue;
    const w = byWorker.get(uid) ?? {payout: 0, days: 0, gross: 0, grossMissing: 0};
    w.payout += c.payout; w.days += c.workDays;
    if (c.gross === null) w.grossMissing += c.count; else w.gross += c.gross;
    byWorker.set(uid, w);
  }
  const apply = (): void => {
    if (!summarySnap.exists && confirmedCount === 0) return;
    tx.set(summaryRef, {
      businessId: k.businessId, yearMonth: k.yearMonth, year: k.year, month: k.month,
      totalPayout, confirmedCount, workerCount: byWorker.size, notTransferredCount,
      totalGross, grossMissingCount,
      ...(summarySnap.exists ? {} : {createdAt: now}), updatedAt: now,
    }, {merge: true});
    focusUserIds.forEach((uid, i) => {
      const ref = summaryRef.collection("workers").doc(uid);
      const w = byWorker.get(uid);
      if (!w || w.days <= 0) {
        if (workerSnaps[i].exists) tx.delete(ref);
        return;
      }
      const prevName = (workerSnaps[i].data()?.name as string | undefined) ?? "";
      tx.set(ref, {name: nameOf(uid) || prevName, totalPayout: w.payout, workDays: w.days,
        totalGross: w.gross, grossMissingCount: w.grossMissing, updatedAt: now});
    });
  };
  return {totalPayout, confirmedCount, apply};
}
export const onAttendanceWageChanged = onDocumentUpdated(
  {document: "attendance/{attendanceId}", region: "asia-northeast3", retry: true},
  async (event) => {
    // [M-003] 같은 이벤트 재전달 비용 절감 — "payroll_" 접두로 onAttendanceWageStatusChanged 표식과 분리.
    //   (정확성은 표식이 아니라 원장 재집계가 보장한다 — 다른 event.id 의 뒤바뀐 도착도 수렴한다.)
    const eventId = event.id;
    const processedRef = db.collection("_processedWageEvents").doc(`payroll_${eventId}`);

    const before = event.data?.before.data();
    const after = event.data?.after.data();
    if (!before || !after) return;

    // [.6-P1] confirmed + transferred 모두 집계 대상이고, 노쇼·결근 0원은 양쪽 모두에서 빠진다(같은 식).
    const cBefore = srvPayrollContribution(before);
    const cAfter = srvPayrollContribution(after);
    // 둘 다 기여가 없으면 바꿀 것이 없다 — 노쇼 0원끼리의 전이도 여기서 끝난다.
    if (cBefore.count === 0 && cAfter.count === 0) return;

    const userId = (after.userId ?? before.userId) as string | undefined;
    if (!userId) return;
    // 영향을 받는 달: 기여가 있던 쪽(before)·있는 쪽(after). 근무일·사업장 정정이면 둘이 다르다.
    const keys = new Map<string, SrvPayrollMonthKey>();
    for (const [d, c] of [[before, cBefore], [after, cAfter]] as const) {
      if (c.count === 0) continue;
      const k = srvPayrollMonthKeyOf(d);
      if (k) keys.set(k.summaryId, k);
    }
    if (keys.size === 0) {
      console.warn(`[onAttendanceWageChanged] businessId/workDate 없음 — 월별 집계 생략 docId=${event.params.attendanceId}`);
      return;
    }

    // 근무자 이름 조회 (트랜잭션 외부)
    let workerName = "";
    try {
      const userDoc = await db.collection("users").doc(userId).get();
      if (userDoc.exists) workerName = (userDoc.data()?.name as string) ?? "";
    } catch (e) {
      console.warn(`[onAttendanceWageChanged] 근무자 이름 조회 실패 (빈 문자열 유지) userId=${userId}:`, e);
    }

    const results: string[] = [];
    try {
      await db.runTransaction(async (tx) => {
        results.length = 0;
        const processedSnap = await tx.get(processedRef);
        if (processedSnap.exists) {
          console.log(`ℹ️ [급여집계] 이미 처리된 이벤트 스킵: ${eventId}`);
          return;
        }
        const now = Timestamp.now();
        const months = [];
        for (const k of keys.values()) {
          const r = await srvReadPayrollMonthInTx(tx, k, [userId], () => workerName, now);
          months.push(r);
          results.push(`${k.summaryId}=${r.totalPayout}원/${r.confirmedCount}건`);
        }
        months.forEach((m) => m.apply());
        // 처리 완료 표시 — TTL 정책으로 30일 후 자동 삭제 권장
        tx.set(processedRef, {processedAt: now, attendanceId: event.params.attendanceId});
      });
    } catch (e) {
      await srvAckPermanentTriggerError("onAttendanceWageChanged", `${event.params.attendanceId}__${eventId}`, e,
        {attendanceId: event.params.attendanceId, summaryIds: [...keys.keys()], eventId,
          recovery: "payroll_summaries 재집계(해당 사업장·월 · 같은 달 다음 사건 또는 callableRepairPayrollSummaries)"});
      return;
    }

    console.log(`✅ [급여 summary] 원장 재집계 ${results.join(" · ")}`);
  }
);

/**
 * [L57 · J05] 급여 확정 호출자 권한 — 대상 근태 사업장과의 관계 + canManageWage(authorizeBusiness).
 *   역할 이름으로 경로를 가르지 않는다: 다른 사업장 소유자(BUSINESS_ADMIN)가 이 사업장 하위 관리자면 플래그를 본다 ·
 *   두 배정 필드 + 현재 멤버 행 · 계정 상태.
 *   **던지지 않는다** — 읽기 오류·인가 거절을 결과로 담아, 호출자가 예전 자리(지원서·지급일정 판정 뒤)에서 던진다.
 * @param {string} callerUid 호출자
 * @param {string} businessId2 대상 근태의 사업장
 * @return {Promise<{authorized: boolean, error: unknown}>} 판정
 */
async function srvWageCallerAuthorization(
  callerUid: string, businessId2: string
): Promise<{authorized: boolean; error: unknown}> {
  try {
    await authorizeBusiness(callerUid, businessId2, {perm: "canManageWage"});
    return {authorized: true, error: null};
  } catch (e) {
    return {authorized: false, error: e};
  }
}

/** [R6.3] 근로자가 수락한 지급일정. 어디서 온 값인지 감추지 않는다. */
type SrvPromisedPaySchedule = {
  payScheduleType: string | undefined;
  payScheduleDay: number | undefined;
  payScheduleTime: string | undefined;
  /** APPLICATION | CONTRACT | CLIENT | NONE */
  source: string;
};

/**
 * [BLOCKER-R62-PAYSCHEDULE-LIVE-LEAKAGE] 지급일정의 약속 권위.
 *
 *   공고의 현재 조건은 **앞으로 뽑을 사람**에 대한 사실이고, 이미 수락한
 *   사람의 지급일정은 **그때 고정된 사실**이다. 그런데 급여 계산이 매번
 *   현재 슬롯 workDetail 을 다시 읽었다(클라이언트가 읽어 payload 로 전달).
 *   확정된 근로자가 있는 공고에서 지급일정을 당일→주급으로 바꾸면 이미
 *   일한 사람의 지급일까지 따라 바뀌는 구조였다.
 *
 *   우선순위는 compensation snapshot 과 같다:
 *     Application 약속 → Contract 스냅샷 → 클라이언트(레거시) → 없음
 *
 *   레거시는 두 단계로 받는다. 이 패치 이전 지원서에는 약속이 없지만,
 *   계약까지 간 근무는 계약서 스냅샷이 그 시점의 조건을 갖고 있다.
 *   둘 다 없으면 현재 공고로 덮지 않고 "없음"으로 둔다 — 기존
 *   ConfirmFinalWage PREVALIDATE 가 그것을 큰 소리로 막는다.
 *
 * @param {FirebaseFirestore.DocumentData | null} appData 지원서
 * @param {string | undefined} applicationId 지원서 ID (계약 조회용)
 * @param {Record<string, unknown>} clientFallback 클라이언트 전달값(레거시)
 * @return {Promise<SrvPromisedPaySchedule>} 판정 결과
 */
async function srvResolvePromisedPaySchedule(
  appData: FirebaseFirestore.DocumentData | null,
  applicationId: string | undefined,
  clientFallback: Record<string, unknown>
): Promise<SrvPromisedPaySchedule> {
  const mk = (r: {t: string; d: number | undefined; tm: string | undefined},
    source: string): SrvPromisedPaySchedule =>
    ({payScheduleType: r.t, payScheduleDay: r.d, payScheduleTime: r.tm, source});

  const fromApp = srvReadPaySchedule(
    appData as Record<string, unknown> | null);
  if (fromApp) return mk(fromApp, "APPLICATION");

  if (applicationId) {
    try {
      const con = await db.collection("employment_contracts")
        .where("applicationId", "==", applicationId).limit(1).get();
      if (!con.empty) {
        const fromCon = srvReadPaySchedule(
          con.docs[0].data()["snapshot"] as Record<string, unknown>);
        if (fromCon) return mk(fromCon, "CONTRACT");
      }
    } catch (e) {
      console.warn("[paySchedule] 계약 스냅샷 조회 실패:", e);
    }
  }

  const fromClient = srvReadPaySchedule(clientFallback);
  if (fromClient) return mk(fromClient, "CLIENT");

  return {
    payScheduleType: undefined, payScheduleDay: undefined,
    payScheduleTime: undefined, source: "NONE",
  };
}

/** [R6.4] 승인된 변경까지 반영한 실효 지급일정. */
type SrvEffectivePaySchedule = {
  payScheduleType: string | undefined;
  payScheduleDay: number | undefined;
  payScheduleTime: string | undefined;
  /** APPLICATION | CONTRACT | CLIENT | NONE | AMENDMENT */
  source: string;
  amended: boolean;
  amendmentId: string | null;
  amendmentEffectiveFrom: string | null;
};

async function srvResolveEffectivePaySchedule(
  promise: SrvPromisedPaySchedule,
  applicationId: string | undefined,
  workDateKst: string
): Promise<SrvEffectivePaySchedule> {
  const base: SrvEffectivePaySchedule = {
    ...promise, amended: false, amendmentId: null, amendmentEffectiveFrom: null,
  };
  // srv-common-ok: 조회 키 형식만 본다(그 문자열로 변경 요청을 찾는다 · 없는 날짜는 찾을 것이 없다)
  const DATE_RE = /^\d{4}-\d{2}-\d{2}$/;
  if (!applicationId || !DATE_RE.test(workDateKst)) return base;
  try {
    // [F296-56b CH5] 효력은 지원서의 사업장·근로자와 같은 요청만 — 이미 만들어진 어긋난 APPROVED 문서는 무시한다.
    //   지원서를 모르면(없음·읽기 실패) 변경을 적용하지 않는다(원래 약속).
    if (applicationId.includes("/")) return base;
    const appSnap = await db.collection("applications").doc(applicationId).get();
    if (!appSnap.exists) return base;
    const appBiz = appSnap.get("businessId");
    const appUid = appSnap.get("uid");
    // status 는 코드에서 거른다 — 복합 인덱스를 새로 요구하지 않는다.
    const snap = await db.collection("payment_change_requests")
      .where("applicationId", "==", applicationId).limit(50).get();
    let best: {ef: string; pAt: number; t: string; d: number | undefined;
      id: string} | null = null;
    for (const doc of snap.docs) {
      const r = doc.data();
      // [§22] REJECTED·PENDING 은 효력이 없다. 모르는 status 도 마찬가지다.
      if (r["status"] !== "APPROVED") continue;
      if (typeof appBiz !== "string" || r["businessId"] !== appBiz ||
          typeof appUid !== "string" || r["workerId"] !== appUid) {
        console.warn(`[paySchedule] 소속이 맞지 않는 승인 변경 무시: req=${doc.id} app=${applicationId}`);
        continue;
      }
      const ef = r["effectiveFrom"];
      if (typeof ef !== "string" || !DATE_RE.test(ef)) continue;
      // 아직 효력이 오지 않은 변경은 이 근무에 적용되지 않는다.
      if (ef > workDateKst) continue;
      const ps = srvReadPaySchedule({
        payScheduleType: r["requestedPayScheduleType"],
        payScheduleDay: r["requestedPayScheduleDay"],
      });
      if (!ps) continue;
      const pAt =
        (r["processedAt"] as admin.firestore.Timestamp | undefined)
          ?.toMillis() ?? 0;
      // [§20] 늦은 effectiveFrom 이 이기고, 같으면 나중에 처리된 것이 이긴다.
      if (!best || ef > best.ef || (ef === best.ef && pAt > best.pAt)) {
        best = {ef, pAt, t: ps.t, d: ps.d, id: doc.id};
      }
    }
    if (best) {
      return {
        payScheduleType: best.t,
        payScheduleDay: best.d,
        // 변경 요청은 지급 시각을 담지 않는다 — 옛 시각을 새 주기에
        // 끌어다 붙이지 않는다. 없는 것은 없는 대로 둔다.
        payScheduleTime: undefined,
        source: "AMENDMENT",
        amended: true,
        amendmentId: best.id,
        amendmentEffectiveFrom: best.ef,
      };
    }
  } catch (e) {
    console.warn("[paySchedule] 승인된 변경 조회 실패:", e);
  }
  return base;
}

/** [R5.3C.1] 서버가 확정한 급여 산정 조건. 클라이언트 payload를 대체한다. */
type SrvPromisedCompensation = {
  wageType: string;
  scheduledBreakMinutes: number | undefined;
  baseHourlyWage: number | undefined;
  baseHourlyWageMode: string;
  nightAllowanceApplied: boolean;
  nightIncluded: boolean;
  taxDeductionType: string;
  /** 약속 스냅샷이 있는 지원서인가. 없으면 레거시라 강제하지 않는다. */
  hasSnapshot: boolean;
};

/**
 * [CROSS-DOMAIN-R5.3C.1] 급여 산정 조건의 **서버 canonical 판정**.
 *
 * 이전에는 금액(`baseWage`)만 서버 권위였다. 나머지 조건 — 급여유형·소정휴게·
 * 통상시급·야간 규칙·공제 방식 — 은 클라이언트가 보낸 값을 그대로 썼다.
 * 그 값들은 실제 지급액을 바꾸므로, 약속이 있는데도 payload가 이기는 상태였다.
 *
 * 이제 Application의 약속이 있으면 그것이 이긴다. Flutter의
 * `WorkDetailHelper.resolve`와 **같은 우선순위**다:
 *   약속 > 공고 현재값, 그리고 AUTO면 통상시급은 비운다(파생).
 *
 * 스냅샷이 없는 레거시 지원서는 복원할 근거가 없으므로 클라이언트 값을
 * 그대로 둔다 — 없는 약속을 지어내지 않는다. 그 경우의 변경 차단은
 * 공고 수정 경로의 legacy lock이 맡는다.
 *
 * @param {FirebaseFirestore.DocumentData|null} appData Application 문서
 * @param {Record<string, unknown>} fallback 클라이언트가 보낸 값(레거시용)
 * @return {SrvPromisedCompensation} 계산에 쓸 조건
 */
function srvResolvePromisedCompensation(
  appData: FirebaseFirestore.DocumentData | null,
  fallback: {
    wageType: string; scheduledBreakMinutes: number | undefined;
    baseHourlyWage: number | undefined; nightAllowanceApplied: boolean;
    nightIncluded: boolean; taxDeductionType: string;
  }
): SrvPromisedCompensation {
  const hasSnapshot =
    typeof appData?.["nightAllowanceApplied"] === "boolean";
  if (!appData || !hasSnapshot) {
    return {
      // 금액·급여유형은 레거시 지원서도 갖고 있다 — 있으면 그것이 약속이다.
      wageType: (appData?.["wageType"] as string | undefined) ?? fallback.wageType,
      scheduledBreakMinutes: fallback.scheduledBreakMinutes,
      baseHourlyWage: fallback.baseHourlyWage,
      baseHourlyWageMode: srvResolveBaseHourlyWageMode(
        appData as Record<string, unknown> | undefined),
      nightAllowanceApplied: fallback.nightAllowanceApplied,
      nightIncluded: fallback.nightIncluded,
      taxDeductionType: fallback.taxDeductionType,
      hasSnapshot: false,
    };
  }
  const mode = srvResolveBaseHourlyWageMode(
    appData as Record<string, unknown>);
  const promisedBhw = appData["baseHourlyWage"];
  return {
    wageType: (appData["wageType"] as string | undefined) ?? fallback.wageType,
    scheduledBreakMinutes:
      typeof appData["breakMinutes"] === "number" ?
        appData["breakMinutes"] as number : fallback.scheduledBreakMinutes,
    // AUTO는 숫자를 갖지 않는다 — 약속된 금액과 현재 근무시간으로 파생한다.
    baseHourlyWage: mode === BASE_HOURLY_MANUAL &&
      typeof promisedBhw === "number" && promisedBhw > 0 ?
      promisedBhw : undefined,
    baseHourlyWageMode: mode,
    nightAllowanceApplied: appData["nightAllowanceApplied"] === true,
    nightIncluded: appData["nightIncluded"] === true,
    taxDeductionType:
      (appData["taxDeductionType"] as string | undefined) ??
      fallback.taxDeductionType,
    hasSnapshot: true,
  };
}

// [12-05 연도별 기준값 · 공용 장치 하나] 급여 확정·정정의 최저임금도 지원·공고와 같은 판정(srvMinWageFromCfg52)을 쓴다.
//   이전: 그 연도 값이 없으면 **가장 최근 연도 값으로 조용히** 계산했고, 깨진 설정값·내장값보다 낮은 설정값도 그대로 썼다.
//   지금: 그 연도 값(설정 > 내장 · 내장보다 낮은 설정은 내장 하한)이 없으면 처리하지 않고 'YYYY년 최저임금 기준' 오류(MIN_WAGE_UNAVAILABLE).
function srvGetMinimumWage(year: number, cfg: FirebaseFirestore.DocumentData): number {
  const r = srvMinWageFromCfg52(year, cfg);
  if (r.wage === null) throw srvMinWageUnavailableError52(year, r.reason);
  return r.wage;
}

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  srvMoneyAuditWageDiff,
  PAYROLL_CORRECTION_STATES,
  srvEnsurePayrollCorrection,
  srvSuspendReviewEligibility,
  srvReconcileReviewEligibility,
  srvReviewRequestKeyOf,
  srvWageCallerAuthorization,
  srvResolvePromisedPaySchedule,
  srvResolveEffectivePaySchedule,
  srvResolvePromisedCompensation,
  srvGetMinimumWage,
};
