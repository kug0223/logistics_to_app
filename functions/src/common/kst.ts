// common/kst.ts — 서버 KST 달력 장치(A3b · 2026-12-03). 앱 lib/time/kst.dart(A6 Kst)와 같은 뜻.
//
//   KST = UTC+9 · 일광절약 없음. 런타임 시간대(Cloud Functions = UTC)에 기대지 않고 UTC 산술만 쓴다.
//   값은 두 가지뿐이다(A6 와 같다):
//     시각  = epoch ms(UTC instant) — 입력은 ms · Date · Timestamp(toMillis) 모두 받는다.
//     근무일 키 = 'YYYY-MM-DD'(KST 달력일 문자열) · 비교용 정수 YYYYMMDD.
//   정본을 새로 만들지 않는다 — YYYYMMDD 는 kst_core.kstDateNum(commitment_dates 가 다시 내보냄), 오프셋(SRV_KST_MS = kst_core.KST_OFFSET_MS 와 같은 값)·
//   하루 시작은 srvKstDayStartMs, 날짜 실재 판정은 srvIsRealCalendarDate 를 감싼다.
//   [R5-T2] 옛 common/time.ts 를 이 파일 아래쪽으로 흡수했다(선언 글자·순서 그대로) — 서버 시각 도우미의 집은 이 파일 하나다.
//   루트 순수 모듈(common 을 가져오면 도메인 순환)은 같은 값의 kst_core.ts 를 쓴다.
//
//   앱 A6 대응: dayKey ↔ kstDayKey · startOf ↔ kstDayStartMs · dayRange ↔ kstDayRangeMs · nextMidnight ↔ kstNextMidnightMs ·
//   midnightOf ↔ kstYmdStartMs · parseDayKey ↔ parseKstDayKey(+kstDayKeyStartMs) · monthRangeOf ↔ kstMonthRangeMs ·
//   monthKey ↔ kstMonthKey · parseMinutes ↔ parseKstMinutes · at ↔ kstAtMs · shiftSpan ↔ kstShiftSpanMs · wall ↔ kstWall.
import * as admin from "firebase-admin";
import {kstDateNum, kstWeekdayKo} from "../commitment_dates";

/** 시각 입력 — epoch ms · Date · Firestore Timestamp(toMillis). */
type SrvInstant = number | Date | {toMillis(): number};

/**
 * @param {SrvInstant} t 시각
 * @return {number} epoch ms
 */
function srvInstantMs(t: SrvInstant): number {
  if (typeof t === "number") return t;
  if (t instanceof Date) return t.getTime();
  return t.toMillis();
}

/** KST 벽시계 성분. weekday 0=일 … 6=토(Date.getUTCDay 와 같은 번호). */
interface SrvKstWall {
  year: number; month: number; day: number; hour: number; minute: number; weekday: number;
}

/**
 * @param {SrvInstant} t 시각
 * @return {SrvKstWall} 그 시각의 KST 벽시계 성분
 */
function kstWall(t: SrvInstant): SrvKstWall {
  const k = new Date(srvInstantMs(t) + SRV_KST_MS);
  return {year: k.getUTCFullYear(), month: k.getUTCMonth() + 1, day: k.getUTCDate(),
    hour: k.getUTCHours(), minute: k.getUTCMinutes(), weekday: k.getUTCDay()};
}

/** 하루 길이(ms) — KST 는 일광절약이 없다. */
const SRV_KST_DAY_MS = 24 * 3600 * 1000;

const srvKstPad2 = (n: number): string => String(n).padStart(2, "0");
const srvKstPad4 = (n: number): string => String(n).padStart(4, "0");

/**
 * KST 근무일 키 'YYYY-MM-DD' (srvWorkDateParts().date · srvKstDateKey52 와 같은 값).
 * @param {SrvInstant} t 시각
 * @return {string} YYYY-MM-DD
 */
function kstDayKey(t: SrvInstant): string {
  const w = kstWall(t);
  return `${srvKstPad4(w.year)}-${srvKstPad2(w.month)}-${srvKstPad2(w.day)}`;
}

