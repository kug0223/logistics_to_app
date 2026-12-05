// read_bundle/admin_home_bundle.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-04 S2-분할 · read_bundle/admin_home.ts 에서 나눔).
import {HttpsError, type CallableRequest} from "firebase-functions/v2/https";
import {Timestamp} from "firebase-admin/firestore";
import {srvHandleGetApplicationsByBiz} from "../application/queries";
import {srvHandleGetAdminAttendances} from "../attendance/reads";
import {
  srvHandleGetDayStaffingDetail,
  srvHandleGetStaffingReadiness,
  srvHomeKSTMidnight,
} from "../attendance/staffing";
import {srvReadLegalReadiness} from "../auth/legal";
import {requireAuth, authorizeBusiness, srvBizHasPerm, srvAdminScope, srvAuthorizeBusinesses, SrvBizPerm} from "../common/guard";
import {onCall} from "../common/callable";
import {serializeFirestoreData} from "../common/errors";
import {db} from "../common/firebase";
import {srvHandleGetEmployerSealReadiness} from "../contract/contracts";
import {srvHandleGetAdminTOs} from "../posting/to_reads";
import {srvAhbSettle} from "./shared";
import type {AhbResult} from "./shared";
import {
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
} from "./admin_home";

// ─── Main CF ─────────────────────────────────────────────────────────────────

/**
 * Admin Home Summary 단일 CF — 클라이언트 N×CF 호출 → 1회 호출로 대체
 *
 * BEFORE: N Firestore reads + ~10N CF calls (action summary only, N=businesses)
 * AFTER:  1 CF call (내부는 Admin SDK direct reads, HTTP overhead 없음)
 *
 * scope:     서버 결정 (client-supplied businessIds 신뢰 금지)
 * SubAdmin:  canManageWage / canManageContract / canManageTo gate 적용
 * "거짓 0": 쿼리 실패 시 available:false 반환 — 0과 "데이터 없음" 구분
 */
export const callableGetAdminHomeSummary = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  srvHandleGetAdminHomeSummary
);
/**
 * [BUNDLE1 · 관리자 홈 묶음] callableGetAdminHomeSummary 의 handler 본문 — **옮기기만 했다**(본문 한 글자도 바꾸지 않음).
 *   개별 endpoint 와 callableGetAdminHomeBundle 이 같은 함수를 부른다(권한·검증·응답이 갈라지지 않게).
 * @param {CallableRequest} request 요청(auth · data 만 쓴다)
 * @return {Promise<unknown>} 기존 endpoint 응답 그대로
 */
