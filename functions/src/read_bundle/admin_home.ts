// read_bundle/admin_home.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {Timestamp} from "firebase-admin/firestore";
import * as admin from "firebase-admin";
import {kstDateNum} from "../commitment_dates";
import {srvNeedsContractIssue} from "../application/queries";
import {
  srvHomeDateLabel,
  srvHomeDateStr,
} from "../attendance/staffing";
import {db} from "../common/firebase";
import {CONTRACT_SEAT_STATUSES} from "../common/statuses";
import {srvKstDateNum, kstDayStartMs, kstWall} from "../common/kst";
import {srvOldAppsWithActiveProposal} from "../notification/scheduler_contract";
import {srvPayableForTransfer} from "../wage/payroll";

// ─── Section 헬퍼: Approval (PENDING 지원서) ─────────────────────────────────

async function srvHomeApproval(
  bizId: string,
  todayMs: number
): Promise<{total: number; overdue: number}> {
  const snap = await db.collection("applications")
    .where("businessId", "==", bizId)
    .where("status", "==", "PENDING")
    .select("workDate")
    .get();
  let total = 0, overdue = 0;
  for (const doc of snap.docs) {
    total++;
    const d = doc.data();
    // [AH-V2-04C.1] overdue = workDate < KST 오늘 자정. type 조건 없음.
    //   장기(long_term) 지원서의 workDate는 계약 시작일이므로, 그날이 지났는데
    //   아직 PENDING이면 단기와 똑같이 방치된 요청이다.
    //   total은 이미 단기+장기 전체이고 SupportReviewQueue도 그렇다([PHASE-2A]).
    //   overdue만 short로 좁아 있어 Home 배지와 Queue '기한 지남'이 어긋났다.
    const wdTs = d["workDate"] as admin.firestore.Timestamp | undefined;
    if (wdTs && wdTs.toMillis() < todayMs) overdue++;
  }
  return {total, overdue};
}

// ─── Section 헬퍼: Unsent Contract (미발송 계약서) ───────────────────────────

async function srvHomeUnsentContract(bizId: string): Promise<{count: number}> {
  // 좌석 보유 지원서 전체를 페이지네이션으로 순회 — 200건 단순 limit으로 인한
  // 무음 undercount(계약서 미확인 건 누락) 방지
  const PAGE_SIZE = 200;
  const MAX_PAGES = 25; // 최대 5,000건 — 초과 시 count 보장 불가 → throw
  let count = 0;
  let cursor: admin.firestore.QueryDocumentSnapshot | undefined;
  let exhausted = false;
  const CHUNK = 20;

  for (let page = 0; page < MAX_PAGES; page++) {
    // [PREDEVICE-UNSENT-ORDERBY] orderBy를 쓰지 않는다.
    //   이전 구현은 orderBy("createdAt","desc")로 페이징했는데 applications에는
    //   createdAt 필드가 없다(canonical은 appliedAt). Firestore는 정렬 필드가
    //   없는 문서를 결과에서 제외하므로 이 쿼리는 언제나 0건이었고, 홈의
    //   "계약 미발송"은 available:true인 채로 항상 0을 표시해 왔다.
    //   실패가 아니라 성공한 0으로 보였다는 점이 이 버그의 핵심이다.
    //   appliedAt으로 바꾸려면 새 복합 인덱스가 필요하다. 정렬 없이도
    //   Firestore는 __name__ 순서를 암묵 적용하고 startAfter가 그대로 동작하므로
    //   인덱스를 늘리지 않고 전수를 보장할 수 있다. 이 카운트에 순서는 무의미하다.
    // srvNeedsContractIssue가 읽는 필드만 select — 문서 전체를 받지 않는다.
    let q: admin.firestore.Query = db.collection("applications")
      .where("businessId", "==", bizId)
      .where("status", "in", CONTRACT_SEAT_STATUSES)
      .select("status", "staffingReleasedAt",
        "terminationStatus", "resignStatus",
        // [NOSHOW-CONTRACT-GUARD] srvContractAttendanceRef 재료
        "type", "workDate", "workDays", "workEndDate")
      .limit(PAGE_SIZE);
    if (cursor) q = q.startAfter(cursor);

    const appSnap = await q.get();
    if (appSnap.empty) { exhausted = true; break; }

    // employment_contracts 존재 여부 확인 (20개씩 병렬)
    for (let i = 0; i < appSnap.docs.length; i += CHUNK) {
      const chunk = appSnap.docs.slice(i, i + CHUNK);
      // 정책은 srvNeedsContractIssue 한 곳에만 있다 — 화면별 사본을 만들지 않는다.
      const needs = await Promise.all(
        chunk.map((d) => srvNeedsContractIssue(d.id, d.data(), bizId))
      );
      for (const n of needs) if (n) count++;
    }

    if (appSnap.docs.length < PAGE_SIZE) { exhausted = true; break; }
    cursor = appSnap.docs[appSnap.docs.length - 1];
  }

  // cap 초과: 마지막 페이지가 꽉 찬 채로 루프 종료 → 잔여 건 미확인 → 거짓 count 반환 금지
  if (!exhausted) {
    throw new Error(
      `[unsentContract] ${bizId} 좌석 보유 지원서가 상한(${MAX_PAGES * PAGE_SIZE})을 초과합니다.`
    );
  }

  return {count};
}

