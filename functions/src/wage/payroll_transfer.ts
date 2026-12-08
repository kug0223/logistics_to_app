// wage/payroll_transfer.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-04 S2-분할 · wage/payroll.ts 에서 나눔).
import {HttpsError} from "firebase-functions/v2/https";
import {Timestamp} from "firebase-admin/firestore";
import * as admin from "firebase-admin";
import {srvAssertWageAuthority, requireAuth, authorizeBusiness} from "../common/guard";
import {onCall} from "../common/callable";
import {
  BIZ_DOC_REVIEW_COL,
  CORRECTION_DOMAIN_PAYROLL,
  CORRECTION_LIVE,
  CORRECTION_OPEN,
  CORRECTION_RESOLVED,
  DOC_CORRECTION_COL,
  DOC_TYPE_BANKBOOK,
  REVIEW_DECISIONS,
  REVIEW_NOT_REVIEWED,
  REVIEW_REUPLOAD_REQUIRED,
  srvBizReviewId,
  srvDocumentVersionsOf,
} from "../common/documents";
import {serializeFirestoreData, srvNormalizeIdList} from "../common/errors";
import {db} from "../common/firebase";
import {srvPersistNotification} from "../common/notify";
import {
  PR_BANK_UNASSESSED,
  srvAssertPayScheduleValid,
  srvIsNonPayableZero,
  srvResolvePayrollReadiness,
} from "../common/payroll";
import type {SrvPayrollReadiness} from "../common/payroll";
import {parseKstMonthKey, srvIsRealCalendarDate} from "../common/kst";
import {
  srvPayrollCorrectionId,
  srvWageAccountBlockReason,
  srvWageSnapshotStaleReason,
  srvWriteMoneyAudit,
  srvSettledGrossOf,
} from "./shared";
import {
  srvPayrollActorForBlock,
  srvHasWageAuthorityInTx,
  srvAssertPaymentChangeRelationInTx,
  TransferNotificationPayload,
  XFER_NOT_FOUND,
  XFER_OTHER_BUSINESS,
  XFER_NOT_PAYABLE,
  XFER_NOT_CONFIRMED,
  XFER_SETTLEMENT_LOCKED,
  srvAssertPayrollDocumentAccess,
  srvAssertCurrentPayrollPurpose,
  srvHandleGetPayrollSummaries,
} from "./payroll";

// ── callableReviewPayrollBankDocument ─────────────────────────
// [§4·§5·§13·§14] 지급 문맥의 통장사본 판정. 검토 truth 는 기존 컬렉션.
export const callableReviewPayrollBankDocument = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {
      businessId, targetUid, decision, note, attendanceId,
      expectedBankbookVersion, expectedAccountVersion,
    } = request.data as {
      businessId?: string; targetUid?: string; decision?: string;
      note?: string; attendanceId?: string;
      expectedBankbookVersion?: number; expectedAccountVersion?: number;
    };
    if (!businessId || !targetUid) {
      throw new HttpsError("invalid-argument", "businessId와 targetUid가 필요합니다.");
    }
    // [§13] 기존 canonical decision 만 쓴다 — 새 상태를 만들지 않는다.
    if (typeof decision !== "string" || !REVIEW_DECISIONS.includes(decision)) {
      throw new HttpsError("invalid-argument", "지원하지 않는 검토 결과입니다.");
    }
    if (typeof expectedBankbookVersion !== "number" ||
        typeof expectedAccountVersion !== "number") {
      throw new HttpsError(
        "invalid-argument", "검토 대상 버전이 필요합니다.");
    }
    if (note !== undefined && (typeof note !== "string" || note.length > 500)) {
      throw new HttpsError("invalid-argument", "메모는 500자 이하여야 합니다.");
    }
    await srvAssertPayrollDocumentAccess(callerUid, businessId);
    // [§14] 원본 열람과 **같은 목적 조건**을 쓴다. 보는 문은 좁고
    //   쓰는 문은 넓으면 좁힌 의미가 없다.
    //
    // [§15] 화면을 연 뒤 그 급여가 이체됐다면 목적이 사라진 것이다.
    //   이미 보낸 급여에 대해 지금 새 수동 검토를 현재 판정으로 만들지
    //   않는다 — 여기서 걸린다.
    await srvAssertCurrentPayrollPurpose(businessId, targetUid, attendanceId);

    const reviewRef = db.collection(BIZ_DOC_REVIEW_COL)
      .doc(srvBizReviewId(businessId, targetUid));
    const workerRef = db.collection("users").doc(targetUid);
    const now = admin.firestore.Timestamp.now();

    // [§18] 화면을 연 뒤 근로자가 계좌·통장사본을 바꿨으면 이 판정은
    //   더 이상 현재 문서에 대한 것이 아니다. 낡은 판정을 현재로
    //   기록하지 않는다.
    const versions = await db.runTransaction(async (tx) => {
      const [fw, fr] = await Promise.all([
        tx.get(workerRef), tx.get(reviewRef)]);
      if (!fw.exists) {
        throw new HttpsError("not-found", "근로자 정보를 찾을 수 없습니다.");
      }
      const cur = srvDocumentVersionsOf(fw.data()!);
      if (cur.bankbook !== expectedBankbookVersion ||
          cur.account !== expectedAccountVersion) {
        throw new HttpsError("aborted",
          "급여계좌 또는 통장사본이 변경되었습니다. 최신 정보를 다시 확인해주세요.");
      }
      const patch: Record<string, unknown> = {
        businessId, workerUid: targetUid,
        bankDecision: decision,
        reviewedBankbookDocumentVersion: cur.bankbook,
        reviewedBankAccountVersion: cur.account,
        reviewedBy: callerUid, reviewedAt: now,
        reviewNote: note ?? null,
        updatedAt: now,
        lastReviewContext: "PAYROLL",
      };
      if (!fr.exists) {
        // 반대쪽 축은 손대지 않는다.
        patch["idDecision"] = REVIEW_NOT_REVIEWED;
        patch["createdAt"] = now;
      }
      tx.set(reviewRef, patch, {merge: true});
      return cur;
    });

    // [§14] 자동 판정(bankbookMatchStatus)은 건드리지 않는다.
    //   사람이 통과시켰다는 사실과 기기가 읽은 결과는 다른 기록이다.

    let correctionOpened = false;
    if (decision === REVIEW_REUPLOAD_REQUIRED) {
      // [§15] 관리자 판정이 막다른 길이 되지 않게 한다 — 근로자 할 일로.
      const reqId = srvPayrollCorrectionId(
        businessId, targetUid, versions.account, versions.bankbook);
      const ref = db.collection(DOC_CORRECTION_COL).doc(reqId);
      correctionOpened = await db.runTransaction(async (tx) => {
        const fresh = await tx.get(ref);
        if (fresh.exists &&
            CORRECTION_LIVE.includes((fresh.get("status") as string) ?? "")) {
          return false;
        }
        tx.set(ref, {
          businessId, workerUid: targetUid,
          documentType: DOC_TYPE_BANKBOOK,
          sourceDomain: CORRECTION_DOMAIN_PAYROLL,
          status: CORRECTION_OPEN,
          payrollReadinessState: PR_BANK_UNASSESSED,
          reasonCode: "OTHER",
          reasonNote: note ?? "통장사본을 다시 등록해주세요.",
          requestedBy: callerUid, requestedAt: now,
          documentVersionAtRequest: versions.bankbook,
          bankAccountVersionAtRequest: versions.account,
          resolvedAt: null,
        });
        return true;
      });
    } else {
      // 확인 완료면 이 근로자의 열린 지급 보완 요청을 닫는다.
      try {
        const open = await db.collection(DOC_CORRECTION_COL)
          .where("businessId", "==", businessId)
          .where("workerUid", "==", targetUid)
          .where("status", "==", CORRECTION_OPEN).limit(10).get();
        const b = db.batch();
        let n = 0;
        open.docs.forEach((d) => {
          if (d.get("sourceDomain") !== CORRECTION_DOMAIN_PAYROLL) return;
          b.update(d.ref, {status: CORRECTION_RESOLVED, resolvedAt: now});
          n++;
        });
        if (n > 0) await b.commit();
      } catch (e) {
        console.error("[reviewPayrollBankDocument] 보완 요청 정리 실패:", e);
      }
    }

    return {
      success: true,
      reviewedBankbookDocumentVersion: versions.bankbook,
      reviewedBankAccountVersion: versions.account,
      correctionOpened,
    };
  }
);

