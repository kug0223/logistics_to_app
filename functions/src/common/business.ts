// common/business.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {HttpsError} from "firebase-functions/v2/https";
import * as admin from "firebase-admin";
import {db} from "./firebase";

// ═══════════════════════════════════════════════════════════
// [ARCHIVE-SEQ-FENCE] 운영 종료 사업장 — 남은 대기·계약 대기로 새 확정을 만들지 않는다
//
//   종료 연쇄(onBusinessDeactivated)는 ACTIVE/FULL/SCHEDULED 공고만 접는다. 이미
//   마감(CLOSED/EXPIRED)된 공고의 PENDING·CONTRACT_PENDING 과 그 미서명 계약은
//   남는다. 그 뒤 순서대로 부르면 — 지원 검토 승인(PENDING→CONTRACT_PENDING),
//   사업주 서명, 근로자 서명(CONTRACT_PENDING→CONFIRMED) — 닫힌 사업장에 새 확정이
//   생겼다. 세 writer 가 사업장 상태를 읽지 않았다.
//
//   판정은 상태를 바꾸는 **트랜잭션 안에서** 사업장 문서를 읽어 한다
//   (종료 쓰기와 직렬화된다). 닫힌 사업장에서 허용되는 것은 하나뿐이다:
//     이미 시작해 보존된 CONFIRMED 근무의 계약 문서화 — 지원서 상태는 바꾸지 않는다.
//   "보존"은 예정 시작이 **확실히** 지났거나(시각을 못 읽고 그날 안이면 아님) 실근무 기록이
//   있는 것이다. 모르는 건을 "이미 일한 근무"로 보지 않는다 — 그런 건은 막고 남긴다.
//   사업장 문서가 없으면 닫힌 것으로 본다(모름 ≠ 운영 중).
// ═══════════════════════════════════════════════════════════

const ARCHIVE_FENCE_MESSAGE =
  "운영이 종료된 사업장입니다. 새 확정이나 근로계약을 진행할 수 없습니다.";

/**
 * [ARCHIVE-SEQ-FENCE] 새 약속을 받을 수 없는 사업장인가.
 *
 * @param {FirebaseFirestore.DocumentSnapshot} biz 사업장 문서
 * @return {boolean} 닫혔거나 문서가 없으면 true
 */
function srvBizClosedForNewCommitment(biz: FirebaseFirestore.DocumentSnapshot): boolean {
  return !biz.exists || biz.get("deactivatedAt") != null;
}

/**
 * [ARCHIVE-CASCADE-PAGINATION] 트랜잭션 안에서 사업장이 새 약속·모집을 받을 수 있는지 본다.
 *   운영 종료(archive) 트랜잭션과 같은 사업장 문서를 읽으므로, 둘이 겹치면 Firestore 가 한쪽을
 *   다시 실행하고 재실행에서 종료를 본다(쓰기 전에 불러야 한다). 문서가 없으면 닫힌 것으로 본다.
 *
 * @param {FirebaseFirestore.Transaction} tx 실행 중인 트랜잭션
 * @param {string} bizId 사업장
 * @param {string} message 거절 문구
 * @return {Promise<void>}
 */
async function srvAssertBizOpenInTx(
  tx: FirebaseFirestore.Transaction, bizId: string, message: string
): Promise<void> {
  const biz = bizId ? await tx.get(db.collection("businesses").doc(bizId)) : null;
  if (!biz || srvBizClosedForNewCommitment(biz)) {
    throw new HttpsError("failed-precondition", message, {code: "BUSINESS_CLOSED"});
  }
}

/** [ARCHIVE-WRITER-FENCE] 운영 종료 사업장의 새 근무일·연장 거절 문구. */
const ARCHIVE_NEW_WORK_MESSAGE =
  "운영을 종료한 사업장에서는 새 근무 약속을 만들 수 없습니다.";

