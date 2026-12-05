// common/payroll.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {HttpsError} from "firebase-functions/v2/https";
import {
  DOC_MATCH_MATCHED,
  DOC_MATCH_MISMATCH,
  DOC_MATCH_MISSING,
  DOC_MATCH_OCR_UNCERTAIN,
  REVIEW_NOT_REVIEWED,
  REVIEW_OK,
  srvDocumentVersionsOf,
  srvResolveBankbookMatch,
} from "./documents";
import {db} from "./firebase";
import {ACTUAL_WORK_STATUSES, FINALIZED_WAGE_STATUSES} from "./statuses";
import {kstWall, srvKstDateKey52, srvMinutesBetween} from "./kst";

// ═══════════════════════════════════════════════════════════
// [PII-DOC-R1.6] PAYROLL READINESS
//
//   "지금 이 사람에게 돈을 보낼 지급정보가 준비돼 있는가"에 답한다.
//
//   ── 앞의 두 readiness와 다른 점 ────────────────────────────
//
//   Applicant Onboarding  지원 전에 기본자료를 등록했는가 (한 번)
//   Matching              이 근무를 확정해도 되는가 (신분)
//   Payroll               **지금** 이 지급정보가 유효한가
//
//   지원 당시 등록을 마쳤다는 사실은 지급 시점의 유효성이 아니다.
//   그 사이 계좌가 바뀌었거나 지워졌을 수 있다. 그래서 여기서는
//   현재 값과 현재 버전을 다시 본다.
//
//   ── 신분과 무관하다 ────────────────────────────────────────
//
//   이미 수행된 근무에 대한 임금을 신분증 OCR 상태 때문에 미지급으로
//   만들지 않는다. 이 helper는 idCard* 를 읽지 않는다.
//   세무 신원(taxIdentity)은 별개의 단계다.
//
//   ── 정상 근로자에게 사람 검수를 요구하지 않는다 ──────────────
//
//   예전 급여 확정은 사업장의 수동 검토(bankDecision == REVIEWED_OK)가
//   있어야만 계좌를 스냅샷했다. 그래서 아무 문제 없는 근로자도 급여 때마다
//   누군가 통장사본을 열어봐야 했다. 현재 통장사본이 현재 계좌와 맞는다는
//   자동 판정이 있으면 그것으로 충분하다. 사람 검토는 자동이 못 하는
//   경우의 fallback으로 남는다.
//
//   ── assurance를 올리지 않는다 ──────────────────────────────
//
//   READY_AUTO의 근거는 여전히 CLIENT_OCR / CLIENT_EVIDENCE다.
//   금융기관이 계좌를 확인했다는 뜻이 아니다.
// ═══════════════════════════════════════════════════════════

const PR_READY_AUTO = "READY_AUTO";
const PR_READY_MANUAL = "READY_MANUAL";
const PR_MISSING_BANK_ACCOUNT = "MISSING_BANK_ACCOUNT";
const PR_MISSING_BANKBOOK = "MISSING_BANKBOOK";
const PR_BANK_MISMATCH = "BANK_MISMATCH";
const PR_BANK_OCR_UNCERTAIN = "BANK_OCR_UNCERTAIN";
const PR_BANK_UNASSESSED = "BANK_UNASSESSED";
const PR_STALE_AUTO_MATCH = "STALE_AUTO_MATCH";
const PR_STALE_MANUAL_REVIEW = "STALE_MANUAL_REVIEW";

/** 스냅샷을 만든 근거. */
const PAY_SOURCE_AUTO = "AUTO_MATCH";
const PAY_SOURCE_MANUAL = "MANUAL_REVIEW";

