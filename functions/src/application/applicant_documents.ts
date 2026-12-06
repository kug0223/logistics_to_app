// application/applicant_documents.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {HttpsError} from "firebase-functions/v2/https";
import * as admin from "firebase-admin";
import {
  srvProbeLegacyIdCardObject,
  srvResolveIdCardMatch,
  srvResolveMatchingReadiness,
  srvWithLegacyIdCardObject,
} from "./shared";
import {srvApplicantReviewAccessBlockAsync} from "../common/application";
import {assertBizAdmin, authorizeBusiness, srvCanReviewApplicantDocuments, requireAuth} from "../common/guard";
import {onCall} from "../common/callable";
import {
  BIZ_DOC_REVIEW_COL,
  CORRECTION_LIVE,
  CORRECTION_RESOLVED,
  DOC_CORRECTION_COL,
  DOC_TYPE_BANKBOOK,
  DOC_TYPE_ID,
  REVIEW_DECISIONS,
  REVIEW_NOT_REVIEWED,
  REVIEW_OK,
  REVIEW_REUPLOAD_REQUIRED,
  srvBizReviewId,
  srvDocumentVersionsOf,
  srvIsOwnedIdCardObjectPath,
  srvResolveBankbookMatch,
  srvResolveOwnedBankbookStoragePath,
} from "../common/documents";
import {db} from "../common/firebase";

type SrvReviewReadiness = {
  ready: boolean;
  idDecision: string;
  bankDecision: string;
  /** 낡음 판정 — 검토는 있었는데 그 뒤 문서가 바뀐 경우 */
  idStale: boolean;
  bankStale: boolean;
  reason: string | null;
};

/**
 * 현재 문서 버전 기준으로 검토가 유효한지 — **유일한 판정 지점**.
 *
 * 낡음(stale)과 미검토(not reviewed)를 구분한다. 화면이 "다시 확인해주세요"와
 * "아직 확인 전입니다"를 다르게 말해야 하고, 둘 다 통과는 아니다.
 *
 * @param {FirebaseFirestore.DocumentData | undefined} review 검토 문서
 * @param {object} cur 현재 버전 (id/bankbook/account)
 * @return {SrvReviewReadiness} 판정
 */
function srvResolveReviewReadiness(
  review: FirebaseFirestore.DocumentData | undefined,
  cur: {id: number; bankbook: number; account: number}
): SrvReviewReadiness {
  const idDec =
    (review?.["idDecision"] as string | undefined) ?? REVIEW_NOT_REVIEWED;
  const bankDec =
    (review?.["bankDecision"] as string | undefined) ?? REVIEW_NOT_REVIEWED;
  const rIdV =
    (review?.["reviewedIdDocumentVersion"] as number | undefined) ?? -1;
  const rBbV =
    (review?.["reviewedBankbookDocumentVersion"] as number | undefined) ?? -1;
  const rAcV =
    (review?.["reviewedBankAccountVersion"] as number | undefined) ?? -1;

  const idStale = idDec !== REVIEW_NOT_REVIEWED && rIdV !== cur.id;
  const bankStale = bankDec !== REVIEW_NOT_REVIEWED &&
    (rBbV !== cur.bankbook || rAcV !== cur.account);

  const idOk = idDec === REVIEW_OK && !idStale;
  const bankOk = bankDec === REVIEW_OK && !bankStale;

  let reason: string | null = null;
  if (!idOk) {
    reason = idStale ? "신분증이 변경되어 다시 확인해야 합니다." :
      (idDec === REVIEW_REUPLOAD_REQUIRED ?
        "신분증 재등록을 요청한 상태입니다." : "신분증 확인이 필요합니다.");
  } else if (!bankOk) {
    reason = bankStale ? "급여계좌 또는 통장사본이 변경되어 다시 확인해야 합니다." :
      (bankDec === REVIEW_REUPLOAD_REQUIRED ?
        "통장사본 재등록을 요청한 상태입니다." : "급여계좌·통장사본 확인이 필요합니다.");
  }

  return {
    ready: idOk && bankOk,
    idDecision: idDec, bankDecision: bankDec,
    idStale, bankStale, reason,
  };
}

