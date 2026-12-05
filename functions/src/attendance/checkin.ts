// attendance/checkin.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {onDocumentCreated} from "firebase-functions/v2/firestore";
import {HttpsError} from "firebase-functions/v2/https";
import {type Timestamp} from "firebase-admin/firestore";
import * as admin from "firebase-admin";
import {type WorkerDayReason} from "../commitment_dates";
import {_resolveAttendanceWorkContext, srvEffectiveAttendanceRules} from "./shared";
import type {AttendanceRulesData} from "./shared";
import {srvCommittedStartTime} from "../common/attendance";
import {
  requireAuth,
  authorizeBusiness,
} from "../common/guard";
import {ACCOUNT_STATUS_DELETING, onCall} from "../common/callable";
import {srvNormalizeIdList} from "../common/errors";
import {db} from "../common/firebase";
import {CONFIRMED_STATUSES} from "../common/statuses";
import {srvKstDateNum, srvKstDayStartMs, kstDayStartMs, kstYearMonthLoose, kstYmdCompact} from "../common/kst";

// ═══════════════════════════════════════════════════════════════════════
// [LONGTERM-DATE-ELIGIBILITY] 장기 worker-day resolver — 이 질문의 유일한 답.
//
//   장기에는 날짜별 slot이 없다. "이 사람이 그 날 일하는가"는
//
//       desiredStartDate · workDate · confirmedAt
//       actualResignDate · workEndDate
//       extraWorkDates · leaveDates · workDays
//
//   에서 **파생**된다. 그런데 그 파생을 서버 안에서 네 곳이 따로 하고
//   있었고, 각자 규칙의 다른 부분집합만 썼다:
//
//       callableCheckIn               종료 상한 없음 · workDate fallback 없음
//       _resolveAttendanceWorkContext 종료 상한 없음 · 퇴사일 없음 · fallback 없음
//       자동 NO_SHOW                   퇴사일 없음 · fallback 없음
//       srvContractConfirmedOnDay      퇴사일 없음 · 확정일 보정 없음
//
//   그래서 화면이 "근무 아님"이라고 말하는 날짜에 서버가 attendance를
//   만들어 줄 수 있었고, 그것이 곧 wage와 이체로 이어졌다. 규칙을 한 벌
//   더 베끼는 대신 **묻는 곳을 하나로** 만든다.
//
//   ── 경계 ────────────────────────────────────────────────────────
//
//   actualResignDate 는 **마지막 근무 가능일**이다(제품 정책).
//   그러므로 D 당일은 근무일이고, D+1부터 근무하지 않는다.
//   `>= actualResignDate` 로 막으면 마지막 날 하루를 지워 버린다.
//
//   workEndDate 가 없는 계약은 "무기한"이 아니라 **기간 미정**이다.
//   클라이언트가 이미 그렇게 판단하므로(근무일 0) 서버도 같게 답한다.
//   이 phase에서 open-ended 정책을 새로 만들지 않는다.
//
//   Firestore를 읽지 않는다 — 이미 읽은 appData만 본다.
// ═══════════════════════════════════════════════════════════════════════

/** 근무 대상이 아닌 이유. caller의 기존 문구를 보존하기 위해 구분한다. */
type SrvWorkerDayReason = WorkerDayReason;

/**
 * 근무 대상이 아닌 이유의 사용자 문구. 기존 문구를 그대로 보존한다.
 * @param {SrvWorkerDayReason} reason 판정 이유
 * @param {string} dayWkd 대상 날짜 요일 한글
 * @return {string} 사용자에게 보일 문장
 */
function srvWorkerDayMessage(
  reason: SrvWorkerDayReason, dayWkd: string
): string {
  switch (reason) {
  case "BEFORE_START":
    return "계약 시작일 이전에는 출근할 수 없습니다.";
  case "AFTER_RESIGN":
    return "퇴직 이후 출근할 수 없습니다.";
  case "AFTER_END":
    return "계약 종료일 이후에는 출근할 수 없습니다.";
  case "NO_END":
    return "근무 종료일이 정해지지 않아 출근할 수 없습니다. 관리자에게 문의해주세요.";
  case "LEAVE":
    return "휴무일에는 출근할 수 없습니다.";
  default:
    return `오늘(${dayWkd})은 근무 요일이 아닙니다.`;
  }
}

/**
 * [R5-ERROR-PARTIAL-R0 §5] `undefined` 필드를 뺀 사본.
 *
 *   Firestore 는 `undefined` 를 값으로 받지 않고 **문서 전체 쓰기를 거부**한다.
 *   그래서 "값이 없을 수도 있는 필드" 를 그대로 담으면, 그 필드 하나가
 *   비었다는 이유로 쓰기 전체가 INTERNAL 로 죽는다 — 실제로 wageType 이
 *   없는 지원서에서 출근이 막혔다.
 *
 *   ── 왜 null 로 바꾸지 않는가 ──────────────────────────────
 *
 *   이 필드들의 소비자는 "없으면 다른 출처에서 해상도한다" 로 동작한다.
 *   null 을 써 넣으면 "없음" 이 아니라 "없다고 확정됨" 이 되어 그 해상도
 *   경로가 달라진다. 모르는 것은 적지 않는 쪽이 맞다.
 *
 *   ── 왜 ignoreUndefinedProperties 전역 설정이 아닌가 ────────
 *
 *   전역으로 켜면 의도치 않은 undefined 도 조용히 사라진다. 그건 이
 *   Phase 가 없애려는 바로 그 종류의 은폐다. 값이 없을 수 있다고
 *   **판단한 자리에서만** 명시적으로 뺀다.
 *
 * @param {Record<string, unknown>} obj 원본
 * @return {Record<string, unknown>} undefined 키가 제거된 사본
 */
function srvOmitUndefined(
  obj: Record<string, unknown>
): Record<string, unknown> {
  const out: Record<string, unknown> = {};
  for (const [k, v] of Object.entries(obj)) {
    if (v !== undefined) out[k] = v;
  }
  return out;
}

