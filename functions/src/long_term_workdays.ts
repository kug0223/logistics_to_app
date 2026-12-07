/**
 * [B1 · 개념 지도 판정 §2 · 2026-12-07] 장기 지원서의 **지나간 근무일 목록** — 홈 미마감 집계와 Queue 날짜 펼치기가 같이 쓴다.
 *
 *   근무일 판정은 `commitment_dates.longTermEligibleOnDay` 하나다(사본 0).
 *     유효 시작일 → 종료일 범위 → 명시 추가근무 → 휴무 → 요일 순.
 *     종료일 없음(NO_END) = 근무일 아님 · 빈 요일 = 명시 추가근무가 없는 날 근무일 아님(NON_WORKDAY).
 *   예전 두 사본(read_bundle/admin_home.ts)은 휴무를 추가근무보다 먼저 봤고, 종료일이 없으면 어제까지 펼쳤다.
 *
 *   의도적 차이(바꾸지 않음): 겹침 판정 `longTermCommitmentOnDay` 는 종료일 없음을 열린 구간으로 본다
 *   (commitment_dates.ts) · 달력 휴무 표시는 휴무일도 '예정' 으로 보인다(앱 isScheduledOnDate).
 *   지원서 상태(lifecycle) gate 는 호출부 쿼리 몫이다.
 *
 * 순수 모듈 — Firestore·admin SDK 를 쓰지 않는다(`node test/b1_long_term_workdays.test.js`).
 */
import {
  addDaysToDayNum,
  longTermCommitmentRange,
  longTermEligibleOnDay,
  longTermEffectiveStartNum,
  weekdayOfDayNum,
} from "./commitment_dates";
import {kstYmdToMs} from "./kst_core";

/** 펼칠 수 있는 최대 날 수(≈10년) — 넘으면 데이터 신뢰 불가로 보고 throw(조용한 과소 집계 금지). */
export const LONG_TERM_UNCLOSED_CAP_DAYS = 3650;

/**
 * KST 달력일 YYYYMMDD → 그 날 KST 00:00 instant(ms).
 * @param {number} dayNum KST YYYYMMDD
 * @return {number} epoch ms
 */
export function kstMidnightMsOfDayNum(dayNum: number): number {
  return kstYmdToMs(Math.floor(dayNum / 10000), Math.floor(dayNum / 100) % 100, dayNum % 100);
}

/**
 * 장기 지원서가 [시작, lastDayNum] 안에서 근무일인 KST 날짜(YYYYMMDD, 오름차순).
 *
 * 시작일을 모르면(날짜 필드 0) 빈 목록 · 종료일을 모르면 빈 목록(NO_END).
 * @param {Record<string, unknown>} appData 지원서 문서
 * @param {number} lastDayNum 포함 상한(보통 어제 KST YYYYMMDD)
 * @param {string} capLabel 상한 초과 오류 머리말(호출부 기존 문구)
 * @return {number[]} 근무일 KST YYYYMMDD
 */
export function longTermWorkDayNumsThrough(
  appData: Record<string, unknown>,
  lastDayNum: number,
  capLabel: string
): number[] {
  const startNum = longTermEffectiveStartNum(appData);
  if (startNum === 0) return [];
  const range = longTermCommitmentRange(appData);
  if (!range.endKnown) return []; // NO_END — 모르는 기간으로 마감 Task 를 만들지 않는다
  const last = Math.min(range.endNum, lastDayNum);
  const out: number[] = [];
  let safety = 0;
  for (let dayNum = startNum; dayNum <= last; dayNum = addDaysToDayNum(dayNum, 1)) {
    if (safety >= LONG_TERM_UNCLOSED_CAP_DAYS) {
      throw new Error(
        `${capLabel} 날짜 범위가 ${LONG_TERM_UNCLOSED_CAP_DAYS}일을 초과합니다. ` +
        `start=${startNum} last=${last}`
      );
    }
    safety++;
    if (longTermEligibleOnDay(appData, dayNum, weekdayOfDayNum(dayNum)).eligible) out.push(dayNum);
  }
  return out;
}
