// wage/interim_settlement.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {HttpsError} from "firebase-functions/v2/https";
import * as admin from "firebase-admin";
import {getSubAdminsWithPermission, authorizeBusiness, requireAuth} from "../common/guard";
import {onCall} from "../common/callable";
import {serializeFirestoreData, srvNormalizeIdList} from "../common/errors";
import {db} from "../common/firebase";
import {NOTIF_JOB_COL, srvNotificationJobDoc} from "../common/notify";
import {srvIsNonPayableZero} from "../common/payroll";
import {srvWageAccountBlockReason, srvWageSnapshotStaleReason} from "./shared";
import {kstWall} from "../common/kst";

/** [12-06 감사2] 알림 기간 글자 — KST 달력일(서버 시간대 UTC 로 그리면 KST 자정 근무일이 하루 앞당겨진다). */
function srvKstMd(t: admin.firestore.Timestamp | Date): string {
  const w = kstWall(t instanceof Date ? t.getTime() : t.toMillis());
  return `${w.month}/${w.day}`;
}

/**
 * [판정296 §2-4 M2/A1] 중간정산·직접정산 합산용 근태 금액 — finalWage(없으면 0) · wageDetail.netWage(없으면 finalWage).
 *   값이 있는데 0 이상 정수가 아니면(옛 문자열 "50000" · NaN · 소수 · 음수) 조용히 0/이어붙임으로 넘기지 않고 거절한다
 *   (failed-precondition {code: WAGE_VALUE_INVALID, attendanceId, field}) — 급여 정정으로 고친 뒤 다시 처리한다.
 */
function srvAttendanceMoneyOf(ad: FirebaseFirestore.DocumentData, attendanceId: string): {gross: number; net: number} {
  const ok = (v: unknown) => typeof v === "number" && Number.isSafeInteger(v) && v >= 0;
  const bad = (field: string) => new HttpsError("failed-precondition",
    `급여 금액 형식이 올바르지 않은 근무가 있습니다: ${attendanceId}. 급여 정정 뒤 다시 시도해 주세요.`,
    {code: "WAGE_VALUE_INVALID", attendanceId, field});
  const fw = ad.finalWage;
  if (fw !== undefined && fw !== null && !ok(fw)) throw bad("finalWage");
  const gross = (fw as number | undefined | null) ?? 0;
  const wd = ad.wageDetail;
  const nw = wd && typeof wd === "object" ? (wd as Record<string, unknown>).netWage : undefined;
  if (nw !== undefined && nw !== null && !ok(nw)) throw bad("wageDetail.netWage");
  return {gross, net: (nw as number | undefined | null) ?? gross};
}

/**
 * [판정293] 이미 저장된 중간정산 요청의 attendanceIds — 승인·이체 처리 전 방어.
 *   예전 요청 writer 는 중복을 걸러내지 않아 같은 근태가 두 번 든 요청(금액 2배)이 남아 있을 수 있다.
 *   중복·형식 오류가 있으면 **처리 거절**(failed-precondition · 사유 코드) — 금액 자동 재계산·덮어쓰기 0.
 *   정상 요청은 결과가 같다(같은 배열 그대로 반환).
 */
function srvInterimStoredIdsOrThrow(raw: unknown): string[] {
  const arr = Array.isArray(raw) ? (raw as unknown[]) : [];
  for (const id of arr) {
    if (typeof id !== "string" || id.length === 0 || id.includes("/")) {
      throw new HttpsError("failed-precondition",
        "중간정산 요청의 출근기록 목록이 올바르지 않습니다. 요청을 취소하고 다시 요청해 주세요.",
        {code: "INTERIM_INVALID_ATTENDANCE"});
    }
  }
  const uniq = Array.from(new Set(arr as string[]));
  if (uniq.length !== arr.length) {
    throw new HttpsError("failed-precondition",
      "같은 출근기록이 두 번 들어 있는 중간정산 요청입니다. 요청을 취소하고 다시 요청해 주세요.",
      {code: "INTERIM_DUPLICATE_ATTENDANCE", stored: arr.length, unique: uniq.length});
  }
  return uniq;
}

// ─── callableGetInterimSettlements ───────────────────────────────────────────
// 중도정산 요청 목록 조회 (PENDING + APPROVED 병렬 쿼리) — Admin SDK 권한 검증
// [RULE-FIX-CF 2026-07-13] interim_settlement_requests admin list 규칙 근본 해결
// Input : businessId (필수), limit? (각 상태당 기본 500, 최대 1000)
// Output: { items: [{id: string, ...fields}] } — createdAt desc 정렬
export const callableGetInterimSettlements = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {businessId, limit: rawLimit} =
      (request.data ?? {}) as {businessId?: string; limit?: number};

    if (!businessId || typeof businessId !== "string" || businessId.trim().length === 0) {
      throw new HttpsError("invalid-argument", "businessId가 필요합니다.");
    }

    // 중간정산 목록(요청 금액·실지급액·근로자)은 급여 정보다 — 하위 관리자는 canManageWage 가 있어야 본다.
    await authorizeBusiness(callerUid, businessId, {perm: "canManageWage"});

    const cap = Math.min(
      typeof rawLimit === "number" && rawLimit > 0 ? rawLimit : 500,
      1000
    );

    const baseQuery = db
      .collection("interim_settlement_requests")
      .where("businessId", "==", businessId);

    const [pendingSnap, approvedSnap] = await Promise.all([
      baseQuery.where("status", "==", "PENDING").orderBy("createdAt", "desc").limit(cap).get(),
      baseQuery.where("status", "==", "APPROVED").orderBy("createdAt", "desc").limit(cap).get(),
    ]);

    const allDocs = [
      ...pendingSnap.docs.map(d => ({id: d.id, ...serializeFirestoreData(d.data())})),
      ...approvedSnap.docs.map(d => ({id: d.id, ...serializeFirestoreData(d.data())})),
    ];

    // createdAt desc 정렬 — _seconds 필드 기준
    allDocs.sort((a, b) => {
      const aTs = ((a as Record<string, unknown>).createdAt as {_seconds?: number} | null)?._seconds ?? 0;
      const bTs = ((b as Record<string, unknown>).createdAt as {_seconds?: number} | null)?._seconds ?? 0;
      return bTs - aTs;
    });

    return {items: allDocs};
  }
);