// ── callableRefreshWagePaymentSnapshot ────────────────────────
// [PII-DOC-R1.6 §20] 확정된 급여의 **지급 스냅샷만** 현재 계좌로 다시 붙인다.
//
//   계좌 문제로 지급이 막힌 급여를 되살리는 정상 경로다. 지급계좌가
//   바뀌었다는 이유로 급여 확정을 취소하고 임금을 다시 계산하게 만들지
//   않는다 — 일한 사실과 그 대가는 계좌와 무관하게 이미 정해졌다.
//
//   바꾸는 것: 계좌 스냅샷 4필드, 근거 버전, 근거 종류, 차단 표시.
//   바꾸지 않는 것: 금액, 근태, 시간, 급여 계산, wageStatus.
export const callableRefreshWagePaymentSnapshot = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {businessId, attendanceIds} = request.data as {
      businessId?: string; attendanceIds?: string[];
    };
    if (!businessId || !Array.isArray(attendanceIds) ||
        attendanceIds.length === 0) {
      throw new HttpsError(
        "invalid-argument", "businessId와 attendanceIds가 필요합니다.");
    }
    if (attendanceIds.length > 100) {
      throw new HttpsError("invalid-argument", "한 번에 최대 100건까지 처리 가능합니다.");
    }
    // [판정293] 입력 고유화 — 같은 id 두 번이면 응답 수치(처리 수 등)가 틀렸다.
    const rfIds = srvNormalizeIdList(attendanceIds as unknown[], "attendanceIds");
    // [§26] 급여 스냅샷은 canManageWage 권한이다 — 업무·근로자 권한으로 열지 않는다.
    await authorizeBusiness(callerUid, businessId, {perm: "canManageWage"});

    const refreshed: string[] = [];
    const skipped: Record<string, string> = {};

    // 근로자별 판정은 한 번만 — 같은 사람의 여러 건에 같은 답을 쓴다.
    const attSnaps = await Promise.all(rfIds.map((id) =>
      db.collection("attendance").doc(id).get()));
    const uids = Array.from(new Set(attSnaps.filter((s) => s.exists)
      .map((s) => s.data()?.userId as string | undefined)
      .filter((u): u is string => typeof u === "string" && u.length > 0)));
    const [userSnaps, reviewSnaps] = await Promise.all([
      uids.length > 0 ?
        db.getAll(...uids.map((u) => db.collection("users").doc(u))) : [],
      uids.length > 0 ?
        db.getAll(...uids.map((u) => db.collection(BIZ_DOC_REVIEW_COL)
          .doc(srvBizReviewId(businessId, u)))) : [],
    ]);
    const readinessByUid = new Map<string, SrvPayrollReadiness>();
    const userDataByUid = new Map<string, FirebaseFirestore.DocumentData>();
    uids.forEach((uid, i) => {
      const ud = userSnaps[i]?.data();
      if (ud) userDataByUid.set(uid, ud);
      readinessByUid.set(uid,
        srvResolvePayrollReadiness(ud, reviewSnaps[i]?.data()));
    });

    for (let i = 0; i < rfIds.length; i++) {
      const id = rfIds[i];
      const snap = attSnaps[i];
      if (!snap.exists) {
        skipped[id] = XFER_NOT_FOUND;
        continue;
      }
      const d = snap.data() ?? {};
      if (d.businessId !== businessId) {
        skipped[id] = XFER_OTHER_BUSINESS; continue;
      }
      // [§19] 이미 보낸 돈은 과거 사실이다 — 계좌가 바뀌었다고 다시 열지 않는다.
      if (d.wageStatus === "transferred") {
        skipped[id] = "alreadyTransferred"; continue;
      }
      if (d.wageStatus !== "confirmed") {
        skipped[id] = XFER_NOT_CONFIRMED; continue;
      }
      if (d.activeInterimSettlementId) {
        skipped[id] = XFER_SETTLEMENT_LOCKED; continue;
      }
      const uid = d.userId as string | undefined;
      const pr = uid ? readinessByUid.get(uid) : undefined;
      if (!uid || !pr) {
        skipped[id] = "unknownWorker";
        continue;
      }
      if (!pr.ready) {
        skipped[id] = pr.state;
        continue;
      }

      const ud = userDataByUid.get(uid) ?? {};
      // [AUD-3 H1 · 정책 7] 상태를 거래 밖 스냅샷으로 판정하고 조건 없이 쓰면, 그 사이 다른 관리자가 이체한 근태의
      //   '보낸 계좌' 기록을 새 계좌로 덮는다. 근태를 거래 안에서 다시 읽어 지금도 같은 사업장 · 같은 근로자 · confirmed ·
      //   잠금 없음일 때만 쓴다(이체·잠금·확정 취소가 끼면 skip · 사유는 위와 같은 코드).
      const attRef = db.collection("attendance").doc(id);
      const txSkip = await db.runTransaction(async (tx) => {
        // [server_297 §12-4 · H1 LOW] 급여 권한을 건마다 같은 거래에서 다시 본다 — 진입 뒤 권한이 회수되면 남은 건은 쓰지 않는다.
        if (!(await srvHasWageAuthorityInTx(tx, callerUid, businessId))) return "permissionRevoked";
        const fresh = await tx.get(attRef);
        if (!fresh.exists) return XFER_NOT_FOUND;
        const fd = fresh.data() ?? {};
        if (fd.businessId !== businessId) return XFER_OTHER_BUSINESS;
        if (fd.wageStatus === "transferred") return "alreadyTransferred";
        if (fd.wageStatus !== "confirmed") return XFER_NOT_CONFIRMED;
        if (fd.activeInterimSettlementId) return XFER_SETTLEMENT_LOCKED;
        if (fd.userId !== uid) return "unknownWorker";
        tx.update(attRef, {
        wageAccountSnapshotVersion: 1,
        wageAccountBankName: ud["bankName"],
        wageAccountNumberEncrypted: ud["accountNumber"],
        wageAccountHolder: ud["accountHolder"],
        wageAccountSnapshotAt: admin.firestore.FieldValue.serverTimestamp(),
        wageAccountSourceBankAccountVersion: pr.accountVersion,
        wageAccountSourceBankbookDocumentVersion: pr.bankbookVersion,
        wagePaymentReadinessSource: pr.source,
        wageAccountReviewRequired: admin.firestore.FieldValue.delete(),
        wageAccountReadinessReason: admin.firestore.FieldValue.delete(),
        wageAccountRefreshedBy: callerUid,
        wageAccountRefreshedAt: admin.firestore.FieldValue.serverTimestamp(),
        updatedAt: admin.firestore.FieldValue.serverTimestamp(),
        });
        return null;
      });
      if (txSkip) { skipped[id] = txSkip; continue; }
      refreshed.push(id);
    }

    // [PII-DOC-R1.6.1 §13] 준비가 회복된 근로자의 열린 지급 보완 요청을
    //   닫는다. 갱신했다는 것은 그 시점 판정이 READY였다는 뜻이다.
    try {
      const readyUids = uids.filter((u) => readinessByUid.get(u)?.ready);
      if (readyUids.length > 0) {
        const open = await db.collection(DOC_CORRECTION_COL)
          .where("businessId", "==", businessId)
          .where("workerUid", "in", readyUids.slice(0, 30))
          .where("status", "==", CORRECTION_OPEN).limit(60).get();
        const now = admin.firestore.Timestamp.now();
        const b = db.batch();
        let n = 0;
        open.docs.forEach((d) => {
          if (d.get("sourceDomain") !== CORRECTION_DOMAIN_PAYROLL) return;
          b.update(d.ref, {status: CORRECTION_RESOLVED, resolvedAt: now});
          n++;
        });
        if (n > 0) await b.commit();
      }
    } catch (e) {
      console.error("[refreshWagePaymentSnapshot] 보완 요청 정리 실패:", e);
    }

    // [PARTIAL ≠ SUCCESS] 처리된 건과 건너뛴 건을 사유와 함께 그대로 돌려준다.
    return {success: true, refreshed, skipped};
  }
);