// ── callableGetApplicantDocumentReview ──────────────────────
// [R1.2] 지원자 검토 화면이 읽는 단일 projection.
//
//   화면이 상태를 스스로 계산하지 않는다. 낡음(stale)과 미검토를 구분하는
//   판정은 서버 helper 하나에만 있고, 화면은 그 결과를 그린다.
//
// Input:  { applicationId, businessId }
// Output: { review, versions, readiness, openCorrections, bank? }
export const callableGetApplicantDocumentReview = onCall(
  {region: "asia-northeast3", enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const callerUid = requireAuth(request);
    const {applicationId, businessId} = request.data as {
      applicationId?: string; businessId?: string;
    };
    if (!applicationId || !businessId) {
      throw new HttpsError(
        "invalid-argument", "applicationId와 businessId가 필요합니다.");
    }
    // [M-32 · 판정302 §3 · 12-05] 관계 + 목적 capability(SubAdmin 은 권한 플래그까지) — assertBizAdmin 은 멤버십만 봤다.
    //   지원 검토(canManageTo) · 근무자 상세(canManageWorkers) · 계약(canManageContract) 화면이 연다. 계좌는 아래 canSeeDocs 로 따로.
    await authorizeBusiness(callerUid, businessId, {
      anyPerm: ["canManageTo", "canManageWorkers", "canManageContract"],
      deniedMessage: "지원자 서류 상태를 볼 권한이 없습니다.",
    });

    const appSnap =
      await db.collection("applications").doc(applicationId).get();
    if (!appSnap.exists) throw new HttpsError("not-found", "지원서를 찾을 수 없습니다.");
    const appData = appSnap.data()!;
    if (appData["businessId"] !== businessId) {
      throw new HttpsError("not-found", "지원서를 찾을 수 없습니다.");
    }
    const workerUid = appData["uid"] as string;

    // [PART F] 민감정보는 자격이 있는 호출자에게만 나간다. UI 숨김으로 끝내지
    //   않는다 — DTO에 실리면 이미 나간 것이다.
    const canSeeDocs =
      await srvCanReviewApplicantDocuments(callerUid, businessId);

    const [userSnap, reviewSnap, corrSnap] = await Promise.all([
      db.collection("users").doc(workerUid).get(),
      db.collection(BIZ_DOC_REVIEW_COL)
        .doc(srvBizReviewId(businessId, workerUid)).get(),
      db.collection(DOC_CORRECTION_COL)
        .where("businessId", "==", businessId)
        .where("workerUid", "==", workerUid)
        .where("status", "in", CORRECTION_LIVE)
        .limit(10).get(),
    ]);
    const u = userSnap.data() ?? {};
    // [DOC-LATE-DELETE.7 · B3] 상태 필드 없는 예전 문서는 지금 객체를 직접 본다.
    const reviewLegacy = await srvProbeLegacyIdCardObject(u, workerUid);
    const versions = srvDocumentVersionsOf(u);
    const readiness = srvResolveReviewReadiness(reviewSnap.data(), versions);

    const consentBlock =
      await srvApplicantReviewAccessBlockAsync(appData, businessId, workerUid);

    return {
      workerUid,
      canReviewDocuments: canSeeDocs,
      // 동의가 없으면 그 사실을 말한다 — 화면이 '서류 없음'으로 읽지 않게.
      consentBlock,
      versions,
      readiness: {
        ready: readiness.ready,
        idDecision: readiness.idDecision,
        bankDecision: readiness.bankDecision,
        idStale: readiness.idStale,
        bankStale: readiness.bankStale,
        reason: readiness.reason,
      },
      review: reviewSnap.exists ? {
        reviewedBy: reviewSnap.get("reviewedBy") ?? null,
        reviewedAtMs:
          (reviewSnap.get("reviewedAt") as
            admin.firestore.Timestamp | undefined)?.toMillis() ?? null,
        reviewNote: reviewSnap.get("reviewNote") ?? null,
      } : null,
      openCorrections: corrSnap.docs.map((d) => ({
        requestId: d.id,
        documentType: d.get("documentType"),
        status: d.get("status"),
        reasonCode: d.get("reasonCode") ?? null,
      })),
      documents: {
        hasIdCard: (u["idCardImagePath"] ?? u["idCardImageUrl"]) != null,
        hasBankbook: (u["bankbookImagePath"] ?? u["bankbookImageUrl"]) != null,
        idCardDocumentState: u["idCardDocumentState"] ?? null,
        bankbookDocumentState: u["bankbookDocumentState"] ?? null,
      },
      // [PII-DOC-R1.4] 자동 정합성 — 원자료.
      autoMatch: {
        idCard: srvResolveIdCardMatch(u),
        bankbook: srvResolveBankbookMatch(u),
      },
      // [PII-DOC-R1.5] **근무 확정**이 실제로 읽는 판정.
      //
      //   위의 `readiness`(사람 검토 기반)는 급여 경로가 아직 쓰고 있어
      //   의미를 바꾸지 않고 그대로 둔다. R1.6에서 payroll readiness가
      //   따로 들어올 자리를 남긴다.
      //
      //   이 값은 신분 확인만 본다 — 통장사본 상태는 확정을 막지 않는다.
      matchingReadiness: srvResolveMatchingReadiness(
        srvWithLegacyIdCardObject(u, reviewLegacy), reviewSnap.data()),
      // [AUDIT-X7] 계좌 원문은 자격이 있을 때만. 없으면 **키 자체를 넣지 않는다.**
      // [CONSENT-R4] 자격(canSeeDocs)만으로는 부족하다 — 통장사본 원본 문과 같은 검토
      //   목적 판정(consentBlock == null: 검토 상태·동의 판본·초대 기한)을 함께 본다.
      ...(canSeeDocs && consentBlock == null ? {
        bank: {
          bankName: u["bankName"] ?? null,
          accountNumber: u["accountNumber"] ?? null,
          accountHolder: u["accountHolder"] ?? null,
        },
      } : {}),
    };
  }
);

