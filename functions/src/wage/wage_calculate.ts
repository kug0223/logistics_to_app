// wage/wage_calculate.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-04 S2-분할 · wage/wage_confirm.ts 에서 나눔).
import {onDocumentWritten} from "firebase-functions/v2/firestore";
import {HttpsError} from "firebase-functions/v2/https";
import * as admin from "firebase-admin";
import {srvIsLongTermApplication} from "../common/application";
import {onCall} from "../common/callable";
import {srvEventDocRef} from "../common/errors";
import {db} from "../common/firebase";
import {
  srvAlreadyNoShowPenalizedForDay,
  srvLedgerKey,
  srvLedgerUserUpdates,
  srvNsLedgerForWrite,
  srvNsRecordLedgerPending,
} from "../common/noshow";
import type {NsLedgerEntry} from "../common/noshow";
import {_sendReviewRequestNotification, srvPersistNotificationWithId} from "../common/notify";
import {srvAssertPayScheduleValid} from "../common/payroll";
import {srvMinutesBetween, srvNoShowDayKey, srvParseTime, srvWorkDateParts, parseKstMonthKey, parseKstDayKey, kstMonthRangeMs} from "../common/kst";
import {
  SRV_CARRY_DELTA_FIELD,
  srvApplyCarryAndCap,
  srvDailyDeductionCap,
  srvFourInsuranceAppliesThisMonth,
} from "./deduction_carry";
import {requireAuth} from "../common/guard";
import {srvAssertBreakBreakdown, srvAssertBreakWithinPresence} from "./break_validation";
import {
  srvWageCallerAuthorization,
  srvResolvePromisedPaySchedule,
  srvResolveEffectivePaySchedule,
  srvResolvePromisedCompensation,
  srvGetMinimumWage,
} from "./wage_confirm";

// ═══════════════════════════════════════════════════════════
// 🏢 내 사업장 목록 조회 (adminIds arrayContains — list 권한 불필요)
// ═══════════════════════════════════════════════════════════

// [5A.2B] ruleArrayToMap 제거 — trustScore 규칙 시스템 폐기로 불필요

