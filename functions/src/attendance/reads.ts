// attendance/reads.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {HttpsError, type CallableRequest} from "firebase-functions/v2/https";
import {Timestamp} from "firebase-admin/firestore";
import * as admin from "firebase-admin";
import {
  wageDayOptIn as wdpWageDayOptIn,
  selectLiveWorkDetail as wdpSelectLiveWorkDetail,
  attachWageDayProjection as wdpAttachWageDayProjection,
  type WdSelection as WdpSelection,
} from "../wage_day_projection";
import {
  srvAssertWageAuthority,
  requireAuth,
  authorizeBusiness,
  srvBizHasPerm,
} from "../common/guard";
import {onCall} from "../common/callable";
import {serializeFirestoreData} from "../common/errors";
import {db} from "../common/firebase";
import {srvMatchWorkDetail} from "../common/to_counters";
import {kstMonthRangeMs, parseKstMonthKey} from "../common/kst";

// ─── getMyMonthlyAttendances ─────────────────────────────────────────────────
// USER 본인의 월별 출근 기록 조회 — Firestore list 규칙에서 isUser() 제거 후 이 CF 사용
export const getMyMonthlyAttendances = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  srvHandleGetMyMonthlyAttendances
);
/**
 * [bundle3 · 읽기 묶음] getMyMonthlyAttendances 의 handler 본문 — **옮기기만 했다**(본문 한 글자도 바꾸지 않음).
 *   개별 endpoint 와 callableGetReadBundle 이 같은 함수를 부른다(권한·검증·응답이 갈라지지 않게).
 * @param {CallableRequest} request 요청(auth · data 만 쓴다)
 * @return {Promise<unknown>} 기존 endpoint 응답 그대로
 */
// eslint-disable-next-line @typescript-eslint/no-explicit-any
async function srvHandleGetMyMonthlyAttendances(request: CallableRequest<any>) {
    const callerUid = requireAuth(request);
    return srvReadMyMonthlyAttendances(callerUid, request.data);
}
// [L9 · 판정289] getMyMonthlyAttendances 의 handler 본문 — 로직은 옮기기만 했다(들여쓰기·request.data → data 외 동일).
//   기존 endpoint 와 근로자 홈 묶음(callableGetWorkerHomeBundle)이 같은 helper 를 쓴다.
async function srvReadMyMonthlyAttendances(uid: string, data: unknown) {
  const {year, month} = data as {year: number; month: number};
  if (!year || !month) {
    throw new HttpsError("invalid-argument", "year, month 파라미터가 필요합니다.");
  }
  // SEC-50: year/month 범위 검증 — 비정상 값으로 과도한 범위 쿼리 차단
  if (!Number.isInteger(year) || year < 2020 || year > 2100) {
    throw new HttpsError("invalid-argument", "year는 2020~2100 사이여야 합니다.");
  }
  if (!Number.isInteger(month) || month < 1 || month > 12) {
    throw new HttpsError("invalid-argument", "month는 1~12 사이여야 합니다.");
  }

  // [BUG-ATT-06 수정] workDate는 Flutter DateTime(y,m,d) KST → UTC 전날 15:00으로 저장됨.
  // new Date(year, month-1, 1)은 Node.js UTC 자정 → KST 1일 00:00과 9시간 차이.
  // KST 1일 기록이 UTC 기준으로 이전 달 말일 15:00이므로 쿼리에서 누락됨.
  const monthRange = kstMonthRangeMs(year, month);
  const monthStart = new Date(monthRange.startMs);
  const monthEnd = new Date(monthRange.endMs);

  const snap = await db
    .collection("attendance")
    .where("userId", "==", uid)
    .where("workDate", ">=", Timestamp.fromDate(monthStart))
    .where("workDate", "<", Timestamp.fromDate(monthEnd))
    .orderBy("workDate", "asc")
    .get();

  return {
    items: snap.docs.map((d) => ({id: d.id, ...serializeFirestoreData(d.data())})),
  };
}