export const callableMarkTransferredBatch = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);

    const {businessId, attendanceIds, transferNote, notifications} = request.data as {
      businessId: string;
      attendanceIds: string[];
      transferNote?: string;
      notifications?: TransferNotificationPayload[];
    };

    if (!businessId || typeof businessId !== "string") {
      throw new HttpsError("invalid-argument", "businessId가 필요합니다.");
    }
    if (!Array.isArray(attendanceIds) || attendanceIds.length === 0) {
      throw new HttpsError("invalid-argument", "attendanceIds가 필요합니다.");
    }
    if (attendanceIds.length > 200) {
      throw new HttpsError("invalid-argument", "최대 200건까지 처리 가능합니다.");
    }
    // [판정293 · impl_32 §5] 입력 id 정규화 · 중복 제거 — 같은 id 가 두 번 오면 거래 안 같은 스냅샷을 두 번 보고
    //   이체 update 2 · 금액 감사 2 · processed 2 · 알림 2 가 됐다. 형식이 틀린 id(문자열 아님·빈 값·경로 문자)는 쓰기 전에 거절하고,
    //   같은 id 는 **첫 위치만** 남긴다(입력 순서 유지). 상한(200)은 받은 그대로 센다(위 · 기존 계약).
    //   응답 배열·processed·감사·알림은 모두 고유 id 기준이다.
    const uniqAttendanceIds = srvNormalizeIdList(attendanceIds as unknown[], "attendanceIds");
    // [BUG-1 수정 2026-07-14] notifications 검증을 트랜잭션 이전으로 이동
    // 기존 위치(트랜잭션 후): 출퇴근 200건 커밋 완료 후 에러 반환 → 클라이언트 재시도 시 혼란
    if (notifications && notifications.length > 200) {
      throw new HttpsError("invalid-argument", "알림은 최대 200개까지 전송할 수 있습니다.");
    }
    // [BUG-2] transferNote 길이 제한 — Firestore 문서 크기 낭비 방지 (타 길이 제한과 일관성)
    if (transferNote && transferNote.length > 500) {
      throw new HttpsError("invalid-argument", "transferNote는 500자 이내여야 합니다.");
    }

    // [PAY-M1 · J02] 관계(소유자·adminIds) 먼저, 하위 관리자는 두 배정 필드 + 현재 멤버 행 + canManageWage.
    await authorizeBusiness(callerUid, businessId, {perm: "canManageWage"});

    const now = admin.firestore.FieldValue.serverTimestamp();
    const skipped: string[] = [];
    const lockedSkipped: string[] = []; // [PAY-08] 중간정산 APPROVED lock으로 제외된 ID
    // [PREDEVICE-TRANSFER-TRUTH] 이미 이체된 건 — 성공도 실패도 아닌 멱등 통과.
    const alreadyTransferred: string[] = [];
    // [PII-DOC-R0.2] 제외된 건의 **사유**. skipped는 id만 담아 왔기 때문에
    //   화면이 "계좌 정보 미확인"이라는 한 문장으로 전부 번역해야 했다.
    //   사유가 다르면 관리자가 할 일도 다르다.
    const blocked: Record<string, string> = {};
    let processed = 0;
    // [MEDIUM-3] 실제로 transferred 상태로 전환된 attendanceId 추적 — 알림 필터링용
    // 멱등 처리(already-transferred)는 포함하지 않아 중복 알림 방지
    const processedAttendanceIds = new Set<string>();
    // [MT-2] 실제 처리된 근로자 userId 집합 — 임의 userId 알림 차단용
    const validWorkerUserIds = new Set<string>();

    // [Phase 6] bankGate feature flag 제거 — V3 스냅샷 4필드 완전성만으로 이체 판단

    // [E-M2] 단일 트랜잭션으로 read-then-write 원자화 — TOCTOU 방지
    // 200건 × 2 ops = 400 < Firestore 한도(500)
    // [CF-HIGH-3-FIX] 트랜잭션 재시도 시 외부 변수 중복 누적 방지 — 콜백 진입 시 초기화
    // Firestore Admin SDK가 충돌 시 콜백을 재실행하면 외부 선언 변수에 결과가 중복 누적됨
    await db.runTransaction(async (tx) => {
      // 재시도 시 이전 누적분 초기화
      skipped.length = 0;
      lockedSkipped.length = 0; // [PAY-08]
      alreadyTransferred.length = 0;
      for (const k of Object.keys(blocked)) delete blocked[k];
      processed = 0;
      processedAttendanceIds.clear();
      validWorkerUserIds.clear();

      const snaps = await Promise.all(
        uniqAttendanceIds.map(id => tx.get(db.collection("attendance").doc(id)))
      );
      // [PII-DOC-R1.6] 스냅샷 낡음 판정용 현재 버전 — 쓰기 전에 모두 읽는다.
      //   같은 트랜잭션 안에서 읽어야 판정과 이체 사이에 계좌가 바뀌지 않는다.
      const xferUserIds = Array.from(new Set(
        snaps.filter((s) => s.exists)
          .map((s) => s.data()?.userId as string | undefined)
          .filter((u): u is string => typeof u === "string" && u.length > 0)
      ));
      const xferUserSnaps = xferUserIds.length > 0 ?
        await Promise.all(xferUserIds.map((uid) =>
          tx.get(db.collection("users").doc(uid)))) : [];
      const xferUserById = new Map<string, FirebaseFirestore.DocumentData>();
      xferUserSnaps.forEach((s, i) => {
        const ud = s.data();
        if (ud) xferUserById.set(xferUserIds[i], ud);
      });

      for (let i = 0; i < uniqAttendanceIds.length; i++) {
        const id = uniqAttendanceIds[i];
        const snap = snaps[i];

        if (!snap.exists) {
          blocked[id] = XFER_NOT_FOUND;
          skipped.push(id);
          continue;
        }

        const data = snap.data()!;

        // businessId 교차 검증 — 타 사업장 기록 변조 방지
        if (data.businessId !== businessId) {
          blocked[id] = XFER_OTHER_BUSINESS;
          skipped.push(id);
          continue;
        }

        const ws = data.wageStatus as string | undefined;

        // 이미 transferred: 멱등 — 상태를 바꾸지 않으므로 처리 건수에 넣지 않는다.
        //   [PREDEVICE-TRANSFER-TRUTH] 예전에는 여기서 processed++를 했다.
        //   그래서 같은 목록을 다시 보내면 실제로는 아무것도 바뀌지 않는데
        //   "N건 이체 처리"라고 답했다. 재시도인지 새 이체인지 구분할 수 없었다.
        if (ws === "transferred") {
          alreadyTransferred.push(id);
          continue;
        }

        // [PREDEVICE-TRANSFER-NONPAYABLE] 지급 대상이 아닌 기록은 이체하지 않는다.
        //
        //   NO_SHOW와 결근은 finalWage 0으로 마감되면서 wageStatus가
        //   confirmed가 된다. 여기서 wageStatus만 보면 그 둘이 그대로 통과해
        //   "이체 처리 완료"가 된다 — 실제로 보낸 돈은 0원인데.
        //   transferred는 급여 lifecycle에서 "이체됐다"는 뜻이지 "처리가
        //   끝났다"는 뜻이 아니다.
        //
        //   미이체 집계(srvHomeUnpaidWage)가 쓰는 것과 같은 식이다 — 화면이
        //   목록에서 빼 주는 것에 기대지 않고 서버가 직접 판정한다.
        // [.6-P1] 인라인 판정을 canonical helper 로 바꿨다 — Home·배지·카운트·
        //   summary 가 모두 이 식 하나를 본다.
        if (srvIsNonPayableZero(
          data.status as string | undefined,
          data.finalWage as number | undefined
        )) {
          blocked[id] = XFER_NOT_PAYABLE;
          skipped.push(id);
          continue;
        }

        // [PAY-08] 중간정산 APPROVED lock — 일반 이체 차단 (ISR 컬렉션 조회 없이 필드 체크)
        if (data.activeInterimSettlementId) {
          blocked[id] = XFER_SETTLEMENT_LOCKED;
          lockedSkipped.push(id);
          skipped.push(id);
          continue;
        }

        // confirmed 상태만 transferred로 전환 가능
        if (ws !== "confirmed") {
          blocked[id] = XFER_NOT_CONFIRMED;
          skipped.push(id);
          continue;
        }

        // [PII-DOC-R0.2] 지급 계좌 스냅샷이 있어야 이체한다 — legacy도 예외가 아니다.
        //
        //   여기 있던 legacy 분기는 "V3 전환 후 별도 처리 예정"이라는 주석과
        //   함께 그냥 통과시키고 있었다. 그 결과 Excel이 제외한 건을 이 CF가
        //   이체완료로 바꿀 수 있었다. 같은 급여 건에 두 개의 답이 있었다는 뜻이다.
        //
        //   이미 transferred인 과거 legacy 기록은 위에서 멱등 통과하므로
        //   이 판정에 닿지 않는다. 소급 차단하지 않는다.
        const blockReason = srvWageAccountBlockReason(data);
        if (blockReason) {
          console.error(
            `[markTransferredBatch] 이체 불가 ${id}: ${blockReason}`);
          blocked[id] = blockReason;
          skipped.push(id);
          continue;
        }

        // [PII-DOC-R1.6 §16] 확정 이후 계좌가 바뀌었는지 지금 본다.
        //   9/10에 A 계좌로 확정하고 9/12에 B로 바꾼 뒤 9/13에 이체하면,
        //   스냅샷은 여전히 A다. 4필드는 완전하므로 위 판정은 통과한다.
        //   그 상태로 보내면 근로자가 더는 쓰지 않는 계좌로 돈이 간다.
        const staleReason = srvWageSnapshotStaleReason(
          data, xferUserById.get(data.userId as string));
        if (staleReason) {
          console.error(
            `[markTransferredBatch] 이체 불가 ${id}: ${staleReason}`);
          blocked[id] = staleReason;
          skipped.push(id);
          continue;
        }

        const updateData: Record<string, unknown> = {
          wageStatus: "transferred",
          transferDate: now,
          transferredBy: callerUid,
          updatedAt: now,
          // 재이체 시 이전 취소 메타데이터 제거
          cancelNote: admin.firestore.FieldValue.delete(),
          cancelledTransferAt: admin.firestore.FieldValue.delete(),
          cancelledTransferBy: admin.firestore.FieldValue.delete(),
        };
        if (transferNote && transferNote.trim().length > 0) {
          updateData.transferNote = transferNote.trim();
        }

        tx.update(snap.ref, updateData);
        // [R5-H] 재이체는 위에서 취소 메타데이터를 지운다. 그 흔적이 사라져도
        //   사건은 남는다 — 이체·취소·재이체가 순서대로 쌓인다.
        srvWriteMoneyAudit(tx, snap.ref, {
          eventType: "TRANSFERRED",
          businessId,
          workerId: (data.userId as string | undefined) ?? "",
          actorUid: callerUid,
          beforeWageStatus: (data.wageStatus as string | undefined) ?? null,
          afterWageStatus: "transferred",
          afterFinalWage: (data.finalWage as number | undefined) ?? null,
          reason: transferNote && transferNote.trim().length > 0 ?
            transferNote.trim() : null,
        });
        processedAttendanceIds.add(id); // 실제 전환된 ID 기록
        if (data.userId && typeof data.userId === "string") {
          validWorkerUserIds.add(data.userId); // [MT-2] 소속 근로자 userId 수집
        }
        processed++;
      }
    });

    // 알림 발송 — 실패해도 메인 처리는 성공 유지
    // [MEDIUM-3] attendanceId 제공 시 실제 처리된 건만 발송, 미제공 시 전체 발송(하위호환)
    // [BUG-1] notifications 크기 검증은 트랜잭션 이전으로 이동 완료 (12131 근방)
    if (notifications && notifications.length > 0) {
      // [판정293 · impl_32 §5] 같은 근태의 알림은 1건(첫 항목) — attendanceId 없는 구 앱 항목은 판정 근거가 없어 지금처럼 그대로.
      const notifiedAttendanceIds = new Set<string>();
      await Promise.allSettled(
        notifications
          .filter(n =>
            n.userId &&
            n.businessId === businessId &&
            validWorkerUserIds.has(n.userId) && // [MT-2] 소속 근로자만 알림 허용
            (!n.attendanceId || processedAttendanceIds.has(n.attendanceId))
          )
          .filter(n => {
            if (!n.attendanceId) return true;
            if (notifiedAttendanceIds.has(n.attendanceId)) return false;
            notifiedAttendanceIds.add(n.attendanceId);
            return true;
          })
          .map(n => {
            // [PAYROLL-V3-NAME · O1 · SERVER-MERGE-1 §3차] 이름을 모르면(빈 값·구 앱의 화면 대체 문구 '이름 없음'·uid) 호칭을 빼고 사건만 말한다.
            //   DEV 10-25 MarkTransferredBatch(lib 4f4d77e5) 변경을 옮겼다. 수신자·대상 근태·발송 조건은 그대로다.
            const rawName = typeof n.workerName === "string" ? n.workerName.trim() : "";
            const knownName = rawName && rawName !== "이름 없음" && rawName !== n.userId ? rawName : "";
            const body = knownName ?
              `${knownName}님의 ${n.businessName ?? ""} 급여가 이체됐어요. 내역은 앱에서 확인해 보세요.` :
              `${n.businessName ?? ""} 급여 이체가 등록됐어요. 내역은 앱에서 확인해 보세요.`;
            return srvPersistNotification(n.userId, {
              userId: n.userId,
              type: "wageTransferred",
              category: "personal", // [Phase 2] 근무자에게 발송 → personal
              title: "급여 이체 완료",
              body,
              isRead: false,
              data: {
                businessId: n.businessId,
                screen: "wageTransferred",
                ...(n.applicationId ? {applicationId: n.applicationId} : {}),
              },
              createdAt: admin.firestore.FieldValue.serverTimestamp(),
            });
          })
      );
    }

    // [PREDEVICE-TRANSFER-TRUTH] processed는 이번 호출에서 실제로 transferred가
    //   된 건수다. 이미 이체돼 있던 건은 alreadyTransferred로 따로 센다 —
    //   재시도가 새 이체처럼 보이지 않게.
    return {
      success: true,
      processed,
      alreadyTransferred,
      skipped,
      // [PII-DOC-R0.2] id만이 아니라 **왜**를 함께 돌려준다.
      blocked,
      // [PII-DOC-R1.6.1 §16] 그리고 **누가** 풀 수 있는지도.
      //   관리자가 못 푸는 문제에 관리자 버튼을 만들지 않기 위해서다.
      blockedActors: Object.fromEntries(Object.entries(blocked).map(
        ([id, code]) => [id, srvPayrollActorForBlock(code as string)])),
      lockedBySettlement: lockedSkipped,
    };
  }
);

