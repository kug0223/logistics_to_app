// wage/tax_identity_write.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-04 S2-분할 · wage/tax_identity.ts 에서 나눔).
import {HttpsError} from "firebase-functions/v2/https";
import * as admin from "firebase-admin";
import {isNewCohortUser as skIsNewCohortUser} from "../auth/signup_core";
import {assertBizAdmin, srvCanReviewApplicantDocuments, requireAuth} from "../common/guard";
import {onCall, srvAssertNotDeletingAccount} from "../common/callable";
import {
  BIZ_DOC_REVIEW_COL,
  CORRECTION_LIVE,
  CORRECTION_OPEN,
  CORRECTION_RESOLVED,
  DOC_CORRECTION_COL,
  DOC_FIELD_MATCHED,
  DOC_FIELD_MISMATCH,
  DOC_FIELD_UNASSESSED,
  DOC_FIELD_UNREADABLE,
  DOC_TYPE_ID,
  MATCH_ASSURANCE_CLIENT_EVIDENCE,
  MATCH_SOURCE_CLIENT_OCR,
  REVIEW_NOT_REVIEWED,
  srvBizReviewId,
  srvDocFieldOutcome,
  srvDocumentVersionsOf,
  srvEvaluateMatchStatus,
  srvIsOwnedIdCardObjectPath,
} from "../common/documents";
import {db} from "../common/firebase";
import {
  FOREIGN_ID_FORMAT_MESSAGE,
  TAX_ID_COL,
  TAX_ID_TYPE_FOREIGN,
  computeForeignIdFingerprint,
  normalizeForeignId,
  srvEncryptTaxIdentifier,
  srvHasCurrentTaxDocumentMismatch,
  srvIsTaxIdentityCollectionEnabled,
  srvTaxIdentifierFingerprint,
} from "../common/tax_identity";
import {
  TAX_ID_TYPE_KOREAN,
  TAX_ID_SOURCE_ONBOARDING,
  TAX_ID_SOURCE_FOREIGN_RECOVERY,
  srvDecryptTaxIdentifier,
  srvKoreanRrnLegacyChecksumOk,
  srvAssertTaxIdentityCollectionEnabled,
  srvLogTaxIdentityAudit,
  TAX_REVIEW_PURPOSE,
  TAX_PURPOSE_DENY_MSG,
  ID_DOC_DENY_MSG,
  TAX_REVIEW_OK,
  TAX_REVIEW_REUPLOAD,
  srvTaxIdentityFingerprint,
  CORRECTION_DOMAIN_TAX,
  srvHasActiveIdentityDocumentPurpose,
  srvHasCurrentTaxIdentityPurpose,
  srvAssertTaxIdentityAuthority,
  srvValidateKoreanTaxIdentifierOrThrow,
} from "./tax_identity";

// [FULL13-REEVAL] 세무 식별번호(근로자가 입력한 전체 13자리)가 생기거나 바뀌면
//   **지금 올라가 있는** 신분증 버전에 대한 자동 대조를 같은 거래에서 다시 계산한다.
//
//   왜 필요한가: 정책 순서는 PASS → 신분증 업로드 → 13자리 입력이다. 업로드 때는
//   기준 지문이 없어 UNASSESSED 로 남고, 등록은 그 판정을 다시 보지 않았다 —
//   정상 신청자도 자동 준비가 될 길이 없었다. 수정은 옛 지문으로 만든 MATCHED 를
//   그대로 두었다.
//
//   판정기·필터·신뢰수준은 업로드 경로(callableMarkIdCardVerified)와 같다:
//   앱 OCR 후보(CLIENT_EVIDENCE) ↔ 서버 HMAC 지문, 전체 13자리 일치만 MATCHED.
//   후보는 저장하지 않는다. 근거가 현재 버전에 묶여 있지 않으면 identifier 는
//   UNASSESSED — 옛 판정을 새 번호에 이어 쓰지 않는다.
/**
 * 업로드 경로와 같은 구조 필터 — 13자리 · 성별코드(내 1~4 / 외 5~8) · 실재 날짜.
 *
 * @param {unknown} raw 앱이 보낸 후보 목록
 * @param {boolean} isForeign 외국인 신원 여부
 * @return {string[]} 쓸 수 있는 후보
 */
