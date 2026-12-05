// application/apply.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {HttpsError} from "firebase-functions/v2/https";
import * as admin from "firebase-admin";
import {
  ONB_MISSING_TAX_IDENTITY,
  ONB_TAX_DOCUMENT_MISMATCH,
  srvBuildPolicyAcknowledgement,
} from "./shared";
import {_hasTimeOverlap} from "../common/application";
import {ATTENDANCE_POLICY_MATERIAL_FIELDS, srvAttendancePolicyValue} from "../common/attendance";
import {srvAssertBusinessPolicyActor, requireAuth} from "../common/guard";
import {
  dbReadinessReader,
  evaluateContractCapability,
} from "../common/business";
import {onCall} from "../common/callable";
import {db} from "../common/firebase";
import {
  TAX_ID_COL,
  srvHasCurrentTaxDocumentMismatch,
  srvIsTaxIdentityCollectionEnabled,
} from "../common/tax_identity";

/**
 * [§34] 지원·초대수락을 막아야 하는 세무 축 사유.
 *
 *   활성화 플래그를 **한 번만** 읽고 두 검사를 함께 한다 — 지원 경로에서
 *   같은 설정을 두 번 읽지 않기 위해서다.
 *
 * @param {string} uid 근로자
 * @param {FirebaseFirestore.DocumentData | undefined} userData users 문서
 * @return {Promise<string | null>} 차단 사유 코드. 없으면 null.
 */
async function srvTaxIdentityOnboardingBlock(
  uid: string, userData: FirebaseFirestore.DocumentData | undefined
): Promise<string | null> {
  if (!await srvIsTaxIdentityCollectionEnabled()) return null;
  let taxData: FirebaseFirestore.DocumentData | undefined;
  try {
    const snap = await db.collection(TAX_ID_COL).doc(uid).get();
    if (!snap.exists) return ONB_MISSING_TAX_IDENTITY;
    taxData = snap.data();
  } catch (e) {
    // 읽지 못했다는 것은 "없다"가 아니다. 지원을 막을 근거로 쓰지 않는다.
    console.error(`[taxIdentity] 등록 여부 조회 실패 (${uid}):`, e);
    return null;
  }
  if (srvHasCurrentTaxDocumentMismatch(userData, taxData)) {
    return ONB_TAX_DOCUMENT_MISMATCH;
  }
  return null;
}

// ═══════════════════════════════════════════════════════════
// 🔄 재시작 프로그램 적용 — [5A.2B] 비활성화
// trustScore 시스템 제거로 더 이상 사용되지 않음
// Flutter 클라이언트 호출 경로도 제거됨 (restart_program_dialog.dart 삭제)
// ═══════════════════════════════════════════════════════════

export const applyRestartProgram = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (_request) => {
    // [5A.2B] 비활성화 — trustScore 시스템 제거. Flutter 호출 경로도 제거됨.
    throw new HttpsError("unimplemented", "재시작 프로그램은 더 이상 지원되지 않습니다.");
  }
);

