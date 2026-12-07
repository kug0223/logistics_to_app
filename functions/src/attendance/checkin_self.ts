// attendance/checkin_self.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-04 S2-분할 · attendance/checkin.ts 에서 나눔).
import {HttpsError} from "firebase-functions/v2/https";
import * as admin from "firebase-admin";
import {_resolveAttendanceWorkContext, srvEffectiveAttendanceRules} from "./shared";
import {srvLateSyncTrackInTx, srvLateWasNotLateInTx} from "./late_sync";
import type {AttendanceRulesData} from "./shared";
import {srvLongTermEligibleOnDay} from "../common/application";
import {srvCommittedStartTime} from "../common/attendance";
import {onCall, srvAssertAccountNotFrozenInTx} from "../common/callable";
import {db} from "../common/firebase";
import {
  srvKstDateNum,
  srvKstDayStartMs,
  srvKstWeekdayKo,
  kstDayStartMs,
  kstEpochDay,
  kstWall,
  kstYearMonthLoose,
  kstYmdCompact,
} from "../common/kst";
import {authorizeBusiness, requireAuth} from "../common/guard";
import {
  srvWorkerDayMessage,
  srvOmitUndefined,
  haversineDistanceMeters,
  VALID_ATTENDANCE_STATUS,
  _clampAttendanceRules,
  srvCommittedShiftEndMs,
  srvCheckInAdmitFromMs,
  SRV_DAY_MS,
  srvCheckInOnWorkDay,
  srvCheckOutOnWorkDay,
} from "./checkin";

interface AdjustEntry {
  attendanceId: string;
  checkInMs?: number;
  checkOutMs?: number;
  workHours?: number;
  status: string;
  resetWageDetail: boolean;
  /** [PREDEVICE-ADJUST-REASON] 실제 시각이 바뀔 때 필수. modifyReason에 저장된다. */
  reason?: string;
}

/** 근태 수정 사유 최대 길이 — 한 줄 메모 분량. */
const ADJUST_REASON_MAX = 200;

