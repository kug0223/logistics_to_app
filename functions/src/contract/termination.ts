// contract/termination.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {HttpsError} from "firebase-functions/v2/https";
import {Timestamp} from "firebase-admin/firestore";
import * as admin from "firebase-admin";
import {resignDerived} from "../resign_agg";
import {SRV_TERMINATION_DERIVED_RESET, terminationAutoApproveAtSeconds} from "../termination_agg";
import {
  getSubAdminsWithPermission,
  authorizeBusiness,
  requireAuth,
} from "../common/guard";
import {onCall} from "../common/callable";
import {ID_CARD_ACCESS_WINDOW_MS} from "../common/consent";
import {SRV_RESIGN_DERIVED_RESET} from "../common/contract";
import {srvQueryAllDocs} from "../common/errors";
import {db} from "../common/firebase";
import {NOTIF_JOB_COL, srvNotificationJobDoc} from "../common/notify";
import {CONFIRMED_STATUSES} from "../common/statuses";
import {kstWall} from "../common/kst";

// [EXIT-MUTEX] 종료 절차가 **살아 있는** 상태.
//   하나의 지원서에 퇴사와 해지가 동시에 이 상태로 있으면, 같은 관계의
//   종료일에 두 개의 답이 생긴다. REJECTED/CANCELED/null 은 끝난 절차이므로
//   재요청을 영구히 막지 않는다.
const EXIT_CONFLICT_STATUSES = ["PENDING", "APPROVED", "AUTO_APPROVED"];

// [EXIT-DECISION-LOG] 퇴사·해지 결정 행위의 서버 전용 추가 기록 — 상태 변경과 같은 트랜잭션에서 쓴다(규칙상 CF 전용).
//   문서 id = {지원서}__{RESIGN|TERMINATION}__{주기}__{행위}. 트랜잭션 재시도는 같은 문서를 같은 내용으로 다시 쓸 뿐이고,
//   같은 주기의 같은 행위는 상태 전이 가드(PENDING 확인)가 두 번 허용하지 않는다 → 같은 결정이 두 번 기록되지 않는다.
//   주기는 요청마다 1 늘어난다 — '거절 → 재요청 → 승인'에서도 앞선 결정이 남는다. 이 기록 도입 전 요청은 주기 0.
//   [.11 WORKTREE-PARITY 2026-10-27] live(masterScheduler 00146)에 있던 것을 작업트리로 옮겼다 — 작업트리에서 배포해도 빠지지 않게.
function srvExitDecisionCycle(
  app: FirebaseFirestore.DocumentData | undefined, kind: "RESIGN" | "TERMINATION", action: string
): number {
  const cur = Number((app ?? {})[kind === "RESIGN" ? "resignDecisionCycle" : "terminationDecisionCycle"] ?? 0);
  return action === "REQUEST" ? cur + 1 : cur;
}
function srvExitDecisionLogInTx(
  tx: FirebaseFirestore.Transaction, applicationId: string, app: FirebaseFirestore.DocumentData | undefined,
  kind: "RESIGN" | "TERMINATION", action: string,
  actor: {type: string; uid: string | null; job?: string}, changes: Record<string, unknown>, reason?: string | null
): void {
  const a = app ?? {};
  const cycle = srvExitDecisionCycle(a, kind, action);
  tx.set(db.collection("exit_decision_log").doc(`${applicationId}__${kind}__${cycle}__${action}`), {
    applicationId, workerUid: a["uid"] ?? null, businessId: a["businessId"] ?? null, kind, cycle, action, actor,
    reason: reason ?? null,
    before: {status: a["status"] ?? null, resignStatus: a["resignStatus"] ?? null, resignRequestDate: a["resignRequestDate"] ?? null,
      resignRequestedAt: a["resignRequestedAt"] ?? null, terminationStatus: a["terminationStatus"] ?? null,
      terminationEffectiveDate: a["terminationEffectiveDate"] ?? null, actualResignDate: a["actualResignDate"] ?? null},
    changes, at: admin.firestore.FieldValue.serverTimestamp(),
  });
}
// [BL284-01 · 판정288 A안] 서버 전용 파생 필드 — 요청 거래가 접수시각 r 과 효력일에서 같은 거래에 저장한다.
//   비소급 resignAutoApproveAt = ceilKSTMidnight(r + 72h)(정각이면 유지) · 소급 null. 클라이언트 쓰기 0(rules).
function srvResignDerivedFields(
  effectiveDate: Timestamp, requestedAt: Timestamp
): {resignRetroRequest: boolean; resignAutoApproveAt: Timestamp | null} {
  const d = resignDerived(effectiveDate, requestedAt);
  return {
    resignRetroRequest: d.retro,
    resignAutoApproveAt: d.autoAtSeconds === null ? null : Timestamp.fromMillis(d.autoAtSeconds * 1000),
  };
}

// [PII-B4-R1] ensureIdCardGrantForConfirmedApplication 제거.
//
//   확정 이벤트가 신분증 열람 권한을 만들던 helper다. 확정은 근무 약속이고,
//   신분증 원본이 필요한 목적은 세무 identity 대조 하나뿐이라는 것이
//   PII-B4-R0에서 확인됐다. 그 목적은 이제 관리자가 명시적으로 요청할 때
//   callableGetTaxIdentityIdCardUrl 이 현재 문서 버전에 묶어 연다.

/**
 * 조기 종료 확정 시 pre_consent auto-grant 만료를 단축한 값.
 *
 * 단축 방향만 허용한다 — 조기 종료를 근거로 접근을 늘리지 않는다.
 * 그래서 v1/v2 구분 없이 안전하게 적용할 수 있다.
 * 닫힌 grant(expired/revoked/rejected)와 수동 요청 grant는 건드리지 않는다.
 *
 * @param {FirebaseFirestore.DocumentSnapshot} grantSnap 대상 grant 스냅샷
 * @param {number} resignDateMs 확정된 종료일(ms)
 * @return {admin.firestore.Timestamp | null} 단축된 만료 시각.
 *   단축이 필요 없거나 대상이 아니면 null.
 */
function shortenedPreConsentExpiry(
  grantSnap: FirebaseFirestore.DocumentSnapshot,
  resignDateMs: number
): admin.firestore.Timestamp | null {
  const g = grantSnap.data();
  if (!g) return null;
  if (g.status !== "approved") return null;
  const src = g.grantSource as string | undefined;
  if (typeof src !== "string" || !src.startsWith("pre_consent")) return null;
  const existingMs =
    (g.expiresAt as admin.firestore.Timestamp | undefined)?.toMillis();
  if (existingMs === undefined) return null;
  const candidateMs = resignDateMs + ID_CARD_ACCESS_WINDOW_MS;
  if (candidateMs >= existingMs) return null; // 연장 금지
  return admin.firestore.Timestamp.fromMillis(candidateMs);
}

// ─── 6. callableRequestTermination ───────────────────────────────────────────
/**
 * [L57 r6 · 해지 계약 동기화 원자화] 해지 요청·취소·거절이 계약 문서 `terminationStatus` 를 맞추는 읽기 —
 *   지원서 전이와 **같은 거래** 안에서 읽고(쓰기 전), 호출부가 같은 거래에서 고친다.
 *
 *   예전: 지원서 전이를 커밋한 **뒤** 별도 쿼리 + batch 로 계약을 고쳤다(비원자).
 *     · batch 가 실패하면 지원서는 REJECTED/취소인데 계약은 PENDING 으로 남았다.
 *     · 요청 커밋과 그 계약 batch 사이에 거절이 끼면(거절의 복원 쿼리는 아직 PENDING 이 아닌 계약을 못 찾는다)
 *       뒤늦은 요청 batch 가 계약을 PENDING 으로 만들어 '지원서 REJECTED · 계약 PENDING' 이 영구히 남았다.
 *   쿼리 모양(applicationId 먼저 · 없으면 applicationIds 포함 · 사업장 · 5건 · 요청은 진행 중 계약만)은 예전 그대로.
 * @param {FirebaseFirestore.Transaction} tx 거래
 * @param {string} applicationId 지원서 id
 * @param {string} businessId 사업장 id
 * @param {"request" | "restore"} mode request = 진행 중 계약 · restore = terminationStatus PENDING 계약
 * @return {Promise<FirebaseFirestore.DocumentReference[]>} 고칠 계약 문서
 */