function srvTaxReevalUsableCandidates(
  raw: unknown, isForeign: boolean
): string[] {
  const list = Array.isArray(raw) ?
    (raw as unknown[])
      .filter((c): c is string => typeof c === "string")
      .map((c) => c.replace(/\D/g, ""))
      .filter((c) => c.length === 13)
      .slice(0, 20) :
    [];
  return list.filter((digits) => {
    const code = Number(digits[6]);
    const allowed = isForeign ? [5, 6, 7, 8] : [1, 2, 3, 4];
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
}

interface SrvTaxIdReevalPlan {
  patch: Record<string, unknown> | null;
  identifier: string;
  bound: boolean;
  status: string | null;
  version: number;
}

/**
 * @param {FirebaseFirestore.DocumentData} cur 거래 안에서 읽은 users 문서
 * @param {string} fingerprint 새(또는 같은) 세무 지문
 * @param {unknown} evidenceRaw 앱이 **현재 업로드 신분증**을 다시 읽어 보낸 근거
 * @param {boolean} fingerprintChanged 지문이 바뀌었는가(수정)
 * @return {SrvTaxIdReevalPlan} users 에 쓸 patch(없으면 null)
 */
function srvPlanIdMatchReevalForTax(
  cur: FirebaseFirestore.DocumentData,
  fingerprint: string,
  evidenceRaw: unknown,
  fingerprintChanged: boolean
): SrvTaxIdReevalPlan {
  const curV = srvDocumentVersionsOf(cur).id;
  const hasDoc = typeof cur["idCardImagePath"] === "string" &&
    (cur["idCardImagePath"] as string).length > 0;
  if (!hasDoc || curV <= 0) {
    return {patch: null, identifier: DOC_FIELD_UNASSESSED, bound: false, status: null, version: curV};
  }
  const ev = evidenceRaw && typeof evidenceRaw === "object" ?
    evidenceRaw as Record<string, unknown> : null;
  // 근거로 인정하는 모양: 정수 버전 = 지금 버전 · 후보는 배열(빈 배열 = 읽기를 시도했지만 못 읽음).
  //   앱이 보낸 판정 단어(identifier 등)는 읽지 않는다 — 판정은 서버가 한다.
  const bound = !!ev && Number.isInteger(ev["idDocumentVersion"]) &&
    ev["idDocumentVersion"] === curV &&
    Array.isArray(ev["identifierCandidates"]);
  const prev = cur["idCardSelfCheck"] && typeof cur["idCardSelfCheck"] === "object" ?
    cur["idCardSelfCheck"] as Record<string, unknown> : null;
  const prevV2 = !!prev && prev["selfCheckVersion"] === 2;
  let selfCheck: Record<string, unknown>;
  let identifier: string;
  if (bound) {
    // [ALFIT-AUTH-KAKAO-ONBOARDING.1] 새 계정은 서류 분류(nationalityStatus)가 후보 종류를 정한다.
    const isForeign = (typeof cur["foreignIdentityFingerprint"] === "string" &&
      (cur["foreignIdentityFingerprint"] as string).length > 0) ||
      (skIsNewCohortUser(cur) && cur["nationalityStatus"] === "foreign");
    const usable = srvTaxReevalUsableCandidates(ev!["identifierCandidates"], isForeign);
    identifier = usable.length === 0 ? DOC_FIELD_UNREADABLE :
      (usable.some((c) => srvTaxIdentifierFingerprint(c) === fingerprint) ?
        DOC_FIELD_MATCHED : DOC_FIELD_MISMATCH);
    selfCheck = {
      selfCheckVersion: 2,
      name: srvDocFieldOutcome(ev!["name"]),
      identifier,
      ocrFailed: ev!["ocrFailed"] === true,
      overridden: false,
    };
  } else {
    // 현재 문서에 대한 새 근거가 없다. 등록(첫 지문)이면 업로드 때도 기준이 없었으니
    //   바뀔 것이 없다. 수정(지문 변경)이면 옛 번호로 만든 identifier 판정을 버린다.
    if (!fingerprintChanged) {
      return {patch: null, identifier: DOC_FIELD_UNASSESSED, bound: false, status: null, version: curV};
    }
    identifier = DOC_FIELD_UNASSESSED;
    selfCheck = {
      selfCheckVersion: 2,
      name: prevV2 ? srvDocFieldOutcome(prev!["name"]) : DOC_FIELD_UNASSESSED,
      identifier,
      ocrFailed: !!prev && prev["ocrFailed"] === true,
      overridden: !!prev && prev["overridden"] === true,
    };
  }
  const status = srvEvaluateMatchStatus(selfCheck, {requireName: true});
  return {
    bound, identifier, status, version: curV,
    patch: {
      idCardSelfCheck: selfCheck,
      idCardMatchStatus: status,
      idCardMatchEvidenceSource: MATCH_SOURCE_CLIENT_OCR,
      idCardMatchAssurance: MATCH_ASSURANCE_CLIENT_EVIDENCE,
      // 문서는 그대로다 — 버전을 올리지 않는다(사업장 검토도 그대로 유효).
      idCardMatchDocumentVersion: curV,
      idCardMatchEvaluatedAt: admin.firestore.FieldValue.serverTimestamp(),
      // 새 필드를 두지 않는다 — rules 보호 목록(idCardMatch*) 안의 필드만 쓴다.
    },
  };
}

/**
 * [FULL13-REEVAL.2] 거래 안에서 읽은 users 로 존재·탈퇴를 판정한다.
 *
 *   거래 밖에서 읽은 값으로 `srvAssertNotDeletingAccount` 를 부르는 것만으로는
 *   그 사이에 커밋된 탈퇴 barrier(callableDeleteAccountPreData — 같은 users 를
 *   거래로 쓴다)를 못 본다. 이 거래의 읽기 집합에 users 를 넣으면 barrier 가
 *   끼어든 경우 거래가 다시 실행되고 여기서 막힌다.
 *
 * @param {FirebaseFirestore.DocumentSnapshot} snap 거래 안에서 읽은 users
 * @return {FirebaseFirestore.DocumentData} users 데이터
 */
function srvTaxAssertUserWritableInTx(
  snap: FirebaseFirestore.DocumentSnapshot
): FirebaseFirestore.DocumentData {
  if (!snap.exists) {
    throw new HttpsError("not-found", "사용자 정보를 찾을 수 없습니다.");
  }
  const data = snap.data() ?? {};
  srvAssertNotDeletingAccount(data);
  return data;
}

/**
 * [FULL13-REEVAL.2] 세무 문서의 대조 결과 필드.
 *
 *   서버가 현재 버전에 묶어 판정한 값은 묶이지 않은 앱 단어로 덮지 않는다 —
 *   앱 단어는 MISMATCH 지원 차단에 쓰이므로 덮으면 차단이 풀린다.
 *
 * @param {SrvTaxIdReevalPlan} plan 재판정 계획
 * @param {string} clientWord 앱이 말한 대조 결과
 * @param {number | null} evaluatedIdV 거래 밖에서 읽은 문서 버전(옛 동작)
 * @param {FirebaseFirestore.DocumentSnapshot | null} cur 지금 세무 문서(같은 지문일 때만)
 * @return {Record<string, unknown>} 쓸 필드(없으면 빈 객체)
 */
function srvTaxDocMatchFields(
  plan: SrvTaxIdReevalPlan,
  clientWord: string,
  evaluatedIdV: number | null,
  cur: FirebaseFirestore.DocumentSnapshot | null
): Record<string, unknown> {
  if (plan.bound) {
    return {
      documentMatchOutcome: plan.identifier,
      documentMatchIdDocumentVersion: plan.version,
      documentMatchSource: "SERVER",
    };
  }
  if (cur?.exists && cur.get("documentMatchSource") === "SERVER" &&
      cur.get("documentMatchIdDocumentVersion") === plan.version) {
    return {};
  }
  return {
    documentMatchOutcome: clientWord,
    documentMatchIdDocumentVersion: evaluatedIdV,
    documentMatchSource: "CLIENT",
  };
}

// ── callableRegisterTaxIdentity ───────────────────────────────
// [§16] 최초 등록. 본인만. 값은 근로자가 직접 입력한 것이 canonical이다.
export const callableRegisterTaxIdentity = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const uid = requireAuth(request);
    // [§12·§13] UI 플래그는 보안 경계가 아니다. 서버에서 다시 막는다.
    await srvAssertTaxIdentityCollectionEnabled();

    const userSnap = await db.collection("users").doc(uid).get();
    if (!userSnap.exists) {
      throw new HttpsError("not-found", "사용자 정보를 찾을 수 없습니다.");
    }
    const ud = userSnap.data()!;
    // [R7-P4.4E.11C.0C.0a.4 §17·§50] 탈퇴 freeze 가 선 계정은 세무 identity 를
    //   새로 만들지 못한다. 이 문서는 Final 의 MUST_DELETE 대상이고, cleanup
    //   직후 다른 기기가 다시 만들면 완결성이 깨진다. 이미 읽은 snapshot 으로
    //   판단한다 — 추가 조회 0.
    srvAssertNotDeletingAccount(ud);
    const reqData = request.data as {
      rawIdentifier?: unknown; documentMatch?: unknown; documentEvidence?: unknown;
    };
    const normalized = await srvValidateKoreanTaxIdentifierOrThrow(
      reqData?.rawIdentifier, ud);
    // [§20] 대조 결과는 **근거**일 뿐 등록 가부를 정하지 않는다. 등록은
    //   위 서버 검증만으로 끝났다. 여기서 받는 것은 "지금 신분증과 같아
    //   보였는가"이고, 모르는 값은 UNASSESSED로 떨어진다.
    const regMatch = srvDocFieldOutcome(reqData?.documentMatch);
    const regEvaluatedIdV = srvDocumentVersionsOf(ud).id;

    // secret 검증은 여기서 처음 던진다 — 실패하면 아무것도 저장되지 않는다.
    const fingerprint = srvTaxIdentifierFingerprint(normalized);
    const encrypted = srvEncryptTaxIdentifier(normalized);

    const ref = db.collection(TAX_ID_COL).doc(uid);
    const regUserRef = db.collection("users").doc(uid);
    let regReeval: SrvTaxIdReevalPlan | null = null;
    const outcome = await db.runTransaction(async (tx) => {
      const cur = await tx.get(ref);
      // [FULL13-REEVAL] 읽기를 쓰기보다 먼저 — 같은 거래 스냅샷의 문서 버전에 묶는다.
      const regCurUser = srvTaxAssertUserWritableInTx(await tx.get(regUserRef));
      const plan = srvPlanIdMatchReevalForTax(
        regCurUser, fingerprint, reqData?.documentEvidence, false);
      regReeval = plan;
      if (cur.exists) {
        // [§61 D8] 같은 값 재등록은 성공으로 본다 — 재시도가 오류가 되면
        //   사용자는 무엇이 잘못됐는지 알 수 없다. 다른 값이면 수정 경로다.
        if (cur.get("identifierFingerprint") === fingerprint) {
          // [FULL13-REEVAL] 같은 번호 + 현재 신분증 근거 = 켜기 전 업로드의 재평가 경로.
          //   근거가 없으면 아무것도 바꾸지 않는다(이미 묶인 판정을 풀지 않는다).
          if (plan.bound && plan.patch) {
            tx.update(regUserRef, plan.patch);
            tx.update(ref, srvTaxDocMatchFields(plan, regMatch, regEvaluatedIdV, cur));
          }
          return "unchanged";
        }
        throw new HttpsError("already-exists",
          "이미 등록된 세무정보가 있습니다. 수정으로 변경해주세요.");
      }
      if (plan.patch) tx.update(regUserRef, plan.patch);
      tx.set(ref, {
        uid,
        identifierType: TAX_ID_TYPE_KOREAN,
        encryptedIdentifier: encrypted,
        identifierFingerprint: fingerprint,
        registrationSource: TAX_ID_SOURCE_ONBOARDING,
        // [§5] 구 검증부호 결과는 **근거로만** 남는다. 거짓이어도 정상
        //   등록이다 — 개편 이후 번호에는 그 규칙이 성립하지 않는다.
        legacyChecksumOk: srvKoreanRrnLegacyChecksumOk(normalized),
        // 서버가 판정했으면 그 값, 아니면 예전처럼 앱이 말한 값.
        ...srvTaxDocMatchFields(plan, regMatch, regEvaluatedIdV, null),
        registeredAt: admin.firestore.FieldValue.serverTimestamp(),
        updatedAt: admin.firestore.FieldValue.serverTimestamp(),
      });
      return "created";
    });
    if (outcome === "created") {
      await srvLogTaxIdentityAudit({
        actorUid: uid, targetUid: uid, action: "REGISTER",
        identifierType: TAX_ID_TYPE_KOREAN, newFingerprint: fingerprint,
      });
    }
    const regDone = regReeval as SrvTaxIdReevalPlan | null;
    if (regDone?.patch) {
      console.info(`[taxIdentity] REGISTER reeval uid=${uid} ` +
        `bound=${regDone.bound} match=${regDone.status}`);
    }
    return {success: true, outcome, idCardMatchStatus: regDone?.status ?? null};
  }
);