// 출퇴근 시간 일괄 조정 (트랜잭션: confirmed/transferred 건 서버 재검증 후 skip)
export const callableBatchAdjustAttendanceTime = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    const {businessId, entries} = request.data as {businessId: string; entries: AdjustEntry[]};
    if (!businessId || !Array.isArray(entries) || entries.length === 0) {
      throw new HttpsError("invalid-argument", "businessId와 entries가 필요합니다.");
    }
    if (entries.length > 200) {
      throw new HttpsError("invalid-argument", "한 번에 최대 200건까지 처리 가능합니다.");
    }
    // [판정293] 같은 출근기록이 두 번이면(다른 시각일 수 있다) 어느 쪽이 맞는지 서버가 정할 수 없다 — 조용히 마지막 값을 적용하지 않고 거절.
    {
      const adjSeen = new Set<string>();
      for (const e of entries as unknown[]) {
        const id = (e as {attendanceId?: unknown} | null)?.attendanceId;
        if (typeof id !== "string") continue; // 형식 판정은 아래 기존 검사가 한다
        if (adjSeen.has(id)) {
          throw new HttpsError("invalid-argument", "같은 출근기록이 두 번 들어 있습니다. 한 번씩만 보내 주세요.",
            {code: "DUPLICATE_ATTENDANCE_ID", attendanceId: id});
        }
        adjSeen.add(id);
      }
    }

    // [J01] 대상 사업장 관계로 판정 — 역할 이름(BUSINESS_ADMIN)으로 권한 플래그를 건너뛰지 않는다.
    // [SUBADMIN-PERM-04] 서브어드민 canManageWorkers 세부 권한 검증
    await authorizeBusiness(callerUid, businessId, {perm: "canManageWorkers"});

    const now = admin.firestore.FieldValue.serverTimestamp();
    let successCount = 0;
    // [L-5 수정 2026-07-15] O(n²) includes → O(1) Set.has 전환 (200건 루프 내 반복 탐색)
    const skippedSet = new Set<string>();
    const skipped: string[] = [];

    // Phase 1: 입력 검증 — 유효하지 않은 status skip, 시간 역전·범위 오류 fail-fast
    for (const entry of entries) {
      const {attendanceId, checkInMs, checkOutMs, workHours, status} = entry;
      if (!VALID_ATTENDANCE_STATUS.has(status)) {
        console.error(`시간 조정 건너뜀 — 유효하지 않은 status: ${status} (${attendanceId})`);
        skippedSet.add(attendanceId); skipped.push(attendanceId);
        continue;
      }
      // [M-2 수정 2026-07-15] 시간 역전·음수·24시간 초과 검증 — 트랜잭션 진입 전 fail-fast
      if (checkInMs != null && checkOutMs != null && checkInMs >= checkOutMs) {
        throw new HttpsError("invalid-argument", `checkIn(${checkInMs})이 checkOut(${checkOutMs}) 이후입니다. (${attendanceId})`);
      }
      if (workHours != null && (workHours < 0 || workHours > 24)) {
        throw new HttpsError("invalid-argument", `workHours(${workHours})는 0~24 범위여야 합니다. (${attendanceId})`);
      }
    }

    // Phase 1.5: [PREDEVICE-ADJUST-REASON] 실제로 시각이 바뀌는 건에만 사유를 요구.
    //
    //   근태 시간 수정은 곧 금액 변경이다(calculated면 재계산, pending이면 이후
    //   계산 기준이 바뀐다). 누가·언제 고쳤는지는 남지만 왜 고쳤는지가 없으면
    //   나중에 그 금액이 맞았는지 재구성할 수 없다.
    //
    //   요구 시점은 "값이 실제로 달라질 때"뿐이다. 같은 값을 다시 보내는 건에
    //   사유를 요구하면 운영만 느려진다. 그래서 쓰기 전에 현재 값을 한 번 읽어
    //   변경 여부를 판정하고, 모자라면 **아무것도 쓰기 전에** 거절한다.
    //   (마지막에 실패시켜 사유 입력을 헛수고로 만들지 않는다.)
    {
      const preRefs = entries
        .filter((e) => !skippedSet.has(e.attendanceId))
        .map((e) => db.collection("attendance").doc(e.attendanceId));
      const preSnaps = preRefs.length > 0 ? await db.getAll(...preRefs) : [];
      const preById = new Map(preSnaps.map((s) => [s.id, s]));

      for (const entry of entries) {
        if (skippedSet.has(entry.attendanceId)) continue;
        const cur = preById.get(entry.attendanceId);
        if (!cur || !cur.exists) continue; // 없는 문서는 TX에서 skip 처리된다

        type TS = admin.firestore.Timestamp | undefined;
        const curIn = (cur.data()?.["checkIn"] as TS)?.toMillis();
        const curOut = (cur.data()?.["checkOut"] as TS)?.toMillis();
        const changesIn =
          entry.checkInMs != null && entry.checkInMs !== curIn;
        const changesOut =
          entry.checkOutMs != null && entry.checkOutMs !== curOut;
        if (!changesIn && !changesOut) continue;

        const reason =
          typeof entry.reason === "string" ? entry.reason.trim() : "";
        if (reason.length === 0) {
          throw new HttpsError(
            "invalid-argument",
            "근태 시간을 바꾸려면 수정 사유가 필요합니다."
          );
        }
        if (reason.length > ADJUST_REASON_MAX) {
          throw new HttpsError(
            "invalid-argument",
            `수정 사유는 ${ADJUST_REASON_MAX}자 이하여야 합니다.`
          );
        }
      }
    }

    // Phase 2: [PERF-2026-07-16] 순차 → chunk-20 병렬 트랜잭션
    // 각 트랜잭션: 1 read + 1 write = 2 ops → chunk-20 최대 40 ops (한도 500 이내)
    const validEntries = entries.filter(e => !skippedSet.has(e.attendanceId));
    const CHUNK_AT = 20;
    for (let ci = 0; ci < validEntries.length; ci += CHUNK_AT) {
      const chunk = validEntries.slice(ci, ci + CHUNK_AT);
      await Promise.allSettled(
        chunk.map(async (entry) => {
          const {attendanceId, checkInMs, checkOutMs, workHours, status, resetWageDetail} = entry;
          const adjReason =
            typeof entry.reason === "string" ? entry.reason.trim() : "";
          const attRef = db.collection("attendance").doc(attendanceId);
          try {
            await db.runTransaction(async (tx) => {
              const snap = await tx.get(attRef);
              if (!snap.exists) {
                skippedSet.add(attendanceId); skipped.push(attendanceId);
                return;
              }
              const snapData = snap.data()!;
              // [SEC] businessId 교차검증 — 다른 사업장 근태 조작 차단
              if (snapData.businessId !== businessId) {
                skippedSet.add(attendanceId); skipped.push(attendanceId);
                return;
              }
              const serverStatus = snapData.wageStatus as string | undefined;
              if (serverStatus === "confirmed" || serverStatus === "transferred") {
                skippedSet.add(attendanceId); skipped.push(attendanceId);
                return;
              }
              // [M-3 수정 2026-07-15] calculated 상태 강제 초기화 — 시간 변경 시 기존 임금 계산값이 무효화됨
              const effectiveResetWageDetail = resetWageDetail || serverStatus === "calculated";
              // [DESIGN-A-M3] 소급 수정 기간 제한: 90일 이내 기록만 수정 가능
              const recordTs = (snapData.workDate ?? snapData.checkIn) as admin.firestore.Timestamp | undefined;
              const recordDate = recordTs?.toDate();
              const ninetyDaysAgo = new Date(Date.now() - 90 * 24 * 60 * 60 * 1000);
              if (recordDate && recordDate < ninetyDaysAgo) {
                skippedSet.add(attendanceId); skipped.push(attendanceId);
                return;
              }
              // [5A.1-P1-WF-03] 미래 날짜 시간 조정 차단 (잘못 생성된 미래 기록 복구는 Reset 사용)
              if (recordDate) {
                const todayKSTStartMs_at = kstDayStartMs(Date.now());
                if (recordDate.getTime() > todayKSTStartMs_at) {
                  skippedSet.add(attendanceId); skipped.push(attendanceId);
                  return;
                }
              }
              // [N7C · 판정303r C] 근태 id 로 고른 정정은 그 문서의 근무일에 묶는다(날짜만) — 다른 날 시각을 이 문서에 쓰지 않는다.
              //   출근: 당일·전날(정정은 전날 제한 없음 = 기존) · 다음날은 자정 넘는 근무의 종료 전만. 퇴근: 근무일 0시 ~ 다음날 24시.
              //   같은 날 종료 뒤 정정·경과 24h 초과 정정은 막지 않는다(시간 정책 별도). workDate 없는 문서는 기존 동작.
              {
                type AdjTs = admin.firestore.Timestamp | undefined;
                const adjDay = snapData.workDate as AdjTs;
                if (adjDay && typeof adjDay.toMillis === "function") {
                  const adjDayMs = srvKstDayStartMs(adjDay.toMillis());
                  let adjOk = checkOutMs == null || srvCheckOutOnWorkDay(adjDayMs, checkOutMs);
                  if (adjOk && checkInMs != null) {
                    const adjAppId = snapData.applicationId as string | undefined;
                    const needApp = checkInMs >= adjDayMs + SRV_DAY_MS;
                    const adjApp = needApp && adjAppId ?
                      (await tx.get(db.collection("applications").doc(adjAppId))).data() ?? null : null;
                    adjOk = await srvCheckInOnWorkDay(adjAppId ?? "", adjApp, adjDayMs, checkInMs);
                  }
                  if (!adjOk) {
                    console.warn(`시간 조정 건너뜀 — 근무일이 다른 시각(${attendanceId})`);
                    skippedSet.add(attendanceId); skipped.push(attendanceId);
                    return;
                  }
                }
              }
              // [B4 판정 (b) · 12-07] 출근 시각 정정이 정시(또는 출근 없음)였던 근태를 고치면 지각 연동 추적 대상으로 표시한다
              //   (같은 거래 · 증감은 근태 쓰기 트리거가 저장 상태로). 지각이던 근태를 다른 지각 시각으로 바꾸는 것은 새로 세지 않는다.
              //   이미 추적 중인 근태는 표시와 무관하게 트리거가 따라간다. 읽기는 아래 쓰기보다 앞선다.
              const adjTrackLate = checkInMs != null && await srvLateWasNotLateInTx(tx, snapData);
              const updates: Record<string, unknown> = {
                isModified: true,
                modifiedAt: now,
                modifiedBy: callerUid,
                updatedAt: now,
                status,
              };
              type CurTS = admin.firestore.Timestamp | undefined;
              const curInMs = (snapData.checkIn as CurTS)?.toMillis();
              const curOutMs = (snapData.checkOut as CurTS)?.toMillis();
              const didChangeTime =
                (checkInMs != null && checkInMs !== curInMs) ||
                (checkOutMs != null && checkOutMs !== curOutMs);
              if (checkInMs != null) {
                updates["checkIn"] = admin.firestore.Timestamp.fromMillis(checkInMs);
                updates["checkInMethod"] = "manual";
              }
              if (checkOutMs != null) {
                updates["checkOut"] = admin.firestore.Timestamp.fromMillis(checkOutMs);
                updates["checkOutMethod"] = "manual";
              }
              // [PREDEVICE-ADJUST-REASON] 사유는 시각이 실제로 바뀐 건에만 남긴다.
              //   Phase 1.5가 이미 존재를 보장했으므로 여기서는 저장만 한다.
              //   TOCTOU로 그 사이 값이 바뀌었을 수 있어 여기서도 한 번 더 판정한다.
              //   여러 번 수정하면 최신 사유가 이전 사유를 덮는다 — 문서 하나에
              //   현재 상태만 두는 기존 구조를 따른다. 이력이 필요하면 별도 판단.
              if (didChangeTime && adjReason.length > 0) {
                updates["modifyReason"] = adjReason.slice(0, ADJUST_REASON_MAX);
              }
              if (workHours != null) updates["workHours"] = workHours;
              // [R7-ATTENDANCE-SHORT-SHIFT-BOUNDARY.2] 정정이 `isZeroWork` 를
              //   같이 갱신한다.
              //
              //   `callableCheckOut` 은 정책 보정이 역전될 때 보정 퇴근을
              //   출근으로 clamp 하고 `isZeroWork = true` 를 남긴다. 관리자가
              //   실제 시각으로 고치면 인정 시간이 양수가 되는데, 이 필드를
              //   그대로 두면 `workHours > 0` 인 기록에 "0분" 표식이 남는다.
              //   근로자 안내(`attendance_check_screen`)가 이 값을 읽으므로
              //   낡은 true 는 사실과 다른 말이 된다.
              //
              //   원본 증거(`originalCheckOut`)는 건드리지 않는다 — 여기서
              //   바뀌는 것은 **보정 결과에 대한 표식**뿐이다.
              if (checkInMs != null && checkOutMs != null) {
                updates["isZeroWork"] = checkOutMs <= checkInMs;
              } else if (workHours != null) {
                updates["isZeroWork"] = workHours <= 0;
              }
              if (effectiveResetWageDetail) {
                updates["wageStatus"] = "pending";
                updates["wageDetail"] = admin.firestore.FieldValue.delete();
                // [M-1 수정 2026-07-15] finalWage도 함께 삭제 — wageDetail 리셋 시 확정 임금도 무효화
                updates["finalWage"] = admin.firestore.FieldValue.delete();
                // [P1-WF-03] yearMonth 삭제 — pending 복귀 시 stale yearMonth가 _getPrevGrossTotal 집계에
                // 포함되어 daily_auto_8 소급 공제 과다 계산 차단
                // callableBatchCheckOut(resetWageDetail=true) / callableWageCancel / callableBatchResetAttendance와 동일 패턴
                updates["yearMonth"] = admin.firestore.FieldValue.delete();
              }
              if (adjTrackLate) srvLateSyncTrackInTx(tx, attendanceId, String(snapData.userId ?? ""), "BatchAdjustAttendanceTime");
              tx.update(attRef, updates);
            });
            if (!skippedSet.has(attendanceId)) successCount++;
          } catch (e) {
            console.error(`시간 조정 실패 (${attendanceId}):`, e);
            skippedSet.add(attendanceId); skipped.push(attendanceId);
          }
        })
      );
    }

    return {success: true, processed: successCount, skipped};
  }
);

/** KST epoch ms → "HH:MM" */
function srvKstHhmm(ms: number): string {
  const w = kstWall(ms);
  return `${String(w.hour).padStart(2, "0")}:${String(w.minute).padStart(2, "0")}`;
}

/**
 * 출근 반올림
 * - 조출(earlyWindow 이상 일찍): Math.trunc = Dart ~/ — contractStart 방향
 * - 정시(lateGrace 이내): roundedOffset=0
 * - 지각: Math.ceil — contractStart보다 더 늦게 반올림
 */
function _processCheckin(
  now: Date,
  contractStart: Date,
  rules: AttendanceRulesData
): {effectiveCheckIn: Date; isLate: boolean} {
  const earlyWindow = rules.earlyWindow ?? 30;
  const earlyArrivalUnit = rules.earlyArrivalUnit ?? 30;
  const lateGrace = rules.lateGrace ?? 5;
  const lateUnit = rules.lateUnit ?? 30;

  const offsetMinutes = Math.trunc((now.getTime() - contractStart.getTime()) / 60000);
  let roundedOffset: number;

  if (offsetMinutes < -earlyWindow) {
    // 조출: Math.trunc (= Dart ~/) — 음수 offsetMinutes를 0 방향으로 truncate
    roundedOffset = Math.trunc(offsetMinutes / earlyArrivalUnit) * earlyArrivalUnit;
  } else if (offsetMinutes <= lateGrace) {
    roundedOffset = 0;
  } else {
    // 지각: ceil
    roundedOffset = Math.ceil(offsetMinutes / lateUnit) * lateUnit;
  }

  return {
    effectiveCheckIn: new Date(contractStart.getTime() + roundedOffset * 60000),
    isLate: offsetMinutes > lateGrace,
  };
}