async function srvTerminationContractRefsInTx(
  tx: FirebaseFirestore.Transaction,
  applicationId: string,
  businessId: string,
  mode: "request" | "restore",
): Promise<FirebaseFirestore.DocumentReference[]> {
  const ACTIVE = ["pending_employer", "pending_worker", "active"];
  const q = (byIds: boolean) => {
    let x: FirebaseFirestore.Query = db.collection("employment_contracts");
    x = byIds ? x.where("applicationIds", "array-contains", applicationId) :
      x.where("applicationId", "==", applicationId);
    x = x.where("businessId", "==", businessId);
    if (mode === "restore") x = x.where("terminationStatus", "==", "PENDING");
    return x;
  };
  const pick = (docs: FirebaseFirestore.QueryDocumentSnapshot[]) =>
    mode === "request" ? docs.filter((d) => ACTIVE.includes(d.data().status as string)) : docs;
  // [server_298 · limit 2차] 예전 limit(5) 한 페이지 뒤 메모리 상태 필터 — 연장·재발급으로 계약이 5건을 넘으면 살아 있는 계약을
  //   놓쳐 종료 요청이 계약에 안 묶였다. 같은 거래에서 끝까지(200 초과 = 판정 불가 · 거절).
  const all = async (byIds: boolean) => {
    const r = await srvQueryAllDocs(q(byIds), 50, 200, (qq) => tx.get(qq));
    if (r.truncated) throw new HttpsError("failed-precondition", "연결된 계약이 너무 많아 처리할 수 없습니다. 관리자에게 문의해 주세요.",
      {code: "CONTRACT_SCAN_TRUNCATED"});
    return r.docs;
  };
  const first = pick(await all(false));
  if (first.length > 0) return first.map((d) => d.ref);
  return pick(await all(true)).map((d) => d.ref);
}

export const callableRequestTermination = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const data = request.data as Record<string, unknown>;
    const applicationId = data.applicationId as string | undefined;
    if (!applicationId || typeof applicationId !== "string") {
      throw new HttpsError("invalid-argument", "applicationId가 필요합니다.");
    }
    const reason = (data.reason as string | undefined) ?? null;
    // [F1] reason 길이 제한 — 과도한 텍스트 저장/알림 본문 초과 방지
    if (reason && reason.length > 500) throw new HttpsError("invalid-argument", "reason은 최대 500자까지 입력 가능합니다.");

    const appRef = db.collection("applications").doc(applicationId);
    const appSnap = await appRef.get();
    if (!appSnap.exists) throw new HttpsError("not-found", "지원서를 찾을 수 없습니다.");
    const appData = appSnap.data()!;
    // [SEC] appData에서만 businessId/uid 취득 — 클라이언트 override 차단 (타 사업장 해지 강제 방지)
    const bId = (appData.businessId as string | undefined) ?? "";
    const workerUid = (appData.uid as string | undefined) ?? "";

    if (!bId) throw new HttpsError("invalid-argument", "businessId가 필요합니다.");

    // [J02] 지원서 사업장과의 관계(소유자·adminIds·슈퍼관리자) 또는 하위 관리자(두 배정 필드 + 현재 멤버 행 +
    //   canManageWorkers) · 계정 상태. 대상 businessId 는 지원서에서만 온다(클라이언트 override 차단).
    const {bizData: termBizData} = await authorizeBusiness(callerUid, bId, {perm: "canManageWorkers"});
    if (!termBizData) throw new HttpsError("not-found", "사업장을 찾을 수 없습니다.");
    const businessName = (termBizData.name as string | undefined) ?? "";

    let terminationDate: admin.firestore.Timestamp;
    await db.runTransaction(async (tx) => {
      const snap = await tx.get(appRef);
      if (!snap.exists) throw new HttpsError("not-found", "지원서 없음");
      // [TERM-GUARD-FIX] null/"REJECTED" 외 상태에서 재요청 차단
      //   APPROVED/AUTO_APPROVED에서 재요청 허용 시 callableApproveTermination 재실행으로
      //   totalConfirmed 이중 감소 + revokeRefreshTokens 중복 호출 가능
      const currentTermStatus = snap.data()?.terminationStatus as string | null | undefined;
      if (currentTermStatus != null && currentTermStatus !== "REJECTED") {
        throw new HttpsError("failed-precondition", "이미 계약해지 요청이 진행 중이거나 처리된 근로자입니다.",
          {code: "TERMINATION_ALREADY_REQUESTED", terminationStatus: currentTermStatus});
      }
      // [12-06 같은 유형 점검] 승인(callableApproveTermination)과 같은 조건 — 확정 상태가 아닌 지원서에는 요청을 만들지 않는다
      //   (예전: 취소·대기 지원서에도 PENDING 이 생기고 근로자에게 알림이 갔지만 승인은 막혀 걸려 있었다).
      if (!CONFIRMED_STATUSES.includes((snap.data()?.status as string | undefined) ?? "")) {
        throw new HttpsError("failed-precondition", "확정된 근무에만 계약해지를 요청할 수 있습니다.",
          {code: "APPLICATION_NOT_ACTIVE", status: snap.data()?.status ?? null});
      }
      // [EXIT-MUTEX] 반대 방향도 같다 — 진행 중인 퇴사 요청이 있으면 해지 불가.
      //   근로자가 먼저 낸 퇴사 요청을 관리자 해지가 덮어쓰지 못하게 한다.
      if (EXIT_CONFLICT_STATUSES.includes(
        (snap.data()?.resignStatus as string | null) ?? "")) {
        throw new HttpsError(
          "failed-precondition",
          "근로자가 신청한 퇴사 요청이 진행 중입니다. 해당 요청을 먼저 처리해주세요."
        );
      }
      // [5B.3A.2-TERM-MUTEX] renewalDecision non-null 차단 — 갱신/종료 결정 중 termination 요청 불가
      // Rules FIX-D와 함께 양방향 mutual exclusion 보장 (transaction 재시도 시 재체크)
      const currentRenewalDecision = snap.data()?.renewalDecision as string | null | undefined;
      if (currentRenewalDecision != null) {
        throw new HttpsError("failed-precondition", "이미 계약 갱신/종료 결정이 처리된 근로자입니다.");
      }
      const workEndDate = snap.data()?.workEndDate as admin.firestore.Timestamp | undefined;
      if (workEndDate) {
        terminationDate = workEndDate;
      } else {
        const d = new Date();
        d.setDate(d.getDate() + 30);
        terminationDate = admin.firestore.Timestamp.fromDate(d);
      }
      // [B6 · 개념 지도 판정 §2] 이 attempt 의 서버 접수시각 r 을 한 번 취해 요청시각과 자동 승인 경계에 같이 쓴다
      //   (퇴사 BL284-01 과 같은 방식 · 재시도면 r 도 다시 취한다 — 저장되는 값은 마지막 성공 attempt 의 r 하나).
      //   terminationAutoApproveAt = ceilKSTMidnight(r + 72h) · 정각이면 그대로. 종료효력일과는 별개다.
      //   (예전 serverTimestamp() 커밋시각과 완전히 같다고 주장하지 않는다 · 커밋 감사시각은 결정로그 at 이 보존)
      const trRequestedAt = Timestamp.now();
      // [EXIT-DECISION-LOG] 요청마다 주기 +1 · 결정 이력(REQUEST). [3eaa · SERVER-MERGE-1 §3차] DEV 10-23 퇴사·해지 묶음(lib 09183bec) 변경을 옮겼다.
      const trUpd = {
        terminationStatus: "PENDING",
        terminationRequestedAt: trRequestedAt,
        terminationAutoApproveAt: Timestamp.fromMillis(terminationAutoApproveAtSeconds(trRequestedAt) * 1000),
        terminationReason: reason,
        terminationRequestedByUid: callerUid,
        terminationEffectiveDate: terminationDate,
        terminationDecisionCycle: srvExitDecisionCycle(snap.data(), "TERMINATION", "REQUEST"),
      };
      // [L57 r6] 진행 중 계약의 terminationStatus 도 같은 거래에서 PENDING 으로(읽기는 쓰기 전).
      const trContractRefs = await srvTerminationContractRefsInTx(tx, applicationId, bId, "request");
      tx.update(appRef, trUpd);
      srvExitDecisionLogInTx(tx, applicationId, snap.data(), "TERMINATION", "REQUEST", {type: "ADMIN", uid: callerUid}, trUpd, reason);
      for (const ref of trContractRefs) tx.update(ref, {terminationStatus: "PENDING"});
      // [L56 r4] 근무자 '계약해지 요청' 알림을 요청과 같은 거래의 작업으로(예전: 커밋 뒤 .catch 로 삼킴).
      if (workerUid) {
        const tdKST = kstWall(terminationDate!);
        const tdStr = `${tdKST.month}/${tdKST.day}`;
        const trJobRef = db.collection(NOTIF_JOB_COL).doc();
        tx.create(trJobRef, srvNotificationJobDoc("direct", {
          sourceKind: "terminationRequested",
          sourceId: applicationId,
          recipientUid: workerUid,
          notificationId: `terminationRequested_${applicationId}_${trJobRef.id}`,
          payload: {
            type: "terminationRequested",
            category: "personal", // [Phase 2] 근무자에게 발송 → personal
            userId: workerUid,
            title: "계약해지 요청",
            body: `${businessName}에서 계약해지를 요청했습니다.\n해지 예정일: ${tdStr}`,
            data: {applicationId, businessId: bId, action: "terminationDetail"},
            isRead: false,
            createdAt: admin.firestore.FieldValue.serverTimestamp(),
          },
        }));
      }
    });

    // [L57 r6] 계약 terminationStatus 는 위 거래가 같이 고쳤다 — 커밋 뒤 별도 batch 0.

    // [L56 r4] 근무자 알림은 위 거래의 작업이 만든다 — 커밋 뒤 알림 쓰기 0.

    return {success: true};
  }
);