/**
 * KST 달력일 정수 YYYYMMDD — commitment_dates.kstDateNum 그대로(대소 비교·문서 id 날짜 부분).
 * @param {SrvInstant} t 시각
 * @return {number} YYYYMMDD
 */
function kstDayNum(t: SrvInstant): number {
  return kstDateNum(new Date(srvInstantMs(t)));
}

/**
 * KST 달력일 'YYYYMMDD' 문자열(근태 문서 id 의 날짜 부분) — 연은 자리 채움 없이 쓴다.
 *   [R3-T2] 근태·노쇼의 손 조립 `${getUTCFullYear()}${MM}${DD}`(+9h) 와 같은 글자 — 시각이 NaN 이면 옛 식처럼 'NaNNaNNaN'.
 *   유효 시각(연 1000–9999)에서는 String(kstDayNum(t)) 와 같다.
 * @param {SrvInstant} t 시각
 * @return {string} YYYYMMDD
 */
function kstYmdCompact(t: SrvInstant): string {
  const w = kstWall(t);
  return `${w.year}${srvKstPad2(w.month)}${srvKstPad2(w.day)}`;
}

/**
 * KST 월 'YYYY-MM' — 연은 자리 채움 없이(옛 손 조립 `${getUTCFullYear()}-${MM}` 과 같은 글자 · NaN 시각이면 'NaN-NaN').
 *   유효 시각(연 1000–9999)에서는 kstMonthKey 와 같다.
 * @param {SrvInstant} t 시각
 * @return {string} YYYY-MM
 */
function kstYearMonthLoose(t: SrvInstant): string {
  const w = kstWall(t);
  return `${w.year}-${srvKstPad2(w.month)}`;
}

/**
 * KST 벽시계 시각을 ISO 꼴로 — 로그 표시용(끝의 'Z' 는 UTC 표식이 아니라 옛 로그 글자 그대로). 잘못된 시각이면 RangeError(옛 식과 같다).
 * @param {SrvInstant} t 시각
 * @return {string} 'YYYY-MM-DDTHH:MM:SS.sssZ'(KST 벽시계)
 */
function kstWallIso(t: SrvInstant): string {
  return new Date(srvInstantMs(t) + SRV_KST_MS).toISOString();
}

/**
 * KST 월 키 'YYYY-MM' (srvWorkDateParts().yearMonth 와 같은 값).
 * @param {SrvInstant} t 시각
 * @return {string} YYYY-MM
 */
function kstMonthKey(t: SrvInstant): string {
  const w = kstWall(t);
  return `${srvKstPad4(w.year)}-${srvKstPad2(w.month)}`;
}

/**
 * 그 시각이 속한 KST 하루의 시작 시각(ms) — common/time.ts srvKstDayStartMs 그대로.
 * @param {SrvInstant} t 시각
 * @return {number} KST 00:00 의 epoch ms
 */
function kstDayStartMs(t: SrvInstant): number {
  return srvKstDayStartMs(srvInstantMs(t));
}

/**
 * KST 일 번호(epoch 이후 KST 날 수) = floor((ms + 9h) / 24h). 날짜 차이·앞뒤 비교용 — Date 를 거치지 않아
 *   어떤 숫자에도 옛 손 식과 같은 값이다(범위 밖 큰 수도 NaN 이 되지 않는다).
 * @param {number} ms epoch ms
 * @return {number} KST 일 번호
 */
function kstEpochDay(ms: number): number {
  return Math.floor((ms + SRV_KST_MS) / SRV_KST_DAY_MS);
}

/**
 * KST 하루 [시작, 다음 자정).
 * @param {SrvInstant} t 시각
 * @return {{startMs: number, endMs: number}} 범위
 */
function kstDayRangeMs(t: SrvInstant): {startMs: number; endMs: number} {
  const startMs = kstDayStartMs(t);
  // KST 는 일광절약이 없어 하루가 늘 24시간이다.
  return {startMs, endMs: startMs + 24 * 3600 * 1000};
}

/**
 * 다음 KST 자정(ms) — 그 시각이 자정이면 하루 뒤.
 * @param {SrvInstant} t 시각
 * @return {number} epoch ms
 */
function kstNextMidnightMs(t: SrvInstant): number {
  return kstDayRangeMs(t).endMs;
}