/**
 * 퇴근 반올림
 * - 연장(lateWindow 초과): Math.floor (= Dart ~/, 양수이므로 동일)
 * - 정시(0 이상 lateWindow 이내): roundedOffset=0
 * - 조퇴(음수): earlyDiff = -offset, ceil
 */
function _processCheckout(
  now: Date,
  contractEnd: Date,
  rules: AttendanceRulesData
): {effectiveCheckOut: Date; isEarlyLeave: boolean} {
  const lateWindow = rules.lateWindow ?? 30;
  const overtimeUnit = rules.overtimeUnit ?? 10;
  const earlyLeaveUnit = rules.earlyLeaveUnit ?? 30;

  const offsetMinutes = Math.trunc((now.getTime() - contractEnd.getTime()) / 60000);
  let roundedOffset: number;

  if (offsetMinutes > lateWindow) {
    // 연장: floor (양수 → Math.trunc와 동일)
    roundedOffset = Math.floor(offsetMinutes / overtimeUnit) * overtimeUnit;
  } else if (offsetMinutes >= 0) {
    roundedOffset = 0;
  } else {
    // 조퇴: earlyDiff = -offsetMinutes, ceil
    const earlyDiff = -offsetMinutes;
    roundedOffset = -(Math.ceil(earlyDiff / earlyLeaveUnit) * earlyLeaveUnit);
  }

  return {
    effectiveCheckOut: new Date(contractEnd.getTime() + roundedOffset * 60000),
    isEarlyLeave: offsetMinutes < 0,
  };
}

/**
 * [R7-ATTENDANCE.2] 근태 문서가 있다는 것과 **출근했다는 것**은 다르다.
 *
 *   출근 중복 가드는 `snap.exists` 하나로 판정하고 `오늘 이미 출근하셨습니다` 를
 *   돌려줬다. 그런데 문서는 출근하지 않은 상태에서도 존재한다 —
 *   노쇼(자동·관리자), 결근, 미퇴근, 관리자 초기화, 노쇼 취소 뒤.
 *   그 상태의 근로자는 찍지도 않았는데 "이미 찍었다"는 말을 듣고,
 *   무엇을 해야 하는지도 알 수 없었다.
 *
 *   막는 것 자체는 옳다. 노쇼가 확정되면 좌석이 반납되고 대체 채용이 열리며
 *   신뢰도 기록이 생긴다 — 근로자의 self 출근 한 번으로 그걸 되돌릴 수 없다.
 *   그래서 **차단은 유지하고 이유만 나눈다.**
 *
 *   정책 (이 Phase 에서 확정):
 *     checkIn 있음            → ALREADY_CHECKED_IN      이미 출근했다
 *     status=missed_checkout  → MISSED_CHECKOUT_LOCKED   출근은 했고 퇴근이 없다
 *     status=NO_SHOW          → NO_SHOW_LOCKED           관리자 복구만
 *     status=absent           → ABSENT_LOCKED            관리자 복구만
 *     그 밖(비어 있는 문서)    → RECOVERY_REQUIRED        관리자 복구만
 *
 *   비어 있는 문서는 `callableBatchResetAttendance` 또는
 *   `callableBatchCancelNoShow` 가 남긴 것이다. 서버는 **그 둘을 구별할 수
 *   없다**(남는 필드가 같다). 그래서 둘에 다른 정책을 말하지 않는다 —
 *   구별이 필요해지면 그 writer 가 표식을 남기는 것이 먼저다.
 *
 *   `details` 에 코드를 함께 보낸다. 화면이 한국어 문구를 파싱해 상태를
 *   역추론하지 않게 한다.
 *
 * @param {FirebaseFirestore.DocumentData} data 기존 근태 문서 데이터
 * @return {{code: string, message: string}} 차단 사유 (문서가 있으면 항상 차단)
 */
function srvResolveCheckInBlock(
  data: FirebaseFirestore.DocumentData
): {code: string; message: string} {
  const status = data["status"] as string | undefined;
  // 상태 판정이 먼저다 — missed_checkout 은 checkIn 도 함께 갖고 있다.
  if (status === "missed_checkout") {
    return {
      code: "MISSED_CHECKOUT_LOCKED",
      message: "미퇴근으로 처리된 근무입니다. 관리자에게 근태 수정을 요청해 주세요.",
    };
  }
  if (status === "NO_SHOW") {
    return {
      code: "NO_SHOW_LOCKED",
      message: "노쇼로 처리된 근무입니다. " +
        "출근하셨다면 관리자에게 근태 복구를 요청해 주세요.",
    };
  }
  if (status === "absent") {
    return {
      code: "ABSENT_LOCKED",
      message: "결근으로 처리된 근무입니다. " +
        "출근하셨다면 관리자에게 근태 복구를 요청해 주세요.",
    };
  }
  if (data["checkIn"] != null) {
    return {
      code: "ALREADY_CHECKED_IN",
      message: "이미 출근 처리된 근무입니다.",
    };
  }
  return {
    code: "RECOVERY_REQUIRED",
    message: "근태 기록이 초기화된 근무입니다. 출근 처리는 관리자에게 요청해 주세요.",
  };
}

/**
 * [R7-ATTENDANCE.1] self 출퇴근의 위치·방식 검증 — **출근과 퇴근이 한 벌을 쓴다.**
 *
 *   이 검증은 원래 `callableCheckIn` 안에만 인라인으로 있었다. 그래서 퇴근은
 *   좌표가 선택이고, 반경·attendanceType·method 를 **서버가 전혀 보지 않았다.**
 *   같은 self-attendance 인데 들어올 때와 나갈 때 규칙이 달랐다.
 *
 *   앱은 양쪽 모두 막고 있었지만, 클라이언트에만 있는 조건은 boundary 가 아니다 —
 *   출근을 서버로 옮긴 이유가 그것이었다. 정책을 두 벌로 복사하지 않고
 *   여기 하나로 두고 양쪽이 부른다.
 *
 *   반환하는 거리는 **서버가 계산한 값**이다. 저장은 호출부가 하지만
 *   클라이언트가 보낸 거리를 쓰지 않는다.
 *
 *   관리자 보정 경로(`callableBatchCheckIn/Out`·`callableBatchAdjustAttendanceTime`)는
 *   이 함수를 쓰지 않는다 — 관리자가 현장 반경 안에 있어야 할 이유가 없다.
 *
 * @param {FirebaseFirestore.DocumentData | undefined} bizData 사업장 문서 데이터
 * @param {object} input 클라이언트가 보낸 좌표·방식
 * @param {string} label 사용자에게 보일 행위 이름 ("출근" | "퇴근")
 * @return {{distanceMeters: number, method: string}} 서버 계산 거리와 확정된 방식
 */
function srvAssertSelfAttendanceLocation(
  bizData: FirebaseFirestore.DocumentData | undefined,
  input: {latitude?: number; longitude?: number; method?: string},
  label: string
): {distanceMeters: number; method: string} {
  const {latitude, longitude, method} = input;
  // 사업장 문서를 못 읽었으면 위치를 판정할 수 없다 — 모르는 채로 열지 않는다.
  if (bizData == null) {
    throw new HttpsError(
      "failed-precondition",
      "사업장 정보를 확인할 수 없습니다. 관리자에게 문의하세요.");
  }
  const serverAttendanceType =
    (bizData["attendanceType"] as string | undefined) ?? "gps";
  const bizLat = bizData["latitude"] as number | undefined;
  const bizLng = bizData["longitude"] as number | undefined;
  const rawRadius = bizData["gpsRadius"];
  // [§12] 기본 반경은 한 곳에서만 정한다 — 출근·퇴근이 다른 값을 쓰지 않는다.
  const bizGpsRadius =
    typeof rawRadius === "number" && rawRadius > 0 ? rawRadius : 100;

  // 0. method 입력 strict validation — 알 수 없는 method 는 gps 로 추정하지 않는다.
  //    qr 은 구현이 없다 — 받아서 기록하면 없는 방식이 기록에 남는다.
  const ALLOWED_SELF_ATTENDANCE_METHODS = ["gps", "beacon"];
  if (!ALLOWED_SELF_ATTENDANCE_METHODS.includes(method as string)) {
    throw new HttpsError(
      "invalid-argument",
      `유효하지 않은 ${label} 방식입니다. GPS 또는 비콘만 허용됩니다.`);
  }

  // 0-b. attendanceType ↔ method 서버 바인딩
  if (serverAttendanceType === "gps" && method !== "gps") {
    throw new HttpsError(
      "failed-precondition", `이 사업장은 GPS ${label}만 허용됩니다.`);
  }
  if (serverAttendanceType === "beacon" && method !== "beacon") {
    throw new HttpsError(
      "failed-precondition", `이 사업장은 비콘 ${label}만 허용됩니다.`);
  }
  if (serverAttendanceType === "both" &&
      method !== "gps" && method !== "beacon") {
    throw new HttpsError(
      "failed-precondition", `이 사업장은 GPS 또는 비콘 ${label}만 허용됩니다.`);
  }
  const KNOWN_ATTENDANCE_TYPES = ["gps", "beacon", "both", "manual"];
  if (!KNOWN_ATTENDANCE_TYPES.includes(serverAttendanceType) &&
      method !== "gps") {
    throw new HttpsError(
      "failed-precondition", `${label} 방식이 사업장 설정과 일치하지 않습니다.`);
  }

  // 1. manual: 근로자 self 처리 불가 — 관리자 직접 처리 경로를 유지한다.
  if (serverAttendanceType === "manual") {
    throw new HttpsError(
      "failed-precondition",
      `이 사업장은 관리자가 ${label}을 직접 처리합니다. 관리자에게 문의하세요.`);
  }

  // 2. 좌표 필수 — beacon 이어도 요구한다.
  //    `method="beacon"` 만 보내고 lat/lng=null 이면 즉시 거부한다.
  //    (BARE_BEACON_REMOTE_CHECKIN = DENIED — 이제 **출근과 퇴근 양쪽**에 걸린다.
  //     Play 데이터 안전성에서 위치를 Required 로 선언하는 근거다.)
  if (latitude == null || longitude == null) {
    throw new HttpsError(
      "invalid-argument",
      `${label} 위치 정보(GPS)가 필요합니다. GPS를 활성화하고 다시 시도해주세요.`);
  }

  // 3. 좌표 범위 검증 — 임의·비현실적 값 차단
  if (!isFinite(latitude) || latitude < -90 || latitude > 90) {
    throw new HttpsError("invalid-argument", "유효하지 않은 위도 값입니다.");
  }
  if (!isFinite(longitude) || longitude < -180 || longitude > 180) {
    throw new HttpsError("invalid-argument", "유효하지 않은 경도 값입니다.");
  }

  // 4. 사업장 위치 설정 필수 — 미설정 사업장은 거리 판정이 불가능하다.
  if (bizLat == null || bizLng == null) {
    throw new HttpsError(
      "failed-precondition",
      "사업장 위치가 설정되지 않았습니다. 관리자에게 문의하세요.");
  }

  // 5. Haversine 거리 검증
  const distM = haversineDistanceMeters(latitude, longitude, bizLat, bizLng);
  if (distM > bizGpsRadius) {
    throw new HttpsError(
      "permission-denied",
      `사업장 반경을 벗어났습니다. 현재 거리: ${Math.round(distM)}m, ` +
      `허용 반경: ${bizGpsRadius}m`);
  }

  return {
    distanceMeters: distM,
    method: method === "beacon" ? "beacon" : "gps",
  };
}

