// posting/slots.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {onDocumentUpdated} from "firebase-functions/v2/firestore";
import {HttpsError} from "firebase-functions/v2/https";
import * as admin from "firebase-admin";
import {srvWithdrawInvitesByBusinessEnd} from "../common/application";
import {isSuperAdmin, requireAuth, authorizeBusiness} from "../common/guard";
import {srvAssertBizOpenInTx} from "../common/business";
import {onCall} from "../common/callable";
import {db} from "../common/firebase";
import {srvAssertPayScheduleValid, srvMinWageSlotViolations52} from "../common/payroll";
import {srvResolveAppWdId} from "../common/to_counters";
import {
  ARCHIVE_REOPEN_MESSAGE,
  PENDING_STATUSES,
  _dispatchToMatchNotifications,
  assertWorkTypesInBusiness,
  generateWdId,
  srvAssertValidRequiredCount,
  srvAssertWorkDetailTimesStrict,
  srvBindWorkTypeIds,
  srvNormalizeTimestampField,
  srvNormalizeWorkDetailTimestamps,
  srvThrowMinWage52,
  srvTsAtLeast,
  srvWorkTypeCatalog,
} from "./shared";
import type {_ToMatchSlot} from "./shared";
import {kstDayKey, kstYmdStartMs, parseKstDayKey} from "../common/kst";

// [N1 · D296-DL-01] HOURS_BEFORE 마감 공용 식 — 근무일(KST 달력일 "YYYY-MM-DD") + 시작시각(KST "HH:MM") − n시간.
//   슬롯 수정(callableUpdateSlotWorkDetails)은 예전에 앱이 기기 시간대 날짜로 계산해 보낸 ms 를 그대로 저장했다
//   (UTC·미국 기기에서 정확히 하루 이른 마감). 이제 HOURS_BEFORE 공고는 서버가 정한다.
function srvHoursBeforeDeadlineMs(dateStr: string, startTime: unknown, hoursBefore: number): number | null {
  // [J09] 실제 달력 날짜만 — 2026-02-30 같은 없는 날짜는 다음 달로 넘기지 않고 null(호출부가 쓰기 전에 거절).
  const dm = typeof dateStr === "string" && dateStr === dateStr.trim() ? parseKstDayKey(dateStr) : null;
  const tm = typeof startTime === "string" ? /^(\d{1,2}):(\d{2})$/.exec(startTime) : null;
  if (!dm || !tm || !Number.isFinite(hoursBefore)) return null;
  const h = Number(tm[1]);
  const mi = Number(tm[2]);
  if (h > 23 || mi > 59) return null;
  return kstYmdStartMs(dm.year, dm.month, dm.day) + (h * 60 + mi) * 60000 - hoursBefore * 60 * 60 * 1000;
}
// 슬롯 수정용 — 공고가 HOURS_BEFORE 면 업무별 마감과 슬롯 마감(가장 이른 업무)을 서버가 정한다(앱 ms·applicationDeadline 키 무시).
//   HOURS_BEFORE 가 아니면 null(예전처럼 앱 값 — FIXED_TIME 은 사용자가 고른 시각이라 이 수리 범위 밖).
//   입력 정책(구앱·잘못된 값 포함): 계산할 수 없으면 **앱 값으로 되돌아가지 않고 거절**한다 — 앱 값이 바로 오염 원인이기 때문이다.
//     · 공고 hoursBeforeStart 없음 → 앱 모델 기본값 2(기존 공고 호환) · 숫자 아님/1–168 밖 → failed-precondition DEADLINE_HOURS_INVALID
//     · 슬롯 date 없음 → failed-precondition SLOT_DATE_MISSING · 업무 startTime 이 HH:MM(00–23:00–59) 아님 → invalid-argument WORK_START_TIME_INVALID
function srvServerHoursBeforeDeadlines(
  toData: FirebaseFirestore.DocumentData, slotDateMs: number, wds: Record<string, unknown>[]
): {wds: Record<string, unknown>[]; slotDeadlineMs: number | null} | null {
  if (toData["deadlineType"] !== "HOURS_BEFORE") return null;
  const raw = toData["hoursBeforeStart"];
  const hb = raw == null ? 2 : (typeof raw === "number" ? raw : NaN);
  if (!Number.isFinite(hb) || hb <= 0 || hb > 168) {
    throw new HttpsError("failed-precondition",
      "공고의 지원 마감 기준(시작 몇 시간 전)이 올바르지 않아 마감을 계산할 수 없습니다. 공고 설정을 확인해 주세요.",
      {code: "DEADLINE_HOURS_INVALID"});
  }
  if (!Number.isFinite(slotDateMs) || slotDateMs <= 0) {
    throw new HttpsError("failed-precondition", "근무 날짜가 없는 슬롯이라 지원 마감을 계산할 수 없습니다.",
      {code: "SLOT_DATE_MISSING"});
  }
  const dateStr = kstDayKey(slotDateMs);
  let min: number | null = null;
  const out = wds.map((wd) => {
    const ms = srvHoursBeforeDeadlineMs(dateStr, wd["startTime"], hb);
    if (ms == null) {
      throw new HttpsError("invalid-argument", "업무 시작 시간 형식이 올바르지 않습니다(HH:MM).",
        {code: "WORK_START_TIME_INVALID"});
    }
    if (min == null || ms < min) min = ms;
    const rest: Record<string, unknown> = {...wd};
    delete rest["applicationDeadline"]; // 앱이 직접 넣은 Timestamp 꼴 값이 서버 값을 덮지 않게
    rest["applicationDeadlineMs"] = ms;
    return rest;
  });
  return {wds: out, slotDeadlineMs: min};
}

