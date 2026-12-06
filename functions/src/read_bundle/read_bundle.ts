// read_bundle/read_bundle.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {HttpsError, type CallableRequest} from "firebase-functions/v2/https";
import {srvHandleGetApplicationsByBiz, srvHandleGetMyApplications, srvHandleGetUnsentApplicationsByBiz} from "../application/queries";
import {srvHandleGetMyConfirmedReassignmentProposals} from "../application/reassignment";
import {srvHandleGetAdminAttendances, srvHandleGetMyMonthlyAttendances} from "../attendance/reads";
import {srvHandleGetDayStaffingDetail} from "../attendance/staffing";
import {srvHandleGetMyBusiness} from "../business/lifecycle";
import {onCall} from "../common/callable";
import {srvHandleGetMyContracts} from "../contract/contracts";
import {srvHandleGetContractsByBiz} from "../contract/contract_files";
import {srvHandleFlexSlotsView, srvHandleWorkTypesView} from "./admin_home_bundle";
import {srvHandleGetAdminTOs, srvHandleGetPostingQuotaSummary, srvHandleGetPublishedTOsPaged} from "../posting/to_reads";
import {srvIdCardAccessBatchRead} from "../profile/idcard_access";
import {srvHandleGetUsersBatch} from "../profile/users";
import {srvAhbSettle} from "./shared";
import type {AhbResult} from "./shared";
import {srvHandleGetPayrollMonthLedgerCounts, srvHandleGetPayrollSummaries} from "../wage/payroll";
import {requireAuth} from "../common/guard";

/**
 * [bundle7] 읽기 묶음 항목 `idCardAccessBatchView` — 판정만(쓰기 0). 응답 = 개별 endpoint 응답.
 *   만료 승인 문서의 저장 상태 정리는 개별 endpoint(앱이 묶음 결과에 만료가 있으면 1회 비동기 호출)와
 *   자정 processExpiredIdCardAccess 가 맡는다. 표시('expired')는 읽는 시점 계산이라 두 경로가 같다.
 * @param {CallableRequest} request 원 요청
 * @return {Promise<object>} {requests}
 */
// eslint-disable-next-line @typescript-eslint/no-explicit-any
async function srvHandleIdCardAccessBatchView(request: CallableRequest<any>) {
  const r = await srvIdCardAccessBatchRead(request);
  return {requests: r.requests};
}

// ─────────────────────────────────────────────────────────────────────────────
// [bundle3 · 2026-12-02] 읽기 묶음 — callableGetReadBundle
//   탭·다이얼로그 첫 진입에서 앱이 따로따로 부르던 **읽기 전용** callable 여러 개를 한 왕복으로 받는다.
//   항목마다 기존 endpoint 의 handler(srvHandle*)를 **그대로** 같은 auth 로 부른다 — 권한·검증·응답이 개별 호출과 같다.
//   항목 결과 = {ok:true,data}(기존 응답 그대로) | {ok:false,code[,message]}(기존 오류 code) — 실패를 빈 값으로 바꾸지 않는다.
//   앱은 같은 이름·같은 인자의 호출이 나갈 때 그 결과를 한 번 꺼내 쓰고(맞는 것이 없으면 원래 개별 호출), 서버 쓰기 0.
//   파생 항목 workforceUsers: 같은 묶음의 확정 명단 원자료(callableGetApplicationsByBiz 결과)에서 확정·계약 대기 근무자 uid 를 모아
//   callableGetUsersBatch(purpose workerDirectory · 30명씩) handler 로 읽는다 — 앱 근무 탭이 명단 뒤에 따로 부르던 이름 조회.
// ─────────────────────────────────────────────────────────────────────────────
// 메모리: 여러 읽기(월 집계 12 · 미이체 구간 4 등)를 한 인스턴스에서 동시에 들고 있다 — 기본 256MiB 대신 512MiB.
export const callableGetReadBundle = onCall(
  {region: "asia-northeast3", enforceAppCheck: true, timeoutSeconds: 60, memory: "512MiB"},
  srvReadBundle
);
const RB_MAX_ITEMS = 40;
const RB_MAX_DATA_JSON = 4096;
const RB_USERS_MAX = 300;

/**
 * 묶음에 넣을 수 있는 읽기 전용 handler(허용 목록). 이름 = 기존 export 이름.
 * @param {string} fn 이름
 * @return {Function|undefined} handler
 */