// ─── Section 헬퍼: Unpaid Wage (급여 미이체) ─────────────────────────────────

async function srvHomeUnpaidWage(
  bizId: string,
  todayMs: number
): Promise<{count: number; overdue: number; missingDueDate: number}> {
  // canonical unit: businessId × userId × paymentDueDate
  // [HOME-WAGE-01] paymentDueDate는 attendance 문서의 top-level 필드.
  // wageDetail 내부에 없음 — wageDetail은 임금 상세(시급/공제 등) 전용.
  // AttendanceModel.toMap(): 'paymentDueDate': Timestamp.fromDate(paymentDueDate!)
  const snap = await db.collection("attendance")
    .where("businessId", "==", bizId)
    .where("wageStatus", "==", "confirmed")
    // [AH-V2-05B.2] status/finalWage는 terminal non-payable 판별용 — 추가 쿼리 없음
    .select("userId", "paymentDueDate", "wageStatus", "status", "finalWage")
    .get();

  const groups = new Map<string, number>(); // groupKey → dueDate millis
  // [PHASE-2C.2] missingDueDate canonical unit: businessId × userId (unique userId 수)
  // Payroll _getPendingGroupsAll()의 userId::no_date 카드 단위와 동일
  const missingUserIds = new Set<string>();

  for (const doc of snap.docs) {
    const d = doc.data();
    const uid = (d["userId"] as string | undefined) ?? "";
    // [.6-P1] 지급 대상 판정은 지급일이 있든 없든 **먼저** 한다.
    //   예전에는 지급일이 없는 갈래에서만 걸러서, 노쇼 0원에 지급일이 붙어
    //   있으면 미이체 Task 로 세어졌다. 이체 목록은 같은 건을 빼 주므로
    //   Home 숫자와 목록 건수가 어긋났다.
    if (!srvPayableForTransfer(
      d["wageStatus"] as string | undefined,
      d["status"] as string | undefined,
      d["finalWage"] as number | undefined
    )) continue;
    // [HOME-WAGE-01] top-level 필드에서 직접 읽기 (wageDetail 내부 아님)
    const pdTs = d["paymentDueDate"] as admin.firestore.Timestamp | undefined;
    if (!pdTs) {
      // [AH-V2-05B.2] 노쇼·결근은 지급할 임금이 없는 종결 상태다.
      //   자동결근/자동노쇼(단기·장기)/수동노쇼 다섯 경로 모두
      //   status + finalWage:0 + wageStatus:"confirmed"를 쓰고 paymentDueDate를 쓰지
      //   않으므로, 그대로 두면 '지급일 확인 필요'에 영구히 남아 줄지 않는다.
      //   review_request 트리거도 같은 조건으로 이들을 "실제 근무 없음"으로 제외한다.
      //
      //   확실한 false positive만 제거한다 — status를 알 수 없거나 finalWage가
      //   0이 아닌 문서는 계속 포함해 관리자가 확인하게 둔다.
      missingUserIds.add(uid); // doc-count 아님 — unique userId 집계
      continue;
    }
    const key = `${uid}_${srvHomeDateStr(pdTs.toDate())}`;
    if (!groups.has(key)) groups.set(key, pdTs.toMillis());
  }

  let overdue = 0;
  for (const ms of groups.values()) {
    if (ms < todayMs) overdue++;
  }
  return {count: groups.size, overdue, missingDueDate: missingUserIds.size};
}

// ─── Section 헬퍼: Unclosed (마감 미처리) ────────────────────────────────────

/**
 * [R7-PRE0] 장기 지원서의 실효 시작일.
 *
 * 클라이언트 canonical 규칙과 같아야 한다 — ApplicationModel.effectiveStart,
 * 당일명단 _getConfirmedWorkersForDate, calendar_helper 가 모두 이 규칙을 쓴다:
 *   desiredStartDate 가 있으면 그것.
 *   없고 확정일(confirmedAt)이 workDate 보다 늦으면 **확정일**.
 *
 * 여기에만 이 보정이 없었다. custom 기간 장기 지원은 desiredStartDate 를
 * 저장하지 않고 workDate 에 공고 rangeStart 를 넣는다
 * (lib/widgets/dialogs/apply/longterm_apply_sheet.dart 의 _isCustom 분기).
 * 공고를 연 뒤 며칠 지나 확정하는 것이 보통이므로, 보정이 없으면 확정 이전
 * 날짜들이 모두 '마감 필요'로 잡힌다. 그 날들의 당일명단에는 아무도 없다 —
 * 관리자가 열어도 할 일이 없는 Task 가 Home 에 쌓인다.
 *
 * @param {Record<string, unknown>} d applications 문서 데이터
 * @return {admin.firestore.Timestamp | undefined} 실효 시작일
 */