// eslint-disable-next-line @typescript-eslint/no-explicit-any
async function srvHandleGetAdminHomeSummary(request: CallableRequest<any>) {
    const uid = requireAuth(request);

    // 1. 사용자 문서 — role + businessIds 서버 결정
    const userSnap = await db.collection("users").doc(uid).get();
    if (!userSnap.exists) throw new HttpsError("not-found", "사용자를 찾을 수 없습니다.");
    const userData = userSnap.data()!;

    // [J01 · PH1D] 범위 = 후보(관리 목록 ∪ 두 배정 필드)마다 그 사업장과의 관계로 인가(srvAdminScope) — 역할 이름으로
    //   범위·플래그를 고르지 않는다. A 의 소유자이면서 B 의 하위 관리자면 A 는 전부, B 는 B 의 플래그만.
    //   하위 관리자 전용 계정은 selectedBusinessId 로 좁힐 수 있다(서버가 후보 안인지 확인 · 소유자 범위는 인자 무시).
    const {selectedBusinessId} = (request.data ?? {}) as {selectedBusinessId?: string};
    const {businessIds, authz: homeAuthz} = await srvAdminScope(uid, userData, selectedBusinessId);

    // 빈 scope → 전부 0 즉시 반환
    //
    // [FP-02] available 은 "쿼리가 성공했는가"다(거짓 0 방지용).
    //   관리 중인 사업장이 0개인 것은 **쿼리 실패가 아니라 정상 상태**다 —
    //   조회할 scope가 없을 뿐이고, 처리할 일도 실제로 0건이다.
    //   이전에는 available:false 로 반환해 클라이언트가 다섯 줄 모두
    //   '조회 실패'로 렌더했고, 갓 가입한 관리자의 첫 홈이 고장난 것처럼 보였다.
    //   available:true + count:0 으로 두면 클라이언트의 기존 규칙
    //   (available && count == 0 → 행 숨김)이 그대로 처리한다.
    //   실제 쿼리 실패는 아래 aggSimple 경로에서 계속 available:false 로 남는다.
    if (businessIds.length === 0) {
      const emptySimple = {available: true, count: 0, byBusiness: [] as unknown[]};
      return {
        scope: {businessCount: 0},
        actions: {
          approval:          {...emptySimple, overdueCount: 0},
          unsentContract:    emptySimple,
          unpaidWage:        {...emptySimple, overdueCount: 0, missingDueDateCount: 0},
          unclosed:          {...emptySimple, oldestDate: null as string | null},
          wageChangeRequest: emptySimple,
          settlementRequest: emptySimple,
          resignRequest:     {...emptySimple, soonCount: 0, manualReviewCount: 0},
          scheduleChangeRequest: emptySimple,
        },
        upcoming: {expiringContract: emptySimple},
        generatedAt: Date.now(),
      };
    }

    // 3. KST 오늘 자정
    const todayKSTMidnight = srvHomeKSTMidnight();
    const todayMs = todayKSTMidnight.getTime();

    // 4. 사업장별 병렬 조회
    interface BizResult {
      bizId: string;
      approval?:          {total: number; overdue: number};
      unsentContract?:    {count: number};
      unpaidWage?:        {count: number; overdue: number; missingDueDate: number};
      unclosed?:          {count: number; oldestDate: string | null};
      wageChangeRequest?: {count: number};
      settlementRequest?: {count: number};
      resignRequest?:     {count: number; soonCount: number; manualReviewCount: number};
      scheduleChange?:    {count: number};
      expiringContract?:  {count: number; upcoming: number; expired: number};
    }

    const bizResults: BizResult[] = await Promise.all(
      businessIds.map(async (bizId): Promise<BizResult> => {
        // 섹션별 capability — 그 사업장 관계 기준(소유자·adminIds·슈퍼관리자 = 전부 · 하위 관리자 = 그 사업장 플래그).
        const az       = homeAuthz.get(bizId)!;
        const canTo    = srvBizHasPerm(az, "canManageTo");
        const canWage  = srvBizHasPerm(az, "canManageWage");
        const canContr = srvBizHasPerm(az, "canManageContract");

        // [AH-V2-02B] 퇴사 요청은 canManageWorkers — 승인 callable과 동일 권한
        const canWork  = srvBizHasPerm(az, "canManageWorkers");

        const [appR, unsentR, unpaidR, unclosedR, wageChgR, settlR, resignR,
          schedR, expiringR] =
          await Promise.allSettled([
            canTo    ? srvHomeApproval(bizId, todayMs)            : Promise.resolve<undefined>(undefined),
            canContr ? srvHomeUnsentContract(bizId)               : Promise.resolve<undefined>(undefined),
            canWage  ? srvHomeUnpaidWage(bizId, todayMs)          : Promise.resolve<undefined>(undefined),
            canWage  ? srvHomeUnclosed(bizId, todayKSTMidnight)   : Promise.resolve<undefined>(undefined),
            canWage  ? srvHomeWageChangeRequest(bizId)            : Promise.resolve<undefined>(undefined),
            canWage  ? srvHomeSettlementRequest(bizId)            : Promise.resolve<undefined>(undefined),
            canWork  ? srvHomeResignRequest(bizId, todayKSTMidnight) : Promise.resolve<undefined>(undefined),
            canWork  ? srvHomeScheduleChangeRequest(bizId)        : Promise.resolve<undefined>(undefined),
            canContr ? srvHomeExpiringContract(bizId, todayMs)    : Promise.resolve<undefined>(undefined),
          ]);

        if (appR.status      === "rejected") console.error(`[adminHome] ${bizId} approval 실패:`, appR.reason);
        if (unsentR.status   === "rejected") console.error(`[adminHome] ${bizId} unsentContract 실패:`, unsentR.reason);
        if (unpaidR.status   === "rejected") console.error(`[adminHome] ${bizId} unpaidWage 실패:`, unpaidR.reason);
        if (unclosedR.status === "rejected") console.error(`[adminHome] ${bizId} unclosed 실패:`, unclosedR.reason);
        if (wageChgR.status  === "rejected") console.error(`[adminHome] ${bizId} wageChangeRequest 실패:`, wageChgR.reason);
        if (settlR.status    === "rejected") console.error(`[adminHome] ${bizId} settlementRequest 실패:`, settlR.reason);
        if (resignR.status   === "rejected") console.error(`[adminHome] ${bizId} resignRequest 실패:`, resignR.reason);
        if (schedR.status    === "rejected") console.error(`[adminHome] ${bizId} scheduleChange 실패:`, schedR.reason);
        if (expiringR.status === "rejected") console.error(`[adminHome] ${bizId} expiringContract 실패:`, expiringR.reason);

        return {
          bizId,
          approval:          appR.status      === "fulfilled" ? appR.value      : undefined,
          unsentContract:    unsentR.status   === "fulfilled" ? unsentR.value   : undefined,
          unpaidWage:        unpaidR.status   === "fulfilled" ? unpaidR.value   : undefined,
          unclosed:          unclosedR.status === "fulfilled" ? unclosedR.value : undefined,
          wageChangeRequest: wageChgR.status  === "fulfilled" ? wageChgR.value  : undefined,
          settlementRequest: settlR.status    === "fulfilled" ? settlR.value    : undefined,
          resignRequest:     resignR.status   === "fulfilled" ? resignR.value   : undefined,
          scheduleChange:    schedR.status    === "fulfilled" ? schedR.value    : undefined,
          expiringContract:  expiringR.status === "fulfilled" ? expiringR.value : undefined,
        };
      })
    );

    // 5. 집계 헬퍼
    // available: 권한 있는 사업장 중 하나라도 쿼리 실패(undefined)면 false
    // 권한 없는 사업장에서 undefined인 건 정상 (available 계산 제외)
    const hasBizPerm = (bizId: string, key: string) =>
      srvBizHasPerm(homeAuthz.get(bizId)!, key as SrvBizPerm);

    type SimpleSection = {available: boolean; count: number; byBusiness: Array<{businessId: string; count: number}>};
    const aggSimple = (
      permKey: string,
      getCount: (r: BizResult) => number | undefined
    ): SimpleSection => {
      let permCount = 0, successCount = 0, total = 0;
      const byBusiness: Array<{businessId: string; count: number}> = [];
      for (const r of bizResults) {
        if (!hasBizPerm(r.bizId, permKey)) continue;
        permCount++;
        const v = getCount(r);
        if (v !== undefined) {
          successCount++;
          total += v;
          if (v > 0) byBusiness.push({businessId: r.bizId, count: v});
        }
      }
      return {
        available: permCount > 0 && successCount === permCount,
        count: total,
        byBusiness,
      };
    };

    // approval (overdueCount 포함)
    const approvalByBiz: Array<{businessId: string; count: number; overdueCount: number}> = [];
    let approvalTotal = 0, approvalOverdue = 0;
    let appPermCount = 0, appSuccessCount = 0;
    for (const r of bizResults) {
      if (!hasBizPerm(r.bizId, "canManageTo")) continue;
      appPermCount++;
      if (!r.approval) continue;
      appSuccessCount++;
      approvalTotal  += r.approval.total;
      approvalOverdue += r.approval.overdue;
      if (r.approval.total > 0) {
        approvalByBiz.push({businessId: r.bizId, count: r.approval.total, overdueCount: r.approval.overdue});
      }
    }

    // unpaidWage (overdueCount + missingDueDateCount 포함)
    const unpaidByBiz: Array<{businessId: string; count: number; overdueCount: number; missingDueDateCount: number}> = [];
    let unpaidTotal = 0, unpaidOverdue = 0, unpaidMissing = 0;
    let unpaidPermCount = 0, unpaidSuccessCount = 0;
    for (const r of bizResults) {
      if (!hasBizPerm(r.bizId, "canManageWage")) continue;
      unpaidPermCount++;
      if (!r.unpaidWage) continue;
      unpaidSuccessCount++;
      unpaidTotal   += r.unpaidWage.count;
      unpaidOverdue += r.unpaidWage.overdue;
      unpaidMissing += r.unpaidWage.missingDueDate;
      if (r.unpaidWage.count > 0 || r.unpaidWage.missingDueDate > 0) {
        unpaidByBiz.push({
          businessId:          r.bizId,
          count:               r.unpaidWage.count,
          overdueCount:        r.unpaidWage.overdue,
          missingDueDateCount: r.unpaidWage.missingDueDate,
        });
      }
    }

    // unclosed (oldestDate 포함)
    const unclosedByBiz: Array<{businessId: string; count: number; oldestDate: string | null}> = [];
    let unclosedTotal = 0, unclosedOldest: string | null = null;
    let unclosedPermCount = 0, unclosedSuccessCount = 0;
    for (const r of bizResults) {
      if (!hasBizPerm(r.bizId, "canManageWage")) continue;
      unclosedPermCount++;
      if (!r.unclosed) continue;
      unclosedSuccessCount++;
      unclosedTotal += r.unclosed.count;
      if (r.unclosed.count > 0) {
        unclosedByBiz.push({businessId: r.bizId, count: r.unclosed.count, oldestDate: r.unclosed.oldestDate});
        if (r.unclosed.oldestDate) {
          if (!unclosedOldest || r.unclosed.oldestDate < unclosedOldest) {
            unclosedOldest = r.unclosed.oldestDate;
          }
        }
      }
    }

    // [AH-V2-02B] 자동 승인 임박 건수 합산.
    // 실패 사업장은 값이 없어 빠지며, 그 사실은 available:false가 전달한다.
    let resignSoonTotal = 0;
    let resignManualTotal = 0; // [4cbe · SERVER-MERGE-1 §3차]
    for (const r of bizResults) {
      if (!hasBizPerm(r.bizId, "canManageWorkers")) continue;
      resignSoonTotal += r.resignRequest?.soonCount ?? 0;
      resignManualTotal += r.resignRequest?.manualReviewCount ?? 0;
    }

    // [CORRECTION-EXPIRED-UNDECIDED-RENEWAL-ACTION-SURFACE]
    //   이미 만료된 건은 늦은 것이다 — 합계에 섞어만 두면 화면이 그것을
    //   "예정"이라고 부른다. 따로 세어 보낸다.
    let expiredContractTotal = 0;
    for (const r of bizResults) {
      if (!hasBizPerm(r.bizId, "canManageContract")) continue;
      expiredContractTotal += r.expiringContract?.expired ?? 0;
    }

    // 최종 결과 조립
    return {
      scope: {businessCount: businessIds.length},
      actions: {
        approval: {
          available:    appPermCount > 0 && appSuccessCount === appPermCount,
          count:        approvalTotal,
          overdueCount: approvalOverdue,
          byBusiness:   approvalByBiz,
        },
        unsentContract:    aggSimple("canManageContract", (r) => r.unsentContract?.count),
        unpaidWage: {
          available:           unpaidPermCount > 0 && unpaidSuccessCount === unpaidPermCount,
          count:               unpaidTotal,
          overdueCount:        unpaidOverdue,
          missingDueDateCount: unpaidMissing,
          byBusiness:          unpaidByBiz,
        },
        unclosed: {
          available:  unclosedPermCount > 0 && unclosedSuccessCount === unclosedPermCount,
          count:      unclosedTotal,
          oldestDate: unclosedOldest,
          byBusiness: unclosedByBiz,
        },
        wageChangeRequest: aggSimple("canManageWage",    (r) => r.wageChangeRequest?.count),
        settlementRequest: aggSimple("canManageWage",    (r) => r.settlementRequest?.count),
        resignRequest: {...aggSimple("canManageWorkers",
          (r) => r.resignRequest?.count), soonCount: resignSoonTotal, manualReviewCount: resignManualTotal},
        scheduleChangeRequest: aggSimple("canManageWorkers",
          (r) => r.scheduleChange?.count),
      },
      upcoming: {
        expiringContract: {
          ...aggSimple("canManageContract", (r) => r.expiringContract?.count),
          expiredCount: expiredContractTotal,
        },
      },
      generatedAt: Date.now(),
    };
}