// ─── 7. callableCancelTermination ────────────────────────────────────────────
export const callableCancelTermination = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const data = request.data as Record<string, unknown>;
    const applicationId = data.applicationId as string | undefined;
    if (!applicationId || typeof applicationId !== "string") {
      throw new HttpsError("invalid-argument", "applicationId가 필요합니다.");
    }

    // 트랜잭션 전 프리리드 — businessId 확보 후 권한 체크
    const appRef = db.collection("applications").doc(applicationId);
    const preSnap = await appRef.get();
    if (!preSnap.exists) throw new HttpsError("not-found", "지원서를 찾을 수 없습니다.");
    const bId = (preSnap.data()?.businessId as string | undefined) ?? "";
    if (!bId) throw new HttpsError("invalid-argument", "지원서에 businessId가 없습니다.");

    // 권한 체크 (트랜잭션 전)
    // 하위 관리자는 canManageWorkers — 소유자·adminIds·슈퍼관리자는 플래그 없이.
    await authorizeBusiness(callerUid, bId, {perm: "canManageWorkers"});

    await db.runTransaction(async (tx) => {
      const snap = await tx.get(appRef);
      if (!snap.exists) throw new HttpsError("not-found", "지원서를 찾을 수 없습니다.");
      if (snap.data()?.terminationStatus !== "PENDING") {
        throw new HttpsError(
          "failed-precondition",
          `취소 불가 — 현재 계약해지 상태: ${snap.data()?.terminationStatus}`
        );
      }
      const tcUpd = {
        terminationStatus: null,
        terminationRequestedAt: null,
        terminationReason: null,
        terminationRequestedByUid: null,
        terminationEffectiveDate: null,
        ...SRV_TERMINATION_DERIVED_RESET, // [B6] 요청이 없어지면 자동 승인 경계도 없다
      };
      // [L57 r6] 계약 terminationStatus PENDING → null 도 같은 거래에서(읽기는 쓰기 전).
      const tcContractRefs = await srvTerminationContractRefsInTx(tx, applicationId, bId, "restore");
      tx.update(snap.ref, tcUpd);
      srvExitDecisionLogInTx(tx, applicationId, snap.data(), "TERMINATION", "CANCEL", {type: "ADMIN", uid: callerUid}, tcUpd);
      for (const ref of tcContractRefs) tx.update(ref, {terminationStatus: null});
    });

    // [L57 r6] 계약 terminationStatus 복원은 위 거래가 같이 했다 — 커밋 뒤 별도 batch 0.

    return {success: true};
  }
);