// ── Business License Storage Provenance Validation ────────────────────────────
// [LICENSE-GATE] P1 BUSINESS_POSTING_ELIGIBILITY_BYPASS fix (2026-09-08)
// businessLicenseImageUrl truthy check 대신 실제 Storage object 존재를 검증.
// URL parse → businessId-scoped prefix → bucket.file.exists() 순서. fail-closed.

/**
 * Firebase Storage download URL에서 Storage 경로를 추출한다.
 * 경로가 businesses/{businessId}/license/ prefix와 일치하면 경로 반환, 아니면 null.
 */
function parseBusinessLicensePath(
  rawUrl: string | undefined,
  businessId: string,
): string | null {
  if (!rawUrl) return null;
  const match = rawUrl.match(/\/o\/([^?]+)/);
  if (!match || !match[1]) return null;
  let storagePath: string;
  try {
    storagePath = decodeURIComponent(match[1]);
  } catch {
    return null;
  }
  if (!storagePath.startsWith(`businesses/${businessId}/license/`)) return null;
  return storagePath;
}

/**
 * 사업자등록증 검증 결과.
 *
 * [APPROVAL-RECOVERY] "증빙이 없다"와 "확인하지 못했다"는 다른 사실이다.
 *   VALID        — Storage object 확인됨
 *   MISSING      — URL 없음/파싱 불가/잘못된 prefix/object 미존재 (확정)
 *   CHECK_FAILED — Storage API 오류로 판정 자체를 못 함 (일시적일 수 있음)
 *
 * 승인 판정은 VALID 일 때만 통과시키므로 fail-closed 성질은 동일하다.
 * 구분의 목적은 사용자에게 "등록증이 없다"고 잘못 단정하지 않기 위한 것이다.
 */
type BusinessLicenseCheck = "VALID" | "MISSING" | "CHECK_FAILED";

/**
 * [LICENSE-GATE] 사업자등록증이 실제 Storage object로 존재하는지 검증한다.
 *
 * 검증 순서:
 *   1. businesses/{bizId}.businessLicenseImageUrl → URL parse → prefix → exists()
 *   2. (레거시) users/{ownerId}.businessLicenseImageUrl → URL parse → exists()
 *      (레거시 경로는 businessId prefix 강제 없음; URL parse + exists() 검증)
 *
 * MISSING 조건:
 *   - null/빈 문자열/임의 문자열
 *   - Firebase Storage URL이 아닌 값 (parse 실패)
 *   - businesses/{otherId}/license/ 등 잘못된 prefix
 *   - Storage object 미존재
 * CHECK_FAILED 조건:
 *   - 후보 경로가 있었으나 Storage/Firestore API 오류로 존재 여부를 확인하지 못함
 */