// ─── Admin 마감 필요 Action Queue ────────────────────────────────────────────
/**
 * UnclosedActionQueueScreen용 — business×workDate 미마감 항목 목록 반환
 *
 * canonical unit: business × workDate (1건 = 한 사업장의 한 근무일)
 * close condition: srvUnclosedQueueForBiz (= srvHomeUnclosed L24996 동일)
 * scope: 서버 결정 (client-supplied IDs 신뢰 금지)
 * SubAdmin: canManageWage 권한 사업장만 포함
 * sort: workDate ASC (oldest first) — 정렬은 서버가 수행
 * cap: ROW_CAP(500) 초과 시 available:false (silent truncation 금지)
 *
 * KNOWN LIMITATION:
 *   open-ended 장기 근로자(endDate 없음)는 srvHomeUnclosed와 동일하게 skip.
 *   Home이 LEGACY _loadUnclosedDaysCount()를 사용하는 동안, 해당 케이스에서
 *   Home count(포함) vs Queue count(미포함)가 미미하게 다를 수 있음.
 *   PHASE 3에서 Home → AdminHomeSummaryService 전환 시 해소 예정.
 */
export const callableGetUnclosedActionQueue = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const uid = requireAuth(request);

    // 1. 사용자 문서 — role + businessIds 서버 결정 (callableGetAdminHomeSummary와 동일 패턴)
    const userSnap = await db.collection("users").doc(uid).get();
    if (!userSnap.exists) throw new HttpsError("not-found", "사용자를 찾을 수 없습니다.");
    const userData = userSnap.data()!;

    // [J01] 범위 = 후보마다 관계로 인가 — 하위 관리자는 canManageWage 사업장만(callableGetAdminHomeSummary 와 같은 장치).
    const {businessIds: permittedBizIds} = await srvAdminScope(uid, userData, undefined, {perm: "canManageWage"});

    if (permittedBizIds.length === 0) {
      return {available: true, rows: [] as UnclosedQueueRow[], hasMore: false};
    }

    // 3. 사업장명 일괄 조회 (display용)
    const bizSnaps = await Promise.all(
      permittedBizIds.map((id) => db.collection("businesses").doc(id).get())
    );
    const bizNames: Record<string, string> = {};
    bizSnaps.forEach((snap) => {
      bizNames[snap.id] = (snap.data()?.["name"] as string) ?? snap.id;
    });

    // 4. KST 오늘 자정
    const todayKSTMidnight = srvHomeKSTMidnight();
    const todayMs = todayKSTMidnight.getTime();

    // 5. 사업장별 병렬 조회
    const ROW_CAP = 500;
    const allRows: UnclosedQueueRow[] = [];
    let anyFailed = false;

    const bizResultsSettled = await Promise.allSettled(
      permittedBizIds.map((bizId) =>
        srvUnclosedQueueForBiz(bizId, todayKSTMidnight, todayMs, bizNames[bizId])
      )
    );

    for (const result of bizResultsSettled) {
      if (result.status === "rejected") {
        console.error("[unclosedQueue] 사업장 조회 실패:", result.reason);
        anyFailed = true;
      } else {
        allRows.push(...result.value);
      }
    }

    // cap 초과 또는 쿼리 실패 → available:false (거짓 0 / 거짓 count 금지)
    if (anyFailed || allRows.length > ROW_CAP) {
      return {
        available:  false,
        rows:       [] as UnclosedQueueRow[],
        hasMore:    false,
        error:      allRows.length > ROW_CAP ? "ROW_CAP_EXCEEDED" : "QUERY_FAILED",
      };
    }

    // 6. oldest first 정렬 (workDateStr YYYY-MM-DD 사전순 = 날짜순)
    allRows.sort((a, b) => a.workDateStr.localeCompare(b.workDateStr));

    return {available: true, rows: allRows, hasMore: false};
  }
);