// ═══════════════════════════════════════════════════════════
// 출근 기록 생성 시 서버 검증 — 지각 재판정 + GPS 위치 검증
// ═══════════════════════════════════════════════════════════
// [HIGH-02] 클라이언트 로컬 시각(checkIn) → 서버 타임스탬프(checkInTime) 기준 지각 재판정
// [HIGH-03] checkInLat/Lng을 사업장 좌표와 서버에서 재비교
//   반경 초과 시 checkInSuspicious:true, checkInDistance:N 마킹 (관리자 검토용)
export const onAttendanceCreated = onDocumentCreated(
  {document: "attendance/{attendanceId}", region: "asia-northeast3"},
  async (event) => {
    const data = event.data?.data();
    if (!data || !data.checkIn) return null;

    const applicationId = data.applicationId as string | undefined;
    const businessId = data.businessId as string | undefined;
    const checkInTime = data.checkIn as Timestamp | undefined;  // Dart는 'checkIn' 키로 저장
    const checkInLat = data.checkInLat as number | undefined;
    const checkInLng = data.checkInLng as number | undefined;
    const checkInMethod = data.checkInMethod as string | undefined;
    const workDate = data.workDate as Timestamp | undefined;

    if (!applicationId || !businessId || !checkInTime) return null;

    const updates: Record<string, unknown> = {};

    // yearMonth 안전망 — Dart checkIn()이 누락했을 경우 CF에서 채움
    if (!data.yearMonth && workDate) {
      // [KST-FIX] workDate.toDate().getFullYear() = UTC 기준 → KST 날짜 1일 오차
      updates.yearMonth = kstYearMonthLoose(workDate.toDate().getTime());
    }

    // 1. Application 조회 → 예정 출근 시각
    let scheduledStart: string | undefined;
    try {
      const appDoc = await db.collection("applications").doc(applicationId).get();
      if (appDoc.exists) {
        const appData = appDoc.data()!;
        const slotId = appData.slotId as string | undefined;
        const toId = appData.toId as string | undefined;
        // [INVITE-WD-1] 예정 시작 = 지원서가 약속한 시각(CheckIn·출근 화면과 같다).
        //   예전에는 슬롯 workDetails[0] 을 먼저 써서, 같은 날 다른 시간대 근무자를
        //   0번 업무 시작으로 다시 판정했다(LOCAL 재현: 정시 출근 → late 로 덮음).
        //   지원서 시각이 없을 때만, 슬롯 업무가 하나뿐이면 그 시작을 쓴다.
        //   형식이 H:MM/HH:MM 이 아니면 재판정하지 않는다(NaN 비교가 present 로 덮던 경로 차단).
        const isHm = (v: unknown): v is string =>
          typeof v === "string" && /^\d{1,2}:\d{2}$/.test(v);
        scheduledStart = isHm(appData.startTime) ? appData.startTime : undefined;
        if (!scheduledStart && slotId && toId) {
          const slotDoc = await db.collection("tos").doc(toId)
            .collection("slots").doc(slotId).get();
          if (slotDoc.exists) {
            const wds = slotDoc.data()?.workDetails as Array<{startTime?: string}> | undefined;
            const only = Array.isArray(wds) && wds.length === 1 ? wds[0]?.startTime : undefined;
            if (isHm(only)) scheduledStart = only;
          }
        }
      }
    } catch (e) {
      console.error("[onAttendanceCreated] Application 조회 실패:", e);
    }

    // 2. 지각 재판정 (서버 타임스탬프 기준)
    if (scheduledStart && workDate) {
      try {
        const checkInDate = checkInTime.toDate();
        // [KST-FIX] workDate.toMillis() = KST 자정(UTC ms). KST h:m 시각 = workDate.toMillis() + h:m ms.
        // 당일·야간교대 모두 단일 공식으로 처리 — isNextDay 분기 불필요.
        const [schedHour, schedMin] = scheduledStart.split(":").map(Number);
        const scheduledStartMs = workDate.toMillis() + (schedHour * 60 + schedMin) * 60000;
        const isLate = checkInDate.getTime() > scheduledStartMs;

        const serverStatus = isLate ? "late" : "present";
        if ((data.status as string) !== serverStatus) {
          updates.status = serverStatus;
          console.log(
            `[onAttendanceCreated] 지각 재판정: ${data.status} → ${serverStatus}` +
            ` (${event.params.attendanceId})`
          );
        }
      } catch (e) {
        console.error("[onAttendanceCreated] 지각 재판정 실패:", e);
      }
    }

    // 3. GPS 좌표 서버 검증 (gps 방식만)
    if (checkInMethod === "gps" && checkInLat != null && checkInLng != null) {
      try {
        const bizDoc = await db.collection("businesses").doc(businessId).get();
        if (bizDoc.exists) {
          const bizData = bizDoc.data()!;
          const bizLat = bizData.latitude as number | undefined;
          const bizLng = bizData.longitude as number | undefined;
          const gpsRadius = (bizData.gpsRadius as number | undefined) ?? 100;
          if (bizLat != null && bizLng != null) {
            const distM = haversineDistanceMeters(checkInLat, checkInLng, bizLat, bizLng);
            updates.checkInDistance = Math.round(distM);
            if (distM > gpsRadius * 1.5) {
              updates.checkInSuspicious = true;
              console.log(
                `[onAttendanceCreated] GPS 의심: ${Math.round(distM)}m > ` +
                `허용 ${Math.round(gpsRadius * 1.5)}m (${event.params.attendanceId})`
              );
            }
          }
        }
      } catch (e) {
        console.error("[onAttendanceCreated] 사업장 위치 조회 실패:", e);
      }
    }

    if (Object.keys(updates).length === 0) return null;
    // [MISSED-CHECKOUT-TERMINAL-GUARD] 판정 재료(`data`)는 **생성 시점 스냅샷**이다.
    //   생성 이벤트가 늦게·중복 전달되면 그 사이에 문서는 퇴근·미퇴근 처리·
    //   급여 계산으로 넘어갔을 수 있다. 예전에는 스냅샷만 보고 status 를 덮어
    //   `missed_checkout`·`early_leave` 를 `present`/`late` 로 되돌렸다.
    //   지금 문서를 같은 트랜잭션에서 다시 읽고, status 는 **생성 뒤 아무도 바꾸지
    //   않았고 아직 퇴근 전이며 급여가 열려 있을 때만** 고친다. 거리·의심 표식은
    //   생성 좌표의 고정 함수라 그대로 쓰고, yearMonth 는 비어 있을 때만 채운다.
    try {
      const ref = event.data!.ref;
      await db.runTransaction(async (tx) => {
        const cur = await tx.get(ref);
        if (!cur.exists) return;
        const c = cur.data() ?? {};
        const patch: Record<string, unknown> = {...updates};
        if (patch.status !== undefined) {
          const moved = c.status !== data.status;
          const checkedOut = c.checkOut != null;
          const wageClosed = ["calculated", "confirmed", "transferred"].includes(c.wageStatus as string);
          // [ATT-CORRECTION-GUARD] 관리자 정정이 생성 때와 같은 status 로 되돌리면 `moved` 로는
          //   보이지 않는다(자동 late → 관리자 present → 재전달이 다시 late). 정정 writer
          //   (BatchAdjustAttendanceTime·BatchCheckIn 기존 행)는 isModified·modifiedAt·modifiedBy 를
          //   남기고 출근 시각을 바꿀 수 있다. 생성 스냅샷과 하나라도 다르면 판정 재료가 낡았다.
          const tsMs = (v: unknown) =>
            v && typeof (v as Timestamp).toMillis === "function" ? (v as Timestamp).toMillis() : null;
          const corrected =
            (c.isModified === true && data.isModified !== true) ||
            tsMs(c.modifiedAt) !== tsMs(data.modifiedAt) ||
            (c.modifiedBy ?? null) !== (data.modifiedBy ?? null) ||
            tsMs(c.checkIn) !== tsMs(data.checkIn);
          if (moved || checkedOut || wageClosed || corrected) {
            delete patch.status;
            console.log(`[onAttendanceCreated] 지각 재판정 생략 — 현재 ${c.status}` +
              `${checkedOut ? "·퇴근" : ""}${wageClosed ? "·급여 " + c.wageStatus : ""}` +
              `${corrected ? "·정정" : ""} (${event.params.attendanceId})`);
          }
        }
        if (patch.yearMonth !== undefined && c.yearMonth) delete patch.yearMonth;
        if (Object.keys(patch).length > 0) tx.update(ref, patch);
      });
    } catch (e) {
      console.error("[onAttendanceCreated] 업데이트 실패:", e);
    }
    return null;
  }
);

// Haversine 공식 — 두 좌표 간 거리 (미터)
function haversineDistanceMeters(
  lat1: number, lng1: number, lat2: number, lng2: number
): number {
  const R = 6371000;
  const dLat = (lat2 - lat1) * Math.PI / 180;
  const dLng = (lng2 - lng1) * Math.PI / 180;
  const a =
    Math.sin(dLat / 2) * Math.sin(dLat / 2) +
    Math.cos(lat1 * Math.PI / 180) * Math.cos(lat2 * Math.PI / 180) *
    Math.sin(dLng / 2) * Math.sin(dLng / 2);
  return R * 2 * Math.atan2(Math.sqrt(a), Math.sqrt(1 - a));
}

// ═══════════════════════════════════════════════════════════
// ⏰ 지각 처리 — 관리자/하위관리자 출근 처리 시 호출
// [5A.2B] trustScore 시스템 제거 — lateCount/lateDates/recentLateCount 갱신만 수행
//
// 설계 원칙:
//   - 호출자(관리자/하위관리자) 권한 검증
//   - mode: "late" — lateCount+1, lateDates arrayUnion
//   - mode: "late_canceled" — lateCount-1, lateDates arrayRemove
// ═══════════════════════════════════════════════════════════
export const callableReportLate = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {userId, businessId, mode, attendanceId} = request.data as {
      userId: string;
      businessId: string;
      mode: "late" | "late_canceled";
      attendanceId?: string;
    };

    if (!userId || !businessId || !mode) {
      throw new HttpsError("invalid-argument", "userId, businessId, mode 필수");
    }
    if (mode !== "late" && mode !== "late_canceled") {
      throw new HttpsError("invalid-argument", "mode는 late 또는 late_canceled");
    }
    // [MEDIUM] attendanceId 필수화 — null 경로에서 멱등성 체크 우회로 lateCount 중복 증가 가능
    if (!attendanceId) {
      throw new HttpsError("invalid-argument", "attendanceId 필수");
    }

    // 호출자 권한 검증 (해당 사업장 관리자/하위관리자/슈퍼어드민) — [J05] 사업장 관계만(membership-only · 새 플래그 없음).
    //   역할 이름으로 경로를 가르지 않는다(다른 사업장 소유자가 이 사업장 하위 관리자여도 관계로 통과) · 계정 상태.
    const {relation: lateCallerRelation} = await authorizeBusiness(callerUid, businessId);

    // [SEC-06] userId가 해당 businessId 소속 근무자인지 서버 검증
    // SUPER_ADMIN은 모든 사업장 조회 권한이 있으므로 소속 검증 면제
    if (lateCallerRelation !== "superAdmin") {
      const memberSnap = await db.collection("applications")
        .where("uid", "==", userId)
        .where("businessId", "==", businessId)
        .where("status", "in", ["CONFIRMED", "CONTRACT_PENDING"])
        .limit(1)
        .get();
      if (memberSnap.empty) {
        throw new HttpsError("invalid-argument", "해당 사업장 소속 활성 근무자가 아닙니다.");
      }
    }

    // [5A.2B] trustScore 규칙 제거 — rulesData/maxScore/decreaseRules/latePoints 불필요
    const userRef = db.collection("users").doc(userId);
    const attRef = db.collection("attendance").doc(attendanceId);

    await db.runTransaction(async (tx) => {
      // 멱등성 체크 — 같은 attendance에 중복 호출 방지
      const attSnap = await tx.get(attRef);
      // [MEDIUM-3-FIX] attendanceId → userId/businessId 소속 교차검증
      // 미검증 시: 관리자가 attendanceId=다른 근무자 A, userId=근무자 B 로 호출하면
      // 멱등성 플래그는 A의 attendance에 기록되지만 lateCount는 B에 누적 →
      // A의 attendance로 재호출 시 플래그가 없어 B에 중복 lateCount 가능
      // [LOW-3 수정 2026-07-15] 비존재 attendanceId → 명확한 not-found 에러 반환 (기존: tx.update NOT_FOUND 오류)
      if (!attSnap.exists) {
        throw new HttpsError("not-found", "attendance 문서를 찾을 수 없습니다.");
      }
      // [5A.2B] storedLatePoints 제거 — trustScore reversal 불필요. storedLateTimestamp는 lateDates arrayRemove에 사용
      let storedLateTimestamp: admin.firestore.Timestamp | undefined;
      if (attSnap.exists) {
        const attData = attSnap.data()!;
        if (attData.userId !== userId || attData.businessId !== businessId) {
          throw new HttpsError("permission-denied", "attendance 소유권 검증 실패");
        }
        const alreadyApplied = attData.latePenaltyApplied;
        if (mode === "late" && alreadyApplied === true) return;
        if (mode === "late_canceled" && alreadyApplied !== true) return;
        storedLateTimestamp = attData.latePenaltyTimestamp as admin.firestore.Timestamp | undefined;
      }

      const userSnap = await tx.get(userRef);
      if (!userSnap.exists) return;
      const userData = userSnap.data()!;
      const currentLateCount = (userData.lateCount ?? 0) as number;
      const lateDates = (userData.lateDates as admin.firestore.Timestamp[] | undefined) ?? [];
      const cutoff90dLate = new Date(Date.now() - 90 * 24 * 60 * 60 * 1000);

      let newLateCount: number;
      let newRecentLateCount: number;
      const lateUserUpdates: Record<string, unknown> = {};

      if (mode === "late") {
        newLateCount = currentLateCount + 1;
        const nowTsLate = admin.firestore.Timestamp.now();
        const recent90dLateCount = lateDates.filter((t) => t.toDate() >= cutoff90dLate).length + 1;
        newRecentLateCount = recent90dLateCount;
        lateUserUpdates.lateDates = admin.firestore.FieldValue.arrayUnion(nowTsLate);
        lateUserUpdates.recentLateCount = newRecentLateCount;
        // attendance 문서에 timestamp 저장 (late_canceled 시 lateDates 정확히 제거하기 위해)
        storedLateTimestamp = nowTsLate;
      } else {
        newLateCount = Math.max(0, currentLateCount - 1);
        const currentRecentLate = (userData.recentLateCount as number | undefined) ?? 0;
        newRecentLateCount = Math.max(0, currentRecentLate - 1);
        lateUserUpdates.recentLateCount = newRecentLateCount;
        // lateDates 배열에서 해당 timestamp 제거 (구버전 호환: storedLateTimestamp 없으면 skip)
        if (storedLateTimestamp != null) {
          lateUserUpdates.lateDates = admin.firestore.FieldValue.arrayRemove(storedLateTimestamp);
        }
      }

      // [5A.2B] trustScore write 제거 — lateCount + lateDates 갱신만 수행
      tx.update(userRef, {lateCount: newLateCount, ...lateUserUpdates});

      // 멱등성 플래그 갱신 + timestamp 저장 (late_canceled 시 lateDates arrayRemove 근거)
      tx.update(attRef, {
        latePenaltyApplied: mode === "late",
        ...(mode === "late" ? {
          latePenaltyTimestamp: storedLateTimestamp,
        } : {}),
      });
      // [5A.2B] trust_score_history write 제거
    });

    return {success: true};
  },
);