// ── callableUpdateTaxIdentity ─────────────────────────────────
// [§21] 본인 정정 전용. 지문이 바뀌므로 모든 사업장의 확인이 낡는다.
export const callableUpdateTaxIdentity = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const uid = requireAuth(request);
    await srvAssertTaxIdentityCollectionEnabled();

    const userSnap = await db.collection("users").doc(uid).get();
    if (!userSnap.exists) {
      throw new HttpsError("not-found", "사용자 정보를 찾을 수 없습니다.");
    }
    const updUd = userSnap.data()!;
    // [R7-P4.4E.11C.0C.0a.4 §17·§50] 탈퇴 freeze 가 선 계정은 변경도 막는다.
    srvAssertNotDeletingAccount(updUd);
    const updData = request.data as {
      rawIdentifier?: unknown; documentMatch?: unknown; documentEvidence?: unknown;
    };
    const normalized = await srvValidateKoreanTaxIdentifierOrThrow(
      updData?.rawIdentifier, updUd);
    const updMatch = srvDocFieldOutcome(updData?.documentMatch);
    const updEvaluatedIdV = srvDocumentVersionsOf(updUd).id;

    const fingerprint = srvTaxIdentifierFingerprint(normalized);
    const encrypted = srvEncryptTaxIdentifier(normalized);

    const ref = db.collection(TAX_ID_COL).doc(uid);
    const updUserRef = db.collection("users").doc(uid);
    let updReeval: SrvTaxIdReevalPlan | null = null;
    const prev = await db.runTransaction(async (tx) => {
      const cur = await tx.get(ref);
      const updCurUser = srvTaxAssertUserWritableInTx(await tx.get(updUserRef));
      if (!cur.exists) {
        throw new HttpsError("not-found",
          "등록된 세무정보가 없습니다. 먼저 등록해주세요.");
      }
      const old = (cur.get("identifierFingerprint") as string | null) ?? null;
      // [FULL13-REEVAL] 지문이 바뀌면 옛 번호로 만든 자동 대조는 무효다.
      const plan = srvPlanIdMatchReevalForTax(
        updCurUser, fingerprint, updData?.documentEvidence, old !== fingerprint);
      updReeval = plan;
      if (plan.patch) tx.update(updUserRef, plan.patch);
      if (old === fingerprint) {
        // 값은 그대로인데 대조만 다시 했을 수 있다 — 근거는 갱신한다.
        //   [FULL13-REEVAL.2] 서버가 지금 버전에 묶은 판정은 앱 단어로 덮지 않는다.
        const same = srvTaxDocMatchFields(plan, updMatch, updEvaluatedIdV, cur);
        if (Object.keys(same).length > 0) tx.update(ref, same);
        return null;
      }
      tx.update(ref, {
        encryptedIdentifier: encrypted,
        identifierFingerprint: fingerprint,
        legacyChecksumOk: srvKoreanRrnLegacyChecksumOk(normalized),
        // 지문이 바뀌면 옛 서버 판정은 새 번호에 대한 것이 아니다 — cur 를 넘기지 않는다.
        ...srvTaxDocMatchFields(plan, updMatch, updEvaluatedIdV, null),
        updatedAt: admin.firestore.FieldValue.serverTimestamp(),
      });
      return old;
    });
    if (prev !== null) {
      // [§44] 기존 REVIEWED_OK는 지문 불일치로 읽는 순간 STALE이 된다.
      //   자동으로 REVIEWED_OK를 옮겨 적지 않는다 — 사람이 다시 본다.
      await srvLogTaxIdentityAudit({
        actorUid: uid, targetUid: uid, action: "UPDATE",
        identifierType: TAX_ID_TYPE_KOREAN,
        oldFingerprint: prev, newFingerprint: fingerprint,
      });
    }
    const updDone = updReeval as SrvTaxIdReevalPlan | null;
    if (updDone?.patch) {
      console.info(`[taxIdentity] UPDATE reeval uid=${uid} ` +
        `bound=${updDone.bound} match=${updDone.status}`);
    }
    return {success: true, changed: prev !== null, idCardMatchStatus: updDone?.status ?? null};
  }
);