// eslint-disable-next-line @typescript-eslint/no-explicit-any
function srvRbHandler(fn: string): ((r: CallableRequest<any>) => Promise<unknown>) | undefined {
  switch (fn) {
  case "callableGetMyBusiness": return srvHandleGetMyBusiness;
  case "callableGetApplicationsByBiz": return srvHandleGetApplicationsByBiz;
  case "callableGetAdminAttendances": return srvHandleGetAdminAttendances;
  case "callableGetUsersBatch": return srvHandleGetUsersBatch;
  case "callableGetPayrollSummaries": return srvHandleGetPayrollSummaries;
  case "callableGetPayrollMonthLedgerCounts": return srvHandleGetPayrollMonthLedgerCounts;
  case "callableGetMyApplications": return srvHandleGetMyApplications;
  case "getMyContracts": return srvHandleGetMyContracts;
  case "getMyMonthlyAttendances": return srvHandleGetMyMonthlyAttendances;
  case "callableGetMyConfirmedReassignmentProposals": return srvHandleGetMyConfirmedReassignmentProposals;
  case "callableGetPublishedTOsPaged": return srvHandleGetPublishedTOsPaged;
  // [bundle5 · 감사317 §5 Q4 수용] 공고 탭 첫 진입 · 업무별 현황 회차 — 관리자 홈 묶음이 이미 쓰는 읽기 전용 handler 그대로(같은 auth).
  //   callableCheckIdCardAccessBatch 는 넣지 않는다(만료 승인 문서에 status:expired 를 쓰는 읽기 중 쓰기 · 판정317) —
  //   [bundle7] 판정만 떼어 낸 idCardAccessBatchView 를 아래에 둔다.
  case "callableGetAdminTOs": return srvHandleGetAdminTOs;
  // [12-06 속도] 공고 탭 한도 요약 — 사업장마다 canManageTo 인가(읽기 전용 거래) · 응답·오류 code 동일
  case "callableGetPostingQuotaSummary": return srvHandleGetPostingQuotaSummary;
  case "callableGetDayStaffingDetail": return srvHandleGetDayStaffingDetail;
  // [bundle7 · 감사317 §5 후보③] 신분증 상태 — 판정만(쓰기 0) 새 이름으로. 개별 callableCheckIdCardAccessBatch(만료 정리 쓰기 포함)는
  //   여전히 목록 밖이다. 응답 = 개별 endpoint 응답(같은 판정 함수 srvIdCardAccessBatchRead).
  case "idCardAccessBatchView": return srvHandleIdCardAccessBatchView;
  // [J10 · R6-T2] 계약 탭·계약 미발송 첫 진입 — 개별 endpoint 와 같은 handler(같은 auth · 같은 응답 · 쓰기 0).
  case "callableGetContractsByBiz": return srvHandleGetContractsByBiz;
  case "callableGetUnsentApplicationsByBiz": return srvHandleGetUnsentApplicationsByBiz;
  // [J10 · R6-T2] 앱이 Firestore 에서 직접 읽던 원자료 — 묶음 전용 이름(개별 endpoint 없음 · 앱은 실패·구 서버면 직접 읽기로).
  //   flexSlotsView = 요청 사업장 canManageTo + 공고별 실제 소속 확인 + 공고 ≤40 · 문서 ≤4000 · 공고당 501(상한+1).
  //   workTypesView = 요청 사업장 관계(목적 플래그 없음) · 활성 · 최대 100(넘으면 truncated).
  case "flexSlotsView": return srvHandleFlexSlotsView;
  case "workTypesView": return srvHandleWorkTypesView;
  default: return undefined;
  }
}

/**
 * 읽기 묶음 본체.
 * @param {CallableRequest} request 원 요청
 * @return {Promise<object>} {version, uid, generation, results}
 */
