// notification/scheduler.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {onSchedule} from "firebase-functions/v2/scheduler";
import {Timestamp} from "firebase-admin/firestore";
import * as admin from "firebase-admin";
import {promoteDueUpcoming as lpPromoteDueUpcoming} from "../legal_publication";
import {db} from "../common/firebase";
import {srvLegalTimeMs, kstWall} from "../common/kst";
import {
  processAutoNoShow,
  processExpiredSeatReconciliation,
  processMissedCheckouts,
  sendReconfirmNotifications,
  sendWorkReminders,
} from "./scheduler_attendance";
import {
  processContractRenewalChecks,
  processExitEffectiveTransition,
  processPendingContractInactiveSweep,
} from "./scheduler_contract";
import {
  processCloseSlotCleanupMarkers,
  processExpiredTOInvitations,
  processScheduledPublish,
  processSlotWorkDetailExpiry,
  processTOExpiry,
  processWorkDetailExpiry,
} from "./scheduler_posting";
import {syncGroupMasterStatus} from "../posting/shared";
import {
  createPendingReviewRequests,
  updateBusinessReviewStats,
  updateUserReviewStats,
} from "../stats/reviews";

// ═══════════════════════════════════════════════════════════
// 🔥 통합 마스터 스케줄러 (매 시간 정각 실행)
// ═══════════════════════════════════════════════════════════
// - Cloud Scheduler 1개만 사용 (비용 최적화)
// - 시간대별로 필요한 작업 분기 처리
// ═══════════════════════════════════════════════════════════

