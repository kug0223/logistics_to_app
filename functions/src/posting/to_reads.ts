// posting/to_reads.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {HttpsError, type CallableRequest} from "firebase-functions/v2/https";
import * as admin from "firebase-admin";
import * as crypto from "crypto";
import {
  srvAssertToAuthority,
  authorizeBusiness,
  authorizeBusinessInTx,
  isSuperAdmin as isSuperAdminData,
  requireAuth,
} from "../common/guard";
import {onCall} from "../common/callable";
import {serializeFirestoreData} from "../common/errors";
import {db} from "../common/firebase";
import {getEffectiveActivePostingCountTx, resolvePostingCapacityContextTx} from "./shared";

// ─── 2. callableGetTOsByBiz ──────────────────────────────────────────────────
export const callableGetTOsByBiz = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);

    const {
      businessId, status, statuses,
      createdAtGteMs, orderByCreatedAtDesc,
      limit: rawLimit,
    } = (request.data ?? {}) as {
      businessId?: string; status?: string; statuses?: string[];
      createdAtGteMs?: number; orderByCreatedAtDesc?: boolean;
      limit?: number;
    };

    if (!businessId || typeof businessId !== "string" || businessId.trim().length === 0) {
      throw new HttpsError("invalid-argument", "businessId가 필요합니다.");
    }
    if (statuses !== undefined && (!Array.isArray(statuses) || statuses.length === 0 || statuses.length > 10)) {
      throw new HttpsError("invalid-argument", "statuses는 1~10개 사이여야 합니다.");
    }
    // [L-2 수정 2026-07-15] status/statuses 화이트리스트 — 임의 값으로 Firestore 쿼리 조작 방지
    const VALID_TO_STATUSES = new Set(["ACTIVE", "FULL", "CLOSED", "EXPIRED", "DRAFT", "SCHEDULED"]);
    if (status !== undefined && !VALID_TO_STATUSES.has(status)) {
      throw new HttpsError("invalid-argument", `허용되지 않는 status 값입니다: ${status}`);
    }
    if (statuses !== undefined && statuses.some((s: string) => !VALID_TO_STATUSES.has(s))) {
      throw new HttpsError("invalid-argument", "statuses에 허용되지 않는 값이 포함되어 있습니다.");
    }

    // [CROSS-DOMAIN-R5.1C] 공고 목록 read 권한 = canManageTo.
    //
    //   지금까지 membership만 봤다 — 권한 flag가 하나도 없는
    //   SubAdmin도 DRAFT·SCHEDULED를 포함한 공고 구조를 읽었다.
    //   DTO에 근로자 개인정보·계좌·임금은 없지만 미공개 공고는
    //   지원자에게도 보이지 않는 관리자 정보다.
    //
    //   범위는 이 endpoint의 **실제 소비자**로 정한다. 다른 generic
    //   endpoint가 무엇을 쓰는지는 근거가 아니다(R5.1B에서 그렇게
    //   넓혔다가 되돌렸다). 살아 있는 소비자는 셋이고 전부 공고 작업이다:
    //     · 공고 등록 화면의 기존 공고 불러오기 → canManageTo
    //     · 업무유형 삭제 전 사용 중 공고 확인   → canManageTo
    //     · draft→active 전환 시 활성 공고 수 한도 → canManageTo
    //   canManageWorkers·canManageContract·canManageWage만 가진
    //   사용자가 이 목록을 필요로 하는 화면은 없다(근태·계약·급여는
    //   각자의 reader를 쓴다). 그래서 최소권한은 canManageTo 하나다.
    await authorizeBusiness(callerUid, businessId, {perm: "canManageTo"});

    const cap = Math.min(
      typeof rawLimit === "number" && rawLimit > 0 ? rawLimit : 200,
      1000
    );

    let q: admin.firestore.Query = db
      .collection("tos")
      .where("businessId", "==", businessId);

    // [BUG-02] status + statuses 동시 전달 차단 — else if로 statuses가 묵시적 무시되는 혼동 방지
    if (status !== undefined && statuses !== undefined) {
      throw new HttpsError("invalid-argument", "status와 statuses를 동시에 지정할 수 없습니다.");
    }
    if (status) {
      q = q.where("status", "==", status);
    } else if (statuses && statuses.length > 0) {
      q = q.where("status", "in", statuses);
    }
    if (createdAtGteMs && Number.isFinite(createdAtGteMs))
      q = q.where("createdAt", ">=", admin.firestore.Timestamp.fromMillis(createdAtGteMs));
    if (orderByCreatedAtDesc === true)
      q = q.orderBy("createdAt", "desc");

    // [M-1 FIX] limit은 in-memory 소프트삭제 필터 이후에 적용:
    // isDeleted:true TO가 cap 슬롯을 소비해 활성 TO 누락 방지 — 쿼리 여유분 +200 확보 후 cap으로 슬라이스
    q = q.limit(cap + 200);
    const snap = await q.get();

    // [소프트 삭제 2026-08-10] isDeleted:true TO 제외 — 필드 없는 기존 TO는 포함(마이그레이션 불필요)
    const activeDocs = snap.docs.filter((d) => d.data().isDeleted !== true).slice(0, cap);

    return {
      tos: activeDocs.map((d) => ({id: d.id, ...serializeFirestoreData(d.data())})),
    };
  }
);

