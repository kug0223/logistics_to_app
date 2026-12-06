// common/to_counters.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {HttpsError} from "firebase-functions/v2/https";

/**
 * workDetail capacity 읽기 — new schema(wdId+workDetailCounts) canonical source.
 *
 * Priority:
 *   1. wd.wdId + slot.workDetailCounts[wdId]  → new canonical (Phase 8.1E.1+)
 *
 * [Phase 8.1E.5] legacy workTypeCounts fallback 제거 — wdId 없는 슬롯은 fail-closed.
 */
// [8.1E.5] workTypeCounts legacy fallback 제거 — wdId 없는 슬롯은 throw.
//
// CASE semantics (Section §2):
//   CASE A: wdId 있음 + workDetailCounts entry 있음 → new canonical counter 반환
//   CASE B: [Phase 8.1E.5] wdId 없음               → fail-closed (legacy workTypeCounts 제거)
//   CASE C: wdId 있음 + workDetailCounts entry 없음 → DATA INVARIANT ERROR / FAIL-CLOSED
//           → 신규 schema인데 counter가 없음 = 슬롯 초기화 버그.
//             silently 0으로 반환하면 "정원 여유 있음"으로 오판할 수 있으므로 throw.
//             caller(callableApplyToTO)는 이를 failed-precondition으로 처리한다.
//
// [POSTING-V2-03I.3] 지원 시점 급여 산정 조건 스냅샷.
//
// 약속한 임금은 금액 하나가 아니다. 같은 100,000원이라도 휴게시간과
// 야간수당 여부, 연장 단가에 따라 실제 지급액이 달라진다. 금액만 복사하고
// 나머지를 급여 확정 때 공고에서 다시 읽으면, 그 사이 바뀐 조건이 이미
// 확정된 사람에게 소급 적용된다.
//
// [SERVER-WAGE-FIX]와 같은 원칙 — 값은 서버가 matched workDetail에서
// 결정하고 클라이언트 전달값을 신뢰하지 않는다.
//
// 기본값은 WorkDetailData.toMap()의 생략 규칙과 맞춘다:
//   breakMinutes 생략=0 / nightAllowanceApplied 생략=true
//   nightIncluded 생략=false
// nightAllowanceApplied를 항상 기록하므로 이 필드의 존재가 곧
// "조건 스냅샷이 있다"는 표시다(별도 version 필드 불필요).
/**
 * 지원/초대 시점의 급여 산정 조건을 application에 고정할 형태로 만든다.
 * @param {Record<string, unknown>|undefined} wd 서버가 매칭한 workDetail
 * @return {Record<string, unknown>} application에 병합할 조건 필드
 */
/**
 * [CROSS-DOMAIN-R5.3C.1] 지원이 가리키는 WorkDetail을 **정확히** 찾는다.
 *
 * 이전에는 두 갈래였다:
 *   · `workDetailId`에 "_"가 있으면 composite(`workType_start_end`) exact match
 *   · 그 밖에는 `workType` **첫 번째** 일치
 *
 * 두 번째가 fail-open이었다. 한 슬롯에 같은 이름의 업무가 여럿이면
 * (오전 파트 / 오후 파트 — 다른 업무 제안이 정확히 그 모양이다) 지원자가
 * 고르지 않은 업무의 임금·휴게·통상시급이 약속으로 복사됐다. 금액이 서버
 * 권위여도 **어느 업무의 금액인지**가 틀리면 소용이 없다.
 *
 * 이제 세 단계이고 마지막은 fail-closed다:
 *   1. wdId exact — Phase 8.1E 이후 canonical 식별자
 *   2. composite exact — 현재 클라이언트가 보내는 형태
 *   3. workType 폴백 — 후보가 **하나뿐일 때만**. 여럿이면 거부한다.
 *
 * @param {unknown[]} rawWDs 슬롯 또는 TO의 workDetails 배열
 * @param {string|undefined} workDetailId 클라이언트가 지목한 식별자
 * @param {string|undefined} selectedWorkType 업무명(레거시 폴백용)
 * @return {Record<string, unknown>} 매칭된 workDetail (없으면 빈 객체)
 */
function srvMatchWorkDetail(
  rawWDs: unknown[],
  workDetailId: string | undefined,
  selectedWorkType: string | undefined
): Record<string, unknown> {
  const list = (rawWDs as Record<string, unknown>[]) ?? [];
  if (workDetailId && workDetailId.length > 0) {
    const byWdId = list.find((d) => d["wdId"] === workDetailId);
    if (byWdId) return byWdId;
    if (workDetailId.includes("_")) {
      const byComposite = list.find(
        (d) => `${d["workType"]}_${d["startTime"]}_${d["endTime"]}` === workDetailId
      );
      if (!byComposite) {
        throw new HttpsError(
          "failed-precondition",
          "선택한 업무 정보가 현재 공고와 일치하지 않습니다. 공고를 새로고침 후 다시 시도해주세요."
        );
      }
      return byComposite;
    }
    // "_"도 없고 wdId도 아니다 — 무엇을 가리키는지 알 수 없다.
    throw new HttpsError(
      "failed-precondition",
      "선택한 업무 정보가 현재 공고와 일치하지 않습니다. 공고를 새로고침 후 다시 시도해주세요."
    );
  }
  if (!selectedWorkType) return {};
  const byType = list.filter((d) => d["workType"] === selectedWorkType);
  if (byType.length === 1) return byType[0];
  if (byType.length > 1) {
    // 첫 번째를 고르면 지원자가 고르지 않은 조건이 약속이 된다.
    throw new HttpsError(
      "failed-precondition",
      "같은 이름의 업무가 여러 개 있어 어느 업무인지 특정할 수 없습니다. " +
      "공고를 새로고침 후 다시 시도해주세요."
    );
  }
  return {};
}