// ─── [CONTRACT-BEFORE-CHECKIN] 계약 동의 판정 (출근 gate, 2026-10-25 사용자 지시) ─────────────
//   "관리자가 확정 시 계약서를 보내고, 지원자가 동의하지 않으면 출근할 수 없다."
//   지원서 status(CONFIRMED·CONTRACT_PENDING)는 근거가 아니다 — 초대 수락은 계약 전에 CONFIRMED 다.
//   그 지원서·그 근로자·그 사업장에 묶인 계약이 양측 서명 완료(completed)인지 계약 문서로 본다.
//   (2026-09-16 a713dbc 는 서버가 계약을 읽지 않는데 앱만 막던 gate 를 연 변경이다. 이번에는 서버가 같은 판정으로 막는다.
//    자동 노쇼는 바꾸지 않는다 — 미동의로 출근하지 못한 근무도 기존대로 NO_SHOW 이고, 실제 근무했으면 관리자 정정 경로로 고친다.)
const SRV_CONTRACT_GATE_MESSAGE: Record<string, string> = {
  CONTRACT_MISSING: "사업주가 아직 이 근무의 근로계약서를 보내지 않았어요. 계약서를 받고 동의하면 출근할 수 있어요.",
  CONTRACT_EMPLOYER_PENDING: "사업주의 근로계약서 서명이 아직 끝나지 않았어요. 사업주 서명 후 동의하면 출근할 수 있어요.",
  CONTRACT_WORKER_PENDING: "근로계약서에 동의(서명)한 뒤 출근할 수 있어요.",
};
type SrvContractConsent =
  {ok: true; reason: "CONTRACT_COMPLETED"; contractId: string; workerSignedAtMs: number | null} |
  {ok: false; reason: string; message: string};
export async function srvContractConsentState(
  reader: (q: admin.firestore.Query) => Promise<admin.firestore.QuerySnapshot>,
  applicationId: string, workerUid: string, businessId: string,
): Promise<SrvContractConsent> {
  const col = db.collection("employment_contracts");
  const [byId, byIds] = await Promise.all([
    reader(col.where("applicationId", "==", applicationId)),
    reader(col.where("applicationIds", "array-contains", applicationId)),
  ]);
  const seen = new Set<string>();
  let completed: {contractId: string; workerSignedAtMs: number | null} | null = null;
  let workerPending = false;
  let employerPending = false;
  for (const d of [...byId.docs, ...byIds.docs]) {
    if (seen.has(d.id)) continue;
    seen.add(d.id);
    const c = d.data() ?? {};
    // 다른 사람·다른 사업장·다른 지원서의 계약은 이 근무의 동의가 아니다
    if (c.workerId !== workerUid || c.businessId !== businessId) continue;
    const ids: unknown[] = Array.isArray(c.applicationIds) ? c.applicationIds : [];
    if (c.applicationId !== applicationId && !ids.includes(applicationId)) continue;
    if (c.status === "completed" && c.employerSignedAt && c.workerSignedAt) {
      const ms = typeof c.workerSignedAt.toMillis === "function" ? c.workerSignedAt.toMillis() as number : null;
      if (!completed || (ms != null && (completed.workerSignedAtMs == null || ms < completed.workerSignedAtMs))) {
        completed = {contractId: d.id, workerSignedAtMs: ms};
      }
      continue;
    }
    if (c.status === "pending_worker") workerPending = true;
    else if (c.status === "pending_employer") employerPending = true;
    // voided 는 근거가 아니다(무시)
  }
  if (completed) return {ok: true, reason: "CONTRACT_COMPLETED", ...completed};
  const reason = workerPending ? "CONTRACT_WORKER_PENDING" :
    employerPending ? "CONTRACT_EMPLOYER_PENDING" : "CONTRACT_MISSING";
  return {ok: false, reason, message: SRV_CONTRACT_GATE_MESSAGE[reason]};
}

