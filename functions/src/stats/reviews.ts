// stats/reviews.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {onDocumentCreated} from "firebase-functions/v2/firestore";
import {HttpsError} from "firebase-functions/v2/https";
import {Timestamp} from "firebase-admin/firestore";
import * as admin from "firebase-admin";
import {onCall, srvDeletionBarrierExistsInTx} from "../common/callable";
import {db} from "../common/firebase";
import {_sendReviewRequestNotification} from "../common/notify";
import {srvFindFinalizedWorkDocId, srvIsActualFinalizedWork, srvMonthWorkQuery} from "../common/payroll";
import {srvRestoreReviewEligibility} from "../common/reviews";
import {CONFIRMED_STATUSES} from "../common/statuses";
import {requireAuth, requireSuperAdmin, authorizeBusiness} from "../common/guard";
import {kstDayStartMs, kstWall, parseKstMonthKey} from "../common/kst";

/**
 * 월 단위 review eligibility.
 *
 * ALfit의 review key는 `businessId_workerId_year_month`라 shift 1건이 아니라
 * **월 단위 상호 평가**다. 따라서 조건도 attendance 한 건이 아니라
 * "그 달에 실제 근무가 하나라도 있었는가"다.
 *
 *   정상 3일 + NO_SHOW 1일 → eligible   (근무 경험이 실재한다)
 *   NO_SHOW 1일 + 결근 1일  → 불가
 *   근태 미확정            → 보류 (시간 경과만으로 생성하지 않는다)
 *
 * NO_SHOW 사건 자체는 리뷰에 포함되지 않고 reliability 쪽에 남는다.
 *
 * 인덱스: attendance (userId, businessId, yearMonth, wageStatus) — 기존 인덱스의
 * prefix라 추가 인덱스가 필요 없다.
 *
 * @param {string} businessId 사업장 ID
 * @param {string} workerId 근로자 uid
 * @param {string} yearMonth "YYYY-MM"
 * @return {Promise<boolean>} 실제 근무가 1건 이상 확정됐으면 true
 */
async function srvHasActualWorkInMonth(
  businessId: string,
  workerId: string,
  yearMonth: string
): Promise<boolean> {
  return (await srvFindFinalizedWorkDocId(
    businessId, workerId, yearMonth)) != null;
}

/**
 * [R7-RER.2A §4] 월 자격을 **transaction 안에서** 센다.
 *
 *   `tx.get(query)` 는 일치 문서에 읽기 잠금을 건다. 그래서 이 판정은
 *   마감 취소의 문서별 transaction 과 직렬화된다 — 질의와 쓰기 사이에
 *   취소가 끼어들어 판정이 뒤집히는 구간이 없다.
 *
 * @param {FirebaseFirestore.Transaction} tx 호출자의 transaction
 * @param {string} businessId 사업장 ID
 * @param {string} workerId 근로자 uid
 * @param {string} yearMonth "YYYY-MM"
 * @return {Promise<boolean>} 실제 근무가 1건 이상 확정됐으면 true
 */
async function srvHasActualWorkInMonthTx(
  tx: FirebaseFirestore.Transaction,
  businessId: string,
  workerId: string,
  yearMonth: string
): Promise<boolean> {
  const snap = await tx.get(
    srvMonthWorkQuery(businessId, workerId, yearMonth));
  return snap.docs.some((d) =>
    srvIsActualFinalizedWork(d.get("status"), d.get("wageStatus"))
  );
}

/**
 * [R7-RER.2 §3C] 월 단위 복구 — 보류된 요청만 대상으로 한다.
 *
 *   요청 문서를 먼저 1건 읽어 보류 여부를 본다. 보류가 아니면 attendance
 *   질의를 하지 않는다 — 정상 경로의 읽기를 늘리지 않는다.
 *
 * @param {string} requestKey review_requests 문서 id
 * @param {string} businessId 사업장 ID
 * @param {string} workerId 근로자 uid
 * @param {string} yearMonth "YYYY-MM"
 * @return {Promise<boolean>} 보류가 풀렸으면 true
 */
async function srvRestoreReviewEligibilityByMonth(
  requestKey: string,
  businessId: string,
  workerId: string,
  yearMonth: string
): Promise<boolean> {
  try {
    const reqSnap = await db.collection("review_requests")
      .doc(requestKey).get();
    if (!reqSnap.exists) return false;
    if (!reqSnap.data()?.eligibilitySuspendedAt) return false;
    const survivorId = await srvFindFinalizedWorkDocId(
      businessId, workerId, yearMonth);
    if (!survivorId) return false;
    return await srvRestoreReviewEligibility(requestKey, survivorId, workerId);
  } catch (e) {
    console.error(`[리뷰 자격 복구-월] 실패 (${requestKey}):`, e);
    return false;
  }
}