// ── callableRecoverForeignTaxIdentity ─────────────────────────
// [PII-B4-R1.4.1 §10~§21] 수집이 꺼져 있을 때 가입한 외국인의 복구 경로.
//
//   ── 왜 backfill이 아니라 재입력인가 ─────────────────────────
//
//   서버는 외국인등록번호 원문을 저장한 적이 없다. 남아 있는 것은
//   HMAC 지문뿐이고, 지문은 되돌릴 수 없다(§11). 그러므로 서버가 혼자
//   채울 수 있는 값이 아니다 — 본인이 다시 입력하는 수밖에 없다.
//
//   ── 왜 generic 등록이 아닌가 ────────────────────────────────
//
//   외국인에게 `callableRegisterTaxIdentity`를 열어 주면 신원 지문과
//   세무 번호가 **다른 값**이 될 수 있다. 같은 사람에 대해 두 컬렉션이
//   서로 다른 번호를 말하게 된다. 그래서 여기서는 입력값을 기존 신원
//   지문과 **대조해서 일치할 때만** 받는다(§14·§17).
//
//   틀리면 아무것도 쓰지 않는다. 신원을 덮어쓰지도, 세무를 만들지도
//   않는다 — 번호가 바뀐 것이라면 그것은 신원 재확인의 일이지
//   세무정보 정정이 아니다(§16).
export const callableRecoverForeignTaxIdentity = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const uid = requireAuth(request);
    // [§20] UI를 감춰 둔 것과 무관하게 서버에서 다시 막는다.
    await srvAssertTaxIdentityCollectionEnabled();

    const userSnap = await db.collection("users").doc(uid).get();
    if (!userSnap.exists) {
      throw new HttpsError("not-found", "사용자 정보를 찾을 수 없습니다.");
    }
    const ud = userSnap.data()!;
    // [R7-P4.4E.11C.0C.0a.4 §17·§50] 복구 경로도 같은 문서를 `set` 한다.
    srvAssertNotDeletingAccount(ud);
    // [ALFIT-AUTH-KAKAO-ONBOARDING.1 · 판정278 §3] 새 계정은 가입 sentinel 이 없다 — 대조 기준은
    //   가입 후 등록한 외국인등록증의 서류 지문이다(callableRegisterForeignIdDocument).
    const ownFp = skIsNewCohortUser(ud) ?
      (ud["foreignIdDocumentFingerprint"] as string | undefined) :
      (ud["foreignIdentityFingerprint"] as string | undefined);
    if (!ownFp) {
      // 외국인 신원이 없는 계정은 이 경로의 대상이 아니다.
      throw new HttpsError("failed-precondition",
        "외국인 신원 정보가 없어 이 방식으로 등록할 수 없습니다.");
    }

    const raw = (request.data as {rawForeignIdentifier?: unknown})
      ?.rawForeignIdentifier;
    const normalized = normalizeForeignId(
      typeof raw === "string" ? raw : "");
    if (!normalized) {
      throw new HttpsError("invalid-argument", FOREIGN_ID_FORMAT_MESSAGE);
    }

    // [§14] 신원 지문과 **정확히** 같아야 한다. 같은 secret, 같은 규칙.
    if (computeForeignIdFingerprint(normalized) !== ownFp) {
      // [§16·§21] 무엇이 틀렸는지 번호로 말하지 않는다. 상태만 말한다.
      console.warn(`[taxRecovery] 신원 지문 불일치 | uid=${uid} | idLen=${normalized.length}`);
      throw new HttpsError("failed-precondition",
        "입력한 외국인등록번호가 가입 시 등록한 번호와 다릅니다. " +
        "번호가 변경되었다면 고객센터로 문의해주세요.");
    }

    // [§17] 값 truth는 같고, 지문은 목적별로 다른 secret을 쓴다.
    const taxFp = srvTaxIdentifierFingerprint(normalized);
    const encrypted = srvEncryptTaxIdentifier(normalized);

    const ref = db.collection(TAX_ID_COL).doc(uid);
    const recUserRef = db.collection("users").doc(uid);
    const recEvidence = (request.data as {documentEvidence?: unknown} | undefined)
      ?.documentEvidence;
    let recReeval: SrvTaxIdReevalPlan | null = null;
    const outcome = await db.runTransaction(async (tx) => {
      const cur = await tx.get(ref);
      // [FULL13-REEVAL.2] 읽기 먼저 — 탈퇴·존재 판정과 현재 등록증 버전을 같은 스냅샷에서 본다.
      const recCurUser = srvTaxAssertUserWritableInTx(await tx.get(recUserRef));
      const plan = srvPlanIdMatchReevalForTax(recCurUser, taxFp, recEvidence, false);
      recReeval = plan;
      if (cur.exists) {
        // [§19] 이미 있으면 그대로 둔다. 같은 번호이므로 지문도 같다.
        //   [FULL13-REEVAL.2] 단, 현재 등록증 근거가 묶여 오면 재판정한다(등록의 unchanged 와 같다).
        if (plan.bound && plan.patch && cur.get("identifierFingerprint") === taxFp) {
          tx.update(recUserRef, plan.patch);
          tx.update(ref, srvTaxDocMatchFields(plan, DOC_FIELD_UNASSESSED, null, cur));
        }
        return "already_registered";
      }
      if (plan.patch) tx.update(recUserRef, plan.patch);
      tx.set(ref, {
        uid,
        identifierType: TAX_ID_TYPE_FOREIGN,
        encryptedIdentifier: encrypted,
        identifierFingerprint: taxFp,
        registrationSource: TAX_ID_SOURCE_FOREIGN_RECOVERY,
        // 등록증 대조는 가입 때 OCR 보조로만 했다 — 판정으로 올리지 않는다.
        //   [FULL13-REEVAL.2] 복구 때 현재 등록증 근거가 묶여 오면 서버 판정을 적는다.
        ...(plan.bound ?
          srvTaxDocMatchFields(plan, DOC_FIELD_UNASSESSED, null, null) :
          {documentMatchOutcome: DOC_FIELD_UNASSESSED, documentMatchIdDocumentVersion: null}),
        registeredAt: admin.firestore.FieldValue.serverTimestamp(),
        updatedAt: admin.firestore.FieldValue.serverTimestamp(),
      });
      return "created";
    });
    if (outcome === "created") {
      await srvLogTaxIdentityAudit({
        actorUid: uid, targetUid: uid, action: "FOREIGN_RECOVERY",
        identifierType: TAX_ID_TYPE_FOREIGN, newFingerprint: taxFp,
      });
    }
    const recDone = recReeval as SrvTaxIdReevalPlan | null;
    if (recDone?.patch) {
      console.info(`[taxIdentity] FOREIGN_RECOVERY reeval uid=${uid} ` +
        `bound=${recDone.bound} match=${recDone.status}`);
    }
    // [§21] 응답에 번호를 담지 않는다.
    return {success: true, outcome, idCardMatchStatus: recDone?.status ?? null};
  }
);