// ─── callableGetAdminTOs ──────────────────────────────────────────────────────
// tos 공고 목록 조회 — Admin SDK server-side businessId 교차검증
// [RULE-FIX-CF 2026-07-13] request.query.filters.businessId null 반환 문제를
//   CF로 근본 해결. authorizeBusiness 로 권한 검증 후 Admin SDK로 Firestore 쿼리.
// Input : businessId (단일) OR businessIds (복수), activeOnly?, closedOnly?
// Output: { items: [{id: string, ...toFields}] }
export const callableGetAdminTOs = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  srvHandleGetAdminTOs
);
/**
 * [BUNDLE1 · 관리자 홈 묶음] callableGetAdminTOs 의 handler 본문 — **옮기기만 했다**(본문 한 글자도 바꾸지 않음).
 *   개별 endpoint 와 callableGetAdminHomeBundle 이 같은 함수를 부른다(권한·검증·응답이 갈라지지 않게).
 * @param {CallableRequest} request 요청(auth · data 만 쓴다)
 * @return {Promise<unknown>} 기존 endpoint 응답 그대로
 */
// eslint-disable-next-line @typescript-eslint/no-explicit-any
async function srvHandleGetAdminTOs(request: CallableRequest<any>) {
    const callerUid = requireAuth(request);
    const {businessId, businessIds: rawIds, activeOnly, closedOnly} =
      (request.data ?? {}) as {
        businessId?: string;
        businessIds?: string[];
        activeOnly?: boolean;
        closedOnly?: boolean;
      };

    // 슈퍼어드민 여부 확인
    const callerSnap = await db.collection("users").doc(callerUid).get();
    const isSuperAdmin = isSuperAdminData(callerSnap.data());

    // businessId 목록 구성
    const ids: string[] = rawIds?.length
      ? rawIds
      : businessId ? [businessId] : [];

    if (!isSuperAdmin && ids.length === 0) {
      throw new HttpsError("invalid-argument", "businessId가 필요합니다.");
    }

    // 비슈퍼어드민: 각 businessId에 대해 권한 검증
    if (!isSuperAdmin) {
      // [R5-D2] 공고 목록 read 권한 = canManageTo (callableGetTOsByBiz 와 같다).
      //   all-or-nothing 성질은 그대로 둔다 — 부분 허용으로 바꾸면 화면이
      //   어느 사업장이 빠졌는지 모르는 채 목록을 그린다.
      await Promise.all(ids.map(id => srvAssertToAuthority(callerUid, id)));
    }

    // [POSTING-V2-03T.1] DRAFT는 관리자 목록의 **운영 population**이다.
    //   클라이언트 TOGroupItem.isClosed의 어떤 조건에도 걸리지 않아 진행중 탭에
    //   렌더된다. openStates에서 빼면 미공개 공고가 통째로 사라진다.
    const openStates   = ["ACTIVE", "FULL", "SCHEDULED", "DRAFT"];
    const closedStates = ["CLOSED", "EXPIRED"];

    // 슈퍼어드민 + businessId 미지정 → 전체 조회
    if (isSuperAdmin && ids.length === 0) {
      // [M-7 수정 2026-07-15] limit(1000) 상한 — 전체 조회 시 OOM 방지
      let q: admin.firestore.Query = db.collection("tos").orderBy("createdAt", "desc").limit(1000);
      if (activeOnly) q = q.where("status", "in", openStates);
      else if (closedOnly) q = q.where("status", "in", closedStates);
      const snap = await q.get();
      return {items: snap.docs.filter(d => d.data().isDeleted !== true).map(d => ({id: d.id, ...serializeFirestoreData(d.data())}))};
    }

    // 사업장별 병렬 쿼리
    //
    // [POSTING-V2-03T.1] 운영 population과 마감 이력을 분리한다.
    //
    // 이전에는 사업장당 `orderBy(createdAt desc).limit(500)` 하나로 모든
    // status를 가져왔다. 정렬 키가 생성 시각이라 운영상 유효성과 무관했고,
    // ACTIVE·FULL·SCHEDULED·DRAFT·CLOSED·EXPIRED와 소프트삭제 문서가 한
    // window를 경쟁했다. 그래서 최근 공고를 많이 만든 사업장에서는
    // "1년 전에 만들었지만 지금도 근무가 진행 중인 CONTRACT"가 501번째로
    // 밀려 목록에서 통째로 사라질 수 있었다. 카드가 사라지면 수정·마감·
    // 지원자 관리·초대까지 전부 함께 끊긴다.
    //
    // 이제 두 모집단이 각자의 window를 갖는다:
    //   OPEN   — 상한 없음. 아직 관리해야 하는 공고는 생성 시각 때문에
    //            누락되지 않는다. (Home의 callableGetStaffingReadiness가
    //            이미 같은 형태의 무제한 status 쿼리를 운영 중이다)
    //   CLOSED — createdAt DESC 최신 500. 기존 최대 범위를 줄이지 않는다.
    //
    // 서버 status는 fetch 범위를 좁히는 용도일 뿐이다. 진행중/마감됨 최종
    // 판정은 여전히 클라이언트의 TOGroupItem.isClosed·CloseStateUtils가
    // 소유한다. cascade가 아직 안 돈 공고(master ACTIVE + 전 슬롯 종료)는
    // OPEN으로 넘어와 클라이언트가 마감으로 분류한다 — over-fetch 방향이라
    // 안전하다.
    const CLOSED_HISTORY_LIMIT = 500;
    const snaps = await Promise.all(
      ids.flatMap(bizId => {
        const base = db.collection("tos").where("businessId", "==", bizId);
        const queries: admin.firestore.Query[] = [];
        if (!closedOnly) {
          queries.push(base.where("status", "in", openStates));
        }
        if (!activeOnly) {
          queries.push(
            base
              .where("status", "in", closedStates)
              .orderBy("createdAt", "desc")
              .limit(CLOSED_HISTORY_LIMIT)
          );
        }
        return queries.map(q => q.get());
      })
    );

    // [BUG-FIX 2026-08-17] isDeleted !== true 필터 추가 — 소프트삭제 TO가 목록에 노출되던 버그 수정
    // [POSTING-V2-03T.1] 쿼리 후 필터를 유지한다. isDeleted 필드가 없는 레거시
    //   문서가 있어 where 절로는 표현할 수 없다(필드 부재는 쿼리 대상이 아니다).
    //   두 모집단은 status가 배타적이라 중복 문서가 나오지 않는다.
    const items = snaps.flatMap(s =>
      s.docs.filter(d => d.data().isDeleted !== true).map(d => ({id: d.id, ...serializeFirestoreData(d.data())}))
    );
    return {items};
}

