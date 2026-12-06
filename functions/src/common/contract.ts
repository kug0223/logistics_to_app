// common/contract.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import * as admin from "firebase-admin";
import {srvQueryAllDocs} from "./errors";
import {db} from "./firebase";
import {NOTIF_JOB_COL, srvNotificationJobDoc} from "./notify";
import {
  CONFIRMED_STATUSES,
  CONTRACT_BLOCKING_ATTENDANCE_STATUSES,
  CONTRACT_ENDED_STATUSES,
  CONTRACT_SEAT_STATUSES,
  SRV_UNSIGNED_CONTRACT_STATUSES,
} from "./statuses";
import {srvKstDateKey} from "./kst";

/**
 * [판정296 §2-5 K-1c · 정책 P2(b)] 지원서 취소가 **실제로 끊는** 미서명 계약을 같은 거래에서 무효 + 사업주 영속 알림.
 *   후보 = 그 지원서를 연결한 계약(applicationIds 포함 · 레거시 applicationId) 중 미서명(pending_employer · pending_worker · draft).
 *   거래 안에서 계약·다른 연결 지원서·사업장을 다시 읽고, **이 지원서를 빼면 살아 있는 연결이 하나도 없을 때만** 무효로 한다
 *   (살아 있는 연결·실근무 포함 계약 blanket 무효 0 — 실근무 보존은 호출 거래가 이미 판정). 계약 근로자 == 지원서 uid ·
 *   계약 사업장 == 지원서 사업장이 아니면 건드리지 않는다. 알림 = 사업장 소유자에게 notification_jobs(같은 거래 작업).
 */
type SrvCancelContractPrep = {contracts: FirebaseFirestore.DocumentReference[]; others: FirebaseFirestore.DocumentReference[]};
async function srvPrepareCancelContractVoid(appId: string): Promise<SrvCancelContractPrep> {
  const [byArr, byOne] = await Promise.all([
    db.collection("employment_contracts").where("applicationIds", "array-contains", appId).limit(20).get(),
    db.collection("employment_contracts").where("applicationId", "==", appId).limit(20).get(),
  ]);
  const cmap = new Map<string, FirebaseFirestore.QueryDocumentSnapshot>();
  for (const d of [...byArr.docs, ...byOne.docs]) {
    if (SRV_UNSIGNED_CONTRACT_STATUSES.includes((d.get("status") as string | undefined) ?? "")) cmap.set(d.id, d);
  }
  const others = new Set<string>();
  for (const d of cmap.values()) {
    for (const x of srvContractLinkedAppIds(d.data())) if (x !== appId) others.add(x);
  }
  return {
    contracts: [...cmap.values()].map((d) => d.ref),
    others: [...others].map((x) => db.collection("applications").doc(x)),
  };
}
async function srvCancelContractVoidInTx(
  tx: FirebaseFirestore.Transaction, app: FirebaseFirestore.DocumentSnapshot, prep: SrvCancelContractPrep, reason: string,
): Promise<(() => void) | null> {
  if (prep.contracts.length === 0) return null;
  const cSnaps = await tx.getAll(...prep.contracts);
  const oSnaps = prep.others.length > 0 ? await tx.getAll(...prep.others) : [];
  const live = new Set(oSnaps.filter((s) => s.exists &&
    [...CONFIRMED_STATUSES, "PENDING", "INVITED"].includes((s.get("status") as string | undefined) ?? "")).map((s) => s.id));
  // 문서가 없거나 읽지 못한 다른 연결 = 모름(보류) — 모름을 비활성으로 접지 않는다.
  const unknown = new Set(prep.others.map((r) => r.id).filter((id) => !oSnaps.some((s) => s.id === id && s.exists)));
  const appBiz = app.get("businessId");
  const appUid = app.get("uid");
  const bizRef = typeof appBiz === "string" && appBiz.length > 0 && !appBiz.includes("/") ?
    db.collection("businesses").doc(appBiz) : null;
  const bizSnap = bizRef ? await tx.get(bizRef) : null;
  const ownerId = bizSnap?.exists ? bizSnap.get("ownerId") : undefined;
  const targets: FirebaseFirestore.DocumentSnapshot[] = [];
  for (const c of cSnaps) {
    if (!c.exists) continue;
    const cd = c.data()!;
    if (!SRV_UNSIGNED_CONTRACT_STATUSES.includes((cd.status as string | undefined) ?? "")) continue;
    if (cd.workerId !== appUid || cd.businessId !== appBiz) continue;
    const linked = srvContractLinkedAppIds(cd);
    if (!linked.has(app.id)) continue;
    // 지금 읽은 다른 연결이 살아 있거나(또는 준비 때 몰랐던 새 연결) 없어진 문서면 보류
    if ([...linked].some((x) => x !== app.id && (live.has(x) || unknown.has(x) || !prep.others.some((r) => r.id === x)))) continue;
    targets.push(c);
  }
  if (targets.length === 0) return null;
  // srv-common-ok: ownerId 타입 검사(인가 비교 아님 · 알림 받을 소유자 유무)
  const jobRefs = typeof ownerId === "string" && ownerId.length > 0 ?
    targets.map(() => db.collection(NOTIF_JOB_COL).doc()) : [];
  return () => {
    targets.forEach((c, i) => {
      tx.update(c.ref, {
        status: "voided", voidedBy: "system", voidReason: reason,
        contractVoidedAt: admin.firestore.FieldValue.serverTimestamp(),
        updatedAt: admin.firestore.FieldValue.serverTimestamp(),
      });
      const jr = jobRefs[i];
      if (jr) {
        const wName = (((c.get("snapshot") as Record<string, unknown> | undefined)?.["workerName"]) as string | undefined) ?? "근로자";
        tx.create(jr, srvNotificationJobDoc("direct", {
          sourceKind: "contractVoidedByWorkerExit",
          sourceId: c.id,
          recipientUid: ownerId,
          notificationId: `contract_voided_owner_${c.id}`,
          payload: {
            userId: ownerId,
            // [12-06 FSM P7 N07 · 판정 FSM_policy_bundle_decision_1 P7] 계약 사건 전용 관리자 type — 계약 관리(무효 탭) · canManageContract.
            //   예전엔 applicationCanceled 를 빌려 써 지원자 명단(canManageTo)으로 갔다. 근로자용 contractVoided 와도 다르다.
            type: "contractVoidedAdmin",
            category: "admin",
            title: "미서명 계약 무효 처리",
            body: `${wName}님의 근무가 취소되어 서명 전 근로계약서가 무효 처리되었습니다.`,
            data: {applicationId: app.id, contractId: c.id, businessId: appBiz, reason},
            isRead: false,
            createdAt: admin.firestore.FieldValue.serverTimestamp(),
          },
        }));
      }
    });
  };
}
// 퇴사 요청이 없는 상태로 되돌릴 때(취소·재지원·연장 새 문서) 두 파생 필드와 이전 요청의 보조 표식을 함께 비운다.
const SRV_RESIGN_DERIVED_RESET = {
  resignRetroRequest: false,
  resignAutoApproveAt: null,
  resignAutoApproveSkipped: null,
  resignManualReviewNotifiedDate: null,
} as const;
function srvContractLinkedAppIds(c: FirebaseFirestore.DocumentData): Set<string> {
  const out = new Set<string>();
  const add = (x: unknown) => { if (typeof x === "string" && x.length > 0 && !x.includes("/")) out.add(x); };
  if (Array.isArray(c.applicationIds)) for (const x of c.applicationIds as unknown[]) add(x);
  add(c.applicationId);
  if (Array.isArray(c.slots)) {
    for (const s of c.slots as unknown[]) if (s && typeof s === "object") add((s as Record<string, unknown>).applicationId);
  }
  return out;
}

