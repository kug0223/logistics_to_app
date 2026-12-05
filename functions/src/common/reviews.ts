// common/reviews.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import * as admin from "firebase-admin";
import {srvDeletionBarrierExistsInTx} from "./callable";
import {db} from "./firebase";
import {srvIsActualFinalizedWork} from "./payroll";

/**
 * [R7-RER.2 §3C·§4] 리뷰 자격 **복구** — 근거 문서를 transaction 안에서 다시 읽는다.
 *
 *   `attendanceId` 는 "이 달에 확정된 실제 근무"라고 질의가 지목한 문서다.
 *   그 사실을 transaction 안에서 한 번 더 확인한 뒤에만 보류를 푼다.
 *   마감 취소가 같은 문서를 transaction 으로 쓰므로 둘은 직렬화된다.
 *
 *   deadline 은 건드리지 않는다(§3C). 탈퇴 barrier 가 있으면 복구하지 않는다 —
 *   지울 주인이 없는 리뷰 기회를 되살리지 않는다(§4).
 *
 * @param {string} requestKey review_requests 문서 id
 * @param {string} attendanceId 자격 근거 attendance 문서 id
 * @param {string} workerId 근로자 uid (탈퇴 barrier 확인용)
 * @return {Promise<boolean>} 보류가 풀렸으면 true
 */
async function srvRestoreReviewEligibility(
  requestKey: string,
  attendanceId: string,
  workerId: string
): Promise<boolean> {
  const reqRef = db.collection("review_requests").doc(requestKey);
  const attRef = db.collection("attendance").doc(attendanceId);
  try {
    return await db.runTransaction(async (tx) => {
      const reqSnap = await tx.get(reqRef);
      if (!reqSnap.exists) return false;
      if (!reqSnap.data()?.eligibilitySuspendedAt) return false;
      // 근거 재확인 — 이 읽기가 마감 취소와의 직렬화 지점이다.
      const attSnap = await tx.get(attRef);
      if (!attSnap.exists) return false;
      const att = attSnap.data()!;
      if (!srvIsActualFinalizedWork(att.status, att.wageStatus)) return false;
      if (await srvDeletionBarrierExistsInTx(tx, workerId)) return false;
      tx.update(reqRef, {
        eligibilitySuspendedAt: admin.firestore.FieldValue.delete(),
      });
      return true;
    });
  } catch (e) {
    console.error(`[리뷰 자격 복구] 실패 (${requestKey}):`, e);
    return false;
  }
}

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  srvRestoreReviewEligibility,
};