// ─── callableGetAdminAttendances ──────────────────────────────────────────────
// 관리자용 출근 기록 목록 조회 — Admin SDK 서버사이드 권한 검증
// 모드 A (날짜 범위): startMs + endMs 필수, yearMonth 불가
// 모드 B (월 조회):  yearMonth("YYYY-MM") 필수, startMs/endMs 불가
// 공통 선택 파라미터: userId (특정 근무자 필터)
// [이전 완료 callers] getTodayAttendanceByBusiness · getAttendanceByDate ·
//   getWeeklyAttendanceByBusiness · payroll_overview_screen · payroll_worker_detail ·
//   admin_stats_service · attendance_status_dialog · tax_deduction_service ·
//   admin_review_list_screen · notification_screen(관리자 경로)
export const callableGetAdminAttendances = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  srvHandleGetAdminAttendances
);
/**
 * [BUNDLE1 · 관리자 홈 묶음] callableGetAdminAttendances 의 handler 본문 — **옮기기만 했다**(본문 한 글자도 바꾸지 않음).
 *   개별 endpoint 와 callableGetAdminHomeBundle 이 같은 함수를 부른다(권한·검증·응답이 갈라지지 않게).
 * @param {CallableRequest} request 요청(auth · data 만 쓴다)
 * @return {Promise<unknown>} 기존 endpoint 응답 그대로
 */
