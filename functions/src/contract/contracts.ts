// contract/contracts.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {HttpsError, type CallableRequest} from "firebase-functions/v2/https";
import * as admin from "firebase-admin";
import * as crypto from "crypto";
import {isLongTermCommitment, kstDateNum, longTermEffectiveStartNum} from "../commitment_dates";
import {srvActualWorkAttendanceRefs, srvActualWorkReasonOf, srvShiftStartMsFrom} from "../common/attendance";
import {requireAuth, authorizeBusiness} from "../common/guard";
import {
  ARCHIVE_FENCE_MESSAGE,
  dbReadinessReader,
  employerSealPresent,
  srvBizClosedForNewCommitment,
} from "../common/business";
import {onCall} from "../common/callable";
import {serializeFirestoreData} from "../common/errors";
import {db} from "../common/firebase";
import {srvKstDayStartMs} from "../common/kst";

/**
 * [ARCHIVE-CLOSED-TO-PREFLIGHT] 거절 이유별 안내 — 앱은 서버 문구를 그대로 띄운다.
 *   종료 사업장에서도 계약 작성 버튼은 보인다(보존 근무의 문서화가 남아 있다). 그래서
 *   "무엇은 되고 무엇은 안 되는지"를 이 문구가 말해야 한다.
 */
const ARCHIVE_FENCE_MESSAGES: Record<string, string> = {
  CONTRACT_PENDING_AFTER_CLOSURE:
    "운영이 종료된 사업장입니다. 확정되지 않은 근무(계약 대기)의 계약은 진행할 수 없습니다. " +
    "이미 시작한 확정 근무의 계약만 마무리할 수 있습니다.",
  CONFIRMED_NOT_STARTED_AFTER_CLOSURE:
    "운영이 종료된 사업장입니다. 아직 시작하지 않은 근무의 계약은 진행할 수 없습니다. " +
    "이미 시작한 확정 근무의 계약만 마무리할 수 있습니다.",
  NO_PRESERVED_COMMITMENT:
    "운영이 종료된 사업장입니다. 이 계약에 연결된 근무 중 마무리할 수 있는 근무가 없습니다.",
  BUSINESS_MISSING:
    "사업장 정보를 확인할 수 없어 계약을 진행할 수 없습니다.",
};

/**
 * [ARCHIVE-SEQ-FENCE] 예정 시작이 **확실히** 지났는가 (순수 함수).
 *   srvScheduleNotStarted 의 반대가 아니다 — 그쪽은 모르면 보존(false)이고,
 *   여기서는 모르면 "시작했다고 볼 수 없음"(false)이다.
 *
 * @param {FirebaseFirestore.DocumentData} app 지원서 데이터
 * @param {number} nowMs 기준 시각
 * @return {boolean} 시작 시각을 알고 그 시각이 지났으면 true
 */
function srvScheduleKnownStarted(app: FirebaseFirestore.DocumentData, nowMs: number): boolean {
  if (isLongTermCommitment(app as Record<string, unknown>)) {
    const startNum = longTermEffectiveStartNum(app as Record<string, unknown>);
    return startNum > 0 && startNum <= kstDateNum(new Date(nowMs));
  }
  const wd = app["workDate"] as admin.firestore.Timestamp | undefined;
  if (!wd || typeof wd.toMillis !== "function") return false;
  const dayStart = srvKstDayStartMs(wd.toMillis());
  // 시작 시각을 못 읽어도 근무일(KST) 하루가 다 지났으면 시작은 확실히 지났다 —
  //   시작은 근무일 안에 있다. 그날 안이면 모른다(그날 0시로 당겨 보지 않는다).
  const startMs = srvShiftStartMsFrom(dayStart, app["startTime"]) ?? (dayStart + 86400000);
  return startMs <= nowMs;
}

/** [ARCHIVE-SEQ-FENCE] 판정 재료 — 지원서 한 건. */
type SrvArchiveFenceApp = {data: FirebaseFirestore.DocumentData | undefined; actualWork: boolean};

/**
 * [ARCHIVE-SEQ-FENCE] 닫힌 사업장에서 이 계약 작업을 허용하는가 (순수 함수).
 *
 * @param {SrvArchiveFenceApp[]} apps 계약에 연결된(같은 사업장) 지원서
 * @param {number} nowMs 기준 시각
 * @return {string | null} 막는 이유 코드, 허용이면 null
 */
function srvArchiveContractFenceReason(apps: SrvArchiveFenceApp[], nowMs: number): string | null {
  let preserved = 0;
  for (const a of apps) {
    if (!a.data) continue;
    const st = (a.data["status"] as string | undefined) ?? "";
    if (st === "CONTRACT_PENDING") return "CONTRACT_PENDING_AFTER_CLOSURE";
    if (st === "CONFIRMED") {
      if (!(a.actualWork || srvScheduleKnownStarted(a.data, nowMs))) return "CONFIRMED_NOT_STARTED_AFTER_CLOSURE";
      preserved++;
    }
  }
  return preserved > 0 ? null : "NO_PRESERVED_COMMITMENT";
}

/**
 * [ARCHIVE-SEQ-FENCE] 트랜잭션 밖 준비 — 사업장이 (지금) 닫혀 있으면 연결 지원서의
 *   실근무 attendance ref 를 모은다(쿼리는 트랜잭션 안에서 쓸 수 없다). 열려 있으면 빈 Map.
 *   트랜잭션이 닫힘을 새로 보았는데 ref 가 없으면 실근무 없음으로 판정한다 —
 *   보존 쪽이 아니라 **차단** 쪽으로 기운다(새 확정·계약을 만들지 않는 방향).
 *
 * @param {string} bizId 사업장
 * @param {string[]} appIds 연결 지원서
 * @return {Promise<Map<string, FirebaseFirestore.DocumentReference[]>>} appId → refs
 */
async function srvArchiveFenceRefs(
  bizId: string,
  appIds: string[]
): Promise<Map<string, FirebaseFirestore.DocumentReference[]>> {
  const out = new Map<string, FirebaseFirestore.DocumentReference[]>();
  if (!bizId) return out;
  const biz = await db.collection("businesses").doc(bizId).get();
  if (!srvBizClosedForNewCommitment(biz)) return out;
  for (const id of appIds) {
    const a = await db.collection("applications").doc(id).get();
    if (a.exists) out.set(id, await srvActualWorkAttendanceRefs(id, a.data()!));
  }
  return out;
}

