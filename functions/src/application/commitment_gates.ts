/**
 * [H-M3 · 판정302 §3 · 12-05] 새 약속(좌석을 잡는 전이)의 공통 관문 — 확정·승인 한 벌.
 *
 *   지원 검토 '승인'(callableApproveApplicationForReview)과 '확정'(callableConfirmApplication)은 둘 다
 *   PENDING → CONTRACT_PENDING 으로 좌석을 잡는다. 그런데 계약 준비·급여 기준 확인·마감 검사·급여 기준 고정은
 *   확정에만 있어, 승인 입구로는 계약을 만들 수 없는(출근 불가) 약속이 생겼다.
 *   같은 사건의 규칙이 두 벌이면 다시 갈라진다 — 두 writer 가 이 모듈만 부른다.
 *
 *   적용 범위: 새 약속을 만드는 거래 안에서만. 이미 CONFIRMED/CONTRACT_PENDING 인 약속(멱등 재호출)은
 *   호출부가 이 관문 앞에서 돌려보낸다 — readiness 상실로 기존 약속을 막거나 풀지 않는다.
 */
import {HttpsError} from "firebase-functions/v2/https";
import {
  srvApplicationPolicyOwnership,
  srvBuildAttendancePolicySnapshot,
  txReadinessReader,
} from "./shared";
import {evaluateContractCapability, postingNotReadyMessage} from "../common/business";

/** 오류 문구에 쓰는 행위 이름 */
export type CommitmentVerb = "확정" | "승인";

/**
 * 계약 준비(사업장 승인·계약서 템플릿·사업주 날인) + 이 지원서에 고정된 급여 기준의 확인 여부.
 * 거래 안에서 읽은 사업장 문서로 본다(read-set → 확인과 commit 사이 변경 시 재시도).
 * @param {FirebaseFirestore.Transaction} tx 거래
 * @param {string} businessId 사업장 id
 * @param {FirebaseFirestore.DocumentData | undefined} bizData 거래 안에서 읽은 사업장 데이터
 * @param {FirebaseFirestore.DocumentData} appData 거래 안에서 읽은 지원서 데이터
 * @param {CommitmentVerb} verb 오류 문구 행위
 * @return {Promise<void>} 막히면 throw
 */
export async function srvAssertCommitmentContractReadyInTx(
  tx: FirebaseFirestore.Transaction,
  businessId: string,
  bizData: FirebaseFirestore.DocumentData | undefined,
  appData: FirebaseFirestore.DocumentData,
  verb: CommitmentVerb,
): Promise<void> {
  const blocked = await evaluateContractCapability(businessId, bizData, txReadinessReader(tx));
  if (blocked) {
    throw new HttpsError(
      "failed-precondition",
      "POSTING_NOT_READY:" + blocked + ` 사업장 계약 준비가 완료되지 않아 ${verb}할 수 없습니다.`,
      {reason: blocked},
    );
  }
  const policyReason = srvApplicationPolicyOwnership(appData, bizData);
  if (policyReason) {
    throw new HttpsError(
      "failed-precondition",
      "POSTING_NOT_READY:" + policyReason + " " + postingNotReadyMessage(policyReason),
      {reason: policyReason},
    );
  }
}

/**
 * 좌석이 열린 공고/슬롯인가. 수동 마감(isManualClosed) 공고는 남은 대기 처리를 위해 허용(4I 설계).
 * @param {FirebaseFirestore.DocumentSnapshot | null} toFresh 비슬롯 공고 문서(슬롯 경로면 null)
 * @param {FirebaseFirestore.DocumentSnapshot | null} slotFresh 슬롯 문서(비슬롯 경로면 null)
 * @param {CommitmentVerb} verb 오류 문구 행위
 */
export function srvAssertCommitmentSeatOpen(
  toFresh: FirebaseFirestore.DocumentSnapshot | null,
  slotFresh: FirebaseFirestore.DocumentSnapshot | null,
  verb: CommitmentVerb,
): void {
  if (toFresh?.exists) {
    const d = toFresh.data()!;
    const st = d.status as string | undefined;
    if ((st === "CLOSED" || st === "EXPIRED") && d.isManualClosed !== true) {
      throw new HttpsError("failed-precondition", `만료된 공고에는 ${verb}할 수 없습니다.`);
    }
  }
  if (slotFresh?.exists && slotFresh.data()?.status === "closed") {
    throw new HttpsError("failed-precondition", `마감된 슬롯에는 ${verb}할 수 없습니다.`);
  }
}

/**
 * 약속 시점 근태·급여 기준 고정 필드. 이미 있으면 덮지 않는다 · 사업장 규칙이 없으면 만들지 않는다.
 * @param {FirebaseFirestore.DocumentData} appData 지원서 데이터
 * @param {FirebaseFirestore.DocumentData | undefined} bizData 사업장 데이터
 * @return {Record<string, unknown>} 지원서에 합칠 필드
 */
export function srvCommitmentPolicySnapshotFields(
  appData: FirebaseFirestore.DocumentData,
  bizData: FirebaseFirestore.DocumentData | undefined,
): Record<string, unknown> {
  if (appData["attendancePolicySnapshot"] != null) return {};
  const snap = srvBuildAttendancePolicySnapshot(bizData);
  return snap != null ? {attendancePolicySnapshot: snap} : {};
}