// 출퇴근 기록 배치 리셋 — wageCalculated/wageConfirmed/wageTransferred 건 서버에서 재차 제외
export const callableBatchResetAttendance = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {businessId, attendanceIds} = request.data as {businessId: string; attendanceIds: string[]};
    if (!businessId || !Array.isArray(attendanceIds) || attendanceIds.length === 0) {
      throw new HttpsError("invalid-argument", "businessId와 attendanceIds가 필요합니다.");
    }
    if (attendanceIds.length > 200) {
      throw new HttpsError("invalid-argument", "한 번에 최대 200건까지 처리 가능합니다.");
    }
    // [판정293] 입력 고유화 — 같은 id 두 번이면 응답 수치(처리 수 등)가 틀렸다.
    const rsIds = srvNormalizeIdList(attendanceIds as unknown[], "attendanceIds");

    // [J01] 대상 사업장 관계로 판정 — 역할 이름(BUSINESS_ADMIN)으로 권한 플래그를 건너뛰지 않는다.
    await authorizeBusiness(callerUid, businessId, {perm: "canManageWorkers"});
    // [PERM-WORKERS-02] 서브어드민 canManageWorkers 세부 권한 검증 — callableBatchSetNoShow와 대칭

    const now = admin.firestore.FieldValue.serverTimestamp();
    const skipped: string[] = [];

    // [BATCH-RACE-FIX] 비트랜잭션 batch → 단일 트랜잭션으로 전환
    // 기존: Promise.all(reads) → batch.commit() — read-commit 사이 wageStatus 변경 시 임금 확정 기록 초기화 가능
    // 수정: 200 reads + N writes 단일 트랜잭션 (ops 최대 400, Firestore 한도 500 이내)
    await db.runTransaction(async (tx) => {
      const snaps = await Promise.all(
        rsIds.map((id) => tx.get(db.collection("attendance").doc(id)))
      );
      for (const snap of snaps) {
        if (!snap.exists) continue;
        const data = snap.data()!;
        // [SEC] businessId 교차검증 — 다른 사업장 근태 조작 차단
        if (data.businessId !== businessId) { skipped.push(snap.id); continue; }
        if (data.wageStatus === "calculated" ||
            data.wageStatus === "confirmed" ||
            data.wageStatus === "transferred") {
          skipped.push(snap.id);
          continue;
        }
        tx.update(snap.ref, {
          checkIn: admin.firestore.FieldValue.delete(),
          checkOut: admin.firestore.FieldValue.delete(),
          status: admin.firestore.FieldValue.delete(),
          workHours: admin.firestore.FieldValue.delete(),
          wageStatus: "pending",
          wageDetail: admin.firestore.FieldValue.delete(),
          yearMonth: admin.firestore.FieldValue.delete(),
          updatedAt: now,
        });
      }
    });

    return {success: true, processed: rsIds.length - skipped.length, skipped};
  }
);

// ═══════════════════════════════════════════════════════════
// H-1 MEDIUM: 출근/퇴근/시간조정/adminConfirmed CF 이전
// ═══════════════════════════════════════════════════════════

const VALID_ATTENDANCE_STATUS = new Set(["present", "late", "early_leave", "absent"]);

interface CheckInEntry {
  applicationId: string;
  workDateMs: number;
  userId: string;
  businessId: string;
  businessName: string;
  workType: string;
  status: string;
  checkInMs: number; // checkIn DateTime 밀리초
  attendanceId?: string; // 기존 레코드 업데이트 시
}