// ─────────────────────────────────────────────────────────────────────────────
// [4H.0C-SINGLE-BATCH] callableUpdateSlotWorkDetails
// SINGLE/BATCH 슬롯 workDetails 서버-사이드 canonical mutation
// callableUpdateTO의 identity guard + duplicate check를 슬롯 경로에도 적용.
// ─────────────────────────────────────────────────────────────────────────────
export const callableUpdateSlotWorkDetails = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);
    // [R8-P4] 단계 계측 — 슬롯 수에 따라 어디가 늘어나는지 로그 한 줄로 남긴다.
    //   값이 아니라 소요 ms만 남기므로 개인정보가 없고, 호출당 1줄이라 비용도 없다.
    const _t0 = Date.now();
    const _stage: Record<string, number> = {};
    const _mark = (k: string) => {
      _stage[k] = Date.now() - _t0;
    };

    const data = request.data as {
      toId?: string;
      // SINGLE
      slotId?: string;
      workDetails?: Record<string, unknown>[];
      applicationDeadlineMs?: number | null;
      title?: string | null;
      visibleFromMs?: number | null;
      clearVisibleFrom?: boolean;
      expectedEditRevision?: number; // [STALE-EDIT] SINGLE 슬롯 낙관적 동시성 토큰
      // BATCH
      batchUpdates?: {
        slotId: string;
        workDetails: Record<string, unknown>[];
        applicationDeadlineMs?: number | null;
        visibleFromMs?: number | null;
        clearVisibleFrom?: boolean;
        expectedEditRevision?: number; // [STALE-EDIT] BATCH 슬롯별 낙관적 동시성 토큰
      }[];
    };

    const {toId} = data;
    if (!toId || typeof toId !== "string") {
      throw new HttpsError("invalid-argument", "toId가 필요합니다.");
    }

    const isBatch = Array.isArray(data.batchUpdates) && data.batchUpdates.length > 0;
    const isSingle = typeof data.slotId === "string" && Array.isArray(data.workDetails);
    if (!isSingle && !isBatch) {
      throw new HttpsError(
        "invalid-argument",
        "slotId+workDetails(SINGLE) 또는 batchUpdates(BATCH)가 필요합니다."
      );
    }
    // [R6.2] SINGLE·BATCH 양쪽 모두 같은 기준으로 본다.
    if (isSingle) {
      srvAssertPayScheduleValid(data.workDetails as unknown[], {require: false});
      srvAssertWorkDetailTimesStrict(data.workDetails); // [J08] 수정 입력 엄격 HH:MM
    }
    if (isBatch) {
      for (const bu of data.batchUpdates!) {
        srvAssertPayScheduleValid(bu.workDetails as unknown[], {require: false});
        srvAssertWorkDetailTimesStrict(bu.workDetails); // [J08]
      }
    }

    // ── 권한 검증 (callableUpdateTO 동일 패턴) ──
    const toRef = db.collection("tos").doc(toId);
    const toSnap = await toRef.get();
    if (!toSnap.exists) throw new HttpsError("not-found", "공고를 찾을 수 없습니다.");
    const toData = toSnap.data()!;
    const businessId = toData.businessId as string | undefined;
    if (!businessId) throw new HttpsError("invalid-argument", "공고에 businessId가 없습니다.");

    // [Phase 8.1C] bizData 추가 — toMatch dispatch용 city/name
    // [J01] 대상 사업장 관계 + canManageTo(역할 이름으로 건너뛰지 않는다).
    const {callerData: authCallerData, bizData: authBizDataWD} =
      await authorizeBusiness(callerUid, businessId, {perm: "canManageTo"});
    _mark("auth");

    // ── workDetails 직렬화 변환 헬퍼 — applicationDeadlineMs(number) → Firestore Timestamp ──
    const toFirestoreWDs = (wds: Record<string, unknown>[]) =>
      srvNormalizeWorkDetailTimestamps(wds.map((d) => {
        const out: Record<string, unknown> = {};
        for (const [k, v] of Object.entries(d)) {
          if (k === "applicationDeadlineMs") {
            // [R6.5] null 은 "마감 없음"(slotUpdate 에서 삭제 처리), 숫자는 변환,
            //   그 외 타입은 거절 — 조용히 무시하지 않는다.
            const norm = srvNormalizeTimestampField(v, "applicationDeadlineMs");
            if (norm !== null && norm !== undefined) {
              out["applicationDeadline"] = norm;
            }
          } else {
            out[k] = v;
          }
        }
        return out;
      }));

    // ── duplicate composite ID 검증 헬퍼 ──
    const checkDuplicateIds = (wds: Record<string, unknown>[]) => {
      const ids = wds.map((d) => `${d["workType"]}_${d["startTime"]}_${d["endTime"]}`);
      if (new Set(ids).size !== ids.length) {
        throw new HttpsError(
          "invalid-argument",
          "같은 업무 유형과 근무 시간의 업무가 중복되었습니다. 각 업무의 조합은 고유해야 합니다."
        );
      }
      return ids;
    };

    // ── identity 변경/삭제 → ACTIVE 지원자 검증 헬퍼 ──
    // [8.1E.1] CONFIRMED 추가 — 확정된 근로자가 있을 때도 workType/시간 변경 차단
    // [8.1E.1] 복합 workDetailId 기반 정밀 쿼리:
    //   - 신규 지원서: workDetailId == compositeId (예: "피킹_09:00_13:00") — 시간대 정확 매칭
    //   - 레거시 지원서: workDetailId == workType (예: "피킹") — 시간대 구분 불가, 보수적 차단
    //   위 두 패턴이 둘 다 없어야 identity 변경 허용.
    const ACTIVE_STATUSES_WITH_CONFIRMED = ["PENDING", "INVITED", "CONTRACT_PENDING", "CONFIRMED"];
    const checkActiveApplications = async (
      checkToId: string,
      checkSlotId: string,
      newIdSet: Set<string>,
      oldWDs: Record<string, unknown>[]
    ) => {
      const removedItems: Array<{compositeId: string; workType: string; wdId?: string}> = [];
      for (const oldWd of oldWDs) {
        const compositeId = `${oldWd["workType"]}_${oldWd["startTime"]}_${oldWd["endTime"]}`;
        if (!newIdSet.has(compositeId)) {
          removedItems.push({
            compositeId,
            workType: oldWd["workType"] as string,
            wdId: oldWd["wdId"] as string | undefined, // [Phase 8.1E.2]
          });
        }
      }
      if (removedItems.length === 0) return;

      const checks = await Promise.all(
        removedItems.flatMap(({compositeId, workType, wdId}) =>
          ACTIVE_STATUSES_WITH_CONFIRMED.flatMap((st) => {
            const queries = [
              // 신규 패턴: composite workDetailId 정확 매칭
              db.collection("applications")
                .where("toId", "==", checkToId)
                .where("slotId", "==", checkSlotId)
                .where("workDetailId", "==", compositeId)
                .where("status", "==", st)
                .limit(1)
                .get(),
              // 레거시 패턴: workDetailId == workType (구 앱 저장 형태)
              db.collection("applications")
                .where("toId", "==", checkToId)
                .where("slotId", "==", checkSlotId)
                .where("workDetailId", "==", workType)
                .where("status", "==", st)
                .limit(1)
                .get(),
            ];
            // [Phase 8.1E.2] wdId 직접 쿼리 — 신규 Application은 wdId 필드를 가짐
            if (wdId) {
              queries.push(
                db.collection("applications")
                  .where("toId", "==", checkToId)
                  .where("slotId", "==", checkSlotId)
                  .where("wdId", "==", wdId)
                  .where("status", "==", st)
                  .limit(1)
                  .get()
              );
            }
            return queries;
          })
        )
      );
      if (checks.some((s) => !s.empty)) {
        throw new HttpsError(
          "failed-precondition",
          "해당 업무 시간대에 활성 지원자가 있어 업무 구성을 변경할 수 없습니다. 해당 지원을 먼저 처리해주세요."
        );
      }
    };

    // ── [POSTING-V2-03I.4] 레거시 지원자 급여 조건 보호 ──
    //
    // 03I.3 이후 지원서는 지원 시점 산정 조건을 스냅샷으로 갖는다. 그 이전
    // 지원서에는 그 조건이 없어, 급여를 계산할 때 공고의 **현재** 값을 읽는다.
    // 과거 값을 복원할 근거가 없으므로 backfill하지 않는다 — 대신 그 사람이
    // 아직 관계를 갖고 있는 동안에는 그 조건을 바꾸지 못하게 막는다.
    //
    // 정상 정책이 아니라 legacy fallback이다. 스냅샷이 있는 지원자만 남으면
    // 이 제한은 저절로 풀린다(§13 — 수동 해제 불필요).
    //
    // 이미 종료된 지원(REJECTED/CANCELED/AUTO_CANCELED/EXPIRED)은 대상이 아니다.
    const LEGACY_PROTECTED_FIELDS = [
      "baseHourlyWage", "breakMinutes",
      "nightAllowanceApplied", "nightIncluded", "taxDeductionType",
    ];
    const compensationChanged = (
      oldWD: Record<string, unknown>,
      newWD: Record<string, unknown>
    ): boolean =>
      LEGACY_PROTECTED_FIELDS.some(
        (f) => (oldWD[f] ?? null) !== (newWD[f] ?? null));

    const assertNoLegacyCompensationLock = async (
      checkToId: string,
      checkSlotId: string,
      oldWDs: Record<string, unknown>[],
      newWDs: Record<string, unknown>[]
    ) => {
      // 보호 대상 필드가 하나도 안 바뀌었으면 조회하지 않는다 — 정상 경로 비용 0
      // [POSTING-V2-03K] 매칭 키는 **슬롯에 저장된** old WD에서 가져온다.
      //   클라이언트 payload가 wdId를 되돌려주지 않으면 wdId로만 연결된
      //   지원서를 놓쳤다 — 그것도 fail-open이다.
      type TouchedWD = {
        compositeId: string; workType: string; wdId: string | undefined;
      };
      const touched: TouchedWD[] = [];
      for (const nw of newWDs) {
        const id = `${nw["workType"]}_${nw["startTime"]}_${nw["endTime"]}`;
        const ow = oldWDs.find(
          (o) => `${o["workType"]}_${o["startTime"]}_${o["endTime"]}` === id);
        if (ow === undefined || !compensationChanged(ow, nw)) continue;
        touched.push({
          compositeId: id,
          workType: nw["workType"] as string,
          wdId: (ow["wdId"] ?? nw["wdId"]) as string | undefined,
        });
      }
      if (touched.length === 0) return;

      // [POSTING-V2-03K] limit 없이 **완전히** 읽는다.
      //   이전에는 limit(500) 뒤에 메모리 필터를 걸었다. 501번째에 있는
      //   보호 대상 레거시는 보이지 않았고, 그대로 수정이 통과했다 —
      //   잘라 읽은 결과는 완전한 결과가 아니므로 판정 근거가 될 수 없다.
      //   키를 쿼리에 넣어 좁히는 방법은 쓸 수 없다: workDetailId·wdId는
      //   둘 다 있을 때만 저장되고(callableApplyToTO), Firestore는
      //   "필드 없음"을 질의할 수 없다. 범위는 슬롯 하나(=하루)로 이미
      //   좁아 있으므로 그 안에서 완전히 읽는다.
      const legacySnap = await db.collection("applications")
        .where("toId", "==", checkToId)
        .where("slotId", "==", checkSlotId)
        .where("status", "in", ACTIVE_STATUSES_WITH_CONFIRMED)
        .get();
      if (legacySnap.empty) return;

      for (const t of touched) {
        const hasLegacy = legacySnap.docs.some((d) => {
          const a = d.data();
          // 스냅샷을 가진 지원서는 자기 조건으로 계산하므로 제한 대상이 아니다
          if (typeof a.nightAllowanceApplied === "boolean") return false;
          // [POSTING-V2-03K] 어느 workDetail인지 특정할 근거가 아예 없는
          //   지원서 — 보수적으로 잠근다. 무시하면 fail-open이다.
          if (typeof a.workDetailId !== "string" &&
              typeof a.wdId !== "string") return true;
          return a.workDetailId === t.compositeId ||
            a.workDetailId === t.workType ||
            (t.wdId !== undefined && a.wdId === t.wdId);
        });
        if (hasLegacy) {
          throw new HttpsError(
            "failed-precondition",
            "이 공고에는 이전 버전의 지원 기록이 있어 일부 급여 산정 조건을 " +
            "변경할 수 없습니다. 해당 지원 관계가 종료된 후 변경해 주세요."
          );
        }
      }
    };

    // ── [4H.0D-RC] requiredCount 하한 검증 헬퍼 ──
    // newRequiredCount < occupiedCount(CONFIRMED+CONTRACT_PENDING) → failed-precondition
    // requiredCount=0(미설정)은 무제한이므로 체크 생략.
    const OCCUPANCY_STATUSES = ["CONFIRMED", "CONTRACT_PENDING"];
    const checkRequiredCountLowerBound = async (
      checkToId: string,
      checkSlotId: string,
      newWDs: Record<string, unknown>[],
      oldWDs: Record<string, unknown>[]
    ) => {
      // [INVITE-WD-2] 점유는 composite workDetailId 로만 세면 초대(workDetailId 없음)·제안(workDetailId=wdId)이
      //   빠진다(LOCAL 재현: 확정 5명인 업무를 필요 1명으로 저장). 이 업무의 wdId 는 클라이언트 값이 아니라
      //   **지금 슬롯(oldWDs)의 같은 composite 정의**에서 정하고, 점유는 정본 srvResolveAppWdId 로 귀속을 정한다.
      //   막는 것은 **내리는** 변경뿐이다 — 이미 실제보다 낮게 저장된 값을 유지·상향하는 수정(다른 필드 편집 포함)은 막지 않는다.
      //   이 검사는 slotRef 를 읽은 트랜잭션 안에서 돈다 — 확정·수락 writer 가 같은 슬롯 카운터를 쓰므로 충돌 시 재시도에서 다시 센다.
      const isNewSchema = oldWDs.some((w) => typeof w["wdId"] === "string" && (w["wdId"] as string).length > 0);
      const compOf = (w: Record<string, unknown>) => `${w["workType"]}_${w["startTime"]}_${w["endTime"]}`;
      let occDocs: admin.firestore.QueryDocumentSnapshot[] | null = null;
      const loadOcc = async () => {
        if (occDocs) return occDocs;
        const snaps = await Promise.all(
          OCCUPANCY_STATUSES.map((st) =>
            db.collection("applications")
              .where("toId", "==", checkToId)
              .where("slotId", "==", checkSlotId)
              .where("status", "==", st)
              .get()
          )
        );
        occDocs = snaps.flatMap((x) => x.docs);
        return occDocs;
      };
      for (const d of newWDs) {
        // [4H.0D.1] canonical requiredCount >= 1 (클라이언트 validation과 동일 정책)
        // requiredCount == 0은 "무제한"이 아님 — client에서 count <= 0 저장 차단과 통일
        // [AUD-1 A4] 숫자·정수·상한까지(문자열 "3"·1.5·Infinity 통과 금지 — 공용 helper)
        const newRequired = srvAssertValidRequiredCount(d["requiredCount"], String(d["workType"] ?? ""));
        const workDetailId = compOf(d);
        const old = oldWDs.find((w) => compOf(w) === workDetailId);
        if (!old) continue; // 새 업무 정의 — 아직 점유가 없다
        const oldRequired = (old["requiredCount"] as number | undefined) ?? 0;
        if (newRequired >= oldRequired) continue; // 내리는 변경만 막는다(유지·상향은 회복 경로)
        const docs = await loadOcc();
        let occupied = 0;
        let unclear = 0;
        if (isNewSchema && typeof old["wdId"] === "string" && old["wdId"]) {
          for (const doc of docs) {
            const r = srvResolveAppWdId(doc.data(), {wds: oldWDs, isNewSchema: true});
            if (r.wdId === old["wdId"]) occupied++;
            else if (!r.wdId) unclear++;
          }
        } else {
          // 옛 스키마 — composite·옛 업무명 값·시간 일치(초대)를 모두 이 업무 점유로 본다(보수적으로 많이 센다)
          for (const doc of docs) {
            const app = doc.data();
            if (app.workDetailId === workDetailId || app.workDetailId === d["workType"] ||
                (!app.workDetailId && app.selectedWorkType === d["workType"] &&
                 app.startTime === d["startTime"] && app.endTime === d["endTime"])) occupied++;
          }
        }
        if (unclear > 0) {
          throw new HttpsError(
            "failed-precondition",
            `어느 업무인지 확인할 수 없는 확정 근무가 ${unclear}건 있어 '${d["workType"]}' 업무의 필요 인원을 줄일 수 없습니다.`,
            {code: "OCCUPANCY_UNRESOLVED"}
          );
        }
        if (newRequired < occupied) {
          throw new HttpsError(
            "failed-precondition",
            `'${d["workType"]}' 업무의 필요 인원(${newRequired})은 현재 확정 인원(${occupied})보다 작게 설정할 수 없습니다.`
          );
        }
      }
    };

    // ── SINGLE 처리 ──
    if (isSingle) {
      const {
        slotId, workDetails: newWDs,
        applicationDeadlineMs, title, visibleFromMs, clearVisibleFrom,
      } = data;

      // [STALE-EDIT] fail-closed: expectedEditRevision 누락 시 즉시 거부
      if (typeof data.expectedEditRevision !== "number") {
        throw new HttpsError("invalid-argument", "expectedEditRevision이 필요합니다.");
      }
      const singleExpectedRevision = data.expectedEditRevision;

      // [POSTING-V2-03I.4] non-null 단언을 반복하지 않도록 한 번만 고정한다
      const singleSlotId = slotId as string;
      const singleNewWDs = newWDs as Record<string, unknown>[];
      const newIds = checkDuplicateIds(newWDs!);
      const newIdSet = new Set(newIds);

      const slotRef = toRef.collection("slots").doc(slotId!);

      // [Phase 8.1C] dispatch용 캡처 변수 (트랜잭션 내에서 할당)
      let capturedSingleOldWDs: Record<string, unknown>[] = [];
      let capturedSingleDateMs = 0;
      let capturedSingleWDC: Record<string, {confirmedCount?: number}> = {}; // [Phase 8.1E.2A]

      await db.runTransaction(async (tx) => {
        // [L57 r5] 거래 attempt 마다 새 업무유형 목록(재시도가 옛 목록을 쓰지 않게) — 이름 검증·id 결합 공유.
        const singleWtCatalog = srvWorkTypeCatalog(businessId);
        // [ARCHIVE-WRITER-FENCE] 종료 사업장의 업무 단위 재오픈·수정 — 같은 사업장 문서로 막는다.
        await srvAssertBizOpenInTx(tx, businessId, ARCHIVE_REOPEN_MESSAGE);
        const slotSnap = await tx.get(slotRef);
        if (!slotSnap.exists) throw new HttpsError("not-found", "슬롯을 찾을 수 없습니다.");
        const slotData = slotSnap.data()!;
        // [N1 · D296-DL-01] 마감 설정은 이 거래가 읽은 공고(fresh)로 정한다 — 공고 수정(callableUpdateTO 거래)과 직렬화된다.
        const dlFreshToSnap = await tx.get(toRef);
        if (!dlFreshToSnap.exists) throw new HttpsError("not-found", "공고를 찾을 수 없습니다.");
        const dlFreshToData = dlFreshToSnap.data()!;

        // [STALE-EDIT] 낙관적 동시성 검증 (SINGLE 경로)
        const freshSlotRevision = (slotData["editRevision"] as number | undefined) ?? 0;
        if (singleExpectedRevision !== freshSlotRevision) {
          throw new HttpsError(
            "failed-precondition",
            "다른 관리자가 슬롯을 수정했습니다. 최신 내용을 다시 확인해 주세요."
          );
        }

        // isClosed 검증
        if (slotData["status"] === "closed") {
          throw new HttpsError("failed-precondition", "마감된 날짜는 수정할 수 없습니다. 먼저 재오픈해주세요.");
        }

        // identity 변경/삭제 → ACTIVE 지원자 검증 (transaction 외부에서 실행)
        const oldWDs = (slotData["workDetails"] as Record<string, unknown>[] | undefined) ?? [];

        // [Phase 8.1C] capture
        capturedSingleOldWDs = oldWDs;
        capturedSingleDateMs = (slotData["date"] as admin.firestore.Timestamp | undefined)?.toMillis() ?? 0;
        capturedSingleWDC = (slotData["workDetailCounts"] as Record<string, {confirmedCount?: number}> | undefined) ?? {}; // [Phase 8.1E.2A]
        await checkActiveApplications(toId, slotId!, newIdSet, oldWDs);
        // [POSTING-V2-03I.4] 재시도마다 다시 실행된다 —
        //   checkActiveApplications와 같은 자리이고 slotRef 충돌이
        //   재시도를 보장한다(03H).
        await assertNoLegacyCompensationLock(
          toId, singleSlotId, oldWDs, singleNewWDs);

        // [WORKTYPE-SCOPE] 신규 compositeId의 workType이 business active workType인지 검증 (SUPER_ADMIN 면제)
        // 기존 unchanged compositeId는 면제 — inactive된 historical workType regression 방지
        if (!isSuperAdmin(authCallerData)) {
          const singleOldCompositeIds = new Set(
            oldWDs.map((wd) => `${wd["workType"]}_${wd["startTime"]}_${wd["endTime"]}`)
          );
          const newSlotWorkTypes = newWDs!
            .filter((wd) => !singleOldCompositeIds.has(`${wd["workType"]}_${wd["startTime"]}_${wd["endTime"]}`))
            .map((wd) => wd["workType"] as string)
            .filter((n): n is string => typeof n === "string" && n.length > 0);
          if (newSlotWorkTypes.length > 0) {
            await assertWorkTypesInBusiness(businessId, newSlotWorkTypes, singleWtCatalog);
          }
        }
        // [WORKTYPE-IDENTITY] 기존 근무의 업무유형 id 는 그대로, 새 근무만 검증·기록한다.
        await srvBindWorkTypeIds(businessId, newWDs!, oldWDs, isSuperAdmin(authCallerData), singleWtCatalog);

        // [4H.0D-RC] requiredCount 하한 검증
        await checkRequiredCountLowerBound(toId, slotId!, newWDs!, oldWDs);

        // [8.1E.1] wdId 보존/생성 — 기존 WD compositeId → wdId 매핑 빌드
        // - identity(workType+startTime+endTime)가 동일한 WD는 기존 wdId 재사용 (immutable)
        // - 신규 WD(identity 변경 또는 추가)는 새 wdId 생성
        const oldWdIdMap = new Map<string, string>();
        for (const wd of oldWDs) {
          const wdIdVal = wd["wdId"] as string | undefined;
          if (wdIdVal) {
            const compositeId = `${wd["workType"]}_${wd["startTime"]}_${wd["endTime"]}`;
            oldWdIdMap.set(compositeId, wdIdVal);
          }
        }
        const newWdMeta: Array<{wdId: string; isNew: boolean}> = [];
        const newWDsWithIds = newWDs!.map((wd) => {
          const compositeId = `${wd["workType"]}_${wd["startTime"]}_${wd["endTime"]}`;
          const existingWdId = oldWdIdMap.get(compositeId);
          if (existingWdId) {
            newWdMeta.push({wdId: existingWdId, isNew: false});
            return {...wd, wdId: existingWdId};
          }
          const freshWdId = generateWdId();
          newWdMeta.push({wdId: freshWdId, isNew: true});
          return {...wd, wdId: freshWdId};
        }) as Record<string, unknown>[];

        // totalRequired delta 계산
        const newTotalRequired = newWDsWithIds.reduce(
          (s, d) => s + ((d["requiredCount"] as number | undefined) ?? 0), 0
        );
        const oldTotalRequired = oldWDs.reduce(
          (s, d) => s + ((d["requiredCount"] as number | undefined) ?? 0), 0
        );
        const delta = newTotalRequired - oldTotalRequired;

        // [MW-52] 공개 공고의 임금·시간 변경은 같은 기준으로 본다(바뀐 업무만). [SERVER-MERGE-1] DEV .75 USWD(c0d6d6c4).
        await srvAssertChangedWDsMinWageInTx52(tx, toData, slotData, oldWDs, newWDsWithIds);

        // [N1 · D296-DL-01] HOURS_BEFORE 면 업무·슬롯 마감을 서버가 슬롯 날짜(KST)로 다시 정한다(앱 ms 무시 · 계산 불가면 거절).
        const singleServerDl = srvServerHoursBeforeDeadlines(dlFreshToData, capturedSingleDateMs, newWDsWithIds);
        const singleWDsOut = singleServerDl ? singleServerDl.wds : newWDsWithIds;
        const singleSlotDeadlineMs = singleServerDl ? singleServerDl.slotDeadlineMs : applicationDeadlineMs;

        // 슬롯 업데이트
        const slotUpdate: Record<string, unknown> = {
          workDetails: toFirestoreWDs(singleWDsOut),  // wdId 포함 + applicationDeadlineMs → Timestamp 변환
          updatedAt: admin.firestore.FieldValue.serverTimestamp(),
          editRevision: freshSlotRevision + 1, // [STALE-EDIT] 버전 토큰 증분
        };
        // [8.1E.1] 신규 wdId에만 workDetailCounts 카운터 dot-notation 초기화 (기존 카운터 보존)
        for (const {wdId, isNew} of newWdMeta) {
          if (isNew) {
            slotUpdate[`workDetailCounts.${wdId}`] = {confirmedCount: 0, pendingCount: 0};
          }
        }
        if (singleSlotDeadlineMs != null) {
          slotUpdate["applicationDeadline"] = admin.firestore.Timestamp.fromMillis(singleSlotDeadlineMs);
        } else {
          slotUpdate["applicationDeadline"] = admin.firestore.FieldValue.delete();
        }
        if (title != null && title !== "") {
          slotUpdate["title"] = title;
        } else {
          slotUpdate["title"] = admin.firestore.FieldValue.delete();
        }
        if (clearVisibleFrom) {
          slotUpdate["visibleFrom"] = admin.firestore.FieldValue.delete();
        } else if (visibleFromMs != null) {
          slotUpdate["visibleFrom"] = admin.firestore.Timestamp.fromMillis(visibleFromMs);
        }

        tx.update(slotRef, slotUpdate);
        if (delta !== 0) {
          tx.update(toRef, {totalRequired: admin.firestore.FieldValue.increment(delta)});
        }
      });

      // [Phase 8.1C] toMatch dispatch: ACTIVE TO + 새로운 workDetail tuple 추가 시 근로자 알림
      {
        const toIsActive = toData.status === "ACTIVE" && toData.isPublished === true;
        if (toIsActive && capturedSingleDateMs > 0) {
          const oldIdSet = new Set(
            capturedSingleOldWDs.map(wd => `${wd.workType}_${wd.startTime}_${wd.endTime}`)
          );
          const addedWDs = (newWDs!).filter(
            wd => !oldIdSet.has(`${wd.workType}_${wd.startTime}_${wd.endTime}`)
          );
          if (addedWDs.length > 0) {
            const bizCity = authBizDataWD?.city as string | undefined;
            const bizName = authBizDataWD?.name as string | undefined;
            if (bizCity && bizName) {
              const dateKey = kstDayKey(capturedSingleDateMs);
              const slotsForDispatch: _ToMatchSlot[] = [{
                dateKey,
                workDetails: addedWDs.map(wd => ({
                  workType: wd.workType as string,
                  startTime: wd.startTime as string,
                  endTime: wd.endTime as string,
                  requiredCount: (wd.requiredCount as number) ?? 1,
                  // [Phase 8.1E.5] workDetailCounts canonical source only
                  confirmedCount: (() => {
                    const wdId = wd["wdId"] as string | undefined;
                    return wdId ? (capturedSingleWDC[wdId]?.confirmedCount ?? 0) : 0;
                  })(),
                })),
              }];
              try {
                await _dispatchToMatchNotifications(toId, businessId!, bizCity, bizName, slotsForDispatch);
              } catch (dispatchErr) {
                console.error("[Phase 8.1C] updateWD SINGLE toMatch dispatch 실패 (무시):", dispatchErr);
              }
            }
          }
        }
      }

      console.log(`✅ [callableUpdateSlotWorkDetails] SINGLE slot ${slotId} 수정 완료 (by: ${callerUid})`);
      return {success: true};
    }

    // ── BATCH 처리 ──
    // [4H.0D.1] WriteBatch → per-slot transaction으로 변경.
    // 이유: WriteBatch는 non-transactional → preflight count query와 write 사이에
    //      callableConfirmApplication이 끼어들면 required < occupied 상태가 커밋될 수 있음.
    //      각 슬롯을 독립 transaction으로 처리하면 slotRef conflict detection을 통해
    //      SINGLE 경로와 동일한 race safety 달성.
    // 제한: 각 transaction이 독립적이므로 이전 슬롯 성공 후 이후 슬롯 실패 시
    //      이전 슬롯 롤백 불가 (Firestore 구조적 한계 — all-or-nothing 미보장).
    const {batchUpdates} = data;
    // [R8-P4] 아래에서 여러 번 쓰므로 한 번만 좁힌다.
    const batchUpdatesList = batchUpdates!;

    // workDetails duplicate 검증 (모든 슬롯 동일 workType 구성 전제)
    const firstWDs = batchUpdatesList[0].workDetails;
    const newIds = checkDuplicateIds(firstWDs);
    const newIdSet = new Set(newIds);
    // [AUD-1 A5] '모든 슬롯 동일 구성' 전제를 서버가 믿지 않는다 — 슬롯마다 자기 workDetails 로 중복 검사·보호 집합을 만든다
    //   (쓰기 전에 전부 검사). 예전: 첫 슬롯 기준이라 다른 슬롯의 확정 업무가 바뀌거나 지워져도 보호를 통과했다(고아 지원서).
    const perSlotIdSet = new Map<string, Set<string>>();
    for (const bu of batchUpdatesList) {
      if (!bu || typeof bu.slotId !== "string" || !Array.isArray(bu.workDetails)) {
        throw new HttpsError("invalid-argument", "batchUpdates 항목 형식 오류");
      }
      perSlotIdSet.set(bu.slotId, new Set(checkDuplicateIds(bu.workDetails)));
    }
    void newIdSet;

    // 각 슬롯에 대해 순차적 per-slot transaction 실행.
    // 하나라도 throw → 이후 슬롯 미처리 → 클라이언트 전체 실패로 인식.
    //
    // [R8-P4] 슬롯 트랜잭션을 순차에서 제한 병렬로 바꿨다.
    //
    //   30일 일괄 수정이 2.2초였다. 서버 계측을 보면 그 중 1.7초가 이 루프였고,
    //   루프는 슬롯 하나당 트랜잭션 하나를 **줄 세워** 기다리고 있었다.
    //   슬롯당 ~57ms(읽기 14 + 정원 count 19 + 커밋 23)가 슬롯 수만큼 더해졌다.
    //
    //   슬롯끼리는 독립이다. 각자 자기 slotRef만 읽고 쓴다.
    //   TO 문서(totalRequired)는 읽지 않고 increment만 하는 blind write라
    //   트랜잭션 충돌 대상이 아니고, increment는 교환법칙이 성립한다.
    //   그래서 동시에 돌려도 충돌하지 않는다.
    //
    //   트랜잭션 구조 자체는 그대로다 — 슬롯 하나당 트랜잭션 하나, 슬롯 단위 원자성,
    //   같은 검증, 같은 순서. 바뀐 것은 **기다리는 방식**뿐이다.
    //
    //   [§21·§22] 부분 성공 가능성은 원래부터 있었다(트랜잭션이 슬롯별로 독립).
    //   달라지는 것은 실패 시 커밋된 슬롯이 "앞에서부터 연속"이 아니라
    //   "앞에서부터 연속 + 진행 중이던 최대 동시 실행 수만큼"이 될 수 있다는 점이다.
    //   실패가 보이면 새 슬롯을 더 시작하지 않는다.
    const BATCH_SLOT_CONCURRENCY = 6;

    // [Phase 8.1C] BATCH dispatch 수집용 배열 — 슬롯 순서를 보존하려고 인덱스로 채운다.
    const batchDispatchByIndex: (_ToMatchSlot | null)[] =
      new Array(batchUpdatesList.length).fill(null);
    // [R8-P4] 슬롯 트랜잭션에 실제로 쓴 시간의 합(워커별 누적).
    //   total과 함께 보면 병렬이 실제로 겹쳤는지 알 수 있다 — Σtx > total이면 겹친 것이다.
    //   더 잘게 쪼갠 계측은 최적화를 정하는 동안만 썼고 남기지 않았다:
    //   트랜잭션 본문의 호출 형태를 바꾸면 그 문장을 고정한 계약 테스트가 깨진다.
    const _acc = {tx: 0};

    const processSlotUpdate = async (
      update: typeof batchUpdatesList[number],
      slotIndex: number
    ) => {
      const _txStart = Date.now();
      const slotRef = toRef.collection("slots").doc(update.slotId);

      // [STALE-EDIT] fail-closed: 슬롯별 expectedEditRevision 누락 시 즉시 거부
      if (typeof update.expectedEditRevision !== "number") {
        throw new HttpsError(
          "invalid-argument",
          `슬롯 ${update.slotId}의 expectedEditRevision이 필요합니다.`
        );
      }
      const batchExpectedRevision = update.expectedEditRevision;

      // [Phase 8.1C] per-slot capture vars
      let capturedBatchOldWDs: Record<string, unknown>[] = [];
      let capturedBatchDateMs = 0;
      let capturedBatchWDC: Record<string, {confirmedCount?: number}> = {}; // [Phase 8.1E.2A]

      await db.runTransaction(async (tx) => {
        // [L57 r5] 거래 attempt 마다 새 업무유형 목록 — 이름 검증·id 결합 공유.
        const batchWtCatalog = srvWorkTypeCatalog(businessId);
        // [ARCHIVE-WRITER-FENCE] 종료 사업장의 업무 단위 재오픈·수정 — 같은 사업장 문서로 막는다.
        await srvAssertBizOpenInTx(tx, businessId, ARCHIVE_REOPEN_MESSAGE);
        const slotSnap = await tx.get(slotRef);
        if (!slotSnap.exists) return; // 슬롯 없으면 skip

        const slotData = slotSnap.data()!;

        // [STALE-EDIT] 낙관적 동시성 검증 (BATCH 경로)
        const freshBatchSlotRevision = (slotData["editRevision"] as number | undefined) ?? 0;
        if (batchExpectedRevision !== freshBatchSlotRevision) {
          throw new HttpsError(
            "failed-precondition",
            `슬롯 ${update.slotId}: 다른 관리자가 수정했습니다. 최신 내용을 다시 확인해 주세요.`
          );
        }

        // isClosed 검증
        if (slotData["status"] === "closed") {
          throw new HttpsError(
            "failed-precondition",
            `슬롯 ${update.slotId}이 마감 상태입니다. openOnly: true로 슬롯을 선택해주세요.`
          );
        }

        // identity 변경/삭제 → ACTIVE 지원자 검증
        const oldWDs = (slotData["workDetails"] as Record<string, unknown>[] | undefined) ?? [];

        // [Phase 8.1C] capture
        capturedBatchOldWDs = oldWDs;
        capturedBatchDateMs = (slotData["date"] as admin.firestore.Timestamp | undefined)?.toMillis() ?? 0;
        capturedBatchWDC = (slotData["workDetailCounts"] as Record<string, {confirmedCount?: number}> | undefined) ?? {}; // [Phase 8.1E.2A]
        await checkActiveApplications(toId, update.slotId, perSlotIdSet.get(update.slotId)!, oldWDs);
        // [POSTING-V2-03I.4] SINGLE과 같은 판정 — 진입점이 달라도 결과는 같다
        await assertNoLegacyCompensationLock(
          toId, update.slotId, oldWDs, update.workDetails);

        // [WORKTYPE-SCOPE] 신규 compositeId의 workType이 business active workType인지 검증 (SUPER_ADMIN 면제)
        // 기존 unchanged compositeId는 면제 — inactive된 historical workType regression 방지
        if (!isSuperAdmin(authCallerData)) {
          const batchOldCompositeIds = new Set(
            oldWDs.map((wd) => `${wd["workType"]}_${wd["startTime"]}_${wd["endTime"]}`)
          );
          const batchNewSlotWorkTypes = update.workDetails
            .filter((wd) => !batchOldCompositeIds.has(`${wd["workType"]}_${wd["startTime"]}_${wd["endTime"]}`))
            .map((wd) => wd["workType"] as string)
            .filter((n): n is string => typeof n === "string" && n.length > 0);
          if (batchNewSlotWorkTypes.length > 0) {
            await assertWorkTypesInBusiness(businessId, batchNewSlotWorkTypes, batchWtCatalog);
          }
        }
        await srvBindWorkTypeIds(businessId, update.workDetails, oldWDs, isSuperAdmin(authCallerData), batchWtCatalog);

        // [4H.0D-RC] requiredCount 하한 검증 (slotRef conflict → retry 시 재검증)
        await checkRequiredCountLowerBound(toId, update.slotId, update.workDetails, oldWDs);

        // [8.1E.1] wdId 보존/생성 — BATCH 경로 (SINGLE과 동일 로직)
        const batchOldWdIdMap = new Map<string, string>();
        for (const wd of oldWDs) {
          const wdIdVal = wd["wdId"] as string | undefined;
          if (wdIdVal) {
            const compositeId = `${wd["workType"]}_${wd["startTime"]}_${wd["endTime"]}`;
            batchOldWdIdMap.set(compositeId, wdIdVal);
          }
        }
        const batchNewWdMeta: Array<{wdId: string; isNew: boolean}> = [];
        const batchNewWDsWithIds = update.workDetails.map((wd) => {
          const compositeId = `${wd["workType"]}_${wd["startTime"]}_${wd["endTime"]}`;
          const existingWdId = batchOldWdIdMap.get(compositeId);
          if (existingWdId) {
            batchNewWdMeta.push({wdId: existingWdId, isNew: false});
            return {...wd, wdId: existingWdId};
          }
          const freshWdId = generateWdId();
          batchNewWdMeta.push({wdId: freshWdId, isNew: true});
          return {...wd, wdId: freshWdId};
        }) as Record<string, unknown>[];

        // totalRequired delta 계산
        const oldTotalRequired = oldWDs.reduce(
          (s, d) => s + ((d["requiredCount"] as number | undefined) ?? 0), 0
        );
        const newTotalRequired = batchNewWDsWithIds.reduce(
          (s, d) => s + ((d["requiredCount"] as number | undefined) ?? 0), 0
        );
        const delta = newTotalRequired - oldTotalRequired;

        // [MW-52] 일괄 저장도 같은 기준(바뀐 업무만) — 한 슬롯이라도 미달이면 이 슬롯 트랜잭션은 거절된다.
        await srvAssertChangedWDsMinWageInTx52(tx, toData, slotData, oldWDs, batchNewWDsWithIds);

        // [N1 · D296-DL-01] HOURS_BEFORE 면 이 슬롯 날짜(KST)로 마감을 서버가 정한다(앱 ms 무시 · 계산 불가면 이 슬롯 거래 거절).
        //   공고 설정은 호출 시작 스냅샷(toData)이다 — 슬롯 거래가 공고를 읽지 않는 기존 일괄 계약(형제 거래 경합 0)을 유지한다.
        const batchServerDl = srvServerHoursBeforeDeadlines(toData, capturedBatchDateMs, batchNewWDsWithIds);

        // 슬롯 업데이트
        const slotUpdate: Record<string, unknown> = {
          workDetails: toFirestoreWDs(batchServerDl ? batchServerDl.wds : batchNewWDsWithIds),  // wdId 포함 · [N1]
          totalRequired: newTotalRequired,
          updatedAt: admin.firestore.FieldValue.serverTimestamp(),
          editRevision: freshBatchSlotRevision + 1, // [STALE-EDIT] 버전 토큰 증분
        };
        // [8.1E.1] 신규 wdId에만 workDetailCounts dot-notation 초기화 (기존 카운터 보존)
        for (const {wdId, isNew} of batchNewWdMeta) {
          if (isNew) {
            slotUpdate[`workDetailCounts.${wdId}`] = {confirmedCount: 0, pendingCount: 0};
          }
        }
        const batchSlotDeadlineMs = batchServerDl ? batchServerDl.slotDeadlineMs : update.applicationDeadlineMs;
        if (batchSlotDeadlineMs != null) {
          slotUpdate["applicationDeadline"] = admin.firestore.Timestamp.fromMillis(batchSlotDeadlineMs);
        } else {
          slotUpdate["applicationDeadline"] = admin.firestore.FieldValue.delete();
        }
        if (update.clearVisibleFrom) {
          slotUpdate["visibleFrom"] = admin.firestore.FieldValue.delete();
        } else if (update.visibleFromMs != null) {
          slotUpdate["visibleFrom"] = admin.firestore.Timestamp.fromMillis(update.visibleFromMs);
        }

        tx.update(slotRef, slotUpdate);
        if (delta !== 0) {
          tx.update(toRef, {totalRequired: admin.firestore.FieldValue.increment(delta)});
        }
      });
      _acc.tx += Date.now() - _txStart;

      // [Phase 8.1C] 트랜잭션 후 새 tuple 확인 → dispatch 후보 수집
      if (capturedBatchDateMs > 0) {
        const oldIdSet = new Set(
          capturedBatchOldWDs.map(wd => `${wd.workType}_${wd.startTime}_${wd.endTime}`)
        );
        const addedWDs = update.workDetails.filter(
          wd => !oldIdSet.has(`${wd.workType}_${wd.startTime}_${wd.endTime}`)
        );
        if (addedWDs.length > 0) {
          const dateKey = kstDayKey(capturedBatchDateMs);
          // [R8-P4] 병렬 처리라 push 순서가 뒤섞인다 — 슬롯 인덱스 자리에 넣어
          //   알림에 실리는 날짜 순서를 순차 처리 때와 같게 유지한다.
          batchDispatchByIndex[slotIndex] = {
            dateKey,
            workDetails: addedWDs.map(wd => ({
              workType: wd.workType as string,
              startTime: wd.startTime as string,
              endTime: wd.endTime as string,
              requiredCount: (wd.requiredCount as number) ?? 1,
              // [Phase 8.1E.5] workDetailCounts canonical source only
              confirmedCount: (() => {
                const wdId = wd["wdId"] as string | undefined;
                return wdId ? (capturedBatchWDC[wdId]?.confirmedCount ?? 0) : 0;
              })(),
            })),
          };
        }
      }
    };

    // [R8-P4] 제한 병렬 실행 — 공유 인덱스를 나눠 갖는 워커 풀.
    //   실패가 하나라도 보이면 새 슬롯을 시작하지 않는다(진행 중인 것은 끝난다).
    //   첫 번째로 발생한 오류를 그대로 던져 기존 클라이언트 처리(stale-edit 다이얼로그 등)를 유지한다.
    {
      const updates = batchUpdatesList;
      let nextIndex = 0;
      let firstError: unknown = null;
      const worker = async () => {
        for (;;) {
          if (firstError !== null) return;
          const i = nextIndex++;
          if (i >= updates.length) return;
          try {
            await processSlotUpdate(updates[i], i);
          } catch (e) {
            if (firstError === null) firstError = e;
            return;
          }
        }
      };
      await Promise.all(
        Array.from(
          {length: Math.min(BATCH_SLOT_CONCURRENCY, updates.length)},
          () => worker()
        )
      );
      if (firstError !== null) throw firstError;
    }

    const batchDispatchSlots = batchDispatchByIndex.filter(
      (s): s is _ToMatchSlot => s !== null);

    // [Phase 8.1C] BATCH dispatch: ACTIVE TO + 새 tuple 존재 시 근로자 알림
    if (batchDispatchSlots.length > 0) {
      const toIsActive = toData.status === "ACTIVE" && toData.isPublished === true;
      if (toIsActive) {
        const bizCity = authBizDataWD?.city as string | undefined;
        const bizName = authBizDataWD?.name as string | undefined;
        if (bizCity && bizName) {
          try {
            await _dispatchToMatchNotifications(toId, businessId!, bizCity, bizName, batchDispatchSlots);
          } catch (dispatchErr) {
            console.error("[Phase 8.1C] updateWD BATCH toMatch dispatch 실패 (무시):", dispatchErr);
          }
        }
      }
    }

    _mark("done");
    // [R8-P4] auth/total은 실제 경과, Σ가 붙은 것은 워커별 누적 합이다.
    //   병렬 실행이라 Σtx가 total보다 클 수 있다 — 잘못 읽지 않도록 표시한다.
    console.log(
      `✅ [callableUpdateSlotWorkDetails] BATCH ${batchUpdatesList.length}개 슬롯 수정 완료 ` +
      `(by: ${callerUid}) | ms auth=${_stage.auth} total=${_stage.done} ` +
      `conc=${BATCH_SLOT_CONCURRENCY} Σtx=${_acc.tx}`);
    return {success: true};
  }
);