/**
 * 연·월·일(KST) → 그날 00:00 시각(ms). 넘침은 Date.UTC 처럼 굴린다(앱 midnightOf 와 같다 · 13월 = 다음 해 1월).
 * @param {number} year 연
 * @param {number} month 월(1–12)
 * @param {number} day 일
 * @return {number} epoch ms
 */
function kstYmdStartMs(year: number, month: number, day: number): number {
  return Date.UTC(year, month - 1, day) - SRV_KST_MS;
}

/**
 * 'YYYY-MM-DD' 엄격 파싱 — 형식이 어긋나거나 달력에 없는 날짜(2026-02-30)면 null. 앞뒤 공백은 무시(앱 parseDayKey 와 같다).
 * @param {unknown} s 문자열
 * @return {{year: number, month: number, day: number} | null} 성분
 */
function parseKstDayKey(s: unknown): {year: number; month: number; day: number} | null {
  if (typeof s !== "string") return null;
  const t = s.trim();
  if (!srvIsRealCalendarDate(t)) return null;
  const [year, month, day] = t.split("-").map(Number);
  return {year, month, day};
}

/**
 * 'YYYY-MM-DD' → 그 KST 날의 00:00 시각(ms). 잘못된 키면 null.
 * @param {unknown} s 문자열
 * @return {number | null} epoch ms
 */
function kstDayKeyStartMs(s: unknown): number | null {
  const p = parseKstDayKey(s);
  return p ? kstYmdStartMs(p.year, p.month, p.day) : null;
}

/**
 * 'YYYY-MM' 엄격 파싱 — 정확히 숫자 4-2 자리이고 월이 1–12 일 때만(공백·13월 거절). 연은 4자리 그대로.
 *   [R3-T2] 근태·급여 조회의 월 필터 검사(손 정규식 + 월 범위)를 한 곳으로 옮겼다 — 같은 답.
 * @param {unknown} s 문자열
 * @return {{year: number, month: number} | null} 성분
 */
function parseKstMonthKey(s: unknown): {year: number; month: number} | null {
  if (typeof s !== "string") return null;
  const m = /^(\d{4})-(\d{2})$/.exec(s);
  if (!m) return null;
  const month = Number(m[2]);
  return month >= 1 && month <= 12 ? {year: Number(m[1]), month} : null;
}

/**
 * KST 달 [1일 00:00, 다음 달 1일 00:00) — 월 넘침 허용(13 = 다음 해 1월).
 * @param {number} year 연
 * @param {number} month 월(1–12)
 * @return {{startMs: number, endMs: number}} 범위
 */
function kstMonthRangeMs(year: number, month: number): {startMs: number; endMs: number} {
  return {startMs: kstYmdStartMs(year, month, 1), endMs: kstYmdStartMs(year, month + 1, 1)};
}

/**
 * 'HH:MM'(KST 벽시계) → 00:00 부터 분. 엄격 — `^\d{1,2}:\d{2}$` · 분 ≤59 · 시 ≤23. allow24 면 '24:00'(=1440) 허용.
 *   (앱 Kst.parseMinutes 와 같다. 서버 옛 srvParseTime 은 '9:5'·'09:00:00' 을 받는다 — A3b_inventory H3.)
 * @param {unknown} hhmm 문자열
 * @param {boolean} [allow24] 24:00 허용
 * @return {number | null} 분
 */
function parseKstMinutes(hhmm: unknown, allow24 = false): number | null {
  if (typeof hhmm !== "string") return null;
  const m = /^(\d{1,2}):(\d{2})$/.exec(hhmm.trim());
  if (!m) return null;
  const h = Number(m[1]);
  const mi = Number(m[2]);
  if (mi > 59) return null;
  if (h === 24 && mi === 0 && allow24) return 1440;
  if (h > 23) return null;
  return h * 60 + mi;
}