export const masterScheduler = onSchedule(
  {
    schedule: "0 * * * *",
    timeZone: "Asia/Seoul",
    region: "asia-northeast3",
    maxInstances: 1,
    timeoutSeconds: 300,
    // [RETRY-OVERLAP 2026-10-27] 제한 재시도 — 비2xx·응답 유실 1회 추가 시도(30초 뒤). 기간 상한 없음(0).
    //   재시도는 내부 분기 실패 복구가 아니다(분기 실패는 2xx). 겹침·재전달 안전성은 각 분기 거래가 맡는다.
    retryCount: 1,
    maxRetrySeconds: 0,
    minBackoffSeconds: 30,
    maxBackoffSeconds: 30,
    maxDoublings: 0,
  },
  async () => {
    const timestamp = Timestamp.now();
    // KST 벽시계 시·분으로 작업 시간대를 고른다(런타임 시간대와 무관).
    const {hour, minute} = kstWall(timestamp);

    console.log(`🚀 [마스터 스케줄러] 시작: ${hour}시 ${minute}분`);

    // ═══════════════════════════════════════════════════════
    // ✅ 매 시간 실행 — 각 함수 독립 try-catch (한 실패가 나머지 차단 방지)
    // ═══════════════════════════════════════════════════════

    // [PERF-2026-07-21] 매 시간 4개 태스크 순차 → Promise.allSettled 병렬 실행
    // 각 태스크는 서로 다른 컬렉션을 대상으로 하며 순서 의존성 없음
    console.log("⏰ [시간 작업] 병렬 실행 시작 (예약공개·WorkDetail마감·슬롯마감·TO마감·초대만료)...");
    const hourlyResults = await Promise.allSettled([
      processScheduledPublish(timestamp),
      processWorkDetailExpiry(timestamp),
      processSlotWorkDetailExpiry(timestamp),
      processTOExpiry(timestamp),
      processExpiredTOInvitations(timestamp),
      processDueLegalRevisions(timestamp),
      // [판정295 F295-CLOSE-01] 날짜 닫기의 남은 대기 정리 재개(진행 표식만)
      processCloseSlotCleanupMarkers(timestamp),
    ]);
    const hourlyNames = ["예약 공개", "WorkDetail 마감", "슬롯 WorkDetail 마감", "TO 마감", "초대 만료", "약관 시행 전환", "닫기 정리 재개"];
    hourlyResults.forEach((r, i) => {
      if (r.status === "rejected") console.error(`❌ [${hourlyNames[i]}] 실패:`, r.reason);
      else console.log(`✅ [${hourlyNames[i]}] 완료`);
    });

    // ═══════════════════════════════════════════════════════
    // ✅ 자정에만 실행 (00:00 ~ 00:09)
    // ═══════════════════════════════════════════════════════
    // [특이사항] Cloud Scheduler 재시도 시 minute < 10 윈도우 내 동일 작업 중복 실행 가능 — 각 작업은 idempotency로 자체 방어
    if (hour === 0 && minute < 10) {
      // [RECOVERY-001 수정] 순차 실행 → Promise.allSettled 병렬 실행
      // 순차 실행 시 앞 함수가 타임아웃을 소모하면 뒤 함수가 minute<10 윈도우를 놓칠 수 있음
      // allSettled: 한 함수 실패가 나머지 실행을 차단하지 않음 (기존 개별 try-catch와 동일 격리 수준)
      // [I-1 수정] processExpiredIdCardAccess 추가 — 만료된 신분증 요청 자동 정리
      // [SCHED-LEGACY-RETIRE 2026-10-27] 레거시 status 'scheduled' 근태 자동 결근(processAutoAbsent)을 뺐다.
      //   지금 어떤 writer 도 'scheduled' 근태를 만들지 않는다(서버 허용 상태 present/late/early_leave/absent ·
      //   클라이언트 create 차단 · 마지막 앱 writer 2026-06-15 제거). 조회 색인도 없어 매 자정 실패만 남겼다.
      //   확정 지원서에 출근 기록이 없는 근무는 06:00 processAutoNoShow 가 맡는다(이 분기와 무관).
      //   기존 absent 근태·0원 확정 데이터는 그대로 둔다.
      console.log("⏰ [자정 작업] 병렬 실행 시작 (미퇴근처리·리뷰요청·리뷰공개·계약연장·신분증만료)...");
      const midnightResults = await Promise.allSettled([
        processMissedCheckouts(timestamp),
        createPendingReviewRequests(timestamp),
        processExpiredReviewRequests(timestamp),
        processContractRenewalChecks(timestamp),
        processExpiredIdCardAccess(timestamp),
        processExitEffectiveTransition(timestamp),
        processExpiredSeatReconciliation(timestamp),
        // [판정296 정책 P7] 연결 지원서가 모두 명확히 비활성인 미서명 계약 무효(APPLICATION_INACTIVE · 날짜 만료 0)
        processPendingContractInactiveSweep(timestamp),
      ]);
      const midnightNames = ["미퇴근 처리", "리뷰 요청", "리뷰 공개", "계약 연장", "신분증 만료", "종료 효력 전환", "좌석 재조정",
        "미서명 계약 정리"];
      midnightResults.forEach((r, i) => {
        if (r.status === "rejected") console.error(`❌ [${midnightNames[i]}] 실패:`, r.reason);
        else console.log(`✅ [${midnightNames[i]}] 완료`);
      });

      // [TODO] idCardAccessExpiringSoon: 신분증 열람 권한 만료 D-1 알림 미구현
      // approvedAccess 중 expiresAt이 내일인 항목 조회 → 근무자에게 알림 발송 필요

      // [DECOMMISSIONED] 장기 TO 게시기간 D-1 알림 제거 — 연장 기능 종료
      // 게시 만료 후에는 processTOExpiry가 toPostingExpired 알림 발송 (다시 모집하기 유도)
    }

    // ═══════════════════════════════════════════════════════
    // ✅ 오전 6시에만 실행 (06:00 ~ 06:09)
    // 야간 근무(최대 ~06:00 종료) 완료 후 미출근 지원서를 NO_SHOW로 자동 처리
    // ═══════════════════════════════════════════════════════
    if (hour === 6 && minute < 10) {
      console.log("⏰ [6시 작업] 자동 노쇼 처리 시작...");
      try {
        await processAutoNoShow(timestamp);
        console.log("✅ [자동 노쇼] 완료");
      } catch (e) {
        console.error("❌ [자동 노쇼] 실패:", e);
      }
    }

    // ═══════════════════════════════════════════════════════
    // ✅ 매 시간 실행 — 리컨펌(재확인) 알림 발송 (단기 확정 근무 전용)
    // H-2: 근로자에게 출근 여부 확인 알림
    // H-1: 미응답자의 사업장 관리자에게 경고 알림
    // ═══════════════════════════════════════════════════════
    try {
      await sendReconfirmNotifications(timestamp);
    } catch (e) { console.error("❌ [리컨펌 알림] 실패:", e); }

    // ═══════════════════════════════════════════════════════
    // ✅ 매 시간 실행 — pending_token_revocations 재처리 (세션 무효화 실패 retry)
    // ═══════════════════════════════════════════════════════
    try {
      const pendingRevocations = await db.collection("pending_token_revocations").limit(50).get();
      if (!pendingRevocations.empty) {
        // [PERF-2026-07-16] 순차 → Promise.allSettled 병렬 처리 (UID 간 독립적)
        let revokeSuccessCount = 0;
        const revokeResults = await Promise.allSettled(
          pendingRevocations.docs.map(async (revDoc): Promise<boolean> => {
            const data = revDoc.data();
            const targetUid = data.uid as string | undefined;
            if (!targetUid) { await revDoc.ref.delete(); return false; }
            await admin.auth().revokeRefreshTokens(targetUid);
            await revDoc.ref.delete();
            return true;
          })
        );
        revokeResults.forEach((r, i) => {
          if (r.status === "fulfilled" && r.value === true) { revokeSuccessCount++; }
          else if (r.status === "rejected") {
            const targetUid = (pendingRevocations.docs[i]?.data()?.uid as string | undefined) ?? "unknown";
            console.warn(`[세션무효화-retry] 재시도 실패 uid=${targetUid}:`, r.reason);
          }
        });
        if (revokeSuccessCount > 0) {
          console.log(`✅ [세션무효화-retry] ${revokeSuccessCount}건 성공`);
        }
      }
    } catch (e) { console.error("❌ [세션무효화-retry] 실패:", e); }

    // ═══════════════════════════════════════════════════════
    // ✅ 저녁 8시에만 실행 (20:00 ~ 20:09)
    // ═══════════════════════════════════════════════════════
    if (hour === 20 && minute < 10) {
      console.log("📢 [리마인더] 내일 근무 알림 시작...");
      try { await sendWorkReminders(timestamp); }
      catch (e) { console.error("❌ [리마인더] 실패:", e); }
    }

    // ═══════════════════════════════════════════════════════
    // ✅ 새벽 3시에만 실행 (03:00 ~ 03:09)
    // ═══════════════════════════════════════════════════════
    if (hour === 3 && minute < 10) {
      console.log("🔍 [정합성 검사] 시작...");
      try { await runIntegrityCheck(timestamp); }
      catch (e) { console.error("❌ [정합성 검사] 실패:", e); }
    }

    console.log("✅ [마스터 스케줄러] 완료!");
  }
);