/**
 * [ARCHIVE-SEQ-FENCE] 트랜잭션 안 판정 — 닫혔으면 이유와 함께 throw(쓰기 전).
 *
 * @param {FirebaseFirestore.Transaction} tx 실행 중인 트랜잭션
 * @param {string} bizId 사업장
 * @param {Array<{id: string, data: FirebaseFirestore.DocumentData | undefined}>} apps 같은 사업장 지원서
 * @param {Map<string, FirebaseFirestore.DocumentReference[]>} refs srvArchiveFenceRefs 결과
 * @return {Promise<void>}
 */
async function srvAssertArchiveContractFenceInTx(
  tx: FirebaseFirestore.Transaction,
  bizId: string,
  apps: Array<{id: string; data: FirebaseFirestore.DocumentData | undefined}>,
  refs: Map<string, FirebaseFirestore.DocumentReference[]>
): Promise<void> {
  const biz = await tx.get(db.collection("businesses").doc(bizId));
  // [ARCHIVE-CLOSED-TO-PREFLIGHT] 사업장 문서가 없으면 보존 근무의 문서화도 하지 않는다 —
  //   계약의 사용자(사업주) 주체를 확인할 수 없다. 하드 삭제 정리는 미서명 계약을
  //   지우거나 무효로 돌리므로, 여기 닿는 것은 그 정리가 실패한 경우뿐이다.
  if (!biz.exists) {
    throw new HttpsError("failed-precondition", ARCHIVE_FENCE_MESSAGES.BUSINESS_MISSING,
      {reason: "BUSINESS_MISSING"});
  }
  if (!srvBizClosedForNewCommitment(biz)) return;
  const judged: SrvArchiveFenceApp[] = [];
  for (const a of apps) {
    let actualWork = false;
    for (const s of await Promise.all((refs.get(a.id) ?? []).map((r) => tx.get(r)))) {
      if (s.exists && srvActualWorkReasonOf(s.data())) actualWork = true;
    }
    judged.push({data: a.data, actualWork});
  }
  const reason = srvArchiveContractFenceReason(judged, Date.now());
  if (reason) {
    throw new HttpsError("failed-precondition",
      ARCHIVE_FENCE_MESSAGES[reason] ?? ARCHIVE_FENCE_MESSAGE, {reason});
  }
}

// ── callableSaveSeal ─────────────────────────────────────
// 인감/서명 등록·삭제 — Admin SDK 경유로 sealBase64 필드를 저장.
// firestore.rules에서 클라이언트 직접 쓰기를 차단하므로 반드시 이 CF 경유 필요.
// Input:  { sealBase64: string|null, sealType: 'stamp'|'signature' }
// Output: { success: true }
export const callableSaveSeal = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const uid = requireAuth(request);
    const {sealBase64, sealType} = request.data as {sealBase64: string | null; sealType: string};

    if (!["stamp", "signature"].includes(sealType)) {
      throw new HttpsError("invalid-argument", "sealType이 올바르지 않습니다.");
    }

    // base64 500KB 원본 기준 → base64 문자열 최대 ~670KB
    if (sealBase64 && sealBase64.length > 700000) {
      throw new HttpsError("invalid-argument", "이미지 크기가 너무 큽니다 (최대 500KB).");
    }
    // base64 포맷 검증 — 임의 바이너리/스크립트 저장 방지 (data URI 접두어 포함 허용)
    if (sealBase64) {
      const b64Body = sealBase64.startsWith("data:") ? sealBase64.split(",")[1] : sealBase64;
      if (!b64Body || !/^[A-Za-z0-9+/]+=*$/.test(b64Body)) {
        throw new HttpsError("invalid-argument", "sealBase64가 유효한 Base64 형식이 아닙니다.");
      }
    }

    await db.collection("users").doc(uid).update({
      sealBase64: sealBase64 ?? null,
      sealType: sealBase64 ? sealType : "stamp",
    });

    return {success: true};
  }
);

// ── callableGetEmployerSealReadiness ──────────────────────
// [R7-P4.4E.3B] 이 사업장에 고용주 날인이 있는가 — **boolean 하나만** 돌려준다.
//
//   왜 서버가 필요한가: 날인은 `users/{ownerId}.sealBase64` 에 있고, 그 문서는
//   본인과 SUPER_ADMIN 만 읽을 수 있다(firestore.rules). 그래서 SubAdmin 은
//   고용주 날인이 있는지 **알 수가 없었고**, 화면은 그 모름을 '미등록' 으로
//   말하거나 — 더 나쁘게는 SubAdmin 본인 날인을 고용주 날인인 것처럼
//   보여 줬다. 본인 날인은 계약서 사업주란에 쓰이지 않는다(P4.4C-SEAL-02).
//
//   그래서 날인 **값**은 끝까지 서버 밖으로 내보내지 않고, 있는지 여부만
//   답한다. ownerId 도 돌려주지 않는다 — 다른 관리자 UID 노출 방지(SEC-20)와
//   같은 이유다. 클라이언트는 ownerId 를 **보낼 수도 없다**: 서버가
//   businessId 로 사업장 문서를 읽어 스스로 정한다.
//
//   권한은 새로 만들지 않는다. `assertBizAdmin` 이 보는 소속(owner/adminIds/
//   subAdminBusinessIds)을 그대로 쓴다 — 이 값을 필요로 하는 네 화면(Home
//   준비 카드 · 공고 root · CreateTO · 관리 인감 카드)이 모두 그 사업장
//   관리 화면이고, 특정 permission 하나로 좁히면 공고 권한만 가진 SubAdmin 이
//   공고 준비 상태를 볼 수 없게 된다.
//
// Input:  { businessId: string }
// Output: { employerSealReady: boolean }
export const callableGetEmployerSealReadiness = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  srvHandleGetEmployerSealReadiness
);
/**
 * [BUNDLE1 · 관리자 홈 묶음] callableGetEmployerSealReadiness 의 handler 본문 — **옮기기만 했다**(본문 한 글자도 바꾸지 않음).
 *   개별 endpoint 와 callableGetAdminHomeBundle 이 같은 함수를 부른다(권한·검증·응답이 갈라지지 않게).
 * @param {CallableRequest} request 요청(auth · data 만 쓴다)
 * @return {Promise<unknown>} 기존 endpoint 응답 그대로
 */
