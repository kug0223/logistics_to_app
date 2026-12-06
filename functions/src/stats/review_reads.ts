// stats/review_reads.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-04 S2-분할 · stats/reviews.ts 에서 나눔).
import {HttpsError} from "firebase-functions/v2/https";
import * as admin from "firebase-admin";
import {isSuperAdmin, requireAuth, authorizeBusiness, checkBusiness, srvAssignedSubAdminBusinessIds, srvBizHasPerm} from "../common/guard";
import {onCall} from "../common/callable";
import {serializeFirestoreData} from "../common/errors";
import {db} from "../common/firebase";
import {_sendReviewRequestNotification} from "../common/notify";

// ─── 4. callableGetMonthlyReviewsByBiz ───────────────────────────────────────
export const callableGetMonthlyReviewsByBiz = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);

    const {
      businessId, reviewType, isPublished, reviewYear, reviewMonth,
      targetUserId, limit: rawLimit, startAfterId,
    } = (request.data ?? {}) as {
      businessId?: string; reviewType?: string; isPublished?: boolean;
      reviewYear?: number; reviewMonth?: number; targetUserId?: string;
      limit?: number; startAfterId?: string;
    };

    if (!businessId || typeof businessId !== "string" || businessId.trim().length === 0) {
      throw new HttpsError("invalid-argument", "businessId가 필요합니다.");
    }

    // [SECURITY-ADMIN-REVIEW-MR-CALLABLE-GATE 2026-09-05 · J01]
    // 개인 근로자 평가 원문(full private review docs)을 반환 — 하위 관리자는 canManageWorkers 필수
    //   (wage-only / To-only / 권한 없는 하위 관리자 차단). 소유자·adminIds·슈퍼관리자는 관계로 통과 —
    //   역할 이름으로 건너뛰지 않는다(다른 사업장 소유자가 이 사업장 하위 관리자면 플래그를 본다).
    await authorizeBusiness(callerUid, businessId, {perm: "canManageWorkers"});

    const cap = Math.min(
      typeof rawLimit === "number" && rawLimit > 0 ? rawLimit : 100,
      1000
    );

    let q: admin.firestore.Query = db
      .collection("monthly_reviews")
      .where("businessId", "==", businessId);

    // [SECURITY-ADMIN-REVIEW-MR-ENUM-FIX 2026-09-05]
    // 기존 VALID_REVIEW_TYPES("MONTHLY","PERIOD","SPOT","EXIT")는 ReviewType enum
    // 실제 wire 값("ADMIN_TO_USER"/"USER_TO_BUSINESS")과 불일치.
    // 모든 active caller가 ADMIN_TO_USER 또는 USER_TO_BUSINESS를 전송하므로
    // stale validator 단독 유지 시 모든 호출이 invalid-argument로 실패.
    // [주의] 이 enum fix는 canManageWorkers gate와 반드시 함께 적용되어야 함.
    // enum fix 단독 적용 시 wage-only SUB_ADMIN이 private review에 접근 가능해짐.
    const VALID_REVIEW_TYPES = new Set(["ADMIN_TO_USER", "USER_TO_BUSINESS"]);
    if (reviewType !== undefined && !VALID_REVIEW_TYPES.has(reviewType as string)) {
      throw new HttpsError("invalid-argument", `허용되지 않는 reviewType 값입니다: ${reviewType}`);
    }
    if (reviewType) q = q.where("reviewType", "==", reviewType);
    if (isPublished !== undefined) q = q.where("isPublished", "==", isPublished);
    if (reviewYear !== undefined) q = q.where("reviewYear", "==", reviewYear);
    if (reviewMonth !== undefined) q = q.where("reviewMonth", "==", reviewMonth);
    if (targetUserId) q = q.where("targetUserId", "==", targetUserId);

    if (startAfterId) {
      const cursorSnap = await db.collection("monthly_reviews").doc(startAfterId).get();
      if (cursorSnap.exists) {
        // [L-1 수정 2026-07-15] 커서 businessId 교차검증 — 타 사업장 ID로 커서 조작 방지
        if (cursorSnap.data()?.businessId !== businessId) {
          throw new HttpsError("permission-denied", "커서 문서가 해당 사업장 소속이 아닙니다.");
        }
        q = q.startAfter(cursorSnap);
      }
    }

    q = q.limit(cap);
    const snap = await q.get();

    return {
      reviews: snap.docs.map((d) => ({id: d.id, ...serializeFirestoreData(d.data())})),
    };
  }
);