/** 지급 준비 판정 — `ready=false` 하나로 원인을 뭉개지 않는다. */
type SrvPayrollReadiness = {
  ready: boolean;
  /** READY_AUTO | READY_MANUAL | MISSING_* | BANK_* | STALE_* */
  state: string;
  /** 사용자에게 보여줄 사유. ready면 null. */
  reason: string | null;
  /** ready일 때 어떤 근거로 통과했는가. AUTO_MATCH | MANUAL_REVIEW | null */
  source: string | null;
  /** 이 판정이 대상으로 삼은 현재 버전 — 스냅샷 provenance로 기록한다. */
  accountVersion: number;
  bankbookVersion: number;
  /** 감사용 */
  autoMatchStatus: string;
  autoMatchStale: boolean;
  manualDecision: string;
  manualStale: boolean;
};

/**
 * 지금 이 근로자에게 지급할 수 있는 계좌 상태인가.
 *
 * @param {FirebaseFirestore.DocumentData | undefined} userData 근로자 users 문서
 * @param {FirebaseFirestore.DocumentData | undefined} review 이 **사업장**의 검토 문서.
 *   수동 fallback은 businessId × workerUid × 현재 버전 범위를 벗어나지 않는다 —
 *   A 사업장의 검토를 B 사업장이 가져다 쓰지 않는다.
 * @return {SrvPayrollReadiness} 판정
 */
function srvResolvePayrollReadiness(
  userData: FirebaseFirestore.DocumentData | undefined,
  review: FirebaseFirestore.DocumentData | undefined
): SrvPayrollReadiness {
  const u = userData ?? {};
  const auto = srvResolveBankbookMatch(userData);
  const versions = srvDocumentVersionsOf(u);

  const manualDec =
    (review?.["bankDecision"] as string | undefined) ?? REVIEW_NOT_REVIEWED;
  const rBbV =
    (review?.["reviewedBankbookDocumentVersion"] as number | undefined) ?? -1;
  const rAcV =
    (review?.["reviewedBankAccountVersion"] as number | undefined) ?? -1;
  const manualStale = manualDec !== REVIEW_NOT_REVIEWED &&
    (rBbV !== versions.bankbook || rAcV !== versions.account);
  const manualOk = manualDec === REVIEW_OK && !manualStale;

  const base = {
    accountVersion: versions.account,
    bankbookVersion: versions.bankbook,
    autoMatchStatus: auto.status,
    autoMatchStale: auto.isStale,
    manualDecision: manualDec,
    manualStale,
  };
  const no = (state: string, reason: string) =>
    ({...base, ready: false, state, reason, source: null});

  // 보낼 곳이 없으면 그 다음은 볼 것도 없다. 사람 검토 기록만으로
  // 없는 계좌를 준비 완료로 만들지 않는다.
  if (!u["bankName"] || !u["accountNumber"] || !u["accountHolder"]) {
    return no(PR_MISSING_BANK_ACCOUNT, "급여계좌가 등록되어 있지 않습니다.");
  }
  if (auto.status === DOC_MATCH_MISSING) {
    return no(PR_MISSING_BANKBOOK, "통장사본이 등록되어 있지 않습니다.");
  }

  // 자동 통과 — 현재 통장사본 × 현재 계좌에 대한 판정일 때만이다.
  //   낡으면 resolver가 이미 UNASSESSED로 돌려주므로 여기서 버전을 다시
  //   보지 않는다. 정상 근로자는 여기서 끝난다 — 사람 검수 없이.
  if (auto.status === DOC_MATCH_MATCHED) {
    return {...base, ready: true, state: PR_READY_AUTO, reason: null,
      source: PAY_SOURCE_AUTO};
  }

  // 사람이 원본과 현재 계좌를 직접 본 결과는 자동 판정보다 강하다.
  //   단 이것이 bankbookMatchStatus를 MATCHED로 덮어쓰지는 않는다 —
  //   자동 근거와 사람 근거는 각자의 기록으로 남는다.
  if (manualOk) {
    return {...base, ready: true, state: PR_READY_MANUAL, reason: null,
      source: PAY_SOURCE_MANUAL};
  }

  if (auto.status === DOC_MATCH_MISMATCH) {
    return no(PR_BANK_MISMATCH,
      "등록한 계좌와 통장사본이 일치하지 않습니다. 통장사본을 다시 등록해주세요.");
  }
  if (auto.status === DOC_MATCH_OCR_UNCERTAIN) {
    return no(PR_BANK_OCR_UNCERTAIN,
      "통장사본을 자동으로 확인하지 못했습니다. 통장사본 확인이 필요합니다.");
  }
  if (auto.isStale) {
    return no(PR_STALE_AUTO_MATCH,
      "급여계좌 또는 통장사본이 변경되어 다시 확인해야 합니다.");
  }
  if (manualStale) {
    return no(PR_STALE_MANUAL_REVIEW,
      "급여계좌 또는 통장사본이 변경되어 다시 확인해야 합니다.");
  }
  return no(PR_BANK_UNASSESSED, "통장사본 확인이 필요합니다.");
}

