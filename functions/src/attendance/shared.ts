// attendance/shared.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import * as admin from "firebase-admin";
import {srvLongTermEligibleOnDay} from "../common/application";
import {kstDayStartMs, srvKstDateNum, srvKstWeekdayKo} from "../common/kst";


// ─────────────────────────────────────────────────────────────────────────────
// [5A.1] 관리자 배치 근태 처리 — 날짜/업무 컨텍스트 검증 helper
// callableBatchCheckIn·callableBatchSetNoShow에서 재사용
// FLEX: slotId → tos/{toId}/slots/{slotId}.date (canonical authority, client workDate 신뢰 금지)
// LONG-TERM: callableCheckInAttendance HIGH-CHECKIN-01/02·휴무일 검증과 동일한 canonical 패턴
// ─────────────────────────────────────────────────────────────────────────────
async function _resolveAttendanceWorkContext(
  requestedWorkDateMs: number,
  appData: FirebaseFirestore.DocumentData,
  firestoreDb: FirebaseFirestore.Firestore,
): Promise<{ valid: boolean; reason: string; canonicalWorkDate: Date; canonicalWorkType: string | null;
     snapshotWage: number | undefined; snapshotWageType: string | undefined }> {
  // KST 근무일 비교는 그날 시작 시각(ms)끼리 — 같은 날이면 같은 값.
  const requestedKSTDay = kstDayStartMs(requestedWorkDateMs);
  const _fail = (reason: string) => ({
    valid: false, reason, canonicalWorkDate: new Date(requestedWorkDateMs),
    canonicalWorkType: null, snapshotWage: undefined, snapshotWageType: undefined,
  });

  // [LONGTERM-DATE-ELIGIBILITY] 장기 휴무는 아래 공용 resolver가 본다.
  //   단기는 기간·요일 개념이 없으므로 여기서 그대로 본다.
  if ((appData.type as string) !== "long_term" &&
      Array.isArray(appData.leaveDates)) {
    const isLeave = (appData.leaveDates as admin.firestore.Timestamp[]).some(
      (d) => kstDayStartMs(d.toDate().getTime()) === requestedKSTDay);
    if (isLeave) return _fail("leave_date");
  }

  const appType = appData.type as string | undefined;
  const canonicalWorkType = (appData.selectedWorkType as string | undefined) ?? null;
  const snapshotWage = typeof appData.wage === "number" ? appData.wage : undefined;
  const snapshotWageType = typeof appData.wageType === "string" ? appData.wageType : undefined;

  if (appType === "short") {
    // [5A.1A] FLEX authority: slotId → tos/{toId}/slots/{slotId}.date
    // application.workDate는 클라이언트 제공값이므로 canonical이 아님
    const toId = appData.toId as string | undefined;
    const slotId = appData.slotId as string | undefined;
    if (!toId || !slotId) return _fail("missing_slot_ref");
    const slotSnap = await firestoreDb.collection("tos").doc(toId).collection("slots").doc(slotId).get();
    if (!slotSnap.exists) return _fail("slot_not_found");
    const slotDateTs = slotSnap.data()!.date as admin.firestore.Timestamp | undefined;
    if (!slotDateTs) return _fail("slot_no_date");
    const slotKSTDay = kstDayStartMs(slotDateTs.toMillis());
    if (requestedKSTDay !== slotKSTDay) return _fail("wrong_date_flex");
    // canonicalWorkDate = slot.date (서버 권위 날짜)
    return {valid: true, reason: "ok", canonicalWorkDate: new Date(slotDateTs.toMillis()), canonicalWorkType, snapshotWage, snapshotWageType};
  } else if (appType === "long_term") {
    // [LONGTERM-DATE-ELIGIBILITY] 관리자 배치 경로가 개별 출근보다 느슨하면
    //   그쪽이 우회로가 된다. 같은 지원서·같은 날짜에서 direct와 batch의
    //   날짜 판정은 반드시 같아야 하므로 같은 함수를 쓴다.
    //   이전에는 여기에 종료 상한도 퇴사일도 없었다.
    const ctxDayDate = new Date(requestedWorkDateMs);
    const ctxVerdict = srvLongTermEligibleOnDay(
      appData as Record<string, unknown>,
      srvKstDateNum(ctxDayDate),
      srvKstWeekdayKo(ctxDayDate)
    );
    if (!ctxVerdict.eligible) {
      const CTX_REASON: Record<string, string> = {
        BEFORE_START: "before_contract_start",
        AFTER_RESIGN: "after_resign_date",
        AFTER_END: "after_contract_end",
        NO_END: "no_contract_end",
        LEAVE: "leave_date",
        NON_WORKDAY: "not_work_day",
      };
      return _fail(CTX_REASON[ctxVerdict.reason] ?? "not_work_day");
    }
  }
  // valid (long_term or unknown type fallback)
  return {valid: true, reason: "ok", canonicalWorkDate: new Date(requestedWorkDateMs), canonicalWorkType, snapshotWage, snapshotWageType};
}

// ─── 반올림 헬퍼 (B1-FIX 공용) ───────────────────────────────────────────────
// Dart attendance_rounding_helper.dart 의 로직을 TypeScript로 재구현.
// Dart `~/` 연산자 = zero-truncation → TypeScript Math.trunc() 로 대응.
// Math.floor() 사용 시 음수 오프셋에서 반대 방향으로 반올림되므로 반드시 Math.trunc() 사용.

interface AttendanceRulesData {
  earlyWindow?: number;      // 조출 인정 구간(분), default: 30
  earlyArrivalUnit?: number; // 조출 반올림 단위, default: 30
  lateGrace?: number;        // 지각 유예(분), default: 5
  lateUnit?: number;         // 지각 반올림 단위, default: 30
  lateWindow?: number;       // 연장 인정 구간(분), default: 30
  overtimeUnit?: number;     // 연장 반올림 단위, default: 10
  earlyLeaveUnit?: number;   // 조퇴 반올림 단위, default: 30
}

/**
 * [R7-PAYROLL-POLICY.3] 이 근무에 적용할 근태 규칙 — **확정 시 약속이 우선**.
 *
 *   snapshot 이 있으면 그것을 쓴다. 없으면(확정 이전에 만들어진 근무)
 *   기존 동작대로 live 사업장 규칙으로 떨어진다 — 그건 **legacy 호환이고
 *   정책이 아니다.** 신규 확정 근무는 항상 snapshot 을 갖는다.
 *
 * @param {FirebaseFirestore.DocumentData | undefined} appData 지원서 문서
 * @param {FirebaseFirestore.DocumentData | undefined} bizData 사업장 문서
 * @return {AttendanceRulesData} 적용할 규칙
 */
function srvEffectiveAttendanceRules(
  appData: FirebaseFirestore.DocumentData | undefined,
  bizData: FirebaseFirestore.DocumentData | undefined
): AttendanceRulesData {
  const snap = appData?.["attendancePolicySnapshot"];
  if (snap != null && typeof snap === "object") {
    return snap as AttendanceRulesData;
  }
  // legacy fallback — snapshot 이 없는 과거 근무만 여기로 온다.
  return (bizData?.["attendanceRules"] ?? {}) as AttendanceRulesData;
}

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  _resolveAttendanceWorkContext,
  AttendanceRulesData,
  srvEffectiveAttendanceRules,
};