/**
 * [J08] 새/수정 요청 입력 경계 전용 엄격 'HH:MM' — 두 자리 시 : 두 자리 분 · 00:00–23:59 · allow24End 면 '24:00'(=1440)만 더.
 *   '9:5' · '9:05' · '09:00:00' · 앞뒤 공백 · 숫자 · 범위 밖은 null. 저장값을 읽는 옛 관대한 reader(_timeToMinutes ·
 *   srvParseTime)와 계약이 의도적으로 다르다 — 그 둘은 저장 데이터 호환용이고 이 함수는 새 값만 막는다.
 * @param {unknown} v 요청 값
 * @param {boolean} [allow24End] 종료 시각 '24:00' 허용(목적별로 호출부가 정한다)
 * @return {number | null} 분
 */
function parseStrictHhmmInput(v: unknown, allow24End = false): number | null {
  if (typeof v !== "string") return null;
  const m = /^(\d{2}):(\d{2})$/.exec(v);
  if (!m) return null;
  const h = Number(m[1]);
  const mi = Number(m[2]);
  if (allow24End && h === 24 && mi === 0) return 1440;
  if (h > 23 || mi > 59) return null;
  return h * 60 + mi;
}

/**
 * @param {SrvInstant | string} day 시각 또는 'YYYY-MM-DD'
 * @return {number | null} 그 KST 날 00:00 시각
 */
function srvKstDayStartOf(day: SrvInstant | string): number | null {
  return typeof day === "string" ? kstDayKeyStartMs(day) : kstDayStartMs(day);
}

/**
 * 근무일 + 'HH:MM'(KST 벽시계) → 시각(ms). 형식이 어긋나면 null — '24:00' 도 null(종료 시각은 kstShiftSpanMs).
 * @param {SrvInstant | string} day 시각 또는 'YYYY-MM-DD'
 * @param {unknown} hhmm 'HH:MM'
 * @return {number | null} epoch ms
 */
function kstAtMs(day: SrvInstant | string, hhmm: unknown): number | null {
  const start = srvKstDayStartOf(day);
  const min = parseKstMinutes(hhmm);
  return start === null || min === null ? null : start + min * 60000;
}

/**
 * [B5 · 12-07 invalid] 예정 회차의 시작·종료를 읽은 뒤 **같은 분**인가(= 유효하지 않은 회차).
 *   24시간·0분 근무로 해석하지 않는다. 새 입력(공고·슬롯)·새 약속(지원·초대·승인·확정·초대 수락·연장)은 이 판정으로
 *   거절하고(코드 SHIFT_TIME_INVALID), 저장된 약속은 출근(checkin srvCommittedShiftEndMs)이 이미 같은 사유로 거절한다.
 *   못 읽는 값은 false — 형식 판정은 호출부의 기존 경계. 종료 '24:00'(1440)은 시작 '00:00'(0)과 다르다(별도 계약 보존).
 *   예정 퇴근→실제 퇴근 일반 차이(srvMinutesBetween · 같은 시각 = 0분)와 실제 펀치 규칙은 이 판정의 대상이 아니다.
 *   앱 Kst.isScheduledShiftInvalid 와 같은 뜻.
 * @param {unknown} start 'HH:MM'
 * @param {unknown} end 'HH:MM'(종료 '24:00' 허용)
 * @return {boolean} 같은 분이면 true
 */
function srvIsScheduledShiftEqual(start: unknown, end: unknown): boolean {
  const s = parseKstMinutes(start);
  const e = parseKstMinutes(end, true);
  return s !== null && e !== null && s === e;
}

/** [B5 invalid] 거절 사유 코드 — 출근 거절(checkin SHIFT_TIME_INVALID)과 같은 코드를 쓴다. */
const SRV_SHIFT_TIME_INVALID = "SHIFT_TIME_INVALID";

/**
 * 근무 회차(예정) [시작, 종료) 시각(ms). 종료가 시작보다 이르면 다음 날(야간) · 종료 '24:00' 허용.
 *   모르거나 시작 == 종료(유효하지 않은 회차 · srvIsScheduledShiftEqual)면 null.
 * @param {SrvInstant | string} day 시각 또는 'YYYY-MM-DD'
 * @param {unknown} start 'HH:MM'
 * @param {unknown} end 'HH:MM'
 * @return {{startMs: number, endMs: number} | null} 범위
 */
