// application/queries.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {HttpsError, type CallableRequest} from "firebase-functions/v2/https";
import * as admin from "firebase-admin";
import {srvInviteAcceptReadiness, srvInviteUnitProjection} from "./shared";
import {srvResolveGuardShiftStart} from "../common/attendance";
import {assertBizAdmin, requireAuth, srvBizRelationOf, authorizeBusiness} from "../common/guard";
import {onCall} from "../common/callable";
import {
  srvAppEligibleForContractIssue,
  srvContractBlockedByAttendance,
  srvIssuedContractExists,
} from "../common/contract";
import {BIZ_DOC_REVIEW_COL, srvBizReviewId} from "../common/documents";
import {serializeFirestoreData} from "../common/errors";
import {db} from "../common/firebase";
import {CONTRACT_SEAT_STATUSES} from "../common/statuses";

// ─── 1. callableGetApplicationsByBiz ────────────────────────────────────────
export const callableGetApplicationsByBiz = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  srvHandleGetApplicationsByBiz
);
/**
 * [BUNDLE1 · 관리자 홈 묶음] callableGetApplicationsByBiz 의 handler 본문 — **옮기기만 했다**(본문 한 글자도 바꾸지 않음).
 *   개별 endpoint 와 callableGetAdminHomeBundle 이 같은 함수를 부른다(권한·검증·응답이 갈라지지 않게).
 * @param {CallableRequest} request 요청(auth · data 만 쓴다)
 * @return {Promise<unknown>} 기존 endpoint 응답 그대로
 */