// ─── 4-B. callableGetMonthlyReviewStatsByBiz ─────────────────────────────────
// [SECURITY-ADMIN-REVIEW-STATS-AGGREGATE 2026-09-05]
// 개별 리뷰 원문 없이 집계 수치만 반환 — AdminStats 재고용률/평점 산출 전용.
// 권한: BUSINESS_ADMIN / SUPER_ADMIN / SUB_ADMIN(canManageWage).
// PRIV-B 소표본 억제: wage-only SUB_ADMIN + reviewCount < 3 → suppressed=true, null metrics.
// PARAM-B: 허용된 키 이외 거부. reviewType/isPublished/targetUserId/limit 서버 고정.
// 완전 범위 쿼리(no limit) — silent truncation 금지.
export const callableGetMonthlyReviewStatsByBiz = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);

    // [PARAM-B] 허용된 키만 수락 — 미지정 파라미터 즉시 거부
    const ALLOWED_KEYS = new Set(["businessId", "reviewYear", "reviewMonth"]);
    const receivedKeys = Object.keys(request.data ?? {});
    const unknownKeys = receivedKeys.filter((k) => !ALLOWED_KEYS.has(k));
    if (unknownKeys.length > 0) {
      throw new HttpsError(
        "invalid-argument",
        `지원하지 않는 파라미터: ${unknownKeys.join(", ")}`
      );
    }

    const {businessId, reviewYear, reviewMonth} = (request.data ?? {}) as {
      businessId?: string;
      reviewYear?: number;
      reviewMonth?: number;
    };

    // businessId 검증
    if (!businessId || typeof businessId !== "string" || businessId.trim().length === 0) {
      throw new HttpsError("invalid-argument", "businessId가 필요합니다.");
    }

    // reviewYear 검증 (required)
    if (
      reviewYear === undefined ||
      typeof reviewYear !== "number" ||
      !Number.isInteger(reviewYear)
    ) {
      throw new HttpsError("invalid-argument", "reviewYear는 정수여야 합니다.");
    }

    // reviewMonth 검증 (optional)
    if (reviewMonth !== undefined) {
      if (
        typeof reviewMonth !== "number" ||
        !Number.isInteger(reviewMonth) ||
        reviewMonth < 1 ||
        reviewMonth > 12
      ) {
        throw new HttpsError("invalid-argument", "reviewMonth는 1~12 정수여야 합니다.");
      }
    }

    // 1–2. [J01] 사업장 관계 + canManageWage(endpoint authorization) · suppression 여부 판단.
    //   canManageWorkers 부재 → PRIV-B 억제 대상(canManageWorkers 는 인가 기준이 아님 — 억제 여부 판단에만 사용).
    //   소유자·adminIds·슈퍼관리자는 관계로 통과(억제 없음) — 역할 이름으로 가르지 않는다.
    const wrAuthz = await authorizeBusiness(callerUid, businessId, {perm: "canManageWage"});
    const isWageOnlySubAdmin = !srvBizHasPerm(wrAuthz, "canManageWorkers");

    // 3. 완전 범위 쿼리 — limit 없음 (silent truncation 금지)
    let q: admin.firestore.Query = db
      .collection("monthly_reviews")
      .where("businessId", "==", businessId)
      .where("reviewType", "==", "ADMIN_TO_USER")
      .where("reviewYear", "==", reviewYear);

    if (reviewMonth !== undefined) {
      q = q.where("reviewMonth", "==", reviewMonth);
    }

    const snap = await q.get();

    // 4. CF 내부 집계 — 개별 리뷰 행 미반환
    let reviewCount = 0;
    let ratingSum = 0;
    let rehireYesCount = 0;
    let rehireNoCount = 0;
    const positiveTagCounts: Record<string, number> = {};
    // [ANNUAL DIFFERENCING DEFENSE] wage-only annual 요청 전용 — 월별 리뷰 건수 추적
    // annual - Σ(visible monthly) 차분으로 억제 월 역산을 방지하기 위해 사용.
    const monthCounts: Record<number, number> = {};
    let hasUnsafeMonthBucket = false; // reviewMonth 누락/비정수/범위초과 문서 감지

    for (const doc of snap.docs) {
      const data = doc.data();
      reviewCount++;

      // rating: 누락/비정수/소수점 → fail-closed (부분 집계 금지)
      // Number.isInteger 추가: Flutter DTO는 ratingSum을 int로 파싱하므로
      // 소수점 rating이 서버에 저장된 경우 조용한 정밀도 손실 방지.
      const rawRating = data["rating"];
      if (
        typeof rawRating !== "number" ||
        !Number.isFinite(rawRating) ||
        !Number.isInteger(rawRating)
      ) {
        throw new HttpsError(
          "failed-precondition",
          `리뷰 문서 ${doc.id}의 rating 필드가 유효하지 않습니다.`
        );
      }
      ratingSum += rawRating;

      // wouldRehire: null/missing → 집계 제외 (설계 의도)
      const wouldRehire = data["wouldRehire"];
      if (wouldRehire === true) rehireYesCount++;
      else if (wouldRehire === false) rehireNoCount++;

      // positiveTags only (improvementTagCounts: active consumer 없음 → 미반환)
      const tags = data["positiveTags"];
      if (Array.isArray(tags)) {
        for (const tag of tags) {
          if (typeof tag === "string") {
            positiveTagCounts[tag] = (positiveTagCounts[tag] ?? 0) + 1;
          }
        }
      }

      // [ANNUAL DIFFERENCING DEFENSE] wage-only annual 요청 시 monthly partition 추적
      // reviewMonth === undefined = 월 필터 없는 연간 쿼리
      if (isWageOnlySubAdmin && reviewMonth === undefined) {
        const storedMonth = data["reviewMonth"];
        if (
          typeof storedMonth !== "number" ||
          !Number.isInteger(storedMonth) ||
          storedMonth < 1 ||
          storedMonth > 12
        ) {
          // reviewMonth 누락/비정수/범위초과 → 해당 문서를 특정 월에 귀속 불가
          // privacy fail-safe: annual 집계 억제 트리거
          hasUnsafeMonthBucket = true;
        } else {
          monthCounts[storedMonth] = (monthCounts[storedMonth] ?? 0) + 1;
        }
      }
    }

    // 5. PRIV-B 소표본 억제
    // [SECURITY-MONTHLY-REVIEWS-STATS-DIFFERENCING 2026-09-05]
    // monthly(reviewMonth 있음): 해당 월 reviewCount < 3 → suppressed
    // annual(reviewMonth 없음): 아래 중 하나라도 해당 → suppressed
    //   a) 1개라도 0 < monthCount < 3인 달 존재 (low-sample month)
    //   b) hasUnsafeMonthBucket (reviewMonth 이상 문서)
    // 이유: annual - Σ(unsuppressed monthly) = suppressed 달 복원 차단
    let shouldSuppress = false;
    if (isWageOnlySubAdmin) {
      if (reviewMonth !== undefined) {
        // monthly: reviewCount > 0 조건 추가 — 0건은 SUPPRESSED 아닌 NO_DATA
        // [SECURITY-MONTHLY-REVIEWS-STATS-ZERO-COUNT 2026-09-05]
        shouldSuppress = reviewCount > 0 && reviewCount < 3;
      } else {
        // annual: differencing-safe per-month 검사
        const hasLowSampleMonth = Object.values(monthCounts).some(
          (c) => c > 0 && c < 3
        );
        shouldSuppress = hasLowSampleMonth || hasUnsafeMonthBucket;
      }
    }

    if (shouldSuppress) {
      return {
        reviewCount,
        suppressed: true,
        ratingSum: null,
        rehireYesCount: null,
        rehireNoCount: null,
        positiveTagCounts: null,
      };
    }

    return {
      reviewCount,
      suppressed: false,
      ratingSum,
      rehireYesCount,
      rehireNoCount,
      positiveTagCounts,
    };
  }
);