// ═══════════════════════════════════════════════════════════
// 📋 전날 완료된 단기 근무 → review_requests 자동 생성
// ═══════════════════════════════════════════════════════════

/**
 * 전날 workDate인 CONFIRMED 지원서를 조회해 review_requests 생성
 * - doc ID = requestKey(businessId_workerId_year_month) → 멱등성 보장
 * - 이미 존재하는 요청은 set({ merge: false }) 무시됨
 * @param {Timestamp} now - 현재 시간
 */
async function createPendingReviewRequests(now: Timestamp): Promise<void> {
  try {
    // 14일 윈도우 소급 적용 — create()가 멱등적이므로 중복 없음
    // workDate는 KST로 생성되어 UTC Timestamp로 저장 → KST 기준으로 윈도우 계산 후 UTC 역변환
    const todayStartMs = kstDayStartMs(now);
    const windowEnd = new Date(todayStartMs - 1); // KST 어제 23:59:59.999
    const windowStart = new Date(todayStartMs - 14 * 24 * 60 * 60 * 1000); // KST 14일 전 00:00

    const [snap, longTermSnap] = await Promise.all([
      db.collection("applications")
        .where("status", "in", CONFIRMED_STATUSES)
        .where("workDate", ">=", Timestamp.fromDate(windowStart))
        .where("workDate", "<=", Timestamp.fromDate(windowEnd))
        .limit(500)
        .get(),
      db.collection("applications")
        .where("status", "in", CONFIRMED_STATUSES)
        .where("workEndDate", ">=", Timestamp.fromDate(windowStart))
        .where("workEndDate", "<=", Timestamp.fromDate(windowEnd))
        .limit(500)
        .get(),
    ]);

    const allDocs = [...snap.docs, ...longTermSnap.docs];
    if (allDocs.length === 0) {
      console.log("  ✅ [리뷰 요청] 처리할 지원서 없음");
      return;
    }

    // ── 배치 사전 조회: users (applicantName 없는 경우) ──────────────────
    const missingNameWorkerIds = new Set<string>();
    for (const doc of allDocs) {
      const data = doc.data();
      if (!(data.applicantName as string | undefined) && data.uid) {
        missingNameWorkerIds.add(data.uid as string);
      }
    }
    const userNameMap = new Map<string, string>();
    if (missingNameWorkerIds.size > 0) {
      const workerIdList = [...missingNameWorkerIds];
      // [PERF] getAll 청크 병렬 처리 (30개 제한 × N청크 → 병렬)
      const nameChunks = [];
      for (let i = 0; i < workerIdList.length; i += 30) {
        nameChunks.push(workerIdList.slice(i, i + 30));
      }
      const nameResults = await Promise.all(nameChunks.map((chunk) =>
        db.getAll(...chunk.map((id) => db.collection("users").doc(id)))
      ));
      for (const docs of nameResults) {
        for (const d of docs) {
          if (d.exists) userNameMap.set(d.id, (d.data() as any)?.name ?? "근무자");
        }
      }
    }

    // ── 배치 사전 조회: monthly_reviews ─────────────────────────────────
    const reviewKeys = new Set<string>();
    for (const doc of allDocs) {
      const data = doc.data();
      const workerId = data.uid as string;
      const businessId = data.businessId as string;
      if (!workerId || !businessId) continue;
      // workDate 기반 키 (단기) 또는 workEndDate 기반 키 (장기) 모두 수집
      const dateField = snap.docs.includes(doc) ? data.workDate : data.workEndDate;
      if (!dateField) continue;
      const {year: y, month: m} = kstWall(dateField as Timestamp);
      reviewKeys.add(`${businessId}_${workerId}_${y}_${m}`);
    }
    const existingReviewSet = new Set<string>();
    if (reviewKeys.size > 0) {
      const reviewKeyList = [...reviewKeys];
      // [PERF] getAll 청크 병렬 처리
      const reviewChunks = [];
      for (let i = 0; i < reviewKeyList.length; i += 30) {
        reviewChunks.push(reviewKeyList.slice(i, i + 30));
      }
      const reviewResults = await Promise.all(reviewChunks.map((chunk) =>
        db.getAll(...chunk.map((k) => db.collection("monthly_reviews").doc(k)))
      ));
      for (const docs of reviewResults) {
        for (const d of docs) {
          if (d.exists) existingReviewSet.add(d.id);
        }
      }
    }

    let created = 0;

    // ── 단기 지원서 처리 ─────────────────────────────────────────────────
    // [PERF-2026-07-16] 순차 → chunk-20 병렬 처리 (requestKey 간 독립적)
    const CHUNK_RR = 20;
    for (let ci = 0; ci < snap.docs.length; ci += CHUNK_RR) {
      const chunk = snap.docs.slice(ci, ci + CHUNK_RR);
      const chunkResults = await Promise.allSettled(
        chunk.map(async (doc): Promise<boolean> => {
          const data = doc.data();
          const workerId = data.uid as string;
          const businessId = data.businessId as string;
          if (!workerId || !businessId) return false;

          const workDate = (data.workDate as Timestamp).toDate();
          const {year, month} = kstWall(workDate);

          const requestKey = `${businessId}_${workerId}_${year}_${month}`;
          const requestRef = db.collection("review_requests").doc(requestKey);

          // [SYSTEM-INTEGRATION-R0.2] 시간이 지났다는 것만으로 만들지 않는다.
          //   scheduler는 복구 역할이므로 trigger와 **같은** eligibility를 쓴다.
          const ymKey = `${year}-${String(month).padStart(2, "0")}`;
          if (!(await srvHasActualWorkInMonth(businessId, workerId, ymKey))) {
            return false;
          }

          const deadline = new Date(workDate);
          deadline.setDate(deadline.getDate() + 14);

          const adminAlreadyReviewed = existingReviewSet.has(requestKey);
          const workerName = (data.applicantName as string | undefined)
            || userNameMap.get(workerId)
            || "근무자";

          try {
            // [R7-P4.4E.11C.0C.0a.4.2 §39·§41·§44] 삭제 중/삭제된 근로자에게는
            //   새 리뷰 요청을 만들지 않는다. `workerId` 는 탈퇴 익명화
            //   대상이고, 이 스케줄러는 Auth 가 사라진 뒤에도 돈다 —
            //   그때 만들면 지울 주인이 없다.
            //
            //   barrier read 와 create 가 **같은 transaction** 에 있다(§6).
            //   transaction 밖 precheck 는 freeze-first race 를 닫지 못한다.
            const skippedByBarrier = await db.runTransaction(async (tx) => {
              if (await srvDeletionBarrierExistsInTx(tx, workerId)) return true;
              // [R7-RER.2B §4] 위(5478)의 자격 질의는 transaction **밖**이다.
              //   그래서 질의와 create 사이에 관리자가 마감을 취소하면,
              //   이 transaction 의 read-set 에는 근태가 없어 재시도도 일어나지
              //   않고 **낡은 eligible=true 로 활성 토큰**이 만들어졌다.
              //   barrier 가 이미 같은 이유로 transaction 안에 들어와 있다 —
              //   자격도 같은 경계에 있어야 한다. 공용 tx 판정을 재사용한다.
              if (!(await srvHasActualWorkInMonthTx(
                tx, businessId, workerId, ymKey))) {
                return true;
              }
              tx.create(requestRef, {
                requestKey,
                businessId,
                businessName: data.businessName ?? "",
                workerId,
                workerName,
                reviewYear: year,
                reviewMonth: month,
                deadline: Timestamp.fromDate(deadline),
                adminStatus: adminAlreadyReviewed ? "submitted" : "pending",
                workerStatus: "pending",
                adminReviewId: adminAlreadyReviewed ? requestKey : null,
                workerReviewId: null,
                isPublished: false,
                publishedAt: null,
                createdAt: Timestamp.now(),
              });
              return false;
            });
            if (skippedByBarrier) {
              // [§7] 삭제 중 계정은 재시도 대상이 아니다 — no-op 으로 수렴.
              return false;
            }

            if (!adminAlreadyReviewed) {
              await _sendReviewRequestNotification(
                businessId, workerName,
                requestKey, year, month, "admin", businessId
              );
            }
            await _sendReviewRequestNotification(
              workerId, data.businessName ?? "사업장",
              requestKey, year, month, "worker", businessId
            );
            return true;
          } catch (err: any) {
            if (err?.code !== 6) throw err;
            try {
              const existing = await requestRef.get();
              if (existing.exists && !existing.data()?.workerName) {
                await requestRef.update({ workerName });
              }
            } catch (e) { console.warn("[createPendingReviewRequests] 단기 workerName 업데이트 실패 (무시):", e); }
            // [R7-RER.2 §3C] scheduler 는 복구 역할이다. 마감 취소 호출이
            //   복구 단계 전에 죽으면 자격이 있는 달이 보류된 채 남는다 —
            //   그 상태를 여기서 되돌린다. 보류된 문서가 아니면 질의도 하지
            //   않는다(읽기 증가 없음).
            await srvRestoreReviewEligibilityByMonth(
              requestKey, businessId, workerId, ymKey);
            return false;
          }
        })
      );
      chunkResults.forEach((r, idx) => {
        if (r.status === "fulfilled" && r.value === true) { created++; }
        else if (r.status === "rejected") {
          console.error(`  ❌ [리뷰 요청-단기] doc ${chunk[idx].id} 처리 실패:`, r.reason);
        }
      });
    }

    // ── 장기 근무자: workEndDate가 윈도우 내인 CONFIRMED/CONTRACT_PENDING 지원서 ──
    // [PERF-2026-07-16] 순차 → chunk-20 병렬 처리 (requestKey 간 독립적)
    for (let ci = 0; ci < longTermSnap.docs.length; ci += CHUNK_RR) {
      const chunk = longTermSnap.docs.slice(ci, ci + CHUNK_RR);
      const chunkResults = await Promise.allSettled(
        chunk.map(async (doc): Promise<boolean> => {
          const data = doc.data();
          const workerId = data.uid as string;
          const businessId = data.businessId as string;
          if (!workerId || !businessId) return false;

          const endDate = (data.workEndDate as Timestamp).toDate();
          const {year: endYear, month: endMonth} = kstWall(endDate);

          const requestKey = `${businessId}_${workerId}_${endYear}_${endMonth}`;
          const requestRef = db.collection("review_requests").doc(requestKey);

          // [SYSTEM-INTEGRATION-R0.2] 단기와 같은 canonical eligibility.
          const endYmKey = `${endYear}-${String(endMonth).padStart(2, "0")}`;
          if (!(await srvHasActualWorkInMonth(businessId, workerId, endYmKey))) {
            return false;
          }

          const deadlineDate = new Date(endDate);
          deadlineDate.setDate(deadlineDate.getDate() + 14);

          const adminAlreadyReviewed = existingReviewSet.has(requestKey);
          const workerName = (data.applicantName as string | undefined)
            || userNameMap.get(workerId)
            || "근무자";

          try {
            // [R7-P4.4E.11C.0C.0a.4.2 §39·§41·§44] 장기 근무 경로도 같은 계약.
            //   barrier read 와 create 가 같은 transaction 안이다.
            const skippedByBarrier = await db.runTransaction(async (tx) => {
              if (await srvDeletionBarrierExistsInTx(tx, workerId)) return true;
              // [R7-RER.2B §4] 단기와 같은 계약 — 자격도 같은 경계 안에서 본다.
              if (!(await srvHasActualWorkInMonthTx(
                tx, businessId, workerId, endYmKey))) {
                return true;
              }
              tx.create(requestRef, {
                requestKey,
                businessId,
                businessName: data.businessName ?? "",
                workerId,
                workerName,
                reviewYear: endYear,
                reviewMonth: endMonth,
                deadline: Timestamp.fromDate(deadlineDate),
                adminStatus: adminAlreadyReviewed ? "submitted" : "pending",
                workerStatus: "pending",
                adminReviewId: adminAlreadyReviewed ? requestKey : null,
                workerReviewId: null,
                isPublished: false,
                publishedAt: null,
                createdAt: Timestamp.now(),
              });
              return false;
            });
            if (skippedByBarrier) return false;
            if (!adminAlreadyReviewed) {
              await _sendReviewRequestNotification(
                businessId, workerName,
                requestKey, endYear, endMonth, "admin", businessId
              );
            }
            await _sendReviewRequestNotification(
              workerId, data.businessName ?? "사업장",
              requestKey, endYear, endMonth, "worker", businessId
            );
            return true;
          } catch (err: any) {
            if (err?.code !== 6) throw err;
            try {
              const existing = await requestRef.get();
              if (existing.exists && !existing.data()?.workerName) {
                await requestRef.update({ workerName });
              }
            } catch (e) { console.warn("[createPendingReviewRequests] 장기 workerName 업데이트 실패 (무시):", e); }
            // [R7-RER.2 §3C] 단기와 같은 복구 — 보류된 기존 요청을 되살린다.
            await srvRestoreReviewEligibilityByMonth(
              requestKey, businessId, workerId, endYmKey);
            return false;
          }
        })
      );
      chunkResults.forEach((r, idx) => {
        if (r.status === "fulfilled" && r.value === true) { created++; }
        else if (r.status === "rejected") {
          console.error(`  ❌ [리뷰 요청-장기] doc ${chunk[idx].id} 처리 실패:`, r.reason);
        }
      });
    }

    console.log(`  ✅ [리뷰 요청] ${created}개 생성 완료`);
  } catch (error) {
    console.error("❌ [리뷰 요청 생성] 실패:", error);
  }
}