// eslint-disable-next-line @typescript-eslint/no-explicit-any
async function srvReadBundle(request: CallableRequest<any>) {
  const uid = requireAuth(request);
  const raw = request.data;
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) {
    throw new HttpsError("invalid-argument", "요청 형식이 올바르지 않습니다.");
  }
  const req = raw as Record<string, unknown>;
  const g = req["generation"];
  if (g !== undefined && g !== null && !(typeof g === "string" && g.length <= 64)) {
    throw new HttpsError("invalid-argument", "generation 이 올바르지 않습니다.");
  }
  const generation = (g ?? null) as string | null;
  const items = req["items"];
  if (!Array.isArray(items) || items.length === 0 || items.length > RB_MAX_ITEMS) {
    throw new HttpsError("invalid-argument", "items 가 올바르지 않습니다.");
  }
  type RbItem = {k: string; fn: string; data: Record<string, unknown>};
  const list: RbItem[] = [];
  const keys = new Set<string>();
  for (const it of items) {
    if (!it || typeof it !== "object" || Array.isArray(it)) {
      throw new HttpsError("invalid-argument", "items 항목 형식이 올바르지 않습니다.");
    }
    const m = it as Record<string, unknown>;
    const k = m["k"]; const fn = m["fn"]; const data = m["data"] ?? {};
    if (typeof k !== "string" || k.length === 0 || k.length > 64 || keys.has(k)) {
      throw new HttpsError("invalid-argument", "항목 키가 올바르지 않습니다.");
    }
    if (typeof fn !== "string" || (fn !== "workforceUsers" && !srvRbHandler(fn))) {
      throw new HttpsError("invalid-argument", "묶을 수 없는 항목입니다.");
    }
    if (!data || typeof data !== "object" || Array.isArray(data) || JSON.stringify(data).length > RB_MAX_DATA_JSON) {
      throw new HttpsError("invalid-argument", "항목 인자가 올바르지 않습니다.");
    }
    keys.add(k);
    list.push({k, fn, data: data as Record<string, unknown>});
  }

  const results: Record<string, AhbResult> = {};
  const promises = new Map<string, Promise<AhbResult>>();
  for (const it of list) {
    if (it.fn === "workforceUsers") continue;
    const h = srvRbHandler(it.fn)!;
    const p = srvAhbSettle(Promise.resolve().then(() => h({...request, data: it.data})), `readBundle:${it.fn}`);
    promises.set(it.k, p);
  }
  // 파생 — 확정 명단 원자료(같은 묶음의 앞 항목)에서 근무자 이름 조회
  for (const it of list) {
    if (it.fn !== "workforceUsers") continue;
    const p = (async (): Promise<AhbResult> => {
      const businessId = it.data["businessId"];
      const from = it.data["from"];
      if (typeof businessId !== "string" || businessId.length === 0 || businessId.includes("/") ||
          !Array.isArray(from) || from.length === 0 || from.length > 4 ||
          from.some((x) => typeof x !== "string" || !promises.has(x) ||
            list.find((y) => y.k === x)?.fn !== "callableGetApplicationsByBiz" ||
            list.find((y) => y.k === x)?.data["businessId"] !== businessId)) {
        return {ok: false, code: "invalid-argument", message: "workforceUsers 인자가 올바르지 않습니다."};
      }
      const uids = new Set<string>();
      for (const fk of from as string[]) {
        const r = await promises.get(fk)!;
        if (!r.ok) return {ok: false, code: r.code, message: r.message};
        const apps = ((r.data as {applications?: unknown[]})?.applications ?? []);
        for (const a of apps) {
          if (!a || typeof a !== "object") continue;
          const x = a as Record<string, unknown>;
          if (x["status"] !== "CONFIRMED" && x["status"] !== "CONTRACT_PENDING") continue;
          if (typeof x["uid"] === "string" && x["uid"].length > 0) uids.add(x["uid"] as string);
        }
      }
      const all = [...uids];
      if (all.length > RB_USERS_MAX) return {ok: false, code: "resource-exhausted", message: "근무자가 많아 묶음에서 빼요."};
      const chunks: string[][] = [];
      for (let i = 0; i < all.length; i += 30) chunks.push(all.slice(i, i + 30));
      const users: Record<string, unknown> = {};
      const rs = await Promise.all(chunks.map((c) => srvAhbSettle(
        srvHandleGetUsersBatch({...request, data: {uids: c, businessId, purpose: "workerDirectory"}}), "readBundle:users")));
      for (const r of rs) {
        if (!r.ok) return r;
        Object.assign(users, ((r.data as {users?: Record<string, unknown>})?.users ?? {}));
      }
      return {ok: true, data: {users, uids: all}};
    })();
    promises.set(it.k, p);
  }
  await Promise.all([...promises.entries()].map(async ([k, p]) => {
    results[k] = await p;
  }));
  return {version: 1, uid, generation, results};
}