// eslint-disable-next-line @typescript-eslint/no-explicit-any
async function srvHandleGetAdminAttendances(request: CallableRequest<any>) {
    const callerUid = requireAuth(request);

    const {
      businessId,
      startMs,
      endMs,
      userId: filterUserId,
      yearMonth: filterYearMonth,
      yearMonthGte: filterYearMonthGte,
      yearMonthLte: filterYearMonthLte,
      wageStatus: filterWageStatus,
      paymentDueDateLteMs,
    } = (request.data ?? {}) as {
      businessId?: string;
      startMs?: number;
      endMs?: number;
      userId?: string;
      yearMonth?: string;
      yearMonthGte?: string;
      yearMonthLte?: string;
      wageStatus?: string;
      paymentDueDateLteMs?: number;
    };

    if (!businessId || typeof businessId !== "string" ||
        businessId.trim().length === 0) {
      throw new HttpsError("invalid-argument", "businessId가 필요합니다.");
    }

    const hasDateRange = Number.isFinite(startMs) && Number.isFinite(endMs);
    // [BUG-03] 년월 포맷 검증 강화: 구조(YYYY-MM)만 아니라 월 범위(01~12)도 검증
    const isValidYearMonth = (ym: string): boolean => parseKstMonthKey(ym) !== null;
    const hasYearMonth = typeof filterYearMonth === "string" && isValidYearMonth(filterYearMonth);
    const hasYearMonthRange =
      typeof filterYearMonthGte === "string" && isValidYearMonth(filterYearMonthGte) &&
      typeof filterYearMonthLte === "string" && isValidYearMonth(filterYearMonthLte);
    const hasPaymentDueFilter = Number.isFinite(paymentDueDateLteMs);

    const dateModesCount = [hasDateRange, hasYearMonth, hasYearMonthRange].filter(Boolean).length;
    if (dateModesCount > 1) {
      throw new HttpsError("invalid-argument", "날짜 필터 모드는 하나만 사용할 수 있습니다.");
    }
    // [BUG-02] hasPaymentDueFilter + hasDateRange 동시 사용 차단
    // workDate range + paymentDueDate range = 두 필드에 inequality → Firestore FAILED_PRECONDITION
    if (hasPaymentDueFilter && hasDateRange) {
      throw new HttpsError("invalid-argument", "paymentDueDateLteMs와 startMs/endMs(날짜 범위)를 동시에 사용할 수 없습니다.");
    }
    if (!hasDateRange && !hasYearMonth && !hasYearMonthRange && !hasPaymentDueFilter) {
      throw new HttpsError("invalid-argument", "startMs/endMs, yearMonth, yearMonthGte+Lte, paymentDueDateLteMs 중 하나가 필요합니다.");
    }
    if (hasDateRange) {
      if (startMs! >= endMs!) {
        throw new HttpsError("invalid-argument", "startMs < endMs이어야 합니다.");
      }
      const TWO_YEARS_MS = 2 * 365 * 24 * 60 * 60 * 1000;
      if (endMs! - startMs! > TWO_YEARS_MS) {
        throw new HttpsError("invalid-argument", "날짜 범위는 최대 2년까지 허용됩니다.");
      }
    }
    // [BUG-01] yearMonthRange 역전 검증
    if (hasYearMonthRange && filterYearMonthGte! > filterYearMonthLte!) {
      throw new HttpsError("invalid-argument", "yearMonthGte는 yearMonthLte 이하여야 합니다.");
    }

    // 권한 검증: 슈퍼어드민 OR 해당 사업장 관리자/하위관리자 — [J05] 사업장 관계 + 근태 원본 목적 capability.
    //   [P2-WF-ATT-01] raw attendance(GPS·체크인 시간 등)는 근태 운영 / 급여 권한 범위 — 하위 관리자는
    //   canManageWorkers **또는** canManageWage(기존 OR 보존 · canManageTo 단독은 callableGetWorkerReviewSummary).
    //   하위 관리자 = 두 배정 필드 + 현재 멤버 행(stale 배정 우회 방지) · 계정 상태.
    const attAuthz = await authorizeBusiness(callerUid, businessId, {
      anyPerm: ["canManageWorkers", "canManageWage"],
      deniedMessage: "해당 근태 정보를 조회할 권한이 없습니다.",
    });

    // 쿼리 실행 (Admin SDK — Firestore 보안 규칙 미적용)
    let q: admin.firestore.Query = db
      .collection("attendance")
      .where("businessId", "==", businessId);

    if (hasYearMonth) {
      q = q.where("yearMonth", "==", filterYearMonth);
    } else if (hasYearMonthRange) {
      q = q.where("yearMonth", ">=", filterYearMonthGte!).where("yearMonth", "<=", filterYearMonthLte!);
    } else if (hasDateRange) {
      q = q
        .where("workDate", ">=", Timestamp.fromMillis(startMs!))
        .where("workDate", "<", Timestamp.fromMillis(endMs!));
    }

    // [#10 수정 2026-07-15] filterWageStatus 화이트리스트 추가 — 임의 값으로 내부 상태 탐색 방지
    const VALID_WAGE_STATUSES = new Set(["pending", "calculated", "confirmed", "transferred", "wageConfirmed", "wageTransferred"]);
    if (filterWageStatus && typeof filterWageStatus === "string" && filterWageStatus.trim().length > 0) {
      if (!VALID_WAGE_STATUSES.has(filterWageStatus)) {
        throw new HttpsError("invalid-argument", `허용되지 않는 wageStatus 값입니다: ${filterWageStatus}`);
      }
      q = q.where("wageStatus", "==", filterWageStatus);
    }
    if (hasPaymentDueFilter) {
      q = q.where("paymentDueDate", "<=", Timestamp.fromMillis(paymentDueDateLteMs!));
    }
    if (filterUserId && typeof filterUserId === "string" && filterUserId.trim().length > 0) {
      q = q.where("userId", "==", filterUserId);
    }

    if (hasPaymentDueFilter) {
      q = q.orderBy("paymentDueDate", "asc").orderBy("workDate", "asc");
    } else if (!hasYearMonth && !hasYearMonthRange) {
      q = q.orderBy("workDate", "asc");
    }
    q = q.limit(10001);
    const snap = await q.get();

    const limitReached = snap.size > 10000;
    const docs = limitReached ? snap.docs.slice(0, 10000) : snap.docs;

    // [BATCH-1A] canManageWage 없는 SubAdmin에게 wageAccountNumberEncrypted 필터링
    // BUSINESS_ADMIN / SUPER_ADMIN은 항상 포함, SubAdmin은 canManageWage 체크
    //   [J05] 계좌 필드는 관계 + canManageWage — 소유자·adminIds·슈퍼관리자는 포함, 하위 관리자는 플래그(역할 이름 아님).
    const canAccessBankAccount = srvBizHasPerm(attAuthz, "canManageWage");

    // [BATCH-1B] SAFE-A allowlist constants — 비임금 SUB_ADMIN 응답 기본거부 투영
    // Firestore 키명 기준 (Dart 프로퍼티명과 다름: checkIn→checkInAt 등)
    // 새 Attendance 필드가 추가되어도 비임금 칼러에게 자동 노출되지 않음.
    // [R3-ATT-CALLABLE-WAGE-PROJECTION-PATCH 2026-09-05]
    const NONWAGE_TOP_LEVEL_ALLOWLIST = new Set([
      // Identity / Reference (7)
      "applicationId", "userId", "businessId", "businessName",
      "workDate", "workType", "yearMonth",
      // Check-in/out (Firestore 키명 — Dart checkInAt/checkOutAt 등과 다름) (10)
      "checkIn", "originalCheckIn", "checkInLat", "checkInLng", "checkInMethod",
      "checkOut", "originalCheckOut", "checkOutLat", "checkOutLng", "checkOutMethod",
      // Operational status (9)
      "status", "wageStatus", "adminConfirmed",
      "isZeroWork", "isModified", "modifyRequested",
      "modifyReason", "modifiedBy", "modifiedAt",
      // Location verification (2)
      "checkInSuspicious", "checkInDistance",
      // Work metrics non-financial (1)
      "workHours",
      // Nested — 내부는 아래 NONWAGE_WAGE_DETAIL_ALLOWLIST로 별도 재구성 (1)
      "wageDetail",
      // Metadata (2)
      "createdAt", "updatedAt",
      // Total: 32
    ]);
    const NONWAGE_WAGE_DETAIL_ALLOWLIST = new Set([
      // TIME / POLICY 14개만 허용 — MONEY 필드(baseAmount/netWage 등) 전체 제외
      "workMinutes", "overtimeMinutes", "earlyArrivalMinutes",
      "nightMinutes", "contractExcessMinutes", "premiumOvertimeMinutes",
      "scheduledMinutes", "actualMinutes", "breakMinutes",
      "appliedScheduledBreakMinutes", "additionalBreakMinutes",
      "nightAllowanceApplied", "nightIncluded",
      "wageType",
    ]);

    // [SERVER-MERGE-1 §3차] 기존 응답을 baseResponse 로 두고, purpose:'wageDay' 요청에만 후보 projection 을 붙인다(DEV 11-05).
    const baseResponse = {
      items: docs.map((d) => {
        const data = serializeFirestoreData(d.data());
        if (!canAccessBankAccount) {
          // 계좌 암호문 및 계좌 메타데이터 제거
          // canManageWage 없는 SubAdmin은 모든 은행/계좌 필드 접근 불가
          // [R3-ATT-CALLABLE-BANK-METADATA-FILTER-PATCH 2026-09-04]
          delete (data as Record<string, unknown>)["wageAccountNumberEncrypted"];
          delete (data as Record<string, unknown>)["wageAccountBankName"];
          delete (data as Record<string, unknown>)["wageAccountHolder"];
          delete (data as Record<string, unknown>)["wageAccountSnapshotAt"];
          delete (data as Record<string, unknown>)["wageAccountVerificationStatus"];
          delete (data as Record<string, unknown>)["wageAccountVerifiedAt"];
          // [BATCH-1B] 비임금 칼러 응답을 명시적 top-level allowlist로 재구성 (SAFE-A)
          // finalWage/snapshotWage/transferDate/confirmedAt 등 재무 필드는
          // allowlist 미포함으로 자동 제외 — denylist 열거 불필요.
          const sanitizedData: Record<string, unknown> = Object.fromEntries(
            Object.entries(data as Record<string, unknown>).filter(
              ([key]) => NONWAGE_TOP_LEVEL_ALLOWLIST.has(key)
            )
          );
          // wageDetail: TIME/POLICY 14개 필드만 허용 (MONEY 필드 자동 제외)
          // null/undefined/array/primitive인 경우 wageDetail 자체를 응답에서 생략
          const rawWd = (data as Record<string, unknown>)["wageDetail"];
          if (rawWd && typeof rawWd === "object" && !Array.isArray(rawWd)) {
            sanitizedData["wageDetail"] = Object.fromEntries(
              Object.entries(rawWd as Record<string, unknown>).filter(
                ([key]) => NONWAGE_WAGE_DETAIL_ALLOWLIST.has(key)
              )
            );
          } else {
            // wageDetail이 없거나 비정상 형태 — 응답에서 생략 (tryFromMap null 처리)
            delete sanitizedData["wageDetail"];
          }
          return {id: d.id, ...sanitizedData};
        }
        return {id: d.id, ...data};
      }),
      limitReached,
    };
    return await srvAttachWageDayCandidate(callerUid, request.data, docs, baseResponse);
}