function srvLongTermEffectiveStart(
  d: Record<string, unknown>
): admin.firestore.Timestamp | undefined {
  type Ts = admin.firestore.Timestamp | undefined;
  const desired = d["desiredStartDate"] as Ts;
  if (desired) return desired;
  const workDate = d["workDate"] as Ts;
  const confirmedAt = d["confirmedAt"] as Ts;
  if (!workDate) return confirmedAt;
  if (!confirmedAt) return workDate;
  // [R7-APPLICATION-LIFECYCLE.1C.1] KST 달력일 비교는 canonical 자(尺) 하나로.
  //   예전에는 이 함수 안에 `+9h` + `Date.UTC(...)` 를 또 적고 있었다 —
  //   같은 약속의 시작일을 네 번째로 계산하는 사본이었다.
  return kstDateNum(confirmedAt.toDate()) > kstDateNum(workDate.toDate()) ?
    confirmedAt : workDate;
}

// [L10 · 판정289] srvHomeUnclosed 의 attendance getAll 청크 동시 상한.
const SRV_UNCLOSED_GETALL_PARALLEL = 4;
async function srvHomeUnclosed(
  bizId: string,
  todayKSTMidnight: Date
): Promise<{count: number; oldestDate: string | null}> {
  const DAY_MS = 24 * 60 * 60 * 1000;
  const todayMs = todayKSTMidnight.getTime();
  const yesterdayMidnight = new Date(todayMs - DAY_MS);
  const KR_DAYS = ["일", "월", "화", "수", "목", "금", "토"];

  // 1. 활성 지원서 조회 (CONFIRMED + CONTRACT_PENDING)
  const appSnap = await db.collection("applications")
    .where("businessId", "==", bizId)
    .where("status", "in", ["CONFIRMED", "CONTRACT_PENDING"])
    .select("type", "workDate", "workEndDate", "desiredStartDate", "confirmedAt",
            "actualResignDate", "workDays", "leaveDates", "extraWorkDates")
    .get();
  if (appSnap.empty) return {count: 0, oldestDate: null};

  // 2. 예상 근무일 (appId, dateUtc) 페어 수집
  // docDateMap: attendance doc ID → KST 자정 UTC Date
  const docDateMap = new Map<string, Date>();

  for (const appDoc of appSnap.docs) {
    const d = appDoc.data();
    const appId = appDoc.id;
    const isLong = d["type"] === "long_term";

    if (!isLong) {
      // 단기: 단일 workDate
      const wdTs = d["workDate"] as admin.firestore.Timestamp | undefined;
      if (!wdTs || wdTs.toMillis() >= todayMs) continue;
      const midnight = new Date(kstDayStartMs(wdTs));
      const docId = `${appId}_${srvHomeDateStr(midnight)}`;
      if (!docDateMap.has(docId)) docDateMap.set(docId, midnight);
    } else {
      // 장기: 날짜 범위 펼치기
      // [R7-PRE0] 확정 이전 날짜는 그 사람의 근무일이 아니다 — 클라이언트와 같은 보정.
      const startTs = srvLongTermEffectiveStart(d);
      const endTs   = (d["actualResignDate"] ?? d["workEndDate"]) as admin.firestore.Timestamp | undefined;
      // [PHASE-2B.1] open-ended(endTs==null) → yesterdayMidnight까지 확장
      // (getUnclosedDaysCount Flutter 동일 semantics: endOnly==null → yesterdayOnly까지 loop)
      // endTs == null AND isTerminationApproved 근로자는 applications 쿼리에서 제외됨
      // (status가 RESIGNED 등으로 전환되어 CONFIRMED/CONTRACT_PENDING 아님)
      if (!startTs) continue;

      let current = new Date(kstDayStartMs(startTs));
      const actualEndMs = endTs
        ? Math.min(endTs.toMillis(), yesterdayMidnight.getTime())
        : yesterdayMidnight.getTime(); // open-ended: 어제까지
      if (current.getTime() > actualEndMs) continue;

      const workDays   = (d["workDays"]       as string[] | undefined) ?? [];
      const leaveDates = (d["leaveDates"]     as admin.firestore.Timestamp[] | undefined) ?? [];
      const extraDates = (d["extraWorkDates"] as admin.firestore.Timestamp[] | undefined) ?? [];

      // Safety cap: 3650일(≈10년) — 이 이상이면 데이터 신뢰 불가
      // cap 도달 시 throw → available:false 반환 (silent undercount 금지)
      const CAP_DAYS = 3650;
      let safety = 0;
      while (current.getTime() <= actualEndMs) {
        if (safety >= CAP_DAYS) {
          // 신뢰 불가 → caller에서 available:false 처리
          throw new Error(
            `[unclosed] ${bizId}/${appId} 날짜 범위가 ${CAP_DAYS}일을 초과합니다. ` +
            `startDate=${startTs.toDate().toISOString()} actualEnd=${new Date(actualEndMs).toISOString()}`
          );
        }
        safety++;
        const nextDay = new Date(current.getTime() + DAY_MS);
        const weekday = KR_DAYS[kstWall(current).weekday];
        const curMs   = current.getTime();
        const nextMs  = nextDay.getTime();

        const isWorkDay = workDays.includes(weekday);
        const isExtra   = extraDates.some((ts) => {
          const m = ts.toMillis(); return m >= curMs && m < nextMs;
        });
        const isLeave   = leaveDates.some((ts) => {
          const m = ts.toMillis(); return m >= curMs && m < nextMs;
        });

        if (!isLeave && (isWorkDay || isExtra)) {
          const docId = `${appId}_${srvHomeDateStr(current)}`;
          if (!docDateMap.has(docId)) docDateMap.set(docId, new Date(current));
        }
        current = nextDay;
      }
    }
  }

  if (docDateMap.size === 0) return {count: 0, oldestDate: null};

  // 3. attendance 배치 읽기 (400개씩 — Admin SDK 안전 한도)
  //   [L10 · 판정289] 청크를 직렬 대신 최대 SRV_UNCLOSED_GETALL_PARALLEL 개씩 동시에 읽는다.
  //   읽는 ref 집합·마감 판정·unique 근무일·oldestDate·3650일 초과 오류는 그대로다(하한/watermark 0).
  //   청크 하나라도 실패하면 예전처럼 전체가 실패한다(부분 결과를 완전한 수로 반환 0 → caller available:false).
  const refs = [...docDateMap.keys()].map((id) => db.collection("attendance").doc(id));
  const closedSet = new Set<string>();

  const BATCH = 400;
  const chunks: FirebaseFirestore.DocumentReference[][] = [];
  for (let i = 0; i < refs.length; i += BATCH) chunks.push(refs.slice(i, i + BATCH));
  const chunkSnaps: FirebaseFirestore.DocumentSnapshot[][] = [];
  for (let w = 0; w < chunks.length; w += SRV_UNCLOSED_GETALL_PARALLEL) {
    // allSettled 로 그 물결이 다 끝난 뒤 실패를 던진다 — 실패 뒤에 남는 읽기(background 작업) 0.
    const wave = await Promise.allSettled(
      chunks.slice(w, w + SRV_UNCLOSED_GETALL_PARALLEL).map((c) => db.getAll(...c)));
    for (const r of wave) {
      if (r.status === "rejected") throw r.reason;
      chunkSnaps.push(r.value);
    }
  }
  for (const snaps of chunkSnaps) {
    for (const snap of snaps) {
      if (!snap.exists) continue;
      const sd = snap.data()!;
      const ws = (sd["wageStatus"] as string) ?? "";
      const st = (sd["status"]    as string) ?? "";
      if (ws === "confirmed" || ws === "transferred" || st === "NO_SHOW") {
        closedSet.add(snap.id);
      }
    }
  }

  // 4. unclosed date 집계 (canonical unit: unique date label)
  const unclosedDates = new Set<string>();
  let oldestUtc: Date | null = null;

  for (const [docId, dateUtc] of docDateMap) {
    if (!closedSet.has(docId)) {
      unclosedDates.add(srvHomeDateLabel(dateUtc));
      if (!oldestUtc || dateUtc.getTime() < oldestUtc.getTime()) oldestUtc = dateUtc;
    }
  }

  return {
    count: unclosedDates.size,
    oldestDate: oldestUtc ? srvHomeDateLabel(oldestUtc) : null,
  };
}