// ═══════════════════════════════════════════════════════════
// 🔔 리뷰 작성 완료 트리거 → 양방향 동시 공개
// ═══════════════════════════════════════════════════════════

/**
 * monthly_reviews 문서 생성 시 실행
 * - 트랜잭션으로 review_requests 상태를 원자적으로 업데이트
 * - 양쪽 모두 submitted이면 즉시 동시 공개
 * (기존 코드는 클라이언트가 adminStatus를 업데이트하기 전에 CF가 실행되는
 * 레이스 컨디션이 있었음 → 트랜잭션에서 CF가 직접 상태를 업데이트하도록 수정)
 */
export const onReviewCreated = onDocumentCreated(
  {document: "monthly_reviews/{reviewId}", region: "asia-northeast3"},
  async (event) => {
    const reviewId = event.params.reviewId;
    const data = event.data?.data();
    if (!data) return;

    const requestId = data.requestId as string | undefined;
    const reviewType = data.reviewType as string | undefined;

    // [특이사항] requestId 없는 리뷰는 Firestore 규칙이 근무 이력을 검증하지 못해
    // 가짜 리뷰가 Firestore에 잔류할 수 있음. 공개는 안 되지만 데이터 오염 방지 위해 삭제.
    if (!requestId) {
      try { await event.data?.ref.delete(); } catch (e) {
        console.error(`[가짜 리뷰 차단] requestId 없음 삭제 실패 (reviewId=${reviewId}):`, e);
      }
      console.log(`❌ [가짜 리뷰 차단] requestId 없음 → 삭제: ${reviewId}`);
      return;
    }

    // [특이사항] 타인의 requestId로 리뷰를 주입해 review_request를 오염시키는 공격 차단.
    // USER_TO_BUSINESS: review_requests.workerId == reviewerId 검증 (소유자 확인).
    // ADMIN_TO_USER는 adminUid 필드가 없으므로 Firestore 규칙의 isAdminOf(businessId)에 위임.
    // 검증과 상태 업데이트를 단일 트랜잭션으로 합쳐 review_requests 읽기를 1회로 절약.
    const isAdminReview = reviewType === "ADMIN_TO_USER";
    const statusField = isAdminReview ? "adminStatus" : "workerStatus";
    const reviewIdField = isAdminReview ? "adminReviewId" : "workerReviewId";
    const otherStatusField = isAdminReview ? "workerStatus" : "adminStatus";

    const reqRef = db.collection("review_requests").doc(requestId);
    const now = Timestamp.now();

    let shouldPublish = false;
    let otherReviewId: string | null = null;
    let blocked = false;
    // [PERF-M13] 트랜잭션 내 req 데이터 캡처 → post-tx reqRef.get() 중복 조회 제거
    let capturedReqData: admin.firestore.DocumentData | undefined;

    // 트랜잭션: 가짜 리뷰 차단 검증 + 상태 원자적 업데이트 + 동시 공개 여부 확인
    await db.runTransaction(async (tx) => {
      // [M-3 수정 2026-07-15] retry 시 클로저 변수 초기화 — 1차 시도 이후 isPublished=true로 early return 시
      //   shouldPublish=true 오염 방지 → 이중 batch publish + publishedAt 덮어쓰기 차단
      shouldPublish = false;
      otherReviewId = null;
      blocked = false;
      capturedReqData = undefined;
      const reqSnap = await tx.get(reqRef);
      if (!reqSnap.exists) {
        blocked = true;
        return;
      }

      const req = reqSnap.data()!;

      // [MEDIUM-MR-01] ADMIN_TO_USER: targetUserId/bizId 필드 존재 검증
      // [BUG-FIX] 기존 members 서브컬렉션 체크 제거 — members는 SubAdmin 전용이므로
      //   일반 근무자(단기/장기 알바)는 절대 미존재 → 모든 ADMIN_TO_USER 리뷰가 삭제됨
      //   소속 검증은 line 1433의 targetUserId !== req.workerId 체크로 충분히 보장됨
      if (isAdminReview) {
        const targetUserId = data.targetUserId as string | undefined;
        const bizId = data.businessId as string | undefined;
        if (!targetUserId || !bizId) {
          blocked = true;
          return;
        }
      }

      // 소유자 검증 (트랜잭션 안에서 수행 — 외부 읽기 제거)
      // USER_TO_BUSINESS: 익명 리뷰라 reviewerId 없음 → Firestore rules의 isUser()로 검증
      // ADMIN_TO_USER: 리뷰 대상(targetUserId)이 review_request.workerId와 일치해야 함
      // [38차 감사-MEDIUM-01] 기존 코드는 reviewerId(관리자 UID) ↔ req.workerId(근무자 UID) 비교라
      //   항상 blocked 발생 → 관리자→근무자 리뷰 기능 완전 비활성화 버그. targetUserId로 수정.
      if (isAdminReview && (data.targetUserId as string | undefined) !== req.workerId) {
        blocked = true;
        return;
      }

      // [MEDIUM-4 수정 2026-07-15] 14일 제출 기한 서버 재검증 — 클라이언트 우회(기기 시각 조작) 방어
      const deadline = req.deadline as admin.firestore.Timestamp | undefined;
      if (deadline && admin.firestore.Timestamp.now().toMillis() > deadline.toMillis()) {
        blocked = true;
        return;
      }

      // [R7-RER.2 §4] 자격 보류 — rules 와 **같은 토큰**을 서버에서 한 번 더 본다.
      //
      //   rules 의 get() 은 보류 쓰기와 직렬화된다고 보장되지 않는다. 그래서
      //   토큰이 보류되는 순간에 출발한 제출이 rules 를 통과할 수 있다.
      //   이 읽기는 transaction 안이고 보류 쓰기도 transaction 이므로, 그
      //   경합의 결과는 둘 중 하나로 수렴한다 — 통과했더라도 여기서 걸린다.
      //
      //   blocked 은 생성된 리뷰 문서를 삭제한다. 삭제 대상은 자격 없이
      //   방금 들어온 리뷰뿐이다 — 이 트리거는 create 에만 발화하므로
      //   이전에 제출된 리뷰는 영향을 받지 않는다(§3D).
      if (req.eligibilitySuspendedAt) {
        blocked = true;
        return;
      }

      // [R7-RER.2A §2·§4] 최종 권위는 **보류 쓰기가 도착했는지**에 걸려
      //   있으면 안 된다. 사후 재집계가 실패하면 토큰이 낡은 상태로
      //   남을 수 있고, 그때 이 트리거가 유일한 방어다.
      //
      //   그래서 월 자격을 **이 transaction 안에서** 다시 센다.
      //   `tx.get(query)` 는 일치한 문서들에 읽기 잠금을 걸므로, 마감 취소의
      //   문서별 transaction 과 직렬화된다 — 취소가 먼저면 여기서 보이고,
      //   여기가 먼저면 취소가 기다린다. 어느 쪽이든 판정과 쓰기가 갈라지지
      //   않는다. 연·월은 **요청 문서**의 값을 쓴다(클라이언트 입력 아님).
      const ymKeyForReview =
        `${req.reviewYear}-${String(req.reviewMonth).padStart(2, "0")}`;
      if (!(await srvHasActualWorkInMonthTx(
        tx, req.businessId as string, req.workerId as string,
        ymKeyForReview))) {
        blocked = true;
        return;
      }

      if (req.isPublished) return;

      tx.update(reqRef, {
        [statusField]: "submitted",
        [reviewIdField]: reviewId,
      });

      shouldPublish =
        (req[otherStatusField] as string | undefined) === "submitted";
      otherReviewId = (
        isAdminReview ? req.workerReviewId : req.adminReviewId
      ) as string | null;
      capturedReqData = req;
    });

    if (blocked) {
      try { await event.data?.ref.delete(); } catch (e) {
        console.error(`[가짜 리뷰 차단] workerId 불일치 삭제 실패 (reviewId=${reviewId}):`, e);
      }
      console.log(
        "❌ [가짜 리뷰 차단] review_request 미존재·workerId 불일치·기한 경과·" +
        `자격 보류·월 확정근무 0건 중 하나 → 삭제: ${reviewId}`);
      return;
    }

    if (!shouldPublish) {
      console.log(`📝 [리뷰 생성] ${requestId} - ${statusField} 제출 (상대방 대기 중)`);
      return;
    }

    // 양쪽 모두 제출 → 즉시 동시 공개
    const reviewIds: string[] = [reviewId];
    if (otherReviewId) {
      // [M1-FIX] 클라이언트가 workerReviewId/adminReviewId를 가짜 ID로 덮어쓰면
      // batch.update()가 NOT_FOUND 오류 → 배치 전체 실패 → 상대방 리뷰 영구 미공개.
      // 존재 확인 후 배치에 추가 (미존재 시 skip — 배치 부분 성공 허용)
      const otherSnap = await db.collection("monthly_reviews").doc(otherReviewId).get();
      if (otherSnap.exists) {
        reviewIds.push(otherReviewId);
      } else {
        console.warn(`[리뷰 공개] otherReviewId 문서 미존재 — 상대방 리뷰 공개 스킵: ${otherReviewId}`);
      }
    }

    const batch = db.batch();
    for (const rid of reviewIds) {
      batch.update(db.collection("monthly_reviews").doc(rid), {
        isPublished: true,
        publishedAt: now,
      });
    }
    batch.update(reqRef, {isPublished: true, publishedAt: now});
    await batch.commit();

    // 통계 업데이트 — [PERF-M13] 트랜잭션에서 캡처한 capturedReqData 재사용 (중복 reqRef.get() 제거)
    try {
      await Promise.all([
        capturedReqData?.workerId ? updateUserReviewStats(capturedReqData.workerId as string) : Promise.resolve(),
        capturedReqData?.businessId ? updateBusinessReviewStats(capturedReqData.businessId as string) : Promise.resolve(),
      ]);
    } catch (err) {
      console.error(`[리뷰 통계 업데이트] ${requestId} 실패 — 공개는 완료:`, err);
    }

    console.log(`✅ [리뷰 동시공개] ${requestId} 양방향 즉시 공개 완료`);
  }
);

