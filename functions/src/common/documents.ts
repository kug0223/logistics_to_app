// common/documents.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import * as admin from "firebase-admin";
import {db} from "./firebase";

// ═══════════════════════════════════════════════════════════
// [DOCUMENT-VERIFICATION-INTEGRITY-R0] 제출 문서의 상태
//
//   `isIdVerified`는 이름이 말하는 것을 한 적이 없다. 그 값이 뜻한 것은
//   "본인 Storage 경로에 파일이 존재한다" 하나였고, 화면은 그것을
//   '✓ 등록완료'로, 서버 오류는 '신분증 인증 후 지원할 수 있습니다'로
//   말해 왔다. OCR 판정은 전부 기기 안에서 끝나고 서버로 오지 않았다 —
//   사용자가 불일치 경고에서 '그대로 등록'을 눌렀는지조차 기록이 없었다.
//
//   그래서 상태를 쪼갠다. 다만 **AUTO_VERIFIED라는 이름은 쓰지 않는다.**
//   기기 안에서 도는 OCR은 보안 통제가 될 수 없다 — 클라이언트가 무엇을
//   보내든 서버는 그것을 독립적으로 확인할 방법이 없다. 그 값에 '검증됨'
//   이라는 이름을 붙이면 지금 고치는 conflation을 이름만 바꿔 다시 만든다.
//
//   대신 **누가 말한 것인지**를 상태에 담는다:
//
//     SUBMITTED             제출됨. 판정 근거 없음(구버전 클라이언트 포함).
//     SELF_CHECK_PASSED     기기 확인이 일치했다고 **클라이언트가 주장**함.
//     SELF_CHECK_OVERRIDDEN 불일치·인식실패인데 사용자가 그대로 제출함.
//     MANUAL_REVIEW_REQUIRED 사람이 봐야 한다.
//     MANUAL_APPROVED       사람이 확인했다. 유일하게 권위 있는 통과.
//     MANUAL_REJECTED       사람이 반려했다.
//     REUPLOAD_REQUIRED     다시 올려야 한다.
//
//   클라이언트는 상태 문자열을 보내지 않는다. **증거**만 보내고 상태는
//   서버가 정한다. 그래야 새 상태가 생겨도 매핑이 한 곳에 남는다.
// ═══════════════════════════════════════════════════════════

const DOC_SUBMITTED = "SUBMITTED";
const DOC_SELF_CHECK_PASSED = "SELF_CHECK_PASSED";
const DOC_SELF_CHECK_OVERRIDDEN = "SELF_CHECK_OVERRIDDEN";
const DOC_MANUAL_REJECTED = "MANUAL_REJECTED";
const DOC_REUPLOAD_REQUIRED = "REUPLOAD_REQUIRED";

/** 클라이언트가 보내는 **증거**. 판정이 아니다. */
type SrvDocSelfCheck = {
  /** [v2] 근거 스키마 버전. 없으면 판정 근거로 쓰지 않는다. */
  selfCheckVersion?: unknown;
  /** [v2] 이름 대조 결과 — MATCHED | MISMATCH | UNREADABLE | UNASSESSED */
  name?: unknown;
  /** [v2] 식별번호 대조 결과 — 위와 같은 어휘 */
  identifier?: unknown;
  /** [v1 legacy] 기기 OCR이 이름을 찾았는가 */
  nameMatched?: unknown;
  /** [v1 legacy] 기기 OCR이 식별번호를 찾았는가 */
  identifierMatched?: unknown;
  /** OCR 자체가 실패했는가(타임아웃·예외) */
  ocrFailed?: unknown;
  /** 경고를 보고도 사용자가 그대로 제출했는가 */
  overridden?: unknown;
};

// [PII-DOC-R1.2] 항목별 대조 결과 어휘 — 클라이언트 `DocFieldOutcome`과 같다.
//
//   bool 하나로는 "비교했는데 달랐다"와 "비교 자체를 못 했다"가 구분되지 않는다.
//   그 구분이 없어서 기대값이 없을 때의 기본값 true가 "일치"로 읽혔고,
//   V3 외국인은 birthDate·gender가 없어 **항상** 그 경로였다.
const DOC_FIELD_MATCHED = "MATCHED";
const DOC_FIELD_MISMATCH = "MISMATCH";
const DOC_FIELD_UNREADABLE = "UNREADABLE";
const DOC_FIELD_UNASSESSED = "UNASSESSED";
const DOC_FIELD_OUTCOMES = [
  DOC_FIELD_MATCHED, DOC_FIELD_MISMATCH,
  DOC_FIELD_UNREADABLE, DOC_FIELD_UNASSESSED,
];

/**
 * 클라이언트가 보낸 항목 결과를 정규화한다. 모르는 값은 UNASSESSED다.
 *
 * @param {unknown} v 클라이언트 값
 * @return {string} 정규화된 결과
 */
function srvDocFieldOutcome(v: unknown): string {
  return (typeof v === "string" && DOC_FIELD_OUTCOMES.includes(v)) ?
    v : DOC_FIELD_UNASSESSED;
}

