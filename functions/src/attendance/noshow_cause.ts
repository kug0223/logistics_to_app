/**
 * [P2-귀책 · 판정302 §2-2 · 12-05] 사업주 원인 출근 차단 → 근로자 자동 노쇼에서 분리.
 *
 *   출근 관문(callableCheckIn)이 근로자를 막는 이유 중 **사업주 쪽 원인**이 있으면 그 근무일을
 *   NO_SHOW(0원·벌점) 대신 `NO_SHOW_REVIEW`(사업장 확인 필요 · 급여 미확정 · 벌점 0)로 둔다.
 *     · CONTRACT_MISSING / CONTRACT_EMPLOYER_PENDING — 사업주가 계약을 안 보냈거나 서명 전
 *     · BIZ_NO_COORDS — GPS 출근 사업장에 좌표가 없다
 *     · MANUAL_UNRECORDED — 관리자가 출결을 직접 처리하는 사업장(근로자 self 출근 불가)
 *     · BIZ_CLOSED — 단기 근무 · 근무일이 사업장 운영 종료일 이후(장기는 이미 면제)
 *   근로자 원인(근로자 서명 대기 · GPS 거절/반경 이탈)은 원인 없음 → 기존 NO_SHOW 그대로.
 *   판정 재료(사업장·계약)를 읽지 못하면 UNKNOWN — 호출부는 NO_SHOW 를 쓰지 않고 다음 실행에 맡긴다(모름 → 벌점 없음).
 *   판정 = 출근 관문과 같은 함수(srvContractConsentState) · 같은 attendanceType 규칙. 과거 NO_SHOW 소급 정정 0.
 */
import {srvContractConsentState} from "./checkin_self";
import {db} from "../common/firebase";
import {srvKstDateNum} from "../common/kst";

export const ATTENDANCE_STATUS_NO_SHOW_REVIEW = "NO_SHOW_REVIEW";

export type NoShowEmployerCause =
  "CONTRACT_MISSING" | "CONTRACT_EMPLOYER_PENDING" | "BIZ_NO_COORDS" | "MANUAL_UNRECORDED" | "BIZ_CLOSED";

export interface NoShowCauseInput {
  kind: "short" | "long_term";
  /** 근무일 KST 날짜 번호(yyyymmdd) */
  dayNum: number;
  /** 사업장 문서(없으면 null) */
  biz: Record<string, unknown> | null;
  /** srvContractConsentState 의 reason(완료면 CONTRACT_COMPLETED) */
  contractReason: string;
}

/**
 * 순수 판정 — 사업주 원인이면 그 원인, 아니면 null. 사업장 문서가 없으면 "UNKNOWN".
 * 순서: 운영 종료 → 계약 → 출결 방식(manual) → 좌표. 앞 원인이 있으면 그것을 기록한다.
 * @param {NoShowCauseInput} i 입력
 * @return {NoShowEmployerCause | null | "UNKNOWN"} 원인
 */
export function srvNoShowEmployerCause(i: NoShowCauseInput): NoShowEmployerCause | null | "UNKNOWN" {
  if (i.biz == null) return "UNKNOWN";
  if (i.kind === "short") {
    const closed = i.biz["deactivatedAt"] as {toDate?: () => Date} | undefined;
    if (closed && typeof closed.toDate === "function" && i.dayNum >= srvKstDateNum(closed.toDate())) return "BIZ_CLOSED";
  }
  if (i.contractReason === "CONTRACT_MISSING" || i.contractReason === "CONTRACT_EMPLOYER_PENDING") {
    return i.contractReason;
  }
  const type = typeof i.biz["attendanceType"] === "string" ? i.biz["attendanceType"] as string : "gps";
  if (type === "manual") return "MANUAL_UNRECORDED";
  if (type === "gps" || type === "both" || type === "beacon") {
    const lat = i.biz["latitude"]; const lng = i.biz["longitude"];
    if (typeof lat !== "number" || typeof lng !== "number" || !isFinite(lat) || !isFinite(lng)) return "BIZ_NO_COORDS";
  }
  return null;
}

/**
 * 판정 재료를 읽어 원인을 낸다(거래 밖 · 읽기 실패 = UNKNOWN).
 * @param {string} applicationId 지원서 id
 * @param {FirebaseFirestore.DocumentData} app 지원서 데이터
 * @param {"short"|"long_term"} kind 근무 종류
 * @param {number} dayNum 근무일 KST 날짜 번호
 * @return {Promise<NoShowEmployerCause | null | "UNKNOWN">} 원인
 */
export async function srvLoadNoShowEmployerCause(
  applicationId: string, app: FirebaseFirestore.DocumentData, kind: "short" | "long_term", dayNum: number,
): Promise<NoShowEmployerCause | null | "UNKNOWN"> {
  const bizId = app["businessId"] as string | undefined;
  const uid = (app["uid"] ?? app["userId"]) as string | undefined;
  if (!bizId || !uid) return "UNKNOWN";
  try {
    const [bizSnap, consent] = await Promise.all([
      db.collection("businesses").doc(bizId).get(),
      srvContractConsentState((q) => q.get(), applicationId, uid, bizId),
    ]);
    // 사업장 문서가 없다(삭제) = 일할 곳이 없다 → 운영 종료와 같은 원인(읽기 실패만 UNKNOWN).
    if (!bizSnap.exists) return "BIZ_CLOSED";
    return srvNoShowEmployerCause({kind, dayNum, biz: bizSnap.data()!, contractReason: consent.reason});
  } catch (_e) {
    return "UNKNOWN";
  }
}