// eslint-disable-next-line @typescript-eslint/no-explicit-any
async function srvHandleGetApplicationsByBiz(request: CallableRequest<any>) {
    const callerUid = requireAuth(request);

    const {
      businessId, toId, slotId, status, type, uid,
      resignStatus, toTitle,
      workDateGteMs, workDateLtMs, workDateEqMs,
      workEndDateGteMs, workEndDateLtMs,
      orderByAppliedAtDesc,
      limit: rawLimit,
      startAfterDocId,
      purpose,
    } = (request.data ?? {}) as {
      businessId?: string; toId?: string; slotId?: string;
      status?: string; type?: string; uid?: string;
      resignStatus?: string; toTitle?: string;
      workDateGteMs?: number; workDateLtMs?: number; workDateEqMs?: number;
      workEndDateGteMs?: number; workEndDateLtMs?: number;
      orderByAppliedAtDesc?: boolean;
      limit?: number;
      startAfterDocId?: string;
      purpose?: string;
    };

    if (!businessId || typeof businessId !== "string" || businessId.trim().length === 0) {
      throw new HttpsError("invalid-argument", "businessId가 필요합니다.");
    }
    // [APP-WHITELIST] status/type/resignStatus 허용 목록 — 임의 값 Firestore 쿼리 조작 차단
    const VALID_APP_STATUSES = new Set(["PENDING", "CONTRACT_PENDING", "CONFIRMED", "REJECTED", "CANCELED", "AUTO_CANCELED", "INVITED", "EXPIRED"]); // [BUG-08 수정] 초대 상태 추가
    const VALID_APP_TYPES = new Set(["long_term", "short", "contract", "flex"]);
    const VALID_RESIGN_STATUSES = new Set(["PENDING", "APPROVED", "REJECTED", "AUTO_APPROVED"]);
    if (status !== undefined && !VALID_APP_STATUSES.has(status)) {
      throw new HttpsError("invalid-argument", `허용되지 않는 status 값입니다: ${status}`);
    }
    if (type !== undefined && !VALID_APP_TYPES.has(type)) {
      throw new HttpsError("invalid-argument", `허용되지 않는 type 값입니다: ${type}`);
    }
    if (resignStatus !== undefined && !VALID_RESIGN_STATUSES.has(resignStatus)) {
      throw new HttpsError("invalid-argument", `허용되지 않는 resignStatus 값입니다: ${resignStatus}`);
    }
    // [R7-P1-2.3] purpose 는 caller 의 편의 값이 아니라 **authorization 경계**다.
    //
    //   이전에는 purpose 를 생략하면 "지원서를 읽을 이유가 있는 네 권한 중
    //   하나"로 통과했고, 그렇게 통과한 호출이 applicantReview 와 **같은
    //   전체 payload** 를 받았다. 즉 canManageWorkers 만 가진 SubAdmin 이
    //   purpose 를 빼는 것만으로 지원자 명단 전체를 가져갈 수 있었다.
    //   caller 가 정직하게 목적을 밝힐 것이라는 가정 위에 권한이 서 있었다.
    //
    //   그래서 purpose 를 필수로 만들고, 목적마다 canonical capability 를
    //   붙인다. 새 권한을 만들지 않는다 — 이미 있는 네 개로 나눌 뿐이다.
    const APPLICATION_READ_PURPOSES: Record<string, string[]> = {
      // 지원자 검토·확정·거절 — 사람을 뽑는 일.
      applicantReview: ["canManageTo"],
      // 근무자 운영(근태·당일 명단·고정 인력) — 이미 뽑힌 사람을 다루는 일.
      workerOperation: ["canManageWorkers"],
      // 계약 만료·갱신.
      contractReview: ["canManageContract"],
      // 정원·부족 계산. 여러 화면이 공유하므로 네 권한 중 하나면 되지만,
      //   그 대신 사람을 식별하는 field 를 돌려주지 않는다(아래 projection).
      capacity: [
        "canManageTo", "canManageWorkers",
        "canManageWage", "canManageContract",
      ],
    };
    const purposeKnown = typeof purpose === "string" &&
      Object.prototype.hasOwnProperty.call(APPLICATION_READ_PURPOSES, purpose);
    if (!purposeKnown) {
      throw new HttpsError(
        "invalid-argument",
        "지원서 조회 목적(purpose)이 필요합니다.");
    }
    const isCapacityRead = purpose === "capacity";

    // [R7-P1-2.3] 정원 계산에 필요한 field 만. 이름·연락처·임금·서류 동의·
    //   신뢰도 같은 값은 좌석을 세는 데 쓰이지 않는다.
    const CAPACITY_ALLOWED_FIELDS = new Set([
      "businessId", "toId", "slotId", "workDetailId", "wdId",
      "status", "type", "selectedWorkType",
      "startTime", "endTime", "workDate", "workEndDate",
      "staffingReleasedAt", "isLongTermApplication",
      "requiredCount", "resignStatus", "terminationStatus",
      // [R7-P1-2 DEVICE.1B] 좌석 판정의 effectiveEnd 는
      //   `actualResignDate ?? workEndDate` 다. 날짜 하나이고 사람을
      //   식별하지 않으므로 정원 projection 에 그대로 둔다.
      "actualResignDate",
      // [DSE-CAPACITY-PROJECTION] 좌석 계산에 **쓰이지는 않지만** 빼면 안 되는
      //   값이다. 소비자(`ApplicationModel.fromMap`)가 `workDate` 와
      //   `appliedAt` 둘을 구조적 필수로 요구해, 없으면 `tryFromMap` 이 null
      //   을 돌려주고 `whereType<ApplicationModel>()` 이 그 지원서를 **통째로
      //   버린다**. 그러면 정원 집계는 seed 된 0 만 남는다.
      //
      //   DEV 실측(`ZujrV62Z2ctTDtdVZy9y` 10/12): 원장
      //   `slot.workDetailCounts.UBxR73VI78Z6MSkSd04Z.confirmedCount = 1` 인데
      //   날짜 칩을 누르면 화면이 `확정 0 · 미충원 1` 로 바뀌었다 — 확정된
      //   근로자가 사라진 것이다. 같은 원인으로 `checkTOBeforeDelete` 도
      //   "지원자 없음" 을 말했다.
      //
      //   지원 **시각**이라 사람을 식별하지 않는다(ALP-L1 금지 목록과 무관).
      "appliedAt",
    ]);

    const {callerData: appsCallerData, bizData: appsBizData} =
      await assertBizAdmin(callerUid, businessId);

    // [R1.2.1] SubAdmin 권한 검증.
    //
    //   이 endpoint는 지금까지 membership만 봤다. 그래서 businessId만 알면
    //   아무 permission이 없는 SubAdmin도 사업장 전체 지원서를 읽을 수 있었고,
    //   status:"PENDING" 한 줄이면 canManageTo로 막아둔
    //   callableGetPendingApplicationsForReview와 같은 목록이 나왔다.
    //   UI에 진입 경로가 없다는 것은 서버 authorization이 아니다.
    //
    //   generic endpoint라 attendance/workforce/payroll caller가 함께 쓰므로
    //   canManageTo를 전역 강제하면 REGRESSION이다. 대신 [R7-P1-2.3] 에서
    //   purpose 를 필수로 만들고 목적별 canonical capability 로 나눴다.
    //   슈퍼관리자·소유자·adminIds 는 목적과 무관하게 통과(장치 관계 판정). 하위 관리자는 목적별 플래그 중 하나.
    const appsIsFullAccess = srvBizRelationOf(callerUid, appsCallerData, appsBizData) !== null;
    if (!appsIsFullAccess) {
      const appsMemberSnap = await db.collection("businesses").doc(businessId)
        .collection("members").doc(callerUid).get();
      const appsPerms =
        appsMemberSnap.data()?.permissions as
          Record<string, boolean> | undefined;
      const required = APPLICATION_READ_PURPOSES[purpose];
      if (!required.some((p) => appsPerms?.[p] === true)) {
        // 목적마다 무엇이 없어서 막혔는지 말한다 — 관리자가 누구에게
        //   무엇을 요청해야 하는지 알 수 있어야 한다.
        const deny: Record<string, string> = {
          applicantReview: "TO 관리 권한이 없습니다.",
          workerOperation: "인력 관리 권한이 없습니다.",
          contractReview: "계약 관리 권한이 없습니다.",
          capacity: "지원서 조회 권한이 없습니다.",
        };
        throw new HttpsError("permission-denied", deny[purpose]);
      }
    }

    const cap = Math.min(
      typeof rawLimit === "number" && rawLimit > 0 ? rawLimit : 500,
      2000
    );

    let q: admin.firestore.Query = db
      .collection("applications")
      .where("businessId", "==", businessId);

    if (toId) q = q.where("toId", "==", toId);
    if (slotId) q = q.where("slotId", "==", slotId);
    if (status) q = q.where("status", "==", status);
    if (type) q = q.where("type", "==", type);
    if (uid) q = q.where("uid", "==", uid);
    if (resignStatus) q = q.where("resignStatus", "==", resignStatus);
    if (toTitle) q = q.where("toTitle", "==", toTitle);
    // [BUG-01] workDate range + workEndDate range 동시 사용 차단
    // Firestore inequality 필터는 단일 필드만 허용 — 두 range 동시 적용 시 FAILED_PRECONDITION 에러
    const hasWorkDateRange = (!workDateEqMs) && (
      (workDateGteMs && Number.isFinite(workDateGteMs)) ||
      (workDateLtMs && Number.isFinite(workDateLtMs))
    );
    const hasWorkEndDateRange =
      (workEndDateGteMs && Number.isFinite(workEndDateGteMs)) ||
      (workEndDateLtMs && Number.isFinite(workEndDateLtMs));
    if (hasWorkDateRange && hasWorkEndDateRange) {
      throw new HttpsError("invalid-argument", "workDate 범위와 workEndDate 범위를 동시에 지정할 수 없습니다.");
    }
    // workDate: Timestamp 기반 비교 (문자열 비교 버그 수정 2026-07-13)
    if (workDateEqMs && Number.isFinite(workDateEqMs))
      q = q.where("workDate", "==", admin.firestore.Timestamp.fromMillis(workDateEqMs));
    else {
      if (workDateGteMs && Number.isFinite(workDateGteMs))
        q = q.where("workDate", ">=", admin.firestore.Timestamp.fromMillis(workDateGteMs));
      if (workDateLtMs && Number.isFinite(workDateLtMs))
        q = q.where("workDate", "<", admin.firestore.Timestamp.fromMillis(workDateLtMs));
    }
    if (workEndDateGteMs && Number.isFinite(workEndDateGteMs))
      q = q.where("workEndDate", ">=", admin.firestore.Timestamp.fromMillis(workEndDateGteMs));
    if (workEndDateLtMs && Number.isFinite(workEndDateLtMs))
      q = q.where("workEndDate", "<", admin.firestore.Timestamp.fromMillis(workEndDateLtMs));
    if (orderByAppliedAtDesc === true)
      q = q.orderBy("appliedAt", "desc");

    // [R8-P7.1] cap 에서 조용히 자르지 않는다.
    //   이전에는 딱 cap 만큼 돌려주고 끝이라, 잘린 것과 그게 전부인 것을
    //   호출부가 구분할 수 없었다. cap+1 을 읽어 더 있는지 확인하고
    //   hasMore / lastDocId 로 알린다 — callableGetMyApplications 와 같은 계약이다.
    //   정렬은 Firestore 가 __name__ 을 tie-breaker 로 붙여 주므로
    //   orderBy 유무와 무관하게 cursor 위치가 안정적이다.
    q = q.limit(cap + 1);
    if (startAfterDocId && typeof startAfterDocId === "string") {
      const cursorSnap = await db.collection("applications")
        .doc(startAfterDocId).get();
      // businessId 필터가 이미 걸려 있어 타 사업장 문서가 새어 나올 수는 없다.
      // 소속을 확인하는 것은 의미 없는 위치 지정을 거부하기 위해서다.
      const cursorBiz = cursorSnap.data()?.["businessId"];
      if (!cursorSnap.exists || cursorBiz !== businessId) {
        throw new HttpsError("invalid-argument", "유효하지 않은 cursor입니다.");
      }
      q = q.startAfter(cursorSnap);
    }
    const snap = await q.get();
    const hasMore = snap.docs.length > cap;
    const pageDocs = hasMore ? snap.docs.slice(0, cap) : snap.docs;

    return {
      // [R7-P1-2.3] 정원 계산은 좌석만 센다 — 사람을 식별하는 field 를
      //   내보내지 않는다. 다른 목적은 지금까지와 같은 전체 문서다.
      applications: pageDocs.map((d) => {
        const data = serializeFirestoreData(d.data()) as Record<string, unknown>;
        if (!isCapacityRead) return {id: d.id, ...data};
        const slim: Record<string, unknown> = {id: d.id};
        for (const [k, v] of Object.entries(data)) {
          if (CAPACITY_ALLOWED_FIELDS.has(k)) slim[k] = v;
        }
        return slim;
      }),
      hasMore,
      lastDocId: pageDocs.length > 0 ? pageDocs[pageDocs.length - 1].id : null,
    };
}