/**
 * 해당 attendance 한 건이 **실제 근무 + 근태 확정**인가.
 *
 * NO_SHOW는 callableBatchSetNoShow가 wageStatus:"confirmed"를 함께 쓰므로
 * wageStatus만 보면 "근무 완료"로 오해된다. status를 반드시 함께 본다.
 *
 * @param {unknown} status attendance.status
 * @param {unknown} wageStatus attendance.wageStatus
 * @return {boolean} 실제 근무이고 근태가 확정됐으면 true
 */
function srvIsActualFinalizedWork(
  status: unknown,
  wageStatus: unknown
): boolean {
  return (
    ACTUAL_WORK_STATUSES.includes(String(status ?? "")) &&
    FINALIZED_WAGE_STATUSES.includes(String(wageStatus ?? ""))
  );
}

/**
 * [R7-RER.2 §4] 같은 술어, **근거 문서의 id 까지** 돌려준다.
 *
 *   `srvHasActualWorkInMonth` 는 boolean 만 주므로 "자격이 있다"를 쓰는 쪽이
 *   그 근거를 transaction 안에서 다시 확인할 수 없다. 질의 결과는 읽은 순간의
 *   사실이고, 그 사이에 마감 취소가 커밋될 수 있다.
 *
 *   그래서 자격을 **복구**하는 자리는 이 id 로 attendance 문서를 transaction
 *   안에서 직접 읽어 다시 판정한다. 마감 취소도 같은 문서를 transaction 안에서
 *   쓰므로, 두 쓰기는 Firestore 가 직렬화한다 — 늦게 도착한 복구가 이미
 *   취소된 근무를 근거로 토큰을 되살리는 일이 없다.
 *
 *   질의 자체는 한 벌이다(위 함수가 이것을 쓴다) — 술어 중복을 만들지 않는다.
 *
 * @param {string} businessId 사업장 ID
 * @param {string} workerId 근로자 uid
 * @param {string} yearMonth "YYYY-MM"
 * @return {Promise<string|null>} 확정된 실제 근무 문서 id, 없으면 null
 */
async function srvFindFinalizedWorkDocId(
  businessId: string,
  workerId: string,
  yearMonth: string
): Promise<string | null> {
  const snap = await srvMonthWorkQuery(businessId, workerId, yearMonth).get();
  const hit = snap.docs.find((d) =>
    srvIsActualFinalizedWork(d.get("status"), d.get("wageStatus"))
  );
  return hit ? hit.id : null;
}

/**
 * [R7-RER.2A §2] 월 근무 질의 — **한 벌**. 모양이 갈라지면 판정이 갈라진다.
 *
 * @param {string} businessId 사업장 ID
 * @param {string} workerId 근로자 uid
 * @param {string} yearMonth "YYYY-MM"
 * @return {FirebaseFirestore.Query} status·wageStatus 만 담은 질의
 */
function srvMonthWorkQuery(
  businessId: string,
  workerId: string,
  yearMonth: string
): FirebaseFirestore.Query {
  return db.collection("attendance")
    .where("userId", "==", workerId)
    .where("businessId", "==", businessId)
    .where("yearMonth", "==", yearMonth)
    .select("status", "wageStatus");
}

// ═══════════════════════════════════════════════════════════
// 💰 급여 summary 자동 집계 (wageStatus 변경 시)
// ═══════════════════════════════════════════════════════════