// ═══════════════════════════════════════════════════════════
  // 📦 리뷰 공개 처리 (매일 자정)
  // ═══════════════════════════════════════════════════════════

// ─── 신분증 열람 만료 자동 정리 ──────────────────────────────
/**
 * [I-1 수정] 자정 실행: idCardAccessRequests 컬렉션에서 status='approved'이고
 * expiresAt이 현재 시각 이전인 문서를 'expired'로 갱신.
 * approved 상태로 영구 잔류하면 만료된 권한이 UI에서 유효하게 보이는 UX 버그 발생.
 */
// [NEW-14] masterScheduler는 00:00~00:09 윈도우에서 재시도 가능 — 멱등성 보장:
// where(status=="approved")로 이미 expired 처리된 건은 재조회 안 됨 (safe idempotent)
async function processExpiredIdCardAccess(now: Timestamp): Promise<void> {
  const snap = await db
    .collection("idCardAccessRequests")
    .where("status", "==", "approved")
    .where("expiresAt", "<=", now)
    .limit(200)
    .get();

  if (snap.empty) return;

  // [IDCARD-GRANT-EXPIRY-RACE] 조회 스냅샷으로 덮지 않는다 — 문서마다 거래 안에서 지금 값을 다시 본다.
  //   철회(revoked)·이미 expired·삭제·기한이 늘어난 요청은 건드리지 않는다(쓰기 0, 중복 실행도 무변경).
  //   한 건이 실패해도 나머지는 처리하고, 실패는 숨기지 않는다 — 끝에 실패 수와 첫 원인으로 throw.
  let expiredCount = 0;
  let skipped = 0;
  const failures: unknown[] = [];
  for (const doc of snap.docs) {
    try {
      const changed = await db.runTransaction(async (tx) => {
        const cur = await tx.get(doc.ref);
        const g = cur.exists ? cur.data() : undefined;
        if (!g || g.status !== "approved" || !g.expiresAt || typeof g.expiresAt.toMillis !== "function" ||
          g.expiresAt.toMillis() > now.toMillis()) return false;
        tx.update(doc.ref, {
          status: "expired",
          expiredAt: now,
        });
        return true;
      });
      if (changed) expiredCount++;
      else skipped++;
    } catch (e) {
      failures.push(e);
    }
  }
  // limit(200)에 도달했으면 미처리 항목이 남아 있을 수 있음 — 다음 실행 시 처리됨 (멱등성 보장)
  if (snap.size >= 200) {
    console.warn(`⚠️ [신분증 만료] limit(200) 도달 — 미처리 항목이 남아 있을 수 있습니다. 다음 실행에서 재처리됩니다.`);
  }
  console.log(`⏰ [신분증 만료] 열람 요청 ${expiredCount}건 expired · 건너뜀 ${skipped} · 실패 ${failures.length} (조회 ${snap.size}건)`);
  if (failures.length > 0) {
    const f0 = failures[0] as {code?: string; message?: string} | undefined;
    throw new Error(`[신분증 만료] ${failures.length}건 실패 — 첫 원인: ${f0?.code ?? ""} ${f0?.message ?? String(f0)}`);
  }
}