// ─── 3b. callableGetUnsentApplicationsByBiz ──────────────────────────────────
// CONTRACT_PENDING 지원서 중 활성 계약서(pending_worker/completed)가 없는 것만 반환.
// callableGetApplicationsByBiz → callableGetContractsByBiz 2-hop 직렬 호출을 1-hop으로 통합.
export const callableGetUnsentApplicationsByBiz = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  srvHandleGetUnsentApplicationsByBiz
);
/**
 * [J10 · 읽기 묶음] callableGetUnsentApplicationsByBiz 의 handler 본문 — **옮기기만 했다**(개별 endpoint 와
 *   callableGetReadBundle 이 같은 함수를 부른다). 쓰기 0(읽기·계약 의무 판정·직렬화만).
 * @param {CallableRequest} request 요청(auth · data 만 쓴다)
 * @return {Promise<unknown>} 기존 endpoint 응답 그대로
 */
// eslint-disable-next-line @typescript-eslint/no-explicit-any
async function srvHandleGetUnsentApplicationsByBiz(request: CallableRequest<any>) {
  const callerUid = requireAuth(request);
  const {businessId, limit: rawLimit} = (request.data ?? {}) as {
    businessId?: string;
    limit?: number;
  };
  if (!businessId || typeof businessId !== "string" || businessId.trim().length === 0) {
    throw new HttpsError("invalid-argument", "businessId가 필요합니다.");
  }
  // [SECURITY.AUTHZ.1 · J01] 대상 사업장 관계 + canManageContract — 소유자·adminIds·슈퍼관리자는 관계로 통과,
  //   하위 관리자(다른 사업장 소유자인 BUSINESS_ADMIN 포함)는 플래그. 역할 이름으로 건너뛰지 않는다.
  await authorizeBusiness(callerUid, businessId, {perm: "canManageContract"});

  const cap = Math.min(typeof rawLimit === "number" && rawLimit > 0 ? rawLimit : 200, 500);

  // Step 1: 좌석 보유 지원서 조회 (서버 사이드 필터)
  // [PREDEVICE-CONTRACT-OBLIGATION] CONTRACT_PENDING 단독 조건 폐기 —
  //   초대 수락자는 CONFIRMED로 바로 가므로 이 탭에서 사라져 있었다.
  const appsSnap = await db.collection("applications")
    .where("businessId", "==", businessId)
    .where("status", "in", CONTRACT_SEAT_STATUSES)
    .limit(cap)
    .get();
  if (appsSnap.empty) return {applications: []};

  // Step 2: 계약 의무 판정 — 홈(srvHomeUnsentContract)과 동일한 helper를 쓴다.
  //   두 화면이 서로 다른 숫자를 말하지 않도록 정책은 한 곳에만 둔다.
  const needsIssue = await Promise.all(
    appsSnap.docs.map((appDoc) =>
      srvNeedsContractIssue(appDoc.id, appDoc.data(), businessId)
    )
  );

  // Step 3: 계약서를 아직 받지 못한 지원서만 필터
  const unsentDocs = appsSnap.docs.filter((_, i) => needsIssue[i]);

  // Step 4: applicantName 누락 분 users 배치 조회 보완
  // callableGetApplicationsByBiz와 동일한 패턴 — 일부 문서에 applicantName 미저장
  const missingNameUids = new Set<string>(
    unsentDocs
      .filter(d => !(d.data().applicantName as string | undefined) && d.data().uid)
      .map(d => d.data().uid as string),
  );
  const userNameMap = new Map<string, string>();
  if (missingNameUids.size > 0) {
    const uidList = [...missingNameUids];
    const chunks: string[][] = [];
    for (let i = 0; i < uidList.length; i += 30) chunks.push(uidList.slice(i, i + 30));
    const nameResults = await Promise.all(
      chunks.map(chunk =>
        db.getAll(...chunk.map(uid => db.collection("users").doc(uid))),
      ),
    );
    for (const docs of nameResults) {
      for (const d of docs) {
        if (d.exists) userNameMap.set(d.id, (d.data() as any)?.name ?? "");
      }
    }
  }

  const unsentApps = unsentDocs.map(d => {
    const data = d.data();
    const serialized = serializeFirestoreData(data);
    if (!(data.applicantName as string | undefined) && data.uid) {
      const fallback = userNameMap.get(data.uid as string);
      if (fallback) serialized.applicantName = fallback;
    }
    return {id: d.id, ...serialized};
  });

  return {applications: unsentApps};
}

