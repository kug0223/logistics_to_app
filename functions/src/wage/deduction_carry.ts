// [12-05 일용 8일 규칙 · 대표 결정] 첫 달 규칙 · 하루 공제 상한 · 다음 근무 이월.
//   명세: records/reports/WAGE_D8_carry_spec_2026-12-05.md
//   근거: 국민건강보험법 제69조(취득월 다음 달부터 부과 · 1일 취득은 그 달) · 국민연금 사업장가입자 안내(같은 원칙)
//         · 쿠팡 실무(전월 입사자 또는 당월 1일 입사자 + 월 8일 · 하루 최대 6만 원 · 넘는 금액은 다음 근무에서 공제).
//   이 파일은 순수 계산만 한다(읽기·쓰기는 호출부 트랜잭션).

/** 하루 공제 상한 기본값(원) — settings/wage_config.dailyDeductionCap 이 없을 때. */
export const SRV_DEFAULT_DAILY_DEDUCTION_CAP = 60000;

/** 남은 이월 조회용 근태 최상위 필드 = deferred − carriedIn (0 이면 두지 않는다). */
export const SRV_CARRY_DELTA_FIELD = "deductionCarryDelta";

/**
 * 설정의 하루 상한 — 양의 정수만 받고, 아니면 기본값.
 * @param {FirebaseFirestore.DocumentData} cfg settings/wage_config
 * @return {number} 원
 */
export function srvDailyDeductionCap(cfg: FirebaseFirestore.DocumentData | undefined): number {
  const v = cfg?.["dailyDeductionCap"];
  return typeof v === "number" && Number.isInteger(v) && v > 0 ? v : SRV_DEFAULT_DAILY_DEDUCTION_CAP;
}

/**
 * R1 첫 달 규칙 — 이 달에 국민연금·건강보험·장기요양을 적용하는가.
 * @param {boolean} hasPriorMonthWork 이 사업장에서 지난달 이전에 급여 계산된 근무가 있다(전월 입사자)
 * @param {boolean} workedOnDay1ThisMonth 이번 달 1일(KST)에 이 사업장 근무가 있다(당월 1일 입사자)
 * @return {boolean} true = 적용(8일째 소급·9일째 이후 공제) · false = 이 달은 고용보험·소득세만
 */
export function srvFourInsuranceAppliesThisMonth(hasPriorMonthWork: boolean, workedOnDay1ThisMonth: boolean): boolean {
  return hasPriorMonthWork || workedOnDay1ThisMonth;
}

export interface SrvCarryResult {
  /** 이 근무에서 실제로 뗀 공제 합(법정 공제 + 받아 온 이월 중 이번에 뗀 몫) */
  collected: number;
  /** 받아 온 이월(전부 기록 — 일부만 떼면 나머지는 deferred 로 다시 넘어간다) */
  carriedIn: number;
  /** 다음 근무로 넘긴 금액 */
  deferred: number;
  /** 실수령 = 세전 − collected (0 원 미만 없음) */
  net: number;
}

/**
 * R2 하루 상한 + 이월.
 *   낼 금액 = 법정 공제 + 받아 온 이월. 실제 공제 = min(낼 금액, 세전, 상한). 못 뗀 금액은 다음 근무로.
 *   받아 온 이월이 음수(앞서 더 뗀 금액 — 취소 뒤 재계산 등)면 낼 금액이 줄어 돌려준다.
 * @param {number} gross 세전
 * @param {number} statutory 그날 법정 공제 합(4대보험·소득세·8일째 소급분)
 * @param {number} carryIn 받아 온 이월
 * @param {number} cap 하루 상한
 * @return {SrvCarryResult} 결과
 */
export function srvApplyCarryAndCap(gross: number, statutory: number, carryIn: number, cap: number): SrvCarryResult {
  const g = Math.max(0, gross);
  const due = statutory + carryIn;
  const limit = Math.min(g, cap);
  const collected = due > limit ? limit : due;
  return {collected, carriedIn: carryIn, deferred: due - collected, net: g - collected};
}