/**
 * [INVITE-TERMINAL] 날짜(슬롯)·업무 단위 **수동 마감**으로 끝난 초대를 철회한다.
 *
 *   날짜 마감은 callableCloseSlots(서버), 업무 마감은 관리자 앱이 슬롯 문서의
 *   workDetails 를 직접 고친다(closeWorkDetail). writer 가 둘이라 문서 트리거
 *   하나에서 받는다. 지원 마감 시각의 자동 마감(TIME_EXPIRED)은 수동 마감이
 *   아니라 여기 오지 않는다 — 이미 보낸 초대는 기한까지 유효하다.
 *   카운터 쓰기로 이 트리거가 자주 깨지므로 변화가 없으면 바로 돌아간다.
 */
export const onSlotInviteUnitEnded = onDocumentUpdated(
  {document: "tos/{toId}/slots/{slotId}", region: "asia-northeast3"},
  async (event) => {
    const before = event.data?.before.data();
    const after = event.data?.after.data();
    if (!before || !after) return;
    const slotNowManual =
      before.isManualClosed !== true && after.isManualClosed === true;
    const beforeWds = (before.workDetails as Record<string, unknown>[] | undefined) ?? [];
    const afterWds = (after.workDetails as Record<string, unknown>[] | undefined) ?? [];
    const newlyManualWds = afterWds.filter((w) =>
      w["isManualClosed"] === true &&
      !beforeWds.some((b) => b["wdId"] === w["wdId"] && b["isManualClosed"] === true));
    if (!slotNowManual && newlyManualWds.length === 0) return;
    const toId = event.params.toId;
    const slotId = event.params.slotId;
    try {
      if (slotNowManual) {
        await srvWithdrawInvitesByBusinessEnd({
          toId, slotId, reason: "RECRUIT_CLOSED",
          actor: (after.closedBy as string | undefined) ?? null,
        });
        return;
      }
      for (const w of newlyManualWds) {
        const wdId = w["wdId"] as string | undefined;
        if (!wdId) continue;
        await srvWithdrawInvitesByBusinessEnd({
          toId, slotId, wdIds: [wdId], reason: "RECRUIT_CLOSED",
          actor: (w["closedBy"] as string | undefined) ?? null,
        });
      }
    } catch (e) {
      console.error(`[onSlotInviteUnitEnded] ${toId}/${slotId} 초대 철회 실패:`, e);
    }
  }
);