// ─── callableCheckIn ──────────────────────────────────────────────────────────
// [B1-FIX] 근무자 개별 실시간 출근 CF 이전 — 반올림·중복체크·서버 기록 강제
// 이전 이유:
//   1. 클라이언트 DateTime.now() 조작으로 출근 시각 위조 가능
//   2. 지원서 소유권·상태·휴무일 검증이 rules에만 의존 → CF에서 교차검증 강화
//   3. 반올림 계산 클라이언트에서 우회 가능 → 서버에서 강제 재계산
//   4. originalCheckIn(원본 시각) 불변 보장 — 서버에서만 기록
export const callableCheckIn = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);

    const {
      applicationId, businessId, businessName, workDateMs, workType,
      latitude, longitude, method,
      scheduledStartTime,
      // attendanceRules: 클라이언트 전달값은 신뢰하지 않음 — 서버에서 businesses/{businessId} 직접 조회
    } = request.data as {
      applicationId: string; businessId: string; businessName: string;
      workDateMs: number; workType: string;
      latitude?: number; longitude?: number; method?: string;
      scheduledStartTime?: string;
    };

    if (!applicationId || !businessId || !businessName || !workType || !workDateMs) {
      throw new HttpsError("invalid-argument", "applicationId, businessId, businessName, workType, workDateMs가 필요합니다.");
    }
    // [CHECKIN-DATE-FIX] workDateMs 날짜 범위 검증 — 미래·과도한 소급 차단
    //   야간교대 고려 전일 허용, 3일 이후 미래 또는 7일 초과 소급 차단
    {
      const nowKSTDay = kstEpochDay(Date.now());
      const workKSTDay = kstEpochDay(workDateMs);
      if (workKSTDay > nowKSTDay + 1) {
        throw new HttpsError("invalid-argument", "미래 날짜로 출근 기록을 생성할 수 없습니다.");
      }
      if (workKSTDay < nowKSTDay - 7) {
        throw new HttpsError("invalid-argument", "7일 이전 날짜로 출근 기록을 생성할 수 없습니다.");
      }
    }
    // [M-07-FIX] scheduledStartTime HH:MM 형식 검증 — 비정상 형식으로 NaN 날짜 생성 방지
    if (scheduledStartTime !== undefined) {
      const [sh, sm] = scheduledStartTime.split(":").map(Number);
      if (!/^\d{2}:\d{2}$/.test(scheduledStartTime) || sh > 23 || sm > 59 || isNaN(sh) || isNaN(sm)) {
        throw new HttpsError("invalid-argument", "scheduledStartTime은 HH:MM 형식이어야 합니다.");
      }
    }

    // [PERF-M2] users + applications + businesses 3개 병렬 조회 (3 RTT → 1 RTT)
    const [userSnap, appSnap, bizSnap] = await Promise.all([
      db.collection("users").doc(callerUid).get(),
      db.collection("applications").doc(applicationId).get(),
      db.collection("businesses").doc(businessId).get(),
    ]);

    // 1. 사용자 상태 확인
    if (!userSnap.exists) throw new HttpsError("not-found", "사용자를 찾을 수 없습니다.");
    const userData = userSnap.data()!;

    // [RESTRICTION-EXISTING-SHIFT] 노쇼 제재(restrictedUntil)는 **새 약속**을 막는다 —
    //   지원(ApplyToTO)·초대 수락(AcceptTOInvitation)·근무 변경 수락(AcceptConfirmedReassignment)
    //   에서 거절한다. 출근은 이미 확정된 약속의 이행이다. 여기서 막으면 그 근무는 다음 날
    //   06:00 processAutoNoShow 가 NO_SHOW 로 쓰고, onAttendanceWageStatusChanged 가 제재를
    //   다시 계산한다 — 제재가 노쇼를 만들고 노쇼가 제재를 늘리는 고리였다.
    //   그래서 출근에서는 제재를 보지 않는다. 대신 아래 판정은 그대로다:
    //   본인 지원서·확정 상태·근무일·출근 시작 하한·GPS/QR·종료 상한·기존 근태·가입 상태.
    // [RESTRICTION-PERMANENT] 단, **영구 제한**(restrictedUntil 이 KST 9999년 이후)은 기간형
    //   제재가 아니라 계정 정지다 — 기존 세션으로 불러도 출근을 만들지 않는다(앱 로그인도 거절).
    // [SERVER-MERGE-1] DEV 10-21 배포(CheckIn 00075 · 현재 DEV 10-26 판에도 같은 블록)를 옮겼다.
    {
      const ruMs = (userData.restrictedUntil as admin.firestore.Timestamp | undefined)?.toMillis?.();
      if (ruMs != null && ruMs > Date.now() &&
          kstWall(ruMs).year >= 9999) {
        throw new HttpsError("permission-denied", "이용이 영구 제한된 계정입니다. 고객센터에 문의해 주세요.",
          {code: "ACCOUNT_PERMANENTLY_RESTRICTED"});
      }
    }
    // [V3 REGISTRATION-GATE] 기술적 가입 미완료 차단 (SUPER_ADMIN 승인 게이트 아님)
    if (userData.accountStatus !== "active") {
      throw new HttpsError("failed-precondition", "회원가입 절차를 완료해주세요.");
    }

    // 2. 지원서 검증
    if (!appSnap.exists) throw new HttpsError("not-found", "지원서를 찾을 수 없습니다.");
    const appData = appSnap.data()!;

    // 소유권 + businessId 교차검증 — 타인 applicationId 주입 차단
    if (appData.uid !== callerUid) {
      throw new HttpsError("permission-denied", "본인의 지원서만 출근할 수 있습니다.");
    }
    if (appData.businessId !== businessId) {
      throw new HttpsError("permission-denied", "사업장 정보가 일치하지 않습니다.");
    }

    // 확정 상태 확인 (CONFIRMED, CONTRACT_PENDING만 허용)
    const confirmedStatuses = ["CONFIRMED", "CONTRACT_PENDING"];
    if (!confirmedStatuses.includes(appData.status as string)) {
      throw new HttpsError("permission-denied", "확정된 지원만 출근할 수 있습니다.");
    }

    // [KST-FIX] Firebase 서버는 UTC. workDateMs = Dart KST 자정 ms → new Date()는 KST 전날.
    // workDateMs + 9h 를 UTC로 해석하면 KST 날짜와 일치 → getUTC*()로 KST 날짜 구성.

    // ── [LONGTERM-DATE-ELIGIBILITY] 근무일 판정은 공용 resolver 하나로 한다 ──
    //
    //   이 자리에는 시작일·요일·추가근무·휴무·퇴사를 각각 보는 if문이
    //   늘어서 있었고, 그 조합에서 **종료 상한이 빠져 있었다**. 만료된
    //   장기 지원서는 status가 CONFIRMED로 남으므로(F-3), 계약이 끝난
    //   뒤에도 요일만 맞으면 출근이 만들어졌다 — 그리고 그 근태가 곧
    //   임금이 됐다. desiredStartDate가 없는 지원서(갱신 계약은 항상
    //   그렇다)에서는 시작 하한마저 통째로 사라졌다.
    //
    //   규칙을 한 벌 더 베끼지 않는다. 화면이 쓰는 것과 같은 정의를
    //   서버에서도 같은 함수로 묻는다.
    const ciDayDate = new Date(workDateMs);
    const ciDayNum = srvKstDateNum(ciDayDate);
    const ciDayWkd = srvKstWeekdayKo(ciDayDate);

    if ((appData.type as string) === "long_term") {
      const ciVerdict = srvLongTermEligibleOnDay(
        appData as Record<string, unknown>, ciDayNum, ciDayWkd);
      if (!ciVerdict.eligible) {
        throw new HttpsError(
          ciVerdict.reason === "NO_END" ? "failed-precondition" : "permission-denied",
          srvWorkerDayMessage(ciVerdict.reason, ciDayWkd)
        );
      }
      // [BUSINESS-ARCHIVE] 운영을 종료(비활성)한 사업장의 장기 근무는 **종료일부터** 새로
      //   출근하지 않는다 — 일할 곳이 닫혔다. 이미 출근한 날의 퇴근·근태 정정·급여는
      //   이 callable 이 아니라 기존 경로로 계속 처리된다. 장기 계약을 끝내지는 않는다
      //   (종료일·동의·정산은 제품 결정). 사업장 문서가 없으면 출근을 만들지 않는다.
      if (!bizSnap.exists) {
        throw new HttpsError("failed-precondition", "사업장 정보를 확인할 수 없어 출근할 수 없습니다.");
      }
      const ciClosedAt = bizSnap.get("deactivatedAt") as admin.firestore.Timestamp | undefined;
      if (ciClosedAt && typeof ciClosedAt.toDate === "function" &&
          ciDayNum >= srvKstDateNum(ciClosedAt.toDate())) {
        throw new HttpsError("failed-precondition",
          "사업장이 운영을 종료해 이 날짜에는 출근할 수 없습니다. 지난 근무의 급여는 그대로 처리됩니다.",
          {code: "BUSINESS_CLOSED"});
      }
    } else {
      // 단기 — 기간·요일이라는 개념이 없다. 그 날짜 하나가 약속 전부다.
      // 퇴직 이후 출근 차단 (마지막 근무 가능일 = actualResignDate)
      const shortResign =
        appData.actualResignDate as admin.firestore.Timestamp | undefined;
      if (shortResign && ciDayNum > srvKstDateNum(shortResign.toDate())) {
        throw new HttpsError("permission-denied", "퇴직 이후 출근할 수 없습니다.");
      }
      // 휴무일 차단
      if (Array.isArray(appData.leaveDates)) {
        const isLeave = (appData.leaveDates as admin.firestore.Timestamp[]).some(
          (d) => srvKstDateNum(d.toDate()) === ciDayNum);
        if (isLeave) throw new HttpsError("permission-denied", "휴무일에는 출근할 수 없습니다.");
      }
      // [HIGH-CHECKIN-01 수정 2026-07-14] 단기 지원서 workDate ↔ workDateMs 교차검증
      // 기존: 검증 없음 → 7일 범위 내 임의 날짜에 출근 기록 생성 후 임금 이중 청구 가능
      // [BUG-H1 수정 2026-07-27] applicationType(X) → type(O), "shortTerm"(X) → "short"(O)
      if ((appData.type as string) === "short") {
        const appWorkDate = appData.workDate as admin.firestore.Timestamp | undefined;
        if (appWorkDate && srvKstDateNum(appWorkDate.toDate()) !== ciDayNum) {
          throw new HttpsError("permission-denied", "지원서에 지정된 날짜에만 출근할 수 있습니다.");
        }
      }
      // [ARCHIVE-FUTURE-WORK-FENCE] 단기 근무도 운영 종료일부터 새로 출근하지 않는다.
      //   예전에는 장기 근무만 막았다. 종료 연쇄가 접지 못한 단기 약속(마감 공고에 남은
      //   계약 대기 등)이 종료 뒤 출근을 만들고, 그 출근이 곧 급여 근거가 됐다.
      //   장기 근무와 같은 경계다 — 사업장 문서가 없으면 출근을 만들지 않는다.
      //   종료 전에 시작한 근무의 기록은 관리자 일괄 출근(종료 시각 이전 출근 시각)으로 남긴다.
      if (!bizSnap.exists) {
        throw new HttpsError("failed-precondition", "사업장 정보를 확인할 수 없어 출근할 수 없습니다.");
      }
      const ciShortClosedAt = bizSnap.get("deactivatedAt") as admin.firestore.Timestamp | undefined;
      if (ciShortClosedAt && typeof ciShortClosedAt.toDate === "function" &&
          ciDayNum >= srvKstDateNum(ciShortClosedAt.toDate())) {
        throw new HttpsError("failed-precondition",
          "사업장이 운영을 종료해 이 날짜에는 출근할 수 없습니다. 지난 근무의 급여는 그대로 처리됩니다.",
          {code: "BUSINESS_CLOSED"});
      }
    }

    // [MEDIUM-CHECKIN-03 수정 2026-07-15] workType 교차검증 — 지원서 selectedWorkType과 일치 확인
    // 클라이언트가 임의 workType 전송 시 근무 유형 위조·임금 단가 회피 차단
    const serverSelectedWorkType = appData.selectedWorkType as string | undefined;
    if (serverSelectedWorkType && serverSelectedWorkType !== workType) {
      throw new HttpsError("invalid-argument", "지원서에 등록된 근무 유형과 일치하지 않습니다.");
    }

    // [HIGH-1/HIGH-2 FIX] Trust Boundary Charter: 클라이언트 attendanceRules·scheduledStartTime 신뢰 금지
    // 서버에서 사업장 attendanceRules와 지원서 startTime 직접 조회 (bizSnap은 상단 Promise.all에서 조회됨)
    // attendanceRules가 없는 사업장은 기본값(default) 사용 — 클라이언트 값 fallback 금지
    // [R7-PAYROLL-POLICY.3] 확정 시 고정된 기준이 우선이다 —
    //   같은 근무가 사업장 설정 변경으로 다른 기준으로 계산되지 않게 한다.
    const serverRules = srvEffectiveAttendanceRules(appData, bizSnap.data());
    // [LOW-03-FIX] businessName 서버 조회 — 클라이언트 전달값 허위 사업장명 심기 차단
    const serverBusinessName = (bizSnap.data()?.name as string | undefined) ?? businessName;
    // ═══════════════════════════════════════════════════════════
    // [N8 · 조기 출근 차단 제거] 대표 11-18 결정: 출퇴근은 **찍은 시각에 사업장 근태 기준을 적용**할 뿐 같은 날 이른 출근을 막지 않는다.
    //   예전 [BLOCKER-R6-EARLY-PUNCH-SCHEDULE-AUTHORITY](2026-09-20 · 정책 결정 없이 추가)는 '시작 − earlyWindow' 전 출근을
    //   거절했다 — 사업장 조출 인정(earlyArrivalUnit) 설정이 근로자 출근에서 적용될 수 없었다.
    //   이제 하한 = min(근무일 KST 0시, 시작 − earlyWindow). 근무일 당일은 어느 시각이든 기록되고 _processCheckin 이 기존 규칙
    //   (earlyWindow 안 = 정시 · 밖 = earlyArrivalUnit 단위 조출 인정)으로 처리한다. 전날로 넘어오는 punch 만 예전 경계를 유지한다 —
    //   위 날짜 관문이 근무일 = 오늘+1 을 허용하므로, 하한을 통째로 지우면 '내일 근무를 오늘 출근'이 열린다.
    //   약속 시작 시각(srvCommittedStartTime)은 계속 서버가 정하고, 종료 상한·날짜·위치·계약·중복/노쇼 판정은 그대로다.
    // ═══════════════════════════════════════════════════════════
    const serverStartTime = await srvCommittedStartTime(applicationId, appData);
    {
      const admitFromMs = srvCheckInAdmitFromMs(workDateMs, serverStartTime, serverRules);
      if (Date.now() < admitFromMs) {
        throw new HttpsError(
          "failed-precondition",
          `아직 출근할 수 있는 시간이 아닙니다. ` +
          `${serverStartTime} 시작 근무는 ${srvKstHhmm(admitFromMs)}부터 출근할 수 있습니다.`
        );
      }
    }
    // [CHECKIN-END-GUARD] 종료 상한은 약속에서 읽는다(앱 값 미사용). 판정은 아래
    //   트랜잭션 안 — 기존 근태(중복·노쇼 등) 판정 뒤, 근태를 쓰기 직전 — 에서 한다.
    const ciShiftEnd =
      await srvCommittedShiftEndMs(applicationId, appData, workDateMs, serverStartTime);

    // [LOCATION-GATE] attendanceType ↔ method 서버 바인딩 + GPS 거리 검증
    //   [R7-ATTENDANCE.1] 판정은 `srvAssertSelfAttendanceLocation` 한 곳에 있다 —
    //   **퇴근도 같은 함수를 부른다.** 규칙이 두 벌로 갈리면 한쪽만 고쳐진다.
    //   onAttendanceCreated trigger는 post-commit 감사 로그 용도(suspicious 마킹)만 유지.
    //   한계: GPS 좌표는 client-asserted이므로 targeted spoof(사업장 좌표 그대로 전달) 는 잔존.
    //   ATTENDANCE_TRIVIAL_REMOTE_SPOOF = CLOSED, TARGETED_GPS_SPOOF_REMAINS = YES
    const checkInLoc = srvAssertSelfAttendanceLocation(
      bizSnap.data(), {latitude, longitude, method}, "출근");

    // 3. docId: {applicationId}_{yyyyMMdd}
    const dateStr = kstYmdCompact(workDateMs);
    const docId = `${applicationId}_${dateStr}`;
    const ref = db.collection("attendance").doc(docId);

    // 4. 트랜잭션: 중복 체크인 방지 + 반올림 계산 (now 트랜잭션 내부 — 재시도 시 갱신)
    // [R5.3E.1] Application 상태를 TX 안에서 다시 읽는다.
    //   위 status 검증은 TX 밖의 pre-read라 확정취소와 겹치면 둘 다 성공할 수
    //   있었다(취소됨 + 출근함). TX가 appRef를 읽으면 취소가 먼저 commit된
    //   경우 이 TX가 재시도되어 현재 상태(CANCELED) 기준으로 거절된다.
    const checkInAppRef = db.collection("applications").doc(applicationId);
    await db.runTransaction(async (tx) => {
      // [R7-P4.4E.11C.0C.0b §11] 출근은 **새 근무 사실**이다 — freeze 뒤에
      //   만들 수 없다. 위 1단계의 user 조회는 TX 밖이라 그 사이에 freeze 가
      //   commit 되면 그대로 기록됐다. 같은 TX 에서 다시 읽는다.
      // [L57 r4 · 판정291 B7] 근태 문서·지원서 재읽기는 앞 판정 결과에 기대지 않는다 → 사용자 fence 읽기와 함께 출발한다.
      //   판정은 예전 순서(사용자 fence → 사업장 종료 → 근태 문서 → 지원서 상태 → 계약) 그대로 하나씩 기다린다.
      //   앞 판정에서 끝나면 이 두 읽기는 결과 없이 버려진다(쓰기 0 · 처리되지 않은 거부 0).
      const ciPairP = (async () => Promise.all([tx.get(ref), tx.get(checkInAppRef)]))();
      ciPairP.catch(() => undefined);
      await srvAssertAccountNotFrozenInTx(tx, callerUid, "사용자");
      // [ARCHIVE-WRITER-FENCE] 종료 판정(장기·단기)은 트랜잭션 밖 bizSnap 뿐이었다 — 사전 읽기 뒤 운영
      //   종료가 커밋되면 종료일 출근이 기록됐다. 같은 사업장 문서를 이 트랜잭션에서 다시 읽는다.
      {
        const txCiBiz = await tx.get(db.collection("businesses").doc(businessId));
        const txCiClosedAt = txCiBiz.exists ?
          (txCiBiz.get("deactivatedAt") as admin.firestore.Timestamp | undefined) : undefined;
        if (!txCiBiz.exists || (txCiClosedAt && typeof txCiClosedAt.toDate === "function" &&
            ciDayNum >= srvKstDateNum(txCiClosedAt.toDate()))) {
          throw new HttpsError("failed-precondition",
            "사업장이 운영을 종료해 이 날짜에는 출근할 수 없습니다. 지난 근무의 급여는 그대로 처리됩니다.",
            {code: "BUSINESS_CLOSED"});
        }
      }
      const [snap, freshAppSnap] = await ciPairP;
      // [R7-ATTENDANCE.2] 문서 존재 ≠ 출근함. 상태별로 이유와 다음 행동을 말한다.
      //   차단 범위는 그대로다(문서가 있으면 self 출근 불가) — 노쇼 뒤 좌석 반납·
      //   대체 채용·신뢰도 기록을 self 출근 한 번으로 되돌리지 않는다.
      if (snap.exists) {
        const block = srvResolveCheckInBlock(snap.data()!);
        throw new HttpsError(
          block.code === "ALREADY_CHECKED_IN" ?
            "already-exists" : "failed-precondition",
          block.message,
          {reason: block.code});
      }
      const freshAppStatus = (freshAppSnap.data()?.status as string | undefined) ?? "";
      if (!confirmedStatuses.includes(freshAppStatus)) {
        throw new HttpsError("failed-precondition", "확정된 지원만 출근할 수 있습니다.");
      }
      // [CONTRACT-BEFORE-CHECKIN] 같은 트랜잭션에서 계약 문서를 읽는다 — 확인과 쓰기 사이에 계약이
      //   무효·재발행되면 이 TX 가 재시도되어 현재 계약 기준으로 거절된다. 거절이면 근태·카운터 쓰기 0.
      //   이미 출근한 근무의 재전송은 위 snap.exists 분기(already-exists)가 먼저 받는다(멱등 유지).
      const ciContract = await srvContractConsentState((q) => tx.get(q), applicationId, callerUid, businessId);
      if (!ciContract.ok) {
        throw new HttpsError("failed-precondition", ciContract.message, {code: ciContract.reason});
      }

      // [B1-FIX] now를 트랜잭션 내부에서 획득 — 재시도 시 시각 갱신
      const now = new Date();
      // [CHECKIN-END-GUARD] 근무가 끝났으면(정각 포함) 출근을 만들지 않는다.
      //   종료를 모르거나 시작=종료면 앱 값으로 대신하지 않고 거절한다. 모두 tx.set
      //   이전이라 근태 문서도, 그 생성 트리거가 움직이는 카운터도 생기지 않는다.
      //   이미 출근한 근무의 퇴근은 callableCheckOut 이 맡는다 — 이 판정과 무관하다.
      if (!ciShiftEnd.ok) {
        throw new HttpsError("failed-precondition",
          ciShiftEnd.reason === "SHIFT_TIME_INVALID" ?
            "이 근무의 시작·종료 시간이 같아 출근을 처리할 수 없습니다. 관리자에게 문의해주세요." :
            "이 근무의 종료 시간이 확인되지 않아 출근을 처리할 수 없습니다. 관리자에게 문의해주세요.",
          {code: ciShiftEnd.reason});
      }
      if (now.getTime() >= ciShiftEnd.endMs) {
        throw new HttpsError("failed-precondition",
          `근무 시간(${srvKstHhmm(ciShiftEnd.endMs)} 종료)이 지나 출근할 수 없습니다. ` +
          "출근 기록이 필요하면 관리자에게 문의해주세요.",
          {code: "SHIFT_ENDED"});
      }
      let effectiveCheckIn = now;
      let isLate = false;

      if (serverStartTime) {
        // [KST-FIX] workDateMs(KST 자정 UTC ms) + h:m ms = 해당 KST 계약 시작 시각(UTC ms)
        const [sh, sm] = serverStartTime.split(":").map(Number);
        const cStart = new Date(workDateMs + (sh * 60 + sm) * 60000);
        // [HIGH-1-FIX] 서버 attendanceRules 사용 — 클라이언트 조작 차단
        const result = _processCheckin(now, cStart, _clampAttendanceRules(serverRules));
        effectiveCheckIn = result.effectiveCheckIn;
        isLate = result.isLate;
      }

      const yearMonth = kstYearMonthLoose(workDateMs);
      const docData: Record<string, unknown> = {
        applicationId,
        userId: callerUid,
        businessId,
        businessName: serverBusinessName,
        workDate: admin.firestore.Timestamp.fromMillis(workDateMs),  // [KST-FIX] KST 자정 ms 그대로 저장
        yearMonth,
        workType,
        checkIn: admin.firestore.Timestamp.fromDate(effectiveCheckIn),
        originalCheckIn: admin.firestore.Timestamp.fromDate(now),
        // [METHOD-BINDING] method는 이 시점에서 "gps" | "beacon"만 가능 (strict validation + attendanceType binding 완료)
        // qr 분기 제거 — QR 미구현 상태에서 dead code였음 (ATTENDANCE_L2_HARDENING_OPTION deferred)
        checkInMethod: checkInLoc.method,
        // [MISSED-CHECKOUT-WRITER] 퇴근 전 상태를 **필드 없음이 아니라 null** 로 남긴다.
        //   `processMissedCheckouts` 는 `where("checkOut", "==", null)` 로 찾는데,
        //   Firestore 는 필드가 없는 문서를 그 조회에 넣지 않는다. 필드를 비워 두면
        //   출근만 한 근태가 미퇴근 처리에서 영구히 빠진다. 이 문서는 위에서
        //   존재하지 않음을 확인했으므로 기존 퇴근 시각을 덮을 일이 없다.
        checkOut: null,
        status: isLate ? "late" : "present",
        isModified: false,
        modifyRequested: false,
        wageStatus: "pending",
        // 체크인 시점 임금 스냅샷 — 파트전환 후에도 해당 날짜 기준 임금으로 계산되도록 보존
        snapshotWage: typeof appData.wage === "number" ? appData.wage : undefined,
        snapshotWageType: typeof appData.wageType === "string" ? appData.wageType : undefined,
        createdAt: admin.firestore.FieldValue.serverTimestamp(),
      };
      if (latitude != null) docData.checkInLat = latitude;
      if (longitude != null) docData.checkInLng = longitude;

      // [R5-R0 §1·§6] wageType 이 없는 지원서(legacy·수동 생성)에서
      //   undefined 가 payload 에 들어가 출근 전체가 INTERNAL 로 죽었다.
      //   출근은 근태 사실이고 wageType 은 급여 메타다 — 후자가 비었다고
      //   전자를 막지 않는다. 없는 필드는 쓰지 않고, 급여 계산은 기존대로
      //   WorkDetail 에서 해상도한다.
      tx.set(ref, srvOmitUndefined(docData));
    });

    return {success: true, attendanceId: docId};
  }
);