async function checkBusinessLicense(
  businessId: string,
  bizData: FirebaseFirestore.DocumentData | undefined,
): Promise<BusinessLicenseCheck> {
  const bucket = admin.storage().bucket();
  // 후보 경로가 있었는데 API 오류로 판정하지 못한 적이 있는가.
  let apiFailed = false;

  // 1. canonical: businesses/{bizId}.businessLicenseImageUrl
  const canonicalUrl = bizData?.businessLicenseImageUrl as string | undefined;
  const canonicalPath = parseBusinessLicensePath(canonicalUrl, businessId);
  if (canonicalPath) {
    try {
      const [exists] = await bucket.file(canonicalPath).exists();
      if (exists) return "VALID";
    } catch {
      // Storage API 오류 → 확정 판정 불가. 레거시 경로로 계속 시도한다.
      apiFailed = true;
    }
  }

  // 2. owner 경로: users/{ownerId}
  //
  // [R8-P5.1 BLOCKER] 여기에 prefix 검증이 없었다.
  //
  //   canonical 분기(위)는 businesses/{bizId}/license/ 를 강제하는데
  //   이 분기는 URL 에서 뽑은 **아무 경로나** exists() 만 보고 VALID 를 줬다.
  //   그리고 users/{uid}.businessLicenseImageUrl 은 본인이 직접 쓸 수 있었다.
  //
  //   DEV 실측으로 확인한 우회: 자기 경로에 아무 이미지나 올리고
  //   그 download URL 을 그 필드에 써 넣으면 LICENSE_NOT_READY 가
  //   APPROVED 로 바뀌었다. 업로드 화면을 거치지도 않는다.
  //
  //   이제 두 가지를 요구한다:
  //     · 서버가 기록한 경로(businessLicenseImagePath)를 먼저 본다 —
  //       callableRegisterBusinessLicense 만 쓰는 값이다.
  //     · 레거시 URL 은 users/{ownerId}/businessLicense_ 로 시작할 때만 본다.
  //       (그 화면이 쓰던 실제 경로 규칙이다. 임의 경로는 더 이상 통과하지 않는다.)
  const ownerId = bizData?.ownerId as string | undefined;
  if (ownerId) {
    try {
      const ownerSnap = await db.collection("users").doc(ownerId).get();
      const ownerData = ownerSnap.data();
      const candidates: string[] = [];
      // 서버가 기록한 경로 — 클라이언트가 쓸 수 없는 값이다.
      const serverPath = ownerData?.businessLicenseImagePath as string | undefined;
      if (serverPath) candidates.push(serverPath);
      // 레거시 URL — 경로 규칙을 만족할 때만 후보로 올린다.
      const legacyUrl = ownerData?.businessLicenseImageUrl as string | undefined;
      if (legacyUrl) {
        const legacyMatch = legacyUrl.match(/\/o\/([^?]+)/);
        if (legacyMatch && legacyMatch[1]) {
          try {
            candidates.push(decodeURIComponent(legacyMatch[1]));
          } catch {
            // 디코딩 실패 = 후보 아님. apiFailed 가 아니다.
          }
        }
      }
      const prefix = `users/${ownerId}/businessLicense_`;
      for (const p of candidates) {
        if (p.includes("..") || !p.startsWith(prefix)) continue;
        try {
          const [exists] = await bucket.file(p).exists();
          if (exists) return "VALID";
        } catch {
          apiFailed = true;
        }
      }
    } catch {
      // owner 문서 조회 실패 — 레거시 후보 확인 불가
      apiFailed = true;
    }
  }

  return apiFailed ? "CHECK_FAILED" : "MISSING";
}

/**
 * [LICENSE-GATE] 승인 gate용 boolean 판정.
 *
 * VALID 외에는 모두 false — Storage API 오류(CHECK_FAILED)도 통과시키지 않는다.
 * 기존 호출부(onBusinessCreated / callableManageBusiness /
 * assertBusinessPostingReady)의 fail-closed 동작은 그대로다.
 */
async function hasValidBusinessLicense(
  businessId: string,
  bizData: FirebaseFirestore.DocumentData | undefined,
): Promise<boolean> {
  return (await checkBusinessLicense(businessId, bizData)) === "VALID";
}

// ── Business Posting Readiness 공통 helper ───────────────────
// CREATE / PUBLISH / REOPEN / SCHEDULED ACTIVATION 전에 공통으로 호출.
// 조건: D(isApproved) + E(license canonical/owner-legacy) + F(workTypes ≥ 1)
// SUPER_ADMIN은 호출자가 면제하므로 이 함수는 항상 전체 조건을 강제한다.
// [5D.1A]
/**
 * [P4.4C.1] Firestore 로만 판정하는 readiness 축 — **transaction 안에서도
 * 쓸 수 있다.**
 *
 * 왜 나눴나: 공고를 근로자에게 보이게 만드는 commit 과 prerequisite 상태
 * 사이에 stale window 가 있으면, readiness 를 통과한 뒤 템플릿·날인이
 * 지워져도 그대로 공개된다(TOCTOU). 그 창을 없애려면 prerequisite 문서를
 * **같은 transaction 의 read-set** 에 넣어야 한다.
 *
 * 그래서 reader 를 주입받는다 — 평소에는 `db`, scheduler transaction 에서는
 * `tx`. 같은 판정 코드를 두 벌로 복제하지 않는다(예전 scheduler 가 자기
 * 버전을 갖고 있었고, 그 버전에는 템플릿·날인이 빠져 있었다).
 *
 * 사업자등록증은 **여기 없다.** 그 판정은 Storage 객체 존재까지 보므로
 * Firestore read-set 에 넣을 수 없다 — 호출자가 transaction 밖에서 본다.
 *
 * @param {string} bizId 대상 사업장 id
 * @param {FirebaseFirestore.DocumentData | undefined} bizData 사업장 문서 데이터
 * @param {PostingReadinessReader} reader db 또는 transaction 기반 reader
 * @return {Promise<string | null>} 막힌 이유 코드, 통과면 null
 */
