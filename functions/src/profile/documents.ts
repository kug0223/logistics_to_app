// profile/documents.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {HttpsError} from "firebase-functions/v2/https";
import * as admin from "firebase-admin";
import {
  isNewCohortUser as skIsNewCohortUser,
  decideIdDocumentKind as skDecideIdDocumentKind,
  deriveFromForeignId as skDeriveFromForeignId,
  tsToYmd as skTsToYmd,
} from "../auth/signup_core";
import {srvApplicantReviewAccessBlockAsync} from "../common/application";
import {assertBizAdmin, srvCanReviewApplicantDocuments, requireAuth, requireSuperAdmin} from "../common/guard";
import {ACCOUNT_STATUS_DELETING, onCall, srvAssertNotDeletingAccount} from "../common/callable";
import {
  BIZ_DOC_REVIEW_COL,
  CORRECTION_DOMAIN_PAYROLL,
  CORRECTION_LIVE,
  CORRECTION_OPEN,
  CORRECTION_RESOLVED,
  DOC_CORRECTION_COL,
  DOC_FIELD_MATCHED,
  DOC_FIELD_MISMATCH,
  DOC_FIELD_UNASSESSED,
  DOC_FIELD_UNREADABLE,
  DOC_MANUAL_REJECTED,
  DOC_REUPLOAD_REQUIRED,
  DOC_SELF_CHECK_OVERRIDDEN,
  DOC_TYPE_BANKBOOK,
  DOC_TYPE_ID,
  MATCH_ASSURANCE_CLIENT_EVIDENCE,
  MATCH_SOURCE_CLIENT_OCR,
  REVIEW_REUPLOAD_REQUIRED,
  srvBizReviewId,
  srvComputeDocumentState,
  srvDeleteOrQueueOrphan,
  srvDocumentVersionsOf,
  srvEvaluateMatchStatus,
  srvIsOwnedIdCardObjectPath,
  srvIsOwnedIdDocumentStoragePath,
  srvMarkCorrectionsResubmitted,
  srvProbeIdObject,
} from "../common/documents";
import type {SrvDocSelfCheck, SrvIdObjectProbe} from "../common/documents";
import {db} from "../common/firebase";
import {NOTIF_JOB_COL, srvNotificationJobDoc} from "../common/notify";
import {srvResolvePayrollReadiness} from "../common/payroll";
import {
  FOREIGN_ID_FORMAT_MESSAGE,
  IDENTITY_BASIS_FOREIGN,
  TAX_ID_COL,
  TAX_ID_TYPE_FOREIGN,
  computeForeignIdFingerprint,
  normalizeForeignId,
  srvEncryptTaxIdentifier,
  srvIsForeignIdentity,
  srvIsTaxIdentityCollectionEnabled,
  srvTaxIdentifierFingerprint,
} from "../common/tax_identity";
const DOC_MANUAL_REVIEW_REQUIRED = "MANUAL_REVIEW_REQUIRED";
const DOC_MANUAL_APPROVED = "MANUAL_APPROVED";

/**
 * PASS가 준 `YYYYMMDD` 를 Timestamp로. UTC 자정으로 고정한다 —
 * 읽는 쪽(`srvKoreanRrnMatchesPassIdentity`)이 UTC getter를 쓴다.
 *
 * @param {string | undefined} s YYYYMMDD
 * @return {admin.firestore.Timestamp | null} 파싱 실패 시 null
 */
function srvPassBirthDateToTimestamp(
  s: string | undefined
): admin.firestore.Timestamp | null {
  if (!s || s.length < 8) return null;
  const y = parseInt(s.substring(0, 4), 10);
  const m = parseInt(s.substring(4, 6), 10);
  const d = parseInt(s.substring(6, 8), 10);
  if (!y || !m || !d) return null;
  const dt = new Date(Date.UTC(y, m - 1, d));
  // srv-common-ok: 생년월일 실재 검사(UTC 자정 저장 계약 — KST 달력 아님)
  if (dt.getUTCFullYear() !== y || dt.getUTCMonth() + 1 !== m ||
      dt.getUTCDate() !== d) {
    return null;
  }
  return admin.firestore.Timestamp.fromDate(dt);
}

/**
 * 서버가 신원 기준을 확정했다는 표시. 이 필드는 클라이언트가 쓸 수 없다.
 *
 * @param {string} source PASS | FOREIGN_IDENTITY
 * @return {Record<string, unknown>} update patch 조각
 */
function srvIdentityBasisPatch(source: string): Record<string, unknown> {
  return {
    identityBasisSource: source,
    identityBasisAt: admin.firestore.FieldValue.serverTimestamp(),
  };
}

/** 보완 요청이 어느 문맥에서 나왔는가. */
const CORRECTION_DOMAIN_APPLICATION = "APPLICATION";

/**
 * [R7-P4.4E.10A.2 §3] 쌓인 정리 대기 경로를 비운다. best-effort.
 *
 *   성공한 제출 뒤에만 부른다 — 그때가 "현재 것이 무엇인지" 가장 확실하다.
 *   실패는 다음 기회로 넘긴다. 전 앱 이미지 lifecycle 을 여기서 설계하지
 *   않는다 — 신분증 고아만 치운다.
 *
 *   [R7-P4.4E.10A.4 §3·§8] "신분증 고아만" 은 이제 주석이 아니라 코드다.
 *   목록에 무엇이 들어 있든 `srvDeleteOrQueueOrphan` 의
 *   `srvIsOwnedIdDocumentStoragePath` 가 걸러낸다 — 통장사본·사업자등록증
 *   경로를 심어도 삭제에 도달하지 않는다. 그런 항목은 목록에서 빼지도
 *   않는다(건드리지 않는 것이 더 안전하다). 전역 정리는 다음
 *   IMAGE STORAGE LIFECYCLE 감사 소유다.
 *
 * @param {string} uid 소유자
 * @param {string | null} protect 지키는 경로(현재 accepted)
 * @return {Promise<void>}
 */
async function srvDrainOrphanPaths(
  uid: string,
  protect: string | null
): Promise<void> {
  try {
    const snap = await db.collection("users").doc(uid).get();
    const raw = snap.data()?.["idDocumentOrphanPaths"];
    if (!Array.isArray(raw) || raw.length === 0) return;
    const paths = raw
      .filter((p): p is string => typeof p === "string")
      .slice(0, 20);
    for (const p of paths) {
      await srvDeleteOrQueueOrphan(uid, p, protect);
    }
  } catch (e) {
    console.warn(`[orphan] drain 실패 uid=${uid}: ${e}`);
  }
}

export const callableBeginIdDocumentSubmission = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const uid = requireAuth(request);
    const ref = db.collection("users").doc(uid);
    const seq = await db.runTransaction(async (tx) => {
      const cur = (await tx.get(ref)).data() ?? {};
      const next =
        ((cur["idDocumentAttemptSeq"] as number | undefined) ?? 0) + 1;
      tx.update(ref, {idDocumentAttemptSeq: next});
      return next;
    });
    return {attemptSeq: seq};
  }
);

/**
 * 늦은 확인이 새 버전·삭제 문서·탈퇴 계정을 덮지 않도록
 * 지금 상태가 이 사건과 같을 때만 확정한다.
 * @param {FirebaseFirestore.DocumentData} cur 지금 users 문서
 * @param {boolean} docExists 문서가 있는가
 * @param {string} storagePath 이 제출의 경로
 * @param {number} version 이 제출이 만든 버전
 * @param {SrvIdObjectProbe} probe 확인 결과
 * @return {Record<string, unknown> | null} 쓸 필드 — 쓰지 않으면 null
 */
function srvPlanIdObjectSettle(
  cur: FirebaseFirestore.DocumentData, docExists: boolean,
  storagePath: string, version: number, probe: SrvIdObjectProbe,
): Record<string, unknown> | null {
  if (!docExists) return null;
  if (probe !== "PRESENT" && probe !== "MISSING") return null;
  if (cur["accountStatus"] === "deleting") return null;
  if (((cur["idDocumentVersion"] as number | undefined) ?? 0) !== version ||
      cur["idCardImagePath"] !== storagePath) return null;
  if (cur["idCardObjectState"] !== "PENDING" ||
      cur["idCardObjectStateVersion"] !== version) return null;
  return {
    idCardObjectState: probe, idCardObjectStateVersion: version,
    idCardObjectCheckedAt: admin.firestore.FieldValue.serverTimestamp(),
  };
}

/**
 * @param {string} uid 사용자
 * @param {string} storagePath 이 제출의 경로
 * @param {number} version 이 제출이 만든 버전
 * @param {SrvIdObjectProbe} probe 확인 결과
 * @return {Promise<string>} 확정한 값 또는 SKIPPED
 */