// ═══════════════════════════════════════════════════════════
// [POSTING-QUOTA-45] 공고 탭 한도 요약 — 읽기 전용
// ═══════════════════════════════════════════════════════════
// 공고를 등록·공개하는 writer(callableCreateTO/PublishTO/UpdateTO)와 같은 정의로만 센다:
//   범위 = postingCapacityScopeKey(ADMIN:<businesses.ownerId>), 상태 ACTIVE/FULL + isEffectiveActiveTOForQuota,
//   한도 = resolvePostingCapacityContextTx(소유자 override → 전역 설정 → 4).
// 소유자는 사업장 문서에서 서버가 읽는다 — 클라이언트가 보낸 소유자 값은 받지 않는다.
// 사업장마다 authorizeBusinessInTx(canManageTo) 를 통과해야 그 사업장의 범위가 응답에 들어간다.
// 같은 소유자의 사업장은 한 범위로 묶어 한 번만 센다(분모를 섞지 않는다).
// 실패한 사업장은 failed 로 돌려준다 — 0·기본값으로 메우지 않는다.
export const callableGetPostingQuotaSummary = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  srvHandleGetPostingQuotaSummary
);
/**
 * [12-06 속도] callableGetPostingQuotaSummary 의 handler 본문 — 옮기기만 했다(본문 동일).
 *   개별 endpoint 와 읽기 묶음(callableGetReadBundle)이 같은 함수를 부른다 — 공고 탭 첫 진입에서
 *   이 함수만 따로 깨어나던 대기(에뮬레이터 측정 2.5초)를 데워진 묶음 인스턴스로 피한다.
 * @param {CallableRequest} request 요청(auth · data 만 쓴다)
 * @return {Promise<unknown>} 기존 endpoint 응답 그대로
 */