// ═══════════════════════════════════════════════════════════
// 📊 attendance 문서 변경 → totalWorkDays + TrustScore 서버 자동 처리
//
// 설계 원칙:
//   - confirmed 전환(비노쇼): totalWorkDays +1, trustScore work_complete 적용
//   - confirmed → calculated 복귀: totalWorkDays -1, trustScore 롤백
//   - transferred는 취소 불가 경로 — decrement 제외
//   - status=NO_SHOW 신규: noShowCount +1, trustScore noshow 패널티
//   - status=NO_SHOW 해제: noShowCount -1, trustScore 패널티 복원
//   - 멱등성: before/after 비교로 실제 전환 시에만 처리
// ═══════════════════════════════════════════════════════════
export const onAttendanceWageStatusChanged = onDocumentWritten(
  {document: "attendance/{attendanceId}", region: "asia-northeast3", retry: true, maxInstances: 20},
  async (event) => {
    // [멱등성 수정] CF at-least-once 재시도로 totalWorkDays/trustScore/noShowCount 이중 증감 방지
    // [BUG-FIX-IDEMPOTENCY] onAttendanceWageChanged(급여집계)와 동일 event.id를 공유하므로
    // "trust_" prefix로 네임스페이스 분리 — 두 트리거가 서로의 processedRef를 오염하지 않도록
    const eventId = event.id;
    const processedRef = db.collection("_processedWageEvents").doc(`trust_${eventId}`);

    const before = event.data?.before?.data();
    const after = event.data?.after?.data();

    if (!after) return null; // 삭제 이벤트 무시

    const beforeWageStatus = before?.wageStatus as string | undefined;
    const afterWageStatus = after.wageStatus as string | undefined;
    const beforeStatus = before?.status as string | undefined;
    const afterStatus = after.status as string | undefined;
    const userId = after.userId as string | undefined;
    const businessId = (after.businessId ?? before?.businessId) as string | undefined;

    if (!userId || !businessId) return null;

    const userRef = db.collection("users").doc(userId);

    // ─── 1. wageStatus 변경 처리 (노쇼 문서 제외) ────────────
    // 노쇼 문서는 wageStatus=confirmed이어도 실제 근무 완료가 아님 — 별도 처리
    // [BUG-FIX] 상태값 수정: "wageConfirmed"→"confirmed", "wageTransferred"→"transferred"
    //   Dart AttendanceModel.wageConfirmed='confirmed', wageTransferred='transferred'
    // absent 상태(processAutoAbsent 처리)는 실제 근무 완료가 아님 — NO_SHOW와 동일하게 제외
    const isNoshowDoc = afterStatus === "NO_SHOW" || beforeStatus === "NO_SHOW"
      || afterStatus === "absent" || beforeStatus === "absent";
    const wageConfirmedOn = !isNoshowDoc &&
      afterWageStatus === "confirmed" &&
      beforeWageStatus !== "confirmed";
    const wageConfirmedOff = !isNoshowDoc &&
      beforeWageStatus === "confirmed" &&
      afterWageStatus !== "confirmed" &&
      afterWageStatus !== "transferred";

    if (wageConfirmedOn || wageConfirmedOff) {
      const workDayDelta = wageConfirmedOn ? 1 : -1;
      // 성능: attendance 문서에 이미 저장된 값 사용 — 추가 Firestore 읽기 없음
      // [FIX-WORKHOURS] callableCalculateAndConfirmWage는 attendance.workHours(최상위)를 기록하지 않으므로
      //   wageDetail.workMinutes / 60 을 fallback으로 사용한다.
      //   callableBatchCheckOut 경유 시 workHours 존재 → 우선 사용.
      // [AUD-1 A8] 저장값이 숫자(유한 · 0–24)가 아니면 쓰지 않는다 — 문자열 "100000" 이 Math.round 로 누적되던 경로.
      const rawWorkHoursU = after.workHours as unknown;
      const rawWorkHours = typeof rawWorkHoursU === "number" && Number.isFinite(rawWorkHoursU) &&
        rawWorkHoursU >= 0 && rawWorkHoursU <= 24 ? rawWorkHoursU : null;
      const wdWorkMinutesU = (after.wageDetail as Record<string, unknown> | undefined)?.workMinutes as unknown;
      const wdWorkMinutes = typeof wdWorkMinutesU === "number" && Number.isFinite(wdWorkMinutesU) &&
        wdWorkMinutesU >= 0 && wdWorkMinutesU <= 1440 ? wdWorkMinutesU : null;
      const workHours = rawWorkHours != null
        ? Math.round(rawWorkHours)
        : (wdWorkMinutes != null ? Math.round(wdWorkMinutes / 60) : 0);
      const workType = ((after.workType as string | undefined) ?? '').trim();
      const hoursDelta = wageConfirmedOn ? workHours : -workHours;

      await db.runTransaction(async (tx) => {
        // 멱등성 체크 — 이미 처리된 이벤트 스킵
        const processedSnap = await tx.get(processedRef);
        if (processedSnap.exists) {
          console.log(`ℹ️ [wageStatusChanged] 중복 이벤트 스킵: ${eventId}`);
          return;
        }
        // workTypeStats: 업무 유형별 완료 횟수 누적 (동적 맵 필드)
        const workTypeUpdate: Record<string, admin.firestore.FieldValue> = {};
        if (workType) {
          workTypeUpdate[`workTypeStats.${workType}`] = admin.firestore.FieldValue.increment(workDayDelta);
        }
        tx.update(userRef, {
          totalWorkDays: admin.firestore.FieldValue.increment(workDayDelta),
          totalWorkHours: admin.firestore.FieldValue.increment(hoursDelta),
          ...workTypeUpdate,
        });
        tx.set(processedRef, {processedAt: admin.firestore.FieldValue.serverTimestamp()});
      });
      return null;
    }

    // ─── 2. status 노쇼 변경 처리 ────────────────────────────
    // [NS-RECONCILE] 장기 근무 노쇼는 onAttendanceNoShowReconcile(현재 값 판정·재시도)이 맡는다 — 여기서는 단기 전이만 처리한다.
    if ((afterStatus === "NO_SHOW" || beforeStatus === "NO_SHOW") &&
        await srvNsIsLongTermAppId((after.applicationId ?? before?.applicationId) as string | undefined)) {
      return null;
    }
    const noshowOn = afterStatus === "NO_SHOW" && beforeStatus !== "NO_SHOW";
    const noshowOff = beforeStatus === "NO_SHOW" && afterStatus !== "NO_SHOW";

    if (noshowOn || noshowOff) {
      const nsEventAtMs = srvNsEventWriteMs(event); // [NS-TRIGGER-RETRY]
      try {
      await db.runTransaction(async (tx) => {
        // 멱등성 체크 — 이미 처리된 이벤트 스킵
        const processedSnap = await tx.get(processedRef);
        if (processedSnap.exists) {
          console.log(`ℹ️ [wageStatusChanged-noshow] 중복 이벤트 스킵: ${eventId}`);
          return;
        }
        const userSnap = await tx.get(userRef);
        if (!userSnap.exists) return;
        const userData = userSnap.data()!;
        // [NS-TRIGGER-RETRY] 재전달은 지금 근태로 판정한다 — 그 사이 취소·정정·재부과가 있었으면 그 결정이 이긴다.
        //   현재 근태·사용자(reset 근거)·원장을 이 TX 에서 읽고 쓴다 — 판정과 쓰기 사이의 취소·reset 은 TX 충돌로 직렬화된다.
        const nsCurRef = event.data?.after?.ref;
        const nsCur = nsCurRef ? await tx.get(nsCurRef) : null;
        const nsCurData = nsCur && nsCur.exists ? nsCur.data()! : null;
        const nsCurNoShow = !!nsCurData && nsCurData.status === "NO_SHOW" && nsCurData.applicationId === after?.applicationId &&
          srvNoShowDayKey(nsCurData.workDate as admin.firestore.Timestamp | undefined) === srvNoShowDayKey(after?.workDate as admin.firestore.Timestamp | undefined);
        if (noshowOn ? !nsCurNoShow : nsCurNoShow) {
          console.log("ℹ️ [wageStatusChanged-noshow] 지금 근태와 다른 이벤트 — 반영 안 함 att=" + (event.params?.attendanceId ?? "-") + " on=" + noshowOn + " cur=" + (nsCurData?.status ?? "(없음)"));
          tx.set(processedRef, {processedAt: admin.firestore.FieldValue.serverTimestamp()});
          return;
        }
        // reset 이전에 일어난 사건이 reset 뒤에 도착 — reset 결정을 지킨다(restrictionReleasedAt writer = callableResetPenalty 하나)
        const nsResetMs = (userData.restrictionReleasedAt as admin.firestore.Timestamp | undefined)?.toMillis?.();
        if (noshowOn && nsResetMs != null && nsEventAtMs <= nsResetMs) {
          console.log("ℹ️ [wageStatusChanged-noshow] reset 이전 사건 — 반영 안 함 att=" + (event.params?.attendanceId ?? "-"));
          tx.set(processedRef, {processedAt: admin.firestore.FieldValue.serverTimestamp()});
          return;
        }

        // [NOSHOW-ONCE-PER-DAY] 멱등 키 = 지원서 + KST 근무일. noshowOn/off 양쪽에서 쓴다.
        const nsPenaltyAppId = after?.applicationId as string | undefined;
        const nsPenaltyAppRef = nsPenaltyAppId ? db.collection("applications").doc(nsPenaltyAppId) : null;
        const nsPenaltyDayKey = srvNoShowDayKey(after?.workDate as admin.firestore.Timestamp | undefined);

        // [NOSHOW-OWNER] 그 근무일 벌점의 '현재 소유자'를 명시 기록한다(serverTs 동치 가정 제거).
        //   noShowPenaltyDays.{day}   = 멱등 마커(ts; noShowDates 엔트리와 같은 값) — 이중부과 방지.
        //   noShowPenaltyDayOwner.{day} = {k:'trigger'|'cancel'|'apply', att?:attendanceId} — 누가 1회 벌점을 소유하는지.
        //   noshowOff 는 '이 attendance 가 trigger 소유자로 기록돼 있을 때'만 되돌린다(타임스탬프 비교 없음).
        // [N2 · D296-FCM-01] 벌점 소유자 키는 본문 ref 의 근태 id — params 는 비 ASCII id 에서 달라져 소유자 대조가 어긋난다.
        //   이 trigger 는 after 가 있는 이벤트만 온다(삭제는 위에서 return).
        const nsAttendanceId = srvEventDocRef([event.data?.after, event.data?.before],
          `attendance/${event.params.attendanceId}`, "노쇼 벌점", event.params?.attendanceId).id;
        let userUpdates: Record<string, unknown> | null = null;
        const attRef2 = event.data?.after?.ref;

        const nsLedgerKey = (nsPenaltyAppId && nsPenaltyDayKey) ? srvLedgerKey(nsPenaltyAppId, nsPenaltyDayKey) : null;
        // [NS-LEDGER-MIGRATION] 쓰기 전 이관·흡수 — 불명확하면 원장을 바꾸지 않고 보류 기록
        const nsMig = await srvNsLedgerForWrite(tx, userId, userData);
        if (!nsMig.ok) {
          srvNsRecordLedgerPending(tx, userId, nsMig.reason ?? "UNKNOWN", {cause: noshowOn ? "trigger-on" : "trigger-off", applicationId: nsPenaltyAppId ?? null, day: nsPenaltyDayKey ?? null, attendanceId: nsAttendanceId ?? null});
          tx.set(processedRef, {processedAt: admin.firestore.FieldValue.serverTimestamp()});
          return;
        }
        const curLedger = nsMig.ledger;
        if (noshowOn && nsLedgerKey && curLedger[nsLedgerKey]) {
          console.log("ℹ️ [wageStatusChanged-noshow] 이미 원장에 있는 사건 — 스킵 key=" + nsLedgerKey);
          tx.set(processedRef, {processedAt: admin.firestore.FieldValue.serverTimestamp()});
          return;
        }

        if (noshowOn) {
          if (nsPenaltyAppRef) {
            const appSnap = await tx.get(nsPenaltyAppRef);
            if (srvAlreadyNoShowPenalizedForDay(appSnap.data(), nsPenaltyDayKey)) {
              console.log("ℹ️ [wageStatusChanged-noshow] 이미 벌점 처리된 근무일 — 스킵 appId=" + nsPenaltyAppId + " day=" + nsPenaltyDayKey);
              tx.set(processedRef, {processedAt: admin.firestore.FieldValue.serverTimestamp()});
              return;
            }
          }
          // [NS-LEDGER] 원장에 (지원서·근무일) 고유 엔트리 추가 → count·recent·dates·자동제한을 원장에서 파생.
          const nowTs2 = admin.firestore.Timestamp.fromMillis(nsEventAtMs); // [NS-TRIGGER-RETRY] 처리 시각이 아니라 근태 쓰기 시각
          const entry: NsLedgerEntry = {at: nowTs2, source: "trigger", day: nsPenaltyDayKey ?? undefined, applicationId: nsPenaltyAppId};
          const newLedger: Record<string, NsLedgerEntry> = nsLedgerKey ? {...curLedger, [nsLedgerKey]: entry} : curLedger;
          userUpdates = srvLedgerUserUpdates(userData, newLedger, "add-at-event");
          if (nsLedgerKey) userUpdates["noShowPenaltyLedger." + nsLedgerKey] = entry;
          // attendance 표시(레거시 호환) + 멱등 마커 + 명시 소유자(trigger, attId).
          if (attRef2) {
            tx.update(attRef2, {noShowPenaltyTimestamp: nowTs2});
          }
          if (nsPenaltyAppRef && nsPenaltyDayKey) {
            tx.update(nsPenaltyAppRef, {
              ["noShowPenaltyDays." + nsPenaltyDayKey]: nowTs2,
              ["noShowPenaltyDayOwner." + nsPenaltyDayKey]: {k: "trigger", att: nsAttendanceId ?? null},
            });
          }
        } else {
          // ── noshowOff: '이 attendance 가 그 날짜 벌점의 trigger 소유자'일 때만 되돌린다(소유 기록 기준) ──
          let ownsByRecord = false;
          if (nsPenaltyAppRef && nsPenaltyDayKey && nsAttendanceId) {
            const offAppSnap = await tx.get(nsPenaltyAppRef);
            const owner = (offAppSnap.data()?.["noShowPenaltyDayOwner"] as Record<string, {k?: string; att?: string}> | undefined)?.[nsPenaltyDayKey];
            if (owner && owner.k === "trigger" && owner.att === nsAttendanceId) ownsByRecord = true;
            // 이관된 구 트리거 벌점은 지원서 소유 기록 대신 원장 항목의 출처(att)로 소유를 안다
            if (!owner && nsLedgerKey && curLedger[nsLedgerKey]?.source === "trigger" && curLedger[nsLedgerKey]?.att === nsAttendanceId) ownsByRecord = true;
          }
          if (!ownsByRecord) {
            console.log("ℹ️ [wageStatusChanged-noshow] 되돌림 skip — 이 근무가 trigger 소유자로 기록되지 않음 appId=" + nsPenaltyAppId + " day=" + nsPenaltyDayKey);
            tx.set(processedRef, {processedAt: admin.firestore.FieldValue.serverTimestamp()});
            return;
          }
          // [NS-LEDGER] 원장에서 그 (지원서·근무일) 엔트리 삭제 → count·recent·dates 파생. 자동 제한은 출처 기준(자동만 해제, 수동·영구 보존).
          const newLedger: Record<string, NsLedgerEntry> = {...curLedger};
          if (nsLedgerKey) delete newLedger[nsLedgerKey];
          userUpdates = srvLedgerUserUpdates(userData, newLedger, "remove");
          if (nsLedgerKey) userUpdates["noShowPenaltyLedger." + nsLedgerKey] = admin.firestore.FieldValue.delete();
          // 멱등 마커 + 소유자 기록 제거 + attendance 표시 해제.
          tx.update(nsPenaltyAppRef!, {
            ["noShowPenaltyDays." + nsPenaltyDayKey]: admin.firestore.FieldValue.delete(),
            ["noShowPenaltyDayOwner." + nsPenaltyDayKey]: admin.firestore.FieldValue.delete(),
          });
          if (attRef2) {
            tx.update(attRef2, {noShowPenaltyTimestamp: admin.firestore.FieldValue.delete()});
          }
        }

        if (userUpdates) {
          tx.update(userRef, userUpdates);
        }
        tx.set(processedRef, {processedAt: admin.firestore.FieldValue.serverTimestamp()});
      });
      } catch (e) {
        if (!srvNsTerminalError(e)) throw e; // [NS-TRIGGER-RETRY] 그 밖의 오류는 같은 이벤트로 다시 온다(플랫폼 재시도 창 안)
        const ec = (e as {code?: unknown})?.code;
        console.error(`[NS-TRIGGER][LEDGER-NOT-APPLIED] 원장 미반영 — 재시도 안 함 사유=terminal code=${String(ec)} ` +
          `att=${event.params?.attendanceId ?? "-"} app=${after?.applicationId ?? "-"} on=${noshowOn}`);
        return null;
      }
    }

    return null;
  },
);

// ─── 최근 90일 노쇼 제한 헬퍼 ─────────────────────────────
// 정책: 최근 90일 3회 이상 → 새 노쇼 발생 시마다 1일 지원 제한
// 1~2회: 신뢰도 감점만, 이용 제한 없음
// 운영자는 callableResetPenalty 로 수동 해제 가능
// [SERVER-MERGE-1 2026-11-25] DEV 10-23 노쇼 원장 전환(CUTOVER) 묶음(lib 23176cb1 · TS core-invite-wd-20261026/retry15/base
//   + retry16(NS-TRIGGER-RETRY, DEV onAttendanceWageStatusChanged 169af5a7) + .78 MIG + .57 RST)의 helper·export 를 A 로 옮겼다.
//   A 에 이미 있는 helper(srvKstDateKey·srvNoShowDayKey·srvAlreadyNoShowPenalizedForDay·srvLongTermEligibleOnDay(commitment_dates)·
//   srvExitDecisionCycle/LogInTx)는 A 판을 쓴다. 원장 기본 helper(srvLedgerKey·NsLedgerEntry·srvDeriveFromLedger·srvLedgerUserUpdates)는 배포판으로 교체.
// [NS-TRIGGER-RETRY 2026-10-27] 원장 트리거 재시도 — 재시도해도 같은 결과인 입력·상태 오류만 종료한다.
//   INVALID_ARGUMENT(잘못된 쓰기 값) · NOT_FOUND(쓸 대상 문서 없음) · OUT_OF_RANGE. 그 밖(코드 없음·인프라·권한·색인·알 수 없는 예외)은 다시 던진다.
const SRV_NS_TERMINAL_CODES = new Set<unknown>([3, 5, 11, "invalid-argument", "not-found", "out-of-range"]);
function srvNsTerminalError(e: unknown): boolean {
  return SRV_NS_TERMINAL_CODES.has((e as {code?: unknown})?.code);
}
// 사건 시각 = 그 근태 쓰기가 커밋된 시각(after.updateTime). 재전달이 늦어도 같은 값이다. 없으면 event.time, 그것도 없으면 지금.
function srvNsEventWriteMs(event: {time?: string; data?: {after?: {updateTime?: admin.firestore.Timestamp}}}): number {
  const now = Date.now();
  const ut = event.data?.after?.updateTime;
  let ms = ut && typeof ut.toMillis === "function" ? ut.toMillis() : NaN;
  if (!Number.isFinite(ms)) ms = event.time ? Date.parse(event.time) : NaN;
  return Number.isFinite(ms) && ms <= now ? ms : now;
}
// 기존 트리거가 장기 노쇼를 건너뛸지 — 장기는 위 판정 트리거가 맡는다.
async function srvNsIsLongTermAppId(applicationId: string | undefined): Promise<boolean> {
  if (!applicationId) return false;
  const s = await db.collection("applications").doc(applicationId).get();
  return s.exists && srvIsLongTermApplication(s.data()!);
}