// ═══════════════════════════════════════════════════════════════════════════════
// [BUNDLE1 · 2026-12-02] 관리자 홈 묶음 — callableGetAdminHomeBundle
//
//   관리자 홈 첫 화면이 따로 부르던 callable 7종 + 클라이언트 Firestore 직접 읽기(사업장 · 공고 준비 · 근무시간 ·
//   공고 목록 flex 슬롯)를 **한 번의 호출**로 묶는다. 콜드 노출을 함수 N개 → 1개로 줄이는 것이 목적이다.
//
//   · 인증 · App Check · 탈퇴 fence = 공통 onCall 래퍼가 handler 앞에서 1회. 실패 = 요청 전체 오류.
//   · 각 섹션은 **기존 endpoint 의 handler 본문 그대로**(srvHandle*)를 같은 auth 로 부른다 — 권한 판정(assertBizAdmin ·
//     하위 관리자 권한별 거절) · 입력 검증 · 응답 형태가 개별 호출과 같다. HTTP 재호출 0. 기존 개별 callable 은 그대로 둔다
//     (다이얼로그 · 구앱 호환).
//   · 섹션 결과: 성공 {ok:true, data: 기존 응답 그대로} · 실패 {ok:false, code[, message]}. 실패를 빈 목록/0 으로 바꾸지 않는다
//     (data 키 자체가 없다 · U304b-C '진짜 0 vs 실패' 유지). 사업장별 섹션은 사업장마다 따로 성공/실패한다.
//   · 클라이언트 직접 읽기를 옮긴 섹션(businesses · readiness · templates · workDetailTimes · flexSlots)은 **판정하지 않고 원자료만**
//     돌려준다 — 판정(준비 상태 · 근무시간 맵 · 슬롯 해석)은 앱의 같은 함수가 한다(의미가 갈라지지 않게).
//   · 읽기 전용. allSettled 로 요청한 섹션을 모두 기다린다(섹션 timeout race 0 — 판정289 C289-06 ④와 같은 이유).
//   · 응답에 uid · generation(앱이 보낸 표식 그대로) · serverTimeMs 를 싣는다 — 앱이 다른 계정/옛 세대의 늦은 응답을 버린다.
// ═══════════════════════════════════════════════════════════════════════════════
export const callableGetAdminHomeBundle = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  srvAdminHomeBundle
);
const AHB_SECTIONS = [
  "summary", "staffing", "businesses", "units", "attendance", "readiness", "adminTOs", "legalReadiness",
] as const;
type AhbSection = typeof AHB_SECTIONS[number];
const AHB_MAX_BIZ = 30;
const AHB_ROSTER_MAX_PAGES = 50;
const AHB_FLEX_MAX_TOS = 40;
const AHB_FLEX_MAX_DOCS = 4000;
const AHB_FLEX_PROBE = 501; // 앱 _kFlexSlotProbeLimit(= kMaxFlexSlotsPerTO 500 + 1)과 같다

/**
 * 문자열 id 목록 검증(중복 0 · 길이 상한).
 * @param {unknown} v 입력
 * @param {string} label 이름
 * @return {string[]} 목록
 */
function srvAhbIds(v: unknown, label: string): string[] {
  if (v === undefined || v === null) return [];
  if (!Array.isArray(v) || v.length > AHB_MAX_BIZ ||
      v.some((x) => typeof x !== "string" || x.length === 0 || x.length > 128 || x.includes("/")) ||
      new Set(v).size !== v.length) {
    throw new HttpsError("invalid-argument", `${label} 가 올바르지 않습니다.`);
  }
  return v as string[];
}