/**
 * [.6-P1] 지급할 것이 없는 종결 상태.
 *
 *   노쇼·결근은 finalWage 0 으로 마감되면서 wageStatus 가 confirmed 가 된다.
 *   wageStatus 만 보는 자리는 그 둘을 "미이체 급여"로 읽는다 — 보낼 돈이
 *   0원인데 Home 에 Task 가 서고, 이체 목록에 줄이 서고, 배지 숫자가 오른다.
 *
 *   finalWage 가 0 일 때만이다. 노쇼인데 금액이 남아 있는 기록은 비정상이고,
 *   비정상은 조용히 지우는 것이 아니라 보이게 둬야 관리자가 고칠 수 있다.
 *   status 를 모르는 문서도 제외하지 않는다 — 모른다는 것은 0 이 아니다.
 *
 * @param {string|undefined} status attendance.status
 * @param {number|undefined} finalWage attendance.finalWage
 * @return {boolean} 지급 대상이 아니고 금액도 0 이면 true
 */
function srvIsNonPayableZero(
  status: string | undefined, finalWage: number | undefined
): boolean {
  return (status === "NO_SHOW" || status === "absent") &&
    ((finalWage ?? 0) === 0);
}

// ── callableCreateTO ─────────────────────────────────────
// [HIGH-02] TO 생성 개수 제한 서버 강제 — 클라이언트 Firestore.add() 직접 호출 우회 차단
// 1) 관리자·소속 사업장 교차검증  2) draft 아닌 경우 개수 제한 체크  3) TO 문서 생성(serverTimestamp 강제)
/**
 * [SYSTEM-INTEGRATION-R2.4.1 §5] workDetail composite identity는 고유해야 한다.
 *
 *   `workType_startTime_endTime` 조합은 공고 카드·업무 행·지원자 화면이
 *   workDetail을 찾는 키다. canonical identity는 wdId지만, 그 조인들은 아직
 *   composite를 쓴다. 같은 슬롯에 같은 조합이 둘 있으면 두 모집 단위의 인원이
 *   한 줄로 합쳐지거나 서로의 값을 덮는다.
 *
 *   callableUpdateTO와 슬롯 갱신 경로는 이미 막고 있었는데 **생성 경로에는
 *   없었다.** 클라이언트 UI가 막아도 callable을 직접 부르면 통과했다.
 *   그래서 "composite 조인은 구조적으로 안전하다"고 말할 수 없었다.
 *
 * @param {unknown[]} wds workDetails 배열
 * @return {void} 중복이면 throw
 */
/**
 * [R6.2] 급여 지급 일정의 canonical enum.
 *   srvCalculatePaymentDueDate 가 아는 값과 정확히 같다.
 *   UI(create_edit_work_detail_dialog.dart: same_day/next_day/weekly/monthly)와도 같다.
 */
const PAY_SCHEDULE_TYPES = ["same_day", "next_day", "weekly", "monthly"];

/**
 * [R6.2] 공고에 들어가는 지급 일정 검증.
 *
 *   이전에는 서버 어디에도 이 값의 화이트리스트가 없었다. 공고 생성이
 *   임의 문자열을 그대로 저장했고, 그 공고로 사람이 지원하고 계약하고
 *   실제로 일한 뒤 **급여 확정 단계에서야** paymentDueDate 를 계산할 수
 *   없다며 막혔다. 비용이 근무 이후에 발생하는 구조였다.
 *
 *   UI 는 이미 네 값만 제시하고, 주급·월급이면 지급일까지 받아야 저장된다.
 *   서버가 그보다 느슨할 이유가 없다.
 *
 *   require=false 는 레거시 공고 수정 경로용이다. DEV 실측에서 기존
 *   workDetail 의 절반 이상이 이 값을 갖고 있지 않다 — 없는 값을 지어내
 *   채우지도 않고, 그 문서의 수정을 막지도 않는다. 없는 것은 그대로 없고,
 *   급여 확정의 기존 PREVALIDATE 가 여전히 큰 소리로 막는다.
 *
 * @param {unknown[]} wds workDetail 배열
 * @param {{require: boolean}} opts require=true 면 누락도 거절(신규 생성)
 * @return {void}
 */