// ═══════════════════════════════════════════════════════════
// [PII-DOC-R1.4] 자동 문서 정합성 — canonical business state
//
//   세 가지 축을 **섞지 않는다**:
//
//     자동 판정   idCardMatchStatus / bankbookMatchStatus   ← 여기
//     사람 판정   businessApplicantDocumentReviews
//     보완 요청   documentCorrectionRequests
//
//   기존 `*DocumentState`에는 SELF_CHECK_*(시스템)와 MANUAL_*(사람)과
//   REUPLOAD_REQUIRED(보완)가 한 필드에 섞여 있다. 그 실수를 새 필드에
//   복제하지 않는다 — 사람이 승인했다고 자동 MATCHED가 되지 않고,
//   보완 요청이 열렸다고 자동 MISMATCH가 되지 않는다.
//
//   그리고 이 상태는 **아직 어떤 게이트도 읽지 않는다.** R1.5에서 연결한다.
// ═══════════════════════════════════════════════════════════

/** 문서 자체가 없다. */
const DOC_MATCH_MISSING = "MISSING";
/** 문서는 있으나 비교할 기준·근거가 부족해 판정하지 못했다. */
const DOC_MATCH_UNASSESSED = "UNASSESSED";
/** 필수 비교를 모두 수행했고 통과했다. */
const DOC_MATCH_MATCHED = "MATCHED";
/** 비교를 수행했고 명확히 달랐다. */
const DOC_MATCH_MISMATCH = "MISMATCH";
/** 비교 기준은 있으나 필요한 값을 읽지 못했다 — 불일치가 아니다. */
const DOC_MATCH_OCR_UNCERTAIN = "OCR_UNCERTAIN";

// 근거의 출처와 보증 수준.
//
//   서버는 이미지를 OCR하지 않는다. 그래서 지금 가능한 조합은 하나뿐이고,
//   그 사실을 상태가 스스로 말한다. `SERVER_VERIFIED`는 **쓰지 않는다** —
//   서버가 독립적으로 관측한 것이 아무것도 없기 때문이다.
//   계좌 fingerprint를 도입해 클라이언트 추출값을 서버가 대조하더라도
//   그것은 "server compared client-derived evidence"이지 서버 관측이 아니다.
const MATCH_SOURCE_CLIENT_OCR = "CLIENT_OCR";
const MATCH_ASSURANCE_CLIENT_EVIDENCE = "CLIENT_EVIDENCE";

/**
 * v2 근거에서 자동 정합성 상태를 계산한다.
 *
 * 우선순위 — 이 순서가 계약이다:
 *
 *   MISMATCH  >  OCR_UNCERTAIN  >  UNASSESSED  >  MATCHED
 *
 * 명백한 불일치가 이미 있으면 다른 필드를 못 읽었다는 이유로 그 사실을
 * 숨기지 않는다. 반대로 못 읽은 것을 불일치로 올리지도 않는다.
 *
 * `overridden`은 읽지 않는다 — 사용자가 경고를 넘겼다는 행위 기록이지
 * 문서가 일치하는지에 대한 사실이 아니다. 여섯 번째 상태로 만들지 않는다.
 *
 * @param {Record<string, unknown> | null | undefined} ev 저장된 v2 근거
 * @param {object} opts 문서 종류별 필수 조건
 * @param {boolean} opts.requireName 이름 일치가 MATCHED의 필수 조건인가.
 *   신분증은 true. 통장은 false — 예금주는 supporting evidence이고
 *   명백한 불일치일 때만 veto한다(R1.3 PD-2).
 * @return {string} canonical match status (MISSING 제외)
 */
function srvEvaluateMatchStatus(
  ev: Record<string, unknown> | null | undefined,
  opts: {requireName: boolean}
): string {
  // 근거가 없거나 구버전(v1) — 판정 근거로 쓰지 않는다.
  //   v1의 `identifierMatched: true`는 "비교해서 맞았다"일 수도
  //   "비교할 기준이 없어 기본값이 올라왔다"일 수도 있다. (R1.2)
  if (!ev || ev["selfCheckVersion"] !== 2) return DOC_MATCH_UNASSESSED;

  const name = srvDocFieldOutcome(ev["name"]);
  const identifier = srvDocFieldOutcome(ev["identifier"]);

  // 1. 명백한 불일치 — 가장 강한 사실이다.
  if (name === DOC_FIELD_MISMATCH || identifier === DOC_FIELD_MISMATCH) {
    return DOC_MATCH_MISMATCH;
  }
  // 2. 읽지 못했다 — 다르다고 말할 근거가 없다.
  if (ev["ocrFailed"] === true) return DOC_MATCH_OCR_UNCERTAIN;
  if (identifier === DOC_FIELD_UNREADABLE) return DOC_MATCH_OCR_UNCERTAIN;
  if (opts.requireName && name === DOC_FIELD_UNREADABLE) {
    return DOC_MATCH_OCR_UNCERTAIN;
  }
  // 3. 비교 기준이 없었다.
  if (identifier === DOC_FIELD_UNASSESSED) return DOC_MATCH_UNASSESSED;
  if (opts.requireName && name === DOC_FIELD_UNASSESSED) {
    return DOC_MATCH_UNASSESSED;
  }
  // 4. 필수 비교를 전부 수행했고 전부 일치했다.
  if (identifier === DOC_FIELD_MATCHED &&
      (!opts.requireName || name === DOC_FIELD_MATCHED)) {
    return DOC_MATCH_MATCHED;
  }
  return DOC_MATCH_UNASSESSED;
}

