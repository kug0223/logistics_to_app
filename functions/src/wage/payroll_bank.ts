// wage/payroll_bank.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-04 S2-분할 · wage/payroll.ts 에서 나눔).
import {HttpsError} from "firebase-functions/v2/https";
import * as admin from "firebase-admin";
import {
  cr4BankWindow,
  cr4BankbookUrlExpiryMs,
  cr4ClosedKind,
  cr4DocVersionsOf,
  cr4NeedsCurrentWorkEvidence,
  cr4SignableExpiryMs,
  CR4_ATTENDANCE_QUERY_LIMIT,
  CR4_BANK_WINDOW_POLICY_DRAFT,
  CR4_CONTRACT_QUERY_LIMIT,
  CR4_CORRECTION_QUERY_LIMIT,
} from "../consent_r4";
import {requireAuth, requireSuperAdmin, isSuperAdmin as srvIsSuperAdmin, authorizeBusiness} from "../common/guard";
import {onCall} from "../common/callable";
import {SUPPORTED_DOCUMENT_ACCESS_CONSENT_VERSIONS} from "../common/consent";
import {
  BIZ_DOC_REVIEW_COL,
  CORRECTION_LIVE,
  DOC_CORRECTION_COL,
  srvBizReviewId,
  srvDocumentVersionsOf,
  srvResolveOwnedBankbookStoragePath,
} from "../common/documents";
import {db} from "../common/firebase";
import {srvResolvePayrollReadiness} from "../common/payroll";
import {srvIsForeignIdentity} from "../common/tax_identity";
import {
  srvPayrollActorFor,
  srvResetBankStateWithCleanupOwner,
  srvDrainBankbookCleanup,
  srvHandleGetPayrollMonthLedgerCounts,
  srvAssertPayrollDocumentAccess,
  srvAssertCurrentPayrollPurpose,
} from "./payroll";