async function srvSettleIdObjectState(
  uid: string, storagePath: string, version: number, probe: SrvIdObjectProbe,
): Promise<SrvIdObjectProbe | "SKIPPED"> {
  const ref = db.collection("users").doc(uid);
  return db.runTransaction(async (tx) => {
    const s = await tx.get(ref);
    const plan = srvPlanIdObjectSettle(
      s.data() ?? {}, s.exists, storagePath, version, probe);
    if (plan) tx.update(ref, plan);
    return plan ? probe : "SKIPPED";
  });
}

export const callableMarkIdCardVerified = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {
      imageUrl,
      storagePath: directPath,
      selfCheck,
      attemptSeq,
    } = request.data as {
      imageUrl?: string;
      storagePath?: string;
      selfCheck?: SrvDocSelfCheck;
      attemptSeq?: unknown;
    };
    // [R7-P4.4E.10A.1] 이번 제출의 서버 순번. 구버전 클라이언트는 보내지
    //   않으므로 null 이고, 그때는 종전대로 받는다 — 거부하면 배포 전 앱이
    //   신분증을 등록할 수 없게 된다.
    const myAttemptSeq =
      typeof attemptSeq === "number" && Number.isInteger(attemptSeq) &&
      attemptSeq > 0 ? attemptSeq : null;

    let storagePath: string;

    // [R7-P4.4E.10A.4 §6] 입력 경계도 같은 술어를 쓴다.
    //
    //   예전에는 `users/{callerUid}/` 접두만 봤다. 그래서 자기 통장사본
    //   경로를 신분증으로 등록할 수 있었고, 그 값이 그대로
    //   `idCardImagePath` 가 되어 관리자 열람 Signed URL 이 통장사본을
    //   신분증으로 서명했다. 클라이언트 writer 네 곳이 전부
    //   `idCard_{millis}.jpg` 를 만들고 legacy `imageUrl` 분기는 호출자가
    //   없으므로(lib/ 전수 확인) 좁혀도 깨지는 경로가 없다.
    if (directPath && typeof directPath === "string" && directPath.length > 0 && directPath.length <= 500) {
      // [BUG-ID-01] 신규 flow: storagePath 직접 전달 — getDownloadURL() 미호출로 permanent URL 생성 없음
      if (!srvIsOwnedIdDocumentStoragePath(callerUid, directPath)) {
        throw new HttpsError("permission-denied", "본인 신분증 이미지만 등록 가능합니다.");
      }
      storagePath = directPath;
    } else if (imageUrl && typeof imageUrl === "string" && imageUrl.length > 0 && imageUrl.length <= 2048) {
      // Legacy flow: URL 파싱으로 경로 추출 (register_screen 등 기존 호출 경로 호환)
      // [M-01-FIX] includes()는 쿼리 파라미터/프래그먼트에도 매칭 → 경로 우회 가능
      //   → /o/{encoded_path} 부분만 추출 후 같은 술어로 정확히 검증
      const pathMatch = imageUrl.match(/\/o\/([^?#]+)/);
      if (!pathMatch) {
        throw new HttpsError("invalid-argument", "유효하지 않은 Storage URL 형식입니다.");
      }
      storagePath = decodeURIComponent(pathMatch[1]);
      if (!srvIsOwnedIdDocumentStoragePath(callerUid, storagePath)) {
        throw new HttpsError("permission-denied", "본인 신분증 이미지만 등록 가능합니다.");
      }
    } else {
      throw new HttpsError("invalid-argument", "storagePath 또는 imageUrl이 필요합니다.");
    }

    // [SEC-IDCARD-EXIST] Storage 파일 실제 존재 검증 — 존재하지 않는 경로로 isIdVerified 설정 차단
    const [idCardFileExists] = await admin.storage().bucket().file(storagePath).exists();
    if (!idCardFileExists) {
      throw new HttpsError("not-found", "Storage에 해당 신분증 파일이 존재하지 않습니다.");
    }
    // [AUD-6 후보 · 신분증 0바이트] 존재만 보면 빈 객체(0바이트)도 '정상 업로드'로 인정됐다 — 크기가 **확실히 0** 이면 거절한다.
    //   메타데이터를 읽지 못하면 존재 확인(위)만으로 기존 동작을 유지한다(로그) — 크기 판정은 확정값에만(판정 후보: 모름 처리).
    {
      let idCardSize: number | null = null;
      try {
        const [md] = await admin.storage().bucket().file(storagePath).getMetadata();
        const sz = Number((md as {size?: unknown})?.size);
        idCardSize = Number.isFinite(sz) ? sz : null;
      } catch (mdErr) {
        console.warn(`[callableMarkIdCardVerified] 메타데이터 조회 실패(크기 판정 생략): ${mdErr}`);
      }
      if (idCardSize != null && idCardSize <= 0) {
        throw new HttpsError("invalid-argument", "신분증 파일이 비어 있습니다. 다시 올려 주세요.", {code: "ID_CARD_EMPTY"});
      }
    }

    // [BUG-ID-01 FIXED] permanent download URL 저장 금지 — idCardImagePath(Storage path)만 저장.
    // imageUrl은 본인 경로 검증·파일 존재 확인 용도로만 사용; Firestore에 저장하지 않는다.
    // 기존 idCardImageUrl 필드(재업로드 또는 레거시 등록 경로) → FieldValue.delete() 로 제거.
    // callableGetIdCardSignedUrl은 idCardImagePath 우선 읽기, 없으면 URL 파싱 폴백(legacy).
    //
    // [TOKEN-REVOKE] Firebase Storage permanent download token 무효화.
    //   custom metadata의 firebaseStorageDownloadTokens 키를 제거 → 기존 다운로드 URL 즉시 만료.
    //   Signed URL은 Service Account 서명이므로 token 삭제 후에도 정상 작동.
    try {
      await admin.storage().bucket().file(storagePath).setMetadata({
        metadata: {firebaseStorageDownloadTokens: ""},
      });
    } catch (revokeErr) {
      // token 무효화 실패는 non-fatal — Firestore update는 계속 진행
      console.warn(`[callableMarkIdCardVerified] download token revoke 실패 (무시): ${revokeErr}`);
    }

    // [PRODUCT-POLICY] 정상 업로드 완료 = isIdVerified: true
    // Storage 경로 소유권 검증(callerUid 일치) + 파일 실존 검증을 통과한 업로드가
    // prerequisite를 충족한다. isIdVerified는 "SUPER_ADMIN 심사 완료"가 아니라
    // "USER가 자신의 허용된 Storage 경로에 신분증을 정상 업로드했다"는 상태다.
    //
    // [DOCUMENT-VERIFICATION-INTEGRITY-R0] 그 뜻을 이제 별도 필드가 말한다.
    //   isIdVerified는 legacy alias로 남긴다 — 이 값을 읽는 곳이 지원·수락·
    //   Home·배지에 흩어져 있고, 의미가 바뀌지 않았으므로 건드리지 않는다.
    //   달라지는 것은 그 옆에 **무슨 근거로 제출됐는지**가 함께 남는다는 점이다.
    //
    // [BLOCKER-DOCUMENT-REUPLOAD-VERIFICATION-STALENESS]
    //   재업로드는 이전 판정을 물려받지 않는다. 사람이 승인한 문서를 바꿔치고
    //   그 승인을 그대로 들고 가는 경로를 남기지 않는다 — 관리자 결정 필드를
    //   여기서 명시적으로 지운다(값이 없으면 지우기는 no-op이다).
    // [R7-P4.4E.10A / E10-B] 식별번호 판정은 **서버가** 한다.
    //
    //   예전에는 클라이언트가 `selfCheck.identifier` 를 그대로 올렸고, 그
    //   근거는 주민번호 **앞 7자리**(생년월일+성별 파생)였다. 앞 7자리는
    //   개인 식별값이 아니다 — 같은 날 태어난 같은 성별이면 누구의
    //   신분증이든 일치했고, 그 값으로 canonical MATCHED 까지 올라갔다.
    //
    //   전체 13자리 canonical 은 서버에만 있다
    //   (`taxIdentities/{uid}.identifierFingerprint` — 서버 HMAC).
    //   그래서 클라이언트는 **문서에서 읽은 13자리 후보만** 올리고, 비교는
    //   여기서 한다. canonical 값은 클라이언트로 돌려주지 않는다.
    //
    //   후보가 없으면 "읽지 못했다"(UNREADABLE)다 — 다르다고 말하지 않는다.
    //   canonical 지문이 아직 없으면 비교 기준이 없으므로 UNASSESSED다.
    const idCandidatesRaw = (selfCheck as Record<string, unknown> | undefined)
      ?.["identifierCandidates"];
    const idCandidates = Array.isArray(idCandidatesRaw) ?
      idCandidatesRaw
        .filter((c): c is string => typeof c === "string")
        .map((c) => c.replace(/\D/g, ""))
        .filter((c) => c.length === 13)
        .slice(0, 20) :
      [];

    const [taxSnapForId, userSnapForEval] = await Promise.all([
      db.collection(TAX_ID_COL).doc(callerUid).get(),
      db.collection("users").doc(callerUid).get(),
    ]);
    const canonicalFpForId =
      (taxSnapForId.data()?.["identifierFingerprint"] as string | undefined) ??
      "";
    const idUserDataForEval = userSnapForEval.data();

    // [R7-P4.4E.10A.1] 구조를 서버에서 **다시** 본다.
    //
    //   13자리라는 사실만으로는 신원번호가 아니다 — 문서번호·참조번호도
    //   13자리일 수 있다. 그런 숫자를 "읽었다"로 세면 실제 번호를 못 읽은
    //   사진에서 MISMATCH 가 나온다. 클라이언트가 이미 거르지만 여기서도
    //   보는 이유는 MISMATCH 방향을 클라이언트 신뢰에 걸어 두지 않기
    //   위해서다(일치 방향은 지문이라 위조할 수 없다).
    //
    //   legacy checksum 은 보지 않는다 — 2020-10 이후 발급분은 뒤 6자리가
    //   난수라 checksum 이 성립하지 않는다. 그걸로 거부하면 정상 번호를 막는다.
    // [ALFIT-AUTH-KAKAO-ONBOARDING.1 · 판정278 §3] 후보 종류(1–4 / 5–8)는 **서류 분류**가 정한다.
    //   새 계정의 'unknown' 은 내국인 false 가 아니다 — 서류 종류를 받지 않으면 국내 필터로
    //   흘리지 않고 거부한다. 옛 계정(nationalityStatus 없음)은 기존대로 fingerprint 기준.
    //   종류가 정해진 뒤의 7번째 자리·날짜·지문 비교 규칙은 그대로다.
    const idKindDecision = skDecideIdDocumentKind(idUserDataForEval,
      (request.data as {documentKind?: unknown} | undefined)?.documentKind);
    if (idKindDecision.kind === "REJECT") {
      await srvDeleteOrQueueOrphan(callerUid, storagePath,
        (idUserDataForEval?.["idCardImagePath"] as string | undefined) ?? null);
      throw new HttpsError("failed-precondition",
        idKindDecision.reason === "FOREIGN_ID_DOCUMENT_REQUIRED" ?
          "FOREIGN_ID_DOCUMENT_REQUIRED 외국인등록증 정보를 먼저 등록해 주세요." :
          (idKindDecision.reason === "DOCUMENT_KIND_MISMATCH" ?
            "DOCUMENT_KIND_MISMATCH 등록된 서류 종류와 다른 신분증입니다." :
            "DOCUMENT_KIND_REQUIRED 신분증 종류를 먼저 선택해 주세요."),
        {reason: idKindDecision.reason});
    }
    const idIsForeignUser = idKindDecision.foreign;
    const idNationalityAtRead = idUserDataForEval?.["nationalityStatus"] ?? null;
    const idUsableCandidates = idCandidates.filter((digits) => {
      const code = Number(digits[6]);
      const allowed = idIsForeignUser ? [5, 6, 7, 8] : [1, 2, 3, 4];
      if (!allowed.includes(code)) return false;
      const century = (code === 1 || code === 2 || code === 5 || code === 6) ?
        1900 : 2000;
      const yy = Number(digits.slice(0, 2));
      const mm = Number(digits.slice(2, 4));
      const dd = Number(digits.slice(4, 6));
      if (mm < 1 || mm > 12 || dd < 1 || dd > 31) return false;
      const d = new Date(Date.UTC(century + yy, mm - 1, dd));
      return d.getUTCFullYear() === century + yy &&
        d.getUTCMonth() === mm - 1 && d.getUTCDate() === dd;
    });

    let srvIdentifierOutcome: string;
    if (canonicalFpForId.length === 0) {
      srvIdentifierOutcome = DOC_FIELD_UNASSESSED;
    } else if (!Array.isArray(idCandidatesRaw)) {
      // [FULL13-REEVAL.2] 후보 목록 자체가 없다 = 앱이 번호 판독을 하지 않았다
      //   (외국인 가입의 무판정 근거 등). 기준이 있다는 이유만으로 "못 읽음"
      //   (OCR_UNCERTAIN)으로 바꾸지 않는다. 빈 배열은 "읽으려 했지만 못 읽음"이다.
      srvIdentifierOutcome = DOC_FIELD_UNASSESSED;
    } else if (idUsableCandidates.length === 0) {
      // 구조를 만족하는 후보가 없다 — 다르다고 말할 근거가 없다.
      srvIdentifierOutcome = DOC_FIELD_UNREADABLE;
    } else {
      const hit = idUsableCandidates.some(
        (c) => srvTaxIdentifierFingerprint(c) === canonicalFpForId);
      srvIdentifierOutcome =
        hit ? DOC_FIELD_MATCHED : DOC_FIELD_MISMATCH;
    }

    const idSelfCheckForState = {
      ...(selfCheck ?? {}),
      identifier: srvIdentifierOutcome,
    } as SrvDocSelfCheck;
    let idDoc = srvComputeDocumentState(idSelfCheckForState);
    // [FULL13-REEVAL.2] 지문 하나로 identifier 판정을 계산한다(위 분기와 같은 순서).
    const srvIdOutcomeForFp = (fp: string): string => {
      if (fp.length === 0) return DOC_FIELD_UNASSESSED;
      if (!Array.isArray(idCandidatesRaw)) return DOC_FIELD_UNASSESSED;
      if (idUsableCandidates.length === 0) return DOC_FIELD_UNREADABLE;
      return idUsableCandidates.some(
        (c) => srvTaxIdentifierFingerprint(c) === fp) ?
        DOC_FIELD_MATCHED : DOC_FIELD_MISMATCH;
    };
    // [PII-DOC-R1.4] 버전과 판정을 **같은 트랜잭션**에서 쓴다.
    //
    //   `increment(1)`은 결과값을 알려주지 않는다. 그래서 증가 후에 따로
    //   읽어 match 버전을 쓰면 그 사이의 재업로드가 두 값을 어긋나게 만들 수
    //   있다 — 평가는 v2에 대한 것인데 기록은 v1을 가리키는 식으로.
    //   버전을 직접 계산해 한 커밋에 담는다.
    let idMatchStatus =
      srvEvaluateMatchStatus(idDoc.evidence, {requireName: true});
    const idUserRef = db.collection("users").doc(callerUid);
    const idTaxRefInTx = db.collection(TAX_ID_COL).doc(callerUid);
    const idTxResult = await db.runTransaction(async (tx) => {
      const cur = (await tx.get(idUserRef)).data() ?? {};
      // [FULL13-REEVAL.2] 세무 지문을 거래 밖에서만 읽으면, 그 사이 번호 정정
      //   (지문 변경 + 판정 무효화)이 커밋돼도 옛 지문으로 만든 MATCHED 를 적는다.
      //   이 거래의 읽기 집합에 세무 문서를 넣고, 지문이 달라졌으면 다시 계산한다.
      const fpInTx = ((await tx.get(idTaxRefInTx)).data()?.["identifierFingerprint"] as
        string | undefined) ?? "";
      const outcomeInTx = fpInTx === canonicalFpForId ?
        srvIdentifierOutcome : srvIdOutcomeForFp(fpInTx);
      idDoc = srvComputeDocumentState({...(selfCheck ?? {}), identifier: outcomeInTx});
      idMatchStatus = srvEvaluateMatchStatus(idDoc.evidence, {requireName: true});
      const curPath =
        (cur["idCardImagePath"] as string | undefined) ?? null;

      // [R7-P4.4E.10A.1 / E10-D] 늦게 도착한 옛 제출은 아무것도 바꾸지 않는다.
      //   버전·현재 경로·판정·검토 필드·준비 상태 전부 그대로 둔다.
      //
      // [R7-P4.4E.10A.2 / §1] **fail-closed.** 순번 protocol 이 이 사용자에게
      //   한 번이라도 켜졌다면(`idDocumentAttemptSeq > 0`), 순번 없는
      //   finalize 는 더 받지 않는다. 예전에는 순번이 없으면 무조건
      //   받아들였는데, 그건 A/B 경합에서 **가드를 우회하는 길**이었다 —
      //   늦은 호출이 순번을 빼고 오면 그대로 현재 truth 가 됐다.
      //   아직 protocol 을 쓴 적이 없는 사용자(0 또는 없음)만 legacy 로 받는다.
      const latestSeq =
        (cur["idDocumentAttemptSeq"] as number | undefined) ?? 0;
      if (myAttemptSeq === null) {
        if (latestSeq > 0) {
          return {version: null, curPath, reason: "missing-seq"};
        }
      } else if (myAttemptSeq < latestSeq) {
        return {version: null, curPath, reason: "stale-seq"};
      }
      // [DOC-LATE-DELETE.7] 정리 대기 경로(삭제가 정해져 진행·재시도 중)는
      //   현재로 받지 않는다. 받으면 늦게 끝나는 그 삭제가 현재 사진을 지운다.
      const retiringPaths = cur["idDocumentOrphanPaths"];
      if (Array.isArray(retiringPaths) && retiringPaths.includes(storagePath)) {
        return {version: null, curPath, reason: "retiring-path"};
      }
      // [DOC-PRODUCT-DELETE.8] 탈퇴가 시작된 계정(동결)에는 새 사진을 현재로 올리지
      //   않는다. Storage 규칙은 새 업로드를 막지만, 동결 전에 올려 둔 사진의 제출은
      //   여기서 막아야 한다.
      if (cur["accountStatus"] === ACCOUNT_STATUS_DELETING) {
        return {version: null, curPath, reason: "account-deleting"};
      }
      // [ALFIT-AUTH-KAKAO-ONBOARDING.1] 판정 뒤 분류가 바뀌었으면(동시 등록증 제출) 이 제출은 낡았다.
      if ((cur["nationalityStatus"] ?? null) !== idNationalityAtRead) {
        return {version: null, curPath, reason: "nationality-changed"};
      }

      const nextV =
        ((cur["idDocumentVersion"] as number | undefined) ?? 0) + 1;
      tx.update(idUserRef, {
        idCardImageUrl: admin.firestore.FieldValue.delete(), // 기존 permanent URL 제거
        idCardImagePath: storagePath,    // [BUG-ID-01] authoritative Storage path
        isIdVerified: true,              // 업로드 완료 = 단기공고 지원 prerequisite 충족
        idCardVerifiedAt: admin.firestore.FieldValue.serverTimestamp(),
        idCardDocumentState: idDoc.state,
        idCardSelfCheck: idDoc.evidence,
        idCardSubmittedAt: admin.firestore.FieldValue.serverTimestamp(),
        // [R1.2] 문서 버전 — 사업장 검토가 이 값으로 낡음을 판정한다.
        //   경로가 같아도 바이트가 바뀌면 다른 문서다.
        idDocumentVersion: nextV,
        // [R1.4] 자동 정합성 — 이 버전의 문서에 대한 판정이다.
        idCardMatchStatus: idMatchStatus,
        idCardMatchEvidenceSource: MATCH_SOURCE_CLIENT_OCR,
        idCardMatchAssurance: MATCH_ASSURANCE_CLIENT_EVIDENCE,
        idCardMatchDocumentVersion: nextV,
        idCardMatchEvaluatedAt: admin.firestore.FieldValue.serverTimestamp(),
        // [DOC-RACE.6] 이 버전의 객체는 아직 확인 전 —
        //   커밋 뒤 확인이 PRESENT/MISSING 으로 확정한다.
        idCardObjectState: "PENDING",
        idCardObjectStateVersion: nextV,
        // [DOC-LATE-DELETE.7] 교체되는 옛 현재 경로는 이 커밋으로 정리 대기가
        //   된다 — 커밋 뒤 삭제보다 먼저.
        ...(curPath && curPath !== storagePath &&
          srvIsOwnedIdDocumentStoragePath(callerUid, curPath) ?
          {idDocumentOrphanPaths: admin.firestore.FieldValue.arrayUnion(curPath)} :
          {}),
        // 재업로드 — 이전 사람 결정 무효화
        idCardReviewedBy: admin.firestore.FieldValue.delete(),
        idCardReviewedAt: admin.firestore.FieldValue.delete(),
        idCardReviewNote: admin.firestore.FieldValue.delete(),
        // 서류 분류(신고한 서류 종류) — 법적 국적·진위·취업자격 확인이 아니다.
        ...(idKindDecision.kind === "OK" && idKindDecision.setDomestic ? {
          nationalityStatus: "domestic",
          nationalitySource: "id_document_declared",
          nationalityAt: admin.firestore.FieldValue.serverTimestamp(),
        } : {}),
      });
      return {version: nextV, curPath, reason: null as string | null};
    });
    const idNextVersion = idTxResult.version;

    // [R7-P4.4E.10A.1 / E10-D] stale 제출 — 현재 truth 를 건드리지 않았다.
    //   후속 작업(보완 요청 전이 등)도 하지 않는다.
    //
    // [R7-P4.4E.10A.2 / §3] 그리고 이 제출이 올린 object 를 치운다.
    //   현재 accepted 경로와 같으면 **절대 지우지 않는다**(§4).
    //   실패하면 정리 대상으로 기록하고, 그 실패로 현재 truth 를 뒤집지
    //   않는다(§3). 이미 없는 파일을 지우는 것은 성공과 같다(§5).
    if (idNextVersion === null) {
      await srvDeleteOrQueueOrphan(
        callerUid, storagePath, idTxResult.curPath);
      console.info(
        `[markIdCardVerified] uid=${callerUid} NOT-ACCEPTED ` +
        `reason=${idTxResult.reason} attempt=${myAttemptSeq} — no-op`);
      return {success: false, stale: true, reason: idTxResult.reason};
    }

    // [R7-P4.4E.10A.2 / §6] 교체된 이전 current object 를 서버가 치운다.
    //   클라이언트도 지우지만 그쪽은 실패가 조용히 묻히고(debugPrint),
    //   A/B 경합에서는 업로드 **전**에 캡처한 경로라 실제 이전 current 와
    //   다를 수 있다. 서버는 트랜잭션에서 본 값을 쓴다.
    //   그리고 쌓인 정리 대기 경로를 함께 비운다(best-effort).
    //
    // [DOC-RACE.6] 그 전에 커밋 뒤 객체 확인. 거래 밖이므로 원자적이지 않다 —
    //   그 사이에는 PENDING 이 준비를 막는다. 커밋 뒤에는 Storage 규칙이 현재
    //   참조 객체의 본인 삭제·재생성을 막으므로, 여기서 없음은 커밋 전에 평가된
    //   삭제(또는 서버·콘솔 삭제)다.
    const idObjProbe = await srvProbeIdObject(
      admin.storage().bucket().file(storagePath));
    let idObjSettled: SrvIdObjectProbe | "SKIPPED" = "SKIPPED";
    try {
      idObjSettled = await srvSettleIdObjectState(
        callerUid, storagePath, idNextVersion, idObjProbe);
    } catch (settleErr) {
      console.warn(
        `[markIdCardVerified] 객체 상태 확정 실패 — PENDING 유지: ${settleErr}`);
    }
    await srvDeleteOrQueueOrphan(
      callerUid, idTxResult.curPath, storagePath);
    await srvDrainOrphanPaths(callerUid, storagePath);

    console.info(
      `[markIdCardVerified] uid=${callerUid} state=${idDoc.state} ` +
      `match=${idMatchStatus} v=${idNextVersion} ` +
      `evidence=${idDoc.evidence ? "present" : "none"} ` +
      `object=${idObjProbe}/${idObjSettled}`);
    // [R1.2] 보완 요청이 열려 있었다면 제출로 넘긴다 (POST_COMMIT).
    await srvMarkCorrectionsResubmitted(callerUid, DOC_TYPE_ID);

    // [PII-B4-R1] 신분증 업로드 시 auto-grant 소급 생성 제거.
    //
    //   확정 당시 신분증이 없어 grant가 비었던 건을 나중에 메우는 경로였다.
    //   메울 grant 자체가 없어졌다 — 확정은 열람 권한을 만들지 않는다.
    //   새 신분증은 idDocumentVersion을 올리므로, 기존 세무 identity 확인은
    //   읽는 쪽에서 자동으로 STALE이 된다.

    return {
      success: true,
      idCardObjectState: idObjSettled === "SKIPPED" ? "PENDING" : idObjSettled,
    };
  }
);


// [DOC-LATE-DELETE.7] 앱이 업로드했지만 쓰지 못한 신분증 사진을 서버가 치운다.
//   Storage 규칙이 클라이언트의 신분증 객체 삭제를 막으므로 이 경로로 대신한다.
//   지금 현재이거나(응답만 늦은 성공) 다른 경로면 지우지 않는다 — 호출자가
//   가리킨 그 경로 하나만 본다. 다른 시도가 처리 중인 사진은 건드리지 않는다.
export const callableDiscardIdCardUpload = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const uid = requireAuth(request);
    const p = (request.data as {storagePath?: unknown} | undefined)?.storagePath;
    if (!srvIsOwnedIdDocumentStoragePath(uid, p)) {
      throw new HttpsError("permission-denied", "본인 신분증 업로드만 정리할 수 있습니다.");
    }
    const result = await srvDeleteOrQueueOrphan(uid, p as string, null);
    console.info(`[discardIdCardUpload] uid=${uid} result=${result}`);
    return {success: true, result};
  }
);