// ═══════════════════════════════════════════════════════════
// 🔒 슬롯 확정 인원 감소 — 닫힘(옛 클라이언트 거절용 tombstone · 삭제 여부 J39)
//   좌석 확정 감소는 취소·확정 거래 안에서 원자적으로 처리된다(confirmedDecrementedAt). 이 callable 로
//   근로자가 취소 지원서를 넣어 확정 카운터를 깎는 통로가 생기므로 항상 거절한다.
// ═══════════════════════════════════════════════════════════
export const callableDecrementSlotConfirmed = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    requireAuth(request);
    throw new HttpsError("failed-precondition", "이 기능은 더 이상 사용되지 않습니다.");
  }
);
// 공개 공고의 슬롯 업무 수정 — 임금·형태·시간·휴게가 바뀌었거나 새로 생긴 업무만 본다(제목·인원만 고친 편집은 그대로).
async function srvAssertChangedWDsMinWageInTx52(
  tx: FirebaseFirestore.Transaction, toData: FirebaseFirestore.DocumentData | undefined,
  slotData: FirebaseFirestore.DocumentData | undefined,
  oldWDs: Array<Record<string, unknown>> | undefined, newWDs: Array<Record<string, unknown>> | undefined
): Promise<void> {
  if (!(toData && toData.isPublished === true)) return;
  const key = (w: Record<string, unknown>): string =>
    JSON.stringify([w.wageType ?? null, w.wage ?? null, w.startTime ?? null, w.endTime ?? null, w.breakMinutes ?? 0]);
  const oldById = new Map((oldWDs ?? []).map((w) => [w.wdId, key(w)]));
  const changed = (newWDs ?? []).filter((w) => oldById.get(w.wdId) !== key(w));
  const d = slotData && slotData.date;
  if (changed.length === 0 || !d || typeof d.toMillis !== "function") return;
  const cfg = (await tx.get(db.collection("settings").doc("wage_config"))).data() ?? {};
  srvThrowMinWage52(srvMinWageSlotViolations52(cfg, changed.map((wd) => ({dateMs: d.toMillis() as number, wd}))));
}