function kstShiftSpanMs(
  day: SrvInstant | string, start: unknown, end: unknown,
): {startMs: number; endMs: number} | null {
  const d = srvKstDayStartOf(day);
  const s = parseKstMinutes(start);
  const e = parseKstMinutes(end, true);
  if (d === null || s === null || e === null || e === s) return null;
  return {startMs: d + s * 60000, endMs: d + (e < s ? e + 1440 : e) * 60000};
}

/**
 * [R7-PAYROLL-POLICY.5A] 저장된 시각 하나를 epoch ms 로.
 *
 * 변환 규칙을 여기 한 곳에만 둔다 — 시행 판정이 시각을 잘못 읽으면
 * 아직 시행되지 않은 약관이 적용된다.
 *
 * @param {unknown} v Timestamp · Date · number · 그 밖의 것
 * @return {number | null} epoch ms, 읽을 수 없으면 null
 */
function srvLegalTimeMs(v: unknown): number | null {
  if (v instanceof admin.firestore.Timestamp) return v.toMillis();
  if (v instanceof Date) return v.getTime();
  if (typeof v === "number" && Number.isFinite(v)) return v;
  return null;
}

// ═══════════════════════════════════════════════════════════════════════════
// [R7-P1-PRODUCT] 장기(contract) 공고의 **하루치** staffing — 공용 규칙.
//
// 이 규칙은 callableGetStaffingReadiness 안에만 있었다. 그래서 Home은 장기
// 공고의 부족을 세는데, 그 부족을 누르고 들어가는 callableGetDayStaffingDetail은
// type !== "flex" 한 줄로 장기를 통째로 건너뛰었다. 같은 날짜 같은 공고를 두
// reader가 다르게 말한 것이다 — Home은 "부족 1", 다이얼로그는 그 대상이 아예
// 없음. 실기기에서 관찰된 그대로다(2026-09-23~30 매일 정확히 1 차이).
//
// 두 번째 사본을 만들지 않고 여기로 끌어올린다.
// ═══════════════════════════════════════════════════════════════════════════

const SRV_KST_MS = 9 * 3600 * 1000;

/**
 * KST 기준 날짜 번호 (YYYYMMDD). 대소 비교용이다.
 * @param {Date} d 대상 시각
 * @return {number} YYYYMMDD 정수
 */
function srvKstDateNum(d: Date): number {
  return kstDateNum(d);
}

/**
 * [R7-6] 그 시각이 속한 **KST 하루의 시작 instant**(ms).
 *
 *   `new Date(연, 월, 일)` 로 하루 경계를 만들면 **런타임 TZ** 로 해석된다.
 *   Cloud Functions 는 UTC 로 돈다. 그래서 KST 성분으로 그 생성자를 부르면
 *   경계가 9시간 밀리고, `workDate` 가 KST 자정 instant 인 이 프로젝트에서는
 *   **하루 어긋난 창**을 보게 된다.
 *
 *   실측(Emulator): 후보 조회의 시간 충돌 검사가 같은 날 확정자를 걸러내지
 *   못하고, 대신 **다음 날** 확정자를 걸러냈다.
 *
 *   여기서는 TZ 에 기대지 않는다 — UTC 산술만 쓴다.
 *
 * @param {number} ms 기준 시각(ms)
 * @return {number} 그 KST 날짜의 시작 instant(ms)
 */
function srvKstDayStartMs(ms: number): number {
  const d = new Date(ms + SRV_KST_MS);
  d.setUTCHours(0, 0, 0, 0);
  return d.getTime() - SRV_KST_MS;
}

/**
 * [.6-P3] 근무 한 건의 canonical 달력 값 (KST).
 *
 *   돈이 어느 날·어느 달의 것인지는 attendance.workDate 하나가 정한다.
 *   클라이언트가 보내는 workDate/yearMonth 는 화면이 만든 값이라
 *   기기 시간대·자정 근처 오차·위조로 얼마든지 달라진다. 그 값으로
 *   최저임금 연도를 고르거나 월 집계 통을 정하면 같은 근무가 다른 달의
 *   돈이 된다.
 *
 *   파싱 규칙을 새로 만들지 않는다 — 기존 KST 보정(SRV_KST_MS + getUTC*)을
 *   그대로 쓴다. 그래서 23:xx UTC / 00:xx KST, 월말, 연말에서도 같은 답을
 *   낸다.
 *
 * @param {admin.firestore.Timestamp} ts attendance.workDate
 * @return {{year: number, month: number, date: string, yearMonth: string}}
 *   KST 기준 연·월·YYYY-MM-DD·YYYY-MM
 */