// ═══════════════════════════════════════════════════════════
// 🔧 리뷰 요청 즉시 생성 (수동 백필용 callable)
// ═══════════════════════════════════════════════════════════

/**
 * 과거 14일 내 CONFIRMED 지원서의 review_requests를 즉시 생성
 * - 자정 스케줄러를 기다리지 않고 앱/콘솔에서 수동 트리거 가능
 * - 이미 작성된 리뷰가 있으면 adminStatus='submitted'로 자동 연동
 */
export const backfillReviewRequests = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    // SUPER_ADMIN만 호출 가능 — 권한 없으면 즉시 차단
    const callerUid = requireAuth(request);
    await requireSuperAdmin(callerUid, "슈퍼관리자 권한이 필요합니다.");
    const now = Timestamp.now();
    await createPendingReviewRequests(now);
    return {success: true};
  }
);

/**
   * 사용자 리뷰 통계 업데이트
   * @param {string} userId - 사용자 UID
   */
async function updateUserReviewStats(userId: string): Promise<void> {
  try {
    // [특이사항] limit(1000): 리뷰가 1000개 초과 시 통계가 부분적으로만 집계됨.
    // 현실적 최대치(앱 규모상 초과 가능성 낮음)이며, 초과 시 서버사이드 aggregation으로 개선 필요
    const snapshot = await db
      .collection("monthly_reviews")
      .where("targetUserId", "==", userId)
      .where("reviewType", "==", "ADMIN_TO_USER")
      .where("isPublished", "==", true)
      .limit(1000)
      .get();

    if (snapshot.empty) return;

    let totalRating = 0;
    let ratedCount = 0;
    let rehireYesCount = 0;
    let rehireRatedCount = 0;

    for (const doc of snapshot.docs) {
      const data = doc.data();
      const r = (data.rating as number) || 0;
      if (r > 0) { totalRating += r; ratedCount++; }
      // wouldRehire가 null/undefined인 리뷰는 분모에서 제외 (미응답으로 취급)
      if (data.wouldRehire != null) {
        rehireRatedCount++;
        if (data.wouldRehire === true) rehireYesCount++;
      }
    }

    const avgRating = ratedCount > 0 ? totalRating / ratedCount : null;
    // [특이사항] 재고용 의사(wouldRehire)를 미입력한 리뷰는 분모에서 제외.
    // snapshot.size(전체 리뷰 수)로 나누면 미응답이 '재고용 거부'로 계산되어 재고용률이 낮게 나옴.
    const rehireRate = rehireRatedCount > 0 ? rehireYesCount / rehireRatedCount : null;

    // [BUG-REV-05 수정] snapshot.size → ratedCount: rating=0 미입력 리뷰를 카운트에서 제외
    await db.collection("users").doc(userId).update({
      averageRating: avgRating,
      reviewCount: ratedCount,
      rehireRate: rehireRate,
    });

    console.log(`    ✓ 사용자 ${userId} 통계 업데이트`);
  } catch (error) {
    console.log(`    ⚠️ 사용자 통계 업데이트 실패 (${userId}):`, error);
  }
}