/**
 * 계약서 상태 → 아직 근로자에게 전달되지 않았는가.
 *
 * pending_employer는 사업주 처리 대기다 — 문서는 있어도 근로자는 받지 못했다.
 * pending_worker부터가 "발송됨"이다.
 *
 * @param {string|undefined} status employment_contracts.status
 * @return {boolean} 근로자에게 아직 전달되지 않았으면 true
 */
function srvContractNotIssuedYet(status: string | undefined): boolean {
  if (!status) return true;
  return status === "voided" ||
    status === "pending_employer" ||
    status === "draft";
}

/**
 * srvContractIssuedFor와 같은 판정을 트랜잭션 안에서도 수행한다.
 *
 * 미발송 집계(홈·계약탭)와 발송 차단이 같은 식을 써야 한다 —
 * 집계가 "발송됨"이라고 본 지원서에 계약서가 한 장 더 생기면 안 된다.
 *
 * @param {string} appId 지원서 문서 ID
 * @param {string} bizId 사업장 ID — 타 사업장 계약서 오매칭 차단
 * @param {FirebaseFirestore.Transaction|undefined} tx 있으면 트랜잭션 읽기
 * @return {Promise<boolean>} 근로자에게 전달된 계약서가 있으면 true
 */
async function srvIssuedContractExists(
  appId: string,
  bizId: string,
  tx?: FirebaseFirestore.Transaction
): Promise<boolean> {
  const run = (q: FirebaseFirestore.Query) => (tx ? tx.get(q) : q.get());
  const base = db.collection("employment_contracts")
    .where("businessId", "==", bizId);
  // [server_298 · limit 2차] 발급된 계약이 있는지 — 예전 limit(5) 한 페이지(무효 계약이 5건 넘게 앞서면 살아 있는 계약을 놓쳐
  //   중복 발급). 끝까지 읽는다(200 초과 = 있다고 본다 · 중복 발급 0 쪽).
  const byId = await srvQueryAllDocs(base.where("applicationId", "==", appId).select("status"), 50, 200, run);
  if (byId.truncated) return true;
  let docs = byId.docs;
  if (docs.length === 0) {
    const byArray = await srvQueryAllDocs(base.where("applicationIds", "array-contains", appId).select("status"), 50, 200, run);
    if (byArray.truncated) return true;
    docs = byArray.docs;
  }
  // 한 건이라도 근로자에게 전달된 계약서가 있으면 의무는 이행된 것으로 본다.
  return docs.some(
    (d) => !srvContractNotIssuedYet(d.data()["status"] as string | undefined)
  );
}