// ══════════════════════════════════════════════════════════════════════════════
// callableRequestInterimSettlement
// 근로자가 중간정산을 요청한다.
// 서버 검증: 고용 관계 확인 + attendanceIds 소유권·wageStatus + 중복 PENDING 방지
// 성공 시: interim_settlement_requests 문서 생성 + 관리자(들)에게 FCM
// ══════════════════════════════════════════════════════════════════════════════
export const callableRequestInterimSettlement = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);

    const d = request.data as {
      businessId: string;
      applicationId: string;
      businessName: string;
      workerName: string;
      periodStart: string;
      periodEnd: string;
      attendanceIds: string[];
      requestedAmount: number;
      netAmount: number;
      requestReason?: string;
    };

    if (!d.businessId || !d.applicationId)
      throw new HttpsError("invalid-argument", "businessId, applicationId 필수");
    if (!Array.isArray(d.attendanceIds) || d.attendanceIds.length === 0)
      throw new HttpsError("invalid-argument", "attendanceIds 1건 이상 필수");
    if (d.attendanceIds.length > 100)
      throw new HttpsError("invalid-argument", "attendanceIds 최대 100건");
    // [판정293] 같은 근태를 여러 번 넣어 요청 금액을 부풀리지 못하게 — 금액·저장 목록·알림 건수 모두 고유 id 기준.
    const reqIds = srvNormalizeIdList(d.attendanceIds as unknown[], "attendanceIds");
    // [PAY-CF01] 0원 요청 허용 시 중복 PENDING으로 정상 요청이 차단되는 버그 방지
    if ((d.requestedAmount ?? 0) <= 0 || (d.netAmount ?? 0) <= 0)
      throw new HttpsError("invalid-argument", "금액은 1 이상이어야 합니다.");

    // 1. 고용 관계 검증 (applications 컬렉션)
    const appSnap = await db.collection("applications").doc(d.applicationId).get();
    if (!appSnap.exists)
      throw new HttpsError("not-found", "지원 정보를 찾을 수 없습니다.");
    const appData = appSnap.data()!;
    if (appData.uid !== callerUid)
      throw new HttpsError("permission-denied", "본인의 지원 정보만 요청 가능합니다.");
    if (appData.businessId !== d.businessId)
      throw new HttpsError("permission-denied", "지원과 사업장이 일치하지 않습니다.");

    // 2. attendanceIds 소유권 + wageStatus 검증
    const attSnaps = await Promise.all(
      reqIds.map((id) => db.collection("attendance").doc(id).get())
    );
    // [BUG-01] 클라이언트 제공 requestedAmount/netAmount 무시 — 서버 측에서 finalWage/netWage 합산
    const invalidIds: string[] = [];
    const lockedIds: string[] = [];
    let wdMin: admin.firestore.Timestamp | null = null;
    let wdMax: admin.firestore.Timestamp | null = null;
    let serverRequestedAmount = 0;
    let serverNetAmount = 0;
    for (const snap of attSnaps) {
      if (!snap.exists) { invalidIds.push(snap.id); continue; }
      const ad = snap.data()!;
      if (ad.userId !== callerUid || ad.businessId !== d.businessId || ad.wageStatus !== "confirmed") {
        invalidIds.push(snap.id);
      } else if (ad.activeInterimSettlementId) {
        // [12-06 감사2] 이미 승인된 다른 중간정산이 잡고 있는 근무일 — 요청 단계에서 거절(예전: 요청은 받고 승인에서야 막힘).
        lockedIds.push(snap.id);
      } else {
        const wd = ad.workDate as admin.firestore.Timestamp | undefined;
        if (wd && typeof wd.toMillis === "function") {
          if (!wdMin || wd.toMillis() < wdMin.toMillis()) wdMin = wd;
          if (!wdMax || wd.toMillis() > wdMax.toMillis()) wdMax = wd;
        }
        // netWage는 wageDetail 하위 필드 — 최상위 ad.netWage는 항상 undefined이므로
        // wageDetail.netWage를 참조해야 실수령액(세후)이 정확히 집계된다.
        // [판정296 §2-4 M2/A1] 저장값이 숫자가 아니면(옛 문자열 등) 이어 붙이지도 0 으로 삼키지도 않고 명시 거절한다.
        const mv = srvAttendanceMoneyOf(ad, snap.id);
        serverRequestedAmount += mv.gross;
        serverNetAmount += mv.net;
      }
    }
    if (invalidIds.length > 0)
      throw new HttpsError("invalid-argument", `유효하지 않은 출근기록: ${invalidIds.join(", ")}`);
    if (lockedIds.length > 0)
      throw new HttpsError("failed-precondition", "이미 중간정산이 진행 중인 근무일이 있어요. 목록을 새로고침해 주세요.",
        {code: "INTERIM_ALREADY_LOCKED", attendanceIds: lockedIds});
    if (serverRequestedAmount <= 0)
      throw new HttpsError("failed-precondition", "확정된 임금이 없어 중간정산 요청이 불가합니다.");

    // 3+4. [PAY-DUP01] TOCTOU 방지 — 중복 체크와 문서 생성을 트랜잭션으로 원자화
    const now = admin.firestore.Timestamp.now();
    const docRef = db.collection("interim_settlement_requests").doc();
    // [L56 r4] 알림 수신자는 예전(커밋 뒤)과 같은 규칙으로 **거래 전에** 정한다 — 요청 생성과 같은 거래에서 작업을 접수하려면
    //   쓰기 전에 알아야 한다. 부관리자 조회 실패는 예전처럼 무시(관리자·소유자에게는 간다).
    // [C292-01 같은 꼴 · 판정292] 사업장 문서 읽기 실패도 알림만 빠지고 정산 요청은 처리한다(부관리자 조회와 같은 의미).
    const bizSnap = await db.collection("businesses").doc(d.businessId).get().catch((e) => {
      console.error("[callableRequestInterimSettlement] 사업장 조회 실패 (관리자 알림 생략 · 요청은 계속):", e);
      return null;
    });
    const bizData = bizSnap?.data();
    const adminIdSet = new Set<string>([
      ...(Array.isArray(bizData?.adminIds) ? (bizData!.adminIds as string[]) : []),
      ...(bizData?.ownerId ? [bizData!.ownerId as string] : []),
    ]);
    adminIdSet.delete(callerUid);
    try {
      const subAdmins = await getSubAdminsWithPermission(d.businessId, "canManageWage");
      subAdmins.forEach((id) => { if (!adminIdSet.has(id)) adminIdSet.add(id); });
    } catch (e) {
      console.warn("[callableRequestInterimSettlement] 서브어드민 조회 실패 (무시):", e);
    }
    // [12-06 감사2] 기간 = 서버가 검증한 근태의 근무일 최소~최대(근무일 없으면 클라이언트 값) · 이름 = 서버 문서에서.
    const clientStart = new Date(d.periodStart);
    const clientEnd   = new Date(d.periodEnd);
    const pStartTs = wdMin ?? (isNaN(clientStart.getTime()) ? now : admin.firestore.Timestamp.fromDate(clientStart));
    const pEndTs   = wdMax ?? (isNaN(clientEnd.getTime()) ? pStartTs : admin.firestore.Timestamp.fromDate(clientEnd));
    const periodText = `${srvKstMd(pStartTs)}~${srvKstMd(pEndTs)}`;
    let workerName = typeof appData.applicantName === "string" ? appData.applicantName.trim() : "";
    if (!workerName) {
      const uSnap = await db.collection("users").doc(callerUid).get().catch(() => null);
      const un = uSnap?.data()?.name;
      workerName = typeof un === "string" && un.trim() ? un.trim() : "근무자";
    }
    const bn = bizData?.name ?? appData.businessName;
    const businessName = typeof bn === "string" ? bn : "";
    await db.runTransaction(async (tx) => {
      const dupQuery = db.collection("interim_settlement_requests")
        .where("workerId", "==", callerUid)
        .where("businessId", "==", d.businessId)
        .where("status", "==", "PENDING")
        .limit(1);
      const dupSnap = await tx.get(dupQuery);
      if (!dupSnap.empty)
        throw new HttpsError("already-exists", "이미 처리 대기 중인 중간정산 요청이 있습니다.");
      tx.set(docRef, {
        applicationId: d.applicationId,
        businessId: d.businessId,
        businessName,
        workerId: callerUid,
        workerName,
        periodStart: pStartTs,
        periodEnd: pEndTs,
        attendanceIds: reqIds,
        requestedAmount: Math.round(serverRequestedAmount),
        netAmount: Math.round(serverNetAmount),
        ...(d.requestReason ? {requestReason: d.requestReason} : {}),
        status: "PENDING",
        createdAt: now,
        updatedAt: now,
      });
      // [L56 r4] 관리자별 알림 작업 — 요청 생성과 같은 거래(예전: 커밋 뒤 allSettled 로 실패 삼킴).
      for (const adminUid of adminIdSet) {
        tx.create(db.collection(NOTIF_JOB_COL).doc(), srvNotificationJobDoc("direct", {
          sourceKind: "interimSettlementRequested",
          sourceId: docRef.id,
          recipientUid: adminUid,
          notificationId: `interimSettlementRequested_${docRef.id}_${adminUid}`,
          payload: {
            userId: adminUid,
            type: "interimSettlementRequested",
            title: "중간정산 요청",
            body: `[${businessName}] ${workerName} 님이 ${periodText} ${reqIds.length}건 중간정산을 요청했습니다.`,
            data: {
              businessId: d.businessId,
              settlementRequestId: docRef.id,
              screen: "interimSettlementAdmin",
            },
            isRead: false,
            createdAt: now,
          },
        }));
      }
    });

    // 5. 관리자(들)에게 FCM (onNotificationCreated 트리거가 푸시 발송)
    // [L56 r4] 관리자 알림은 위 거래의 작업이 만든다 — 커밋 뒤 알림 쓰기 0.

    return {success: true, settlementRequestId: docRef.id};
  }
);