/**
   * 사업장 리뷰 통계 업데이트
   * @param {string} businessId - 사업장 ID
   */
async function updateBusinessReviewStats(businessId: string): Promise<void> {
  try {
    // [특이사항] limit(1000): 리뷰 1000개 초과 시 통계가 부분적으로만 집계됨 (updateUserReviewStats와 동일 제약)
    const snapshot = await db
      .collection("monthly_reviews")
      .where("businessId", "==", businessId)
      .where("reviewType", "==", "USER_TO_BUSINESS")
      .where("isPublished", "==", true)
      .limit(1000)
      .get();

    if (snapshot.empty) return;

    let totalRating = 0;
    let ratedCount = 0;

    for (const doc of snapshot.docs) {
      const data = doc.data();
      const r = (data.rating as number) || 0;
      if (r > 0) { totalRating += r; ratedCount++; }
    }

    const avgRating = ratedCount > 0 ? totalRating / ratedCount : null;

    await db.collection("businesses").doc(businessId).update({
      rating: avgRating,
      reviewCount: ratedCount, // [CF-BUG-05] snapshot.size 대신 ratedCount — rating=0 미입력 건 제외
    });

    console.log(`    ✓ 사업장 ${businessId} 통계 업데이트`);
  } catch (error) {
    console.log(`    ⚠️ 사업장 통계 업데이트 실패 (${businessId}):`, error);
  }
}

