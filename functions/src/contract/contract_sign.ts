// contract/contract_sign.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-04 S2-분할 · contract/contracts.ts 에서 나눔).
import {HttpsError} from "firebase-functions/v2/https";
import * as admin from "firebase-admin";
import * as crypto from "crypto";
import {getSubAdminsWithPermission, requireAuth, authorizeBusiness} from "../common/guard";
import {ARCHIVE_FENCE_MESSAGE} from "../common/business";
import {onCall, srvDeletionBarrierExistsInTx} from "../common/callable";
import {
  srvAppEligibleForContractIssue,
  srvContractBlockedByAttendance,
  srvIssuedContractExists,
} from "../common/contract";
import {db} from "../common/firebase";
import {
  NOTIF_JOB_COL,
  srvActivationGeneration,
  srvNotificationJobDoc,
  srvPersistNotificationWithId,
} from "../common/notify";
import {srvReadPaySchedule} from "../common/payroll";
import {
  srvArchiveFenceRefs,
  srvAssertArchiveContractFenceInTx,
  _newContractAttemptPrefix,
  ContractArtifactUpload,
  _saveContractArtifact,
  srvHandleGetMyContracts,
  CONTRACT_ATTENDANCE_BLOCK_MESSAGE,
  srvContractIssueApps,
} from "./contracts";

/**
 * 이 요청이 만든 attempt artifact를 정리한다.
 *
 * 경로 자체가 이 요청 전용이므로 다른 요청이 참조하는 object를 건드릴 수 없다.
 * generation precondition은 이중 방어로 유지한다.
 * upload가 null이면(=업로드 미도달) 아무것도 하지 않는다.
 */
async function _deleteOwnAttemptArtifact(
  upload: ContractArtifactUpload | null,
): Promise<void> {
  if (!upload || !upload.generation) return;
  try {
    await admin.storage().bucket().file(upload.path)
      .delete({ifGenerationMatch: upload.generation});
  } catch (err) {
    console.warn(
      `⚠️ [SIG-ATTEMPT-CLEANUP] attempt artifact 정리 실패 — ${upload.path}#${upload.generation}:`,
      err);
  }
}

// ── callableFinalizeWorkerSignature ─────────────────────
// 근무자 서명 완료 + application CONTRACT_PENDING→CONFIRMED 원자 처리
// [SEC-CONTRACT-H1] firestore.rules에서 클라이언트 직접 전이 차단 — CF Admin SDK 전용 경로.
// [SEC-CONTRACT-PDF-HASH] CF가 Storage에서 PDF를 직접 다운로드 → SHA-256(pdfHash) 계산 →
//   pdfUrl + pdfHash를 Firestore에 저장. 클라이언트가 pdfUrl을 전달하지 않으므로
//   조작된 URL·다른 파일로 교체 불가.
//   한계: PDF 내용 자체는 클라이언트 ContractPdfBuilder 생성 — 서버 사이드 PDF 생성 시 완전 차단.
//   현재 설계: pdfHash와 Firestore articles를 대조하면 향후 분쟁 시 불일치 감지 가능.
// [NOTE-DELETE-RULES] storage.rules contracts/ 경로는 allow delete: if false.
//   CF 실패 시 클라이언트 롤백 불가 → 이 함수 내부에서 Admin SDK로 직접 정리.
// Input:  { contractId, signatureBase64: string, pdfBase64: string }
// Output: { success: true, pdfUrl: string, sigUrl: string }
/**
 * [R8-P3B] 근로계약 서명 완료 알림 — 관리자 + canManageContract 서브어드민.
 *
 *   예전에는 클라이언트가 CF 응답을 받은 뒤 createNotification 을 관리자
 *   수만큼 **다시** 호출했다. 서명 화면은 그 왕복을 기다렸고(관리자 1명당
 *   callable 1회, DEV 실측 왕복 하나가 500ms대), 응답을 받은 직후 앱이
 *   죽으면 알림은 영구히 사라졌다. 사업주 서명 경로는 이미 같은 이유로
 *   CF 안으로 옮겨져 있다 — 이쪽만 남아 있었다.
 *
 *   수신자 범위는 그대로다: businesses.adminIds(비었으면 ownerId) +
 *   canManageContract 서브어드민(관리자와 겹치면 제외). 기존에는 관리자
 *   수만큼 팬아웃이 반복돼 서브어드민에게 중복 알림이 쌓였는데, 여기서는
 *   한 번만 해석한다.
 *
 *   문서 id 를 계약·수신자로 고정해 재시도에도 같은 알림이 두 번 쌓이지
 *   않는다(callableApproveApplicationForReview 와 같은 방식).
 *   FCM 은 onNotificationCreated 트리거가 보낸다 — 여기서는 문서만 쓴다.
 *
 * @param {object} args contractId / businessId / applicationId / workerName
 * @return {Promise<void>} 실패해도 서명 자체에는 영향이 없다
 */
async function srvNotifyContractSigned(args: {
  contractId: string;
  businessId: string;
  applicationId: string;
  workerName: string;
}): Promise<void> {
  const {contractId, businessId, applicationId, workerName} = args;
  if (!businessId) {
    console.error(
      `⚠️ [contractSigned] businessId 없음 — contract=${contractId}`);
    return;
  }
  const [bizSnap, subAdminIds] = await Promise.all([
    db.collection("businesses").doc(businessId).get(),
    getSubAdminsWithPermission(businessId, "canManageContract"),
  ]);
  const bizData = bizSnap.data();
  let adminIds: string[] = (bizData?.adminIds as string[] | undefined) ?? [];
  if (adminIds.length === 0) {
    const owner = bizData?.ownerId as string | undefined;
    if (owner) adminIds = [owner];
  }
  const recipients = [
    ...adminIds,
    ...subAdminIds.filter((id) => !adminIds.includes(id)), // srv-common-ok: 알림 수신자 중복 제거(인가 아님)
  ];
  if (recipients.length === 0) {
    console.error(
      `⚠️ [contractSigned] 수신자 없음 — businessId=${businessId}`);
    return;
  }
  const payload = {
    type: "contractSigned",
    title: "계약서 서명 완료",
    body: `${workerName}님이 근로계약서 서명을 완료했어요.`,
    data: {contractId, applicationId, businessId, screen: "contractSigned"},
    category: "admin",
    isRead: false,
    createdAt: admin.firestore.Timestamp.now(),
  };
  const results = await Promise.allSettled(recipients.map((uid) =>
    srvPersistNotificationWithId(uid, `contract_signed_${contractId}_${uid}`, {...payload, userId: uid})));
  results.forEach((r, i) => {
    if (r.status !== "rejected") return;
    // 이미 있는 문서 = 같은 서명에 대한 재시도다. 두 번 쌓지 않는 것이 의도다.
    if ((r.reason as {code?: number})?.code === 6) return;
    console.error(
      `⚠️ [contractSigned] 알림 저장 실패 uid=${recipients[i]} ` +
      `contract=${contractId}:`, r.reason);
  });
}

/**
 * [12-06 감사2 P1] 사업주 서명이 끝났는가 — URL(단계 A 호환) 또는 저장 경로(단계 B 이후 정본) 중 하나라도 비어 있지 않으면 true.
 * @param {FirebaseFirestore.DocumentData} d 계약서 문서
 * @return {boolean} 서명 근거가 있으면 true
 */