// ══════════════════════════════════════════════════════════════════════════════
// callableApproveInterimSettlement
// 관리자가 중간정산을 승인하고 이체예정일을 지정한다.
// PENDING → APPROVED + 금액 재계산 + attendance 개별 lock (activeInterimSettlementId)
// [PAY-08] attendance fresh read + 금액 서버 재고정 + lock atomic set
// ══════════════════════════════════════════════════════════════════════════════
export const callableApproveInterimSettlement = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);

    const d = request.data as {
      settlementRequestId: string;
      businessId: string;
      scheduledTransferDate: string; // ISO 8601 (YYYY-MM-DD)
      transferNote?: string;
    };

    if (!d.settlementRequestId) throw new HttpsError("invalid-argument", "settlementRequestId 필수");
    if (!d.businessId) throw new HttpsError("invalid-argument", "businessId 필수");
    if (!d.scheduledTransferDate) throw new HttpsError("invalid-argument", "scheduledTransferDate 필수");

    // [BUG-02] "YYYY-MM-DD" → new Date() 파싱이 환경에 따라 로컬/UTC가 달라질 수 있음
    // → T00:00:00Z 명시로 항상 UTC 자정 파싱 보장 (FCM 날짜 표시 일치)
    const transferDate = new Date(d.scheduledTransferDate + "T00:00:00Z");
    if (isNaN(transferDate.getTime()))
      throw new HttpsError("invalid-argument", "scheduledTransferDate 형식 오류 (YYYY-MM-DD)");

    // [ISR-APPROVE-PERM] 서브어드민 canManageWage 세부 권한 검증
    await authorizeBusiness(callerUid, d.businessId, {perm: "canManageWage"});

    const reqRef = db.collection("interim_settlement_requests").doc(d.settlementRequestId);
    let workerId = "";
    let savedReqData: FirebaseFirestore.DocumentData | null = null;

    await db.runTransaction(async (tx) => {
      // [PAY-08] TX 내 fresh read: request + 모든 attendance
      const reqSnap = await tx.get(reqRef);
      if (!reqSnap.exists) throw new HttpsError("not-found", "중간정산 요청을 찾을 수 없습니다.");

      const rd = reqSnap.data()!;
      if (rd.businessId !== d.businessId)
        throw new HttpsError("permission-denied", "사업장 불일치");
      if (rd.status !== "PENDING")
        throw new HttpsError("failed-precondition", "PENDING 상태인 요청만 승인 가능합니다.");

      workerId = rd.workerId as string;
      savedReqData = rd;

      // [판정293] 저장 목록에 같은 근태가 두 번이면(예전 요청 writer) 금액이 2배로 잡힌다 — 처리 거절(재계산·덮어쓰기 0).
      const attendanceIds = srvInterimStoredIdsOrThrow(rd.attendanceIds);
      if (attendanceIds.length === 0) throw new HttpsError("failed-precondition", "정산 대상 출근기록이 없습니다.");

      // [PAY-08] TX 내 attendance fresh read (최대 100건, 202 ops < 500 한도)
      const attRefs = attendanceIds.map((id) => db.collection("attendance").doc(id));
      const attSnaps = await Promise.all(attRefs.map((ref) => tx.get(ref)));

      // [PAY-08] PRECONDITION: 전건 validated
      let freshGross = 0;
      let freshNet   = 0;
      for (const snap of attSnaps) {
        if (!snap.exists) throw new HttpsError("failed-precondition", `출근기록 없음: ${snap.id}`);
        const ad = snap.data()!;
        if (ad.userId !== workerId || ad.businessId !== d.businessId)
          throw new HttpsError("failed-precondition", `소속 불일치: ${snap.id}`);
        if (ad.wageStatus !== "confirmed")
          throw new HttpsError("failed-precondition", `확정(confirmed) 상태가 아닙니다: ${snap.id} (현재: ${ad.wageStatus})`);
        // [PAY-08] 다른 ISR이 이미 lock을 보유 중이면 승인 차단
        const lockedBy = ad.activeInterimSettlementId as string | undefined;
        if (lockedBy && lockedBy !== d.settlementRequestId)
          throw new HttpsError("failed-precondition", `다른 중간정산(${lockedBy})이 이미 해당 출근기록을 보유하고 있습니다: ${snap.id}`);
        // 금액 재계산 (callableRequestInterimSettlement와 동일 formula) · [판정296 M2/A1] 숫자 아님 = 명시 거절
        const mvA = srvAttendanceMoneyOf(ad, snap.id);
        freshGross += mvA.gross;
        freshNet += mvA.net;
      }

      freshGross = Math.round(freshGross);
      freshNet   = Math.round(freshNet);

      // [PAY-08] ATOMIC WRITE: request 승인 + 금액 재고정 + attendance lock
      tx.update(reqRef, {
        status: "APPROVED",
        approvedBy: callerUid,
        approvedAt: admin.firestore.FieldValue.serverTimestamp(),
        scheduledTransferDate: admin.firestore.Timestamp.fromDate(transferDate),
        requestedAmount: freshGross,
        netAmount: freshNet,
        amountRefreshedAt: admin.firestore.FieldValue.serverTimestamp(),
        ...(d.transferNote ? {transferNote: d.transferNote} : {}),
        updatedAt: admin.firestore.FieldValue.serverTimestamp(),
      });
      for (const snap of attSnaps) {
        tx.update(snap.ref, {
          activeInterimSettlementId: d.settlementRequestId,
          updatedAt: admin.firestore.FieldValue.serverTimestamp(),
        });
      }
      // [L56 · C08 INT-SETTLEMENT-NOTIFY] 근로자 알림을 승인과 **같은 거래**의 작업으로 접수한다.
      //   예전: 커밋 뒤 알림 쓰기를 catch 없이 await — 알림 실패가 이미 커밋된 승인을 '실패'로 응답했다.
      //   이제 승인 성공 = 승인 + 알림 작업 커밋. 알림 문서는 작업 worker 가 결정적 id 로 1개 만든다.
      //   금액은 이 거래가 확정한 값(freshNet)이다 — 예전 알림은 승인 전 요청 금액(rd.netAmount)을 실었다.
      if (workerId) {
        const periodText =
          `${srvKstMd(rd.periodStart as admin.firestore.Timestamp)}~${srvKstMd(rd.periodEnd as admin.firestore.Timestamp)}`;
        const transferText =
          `${transferDate.getMonth() + 1}/${transferDate.getDate()}`;
        const approveJobRef = db.collection(NOTIF_JOB_COL).doc();
        tx.create(approveJobRef, srvNotificationJobDoc("direct", {
          sourceKind: "interimSettlementApproved",
          sourceId: d.settlementRequestId,
          recipientUid: workerId,
          notificationId: `interimSettlementApproved_${d.settlementRequestId}_${approveJobRef.id}`,
          payload: {
            userId: workerId,
            type: "interimSettlementApproved",
            title: "중간정산 승인됨",
            body: `[${rd.businessName as string}] ${periodText} 중간정산이 승인되었습니다. ${transferText}에 이체될 예정입니다.`,
            data: {
              businessId: d.businessId,
              settlementRequestId: d.settlementRequestId,
              scheduledTransferDate: transferDate.toISOString(),
              netAmount: String(freshNet),
              screen: "interimSettlement",
            },
            isRead: false,
            createdAt: admin.firestore.Timestamp.now(),
          },
        }));
      }
    });

    // [L56 · C08] 알림은 위 거래의 작업이 만든다 — 커밋 뒤 알림 쓰기 0.
    void savedReqData;


    return {success: true};
  }
);