// 출근 배치 처리 — confirmed/transferred 건 서버 재검증 후 skip
export const callableBatchCheckIn = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {businessId, entries} = request.data as {businessId: string; entries: CheckInEntry[]};
    if (!businessId || !Array.isArray(entries) || entries.length === 0) {
      throw new HttpsError("invalid-argument", "businessId와 entries가 필요합니다.");
    }
    if (entries.length > 200) {
      throw new HttpsError("invalid-argument", "한 번에 최대 200건까지 처리 가능합니다.");
    }

    // [J01 · PERM-WORKERS-03] 대상 사업장 관계 + canManageWorkers(역할 이름으로 건너뛰지 않는다).
    const {bizData: batchCheckInBizData} =
      await authorizeBusiness(callerUid, businessId, {perm: "canManageWorkers"});
    // [R6.0B] 시각 경계는 사업장 규칙에서 온다 — 클라이언트 전달값은 쓰지 않는다.
    // [R7-PAYROLL-POLICY.3] 규칙은 **건별**로 정한다 — 확정 시 snapshot 이
    //   있으면 그것이 우선이므로, 루프 밖에서 하나로 뽑아 쓰지 않는다.

    const now = admin.firestore.FieldValue.serverTimestamp();
    let successCount = 0;
    // [R5-R0.1 §13] 처리하지 못한 건과 그 분류. 내부 메시지는 담지 않는다.
    const failures: {applicationId: string; reason: string}[] = [];

    // Phase 1: 유효하지 않은 status 건 사전 필터
    //   여기서 걸러진 건도 "처리하지 못한 건"이다 — 조용히 사라지지 않는다.
    const validEntries = entries.filter(e => {
      if (!VALID_ATTENDANCE_STATUS.has(e.status)) {
        console.error(`출근 처리 건너뜀 — 유효하지 않은 status: ${e.status} (${e.applicationId})`);
        failures.push({applicationId: e.applicationId, reason: "invalidStatus"});
        return false;
      }
      return true;
    });

    // [AUD-1 A9] 같은 근태(id 또는 지원서+KST 근무일)를 두 항목이 가리키면 — 내용이 같으면 하나로, 다르면 쓰기 전에 거절
    //   (BatchSetNoShow NOSHOW_ENTRY_CONFLICT 와 같은 규칙 · 예전: 병렬 처리라 뒤 항목이 앞 항목을 덮을 수 있었다).
    {
      const seenCi = new Map<string, string>();
      const dedup: CheckInEntry[] = [];
      for (const e of validEntries) {
        const rid = e.attendanceId ?? `${e.applicationId}_${kstYmdCompact(Number(e.workDateMs))}`;
        const sig = JSON.stringify([e.applicationId ?? null, e.workDateMs ?? null, e.userId ?? null, e.status ?? null,
          e.checkInMs ?? null, e.attendanceId ?? null]);
        const prev = seenCi.get(rid);
        if (prev === undefined) { seenCi.set(rid, sig); dedup.push(e); continue; }
        if (prev !== sig) {
          throw new HttpsError("invalid-argument", "같은 출근 기록에 서로 다른 처리가 함께 들어왔습니다.",
            {code: "CHECKIN_ENTRY_CONFLICT", attendanceId: rid});
        }
      }
      validEntries.length = 0;
      validEntries.push(...dedup);
    }

    // Phase 2: [PERF-2026-07-16] 순차 → chunk-20 병렬 처리
    // attendanceId 경로: 1 read + 1 write / 신규 경로: 2 reads + 1 write → chunk-20 최대 60 ops
    const CHUNK_CI = 20;
    for (let ci = 0; ci < validEntries.length; ci += CHUNK_CI) {
      const chunk = validEntries.slice(ci, ci + CHUNK_CI);
      const chunkResults = await Promise.allSettled(
        chunk.map(async (entry): Promise<string | null> => {
          const {applicationId, workDateMs, userId, businessName, workType, status, checkInMs, attendanceId} = entry;
          // [HIGH-02-FIX] workDateMs = Dart KST 자정 UTC ms → getFullYear()는 UTC 기준 → 전날 날짜
          const workDate = new Date(workDateMs);
          const checkInTs = admin.firestore.Timestamp.fromMillis(checkInMs);

          try {
            // [L3-FIX] applicationId → userId 교차검증 — 타 근로자 UID 지정으로 TrustScore 조작 차단
            // [BATCH-CHECKIN-BIZ-FIX] businessId 교차검증 — 타 사업장 근무자 명의 기록 차단
            // [R6.0B] 두 경로가 같은 약속을 기준으로 판단하도록 지원서 read를 앞으로 옮겼다.
            const appVerifySnap = await db.collection("applications").doc(applicationId).get();
            if (!appVerifySnap.exists || appVerifySnap.data()!.uid !== userId ||
                appVerifySnap.data()!.businessId !== businessId) {
              console.error(`출근 처리 건너뜀 — userId 또는 businessId 불일치 (${applicationId})`);
              return "ownerMismatch";
            }
            // [R6.0B] 시각 권한 게이트 — 신규/기존 양쪽 경로 공통.
            //   일반 운영 버튼이 약속 밖 유급근로를 만들지 않게 한다.
            // [R7-PAYROLL-POLICY.3] 관리자 경로도 **같은 기준**을 쓴다.
            //   self 와 admin 이 서로 다른 정책으로 판정하면 같은 근무에
            //   두 기준이 생긴다. 확정 시 snapshot 이 있으면 그것을 쓴다.
            const ciTimeGate = await srvBatchCheckInTimeGate(
              applicationId, appVerifySnap.data()!, workDateMs, checkInMs,
              srvEffectiveAttendanceRules(
                appVerifySnap.data(), batchCheckInBizData));
            if (ciTimeGate) {
              console.warn(`출근 처리 건너뜀 — ${ciTimeGate} (${applicationId})`);
              return ciTimeGate;
            }
            // [BUSINESS-ARCHIVE] 운영 종료한 사업장의 근무 — 새 근무를 만들지 않는다.
            //   [ARCHIVE-FUTURE-WORK-FENCE] 장기만 보던 것을 단기까지 넓혔다(같은 경계).
            //   최초 출근 기록(두 경로 모두)은 **새 근무 사실**이다. 종료 **이전에 시작한**
            //   근무만 기록할 수 있다: 종료일 다음 날부터는 거절, 종료일 당일은 출근 시각이
            //   종료 시각보다 앞설 때만 허용(그날 실제로 일하다 문을 닫은 경우). 이미 있는
            //   출근의 퇴근·시간 정정은 이 callable 이 아니다(BatchCheckOut·AdjustAttendanceTime).
            if (srvArchivedNewWorkBlocked(appVerifySnap.data()!, batchCheckInBizData, workDateMs, checkInMs)) {
              console.warn(`출근 처리 건너뜀 — 운영 종료 뒤 새 근무 (${applicationId})`);
              return "businessClosed";
            }
            if (attendanceId) {
              // [CF-HIGH-1-FIX] TOCTOU 방지 — get+update를 runTransaction으로 원자화
              // callableBatchCheckOut non-resetWageDetail 경로와 동일 패턴 적용
              const ref = db.collection("attendance").doc(attendanceId);
              // [R6.0B] 건너뛴 건을 성공으로 세지 않는다 — PARTIAL ≠ SUCCESS.
              //   이전에는 tx 안에서 그냥 return 했고 바깥은 그것을 처리 완료로 집계했다.
              return await db.runTransaction(async (tx): Promise<string | null> => {
                // [R7-P4.4E.11C.0C.0b §12] 최초 출근 기록은 **새 근무 사실**
                //   이다(이 경로는 기존 시간 수정을 거부한다 — 수정은
                //   AdjustAttendanceTime). 호출자가 관리자라도 대상 근로자가
                //   탈퇴 freeze 에 들어갔으면 만들지 않는다.
                const ciFrozen = await srvAccountFreezeReasonInTx(tx, userId);
                if (ciFrozen) return ciFrozen;
                // [ARCHIVE-WRITER-FENCE] 종료 판정을 같은 사업장 문서로 트랜잭션 안에서 다시 한다.
                if (await srvArchivedNewWorkBlockedInTx(tx, businessId, appVerifySnap.data()!, workDateMs, checkInMs)) {
                  return "businessClosed";
                }
                const snap = await tx.get(ref);
                if (snap.exists) {
                  const snapData = snap.data()!;
                  // [SEC] businessId 교차검증 — 다른 사업장 근태 조작 차단
                  if (snapData.businessId !== businessId) return "ownerMismatch";
                  // [N7S · D296-ATT-01] 근태 id 는 요청한 그 근무(지원서·근로자·KST 근무일)의 문서여야 한다.
                  //   예전: 사업장만 보고 기록 — 오늘(12-01) 출근 시각이 어제(11/30) 근태 문서에 들어가 지난 노쇼가 근무완료·11월 급여가 됐다.
                  if ((snapData.applicationId != null && snapData.applicationId !== applicationId) ||
                      (snapData.userId != null && snapData.userId !== userId)) return "ownerMismatch";
                  {
                    const ciDocDay = snapData.workDate as admin.firestore.Timestamp | undefined;
                    if (!ciDocDay || typeof ciDocDay.toDate !== "function" ||
                        srvKstDateNum(ciDocDay.toDate()) !== srvKstDateNum(new Date(workDateMs))) return "attendanceDayMismatch";
                  }
                  const ws = snapData.wageStatus as string | undefined;
                  // [P1-WF-01] calculated/confirmed/transferred 모두 차단
                  // calculated: stale wage snapshot이 confirmFinalWage에 그대로 confirmed될 수 있음
                  // correction은 AdjustAttendanceTime canonical path 사용
                  if (ws === "confirmed" || ws === "transferred") return "wageAlreadySettled";
                  if (ws === "calculated") return "wageAlreadyCalculated";
                  // [6d4a 재시도 · SERVER-MERGE-1] 같은 요청자·대상·시각·상태로 이미 기록된 근태면 성공(쓰기 0) — 응답 유실 재전송이
                  //   '이미 출근' 실패로 보이지 않게. DEV 10-26 21:18 일괄출근 배포(lib e9173135) 변경을 옮겼다.
                  if (snapData.checkIn != null && (snapData.checkIn as admin.firestore.Timestamp).toMillis() === checkInMs &&
                      snapData.status === status && snapData.checkInMethod === "manual" && snapData.modifiedBy === callerUid &&
                      snapData.applicationId === applicationId && snapData.userId === userId) return null;
                  // [P1-WF-01] 기존 checkIn 존재 → BatchCheckIn 불허
                  // JTBD: BatchCheckIn = 최초 출근 기록 전용. 기존 시간 수정은 AdjustAttendanceTime.
                  if (snapData.checkIn != null) return "alreadyCheckedIn";
                  // [6d4a · SERVER-MERGE-1] attendanceId 경로도 장기 근무의 비근무일(휴무·퇴사 뒤·요일 밖)에는 출근을 만들지 않는다.
                  const ciDayTs = snapData.workDate as admin.firestore.Timestamp | undefined;
                  if (ciDayTs && appVerifySnap.data()!.type === "long_term") {
                    const ciCtx = await _resolveAttendanceWorkContext(ciDayTs.toMillis(), appVerifySnap.data()!, db);
                    if (!ciCtx.valid) return "invalidWorkContext";
                  }
                  // [5A.1-P1-WF-01] 미래 날짜 attendance checkIn 차단
                  const attWorkDateTs = snapData.workDate as admin.firestore.Timestamp | undefined;
                  if (attWorkDateTs) {
                    const todayKSTStartMs = kstDayStartMs(Date.now());
                    if (attWorkDateTs.toMillis() > todayKSTStartMs) return "futureDate";
                  }
                }
                // [MISSED-CHECKOUT-WRITER] 출근 기록이 없던 문서(초기화 뒤 등)에 출근을 새로 채운다.
                //   `checkOut` 키가 없으면 미퇴근 조회(`checkOut == null`)에서 빠진다 — 그 전이에만
                //   null 을 남긴다. 실제 퇴근 시각이 있는 문서는 키를 싣지 않아 그대로 둔다.
                const keepUpdateCheckOut = snap.exists && snap.data()?.checkOut != null;
                tx.update(ref, {
                  checkIn: checkInTs,
                  ...(keepUpdateCheckOut ? {} : {checkOut: null}),
                  checkInMethod: "manual",
                  status,
                  isModified: true,
                  modifiedAt: now,
                  modifiedBy: callerUid,
                  updatedAt: now,
                });
                return null;
              });
            } else {
              // 신규 출근 기록 — wageStatus='pending' 고정
              // [R5.3E.1] 확정 상태 검증 — 취소된 지원서에 새 출근 기록을 만들지 않는다.
              //   cancel ‖ check-in에서 취소가 먼저 이긴 경우 현재 상태 기준으로 처리한다.
              //   (기존 row를 고치는 attendanceId 경로는 근태 정정 flow이므로 대상 아님)
              const batchCiStatus = (appVerifySnap.data()!.status as string | undefined) ?? "";
              if (!CONFIRMED_STATUSES.includes(batchCiStatus)) {
                console.warn(`출근 처리 건너뜀 — 확정 상태가 아님 (${applicationId}): ${batchCiStatus}`);
                return "invalidState";
              }
              // [5A.1-P1-WF-01] 미래 날짜 신규 출근 기록 생성 차단
              const todayKSTStartMs_ci = kstDayStartMs(Date.now());
              if (workDateMs > todayKSTStartMs_ci) {
                console.warn(`출근 처리 건너뜀 — 미래 날짜 (${applicationId})`);
                return "futureDate";
              }
              // [5A.1-P1-WF-04] Application canonical 근무일·업무 컨텍스트 검증
              // callableCheckInAttendance HIGH-CHECKIN-01/02 동일 패턴 — wrong-date/비근무일 차단
              const workCtx = await _resolveAttendanceWorkContext(workDateMs, appVerifySnap.data()!, db);
              if (!workCtx.valid) {
                // [6d4a 재시도 · SERVER-MERGE-1] 같은 요청자·대상·시각·상태로 이미 만든 근태가 있으면 성공(쓰기 0).
                const replayId = `${applicationId}_${kstYmdCompact(workDateMs)}`;
                const rd = (await db.collection("attendance").doc(replayId).get()).data();
                if (rd && rd.checkIn != null && (rd.checkIn as admin.firestore.Timestamp).toMillis() === checkInMs && rd.status === status &&
                    rd.checkInMethod === "manual" && rd.modifiedBy === callerUid && rd.applicationId === applicationId && rd.userId === userId) {
                  return null;
                }
                console.warn(`출근 처리 건너뜀 — 유효하지 않은 근무 컨텍스트 (${applicationId}): ${workCtx.reason}`);
                return "invalidWorkContext";
              }
              const dateStr = kstYmdCompact(workDateMs);
              const docId = `${applicationId}_${dateStr}`;
              // [R7-P4.4E.11C.0C.0b §12·§17] 신규 생성도 **같은 transaction**
              //   안에서 판정한다. 예전에는 기존 문서 조회가 밖에 있고
              //   생성이 `.set()` 단독이었다 — 그 사이에 탈퇴 freeze 가
              //   commit 돼도 새 근무 사실이 그대로 만들어졌다.
              const newCiRef = db.collection("attendance").doc(docId);
              return await db.runTransaction(async (tx): Promise<string | null> => {
                const ciNewFrozen = await srvAccountFreezeReasonInTx(tx, userId);
                if (ciNewFrozen) return ciNewFrozen;
                // [ARCHIVE-WRITER-FENCE] 종료 판정을 같은 사업장 문서로 트랜잭션 안에서 다시 한다.
                if (await srvArchivedNewWorkBlockedInTx(tx, businessId, appVerifySnap.data()!, workDateMs, checkInMs)) {
                  return "businessClosed";
                }
                // [BATCH-CHECKIN-WAGE-FIX] 신규 생성 경로에서도 confirmed/transferred 덮어쓰기 차단
                const existingSnap = await tx.get(newCiRef);
                if (existingSnap.exists) {
                  const exd = existingSnap.data() ?? {};
                  const existWs = exd.wageStatus as string | undefined;
                  if (existWs === "confirmed" || existWs === "transferred") {
                    console.error(`출근 처리 건너뜀 — 이미 임금 확정/이체 완료 (${docId})`);
                    return "wageAlreadySettled";
                  }
                  // [AUD-1 A9] id 경로와 같은 규칙 — 예전: id 없는 재전송이 calculated(급여 계산 끝) 근태를 pending 으로 되돌리고
                  //   finalWage·wageDetail 은 남긴 채 checkIn 을 덮었다. 같은 요청자·시각·상태 재시도는 성공(쓰기 0).
                  if (existWs === "calculated") return "wageAlreadyCalculated";
                  if (exd.checkIn != null) {
                    if ((exd.checkIn as admin.firestore.Timestamp).toMillis() === checkInMs && exd.status === status &&
                        exd.checkInMethod === "manual" && exd.modifiedBy === callerUid) return null;
                    return "alreadyCheckedIn";
                  }
                }
                // [R5-R0 §5] 같은 이유로 여기도 undefined 를 걸러 낸다.
                //   이쪽은 try/catch 안이라 죽어도 조용히 "실패 1건" 으로만
                //   남았다 — 관리자는 왜 안 됐는지 알 수 없었다.
                // [MISSED-CHECKOUT-WRITER] 앱 출근과 같은 이유로 퇴근 전 상태를 null 로 남긴다.
                //   단 이 set 은 merge 다 — 같은 id 의 기존 문서에 퇴근 시각이 있으면
                //   null 로 지우지 않는다(그 경우 키를 싣지 않아 기존 값이 남는다).
                const keepExistingCheckOut = existingSnap.exists && existingSnap.data()?.checkOut != null;
                tx.set(newCiRef, srvOmitUndefined({
                  applicationId,
                  userId,
                  businessId,
                  businessName,
                  workDate: admin.firestore.Timestamp.fromDate(workDate),
                  // [5A.1-P1-WF-13] workType: Application.selectedWorkType 우선 (클라이언트 위조 차단)
                  // callableCheckInAttendance L19967~19970 workType 교차검증 동일 원칙
                  workType: workCtx.canonicalWorkType ?? workType,
                  checkIn: checkInTs,
                  ...(keepExistingCheckOut ? {} : {checkOut: null}),
                  checkInMethod: "manual",
                  status,
                  isModified: false,
                  modifyRequested: false,
                  // [R6.0B §5] 관리자가 대신 만든 기록이다 — 누가 만들었는지 남긴다.
                  //   checkInMethod="manual"은 "어떻게"만 말하고 "누가"를 말하지 않았다.
                  //   기존 수정 경로와 같은 canonical actor 필드를 재사용한다.
                  modifiedBy: callerUid,
                  modifiedAt: now,
                  wageStatus: "pending",
                  // [5A.1-SNAPSHOT-PARITY] TO 레벨 임금 고정 snapshot — callableCheckInAttendance L20025~20026 parity
                  // 파트 전환 후에도 해당 날짜 기준 임금으로 계산되도록 보존
                  snapshotWage: workCtx.snapshotWage,
                  snapshotWageType: workCtx.snapshotWageType,
                  createdAt: now,
                  updatedAt: now,
                }), {merge: true});
                return null;
              });
            }
            return null;
          } catch (e) {
            // [§13] 내부 메시지·스택은 응답에 싣지 않는다 — 분류만 내보낸다.
            console.error(`출근 처리 실패 (${applicationId}):`, e);
            return "unknownError";
          }
        })
      );
      chunkResults.forEach((r, idx) => {
        if (r.status !== "fulfilled") {
          failures.push({applicationId: chunk[idx].applicationId, reason: "unknownError"});
          return;
        }
        if (r.value === null) successCount++;
        else failures.push({applicationId: chunk[idx].applicationId, reason: r.value});
      });
    }

    // [R5-R0.1 §12·§13·§14] 일부만 처리된 사실을 숨기지 않는다.
    //
    //   이전에는 {processed, total}만 돌려줬다. 8/10이면 화면은 "8명
    //   처리"라고만 말했고, 관리자는 나머지 2명이 왜 빠졌는지 알 방법이
    //   없었다 — 실패가 성공 옆에 조용히 묻혔다.
    return {
      success: true,
      processed: successCount,
      failed: failures.length,
      total: entries.length,
      failures,
    };
  }
);