// ─── 8. callableApproveTermination ───────────────────────────────────────────
export const callableApproveTermination = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {applicationId} = request.data as {applicationId: string};
    if (!applicationId) throw new HttpsError("invalid-argument", "applicationId 필수");

    const appRef = db.collection("applications").doc(applicationId);
    const preSnap = await appRef.get();
    if (!preSnap.exists) throw new HttpsError("not-found", "지원 정보를 찾을 수 없습니다.");
    const preData = preSnap.data()!;
    const businessId = preData.businessId as string;
    const workerUid = preData.uid as string;

    // 권한 확인: 근무자 본인(피해지 당사자) 또는 관리자
    const isWorker = callerUid === workerUid;
    if (!isWorker) {
      // [SUBADMIN-PERM-06] 서브어드민 canManageWorkers 세부 권한 검증
      await authorizeBusiness(callerUid, businessId, {perm: "canManageWorkers"});
    }

    // [DEFERRED-TERMINATION] 계약서 사전 조회 불필요 —
    //   CONTRACT_VOID_AT_EFFECTIVE_D1: processExitEffectiveTransition 이 담당한다.
    //   (callableApproveResignation 과 같은 구조다.)

    type TerminationResolved = {
      toId: string | null;
      slotId: string | null;
      uid: string;
      businessName: string;
      terminationEffectiveDate: admin.firestore.Timestamp | null;
      terminationRequestedByUid: string | null;
      originalStatus: string;
      wdId: string | null; // [GAP-TERMINATION-WDID-01 FIX]
      selectedWorkType: string | null; // [GAP-TERMINATION-WDID-01 FIX]
    };
    let resolvedData: TerminationResolved | null = null;
    let terminationAlreadyApproved = false; // [EXIT-IDEMPOTENT · SERVER-MERGE-1 §3차]

    await db.runTransaction(async (tx) => {
      // [VOID-01] read-before-write: 모든 read를 write 이전에 수행
      const snap = await tx.get(appRef);
      if (!snap.exists) throw new HttpsError("not-found", "지원서 없음");
      const d = snap.data()!;
      // [EXIT-IDEMPOTENT] 이미 승인(자동 승인 포함)된 해지의 재호출은 쓰기 없이 성공. [3eaa · SERVER-MERGE-1 §3차] DEV 10-23 퇴사·해지 묶음(lib 09183bec) 변경을 옮겼다.
      if (d.terminationStatus === "APPROVED" || d.terminationStatus === "AUTO_APPROVED") {
        terminationAlreadyApproved = true;
        return;
      }
      if (d.terminationStatus !== "PENDING") {
        throw new HttpsError(
          "failed-precondition",
          `수락 불가 — 현재 계약해지 상태: ${d.terminationStatus}`
        );
      }
      // [BUG-4 수정 2026-07-14] 해지 요청자 자기승인 차단
      // 관리자가 termination 요청(terminationRequestedByUid=A) 후 즉시 approve(callerUid=A) 가능했음
      // D+3 유예 기간 설계 의도 및 근로자 응답 기회 무력화 방지
      // isWorker=true(근로자 본인의 수락)는 예외 — 피해지 당사자의 정상 승낙
      if (!isWorker) {
        const requestedBy = d.terminationRequestedByUid as string | null | undefined;
        if (requestedBy && requestedBy === callerUid) {
          throw new HttpsError(
            "permission-denied",
            "해지 요청자는 직접 승인할 수 없습니다. 근로자 동의 또는 다른 관리자가 처리해야 합니다."
          );
        }
      }
      // [EXIT-CANCELED-GUARD · SERVER-MERGE-1 §3차] 확정 상태가 아닌(취소된) 지원서의 해지는 승인하지 않는다.
      if (!CONFIRMED_STATUSES.includes(d.status as string)) {
        throw new HttpsError("failed-precondition", "확정 상태가 아닌 지원서는 계약해지를 승인할 수 없습니다.",
          {code: "APPLICATION_NOT_ACTIVE", status: d.status ?? null});
      }

      // [DS-08B.4] 신분증 접근 창 단축 — read-before-write 구간에서 읽는다.
      const termGrantRef = db
        .collection("idCardAccessRequests").doc(`auto_${applicationId}`);
      const termGrantSnap = await tx.get(termGrantRef);

      const terminationEffectiveDate =
        (d.terminationEffectiveDate as admin.firestore.Timestamp | null) ?? null;
      // [MISSING-D-FAIL-CLOSED] 종료일을 모르면 승인하지 않는다.
      //
      //   여기에는 `terminationEffectiveDate ?? serverTimestamp()` 가 있었다.
      //   D 가 없으면 **승인을 누른 순간**이 마지막 근무일이 됐다 — 모르는 값을
      //   그럴듯한 정상값으로 바꾼 것이다. UNKNOWN ≠ 추론된 정상값.
      //
      //   D 를 정하는 writer 는 요청 경로(callableRequestTermination)다.
      //   승인은 이미 저장된 D 에 **응답**하는 writer지 날짜를 만드는 writer 가
      //   아니다. 자동 승인 경로도 같은 이유로 이미 보류한다 — 응답 방식만
      //   다르고 날짜를 추론하지 않는 정책은 같다.
      //
      //   과거 malformed 문서(PENDING 인데 D 없음)도 여기서 조용히 고치지
      //   않는다. 승인이 실패해야 데이터 문제가 드러난다.
      if (!terminationEffectiveDate) {
        console.error(
          "[approveTermination] terminationEffectiveDate 없음 — 승인 거부: " +
          `app=${applicationId} biz=${businessId}`);
        throw new HttpsError(
          "failed-precondition",
          "계약해지 예정일이 없어 승인할 수 없습니다. " +
          "해지 요청을 다시 등록해주세요."
        );
      }
      resolvedData = {
        toId: (d.toId as string | null) ?? null,
        slotId: (d.slotId as string | null) ?? null,
        uid: d.uid as string,
        businessName: (d.businessName as string) ?? "",
        terminationEffectiveDate,
        terminationRequestedByUid:
          (d.terminationRequestedByUid as string | null) ?? null,
        originalStatus: d.status as string,
        wdId: (d.wdId as string | null) ?? null, // [GAP-TERMINATION-WDID-01 FIX]
        selectedWorkType: (d.selectedWorkType as string | null) ?? null, // [GAP-TERMINATION-WDID-01 FIX]
      };
      // [DEFERRED-TERMINATION] 승인은 **결정**이다. 효력이 아니다.
      //
      //   예전에는 미래 효력일 D 를 적으면서 같은 트랜잭션에서 status 를
      //   CANCELED 로 바꾸고 정원을 줄이고 계약서를 void 했다. 그래서 canonical
      //   worker-day 는 D 까지 ELIGIBLE 이라고 말하는데 좌석·달력·고정근무자는
      //   승인 즉시 끝났다고 말했다. 같은 관계에 두 개의 진실이 있었다.
      //
      //   APPROVED ≠ EFFECTIVE. status·정원·계약서·토큰은 전부 D+1 효력 전환
      //   (processExitEffectiveTransition) 소유다. 여기서는 종료일만 확정한다.
      const taUpd = {
        terminationStatus: "APPROVED",
        terminationRespondedAt: admin.firestore.FieldValue.serverTimestamp(),
        terminationApprovedBy: callerUid,
        actualResignDate: terminationEffectiveDate,
        ...SRV_TERMINATION_DERIVED_RESET, // [B6] 결정됐으면 자동 승인 경계는 현재 요청에 묶이지 않는다
      };
      tx.update(appRef, taUpd);
      srvExitDecisionLogInTx(tx, applicationId, d, "TERMINATION", "APPROVE", {type: isWorker ? "WORKER" : "ADMIN", uid: callerUid}, taUpd);
      // [DS-08B.4] 해지 효력일 기준으로 신분증 접근 창 단축 (동일 TX).
      //   위 fail-closed guard 를 지난 이상 D 는 반드시 있다 — 근사치를
      //   쓰던 fallback 도 함께 없앴다.
      const termResignMs = terminationEffectiveDate.toMillis();
      const termShortened = shortenedPreConsentExpiry(
        termGrantSnap, termResignMs);
      if (termShortened) {
        tx.update(termGrantRef, {expiresAt: termShortened});
      }
      // [DEFERRED-TERMINATION] 계약서 void·정원 감소는 여기서 하지 않는다.
      //   D 까지는 근무 관계가 살아 있어야 하므로 좌석도 계약서도 그대로 둔다.
      //   D+1 processExitEffectiveTransition 이 정확히 한 번 처리한다.

      // [L56 · 판정291 B5] 해지 완료 알림을 승인과 **같은 거래**의 작업으로 접수한다.
      //   예전: 커밋 뒤 `Promise.all(notifPromises).catch(...)` 를 await 없이 두고 바로 응답 — 함수 반환 뒤 실행이
      //   보장되지 않아 알림이 유실될 수 있었다(금지 패턴). 본문·deep link·[FCM-01] 수신자 분기는 그대로다.
      const taWorker = d.uid as string | undefined;
      const taRequester = (d.terminationRequestedByUid as string | null | undefined) ?? null;
      const taAdminRequested = !!taRequester && taRequester !== taWorker;
      const taDateStr = (() => {
        const dKST = kstWall(terminationEffectiveDate);
        return `${dKST.month}/${dKST.day}`;
      })();
      const taBody = `${(d.businessName as string | undefined) ?? ""}과의 계약이 해지되었습니다.\n해지일: ${taDateStr}`;
      const taTargets: Array<{uid: string; data: Record<string, unknown>}> = [];
      if (taWorker && taWorker.length > 0) {
        taTargets.push({uid: taWorker, data: {applicationId, businessId, action: "terminationDetail"}});
      }
      if (taAdminRequested) {
        // [FCM-01] screen:"fixedWorker" — FCM background에서 관리자 인력관리 화면 직접 이동
        taTargets.push({uid: taRequester as string, data: {applicationId, businessId, screen: "fixedWorker"}});
      }
      for (const t of taTargets) {
        const taJobRef = db.collection(NOTIF_JOB_COL).doc();
        tx.create(taJobRef, srvNotificationJobDoc("direct", {
          sourceKind: "terminationApproved",
          sourceId: applicationId,
          recipientUid: t.uid,
          notificationId: `terminationApproved_${applicationId}_${taJobRef.id}`,
          payload: {
            userId: t.uid,
            type: "terminationApproved",
            // [12-06 FSM P7 N09] 양방향 type — 관리자 사본(screen fixedWorker)은 admin · 근로자는 personal.
            category: t.data.screen === "fixedWorker" ? "admin" : "personal",
            title: "계약해지 완료",
            body: taBody,
            data: t.data,
            isRead: false,
            createdAt: admin.firestore.FieldValue.serverTimestamp(),
          },
        }));
      }
    });

    if (terminationAlreadyApproved) return {success: true, alreadyApproved: true};
    if (!resolvedData) throw new HttpsError("internal", "트랜잭션 결과 없음");
    const app = resolvedData as TerminationResolved;

    // [DEFERRED-TERMINATION] TOKEN_REVOKE_AT_EFFECTIVE_D1 — 토큰 무효화는 D+1 에서 처리.
    //
    //   revokeRefreshTokens 는 ALfit **계정 전체**의 세션을 끊는다. 미래 D 승인
    //   시점에 이걸 부르면 아직 D 까지 근무해야 하는 사람이 앱에서 튕기고,
    //   다른 사업장 관계까지 함께 끊긴다. 퇴사 경로가 이미 D+1 에서 하는 것과
    //   같은 자리로 옮긴다.

    // [EXIT-MEMBERSHIP-OWNERSHIP] 사업장 관리자 멤버십은 여기서 건드리지 않는다.
    //
    //   이 자리에는 subAdminBusinessIds arrayRemove + member doc 삭제가 있었다.
    //   그런데 SubAdmin 멤버십은 근로계약에서 생기지 않는다 — member_invitations
    //   (관리자 초대) 수락으로만 만들어지고, member 문서는 invitationId 를
    //   가리킬 뿐 applicationId 를 갖지 않는다. 서로 다른 entity 다.
    //
    //   그래서 근로계약이 끝났다는 사실만으로 멤버십을 지우면, 한 writer 가
    //   자기 것이 아닌 truth 를 말없이 삭제하는 셈이 된다. 게다가 이 승인은
    //   근로자 본인도 호출할 수 있어서, callableRemoveMember 가 사업장
    //   관리자 전용으로 막아 둔 제거를 우회했다.
    //
    //   멤버십을 끝내는 canonical writer 는 따로 있다:
    //     callableRemoveMember      — 사업장 관리자가 제거
    //     callableLeaveAsSubAdmin   — 본인이 직책 해제
    //   종료된 사람의 관리 권한을 정리해야 한다면 그 경로로 한다.

    // [L56] 해지 완료 알림은 위 거래의 작업이 만든다 — 응답 뒤 실행 0.
    void app;

    return {success: true};
  }
);