/**
 * callableGetApplicationsByBiz 를 끝까지 읽는다 — 앱 fetchApplicationsByBizPaged 와 같은 규칙(hasMore · lastDocId · 상한 초과 = 오류).
 * @param {CallableRequest} request 원 요청(auth 재사용)
 * @param {Record<string, unknown>} params 조회 인자
 * @return {Promise<unknown[]>} 지원서 원자료(기존 응답의 applications 항목 그대로)
 */
// eslint-disable-next-line @typescript-eslint/no-explicit-any
async function srvAhbAppsPaged(request: CallableRequest<any>, params: Record<string, unknown>): Promise<unknown[]> {
  const out: unknown[] = [];
  let cursor: string | undefined;
  for (let page = 0; page < AHB_ROSTER_MAX_PAGES; page++) {
    const data = {...params, ...(cursor ? {startAfterDocId: cursor} : {})};
    const r = await srvHandleGetApplicationsByBiz({...request, data}) as
      {applications?: unknown[]; hasMore?: boolean; lastDocId?: string};
    out.push(...(r.applications ?? []));
    if (r.hasMore !== true) return out;
    if (!r.lastDocId) return out;
    cursor = r.lastDocId;
  }
  throw new HttpsError("resource-exhausted", "확정 명단이 너무 많아 한 번에 읽지 못했습니다.");
}

/**
 * 공고 준비 판정의 원자료(앱 BusinessPostingReadiness.forBusiness 가 직접 읽던 것) — 판정은 앱이 한다.
 *   권한: 앱 gate 와 같은 경계(소유자·관리자 = 허용 · 하위 관리자 = 그 사업장 canManageTo).
 *   사업주 문서: 앱은 호출자가 사업주(또는 SUPER_ADMIN)일 때만 users/{owner} 를 읽을 수 있었다(규칙) — 같은 조건에서만 읽고,
 *   그 밖은 앱이 쓰던 서버 판정(callableGetEmployerSealReadiness handler)으로 날인 유무만 본다(실패 = null = 모름).
 * @param {CallableRequest} request 원 요청
 * @param {string} callerUid 호출자
 * @param {string} bizId 사업장
 * @return {Promise<object>} 원자료
 */
// eslint-disable-next-line @typescript-eslint/no-explicit-any
async function srvAhbReadinessFacts(request: CallableRequest<any>, callerUid: string, bizId: string) {
  // [J01] 사업장 관계 + canManageTo(역할 이름으로 건너뛰지 않는다).
  const {relation: rel, bizData} = await authorizeBusiness(callerUid, bizId,
    {perm: "canManageTo"});
  const ownerId = (bizData?.ownerId as string | undefined) ?? "";
  const ownerP = (async (): Promise<{license: boolean; seal: boolean | null}> => {
    if (ownerId && (rel === "owner" || rel === "superAdmin")) {
      try {
        const o = (await db.collection("users").doc(ownerId).get()).data();
        const path = o?.businessLicenseImagePath;
        const url = o?.businessLicenseImageUrl;
        const license = (typeof path === "string" && path.length > 0) || (typeof url === "string" && url.length > 0);
        const seal = typeof o?.sealBase64 === "string" && (o.sealBase64 as string).length > 0;
        return {license, seal};
      } catch (e) {
        console.warn("[adminHomeBundle] 사업주 문서 읽기 실패 — 서버 날인 판정으로");
      }
    }
    try {
      const r = await srvHandleGetEmployerSealReadiness({...request, data: {businessId: bizId}}) as
        {employerSealReady?: unknown};
      return {license: false, seal: typeof r.employerSealReady === "boolean" ? r.employerSealReady : null};
    } catch (e) {
      return {license: false, seal: null};
    }
  })();
  const wtP = db.collection("businesses").doc(bizId).collection("workTypes")
    .where("isActive", "==", true).orderBy("displayOrder").limit(100).get()
    .then((s) => ({ok: true, docs: s.docs.map((d) => ({id: d.id, ...serializeFirestoreData(d.data())}))}),
      () => ({ok: false}));
  const [owner, workTypes] = await Promise.all([ownerP, wtP]);
  return {ownerLegacyLicense: owner.license, employerSeal: owner.seal, workTypes};
}

/**
 * 계약서 템플릿 종류(앱 ContractTemplateService.getTemplates 가 직접 읽던 것 · 최신 100) — 해석 가능 여부와 종류만.
 *   앱 해석(tryFromFirestore)이 버리는 문서(createdAt 결측 · 종류 타입 오류)는 ok:false 로 표시한다.
 * @param {string} callerUid 호출자
 * @param {string} bizId 사업장
 * @return {Promise<object>} {types:[{t, ok}]}
 */
async function srvAhbTemplateTypes(callerUid: string, bizId: string) {
  // [J01] 사업장 관계 + canManageTo(역할 이름으로 건너뛰지 않는다).
  await authorizeBusiness(callerUid, bizId, {perm: "canManageTo"});
  const s = await db.collection("businesses").doc(bizId).collection("contract_templates")
    .orderBy("createdAt", "desc").limit(100).select("templateType", "createdAt").get();
  return {
    types: s.docs.map((d) => {
      const t = d.get("templateType");
      const ok = d.get("createdAt") instanceof Timestamp && (t === undefined || t === null || typeof t === "string");
      return {t: typeof t === "string" ? t : null, ok};
    }),
  };
}

/**
 * 근무시간 맵의 원자료(앱 WorkDetailTimeService.load 가 직접 읽던 슬롯 · 공고 문서의 workDetails) — 맵 구성은 앱이 한다.
 *   대상 = 이미 권한 확인된 확정 명단(확정 · 계약 대기)의 (toId, slotId) 와 slotId 없는 toId. 공고 문서는 마스터 폴백용으로도 함께.
 * @param {unknown[]} apps 명단 원자료
 * @return {Promise<object>} {slots: {"toId/slotId": {wd}|null}, tos: {toId: {wd}|null}}
 */