// ─── callableGetWorkerReviewSummary ──────────────────────────────────────────
// canManageTo / canManageWorkers SubAdmin용 리뷰 작성 시 근무일 수 집계 (최소 DTO)
// raw attendance 대신 wageStatus confirmed/transferred 건수만 반환
// GPS, 체크인 시간, 급여 데이터 미포함 — canManageTo 허용 범위 최소화
export const callableGetWorkerReviewSummary = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);

    const {businessId, workerId, yearMonth} = (request.data ?? {}) as {
      businessId?: string;
      workerId?: string;
      yearMonth?: string;
    };

    if (!businessId || typeof businessId !== "string" || businessId.trim().length === 0) {
      throw new HttpsError("invalid-argument", "businessId가 필요합니다.");
    }
    if (!workerId || typeof workerId !== "string" || workerId.trim().length === 0) {
      throw new HttpsError("invalid-argument", "workerId가 필요합니다.");
    }
    // [BUG-03] 패턴과 동일 — yearMonth 형식 + 월 범위 검증
    const isValidYearMonthWRS = (ym: string): boolean => {
      // [J09] 실제 달(01–12)만 — 공용 월 키 파서(같은 형식 · 같은 월 범위).
      return parseKstMonthKey(ym) !== null;
    };
    if (typeof yearMonth !== "string" || !isValidYearMonthWRS(yearMonth)) {
      throw new HttpsError("invalid-argument", "yearMonth는 YYYY-MM 형식이어야 합니다.");
    }

    // 호출자 인가 — [J01] 사업장 관계(소유자·adminIds·슈퍼관리자) 또는 하위 관리자(두 배정 필드 + 현재 멤버 행).
    //   리뷰 업무: canManageTo(공고·지원자 운영 범위) **또는** canManageWorkers 허용 — raw attendance 를 반환하지
    //   않으므로 canManageTo-only caller 에게 안전(기존 OR 보존).
    await authorizeBusiness(callerUid, businessId, {
      anyPerm: ["canManageTo", "canManageWorkers"],
      deniedMessage: "리뷰 근무일 수 조회 권한이 없습니다.",
    });

    // worker-business 관계 검증 (applications canonical relation, status 무관)
    // 타 사업장 workerId 주입 차단 (getUsersBatch P1-UB-01 패턴 동일)
    const appSnap = await db.collection("applications")
      .where("uid", "==", workerId)
      .where("businessId", "==", businessId)
      .limit(1)
      .get();
    if (appSnap.empty) {
      // 해당 사업장과 관계 없는 worker → 0 반환 (permission-denied 대신 empty result)
      return {
        confirmedWorkDayCount: 0,
        summaryVersion: 2,
        actualWorkDayCount: 0,
        onTimeCount: 0,
        lateCount: 0,
      };
    }

    // 집계: wageStatus confirmed/transferred 건수만 반환 (raw data 미포함)
    const attSnap = await db.collection("attendance")
      .where("businessId", "==", businessId)
      .where("userId", "==", workerId)
      .where("yearMonth", "==", yearMonth)
      .get();

    // [REVIEW-WORKER-SUMMARY] 구 앱 호환 — 뜻을 바꾸지 않는다(wageStatus 만 → 노쇼·결근 포함).
    const confirmedWorkDayCount = attSnap.docs.filter((d) => {
      const ws = d.data().wageStatus as string | undefined;
      return ws === "confirmed" || ws === "transferred";
    }).length;

    // [REVIEW-WORKER-SUMMARY] 리뷰 목록·알림과 같은 canonical 실근무 판정
    //   (srvIsActualFinalizedWork). 노쇼·결근은 wageStatus 가 confirmed 여도 근무가 아니다.
    //   정시 = present·early_leave, 지각 = late — 앱 AttendanceModel.reviewAttendanceSummary 와
    //   같은 분류(조퇴를 '정시 출근'으로 볼지는 제품 판단 항목으로 남아 있다).
    //   여전히 건수만 내려준다 — canManageTo-only 호출자에게 raw 근태를 주지 않는다.
    let actualWorkDayCount = 0;
    let onTimeCount = 0;
    let lateCount = 0;
    for (const d of attSnap.docs) {
      const st = d.get("status");
      if (!srvIsActualFinalizedWork(st, d.get("wageStatus"))) continue;
      actualWorkDayCount++;
      if (st === "late") lateCount++;
      else onTimeCount++;
    }

    return {
      confirmedWorkDayCount,
      summaryVersion: 2,
      actualWorkDayCount,
      onTimeCount,
      lateCount,
    };
  }
);

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  createPendingReviewRequests,
  updateUserReviewStats,
  updateBusinessReviewStats,
};