// ══════════════════════════════════════════════════════════════════════════════
// callableProcessInterimSettlement
// 관리자가 APPROVED 상태의 중간정산을 실제 이체 처리한다.
// 단일 트랜잭션: attendance wageStatus → transferred + status → PROCESSED (ATOMICITY-1 해결)
// 완료 후 근로자에게 중간정산 완료 FCM
// ══════════════════════════════════════════════════════════════════════════════
export const callableProcessInterimSettlement = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);

    const d = request.data as {
      settlementRequestId: string;
      businessId: string;
      transferNote?: string;
    };

    if (!d.settlementRequestId) throw new HttpsError("invalid-argument", "settlementRequestId 필수");
    if (!d.businessId) throw new HttpsError("invalid-argument", "businessId 필수");

    // [ISR-APPROVE-PERM] 서브어드민 canManageWage 세부 권한 검증
    await authorizeBusiness(callerUid, d.businessId, {perm: "canManageWage"});

    const reqRef = db.collection("interim_settlement_requests").doc(d.settlementRequestId);
    let workerId = "";
    let savedReqData: FirebaseFirestore.DocumentData | null = null;
    let processedCount = 0;

    // [PAY-08] ALL-OR-NOTHING 단일 트랜잭션: 전건 검증 후에만 write
    await db.runTransaction(async (tx) => {
      processedCount = 0; // 재시도 시 초기화

      const reqSnap = await tx.get(reqRef);
      if (!reqSnap.exists) throw new HttpsError("not-found", "중간정산 요청을 찾을 수 없습니다.");

      const rd = reqSnap.data()!;
      if (rd.businessId !== d.businessId)
        throw new HttpsError("permission-denied", "사업장 불일치");
      if (rd.status !== "APPROVED")
        throw new HttpsError("failed-precondition", "APPROVED 상태인 요청만 이체 처리 가능합니다.");

      workerId = rd.workerId as string;
      savedReqData = rd;

      // [판정293] 저장 목록에 같은 근태가 두 번이면(예전 요청 writer) 금액이 2배로 잡힌다 — 처리 거절(재계산·덮어쓰기 0).
      const attendanceIds = srvInterimStoredIdsOrThrow(rd.attendanceIds);
      if (attendanceIds.length === 0) throw new HttpsError("failed-precondition", "정산 대상 출근기록이 없습니다.");

      const now = admin.firestore.Timestamp.now();
      const noteToWrite = d.transferNote ?? "중간정산 이체";
      const requestId = d.settlementRequestId;

      // [PAY-08] TX 내 attendance fresh read
      const attRefs = attendanceIds.map((id) => db.collection("attendance").doc(id));
      const attSnaps = await Promise.all(attRefs.map((ref) => tx.get(ref)));
      // [PAY-ACCT-GATE] 중간정산도 일반 이체와 동일한 계좌 안전 조건 — 근로자 현재 계좌 버전 in-tx 읽기.
      const piWorkerUserSnap = await tx.get(db.collection("users").doc(workerId));

      // [PAY-08] PHASE 1: 전건 사전 검증 (write 이전 — all-or-nothing)
      let freshGross = 0;
      let freshNet   = 0;
      for (const snap of attSnaps) {
        if (!snap.exists)
          throw new HttpsError("failed-precondition", `출근기록 없음: ${snap.id}`);
        const ad = snap.data()!;
        if (ad.userId !== workerId || ad.businessId !== d.businessId)
          throw new HttpsError("failed-precondition", `소속 불일치: ${snap.id}`);
        // [PAY-08] lock 소유 확인 — 다른 ISR이 이미 transferred한 경우 충돌 감지
        if (ad.wageStatus === "transferred")
          throw new HttpsError(
            "failed-precondition",
            `해당 출근기록이 다른 경로에서 이미 이체되었습니다: ${snap.id}. 현재 요청을 취소하고 재승인 후 처리해 주세요.`
          );
        if (ad.wageStatus !== "confirmed")
          throw new HttpsError("failed-precondition", `확정(confirmed) 상태가 아닙니다: ${snap.id} (현재: ${ad.wageStatus})`);
        // [PAY-08] lock 검증 — 이 요청의 lock을 소유해야 함
        if (ad.activeInterimSettlementId !== requestId)
          throw new HttpsError(
            "failed-precondition",
            `출근기록의 중간정산 lock이 현재 요청과 일치하지 않습니다: ${snap.id}`
          );
        // [PAY-ACCT-GATE] 계좌 스냅샷 게이트 + 확정 후 계좌변경(stale) — 일반 이체와 동일 판정. 걸리면 all-or-nothing throw.
        const piAcctBlock = srvWageAccountBlockReason(ad) || srvWageSnapshotStaleReason(ad, piWorkerUserSnap.data());
        if (piAcctBlock)
          // [impl_37] 문구·괄호 사유 그대로 · details.code(additive) = 그 사유 코드 — 앱이 괄호 파싱 대신 우선 사용
          throw new HttpsError("failed-precondition", `급여 계좌 스냅샷 확인이 필요합니다: ${snap.id} (${piAcctBlock})`,
            {code: piAcctBlock, attendanceId: snap.id});
        const mvP = srvAttendanceMoneyOf(ad, snap.id); // [판정296 M2/A1]
        freshGross += mvP.gross;
        freshNet += mvP.net;
      }

      freshGross = Math.round(freshGross);
      freshNet   = Math.round(freshNet);

      // [PAY-08] AMOUNT DRIFT GUARD — 승인 이후 금액 변경 차단
      if (freshGross !== (rd.requestedAmount as number) || freshNet !== (rd.netAmount as number)) {
        throw new HttpsError(
          "failed-precondition",
          "중간정산 승인 후 급여 금액이 변경되었습니다. 현재 요청을 취소하고 다시 승인해 주세요."
        );
      }

      // [PAY-08] PHASE 2: 전건 통과 후 atomic write
      for (const snap of attSnaps) {
        tx.update(snap.ref, {
          wageStatus: "transferred",
          transferDate: now,
          transferredBy: callerUid,
          transferNote: noteToWrite,
          activeInterimSettlementId: admin.firestore.FieldValue.delete(), // lock 해제
          interimSettlementRequestId: requestId,                          // provenance 영구 보존
          updatedAt: now,
        });
        processedCount++;
      }

      // status → PROCESSED (attendance와 동일 TX — 원자적)
      tx.update(reqRef, {
        status: "PROCESSED",
        processedBy: callerUid,
        processedAt: now,
        ...(d.transferNote ? {transferNote: d.transferNote} : {}),
        updatedAt: now,
      });
      // [L56 r4] 근무자 '중간정산 완료' 알림을 이체 처리와 같은 거래의 작업으로(예전: 커밋 뒤 .catch 로 삼킴).
      if (workerId) {
        const piPeriodText =
          `${srvKstMd(rd.periodStart as admin.firestore.Timestamp)}~${srvKstMd(rd.periodEnd as admin.firestore.Timestamp)}`;
        const piJobRef = db.collection(NOTIF_JOB_COL).doc();
        tx.create(piJobRef, srvNotificationJobDoc("direct", {
          sourceKind: "wageTransferred",
          sourceId: d.settlementRequestId,
          recipientUid: workerId,
          notificationId: `wageTransferred_${d.settlementRequestId}_${piJobRef.id}`,
          payload: {
            userId: workerId,
            type: "wageTransferred",
            category: "personal", // [Phase 2] 근무자에게 발송 → personal
            title: "중간정산 완료",
            body: `[${rd.businessName as string}] ${piPeriodText} 기간 중간정산이 완료되었습니다. 실수령액을 앱에서 확인하세요.`,
            data: {
              businessId: d.businessId,
              settlementRequestId: d.settlementRequestId,
              netAmount: String(rd.netAmount ?? 0),
              screen: "interimSettlement",
            },
            isRead: false,
            createdAt: now,
          },
        }));
      }
    });

    // 완료 FCM (트랜잭션 외부 — 알림 미발송은 치명적 오류 아님)
    // [L56 r4] 근무자 알림은 위 거래의 작업이 만든다 — 커밋 뒤 알림 쓰기 0.
    void savedReqData;

    return {success: true, processedCount};
  }
);