async function srvAhbWorkDetailRaw(apps: unknown[]) {
  const pairs = new Set<string>();
  const toIds = new Set<string>();
  for (const a of apps) {
    if (!a || typeof a !== "object") continue;
    const m = a as Record<string, unknown>;
    if (m["status"] !== "CONFIRMED" && m["status"] !== "CONTRACT_PENDING") continue;
    const toId = m["toId"];
    if (typeof toId !== "string" || toId.length === 0 || toId.includes("/")) continue;
    const slotId = m["slotId"];
    toIds.add(toId);
    if (typeof slotId === "string" && slotId.length > 0 && !slotId.includes("/")) pairs.add(`${toId}/${slotId}`);
  }
  const pairList = [...pairs];
  const toList = [...toIds];
  const [slotSnaps, toSnaps] = await Promise.all([
    pairList.length ? db.getAll(...pairList.map((k) => {
      const [t, s] = k.split("/");
      return db.collection("tos").doc(t).collection("slots").doc(s);
    })) : Promise.resolve([] as FirebaseFirestore.DocumentSnapshot[]),
    toList.length ? db.getAll(...toList.map((t) => db.collection("tos").doc(t))) :
      Promise.resolve([] as FirebaseFirestore.DocumentSnapshot[]),
  ]);
  const wdOf = (s: FirebaseFirestore.DocumentSnapshot) => {
    if (!s.exists) return null;
    const wd = s.get("workDetails");
    return {wd: Array.isArray(wd) ? wd.map((x) => (x && typeof x === "object" ?
      serializeFirestoreData(x as Record<string, unknown>) : x)) : null};
  };
  const slots: Record<string, unknown> = {};
  pairList.forEach((k, i) => slots[k] = wdOf(slotSnaps[i]));
  const tos: Record<string, unknown> = {};
  toList.forEach((k, i) => tos[k] = wdOf(toSnaps[i]));
  return {slots, tos};
}

/**
 * 공고 목록의 flex 슬롯 원자료(앱 FirestoreService.loadFlexSlots 가 직접 읽던 것 · 같은 정렬 · 같은 상한+1).
 *   대상 = 받은 공고 중 flex · 수동 마감 아님(앱 WorkforceController 와 같은 거름). 공고 수·문서 수 상한을 넘는 공고는
 *   빼고 보낸다(그 공고는 앱이 원래대로 직접 읽는다 — 정보 손실 0).
 * @param {unknown[]} items callableGetAdminTOs 응답 items
 * @return {Promise<object>} {toId: [{id, ...data}]}
 */
async function srvAhbFlexSlots(items: unknown[]) {
  const flex = items.filter((x) => {
    if (!x || typeof x !== "object") return false;
    const m = x as Record<string, unknown>;
    return m["type"] === "flex" && m["isManualClosed"] !== true && typeof m["id"] === "string";
  }).slice(0, AHB_FLEX_MAX_TOS).map((x) => (x as Record<string, unknown>)["id"] as string);
  const r = await srvReadFlexSlotsRaw(flex);
  const out: Record<string, unknown[]> = {};
  for (const id of flex) {
    const x = r[id];
    if (x && x.ok) out[id] = x.slots; // 실패·상한 밖 공고는 빼고 보낸다 — 앱이 직접 읽어 같은 오류 경로를 탄다
  }
  return out;
}

/** srvReadFlexSlotsRaw 항목 결과 — 실패를 빈 목록으로 바꾸지 않는다. */
type SrvFlexSlotsItem =
  | {ok: true; slots: unknown[]; probeFull: boolean}
  | {ok: false; code: "unavailable" | "resource-exhausted" | "not-found"};

/**
 * [J10] flex 공고 슬롯 원자료 읽기(쓰기 0) — 앱 FirestoreService.loadFlexSlots 와 같은 정렬(date) · 같은 상한+1(AHB_FLEX_PROBE).
 *   **인가된 toId 만** 넘긴다(호출자가 사업장·소속을 확인). 문서 합계 AHB_FLEX_MAX_DOCS 를 넘기는 공고는 resource-exhausted.
 * @param {string[]} toIds 이미 인가·소속 확인된 공고 id(≤ AHB_FLEX_MAX_TOS)
 * @return {Promise<Record<string, SrvFlexSlotsItem>>} 공고별 결과
 */
async function srvReadFlexSlotsRaw(toIds: string[]): Promise<Record<string, SrvFlexSlotsItem>> {
  const snaps = await Promise.all(toIds.map((id) =>
    db.collection("tos").doc(id).collection("slots").orderBy("date").limit(AHB_FLEX_PROBE).get()
      .then((s) => s, () => null)));
  const out: Record<string, SrvFlexSlotsItem> = {};
  let total = 0;
  toIds.forEach((id, i) => {
    const s = snaps[i];
    if (!s) {
      out[id] = {ok: false, code: "unavailable"};
      return;
    }
    if (total + s.docs.length > AHB_FLEX_MAX_DOCS) {
      out[id] = {ok: false, code: "resource-exhausted"};
      return;
    }
    total += s.docs.length;
    out[id] = {
      ok: true,
      slots: s.docs.map((d) => ({id: d.id, ...serializeFirestoreData(d.data())})),
      probeFull: s.docs.length >= AHB_FLEX_PROBE,
    };
  });
  return out;
}

/**
 * [J10 · 읽기 묶음 항목 `flexSlotsView`] 공고별 flex 슬롯 원자료(쓰기 0).
 *   입력 {businessId, toIds: string[](1–AHB_FLEX_MAX_TOS · 중복 0 · '/' 없음)}.
 *   인가 = 요청 사업장 관계 + canManageTo(공고 목록 callableGetAdminTOs 와 같은 경계) → 각 공고 문서를 읽어
 *   **실제 소속(tos.businessId)이 요청 사업장인 것만** 읽는다. 없는 공고·다른 사업장 공고는 같은 not-found(존재 노출 0).
 *   응답 {results: {toId: {ok:true, slots, probeFull} | {ok:false, code}}} — 항목 실패는 빈 목록이 아니다(앱은 그 공고만 직접 읽는다).
 *   전체 거절: 인증 없음 · 형식/상한 위반(invalid-argument) · 사업장 인가 거절(permission-denied/not-found).
 * @param {CallableRequest} request 원 요청
 * @return {Promise<object>} {results}
 */