// ── callableGetTaxIdentityStatus ──────────────────────────────
// [§26·§27] 본인이 자기 등록 상태를 본다. **번호는 돌려주지 않는다.**
//   수집 활성화 여부와 무관하게 동작한다 — 상태를 못 읽으면 화면이
//   "등록 필요"인지 "이미 등록"인지 말할 수 없다.
export const callableGetTaxIdentityStatus = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const uid = requireAuth(request);
    const [snap, enabled] = await Promise.all([
      db.collection(TAX_ID_COL).doc(uid).get(),
      srvIsTaxIdentityCollectionEnabled(),
    ]);
    if (!snap.exists) {
      // [§12] 외국인인데 세무 레코드가 없다 — 수집이 꺼져 있던 때 가입한
      //   경우다. 그때만 복구 CTA를 띄운다. 정상 가입자는 이 상태가 아니다.
      const u = await db.collection("users").doc(uid).get();
      return {
        registered: false, identifierType: null, updatedAtMs: null,
        collectionEnabled: enabled,
        // [ALFIT-AUTH-KAKAO-ONBOARDING.1] 새 계정은 등록증 서류 지문이 있을 때 같은 회복 경로.
        foreignRecoveryAvailable:
          enabled && !!(skIsNewCohortUser(u.data()) ?
            (u.data() ?? {})["foreignIdDocumentFingerprint"] :
            (u.data() ?? {})["foreignIdentityFingerprint"]),
      };
    }
    // [§33] 대조 결과도 알려준다 — 화면이 "확인 필요"를 말할 수 있어야 한다.
    //   번호는 어떤 형태로도 나가지 않는다.
    const uSnap = await db.collection("users").doc(uid).get();
    return {
      registered: true,
      identifierType: (snap.get("identifierType") as string | null) ?? null,
      updatedAtMs:
        (snap.get("updatedAt") as admin.firestore.Timestamp | undefined)
          ?.toMillis?.() ?? null,
      collectionEnabled: enabled,
      foreignRecoveryAvailable: false,
      documentMatch: srvDocFieldOutcome(snap.get("documentMatchOutcome")),
      documentMatchCurrent:
        srvHasCurrentTaxDocumentMismatch(uSnap.data(), snap.data()) ||
        (snap.get("documentMatchIdDocumentVersion") ===
          srvDocumentVersionsOf(uSnap.data() ?? {}).id),
    };
  }
);