// ─── callableGetMyApplications ───────────────────────────────────────────────
// USER 본인 지원서 목록 조회 — uid 서버 검증 강제 (request.query.filters 우회 대책)
export const callableGetMyApplications = onCall(
  {region: "asia-northeast3", enforceAppCheck: true, maxInstances: 20},
  srvHandleGetMyApplications
);
/**
 * [bundle3 · 읽기 묶음] callableGetMyApplications 의 handler 본문 — **옮기기만 했다**(본문 한 글자도 바꾸지 않음).
 *   개별 endpoint 와 callableGetReadBundle 이 같은 함수를 부른다(권한·검증·응답이 갈라지지 않게).
 * @param {CallableRequest} request 요청(auth · data 만 쓴다)
 * @return {Promise<unknown>} 기존 endpoint 응답 그대로
 */
// eslint-disable-next-line @typescript-eslint/no-explicit-any
async function srvHandleGetMyApplications(request: CallableRequest<any>) {
    const callerUid = requireAuth(request);
    return srvReadMyApplications(callerUid, request.data);
}
// [L9 · 판정289] callableGetMyApplications 의 handler 본문 — 로직은 옮기기만 했다(들여쓰기·request.data → data 외 동일).
//   기존 endpoint 와 근로자 홈 묶음(callableGetWorkerHomeBundle)이 같은 helper 를 쓴다 · users 는 요청 단위 공유 getter 가 있으면 그것을 쓴다.
async function srvReadMyApplications(
  uid: string, data: unknown,
  getUserSnap?: () => Promise<FirebaseFirestore.DocumentSnapshot>
) {
  const { toId, statuses, limit: rawLimit, startAfterDocId, isLongTerm } = (data ?? {}) as {
    toId?: string; statuses?: string[]; limit?: number; startAfterDocId?: string; isLongTerm?: boolean;
  };
  const cap = Math.min(typeof rawLimit === "number" ? rawLimit : 200, 2000);
  let q: admin.firestore.Query = db.collection("applications").where("uid", "==", uid);
  if (toId && typeof toId === "string" && toId.trim() !== "") {
    q = q.where("toId", "==", toId);
  }
  if (statuses && Array.isArray(statuses) && statuses.length > 0) {
    if (statuses.length === 1) {
      q = q.where("status", "==", statuses[0]);
    } else {
      q = q.where("status", "in", statuses.slice(0, 30));
    }
  }
  // isLongTerm 필터 — 단기/장기 분리 조회로 데이터 전송량 절감
  if (typeof isLongTerm === "boolean") {
    q = q.where("isLongTermApplication", "==", isLongTerm);
  }
  q = q.limit(cap + 1);
  if (startAfterDocId && typeof startAfterDocId === "string") {
    const cursorSnap = await db.collection("applications").doc(startAfterDocId).get();
    // [L-4-FIX] cursor uid 교차검증 — 타 유저 docId로 페이지 위치 조작 차단
    if (cursorSnap.exists && cursorSnap.data()?.["uid"] === uid) q = q.startAfter(cursorSnap);
  }
  const snap = await q.get();
  const hasMore = snap.docs.length > cap;
  const pageDocs = hasMore ? snap.docs.slice(0, cap) : snap.docs;
  // [AUD-4 H3] 정렬 없는 limit 이라 상한을 넘으면 문서 id 순 임의 cap 건이 왔다 — 오늘 확정 근무가 빠질 수 있었다(출근 화면 의존).
  //   새 색인 없이: 첫 페이지가 잘렸으면 진행 중 관계(대기·초대·확정·계약 대기)를 같은 필터로 따로 읽어 빠진 것만 덧붙인다.
  //   커서(lastDocId)는 원래 페이지 기준 그대로 · 덧붙인 수는 activeIncluded(additive).
  let docs = pageDocs;
  let activeIncluded = 0;
  if (hasMore && !(startAfterDocId && typeof startAfterDocId === "string")) {
    const LIVE = ["PENDING", "INVITED", "CONFIRMED", "CONTRACT_PENDING"];
    const want = statuses && Array.isArray(statuses) && statuses.length > 0 ?
      LIVE.filter((st) => statuses.slice(0, 30).includes(st)) : LIVE;
    if (want.length > 0) {
      let lq: admin.firestore.Query = db.collection("applications").where("uid", "==", uid).where("status", "in", want);
      if (toId && typeof toId === "string" && toId.trim() !== "") lq = lq.where("toId", "==", toId);
      if (typeof isLongTerm === "boolean") lq = lq.where("isLongTermApplication", "==", isLongTerm);
      const live = await lq.limit(500).get();
      const have = new Set(pageDocs.map((d) => d.id));
      const extra = live.docs.filter((d) => !have.has(d.id));
      activeIncluded = extra.length;
      docs = [...pageDocs, ...extra];
    }
  }

  // [SYSTEM-INTEGRATION-R2.2] INVITED 초대의 모집 단위가 이미 찼는지.
  //
  //   남은 자리 1에 두 명을 초대하면 한 명이 수락한 순간 나머지 초대는
  //   수락할 수 없게 된다. 서버는 정확히 막지만(정원이 초과되어…),
  //   근로자 화면은 여전히 `수락하기`를 띄웠다 — 눌러야 실패를 아는 action이다.
  //
  //   상태를 바꾸지 않고 사실만 덧붙인다. 새 status enum을 만들지 않고,
  //   자리가 다시 열리면 이 값도 자연히 돌아온다.
  //   INVITED 문서에 대해서만 계산하므로 일반 조회에는 추가 read가 없다.
  //
  // [SYSTEM-INTEGRATION-R2.2.1 CORRECTION] 세 상태로 내려보낸다.
  //
  //   이전에는 `full일 때만 workInstanceFull: true`를 실었다. 그래서 slot을
  //   읽지 못했거나 wdId 계약이 깨진 경우 — 즉 **판단하지 못한 경우** — 에도
  //   필드가 없었고, 클라이언트의 non-nullable bool이 그것을 false로 읽어
  //   `수락하기`를 띄웠다. 읽지 못한 것은 자리가 있다는 뜻이 아니다.
  //
  //     UNKNOWN != AVAILABLE      UNKNOWN != FULL
  //
  //   관리자 화면(InviteCapacityState)과 같은 3-state 어휘를 쓴다. 판정식도
  //   같다: `req > 0 && workDetailCounts[wdId].confirmedCount >= req`.
  // [R2 FINAL SEMANTIC CORRECTION] FULL != CLOSED.
  //
  //   `required 5 / confirmed 2 / isManualClosed`를 full이라고 부르면
  //   `인원이 모두 찼어요`라고 말하게 된다. 사실이 아니다 — 사업장이 모집을
  //   끝낸 것이고 자리는 세 개 비어 있다. 수락할 수 없다는 결과는 같아도
  //   근로자에게 말해 주는 이유가 다르다.
  type WiCapState = "available" | "full" | "closed" | "unknown";
  const invitedDocs = docs.filter((d) => d.data()["status"] === "INVITED");
  const capStateMap: Record<string, WiCapState> = {};
  // [INVITE-PREACCEPT] canonical 수락 마감(ms). 계산 못 하면 싣지 않는다.
  const deadlineMap: Record<string, number> = {};
  // [INVITE-CLOSURE-PROJECTION] 공개 지원 자동 마감(초대 효력과 별개) /
  //   초대 효력 종료 사유(closed 일 때만).
  const intakeClosedSet = new Set<string>();
  const endedReasonMap: Record<string, string> = {};
  if (invitedDocs.length > 0) {
    const slotKeys = new Map<string, {toId: string; slotId: string}>();
    for (const d of invitedDocs) {
      const t = d.data()["toId"] as string | undefined;
      const s = d.data()["slotId"] as string | undefined;
      if (t && s) slotKeys.set(`${t}/${s}`, {toId: t, slotId: s});
    }
    // allSettled — slot 하나를 읽지 못했다고 근로자의 지원 목록 전체를
    //   실패로 만들지 않는다. 그 초대만 UNKNOWN이 된다.
    //   (callableGetDayStaffingDetail이 Promise.all인 것과 다르다. 거기서는
    //    일부만 센 부족을 '전체 현황'으로 내려보내면 안 되기 때문이다.)
    const slotResults = await Promise.allSettled(
      [...slotKeys.values()].map((k) =>
        db.collection("tos").doc(k.toId).collection("slots").doc(k.slotId).get()));
    const byKey = new Map<string, FirebaseFirestore.DocumentSnapshot | null>();
    [...slotKeys.keys()].forEach((k, i) => {
      const r = slotResults[i];
      if (r.status === "fulfilled") {
        byKey.set(k, r.value);
      } else {
        console.error(`[getMyApplications] slot read 실패 — ${k}:`, r.reason);
        byKey.set(k, null); // 읽기 실패 → UNKNOWN
      }
    });

    // [INVITE-CLOSURE-PROJECTION] 공고 문서도 읽는다 — 수락 tx 의 종료
    //   판정(srvInviteRecruitClosureBlock)이 공고의 마감 흔적을 보기 때문이다.
    //   못 읽은 공고의 초대는 UNKNOWN(삭제로 단정하지 않는다).
    const toIds = [...new Set([...slotKeys.values()].map((k) => k.toId))];
    const toResults = await Promise.allSettled(
      toIds.map((id) => db.collection("tos").doc(id).get()));
    const toById = new Map<string, FirebaseFirestore.DocumentSnapshot | null>();
    toIds.forEach((id, i) => {
      const r = toResults[i];
      if (r.status === "fulfilled") {
        toById.set(id, r.value);
      } else {
        console.error(`[getMyApplications] TO read 실패 — ${id}:`, r.reason);
        toById.set(id, null);
      }
    });

    for (const d of invitedDocs) {
      const t = d.data()["toId"] as string | undefined;
      const s = d.data()["slotId"] as string | undefined;
      const w = d.data()["wdId"] as string | undefined;
      // slotId/wdId 없음 — 이 초대의 모집 단위를 특정할 수 없다.
      if (!t || !s || !w) {
        capStateMap[d.id] = "unknown";
        continue;
      }
      const toSnap = toById.get(t);
      if (toSnap === null || toSnap === undefined) {
        capStateMap[d.id] = "unknown";
        continue;
      }
      const slotSnap = byKey.get(`${t}/${s}`);
      // slot read 실패 → UNKNOWN. slot 문서 없음은 아래 판정이 말한다
      //   (공고가 있고 슬롯만 없으면 UNKNOWN — 수락 guard 가 fail-closed).
      if (slotSnap === null || slotSnap === undefined) {
        capStateMap[d.id] = "unknown";
        continue;
      }
      const sd = slotSnap.exists ? slotSnap.data()! : undefined;
      // [INVITE-CLOSURE-PROJECTION] 공개 지원 접수 상태와 초대 효력을 나눈다.
      //   자동 접수 마감은 `publicIntakeClosed` 로만 싣고 초대는 그대로
      //   유효하다(수락 tx 가 받는다). 수동 마감·삭제·비활성 등만 `closed`.
      const proj = srvInviteUnitProjection(
        toSnap.exists ? toSnap.data() : undefined, sd, w);
      if (proj.state === "unknown" && sd) {
        console.error(
          `[getMyApplications] WORKDETAIL_CONTRACT_BROKEN — app=${d.id} ` +
          `TO ${t} slot ${s} wdId "${w}"`);
      }
      capStateMap[d.id] = proj.state;
      if (proj.publicIntakeClosed) intakeClosedSet.add(d.id);
      if (proj.endedReason) endedReasonMap[d.id] = proj.endedReason;
      // 효력이 끝난 초대에는 수락 기한을 싣지 않는다 — 수락할 수 없다.
      if (proj.state === "closed" || proj.state === "unknown" || !sd) continue;
      // [INVITE-PREACCEPT] 수락 마감도 **같은 canonical slot** 으로 계산한다
      //   (수락 guard·동의 writer·열람 창과 같은 리졸버). 화면이 지원서
      //   snapshot 으로 따로 계산하면 오염된 snapshot 에서 어긋난다.
      const exp = d.data()["inviteExpiresAt"] as admin.firestore.Timestamp | undefined;
      const g = srvResolveGuardShiftStart(d.data(), true, sd);
      if (exp && typeof exp.toMillis === "function" && g.ok) {
        deadlineMap[d.id] = Math.min(exp.toMillis(), g.startMs);
      }
    }
  }

  // [INVITE-PREACCEPT] 초대마다 **지금 수락할 수 있는가**의 근로자 쪽 상태.
  //
  //   판정은 수락 callable 과 같은 함수다(`srvInviteAcceptReadiness` →
  //   `srvResolveMatchingReadiness`). 화면이 따로 계산하면 "수락하기"를
  //   띄웠는데 서버가 거절하는 일이 다시 생긴다.
  //
  //   읽기는 초대가 있을 때만: 근로자 문서 1 + 사업장별 검토 문서.
  //   못 읽으면 **UNAVAILABLE** 을 명시한다 — 필드가 없는 것(구버전 서버)과
  //   조회에 실패한 것을 클라이언트가 구분해, 실패는 다시 확인하게 한다.
  //   어느 쪽도 READY 로 바꾸지 않는다.
  const readinessMap: Record<string, string> = {};
  if (invitedDocs.length > 0) {
    try {
      const userSnap = await (getUserSnap ? getUserSnap() : db.collection("users").doc(uid).get());
      const bizIds = [...new Set(invitedDocs
        .map((d) => d.data()["businessId"] as string | undefined)
        .filter((b): b is string => !!b))];
      const reviewResults = await Promise.allSettled(bizIds.map((b) =>
        db.collection(BIZ_DOC_REVIEW_COL).doc(srvBizReviewId(b, uid)).get()));
      const reviewByBiz = new Map<string, FirebaseFirestore.DocumentSnapshot | null>();
      bizIds.forEach((b, i) => {
        const r = reviewResults[i];
        if (r.status !== "fulfilled") {
          console.error(`[getMyApplications] 검토 문서 조회 실패 — biz ${b}:`, r.reason);
        }
        reviewByBiz.set(b, r.status === "fulfilled" ? r.value : null);
      });
      for (const d of invitedDocs) {
        const b = d.data()["businessId"] as string | undefined;
        const rv = b ? reviewByBiz.get(b) : null;
        if (!b || rv === null || rv === undefined) {
          readinessMap[d.id] = "UNAVAILABLE";
          continue;
        }
        readinessMap[d.id] =
          srvInviteAcceptReadiness(d.data(), userSnap.data(), rv.data());
      }
    } catch (e) {
      console.error("[getMyApplications] 초대 수락 준비 상태 조회 실패:", e);
      for (const d of invitedDocs) readinessMap[d.id] = "UNAVAILABLE";
    }
  }

  return {
    applications: docs.map((d) => {
      const cap = capStateMap[d.id];
      const readiness = readinessMap[d.id];
      return {
        id: d.id,
        ...serializeFirestoreData(d.data()),
        ...(readiness ? {inviteAcceptReadiness: readiness} : {}),
        ...(deadlineMap[d.id] != null ?
          {inviteAcceptDeadlineMs: deadlineMap[d.id]} : {}),
        // 초대에만 실린다. 초대가 아니면 '해당 없음'이다.
        // 초대인데 이 필드가 없다면(구버전 서버) 클라이언트는 UNKNOWN으로 읽는다
        // — 없음을 available로 해석하지 않는다.
        ...(cap ? {workInstanceCapacityState: cap} : {}),
        // [INVITE-CLOSURE-PROJECTION] 초대에만. 공개 지원 접수가 끝났다는
        //   사실(초대 효력과 별개)과, 초대 효력이 끝난 이유.
        ...(cap ? {publicIntakeClosed: intakeClosedSet.has(d.id)} : {}),
        ...(endedReasonMap[d.id] ? {inviteEndedReason: endedReasonMap[d.id]} : {}),
        // [구버전 클라이언트 호환] 이미 배포된 앱은 이 bool만 안다.
        //   그 앱에게 이 값의 뜻은 `수락 CTA를 내려라`이므로 closed도 포함한다.
        //   새 클라이언트는 위 4-state만 읽고 full과 closed를 구분해 말한다.
        ...(cap === "full" || cap === "closed" ? {workInstanceFull: true} : {}),
      };
    }),
    hasMore,
    lastDocId: pageDocs.length > 0 ? pageDocs[pageDocs.length - 1].id : null,
    activeIncluded,
  };
}