// ─── 9. callableApproveResignation ───────────────────────────────────────────
export const callableApproveResignation = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {applicationId} = request.data as {applicationId: string};
    if (!applicationId) throw new HttpsError("invalid-argument", "applicationId 필수");

    const appRef = db.collection("applications").doc(applicationId);
    const preSnap = await appRef.get();
    if (!preSnap.exists) throw new HttpsError("not-found", "지원 정보를 찾을 수 없습니다.");
    const preData = preSnap.data()!;
    const businessId = preData.businessId as string;

    // 권한 확인: 관리자만 가능
    // [SUBADMIN-PERM-07] 서브어드민 canManageWorkers 세부 권한 검증
    await authorizeBusiness(callerUid, businessId, {perm: "canManageWorkers"});
    // [RESIGN-HIGH-1] 자기처리 이해충돌 차단 — 서브어드민이 자신의 퇴사 신청을 직접 승인 불가
    if (callerUid === (preData.uid as string)) {
      throw new HttpsError("permission-denied", "자신의 퇴사 요청은 직접 처리할 수 없습니다.");
    }

    // [DEFERRED-RESIGN] 계약 조회 불필요 — CONTRACT_VOID_AT_EFFECTIVE_D1: processResignEffectiveTransition이 담당
    type ResignationResolved = {
      toId: string | null;
      slotId: string | null;
      uid: string;
      businessId: string;
      businessName: string;
      resignRequestDate: admin.firestore.Timestamp | null;
    };
    let resolvedData: ResignationResolved | null = null;
    let resignAlreadyApproved = false; // [EXIT-IDEMPOTENT · SERVER-MERGE-1 §3차]

    // [DS-08B.4] 종료일이 확정되는 순간 신분증 접근 창도 함께 줄인다.
    const resignGrantRef = db
      .collection("idCardAccessRequests").doc(`auto_${applicationId}`);

    await db.runTransaction(async (tx) => {
      const snap = await tx.get(appRef);
      // [TX-READ-BEFORE-WRITE] grant read도 write 이전에 완료
      const resignGrantSnap = await tx.get(resignGrantRef);
      if (!snap.exists) throw new HttpsError("not-found", "지원서 없음");
      const d = snap.data()!;
      // [EXIT-IDEMPOTENT] 이미 승인(자동 승인 포함)된 요청의 재호출은 쓰기 없이 성공. [3eaa · SERVER-MERGE-1 §3차] DEV 10-23 퇴사·해지 묶음(lib 09183bec) 변경을 옮겼다.
      if (d.resignStatus === "APPROVED" || d.resignStatus === "AUTO_APPROVED") {
        resignAlreadyApproved = true;
        return;
      }
      if (d.resignStatus !== "PENDING") {
        throw new HttpsError(
          "failed-precondition",
          `퇴사 요청 상태가 PENDING이 아님: ${d.resignStatus}`
        );
      }
      // [EXIT-CANCELED-GUARD] 확정 상태가 아닌(취소된) 지원서의 퇴사는 승인하지 않는다.
      if (!CONFIRMED_STATUSES.includes(d.status as string)) {
        throw new HttpsError("failed-precondition", "확정 상태가 아닌 지원서는 퇴사를 승인할 수 없습니다.",
          {code: "APPLICATION_NOT_ACTIVE", status: d.status ?? null});
      }

      const resignRequestDate =
        (d.resignRequestDate as admin.firestore.Timestamp | null) ?? null;
      resolvedData = {
        toId: (d.toId as string | null) ?? null,
        slotId: (d.slotId as string | null) ?? null,
        uid: d.uid as string,
        businessId: (d.businessId as string) ?? "",
        businessName: (d.businessName as string) ?? "",
        resignRequestDate,
      };
      // [DEFERRED-RESIGN] 승인은 결정만 — status=CANCELED·카운터·계약·attendance는 D+1에서 처리
      const apUpd = {
        resignStatus: "APPROVED",
        resignApprovedAt: admin.firestore.FieldValue.serverTimestamp(),
        resignApprovedBy: callerUid,
        actualResignDate:
          resignRequestDate ?? admin.firestore.FieldValue.serverTimestamp(),
      };
      tx.update(appRef, apUpd);
      srvExitDecisionLogInTx(tx, applicationId, d, "RESIGN", "APPROVE", {type: "ADMIN", uid: callerUid}, apUpd);
      // [L56 r4] 퇴사 승인 알림을 승인과 같은 거래의 작업으로(예전: 커밋 뒤 .catch 로 삼킴). 본문·deep link 예전 그대로.
      {
        const arUid = d.uid as string | undefined;
        if (arUid && arUid.length > 0) {
          const rd = resignRequestDate;
          const rdStr = rd ? (() => {
            const dKST = kstWall(rd);
            return `${dKST.month}/${dKST.day}`;
          })() : "";
          const arJobRef = db.collection(NOTIF_JOB_COL).doc();
          tx.create(arJobRef, srvNotificationJobDoc("direct", {
            sourceKind: "resignApproved",
            sourceId: applicationId,
            recipientUid: arUid,
            notificationId: `resignApproved_${applicationId}_${arJobRef.id}`,
            payload: {
              type: "resignApproved",
              category: "personal", // [12-06 FSM P7 N09]
              userId: arUid,
              title: "퇴사 승인",
              body: `${(d.businessName as string) ?? ""}에서 퇴사 요청을 승인했습니다.${rdStr ? `\n퇴사일: ${rdStr}` : ""}`,
              data: {applicationId, businessId, action: "resignDetail"},
              isRead: false,
              createdAt: admin.firestore.FieldValue.serverTimestamp(),
            },
          }));
        }
      }
      // [DS-08B.4] 퇴사일 기준으로 신분증 접근 창 단축 (동일 TX).
      // resignRequestDate가 없으면 serverTimestamp로 즉시 종료되므로
      // 그 근사치인 현재 시각을 기준으로 삼는다.
      const resignShortened = shortenedPreConsentExpiry(
        resignGrantSnap, resignRequestDate?.toMillis() ?? Date.now());
      if (resignShortened) {
        tx.update(resignGrantRef, {expiresAt: resignShortened});
      }
    });

    if (resignAlreadyApproved) return {success: true, alreadyApproved: true};
    if (!resolvedData) throw new HttpsError("internal", "트랜잭션 결과 없음");
    const app = resolvedData as ResignationResolved;

    // [DEFERRED-RESIGN] TOKEN_REVOKE_AT_EFFECTIVE_D1 — 토큰 무효화는 D+1에서 처리
    // [DEFERRED-RESIGN] 카운터·계약·attendance 정리는 D+1 processResignEffectiveTransition이 담당
    // [EXIT-MEMBERSHIP-OWNERSHIP] 관리자 멤버십은 근로 종료가 지우지 않는다.
    //   퇴사를 승인했다는 것은 근로관계가 끝난다는 뜻이지, 이 사람이 이
    //   사업장의 관리자가 아니게 된다는 뜻이 아니다. 두 관계는 각자의
    //   writer 를 가진다 — canonical 제거는 callableRemoveMember /
    //   callableLeaveAsSubAdmin.

    // [DEFERRED-RESIGN] attendance 정리는 D+1에서 processResignEffectiveTransition이 담당

    // 근무자에게 알림 (best-effort — 실패해도 APPROVED 상태는 유지)
    // [L56 r4] 퇴사 승인 알림은 위 거래의 작업이 만든다 — 커밋 뒤 알림 쓰기 0.
    void app;

    return {success: true};
  }
);