// ─── Unclosed Queue 헬퍼: 단일 사업장의 미마감 business×date rows ──────────────
//
// srvHomeUnclosed와 완전히 동일한 close 조건 + 날짜 펼치기 로직 사용.
// 차이점: 날짜를 카운팅하는 대신 per-date (totalConfirmed, closedCount) 를 반환.
//
// close condition (srvHomeUnclosed L24996과 동일):
//   wageStatus === "confirmed" || wageStatus === "transferred" || status === "NO_SHOW"
//
// open-ended 장기(endTs 없음) → yesterdayMidnight까지 확장 (srvHomeUnclosed 동일 semantics).
// [PHASE-2B.1] 기존 skip → 확장으로 변경. getUnclosedDaysCount Flutter canonical과 parity 확보.
// safety cap 3650일 → throw → caller available:false 처리.

interface UnclosedQueueRow {
  businessId:     string;
  businessName:   string;
  workDateStr:    string; // 'YYYY-MM-DD'
  totalConfirmed: number;
  closedCount:    number;
  remainingCount: number;
}

async function srvUnclosedQueueForBiz(
  bizId:            string,
  todayKSTMidnight: Date,
  todayMs:          number,
  bizName:          string,
): Promise<UnclosedQueueRow[]> {
  const DAY_MS = 24 * 60 * 60 * 1000;
  const yesterdayMidnight = new Date(todayMs - DAY_MS);
  const KR_DAYS = ["일", "월", "화", "수", "목", "금", "토"];

  // 활성 지원서 조회 — srvHomeUnclosed와 동일 쿼리
  const appSnap = await db.collection("applications")
    .where("businessId", "==", bizId)
    .where("status", "in", ["CONFIRMED", "CONTRACT_PENDING"])
    .select("type", "workDate", "workEndDate", "desiredStartDate", "confirmedAt",
            "actualResignDate", "workDays", "leaveDates", "extraWorkDates")
    .get();
  if (appSnap.empty) return [];

  // dateToAppIds: dateStr(YYYYMMDD) → Set<appId>
  const dateToAppIds = new Map<string, Set<string>>();

  for (const appDoc of appSnap.docs) {
    const d = appDoc.data();
    const appId = appDoc.id;
    const isLong = d["type"] === "long_term";

    if (!isLong) {
      // 단기 — srvHomeUnclosed L24922~24929와 동일
      const wdTs = d["workDate"] as admin.firestore.Timestamp | undefined;
      if (!wdTs || wdTs.toMillis() >= todayMs) continue;
      const midnight = new Date(kstDayStartMs(wdTs));
      const dateStr = srvHomeDateStr(midnight);
      if (!dateToAppIds.has(dateStr)) dateToAppIds.set(dateStr, new Set());
      dateToAppIds.get(dateStr)!.add(appId);

    } else {
      // 장기 날짜 펼치기 — srvHomeUnclosed와 동일 로직 (PHASE-2B.1 open-ended 수정 포함)
      // [R7-PRE0] 실효 시작일 보정도 같다 — 두 집계가 갈라지면 Home 과 Queue 가 다른 수를 말한다.
      const startTs = srvLongTermEffectiveStart(d);
      const endTs   = (d["actualResignDate"] ?? d["workEndDate"]) as admin.firestore.Timestamp | undefined;
      // [PHASE-2B.1] open-ended(endTs==null) → yesterdayMidnight까지 확장
      if (!startTs) continue;

      let current = new Date(kstDayStartMs(startTs));
      const actualEndMs = endTs
        ? Math.min(endTs.toMillis(), yesterdayMidnight.getTime())
        : yesterdayMidnight.getTime(); // open-ended: 어제까지
      if (current.getTime() > actualEndMs) continue;

      const workDays   = (d["workDays"]       as string[] | undefined) ?? [];
      const leaveDates = (d["leaveDates"]     as admin.firestore.Timestamp[] | undefined) ?? [];
      const extraDates = (d["extraWorkDates"] as admin.firestore.Timestamp[] | undefined) ?? [];

      const CAP_DAYS = 3650;
      let safety = 0;
      while (current.getTime() <= actualEndMs) {
        if (safety >= CAP_DAYS) {
          throw new Error(
            `[unclosedQueue] ${bizId}/${appId} 날짜 범위 ${CAP_DAYS}일 초과 — available:false`
          );
        }
        safety++;
        const nextDay = new Date(current.getTime() + DAY_MS);
        const weekday = KR_DAYS[kstWall(current).weekday];
        const curMs   = current.getTime();
        const nextMs  = nextDay.getTime();

        const isWorkDay = workDays.includes(weekday);
        const isExtra   = extraDates.some((ts) => {
          const m = ts.toMillis(); return m >= curMs && m < nextMs;
        });
        const isLeave   = leaveDates.some((ts) => {
          const m = ts.toMillis(); return m >= curMs && m < nextMs;
        });

        if (!isLeave && (isWorkDay || isExtra)) {
          const dateStr = srvHomeDateStr(current);
          if (!dateToAppIds.has(dateStr)) dateToAppIds.set(dateStr, new Set());
          dateToAppIds.get(dateStr)!.add(appId);
        }
        current = nextDay;
      }
    }
  }

  if (dateToAppIds.size === 0) return [];

  // attendance 배치 읽기 (400개씩) — srvHomeUnclosed L24988~25000과 동일
  const allDocIds: string[] = [];
  for (const [dateStr, appIds] of dateToAppIds) {
    for (const appId of appIds) allDocIds.push(`${appId}_${dateStr}`);
  }

  const closedSet = new Set<string>();
  const BATCH = 400;
  for (let i = 0; i < allDocIds.length; i += BATCH) {
    const refs = allDocIds.slice(i, i + BATCH).map((id) => db.collection("attendance").doc(id));
    const snaps = await db.getAll(...refs);
    for (const snap of snaps) {
      if (!snap.exists) continue;
      const sd = snap.data()!;
      const ws = (sd["wageStatus"] as string) ?? "";
      const st = (sd["status"]    as string) ?? "";
      // srvHomeUnclosed L24996과 동일 close 조건
      if (ws === "confirmed" || ws === "transferred" || st === "NO_SHOW") {
        closedSet.add(snap.id);
      }
    }
  }

  // per-date row 생성 (remainingCount > 0인 항목만)
  const rows: UnclosedQueueRow[] = [];
  for (const [dateStr, appIds] of dateToAppIds) {
    let closedCount = 0;
    for (const appId of appIds) {
      if (closedSet.has(`${appId}_${dateStr}`)) closedCount++;
    }
    const totalConfirmed = appIds.size;
    const remainingCount = totalConfirmed - closedCount;
    if (remainingCount > 0) {
      // dateStr "YYYYMMDD" → "YYYY-MM-DD"
      const workDateStr = `${dateStr.slice(0,4)}-${dateStr.slice(4,6)}-${dateStr.slice(6,8)}`;
      rows.push({businessId: bizId, businessName: bizName, workDateStr, totalConfirmed, closedCount, remainingCount});
    }
  }
  return rows;
}