// ── callableUpdateBankAccount ────────────────────────────────
// [BATCH-1B Policy 5] 계좌 정보 변경 CF — 계좌 변경 시 bankVerificationStatus 자동 초기화
// Trust Boundary Charter: 계좌 변경 → 기존 verified 상태 초기화, 통장사본 재제출 필요
//
// [PRODUCT-POLICY] authoritative write path
//   USER가 자기 급여계좌를 등록/변경하기 위한 유일한 서버 경로.
//   bankName/accountNumber/accountHolder은 클라이언트 Firestore direct write 금지.
//   (firestore.rules의 isOwner update 블록리스트로 강제)
//
// [V3 FOREIGN HOLDER 2026-08-26] accountHolder 결정 방식:
//   내국인: 서버가 users/{uid}.name에서 읽어 저장 (클라이언트 전달 불가)
//           → 클라이언트가 accountHolder를 위조해 타인 명의로 등록하는 것을 방지.
//   외국인: 클라이언트가 accountHolder 직접 전달 (은행 통장에 표시된 예금주명)
//           → legalName과 다를 수 있음 (실제 통장 예금주명 기준)
//           → EMPTY 전달 시 서버에서 invalid-argument throw
//           → NAME MISMATCH(legalName ≠ accountHolder)는 차단하지 않음 (금융기관 실명조회 아님)
//
// [PRODUCT-POLICY 2026-08-21] 이 CF는 급여 수령 목적의 계좌 등록이다.
//   금융기관 실명조회(실명인증)가 아님. 계좌 등록 완료 ≠ 지원 준비 완료.
//   지원 준비는 bankName + accountNumber + accountHolder + bankbookImageUrl 존재.
//
//   계좌 변경 시 다음 verification metadata를 초기화(삭제)한다:
//     bankVerificationStatus, bankbookImageUrl, bankVerifiedAt, bankVerifiedBy,
//     bankReviewedAt, bankReviewedBy, bankbookUploadedAt, isBankbookVerified, bankbookVerifiedAt
//   → 변경된 계좌는 통장사본 재제출 후 review_required 상태에서 지원 가능.
//     verified가 될 때까지 기다릴 필요 없음.
//
//   기존 Attendance의 wageAccount snapshot은 절대 수정하지 않는다.
//   (급여 확정 당시 계좌 snapshot은 불변 원칙)
//
// Input:  내국인: { bankName: string, accountNumber: string }
//         외국인: { bankName: string, accountNumber: string, accountHolder: string }
//   accountNumber: 클라이언트 EncryptionHelper.encrypt() 적용 후 전달 (AES-CBC 암호문)
// Output: { success: true }
export const callableUpdateBankAccount = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);

    const {bankName, accountNumber, accountHolder: clientAccountHolder} = request.data as {
      bankName?: string;
      accountNumber?: string;
      accountHolder?: string;
    };
    if (!bankName || typeof bankName !== "string" || bankName.trim().length === 0) {
      throw new HttpsError("invalid-argument", "은행명이 필요합니다.");
    }
    if (!accountNumber || typeof accountNumber !== "string" || accountNumber.trim().length === 0) {
      throw new HttpsError("invalid-argument", "계좌번호가 필요합니다.");
    }

    // 사용자 확인
    const userSnap = await db.collection("users").doc(callerUid).get();
    if (!userSnap.exists) throw new HttpsError("not-found", "사용자를 찾을 수 없습니다.");
    const userData = userSnap.data()!;
    const userRole = userData.role as string | undefined;

    // USER(지원자) 역할만 개인 계좌 등록 허용
    if (userRole !== "USER") { // srv-common-ok: 자기 계정 종류 확인(근로자만 급여 계좌 등록) — 사업장 인가 아님
      throw new HttpsError("permission-denied", "지원자 계정만 급여 계좌를 등록할 수 있습니다.");
    }

    // [ALFIT-AUTH-KAKAO-ONBOARDING.1 · 판정278 §3] 서류 분류 전(unknown)에는 내국 예금주
    //   (users.name)를 기본값으로 택하지 않는다 — 신분증/외국인등록증 등록이 먼저다.
    if (userData["nationalityStatus"] === "unknown") {
      throw new HttpsError("failed-precondition",
        "NATIONALITY_UNCONFIRMED 신분증 또는 외국인등록증을 먼저 등록해 주세요.",
        {reason: "NATIONALITY_UNCONFIRMED"});
    }
    // [V3 FOREIGN HOLDER] isForeign 분기 — accountHolder 결정
    const isForeign = srvIsForeignIdentity(userData);
    let accountHolder: string;
    if (isForeign) {
      // 외국인: 클라이언트 전달값 사용 (통장에 표시된 예금주명)
      const trimmedHolder = clientAccountHolder?.trim() ?? "";
      if (trimmedHolder.length === 0) {
        throw new HttpsError("invalid-argument", "외국인 근로자는 예금주명을 입력해야 합니다.");
      }
      accountHolder = trimmedHolder;
    } else {
      // 내국인: 서버에서 users.name 읽어 저장 (클라이언트 전달 불가)
      accountHolder = userData.name as string;
      if (!accountHolder) {
        throw new HttpsError("failed-precondition", "사용자 이름이 등록되지 않았습니다.");
      }
    }

    // [R7-P4.4E.11B.1 §0·§3·§4·§10] 계좌가 바뀌면 기존 통장사본은 새 계좌의
    //   증빙이 아니다. 그래서 아래 update 가 포인터와 평가 상태를 전부
    //   지운다 — 그게 이미 현재 정책이다. 그런데 **bytes 는 지우지 않았다.**
    //   주석이 "Storage 실제 파일은 별도 cleanup 정책에서 처리"라고 미뤘고,
    //   그 결과 포인터·소유자·재시도 경로가 동시에 사라져 민감 서류가
    //   추적 불가 상태로 남았다(= B2 와 같은 class). 새 정책을 만드는 것이
    //   아니라, Firestore 에서 무효화하는 것을 Storage 에서도 같은 mutation
    //   안에서 끝낸다.
    //
    //   [§4] 입력·권한·예금주 검증이 **모두 끝난 뒤**에 시작한다 — 기존
    //     통장사본을 지우고 나서 새 계좌가 invalid 로 드러나면 안 된다.
    //   [§9] 통장사본이 아닌 포인터는 건너뛸 뿐 계좌 변경을 막지 않는다.
    //     INVALID_POINTER ≠ STORAGE_FAILURE.
    //   [§11·§15] 실제 Storage 오류는 throw 다 — 아래 update 에 도달하지
    //     않으므로 계좌·bankAccountVersion·포인터·평가 상태가 모두 그대로
    //     남고, 재호출이 곧 retry 다.
    // 계좌 정보 업데이트 + 인증 상태 초기화
    // [Policy 5] 계좌 변경 시 기존 bankVerificationStatus/bankVerifiedAt 리셋
    //   새 계좌는 통장사본 재제출 → callableMarkBankbookVerified → SUPER_ADMIN 검토 순서 필요
    //   기존 Attendance wageAccount* snapshot은 변경 금지 — 확정 당시 계좌 기록 보존
    // [BUG-FIX] bankbookImageUrl + bankVerifiedBy 초기화 추가 (DATA-ISSUE-BANK-01)
    //   AES-CBC random IV 구조상 동일 계좌 재저장 판별 불가 → 호출 자체를 계좌 변경 신호로 간주
    //
    // [R7-P4.4E.11B.1A §10] 그리고 같은 atomic 경계에서 **cleanup owner**를
    //   등록한다. 예전 주석은 "Storage 실제 파일은 별도 cleanup 정책에서
    //   처리"라고 미뤘고, 그게 추적 불가 고아의 원인이었다. 이제
    //   "더 이상 current 가 아니다"와 "이 bytes 에게 주인이 있다"가 한
    //   mutation 에서 함께 성립한다.
    const bankUpdSkipped = await srvResetBankStateWithCleanupOwner(
        callerUid, "callableUpdateBankAccount", {
        bankName: bankName.trim(),
        accountNumber: accountNumber.trim(), // 클라이언트에서 AES 암호화 적용 후 전달
        accountHolder,
        // 인증 상태 전면 초기화 (CF Admin SDK 전용 필드들)
        bankVerificationStatus: admin.firestore.FieldValue.delete(),
        bankbookUploadedAt: admin.firestore.FieldValue.delete(),
        bankVerifiedAt: admin.firestore.FieldValue.delete(),
        bankVerifiedBy: admin.firestore.FieldValue.delete(),   // 감사 trail 초기화
        bankbookImageUrl: admin.firestore.FieldValue.delete(), // 구 통장사본 연결 차단
        bankbookImagePath: admin.firestore.FieldValue.delete(), // [V3] 구 통장사본 경로 초기화
        bankReviewedAt: admin.firestore.FieldValue.delete(),   // [TD-03] 이전 계좌 검토 기록 stale 제거
        bankReviewedBy: admin.firestore.FieldValue.delete(),   // [TD-03]
        // [R1.2] 계좌 버전 — 통장사본 경로가 함께 비워지므로 사업장의 계좌 검토는
        //   이 값 하나로 낡는다. 지급 직전 guard가 같은 값을 본다.
        bankAccountVersion: admin.firestore.FieldValue.increment(1),
        bankbookDocumentVersion: admin.firestore.FieldValue.increment(1),
        bankbookDocumentState: admin.firestore.FieldValue.delete(),
        bankbookSelfCheck: admin.firestore.FieldValue.delete(),
        // [PII-DOC-R1.4] 계좌가 바뀌면 그 통장사본과의 대조는 더 이상 유효하지
        //   않다. source of truth는 버전 비교지만, 남겨 둘 이유도 없다.
        bankbookMatchStatus: admin.firestore.FieldValue.delete(),
        bankbookMatchEvidenceSource: admin.firestore.FieldValue.delete(),
        bankbookMatchAssurance: admin.firestore.FieldValue.delete(),
        bankbookMatchDocumentVersion: admin.firestore.FieldValue.delete(),
        bankbookMatchAccountVersion: admin.firestore.FieldValue.delete(),
        bankbookMatchEvaluatedAt: admin.firestore.FieldValue.delete(),
        updatedAt: admin.firestore.FieldValue.serverTimestamp(),
      });

    // [§13·§17] Phase 2 — 추적된 bytes 를 비운다.
    //
    //   [§17·§18] 여기서는 drain 실패를 throw 하지 않는다. 사용자 의도는
    //   "계좌를 바꾼다"이고 그건 이미 이뤄졌다. canonical truth 는 새
    //   계좌이고 readiness 에서 옛 통장사본은 제거됐으며 bytes 에는 주인이
    //   있다. 여기서 던지면 사용자가 같은 계좌 변경을 반복하게 되고, 이
    //   함수는 호출 1회당 version 을 올리므로 **version 이 중복 전진**한다.
    //   그건 고치려는 문제보다 나쁘다.
    const bankUpdDrain =
      await srvDrainBankbookCleanup(callerUid, "callableUpdateBankAccount");
    console.info(
      `[updateBankAccount] uid=${callerUid} ` +
      `skippedInvalidPointer=${bankUpdSkipped} ` +
      `pending=${bankUpdDrain.pendingBefore}→${bankUpdDrain.pendingAfter} ` +
      `deleted=${bankUpdDrain.deleted} failed=${bankUpdDrain.failed} ` +
      `skippedCurrent=${bankUpdDrain.skippedCurrent} ` +
      `skippedInvalidQueue=${bankUpdDrain.skippedInvalid}`);

    // [§17] 구버전 클라이언트가 무시해도 되는 추가 메타데이터다.
    //   사용자 action 이 필요한 Task 가 아니다 — 내부 정리 상태다.
    return {success: true, cleanupPending: bankUpdDrain.pendingAfter > 0};
  }
);

export const callableGetPayrollMonthLedgerCounts = onCall(
  {region: "asia-northeast3", enforceAppCheck: true, maxInstances: 20, minInstances: 0, cpu: 1,
    memory: "256MiB", timeoutSeconds: 60, concurrency: 80},
  srvHandleGetPayrollMonthLedgerCounts
);