// ── callableDeleteIdCard ─────────────────────────────────
// 신분증 삭제 — Firestore 먼저 업데이트(Admin SDK), 이후 Storage best-effort 삭제
// Input:  {}
// Output: { success: true }
export const callableDeleteIdCard = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);

    // 삭제 전 기존 경로/URL 수집
    const userSnap = await db.collection("users").doc(callerUid).get();
    const oldImagePath = userSnap.data()?.idCardImagePath as string | undefined;
    const oldImageUrl = userSnap.data()?.idCardImageUrl as string | undefined;

    // [GAP-01] 신분증 삭제 전 해당 USER의 active idCard grant 일괄 pre-fetch
    // targetUserId == callerUid & status == 'approved' (auto_{appId} + personal grant 모두 포함)
    // 타 USER grant / 타 사업장 grant는 targetUserId 스코프에 의해 오염 없음
    const activeGrantsSnap = await db.collection("idCardAccessRequests")
      .where("targetUserId", "==", callerUid)
      .where("status", "==", "approved")
      .get();

    // [DOC-LATE-DELETE.7] 지울 경로를 먼저 정하고, 참조 제거와 **같은 쓰기**에서
    //   정리 대기로 올린다. 업로드 판정은 정리 대기 경로를 현재로 받지 않으므로
    //   이 삭제가 늦게 끝나도 그 사이 그 경로가 다시 현재가 되지 않는다.
    //   [C] 이 사람의 신분증 모양 경로가 아니면 객체는 지우지 않는다 —
    //   가입 때 심어진 값으로 남의 폴더·같은 폴더 다른 서류를 지우는 길을 닫는다.
    // [BUG-ID-01] idCardImagePath 우선 사용, 없으면 URL 파싱 폴백
    const idDeleteRaw = oldImagePath ?? (() => {
      if (!oldImageUrl) return undefined;
      const m = oldImageUrl.match(/\/o\/(.+?)(\?|$)/);
      try {
        return m ? decodeURIComponent(m[1]) : undefined;
      } catch {
        return undefined;
      }
    })();
    const idDeleteTarget = srvIsOwnedIdCardObjectPath(callerUid, idDeleteRaw) ?
      idDeleteRaw : undefined;
    if (idDeleteRaw && !idDeleteTarget) {
      console.warn(
        `[callableDeleteIdCard] 신분증 모양 경로가 아니라 객체는 지우지 않는다 (uid=${callerUid})`);
    }

    // [DOC-PRODUCT-DELETE.8] 지울 generation 을 참조 제거 전에 읽는다(그동안 그 경로는
    //   현재라 다시 만들 수 없다). 읽지 못하면 객체는 정리 대기로 남긴다.
    let idDeleteGen: string | number | null = null;
    let idDeleteGenUnknown = false;
    if (idDeleteTarget) {
      try {
        const [md] = await admin.storage().bucket().file(idDeleteTarget).getMetadata();
        idDeleteGen = md.generation ?? null;
      } catch (e) {
        if ((e as {code?: number})?.code !== 404) {
          idDeleteGenUnknown = true;
          console.warn(
            `[callableDeleteIdCard] 메타데이터 읽기 실패 — 객체는 정리 대기로 남긴다: ${e}`);
        }
      }
    }

    // 1. Firestore 거래: 신분증 삭제 + active grant revoke 원자성 처리
    // [BUG-ID-01] idCardImagePath도 함께 삭제
    // [DOC-PRODUCT-DELETE.8] 예전에는 거래 밖에서 읽은 값으로 batch 를 썼다. 그 사이 새
    //   제출이 현재가 되면 그 새 사진의 참조를 지우고, 지울 목록에는 옛 경로만 올렸다(새 사진은
    //   참조도 목록도 없이 남는다). 같은 거래에서 다시 읽어 위에서 정한 대상이 그대로일 때만 쓴다.
    const idUserRef = db.collection("users").doc(callerUid);
    const idDeleteNow = admin.firestore.FieldValue.serverTimestamp();
    await db.runTransaction(async (tx) => {
      const fresh = (await tx.get(idUserRef)).data();
      if ((fresh?.idCardImagePath as string | undefined) !== oldImagePath ||
          (fresh?.idCardImageUrl as string | undefined) !== oldImageUrl) {
        throw new HttpsError("aborted", "신분증이 방금 바뀌었습니다. 다시 시도해 주세요.");
      }
      tx.update(idUserRef, {
        idCardImageUrl: admin.firestore.FieldValue.delete(),
        idCardImagePath: admin.firestore.FieldValue.delete(),
        isIdVerified: false,
        idCardVerifiedAt: admin.firestore.FieldValue.delete(),
        // [PII-DOC-R1.4] 문서가 사라졌으면 그 문서에 대한 판정도 사라진다.
        //   resolver가 이미지 없음을 MISSING으로 우선 처리하지만, 잔존 필드를
        //   남겨 두면 언젠가 다른 reader가 그것을 믿게 된다.
        idCardMatchStatus: admin.firestore.FieldValue.delete(),
        idCardMatchEvidenceSource: admin.firestore.FieldValue.delete(),
        idCardMatchAssurance: admin.firestore.FieldValue.delete(),
        idCardMatchDocumentVersion: admin.firestore.FieldValue.delete(),
        idCardMatchEvaluatedAt: admin.firestore.FieldValue.delete(),
        ...(idDeleteTarget ? {
          idDocumentOrphanPaths: admin.firestore.FieldValue.arrayUnion(idDeleteTarget),
        } : {}),
      });
      for (const grantDoc of activeGrantsSnap.docs) {
        tx.update(grantDoc.ref, {
          status: "revoked",
          revokedAt: idDeleteNow,
          revokeReason: "ID_CARD_DELETED",
        });
      }
    });
    if (activeGrantsSnap.docs.length > 0) {
      console.info(`[callableDeleteIdCard] active grant ${activeGrantsSnap.docs.length}개 revoke (uid=${callerUid})`);
    }

    // 2. Storage 삭제 best-effort (Firestore 성공 후). 실패하면 정리 대기에 남고
    //   다음 신분증 제출의 정리(drain)가 다시 지운다.
    if (idDeleteTarget) {
      try {
        if (idDeleteGenUnknown) throw new Error("generation unknown");
        if (idDeleteGen !== null) {
          try {
            await admin.storage().bucket().file(idDeleteTarget)
              .delete({ifGenerationMatch: idDeleteGen});
          } catch (de) {
            if ((de as {code?: number})?.code !== 404) throw de; // 이미 없음 = 성공
          }
        }
        await db.collection("users").doc(callerUid).update({
          idDocumentOrphanPaths:
            admin.firestore.FieldValue.arrayRemove(idDeleteTarget),
        });
      } catch (e) {
        console.warn(`[callableDeleteIdCard] Storage 삭제 실패 — 정리 대기 유지: ${e}`);
      }
    }

    return {success: true};
  }
);