// ═══════════════════════════════════════════════════════════
// 📝 기한 만료 리뷰 요청 자동 공개
// ═══════════════════════════════════════════════════════════

/**
 * deadline이 지난 review_requests 처리
 * - submitted 상태인 리뷰만 isPublished=true 로 변경
 * - 통계 업데이트
 * @param {Timestamp} now - 현재 시간
 */
async function processExpiredReviewRequests(now: Timestamp): Promise<void> {
  try {
    const snap = await db
      .collection("review_requests")
      .where("isPublished", "==", false)
      .where("deadline", "<=", now)
      .limit(300)
      .get();

    if (snap.empty) {
      console.log("  ✅ [리뷰 공개] 만료된 요청 없음");
      return;
    }

    if (snap.size >= 300) {
      console.warn("  ⚠️ [리뷰 공개] 300건 limit 도달 — 다음 자정 실행에서 잔여 처리");
    }
    console.log(`  📋 [리뷰 공개] 만료 요청 ${snap.size}개 처리`);

    const userStatsToUpdate = new Set<string>();
    const businessStatsToUpdate = new Set<string>();

    let batch = db.batch();
    let batchCount = 0;

    for (const reqDoc of snap.docs) {
      const req = reqDoc.data();
      const reviewIds: string[] = [];

      // [.64 후보 EXP · SERVER-MERGE-1] 지워진(모더레이션) 리뷰 id 는 건너뛴다 — 없는 문서 update 가 배치 전체를 실패시켰다.
      //   DEV 11-03 .72 배포(masterScheduler 00148 · lib 54c3b1f0)의 변경을 옮겼다.
      for (const rid of [req.adminReviewId, req.workerReviewId] as Array<string | undefined>) {
        if (rid && (await db.collection("monthly_reviews").doc(rid).get()).exists) reviewIds.push(rid);
      }

      // [특이사항] reqDoc 1건당 최대 3연산(리뷰2 + 요청1). 루프 진입 전에 헤드룸 확인하여
      // 500 초과 방지. 기존 코드는 추가 후에 체크해 최대 501까지 도달 가능했음.
      if (batchCount + reviewIds.length + 1 > 499) {
        await batch.commit();
        batch = db.batch();
        batchCount = 0;
      }

      if (reviewIds.length === 0) {
        // 양쪽 다 작성 안 함 → 요청만 만료 처리
        batch.update(reqDoc.ref, {isPublished: true, publishedAt: now});
        batchCount++;
      } else {
        // 작성된 리뷰 공개
        for (const rid of reviewIds) {
          batch.update(db.collection("monthly_reviews").doc(rid), {
            isPublished: true,
            publishedAt: now,
          });
          batchCount++;
        }
        batch.update(reqDoc.ref, {isPublished: true, publishedAt: now});
        batchCount++;
      }

      // 통계 업데이트 대상 수집
      if (req.adminReviewId && req.workerId) {
        userStatsToUpdate.add(req.workerId as string);
      }
      if (req.workerReviewId && req.businessId) {
        businessStatsToUpdate.add(req.businessId as string);
      }

      console.log(`    → ${reqDoc.id} 자동 공개`);
    }

    if (batchCount > 0) await batch.commit();

    // [PERF] 사용자·사업장 통계 갱신 병렬화 (두 세트 독립적)
    await Promise.allSettled([
      ...[...userStatsToUpdate].map((uid) =>
        updateUserReviewStats(uid).catch((e) =>
          console.error(`⚠️ [리뷰 공개] 사용자 통계 업데이트 실패 (${uid}):`, e)
        )
      ),
      ...[...businessStatsToUpdate].map((bid) =>
        updateBusinessReviewStats(bid).catch((e) =>
          console.error(`⚠️ [리뷰 공개] 사업장 통계 업데이트 실패 (${bid}):`, e)
        )
      ),
    ]);

    console.log("  ✅ [리뷰 공개] 만료 처리 완료");
  } catch (error) {
    console.error("❌ [리뷰 공개] 실패:", error);
  }
}