// ── callableGetTaxIdentityNumber ──────────────────────────────
// [§39·§48] 관리자가 신분증과 대조하려면 번호가 필요하다. 그 번호는
//   generic DTO가 아니라 **이 문 하나**로만 나간다 — 원본 이미지를 여는
//   callableGetTaxIdentityIdCardUrl과 같은 조건이다.
export const callableGetTaxIdentityNumber = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {businessId, targetUid, expectedIdDocumentVersion,
      expectedTaxIdentityFingerprint} = request.data as {
      businessId?: string; targetUid?: string;
      expectedIdDocumentVersion?: number;
      expectedTaxIdentityFingerprint?: string;
    };
    if (!businessId || !targetUid) {
      throw new HttpsError("invalid-argument", "businessId와 targetUid가 필요합니다.");
    }
    await srvAssertTaxIdentityAuthority(callerUid, businessId);
    // [DOC-S1A] 지원 이력만으로는 열리지 않는다 — 지금 세무 처리 사유가 있어야 한다.
    if (!await srvHasCurrentTaxIdentityPurpose(businessId, targetUid)) {
      throw new HttpsError("permission-denied", TAX_PURPOSE_DENY_MSG);
    }
    const [u, t] = await Promise.all([
      db.collection("users").doc(targetUid).get(),
      db.collection(TAX_ID_COL).doc(targetUid).get(),
    ]);
    if (!u.exists || !t.exists) {
      throw new HttpsError("not-found", "등록된 세무정보가 없습니다.");
    }
    // [§49] 화면이 보고 있는 그 버전일 때만 연다. 낡은 화면으로 현재
    //   번호를 여는 경로를 남기지 않는다.
    const ud = u.data()!;
    if (typeof expectedIdDocumentVersion !== "number" ||
        expectedIdDocumentVersion !== srvDocumentVersionsOf(ud).id ||
        expectedTaxIdentityFingerprint !==
          srvTaxIdentityFingerprint(ud, t.data())) {
      throw new HttpsError("aborted",
        "신분증 또는 등록 정보가 변경되었습니다. 다시 확인해주세요.");
    }
    const identifier =
      srvDecryptTaxIdentifier(t.get("encryptedIdentifier") as string);
    // 감사: 누가 누구의 번호를 열었는가. 번호 자체는 남기지 않는다.
    // [DOC-S1A] 기록이 곧 열람의 조건이다 — 실패하면 번호를 내보내지 않는다.
    //   복호화는 이미 끝났지만 서버 메모리에만 있고 client 로 가지 않는다.
    await srvLogTaxIdentityAudit({
      actorUid: callerUid, targetUid, action: "VIEW",
      identifierType: (t.get("identifierType") as string) ?? "",
      newFingerprint: (t.get("identifierFingerprint") as string) ?? null,
    }, {failClosed: true});
    return {identifier, identifierType: t.get("identifierType") ?? null};
  }
);