// ── callableReviewUserDocument ────────────────────────────
// [DOCUMENT-VERIFICATION-INTEGRITY-R0] 제출 문서에 대한 **사람의 판정**.
//
//   기기 OCR은 보안 통제가 아니다 — 서버가 독립적으로 확인할 방법이 없다.
//   그래서 권위 있는 통과는 이 경로 하나뿐이다. 그 사실을 상태 이름이
//   말한다: SELF_CHECK_PASSED는 "클라이언트가 그렇게 주장함"이고
//   MANUAL_APPROVED만 "사람이 확인함"이다.
//
//   [CLAUDE.md] `callableAdminVerifyIdCard` 같은 **사전 승인 게이트**를
//   만들지 않는다는 기존 정책과 충돌하지 않는다. 이것은 지원 자격을 막는
//   게이트가 아니라, 이미 제출된 문서를 사후에 검토하는 경로다 —
//   승인 없이도 지원은 지금과 똑같이 가능하다. 반려만 차단으로 이어진다.
//
// Input:  { targetUserId, documentType: "ID_CARD"|"BANKBOOK",
//           decision: "APPROVE"|"REJECT"|"REQUEST_REUPLOAD", note? }
// Output: { success: true, state }
export const callableReviewUserDocument = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const reviewerUid = requireAuth(request);
    const {targetUserId, documentType, decision, note} = request.data as {
      targetUserId?: string; documentType?: string;
      decision?: string; note?: string;
    };
    if (!targetUserId || typeof targetUserId !== "string") {
      throw new HttpsError("invalid-argument", "targetUserId가 필요합니다.");
    }
    if (documentType !== "ID_CARD" && documentType !== "BANKBOOK") {
      throw new HttpsError("invalid-argument", "지원하지 않는 문서 유형입니다.");
    }
    const DECISIONS = ["APPROVE", "REJECT", "REQUEST_REUPLOAD"];
    if (typeof decision !== "string" || !DECISIONS.includes(decision)) {
      throw new HttpsError("invalid-argument", "지원하지 않는 검토 결과입니다.");
    }
    if (note !== undefined && (typeof note !== "string" || note.length > 500)) {
      throw new HttpsError("invalid-argument", "사유는 500자 이하여야 합니다.");
    }
    // 민감 문서를 보는 판단이므로 SUPER_ADMIN 전용이다.
    await requireSuperAdmin(reviewerUid, "문서 검토 권한이 없습니다.");

    const nextState = decision === "APPROVE" ? DOC_MANUAL_APPROVED :
      (decision === "REJECT" ? DOC_MANUAL_REJECTED : DOC_REUPLOAD_REQUIRED);
    const prefix = documentType === "ID_CARD" ? "idCard" : "bankbook";
    const targetRef = db.collection("users").doc(targetUserId);

    await db.runTransaction(async (tx) => {
      const fresh = await tx.get(targetRef);
      if (!fresh.exists) {
        throw new HttpsError("not-found", "대상 사용자를 찾을 수 없습니다.");
      }
      const d = fresh.data() ?? {};
      // 제출된 문서가 있어야 검토할 수 있다.
      const hasDoc = documentType === "ID_CARD" ?
        (d["idCardImagePath"] != null || d["idCardImageUrl"] != null) :
        (d["bankbookImagePath"] != null || d["bankbookImageUrl"] != null);
      if (!hasDoc) {
        throw new HttpsError("failed-precondition", "제출된 문서가 없습니다.");
      }
      const patch: Record<string, unknown> = {
        [`${prefix}DocumentState`]: nextState,
        [`${prefix}ReviewedBy`]: reviewerUid,
        [`${prefix}ReviewedAt`]: admin.firestore.FieldValue.serverTimestamp(),
        [`${prefix}ReviewNote`]: note ?? null,
      };
      // 반려·재등록 요구는 legacy prerequisite도 함께 내린다 —
      // 상태만 바꾸고 지원이 계속 가능하면 반려가 아무 뜻도 갖지 못한다.
      if (documentType === "ID_CARD" && nextState !== DOC_MANUAL_APPROVED) {
        patch["isIdVerified"] = false;
      }
      tx.update(targetRef, patch);
      // [L56 r6] 근로자 검토 결과 알림 — 검토와 같은 거래의 작업(예전: 커밋 뒤 .catch 로 삼킴). 문구 그대로.
      {
        const label = documentType === "ID_CARD" ? "신분증" : "통장사본";
        const body = nextState === DOC_MANUAL_APPROVED ?
          `${label} 확인이 완료되었습니다.` :
          (nextState === DOC_MANUAL_REJECTED ?
            `${label} 확인이 반려되었습니다. 다시 등록해주세요.` :
            `${label}을(를) 다시 등록해주세요.`);
        const rvJobRef = db.collection(NOTIF_JOB_COL).doc();
        tx.create(rvJobRef, srvNotificationJobDoc("direct", {
          sourceKind: "documentReviewed",
          sourceId: targetUserId,
          recipientUid: targetUserId,
          notificationId: `documentReviewed_${targetUserId}_${rvJobRef.id}`,
          payload: {
            userId: targetUserId,
            type: "documentReviewed",
            title: `${label} 확인 결과`,
            body: note && note.length > 0 ? `${body}\n사유: ${note}` : body,
            data: {documentType, action: "documentManagement"},
            isRead: false,
            createdAt: admin.firestore.FieldValue.serverTimestamp(),
            readAt: null,
          },
        }));
      }
    });

    // [L56 r6] 근로자 검토 결과 알림은 위 거래의 작업이 만든다 — 커밋 뒤 알림 쓰기 0.

    return {success: true, state: nextState};
  }
);

