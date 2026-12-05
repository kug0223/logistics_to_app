/**
 * [R5-T2 · 2026-12-04] 서버 KST 원시 계산 — 순수 모듈(import 0 · SDK·네트워크 0).
 *
 *   common/kst.ts(장치)는 common 폴더라 루트 순수 모듈(commitment_dates · contract_period · legal_publication ·
 *   resign_agg · wage_day_projection · auth/signup_core · auth/auth_kakao)이 가져오면 도메인 순환(common ↔ 루트)이 된다.
 *   그래서 그 모듈들이 손으로 쓰던 +9h 식을 여기 한 곳에 둔다. 장치 kst.ts 와 같은 값(KST = UTC+9 · 일광절약 없음 ·
 *   UTC 산술만) — functions/test/r5t2_guard_equivalence.test.js 가 표본·경계로 대조한다.
 *   KST_OFFSET_MS · KST_WEEKDAY_KO · kstDateNum · kstWeekdayKo 는 commitment_dates 에 있던 정본을 그대로 옮겼다
 *   (commitment_dates 가 같은 이름으로 다시 내보낸다).
 */

export const KST_OFFSET_MS = 9 * 3600 * 1000;

const KST_DAY_MS = 24 * 3600 * 1000;
const KST_OFFSET_S = 9 * 3600;
const KST_DAY_S = 86400;

export const KST_WEEKDAY_KO = ["일", "월", "화", "수", "목", "금", "토"];

/** 달력일 성분(월 1–12). */
export interface YmdParts {
  year: number;
  month: number;
  day: number;
}

/**
 * KST 달력일을 `YYYYMMDD` 정수로. 비교·저장에 쓰는 canonical 자(尺).
 * @param {Date} d 대상 instant
 * @return {number} KST 달력일 YYYYMMDD
 */
export function kstDateNum(d: Date): number {
  const kst = new Date(d.getTime() + KST_OFFSET_MS);
  return (
    kst.getUTCFullYear() * 10000 +
    (kst.getUTCMonth() + 1) * 100 +
    kst.getUTCDate()
  );
}

/**
 * KST 달력일의 한글 요일.
 * @param {Date} d 대상 instant
 * @return {string} 한글 요일
 */
export function kstWeekdayKo(d: Date): string {
  const kst = new Date(d.getTime() + KST_OFFSET_MS);
  return KST_WEEKDAY_KO[kst.getUTCDay()];
}

/**
 * UTC 달력 성분 — 날짜 산술(Date.UTC 로 만든 자정)용. KST 이동 없음.
 * @param {number} ms epoch ms
 * @return {YmdParts} UTC 연·월·일
 */
export function utcYmdParts(ms: number): YmdParts {
  const d = new Date(ms);
  return {
    year: d.getUTCFullYear(),
    month: d.getUTCMonth() + 1,
    day: d.getUTCDate(),
  };
}

/**
 * UTC 자정 ms → `YYYYMMDD`(KST 이동 없음).
 * @param {number} ms UTC 자정 ms
 * @return {number} 달력일 YYYYMMDD
 */
export function utcDayNum(ms: number): number {
  const d = new Date(ms);
  return d.getUTCFullYear() * 10000 + (d.getUTCMonth() + 1) * 100 +
    d.getUTCDate();
}

/**
 * instant(ms) → KST 달력일 성분.
 * @param {number} ms epoch ms
 * @return {YmdParts} KST 연·월·일
 */
export function kstYmdParts(ms: number): YmdParts {
  return utcYmdParts(ms + KST_OFFSET_MS);
}

/**
 * KST 연·월·일 → 그날 00:00 instant(ms). 넘침은 Date.UTC 처럼 굴린다.
 * @param {number} year 연
 * @param {number} month 월(1–12)
 * @param {number} day 일
 * @return {number} epoch ms
 */
export function kstYmdToMs(year: number, month: number, day: number): number {
  return Date.UTC(year, month - 1, day) - KST_OFFSET_MS;
}

/**
 * KST 일 번호 = floor((ms + 9h) / 24h).
 * @param {number} ms epoch ms
 * @return {number} epoch 이후 KST 날 수
 */
export function kstEpochDayNum(ms: number): number {
  return Math.floor((ms + KST_OFFSET_MS) / KST_DAY_MS);
}

/**
 * 그 시각이 속한 KST 날의 자정(ms) — 내림 식(floor). Date 를 거치지 않는다.
 * @param {number} ms epoch ms
 * @return {number} KST 00:00 epoch ms
 */
export function kstFloorMidnightMs(ms: number): number {
  return Math.floor((ms + KST_OFFSET_MS) / KST_DAY_MS) * KST_DAY_MS - KST_OFFSET_MS;
}

/**
 * 그 시각이 정확히 KST 자정인가(나머지 0).
 * @param {number} ms epoch ms
 * @return {boolean} KST 00:00 이면 true
 */
export function kstIsMidnightMs(ms: number): boolean {
  return (ms + KST_OFFSET_MS) % KST_DAY_MS === 0;
}

/**
 * KST 벽시계 시각을 ISO 꼴로(끝의 'Z' 는 UTC 표식이 아니다). 잘못된 시각이면 RangeError.
 * @param {number} ms epoch ms
 * @return {string} 'YYYY-MM-DDTHH:MM:SS.sssZ'(KST 벽시계)
 */
export function kstWallIsoOfMs(ms: number): string {
  return new Date(ms + KST_OFFSET_MS).toISOString();
}

/**
 * KST 일 번호(초 단위 epoch) = floor((s + 9h) / 24h).
 * @param {number} seconds epoch 초
 * @return {number} KST 날 수
 */
export function kstEpochDayNumOfSeconds(seconds: number): number {
  return Math.floor((seconds + KST_OFFSET_S) / KST_DAY_S);
}

/**
 * (seconds, nanoseconds) 이상인 가장 이른 KST 자정의 UTC epoch 초. 정확히 자정이면 그대로.
 * @param {number} seconds epoch 초
 * @param {number} nanoseconds 같은 초 안 나노초
 * @return {number} KST 자정 epoch 초
 */
export function kstCeilMidnightSeconds(seconds: number, nanoseconds: number): number {
  const k = seconds + KST_OFFSET_S;
  const rem = ((k % KST_DAY_S) + KST_DAY_S) % KST_DAY_S;
  const midK = rem === 0 && nanoseconds === 0 ? k : k - rem + KST_DAY_S;
  return midK - KST_OFFSET_S;
}