// ── callableAcknowledgeApplicationPolicy ─────────────────
//
// [R7-PAYROLL-POLICY.4A] **이 지원서의** 근태·급여 기준을 사업장이 확인한다.
//
//   언제 필요한가: 기존 열린 공고에서 미확인 기준으로 지원이 들어온 뒤
//   사업장이 **다른** 기준을 확인한 경우다. 그러면 사업장의 확인 기록은
//   새 기준의 것뿐이고, 확정하려는 약속의 기준은 지원 당시 것이다.
//
//   두 가지를 모두 금지한다:
//     · 지원서 기준을 현재 기준으로 덮기 → 지원조건 소급변경
//     · 현재 기준의 확인을 지원 당시 기준의 확인으로 간주 → 증거 위조
//
//   그래서 **그 지원서의 기준 자체**에 대한 확인을 받는다. 재협상이 아니다 —
//   근로자는 이미 그 조건으로 지원했고 조건은 하나도 바뀌지 않는다.
//
//   권한은 **기준을 수정할 수 있는 사람**과 같다(`isAdminOf`). 기준 채택
//   결정이므로 SubAdmin 에게 새로 열지 않는다 — `callableConfirmAttendancePolicy`
//   와 같은 경계다.
//
// Input:  { applicationId: string, businessId: string }
// Output: { acknowledged: true }
export const callableAcknowledgeApplicationPolicy = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {applicationId, businessId} = request.data as {
      applicationId?: string;
      businessId?: string;
    };
    if (!applicationId || typeof applicationId !== "string" ||
        !businessId || typeof businessId !== "string") {
      throw new HttpsError(
        "invalid-argument", "applicationId·businessId가 필요합니다.");
    }

    const appRef = db.collection("applications").doc(applicationId);
    const [callerSnap, bizSnap, appSnap] = await Promise.all([
      db.collection("users").doc(callerUid).get(),
      db.collection("businesses").doc(businessId).get(),
      appRef.get(),
    ]);
    if (!bizSnap.exists) {
      throw new HttpsError("not-found", "사업장을 찾을 수 없습니다.");
    }
    const bizData = bizSnap.data()!;
    const callerRole = callerSnap.data()?.role as string | undefined;
    // [R7-PAYROLL-POLICY.4B] 사업장 기준 확인과 **같은 actor 경계**다.
    //   이것도 "사업장이 이 약속의 기준을 채택했다" 는 기록이기 때문이다.
    srvAssertBusinessPolicyActor(callerUid, callerRole, bizData);
    // 소속이 다른 지원서의 존재 여부를 알려주지 않는다 — 기존 경로와 같은 규칙.
    if (!appSnap.exists ||
        (appSnap.data()?.["businessId"] as string | undefined) !== businessId) {
      throw new HttpsError("not-found", "지원서를 찾을 수 없습니다.");
    }
    const appData = appSnap.data()!;

    // 확인할 대상은 **지원서에 고정된 기준**이다. 없으면 확인할 것이 없고,
    //   그 근무는 사업장 현재 기준으로 계산된다(그쪽 확인이 별도로 필요하다).
    const snap = appData["attendancePolicySnapshot"];
    if (snap == null || typeof snap !== "object") {
      throw new HttpsError(
        "failed-precondition",
        "이 지원서에는 고정된 근태·급여 기준이 없습니다.",
        {reason: "NO_APPLICATION_POLICY_SNAPSHOT"}
      );
    }

    // 이미 확정된 약속의 기록을 다시 쓰지 않는다 — 확인은 확정 **전** 행위다.
    const ackStatus = appData["status"] as string | undefined;
    if (ackStatus === "CONFIRMED" || ackStatus === "CONTRACT_PENDING") {
      return {acknowledged: true, alreadyConfirmed: true};
    }

    const ack = srvBuildPolicyAcknowledgement(
      snap as Record<string, unknown>, callerUid);
    await appRef.update({attendancePolicyAcknowledgement: ack});
    return {acknowledged: true};
  }
);

/**
 * [R6.5] 저장된 날짜 값을 Timestamp 로만 읽는다.
 *   잘못된 타입을 "마감 없음" 으로 조용히 넘기지 않는다 — 그러면 마감된
 *   공고가 영원히 열린 것처럼 보인다. 모르는 값은 모른다고 말한다.
 *
 * @param {unknown} v 저장된 값
 * @param {string} label 오류 메시지에 쓸 필드 이름
 * @return {admin.firestore.Timestamp | null} Timestamp 또는 없음
 */