// eslint-disable-next-line @typescript-eslint/no-explicit-any
async function srvHandleGetEmployerSealReadiness(request: CallableRequest<any>) {
    const callerUid = requireAuth(request);
    const {businessId} = request.data as {businessId?: string};

    if (!businessId || typeof businessId !== "string" ||
        businessId.length > 100) {
      throw new HttpsError(
        "invalid-argument", "businessId가 필요합니다.");
    }

    // 소속 확인 + 사업장 문서 확보. 없는 사업장이면 여기서 not-found 다.
    // [R7-P4.4E.3B.1] 소속만으로는 열지 않는다.
    //
    //   이 제품의 원칙은 **TO 관리 = canManageTo, 계약 = canManageContract** 이고, UI 에서만 숨기고
    //   서버는 소속만 보는 구조를 허용하지 않는다. 이 값을 실제로 쓰는 곳은 셋이다 — 공고 root 의 준비 표시와
    //   CreateTO(둘 다 `canManageTo`), 그리고 관리 탭의 사업주 날인 카드(`canManageContract`). 그래서 가장 좁은
    //   공통 경계는 **둘의 합집합(OR)** 이다. 하나로 좁히면 공고 권한만 가진 사람이 공고 준비 상태를 못 보고,
    //   소속만 보면 쓸 일이 없는 사람에게까지 열린다.
    //   [J01] 소유자·adminIds·슈퍼관리자는 관계로 통과 — 역할 이름(BUSINESS_ADMIN)으로 플래그를 건너뛰지 않는다.
    const {bizData} = await authorizeBusiness(callerUid, businessId, {
      anyPerm: ["canManageTo", "canManageContract"],
      deniedMessage: "공고 또는 계약 관리 권한이 필요합니다.",
    });

    // 공고 gate 와 **같은 술어**를 쓴다 — 여기서만 다르게 판정하면
    // 화면은 준비됐다는데 서버는 막는 상태가 생긴다.
    const ready = await employerSealPresent(bizData, dbReadinessReader);

    // 날인 값·ownerId·owner 개인정보는 응답에도 로그에도 남기지 않는다.
    return {employerSealReady: ready};
}

// ── callableSaveUserSignature ────────────────────────────
// 근무자 사전 등록 서명 저장/삭제 — Admin SDK 경유로 signatureBase64 필드를 저장.
// firestore.rules에서 클라이언트 직접 쓰기를 차단하므로 반드시 이 CF 경유 필요.
// Input:  { signatureBase64: string|null }  (null = 삭제)
// Output: { success: true }
export const callableSaveUserSignature = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const uid = requireAuth(request);
    const {signatureBase64} = request.data as {signatureBase64: string | null};

    if (signatureBase64 !== null && signatureBase64 !== undefined) {
      // base64 500KB 원본 기준 → base64 문자열 최대 ~670KB (callableSaveSeal과 동일 기준)
      if (signatureBase64.length > 700000) {
        throw new HttpsError("invalid-argument", "이미지 크기가 너무 큽니다 (최대 500KB).");
      }
      const b64Body = signatureBase64.startsWith("data:") ? signatureBase64.split(",")[1] : signatureBase64;
      if (!b64Body || !/^[A-Za-z0-9+/]+=*$/.test(b64Body)) {
        throw new HttpsError("invalid-argument", "signatureBase64가 유효한 Base64 형식이 아닙니다.");
      }
      await db.collection("users").doc(uid).update({signatureBase64});
    } else {
      await db.collection("users").doc(uid).update({signatureBase64: admin.firestore.FieldValue.delete()});
    }

    return {success: true};
  }
);

// ── [GAP-CONTRACT-SIGNATURE-CREATOR-CLEANUP-RACE-01] 서명 artifact 격리 프리미티브 ──
//
// 이력:
//   3.5 create-only(ifGenerationMatch:0) — 패자가 승자를 덮어쓰지 못하게 함
//   3.6 createdByThisRequest — 회수(adopt)한 generation을 패자가 삭제하지 못하게 함
//   3.7 그러나 "내가 만든 generation"조차 안전한 삭제 근거가 되지 못한다:
//       A가 gen1을 만들고 B가 gen1을 회수해 TX를 커밋하면, A의 인프라 실패 cleanup이
//       B가 참조하는 승자 object를 삭제한다. 역순(A cleanup → B commit)이면
//       Firestore는 존재하지 않는 object의 URL/hash를 커밋한다.
//       Firestore와 Storage 사이에는 cross-service 트랜잭션이 없으므로
//       "참조 여부 확인 후 삭제"도 check-then-commit-then-delete race로 동일하게 깨진다.
//
// 해법: **결정적 공유 경로를 없앤다.** 요청마다 고유한 attempt 경로에 쓰면
//   artifact가 구조적으로 그 요청에만 속한다 — 공유가 없으므로 회수도, 경합도 없다.
//     contracts/{contractId}/attempts/{attemptId}/{filename}
//   · 승자 object는 다른 요청이 경로를 알 수 없어 덮어쓰거나 삭제할 수 없다
//   · 패자는 자기 attempt만 지우므로 소유권이 증명된다
//   · 바이트가 달라진 재시도도 새 attempt에 쓰므로 영구 잠금이 없다
//   · Firestore에 기록되는 URL/hash는 언제나 그 요청이 만든 바로 그 object를 가리킨다
//
// storage.rules 영향 없음: match /contracts/{contractId}/{allPaths=**} 가 이미 하위
//   전 경로에 read/update/delete = false를 적용하고 create는 어디서도 허용하지 않는다.
//   (CF는 Admin SDK라 rules 우회) 클라이언트는 Firestore의 URL 필드만 읽는다.

/** 요청 1회분 artifact 경로 prefix — 다른 요청과 절대 겹치지 않는다 */
function _newContractAttemptPrefix(contractId: string): string {
  return `contracts/${contractId}/attempts/${crypto.randomBytes(16).toString("hex")}`;
}

/** 서명 artifact 업로드 결과 — 이 요청 전용 object의 generation과 download token */
interface ContractArtifactUpload {
  path: string;
  generation: string;
  token: string;
}

/**
 * 이 요청 전용 attempt 경로에 artifact를 기록한다.
 *
 * 경로가 요청마다 고유하므로 덮어쓸 대상이 존재하지 않는다.
 * create-only precondition은 방어적으로 유지한다(경로 재사용 버그 조기 검출용).
 */