// ── callableGetApplicantDocumentUrl ─────────────────────────
// [R1.2] PENDING 지원자의 신분증·통장사본 열람.
//
//   경로를 클라이언트에서 받지 않는다. applicationId로 문맥을 확정하고
//   서버가 저장된 canonical 경로를 읽는다.
export const callableGetApplicantDocumentUrl = onCall(
  {region: "asia-northeast3", enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const callerUid = requireAuth(request);
    const {applicationId, businessId, targetUid, documentType} =
      request.data as {
        applicationId?: string; businessId?: string;
        targetUid?: string; documentType?: string;
      };
    if (!applicationId || !businessId || !targetUid) {
      throw new HttpsError("invalid-argument", "요청 정보가 부족합니다.");
    }
    if (documentType !== DOC_TYPE_ID && documentType !== DOC_TYPE_BANKBOOK) {
      throw new HttpsError("invalid-argument", "지원하지 않는 문서 유형입니다.");
    }
    // 인가를 문서 조회보다 먼저 끝낸다 — 존재 여부가 응답으로 새지 않게.
    await assertBizAdmin(callerUid, businessId);
    if (!await srvCanReviewApplicantDocuments(callerUid, businessId)) {
      throw new HttpsError(
        "permission-denied", "지원자 서류를 열람할 권한이 없습니다.");
    }

    const appSnap =
      await db.collection("applications").doc(applicationId).get();
    if (!appSnap.exists) throw new HttpsError("not-found", "지원서를 찾을 수 없습니다.");
    const block =
      await srvApplicantReviewAccessBlockAsync(appSnap.data()!, businessId, targetUid);
    if (block) throw new HttpsError("permission-denied", block);

    const workerSnap = await db.collection("users").doc(targetUid).get();
    if (!workerSnap.exists) {
      throw new HttpsError("not-found", "근로자 정보를 찾을 수 없습니다.");
    }
    const w = workerSnap.data()!;
    const storagePath = documentType === DOC_TYPE_ID ?
      (w["idCardImagePath"] as string | undefined) :
      (w["bankbookImagePath"] as string | undefined);
    if (!storagePath) {
      throw new HttpsError("not-found", "등록된 서류가 없습니다.");
    }
    // [R0] 심어진 경로가 서명되지 않게 — 읽는 쪽에서 매번 본다.
    //
    // [R7-P4.4E.11B.1C] 그 검사가 소유자 접두만 봤다. `documentType` 은
    //   클라이언트가 보내고, 두 분기가 한 변수로 합쳐진 뒤 같은 넓은 술어를
    //   거쳤다. 그래서 `documentType = BANKBOOK` 요청이 신분증 bytes 를
    //   돌려주면서 감사 로그에는 `documentType: BANKBOOK` 으로 남을 수
    //   있었다 — 감사가 말하는 서류와 실제로 준 서류가 다르다.
    //
    //   BANKBOOK 분기만 exact 술어로 좁힌다. ID 분기는 이번에 건드리지
    //   않는다 — ID reader 네임스페이스는 별도 owner 다
    //   ([ID-DOCUMENT-READER-NAMESPACE-OBSERVATION]).
    //
    //   `documentType` 은 위에서 이미 ID/BANKBOOK 둘 중 하나로 검증됐다.
    //   따라서 else 는 ID 분기이고, unknown 이 BANKBOOK 으로 흐르지 않는다.
    let safeStoragePath: string | null = null;
    if (documentType === DOC_TYPE_BANKBOOK) {
      safeStoragePath =
        srvResolveOwnedBankbookStoragePath(targetUid, storagePath);
    } else if (srvIsOwnedIdCardObjectPath(targetUid, storagePath)) {
      // [DOC-LATE-DELETE.7 · C] 접두만이 아니라 신분증 모양까지 — 같은 폴더의
      //   다른 서류를 신분증으로 서명하지 않는다.
      safeStoragePath = storagePath;
    }
    if (safeStoragePath === null) {
      throw new HttpsError(
        "failed-precondition", "서류 파일 경로가 올바르지 않습니다.");
    }
    const file = admin.storage().bucket().file(safeStoragePath);
    const [exists] = await file.exists();
    if (!exists) throw new HttpsError("not-found", "서류 파일을 찾을 수 없습니다.");
    const [signedUrl] = await file.getSignedUrl({
      action: "read", expires: Date.now() + 60 * 60 * 1000,
    });

    const versions = srvDocumentVersionsOf(w);
    // [DOC-S1A] 감사 기록이 곧 열람의 조건이다 — 기록에 실패하면 URL 을
    //   내보내지 않는다. URL 은 이미 만들어졌지만 서버 메모리에만 있고
    //   client 로 전달되지 않는다. (다른 raw document door 3곳과 같은 계약)
    try {
      await db.collection("applicant_document_access_logs").add({
        viewerId: callerUid, targetUserId: targetUid, businessId,
        applicationId, documentType, purpose: "APPLICANT_REVIEW",
        documentVersion:
          documentType === DOC_TYPE_ID ? versions.id : versions.bankbook,
        createdAt: admin.firestore.FieldValue.serverTimestamp(),
      });
    } catch (e) {
      console.error("[applicantDocumentUrl] 감사 로그 실패:", e);
      // 내부 사정을 응답으로 흘리지 않는다.
      throw new HttpsError(
        "internal", "서류를 불러오지 못했습니다. 잠시 후 다시 시도해주세요.");
    }

    return {
      signedUrl,
      documentVersion:
        documentType === DOC_TYPE_ID ? versions.id : versions.bankbook,
    };
  }
);