function srvReadTimestampOrThrow(
  v: unknown, label: string
): admin.firestore.Timestamp | null {
  if (v === undefined || v === null) return null;
  if (v instanceof admin.firestore.Timestamp) return v;
  throw new HttpsError(
    "failed-precondition",
    `공고의 ${label} 정보가 손상되어 처리할 수 없습니다. 관리자에게 문의해주세요.`
  );
}
/**
 * [P4.4C.2] 이 사업장이 **새 지원을 받아도 되는 상태**인가.
 *
 * 확정된 정책: 지원 = 관심 / 확정 = 약속. 확정 이후에 관리자에게 계약
 * 준비를 다시 요구하고 근로자를 계약 대기로 세워 두지 않는다.
 *
 * 그런데 공고를 만들 때만 readiness 를 봤다. 만든 뒤 계약서 템플릿이나
 * 사업주 날인이 지워지면 공고는 그대로 모집을 계속하고, 지원자는 확정까지
 * 받은 다음 계약 단계에서 막혔다 — 정책이 금지한 바로 그 상태다.
 *
 * 그래서 **새 관심을 받는 지점**에서 막는다. 이미 확정된 약속·계약·근태·
 * 급여는 건드리지 않고, 공고를 자동으로 내리지도 않는다(자동 side effect
 * 를 만들지 않는다 — 복구 후 누가 다시 켜는지가 또 다른 정책이 된다).
 *
 * 보는 축이 생성 gate 와 다른 이유:
 *   · 승인/비활성 — 이미 읽은 사업장 문서로 공짜.
 *   · 템플릿·사업주 날인 — 없으면 **확정 후 계약을 만들 수 없다.** 막아야 한다.
 *   · 활성 업무 — 공고가 자기 workDetails 를 이미 들고 있으므로 지금 지원을
 *     막을 이유가 아니다.
 *   · 사업자등록증 — Storage 객체를 지우는 writer 가 제품에 없다(client rules
 *     `delete: if false`, CF 삭제 경로도 license 를 대상에 넣지 않는다).
 *     지원 경로마다 Storage 를 부르지 않는다.
 *
 * 근로자에게는 고용주 설정 내부를 알려주지 않는다.
 *
 * @param {string} bizId 대상 사업장 id
 * @param {FirebaseFirestore.DocumentData | undefined} bizData 사업장 문서 데이터
 * @return {Promise<void>} 받을 수 없으면 throw
 */
async function assertBusinessCanAcceptApplications(
  bizId: string,
  bizData: FirebaseFirestore.DocumentData | undefined,
): Promise<void> {
  const reason = await evaluateContractCapability(
    bizId, bizData, dbReadinessReader
  );
  if (reason) {
    // 근로자에게 고용주 설정 내부를 알려주지 않는다.
    console.warn(
      "[apply] 신규 지원 차단 biz=" + bizId + " reason=" + reason
    );
    throw new HttpsError(
      "failed-precondition",
      "지금은 지원을 받지 않는 공고예요.\n잠시 후 다시 확인해주세요."
    );
  }
}

// ─── callableChangeApplicationWorkType ──────────────────────────────────────
// [WORK-TYPE-CF] 파트(업무유형) 변경 CF — Trust Boundary Charter 카운터 증감 필수
// 클라이언트 changeApplicationWorkType() 교체 대상:
//  1. workTypeCounts/workTypeConfirmedCounts FieldValue.increment → CF 서버 강제
//  2. attendance wageStatus: pending 직접 write → BulkWriter로 교체
//  3. assertBizAdmin 교차검증 추가
// [CROSS-DOMAIN-R5.3A] `[BLOCKER-WORK-PART-DIRECT-MUTATION]` — 사용 중지.
//
//   이 callable은 확정된 약속을 관리자 혼자 덮어썼다. R5.3 READ에서 확인한 것:
//     · 서명 완료(completed) 계약의 workType·wage를 소급 수정했다.
//       서명본 PDF는 그대로라 문서와 레코드가 갈린다.
//     · 출근 기록이 있어도 Application을 바꿨다 — 지난 사실을 다시 썼다.
//     · wdId를 갱신하지 않아 화면은 B, 집계는 A로 갈렸다.
//       (workDetailCounts·syncTOStats는 모두 wdId 기준이다)
//     · target의 FULL/CLOSED를 읽지 않아 마감된 업무로도 옮길 수 있었다.
//     · 시간이 다른 업무로 옮겨도 겹침을 다시 보지 않았다.
//     · PENDING 지원자의 지원 조건을 동의 없이 바꾸고 사후 통보했다.
//
//   업무를 옮기는 일 자체는 필요하다. 다만 그것은 **제안이고 근로자가 수락**해야
//   성립한다 — 초대(INVITED)가 이미 그 모양이다. 그 구조로 옮기기 전까지,
//   이 경로는 아무것도 쓰지 않고 거절한다. 옛 클라이언트가 호출해도 같다.
//   권한 정책(canManageTo)은 그대로 두고 기능만 내린다.
export const callableChangeApplicationWorkType = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    requireAuth(request);
    // 어떤 문서도 읽거나 쓰기 전에 끝낸다 — 부분 실행이 남지 않는다.
    throw new HttpsError(
      "failed-precondition",
      "파트변경은 더 이상 지원되지 않습니다. 지원자에게 '다른 업무 제안'을 보내 " +
      "근로자가 수락하는 방식으로 진행해주세요."
    );
  }
);