/** 읽는 쪽이 쓰는 한 벌의 판정 결과. */
type SrvDocMatchSnapshot = {
  /** 지금 유효한 상태. 낡았으면 UNASSESSED다. */
  status: string;
  /** 저장돼 있던 상태 — 진단용. 판정에 쓰지 않는다. */
  storedStatus: string | null;
  evidenceSource: string | null;
  assurance: string | null;
  /** 평가 당시 버전과 현재 버전이 다른가. */
  isStale: boolean;
};

const SRV_DOC_MATCH_MISSING: SrvDocMatchSnapshot = {
  status: DOC_MATCH_MISSING, storedStatus: null,
  evidenceSource: null, assurance: null, isStale: false,
};

/**
 * 통장사본 자동 정합성.
 *
 * 통장은 축이 **둘**이다 — 통장사본 자체와 등록 계좌. 계좌만 바뀌어도
 * 그 통장사본과의 대조는 더 이상 유효하지 않으므로 generic
 * `matchedAtVersion` 하나로는 표현할 수 없다.
 *
 * @param {FirebaseFirestore.DocumentData | undefined} u users 문서
 * @return {SrvDocMatchSnapshot} 판정 결과
 */
function srvResolveBankbookMatch(
  u: FirebaseFirestore.DocumentData | undefined
): SrvDocMatchSnapshot {
  if (!u) return SRV_DOC_MATCH_MISSING;
  const hasDoc = !!(u["bankbookImagePath"] ?? u["bankbookImageUrl"]);
  if (!hasDoc) return SRV_DOC_MATCH_MISSING;

  const stored = (u["bankbookMatchStatus"] as string | undefined) ?? null;
  if (!stored) {
    return {
      status: DOC_MATCH_UNASSESSED, storedStatus: null,
      evidenceSource: null, assurance: null, isStale: false,
    };
  }
  const evBb = (u["bankbookMatchDocumentVersion"] as number | undefined) ?? -1;
  const evAcc = (u["bankbookMatchAccountVersion"] as number | undefined) ?? -1;
  const curBb = (u["bankbookDocumentVersion"] as number | undefined) ?? 0;
  const curAcc = (u["bankAccountVersion"] as number | undefined) ?? 0;
  const isStale = evBb !== curBb || evAcc !== curAcc;
  return {
    status: isStale ? DOC_MATCH_UNASSESSED : stored,
    storedStatus: stored,
    evidenceSource:
      (u["bankbookMatchEvidenceSource"] as string | undefined) ?? null,
    assurance: (u["bankbookMatchAssurance"] as string | undefined) ?? null,
    isStale,
  };
}

/**
 * 제출 증거에서 문서 상태를 정한다 — **서버가 유일한 매핑 지점**이다.
 *
 * 값이 없으면(구버전 클라이언트) SUBMITTED다. 없는 것을 통과로 읽지 않는다.
 *
 * @param {SrvDocSelfCheck | undefined} raw 클라이언트가 보낸 증거
 * @return {object} 상태(state)와 정규화된 증거(evidence)
 */
function srvComputeDocumentState(
  raw: SrvDocSelfCheck | undefined
): {state: string; evidence: Record<string, unknown> | null} {
  if (!raw || typeof raw !== "object") {
    return {state: DOC_SUBMITTED, evidence: null};
  }
  const b = (v: unknown) => v === true;
  const ocrFailed = b(raw.ocrFailed);
  const overridden = b(raw.overridden);

  // [PII-DOC-R1.2] v2 미만 payload는 **판정 근거로 쓰지 않는다.**
  //
  //   구버전 클라이언트의 `identifierMatched: true`는 "비교해서 맞았다"일 수도
  //   "비교할 기준이 없어 기본값이 그대로 올라왔다"일 수도 있다. 서버는 둘을
  //   구분할 수 없고, 구분할 수 없는 주장을 통과로 읽으면 R1-B3가 그대로 남는다.
  //   그래서 UNASSESSED로 본다 — 통과도 불일치도 아니다.
  //
  //   게이트에는 영향이 없다: idCardDocumentState는 현재 어떤 경로도 막지 않고
  //   (지원 자격은 isIdVerified가 판단한다), 사용자가 경고를 넘긴 제출은
  //   아래 overridden 분기에서 여전히 OVERRIDDEN으로 남는다.
  const isV2 = typeof raw.selfCheckVersion === "number" &&
    raw.selfCheckVersion >= 2;

  const nameOutcome = isV2 ?
    srvDocFieldOutcome(raw.name) : DOC_FIELD_UNASSESSED;
  const identifierOutcome = isV2 ?
    srvDocFieldOutcome(raw.identifier) : DOC_FIELD_UNASSESSED;

  const evidence: Record<string, unknown> = {
    selfCheckVersion: isV2 ? 2 : 1,
    name: nameOutcome,
    identifier: identifierOutcome,
    ocrFailed,
    overridden,
    // 구버전이 보낸 주장은 **주장으로만** 보존한다 — 판정에 쓰지 않는다.
    ...(isV2 ? {} : {
      legacyNameMatched: b(raw.nameMatched),
      legacyIdentifierMatched: b(raw.identifierMatched),
    }),
  };

  // 사용자가 경고를 넘겼거나 OCR이 실패했으면, 일치 여부와 무관하게 override다.
  if (overridden || ocrFailed) {
    return {state: DOC_SELF_CHECK_OVERRIDDEN, evidence};
  }
  // 실제로 비교해서 다른 것이 하나라도 있으면 통과가 아니다.
  if (nameOutcome === DOC_FIELD_MISMATCH ||
      identifierOutcome === DOC_FIELD_MISMATCH) {
    return {state: DOC_SELF_CHECK_OVERRIDDEN, evidence};
  }
  // 필요한 항목을 **모두 비교했고 모두 일치**했을 때만 통과다.
  //   UNASSESSED·UNREADABLE은 통과가 아니다 — 확인하지 않은 것을 확인했다고
  //   말하지 않는다. (INV-1)
  if (nameOutcome === DOC_FIELD_MATCHED &&
      identifierOutcome === DOC_FIELD_MATCHED) {
    return {state: DOC_SELF_CHECK_PASSED, evidence};
  }
  // 비교하지 못한 항목이 남았다 — 불일치가 아니라 판정 불가다. (INV-2)
  return {state: DOC_SUBMITTED, evidence};
}