// ═══════════════════════════════════════════════════════════
// 📦 정합성 검사
// ═══════════════════════════════════════════════════════════

/**
 * 일일 정합성 검사 (새벽 3시 실행)
 * @param {Timestamp} now - 현재 시간
 */
async function runIntegrityCheck(now: Timestamp): Promise<void> {
  try {
    let fixedCount = 0;

    // 1. 마감되어야 하는데 ACTIVE인 TO 수정
    // applicationDeadline <= now 조건으로 범위를 좁혀 전수 조회 방지
    // (applicationDeadline이 없는 무기한 TO는 정합성 검사 대상 아님 → 필터 안전)
    const activeTOs = await db
      .collection("tos")
      .where("status", "==", "ACTIVE")
      .where("applicationDeadline", "<=", now)
      .limit(500)
      .get();
    if (activeTOs.size >= 500) {
      console.warn("  ⚠️ [정합성 검사] ACTIVE→CLOSED 대상 500건 limit 도달 — 다음 실행에서 나머지 처리");
    }

    let integrityBatch = db.batch();
    let integrityBatchCount = 0;

    for (const toDoc of activeTOs.docs) {
      const toData = toDoc.data();

      // closedBy 있음 = 관리자 직접마감 → 정합성 검사 대상 아님
      if (toData.closedBy != null) continue;

      integrityBatch.update(toDoc.ref, {
        status: "CLOSED",
        closedAt: now,
        closedReason: "INTEGRITY_CHECK",
        statusUpdatedAt: now,
      });
      integrityBatchCount++;
      if (integrityBatchCount >= 499) {
        await integrityBatch.commit();
        integrityBatch = db.batch();
        integrityBatchCount = 0;
      }
      fixedCount++;
      console.log(`    → TO ${toDoc.id} 상태 수정`);
    }

    if (integrityBatchCount > 0) await integrityBatch.commit();

    // 2. 슬롯 workDetail 만료 정합성 제거 — masterScheduler가 매 시간 processSlotWorkDetailExpiry를
    // 이미 실행하므로 새벽 3시 정합성 검사에서 재호출하면 이중 실행이 됨

    // 3. 모든 그룹 마스터 상태 재동기화
    const masterTOs = await db
      .collection("tos")
      .where("isGroupMaster", "==", true)
      .limit(500)
      .get();
    if (masterTOs.size >= 500) {
      console.warn("  ⚠️ [정합성 검사] 마스터 TO 500건 limit 도달 — 일부 누락 가능");
    }

    const processedGroupIds = new Set<string>();

    for (const masterDoc of masterTOs.docs) {
      const groupId = masterDoc.data().groupId as string | undefined;
      if (groupId) processedGroupIds.add(groupId);
    }
    // 병렬 동기화 — 중복 groupId는 Set이 제거
    await Promise.all([...processedGroupIds].map((gid) => syncGroupMasterStatus(db, gid)));

    // [IC-01 수정] _processedWageEvents 오래된 레코드 정리 (TTL 대용)
    // Firestore Native TTL은 콘솔 설정 필요 — 그 전까지 자정 작업에서 7일 이상 된 레코드를 삭제.
    // onAttendanceWageChanged 멱등성 보장용 컬렉션이므로 7일이면 재시도 윈도우를 충분히 커버.
    // [L-03 특이사항 2026-07-14] runIntegrityCheck(자정)가 실패하거나 하루 500건 초과 이벤트 시
    //   컬렉션 지속 누적. 근본 해결: Firebase 콘솔 → Firestore → 데이터 → TTL 정책 설정 필요
    //   (_processedWageEvents 컬렉션, processedAt 필드, 30일 TTL)
    try {
      const sevenDaysAgo = Timestamp.fromMillis(now.toMillis() - 7 * 24 * 60 * 60 * 1000);
      const oldEvents = await db
        .collection("_processedWageEvents")
        .where("processedAt", "<=", sevenDaysAgo)
        .limit(500)
        .get();
      if (!oldEvents.empty) {
        const cleanBatch = db.batch();
        oldEvents.docs.forEach((doc) => cleanBatch.delete(doc.ref));
        await cleanBatch.commit();
        console.log(`  🧹 [정합성 검사] _processedWageEvents ${oldEvents.size}건 정리`);
      }
    } catch (cleanErr) {
      // 정리 실패는 비치명적 — 다음 자정 작업에서 재시도
      console.warn("  ⚠️ [정합성 검사] _processedWageEvents 정리 실패:", cleanErr);
    }

    // [F-2 보완] CONTRACT_PENDING limbo 탐지 — 배치 커밋 실패+롤백 실패 시 영구 limbo 가능성
    // 24시간 이상 CONTRACT_PENDING 상태인 지원서를 탐지해 콘솔 경고 출력 (자동 롤백은 위험 — 정상 처리 가능성)
    // 수동 수정 대상 목록을 로그로 남겨 슈퍼어드민이 확인하도록 함
    try {
      const oneDayAgo = Timestamp.fromMillis(now.toMillis() - 24 * 60 * 60 * 1000);
      const limboApps = await db
        .collection("applications")
        .where("status", "==", "CONTRACT_PENDING")
        .where("confirmedAt", "<=", oneDayAgo)
        .limit(50)
        .get();
      if (!limboApps.empty) {
        console.warn(`  ⚠️ [정합성 검사] CONTRACT_PENDING 24h+ limbo 의심 ${limboApps.size}건 — 수동 확인 필요:`);
        limboApps.docs.forEach((d) => {
          const data = d.data();
          console.warn(`    applicationId=${d.id} businessId=${data.businessId} uid=${data.uid} confirmedAt=${data.confirmedAt?.toDate().toISOString()}`);
        });
      }
    } catch (limboErr) {
      console.warn("  ⚠️ [정합성 검사] CONTRACT_PENDING limbo 탐지 실패:", limboErr);
    }

    console.log(
      `  ✅ [정합성 검사] 완료: ${fixedCount}개 수정, ` +
        `${processedGroupIds.size}개 그룹 동기화`
    );
  } catch (error) {
    console.error("❌ [정합성 검사] 실패:", error);
  }
}

