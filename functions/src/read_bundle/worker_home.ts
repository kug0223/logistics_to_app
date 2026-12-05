// read_bundle/worker_home.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {HttpsError} from "firebase-functions/v2/https";
import {srvReadMyApplications} from "../application/queries";
import {srvReadMyMonthlyAttendances} from "../attendance/reads";
import {srvReadLegalReadiness} from "../auth/legal";
import {onCall} from "../common/callable";
import {db} from "../common/firebase";
import {srvReadMyContracts} from "../contract/contracts";
import {srvReadMyRenewalProposals} from "../contract/renewal";
import {srvReadPublishedTOs} from "../posting/to_reads";
import {srvReadMyIdCardRequests} from "../profile/idcard_access";
import {requireAuth} from "../common/guard";
import {kstWall} from "../common/kst";

// ─── callableGetPublishedTOs ───────────────────────────────────────────────
// [CF-MIGRATED D6-CP2] tos list isPublished 필터 서버 강제
// Firestore rules list: USER limit<=50 허용 → 미발행 TO 노출 가능 → CF로 이전
// Admin SDK 사용 → rules 우회 + isPublished/status 복합 쿼리 가능
// ─── [L9 · 판정289] 근로자 홈 첫 정보 묶음 — callableGetWorkerHomeBundle ─────────────
//
//   근로자 홈 1라운드가 따로 부르던 순수 읽기 callable 을 **한 번의 호출**로 묶는다(콜드 노출·펜스 N→1 목표 ·
//   실측 전이라 개선 수치는 주장하지 않는다). 앱 전환은 다음 단계 — 기존 개별 callable 은 그대로 둔다(구앱 호환).
//
//   · 인증/App Check/탈퇴 fence 는 공통 onCall 래퍼가 handler 앞에서 **1회** 한다. 실패 = 요청 전체 오류.
//   · 섹션은 기존 endpoint 와 **같은 helper**(srvRead*)를 부른다 — 인가(uid = auth 만)·필터·cursor 소유권·한도·
//     오류가 그대로다. HTTP/래퍼 재호출 0.
//   · users/{uid} 는 요청 단위 promise 하나를 공유한다(약관 준비 · 초대 수락 준비). invocation 간 캐시 0.
//   · 섹션 결과: 성공 {ok:true, data: 기존 endpoint 응답 그대로} · 실패 {ok:false, code[, message]}.
//     실패를 빈 목록/0/READY/CURRENT 로 바꾸지 않는다(data 키 자체가 없다). partial = 실패 섹션이 하나라도 있음.
//   · 순수 읽기만 묶는다. GetMyDocumentCorrections 는 RESOLVED 쓰기를 포함하므로 **제외**(책임 분리 · 기존 호출 유지).
//   · allSettled 로 모든 요청 섹션이 끝날 때까지 기다린다. 섹션별 timeout race 는 두지 않는다 — Admin SDK 읽기는
//     취소할 수 없어 race 로 버린 읽기가 응답 뒤 background 작업으로 남기 때문이다(판정289 C289-06 ④).
//     느린 보조 섹션이 첫 전달을 늦추지 않도록 기본 묶음은 첫 필수 정보 6개로 고정하고, 갱신 제안은 요청 시에만.
//   · 응답에 uid·generation(클라이언트가 보낸 세대 표식 그대로)·serverTimeMs 를 싣는다 — 앱이 다른 계정/옛 세대의
//     늦은 응답을 버릴 수 있게.
const WHB_SECTIONS = [
  "applications", "monthlyAttendances", "publishedTOs", "idCardRequests",
  "contracts", "legalReadiness", "renewalProposals",
  // [BUNDLE1 · 2026-12-02] 미서명 계약(앱 UserProvider.refreshPendingContracts 의 getMyContracts{pending_worker, 50}) —
  //   로그인·홈이 같은 묶음 함수를 쓰게 해 콜드 인스턴스를 공유한다. 요청 시에만(기본 묶음 불변).
  "pendingContracts",
] as const;
type WhbSection = typeof WHB_SECTIONS[number];
const WHB_DEFAULT_SECTIONS: WhbSection[] = [
  "applications", "monthlyAttendances", "publishedTOs", "idCardRequests", "contracts", "legalReadiness",
];
type WhbResult = {ok: true; data: unknown} | {ok: false; code: string; message?: string};

function srvWhbParamObject(v: unknown, label: string): Record<string, unknown> | undefined {
  if (v === undefined || v === null) return undefined;
  if (typeof v !== "object" || Array.isArray(v)) {
    throw new HttpsError("invalid-argument", `${label} 는 객체여야 합니다.`);
  }
  return v as Record<string, unknown>;
}