// ── callableGetBankbookSignedUrl ─────────────────────────
// [V3 BANKBOOK-SECURE-ACCESS] 통장사본 1시간 Signed URL 발급.
// Grant 시스템 없음 — 매 요청마다 서버에서 직접 권한 검증.
//
// 검증 조건 (모두 충족 필요):
//   1. authenticated
//   2. BUSINESS_ADMIN 또는 SubAdmin (canManageWage)
//   3. Application 존재 (applications/{applicationId})
//   4. application.businessId == caller's businessId (사업장 관계)
//   5. application.status == "CONFIRMED" (확정된 지원)
//   6. application.documentAccessConsentGiven == true (서류 통합 동의)
//   7. caller가 해당 사업장 현재 소속 (퇴직 관리자 stale access 방어)
//   8. canManageWage 권한
//   9. 대상 근무자의 bankbookImagePath 존재
//
// 통장사본 Permanent URL 직접 제공 금지 — 항상 1시간 만료 Signed URL 사용.
// Input:  { applicationId: string }
// Output: { signedUrl: string } (1시간 만료)
export const callableGetBankbookSignedUrl = onCall(
  {region: "asia-northeast3", enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const callerUid = requireAuth(request);
    // [CROSS-DOMAIN-R5.2A] 대상 사업장을 호출자가 명시한다.
    //
    //   예전에는 caller의 사업장을 `users/{uid}.businessId` 하나로 해석했다.
    //   소유자는 그 필드가 비어 있고 `managedBusinessIds`/`businesses.ownerId`로
    //   관리하는 경우가 있어, 자기 사업장 지원서인데도 403이 났다(실측).
    //   `users.businessId`는 legacy hint일 뿐 authorization truth가 아니다.
    //
    //   그리고 인가를 **지원서를 읽기 전에** 끝낸다. 문서를 먼저 읽고 소속을
    //   보면 없는 id와 있는 id의 응답이 갈려 존재 확인 수단이 된다.
    const {applicationId, businessId: claimedBizId} =
      request.data as {applicationId?: string; businessId?: string};

    if (!applicationId || typeof applicationId !== "string") {
      throw new HttpsError("invalid-argument", "applicationId가 필요합니다.");
    }
    if (!claimedBizId || typeof claimedBizId !== "string") {
      throw new HttpsError("invalid-argument", "businessId가 필요합니다.");
    }

    // 1. caller 정보 조회
    const callerDoc = await db.collection("users").doc(callerUid).get();
    const callerData = callerDoc.data();
    if (!callerData) throw new HttpsError("not-found", "호출자 정보를 찾을 수 없습니다.");

    // [CLAUDE.md 정책4 · J05 보류분] 통장사본은 SUPER_ADMIN 권한이 **아니다** — 범용 인가의 슈퍼관리자 통과를 쓰지 않는다.
    //   (SUPER 확대안은 대표 결정 필요로 보류 — 현행 거절 유지.)
    if (srvIsSuperAdmin(callerData)) {
      throw new HttpsError("permission-denied", "사업장 관리자만 통장사본에 접근 가능합니다.");
    }

    // 2–5. [CROSS-DOMAIN-R5.2A · J05] 대상 사업장 인가 — 지원서를 읽기 **전에**.
    //   소유자·adminIds(businesses 문서) 또는 하위 관리자(두 배정 필드 + 현재 멤버 행) + canManageWage · 계정 상태.
    //   역할 이름으로 경로를 가르지 않는다(다른 사업장 소유자도 이 사업장 하위 관리자면 플래그를 본다).
    //   users.businessId · managedBusinessIds 는 클라이언트·legacy 값이라 인가 근거가 아니다.
    const callerBizId = claimedBizId;
    const {bizData: bizDoc} = await authorizeBusiness(callerUid, callerBizId, {perm: "canManageWage"});
    // 슈퍼관리자는 위에서 거절했으므로 여기 오면 사업장 문서는 있다(없으면 not-found).
    const bizData = bizDoc ?? null;

    // 5.5. [CROSS-DOMAIN-R5.2A] 인가가 끝난 **뒤에** 지원서를 읽는다.
    //   권한 없는 호출자는 어떤 applicationId에 대해서도 같은 답을 받는다.
    //   주장한 사업장과 실제 소속이 다르면 없는 것과 같이 답한다 —
    //   남의 사업장 지원서를 자기 사업장 이름으로 물어볼 수 없다.
    const appDoc = await db.collection("applications").doc(applicationId).get();
    if (!appDoc.exists) {
      throw new HttpsError("not-found", "지원서를 찾을 수 없습니다.");
    }
    const appData = appDoc.data()!;
    const appBusinessId = appData.businessId as string | undefined;
    const appUid = appData.uid as string | undefined;
    const appStatus = appData.status as string | undefined;
    const docConsentGiven = appData.documentAccessConsentGiven === true;
    if (!appUid || !appBusinessId) {
      throw new HttpsError("internal", "지원서 데이터가 유효하지 않습니다.");
    }
    if (appBusinessId !== callerBizId) {
      throw new HttpsError("not-found", "지원서를 찾을 수 없습니다.");
    }

    // 6. Application 상태 및 동의 검증
    if (appStatus !== "CONFIRMED") {
      throw new HttpsError("permission-denied", "확정된 지원서의 통장사본만 열람 가능합니다.");
    }
    if (!docConsentGiven) {
      throw new HttpsError("permission-denied", "근로자가 서류 접근에 동의하지 않았습니다.");
    }
    // [CONSENT-R4] 6.1 판본 — 저장 이력 읽기 집합(v4 · invite-v2)만 근거다.
    //   은퇴 판본(v1·v2·v3·invite-v1)으로는 열지 않는다. given 만 보던 예전 판정의 빈틈이다.
    {
      const bbVersion = appData.documentAccessConsentVersion;
      if (typeof bbVersion !== "string" ||
          !SUPPORTED_DOCUMENT_ACCESS_CONSENT_VERSIONS.includes(bbVersion)) {
        throw new HttpsError("permission-denied",
          "근로자의 서류 열람 동의(최신 버전)가 필요합니다.",
          {code: "CONSENT_VERSION_NOT_READABLE"});
      }
    }
    // [CONSENT-R4b] 6.2 열람 기간 — 위 gate(권한·소속·확정·동의·판본)와 AND.
    //   질문1 확정(two_answers 판정 §2): 종료·지급 없음 / 미결+지급 기록 불명·불명만 / 지급 뒤
    //   계좌서류 보완만 = 마지막 근무 기준 30일(L30 · 줄 급여가 있어도). 그 밖 = 마지막 급여 지급 후
    //   30일(T30 · 일반 미결 중에는 아직 기산하지 않음). 종료일 결손 장기는 같은 관계의 현재 근무
    //   근거(서명 완료 계약 기간)를 따로 읽는다(A1 결손 예외). L30 = KST(L) 0시 + 30×24h 배타
    //   (PP-DELEGATION-20261118 채택).
    //   이 판정은 **새** URL 발급만 막는다 — 이미 발급한 URL·받은 사본을 회수하지 않는다.
    const bbNeedsContracts = cr4NeedsCurrentWorkEvidence(appData);
    const bbContractCol = db.collection("employment_contracts");
    // [r4c · F-R4B-2] 통장사본 경로(아래 7)와 보완 판본 결속이 **같은 사용자 snapshot** 을 쓴다 — 한 번만 읽는다.
    const [bbAttSnap, bbCorrSnap, bbConById, bbConByIds, workerDoc] = await Promise.all([
      db.collection("attendance")
        .where("applicationId", "==", applicationId)
        .limit(CR4_ATTENDANCE_QUERY_LIMIT).get(),
      db.collection(DOC_CORRECTION_COL)
        .where("businessId", "==", appBusinessId)
        .where("workerUid", "==", appUid)
        .where("status", "in", CORRECTION_LIVE)
        .limit(CR4_CORRECTION_QUERY_LIMIT).get(),
      // 계약 연결은 출근 gate(srvContractConsentState)와 같은 두 갈래 — 사업장·근로자는 코드에서 대조한다
      //   (조회 조건에 넣으면 다른 관계 행이 섞인 무결성 결손을 볼 수 없다).
      bbNeedsContracts ?
        bbContractCol.where("applicationId", "==", applicationId)
          .limit(CR4_CONTRACT_QUERY_LIMIT).get() :
        Promise.resolve(null),
      bbNeedsContracts ?
        bbContractCol.where("applicationIds", "array-contains", applicationId)
          .limit(CR4_CONTRACT_QUERY_LIMIT).get() :
        Promise.resolve(null),
      db.collection("users").doc(appUid).get(),
    ]);
    // 7. 근로자 통장사본 경로 조회(기존 7 — 같은 snapshot)
    if (!workerDoc.exists) throw new HttpsError("not-found", "근로자 정보를 찾을 수 없습니다.");
    const workerData = workerDoc.data()!;
    // [C-R4-3] 각 조회가 상한에 닿으면 '잘림'을 판정 입력으로 넘긴다
    //   (조회된 것만으로 '없음'을 만들지 않는다).
    // [r4d · F-R4C-2 대칭] 조회 await 뒤 시각으로 첫 판정(서명 직전 재판정은 H10 그대로).
    const bbNowMs = Date.now();
    const bbInput = {
      app: appData,
      applicationId,
      attendances: bbAttSnap.docs.map((d) => ({...d.data(), id: d.id})),
      attendanceSetComplete: bbAttSnap.size < CR4_ATTENDANCE_QUERY_LIMIT,
      corrections: bbCorrSnap.docs.map((d) => d.data()),
      correctionSetComplete: bbCorrSnap.size < CR4_CORRECTION_QUERY_LIMIT,
      docVersions: cr4DocVersionsOf(workerData),
      contracts: bbConById && bbConByIds ?
        [...bbConById.docs, ...bbConByIds.docs].map((d) => ({...d.data(), id: d.id})) :
        null,
      contractSetComplete: !!bbConById && !!bbConByIds &&
        bbConById.size < CR4_CONTRACT_QUERY_LIMIT && bbConByIds.size < CR4_CONTRACT_QUERY_LIMIT,
      business: bizData,
      nowMs: bbNowMs,
      policy: CR4_BANK_WINDOW_POLICY_DRAFT,
    };
    const bbWindow = cr4BankWindow(bbInput);
    const bbExpiresMs = cr4BankbookUrlExpiryMs(bbWindow, bbNowMs);
    if (bbExpiresMs === null) {
      throw new HttpsError("permission-denied",
        "열람 기간이 지나 통장사본을 볼 수 없습니다.",
        {code: "BANK_WINDOW_CLOSED", state: bbWindow.state, rule: bbWindow.rule,
          closedKind: cr4ClosedKind(bbWindow)});
    }

    // bankbookImagePath 우선; 없으면 bankbookImageUrl (legacy 호환)
    const bbPointer = (workerData.bankbookImagePath as string | undefined) ??
      (workerData.bankbookImageUrl as string | undefined);
    if (!bbPointer) {
      throw new HttpsError("not-found", "통장사본이 등록되지 않았습니다.");
    }

    // [BLOCKER-BANKBOOK-PATH-INJECTION-SIGNED-URL]
    //   `bankbookImagePath`는 rules 어디에도 없어 클라이언트가 직접 쓸 수 있었고,
    //   여기서는 그 값을 그대로 서명했다. rules 로 막은 뒤에도 **이미 심어진
    //   값은 남으므로** 서명 직전에 매번 확인한다.
    //
    // [R7-P4.4E.11B §12·§29] 그 확인이 소유자 접두만 봤다. 그래서 같은
    //   사용자의 **신분증** 경로가 저장돼 있으면 그대로 서명됐다 — 급여
    //   권한만으로 신분증을 받고, 감사 로그에는 통장사본 열람으로 남는다.
    //   writer 가 인정하는 경로 = reader 가 읽을 수 있는 경로 = delete 가
    //   지울 수 있는 경로. 세 곳이 같은 술어를 쓴다.
    const storagePath = srvResolveOwnedBankbookStoragePath(appUid, bbPointer);
    if (storagePath === null) {
      console.error(
        `[callableGetBankbookSignedUrl] 통장사본 경로가 아니다 — target=${appUid}`);
      throw new HttpsError(
        "failed-precondition",
        "통장사본 파일 경로가 올바르지 않습니다. 근로자에게 재등록을 요청해주세요.");
    }

    // 8. Storage 파일 존재 확인 + Signed URL 생성
    const bucket = admin.storage().bucket();
    const file = bucket.file(storagePath);
    const [exists] = await file.exists();
    if (!exists) {
      throw new HttpsError("not-found", "통장사본 파일이 Storage에 존재하지 않습니다.");
    }

    // [CONSENT-R4b · C-R4-3] 서명 **직전** 재판정 — 위 판정 뒤 조회·Storage 확인 I/O 동안
    //   날짜 경계(S1)나 닫히는 정각(L30·T30)을 넘었으면 발급 0. 같은 입력을 지금 시각으로 다시 본다.
    const bbSign = cr4SignableExpiryMs(bbInput, Date.now());
    if (bbSign.expiresMs === null) {
      throw new HttpsError("permission-denied",
        "열람 기간이 지나 통장사본을 볼 수 없습니다.",
        {code: "BANK_WINDOW_CLOSED", state: bbSign.window.state, rule: bbSign.window.rule,
          closedKind: cr4ClosedKind(bbSign.window)});
    }
    let signedUrl: string;
    try {
      const [url] = await file.getSignedUrl({
        action: "read",
        // [CONSENT-R4] min(now+1h, 닫히는 시각, 재판정 시각) — 남은 열람 기간보다 긴 URL 을 만들지 않는다.
        expires: bbSign.expiresMs,
      });
      signedUrl = url;
    } catch (e: unknown) {
      const msg = e instanceof Error ? e.message : String(e);
      console.error(`[callableGetBankbookSignedUrl] getSignedUrl 실패: ${msg}`);
      throw new HttpsError("internal", `Signed URL 생성 실패: ${msg}`);
    }

    // 감사 로그 (Signed URL 성공 시에만 기록)
    await db.collection("bankbook_access_logs").add({
      viewerId: callerUid,
      targetUserId: appUid,
      applicationId,
      businessId: callerBizId,
      action: "view_bankbook_image",
      createdAt: admin.firestore.FieldValue.serverTimestamp(),
    });

    console.log(
      `[callableGetBankbookSignedUrl] ${callerUid} → ${appUid}` +
      ` application=${applicationId} biz=${callerBizId}`
    );
    return {signedUrl};
  }
);