/**
 * [P4.4C.2A] 이 사업장이 **계약을 끝까지 만들 수 있는 상태**인가.
 *
 * 계약 writer 의 실제 의존성만 본다 — 추측으로 다섯 축을 복사하지 않았다.
 *   · 승인/비활성 — 비활성 사업장이 새 약속을 받으면 안 된다.
 *   · 계약서 템플릿 — 없으면 `ContractTemplateSelectorDialog` 후보가 0개다.
 *   · 사업주 날인  — 없으면 계약 발송 경로가 "날인 미등록" 으로 막힌다.
 *
 * **제외한 축과 이유:**
 *   · 활성 업무 — 계약 snapshot 의 `workDetail` 은 **TO 문서**에서 온다
 *     (`to.workDetails`). 사업장 workType 을 비활성해도 이미 만들어진
 *     공고의 계약은 만들 수 있다. 공고를 **새로** 내는 것과는 다른 문제다.
 *   · 사업자등록증 — 계약 생성 의존성이 아니고, Storage 객체를 지우는
 *     writer 가 제품에 없다(P4.4C.2 WRITER-03).
 *
 * reader 주입: 평소에는 `db`, 확정 transaction 에서는 `tx` — 그러면 이
 * 문서들이 read-set 에 들어가 commit 사이에 바뀌면 재시도된다.
 *
 * @param {string} bizId 대상 사업장 id
 * @param {FirebaseFirestore.DocumentData | undefined} bizData 사업장 문서 데이터
 * @param {PostingReadinessReader} reader db 또는 transaction 기반 reader
 * @return {Promise<string | null>} 막힌 이유 코드, 통과면 null
 */
async function evaluateContractCapability(
  bizId: string,
  bizData: FirebaseFirestore.DocumentData | undefined,
  reader: PostingReadinessReader,
): Promise<string | null> {
  if (!bizData?.isApproved || bizData?.deactivatedAt) {
    return "BUSINESS_NOT_APPROVED";
  }

  // 신규 계약에 쓸 수 있는 분류만 후보다 — Flutter `isSupportedForNewUse` 와
  // 같은 화이트리스트(daily/period). legacy outsource 만 가진 사업장을
  // 통과시키면 계약 단계에서 고를 것이 0개다.
  const tplSnap = await reader.getQuery(
    db.collection("businesses").doc(bizId)
      .collection("contract_templates")
      .where("templateType", "in", ["daily", "period"])
      .limit(1)
  );
  if (tplSnap.empty) return "NO_CONTRACT_TEMPLATE";

  // 고용주 날인 — caller 가 아니라 이 사업장 owner 것.
  if (!(await employerSealPresent(bizData, reader))) {
    return "NO_EMPLOYER_SEAL";
  }
  return null;
}

/**
 * [R7-P4.4E.3B] 이 사업장에 **고용주 날인**이 있는가.
 *
 *   caller 의 날인이 아니라 `business.ownerId` 의 것이다(P4.4C-SEAL-02).
 *   계약 writer 가 실제로 찍는 값과 같은 자리를 본다.
 *
 *   읽기 전용 callable 과 공고 gate 가 **같은 코드**를 쓰게 하려고 뽑았다 —
 *   `sealBase64 != null` 을 두 곳에서 손으로 쓰면 언젠가 갈라진다.
 *   동작은 바뀌지 않는다(순수 추출).
 *
 * @param {FirebaseFirestore.DocumentData | undefined} bizData 사업장 문서
 * @param {PostingReadinessReader} reader db 또는 transaction 기반 reader
 * @return {Promise<boolean>} 날인이 있으면 true
 */