// ─── Section 헬퍼: Wage Change Request ───────────────────────────────────────

async function srvHomeWageChangeRequest(bizId: string): Promise<{count: number}> {
  // count() aggregation — 건수 무관 exact count, document fetch 없음
  // 조건: businessId==x AND status==PENDING (join/client-filter 없음)
  // firebase-admin v12 이상에서 지원
  const agg = await db.collection("payment_change_requests")
    .where("businessId", "==", bizId)
    .where("status", "==", "PENDING")
    .count()
    .get();
  return {count: agg.data().count};
}

// ─── Section 헬퍼: Settlement Request ────────────────────────────────────────

async function srvHomeSettlementRequest(bizId: string): Promise<{count: number}> {
  // count() aggregation — 건수 무관 exact count, document fetch 없음
  // 조건: businessId==x AND status==PENDING (join/client-filter 없음)
  // firebase-admin v12 이상에서 지원
  const agg = await db.collection("interim_settlement_requests")
    .where("businessId", "==", bizId)
    .where("status", "==", "PENDING")
    .count()
    .get();
  return {count: agg.data().count};
}

// ─── Section 헬퍼: Schedule Change Request (스케줄 변경 요청) ────────────────

/**
 * 관리자가 응답해야 하는 스케줄 변경 요청 건수.
 *
 * [AH-V2-02C] 방향이 중요하다. requestedBy == "APPLICANT" 인 요청
 * (LEAVE / CANCEL_LEAVE / CANCEL_EXTRA)만 관리자의 처리 대상이다.
 * requestedBy == "ADMIN" (NO_WORK / EXTRA_WORK)은 관리자가 보낸 요청의
 * 근로자 응답을 기다리는 상태이므로 "처리할 일"이 아니다.
 *
 * 방향 필터를 쿼리에 포함한다 — PENDING 전체를 받아 메모리에서 거르면
 * 사업장당 문서 fetch가 발생한다.
 *
 * @param {string} bizId 대상 사업장
 * @return {Promise<{count: number}>} 관리자 응답 대기 건수
 */