// ─── callableRejectTermination ─────────────────────────────────────────────
// 계약해지 거절: 근무자(app.uid) 또는 관리자가 PENDING 상태 해지 요청을 거절
// → terminationStatus: REJECTED + 알림은 해지 요청자(관리자)에게

type TerminationRejected = {
  businessName: string;
  terminationRequestedByUid: string | null;
};

export const callableRejectTermination = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {applicationId, rejectReason} = request.data as {
      applicationId: string;
      rejectReason?: string;
    };
    if (!applicationId) throw new HttpsError("invalid-argument", "applicationId 필수");
    // [F1] rejectReason 길이 제한 — 과도한 텍스트 저장/알림 본문 초과 방지
    if (rejectReason && rejectReason.length > 500) throw new HttpsError("invalid-argument", "rejectReason은 최대 500자까지 입력 가능합니다.");

    // 사전 조회: 권한 체크
    const appRef = db.collection("applications").doc(applicationId);
    const preSnap = await appRef.get();
    if (!preSnap.exists) throw new HttpsError("not-found", "지원서를 찾을 수 없습니다.");
    const preData = preSnap.data()!;
    const businessId = preData.businessId as string;
    const workerUid = preData.uid as string;

    // 권한: 근무자 본인 또는 관리자
    if (callerUid !== workerUid) {
      // [SUBADMIN-PERM-08] 서브어드민 canManageWorkers 세부 권한 검증
      await authorizeBusiness(callerUid, businessId, {perm: "canManageWorkers"});
    }

    // 트랜잭션: terminationStatus=PENDING 검증 + 거절 원자화
    let resolvedData: TerminationRejected | null = null;

    await db.runTransaction(async (tx) => {
      const snap = await tx.get(appRef);
      if (!snap.exists) throw new HttpsError("not-found", "지원서 없음");
      const data = snap.data()!;
      if (data.terminationStatus !== "PENDING") {
        throw new HttpsError(
          "failed-precondition",
          `거절 불가 — 현재 계약해지 상태: ${data.terminationStatus}`
        );
      }
      resolvedData = {
        businessName: (data.businessName as string) ?? "",
        terminationRequestedByUid: (data.terminationRequestedByUid as string | null) ?? null,
      } as TerminationRejected;
      // [EXIT-DECISION-LOG] [3eaa · SERVER-MERGE-1 §3차] DEV 10-23 퇴사·해지 묶음(lib 09183bec) 변경을 옮겼다.
      const tjUpd = {
        terminationStatus: "REJECTED",
        terminationRespondedAt: admin.firestore.FieldValue.serverTimestamp(),
        terminationRejectReason: rejectReason ?? null,
        ...SRV_TERMINATION_DERIVED_RESET, // [B6]
      };
      // [L57 r6 · TERM-REJECT-CONTRACT-FIX] 계약 terminationStatus PENDING → null 을 거절과 같은 거래에서(읽기는 쓰기 전).
      const tjContractRefs = await srvTerminationContractRefsInTx(tx, applicationId, businessId, "restore");
      tx.update(appRef, tjUpd);
      for (const ref of tjContractRefs) tx.update(ref, {terminationStatus: null});
      srvExitDecisionLogInTx(tx, applicationId, data, "TERMINATION", "REJECT",
        {type: callerUid === workerUid ? "WORKER" : "ADMIN", uid: callerUid}, tjUpd, rejectReason ?? null);
      // [L56 · 거절 알림 영속] 해지 요청자 알림을 거절과 **같은 거래**의 작업으로 접수한다.
      //   예전: 커밋 뒤 알림 쓰기 실패를 catch 로 삼켜 알림이 조용히 유실됐다(재시도·관측 0).
      //   [FCM-01] 관리자 요청(requestedBy !== workerUid) → screen:"fixedWorker" · 근무자 요청 → action:"terminationDetail"
      const tjRequester = (data.terminationRequestedByUid as string | null) ?? null;
      if (tjRequester && tjRequester.length > 0) {
        const adminRequested = tjRequester !== workerUid;
        const tjJobRef = db.collection(NOTIF_JOB_COL).doc();
        tx.create(tjJobRef, srvNotificationJobDoc("direct", {
          sourceKind: "terminationRejected",
          sourceId: applicationId,
          recipientUid: tjRequester,
          notificationId: `terminationRejected_${applicationId}_${tjJobRef.id}`,
          payload: {
            userId: tjRequester,
            type: "terminationRejected",
            category: adminRequested ? "admin" : "personal", // [12-06 FSM P7 N09] 양방향 type
            title: "계약해지 거절",
            body: `${(data.businessName as string) ?? ""}의 계약해지 요청이 거절되었습니다.${rejectReason ? `\n사유: ${rejectReason}` : ""}`,
            data: adminRequested ?
              {applicationId, businessId, screen: "fixedWorker"} :
              {applicationId, businessId, action: "terminationDetail"},
            isRead: false,
            createdAt: admin.firestore.FieldValue.serverTimestamp(),
          },
        }));
      }
    });

    if (!resolvedData) throw new HttpsError("internal", "트랜잭션 결과 없음");
    const rd = resolvedData as TerminationRejected;

    // [TERM-REJECT-CONTRACT-FIX · L57 r6] 거절 시 contracts.terminationStatus 복원은 위 거래가 같이 했다(커밋 뒤 별도 batch 0).

    // [L56] 해지 요청자 알림은 위 거래의 작업이 만든다 — 커밋 뒤 알림 쓰기 0.
    void rd;

    return {success: true};
  }
);

// ─── callableRequestResignation ────────────────────────────────────────────
// 퇴사 요청: 근무자 본인만 호출 가능
// resignStatus: null 또는 REJECTED인 경우에만 PENDING으로 전환