// eslint-disable-next-line @typescript-eslint/no-unused-vars
export function getWorkDetailCount(
  slotData: Record<string, unknown>,
  wd: Record<string, unknown>
): {confirmedCount: number; pendingCount: number} {
  const wdId = wd["wdId"] as string | undefined;
  const workType = wd["workType"] as string | undefined;

  if (wdId) {
    // CASE A / C: wdId 있는 신규 schema slot
    const wdc = slotData["workDetailCounts"] as
      Record<string, {confirmedCount?: number; pendingCount?: number}> | undefined;
    const count = wdc?.[wdId];
    if (count !== undefined) {
      // CASE A — canonical counter 존재
      return {confirmedCount: count.confirmedCount ?? 0, pendingCount: count.pendingCount ?? 0};
    }
    // CASE C — wdId 있지만 counter 누락: DATA INVARIANT ERROR
    // fail-open(0/0)은 "정원 여유 있음"으로 오판 → 정원 초과 지원 허용하는 보안 버그.
    // fail-closed: 호출부가 failed-precondition으로 처리하도록 throw.
    console.error(
      `[getWorkDetailCount] DATA INVARIANT: wdId=${wdId} (workType=${workType ?? "?"}) ` +
      `exists but workDetailCounts entry is missing. ` +
      `Slot may have been created without Phase 8.1E.1 initialization.`
    );
    throw new HttpsError(
      "failed-precondition",
      "업무 모집 인원 정보가 없어 지원할 수 없어요 · 관리자에게 문의해 주세요", {code: "WORK_DETAIL_COUNT_MISSING", wdId}
    );
  }

  // [Phase 8.1E.5] wdId 없는 슬롯 → fail-closed (legacy workTypeCounts fallback 제거됨)
  console.error("[getWorkDetailCount] wdId 없는 슬롯 — legacy workTypeCounts fallback 제거됨");
  throw new HttpsError("failed-precondition", "업무 정보가 오래된 공고라 지원할 수 없어요 · 관리자에게 문의해 주세요", {code: "WORK_DETAIL_ID_MISSING"});
}

// ═══════════════════════════════════════════════════════════
// [R7-6] 업무 단위 카운터 — identity 해석과 쓰기 모양을 한 곳에 둔다
// ═══════════════════════════════════════════════════════════

/** 슬롯의 업무 정의 모양 — 어느 경로에서 읽어도 같은 형태로 넘긴다. */
type SrvSlotWdShape = {wds: Record<string, unknown>[]; isNewSchema: boolean};

/** 어떤 근거로 wdId 를 정했는지 — 진단과 fail-closed 판단에 쓴다. */
type SrvWdVia =
  | "wdId" | "composite" | "timeTriple" | "uniqueWorkType"
  | "ambiguous" | "unresolved" | "legacySlot";

/**
 * [R7-6] 지원서 하나를 슬롯의 업무 정의 중 하나로 맞춘다.
 *
 *   이 규칙은 `callableRecalculateTOStats` 안에만 있었다. 같은 판단을
 *   `syncTOStats` 에도 두려면 복사가 아니라 **한 곳에서** 해야 한다 —
 *   두 벌이 되면 한쪽만 고쳐지는 날이 온다.
 *
 *   new-schema 슬롯에서 맞출 수 없거나 여러 개에 걸리면 **first-match 로
 *   때우지 않는다**(ambiguous/unresolved). 호출부가 그 슬롯의 업무 카운터를
 *   아예 건드리지 않게 만드는 신호다 — 틀린 값을 쓰는 것보다 낫다.
 */
function srvResolveAppWdId(
  app: {
    wdId?: string; workDetailId?: string;
    startTime?: string; endTime?: string; selectedWorkType?: string;
  },
  slotInfo: SrvSlotWdShape | undefined
): {wdId?: string; via: SrvWdVia} {
  if (app.wdId) return {wdId: app.wdId, via: "wdId"};
  if (!slotInfo?.isNewSchema) return {via: "legacySlot"};

  const wds = slotInfo.wds;
  // Priority 2: composite workDetailId (workType_startTime_endTime)
  if (app.workDetailId && app.workDetailId.split("_").length >= 3) {
    const m = wds.find(
      (wd) => `${wd["workType"]}_${wd["startTime"]}_${wd["endTime"]}` === app.workDetailId
    );
    if (m?.["wdId"]) return {wdId: m["wdId"] as string, via: "composite"};
  }
  // Priority 3: triple exact match
  if (app.selectedWorkType && app.startTime && app.endTime) {
    const m = wds.find(
      (wd) => wd["workType"] === app.selectedWorkType &&
              wd["startTime"] === app.startTime && wd["endTime"] === app.endTime
    );
    if (m?.["wdId"]) return {wdId: m["wdId"] as string, via: "timeTriple"};
  }
  // Priority 4: 동일 workType 정의가 **하나뿐**일 때만
  if (app.selectedWorkType) {
    const same = wds.filter((wd) => wd["workType"] === app.selectedWorkType);
    if (same.length === 1 && same[0]["wdId"]) {
      return {wdId: same[0]["wdId"] as string, via: "uniqueWorkType"};
    }
    if (same.length > 1) return {via: "ambiguous"};
  }
  return {via: "unresolved"};
}

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  srvMatchWorkDetail,
  SrvSlotWdShape,
  srvResolveAppWdId,
};