// eslint-disable-next-line @typescript-eslint/no-explicit-any
async function srvHandleFlexSlotsView(request: CallableRequest<any>) {
  const uid = requireAuth(request);
  const d = (request.data ?? {}) as Record<string, unknown>;
  const businessId = d["businessId"];
  if (typeof businessId !== "string" || businessId.length === 0 || businessId.length > 128 || businessId.includes("/")) {
    throw new HttpsError("invalid-argument", "businessId 가 올바르지 않습니다.");
  }
  const raw = d["toIds"];
  if (!Array.isArray(raw) || raw.length === 0 || raw.length > AHB_FLEX_MAX_TOS ||
      raw.some((x) => typeof x !== "string" || x.length === 0 || x.length > 128 || x.includes("/")) ||
      new Set(raw).size !== raw.length) {
    throw new HttpsError("invalid-argument", "toIds 가 올바르지 않습니다.");
  }
  const toIds = raw as string[];
  await authorizeBusiness(uid, businessId, {perm: "canManageTo"});
  const toSnaps = await db.getAll(...toIds.map((t) => db.collection("tos").doc(t)));
  const owned = toIds.filter((_, i) => toSnaps[i].exists && toSnaps[i].get("businessId") === businessId);
  const read = await srvReadFlexSlotsRaw(owned);
  const results: Record<string, SrvFlexSlotsItem> = {};
  for (const t of toIds) results[t] = read[t] ?? {ok: false, code: "not-found"};
  return {results};
}

const SRV_WT_VIEW_MAX = 100;

/**
 * [J10 · 읽기 묶음 항목 `workTypesView`] 사업장 업무 유형(활성 · displayOrder 순 · 최대 SRV_WT_VIEW_MAX) — 쓰기 0.
 *   입력 {businessId}. 인가 = 요청 사업장 관계(소유자·adminIds·슈퍼관리자·현재 하위 관리자 · 목적 플래그 없음 —
 *   업무 유형 읽기 범위는 규칙상 로그인 사용자 전체라 그보다 좁다). 사업주 서류·날인 등 다른 원자료는 싣지 않는다.
 *   응답 {workTypes:[{id, ...}], truncated} — truncated=true 면 상한을 넘었다(앱은 직접 읽기로 되돌아간다).
 *   읽기 실패는 오류(unavailable 등)로 — 빈 목록으로 바꾸지 않는다.
 * @param {CallableRequest} request 원 요청
 * @return {Promise<object>} {workTypes, truncated}
 */
// eslint-disable-next-line @typescript-eslint/no-explicit-any
async function srvHandleWorkTypesView(request: CallableRequest<any>) {
  const uid = requireAuth(request);
  const businessId = ((request.data ?? {}) as Record<string, unknown>)["businessId"];
  if (typeof businessId !== "string" || businessId.length === 0 || businessId.length > 128 || businessId.includes("/")) {
    throw new HttpsError("invalid-argument", "businessId 가 올바르지 않습니다.");
  }
  await authorizeBusiness(uid, businessId);
  const s = await db.collection("businesses").doc(businessId).collection("workTypes")
    .where("isActive", "==", true).orderBy("displayOrder").limit(SRV_WT_VIEW_MAX + 1).get();
  const docs = s.docs.slice(0, SRV_WT_VIEW_MAX);
  return {
    workTypes: docs.map((x) => ({id: x.id, ...serializeFirestoreData(x.data())})),
    truncated: s.docs.length > SRV_WT_VIEW_MAX,
  };
}

/**
 * 관리자 홈 묶음 본체.
 * @param {CallableRequest} request 원 요청
 * @return {Promise<object>} 묶음 응답
 */