// ─── callableRejectInterimSettlement ─────────────────────────────────────────
// 중간정산 거절 — CF 권한 검증 (callableApproveInterimSettlement 대칭 구현)
// [5C.1-ISR-03] GAP-ISR-01 수정 — 기존 클라이언트 직접 write에서 CF로 이동
// Input : businessId, requestId, rejectReason?
// Output: { success: true }
export const callableRejectInterimSettlement = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);

    const {businessId, requestId, rejectReason} = request.data as {
      businessId?: string;
      requestId?: string;
      rejectReason?: string;
    };
    if (!businessId || !requestId) throw new HttpsError("invalid-argument", "businessId, requestId 필수입니다.");

    // [ISR-PERM] callableApproveInterimSettlement과 동일 패턴
    await authorizeBusiness(callerUid, businessId, {perm: "canManageWage"});

    // 1. workerId 사전 조회 (알림 발송용) — 트랜잭션 밖에서 읽어 알림 데이터 확보
    const reqRef = db.collection("interim_settlement_requests").doc(requestId);
    const reqPreSnap = await reqRef.get();
    if (!reqPreSnap.exists) throw new HttpsError("not-found", "중간정산 요청을 찾을 수 없습니다.");
    const reqPreData = reqPreSnap.data()!;
    if (reqPreData.businessId !== businessId) throw new HttpsError("permission-denied", "사업장이 일치하지 않습니다.");
    const workerId = reqPreData.workerId as string;

    const now = admin.firestore.FieldValue.serverTimestamp();

    // 2. 트랜잭션: PENDING → REJECTED (stale reject / 동시 approve+reject 충돌 방어)
    await db.runTransaction(async (tx) => {
      const reqSnap = await tx.get(reqRef);
      const reqData = reqSnap.data()!;
      if (reqData.status !== "PENDING") {
        throw new HttpsError("failed-precondition", `이미 처리된 요청입니다. 현재 상태: ${reqData.status as string}`);
      }
      tx.update(reqRef, {
        status: "REJECTED",
        processedBy: callerUid,
        processedAt: now,
        rejectReason: rejectReason ?? null,
        updatedAt: now,
      });
      // [L56 r4] 반려 알림을 반려와 같은 거래의 작업으로(예전: 커밋 뒤 .catch 로 삼킴). 본문 필드는 예전 그대로.
      const isrJobRef = db.collection(NOTIF_JOB_COL).doc();
      tx.create(isrJobRef, srvNotificationJobDoc("direct", {
        sourceKind: "interimSettlementRejected",
        sourceId: requestId,
        recipientUid: workerId,
        notificationId: `interimSettlementRejected_${requestId}_${isrJobRef.id}`,
        // [12-06 감사6 N-01] 예전 payload 는 title·body·userId·data 가 없어 푸시가 나가지 않고(fcm: title 없으면 0건)
        //   알림함 카드도 비었다 — 승인·완료 알림과 같은 모양으로 채운다(옛 최상위 필드는 그대로 둔다).
        payload: {
          userId: workerId,
          title: "중간정산 반려됨",
          body: `[${(reqPreData.businessName as string | undefined) || "사업장"}] ` +
            ((reqPreData.periodStart && reqPreData.periodEnd) ?
              `${srvKstMd(reqPreData.periodStart as admin.firestore.Timestamp)}~` +
              `${srvKstMd(reqPreData.periodEnd as admin.firestore.Timestamp)} ` : "") +
            "중간정산 요청이 반려되었습니다." +
            (rejectReason && rejectReason.trim() ? ` 사유: ${rejectReason.trim()}` : ""),
          data: {
            businessId,
            settlementRequestId: requestId,
            screen: "interimSettlement",
          },
          type: "interimSettlementRejected",
          businessId,
          businessName: reqPreData.businessName ?? null,
          settlementRequestId: requestId,
          periodStart: reqPreData.periodStart ?? null,
          periodEnd: reqPreData.periodEnd ?? null,
          rejectReason: rejectReason ?? null,
          isRead: false,
          createdAt: admin.firestore.Timestamp.now(),
        },
      }));
    });

    // [L56 r4] 근무자 알림은 위 거래의 작업이 만든다 — 커밋 뒤 알림 쓰기 0.

    return {success: true};
  }
);