function srvHasEmployerSignature(d: FirebaseFirestore.DocumentData): boolean {
  const ok = (v: unknown) => typeof v === "string" && v.trim().length > 0;
  return ok(d["employerSignatureUrl"]) || ok(d["employerSignatureStoragePath"]);
}

export const callableFinalizeWorkerSignature = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const uid = requireAuth(request);

    const {contractId, signatureBase64, pdfBase64} = request.data;
    if (!contractId || typeof contractId !== "string") {
      throw new HttpsError("invalid-argument", "contractId가 필요합니다.");
    }
    if (!signatureBase64 || typeof signatureBase64 !== "string" || signatureBase64.length > 500_000) {
      throw new HttpsError("invalid-argument", "signatureBase64가 필요하거나 너무 큽니다 (최대 375KB).");
    }
    if (!pdfBase64 || typeof pdfBase64 !== "string" || pdfBase64.length > 6_700_000) {
      throw new HttpsError("invalid-argument", "pdfBase64가 필요하거나 너무 큽니다 (최대 5MB).");
    }

    // [R8-P6] 단계별 소요 — 어디서 기다리는지 로그 한 줄로 남긴다. 개인정보는 담지 않는다.
    const _t = {
      start: Date.now(), prev: Date.now(),
      lap: {} as Record<string, number>,
    };
    const _mark = (k: string) => {
      const now = Date.now();
      _t.lap[k] = now - _t.prev;
      _t.prev = now;
    };
    const bucket = admin.storage().bucket();
    const signatureBytes = Buffer.from(signatureBase64, "base64");
    const computedSigHash = crypto.createHash("sha256").update(signatureBytes).digest("hex");
    const pdfBytes = Buffer.from(pdfBase64, "base64");
    const pdfHash = crypto.createHash("sha256").update(pdfBytes).digest("hex");
    _mark("decode");

    let archiveFenceRefs = new Map<string, FirebaseFirestore.DocumentReference[]>();
    // ═══════════════════════════════════════════════════════════
    // [GAP-CONTRACT-SIGNATURE-STORAGE-PREAUTH-01] 사전 인가 — Storage 부작용 이전
    // ───────────────────────────────────────────────────────────
    // employer 서명 CF와 동일 패턴. contractId가 caller payload이고 경로가 결정적이므로
    // 검증 이전 업로드는 타인 계약서의 signature_worker.png / contract.pdf 를 덮어쓰고,
    // 뒤따르는 _cleanupContractFiles가 원본(완료된 계약 PDF 포함)을 삭제할 수 있었다.
    // 동일 검증이 트랜잭션 내부에도 유지된다(TOCTOU 최종 권위). 새 정책 추가 없음.
    // ═══════════════════════════════════════════════════════════
    {
      const preSnap = await db.collection("employment_contracts").doc(contractId).get();
      if (!preSnap.exists) throw new HttpsError("not-found", "계약서를 찾을 수 없습니다.");
      const preData = preSnap.data()!;
      if (preData["workerId"] !== uid) {
        throw new HttpsError("permission-denied", "본인의 계약서만 서명할 수 있습니다.");
      }
      const preStatus = preData["status"] as string;
      if (preStatus !== "pending_worker") {
        throw new HttpsError("failed-precondition", `서명할 수 없는 계약서 상태입니다: ${preStatus}`);
      }
      if (preData["workerSignatureUrl"]) {
        throw new HttpsError("failed-precondition", "이미 근무자 서명이 완료된 계약서입니다.");
      }
      // [12-06 감사2 P1] 사업주 서명 = URL 또는 저장 경로(단계 C 에서 URL writer 가 멈춰도 서명 완료를 알아본다 · 읽기 쪽 sigAvailable 과 같은 기준).
      if (!srvHasEmployerSignature(preData)) {
        throw new HttpsError("failed-precondition", "사업주 서명이 완료되지 않은 계약서입니다.");
      }
      // [ARCHIVE-SEQ-FENCE] 닫힌 사업장이면 실근무 ref 를 미리 모은다(트랜잭션 판정 재료).
      const preAppIds: string[] = Array.isArray(preData["applicationIds"]) ?
        (preData["applicationIds"] as string[]) :
        (preData["applicationId"] ? [preData["applicationId"] as string] : []);
      archiveFenceRefs = await srvArchiveFenceRefs(
        (preData["businessId"] as string | undefined) ?? "", preAppIds);
    }
    _mark("precheck");

    // ── 서명 이미지 업로드 (Admin SDK — storage rules: if false)
    // [CREATOR-CLEANUP-RACE-01] 이 요청 전용 attempt 경로 — 두 artifact가 한 attempt에 속한다.
    //   경로가 고유하므로 동시 요청끼리 덮어쓰거나 서로의 object를 삭제할 수 없다.
    const attemptPrefix = _newContractAttemptPrefix(contractId);
    const sigStoragePath = `${attemptPrefix}/signature_worker.png`;
    const pdfStoragePath = `${attemptPrefix}/contract.pdf`;
    let sigUpload: ContractArtifactUpload | null = null;
    let pdfUpload: ContractArtifactUpload | null = null;
    let sigUrl: string;
    // [R8P6-PDF-REMEDIATION] 경로가 canonical 이고, 레거시 URL 은 전환 기간용이다.
    let computedPdfPath: string;
    // [STAGE-C-SWITCH] 단계 C 에서 이 변수와 그 쓰임을 모두 지운다.
    let computedPdfUrl: string;
    // [R8-P6] 서명과 PDF 를 동시에 올린다.
    //   둘은 같은 attempt 경로 아래 서로 다른 파일이고, 어느 쪽도 상대의 결과를 쓰지 않는다.
    //   Firestore 는 둘 다 성공한 뒤에야 건드리므로 계약 상태 순서는 그대로다.
    //   순차로 올릴 때 각각 500ms 대였고 그 둘이 서버 시간의 대부분이었다.
    {
      const [sigRes, pdfRes] = await Promise.allSettled([
        _saveContractArtifact(sigStoragePath, signatureBytes, "image/png",
          crypto.randomBytes(16).toString("hex")),
        // ╔═══════════════════════════════════════════════════════════════╗
        // ║ [STAGE-C-SWITCH] 영구 토큰 발급을 멈추는 **유일한 지점**         ║
        // ║                                                               ║
        // ║  지금(단계 A): 토큰을 심는다 — 구버전 앱이 `pdfUrl` 로 신규       ║
        // ║    계약서를 열 수 있어야 한다. 끊으면 업데이트 전 사용자가        ║
        // ║    **방금 서명한 자기 계약서**를 못 본다.                        ║
        // ║  단계 C: 아래 인자를 `""` 로 바꾸면 token-free writer 가 된다.    ║
        // ║    조건 — min_version 상향으로 구버전 접근이 끝난 뒤.             ║
        // ║  그때 `computedPdfUrl` 쓰기와 응답 필드도 함께 지운다             ║
        // ║  (같은 주석 표지 [STAGE-C-SWITCH] 로 세 곳을 묶어 두었다).        ║
        // ╚═══════════════════════════════════════════════════════════════╝
        _saveContractArtifact(pdfStoragePath, pdfBytes, "application/pdf",
          crypto.randomBytes(16).toString("hex")),
      ]);
      sigUpload = sigRes.status === "fulfilled" ? sigRes.value : null;
      pdfUpload = pdfRes.status === "fulfilled" ? pdfRes.value : null;
      // 한쪽만 성공했으면 그 한쪽을 지운다 — 순차 판과 같은 정리 결과.
      if (sigRes.status !== "fulfilled" || pdfRes.status !== "fulfilled") {
        await _deleteOwnAttemptArtifact(sigUpload);
        await _deleteOwnAttemptArtifact(pdfUpload);
        if (sigRes.status !== "fulfilled") {
          throw new HttpsError("internal", "서명 이미지 업로드에 실패했습니다.");
        }
        throw new HttpsError("internal", "PDF 업로드에 실패했습니다.");
      }
      const base = `https://firebasestorage.googleapis.com/v0/b/${bucket.name}/o/`;
      const tokenUrl = (p: string, t: string) =>
        `${base}${encodeURIComponent(p)}?alt=media&token=${t}`;
      sigUrl = tokenUrl(sigStoragePath, sigRes.value.token);
      // [R8P6-PDF-REMEDIATION / 단계 A] 경로와 레거시 URL 을 **함께** 들고 간다.
      //   경로 = 신규 앱의 Signed URL 발급 근거 (canonical)
      //   URL  = 구버전 앱의 열람 수단 (전환 기간 한정)
      // [STAGE-C-SWITCH] 단계 C 에서는 아래 URL 조립을 지운다.
      computedPdfPath = pdfStoragePath;
      computedPdfUrl = tokenUrl(pdfStoragePath, pdfRes.value.token);
    }
    _mark("uploads");

    const contractRef = db.collection("employment_contracts").doc(contractId);
    // 트랜잭션 재시도 시 동일 타임스탬프 보장 (Timestamp.now()는 재시도마다 달라짐)
    const signedAt = admin.firestore.Timestamp.now();
    // [R8-P3B] 커밋 뒤 보낼 알림의 재료 — 트랜잭션 안에서 읽은 값으로 채운다.
    let signedBizId = "";
    let signedApplicationId = "";
    let signedWorkerName = "";

    // [PII-B4-R1] 서명자 신분증 등록 여부 조회 제거 — auto-grant가 없어져
    //   더 이상 필요하지 않다.

    try {
      await db.runTransaction(async (tx) => {
        const snap = await tx.get(contractRef);
        if (!snap.exists) {
          throw new HttpsError("not-found", "계약서를 찾을 수 없습니다.");
        }
        const data = snap.data()!;

        // 본인 계약서 검증 (타인 계약서 서명 차단)
        if (data["workerId"] !== uid) {
          throw new HttpsError("permission-denied", "본인의 계약서만 서명할 수 있습니다.");
        }

        // [STATUS-WHITELIST-FIX] 화이트리스트 방식 — pending_worker 상태에서만 서명 허용
        // 블랙리스트(voided/completed/pending_employer)는 신규 status 추가 시 누락 위험
        const status = data["status"] as string;
        if (status !== "pending_worker") {
          throw new HttpsError("failed-precondition", `서명할 수 없는 계약서 상태입니다: ${status}`);
        }
        if (data["workerSignatureUrl"]) {
          throw new HttpsError("failed-precondition", "이미 근무자 서명이 완료된 계약서입니다.");
        }
        // [BUG-3] pending_worker 상태가 employer 서명 완료를 묵시적으로 보장하지만,
        // 단일 방어선 — 명시적으로 검증해 향후 상태 전이 변경에도 안전하게 방어
        if (!srvHasEmployerSignature(data)) {
          throw new HttpsError("failed-precondition", "사업주 서명이 완료되지 않은 계약서입니다.");
        }

        // applications CONTRACT_PENDING → CONFIRMED (Admin SDK 전용 경로)
        // 레거시 계약서(applicationId 단건 필드)와 신규(applicationIds 배열) 모두 지원
        const applicationIds: string[] = Array.isArray(data["applicationIds"])
          ? (data["applicationIds"] as string[])
          : (data["applicationId"] ? [data["applicationId"] as string] : []);
        const contractBizId = data["businessId"] as string | undefined;
        // [R8-P3B] 재시도되면 마지막 시도의 값이 남는다 — 커밋된 값과 같다.
        signedBizId = contractBizId ?? "";
        signedApplicationId =
          (data["applicationId"] as string | undefined) ??
          applicationIds[0] ?? "";
        signedWorkerName =
          ((data["snapshot"] as Record<string, unknown> | undefined)?.[
            "workerName"] as string | undefined) ?? "";
        const appRefs = applicationIds.map((id) => db.collection("applications").doc(id));

        // [TX-READ-BEFORE-WRITE] Firestore 트랜잭션 규칙: 모든 읽기는 쓰기 전에 완료해야 함.
        // appSnaps를 contractRef 쓰기 이전에 일괄 읽어 규칙 준수.
        const appSnaps = await Promise.all(appRefs.map((ref) => tx.get(ref)));
        // [판정296 §2-5] 탈퇴 freeze 를 같은 거래에서 본다 — freeze 전에 이미 들어온 서명 요청도 freeze 뒤에는 커밋하지 않는다
        //   (공통 진입 판정은 입장만 막는다). freeze 거래가 같은 tombstone 문서를 쓰므로 겹치면 재실행에서 본다.
        if (await srvDeletionBarrierExistsInTx(tx, uid)) {
          throw new HttpsError("failed-precondition", "탈퇴가 진행 중인 계정은 계약서에 서명할 수 없습니다.",
            {code: "ACCOUNT_DELETING"});
        }
        // [AUD-2 K-2] 계약이 pending_worker 여도 연결 지원서가 이미 취소·거절됐으면 서명으로 '완료' 를 만들지 않는다 —
        //   사업주 서명(FinalizeEmployerSignature)과 같은 판정: 같은 근로자 · 확정 계열(CONFIRMED/CONTRACT_PENDING)만.
        // [판정296 §2-5] + 연결 지원서 사업장 == 계약 사업장 · 계약이 기록한 활성 세대(applicationActivationGenerations)가 있으면 같은 세대.
        //   (취소 뒤 재지원으로 되살아난 새 활성화를 옛 계약 서명이 확정하지 않는다 · 기록 없는 옛 계약은 세대 대조 생략)
        const genMap = (data["applicationActivationGenerations"] && typeof data["applicationActivationGenerations"] === "object") ?
          data["applicationActivationGenerations"] as Record<string, unknown> : null;
        for (const s2 of appSnaps) {
          if (!s2.exists || s2.get("uid") !== uid ||
              !["CONFIRMED", "CONTRACT_PENDING"].includes((s2.get("status") as string | undefined) ?? "")) {
            throw new HttpsError("failed-precondition", "해당 근무가 더 이상 진행 중이 아니라 서명할 수 없습니다.",
              {code: "APPLICATION_NOT_ACTIVE", applicationId: s2.id});
          }
          if (contractBizId && s2.get("businessId") !== contractBizId) {
            throw new HttpsError("failed-precondition", "해당 근무가 더 이상 진행 중이 아니라 서명할 수 없습니다.",
              {code: "APPLICATION_NOT_ACTIVE", applicationId: s2.id, reason: "BUSINESS"});
          }
          if (genMap && typeof genMap[s2.id] === "number" && genMap[s2.id] !== srvActivationGeneration(s2.data())) {
            throw new HttpsError("failed-precondition", "해당 근무가 더 이상 진행 중이 아니라 서명할 수 없습니다.",
              {code: "APPLICATION_NOT_ACTIVE", applicationId: s2.id, reason: "GENERATION"});
          }
        }
        // [ARCHIVE-SEQ-FENCE] 운영 종료 사업장: CONTRACT_PENDING → CONFIRMED 금지.
        //   허용은 시작해 보존된 CONFIRMED 의 계약 마무리뿐(아래 루프는 CONFIRMED 를 건드리지 않는다).
        //   판정 대상은 아래 루프가 상태를 바꿀 수 있는 지원서(같은 사업장)와 같다.
        {
          const fenceBizId = contractBizId ??
            (appSnaps.find((s) => s.exists)?.get("businessId") as string | undefined) ?? "";
          const sameBiz = appSnaps.filter((s) => s.exists &&
            (!contractBizId || s.get("businessId") === contractBizId));
          if (!fenceBizId) {
            if (sameBiz.some((s) => s.get("status") === "CONTRACT_PENDING")) {
              throw new HttpsError("failed-precondition", ARCHIVE_FENCE_MESSAGE,
                {reason: "BUSINESS_UNKNOWN"});
            }
          } else {
            await srvAssertArchiveContractFenceInTx(tx, fenceBizId,
              sameBiz.map((s) => ({id: s.id, data: s.data()})), archiveFenceRefs);
          }
        }
        // [PII-B4-R1] 계약 갱신 CONFIRMED 전환 시 신분증 auto-grant 생성
        //   블록을 제거했다. 확정은 열람 권한이 아니다.

        // ── 모든 읽기 완료 후 쓰기 시작 ──────────────────────────────
        // employment_contracts 완료 처리
        tx.update(contractRef, {
          status: "completed",
          // [R8P6-SIG-REMEDIATION / 단계 A] 경로가 canonical, URL 은 전환 기간용.
          // [STAGE-C-SWITCH] 단계 C 에서 workerSignatureUrl 줄을 지운다.
          workerSignatureUrl: sigUrl,
          workerSignatureStoragePath: sigStoragePath,
          workerSignatureHash: computedSigHash,
          workerSignedAt: admin.firestore.FieldValue.serverTimestamp(),
          // [R8P6-PDF-REMEDIATION / 단계 A] canonical 은 Storage 경로다.
          //   열람은 `callableGetContractPdfSignedUrl` 이 권한 확인 후 15분 URL 로 낸다.
          pdfStoragePath: computedPdfPath,
          // [STAGE-C-SWITCH] 구버전 앱 열람용 — 단계 C 에서 이 줄을 지운다.
          pdfUrl: computedPdfUrl,
          // [SEC-CONTRACT-PDF-HASH] CF가 직접 계산 — 클라이언트 전달 값 불사용
          pdfHash: pdfHash,
          updatedAt: admin.firestore.FieldValue.serverTimestamp(),
        });

        for (let i = 0; i < appSnaps.length; i++) {
          const appSnap = appSnaps[i];
          const appData = appSnap.data();
          // [SEC-APPID-BIZ] applicationIds가 계약서와 동일한 사업장에 속하는지 검증 — 타 사업장 지원서 상태 변조 차단
          if (appSnap.exists && appData?.["status"] === "CONTRACT_PENDING"
              && (!contractBizId || appData?.["businessId"] === contractBizId)) {
            tx.update(appRefs[i], {
              status: "CONFIRMED",
              statusHistory: admin.firestore.FieldValue.arrayUnion({
                status: "CONFIRMED",
                at: signedAt,
                by: "SYSTEM",
                action: "CONTRACT_SIGNED",
              }),
            });

            // [PII-B4-R1] 신분증 auto-grant 생성 제거.
            //   계약 서명으로 CONFIRMED가 되는 것도 근무 약속이지
            //   신분증 원본을 볼 이유가 아니다. 세무 identity 대조가
            //   필요하면 관리자가 명시적으로 요청한다.
          }
        }
      });
    } catch (e) {
      // [CREATOR-CLEANUP-RACE-01] 이 attempt 전용 경로만 정리한다.
      //   승자는 자기 attempt 경로를 Firestore에 기록했고 그 경로는 이 요청이 알 수 없으므로
      //   어떤 오류 분류에서도 타 요청의 artifact를 삭제할 수 없다.
      // [R8-P6] 예전에는 failed-precondition 이면 정리를 건너뛰었다.
      //   동시에 두 번 누르면 진 쪽이 올린 서명 PNG 와 계약 PDF 가 그대로 남았다.
      //   계약 PDF 에는 임금·개인정보가 들어 있다. 실측에서 2개가 남는 것을 확인했다.
      await Promise.all([
        _deleteOwnAttemptArtifact(pdfUpload),
        _deleteOwnAttemptArtifact(sigUpload),
      ]);
      throw e;
    }
    _mark("tx");

    // [R8-P3B §2] Domain truth first, notification second.
    //   서명은 이미 커밋됐다. 알림이 실패해도 서명을 실패로 돌려주지 않는다.
    if (signedBizId) {
      try {
        await srvNotifyContractSigned({
          contractId,
          businessId: signedBizId,
          applicationId: signedApplicationId,
          workerName: signedWorkerName,
        });
      } catch (e) {
        console.error(
          "⚠️ [finalizeWorkerSignature] contractSigned 알림 실패 (서명은 완료됨):",
          e);
      }
    }
    _mark("notify");
    console.log(
      `[R8P6-STAGE] workerSignature total=${Date.now() - _t.start}ms ` +
      `sigKB=${Math.round(signatureBytes.length / 1024)} ` +
      `pdfKB=${Math.round(pdfBytes.length / 1024)} ` +
      Object.entries(_t.lap).map(([k, v]) => `${k}=${v}ms`).join(" "));

    // [R8P6-PDF-REMEDIATION / 단계 A] 경로와 레거시 URL 을 함께 돌려준다.
    //   신규 앱은 경로만 쓰고, 구버전 앱은 URL 을 쓴다.
    // [STAGE-C-SWITCH] 단계 C 에서 pdfUrl 을 응답에서 지운다.
    // [R8P6-STAGE-B] 서명 경로도 함께 — 단계 C 에서 `sigUrl` 이 사라져도
    //   클라이언트가 "서명이 저장됐다"를 알 수 있어야 한다.
    // [STAGE-C-SWITCH] 단계 C 에서 pdfUrl·sigUrl 줄을 지운다.
    return {success: true, pdfStoragePath: computedPdfPath,
      workerSignatureStoragePath: sigStoragePath,
      pdfUrl: computedPdfUrl, sigUrl};
  }
);