async function srvHomeScheduleChangeRequest(
  bizId: string
): Promise<{count: number}> {
  const agg = await db.collection("schedule_change_requests")
    .where("businessId", "==", bizId)
    .where("status", "==", "PENDING")
    .where("requestedBy", "==", "APPLICANT")
    .count()
    .get();
  return {count: agg.data().count};
}

// ─── Section 헬퍼: Resign Request (퇴사 요청) ────────────────────────────────

/**
 * 퇴사 요청 대기 건수 + 자동 승인 임박 건수 + 소급(직접 확인) 건수.
 *
 * [BL284-01 · 판정288 A안] 서버 전용 파생 필드(resignRetroRequest · resignAutoApproveAt)의 **정확히 3 aggregate**.
 *   base             = businessId == B ∧ resignStatus == PENDING
 *   count            = base.count()
 *   manualReviewCount= base ∧ resignRetroRequest == true
 *   soonCount        = base ∧ resignRetroRequest == false ∧ resignAutoApproveAt <= 다음 KST 자정
 *   (스케줄러 srvProcessResignAutoApproveD3 는 같은 필드로 autoAt <= 오늘 KST 자정을 쓴다 → 다음 자정 실행에서
 *    자동 승인될 건 = autoAt <= 다음 KST 자정. 미처리 overdue 도 포함 — 하한 없음.)
 *   세 집계는 같은 read-only 거래(같은 snapshot)에서 읽는다. 문서 목록 읽기·메모리 필터·fallback 0.
 *   하나라도 실패하거나 검산(정수·비음수·manual+soon <= count)이 깨지면 throw → 호출자가 available=false 로 전파.
 *   0건은 {count:0, soonCount:0, manualReviewCount:0} 정상 객체다.
 *   선행조건: writer(요청 거래 저장) + rules 보호 + backfill·재스캔 완전성 — 그 전에는 이 reader 를 배포하지 않는다.
 *
 * @param {string} bizId 대상 사업장
 * @param {Date} todayKSTMidnight 오늘 KST 자정의 UTC instant(srvHomeKSTMidnight()).
 * @return {Promise<{count: number, soonCount: number, manualReviewCount: number}>} 대기·임박·소급 건수
 */