// ── callableRequestDocumentCorrection ───────────────────────
// [R1.2] 관리자가 "다시 등록해주세요"를 보낸다.
//
//   이것은 거절이 아니다. 지원서는 PENDING 그대로고, 신뢰도에 아무 영향이
//   없다. 알림은 이 요청의 부수효과일 뿐이고, 근로자 할 일은 이 문서가
//   OPEN인지로 정해진다 — 알림을 읽었다고 할 일이 끝나지 않는다.
export const callableRequestDocumentCorrection = onCall(
  {region: "asia-northeast3", enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const callerUid = requireAuth(request);
    const {
      applicationId, businessId, targetUid, documentType, reasonCode, note,
    } = request.data as {
        applicationId?: string; businessId?: string; targetUid?: string;
        documentType?: string; reasonCode?: string; note?: string;
      };
    if (!applicationId || !businessId || !targetUid) {
      throw new HttpsError("invalid-argument", "요청 정보가 부족합니다.");
    }
    if (documentType !== DOC_TYPE_ID && documentType !== DOC_TYPE_BANKBOOK) {
      throw new HttpsError("invalid-argument", "지원하지 않는 문서 유형입니다.");
    }
    const REASONS =
      ["BLURRY", "UNREADABLE", "MISMATCH", "WRONG_DOCUMENT", "OTHER"];
    if (typeof reasonCode !== "string" || !REASONS.includes(reasonCode)) {
      throw new HttpsError("invalid-argument", "지원하지 않는 사유입니다.");
    }
    if (note !== undefined && (typeof note !== "string" || note.length > 500)) {
      throw new HttpsError("invalid-argument", "사유는 500자 이하여야 합니다.");
    }
    await assertBizAdmin(callerUid, businessId);
    if (!await srvCanReviewApplicantDocuments(callerUid, businessId)) {
      throw new HttpsError("permission-denied", "서류 보완을 요청할 권한이 없습니다.");
    }
    const appSnap =
      await db.collection("applications").doc(applicationId).get();
    if (!appSnap.exists) throw new HttpsError("not-found", "지원서를 찾을 수 없습니다.");
    const block =
      await srvApplicantReviewAccessBlockAsync(appSnap.data()!, businessId, targetUid);
    if (block) throw new HttpsError("permission-denied", block);

    const workerSnap = await db.collection("users").doc(targetUid).get();
    const versions = srvDocumentVersionsOf(workerSnap.data() ?? {});
    const atRequest =
      documentType === DOC_TYPE_ID ? versions.id : versions.bankbook;

    // 같은 (사업장·근로자·문서)에 열린 요청은 하나다.
    //   결정적 id로 경합시킨다 — 쿼리로 "있나" 보는 것은 uniqueness가 아니다.
    const reqId = `${businessId}_${targetUid}_${documentType}`;
    const reqRef = db.collection(DOC_CORRECTION_COL).doc(reqId);
    const now = admin.firestore.Timestamp.now();
    const created = await db.runTransaction(async (tx) => {
      const fresh = await tx.get(reqRef);
      if (fresh.exists &&
          CORRECTION_LIVE.includes((fresh.get("status") as string) ?? "")) {
        return false; // 이미 열려 있다 — 멱등
      }
      tx.set(reqRef, {
        businessId, workerUid: targetUid, documentType,
        status: CORRECTION_OPEN,
        reasonCode, reasonNote: note ?? null,
        requestedBy: callerUid, requestedAt: now,
        sourceApplicationId: applicationId,
        documentVersionAtRequest: atRequest,
        resolvedAt: null,
      });
      // [L56 r6] 근로자 재등록 요청 알림 — 보완 요청 생성과 같은 거래의 작업(예전: 커밋 뒤 · 실패 삼킴). 결정적 id 그대로.
      {
        const label = documentType === DOC_TYPE_ID ? "신분증" : "통장사본";
        const bizName =
          (appSnap.get("businessName") as string | undefined) ?? "사업장";
        const dcJobRef = db.collection(NOTIF_JOB_COL).doc();
        tx.create(dcJobRef, srvNotificationJobDoc("direct", {
          sourceKind: "documentReuploadRequested",
          sourceId: reqId,
          recipientUid: targetUid,
          notificationId: `doc_correction_${reqId}_${now.toMillis()}`,
          payload: {
            userId: targetUid,
            type: "documentReuploadRequested",
            title: `${label}을(를) 다시 등록해주세요`,
            body: `${bizName}에서 ${label} 재등록을 요청했습니다.`,
            data: {
              applicationId, businessId, documentType, requestId: reqId,
              action: "documentManagement",
            },
            isRead: false,
            createdAt: admin.firestore.FieldValue.serverTimestamp(),
            readAt: null,
          },
        }));
      }
      return true;
    });

    // 검토 상태도 함께 내린다 — 보완을 요청했는데 확인 완료로 남아 있으면 안 된다.
    const reviewRef = db.collection(BIZ_DOC_REVIEW_COL)
      .doc(srvBizReviewId(businessId, targetUid));
    await reviewRef.set({
      businessId, workerUid: targetUid,
      [documentType === DOC_TYPE_ID ? "idDecision" : "bankDecision"]:
        REVIEW_REUPLOAD_REQUIRED,
      reviewedBy: callerUid, reviewedAt: now, updatedAt: now,
    }, {merge: true});

    // [L56 r6] 근로자 재등록 요청 알림은 위 거래의 작업이 만든다(새로 연 요청만) — 커밋 뒤 알림 쓰기 0.
    return {success: true, requestId: reqId, alreadyOpen: !created};
  }
);