// ─── callableCancelTransfer ───────────────────────────────────────────────────
// 이체완료(transferred) → 확정(confirmed) 역전환
// - BUSINESS_ADMIN: 무조건 허용
// - SUB_ADMIN: businesses/{businessId}/members/{uid}.permissions.canCancelTransfer 검증
// - Firestore rules에서 클라이언트 직접 역전환 전면 차단 → Admin SDK CF 경유만 가능
export const callableCancelTransfer = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);

    const {businessId, attendanceId, cancelNote} = request.data as {
      businessId: string;
      attendanceId: string;
      cancelNote: string;
    };

    if (!businessId || typeof businessId !== "string") {
      throw new HttpsError("invalid-argument", "businessId가 필요합니다.");
    }
    if (!attendanceId || typeof attendanceId !== "string") {
      throw new HttpsError("invalid-argument", "attendanceId가 필요합니다.");
    }
    if (!cancelNote || cancelNote.trim().length === 0) {
      throw new HttpsError("invalid-argument", "취소 사유를 입력해주세요.");
    }
    if (cancelNote.trim().length > 200) {
      throw new HttpsError("invalid-argument", "취소 사유는 200자 이내여야 합니다.");
    }

    // SUB_ADMIN: canManageWage AND canCancelTransfer 두 권한 모두 필요 (canonical policy · J02)
    //   [PERM-CANCEL-01] canManageWage 선행 — 이체 관리 권한 없으면 취소도 불가. 소유자·adminIds 는 관계 규칙.
    await authorizeBusiness(callerUid, businessId, {perm: ["canManageWage", "canCancelTransfer"]});

    const now = admin.firestore.FieldValue.serverTimestamp();

    await db.runTransaction(async (tx) => {
      const snap = await tx.get(db.collection("attendance").doc(attendanceId));
      if (!snap.exists) {
        throw new HttpsError("not-found", "출근기록을 찾을 수 없습니다.");
      }
      const data = snap.data()!;
      if (data.businessId !== businessId) {
        throw new HttpsError("permission-denied", "해당 사업장의 출근기록이 아닙니다.");
      }
      // [PAY-08] 중간정산 처리된 이체는 개별 취소 불가 (reversal inconsistency 방지)
      if (data.interimSettlementRequestId) {
        throw new HttpsError(
          "failed-precondition",
          "중간정산으로 처리된 급여는 개별 이체 완료 취소를 할 수 없습니다."
        );
      }
      if (data.wageStatus !== "transferred") {
        throw new HttpsError(
          "failed-precondition",
          `이체완료 상태가 아닙니다. (현재: ${data.wageStatus ?? "unknown"})`
        );
      }
      tx.update(snap.ref, {
        wageStatus: "confirmed",
        cancelledTransferAt: now,
        cancelledTransferBy: callerUid,
        cancelNote: cancelNote.trim(),
        transferDate: admin.firestore.FieldValue.delete(),
        transferredBy: admin.firestore.FieldValue.delete(),
        transferNote: admin.firestore.FieldValue.delete(),
        updatedAt: now,
      });
      // [R5-H] 위에서 transferDate·transferredBy 를 지운다. 누가 언제 보냈다가
      //   누가 언제 되돌렸는지는 여기 남는다.
      srvWriteMoneyAudit(tx, snap.ref, {
        eventType: "TRANSFER_CANCELED",
        businessId,
        workerId: (data.userId as string | undefined) ?? "",
        actorUid: callerUid,
        beforeWageStatus: "transferred",
        afterWageStatus: "confirmed",
        beforeFinalWage: (data.finalWage as number | undefined) ?? null,
        reason: cancelNote.trim(),
      });
    });

    // notTransferredCount 갱신은 onAttendanceWageChanged 트리거가 전담
    // (transferred→confirmed 전환 감지 → +1) — 여기서 직접 갱신 시 이중 증가
    return {success: true};
  }
);