interface CheckOutEntry {
  attendanceId: string;
  checkOutMs: number;
  workHours: number;
  status: string;
  resetWageDetail: boolean;
}

// 퇴근 배치 처리 — transferred 건 서버 재검증, resetWageDetail 시 트랜잭션으로 TOCTOU 방어
export const callableBatchCheckOut = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {businessId, entries} = request.data as {businessId: string; entries: CheckOutEntry[]};
    if (!businessId || !Array.isArray(entries) || entries.length === 0) {
      throw new HttpsError("invalid-argument", "businessId와 entries가 필요합니다.");
    }
    if (entries.length > 200) {
      throw new HttpsError("invalid-argument", "한 번에 최대 200건까지 처리 가능합니다.");
    }

    // [J01] 대상 사업장 관계로 판정 — 역할 이름(BUSINESS_ADMIN)으로 권한 플래그를 건너뛰지 않는다.
    await authorizeBusiness(callerUid, businessId, {perm: "canManageWorkers"});
    // [PERM-WORKERS-04] 서브어드민 canManageWorkers 세부 권한 검증 — callableBatchSetNoShow와 대칭

    const now = admin.firestore.FieldValue.serverTimestamp();
    let successCount = 0;
    // [R5-R0.2 §5] 처리하지 못한 건을 분류와 함께 센다.
    //   출근과 같은 mental model 이지만 분류는 퇴근의 실제 분기에서 나온다.
    //   entry 단위로 센다 — processed + failed == total 이 성립해야 한다.
    const failures: {attendanceId: string; reason: string}[] = [];
    const addFailure = (id: string, reason: string) => {
      failures.push({attendanceId: id, reason});
    };

    // Phase 1: workHours 범위·status 유효성 사전 필터
    //   [§5] 여기서 걸러진 건도 "처리하지 못한 건"이다 — 조용히 사라지지 않는다.
    // [AUD-1 A8] 같은 근태가 두 번이면(시각이 다를 수 있다) 어느 쪽이 맞는지 서버가 정할 수 없다 — 쓰기 전 전체 거절.
    {
      const seenCo = new Set<string>();
      for (const e of entries as unknown[]) {
        const id = (e as {attendanceId?: unknown} | null)?.attendanceId;
        if (typeof id !== "string" || id.length === 0 || id.includes("/")) {
          throw new HttpsError("invalid-argument", "attendanceId 형식이 올바르지 않습니다.", {code: "INVALID_ATTENDANCE_ID"});
        }
        if (seenCo.has(id)) {
          throw new HttpsError("invalid-argument", "같은 출근기록이 두 번 들어 있습니다. 한 번씩만 보내 주세요.",
            {code: "DUPLICATE_ATTENDANCE_ID", attendanceId: id});
        }
        seenCo.add(id);
      }
    }
    const validEntries = entries.filter((e) => {
      // [L4-FIX] workHours 상한 검증 — 관리자가 24시간 초과 근무시간 입력으로 임금 부풀리기 차단
      // [AUD-1 A8] 숫자(유한 · 0–24)만 — 문자열("100000")·NaN 은 근로자 누적 근무시간 트리거로 번졌다.
      if (typeof e.workHours !== "number" || !Number.isFinite(e.workHours) || e.workHours < 0 || e.workHours > 24) {
        addFailure(e.attendanceId, "invalidWorkHours"); return false;
      }
      if (typeof e.checkOutMs !== "number" || !Number.isFinite(e.checkOutMs)) {
        addFailure(e.attendanceId, "invalidCheckOut"); return false;
      }
      if (!VALID_ATTENDANCE_STATUS.has(e.status)) {
        console.error(`퇴근 처리 건너뜀 — 유효하지 않은 status: ${e.status} (${e.attendanceId})`);
        addFailure(e.attendanceId, "invalidStatus"); return false;
      }
      return true;
    });

    // Phase 2: [PERF-M3] 순차 → chunk-20 병렬 처리 (callableBatchCheckIn과 동일 패턴)
    const CHUNK_CO = 20;
    for (let ci = 0; ci < validEntries.length; ci += CHUNK_CO) {
      const chunk = validEntries.slice(ci, ci + CHUNK_CO);
      const coResults = await Promise.allSettled(
        chunk.map(async (entry): Promise<string | null> => {
          const {attendanceId, checkOutMs, workHours, status, resetWageDetail} = entry;
          const ref = db.collection("attendance").doc(attendanceId);
          try {
            if (resetWageDetail) {
              // wageCalculated → pending 리셋 시 트랜잭션: 동시에 confirmed/transferred 전환 방어
              return db.runTransaction(async (tx): Promise<string | null> => {
                const snap = await tx.get(ref);
                if (!snap.exists) return "attendanceMissing";
                const snapData = snap.data()!;
                // [SEC] businessId 교차검증 — 다른 사업장 근태 조작 차단
                if (snapData.businessId !== businessId) return "ownerMismatch";
                // [CONTRACT-DISPATCH-B2] 출근 기록이 없는 근태에 퇴근·상태·근무시간을 쓰지 않는다(일하지 않은 사람을 근무자로 만들지 않는다). 이 행만 건너뛴다.
                if (snapData.checkIn == null) return "notCheckedIn";
                // [AUD-1 A8] 퇴근은 출근보다 뒤 · workHours 는 출근~퇴근 경과보다 길 수 없다(휴게를 빼면 더 짧다).
                {
                  const ciMs = (snapData.checkIn as admin.firestore.Timestamp).toMillis();
                  if (checkOutMs <= ciMs) return "checkOutBeforeCheckIn";
                  // [N7C · 판정303r C] 퇴근 punch ↔ 근무일 결속(근무일 0시 ~ 다음날 24시 · 야간 다음날 퇴근 유지). 경과 시간 상한은 두지 않는다.
                  {
                    const coDay = snapData.workDate as admin.firestore.Timestamp | undefined;
                    if (coDay && typeof coDay.toMillis === "function" && !srvCheckOutOnWorkDay(coDay.toMillis(), checkOutMs)) {
                      return "attendanceDayMismatch";
                    }
                  }
                  if (workHours > (checkOutMs - ciMs) / 3600000 + 0.01) return "workHoursExceedsElapsed";
                }
                const ws = snapData.wageStatus as string | undefined;
                if (ws === "confirmed" || ws === "transferred") return "wageAlreadySettled";
                // [5A.1-P1-WF-06] 미래 날짜 attendance checkOut 차단
                const coWorkDateTs = snapData.workDate as admin.firestore.Timestamp | undefined;
                if (coWorkDateTs) {
                  const todayKSTStartMs_co = kstDayStartMs(Date.now());
                  if (coWorkDateTs.toMillis() > todayKSTStartMs_co) return "futureDate";
                }
                tx.update(ref, {
                  checkOut: admin.firestore.Timestamp.fromMillis(checkOutMs),
                  checkOutMethod: "manual",
                  workHours,
                  status,
                  wageStatus: "pending",
                  wageDetail: admin.firestore.FieldValue.delete(),
                  // [CF-MED-2-FIX] finalWage/yearMonth 삭제 — callableWageCancel 패턴과 통일
                  // pending 복귀 시 stale finalWage/yearMonth가 잔류하면 daily_auto_8 소급 공제 계산 오류
                  finalWage: admin.firestore.FieldValue.delete(),
                  yearMonth: admin.firestore.FieldValue.delete(),
                  updatedAt: now,
                });
                return null;
              });
            } else {
              // 단순 퇴근 기록 — TOCTOU 방지를 위해 runTransaction 사용
              return db.runTransaction(async (tx): Promise<string | null> => {
                const snap = await tx.get(ref);
                let coServerWs: string | undefined;
                // [R5-R0.2 §4] 없는 근태에 update 하면 NOT_FOUND 로 catch 에
                //   떨어져 unknownError 가 됐다. 실제 이유를 그대로 말한다.
                if (!snap.exists) return "attendanceMissing";
                {
                  const snapData = snap.data()!;
                  // [SEC] businessId 교차검증 — 다른 사업장 근태 조작 차단
                  if (snapData.businessId !== businessId) return "ownerMismatch";
                  // [CONTRACT-DISPATCH-B2] 출근 기록이 없는 근태에 퇴근·상태·근무시간을 쓰지 않는다(일하지 않은 사람을 근무자로 만들지 않는다). 이 행만 건너뛴다.
                  if (snapData.checkIn == null) return "notCheckedIn";
                  // [AUD-1 A8] 퇴근은 출근보다 뒤 · workHours 는 출근~퇴근 경과보다 길 수 없다(휴게를 빼면 더 짧다).
                  {
                    const ciMs = (snapData.checkIn as admin.firestore.Timestamp).toMillis();
                    if (checkOutMs <= ciMs) return "checkOutBeforeCheckIn";
                    { // [N7C] 퇴근 punch ↔ 근무일 결속
                      const coDay2 = snapData.workDate as admin.firestore.Timestamp | undefined;
                      if (coDay2 && typeof coDay2.toMillis === "function" && !srvCheckOutOnWorkDay(coDay2.toMillis(), checkOutMs)) {
                        return "attendanceDayMismatch";
                      }
                    }
                    if (workHours > (checkOutMs - ciMs) / 3600000 + 0.01) return "workHoursExceedsElapsed";
                  }
                  // [BATCH-CHECKOUT-WAGE-FIX] confirmed도 차단 — callableCheckOut과 일치
                  if (snapData.wageStatus === "transferred" || snapData.wageStatus === "confirmed") {
                    return "wageAlreadySettled";
                  }
                  // [5A.1-P1-WF-06] 미래 날짜 attendance checkOut 차단
                  const coWorkDateTs2 = snapData.workDate as admin.firestore.Timestamp | undefined;
                  if (coWorkDateTs2) {
                    const todayKSTStartMs_co2 = kstDayStartMs(Date.now());
                    if (coWorkDateTs2.toMillis() > todayKSTStartMs_co2) return "futureDate";
                  }
                  coServerWs = snapData.wageStatus as string | undefined;
                }
                // [P1-WF-01b] calculated 상태 서버 강제 초기화 — client resetWageDetail=false 우회 차단
                // client flag를 신뢰하지 않고 서버 상태를 직접 확인
                // callableBatchAdjustAttendanceTime effectiveResetWageDetail 패턴과 동일 적용
                const coEffectiveReset = coServerWs === "calculated";
                const coUpdateData: Record<string, unknown> = {
                  checkOut: admin.firestore.Timestamp.fromMillis(checkOutMs),
                  checkOutMethod: "manual",
                  workHours,
                  status,
                  updatedAt: now,
                };
                if (coEffectiveReset) {
                  coUpdateData["wageStatus"] = "pending";
                  coUpdateData["wageDetail"] = admin.firestore.FieldValue.delete();
                  coUpdateData["finalWage"] = admin.firestore.FieldValue.delete();
                  coUpdateData["yearMonth"] = admin.firestore.FieldValue.delete();
                }
                tx.update(ref, coUpdateData);
                return null;
              });
            }
          } catch (e) {
            // [§6] 내부 메시지·스택은 응답에 싣지 않는다 — 분류만 내보낸다.
            console.error(`퇴근 처리 실패 (${attendanceId}):`, e);
            return "unknownError";
          }
        })
      );
      coResults.forEach((r, idx) => {
        const id = chunk[idx].attendanceId;
        if (r.status !== "fulfilled") { addFailure(id, "unknownError"); return; }
        if (r.value === null) successCount++;
        else addFailure(id, r.value);
      });
    }

    // [R5-R0.2 §1·§5] 일부만 처리된 사실을 숨기지 않는다.
    //   이전에는 {processed, skipped} 였고, skipped 는 중복 제거된 id 목록이라
    //   건수 합이 맞지 않았고 이유도 없었다. 관리자는 몇 명이 왜 빠졌는지
    //   알 수 없었다.
    //   skipped 는 기존 소비자를 위해 유지한다(고유 id 목록).
    const skipped = [...new Set(failures.map((f) => f.attendanceId))];
    return {
      success: true,
      processed: successCount,
      failed: failures.length,
      total: entries.length,
      failures,
      skipped,
    };
  }
);