// ─── callableIncrementSlotPending ────────────────────────────────────────────
// [A1-FIX] slot pendingCount/workTypeCounts CF 이전 — applicationId 소유권 검증
// 클라이언트가 WriteBatch로 workTypeCounts 맵 전체 교체 시 confirmedCount 조작 가능한 취약점 차단.
// 이전 이유:
//  1. rules isUser() 경로: workTypeCounts 전체 맵 교체로 confirmedCount를 임의 값으로 설정 → 정원 우회
//  2. CF Admin SDK: applicationId 소유권 검증 + dot-notation으로 pendingCount만 정밀 업데이트
// rules에서 isUser() slots update의 workTypeCounts 허용을 삭제하여 맵 전체 교체 차단 (이 CF와 동시 적용)
export const callableIncrementSlotPending = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);

    const {applicationId, toId, slotId, delta} = request.data as {
      applicationId: string;
      toId: string;
      slotId?: string;
      delta: number;
    };

    if (!applicationId) throw new HttpsError("invalid-argument", "applicationId 필수");
    if (!toId) throw new HttpsError("invalid-argument", "toId 필수");
    if (delta !== 1 && delta !== -1) throw new HttpsError("invalid-argument", "delta는 ±1만 허용됩니다.");

    // applicationId 소유권 + toId 교차검증 + workType 추출 (트랜잭션 외부 — 트랜잭션 내 read 최소화)
    const appSnap =
      await db.collection("applications").doc(applicationId).get();
    if (!appSnap.exists) throw new HttpsError("not-found", "지원서를 찾을 수 없습니다.");
    const appData = appSnap.data()!;

    if ((appData.uid as string) !== callerUid) {
      throw new HttpsError("permission-denied", "본인의 지원서만 처리할 수 있습니다.");
    }
    if ((appData.toId as string) !== toId) {
      throw new HttpsError("invalid-argument", "toId 불일치 — 지원서의 toId와 다릅니다.");
    }
    // [M-2] slotId 교차검증 — 동일 TO의 다른 슬롯 카운터 조작 차단
    if (slotId && (appData.slotId as string | undefined) !== slotId) {
      throw new HttpsError("invalid-argument", "slotId 불일치 — 지원서의 slotId와 다릅니다.");
    }

    // [Phase 8.1E.5] workType 참조 제거 (workTypeCounts 삭제로 불필요)
    const incrementWdId = appData.wdId as string | undefined; // [Phase 8.1E.2]

    await db.runTransaction(async (tx) => {
      // [M-1] 멱등성 가드 — 네트워크 재시도/이중 호출 차단
      const appRef = db.collection("applications").doc(applicationId);
      const freshApp = await tx.get(appRef);
      const flagField = delta === 1 ? "pendingIncrementedAt" : "pendingDecrementedAt";
      if (freshApp.data()?.[flagField]) return;

      // [R7-6] **주기가 지난 요청을 적용하지 않는다.**
      //
      //   멱등 플래그는 재지원 때 지워진다 — 같은 문서가 되살아나기 때문이다.
      //   그러면 이전 주기의 감소 요청이 늦게 도착했을 때 막을 것이 없다.
      //   실측 시나리오: A 지원 → A 취소(원장만) → 같은 문서로 B 재지원 →
      //   그때 A 의 감소가 도착. 원장은 `PENDING 1` 인데 대기 카운터가 0 이 된다.
      //
      //   그래서 **현재 상태가 그 전이의 결과와 맞는지** 본다. 감소는 대기
      //   좌석이 사라졌을 때만 옳고, 증가는 대기 중일 때만 옳다. 새 필드나
      //   저장 모델을 만들지 않고 이미 있는 status 로 판정한다.
      //
      //   B 도 이미 취소된 뒤에 A 가 도착하는 경우는 이 검사를 통과하지만,
      //   그때는 B 의 취소가 남긴 멱등 플래그가 위에서 막는다. 순서가 뒤집혀
      //   A 가 먼저 적용되면 A 가 플래그를 세우고 B 가 막힌다 — 어느 쪽이든
      //   감소는 한 번이다.
      const freshStatus = freshApp.data()?.status as string | undefined;
      const isPendingNow = !!freshStatus && PENDING_STATUSES.includes(freshStatus);
      if (delta === -1 && isPendingNow) {
        console.warn(
          `[callableIncrementSlotPending] stale decrement 무시 — app=${applicationId} ` +
          `status=${freshStatus} (대기 좌석이 살아 있다)`);
        return;
      }
      if (delta === 1 && !isPendingNow) {
        console.warn(
          `[callableIncrementSlotPending] stale increment 무시 — app=${applicationId} ` +
          `status=${freshStatus ?? "(없음)"} (대기 상태가 아니다)`);
        return;
      }

      const toRef = db.collection("tos").doc(toId);

      // [R10] **이미 반영된 전이에 delta 를 얹지 않는다.**
      //
      //   클라이언트 취소는 두 걸음이다 — 원장을 쓰고, 그 다음 이 command 를
      //   부른다. 그런데 원장 쓰기는 트리거를 깨우고, 트리거는 원장에서
      //   **절대값으로** 다시 센다. 그 재계산이 이 호출보다 먼저 커밋되면
      //   같은 전이가 두 번 반영된다.
      //
      //   실측(scripts/r10-emu-contract-b.js R10-3, 수정 전):
      //     원장 취소 → 트리거가 대기 2 를 커밋(+415ms) → 이 command 가
      //     -1 을 얹어 대기 1(+5247ms). 원장은 2 였다.
      //   멱등 플래그는 **중복 호출**만 막는다. 절대 재계산과의 중복은 못 막는다.
      //
      //   판단 근거는 이미 있다: fence 가 "저장된 값이 어느 시점의 원장을
      //   반영하는가"(`statsSourceReadAt`)를 들고 있고, 이 지원서의 마지막
      //   쓰기 시각은 문서의 `updateTime` 이다. 저장된 값이 그보다 나중을
      //   보았다면 이 전이는 이미 그 안에 들어 있다 → delta 를 쓰지 않는다.
      //   필드가 없는(구버전이 만든) 공고에서는 판단하지 않고 기존대로 적용한다.
      {
        const incToSnap = await tx.get(toRef);
        const fence = incToSnap.get("statsSourceReadAt") as
          FirebaseFirestore.Timestamp | undefined;
        const appWrittenAt = freshApp.updateTime;
        if (fence && appWrittenAt && srvTsAtLeast(fence, appWrittenAt)) {
          console.log(
            "[callableIncrementSlotPending] 이미 반영된 전이 — delta 생략: " +
            `app=${applicationId} delta=${delta} ` +
            `원장쓰기=${appWrittenAt.toDate().toISOString()} ` +
            `저장된읽기=${fence.toDate().toISOString()}`);
          // 멱등 플래그는 남긴다 — 같은 요청이 다시 와도 여기서 끝난다.
          tx.update(appRef, {
            [flagField]: admin.firestore.FieldValue.serverTimestamp(),
          });
          return;
        }
      }
      // [M-1-FIX] totalPending 업데이트를 슬롯 zero-check 이후로 이동 — zero-protection 발동 시 음수 방지 보장

      if (slotId) {
        const slotRef = db.collection("tos").doc(toId).collection("slots").doc(slotId);
        const slotSnap = await tx.get(slotRef);
        if (!slotSnap.exists) throw new HttpsError("not-found", "슬롯을 찾을 수 없습니다.");

        // [Phase 8.1E.2D] new-schema slot + wdId resolve 실패 → aggregate-only mutation 금지
        {
          const incWds = (slotSnap.data()!.workDetails as Record<string, unknown>[] | undefined) ?? [];
          const incIsNewSchema = incWds.some(
            (wd) => typeof wd["wdId"] === "string" && (wd["wdId"] as string).length > 0
          );
          if (incIsNewSchema && !incrementWdId) {
            throw new HttpsError(
              "failed-precondition",
              `[Phase 8.1E.2D] new-schema slot에서 wdId resolve 실패 ` +
              `— aggregate-only mutation 금지 (app=${applicationId})`
            );
          }
        }

        // [R7-5] 음수 방지는 **각 카운터가 자기 값으로** 한다.
        //
        //   예전에는 슬롯 합계(`pendingCount`) 하나가 0이면 곧바로 return 했다.
        //   그러면 같은 호출이 업무 단위(`workDetailCounts[wdId].pendingCount`)와
        //   공고 합계(`totalPending`)까지 한 번도 손대지 못한 채 멱등 플래그만
        //   찍고 끝났다. 세 값은 **범위가 다르다** — 슬롯 합계가 이미 0이라고
        //   해서 그 업무의 대기 인원도 0이라는 뜻이 아니다.
        //
        //   실제로 그래서 어긋났다. 근로자가 지원을 취소하면 클라이언트가
        //   슬롯 합계를 먼저 0으로 내리고, 그 뒤 이 CF 가 돌면 위 return 에
        //   걸려 업무 단위 값은 그대로 남았다. 취소·재지원을 반복하면
        //   원장은 1인데 업무 카운터는 2, 3으로 벌어진다.
        //
        //   읽기는 쓰기보다 먼저 와야 하므로 TO 문서도 여기서 함께 읽는다.
        const toSnapForSlot = delta === -1 ? await tx.get(toRef) : null;

        const slotData = slotSnap.data() ?? {};
        const slotUpdate: Record<string, unknown> = {};

        const currentPending = (slotData.pendingCount as number) ?? 0;
        if (delta === 1 || currentPending > 0) {
          slotUpdate.pendingCount = admin.firestore.FieldValue.increment(delta);
        }

        // [Phase 8.1E.5] workTypeCounts.pendingCount 제거 — workDetailCounts canonical
        // [Phase 8.1E.2] wdId canonical counter dual-write
        if (incrementWdId) {
          const wdcPending = ((slotData.workDetailCounts as
            Record<string, {pendingCount?: number}> | undefined)
            ?.[incrementWdId]?.pendingCount) ?? 0;
          if (delta === 1 || wdcPending > 0) {
            slotUpdate[`workDetailCounts.${incrementWdId}.pendingCount`] =
              admin.firestore.FieldValue.increment(delta);
          }
        }

        if (Object.keys(slotUpdate).length > 0) tx.update(slotRef, slotUpdate);

        // 공고 합계도 자기 값으로 막는다 — 슬롯 값으로 대신 판단하지 않는다.
        const toPending = (toSnapForSlot?.data()?.totalPending as number) ?? 0;
        if (delta === 1 || toPending > 0) {
          tx.update(toRef, {totalPending: admin.firestore.FieldValue.increment(delta)});
        }
        tx.update(appRef, {[flagField]: admin.firestore.FieldValue.serverTimestamp()});
        return;
      } else if (delta === -1) {
        // [MEDIUM-SLOT-01 수정 2026-07-14] slotId 없는 TO에서 totalPending 음수 방지
        // 기존: slotId 없는 경우 zero-check 없이 decrement → totalPending 음수 저장 가능
        const toSnap = await tx.get(toRef);
        if (((toSnap.data()?.totalPending as number) ?? 0) <= 0) {
          tx.update(appRef, {[flagField]: admin.firestore.FieldValue.serverTimestamp()});
          return;
        }
      }

      tx.update(toRef, {totalPending: admin.firestore.FieldValue.increment(delta)});
      tx.update(appRef, {[flagField]: admin.firestore.FieldValue.serverTimestamp()});
    });

    return {success: true};
  }
);