// ═══════════════════════════════════════════════════════════
// [DOCUMENT-VERIFICATION-INTEGRITY-R1.2] 사업장의 지원자 서류 검토
//
//   R0는 "누가 말한 상태인지"를 갈랐다. 여기서는 **누가 실제로 봤는지**를
//   담는다. 둘은 다른 개념이다:
//
//     user document state   제출물 자체에 대한 시스템 1차 점검
//     business review       이 사업장이 이 사람의 서류를 보고 내린 판단
//
//   섞으면 한 사업장의 판단이 다른 사업장으로 새고, 반대로 플랫폼이 모든
//   지원자를 사전 승인하는 구조가 된다 — 둘 다 하지 않기로 한 것이다.
//
//   검토의 scope는 지원서가 아니라 **사업장 × 근로자 × 문서 버전**이다.
//   같은 사람이 같은 사업장에 세 번 지원했다고 같은 신분증을 세 번 볼
//   이유가 없다. 대신 문서가 바뀌면 그 판단은 즉시 낡는다 — 그 판정을
//   fan-out mutation이 아니라 `reviewedVersion == currentVersion` 비교로
//   한다. 되돌아온 재계산이 사람의 최신 결정을 덮어쓰지 않는다.
// ═══════════════════════════════════════════════════════════

const BIZ_DOC_REVIEW_COL = "businessApplicantDocumentReviews";
const DOC_CORRECTION_COL = "documentCorrectionRequests";

const REVIEW_NOT_REVIEWED = "NOT_REVIEWED";
const REVIEW_OK = "REVIEWED_OK";
const REVIEW_REUPLOAD_REQUIRED = "REUPLOAD_REQUIRED";
const REVIEW_DECISIONS = [REVIEW_OK, REVIEW_REUPLOAD_REQUIRED];

const CORRECTION_OPEN = "OPEN";
const CORRECTION_RESUBMITTED = "RESUBMITTED";
const CORRECTION_RESOLVED = "RESOLVED";
// CANCELED는 이번 패치에서 도달 경로가 없어 상수를 두지 않는다.
//   관리자 요청 철회를 넣을 때 함께 추가한다 — 닿지 않는 값을 미리
//   선언해 두면 있는 기능처럼 읽힌다.
/** 아직 근로자 행동이 남아 있는 요청 — 중복 생성을 막는 기준. */
const CORRECTION_LIVE = [CORRECTION_OPEN, CORRECTION_RESUBMITTED];

const DOC_TYPE_ID = "ID";
const DOC_TYPE_BANKBOOK = "BANKBOOK";

/**
 * 문서·계좌의 현재 버전.
 *
 * 경로 문자열에 검토를 묶지 않는다. 같은 경로에 다른 바이트를 덮어쓰거나
 * 계좌 내용만 바뀌는 경우 경로는 그대로이기 때문이다. 서버 writer가
 * 올리는 정수 하나를 canonical identity로 쓴다.
 *
 * @param {FirebaseFirestore.DocumentData} u users 문서 데이터
 * @return {object} id/bankbook/account 현재 버전
 */
function srvDocumentVersionsOf(
  u: FirebaseFirestore.DocumentData
): {id: number; bankbook: number; account: number} {
  const n = (v: unknown) => (typeof v === "number" && v >= 0 ? v : 0);
  return {
    id: n(u["idDocumentVersion"]),
    bankbook: n(u["bankbookDocumentVersion"]),
    account: n(u["bankAccountVersion"]),
  };
}

/**
 * business × worker 검토 문서의 결정적 id.
 *
 * @param {string} businessId 사업장 ID
 * @param {string} workerUid 근로자 UID
 * @return {string} 문서 ID
 */