function srvAssertPayScheduleValid(
  wds: unknown[],
  opts: {require: boolean}
): void {
  if (!Array.isArray(wds)) return;
  for (const raw of wds) {
    if (!raw || typeof raw !== "object") continue;
    const wd = raw as Record<string, unknown>;
    const t = wd["payScheduleType"];
    if (t === undefined || t === null || t === "") {
      if (opts.require) {
        throw new HttpsError(
          "invalid-argument",
          "급여 지급 일정을 선택해주세요. (당일·익일·주급·월급)"
        );
      }
      continue;
    }
    if (typeof t !== "string" || !PAY_SCHEDULE_TYPES.includes(t)) {
      throw new HttpsError(
        "invalid-argument",
        "급여 지급 일정이 올바르지 않습니다. 당일·익일·주급·월급 중에서 선택해주세요."
      );
    }
    if (t === "weekly" || t === "monthly") {
      const d = wd["payScheduleDay"];
      const maxDay = t === "weekly" ? 7 : 31;
      if (typeof d !== "number" || !Number.isInteger(d) || d < 1 || d > maxDay) {
        throw new HttpsError(
          "invalid-argument",
          t === "weekly" ?
            "주급은 지급 요일(1~7)을 함께 지정해야 합니다." :
            "월급은 지급 날짜(1~31)를 함께 지정해야 합니다."
        );
      }
    }
  }
}

/**
 * 한 문서에서 유효한 지급일정만 꺼낸다. 유효하지 않으면 null —
 * 다음 source 로 넘어가라는 뜻이다.
 *
 * @param {Record<string, unknown> | null | undefined} m 읽을 맵
 * @return {{t: string, d: number | undefined, tm: string | undefined} | null} 결과
 */
function srvReadPaySchedule(
  m: Record<string, unknown> | null | undefined
): {t: string; d: number | undefined; tm: string | undefined} | null {
  if (!m) return null;
  const t = m["payScheduleType"];
  if (typeof t !== "string" || !PAY_SCHEDULE_TYPES.includes(t)) return null;
  const d = m["payScheduleDay"];
  const tm = m["payScheduleTime"];
  return {
    t,
    d: typeof d === "number" ? d : undefined,
    tm: typeof tm === "string" && tm.length > 0 ? tm : undefined,
  };
}

/** [R5.3C.1] 통상시급 mode 값 — Dart `WorkDetailData.baseHourly*`와 같은 문자열. */
const BASE_HOURLY_MANUAL = "MANUAL";
const BASE_HOURLY_AUTO = "AUTO";

/**
 * [CROSS-DOMAIN-R5.3C.1] WorkDetail/Application map에서 통상시급 mode를 읽는다.
 *
 * 저장된 mode가 canonical이다. 없으면(R5.3C.1 이전 데이터) `baseHourlyWage`의
 * **존재 여부**로 해석한다 — 값이 얼마인지로 추정하는 것이 아니라, 이 필드에
 * non-null을 쓴 writer가 전 히스토리에서 관리자 입력 하나뿐이고 파생값이
 * 저장된 적이 없다는 사실에서 나온다.
 *
 * @param {Record<string, unknown>|undefined} m WorkDetail 또는 Application 데이터
 * @return {string} "MANUAL" | "AUTO"
 */
function srvResolveBaseHourlyWageMode(
  m: Record<string, unknown> | undefined
): string {
  const stored = m?.["baseHourlyWageMode"];
  if (stored === BASE_HOURLY_MANUAL || stored === BASE_HOURLY_AUTO) {
    return stored;
  }
  const bhw = m?.["baseHourlyWage"];
  return (typeof bhw === "number" && bhw > 0) ?
    BASE_HOURLY_MANUAL : BASE_HOURLY_AUTO;
}

// ═══════════════════════════════════════════════════════════
// 📊 급여 계산 서버 헬퍼 (WageCalculator + TaxDeductionService 포팅)
// ═══════════════════════════════════════════════════════════