export const callableRequestResignation = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {applicationId, resignDateIso} = request.data as {
      applicationId: string;
      resignDateIso?: string; // ISO 8601 날짜 문자열
    };
    if (!applicationId) throw new HttpsError("invalid-argument", "applicationId 필수");

    // 사전 조회
    const appRef = db.collection("applications").doc(applicationId);
    const preSnap = await appRef.get();
    if (!preSnap.exists) throw new HttpsError("not-found", "지원서를 찾을 수 없습니다.");
    const preData = preSnap.data()!;
    const businessId = preData.businessId as string;
    const workerUid = preData.uid as string;

    // 권한: 근무자 본인만 퇴사 요청 가능
    if (callerUid !== workerUid) {
      throw new HttpsError("permission-denied", "본인 퇴사 요청만 가능합니다.");
    }

    // 날짜 유효성 사전 검사 — 트랜잭션 전에 파싱 오류를 빠르게 차단
    if (resignDateIso) {
      const parsed = new Date(resignDateIso);
      if (isNaN(parsed.getTime())) throw new HttpsError("invalid-argument", "유효하지 않은 날짜");
      // [RESIGN-DATE-FIX] 과거 소급 및 극미래 날짜 차단
      //   과거 퇴사일 허용 시 callableApproveResignation이 이미 완료된 attendance를 absent로 변경
      const nowMs = Date.now();
      const thirtyDaysAgoMs = nowMs - 30 * 24 * 60 * 60 * 1000;
      const twoYearsMs = nowMs + 2 * 365 * 24 * 60 * 60 * 1000;
      if (parsed.getTime() < thirtyDaysAgoMs) {
        throw new HttpsError("invalid-argument", "퇴사일은 30일 이전으로 소급할 수 없습니다.");
      }
      if (parsed.getTime() > twoYearsMs) {
        throw new HttpsError("invalid-argument", "퇴사일은 2년 이내여야 합니다.");
      }
    }

    // 트랜잭션: 중복 퇴사 요청 방지 + effectiveDate를 트랜잭션 내에서 계산
    // workEndDate를 pre-read에서 가져오면 race condition 발생 가능 → tx 내부로 이동
    type ResignationRequested = {effectiveDate: FirebaseFirestore.Timestamp};
    let resolvedData: ResignationRequested | null = null;

    // [L56 r5] 퇴사 요청 알림 수신자·근로자 이름을 거래 직전에 정한다(예전: 커밋 뒤 같은 규칙).
    //   예전에는 이 조회가 실패하면 요청은 커밋된 채 응답만 오류였다 — 이제 조회 실패는 알림만 빠지고 요청은 그대로 처리한다.
    let resignRecipients: string[] = [];
    let resignWorkerName = "근무자";
    {
      // [C292-01 · 판정292] 수신자 조회는 부수 조회다 — 사업장 문서 읽기가 실패해도 퇴사 요청은 처리하고 관리자 알림만 빠진다
      //   (근로자 이름 · 부관리자 조회와 같은 의미). 예전엔 이 읽기만 catch 밖이라 요청 전체가 실패했다.
      const bizSnap = await db.collection("businesses").doc(businessId).get().catch((e) => {
        console.error("[callableRequestResignation] 사업장 조회 실패 (관리자 알림 생략 · 요청은 계속):", e);
        return null;
      });
      const bizData = bizSnap?.data() ?? {};
      const adminIds: string[] = Array.isArray(bizData.adminIds)
        ? [...(bizData.adminIds as string[])]
        : [];
      if (adminIds.length === 0 && bizData.ownerId) {
        adminIds.push(bizData.ownerId as string);
      }
      const [workerSnap, subAdminIds] = await Promise.all([
        db.collection("users").doc(workerUid).get().catch(() => null),
        getSubAdminsWithPermission(businessId, "canManageWorkers").catch((e) => {
          console.error("[callableRequestResignation] 부관리자 조회 실패 (관리자에게만 알림):", e);
          return [] as string[];
        }),
      ]);
      resignWorkerName = (workerSnap?.data()?.name as string | undefined) ?? "근무자";
      // [RESIGN-MEDIUM] workerUid 본인 제외 — 서브어드민 겸 근무자가 자기 알림 받는 것 방지
      resignRecipients = [...new Set([...adminIds, ...subAdminIds])].filter((id) => id !== workerUid);
    }
    await db.runTransaction(async (tx) => {
      const snap = await tx.get(appRef);
      if (!snap.exists) throw new HttpsError("not-found", "지원서 없음");
      const data = snap.data()!;
      const currentStatus = data.status as string;
      if (!CONFIRMED_STATUSES.includes(currentStatus)) {
        throw new HttpsError(
          "failed-precondition",
          "확정된 근무에만 퇴사 요청을 할 수 있어요. 목록을 새로 고쳐 주세요.",
          {code: "APPLICATION_NOT_ACTIVE", status: currentStatus ?? null} // [12-06] 상태 이름은 문구 대신 details
        );
      }
      const currentResignStatus = (data.resignStatus as string | null) ?? null;
      if (currentResignStatus !== null && currentResignStatus !== "REJECTED") {
        // [12-06] 승인된 퇴사와 진행 중 요청을 사유 코드로 나눈다(앱이 문구 비교로 '접수됨' 성공을 띄우던 것 정리).
        const decided = currentResignStatus === "APPROVED" || currentResignStatus === "AUTO_APPROVED";
        throw new HttpsError(
          "failed-precondition",
          decided ? "이미 퇴사가 승인됐어요." : "이미 진행 중인 퇴사 요청이 있습니다.",
          {code: decided ? "RESIGN_ALREADY_DECIDED" : "RESIGN_ALREADY_REQUESTED", resignStatus: currentResignStatus}
        );
      }
      // [EXIT-MUTEX] 한 관계에 종료 절차는 하나만 살아 있을 수 있다.
      //
      //   예전에는 이쪽이 resignStatus 만, 해지 writer 가 terminationStatus 만
      //   봤다. 그래서 같은 지원서에 퇴사 PENDING 과 해지 PENDING 이 동시에
      //   존재할 수 있었고, 둘이 서로 다른 종료일을 actualResignDate 에 쓰려고
      //   경쟁했다. 같은 관계가 언제 끝나는지 두 개의 답을 갖게 된다.
      //
      //   트랜잭션 안에서 fresh read 로 본다 — 클라이언트 비활성화에 기대지 않는다.
      if (EXIT_CONFLICT_STATUSES.includes(
        (data.terminationStatus as string | null) ?? "")) {
        throw new HttpsError(
          "failed-precondition",
          "진행 중인 계약해지 요청이 있어 퇴사를 신청할 수 없습니다. " +
          "계약해지 요청을 먼저 처리해주세요."
        );
      }
      // [BL284-01 · 판정288] 이 attempt 의 서버 접수시각 r 을 한 번 취해 요청시각·효력일 fallback·두 파생 필드에 같이 쓴다.
      //   거래가 재시도되면 r 도 다시 취한다 — 저장되는 값은 마지막 성공 attempt 의 r 하나다.
      //   (예전 serverTimestamp() 커밋시각과 완전히 같다고 주장하지 않는다 · 커밋 감사시각은 결정로그 at 이 보존)
      const requestedAt = Timestamp.now();
      let effectiveDate: FirebaseFirestore.Timestamp;
      if (resignDateIso) {
        effectiveDate = Timestamp.fromDate(new Date(resignDateIso));
      } else {
        const workEndDate = data.workEndDate;
        // Timestamp 가 아닌 workEndDate(문자열 등)를 효력일로 저장하지 않는다 — 접수시각으로 대신한다.
        effectiveDate = workEndDate instanceof Timestamp ? workEndDate : requestedAt;
      }
      resolvedData = {effectiveDate} as ResignationRequested;
      // [EXIT-DECISION-LOG] 요청마다 주기 +1 · 결정 이력(REQUEST) 같은 거래 기록. [3eaa · SERVER-MERGE-1 §3차] DEV 10-23 퇴사·해지 묶음(lib 09183bec) 변경을 옮겼다.
      const rqUpd = {
        resignStatus: "PENDING",
        resignRequestedAt: requestedAt,
        resignRequestDate: effectiveDate,
        resignDecisionCycle: srvExitDecisionCycle(data, "RESIGN", "REQUEST"),
        ...srvResignDerivedFields(effectiveDate, requestedAt),
        // 이전 요청의 보조 표식은 새 요청과 섞이지 않게 비운다(소급 표식·하루 1회 수동 심사 알림 표식).
        resignAutoApproveSkipped: null,
        resignManualReviewNotifiedDate: null,
      };
      tx.update(appRef, rqUpd);
      srvExitDecisionLogInTx(tx, applicationId, data, "RESIGN", "REQUEST", {type: "WORKER", uid: callerUid}, rqUpd);
      // [L56 r5] 관리자 + 부관리자에게 퇴사 요청 알림 — 요청과 같은 거래의 수신자별 작업(예전: 커밋 뒤 · 실패 삼킴).
      {
        const resignDateKST = kstWall(effectiveDate);
        const month = resignDateKST.month;
        const day = resignDateKST.day;
        const businessName = (preData.businessName as string) ?? "";
        for (const adminUid of resignRecipients) {
          const rrJobRef = db.collection(NOTIF_JOB_COL).doc();
          tx.create(rrJobRef, srvNotificationJobDoc("direct", {
            sourceKind: "resignRequested",
            sourceId: applicationId,
            recipientUid: adminUid,
            notificationId: `resignRequested_${applicationId}_${rrJobRef.id}`,
            payload: {
              userId: adminUid,
              type: "resignRequested",
              category: "admin", // [12-06 FSM P7 N09]
              title: "퇴사 요청",
              body: `${resignWorkerName}님이 퇴사를 요청했습니다.\n사업장: ${businessName}\n퇴사 예정일: ${month}/${day}`,
              data: {applicationId, businessId, action: "resignDetail"},
              isRead: false,
              createdAt: admin.firestore.FieldValue.serverTimestamp(),
            },
          }));
        }
      }
    });

    if (!resolvedData) throw new HttpsError("internal", "트랜잭션 결과 없음");
    // [L56 r5] 관리자 퇴사 요청 알림은 위 거래의 수신자별 작업이 만든다 — 커밋 뒤 알림 쓰기 0.

    return {success: true};
  }
);

