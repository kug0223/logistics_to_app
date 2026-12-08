// wage/shared.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import * as admin from "firebase-admin";
import {CORRECTION_DOMAIN_PAYROLL, DOC_TYPE_BANKBOOK, srvDocumentVersionsOf} from "../common/documents";

// ═══════════════════════════════════════════════════════════
// [R5-H] 돈을 움직인 기록 — append-only
// ═══════════════════════════════════════════════════════════
//
//   현재 금액은 맞다. 문제는 **어떻게 지금 값이 됐는지**를 복원할 수 없다는
//   것이었다. 이체와 취소가 서로의 흔적을 지우고(취소는 transferDate 를,
//   재이체는 cancelNote 를 delete 한다), 급여 수정은 이전 wageDetail 을
//   통째로 덮어쓰고, 마감 취소는 confirmedBy 를 지워 누가 열었는지조차
//   남지 않았다.
//
//   그래서 상태 필드는 **현재 진실**로 그대로 두고, 사건은 별도로 쌓는다.
//   같은 트랜잭션 안에서 쓰므로 상태가 바뀌지 않으면 사건도 생기지 않는다.
const MONEY_AUDIT_SUB = "money_audit";

type SrvMoneyAuditEventType =
  | "TRANSFERRED"
  | "TRANSFER_CANCELED"
  | "WAGE_ADJUSTED"
  | "WAGE_REOPENED";

/**
 * [R5-H] 돈 사건 하나를 근태 문서 하위에 append 한다.
 *
 *   반드시 상태를 바꾸는 **그 트랜잭션 안에서** 부른다. 그래야 재시도로
 *   아무것도 바뀌지 않았을 때 사건도 생기지 않는다.
 *
 *   계좌번호·예금주·주민번호·신분증 경로는 담지 않는다. 누가 언제 무엇을
 *   어떻게 바꿨는지만 남기면 충분하고, 그 이상은 사본을 늘리는 것이다.
 *
 * @param {admin.firestore.Transaction} tx 상태를 바꾸는 트랜잭션
 * @param {admin.firestore.DocumentReference} attRef 대상 근태 문서
 * @param {object} e 사건 내용
 * @return {void}
 */
function srvWriteMoneyAudit(
  tx: admin.firestore.Transaction,
  attRef: admin.firestore.DocumentReference,
  e: {
    eventType: SrvMoneyAuditEventType;
    businessId: string;
    workerId: string;
    actorUid: string;
    beforeWageStatus?: string | null;
    afterWageStatus?: string | null;
    beforeFinalWage?: number | null;
    afterFinalWage?: number | null;
    reason?: string | null;
    changed?: Record<string, {before: unknown; after: unknown}>;
  }
): void {
  const row: Record<string, unknown> = {
    attendanceId: attRef.id,
    eventType: e.eventType,
    businessId: e.businessId,
    workerId: e.workerId,
    actorUid: e.actorUid,
    // 서버 시각만 쓴다 — 클라이언트 시계는 근거가 되지 못한다.
    createdAt: admin.firestore.FieldValue.serverTimestamp(),
  };
  if (e.beforeWageStatus !== undefined) {
    row.beforeWageStatus = e.beforeWageStatus;
  }
  if (e.afterWageStatus !== undefined) row.afterWageStatus = e.afterWageStatus;
  if (e.beforeFinalWage !== undefined) row.beforeFinalWage = e.beforeFinalWage;
  if (e.afterFinalWage !== undefined) row.afterFinalWage = e.afterFinalWage;
  if (e.reason !== undefined && e.reason !== null) row.reason = e.reason;
  if (e.changed && Object.keys(e.changed).length > 0) row.changed = e.changed;
  // 새 문서다 — 기존 사건을 덮어쓰지 않는다.
  tx.set(attRef.collection(MONEY_AUDIT_SUB).doc(), row);
}

/**
 * [§9] 같은 사업장·근로자·현재 버전에 대해 요청은 하나다.
 *
 *   버전을 id에 넣는 이유: 근로자가 계좌를 바꾸면 그것은 **다른 문제**다.
 *   옛 요청은 그대로 닫히고 새 요청이 생겨야 한다. 버전이 같으면
 *   급여를 몇 번 확정하든 같은 문서에 멱등하게 쓰인다.
 *
 * @param {string} businessId 사업장
 * @param {string} workerUid 근로자
 * @param {number} accV 계좌 버전
 * @param {number} bbV 통장사본 버전
 * @return {string} 결정적 문서 id
 */
function srvPayrollCorrectionId(
  businessId: string, workerUid: string, accV: number, bbV: number
): string {
  return `${businessId}_${workerUid}_${DOC_TYPE_BANKBOOK}` +
    `_${CORRECTION_DOMAIN_PAYROLL}_a${accV}b${bbV}`;
}

// ═══════════════════════════════════════════════════════════
// [PII-DOC-R0.2] 이체 차단 사유 — 한 벌의 어휘
//
//   R0.1에서 Excel은 스냅샷만 보도록 고쳤지만 이 CF의 legacy 분기는
//   그대로 통과시키고 있었다. 그래서 같은 급여 건에 대해
//
//     Export         = NOT READY
//     Transfer       = ALLOWED
//
//   두 개의 답이 남았다. 돈이 나가는 쪽이 느슨한 쪽이었다.
//
//   사유 문자열은 클라이언트 `TransferBlockReason` enum의 이름과 **같다**.
//   같은 사실을 두 언어가 다른 단어로 부르면, 화면이 서버의 거절을
//   "알 수 없는 오류"로 번역하게 된다.
// ═══════════════════════════════════════════════════════════