function srvWorkDateParts(ts: admin.firestore.Timestamp): {
  year: number; month: number; date: string; yearMonth: string;
} {
  const kst = new Date(ts.toDate().getTime() + SRV_KST_MS);
  const year = kst.getUTCFullYear();
  const month = kst.getUTCMonth() + 1;
  const mm = String(month).padStart(2, "0");
  const dd = String(kst.getUTCDate()).padStart(2, "0");
  return {year, month, date: `${year}-${mm}-${dd}`, yearMonth: `${year}-${mm}`};
}

/**
 * KST 기준 요일 한글. workDays 비교용이다.
 * @param {Date} d 대상 시각
 * @return {string} 일~토
 */
function srvKstWeekdayKo(d: Date): string {
  return kstWeekdayKo(d);
}

/**
 * KST 날짜 키 — `YYYYMMDD`.
 *
 * [R7-CROSSCUT-TIME.1B] attendance 문서 id 의 날짜 부분이기도 하다
 * (`attendance/{applicationId}_{YYYYMMDD}`). 같은 문자열을 두 군데서 따로
 * 만들면 한쪽만 고쳐지는 날이 온다 — 날짜 키의 주인은 이 함수다.
 *
 * `srvKstDateNum` 의 산술(`getUTCFullYear()*10000 + ...`)이 zero padding 을
 * 품고 있으므로, 문자열 조립에서 `padStart` 를 잊을 자리가 없다.
 *
 * @param {Date} d 대상 시각
 * @return {string} YYYYMMDD
 */
function srvKstDateKey(d: Date): string {
  return String(srvKstDateNum(d));
}

function srvNoShowDayKey(workDate: admin.firestore.Timestamp | undefined): string | null {
  if (!workDate || typeof workDate.toDate !== "function") return null;
  return srvKstDateKey(workDate.toDate());
}
/**
 * [AUD-1 A6] 달력에 실제로 있는 날짜인가 — YYYY-MM-DD 를 Date.UTC 로 만들어 다시 같은 문자열이 나와야 한다.
 *   예전: 정규식만 봐서 "2026-11-31"(→ 12-01)이 통과했고, 슬롯 id 는 문자열(d20261131)이라 같은 날 슬롯이 두 개 생겼다.
 */
function srvIsRealCalendarDate(s: unknown): boolean {
  if (typeof s !== "string" || !/^\d{4}-\d{2}-\d{2}$/.test(s)) return false;
  const [y, m, d] = s.split("-").map(Number);
  const t = new Date(Date.UTC(y, m - 1, d));
  return t.getUTCFullYear() === y && t.getUTCMonth() === m - 1 && t.getUTCDate() === d;
}

// ═══════════════════════════════════════════════════════════
// 🔒 확정 지원 취소 — canceledBy 서버 강제, statusHistory.at CF 서버 시간
//
// 보안 목적:
//   - canceledBy를 클라이언트가 위조해 다른 관리자에게 책임 전가하는 공격 차단
//   - Timestamp.now() 클라이언트 기기 시간 조작 차단 (statusHistory.at)
//   - 확정 상태가 아닌 지원서에 대한 취소 시도 차단
//
// 호출자: 지원자 본인(USER_CANCELED/SAME_DAY_CANCEL) 또는 사업장 관리자(ADMIN_CANCELED)
// 반환값: slot decrement · 패널티 · 알림에 필요한 지원서 필드 일체
// ═══════════════════════════════════════════════════════════
/**
 * [R8-P3B.1] KST 기준 `M/D` — 클라이언트 FormatHelper.formatDateShort 와 같은 문구.
 *
 * @param {number} ms epoch 밀리초
 * @return {string} 예: "9/21"
 */