// ── processDueLegalRevisions ────────────────────────────────────────────────
//
// [R7-PAYROLL-POLICY.5A] 시행 시각이 지난 예정 약관을 **시행 중**으로 올린다.
//
//   이것은 policy engine 이 아니다. 시행 여부를 판정하는 곳은 읽는 쪽이고
//   (`srvResolveLegalProjection`), 이 작업은 그 판정 결과를 저장 상태에
//   반영하는 reconciliation 일 뿐이다.
//
//   왜 필요한가: 로그인하지 않은 가입 화면과 공개 웹 페이지는 서버 시각을
//   알 수 없어 base 를 그대로 읽는다. base 가 낡아 있으면 그 둘만 옛 판을
//   보여 주고, 그 판으로 동의를 보내면 서버가 거절한다(가입이 막힌다).
//   그래서 base 가 늘 시행 중인 판이게 유지한다.
//
//   `effectiveAt` 을 KST 자정으로 고정했고 이 스케줄러는 매시 정시에 도니,
//   실제 지연은 00:00 KST 직후 한 번의 실행 간격 안이다.
//
//   멱등하다 — 올릴 것이 없으면 아무것도 쓰지 않는다.
/**
 * 시행 시각이 지난 예정 약관을 base 로 승격한다.
 *
 * @param {admin.firestore.Timestamp} now 스케줄러 기준 시각
 * @return {Promise<void>} 완료
 */