// ── callableGetMyDocumentCorrections ────────────────────────
// [R1.2] 근로자 Home Task의 source — 알림이 아니라 이 상태다.
export const callableGetMyDocumentCorrections = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const workerUid = requireAuth(request);
    const snap = await db.collection(DOC_CORRECTION_COL)
      .where("workerUid", "==", workerUid)
      .where("status", "==", CORRECTION_OPEN)
      .limit(20).get();

    // [PII-DOC-R1.6.1 §13] 지급 보완 요청은 **실제로 준비가 회복됐는지**
    //   다시 판정한 뒤에만 닫는다.
    //
    //   업로드에 성공했다는 사실만으로 해결됐다고 추측하지 않는다.
    //   새 통장사본이 계좌와 안 맞을 수도 있고, 계좌만 고치고 통장사본을
    //   안 올렸을 수도 있다. 그 경우 할 일은 사라지면 안 된다.
    //
    //   판정 시점이 곧 근로자가 할 일을 확인하는 시점이므로 여기서 한다.
    const payrollDocs = snap.docs.filter((d) =>
      d.get("sourceDomain") === CORRECTION_DOMAIN_PAYROLL);
    const resolvedIds = new Set<string>();
    if (payrollDocs.length > 0) {
      try {
        const userSnap = await db.collection("users").doc(workerUid).get();
        const ud = userSnap.data();
        const reviewSnaps = await db.getAll(...payrollDocs.map((d) =>
          db.collection(BIZ_DOC_REVIEW_COL).doc(
            srvBizReviewId(d.get("businessId") as string, workerUid))));
        const now = admin.firestore.Timestamp.now();
        const batch = db.batch();
        let n = 0;
        payrollDocs.forEach((d, i) => {
          const pr = srvResolvePayrollReadiness(ud, reviewSnaps[i]?.data());
          if (!pr.ready) return;
          batch.update(d.ref, {status: CORRECTION_RESOLVED, resolvedAt: now});
          resolvedIds.add(d.id);
          n++;
        });
        if (n > 0) await batch.commit();
      } catch (e) {
        // 닫지 못해도 할 일이 남을 뿐이다 — 없는 할 일을 만들지는 않는다.
        console.error("[getMyDocumentCorrections] 지급 보완 재판정 실패:", e);
      }
    }
    const live = snap.docs.filter((d) => !resolvedIds.has(d.id));

    // 사업장명은 요청 문서에 없다 — 화면 문맥용으로만 붙인다.
    const bizIds = [...new Set(live.map((d) => d.get("businessId") as string))];
    const bizNames = new Map<string, string>();
    await Promise.all(bizIds.map(async (id) => {
      const b = await db.collection("businesses").doc(id).get();
      bizNames.set(id, (b.get("name") as string | undefined) ?? "");
    }));
    return {
      requests: live.map((d) => ({
        requestId: d.id,
        businessId: d.get("businessId"),
        businessName: bizNames.get(d.get("businessId") as string) ?? "",
        documentType: d.get("documentType"),
        // [R1.6.1] 지원 검토에서 온 것인지 지급에서 온 것인지 구분한다.
        sourceDomain:
          d.get("sourceDomain") ?? CORRECTION_DOMAIN_APPLICATION,
        payrollReadinessState: d.get("payrollReadinessState") ?? null,
        reasonCode: d.get("reasonCode") ?? null,
        reasonNote: d.get("reasonNote") ?? null,
        requestedAtMs:
          (d.get("requestedAt") as admin.firestore.Timestamp | undefined)
            ?.toMillis() ?? null,
      })),
    };
  }
);