/**
 * [SERVER-INTEGRITY] 신규 계약 생성 시 **클라이언트가 보낼 수 있는 필드**.
 *
 * 여기에 없는 키는 저장되지 않는다. 서버가 정하는 것 — 계약 상태, 서명 URL·
 * 경로·hash·시각, PDF URL·경로, 생성·수정 시각, 이관 metadata — 은 클라이언트
 * 입력에서 **승격되지 않는다**.
 *
 * 목록이 `EmploymentContractModel.toMap()` 의 업무 데이터와 어긋나면 정상 발행이
 * 깨진다. 그 어긋남은 `contract_client_field_allowlist.test.js` 가 잡는다.
 */
const CONTRACT_CLIENT_OWNED_FIELDS = [
  "applicationId",
  "businessId",
  "workerId",
  "isLongTerm",
  "toId",
  "workDetailId",
  "slots",
  "applicationIds",
  "snapshot",
  "articles",
  "templateId",
] as const;

// ── callableFinalizeEmployerSignature ────────────────────
// 사업주 서명 Storage 업로드 + Firestore 업데이트 원자 처리
// [SEC-EMPLOYER-SIG] Storage rules에서 signature_employer.png → if false.
//   Admin SDK로만 업로드하여 소속 검증 없는 제3자 경로 선점 공격 차단.
// Input (기존 계약서): { contractId, signatureBase64 }
// Input (신규 계약서): { contractId, signatureBase64, isNewUnsaved: true, contractData: object }
// Output: { success: true, employerSignatureUrl: string }
// ─── [CONTRACT-DISPATCH-B1] 사업주 서명 바이트는 서버가 정한다 (2026-10-25) ─────────────
//   P4.4C-SIGNER-01: 계약의 사업주 날인은 그 사업장 owner 의 것이다. E.3A/E.3B: owner 문서·날인은
//   일반 조회에 열지 않고 서버가 businessId 로 owner 를 해석한다(사업장 목록은 ownerId 를 지운다 — SEC-20).
//   그래서 앱이 users/{ownerId} 를 읽어 바이트를 보내던 연결은 늘 비어 '날인 미등록' 이었다.
//   여기서 owner 를 서버가 읽고, owner 본인이 보낸 바이트가 아니면 owner 등록 날인을 쓴다.
async function srvResolveEmployerSignBytes(bizId: string, callerUid: string, clientBase64: unknown): Promise<{bytes: Buffer; source: string}> {
  const bizSnap = await db.collection("businesses").doc(bizId).get();
  const ownerId = bizSnap.exists ? (bizSnap.get("ownerId") as string | undefined) : undefined;
  if (!ownerId) {
    throw new HttpsError("failed-precondition", "사업장 대표 정보를 확인할 수 없어 계약서를 발송할 수 없습니다.", {code: "EMPLOYER_OWNER_UNKNOWN"});
  }
  // srv-common-ok: 날인 바이트 출처 판정(owner 본인이 보낸 것만 그대로 씀 · 인가 아님)
  if (callerUid === ownerId && typeof clientBase64 === "string" && clientBase64.length > 0) {
    return {bytes: Buffer.from(clientBase64, "base64"), source: "owner_request"};
  }
  const ownerSnap = await db.collection("users").doc(ownerId).get();
  const raw = ownerSnap.exists ? ownerSnap.get("sealBase64") : null;
  const body = typeof raw === "string" ? (raw.startsWith("data:") ? (raw.split(",")[1] ?? "") : raw) : "";
  if (!body || !/^[A-Za-z0-9+/]+=*$/.test(body)) {
    throw new HttpsError("failed-precondition",
      "사업주 날인이 등록되지 않아 계약서를 발송할 수 없습니다. 사업주가 설정에서 날인을 등록해야 합니다.",
      {code: "EMPLOYER_SEAL_MISSING"});
  }
  return {bytes: Buffer.from(body, "base64"), source: "owner_seal"};
}