// ═══════════════════════════════════════════════════════════
// [DU1 후속22 · 후보 B · SERVER-MERGE-1 §3차] 급여 일자(purpose:'wageDay') 응답 접합 — DEV 11-05 배포(lib ee151358)를 TS 로 옮겼다
// ═══════════════════════════════════════════════════════════
/**
 * callableGetAdminAttendances 가 만든 기존 응답(baseResponse)에, **W 권한 + purpose:'wageDay' + 정확한 KST 하루**일 때만
 * 관계 검증된 지원서·업무 projection 과 wageDay 요약을 붙인다. 그 밖(K-only·월·일반·purpose 없음)은 baseResponse 를 그대로 반환한다.
 *   · purpose 가 'wageDay' 가 아니면 **추가 read 0** — 권한 확인도 하지 않는다.
 *   · W 권한은 canonical srvAssertWageAuthority 그대로. 입력은 직렬화 **전** QueryDocumentSnapshot(Timestamp 그대로).
 *   · 지원서마다 부모 TO 를 먼저 읽고 소유가 맞을 때만 slot 을 읽는다. 원문 TO/slot/지원서는 반환하지 않는다.
 * @param {string} callerUid 호출자
 * @param {unknown} data 요청 data
 * @param {FirebaseFirestore.QueryDocumentSnapshot[]} docs 근태 문서
 * @param {{items: Array<Record<string, unknown>>, limitReached: unknown}} baseResponse 기존 응답
 * @return {Promise<Record<string, unknown>>} 응답
 */