// ─── callableRepairPayrollSummaries ──────────────────────────────────────────
// payroll_summaries 문서 재생성 — onAttendanceWageChanged 트리거 누락 시 복구
// [BUG-FIX-IDEMPOTENCY] event.id 공유로 인한 트리거 skip 사례 복구용
// Input : { businessId, yearMonth } (예: "2026-07")
// Output: { totalPayout, confirmedCount, workerCount }
export const callableRepairPayrollSummaries = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {businessId, yearMonth} = request.data as {businessId: string; yearMonth: string};
    // [J09] 실제 달(01–12)만 — 13월·00월은 쓰기 전에 거절한다.
    if (!businessId || typeof yearMonth !== "string" || parseKstMonthKey(yearMonth) === null) {
      throw new HttpsError("invalid-argument", "businessId와 yearMonth(YYYY-MM)가 필요합니다.");
    }
    // [R5-D1] 급여 projection 을 다시 쓰는 일이다 — 사업장 소속만으로는 부족하다.
    await srvAssertWageAuthority(callerUid, businessId);

    // 해당 월 확정 근태 전체 조회 — 페이지네이션으로 건수 제한 없음
    const baseQuery = db.collection("attendance")
      .where("businessId", "==", businessId)
      .where("yearMonth", "==", yearMonth)
      .where("wageStatus", "in", ["confirmed", "transferred"])
      .orderBy(admin.firestore.FieldPath.documentId())
      .limit(500);

    const allDocs: FirebaseFirestore.QueryDocumentSnapshot[] = [];
    let lastDoc: FirebaseFirestore.QueryDocumentSnapshot | undefined;
    while (true) {
      const q = lastDoc ? baseQuery.startAfter(lastDoc) : baseQuery;
      const page = await q.get();
      allDocs.push(...page.docs);
      if (page.size < 500) break;
      lastDoc = page.docs[page.size - 1];
    }

    // [.6-P1] 트리거와 **같은 식**으로 제외한다. 예전에는 금액을 보지 않고
    //   노쇼·결근을 모두 뺐다 — 노쇼인데 금액이 남은 비정상 기록이 재집계
    //   한 번으로 조용히 사라졌다. 비정상은 보이게 둔다.
    const docs = allDocs.filter(d => !srvIsNonPayableZero(
      d.data().status as string | undefined,
      d.data().finalWage as number | undefined
    ));

    // userId별 집계
    // [LABOR1 · 공용] 세전 = shared.srvSettledGrossOf(트리거와 같은 함수 하나). 모름은 건수로 남긴다.
    const byWorker: Record<string, {
      name: string; totalPayout: number; workDays: number; totalGross: number; grossMissingCount: number;
    }> = {};
    let totalGross = 0; let grossMissingCount = 0;
    for (const d of docs) {
      const data = d.data();
      const uid = data.userId as string | undefined;
      if (!uid) continue;
      const wage = (data.finalWage as number | undefined) ?? 0;
      if (!byWorker[uid]) byWorker[uid] = {name: "", totalPayout: 0, workDays: 0, totalGross: 0, grossMissingCount: 0};
      byWorker[uid].totalPayout += wage;
      byWorker[uid].workDays += 1;
      // root 세전도 totalPayout 과 같은 모집단(userId 있는 행 = byWorker 합)으로 센다.
      const g = srvSettledGrossOf(data);
      if (g === null) {
        byWorker[uid].grossMissingCount += 1; grossMissingCount += 1;
      } else {
        byWorker[uid].totalGross += g; totalGross += g;
      }
    }

    // 근무자 이름 보완 (최대 20명 병렬)
    const uids = Object.keys(byWorker);
    await Promise.all(uids.map(async (uid) => {
      try {
        const u = await db.collection("users").doc(uid).get();
        byWorker[uid].name = (u.data()?.name as string) ?? "";
      } catch { /* 이름 없어도 집계는 유지 */ }
    }));

    const totalPayout = uids.reduce((s, uid) => s + byWorker[uid].totalPayout, 0);
    const confirmedCount = docs.length;
    const workerCount = uids.length;
    // [F-03] notTransferredCount 재계산 — repair 전 스테일 값이 남지 않도록
    const notTransferredCount = docs.filter(d => (d.data().wageStatus as string) === "confirmed").length;
    const summaryId = `${businessId}_${yearMonth}`;
    const [year, monthStr] = yearMonth.split("-");
    const now = Timestamp.now();

    const summaryRef = db.collection("payroll_summaries").doc(summaryId);
    await db.runTransaction(async (tx) => {
      tx.set(summaryRef, {
        businessId,
        yearMonth,
        year: parseInt(year, 10),
        month: parseInt(monthStr, 10),
        totalPayout,
        confirmedCount,
        notTransferredCount,
        workerCount,
        totalGross,
        grossMissingCount,
        updatedAt: now,
        repairedAt: now,
      }, {merge: true});
      for (const uid of uids) {
        const w = byWorker[uid];
        tx.set(summaryRef.collection("workers").doc(uid), {
          name: w.name,
          totalPayout: w.totalPayout,
          workDays: w.workDays,
          totalGross: w.totalGross,
          grossMissingCount: w.grossMissingCount,
          updatedAt: now,
        });
      }
    });

    console.log(`✅ [repairPayroll] ${summaryId} 재생성 완료 — ${workerCount}명 / ${totalPayout}원`);
    return {totalPayout, confirmedCount, workerCount};
  }
);