/** [MEDIUM-1] 클램핑 — 상한(극단값 DoS) + 하한(음수로 즉시 overtime·late 판정 조작) 모두 적용 */
function _clampAttendanceRules(rules: AttendanceRulesData): AttendanceRulesData {
  // *Unit 필드: 0 입력 시 division-by-zero → Invalid Date 저장 방지로 하한 1 강제
  // *Window/*Grace: 음수 허용 시 즉시 overtime / 어떤 도착도 late 로 판정 오작동 → 하한 0 강제
  return {
    earlyWindow:      Math.max(0, Math.min(rules.earlyWindow ?? 30, 120)),
    earlyArrivalUnit: Math.max(1, Math.min(rules.earlyArrivalUnit ?? 30, 120)),  // [M-06-FIX]
    lateGrace:        Math.max(0, Math.min(rules.lateGrace ?? 5, 60)),
    lateUnit:         Math.max(1, Math.min(rules.lateUnit ?? 30, 120)),           // [M-06-FIX]
    lateWindow:       Math.max(0, Math.min(rules.lateWindow ?? 30, 120)),
    overtimeUnit:     Math.max(1, Math.min(rules.overtimeUnit ?? 10, 60)),        // [M-06-FIX]
    earlyLeaveUnit:   Math.max(1, Math.min(rules.earlyLeaveUnit ?? 30, 60)),      // [S7-FIX]+[M-06-FIX]
  };
}