export const callableFinalizeEmployerSignature = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);

    const {contractId, signatureBase64, isNewUnsaved, contractData, signRequestId} = request.data ?? {};

    if (!contractId || typeof contractId !== "string") {
      throw new HttpsError("invalid-argument", "contractId가 필요합니다.");
    }
    // [CONTRACT-DISPATCH-B1] 바이트는 선택이다 — 없으면 서버가 owner 등록 날인을 쓴다(아래 해석).
    if (signatureBase64 !== undefined && signatureBase64 !== null &&
        (typeof signatureBase64 !== "string" || signatureBase64.length > 500_000)) {
      throw new HttpsError("invalid-argument", "signatureBase64가 너무 큽니다 (최대 375KB).");
    }
    const signReqId = typeof signRequestId === "string" && signRequestId.length > 0 && signRequestId.length <= 100 ? signRequestId : null;
    let signBizId = "";

    // [R8-P6] 단계별 소요 — 어디서 기다리는지 로그 한 줄로 남긴다. 개인정보는 담지 않는다.
    const _t = {
      start: Date.now(), prev: Date.now(),
      lap: {} as Record<string, number>,
    };
    const _mark = (k: string) => {
      const now = Date.now();
      _t.lap[k] = now - _t.prev;
      _t.prev = now;
    };
    const bucket = admin.storage().bucket();
    let signatureBytes: Buffer = Buffer.alloc(0);
    let employerHash = "";
    let signSource = "";
    // [CREATOR-CLEANUP-RACE-01] 이 요청 전용 attempt 경로 — 공유 경로 경합을 구조적으로 제거
    const storagePath =
      `${_newContractAttemptPrefix(contractId)}/signature_employer.png`;
    const contractRef = db.collection("employment_contracts").doc(contractId);
    // [ARCHIVE-SEQ-FENCE] 닫힌 사업장일 때만 채워진다 — 트랜잭션 안 판정의 실근무 재료.
    let archiveFenceRefs = new Map<string, FirebaseFirestore.DocumentReference[]>();
    let existingAppIds: string[] = [];

    // ═══════════════════════════════════════════════════════════
    // [GAP-CONTRACT-SIGNATURE-STORAGE-PREAUTH-01] 사전 인가 — Storage 부작용 이전
    // ───────────────────────────────────────────────────────────
    // 이전 순서: sigFile.save() → assertBizAdmin/canManageContract.
    //   contractId는 caller payload이고 Storage 경로가 결정적(contracts/{id}/...)이므로
    //   권한 없는 호출자도 임의 계약서의 signature_employer.png를 덮어쓸 수 있었고,
    //   이어지는 catch cleanup이 원본 object를 삭제해 정상 계약서의 서명 이미지가 소실됐다.
    // 아래 검증은 모두 기존 트랜잭션 내부에도 그대로 남아 있다(TOCTOU 재확인).
    //   여기서는 업로드 이전 차단만 담당하며 새로운 정책을 추가하지 않는다.
    // ═══════════════════════════════════════════════════════════
    if (isNewUnsaved === true) {
      if (!contractData || typeof contractData !== "object") {
        throw new HttpsError("invalid-argument", "신규 계약서에는 contractData가 필요합니다.");
      }
      const bizId = contractData["businessId"] as string | undefined;
      if (!bizId) throw new HttpsError("invalid-argument", "contractData.businessId가 필요합니다.");
      signBizId = bizId;
      await authorizeBusiness(callerUid, bizId, {perm: "canManageContract"});
      // [PERM-CONTRACT-01] 서브어드민 canManageContract 세부 권한 검증

      // [PREAUTH] 기존 계약서 경로 선점 차단 — isNewUnsaved 경로로 타 계약서의
      //   Storage object를 덮어쓰는 것을 업로드 이전에 차단한다.
      //   (동일 검사가 트랜잭션에도 존재 — 그쪽이 TOCTOU 최종 권위)
      const preExisting = await contractRef.get();
      if (preExisting.exists) throw new HttpsError("already-exists", "이미 계약서가 생성되었습니다.");

      // workerId가 해당 사업장의 확정/계약대기 지원자인지 검증 (임의 UID 주입 방지)
      const workerId = contractData["workerId"] as string | undefined;
      if (!workerId) throw new HttpsError("invalid-argument", "contractData.workerId가 필요합니다.");
      // [EC-L-01] applicationId가 전달된 경우 해당 문서 상태를 직접 검증
      const targetAppId = contractData["applicationId"] as string | undefined;
      if (targetAppId) {
        const appSnap = await db.collection("applications").doc(targetAppId).get();
        if (!appSnap.exists) throw new HttpsError("not-found", "지원서를 찾을 수 없습니다.");
        const appData = appSnap.data()!;
        // [R6.3] 계약서의 지급일정은 지원서 약속에서 온다.
        //   클라이언트는 계약서를 만들 때 공고의 **현재** workDetail 을 읽는다.
        //   확정과 서명 사이에 공고가 바뀌면 계약서만 새 값을 갖게 된다.
        {
          const ps = srvReadPaySchedule(appData as Record<string, unknown>);
          const snapObj = contractData["snapshot"];
          if (ps && snapObj && typeof snapObj === "object") {
            const sn = snapObj as Record<string, unknown>;
            sn["payScheduleType"] = ps.t;
            sn["payScheduleDay"] = ps.d ?? null;
            sn["payScheduleTime"] = ps.tm ?? null;
          }
        }
        if ((appData.businessId as string) !== bizId || (appData.uid as string) !== workerId) {
          throw new HttpsError("permission-denied", "지원서의 사업장/근로자 정보가 일치하지 않습니다.");
        }
        if (!["CONFIRMED", "CONTRACT_PENDING"].includes(appData.status as string)) {
          throw new HttpsError("failed-precondition", "해당 지원서는 계약서 작성 가능한 상태가 아닙니다.");
        }
        // [SERVER-INTEGRITY] 발행 **자격**은 상태 하나가 아니다.
        //   좌석을 반납한 자리(NO_SHOW 대체충원)와 해지·퇴사가 승인된 관계는
        //   미발송 목록(`srvNeedsContractIssue`)이 이미 제외하는 대상이다.
        //   그런데 여기서는 보지 않았다 — 클라이언트가 버튼을 숨겨도 **직접
        //   호출하면 발행됐다.** 목록과 발행이 같은 한 벌을 쓰게 한다.
        if (!srvAppEligibleForContractIssue(appData)) {
          throw new HttpsError("failed-precondition",
            "좌석이 반납되었거나 종료된 근무입니다. 계약서를 발행할 수 없습니다.");
        }
        // [NOSHOW-CONTRACT-GUARD] 노쇼·결근 근무일 — 업로드 이전에 막는다.
        //   계약에 담기는 지원서 전부(applicationId + applicationIds)를 본다.
        for (const [gid, gdata] of await srvContractIssueApps(targetAppId, appData, contractData)) {
          if (await srvContractBlockedByAttendance(gid, gdata)) {
            throw new HttpsError("failed-precondition", CONTRACT_ATTENDANCE_BLOCK_MESSAGE,
              {code: "CONTRACT_ATTENDANCE_NON_WORK"});
          }
        }
        // [DUP-CONTRACT-01] 지원서 기준 중복 발송 차단.
        //   contractId 기준 가드(위)는 같은 문서만 막는다. 발송이 타임아웃으로
        //   실패한 줄 알고 다시 누르거나, 목록이 낡은 채 두 관리자가 동시에
        //   누르면 새 contractId가 생겨 같은 근무에 계약서가 두 장 간다.
        //   판정식은 미발송 집계(srvContractIssuedFor)와 같은 것을 쓴다.
        if (await srvIssuedContractExists(targetAppId, bizId)) {
          throw new HttpsError("already-exists", "이미 계약서가 발송된 근무입니다.");
        }
        // [ARCHIVE-SEQ-FENCE] 닫힌 사업장이면 실근무 ref 를 미리 모은다(트랜잭션 판정 재료).
        archiveFenceRefs = await srvArchiveFenceRefs(bizId, [targetAppId]);
      } else {
        const workerAppQuery = await db.collection("applications")
          .where("businessId", "==", bizId)
          .where("uid", "==", workerId)
          .where("status", "in", ["CONFIRMED", "CONTRACT_PENDING"])
          .limit(1)
          .get();
        if (workerAppQuery.empty) {
          throw new HttpsError("permission-denied", "해당 근로자는 이 사업장의 확정된 지원자가 아닙니다.");
        }
      }
    } else {
      // ── 기존 계약서 재서명: 소속·권한·상태를 업로드 이전에 검증
      const preSnap = await contractRef.get();
      if (!preSnap.exists) throw new HttpsError("not-found", "계약서를 찾을 수 없습니다.");
      const preData = preSnap.data()!;
      const reSignBizId = preData["businessId"] as string;
      signBizId = reSignBizId;
      await authorizeBusiness(callerUid, reSignBizId, {perm: "canManageContract"});
      // [PERM-CONTRACT-01] 기존 계약서 재서명도 canManageContract 검증
      // [PREAUTH] 상태 검증도 업로드 이전으로 이동 — completed/voided/서명완료 계약서의
      //   기존 서명 이미지를 덮어쓴 뒤 실패하는 경로를 제거한다.
      const preStatus = preData["status"] as string;
      if (preStatus !== "pending_employer") {
        throw new HttpsError("failed-precondition", `서명할 수 없는 계약서 상태입니다: ${preStatus}`);
      }
      if (preData["employerSignatureUrl"]) {
        throw new HttpsError("failed-precondition", "이미 사업주 서명이 완료된 계약서입니다.");
      }
      existingAppIds = Array.isArray(preData["applicationIds"]) ?
        (preData["applicationIds"] as string[]) :
        (preData["applicationId"] ? [preData["applicationId"] as string] : []);
      archiveFenceRefs = await srvArchiveFenceRefs(reSignBizId, existingAppIds);
    }

    _mark("validate");
    // [CONTRACT-DISPATCH-B1] 인가가 끝난 뒤에만 owner 문서를 읽는다(권한 없는 호출은 위에서 끝난다).
    {
      const resolved = await srvResolveEmployerSignBytes(signBizId, callerUid, signatureBase64);
      signatureBytes = resolved.bytes;
      signSource = resolved.source;
      employerHash = crypto.createHash("sha256").update(signatureBytes).digest("hex");
    }

    // ── Storage 업로드 (Admin SDK) — 인가·상태 검증 통과 후에만 실행
    //    다운로드 토큰 수동 생성
    // [CREATOR-CLEANUP-RACE-01] attempt 경로가 고유하므로 동시 요청이 서로를
    //   덮어쓰거나 삭제할 수 없다. 승자 판정은 아래 Firestore 트랜잭션이 담당한다.
    let sigUpload: ContractArtifactUpload | null = null;
    let url: string;
    try {
      sigUpload = await _saveContractArtifact(
        storagePath, signatureBytes, "image/png",
        crypto.randomBytes(16).toString("hex"));
      const encodedPath = encodeURIComponent(storagePath);
      url = `https://firebasestorage.googleapis.com/v0/b/${bucket.name}/o/${encodedPath}?alt=media&token=${sigUpload.token}`;
    } catch (e) {
      throw new HttpsError("internal", "서명 이미지 업로드에 실패했습니다.");
    }
    _mark("sigUpload");

    try {
      if (isNewUnsaved === true) {
        // ── 신규 계약서 생성 (인가·중복 검증은 위 PREAUTH 블록에서 완료)
        await db.runTransaction(async (tx) => {
          const snap = await tx.get(contractRef);
          if (snap.exists) throw new HttpsError("already-exists", "이미 계약서가 생성되었습니다.");
          // [DUP-CONTRACT-01] 위 pre-read는 두 요청이 같은 순간에 들어오면
          //   둘 다 통과한다. 여기서 같은 판정을 트랜잭션 읽기로 다시 한다 —
          //   한쪽이 먼저 쓰면 다른 쪽은 재시도 후 그 계약서를 보고 멈춘다.
          const dupAppId = contractData["applicationId"] as string | undefined;
          const dupBizId = contractData["businessId"] as string | undefined;
          if (dupAppId && dupBizId &&
            await srvIssuedContractExists(dupAppId, dupBizId, tx)) {
            throw new HttpsError("already-exists", "이미 계약서가 발송된 근무입니다.");
          }
          // [SERVER-INTEGRITY] 자격을 **이 트랜잭션 안에서** 다시 본다.
          //   PREAUTH 는 업로드 전에 한 번 보는 것이고, 그 사이 다른 writer 가
          //   좌석을 반납할 수 있다(`callableReleaseNoshowSeat` 는 status 를
          //   그대로 두고 `staffingReleasedAt` 만 쓴다 — 낡은 읽기로는 못 본다).
          //   읽기는 모두 쓰기 앞에 둔다.
          // [판정296 §2-5] 계약이 묶는 지원서의 활성 세대를 남긴다 — 근로자 서명이 같은 세대인지 본다(서버 전용 필드).
          const issueGenerations: Record<string, number> = {};
          if (dupAppId) {
            const txAppSnap =
              await tx.get(db.collection("applications").doc(dupAppId));
            if (!txAppSnap.exists) {
              throw new HttpsError("not-found", "지원서를 찾을 수 없습니다.");
            }
            if (!srvAppEligibleForContractIssue(txAppSnap.data()!)) {
              throw new HttpsError("failed-precondition",
                "좌석이 반납되었거나 종료된 근무입니다. 계약서를 발행할 수 없습니다.");
            }
            issueGenerations[dupAppId] = srvActivationGeneration(txAppSnap.data());
            // [NOSHOW-CONTRACT-GUARD] 목록을 본 뒤·업로드 사이에 노쇼가 기록됐을 수 있다.
            //   근태를 트랜잭션으로 읽어 두면 커밋 전에 바뀐 경우 재시도로 다시 본다.
            for (const [gid, gdata] of
              await srvContractIssueApps(dupAppId, txAppSnap.data()!, contractData, tx)) {
              issueGenerations[gid] = srvActivationGeneration(gdata);
              if (await srvContractBlockedByAttendance(gid, gdata, tx)) {
                throw new HttpsError("failed-precondition", CONTRACT_ATTENDANCE_BLOCK_MESSAGE,
                  {code: "CONTRACT_ATTENDANCE_NON_WORK"});
              }
            }
          }
          // [ARCHIVE-SEQ-FENCE] 닫힌 사업장에는 확정 전 지원서의 새 계약을 만들지 않는다.
          //   허용은 시작해 보존된 CONFIRMED 의 계약 문서화뿐. 지원서를 특정하지 않는
          //   레거시 호출(applicationId 없음)은 판정할 수 없으므로 막는다.
          if (dupBizId) {
            const fenceApps = dupAppId ?
              [{id: dupAppId, data: (await tx.get(db.collection("applications").doc(dupAppId))).data()}] :
              [];
            await srvAssertArchiveContractFenceInTx(tx, dupBizId, fenceApps, archiveFenceRefs);
          }
          // [SEC-CONTRACT-DATA / SERVER-INTEGRITY] 클라이언트가 보낼 수 있는 것은
          //   **업무 데이터뿐**이다.
          //
          //   예전에는 서버 전용 필드를 지우는 **거부 목록**이었다. 목록에 없는
          //   것은 통과하므로 `pdfUrl`·`pdfStoragePath`·서명 경로가 그대로
          //   저장됐다 — 관리자가 임의 URL 을 심으면 구버전 앱이 그것을 연다.
          //   거부 목록은 새 서버 필드가 생길 때마다 조용히 구멍이 난다.
          //   그래서 **허용 목록**으로 뒤집는다. 새 필드의 기본값이 "차단"이다.
          //   (정당한 업무 데이터가 빠지지 않는지는 모델 parity 테스트가 지킨다)
          const cleanData: Record<string, unknown> = {};
          for (const f of CONTRACT_CLIENT_OWNED_FIELDS) {
            if (contractData[f] !== undefined) cleanData[f] = contractData[f];
          }
          const data: Record<string, unknown> = {
            ...cleanData,
            status: "pending_worker",
            // [R8P6-SIG-REMEDIATION / 단계 A] 경로가 canonical 이고 URL 은 전환 기간용이다.
            //   열람은 `callableGetContractSignatureUrl` 이 권한 확인 후 15분 링크로 낸다.
            // [STAGE-C-SWITCH] 단계 C 에서 employerSignatureUrl 줄을 지운다.
            employerSignatureUrl: url,
            employerSignatureStoragePath: storagePath,
            employerSignatureHash: employerHash,
            employerSignatureSource: signSource,
            employerSignedByUid: callerUid,
            ...(signReqId ? {employerSignRequestId: signReqId} : {}),
            employerSignedAt: admin.firestore.FieldValue.serverTimestamp(),
            createdAt: admin.firestore.FieldValue.serverTimestamp(),
            updatedAt: admin.firestore.FieldValue.serverTimestamp(),
            ...(Object.keys(issueGenerations).length > 0 ? {applicationActivationGenerations: issueGenerations} : {}),
          };
          tx.set(contractRef, data);
          // [L56 r4] 근로자 서명 요청 알림을 서명 저장과 **같은 거래**의 작업으로 접수한다(예전: 커밋 뒤 다시 읽고 직접 쓰기 · 실패 삼킴).
          {
            const nd = data as Record<string, unknown>;
            const notifWorkerId = nd["workerId"] as string | undefined;
            const notifBizId = nd["businessId"] as string | undefined;
            const notifSnapshot = nd["snapshot"] as Record<string, unknown> | undefined;
            const notifBizNameRaw = nd["businessName"] ?? notifSnapshot?.["businessName"];
            const notifBizName =
              typeof notifBizNameRaw === "string" && notifBizNameRaw.length > 0 ? notifBizNameRaw : undefined;
            const notifAppId = nd["applicationId"] as string | undefined;
            if (notifWorkerId) {
              const signJobRef = db.collection(NOTIF_JOB_COL).doc();
              tx.create(signJobRef, srvNotificationJobDoc("direct", {
                sourceKind: "contractSignRequested",
                sourceId: contractId,
                recipientUid: notifWorkerId,
                notificationId: `contractSignRequested_${contractId}_${signJobRef.id}`,
                payload: {
                  userId: notifWorkerId,
                  type: "contractSignRequested",
                  title: "근로계약서 서명 요청",
                  body:    notifBizName ?
                    `${notifBizName}에서 근로계약서를 보냈어요. 확인하고 서명해 주세요.` :
                    "근로계약서를 확인하고 서명해 주세요.",
                  isRead: false,
                  data: {
                    contractId,
                    ...(notifBizId ? {businessId: notifBizId} : {}),
                    ...(notifAppId ? {applicationId: notifAppId} : {}),
                    screen: "contractSign",
                  },
                  createdAt: admin.firestore.FieldValue.serverTimestamp(),
                  readAt: null,
                },
              }));
            }
          }
        });
      } else {
        // ── 기존 계약서: 소속·권한·상태는 위 PREAUTH 블록에서 검증 완료.
        //    트랜잭션은 TOCTOU 재확인 + 원자적 업데이트만 담당한다.
        await db.runTransaction(async (tx) => {
          const snap = await tx.get(contractRef);
          if (!snap.exists) throw new HttpsError("not-found", "계약서를 찾을 수 없습니다.");
          const data = snap.data()!;

          const status = data["status"] as string;
          if (status !== "pending_employer") {
            throw new HttpsError("failed-precondition", `서명할 수 없는 계약서 상태입니다: ${status}`);
          }
          if (data["employerSignatureUrl"]) {
            throw new HttpsError("failed-precondition", "이미 사업주 서명이 완료된 계약서입니다.");
          }
          // [ARCHIVE-SEQ-FENCE] 닫힌 사업장: CONTRACT_PENDING 의 계약을 서명으로 진행시키지 않는다.
          {
            const fenceBizId = data["businessId"] as string | undefined;
            if (fenceBizId) {
              const freshIds: string[] = Array.isArray(data["applicationIds"]) ?
                (data["applicationIds"] as string[]) :
                (data["applicationId"] ? [data["applicationId"] as string] : existingAppIds);
              const fenceSnaps = await Promise.all(freshIds.map((id) =>
                tx.get(db.collection("applications").doc(id))));
              await srvAssertArchiveContractFenceInTx(tx, fenceBizId,
                fenceSnaps.filter((s) => s.exists && s.get("businessId") === fenceBizId)
                  .map((s) => ({id: s.id, data: s.data()})),
                archiveFenceRefs);
            }
          }

          tx.update(contractRef, {
            status: "pending_worker",
            // [R8P6-SIG-REMEDIATION / 단계 A] 경로가 canonical 이고 URL 은 전환 기간용이다.
            //   열람은 `callableGetContractSignatureUrl` 이 권한 확인 후 15분 링크로 낸다.
            // [STAGE-C-SWITCH] 단계 C 에서 employerSignatureUrl 줄을 지운다.
            employerSignatureUrl: url,
            employerSignatureStoragePath: storagePath,
            employerSignatureHash: employerHash,
            employerSignatureSource: signSource,
            employerSignedByUid: callerUid,
            ...(signReqId ? {employerSignRequestId: signReqId} : {}),
            employerSignedAt: admin.firestore.FieldValue.serverTimestamp(),
            updatedAt: admin.firestore.FieldValue.serverTimestamp(),
          });
          // [L56 r4] 근로자 서명 요청 알림을 서명 저장과 **같은 거래**의 작업으로 접수한다(예전: 커밋 뒤 다시 읽고 직접 쓰기 · 실패 삼킴).
          {
            const nd = data as Record<string, unknown>;
            const notifWorkerId = nd["workerId"] as string | undefined;
            const notifBizId = nd["businessId"] as string | undefined;
            const notifSnapshot = nd["snapshot"] as Record<string, unknown> | undefined;
            const notifBizNameRaw = nd["businessName"] ?? notifSnapshot?.["businessName"];
            const notifBizName =
              typeof notifBizNameRaw === "string" && notifBizNameRaw.length > 0 ? notifBizNameRaw : undefined;
            const notifAppId = nd["applicationId"] as string | undefined;
            if (notifWorkerId) {
              const signJobRef = db.collection(NOTIF_JOB_COL).doc();
              tx.create(signJobRef, srvNotificationJobDoc("direct", {
                sourceKind: "contractSignRequested",
                sourceId: contractId,
                recipientUid: notifWorkerId,
                notificationId: `contractSignRequested_${contractId}_${signJobRef.id}`,
                payload: {
                  userId: notifWorkerId,
                  type: "contractSignRequested",
                  title: "근로계약서 서명 요청",
                  body:    notifBizName ?
                    `${notifBizName}에서 근로계약서를 보냈어요. 확인하고 서명해 주세요.` :
                    "근로계약서를 확인하고 서명해 주세요.",
                  isRead: false,
                  data: {
                    contractId,
                    ...(notifBizId ? {businessId: notifBizId} : {}),
                    ...(notifAppId ? {applicationId: notifAppId} : {}),
                    screen: "contractSign",
                  },
                  createdAt: admin.firestore.FieldValue.serverTimestamp(),
                  readAt: null,
                },
              }));
            }
          }
        });
      }
    } catch (e) {
      // [CREATOR-CLEANUP-RACE-01] 이 attempt 전용 경로만 정리 —
      //   승자가 참조하는 artifact는 다른 attempt 경로에 있어 건드릴 수 없다.
      // [R8-P6] 예전에는 failed-precondition/already-exists 면 정리를 건너뛰었다.
      //   경로가 결정적이던 시절에는 그게 맞았다 — 지우면 남의 진짜 파일이 사라졌다.
      //   attempt 경로로 바뀐 뒤로는 이 요청이 올린 것만 지우므로 건너뛸 이유가 없고,
      //   건너뛴 만큼 서명 이미지가 Storage 에 영구히 남았다.
      await _deleteOwnAttemptArtifact(sigUpload);
      throw e;
    }
    _mark("tx");

    // [L56 r4] 근로자 서명 요청 알림은 위 거래의 작업이 만든다 — 커밋 뒤 다시 읽기·알림 쓰기 0.
    //   (예전 [FCM-FIX 2026-08-10] 은 앱 쪽 발송을 CF 안으로 옮겼지만 커밋 뒤라 실패가 삼켜졌다.)
    _mark("notify");
    console.log(
      `[R8P6-STAGE] employerSignature total=${Date.now() - _t.start}ms ` +
      `sigKB=${Math.round(signatureBytes.length / 1024)} ` +
      Object.entries(_t.lap).map(([k, v]) => `${k}=${v}ms`).join(" "));

    // [R8P6-STAGE-B] 근로자 서명 응답과 **대칭**으로 경로도 함께 돌려준다.
    //   예전에는 URL 하나뿐이었다. 그래서 클라이언트가 URL 이 비면 서명을
    //   실패로 처리했고, 단계 C 에서 URL 발급을 멈추는 순간 **사업주가 서명을
    //   할 수 없게** 된다. 경로는 단계 C 이후에도 항상 있다.
    // [STAGE-C-SWITCH] 단계 C 에서 employerSignatureUrl 줄을 지운다.
    return {
      success: true,
      employerSignatureUrl: url,
      employerSignatureStoragePath: storagePath,
    };
  }
);

// ─── getMyContracts ──────────────────────────────────────────────────────────
// USER 본인의 계약서 목록 조회 (커서 페이지네이션)
// lastDocId: 이전 페이지 마지막 문서 ID, pageSize: 페이지 크기 (기본 20)
export const getMyContracts = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  srvHandleGetMyContracts
);