async function processDueLegalRevisions(
  now: admin.firestore.Timestamp,
): Promise<void> {
  const termsRef = db.collection("app_settings").doc("legal_terms");
  const nowMs = now.toMillis();
  const promotedIds: string[] = [];

  await db.runTransaction(async (tx) => {
    const snap = await tx.get(termsRef);
    const rawItems = snap.data()?.items;
    if (!Array.isArray(rawItems)) return;

    let changed = false;
    const items = rawItems.map((x) => {
      if (!x || typeof x !== "object") return x;
      const raw = {...(x as Record<string, unknown>)};
      const upRaw = raw["upcoming"];
      const up = upRaw != null && typeof upRaw === "object" &&
        !Array.isArray(upRaw) ? upRaw as Record<string, unknown> : null;
      const res = lpPromoteDueUpcoming({
        raw,
        upcomingEffectiveAtMs: up ? srvLegalTimeMs(up.effectiveAt) : null,
        nowMs,
      });
      if (res.promoted) {
        changed = true;
        promotedIds.push(String(raw["id"] ?? ""));
      }
      return res.raw;
    });

    if (!changed) return;
    tx.set(termsRef, {
      items,
      updatedAt: admin.firestore.FieldValue.serverTimestamp(),
      updatedBy: "system:legal-effective",
    }, {merge: true});
  });

  if (promotedIds.length > 0) {
    console.log(`📜 [약관 시행 전환] ${promotedIds.join(", ")}`);
  }
}