// ── callableGetWorkerPayrollAccount ───────────────────────
// [CONSENT-R4b · C-R4-4] 확정 관계의 **현재 등록** 급여계좌 — 관리자 근로자 상세 '급여 정보'.
//
//   목적 미지정 batch 에서 계좌 3필드를 뺀 뒤(H11) 기존 표시를 이어 붙이는 목적별 reader 다.
//   batch 에 필드를 되돌리거나 workerDirectory 이름만 붙여 우회하지 않는다.
//   gate 는 확정자 통장사본 reader(H09·H10)와 같은 축이다(AND):
//     급여 관리 권한(BUSINESS_ADMIN owner/admin · canManageWage 부관리자 — SUPER_ADMIN 제외)
//     → 관계(지원서가 이 사업장 · 이 근로자) → 확정(CONFIRMED) → 동의 Given → 저장 이력 읽기 판본
//     → 열람 기간(cr4BankWindow · 같은 DRAFT 정책 · 같은 입력 · 응답 직전 재판정).
//   결과는 상태 코드로 돌려준다 — 불허·기간 종료·확인 필요·미등록을 같은 '-' 로 숨기지 않는다.
//   과거 지급 스냅샷(이체 기록의 계좌) · 지급용 통장사본(callableGetPayrollBankbookUrl) ·
//   이체 엑셀은 이 reader 의 몫이 아니다(r4b_period_readers.md §5 영향표).
//   감사 기록이 열람의 조건이다 — 기록에 실패하면 계좌를 돌려주지 않는다.
//
// Input : {businessId: string, applicationId: string}
// Output: {status: "OK", account, window} | {status: "NOT_REGISTERED", window}
//         | {status: "DENIED", reason, state?, rule?, closedKind?}
export const callableGetWorkerPayrollAccount = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {applicationId, businessId} =
      request.data as {applicationId?: unknown; businessId?: unknown};
    if (typeof applicationId !== "string" || applicationId === "" ||
        typeof businessId !== "string" || businessId === "") {
      throw new HttpsError("invalid-argument", "applicationId와 businessId가 필요합니다.");
    }
    // 인가를 지원서 읽기보다 먼저 — 권한 없는 호출자는 어떤 id 에도 같은 답을 받는다.
    await srvAssertPayrollDocumentAccess(callerUid, businessId);
    const callerSnap = await db.collection("users").doc(callerUid).get();
    if (srvIsSuperAdmin(callerSnap.data())) {
      // 확정자 통장사본 reader 와 같은 권한 축(SUPER_ADMIN 아님 — 정책 레지스트리 §4).
      throw new HttpsError("permission-denied", "사업장 관리자만 급여계좌를 볼 수 있습니다.");
    }
    const appSnap = await db.collection("applications").doc(applicationId).get();
    const appData = appSnap.data();
    if (!appSnap.exists || !appData || appData.businessId !== businessId ||
        typeof appData.uid !== "string" || appData.uid === "") {
      throw new HttpsError("not-found", "지원서를 찾을 수 없습니다.");
    }
    const workerUid = appData.uid as string;
    const deny = (reason: string, extra: Record<string, unknown> = {}) =>
      ({status: "DENIED", reason, ...extra});
    if (appData.status !== "CONFIRMED") return deny("NOT_CONFIRMED");
    if (appData.documentAccessConsentGiven !== true) return deny("CONSENT_MISSING");
    const pv = appData.documentAccessConsentVersion;
    if (typeof pv !== "string" || !SUPPORTED_DOCUMENT_ACCESS_CONSENT_VERSIONS.includes(pv)) {
      return deny("CONSENT_VERSION_NOT_READABLE");
    }
    const paNeedsContracts = cr4NeedsCurrentWorkEvidence(appData);
    const paContractCol = db.collection("employment_contracts");
    const [paAttSnap, paCorrSnap, paUserSnap, paBizSnap, paConById, paConByIds] =
      await Promise.all([
        db.collection("attendance")
          .where("applicationId", "==", applicationId)
          .limit(CR4_ATTENDANCE_QUERY_LIMIT).get(),
        db.collection(DOC_CORRECTION_COL)
          .where("businessId", "==", businessId)
          .where("workerUid", "==", workerUid)
          .where("status", "in", CORRECTION_LIVE)
          .limit(CR4_CORRECTION_QUERY_LIMIT).get(),
        db.collection("users").doc(workerUid).get(),
        db.collection("businesses").doc(businessId).get(),
        paNeedsContracts ?
          paContractCol.where("applicationId", "==", applicationId)
            .limit(CR4_CONTRACT_QUERY_LIMIT).get() :
          Promise.resolve(null),
        paNeedsContracts ?
          paContractCol.where("applicationIds", "array-contains", applicationId)
            .limit(CR4_CONTRACT_QUERY_LIMIT).get() :
          Promise.resolve(null),
      ]);
    // [r4d · F-R4C-2] 조회 await **뒤** 실제 서버 시각으로 판정한다 — 무계좌 응답도 이 window 를 쓴다.
    //   (r4c 는 조회 전 시각을 써서, 조회 대기 중 정각을 넘으면 기한 밖에 NOT_REGISTERED/옛 window 를 돌려줬다.)
    const paNowMs = Date.now();
    const u = paUserSnap.data() ?? {};
    const paInput = {
      app: appData,
      applicationId,
      attendances: paAttSnap.docs.map((d) => ({...d.data(), id: d.id})),
      attendanceSetComplete: paAttSnap.size < CR4_ATTENDANCE_QUERY_LIMIT,
      corrections: paCorrSnap.docs.map((d) => d.data()),
      correctionSetComplete: paCorrSnap.size < CR4_CORRECTION_QUERY_LIMIT,
      // [r4c · F-R4B-2] 돌려줄 계좌와 같은 사용자 snapshot 의 판본으로 보완 결속을 본다.
      docVersions: cr4DocVersionsOf(u),
      contracts: paConById && paConByIds ?
        [...paConById.docs, ...paConByIds.docs].map((d) => ({...d.data(), id: d.id})) :
        null,
      contractSetComplete: !!paConById && !!paConByIds &&
        paConById.size < CR4_CONTRACT_QUERY_LIMIT && paConByIds.size < CR4_CONTRACT_QUERY_LIMIT,
      business: paBizSnap.exists ? (paBizSnap.data() ?? null) : null,
      nowMs: paNowMs,
      policy: CR4_BANK_WINDOW_POLICY_DRAFT,
    };
    const closed = (w: ReturnType<typeof cr4BankWindow>) =>
      deny("BANK_WINDOW_CLOSED", {state: w.state, rule: w.rule, closedKind: cr4ClosedKind(w)});
    const paWindow = cr4BankWindow(paInput);
    if (!paWindow.open) return closed(paWindow);
    if (!u["bankName"] || !u["accountNumber"] || !u["accountHolder"]) {
      return {status: "NOT_REGISTERED",
        window: {state: paWindow.state, basis: paWindow.basis, closesAtMs: paWindow.closesAtMs}};
    }
    // [r4c · PP-R4B-ACCOUNT-READ] 이 기록은 '명시 계좌 요청의 접근 판정 · 응답 준비' 사건이다 — 계좌 값 없이
    //   actor · 대상 · 관계 · 목적 · 서버 시각 · 판정 근거만 남긴다. 실제 전달·읽음·동의의 증거가 아니다
    //   (아래 최종 재판정에서 닫히면 계좌는 전달되지 않는다). 기록 실패면 계좌를 돌려주지 않는다.
    try {
      await db.collection("payroll_account_access_logs").add({
        event: "ACCOUNT_ACCESS_DECISION_PREPARED",
        viewerId: callerUid, targetUserId: workerUid, businessId, applicationId,
        purpose: "CONFIRMED_RELATION_PAYROLL_ACCOUNT",
        windowState: paWindow.state, windowRule: paWindow.rule, windowBasis: paWindow.basis,
        decidedAtMs: paNowMs,
        createdAt: admin.firestore.FieldValue.serverTimestamp(),
      });
    } catch (e) {
      console.error("[callableGetWorkerPayrollAccount] 감사 로그 실패:", e);
      throw new HttpsError("internal", "열람 기록을 남기지 못해 계좌를 표시하지 않습니다.");
    }
    // [r4c · F-R4B-4] **마지막 await 뒤** 서버 현재 시각으로 같은 입력을 동기 재판정 — 로그 대기 중
    //   L30·T30·A1 재판정 경계를 넘었으면 계좌를 돌려주지 않는다. 반환 window 도 이 최종 판정으로 만든다.
    const paFinal = cr4SignableExpiryMs(paInput, Date.now());
    if (paFinal.expiresMs === null) return closed(paFinal.window);
    return {
      status: "OK",
      // accountNumber 는 저장된 암호문 그대로 — 클라이언트가 기존 UserModel 과 같은 복호화 경로를 쓴다.
      account: {
        bankName: u["bankName"],
        accountNumber: u["accountNumber"],
        accountHolder: u["accountHolder"],
      },
      window: {state: paFinal.window.state, basis: paFinal.window.basis,
        closesAtMs: paFinal.window.closesAtMs},
    };
  }
);
// ── callableBackfillBankbookImagePath ─────────────────────
// [V3 BACKFILL] bankbookImageUrl 있고 bankbookImagePath 없는 사용자에게
//   URL에서 Storage 경로를 추출하여 bankbookImagePath 필드를 소급 저장.
// - SUPER_ADMIN 전용
// - Storage object 실제 존재 확인 후 저장
// - 개인정보 출력 없이 총 대상/성공/실패 건수만 반환
// - 대량 데이터 대비 pageSize 배치 처리 (기본 100건)
// Input:  { pageSize?: number, startAfterDocId?: string }
// Output: { processed: number, succeeded: number, failed: number, nextStartAfterId: string | null }
export const callableBackfillBankbookImagePath = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);

    // SUPER_ADMIN 전용
    await requireSuperAdmin(callerUid, "슈퍼관리자 권한이 필요합니다.");

    const {pageSize: rawPageSize, startAfterDocId, dryRun: rawDryRun} =
      request.data as {pageSize?: number; startAfterDocId?: string; dryRun?: boolean};
    const pageSize = Math.min(Math.max(Number(rawPageSize) || 100, 1), 500);
    // [PRE-FLIGHT] dryRun=true: Firestore write 없이 카운트만 반환 (배포 후 실행 전 검증용)
    const dryRun = rawDryRun === true;

    // bankbookImageUrl 있고 bankbookImagePath 없는 사용자 쿼리 (pagination)
    // Firestore는 "field is null or missing" 직접 쿼리 불가 → bankbookImageUrl 존재자만 필터
    // bankbookImagePath 누락 여부는 서버에서 순회 중 확인
    let query = db.collection("users")
      .where("bankbookImageUrl", "!=", null)
      .orderBy("bankbookImageUrl")
      .limit(pageSize * 3); // 3배 로드 후 path 없는 것만 처리

    if (startAfterDocId) {
      const startDoc = await db.collection("users").doc(startAfterDocId).get();
      if (startDoc.exists) query = query.startAfter(startDoc);
    }

    const snap = await query.get();
    let processed = 0;
    let succeeded = 0;       // dryRun=true 시: 성공 예상 수
    let failed = 0;          // dryRun=true 시: 실패 예상 수 (URL 파싱 불가 또는 Storage 없음)
    let alreadyHasPath = 0;  // bankbookImagePath 이미 존재 → 스킵
    let lastDocId: string | null = null;

    // bankbookImageUrl 전체 수 (전체 페이지, 현재 쿼리 범위 기준)
    const totalWithUrl = snap.docs.length;
    const targets = snap.docs.filter(doc => !doc.data().bankbookImagePath);
    alreadyHasPath = snap.docs.length - targets.length;

    for (const doc of targets.slice(0, pageSize)) {
      const data = doc.data();
      const imageUrl = data.bankbookImageUrl as string | undefined;
      if (!imageUrl) continue;
      processed++;
      lastDocId = doc.id;
      try {
        // [R7-P4.4E.11B §9] 이 함수도 `bankbookImagePath` 의 writer 다.
        //   legacy URL 이 통장사본이 아닌 경로를 가리키고 있었다면, 여기서
        //   그것을 canonical 포인터로 승격시켜 poisoned pointer 를 만든다.
        //   writer 는 하나도 빠짐없이 같은 술어를 거친다.
        const storagePath =
          srvResolveOwnedBankbookStoragePath(doc.id, imageUrl);
        if (storagePath === null) { failed++; continue; }

        // Storage 파일 실제 존재 확인
        const [fileExists] = await admin.storage().bucket().file(storagePath).exists();
        if (!fileExists) { failed++; continue; }

        if (dryRun) {
          // [DRY-RUN] 쓰기 없이 성공 카운트만 증가
          succeeded++;
        } else {
          // bankbookImagePath 저장
          await db.collection("users").doc(doc.id).update({
            bankbookImagePath: storagePath,
          });
          succeeded++;
        }
      } catch (e) {
        console.error(`[backfillBankbook] ${doc.id} 실패:`, e);
        failed++;
      }
    }

    const hasMore = targets.length > pageSize;
    return {
      dryRun,
      totalWithUrl,       // bankbookImageUrl 보유 사용자 수 (현재 페이지 기준)
      alreadyHasPath,     // bankbookImagePath 이미 존재 → 스킵된 수
      processed,          // 실제 backfill 시도 수
      succeeded,          // 성공 (또는 dryRun 성공 예상)
      failed,             // 실패 (URL 파싱 불가 / Storage 없음)
      nextStartAfterId: hasMore && lastDocId ? lastDocId : null,
    };
  }
);