function srvBizReviewId(businessId: string, workerUid: string): string {
  return `${businessId}_${workerUid}`;
}

/**
 * [DOC-LATE-DELETE.7 · C] 이 사람의 신분증 객체 경로인가 — Storage 규칙
 * isIdCardName 과 같은 모양(대소문자 구분). `users/<uid>/` 접두만으로는 같은
 * 폴더의 통장사본·사업자등록증·하위 폴더 파일도 통과한다.
 *
 * @param {string} uid 소유자
 * @param {unknown} p 검사할 경로
 * @return {boolean} 이 사람의 신분증 객체 경로인가
 */
function srvIsOwnedIdCardObjectPath(uid: string, p: unknown): p is string {
  if (typeof uid !== "string" || uid.length === 0 ||
      typeof p !== "string" || p.length === 0 || p.length > 500) return false;
  const m = p.match(
    /^users\/([^/]+)\/idCard_\d{10,}\.(jpg|jpeg|png|webp|heic|heif)$/);
  return m !== null && m[1] === uid;
}
const CORRECTION_DOMAIN_PAYROLL = "PAYROLL";

/**
 * 재업로드가 열린 보완 요청을 RESUBMITTED로 넘긴다.
 *
 * 요청을 닫지는 않는다 — 관리자가 새 문서를 확인해야 RESOLVED다.
 * 근로자 Task에서는 내려가고, 관리자에게는 재확인 대상으로 남는다.
 *
 * @param {string} workerUid 근로자
 * @param {string} documentType ID | BANKBOOK
 * @return {Promise<void>}
 */
async function srvMarkCorrectionsResubmitted(
  workerUid: string, documentType: string
): Promise<void> {
  try {
    const open = await db.collection(DOC_CORRECTION_COL)
      .where("workerUid", "==", workerUid)
      .where("documentType", "==", documentType)
      .where("status", "==", CORRECTION_OPEN).limit(20).get();
    if (open.empty) return;
    const b = db.batch();
    for (const d of open.docs) {
      b.update(d.ref, {
        status: CORRECTION_RESUBMITTED,
        resubmittedAt: admin.firestore.FieldValue.serverTimestamp(),
      });
    }
    await b.commit();
  } catch (e) {
    console.warn("[srvMarkCorrectionsResubmitted] 실패 (제출은 완료됨):", e);
  }
}

/**
 * [R7-P4.4E.11B §7] 이 경로가 **이 사용자의 통장사본 artifact** 인가.
 *
 *   왜 필요한가: writer·reader·delete 가 모두 `srvIsOwnedStoragePath`
 *   (= `users/{uid}/` 접두만)를 썼다. 소유자만 보고 **무슨 서류인지는 보지
 *   않았다.** 그래서 자기 신분증 경로를 통장사본으로 등록할 수 있었고,
 *   그 결과
 *     · 급여 권한(`canManageWage`)만으로 신분증 Signed URL 을 받았다
 *       — 신분증은 ID-CONSENT Grant 가 필요한데 그 경계를 우회한다
 *     · 통장사본을 한 번도 내지 않고 지원 준비 상태를 만들 수 있었다
 *     · 다음 통장사본 교체 때 **신분증 object 가 삭제**됐다
 *
 *   살아 있는 형식만 허용한다 — 클라이언트 writer 는
 *   `document_management_screen.dart` 한 곳이고
 *   `users/{uid}/bankbook_{millisecondsSinceEpoch}.jpg` 를 만든다.
 *   DEV `bankbookImagePath` 7건도 전부 그 모양이다(legacy URL 0건).
 *   확장자는 `StorageService._validImageExtensions` 가 업로드 단계에서
 *   허용하는 집합으로 둔다 — 지금 .jpg 만 쓰지만 과거 업로드가 다른
 *   확장자일 수 있고, 좁히는 쪽의 비용은 "못 지우고 남는 고아"다.
 *
 *   세그먼트 하나로 제한하는 이유는 신분증 술어와 같다 — 하위 경로를
 *   허용하면 네임스페이스를 벗어나는 모양이 생긴다.
 *
 * @param {string} uid 소유자
 * @param {unknown} p 검사할 경로
 * @return {boolean} 이 사용자의 통장사본 경로인가
 */
function srvIsOwnedBankbookStoragePath(uid: string, p: unknown): boolean {
  if (typeof uid !== "string" || uid.length === 0) return false;
  if (uid.includes("/") || uid.includes("..")) return false;
  if (typeof p !== "string" || p.length === 0 || p.length > 500) return false;
  const prefix = `users/${uid}/`;
  if (!p.startsWith(prefix)) return false;
  const name = p.slice(prefix.length);
  if (name.includes("/") || name.includes("..")) return false;
  return /^bankbook_\d{10,}\.(jpg|jpeg|png|gif|webp|heic|heif)$/i.test(name);
}

/**
 * [R7-P4.4E.11B §8] download URL 또는 경로를 **이 사용자의 통장사본 경로**로
 * 환원한다. 환원과 검증을 한 경계에서 한다 — callsite 마다 `/o/` 파싱과
 * 접두 검사를 복제하면 한 곳만 빠뜨려도 구멍이 된다.
 *
 * @param {string} uid 소유자
 * @param {unknown} urlOrPath Firestore 에 적힌 값(URL 또는 경로)
 * @return {string | null} 통장사본으로 확인된 경로, 아니면 null
 */