async function srvAttachWageDayCandidate(
  callerUid: string, data: unknown, docs: FirebaseFirestore.QueryDocumentSnapshot[],
  baseResponse: {items: Array<Record<string, unknown>>; limitReached: unknown},
): Promise<Record<string, unknown>> {
  const d = (data ?? {}) as Record<string, unknown>;
  if (d["purpose"] !== "wageDay") return baseResponse;
  const req = {purpose: d["purpose"], businessId: d["businessId"], startMs: d["startMs"], endMs: d["endMs"],
    yearMonthGte: d["yearMonthGte"]};
  let canManageWage = false;
  try {
    await srvAssertWageAuthority(callerUid, req.businessId as string);
    canManageWage = true;
  } catch (e) {
    if (!(e instanceof HttpsError) || e.code !== "permission-denied") throw e;
  }
  if (!wdpWageDayOptIn(req, {canManageWage}).ok) return baseResponse;
  const raw = docs.map((s) => ({id: s.id, ...s.data()} as Record<string, unknown>));
  const appIds = [...new Set(raw.map((i) => i["applicationId"]).filter((x): x is string => typeof x === "string"))];
  const appsById = new Map<string, Record<string, unknown> | undefined>();
  for (const id of appIds) {
    const s = await db.collection("applications").doc(id).get();
    appsById.set(id, s.exists ? s.data() : undefined);
  }
  const cache = new Map<string, Record<string, unknown> | undefined>();
  const getOnce = async (p: string): Promise<Record<string, unknown> | undefined> => {
    if (!cache.has(p)) {
      const s = await db.doc(p).get();
      cache.set(p, s.exists ? s.data() : undefined);
    }
    return cache.get(p);
  };
  const sel = new Map<Record<string, unknown>, WdpSelection>();
  for (const a of appsById.values()) {
    if (!a || a["businessId"] !== req.businessId || typeof a["toId"] !== "string") continue;
    const to = await getOnce(`tos/${a["toId"]}`);
    const owned = !!to && to["businessId"] === req.businessId;
    const slot = owned && typeof a["slotId"] === "string" ? await getOnce(`tos/${a["toId"]}/slots/${a["slotId"]}`) : undefined;
    sel.set(a, wdpSelectLiveWorkDetail(a, {slot, to}, (l, i, w) => srvMatchWorkDetail(l, i, w), req.businessId));
  }
  const res = wdpAttachWageDayProjection({
    req, caller: {canManageWage}, items: raw, limitReached: baseResponse.limitReached,
    appsById, liveWorkDetailOf: (a) => sel.get(a),
  });
  const proj = new Map(res.items.filter((x) => x["wageApplication"]).map((x) => [x["id"], x]));
  return {
    items: baseResponse.items.map((it) => {
      const r = proj.get(it["id"]);
      return r ? {
        ...it,
        wageApplication: serializeFirestoreData(r["wageApplication"] as Record<string, unknown>),
        wageWorkDetail: serializeFirestoreData(r["wageWorkDetail"] as Record<string, unknown>),
      } : it;
    }),
    limitReached: baseResponse.limitReached,
    wageDay: res.wageDay,
  };
}

