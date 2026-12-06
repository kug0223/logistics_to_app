import {HttpsError} from "firebase-functions/v2/https";

// [12-06 핵심 흐름 점검] 휴게 내역 검증 — 급여 확정(callableCalculateAndConfirmWage)과 급여 수정(callableUpdateWageDetail)이
//   같은 규칙을 쓴다(예전: 두 파일에 사본 · 기본값·문구가 서로 달랐다). 문구는 관리자 화면에 그대로 보이는 한국어 ·
//   판정은 details.code(BREAK_BREAKDOWN_INVALID · BREAK_EXCEEDS_PRESENCE).

const BREAK_INVALID = "BREAK_BREAKDOWN_INVALID";

const num = (v: unknown): number | undefined => (typeof v === "number" && Number.isFinite(v) ? v : undefined);

/** 적용 휴게 + 추가 휴게 = 총 휴게 · 적용 휴게 ≤ 예정 휴게. 내역 필드가 없으면(구 앱) 검사하지 않는다. */
export function srvAssertBreakBreakdown(d: Record<string, unknown>): void {
  if (d.appliedScheduledBreakMinutes === undefined && d.additionalBreakMinutes === undefined) return;
  const applied = num(d.appliedScheduledBreakMinutes) ?? -1;
  const additional = num(d.additionalBreakMinutes) ?? -1;
  const total = num(d.breakMinutes) ?? 0;
  const scheduled = num(d.scheduledBreakMinutes) ?? total;
  if (applied < 0 || additional < 0) {
    throw new HttpsError("invalid-argument", "휴게시간 값이 올바르지 않아요 · 휴게시간을 다시 입력해 주세요",
      {code: BREAK_INVALID, applied, additional});
  }
  if (applied > scheduled) {
    throw new HttpsError("invalid-argument",
      `적용한 예정 휴게(${applied}분)가 예정 휴게(${scheduled}분)보다 길어요 · 휴게시간을 확인해 주세요`,
      {code: BREAK_INVALID, applied, scheduled});
  }
  if (applied + additional !== total) {
    throw new HttpsError("invalid-argument", "휴게시간 합계가 맞지 않아요 · 다시 계산해 주세요",
      {code: BREAK_INVALID, applied, additional, total});
  }
}

/** 휴게가 실제 근무 체류시간보다 길면 거절. */
export function srvAssertBreakWithinPresence(breakMins: number, presenceMins: number): void {
  if (breakMins > presenceMins) {
    throw new HttpsError("invalid-argument",
      `휴게시간(${breakMins}분)이 실제 근무 시간(${presenceMins}분)보다 길어요 · 휴게시간을 확인해 주세요`,
      {code: "BREAK_EXCEEDS_PRESENCE", breakMins, presenceMins});
  }
}