/**
 * application 하나에 대해 유효한 계약서가 발송됐는지 판정.
 *
 * linking rule은 2단계다 — 계약해지 정리 경로가 이미 쓰는 것과 같다.
 *   1) applicationId == appId          (단건/번들 1차)
 *   2) applicationIds array-contains   (번들 2차 — _addSlot이 여기에만 쓴다)
 * 1단계만 보면 번들 2차 지원서는 계약서가 있는데도 미발송으로 잡힌다.
 *
 * @param {string} appId 지원서 문서 ID
 * @param {string} bizId 사업장 ID — 타 사업장 계약서 오매칭 차단
 * @return {Promise<boolean>} 근로자에게 전달된 계약서가 있으면 true
 */
async function srvContractIssuedFor(
  appId: string,
  bizId: string
): Promise<boolean> {
  return srvIssuedContractExists(appId, bizId);
}

/**
 * 좌석은 있으나 계약서가 아직 발송되지 않았는가.
 *
 * 홈(srvHomeUnsentContract)과 계약 관리 화면
 * (callableGetUnsentApplicationsByBiz)이 함께 쓰는 단일 정책이다.
 * 두 화면이 서로 다른 숫자를 말하지 않도록 사본을 만들지 않는다.
 *
 * @param {string} appId 지원서 문서 ID
 * @param {admin.firestore.DocumentData} appData 지원서 데이터
 * @param {string} bizId 사업장 ID
 * @return {Promise<boolean>} 계약 미발송이면 true
 */
async function srvNeedsContractIssue(
  appId: string,
  appData: admin.firestore.DocumentData,
  bizId: string
): Promise<boolean> {
  if (!srvAppEligibleForContractIssue(appData)) return false;
  if (await srvContractIssuedFor(appId, bizId)) return false;
  // [NOSHOW-CONTRACT-GUARD] 노쇼·결근 근무일은 보낼 계약이 아니다(발행 callable 과 같은 판정).
  return !(await srvContractBlockedByAttendance(appId, appData));
}

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  srvHandleGetApplicationsByBiz,
  srvHandleGetUnsentApplicationsByBiz,
  srvHandleGetMyApplications,
  srvReadMyApplications,
  srvNeedsContractIssue,
};