/**
 * [SERVER-INTEGRITY] **발행 자격**만 본다 — 기존 계약 존재 여부는 묻지 않는다.
 *
 * 둘은 다른 질문이다. 자격은 "이 관계에 지금 계약서를 보내는 것이 행동인가"고,
 * 존재는 "이미 보냈는가"다. 전자는 거부의 이유가 되고 후자는 중복 차단의
 * 이유가 된다. 섞으면 "이미 있다"를 "자격 없다"로 말하게 된다.
 *
 * 같은 한 벌을 세 소비자가 쓴다 — 홈 집계·미발송 목록·**발행 callable**.
 * 클라이언트 `ApplicationModel.isContractIssuable` 도 같은 네 조건이다.
 * 사본을 만들면 UI 는 막는데 서버는 받는 상태가 다시 생긴다.
 *
 * @param {admin.firestore.DocumentData} appData 지원서 데이터
 * @return {boolean} 지금 계약서를 발행할 수 있는 관계면 true
 */
function srvAppEligibleForContractIssue(
  appData: admin.firestore.DocumentData
): boolean {
  const st = (appData["status"] as string) ?? "";
  if (!CONTRACT_SEAT_STATUSES.includes(st)) return false;
  // 좌석이 반납된 자리(NO_SHOW 대체충원 등)는 발송 대상이 아니다.
  if (appData["staffingReleasedAt"] != null) return false;
  // 퇴사·해지가 승인된 관계는 지금 계약서를 보내는 것이 행동이 아니다.
  const term = (appData["terminationStatus"] as string) ?? "";
  const resign = (appData["resignStatus"] as string) ?? "";
  if (CONTRACT_ENDED_STATUSES.includes(term)) return false;
  if (CONTRACT_ENDED_STATUSES.includes(resign)) return false;
  return true;
}

/** 발행을 막을 수 있는 근태 문서 하나의 ref — 단기·근무일이 있을 때만. */
function srvContractAttendanceRef(
  appId: string,
  appData: admin.firestore.DocumentData
): FirebaseFirestore.DocumentReference | null {
  const wd = appData["workDate"] as admin.firestore.Timestamp | undefined;
  if (!wd || typeof wd.toDate !== "function") return null;
  const workDays = (appData["workDays"] as unknown[] | undefined) ?? [];
  const workEnd = appData["workEndDate"] as admin.firestore.Timestamp | undefined;
  const isLongTerm = appData["type"] === "long_term" || workDays.length > 0 ||
    (workEnd != null && typeof workEnd.toMillis === "function" &&
      workEnd.toMillis() !== wd.toMillis());
  if (isLongTerm) return null;
  return db.collection("attendance").doc(`${appId}_${srvKstDateKey(wd.toDate())}`);
}

/** 그 근태가 이 지원서의 노쇼·결근 기록인가. */
function srvAttendanceBlocksContract(
  appId: string,
  snap: FirebaseFirestore.DocumentSnapshot
): boolean {
  if (!snap.exists) return false;
  const d = snap.data() ?? {};
  if (d["applicationId"] !== appId) return false;
  return CONTRACT_BLOCKING_ATTENDANCE_STATUSES.includes((d["status"] as string) ?? "");
}

/**
 * @param {string} appId 지원서 문서 ID
 * @param {admin.firestore.DocumentData} appData 지원서 데이터
 * @param {FirebaseFirestore.Transaction|undefined} tx 있으면 트랜잭션 읽기
 * @return {Promise<boolean>} 노쇼·결근으로 기록된 단기 근무면 true
 */
async function srvContractBlockedByAttendance(
  appId: string,
  appData: admin.firestore.DocumentData,
  tx?: FirebaseFirestore.Transaction
): Promise<boolean> {
  const ref = srvContractAttendanceRef(appId, appData);
  if (!ref) return false;
  return srvAttendanceBlocksContract(appId, tx ? await tx.get(ref) : await ref.get());
}

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  srvPrepareCancelContractVoid,
  srvCancelContractVoidInTx,
  SRV_RESIGN_DERIVED_RESET,
  srvContractLinkedAppIds,
  srvIssuedContractExists,
  srvAppEligibleForContractIssue,
  srvContractBlockedByAttendance,
};