function srvResolveOwnedBankbookStoragePath(
  uid: string, urlOrPath: unknown
): string | null {
  if (typeof urlOrPath !== "string" || urlOrPath.length === 0) return null;
  let candidate = urlOrPath;
  const m = urlOrPath.match(/\/o\/([^?#]+)/);
  if (m) {
    try {
      candidate = decodeURIComponent(m[1]);
    } catch (e) {
      return null; // 깨진 인코딩 — 무엇을 가리키는지 모른다
    }
  }
  return srvIsOwnedBankbookStoragePath(uid, candidate) ? candidate : null;
}

// ── callableMarkIdCardVerified ───────────────────────────
// [HIGH-01] isIdVerified/idCardVerifiedAt를 CF Admin SDK로만 설정 — 클라이언트 직접 쓰기 차단
// 신분증 이미지 Storage 업로드 완료 후 호출 — 본인 경로 검증 후 Firestore 업데이트
//
// [PRODUCT-POLICY] 이 함수의 역할과 isIdVerified의 의미
//   함수명 "Verified"는 "신분증 진위 확인 완료"를 뜻하지 않는다.
//   isIdVerified = "USER가 자신의 허용된 Storage 경로에 신분증 이미지를 정상 업로드했다"는 상태.
//   SUPER_ADMIN의 신분증 심사 결과가 아니다.
//
//   정상 흐름:
//     USER 신분증 업로드
//     → callableMarkIdCardVerified 호출 (본인 경로 검증)
//     → isIdVerified = true, idCardImagePath 저장
//     → 단기(슬롯) 공고 지원 가능
//     → 지원 확정 시 idCardConsentGiven
//     → Application 확정 → auto access Grant 생성
//     → 권한 있는 사업장 관리자가 callableGetIdCardSignedUrl로 Signed URL 열람
//     → 소득신고/세무업무 사용
//
//   외국인 accountStatus SUPER_ADMIN 승인(callableAdminApproveForeignWorker)은
//   신분증 Grant lifecycle과 별개의 기능이다. 혼동 금지.
//
// Input (둘 중 하나):
//   { storagePath: string } — Storage 경로 직접 전달 (신규 flow, getDownloadURL 미호출 경로)
//   { imageUrl: string }    — Storage 다운로드 URL (legacy 호환 — URL 파싱 후 경로 추출)
// Output: { success: true }
/**
 * [R7-P4.4E.10A.1 / E10-D] 신분증 제출 **시작**을 서버에 알린다.
 *
 *   왜 필요한가: `callableMarkIdCardVerified` 는 도착 순서만 알았다.
 *   A→B 순서로 올렸는데 A 의 호출이 **나중에** 완료되면 A 가 더 높은 버전을
 *   받고 A 의 경로·근거가 현재 truth 가 됐다 — 바꿔치기한 옛 문서가 최신이
 *   된다. 클라이언트 `_isLoading` 가드는 같은 화면 내 이중 시작만 막는다.
 *
 *   클라이언트 시계를 권위로 쓰지 않는다. **서버가 세는 순번**만 쓴다.
 *   A begin→1, B begin→2, B finalize(2) 수락, A finalize(1) 는 1 < 2 이므로
 *   stale no-op 이다.
 *
 *   Storage 는 이미 attempt 별 경로(`idCard_{millis}.jpg`)를 쓰므로 늦은 A 가
 *   B 의 물리 파일을 덮어쓰지 않는다. 그래서 여기서 막아야 하는 것은
 *   **Firestore 의 현재 포인터** 하나다.
 *
 * @return {Promise<{attemptSeq: number}>} 이번 제출의 순번
 */
/**
 * [R7-P4.4E.10A.4 §5] 이 경로가 **이 사용자의 신분증 artifact** 인가.
 *
 *   `users/{uid}/` 접두만 보던 술어는 너무 넓었다. 같은 네임스페이스에
 *   통장사본(`bankbook_*`)·사업자등록증(`businessLicense_*`)이 함께 산다.
 *   신분증 정리가 그것들을 지울 수 있는 상태였고, DEV 실측에서 정리 대기
 *   목록에 통장사본 경로를 넣는 것만으로 삭제 경로에 도달했다.
 *
 *   살아 있는 형식만 허용한다 — 클라이언트 writer 네 곳 전부
 *   `users/{uid}/idCard_{millisecondsSinceEpoch}.jpg` 를 만들고
 *   (document_management 1곳, foreign_register 3곳), DEV `idCardImagePath`
 *   7건도 전부 그 모양이다. `idCard/{...}` 같은 하위 경로 형식은 코드에도
 *   데이터에도 없으므로 열지 않는다.
 *
 *   세그먼트 하나로 제한하는 이유: 하위 경로를 허용하면 `idCard_x.jpg/../`
 *   같은 모양으로 네임스페이스를 벗어나는 길이 생긴다.
 *
 * @param {string} uid 소유자
 * @param {unknown} p 검사할 경로
 * @return {boolean} 이 사용자의 신분증 경로인가
 */
function srvIsOwnedIdDocumentStoragePath(uid: string, p: unknown): boolean {
  if (typeof p !== "string" || p.length === 0 || p.length > 500) return false;
  const prefix = `users/${uid}/`;
  if (!p.startsWith(prefix)) return false;
  const name = p.slice(prefix.length);
  if (name.includes("/") || name.includes("..")) return false;
  // [DOC-RACE.6 · C] Storage 규칙 isIdCardName 과 같이 대소문자를 구분한다.
  //   여기만 /i 이면 'idCard_….PNG' 가 현재 신분증이 되는데, Storage 규칙은
  //   그것을 신분증으로 보지 않아 전환 뒤 본인 삭제가 열린다.
  return /^idCard_\d{10,}\.(jpg|jpeg|png|webp|heic|heif)$/.test(name);
}

/**
 * [R7-P4.4E.10A.2 §3·§4·§5] 고아 object 하나를 치운다 — **현재 것은 빼고.**
 *
 *   `protect` 와 같은 경로는 **절대 지우지 않는다.** 현재 accepted 문서를
 *   지우면 정리가 곧 데이터 손실이 된다.
 *   이미 없는 파일을 지우는 것은 성공과 같다 — 같은 정리를 여러 번 실행해도
 *   안전하다(멱등).
 *   실패하면 `users/{uid}.idDocumentOrphanPaths` 에 기록해 다음 기회에
 *   다시 시도한다. **이 실패로 현재 truth 를 되돌리지 않는다.**
 *
 * @param {string} uid 소유자
 * @param {string | null} path 지울 경로
 * @param {string | null} protect 지키는 경로(현재 accepted)
 * @return {Promise<SrvOrphanResult>} 정리 결과
 */
async function srvDeleteOrQueueOrphan(
  uid: string,
  path: string | null,
  protect: string | null,
  anyIdCardName = false
): Promise<SrvOrphanResult> {
  if (!path) return "SKIPPED";
  if (protect !== null && path === protect) return "SKIPPED"; // §4 — 현재 것은 못 지운다
  // [R7-P4.4E.10A.4 §3·§4] 신분증 artifact 만 치운다. 남의 경로도,
  //   같은 폴더의 통장사본·사업자등록증도 건드리지 않는다.
  // [DOC-PRODUCT-DELETE.8] 가입 중단은 `users/{uid}/idCard_` 아래 전부를 치운다
  //   (예전 앱이 남긴 대문자 확장자 등 포함) — 같은 정리 대기 규약을 거친다.
  const owned = anyIdCardName ?
    path.startsWith(`users/${uid}/idCard_`) &&
      !path.slice(`users/${uid}/`.length).includes("/") && !path.includes("..") :
    srvIsOwnedIdDocumentStoragePath(uid, path);
  if (!owned) {
    console.warn(`[orphan] 신분증 경로가 아니라 건너뜀 uid=${uid} path=${path}`);
    return "SKIPPED";
  }
  // [DOC-LATE-DELETE.7] 지우기 **전에** 같은 users 문서 거래에서 지금 현재가
  //   아님을 확인하고 정리 대기(idDocumentOrphanPaths)에 올린다. 업로드 판정은
  //   정리 대기 경로를 현재로 받지 않으므로, 이 뒤에 늦게 끝나는 삭제(응답 지연·
  //   재시도 포함)가 현재 사진을 지울 수 없다. 기록하지 못하면 지우지 않는다.
  //   목록에서 빼는 것은 삭제가 끝났다고 확인한 뒤다.
  const ref = db.collection("users").doc(uid);
  const file = admin.storage().bucket().file(path);
  // [DOC-PRODUCT-DELETE.8] 지울 generation 을 정리 대기 거래 **전에** 읽는다.
  //   정리 대기 중인 이름은 Storage 규칙이 다시 만들지 못하게 하므로, 거래 뒤의
  //   삭제는 여기서 본 generation 만 지운다 — 늦은 재시도·중복 정리가 그 뒤 새로
  //   만들어져 현재가 된 같은 이름의 객체를 지우지 않는다. 읽지 못하면 지우지 않는다.
  let gen: string | number | null = null;
  try {
    const [md] = await file.getMetadata();
    gen = md.generation ?? null;
  } catch (e) {
    if ((e as {code?: number})?.code !== 404) {
      console.warn(`[orphan] 메타데이터 읽기 실패 — 지우지 않는다 uid=${uid}: ${e}`);
      return "SKIPPED";
    }
  }
  let mark: "NO_DOC" | "CURRENT" | "RETIRED" | "ABSENT";
  try {
    mark = await db.runTransaction(async (tx) => {
      const s = await tx.get(ref);
      if (!s.exists) return "NO_DOC" as const;
      const cur = s.data() ?? {};
      const list = cur["idDocumentOrphanPaths"];
      const listed = Array.isArray(list) && list.includes(path);
      if (cur["idCardImagePath"] === path) {
        if (listed) {
          tx.update(ref, {
            idDocumentOrphanPaths: admin.firestore.FieldValue.arrayRemove(path),
          });
        }
        return "CURRENT" as const;
      }
      if (gen === null) {
        // 객체가 이미 없다 — 지울 것이 없으니 목록에서도 뺀다(§5).
        if (listed) {
          tx.update(ref, {
            idDocumentOrphanPaths: admin.firestore.FieldValue.arrayRemove(path),
          });
        }
        return "ABSENT" as const;
      }
      if (!listed) {
        tx.update(ref, {
          idDocumentOrphanPaths: admin.firestore.FieldValue.arrayUnion(path),
        });
      }
      return "RETIRED" as const;
    });
  } catch (e) {
    console.warn(`[orphan] 정리 대기 기록 실패 — 지우지 않는다 uid=${uid}: ${e}`);
    return "SKIPPED";
  }
  if (mark === "CURRENT") return "CURRENT";
  if (mark === "ABSENT" || gen === null) return "DELETED"; // 이미 없음 = 성공(§5)
  let other = false;
  try {
    await file.delete({ifGenerationMatch: gen});
  } catch (e) {
    const code = (e as {code?: number})?.code;
    if (code === 412) {
      // 본 generation 은 이미 없고 다른 generation 이 있다 — 그것은 지우지 않는다.
      other = true;
    } else if (code !== 404) {
      console.warn(`[orphan] delete 실패 uid=${uid} — 정리 대기 유지: ${e}`);
      return "QUEUED";
    }
  }
  if (mark === "RETIRED") {
    try {
      await ref.update({
        idDocumentOrphanPaths: admin.firestore.FieldValue.arrayRemove(path),
      });
    } catch (e2) {
      // 목록에 남아도 안전하다 — 그 경로는 현재가 되지 못하고, 다음 정리가
      //   다시 지운다(없는 객체 삭제 = 성공).
      console.warn(`[orphan] 목록 제거 실패 uid=${uid}: ${e2}`);
    }
  }
  return other ? "OTHER_GENERATION" : "DELETED";
}

/**
 * 정리 결과 — 지웠다 / 지금 현재라 안 지웠다 / 실패해 정리 대기로 남겼다 / 대상 아님 /
 * 지우려던 generation 은 이미 없고 같은 이름의 다른 객체가 있어 그대로 뒀다.
 */
type SrvOrphanResult =
  "DELETED" | "CURRENT" | "QUEUED" | "SKIPPED" | "OTHER_GENERATION";

// [DOC-RACE.6] 사진 객체 확인 — 404(없음)와 관측 불가(권한·타임아웃·네트워크)를 구분한다.
//   관측 불가는 MISSING 으로 저장하지 않는다(PENDING 유지 → 준비 아님, 다음 제출이 복구).
type SrvIdObjectProbe = "PRESENT" | "MISSING" | "UNKNOWN";
/**
 * @param {{exists: Function}} file Storage 파일
 * @return {Promise<SrvIdObjectProbe>} 확인 결과(3회 시도)
 */
async function srvProbeIdObject(
  file: {exists: () => Promise<[boolean]>},
): Promise<SrvIdObjectProbe> {
  for (let i = 0; i < 3; i++) {
    try {
      const [ex] = await file.exists();
      return ex ? "PRESENT" : "MISSING";
    } catch (e) {
      if (i === 2) return "UNKNOWN";
      await new Promise((r) => setTimeout(r, 200 * (i + 1)));
    }
  }
  return "UNKNOWN";
}

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  DOC_SELF_CHECK_OVERRIDDEN,
  DOC_MANUAL_REJECTED,
  DOC_REUPLOAD_REQUIRED,
  SrvDocSelfCheck,
  DOC_FIELD_MATCHED,
  DOC_FIELD_MISMATCH,
  DOC_FIELD_UNREADABLE,
  DOC_FIELD_UNASSESSED,
  srvDocFieldOutcome,
  DOC_MATCH_MISSING,
  DOC_MATCH_UNASSESSED,
  DOC_MATCH_MATCHED,
  DOC_MATCH_MISMATCH,
  DOC_MATCH_OCR_UNCERTAIN,
  MATCH_SOURCE_CLIENT_OCR,
  MATCH_ASSURANCE_CLIENT_EVIDENCE,
  srvEvaluateMatchStatus,
  SrvDocMatchSnapshot,
  SRV_DOC_MATCH_MISSING,
  srvResolveBankbookMatch,
  srvComputeDocumentState,
  BIZ_DOC_REVIEW_COL,
  DOC_CORRECTION_COL,
  REVIEW_NOT_REVIEWED,
  REVIEW_OK,
  REVIEW_REUPLOAD_REQUIRED,
  REVIEW_DECISIONS,
  CORRECTION_OPEN,
  CORRECTION_RESOLVED,
  CORRECTION_LIVE,
  DOC_TYPE_ID,
  DOC_TYPE_BANKBOOK,
  srvDocumentVersionsOf,
  srvBizReviewId,
  srvIsOwnedIdCardObjectPath,
  CORRECTION_DOMAIN_PAYROLL,
  srvMarkCorrectionsResubmitted,
  srvIsOwnedBankbookStoragePath,
  srvResolveOwnedBankbookStoragePath,
  srvIsOwnedIdDocumentStoragePath,
  srvDeleteOrQueueOrphan,
  SrvIdObjectProbe,
  srvProbeIdObject,
};