// ── [MW-52 · .74 SETMW] callableSetMinimumWages — SA 최저시급 설정을 연도 단위 변경으로만 받는다 ──────────
//   [SERVER-MERGE-1 2026-11-25] DEV 11-03 배포본(c75/deploy/callableSetMinimumWages · lib/set_minimum_wages.js 02cad357)은
//     TS 원본 없는 JS 단독 모듈이었다. 이름·입력·출력·오류 코드·기록 형식을 그대로 TS 로 옮겼다(공통 onCall 래퍼 → 탈퇴 fence 적용).
//   입력: { changes: [{ year, op: "set"|"delete", wage?, expected }] }
//     expected = 화면이 불러온 그 연도의 값(없었으면 null). 서버의 현재 값과 다르면 아무것도 쓰지 않고 충돌로 거절한다
//     — 오래된 화면 두 개가 각각 저장해도 조용히 덮어쓰지 않는다. 다른 연도·같은 문서의 다른 필드(insuranceRates)는 건드리지 않는다.
//   검증: 연도 2000~2100 정수 · 값 양의 정수 · [.72 Q-C] 내장 고시값이 있는 연도는 그 값과 정확히 같을 때만 받는다(높거나 낮으면 거절).
//     이 설정은 법정 최저임금 자료이며 플랫폼 추가 하한이 아니다 — 사업장이 더 높은 시급으로 공고하는 것은 막지 않는다.
//     [.73] 공식 근거(아래 표)가 없는 연도는 연도 숫자가 맞아도 저장하지 않는다(OFFICIAL_UNKNOWN_YEAR).
//     삭제(op: delete)는 연도 숫자만 맞으면 받는다 — 예전에 미검증으로 저장된 값을 SA 가 지울 수 있게.
//   기록: minimum_wage_audit_log 에 연도·전후 값·행위자·서버 시각.
//   고시값 표 = SRV_MINIMUM_WAGE_BY_YEAR(가드 표)와 같은 값 — 2027: 10,700원(고용노동부 고시 제2026-60호, 시행 2027-01-01).
//     갱신 위치: 이 표 · SRV_MINIMUM_WAGE_BY_YEAR · lib/utils/wage_calculator.dart _minimumWageByYear · SA 화면 기본 목록.
const SRV_OFFICIAL_MINIMUM_WAGE_BY_YEAR_SETMW: Readonly<Record<number, number>> = {
  2027: 10700, 2026: 10320, 2025: 10030, 2024: 9860, 2023: 9620, 2022: 9160, 2021: 8720, 2020: 8590,
};
type SrvSetMinWageChange = {year: number; op: "set" | "delete"; wage?: number; expected: number | null};
export const callableSetMinimumWages = onCall(
  {region: "asia-northeast3", enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const callerUid = requireAuth(request);
    await requireSuperAdmin(callerUid, "슈퍼관리자만 최저시급을 바꿀 수 있습니다.");
    const changes = (request.data as {changes?: unknown} | undefined)?.changes;
    if (!Array.isArray(changes) || changes.length === 0 || changes.length > 20) {
      throw new HttpsError("invalid-argument", "변경 내용이 없습니다.");
    }
    const OFFICIAL = SRV_OFFICIAL_MINIMUM_WAGE_BY_YEAR_SETMW;
    const seen = new Set<number>();
    for (const c of changes as Array<Record<string, unknown> | null>) {
      if (!c || typeof c !== "object") throw new HttpsError("invalid-argument", "변경 형식이 올바르지 않습니다.");
      const year = c.year as number;
      if (!Number.isInteger(year) || year < 2000 || year > 2100) {
        throw new HttpsError("invalid-argument", "연도는 2000~2100 사이의 정수여야 합니다.");
      }
      if (seen.has(year)) throw new HttpsError("invalid-argument", `${year}년 변경이 두 번 들어 있습니다.`);
      seen.add(year);
      if (c.op !== "set" && c.op !== "delete") throw new HttpsError("invalid-argument", "op 는 set 또는 delete 여야 합니다.");
      if (!(c.expected === null || Number.isInteger(c.expected))) {
        throw new HttpsError("invalid-argument", "expected 형식이 올바르지 않습니다.");
      }
      if (c.op === "set") {
        const wage = c.wage;
        if (typeof wage !== "number" || !Number.isInteger(wage) || wage <= 0) {
          throw new HttpsError("invalid-argument", `${year}년 최저시급은 양의 정수(원)여야 합니다.`);
        }
        const official = OFFICIAL[year];
        if (!official) {
          throw new HttpsError("failed-precondition",
            `${year}년 법정 최저임금 고시값이 등록되어 있지 않아 저장할 수 없습니다. 고시 확인 후 기준표를 먼저 갱신해야 합니다.`,
            {code: "OFFICIAL_UNKNOWN_YEAR", year});
        }
        if (wage < official) {
          throw new HttpsError("failed-precondition",
            `${year}년 법정 최저임금(${official.toLocaleString()}원)보다 낮게 저장할 수 없습니다.`,
            {code: "BELOW_OFFICIAL", year, official});
        }
        if (wage > official) {
          throw new HttpsError("failed-precondition",
            `${year}년은 법정 최저임금이 ${official.toLocaleString()}원으로 정해져 있어 그 값만 저장할 수 있습니다.`,
            {code: "NOT_OFFICIAL", year, official});
        }
      }
    }
    const list = changes as SrvSetMinWageChange[];
    const ref = db.collection("settings").doc("wage_config");
    const result = await db.runTransaction(async (tx) => {
      const snap = await tx.get(ref);
      const raw = snap.exists ? snap.get("minimumWages") : undefined;
      const cur: Record<string, unknown> = (raw && typeof raw === "object") ? raw as Record<string, unknown> : {};
      const conflicts: Array<{year: number; current: number | null}> = [];
      for (const c of list) {
        const v = cur[String(c.year)];
        // 손상된 현재 값(문자열·소수·0 이하)은 '없음'과 같이 본다 — 화면도 그 연도를 비어 있게 보이므로 새 값으로 덮어쓸 수 있다.
        const now = (typeof v === "number" && Number.isInteger(v) && v > 0) ? v : null;
        if (now !== c.expected) conflicts.push({year: c.year, current: now});
      }
      if (conflicts.length) {
        throw new HttpsError("aborted",
          "다른 곳에서 먼저 바뀐 연도가 있어 저장하지 않았습니다. 화면을 다시 불러온 뒤 확인해 주세요.",
          {code: "MIN_WAGE_CONFLICT", conflicts});
      }
      const upd: Record<string, unknown> = {
        minimumWagesVersion: admin.firestore.FieldValue.increment(1),
        minimumWagesUpdatedAt: admin.firestore.FieldValue.serverTimestamp(),
      };
      for (const c of list) upd[`minimumWages.${c.year}`] = c.op === "set" ? c.wage : admin.firestore.FieldValue.delete();
      if (snap.exists) {
        tx.update(ref, upd);
      } else {
        tx.set(ref, {
          minimumWages: Object.fromEntries(list.filter((c) => c.op === "set").map((c) => [String(c.year), c.wage])),
          minimumWagesVersion: 1, minimumWagesUpdatedAt: admin.firestore.FieldValue.serverTimestamp(),
        });
      }
      for (const c of list) {
        const before = cur[String(c.year)] ?? null;
        tx.set(db.collection("minimum_wage_audit_log").doc(), {
          year: c.year, op: c.op, before, after: c.op === "set" ? c.wage : null,
          official: OFFICIAL[c.year] ?? null,
          officialCheck: c.op === "set" ? "OFFICIAL_MATCH" : (OFFICIAL[c.year] ? "OFFICIAL_KNOWN" : "OFFICIAL_UNKNOWN"),
          actorUid: callerUid, at: admin.firestore.FieldValue.serverTimestamp(),
        });
      }
      const next: Record<string, unknown> = {...cur};
      for (const c of list) {
        if (c.op === "set") next[String(c.year)] = c.wage; else delete next[String(c.year)];
      }
      return next;
    });
    return {success: true, minimumWages: result};
  }
);