async function _saveContractArtifact(
  path: string,
  data: Buffer,
  contentType: string,
  /**
   * 영구 다운로드 토큰. **빈 문자열이면 심지 않는다.**
   *
   *   [R8P6-PDF-REMEDIATION] 계약서 PDF 는 토큰 없이 올린다 — 열람은
   *   `callableGetContractPdfSignedUrl` 이 그때의 권한을 확인한 뒤 15분
   *   Signed URL 로 내준다. 토큰을 심으면 그 URL 이 만료 없는 bearer 가 된다.
   *   Signed URL 은 Service Account 서명이라 토큰이 없어도 동작한다.
   */
  downloadToken: string,
): Promise<ContractArtifactUpload> {
  const file = admin.storage().bucket().file(path);
  await file.save(data, {
    contentType,
    ...(downloadToken.length > 0 ?
      {metadata: {metadata: {firebaseStorageDownloadTokens: downloadToken}}} :
      {}),
    preconditionOpts: {ifGenerationMatch: 0},
    // [R8-P6] resumable 업로드는 세션을 먼저 열고 본문을 보낸다 — 왕복이 하나 더 붙는다.
    //   서명 3KB 를 올리는 데 534ms 가 걸리고 있었고 그중 대부분이 그 왕복이었다.
    //   여기 들어오는 것은 서명 PNG(수 KB)와 계약 PDF(입력 상한 5MB)뿐이라
    //   한 번의 multipart 요청으로 보내는 편이 맞다. ifGenerationMatch 는 그대로 적용된다.
    resumable: false,
  });
  return {
    path,
    generation: String(file.metadata.generation ?? ""),
    token: downloadToken,
  };
}
/**
 * [bundle3 · 읽기 묶음] getMyContracts 의 handler 본문 — **옮기기만 했다**(본문 한 글자도 바꾸지 않음).
 *   개별 endpoint 와 callableGetReadBundle 이 같은 함수를 부른다(권한·검증·응답이 갈라지지 않게).
 * @param {CallableRequest} request 요청(auth · data 만 쓴다)
 * @return {Promise<unknown>} 기존 endpoint 응답 그대로
 */
// eslint-disable-next-line @typescript-eslint/no-explicit-any
async function srvHandleGetMyContracts(request: CallableRequest<any>) {
    const callerUid = requireAuth(request);
    return srvReadMyContracts(callerUid, request.data);
}
// [L9 · 판정289] getMyContracts 의 handler 본문 — 로직은 옮기기만 했다(들여쓰기·request.data → data 외 동일).
//   기존 endpoint 와 근로자 홈 묶음(callableGetWorkerHomeBundle)이 같은 helper 를 쓴다.
async function srvReadMyContracts(uid: string, data: unknown) {
  const {statusFilter, lastDocId, pageSize: rawPageSize = 20} = (data ?? {}) as {
    statusFilter?: string;
    lastDocId?: string;
    pageSize?: number;
  };
  const pageSize = Math.min(Math.max(1, rawPageSize ?? 20), 100); // SEC-21: 1~100 제한

  const VALID_CONTRACT_STATUSES = new Set([
    "pending_employer", "pending_worker", "active",
    "completed", "voided", "expired",
  ]);
  if (statusFilter && !VALID_CONTRACT_STATUSES.has(statusFilter)) {
    throw new HttpsError("invalid-argument", "유효하지 않은 statusFilter입니다.");
  }

  let q: FirebaseFirestore.Query = db
    .collection("employment_contracts")
    .where("workerId", "==", uid);
  if (statusFilter) {
    q = q.where("status", "==", statusFilter);
  }
  q = q.orderBy("createdAt", "desc").limit(pageSize + 1);

  if (lastDocId) {
    const lastSnap = await db.collection("employment_contracts").doc(lastDocId).get();
    if (!lastSnap.exists) {
      throw new HttpsError("invalid-argument", "유효하지 않은 커서입니다.");
    }
    // 타 사용자의 문서를 커서로 사용해 열람 범위를 우회하는 것 차단
    if (lastSnap.data()?.workerId !== uid) {
      throw new HttpsError("permission-denied", "접근 권한이 없는 커서입니다.");
    }
    q = q.startAfter(lastSnap);
  }

  const snap = await q.get();
  const hasMore = snap.docs.length > pageSize;
  const docs = hasMore ? snap.docs.slice(0, pageSize) : snap.docs;

  return {
    // [R8P6-PDF-REMEDIATION] 목록 응답에서 레거시 영구 URL 을 지운다.
    //   열람은 `callableGetContractPdfSignedUrl` 이 그때의 권한으로 낸다.
    //   `pdfAvailable` 로 "PDF 가 있다"만 알린다 — 목록 권한이 곧 열람 링크가
    //   되지 않게 한다.
    items: docs.map((d) => srvStripContractPdfUrl(d.id, d.data())),
    lastDocId: docs.length > 0 ? docs[docs.length - 1].id : null,
    hasMore,
  };
}

// ─── 2-B. 계약서 PDF Storage 경로 ───────────────────────────────────────────
//
// [R8P6-PDF-REMEDIATION] 계약서 PDF 는 영구 다운로드 토큰 URL 로 배포됐다.
//   그 URL 은 만료가 없고 로그인도 필요 없어서, 한 번 본 사람이 권한을 잃은
//   뒤에도 계속 열 수 있었다(에뮬레이터 실측: `read: if false` 인데 비로그인 200).
//   신분증·통장사본이 이미 끊은 결함이고, 계약서만 남아 있었다.
//
//   그래서 신규 계약은 토큰을 심지 않고 **경로만** 저장하고, 열람은 아래
//   `callableGetContractPdfSignedUrl` 이 **그때의 권한을 확인한 뒤** 짧은
//   Signed URL 로 내준다.

/** 계약서 artifact 경로의 모양 — attempt 경로만 유효하다. */
const SRV_CONTRACT_PDF_PATH_RE =
  /^contracts\/([A-Za-z0-9_-]{1,128})\/attempts\/[0-9a-f]{8,64}\/contract\.pdf$/;

/** 레거시(attempt 도입 전) 평면 경로. */
const SRV_CONTRACT_PDF_LEGACY_RE =
  /^contracts\/([A-Za-z0-9_-]{1,128})\/contract\.pdf$/;

/**
 * 저장된 경로가 **이 계약의** PDF 경로인지 확인한다.
 *
 *   경로를 클라이언트가 보내지 않더라도, Firestore 에 과거에 심어진 값이
 *   그대로 서명될 수 있다. 그래서 서명 직전에 모양과 소유를 함께 본다
 *   (`srvIsOwnedStoragePath` 와 같은 생각).
 *
 * @param {string} path Storage object 경로
 * @param {string} contractId 이 경로가 속해야 하는 계약 id
 * @return {boolean} 모양이 맞고 계약 id 가 일치하면 true
 */