// ─── callableGetPayrollSummaries ──────────────────────────────────────────────
// payroll_summaries 조회 — Admin SDK server-side 권한 검증
// [RULE-FIX-CF 2026-07-13] payroll_summaries list 규칙 우회 근본 해결
// Input : businessId (필수), year? (선택 — 미지정 시 전체 연도)
// Output: { items: [{id: string, ...summaryFields}] }
export const callableGetPayrollSummaries = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  srvHandleGetPayrollSummaries
);

// ─── callableGetPaymentChangeRequests ────────────────────────────────────────
// 임금 변경 요청 목록 조회 — Admin SDK server-side 권한 검증
// [RULE-FIX-CF 2026-07-13] payment_change_requests admin list 규칙 근본 해결
// Input : businessId (필수), status? (기본 "PENDING"), limit? (기본 1000, 최대 2000)
// Output: { items: [{id: string, ...fields}] }
export const callableGetPaymentChangeRequests = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {businessId, status, limit: rawLimit} =
      (request.data ?? {}) as {
        businessId?: string;
        status?: string;
        limit?: number;
      };

    if (!businessId || typeof businessId !== "string" || businessId.trim().length === 0) {
      throw new HttpsError("invalid-argument", "businessId가 필요합니다.");
    }

    // [R5-D2] 이 목록의 행동 주인은 승인·거절이고 그 둘이 canManageWage 를
    //   요구한다. 목록을 읽는 자격을 그보다 낮게 두지 않는다.
    await srvAssertWageAuthority(callerUid, businessId);

    const VALID_PAYMENT_STATUSES = ["PENDING", "APPROVED", "REJECTED", "CANCELED"];
    const targetStatus = (typeof status === "string" && VALID_PAYMENT_STATUSES.includes(status)) ? status : "PENDING";
    const cap = Math.min(
      typeof rawLimit === "number" && rawLimit > 0 ? rawLimit : 1000,
      2000
    );

    const snap = await db
      .collection("payment_change_requests")
      .where("businessId", "==", businessId)
      .where("status", "==", targetStatus)
      .orderBy("createdAt", "desc")
      .limit(cap)
      .get();

    const items = snap.docs.map(d => ({id: d.id, ...serializeFirestoreData(d.data())}));
    return {items};
  }
);