// ── callableGetPayrollReadinessBatch ──────────────────────────
// [PII-DOC-R1.6.1 §5·§18] 급여 화면이 "지금" 무엇이 가능한지 알기 위한 투영.
//
//   화면이 attendance 문서만 보면 확정 **당시**의 상태밖에 모른다.
//   근로자가 그 뒤 서류를 고쳤는지는 알 수 없어서, 이미 풀린 건에
//   "갱신하세요"라고 하거나 아직 못 푸는 건에 실행 가능한 버튼을 준다.
//
//   여기서 현재 판정과 **행동 주체**를 함께 돌려준다. 관리자가 못 푸는
//   문제에 관리자 버튼을 만들지 않기 위해서다.
export const callableGetPayrollReadinessBatch = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {businessId, workerUids} = request.data as {
      businessId?: string; workerUids?: string[];
    };
    if (!businessId || !Array.isArray(workerUids)) {
      throw new HttpsError(
        "invalid-argument", "businessId와 workerUids가 필요합니다.");
    }
    if (workerUids.length > 200) {
      throw new HttpsError("invalid-argument", "한 번에 최대 200명까지 조회 가능합니다.");
    }
    await authorizeBusiness(callerUid, businessId, {perm: "canManageWage"});
    const uids = Array.from(new Set(workerUids.filter(
      (u): u is string => typeof u === "string" && u.length > 0)));
    if (uids.length === 0) return {readiness: {}, failed: []};

    // [§29 ERROR ≠ ZERO] 읽지 못한 근로자를 "확인 필요"로 바꾸지 않는다.
    //   조회 실패는 그 자체로 별도 목록이다.
    const readiness: Record<string, unknown> = {};
    const failed: string[] = [];
    const results = await Promise.allSettled(uids.map(async (uid) => {
      const [u, r] = await Promise.all([
        db.collection("users").doc(uid).get(),
        db.collection(BIZ_DOC_REVIEW_COL)
          .doc(srvBizReviewId(businessId, uid)).get(),
      ]);
      // [§29] 없는 사용자와 "계좌를 등록하지 않은 사용자"는 다른 사실이다.
      //   둘을 같은 칸에 넣으면 화면이 없는 사람에게 보완을 요구한다.
      if (!u.exists) throw new Error(`user not found: ${uid}`);
      const pr = srvResolvePayrollReadiness(u.data(), r.data());
      return {uid, pr};
    }));
    results.forEach((res, i) => {
      if (res.status !== "fulfilled") {
        console.error(`[getPayrollReadinessBatch] ${uids[i]} 조회 실패:`,
          res.reason);
        failed.push(uids[i]);
        return;
      }
      const {uid, pr} = res.value;
      readiness[uid] = {
        ready: pr.ready,
        state: pr.state,
        reason: pr.reason,
        source: pr.source,
        actor: srvPayrollActorFor(pr.state),
        accountVersion: pr.accountVersion,
        bankbookVersion: pr.bankbookVersion,
      };
    });
    return {readiness, failed};
  }
);