// ── callableConfirmWage ──────────────────────────────────────
// [Phase 1] 급여 확정 (pending → calculated) CF 경유 처리
// 클라이언트에서 계산된 wageDetail을 받아 서버에서 검증 후 원자적 저장.
// 직접 Firestore write 대비 강점:
//   - 권한·상태를 서버에서 재검증 (조작 불가)
//   - calculatedAt/calculatedBy 서버 타임스탬프 강제 주입
//   - 음수 금액 차단
// Input:  { attendanceId, wageDetailMap, yearMonth, effectiveNetWage }
// Output: { success: true }
// ═══════════════════════════════════════════════════════════
export const callableConfirmWage = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (_request) => {
    // SEC-70: callableCalculateAndConfirmWage로 대체된 레거시 함수 비활성화
    // wageDetailMap 클라이언트 신뢰 설계 위험 제거 및 불필요한 attack surface 차단
    throw new HttpsError(
      "permission-denied",
      "이 함수는 더 이상 사용되지 않습니다. callableCalculateAndConfirmWage를 사용하세요."
    );
  },
);
const SRV_OVERTIME_RATE = 1.5;
const SRV_NIGHT_RATE = 0.5;
const SRV_STANDARD_WORK_MINUTES = 480;

interface SrvInsuranceRates {
  nationalPensionRate: number;
  healthInsuranceRate: number;
  ltcInsuranceRate: number;
  employmentInsuranceRate: number;
  dailyWageExemption: number;
  dailyWorkerTaxRate: number;
  localIncomeTaxRate: number;
  businessIncomeRate: number;
  businessIncomeLocalRate: number;
}
// [특이사항] 연도별 법정 보험료율 — 매년 1월 정부고시 후 Firestore 또는 여기에 업데이트 필요
// 우선순위: Firestore settings/wage_config.insuranceRates[year] > 연도별 상수 > 최신 연도 폴백
// srvGetMinimumWage()와 동일한 3단계 우선순위 패턴 적용
const SRV_INSURANCE_RATES_BY_YEAR: Record<number, SrvInsuranceRates> = {
  2025: {
    nationalPensionRate: 4.5, healthInsuranceRate: 3.545, ltcInsuranceRate: 12.95,
    employmentInsuranceRate: 0.9, dailyWageExemption: 150000, dailyWorkerTaxRate: 2.7,
    localIncomeTaxRate: 10.0, businessIncomeRate: 3.0, businessIncomeLocalRate: 0.3,
  },
  // [12-05 급여·세금 전수] 2026 고시값 — 국민연금 9.5%(근로자 4.75%) · 건강보험 7.19%(근로자 3.595%)
  //   · 장기요양 = 건강보험료 × 13.14%(소득 대비 0.9448%) · 고용보험 근로자 0.9%(동결).
  //   이전에는 '미확정 · 2025년 값 임시'로 남아 있었고 DEV settings/wage_config 에 insuranceRates 가 없어
  //   2026 확정 급여가 2025 요율로 공제됐다(앱 미리보기 = 2026 요율과 불일치).
  //   앱 표(lib/models/core/insurance_rate_model.dart)와 연도별 동일 — test/insurance_rate_parity_guard_test.dart.
  2026: {
    nationalPensionRate: 4.75, healthInsuranceRate: 3.595, ltcInsuranceRate: 13.14,
    employmentInsuranceRate: 0.9, dailyWageExemption: 150000, dailyWorkerTaxRate: 2.7,
    localIncomeTaxRate: 10.0, businessIncomeRate: 3.0, businessIncomeLocalRate: 0.3,
  },
  // [12-06 대표 지시] 2027 고시값 — 국민연금 10%(근로자 5.0% · 2025 개정 국민연금법 매년 +0.5%p)
  //   · 건강보험 7.19% 동결(근로자 3.595% · 2026-09-08 제15차 건강보험정책심의위원회)
  //   · 장기요양 = 건강보험료 × 13.90%(소득 대비 0.9994% · 2026-10-30 제5차 장기요양위원회 · 보건복지부 보도자료)
  //   · 고용보험 근로자 0.9% — 실업급여 1.8%→2.0%(근로자 1.0%) 안은 시행령 공포 전이라 반영하지 않음(공포되면 이 값과 앱 표를 함께 바꾼다)
  //   · 일용 비과세 1일 15만 원(소득세법 제47조 ②) · 세율 2.7%(6% × 45%) 변경 없음.
  2027: {
    nationalPensionRate: 5.0, healthInsuranceRate: 3.595, ltcInsuranceRate: 13.90,
    employmentInsuranceRate: 0.9, dailyWageExemption: 150000, dailyWorkerTaxRate: 2.7,
    localIncomeTaxRate: 10.0, businessIncomeRate: 3.0, businessIncomeLocalRate: 0.3,
  },
};

interface SrvWageResult {
  wageType: string; baseWage: number; scheduledMinutes: number; actualMinutes: number;
  breakMinutes: number; workMinutes: number; overtimeMinutes: number;
  earlyArrivalMinutes: number; nightMinutes: number; baseAmount: number;
  overtimeAmount: number; earlyArrivalAmount: number; nightAmount: number;
  additionalAmount: number; totalAmount: number; nightAllowanceApplied: boolean;
  appliedMinimumWage: number; appliedSupplementWage: number;
  taxDeductionType: string; nationalPensionDeduction: number;
  healthInsuranceDeduction: number; ltcInsuranceDeduction: number;
  employmentInsuranceDeduction: number; incomeTaxDeduction: number;
  retroactiveDeduction: number; netWage: number;
  // Phase 6: canonical extra-work breakdown
  contractExcessMinutes: number; premiumOvertimeMinutes: number;
}

function srvNightMinutes(start: string, end: string): number {
  const s = srvParseTime(start); const e0 = srvParseTime(end);
  if (s === null || e0 === null) return 0;
  let e = e0; if (e < s) e += 1440;
  const ov = (a: number, b: number) => Math.max(0, Math.min(e, b) - Math.max(s, a));
  return ov(0, 360) + ov(1320, 1440) + ov(1440, 1800);
}

/**
 * [PARITY1 G3-b] 실제 출근 위치(예정 시작 = 0 · 음수 조출 · 양수 지각).
 *   자정 귀속 규칙(WAGE-L1): 차이가 12시간을 넘으면 가까운 날로.
 *   조출 쪽은 이전 식(earlyRawDiff < -720 → +1440)과 같은 값.
 *   지각 쪽(예정 23:00 · 실제 01:00)도 같은 규칙 → 2시간 지각.
 *   앱 WageCalculator._actualStartOffset 과 같은 식. 파싱 실패 = 0분.
 * @param {string} scheduledStart 'HH:MM'
 * @param {string} actualStart 'HH:MM'
 * @return {number} -720..720 분
 */
function srvActualStartOffset(
  scheduledStart: string, actualStart: string
): number {
  const s = srvParseTime(scheduledStart) ?? 0;
  const a = srvParseTime(actualStart) ?? 0;
  let d = a - s;
  if (d > 720) d -= 1440;
  else if (d < -720) d += 1440;
  return d;
}

/**
 * [PARITY1 G3-b] 절대 분 구간 [a, b) 의 22–06시 야간분(a ≥ b 면 0).
 *   일반 srvNightMinutes(시각 문자열)는 그대로 — 같은 축 구간에만 쓴다.
 * @param {number} a 시작(분 · 음수 허용)
 * @param {number} b 끝(분)
 * @return {number} 야간 분
 */
function srvNightMinutesInSpan(a: number, b: number): number {
  if (!(b > a)) return 0;
  let total = 0;
  for (let d = Math.floor(a / 1440) - 1; d * 1440 < b; d++) {
    const o = d * 1440;
    total += Math.max(0, Math.min(b, o + 360) - Math.max(a, o));
    total += Math.max(0, Math.min(b, o + 1440) - Math.max(a, o + 1320));
  }
  return total;
}

// [12-05 연도별 기준값 · 공용 장치 하나] 그 근무 연도(KST)의 요율만 쓴다 — 설정(settings/wage_config.insuranceRates[연도])
//   > 내장 표[연도]. 둘 다 없거나 설정 값이 숫자가 아니면(내장으로 채울 수도 없으면) null.
//   이전: 없는 연도는 **가장 최근 연도 표로 조용히** 계산했다(2026 이 2025 값으로 확정된 원인과 같은 꼴 · 2027 1월도 그랬을 것).
const SRV_RATE_KEYS: Array<keyof SrvInsuranceRates> = [
  "nationalPensionRate", "healthInsuranceRate", "ltcInsuranceRate", "employmentInsuranceRate",
  "dailyWageExemption", "dailyWorkerTaxRate", "localIncomeTaxRate", "businessIncomeRate", "businessIncomeLocalRate",
];
function srvGetRates(year: number, fs: Record<number, Partial<SrvInsuranceRates>>): SrvInsuranceRates | null {
  const base = SRV_INSURANCE_RATES_BY_YEAR[year];
  const raw = fs[year];
  if (!raw) return base ?? null;
  const out: Partial<SrvInsuranceRates> = {};
  for (const k of SRV_RATE_KEYS) {
    const v = (raw as Record<string, unknown>)[k];
    if (typeof v === "number" && Number.isFinite(v) && v >= 0) out[k] = v;
    else if (base) out[k] = base[k];
    else return null;
  }
  return out as SrvInsuranceRates;
}
function srvRatesFromCfg(year: number, cfg: FirebaseFirestore.DocumentData): SrvInsuranceRates | null {
  const fsRates: Record<number, Partial<SrvInsuranceRates>> = {};
  if (cfg && cfg.insuranceRates && typeof cfg.insuranceRates === "object") {
    for (const [k, v] of Object.entries(cfg.insuranceRates as Record<string, unknown>)) {
      const yr = parseInt(k, 10);
      if (!isNaN(yr) && v && typeof v === "object") fsRates[yr] = v as Partial<SrvInsuranceRates>;
    }
  }
  return srvGetRates(year, fsRates);
}