// ─── callableWorkerHasAttendanceRecord ───────────────────────────────────────
// 근무자 본인 출퇴근 기록 존재여부 확인 — applicationId 소유권 서버 검증
// [CF-MIGRATED 2026-07-15] apply_work_dialog.dart 장기공고 신청 흐름
//   · attendance list: isAdminOf only, USER 직접 list 차단됨
//   · applicationId 소유권(application.uid == callerUid) 확인 후 attendance 조회
export const callableWorkerHasAttendanceRecord = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const uid = requireAuth(request);
    const {applicationId} = (request.data ?? {}) as {applicationId?: string};
    if (!applicationId || typeof applicationId !== "string") {
      throw new HttpsError("invalid-argument", "applicationId가 필요합니다.");
    }
    const appDoc = await db.collection("applications").doc(applicationId).get();
    if (!appDoc.exists) return {hasRecord: false};
    if ((appDoc.data() as Record<string, unknown>)?.uid !== uid) {
      throw new HttpsError("permission-denied", "본인의 지원서가 아닙니다.");
    }
    const attendanceSnap = await db.collection("attendance")
      .where("applicationId", "==", applicationId)
      .limit(1)
      .get();
    return {hasRecord: !attendanceSnap.empty};
  }
);

// ─── callableAdminHasAttendanceRecord ────────────────────────────────────────
// 관리자용 출근기록 존재 여부 확인 — assertBizAdmin 서버 교차검증
// [H-CF-1] attendance list rules 미교차검증 보완
// Input:  { applicationId, businessId }
// Output: { hasRecord: boolean }
export const callableAdminHasAttendanceRecord = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {applicationId, businessId} = request.data as {
      applicationId?: string;
      businessId?: string;
    };
    if (!applicationId || !businessId) {
      throw new HttpsError("invalid-argument", "applicationId와 businessId가 필요합니다.");
    }
    // [M-32 · 판정302 §3 · 12-05] 관계 + 목적 capability(SubAdmin 은 권한 플래그까지) — assertBizAdmin 은 멤버십만 봤다.
    await authorizeBusiness(callerUid, businessId, {
      anyPerm: ["canManageWorkers", "canManageWage"],
      deniedMessage: "해당 근태 정보를 조회할 권한이 없습니다.",
    });
    const snap = await db
      .collection("attendance")
      .where("applicationId", "==", applicationId)
      .where("businessId", "==", businessId)
      .limit(1)
      .get();
    return {hasRecord: !snap.empty};
  }
);