// ── callableGetDocumentsPendingReview ─────────────────────
// [DOCUMENT-VERIFICATION-INTEGRITY-R0] 사람이 봐야 할 제출 문서 목록.
//   기기 확인이 통과하지 못한 채 제출된 것들이다.
export const callableGetDocumentsPendingReview = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    await requireSuperAdmin(callerUid, "문서 검토 권한이 없습니다.");
    const NEEDS_REVIEW =
      [DOC_SELF_CHECK_OVERRIDDEN, DOC_MANUAL_REVIEW_REQUIRED];
    const [idSnap, bbSnap] = await Promise.all([
      db.collection("users")
        .where("idCardDocumentState", "in", NEEDS_REVIEW).limit(100).get(),
      db.collection("users")
        .where("bankbookDocumentState", "in", NEEDS_REVIEW).limit(100).get(),
    ]);
    const row = (d: admin.firestore.QueryDocumentSnapshot, type: string) => {
      const isId = type === "ID_CARD";
      return {
        uid: d.id,
        name: (d.get("koreanName") ?? d.get("legalName") ??
          d.get("name") ?? "") as string,
        // [PII-DOC-R1.1] users.isForeign은 writer가 없는 필드였다 — 항상 false였다.
        isForeign: srvIsForeignIdentity(d.data()),
        documentType: type,
        state: d.get(isId ? "idCardDocumentState" : "bankbookDocumentState"),
        selfCheck:
          d.get(isId ? "idCardSelfCheck" : "bankbookSelfCheck") ?? null,
        submittedAtMs:
          (d.get("idCardSubmittedAt") as admin.firestore.Timestamp | undefined)
            ?.toMillis() ?? null,
      };
    };
    return {
      items: [
        ...idSnap.docs.map((d) => row(d, "ID_CARD")),
        ...bbSnap.docs.map((d) => row(d, "BANKBOOK")),
      ],
    };
  }
);

/** [C277-02] 새 계정 등록증의 세무 레코드 출처 — 옛 FOREIGN_SIGNUP 과 구분한다. */
const TAX_ID_SOURCE_FOREIGN_DOCUMENT = "FOREIGN_ID_DOCUMENT";

// ── callableRegisterForeignIdDocument ─────────────────────
// [ALFIT-AUTH-KAKAO-ONBOARDING.1 §5 · C277-02] 새 흐름 계정의 외국인등록증 **최초** 등록.
//
//   이것이 하는 일: 서류 분류(nationalityStatus unknown → foreign, 출처
//   foreign_id_document) · 이름 3종(legalName/koreanName 독립) · 체류 정보 ·
//   KG 생년과의 일치 확인 · KG 가 성별을 주지 않았을 때만 번호에서 보완 ·
//   수집 ON 이면 세무 식별번호 등록.
//   이것이 하지 않는 일: 가입 identity(옛 foreignIdFingerprints sentinel)·중복가입
//   판정·pending→active·SUPER_ADMIN 사전심사. 13자리 원문은 users/로그에 남기지 않는다.
//   서류 지문(foreignIdDocumentFingerprint)은 세무 회복 대조용 서류 근거이지
//   가입 uniqueness key 가 아니다. OCR·자가입력은 입력 보조이며 국적·진위·취업자격
//   검증이 아니다.
export const callableRegisterForeignIdDocument = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const uid = requireAuth(request);
    const {
      rawForeignId, legalName: legalNameRaw, koreanName: koreanNameRaw,
      visaType: visaTypeRaw, stayExpiryDate: stayExpiryDateRaw,
    } = (request.data ?? {}) as {
      rawForeignId?: string; legalName?: string; koreanName?: string;
      visaType?: string; stayExpiryDate?: string;
    };
    const normalized = normalizeForeignId(rawForeignId ?? "");
    const derived = normalized ? skDeriveFromForeignId(normalized) : null;
    if (!normalized || !derived) {
      throw new HttpsError("invalid-argument", `FOREIGN_ID_FORMAT ${FOREIGN_ID_FORMAT_MESSAGE}`,
        {reason: "FOREIGN_ID_FORMAT"});
    }
    const docFp = computeForeignIdFingerprint(normalized);

    const taxEnabled = await srvIsTaxIdentityCollectionEnabled();
    let taxFp: string | null = null;
    let taxEnc: string | null = null;
    if (taxEnabled) {
      try {
        taxFp = srvTaxIdentifierFingerprint(normalized);
        taxEnc = srvEncryptTaxIdentifier(normalized);
      } catch (taxErr) {
        console.error("[foreignIdDocument] 세무 identity 준비 실패 — 세무 레코드 생략", taxErr);
        taxFp = null;
        taxEnc = null;
      }
    }
    const trimmed = (v: unknown): string | null => {
      if (typeof v !== "string") return null;
      const t = v.trim();
      return t.length > 0 ? t.slice(0, 100) : null;
    };
    const stayExpiryTs = (() => {
      if (!stayExpiryDateRaw) return undefined;
      const parsed = new Date(stayExpiryDateRaw);
      if (isNaN(parsed.getTime())) return undefined;
      return admin.firestore.Timestamp.fromDate(parsed);
    })();
    const legalNameValue = trimmed(legalNameRaw);
    const koreanNameValue = trimmed(koreanNameRaw);
    const profilePatch: Record<string, unknown> = {
      ...(legalNameValue ? {legalName: legalNameValue} : {}),
      ...(koreanNameValue ? {koreanName: koreanNameValue} : {}),
      ...(visaTypeRaw ? {visaType: String(visaTypeRaw).trim().slice(0, 20)} : {}),
      ...(stayExpiryTs ? {stayExpiryDate: stayExpiryTs} : {}),
    };

    const userRef = db.collection("users").doc(uid);
    const taxRef = db.collection(TAX_ID_COL).doc(uid);
    const reject = (reason: string, msg: string): HttpsError =>
      new HttpsError("failed-precondition", `${reason} ${msg}`, {reason});
    await db.runTransaction(async (tx) => {
      const cur = (await tx.get(userRef)).data();
      const taxSnap = (taxEnc && taxFp) ? await tx.get(taxRef) : null;
      if (!cur) throw new HttpsError("not-found", "사용자 정보를 찾을 수 없습니다.");
      srvAssertNotDeletingAccount(cur);
      if (!skIsNewCohortUser(cur)) {
        throw reject("LEGACY_ACCOUNT", "이 계정은 이 방식으로 등록할 수 없습니다. 고객센터로 문의해 주세요.");
      }
      const ns = cur["nationalityStatus"];
      if (ns === "foreign" && cur["foreignIdDocumentFingerprint"] === docFp) {
        // 같은 서류 재제출 — 프로필 필드만 갱신(멱등).
        if (Object.keys(profilePatch).length > 0) tx.update(userRef, profilePatch);
        return;
      }
      if (ns !== "unknown") {
        throw reject("NATIONALITY_ALREADY_SET", "이미 신분 서류 종류가 정해진 계정입니다. 고객센터로 문의해 주세요.");
      }
      // [D-2] KG 가 확인한 생년과 등록증 생년이 다르면 같은 사람의 서류로 보지 않는다.
      const kgBirth = skTsToYmd(cur["birthDate"]);
      if (kgBirth !== null && kgBirth !== derived.birthDate) {
        throw reject("FOREIGN_ID_BIRTHDATE_MISMATCH", "본인인증 정보의 생년월일과 등록번호가 다릅니다.");
      }
      const kgGender = cur["gender"] as string | undefined;
      if (kgGender && kgGender !== derived.gender) {
        throw reject("FOREIGN_ID_GENDER_MISMATCH", "본인인증 정보와 등록번호가 다릅니다.");
      }
      const patch: Record<string, unknown> = {
        ...profilePatch,
        nationalityStatus: "foreign",
        nationalitySource: "foreign_id_document",
        nationalityAt: admin.firestore.FieldValue.serverTimestamp(),
        foreignIdDocumentFingerprint: docFp,
      };
      if (kgBirth === null) {
        const bts = srvPassBirthDateToTimestamp(derived.birthDate);
        if (bts) patch["birthDate"] = bts;
      }
      if (!kgGender) {
        // KG 가 성별을 주지 않았을 때만 보완한다 — 기준을 서버가 확정했다는 표시와 함께.
        patch["gender"] = derived.gender;
        Object.assign(patch, srvIdentityBasisPatch(IDENTITY_BASIS_FOREIGN));
      }
      tx.update(userRef, patch);
      if (taxEnc && taxFp && taxSnap && !taxSnap.exists) {
        tx.set(taxRef, {
          uid,
          identifierType: TAX_ID_TYPE_FOREIGN,
          encryptedIdentifier: taxEnc,
          identifierFingerprint: taxFp,
          registrationSource: TAX_ID_SOURCE_FOREIGN_DOCUMENT,
          documentMatchOutcome: DOC_FIELD_UNASSESSED,
          documentMatchIdDocumentVersion: null,
          registeredAt: admin.firestore.FieldValue.serverTimestamp(),
          updatedAt: admin.firestore.FieldValue.serverTimestamp(),
        });
      }
    });
    console.info(`[foreignIdDocument] registered | tax=${!!taxEnc}`);
    return {success: true, nationalityStatus: "foreign"};
  }
);