// ─── 5. callableGetReviewRequestsByBiz ───────────────────────────────────────
export const callableGetReviewRequestsByBiz = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);

    const {
      businessId, adminStatus, isPublished, limit: rawLimit,
    } = (request.data ?? {}) as {
      businessId?: string; adminStatus?: string; isPublished?: boolean; limit?: number;
    };

    if (!businessId || typeof businessId !== "string" || businessId.trim().length === 0) {
      throw new HttpsError("invalid-argument", "businessId가 필요합니다.");
    }

    // [SECURITY-ADMIN-REVIEW-CALLABLE-GATE 2026-09-05 · J01] 하위 관리자는 canManageWorkers 필수.
    //   소유자·adminIds·슈퍼관리자는 관계로 통과 — 역할 이름으로 건너뛰지 않는다.
    await authorizeBusiness(callerUid, businessId, {perm: "canManageWorkers"});

    const cap = Math.min(
      typeof rawLimit === "number" && rawLimit > 0 ? rawLimit : 200,
      1000
    );

    let q: admin.firestore.Query = db
      .collection("review_requests")
      .where("businessId", "==", businessId);

    // [BUG-07] 잘못된 adminStatus 조용히 무시 → 전체 문서 반환 위험. throw로 변경
    const VALID_ADMIN_STATUSES = new Set(["pending", "approved", "rejected", "hidden"]);
    if (adminStatus !== undefined && !VALID_ADMIN_STATUSES.has(adminStatus as string)) {
      throw new HttpsError("invalid-argument", `허용되지 않는 adminStatus 값입니다: ${adminStatus}`);
    }
    if (adminStatus) q = q.where("adminStatus", "==", adminStatus);
    if (isPublished !== undefined) q = q.where("isPublished", "==", isPublished);

    q = q.limit(cap);
    const snap = await q.get();

    return {
      reviewRequests: snap.docs.map((d) => ({id: d.id, ...serializeFirestoreData(d.data())})),
    };
  }
);