async function srvHomeResignRequest(
  bizId: string,
  todayKSTMidnight: Date
): Promise<{count: number; soonCount: number; manualReviewCount: number}> {
  const base = db.collection("applications")
    .where("businessId", "==", bizId)
    .where("resignStatus", "==", "PENDING");
  // todayKSTMidnight는 이미 UTC instant이므로 offset을 다시 빼지 않는다.
  const nextKstMidnight = admin.firestore.Timestamp.fromMillis(
    todayKSTMidnight.getTime() + 24 * 60 * 60 * 1000
  );
  const qAll = base.count();
  const qManual = base.where("resignRetroRequest", "==", true).count();
  const qSoon = base.where("resignRetroRequest", "==", false)
    .where("resignAutoApproveAt", "<=", nextKstMidnight).count();
  const [all, manual, soon] = await db.runTransaction(
    (tx) => Promise.all([tx.get(qAll), tx.get(qManual), tx.get(qSoon)]),
    {readOnly: true}
  );
  const count = all.data().count;
  const manualReviewCount = manual.data().count;
  const soonCount = soon.data().count;
  const okInt = (n: unknown): n is number => typeof n === "number" && Number.isInteger(n) && n >= 0;
  if (!okInt(count) || !okInt(manualReviewCount) || !okInt(soonCount) ||
      manualReviewCount + soonCount > count) {
    throw new Error(`[adminHome] resignRequest 집계 검산 실패 ${bizId}: ${count}/${manualReviewCount}/${soonCount}`);
  }
  return {count, soonCount, manualReviewCount};
}

// ─── Section 헬퍼: Expiring Contract (D+15) ──────────────────────────────────

/**
 * 연장/종료 **결정이 남아 있는** 장기 근무관계 수.
 *
 * [CORRECTION-EXPIRED-UNDECIDED-RENEWAL-ACTION-SURFACE]
 *
 *   이 자리는 두 가지를 놓치고 있었다.
 *
 *   1) `workEndDate >= today` 로 조회하고 `diffDays >= 0` 으로 걸렀다.
 *      종료일이 지나는 순간 그 사람이 목록에서 사라졌다. 자동 연장이
 *      그 순간 결정을 대신 내려 주던 동안에는 드러나지 않았는데,
 *      자동 연장을 걷어낸 뒤로는([AUTO-RENEW-POLICY]) 결정이 남은 채
 *      신호만 꺼진다. **만료는 할 일이 없어진 것이 아니라 늦은 것이다.**
 *
 *   2) `renewalDecision` 을 보지 않았다. 이미 연장한 관계도 원래 종료일까지
 *      계속 "종료 예정"으로 세었다.
 *
 *   판정식은 클라이언트 `renewalDecisionStateOf`(lib/utils/renewal_decision_state.dart)
 *   와 같다. 셋이 각자 날짜 조건을 만들면 같은 사람을 두고 서로 다른 말을 한다.
 *
 *   renewalDecision 은 "없음"을 질의할 수 없어(Firestore 는 필드 부재를
 *   매칭하지 못한다) 코드에서 거른다.
 * @param {string} bizId 사업장
 * @param {number} todayMs KST 오늘 자정
 * @return {Promise<{count: number, upcoming: number, expired: number}>} 결정 대기 수
 */