// ── callableMigrateIdCardPaths ────────────────────────────
// [BUG-ID-01 MIGRATION] 레거시 idCardImageUrl → idCardImagePath 일괄 전환
// SUPER_ADMIN 전용. dryRun=true(기본)에서는 Firestore/Storage를 변경하지 않고 대상만 집계.
//
// 각 사용자에 대해:
//   1. idCardImageUrl에서 Storage path 추출
//   2. Storage 파일 존재 확인
//   3. idCardImagePath 설정 (이미 있으면 overwrite)
//   4. Firebase Storage download token 무효화
//   5. idCardImageUrl Firestore 필드 제거
//
// Input: { dryRun?: boolean, batchSize?: number, startAfterCursor?: string }
// Output: { dryRun, migrated, skipped, failed, hasMore, nextCursor, details[] }
export const callableMigrateIdCardPaths = onCall(
  {region: "asia-northeast3", enforceAppCheck: true, timeoutSeconds: 540},
  async (request) => {
    const callerUid = requireAuth(request);

    // SUPER_ADMIN 전용
    await requireSuperAdmin(callerUid, "슈퍼관리자 권한이 필요합니다.");

    const {
      dryRun = true,
      batchSize: rawBatchSize = 50,
      startAfterCursor,
    } = (request.data ?? {}) as {
      dryRun?: boolean;
      batchSize?: number;
      startAfterCursor?: string;
    };
    const batchSize = Math.min(Math.max(1, rawBatchSize as number), 200);

    // 모든 사용자를 document ID 순으로 순회 (idCardImageUrl 필터는 코드에서 처리 — 별도 index 불필요)
    let query: FirebaseFirestore.Query<FirebaseFirestore.DocumentData> = db
      .collection("users")
      .orderBy(admin.firestore.FieldPath.documentId())
      .limit(batchSize + 1);
    if (startAfterCursor) {
      query = query.startAfter(startAfterCursor);
    }
    const snap = await query.get();
    const hasMore = snap.docs.length > batchSize;
    const docs = hasMore ? snap.docs.slice(0, batchSize) : snap.docs;
    const nextCursor = (hasMore && docs.length > 0) ? docs[docs.length - 1].id : null;

    // idCardImageUrl 이 있는 사용자만 처리
    const targets = docs.filter((doc) => {
      const url = doc.data().idCardImageUrl;
      return typeof url === "string" && url.length > 0;
    });

    let migrated = 0;
    let skipped = 0;
    let failed = 0;
    const details: Array<{uid: string; status: string; note: string}> = [];

    for (const doc of targets) {
      const uid = doc.id;
      const data = doc.data();
      const imageUrl = data.idCardImageUrl as string;
      const existingPath = data.idCardImagePath as string | undefined;

      // URL에서 Storage path 추출
      const pathMatch = imageUrl.match(/\/o\/([^?#]+)/);
      if (!pathMatch) {
        failed++;
        details.push({uid, status: "failed", note: "URL 파싱 실패 — 예상 외 형식"});
        continue;
      }
      const storagePath = decodeURIComponent(pathMatch[1]);

      // path가 본인 경로가 아니면 skip (보안 가드)
      if (!storagePath.startsWith(`users/${uid}/`)) {
        skipped++;
        details.push({uid, status: "skipped", note: `path 불일치: ${storagePath}`});
        continue;
      }

      // Storage 파일 존재 확인
      let fileExists = false;
      try {
        [fileExists] = await admin.storage().bucket().file(storagePath).exists();
      } catch (existsErr) {
        failed++;
        details.push({uid, status: "failed", note: `Storage exists 확인 실패: ${existsErr}`});
        continue;
      }
      if (!fileExists) {
        // 파일 없음 — URL만 참조, 파일은 이미 삭제됨 → Firestore 필드만 정리
        if (!dryRun) {
          try {
            await db.collection("users").doc(uid).update({
              idCardImageUrl: admin.firestore.FieldValue.delete(),
            });
            details.push({uid, status: "migrated", note: "파일 없음 — idCardImageUrl만 제거"});
            migrated++;
          } catch (updateErr) {
            failed++;
            details.push({uid, status: "failed", note: `Firestore update 실패(파일없음): ${updateErr}`});
          }
        } else {
          details.push({uid, status: "migrated(dry)", note: "파일 없음 — idCardImageUrl 제거 예정"});
          migrated++;
        }
        continue;
      }

      if (dryRun) {
        migrated++;
        details.push({
          uid,
          status: "migrated(dry)",
          note: existingPath
            ? `path 이미 있음(${existingPath}) — token revoke + URL 제거 예정`
            : `path 신규 설정(${storagePath}) 예정`,
        });
        continue;
      }

      // [LIVE] token 무효화
      try {
        await admin.storage().bucket().file(storagePath).setMetadata({
          metadata: {firebaseStorageDownloadTokens: ""},
        });
      } catch (revokeErr) {
        console.warn(`[migration] uid=${uid} token revoke 실패 (계속): ${revokeErr}`);
      }

      // Firestore 업데이트: path 설정 + URL 제거
      try {
        await db.collection("users").doc(uid).update({
          idCardImageUrl: admin.firestore.FieldValue.delete(),
          idCardImagePath: storagePath,
        });
        migrated++;
        details.push({
          uid,
          status: "migrated",
          note: existingPath ? "path 덮어쓰기 + URL 제거" : "path 설정 + URL 제거",
        });
      } catch (updateErr) {
        failed++;
        details.push({uid, status: "failed", note: `Firestore update 실패: ${updateErr}`});
      }
    }

    return {dryRun, migrated, skipped, failed, hasMore, nextCursor, details};
  }
);