const SRV_MINIMUM_WAGE_BY_YEAR: Record<number, number> = {
  // [.73] 2027: 고용노동부 고시 제2026-60호(2026-08-05, 시행 2027-01-01) 시간급 10,700원.
  2027: 10700,
  2026: 10320, 2025: 10030, 2024: 9860, 2023: 9620,
  2022: 9160, 2021: 8720, 2020: 8590,
};

/**
 * [CROSS-DOMAIN-R5.3C.1] 약속하려는 임금이 법정 최저임금을 넘는지 **제안 전에** 본다.
 *
 * 이전에는 이 검증이 급여 확정에만 있었다. 그래서 제안 → 수락 → 계약 →
 * 출근까지 전부 끝난 뒤 마지막 단계에서 처음 거부될 수 있었다. 그때는
 * 근로자가 이미 그 조건으로 일한 뒤다.
 *
 * 판정식은 급여 확정의 WAG-02 / WAG-03과 **같다**.
 *   [MW-52] 정수 임금이면 일급 결과도 같다(일급×60 < 시급×소정분 ⇔ 일급 < 올림(시급×소정분/60)).
 *   다른 점 둘: 임금이 숫자가 아니거나 일급의 소정근로시간을 못 구하면 통과가 아니라 판정 불가로 거절한다.
 *
 * @param {object} p 검증 입력
 * @return {string|null} 위반 사유(사용자 문구) 또는 통과 시 null
 */
function srvValidateMinimumWagePromise(p: {
  wageType: string; wage: number; minimumWage: number;
  startTime: string; endTime: string; breakMinutes: number;
}): string | null {
  if (p.minimumWage <= 0) return null;
  // [MW-52] 임금이 숫자가 아니면 통과가 아니다(NaN 비교는 언제나 false 였다).
  //   선언 타입은 number 지만 Firestore 에서 온 값은 실행 중 숫자가 아닐 수 있다.
  if (typeof p.wage !== "number" || !Number.isFinite(p.wage)) return "임금을 확인할 수 없어 최저임금을 판정할 수 없습니다.";
  if (p.wageType === "hourly") {
    return p.wage < p.minimumWage ?
      `시급 ${p.wage.toLocaleString()}원은 최저임금 ` +
        `${p.minimumWage.toLocaleString()}원 미만입니다.` : null;
  }
  if (p.wageType === "daily") {
    const total = srvMinutesBetween(p.startTime, p.endTime);
    const work = Math.max(0, total - (Number(p.breakMinutes) || 0));
    // [MW-52] 소정근로시간을 못 구하면 판정 불가 — 이전에는 통과였다.
    if (work <= 0) return "일급 근무시간(시작·종료·휴게)으로 소정근로시간을 확인할 수 없어 최저임금을 판정할 수 없습니다.";
    // [MW-52] 일급 ÷ 소정시간 ≥ 시간급 ⇔ 일급 × 60 ≥ 시간급 × 소정분 — 정수로 비교한다(중간 반올림 없음).
    const minDaily = Math.ceil(p.minimumWage * work / 60);
    return p.wage * 60 < p.minimumWage * work ?
      `일급 ${p.wage.toLocaleString()}원은 소정근로시간 ` +
        `${(work / 60).toFixed(1)}시간 기준 최저일급 ` +
        `${minDaily.toLocaleString()}원 미만입니다.` : null;
  }
  return null;
}

