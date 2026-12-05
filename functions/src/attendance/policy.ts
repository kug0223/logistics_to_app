// attendance/policy.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {HttpsError} from "firebase-functions/v2/https";
import * as admin from "firebase-admin";
import {
  ATTENDANCE_POLICY_MATERIAL_FIELDS,
  POLICY_ACTOR_BUSINESS_ADMIN,
  srvAttendancePolicyValue,
} from "../common/attendance";
import {srvAssertBusinessPolicyActor, requireAuth} from "../common/guard";
import {postingNotReadyMessage} from "../common/business";
import {onCall} from "../common/callable";
import {db} from "../common/firebase";

// ── callableConfirmAttendancePolicy ──────────────────────
//
// [R7-PAYROLL-POLICY.4] 사업장이 근태·급여 처리 기준을 **자기 기준으로
// 확인했다**는 증거를 남긴다.
//
//   왜 CF 인가: 이 기록은 "이 정책을 정한 책임이 누구에게 있는가" 의 근거다.
//   클라이언트가 직접 쓰면 actor 와 시각을 임의로 적을 수 있고, 값을 바꾼
//   뒤에도 과거 확인을 그대로 남겨 둘 수 있다. 그래서 확인 기록은
//   `attendancePolicyConfirmation` 하나로 모으고 CF 만 쓴다
//   (firestore.rules 에서 클라이언트 쓰기 차단).
//
//   **확인한 7개 숫자를 함께 적는다.** 그래서 나중에 값이 바뀌면 기록이
//   저절로 낡아 미확인으로 떨어진다 — 별도 revision 시스템 없이
//   "변경마다 새 확인" 을 보장한다.
//
//   `policySource` 는 **건드리지 않는다.** 기본값을 그대로 확인한 것을
//   `admin_selected` 로 바꾸면 출처를 위조하는 것이다.
//   `alfit_default` + 확인 기록 = "ALfit 기본값을 사업장이 확인하여 채택" 이고,
//   `legacy` + 확인 기록 = "과거 값을 지금 시점부터 확인했다" 다.
//
// Input:  { businessId: string }
// Output: { confirmed: true, policySource: string }
export const callableConfirmAttendancePolicy = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {businessId} = request.data as {businessId?: string};
    if (!businessId || typeof businessId !== "string" ||
        businessId.length > 100) {
      throw new HttpsError("invalid-argument", "businessId가 필요합니다.");
    }

    const [callerSnap, bizSnap] = await Promise.all([
      db.collection("users").doc(callerUid).get(),
      db.collection("businesses").doc(businessId).get(),
    ]);
    if (!bizSnap.exists) {
      throw new HttpsError("not-found", "사업장을 찾을 수 없습니다.");
    }
    const bizData = bizSnap.data()!;
    const callerRole = callerSnap.data()?.role as string | undefined;
    // [R7-PAYROLL-POLICY.4B] 사업장 측 행위자만 — 지원서 확인 writer 와
    //   **같은 helper** 를 쓴다. 두 writer 가 다른 경계를 가지면 "사업장이
    //   확인했다" 는 말의 뜻이 두 가지가 된다.
    srvAssertBusinessPolicyActor(callerUid, callerRole, bizData);

    // [§28 Option A] 기준이 없으면 **서버가 기본값을 만들어 주지 않는다.**
    //   없는 것을 사업장 정책처럼 생성하면 ownership 증거가 다시 무너진다.
    const raw = bizData["attendanceRules"];
    if (raw == null || typeof raw !== "object") {
      throw new HttpsError(
        "failed-precondition",
        "POSTING_NOT_READY:NO_ATTENDANCE_POLICY " +
          postingNotReadyMessage("NO_ATTENDANCE_POLICY"),
        {reason: "NO_ATTENDANCE_POLICY"}
      );
    }
    const r = raw as Record<string, unknown>;

    const confirmation: Record<string, unknown> = {
      confirmedAt: admin.firestore.FieldValue.serverTimestamp(),
      confirmedBy: callerUid,
      // [R7-PAYROLL-POLICY.4B] 위 `srvAssertBusinessPolicyActor` 가 검증한
      //   사실을 기록에 남긴다 — 문서만 보고도 사업장 측 확인임을 알 수 있다.
      actorRole: POLICY_ACTOR_BUSINESS_ADMIN,
    };
    // 지금 저장된 값을 **그대로** 적는다. 클라이언트가 보낸 값을 쓰지 않는다 —
    //   표시한 값과 저장된 값이 다르면 확인 기록이 거짓이 된다.
    for (const k of ATTENDANCE_POLICY_MATERIAL_FIELDS) {
      confirmation[k] = srvAttendancePolicyValue(r, k);
    }

    await bizSnap.ref.update({attendancePolicyConfirmation: confirmation});

    return {
      confirmed: true,
      policySource: typeof r["policySource"] === "string" ?
        r["policySource"] : "legacy",
    };
  }
);