// 9일차 이후(daily_auto_8): 4대보험 + 일용근로소득세 — 계산 확정 · 정정 검증이 같이 쓴다.
function srvApplyDay9Plus(base: SrvWageResult, r: SrvInsuranceRates): SrvWageResult {
  const four = srvApplyFourInsurance(base, r, "daily_auto_8");
  const g = Math.max(0, base.totalAmount);
  const t = Math.max(0, g - r.dailyWageExemption);
  const inc = t > 0 ? Math.round(t * r.dailyWorkerTaxRate / 100) : 0;
  const loc = inc > 0 ? Math.round(inc * r.localIncomeTaxRate / 100) : 0;
  return {...four, incomeTaxDeduction: inc + loc, netWage: four.netWage - inc - loc};
}

const SRV_DEDUCTION_FIELDS = ["nationalPensionDeduction", "healthInsuranceDeduction", "ltcInsuranceDeduction",
  "employmentInsuranceDeduction", "incomeTaxDeduction", "retroactiveDeduction"] as const;

/**
 * [12-05 급여·세금 전수] 정정(callableUpdateWageDetail) 때 공제 6항목의 **서버 기대값**.
 *   이전: 정정 경로는 앱이 보낸 공제액을 '세전 − 공제 = 실수령' 산수로만 봤다 — 요율이 틀리거나 0 이어도 저장됐다.
 *   앱 TaxDeductionService.recomputeForAdjustment 와 같은 규칙:
 *   · 세전이 그대로면 저장된 공제 그대로
 *   · 공제 방식은 저장값(바꾸지 않는다) · 그 근무 연도 요율 · daily_auto_8 은 저장 공제에서 순번(8일차=소급 있음 · 9일차+=연금/건강 있음)을 읽는다
 *   요율이 없으면 null(호출부가 INSURANCE_RATES_UNAVAILABLE 로 거절).
 */
function srvExpectedAdjustmentDeductions(
  stored: Record<string, unknown>, newTotal: number, r: SrvInsuranceRates | null,
): Record<string, number> | "RATES_MISSING" {
  const n = (k: string) => (typeof stored[k] === "number" ? stored[k] as number : 0);
  const keep = () => Object.fromEntries(SRV_DEDUCTION_FIELDS.map((k) => [k, n(k)]));
  if (newTotal === n("totalAmount")) return keep();
  const type = typeof stored.taxDeductionType === "string" ? stored.taxDeductionType as string : "none";
  const zero = Object.fromEntries(SRV_DEDUCTION_FIELDS.map((k) => [k, 0])) as Record<string, number>;
  if (!["freelancer_3_3", "daily_worker", "daily_auto_8", "four_insurance_fixed"].includes(type)) return zero;
  if (r === null) return "RATES_MISSING";
  const base = {totalAmount: newTotal} as SrvWageResult;
  let res: SrvWageResult;
  if (type === "daily_auto_8") {
    const day8 = n("retroactiveDeduction") > 0;
    const day9 = !day8 && (n("nationalPensionDeduction") > 0 || n("healthInsuranceDeduction") > 0 || n("ltcInsuranceDeduction") > 0);
    if (!day8 && !day9) res = srvApplyEmpIncomeTax(base, r);
    else {
      res = srvApplyDay9Plus(base, r);
      if (day8) res = {...res, retroactiveDeduction: n("retroactiveDeduction")};
    }
  } else {
    res = srvApplyDeduction(base, type, r);
  }
  const out = {...zero};
  for (const k of SRV_DEDUCTION_FIELDS) out[k] = typeof res[k] === "number" ? res[k] as number : 0;
  return out;
}

function srvInsuranceRatesUnavailableError(year: number): HttpsError {
  return new HttpsError("failed-precondition",
    `${year}년 보험료·세율 기준이 등록되지 않아 급여를 확정하지 않았습니다. 관리자에게 문의해 주세요.`,
    {code: "INSURANCE_RATES_UNAVAILABLE", year});
}

function srvWageCalculate(p: {
  wageType: string; baseWage: number; minimumWage: number;
  scheduledStart: string; scheduledEnd: string; actualStart: string; actualEnd: string;
  breakMinutes: number; scheduledBreakMinutes: number;
  nightAllowanceApplied: boolean; nightIncluded: boolean; additionalAmount: number;
  baseHourlyWage?: number;
}): SrvWageResult {
  const schedBreak = p.scheduledBreakMinutes;
  const scheduledMinutes = srvMinutesBetween(p.scheduledStart, p.scheduledEnd);
  const actualMinutes = srvMinutesBetween(p.actualStart, p.actualEnd);
  const workMinutes = Math.max(0, actualMinutes - p.breakMinutes);
  const schedWorkMins = Math.max(0, scheduledMinutes - schedBreak);

  // Phase 6: canonical extra-work breakdown (wageType 무관, 동일 공식)
  // extraWork15x = min(contractExcess, premiumOvertime)
  // extraWork1x  = contractExcess - extraWork15x
  // (derived, not stored on server — client/server 공통 getter 활용)
  const srvContractExcessMinutes = Math.max(0, workMinutes - schedWorkMins);
  const srvPremiumOvertimeMinutes = Math.max(0, workMinutes - SRV_STANDARD_WORK_MINUTES);

  let appliedSupplementWage: number;
  if (p.wageType === "hourly") {
    appliedSupplementWage = p.baseWage;
  } else {
    const schedWorkMins = Math.max(0, scheduledMinutes - schedBreak);
    const rawOrd = schedWorkMins > 0 ? Math.round(p.baseWage / schedWorkMins * 60) : 0;
    appliedSupplementWage = p.baseHourlyWage ?? Math.max(rawOrd, p.minimumWage);
  }

  let overtimeMinutes: number;
  if (p.wageType === "hourly") {
    overtimeMinutes = Math.max(0, workMinutes - SRV_STANDARD_WORK_MINUTES);
  } else {
    const schedWorkMins = Math.max(0, scheduledMinutes - schedBreak);
    overtimeMinutes = Math.max(0, workMinutes - schedWorkMins);
  }

  const schedStartMin = srvParseTime(p.scheduledStart) ?? 0;
  // [WAGE-L1] 자정 경계 보정: 야간교대(예: 예정 00:30 / 실제 23:50) 시 rawDiff가 -720분 미만이면
  // 날짜 경계를 넘어선 조기 도착으로 판단하여 +1440 보정
  // [PARITY1 G3-b] 같은 규칙을 srvActualStartOffset 한 곳으로(조출 값 동일).
  //   예정 23:00 · 실제 01:00 을 1320분 조출로 읽던 구멍만 지각으로.
  const startOff = srvActualStartOffset(p.scheduledStart, p.actualStart);
  const earlyArrivalMinutes = Math.max(0, -startOff);

  let nightMinutes = 0;
  if (p.nightAllowanceApplied) {
    if (p.wageType === "daily" && p.nightIncluded) {
      if (overtimeMinutes > 0) {
        // [PHASE5.2-FIX] earlyNight 추가 — nightIncluded=true 조출 야간 버그 수정
        // 기존: lateNight(srvNightMinutes(scheduledEnd, actualEnd))만 계산 → earlyNight 누락
        // 수정: earlyNight + lateNight 합산 후 break allocation
        // [PARITY1 G3-b · 12-07] 예정·실제 구간을 같은 축(예정 시작 = 0)에.
        //   실제 시작 = startOff(자정 귀속) · 실제 끝 = 시작 + 실제 길이.
        //   조출 = [실제 시작, min(0, 실제 끝)) ·
        //   연장 = [예정 끝, 실제 끝) — 실제 끝이 예정 끝 뒤일 때만.
        //   이전: night/minutesBetween(scheduledEnd, actualEnd)가 조퇴를
        //   익일로 읽었다(09–18 · 07–17:30 → 480분/65,000원 오답).
        const endOff = startOff + actualMinutes;
        const base = schedStartMin;
        const earlyNight = earlyArrivalMinutes > 0
          ? srvNightMinutesInSpan(base + startOff, base + Math.min(0, endOff))
          : 0;
        const lateFrom = Math.max(scheduledMinutes, startOff);
        const rawLateExtraMinutes = Math.max(0, endOff - lateFrom);
        // 실제 끝 ≤ lateFrom 이면 구간이 비어 0(srvNightMinutesInSpan a ≥ b → 0).
        const lateNight = srvNightMinutesInSpan(base + lateFrom, base + endOff);
        const rawExtraNightMinutes = earlyNight + lateNight;

        // ALfit 급여 정책: 무급휴게는 비야간 근무시간에 우선 배정.
        // 비야간 초과시간을 소진한 후에도 남는 휴게만 야간 근무시간에서 차감.
        // (break 발생 시간대 미저장으로 실제 야간 발생 여부 불명 — payroll convention)
        // 비야간 추가 = max(0, 조출 + 양수 연장 − 추가 야간) — 앱 같은 식.
        const rawEarlyExtraMinutes = earlyArrivalMinutes;
        const rawExtraNonNightMinutes = Math.max(
          0,
          rawEarlyExtraMinutes + rawLateExtraMinutes - rawExtraNightMinutes
        );
        const additionalBreak = Math.max(0, p.breakMinutes - schedBreak);
        const nightAllocatedBreak = Math.max(0, additionalBreak - rawExtraNonNightMinutes);
        nightMinutes = Math.max(0, rawExtraNightMinutes - nightAllocatedBreak);
      }
    } else {
      const rawNight = srvNightMinutes(p.actualStart, p.actualEnd);
      const dayPortion = actualMinutes - rawNight;
      const breakInNight = Math.max(0, p.breakMinutes - Math.max(0, Math.min(dayPortion, actualMinutes)));
      nightMinutes = Math.max(0, rawNight - breakInNight);
    }
  }

  let baseAmount = 0; let overtimeAmount = 0; let earlyArrivalAmount = 0; let nightAmount = 0;

  if (p.wageType === "hourly") {
    const regMins = workMinutes - overtimeMinutes;
    baseAmount = Math.round(regMins * p.baseWage / 60);
    overtimeAmount = overtimeMinutes > 0
      ? Math.round(overtimeMinutes * p.baseWage * SRV_OVERTIME_RATE / 60) : 0;
    nightAmount = (p.nightAllowanceApplied && nightMinutes > 0)
      ? Math.round(nightMinutes * p.baseWage * SRV_NIGHT_RATE / 60) : 0;
  } else {
    const schedWorkMins = Math.max(0, scheduledMinutes - schedBreak);
    const rawOrdH = schedWorkMins > 0 ? Math.round(p.baseWage / schedWorkMins * 60) : 0;
    const suppW = p.baseHourlyWage ?? Math.max(rawOrdH, p.minimumWage);
    baseAmount = (schedWorkMins === 0 || workMinutes >= schedWorkMins)
      ? p.baseWage
      : Math.round(p.baseWage * workMinutes / schedWorkMins);
    const effEarly = Math.min(earlyArrivalMinutes, overtimeMinutes);
    if (overtimeMinutes > 0 && schedWorkMins > 0) {
      if (workMinutes <= SRV_STANDARD_WORK_MINUTES) {
        overtimeAmount = Math.round(overtimeMinutes * suppW / 60);
        earlyArrivalAmount = Math.round(effEarly * suppW / 60);
      } else {
        const over8 = workMinutes - SRV_STANDARD_WORK_MINUTES;
        const in8 = Math.max(0, overtimeMinutes - over8);
        overtimeAmount = Math.round(in8 * suppW / 60) +
          Math.round(Math.max(0, Math.min(over8, overtimeMinutes)) * suppW * SRV_OVERTIME_RATE / 60);
        const earlyIn8 = Math.min(effEarly, in8);
        const earlyOver8 = Math.max(0, effEarly - earlyIn8);
        earlyArrivalAmount = Math.round(earlyIn8 * suppW / 60) +
          Math.round(earlyOver8 * suppW * SRV_OVERTIME_RATE / 60);
      }
    }
    nightAmount = (p.nightAllowanceApplied && nightMinutes > 0)
      ? Math.round(nightMinutes * suppW * SRV_NIGHT_RATE / 60) : 0;
  }

  const totalAmount = baseAmount + overtimeAmount + nightAmount + p.additionalAmount;
  return {
    wageType: p.wageType, baseWage: p.baseWage, scheduledMinutes, actualMinutes,
    breakMinutes: p.breakMinutes, workMinutes, overtimeMinutes, earlyArrivalMinutes,
    nightMinutes, baseAmount, overtimeAmount, earlyArrivalAmount, nightAmount,
    additionalAmount: p.additionalAmount, totalAmount,
    nightAllowanceApplied: p.nightAllowanceApplied,
    appliedMinimumWage: p.minimumWage, appliedSupplementWage,
    taxDeductionType: "none", nationalPensionDeduction: 0, healthInsuranceDeduction: 0,
    ltcInsuranceDeduction: 0, employmentInsuranceDeduction: 0, incomeTaxDeduction: 0,
    retroactiveDeduction: 0, netWage: totalAmount,
    contractExcessMinutes: srvContractExcessMinutes,
    premiumOvertimeMinutes: srvPremiumOvertimeMinutes,
  };
}