// ─── callableApprovePaymentChangeRequest ─────────────────────────────────────
// 지급방식 변경요청 승인 — CF 권한 검증 (canManageWage 포함)
// [5C.1-PCR-02] GAP-PCR-01 수정 — 기존 클라이언트 직접 write에서 CF로 이동
// Input : businessId, requestId
// Output: { success: true }
export const callableApprovePaymentChangeRequest = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);

    const {businessId, requestId} = request.data as {businessId?: string; requestId?: string};
    if (!businessId || !requestId) throw new HttpsError("invalid-argument", "businessId, requestId 필수입니다.");

    // [PERM] assertBizAdmin 검증 + canManageWage SubAdmin 검증
    await authorizeBusiness(callerUid, businessId, {perm: "canManageWage"});

    const now = admin.firestore.FieldValue.serverTimestamp();

    await db.runTransaction(async (tx) => {
      const reqRef = db.collection("payment_change_requests").doc(requestId);
      const reqSnap = await tx.get(reqRef);
      if (!reqSnap.exists) throw new HttpsError("not-found", "변경요청을 찾을 수 없습니다.");
      const reqData = reqSnap.data()!;
      if (reqData.businessId !== businessId) throw new HttpsError("permission-denied", "사업장이 일치하지 않습니다.");
      if (reqData.status !== "PENDING") {
        throw new HttpsError("failed-precondition", `이미 처리된 요청입니다. 현재 상태: ${reqData.status as string}`);
      }
      // [R6.4] APPROVED 는 곧 효력이다 — 효력을 만들 수 없는 요청은 승인하지 않는다.
      //   승인해 놓고 resolver 가 읽지 못해 아무 일도 안 일어나는 상태를 막는다.
      if (typeof reqData.applicationId !== "string" ||
          reqData.applicationId.length === 0) {
        throw new HttpsError(
          "failed-precondition",
          "변경 요청에 대상 근무 정보가 없어 승인할 수 없습니다.");
      }
      // 형식(YYYY-MM-DD)과 없는 날짜를 함께 거절한다 — srvIsRealCalendarDate 가 같은 정규식을 먼저 본다.
      if (typeof reqData.effectiveFrom !== "string" ||
          !srvIsRealCalendarDate(reqData.effectiveFrom)) {
        throw new HttpsError(
          "failed-precondition",
          "변경 요청의 효력 시작일이 올바르지 않아 승인할 수 없습니다.");
      }
      srvAssertPayScheduleValid([{
        payScheduleType: reqData.requestedPayScheduleType,
        payScheduleDay: reqData.requestedPayScheduleDay,
      }], {require: true});
      // [F296-56b CH5] 대상 지원서가 **이 사업장 · 이 요청 근로자**의 것인지 같은 거래에서 대조한다.
      //   예전: 요청 businessId·상태만 봐서, 다른 사업장 관리자가 남의 지원서 id 로 만든 요청을 자기 사업장에서 승인하면
      //   효력 해석이 그 지원서의 지급일정을 바꿨다.
      await srvAssertPaymentChangeRelationInTx(tx, reqData, businessId);
      tx.update(reqRef, {
        status: "APPROVED",
        processedBy: callerUid,
        processedAt: now,
        updatedAt: now,
      });
    });

    return {success: true};
  }
);