function srvIsOwnedContractPdfPath(path: string, contractId: string): boolean {
  if (typeof path !== "string" || path.length === 0) return false;
  if (path.includes("..")) return false;
  const m = SRV_CONTRACT_PDF_PATH_RE.exec(path) ??
    SRV_CONTRACT_PDF_LEGACY_RE.exec(path);
  return m !== null && m[1] === contractId;
}

/**
 * 레거시 `pdfUrl` 에서 Storage 경로만 역산한다.
 *
 *   `https://firebasestorage.googleapis.com/v0/b/{bucket}/o/{encoded}?alt=media&token=…`
 *   꼴에서 `{encoded}` 만 떼어 디코딩한다. **토큰은 읽지도 로그에 남기지도 않는다.**
 *   모양이 다르면 null — 추측해서 다른 파일을 가리키지 않는다.
 *
 * @param {unknown} rawUrl Firestore 에 저장된 레거시 URL
 * @return {string | null} Storage 경로 또는 null
 */
function srvContractPdfPathFromLegacyUrl(rawUrl: unknown): string | null {
  if (typeof rawUrl !== "string" || rawUrl.length === 0) return null;
  const marker = "/o/";
  const i = rawUrl.indexOf(marker);
  if (i < 0) return null;
  const q = rawUrl.indexOf("?", i);
  const encoded = rawUrl.slice(i + marker.length, q < 0 ? undefined : q);
  if (encoded.length === 0) return null;
  try {
    return decodeURIComponent(encoded);
  } catch {
    return null;
  }
}

/**
 * [R8P6-PDF-REMEDIATION] 계약 목록 응답의 PDF 포인터를 정리한다.
 *
 *   목록은 "PDF 가 있는지"를 `pdfAvailable` 로 말한다. 실제 링크는
 *   `callableGetContractPdfSignedUrl` 이 열람 시점의 권한으로 낸다 —
 *   그래야 목록 권한이 곧 영구 열람 링크가 되지 않는다.
 *
 *   **`pdfStoragePath` 는 응답에서 뺀다.** 클라이언트가 경로를 들 이유가 없고
 *   (열람은 contractId 로만 요청한다), 경로가 접근 근거가 되어서도 안 된다.
 *
 *   **`pdfUrl` 은 전환 기간 동안 남긴다.** [REMEDIATION.2 §4]
 *     이 CF 를 쓰는 **구버전 앱**은 문서의 `pdfUrl` 로 PDF 를 연다. 여기서
 *     지우면 그 사용자들이 **이미 서명한 기존 계약서를 못 보게 된다** —
 *     보안 전환이 열람 권리를 깎는 것은 받아들일 수 없다.
 *     남겨 두는 것이 새 노출을 만들지도 않는다: 그 토큰은 레거시 이관
 *     (`callableMigrateContractPdfPaths`)이 끊기 전까지 어차피 살아 있다.
 *     이관이 끝나면 `pdfUrl` 필드 자체가 삭제되므로 **이 분기는 저절로 사라진다.**
 *     신규 계약에는 애초에 이 필드가 없다.
 *
 * @param {string} id 계약 문서 id
 * @param {FirebaseFirestore.DocumentData | undefined} raw 계약 문서 데이터
 * @return {Record<string, unknown>} 경로가 빠진 직렬화 결과
 */
function srvStripContractPdfUrl(
  id: string,
  raw: FirebaseFirestore.DocumentData | undefined,
): Record<string, unknown> {
  const data = serializeFirestoreData(raw ?? {}) as Record<string, unknown>;
  const legacyUrl = data["pdfUrl"];
  const storedPath = data["pdfStoragePath"];
  const available =
    (typeof legacyUrl === "string" && legacyUrl.trim().length > 0) ||
    (typeof storedPath === "string" && storedPath.trim().length > 0);
  delete data["pdfStoragePath"];

  // [R8P6-SIG-CUTOVER] 서명 PNG 도 PDF 와 같은 모양으로 내려준다.
  //
  //   경로는 보내지 않는다 — 클라이언트가 경로를 들고 있으면 그것을 접근 근거로
  //   삼으려는 유혹이 생기고, 열람은 `callableGetContractSignatureUrl` 이 그때의
  //   권한으로 결정해야 한다. 대신 **있다/없다**만 알려 준다: 서명란을 그릴지,
  //   PDF 에 서명을 넣어야 하는지 판단하는 데 그 사실만 필요하다.
  //
  //   `employerSignatureUrl`·`workerSignatureUrl` 은 단계 A 동안 **남겨 둔다**
  //   (구버전 앱이 그 필드로 서명을 그린다). 단계 C 에서 writer 가 멈추면
  //   신규 계약은 자연히 비고, 그때는 이 boolean 이 유일한 근거가 된다.
  const sigAvailable = (urlField: string, pathField: string): boolean => {
    const u = data[urlField];
    const p = data[pathField];
    return (typeof u === "string" && u.trim().length > 0) ||
      (typeof p === "string" && p.trim().length > 0);
  };
  const employerSignatureAvailable =
    sigAvailable("employerSignatureUrl", "employerSignatureStoragePath");
  const workerSignatureAvailable =
    sigAvailable("workerSignatureUrl", "workerSignatureStoragePath");
  delete data["employerSignatureStoragePath"];
  delete data["workerSignatureStoragePath"];

  return {
    id, ...data,
    pdfAvailable: available,
    employerSignatureAvailable,
    workerSignatureAvailable,
  };
}

// ─── 2-B-2. 레거시 계약 PDF 이관 ─────────────────────────────────────────────
//
// [R8P6-PDF-REMEDIATION.2] 신규 발급을 끊어도 **이미 발급된 토큰은 살아 있다.**
//   기존 계약을 옮기려면 네 가지가 각각 끝나야 하고, 그 네 가지는 서로 다른 사실이다:
//
//     ① pathAt       — `pdfStoragePath` 를 기록했다
//     ② revokedAt    — 그 object 의 다운로드 토큰을 비웠다
//     ③ verifiedAt   — 옛 토큰 URL 이 실제로 막혔음을 확인했다
//     ④ urlClearedAt — Firestore 의 레거시 `pdfUrl` 필드를 지웠다
//
//   `pdfStoragePath` 가 있다는 것만으로 이관 완료라고 보면 안 된다 — ①만 끝난
//   계약은 옛 링크가 그대로 열린다. 그래서 상태를 한 덩어리로 묶어 기록한다.
//
//   순서가 중요하다. ④를 먼저 하면 ①이 유실됐을 때 **경로를 되찾을 수단이 없다**
//   (레거시 URL 이 유일한 역산 근거다). 그래서 ①→②→③→④ 로만 진행한다.
//
//   ②가 실패하면 완료로 표시하지 않는다. 다음 회차가 ②부터 다시 한다.