async function srvWorkerHomeBundle(uid: string, raw: unknown): Promise<{
  version: number; uid: string; generation: string | number | null; serverTimeMs: number;
  sections: Partial<Record<WhbSection, WhbResult>>; partial: boolean;
}> {
  if (raw !== undefined && raw !== null && (typeof raw !== "object" || Array.isArray(raw))) {
    throw new HttpsError("invalid-argument", "요청 형식이 올바르지 않습니다.");
  }
  const req = (raw ?? {}) as Record<string, unknown>;
  // 섹션 목록 — 허용 목록 · 중복 0. 없으면 기본 6.
  let sections: WhbSection[] = WHB_DEFAULT_SECTIONS;
  if (req["sections"] !== undefined) {
    const s = req["sections"];
    if (!Array.isArray(s) || s.length === 0 || s.length > WHB_SECTIONS.length ||
        s.some((x) => typeof x !== "string" || !(WHB_SECTIONS as readonly string[]).includes(x)) ||
        new Set(s).size !== s.length) {
      throw new HttpsError("invalid-argument", "sections 가 올바르지 않습니다.");
    }
    sections = s as WhbSection[];
  }
  // 세대 표식 — 앱이 늦은 응답을 버리는 데만 쓴다(서버 판정에 쓰지 않음).
  const g = req["generation"];
  if (g !== undefined && g !== null &&
      !(typeof g === "string" && g.length <= 64) && !(typeof g === "number" && Number.isSafeInteger(g))) {
    throw new HttpsError("invalid-argument", "generation 이 올바르지 않습니다.");
  }
  const generation = (g ?? null) as string | number | null;
  const pApps = srvWhbParamObject(req["applications"], "applications");
  const pAtt = srvWhbParamObject(req["monthlyAttendances"], "monthlyAttendances");
  const pTos = srvWhbParamObject(req["publishedTOs"], "publishedTOs");
  const pId = srvWhbParamObject(req["idCardRequests"], "idCardRequests");
  const pCon = srvWhbParamObject(req["contracts"], "contracts");

  const nowMs = Date.now();
  // 근무 월 — 없으면 서버 기준 이번 KST 월 1개. 최대 2개(이번 달 + 지난달 등) · 중복 0.
  let months: Array<{year: unknown; month: unknown}>;
  if (pAtt?.["months"] !== undefined) {
    const m = pAtt["months"];
    if (!Array.isArray(m) || m.length < 1 || m.length > 2 ||
        m.some((x) => x === null || typeof x !== "object" || Array.isArray(x))) {
      throw new HttpsError("invalid-argument", "monthlyAttendances.months 가 올바르지 않습니다.");
    }
    months = (m as Array<Record<string, unknown>>).map((x) => ({year: x["year"], month: x["month"]}));
    if (new Set(months.map((x) => `${String(x.year)}-${String(x.month)}`)).size !== months.length) {
      throw new HttpsError("invalid-argument", "monthlyAttendances.months 가 중복입니다.");
    }
  } else {
    const k = kstWall(nowMs);
    months = [{year: k.year, month: k.month}];
  }

  let userSnapP: Promise<FirebaseFirestore.DocumentSnapshot> | null = null;
  const getUserSnap = () => (userSnapP ??= db.collection("users").doc(uid).get());

  const run: Record<WhbSection, () => Promise<unknown>> = {
    // 기본 인자 = 현재 앱 홈이 보내는 값(지원 200 · 공고 필터 없음 · 신분증 pending · 계약 pageSize 200 → 서버 상한 100)
    applications: () => srvReadMyApplications(uid, pApps ?? {limit: 200}, getUserSnap),
    // 월마다 기존 endpoint 와 같은 검증·쿼리 — 한 달이라도 실패하면 섹션 전체 실패(부분 월을 전체로 내려보내지 않음)
    monthlyAttendances: async () => {
      const rs = await Promise.all(months.map((x) => srvReadMyMonthlyAttendances(uid, x)));
      return {months: months.map((x, i) => ({year: x.year, month: x.month, items: rs[i].items}))};
    },
    publishedTOs: () => srvReadPublishedTOs(pTos ?? {}),
    idCardRequests: () => srvReadMyIdCardRequests(uid, pId ?? {status: "pending"}),
    contracts: () => srvReadMyContracts(uid, pCon ?? {pageSize: 200}),
    legalReadiness: () => srvReadLegalReadiness(uid, getUserSnap),
    renewalProposals: () => srvReadMyRenewalProposals(uid),
    // 기존 getMyContracts 와 같은 helper · 앱이 보내던 인자 그대로(미서명 · 50)
    pendingContracts: () => srvReadMyContracts(uid, {statusFilter: "pending_worker", pageSize: 50}),
  };
  const settled = await Promise.allSettled(sections.map((s) => run[s]()));
  const out: Partial<Record<WhbSection, WhbResult>> = {};
  let partial = false;
  sections.forEach((s, i) => {
    const r = settled[i];
    if (r.status === "fulfilled") {
      out[s] = {ok: true, data: r.value};
    } else {
      partial = true;
      const e = r.reason;
      if (e instanceof HttpsError) {
        out[s] = {ok: false, code: e.code, message: e.message};
      } else {
        console.error(`[workerHomeBundle] ${s} 실패:`, e);
        out[s] = {ok: false, code: "internal"};
      }
    }
  });
  return {version: 1, uid, generation, serverTimeMs: nowMs, sections: out, partial};
}

export const callableGetWorkerHomeBundle = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    return srvWorkerHomeBundle(callerUid, request.data);
  }
);