// ─── callableGetAttendanceForClosing ─────────────────────────────────────────
// 마감관리 다이얼로그용 출근기록 조회 — assertBizAdmin 서버 교차검증
// [H-CF-1] attendance list rules 미교차검증 보완
// [P0-C] monthStartMs/monthEndExclusiveMs optional — 미전달 시 전체 기간 반환 (HOME 마감 미처리 전체 기간 조회 지원)
// Input:  { businessId, applicationIds: string[], monthStartMs?: number, monthEndExclusiveMs?: number }
// Output: { records: Array<{id, applicationId, workDate, status, wageStatus}> }
export const callableGetAttendanceForClosing = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {businessId, applicationIds, monthStartMs, monthEndExclusiveMs} =
      request.data as {
        businessId?: string;
        applicationIds?: string[];
        monthStartMs?: number;
        monthEndExclusiveMs?: number;
      };
    if (!businessId || !Array.isArray(applicationIds)) {
      throw new HttpsError("invalid-argument", "필수 파라미터가 없습니다.");
    }
    if (applicationIds.length > 500) {
      throw new HttpsError("invalid-argument", "applicationIds는 최대 500개입니다.");
    }
    // [M-32 · 판정302 §3 · 12-05] 관계 + 목적 capability(SubAdmin 은 권한 플래그까지) — assertBizAdmin 은 멤버십만 봤다.
    await authorizeBusiness(callerUid, businessId, {
      anyPerm: ["canManageWorkers", "canManageWage"],
      deniedMessage: "해당 근태 정보를 조회할 권한이 없습니다.",
    });

    // [P0-C] 날짜 파라미터 optional — null이면 전체 기간 반환
    const monthStart = monthStartMs != null ? Timestamp.fromMillis(monthStartMs) : null;
    const monthEndExclusive = monthEndExclusiveMs != null ? Timestamp.fromMillis(monthEndExclusiveMs) : null;
    const records: Array<{
      id: string;
      applicationId: string;
      workDate: {_seconds: number; _nanoseconds: number};
      status: string;
      wageStatus: string;
    }> = [];

    // 30개 단위 병렬 처리 (클라이언트와 동일 패턴)
    const CHUNK = 30;
    for (let i = 0; i < applicationIds.length; i += CHUNK) {
      const chunk = applicationIds.slice(i, i + CHUNK);
      const snaps = await Promise.all(
        chunk.map((appId) =>
          db.collection("attendance")
            .where("applicationId", "==", appId)
            .where("businessId", "==", businessId)
            .get()
        )
      );
      for (const snap of snaps) {
        for (const doc of snap.docs) {
          const d = doc.data();
          const workDateTs = d["workDate"] as Timestamp | undefined;
          if (!workDateTs) continue;
          // [P0-C] 날짜 파라미터가 있는 경우에만 범위 필터링 (없으면 전체 기간 반환)
          if (monthStart && monthEndExclusive &&
              (workDateTs.toMillis() < monthStart.toMillis() ||
               workDateTs.toMillis() >= monthEndExclusive.toMillis())) continue;
          records.push({
            id: doc.id,
            applicationId: d["applicationId"] as string,
            workDate: {_seconds: workDateTs.seconds, _nanoseconds: workDateTs.nanoseconds},
            status: (d["status"] as string | undefined) ?? "",
            wageStatus: (d["wageStatus"] as string | undefined) ?? "",
          });
        }
      }
    }
    return {records};
  }
);

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  srvHandleGetMyMonthlyAttendances,
  srvReadMyMonthlyAttendances,
  srvHandleGetAdminAttendances,
};