/** 계약 PDF 이관 상태 — 네 단계를 각각 기록한다. */
interface ContractPdfMigrationState {
  pathAt?: admin.firestore.Timestamp | null;
  revokedAt?: admin.firestore.Timestamp | null;
  verifiedAt?: admin.firestore.Timestamp | null;
  urlClearedAt?: admin.firestore.Timestamp | null;
  lastError?: string | null;
}

/** 이관이 **끝났다**고 말할 수 있는 조건 — 네 단계 전부. */
function srvIsContractPdfMigrationComplete(
  raw: unknown,
): boolean {
  if (raw === null || typeof raw !== "object") return false;
  const m = raw as ContractPdfMigrationState;
  return !!(m.pathAt && m.revokedAt && m.verifiedAt && m.urlClearedAt);
}

/**
 * 계약 1건을 이관한다. **멱등**하며 중단된 지점부터 이어서 한다.
 *
 *   각 단계는 "이미 됐으면 건너뛴다". 그래서 같은 계약에 몇 번을 돌려도
 *   결과가 같고, 어느 단계에서 끊겨도 다음 회차가 그 자리에서 잇는다.
 *
 *   토큰 회수(②)가 실패하면 `revokedAt` 을 쓰지 않는다 — 완료로 보이지 않게
 *   하고 사유만 남긴다. ③은 ②가 끝난 뒤에만 의미가 있으므로 함께 건너뛴다.
 *
 *   PDF 바이트·`pdfHash`·서명·snapshot 은 건드리지 않는다. 파일도 지우지 않는다
 *   (법정 보존). 끊는 것은 **토큰 하나**다.
 *
 * @param {string} contractId 계약 id
 * @param {FirebaseFirestore.DocumentData} data 계약 문서 데이터
 * @param {boolean} dryRun true 면 쓰지 않고 판정만 돌려준다
 * @return {Promise<Record<string, unknown>>} 단계별 결과
 */
async function srvMigrateOneContractPdf(
  contractId: string,
  data: FirebaseFirestore.DocumentData,
  dryRun: boolean,
): Promise<Record<string, unknown>> {
  const prev = (data["pdfMigration"] ?? {}) as ContractPdfMigrationState;
  const legacyUrl = data["pdfUrl"];
  const storedPath = data["pdfStoragePath"];

  // 경로 결정 — 기록된 것이 우선, 없으면 레거시 URL 에서 역산.
  const path = typeof storedPath === "string" && storedPath.length > 0 ?
    storedPath : srvContractPdfPathFromLegacyUrl(legacyUrl);
  if (path === null) {
    return {contractId, skipped: "노 PDF — 경로를 알 수 없다"};
  }
  if (!srvIsOwnedContractPdfPath(path, contractId)) {
    // 다른 계약을 가리키는 경로는 **건드리지 않는다.** 잘못된 파일의 토큰을
    //   끊으면 멀쩡한 다른 계약의 링크가 죽는다.
    return {contractId, skipped: "경로 소유 불일치"};
  }

  const now = admin.firestore.Timestamp.now();
  const ref = db.collection("employment_contracts").doc(contractId);
  const next: ContractPdfMigrationState = {...prev};
  const steps: string[] = [];

  // ① 경로 기록 — 이미 있으면 건너뛴다.
  const needPath = !(typeof storedPath === "string" && storedPath.length > 0);
  if (needPath) {
    steps.push("path");
    if (!dryRun) {
      await ref.update({pdfStoragePath: path, "pdfMigration.pathAt": now});
    }
    next.pathAt = now;
  } else if (!prev.pathAt) {
    // 신규 계약처럼 애초에 경로로 저장된 건 — 기록 시각만 채운다.
    steps.push("pathAlreadyCanonical");
    if (!dryRun) await ref.update({"pdfMigration.pathAt": now});
    next.pathAt = now;
  }

  // ② 토큰 회수 — 실패하면 완료로 표시하지 않는다.
  let revokeError: string | null = null;
  if (!prev.revokedAt) {
    steps.push("revoke");
    if (!dryRun) {
      try {
        await admin.storage().bucket().file(path).setMetadata({
          metadata: {firebaseStorageDownloadTokens: ""},
        });
        await ref.update({"pdfMigration.revokedAt": now,
          "pdfMigration.lastError": null});
        next.revokedAt = now;
      } catch (e: unknown) {
        revokeError = e instanceof Error ? e.message : String(e);
        // 사유만 남긴다 — revokedAt 은 쓰지 않는다.
        await ref.update({"pdfMigration.lastError": `revoke: ${revokeError}`});
        console.error(`[migrateContractPdf] 토큰 회수 실패 — ${contractId}`);
        return {contractId, steps, revoked: false, complete: false,
          error: "revokeFailed"};
      }
    } else {
      next.revokedAt = now;
    }
  }

  // ③ 옛 링크 차단 확인 — ②가 끝난 뒤에만 의미가 있다.
  //    레거시 URL 이 없으면 확인할 대상이 없으므로 그대로 통과시킨다.
  if (!prev.verifiedAt) {
    steps.push("verify");
    if (!dryRun) {
      let blocked = true;
      if (typeof legacyUrl === "string" && legacyUrl.length > 0) {
        try {
          const res = await fetch(legacyUrl, {method: "GET"});
          blocked = res.status !== 200;
        } catch {
          // 네트워크 실패를 "막혔다"로 읽지 않는다 — 모르는 것이다.
          blocked = false;
        }
      }
      if (!blocked) {
        await ref.update({"pdfMigration.lastError": "verify: 옛 URL 이 아직 열린다"});
        console.error(`[migrateContractPdf] 옛 URL 차단 미확인 — ${contractId}`);
        return {contractId, steps, revoked: true, complete: false,
          error: "stillOpen"};
      }
      await ref.update({"pdfMigration.verifiedAt": now,
        "pdfMigration.lastError": null});
    }
    next.verifiedAt = now;
  }

  // ④ 레거시 URL 필드 정리 — **마지막**이다. 경로 역산 근거를 먼저 버리지 않는다.
  if (!prev.urlClearedAt) {
    steps.push("clearUrl");
    if (!dryRun) {
      await ref.update({
        pdfUrl: admin.firestore.FieldValue.delete(),
        "pdfMigration.urlClearedAt": now,
      });
    }
    next.urlClearedAt = now;
  }

  return {
    contractId, steps,
    complete: srvIsContractPdfMigrationComplete(next),
    dryRun,
  };
}