// ── [MW-52] 연도별 기준 선택 ─────────────────────────────────────────────
//   문서 값(양의 정수)이 있으면 그 값, 단 그 연도의 내장 고시값보다 낮으면 내장 고시값(법정 하한은 설정으로 내려가지 않는다).
//   문서 값이 손상(문자열·소수·0 이하)이면 확인 불가. 문서 값이 없으면 그 연도의 내장 고시값, 그것도 없으면 확인 불가.
//   다른 연도 값으로 대신하지 않는다.
//   [SRV75] .75 DEV 배포판(APPLY-COMB c921d382 · ACCEPT 91ad83ca)의 helper 를 이름·식 그대로 옮기고 타입만 붙였다.
//   배포판에 함께 실린 공고 쪽 helper 셋(위반 묶음 오류 · 슬롯 판정 입력 · 바뀐 업무 판정)은 이 파일의 어느
//   함수도 부르지 않아 옮기지 않는다(noUnusedLocals) — 공고 쪽 정합은 별도 셀.
type SrvMinWagePick52 =
  | {wage: number; source: "DOC" | "BUILTIN" | "BUILTIN_FLOOR"}
  | {wage: null; reason: "CORRUPT" | "ABSENT"};
function srvMinWageFromCfg52(year: number, cfg: FirebaseFirestore.DocumentData): SrvMinWagePick52 {
  const map = cfg && cfg.minimumWages && typeof cfg.minimumWages === "object" ? cfg.minimumWages : {};
  const raw = map[String(year)];
  const builtin = SRV_MINIMUM_WAGE_BY_YEAR[year];
  if (raw !== undefined && raw !== null) {
    if (typeof raw !== "number" || !Number.isInteger(raw) || raw <= 0) return {wage: null, reason: "CORRUPT"};
    if (builtin && raw < builtin) return {wage: builtin, source: "BUILTIN_FLOOR"};
    return {wage: raw, source: "DOC"};
  }
  if (builtin) return {wage: builtin, source: "BUILTIN"};
  return {wage: null, reason: "ABSENT"};
}
function srvMinWageUnavailableError52(year: number, reason: string): HttpsError {
  return new HttpsError("failed-precondition", `${year}년 최저임금 기준을 확인할 수 없어 처리하지 않았습니다. 관리자에게 문의해 주세요.`, {code: "MIN_WAGE_UNAVAILABLE", year, reason});
}
// entries: [{dateMs, wd}] — 날짜(KST 연도)마다 기준을 골라 업무별로 판정하고 위반을 모두 모은다.
function srvMinWageSlotViolations52(
  cfg: FirebaseFirestore.DocumentData,
  entries: Array<{dateMs: number; wd: FirebaseFirestore.DocumentData | null | undefined}>
): Array<{date: string; workType: unknown; reason: string}> {
  const out: Array<{date: string; workType: unknown; reason: string}> = [];
  for (const e of entries) {
    const year = kstWall(e.dateMs).year;
    const r = srvMinWageFromCfg52(year, cfg);
    if (r.wage === null) throw srvMinWageUnavailableError52(year, r.reason);
    const w: FirebaseFirestore.DocumentData = e.wd ?? {};
    const v = srvValidateMinimumWagePromise({wageType: String(w.wageType ?? "hourly"), wage: w.wage, minimumWage: r.wage,
      startTime: String(w.startTime ?? ""), endTime: String(w.endTime ?? ""), breakMinutes: Number(w.breakMinutes ?? 0)});
    if (v) out.push({date: srvKstDateKey52(e.dateMs), workType: w.workType ?? null, reason: v});
  }
  return out;
}

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  PR_READY_AUTO,
  PR_READY_MANUAL,
  PR_MISSING_BANK_ACCOUNT,
  PR_MISSING_BANKBOOK,
  PR_BANK_MISMATCH,
  PR_BANK_UNASSESSED,
  PAY_SOURCE_AUTO,
  SrvPayrollReadiness,
  srvResolvePayrollReadiness,
  srvIsActualFinalizedWork,
  srvFindFinalizedWorkDocId,
  srvMonthWorkQuery,
  srvIsNonPayableZero,
  srvAssertPayScheduleValid,
  srvReadPaySchedule,
  BASE_HOURLY_MANUAL,
  BASE_HOURLY_AUTO,
  srvResolveBaseHourlyWageMode,
  SRV_MINIMUM_WAGE_BY_YEAR,
  srvValidateMinimumWagePromise,
  srvMinWageFromCfg52,
  srvMinWageUnavailableError52,
  srvMinWageSlotViolations52,
};