// eslint-disable-next-line @typescript-eslint/no-explicit-any
async function srvAdminHomeBundle(request: CallableRequest<any>) {
  const uid = requireAuth(request);
  const raw = request.data;
  if (raw !== undefined && raw !== null && (typeof raw !== "object" || Array.isArray(raw))) {
    throw new HttpsError("invalid-argument", "요청 형식이 올바르지 않습니다.");
  }
  const req = (raw ?? {}) as Record<string, unknown>;
  const s = req["sections"];
  if (!Array.isArray(s) || s.length === 0 || s.length > AHB_SECTIONS.length ||
      s.some((x) => typeof x !== "string" || !(AHB_SECTIONS as readonly string[]).includes(x)) ||
      new Set(s).size !== s.length) {
    throw new HttpsError("invalid-argument", "sections 가 올바르지 않습니다.");
  }
  const sections = new Set(s as AhbSection[]);
  const g = req["generation"];
  if (g !== undefined && g !== null && !(typeof g === "string" && g.length <= 64)) {
    throw new HttpsError("invalid-argument", "generation 이 올바르지 않습니다.");
  }
  const generation = (g ?? null) as string | null;
  const sel = req["selectedBusinessId"];
  if (sel !== undefined && sel !== null && !(typeof sel === "string" && sel.length > 0 && sel.length <= 128)) {
    throw new HttpsError("invalid-argument", "selectedBusinessId 가 올바르지 않습니다.");
  }
  const selectedBusinessId = (sel ?? null) as string | null;
  const businessIds = srvAhbIds(req["businessIds"], "businessIds");
  const toScopeIds = srvAhbIds(req["adminTOsBusinessIds"], "adminTOsBusinessIds");
  const nowMs = Date.now();
  const dayStartMs = req["dayStartMs"];
  const dayEndMs = req["dayEndMs"];
  const needsDay = sections.has("units") || sections.has("attendance");
  if (needsDay) {
    if (typeof dayStartMs !== "number" || !Number.isSafeInteger(dayStartMs) ||
        typeof dayEndMs !== "number" || !Number.isSafeInteger(dayEndMs) ||
        dayEndMs <= dayStartMs || dayEndMs - dayStartMs > 26 * 3600 * 1000 ||
        Math.abs(dayStartMs - nowMs) > 3 * 24 * 3600 * 1000) {
      throw new HttpsError("invalid-argument", "dayStartMs/dayEndMs 가 올바르지 않습니다.");
    }
  }

  let userSnapP: Promise<FirebaseFirestore.DocumentSnapshot> | null = null;
  const getUserSnap = () => (userSnapP ??= db.collection("users").doc(uid).get());
  const scoped = (data: unknown) => ({...request, data});
  const selData = selectedBusinessId ? {selectedBusinessId} : {};

  // ── 사업장 목록 — 앱이 직접 읽던 businesses/{id}(호출자 자신의 사업장 목록에 있는 id 만) ──
  const bizP: Promise<{id: string; data: Record<string, unknown>}[]> = (async () => {
    if (businessIds.length === 0) return [];
    // [J01] 요청한 id 마다 그 사업장과의 관계(소유자·adminIds·슈퍼관리자 · 하위 관리자 = 두 배정 필드 + 현재 멤버 행)로
    //   인가한다 — 관리 목록(managedBusinessIds)은 클라이언트가 쓰는 값이라 인가 근거가 아니다. 하나라도 관계가 없으면 거절
    //   (지금 그대로). 없는 사업장은 예전처럼 목록에서 빠진다.
    const u = (await getUserSnap()).data() ?? {};
    const res = await srvAuthorizeBusinesses(uid, u, businessIds);
    const list: {id: string; data: Record<string, unknown>}[] = [];
    for (const id of businessIds) {
      const r = res.get(id);
      if (r instanceof HttpsError) {
        if (r.code === "not-found") continue;
        throw new HttpsError("permission-denied", "해당 사업장에 대한 권한이 없습니다.");
      }
      if (r?.bizData) list.push({id, data: serializeFirestoreData(r.bizData)});
    }
    return list;
  })();
  bizP.catch(() => undefined);

  const tasks: Array<Promise<void>> = [];
  const out: Record<string, unknown> = {};
  const put = (k: string, p: Promise<unknown>) => tasks.push(srvAhbSettle(p, k).then((r) => {
    out[k] = r;
  }));
  if (sections.has("summary")) put("summary", srvHandleGetAdminHomeSummary(scoped(selData)));
  if (sections.has("staffing")) put("staffing", srvHandleGetStaffingReadiness(scoped(selData)));
  if (sections.has("legalReadiness")) put("legalReadiness", srvReadLegalReadiness(uid, getUserSnap));
  if (sections.has("businesses")) put("businesses", bizP.then((list) => ({businesses: list.map((b) => ({id: b.id, ...b.data}))})));
  if (sections.has("adminTOs")) {
    put("adminTOs", (async () => {
      const r = await srvHandleGetAdminTOs(scoped({activeOnly: false, closedOnly: false, businessIds: toScopeIds})) as
        {items?: unknown[]};
      // 슬롯은 덤이다 — 실패해도 목록은 그대로(빠진 공고는 앱이 직접 읽는다)
      let flexSlots: Record<string, unknown[]> = {};
      try {
        flexSlots = await srvAhbFlexSlots(r.items ?? []);
      } catch (e) {
        console.warn("[adminHomeBundle] flex 슬롯 원자료 생략");
      }
      return {...r, flexSlots};
    })());
  }

  // ── 사업장별 섹션 ──
  const perBiz: Record<string, Record<string, AhbResult>> = {};
  const wantPerBiz = sections.has("units") || sections.has("attendance") || sections.has("readiness");
  let rosterAll: Promise<unknown[]> = Promise.resolve([]);
  if (wantPerBiz) {
    tasks.push((async () => {
      let list: {id: string}[];
      try {
        list = await bizP;
      } catch (e) {
        return; // 사업장 목록 실패 = 앱도 사업장별 조회를 하지 않는다(사업장 섹션이 실패를 말한다)
      }
      const rosterPs: Promise<unknown[]>[] = [];
      await Promise.all(list.map(async ({id}) => {
        const one: Record<string, AhbResult> = {};
        perBiz[id] = one;
        const ps: Promise<void>[] = [];
        const add = (k: string, p: Promise<unknown>) => ps.push(srvAhbSettle(p, `${k}:${id}`).then((r) => {
          one[k] = r;
        }));
        if (sections.has("units")) {
          add("units", srvHandleGetDayStaffingDetail(scoped({businessId: id, dateMs: dayStartMs})));
        }
        if (sections.has("attendance")) {
          add("attendance", srvHandleGetAdminAttendances(scoped({businessId: id, startMs: dayStartMs, endMs: dayEndMs})));
          const rosterP = Promise.all([
            srvAhbAppsPaged(request, {businessId: id, workDateGteMs: dayStartMs, workDateLtMs: dayEndMs,
              purpose: "workerOperation", limit: 2000}),
            srvAhbAppsPaged(request, {businessId: id, workEndDateGteMs: dayStartMs,
              purpose: "workerOperation", limit: 2000}),
          ]);
          rosterPs.push(rosterP.then(([a, b]) => [...a, ...b], () => []));
          add("roster", rosterP.then(([shortApps, longApps]) => ({short: shortApps, long: longApps})));
        }
        if (sections.has("readiness")) {
          add("readiness", srvAhbReadinessFacts(request, uid, id));
          add("templates", srvAhbTemplateTypes(uid, id));
        }
        await Promise.all(ps);
      }));
      // rosterPs 는 위 map 안에서 동기로 채워진다(첫 await 전) — 여기서 모두 끝나 있다.
      rosterAll = Promise.all(rosterPs).then((x) => x.flat());
    })());
  }
  await Promise.all(tasks);
  if (sections.has("attendance")) {
    out["workDetailTimes"] = await srvAhbSettle(rosterAll.then((apps) => srvAhbWorkDetailRaw(apps)), "workDetailTimes");
  }
  out["perBusiness"] = perBiz;
  const partial = Object.values(out).some((r) => (r as AhbResult)?.ok === false) ||
    Object.values(perBiz).some((m) => Object.values(m).some((r) => r.ok === false));
  return {
    version: 1, uid, generation, serverTimeMs: nowMs,
    dayStartMs: needsDay ? dayStartMs : null, dayEndMs: needsDay ? dayEndMs : null,
    sections: out, partial,
  };
}

export {srvHandleFlexSlotsView, srvHandleWorkTypesView};