// ── callableGetTaxIdentityIdCardUrl ───────────────────────────
// [§22·§36] 관리자가 **명시적으로 확인을 누를 때만** 원본을 연다.
//   그리고 지금 화면이 보고 있는 그 문서일 때만 연다.
export const callableGetTaxIdentityIdCardUrl = onCall(
  {region: "asia-northeast3", enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const callerUid = requireAuth(request);
    const {businessId, targetUid, expectedIdDocumentVersion} =
      request.data as {
        businessId?: string; targetUid?: string;
        expectedIdDocumentVersion?: number;
      };
    if (!businessId || !targetUid) {
      throw new HttpsError("invalid-argument", "businessId와 targetUid가 필요합니다.");
    }
    // [DOC-S1A] 신분증 **원본**은 구조화 세무번호보다 엄격한 문이다.
    //   canManageWage 단독으로 열리지 않는다 — 지원자 서류 검토와 같은
    //   상위 권한(canManageTo ∧ canManageWage 또는 owner/admin)을 요구한다.
    //   그 근거는 srvCanReviewApplicantDocuments 주석에 이미 적혀 있다:
    //   "채용과 무관한 급여 담당자가 지원자 신분증을 보게 된다."
    await assertBizAdmin(callerUid, businessId);
    if (!await srvCanReviewApplicantDocuments(callerUid, businessId)) {
      throw new HttpsError("permission-denied", ID_DOC_DENY_MSG);
    }
    // [DOC-S1A] 그리고 고지된 접근창 안이어야 한다 — 관계가 있었다는
    //   사실만으로 무기한 열리지 않는다. correction 은 창을 연장하지 않는다.
    if (!await srvHasActiveIdentityDocumentPurpose(
      businessId, targetUid, Date.now())) {
      throw new HttpsError("permission-denied", ID_DOC_DENY_MSG);
    }
    const u = await db.collection("users").doc(targetUid).get();
    if (!u.exists) throw new HttpsError("not-found", "근로자 정보를 찾을 수 없습니다.");
    const ud = u.data()!;
    const curIdV = srvDocumentVersionsOf(ud).id;
    if (typeof expectedIdDocumentVersion === "number" &&
        expectedIdDocumentVersion !== curIdV) {
      throw new HttpsError(
        "aborted", "신분증이 변경되었습니다. 화면을 새로고침해주세요.");
    }
    const storagePath = ud["idCardImagePath"] as string | undefined;
    if (!storagePath) {
      throw new HttpsError("not-found", "신분증이 등록되지 않았습니다.");
    }
    // [DOC-LATE-DELETE.7 · C] 접두만이 아니라 신분증 모양까지.
    if (!srvIsOwnedIdCardObjectPath(targetUid, storagePath)) {
      console.error(
        `[getTaxIdentityIdCardUrl] 경로 소유자 불일치 — target=${targetUid}`);
      throw new HttpsError("failed-precondition",
        "신분증 파일 경로가 올바르지 않습니다. 근로자에게 재등록을 요청해주세요.");
    }
    const file = admin.storage().bucket().file(storagePath);
    const [exists] = await file.exists();
    if (!exists) {
      throw new HttpsError("not-found", "신분증 파일이 Storage에 존재하지 않습니다.");
    }
    const [signedUrl] = await file.getSignedUrl({
      action: "read", expires: Date.now() + 60 * 60 * 1000,
    });
    // [§37] 누가·어느 사업장에서·누구의·무슨 목적으로·어느 문서를 봤는지.
    await db.collection("id_card_copy_logs").add({
      viewerId: callerUid, targetUserId: targetUid,
      businessId, purpose: TAX_REVIEW_PURPOSE,
      idDocumentVersion: curIdV,
      action: "view_id_card_image",
      createdAt: admin.firestore.FieldValue.serverTimestamp(),
    });
    return {signedUrl, idDocumentVersion: curIdV};
  }
);