// ─── callableGetMonthlyReviewsForUser ────────────────────────────────────────
// 특정 사용자의 월별 리뷰 목록 조회 — Admin SDK 권한 검증
// [RULE-FIX-CF 2026-07-13] monthly_reviews admin path 규칙 근본 해결
// Input : targetUserId (필수), businessId? (슈퍼어드민 아니면 필수), reviewType?,
//         publishedOnly? (기본 false), limit? (기본 5, 최대 50)
// Output: { items: [{id: string, ...fields}] }
export const callableGetMonthlyReviewsForUser = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {targetUserId, businessId, reviewType, publishedOnly, limit: rawLimit} =
      (request.data ?? {}) as {
        targetUserId?: string;
        businessId?: string;
        reviewType?: string;
        publishedOnly?: boolean;
        limit?: number;
      };

    if (!targetUserId || typeof targetUserId !== "string" || targetUserId.trim().length === 0) {
      throw new HttpsError("invalid-argument", "targetUserId가 필요합니다.");
    }

    const callerSnap = await db.collection("users").doc(callerUid).get();
    if (!isSuperAdmin(callerSnap.data())) {
      if (!businessId || typeof businessId !== "string" || businessId.trim().length === 0) {
        throw new HttpsError("invalid-argument", "슈퍼어드민이 아닌 경우 businessId가 필요합니다.");
      }
      // [M-32 · 판정302 §3 · 12-05] 관계 + 목적 capability(SubAdmin 은 권한 플래그까지) — assertBizAdmin 은 멤버십만 봤다.
      //   근무 이력(지원 검토·근무자 운영·계약) 화면과 같은 사람 다루는 권한 — 급여 전용은 집계만(소표본 억제).
      await authorizeBusiness(callerUid, businessId, {
        anyPerm: ["canManageTo", "canManageWorkers", "canManageContract"],
        deniedMessage: "이 근무자의 평가를 볼 권한이 없습니다.",
      });
    }

    const cap = Math.min(
      typeof rawLimit === "number" && rawLimit > 0 ? rawLimit : 5,
      50
    );

    let q: admin.firestore.Query = db
      .collection("monthly_reviews")
      .where("targetUserId", "==", targetUserId);

    if (businessId) q = q.where("businessId", "==", businessId);
    if (reviewType) q = q.where("reviewType", "==", reviewType);
    if (publishedOnly === true) q = q.where("isPublished", "==", true);

    q = q.orderBy("createdAt", "desc").limit(cap);

    const snap = await q.get();
    const items = snap.docs.map(d => ({id: d.id, ...serializeFirestoreData(d.data())}));
    return {items};
  }
);