async function srvHomeExpiringContract(
  bizId: string,
  todayMs: number
): Promise<{count: number; upcoming: number; expired: number}> {
  const in16DaysTs = Timestamp.fromMillis(todayMs + 16 * 24 * 60 * 60 * 1000);

  // 아래쪽 경계를 두지 않는다. 오래 전에 끝났는데 아무도 결정하지 않은
  //   관계는 시간이 지났다고 없던 일이 되지 않는다.
  //   [R8-RESIDUAL-HOME-RENEWAL-DECISION-BACKWARD-SCAN]
  //   read 폭은 사업장의 장기 확정 지원서 수로 제한되고 projection 도
  //   작지만, 오래된 사업장에서 실제 read 수는 측정하지 않았다.
  // 기존 composite index: (businessId ASC, status ASC, workEndDate ASC) 사용
  //
  //   CONTRACT_PENDING 을 함께 읽는다. 고정근무자 화면은 이 상태의 근무자에게도
  //   연장·종료 결정 action 을 그대로 열어 준다(gate 는 workEndDate/renewalDecision
  //   뿐이고 status 를 보지 않는다). CONFIRMED 만 세면 같은 사람이 한 화면에서는
  //   결정 대상이고 홈에서는 없는 사람이 된다 — 이 Phase 가 없애려는 바로 그 어긋남.
  const snap = await db.collection("applications")
    .where("businessId", "==", bizId)
    .where("status", "in", ["CONFIRMED", "CONTRACT_PENDING"])
    .where("workEndDate", "<", in16DaysTs)
    // [6.1 HOME-EXPIRING-01] resignStatus 추가 — 퇴사 승인/자동승인 건 제외용
    .select("type", "workEndDate", "actualResignDate", "terminationStatus",
      "resignStatus", "renewalDecision", "workDays")
    .get();

  // ── [RENEWAL-PROPOSAL-COMMITMENT] 응답 대기는 관리자의 할 일이 아니다 ──
  //
  //   관리자는 이미 결정하고 제안을 보냈다. 그 건을 계속 "계약 확인 필요"
  //   로 세면, 같은 일을 또 하라는 말이 된다.
  //
  //   Waiting ≠ Manager Action Required.
  //
  //   제안이 거절·철회·대체되거나 효력일이 지나면(derived STALE) 다시
  //   관리자의 결정이 필요하므로 자동으로 이 목록에 돌아온다.
  const candidateIds = snap.docs
    .filter((d) => d.data()["renewalDecision"] == null)
    .map((d) => d.id);
  //   판정 시각은 **지금**이다. todayMs(KST 자정)를 쓰면 오늘 아침
  //   근무 시작이 지나 이미 수락할 수 없게 된 제안을 여전히 응답 대기로
  //   세어, 관리자 화면에서 그 건이 사라진 채로 남는다.
  const waitingWorker =
    await srvOldAppsWithActiveProposal(candidateIds, new Date());

  let upcoming = 0;
  let expired = 0;
  for (const doc of snap.docs) {
    const d = doc.data();
    if (waitingWorker.has(doc.id)) continue;
    const isLong = d["type"] === "long_term" ||
      (Array.isArray(d["workDays"]) && (d["workDays"] as string[]).length > 0);
    if (!isLong) continue;
    // 이미 결정한 관계는 묻지 않는다 — EXTEND 든 TERMINATE 든.
    if (d["renewalDecision"]) continue;
    // [6.1 HOME-EXPIRING-01] ExpiringContractsScreen.isTerminationApproved와 동일 exclusion semantics:
    //   terminationStatus: APPROVED | AUTO_APPROVED
    //   resignStatus:      APPROVED | AUTO_APPROVED
    // 이전에는 terminationStatus=APPROVED만 체크 → resignStatus 및 AUTO_APPROVED 누락 → 홈 카운트 과다
    if (d["terminationStatus"] === "APPROVED" || d["terminationStatus"] === "AUTO_APPROVED") continue;
    if (d["resignStatus"]       === "APPROVED" || d["resignStatus"]       === "AUTO_APPROVED") continue;
    const endTs = (d["actualResignDate"] ?? d["workEndDate"]) as admin.firestore.Timestamp | undefined;
    if (!endTs) continue;
    // KST 달력 날짜로 비교한다 — ms 차이를 86400000 으로 나누면
    //   저장 규약(KST 자정 / UTC 자정)에 따라 하루가 밀린다.
    const endNum = srvKstDateNum(endTs.toDate());
    const todayNum = srvKstDateNum(new Date(todayMs));
    if (endNum < todayNum) expired++;
    else if (srvKstDaysBetween(todayNum, endNum) <= 15) upcoming++;
  }
  return {count: upcoming + expired, upcoming, expired};
}

/**
 * KST 날짜 숫자 두 개(YYYYMMDD) 사이의 일수. from <= to 를 가정한다.
 * @param {number} fromNum 시작 YYYYMMDD
 * @param {number} toNum 종료 YYYYMMDD
 * @return {number} 일수 차이
 */
function srvKstDaysBetween(fromNum: number, toNum: number): number {
  const parse = (n: number) =>
    Date.UTC(Math.floor(n / 10000), Math.floor((n % 10000) / 100) - 1, n % 100);
  return Math.round((parse(toNum) - parse(fromNum)) / 86400000);
}

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  srvHomeApproval,
  srvHomeUnsentContract,
  srvHomeUnpaidWage,
  srvHomeUnclosed,
  UnclosedQueueRow,
  srvUnclosedQueueForBiz,
  srvHomeWageChangeRequest,
  srvHomeSettlementRequest,
  srvHomeScheduleChangeRequest,
  srvHomeResignRequest,
  srvHomeExpiringContract,
};