/**
 * [CHECKIN-END-GUARD] 출근 상한 — 약속된 근무 **종료 절대시각**(ms).
 *
 *   DEV 실측(10-20): 10:00~11:00 근무(Zdn7)에 14:58 에도 근로자 출근이 열려
 *   있었다. 서버 callableCheckIn 에는 시작 하한(earlyWindow)만 있고 종료
 *   상한이 없었다 — 끝난 근무에 출근을 만들면 그 근태가 곧 급여 근거가 된다.
 *
 *   종료 시각의 권위는 **약속**이다(시작과 같은 원칙). 앱이 보낸 값은 보지 않는다.
 *     1. 지원서에 저장된 endTime
 *     2. 없으면 이 지원서를 담은 **완료(completed) 계약**의 저장 시각 —
 *        그 계약의 slots 중 이 지원서 항목의 endTime, 계약이 이 지원서
 *        하나만 담고 있으면 snapshot.endTime. 값이 서로 다르면 모른다.
 *   둘 다 없으면 SHIFT_END_UNKNOWN — 호출부가 거절한다.
 *
 *   기준일은 그 근무일의 **KST 자정**이다. 자정 넘김은 퇴근 계산
 *   (callableCheckOut: `cEndMs < cStartMs` 일 때만 +1일)과 **같은 규칙**이다.
 *   시작 = 종료는 두 경로의 해석이 갈리므로(퇴근은 0분 근무로 본다)
 *   유효하지 않은 시간(SHIFT_TIME_INVALID)으로 거절한다.
 *
 * @param {string} applicationId 지원서 ID
 * @param {FirebaseFirestore.DocumentData} appData 지원서 데이터
 * @param {number} workDateMs 근무일(그 KST 날짜의 자정으로 맞춘다)
 * @param {string} committedStartTime 이미 확정한 시작 시각 "HH:MM"
 * @return {Promise<SrvShiftEnd>} 종료 절대시각 또는 거절 사유
 */
type SrvShiftEnd =
  {ok: true; endMs: number} |
  {ok: false; reason: "SHIFT_END_UNKNOWN" | "SHIFT_TIME_INVALID"};
async function srvCommittedShiftEndMs(
  applicationId: string,
  appData: FirebaseFirestore.DocumentData,
  workDateMs: number,
  committedStartTime: string
): Promise<SrvShiftEnd> {
  const HHMM = /^([01]\d|2[0-3]):[0-5]\d$/;
  let endTime: string | null = null;
  const fromApp = appData["endTime"];
  if (typeof fromApp === "string" && HHMM.test(fromApp)) {
    endTime = fromApp;
  } else {
    const [byId, byIds] = await Promise.all([
      db.collection("employment_contracts")
        .where("applicationId", "==", applicationId).get(),
      db.collection("employment_contracts")
        .where("applicationIds", "array-contains", applicationId).get(),
    ]);
    const seen = new Set<string>();
    const found = new Set<string>();
    for (const d of [...byId.docs, ...byIds.docs]) {
      if (seen.has(d.id)) continue;
      seen.add(d.id);
      const c = d.data();
      if (c["status"] !== "completed") continue;
      const slots = Array.isArray(c["slots"]) ? c["slots"] as Array<Record<string, unknown>> : [];
      const mine = slots.find((x) => x && x["applicationId"] === applicationId);
      const slotEnd = mine?.["endTime"];
      if (typeof slotEnd === "string" && HHMM.test(slotEnd)) {
        found.add(slotEnd);
        continue;
      }
      const ids = Array.isArray(c["applicationIds"]) ? c["applicationIds"] as unknown[] : [];
      const single = ids.length === 0 ? c["applicationId"] === applicationId :
        ids.length === 1 && ids[0] === applicationId;
      const snapEnd = (c["snapshot"] as Record<string, unknown> | undefined)?.["endTime"];
      if (single && typeof snapEnd === "string" && HHMM.test(snapEnd)) found.add(snapEnd);
    }
    if (found.size === 1) endTime = [...found][0];
  }
  if (endTime == null || !HHMM.test(committedStartTime)) {
    return {ok: false, reason: "SHIFT_END_UNKNOWN"};
  }
  const dayStart = srvKstDayStartMs(workDateMs);
  const [sh, sm] = committedStartTime.split(":").map(Number);
  const [eh, em] = endTime.split(":").map(Number);
  const startMin = sh * 60 + sm;
  let endMin = eh * 60 + em;
  if (endMin === startMin) return {ok: false, reason: "SHIFT_TIME_INVALID"};
  if (endMin < startMin) endMin += 1440;
  return {ok: true, endMs: dayStart + endMin * 60000};
}

/**
 * [N8 · 조기 출근 차단 제거] 출근 하한 — 근무일(KST) 0시와 '약속 시작 − earlyWindow' 중 이른 쪽.
 *   근무일 당일의 이른 출근은 막지 않는다(대표 11-18). 전날로 넘어오는 punch 만 예전 경계(야간 근무 유예)를 유지한다.
 * @param {number} workDateMs 근무일(KST 자정 UTC ms)
 * @param {string} startTime 약속 시작 "HH:MM"
 * @param {AttendanceRulesData} rules 근태 기준
 * @return {number} 하한 ms
 */
function srvCheckInAdmitFromMs(workDateMs: number, startTime: string, rules: AttendanceRulesData): number {
  const [h, m] = startTime.split(":").map(Number);
  const committedStartMs = workDateMs + (h * 60 + m) * 60000;
  const windowFromMs = committedStartMs - _clampAttendanceRules(rules).earlyWindow! * 60000;
  return Math.min(srvKstDayStartMs(workDateMs), windowFromMs);
}

// [N7C · 판정303r C] 실제 punch ↔ 근무일 결속(날짜만). 시간 정책(종료 뒤 출근·경과 상한·정정 창)은 여기서 정하지 않는다.
const SRV_DAY_MS = 24 * 60 * 60 * 1000;
/**
 * 출근 punch 가 그 근무일의 것인가 — 당일·전날이면 true(전날 하한은 호출자 몫), 다음날은 자정을 넘는 근무의 종료 전만.
 * @param {string} applicationId 지원서 ID(다음날 punch 일 때만 약속 종료를 찾는다)
 * @param {FirebaseFirestore.DocumentData | null} appData 지원서(없으면 다음날 punch 는 false)
 * @param {number} workDateMs 근무일(KST 자정 UTC ms)
 * @param {number} punchMs 출근 시각
 * @return {Promise<boolean>} 결속 통과
 */