// ─── callableGetReviewsForUser ────────────────────────────────────────────────
// USER 본인 수신 리뷰 목록 (전체/공개) + ADMIN이 다른 유저 공개 리뷰 조회
// 본인(callerUid == targetUserId)이면 미공개 포함 가능; 타인은 isPublished==true 강제
export const callableGetReviewsForUser = onCall(
  {region: "asia-northeast3", enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const callerUid = requireAuth(request);
    const { targetUserId, isPublishedOnly, limit: rawLimit, startAfterId, reviewType } =
      (request.data ?? {}) as {
        targetUserId?: string; isPublishedOnly?: boolean; limit?: number;
        startAfterId?: string; reviewType?: string;
      };
    if (!targetUserId || typeof targetUserId !== "string") {
      throw new HttpsError("invalid-argument", "targetUserId가 필요합니다.");
    }
    const cap = Math.min(typeof rawLimit === "number" ? rawLimit : 30, 500);
    const isSelf = callerUid === targetUserId;
    // [.63 후보 RFU ①] 타인 리뷰는 관리자 화면(근로자 상세)만 읽는다. 일반 사용자가 uid 를 바꿔 남의 리뷰를 읽지 못한다.
    if (!isSelf) {
      // [.64 RFU2 · J01] 관리자 화면(근로자 상세)만 — 규칙(subAdminCanManageWorkers)과 같게 '인력 관리'.
      //   후보 = 관리 목록(managedBusinessIds · 후보일 뿐) ∪ 두 배정 필드. 그중 **한 사업장이라도** 관계로 인가되면
      //   (소유자·adminIds 는 관계로, 하위 관리자는 현재 멤버 행 + canManageWorkers) 허용. 역할 이름으로 열지 않는다.
      const caller = (await db.collection("users").doc(callerUid).get()).data() ?? {};
      let canRead = isSuperAdmin(caller);
      if (!canRead) {
        const managed = ((caller["managedBusinessIds"] as unknown[] | undefined) ?? [])
          .filter((x): x is string => typeof x === "string" && x.length > 0 && !x.includes("/"));
        const ids = [...new Set([...managed, ...srvAssignedSubAdminBusinessIds(caller)])];
        for (const bid of ids) {
          if (await checkBusiness(callerUid, bid, {perm: "canManageWorkers"})) { canRead = true; break; }
        }
      }
      if (!canRead) {
        throw new HttpsError("permission-denied", "다른 사용자의 리뷰는 조회할 수 없습니다.");
      }
    }
    let q: admin.firestore.Query = db.collection("monthly_reviews")
      .where("targetUserId", "==", targetUserId);
    if (reviewType && typeof reviewType === "string") {
      q = q.where("reviewType", "==", reviewType);
    }
    if (!isSelf || isPublishedOnly === true) {
      q = q.where("isPublished", "==", true);
    }
    q = q.limit(cap + 1);
    if (startAfterId && typeof startAfterId === "string") {
      const cursorSnap = await db.collection("monthly_reviews").doc(startAfterId).get();
      // [L-5-FIX] cursor targetUserId 교차검증 — 타 유저 리뷰 docId로 페이지 위치 조작 차단
      if (cursorSnap.exists && cursorSnap.data()?.["targetUserId"] === targetUserId) {
        q = q.startAfter(cursorSnap);
      }
    }
    const snap = await q.get();
    const hasMore = snap.docs.length > cap;
    const docs = hasMore ? snap.docs.slice(0, cap) : snap.docs;
    // [.63 후보 RFU ②③] 본인 응답 — 관리자 전용(코멘트·재고용 의사)은 빼고, 공개 전 리뷰는 머리 정보만.
    const SELF_PENDING_KEYS = ["reviewKey", "reviewType", "businessId", "businessName", "targetUserId",
      "targetUserName", "reviewYear", "reviewMonth", "isPublished", "createdAt", "requestId"];
    const selfView = (data: admin.firestore.DocumentData): Record<string, unknown> => {
      if (data["isPublished"] !== true) {
        return Object.fromEntries(SELF_PENDING_KEYS.filter((k) => k in data).map((k) => [k, data[k]]));
      }
      const rest = {...data};
      delete rest["comment"];
      delete rest["wouldRehire"];
      delete rest["reviewerId"];
      delete rest["reviewerName"];
      return rest;
    };
    return {
      reviews: docs.map((d) => ({id: d.id, ...serializeFirestoreData(isSelf ? selfView(d.data()) : d.data())})),
      hasMore,
      lastDocId: docs.length > 0 ? docs[docs.length - 1].id : null,
    };
  }
);