// eslint-disable-next-line @typescript-eslint/no-explicit-any
async function srvHandleGetPostingQuotaSummary(request: CallableRequest<any>) {
    const callerUid = requireAuth(request);
    const raw = (request.data as {businessIds?: unknown} | undefined)?.businessIds;
    if (!Array.isArray(raw) || raw.length === 0 || raw.length > 20 ||
      !raw.every((x) => typeof x === "string" && x.length > 0 && x.length <= 128 && !x.includes("/"))) {
      throw new HttpsError("invalid-argument", "businessIds는 1~20개의 사업장 ID여야 합니다.");
    }
    const businessIds = [...new Set(raw as string[])];
    const denied: string[] = [];
    const failed: string[] = [];
    const byScope = new Map<string, {businessIds: string[]; limit: number; limitSource: string}>();
    await Promise.all(businessIds.map(async (businessId) => {
      try {
        const ctx = await db.runTransaction(async (tx) => {
          await authorizeBusinessInTx(tx, callerUid, businessId, {perm: "canManageTo"});
          return resolvePostingCapacityContextTx(tx, businessId);
        }, {readOnly: true});
        const s = byScope.get(ctx.scopeKey);
        if (s) s.businessIds.push(businessId);
        else {
          byScope.set(ctx.scopeKey, {businessIds: [businessId],
            limit: ctx.activePostingCapacity, limitSource: ctx.capacitySource});
        }
      } catch (e) {
        if (e instanceof HttpsError && (e.code === "permission-denied" || e.code === "not-found")) denied.push(businessId);
        else {
          console.error(`[QUOTA-45] 사업장 ${businessId} 한도 확인 실패:`, e);
          failed.push(businessId);
        }
      }
    }));
    const scopes: Array<{scopeToken: string; businessIds: string[]; used: number; limit: number;
      remaining: number; limitSource: string}> = [];
    await Promise.all([...byScope.entries()].map(async ([scopeKey, s]) => {
      try {
        const used = await db.runTransaction(
          (tx) => getEffectiveActivePostingCountTx(tx, scopeKey, Date.now()), {readOnly: true});
        scopes.push({
          // 소유자 uid 를 그대로 내보내지 않는다 — 같은 범위인지 가리는 데만 쓴다.
          scopeToken: crypto.createHash("sha256").update(scopeKey).digest("hex").slice(0, 16),
          businessIds: s.businessIds.sort(), used, limit: s.limit,
          remaining: Math.max(0, s.limit - used), limitSource: s.limitSource,
        });
      } catch (e) {
        console.error("[QUOTA-45] 활성 공고 수 확인 실패:", e);
        failed.push(...s.businessIds);
      }
    }));
    scopes.sort((a, b) => a.businessIds[0].localeCompare(b.businessIds[0]));
    return {scopes, denied: denied.sort(), failed: failed.sort(), checkedAtMs: Date.now()};
}