function srvKstMonthDay(ms: number): string {
  const d = new Date(ms + 9 * 60 * 60 * 1000);
  return `${d.getUTCMonth() + 1}/${d.getUTCDate()}`;
}

// ═══════════════════════════════════════════════════════════
// 🔄 AUTO_CANCEL — 확정 시 타사업장 포함 충돌 지원서 자동 취소
// [SEC-FIX] Dart 클라이언트에서 uid 단독 LIST 쿼리 시 BUSINESS_ADMIN은
//   isUser()=false → LIST 규칙 불충족 → PERMISSION_DENIED → 항상 [] 반환
//   → 충돌 AUTO_CANCEL 전혀 미작동. Admin SDK로 이전해 타사업장 포함 처리.
// ═══════════════════════════════════════════════════════════

/**
 * [J08 호환 reader — 저장값 전용] 'H:M' 두 조각을 parseInt — 범위 검사 없음 · 형식 밖은 -1(충돌 판정 쪽이 -1 을 다룬다).
 *   옛 지원서·슬롯에 저장된 시각을 읽을 때 지금 답을 그대로 유지하려고 존치한다(저장 형식 분포 미측정 · ②관측).
 *   새/수정 요청 입력에는 쓰지 않는다 — 입력 경계는 parseStrictHhmmInput.
 * @param {string} t 저장된 시각 문자열
 * @return {number} 분 또는 -1
 */
function _timeToMinutes(t: string): number {
  const parts = t.split(":");
  if (parts.length !== 2) return -1;
  const h = parseInt(parts[0], 10);
  const m = parseInt(parts[1], 10);
  if (isNaN(h) || isNaN(m)) return -1;
  return h * 60 + m;
}

/**
 * [J08 호환 reader — 저장값 전용] 두 조각 이상 허용 · 분은 앞 두 글자만 · 시 0–23. 급여 계산이 저장된 근무 시각을 읽을 때
 *   지금 답을 유지하려고 존치한다. 새/수정 요청 입력에는 쓰지 않는다 — 급여 정정 입력은 wage_calculate 의 엄격 정규식,
 *   그 밖 입력 경계는 parseStrictHhmmInput.
 * @param {string} time 저장된 시각 문자열
 * @return {number | null} 분
 */
function srvParseTime(time: string): number | null {
  try {
    const parts = time.split(":");
    if (parts.length < 2) return null;
    const hour = parseInt(parts[0], 10);
    const minute = parseInt(parts[1].substring(0, 2), 10);
    if (hour < 0 || hour > 23 || minute < 0 || minute > 59) return null;
    return hour * 60 + minute;
  } catch { return null; }
}

function srvMinutesBetween(start: string, end: string): number {
  const s = srvParseTime(start); const e0 = srvParseTime(end);
  if (s === null || e0 === null) return 0;
  let e = e0; if (e < s) e += 1440;
  return e - s;
}
function srvKstDateKey52(ms: number): string {
  return new Date(ms + 9 * 60 * 60 * 1000).toISOString().slice(0, 10);
}

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  SrvInstant,
  SrvKstWall,
  srvInstantMs,
  kstWall,
  kstDayKey,
  kstDayNum,
  kstMonthKey,
  kstYmdCompact,
  kstYearMonthLoose,
  kstWallIso,
  kstDayStartMs,
  kstEpochDay,
  kstDayRangeMs,
  kstNextMidnightMs,
  kstYmdStartMs,
  parseKstDayKey,
  kstDayKeyStartMs,
  kstMonthRangeMs,
  parseKstMonthKey,
  parseKstMinutes,
  parseStrictHhmmInput,
  kstAtMs,
  kstShiftSpanMs,
  srvIsScheduledShiftEqual,
  SRV_SHIFT_TIME_INVALID,
  srvLegalTimeMs,
  SRV_KST_MS,
  srvKstDateNum,
  srvKstDayStartMs,
  srvWorkDateParts,
  srvKstWeekdayKo,
  srvKstDateKey,
  srvNoShowDayKey,
  srvIsRealCalendarDate,
  srvKstMonthDay,
  _timeToMinutes,
  srvParseTime,
  srvMinutesBetween,
  srvKstDateKey52,
};