function srvApplyFreelancer33(base: SrvWageResult, r: SrvInsuranceRates): SrvWageResult {
  const g = Math.max(0, base.totalAmount);
  const inc = Math.round(g * r.businessIncomeRate / 100);
  const loc = Math.round(inc * r.localIncomeTaxRate / 100);
  return {...base, taxDeductionType: "freelancer_3_3", incomeTaxDeduction: inc + loc, netWage: g - inc - loc};
}

function srvApplyDailyWorker(base: SrvWageResult, r: SrvInsuranceRates): SrvWageResult {
  const g = Math.max(0, base.totalAmount);
  const tx = Math.max(0, g - r.dailyWageExemption);
  const inc = tx > 0 ? Math.round(tx * r.dailyWorkerTaxRate / 100) : 0;
  const loc = inc > 0 ? Math.round(inc * r.localIncomeTaxRate / 100) : 0;
  const emp = Math.round(g * r.employmentInsuranceRate / 100);
  return {...base, taxDeductionType: "daily_worker", employmentInsuranceDeduction: emp,
    incomeTaxDeduction: inc + loc, netWage: g - emp - inc - loc};
}

function srvApplyEmpIncomeTax(base: SrvWageResult, r: SrvInsuranceRates): SrvWageResult {
  const g = Math.max(0, base.totalAmount);
  const emp = Math.round(g * r.employmentInsuranceRate / 100);
  const tx = Math.max(0, g - r.dailyWageExemption);
  const inc = tx > 0 ? Math.round(tx * r.dailyWorkerTaxRate / 100) : 0;
  const loc = inc > 0 ? Math.round(inc * r.localIncomeTaxRate / 100) : 0;
  return {...base, taxDeductionType: "daily_auto_8", employmentInsuranceDeduction: emp,
    incomeTaxDeduction: inc + loc, netWage: g - emp - inc - loc};
}

function srvApplyFourInsurance(base: SrvWageResult, r: SrvInsuranceRates, taxType = "four_insurance_fixed"): SrvWageResult {
  const g = Math.max(0, base.totalAmount);
  const pen = Math.round(g * r.nationalPensionRate / 100);
  const hlt = Math.round(g * r.healthInsuranceRate / 100);
  const ltc = Math.round(hlt * r.ltcInsuranceRate / 100);
  const emp = Math.round(g * r.employmentInsuranceRate / 100);
  return {...base, taxDeductionType: taxType, nationalPensionDeduction: pen,
    healthInsuranceDeduction: hlt, ltcInsuranceDeduction: ltc,
    employmentInsuranceDeduction: emp, netWage: g - pen - hlt - ltc - emp};
}

function srvApplyDeduction(base: SrvWageResult, taxType: string, r: SrvInsuranceRates): SrvWageResult {
  switch (taxType) {
    case "none": return {...base, taxDeductionType: "none", netWage: Math.max(0, base.totalAmount)};
    case "freelancer_3_3": return srvApplyFreelancer33(base, r);
    case "daily_worker": return srvApplyDailyWorker(base, r);
    case "daily_auto_8": return srvApplyEmpIncomeTax(base, r);
    case "four_insurance_fixed": return srvApplyFourInsurance(base, r);
    default: return {...base, taxDeductionType: "none", netWage: Math.max(0, base.totalAmount)};
  }
}

function srvApplyDay8Retroactive(base: SrvWageResult, prevGross: number, r: SrvInsuranceRates): SrvWageResult {
  const g8 = Math.max(0, base.totalAmount);
  const prevPen = Math.round(prevGross * r.nationalPensionRate / 100);
  const prevHlt = Math.round(prevGross * r.healthInsuranceRate / 100);
  const prevLtc = Math.round(prevHlt * r.ltcInsuranceRate / 100);
  const retro = prevPen + prevHlt + prevLtc;
  const pen8 = Math.round(g8 * r.nationalPensionRate / 100);
  const hlt8 = Math.round(g8 * r.healthInsuranceRate / 100);
  const ltc8 = Math.round(hlt8 * r.ltcInsuranceRate / 100);
  const emp8 = Math.round(g8 * r.employmentInsuranceRate / 100);
  const tx8 = Math.max(0, g8 - r.dailyWageExemption);
  const inc8 = tx8 > 0 ? Math.round(tx8 * r.dailyWorkerTaxRate / 100) : 0;
  const loc8 = inc8 > 0 ? Math.round(inc8 * r.localIncomeTaxRate / 100) : 0;
  return {
    ...base, taxDeductionType: "daily_auto_8",
    nationalPensionDeduction: pen8, healthInsuranceDeduction: hlt8,
    ltcInsuranceDeduction: ltc8, employmentInsuranceDeduction: emp8,
    incomeTaxDeduction: inc8 + loc8, retroactiveDeduction: retro,
    netWage: g8 - retro - pen8 - hlt8 - ltc8 - emp8 - inc8 - loc8,
  };
}

// [M-4] 트랜잭션 내 조회 버전 — TOCTOU 방어용
// [PERF-H4] srvGetMonthlyWorkDaysTx + srvGetPrevGrossTotalTx 병합
// 두 함수가 동일한 3회 tx.get을 실행하여 8일차에 6회 중복 → 3회로 절감
async function srvGetMonthlyStatsTx(
  tx: FirebaseFirestore.Transaction, userId: string, biz: string, ym: string, excl: string
): Promise<{workDays: number; prevGrossTotal: number; workedOnDay1: boolean}> {
  const base = db.collection("attendance")
    .where("userId", "==", userId).where("businessId", "==", biz).where("yearMonth", "==", ym);
  const snaps = await Promise.all(
    ["calculated", "confirmed", "transferred"].map((ws) => tx.get(base.where("wageStatus", "==", ws)))
  );
  const dates = new Set<string>();
  let total = 0;
  let workedOnDay1 = false;
  for (const snap of snaps) {
    for (const doc of snap.docs) {
      if (doc.id === excl) continue;
      const data = doc.data();
      const ts = data.workDate;
      // srv-common-ok: UTC 달력 키로 서로 다른 근무일 수를 센다(옛 식 그대로 — KST 키로 바꾸면 자정 아닌 시각에서 수가 달라질 수 있다)
      if (ts && ts.toDate) dates.add((ts.toDate() as Date).toISOString().substring(0, 10));
      // [12-05 첫 달 규칙] 당월 1일 근무 여부는 KST 날짜로 본다.
      if (ts && ts.toDate && srvWorkDateParts(ts).date.endsWith("-01")) workedOnDay1 = true;
      const wd = data.wageDetail;
      if (wd && typeof wd.totalAmount === "number") total += wd.totalAmount;
    }
  }
  return {workDays: dates.size, prevGrossTotal: total, workedOnDay1};
}

