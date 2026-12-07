/**
 * [B6 · 개념 지도 판정 §2 · 2026-12-07] 계약해지 요청의 서버 전용 파생 필드 — 순수 계산(외부 import 는 순수 모듈뿐).
 *
 *   application 문서의 필드:
 *     terminationAutoApproveAt : Timestamp | null — PENDING 요청이면 ceilKSTMidnight(r + 72h), 요청이 없으면 null
 *
 *   r = 요청/재요청의 성공한 거래 attempt 안에서 서버가 한 번 취한 접수시각(= terminationRequestedAt 에 같은 값).
 *   ceil 은 이미 KST 00:00:00.000000000 이면 그 자정을 유지하고, 아니면 바로 다음 KST 자정이다(나노초까지 본다).
 *     예) 12/7 10:00 KST 요청 → 12/11 00:00 · 12/7 00:00 정각 요청 → 12/10 00:00 (판정288 · 퇴사와 같은 식).
 *   scheduler 의 기존 후보 쿼리 `terminationRequestedAt <= T − 72h` 는 autoAt <= T 와 동등하다(T = 오늘 KST 자정) —
 *   그래서 후보 쿼리는 그대로 두고(필드 없는 옛 PENDING 누락 0), fresh 거래 재검증만 이 모듈로 한다.
 *   종료효력일 terminationEffectiveDate 와는 별개다(덮어쓰지 않는다).
 *   클라이언트 쓰기 0 — rules 의 applications 클라 update 는 허용 목록(hasOnly)이라 이 필드를 쓸 수 없다.
 */
import {
  ResignTsLike,
  resignAutoApproveAtSeconds,
  resignCycleOf,
} from "./resign_agg";

/** 요청이 없는 상태로 되돌리는 writer(취소·거절·승인·자동 승인·재지원·연장 새 문서)가 같이 쓰는 초기화. */
export const SRV_TERMINATION_DERIVED_RESET = {
  terminationAutoApproveAt: null,
} as const;

/**
 * 해지 요청 자동 승인 경계(UTC epoch 초) = ceilKSTMidnight(r + 72h). 퇴사와 같은 서버 공용식.
 * @param {ResignTsLike} r 접수시각
 * @return {number} KST 자정 epoch 초
 */
export function terminationAutoApproveAtSeconds(r: ResignTsLike): number {
  return resignAutoApproveAtSeconds(r);
}

/** 요청 주기 — 부재/null = 0(기록 도입 전) · 음이 아닌 정수가 아니면 NaN. */
export function terminationCycleOf(v: unknown): number {
  return resignCycleOf(v);
}

function sameTs(a: ResignTsLike, b: ResignTsLike): boolean {
  return a.seconds === b.seconds && a.nanoseconds === b.nanoseconds;
}

export type TerminationAutoCheck =
  | {ok: true; autoAtSeconds: number}
  | {ok: false; reason: string};

/**
 * 스케줄러 fresh 거래 재검증 — 후보(스캔 시점)와 **같은 요청**이고 지금도 자동 승인 기한이 지났는가.
 *
 *   같은 요청 = PENDING · 같은 주기(terminationDecisionCycle) · 같은 접수시각(초·나노초 정확 일치).
 *   due = 저장 필드가 있으면 그 값이 서버 공용식과 같아야 하고(다르면 MISMATCH — 승인 보류),
 *         없으면(필드 도입 전 요청) 같은 r 로 공용식을 계산한다. due <= cutoffSeconds(오늘 KST 자정)일 때만 승인.
 *   후보를 읽은 뒤 취소 → 새 요청 B 로 바뀌었으면 A 의 처리는 무부작용 skip(B 를 A 의 기한으로 조기 승인 0).
 * @param {Record<string, unknown>} cand 후보 스냅샷 데이터
 * @param {Record<string, unknown>} fresh 거래 안 fresh 데이터
 * @param {number} cutoffSeconds 오늘 KST 자정(epoch 초)
 * @param {Function} isTs Timestamp 판정
 * @return {TerminationAutoCheck} 판정
 */
export function terminationAutoApproveCheck(
  cand: Record<string, unknown>,
  fresh: Record<string, unknown>,
  cutoffSeconds: number,
  isTs: (x: unknown) => x is ResignTsLike
): TerminationAutoCheck {
  if (fresh["terminationStatus"] !== "PENDING") return {ok: false, reason: "NOT_PENDING"};
  const c0 = terminationCycleOf(cand["terminationDecisionCycle"]);
  const c1 = terminationCycleOf(fresh["terminationDecisionCycle"]);
  if (Number.isNaN(c0) || Number.isNaN(c1) || c0 !== c1) return {ok: false, reason: "CYCLE_CHANGED"};
  const r0 = cand["terminationRequestedAt"];
  const r1 = fresh["terminationRequestedAt"];
  if (!isTs(r0) || !isTs(r1)) return {ok: false, reason: "REQUESTED_AT_UNKNOWN"};
  if (!sameTs(r0, r1)) return {ok: false, reason: "REQUEST_CHANGED"};
  const expected = terminationAutoApproveAtSeconds(r1);
  const stored = fresh["terminationAutoApproveAt"];
  if (stored !== undefined && stored !== null) {
    if (!isTs(stored) || stored.seconds !== expected || stored.nanoseconds !== 0) {
      return {ok: false, reason: "AUTO_AT_MISMATCH"};
    }
  }
  if (expected > cutoffSeconds) return {ok: false, reason: "NOT_DUE"};
  return {ok: true, autoAtSeconds: expected};
}