async function employerSealPresent(
  bizData: FirebaseFirestore.DocumentData | undefined,
  reader: PostingReadinessReader,
): Promise<boolean> {
  // srv-common-ok: ownerId 타입 검사(인가 비교 아님 · 인감 읽을 소유자 문서 id)
  const ownerId = typeof bizData?.ownerId === "string" ? bizData.ownerId : "";
  if (!ownerId) return false;
  const ownerSnap = await reader.getDoc(db.collection("users").doc(ownerId));
  const ownerSeal = ownerSnap.data()?.sealBase64;
  return typeof ownerSeal === "string" && ownerSeal.length > 0;
}
/** [P4.4C.1] `db` 와 `transaction` 을 같은 모양으로 쓰기 위한 reader. */
interface PostingReadinessReader {
  getDoc(
    ref: FirebaseFirestore.DocumentReference
  ): Promise<FirebaseFirestore.DocumentSnapshot>;
  getQuery(
    q: FirebaseFirestore.Query
  ): Promise<FirebaseFirestore.QuerySnapshot>;
}

/** transaction 바깥에서 쓰는 reader — 평범한 조회. */
const dbReadinessReader: PostingReadinessReader = {
  getDoc: (ref) => ref.get(),
  getQuery: (q) => q.get(),
};

/**
 * [P4.4C.1] 이유 코드 → 사람이 읽을 문장. Flutter 는 코드로 분기하므로
 * 이 문장은 로그·fallback 용이다.
 * @param {string} reason 이유 코드
 * @return {string} 안내 문장
 */
function postingNotReadyMessage(reason: string): string {
  const messages: Record<string, string> = {
    BUSINESS_NOT_APPROVED: "사업장이 승인된 후 공고를 등록할 수 있습니다.",
    BUSINESS_LICENSE_NOT_READY: "사업자등록증을 먼저 등록해 주세요.",
    NO_ACTIVE_WORK_TYPE: "사업장 업무를 먼저 등록해 주세요.",
    NO_CONTRACT_TEMPLATE: "계약서 템플릿을 먼저 등록해 주세요.",
    NO_EMPLOYER_SEAL: "사업주 인감 또는 서명을 먼저 등록해 주세요.",
    // [R7-PAYROLL-POLICY.4] 기준이 없는 것과 확인되지 않은 것은 다른 상태다.
    NO_ATTENDANCE_POLICY:
      "사업장 설정에서 근태·급여 처리 기준을 먼저 저장해 주세요.",
    ATTENDANCE_POLICY_NOT_CONFIRMED:
      "사업장의 근태·급여 처리 기준 확인이 필요합니다.",
    // [R7-PAYROLL-POLICY.4A] 사업장 기준은 확인됐지만 **이 지원서의 기준**이
    //   그것과 다르다 — 변경 전 기준으로 지원한 사람이다.
    APPLICATION_POLICY_NOT_ACKNOWLEDGED:
      "이 지원자는 변경 전 근태·급여 기준으로 지원했습니다. " +
      "지원 당시 기준을 확인한 뒤 확정해 주세요.",
  };
  return messages[reason] ?? "공고 등록 조건을 확인해 주세요.";
}

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  ARCHIVE_FENCE_MESSAGE,
  srvBizClosedForNewCommitment,
  srvAssertBizOpenInTx,
  ARCHIVE_NEW_WORK_MESSAGE,
  checkBusinessLicense,
  hasValidBusinessLicense,
  evaluateContractCapability,
  employerSealPresent,
  PostingReadinessReader,
  dbReadinessReader,
  postingNotReadyMessage,
};