// ─── callableCheckOut ─────────────────────────────────────────────────────────
// [B1-FIX] 근무자 개별 실시간 퇴근 CF 이전 — 반올림·근무시간 계산·서버 기록 강제
// 이전 이유:
//   1. 클라이언트 DateTime.now() 조작으로 퇴근 시각 위조 가능
//   2. 근무시간(workHours) 계산이 클라이언트에서 조작 가능
//   3. wageStatus 보호(calculated/confirmed/transferred) 서버 재검증
//   4. originalCheckOut 불변 보장 — 서버에서만 최초 기록
export const callableCheckOut = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);

    const {
      attendanceId, workDateMs,
      latitude, longitude, method,
      scheduledStartTime, scheduledEndTime,
      // attendanceRules: 클라이언트 전달값은 신뢰하지 않음 — 트랜잭션 내 businesses 직접 조회
    } = request.data as {
      attendanceId: string; workDateMs: number;
      latitude?: number; longitude?: number; method?: string;
      scheduledStartTime?: string; scheduledEndTime?: string;
    };

    if (!attendanceId || !workDateMs) {
      throw new HttpsError("invalid-argument", "attendanceId와 workDateMs가 필요합니다.");
    }
    // [M-07-FIX] scheduledStartTime/scheduledEndTime HH:MM 형식 검증
    const _checkTimeFormat = (t: string | undefined, label: string) => {
      if (t === undefined) return;
      const [h, m] = t.split(":").map(Number);
      if (!/^\d{2}:\d{2}$/.test(t) || h > 23 || m > 59 || isNaN(h) || isNaN(m)) {
        throw new HttpsError("invalid-argument", `${label}은 HH:MM 형식이어야 합니다.`);
      }
    };
    _checkTimeFormat(scheduledStartTime, "scheduledStartTime");
    _checkTimeFormat(scheduledEndTime, "scheduledEndTime");

    const ref = db.collection("attendance").doc(attendanceId);

    // [R7-ATTENDANCE-SHORT-SHIFT-BOUNDARY.2] 트랜잭션 밖에서 결과를 받는다.
    //   재시도되면 마지막 실행 값이 남는다 — 같은 입력이면 같은 값이다.
    let zeroWorkResult = false;

    await db.runTransaction(async (tx) => {
      // [HIGH-1/MEDIUM-2 FIX] 모든 read를 write 이전에 수행 + 서버 권위 데이터 조회
      const snap = await tx.get(ref);
      if (!snap.exists) throw new HttpsError("not-found", "출근 기록을 찾을 수 없습니다.");
      const data = snap.data()!;

      // 소유자 검증
      if (data.userId !== callerUid) {
        throw new HttpsError("permission-denied", "본인의 출근 기록만 퇴근할 수 있습니다.");
      }

      // 이미 퇴근 여부
      if (data.checkOut != null) {
        throw new HttpsError("already-exists", "이미 퇴근하셨습니다.");
      }

      // missed_checkout 상태: 자정 이후 자동 처리된 기록 — 관리자 수동 조치 필요
      if ((data.status as string | undefined) === "missed_checkout") {
        throw new HttpsError("failed-precondition", "미퇴근 처리된 기록입니다. 관리자에게 문의하세요.");
      }

      // wageStatus 보호
      const ws = data.wageStatus as string | undefined;
      if (ws === "transferred" || ws === "confirmed" || ws === "calculated") {
        throw new HttpsError("permission-denied", "임금이 확정된 기록은 수정할 수 없습니다.");
      }

      // [HIGH-1/MEDIUM-2 FIX] 서버 attendanceRules·계약 시각 조회 (클라이언트 값 신뢰 금지)
      const attBizId = data.businessId as string | undefined;
      const attAppId = data.applicationId as string | undefined;
      let serverCheckoutRules: AttendanceRulesData = {};
      let serverAppStartTime: string | undefined;
      let serverAppEndTime: string | undefined;
      let checkoutBizData: FirebaseFirestore.DocumentData | undefined;
      if (attBizId || attAppId) {
        const reads = await Promise.all([
          attBizId ? tx.get(db.collection("businesses").doc(attBizId)) : Promise.resolve(null),
          attAppId ? tx.get(db.collection("applications").doc(attAppId)) : Promise.resolve(null),
        ]);
        if (reads[0]?.exists) {
          checkoutBizData = reads[0].data();
        }
        if (reads[1]?.exists) {
          serverAppStartTime = reads[1].data()?.startTime as string | undefined;
          serverAppEndTime = reads[1].data()?.endTime as string | undefined;
        }
        // [R7-PAYROLL-POLICY.3] 출근과 퇴근이 **같은 기준**을 써야 한다.
        //   확정 시 고정된 snapshot 이 있으면 그것을, 없으면 legacy fallback.
        serverCheckoutRules = srvEffectiveAttendanceRules(
          reads[1]?.exists ? reads[1].data() : undefined, checkoutBizData);
      }

      // [R7-ATTENDANCE.1 LOCATION-GATE] 출근과 **같은 함수**로 위치·방식을 본다.
      //
      //   이전에는 퇴근만 좌표가 선택이었고 반경·attendanceType·method 를 서버가
      //   보지 않았다. 앱은 막고 있었지만 클라이언트에만 있는 조건은 boundary 가
      //   아니다 — 출근 검증을 서버로 옮긴 이유가 그것이었다.
      //
      //   트랜잭션 쓰기 **이전**에 던진다. 실패하면 checkOut·originalCheckOut·
      //   status 어느 것도 생기지 않는다(전부 아래 tx.update 한 번에 들어간다).
      //
      //   관리자 보정(callableBatchCheckOut·callableBatchAdjustAttendanceTime)은
      //   이 게이트를 쓰지 않는다 — 관리자가 현장 반경 안에 있어야 할 이유가 없다.
      const checkOutLoc = srvAssertSelfAttendanceLocation(
        checkoutBizData, {latitude, longitude, method}, "퇴근");
      // 서버값 우선, 없으면 클라이언트 fallback (하위호환, HH:MM 이미 검증됨)
      const effCheckoutStartTime = serverAppStartTime ?? scheduledStartTime;
      const effCheckoutEndTime = serverAppEndTime ?? scheduledEndTime;

      // 반올림 계산 (effCheckoutStartTime + effCheckoutEndTime 모두 있을 때만)
      const now = new Date();
      let effectiveCheckOut = now;
      let isEarlyLeave = false;

      if (effCheckoutStartTime && effCheckoutEndTime) {
        // [KST-FIX] workDateMs(KST 자정 UTC ms) + h:m ms = KST 계약 시각(UTC ms). 야간교대: end < start → +24h
        const [sh, sm] = effCheckoutStartTime.split(":").map(Number);
        const [eh, em] = effCheckoutEndTime.split(":").map(Number);
        // [12-06 같은 유형 점검] 근무일은 근태 문서(서버 기록)의 workDate — 앱이 보낸 workDateMs 를 믿지 않는다
        //   (전날 값을 보내면 종료가 +하루로 잡혀 조퇴가 연장으로 계산될 수 있었다). 문서 값이 없을 때만 요청 값.
        const attWd = data.workDate as admin.firestore.Timestamp | undefined;
        const coDayMs = attWd && typeof attWd.toMillis === "function" ?
          srvKstDayStartMs(attWd.toMillis()) : srvKstDayStartMs(workDateMs);
        const cStartMs = coDayMs + (sh * 60 + sm) * 60000;
        let cEndMs = coDayMs + (eh * 60 + em) * 60000;
        if (cEndMs < cStartMs) cEndMs += 24 * 60 * 60 * 1000;  // 야간교대 +1일
        const cEnd = new Date(cEndMs);
        // [HIGH-1-FIX] 서버 attendanceRules 사용 — 클라이언트 조작 차단
        const result = _processCheckout(now, cEnd, _clampAttendanceRules(serverCheckoutRules));
        effectiveCheckOut = result.effectiveCheckOut;
        isEarlyLeave = result.isEarlyLeave;
      }

      // checkIn 파싱 (CF 기록은 항상 Timestamp)
      let checkInAt = now;
      if (data.checkIn) {
        checkInAt = (data.checkIn as admin.firestore.Timestamp).toDate();
      }

      // [BUG-M4 2026-07-27] effectiveCheckOut <= checkInAt — 보정 퇴근이 보정
      //   출근 이하로 역전된다. 원인은 둘이고 **모두 허용된 설정**이다:
      //     · earlyLeaveUnit 이 남은 근무보다 크다 (20분 근무 · 단위 30)
      //     · lateUnit 반올림이 보정 출근을 예정 종료 뒤로 밀어낸다
      //       (유예 초과 지각 + 정시 퇴근 · 단위 30)
      //   기본 설정(30/30)에서 **30분 이하 근무가 해당**된다.
      //
      // [R7-ATTENDANCE-SHORT-SHIFT-BOUNDARY.2] 예전에는 여기서 throw 했다.
      //   0분을 묵살하지 않으려는 의도는 옳았지만, throw 가 유일한 쓰기
      //   (아래 tx.update) 보다 앞이라 **실제 퇴근 증거가 함께 버려졌다** —
      //   originalCheckOut·checkOutLat/Lng·checkOutDistance 가 하나도 남지
      //   않았고, 근로자는 퇴근을 끝낼 방법이 없었다. 관리자가 나중에 적는
      //   시각은 증거가 아니라 사후 재구성이다.
      //
      //   그래서 **기록과 계산을 분리한다**:
      //     · 원본 펀치와 위치 증거는 아래에서 그대로 저장한다
      //     · 보정 퇴근은 출근 시각으로 clamp 한다 → 인정 0분
      //       (음수·역전 구간을 정상 근무시간으로 저장하지 않는다)
      //     · `isZeroWork = true` 로 표시한다
      //
      //   "0분이니 정상 완료" 가 아니다. 이 기록은 `checkIn != null` 이고
      //   보정 퇴근이 예정 종료보다 이르거나(조퇴) 보정 출근이 지각이므로
      //   기존 canonical 판정 `AttendanceReviewHelper.requiresReviewNow` 가
      //   **그대로 검토 대상으로 잡는다** — 관리자 Home 의 `근태 확인` 과
      //   근태 다이얼로그 검토 탭이 같은 술어를 쓴다([AH-V2-04A]).
      //   새 status·새 필드를 만들지 않는 이유가 이것이다.
      //
      //   급여는 자동으로 확정되지 않는다. `callableConfirmFinalWage` 는
      //   `wageStatus === "calculated"` 만 받고, 계산은 관리자가 실제 시각을
      //   입력해야 시작된다([DESIGN-F-M1]).
      //
      //   `checkOut` 을 null 로 두지 않는 것이 중요하다 —
      //   `processMissedCheckouts` 가 `checkOut == null` 만 보고 자정에
      //   `missed_checkout` 으로 재분류하기 때문이다. 실제로 퇴근한 사람을
      //   미퇴근으로 되돌리지 않는다.
      const reversedByPolicy =
        effectiveCheckOut.getTime() <= checkInAt.getTime();
      if (reversedByPolicy) effectiveCheckOut = checkInAt;

      const workMins = Math.floor((effectiveCheckOut.getTime() - checkInAt.getTime()) / 60000);
      const workHours = workMins / 60;

      // status: 조퇴이면 early_leave, 아니면 기존 status 유지
      let status = data.status as string;
      if (isEarlyLeave) status = "early_leave";

      const update: Record<string, unknown> = {
        checkOut: admin.firestore.Timestamp.fromDate(effectiveCheckOut),
        // [BUG-L2 수정 2026-07-27] beacon 방식도 정확히 기록
        // [R7-ATTENDANCE.1] 공용 판정이 확정한 방식만 기록한다.
        //   이전에는 미구현 `qr` 을 그대로 기록하고 알 수 없는 값은 조용히
        //   `gps` 로 적었다 — 없는 방식이 기록에 남았다.
        checkOutMethod: checkOutLoc.method,
        workHours,
        status,
        updatedAt: admin.firestore.FieldValue.serverTimestamp(),
      };

      // originalCheckOut: 기존에 없을 때만 기록 (절대 불변)
      if (data.originalCheckOut == null) {
        update.originalCheckOut = admin.firestore.Timestamp.fromDate(now);
      }

      // 좌표는 게이트를 통과한 뒤이므로 항상 있다.
      update.checkOutLat = latitude;
      update.checkOutLng = longitude;
      // [R7-ATTENDANCE.1 §7] 거리는 **서버가 계산한 값**을 저장한다.
      //   출근에는 `checkInDistance` 가 있는데 퇴근에는 없어서, 관리자가
      //   퇴근이 얼마나 떨어진 곳에서 찍혔는지 사후에 볼 수 없었다.
      //   클라이언트가 보낸 거리는 받지 않는다(애초에 입력에 없다).
      update.checkOutDistance = checkOutLoc.distanceMeters;
      if (workMins <= 0) update.isZeroWork = true;

      tx.update(ref, update);
      // [R7-ATTENDANCE-SHORT-SHIFT-BOUNDARY.2] 근로자에게 **두 사실을 구분**해
      //   알리기 위해 응답에 담는다 — "실제 퇴근은 기록됐다" 와 "인정 시간이
      //   0분이어서 관리자 확인이 필요하다" 는 다른 말이다. 예전에는 호출이
      //   아예 실패했으므로 구분할 것도 없었다.
      zeroWorkResult = workMins <= 0;
    });

    return {success: true, isZeroWork: zeroWorkResult};
  }
);

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님 · 12-07 parity 시험이 읽는다).
export {_processCheckin, _processCheckout};