// ══════════════════════════════════════════════════════════════════════════════
// callableGetMyInterimSettlements
// 근로자가 자신의 중간정산 요청 목록을 조회한다 (Firestore list 규칙 우회용)
// ══════════════════════════════════════════════════════════════════════════════
export const callableGetMyInterimSettlements = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);

    const d = request.data as {businessId?: string; limit?: number};
    const cap = Math.min(d?.limit ?? 30, 100);

    let query: FirebaseFirestore.Query = db
      .collection("interim_settlement_requests")
      .where("workerId", "==", callerUid)
      .orderBy("createdAt", "desc")
      .limit(cap);

    if (d?.businessId) {
      query = query.where("businessId", "==", d.businessId);
    }

    const snap = await query.get();
    const items = snap.docs.map((doc) => ({id: doc.id, ...doc.data()}));
    return {items};
  }
);

// ─── callableCancelApprovedInterimSettlement ──────────────────────────────────
// 관리자가 APPROVED 상태의 중간정산을 취소한다 (실제 은행 이체 없이 앱 상태만 해제)
// [PAY-08] attendance-level lock 해제를 위한 공식 취소 경로
// APPROVED → CANCELED + attendance.activeInterimSettlementId 일괄 삭제 (동일 TX)
export const callableCancelApprovedInterimSettlement = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);

    const {settlementRequestId, businessId, cancelReason} = request.data as {
      settlementRequestId: string;
      businessId: string;
      cancelReason?: string;
    };

    if (!settlementRequestId) throw new HttpsError("invalid-argument", "settlementRequestId 필수");
    if (!businessId) throw new HttpsError("invalid-argument", "businessId 필수");

    // [ISR-CANCEL-PERM] callableApproveInterimSettlement와 동일 권한
    await authorizeBusiness(callerUid, businessId, {perm: "canManageWage"});

    const reqRef = db.collection("interim_settlement_requests").doc(settlementRequestId);

    await db.runTransaction(async (tx) => {
      const reqSnap = await tx.get(reqRef);
      if (!reqSnap.exists) throw new HttpsError("not-found", "중간정산 요청을 찾을 수 없습니다.");

      const rd = reqSnap.data()!;
      if (rd.businessId !== businessId)
        throw new HttpsError("permission-denied", "사업장 불일치");
      if (rd.status !== "APPROVED")
        throw new HttpsError("failed-precondition", "APPROVED 상태인 요청만 취소 가능합니다.");

      // [판정293] 취소는 잘못된 요청에서 빠져나가는 길이다 — 중복이 있어도 거절하지 않고 고유화해 lock 만 푼다.
      const attendanceIds = Array.from(new Set(
        (Array.isArray(rd.attendanceIds) ? (rd.attendanceIds as unknown[]) : [])
          .filter((x): x is string => typeof x === "string" && x.length > 0 && !x.includes("/"))));

      // [PAY-08] TX 내 attendance fresh read — lock 소유 확인
      const attRefs = attendanceIds.map((id) => db.collection("attendance").doc(id));
      const attSnaps = await Promise.all(attRefs.map((ref) => tx.get(ref)));

      for (const snap of attSnaps) {
        if (!snap.exists) continue;
        const ad = snap.data()!;
        // lock 소유 확인 — 이 요청의 lock만 해제 가능
        const lockedBy = ad.activeInterimSettlementId as string | undefined;
        if (lockedBy && lockedBy !== settlementRequestId) {
          throw new HttpsError(
            "failed-precondition",
            `출근기록 ${snap.id}의 lock이 현재 요청과 불일치합니다. (보유: ${lockedBy})`
          );
        }
        if (lockedBy === settlementRequestId) {
          tx.update(snap.ref, {
            activeInterimSettlementId: admin.firestore.FieldValue.delete(),
            updatedAt: admin.firestore.FieldValue.serverTimestamp(),
          });
        }
      }

      // APPROVED → CANCELED
      tx.update(reqRef, {
        status: "CANCELED",
        canceledBy: callerUid,
        canceledAt: admin.firestore.FieldValue.serverTimestamp(),
        ...(cancelReason ? {cancelReason} : {}),
        updatedAt: admin.firestore.FieldValue.serverTimestamp(),
      });
    });

    return {success: true};
  }
);