// ─── 2-B-2b. 레거시 서명 PNG 이관 ────────────────────────────────────────────
//
// [SIG-MIGRATION] PDF 토큰을 끊어도 **서명 PNG 는 그대로 열린다** — DEV 실측
//   (QA 계약의 PDF 영구 URL 200→403 뒤에도 서명 PNG 2개는 200 유지).
//   서명은 PDF 와 **다른 객체**이므로 별도 대상이다.
//
//   구조는 PDF 이관을 그대로 따른다(path → revoke → verify → clearUrl).
//   다만 역할이 둘이므로 **역할마다 독립된 상태**를 기록한다 —
//   employer 가 실패해도 worker 의 완료가 훼손되면 안 된다.
//
//     signatureMigration: {
//       employer: {pathAt, revokedAt, verifiedAt, urlClearedAt, lastError},
//       worker:   { … 같은 모양 … },
//     }
//
//   새 상태 모델을 따로 만들지 않고 `ContractPdfMigrationState` 를 재사용한다 —
//   네 단계의 의미가 같기 때문이다.

/** 서명 역할 — 경로·필드·상태가 모두 이 둘로만 갈린다. */
const SRV_SIG_ROLES = ["employer", "worker"] as const;
type SrvSigRole = (typeof SRV_SIG_ROLES)[number];

/**
 * 그 역할의 URL·경로 필드 이름.
 *
 * @param {SrvSigRole} role "employer" 또는 "worker"
 * @return {{urlField: string, pathField: string}} 계약 문서의 필드 이름 두 개
 */
function srvSigFields(role: SrvSigRole): {urlField: string; pathField: string} {
  return role === "employer" ?
    {urlField: "employerSignatureUrl",
      pathField: "employerSignatureStoragePath"} :
    {urlField: "workerSignatureUrl",
      pathField: "workerSignatureStoragePath"};
}

/**
 * 그 역할의 이관이 **끝났다**고 말할 수 있는 조건 — 네 단계 전부.
 *
 * @param {unknown} raw 계약 문서의 `signatureMigration` 값
 * @param {SrvSigRole} role "employer" 또는 "worker"
 * @return {boolean} 네 시각이 모두 있으면 true
 */
function srvIsContractSigMigrationComplete(
  raw: unknown, role: SrvSigRole,
): boolean {
  if (raw === null || typeof raw !== "object") return false;
  const byRole = (raw as Record<string, unknown>)[role];
  return srvIsContractPdfMigrationComplete(byRole);
}

/**
 * 서명 PNG **1개**(계약 1건 × 역할 1개)의 영구 토큰을 이관한다.
 *
 *   PDF 와 같은 불변식을 지킨다:
 *     ① 경로를 먼저 기록한다(레거시는 URL 에서 역산 — 토큰은 쓰지 않는다)
 *     ② 회수가 성공해야 `revokedAt`
 *     ③ 옛 URL 이 실제로 막혀야 `verifiedAt`
 *     ④ 확인이 끝난 뒤에만 URL 필드를 지운다(먼저 지우면 역산 근거를 잃는다)
 *
 * @param {string} contractId 계약 id
 * @param {FirebaseFirestore.DocumentData} data 계약 문서
 * @param {SrvSigRole} role "employer" 또는 "worker"
 * @param {boolean} dryRun true 면 아무것도 쓰지 않는다
 * @return {Promise<Record<string, unknown>>} 단계·완료 여부
 */
async function srvMigrateOneContractSignature(
  contractId: string,
  data: FirebaseFirestore.DocumentData,
  role: SrvSigRole,
  dryRun: boolean,
): Promise<Record<string, unknown>> {
  const {urlField, pathField} = srvSigFields(role);
  const allMig = (data["signatureMigration"] ?? {}) as Record<string, unknown>;
  const prev = (allMig[role] ?? {}) as ContractPdfMigrationState;
  const legacyUrl = data[urlField];
  const storedPath = data[pathField];

  const path = typeof storedPath === "string" && storedPath.length > 0 ?
    storedPath : srvContractPdfPathFromLegacyUrl(legacyUrl);
  if (path === null) {
    // 서명이 아직 없는 계약(예: pending_employer 의 worker)은 **오류가 아니다**.
    return {contractId, role, skipped: "서명 없음 — 경로를 알 수 없다"};
  }
  // 모양·계약·역할이 **모두** 맞아야 한다. 역할이 뒤바뀐 경로는 거부한다.
  if (!srvIsOwnedContractSigPath(path, contractId, role)) {
    return {contractId, role, skipped: "경로 소유·역할 불일치"};
  }

  const now = admin.firestore.Timestamp.now();
  const ref = db.collection("employment_contracts").doc(contractId);
  const next: ContractPdfMigrationState = {...prev};
  const steps: string[] = [];
  const key = (f: string) => `signatureMigration.${role}.${f}`;

  // ① 경로 기록
  const needPath = !(typeof storedPath === "string" && storedPath.length > 0);
  if (needPath) {
    steps.push("path");
    if (!dryRun) {
      await ref.update({[pathField]: path, [key("pathAt")]: now});
    }
    next.pathAt = now;
  } else if (!prev.pathAt) {
    steps.push("pathAlreadyCanonical");
    if (!dryRun) await ref.update({[key("pathAt")]: now});
    next.pathAt = now;
  }

  // ② 토큰 회수 — 실패하면 완료로 표시하지 않는다.
  if (!prev.revokedAt) {
    steps.push("revoke");
    if (!dryRun) {
      try {
        await admin.storage().bucket().file(path).setMetadata({
          metadata: {firebaseStorageDownloadTokens: ""},
        });
        await ref.update({[key("revokedAt")]: now, [key("lastError")]: null});
        next.revokedAt = now;
      } catch (e: unknown) {
        const msg = e instanceof Error ? e.message : String(e);
        await ref.update({[key("lastError")]: `revoke: ${msg}`});
        console.error(
          `[migrateContractSig] 토큰 회수 실패 — ${contractId}/${role}`);
        return {contractId, role, steps, revoked: false, complete: false,
          error: "revokeFailed"};
      }
    } else {
      next.revokedAt = now;
    }
  }

  // ③ 옛 링크 차단 확인
  if (!prev.verifiedAt) {
    steps.push("verify");
    if (!dryRun) {
      let blocked = true;
      if (typeof legacyUrl === "string" && legacyUrl.length > 0) {
        try {
          const res = await fetch(legacyUrl, {method: "GET"});
          blocked = res.status !== 200;
        } catch {
          // 네트워크 실패를 "막혔다"로 읽지 않는다 — 모르는 것이다.
          blocked = false;
        }
      }
      if (!blocked) {
        await ref.update({[key("lastError")]: "verify: 옛 URL 이 아직 열린다"});
        console.error(
          `[migrateContractSig] 옛 URL 차단 미확인 — ${contractId}/${role}`);
        return {contractId, role, steps, revoked: true, complete: false,
          error: "stillOpen"};
      }
      await ref.update({[key("verifiedAt")]: now, [key("lastError")]: null});
    }
    next.verifiedAt = now;
  }

  // ④ 레거시 URL 필드 정리 — 마지막이다.
  if (!prev.urlClearedAt) {
    steps.push("clearUrl");
    if (!dryRun) {
      await ref.update({
        [urlField]: admin.firestore.FieldValue.delete(),
        [key("urlClearedAt")]: now,
      });
    }
    next.urlClearedAt = now;
  }

  return {
    contractId, role, steps,
    complete: srvIsContractPdfMigrationComplete(next),
    dryRun,
  };
}