// ─── callableRejectPaymentChangeRequest ──────────────────────────────────────
// 지급방식 변경요청 거절 — CF 권한 검증 (canManageWage 포함)
// [5C.1-PCR-03] GAP-PCR-01 수정 — 기존 클라이언트 직접 write에서 CF로 이동
// Input : businessId, requestId, rejectReason?
// Output: { success: true }
export const callableRejectPaymentChangeRequest = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);

    const {businessId, requestId, rejectReason} = request.data as {
      businessId?: string;
      requestId?: string;
      rejectReason?: string;
    };
    if (!businessId || !requestId) throw new HttpsError("invalid-argument", "businessId, requestId 필수입니다.");

    // [PERM] assertBizAdmin 검증 + canManageWage SubAdmin 검증
    await authorizeBusiness(callerUid, businessId, {perm: "canManageWage"});

    const now = admin.firestore.FieldValue.serverTimestamp();

    await db.runTransaction(async (tx) => {
      const reqRef = db.collection("payment_change_requests").doc(requestId);
      const reqSnap = await tx.get(reqRef);
      if (!reqSnap.exists) throw new HttpsError("not-found", "변경요청을 찾을 수 없습니다.");
      const reqData = reqSnap.data()!;
      if (reqData.businessId !== businessId) throw new HttpsError("permission-denied", "사업장이 일치하지 않습니다.");
      if (reqData.status !== "PENDING") {
        throw new HttpsError("failed-precondition", `이미 처리된 요청입니다. 현재 상태: ${reqData.status as string}`);
      }
      // [F296-56b · 판정297] 거절도 같은 대조 — 어긋난 기존 문서는 처리하지 않고 보류(확인 필요 코드).
      await srvAssertPaymentChangeRelationInTx(tx, reqData, businessId);
      tx.update(reqRef, {
        status: "REJECTED",
        processedBy: callerUid,
        processedAt: now,
        rejectReason: rejectReason ?? null,
        updatedAt: now,
      });
    });

    return {success: true};
  }
);