// ── callableReviewApplicantDocument ─────────────────────────
// [R1.2] 사업장이 지원자 서류를 확인했다고 기록한다.
//
//   이것은 진위 보증이 아니다 — 이 사업장이 봤다는 사실이다. 그래서 문구도
//   '서류 확인 완료'이지 '본인인증 완료'가 아니다.
//
//   expectedVersion을 받아 fresh compare한다. 관리자가 화면을 열어둔 사이
//   근로자가 다시 올렸으면, 관리자가 본 것은 지금 문서가 아니다.
export const callableReviewApplicantDocument = onCall(
  {region: "asia-northeast3", enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const callerUid = requireAuth(request);
    const {
      applicationId, businessId, targetUid, documentType,
      decision, expectedVersion, expectedAccountVersion, note,
    } = request.data as {
      applicationId?: string; businessId?: string; targetUid?: string;
      documentType?: string; decision?: string;
      expectedVersion?: number; expectedAccountVersion?: number; note?: string;
    };
    if (!applicationId || !businessId || !targetUid) {
      throw new HttpsError("invalid-argument", "요청 정보가 부족합니다.");
    }
    if (documentType !== DOC_TYPE_ID && documentType !== DOC_TYPE_BANKBOOK) {
      throw new HttpsError("invalid-argument", "지원하지 않는 문서 유형입니다.");
    }
    if (typeof decision !== "string" || !REVIEW_DECISIONS.includes(decision)) {
      throw new HttpsError("invalid-argument", "지원하지 않는 검토 결과입니다.");
    }
    if (typeof expectedVersion !== "number") {
      throw new HttpsError("invalid-argument", "expectedVersion이 필요합니다.");
    }
    if (note !== undefined && (typeof note !== "string" || note.length > 500)) {
      throw new HttpsError("invalid-argument", "메모는 500자 이하여야 합니다.");
    }
    await assertBizAdmin(callerUid, businessId);
    if (!await srvCanReviewApplicantDocuments(callerUid, businessId)) {
      throw new HttpsError("permission-denied", "지원자 서류를 검토할 권한이 없습니다.");
    }

    const appSnap =
      await db.collection("applications").doc(applicationId).get();
    if (!appSnap.exists) throw new HttpsError("not-found", "지원서를 찾을 수 없습니다.");
    const block =
      await srvApplicantReviewAccessBlockAsync(appSnap.data()!, businessId, targetUid);
    if (block) throw new HttpsError("permission-denied", block);

    const reviewRef = db.collection(BIZ_DOC_REVIEW_COL)
      .doc(srvBizReviewId(businessId, targetUid));
    const workerRef = db.collection("users").doc(targetUid);
    const now = admin.firestore.Timestamp.now();
    const isId = documentType === DOC_TYPE_ID;

    await db.runTransaction(async (tx) => {
      const [freshWorker, freshReview] =
        await Promise.all([tx.get(workerRef), tx.get(reviewRef)]);
      if (!freshWorker.exists) {
        throw new HttpsError("not-found", "근로자 정보를 찾을 수 없습니다.");
      }
      const cur = srvDocumentVersionsOf(freshWorker.data()!);
      const curVersion = isId ? cur.id : cur.bankbook;
      if (curVersion !== expectedVersion) {
        throw new HttpsError(
          "aborted",
          "서류가 변경되었습니다. 최신 서류를 다시 확인해주세요.");
      }
      // 계좌는 통장사본과 함께 판정한다 — 둘 중 하나만 바뀌어도 낡는다.
      if (!isId && typeof expectedAccountVersion === "number" &&
          cur.account !== expectedAccountVersion) {
        throw new HttpsError(
          "aborted",
          "급여계좌가 변경되었습니다. 최신 정보를 다시 확인해주세요.");
      }

      const patch: Record<string, unknown> = {
        businessId, workerUid: targetUid,
        reviewedBy: callerUid, reviewedAt: now,
        reviewNote: note ?? null,
        updatedAt: now,
        lastSourceApplicationId: applicationId,
      };
      if (isId) {
        patch["idDecision"] = decision;
        patch["reviewedIdDocumentVersion"] = cur.id;
      } else {
        patch["bankDecision"] = decision;
        patch["reviewedBankbookDocumentVersion"] = cur.bankbook;
        patch["reviewedBankAccountVersion"] = cur.account;
      }
      if (!freshReview.exists) {
        // 반대쪽 축은 손대지 않는다 — 명시적 NOT_REVIEWED로 시작한다.
        patch[isId ? "bankDecision" : "idDecision"] = REVIEW_NOT_REVIEWED;
        patch["createdAt"] = now;
      }
      tx.set(reviewRef, patch, {merge: true});
    });

    // 확인 완료면 해당 문서의 열린 보완 요청을 정리한다.
    if (decision === REVIEW_OK) {
      const open = await db.collection(DOC_CORRECTION_COL)
        .where("businessId", "==", businessId)
        .where("workerUid", "==", targetUid)
        .where("documentType", "==", documentType)
        .where("status", "in", CORRECTION_LIVE).limit(5).get();
      if (!open.empty) {
        const b = db.batch();
        for (const d of open.docs) {
          b.update(d.ref, {status: CORRECTION_RESOLVED, resolvedAt: now});
        }
        await b.commit();
      }
    }
    return {success: true};
  }
);