// ── callableReviewTaxIdentity ─────────────────────────────────
// [§28·§29·§34·§35] 확인 결과를 현재 값 tuple에 묶어 기록한다.
export const callableReviewTaxIdentity = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {
      businessId, targetUid, decision, note,
      expectedIdDocumentVersion, expectedTaxIdentityFingerprint,
    } = request.data as {
      businessId?: string; targetUid?: string; decision?: string;
      note?: string;
      expectedIdDocumentVersion?: number;
      expectedTaxIdentityFingerprint?: string;
    };
    if (!businessId || !targetUid) {
      throw new HttpsError("invalid-argument", "businessId와 targetUid가 필요합니다.");
    }
    if (decision !== TAX_REVIEW_OK && decision !== TAX_REVIEW_REUPLOAD) {
      throw new HttpsError("invalid-argument", "지원하지 않는 검토 결과입니다.");
    }
    if (typeof expectedIdDocumentVersion !== "number" ||
        typeof expectedTaxIdentityFingerprint !== "string") {
      throw new HttpsError("invalid-argument", "검토 대상 정보가 필요합니다.");
    }
    if (note !== undefined && (typeof note !== "string" || note.length > 500)) {
      throw new HttpsError("invalid-argument", "메모는 500자 이하여야 합니다.");
    }
    await srvAssertTaxIdentityAuthority(callerUid, businessId);
    // [DOC-S1A] 판정 기록도 세무 처리 사유가 있을 때만 남긴다.
    if (!await srvHasCurrentTaxIdentityPurpose(businessId, targetUid)) {
      throw new HttpsError("permission-denied", TAX_PURPOSE_DENY_MSG);
    }

    const reviewRef = db.collection(BIZ_DOC_REVIEW_COL)
      .doc(srvBizReviewId(businessId, targetUid));
    const workerRef = db.collection("users").doc(targetUid);
    const now = admin.firestore.Timestamp.now();

    // [§34·§35] 화면을 연 뒤 신분증이나 세무 identity가 바뀌었으면 이 확인은
    //   더 이상 현재 값에 대한 것이 아니다. 낡은 확인을 현재로 남기지 않는다.
    const taxRef = db.collection(TAX_ID_COL).doc(targetUid);
    const bound = await db.runTransaction(async (tx) => {
      // [R1.4 §50] 세무 레코드도 **트랜잭션 안에서** 읽는다. 지문의 출처가
      //   바뀌는 순간을 놓치면 낡은 제출이 현재로 남는다.
      const [fw, fr, ft] = await Promise.all([
        tx.get(workerRef), tx.get(reviewRef), tx.get(taxRef)]);
      if (!fw.exists) {
        throw new HttpsError("not-found", "근로자 정보를 찾을 수 없습니다.");
      }
      const wd = fw.data()!;
      const curIdV = srvDocumentVersionsOf(wd).id;
      const curFp = srvTaxIdentityFingerprint(wd, ft.data());
      if (curIdV !== expectedIdDocumentVersion ||
          curFp !== expectedTaxIdentityFingerprint) {
        throw new HttpsError("aborted",
          "신분증 또는 등록 정보가 변경되었습니다. 다시 확인해주세요.");
      }
      const patch: Record<string, unknown> = {
        businessId, workerUid: targetUid,
        taxIdentityDecision: decision,
        reviewedTaxIdDocumentVersion: curIdV,
        reviewedTaxIdentityFingerprint: curFp,
        taxIdentityReviewedBy: callerUid,
        taxIdentityReviewedAt: now,
        taxIdentityReviewPurpose: TAX_REVIEW_PURPOSE,
        taxIdentityReviewNote: note ?? null,
        updatedAt: now,
      };
      if (!fr.exists) {
        // 다른 축(지원자 서류 검토)은 건드리지 않는다.
        patch["idDecision"] = REVIEW_NOT_REVIEWED;
        patch["bankDecision"] = REVIEW_NOT_REVIEWED;
        patch["createdAt"] = now;
      }
      tx.set(reviewRef, patch, {merge: true});
      return {idV: curIdV, fp: curFp};
    });

    // [§30] 불일치면 근로자가 고칠 일로 넘긴다 — 지원 취소나 페널티가 아니다.
    let correctionOpened = false;
    if (decision === TAX_REVIEW_REUPLOAD) {
      const reqId = `${businessId}_${targetUid}_${DOC_TYPE_ID}` +
        `_${CORRECTION_DOMAIN_TAX}_v${bound.idV}`;
      const ref = db.collection(DOC_CORRECTION_COL).doc(reqId);
      correctionOpened = await db.runTransaction(async (tx) => {
        const fresh = await tx.get(ref);
        if (fresh.exists &&
            CORRECTION_LIVE.includes((fresh.get("status") as string) ?? "")) {
          return false;
        }
        tx.set(ref, {
          businessId, workerUid: targetUid,
          documentType: DOC_TYPE_ID,
          sourceDomain: CORRECTION_DOMAIN_TAX,
          status: CORRECTION_OPEN,
          reasonCode: "MISMATCH",
          reasonNote: note ?? "등록 정보와 신분증 정보가 일치하지 않습니다.",
          requestedBy: callerUid, requestedAt: now,
          documentVersionAtRequest: bound.idV,
          resolvedAt: null,
        });
        return true;
      });
    } else {
      // 확인 완료면 이 사업장의 열린 세무 보완 요청을 닫는다.
      try {
        const open = await db.collection(DOC_CORRECTION_COL)
          .where("businessId", "==", businessId)
          .where("workerUid", "==", targetUid)
          .where("status", "==", CORRECTION_OPEN).limit(10).get();
        const b = db.batch();
        let n = 0;
        open.docs.forEach((d) => {
          if (d.get("sourceDomain") !== CORRECTION_DOMAIN_TAX) return;
          b.update(d.ref, {status: CORRECTION_RESOLVED, resolvedAt: now});
          n++;
        });
        if (n > 0) await b.commit();
      } catch (e) {
        console.error("[reviewTaxIdentity] 보완 요청 정리 실패:", e);
      }
    }

    return {
      success: true,
      state: decision,
      idDocumentVersion: bound.idV,
      correctionOpened,
    };
  }
);