// ── callableCalculateAndConfirmWage ──────────────────────────
// [Phase 2] 급여 계산 + 확정 (pending → calculated) 서버 사이드 처리
// [DESIGN-F-M1 재탐색 금지] actualStart/actualEnd ↔ checkIn/checkOut 교차검증 의도적 미구현.
//   이유: 반올림 처리·야간교대·기기 오류 등으로 관리자가 실제 체크인 시간과 크게 다른 값을 입력할
//   정당한 이유가 존재함. 관리자 재량 허용이 설계 결정. HH:MM 포맷 검증만 유지.
// 파라미터를 서버에서 재계산 → 8일 소급 자동 처리 → 원자적 저장
// Input:  { attendanceId, wageType, baseWage, workDate, scheduledStart, scheduledEnd,
//           actualStart, actualEnd, breakMinutes, scheduledBreakMinutes?,
//           nightAllowanceApplied, nightIncluded, additionalAmount?, baseHourlyWage?,
//           taxDeductionType, yearMonth, payScheduleType?, payScheduleDay? }
// Output: { success: true, effectiveNetWage: number }
// ═══════════════════════════════════════════════════════════
/**
 * [R8-P3B.2] 4대보험 소급 공제 안내 — 급여를 계산한 근로자 본인에게.
 *
 *   이 금액은 서버가 계산한다(srvApplyDay8Retroactive). 그런데 알림은
 *   클라이언트가 응답을 받아 조건을 보고 **다시** 호출했다 — 계산한 쪽과
 *   알리는 쪽이 갈려 있었고, 응답 직후 앱이 죽으면 공제 사실이 전달되지
 *   않았다.
 *
 * @param {object} a 계산 결과의 사실들
 * @return {Promise<void>} 실패해도 급여 계산에는 영향이 없다
 */
async function srvNotifyRetroactiveDeduction(a: {
  attendanceId: string;
  userId: string;
  businessId: string;
  workDate: string;
  retroactiveAmount: number;
  netWage: number;
}): Promise<void> {
  // 사업장 이름은 여기서 한 번 읽는다 — 소급공제가 생긴 경우에만 도는 경로다.
  const bizSnap = await db.collection("businesses").doc(a.businessId).get();
  const businessName = (bizSnap.data()?.name as string | undefined) ?? "";
  const won = (n: number) => Math.round(n).toLocaleString("ko-KR");
  const [, m, d] = a.workDate.split("-");
  const md = `${Number(m)}/${Number(d)}`;
  try {
    await srvPersistNotificationWithId(a.userId, `retroactive_deduction_${a.attendanceId}_${a.userId}`, {
      userId: a.userId,
      type: "retroactiveDeductionAlert",
      title: "4대보험 소급 공제 안내",
      body: `${businessName} ${md} 근무 포함 이번 달 근무 횟수가 8회를 넘어 ` +
        "4대보험이 첫 근무부터 적용됩니다. 이전 근무분 보험료 " +
        `${won(a.retroactiveAmount)}원이 이번 급여에서 함께 공제됩니다.\n` +
        `실수령액: ${won(a.netWage)}원`,
      data: {
        attendanceId: a.attendanceId,
        businessId: a.businessId,
        action: "wageDetail",
      },
      category: "personal",
      isRead: false,
      createdAt: admin.firestore.Timestamp.now(),
    });
  } catch (e) {
    if ((e as {code?: number})?.code === 6) return; // 재시도 — 이미 보냈다
    console.error(
      `⚠️ [retroactiveDeductionAlert] 알림 저장 실패 uid=${a.userId} ` +
      `attendance=${a.attendanceId}:`, e);
  }
}