/** 지급 계좌 스냅샷이 없어 이체할 수 없는 사유. 이체 가능하면 null. */
const XFER_REVIEW_REQUIRED = "reviewRequired";
const XFER_LEGACY_NO_SNAPSHOT = "legacyNoSnapshot";
const XFER_NO_ACCOUNT_SNAPSHOT = "noAccountSnapshot";
// [PII-DOC-R1.6] 확정 뒤 계좌가 바뀌었다 — 옛 계좌로 조용히 보내지 않는다.
const XFER_STALE_PAYMENT_SNAPSHOT = "stalePaymentSnapshot";
// 스냅샷은 있으나 어느 계좌를 근거로 만들었는지 기록이 없다(R1.6 이전 확정).
const XFER_SNAPSHOT_PROVENANCE_UNKNOWN = "snapshotProvenanceUnknown";

/**
 * [PII-DOC-R1.6 §17] 이 스냅샷이 **지금도** 근로자의 계좌를 가리키는가.
 *
 *   돈이 나가는 계좌는 여전히 attendance 스냅샷이다. 현재 User 계좌를
 *   이체 원본으로 쓰지 않는다. 여기서 현재 값을 읽는 것은 오직
 *   "이 스냅샷이 낡았는가"를 판정하기 위해서다.
 *
 *   근거 버전이 없는 건은 낡았는지 알 수 없다. 알 수 없음을 통과로
 *   바꾸지 않는다 — 스냅샷을 새로 붙인 뒤 보낸다.
 *
 * @param {FirebaseFirestore.DocumentData} att attendance 문서
 * @param {FirebaseFirestore.DocumentData | undefined} user 근로자 users 문서
 * @return {string | null} 차단 사유. 최신이면 null.
 */
function srvWageSnapshotStaleReason(
  att: FirebaseFirestore.DocumentData,
  user: FirebaseFirestore.DocumentData | undefined
): string | null {
  const srcAcc =
    att["wageAccountSourceBankAccountVersion"] as number | undefined;
  const srcBb =
    att["wageAccountSourceBankbookDocumentVersion"] as number | undefined;
  if (typeof srcAcc !== "number" || typeof srcBb !== "number") {
    return XFER_SNAPSHOT_PROVENANCE_UNKNOWN;
  }
  const cur = srvDocumentVersionsOf(user ?? {});
  if (srcAcc !== cur.account || srcBb !== cur.bankbook) {
    return XFER_STALE_PAYMENT_SNAPSHOT;
  }
  return null;
}

/**
 * [PII-DOC-R0.2 / INV] 이 급여 건이 지급 가능한 계좌 스냅샷을 갖고 있는가.
 *
 *   TRANSFERABLE IFF canonical wage account snapshot이 존재한다.
 *
 * 판정 순서는 클라이언트 `classifyRecord`와 같다 — 낡은 검토 → legacy →
 * 4필드 불완전. 순서가 다르면 같은 건을 서로 다른 이름으로 부르게 된다.
 *
 * legacy(스냅샷 개념 이전)를 현재 User 계좌로 메우지 않는다. 그건
 * "확정 시점 계좌"가 아니라 "지금 계좌"이고, 확정 이후 바뀌었을 수 있다.
 *
 * @param {FirebaseFirestore.DocumentData} data attendance 문서 데이터
 * @return {string | null} 차단 사유. 이체 가능하면 null.
 */
function srvWageAccountBlockReason(
  data: FirebaseFirestore.DocumentData
): string | null {
  if (data["wageAccountReviewRequired"] === true) return XFER_REVIEW_REQUIRED;
  if (data["wageAccountSnapshotVersion"] !== 1) return XFER_LEGACY_NO_SNAPSHOT;
  if (!data["wageAccountBankName"] ||
      !data["wageAccountNumberEncrypted"] ||
      !data["wageAccountHolder"] ||
      !data["wageAccountSnapshotAt"]) {
    return XFER_NO_ACCOUNT_SNAPSHOT;
  }
  return null;
}

/**
 * [LABOR1 · 대표 12-08 '세전·세후 둘 다'] 한 근태의 세전 — 앱 AttendanceModel.settledGross 와 같은 원천(wageDetail.totalAmount).
 *   숫자로 있을 때만 값이다. 없으면 null — 실수령(finalWage)으로 세전을 만들지 않는다.
 * @param {Record<string, unknown>} d attendance 문서 데이터
 * @return {number|null} 세전 또는 모름
 */
function srvSettledGrossOf(d: Record<string, unknown>): number | null {
  const wd = d["wageDetail"];
  if (!wd || typeof wd !== "object") return null;
  const t = (wd as Record<string, unknown>)["totalAmount"];
  return typeof t === "number" && Number.isFinite(t) ? Math.trunc(t) : null;
}

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  srvWriteMoneyAudit,
  srvPayrollCorrectionId,
  XFER_STALE_PAYMENT_SNAPSHOT,
  XFER_SNAPSHOT_PROVENANCE_UNKNOWN,
  srvWageSnapshotStaleReason,
  srvWageAccountBlockReason,
  srvSettledGrossOf,
};