// ─── 2-D. callableGetContractSignatureUrl ───────────────────────────────────
//
// 입력: { contractId, role: "employer" | "worker" }
// 출력: { signedUrl, expiresInSeconds }
//
// [R8P6-SIG-REMEDIATION §3] 서명 PNG 도 계약 PDF 와 같은 결함을 갖고 있었다 —
//   `employerSignatureUrl`·`workerSignatureUrl` 이 만료 없는 bearer 였다.
//   서명 이미지 하나로도 그 사람의 필체가 그대로 나간다.
//
//   인가는 계약 PDF 와 **같은 한 벌**이다(계약 당사자 / `assertBizAdmin` +
//   `canManageContract` / SUPER_ADMIN). 같은 계약에 대해 PDF 는 열리고 서명은
//   막히는(또는 반대의) 상태가 생기지 않게 한다.
//
// [수명] PDF 와 같은 15분. 이 callable 이 보장하는 것은 발급 시점의 권한 확인과
//   만료 제한이며, 즉시 회수가 아니다.
const SRV_SIG_PATH_RE =
  /^contracts\/([A-Za-z0-9_-]{1,128})\/attempts\/[0-9a-f]{8,64}\/signature_(employer|worker)\.png$/;
const SRV_SIG_LEGACY_RE =
  /^contracts\/([A-Za-z0-9_-]{1,128})\/signature_(employer|worker)\.png$/;

/**
 * 저장된 경로가 **이 계약의 그 역할** 서명 경로인지 확인한다.
 *
 * @param {string} path Storage object 경로
 * @param {string} contractId 이 경로가 속해야 하는 계약 id
 * @param {string} role "employer" 또는 "worker"
 * @return {boolean} 모양·계약·역할이 모두 맞으면 true
 */
function srvIsOwnedContractSigPath(
  path: string, contractId: string, role: string,
): boolean {
  if (typeof path !== "string" || path.length === 0) return false;
  if (path.includes("..")) return false;
  const m = SRV_SIG_PATH_RE.exec(path) ?? SRV_SIG_LEGACY_RE.exec(path);
  return m !== null && m[1] === contractId && m[2] === role;
}

const CONTRACT_ATTENDANCE_BLOCK_MESSAGE =
  "이 근무일은 노쇼·결근으로 기록되어 계약서를 발행할 수 없습니다. " +
  "근태 기록이 잘못됐다면 근태를 먼저 수정해 주세요.";

/**
 * [NOSHOW-CONTRACT-GUARD] 새 계약에 담기는 지원서들 — 주 지원서 + contractData.applicationIds.
 *   applicationIds 는 클라이언트 값이다. 존재하는 지원서만 판정 재료로 읽는다
 *   (없는 id 의 처리는 이 가드의 범위 밖 — 기존 동작 그대로).
 *
 * @param {string} primaryId 주 지원서 ID
 * @param {admin.firestore.DocumentData} primaryData 주 지원서 데이터
 * @param {Record<string, unknown>} contractData 클라이언트 계약 데이터
 * @param {FirebaseFirestore.Transaction|undefined} tx 있으면 트랜잭션 읽기
 * @return {Promise<Array<[string, admin.firestore.DocumentData]>>} [id, data] 목록
 */
async function srvContractIssueApps(
  primaryId: string,
  primaryData: admin.firestore.DocumentData,
  contractData: Record<string, unknown>,
  tx?: FirebaseFirestore.Transaction
): Promise<Array<[string, admin.firestore.DocumentData]>> {
  const out: Array<[string, admin.firestore.DocumentData]> = [[primaryId, primaryData]];
  const extra = Array.isArray(contractData["applicationIds"]) ?
    [...new Set((contractData["applicationIds"] as unknown[])
      .filter((x): x is string => typeof x === "string" && x.length > 0 && x !== primaryId))] :
    [];
  for (const id of extra) {
    const ref = db.collection("applications").doc(id);
    const snap = tx ? await tx.get(ref) : await ref.get();
    if (snap.exists) out.push([id, snap.data()!]);
  }
  return out;
}

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  srvHandleGetEmployerSealReadiness,
  srvHandleGetMyContracts,
  srvReadMyContracts,
  srvArchiveFenceRefs,
  srvAssertArchiveContractFenceInTx,
  _newContractAttemptPrefix,
  ContractArtifactUpload,
  _saveContractArtifact,
  srvIsOwnedContractPdfPath,
  srvContractPdfPathFromLegacyUrl,
  srvStripContractPdfUrl,
  srvIsContractPdfMigrationComplete,
  srvMigrateOneContractPdf,
  SRV_SIG_ROLES,
  SrvSigRole,
  srvSigFields,
  srvIsContractSigMigrationComplete,
  srvMigrateOneContractSignature,
  srvIsOwnedContractSigPath,
  CONTRACT_ATTENDANCE_BLOCK_MESSAGE,
  srvContractIssueApps,
};