// ─── callableAdminDirectInterimSettlement ─────────────────────────────────────
// 관리자가 직접 중간정산을 생성 + 즉시 처리(PROCESSED)하는 CF
// [Trust Boundary] 클라이언트가 interim_settlement_requests 직접 쓰기를 대체
// - 권한: assertBizAdmin 검증 (서브어드민 canManageWage 포함)
// - 원자성: Firestore 트랜잭션으로 attendance 이체 + 요청 문서 생성 동시 처리
// - 멱등: 이미 transferred인 attendance는 건너뜀
export const callableAdminDirectInterimSettlement = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);

    const {
      businessId, workerId, workerName, businessName,
      applicationId, attendanceIds,
    } = request.data as {
      businessId: string;
      workerId: string;
      workerName: string;
      businessName: string;
      applicationId: string;
      attendanceIds: string[];
      netAmount: number;
    };

    if (!businessId) {
      throw new HttpsError("invalid-argument", "businessId가 필요합니다.");
    }
    if (!workerId)   throw new HttpsError("invalid-argument", "workerId가 필요합니다.");
    if (!applicationId) throw new HttpsError("invalid-argument", "applicationId가 필요합니다.");
    if (!Array.isArray(attendanceIds) || attendanceIds.length === 0) {
      throw new HttpsError("invalid-argument", "attendanceIds가 필요합니다.");
    }
    if (attendanceIds.length > 200) {
      throw new HttpsError("invalid-argument", "최대 200건까지 처리 가능합니다.");
    }
    // [판정293] 같은 근태 중복 = 정산 금액 이중 합산이었다 — 금액·이체·저장 목록 모두 고유 id 기준.
    const adIds = srvNormalizeIdList(attendanceIds as unknown[], "attendanceIds");

    // 권한 검증
    // [J02] 관계 먼저, 하위 관리자는 두 배정 필드 + 현재 멤버 행 + canManageWage.
    await authorizeBusiness(callerUid, businessId, {perm: "canManageWage"});

    const now = admin.firestore.FieldValue.serverTimestamp();
    const nowTs = admin.firestore.Timestamp.now();

    // 트랜잭션: attendance fresh read + ISR lock 체크 + 이체 + ISR 문서 생성
    // [PAY-08] TOCTOU 수정: TX 밖 stale read 제거 → TX 안 fresh read + lock 검증
    const settlementRef = db.collection("interim_settlement_requests").doc();

    let actualNetAmount = 0; // TX 내에서 계산, FCM 발송용으로 TX 밖에서 참조
    // [판정294 F294-MONEY-01] 새 정산은 **이번 거래에서 실제로 이체한 근태**만 근거로 한다 — 목록·기간·세전/실수령·알림 모두.
    //   예전: 이미 이체된 근태의 금액도 더했고(새 이체 0인데 금액 +), 새 이체분은 세전 finalWage 를 실수령으로 저장했다.
    //   세전 = Σ finalWage · 실수령 = Σ (wageDetail.netWage ?? finalWage) — 요청→승인→처리와 같은 식. 클라가 보낸 금액은 쓰지 않는다.
    let actualGrossAmount = 0;
    let adTransferredIds: string[] = [];
    let adExcluded: Record<string, string> = {};

    await db.runTransaction(async (tx) => {
      actualNetAmount = 0; // 재시도 시 초기화
      actualGrossAmount = 0;
      adTransferredIds = [];
      adExcluded = {};

      // [PAY-08] TX 내 attendance fresh read
      const txAttSnaps = await Promise.all(
        adIds.map(id => tx.get(db.collection("attendance").doc(id)))
      );
      // [PAY-ACCT-GATE] 중간정산도 일반 이체와 동일한 계좌 안전 조건 — 근로자 현재 계좌 버전 in-tx 읽기.
      const adWorkerUserSnap = await tx.get(db.collection("users").doc(workerId));

      const idsToTransfer: string[] = [];
      let periodStart: admin.firestore.Timestamp = nowTs;
      let periodEnd:   admin.firestore.Timestamp = nowTs;
      const dates: admin.firestore.Timestamp[] = [];

      for (const snap of txAttSnaps) {
        if (!snap.exists) { adExcluded[snap.id] = "NOT_FOUND"; continue; }
        const ad = snap.data()!;
        if (ad.businessId !== businessId) { adExcluded[snap.id] = "OTHER_BUSINESS"; continue; } // 타 사업장 차단
        if (ad.userId !== workerId) { adExcluded[snap.id] = "OTHER_WORKER"; continue; }         // 타 근로자 차단

        const ws = ad.wageStatus as string | undefined;

        // [PAY-08] 중간정산 APPROVED lock — 관리자 직접 정산도 차단
        if (ad.activeInterimSettlementId) { adExcluded[snap.id] = "SETTLEMENT_LOCKED"; continue; } // lock 보유 중 — skip

        if (ws === "transferred") {
          // [판정294] 이미 이체된 건은 이번 정산의 대상이 아니다 — 금액·목록·기간에 넣지 않는다(예전: 금액만 합산).
          adExcluded[snap.id] = "ALREADY_TRANSFERRED";
          continue;
        }
        if (ws !== "confirmed") { adExcluded[snap.id] = "NOT_CONFIRMED"; continue; }
        // [.34-SETTLE] 노쇼·결근 0원은 지급할 것이 없는 종결 기록 — 이체 대상이 아니다(srvIsNonPayableZero,
        //   Home·이체목록·월 집계와 같은 식). 기존 계약(자격 없는 항목은 건너뛰고, 남는 것이 없으면 거절)대로
        //   건너뛴다. 계좌 게이트보다 먼저 — 스냅샷 없는 노쇼 기록이 정상 건까지 막지 않게.
        //   정상 근무(present 등)의 확정 0원은 이 식에 걸리지 않으므로 그대로 처리된다.
        if (srvIsNonPayableZero(ad.status as string | undefined, ad.finalWage as number | undefined)) {
          adExcluded[snap.id] = "NON_PAYABLE";
          continue;
        }
        // [PAY-ACCT-GATE] 이체 대상(confirmed·미잠금·본인·소속)에만 계좌 게이트 적용. 걸리면 all-or-nothing throw(쓰기 0).
        const adAcctBlock = srvWageAccountBlockReason(ad) || srvWageSnapshotStaleReason(ad, adWorkerUserSnap.data());
        if (adAcctBlock)
          throw new HttpsError("failed-precondition", `급여 계좌 스냅샷 확인이 필요합니다: ${snap.id} (${adAcctBlock})`,
            {code: adAcctBlock, attendanceId: snap.id}); // [impl_37 같은 꼴] additive

        idsToTransfer.push(snap.id);
        const mvD = srvAttendanceMoneyOf(ad, snap.id); // [판정296 M2/A1]
        actualGrossAmount += mvD.gross;
        actualNetAmount += mvD.net;
        const wd = ad.workDate as admin.firestore.Timestamp | undefined;
        if (wd) dates.push(wd);
      }

      if (idsToTransfer.length === 0) {
        throw new HttpsError("failed-precondition", "이체 가능한 출근기록이 없습니다. (이미 이체 완료·중간정산 진행 중이거나 지급할 금액이 없는 노쇼·결근 기록입니다)");
      }

      actualGrossAmount = Math.round(actualGrossAmount);
      actualNetAmount = Math.round(actualNetAmount);
      adTransferredIds = [...idsToTransfer];
      if (dates.length > 0) {
        dates.sort((a, b) => a.seconds - b.seconds);
        periodStart = dates[0];
        periodEnd   = dates[dates.length - 1];
      }

      // attendance 이체 + provenance 기록
      for (const id of idsToTransfer) {
        const ref = db.collection("attendance").doc(id);
        tx.update(ref, {
          wageStatus:               "transferred",
          transferDate:             now,
          transferredBy:            callerUid,
          updatedAt:                now,
          transferNote:             "중간정산 이체",
          interimSettlementRequestId: settlementRef.id, // [PAY-08] provenance
          cancelNote:               admin.firestore.FieldValue.delete(),
          cancelledTransferAt:      admin.firestore.FieldValue.delete(),
          cancelledTransferBy:      admin.firestore.FieldValue.delete(),
        });
      }

      // interim_settlement_requests 문서 생성 (PROCESSED 상태로 직접 기록)
      tx.set(settlementRef, {
        businessId,
        businessName:    businessName ?? "",
        workerId,
        workerName:      workerName ?? "",
        applicationId,
        attendanceIds: idsToTransfer, // [판정294] 이번에 실제로 이체한 근태만
        requestedAmount: actualGrossAmount,
        netAmount:       actualNetAmount,
        requestReason:   "관리자 중간정산 처리",
        status:          "PROCESSED",
        createdAt:       now,
        processedAt:     now,
        processedBy:     callerUid,
        transferNote:    "중간정산 이체",
        periodStart,
        periodEnd,
      });
      // [L56 r4] 근무자 '중간정산 완료' 알림을 이체와 같은 거래의 작업으로(예전: 커밋 뒤 직접 쓰기 · 실패 로그만).
      if (actualNetAmount > 0) {
        const adJobRef = db.collection(NOTIF_JOB_COL).doc();
        tx.create(adJobRef, srvNotificationJobDoc("direct", {
          sourceKind: "interimSettlementCompleted",
          sourceId: settlementRef.id,
          recipientUid: workerId,
          notificationId: `interimSettlementCompleted_${settlementRef.id}_${adJobRef.id}`,
          payload: {
            userId:   workerId,
            type:     "interimSettlementCompleted",
            category: "personal", // [Phase 2] 근무자에게 발송 → personal
            title:    "중간정산이 완료되었습니다",
            body:     `[${businessName ?? ""}] 중간정산 ${actualNetAmount.toLocaleString()}원이 처리되었습니다.`,
            isRead:   false,
            data: {
              businessId,
              screen: "interimSettlement",
              settlementRequestId: settlementRef.id,
            },
            createdAt: now,
            readAt:    null,
          },
        }));
      }
    });

    // FCM 알림 (실패해도 이체에 영향 없음)
    // [L56 r4] 근무자 알림은 위 거래의 작업이 만든다 — 커밋 뒤 알림 쓰기 0.

    return {success: true, settlementId: settlementRef.id, netAmount: actualNetAmount,
      // [판정294] additive — 실제 처리 집합과 제외 사유(기존 필드 의미 · 이름 불변)
      requestedAmount: actualGrossAmount, transferredAttendanceIds: adTransferredIds, excluded: adExcluded};
  }
);