/**
 * [R7-PAYROLL-POLICY.4D] 이 사업장에 **적용할 수 있는 근태·급여 기준이
 * 실제로 있는가.**
 *
 *   `srvAttendancePolicyValue` 는 없는 항목을 ALfit 기본값으로 메운다. 그건
 *   계산 경로의 legacy 호환이고(이미 성립한 근무가 멈추지 않게 하는 것),
 *   **새 약속을 만드는 자리의 판정이 될 수 없다.** 메워서 만든 값은 저장된
 *   정책보다 더 완전해서, 근로자가 확인할 수 없었던 숫자가 약속에 들어간다.
 *
 *   그래서 여기서는 **원값만** 본다. 7개가 전부 숫자로 저장돼 있어야 canonical
 *   정책이다. 객체가 없거나 한 항목이라도 비어 있으면 없는 것으로 취급한다 —
 *   부분 정책을 완전한 정책처럼 쓰지 않는다.
 *
 *   서버가 기본값을 **생성하지도** 않는다. 없는 것을 사업장 정책으로 만들면
 *   그 정책의 책임이 누구에게도 귀속되지 않는다.
 *
 * @param {unknown} rules 사업장 `attendanceRules`
 * @return {boolean} 7개가 전부 저장돼 있으면 true
 */
function srvHasCanonicalAttendancePolicy(rules: unknown): boolean {
  if (rules == null || typeof rules !== "object") return false;
  const r = rules as Record<string, unknown>;
  for (const k of ATTENDANCE_POLICY_MATERIAL_FIELDS) {
    if (typeof r[k] !== "number") return false;
  }
  return true;
}

/**
 * [R7-PAYROLL-POLICY.4C] 근로자가 **본 기준**을 식별하는 토큰.
 *
 *   직접 지원에는 race 가 있었다:
 *     근로자가 공고 상세에서 기준 A 를 본다 → 사업장이 B 로 바꾼다 →
 *     근로자가 지원 버튼을 누른다 → 서버가 fresh 로 읽어 **B 를 고정한다.**
 *   확인한 조건과 저장된 조건이 달라진다.
 *
 *   그래서 클라이언트가 "내가 본 기준" 을 토큰으로 함께 보내고, 서버가
 *   commit 시점 canonical 값과 비교한다. 이 토큰은 **stale 탐지 입력**일
 *   뿐이고 저장되는 값의 출처가 아니다 — snapshot 은 언제나 서버가 읽은
 *   사업장 문서에서 만든다.
 *
 *   비교 도메인은 **급여에 영향하는 7개 숫자뿐**이다. 확인 기록·출처·감사
 *   필드가 바뀌었다고 지원이 깨지면, 근로자에게 아무 변화가 없는 일로
 *   재지원을 요구하게 된다.
 *
 *   규칙이 없는 사업장은 `"absent"` 다. 없는 것을 기본값 토큰으로 만들지
 *   않는다 — 모름과 기본값은 다르다.
 *
 * @param {unknown} rules 사업장 `attendanceRules` (없으면 null/undefined)
 * @return {string} 식별 토큰
 */
function srvAttendancePolicyFingerprint(rules: unknown): string {
  if (rules == null || typeof rules !== "object") return "absent";
  const r = rules as Record<string, unknown>;
  return ATTENDANCE_POLICY_MATERIAL_FIELDS
    .map((k) => `${k}=${srvAttendancePolicyValue(r, k)}`)
    .join("|");
}

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  srvTaxIdentityOnboardingBlock,
  srvReadTimestampOrThrow,
  assertBusinessCanAcceptApplications,
  srvHasCanonicalAttendancePolicy,
  srvAttendancePolicyFingerprint,
};