async function srvCheckInOnWorkDay(
  applicationId: string, appData: FirebaseFirestore.DocumentData | null, workDateMs: number, punchMs: number
): Promise<boolean> {
  const ws = srvKstDayStartMs(workDateMs);
  if (punchMs >= ws - SRV_DAY_MS && punchMs < ws + SRV_DAY_MS) return true;
  if (punchMs < ws + SRV_DAY_MS || punchMs >= ws + 2 * SRV_DAY_MS || !appData) return false;
  let startTime: string;
  try {
    startTime = await srvCommittedStartTime(applicationId, appData);
  } catch (_) {
    return false;
  }
  const end = await srvCommittedShiftEndMs(applicationId, appData, workDateMs, startTime);
  return end.ok && end.endMs > ws + SRV_DAY_MS && punchMs < end.endMs;
}
/**
 * 퇴근 punch 가 그 근무일의 것인가 — 근무일 0시 ~ 다음날 24시(야간·연장의 다음날 퇴근 포함).
 * @param {number} workDateMs 근무일
 * @param {number} punchMs 퇴근 시각
 * @return {boolean} 결속 통과
 */
function srvCheckOutOnWorkDay(workDateMs: number, punchMs: number): boolean {
  const ws = srvKstDayStartMs(workDateMs);
  return punchMs >= ws && punchMs < ws + 2 * SRV_DAY_MS;
}

/**
 * [R6.0B] 관리자 일괄 출근의 시각 권한 게이트.
 *   [N7C] 출근 punch ↔ 근무일 결속(attendanceDayMismatch) — 당일·전날(하한은 위 N8 식)·자정 넘는 근무의 다음날 종료 전.
 *   [N8] 하한은 srvCheckInAdmitFromMs(근무일 0시와 시작 − earlyWindow 중 이른 쪽)로 넓혔다 — 아래 설명의 '약속 밖 과거' 경계는 역사 설명이다.
 *
 *   `일괄 출근`은 **일상 운영 버튼**이다 — 실제 출근 사실을 대신 기록하거나
 *   빠진 punch 를 채우는 것이지, 확정된 약속 밖의 근무를 승인하는 자리가
 *   아니다. 시간 시트의 기본값이 "지금"이라, 18:00 근무를 15:49 에 열어
 *   그대로 확인하면 두 시간짜리 약속 밖 유급근로가 기본값으로 생겼다.
 *
 *   그래서 일반 경로에는 근로자와 같은 경계를 둔다. 실제 조기근무는
 *   callableBatchAdjustAttendanceTime — 이미 존재하는 정정 권한 — 이 맡는다.
 *   거기에는 actor(modifiedBy)와 90일 소급 한도가 이미 있다.
 *
 *   checkInMs 는 클라이언트 입력이다. 미래 시각과 약속 밖 과거를 모두 막는다.
 *
 * @param {string} applicationId 지원서 ID
 * @param {FirebaseFirestore.DocumentData} appData 지원서 데이터
 * @param {number} workDateMs 근무일(KST 자정 UTC ms)
 * @param {number} checkInMs 기록하려는 출근 시각
 * @param {AttendanceRulesData} rules 사업장 근태 규칙
 * @return {Promise<string | null>} 거절 사유 코드, 통과면 null
 */
async function srvBatchCheckInTimeGate(
  applicationId: string,
  appData: FirebaseFirestore.DocumentData,
  workDateMs: number,
  checkInMs: number,
  rules: AttendanceRulesData
): Promise<string | null> {
  if (typeof checkInMs !== "number" || !Number.isFinite(checkInMs)) {
    return "invalidCheckInTime";
  }
  // 아직 오지 않은 시각을 "실제 출근했다"고 기록할 수는 없다.
  if (checkInMs > Date.now()) return "futureCheckInTime";
  let startTime: string;
  try {
    startTime = await srvCommittedStartTime(applicationId, appData);
  } catch (_) {
    // 약속 시각을 모르면 경계를 모른다 — 모르는 경계로 열어주지 않는다.
    return "unknownCommittedTime";
  }
  // [N8] 근무일 당일 이른 기록은 받는다 — 전날로 넘어오는 기록만 예전 경계(거절 코드는 앱 매핑 호환으로 그대로).
  const admitFromMs = srvCheckInAdmitFromMs(workDateMs, startTime, rules);
  if (checkInMs < admitFromMs) return "beforeCommittedWindow";
  // [N7C · 판정303r C] 출근 punch 는 그 근무일의 것이어야 한다(12-01 출근이 11/30 근무로 들어간 꼴 차단 · 야간 단기 다음날 출근은 종료 전까지).
  //   같은 날 종료 뒤 출근은 막지 않는다(시간 정책은 별도 범위).
  if (!(await srvCheckInOnWorkDay(applicationId, appData, workDateMs, checkInMs))) return "attendanceDayMismatch";
  return null;
}

/**
 * 예전 이름. 관리자가 이 함수 하나로 새 계약을 **혼자** 만들 수 있었다.
 *
 * 남겨 두되 막는다 — 구버전 앱이 조용히 우회로를 쓰는 것보다, 무슨 일이
 * 일어났는지 말해 주는 편이 낫다.
 */
/**
 * [BUSINESS-ARCHIVE] 운영 종료한 사업장에서 이 출근 기록이 **새 근무**인가.
 *
 *   종료일(KST) 다음 날부터는 모두 새 근무다. 종료일 당일은 출근 시각이 종료 시각
 *   이후면 새 근무, 이전이면 종료 전에 시작한 근무(기록 가능)다. 열린 사업장은 해당 없음.
 *   종료 시각을 읽을 수 없으면 판정하지 않는다(종료가 아님).
 *   [ARCHIVE-FUTURE-WORK-FENCE] 예전에는 장기 근무만 보았다 — 단기 근무는 종료 연쇄가 접지 못한
 *   약속(마감 공고의 계약 대기 등)으로 종료 뒤에도 새 출근이 만들어졌다.
 *
 * @param {FirebaseFirestore.DocumentData} app 지원서
 * @param {FirebaseFirestore.DocumentData | undefined} biz 사업장
 * @param {number} workDateMs 근무일(KST 자정 ms)
 * @param {number} checkInMs 기록할 출근 시각
 * @return {boolean} 막아야 하면 true
 */
function srvArchivedNewWorkBlocked(
  app: FirebaseFirestore.DocumentData,
  biz: FirebaseFirestore.DocumentData | undefined,
  workDateMs: number,
  checkInMs: number
): boolean {
  void app; // 근무 종류와 무관 — 서명은 호출부 호환을 위해 유지
  const closedAt = biz?.["deactivatedAt"] as admin.firestore.Timestamp | undefined;
  if (!closedAt || typeof closedAt.toMillis !== "function") return false;
  const dayNum = srvKstDateNum(new Date(workDateMs));
  const closeDay = srvKstDateNum(closedAt.toDate());
  if (dayNum > closeDay) return true;
  if (dayNum < closeDay) return false;
  return !(typeof checkInMs === "number" && checkInMs < closedAt.toMillis());
}

/**
 * [ARCHIVE-WRITER-FENCE] srvArchivedNewWorkBlocked 를 트랜잭션 안에서 — 같은 사업장 문서를 읽어
 *   운영 종료 트랜잭션과 직렬화한다. 사업장 문서가 없으면 새 근무로 기록하지 않는다.
 *
 * @param {FirebaseFirestore.Transaction} tx 실행 중인 트랜잭션
 * @param {string} bizId 사업장
 * @param {FirebaseFirestore.DocumentData} app 지원서
 * @param {number} workDateMs 근무일(KST 자정 ms)
 * @param {number} checkInMs 기록할 출근 시각
 * @return {Promise<boolean>} 막아야 하면 true
 */
async function srvArchivedNewWorkBlockedInTx(
  tx: FirebaseFirestore.Transaction,
  bizId: string,
  app: FirebaseFirestore.DocumentData,
  workDateMs: number,
  checkInMs: number
): Promise<boolean> {
  const b = await tx.get(db.collection("businesses").doc(bizId));
  if (!b.exists) return true;
  return srvArchivedNewWorkBlocked(app, b.data(), workDateMs, checkInMs);
}

/**
 * [R7-P4.4E.11C.0C.0b §12·§19] 같은 fence 의 **분류 반환** 버전.
 *
 *   일괄 writer 는 건별로 "처리하지 못한 이유"를 돌려준다(PARTIAL ≠
 *   SUCCESS). 거기서 throw 하면 바깥 try/catch 가 `unknownError` 로
 *   뭉개고, 관리자는 왜 안 됐는지 알 수 없다. 그래서 같은 판정을
 *   분류 문자열로 돌려준다 — 판정 규칙은 한 벌이다.
 *
 * @param {FirebaseFirestore.Transaction} tx 실행 중인 transaction
 * @param {string} uid 대상 근로자
 * @return {Promise<string | null>} 막힌 사유 코드. 통과면 null.
 */
async function srvAccountFreezeReasonInTx(
  tx: FirebaseFirestore.Transaction,
  uid: string
): Promise<string | null> {
  if (typeof uid !== "string" || uid.length === 0 ||
      uid.includes("/") || uid.includes("..")) {
    return "workerUnknown";
  }
  const snap = await tx.get(db.collection("users").doc(uid));
  if (!snap.exists) return "workerMissing";
  if ((snap.data()?.["accountStatus"] as string | undefined) ===
      ACCOUNT_STATUS_DELETING) {
    return "accountDeleting";
  }
  return null;
}

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  SrvShiftEnd,
  srvCommittedShiftEndMs,
  srvWorkerDayMessage,
  srvOmitUndefined,
  haversineDistanceMeters,
  VALID_ATTENDANCE_STATUS,
  _clampAttendanceRules,
  srvCheckInAdmitFromMs,
  SRV_DAY_MS,
  srvCheckInOnWorkDay,
  srvCheckOutOnWorkDay,
};