export const callableGetPublishedTOs = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    requireAuth(request);
    return srvReadPublishedTOs(request.data);
  }
);
// [L9 · 판정289] callableGetPublishedTOs 의 handler 본문 — 로직은 옮기기만 했다(들여쓰기·request.data → data 외 동일).
//   기존 endpoint 와 근로자 홈 묶음(callableGetWorkerHomeBundle)이 같은 helper 를 쓴다.
async function srvReadPublishedTOs(data: unknown) {
  const {type, city, district} = (data ?? {}) as {
    type?: string;
    city?: string;
    district?: string;
  };

  // [index: (isPublished, status, createdAt DESC)] — firestore.indexes.json에 존재
  // isPublished=true인 경우 SCHEDULED는 서버에서 강제 차단되지만,
  // 쿼리 필터를 ACTIVE|FULL로 한정해 이중 방어
  let q: FirebaseFirestore.Query = db.collection("tos")
    .where("isPublished", "==", true)
    .where("status", "in", ["ACTIVE", "FULL"])
    .orderBy("createdAt", "desc");

  // 필터 조합별 인덱스 모두 존재 (단, city+district+type 동시 적용 시 인덱스 없음)
  if (type && !district) q = q.where("type", "==", type);
  if (city) q = q.where("businessCity", "==", city);
  if (city && district) q = q.where("businessDistrict", "==", district);

  q = q.limit(50);
  const snap = await q.get();
  const tos = snap.docs.map((d) => ({id: d.id, ...serializeFirestoreData(d.data())}));
  return {tos};
}

// ─── callableGetPublishedTOsPaged ─────────────────────────────────────────
// [CF-MIGRATED D6-CP2] tos list 페이지네이션 — isPublished 서버 강제
// DocumentSnapshot 커서 → lastToId(String) 커서로 전환
export const callableGetPublishedTOsPaged = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  srvHandleGetPublishedTOsPaged
);
/**
 * [bundle3 · 읽기 묶음] callableGetPublishedTOsPaged 의 handler 본문 — **옮기기만 했다**(본문 한 글자도 바꾸지 않음).
 *   개별 endpoint 와 callableGetReadBundle 이 같은 함수를 부른다(권한·검증·응답이 갈라지지 않게).
 * @param {CallableRequest} request 요청(auth · data 만 쓴다)
 * @return {Promise<unknown>} 기존 endpoint 응답 그대로
 */
// eslint-disable-next-line @typescript-eslint/no-explicit-any
async function srvHandleGetPublishedTOsPaged(request: CallableRequest<any>) {
    requireAuth(request);
    const {type, city, district, pageSize: rawSize, lastToId} = (request.data ?? {}) as {
      type?: string;
      city?: string;
      district?: string;
      pageSize?: number;
      lastToId?: string;
    };

    const pageSize = Math.min(rawSize ?? 30, 100);

    let q: FirebaseFirestore.Query = db.collection("tos")
      .where("isPublished", "==", true)
      .where("status", "in", ["ACTIVE", "FULL"])
      .orderBy("createdAt", "desc");

    if (type && !district) q = q.where("type", "==", type);
    if (city) q = q.where("businessCity", "==", city);
    if (city && district) q = q.where("businessDistrict", "==", district);

    if (lastToId) {
      const cursorSnap = await db.collection("tos").doc(lastToId).get();
      if (!cursorSnap.exists) {
        return {tos: [], hasMore: false, lastToId: null};
      }
      q = q.startAfter(cursorSnap);
    }

    q = q.limit(pageSize + 1);
    const snap = await q.get();
    const hasMore = snap.docs.length > pageSize;
    const docs = hasMore ? snap.docs.slice(0, pageSize) : snap.docs;
    const tos = docs.map((d) => ({id: d.id, ...serializeFirestoreData(d.data())}));
    const nextLastToId = docs.length > 0 ? docs[docs.length - 1].id : null;

    return {tos, hasMore, lastToId: nextLastToId};
}

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  srvHandleGetAdminTOs,
  srvHandleGetPostingQuotaSummary,
  srvReadPublishedTOs,
  srvHandleGetPublishedTOsPaged,
};