export const callableCalculateAndConfirmWage = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);

    const d = request.data as {
      attendanceId: string; wageType: string; baseWage: number; workDate: string;
      scheduledStart: string; scheduledEnd: string; actualStart: string; actualEnd: string;
      breakMinutes: number; scheduledBreakMinutes?: number;
      // [Phase 3.1] break 상세 — 신규 클라이언트만 전송, 미전송 시 레거시로 처리
      appliedScheduledBreakMinutes?: number; additionalBreakMinutes?: number;
      nightAllowanceApplied: boolean; nightIncluded: boolean;
      additionalAmount?: number; baseHourlyWage?: number;
      taxDeductionType: string; yearMonth: string;
      payScheduleType?: string; payScheduleDay?: number;
    };

    if (!d.attendanceId || !d.wageType || !d.workDate ||
        !d.scheduledStart || !d.scheduledEnd || !d.actualStart || !d.actualEnd ||
        !d.taxDeductionType || !d.yearMonth) {
      throw new HttpsError("invalid-argument", "필수 파라미터가 누락되었습니다.");
    }
    if (typeof d.baseWage !== "number" || d.baseWage <= 0 || d.baseWage > 10_000_000) {
      throw new HttpsError("invalid-argument", "baseWage는 1 이상 10,000,000 이하여야 합니다.");
    }
    // SEC-16: 입력값 형식 검증
    if (d.wageType !== "hourly" && d.wageType !== "daily") {
      throw new HttpsError("invalid-argument", "wageType은 'hourly' 또는 'daily'여야 합니다.");
    }
    // [R6.2] 지급 일정은 클라이언트 payload 로 들어온다. 공고를 검증해도
    //   이 경로로 잘못된 값이 wageDetail 에 앉으면 급여 확정이 또 막힌다.
    //   같은 화이트리스트를 여기서도 적용한다 (defense-in-depth).
    srvAssertPayScheduleValid(
      [{payScheduleType: d.payScheduleType, payScheduleDay: d.payScheduleDay}],
      {require: false});
    const VALID_TAX_TYPES = ["none", "freelancer_3_3", "daily_worker", "daily_auto_8", "four_insurance_fixed"];
    if (!VALID_TAX_TYPES.includes(d.taxDeductionType)) {
      throw new HttpsError("invalid-argument", "유효하지 않은 taxDeductionType입니다.");
    }
    // [J09] 실제 달력 날짜만(2월 30일·11월 31일·윤년 아닌 2월 29일 거절) — 쓰기 전에 거절한다.
    if (parseKstDayKey(d.workDate) === null || String(d.workDate).trim() !== d.workDate) {
      throw new HttpsError("invalid-argument", "workDate는 YYYY-MM-DD 형식이어야 합니다.");
    }
    if (parseKstMonthKey(String(d.yearMonth)) === null) {
      throw new HttpsError("invalid-argument", "yearMonth는 YYYY-MM 형식이어야 합니다.");
    }
    const _timeRegex = /^(?:[01]\d|2[0-3]):[0-5]\d$/;
    if (!_timeRegex.test(d.scheduledStart) || !_timeRegex.test(d.scheduledEnd) ||
        !_timeRegex.test(d.actualStart) || !_timeRegex.test(d.actualEnd)) {
      throw new HttpsError("invalid-argument", "시간은 HH:MM 형식(24시간)이어야 합니다.");
    }
    if (d.baseHourlyWage !== undefined &&
        (typeof d.baseHourlyWage !== "number" || d.baseHourlyWage <= 0 || d.baseHourlyWage > 10_000_000)) {
      throw new HttpsError("invalid-argument", "baseHourlyWage는 1 이상 10,000,000 이하여야 합니다.");
    }
    // SEC-39: 음수 값 차단 — additionalAmount 음수 시 totalAmount 음수 저장 가능
    if (typeof d.additionalAmount === "number" && d.additionalAmount < 0) {
      throw new HttpsError("invalid-argument", "additionalAmount는 0 이상이어야 합니다.");
    }
    // [AUD-1 A2] 비유한·소수·문자열 금액/분 거절 — 예전: additionalAmount 1e400(=Infinity)이 finalWage Infinity/NaN 으로 번졌다.
    {
      const badNum = (f: string, v: unknown, max: number) => v !== undefined && v !== null &&
        (typeof v !== "number" || !Number.isSafeInteger(v) || v < 0 || v > max) ?
        new HttpsError("invalid-argument", `${f} 값이 올바르지 않습니다.`, {code: "WAGE_FIELD_INVALID", field: f}) : null;
      const e = badNum("additionalAmount", d.additionalAmount, 10_000_000) ??
        badNum("breakMinutes", d.breakMinutes, 1440) ?? badNum("scheduledBreakMinutes", d.scheduledBreakMinutes, 1440) ??
        badNum("appliedScheduledBreakMinutes", d.appliedScheduledBreakMinutes, 1440) ??
        badNum("additionalBreakMinutes", d.additionalBreakMinutes, 1440);
      if (e) throw e;
      if (!Number.isFinite(d.baseWage) || (d.baseHourlyWage !== undefined && !Number.isFinite(d.baseHourlyWage))) {
        throw new HttpsError("invalid-argument", "baseWage 값이 올바르지 않습니다.", {code: "WAGE_FIELD_INVALID", field: "baseWage"});
      }
    }
    if (typeof d.breakMinutes === "number" && (d.breakMinutes < 0 || d.breakMinutes > 1440)) {
      throw new HttpsError("invalid-argument", "휴게시간은 0분 이상 24시간 이하로 입력해 주세요", {code: "BREAK_BREAKDOWN_INVALID", field: "breakMinutes"});
    }
    if (typeof d.scheduledBreakMinutes === "number" && (d.scheduledBreakMinutes < 0 || d.scheduledBreakMinutes > 1440)) {
      throw new HttpsError("invalid-argument", "예정 휴게시간은 0분 이상 24시간 이하로 입력해 주세요", {code: "BREAK_BREAKDOWN_INVALID", field: "scheduledBreakMinutes"});
    }
    // [Phase 3.1] break 상세 필드 검증 — [12-06] 급여 수정과 같은 공용 검사(break_validation.ts)
    const hasBreakBreakdown = d.appliedScheduledBreakMinutes !== undefined || d.additionalBreakMinutes !== undefined;
    srvAssertBreakBreakdown(d as unknown as Record<string, unknown>);

    // 1+2+3. attendance · 호출자 권한 · wage_config 병렬 조회 (서로 독립)
    const attRef2 = db.collection("attendance").doc(d.attendanceId);
    const [attSnap2, cfgSnap] = await Promise.all([
      attRef2.get(),
      db.collection("settings").doc("wage_config").get(),
    ]);
    if (!attSnap2.exists) throw new HttpsError("not-found", "출근 기록을 찾을 수 없습니다.");
    const attData2 = attSnap2.data()!;

    // [.6-P3] 이 돈이 어느 날·어느 달의 것인지는 근태가 정한다.
    //
    //   클라이언트가 보낸 workDate/yearMonth 는 계속 받는다(구버전 호환).
    //   다만 **권위로 쓰지 않는다** — 아래 계산·저장·집계·안내는 전부
    //   근태에서 파생한 값을 쓴다. 값이 다르면 기록만 남긴다.
    const canonWorkTs =
      attData2.workDate as admin.firestore.Timestamp | undefined;
    if (!canonWorkTs || typeof canonWorkTs.toDate !== "function") {
      // 근무일을 모르는 채로 돈의 기간을 정할 수는 없다.
      throw new HttpsError(
        "failed-precondition",
        "근태에 근무일이 없어 급여를 확정할 수 없습니다.");
    }
    const canon = srvWorkDateParts(canonWorkTs);
    if (d.workDate !== canon.date || d.yearMonth !== canon.yearMonth) {
      console.warn(
        `[.6-P3] 클라이언트 날짜가 근태와 다르다 — 근태 기준으로 처리한다. ` +
        `att=${d.attendanceId} client=${d.workDate}/${d.yearMonth} ` +
        `canonical=${canon.date}/${canon.yearMonth}`);
    }
    // [WAGE-M1] 체크인 시 저장된 snapshotWage를 권위 있는 기준으로 사용
    // 클라이언트 d.baseWage와 차이가 있으면 스냅샷 우선 (TO 레벨 고정 임금 보장)
    const snapshotWage = attData2.snapshotWage as number | undefined;
    const effectiveBaseWage = (snapshotWage != null && snapshotWage > 0) ? snapshotWage : d.baseWage;
    if (snapshotWage != null && snapshotWage > 0 && snapshotWage !== d.baseWage) {
      console.warn(`⚠️ [WAGE-M1] baseWage 불일치 — 체크인 스냅샷(${snapshotWage}) vs 클라이언트(${d.baseWage}). 스냅샷 기준으로 계산합니다.`);
    }

    // [CROSS-DOMAIN-R5.3C.1] 금액 말고 **나머지 산정 조건도** 서버가 정한다.
    //
    //   같은 100,000원이라도 소정휴게·야간 규칙·통상시급·공제 방식에 따라
    //   실제 지급액이 달라진다. 금액만 스냅샷으로 막고 나머지는 클라이언트가
    //   보낸 값을 그대로 쓰면, 약속이 있는데도 payload가 이긴다.
    //   Application의 약속을 읽어 그것으로 계산한다 — Flutter의
    //   `WorkDetailHelper.resolve`와 같은 우선순위다.
    const wageAppId = attData2.applicationId as string | undefined;
    let wagePromiseApp: FirebaseFirestore.DocumentData | null = null;
    if (wageAppId) {
      const wageAppSnap =
        await db.collection("applications").doc(wageAppId).get();
      // 읽지 못한 것을 "약속 없음"으로 바꾸지 않는다 — 그러면 payload가 이긴다.
      if (!wageAppSnap.exists) {
        throw new HttpsError(
          "failed-precondition",
          "이 근태의 지원서를 찾을 수 없어 급여를 확정할 수 없습니다.");
      }
      wagePromiseApp = wageAppSnap.data() ?? null;
    }
    // [L57 · 판정291 B7] 권한 읽기(사업장 또는 멤버 1건)는 지급일정 읽기(약속·승인 변경)와 독립 — 함께 출발한다.
    //   지원서가 없으면 위에서 이미 끝났으므로 오류 경로의 읽기는 늘지 않는다. 판정은 아래 예전 자리에서,
    //   예전 순서대로 한다(이 promise 는 결과만 담고 던지지 않는다).
    const wageAuthP = srvWageCallerAuthorization(callerUid, attData2.businessId as string);
    const promised = srvResolvePromisedCompensation(wagePromiseApp, {
      wageType: d.wageType,
      scheduledBreakMinutes: typeof d.scheduledBreakMinutes === "number" ?
        d.scheduledBreakMinutes :
        (typeof d.breakMinutes === "number" ? d.breakMinutes : 0),
      baseHourlyWage: typeof d.baseHourlyWage === "number" ?
        d.baseHourlyWage : undefined,
      nightAllowanceApplied: d.nightAllowanceApplied ?? true,
      nightIncluded: d.nightIncluded ?? false,
      taxDeductionType: d.taxDeductionType,
    });
    if (promised.hasSnapshot) {
      const drift: string[] = [];
      if (promised.wageType !== d.wageType) drift.push(`wageType ${d.wageType}→${promised.wageType}`);
      if (promised.nightAllowanceApplied !== (d.nightAllowanceApplied ?? true)) drift.push("nightAllowanceApplied");
      if (promised.nightIncluded !== (d.nightIncluded ?? false)) drift.push("nightIncluded");
      if (promised.taxDeductionType !== d.taxDeductionType) drift.push(`taxDeductionType ${d.taxDeductionType}→${promised.taxDeductionType}`);
      if (drift.length > 0) {
        console.warn(
          `⚠️ [R5.3C.1] 클라이언트 급여 조건이 약속과 다름 — 약속 기준으로 계산: ` +
          `att=${d.attendanceId} app=${wageAppId} [${drift.join(", ")}]`);
      }
    }
    // [R6.3] 지급일정은 클라이언트 payload 가 아니라 약속에서 온다.
    //   공고를 나중에 고쳐도 이미 수락한 사람의 지급일은 그대로다.
    const promisedPaySchedule = await srvResolvePromisedPaySchedule(
      wagePromiseApp, wageAppId,
      {payScheduleType: d.payScheduleType, payScheduleDay: d.payScheduleDay});
    if (promisedPaySchedule.source === "CLIENT" ||
        promisedPaySchedule.source === "CONTRACT") {
      console.warn(
        `[R6.3] 지급일정 약속 스냅샷 없음 — ${promisedPaySchedule.source} 사용: ` +
        `att=${d.attendanceId} app=${wageAppId}`);
    }
    // [R6.4] 승인된 변경이 있으면 그것이 이 근무의 지급일정이다.
    const effectivePaySchedule = await srvResolveEffectivePaySchedule(
      // [.6-P3] 비교 기준 근무일은 근태가 정한다.
      promisedPaySchedule, wageAppId, canon.date);
    if (effectivePaySchedule.amended) {
      console.log(
        `[R6.4] 승인된 지급일정 변경 적용: att=${d.attendanceId} ` +
        `req=${effectivePaySchedule.amendmentId} ` +
        `effectiveFrom=${effectivePaySchedule.amendmentEffectiveFrom} ` +
        `→ ${effectivePaySchedule.payScheduleType}`);
    }
    const businessId2 = attData2.businessId as string;
    const userId2 = attData2.userId as string;
    // 권한 확인 — [L57] 읽기는 위에서 이미 출발했다. [J01/J07] 거절은 공용 장치의 판정·문구(authorized=false 면 error 가 반드시 있다).
    const wageAuth = await wageAuthP;
    if (!wageAuth.authorized) throw wageAuth.error;
    const cfg = cfgSnap.data() ?? {};

    // 4. 계산
    // [.6-P3] 최저임금 연도는 근태의 KST 연도다 — 연말 경계에서 갈린다.
    const workYear2 = canon.year;
    const minimumWage2 = srvGetMinimumWage(workYear2, cfg);
    // [WAG-02] 시급제: baseWage가 해당 연도 법적 최저임금 미만이면 차단
    if (promised.wageType === "hourly" && minimumWage2 > 0 && effectiveBaseWage < minimumWage2) {
      throw new HttpsError("invalid-argument",
        `시급(${effectiveBaseWage}원)이 ${workYear2}년 최저임금(${minimumWage2}원) 미만입니다.`);
    }
    // [WAG-03] 일급제: 소정근로시간 기준 최저일급(최저시급 × 소정근로시간) 미만이면 차단
    if (promised.wageType === "daily" && minimumWage2 > 0) {
      const [sh2, sm2] = d.scheduledStart.split(":").map(Number);
      const [eh2, em2] = d.scheduledEnd.split(":").map(Number);
      const scheduledTotalMins2 = ((eh2 * 60 + em2) - (sh2 * 60 + sm2) + 1440) % 1440;
      // [R5.3C.1] 소정휴게는 약속값이다 — 최저일급 판정도 그것으로 한다.
      const schedBreakMins2 = promised.scheduledBreakMinutes ?? 0;
      const schedWorkMins2 = Math.max(0, scheduledTotalMins2 - schedBreakMins2);
      if (schedWorkMins2 > 0) {
        const minimumDailyWage = Math.ceil(minimumWage2 * schedWorkMins2 / 60);
        if (effectiveBaseWage < minimumDailyWage) {
          throw new HttpsError("invalid-argument",
            `일급(${effectiveBaseWage}원)이 소정근로시간(${(schedWorkMins2 / 60).toFixed(1)}h) 기준 최저일급(${minimumDailyWage}원) 미만입니다.`);
        }
      }
    }
    // 공제 없음(none)은 요율을 쓰지 않는다 — 그 연도 표가 없어도 막지 않는다.
    const rates2OrNull = srvRatesFromCfg(workYear2, cfg);
    if (rates2OrNull === null && promised.taxDeductionType !== "none") throw srvInsuranceRatesUnavailableError(workYear2);
    const rates2: SrvInsuranceRates = rates2OrNull ?? SRV_INSURANCE_RATES_BY_YEAR[2026];
    // 실제 휴게(breakMins)는 관리자가 관측한 사실이라 그대로 둔다.
    // 소정 휴게(schedBreakMins)는 **약속**이라 서버가 정한다.
    const breakMins = typeof d.breakMinutes === "number" ? d.breakMinutes : 0;
    const schedBreakMins = promised.scheduledBreakMinutes ?? breakMins;
    // [Phase 3.1] break <= actualPresence 검증 (silent clamp 대신 명시적 오류)
    {
      const [ah, am] = d.actualStart.split(":").map(Number);
      const [bh, bm] = d.actualEnd.split(":").map(Number);
      let actualPresence = (bh * 60 + bm) - (ah * 60 + am);
      if (actualPresence < 0) actualPresence += 1440;
      srvAssertBreakWithinPresence(breakMins, actualPresence); // [12-06] 공용 검사
    }

    const base2 = srvWageCalculate({
      wageType: promised.wageType, baseWage: effectiveBaseWage, minimumWage: minimumWage2,
      scheduledStart: d.scheduledStart, scheduledEnd: d.scheduledEnd,
      actualStart: d.actualStart, actualEnd: d.actualEnd,
      breakMinutes: breakMins, scheduledBreakMinutes: schedBreakMins,
      nightAllowanceApplied: promised.nightAllowanceApplied,
      nightIncluded: promised.nightIncluded,
      additionalAmount: typeof d.additionalAmount === "number" ? d.additionalAmount : 0,
      // AUTO면 undefined다 — srvWageCalculate가 약속 금액과 근무시간으로 파생한다.
      baseHourlyWage: promised.baseHourlyWage,
    });

    // 5. 공제 계산 (non-daily_auto_8 케이스는 트랜잭션 외부에서 미리 계산)
    let wageResult2: SrvWageResult = promised.taxDeductionType !== "daily_auto_8"
      ? srvApplyDeduction(base2, promised.taxDeductionType, rates2)
      : srvApplyEmpIncomeTax(base2, rates2); // [M-4] daily_auto_8은 트랜잭션 내부에서 재계산
    let effectiveNetWage2 = 0;

    // 6. 트랜잭션: 상태 재확인 + [M-4] daily_auto_8 TOCTOU 방어 + 원자적 저장
    await db.runTransaction(async (tx) => {
      const latestSnap = await tx.get(attRef2);
      const cur = (latestSnap.data()?.wageStatus as string) ?? "pending";
      if (cur !== "pending") throw new HttpsError("failed-precondition", "이미 처리된 급여입니다.", {code: "WAGE_ALREADY_PROCESSED", wageStatus: cur}); // [12-06] 재시도·중복 확정은 사유 코드로 앱이 구분

      // [M-4] daily_auto_8: prevDays/prevGross를 트랜잭션 내부에서 조회 — 동시 확정 경쟁 차단
      // [PERF-H4] srvGetMonthlyStatsTx 한 번 호출로 workDays+prevGrossTotal 동시 계산 (6→3회 tx.get)
      // [12-05 일용 8일 규칙] 첫 달 규칙 · 하루 상한 · 이월 — 명세 WAGE_D8_carry_spec_2026-12-05.md
      let carry: ReturnType<typeof srvApplyCarryAndCap> | null = null;
      let firstMonthExempt = false;
      if (promised.taxDeductionType === "daily_auto_8") {
        // [.6-P3] 월 공제 모집단은 근태가 속한 달이다.
        const {workDays: prevDays, prevGrossTotal: prevGross, workedOnDay1} =
          await srvGetMonthlyStatsTx(
            tx, userId2, businessId2, canon.yearMonth, d.attendanceId);
        const monthStartMs = kstMonthRangeMs(canon.year, canon.month).startMs;
        const priorSnap = await tx.get(db.collection("attendance")
          .where("businessId", "==", businessId2).where("userId", "==", userId2)
          .where("wageStatus", "in", ["calculated", "confirmed", "transferred"])
          .where("workDate", "<", admin.firestore.Timestamp.fromMillis(monthStartMs)).limit(1));
        const carrySnap = await tx.get(db.collection("attendance")
          .where("userId", "==", userId2).where("businessId", "==", businessId2)
          .where(SRV_CARRY_DELTA_FIELD, "!=", 0));
        const applies = srvFourInsuranceAppliesThisMonth(
          !priorSnap.empty, workedOnDay1 || canon.date.endsWith("-01"));
        firstMonthExempt = !applies && prevDays + 1 >= 8;
        if (!applies) {
          wageResult2 = srvApplyEmpIncomeTax(base2, rates2);
        } else if (prevDays + 1 === 8) {
          wageResult2 = srvApplyDay8Retroactive(base2, prevGross, rates2);
        } else if (prevDays + 1 > 8) {
          // 9일차 이후: 4대보험 + 일용근로소득세 계속 공제
          // srvApplyFourInsurance는 소득세 미포함 → 별도 계산 후 합산
          wageResult2 = srvApplyDay9Plus(base2, rates2);
        } else {
          wageResult2 = srvApplyEmpIncomeTax(base2, rates2);
        }
        let carryIn = 0;
        for (const doc of carrySnap.docs) {
          if (doc.id === d.attendanceId) continue;
          const v = doc.get(SRV_CARRY_DELTA_FIELD);
          if (typeof v === "number" && Number.isFinite(v)) carryIn += v;
        }
        const g = Math.max(0, wageResult2.totalAmount);
        const statutory = g - wageResult2.netWage;
        carry = srvApplyCarryAndCap(g, statutory, carryIn, srvDailyDeductionCap(cfg));
        wageResult2 = {...wageResult2, netWage: carry.net};
      }
      effectiveNetWage2 = Math.max(0, wageResult2.netWage);

      const wd: Record<string, unknown> = {
        wageType: wageResult2.wageType, baseWage: wageResult2.baseWage,
        scheduledMinutes: wageResult2.scheduledMinutes,
        scheduledBreakMinutes: schedBreakMins,
        actualMinutes: wageResult2.actualMinutes,
        breakMinutes: wageResult2.breakMinutes, workMinutes: wageResult2.workMinutes,
        // [Phase 3.1] break 상세 (신규 클라이언트가 전송한 경우만 저장)
        ...(hasBreakBreakdown && {
          appliedScheduledBreakMinutes: d.appliedScheduledBreakMinutes!,
          additionalBreakMinutes: d.additionalBreakMinutes!,
        }),
        overtimeMinutes: wageResult2.overtimeMinutes, nightMinutes: wageResult2.nightMinutes,
        baseAmount: wageResult2.baseAmount, overtimeAmount: wageResult2.overtimeAmount,
        nightAmount: wageResult2.nightAmount, additionalAmount: wageResult2.additionalAmount,
        deductionAmount: 0,
        weeklyHolidayAmount: 0,
        totalAmount: wageResult2.totalAmount,
        nightAllowanceApplied: wageResult2.nightAllowanceApplied,
        appliedMinimumWage: wageResult2.appliedMinimumWage,
        taxDeductionType: wageResult2.taxDeductionType,
        netWage: Math.max(0, wageResult2.netWage),
        calculatedAt: admin.firestore.FieldValue.serverTimestamp(),
        calculatedBy: callerUid,
      };
      if (wageResult2.earlyArrivalMinutes) wd.earlyArrivalMinutes = wageResult2.earlyArrivalMinutes;
      wd.earlyArrivalAmount = wageResult2.earlyArrivalAmount;
      if (wageResult2.appliedSupplementWage) wd.appliedSupplementWage = wageResult2.appliedSupplementWage;
      if (wageResult2.employmentInsuranceDeduction) wd.employmentInsuranceDeduction = wageResult2.employmentInsuranceDeduction;
      if (wageResult2.nationalPensionDeduction) wd.nationalPensionDeduction = wageResult2.nationalPensionDeduction;
      if (wageResult2.healthInsuranceDeduction) wd.healthInsuranceDeduction = wageResult2.healthInsuranceDeduction;
      if (wageResult2.ltcInsuranceDeduction) wd.ltcInsuranceDeduction = wageResult2.ltcInsuranceDeduction;
      if (wageResult2.incomeTaxDeduction) wd.incomeTaxDeduction = wageResult2.incomeTaxDeduction;
      if (wageResult2.retroactiveDeduction) wd.retroactiveDeduction = wageResult2.retroactiveDeduction;
      // [R6.3] 약속 기준 — 현재 공고값이 아니다.
      if (effectivePaySchedule.payScheduleType != null) {
        wd.payScheduleType = effectivePaySchedule.payScheduleType;
      }
      if (effectivePaySchedule.payScheduleDay != null) {
        wd.payScheduleDay = effectivePaySchedule.payScheduleDay;
      }
      // Phase 6: canonical extra-work breakdown
      wd.contractExcessMinutes = wageResult2.contractExcessMinutes;
      wd.premiumOvertimeMinutes = wageResult2.premiumOvertimeMinutes;
      if (carry) {
        wd.dailyDeductionCap = srvDailyDeductionCap(cfg);
        if (carry.carriedIn !== 0) wd.carriedInDeduction = carry.carriedIn;
        if (carry.deferred !== 0) wd.deferredDeduction = carry.deferred;
      }
      if (firstMonthExempt) wd.firstMonthExempt = true;
      const carryDelta = carry ? carry.deferred - carry.carriedIn : 0;

      tx.update(attRef2, {
        wageStatus: "calculated",
        finalWage: effectiveNetWage2,
        [SRV_CARRY_DELTA_FIELD]: carryDelta !== 0 ? carryDelta : admin.firestore.FieldValue.delete(),
        wageDetail: wd,
        yearMonth: canon.yearMonth, // [.6-P3] 근태에서 파생
        updatedAt: admin.firestore.FieldValue.serverTimestamp(),
      });
    });

    // [R8-P3B.2 §20] 계산·저장은 이미 끝났다 — 안내가 실패해도 급여는 그대로다.
    if (wageResult2.retroactiveDeduction > 0) {
      try {
        await srvNotifyRetroactiveDeduction({
          attendanceId: d.attendanceId,
          userId: userId2,
          businessId: businessId2,
          workDate: canon.date, // [.6-P3] 사용자에게 다른 날짜를 말하지 않는다
          retroactiveAmount: wageResult2.retroactiveDeduction,
          netWage: effectiveNetWage2,
        });
      } catch (e) {
        console.error(
          "⚠️ [calculateAndConfirmWage] 소급공제 안내 실패 (계산은 완료됨):", e);
      }
    }

    return {
      success: true,
      effectiveNetWage: effectiveNetWage2,
      nightMinutes: wageResult2.nightMinutes,
      nightAmount: wageResult2.nightAmount,
      totalAmount: wageResult2.totalAmount,
      contractExcessMinutes: wageResult2.contractExcessMinutes,
      premiumOvertimeMinutes: wageResult2.premiumOvertimeMinutes,
    };
  },
);

// 정정 검증(wage_finalize)이 같은 규칙·같은 요율 출처를 쓰도록 내보낸다.
export {srvApplyDeduction, srvApplyDay9Plus, srvApplyDay8Retroactive, srvRatesFromCfg, srvExpectedAdjustmentDeductions, srvInsuranceRatesUnavailableError, SRV_DEDUCTION_FIELDS, SRV_INSURANCE_RATES_BY_YEAR, srvWageCalculate, srvNightMinutes, srvActualStartOffset, srvNightMinutesInSpan};