// ─── callableRejectResignation ─────────────────────────────────────────────
// 퇴사 거절: 관리자 전용
// 기존 클라이언트 직접 쓰기(resignRejectedBy=adminUID)는 위조 가능 → CF에서 callerUid 사용
export const callableRejectResignation = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {applicationId, rejectReason} = request.data as {
      applicationId: string;
      rejectReason?: string;
    };
    if (!applicationId) throw new HttpsError("invalid-argument", "applicationId 필수");
    // [F1] rejectReason 길이 제한 — 과도한 텍스트 저장/알림 본문 초과 방지
    if (rejectReason && rejectReason.length > 500) throw new HttpsError("invalid-argument", "rejectReason은 최대 500자까지 입력 가능합니다.");

    const appRef = db.collection("applications").doc(applicationId);
    const preSnap = await appRef.get();
    if (!preSnap.exists) throw new HttpsError("not-found", "지원서를 찾을 수 없습니다.");
    const preData = preSnap.data()!;
    const businessId = preData.businessId as string;

    // 권한: 관리자만 퇴사 거절 가능
    // [SUBADMIN-PERM-09] 서브어드민 canManageWorkers 세부 권한 검증
    await authorizeBusiness(callerUid, businessId, {perm: "canManageWorkers"});
    // [RESIGN-HIGH-2] 자기처리 이해충돌 차단 — 서브어드민이 자신의 퇴사 신청을 직접 거절 불가
    if (callerUid === (preData.uid as string)) {
      throw new HttpsError("permission-denied", "자신의 퇴사 요청은 직접 처리할 수 없습니다.");
    }

    type ResignationRejected = {
      workerUid: string;
      businessName: string;
    };
    let resolvedData: ResignationRejected | null = null;

    await db.runTransaction(async (tx) => {
      const snap = await tx.get(appRef);
      if (!snap.exists) throw new HttpsError("not-found", "지원서 없음");
      const data = snap.data()!;
      if (data.resignStatus !== "PENDING") {
        throw new HttpsError(
          "failed-precondition",
          `거절 불가 — 현재 퇴사 요청 상태: ${data.resignStatus}`
        );
      }
      resolvedData = {
        workerUid: data.uid as string,
        businessName: (data.businessName as string) ?? "",
      } as ResignationRejected;
      // [EXIT-DECISION-LOG] [3eaa · SERVER-MERGE-1 §3차] DEV 10-23 퇴사·해지 묶음(lib 09183bec) 변경을 옮겼다.
      const rjUpd = {
        resignStatus: "REJECTED",
        resignRejectedAt: admin.firestore.FieldValue.serverTimestamp(),
        resignRejectedBy: callerUid, // 서버 검증된 UID — 클라이언트 위조 불가
        resignRejectReason: rejectReason ?? null,
      };
      tx.update(appRef, rjUpd);
      srvExitDecisionLogInTx(tx, applicationId, data, "RESIGN", "REJECT", {type: "ADMIN", uid: callerUid}, rjUpd, rejectReason ?? null);
      // [L56 · 거절 알림 영속] 근로자 알림을 거절과 **같은 거래**의 작업으로 접수한다(예전: 커밋 뒤 실패를 삼켜 유실).
      const rjWorker = data.uid as string | undefined;
      if (rjWorker && rjWorker.length > 0) {
        const rjJobRef = db.collection(NOTIF_JOB_COL).doc();
        tx.create(rjJobRef, srvNotificationJobDoc("direct", {
          sourceKind: "resignRejected",
          sourceId: applicationId,
          recipientUid: rjWorker,
          notificationId: `resignRejected_${applicationId}_${rjJobRef.id}`,
          payload: {
            userId: rjWorker,
            type: "resignRejected",
            title: "퇴사 요청 거절",
            body: `${(data.businessName as string) ?? ""}의 퇴사 요청이 거절되었습니다.${rejectReason ? `\n사유: ${rejectReason}` : ""}`,
            data: {applicationId, businessId, action: "resignDetail"},
            isRead: false,
            createdAt: admin.firestore.FieldValue.serverTimestamp(),
          },
        }));
      }
    });

    if (!resolvedData) throw new HttpsError("internal", "트랜잭션 결과 없음");
    const rd = resolvedData as ResignationRejected;

    // [L56] 근로자 알림은 위 거래의 작업이 만든다 — 커밋 뒤 알림 쓰기 0.
    void rd;

    return {success: true};
  }
);

// ─── callableCancelResignRequest ───────────────────────────────────────────
// 퇴사 요청 취소: 근무자 본인 전용
// cancelTerminationRequest는 이미 CF 전용이었으나 cancelResignRequest만 클라이언트 직접 쓰기였음
// → 대칭성 확보 및 rules 클라이언트 경로 제거를 위해 CF 이전
export const callableCancelResignRequest = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {applicationId} = request.data as {applicationId: string};
    if (!applicationId) throw new HttpsError("invalid-argument", "applicationId 필수");

    const appRef = db.collection("applications").doc(applicationId);

    await db.runTransaction(async (tx) => {
      const snap = await tx.get(appRef);
      if (!snap.exists) throw new HttpsError("not-found", "지원서를 찾을 수 없습니다.");
      const data = snap.data()!;

      // 권한: 근무자 본인만 자신의 퇴사 요청 취소 가능
      if ((data.uid as string) !== callerUid) {
        throw new HttpsError("permission-denied", "본인 퇴사 요청만 취소할 수 있습니다.");
      }

      const currentResignStatus = (data.resignStatus as string | null) ?? null;
      if (currentResignStatus !== "PENDING") {
        throw new HttpsError(
          "failed-precondition",
          `취소 불가 — 현재 퇴사 요청 상태: ${currentResignStatus}`
        );
      }

      const cxUpd = {
        resignStatus: null,
        resignRequestedAt: null,
        resignRequestDate: null,
        // [BL284-01] 두 파생 필드·보조 표식도 명시 초기화(retro=false · autoAt=null)
        ...SRV_RESIGN_DERIVED_RESET,
      };
      tx.update(appRef, cxUpd);
      srvExitDecisionLogInTx(tx, applicationId, data, "RESIGN", "CANCEL", {type: "WORKER", uid: callerUid}, cxUpd);
    });

    return {success: true};
  }
);

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  srvExitDecisionLogInTx,
  shortenedPreConsentExpiry,
};