// ── callableGetPayrollBankbookUrl ─────────────────────────────
// [§8·§9] 관리자가 **명시적으로 확인을 누를 때만** 원본을 연다.
//   급여 화면이 평소에 원본 URL을 들고 있지 않는다.
export const callableGetPayrollBankbookUrl = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {businessId, targetUid, expectedBankbookVersion, attendanceId} =
      request.data as {
        businessId?: string; targetUid?: string;
        expectedBankbookVersion?: number; attendanceId?: string;
      };
    if (!businessId || !targetUid) {
      throw new HttpsError("invalid-argument", "businessId와 targetUid가 필요합니다.");
    }
    await srvAssertPayrollDocumentAccess(callerUid, businessId);
    // [§4·§5] 권한 다음에 **목적**을 본다.
    const purposeAttId =
      await srvAssertCurrentPayrollPurpose(businessId, targetUid, attendanceId);
    const workerDoc = await db.collection("users").doc(targetUid).get();
    if (!workerDoc.exists) {
      throw new HttpsError("not-found", "근로자 정보를 찾을 수 없습니다.");
    }
    const w = workerDoc.data()!;
    const cur = srvDocumentVersionsOf(w);
    // [§8] 요청한 버전이 현재 버전일 때만 연다. 화면이 낡은 문서를
    //   보면서 현재 문서를 판단하는 일이 없게 한다.
    if (typeof expectedBankbookVersion === "number" &&
        expectedBankbookVersion !== cur.bankbook) {
      throw new HttpsError(
        "aborted", "통장사본이 변경되었습니다. 목록을 새로고침해주세요.");
    }
    const storagePath = w["bankbookImagePath"] as string | undefined;
    if (!storagePath) {
      throw new HttpsError("not-found", "통장사본이 등록되지 않았습니다.");
    }
    // [R7-P4.4E.11B.1C] 소유자 접두만 보던 검사였다. 그래서 이 함수는
    //   `bankbookImagePath` 에 같은 사용자의 **신분증** 경로가 들어 있으면
    //   그것을 서명해 돌려줬다 — 급여 권한(`canManageWage`)만 가진 열람자가
    //   신분증 bytes 를 받고, 감사 로그에는 `view_bankbook_image` 로 남는다.
    //   신분증은 ID-CONSENT Grant 가 필요한 서류인데 그 경계를 우회한다.
    //
    //   `callableGetBankbookSignedUrl` 은 11B 에서 좁혀졌는데 이 reader 와
    //   `callableGetApplicantDocumentUrl` 은 빠져 있었다. writer 가 인정하는
    //   경로 = reader 가 읽을 수 있는 경로 = delete 가 지울 수 있는 경로 —
    //   이제 세 reader 가 모두 같은 술어를 쓴다.
    //
    //   인가·목적·동의 gate 는 위에서 이미 통과했다. 여기서 바뀌는 것은
    //   "이 포인터가 통장사본인가" 하나뿐이고, 오류 taxonomy 도 그대로다
    //   (없음 = not-found, 통장사본 아님 = failed-precondition).
    const safeBankbookPath =
      srvResolveOwnedBankbookStoragePath(targetUid, storagePath);
    if (safeBankbookPath === null) {
      console.error(
        `[getPayrollBankbookUrl] 통장사본 경로가 아니다 — target=${targetUid}`);
      throw new HttpsError("failed-precondition",
        "통장사본 파일 경로가 올바르지 않습니다. 근로자에게 재등록을 요청해주세요.");
    }
    const file = admin.storage().bucket().file(safeBankbookPath);
    const [exists] = await file.exists();
    if (!exists) {
      throw new HttpsError("not-found", "통장사본 파일이 Storage에 존재하지 않습니다.");
    }
    const [signedUrl] = await file.getSignedUrl({
      action: "read", expires: Date.now() + 60 * 60 * 1000,
    });
    // [§13] 무엇 때문에 열었는지까지 남긴다 — 목적 없는 열람을 나중에
    //   구분할 수 있어야 한다.
    await db.collection("bankbook_access_logs").add({
      viewerId: callerUid, targetUserId: targetUid,
      businessId, purpose: "PAYROLL_REVIEW",
      attendanceId: purposeAttId,
      bankbookDocumentVersion: cur.bankbook,
      action: "view_bankbook_image",
      createdAt: admin.firestore.FieldValue.serverTimestamp(),
    });
    return {signedUrl, bankbookDocumentVersion: cur.bankbook};
  }
);
